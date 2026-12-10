// SPDX-FileCopyrightText: 2026 Chili.CHIPS
//
// SPDX-License-Identifier: BSD-3-Clause

//==========================================================================
// openCologne-PCIE * NLnet-sponsored open-source implementation
//--------------------------------------------------------------------------
// Description:
//   dma_table: one DMA engine's descriptor table, a port of LitePCIe's
//   LitePCIeDMAScatterGather and LitePCIeDMADescriptorSplitter
//   (frontend/dma.py, BSD-2), registers as its driver writes them
//   (writer_table_* at 0x04-0x1C of the DMA bank, the reader's at 0x24-0x3C).
//
//   - A descriptor: address (DMA_ADDR_W bits: the driver's DMA_ADDR_WIDTH),
//     length in bytes (24 bits), irq_disable, and first. The driver's
//     last_disable (value_hi[25]) is not kept: the stream has no last
//     (dma_writer).
//   - Prog mode (loop_prog_n 0): a write to table_we pushes {value_lo,
//     value_hi}, and with PLUS_DMA_ADDR64 the value written to table_we as
//     address [63:32] (addr_msb); it is the first when the table was empty.
//     A push into a full table is lost, as in LitePCIe.
//   - The pieces' addresses count on over all DMA_ADDR_W bits: with 64-bit
//     addresses a descriptor may cross 4 GB.
//   - Loop mode (loop_prog_n 1): every descriptor the engine takes goes
//     back in at the end, its first flag kept: the engine runs the ring
//     for ever.
//   - The descriptor at the head goes to the engine in pieces of at most
//     max_bytes (the Writer's Max_Payload_Size, the Reader's
//     Max_Read_Request_Size, at most its 512-byte buffer; both set by the
//     host in Device Control, read at run time), each with its address and
//     length, and whether it is the descriptor's last; it leaves the table
//     with its last piece.
//   - Loop status, on each retirement (the engine says when a descriptor
//     is done): in Loop mode on a first descriptor, index 0 and count + 1
//     (not on the very first retirement after a reset); else index + 1,
//     and count + 1 when index wraps. count * 256 + index is then the rank
//     of the last buffer done.
//   - A write of 1 to table_reset empties the table, clears the loop
//     status, and starts the next piece at the head's offset 0.
//
//   Two rules are the driver's to keep, not checked in hardware (as in
//   LitePCIe); a_desc and a_4k say so in simulation:
//   - No request may cross a 4 KB boundary (Base 2.1, 2.2.7: "Requests must
//     not specify an Address/Length combination which causes a Memory Space
//     access to cross a 4-KB boundary", else a Malformed TLP). Pieces are
//     cut at max_bytes, a power of two up to 4 KB, from the descriptor's
//     address: they stay inside a page when that address is a multiple of
//     max_bytes. LitePCIe's driver gives page-aligned buffers.
//   - A descriptor's address and length are multiples of 8 bytes: the
//     engines move whole 64-bit words, so the table keeps both in 64-bit
//     words (the bytes past the last whole word are not moved). The driver's
//     buffers are DMA_BUFFER_SIZE bytes (8192, its config.h).
//   One is checked in hardware: a descriptor of 0 to 7 bytes, no whole word,
//   is dropped at its push (never done, no IRQ). As 0 words it would make a
//   piece of Length 0, which means 1024 DW (2.2.2), with no data: a Malformed
//   MemWr and a Writer waiting for ever.
//==========================================================================

module dma_table
  import top_pkg::*;
#(
    parameter  int DEPTH = DMA_TABLE_DEPTH,
    localparam int LW    = $clog2(DEPTH + 1)  // a level, 0 .. DEPTH
) (
    input  logic               clk,
    input  logic               rst_n,
    input  logic      [12:0]   max_bytes,    // 128 .. 4096, a power of two

    // registers
    input  logic      [  31:0] value_hi,     // [24] irq_disable, [23:0] length
    input  logic      [  31:0] value_lo,     // address [31:0]
    input  logic      [  31:0] addr_msb,     // address [63:32] (PLUS_DMA_ADDR64)
    input  logic               we_stb,       // table_we written: push
    input  logic               loop_prog_n,  // 0 Prog, 1 Loop
    input  logic               reset_stb,    // table_reset written with 1
    output logic      [  31:0] loop_status,  // [31:16] count, [15:0] index
    output logic      [LW-1:0] level,

    // the next piece of the head descriptor, to the engine
    output logic               pc_vld,
    input  logic               pc_rdy,
    output dma_addr_t          pc_addr,
    output logic      [9:0]    pc_words,     // 64-bit words, 1 .. max_bytes / 8
    output logic               pc_last,      // the descriptor's last piece
    output logic               pc_irq_dis,
    output logic               pc_first,     // the descriptor's first flag (loop status)

    // a descriptor done, in the order taken, with its first flag
    input  logic               retire,
    input  logic               retire_first
);

  localparam int AW = DMA_ADDR_W - 3;  // an address in 64-bit words

  // the slices with 32-bit addresses; with PLUS_DMA_ADDR64 addr is [60:0]
  // and the others sit 32 bits higher
  typedef struct packed {
    logic          first;    // [51]
    logic          irq_dis;  // [50]
    logic [20:0]   len;      // [49:29] 64-bit words
    logic [AW-1:0] addr;     // [28:0] address / 8
  } desc_t;

  // The table is a dma_fifo (CC_FIFO_40K with PLUS_CC_FIFO_HM): its head is the
  // descriptor being cut. A descriptor is 52 bits, 84 with 64-bit addresses:
  // then two CC_FIFO_40K side by side. Room for one more than DEPTH: Loop
  // mode puts back only what it takes, so the table holds DEPTH at most, and
  // a Loop push always fits. A Prog push waits for the FIFO: it is busy for a few clocks
  // after table_reset, and the driver's next table_we comes far later
  localparam int FW = $clog2(DEPTH + 1 + 3);

  desc_t          head;
  logic           head_vld;
  logic           push;
  logic           push_rdy;
  desc_t          wdata;
  logic           take;  // the head leaves: its last piece is taken
  logic  [FW-1:0] f_level;
  logic           loop_first;  // no retirement since the reset
  logic  [  15:0] idx;
  logic  [  15:0] lcnt;
  logic  [AW-1:0] we_addr;  // the address table_we pushes, / 8

  if (PLUS_DMA_ADDR64) begin : g_a64
    assign we_addr = {addr_msb, value_lo[31:3]};
  end
  else begin : g_a32
    logic  unused;  // address [63:32]: 32-bit addresses
    assign unused  = ^addr_msb;
    assign we_addr = value_lo[31:3];
  end

  assign level = f_level;  // every descriptor held, the head too
  assign take  = head_vld & pc_rdy & pc_last;

  // a push: the CSR one in Prog mode, the taken one back in Loop mode
  always_comb begin
    push  = 1'b0;
    wdata = head;
    if (loop_prog_n) begin
      push = take;
    end
    // a descriptor under one 64-bit word (0 to 7 bytes) is dropped (above)
    else if (we_stb && push_rdy && (level != LW'(DEPTH)) && (value_hi[23:3] != '0)) begin
      push          = 1'b1;
      wdata.addr    = we_addr;
      wdata.len     = value_hi[23:3];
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
      .out_rdy (take),
      .out_dat (head),
      .level   (f_level)
  );

  // ---- The head, in pieces ------------------------------------------------------
  // What the head has left after the pieces out, and its next address, in
  // registers: no subtraction ahead of pc_words and pc_last (#15)
  logic [   9:0] max_w;  // max_bytes in 64-bit words
  logic          fresh;  // no piece of the head is out yet
  logic [  20:0] left_q;
  logic [AW-1:0] addr_q;
  logic [  20:0] left;
  logic [AW-1:0] addr;

  assign max_w      = max_bytes[12:3];
  assign left       = fresh ? head.len  : left_q;
  assign addr       = fresh ? head.addr : addr_q;
  assign pc_vld     = head_vld;
  assign pc_addr    = {addr, 3'b000};
  assign pc_last    = (left <= 21'(max_w));
  assign pc_words   = pc_last ? 10'(left) : max_w;
  assign pc_irq_dis = head.irq_dis;
  assign pc_first   = head.first;

  always_ff @(posedge clk or negedge rst_n) begin
    if (!rst_n) begin
      fresh  <= 1'b1;
      left_q <= '0;
    end
    else if (reset_stb) begin
      fresh <= 1'b1;
    end
    else if (pc_vld && pc_rdy) begin
      fresh  <= pc_last;
      left_q <= left - 21'(max_w);
    end
  end

  always_ff @(posedge clk) begin
    if (pc_vld && pc_rdy) begin
      addr_q <= addr + AW'(max_w);
    end
  end

  assign loop_status = {lcnt, idx};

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

`ifndef SYNTHESIS
  always @(posedge clk or negedge rst_n) begin : a_push
    assert (!(rst_n && we_stb && !loop_prog_n && !push_rdy))
    else begin
      $error("dma_table: a descriptor pushed while the table resets: dropped");
    end
  end

  // the driver's rules above
  always @(posedge clk or negedge rst_n) begin : a_desc
    assert (!(rst_n && we_stb && !loop_prog_n
        && (value_hi[23:3] != '0) && ((value_hi[2:0] != 3'd0) || (value_lo[2:0] != 3'd0))))
    else begin
      $error("dma_table: a descriptor of %0d bytes at 0x%08h: 8-byte aligned, 8n bytes",
             value_hi[23:0], value_lo);
    end
  end

  always @(posedge clk or negedge rst_n) begin : a_4k
    assert (!(rst_n && pc_vld && pc_rdy && (13'(pc_addr[11:0]) +{pc_words, 3'b000} > 13'd4096)))
    else begin
      $error("dma_table: a piece of %0d bytes at 0x%08h crosses a 4 KB boundary (2.2.7)", {
             pc_words, 3'b000}, pc_addr);
    end
  end
`endif

endmodule : dma_table

// -----------------------------------------------------------------------------
// Project:     openCologne-PCIE
// Description: NLnet-sponsored open-source implementation
// Version:     1.0
// Date:        Dec 2, 2026
// -----------------------------------------------------------------------------
