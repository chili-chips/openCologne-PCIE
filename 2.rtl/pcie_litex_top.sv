// SPDX-FileCopyrightText: 2026 Chili.CHIPS
//
// SPDX-License-Identifier: BSD-3-Clause

//==========================================================================
// openCologne-PCIE * NLnet-sponsored open-source implementation
//--------------------------------------------------------------------------
// Description:
//   pcie_litex_top: the EP without the SOC, with flat ports, for LiteX
//   (7.litex, GateMatePCIEPHY). Migen's Instance connects only plain ports,
//   so the SV interfaces of pcie_core end here:
//
//     clk_brd, perst_n --> clk_rst_gen --> phy_top (CC_SERDES) <-pipe-> pcie_core
//     s_axis_tx / m_axis_rx / cfg_* <--> LitePCIe
//
//   Build with PCIE_LITEX defined: top_pkg then routes BAR0 and the
//   Completions to trn_bridge (PLUS_EDUBOS5 1, no soc_top), so every TLP but
//   BAR2's reaches LitePCIe.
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
(
    input  logic        clk_brd,    // board oscillator
    input  logic        perst_n,    // PERST# from the connector, active low
    output logic        clkreq_n,   // CLKREQ# to the connector. Low means REFCLK requested

    output logic        pcie_clk,   // PCLK
    output logic        pcie_rst_n, // core_rst_n
    output logic        dll_up,     // DL_Active

    input  logic [63:0] s_axis_tx_tdata,
    input  logic [7:0]  s_axis_tx_tkeep,
    input  logic        s_axis_tx_tlast,
    input  logic        s_axis_tx_tvalid,
    output logic        s_axis_tx_tready,
    input  logic [3:0]  s_axis_tx_tuser,   // tx_tuser_t; LitePCIe drives 0

    output logic [63:0] m_axis_rx_tdata,
    output logic [7:0]  m_axis_rx_tkeep,
    output logic        m_axis_rx_tlast,
    output logic        m_axis_rx_tvalid,
    input  logic        m_axis_rx_tready,
    output logic [9:0]  m_axis_rx_tuser,   // rx_tuser_t: bar_hit in [8:2]

    output logic [15:0] cfg_id,        // {bus[15:8], device[7:3], function[2:0]}
    output logic [15:0] cfg_command,   // Command register
    output logic [15:0] cfg_dcommand,  // Device Control: MPS [7:5], MRRS [14:12]
    output logic        cfg_bme,       // Bus Master Enable
    output logic        cfg_msi_en,    // MSI Enable
    input  logic        cfg_int_req,   // MSI request (cfg_interrupt)
    output logic        cfg_int_rdy    // MSI sent (cfg_interrupt_rdy)
);

  assign clkreq_n = 1'b0;

  // PHY side
  logic phy_rdy;
  logic rst_pipe_n;
  logic mac_rst_n;
  logic refclk, ser_rxp, ser_rxn, ser_txp, ser_txn;

  pipe_if pipe_mac ();

  phy_top u_phy_top (
      .clk_ref    (refclk),
      .rst_pipe_n (rst_pipe_n),
      .ser_rxp    (ser_rxp),
      .ser_rxn    (ser_rxn),
      .ser_txp    (ser_txp),
      .ser_txn    (ser_txn),
      .pipe       (pipe_mac),
      .phy_rdy    (phy_rdy)
  );

  // clocks and resets
  clk_rst_gen u_clk_rst_gen (
      .clk_brd    (clk_brd),
      .perst_n    (perst_n),
      .pclk       (pipe_mac.pclk),
      .phy_rdy    (phy_rdy),
      .rst_pipe_n (rst_pipe_n),
      .mac_rst_n  (mac_rst_n)
  );

  assign pcie_clk = pipe_mac.pclk;

  // the stack
  axis_if #(
      .DATA_W (TRN_DATA_W),
      .USER_W ($bits(tx_tuser_t))
  ) s_axis_tx ();
  axis_if #(
      .DATA_W (TRN_DATA_W),
      .USER_W ($bits(rx_tuser_t))
  ) m_axis_rx ();

  cfg_if cfg ();

  soc_if bar0_soc (.arst_n (pcie_rst_n), .clk (pipe_mac.pclk));
  soc_if bar1_soc (.arst_n (pcie_rst_n), .clk (pipe_mac.pclk));
  soc_if bar2_soc (.arst_n (pcie_rst_n), .clk (pipe_mac.pclk));

  assign bar0_soc.rdy  = 1'b1;
  assign bar0_soc.rdat = '0;
  assign bar1_soc.rdy  = 1'b1;
  assign bar1_soc.rdat = '0;
  assign bar2_soc.rdy  = 1'b1;
  assign bar2_soc.rdat = '0;

  logic hw_pass;

  pcie_core u_core (
      .rst_pipe_n (rst_pipe_n),
      .mac_rst_n  (mac_rst_n),
      .core_rst_n (pcie_rst_n),
      .pipe       (pipe_mac),
      .dll_up     (dll_up),
      .s_axis_tx  (s_axis_tx),
      .m_axis_rx  (m_axis_rx),
      .cfg        (cfg),
      .bar0_soc   (bar0_soc),
      .bar1_soc   (bar1_soc),
      .bar2_soc   (bar2_soc),
      .hw_pass    (hw_pass)
  );

  // unused logic for synthesis
  logic  unused;
  assign unused = ^{hw_pass,
                    bar0_soc.vld, bar0_soc.addr, bar0_soc.we, bar0_soc.wdat,
                    bar1_soc.vld, bar1_soc.addr, bar1_soc.we, bar1_soc.wdat,
                    bar2_soc.vld, bar2_soc.addr, bar2_soc.we, bar2_soc.wdat};

  // interfaces to flat ports
  assign s_axis_tx.tdata  = s_axis_tx_tdata;
  assign s_axis_tx.tkeep  = s_axis_tx_tkeep;
  assign s_axis_tx.tlast  = s_axis_tx_tlast;
  assign s_axis_tx.tvalid = s_axis_tx_tvalid;
  assign s_axis_tx.tuser  = s_axis_tx_tuser;
  assign s_axis_tx_tready = s_axis_tx.tready;

  assign m_axis_rx_tdata  = m_axis_rx.tdata;
  assign m_axis_rx_tkeep  = m_axis_rx.tkeep;
  assign m_axis_rx_tlast  = m_axis_rx.tlast;
  assign m_axis_rx_tvalid = m_axis_rx.tvalid;
  assign m_axis_rx_tuser  = m_axis_rx.tuser;
  assign m_axis_rx.tready = m_axis_rx_tready;

  assign cfg_id       = cfg.id;
  assign cfg_command  = cfg.command;
  assign cfg_dcommand = cfg.dcommand;
  assign cfg_bme      = cfg.bme;
  assign cfg_msi_en   = cfg.msi_en;
  assign cfg.int_req  = cfg_int_req;
  assign cfg_int_rdy  = cfg.int_rdy;

endmodule : pcie_litex_top

// -----------------------------------------------------------------------------
// Project:     openCologne-PCIE
// Description: NLnet-sponsored open-source implementation
// Version:     1.0
// Date:        Dec 13, 2026
// -----------------------------------------------------------------------------
