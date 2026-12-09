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
  // the 12 (with PLUS_DMA_ADDR64): README.md, Access Performance for our core

  // BAR2: Burst PIO in hardware (hw_pio on BAR2): MemWr and MemRd served from
  // block RAM, with no CPU. 0 (default): BAR2 not implemented (reads 0, not writable)
`ifdef PCIE_LITEX
  localparam bit PLUS_BAR2_BURSTPIO = 1'b1;  // LiteX: Burst PIO on BAR2 (#39 level 2)
`else
  localparam bit PLUS_BAR2_BURSTPIO = 1'b0;
`endif

  // BAR1: a hw_pio there too (the 3-BAR configuration). 0 (default): BAR1 not
  // implemented
`ifdef PCIE_LITEX
  localparam bit PLUS_BAR1_PIO = 1'b0;  // LiteX: LitePCIe uses BAR0 only
`else
  localparam bit PLUS_BAR1_PIO = 1'b0;
`endif

<<<<<<< HEAD
  // DMA in hardware (LitePCIe DMA, #39): bus-master MemRd/MemWr. Run on a
  // board (Raspberry Pi CM5, LitePCIe's driver, #58). 0 (default, by
  // decision: the default build stays small): no DMA
  localparam bit PLUS_DMA = 1'b0;
=======
  // DMA in hardware (LitePCIe DMA, #39): bus-master MemRd/MemWr. 0 (default): no DMA
`ifdef PCIE_LITEX
  localparam bit PLUS_DMA = 1'b0;  // LiteX: LitePCIe brings its own DMA
`else
  localparam bit PLUS_DMA = 1'b0;
`endif
>>>>>>> a222895 (Update top_pkg.sv format)

  // DMA with 64-bit host addresses (PLUS_DMA), as LitePCIe's address_width 64:
  // a descriptor's address [63:32] comes with its table_we write, and the
  // driver needs DMA_ADDR_WIDTH 64 in its soc.h. For hosts with RAM above
  // 4 GB, e.g. a Raspberry Pi CM5. A request at 4 GB or above gets a 4-DW
  // header, one below it a 3-DW header (Base 2.1, 2.2.4.1). Cost, full build:
  // +809 CPE_LT, +193 CPE_FF, +4 RAM_HALF (a second CC_FIFO_40K per table);
  // PCLK 32.96 MHz against 36.40, one seed each (2026-12-08, README table). The DMA's MB/s
  // stay the same: a 4-DW header is 4 bytes more a TLP (1.4% of the line at
  // MPS 256), and the DMA does not fill the line. 0 (default): 32-bit
  // addresses, 3-DW headers only
  localparam bit PLUS_DMA_ADDR64 = 1'b0;

  // FIFOs in GateMate's own block RAM FIFO controller (CC_FIFO_40K, DS1001
  // 2.4.9): its pointers and flags, no fabric logic for them. 0: the FIFO
  // logic in the fabric, around a plain block RAM. 1 (default) is tried on
  // hardware (Raspberry Pi CM5, LitePCIe's driver, #58); 0 is not yet: it is
  // lint clean and runs the DMA benches (run-regression.sh: dma-*-fab)
  localparam bit PLUS_CC_FIFO_HM = 1'b1;

  // The CPU. 1: eduBOS5 and its firmware (soc_top) answer BAR0, the Singular
  // PIO. 0 (default): a pure hardware endpoint, no CPU, no SOC: a hw_pio on
  // BAR0 and msi_doorbell do in hardware what the firmware does for the host
  // (4 KB PIO memory aliased over BAR0, the MSI doorbell, fw_pass)
`ifdef PCIE_LITEX
  // LiteX: BAR0 and the Completions go to trn_bridge, on to LitePCIe, as with
  // the CPU (pcie_core g_cpu); no hw_pio on BAR0, no msi_doorbell. soc_top is
  // not built: pcie_litex_top has no SOC
  localparam bit PLUS_EDUBOS5 = 1'b1;
`else
  localparam bit PLUS_EDUBOS5 = 1'b0;
`endif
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

  // BAR2 prefetchable (PCIe 2.1, 7.5.2.1): reads have no side effects and writes
  // may be merged, so Linux gives user space a write-combined mapping
  // (resource2_wc): 64-byte writes, no kernel driver. A prefetchable BAR must be
  // 64-bit (same section): BAR2 and BAR3. 1 (default): when BAR2 is RAM only
  // (BAR2_SOC_IF 0); never with soc_if, whose registers may have read side
  // effects. 0: 32-bit, non-prefetchable. BAR0 and BAR1 stay so: BAR0 holds the
  // MSI doorbell, the DMA registers or the firmware; a 64-bit BAR1 would take
  // BAR2's slot
  localparam bit BAR2_PREFETCH = 1'b1;
  localparam bit BAR2_PF = PLUS_BAR2_BURSTPIO & BAR2_PREFETCH & ~BAR2_SOC_IF;  // in effect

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

  // BAR sizes, 2^N bytes; memory BARs, 32-bit and non-prefetchable, except
  // BAR2 with BAR2_PF. BAR0: the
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

  localparam int DMA_ADDR_W = 32 + 32 * PLUS_DMA_ADDR64;  // a host address, bits: 32 or 64
  typedef logic [DMA_ADDR_W-1:0] dma_addr_t;

  // ---- PHY --------------------------------------------------------------------------

  // The CC_SERDES PLL calibration (BISC): the floor of its charge pump, in steps
  // of 8 (8: 64). 8 suits the ulx5-PCIe-1x card in a Raspberry Pi CM5, found by
  // Goran Mahovlic: with 4 most loads settled on the floor (32) and the EP
  // received errors, 5 of 27 loads clean; with 8, 25 of 25, BER < 1.4e-13.
  // The ULX5M-M2 card was proven with 4; 8 is untested there. A GateMate to
  // GateMate pair also did better with 4. phy_top's PLL_BISC_CP_MIN
  localparam logic [4:0] PHY_BISC_CP_MIN       = 5'h8;

  // ---- MAC --------------------------------------------------------------------------

  localparam int         MAC_DETECT_TIMEOUT_US = 12000;  // Detect.Quiet: 12 ms (4.2.6.1.1)

endpackage : top_pkg

// -----------------------------------------------------------------------------
// Project:     openCologne-PCIE
// Description: NLnet-sponsored open-source implementation
// Version:     1.0
// Date:        Dec 7, 2026
// -----------------------------------------------------------------------------
