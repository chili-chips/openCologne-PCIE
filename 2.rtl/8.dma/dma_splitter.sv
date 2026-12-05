// SPDX-FileCopyrightText: 2026 Chili.CHIPS
//
// SPDX-License-Identifier: BSD-3-Clause

//==========================================================================
// openCologne-PCIE * NLnet-sponsored open-source implementation
//--------------------------------------------------------------------------
// Description:
//   dma_splitter: a descriptor cut into requests of at most max_bytes, a
//   port of LitePCIe's LitePCIeDMADescriptorSplitter (frontend/dma.py,
//   BSD-2). The Writer cuts at Max_Payload_Size, the Reader at
//   Max_Read_Request_Size (at most its buffer, 512 bytes): both set by the
//   host in Device Control, read at run time.
//
//   The descriptor stays at the table's head while it is cut, and leaves it
//   with its last request. Each request: the address and length of its
//   piece, whether it is the descriptor's last, and the descriptor's
//   irq_disable and first flag.
//
//   Two rules are the driver's to keep, not checked in hardware (as in
//   LitePCIe); a_desc and a_4k say so in simulation:
//   - No request may cross a 4 KB boundary (Base 2.1, 2.2.7: "Requests must
//     not specify an Address/Length combination which causes a Memory Space
//     access to cross a 4-KB boundary", else a Malformed TLP). Pieces are
//     cut at max_bytes, a power of two up to 4 KB, from the descriptor's
//     address: they stay inside a page when that address is a multiple of
//     max_bytes. LitePCIe's driver gives page-aligned buffers.
//   - A descriptor's length must be a multiple of 8 bytes and not 0. The
//     engines move whole 64-bit words: a piece's Length in DWs is its bytes
//     / 4, so 0 bytes would become Length 0, which means 1024 DW (2.2.2),
//     and the Writer would wait for a last word that never comes. The
//     driver's buffers are DMA_BUFFER_SIZE bytes (8192, its config.h).
//==========================================================================

module dma_splitter (
    input  logic        clk,
    input  logic        rst_n,
    input  logic        clr,            // the table is reset: start again at offset 0
    input  logic [12:0] max_bytes,      // 128 .. 4096, a power of two

    // the descriptor at the table's head
    input  logic        desc_vld,
    output logic        desc_rdy,
    input  logic [31:0] desc_addr,
    input  logic [23:0] desc_len,
    input  logic        desc_irq_dis,
    input  logic        desc_first,

    // its requests
    output logic        req_vld,
    input  logic        req_rdy,
    output logic [31:0] req_addr,
    output logic [12:0] req_len,        // bytes, 1 .. max_bytes
    output logic        req_last,       // its last
    output logic        req_irq_dis,
    output logic        req_desc_first  // the descriptor's first flag (loop status)
);

  // What the descriptor has left after the pieces out, and its address, in
  // registers: no subtraction ahead of req_len and req_last (#15)
  logic        first;  // no piece of the descriptor is out yet
  logic [23:0] left_q;
  logic [31:0] addr_q;
  logic [23:0] left;

  assign left           = first ? desc_len : left_q;
  assign req_vld        = desc_vld;
  assign req_addr       = first ? desc_addr : addr_q;
  assign req_last       = (left <= 24'(max_bytes));
  assign req_len        = req_last ? 13'(left) : max_bytes;
  assign req_irq_dis    = desc_irq_dis;
  assign req_desc_first = desc_first;
  assign desc_rdy       = req_rdy & req_last;

  always_ff @(posedge clk or negedge rst_n) begin
    if (!rst_n) begin
      first  <= 1'b1;
      left_q <= '0;
    end
    else if (clr) begin
      first <= 1'b1;
    end
    else if (req_vld && req_rdy) begin
      first  <= req_last;
      left_q <= left - 24'(max_bytes);
    end
  end

  always_ff @(posedge clk) begin
    if (req_vld && req_rdy) begin
      addr_q <= req_addr + 32'(max_bytes);
    end
  end

`ifndef SYNTHESIS
  // the driver's rules above
  always @(posedge clk or negedge rst_n) begin : a_desc
    assert (!(rst_n && desc_vld && first
        && ((desc_len == '0) || (desc_len[2:0] != 3'd0) || (desc_addr[2:0] != 3'd0))))
    else begin
      $error("dma_splitter: a descriptor of %0d bytes at 0x%08h: 8-byte aligned, 8n bytes, n > 0",
             desc_len, desc_addr);
    end
  end

  always @(posedge clk or negedge rst_n) begin : a_4k
    assert (!(rst_n && req_vld && req_rdy && (13'(req_addr[11:0]) + req_len > 13'd4096)))
    else begin
      $error("dma_splitter: a request of %0d bytes at 0x%08h crosses a 4 KB boundary (2.2.7)",
             req_len, req_addr);
    end
  end
`endif

endmodule : dma_splitter

// -----------------------------------------------------------------------------
// Project:     openCologne-PCIE
// Description: NLnet-sponsored open-source implementation
// Version:     1.0
// Date:        Dec 2, 2026
// -----------------------------------------------------------------------------
