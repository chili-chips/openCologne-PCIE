// SPDX-FileCopyrightText: 2026 Chili.CHIPS
//
// SPDX-License-Identifier: BSD-3-Clause

//==========================================================================
// openCologne-PCIE * NLnet-sponsored open-source implementation
//--------------------------------------------------------------------------
// Description:
//   dma_frame_rom: the DMA test's logos (top_pkg DMA_TEST_LOGOS), 7,680
//   bytes, read-only block RAM with two read ports: a for the generator, b
//   for the checker, so one copy serves both. Its data is
//   dma_frame_logo_pkg, made by make-logos.py. A read takes one clock; with
//   en low, q holds.
//==========================================================================

module dma_frame_rom
  import dma_frame_pkg::*;
(
    input  logic        clk,
    input  logic        a_en,
    input  logic [12:0] a_addr,
    output logic [ 7:0] a_q,
    input  logic        b_en,
    input  logic [12:0] b_addr,
    output logic [ 7:0] b_q
);

  logic [7:0] mem[FT_ROM_BYTES];

  initial begin  // the whole array at once: Yosys maps it to 2 CC_BRAM_40K
    mem = FT_ROM;
  end

  // block RAM: no reset on its read registers
  always_ff @(posedge clk) begin
    if (a_en) begin
      a_q <= mem[a_addr];
    end
  end

  always_ff @(posedge clk) begin
    if (b_en) begin
      b_q <= mem[b_addr];
    end
  end

endmodule : dma_frame_rom

// -----------------------------------------------------------------------------
// Project:     openCologne-PCIE
// Description: NLnet-sponsored open-source implementation
// Version:     1.0
// Date:        Dec 17, 2026
// -----------------------------------------------------------------------------
