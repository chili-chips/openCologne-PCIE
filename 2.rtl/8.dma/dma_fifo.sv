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
//   dma_fifo: a FIFO in block RAM that shows its oldest word (first word
//   fall through). The RAM reads in the clock after its address, so the
//   head sits in a register, with one more word behind it in flight: a
//   word a clock in and out. level counts every word held.
//==========================================================================

module dma_fifo #(
    parameter  int W     = 64,
    parameter  int DEPTH = 256,
    localparam int AW    = $clog2(DEPTH),
    localparam int LW    = $clog2(DEPTH + 3)
) (
    input  logic          clk,
    input  logic          rst_n,
    input  logic          clr,      // empty it

    input  logic          in_vld,
    output logic          in_rdy,
    input  logic [W-1:0]  in_dat,

    output logic          out_vld,
    input  logic          out_rdy,
    output logic [W-1:0]  out_dat,

    output logic [LW-1:0] level
);

  logic [W-1:0] mem[DEPTH];
  logic [AW-1:0] wp;
  logic [AW-1:0] rp;
  logic [AW:0] cnt;  // in the RAM
  logic rd_q;  // a word on its way out of the RAM
  logic [W-1:0] rdata;
  logic [W-1:0] head[2];  // the oldest words outside the RAM
  logic [1:0] h_cnt;
  logic h_rp;
  logic h_wp;
  logic push;
  logic pop;
  logic rd;

  assign in_rdy  = (cnt != (AW + 1)'(DEPTH));
  assign push    = in_vld & in_rdy;
  assign out_vld = (h_cnt != '0);
  assign out_dat = head[h_rp];
  assign pop     = out_vld & out_rdy;
  // fetch while the head has room for it, counting the one in flight
  assign rd      = (cnt != '0) & (({1'b0, rd_q} + h_cnt - {1'b0, pop}) < 2'd2);
  assign level   = cnt + LW'(rd_q) + LW'(h_cnt);

  always_ff @(posedge clk) begin
    if (push) begin
      mem[wp] <= in_dat;
    end
    if (rd) begin
      rdata <= (push & (wp == rp)) ? 'x : mem[rp];  // never: a_mem_rw
    end
    if (rd_q) begin
      head[h_wp] <= rdata;
    end
  end

  always_ff @(posedge clk or negedge rst_n) begin
    if (!rst_n) begin
      wp    <= '0;
      rp    <= '0;
      cnt   <= '0;
      rd_q  <= 1'b0;
      h_cnt <= '0;
      h_rp  <= 1'b0;
      h_wp  <= 1'b0;
    end
    else if (clr) begin
      wp    <= '0;
      rp    <= '0;
      cnt   <= '0;
      rd_q  <= 1'b0;
      h_cnt <= '0;
      h_rp  <= 1'b0;
      h_wp  <= 1'b0;
    end
    else begin
      if (push) begin
        wp <= wp + 1'b1;
      end
      if (rd) begin
        rp <= rp + 1'b1;
      end
      cnt   <= cnt + (AW + 1)'(push) - (AW + 1)'(rd);
      rd_q  <= rd;
      h_cnt <= h_cnt + 2'(rd_q) - 2'(pop);
      if (rd_q) begin
        h_wp <= ~h_wp;
      end
      if (pop) begin
        h_rp <= ~h_rp;
      end
    end
  end

`ifndef SYNTHESIS
  // GateMate block RAM has no read-first mode (4.build/README.md, "Block RAM
  // without read-first"): a read never meets a write of the same word
  always @(posedge clk) begin : a_mem_rw
    if (rst_n && push && rd && (wp == rp)) begin
      $error("dma_fifo: a read meets a write at %0d", rp);
    end
  end
`endif

endmodule

// -----------------------------------------------------------------------------
// Project:     openCologne-PCIE
// Description: NLnet-sponsored open-source implementation
// Version:     1.0
// Date:        Dec 2, 2026
// -----------------------------------------------------------------------------
