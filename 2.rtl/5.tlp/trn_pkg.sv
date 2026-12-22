// SPDX-FileCopyrightText: 2026 Chili.CHIPS
//
// SPDX-License-Identifier: BSD-3-Clause

//==========================================================================
// openCologne-PCIE * NLnet-sponsored open-source implementation
//--------------------------------------------------------------------------
// Description:
//   trn_pkg: widths and DW order of TRN, between the TL and trn_bridge.
//   TRN is the transaction interface of AMD's PCIE_2_1 (UG477 in 0.doc/2.rtl).
//   TRN carries header DW0 in [63:32]; the TL and AXI-Stream carry it in [31:0].
//==========================================================================

package trn_pkg;
  import top_pkg::*;  // PCIE_MPS_BYTES, PLUS_BAR1_PIO

  // TRN / AXI-Stream width. Set here once; interfaces and modules use it.
  localparam int TRN_DATA_W = 64;

  // one beat on trn_tx_if / trn_rx_if
  typedef logic [TRN_DATA_W-1:0] trn_dat_t;

  // The TL's TX buffer: 2^TRN_TX_ADDR_W - 1 beats (511). Its word (tl_txq_t,
  // 79 bits) takes one 40K block RAM in SDP mode (512 x 80) at any depth up
  // to 512, so 9 costs no more than less.
  localparam int TRN_TX_ADDR_W     = 9;

  // The largest TLP in beats: a 4-DW header plus Max_Payload_Size Supported
  // (34 beats at 256 bytes)
  localparam int TRN_TLP_MAX_BEATS = (4 + PCIE_MPS_BYTES / 4) * 32 / TRN_DATA_W;

  // free beats in the TX buffer, 0 to 2^TRN_TX_ADDR_W - 1
  typedef logic [TRN_TX_ADDR_W-1:0] trn_words_t;

  // a count of largest TLPs, 6 bits like tbuf_av: enough up to TRN_TX_ADDR_W 10
  typedef logic [5:0] trn_tlps_t;

  // the largest TLPs that fit in free_words: UG477 tbuf_av (trn_compat)
  function automatic trn_tlps_t trn_tlps_fit(input trn_words_t free_words);
    return trn_tlps_t'(free_words / trn_words_t'(TRN_TLP_MAX_BEATS));
  endfunction

  // BAR hit (UG477 rx_bar_hit): a bit per BAR, and the expansion ROM
  typedef struct packed {
    logic       rom;  // [6]
    logic [5:0] bar;  // [5:0] BAR0..5
  } bar_hit_t;

  // BARs above BAR0 that the TL marks for a hw_pio (tl_rxq_t, tl_app_user_t):
  // [0] BAR2, [1] BAR1 only with PLUS_BAR1_PIO (a wider queue RAM). Neither:
  // BAR0.
  localparam int PIO_HIT_W = 1 + PLUS_BAR1_PIO;
  typedef logic [PIO_HIT_W-1:0] pio_hit_t;

  // TRN <-> TL / AXI-Stream: the two DWs of a word change places
  function automatic trn_dat_t trn_dw_swap(input trn_dat_t d);
    return {d[31:0], d[63:32]};
  endfunction

endpackage : trn_pkg

// -----------------------------------------------------------------------------
// Project:     openCologne-PCIE
// Description: NLnet-sponsored open-source implementation
// Version:     1.0
// Date:        April 2025
// -----------------------------------------------------------------------------
