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
    pipe_sym_t sym;        // [73:2]
    logic      elec_idle;  // [1]
    logic      detect_rx;  // [0]    receiver detection
  } serdes_tx_t;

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

endpackage

// -----------------------------------------------------------------------------
// Project:     openCologne-PCIE
// Description: NLnet-sponsored open-source implementation
// Version:     1.0
// Date:        Nov 3, 2026
// -----------------------------------------------------------------------------
