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

module packet_handler
  import pipe_pkg::*;
  import dll_pkg::*;
#(
    localparam int PATTERN_WIDTH = DLLP_W
) (
    input logic      clk,      // Clock
    input logic      reset,    // Asynchronous reset
    input pipe_sym_t rx_sym,   // Received symbols and their K flags
    input logic      rx_err,   // a Receiver Error in the rx_sym word (the MAC: RxStatus)
    input logic      end_lost, // Receive buffer is full but no END is detected

    output logic sdp_detected,  // SDP detected flag
    output logic stp_detected,  // STP detected flag
    output logic end_detected,  // END or EDB detected flag
    output logic nullified,  // with end_detected: the TLP ended with EDB (#29)
    // with end_detected or sdp_detected: a Receiver Error in a word of that
    // TLP or DLLP, from its STP or SDP to its END (PCIe 2.1 3.5.3.1)
    output logic receiver_error,
    output logic [PATTERN_WIDTH-1:0] data_dllp,  // Extracted DLLP
    output pipe_data_t data_tl,  // Data forwarded to Transaction Layer
    output tlp_seq_t sequence_number,  // Sequence number
    output logic [31:0] lcrc,  // Extract LCRC when END symbol detected
    output logic tlp_valid,  // TLP valid signal to Transaction Layer
    output logic tlp_half  // Only the lower half of data_tl is TLP data (last word, 64-bit)
);

  // K characters

  // SDP/STP can now start at any byte
  // Only support 32 and 64-bit data width
  // WIN_WORDS = 2 + ceil(7 / DATA_BYTES)
  localparam int WIN_WORDS = 2 + (7 + DATA_BYTES - 1) / DATA_BYTES;
  // STP on the last byte of the oldest word, then we need at least one word for payload
  // 7 = 2 byte sequence number + 4 byte LCRC + 1 byte END
  localparam int WIN_BYTES = WIN_WORDS * DATA_BYTES;
  localparam int POS_WIDTH = $clog2(WIN_BYTES) + 1;
  localparam int OFF_W = $clog2(DATA_BYTES);  // a byte in the oldest word
  localparam int MAX_TLP_WORDS = (4096 + 16 + 4 + DATA_BYTES - 1) / DATA_BYTES + 1;
  localparam logic HALF_WORDS = (DATA_BYTES == 8);  //  only possible for 64-bit data width

  // Shift registers to store received data, the oldest word is the base of the window
  pipe_data_t rx_data_shift[WIN_WORDS];
  integer     i;

  always_ff @(posedge clk) begin
    rx_data_shift[0] <= rx_sym.data;
    for (i = 1; i < WIN_WORDS; i = i + 1) begin
      rx_data_shift[i] <= rx_data_shift[i-1];
    end
  end

  pipe_flags_t rx_data_k_shift[WIN_WORDS];
  integer j;  // a loop variable of its own: one shared by two always blocks has two drivers
  always_ff @(posedge clk) begin
    rx_data_k_shift[0] <= rx_sym.kcode;
    for (j = 1; j < WIN_WORDS; j = j + 1) begin
      rx_data_k_shift[j] <= rx_data_k_shift[j-1];
    end
  end

  // The Receiver Error flag of each word, as the words: bit a is the word a
  // PCLK old, so the oldest word of the window is bit WIN_WORDS-1
  logic [WIN_WORDS-1:0] rx_err_shift;

  always_ff @(posedge clk or posedge reset) begin
    if (reset) begin
      rx_err_shift <= '0;
    end
    else begin
      rx_err_shift <= {rx_err_shift[WIN_WORDS-2:0], rx_err};
    end
  end

  logic [WIN_BYTES*8-1:0] win;  // flatten out the received window
  logic [  WIN_BYTES-1:0] win_k;  // flatten out the received window control flags

  genvar w;
  generate
    for (w = 0; w < WIN_WORDS; w = w + 1) begin : g_window
      assign win[w*DATA_WIDTH+:DATA_WIDTH] = rx_data_shift[WIN_WORDS-1-w];
    end

    for (w = 0; w < WIN_WORDS; w = w + 1) begin : g_window_k
      assign win_k[w*DATA_BYTES+:DATA_BYTES] = rx_data_k_shift[WIN_WORDS-1-w];
    end
  endgenerate

  // The window, 8 zero bytes longer, so that pick never reads past it
  logic [(WIN_BYTES+8)*8-1:0] win_pad;
  logic [ WIN_BYTES+8-1:0]    win_k_pad;
  assign                      win_pad   = {64'b0, win};
  assign                      win_k_pad = {8'b0, win_k};

  // The 8 bytes from byte b + o of the window on, and the K flag of byte b + o.
  // b is a constant, o a byte in the oldest word (#15): a DATA_BYTES-way mux,
  // not a shifter over the whole window
  // The window is an argument: an assign is sensitive to its arguments only
  function automatic logic [63:0] pick(
      input logic [(WIN_BYTES+8)*8-1:0] v,
      input logic [OFF_W-1:0]           o,
      input int                         b
  );
    return v[8*b+8*int'(o)+:64];
  endfunction

  function automatic pipe_data_t pick_word(
      input logic [(WIN_BYTES+8)*8-1:0] v,
      input logic [OFF_W-1:0]           o,
      input int                         b
  );
    return v[8*b+8*int'(o)+:DATA_WIDTH];
  endfunction

  logic                   in_tlp;  // TLP detected, wait for END
  // the TLP's STP in the oldest word: its data starts TLP_PREFIX_BYTES later
  logic   [    OFF_W-1:0] stp_pos;
  // the first byte the last packet detection did not consume: where the search starts
  logic   [POS_WIDTH-1:0] ptr;
  logic   [         12:0] word_cnt;  // words of the current TLP

  // Lowest SDP/STP at or after ptr in the oldest word
  logic                   start_found;
  logic                   start_is_stp;
  logic   [    OFF_W-1:0] start_pos;
  integer                 p;

  always_comb begin
    start_found  = 1'b0;
    start_is_stp = 1'b0;
    start_pos    = '0;
    for (p = DATA_BYTES - 1; p >= 0; p = p - 1) begin
      // the lowest SDP/STP at or after ptr in the oldest word
      if (p >= ptr && win_k[p] && (win[8*p+:8] == K_SDP || win[8*p+:8] == K_STP)) begin
        start_found  = 1'b1;
        start_is_stp = (win[8*p+:8] == K_STP);
        start_pos    = OFF_W'(p);
      end
    end
  end

  // The 8 bytes from the SDP/STP on, and from the TLP's first data byte on
  logic        [63:0] start_bytes;
  pipe_data_t         start_tlp;
  tlp_prefix_t        prefix;  // STP and the sequence number, when a TLP starts
  assign start_bytes = pick(win_pad, start_pos, 0);
  assign start_tlp   = pick_word(win_pad, start_pos, TLP_PREFIX_BYTES);
  assign prefix      = start_bytes[$bits(tlp_prefix_t)-1:0];

  // In a TLP, its data word starts at stp_pos + TLP_PREFIX_BYTES (Q0)
  localparam int Q0 = TLP_PREFIX_BYTES;
  pipe_data_t tlp_data;  // the data word
  logic [7:0] end_full;  // if the last word is full, END should be here
  logic end_full_k;
  logic [7:0] end_half;  // if the last word is half, END should be here
  logic end_half_k;
  logic [31:0] lcrc_full;  // if the last word is full, LCRC should be here; byte 0 in [31:24]
  logic [31:0] lcrc_half;  // if the last word is half, LCRC should be here
  // stp_pos one-hot, in three copies loaded with it, each for a share of the
  // picks below: a TLP word's low and high half, and the END and LCRC. One
  // binary stp_pos fanned out to all ~200 mux inputs was the DLL's worst
  // path, 12 ns of wire for its first net alone (Goran Mahovlic's
  // duplicated registers, #15). keep: synthesis must not merge them
  (* keep *) logic [DATA_BYTES-1:0] stp_oh_lo;
  (* keep *) logic [DATA_BYTES-1:0] stp_oh_hi;
  (* keep *) logic [DATA_BYTES-1:0] stp_oh_end;

  // the n bytes from byte b + o of the window on, o one-hot: an AND-OR mux
  function automatic logic [63:0] pick_oh(
      input logic [(WIN_BYTES+8)*8-1:0] v,
      input logic [DATA_BYTES-1:0]      oh,
      input int                         b
  );
    logic [63:0] r;
    r = '0;
    for (int o = 0; o < DATA_BYTES; o++) begin
      r = r | (v[8*(b+o)+:64] & {64{oh[o]}});
    end
    return r;
  endfunction

  function automatic logic pick_k_oh(
      input logic [WIN_BYTES+8-1:0] v,
      input logic [DATA_BYTES-1:0]  oh,
      input int                     b
  );
    logic r;
    r = 1'b0;
    for (int o = 0; o < DATA_BYTES; o++) begin
      r = r | (v[b+o] & oh[o]);
    end
    return r;
  endfunction

  logic [DATA_WIDTH/2-1:0] tlp_lo, tlp_hi;  // the TLP word's low and high half
  assign tlp_lo     = (DATA_WIDTH / 2)'(pick_oh(win_pad, stp_oh_lo, Q0));
  assign tlp_hi     = (DATA_WIDTH / 2)'(pick_oh(win_pad, stp_oh_hi, Q0 + DATA_BYTES / 2));

  assign tlp_data   = pipe_data_t'({tlp_hi, tlp_lo});
  assign end_full   = 8'(pick_oh(win_pad, stp_oh_end, Q0 + DATA_BYTES + 4));
  assign end_full_k = pick_k_oh(win_k_pad, stp_oh_end, Q0 + DATA_BYTES + 4);
  assign end_half   = HALF_WORDS ? 8'(pick_oh(win_pad, stp_oh_end, Q0 + 8)) : 8'h00;
  assign end_half_k = HALF_WORDS ? pick_k_oh(win_k_pad, stp_oh_end, Q0 + 8) : 1'b0;
  assign lcrc_full  = lcrc_wire(32'(pick_oh(win_pad, stp_oh_end, Q0 + DATA_BYTES)));
  assign lcrc_half  = lcrc_wire(32'(pick_oh(win_pad, stp_oh_end, Q0 + 4)));

  // A Receiver Error in the window from the oldest word through the one that
  // holds a TLP's END (full or half last word) or a DLLP's END: with the
  // words that were oldest before (tlp_err), every word of the packet. A word
  // shared with the next packet marks both: PIPE has one RxStatus per word
  logic tlp_err;  // in a TLP: a Receiver Error in a word that was oldest
  logic err_to_end_full, err_to_end_half, err_to_dllp_end;

  always_comb begin
    err_to_end_full = 1'b0;
    err_to_end_half = 1'b0;
    err_to_dllp_end = 1'b0;
    for (int a = 0; a < WIN_WORDS; a++) begin  // a: the word's place in the window, 0 the oldest
      if (a <= (int'(stp_pos) + Q0 + DATA_BYTES + 4) / DATA_BYTES) begin
        err_to_end_full = err_to_end_full | rx_err_shift[WIN_WORDS-1-a];
      end
      if (a <= (int'(stp_pos) + Q0 + 8) / DATA_BYTES) begin
        err_to_end_half = err_to_end_half | rx_err_shift[WIN_WORDS-1-a];
      end
      if (a <= (int'(start_pos) + 7) / DATA_BYTES) begin
        err_to_dllp_end = err_to_dllp_end | rx_err_shift[WIN_WORDS-1-a];
      end
    end
  end

  always_ff @(posedge clk or posedge reset) begin
    if (reset) begin
      sdp_detected    <= 1'b0;
      stp_detected    <= 1'b0;
      end_detected    <= 1'b0;
      nullified       <= 1'b0;
      data_dllp       <= {PATTERN_WIDTH{1'b0}};
      data_tl         <= {DATA_WIDTH{1'b0}};
      tlp_valid       <= 1'b0;
      tlp_half        <= 1'b0;
      sequence_number <= '0;
      lcrc            <= 32'b0;
      in_tlp          <= 1'b0;
      stp_pos         <= '0;
      stp_oh_lo       <= '0;
      stp_oh_hi       <= '0;
      stp_oh_end      <= '0;
      ptr             <= {POS_WIDTH{1'b0}};
      word_cnt        <= 13'd0;
      receiver_error  <= 1'b0;
      tlp_err         <= 1'b0;
    end
    else begin
      sdp_detected    <= 1'b0;
      stp_detected    <= 1'b0;
      end_detected    <= 1'b0;
      nullified       <= 1'b0;
      data_dllp       <= {PATTERN_WIDTH{1'b0}};
      data_tl         <= {DATA_WIDTH{1'b0}};
      tlp_valid       <= 1'b0;
      tlp_half        <= 1'b0;
      sequence_number <= '0;
      lcrc            <= 32'b0;
      receiver_error  <= 1'b0;

      if (in_tlp) begin
        word_cnt <= word_cnt + 1'b1;
        // A TLP ends with END, or with EDB when the sender nullified it
        // (PCIe 2.1, 3.5.3.1, #29); EDB is one symbol too, in END's place.
        // Half word TLP:
        if (HALF_WORDS && end_half_k && (end_half == K_END || end_half == K_EDB)) begin
          end_detected   <= 1'b1;
          nullified      <= (end_half == K_EDB);
          receiver_error <= tlp_err | err_to_end_half;
          data_tl        <= {{(DATA_WIDTH / 2) {1'b0}}, tlp_data[DATA_WIDTH/2-1:0]};
          tlp_valid      <= 1'b1;
          tlp_half       <= 1'b1;
          lcrc           <= lcrc_half;
          in_tlp         <= 1'b0;
          // = 4 byte LCRC + 1 byte END + 4 bytes of the last half word - DATA_BYTES
          ptr            <= POS_WIDTH'(stp_pos) + POS_WIDTH'(Q0 + 9 - DATA_BYTES);
        end
        else if (end_full_k && (end_full == K_END || end_full == K_EDB)) begin  // Full word TLP
          end_detected   <= 1'b1;
          nullified      <= (end_full == K_EDB);
          receiver_error <= tlp_err | err_to_end_full;
          data_tl        <= tlp_data;
          tlp_valid      <= 1'b1;
          lcrc           <= lcrc_full;
          in_tlp         <= 1'b0;
          // = 4 byte LCRC + 1 byte END + last word - DATA_BYTES
          ptr            <= POS_WIDTH'(stp_pos) + POS_WIDTH'(Q0 + 5);
        end
        else if (end_lost || word_cnt == 13'(MAX_TLP_WORDS)) begin
          // TLP is too long or END is lost
          in_tlp <= 1'b0;
          ptr    <= {POS_WIDTH{1'b0}};
        end
        else begin  // Extract normal payload
          data_tl   <= tlp_data;
          tlp_valid <= 1'b1;
          tlp_err   <= tlp_err | rx_err_shift[WIN_WORDS-1];  // the oldest word, a word of the TLP
        end
      end
      else if (start_found && start_is_stp) begin  // TLP
        stp_detected    <= 1'b1;
        sequence_number <= {prefix.rsvd, prefix.seq_hi, prefix.seq_lo};
        data_tl         <= start_tlp;
        tlp_valid       <= 1'b1;
        in_tlp          <= 1'b1;
        stp_pos         <= start_pos;
        stp_oh_lo       <= DATA_BYTES'(1) << start_pos;
        stp_oh_hi       <= DATA_BYTES'(1) << start_pos;
        stp_oh_end      <= DATA_BYTES'(1) << start_pos;
        word_cnt        <= 13'd1;
        tlp_err         <= rx_err_shift[WIN_WORDS-1];  // the STP's word
      end
      else if (start_found) begin  // DLLP
        sdp_detected <= 1'b1;
        data_dllp <= start_bytes[PATTERN_WIDTH-1:0];
        receiver_error <= err_to_dllp_end;
        ptr <= POS_WIDTH'(start_pos) + POS_WIDTH'(8 - DATA_BYTES);  // DLLP is always 8 bytes
      end
      else begin
        // nothing
        ptr <= (ptr >= POS_WIDTH'(DATA_BYTES)) ? ptr - POS_WIDTH'(DATA_BYTES) : {POS_WIDTH{1'b0}};
      end
    end
  end

endmodule

// -----------------------------------------------------------------------------
// Project:     openCologne-PCIE
// Description: NLnet-sponsored open-source implementation
// Version:     1.0
// Date:        Jul 11, 2026
// -----------------------------------------------------------------------------
