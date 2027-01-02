// SPDX-FileCopyrightText: 2026 Chili.CHIPS
//
// SPDX-License-Identifier: BSD-3-Clause

//==========================================================================
// openCologne-PCIE * NLnet-sponsored open-source implementation
//--------------------------------------------------------------------------
// Description:
//   soc_pkg: the types of the SOC bus, soc_if (a copy of eduBOS5's). Only
//   "The bus" section of eduBOS5's soc_pkg (2.rtl/3.eduSOC), as it is
//   there: the rest of that package is eduSOC's own (its clock, memory
//   sizes, address map, video and debug options).
//==========================================================================

package soc_pkg;

  //--------------------------------------
  // The bus (soc_if)
  //--------------------------------------
  localparam int SOC_ADDRW = 32;
  localparam int SOC_DATAW = 32;
  localparam int SOC_BYTES = SOC_DATAW / 8;      // 4
  localparam int SOC_ADDRL = $clog2(SOC_BYTES);  // 2

  typedef logic [SOC_ADDRW-1:SOC_ADDRL] soc_addr_t;  // a word address

  typedef logic [SOC_BYTES-1:0] soc_we_t;  // byte write enables; none: a read

  typedef logic [SOC_DATAW-1:0] soc_data_t;

endpackage : soc_pkg

// -----------------------------------------------------------------------------
// Project:     openCologne-PCIE
// Description: NLnet-sponsored open-source implementation
// -----------------------------------------------------------------------------
