// SPDX-FileCopyrightText: 2026 Chili.CHIPS
//
// SPDX-License-Identifier: BSD-3-Clause

//==========================================================================
// openCologne-PCIE * NLnet-sponsored open-source implementation
//--------------------------------------------------------------------------
// Description:
//   tlp_tx: the TL's transmit side. It tracks the host's credit limits and
//   our use of them (2.6.1.1), picks cpl_gen's or the user's next TLP, gates
//   it on credits and streams it to the DLL. A user's read that waits for
//   credits steps aside, so the TLPs behind it go on (2.4.1). fc_nph tells
//   the user how many reads more have a credit.
//==========================================================================

module tlp_tx
  import tl_pkg::*;
  import dll_pkg::*;
#(
    // Simulation only: 1 plants pci_eerie's arbiter race (below, 5.sim TX_RACE=1)
`ifdef TLP_TX_SIM_RACE
    parameter bit SIM_RACE = 1'b1
`else
    parameter bit SIM_RACE = 1'b0
`endif
) (
    input  logic     clk,
    input  logic     rst_n,              // the credits: they come in DL_Init, before DL_Up
    input  logic     dl_up,              // the rest
    input  logic     dl_inactive,
    input  fc_dllp_t rx_dllp,

    axis_if.slave    s_axis_int,         // cpl_gen's TLPs; tuser: tl_src_user_t
    axis_if.slave    s_axis_app,         // the user's, the TX queue's head; tuser: tl_txq_user_t
    input  logic     app_p_in,           // a user's posted TLP enters the TX queue
    input  logic     app_np_in,          // ... a non-posted request
    output fc_hdr_t  fc_nph,             // NP header credits for the user (below)
    input  logic     np_in,              // a non-posted request enters the RX queue
    input  logic     np_take,            // the oldest one is taken ...
    input  logic     np_cpl,             // ... and cpl_gen will answer it
    input  logic     bus_master_enable,

    axis_if.master   m_axis_tlp,         // to the DLL: tready gates a TLP's first beat (dll_top)

    output logic     rd_sent,            // a user's non-posted request went out ...
    output logic     rd_drop,            // ... or was dropped, never on the link
    output tlp_tag_t rd_tag,             // ... with this Tag: its Completion Timeout starts
    output tx_src_t  wr_drop             // a user's posted request was dropped: whose
);

  typedef enum logic {
    SRC_INT = 1'b0,
    SRC_APP = 1'b1
  } src_e;

  logic         start;  // a TLP passes the gate

  // ---- The two sources, out of their streams -------------------------------------------------
  // Each holds a beat until taken. The TLP's fields come with its first beat.
  tl_src_user_t int_user;  // cpl_gen's
  logic         int_ready;
  logic         app_valid;  // the TX queue's
  tl_txq_t      app_head;
  logic         app_tx_ready;

  assign int_user = tl_src_user_t'(s_axis_int.tuser);
  assign s_axis_int.tready = int_ready;
  assign app_valid = s_axis_app.tvalid;
  assign app_head = '{
          user: tl_txq_user_t'(s_axis_app.tuser),
          last: s_axis_app.tlast,
          data: s_axis_app.tdata
      };
  assign s_axis_app.tready = app_tx_ready;

  // ---- The host's credits, per class (2.6.1.1) --------------------------------------------
  // The first InitFC1/2 and each UpdateFC set CREDIT_LIMIT; 0 in InitFC is
  // infinite (2.6.1). CREDITS_CONSUMED starts at 0.
  fc_tx_t    [2:0] fc;
  fc_data_t  [2:0] data_left;  // CREDIT_LIMIT - CREDITS_CONSUMED, a clock late
  logic      [2:0] hdr_ok;  // room for one more header, a clock late
  fc_class_e       c_class;  // the candidate's class ...
  fc_data_t        c_need;  // ... and data credits

  logic  fc_dllp, fc_init, fc_update;
  assign fc_dllp   = rx_dllp.valid & (rx_dllp.update_type != FC_RSVD);
  assign fc_init   = (rx_dllp.packet_type == DLLP_INITFC1) | (rx_dllp.packet_type == DLLP_INITFC2);
  assign fc_update = (rx_dllp.packet_type == DLLP_UPDATEFC);

  // One block per class: Icarus 14 writes a member of fc[i] only at a
  // constant i (iverilog#1895)
  for (genvar i = 0; i < 3; i++) begin : g_fc
    logic  dllp_hit, start_hit;  // the DLLP is for this class; the TLP at the gate is
    assign dllp_hit  = fc_dllp & (rx_dllp.update_type == fc_class_e'(i));
    assign start_hit = start & (c_class == fc_class_e'(i));

    always_ff @(posedge clk or negedge rst_n) begin
      if (!rst_n) begin
        fc[i] <= '0;
      end
      else if (dl_inactive) begin
        fc[i] <= '0;
      end
      else begin
        if (dllp_hit && fc_init && !fc[i].init) begin
          fc[i].limit    <= rx_dllp.cred;
          fc[i].inf_hdr  <= (rx_dllp.cred.hdr == 8'd0);
          fc[i].inf_data <= (rx_dllp.cred.data == 12'd0);
          fc[i].init     <= 1'b1;
        end
        else if (dllp_hit && fc_update) begin  // an infinite one's limit is not looked at
          fc[i].limit <= rx_dllp.cred;
        end
        // For each TLP through the gate:
        // CREDITS_CONSUMED := (CREDITS_CONSUMED + Increment) mod 2^[Field Size]
        if (start_hit) begin
          fc[i].consumed.hdr  <= fc[i].consumed.hdr + 8'd1;
          fc[i].consumed.data <= fc[i].consumed.data + c_need;
        end
      end
    end
  end

  // The gate (2.6.1.1): (CREDIT_LIMIT - (CREDITS_CONSUMED + required)) mod 2^[Field Size]
  // <= 2^[Field Size] / 2, unless infinite. Before InitFC: no room for a header.
  always_ff @(posedge clk) begin
    for (int c = 0; c < 3; c++) begin
      data_left[c] <= fc[c].limit.data - fc[c].consumed.data;
    end
  end

  // hdr_ok has a reset: the park's view (below) switches on it
  always_ff @(posedge clk or negedge rst_n) begin
    if (!rst_n) begin
      hdr_ok <= '0;
    end
    else begin
      for (int c = 0; c < 3; c++) begin
        hdr_ok[c] <= fc[c].inf_hdr | (fc[c].limit.hdr - fc[c].consumed.hdr - 8'd1 <= FC_HDR_HALF);
      end
    end
  end

  // ---- One candidate at a time, at the gate -------------------------------------------------
  // Its verdict (ok_q) is safe a clock late: a limit only grows, and consumed
  // moves only at our own start, reaching data_left 2 clocks later. A TLP of
  // 2 words is out by then, so ok_q skips the clock after a start
  // (start_q). Both sources hold a head until taken.
  src_e cand;
  logic app_go, int_go;  // a TLP's first word is there, and may go
  logic dropping;  // the user's TLP at the head is dropped (below)
  logic c_ok;
  logic v_q, ok_q;  // last clock's verdict on cand, and it is about cand
  logic    start_q;  // a TLP passed the gate last clock: its credits are not in data_left yet
  logic    flip;  // try the other source next

  // The user's TLP the arbiter sees: the queue head, or a read in the park (below)
  logic    a_valid;
  tl_txq_t a_head;
  logic    a_take;  // a word of it is taken, sent or dropped
  logic    race_take;  // SIM_RACE (below)
  logic    pk_sel;  // the arbiter sees the park
  logic    pk_sel_d;

  // D2a: a Completion must not pass a Posted Request (2.4.1). It waits for the
  // user's posted TLPs queued before its request came (counted below), at
  // most a TX queue of them. Those queued after it was taken never hold it:
  // a busy write stream would starve it into the Completion Timeout (2.8).
  p_cnt_t  cpl_ahead;  // posted TLPs still ahead of cpl_gen's Completion

  assign app_go = a_valid & a_head.user.first & (~a_head.user.req | bus_master_enable) & ~dropping;
  assign int_go   = s_axis_int.tvalid
                  & int_user.first
                  & ~((int_user.fc_class == FC_CPL) & (cpl_ahead != '0));

  // if/else here and below: Icarus takes no ?: of enum values (#18)
  always_comb begin
    if (cand == SRC_APP) begin
      c_class = a_head.user.fc_class;
    end
    else begin
      c_class = int_user.fc_class;
    end
  end
  assign c_need = (cand == SRC_APP) ? fc_data_t'(a_head.user.credits) : int_user.data_credits;
  assign c_ok     = ((cand == SRC_APP) ? app_go : int_go)
                  & hdr_ok[c_class]
                  & (fc[c_class].inf_data | (data_left[c_class] - c_need <= FC_DATA_HALF));

  // Switch to the other source when it has a TLP and this one cannot go
  // (none, its TLP under way, or no credits)
  assign flip = ((cand == SRC_APP) ? int_go : app_go) & v_q & ~ok_q;

  always_ff @(posedge clk or negedge dl_up) begin
    if (!dl_up) begin
      cand    <= SRC_INT;
      v_q     <= 1'b0;
      ok_q    <= 1'b0;
      start_q <= 1'b0;
    end
    else begin
      if (flip && (cand == SRC_APP)) begin
        cand <= SRC_INT;
      end
      else if (flip) begin
        cand <= SRC_APP;
      end
      v_q     <= ~flip;
      // a new view (the park or the queue) gets a fresh verdict
      ok_q    <= c_ok & ~start_q & (pk_sel_d == pk_sel);
      start_q <= start;
    end
  end

  // ---- The TLP, word by word -----------------------------------------------------------------
  // A TLP's first word goes as it passes the gate, the rest one a clock. The
  // next TLP starts once tready is back; the DLL drops it from the clock
  // after a TLP's first word to the clock after its last. So one clock goes
  // free between two TLPs.
  logic sending;
  src_e sel;
  src_e cur;  // the source of this clock's word
  logic half;  // the last word has one DW
  logic half_now;
  logic src_valid, src_last, src_take;

  always_comb begin
    if (sending) begin
      cur      = sel;
      half_now = half;
    end
    else begin
      cur      = cand;
      half_now = (cand == SRC_APP) ? a_head.user.half : int_user.half;
    end
  end

  // Bus Master Enable 0 forbids Memory Requests (7.5.1.1). A user's request
  // at the head is dropped word by word, posted or not. A held one would hold
  // the TLPs behind it, and with them every Completion (D2a). A dropped read
  // is flagged (rd_sent with rd_drop): its requester fails it at once. A
  // dropped MemWr is flagged too (wr_drop), with its source: the user can
  // count it, and cpl_gen drops that source's next MSI.
  logic drop_go;  // its first word is at the head: dropping from the next clock
  logic drop_take;
  assign drop_go   = ~dropping
                   & a_valid
                   & a_head.user.first
                   & a_head.user.req
                   & ~bus_master_enable
                   & ~(sending & (sel == SRC_APP))
                   & ~(start & (cand == SRC_APP));
  // A flop takes the words from the next clock on: the head (RAM, no reset)
  // must not decide its own pop.
  assign drop_take = dropping & a_valid;

  assign start = ~sending & m_axis_tlp.tready & v_q & ok_q;
  assign src_valid = (cur == SRC_APP) ? a_valid : s_axis_int.tvalid;
  assign src_last = (cur == SRC_APP) ? a_head.last : s_axis_int.tlast;
  assign src_take = (sending | start) & src_valid;
  assign int_ready = src_take & (cur == SRC_INT);

  // ---- A blocked read steps aside: the park (2.4.1) --------------------------------------------
  // A Posted Request must be able to pass a Non-Posted one, and a Completion
  // may (Table 2-40, A3 and D3). So a user's MRd at the head without an NP
  // header credit moves into the park, its two words. The TLPs behind it go
  // on. The read goes from the park once a credit comes, and nothing passes
  // it then. One read at a time: a second blocked one waits at the head.
  // The DMA queues a read only with a credit for it (fc_nph, below), so the
  // park serves the SOC's reads.
  // Without Bus Master Enable the park shows its read, to be dropped (above).
  logic pk_v;  // the park holds a read
  logic pk_go;  // the head's read moves in ...
  logic pk_ld0;  // ... its first word next ...
  logic pk_ld1;  // ... then its second
  logic pk_pos;  // the park's next word to go: 0 the first
  logic pk_half;  // a 3-DW header
  logic [63:0] pk_w0, pk_w1;
  logic      app_free;  // the user's source is between TLPs
  hdr_dw01_t app_dw01;  // the head's first word: header DW0, DW1

  // Not drop_go here: pk_go needs Bus Master Enable, a drop its absence
  assign app_free = ~(sending & (sel == SRC_APP)) & ~(start & (cand == SRC_APP)) & ~dropping;
  assign app_dw01 = hdr_dw01_t'(app_head.data);
  // A TLP without data is a read of 2 words. As for a drop, flops take the
  // words from the next clock: the head (RAM, no reset) must not decide its
  // own pop.
  assign pk_go    = ~pk_sel
                  & ~pk_v
                  & ~pk_ld0
                  & ~pk_ld1
                  & app_valid
                  & app_head.user.first
                  & app_head.user.req
                  & (app_head.user.fc_class == FC_NP)
                  & ~tlp_has_data(app_dw01.dw0)
                  & bus_master_enable
                  & ~hdr_ok[FC_NP]
                  & app_free
                  & ~race_take;
  assign a_valid = pk_sel ? pk_v : (app_valid & ~pk_ld0 & ~pk_ld1);
  assign a_take = (src_take & (cur == SRC_APP)) | drop_take | race_take;

  always_comb begin
    if (pk_sel) begin
      a_head               = '0;
      a_head.user.fc_class = FC_NP;
      a_head.user.req      = 1'b1;
      a_head.user.half     = pk_half;
      a_head.user.first    = ~pk_pos;
      a_head.last          = pk_pos;
      a_head.data          = pk_pos ? pk_w1 : pk_w0;
    end
    else begin
      a_head = app_head;
    end
  end

  // The arbiter sees the park while its read may go, or must be dropped.
  // It switches only between the user's TLPs.
  always_comb begin
    if (app_free && !drop_go && !pk_go && !pk_ld0 && !pk_ld1) begin
      pk_sel_d = pk_v & (hdr_ok[FC_NP] | ~bus_master_enable);
    end
    else begin
      pk_sel_d = pk_sel & ~(a_take & pk_pos);
    end
  end

  always_ff @(posedge clk or negedge dl_up) begin
    if (!dl_up) begin
      pk_v    <= 1'b0;
      pk_ld0  <= 1'b0;
      pk_ld1  <= 1'b0;
      pk_pos  <= 1'b0;
      pk_sel  <= 1'b0;
      pk_half <= 1'b0;
      pk_w0   <= '0;
      pk_w1   <= '0;
    end
    else begin
      pk_sel <= pk_sel_d;
      pk_ld0 <= pk_go | (pk_ld0 & ~app_valid);
      pk_ld1 <= (pk_ld0 & app_valid) | (pk_ld1 & ~app_valid);
      if (pk_ld0) begin
        pk_w0   <= app_head.data;
        pk_half <= app_head.user.half;
      end
      if (pk_ld1) begin
        pk_w1 <= app_head.data;
      end
      if (pk_ld1 && app_valid) begin
        pk_v <= 1'b1;
      end
      else if (pk_sel && a_take) begin
        pk_pos <= ~pk_pos;
        pk_v   <= ~pk_pos;
      end
    end
  end

  // SIM_RACE: pci_eerie's TX arbiter bug, planted. It took the user's beat on
  // the source's ready alone: when its own CfgRd Completion got the slot, a
  // user's CplD starting in the same clock lost its first beat, and the
  // arbiter waited forever. Here the user's first word pops as cpl_gen's TLP
  // passes the gate, so no user TLP goes again.
  assign race_take    = SIM_RACE & start & (cand == SRC_INT) & app_go;
  // the queue gives its words to the arbiter's view, or to the park
  assign app_tx_ready = (a_take & ~pk_sel) | ((pk_ld0 | pk_ld1) & app_valid);

  always_ff @(posedge clk or negedge dl_up) begin
    if (!dl_up) begin
      dropping <= 1'b0;
    end
    else if (drop_take && a_head.last) begin
      dropping <= 1'b0;
    end
    else if (drop_go) begin
      dropping <= 1'b1;
    end
  end

  always_ff @(posedge clk or negedge dl_up) begin
    if (!dl_up) begin
      sending <= 1'b0;
      sel     <= SRC_INT;
      half    <= 1'b0;
    end
    else if (start) begin
      sending <= ~src_last;
      sel     <= cand;
      half    <= half_now;
    end
    else if (src_take && src_last) begin
      sending <= 1'b0;
    end
  end

  // The beat to the DLL, from flops. No first flag: the DLL takes the beat
  // after tlast as the next TLP's first. tkeep from half (dll_pkg); the data
  // in the DLL's byte order (wire_byte_swap)
  logic        tx_valid;
  logic        tx_last;
  logic        tx_half;  // the last beat holds one DW
  logic [63:0] tx_data;

  always_ff @(posedge clk or negedge dl_up) begin
    if (!dl_up) begin
      tx_valid <= 1'b0;
      tx_last  <= 1'b0;
      tx_half  <= 1'b0;
      tx_data  <= '0;
    end
    else if (src_take) begin
      tx_valid <= 1'b1;
      tx_last  <= src_last;
      tx_half  <= src_last & half_now;
      tx_data  <= (cur == SRC_APP) ? a_head.data : s_axis_int.tdata;
    end
    else begin
      tx_valid <= 1'b0;
      tx_last  <= 1'b0;
      tx_half  <= 1'b0;
      tx_data  <= '0;
    end
  end

  assign m_axis_tlp.tvalid = tx_valid;
  assign m_axis_tlp.tlast  = tx_last;
  assign m_axis_tlp.tkeep  = half_to_keep(tx_half);
  assign m_axis_tlp.tdata  = wire_byte_swap(tx_data);
  assign m_axis_tlp.tuser  = '0;

  // ---- The posted TLPs ahead of a Completion (D2a, above) -------------------------------------
  // p_queued: the user's posted TLPs in the TX queue, not yet through the gate.
  // One counts in at its first word written, out as it starts or is dropped.
  // np_ahead: that count as the latest non-posted request came (np_in),
  // counted down as they go. When the TL takes a request for its own
  // Completion, the count moves to cpl_ahead. The TX queue keeps order, so
  // those go first. The latest request's count is never below an older
  // one's, so D2a holds for every request waiting.
  // Taken at the request, not at the Completion: a burst of 8 config reads
  // then waits for one queue of writes, 4 KB, not one each.
  p_cnt_t p_queued, np_ahead;
  logic p_gone;  // a posted TLP of the user leaves the count

  assign p_gone = ((start & (cand       == SRC_APP)) | drop_go | race_take)
                & (a_head.user.fc_class == FC_P);

  always_ff @(posedge clk or negedge dl_up) begin
    if (!dl_up) begin
      p_queued  <= '0;
      np_ahead  <= '0;
      cpl_ahead <= '0;
    end
    else begin
      p_queued <= p_queued + p_cnt_t'(app_p_in) - p_cnt_t'(p_gone);
      if (np_in) begin
        np_ahead <= p_queued - p_cnt_t'(p_gone);
      end
      else if (p_gone && (np_ahead != '0)) begin
        np_ahead <= np_ahead - 1'b1;
      end
      // np_ahead is a request's at least: it came at least a clock before
      if (np_take && np_cpl) begin
        cpl_ahead <= np_ahead - p_cnt_t'(p_gone & (np_ahead != '0));
      end
      else if (p_gone && (cpl_ahead != '0)) begin
        cpl_ahead <= cpl_ahead - 1'b1;
      end
    end
  end

  // ---- NP header credits for the user (UG477 fc_nph, fc_sel 100b) ---------------------------
  // Transmit Credits Available Space: the host's NP header credits left, less
  // the user's requests queued here, the parked one too. Each request counts
  // from its first word written (app_np_in) until it passes the gate or is
  // dropped. So a request written with fc_nph above 0 never waits for a
  // credit. Below 0 it reads down to 80h, and infinite credits read 7Fh
  // (UG477 Table 5-14). From flops, 2 clocks after app_np_in.
  p_cnt_t             np_queued;
  logic               np_gone;  // a user's request leaves the count
  fc_hdr_t            np_left;  // CREDIT_LIMIT - CREDITS_CONSUMED, mod 2^8
  logic signed [10:0] np_space;

  assign np_gone  = ((start & (cand == SRC_APP)) | drop_go | race_take)
                  & a_head.user.req
                  & (a_head.user.fc_class == FC_NP);
  assign np_left = fc[FC_NP].limit.hdr - fc[FC_NP].consumed.hdr;
  assign np_space = 11'(np_left) - 11'(np_queued);

  always_ff @(posedge clk or negedge dl_up) begin
    if (!dl_up) begin
      np_queued <= '0;
      fc_nph    <= '0;
    end
    else begin
      np_queued <= np_queued + p_cnt_t'(app_np_in) - p_cnt_t'(np_gone);
      if (fc[FC_NP].inf_hdr || (np_space > 11'sd127)) begin
        fc_nph <= 8'h7F;
      end
      else if (np_space < -11'sd128) begin
        fc_nph <= 8'h80;
      end
      else begin
        fc_nph <= 8'(np_space);
      end
    end
  end

  // A user's non-posted request goes out: its Completion Timeout starts now
  // (2.8, "when the Request is transmitted"), not while it waits here for
  // credits. A read dropped without Bus Master Enable is flagged too: rd_drop.
  // It never reached the link, so it gets no Completion and is not pending
  // (7.8.5): its requester fails it at once. The first word holds DW1 with the
  // Tag (2.2.6.2). wr_drop: the same for a posted request, a MemWr, by
  // source (the queue's dma bit).
  hdr_dw01_t a_dw01;
  assign a_dw01 = hdr_dw01_t'(a_head.data);

  always_ff @(posedge clk or negedge dl_up) begin
    if (!dl_up) begin
      rd_sent <= 1'b0;
      rd_drop <= 1'b0;
      rd_tag  <= '0;
      wr_drop <= '0;
    end
    else begin
      rd_sent <= ((src_take & (cur == SRC_APP) & a_head.user.first & a_head.user.req) | drop_go)
              & (a_head.user.fc_class  == FC_NP);
      rd_drop <= drop_go & (a_head.user.fc_class == FC_NP);
      rd_tag <= a_dw01.dw1.req.tag;
      wr_drop.dma <= drop_go & (a_head.user.fc_class == FC_P) & a_head.user.dma;
      wr_drop.soc <= drop_go & (a_head.user.fc_class == FC_P) & ~a_head.user.dma;
    end
  end

endmodule : tlp_tx

// -----------------------------------------------------------------------------
// Project:     openCologne-PCIE
// Description: NLnet-sponsored open-source implementation
// Version:     1.0
// Date:        Dec 5, 2026
// -----------------------------------------------------------------------------
