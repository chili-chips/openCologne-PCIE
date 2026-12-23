// SPDX-FileCopyrightText: 2026 Chili.CHIPS
//
// SPDX-License-Identifier: BSD-3-Clause

//==========================================================================
// openCologne-PCIE * NLnet-sponsored open-source implementation
//--------------------------------------------------------------------------
// Description:
//   trn_compat: the TRN interface of PCIE_2_1 in EP mode (UG477, 64-bit,
//   active high) on the TL's two axis_if streams (trn_pkg), for user logic
//   written for TRN. Our RTL does not use it (trn_bridge takes the streams);
//   the TL bench does. TRN holds header DW0 in [63:32], the streams in [31:0].
//
//   Rebuilt here: trn_rsof (an in-packet register, as UG477 Appendix G),
//   trn_rrem and trn_rbar_hit (0 for a Completion) from the header,
//   trn_tbuf_av from tx_free, trn_lnk_up, and from cfg: the IDs,
//   cfg_command, cfg_dcommand (what LitePCIe's DMA reads) and the MSI ports.
//
//   Not supported:
//   - Requester checks: no tags, Completion Timeout or Unexpected Completion;
//     Completions come back unchecked.
//   - TX: trn_tsrc_dsc, trn_terrfwd, trn_tstr, trn_tecrc_gen. trn_trem and
//     trn_tsof are not read: the TL takes the length from the header, and a
//     TLP starts at the first beat after trn_teof.
//   - RX: trn_rerrfwd 0 (a poisoned Completion is unflagged), trn_recrc_err 0,
//     trn_rsrc_dsc 0 (DL_Down resets the user side with the TL's RX side).
//   - Not ports: trn_terr_drop, trn_tcfg_*, trn_rnp_*, trn_rfcp_ret, trn_fc_*,
//     trn_tdllp_*, and UG477's other cfg_* ports.
//   - Memory space only; MSI with one vector, no INTx, no Multiple Message.
//==========================================================================

module trn_compat
  import trn_pkg::*;
  import tl_pkg::*;
(
    axis_if.master            tl_tx,                    // to the TL (s_axis_tx)
    axis_if.slave             tl_rx,                    // from the TL (m_axis_rx)
    input  trn_words_t        tx_free,                  // the TL's free TX beats
    cfg_if.soc                cfg,                      // the TL's cfg sideband

    input  trn_dat_t          trn_td,
    input  logic              trn_tsof,                 // not read
    input  logic              trn_teof,
    input  logic              trn_tsrc_rdy,
    output logic              trn_tdst_rdy,
    output trn_tlps_t         trn_tbuf_av,
    input  logic              trn_trem,                 // not read
    input  logic              trn_tsrc_dsc,             // not supported
    input  logic              trn_terrfwd,              // not supported
    input  logic              trn_tstr,                 // not supported
    input  logic              trn_tecrc_gen,            // not supported

    output trn_dat_t          trn_rd,
    output logic              trn_rrem,                 // 0: the last beat holds one DW
    output logic              trn_rsof,
    output logic              trn_reof,
    output logic              trn_rsrc_rdy,
    input  logic              trn_rdst_rdy,
    output logic              trn_rsrc_dsc,             // 0
    output logic              trn_rerrfwd,              // 0
    output logic              trn_recrc_err,            // 0
    output bar_hit_t          trn_rbar_hit,

    output logic              trn_lnk_up,
    input  logic              dll_up,                   // pcie_core: the data link is up

    output logic       [ 7:0] cfg_bus_number,
    output logic       [ 4:0] cfg_device_number,
    output logic       [ 2:0] cfg_function_number,
    output logic       [15:0] cfg_command,              // Command register
    output logic       [15:0] cfg_dcommand,             // Device Control
    input  logic              cfg_interrupt,            // MSI request, held until rdy
    output logic              cfg_interrupt_rdy,        // the MSI is on its way
    output logic              cfg_interrupt_msienable,  // MSI Enable

    input  logic              clk,
    input  logic              rst_n                     // core_rst_n: follows dll_up
);

  logic          rx_mid;  // a TLP on TRN RX: first beat taken, eof not yet

  dw0_t          rx_hdr0;  // its header DW0

  dw0_t          rx_beat_dw0;  // DW0 of the beat on tl_rx

  dw0_t          rx_dw0;  // header DW0 of the TLP on trn_rd

  tlp_kind_e     rx_kind;

  core_rx_user_t rx_tuser;

  // TX: the DWs swapped, all bytes on (the TL reads no tkeep). trn_tbuf_av
  // counts the largest TLPs that fit.
  assign tl_tx.tdata             = trn_dw_swap(trn_td);
  assign tl_tx.tkeep             = '1;
  assign tl_tx.tuser             = '0;
  assign tl_tx.tlast             = trn_teof;
  assign tl_tx.tvalid            = trn_tsrc_rdy;
  assign trn_tdst_rdy            = tl_tx.tready;
  assign trn_tbuf_av             = trn_tlps_fit(tx_free);

  // cfg sideband
  assign cfg_bus_number          = cfg.id.bus;
  assign cfg_device_number       = cfg.id.device;
  assign cfg_function_number     = cfg.id.func;
  assign cfg_command             = cfg.command;
  assign cfg_dcommand            = cfg.dcommand;
  assign cfg.int_req             = cfg_interrupt;
  assign cfg_interrupt_rdy       = cfg.int_rdy;
  assign cfg_interrupt_msienable = cfg.msi_en;

  // RX: trn_rsof, trn_rrem and trn_rbar_hit from the header
  always_ff @(posedge clk or negedge rst_n) begin
    if (!rst_n) begin
      rx_mid  <= 1'b0;
      rx_hdr0 <= '0;
    end
    else if (tl_rx.tvalid && tl_rx.tready) begin
      rx_mid <= ~tl_rx.tlast;
      if (!rx_mid) begin
        rx_hdr0 <= rx_dw0;
      end
    end
  end

  assign rx_beat_dw0 = dw0_t'(tl_rx.tdata[31:0]);
  assign rx_dw0 = rx_mid ? rx_hdr0 : rx_beat_dw0;
  assign rx_kind = tlp_kind(rx_dw0);

  assign rx_tuser = core_rx_user_t'(tl_rx.tuser);

  assign trn_rd = trn_dw_swap(tl_rx.tdata);
  assign trn_rsof = ~rx_mid;
  assign trn_reof = tl_rx.tlast;
  assign trn_rrem = ~(tl_rx.tlast & tlp_last_half(rx_dw0));
  assign trn_rsrc_rdy = tl_rx.tvalid;
  assign tl_rx.tready = trn_rdst_rdy;
  assign trn_rsrc_dsc = 1'b0;
  assign trn_rerrfwd = 1'b0;
  assign trn_recrc_err = 1'b0;
  assign trn_rbar_hit.rom = 1'b0;
  assign trn_rbar_hit.bar = ((rx_kind == K_CPL) | (rx_kind == K_CPLD))
                          ? 6'b000000
                          : rx_tuser.bar_hit.bar;

  assign trn_lnk_up = dll_up;

endmodule : trn_compat
// -----------------------------------------------------------------------------
// Project:     openCologne-PCIE
// Description: NLnet-sponsored open-source implementation
// Version:     1.0
// Date:        Nov 5, 2026
// -----------------------------------------------------------------------------
