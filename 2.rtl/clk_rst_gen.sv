// SPDX-FileCopyrightText: 2026 Chili.CHIPS
//
// SPDX-License-Identifier: BSD-3-Clause

//==========================================================================
// openCologne-PCIE * NLnet-sponsored open-source implementation
//--------------------------------------------------------------------------
// Description:
//   clk_rst_gen: the clocks and resets of the EP.
//
//   Clocks:
//   - clk_aon: always on, the board clock (25 MHz on the ULX5M-M2, 10 MHz on the
//     GateMate EVB), no PLL. Runs
//     the reset sequencing below. The SerDes regfile clock is tied to 0.
//   - PCLK is not made here: the PHY makes it (pipe_if.pclk), and the MAC,
//     DLL, TL, trn_bridge and the SOC all run on it.
//
//   Resets, one per clock domain, each asserted asynchronously and released
//   on its own clock:
//   - perst_por_n: CC_USR_RSTN (end of FPGA configuration) and PERST# from the
//     connector. CC_USR_RSTN replaces the INIT-value flops a Xilinx design
//     needs for a reset after configuration.
//   - rst_pipe_n (clk_aon): perst_por_n, released on clk_aon. PIPE Reset#;
//     the PIPE logic turns it into the SerDes PLL reset (PLL_RESET_I), so
//     PCLK runs only after it. The MAC does not drive Reset#: only PERST#
//     and configuration stop PCLK.
//   - mac_rst_n (PCLK): held until the SerDes TX is out of reset (phy_rdy).
//   - core_rst_n is made in pcie_core, from mac_rst_n and the data link (dll_up).
//==========================================================================

module clk_rst_gen (
    input  logic clk_brd,     // board oscillator, on a dedicated clock pin
    input  logic perst_n,     // PERST# from the connector, active low

    input  logic pclk,        // PCLK, from the PHY
    input  logic phy_rdy,     // PCLK: SerDes TX out of reset

    output logic clk_aon,     // the board clock, buffered: also the SerDes register file's
    output logic rst_pipe_n,
    output logic mac_rst_n
);

  logic usr_rstn;
  logic perst_por_n;

  CC_USR_RSTN u_usr_rstn (.USR_RSTN (usr_rstn));

  // The board clock reaches the fabric through a global buffer (UG1001)
  CC_BUFG u_clk_aon (
      .I (clk_brd),
      .O (clk_aon)
  );

  assign perst_por_n = usr_rstn & perst_n;

  // rst_pipe_n: perst_por_n, released on clk_aon
  logic rst_pipe_meta, rst_pipe_q;

  always_ff @(posedge clk_aon or negedge perst_por_n) begin
    if (!perst_por_n) begin
      rst_pipe_meta <= 1'b0;
      rst_pipe_q    <= 1'b0;
    end
    else begin
      rst_pipe_meta <= 1'b1;
      rst_pipe_q    <= rst_pipe_meta;
    end
  end

  assign rst_pipe_n = rst_pipe_q;

  // mac_rst_n: released on PCLK once the SerDes TX is out of reset
  logic mac_rst_meta, mac_rst_q;

  always_ff @(posedge pclk or negedge phy_rdy) begin
    if (!phy_rdy) begin
      mac_rst_meta <= 1'b0;
      mac_rst_q    <= 1'b0;
    end
    else begin
      mac_rst_meta <= 1'b1;
      mac_rst_q    <= mac_rst_meta;
    end
  end

  assign mac_rst_n = mac_rst_q;

endmodule : clk_rst_gen

// -----------------------------------------------------------------------------
// Project:     openCologne-PCIE
// Description: NLnet-sponsored open-source implementation
// Version:     1.0
// Date:        Oct 18, 2026
// -----------------------------------------------------------------------------
