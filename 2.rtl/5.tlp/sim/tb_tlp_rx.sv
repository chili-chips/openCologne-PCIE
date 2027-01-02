// SPDX-FileCopyrightText: 2026 Chili.CHIPS
//
// SPDX-License-Identifier: BSD-3-Clause

//==========================================================================
// openCologne-PCIE * NLnet-sponsored open-source implementation
//--------------------------------------------------------------------------
// Description:
//   tb_tlp_rx: tlp_rx, the two queues and tlp_rx_dispatch. Random TLPs of every kind,
//   good and bad, some the DLL does not find good, with a user and a Completion
//   generator that are ready or not. A model of the spec says what must come of each:
//     - to the user, word by word; a Configuration access; a Completion with its
//       fields (2.2.9); a Message's effect; nothing
//     - the order: a non-posted TLP behind every posted one before it, posted ones
//       held up by no other (2.4.1)
//     - Malformed TLPs (2.2, 2.3) and Receiver Overflow (2.6.1.2), poisoned ones (2.7.2.2)
//     - the credits: all come back, once, and grow the credits given to the host
//==========================================================================

module tb_tlp_rx
  import top_pkg::*;
  import tl_pkg::*;
  import trn_pkg::*;  // pio_hit_t
  import dll_pkg::*;
  import rnd_pkg::*;
;

  logic clk = 1'b0;
  logic rst_n = 1'b0;
  always #16ns clk = ~clk;

  // the DLL's word, set by play() below, on axis_if to the DUT
  typedef struct packed {
    logic                  valid;
    logic                  last;
    logic                  half;  // the last word holds one DW
    logic                  ok;
    logic [TRN_DATA_W-1:0] data;
  } rx_t;
  rx_t rx = '0;
  axis_if #(.USER_W(1)) dll_tl ();
  assign dll_tl.tvalid = rx.valid;
  assign dll_tl.tlast  = rx.last;
  assign dll_tl.tkeep  = half_to_keep(rx.half);
  assign dll_tl.tuser  = rx.ok;
  assign dll_tl.tdata  = rx.data;
  tl_cfg_t cfg;
  fc_cred_t [1:0] alloc;  // the DUT's credits given, ...
  fc_cred_t [1:0] alloc_q = {INIT_NPH, INIT_NPD, INIT_PH, INIT_PD};  // ... a clock ago
  fc_cred_t [1:0] alloc_m = {INIT_NPH, INIT_NPD, INIT_PH, INIT_PD};  // ... the model's
  logic [1:0] alloc_new;
  tl_rxq_t q_word;
  logic q_start;
  logic p_commit;
  logic [1:0] q_we, q_commit, q_full, q_pop, q_valid;
  tl_rxq_t [1:0] q_head;
  fc_rel_t rel_rx, rel;
  // a malformed TLP's credits, freed in tlp_rx
  assign rel_rx = '{valid: u_rx.bad_rel, fc_class: u_rx.bad_rel_np ? FC_NP : FC_P, data: u_rx.bad_rel_data};
  logic err_malformed, err_overflow, ev_ur, ev_ur_np, ev_poison_mwr, ev_poisoned;
  // the user's beat, out of app_rx (tuser: tl_app_user_t)
  struct packed {
    logic         valid;
    logic         last;
    tl_app_user_t user;
    logic [63:0]  data;
  } app;
  logic app_ready = 1'b0, cpl_ready = 1'b0, cpl_hold, cpl_req;
  axis_if #(.USER_W($bits(tl_app_user_t))) app_rx ();
  assign app.valid     = app_rx.tvalid;
  assign app.last      = app_rx.tlast;
  assign app.user      = tl_app_user_t'(app_rx.tuser);
  assign app.data      = app_rx.tdata;
  assign app_rx.tready = app_ready;
  tl_cfg_acc_t acc;
  tl_id_t id;
  tl_sspl_t sspl;
  tl_cpl_t cpl;
  logic [31:0] cfg_rdata;
  assign cfg_rdata = {16'hC0DE, 6'd0, acc.regnum};

  tlp_rx u_rx (
      .clk(clk), .rst_n(rst_n), .s_axis_tlp(dll_tl), .cfg(cfg), .q_word(q_word), .q_start(q_start), .q_we(q_we),
      .q_commit(q_commit), .p_commit(p_commit), .rel(rel), .alloc(alloc), .alloc_new(alloc_new), .err_malformed(err_malformed), .err_overflow(err_overflow)
  );
  for (genvar q = 0; q < 2; q++) begin : g_q
    tlp_queue #(
        .ADDR_W (q == 0 ? TL_P_ADDR_W : TL_NP_ADDR_W),
        .W      ($bits(tl_rxq_t))
    ) u_q (
        .clk(clk), .rst_n(rst_n), .we(q_we[q]), .start(q_start), .wdata(q_word), .commit(q_commit[q]), .full(q_full[q]),
        .pop(q_pop[q]), .valid(q_valid[q]), .head(q_head[q]), .empty()
    );
  end
  tlp_rx_dispatch u_dp (
      .clk(clk), .rst_n(rst_n), .q_head(q_head), .q_valid(q_valid), .q_pop(q_pop), .p_commit(p_commit), .np_commit(q_commit[1]), .m_axis_app(app_rx),
      .cfg_acc(acc), .cfg_rdata(cfg_rdata), .id(id), .sspl(sspl), .cpl_ready(cpl_ready), .cpl_soon(cpl_ready), .cpl_hold(cpl_hold), .cpl_due(),
      .cpl_req(cpl_req), .cpl(cpl), .rel(rel), .ev_ur(ev_ur), .ev_ur_np(ev_ur_np), .ev_poison_mwr(ev_poison_mwr), .ev_poisoned(ev_poisoned)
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
  // Messages on TC0 only: Unlock, PM, INTx, Error, Set_Slot_Power_Limit (2.2.8.1-5)
  function automatic bit tc0_msg(input logic [7:0] c);
    return c == 8'h00 || c == 8'h14 || c == 8'h18 || c == 8'h19 || c == 8'h1B || c[7:3] == 5'b00100
        || c == 8'h30 || c == 8'h31 || c == 8'h33 || c == 8'h50;
  endfunction

  // ---- What a TLP must lead to -------------------------------------------------------------
  typedef enum int {
    W_APP, W_CFGRD, W_CFGWR, W_UR_CPL, W_UR, W_DROP, W_PME, W_SSPL
  } what_e;
  typedef struct {
    int          no;        // its place in the stream
    string       name;
    what_e       what;
    logic [31:0] dw[$];
    bit          is_np, is_cpl, bar2, dma_csr, poisoned, poison_mwr;
    int          credits;
    int          bytes;     // a UR Completion's Byte Count and Lower Address
    int          low;
  } tlp_t;
  tlp_t pq[$], nq[$];  // what is on its way, P (with Cpl) and NP
  int want_mal = 0, want_ovf = 0, got_mal = 0, got_ovf = 0;
  int rel_p_h = 0, rel_np_h = 0, rel_p_d = 0, rel_np_d = 0, want_p_h = 0, want_np_h = 0, want_p_d = 0, want_np_d = 0;
  int n_what[8] = '{default: 0};

  // ---- The reader's side: one TLP after the other -------------------------------------------
  // A TLP shows by its first word to the user, by what is done, or by its credits
  tlp_t cur;   // the TLP going to the user
  tlp_t curd;  // the TLP the TL takes itself: its done may come while a user TLP is still on its way
  bit   in_app = 0;
  int   ow;

  task automatic take(input bit np, output tlp_t t);  // the head of a queue, in order
    if (np) begin
      if (nq.size() == 0) fail("a non-posted TLP nobody sent");
      else t = nq.pop_front();
      foreach (pq[i]) if (!pq[i].is_cpl && pq[i].no < t.no) fail($sformatf("%s %0d passed %s %0d", t.name, t.no, pq[i].name, pq[i].no));
    end
    else begin
      if (pq.size() == 0) fail("a posted TLP nobody sent");
      else t = pq.pop_front();
    end
    n_what[t.what]++;
  endtask

  bit [1:0] hold_q = '0;
  bit       pois_app = 1'b0;  // ev_poisoned at the dispatcher's last word of a user TLP: its
                              // output register shows that word a clock later
  bit [13:0] id_got = '0;  // captured since the last TLP was done
  // a user TLP is taken in order as its first word leaves the queue; its
  // words may wait in the output and skid registers meanwhile
  tlp_t app_q[$];
  always @(posedge clk) if (rst_n) begin : check
    if (app.valid && app_ready) begin
      if (!in_app) begin
        if (app_q.size() == 0) fail("a TLP to the user from nowhere");
        else cur = app_q.pop_front();
        ow     = 0;
        in_app = 1;
      end
      for (int k = 0; k < 2; k++) if (ow + k < cur.dw.size() && app.data[32*k+:32] !== cur.dw[ow+k]) fail($sformatf("%s %0d, DW %0d", cur.name, cur.no, ow + k));
      if (app.user.hit !== pio_hit_t'(cur.bar2)) fail($sformatf("%s %0d: hit %b", cur.name, cur.no, app.user.hit));
      if (app.user.cpl !== cur.is_cpl) fail($sformatf("%s %0d: cpl %b", cur.name, cur.no, app.user.cpl));
      if (app.user.dma_csr !== cur.dma_csr) fail($sformatf("%s %0d: dma_csr %b", cur.name, cur.no, app.user.dma_csr));
      ow += 2;
      if (app.last !== (ow >= cur.dw.size())) fail($sformatf("%s %0d: last %b at DW %0d of %0d", cur.name, cur.no, app.last, ow, cur.dw.size()));
      if (app.last) begin
        in_app = 0;
        if (pois_app !== cur.poisoned) fail($sformatf("%s %0d: Poisoned TLP %b", cur.name, cur.no, pois_app));
      end
    end
    else if (ev_poisoned && !u_dp.done && !(u_dp.last && u_dp.to_app)) fail("Poisoned TLP for nothing");
    if (u_dp.last && u_dp.to_app) pois_app <= ev_poisoned;
    if (u_dp.take && u_dp.to_app && u_dp.n == 2'd0) begin
      automatic tlp_t t;
      take(u_dp.np, t);
      if (t.what != W_APP) fail($sformatf("%s %0d went to the user", t.name, t.no));
      app_q.push_back(t);
    end
    if (u_dp.done) begin
      take(u_dp.np, curd);
      if (curd.what == W_APP) fail($sformatf("%s %0d did not go to the user", curd.name, curd.no));
      if (cpl_req !== (curd.what inside {W_CFGRD, W_CFGWR, W_UR_CPL, W_PME})) fail($sformatf("%s %0d: a Completion %b", curd.name, curd.no, cpl_req));
      if (acc.write !== (curd.what == W_CFGWR)) fail($sformatf("%s %0d: a Configuration Write %b", curd.name, curd.no, acc.write));
      if (ev_ur !== (curd.what == W_UR)) fail($sformatf("%s %0d: Unsupported Request %b", curd.name, curd.no, ev_ur));
      if (ev_ur_np !== (curd.what == W_UR_CPL)) fail($sformatf("%s %0d: non-posted Unsupported Request %b", curd.name, curd.no, ev_ur_np));
      if (ev_poisoned !== curd.poisoned || ev_poison_mwr !== curd.poison_mwr) fail($sformatf("%s %0d: poisoned %b %b", curd.name, curd.no, ev_poisoned, ev_poison_mwr));
      // our number, with its word: from a CfgWr0 to function 0 (2.2.6.2), not poisoned
      if (id_got[13] !== (curd.name == "CfgWr" && curd.dw[0][28:24] == 5'd4 && curd.dw[2][18:16] == 0 && !curd.poisoned)) fail($sformatf("%s %0d: our ID taken %b", curd.name, curd.no, id_got[13]));
      if (id_got[13] && id_got[12:0] !== curd.dw[2][31:19]) fail("our ID");
      id_got = '0;
      if (sspl.capture !== (curd.what == W_SSPL)) fail($sformatf("%s %0d: slot power %b", curd.name, curd.no, sspl.capture));
      if (curd.what == W_SSPL && {sspl.scale, sspl.value} !== {curd.dw[4][17:16], curd.dw[4][31:24]}) fail("slot power value");
      if (curd.what inside {W_CFGRD, W_CFGWR}) begin
        if (acc.regnum !== curd.dw[2][11:2] || acc.be !== curd.dw[1][3:0]) fail("Configuration register");
        if (curd.what == W_CFGWR && acc.wdata !== {curd.dw[3][7:0], curd.dw[3][15:8], curd.dw[3][23:16], curd.dw[3][31:24]}) fail("Configuration data");
      end
      if (cpl_req) begin
        if (cpl.is_msg !== (curd.what == W_PME)) fail("PME_TO_Ack");
        else if (!cpl.is_msg) begin
          if ({cpl.requester_id, cpl.tag, cpl.tc, cpl.attr} !== {curd.dw[1][31:8], curd.dw[0][22:20], curd.dw[0][13:12]}) fail($sformatf("%s %0d: whose Completion", curd.name, curd.no));
          if (cpl.status !== (curd.what == W_UR_CPL ? CPL_UR : CPL_SC) || cpl.with_data !== (curd.what == W_CFGRD)) fail($sformatf("%s %0d: Completion Status", curd.name, curd.no));
          if (cpl.locked !== (curd.name == "MRdLk")) fail("a locked Completion");
          if (int'(cpl.byte_count) != curd.bytes % 4096 || int'(cpl.lower_addr) != curd.low) fail($sformatf("%s %0d: Byte Count %0d, Lower Address %0d, expected %0d, %0d", curd.name, curd.no, cpl.byte_count, cpl.lower_addr, curd.bytes, curd.low));
          if (curd.what == W_CFGRD && cpl.data !== {16'hC0DE, 6'd0, curd.dw[2][11:2]}) fail("CfgRd data");
        end
      end
    end
    else if (cpl_req || acc.write || ev_ur || ev_ur_np || ev_poison_mwr || sspl.capture) fail("something for nothing");
    if (id.capture) id_got = {1'b1, id.target.bus, id.target.device};
    // the credits come back
    if (rel.valid || rel_rx.valid) begin
      automatic fc_rel_t r[2] = '{rel, rel_rx};
      foreach (r[i]) if (r[i].valid) begin
        if (r[i].fc_class == FC_NP) begin
          rel_np_h++;
          rel_np_d += int'(r[i].data);
          alloc_m[1].hdr  <= alloc_m[1].hdr + 8'd1;
          alloc_m[1].data <= alloc_m[1].data + r[i].data;
        end
        else begin
          if (r[i].fc_class != FC_P) fail("credits of a Completion");
          rel_p_h++;
          rel_p_d += int'(r[i].data);
          alloc_m[0].hdr  <= alloc_m[0].hdr + 8'd1;
          alloc_m[0].data <= alloc_m[0].data + r[i].data;
        end
      end
      if (rel.valid && rel_rx.valid) begin  // both at once
        automatic int h[2] = '{0, 0}, d[2] = '{0, 0};
        foreach (r[i]) begin
          h[r[i].fc_class == FC_NP]++;
          d[r[i].fc_class == FC_NP] += int'(r[i].data);
        end
        for (int q = 0; q < 2; q++) begin
          alloc_m[q].hdr  <= alloc_m[q].hdr + 8'(h[q]);
          alloc_m[q].data <= alloc_m[q].data + 12'(d[q]);
        end
      end
    end
    // the credits given: as the model's, and a pulse as they grow
    if (alloc !== alloc_m) fail($sformatf("credits given %h, expected %h", alloc, alloc_m));
    for (int c = 0; c < 2; c++) if (alloc_new[c] !== (alloc[c] != alloc_q[c])) fail($sformatf("UpdateFC pulse %0d", c));
    alloc_q <= alloc;
    got_mal += int'(err_malformed);
    got_ovf += int'(err_overflow);
    if ((q_we & q_full) != 0) fail("a queue is full");
    // the place for a Completion is kept from the pick on
    if (cpl_req && !(hold_q[0] && hold_q[1])) fail("the place for the Completion was not kept");
    hold_q <= {hold_q[0], cpl_hold};
  end

  // the user and the Completion generator: ready or not, for a while
  int app_for = 0, cpl_for = 0;
  always @(negedge clk) begin
    if (--app_for <= 0) begin
      app_ready = (rnd(3) != 0);
      app_for   = (rnd(4) == 0) ? 1 + rnd(150) : 1 + rnd(8);
    end
    if (--cpl_for <= 0 && !cpl_hold) begin
      cpl_ready = (rnd(3) != 0);
      cpl_for   = (rnd(4) == 0) ? 1 + rnd(200) : 1 + rnd(8);
    end
  end

  // Nothing may hold up a posted TLP but a posted one, or what it needs itself
  // (2.4.1): no request without a Completion behind it waits long
  int p_wait = 0;
  always @(posedge clk) if (rst_n) begin
    if (u_dp.state == 0 && q_valid[0] && (q_head[0].act != A_APP || app_ready) && !(q_head[0].act inside {A_CFG_RD, A_CFG_WR, A_UR_CPL, A_PME})) p_wait++;
    else p_wait = 0;
    if (p_wait > 20) begin
      fail("a posted TLP waits");
      p_wait = 0;
    end
  end

  // ---- The host --------------------------------------------------------------------------------
  int no = 0;
  fc_cred_t [1:0] used = '0;  // credits consumed
  localparam logic [31:0] BAR0_AT = 32'hF000_0000, BAR2_AT = 32'hE000_0000;
  localparam logic [31:0] BAR2_HI = BAR2_PF ? 32'h0000_0010 : '0;  // a 64-bit BAR2 above 4 GB
  int mps;

  task automatic play(input logic [31:0] dw[$], input bit ok, input int more);  // more: words too many, or too few
    int n = (dw.size() + 1) / 2 + more;
    bit half = (more == 0) && (dw.size() % 2 == 1);  // the DLL: END in byte 11
    bit late = (rnd(2) == 0);
    bit gaps = (rnd(10) == 0);  // the DLL leaves none; the EP model beside which the TL runs may
    for (int i = 0; i < n; i++) begin
      @(posedge clk);
      if (gaps) begin
        rx.valid <= 1'b0;
        rx.half  <= 1'b0;
        rx.last  <= 1'b0;
        repeat (rnd(3)) @(posedge clk);
      end
      rx.valid <= 1'b1;
      rx.last  <= (i == n - 1);
      rx.half  <= (i == n - 1) && half;
      rx.data  <= {urnd(), urnd()};
      if (2 * i < dw.size()) rx.data[31:0] <= {dw[2*i][7:0], dw[2*i][15:8], dw[2*i][23:16], dw[2*i][31:24]};
      if (2 * i + 1 < dw.size()) rx.data[63:32] <= {dw[2*i+1][7:0], dw[2*i+1][15:8], dw[2*i+1][23:16], dw[2*i+1][31:24]};
      rx.ok    <= ok && !late && (i == n - 1);
    end
    @(posedge clk);
    rx.valid <= 1'b0;
    rx.last  <= 1'b0;
    rx.half  <= 1'b0;
    rx.ok    <= ok && late;
    if (late) begin
      @(posedge clk);
      rx.ok <= 1'b0;
    end
    if (rnd(3) == 0) repeat (rnd(30)) @(posedge clk);
  endtask

  function automatic logic [31:0] addr_of(output bit hit0, output bit hit2);
    logic [31:0] a;
    hit0 = 0;
    hit2 = 0;
    case (rnd(6))
      0, 1: begin a = BAR0_AT + urnd_range((1 << BAR0_SIZE_BITS) - 1); hit0 = 1; end
      2, 3: begin a = BAR2_AT + urnd_range((1 << BAR2_SIZE_BITS) - 1); hit2 = 1; end
      4: a = BAR0_AT + (1 << BAR0_SIZE_BITS) + rnd(4096);
      default: a = urnd() & 32'h7FFF_FFFF;
    endcase
    return a & ~32'd3;
  endfunction

  task automatic one();
    tlp_t t;
    logic [31:0] h0, h1, a;
    bit four, hit0, hit2, ep, td, bad, known, in_bar;
    int len, pay, sel, more, c;
    logic [3:0] fbe, lbe;
    logic [7:0] code;
    logic [4:0] typ;
    logic [2:0] tc;
    logic [1:0] attr;
    t.no   = no++;
    four   = (rnd(2) == 0);
    ep     = (rnd(6) == 0);
    td     = (rnd(10) == 0);
    bad    = 0;
    known  = 1;
    more   = 0;
    tc     = 3'(urnd());
    attr   = 2'(urnd());
    code   = 8'(urnd());
    len    = (rnd(3) == 0) ? 1 : 1 + rnd(mps / 4);
    fbe    = 4'(urnd());
    lbe    = 4'(urnd());
    a      = addr_of(hit0, hit2);
    t.bytes = 4;
    t.low   = 0;
    sel    = rnd(20);
    pay    = 0;  // payload DWs
    typ    = 5'd0;
    if (sel < 6) begin
      t.name  = "MWr";
      pay     = len;
    end
    else if (sel < 10) begin
      t.name  = (rnd(8) == 0) ? "MRdLk" : "MRd";
      typ     = (t.name == "MRd") ? 5'd0 : 5'd1;
      t.is_np = 1;
      len     = (rnd(3) == 0) ? 1 : 1 + rnd(1024);
      if (len == 1) begin
        automatic int lo = 4, hi = -1;
        for (int b = 0; b < 4; b++) if (fbe[b]) begin
          if (lo == 4) lo = b;
          hi = b;
        end
        t.bytes = (hi < 0) ? 1 : hi - lo + 1;
        t.low   = int'(a[6:0]) + ((hi < 0) ? 0 : lo);
      end
      else begin
        automatic int lo = 0, hi = 3;
        if (fbe == 0) fbe = 4'b1000;
        if (lbe == 0) lbe = 4'b0001;
        while (!fbe[lo]) lo++;
        while (!lbe[hi]) hi--;
        t.bytes = 4 * len - lo - (3 - hi);
        t.low   = int'(a[6:0]) + lo;
      end
    end
    else if (sel < 14) begin
      automatic bit wr = (rnd(2) == 0), one = (rnd(8) == 0);
      t.name  = wr ? "CfgWr" : "CfgRd";
      typ     = one ? 5'd5 : 5'd4;
      t.is_np = 1;
      four    = 0;
      len     = 1;
      pay     = wr ? 1 : 0;
      tc      = '0;
      attr    = '0;
      lbe     = '0;
      t.what  = (one || rnd(6) == 0) ? W_UR_CPL : wr ? W_CFGWR : W_CFGRD;
      a       = {16'(urnd()), 4'd0, 10'(urnd()), 2'b00};
      a[18:16] = (t.what == W_UR_CPL && !one) ? 3'(1 + rnd(7)) : 3'd0;
      if (t.what == W_CFGWR && ep) t.what = W_UR_CPL;
      case (rnd(40))  // what such a request may not have (2.2.7)
        0: tc = 3'(1 + rnd(7));
        1: attr = 2'(1 + rnd(3));
        2: lbe = 4'(1 + rnd(15));
        3: if (!wr) len = 2; else tc = 3'd1;
        default: ;
      endcase
      bad = (tc != 0) || (attr != 0) || (lbe != 0) || (len != 1);
    end
    else if (sel == 14) begin
      t.name  = "IO";
      typ     = 5'd2;
      t.is_np = 1;
      four    = 0;
      len     = 1;
      pay     = rnd(2);
      tc      = '0;
      attr    = '0;
      lbe     = '0;
      t.what  = W_UR_CPL;
    end
    else if (sel == 15) begin
      t.name  = "AtomicOp";
      typ     = 5'(12 + rnd(3));
      t.is_np = 1;
      len     = (typ == 5'd14) ? 2 << rnd(3) : 1 << rnd(2);
      pay     = len;
      t.what  = W_UR_CPL;
      t.bytes = (typ == 5'd14) ? 2 * len : 4 * len;
    end
    else if (sel < 18) begin
      automatic bit d = (rnd(2) == 0);
      t.name = d ? "MsgD" : "Msg";
      typ    = {2'b10, 3'(rnd(6))};
      four   = 1;
      case (rnd(7))
        0, 1: code = d ? 8'h50 : 8'h19;
        2: code = 8'h7F;
        3: code = 8'(8'h40 + rnd(9));
        4: code = 8'h00;
        5: code = 8'h14;
        default: ;
      endcase
      len    = d ? ((code == 8'h50) ? 1 : 1 + rnd(8)) : 0;
      pay    = len;
      if (tc0_msg(code) && rnd(4) != 0) tc = '0;
      bad    = tc0_msg(code) && tc != 0;  // Malformed (2.2.8)
      t.what = (code == 8'h7F || code == 8'h00 || code == 8'h14 || (code >= 8'h40 && code <= 8'h48)) ? W_DROP
             : (!d && code == 8'h19) ? W_PME : (d && code == 8'h50 && !ep) ? W_SSPL : W_UR;
    end
    else if (sel == 18) begin
      automatic bit d = (rnd(2) == 0);
      t.name   = d ? "CplD" : "Cpl";
      typ      = 5'd10;
      four     = 0;
      len      = d ? 1 + rnd(16) : 0;
      pay      = len;
      t.is_cpl = 1;
      t.what   = W_APP;
    end
    else begin
      t.name = "unknown";
      typ    = 5'd27;
      pay    = len;
      known  = 0;
    end
    // BAR2 above 4 GB: 4-DW requests only
    in_bar = (hit0 || (hit2 && PLUS_BAR2_BURSTPIO && (four || BAR2_HI == '0))) && cfg.memory_enable;
    if (four && (t.name == "MWr" || t.name == "MRd") && rnd(4) == 0) in_bar = 0;  // over 4 GB
    if (t.name == "MWr") begin
      t.what = !in_bar ? W_UR : ep ? W_DROP : W_APP;
      t.poison_mwr = in_bar && ep;
    end
    if (t.name == "MRd") t.what = in_bar ? W_APP : W_UR_CPL;
    if (t.name == "MRdLk") t.what = W_UR_CPL;
    t.bar2 = (t.what == W_APP) && hit2 && !t.is_cpl;
    // LitePCIe's registers: BAR0 0x8000-0xFFFF, 3-DW MRd and MWr only
    t.dma_csr = PLUS_DMA && (t.what == W_APP) && hit0 && !four && (t.name == "MWr" || t.name == "MRd")
                && a[15];
    // too long a payload: Malformed (2.2.2)
    if (pay != 0 && t.name == "MWr" && rnd(25) == 0) begin
      pay = mps / 4 + 1 + rnd(8);
      len = pay;
      bad = 1;
    end
    h0 = {1'b0, (pay != 0), four, typ, 1'b0, tc, 4'd0, td, ep, attr, 2'b00, 10'(len)};
    t.poisoned = ep && pay != 0;
    h1 = {16'(t.no), 8'(urnd()), lbe, fbe};
    if (t.name == "Msg" || t.name == "MsgD") h1[7:0] = code;
    t.dw.push_back(h0);
    t.dw.push_back(h1);
    if (t.name == "CplD" || t.name == "Cpl") t.dw.push_back((rnd(2) == 0) ? a : urnd());  // it may look like an address
    else if (four) begin
      t.dw.push_back((t.name == "Msg" || t.name == "MsgD") ? urnd() : (in_bar && hit2) ? BAR2_HI : (in_bar || !(hit0 || hit2) || !cfg.memory_enable) ? 32'd0 : 32'(1 + rnd(9)));
      t.dw.push_back(a);
    end
    else t.dw.push_back(a);
    repeat (pay + int'(td)) t.dw.push_back(urnd());
    t.credits = (pay + 3) / 4;
    if (known && !bad && rnd(30) == 0) begin  // a word too many or too few
      more = (rnd(2) == 0 && t.dw.size() > 4) ? -1 : 1 + rnd(2);
      bad  = 1;
    end
    // a DW too many or too few, in the last word: Length one off its payload, or TD 1
    // without its digest (2.2.2, 2.2.3): Malformed, as a whole word off
    if (known && !bad && more == 0 && rnd(20) == 0) begin
      if (pay + int'(td) > 0 && rnd(2) == 0) void'(t.dw.pop_back());
      else t.dw.push_back(urnd());
      bad = 1;
    end
    if (!known) bad = 1;
    // a TLP the DLL does not find good: nothing may come of it
    if (rnd(8) == 0) begin
      play(t.dw, 0, more);
      return;
    end
    c = t.is_np ? 1 : 0;
    if (t.is_cpl || !known) begin
      if (!t.is_cpl || pq.size() < 12) begin
        if (bad) want_mal++;
        else pq.push_back(t);
        play(t.dw, 1, more);
      end
      return;
    end
    // credits: wait for them, or go past them now and then (Receiver Overflow)
    if (8'(alloc[c].hdr - used[c].hdr) < 1 || 12'(alloc[c].data - used[c].data) < t.credits) begin
      for (int i = 0; i < 4000 && (8'(alloc[c].hdr - used[c].hdr) < 1 || 12'(alloc[c].data - used[c].data) < t.credits); i++) @(posedge clk);
      if (8'(alloc[c].hdr - used[c].hdr) < 1 || 12'(alloc[c].data - used[c].data) < t.credits) begin
        fail($sformatf("no credits come back (%s)", c ? "NP" : "P"));
        return;
      end
    end
    used[c].hdr  += 8'd1;
    used[c].data += 12'(t.credits);
    if (c) begin
      want_np_h++;
      want_np_d += t.credits;
    end
    else begin
      want_p_h++;
      want_p_d += t.credits;
    end
    if (bad) want_mal++;
    else if (c) nq.push_back(t);
    else pq.push_back(t);
    play(t.dw, 1, more);
  endtask

  // Past the credits: the reader is stopped, so that none come back
  task automatic overflow(input bit np, input bit by_data);
    tlp_t t;
    logic [31:0] dw[$];
    int c = np ? 1 : 0, h, d;
    repeat (600) @(posedge clk);
    force app_ready = 1'b0;
    force cpl_ready = 1'b0;
    repeat (80) @(posedge clk);
    forever begin  // until they are used up
      h = int'(8'(alloc[c].hdr - used[c].hdr));
      d = int'(12'(alloc[c].data - used[c].data));
      dw.delete();
      t.dw.delete();
      t.no     = no++;
      t.is_np  = np;
      t.is_cpl = 0;
      t.poisoned = 0;
      t.poison_mwr = 0;
      t.name   = np ? "CfgWr" : "MWr";
      t.what   = np ? W_CFGWR : W_APP;
      t.bytes  = 4;
      t.low    = 0;
      t.bar2   = 0;
      t.dma_csr = 0;
      t.credits = np ? 1 : by_data ? mps / 16 : 1;
      dw.push_back(np ? 32'h4400_0001 : (32'h4000_0000 | (by_data ? mps / 4 : 1)));
      dw.push_back({16'(t.no), 16'h000F});
      dw.push_back(np ? 32'h0300_0010 : BAR0_AT);
      repeat (np ? 1 : by_data ? mps / 4 : 1) dw.push_back(urnd());
      t.dw = dw;
      if (h < 1 || d < t.credits) break;
      used[c].hdr  += 8'd1;
      used[c].data += 12'(t.credits);
      if (np) begin
        want_np_h++;
        want_np_d += t.credits;
        nq.push_back(t);
      end
      else begin
        want_p_h++;
        want_p_d += t.credits;
        pq.push_back(t);
      end
      play(dw, 1, 0);
    end
    want_ovf++;
    play(dw, 1, 0);
    want_ovf++;
    play(dw, 1, 1);  // malformed too: an overflow comes first
    repeat (10) @(posedge clk);
    if (got_ovf != want_ovf) fail($sformatf("%0d Receiver Overflows, %0d expected", got_ovf, want_ovf));
    release app_ready;
    release cpl_ready;
  endtask

  initial begin
    if (!$value$plusargs("seed=%d", seed)) seed = 1;
    if (!$value$plusargs("tlps=%d", n_tlps)) n_tlps = 20_000;
    mps                             = (seed % 2 == 1) ? PCIE_MPS_BYTES : 128;
    cfg                             = '0;
    cfg.memory_enable               = (seed % 5 != 0);
    cfg.bar0_base                   = BAR0_AT;
    cfg.bar1_base                   = '0;
    cfg.bar2_base                   = BAR2_AT;
    cfg.bar2_ubase                  = BAR2_HI;
    cfg.dev_control.max_payload     = (mps == 128) ? SZ_128B : PCIE_MPS_SZ;
    repeat (5) @(posedge clk);
    rst_n = 1'b1;
    for (int i = 0; i < n_tlps; i++) begin
      one();
      if (i % 2000 == 1999 && cfg.memory_enable) overflow((i / 2000) % 2 == 1, (i / 4000) % 2 == 1);
    end
    repeat (6000) @(posedge clk);
    if (pq.size() + nq.size() != 0) fail($sformatf("%0d posted and %0d non-posted TLPs never came out", pq.size(), nq.size()));
    if (got_mal != want_mal) fail($sformatf("%0d Malformed TLPs, %0d expected", got_mal, want_mal));
    if (got_ovf != want_ovf) fail($sformatf("%0d Receiver Overflows, %0d expected", got_ovf, want_ovf));
    if (rel_p_h != want_p_h || rel_np_h != want_np_h || rel_p_d != want_p_d || rel_np_d != want_np_d)
      fail($sformatf("credits back: P %0d/%0d, NP %0d/%0d; expected %0d/%0d, %0d/%0d", rel_p_h, rel_p_d, rel_np_h, rel_np_d, want_p_h, want_p_d, want_np_h, want_np_d));
    if (q_valid != 2'b00) fail("words left in a queue");
    $display("tb_tlp_rx: seed %0d, %0d TLPs: %0d to the user, %0d CfgRd, %0d CfgWr, %0d UR with a Completion, %0d without, %0d dropped, %0d PME, %0d slot power; %0d Malformed, %0d overflows",
             seed, no, n_what[0], n_what[1], n_what[2], n_what[3], n_what[4], n_what[5], n_what[6], n_what[7], got_mal, got_ovf);
    $display("%s", (errors == 0) ? "TEST PASSED" : $sformatf("TEST FAILED: %0d error(s)", errors));
    $finish;
  end

endmodule : tb_tlp_rx

// -----------------------------------------------------------------------------
// Project:     openCologne-PCIE
// Description: NLnet-sponsored open-source implementation
// Version:     1.0
// Date:        Dec 5, 2026
// -----------------------------------------------------------------------------
