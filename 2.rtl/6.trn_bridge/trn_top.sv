// SPDX-FileCopyrightText: 2026 Chili.CHIPS
//
// SPDX-License-Identifier: BSD-3-Clause

//==========================================================================
// openCologne-PCIE * NLnet-sponsored open-source implementation
//--------------------------------------------------------------------------
// Description:
//   trn_top: the bridge between the TL's interfaces and the SOC's AXI-Stream: trn_rx,
//   trn_tx and trn_tx_throttle.
//==========================================================================

module trn_top (
    axis_if.slave  s_axis_tx,
    axis_if.master m_axis_rx,

    trn_tx_if.src  trn_tx,     // TLPs to the TL
    trn_rx_if.dst  trn_rx,     // TLPs from the TL

    input  logic   clk,
    input  logic   core_rst_n
);

  trn_rx u_trn_rx (
      .m_axis_rx  (m_axis_rx),
      .trn_rx     (trn_rx),
      .clk        (clk),
      .core_rst_n (core_rst_n)
  );


  // before u_trn_tx: once s_axis_tx goes on to an instance, Icarus 14 reads no
  // member of it here
  trn_tx_throttle u_trn_tx_throttle (
      .s_axis_tx_tvalid (s_axis_tx.tvalid),
      .s_axis_tx_tlast  (s_axis_tx.tlast),
      .s_axis_tx_tready (s_axis_tx.tready),
      .trn_tx           (trn_tx),
      .clk              (clk),
      .core_rst_n       (core_rst_n)
  );

  trn_tx u_trn_tx (
      .s_axis_tx  (s_axis_tx),
      .trn_tx     (trn_tx),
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
