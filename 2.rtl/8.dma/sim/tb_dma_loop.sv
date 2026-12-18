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
//   Phases 1 and 7 (of every 6: p % 6 == 1): the driver's writer_enable 0
//   lands in the clock dma_tx picks the Writer's MemWr. Any TLP begun on TX
//   must end within TX_STALL_MAX clocks, and the next phase must run.
//   With PLUS_DMA_ADDR64 (top_pkg; run-loop.sh --addr64) the buffers lie
//   below 4 GB, above it (as on a Raspberry Pi CM5, RAM from 0x10_0000_0000),
//   or across it: buffers of 4 to 8 KB, one starting a page below 4 GB on the
//   Reader's side, below 8 GB on the Writer's. A request at 4 GB or above must
//   have a 4-DW header, one below it a 3-DW header (2.2.4.1).
//==========================================================================

module tb_dma_loop
  import top_pkg::*;
  import tl_pkg::*;
  import trn_pkg::*;
  import rnd_pkg::*;
;

  localparam int CLK_PERIOD = 10;
  localparam int MAX_DW = 128;
  localparam int FREE_LO = TRN_TLP_MAX_BEATS - 16;  // free_words walks between these
  localparam int FREE_HI = TRN_TLP_MAX_BEATS + 40;
  // ... or near the top, where dma_tx starts MemWrs (its pacing)
  localparam int FREE_MAX = (1 << TRN_TX_ADDR_W) - 1;
  localparam int FREE_UP = FREE_MAX - 2 * TRN_TLP_MAX_BEATS - 24;
  localparam int CW = $clog2(MAX_DW) + 1;
  localparam int LW = $clog2(256 + 1);
  localparam int TO_W = 13;  // longer than the TL model ever holds an MRd back
  localparam int TO_MAX = 3 * (1 << TO_W);
  localparam pcie_id_t REQ_ID = '{bus: 8'h05, device: 5'd0, func: 3'd0};

  int unsigned seed = 1;
  int          n_phases = 12;

  logic        clk = 1'b0;
  logic        rst_n = 1'b0;

  always #(CLK_PERIOD / 2 * 1ns) clk = ~clk;

  // the host buffers of a phase: buffer b at base + b * stride
  logic [63:0] tx_base = 64'h1000_0000;  // the Reader reads them
  logic [63:0] rx_base = 64'h2000_0000;  // the Writer writes them
  int          stride = 4096;

  // ---- The registers, as the driver writes them --------------------------------

  typedef struct {
    logic [31:0] value_hi;
    logic [31:0] value_lo;
    logic [31:0] addr_msb;  // table_we's value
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
  logic r_pvld, r_prdy, r_plast, r_pirq, r_pfirst, w_pvld, w_prdy, w_plast, w_pirq, w_pfirst;
  dma_addr_t r_paddr, w_paddr;
  logic [ 9:0] r_pwords, w_pwords;
  logic r_ret, r_ret_first, r_irq, r_idle, w_ret, w_ret_first, w_irq, w_idle;

  dma_table u_rtab (
      .clk(clk), .rst_n(rst_n), .max_bytes(mrrs), .value_hi(rr.value_hi), .value_lo(rr.value_lo),
      .addr_msb(rr.addr_msb), .we_stb(rr.we_stb),
      .loop_prog_n(rr.loop_prog_n), .reset_stb(rr.reset_stb), .loop_status(r_ls), .level(r_level),
      .pc_vld(r_pvld), .pc_rdy(r_prdy), .pc_addr(r_paddr), .pc_words(r_pwords), .pc_last(r_plast),
      .pc_irq_dis(r_pirq), .pc_first(r_pfirst), .retire(r_ret), .retire_first(r_ret_first)
  );

  dma_table u_wtab (
      .clk(clk), .rst_n(rst_n), .max_bytes(mps), .value_hi(wr.value_hi), .value_lo(wr.value_lo),
      .addr_msb(wr.addr_msb), .we_stb(wr.we_stb),
      .loop_prog_n(wr.loop_prog_n), .reset_stb(wr.reset_stb), .loop_status(w_ls), .level(w_level),
      .pc_vld(w_pvld), .pc_rdy(w_prdy), .pc_addr(w_paddr), .pc_words(w_pwords), .pc_last(w_plast),
      .pc_irq_dis(w_pirq), .pc_first(w_pfirst), .retire(w_ret), .retire_first(w_ret_first)
  );

  logic          q_vld, q_rdy, t_vld, t_rdy, t_last, t_err, unexpected;
  cpl_err_t      cpl_err;
  dma_addr_t     q_addr;
  logic [CW-1:0] q_dw;
  logic   [63:0] t_dat;
  logic          s_vld, s_rdy;
  logic   [63:0] s_dat;
  logic          mrd_vld, mrd_rdy, wrc_vld, wrc_rdy, wd_vld, wd_rdy;
  dma_addr_t     mrd_addr, wrc_addr;
  logic [CW-1:0] mrd_dw, wrc_dw;
  logic   [ 7:0] mrd_tag;
  logic   [63:0] wd_dat;

  trn_rx_if cpl ();
  trn_tx_if tx_tl ();
  trn_tx_if tx_dn ();
  trn_tx_if tx_csr ();

  dma_reader u_reader (
      .clk(clk), .rst_n(rst_n), .enable(rr.enable), .idle(r_idle),
      .pc_vld(r_pvld), .pc_rdy(r_prdy), .pc_addr(r_paddr), .pc_words(r_pwords), .pc_last(r_plast),
      .pc_irq_dis(r_pirq), .pc_first(r_pfirst), .retire(r_ret), .retire_first(r_ret_first), .irq(r_irq),
      .req_vld(q_vld), .req_rdy(q_rdy), .req_addr(q_addr), .req_dw(q_dw), .t_vld(t_vld), .t_rdy(t_rdy),
      .t_dat(t_dat), .t_last(t_last), .t_err(t_err), .src_vld(s_vld), .src_rdy(s_rdy), .src_dat(s_dat)
  );

  // the TL sends an MRd: here a clock after dma_tags hands it on (it times
  // out from then)
  logic       mrd_go = 1'b0;
  logic [7:0] go_tag = '0;
  always @(posedge clk) begin
    mrd_go <= mrd_vld & mrd_rdy;
    go_tag <= mrd_tag;
  end

  dma_tags #(
      .TO_W(TO_W)
  ) u_tags (
      .clk(clk), .rst_n(rst_n), .id(REQ_ID), .to_en(1'b1), .sent(mrd_go), .sent_tag(go_tag), .req_vld(q_vld), .req_rdy(q_rdy), .req_addr(q_addr), .req_dw(q_dw),
      .mrd_vld(mrd_vld), .mrd_rdy(mrd_rdy), .mrd_addr(mrd_addr), .mrd_dw(mrd_dw), .mrd_tag(mrd_tag), .cpl(cpl),
      .out_vld(t_vld), .out_rdy(t_rdy), .out_dat(t_dat), .out_last(t_last), .out_err(t_err),
      .pend(/*LINT:OK*/), .cpl_err(cpl_err), .unexpected(unexpected)
  );

  // loopback: the Reader's stream into the Writer
  dma_writer u_writer (
      .clk(clk), .rst_n(rst_n), .enable(wr.enable), .clr(wr.reset_stb), .idle(w_idle),
      .pc_vld(w_pvld), .pc_rdy(w_prdy), .pc_addr(w_paddr), .pc_words(w_pwords), .pc_last(w_plast),
      .pc_irq_dis(w_pirq), .pc_first(w_pfirst), .retire(w_ret), .retire_first(w_ret_first), .irq(w_irq),
      .snk_vld(s_vld), .snk_rdy(s_rdy), .snk_dat(s_dat), .wr_vld(wrc_vld), .wr_rdy(wrc_rdy),
      .wr_addr(wrc_addr), .wr_dw(wrc_dw), .wd_vld(wd_vld), .wd_rdy(wd_rdy), .wd_dat(wd_dat)
  );

  dma_tx u_tx (
      .clk(clk), .rst_n(rst_n), .requester_id(REQ_ID), .pause(1'b0), .bme(1'b1), .mrd_vld(mrd_vld), .mrd_rdy(mrd_rdy),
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

  logic [31:0] mem[logic [63:0]];  // little-endian DWs by DW address

  function automatic logic [31:0] rd_dw(input logic [63:0] a);
    return mem.exists(a >> 2) ? mem[a>>2] : 32'hDEAD_BEEF;
  endfunction

  typedef struct {
    int          tag;
    logic [63:0] addr;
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
  int   n_4dw = 0;  // MRds and MemWrs with a 4-DW header
  int   n_cross = 0;  // buffers across 4 GB

  logic [31:0] got[$];
  logic        tl_mid = 1'b0;
  bit          free_up = 0;  // free_words walks near the top

  always @(posedge clk) begin
    if (!rst_n) begin
      tx_tl.rdy        <= 1'b0;
      tx_tl.free_words <= trn_words_t'(40);
    end
    else begin
      if ((urnd() % 512) == 0) free_up <= ~free_up;
      if ((urnd() % 2) == 0) begin
        automatic int f  = int'(tx_tl.free_words) + ((urnd() % 2) ? 1 : -1);
        automatic int lo = free_up ? FREE_UP : FREE_LO;
        automatic int hi = free_up ? FREE_MAX : FREE_HI;
        tx_tl.free_words <= trn_words_t'((f < lo) ? lo : (f > hi) ? hi : f);
      end
      if (tx_tl.vld && tx_tl.rdy) begin
        got.push_back(tx_tl.dat[63:32]);
        got.push_back(tx_tl.dat[31:0]);
        tl_mid <= ~tx_tl.eof;
        if (tx_tl.eof) begin
          automatic dw0_t        h = dw0_t'(got[0]);
          automatic int          n = int'(tlp_length_dw(h));
          automatic bit          h4 = h.fmt[0];  // a 4-DW header
          automatic logic [63:0] a = h4 ? {got[2], got[3]} : {32'h0, got[2]};
          if (a[11:0] + 13'(4 * n) > 13'h1000) begin
            $error("a TLP across a 4 KB page: 0x%h, %0d DWs", a, n);
            errors++;
          end
          // 2.2.4.1: below 4 GB the 3-DW format
          if (h4 != (a[63:32] != '0)) begin
            $error("a %0d-DW header for 0x%h", h4 ? 4 : 3, a);
            errors++;
          end
          if (h4) n_4dw++;
          if (h.fmt[1]) begin  // MemWr
            if (4 * n > int'(mps)) begin
              $error("MemWr of %0d bytes, MPS %0d", 4 * n, mps);
              errors++;
            end
            for (int k = 0; k < n; k++) mem[(a>>2)+64'(k)] = dw_byte_swap(got[(h4?4:3)+k]);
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
            j.rcb  = (urnd() % 2) ? 128 : 64;
            if (fail_in == 0) begin
              fail_buf = int'((a - tx_base) / 64'(stride));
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
    cpl.bar_hit = '0;
    cpl.cpl = 1'b1;
    cpl.dma_csr = 1'b0;
    forever begin
      @(posedge clk);
      if (jobs.size() != 0 && (urnd() % 2) == 0) begin
        automatic int          i = urnd() % jobs.size();
        automatic bit          ur = (jobs[i].rcb == 0);
        automatic logic [63:0] a = jobs[i].addr + 64'(4 * jobs[i].sent);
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
        for (int k = 0; k < n && !ur; k++) d.push_back(dw_byte_swap(rd_dw(a + 64'(4 * k))));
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

  // ---- The Writer stopped at the MemWr's pick ------------------------------------
  // aim_cut: the driver's writer_enable 0 lands in the clock dma_tx takes the
  // Writer's MemWr command (B1). The MemWr must then either not start, or end
  // whole: a TLP begun on TX ends within TX_STALL_MAX clocks, else TX hangs
  localparam int TX_STALL_MAX = 5000;
  bit aim_cut = 0;
  int n_cut = 0;
  int tx_stall = 0;

  always @(negedge clk) begin
    if (aim_cut && wrc_vld && wrc_rdy) begin
      wr.enable = 1'b0;
      aim_cut   = 0;
      n_cut++;
    end
  end

  always @(posedge clk) begin
    if (tl_mid && !(tx_tl.vld && tx_tl.rdy)) begin
      tx_stall++;
      if (tx_stall == TX_STALL_MAX) begin
        $error("a TLP begun on TX has not ended in %0d clocks: TX hangs", TX_STALL_MAX);
        errors++;
      end
    end
    else tx_stall = 0;
  end

  // ---- Counting ----------------------------------------------------------------

  int n_rret = 0, n_wret = 0, n_rirq = 0, n_wirq = 0;
  int n_unexp = 0, n_to = 0, n_ur = 0;

  always @(posedge clk) if (rst_n) begin  // in reset, cpl_err holds its start value
    if (r_ret) n_rret++;
    if (w_ret) n_wret++;
    if (r_irq) n_rirq++;
    if (w_irq) n_wirq++;
    if (unexpected) n_unexp++;
    if (cpl_err.timeout) n_to++;
    if (cpl_err.ur) n_ur++;
  end

  // ---- The driver ----------------------------------------------------------------

  task automatic push(ref regs_t r, input logic [63:0] a, input int len, input bit irq_dis);
    r.value_hi = {6'd0, 1'b1, irq_dis, 24'(len)};  // last_disable, as the driver sets it
    r.value_lo = a[31:0];
    r.addr_msb = a[63:32];  // with table_we, as the driver writes it
    if (a[63:32] != (a + 64'(len) - 64'd1) >> 32) n_cross++;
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
    automatic int nbuf = 1 + urnd() % 16;
    automatic int size = 8 * (1 + urnd() % 512);  // 8 bytes to 4 KB
    automatic string what = "";
    automatic bit bad = (p % 3) == 2;  // a read fails
    automatic bit early = bad && (urnd() % 3) == 0;  // lost, and the driver does not wait for the timeout
    // the Writer stopped in the clock its MemWr is picked (B1), in Loop mode
    automatic bit cut = ((p % 3) == 1) && ((p / 3) % 2 == 0);
    automatic bit loop = cut || (!bad && (urnd() % 2));
    automatic int rret0, unexp0, to0, ur0, mrd0, exp_unexp, cut0;
    automatic int wret0, wirq0, rirq0, exp_irq;
    automatic int zone = PLUS_DMA_ADDR64 ? (p + p / 3) % 3 : 0;  // below 4 GB, above, across
    if (size > 4096) size = 4096;
    mps  = 13'(128 << (urnd() % 2));
    mrrs = 13'(128 << (urnd() % 3));
    unique case (zone)
      1: begin  // RAM above 4 GB, as a Raspberry Pi CM5's
        tx_base = 64'h10_1000_0000;
        rx_base = 64'h10_2000_0000;
        stride  = 4096;
      end
      2: begin  // the middle buffer from a page below 4 GB (8 GB) on: across it
        stride  = 8192;
        size    = 4096 + 8 * (1 + urnd() % 512);
        tx_base = 64'h1_0000_0000 - 64'(stride * (nbuf / 2) + 4096);
        rx_base = 64'h2_0000_0000 - 64'(stride * (nbuf / 2) + 4096);
      end
      default: begin
        tx_base = 64'h1000_0000;
        rx_base = 64'h2000_0000;
        stride  = 4096;
      end
    endcase
    // TX buffers: random data; RX buffers: cleared
    for (int b = 0; b < nbuf; b++) begin
      for (int k = 0; k < size / 4; k++) begin
        mem[(tx_base>>2)+64'(b*stride/4+k)] = urnd();
        mem[(rx_base>>2)+64'(b*stride/4+k)] = 32'h0;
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
      push(wr, rx_base + 64'(stride * b), size, irq_dis);
      push(rr, tx_base + 64'(stride * b), size, irq_dis);
    end
    wret0 = n_wret;
    wirq0 = n_wirq;
    rirq0 = n_rirq;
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
      fail_lost = early | (urnd() % 2);
      fail_in   = urnd() % (nbuf * per);
      if (urnd() % 2) fail_in = per * (1 + urnd() % nbuf) - 1;  // a buffer's last read
    end
    wr.loop_prog_n = loop;
    rr.loop_prog_n = loop;
    wr.enable = 1'b1;
    @(posedge clk);
    rr.enable = 1'b1;
    // run: every buffer once (Prog), or the ring two times round (Loop); cut:
    // a buffer written, then the Writer's enable dropped at a MemWr's pick
    cut0 = n_cut;
    fork
      begin
        if (cut) begin
          wait (n_wret - wret0 >= 1);
          aim_cut = 1;
          wait (n_cut != cut0);
        end
        else begin
          wait (bad ? (early ? fail_buf >= 0 : n_to + n_ur != to0 + ur0) : n_wret - wret0 >= (loop ? 2 * nbuf : nbuf));
        end
      end
      begin
        repeat (2000000) @(posedge clk);
        $error("phase %0d: timeout, %0d of %0d buffers written", p, n_wret - wret0, loop ? 2 * nbuf : nbuf);
        errors++;
      end
    join_any
    disable fork;
    aim_cut = 0;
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
    if (!bad && !loop && (r_ls[15:0] != 16'(nbuf) || w_ls[15:0] != 16'(nbuf) || r_level != '0 || w_level != '0)) begin
      $error("phase %0d: loop status index %0d / %0d, levels %0d / %0d; expected %0d, 0", p,
             r_ls[15:0], w_ls[15:0], r_level, w_level, nbuf);
      errors++;
    end
    if (loop && !cut && (r_level != LW'(nbuf) || w_level != LW'(nbuf))) begin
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
    // every RX buffer equal to its TX buffer (cut: stopped mid-ring, none)
    if (cut) begin
      nbuf = 0;
      what = ", the Writer stopped at a MemWr's pick";
    end
    for (int b = 0; b < nbuf; b++) begin
      for (int k = 0; k < size / 4; k++) begin
        automatic logic [31:0] t = mem[(tx_base>>2)+64'(b*stride/4+k)];
        automatic logic [31:0] r = mem[(rx_base>>2)+64'(b*stride/4+k)];
        if (r !== t) begin
          $error("phase %0d: buffer %0d DW %0d: 0x%08h, expected 0x%08h", p, b, k, r, t);
          errors++;
          break;
        end
      end
    end
    if (bad) what = early ? ", a read lost, stopped at once" : fail_lost ? ", a read lost" : ", a read refused";
    $display("tb_dma_loop: phase %0d: %0d buffers of %0d bytes, %s, MPS %0d, MRRS %0d%s, TX at 0x%0h", p, nbuf,
             size, loop ? "Loop" : "Prog", mps, mrrs, what, tx_base);
  endtask

  initial begin
    if ($value$plusargs("seed=%d", seed)) begin
    end
    if ($value$plusargs("phases=%d", n_phases)) begin
    end
    repeat (5) @(posedge clk);
    rst_n <= 1'b1;
    repeat (3) @(posedge clk);
    for (int p = 0; p < n_phases; p++) phase(p);
    $display("tb_dma_loop: seed %0d, %0d MRd, %0d MemWr; %0d Reader and %0d Writer retirements, %0d and %0d IRQs",
             seed, n_mrd, n_mwr, n_rret, n_wret, n_rirq, n_wirq);
    $display("tb_dma_loop: %0d reads timed out, %0d refused, %0d answered late; %0d Writer stops at a MemWr's pick",
             n_to, n_ur, n_late, n_cut);
    if (n_phases >= 2 && n_cut == 0) begin
      $error("no Writer stop at a MemWr's pick (B1) was aimed");
      errors++;
    end
    $display("tb_dma_loop: %0d-bit addresses, %0d TLPs with a 4-DW header, %0d buffers across 4 GB", DMA_ADDR_W,
             n_4dw, n_cross);
    if (PLUS_DMA_ADDR64 && n_phases >= 3 && (n_4dw == 0 || n_cross == 0)) begin
      $error("64-bit addresses: no TLP above 4 GB, or no buffer across it");
      errors++;
    end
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
