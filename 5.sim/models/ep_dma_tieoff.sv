// SPDX-FileCopyrightText: 2026 Chili.CHIPS
//
// SPDX-License-Identifier: BSD-3-Clause

//==========================================================================
// openCologne-PCIE * NLnet-sponsored open-source implementation
//--------------------------------------------------------------------------
// Description:
//   ep_dma_tieoff: the tie-off of pcie_top's DMA user streams for the
//   benches (5.sim tb, openPCIE's ocp_ep), as in top. With loopback 0 the
//   Reader's data is dropped and the Writer gets none.
//==========================================================================

module ep_dma_tieoff (
    axis_if.slave  dma_src,  // the Reader's data, dropped
    axis_if.master dma_snk   // the Writer's data: none
);

  assign dma_src.tready = 1'b1;
  assign dma_snk.tdata  = '0;
  assign dma_snk.tkeep  = '1;
  assign dma_snk.tuser  = '0;
  assign dma_snk.tlast  = 1'b1;
  assign dma_snk.tvalid = 1'b0;

endmodule : ep_dma_tieoff

// -----------------------------------------------------------------------------
// Project:     openCologne-PCIE
// Description: NLnet-sponsored open-source implementation
// Version:     1.0
// Date:        April 2025
// -----------------------------------------------------------------------------
