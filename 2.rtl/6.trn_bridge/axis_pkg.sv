// SPDX-FileCopyrightText: 2026 Chili.CHIPS
//
// SPDX-License-Identifier: BSD-3-Clause

//==========================================================================
// openCologne-PCIE * NLnet-sponsored open-source implementation
//--------------------------------------------------------------------------
// Description:
//   AXI-Stream sideband of the SOC <-> pcie_core streams (axis_if tuser), as
//   the AMD PCIE_2_1 AXI interface defines it (UG477 tables 2-9, 2-10).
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

  // m_axis_rx_tuser on the 64-bit interface (UG477 table 2-10); bits [21:10]
  // (is_sof, is_eof) exist on the 128-bit interface only -- on 64 bits the
  // end of a packet is tlast. trn_rx drives it 0: the SOC does not read it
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
