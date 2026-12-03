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
//   dma_table: one DMA engine's descriptor table, a port of LitePCIe's
//   LitePCIeDMAScatterGather (frontend/dma.py, BSD-2), registers as its
//   driver writes them (writer_table_* at 0x04-0x1C of the DMA bank, the
//   reader's at 0x24-0x3C).
//
//   - A descriptor: address (32 bits: DMA_ADDR_WIDTH 32), length in bytes
//     (24 bits), irq_disable, last_disable, and first.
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
    localparam int AW    = $clog2(DEPTH),
    localparam int LW    = $clog2(DEPTH + 1)  // a level, 0 .. DEPTH
) (
    input  logic          clk,
    input  logic          rst_n,

    // registers
    input  logic [  31:0] value_hi,       // [25] last_disable, [24] irq_disable, [23:0] length
    input  logic [  31:0] value_lo,       // address
    input  logic          we_stb,         // table_we written: push
    input  logic          loop_prog_n,    // 0 Prog, 1 Loop
    input  logic          reset_stb,      // table_reset written with 1
    output logic [  31:0] loop_status,    // [31:16] count, [15:0] index
    output logic [LW-1:0] level,

    // the next descriptor, to the engine
    output logic          desc_vld,
    input  logic          desc_rdy,
    output logic [31:0]   desc_addr,
    output logic [23:0]   desc_len,
    output logic          desc_irq_dis,
    output logic          desc_last_dis,
    output logic          desc_first,

    // a descriptor done, in the order taken, with its first flag
    input  logic          retire,
    input  logic          retire_first
);

  typedef struct packed {
    logic        first;     // [58]
    logic        last_dis;  // [57]
    logic        irq_dis;   // [56]
    logic [23:0] len;       // [55:32]
    logic [31:0] addr;      // [31:0]
  } desc_t;

  desc_t          mem                                          [DEPTH];
  logic  [AW-1:0] wp;
  logic  [AW-1:0] rp;
  logic  [LW-1:0] cnt;  // in mem
  desc_t          head;  // the one the engine sees
  logic           head_vld;
  logic           rd_pend;  // mem[rp] on its way to head
  desc_t          rdata;
  logic           push;
  desc_t          wdata;
  logic           take;
  logic           fetch;
  logic           loop_first;  // no retirement since the reset
  logic  [  15:0] idx;
  logic  [  15:0] lcnt;

  assign level = cnt + LW'(head_vld) + LW'(rd_pend);
  assign take  = head_vld & desc_rdy;
  assign fetch = (cnt != '0) & ~head_vld & ~rd_pend;

  // a push: the CSR one in Prog mode, the taken one back in Loop mode
  always_comb begin
    push  = 1'b0;
    wdata = head;
    if (loop_prog_n) begin
      push = take;
    end
    else if (we_stb && (level != LW'(DEPTH))) begin
      push           = 1'b1;
      wdata.addr     = value_lo;
      wdata.len      = value_hi[23:0];
      wdata.irq_dis  = value_hi[24];
      wdata.last_dis = value_hi[25];
      wdata.first    = (level == '0);
    end
  end

  // GateMate block RAM has no read-first mode, so a read that meets a write
  // of the same word reads X here, as it does in the RAM: Yosys then needs
  // no read-first logic, and simulation matches the hardware (4.build/
  // README.md, "Block RAM without read-first"). They never meet
  // (a_mem_rw below).
  always_ff @(posedge clk) begin
    if (push) begin
      mem[wp] <= wdata;
    end
    if (fetch) begin
      rdata <= (push & (wp == rp)) ? 'x : mem[rp];
    end
  end

`ifndef SYNTHESIS
  always @(posedge clk) begin : a_mem_rw
    if (rst_n && push && fetch && (wp == rp)) begin
      $error("dma_table: a read meets a write at %0d", rp);
    end
  end
`endif

  assign desc_vld      = head_vld;
  assign desc_addr     = head.addr;
  assign desc_len      = head.len;
  assign desc_irq_dis  = head.irq_dis;
  assign desc_last_dis = head.last_dis;
  assign desc_first    = head.first;
  assign loop_status   = {lcnt, idx};

  always_ff @(posedge clk or negedge rst_n) begin
    if (!rst_n) begin
      wp         <= '0;
      rp         <= '0;
      cnt        <= '0;
      head       <= '0;
      head_vld   <= 1'b0;
      rd_pend    <= 1'b0;
      loop_first <= 1'b1;
      idx        <= '0;
      lcnt       <= '0;
    end
    else if (reset_stb) begin
      wp         <= '0;
      rp         <= '0;
      cnt        <= '0;
      head_vld   <= 1'b0;
      rd_pend    <= 1'b0;
      loop_first <= 1'b1;
      idx        <= '0;
      lcnt       <= '0;
    end
    else begin
      if (push) begin
        wp <= wp + 1'b1;
      end
      if (fetch) begin
        rp <= rp + 1'b1;
      end
      cnt     <= cnt + LW'(push) - LW'(fetch);

      rd_pend <= fetch;
      if (rd_pend) begin
        head     <= rdata;
        head_vld <= 1'b1;
      end
      else if (take) begin
        head_vld <= 1'b0;
      end

      if (retire) begin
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
  end

endmodule

// -----------------------------------------------------------------------------
// Project:     openCologne-PCIE
// Description: NLnet-sponsored open-source implementation
// Version:     1.0
// Date:        Dec 2, 2026
// -----------------------------------------------------------------------------
