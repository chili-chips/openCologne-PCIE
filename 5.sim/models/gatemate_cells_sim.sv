// SPDX-FileCopyrightText: 2026 Chili.CHIPS
//
// SPDX-License-Identifier: BSD-3-Clause

//==========================================================================
// openCologne-PCIE * NLnet-sponsored open-source implementation
//--------------------------------------------------------------------------
// Description:
//   Simulation models of the GateMate primitives that clk_rst_gen uses and
//   the Yosys library has only as blackboxes: CC_USR_RSTN, CC_BUFG.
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

module CC_BUFG (
    input  logic I,
    output logic O
);
  assign O = I;
endmodule : CC_BUFG

// -----------------------------------------------------------------------------
// Project:     openCologne-PCIE
// Description: NLnet-sponsored open-source implementation
// Version:     1.0
// Date:        Oct 21, 2026
// -----------------------------------------------------------------------------
