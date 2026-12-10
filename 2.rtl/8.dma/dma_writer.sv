// SPDX-FileCopyrightText: 2026 Chili.CHIPS
//
// SPDX-License-Identifier: BSD-3-Clause

//==========================================================================
// openCologne-PCIE * NLnet-sponsored open-source implementation
//--------------------------------------------------------------------------
// Description:
//   dma_writer: a stream to host memory, a port of LitePCIe's
//   LitePCIeDMAWriter (frontend/dma.py, BSD-2).
//
//   - The stream fills a FIFO (FIFO_DEPTH 64-bit words, LitePCIe's 4 x 512
//     bytes). dma_table cuts the descriptor at its head into pieces of at
//     most Max_Payload_Size; a piece goes out as one MemWr (dma_tx) once the
//     FIFO holds all its data, so the MemWr never waits in the middle.
//   - When a descriptor's last MemWr has sent its last beat, the table
//     retires it, and an IRQ pulses unless irq_disable. The MemWr is then
//     in the TL's queue, ahead of any MSI the IRQ brings.
//   - Disabled: the stream is taken and dropped, the FIFO kept empty. A
//     MemWr already under way ends first: dma_tx holds the Tx side until
//     its last beat. idle: no MemWr under way (the driver reads it in
//     writer_enable bit 1).
//   - The stream is data only. LitePCIe's stream last (an early end of a
//     descriptor, with last_disable 0) is left out: its driver always sets
//     last_disable.
//==========================================================================

module dma_writer
  import top_pkg::*;
#(
    parameter  int FIFO_DEPTH = DMA_FIFO_DEPTH,
    parameter  int MAX_DW     = DMA_MAX_DW,
    localparam int CW         = $clog2(MAX_DW) + 1
) (
    input  logic               clk,
    input  logic               rst_n,
    input  logic               enable,
    input  logic               clr,           // table reset
    output logic               idle,

    // the next piece of the table's head (dma_table)
    input  logic               pc_vld,
    output logic               pc_rdy,
    input  dma_addr_t          pc_addr,
    input  logic      [9:0]    pc_words,      // 64-bit words
    input  logic               pc_last,
    input  logic               pc_irq_dis,
    input  logic               pc_first,
    output logic               retire,
    output logic               retire_first,
    output logic               irq,

    // the stream in
    input  logic               snk_vld,
    output logic               snk_rdy,
    input  logic      [63:0]   snk_dat,

    // dma_tx
    output logic               wr_vld,
    input  logic               wr_rdy,
    output dma_addr_t          wr_addr,
    output logic      [CW-1:0] wr_dw,
    output logic               wd_vld,
    input  logic               wd_rdy,
    output logic      [  63:0] wd_dat
);

  localparam int LW = $clog2(FIFO_DEPTH + 3);


  logic          f_in_vld;
  logic          f_in_rdy;
  logic          f_out_vld;
  logic          f_out_rdy;
  logic [LW-1:0] f_level;
  logic          f_clr;  // disabled and idle: empty the FIFO

  dma_fifo #(
      .W     (64),
      .DEPTH (FIFO_DEPTH)
  ) u_fifo (
      .clk     (clk),
      .rst_n   (rst_n),
      .clr     (f_clr),
      .in_vld  (f_in_vld),
      .in_rdy  (f_in_rdy),
      .in_dat  (snk_dat),
      .out_vld (f_out_vld),
      .out_rdy (f_out_rdy),
      .out_dat (wd_dat),
      .level   (f_level)
  );

  assign f_in_vld = snk_vld & enable;
  assign snk_rdy  = enable ? f_in_rdy : 1'b1;  // disabled: dropped

  typedef enum logic [1:0] {
    W_IDLE = 2'd0,
    W_CMD  = 2'd1,  // the MemWr's header, until dma_tx takes it
    W_DATA = 2'd2   // its data words
  } w_state_e;

  w_state_e st;
  logic [9:0] left;  // the piece's 64-bit words still to send
  logic beat;

  // The piece under way, held from its start: a table reset (the driver's
  // stop) changes what the table shows, not this MemWr
  dma_addr_t c_addr;
  logic [9:0] c_words;
  logic c_last;
  logic c_irq_dis;
  logic c_desc_first;
  logic c_gone;  // the table was reset under it: it neither advances the table nor retires

  assign f_clr = ~enable & (st == W_IDLE);
  // withdrawn with enable: dma_tx takes wr_vld in the clock it comes, and a
  // MemWr it took while the Writer left W_CMD would wait for its data for ever
  assign wr_vld = (st == W_CMD) & enable;
  assign wr_addr = c_addr;
  assign wr_dw = CW'({c_words, 1'b0});
  assign wd_vld = (st == W_DATA) & f_out_vld;
  assign f_out_rdy = (st == W_DATA) & wd_rdy;
  assign beat = wd_vld & wd_rdy;
  assign pc_rdy = beat & (left == 10'd1) & ~c_gone & ~clr;  // the piece's last beat: the next one
  assign retire = pc_rdy & c_last;
  assign retire_first = c_desc_first;
  assign irq = retire & ~c_irq_dis;
  assign idle = (st == W_IDLE);

  always_ff @(posedge clk or negedge rst_n) begin
    if (!rst_n) begin
      st           <= W_IDLE;
      left         <= '0;
      c_addr       <= '0;
      c_words      <= '0;
      c_last       <= 1'b0;
      c_irq_dis    <= 1'b0;
      c_desc_first <= 1'b0;
      c_gone       <= 1'b0;
    end
    else begin
      if (clr && (st != W_IDLE)) begin
        c_gone <= 1'b1;
      end
      unique case (st)
        W_IDLE: begin
          if (enable && pc_vld && !clr && (13'(f_level) >= 13'(pc_words))) begin
            st           <= W_CMD;
            c_addr       <= pc_addr;
            c_words      <= pc_words;
            c_last       <= pc_last;
            c_irq_dis    <= pc_irq_dis;
            c_desc_first <= pc_first;
            c_gone       <= 1'b0;
          end
        end
        W_CMD: begin
          if (!enable) begin  // withdrawn: dma_tx has not taken it
            st <= W_IDLE;
          end
          else if (wr_rdy) begin
            st   <= W_DATA;
            left <= c_words;
          end
        end
        W_DATA: begin
          if (beat) begin
            left <= left - 10'd1;
            if (left == 10'd1) begin
              st <= W_IDLE;
            end
          end
        end
        default: st <= W_IDLE;
      endcase
    end
  end

endmodule : dma_writer

// -----------------------------------------------------------------------------
// Project:     openCologne-PCIE
// Description: NLnet-sponsored open-source implementation
// Version:     1.0
// Date:        Dec 2, 2026
// -----------------------------------------------------------------------------
