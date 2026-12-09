// SPDX-FileCopyrightText: 2026 Chili.CHIPS
//
// SPDX-License-Identifier: BSD-3-Clause
//
// RX_MCOMMA_ALIGN_I from a PCLK flop, with RX_CLK_I on PCLK: CC_SERDES samples
// the pin on RX_CLK_I and synchronizes it into the recovered clock itself, so
// no crossing on the fabric side. Inside, the comma aligner combines the
// comma controls, each synchronized on its own (cdcbus, as the macro)
// without: none
// with:    cdcbus/recombined

module t (
    input  logic d,
    output logic pclk,
    output logic aligned
);
  logic d_q;
  always_ff @(posedge pclk) d_q <= d;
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
