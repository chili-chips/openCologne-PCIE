// SPDX-FileCopyrightText: 2026 Chili.CHIPS
//
// SPDX-License-Identifier: BSD-3-Clause

//==========================================================================
// soc.h for LitePCIe's Linux driver and litepcie_util, with csr.h: one DMA
// channel, 32-bit DMA addresses, the IRQ bits of LitePCIeMSI as dma_csr sets
// them ([0] Reader, [1] Writer). DMA_ADDR_WIDTH 64 for a build with
// PLUS_DMA_ADDR64 = 1 (top_pkg): the driver's buffers may then lie above 4 GB.
//==========================================================================

#ifndef __GENERATED_SOC_H
#define __GENERATED_SOC_H

#define DMA_CHANNELS 1
#define DMA_ADDR_WIDTH 32
#define PCIE_DMA0_READER_INTERRUPT 0
#define PCIE_DMA0_WRITER_INTERRUPT 1

#endif
