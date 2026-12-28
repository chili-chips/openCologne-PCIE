// SPDX-FileCopyrightText: 2026 Chili.CHIPS
//
// SPDX-License-Identifier: BSD-3-Clause

//==========================================================================
// openCologne-PCIE * NLnet-sponsored open-source implementation
//--------------------------------------------------------------------------
// Description:
//   tb_tlp_tx: tlp_tx. Random TLPs from both sources (cpl_gen's kinds, and the
//   user's from the TX queue, with gaps), a host that gives credits back late and
//   sends UpdateFC, stale ones and DLLPs to ignore, a DLL that is ready or not,
//   Bus Master Enable that comes and goes, and links that go down between runs.
//   A model of the spec checks:
//     - every TLP goes out whole, once, in order per source, its last DW marked;
//       only a user's read that stepped aside without credit (the park) goes
//       out after later TLPs
//     - the credit gate (2.6.1.1): no TLP without the host's credits, and our count
//       of the credits used is exact; so is fc_nph, the NP header credits
//       left less the user's requests queued
//     - a Completion of ours does not pass the user's posted TLPs made before
//       its request came (2.4.1, D2a), and later ones do not hold it; a
//       request of the user is not sent without Bus Master Enable (7.5.1.1):
//       one at the head, or in the park, is dropped; a posted one flagged
//       with its source (wr_drop)
//     - neither source waits for ever, nor is passed more than twice in a row
//==========================================================================

module tb_tlp_tx
  import tl_pkg::*;
  import dll_pkg::*;
  import rnd_pkg::*;
;

  logic clk = 1'b0;
  always #16ns clk = ~clk;

  logic rst_n = 1'b0, dl_up = 1'b0, dl_inactive = 1'b1;
  fc_dllp_t rx_dllp = '0;
  // cpl_gen's beat, onto int_tlp (tuser: tl_src_user_t)
  typedef struct packed {
    logic        valid;
    logic        first;
    logic        last;
    logic        half;
    fc_class_e   fc_class;
    fc_data_t    data_credits;
    logic [63:0] data;
  } src_t;
  src_t int_src = '0;
  // a beat: the user's at the TX queue head, and the DUT's to the DLL
  typedef struct packed {
    logic        valid;
    logic        first;
    logic        last;
    logic [63:0] data;
  } beat_t;
  beat_t app_tx = '0;
  tl_txq_user_t app_info = '0;  // the head's fields, but first
  logic int_ready, app_tx_ready, tx_half, bme = 1'b1, tx_ready = 1'b0;
  axis_if #(.USER_W($bits(tl_src_user_t))) int_tlp ();
  assign int_tlp.tvalid = int_src.valid;
  assign int_tlp.tlast  = int_src.last;
  assign int_tlp.tkeep  = TLP_KEEP_ALL;
  assign int_tlp.tuser  = tl_src_user_t'{first: int_src.first, half: int_src.half, fc_class: int_src.fc_class,
                                         data_credits: int_src.data_credits};
  assign int_tlp.tdata  = int_src.data;
  assign int_ready      = int_tlp.tready;
  axis_if #(.USER_W($bits(tl_txq_user_t))) app_txq ();
  assign app_txq.tvalid = app_tx.valid;
  assign app_txq.tlast  = app_tx.last;
  assign app_txq.tkeep  = TLP_KEEP_ALL;
  assign app_txq.tuser  = tl_txq_user_t'{dma: app_info.dma, fc_class: app_info.fc_class, req: app_info.req,
                                         half: app_info.half, credits: app_info.credits, first: app_tx.first};
  assign app_txq.tdata  = app_tx.data;
  assign app_tx_ready   = app_txq.tready;
  logic room = 1'b1, in_tlp = 1'b0;  // the DLL model (below): a slot free; a TLP comes in
  logic rd_sent, rd_drop;  // a read went, or was dropped
  tx_src_t wr_drop;  // a posted request was dropped: whose
  logic app_p_in = 1'b0;  // a posted TLP of the user enters the queue
  logic app_np_in = 1'b0;  // ... a non-posted request
  logic [7:0] fc_nph;
  logic np_in = 1'b0, np_take = 1'b0, np_cpl = 1'b0;  // the host's non-posted requests
  beat_t tx;  // the DUT's beat, first as the DLL takes it: the one after tlast
  axis_if #(.USER_W(1)) tl_dll ();
  assign tx.valid      = tl_dll.tvalid;
  assign tx.first      = tl_dll.tvalid & ~in_tlp;
  assign tx.last       = tl_dll.tlast;
  assign tx.data       = wire_byte_swap(tl_dll.tdata);  // back to the TL's byte order
  assign tx_half       = tl_dll.tlast & keep_to_half(tl_dll.tkeep);
  assign tl_dll.tready = tx_ready;

  tlp_tx u_dut (
      .clk(clk), .rst_n(rst_n), .dl_up(dl_up), .dl_inactive(dl_inactive), .rx_dllp(rx_dllp),
      .s_axis_int(int_tlp), .s_axis_app(app_txq), .app_p_in(app_p_in), .app_np_in(app_np_in), .fc_nph(fc_nph), .np_in(np_in), .np_take(np_take), .np_cpl(np_cpl),
      .bus_master_enable(bme), .m_axis_tlp(tl_dll), .rd_sent(rd_sent), .rd_drop(rd_drop), .rd_tag(  /*LINT:OK*/),
      .wr_drop(wr_drop)
  );

  int errors = 0;
  int seed, n_tlps;
  task automatic fail(input string what);
    $display("[%0t] ERROR: %s", $time, what);
    errors++;
    if (errors > 15) begin
      $display("TEST FAILED");
      $finish;
    end
  endtask
  function automatic int rnd(input int n);
    return int'(urnd_range(n - 1));
  endfunction

  // Each read dropped shows rd_drop once, with rd_sent: its requester's
  // timer runs, and it is not pending (7.8.5). Checked out of reset only:
  // before the first clock in reset the flops hold their start values.
  int n_rd_drop = 0;
  int n_wr_drop[2] = '{default: 0};  // wr_drop: once per posted request dropped, [1] the DMA's
  always @(posedge clk) begin
    if (dl_up) begin
      if (rd_drop) n_rd_drop++;
      if (wr_drop.soc) n_wr_drop[0]++;
      if (wr_drop.dma) n_wr_drop[1]++;
      if (wr_drop.soc && wr_drop.dma) fail("wr_drop: both sources at once");
      if (rd_drop && !rd_sent) fail("rd_drop without rd_sent");
    end
  end

  // ---- The TLPs -------------------------------------------------------------------------------
  typedef struct {
    int          no;
    bit          app;      // the user's, else cpl_gen's
    fc_class_e   cls;
    bit          req;      // waits for Bus Master Enable
    int          credits;  // data credits
    bit          half;     // the last word has one DW
    int          at;       // made in this clock; a Completion: its request came
    int          show;     // cpl_gen's: shown from this clock
    int          bar;      // a Completion: the latest request before it was taken came; it waits for what is older
    bit          gone;     // a user's: it started, or is being dropped
    bit          parked;   // a user's read in the park: later TLPs may pass it
    bit          dma;      // a user's: the DMA's (tl_txq_user_t dma), whose a drop is
    logic [63:0] w[$];
  } tlp_t;

  tlp_t app_q[$], int_q[$];  // at each source, the head first
  tlp_t exp_app[$], exp_int[$];  // ... not out on tx yet
  int app_pos = 0, int_pos = 0;  // the head's next word
  int no = 0, n_app = 0, n_int = 0, made = 0, n_drop = 0, n_drop_np = 0, n_park = 0;
  int n_drop_src[2] = '{default: 0};  // Posted Requests dropped: [0] the SOC's, [1] the DMA's
  tlp_t pk;  // the read in the park
  bit pk_on = 1'b0;
  int now = 0;  // clocks
  int req_at[$];  // the host's non-posted requests waiting: when each came
  int req_last = 0;  // the latest request came
  bit making = 1'b0;  // the sources make TLPs
  int n_cls[3] = '{default: 0};

  function automatic tlp_t make(input bit app);
    tlp_t t;
    int hdr, dws, k;
    logic [31:0] dw0;
    t.no  = no++;
    t.app = app;
    t.at  = now;
    t.show = now;
    t.gone = 1'b0;
    t.parked = 1'b0;
    t.dma = app & (rnd(2) == 0);
    k     = rnd(100);
    hdr   = 3 + rnd(2);
    if (app) begin
      // MWr or Msg; MRd or a request with data; Cpl or CplD
      t.cls     = (k < 50) ? FC_P : (k < 75) ? FC_NP : FC_CPL;
      t.req     = (t.cls == FC_NP) | ((t.cls == FC_P) & (rnd(4) != 0));
      t.credits = (rnd(5) == 0) ? 0 : 1 + ((rnd(3) == 0) ? rnd(16) : rnd(2));
    end
    else begin
      // Cpl, CplD, Message, MSI
      t.cls     = (k < 60) ? FC_CPL : FC_P;
      t.req     = 1'b0;
      t.credits = rnd(2);
      if (t.cls == FC_P && t.credits == 0) hdr = 4;
    end
    dws    = (t.credits == 0) ? 0 : (t.credits - 1) * 4 + 1 + rnd(4);
    t.half = (hdr + dws) % 2 == 1;
    // DW0's Fmt bit 30: a user's request without data is a read of 2 words
    dw0 = 32'(urnd());
    if (app && t.cls == FC_NP) dw0[30] = (t.credits != 0);
    t.w.push_back({app ? 4'hA : 4'h1, 28'(t.no), dw0});
    for (int i = 1; i < (hdr + dws + 1) / 2; i++) t.w.push_back({32'(urnd()), 32'(urnd())});
    n_cls[t.cls]++;
    return t;
  endfunction

  // ---- The host's credits -------------------------------------------------------------------
  // Counted for ever (no wrap): advertised (CREDIT_LIMIT) and used (CREDITS_CONSUMED)
  bit [2:0] inf_h, inf_d;
  bit [2:0] known;  // its InitFC has come
  bit init_phase = 1'b0;  // DL_Init: the InitFCs, no UpdateFC
  int adv_h[3], adv_d[3], used_h[3], used_d[3], free_h[3], free_d[3];
  typedef struct {
    int at;  // when the host frees it
    int c;
    int d;
  } held_t;
  held_t held[$];

  task automatic dllp(input dllp_type_e ty, input fc_class_e c, input int h, input int d);
    rx_dllp <= '{valid: 1'b1, packet_type: ty, update_type: c, cred: '{hdr: 8'(h), data: 12'(d)}};
  endtask

  // ---- The DLL: ready, but not inside a TLP nor the clock after its first word ----------------

  // ---- What the DUT saw last clock, and what is checked at each start ------------------------
  bit bme_prev = 1'b1;
  int n_cpl_pass = 0;  // Completions that went before later posted TLPs
  bit [1:0] elig_prev = '0;  // [1] app, [0] int: a head that may go, by the model
  int passed[2] = '{0, 0};  // TLPs of the other source since this one could go
  int stuck = 0, n_dllp_junk = 0;
  tlp_t cur;  // on tx
  bit in_cur = 1'b0;
  int cur_pos;

  // fc_nph: NP header credits left, less the user's requests queued (np_q),
  // as UG477 Table 5-14 shows them. It shows last clock's count.
  int np_q = 0;
  logic [7:0] nph_exp = '0;
  function automatic logic [7:0] nph_of(input bit inf, input logic [7:0] left, input int q);
    automatic int s = int'(left) - q;
    return (inf || s > 127) ? 8'h7F : (s < -128) ? 8'h80 : 8'(s);
  endfunction

  function automatic bit fits(input tlp_t t);
    return known[t.cls] && (inf_h[t.cls] || used_h[t.cls] + 1 <= adv_h[t.cls])
         && (inf_d[t.cls] || used_d[t.cls] + t.credits <= adv_d[t.cls]);
  endfunction

  // D2a: the user's posted TLPs made before clock t (later = 1: at t or after),
  // not yet started or dropped
  function automatic bit p_pending(input int t, input bit later);
    foreach (app_q[i]) if (app_q[i].cls == FC_P && !app_q[i].gone && ((app_q[i].at < t) != later)) return 1'b1;
    return 1'b0;
  endfunction

  // the user's TLP due next on tx: the oldest not parked (-1: none) ...
  function automatic int app_next();
    foreach (exp_app[i]) if (!exp_app[i].parked) return i;
    return -1;
  endfunction
  // ... and the parked read, which may come any time (-1: none)
  function automatic int app_parked();
    foreach (exp_app[i]) if (exp_app[i].parked) return i;
    return -1;
  endfunction

  always @(posedge clk) begin : world
    now++;
    if (dl_up) begin
      // ---- the count of credits used, exact (2.6.1.1) ----
      for (int c = 0; c < 3; c++) begin
        if (u_dut.fc[c].consumed.hdr != 8'(used_h[c]) || u_dut.fc[c].consumed.data != 12'(used_d[c]))
          fail($sformatf("class %0d: %0d/%0d credits used, expected %0d/%0d", c, u_dut.fc[c].consumed.hdr,
                         u_dut.fc[c].consumed.data, 8'(used_h[c]), 12'(used_d[c])));
      end
      if (fc_nph !== nph_exp) fail($sformatf("fc_nph %h, expected %h", fc_nph, nph_exp));
      nph_exp = nph_of(u_dut.fc[FC_NP].inf_hdr, u_dut.fc[FC_NP].limit.hdr - 8'(used_h[FC_NP]), np_q);
      np_q += int'(app_np_in);
      // ---- a TLP starts: the gate, the order, Bus Master Enable ----
      if (u_dut.start) begin
        automatic bit   a = (u_dut.cand == 1'b1);
        automatic bit   p = a & u_dut.pk_sel;  // from the park
        automatic tlp_t t;
        if (p ? !pk_on : a ? (app_q.size() == 0 || app_pos != 0) : (int_q.size() == 0 || int_pos != 0)) fail("a start without a TLP");
        else begin
          t = p ? pk : a ? app_q[0] : int_q[0];
          if (p) pk_on = 1'b0;
          if (!tx_ready) fail($sformatf("TLP %0d while the DLL is not ready", t.no));
          if (!fits(t)) fail($sformatf("TLP %0d, class %0d, %0d data credits: past the host's %0d/%0d (used %0d/%0d)",
                                       t.no, t.cls, t.credits, adv_h[t.cls], adv_d[t.cls], used_h[t.cls], used_d[t.cls]));
          used_h[t.cls]++;
          used_d[t.cls] += t.credits;
          if (a && t.req && t.cls == FC_NP) np_q--;
          if (!a && t.cls == FC_CPL && p_pending(t.at, 1'b0)) fail($sformatf("Completion %0d passed an earlier posted TLP", t.no));
          if (!a && t.cls == FC_CPL && p_pending(t.at, 1'b1)) n_cpl_pass++;
          if (a && !p) app_q[0].gone = 1'b1;
          if (a && t.req && !bme_prev) fail($sformatf("request %0d without Bus Master Enable", t.no));
          if (elig_prev[!a] && ++passed[!a] > 2) fail($sformatf("the %s source passed %0d times", a ? "int" : "app", passed[!a]));
          passed[a] = 0;
          stuck = 0;
        end
      end
      else if (elig_prev != '0 && tx_ready && !u_dut.sending && ++stuck > 8)
        fail($sformatf("a TLP that may go does not: %b, candidate %0d, verdict %b %b", elig_prev, u_dut.cand, u_dut.v_q, u_dut.ok_q));
      if (!(elig_prev[1] || elig_prev[0])) stuck = 0;

      // ---- what goes out on tx ----
      if (tx.valid) begin
        if (tx.first) begin
          automatic int i = app_next(), j = app_parked();
          if (in_cur) fail($sformatf("a TLP starts inside TLP %0d", cur.no));
          if (i >= 0 && tx.data == exp_app[i].w[0]) begin
            cur = exp_app[i];
            exp_app.delete(i);
          end
          else if (j >= 0 && tx.data == exp_app[j].w[0]) begin
            cur = exp_app[j];
            exp_app.delete(j);
          end
          else if (exp_int.size() != 0 && tx.data == exp_int[0].w[0]) cur = exp_int.pop_front();
          else begin
            fail($sformatf("TLP %h: not the next of either source", tx.data[63:32]));
            cur.w = '{tx.data};
          end
          in_cur  = 1'b1;
          cur_pos = 0;
        end
        else if (!in_cur) fail("a word outside a TLP");
        if (in_cur) begin
          if (tx.data !== cur.w[cur_pos]) fail($sformatf("TLP %0d, word %0d", cur.no, cur_pos));
          if (tx.last !== (cur_pos == cur.w.size() - 1)) fail($sformatf("TLP %0d: last %b at word %0d", cur.no, tx.last, cur_pos));
          if (tx_half !== (tx.last & cur.half)) fail($sformatf("TLP %0d: half %b", cur.no, tx_half));
          cur_pos++;
          if (tx.last) begin
            in_cur = 1'b0;
            held.push_back('{at: now + rnd(rnd(4) == 0 ? 200 : 30), c: cur.cls, d: cur.credits});
          end
        end
      end
      else if (tx_half) fail("half without a word");

      // ---- the sources: a word taken, the next one shown ----
      // a request of the user at the head or in the park, without Bus Master
      // Enable: dropped whole, never on tx
      if (u_dut.drop_go && u_dut.pk_sel) begin
        automatic int j = app_parked();
        if (!pk_on || bme || j < 0) fail("the park dropped: no read there, or Bus Master Enable on");
        else begin
          exp_app.delete(j);
          pk_on = 1'b0;
          n_drop_np++;
          np_q--;
        end
      end
      else if (u_dut.drop_go && app_pos == 0 && app_q.size() != 0) begin
        automatic int i = app_next();
        if (!(app_q[0].req && !bme)) fail($sformatf("TLP %0d dropped: not a request without Bus Master Enable", app_q[0].no));
        else if (i < 0 || exp_app[i].no != app_q[0].no) fail($sformatf("TLP %0d dropped out of order", app_q[0].no));
        else begin
          exp_app.delete(i);
          if (app_q[0].cls == FC_P) begin
            n_drop++;
            n_drop_src[app_q[0].dma]++;
          end
          else begin
            n_drop_np++;
            np_q--;
          end
          app_q[0].gone = 1'b1;
        end
      end
      // a read without an NP header credit steps aside, into the park
      if (u_dut.pk_go) begin
        automatic int i = app_next();
        if (app_pos != 0 || app_q.size() == 0 || pk_on) fail("a read parked: none at the head, or the park full");
        else if (!(app_q[0].req && app_q[0].cls == FC_NP && app_q[0].credits == 0 && bme))
          fail($sformatf("TLP %0d parked: not a read with Bus Master Enable", app_q[0].no));
        else if (i < 0 || exp_app[i].no != app_q[0].no) fail($sformatf("TLP %0d parked out of order", app_q[0].no));
        else begin
          exp_app[i].parked = 1'b1;
          pk    = app_q[0];
          pk_on = 1'b1;
          n_park++;
        end
      end
      if (app_tx_ready) begin
        if (!app_tx.valid) fail("app word taken that is not there");
        else if (++app_pos == app_q[0].w.size()) begin
          void'(app_q.pop_front());
          app_pos = 0;
        end
      end
      if (int_ready) begin
        if (!int_src.valid) fail("int word taken that is not there");
        else if (++int_pos == int_q[0].w.size()) begin
          void'(int_q.pop_front());
          int_pos = 0;
        end
      end
      app_p_in  <= 1'b0;
      app_np_in <= 1'b0;
      np_in     <= 1'b0;
      np_take  <= 1'b0;
      np_cpl   <= 1'b0;
      if (making && made < n_tlps) begin
        automatic bit taken = 1'b0;
        automatic int bar = req_last;
        if (app_q.size() < 4 && rnd(3) == 0) begin
          app_q.push_back(make(1));
          app_p_in  <= (app_q[$].cls == FC_P);
          app_np_in <= (app_q[$].cls == FC_NP) && app_q[$].req;
          exp_app.push_back(app_q[$]);
          made++;
          n_app++;
        end
        // the host's non-posted requests: up to 8 waiting (INIT_NPH)
        if (req_at.size() < 8 && rnd(6) == 0) begin
          np_in <= 1'b1;
          req_at.push_back(now);
          req_last = now;
        end
        // cpl_gen: idle a clock between TLPs. A Completion answers the oldest
        // request, taken a clock before it shows
        if (int_q.size() == 0 && !int_src.valid && rnd(4) == 0) begin
          automatic tlp_t t = make(0);
          if (t.cls != FC_CPL || (req_at.size() != 0 && req_at[0] < now)) begin
            if (t.cls == FC_CPL) begin
              t.at    = req_at.pop_front();
              t.show  = now + 1;
              t.bar   = bar;
              np_take <= 1'b1;
              np_cpl  <= 1'b1;
              taken   = 1'b1;
            end
            int_q.push_back(t);
            exp_int.push_back(t);
            made++;
            n_int++;
          end
          else n_cls[FC_CPL]--;  // no request to answer
        end
        // ... or the user's: a memory read
        if (!taken && req_at.size() != 0 && req_at[0] < now && rnd(8) == 0) begin
          void'(req_at.pop_front());
          np_take <= 1'b1;
        end
      end
      // a gap now and then, but a first word stays until it is taken (the TX queue)
      if (app_q.size() != 0 && ((app_tx.valid && app_tx.first && !app_tx_ready) || rnd(20) != 0)) begin
        automatic tlp_t t = app_q[0];
        app_tx <= '{valid: 1'b1, first: app_pos == 0, last: app_pos == t.w.size() - 1, data: t.w[app_pos]};
        // the TLP's fields are in its first word; the others carry noise there
        if (app_pos == 0) app_info <= '{dma: t.dma, fc_class: t.cls, req: t.req, half: t.half, credits: 9'(t.credits), first: 1'b0};
        else app_info <= '{dma: 1'(urnd()), fc_class: fc_class_e'(rnd(3)), req: 1'(urnd()), half: 1'(urnd()), credits: 9'(urnd()), first: 1'b0};
      end
      else app_tx <= '0;
      if (int_q.size() != 0 && int_q[0].show <= now) begin
        automatic tlp_t t = int_q[0];
        int_src <= '{valid: 1'b1, first: int_pos == 0, last: int_pos == t.w.size() - 1, half: t.half,
                     fc_class: t.cls, data_credits: 12'(t.credits), data: t.w[int_pos]};
      end
      else int_src <= '0;
      if (rnd(500) == 0) bme <= ~bme;
      if (!bme && rnd(50) == 0) bme <= 1'b1;

      // ---- what the DUT sees this clock, for the next one's checks ----
      bme_prev   = bme;
      elig_prev  = '0;
      if (u_dut.pk_sel_d) elig_prev[1] = pk_on && bme && fits(pk);
      else if (app_tx.valid && app_tx.first && app_pos == 0 && app_q.size() != 0 && (!app_q[0].req || bme) && fits(app_q[0])) elig_prev[1] = 1'b1;
      if (int_src.valid && int_src.first && int_q.size() != 0 && !(int_q[0].cls == FC_CPL && p_pending(int_q[0].bar, 1'b0)) && fits(int_q[0])) elig_prev[0] = 1'b1;
      for (int s = 0; s < 2; s++) if (!elig_prev[s]) passed[s] = 0;

      // ---- the DLL ----
      if (rnd(10) == 0) room <= (rnd(5) != 0);
      tx_ready <= room & ~(tx.valid ? ~tx.last : in_tlp);
      if (tx.valid) in_tlp <= ~tx.last;

      // ---- the host: frees credits late, and says so; DLLPs to ignore ----
      for (int i = held.size() - 1; i >= 0; i--) begin
        if (held[i].at <= now) begin
          free_h[held[i].c]++;
          free_d[held[i].c] += held[i].d;
          held.delete(i);
        end
      end
      if (!init_phase) rx_dllp <= '0;
      if (!init_phase && rnd(3) == 0) begin
        automatic int c = rnd(3);
        if (free_h[c] != adv_h[c] || free_d[c] != adv_d[c]) begin
          adv_h[c] = free_h[c];
          adv_d[c] = free_d[c];
          dllp(DLLP_UPDATEFC, fc_class_e'(c), inf_h[c] ? 0 : adv_h[c], inf_d[c] ? 0 : adv_d[c]);
        end
        else if (rnd(10) == 0) begin
          n_dllp_junk++;
          unique case (rnd(5))
            0: dllp(DLLP_UPDATEFC, fc_class_e'(c), inf_h[c] ? 0 : adv_h[c], inf_d[c] ? 0 : adv_d[c]);  // the same again
            1: dllp(DLLP_INITFC2, fc_class_e'(c), rnd(256), rnd(4096));  // after initialization
            2: dllp(DLLP_UPDATEFC, FC_RSVD, rnd(256), rnd(4096));
            3: dllp(DLLP_OTHER, fc_class_e'(c), rnd(256), rnd(4096));  // an Ack, Nak, PM
            default: dllp(DLLP_UPDATEFC, fc_class_e'(c), inf_h[c] ? rnd(256) : adv_h[c], inf_d[c] ? rnd(4096) : adv_d[c]);
          endcase
        end
      end
    end
  end

  // ---- One link up: InitFC, TLPs until all are out, DL_Down ----------------------------------
  task automatic init_fc(input dllp_type_e ty);
    for (int c = 0; c < 3; c++) begin
      @(posedge clk);
      dllp(ty, fc_class_e'(c), inf_h[c] ? 0 : adv_h[c], inf_d[c] ? 0 : adv_d[c]);
      known[c] = 1'b1;
    end
  endtask

  task automatic link(input int n);
    made = 0;
    n_tlps = n;
    // DL_Inactive cleared the host's limits. The most a host may give: 128 headers,
    // 2048 data credits (2.6.1.1)
    dl_inactive <= 1'b0;
    known = '0;
    for (int c = 0; c < 3; c++) begin
      inf_h[c]  = (rnd(5) == 0);
      inf_d[c]  = (rnd(5) == 0);
      adv_h[c]  = inf_h[c] ? 0 : (rnd(10) == 0) ? 128 : 1 + rnd(rnd(3) == 0 ? 3 : 32);
      adv_d[c]  = inf_d[c] ? 0 : (rnd(10) == 0) ? 2048 : 16 + rnd(rnd(3) == 0 ? 4 : 200);
      free_h[c] = adv_h[c];
      free_d[c] = adv_d[c];
      used_h[c] = 0;
      used_d[c] = 0;
    end
    // FC_INIT1: InitFC1s, unless all are lost (the InitFC2s count then); DL_Up in
    // FC_INIT2, the InitFC2s a while later (2.6.1, 3.3.1)
    init_phase = 1'b1;
    if (rnd(4) != 0) repeat (2) init_fc(DLLP_INITFC1);
    @(posedge clk);
    rx_dllp <= '0;
    dl_up   <= 1'b1;
    making = 1'b1;
    repeat (rnd(40)) @(posedge clk);
    repeat (2) init_fc(DLLP_INITFC2);
    for (int c = 0; c < 3; c++) begin  // again, other values: ignored
      @(posedge clk);
      dllp(DLLP_INITFC2, fc_class_e'(c), rnd(256), rnd(4096));
    end
    @(posedge clk);
    rx_dllp <= '0;
    init_phase = 1'b0;
    for (int i = 0; i < 100 * n + 10000 && !(made == n && app_q.size() + int_q.size() == 0 && !pk_on && !in_cur); i++) @(posedge clk);
    making = 1'b0;
    if (app_q.size() + int_q.size() + 32'(pk_on) != 0) fail($sformatf("%0d TLPs never went out", app_q.size() + int_q.size() + 32'(pk_on)));
    repeat (5) @(posedge clk);
    if (exp_app.size() + exp_int.size() != 0) fail($sformatf("%0d TLPs taken but never on tx", exp_app.size() + exp_int.size()));
    // DL_Down
    dl_up       <= 1'b0;
    app_p_in    <= 1'b0;
    app_np_in   <= 1'b0;
    np_in       <= 1'b0;
    np_take     <= 1'b0;
    np_cpl      <= 1'b0;
    req_at.delete();
    dl_inactive <= 1'b1;
    repeat (3) @(posedge clk);
    held.delete();
    pk_on   = 1'b0;
    np_q    = 0;
    nph_exp = '0;
    app_pos = 0;
    int_pos = 0;
  endtask

  initial begin
    if (!$value$plusargs("seed=%d", seed)) seed = 1;
    if (!$value$plusargs("tlps=%d", n_tlps)) n_tlps = 20_000;
    repeat (3) @(posedge clk);
    rst_n = 1'b1;
    repeat (3) @(posedge clk);
    begin
      automatic int total = n_tlps;
      for (int l = 0; l < 4; l++) link(total / 4);
    end
    $display("tb_tlp_tx: seed %0d, %0d TLPs: %0d of the user, %0d of cpl_gen; %0d P, %0d NP, %0d Cpl; %0d DLLPs to ignore",
             seed, n_app + n_int, n_app, n_int, n_cls[FC_P], n_cls[FC_NP], n_cls[FC_CPL], n_dllp_junk);
    $display("tb_tlp_tx: %0d Posted Requests (%0d the SOC's, %0d the DMA's) and %0d reads of the user dropped without Bus Master Enable",
             n_drop, n_drop_src[0], n_drop_src[1], n_drop_np);
    $display("tb_tlp_tx: %0d reads parked without an NP header credit", n_park);
    $display("tb_tlp_tx: %0d Completions went before later posted TLPs (D2a lets them)", n_cpl_pass);
    if (n_cpl_pass == 0) fail("no Completion went before a later posted TLP");
    if (n_drop == 0) fail("no Posted Request dropped: Bus Master Enable never off with one at the head");
    if (n_drop_np == 0) fail("no read dropped: Bus Master Enable never off with one at the head");
    if (n_rd_drop != n_drop_np) fail($sformatf("%0d reads dropped, %0d rd_drop", n_drop_np, n_rd_drop));
    for (int s = 0; s < 2; s++) begin
      if (n_wr_drop[s] != n_drop_src[s])
        fail($sformatf("%s: %0d writes dropped, %0d wr_drop", s ? "DMA" : "SOC", n_drop_src[s], n_wr_drop[s]));
    end
    if (n_drop_src[0] == 0 || n_drop_src[1] == 0) fail("no Posted Request of each source dropped");
    if (n_park == 0) fail("no read parked: the host never ran out of NP header credits");
    $display("%s", (errors == 0) ? "TEST PASSED" : $sformatf("TEST FAILED: %0d error(s)", errors));
    $finish;
  end

endmodule : tb_tlp_tx

// -----------------------------------------------------------------------------
// Project:     openCologne-PCIE
// Description: NLnet-sponsored open-source implementation
// Version:     1.0
// Date:        Dec 5, 2026
// -----------------------------------------------------------------------------
