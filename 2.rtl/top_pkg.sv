// SPDX-FileCopyrightText: 2026 Chili.CHIPS
//
// SPDX-License-Identifier: BSD-3-Clause

//==========================================================================
// openCologne-PCIE * NLnet-sponsored open-source implementation
//--------------------------------------------------------------------------
// Description:
//   top_pkg: the design's global settings. Blocks import it; no parameter
//   passes down the hierarchy, except on a leaf used at several sizes (a
//   counter width, a queue depth) or one a bench overrides (DETECT_TIMEOUT_US).
//==========================================================================

package top_pkg;

  // ---- Features -------------------------------------------------------------------
  // Default: the smallest build, PLUS_EDUBOS5, PLUS_BAR2_BURSTPIO and PLUS_DMA
  // 0; the full build sets all three. Size and speed of all 12 (with
  // PLUS_DMA_ADDR64): README.md, Access Performance for our core

  // BAR2: Burst PIO in hardware (hw_pio), no CPU. 0: BAR2 not implemented
  localparam bit PLUS_BAR2_BURSTPIO = 1'b0;

  // BAR1: a hw_pio there too (the 3-BAR configuration). 0: not implemented
  localparam bit PLUS_BAR1_PIO = 1'b0;

  // DMA in hardware (LitePCIe DMA, #39): bus-master MemRd/MemWr, run on a
  // Raspberry Pi CM5 with LitePCIe's driver (#58). 0: no DMA
  localparam bit PLUS_DMA = 1'b0;

  // DMA with 64-bit host addresses, as LitePCIe's address_width 64 (the
  // driver's soc.h: DMA_ADDR_WIDTH 64), for hosts with RAM above 4 GB (CM5).
  // A descriptor's address [63:32] comes with its table_we write; a request
  // at 4 GB or above gets a 4-DW header (2.2.4.1). Its cost in logic and PCLK:
  // 4.build/README.md. Same MB/s: 4 bytes more a TLP, and the
  // DMA does not fill the line. 0: 32-bit addresses, 3-DW headers only
  localparam bit PLUS_DMA_ADDR64 = 1'b0;

  // DMA test, with PLUS_DMA (#58): a generator of moving pictures in front of
  // the DMA Writer, a checker behind the Reader, every pixel checked, both
  // ways at full rate (8.dma/test/dma_frame_test.sv; 6.test dma-frame-test).
  // After Goran Mahovlic's PLUS_DMA_FRAMESRC (Intergalaktik). 0: no logic
  localparam bit PLUS_DMA_TEST = 1'b0;

  // ... with five logos in its pictures: a ROM of 7,680 bytes (4 RAM_HALF),
  // shared by generator and checker. 0: the plain test, no ROM
  localparam bit DMA_TEST_LOGOS = 1'b1;

  // SPI tap, with PLUS_DMA: a copy of the DMA loopback's data, out on the
  // JTAG pins as SPI, for the demos (8.dma/test/README.md). It takes the JTAG
  // pins until the next power-up. 0: no logic
  localparam bit PLUS_DMA_SPI = 1'b0;

  // FIFOs in GateMate's block RAM FIFO controller (CC_FIFO_40K, DS1001
  // 2.4.9), no fabric logic for pointers and flags. 0: the FIFO logic in the
  // fabric, around a plain block RAM. 1 is tried on hardware (#58); 0 only
  // in the DMA benches (run-regression.sh: dma-*-fab)
  localparam bit PLUS_CC_FIFO_HM = 1'b1;

  // Error injection, a test of the host (#58): on its command the EP corrupts
  // the first transmission of one TLP in N (mode 1: an LCRC bit, mode 2: an
  // invalid 8b/10b symbol); the host must Nak and count each. Controlled in
  // the Vendor-Specific Capability, revision 5 (6.test README). 0: no logic,
  // revision 4
  localparam bit PLUS_ERR_INJ = 1'b0;

  // The CPU. 1: eduBOS5 and its firmware (soc_top) answer BAR0. 0: no CPU or
  // SOC; a hw_pio on BAR0 and msi_doorbell do what the firmware does
  // With the CPU, BAR0 is slow: about 30 us a 128-byte write. Host block
  // writes into it during DMA hold the posted credits, and by D2a the host's
  // Completions for our DMA reads wait behind them: H2C fell from 210 to
  // 9 MB/s in simulation (5.sim rtl-bar-dma). Bulk writes go to BAR2; BAR0
  // takes control writes only while DMA runs
  localparam bit PLUS_EDUBOS5 = 1'b0;
  localparam bit PLUS_BAR0_PIO = ~PLUS_EDUBOS5;  // the hw_pio of BAR0: without the CPU

  // msi_doorbell, as the firmware (3.sw/EP/main.c): the doorbell, BAR0 offset
  // [15:7] (0xF80, 32 DWs); the host address its DW goes to before the MSI
  // (openPCIE_BFM ep_msi.h EP_MSI_MARKER)
  localparam logic [8:0] BAR0_DOORBELL = 9'h01F;
  localparam logic [31:0] BAR0_MSI_MARKER = 32'h0020_0000;

  // ---- hw_pio: PIO in hardware, one per BAR -----------------------------------------
  //   BARn_SOC_IF 0: BARn_RAM_KB of RAM, aliased over the BAR window
  //   BARn_SOC_IF 1: the RAM from the window's start, soc_if (pcie_top) for
  //                  the rest; BARn_RAM_KB 0: the whole window on soc_if
  // BARn_RAM_KB is a power of 2; with BARn_SOC_IF 1, 0 or 4 and up: a TLP never
  // crosses a 4 KB boundary (2.2.7), so never the RAM's end
  localparam int BAR0_RAM_KB = 4;  // as the firmware's PIO memory
  localparam bit BAR0_SOC_IF = 1'b0;
  localparam int BAR1_RAM_KB = 4;
  localparam bit BAR1_SOC_IF = 1'b0;
  localparam int BAR2_RAM_KB = 4;  // what all the tests use, aliased over the window
  localparam bit BAR2_SOC_IF = 1'b0;

  // BAR2 prefetchable, so 64-bit with BAR3 (7.5.2.1): Linux gives user space
  // a write-combined mapping (resource2_wc). 1: when BAR2 is RAM only, never
  // with soc_if. 0: 32-bit, non-prefetchable, as BAR0 and BAR1 (5.tlp README)
  localparam bit BAR2_PREFETCH = 1'b1;
  localparam bit BAR2_PF = PLUS_BAR2_BURSTPIO & BAR2_PREFETCH & ~BAR2_SOC_IF;  // in effect

  // ---- SOC --------------------------------------------------------------------------

  // eduBOS5 pipeline. 0: 3-stage, register file in block RAM (GateMate has
  // no LUT RAM, #41). 1: 2-stage, register file in flops: +1,026 CC_DFF, +640
  // CC_MX4 (+7.8% cells, 2026-12-02), firmware PIO ~30% faster: MemWr 32 DW
  // 29 -> 21 us, MemRd 1 DW 16 -> 11 us (run-soc.sh cpl)
  localparam bit SOC_CPU_2STAGE = 1'b0;

  // CSR reads (experimental). 0: through the CSR's output register. 1: the
  // CSR answers in the request cycle, without that register
  localparam bit SOC_CSR_RD_COMB = 1'b0;

  // ---- Configuration space: IDs, BARs ------------------------------------------

  // IDs. Vendor 0x1397: Cologne Chip, with its approval; the rest are ours.
  // The RC model expects the same (5.sim/usercode/a7rc_ep.h)
  localparam logic [15:0] PCIE_VENDOR_ID = 16'h1397;
  localparam logic [15:0] PCIE_DEVICE_ID = 16'hCC00;
  localparam logic [7:0] PCIE_REVISION_ID = 8'h00;
  localparam logic [23:0] PCIE_CLASS_CODE = 24'hFF0000;  // unassigned class
  localparam logic [15:0] PCIE_SUBSYS_VENDOR_ID = 16'h0000;
  localparam logic [15:0] PCIE_SUBSYS_ID = 16'hCABA;

  // BAR sizes, 2^N bytes. BAR0: the PIO window (4 KB of RAM, aliased). At
  // 64 KB a BAR hit compares 16 address bits, 4 fewer than at 4 KB (timing)
  localparam int BAR0_SIZE_BITS = 16;
  localparam int BAR1_SIZE_BITS = 12;  // PLUS_BAR1_PIO
  localparam int BAR2_SIZE_BITS = 16;  // PLUS_BAR2_BURSTPIO

  // ---- Sizes: one knob --------------------------------------------------------------
  // PLUS_MPS512B: Max_Payload_Size Supported 512 bytes, for hosts that allow
  // it (a Raspberry Pi CM5; 2.rtl/8.dma/README.md, Pick your host); 0: 256. Fewer headers a
  // byte, +2 RAM_HALF for the retry buffer. The host sets the size in use
  // (Device Control), and its Max_Read_Request_Size (MRRS). The rest follows:
  //
  //   | Setting            | 0    | 1    | What for                                      |
  //   |--------------------|------|------|-----------------------------------------------|
  //   | PCIE_MPS_BYTES     | 256  | 512  | largest TLP with data, both ways              |
  //   | RETRY_ADDR_WIDTH   | 9    | 10   | DLL retry buffer: 14 / 15 largest TLPs        |
  //   | DMA_RD_BUF_BYTES   | 2048 | 2048 | Reader: bytes of reads in flight              |
  //   | DMA_TAGS           | 8    | 8    | ... slots, one read each, at most             |
  //   | DMA_RD_MAX_DW      | 128  | 64   | largest read: 512 / 256 bytes, MRRS if less   |
  //   |                    |      |      | ... so 4 / 8 slots at MRRS 512                |
  //   | DMA_TX_BURST_BYTES | 1536 | 1536 | MemWr bytes a TX turn: 6 / 3 TLPs             |
  //   | TL P queue (words) | 500  | 500  | tl_pkg: credits, all slots' CplDs, a reserve  |
  //
  // Checked at elaboration: pcie_core, retry_buffer.
  localparam bit PLUS_MPS512B = 1'b0;
  localparam int PCIE_MPS_BYTES = 256 << PLUS_MPS512B;

  // ---- Buffers --------------------------------------------------------------------

  // DLL retry buffer, 2^N x 64 bit: 14 TLPs of 256 bytes at 9, 15 of 512 at 10.
  // A slow host (CM5: Acks after 1000 Symbol Times) needs about 14 TLPs
  localparam int RETRY_ADDR_WIDTH = 9 + PLUS_MPS512B;
  localparam int RETRY_MIN_TLPS = 14;  // ... checked (retry_buffer)
  // The TL's receive queues: tl_pkg sizes them from our credits and the
  // Reader's slots below

  // ---- DMA (PLUS_DMA) ---------------------------------------------------------------

  // The Reader's buffer (dma_tags), cut into one slot a read, each as large
  // as the host's MRRS: 2 KB in 2 x 256 x 32 bit. DMA_TAGS: slots at most, a
  // power of 2, 2 to 16. All slots' Completions size the TL's P queue
  localparam int DMA_RD_BUF_BYTES = 2048;
  localparam int DMA_RD_BUF_DW = DMA_RD_BUF_BYTES / 4;
  localparam int DMA_TAGS = 8;
  localparam int DMA_MAX_DW = 128;  // largest MRd or MemWr, DWs: 512 bytes
  // Largest MRd, DWs (MRRS clamped to it): 512 bytes at MPS 256. At 512 the
  // MRds wait behind MemWrs twice as long, so 8 reads of 256 bytes keep host
  // to EP going with both ways at once (2.rtl/8.dma/README.md)
  localparam int DMA_RD_MAX_DW = 128 >> PLUS_MPS512B;
  // Completion Timeout counter: 2^N PCLKs a step, 2 to 3 steps: 17 to 25 ms at
  // 18 (dma_tags)
  localparam int DMA_TO_W = 18;
  // Both fill the 40K block they take anyway (512 words, CC_FIFO_40K).
  // Needed: 256 descriptors (LitePCIe's ring), about 180 FIFO words
  localparam int DMA_TABLE_DEPTH = 511;  // descriptors a table; its FIFO holds one more
  localparam int DMA_FIFO_DEPTH = 512;  // the Writer's data FIFO, 64-bit words
  localparam int DMA_TX_BURST = 6;  // dma_tx: DMA TLPs a turn on TX
  localparam int DMA_TX_BURST_BYTES = 1536;  // ... MemWr bytes a turn, MPS at least
  localparam int DMA_TX_WINDOW = 4;  // ... clocks the TX side is back below
  localparam int DMA_TX_BACKLOG = 3;  // ... largest TLPs unsent in the TL's TX queue; 0: no limit

  typedef logic [$clog2(DMA_TABLE_DEPTH + 1)-1:0] dma_level_t;  // a table level, 0 .. DEPTH

  localparam int DMA_ADDR_W = 32 + 32 * PLUS_DMA_ADDR64;  // a host address, bits: 32 or 64
  typedef logic [DMA_ADDR_W-1:0] dma_addr_t;

  // ---- PHY --------------------------------------------------------------------------

  // The CC_SERDES PLL calibration (BISC): floor and ceiling of its charge
  // pump, in steps of 8 (8: 64), so it is pinned (JTAG can unpin it:
  // PLL_BISC_CP_MIN/MAX). 8 suits the ulx5-PCIe-1x card in a CM5 (Goran
  // Mahovlic): with 4, 5 of 27 loads clean (32 to 57), with 8, 35 of 35 (64 to
  // 75). ULX5M-M2 was proven with 4 (8 untested); a GateMate pair did better
  // with 4
  localparam logic [4:0] PHY_BISC_CP_MIN       = 5'h8;

  // The CC_SERDES PLL's integral gain (PLL_CI). 4: clean with the -0.5 %
  // spread-spectrum REFCLK of openPCIE's backplane; 1 had link errors. SSC:
  // https://github.com/chili-chips/openCologne-PCIE/issues/82 (the sweep:
  // 6.test/2.a7rc-tests/README.md#phy-settings). Separate spread REFCLKs
  // need SKP clock correction, which CC_SERDES lacks:
  // https://github.com/chili-chips/openCologne-PCIE/issues/26
  localparam logic [4:0] PHY_PLL_CI            = 5'h4;

  // ---- MAC --------------------------------------------------------------------------

  localparam int         MAC_DETECT_TIMEOUT_US = 12000;  // Detect.Quiet: 12 ms (4.2.6.1.1)

endpackage : top_pkg

// -----------------------------------------------------------------------------
// Project:     openCologne-PCIE
// Description: NLnet-sponsored open-source implementation
// Version:     1.0
// Date:        Dec 7, 2026
// -----------------------------------------------------------------------------
