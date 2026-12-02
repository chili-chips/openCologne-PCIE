// SPDX-FileCopyrightText: 2026 Chili.CHIPS
//
// SPDX-License-Identifier: BSD-3-Clause

//==========================================================================
// openCologne-PCIE * NLnet-sponsored open-source implementation
//--------------------------------------------------------------------------
// Description:
//   What openPCIE's Artix-7 RC model, the host, expects of our EP RTL
//   (EP=rtl): its IDs and the six BAR sizing reads. The model includes this
//   file in place of its own endpoint's (VUserMain2.cpp, A7RC_EP_EXPECT); with
//   EP=model it keeps its own, which the EP model matches.
//==========================================================================

#ifndef A7RC_EP_H
#define A7RC_EP_H

#define EP_VENDOR_ID          0x1397  // = PCIE_VENDOR_ID in 2.rtl/top_pkg.sv
#define EP_DEVICE_ID          0xCC00  // = PCIE_DEVICE_ID in 2.rtl/top_pkg.sv

// BAR sizing reads: BAR0 and BAR2 64 KB (top_pkg BAR0_SIZE_BITS,
// BAR2_SIZE_BITS; BAR2 with PLUS_BAR2_BURSTPIO), 32-bit, non-prefetchable;
// BAR1, BAR3-5 not implemented
static const uint32_t ep_bar_size[FW_NUM_BARS] = {0xffff0000, 0x00000000, 0xffff0000,
                                                  0x00000000, 0x00000000, 0x00000000};

// The tester's memory requests (Mix(), Unsupported()...) stay in the first 4 KB
// of each BAR: BAR0's firmware PIO memory (aliased over the BAR) and BAR2's
// block RAM are memory there (the default for another project's EP: 32 bytes)
#define EP_SCRATCH_BYTES      4096

#endif
