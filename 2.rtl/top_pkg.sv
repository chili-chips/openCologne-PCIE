// SPDX-FileCopyrightText: 2026 Chili.CHIPS
//
// SPDX-License-Identifier: BSD-3-Clause

//==========================================================================
// openCologne-PCIE * NLnet-sponsored open-source implementation
//--------------------------------------------------------------------------
// Description:
//   The design's global settings, in one place. The blocks import this package
//   and read them here: no parameter passes down through the hierarchy. A
//   parameter stays only on a leaf a design instantiates at several sizes (a
//   counter width, a queue depth) or a bench overrides (DETECT_TIMEOUT_US).
//==========================================================================

package top_pkg;

  // ---- Features -------------------------------------------------------------------
  // The default build is the smallest: PLUS_EDUBOS5, PLUS_BAR2_BURSTPIO and
  // PLUS_DMA all 0. The full build sets all three. Size and speed of each of
  // the 8: README.md, Access Performance for our core

  // BAR2: Burst PIO in hardware (hw_pio on BAR2): MemWr and MemRd served from
  // block RAM, with no CPU. 0 (default): BAR2 not implemented (reads 0, not writable)
  localparam bit PLUS_BAR2_BURSTPIO = 1'b0;

  // BAR1: a hw_pio there too (the 3-BAR configuration). 0 (default): BAR1 not
  // implemented
  localparam bit PLUS_BAR1_PIO = 1'b0;

  // DMA in hardware (LitePCIe DMA, #39): bus-master MemRd/MemWr. 0 (default): no DMA
  localparam bit PLUS_DMA = 1'b0;

  // FIFOs in GateMate's own block RAM FIFO controller (CC_FIFO_40K, DS1001
  // 2.4.9): its pointers and flags, no fabric logic for them. 0: the FIFO
  // logic in the fabric, around a plain block RAM. Not yet tried on hardware
  localparam bit PLUS_CC_FIFO_HM = 1'b1;

  // The CPU. 1: eduBOS5 and its firmware (soc_top) answer BAR0, the Singular
  // PIO. 0 (default): a pure hardware endpoint, no CPU, no SOC: a hw_pio on
  // BAR0 and msi_doorbell do in hardware what the firmware does for the host
  // (4 KB PIO memory aliased over BAR0, the MSI doorbell, fw_pass)
  localparam bit PLUS_EDUBOS5 = 1'b0;
  localparam bit PLUS_BAR0_PIO = ~PLUS_EDUBOS5;  // the hw_pio of BAR0: without the CPU

  // msi_doorbell, BAR0 without the CPU, as the firmware (3.sw/EP/main.c): the
  // MSI doorbell, BAR0 offset [15:7] (0xF80, 32 DWs); the host address the
  // doorbell's DW goes to before the MSI (openPCIE_BFM ep_msi.h EP_MSI_MARKER)
  localparam logic [8:0] BAR0_DOORBELL = 9'h01F;
  localparam logic [31:0] BAR0_MSI_MARKER = 32'h0020_0000;

  // ---- hw_pio: PIO in hardware, one per BAR -----------------------------------------
  // On BAR0 without the CPU (PLUS_EDUBOS5 0), on BAR1 with PLUS_BAR1_PIO, on
  // BAR2 with PLUS_BAR2_BURSTPIO. Each has BARn_RAM_KB of block RAM and, with
  // BARn_SOC_IF, a soc_if bus to the user's logic (pcie_top):
  //   BARn_SOC_IF 0: the RAM, aliased over the whole BAR window; no soc_if
  //   BARn_SOC_IF 1: the RAM from the start of the window, soc_if for the rest
  //                  of it; BARn_RAM_KB 0: the whole window on soc_if
  // BARn_RAM_KB is a power of 2; with BARn_SOC_IF 1, 0 or 4 and up: a TLP never
  // crosses a 4 KB boundary (Base Specification 2.2.7), so never the RAM's end
  localparam int BAR0_RAM_KB = 4;  // as the firmware's PIO memory
  localparam bit BAR0_SOC_IF = 1'b0;
  localparam int BAR1_RAM_KB = 4;
  localparam bit BAR1_SOC_IF = 1'b0;
  localparam int BAR2_RAM_KB = 64;  // the whole window
  localparam bit BAR2_SOC_IF = 1'b0;

  // ---- SOC --------------------------------------------------------------------------

  // eduBOS5 pipeline. 0: 3-stage, its register file in block RAM (GateMate
  // has no LUT RAM, #41). 1: 2-stage, register file in flip-flops (the build
  // before 2026-11-24). 1 costs +1,026 CC_DFF and +640 CC_MX4 (+7.8% cells,
  // Yosys 2026-12-02; Fmax not measured), and makes the firmware PIO ~30%
  // faster: MemWr 32 DW 29 -> 21 us, MemRd 1 DW 16 -> 11 us (run-soc.sh cpl)
  localparam bit SOC_CPU_2STAGE = 1'b0;

  // CSR reads (experimental). 0: through the CSR's output register. 1: the
  // CSR answers in the request cycle, without that register
  localparam bit SOC_CSR_RD_COMB = 1'b0;

  // ---- Configuration space: IDs, BARs ------------------------------------------

  // IDs. Vendor: 0x1397, Cologne Chip Designs GmbH, approved by Cologne Chip;
  // the others are ours. The RC model expects the same (5.sim/usercode/a7rc_ep.h)
  localparam logic [15:0] PCIE_VENDOR_ID = 16'h1397;
  localparam logic [15:0] PCIE_DEVICE_ID = 16'hCC00;
  localparam logic [7:0] PCIE_REVISION_ID = 8'h00;
  localparam logic [23:0] PCIE_CLASS_CODE = 24'hFF0000;  // unassigned class
  localparam logic [15:0] PCIE_SUBSYS_VENDOR_ID = 16'h0000;
  localparam logic [15:0] PCIE_SUBSYS_ID = 16'hCABA;

  // Max_Payload_Size Supported, bytes: 128 or 256. The host sets the size in use,
  // at most this (Device Control); the buffers below hold this one
  localparam int PCIE_MPS_BYTES = 256;

  // BAR sizes, 2^N bytes; 32-bit, non-prefetchable memory BARs. BAR0: the
  // firmware's PIO window (4 KB of SOC RAM, aliased over the BAR). At 64 KB
  // a BAR hit compares 16 address bits, 4 fewer than at 4 KB (timing)
  localparam int BAR0_SIZE_BITS = 16;
  localparam int BAR1_SIZE_BITS = 12;  // PLUS_BAR1_PIO
  localparam int BAR2_SIZE_BITS = 16;  // PLUS_BAR2_BURSTPIO

  // ---- Buffers --------------------------------------------------------------------

  localparam int RETRY_ADDR_WIDTH = 9;  // DLL retry buffer, 2^N x 64 bit: 14 TLPs at 9
  // TL posted/completion queue, 2^N x 64 bit. 9 takes the same block RAM as 7,
  // and holds all that can come: the posted credits (dll_pkg INIT_PH, INIT_PD:
  // 144 words) and the Completions of the DMA's reads, which have infinite
  // credits (4 x 512 bytes, at worst 64 a CplD: 320 words)
  localparam int TL_P_ADDR_W = 9;
  localparam int TL_NP_ADDR_W = 6;  // TL non-posted queue, 2^N x 64 bit

  // ---- DMA (PLUS_DMA) ---------------------------------------------------------------

  localparam int DMA_TAGS = 4;  // reads outstanding
  localparam int DMA_MAX_DW = 128;  // largest MRd, DWs: Max_Read_Request_Size 512 bytes
  // Completion Timeout counter: 2^N PCLKs a step, 2 to 3 steps: 17 to 25 ms at
  // 18 (dma_tags)
  localparam int DMA_TO_W = 18;
  localparam int DMA_TABLE_DEPTH = 256;  // descriptors a table, as LitePCIe's
  localparam int DMA_FIFO_DEPTH = 256;  // the Writer's data FIFO, 64-bit words
  localparam int DMA_TX_BURST = 4;  // dma_tx: DMA TLPs a turn on TX
  localparam int DMA_TX_WINDOW = 4;  // ... clocks the TX side is back below

  typedef logic [$clog2(DMA_TABLE_DEPTH + 1)-1:0] dma_level_t;  // a table level, 0 .. DEPTH

  // ---- MAC --------------------------------------------------------------------------

  localparam int MAC_DETECT_TIMEOUT_US = 12000;  // Detect.Quiet: 12 ms (4.2.6.1.1)

endpackage : top_pkg

// -----------------------------------------------------------------------------
// Project:     openCologne-PCIE
// Description: NLnet-sponsored open-source implementation
// Version:     1.0
// Date:        Dec 7, 2026
// -----------------------------------------------------------------------------
