// SPDX-FileCopyrightText: 2026 Chili.CHIPS
//
// SPDX-License-Identifier: BSD-3-Clause

//==========================================================================
// openCologne-PCIE * NLnet-sponsored open-source implementation
//--------------------------------------------------------------------------
// Description:
//   top: the EP, two blocks joined at the PIPE interface, as in the RTL
//   block diagram (0.doc/2.rtl/block-diagram.drawio):
//
//     SerDes pins <-> phy_top <-- pipe_mac --> pcie_top
//
//   In simulation pcieVHost can replace either block (5.sim). The RC model
//   takes the place of phy_top, or the EP model that of pcie_top.
//
//   SerDes pins: on the chip, the serial pins and the 100 MHz reference
//   clock are dedicated pins that CC_SERDES connects by itself. A GateMate
//   netlist cannot reach them, so they are not ports of this module (on a
//   Xilinx part they would be). They stay nets here (below).
//==========================================================================

module top (
    input  logic clk_brd,   // board oscillator
    input  logic perst_n,   // PERST# from the connector, active low

    output logic clkreq_n,  // CLKREQ# to the connector: low, the REFCLK requested
    output logic link_up,   // for an LED: the data link is up
    output logic fw_pass    // for an LED: the firmware has reported PASS
);

  // An M.2 card asserts CLKREQ# to have the host drive REFCLK. We have no
  // power states that release it (L1 PM substates), so it is always low
  assign clkreq_n = 1'b0;

  logic phy_rdy;
  logic clk_aon;
  logic rst_pipe_n;

  // The SerDes pins: unconnected on the chip. In simulation 5.sim/tb.sv drives
  // refclk and ser_rx* and reads ser_tx* by hierarchy, for the model in phy_top
  logic refclk, ser_rxp, ser_rxn, ser_txp, ser_txn;

  pipe_if pipe_mac ();

  phy_top u_phy_top (
      .clk_ref    (refclk),
      .clk_reg    (clk_aon),
      .rst_pipe_n (rst_pipe_n),
      .ser_rxp    (ser_rxp),
      .ser_rxn    (ser_rxn),
      .ser_txp    (ser_txp),
      .ser_txn    (ser_txn),
      .pipe       (pipe_mac),
      .phy_rdy    (phy_rdy)
  );

  pcie_top u_pcie_top (
      .clk_brd    (clk_brd),
      .perst_n    (perst_n),
      .pipe_mac   (pipe_mac),
      .phy_rdy    (phy_rdy),
      .clk_aon    (clk_aon),
      .rst_pipe_n (rst_pipe_n),
      .dll_up     (link_up),
      .fw_pass    (fw_pass)
  );

endmodule : top

// -----------------------------------------------------------------------------
// Project:     openCologne-PCIE
// Description: NLnet-sponsored open-source implementation
// Version:     1.0
// Date:        Oct 18, 2026
// -----------------------------------------------------------------------------
