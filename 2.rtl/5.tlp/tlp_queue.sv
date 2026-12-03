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
//==========================================================================

module tlp_queue
  import top_pkg::*;
  import tl_pkg::*;
#(
    parameter int ADDR_W = 7
) (
    input  logic                 clk,
    input  logic                 rst_n,
    input  logic                 memory_enable,  // the BARs, for the hits decoded on the way in
    input  logic    [      31:0] bar0_base,
    input  logic    [      31:0] bar2_base,      // 0 without PLUS_BAR2_BURSTPIO
    input  tl_qwr_t              wr,
    output logic                 wr_full,
    output logic    [ADDR_W-1:0] free,           // words the RAM can still take
    output logic                 commit,         // a TLP committed, a clock after its last word
    input  logic                 pop,
    output tl_qrd_t              rd,
    output logic                 done
);

  localparam int          DEPTH     = 1 << ADDR_W;

  localparam logic [31:0] BAR0_MASK = ~((32'd1 << BAR0_SIZE_BITS) - 32'd1);
  localparam logic [31:0] BAR2_MASK = ~((32'd1 << BAR2_SIZE_BITS) - 32'd1);

  // A memory request inside the BAR at base, mask its size
  function automatic logic bar_hit(
      input hdr_dw23_t        addr_hdr_dw23,
      input logic             four_dw,
      input logic             mem_en,
      input logic      [31:0] base,
      input logic      [31:0] mask
  );
    logic [31:0] addr_lo;
    addr_lo = four_dw ? addr_hdr_dw23.dw3.addr_lo : addr_hdr_dw23.dw2.addr_lo;
    return mem_en
         & (~four_dw | (addr_hdr_dw23.dw2.addr_hi == '0))
         & (((addr_lo ^ base) & mask) == 32'h0000_0000);
  endfunction

  // GateMate block RAM has no read-first mode, so a read that meets a write
  // of the same word reads X here, as it does in the RAM: Yosys then needs
  // no read-first logic, and simulation matches the hardware (4.build/
  // README.md, "Block RAM without read-first"). They never meet: a fetch
  // reads a committed word, a write goes past commit_ptr (a_mem_rw below).
  // The RAM is written a clock later, from flops (write_q): its write enable
  // is a decision (credit, full), and the BRAM ports sit far from that logic
  // (Goran Mahovlic's P6). The fetch sees commit_ptr a clock later too
  // (commit_ptr_q), so a committed word is in the RAM before it is read.
  tl_qmem_t               mem                                                   [DEPTH];

  logic      [ADDR_W-1:0] wr_ptr;
  logic      [ADDR_W-1:0] commit_ptr;
  logic      [ADDR_W-1:0] commit_ptr_q;
  logic      [ADDR_W-1:0] fetch_ptr;
  logic      [ADDR_W-1:0] tlp_cnt;

  tl_qmem_t               ram_q;
  logic                   ram_q_valid;
  tl_qmem_t               out0;
  tl_qmem_t               out1;
  logic                   out0_valid;
  logic                   out1_valid;

  logic      [ADDR_W-1:0] wr_ptr_next;
  logic                   write;
  logic                   write_q;
  logic      [ADDR_W-1:0] wr_ptr_q;
  tl_qword_t              word_q;
  logic                   four_dw;  // the word before has a 4-DW header's DW0
  hdr_dw01_t              word_dw01;  // its DW0 and DW1, if it is a TLP's first
  tl_qmem_t               word_mem;
  logic                   take;
  logic                   commit_now;  // the TLP's last word written now
  logic      [       1:0] held;
  logic                   fetch;

  assign wr_ptr_next = wr_ptr + 1'b1;
  assign write = wr.en & ~wr.drop & ~wr_full;
  assign commit_now = write & wr.word.last;
  assign take = pop & out0_valid;
  assign done = take & out0.last;

  assign held = {1'b0, out0_valid} + {1'b0, out1_valid} + {1'b0, ram_q_valid} - {1'b0, take};
  assign fetch = (fetch_ptr != commit_ptr_q) & (held < 2'd2);

  assign wr_full = (wr_ptr_next == fetch_ptr);
  assign free = fetch_ptr - wr_ptr - 1'b1;
  assign rd.valid = out0_valid;
  assign rd.avail = (tlp_cnt != '0) & out0_valid & (out1_valid | out0.last);
  assign rd.head = out0;
  assign rd.next = out1.data;
  assign rd.next_bar0 = out1.bar0;
  assign rd.next_bar2 = out1.bar2;

`ifndef SYNTHESIS
  always @(posedge clk) begin : a_mem_rw
    if (write_q && fetch && (wr_ptr_q == fetch_ptr)) begin
      $error("tlp_queue: write and fetch of word %0d meet", wr_ptr_q);
    end
  end
`endif

  always_ff @(posedge clk or negedge rst_n) begin
    if (!rst_n) begin
      write_q      <= 1'b0;
      four_dw      <= 1'b0;
      wr_ptr_q     <= '0;
      commit_ptr_q <= '0;
    end
    else begin
      write_q      <= write;
      wr_ptr_q     <= wr_ptr;
      commit_ptr_q <= commit_ptr;
      if (write_q) begin
        four_dw <= tlp_4dw(word_dw01.dw0);
      end
    end
  end

  always_ff @(posedge clk) begin
    word_q <= wr.word;
  end

  assign word_dw01 = word_q.data;
  assign word_mem.kind = tlp_kind(word_dw01.dw0);
  assign word_mem.credits = 9'(tlp_data_credits(word_dw01.dw0));
  assign word_mem.last = word_q.last;
  // the word as DW2 and DW3: only a TLP's second word is read so. The host
  // sends no request to a BAR before its write of the BAR, or of Command, has
  // completed, so these are settled
  assign word_mem.bar0 = bar_hit(word_q.data, four_dw, memory_enable, bar0_base, BAR0_MASK);
  assign word_mem.bar2 = PLUS_BAR2_BURSTPIO
                       & bar_hit(word_q.data, four_dw, memory_enable, bar2_base, BAR2_MASK);
  assign word_mem.data = word_q.data;

  always_ff @(posedge clk) begin
    if (write_q) begin
      mem[wr_ptr_q] <= word_mem;
    end
  end

  always_ff @(posedge clk) begin
    if (fetch) begin
      ram_q <= (write_q & (wr_ptr_q == fetch_ptr)) ? 'x : mem[fetch_ptr];
    end
  end

  always_ff @(posedge clk or negedge rst_n) begin
    if (!rst_n) begin
      wr_ptr     <= '0;
      commit_ptr <= '0;
    end
    else if (wr.drop) begin
      wr_ptr <= commit_ptr;
    end
    else if (write) begin
      wr_ptr <= wr_ptr_next;
      if (wr.word.last) begin
        commit_ptr <= wr_ptr_next;
      end
    end
  end

  always_ff @(posedge clk or negedge rst_n) begin
    if (!rst_n) begin
      fetch_ptr   <= '0;
      ram_q_valid <= 1'b0;
    end
    else begin
      ram_q_valid <= fetch;
      if (fetch) begin
        fetch_ptr <= fetch_ptr + 1'b1;
      end
    end
  end

  always_ff @(posedge clk or negedge rst_n) begin
    if (!rst_n) begin
      out0       <= '0;
      out1       <= '0;
      out0_valid <= 1'b0;
      out1_valid <= 1'b0;
    end
    else begin
      unique0 case ({
        take, ram_q_valid
      })
        2'b01: begin
          if (!out0_valid) begin
            out0       <= ram_q;
            out0_valid <= 1'b1;
          end
          else begin
            out1       <= ram_q;
            out1_valid <= 1'b1;
          end
        end
        2'b10: begin
          out0       <= out1;
          out0_valid <= out1_valid;
          out1_valid <= 1'b0;
        end
        2'b11: begin
          out0       <= ram_q;
          out0_valid <= 1'b1;
          out1_valid <= 1'b0;
        end
      endcase
    end
  end

  // The commit pulse a clock later, from a flop: the TLP count and the
  // commit output (tlp_order) leave the RX handler's credit and drop
  // decision off their paths (Goran Mahovlic's P7 and P10, #15). A
  // committed TLP becomes readable only after commit_ptr_q, the fetch and
  // the RAM read, so rd.avail is no later
  always_ff @(posedge clk or negedge rst_n) begin
    if (!rst_n) begin
      commit <= 1'b0;
    end
    else begin
      commit <= commit_now;
    end
  end

  always_ff @(posedge clk or negedge rst_n) begin
    if (!rst_n) begin
      tlp_cnt <= '0;
    end
    else if (commit && !done) begin
      tlp_cnt <= tlp_cnt + 1'b1;
    end
    else if (done && !commit) begin
      tlp_cnt <= tlp_cnt - 1'b1;
    end
  end

endmodule

// -----------------------------------------------------------------------------
// Project:     openCologne-PCIE
// Description: NLnet-sponsored open-source implementation
// Version:     1.0
// Date:        Oct 21, 2026
// -----------------------------------------------------------------------------
