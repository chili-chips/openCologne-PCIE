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
//   dll_pkg: the constants and types of the Data Link Layer, shared by its
//   modules, dll_if and the Transaction Layer (tl_pkg imports it).
//==========================================================================

package dll_pkg;

  import pipe_pkg::*;  // pipe_data_t


  localparam int LCRC_W = 32;  // a TLP's LCRC

  // Data Link Control and Management State Machine (DLCMSM)
  typedef enum logic [2:0] {
    DL_INACTIVE = 3'd0,
    DL_INITFC1  = 3'd1,
    DL_INITFC2  = 3'd2,
    DL_ACTIVE   = 3'd3
  } dl_state_e;

  // The errors the DLL detects (PCIe 2.1, Table 6-2 and 6-3), each a one-PCLK
  // pulse to the TL, which logs and signals them (6.2.5). All Correctable but
  // the Data Link Protocol Error, Fatal without AER
  typedef struct packed {
    logic receiver;         // [5]   Receiver Error: an 8b/10b error in a TLP or DLLP
    logic bad_tlp;          // [4]   Bad TLP: a bad LCRC, out of sequence, or cut short
    logic bad_dllp;         // [3]   Bad DLLP: a bad CRC
    logic replay_rollover;  // [2]   REPLAY_NUM Rollover
    logic replay_timeout;   // [1]   Replay Timer Timeout
    logic protocol;         // [0]   Data Link Protocol Error: an Ack/Nak for a TLP never sent
  } dl_err_t;

  // More of what the DLL does, a one-PCLK pulse each: no errors to log, but the
  // link counters (link_counters) count them
  typedef struct packed {
    logic nak_rcvd;  // [2]   a Nak received
    logic nak_sent;  // [1]   a Nak sent
    logic dup_tlp;   // [0]   a duplicate TLP received, Acked and dropped
  } dl_ev_t;

  // DLLP Type[7:6]: the flow-control DLLPs, and the rest
  typedef enum logic [1:0] {
    DLLP_OTHER    = 2'd0,  // Ack, Nak, PM, vendor: Type[5:4] tells them apart
    DLLP_INITFC1  = 2'd1,
    DLLP_UPDATEFC = 2'd2,
    DLLP_INITFC2  = 2'd3
  } dllp_type_e;

  // Flow-control credits: header and data, as in InitFC and UpdateFC
  typedef logic [7:0] fc_hdr_t;
  typedef logic [11:0] fc_data_t;

  // A TLP beat between the TL and the DLL: one word and its place in the TLP
  typedef struct packed {
    logic       valid;  // [67]
    logic       first;  // [66]
    logic       last;   // [65]
    logic       half;   // [64]   last word is one DW (TX). Unused: RX always 0, TL never reads it
    pipe_data_t data;   // [63:0]
  } tlp_beat_t;

  // A TLP's sequence number (12 bits)
  typedef logic [11:0] seq_num_t;

  // Half the credit counter spaces: the limit checks of PCIe 2.1 2.6.1
  localparam fc_hdr_t         FC_HDR_HALF  = 8'd128;
  localparam fc_data_t        FC_DATA_HALF = 12'd2048;

  // The K flags of a DLLP's 8 symbols: SDP first, END last
  localparam logic     [ 7:0] DLLP_K       = 8'b1000_0001;

  // ---- LCRC: polynomial 04C11DB7, seed all ones (PCIe 2.1, 3.5.2.1) ----------------
  localparam logic     [31:0] LCRC_POLY    = 32'h04C1_1DB7;
  typedef logic [LCRC_W-1:0] lcrc_t;

  // The serial LFSR over n bytes, bit 0 of byte 0 first. For constants only
  function automatic lcrc_t lcrc_serial(input lcrc_t crc, input pipe_data_t data, input int n);
    for (int i = 0; i < n * 8; i++) begin
      crc = {crc[LCRC_W-2:0], 1'b0} ^ ((crc[LCRC_W-1] ^ data[i]) ? LCRC_POLY : '0);
    end
    return crc;
  endfunction

  // Chained byte-serial stages synthesize as a deep chain (#15). But the LFSR is
  // linear: bit j after n bytes is the XOR of some of the data bits. The masks
  // that pick them are constants, so each bit is one balanced XOR tree
  typedef logic [LCRC_W-1:0][DATA_WIDTH-1:0] lcrc_rows_t;

  function automatic lcrc_rows_t lcrc_rows(input int n);
    lcrc_rows_t rows;
    lcrc_t      cols [DATA_WIDTH];
    pipe_data_t row;
    for (int i = 0; i < DATA_WIDTH; i++) begin
      cols[i] = (i < n * 8) ? lcrc_serial('0, pipe_data_t'(1) << i, n) : '0;
    end
    for (int j = 0; j < LCRC_W; j++) begin
      for (int i = 0; i < DATA_WIDTH; i++) begin
        row[i] = cols[i][j];
      end
      rows[j] = row;
    end
    return rows;
  endfunction

  localparam lcrc_rows_t LCRC_ROWS     = lcrc_rows(DATA_BYTES);
  localparam lcrc_rows_t LCRC_ROWS_SEQ = lcrc_rows(2);

  function automatic lcrc_t lcrc_tree(input pipe_data_t data, input lcrc_rows_t rows);
    lcrc_t r;
    for (int j = 0; j < LCRC_W; j++) begin
      r[j] = ^(data & rows[j]);
    end
    return r;
  endfunction

  // The state as the first 4 data bytes see it: it goes through the same tree
  // as they do, XORed into them, so there is no second tree for the state
  function automatic lcrc_t lcrc_rev(input lcrc_t crc);
    lcrc_t r;
    for (int i = 0; i < LCRC_W; i++) begin
      r[i] = crc[LCRC_W-1-i];
    end
    return r;
  endfunction

  // The next state, after a whole word, or after its low half only (the last DW
  // of a TLP): that takes the place of the last 4 bytes, behind 4 that are 0
  function automatic lcrc_t lcrc_next(input lcrc_t crc, input pipe_data_t data, input logic half);
    lcrc_t lo;
    lo = data[31:0] ^ lcrc_rev(crc);
    return lcrc_tree(half ? {lo, 32'b0} : {data[63:32], lo}, LCRC_ROWS);
  endfunction

  // The state after the sequence number, with which a TLP starts
  localparam lcrc_t LCRC_SEED_2 = lcrc_serial('1, '0, 2);
  function automatic lcrc_t lcrc_seed(input seq_num_t seq);
    return LCRC_SEED_2 ^ lcrc_tree(pipe_data_t'({seq[7:0], 4'h0, seq[11:8]}), LCRC_ROWS_SEQ);
  endfunction

  // The LCRC as it goes out, its first bit in [0]: the state, inverted
  function automatic logic [31:0] lcrc_on_wire(input lcrc_t crc);
    return ~lcrc_rev(crc);
  endfunction

  // A received TLP's first word has STP in byte 0. It counts as 0 here, so the
  // state before it is the one that a byte of 0 takes to all ones
  function automatic lcrc_t lcrc_before_0(input lcrc_t crc);
    for (int i = 0; i < 8; i++) begin
      crc = {crc[0], (crc[31:1] ^ (crc[0] ? LCRC_POLY[31:1] : 31'b0))};
    end
    return crc;
  endfunction
  localparam lcrc_t LCRC_STP     = lcrc_before_0('1);

  // What the state must be in the word where END is seen. The LCRC on the wire is
  // the state, inverted: taken in, it makes every feedback bit 1, so a good TLP
  // leaves a constant behind (and a nullified one, whose LCRC is not inverted,
  // 0). END in byte 7: all 4 bytes are in, and END taken as 0. END in byte 11:
  // one byte is in; the other 3 are compared with the state
  localparam lcrc_t LCRC_GOOD_7  = lcrc_serial('0, 64'hFFFF_FFFF, 5);
  localparam lcrc_t LCRC_GOOD_11 = lcrc_serial('0, 64'hFF, 1);

  function automatic lcrc_t lcrc_expect(
      input logic        end_7,
      input logic        edb,
      input logic [23:0] rest
  );
    lcrc_t good;
    good = end_7 ? LCRC_GOOD_7 : (LCRC_GOOD_11 ^ {24'hFF_FFFF, 8'h00});
    return (edb ? '0 : good) ^ (end_7 ? '0 : lcrc_rev({8'h00, rest}));
  endfunction

  // The CRC of a DLLP's 4 bytes, as on the wire: x^16 + x^12 + x^3 + x + 1, seed
  // all ones (3.5.2.2)
  localparam logic [15:0] DLLP_CRC_POLY = 16'h100B;
  localparam logic [15:0] DLLP_CRC_SEED = 16'hFFFF;
  function automatic logic [15:0] dllp_crc(input logic [31:0] d);
    logic [15:0] c;
    logic [15:0] r;
    c = DLLP_CRC_SEED;
    for (int i = 0; i < 32; i++) begin
      c = {c[14:0], 1'b0} ^ ((c[15] ^ d[i]) ? DLLP_CRC_POLY : 16'h0000);
    end
    for (int i = 0; i < 16; i++) begin
      r[i] = ~c[15-i];
    end
    return r;
  endfunction

  // ---- Received packets (rx_framer, dll_rx) --------------------------------------
  // A word of a packet, as on the wire: STP or SDP in byte 0 of its first one.
  // bytes has 3 more than the word's 8: those up to an END in byte 11
  typedef struct packed {
    logic        stp;     // [93]   a TLP starts
    logic        sdp;     // [92]   a DLLP starts
    logic        end_7;   // [91]   END or EDB in byte 7
    logic        end_11;  // [90]   ... in byte 11, the middle of the next word
    logic        edb;     // [89]   ... it is EDB
    logic        err;     // [88]   a Receiver Error in the packet's share of these bytes
    logic [87:0] bytes;   // [87:0] byte 0 in [7:0]
  } rx_word_t;

  // A TLP on the wire starts with STP and its sequence number, byte 0 (STP)
  // first; the sequence number is MSB first, so it comes in two parts
  typedef struct packed {
    logic [7:0] seq_lo;  // [23:16] byte 2: sequence number [7:0]
    logic [3:0] rsvd;    // [15:12] byte 1
    logic [3:0] seq_hi;  // [11:8] byte 1: sequence number [11:8]
    logic [7:0] stp;     // [7:0]  byte 0: STP
  } tlp_prefix_t;

  // The credits InitFC1 and InitFC2 advertise: the TL's receive buffers, used by
  // the DLL (InitFC) and the TL (flow control); 0 = infinite
  localparam fc_hdr_t  INIT_PH   = 8'd8;
  localparam fc_data_t INIT_PD   = 12'd64;  // 4 MemWr of 256 bytes (Max_Payload_Size)

  localparam fc_hdr_t  INIT_NPH  = 8'd8;
  localparam fc_data_t INIT_NPD  = 12'd8;

  localparam fc_hdr_t  INIT_CPLH = 8'd0;
  localparam fc_data_t INIT_CPLD = 12'd0;

  // Flow-control credit class
  typedef enum logic [1:0] {
    FC_P    = 2'd0,
    FC_NP   = 2'd1,
    FC_CPL  = 2'd2,
    FC_RSVD = 2'd3   // reserved: not a credit class
  } fc_class_e;

  // The other DLLPs: Type bits [5:4] when packet_type is DLLP_OTHER
  typedef enum logic [1:0] {
    DLLP_ACK    = 2'd0,  // 0000_0000
    DLLP_NAK    = 2'd1,  // 0001_0000
    DLLP_PM     = 2'd2,  // 0010_0xxx
    DLLP_VENDOR = 2'd3   // 0011_0000
  } dllp_other_e;

  // Type bits [5:4]: the credit class of an FC DLLP, or which other DLLP
  typedef union packed {
    fc_class_e   fc;     // [1:0]
    dllp_other_e other;  // [1:0]
  } dllp_sub_t;

  // Credits, as InitFC and UpdateFC carry them
  typedef struct packed {
    fc_hdr_t  hdr;   // [19:12]
    fc_data_t data;  // [11:0]
  } fc_cred_t;

  // A flow-control DLLP between the DLL and the TL
  typedef struct packed {
    logic       valid;        // [24]
    dllp_type_e packet_type;  // [23:22]
    fc_class_e  update_type;  // [21:20]
    fc_cred_t   cred;         // [19:0]
  } fc_dllp_t;

  // A DLLP on the wire, as the 8 symbols the MAC moves: byte 0 (Type) first.
  // Bytes go out byte 0 first but a field is MSB first within its bytes, so
  // HdrFC, DataFC and the Ack/Nak sequence number come in two parts
  typedef struct packed {
    dllp_type_e packet_type;  // [7:6]
    dllp_sub_t  update_type;  // [5:4]
    logic       rsvd0;        // [3]
    logic [2:0] vc;           // [2:0]
  } dllp_type_byte_t;

  typedef struct packed {
    logic [7:0] datafc_lo;  // [23:16] byte 3: DataFC[7:0]
    logic [1:0] hdrfc_lo;   // [15:14] byte 2: HdrFC[1:0]
    logic [1:0] rsvd1;      // [13:12]
    logic [3:0] datafc_hi;  // [11:8] byte 2: DataFC[11:8]
    logic [1:0] rsvd0;      // [7:6]
    logic [5:0] hdrfc_hi;   // [5:0]  byte 1: HdrFC[7:2]
  } dllp_fc_body_t;

  typedef struct packed {
    logic [7:0] seq_lo;  // [23:16] byte 3: sequence number [7:0]
    logic [3:0] rsvd1;   // [15:12]
    logic [3:0] seq_hi;  // [11:8] byte 2: sequence number [11:8]
    logic [7:0] rsvd0;   // [7:0]  byte 1
  } dllp_acknak_body_t;

  typedef union packed {
    dllp_fc_body_t     fc;      // [23:0] InitFC, UpdateFC
    dllp_acknak_body_t acknak;  // [23:0] Ack, Nak
  } dllp_body_t;

  typedef struct packed {
    logic [7:0]      end_k;  // [63:56] END
    logic [15:0]     crc;    // [55:40]
    dllp_body_t      body;   // [39:16] bytes 1..3
    dllp_type_byte_t dtype;  // [15:8] byte 0
    logic [7:0]      sdp;    // [7:0]  SDP
  } dllp_wire_t;

endpackage

// -----------------------------------------------------------------------------
// Project:     openCologne-PCIE
// Description: NLnet-sponsored open-source implementation
// Version:     1.0
// Date:        Nov 3, 2026
// -----------------------------------------------------------------------------
