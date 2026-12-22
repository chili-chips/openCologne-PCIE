// SPDX-FileCopyrightText: 2026 Chili.CHIPS
//
// SPDX-License-Identifier: BSD-3-Clause

//==========================================================================
// openCologne-PCIE * NLnet-sponsored open-source implementation
//--------------------------------------------------------------------------
// Description:
//   dma_pkg: the words on the DMA's inner streams, between its blocks in
//   dma_top, and each channel's registers.
//
//   Streams: axis_if, a struct in tdata. The source casts it in, the sink
//   casts it out; tkeep, tuser and tlast are constants.
//
//   Host addresses: dma_addr_t (top_pkg), 32 or 64 bits, so each address
//   is the top member of a struct; the bit positions are for 32 bits.
//==========================================================================

package dma_pkg;
  import top_pkg::*;  // DMA_MAX_DW, dma_addr_t, dma_level_t
  import tl_pkg::*;  // tlp_tag_t

  // a stream word: host byte A+k is in [8k+7:8k]
  typedef logic [63:0] dma_word_t;

  // a request's DWs, 0 .. DMA_MAX_DW
  typedef logic [$clog2(DMA_MAX_DW):0] dma_dw_t;

  // the next piece of a descriptor, dma_table to the Reader or Writer
  typedef struct packed {
    dma_addr_t  addr;     // [44:13] (32-bit addresses)
    logic [9:0] words;    // [12:3] 64-bit words, 1 .. max_bytes / 8
    logic       last;     // [2]    the descriptor's last piece
    logic       irq_dis;  // [1]
    logic       first;    // [0]    the descriptor's first flag (loop status)
  } dma_piece_t;

  // a read for dma_tags, or a MemWr for dma_tx: 2 .. DMA_MAX_DW DWs, even
  typedef struct packed {
    dma_addr_t addr;  // [39:8] (32-bit addresses)
    dma_dw_t   dw;    // [7:0]
  } dma_req_t;

  // an MRd to send, dma_tags to dma_tx
  typedef struct packed {
    dma_addr_t addr;  // [47:16] (32-bit addresses)
    dma_dw_t   dw;    // [15:8]
    tlp_tag_t  tag;   // [7:0]
  } dma_mrd_t;

  // read data from dma_tags, in request order
  typedef struct packed {
    logic      last;  // [65]   the request's last beat
    logic      err;   // [64]   the request failed: no data in this beat
    dma_word_t dat;   // [63:0]
  } dma_rd_dat_t;

  // axis_if tdata widths: each struct rounded up to whole bytes (its tkeep)
  function automatic int dma_axis_w(input int bits);
    return (bits + 7) / 8 * 8;
  endfunction

  localparam int DMA_PIECE_W = dma_axis_w($bits(dma_piece_t));   // 48; 80 with 64-bit addresses
  localparam int DMA_REQ_W   = dma_axis_w($bits(dma_req_t));
  localparam int DMA_MRD_W   = dma_axis_w($bits(dma_mrd_t));
  localparam int DMA_RD_W    = dma_axis_w($bits(dma_rd_dat_t));  // 72
  localparam int DMA_WORD_W  = $bits(dma_word_t);

  // ---- A channel's registers (dma_csr, pcie_dma0) ---------------------------------

  // dma_csr to the channel's table and engine
  typedef struct packed {
    logic [31:0] value_hi;     // [99:68] [24] irq_disable, [23:0] length
    logic [31:0] value_lo;     // [67:36] address [31:0]
    logic [31:0] addr_msb;     // [35:4] table_we: address [63:32] (PLUS_DMA_ADDR64)
    logic        we_stb;       // [3]    table_we written: push
    logic        loop_prog_n;  // [2]    0 Prog, 1 Loop
    logic        reset_stb;    // [1]    table_reset written with 1
    logic        enable;       // [0]
  } dma_chan_ctl_t;

  // ... and what they show back
  typedef struct packed {
    logic [31:0] loop_status;  // [41:10] [31:16] count, [15:0] index
    dma_level_t  level;        // [9:1]
    logic        idle;         // [0]    no read or MemWr under way
  } dma_chan_sta_t;

endpackage : dma_pkg

// -----------------------------------------------------------------------------
// Project:     openCologne-PCIE
// Description: NLnet-sponsored open-source implementation
// Version:     1.0
// Date:        Dec 21, 2026
// -----------------------------------------------------------------------------
