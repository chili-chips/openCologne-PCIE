// SPDX-FileCopyrightText: 2026 Chili.CHIPS
//
// SPDX-License-Identifier: BSD-3-Clause

//==========================================================================
// openCologne-PCIE * NLnet-sponsored open-source implementation
//--------------------------------------------------------------------------
// Description:
//   pcie_top: everything above the PIPE interface, as in the RTL block
//   diagram (0.doc/2.rtl/block-diagram.drawio):
//
//   - pcie_core: the soft PCIE stack, MAC (LTSSM) -> DLL -> TL ->
//     trn_bridge. It meets the PHY at pipe_mac and the SOC at two AXI-Stream
//     TLP streams and the cfg sideband, the same user interface as the AMD
//     PCIE_2_1 hard block in EP mode (UG477).
//   - soc_top: eduBOS5 and its CSRs, the firmware that answers the
//     host's requests. Without the CPU (top_pkg PLUS_EDUBOS5 0) it is idle, and
//     pcie_core's fw_bar0 answers them in hardware.
//   - clk_rst_gen: clocks and resets.
//
//   Everything here runs on PCLK, which comes from the PHY with pipe_mac.
//==========================================================================

module pcie_top
  import top_pkg::*;
  import tl_pkg::*;
  import axis_pkg::*;
  import trn_pkg::*;
(
    input  logic clk_brd,     // board oscillator
    input  logic perst_n,     // PERST# from the connector, active low

    pipe_if.mac  pipe_mac,    // to phy_top
    input  logic phy_rdy,     // from phy_top: SerDes TX out of reset

    output logic rst_pipe_n,  // to phy_top: PIPE Reset#, the SerDes reset

    output logic dll_up,      // data link up
    output logic fw_pass      // the firmware has reported PASS
);

  logic mac_rst_n;
  logic core_rst_n;
  logic soc_pass;  // the firmware's PASS
  logic hw_pass;  // ... or fw_bar0's, without the CPU (PLUS_EDUBOS5 0)

  // the pin straight from its flop (the I/O cell, run-lint.sh iob)
  if (PLUS_EDUBOS5) begin : g_soc_pass
    logic  unused;
    assign fw_pass = soc_pass;
    assign unused  = hw_pass;
  end
  else begin : g_hw_pass
    logic  unused;
    assign fw_pass = hw_pass;
    assign unused  = soc_pass;
  end

  // PCLK, taken before pipe_mac goes on to u_core: after that, Icarus 14
  // reads no member of it here
  logic  pclk;
  assign pclk = pipe_mac.pclk;

  // TLP streams between the SOC and the PCIE stack
  axis_if #(
      .DATA_W (TRN_DATA_W),
      .USER_W ($bits(tx_tuser_t))
  ) s_axis_tx ();
  axis_if #(
      .DATA_W (TRN_DATA_W),
      .USER_W ($bits(rx_tuser_t))
  ) m_axis_rx ();

  cfg_if cfg ();

  clk_rst_gen u_clk_rst_gen (
      .clk_brd    (clk_brd),
      .perst_n    (perst_n),
      .pclk       (pclk),
      .phy_rdy    (phy_rdy),
      .rst_pipe_n (rst_pipe_n),
      .mac_rst_n  (mac_rst_n)
  );

  pcie_core u_core (
      .rst_pipe_n (rst_pipe_n),
      .mac_rst_n  (mac_rst_n),
      .core_rst_n (core_rst_n),
      .pipe       (pipe_mac),
      .dll_up     (dll_up),
      .s_axis_tx  (s_axis_tx),
      .m_axis_rx  (m_axis_rx),
      .cfg        (cfg),
      .hw_pass    (hw_pass)
  );

  soc_top #(
      .ON (PLUS_EDUBOS5)
  ) u_soc (
      .clk       (pclk),
      .resetn    (core_rst_n),
      .s_axis_tx (s_axis_tx),
      .m_axis_rx (m_axis_rx),
      .cfg       (cfg),
      .fw_pass   (soc_pass)
  );

endmodule : pcie_top

// -----------------------------------------------------------------------------
// Project:     openCologne-PCIE
// Description: NLnet-sponsored open-source implementation
// Version:     1.0
// Date:        Oct 18, 2026
// -----------------------------------------------------------------------------
