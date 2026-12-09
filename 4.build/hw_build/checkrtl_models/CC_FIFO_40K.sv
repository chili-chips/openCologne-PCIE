// SPDX-FileCopyrightText: 2026 Chili.CHIPS
//
// SPDX-License-Identifier: BSD-3-Clause
//
// checkrtl_model: push and pop on their clocks; F_RST_N synchronized; ASYNC pointers Gray coded

//==========================================================================
// openCologne-PCIE * NLnet-sponsored open-source implementation
//--------------------------------------------------------------------------
// Description:
//   GateMate CC_FIFO_40K in plain RTL, for the checkrtl phase of run-lint.sh
//   only. As a black box, its outputs are signals of no clock and its inputs
//   are not checked. Here, as the Yosys simulation model (cells_sim.v) and
//   DS1001 2.4.9 have it:
//
//   - The pop side runs on A_CLK: A_EN, A_DO, B_DO, F_EMPTY, F_ALMOST_EMPTY,
//     F_RD_ERROR, F_RD_PTR. The push side runs on B_CLK in FIFO_MODE "ASYNC",
//     on A_CLK in "SYNC" (B_CLK unused): B_EN, B_WE, A_DI, B_DI, A_BM, B_BM,
//     F_FULL, F_ALMOST_FULL, F_WR_ERROR, F_WR_PTR.
//   - F_RST_N "is synchronized into clock domain internally" (DS1001): an
//     asynchronous reset of a reset synchronizer on each side, which resets
//     that side.
//   - "ASYNC": each side sees the other's pointer Gray coded, through 2 flops
//     (DS1001 2.4.9); "SYNC": as it is.
//   - The flags are combinational from the pointers (DS1001), so of the clock
//     of their side; the almost-full and almost-empty offsets of the ports
//     (DYN_STAT_SELECT) feed them.
//
//   Not modeled, as they change no clock and no reset: the port widths (one
//   word of 80 bits), ECC (its flags are 0), the output register (A_DO_REG,
//   B_DO_REG), the clock, enable and write enable inversions (they change the
//   edge or the level, not the clock), TDP, LOC.
//
//   The Yosys simulation model does not serve: its RAM is one 40960-bit
//   register written bit by bit in loops, its pointers are reset straight by
//   F_RST_N, and it has $display and $finish checks.
//==========================================================================

module CC_FIFO_40K #(
    parameter LOC = "UNPLACED",
    parameter DYN_STAT_SELECT = 1'b0,
    parameter [14:0] ALMOST_FULL_OFFSET = 15'b0,
    parameter [14:0] ALMOST_EMPTY_OFFSET = 15'b0,
    parameter A_WIDTH = 0,
    parameter B_WIDTH = 0,
    parameter RAM_MODE = "TDP",
    parameter FIFO_MODE = "SYNC",
    parameter A_CLK_INV = 1'b0,
    parameter B_CLK_INV = 1'b0,
    parameter A_EN_INV = 1'b0,
    parameter B_EN_INV = 1'b0,
    parameter A_WE_INV = 1'b0,
    parameter B_WE_INV = 1'b0,
    parameter A_DO_REG = 1'b0,
    parameter B_DO_REG = 1'b0,
    parameter A_ECC_EN = 1'b0,
    parameter B_ECC_EN = 1'b0
) (
    output logic        A_ECC_1B_ERR,
    output logic        B_ECC_1B_ERR,
    output logic        A_ECC_2B_ERR,
    output logic        B_ECC_2B_ERR,
    output logic [39:0] A_DO,
    output logic [39:0] B_DO,
    input  logic        A_CLK,
    input  logic        A_EN,
    input  logic [39:0] A_DI,
    input  logic [39:0] B_DI,
    input  logic [39:0] A_BM,
    input  logic [39:0] B_BM,
    input  logic        B_CLK,
    input  logic        B_EN,
    input  logic        B_WE,
    input  logic        F_RST_N,
    input  logic [14:0] F_ALMOST_FULL_OFFSET,
    input  logic [14:0] F_ALMOST_EMPTY_OFFSET,
    output logic        F_FULL,
    output logic        F_EMPTY,
    output logic        F_ALMOST_FULL,
    output logic        F_ALMOST_EMPTY,
    output logic        F_RD_ERROR,
    output logic        F_WR_ERROR,
    output logic [15:0] F_RD_PTR,
    output logic [15:0] F_WR_PTR
);

  localparam ASYNC = (FIFO_MODE == "ASYNC");

  logic        rd_clk, wr_clk;
  logic [ 1:0] rd_rst_q, wr_rst_q;  // F_RST_N, synchronized
  logic [79:0] mem[0:511];
  logic [ 9:0] rd_ptr, wr_ptr;  // binary, one wrap bit
  logic [ 9:0] rd_gray, wr_gray;
  logic [ 9:0] rd_gray_s1, rd_gray_s2, wr_gray_s1, wr_gray_s2;
  logic [ 9:0] rd_seen, wr_seen;  // the other side's pointer, as this side sees it
  logic [79:0] rd_word = 80'h0;  // powers up at 0, as cells_sim.v
  logic [79:0] wr_word;
  logic        ram_we, ram_re;
  logic [ 9:0] fill_w, fill_r;
  logic [14:0] af_offset, ae_offset;

  assign rd_clk = A_CLK;
  assign wr_clk = ASYNC ? B_CLK : A_CLK;

  always_ff @(posedge rd_clk or negedge F_RST_N) begin
    if (!F_RST_N) rd_rst_q <= 2'b00;
    else rd_rst_q <= {rd_rst_q[0], 1'b1};
  end
  always_ff @(posedge wr_clk or negedge F_RST_N) begin
    if (!F_RST_N) wr_rst_q <= 2'b00;
    else wr_rst_q <= {wr_rst_q[0], 1'b1};
  end

  // the other side's pointer: Gray, 2 flops (ASYNC)
  function automatic [9:0] gray2bin(input [9:0] g);
    integer i;
    begin
      gray2bin[9] = g[9];
      for (i = 8; i >= 0; i = i - 1) gray2bin[i] = gray2bin[i+1] ^ g[i];
    end
  endfunction

  always_ff @(posedge rd_clk or negedge rd_rst_q[1]) begin
    if (!rd_rst_q[1]) begin
      wr_gray_s1 <= 10'd0;
      wr_gray_s2 <= 10'd0;
    end
    else begin
      wr_gray_s1 <= wr_gray;
      wr_gray_s2 <= wr_gray_s1;
    end
  end
  always_ff @(posedge wr_clk or negedge wr_rst_q[1]) begin
    if (!wr_rst_q[1]) begin
      rd_gray_s1 <= 10'd0;
      rd_gray_s2 <= 10'd0;
    end
    else begin
      rd_gray_s1 <= rd_gray;
      rd_gray_s2 <= rd_gray_s1;
    end
  end
  assign wr_seen = ASYNC ? gray2bin(wr_gray_s2) : wr_ptr;
  assign rd_seen = ASYNC ? gray2bin(rd_gray_s2) : rd_ptr;

  // ---- The flags: combinational, each from its side's pointers ------------------------------
  assign af_offset      = DYN_STAT_SELECT ? F_ALMOST_FULL_OFFSET : ALMOST_FULL_OFFSET;
  assign ae_offset      = DYN_STAT_SELECT ? F_ALMOST_EMPTY_OFFSET : ALMOST_EMPTY_OFFSET;
  assign fill_w         = wr_ptr - rd_seen;
  assign fill_r         = wr_seen - rd_ptr;
  assign F_FULL         = (fill_w == 10'd512);
  assign F_ALMOST_FULL  = ({5'd0, fill_w} >= (15'd512 - af_offset));
  assign F_EMPTY        = (fill_r == 10'd0);
  assign F_ALMOST_EMPTY = ({5'd0, fill_r} <= ae_offset);
  assign F_WR_ERROR     = F_FULL & B_EN & B_WE;
  assign F_RD_ERROR     = F_EMPTY & A_EN;
  assign F_WR_PTR       = {6'd0, wr_ptr};
  assign F_RD_PTR       = {6'd0, rd_ptr};

  // ---- Push ---------------------------------------------------------------------------------
  assign ram_we  = ~F_FULL & B_EN & B_WE;
  assign wr_word = {B_DI, A_DI};

  always_ff @(posedge wr_clk or negedge wr_rst_q[1]) begin
    if (!wr_rst_q[1]) begin
      wr_ptr  <= 10'd0;
      wr_gray <= 10'd0;
    end
    else if (ram_we) begin
      wr_ptr  <= wr_ptr + 10'd1;
      wr_gray <= (wr_ptr + 10'd1) ^ ((wr_ptr + 10'd1) >> 1);
    end
  end

  // the bit mask: a bit with its mask bit low keeps its value
  always_ff @(posedge wr_clk) begin
    if (ram_we) begin
      mem[wr_ptr[8:0]] <= (mem[wr_ptr[8:0]] & ~{B_BM, A_BM}) | (wr_word & {B_BM, A_BM});
    end
  end

  // ---- Pop ----------------------------------------------------------------------------------
  assign ram_re = ~F_EMPTY & A_EN;

  always_ff @(posedge rd_clk or negedge rd_rst_q[1]) begin
    if (!rd_rst_q[1]) begin
      rd_ptr  <= 10'd0;
      rd_gray <= 10'd0;
    end
    else if (ram_re) begin
      rd_ptr  <= rd_ptr + 10'd1;
      rd_gray <= (rd_ptr + 10'd1) ^ ((rd_ptr + 10'd1) >> 1);
    end
  end

  always_ff @(posedge rd_clk) begin
    if (ram_re) begin
      rd_word <= mem[rd_ptr[8:0]];
    end
  end

  assign A_DO = rd_word[39:0];
  assign B_DO = rd_word[79:40];

  assign A_ECC_1B_ERR = 1'b0;
  assign B_ECC_1B_ERR = 1'b0;
  assign A_ECC_2B_ERR = 1'b0;
  assign B_ECC_2B_ERR = 1'b0;

endmodule

// -----------------------------------------------------------------------------
// Project:     openCologne-PCIE
// Description: NLnet-sponsored open-source implementation
// -----------------------------------------------------------------------------
