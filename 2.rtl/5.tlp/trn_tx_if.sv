// SPDX-FileCopyrightText: 2026 Chili.CHIPS
//
// SPDX-License-Identifier: BSD-3-Clause

//==========================================================================
// openCologne-PCIE * NLnet-sponsored open-source implementation
//--------------------------------------------------------------------------
// Description:
//   trn_tx_if: TLPs from trn_bridge (the SOC) to the TL, in 64-bit beats.
//   Header DW0 is in [63:32]. Derived from the PCIE_2_1 TRN TX bus (UG477);
//   see trn_compat.
//==========================================================================

interface trn_tx_if
  import trn_pkg::*;
();

  trn_dat_t   dat;  // one beat of a TLP

  logic       sof;  // the first beat of a TLP

  logic       eof;  // the last beat of a TLP

  logic       vld;  // a beat is on dat; it moves when vld & rdy

  logic       rdy;  // the TL takes the beat. Low outside DL_Active,
                    // and between TLPs while a largest TLP would
                    // not fit

  trn_words_t free_words;  // free beats in the TX buffer (of 511), freed as
                           // the TL sends them. Below a largest TLP plus 4,
                           // trn_bridge pauses the SOC between TLPs.

  modport src(output dat, sof, eof, vld, input rdy, free_words);  // trn_bridge
  modport dst(input dat, sof, eof, vld, output rdy, free_words);  // the TL
  modport mon(input dat, sof, eof, vld, rdy, free_words);  // a monitor
endinterface : trn_tx_if
// -----------------------------------------------------------------------------
// Project:     openCologne-PCIE
// Description: NLnet-sponsored open-source implementation
// Version:     1.0
// Date:        Nov 5, 2026
// -----------------------------------------------------------------------------
