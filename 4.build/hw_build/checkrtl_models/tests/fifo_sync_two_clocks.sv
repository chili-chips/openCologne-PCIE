// SPDX-FileCopyrightText: 2026 Chili.CHIPS
//
// SPDX-License-Identifier: BSD-3-Clause
//
// CC_FIFO_40K in FIFO_MODE "SYNC", pushed from flops of B_CLK, another clock:
// in SYNC mode A_CLK runs both sides (the Yosys simulation model), so the push
// is a crossing
// without: none
// with:    cdc/logic

module t (
    input  logic        clk_a,
    input  logic        clk_b,
    input  logic        rst_n,
    input  logic [79:0] d,
    input  logic        push,
    input  logic        pop,
    output logic [79:0] y
);
  logic [79:0] d_q, f_do;
  logic        push_q, pop_q, f_rst_n;
  always_ff @(posedge clk_a or negedge rst_n) begin
    if (!rst_n) begin
      f_rst_n <= 1'b0;
      pop_q   <= 1'b0;
    end
    else begin
      f_rst_n <= 1'b1;
      pop_q   <= pop;
    end
  end
  always_ff @(posedge clk_b or negedge rst_n) begin
    if (!rst_n) push_q <= 1'b0;
    else push_q <= push;
  end
  always_ff @(posedge clk_b) d_q <= d;
  always_ff @(posedge clk_a) y <= f_do;
  CC_FIFO_40K #(
      .RAM_MODE  ("SDP"),
      .FIFO_MODE ("SYNC"),
      .A_WIDTH   (80),
      .B_WIDTH   (80)
  ) u_fifo (
      .A_DO    (f_do[39:0]),
      .B_DO    (f_do[79:40]),
      .A_CLK   (clk_a),
      .A_EN    (pop_q),
      .A_DI    (d_q[39:0]),
      .B_DI    (d_q[79:40]),
      .A_BM    ('1),
      .B_BM    ('1),
      .B_CLK   (clk_b),
      .B_EN    (push_q),
      .B_WE    (1'b1),
      .F_RST_N (f_rst_n)
  );
endmodule

// -----------------------------------------------------------------------------
// Project:     openCologne-PCIE
// Description: NLnet-sponsored open-source implementation
// -----------------------------------------------------------------------------
