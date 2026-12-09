// SPDX-FileCopyrightText: 2026 Chili.CHIPS
//
// SPDX-License-Identifier: BSD-3-Clause
//
// RX_EI_EN_O, a flop of the SerDes reference clock, used on PCLK through one
// flop: a crossing (with two flops it would be none)
// without: none
// with:    cdc/single_flop

module t (
    output logic pclk,
    output logic y
);
  logic ei, ei_q;
  CC_SERDES u_serdes (
      .TX_CLK_I            (pclk),
      .RX_CLK_I            (pclk),
      .PLL_CLK_O           (pclk),
      .RX_EN_EI_DETECTOR_I (1'b1),
      .RX_EI_EN_O          (ei)
  );
  always_ff @(posedge pclk) ei_q <= ei;
  always_ff @(posedge pclk) y <= ei_q ^ y;
endmodule

// -----------------------------------------------------------------------------
// Project:     openCologne-PCIE
// Description: NLnet-sponsored open-source implementation
// -----------------------------------------------------------------------------
