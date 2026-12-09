// SPDX-FileCopyrightText: 2026 Chili.CHIPS
//
// SPDX-License-Identifier: BSD-3-Clause
//
// RX_MCOMMA_ALIGN_I from a flop of a clock other than RX_CLK_I: CC_SERDES
// samples the pin on RX_CLK_I, so the pin is a crossing (cdc/single_flop).
// The plugin misses it today (uhdm2rtlil#1961: read_verilog -sv, a
// synchronizer after the capturing flop); expected with the fix:
// cdc/single_flop cdcbus/recombined
// without: none
// with:    cdcbus/recombined

module t (
    input  logic clk,
    input  logic d,
    output logic pclk,
    output logic aligned
);
  logic d_q;
  always_ff @(posedge clk) d_q <= d;
  CC_SERDES u_serdes (
      .TX_CLK_I             (pclk),
      .RX_CLK_I             (pclk),
      .PLL_CLK_O            (pclk),
      .RX_COMMA_DETECT_EN_I (1'b1),
      .RX_MCOMMA_ALIGN_I    (d_q),
      .RX_BYTE_IS_ALIGNED_O (aligned)
  );
endmodule

// -----------------------------------------------------------------------------
// Project:     openCologne-PCIE
// Description: NLnet-sponsored open-source implementation
// -----------------------------------------------------------------------------
