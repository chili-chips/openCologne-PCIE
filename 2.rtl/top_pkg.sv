// SPDX-FileCopyrightText: 2026 Chili.CHIPS
//
// SPDX-License-Identifier: BSD-3-Clause

//==========================================================================
// openCologne-PCIE * NLnet-sponsored open-source implementation
//--------------------------------------------------------------------------
//                   Copyright (C) 2026 Chili.CHIPS
//
// Redistribution and use in source and binary forms, with or without
// modification, are permitted provided that the following conditions
// are met:
//
// 1. Redistributions of source code must retain the above copyright
// notice, this list of conditions and the following disclaimer.
//
// 2. Redistributions in binary form must reproduce the above copyright
// notice, this list of conditions and the following disclaimer in the
// documentation and/or other materials provided with the distribution.
//
// 3. Neither the name of the copyright holder nor the names of its
// contributors may be used to endorse or promote products derived
// from this software without specific prior written permission.
//
// THIS SOFTWARE IS PROVIDED BY THE COPYRIGHT HOLDERS AND CONTRIBUTORS "AS
// IS" AND ANY EXPRESS OR IMPLIED WARRANTIES, INCLUDING, BUT NOT LIMITED
// TO, THE IMPLIED WARRANTIES OF MERCHANTABILITY AND FITNESS FOR A
// PARTICULAR PURPOSE ARE DISCLAIMED. IN NO EVENT SHALL THE COPYRIGHT
// HOLDER OR CONTRIBUTORS BE LIABLE FOR ANY DIRECT, INDIRECT, INCIDENTAL,
// SPECIAL, EXEMPLARY, OR CONSEQUENTIAL DAMAGES (INCLUDING, BUT NOT
// LIMITED TO, PROCUREMENT OF SUBSTITUTE GOODS OR SERVICES; LOSS OF USE,
// DATA, OR PROFITS; OR BUSINESS INTERRUPTION) HOWEVER CAUSED AND ON ANY
// THEORY OF LIABILITY, WHETHER IN CONTRACT, STRICT LIABILITY, OR TORT
// (INCLUDING NEGLIGENCE OR OTHERWISE) ARISING IN ANY WAY OUT OF THE USE
// OF THIS SOFTWARE, EVEN IF ADVISED OF THE POSSIBILITY OF SUCH DAMAGE.
//
//              https://opensource.org/license/bsd-3-clause
//--------------------------------------------------------------------------

// The design's global settings, in one place. The blocks import this package
// and read them here: no parameter passes down through the hierarchy. A
// parameter stays only on a leaf a design instantiates at several sizes (a
// counter width, a queue depth) or a bench overrides (DETECT_TIMEOUT_US).

package top_pkg;

  // ---- Features -------------------------------------------------------------------

  // BAR2: Burst PIO in hardware (pio_bar2): MemWr and MemRd served from block
  // RAM, with no CPU. 0: BAR2 not implemented (reads 0, not writable)
  localparam bit PLUS_BAR2_BURSTPIO = 1'b1;

  // DMA in hardware (LitePCIe DMA, #39): bus-master MemRd/MemWr. 0: no DMA
  localparam bit PLUS_DMA = 1'b0;

  // TODO PLUS_EDUBOS5: 1 (default), the CPU and its firmware answer the Singular
  // PIO in BAR0, as today. 0: no CPU, a pure hardware endpoint; BAR0's Singular
  // PIO is answered in hardware, as BAR2's Burst PIO and the DMA already are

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
  localparam int BAR2_SIZE_BITS = 16;  // PLUS_BAR2_BURSTPIO: its block RAM as large

  // ---- Buffers --------------------------------------------------------------------

  localparam int RETRY_ADDR_WIDTH = 9;  // DLL retry buffer, 2^N x 64 bit: 14 TLPs at 9
  localparam int RX_BUF_ADDR_WIDTH = 9;  // DLL RX TLP buffer, 2^N x 64 bit
  // TL posted/completion queue, 2^N x 64 bit. 9 takes the same block RAM as 7,
  // and holds all that can come: the posted credits (dll_pkg INIT_PH, INIT_PD:
  // 144 words) and the Completions of the DMA's reads, which have infinite
  // credits (4 x 512 bytes, at worst 64 a CplD: 320 words)
  localparam int TL_P_ADDR_W = 9;
  localparam int TL_NP_ADDR_W = 6;  // TL non-posted queue, 2^N x 64 bit

  // ---- MAC --------------------------------------------------------------------------

  localparam int MAC_DETECT_TIMEOUT_US = 12000;  // Detect.Quiet: 12 ms (4.2.6.1.1)

endpackage

// -----------------------------------------------------------------------------
// Project:     openCologne-PCIE
// Description: NLnet-sponsored open-source implementation
// Version:     1.0
// Date:        Dec 1, 2026
// -----------------------------------------------------------------------------
