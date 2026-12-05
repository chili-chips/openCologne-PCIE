// SPDX-FileCopyrightText: 2026 Chili.CHIPS
//
// SPDX-License-Identifier: BSD-3-Clause

//==========================================================================
// openCologne-PCIE * NLnet-sponsored open-source implementation
//--------------------------------------------------------------------------
// Description:
//   rx_framer: finds the packets in the MAC's words. A packet may start at any
//   byte; here it comes out aligned, as it was on the wire, 8 bytes a PCLK,
//   with STP or SDP in byte 0 of its first word. Its length is 8 bytes (a DLLP)
//   or 8 and a multiple of 4 (a TLP: STP, 2 of sequence number, the TLP, 4 of
//   LCRC, END), so END can only be in byte 7 of a word, or in byte 11: in the
//   middle of the next. That one is already seen here, in the word before, so
//   the next packet may start right behind any END, with no word lost.
//
//   A STP or SDP starts a packet wherever it comes, in the middle of another
//   one too: END was lost, and dll_rx drops that TLP.
//==========================================================================

module rx_framer
  import pipe_pkg::*;
  import dll_pkg::*;
(
    input  logic      clk,
    input  logic      reset,

    input  pipe_sym_t rx,      // from the MAC, registered there
    input  logic      rx_err,  // ... a Receiver Error in the word

    output rx_word_t  word
);

  // Plain vectors: Icarus takes no variable part-select of a struct member
  pipe_data_t  rx_data;
  pipe_flags_t rx_k;
  assign rx_data = rx.data;
  assign rx_k    = rx.kcode;

  // Three words: the one that came last, and the two before it. A packet is
  // taken from the oldest on
  pipe_data_t data1, data2;
  logic [1:0] err;  // of the words in data2, data1
  pipe_flags_t end_now, edb_now;  // in the word that came last
  pipe_flags_t end1, edb1;  // in data1
  logic end2_7, edb2_7;  // in data2, byte 7
  pipe_flags_t stp1, sdp1;  // in data1

  // Where the packet starts in data2, one-hot, held through the packet. Three
  // copies, each for a share of the bytes: its fan-out was the DLL's worst
  // path (#15). keep: synthesis must not merge them
  (* keep *)pipe_flags_t at_lo;
  (* keep *)pipe_flags_t at_hi;
  (* keep *)pipe_flags_t at_end;
  pipe_flags_t start1;  // the first STP or SDP in data1
  pipe_flags_t at_next;

  always_comb begin
    for (int b = 0; b < DATA_BYTES; b++) begin
      end_now[b] = rx_k[b] & (rx_data[8*b+:8] == K_END);
      edb_now[b] = rx_k[b] & (rx_data[8*b+:8] == K_EDB);
    end
  end

  always_comb begin
    logic found;
    found  = 1'b0;
    start1 = '0;
    for (int b = 0; b < DATA_BYTES; b++) begin
      start1[b] = ~found & (stp1[b] | sdp1[b]);
      found     = found | stp1[b] | sdp1[b];
    end
    at_next = found ? start1 : at_end;
  end

  // A packet starts in data2
  logic stp2, sdp2;
  always_ff @(posedge clk or posedge reset) begin
    if (reset) begin
      stp2 <= 1'b0;
      sdp2 <= 1'b0;
    end
    else begin
      stp2 <= |(start1 & stp1);
      sdp2 <= |(start1 & sdp1);
    end
  end

  // The 12 bytes from the packet's place on
  logic [3*DATA_WIDTH-1:0] win;
  logic [ 95:0]            bytes;
  logic                    end_7, edb_7, end_11, edb_11;
  logic [23:0]             win_end, win_edb;
  assign                   win     = {rx.data, data1, data2};
  assign                   win_end = {end_now, end1, end2_7, 7'b0};
  assign                   win_edb = {edb_now, edb1, edb2_7, 7'b0};

  always_comb begin
    bytes  = '0;
    end_7  = 1'b0;
    edb_7  = 1'b0;
    end_11 = 1'b0;
    edb_11 = 1'b0;
    for (int b = 0; b < DATA_BYTES; b++) begin
      bytes[31:0] |= win[8*b+:32] & {32{at_lo[b]}};
      bytes[63:32] |= win[8*(b+4)+:32] & {32{at_hi[b]}};
      bytes[95:64] |= win[8*(b+8)+:32] & {32{at_end[b]}};
      end_7 |= win_end[b+7] & at_end[b];
      edb_7 |= win_edb[b+7] & at_end[b];
      end_11 |= win_end[b+11] & at_end[b];
      edb_11 |= win_edb[b+11] & at_end[b];
    end
  end

  // A Receiver Error in a word that holds bytes 0 to 7, or 8 to 11. A word
  // shared with the next packet marks both: PIPE has one RxStatus per word
  logic  err_7, err_11;
  assign err_7  = err[0] | (err[1] & ~at_end[0]);
  assign err_11 = err[1] | (rx_err & (|at_end[7:5]));

  // The packet ends in byte 11
  logic  at_11;
  assign at_11 = (end_11 | edb_11) & ~(end_7 | edb_7);

  always_ff @(posedge clk) begin
    data1 <= rx.data;
    data2 <= data1;
  end

  always_ff @(posedge clk or posedge reset) begin
    if (reset) begin
      err    <= '0;
      end1   <= '0;
      edb1   <= '0;
      end2_7 <= 1'b0;
      edb2_7 <= 1'b0;
      stp1   <= '0;
      sdp1   <= '0;
      at_lo  <= '0;
      at_hi  <= '0;
      at_end <= '0;
      word   <= '0;
    end
    else begin
      for (int b = 0; b < DATA_BYTES; b++) begin
        stp1[b] <= rx_k[b] & (rx_data[8*b+:8] == K_STP);
        sdp1[b] <= rx_k[b] & (rx_data[8*b+:8] == K_SDP);
      end
      err         <= {rx_err, err[1]};
      end1        <= end_now;
      edb1        <= edb_now;
      end2_7      <= end1[7];
      edb2_7      <= edb1[7];
      at_lo       <= at_next;
      at_hi       <= at_next;
      at_end      <= at_next;

      word.stp    <= stp2;
      word.sdp    <= sdp2;
      // END in byte 7 counts, whatever is in byte 11: the packet behind this one may
      // have a symbol there that did not decode, which the PHY makes EDB
      word.end_7  <= end_7 | edb_7;
      word.end_11 <= at_11;
      word.edb    <= edb_7 | (at_11 & edb_11);
      word.err    <= err_7 | (at_11 & err_11);
      word.bytes  <= bytes[87:0];
    end
  end

endmodule : rx_framer

// -----------------------------------------------------------------------------
// Project:     openCologne-PCIE
// Description: NLnet-sponsored open-source implementation
// Version:     1.0
// Date:        Dec 4, 2026
// -----------------------------------------------------------------------------
