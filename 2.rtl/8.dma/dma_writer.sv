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
//   dma_writer: a stream to host memory, a port of LitePCIe's
//   LitePCIeDMAWriter (frontend/dma.py, BSD-2).
//
//   - The stream fills a FIFO (FIFO_DEPTH 64-bit words, LitePCIe's 4 x 512
//     bytes). The descriptor at the table's head is cut at max_bytes
//     (Max_Payload_Size); a piece goes out as one MemWr (dma_tx) once the
//     FIFO holds all its data, so the MemWr never waits in the middle.
//   - When a descriptor's last MemWr has sent its last beat, the table
//     retires it, and an IRQ pulses unless irq_disable. The MemWr is then
//     in the TL's queue, ahead of any MSI the IRQ brings.
//   - Disabled: the stream is taken and dropped, the FIFO kept empty. A
//     MemWr already under way ends first: dma_tx holds the Tx side until
//     its last beat. idle: no MemWr under way (the driver reads it in
//     writer_enable bit 1).
//   - The stream's last (LitePCIe's early end of a descriptor, with
//     last_disable 0) is not used: the driver always sets last_disable.
//==========================================================================

module dma_writer #(
    parameter  int FIFO_DEPTH = 256,
    parameter  int MAX_DW     = 128,
    localparam int CW         = $clog2(MAX_DW) + 1
) (
    input  logic          clk,
    input  logic          rst_n,
    input  logic          enable,
    input  logic          clr,            // table reset
    input  logic [12:0]   max_bytes,      // MPS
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

    // the stream in
    input  logic          snk_vld,
    output logic          snk_rdy,
    input  logic [63:0]   snk_dat,

    // dma_tx
    output logic          wr_vld,
    input  logic          wr_rdy,
    output logic [  31:0] wr_addr,
    output logic [CW-1:0] wr_dw,
    output logic          wd_vld,
    input  logic          wd_rdy,
    output logic [  63:0] wd_dat
);

  localparam int LW = $clog2(FIFO_DEPTH + 3);

  logic        s_vld;
  logic        s_rdy;
  logic [31:0] s_addr;
  logic [12:0] s_len;
  logic        s_last;
  logic        s_irq_dis;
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
      .req_first      (  /*LINT:OK*/),  // the stream's first and last: not used (see above)
      .req_last       (s_last),
      .req_irq_dis    (s_irq_dis),
      .req_last_dis   (  /*LINT:OK*/),
      .req_desc_first (s_desc_first)
  );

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
  logic [12:0] words;  // the piece's 64-bit words
  logic [12:0] left;  // its words still to send
  logic beat;

  // The piece under way, held from its start: a table reset (the driver's
  // stop) changes what the table and splitter show, not this MemWr
  logic [31:0] c_addr;
  logic [12:0] c_len;
  logic c_last;
  logic c_irq_dis;
  logic c_desc_first;
  logic c_gone;  // the table was reset under it: it neither advances the splitter nor retires

  assign f_clr = ~enable & (st == W_IDLE);
  assign words = s_len >> 3;
  assign wr_vld = (st == W_CMD);
  assign wr_addr = c_addr;
  assign wr_dw = CW'(c_len >> 2);
  assign wd_vld = (st == W_DATA) & f_out_vld;
  assign f_out_rdy = (st == W_DATA) & wd_rdy;
  assign beat = wd_vld & wd_rdy;
  assign s_rdy = beat & (left == 13'd1) & ~c_gone & ~clr;  // the piece's last beat: the next one
  assign retire = s_rdy & c_last;
  assign retire_first = c_desc_first;
  assign irq = retire & ~c_irq_dis;
  assign idle = (st == W_IDLE);

  always_ff @(posedge clk or negedge rst_n) begin
    if (!rst_n) begin
      st           <= W_IDLE;
      left         <= '0;
      c_addr       <= '0;
      c_len        <= '0;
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
          if (enable && s_vld && !clr && (13'(f_level) >= words)) begin
            st           <= W_CMD;
            c_addr       <= s_addr;
            c_len        <= s_len;
            c_last       <= s_last;
            c_irq_dis    <= s_irq_dis;
            c_desc_first <= s_desc_first;
            c_gone       <= 1'b0;
          end
        end
        W_CMD: begin
          if (!enable) begin  // withdrawn: dma_tx has not taken it
            st <= W_IDLE;
          end
          else if (wr_rdy) begin
            st   <= W_DATA;
            left <= c_len >> 3;
          end
        end
        W_DATA: begin
          if (beat) begin
            left <= left - 13'd1;
            if (left == 13'd1) begin
              st <= W_IDLE;
            end
          end
        end
        default: st <= W_IDLE;
      endcase
    end
  end

endmodule

// -----------------------------------------------------------------------------
// Project:     openCologne-PCIE
// Description: NLnet-sponsored open-source implementation
// Version:     1.0
// Date:        Dec 2, 2026
// -----------------------------------------------------------------------------
