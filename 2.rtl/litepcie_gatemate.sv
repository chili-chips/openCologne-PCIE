// SPDX-FileCopyrightText: 2026 Chili.CHIPS
//
// SPDX-License-Identifier: BSD-3-Clause

//==========================================================================
// openCologne-PCIE * NLnet-sponsored open-source implementation
//--------------------------------------------------------------------------
// Description:
//   litepcie_gatemate: the EP for LiteX (7.litex), as top has it, with flat
//   ports for Migen's Instance:
//
//     SerDes pins <-> phy_top <-- pipe_mac --> pcie_top
//                                               dma_src, dma_snk <--> LiteX
//
//   The settings come from top_pkg (7.litex/top_pkg_gen.py writes it per
//   build).
//
//   DMA (PLUS_DMA): with the driver's loopback 0, the Reader's data comes out
//   on dma_src and the Writer takes dma_snk (pcie_top's axis_if ports,
//   flattened here to dma_src_* / dma_snk_*). 64-bit words in host byte
//   order, a word on each clock with vld and rdy. A stalled dma_src holds the
//   Reader: nothing is lost. Without PLUS_DMA, dma_src_vld and dma_snk_rdy
//   are 0.
//
//   BAR0 (BAR0_SOC_IF 1, no CPU): the requests BAR0's hw_pio does not answer
//   from its RAM come out on bar0_* (soc_if, flattened), one DW at a time: vld
//   with addr, we and wdat, held until rdy; we 0 is a read, rdat taken with
//   rdy. addr is the DW offset in the BAR0 window, data in the host's byte
//   order. Every request must be answered. 7.litex/litepcie_gatemate.py makes
//   it a Wishbone master on LiteX's bus. Without BAR0_SOC_IF, bar0_vld is 0.
//
//   Clocks: the user side is in the pcie_clk domain (PCLK, 31.25 MHz at
//   Gen1). pcie_clk runs only once the SerDes PLL is up: hold the LiteX side
//   in reset with pcie_rst_n.
//
//   SerDes pins: dedicated pins that CC_SERDES connects by itself, so nets
//   here, not ports, as in top.
//==========================================================================

module litepcie_gatemate
  import dma_pkg::*;
  import soc_pkg::*;
(
    input  logic clk_brd,  // board oscillator
    input  logic perst_n,  // PERST# from the connector, active low
    output logic clkreq_n, // CLKREQ# to the connector: low, REFCLK requested

    output logic pcie_clk,    // PCLK
    output logic pcie_rst_n,  // the core's reset, PCLK
    output logic dll_up,      // the data link is up
    output logic fw_pass,     // PASS: the firmware's, or msi_doorbell's

    // DMA (PLUS_DMA, loopback 0), pcie_clk
    output logic                  dma_src_vld,  // the Reader's data, to LiteX
    input  logic                  dma_src_rdy,
    output logic [DMA_WORD_W-1:0] dma_src_dat,
    input  logic                  dma_snk_vld,  // the Writer's data, from LiteX
    output logic                  dma_snk_rdy,
    input  logic [DMA_WORD_W-1:0] dma_snk_dat,

    // BAR0's soc_if (BAR0_SOC_IF 1), pcie_clk: the host's requests to LiteX
    output logic      bar0_vld,   // a request, held until bar0_rdy
    input  logic      bar0_rdy,   // its answer
    output soc_addr_t bar0_addr,  // DW offset in the BAR0 window
    output soc_we_t   bar0_we,    // byte enables; none: a read
    output soc_data_t bar0_wdat,
    input  soc_data_t bar0_rdat   // a read's data, with bar0_rdy
);

  // No power states that release CLKREQ# (L1 PM substates): always low
  assign clkreq_n = 1'b0;

  logic phy_rdy;
  logic clk_aon;
  logic rst_pipe_n;

  // The SerDes pins: unconnected on the chip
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

  // the DMA's user streams: flat ports for LiteX, a word a beat
  axis_if #(.DATA_W (DMA_WORD_W)) dma_src ();
  axis_if #(.DATA_W (DMA_WORD_W)) dma_snk ();

  assign dma_src_vld    = dma_src.tvalid;
  assign dma_src_dat    = dma_src.tdata;
  assign dma_src.tready = dma_src_rdy;
  assign dma_snk.tvalid = dma_snk_vld;
  assign dma_snk.tdata  = dma_snk_dat;
  assign dma_snk.tkeep  = '1;
  assign dma_snk.tuser  = '0;
  assign dma_snk.tlast  = 1'b1;
  assign dma_snk_rdy    = dma_snk.tready;

  logic  unused_dma;  // a word a beat: no tkeep, tuser or tlast
  assign unused_dma = ^{dma_src.tkeep, dma_src.tuser, dma_src.tlast};

  // BAR0's soc_if: flat ports for LiteX
  soc_if bar0_soc (
      .arst_n (pcie_rst_n),
      .clk    (pcie_clk)
  );

  assign bar0_vld      = bar0_soc.vld;
  assign bar0_addr     = bar0_soc.addr;
  assign bar0_we       = bar0_soc.we;
  assign bar0_wdat     = bar0_soc.wdat;
  assign bar0_soc.rdy  = bar0_rdy;
  assign bar0_soc.rdat = bar0_rdat;

  pcie_top u_pcie_top (
      .clk_brd    (clk_brd),
      .perst_n    (perst_n),
      .pipe_mac   (pipe_mac),
      .phy_rdy    (phy_rdy),
      .clk_aon    (clk_aon),
      .rst_pipe_n (rst_pipe_n),
      .dll_up     (dll_up),
      .fw_pass    (fw_pass),
      .pclk       (pcie_clk),
      .core_rst_n (pcie_rst_n),
      .bar0_soc   (bar0_soc),
      .dma_src    (dma_src),
      .dma_snk    (dma_snk)
  );

endmodule : litepcie_gatemate

// -----------------------------------------------------------------------------
// Project:     openCologne-PCIE
// Description: NLnet-sponsored open-source implementation
// Version:     1.0
// Date:        Dec 24, 2026
// -----------------------------------------------------------------------------
