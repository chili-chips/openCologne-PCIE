// SPDX-FileCopyrightText: 2026 Chili.CHIPS
//
// SPDX-License-Identifier: BSD-3-Clause

//==========================================================================
// openCologne-PCIE * NLnet-sponsored open-source implementation
//--------------------------------------------------------------------------
// Description:
//   dma_reader: host memory to a stream, a port of LitePCIe's
//   LitePCIeDMAReader (frontend/dma.py, BSD-2).
//
//   - dma_table cuts the descriptor at its head into pieces of at most
//     MRRS (at most dma_tags' 512-byte buffer); each piece goes to dma_tags
//     as a read, with a note of what it is: the descriptor's last piece or
//     not, its irq_disable and first flag.
//   - dma_tags returns the data in request order. It goes out on the
//     stream, data only: LitePCIe's stream also marks a descriptor's first
//     and last beat, which nothing here uses (dma_writer ignores them).
//   - A failed read (dma_tags' error beat) stops the Reader, until it is
//     disabled: the buffer is neither retired nor reported done, the other
//     reads out are drained, and bus_errors (dma_csr) says why.
//   - When a descriptor's last read is done, the table retires it, and an
//     IRQ pulses unless irq_disable.
//   - LitePCIe's Reader keeps an 8 KB data FIFO and a credit check against
//     it. Here dma_tags gives each tag its own buffer, so a stalled stream
//     only holds the tags: nothing can overflow, and no FIFO is needed.
//   - Disable: no new read; the reads still out are drained, their data
//     dropped and nothing retired, before a new enable sends any. idle:
//     no read out (the driver reads it in reader_enable bit 1).
//==========================================================================

module dma_reader
  import top_pkg::*;
#(
    parameter  int TAGS   = DMA_TAGS,
    parameter  int MAX_DW = DMA_MAX_DW,
    localparam int CW     = $clog2(MAX_DW) + 1
) (
    input  logic               clk,
    input  logic               rst_n,
    input  logic               enable,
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

    // dma_tags
    output logic               req_vld,
    input  logic               req_rdy,
    output dma_addr_t          req_addr,
    output logic      [CW-1:0] req_dw,
    input  logic               t_vld,
    output logic               t_rdy,
    input  logic      [  63:0] t_dat,
    input  logic               t_last,
    input  logic               t_err,

    // the stream out
    output logic               src_vld,
    input  logic               src_rdy,
    output logic      [63:0]   src_dat
);

  localparam int MW = $clog2(TAGS + 1);


  // what each read out is, in request order
  typedef struct packed {
    logic last;        // [2]   the descriptor's last piece
    logic irq_dis;     // [1]
    logic desc_first;  // [0]   the descriptor's first flag, for the loop status
  } meta_t;

  meta_t                    meta                            [TAGS];
  logic  [          MW-1:0] m_cnt;
  logic  [$clog2(TAGS)-1:0] m_wp;
  logic  [$clog2(TAGS)-1:0] m_rp;
  meta_t                    m;  // the oldest read's
  logic                     draining;
  logic                     halt;  // a read failed
  logic                     drop;  // the data is not wanted
  logic                     fail;  // ... this clock
  logic                     go;  // reads may go out
  logic                     issue;
  logic                     take;  // a beat from dma_tags
  logic                     done;  // a read's last beat

  assign drop         = draining | halt;
  assign go           = enable & ~drop;
  assign req_vld      = pc_vld & go & (m_cnt != MW'(TAGS));
  assign req_addr     = pc_addr;
  assign req_dw       = CW'({pc_words, 1'b0});
  assign pc_rdy       = req_rdy & go & (m_cnt != MW'(TAGS));
  assign issue        = pc_vld & pc_rdy;

  assign m            = meta[m_rp];
  assign src_vld      = t_vld & ~drop & ~t_err;
  assign src_dat      = t_dat;
  assign t_rdy        = drop | t_err | src_rdy;
  assign take         = t_vld & t_rdy;
  assign done         = take & t_last;

  assign fail         = take & t_err & ~drop;
  assign retire       = done & ~drop & ~t_err & m.last;
  assign retire_first = m.desc_first;
  assign irq          = retire & ~m.irq_dis;
  assign idle         = (m_cnt == '0);

  always_ff @(posedge clk or negedge rst_n) begin
    if (!rst_n) begin
      m_cnt    <= '0;
      m_wp     <= '0;
      m_rp     <= '0;
      draining <= 1'b0;
      halt     <= 1'b0;
      for (int i = 0; i < TAGS; i++) begin
        meta[i] <= '0;
      end
    end
    else begin
      if (issue) begin
        meta[m_wp] <= '{last: pc_last, irq_dis: pc_irq_dis, desc_first: pc_first};
        m_wp       <= m_wp + 1'b1;
      end
      if (done) begin
        m_rp <= m_rp + 1'b1;
      end
      m_cnt <= m_cnt + MW'(issue) - MW'(done);
      halt  <= enable & (halt | fail);
      // drain the reads out when disabled; done when none is left. After a
      // failed read halt drops them
      if (!enable && (m_cnt != '0)) begin
        draining <= 1'b1;
      end
      else if (m_cnt == MW'(done)) begin
        draining <= 1'b0;
      end
    end
  end

endmodule : dma_reader

// -----------------------------------------------------------------------------
// Project:     openCologne-PCIE
// Description: NLnet-sponsored open-source implementation
// Version:     1.0
// Date:        Dec 2, 2026
// -----------------------------------------------------------------------------
