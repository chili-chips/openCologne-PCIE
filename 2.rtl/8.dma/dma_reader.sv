// SPDX-FileCopyrightText: 2026 Chili.CHIPS
//
// SPDX-License-Identifier: BSD-3-Clause

//==========================================================================
// openCologne-PCIE * NLnet-sponsored open-source implementation
//--------------------------------------------------------------------------
// Description:
//   dma_reader: host memory to a stream. A port of LitePCIe's
//   LitePCIeDMAReader (frontend/dma.py, BSD-2).
//
//   Reads: each piece from dma_table (at most MRRS) goes to dma_tags as a
//   read, with a note: last piece or not, irq_disable, first flag.
//
//   Data: from dma_tags in request order, out on the stream, data only (no
//   first/last beat marks: dma_writer).
//
//   No FIFO: LitePCIe's Reader keeps an 8 KB data FIFO and a credit check.
//   Here each tag has its own buffer in dma_tags; a stalled stream only
//   holds the tags, so nothing can overflow.
//
//   Done: after a descriptor's last read, the table retires it. An IRQ
//   pulses unless irq_disable.
//
//   Errors: a failed read (dma_tags' error beat) stops the Reader until it
//   is disabled: no retirement, no IRQ. The other reads out are drained;
//   bus_errors (dma_csr) says why.
//
//   Disable: no new read. The reads still out are drained before a new
//   enable sends any; their data is dropped and nothing retired.
//   idle: no read out (the driver reads it in reader_enable bit 1).
//==========================================================================

module dma_reader
  import top_pkg::*;
  import dma_pkg::*;
#(
    parameter int TAGS = DMA_TAGS
) (
    input  logic   clk,
    input  logic   rst_n,
    input  logic   enable,
    output logic   idle,

    // the next piece of the table's head (dma_table: dma_piece_t)
    axis_if.slave  s_axis_pc,
    output logic   retire,
    output logic   retire_first,
    output logic   irq,

    // dma_tags: reads out (dma_req_t), their data back (dma_rd_dat_t)
    axis_if.master m_axis_req,
    axis_if.slave  s_axis_rd,

    // the stream out (dma_word_t)
    axis_if.master m_axis_dma
);

  localparam int MW = $clog2(TAGS + 1);

  // the streams' words
  dma_piece_t  pc;
  dma_rd_dat_t rd;
  dma_req_t    req;

  assign pc               = dma_piece_t'(s_axis_pc.tdata);
  assign rd               = dma_rd_dat_t'(s_axis_rd.tdata);

  // a word a beat: no tkeep, tuser or tlast
  assign m_axis_req.tdata = DMA_REQ_W'(req);
  assign m_axis_req.tkeep = '1;
  assign m_axis_req.tuser = '0;
  assign m_axis_req.tlast = 1'b1;
  assign m_axis_dma.tkeep = '1;
  assign m_axis_dma.tuser = '0;
  assign m_axis_dma.tlast = 1'b1;

  logic  unused_pad;  // rd_dat's padding to whole bytes (dma_axis_w)
  assign unused_pad = ^s_axis_rd.tdata[DMA_RD_W-1:$bits(dma_rd_dat_t)];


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

  assign drop              = draining | halt;
  assign go                = enable & ~drop;
  assign m_axis_req.tvalid = s_axis_pc.tvalid & go & (m_cnt != MW'(TAGS));
  assign req.addr          = pc.addr;
  assign req.dw            = dma_dw_t'({pc.words, 1'b0});
  assign s_axis_pc.tready  = m_axis_req.tready & go & (m_cnt != MW'(TAGS));
  assign issue             = s_axis_pc.tvalid & s_axis_pc.tready;

  assign m                 = meta[m_rp];
  assign m_axis_dma.tvalid = s_axis_rd.tvalid & ~drop & ~rd.err;
  assign m_axis_dma.tdata  = rd.dat;
  assign s_axis_rd.tready  = drop | rd.err | m_axis_dma.tready;
  assign take              = s_axis_rd.tvalid & s_axis_rd.tready;
  assign done              = take & rd.last;

  assign fail              = take & rd.err & ~drop;
  assign retire            = done & ~drop & ~rd.err & m.last;
  assign retire_first      = m.desc_first;
  assign irq               = retire & ~m.irq_dis;
  assign idle              = (m_cnt == '0);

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
        meta[m_wp] <= '{last: pc.last, irq_dis: pc.irq_dis, desc_first: pc.first};
        m_wp       <= m_wp + 1'b1;
      end
      if (done) begin
        m_rp <= m_rp + 1'b1;
      end
      m_cnt <= m_cnt + MW'(issue) - MW'(done);
      halt  <= enable & (halt | fail);
      // disabled: drain the reads out (after a failed read, halt drops them)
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
