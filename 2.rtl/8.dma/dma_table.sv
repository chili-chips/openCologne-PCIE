// SPDX-FileCopyrightText: 2026 Chili.CHIPS
//
// SPDX-License-Identifier: BSD-3-Clause

//==========================================================================
// openCologne-PCIE * NLnet-sponsored open-source implementation
//--------------------------------------------------------------------------
// Description:
//   dma_table: one DMA engine's descriptor table. A port of LitePCIe's
//   LitePCIeDMAScatterGather and LitePCIeDMADescriptorSplitter
//   (frontend/dma.py, BSD-2). Registers as its driver writes them:
//   writer_table_* at 0x04-0x1C of the DMA bank, the reader's at 0x24-0x3C.
//
//   Descriptor: address (DMA_ADDR_W bits), length in bytes (24 bits),
//   irq_disable and first. The driver's last_disable (value_hi[25]) is not
//   kept: the stream has no last (dma_writer).
//
//   Prog mode (loop_prog_n 0): a write to table_we pushes {value_lo,
//   value_hi}. A push into an empty table is the first. A push into a full
//   table is lost, as in LitePCIe.
//
//   Loop mode (loop_prog_n 1): each descriptor the engine takes goes back in
//   at the end, first flag kept. So the engine runs the ring for ever.
//
//   Pieces: the head goes to the engine in pieces of at most max_bytes (the
//   Writer's MPS or the Reader's MRRS, as dma_top clamps them), each with
//   its address, length and a last flag. The head leaves with its last
//   piece. Addresses count over all bits kept (32, or 60 with 64-bit
//   addresses): a descriptor may cross 4 GB.
//
//   Loop status: updated when the engine retires a descriptor.
//   - Loop mode, first descriptor: index 0 and count + 1 (not on the first
//     retirement after a reset).
//   - Otherwise: index + 1, and count + 1 when index wraps.
//   count * ring size + index is then the rank of the last buffer done.
//
//   table_reset: writing 1 empties the table and clears the loop status. The
//   next piece starts at the head's offset 0.
//
//   The driver's rules, not checked in hardware (as in LitePCIe); a_desc and
//   a_4k flag them in simulation:
//   - No request may cross a 4 KB boundary (Base 2.1, 2.2.7). Pieces are cut
//     at max_bytes from the descriptor's address, so they stay inside a page
//     when that address is a multiple of max_bytes. The driver's buffers are
//     page-aligned.
//   - A descriptor's address and length are multiples of 8 bytes. The
//     engines move whole 64-bit words, so the table keeps both in words.
//     Bytes past the last whole word are not moved.
//   Checked in hardware: a descriptor of 0 to 7 bytes (no whole word) is
//   dropped at its push: never done, no IRQ. As 0 words it would make a
//   piece of Length 0, which means 1024 DW (2.2.2): a Malformed MemWr and a
//   Writer waiting for ever.
//==========================================================================

module dma_table
  import top_pkg::*;
  import dma_pkg::*;
#(
    parameter  int DEPTH = DMA_TABLE_DEPTH,
    localparam int LW    = $clog2(DEPTH + 1)  // a level, 0 .. DEPTH
) (
    input  logic                   clk,
    input  logic                   rst_n,
    input  logic          [12:0]   max_bytes,    // 128 .. 4096, a power of two

    // registers: a channel's (dma_csr); enable is the engine's
    input  dma_chan_ctl_t          ctl,
    output logic          [  31:0] loop_status,  // [31:16] count, [15:0] index
    output logic          [LW-1:0] level,

    // the next piece of the head descriptor, to the engine (dma_piece_t)
    axis_if.master                 m_axis_pc,

    // a descriptor done, in the order taken, with its first flag
    input  logic                   retire,
    input  logic                   retire_first
);

  // An address in 64-bit words: 29 bits, or 57 with PLUS_DMA_ADDR64. 57 word
  // bits are 60-bit byte addresses, 1 EiB. Hosts use far less: CPUs and
  // IOMMUs stop at 52 bits, a CM5's RAM ends below 2^37. LitePCIe's driver
  // passes the dma_addr_t as it is. So a descriptor is 80 bits, one
  // CC_FIFO_40K. Address [63:60] is 0.
  localparam int AW = DMA_ADDR_W - 3 - 4 * PLUS_DMA_ADDR64;

  // the slices with 32-bit addresses. With PLUS_DMA_ADDR64, addr is [56:0]
  // and the others sit 28 bits higher.
  typedef struct packed {
    logic          first;    // [51]
    logic          irq_dis;  // [50]
    logic [20:0]   len;      // [49:29] 64-bit words
    logic [AW-1:0] addr;     // [28:0] address / 8
  } desc_t;

  // The table is a dma_fifo, and the descriptor being cut (cur) leaves it
  // into registers. 52 bits, or 80 with 64-bit addresses.
  // Room for DEPTH + 1: Prog pushes stop at DEPTH, and Loop mode puts back
  // only what it takes, so a Loop push always fits.
  // A push waits in wq, on f_in, until the FIFO takes it (AXI-Stream: tvalid
  // does not wait for tready). It waits while the FIFO is not ready
  // (CC_FIFO_40K: a few clocks after table_reset). A second Prog push then is
  // dropped (a_push); the driver's next table_we comes far later.
  localparam int FW = $clog2(DEPTH + 1 + 3);

  desc_t               head;  // the FIFO's: the next descriptor
  logic                head_vld;
  desc_t               cur;  // the descriptor being cut
  logic                loaded;  // cur, left and addr hold it
  logic                load;  // the head moves into them
  logic                push;
  desc_t               wdata;
  desc_t               wq;  // the push on f_in, until the FIFO takes it
  logic                wq_vld;
  logic                wq_free;  // wq takes a push in this clock
  logic                take;  // cur is done: its last piece is taken
  logic       [FW-1:0] f_level;
  logic                loop_first;  // no retirement since the reset
  logic       [  15:0] idx;
  logic       [  15:0] lcnt;
  logic       [AW-1:0] we_addr;  // the address table_we pushes, / 8
  dma_piece_t          pc;  // the next piece of cur, on m_axis_pc
  logic       [AW-1:0] addr;  // the next piece's address, / 8

  logic                unused;  // ctl.enable: the engine's. Address [63:32]: 64-bit only

  assign unused = ^{ctl.enable, ctl.addr_msb};

  if (PLUS_DMA_ADDR64) begin : g_a64
    assign we_addr = {ctl.addr_msb[27:0], ctl.value_lo[31:3]};  // [63:60]: a_msb
    assign pc.addr = {4'd0, addr, 3'b000};
  end
  else begin : g_a32
    assign we_addr = ctl.value_lo[31:3];
    assign pc.addr = {addr, 3'b000};
  end

  // every descriptor held, wq and cur too: at most DEPTH
  assign level = LW'(f_level + FW'(wq_vld) + FW'(loaded));
  assign take  = m_axis_pc.tvalid & m_axis_pc.tready & pc.last;
  // as cur is done, so the next one follows in the next clock
  assign load  = head_vld & (~loaded | take);

  // a push: the CSR one in Prog mode, the taken one back in Loop mode
  always_comb begin
    push  = 1'b0;
    wdata = cur;
    if (ctl.loop_prog_n) begin
      push = take;
    end
    // a descriptor under one 64-bit word (0 to 7 bytes) is dropped (above)
    else if (ctl.we_stb && wq_free && (level != LW'(DEPTH)) && (ctl.value_hi[23:3] != '0)) begin
      push          = 1'b1;
      wdata.addr    = we_addr;
      wdata.len     = ctl.value_hi[23:3];
      wdata.irq_dis = ctl.value_hi[24];
      wdata.first   = (level == '0);
    end
  end

  // the FIFO's streams: a descriptor a beat, desc_t in tdata
  axis_if #(
      .DATA_W ($bits(desc_t)),
      .USER_W (1)
  ) f_in ();
  axis_if #(
      .DATA_W ($bits(desc_t)),
      .USER_W (1)
  ) f_out ();

  assign f_in.tvalid  = wq_vld;
  assign f_in.tdata   = wq;
  assign f_in.tkeep   = '1;
  assign f_in.tuser   = '0;
  assign f_in.tlast   = 1'b1;
  assign wq_free      = ~wq_vld | f_in.tready;
  assign head_vld     = f_out.tvalid;
  assign head         = desc_t'(f_out.tdata);
  assign f_out.tready = load;

  logic  unused_last;  // a descriptor a beat: tlast is not read
  assign unused_last = f_out.tlast;

  // wq: a push, held until the FIFO takes it
  always_ff @(posedge clk or negedge rst_n) begin
    if (!rst_n) begin
      wq_vld <= 1'b0;
    end
    else if (ctl.reset_stb) begin
      wq_vld <= 1'b0;
    end
    else begin
      wq_vld <= push | (wq_vld & ~f_in.tready);
    end
  end

  always_ff @(posedge clk) begin
    if (push) begin
      wq <= wdata;
    end
  end

  dma_fifo #(
      .W     ($bits(desc_t)),
      .DEPTH (DEPTH + 1)
  ) u_fifo (
      .clk    (clk),
      .rst_n  (rst_n),
      .clr    (ctl.reset_stb),
      .s_axis (f_in),
      .m_axis (f_out),
      .level  (f_level)
  );

  // ---- cur, in pieces -------------------------------------------------------------
  // What cur has left, and its next address, are in registers: no
  // subtraction ahead of the piece's words and last (#15), no mux after the
  // FIFO's slow output. Into an empty table, a descriptor's first piece
  // comes a clock after it is in the FIFO's output.
  logic [ 9:0] max_w;  // max_bytes in 64-bit words
  logic [20:0] left;

  assign max_w            = max_bytes[12:3];
  assign pc.last          = (left <= 21'(max_w));
  assign pc.words         = pc.last ? 10'(left) : max_w;
  assign pc.irq_dis       = cur.irq_dis;
  assign pc.first         = cur.first;

  // a piece a beat: no tkeep, tuser or tlast
  assign m_axis_pc.tvalid = loaded;
  assign m_axis_pc.tdata  = DMA_PIECE_W'(pc);
  assign m_axis_pc.tkeep  = '1;
  assign m_axis_pc.tuser  = '0;
  assign m_axis_pc.tlast  = 1'b1;

  always_ff @(posedge clk or negedge rst_n) begin
    if (!rst_n) begin
      loaded <= 1'b0;
      left   <= '0;
    end
    else if (ctl.reset_stb) begin
      loaded <= 1'b0;
    end
    else if (load) begin
      loaded <= 1'b1;
      left   <= head.len;
    end
    else if (m_axis_pc.tvalid && m_axis_pc.tready) begin
      loaded <= ~pc.last;
      left   <= left - 21'(max_w);
    end
  end

  always_ff @(posedge clk) begin
    if (load) begin
      cur  <= head;
      addr <= head.addr;
    end
    else if (m_axis_pc.tvalid && m_axis_pc.tready) begin
      addr <= addr + AW'(max_w);
    end
  end

  assign loop_status = {lcnt, idx};

  always_ff @(posedge clk or negedge rst_n) begin
    if (!rst_n) begin
      loop_first <= 1'b1;
      idx        <= '0;
      lcnt       <= '0;
    end
    else if (ctl.reset_stb) begin
      loop_first <= 1'b1;
      idx        <= '0;
      lcnt       <= '0;
    end
    else if (retire) begin
      loop_first <= 1'b0;
      if (ctl.loop_prog_n && retire_first) begin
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
    assert (!(rst_n && ctl.we_stb && !ctl.loop_prog_n && (ctl.reset_stb || !wq_free)))
    else begin
      $error("dma_table: a descriptor pushed while the table resets: dropped");
    end
  end

  // Loop mode: the FIFO is never full, nor resetting
  always @(posedge clk or negedge rst_n) begin : a_wq
    assert (!(rst_n && ctl.loop_prog_n && push && !ctl.reset_stb && !wq_free))
    else begin
      $error("dma_table: a descriptor put back while the last one waits: lost");
    end
  end

  // 64-bit addresses: the table keeps 60 bits (AW)
  always @(posedge clk or negedge rst_n) begin : a_msb
    assert (!(rst_n && PLUS_DMA_ADDR64 && ctl.we_stb && !ctl.loop_prog_n
        && (ctl.addr_msb[31:28] != 4'd0)))
    else begin
      $error("dma_table: a descriptor at address [63:32] 0x%08h: [63:60] not 0, lost",
             ctl.addr_msb);
    end
  end

  // the driver's rules above
  always @(posedge clk or negedge rst_n) begin : a_desc
    assert (!(rst_n && ctl.we_stb && !ctl.loop_prog_n
        && (ctl.value_hi[23:3] != '0)
        && ((ctl.value_hi[2:0] != 3'd0) || (ctl.value_lo[2:0] != 3'd0))))
    else begin
      $error("dma_table: a descriptor of %0d bytes at 0x%08h: 8-byte aligned, 8n bytes",
             ctl.value_hi[23:0], ctl.value_lo);
    end
  end

  always @(posedge clk or negedge rst_n) begin : a_4k
    assert (!(rst_n && m_axis_pc.tvalid && m_axis_pc.tready
        && (13'(pc.addr[11:0]) + {pc.words, 3'b000} > 13'd4096)))
    else begin
      $error("dma_table: a piece of %0d bytes at 0x%08h crosses a 4 KB boundary (2.2.7)", {
             pc.words, 3'b000}, pc.addr);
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
