// SPDX-FileCopyrightText: 2026 Chili.CHIPS
//
// SPDX-License-Identifier: BSD-3-Clause

//==========================================================================
// openCologne-PCIE * NLnet-sponsored open-source implementation
//--------------------------------------------------------------------------
// Description:
//   tb_dma_tags: dma_tags against a host model. MRRS 128, 256 or 512 by
//   seed (seed % 3), so 8, 8 or 4 slots. Random read requests, 8-byte
//   aligned, 2 DWs to MRRS. The host answers each in CplDs split at
//   its RCB (64 or 128 bytes, by request), the CplDs of different tags
//   interleaved, with gaps between beats. Some requests fail:
//     - Unsupported Request, Completer Abort or a poisoned CplD, at once or
//       after part of the data;
//     - lost: the host stops answering, and the request must time out, not
//       too soon. The host then sends the rest after all, late: dropped;
//     - slow: the host goes on at about the time the request times out, so a
//       CplD may cross it: all the data, or an error, but no wrong data.
//   Some Completions fit no request: an unused tag, or the next part of a
//   real one with a wrong Requester ID, Byte Count, Lower Address, Length,
//   tag or no data. They must change nothing. An MRd taken waits in a TX
//   queue, as in the TL, before it is sent (sent, sent_tag), and is held
//   there while Bus Master Enable (bme, the TL's) is 0. At the end: no
//   timeout while to_en is 0, and one once it is 1; a read sent, then Bus
//   Master Enable cleared: it times out (U5, Base 2.8); reads held in the
//   TX queue while it is 0: no timeout, until sent; one the TL drops then
//   (sent_drop) fails at once. Transactions Pending (pend, 7.8.5) only from send
//   to Completion or timeout: not for a read held or dropped, nor for data
//   the Reader has not taken. Random back-pressure on
//   the MRd and on the data out. Every beat out is checked against host
//   memory, in request order. Last, MRRS changes while reads are queued: a
//   request cut at the old MRRS still fits its slot.
//==========================================================================

module tb_dma_tags
  import top_pkg::*;
  import dma_pkg::*;
  import tl_pkg::*;
  import trn_pkg::*;
  import rnd_pkg::*;
;

  localparam int CLK_PERIOD = 10;
  localparam int TAGS = DMA_TAGS;  // top_pkg's
  localparam int MAX_DW = DMA_MAX_DW;
  localparam int CW = $clog2(MAX_DW) + 1;
  localparam int TO_W = 11;
  localparam int TO_MIN = 2 * (1 << TO_W);  // clocks to a Completion Timeout
  localparam int TO_MAX = 3 * (1 << TO_W);
  localparam pcie_id_t REQ_ID = '{bus: 8'h05, device: 5'd3, func: 3'd0};

  int unsigned seed = 1;
  logic [12:0] mrrs = 13'd512;  // by seed
  int          n_reqs = 2000;

  logic        clk = 1'b0;
  logic        rst_n = 1'b0;

  always #(CLK_PERIOD / 2 * 1ns) clk = ~clk;

  logic          req_vld = 1'b0;
  logic          req_rdy;
  dma_addr_t     req_addr = '0;
  logic [CW-1:0] req_dw = '0;
  logic          mrd_vld;
  logic          mrd_rdy = 1'b0;
  dma_addr_t     mrd_addr;
  logic [CW-1:0] mrd_dw;
  logic   [ 7:0] mrd_tag;
  logic          out_vld;
  logic          out_rdy = 1'b0;
  logic   [63:0] out_dat;
  logic          out_last;
  logic          out_err;
  logic          to_en = 1'b1;
  logic          bme = 1'b1;  // the TL sends the MRds held in its TX queue
  logic          sent = 1'b0;
  logic          sent_drop = 1'b0;  // ... dropped, as the TL does without Bus Master Enable
  logic   [ 7:0] sent_tag = '0;
  logic          pend;
  cpl_err_t      cpl_err;

  localparam core_rx_user_t CPL_USER = '{dma_csr: 1'b0, cpl: 1'b1, bar_hit: '0};  // a Completion
  axis_if #(.DATA_W(TRN_DATA_W), .USER_W($bits(core_rx_user_t))) cpl ();  // Completions, as dma_top passes them on

  // the bench's flat signals on the DUT's streams
  axis_if #(.DATA_W(DMA_REQ_W)) req ();
  axis_if #(.DATA_W(DMA_MRD_W)) mrd ();
  axis_if #(.DATA_W(DMA_RD_W)) out ();
  dma_mrd_t    mrd_w;
  dma_rd_dat_t out_w;

  assign req.tvalid = req_vld;
  assign req.tdata  = DMA_REQ_W'(dma_req_t'{addr: req_addr, dw: req_dw});
  // a word a beat: no tkeep, tuser or tlast
  assign req.tkeep = '1;
  assign req.tuser = '0;
  assign req.tlast = 1'b1;
  assign req_rdy    = req.tready;
  assign mrd_w      = dma_mrd_t'(mrd.tdata);
  assign mrd_vld    = mrd.tvalid;
  assign mrd_addr   = mrd_w.addr;
  assign mrd_dw     = mrd_w.dw;
  assign mrd_tag    = mrd_w.tag;
  assign mrd.tready = mrd_rdy;
  assign out_w      = dma_rd_dat_t'(out.tdata);
  assign out_vld    = out.tvalid;
  assign out_dat    = out_w.dat;
  assign out_last   = out_w.last;
  assign out_err    = out_w.err;
  assign out.tready = out_rdy;

  dma_tags #(
      .TAGS (TAGS),
      .TO_W (TO_W)
  ) dut (
      .clk       (clk),
      .rst_n     (rst_n),
      .id        (REQ_ID),
      .mrrs_bytes (mrrs),
      .to_en     (to_en),
      .sent      (sent),
      .sent_drop (sent_drop),
      .sent_tag  (sent_tag),
      .s_axis_req (req),
      .m_axis_mrd (mrd),
      .cpl       (cpl),
      .m_axis_rd  (out),
      .pend      (pend),
      .cpl_err   (cpl_err)
  );

  // host memory: the little-endian DW at byte address a
  function automatic logic [31:0] mem_dw(input logic [31:0] a);
    return {a[17:2] ^ 16'h5A5A, a[17:2]};
  endfunction

  // ---- Requests ------------------------------------------------------------

  typedef enum {
    M_OK,
    M_UR,
    M_CA,
    M_EP,    // poisoned
    M_LOST,
    M_SLOW
  } how_e;

  typedef struct {
    logic [31:0] addr;
    int          dw;
    how_e        how;  // how the host answers it
    int          at;   // the clock it went out, -1 until sent
    int          tag;
    bit          drop;  // the TL dropped it: it fails at once
  } req_t;

  req_t exp_q[$];  // in request order, for the checker

  typedef struct {
    int          tag;
    logic [31:0] addr;
    int          dw;
    int          sent;   // DWs sent so far
    int          stop;   // it fails, or stops, after these DWs
    int          rcb;
    how_e        how;
    int          go_at;  // M_SLOW: goes on at this clock; M_LOST: sent late
    bit          late;   // M_LOST: the request was given up
  } job_t;

  job_t jobs[$];
  job_t held[$];  // MRds in the TL's TX queue, not yet sent
  int   now = 0;
  int   issued = 0;
  int   errors = 0;
  int   n_unexp_sent = 0;
  int   n_unexp_may = 0;  // CplDs of slow requests: unexpected if they timed out
  int   n_unexp_seen = 0;
  int   n_how[6] = '{0, 0, 0, 0, 0, 0};
  int   n_ur = 0, n_ca = 0, n_ep = 0, n_to = 0;
  int   n_wrong = 0;
  int   n_late = 0;
  int   n_slow_ok = 0;
  int   n_cpl = 0;
  int   max_live = 0;
  int   max_q = 0;  // the DUT's reads out, at most: its slots

  always @(posedge clk) if (rst_n && int'(dut.q_cnt) > max_q) max_q = int'(dut.q_cnt);
  bit   all_lost = 0;  // the end: no answer to any request
  bit   all_ok = 0;  // ... then every request answered in full
  bit   out_hold = 0;  // ... and no data taken
  bit   drop_rd = 0;  // ... and the TX queue drops its head without Bus Master Enable

  always @(posedge clk) now++;

  // the request side: random requests, random MRd back-pressure
  always @(posedge clk) begin
    if (rst_n) begin
      // the TX queue: the oldest MRd goes to the link, while Bus Master Enable
      sent      <= 1'b0;
      sent_drop <= 1'b0;
      if (drop_rd && !bme && held.size() != 0) begin  // never on the link: the host never sees it
        automatic job_t j = held.pop_front();
        foreach (exp_q[i]) begin
          if (exp_q[i].tag == j.tag && exp_q[i].at < 0) begin
            exp_q[i].at   = now;
            exp_q[i].drop = 1;
          end
        end
        sent      <= 1'b1;
        sent_drop <= 1'b1;
        sent_tag  <= 8'(j.tag);
      end
      else if (bme && held.size() != 0 && (urnd() % 3) == 0) begin
        automatic job_t j = held.pop_front();
        j.go_at = now + TO_MIN - 100 + urnd() % (TO_MAX - TO_MIN + 100);
        foreach (exp_q[i]) begin
          if (exp_q[i].tag == j.tag && exp_q[i].at < 0) exp_q[i].at = now;
        end
        jobs.push_back(j);
        sent     <= 1'b1;
        sent_tag <= 8'(j.tag);
      end
      mrd_rdy <= (urnd() % 4) != 0;
      if (mrd_vld && mrd_rdy) begin
        automatic req_t r;
        automatic job_t j;
        automatic int   d = urnd() % 160;
        foreach (held[i]) begin
          if (held[i].tag == int'(mrd_tag)) begin
            $error("tag %0d given out while held", mrd_tag);
            errors++;
          end
        end
        foreach (jobs[i]) begin
          if (jobs[i].tag == int'(mrd_tag)) begin
            $error("tag %0d given out while busy, or before its late Completion", mrd_tag);
            errors++;
          end
        end
        if (mrd_tag > 8'd31) begin
          $error("tag %0d: more than 5 bits", mrd_tag);
          errors++;
        end
        r.addr = 32'(mrd_addr);
        r.dw   = mrd_dw;
        r.at   = -1;
        r.drop = 0;
        r.tag  = int'(mrd_tag);
        r.how  = all_ok ? M_OK : (all_lost || d < 2) ? M_LOST : (d < 4) ? M_SLOW : (d < 9) ? M_UR : (d < 12) ? M_CA : (d < 15) ? M_EP : M_OK;
        exp_q.push_back(r);
        n_how[r.how]++;
        j.tag   = int'(mrd_tag);
        j.addr  = 32'(mrd_addr);
        j.dw    = mrd_dw;
        j.sent  = 0;
        j.stop  = (urnd() % 2) ? 0 : urnd() % int'(mrd_dw);
        j.rcb   = 64 << (urnd() % (int'(PCIE_MPS_SZ) + 2));  // up to ours: several RCBs in a CplD
        j.how   = r.how;
        j.go_at = 0;  // set when sent
        j.late  = 0;
        held.push_back(j);
        issued++;
      end
      if (!req_vld || req_rdy) begin
        if (issued + (req_vld && req_rdy) < n_reqs && (urnd() % 3) != 0) begin
          req_vld  <= 1'b1;
          req_addr <= dma_addr_t'({urnd() % 32'h1_0000} & ~32'h7);
          req_dw   <= CW'(2 * (1 + urnd() % (int'(mrrs) / 8)));
        end
        else begin
          req_vld <= 1'b0;
        end
      end
    end
  end

  // ---- The host: CplDs -----------------------------------------------------------

  bit host_stop = 0;  // the end: the host finishes its TLP and stops

  // A TLP on cpl, beat by beat; a beat moves when tvalid and tready
  task automatic send_tlp(input logic [31:0] dws[$]);
    for (int k = 0; k < dws.size(); k += 2) begin
      automatic logic [63:0] b = {(k + 1 < dws.size()) ? dws[k+1] : 32'h0, dws[k]};  // first DW in [31:0]
      while ((urnd() % 5) == 0) begin  // a gap
        cpl.tvalid <= 1'b0;
        @(posedge clk);
      end
      cpl.tdata  <= b;
      cpl.tlast  <= (k + 2 >= dws.size());
      cpl.tvalid <= 1'b1;
      @(posedge clk);  // dma_tags takes every beat: cpl.tready is checked below
    end
    cpl.tvalid <= 1'b0;
    cpl.tlast  <= 1'b0;
  endtask

  function automatic logic [31:0] cpl_dw0(input bit data, input int n);
    dw0_t d;
    d          = '0;
    d.fmt      = data ? TLP_FMT_3DW_DATA : TLP_FMT_3DW;
    d.tlp_type = TLP_TYPE_CPL;
    d.length   = tlp_len_t'(n);
    return d;
  endfunction

  function automatic logic [31:0] cpl_dw1(input cpl_status_e st, input int bc);
    dw1_cpl_t d;
    d            = '0;
    d.cpl_status = st;
    d.byte_count = 12'(bc);
    return d;
  endfunction

  function automatic logic [31:0] cpl_dw2(input int tag, input logic [6:0] la);
    dw2_cpl_t d;
    d            = '0;
    d.requester_id = REQ_ID;
    d.tag        = 8'(tag);
    d.lower_addr = la;
    return d;
  endfunction

  // the DWs of a job's next CplD
  function automatic int part_dw(input job_t j);
    automatic int a = int'(j.addr) + 4 * j.sent;
    automatic int n = (j.rcb - a % j.rcb) / 4;
    return (n > j.dw - j.sent) ? j.dw - j.sent : n;
  endfunction

  // it fails, or stops, here: at its last CplD at the latest
  function automatic bit at_stop(input job_t j);
    return (j.sent >= j.stop) || (j.sent + part_dw(j) == j.dw);
  endfunction

  initial begin
    cpl.tvalid  = 1'b0;
    cpl.tlast   = 1'b0;
    cpl.tdata   = '0;
    cpl.tkeep   = '1;
    cpl.tuser   = CPL_USER;
    @(posedge rst_n);
    while (!host_stop) begin
      automatic int t[$];
      automatic int live = 0;
      for (int i = 0; i < jobs.size(); i++) begin
        if (!jobs[i].late) live++;
        if (jobs[i].how == M_LOST && !jobs[i].late && at_stop(jobs[i])) continue;
        if (jobs[i].how == M_SLOW && at_stop(jobs[i]) && now < jobs[i].go_at) continue;
        if (jobs[i].late && now < jobs[i].go_at) continue;
        t.push_back(i);
      end
      if (live > max_live) max_live = live;
      if ((urnd() % 50) == 0) begin  // a Completion for no request
        automatic logic [31:0] d[$];
        d.push_back(cpl_dw0(1, 2));
        d.push_back(cpl_dw1(CPL_SC, 8));
        d.push_back(cpl_dw2(32 + urnd() % 224, 7'h0));
        d.push_back(32'hBAD0_0000);
        d.push_back(32'hBAD0_0001);
        n_unexp_sent++;
        send_tlp(d);
      end
      else if (t.size() == 0 || (urnd() % 3) == 0) begin
        @(posedge clk);
      end
      else begin
        automatic int          i = t[urnd() % t.size()];
        automatic job_t        j = jobs[i];
        automatic logic [31:0] d[$];
        automatic logic [31:0] a = j.addr + 32'(j.sent * 4);
        automatic int          left = j.dw - j.sent;
        automatic int          n = part_dw(j);
        automatic dw0_t        h0;
        automatic dw1_cpl_t    h1;
        automatic dw2_cpl_t    h2;
        h0 = dw0_t'(cpl_dw0(1, n));
        h1 = dw1_cpl_t'(cpl_dw1(CPL_SC, left * 4));
        h2 = dw2_cpl_t'(cpl_dw2(j.tag, a[6:0]));
        if (j.how == M_OK && (urnd() % 24) == 0) begin  // this part, with one thing wrong
          automatic int w = urnd() % 8;
          case (w)
            0:       h1.byte_count = h1.byte_count + 12'd4;
            1:       h1.byte_count = h1.byte_count - 12'd4;
            2:       h2.lower_addr = h2.lower_addr ^ (7'h4 << (urnd() % 5));
            3:       h2.requester_id = pcie_id_t'(16'(h2.requester_id) ^ (16'h1 << (urnd() % 16)));
            4:       h2.tag = h2.tag ^ (8'h4 << (urnd() % 6));  // the buffer's number right
            5: begin  // longer than its Byte Count
              n         = left + 1 + urnd() % 4;
              h0.length = tlp_len_t'(n);
            end
            6: begin  // Successful, no data
              n  = 0;
              h0 = dw0_t'(cpl_dw0(0, 0));
            end
            default: begin  // UR, for another Requester
              n                 = 0;
              h0                = dw0_t'(cpl_dw0(0, 0));
              h1.cpl_status     = CPL_UR;
              h2.requester_id.device = h2.requester_id.device + 5'd1;
            end
          endcase
          d.push_back(h0);
          d.push_back(h1);
          d.push_back(h2);
          for (int k = 0; k < n; k++) d.push_back(32'hBAD1_0000 + 32'(k));
          n_wrong++;
          n_unexp_sent++;
        end
        else if (at_stop(j) && (j.how == M_UR || j.how == M_CA)) begin
          h0            = dw0_t'(cpl_dw0(0, 0));
          h1.cpl_status = (j.how == M_UR) ? CPL_UR : CPL_CA;
          d.push_back(h0);
          d.push_back(h1);
          d.push_back(h2);
          jobs.delete(i);
        end
        else begin
          if (at_stop(j) && j.how == M_EP) h0.ep = 1'b1;
          d.push_back(h0);
          d.push_back(h1);
          d.push_back(h2);
          for (int k = 0; k < n; k++) begin
            d.push_back(dw_byte_swap(mem_dw(a + 32'(4 * k))));  // on the wire: byte A first
          end
          if (j.late) begin
            n_late++;
            n_unexp_sent++;
          end
          else if (j.how == M_SLOW && now + 300 >= j.go_at) n_unexp_may++;
          jobs[i].sent += n;
          if (jobs[i].sent == j.dw || h0.ep) jobs.delete(i);
        end
        send_tlp(d);
        n_cpl++;
      end
    end
  end

  // ---- The checker -------------------------------------------------------------

  int k_beat = 0;  // the beat of the head request
  int checked = 0;

  always @(posedge clk) begin
    if (rst_n) begin
      out_rdy <= !out_hold && (urnd() % 4) != 0;
      if (cpl_err.unexpected) n_unexp_seen++;
      if (cpl_err.ur) n_ur++;
      if (cpl_err.ca) n_ca++;
      if (cpl_err.poisoned) n_ep++;
      if (cpl_err.timeout) n_to++;
      if (cpl.tvalid && !cpl.tready) begin
        $error("cpl.tready low");
        errors++;
      end
      if (out_vld && out_rdy) begin
        if (exp_q.size() == 0) begin
          $error("data out with no request");
          errors++;
        end
        else begin
          automatic req_t r = exp_q[0];
          if (out_err) begin  // data may have gone out before it
            if (r.how == M_OK || !out_last) begin
              $error("request 0x%08h (%0d DW, %s): an error, last %0d", r.addr, r.dw, r.how.name(), out_last);
              errors++;
            end
            if ((r.how == M_LOST || r.how == M_SLOW) && !r.drop && now - r.at < TO_MIN) begin
              $error("request 0x%08h timed out after %0d clocks, at least %0d expected", r.addr, now - r.at, TO_MIN);
              errors++;
            end
            if (r.how == M_LOST) begin  // now the host sends the rest
              foreach (jobs[i]) begin
                if (jobs[i].how == M_LOST && jobs[i].addr == r.addr && !jobs[i].late) begin
                  jobs[i].late  = 1;
                  jobs[i].go_at = now + urnd() % 400;
                  break;
                end
              end
            end
            k_beat = 0;
            void'(exp_q.pop_front());
            checked++;
          end
          else begin
            automatic logic [31:0] a = r.addr + 32'(8 * k_beat);
            automatic logic [63:0] e = {mem_dw(a + 32'h4), mem_dw(a)};
            automatic bit          last = (2 * (k_beat + 1) == r.dw);
            if (out_dat !== e || out_last !== last || out_err) begin
              $error("request 0x%08h (%0d DW) beat %0d: got %h last %0d err %0d, expected %h last %0d", r.addr,
                     r.dw, k_beat, out_dat, out_last, out_err, e, last);
              errors++;
            end
            k_beat++;
            if (last) begin
              k_beat = 0;
              if (r.how != M_OK && r.how != M_SLOW) begin
                $error("request 0x%08h (%0d DW, %s): no error", r.addr, r.dw, r.how.name());
                errors++;
              end
              if (r.how == M_SLOW) n_slow_ok++;
              void'(exp_q.pop_front());
              checked++;
            end
          end
        end
      end
    end
  end

  initial begin
    if ($value$plusargs("seed=%d", seed)) begin
    end
    if ($value$plusargs("reqs=%d", n_reqs)) begin
    end
    mrrs = 13'(128 << (seed % 3));
    repeat (5) @(posedge clk);
    rst_n <= 1'b1;
    fork
      wait (checked == n_reqs);
      begin
        repeat (600 * n_reqs + 10 * TO_MAX) @(posedge clk);
        $error("timeout: %0d of %0d requests checked", checked, n_reqs);
        errors++;
      end
    join_any
    disable fork;
    // the Completion Timeout off: a lost request waits on; on again, it ends
    while (jobs.size() != 0 || held.size() != 0) @(posedge clk);  // the late ones are out
    to_en    = 1'b0;
    all_lost = 1;
    n_reqs   = n_reqs + 1;
    repeat (3 * TO_MAX) @(posedge clk);
    if (checked == n_reqs || !pend) begin
      $error("a Completion Timeout while disabled, or no request pending (%0d)", pend);
      errors++;
    end
    to_en = 1'b1;
    repeat (TO_MAX + 200) @(posedge clk);
    if (checked != n_reqs || pend) begin
      $error("no Completion Timeout once enabled again, or a request still pending (%0d)", pend);
      errors++;
    end
    while (jobs.size() != 0) @(posedge clk);
    // (a) a read sent, then Bus Master Enable cleared, its Completion lost: it
    // times out all the same, and Transactions Pending clears (U5, Base 2.8)
    n_reqs = n_reqs + 1;
    while (held.size() == 0 && jobs.size() == 0) @(posedge clk);  // taken
    while (held.size() != 0) @(posedge clk);  // sent
    bme = 1'b0;
    repeat (TO_MAX + 200) @(posedge clk);
    if (checked != n_reqs || pend) begin
      $error("(a) a read sent, then Bus Master Enable 0: no Completion Timeout (%0d of %0d checked, pending %0d)",
             checked, n_reqs, pend);
      errors++;
    end
    while (jobs.size() != 0) @(posedge clk);
    // (b) reads held in the TX queue while Bus Master Enable is 0: not
    // outstanding, no timeout, not pending (7.8.5); sent once it is 1 again,
    // then pending until they time out
    n_reqs = n_reqs + 2;
    repeat (3 * TO_MAX) @(posedge clk);
    if (checked == n_reqs || held.size() != 2 || pend) begin
      $error("(b) reads held, not sent: %0d checked of %0d, %0d held, pending %0d: a Completion Timeout",
             checked, n_reqs, held.size(), pend);
      errors++;
    end
    bme = 1'b1;
    while (held.size() != 0) @(posedge clk);
    repeat (2) @(posedge clk);
    if (!pend) begin
      $error("(b) the reads sent: not pending");
      errors++;
    end
    repeat (TO_MAX + 400) @(posedge clk);
    if (checked != n_reqs || pend) begin
      $error("(b) the reads sent at last: no Completion Timeout (%0d of %0d checked, pending %0d)", checked,
             n_reqs, pend);
      errors++;
    end
    while (jobs.size() != 0) @(posedge clk);
    // (d) a read the TL drops without Bus Master Enable: never on the link,
    // so not pending (7.8.5); it fails at once, no timeout
    bme     = 1'b0;
    drop_rd = 1;
    n_reqs  = n_reqs + 1;
    while (issued != n_reqs || held.size() != 0) @(posedge clk);
    repeat (2) @(posedge clk);
    if (pend) begin
      $error("(d) a read dropped: pending");
      errors++;
    end
    repeat (200) @(posedge clk);
    if (checked != n_reqs || pend) begin
      $error("(d) a read dropped: not failed at once (%0d of %0d checked, pending %0d)", checked, n_reqs, pend);
      errors++;
    end
    drop_rd = 0;
    bme     = 1'b1;
    // (c) the Reader stopped: reads completed, their data waits in the
    // buffers. Nothing is outstanding, so not pending (7.8.5)
    all_lost = 0;
    all_ok   = 1;
    out_hold = 1;
    n_reqs   = n_reqs + 3;
    while (issued != n_reqs || held.size() != 0 || jobs.size() != 0) @(posedge clk);
    repeat (200) @(posedge clk);  // the last CplD in
    if (checked == n_reqs || pend) begin
      $error("(c) reads completed, data not taken: %0d of %0d checked, pending %0d", checked, n_reqs, pend);
      errors++;
    end
    out_hold = 0;
    while (checked != n_reqs) @(posedge clk);
    // (e) the host changes MRRS while reads are queued: a request cut at the
    // old MRRS still fits its slot, and every read completes
    begin : e_mrrs
      int          q_was;
      logic [12:0] mrrs_was;
      q_was    = max_q;
      mrrs_was = mrrs;
      n_reqs   = n_reqs + 400;
      for (int k = 0; k < 60; k++) begin
        repeat (10 + urnd() % 80) @(posedge clk);
        mrrs = 13'(128 << (urnd() % 3));
      end
      while (checked != n_reqs) @(posedge clk);
      mrrs  = mrrs_was;
      max_q = q_was;
    end
    host_stop = 1;
    repeat (200) @(posedge clk);  // its last TLP
    if (n_unexp_seen < n_unexp_sent || n_unexp_seen > n_unexp_sent + n_unexp_may) begin
      $error("unexpected Completions: %0d sent and %0d that may be, %0d flagged", n_unexp_sent, n_unexp_may,
             n_unexp_seen);
      errors++;
    end
    if (n_ur != n_how[M_UR] || n_ca != n_how[M_CA] || n_ep != n_how[M_EP]) begin
      $error("cpl_err: UR %0d of %0d, CA %0d of %0d, poisoned %0d of %0d", n_ur, n_how[M_UR], n_ca, n_how[M_CA],
             n_ep, n_how[M_EP]);
      errors++;
    end
    if (n_to == 0 || n_to > n_how[M_LOST] + n_how[M_SLOW] || n_late == 0 || n_wrong == 0) begin
      $error("%0d timeouts for %0d lost and %0d slow, %0d late and %0d wrong CplDs", n_to, n_how[M_LOST],
             n_how[M_SLOW], n_late, n_wrong);
      errors++;
    end
    if (max_q != ((DMA_RD_BUF_DW / (int'(mrrs) / 4) > TAGS) ? TAGS : DMA_RD_BUF_DW / (int'(mrrs) / 4))) begin
      $error("up to %0d reads out: not the slots at MRRS %0d", max_q, mrrs);
      errors++;
    end
    $display("tb_dma_tags: seed %0d, MRRS %0d, %0d reads, %0d CplDs, up to %0d tags in use", seed, mrrs,
             checked, n_cpl, max_q);
    $display("tb_dma_tags: failed: %0d UR, %0d CA, %0d poisoned, %0d lost; %0d slow, %0d of them completed", n_ur,
             n_ca, n_ep, n_how[M_LOST], n_how[M_SLOW], n_slow_ok);
    $display("tb_dma_tags: unexpected: %0d, of them %0d late and %0d wrong", n_unexp_seen, n_late, n_wrong);
    $display("%s", (errors == 0) ? "TEST PASSED" : $sformatf("TEST FAILED: %0d error(s)", errors));
    $finish;
  end

endmodule : tb_dma_tags

// -----------------------------------------------------------------------------
// Project:     openCologne-PCIE
// Description: NLnet-sponsored open-source implementation
// Version:     1.0
// Date:        Dec 2, 2026
// -----------------------------------------------------------------------------
