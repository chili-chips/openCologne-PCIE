// SPDX-FileCopyrightText: 2026 Chili.CHIPS
//
// SPDX-License-Identifier: BSD-3-Clause
//
// As clk_rst_gen and phy_top: rst_q, released on the board clock, resets a
// PCLK flop and the SerDes PLL (PLL_RESET_I); a second PCLK flop is reset by
// TX_RESET_DONE_O, synchronized. As a black box, TX_RESET_DONE_O is a reset of
// its own: a reset domain crossing between the two flops. With the model it
// falls with PLL_RESET_I (DS1001 2.5.3): one reset domain
// without: rdc/single_flop
// with:    none

module t (
    input  logic clk_b,
    input  logic rst_n,
    input  logic d,
    output logic pclk,
    output logic y
);
  logic [1:0] rst_q, done_q;
  logic       tx_done, a_q;
  always_ff @(posedge clk_b or negedge rst_n) begin
    if (!rst_n) rst_q <= 2'b00;
    else rst_q <= {rst_q[0], 1'b1};
  end
  CC_SERDES u_serdes (
      .TX_CLK_I        (pclk),
      .RX_CLK_I        (pclk),
      .PLL_CLK_O       (pclk),
      .PLL_RESET_I     (~rst_q[1]),
      .TX_RESET_I      (1'b0),
      .TX_PCS_RESET_I  (1'b0),
      .TX_PMA_RESET_I  (1'b0),
      .TX_RESET_DONE_O (tx_done)
  );
  always_ff @(posedge pclk or negedge tx_done) begin
    if (!tx_done) done_q <= 2'b00;
    else done_q <= {done_q[0], 1'b1};
  end
  always_ff @(posedge pclk or negedge rst_q[1]) begin
    if (!rst_q[1]) a_q <= 1'b0;
    else a_q <= d;
  end
  always_ff @(posedge pclk or negedge done_q[1]) begin
    if (!done_q[1]) y <= 1'b0;
    else y <= a_q;
  end
endmodule

// -----------------------------------------------------------------------------
// Project:     openCologne-PCIE
// Description: NLnet-sponsored open-source implementation
// -----------------------------------------------------------------------------
