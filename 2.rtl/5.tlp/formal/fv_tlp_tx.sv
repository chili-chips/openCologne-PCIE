// SPDX-FileCopyrightText: 2026 Chili.CHIPS
//
// SPDX-License-Identifier: BSD-3-Clause

//==========================================================================
// openCologne-PCIE * NLnet-sponsored open-source implementation
//--------------------------------------------------------------------------
// Description:
//   fv_tlp_tx: the TL's transmit side for formal checks (run-formal.sh). The
//   user's TX queue (tlp_queue) and tlp_tx, with free inputs around them:
//   the user writes TLPs, the host sends non-posted requests (up to 8, as
//   INIT_NPH), the RX side takes them in order, cpl_gen answers some and
//   sends MSIs, the DLL is ready or not, the host sends any DLLP. Each TLP
//   has 2 or 3 words: a 3-DW header at least, as tlp_tx needs (its verdict
//   is a clock late).
//
//   A non-posted request has 2 words, as an MRd. Each word carries its
//   number, modulo 16 (the queue holds 7). Checks:
//     - order: the user's words leave the queue once each, in order. Each
//       goes out on tx the clock after, or its whole TLP leaves unseen: a
//       request, dropped without Bus Master Enable (7.5.1.1) or a read
//       parked. Only the parked read goes out later, after TLPs behind it.
//       cpl_gen's TLPs go out in order.
//     - D2a (2.4.1): one request, picked at will as it comes (a tracked
//       token): its Completion goes out only after every posted TLP the
//       user queued before the request came.
//     - wait (WAIT_N): that Completion goes within WAIT_N clocks once the
//       posted TLPs queued before its request was taken have gone: later
//       ones never hold it. If the DLL is never busy more than 2 clocks in
//       a row. Infinite credits and Bus Master Enable then, so that
//       only the arbiter decides.
//     - flow (FLOW): as wait, but Bus Master Enable comes and goes. The
//       queue's head leaves within WAIT_N clocks: a request never waits
//       for Bus Master Enable there (the D3hot deadlock).
//     - pass (PASS): the host gives no NP header credit, so reads stall.
//       The head leaves within WAIT_N clocks, unless it is a read and an
//       earlier one is parked: posted TLPs and Completions pass a blocked
//       read (Table 2-40).
//     - gate (GATE): the host grants NPH0 NP header credits, and one more
//       now and then for a read that went. The user writes a read only
//       while fc_nph is above 0, as dma_tx. fc_nph is exact (credits granted
//       less reads written, a clock late), no read is written beyond the
//       credits, and the head leaves within WAIT_N clocks: posted TLPs never
//       wait behind a read.
//==========================================================================

module fv_tlp_tx
  import tl_pkg::*;
  import dll_pkg::*;
#(
    parameter bit WAIT   = 1'b0,  // 1: the wait check, and what it assumes
    parameter bit D2A    = 1'b1,  // 0: no D2a check (old: only the wait is asked of it)
    parameter bit FLOW   = 1'b0,  // 1: the flow check
    parameter bit PASS   = 1'b0,  // 1: the pass check
    parameter bit GATE   = 1'b0,  // 1: the gate check
    parameter int NPH0   = 2,  // GATE: NP header credits at InitFC
    parameter int WAIT_N = 20
) (
    input logic     clk,
    // the user: a word now, and the TLP's fields at its first
    input logic     u_we,
    input logic     u_last,
    input logic     u_post,      // posted (MWr, Msg), else a Completion or MRd
    input logic     u_req,       // a request: it waits for Bus Master Enable
    // the host's non-posted requests, and the RX side
    input logic     r_in,        // one comes
    input logic     r_track,     // ... and it is the one checked
    input logic     r_take,      // the oldest is taken ...
    input logic     r_cpl,       // ... and cpl_gen answers it, else the user
    // cpl_gen, when idle
    input logic     i_msi,       // an MSI
    input logic     i_long,      // 3 words, else 2
    input fc_dllp_t rx_dllp,
    input logic     tx_ready,
    input logic     bme
);

  // ---- Reset: 3 clocks --------------------------------------------------------------------
  logic [1:0] rst_cnt = '0;
  logic       rst_n;
  assign rst_n = (rst_cnt == 2'd3);

  always_ff @(posedge clk) begin
    if (!rst_n) begin
      rst_cnt <= rst_cnt + 1'b1;
    end
  end

  // ---- The user's TX queue: a TLP's words in a row, 2 or 3 of them ------------------------
  logic       mid;  // inside a TLP
  logic [1:0] u_pos;  // its word
  logic       u_full;
  logic [3:0] w_no;  // the next word's number
  logic       we, first, last;
  tl_txq_t    word;
  logic       t_post, t_req;  // the TLP being written

  assign first = ~mid;
  assign last  = (u_pos == 2'd2) | ((u_last | (t_req & ~t_post)) & (u_pos != 2'd0));
  assign we    = u_we & ~u_full & rst_n;

  logic  rd_in;  // a read's first word is written
  assign rd_in = we & first & ~u_post & u_req;
  always_comb begin
    word               = '0;
    word.user.fc_class = (first ? u_post : t_post) ? FC_P : FC_NP;
    word.user.req      = first ? u_req : t_req;
    word.user.credits  = 9'd1;
    word.user.first    = first;
    word.last          = last;
    word.data          = {1'b1, 59'd0, w_no};  // [63]: the user's
  end

  always_ff @(posedge clk) begin
    if (!rst_n) begin
      mid   <= 1'b0;
      u_pos <= '0;
      w_no  <= '0;
    end
    else if (we) begin
      mid   <= ~last;
      u_pos <= last ? 2'd0 : u_pos + 1'b1;
      w_no  <= w_no + 1'b1;
      if (first) begin
        t_post <= u_post;
        t_req  <= u_req;
      end
    end
  end

  logic    app_valid, app_tx_ready;
  tl_txq_t app_head;

  tlp_queue #(
      .ADDR_W     (3),
      .W          ($bits(tl_txq_t)),
      .GUARD_FULL (1'b0)
  ) u_queue (
      .clk    (clk),
      .rst_n  (rst_n),
      .we     (we),
      .start  (1'b0),
      .wdata  (word),
      .commit (we & last),
      .full   (u_full),
      .drop   (  /*LINT:OK*/),
      .pop    (app_tx_ready),
      .valid  (app_valid),
      .head   (app_head),
      .empty  (  /*LINT:OK*/)
  );

  // ---- The host's requests: up to 8 waiting, taken in order --------------------------------
  logic [3:0] r_cnt;  // waiting
  logic       np_in, np_take, np_cpl;

  // ---- cpl_gen: one TLP at a time, held until taken ---------------------------------------
  // A Completion shows the clock after its request is taken, as from tlp_rx_dispatch
  struct packed {
    logic        valid;
    logic        first;
    logic        last;
    logic        half;
    fc_class_e   fc_class;
    fc_data_t    data_credits;
    logic [63:0] data;
  } int_src;  // onto int_tlp (tuser: tl_src_user_t)
  logic       int_ready;
  logic       i_on, i_three, i_is_cpl;
  logic [1:0] i_pos;  // its word
  logic [3:0] i_no;  // the TLP's number

  assign np_in   = r_in & (r_cnt != 4'd8) & rst_n;
  assign np_take = r_take & (r_cnt != 4'd0) & (~r_cpl | ~i_on) & rst_n;
  assign np_cpl  = r_cpl;

  always_ff @(posedge clk) begin
    if (!rst_n) begin
      r_cnt <= '0;
    end
    else begin
      r_cnt <= r_cnt + 4'(np_in) - 4'(np_take);
    end
  end

  always_comb begin
    int_src              = '0;
    int_src.valid        = i_on;
    int_src.first        = (i_pos == 2'd0);
    int_src.last         = (i_pos == 2'd2) | ((i_pos == 2'd1) & ~i_three);
    int_src.fc_class     = i_is_cpl ? FC_CPL : FC_P;
    int_src.data_credits = 12'd1;
    int_src.data         = {1'b0, 59'd0, i_no};
  end

  // the two sources as streams to tlp_tx
  axis_if #(.USER_W($bits(tl_src_user_t))) int_tlp ();
  axis_if #(.USER_W($bits(tl_txq_user_t))) app_txq ();

  assign int_tlp.tvalid = int_src.valid;
  assign int_tlp.tlast  = int_src.last;
  assign int_tlp.tkeep  = TLP_KEEP_ALL;
  assign int_tlp.tuser  = tl_src_user_t'{
          first: int_src.first,
          half: int_src.half,
          fc_class: int_src.fc_class,
          data_credits: int_src.data_credits
      };
  assign int_tlp.tdata  = int_src.data;
  assign int_ready      = int_tlp.tready;
  assign app_txq.tvalid = app_valid;
  assign app_txq.tlast  = app_head.last;
  assign app_txq.tkeep  = TLP_KEEP_ALL;
  assign app_txq.tuser  = app_head.user;
  assign app_txq.tdata  = app_head.data;
  assign app_tx_ready   = app_txq.tready;

  always_ff @(posedge clk) begin
    if (!rst_n) begin
      i_on  <= 1'b0;
      i_pos <= '0;
      i_no  <= '0;
    end
    else if (!i_on) begin
      i_on     <= (np_take & np_cpl) | i_msi;
      i_three  <= i_long;
      i_is_cpl <= np_take & np_cpl;
    end
    else if (int_ready) begin
      i_pos <= int_src.last ? 2'd0 : i_pos + 1'b1;
      if (int_src.last) begin
        i_on <= 1'b0;
        i_no <= i_no + 1'b1;
      end
    end
  end

  // WAIT, FLOW: InitFC1 of 0 for each class, infinite (2.6.1), and nothing
  // more. PASS: none for NP, so a read never gets a header credit. GATE:
  // NPH0 for NP, then an UpdateFC with one more when rx_dllp.valid says so,
  // for a read that went (g_lim: the limit granted, n_rd: reads written,
  // n_gone: reads sent).
  localparam bit ENV = WAIT | FLOW | PASS | GATE;  // the arbiter's world, not the free one
  fc_dllp_t   init_dllp;
  logic [1:0] init_no;
  logic [4:0] g_lim, n_rd, n_gone;
  logic       g_upd;  // GATE: the host returns a credit

  assign g_upd = GATE & (init_no == 2'd3) & rx_dllp.valid & (g_lim < n_gone + 5'(NPH0));

  always_comb begin
    init_dllp             = '0;
    init_dllp.valid       = rst_n & (init_no != 2'd3) & ~(PASS & (fc_class_e'(init_no) == FC_NP));
    init_dllp.packet_type = DLLP_INITFC1;
    init_dllp.update_type = fc_class_e'(init_no);
    if (GATE && (fc_class_e'(init_no) == FC_NP)) begin
      init_dllp.cred.hdr = 8'(NPH0);
    end
    if (g_upd) begin
      init_dllp.valid       = 1'b1;
      init_dllp.packet_type = DLLP_UPDATEFC;
      init_dllp.update_type = FC_NP;
      init_dllp.cred.hdr    = 8'(g_lim + 1'b1);
    end
  end

  always_ff @(posedge clk) begin
    if (!rst_n) begin
      init_no <= '0;
    end
    else if (init_no != 2'd3) begin
      init_no <= init_no + 1'b1;
    end
  end

  // ---- The DUT ----------------------------------------------------------------------------------
  // tx: the DUT's beat to the DLL, in the TL's byte order. Its first is the
  // beat after tlast, as the DLL takes it.
  typedef struct packed {
    logic        valid;
    logic        first;
    logic        last;
    logic [63:0] data;
  } beat_t;
  beat_t    tx;
  logic     tx_in;  // inside a TLP: from its first beat to its tlast
  axis_if #(.USER_W(1)) tl_dll ();
  assign    tx.valid      = tl_dll.tvalid;
  assign    tx.first      = tl_dll.tvalid & ~tx_in;
  assign    tx.last       = tl_dll.tlast;
  assign    tx.data       = wire_byte_swap(tl_dll.tdata);
  assign    tl_dll.tready = tx_ready;

  always_ff @(posedge clk) begin
    if (!rst_n) begin
      tx_in <= 1'b0;
    end
    else if (tx.valid) begin
      tx_in <= ~tx.last;
    end
  end

  logic     rd_sent;  // a read went, or was dropped
  logic     [7:0] fc_nph;
  logic     tx_app;  // a user word on tx
  assign    tx_app = tx.valid & tx.data[63];

  tlp_tx u_tx (
      .clk               (clk),
      .rst_n             (rst_n),
      .dl_up             (rst_n),
      .dl_inactive       (1'b0),
      .rx_dllp           (ENV ? init_dllp : rx_dllp),
      .s_axis_int        (int_tlp),
      .s_axis_app        (app_txq),
      .app_p_in          (we & first & u_post),
      .app_np_in         (rd_in),
      .fc_nph            (fc_nph),
      .np_in             (np_in),
      .np_take           (np_take),
      .np_cpl            (np_cpl),
      .bus_master_enable (WAIT | PASS | GATE | bme),
      .m_axis_tlp        (tl_dll),
      .rd_sent           (rd_sent),
      .rd_drop           (  /*LINT:OK*/),
      .rd_tag            (  /*LINT:OK*/),
      .wr_drop           (  /*LINT:OK*/)
  );

  // ---- Order: each user word leaves once, in order, and goes out or is dropped -------------
  logic [3:0] pop_no;  // the next word to leave the queue
  logic       popped;  // last clock: a word left ...
  tl_txq_t    popped_w;  // ... this one
  logic       p_post, p_req, p_gone;  // the TLP leaving: its fields, it is dropped
  logic       p_drop;  // ... a read dropped, not parked
  logic [3:0] out_i_no;  // cpl_gen's next TLP on tx

  always_ff @(posedge clk) begin
    if (!rst_n) begin
      pop_no   <= '0;
      popped   <= 1'b0;
      out_i_no <= '0;
    end
    else begin
      popped   <= app_tx_ready;
      popped_w <= app_head;
      if (app_tx_ready) begin
        pop_no <= pop_no + 1'b1;
      end
      if (tx.valid && !tx.data[63] && tx.last) begin
        out_i_no <= out_i_no + 1'b1;
      end
    end
  end

  always_ff @(posedge clk) begin
    if (app_tx_ready && app_head.user.first) begin
      p_post <= (app_head.user.fc_class == FC_P);
      p_drop <= rd_sent;
      p_req  <= app_head.user.req;
    end
    if (popped && popped_w.user.first) begin
      p_gone <= !tx_app;
    end
  end

  // The park, as seen from here: the latest read that left unseen, not
  // dropped. A read dropped at the head shows rd_sent as its first word
  // leaves. The parked one may go out later, whole. If the park drops it,
  // the next parked read replaces it here.
  logic       sh_v;  // a read may come from the park ...
  logic [3:0] sh_no;  // ... its next word
  logic       sh_first;  // ... the first
  logic       tx_now;  // a user word on tx is last clock's
  logic       tx_sh;  // ... or the parked read's

  assign tx_now = popped && (tx.data[3:0] == popped_w.data[3:0])
                && (tx.first == popped_w.user.first);
  assign tx_sh  = sh_v && (tx.data[3:0] == sh_no);

  always_ff @(posedge clk) begin
    if (!rst_n) begin
      sh_v <= 1'b0;
    end
    else if (popped && popped_w.user.first && !tx_app && !p_post && !p_drop) begin
      sh_v     <= 1'b1;
      sh_no    <= popped_w.data[3:0];
      sh_first <= 1'b1;
    end
    else if (tx_app && !tx_now && tx_sh) begin
      sh_v     <= !tx.last;
      sh_no    <= sh_no + 1'b1;
      sh_first <= 1'b0;
    end
  end

  always_ff @(posedge clk) begin
    if (rst_n) begin
      if (app_tx_ready) begin
        a_pop_valid : assert (app_valid);
        a_pop_order : assert (app_head.data[3:0] == pop_no);
      end
      // a user word on tx left last clock, or is the parked read's
      if (tx_app) begin
        a_tx_popped : assert (tx_now || (tx_sh && (tx.first == sh_first)));
      end
      // a word that left and is not on tx: its TLP is a request, whole
      if (popped && popped_w.user.first && !tx_app) begin
        a_drop_preq : assert (p_req);
      end
      if (popped && !popped_w.user.first) begin
        a_drop_whole : assert (tx_app == !p_gone);
      end
      // cpl_gen's TLPs go out in order
      if (tx.valid && !tx.data[63] && tx.first) begin
        a_int_order : assert (tx.data[3:0] == out_i_no);
      end
    end
  end

  // ---- D2a: the posted TLPs queued before a request go before its Completion -------------
  // queued: written posted TLPs whose first word has not left. The tracked
  // request takes that count as it comes; it counts down as they leave.
  // trk: 1 the request waits (trk_pos ahead of it), 2 its Completion is due
  // or shown.
  logic [3:0] queued, ahead, ahead_t;  // ahead_t: queued before the take
  logic [1:0] trk;
  logic [2:0] trk_pos;
  logic       p_out;  // a posted TLP's first word leaves
  logic       cpl_first;  // the Completion's first word is taken
  logic [4:0] waited;  // clocks the tracked Completion has waited, none ahead_t

  assign p_out     = app_tx_ready & app_head.user.first & (app_head.user.fc_class == FC_P);
  assign cpl_first = int_ready & int_src.first & i_is_cpl;

  always_ff @(posedge clk) begin
    if (!rst_n) begin
      queued  <= '0;
      ahead   <= '0;
      ahead_t <= '0;
      trk     <= '0;
      trk_pos <= '0;
      waited  <= '0;
    end
    else begin
      queued <= queued + 4'(we & first & u_post) - 4'(p_out);
      if (np_in && r_track && (trk == 2'd0)) begin
        trk     <= 2'd1;
        trk_pos <= 3'(r_cnt - 4'(np_take));
        ahead   <= queued - 4'(p_out);
      end
      else begin
        if (p_out && (ahead != '0)) begin
          ahead <= ahead - 1'b1;
        end
        if (p_out && (ahead_t != '0)) begin
          ahead_t <= ahead_t - 1'b1;
        end
        if ((trk == 2'd1) && np_take) begin
          if (trk_pos != '0) begin
            trk_pos <= trk_pos - 1'b1;
          end
          else begin
            trk <= np_cpl ? 2'd2 : 2'd0;  // the user's: not tracked
            ahead_t <= queued - 4'(p_out);
          end
        end
        if ((trk == 2'd2) && cpl_first) begin
          trk <= 2'd0;
        end
      end
      if ((trk == 2'd2) && i_on && int_src.first && (ahead_t == '0) && !int_ready && (init_no == 2'd3)) begin
        waited <= (waited == 5'd31) ? waited : waited + 1'b1;
      end
      else begin
        waited <= '0;
      end
    end
  end

  always_ff @(posedge clk) begin
    if (rst_n) begin
      if (D2A && (trk == 2'd2) && cpl_first) begin
        a_d2a : assert (ahead == '0);
      end
      if (WAIT) begin
        a_wait : assert (waited <= 5'(WAIT_N));
      end
    end
  end

  // ---- FLOW, PASS: the queue's head moves on --------------------------------------------------
  // h_wait: clocks a TLP's first word has waited at the head. PASS excuses a
  // read behind a parked one.
  logic [4:0] h_wait;
  logic       h_np;  // the head is a read, and a read is parked

  assign h_np = app_head.user.req & (app_head.user.fc_class == FC_NP) & sh_v;

  always_ff @(posedge clk) begin
    if (!rst_n || !app_valid || !app_head.user.first || app_tx_ready || (init_no != 2'd3)) begin
      h_wait <= '0;
    end
    else begin
      h_wait <= (h_wait == 5'd31) ? h_wait : h_wait + 1'b1;
    end
  end

  always_ff @(posedge clk) begin
    if (rst_n) begin
      if (FLOW) begin
        a_flow : assert (h_wait <= 5'(WAIT_N));
      end
      if (PASS) begin
        a_pass : assert ((h_wait <= 5'(WAIT_N)) || h_np);
      end
    end
  end

  // ---- GATE: reads only with a credit ---------------------------------------------------------
  logic [4:0] g_left;  // credits granted less reads written, last clock

  always_ff @(posedge clk) begin
    if (!rst_n) begin
      g_lim  <= '0;
      n_rd   <= '0;
      n_gone <= '0;
      g_left <= '0;
    end
    else begin
      if (init_dllp.valid && (init_no == 2'(FC_NP))) begin
        g_lim <= 5'(NPH0);
      end
      else if (g_upd) begin
        g_lim <= g_lim + 1'b1;
      end
      n_rd   <= n_rd + 5'(rd_in);
      n_gone <= n_gone + 5'(rd_sent);
      g_left <= g_lim - n_rd;
    end
  end

  always_ff @(posedge clk) begin
    if (rst_n && GATE) begin
      a_gate_nph : assert (fc_nph == 8'(g_left));
      a_gate_cnt : assert (n_rd <= g_lim);
      a_gate_head : assert (h_wait <= 5'(WAIT_N));
    end
  end

  // ---- What the world may do -------------------------------------------------------------------
  // WAIT, FLOW, PASS: the DLL is busy at most 2 clocks in a row
  logic [1:0] busy;

  always_ff @(posedge clk) begin
    if (!rst_n || tx_ready) begin
      busy <= '0;
    end
    else begin
      busy <= busy + 1'b1;
    end
  end

  always_comb begin
    if (ENV) begin
      m_dll_ready : assume (busy < 2'd2 || tx_ready);
    end
    // GATE: the user is a DMA, posted writes and reads, a read only with fc_nph above 0
    if (GATE && we && first) begin
      m_gate_kind : assume (u_post || u_req);
    end
    if (GATE && rd_in) begin
      m_gate_rd : assume (!fc_nph[7] && (fc_nph != 8'd0));
    end
  end

endmodule : fv_tlp_tx

// -----------------------------------------------------------------------------
// Project:     openCologne-PCIE
// Description: NLnet-sponsored open-source implementation
// Version:     1.0
// Date:        Dec 17, 2026
// -----------------------------------------------------------------------------
