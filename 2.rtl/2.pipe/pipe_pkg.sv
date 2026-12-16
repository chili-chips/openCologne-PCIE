// SPDX-FileCopyrightText: 2026 Chili.CHIPS
//
// SPDX-License-Identifier: BSD-3-Clause

//==========================================================================
// openCologne-PCIE * NLnet-sponsored open-source implementation
//--------------------------------------------------------------------------
// Description:
//   pipe_pkg: the datapath width, the PIPE and SerDes word types, the K
//   codes, and the coded fields of the PIPE (pipe_if), named, so a waveform
//   viewer shows them: the PowerDown states and the RxStatus codes.
//==========================================================================

package pipe_pkg;

  // The datapath: 8 symbols, 64 bits, per PCLK, for every layer from the PIPE up
  localparam int DATA_BYTES = 8;
  localparam int DATA_WIDTH = DATA_BYTES * 8;

  // verilog_format: off  (Verible does not align typedefs)
  typedef logic [DATA_WIDTH-1:0] pipe_data_t;   // a PCLK word
  typedef logic [DATA_BYTES-1:0] pipe_flags_t;  // one bit per symbol: K, comma, errors
  // verilog_format: on

  // A PCLK word with its K flags
  typedef struct packed {
    pipe_data_t  data;   // [71:8]
    pipe_flags_t kcode;  // [7:0]  per symbol: 1 = K (control) symbol
  } pipe_sym_t;

  // From the SerDes: the symbols and, per symbol, its decoder's flags
  typedef struct packed {
    pipe_data_t  data;      // [87:24]
    pipe_flags_t kcode;     // [23:16] K symbol
    pipe_flags_t disp_err;  // [15:8] disparity error
    pipe_flags_t dec_err;   // [7:0]  8b/10b decode error (not in table)
  } serdes_rx_t;

  // To the SerDes
  typedef struct packed {
    pipe_flags_t bad;        // [81:74] per symbol: send an invalid code (error injection, phy_top)
    pipe_sym_t   sym;        // [73:2]
    logic        elec_idle;  // [1]
    logic        detect_rx;  // [0]    receiver detection
  } serdes_tx_t;

  // Error injection (top_pkg PLUS_ERR_INJ): the code group a symbol marked bad
  // goes out as, the SerDes's 8b/10b encoder bypassed for it (DS1001 Fig. 2.34:
  // bit 9 DISPMODE, bit 8 DISPVAL, [7:0] TX_DATA). 1100001110 in line order (bit 0
  // first), as pcieVHost's FAULT_TX_BAD_CODE: in neither column for any byte or K
  // symbol, five ones (the running disparity stays), no comma with any symbol
  // around it. Its [7:0] are D3.6, a neutral code: a SerDes that moves its
  // running disparity over a bypassed byte as if it had coded it keeps it too
  localparam logic [9:0] INJ_CODE10 = 10'h1C3;

  // PowerDown[1:0]; we use P0 and P1
  typedef enum logic [1:0] {
    P0  = 2'd0,
    P0S = 2'd1,
    P1  = 2'd2,
    P2  = 2'd3
  } power_state_e;

  // 8b/10b control symbols (K codes), PCIe Base 2.1 table 4-1
  // The K symbols by their 8b/10b name Kx.y: y in bits [7:5], x in [4:0]
  localparam logic [7:0] K28_0 = {3'd0, 5'd28};
  localparam logic [7:0] K28_1 = {3'd1, 5'd28};
  localparam logic [7:0] K28_2 = {3'd2, 5'd28};
  localparam logic [7:0] K28_3 = {3'd3, 5'd28};
  localparam logic [7:0] K28_5 = {3'd5, 5'd28};
  localparam logic [7:0] K23_7 = {3'd7, 5'd23};
  localparam logic [7:0] K27_7 = {3'd7, 5'd27};
  localparam logic [7:0] K29_7 = {3'd7, 5'd29};
  localparam logic [7:0] K30_7 = {3'd7, 5'd30};

  typedef enum logic [7:0] {
    K_SKP = K28_0,  // SKiP, 8'h1C
    K_FTS = K28_1,  // Fast Training Sequence, 8'h3C
    K_SDP = K28_2,  // Start of DLLP, 8'h5C
    K_IDL = K28_3,  // electrical IDLe, 8'h7C
    K_COM = K28_5,  // COMma, 8'hBC
    K_PAD = K23_7,  // PAD, 8'hF7
    K_STP = K27_7,  // Start of TLP, 8'hFB
    K_END = K29_7,  // END, 8'hFD
    K_EDB = K30_7   // EnD-Bad (nullified TLP), 8'hFE
  } k_symbol_e;

  // RxStatus[2:0]; our PHY reports RX_OK, RX_DETECTED,
  // DECODE_ERR and DISP_ERR (2.pipe/README.md)
  typedef enum logic [2:0] {
    RX_OK        = 3'd0,  // P1: receiver not detected
    SKP_ADDED    = 3'd1,
    SKP_REMOVED  = 3'd2,
    RX_DETECTED  = 3'd3,
    DECODE_ERR   = 3'd4,  // 8b/10b decode error, maybe also disparity
    EB_OVERFLOW  = 3'd5,
    EB_UNDERFLOW = 3'd6,
    DISP_ERR     = 3'd7
  } rx_status_e;

endpackage : pipe_pkg

// -----------------------------------------------------------------------------
// Project:     openCologne-PCIE
// Description: NLnet-sponsored open-source implementation
// Version:     1.0
// Date:        Nov 3, 2026
// -----------------------------------------------------------------------------
