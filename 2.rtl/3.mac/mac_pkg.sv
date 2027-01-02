// SPDX-FileCopyrightText: 2026 Chili.CHIPS
//
// SPDX-License-Identifier: BSD-3-Clause

//==========================================================================
// openCologne-PCIE * NLnet-sponsored open-source implementation
//--------------------------------------------------------------------------
// Description:
//   mac_pkg: the MAC's constants and types, shared with mac_if, the DLL and
//   the link counters: the LTSSM states (named, so a waveform viewer shows
//   them), the TS fields, the SKP interval and the scrambler.
//==========================================================================

package mac_pkg;
  import pipe_pkg::*;

  // The LTSSM's states (ltssm)
  typedef enum logic [3:0] {
    DETECT_QUIET            = 4'd0,
    DETECT_ACTIVE           = 4'd1,
    POLLING_ACTIVE          = 4'd2,
    POLLING_CONFIG          = 4'd3,
    CONFIG_LINKWIDTH_START  = 4'd4,
    CONFIG_LINKWIDTH_ACCEPT = 4'd5,
    POLLING_P0              = 4'd6,   // a receiver is there; the PHY on its way to P0 (#12)
    CONFIG_LANENUM_ACCEPT   = 4'd7,   // ... and Lanenum.Wait
    CONFIG_COMPLETE         = 4'd8,
    CONFIG_IDLE             = 4'd9,
    L0                      = 4'd10,
    RECOVERY_RCVRLOCK       = 4'd11,
    RECOVERY_RCVRCFG        = 4'd12,
    RECOVERY_IDLE           = 4'd13,
    HOT_RESET               = 4'd14,  // the host's Hot Reset (4.2.6.11)
    DISABLED                = 4'd15   // the host's Disable Link (4.2.6.9)
  } ltssm_state_e;

  // The states in which packets may come (ltssm pkt_en; dll_top). The host
  // sends packets as soon as it is in L0, maybe before we are. So the Idle
  // states take them (#37). Recovery.RcvrLock takes what was on its way when
  // we left L0 (4.2.6.4.1, note b)
  function automatic logic pkt_state(input ltssm_state_e s);
    return (s == L0) | (s == CONFIG_IDLE) | (s == RECOVERY_IDLE) | (s == RECOVERY_RCVRLOCK);
  endfunction

  // ---- TS1 and TS2 (PCIe 2.1, Tables 4-2, 4-3) ---------------------------------------
  // The identifiers (symbols 6 to 15), and as seen with inverted polarity
  localparam logic [7:0] TS1_ID       = 8'h4A;  // D10.2
  localparam logic [7:0] TS2_ID       = 8'h45;  // D5.2
  localparam logic [7:0] TS1_ID_INV   = 8'hB5;
  localparam logic [7:0] TS2_ID_INV   = 8'hBA;

  localparam logic [7:0] TS_RATE_2G5  = 8'h02;  // data rate identifier: 2.5 GT/s
  // Training Control, symbol 5 (Tables 4-2, 4-3): its bits
  localparam int         CTRL_HOT_RST = 0;      // Hot Reset
  localparam int         CTRL_DIS_LNK = 1;      // Disable Link
  localparam int         CTRL_DIS_SCR = 3;      // Disable Scrambling

  // The first word of one, symbol 0 (COM) in the low byte. The second is all
  // identifiers
  typedef struct packed {
    logic [15:0] id;     // [63:48] symbols 6 and 7
    logic [7:0]  ctrl;   // [47:40] symbol 5: Training Control
    logic [7:0]  rate;   // [39:32] symbol 4: data rate identifier
    logic [7:0]  n_fts;  // [31:24] symbol 3
    logic [7:0]  lane;   // [23:16] symbol 2: Lane number
    logic [7:0]  link;   // [15:8] symbol 1: Link number
    logic [7:0]  com;    // [7:0]  symbol 0: COM
  } ts_word0_t;

  // A received Ordered Set that is not SKP: a pulse each (mac_rx to ltssm)
  typedef struct packed {
    logic       eios;       // [23]   an EIOS: COM, IDL (4.2.4.2)
    logic       valid;      // [22]
    logic       ts1;        // [21]
    logic       ts2;        // [20]
    logic       inv;        // [19]   a TS1 or TS2 in inverted polarity
    logic       hot_reset;  // [18]   its Training Control bits: Hot Reset
    logic       dis_link;   // [17]   ... Disable Link
    logic       dis_scr;    // [16]   ... Disable Scrambling
    logic [7:0] link;       // [15:8]
    logic [7:0] lane;       // [7:0]
  } rx_os_t;

  // The numbers in the TSs we send, with their K flags (PAD is a K symbol).
  // Also the Training Control bits we set
  typedef struct packed {
    logic       hot_reset;  // [19]
    logic       dis_link;   // [18]
    logic       link_pad;   // [17]
    logic       lane_pad;   // [16]
    logic [7:0] link;       // [15:8]
    logic [7:0] lane;       // [7:0]
  } ts_num_t;

  // What mac_tx sends
  typedef enum logic [2:0] {
    TX_IDLE = 3'd0,
    TX_TS1  = 3'd1,
    TX_TS2  = 3'd2,
    TX_DATA = 3'd3,  // the DLL's words
    TX_EIOS = 3'd4   // Electrical Idle Ordered Sets (4.2.4.2)
  } tx_sel_e;

  // Symbols from a SKP Ordered Set to the next, at least (4.2.7.1)
  localparam int SKP_INTERVAL = 1180;

  // ---- Scrambling (4.2.3): x^16 + x^5 + x^4 + x^3 + 1 ------------------------------------
  typedef logic [15:0] lfsr_t;
  localparam lfsr_t SCR_POLY = 16'h0039;
  localparam lfsr_t SCR_SEED = 16'hFFFF;

  // The LFSR n bits on. For constants only
  function automatic lfsr_t scr_serial(input lfsr_t s, input int n);
    for (int i = 0; i < n; i++) begin
      s = {s[14:0], 1'b0} ^ (s[15] ? SCR_POLY : '0);
    end
    return s;
  endfunction

  // The key: data bit i of a word is XORed with the LFSR's top bit, i bits on.
  // The LFSR is linear. So each bit of the key, and of the LFSR a word on, is the
  // XOR of some bits of the LFSR now. Constant masks pick them
  typedef logic [DATA_WIDTH-1:0][15:0] scr_rows_t;

  function automatic scr_rows_t scr_rows(input logic next);
    scr_rows_t rows;
    lfsr_t     row;
    lfsr_t     col;
    rows = '0;
    for (int i = 0; i < (next ? 16 : DATA_WIDTH); i++) begin
      for (int j = 0; j < 16; j++) begin
        col    = scr_serial(lfsr_t'(1) << j, next ? DATA_WIDTH : i);
        row[j] = next ? col[i%16] : col[15];
      end
      rows[i] = row;
    end
    return rows;
  endfunction

  localparam scr_rows_t SCR_KEY_ROWS  = scr_rows(1'b0);
  localparam scr_rows_t SCR_NEXT_ROWS = scr_rows(1'b1);

  function automatic pipe_data_t scr_key(input lfsr_t s);
    pipe_data_t r;
    for (int i = 0; i < DATA_WIDTH; i++) begin
      r[i] = ^(s & SCR_KEY_ROWS[i]);
    end
    return r;
  endfunction

  function automatic lfsr_t scr_next(input lfsr_t s);
    lfsr_t r;
    for (int i = 0; i < 16; i++) begin
      r[i] = ^(s & SCR_NEXT_ROWS[i]);
    end
    return r;
  endfunction

  // Behind a COM: the key, and the LFSR so many symbols on
  localparam pipe_data_t SCR_SEED_KEY = scr_key(SCR_SEED);

  typedef logic [DATA_BYTES-1:0][15:0] scr_after_t;
  function automatic scr_after_t scr_after_seed();
    scr_after_t r;
    for (int n = 0; n < DATA_BYTES; n++) begin
      r[n] = scr_serial(SCR_SEED, 8 * n);
    end
    return r;
  endfunction
  localparam scr_after_t SCR_SEED_AFTER = scr_after_seed();

endpackage : mac_pkg

// -----------------------------------------------------------------------------
// Project:     openCologne-PCIE
// Description: NLnet-sponsored open-source implementation
// Version:     1.0
// Date:        Dec 7, 2026
// -----------------------------------------------------------------------------
