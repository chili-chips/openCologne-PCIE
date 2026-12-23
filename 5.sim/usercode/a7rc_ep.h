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
// BAR2_SIZE_BITS), 32-bit, non-prefetchable; BAR2 only with top_pkg
// PLUS_BAR2_BURSTPIO (the Makefile defines EP_NO_BAR2 without it), 64-bit
// prefetchable with BAR2_PF (EP_BAR2_64): BAR3 its upper half; BAR1 only
// with PLUS_BAR1_PIO (the Makefile defines EP_BAR1_BITS, BAR1_SIZE_BITS);
// BAR3-5 not implemented otherwise
#ifdef EP_BAR1_BITS
#define EP_BAR1_SIZE          (~((1u << EP_BAR1_BITS) - 1u))
#else
#define EP_BAR1_SIZE          0x00000000
#endif
#if defined(EP_NO_BAR2)
#define EP_BAR2_SIZE          0x00000000
#define EP_BAR3_SIZE          0x00000000
#elif defined(EP_BAR2_64)
#define EP_BAR2_SIZE          0xffff000c
#define EP_BAR3_SIZE          0xffffffff
#else
#define EP_BAR2_SIZE          0xffff0000
#define EP_BAR3_SIZE          0x00000000
#endif
static const uint32_t ep_bar_size[FW_NUM_BARS] = {0xffff0000, EP_BAR1_SIZE, EP_BAR2_SIZE,
                                                  EP_BAR3_SIZE, 0x00000000, 0x00000000};

// The tester's memory requests (Mix(), Unsupported()...) stay in the first 4 KB
// of each BAR: BAR0's PIO memory (aliased over the BAR), BAR2's block RAM, and
// BAR1's, RAM or the memory model on soc_if (5.sim/models/soc_user_model.sv),
// are memory there (the default for another project's EP: 32 bytes)
#define EP_SCRATCH_BYTES      4096

// MB/s the tester's Stream() must reach on our fastest BAR, one in hardware:
// BAR2 (Burst PIO), or BAR0 without the CPU (hw_pio): 198 and 185 at
// Max_Payload_Size 128 (2.rtl/8.dma/README.md), less its start and end. Not
// with the firmware's BAR0 alone (EP_FW_BAR0 from the Makefile: top_pkg
// PLUS_EDUBOS5 1, PLUS_BAR2_BURSTPIO 0)
#ifndef EP_FW_BAR0
#define EP_STREAM_MIN_WR      150
#define EP_STREAM_MIN_RD      150
#endif

// ... and 16 of its 512-byte reads with the host's Acks held: our DLL then replays
// its ring of 13 TLPs back to back, longer than the SKP interval (the MAC's SKP
// Ordered Sets starved on that once, #42)
#define EP_STREAM_HOLD        16

// Our five 16-bit link counters, in a Vendor-Specific Capability at A0h
// (2.rtl/link_counters.sv): the tester's LinkCounters() compares them with
// what the host and the checker saw
#define EP_LINK_COUNTERS

#endif

// -----------------------------------------------------------------------------
// Project:     openCologne-PCIE
// Description: NLnet-sponsored open-source implementation
// Version:     1.0
// Date:        Nov 1, 2026
// -----------------------------------------------------------------------------
