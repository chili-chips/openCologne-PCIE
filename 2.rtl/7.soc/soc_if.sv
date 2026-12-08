// SPDX-FileCopyrightText: 2026 Chili.CHIPS
//
// SPDX-License-Identifier: BSD-3-Clause

//==========================================================================
// openCologne-PCIE * NLnet-sponsored open-source implementation
//--------------------------------------------------------------------------
// Description:
//   eduSOC's bus: one request at a time, a valid/ready handshake.
//    - The master raises vld with addr, we and wdat, and holds all of them
//      unchanged until rdy. A transfer is a clock with vld and rdy both 1.
//    - we: byte write enables. Any set: a write; none: a read, whose data
//      comes on rdat with rdy.
//    - A slave answers in one clock or more; the fabric (soc_fabric)
//      answers every address, so no master waits for ever.
//==========================================================================

interface soc_if
  import soc_pkg::*;
(
    input logic arst_n,  // reset, active low: asserts at once, releases on clk
    input logic clk
);

  logic      vld;  // a request
  logic      rdy;  // its answer: the transfer
  soc_addr_t addr;
  soc_we_t   we;
  soc_data_t wdat;
  soc_data_t rdat;

  modport MST(output vld, addr, we, wdat, input arst_n, clk, rdy, rdat);
  modport SLV(input arst_n, clk, vld, addr, we, wdat, output rdy, rdat);

endinterface : soc_if

// -----------------------------------------------------------------------------
// Project:     openCologne-PCIE
// Description: NLnet-sponsored open-source implementation
// -----------------------------------------------------------------------------
