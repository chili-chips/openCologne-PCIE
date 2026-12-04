// SPDX-FileCopyrightText: 2026 Chili.CHIPS
//
// SPDX-License-Identifier: BSD-3-Clause

//==========================================================================
// openCologne-PCIE * NLnet-sponsored open-source implementation
//--------------------------------------------------------------------------
//                   Copyright (C) 2026 Chili.CHIPS
//
// Redistribution and use in source and binary forms, with or without
// modification, are permitted provided that the following conditions
// are met:
//
// 1. Redistributions of source code must retain the above copyright
// notice, this list of conditions and the following disclaimer.
//
// 2. Redistributions in binary form must reproduce the above copyright
// notice, this list of conditions and the following disclaimer in the
// documentation and/or other materials provided with the distribution.
//
// 3. Neither the name of the copyright holder nor the names of its
// contributors may be used to endorse or promote products derived
// from this software without specific prior written permission.
//
// THIS SOFTWARE IS PROVIDED BY THE COPYRIGHT HOLDERS AND CONTRIBUTORS "AS
// IS" AND ANY EXPRESS OR IMPLIED WARRANTIES, INCLUDING, BUT NOT LIMITED
// TO, THE IMPLIED WARRANTIES OF MERCHANTABILITY AND FITNESS FOR A
// PARTICULAR PURPOSE ARE DISCLAIMED. IN NO EVENT SHALL THE COPYRIGHT
// HOLDER OR CONTRIBUTORS BE LIABLE FOR ANY DIRECT, INDIRECT, INCIDENTAL,
// SPECIAL, EXEMPLARY, OR CONSEQUENTIAL DAMAGES (INCLUDING, BUT NOT
// LIMITED TO, PROCUREMENT OF SUBSTITUTE GOODS OR SERVICES; LOSS OF USE,
// DATA, OR PROFITS; OR BUSINESS INTERRUPTION) HOWEVER CAUSED AND ON ANY
// THEORY OF LIABILITY, WHETHER IN CONTRACT, STRICT LIABILITY, OR TORT
// (INCLUDING NEGLIGENCE OR OTHERWISE) ARISING IN ANY WAY OUT OF THE USE
// OF THIS SOFTWARE, EVEN IF ADVISED OF THE POSSIBILITY OF SUCH DAMAGE.
//
//              https://opensource.org/license/bsd-3-clause
//--------------------------------------------------------------------------
// Description:
//   dma_reader: host memory to a stream, a port of LitePCIe's
//   LitePCIeDMAReader (frontend/dma.py, BSD-2).
//
//   - The descriptor at the table's head is cut at max_bytes (MRRS, at
//     most dma_tags' 512-byte buffer); each piece goes to dma_tags as a
//     read, with a note of what it is: the descriptor's last piece or not,
//     its first, its flags.
//   - dma_tags returns the data in request order. It goes out on the
//     stream: first on a descriptor's first beat, last on its last unless
//     last_disable.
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

module dma_reader #(
    parameter  int TAGS   = 4,
    parameter  int MAX_DW = 128,
    localparam int CW     = $clog2(MAX_DW) + 1
) (
    input  logic          clk,
    input  logic          rst_n,
    input  logic          enable,
    input  logic          clr,            // table reset
    input  logic [12:0]   max_bytes,      // MRRS, at most MAX_DW * 4
    output logic          idle,

    // the descriptor at the table's head
    input  logic          desc_vld,
    output logic          desc_rdy,
    input  logic [31:0]   desc_addr,
    input  logic [23:0]   desc_len,
    input  logic          desc_irq_dis,
    input  logic          desc_last_dis,
    input  logic          desc_first,
    output logic          retire,
    output logic          retire_first,
    output logic          irq,

    // dma_tags
    output logic          req_vld,
    input  logic          req_rdy,
    output logic [  31:0] req_addr,
    output logic [CW-1:0] req_dw,
    input  logic          t_vld,
    output logic          t_rdy,
    input  logic [  63:0] t_dat,
    input  logic          t_last,
    input  logic          t_err,

    // the stream out
    output logic          src_vld,
    input  logic          src_rdy,
    output logic [63:0]   src_dat,
    output logic          src_first,
    output logic          src_last
);

  localparam int MW = $clog2(TAGS + 1);

  logic        s_vld;
  logic        s_rdy;
  logic [31:0] s_addr;
  logic [12:0] s_len;
  logic        s_first;
  logic        s_last;
  logic        s_irq_dis;
  logic        s_last_dis;
  logic        s_desc_first;

  dma_splitter u_split (
      .clk            (clk),
      .rst_n          (rst_n),
      .clr            (clr),
      .max_bytes      (max_bytes),
      .desc_vld       (desc_vld),
      .desc_rdy       (desc_rdy),
      .desc_addr      (desc_addr),
      .desc_len       (desc_len),
      .desc_irq_dis   (desc_irq_dis),
      .desc_last_dis  (desc_last_dis),
      .desc_first     (desc_first),
      .req_vld        (s_vld),
      .req_rdy        (s_rdy),
      .req_addr       (s_addr),
      .req_len        (s_len),
      .req_first      (s_first),
      .req_last       (s_last),
      .req_irq_dis    (s_irq_dis),
      .req_last_dis   (s_last_dis),
      .req_desc_first (s_desc_first)
  );

  // what each read out is, in request order
  typedef struct packed {
    logic first;       // [4]   the descriptor's first piece
    logic last;        // [3]   its last piece
    logic irq_dis;     // [2]
    logic last_dis;    // [1]
    logic desc_first;  // [0]   the descriptor's first flag, for the loop status
  } meta_t;

  meta_t                    meta                                      [TAGS];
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
  logic                     beat0;  // the next beat is a read's first
  logic                     take;  // a beat from dma_tags
  logic                     done;  // a read's last beat

  assign drop         = draining | halt;
  assign go           = enable & ~drop;
  assign req_vld      = s_vld & go & (m_cnt != MW'(TAGS));
  assign req_addr     = s_addr;
  assign req_dw       = CW'(s_len >> 2);
  assign s_rdy        = req_rdy & go & (m_cnt != MW'(TAGS));
  assign issue        = s_vld & s_rdy;

  assign m            = meta[m_rp];
  assign src_vld      = t_vld & ~drop & ~t_err;
  assign src_dat      = t_dat;
  assign src_first    = beat0 & m.first;
  assign src_last     = t_last & m.last & ~m.last_dis;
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
      beat0    <= 1'b1;
      for (int i = 0; i < TAGS; i++) begin
        meta[i] <= '0;
      end
    end
    else begin
      if (issue) begin
        meta[m_wp] <= '{
            first: s_first,
            last: s_last,
            irq_dis: s_irq_dis,
            last_dis: s_last_dis,
            desc_first: s_desc_first
        };
        m_wp <= m_wp + 1'b1;
      end
      if (done) begin
        m_rp <= m_rp + 1'b1;
      end
      m_cnt <= m_cnt + MW'(issue) - MW'(done);
      if (take) begin
        beat0 <= t_last;
      end
      halt <= enable & (halt | fail);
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

endmodule

// -----------------------------------------------------------------------------
// Project:     openCologne-PCIE
// Description: NLnet-sponsored open-source implementation
// Version:     1.0
// Date:        Dec 2, 2026
// -----------------------------------------------------------------------------
