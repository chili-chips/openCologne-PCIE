// SPDX-FileCopyrightText: 2026 Chili.CHIPS
//
// SPDX-License-Identifier: BSD-3-Clause
//
// TX data from a flop of another clock into CC_SERDES, whose TX_CLK_I is its
// PLL clock: TX_CLK_I samples it with no synchronizer
// without: none
// with:    cdc/single_flop

module t (
    input  logic        clk_b,
    input  logic [63:0] d,
    output logic        pclk
);
  logic [63:0] d_q;
  always_ff @(posedge clk_b) d_q <= d;
  CC_SERDES u_serdes (
      .TX_CLK_I  (pclk),
      .RX_CLK_I  (pclk),
      .PLL_CLK_O (pclk),
      .TX_DATA_I (d_q)
  );
endmodule

// -----------------------------------------------------------------------------
// Project:     openCologne-PCIE
// Description: NLnet-sponsored open-source implementation
// -----------------------------------------------------------------------------
