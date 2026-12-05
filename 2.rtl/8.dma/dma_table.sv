// SPDX-FileCopyrightText: 2026 Chili.CHIPS
//
// SPDX-License-Identifier: BSD-3-Clause

//==========================================================================
// openCologne-PCIE * NLnet-sponsored open-source implementation
//--------------------------------------------------------------------------
// Description:
//   dma_table: one DMA engine's descriptor table, a port of LitePCIe's
//   LitePCIeDMAScatterGather (frontend/dma.py, BSD-2), registers as its
//   driver writes them (writer_table_* at 0x04-0x1C of the DMA bank, the
//   reader's at 0x24-0x3C).
//
//   - A descriptor: address (32 bits: DMA_ADDR_WIDTH 32), length in bytes
//     (24 bits), irq_disable, and first. The driver's last_disable
//     (value_hi[25]) is not kept: the stream has no last (dma_writer).
//   - Prog mode (loop_prog_n 0): a write to table_we pushes {value_lo,
//     value_hi}; it is the first when the table was empty. A push into a
//     full table is lost, as in LitePCIe.
//   - Loop mode (loop_prog_n 1): every descriptor the engine takes goes
//     back in at the end, its first flag kept: the engine runs the ring
//     for ever.
//   - Loop status, on each retirement (the engine says when a descriptor
//     is done): in Loop mode on a first descriptor, index 0 and count + 1
//     (not on the very first retirement after a reset); else index + 1,
//     and count + 1 when index wraps. count * 256 + index is then the rank
//     of the last buffer done.
//   - A write of 1 to table_reset empties the table and clears the loop
//     status.
//==========================================================================

module dma_table #(
    parameter  int DEPTH = 256,
    localparam int LW    = $clog2(DEPTH + 1)  // a level, 0 .. DEPTH
) (
    input  logic          clk,
    input  logic          rst_n,

    // registers
    input  logic [  31:0] value_hi,      // [24] irq_disable, [23:0] length
    input  logic [  31:0] value_lo,      // address
    input  logic          we_stb,        // table_we written: push
    input  logic          loop_prog_n,   // 0 Prog, 1 Loop
    input  logic          reset_stb,     // table_reset written with 1
    output logic [  31:0] loop_status,   // [31:16] count, [15:0] index
    output logic [LW-1:0] level,

    // the next descriptor, to the engine
    output logic          desc_vld,
    input  logic          desc_rdy,
    output logic [31:0]   desc_addr,
    output logic [23:0]   desc_len,
    output logic          desc_irq_dis,
    output logic          desc_first,

    // a descriptor done, in the order taken, with its first flag
    input  logic          retire,
    input  logic          retire_first
);

  typedef struct packed {
    logic        first;    // [57]
    logic        irq_dis;  // [56]
    logic [23:0] len;      // [55:32]
    logic [31:0] addr;     // [31:0]
  } desc_t;

  // The table is a dma_fifo (CC_FIFO_40K with PLUS_CC_FIFO_HM): its head is the
  // descriptor the engine sees. Room for one more than DEPTH: Loop mode puts
  // back only what it takes, so the table holds DEPTH at most, and a Loop push
  // always fits. A Prog push waits for the FIFO: it is busy for a few clocks
  // after table_reset, and the driver's next table_we comes far later
  localparam int FW = $clog2(DEPTH + 1 + 3);

  desc_t          head;
  logic           head_vld;
  logic           push;
  logic           push_rdy;
  desc_t          wdata;
  logic           take;
  logic  [FW-1:0] f_level;
  logic           loop_first;  // no retirement since the reset
  logic  [  15:0] idx;
  logic  [  15:0] lcnt;

  assign level = f_level;  // every descriptor held, the head too
  assign take  = head_vld & desc_rdy;

  // a push: the CSR one in Prog mode, the taken one back in Loop mode
  always_comb begin
    push  = 1'b0;
    wdata = head;
    if (loop_prog_n) begin
      push = take;
    end
    else if (we_stb && push_rdy && (level != LW'(DEPTH))) begin
      push          = 1'b1;
      wdata.addr    = value_lo;
      wdata.len     = value_hi[23:0];
      wdata.irq_dis = value_hi[24];
      wdata.first   = (level == '0);
    end
  end

  dma_fifo #(
      .W     ($bits(desc_t)),
      .DEPTH (DEPTH + 1)
  ) u_fifo (
      .clk     (clk),
      .rst_n   (rst_n),
      .clr     (reset_stb),
      .in_vld  (push),
      .in_rdy  (push_rdy),
      .in_dat  (wdata),
      .out_vld (head_vld),
      .out_rdy (desc_rdy),
      .out_dat (head),
      .level   (f_level)
  );

`ifndef SYNTHESIS
  always @(posedge clk or negedge rst_n) begin : a_push
    assert (!(rst_n && we_stb && !loop_prog_n && !push_rdy))
    else begin
      $error("dma_table: a descriptor pushed while the table resets: dropped");
    end
  end
`endif

  assign desc_vld     = head_vld;
  assign desc_addr    = head.addr;
  assign desc_len     = head.len;
  assign desc_irq_dis = head.irq_dis;
  assign desc_first   = head.first;
  assign loop_status  = {lcnt, idx};

  always_ff @(posedge clk or negedge rst_n) begin
    if (!rst_n) begin
      loop_first <= 1'b1;
      idx        <= '0;
      lcnt       <= '0;
    end
    else if (reset_stb) begin
      loop_first <= 1'b1;
      idx        <= '0;
      lcnt       <= '0;
    end
    else if (retire) begin
      loop_first <= 1'b0;
      if (loop_prog_n && retire_first) begin
        idx <= '0;
        if (!loop_first) begin
          lcnt <= lcnt + 1'b1;
        end
      end
      else begin
        idx <= idx + 1'b1;
        if (idx == 16'hFFFF) begin
          lcnt <= lcnt + 1'b1;
        end
      end
    end
  end

endmodule : dma_table

// -----------------------------------------------------------------------------
// Project:     openCologne-PCIE
// Description: NLnet-sponsored open-source implementation
// Version:     1.0
// Date:        Dec 2, 2026
// -----------------------------------------------------------------------------
