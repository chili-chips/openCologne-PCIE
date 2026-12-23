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
//   - pcie_core: the soft PCIE stack. It meets the PHY at pipe_mac, and the
//     SOC at two AXI-Stream TLP streams and the cfg sideband: the user
//     interface of the AMD PCIE_2_1 hard block in EP mode (UG477).
//   - soc_top: eduBOS5 and its CSRs; the firmware answers the host's
//     requests. Without the CPU (top_pkg PLUS_EDUBOS5 0) it is idle.
//     pcie_core's hw_pio and msi_doorbell then answer in hardware.
//   - the user's logic on each hw_pio's soc_if: attach yours below, in
//     place of the tie-off.
//   - clk_rst_gen: clocks and resets.
//
//   All but clk_rst_gen's rst_pipe_n runs on PCLK, which comes from the PHY
//   with pipe_mac.
//==========================================================================

module pcie_top
  import top_pkg::*;
  import tl_pkg::*;
  import axis_pkg::*;
  import trn_pkg::*;
  import dma_pkg::*;
(
    input  logic clk_brd,     // board oscillator
    input  logic perst_n,     // PERST# from the connector, active low

    pipe_if.mac  pipe_mac,    // to phy_top
    input  logic phy_rdy,     // from phy_top: SerDes TX out of reset

    output logic clk_aon,     // to phy_top: the board clock, buffered, for the SerDes register file
    output logic rst_pipe_n,  // to phy_top: PIPE Reset#, the SerDes reset

    output logic dll_up,      // data link up
    output logic fw_pass      // the firmware has reported PASS
);

  logic mac_rst_n;
  logic core_rst_n;
  logic soc_pass;  // the firmware's PASS
  logic hw_pass;  // ... or msi_doorbell's, without the CPU (PLUS_EDUBOS5 0)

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

  // PCLK, taken before pipe_mac goes on to u_core. After that, Icarus 14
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

  // The user's logic behind each hw_pio, on soc_if (top_pkg BARn_SOC_IF 1).
  // A slave: it answers each request (vld) with rdy, and rdat on a read (we 0).
  // Address: the word offset in the BAR window, past the hw_pio's RAM.
  // Data: in the host's byte order.
  // Here a tie-off: every request ends at once, reads give 0, writes are lost.
  // The 3-BAR test puts a memory model in its place (SOC_USER_MODEL)
  soc_if bar0_soc (
      .arst_n (core_rst_n),
      .clk    (pclk)
  );
  soc_if bar1_soc (
      .arst_n (core_rst_n),
      .clk    (pclk)
  );
  soc_if bar2_soc (
      .arst_n (core_rst_n),
      .clk    (pclk)
  );

`ifdef SOC_USER_MODEL
  soc_user_model u_bar0_user (.bus (bar0_soc));
  soc_user_model u_bar1_user (.bus (bar1_soc));
  soc_user_model u_bar2_user (.bus (bar2_soc));
`else
  assign bar0_soc.rdy  = 1'b1;
  assign bar0_soc.rdat = '0;
  assign bar1_soc.rdy  = 1'b1;
  assign bar1_soc.rdat = '0;
  assign bar2_soc.rdy  = 1'b1;
  assign bar2_soc.rdat = '0;

  logic unused_user;  // the requests, not used by the tie-off
  assign unused_user = ^{bar0_soc.vld, bar0_soc.addr, bar0_soc.we, bar0_soc.wdat,
                         bar1_soc.vld, bar1_soc.addr, bar1_soc.we, bar1_soc.wdat,
                         bar2_soc.vld, bar2_soc.addr, bar2_soc.we, bar2_soc.wdat};
`endif

  // The DMA's user streams (dma_top dma_src, dma_snk). Here a tie-off: with
  // loopback 0 the Reader's data is dropped and the Writer gets none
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

  clk_rst_gen u_clk_rst_gen (
      .clk_brd    (clk_brd),
      .perst_n    (perst_n),
      .pclk       (pclk),
      .phy_rdy    (phy_rdy),
      .clk_aon    (clk_aon),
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
      .bar0_soc   (bar0_soc),
      .bar1_soc   (bar1_soc),
      .bar2_soc   (bar2_soc),
      .hw_pass    (hw_pass),
      .dma_src    (dma_src),
      .dma_snk    (dma_snk)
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
