// SPDX-FileCopyrightText: 2026 Chili.CHIPS
//
// SPDX-License-Identifier: BSD-3-Clause

//==========================================================================
// openCologne-PCIE * NLnet-sponsored open-source implementation
//--------------------------------------------------------------------------
// Description:
//   tl_top: the Transaction Layer, between the DLL (dll_if) and trn_bridge.
//   Its user side follows the AMD PCIE_2_1 in EP mode (UG477): TLPs on
//   trn_tx_if / trn_rx_if (TRN cut to what we use; trn_compat maps it back)
//   and the cfg sideband. trn_bridge, as on openPCIE, turns them into the
//   SOC's two AXI-Stream streams. Its job:
//
//   - flow control: UpdateFC credits to the DLL; a TLP waits until the link
//     partner has advertised room for it;
//   - the configuration space: answer Configuration Requests itself, and
//     capture the bus and device number the host assigns (cfg);
//   - the rest: Memory Requests and Completions to the SOC on TRN RX, its
//     TLPs from TRN TX. A TX TLP waits in a buffer of 2^TRN_TX_ADDR_W - 1
//     beats; trn_bridge throttles the SOC on its free_words, as PCIE_2_1 on
//     tbuf_av. A TLP begun is taken whole; trn_tx.rdy drops between TLPs
//     while a largest TLP would not fit.
//
//   DL_Down (dl_up low) resets the TL, config space included (tlp_tx's
//   credits clear in DL_Inactive). trn_bridge and the SOC reset on the same
//   edge, so no TLP is cut short on TRN RX. Only AER's sticky status stays:
//   it runs on rst_n (aer_cap).
//==========================================================================

module tl_top
  import top_pkg::*;
  import tl_pkg::*;
  import trn_pkg::*;
  import dll_pkg::*;
(
    input logic clk,   // PCLK
    input logic rst_n, // mac_rst_n

    dll_if.tl dll,

    trn_tx_if.dst trn_tx,  // TLPs from trn_bridge
    trn_rx_if.src trn_rx,  // TLPs to trn_bridge

    // the DMA (dma_top), 0 without it
    input cpl_err_t cpl_err,  // its failed reads, Unexpected Completions: Status, AER
    input logic     rd_pend,  // it has reads outstanding: Transactions Pending

    // the link counters (link_counters), for configuration space
    input  link_cnt_t                  link_cnt,
    output logic      [LINK_CNT_N-1:0] link_cnt_clr,

    cfg_if.core cfg  // status sideband to the SOC
);


  logic               dl_up;
  logic               dl_inactive;

  tl_beat_t           tx;

  // the receive queues, [0] P with the Completions, [1] NP
  tl_rxq_t            q_word;
  logic               q_start;
  logic        [ 1:0] q_we;
  logic        [ 1:0] q_commit;
  logic        [ 1:0] q_drop;  // a TLP that did not fit, dropped whole
  logic               p_kept;  // ... not dropped: the ordering counts take only these
  logic               np_kept;
  logic               p_commit;
  logic        [ 1:0] q_pop;
  logic        [ 1:0] q_valid;
  tl_rxq_t     [ 1:0] q_head;

  // the transmit queue
  logic               app_in;
  logic               app_we;
  // checkrtl: data, the beat, a clock later; its kind counts only with
  // app_we (fc_nph, nph_in)
  (* checkrtl_data *)
  hdr_dw01_t          app_q_dw01;
  logic               app_q_first;
  // checkrtl: data, the beat's eof; taken only with app_we
  (* checkrtl_data *)
  logic               app_q_last;
  tlp_kind_e          app_kind;
  tl_txq_t            app_word;
  logic               app_commit;
  logic               app_p_in;  // a posted TLP's first word goes in: tlp_tx counts it (D2a)
  logic               app_p_out;  // ... and out: cpl_gen counts them for the MSI
  logic               app_np_in;  // a non-posted request's first word goes in (fc_nph)
  logic               np_take;  // the RX dispatcher takes a non-posted TLP ...
  logic               np_cpl;  // ... and cpl_gen answers it
  tl_txq_t            app_head;
  logic               app_valid;
  trn_words_t         app_free;  // words there is room for
  trn_words_t         app_free_next;
  logic               app_q_mid;
  logic               app_q_mid_next;
  logic               tx_room;
  logic               app_tx_ready;
  tl_app_rx_t         app_rx;

  fc_rel_t            dp_rel;
  tl_err_t            err;
  tl_cfg_acc_t        cfg_acc;
  logic        [31:0] cfg_rdata;
  tl_id_t             id;
  tl_sspl_t           sspl;
  tl_cfg_t            tl_cfg;
  tl_msi_t            msi;
  logic               msg_cor;
  logic               msg_nonfatal;
  logic               msg_fatal;

  logic               cpl_ready;
  logic               cpl_soon;
  logic               cpl_due;
  logic               cpl_hold;
  logic               cpl_req;
  tl_cpl_t            cpl;
  tl_src_t            int_src;
  logic               int_ready;

  always_ff @(posedge clk or negedge rst_n) begin
    if (!rst_n) begin
      dl_up        <= 1'b0;
      dl_inactive  <= 1'b1;
      trn_tx.rdy   <= 1'b0;
      dll.mps_256  <= 1'b0;
      cfg.dcommand <= '0;
    end
    else begin
      dl_up        <= (dll.dl_state == DL_INITFC2) | (dll.dl_state == DL_ACTIVE);
      dl_inactive  <= (dll.dl_state == DL_INACTIVE);
      trn_tx.rdy   <= (dll.dl_state == DL_ACTIVE) & tx_room;
      // Max_Payload_Size from flops: the config space is far from the DLL
      // and from the user's blocks. Only a config write changes it, so a
      // clock late makes no difference
      dll.mps_256  <= (tl_cfg.dev_control.max_payload != SZ_128B);
      cfg.dcommand <= tl_cfg.dev_control;
    end
  end

  assign dll.tx_tlp.data = wire_byte_swap(tx.data);
  assign dll.tx_tlp.valid = tx.valid;
  assign dll.tx_tlp.first = tx.first;
  assign dll.tx_tlp.last = tx.last;
  assign dll.ext_synch = tl_cfg.ext_synch;

  // The transmit queue's word: what tlp_tx needs of the TLP, decoded from flops on
  // the way into the RAM
  assign app_in = trn_tx.vld & trn_tx.rdy;
  assign app_kind = tlp_kind(app_q_dw01.dw0);
  assign app_word.fc_class = tlp_class(app_kind);
  assign app_word.req      = (app_kind == K_MRD)
                           | (app_kind == K_MRDLK)
                           | (app_kind == K_MWR)
                           | (app_kind == K_IORD)
                           | (app_kind == K_IOWR)
                           | (app_kind == K_ATOMIC);
  assign app_word.half = tlp_last_half(app_q_dw01.dw0);
  assign app_word.credits = 9'(tlp_data_credits(app_q_dw01.dw0));
  assign app_word.first = app_q_first;
  assign app_word.last = app_q_last;
  assign app_word.data = app_q_dw01;

  // app_q_first with a reset: nph_in takes it to the DMA's read gate
  always_ff @(posedge clk or negedge dl_up) begin
    if (!dl_up) begin
      app_we      <= 1'b0;
      app_q_first <= 1'b1;
    end
    else begin
      app_we      <= app_in;
      app_q_first <= ~app_q_mid;
    end
  end

  always_ff @(posedge clk) begin
    app_q_dw01 <= trn_dw_swap(trn_tx.dat);
    app_q_last <= trn_tx.eof;
  end

  // room for a whole TLP at its first beat: free after this clock's write,
  // without the beats the queue reads out (an underestimate, never over)
  assign app_commit     = app_we & app_q_last;
  assign app_p_in       = app_we & app_q_first & (app_word.fc_class == FC_P);
  assign app_np_in      = app_we & app_q_first & app_word.req & (app_word.fc_class == FC_NP);
  assign app_q_mid_next = app_in ? ~trn_tx.eof : app_q_mid;
  assign app_free_next  = app_free - trn_words_t'(app_in);
  assign tx_room        = app_q_mid_next | (app_free_next >= trn_words_t'(TRN_TLP_MAX_BEATS));

  always_ff @(posedge clk or negedge dl_up) begin
    if (!dl_up) begin
      app_free <= '1;  // the RAM's words, less one
    end
    else begin
      app_free <= app_free_next + trn_words_t'(app_tx_ready);
    end
  end

  always_ff @(posedge clk or negedge dl_up) begin
    if (!dl_up) begin
      app_q_mid <= 1'b0;
    end
    else begin
      app_q_mid <= app_q_mid_next;
    end
  end

  assign trn_tx.free_words = app_free;
  assign cfg.nph_in        = app_np_in;  // the DMA's read gate (dma_tx)

  assign trn_rx.dat        = trn_dw_swap(app_rx.data);
  assign trn_rx.eof        = app_rx.last;
  assign trn_rx.vld        = app_rx.valid;
  assign trn_rx.cpl        = app_rx.cpl;

  // The BAR of a request (UG477 trn_rbar_hit): BAR1 or BAR2 as tlp_rx marked
  // it (only those with a hw_pio), else BAR0; none for a Completion
  logic [1:0] rx_hit;  // BAR1, BAR2
  assign      rx_hit = 2'(app_rx.hit) & {PLUS_BAR1_PIO, PLUS_BAR2_BURSTPIO};
  assign trn_rx.bar_hit = '{
          rom: 1'b0,
          bar: {3'b000, rx_hit[0], rx_hit[1], ~app_rx.cpl & ~|rx_hit}
      };
  assign trn_rx.dma_csr = app_rx.dma_csr;

  assign cfg.id.bus = tl_cfg.bus_number;
  assign cfg.id.device = tl_cfg.device_number;
  assign cfg.id.func = 3'd0;
  assign cfg.msi_en = msi.enable;
  assign cfg.bme = tl_cfg.bus_master_enable;
  assign cfg.command = tl_cfg.command;

  // a posted TLP's first word leaves the TX queue, sent or dropped: the MSI
  // waits for those queued before its request (cpl_gen, 2.4.1)
  assign app_p_out = app_tx_ready & app_head.first & (app_head.fc_class == FC_P);

  tlp_rx u_rx (
      .clk           (clk),
      .rst_n         (dl_up),
      .rx            (dll.rx_tlp),
      .cfg           (tl_cfg),
      .q_word        (q_word),
      .q_start       (q_start),
      .q_we          (q_we),
      .q_commit      (q_commit),
      .p_commit      (p_commit),
      .rel           (dp_rel),
      .alloc         (dll.credits),
      .alloc_new     (dll.credits_new),
      .err_malformed (err.malformed),
      .err_overflow  (err.overflow)
  );

  tlp_queue #(
      .ADDR_W (TL_P_ADDR_W),
      .W      ($bits(tl_rxq_t))
  ) u_p_queue (
      .clk    (clk),
      .rst_n  (dl_up),
      .we     (q_we[0]),
      .start  (q_start),
      .wdata  (q_word),
      .commit (q_commit[0]),
      .full   (  /*LINT:OK*/),
      .drop   (q_drop[0]),
      .pop    (q_pop[0]),
      .valid  (q_valid[0]),
      .head   (q_head[0]),
      .empty  (  /*LINT:OK*/)
  );

  tlp_queue #(
      .ADDR_W (TL_NP_ADDR_W),
      .W      ($bits(tl_rxq_t))
  ) u_np_queue (
      .clk    (clk),
      .rst_n  (dl_up),
      .we     (q_we[1]),
      .start  (q_start),
      .wdata  (q_word),
      .commit (q_commit[1]),
      .full   (  /*LINT:OK*/),
      .drop   (q_drop[1]),
      .pop    (q_pop[1]),
      .valid  (q_valid[1]),
      .head   (q_head[1]),
      .empty  (  /*LINT:OK*/)
  );

  tlp_queue #(
      .ADDR_W     (TRN_TX_ADDR_W),
      .W          ($bits(tl_txq_t)),
      .GUARD_FULL (1'b0)              // tx_room keeps a whole TLP's room: never full
  ) u_app_queue (
      .clk    (clk),
      .rst_n  (dl_up),
      .we     (app_we),
      .start  (1'b0),           // no TLP is taken back
      .wdata  (app_word),
      .commit (app_commit),
      .full   (  /*LINT:OK*/),
      .drop   (  /*LINT:OK*/),
      .pop    (app_tx_ready),
      .valid  (app_valid),
      .head   (app_head),
      .empty  (  /*LINT:OK*/)
  );

  // ---- The receive queues' room (2.6.1; sizes: tl_pkg) ----------------------------
  // What the DMA leaves is the other requesters' budget, RD_BUDGET_WORDS of
  // Completions outstanding (5.tlp/README.md). A TLP that does not fit is
  // dropped whole (tlp_queue): a Completion so lost is the Requester's
  // Completion Timeout
  assign p_kept  = p_commit & ~q_drop[0];
  assign np_kept = q_commit[1] & ~q_drop[1];

`ifndef SYNTHESIS
  // (a check, should anyone set the depths by hand)
  localparam int RD_BUDGET_WORDS = (1 << TL_P_ADDR_W) - 1 - TL_P_CREDIT_WORDS - TL_DMA_CPL_WORDS;

  initial begin : a_room
    if (RD_BUDGET_WORDS < TL_RD_RESERVE_WORDS || TL_NP_CREDIT_WORDS > (1 << TL_NP_ADDR_W) - 1) begin
      $fatal(1, "tl_top: the receive queues are too small: P %0d of %0d words, NP %0d of %0d",
             TL_P_NEED_WORDS, (1 << TL_P_ADDR_W) - 1, TL_NP_CREDIT_WORDS, (1 << TL_NP_ADDR_W) - 1);
    end
  end

  // a TLP dropped for want of room: never a posted or non-posted one (the
  // credits fit, above); a Completion only past the requesters' budget
  always @(posedge clk or negedge rst_n) begin : a_q_drop
    // (the queues reset while DL_Up is low: no drop then)
    if (rst_n && (q_drop != '0)) begin
      if (q_drop[1] || !q_word.is_cpl) begin
        $error("tl_top: a %s TLP dropped, the queue full: its credits did not fit",
               q_drop[1] ? "non-posted" : "posted");
      end
      else begin
        $warning("tl_top: a Completion dropped, the P queue full: %s (RD_BUDGET_WORDS %0d)",
                 "reads outstanding past the budget", RD_BUDGET_WORDS);
      end
    end
  end
`endif

  tlp_rx_dispatch u_rx_dispatch (
      .clk           (clk),
      .rst_n         (dl_up),
      .q_head        (q_head),
      .q_valid       (q_valid),
      .q_pop         (q_pop),
      .p_commit      (p_kept),
      .np_commit     (np_kept),
      .app_rx        (app_rx),
      .app_rx_ready  (trn_rx.rdy),
      .cfg_acc       (cfg_acc),
      .cfg_rdata     (cfg_rdata),
      .id            (id),
      .sspl          (sspl),
      .cpl_ready     (cpl_ready),
      .cpl_soon      (cpl_soon),
      .cpl_hold      (cpl_hold),
      .cpl_due       (cpl_due),
      .cpl_req       (cpl_req),
      .cpl           (cpl),
      .np_take       (np_take),
      .np_cpl        (np_cpl),
      .rel           (dp_rel),
      .ev_ur         (err.ur),
      .ev_ur_np      (err.ur_np),
      .ev_poison_mwr (err.poison_mwr),
      .ev_poisoned   (err.poisoned)
  );

  config_space u_cfg_space (
      .clk          (clk),
      .rst_n        (dl_up),
      .rst_sticky_n (rst_n),
      .acc          (cfg_acc),
      .rdata        (cfg_rdata),
      .id           (id),
      .sspl         (sspl),
      .err          (err),
      .dl_err       (dll.dl_err),
      .cpl_err      (cpl_err),
      .rd_pend      (rd_pend),
      .link_cnt     (link_cnt),
      .link_cnt_clr (link_cnt_clr),
      .inj          (dll.err_inj),
      .inj_made     (dll.inj_made),
      .cto_dis      (cfg.cto_dis),
      .msg_cor      (msg_cor),
      .msg_nonfatal (msg_nonfatal),
      .msg_fatal    (msg_fatal),
      .cfg          (tl_cfg),
      .msi          (msi)
  );

  cpl_gen u_cpl_gen (
      .clk          (clk),
      .rst_n        (dl_up),
      .own_id       (cfg.id),
      .cpl_req      (cpl_req),
      .cpl          (cpl),
      .cpl_hold     (cpl_hold),
      .cpl_due      (cpl_due),
      .cpl_ready    (cpl_ready),
      .cpl_soon     (cpl_soon),
      .msg_cor      (msg_cor),
      .msg_nonfatal (msg_nonfatal),
      .msg_fatal    (msg_fatal),
      .msi          (msi),
      .bus_master   (tl_cfg.bus_master_enable),
      .app_p_in     (app_p_in),
      .app_p_out    (app_p_out),
      .int_req      (cfg.int_req),
      .int_rdy      (cfg.int_rdy),
      .src          (int_src),
      .src_ready    (int_ready)
  );

  tlp_tx u_tx (
      .clk               (clk),
      .rst_n             (rst_n),
      .dl_up             (dl_up),
      .dl_inactive       (dl_inactive),
      .rx_dllp           (dll.rx_dllp),
      .int_src           (int_src),
      .int_ready         (int_ready),
      .app_valid         (app_valid),
      .app_head          (app_head),
      .app_tx_ready      (app_tx_ready),
      .app_p_in          (app_p_in),
      .app_np_in         (app_np_in),
      .fc_nph            (cfg.fc_nph),
      .np_in             (np_kept),
      .np_take           (np_take),
      .np_cpl            (np_cpl),
      .bus_master_enable (tl_cfg.bus_master_enable),
      .tx                (tx),
      .tx_half           (dll.tx_tlp.half),
      .tx_ready          (dll.tx_tlp_ready),
      .rd_sent           (cfg.rd_sent),
      .rd_drop           (cfg.rd_drop),
      .rd_tag            (cfg.rd_tag)
  );

endmodule : tl_top

// -----------------------------------------------------------------------------
// Project:     openCologne-PCIE
// Description: NLnet-sponsored open-source implementation
// Version:     1.0
// Date:        Oct 18, 2026
// -----------------------------------------------------------------------------
