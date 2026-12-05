// SPDX-FileCopyrightText: 2026 Chili.CHIPS
//
// SPDX-License-Identifier: BSD-3-Clause

//==========================================================================
// openCologne-PCIE * NLnet-sponsored open-source implementation
//--------------------------------------------------------------------------
// Description:
//   TLPs from the TL to trn_bridge (the SOC), in 64-bit beats, header DW0 in
//   [63:32]: MWr and MRd that hit BAR0, and all completions. Derived from the
//   PCIE_2_1 TRN RX bus (UG477), see trn_compat
//==========================================================================

interface trn_rx_if
  import trn_pkg::*;
();

  trn_dat_t dat;  // one beat of a TLP

  logic     eof;  // the last beat of a TLP. No sof: the first beat after
                  // eof, or after reset, starts the next TLP

  logic     vld;  // a beat is on dat; it moves when vld & rdy

  logic     rdy;  // trn_bridge takes the beat. The TL holds a TLP at its
                  // first beat until rdy, so a TLP always starts whole

  logic     bar2;  // the TLP is a MWr or MRd to BAR2, on all its beats (UG477
                   // trn_rbar_hit[2]); 0 without PLUS_BAR2_BURSTPIO

  modport src(output dat, eof, vld, bar2, input rdy);  // the TL
  modport dst(input dat, eof, vld, bar2, output rdy);  // trn_bridge
  modport mon(input dat, eof, vld, bar2, rdy);  // a monitor
endinterface : trn_rx_if
// -----------------------------------------------------------------------------
// Project:     openCologne-PCIE
// Description: NLnet-sponsored open-source implementation
// Version:     1.0
// Date:        Nov 5, 2026
// -----------------------------------------------------------------------------
