// SPDX-FileCopyrightText: 2026 Chili.CHIPS
//
// SPDX-License-Identifier: BSD-3-Clause
//
// TX data from flops of PCLK, the SerDes PLL clock, into CC_SERDES on that
// clock: no crossing (pipe_top's are falling-edge flops: the same clock, and
// a clkedge finding of their own)
// without: none
// with:    none

module t (
    input  logic [63:0] d,
    output logic        pclk
);
  logic [63:0] d_q;
  always_ff @(posedge pclk) d_q <= d;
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
