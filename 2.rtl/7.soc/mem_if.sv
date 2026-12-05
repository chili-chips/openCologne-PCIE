// SPDX-FileCopyrightText: 2026 Chili.CHIPS
//
// SPDX-License-Identifier: BSD-3-Clause

//==========================================================================
// openCologne-PCIE * NLnet-sponsored open-source implementation
//--------------------------------------------------------------------------
// Description:
//   mem_if: the CPU's memory bus inside soc_top.
//==========================================================================

interface mem_if;
  // CPU memory bus inside soc_top: the CPU (eduBOS5 or the VProc
  // model) issues a request, the RAM or the CSR block answers it.
  logic        valid;
  logic [31:0] addr;
  logic [31:0] wdata;
  logic [ 3:0] wstrb;  // 0 = read
  logic        ready;
  logic [31:0] rdata;

  modport cpu(output valid, addr, wdata, wstrb, input ready, rdata);
  // A target sees the request only; the SOC muxes ready/rdata of all targets.
  modport target(input valid, addr, wdata, wstrb);
endinterface : mem_if
// -----------------------------------------------------------------------------
// Project:     openCologne-PCIE
// Description: NLnet-sponsored open-source implementation
// Version:     1.0
// Date:        April 2025
// -----------------------------------------------------------------------------
