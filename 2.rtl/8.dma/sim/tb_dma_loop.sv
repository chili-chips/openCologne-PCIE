// SPDX-FileCopyrightText: 2026 Chili.CHIPS
//
// SPDX-License-Identifier: BSD-3-Clause

//==========================================================================
// openCologne-PCIE * NLnet-sponsored open-source implementation
//--------------------------------------------------------------------------
// Description:
//   tb_dma_loop: the DMA engines end to end, in LitePCIe's loopback, as
//   dma_test runs them: host TX buffers -> MRd -> CplD -> dma_tags ->
//   dma_reader -> loopback -> dma_writer -> MemWr -> host RX buffers.
//   Two descriptor tables, filled as the driver fills them; dma_tx on a TL
//   model; a host model that answers MRds from its memory in CplDs split at
//   its RCB (64 or 128 bytes) and interleaved, and takes MemWrs.
//   Each phase: random buffer size and count, MPS 128 or 256, MRRS 128 to
//   512; Prog mode (every buffer once) or Loop mode (the ring two times
//   round, then stopped as the driver stops it). Checked: every TLP within
//   MPS / MRRS and inside a 4 KB page, the retirements and IRQs, and the RX
//   buffers equal to the TX buffers, byte for byte.
//   Every third phase a read fails: answered UR, or lost. The Reader must
//   stop there (the buffers before it retired, that one and the rest not, no
//   more reads), and after the driver's stop the next phase must run as if
//   nothing had been. Or the driver stops while the lost one is out: the
//   Reader is idle only once it has timed out. A lost read's Completions come
//   late, in the next phase.
//==========================================================================

module tb_dma_loop
  import tl_pkg::*;
  import trn_pkg::*;
;

  localparam int CLK_PERIOD = 10;
  localparam int MAX_DW = 128;
  localparam int FREE_LO = TRN_TLP_MAX_BEATS - 16;  // free_words walks between these
  localparam int FREE_HI = TRN_TLP_MAX_BEATS + 40;
  localparam int CW = $clog2(MAX_DW) + 1;
  localparam int LW = $clog2(256 + 1);
  localparam logic [31:0] TX_BASE = 32'h1000_0000;  // host buffers the Reader reads
  localparam logic [31:0] RX_BASE = 32'h2000_0000;  // the Writer writes
  localparam int TO_W = 13;  // longer than the TL model ever holds an MRd back
  localparam int TO_MAX = 3 * (1 << TO_W);
  localparam pcie_id_t REQ_ID = '{bus: 8'h05, device: 5'd0, func: 3'd0};

  int unsigned seed = 1;
  int          n_phases = 12;

  logic        clk = 1'b0;
  logic        rst_n = 1'b0;

  always #(CLK_PERIOD / 2 * 1ns) clk = ~clk;

  // ---- The registers, as the driver writes them --------------------------------

  typedef struct {
    logic [31:0] value_hi;
    logic [31:0] value_lo;
    logic        we_stb;
    logic        loop_prog_n;
    logic        reset_stb;
    logic        enable;
  } regs_t;

  regs_t rr = '{default: '0};  // Reader
  regs_t wr = '{default: '0};  // Writer
  logic [12:0] mps = 13'd128;
  logic [12:0] mrrs = 13'd512;

  // ---- The DMA ---------------------------------------------------------------------

  logic [31:0] r_ls, w_ls;
  logic [LW-1:0] r_level, w_level;
  logic r_dvld, r_drdy, r_dirq, r_dlast, r_dfirst, w_dvld, w_drdy, w_dirq, w_dlast, w_dfirst;
  logic [31:0] r_daddr, w_daddr;
  logic [23:0] r_dlen, w_dlen;
  logic r_ret, r_ret_first, r_irq, r_idle, w_ret, w_ret_first, w_irq, w_idle;

  dma_table u_rtab (
      .clk(clk), .rst_n(rst_n), .value_hi(rr.value_hi), .value_lo(rr.value_lo), .we_stb(rr.we_stb),
      .loop_prog_n(rr.loop_prog_n), .reset_stb(rr.reset_stb), .loop_status(r_ls), .level(r_level),
      .desc_vld(r_dvld), .desc_rdy(r_drdy), .desc_addr(r_daddr), .desc_len(r_dlen), .desc_irq_dis(r_dirq),
      .desc_last_dis(r_dlast), .desc_first(r_dfirst), .retire(r_ret), .retire_first(r_ret_first)
  );

  dma_table u_wtab (
      .clk(clk), .rst_n(rst_n), .value_hi(wr.value_hi), .value_lo(wr.value_lo), .we_stb(wr.we_stb),
      .loop_prog_n(wr.loop_prog_n), .reset_stb(wr.reset_stb), .loop_status(w_ls), .level(w_level),
      .desc_vld(w_dvld), .desc_rdy(w_drdy), .desc_addr(w_daddr), .desc_len(w_dlen), .desc_irq_dis(w_dirq),
      .desc_last_dis(w_dlast), .desc_first(w_dfirst), .retire(w_ret), .retire_first(w_ret_first)
  );

  logic          q_vld, q_rdy, t_vld, t_rdy, t_last, t_err, unexpected;
  cpl_err_t      cpl_err;
  logic   [31:0] q_addr;
  logic [CW-1:0] q_dw;
  logic   [63:0] t_dat;
  logic          s_vld, s_rdy, s_first, s_last;
  logic   [63:0] s_dat;
  logic          mrd_vld, mrd_rdy, wrc_vld, wrc_rdy, wd_vld, wd_rdy;
  logic   [31:0] mrd_addr, wrc_addr;
  logic [CW-1:0] mrd_dw, wrc_dw;
  logic   [ 7:0] mrd_tag;
  logic   [63:0] wd_dat;

  trn_rx_if cpl ();
  trn_tx_if tx_tl ();
  trn_tx_if tx_dn ();
  trn_tx_if tx_csr ();

  dma_reader u_reader (
      .clk(clk), .rst_n(rst_n), .enable(rr.enable), .clr(rr.reset_stb), .max_bytes(mrrs), .idle(r_idle),
      .desc_vld(r_dvld), .desc_rdy(r_drdy), .desc_addr(r_daddr), .desc_len(r_dlen), .desc_irq_dis(r_dirq),
      .desc_last_dis(r_dlast), .desc_first(r_dfirst), .retire(r_ret), .retire_first(r_ret_first), .irq(r_irq),
      .req_vld(q_vld), .req_rdy(q_rdy), .req_addr(q_addr), .req_dw(q_dw), .t_vld(t_vld), .t_rdy(t_rdy),
      .t_dat(t_dat), .t_last(t_last), .t_err(t_err), .src_vld(s_vld), .src_rdy(s_rdy), .src_dat(s_dat),
      .src_first(s_first), .src_last(s_last)
  );

  dma_tags #(
      .TO_W(TO_W)
  ) u_tags (
      .clk(clk), .rst_n(rst_n), .id(REQ_ID), .to_en(1'b1), .req_vld(q_vld), .req_rdy(q_rdy), .req_addr(q_addr), .req_dw(q_dw),
      .mrd_vld(mrd_vld), .mrd_rdy(mrd_rdy), .mrd_addr(mrd_addr), .mrd_dw(mrd_dw), .mrd_tag(mrd_tag), .cpl(cpl),
      .out_vld(t_vld), .out_rdy(t_rdy), .out_dat(t_dat), .out_last(t_last), .out_err(t_err),
      .pend(/*LINT:OK*/), .cpl_err(cpl_err), .unexpected(unexpected)
  );

  // loopback: the Reader's stream into the Writer
  dma_writer u_writer (
      .clk(clk), .rst_n(rst_n), .enable(wr.enable), .clr(wr.reset_stb), .max_bytes(mps), .idle(w_idle),
      .desc_vld(w_dvld), .desc_rdy(w_drdy), .desc_addr(w_daddr), .desc_len(w_dlen), .desc_irq_dis(w_dirq),
      .desc_last_dis(w_dlast), .desc_first(w_dfirst), .retire(w_ret), .retire_first(w_ret_first), .irq(w_irq),
      .snk_vld(s_vld), .snk_rdy(s_rdy), .snk_dat(s_dat), .wr_vld(wrc_vld), .wr_rdy(wrc_rdy),
      .wr_addr(wrc_addr), .wr_dw(wrc_dw), .wd_vld(wd_vld), .wd_rdy(wd_rdy), .wd_dat(wd_dat)
  );

  dma_tx u_tx (
      .clk(clk), .rst_n(rst_n), .requester_id(REQ_ID), .pause(1'b0), .mrd_vld(mrd_vld), .mrd_rdy(mrd_rdy),
      .mrd_addr(mrd_addr), .mrd_dw(mrd_dw), .mrd_tag(mrd_tag), .wr_vld(wrc_vld), .wr_rdy(wrc_rdy),
      .wr_addr(wrc_addr), .wr_dw(wrc_dw), .wd_vld(wd_vld), .wd_rdy(wd_rdy), .wd_dat(wd_dat),
      .tx_csr(tx_csr), .tx_tl(tx_tl), .tx_dn(tx_dn)
  );

  assign tx_csr.vld = 1'b0;
  assign tx_csr.sof = 1'b0;
  assign tx_csr.eof = 1'b0;
  assign tx_csr.dat = '0;

  assign tx_dn.vld = 1'b0;
  assign tx_dn.sof = 1'b0;
  assign tx_dn.eof = 1'b0;
  assign tx_dn.dat = '0;

  // ---- The host: memory, MRds answered, MemWrs taken ---------------------------

  logic [31:0] mem[logic [31:0]];  // little-endian DWs by DW address

  function automatic logic [31:0] rd_dw(input logic [31:0] a);
    return mem.exists(a >> 2) ? mem[a>>2] : 32'hDEAD_BEEF;
  endfunction

  typedef struct {
    int          tag;
    logic [31:0] addr;
    int          dw;
    int          sent;
    int          rcb;
  } job_t;

  job_t jobs[$];
  job_t lost[$];  // their Completions come late
  int   fail_in = -1;  // the MRd to fail: 0 the next one
  bit   fail_lost = 0;  // ... lost, else UR
  int   fail_buf = -1;  // its buffer
  int   n_late = 0;
  int   errors = 0;
  int   n_mrd = 0;
  int   n_mwr = 0;

  logic [31:0] got[$];
  logic        tl_mid = 1'b0;

  always @(posedge clk) begin
    if (!rst_n) begin
      tx_tl.rdy        <= 1'b0;
      tx_tl.free_words <= trn_words_t'(40);
    end
    else begin
      if (($urandom % 2) == 0) begin
        automatic int f = int'(tx_tl.free_words) + (($urandom % 2) ? 1 : -1);
        tx_tl.free_words <= trn_words_t'((f < FREE_LO) ? FREE_LO : (f > FREE_HI) ? FREE_HI : f);
      end
      if (tx_tl.vld && tx_tl.rdy) begin
        got.push_back(tx_tl.dat[63:32]);
        got.push_back(tx_tl.dat[31:0]);
        tl_mid <= ~tx_tl.eof;
        if (tx_tl.eof) begin
          automatic dw0_t        h = dw0_t'(got[0]);
          automatic int          n = int'(tlp_length_dw(h));
          automatic logic [31:0] a = got[2];
          if (a[11:0] + 32'(4 * n) > 32'h1000) begin
            $error("a TLP across a 4 KB page: 0x%08h, %0d DWs", a, n);
            errors++;
          end
          if (h.fmt == TLP_FMT_3DW_DATA) begin
            if (4 * n > int'(mps)) begin
              $error("MemWr of %0d bytes, MPS %0d", 4 * n, mps);
              errors++;
            end
            for (int k = 0; k < n; k++) mem[(a>>2)+32'(k)] = dw_byte_swap(got[3+k]);
            n_mwr++;
          end
          else begin
            automatic job_t j;
            if (4 * n > int'(mrrs)) begin
              $error("MRd of %0d bytes, MRRS %0d", 4 * n, mrrs);
              errors++;
            end
            j.tag  = int'(got[1][15:8]);
            j.addr = a;
            j.dw   = n;
            j.sent = 0;
            j.rcb  = ($urandom % 2) ? 128 : 64;
            if (fail_in == 0) begin
              fail_buf = int'((a - TX_BASE) >> 12);
              if (fail_lost) lost.push_back(j);
              else begin
                j.rcb = 0;  // UR
                jobs.push_back(j);
              end
            end
            else jobs.push_back(j);
            if (fail_in >= 0) fail_in--;
            n_mrd++;
          end
          got.delete();
        end
      end
      if ((tx_tl.vld && tx_tl.rdy) ? !tx_tl.eof : tl_mid) tx_tl.rdy <= 1'b1;
      else tx_tl.rdy <= (tx_tl.free_words >= trn_words_t'(TRN_TLP_MAX_BEATS));
    end
  end

  // CplDs: a random open read a TLP, split at its RCB
  initial begin
    cpl.vld = 1'b0;
    cpl.eof = 1'b0;
    cpl.dat = '0;
    cpl.bar2 = 1'b0;
    forever begin
      @(posedge clk);
      if (jobs.size() != 0 && ($urandom % 2) == 0) begin
        automatic int          i = $urandom % jobs.size();
        automatic bit          ur = (jobs[i].rcb == 0);
        automatic logic [31:0] a = jobs[i].addr + 32'(4 * jobs[i].sent);
        automatic int          left = jobs[i].dw - jobs[i].sent;
        automatic int          n = ur ? left : (jobs[i].rcb - int'(a % jobs[i].rcb)) / 4;
        automatic logic [31:0] d[$];
        automatic dw0_t        h0 = '0;
        automatic dw1_cpl_t    h1 = '0;
        automatic dw2_cpl_t    h2 = '0;
        if (n > left) n = left;
        h0.fmt        = TLP_FMT_3DW_DATA;
        h0.tlp_type   = TLP_TYPE_CPL;
        h0.length     = tlp_len_t'(n);
        h1.byte_count = 12'(4 * left);
        h2.requester_id = REQ_ID;
        h2.tag        = 8'(jobs[i].tag);
        if (ur) begin
          h0.fmt        = TLP_FMT_3DW;
          h0.length     = '0;
          h1.cpl_status = CPL_UR;
        end
        h2.lower_addr = a[6:0];
        d.push_back(h0);
        d.push_back(h1);
        d.push_back(h2);
        for (int k = 0; k < n && !ur; k++) d.push_back(dw_byte_swap(rd_dw(a + 32'(4 * k))));
        jobs[i].sent += n;
        if (jobs[i].sent == jobs[i].dw) jobs.delete(i);
        for (int k = 0; k < d.size(); k += 2) begin
          cpl.dat <= {d[k], (k + 1 < d.size()) ? d[k+1] : 32'h0};
          cpl.eof <= (k + 2 >= d.size());
          cpl.vld <= 1'b1;
          @(posedge clk);
        end
        cpl.vld <= 1'b0;
        cpl.eof <= 1'b0;
      end
    end
  end

  // ---- Counting ----------------------------------------------------------------

  int n_rret = 0, n_wret = 0, n_rirq = 0, n_wirq = 0, n_sfirst = 0;
  int n_unexp = 0, n_to = 0, n_ur = 0;

  // the stream: first on each descriptor's first beat, never last (last_disable)
  always @(posedge clk) begin
    if (s_vld && s_rdy) begin
      if (s_first) n_sfirst++;
      if (s_last) begin
        $error("stream last with last_disable set");
        errors++;
      end
    end
  end

  always @(posedge clk) begin
    if (r_ret) n_rret++;
    if (w_ret) n_wret++;
    if (r_irq) n_rirq++;
    if (w_irq) n_wirq++;
    if (unexpected) n_unexp++;
    if (cpl_err.timeout) n_to++;
    if (cpl_err.ur) n_ur++;
  end

  // ---- The driver ----------------------------------------------------------------

  task automatic push(ref regs_t r, input logic [31:0] a, input int len, input bit irq_dis);
    r.value_hi = {6'd0, 1'b1, irq_dis, 24'(len)};  // last_disable, as the driver sets it
    r.value_lo = a;
    @(posedge clk);
    r.we_stb = 1'b1;
    @(posedge clk);
    r.we_stb = 1'b0;
  endtask

  task automatic strobe_reset(ref regs_t r);
    r.reset_stb = 1'b1;
    @(posedge clk);
    r.reset_stb = 1'b0;
    @(posedge clk);
  endtask

  task automatic phase(input int p);
    automatic int nbuf = 1 + $urandom % 16;
    automatic int size = 8 * (1 + $urandom % 512);  // 8 bytes to 4 KB
    automatic string what = "";
    automatic bit bad = (p % 3) == 2;  // a read fails
    automatic bit early = bad && ($urandom % 3) == 0;  // lost, and the driver does not wait for the timeout
    automatic bit loop = !bad && ($urandom % 2);
    automatic int rret0, unexp0, to0, ur0, mrd0, exp_unexp;
    automatic int wret0, wirq0, rirq0, sfirst0, exp_irq;
    if (size > 4096) size = 4096;
    mps  = 13'(128 << ($urandom % 2));
    mrrs = 13'(128 << ($urandom % 3));
    // TX buffers: random data; RX buffers: cleared
    for (int b = 0; b < nbuf; b++) begin
      for (int k = 0; k < size / 4; k++) begin
        mem[(TX_BASE>>2)+32'(b*1024+k)] = $urandom;
        mem[(RX_BASE>>2)+32'(b*1024+k)] = 32'h0;
      end
    end
    // the driver's start: Writer first, then Reader (each: disable, reset, Prog, descriptors, Loop, enable)
    wr.enable = 1'b0;
    rr.enable = 1'b0;
    strobe_reset(wr);
    strobe_reset(rr);
    wr.loop_prog_n = 1'b0;
    rr.loop_prog_n = 1'b0;
    exp_irq = 0;
    for (int b = 0; b < nbuf; b++) begin
      automatic bit irq_dis = (b % 4) != 0;
      if (!irq_dis) exp_irq++;
      push(wr, RX_BASE + 32'(4096 * b), size, irq_dis);
      push(rr, TX_BASE + 32'(4096 * b), size, irq_dis);
    end
    wret0 = n_wret;
    wirq0 = n_wirq;
    rirq0 = n_rirq;
    sfirst0 = n_sfirst;
    rret0   = n_rret;
    unexp0  = n_unexp;
    to0     = n_to;
    ur0     = n_ur;
    // a lost read of the phase before: its Completions come now
    exp_unexp = 0;
    while (lost.size() != 0) begin
      automatic job_t j = lost.pop_front();
      for (int l = int'(j.addr % j.rcb) / 4 + j.dw; l > 0; l -= j.rcb / 4) exp_unexp++;
      n_late++;
      jobs.push_back(j);
    end
    if (bad) begin
      automatic int per = (size + int'(mrrs) - 1) / int'(mrrs);  // the reads of a buffer
      fail_buf  = -1;
      fail_lost = early | ($urandom % 2);
      fail_in   = $urandom % (nbuf * per);
      if ($urandom % 2) fail_in = per * (1 + $urandom % nbuf) - 1;  // a buffer's last read
    end
    wr.loop_prog_n = loop;
    rr.loop_prog_n = loop;
    wr.enable = 1'b1;
    @(posedge clk);
    rr.enable = 1'b1;
    // run: every buffer once (Prog), or the ring two times round (Loop)
    fork
      wait (bad ? (early ? fail_buf >= 0 : n_to + n_ur != to0 + ur0) : n_wret - wret0 >= (loop ? 2 * nbuf : nbuf));
      begin
        repeat (2000000) @(posedge clk);
        $error("phase %0d: timeout, %0d of %0d buffers written", p, n_wret - wret0, loop ? 2 * nbuf : nbuf);
        errors++;
      end
    join_any
    disable fork;
    if (bad) begin
      if (!early) begin
        // the Reader ends what is out, and sends no more
        repeat (3000) @(posedge clk);
        mrd0 = n_mrd;
        repeat (1000) @(posedge clk);
        if (n_mrd != mrd0 || !r_idle || n_rret - rret0 != fail_buf || n_wret - wret0 != fail_buf) begin
          $error("phase %0d: a read of buffer %0d failed: %0d reads after it, idle %0d, %0d and %0d buffers retired", p,
                 fail_buf, n_mrd - mrd0, r_idle, n_rret - rret0, n_wret - wret0);
          errors++;
        end
      end
      rr.enable = 1'b0;
      if (early) begin
        repeat (500) @(posedge clk);
        if (r_idle) begin
          $error("phase %0d: idle with a read out", p);
          errors++;
        end
        repeat (TO_MAX) @(posedge clk);
      end
      if (!r_idle || n_to - to0 != int'(fail_lost) || n_ur - ur0 != int'(!fail_lost)) begin
        $error("phase %0d: idle %0d, %0d timeouts and %0d URs after a %s read", p, r_idle, n_to - to0, n_ur - ur0,
               fail_lost ? "lost" : "refused");
        errors++;
      end
      nbuf = (n_wret - wret0);  // the ones to check below
    end
    else if (n_to != to0 || n_ur != ur0) begin
      $error("phase %0d: a read failed, none should", p);
      errors++;
    end
    if (n_unexp - unexp0 != exp_unexp) begin
      $error("phase %0d: %0d Unexpected Completions, expected %0d", p, n_unexp - unexp0, exp_unexp);
      errors++;
    end
    // the tables, as the driver's MSI handler reads them
    if (!bad && !loop && (r_ls[15:0] != 16'(nbuf) || w_ls[15:0] != 16'(nbuf) || r_level != '0 || w_level != '0
                  || n_sfirst - sfirst0 != nbuf)) begin
      $error("phase %0d: loop status index %0d / %0d, levels %0d / %0d, %0d first beats; expected %0d, 0, %0d", p,
             r_ls[15:0], w_ls[15:0], r_level, w_level, n_sfirst - sfirst0, nbuf, nbuf);
      errors++;
    end
    if (loop && (r_level != LW'(nbuf) || w_level != LW'(nbuf))) begin
      $error("phase %0d: Loop mode levels %0d / %0d, expected %0d", p, r_level, w_level, nbuf);
      errors++;
    end
    if (!bad && !loop && (n_wirq - wirq0 != exp_irq || n_rirq - rirq0 != exp_irq)) begin
      $error("phase %0d: %0d Writer and %0d Reader IRQs, expected %0d each", p, n_wirq - wirq0, n_rirq - rirq0,
             exp_irq);
      errors++;
    end
    // the driver's stop: Prog, reset, wait, disable, reset (Reader first, so the Writer gets its data)
    rr.loop_prog_n = 1'b0;
    strobe_reset(rr);
    repeat (3000) @(posedge clk);
    rr.enable = 1'b0;
    strobe_reset(rr);
    wr.loop_prog_n = 1'b0;
    strobe_reset(wr);
    repeat (3000) @(posedge clk);
    wr.enable = 1'b0;
    strobe_reset(wr);
    repeat (500) @(posedge clk);
    if (!r_idle || !w_idle) begin
      $error("phase %0d: not idle after the stop (Reader %0d, Writer %0d)", p, r_idle, w_idle);
      errors++;
    end
    // every RX buffer equal to its TX buffer
    for (int b = 0; b < nbuf; b++) begin
      for (int k = 0; k < size / 4; k++) begin
        automatic logic [31:0] t = mem[(TX_BASE>>2)+32'(b*1024+k)];
        automatic logic [31:0] r = mem[(RX_BASE>>2)+32'(b*1024+k)];
        if (r !== t) begin
          $error("phase %0d: buffer %0d DW %0d: 0x%08h, expected 0x%08h", p, b, k, r, t);
          errors++;
          break;
        end
      end
    end
    if (bad) what = early ? ", a read lost, stopped at once" : fail_lost ? ", a read lost" : ", a read refused";
    $display("tb_dma_loop: phase %0d: %0d buffers of %0d bytes, %s, MPS %0d, MRRS %0d%s", p, nbuf, size,
             loop ? "Loop" : "Prog", mps, mrrs, what);
  endtask

  initial begin
    if ($value$plusargs("seed=%d", seed)) begin
    end
    if ($value$plusargs("phases=%d", n_phases)) begin
    end
    process::self().srandom(seed);
    repeat (5) @(posedge clk);
    rst_n <= 1'b1;
    repeat (3) @(posedge clk);
    for (int p = 0; p < n_phases; p++) phase(p);
    $display("tb_dma_loop: seed %0d, %0d MRd, %0d MemWr; %0d Reader and %0d Writer retirements, %0d and %0d IRQs",
             seed, n_mrd, n_mwr, n_rret, n_wret, n_rirq, n_wirq);
    $display("tb_dma_loop: %0d reads timed out, %0d refused, %0d answered late", n_to, n_ur, n_late);
    $display("%s", (errors == 0) ? "TEST PASSED" : $sformatf("TEST FAILED: %0d error(s)", errors));
    $finish;
  end

endmodule : tb_dma_loop

// -----------------------------------------------------------------------------
// Project:     openCologne-PCIE
// Description: NLnet-sponsored open-source implementation
// Version:     1.0
// Date:        Dec 2, 2026
// -----------------------------------------------------------------------------
