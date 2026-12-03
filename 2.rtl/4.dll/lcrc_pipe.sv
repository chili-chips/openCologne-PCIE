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

// The LCRC of the words of a TLP in two stages (#15). Stage 1 registers each
// word's data part (lcrc_part, the wide XOR over the data); stage 2 adds the
// state's part (lcrc_state, 32 inputs). Only stage 2 is in the loop.
// crc covers the words up to the clock before: a word in at clock t is in crc
// at t+1, from the stage 1 registers, as a register of the one-stage LCRC had it.
// crc_next has this word too, a clock early. From crc_q it would take two state
// steps in one clock: the word before, still in part, and this one. The step is
// linear, so it is done ahead instead: next_w and next_h are crc with the next
// word's state step already in it (a whole word, half a word), and each word's
// part goes in through that step too. One step is left, and part_next.
module lcrc_pipe
  import pipe_pkg::*;
  import dll_pkg::*;
(
    input  logic              clk,
    input  logic              reset,

    input  logic              en,         // a word of the TLP
    input  logic              seq,        // its first: the sequence number goes ahead
    input  logic              half,       // only its lower half (the last DW)
    input  pipe_data_t        data,
    input  logic       [15:0] seq_bytes,  // byte 0 in [7:0]

    output lcrc_t             crc,
    output lcrc_t             crc_next    // with en: crc with this word, a clock early (#15)
);

  logic  part_en;
  logic  part_seq;
  logic  part_half;
  lcrc_t part;
  lcrc_t part_next;  // this word's part, into part at the edge
  lcrc_t crc_q;
  lcrc_t part_w;  // part (of a whole word) through the state step of a whole word
  lcrc_t part_h;  // ... of half a word
  lcrc_t next_w;  // lcrc_state(crc, whole word)
  lcrc_t next_h;  // lcrc_state(crc, half a word)
  lcrc_t next_w_q;
  lcrc_t next_h_q;

  // part feeds the FSMs' LCRC check through crc: a control flop, reset
  always_ff @(posedge clk or posedge reset) begin
    if (reset) begin
      part_en   <= 1'b0;
      part_seq  <= 1'b0;
      part_half <= 1'b0;
      part      <= '0;
      crc_q     <= '1;
      part_w    <= '0;
      part_h    <= '0;
      next_w_q  <= '0;
      next_h_q  <= '0;
    end
    else begin
      part_en <= en;
      if (en) begin
        part_seq  <= seq;
        part_half <= half;
        part      <= part_next;
        part_w    <= lcrc_part_then(data, seq_bytes, seq, 1'b0);
        part_h    <= lcrc_part_then(data, seq_bytes, seq, 1'b1);
      end
      crc_q    <= crc;
      next_w_q <= next_w;
      next_h_q <= next_h;
    end
  end

  // a first word's state is the seed, already in its part
  always_comb begin
    crc = crc_q;
    if (part_en && part_seq) begin
      crc = part;
    end
    else if (part_en) begin
      crc = lcrc_state(crc_q, part_half) ^ part;
    end
  end

  // The same with the next state step in it. A half word ends its TLP, so the
  // state steps in between are those of whole words (a_half_last)
  always_comb begin
    next_w = next_w_q;
    next_h = next_h_q;
    if (part_en) begin
      next_w = part_w;
      next_h = part_h;
      if (!part_seq) begin
        next_w = lcrc_state(next_w_q, 1'b0) ^ part_w;
        next_h = lcrc_state(next_w_q, 1'b1) ^ part_h;
      end
    end
  end

`ifndef SYNTHESIS
  logic ended;  // the last word in was half a one
  always @(posedge clk) begin : a_half_last
    if (!reset && en) begin
      ended <= half;
      if (ended && !seq) begin
        $error("lcrc_pipe: a word after the half word that ends its TLP");
      end
    end
  end
`endif

  // The LCRC a clock early, from the same part: a TLP's check can be
  // registered in its END clock (tlp_rx_buffer, Goran Mahovlic's P8)
  assign part_next = lcrc_part(data, seq_bytes, seq, half);
  assign crc_next  = (seq ? '0 : half ? next_h : next_w) ^ part_next;

endmodule
// -----------------------------------------------------------------------------
// Project:     openCologne-PCIE
// Description: NLnet-sponsored open-source implementation
// Version:     1.0
// Date:        Nov 24, 2026
// -----------------------------------------------------------------------------
