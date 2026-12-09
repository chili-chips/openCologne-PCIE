// SPDX-FileCopyrightText: 2026 Chili.CHIPS
//
// SPDX-License-Identifier: BSD-3-Clause
//
// RX data, an RX_CLK_I flop of the SerDes (its PLL clock), taken by a flop of
// another clock and used: a crossing the black box hides. Inside, the comma
// aligner combines the comma controls, each synchronized on its own (cdcbus)
// without: none
// with:    cdc/single_flop cdcbus/recombined

module t (
    input  logic        clk_b,
    output logic        pclk,
    output logic        y
);
  logic [63:0] rx_data;
  logic [63:0] rx_q;
  CC_SERDES u_serdes (
      .TX_CLK_I  (pclk),
      .RX_CLK_I  (pclk),
      .PLL_CLK_O (pclk),
      .RX_DATA_O (rx_data)
  );
  always_ff @(posedge clk_b) rx_q <= rx_data;
  always_ff @(posedge clk_b) y <= ^rx_q;
endmodule

// -----------------------------------------------------------------------------
// Project:     openCologne-PCIE
// Description: NLnet-sponsored open-source implementation
// -----------------------------------------------------------------------------
