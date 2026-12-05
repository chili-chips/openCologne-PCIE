// SPDX-FileCopyrightText: 2026 Chili.CHIPS
//
// SPDX-License-Identifier: BSD-3-Clause

//==========================================================================
// openCologne-PCIE * NLnet-sponsored open-source implementation
//--------------------------------------------------------------------------
// Description:
//   Simulation model of the GateMate primitive that the Yosys library has
//   only as a blackbox: CC_USR_RSTN (clk_rst_gen). The others, CC_BUFG and
//   CC_FIFO_40K among them, come from Cologne Chip's cells_sim.v in Yosys.
//==========================================================================

module CC_USR_RSTN (
    output logic USR_RSTN
);
  initial begin
    USR_RSTN = 1'b0;
    #100ns;
    USR_RSTN = 1'b1;
  end
endmodule : CC_USR_RSTN

// -----------------------------------------------------------------------------
// Project:     openCologne-PCIE
// Description: NLnet-sponsored open-source implementation
// Version:     1.0
// Date:        Oct 21, 2026
// -----------------------------------------------------------------------------
