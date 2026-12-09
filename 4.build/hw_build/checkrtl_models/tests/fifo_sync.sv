// SPDX-FileCopyrightText: 2026 Chili.CHIPS
//
// SPDX-License-Identifier: BSD-3-Clause
//
// CC_FIFO_40K in FIFO_MODE "SYNC" on one clock, as dma_fifo uses it: push
// and pop from flops of that clock, the word taken by one: no crossing
// without: none
// with:    none

module t (
    input  logic        clk,
    input  logic        rst_n,
    input  logic [79:0] d,
    input  logic        push,
    input  logic        pop,
    output logic [79:0] y
);
  logic [79:0] d_q, f_do;
  logic        push_q, pop_q, f_rst_n;
  always_ff @(posedge clk or negedge rst_n) begin
    if (!rst_n) begin
      f_rst_n <= 1'b0;
      push_q  <= 1'b0;
      pop_q   <= 1'b0;
    end
    else begin
      f_rst_n <= 1'b1;
      push_q  <= push;
      pop_q   <= pop;
    end
  end
  always_ff @(posedge clk) d_q <= d;
  always_ff @(posedge clk) y <= f_do;
  CC_FIFO_40K #(
      .RAM_MODE  ("SDP"),
      .FIFO_MODE ("SYNC"),
      .A_WIDTH   (80),
      .B_WIDTH   (80)
  ) u_fifo (
      .A_DO    (f_do[39:0]),
      .B_DO    (f_do[79:40]),
      .A_CLK   (clk),
      .A_EN    (pop_q),
      .A_DI    (d_q[39:0]),
      .B_DI    (d_q[79:40]),
      .A_BM    ('1),
      .B_BM    ('1),
      .B_CLK   (clk),
      .B_EN    (push_q),
      .B_WE    (1'b1),
      .F_RST_N (f_rst_n)
  );
endmodule

// -----------------------------------------------------------------------------
// Project:     openCologne-PCIE
// Description: NLnet-sponsored open-source implementation
// -----------------------------------------------------------------------------
