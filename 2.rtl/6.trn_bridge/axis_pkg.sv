// SPDX-FileCopyrightText: 2026 Chili.CHIPS
//
// SPDX-License-Identifier: BSD-3-Clause

//==========================================================================
// openCologne-PCIE * NLnet-sponsored open-source implementation
//--------------------------------------------------------------------------
// Description:
//   Sideband (axis_if tuser) of the SOC <-> pcie_core streams. Bits as in the
//   AMD PCIE_2_1 AXI interface (UG477 tables 2-9, 2-10).
//==========================================================================

package axis_pkg;

  import trn_pkg::*;  // bar_hit_t

  // tkeep of a 64-bit beat: both DWs, or only DW0 in [31:0]
  localparam logic [7:0] KEEP_ALL = 8'hFF;
  localparam logic [7:0] KEEP_LO  = 8'h0F;

  // s_axis_tx_tuser (UG477 table 2-9)
  typedef struct packed {
    logic src_dsc;   // [3]   source discontinue
    logic str;       // [2]   streamed
    logic err_fwd;   // [1]   error forward (poison)
    logic ecrc_gen;  // [0]   generate ECRC: ignored, the TL has no ECRC
  } tx_tuser_t;

  // m_axis_rx_tuser on the 64-bit interface (UG477 table 2-10); is_sof and
  // is_eof ([21:10]) are 128-bit only. trn_rx drives bar_hit, the rest 0.
  typedef struct packed {
    logic     rsvd;      // [9]
    bar_hit_t bar_hit;   // [8:2]
    logic     err_fwd;   // [1]
    logic     ecrc_err;  // [0]
  } rx_tuser_t;

endpackage : axis_pkg

// -----------------------------------------------------------------------------
// Project:     openCologne-PCIE
// Description: NLnet-sponsored open-source implementation
// Version:     1.0
// Date:        April 2025
// -----------------------------------------------------------------------------
