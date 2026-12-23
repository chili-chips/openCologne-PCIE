// SPDX-FileCopyrightText: 2026 Chili.CHIPS
//
// SPDX-License-Identifier: BSD-3-Clause

//==========================================================================
// openCologne-PCIE * NLnet-sponsored open-source implementation
//--------------------------------------------------------------------------
// Description:
//   trn_top: the TL's TLP streams to and from the SOC's AXI-Stream: a
//   register each way, and the SOC's TX throttle.
//==========================================================================

module trn_top
  import trn_pkg::*;
(
    axis_if.slave      s_axis_tx,
    axis_if.master     m_axis_rx,

    axis_if.master     tx_tl,      // TLPs to the TL
    axis_if.slave      rx_tl,      // TLPs from the TL
    input  trn_words_t tx_free,    // the TL's free TX beats

    input  logic       clk,
    input  logic       core_rst_n
);

  trn_rx u_trn_rx (
      .m_axis_rx  (m_axis_rx),
      .rx_tl      (rx_tl),
      .clk        (clk),
      .core_rst_n (core_rst_n)
  );


  // Placed before u_trn_tx. Once s_axis_tx and tx_tl go on to an instance,
  // Icarus 14 reads no member of them here.
  trn_tx_throttle u_trn_tx_throttle (
      .s_axis_tx_tvalid (s_axis_tx.tvalid),
      .s_axis_tx_tlast  (s_axis_tx.tlast),
      .s_axis_tx_tready (s_axis_tx.tready),
      .tl_tready        (tx_tl.tready),
      .tx_free          (tx_free),
      .clk              (clk),
      .core_rst_n       (core_rst_n)
  );

  trn_tx u_trn_tx (
      .s_axis_tx  (s_axis_tx),
      .tx_tl      (tx_tl),
      .clk        (clk),
      .core_rst_n (core_rst_n)
  );

endmodule : trn_top
// -----------------------------------------------------------------------------
// Project:     openCologne-PCIE
// Description: NLnet-sponsored open-source implementation
// Version:     1.0
// Date:        May 24, 2024
// -----------------------------------------------------------------------------
