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

// The retry buffer (PCIe 2.1 3.5.2.1): a ring in block RAM for up to
// 2^SLOT_W - 3 TLPs, each kept until the partner's Ack (#42).
//
//   - Store: a TLP comes from the TL word by word; STP and its sequence
//     number go ahead, the LCRC and END behind, so the RAM holds the bytes as
//     they go out. The TLPs lie one behind the other. A word's last and half
//     marks (where END is) use the RAM's spare bits.
//   - Send: from the RAM, a word a clock, the next TLP right behind if it is
//     stored and the sender (virtual_channel_tx) has nothing else to send.
//   - Release: by ackd_seq alone. start[] has each TLP's first word, by the
//     low bits of its sequence number, so the ring's oldest word is the start
//     of TLP ackd_seq + 1.
//   - Replay: sending goes back to that same word, after the TLP in flight.
//     An Ack that overtakes a replay moves it on the same way: a TLP already
//     Acked is not sent again.
//   - flush: the link went down, the ring and the sequence numbers start over
//     (3.5.2.1; #32)
module retry_buffer
  import pipe_pkg::*;
  import dll_pkg::*;
  import top_pkg::*;
#(
    parameter  int BRAM_ADDR_WIDTH = 9,
    parameter  int SLOT_W          = 4,
    localparam int DEPTH           = 1 << BRAM_ADDR_WIDTH,
    localparam int LFSR_WIDTH      = LCRC_W
) (
    input  logic       clk,
    input  logic       reset,
    input  logic       flush,

    // from the TL: can_take is for the next clock, low while a TLP comes in
    input  logic       tlp_valid,
    input  logic       tlp_first,
    input  logic       tlp_last,
    input  logic       tlp_last_half,    // only the low half of the last word is TLP
    input  pipe_data_t tlp_in_data,
    output logic       can_take,

    input  seq_num_t   ackd_seq,         // the last TLP Acked
    input  logic       retransmit_flag,  // pulse: replay what is after it
    output seq_num_t   next_seq_num,     // NEXT_TRANSMIT_SEQ: the first TLP never sent

    // to the sender: while tlp_sending, tlp_out is a word a clock
    output logic       tlp_avail,        // a TLP can start
    input  logic       tlp_sending,
    output logic       tlp_last_word,    // tlp_out is a TLP's last word
    output logic       tlp_next,         // ... and another one can follow right behind
    output pipe_sym_t  tlp_out
);

  if (DATA_BYTES != 8) begin : g_width
    $fatal(1, "retry_buffer: 64-bit words only");
  end

  typedef logic [BRAM_ADDR_WIDTH-1:0] bram_addr_t;
  typedef logic [SLOT_W-1:0] slot_t;

  typedef struct packed {
    logic       last;  // [65]   the TLP's last word
    logic       half;  // [64]   ... END in its low half
    pipe_data_t data;  // [63:0]
  } word_t;

  // A largest TLP in words: STP and sequence number, a 4-DW header, PCIE_MPS_BYTES,
  // the LCRC and END. The slots bound the ring: a TLP is taken while fewer
  // than MAX_TLPS are stored, a count a clock old, so one more can come in.
  // All of them fit, whatever their size (checked here, at elaboration)
  localparam int TLP_MAX_WORDS = (3 + 16 + PCIE_MPS_BYTES + 5 + 7) / 8;
  localparam int MAX_TLPS      = (1 << SLOT_W) - 3;
  if ((MAX_TLPS + 1) * TLP_MAX_WORDS >= DEPTH) begin : g_depth
    $fatal(1, "retry_buffer: %0d TLPs of %0d words do not fit", MAX_TLPS + 1, TLP_MAX_WORDS);
  end

  // ---- Store -----------------------------------------------------------------

  seq_num_t          store_seq;  // the next TLP to store
  seq_num_t          done_seq;  // the next one after those stored whole
  bram_addr_t        wp;  // the next word to write
  bram_addr_t        start                                                       [1 << SLOT_W];
  logic              in_tlp;
  logic              tlp_begin;
  logic              tlp_beat;
  logic              tlp_end;
  logic              last_half;
  logic              stored_last_half;
  logic              tail_we0;  // the clock after the last word
  logic              tail_we1;  // the one after that, for a half word end
  logic              tail_end;  // the TLP's last word is written now
  logic       [23:0] carry;
  logic       [55:0] tail_bytes;  // the TLP bytes of the word the LCRC starts in

  assign tlp_begin = tlp_valid & tlp_first & ~in_tlp;
  assign tlp_beat  = tlp_begin | (tlp_valid & in_tlp);
  assign tlp_end   = tlp_beat & tlp_last;
  assign last_half = tlp_last & tlp_last_half;
  assign tail_end  = stored_last_half ? tail_we1 : tail_we0;

  // STP and the sequence number, ahead of the TLP; the LCRC covers the number
  tlp_prefix_t stp_prefix;
  always_comb begin
    stp_prefix        = '0;
    stp_prefix.stp    = K_STP;
    stp_prefix.seq_hi = store_seq[11:8];
    stp_prefix.seq_lo = store_seq[7:0];
  end

  logic [          15:0] seq_bytes;  // byte 0 in [7:0]
  logic [LFSR_WIDTH-1:0] crc_state;  // the words through the clock before (lcrc_pipe)
  logic [LFSR_WIDTH-1:0] crc_computed;
  logic [          31:0] lcrc_on_wire;  // byte 0 in [7:0]

  assign seq_bytes = {stp_prefix.seq_lo, stp_prefix.rsvd, stp_prefix.seq_hi};

  // the last TLP word is in crc_state one clock after it
  lcrc_pipe u_lcrc (
      .clk       (clk),
      .reset     (reset),
      .en        (tlp_beat),
      .seq       (tlp_begin),
      .half      (last_half),
      .data      (tlp_in_data),
      .seq_bytes (seq_bytes),
      .crc       (crc_state),
      .crc_next  (  /*LINT:OK*/)
  );

  for (genvar m = 0; m < 8; m++) begin : g_compute_lcrc
    assign crc_computed[m]    = ~crc_state[7-m];
    assign crc_computed[m+8]  = ~crc_state[15-m];
    assign crc_computed[m+16] = ~crc_state[23-m];
    assign crc_computed[m+24] = ~crc_state[31-m];
  end
  assign lcrc_on_wire = lcrc_wire(crc_computed);

  // Write port: one whole word a clock. STP and the sequence number come
  // first, so a TLP word straddles two RAM words: its last 3 bytes wait in
  // carry for the next one. The words with the LCRC go in once crc_state has
  // the last TLP word, the bytes before it waiting in tail_bytes: one word a
  // clock after it, and for a half word end one more the clock after that
  logic  mem_we;
  word_t mem_wdata;

  always_comb begin
    mem_we    = 1'b0;
    mem_wdata = '0;
    if (tlp_begin) begin
      mem_we         = 1'b1;
      mem_wdata.data = {tlp_in_data[39:0], stp_prefix};
    end
    else if (tlp_beat) begin
      mem_we         = ~last_half;  // half a word waits in tail_bytes for the LCRC
      mem_wdata.data = {tlp_in_data[39:0], carry};
    end
    else if (tail_we0 && stored_last_half) begin
      mem_we         = 1'b1;
      mem_wdata.data = {lcrc_on_wire[7:0], tail_bytes};
    end
    else if (tail_we0) begin
      mem_we         = 1'b1;
      mem_wdata.last = 1'b1;
      mem_wdata.data = {K_END, lcrc_on_wire, tail_bytes[23:0]};
    end
    else if (tail_we1) begin
      mem_we         = 1'b1;
      mem_wdata.last = 1'b1;
      mem_wdata.half = 1'b1;
      mem_wdata.data = {32'b0, K_END, lcrc_on_wire[31:8]};
    end
  end

  always_ff @(posedge clk) begin
    if (tlp_beat) begin
      carry      <= tlp_in_data[63:40];
      tail_bytes <= last_half ? {tlp_in_data[31:0], carry} : {32'b0, tlp_in_data[63:40]};
    end
  end

  always_ff @(posedge clk or posedge reset) begin
    if (reset) begin
      in_tlp           <= 1'b0;
      stored_last_half <= 1'b0;
      tail_we0         <= 1'b0;
      tail_we1         <= 1'b0;
      store_seq        <= '0;
      done_seq         <= '0;
      wp               <= '0;
      for (int i = 0; i < (1 << SLOT_W); i++) begin
        start[i] <= '0;
      end
    end
    else if (flush) begin
      in_tlp    <= 1'b0;
      tail_we0  <= 1'b0;
      tail_we1  <= 1'b0;
      store_seq <= '0;
      done_seq  <= '0;
      wp        <= '0;
      start[0]  <= '0;
    end
    else begin
      tail_we0 <= tlp_end;
      tail_we1 <= tail_we0 & stored_last_half;
      if (tlp_beat) begin
        in_tlp <= ~tlp_last;
      end
      if (tlp_begin) begin
        store_seq <= store_seq + 1'b1;
      end
      if (tlp_end) begin
        stored_last_half <= last_half;
      end
      if (mem_we) begin
        wp <= wp + 1'b1;
      end
      if (tail_end) begin
        done_seq                  <= store_seq;
        start[slot_t'(store_seq)] <= wp + 1'b1;  // where the next TLP will be
      end
    end
  end

  // ---- Release and room --------------------------------------------------------

  seq_num_t   rel_seq;  // the oldest TLP not Acked
  bram_addr_t rel_ptr;  // its first word
  logic       room;

  assign rel_seq  = ackd_seq + 1'b1;
  assign rel_ptr  = start[slot_t'(rel_seq)];
  assign can_take = room & ~(tlp_beat ? ~tlp_last : in_tlp);

  always_ff @(posedge clk or posedge reset) begin
    if (reset) begin
      room <= 1'b0;
    end
    else begin
      room <= ((store_seq - rel_seq) < seq_num_t'(MAX_TLPS));
    end
  end

  // ---- Send ----------------------------------------------------------------------

  word_t      mem_rdata;  // the word at rp
  bram_addr_t mem_raddr;
  bram_addr_t rp;
  seq_num_t   tx_seq;  // the TLP at rp, or the next to send
  logic       at_first;  // rp is at its first word
  logic       fetched;  // mem_rdata is the word at rp
  logic       replay_pend;  // go back to the oldest TLP not Acked
  logic       overtaken;  // TLP tx_seq is Acked already: a replay an Ack overtook
  logic       jump;

  assign overtaken = (rel_seq != tx_seq) & ((rel_seq - tx_seq) < SEQ_HALF);
  assign jump = ~tlp_sending & (replay_pend | overtaken);
  assign mem_raddr = tlp_sending ? rp + 1'b1 : rp;

  assign tlp_avail = fetched & ~retransmit_flag & ~replay_pend & ~overtaken & (tx_seq != done_seq);
  assign tlp_last_word = mem_rdata.last;
  assign tlp_next = ~retransmit_flag & ~replay_pend & ~overtaken & ((tx_seq + 1'b1) != done_seq);

  // GateMate block RAM has no read-first mode, so a read that meets a write
  // of the same word reads X here, as it does in the RAM: Yosys then needs
  // no read-first logic, and simulation matches the hardware (4.build/
  // README.md, "Block RAM without read-first"). They meet only at the end of
  // the ring, where the word read is not used yet (a_buffer_rw below)
  word_t buffer[DEPTH];

  always_ff @(posedge clk) begin
    if (mem_we) begin
      buffer[wp] <= mem_wdata;
    end
    mem_rdata <= (mem_we & (wp == mem_raddr)) ? 'x : buffer[mem_raddr];
  end

  // K flags: STP in byte 0 of the first word, END in the last byte of the last
  // word, or in the middle of it when its upper half is empty
  always_comb begin
    tlp_out.data     = mem_rdata.data;
    tlp_out.kcode    = '0;
    tlp_out.kcode[0] = at_first;
    tlp_out.kcode[3] = mem_rdata.last & mem_rdata.half;
    tlp_out.kcode[7] = mem_rdata.last & ~mem_rdata.half;
  end

  always_ff @(posedge clk or posedge reset) begin
    if (reset) begin
      rp           <= '0;
      tx_seq       <= '0;
      next_seq_num <= '0;
      at_first     <= 1'b1;
      fetched      <= 1'b0;
      replay_pend  <= 1'b0;
    end
    else if (flush) begin
      rp           <= '0;
      tx_seq       <= '0;
      next_seq_num <= '0;
      at_first     <= 1'b1;
      fetched      <= 1'b0;
      replay_pend  <= 1'b0;
    end
    else begin
      fetched <= 1'b1;
      if (retransmit_flag) begin
        replay_pend <= 1'b1;
      end
      if (tlp_sending) begin
        rp       <= rp + 1'b1;
        at_first <= mem_rdata.last;
        if (mem_rdata.last) begin
          tx_seq <= tx_seq + 1'b1;
          if (tx_seq == next_seq_num) begin  // sent for the first time
            next_seq_num <= next_seq_num + 1'b1;
          end
        end
      end
      else if (jump) begin
        rp          <= rel_ptr;
        tx_seq      <= rel_seq;
        fetched     <= 1'b0;
        replay_pend <= retransmit_flag;
      end
    end
  end

`ifndef SYNTHESIS
  logic  empty;  // every TLP stored is Acked (the benches and ep_sva read it too)
  assign empty = (store_seq == rel_seq);

  logic rw_met;  // mem_rdata came from a read that met a write
  always @(posedge clk) begin : a_buffer_rw
    rw_met <= mem_we & (wp == mem_raddr);
    if (!reset && !flush && rw_met && tlp_sending) begin
      $error("retry_buffer: word %0d is sent, but was read as it was written", rp);
    end
  end

  always @(posedge clk) begin : a_store
    if (!reset && !flush) begin
      if (tlp_begin && (tail_we0 || tail_we1)) begin
        $error("retry_buffer: a TLP begins before the LCRC of the one before is stored");
      end
      if (tail_end && (seq_num_t'(store_seq - rel_seq) > seq_num_t'((1 << SLOT_W) - 1))) begin
        $error("retry_buffer: more than %0d TLPs stored", (1 << SLOT_W) - 1);
      end
      if (mem_we && !empty && (bram_addr_t'(wp + 1'b1) == rel_ptr)) begin
        $error("retry_buffer: the ring is full, TLP %0d would be overwritten", rel_seq);
      end
    end
  end

  always @(posedge clk) begin : a_send
    if (!reset && !flush && tlp_sending && at_first && (tx_seq == done_seq)) begin
      $error("retry_buffer: TLP %0d is sent before it is stored", tx_seq);
    end
  end
`endif

endmodule

// -----------------------------------------------------------------------------
// Project:     openCologne-PCIE
// Description: NLnet-sponsored open-source implementation
// Version:     2.0
// Date:        Dec 3, 2026
// -----------------------------------------------------------------------------
