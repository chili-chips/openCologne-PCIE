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
//   tb_rx_ring: tlp_rx_buffer on its own, with TLPs back to back (#4).
//     1. 8 TLPs, each STP in the clock right after the END before it: every
//        one must come out to the TL, whole and in order, Acked, no Nak.
//     2. A TLP with a bad LCRC, then at once its replay: one Nak, then the
//        replay comes out and is Acked.
//     3. A nullified TLP (EDB, inverted LCRC), then the TLP: no Nak (#29).
//     4. EDB with a good LCRC: a bad TLP.
//     5. Max_Payload_Size 256: a TLP of 36 words, then MemRds (2 words, one
//        every 2.5 on the line) while it goes out: none may lack room.
//     6. A bad TLP with four more behind it, then the replay of all five, its
//        third one bad, and again: one Nak for each round (#44).
//   The LCRC of each TLP comes from a second lcrc_pipe, fed the same words
//   beforehand. bash run-rx-ring.sh
//==========================================================================

// No `timescale: 1ns/10ps from the simulator command line (run-rx-ring.sh)

module tb_rx_ring;
  import pipe_pkg::*;
  import dll_pkg::*;

  localparam int MAXW = 36;  // words of a test TLP: 256 bytes and a 4-DW header
  localparam int NT = 40;  // test TLPs

  logic       clk = 1'b0;
  logic       reset = 1'b1;
  always #2 clk = ~clk;

  // DUT inputs
  logic       stp, endd, nul, valid;
  pipe_data_t din;
  tlp_seq_t   seqn;
  logic [31:0] lcrc;
  seq_num_t   next_rcv_seq;

  // DUT outputs
  logic       nak, ack, accepted, bad;
  pipe_data_t dout;
  logic       ovalid, ofirst, olast;

  tlp_rx_buffer #(.BRAM_ADDR_WIDTH(9)) dut (
      .clk             (clk),
      .reset           (reset),
      .link_active     (1'b1),
      .stp_detected    (stp),
      .end_detected    (endd),
      .nullified       (nul),
      .receiver_error  (1'b0),  // the ring only: TLPs with no Receiver Error
      .data_tl_in      (din),
      .sequence_number (seqn),
      .lcrc            (lcrc),
      .tlp_valid       (valid),
      .tlp_half        (1'b0),
      .next_rcv_seq    (next_rcv_seq),
      .nak_scheduled   (nak),
      .nak_seq_num     (/*LINT:OK*/),  // Ack/Nak numbers: tb_dll_phy
      .bad_tlp         (bad),
      .ack_scheduled   (ack),
      .ack_seq_num     (/*LINT:OK*/),
      .new_tlp_accepted(accepted),
      .rx_data_tl      (dout),
      .rx_tlp_valid    (ovalid),
      .rx_tlp_first    (ofirst),
      .rx_tlp_last     (olast)
  );

  // as virtual_channel_rx
  always_ff @(posedge clk) begin
    if (reset) next_rcv_seq <= '0;
    else if (accepted) next_rcv_seq <= next_rcv_seq + 1'b1;
  end

  // ---- reference LCRC ------------------------------------------------------
  logic       r_en, r_seq;
  pipe_data_t r_data;
  logic [15:0] r_seqb;
  lcrc_t      r_crc;

  lcrc_pipe u_ref (
      .clk(clk), .reset(reset), .en(r_en), .seq(r_seq), .half(1'b0),
      .data(r_data), .seq_bytes(r_seqb), .crc(r_crc), .crc_next()
  );

  function automatic logic [15:0] seq_bytes_of(input seq_num_t n);
    return {n[7:0], 4'h0, n[11:8]};
  endfunction

  function automatic logic [31:0] lcrc_of(input lcrc_t c);  // as crc_computed
    logic [31:0] r;
    for (int l = 0; l < 8; l++) begin
      r[l] = ~c[7-l]; r[l+8] = ~c[15-l]; r[l+16] = ~c[23-l]; r[l+24] = ~c[31-l];
    end
    return r;
  endfunction

  // the test TLPs
  pipe_data_t words[NT][MAXW];
  int         len  [NT];
  seq_num_t   sq   [NT];
  logic [31:0] crc [NT];

  task automatic ref_crc(input int t);
    @(negedge clk);
    for (int w = 0; w < len[t]; w++) begin
      r_en = 1'b1; r_seq = (w == 0); r_data = words[t][w]; r_seqb = seq_bytes_of(sq[t]);
      @(negedge clk);
    end
    r_en = 1'b0; r_seq = 1'b0;
    @(negedge clk);  // the last word is in r_crc a clock after it
    crc[t] = lcrc_of(r_crc);
    repeat (2) @(negedge clk);
  endtask

  // drive TLPs t0..t1 back to back: each STP right after the END before it
  // bad_first: the first TLP gets the inverted LCRC; null_first: it ends with EDB
  task automatic drive(input int t0, input int t1, input logic bad_first, input logic null_first = 1'b0);
    @(negedge clk);
    for (int t = t0; t <= t1; t++) begin
      for (int w = 0; w < len[t]; w++) begin
        stp = (w == 0); endd = (w == len[t] - 1); valid = 1'b1; din = words[t][w];
        nul = endd && null_first && (t == t0);
        seqn = '{rsvd: 4'h0, num: sq[t]};
        lcrc = (bad_first && (t == t0)) ? ~crc[t] : crc[t];
        @(negedge clk);
      end
    end
    stp = 1'b0; endd = 1'b0; nul = 1'b0; valid = 1'b0;
  endtask

  // ---- checks --------------------------------------------------------------
  int errors = 0;
  int naks = 0, acks = 0, bads = 0;  // bads: Bad TLPs (#13)
  int got = 0;  // TLPs out
  seq_num_t s0;  // step 6: the first sequence number
  int expect_tlp[$];  // test TLP index, in the order they must come out
  int ow = 0;

  always @(posedge clk) begin
    if (!reset && nak) naks++;
    if (!reset && bad) bads++;
    if (!reset && ack) acks++;
    if (!reset && ovalid) begin
      int t;
      t = (expect_tlp.size() != 0) ? expect_tlp[0] : -1;
      if (t < 0) begin
        errors++; $display("[%0t] ERROR: a TLP word out, none expected", $time);
      end
      else begin
        if (ofirst != (ow == 0)) begin errors++; $display("[%0t] ERROR: first at word %0d", $time, ow); end
        if (dout !== words[t][ow]) begin
          errors++; $display("[%0t] ERROR: TLP %0d word %0d: %h, expected %h", $time, t, ow, dout, words[t][ow]);
        end
        if (olast != (ow == len[t] - 1)) begin errors++; $display("[%0t] ERROR: last at word %0d", $time, ow); end
        ow++;
        if (olast) begin void'(expect_tlp.pop_front()); ow = 0; got++; end
      end
    end
  end

  initial begin
    stp = 0; endd = 0; nul = 0; valid = 0; din = '0; seqn = '0; lcrc = '0; r_en = 0; r_seq = 0; r_data = '0; r_seqb = '0;
    // 8 TLPs of 3 to 8 words, sequence 0 to 7, then TLP 8 (seq 8) twice: bad, then good
    for (int t = 0; t < 9; t++) begin
      len[t] = 3 + (t * 5) % 6;
      sq[t]  = seq_num_t'(t);
      for (int w = 0; w < MAXW; w++) words[t][w] = {16'(t), 16'(w), 32'hC0DE_0000 + 32'(t * 16 + w)};
    end
    len[9] = len[8]; sq[9] = sq[8];
    for (int w = 0; w < MAXW; w++) words[9][w] = words[8][w];
    // TLPs 10/11 (seq 9) and 12/13 (seq 10): each nullified, then sent good
    for (int t = 10; t < 14; t++) begin
      len[t] = 4 + t % 3;
      sq[t]  = seq_num_t'(9 + (t - 10) / 2);
      for (int w = 0; w < MAXW; w++) words[t][w] = {16'(t), 16'(w), 32'hBEEF_0000 + 32'(t * 16 + w)};
    end
    len[11] = len[10]; len[13] = len[12];
    repeat (4) @(negedge clk);
    reset = 1'b0;
    for (int t = 0; t < 14; t++) ref_crc(t);

    $display("=== 1: 8 TLPs back to back ===");
    for (int t = 0; t < 8; t++) expect_tlp.push_back(t);
    drive(0, 7, 1'b0);
    repeat (40) @(negedge clk);
    if (got != 8) begin errors++; $display("ERROR: %0d of 8 TLPs out", got); end
    if (naks != 0) begin errors++; $display("ERROR: %0d Naks", naks); end
    if (acks != 8) begin errors++; $display("ERROR: %0d Acks, expected 8", acks); end
    if (next_rcv_seq != 8) begin errors++; $display("ERROR: next_rcv_seq %0d, expected 8", next_rcv_seq); end
    if (bads != 0) begin errors++; $display("ERROR: %0d Bad TLPs, expected 0", bads); end

    $display("=== 2: a bad LCRC, then its replay at once ===");
    got = 0; naks = 0; acks = 0; bads = 0;
    expect_tlp.push_back(9);
    drive(8, 9, 1'b1);
    repeat (40) @(negedge clk);
    if (got != 1) begin errors++; $display("ERROR: %0d TLPs out, expected the replay only", got); end
    if (naks != 1) begin errors++; $display("ERROR: %0d Naks, expected 1", naks); end
    if (acks != 1) begin errors++; $display("ERROR: %0d Acks, expected 1", acks); end
    if (next_rcv_seq != 9) begin errors++; $display("ERROR: next_rcv_seq %0d, expected 9", next_rcv_seq); end
    if (bads != 1) begin errors++; $display("ERROR: %0d Bad TLPs, expected 1", bads); end

    $display("=== 3: a nullified TLP (EDB, inverted LCRC), then the TLP: no Nak (#29) ===");
    got = 0; naks = 0; acks = 0; bads = 0;
    expect_tlp.push_back(11);
    drive(10, 11, 1'b1, 1'b1);
    repeat (40) @(negedge clk);
    if (got != 1) begin errors++; $display("ERROR: %0d TLPs out, expected 1", got); end
    if (naks != 0) begin errors++; $display("ERROR: %0d Naks, expected none", naks); end
    if (acks != 1) begin errors++; $display("ERROR: %0d Acks, expected 1", acks); end
    if (next_rcv_seq != 10) begin errors++; $display("ERROR: next_rcv_seq %0d, expected 10", next_rcv_seq); end
    if (bads != 0) begin errors++; $display("ERROR: %0d Bad TLPs, expected 0", bads); end

    $display("=== 4: EDB with a good LCRC is a bad TLP: Nak, then the TLP ===");
    got = 0; naks = 0; acks = 0; bads = 0;
    expect_tlp.push_back(13);
    drive(12, 13, 1'b0, 1'b1);
    repeat (40) @(negedge clk);
    if (got != 1) begin errors++; $display("ERROR: %0d TLPs out, expected 1", got); end
    if (naks != 1) begin errors++; $display("ERROR: %0d Naks, expected 1", naks); end
    if (acks != 1) begin errors++; $display("ERROR: %0d Acks, expected 1", acks); end
    if (next_rcv_seq != 11) begin errors++; $display("ERROR: next_rcv_seq %0d, expected 11", next_rcv_seq); end
    if (bads != 1) begin errors++; $display("ERROR: %0d Bad TLPs, expected 1", bads); end

    $display("=== 5: a 256-byte TLP, MemRds right behind it ===");
    got = 0; naks = 0; acks = 0; bads = 0;
    for (int t = 14; t < NT; t++) begin
      len[t] = (t == 14) ? 36 : 2;
      sq[t]  = seq_num_t'(11 + t - 14);
      for (int w = 0; w < MAXW; w++) words[t][w] = {16'(t), 16'(w), 32'hFACE_0000 + 32'(t * 64 + w)};
      ref_crc(t);
      expect_tlp.push_back(t);
    end
    for (int t = 14; t < NT; t++) begin
      drive(t, t, 1'b0);
      // drive() waits for a negedge first: the next STP a word later at the soonest
      if (t % 2 != 0) @(negedge clk);
    end
    repeat (80) @(negedge clk);
    if (got != NT - 14) begin errors++; $display("ERROR: %0d of %0d TLPs out", got, NT - 14); end
    if (naks != 0) begin errors++; $display("ERROR: %0d Naks, expected none", naks); end
    if (acks != NT - 14) begin errors++; $display("ERROR: %0d Acks, expected %0d", acks, NT - 14); end

    $display("=== 6: one Nak for a bad TLP and those behind it (NAK_SCHEDULED, #44) ===");
    got = 0; naks = 0; acks = 0; bads = 0;
    begin
      s0 = next_rcv_seq;
      for (int t = 0; t < 5; t++) begin
        len[t] = 3 + t;
        sq[t]  = s0 + seq_num_t'(t);
        ref_crc(t);
      end
      drive(0, 4, 1'b1);  // the first bad, four out of sequence
      repeat (20) @(negedge clk);
      if (naks != 1) begin errors++; $display("ERROR: %0d Naks for the first round, expected 1", naks); end
      if (bads != 1) begin errors++; $display("ERROR: %0d Bad TLPs for the first round, expected 1", bads); end
      if (acks != 0) begin errors++; $display("ERROR: %0d Acks for the first round, expected none", acks); end
      // the replay: two good, the third bad, two out of sequence
      expect_tlp.push_back(0);
      expect_tlp.push_back(1);
      drive(0, 1, 1'b0);
      drive(2, 4, 1'b1);
      repeat (20) @(negedge clk);
      if (naks != 2) begin errors++; $display("ERROR: %0d Naks after the second round, expected 2", naks); end
      if (bads != 2) begin errors++; $display("ERROR: %0d Bad TLPs after the second round, expected 2", bads); end
      // corrupt again before a good one: reported, but no Nak
      drive(2, 2, 1'b1);
      repeat (20) @(negedge clk);
      if (naks != 2) begin errors++; $display("ERROR: %0d Naks, expected no third", naks); end
      if (bads != 3) begin errors++; $display("ERROR: %0d Bad TLPs, expected 3", bads); end
      for (int t = 2; t < 5; t++) expect_tlp.push_back(t);
      drive(2, 4, 1'b0);
      repeat (40) @(negedge clk);
      if (got != 5) begin errors++; $display("ERROR: %0d of 5 TLPs out", got); end
      if (acks != 5) begin errors++; $display("ERROR: %0d Acks, expected 5", acks); end
      if (naks != 2) begin errors++; $display("ERROR: %0d Naks at the end, expected 2", naks); end
    end

    $display("  SUMMARY: %0d errors", errors);
    if (errors == 0) $display("  TEST PASSED");
    else $display("  TEST FAILED");
    $finish;
  end
endmodule

// -----------------------------------------------------------------------------
// Project:     openCologne-PCIE
// Description: NLnet-sponsored open-source implementation
// Version:     1.0
// Date:        Nov 27, 2026
// -----------------------------------------------------------------------------
