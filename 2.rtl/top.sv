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
//
//   The DMA's user streams (PLUS_DMA) and BAR0's soc_if (BAR0_SOC_IF): a
//   tie-off here. litepcie_gatemate takes them to LiteX instead.
//==========================================================================

module top
  import dma_pkg::*;
(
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

  // The DMA's user streams. Here a tie-off: with loopback 0 the Reader's
  // data is dropped and the Writer gets none
  axis_if #(.DATA_W (DMA_WORD_W)) dma_src ();
  axis_if #(.DATA_W (DMA_WORD_W)) dma_snk ();

  assign dma_src.tready = 1'b1;
  assign dma_snk.tdata  = '0;
  assign dma_snk.tkeep  = '1;
  assign dma_snk.tuser  = '0;
  assign dma_snk.tlast  = 1'b1;
  assign dma_snk.tvalid = 1'b0;

  logic unused_dma_user;  // the Reader's data, not used by the tie-off
  assign unused_dma_user = ^{dma_src.tdata, dma_src.tkeep, dma_src.tuser, dma_src.tlast,
                             dma_src.tvalid, dma_snk.tready};

  // PCLK from pcie_top, for bar0_soc. keep: the SDC files time PCLK by this
  // name, so synthesis may not pick another one for the net
  (* keep *)
  logic pclk;
  logic core_rst_n;  // the core's reset, PCLK: bar0_soc's reset

  // The user's logic behind BAR0's hw_pio (BAR0_SOC_IF 1). Here a tie-off:
  // every request ends at once, reads give 0, writes are lost. The 3-BAR
  // test puts a memory model in its place (SOC_USER_MODEL)
  soc_if bar0_soc (
      .arst_n (core_rst_n),
      .clk    (pclk)
  );

`ifdef SOC_USER_MODEL
  soc_user_model u_bar0_user (.bus (bar0_soc));
`else
  assign bar0_soc.rdy  = 1'b1;
  assign bar0_soc.rdat = '0;

  logic  unused_bar0;  // the requests, not used by the tie-off
  assign unused_bar0 = ^{bar0_soc.vld, bar0_soc.addr, bar0_soc.we, bar0_soc.wdat};
`endif

  pcie_top u_pcie_top (
      .clk_brd    (clk_brd),
      .perst_n    (perst_n),
      .pipe_mac   (pipe_mac),
      .phy_rdy    (phy_rdy),
      .clk_aon    (clk_aon),
      .rst_pipe_n (rst_pipe_n),
      .dll_up     (link_up),
      .fw_pass    (fw_pass),
      .pclk       (pclk),
      .core_rst_n (core_rst_n),
      .bar0_soc   (bar0_soc),
      .dma_src    (dma_src),
      .dma_snk    (dma_snk)
  );

endmodule : top

// -----------------------------------------------------------------------------
// Project:     openCologne-PCIE
// Description: NLnet-sponsored open-source implementation
// Version:     1.0
// Date:        Oct 18, 2026
// -----------------------------------------------------------------------------
