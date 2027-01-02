// SPDX-FileCopyrightText: 2026 Chili.CHIPS
//
// SPDX-License-Identifier: BSD-3-Clause

//==========================================================================
// openCologne-PCIE * NLnet-sponsored open-source implementation
//--------------------------------------------------------------------------
// Description:
//   dll_top: the Data Link Layer, virtual channel 0. It holds the link state
//   (DLCMSM, PCIe 2.1, 3.2.1, with Flow Control Initialization, 3.3.1) and
//   dll_rx, retry_buffer and dll_tx (README, Architecture). Outputs to the
//   MAC and the TL come from registers or a RAM.
//
//   An Ack or Nak to send goes from dll_rx to dll_tx; a received one from
//   dll_rx to retry_buffer.
//
//   TLPs, TL -> DLL (s_axis_tlp): tready is the gate for a TLP's first beat
//   only, as it comes from a flop. It drops for the TLP's other beats: the
//   retry buffer has room for a whole TLP, and takes a beat every clock.
//   So the source keeps to this, not to AXI-Stream: a TLP of two beats or
//   more; inside it, every beat with tvalid is taken, whatever tready says;
//   its first beat only with tready, and not in the clock after a tlast
//   (the LCRC goes in). tlp_tx keeps to it (its output flop); retry_buffer
//   checks it in simulation (a_store).
//
//   TLPs, DLL -> TL (m_axis_tlp): each word as it comes, no buffer, so no
//   back-pressure: tready is not read, the TL ties it to 1. tuser[0] is ok,
//   the TLP good and next in sequence. It comes with tlast or one clock
//   later (END in byte 7), so it is read on its own, not with tvalid. A TLP
//   without ok is dropped.
//==========================================================================

module dll_top
  import pipe_pkg::*;
  import dll_pkg::*;
  import mac_pkg::*;
(
    input  logic   phy_clk,     // PCLK
    input  logic   phy_reset,   // async

    mac_if.dll     mac,         // to and from the MAC
    dll_if.dll     tl,          // to and from the Transaction Layer

    axis_if.slave  s_axis_tlp,  // TLPs from the TL
    axis_if.master m_axis_tlp   // TLPs to the TL
);

  // The DLL's link up: set in L0, held through Recovery, cleared when the
  // MAC drops its own (back to Detect).
  logic linkup;
  logic l0;
  logic pkt_en;  // packets may come (mac_pkg pkt_state): a TLP under way ends without it
  always_ff @(posedge phy_clk or posedge phy_reset) begin
    if (phy_reset) begin
      linkup <= 1'b0;
      l0     <= 1'b0;
      pkt_en <= 1'b0;
    end
    else begin
      linkup <= mac.link_up & (linkup | (mac.ltssm_state == L0));
      l0     <= (mac.ltssm_state == L0);
      pkt_en <= pkt_state(mac.ltssm_state);
    end
  end

  // ---- The link's state -------------------------------------------------------
  dl_state_e       dl_state;
  logic            link_active;  // TLPs are taken, in FC_INIT2 too: the host may be a step ahead
  logic            link_inactive;
  logic      [2:0] fc_got;  // the InitFCs of this state received: P, NP, Cpl
  logic            fc_set;  // a set of three is sent
  logic fc_init1, fc_init2, fc_upd;  // received
  logic [2:0] fc_bit;  // the class of the InitFC received: P, NP, Cpl
  logic       tlp_seen;

  assign link_active   = (dl_state == DL_INITFC2) | (dl_state == DL_ACTIVE);
  assign link_inactive = (dl_state == DL_INACTIVE);
  assign fc_init1      = tl.rx_dllp.valid & (tl.rx_dllp.packet_type == DLLP_INITFC1);
  assign fc_init2      = tl.rx_dllp.valid & (tl.rx_dllp.packet_type == DLLP_INITFC2);
  assign fc_upd        = tl.rx_dllp.valid & (tl.rx_dllp.packet_type == DLLP_UPDATEFC);

  always_comb begin
    unique case (tl.rx_dllp.update_type)
      FC_P:    fc_bit = 3'b001;
      FC_NP:   fc_bit = 3'b010;
      FC_CPL:  fc_bit = 3'b100;
      default: fc_bit = 3'b000;
    endcase
  end

  // A state is left when all three came and a whole set of ours is out (3.3.1).
  // FC_INIT1 takes InitFC2 too. FC_INIT2 also ends on an UpdateFC or a TLP.
  // 3.3.1 sets FI2 on any one InitFC2; ours waits for all three, at most two
  // DLLPs later, as the partner sends them as one set (our choice, U4).
  always_ff @(posedge phy_clk or posedge phy_reset) begin
    if (phy_reset) begin
      dl_state <= DL_INACTIVE;
      fc_got   <= '0;
    end
    else if (!linkup) begin
      dl_state <= DL_INACTIVE;
      fc_got   <= '0;
    end
    else begin
      if (((dl_state == DL_INITFC1) && fc_init1) || fc_init2) begin
        fc_got <= fc_got | fc_bit;
      end
      if ((dl_state == DL_INITFC2) && (fc_upd || tlp_seen)) begin
        fc_got <= '1;
      end
      unique case (dl_state)
        DL_INACTIVE: begin
          dl_state <= DL_INITFC1;
          fc_got   <= '0;
        end
        DL_INITFC1: begin
          if (fc_set && (&fc_got)) begin
            dl_state <= DL_INITFC2;
            fc_got   <= fc_init2 ? fc_bit : 3'b000;  // an InitFC2 of this clock counts
          end
        end
        DL_INITFC2: begin
          if (fc_set && (&fc_got)) begin
            dl_state <= DL_ACTIVE;
          end
        end
        default: ;
      endcase
    end
  end
  assign tl.dl_state = dl_state;

  // ---- Receive ------------------------------------------------------------------
  logic     ack_due;
  logic     nak_due;
  seq_num_t last_seq;

  dll_rx u_rx (
      .clk           (phy_clk),
      .reset         (phy_reset),
      .rx            (mac.rx),
      .rx_err        (mac.rx_err),
      .link_active   (link_active),
      .link_inactive (link_inactive),
      .pkt_en        (pkt_en),

      .m_axis_tlp (m_axis_tlp),
      .rx_dllp    (tl.rx_dllp),
      .tlp_seen   (tlp_seen),

      .ack_due  (ack_due),
      .nak_due  (nak_due),
      .last_seq (last_seq),

      .receiver_error (tl.dl_err.receiver),
      .bad_tlp        (tl.dl_err.bad_tlp),
      .bad_dllp       (tl.dl_err.bad_dllp),
      .dup_tlp        (tl.dl_ev.dup_tlp)
  );

  // ---- Transmit --------------------------------------------------------------------
  logic        tlp_avail;
  logic        tlp_sending;
  logic        tlp_last;
  logic        tlp_next;
  pipe_sym_t   tlp_sym;
  pipe_flags_t tlp_bad;

  retry_buffer u_retry (
      .clk      (phy_clk),
      .reset    (phy_reset),
      .dl_state (dl_state),
      .l0       (l0),
      .mps      (tl.mps),

      .s_axis_tlp (s_axis_tlp),

      .rx_dllp (tl.rx_dllp),

      .tlp_avail   (tlp_avail),
      .tlp_sending (tlp_sending),
      .tlp_last    (tlp_last),
      .tlp_next    (tlp_next),
      .tlp_sym     (tlp_sym),
      .tlp_bad     (tlp_bad),

      .inj      (tl.err_inj),
      .inj_made (tl.inj_made),

      .retrain (mac.retrain),

      .replay_timeout  (tl.dl_err.replay_timeout),
      .replay_rollover (tl.dl_err.replay_rollover),
      .protocol_err    (tl.dl_err.protocol),
      .nak_rcvd        (tl.dl_ev.nak_rcvd)
  );

  dll_tx u_tx (
      .clk      (phy_clk),
      .reset    (phy_reset),
      .dl_state (dl_state),
      .l0       (l0),
      .skp_due  (mac.skp_due),

      .ack_due  (ack_due),
      .nak_due  (nak_due),
      .last_seq (last_seq),

      .credits     (tl.credits),
      .credits_new (tl.credits_new),

      .tlp_avail   (tlp_avail),
      .tlp_sending (tlp_sending),
      .tlp_last    (tlp_last),
      .tlp_next    (tlp_next),
      .tlp_sym     (tlp_sym),
      .tlp_bad     (tlp_bad),

      .tx       (mac.tx),
      .tx_bad   (mac.tx_bad),
      .tx_free  (mac.tx_free),
      .fc_set   (fc_set),
      .nak_sent (tl.dl_ev.nak_sent)
  );

  assign mac.ext_synch = tl.ext_synch;  // Link Control, passed on to the LTSSM

endmodule : dll_top

// -----------------------------------------------------------------------------
// Project:     openCologne-PCIE
// Description: NLnet-sponsored open-source implementation
// Version:     2.0
// Date:        Dec 4, 2026
// -----------------------------------------------------------------------------
