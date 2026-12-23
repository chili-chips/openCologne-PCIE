// SPDX-FileCopyrightText: 2026 Chili.CHIPS
//
// SPDX-License-Identifier: BSD-3-Clause

//==========================================================================
// openCologne-PCIE * NLnet-sponsored open-source implementation
//--------------------------------------------------------------------------
// Description:
//   pcie_litex_top: the EP with flat ports, for LiteX (7.litex). Migen's
//   Instance connects only plain ports, so the SV interfaces of pcie_core end
//   here:
//
//     clk_brd, perst_n --> clk_rst_gen --> phy_top (CC_SERDES) <-pipe-> pcie_core
//     dma_src / dma_snk  <--> LiteX: the DMA's data (PLUS_DMA)
//
//   The settings come from top_pkg (7.litex/top_pkg_gen.py writes it per
//   build).
//
//   DMA (PLUS_DMA): with the driver's loopback 0, the Reader's data comes out
//   on dma_src and the Writer takes dma_snk (pcie_core's axis_if ports,
//   flattened here to dma_src_* / dma_snk_*).
//   64-bit words in host byte order, a word on each clock with vld and rdy.
//   A stalled dma_src holds the Reader: nothing is lost. Without PLUS_DMA,
//   dma_src_vld and dma_snk_rdy are 0.
//
//   Clocks: the user side is in the pcie_clk domain (PCLK, 31.25 MHz at
//   Gen1). pcie_clk runs only once the SerDes PLL is up: hold the LiteX side
//   in reset with pcie_rst_n.
//
//==========================================================================

module pcie_litex_top
  import top_pkg::*;
  import tl_pkg::*;
  import axis_pkg::*;
  import trn_pkg::*;
  import dma_pkg::*;
(
    input  logic        clk_brd,           // board oscillator
    input  logic        perst_n,           // PERST# from the connector, active low
    output logic        clkreq_n,          // CLKREQ# to the connector. Low means REFCLK requested

    output logic        pcie_clk,          // PCLK
    output logic        pcie_rst_n,        // core_rst_n
    output logic        dll_up,            // DL_Active
    output logic        fw_pass,           // PASS: firmware's, or msi_doorbell's without the CPU

    // DMA (PLUS_DMA, loopback 0), pcie_clk
    output logic        dma_src_vld,       // the Reader's data, to LiteX
    input  logic        dma_src_rdy,
    output logic [63:0] dma_src_dat,
    input  logic        dma_snk_vld,       // the Writer's data, from LiteX
    output logic        dma_snk_rdy,
    input  logic [63:0] dma_snk_dat
);

  assign clkreq_n = 1'b0;

  // ---- PHY, clocks and resets --------------------------------------------

  logic phy_rdy;
  logic rst_pipe_n;
  logic mac_rst_n;
  logic clk_aon;  // the board clock, buffered: the SerDes register file's
  // the SerDes pins are dedicated: phy_top's CC_SERDES reaches them itself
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

  clk_rst_gen u_clk_rst_gen (
      .clk_brd    (clk_brd),
      .perst_n    (perst_n),
      .pclk       (pipe_mac.pclk),
      .phy_rdy    (phy_rdy),
      .clk_aon    (clk_aon),
      .rst_pipe_n (rst_pipe_n),
      .mac_rst_n  (mac_rst_n)
  );

  assign pcie_clk = pipe_mac.pclk;

  // ---- The stack -----------------------------------------------------------

  axis_if #(
      .DATA_W (TRN_DATA_W),
      .USER_W ($bits(tx_tuser_t))
  ) s_axis_tx ();
  axis_if #(
      .DATA_W (TRN_DATA_W),
      .USER_W ($bits(rx_tuser_t))
  ) m_axis_rx ();

  cfg_if cfg ();

  // the user's logic behind each hw_pio (BARn_SOC_IF 1): not here yet, a
  // tie-off as in pcie_top
  soc_if bar0_soc (
      .arst_n (pcie_rst_n),
      .clk    (pipe_mac.pclk)
  );
  soc_if bar1_soc (
      .arst_n (pcie_rst_n),
      .clk    (pipe_mac.pclk)
  );
  soc_if bar2_soc (
      .arst_n (pcie_rst_n),
      .clk    (pipe_mac.pclk)
  );

  assign bar0_soc.rdy  = 1'b1;
  assign bar0_soc.rdat = '0;
  assign bar1_soc.rdy  = 1'b1;
  assign bar1_soc.rdat = '0;
  assign bar2_soc.rdy  = 1'b1;
  assign bar2_soc.rdat = '0;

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

  logic unused_dma;  // a word a beat: no tkeep, tuser or tlast
  assign unused_dma = ^{dma_src.tkeep, dma_src.tuser, dma_src.tlast};

  logic hw_pass;

  pcie_core u_core (
      .rst_pipe_n  (rst_pipe_n),
      .mac_rst_n   (mac_rst_n),
      .core_rst_n  (pcie_rst_n),
      .pipe        (pipe_mac),
      .dll_up      (dll_up),
      .s_axis_tx   (s_axis_tx),
      .m_axis_rx   (m_axis_rx),
      .cfg         (cfg),
      .bar0_soc    (bar0_soc),
      .bar1_soc    (bar1_soc),
      .bar2_soc    (bar2_soc),
      .hw_pass     (hw_pass),
      .dma_src     (dma_src),
      .dma_snk     (dma_snk)
  );

  // the SOC: eduBOS5 and its firmware with PLUS_EDUBOS5 1, else off
  logic soc_pass;  // the firmware's PASS

  soc_top #(
      .ON (PLUS_EDUBOS5)
  ) u_soc (
      .clk       (pipe_mac.pclk),
      .resetn    (pcie_rst_n),
      .s_axis_tx (s_axis_tx),
      .m_axis_rx (m_axis_rx),
      .cfg       (cfg),
      .fw_pass   (soc_pass)
  );

  assign fw_pass = PLUS_EDUBOS5 ? soc_pass : hw_pass;

  logic unused;  // the hw_pio requests: not used by the tie-off
  assign unused = ^{bar0_soc.vld, bar0_soc.addr, bar0_soc.we, bar0_soc.wdat,
                    bar1_soc.vld, bar1_soc.addr, bar1_soc.we, bar1_soc.wdat,
                    bar2_soc.vld, bar2_soc.addr, bar2_soc.we, bar2_soc.wdat};

endmodule : pcie_litex_top

// -----------------------------------------------------------------------------
// Project:     openCologne-PCIE
// Description: NLnet-sponsored open-source implementation
// Version:     1.0
// Date:        Dec 19, 2026
// -----------------------------------------------------------------------------
