// SPDX-FileCopyrightText: 2026 Chili.CHIPS
//
// SPDX-License-Identifier: BSD-3-Clause

//==========================================================================
// csr.h for LitePCIe's Linux driver (litepcie.ko) and litepcie_util, built
// against openCologne-PCIE with PLUS_DMA. Written by hand in the format of
// LiteX's csr.h export: the registers of 2.rtl/8.dma/dma_csr.sv, in BAR0
// from 0x8000 (LiteX's layout plus 0x8000). BAR0 0x0000-0x7FFF stays the
// firmware's. Copy it, with soc.h, into litepcie/software/kernel and
// litepcie/software/user/liblitepcie before building them.
//
// Left out on purpose: CSR_PCIE_MSI_PBA_ADDR (the driver would take MSI-X),
// the UART, flash, ICAP and DNA/XADC registers (not there).
//==========================================================================

#ifndef __GENERATED_CSR_H
#define __GENERATED_CSR_H

#ifndef CSR_BASE
#define CSR_BASE 0x0L
#endif

// ctrl: reset (no effect), scratch (0x12345678 at reset), bus_errors
// (the Reader's: [7:0] Completion Timeouts, [15:8] failed Completions, [23:16]
// Unexpected Completions; any write clears it); ours, not LiteX's: bme_drops
// (requests the TL dropped at Bus Master Enable 0: [7:0] MemWr, [15:8] MRd;
// any write clears it)
#define CSR_CTRL_BASE (CSR_BASE + 0x8000L)
#define CSR_CTRL_RESET_ADDR (CSR_BASE + 0x8000L)
#define CSR_CTRL_RESET_SIZE 1
#define CSR_CTRL_SCRATCH_ADDR (CSR_BASE + 0x8004L)
#define CSR_CTRL_SCRATCH_SIZE 1
#define CSR_CTRL_BUS_ERRORS_ADDR (CSR_BASE + 0x8008L)
#define CSR_CTRL_BUS_ERRORS_SIZE 1
#define CSR_CTRL_BME_DROPS_ADDR (CSR_BASE + 0x800cL)
#define CSR_CTRL_BME_DROPS_SIZE 1

// pcie_phy: link up (rate, width, LTSSM read 0: 2.5 GT/s, x1), MSI and Bus
// Master Enable, MRRS and MPS in bytes as the DMA uses them
#define CSR_PCIE_PHY_BASE (CSR_BASE + 0x9000L)
#define CSR_PCIE_PHY_LINK_STATUS_ADDR (CSR_BASE + 0x9000L)
#define CSR_PCIE_PHY_LINK_STATUS_SIZE 1
#define CSR_PCIE_PHY_MSI_ENABLE_ADDR (CSR_BASE + 0x9004L)
#define CSR_PCIE_PHY_MSI_ENABLE_SIZE 1
#define CSR_PCIE_PHY_MSIX_ENABLE_ADDR (CSR_BASE + 0x9008L)
#define CSR_PCIE_PHY_MSIX_ENABLE_SIZE 1
#define CSR_PCIE_PHY_BUS_MASTER_ENABLE_ADDR (CSR_BASE + 0x900cL)
#define CSR_PCIE_PHY_BUS_MASTER_ENABLE_SIZE 1
#define CSR_PCIE_PHY_MAX_REQUEST_SIZE_ADDR (CSR_BASE + 0x9010L)
#define CSR_PCIE_PHY_MAX_REQUEST_SIZE_SIZE 1
#define CSR_PCIE_PHY_MAX_PAYLOAD_SIZE_ADDR (CSR_BASE + 0x9014L)
#define CSR_PCIE_PHY_MAX_PAYLOAD_SIZE_SIZE 1

// pcie_msi: LitePCIeMSI, one vector
#define CSR_PCIE_MSI_BASE (CSR_BASE + 0x9800L)
#define CSR_PCIE_MSI_ENABLE_ADDR (CSR_BASE + 0x9800L)
#define CSR_PCIE_MSI_ENABLE_SIZE 1
#define CSR_PCIE_MSI_CLEAR_ADDR (CSR_BASE + 0x9804L)
#define CSR_PCIE_MSI_CLEAR_SIZE 1
#define CSR_PCIE_MSI_VECTOR_ADDR (CSR_BASE + 0x9808L)
#define CSR_PCIE_MSI_VECTOR_SIZE 1

// identifier: the ID string, one byte a word, NUL-terminated
#define CSR_IDENTIFIER_MEM_BASE (CSR_BASE + 0xb800L)

// pcie_dma0: the in-bank offsets are the driver's (config.h)
#define CSR_PCIE_DMA0_BASE (CSR_BASE + 0xc000L)

#endif
