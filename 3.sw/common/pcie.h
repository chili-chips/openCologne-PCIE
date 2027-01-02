// SPDX-FileCopyrightText: 2026 Chili.CHIPS
//
// SPDX-License-Identifier: BSD-3-Clause

//==========================================================================
// openCologne-PCIE * NLnet-sponsored open-source implementation
//--------------------------------------------------------------------------
// Description:
//   PCIe request layer of the EP firmware: CSR access, waiting for the next
//   request from the host, decoding it, and sending the Completion back.
//   main.c adds only what the EP does with the requests.
//
//   The TL answers the host's Configuration requests itself, as the AMD
//   PCIE_2_1 hard macro does; only Memory requests (and anything the TL
//   passes on) reach the firmware. The SOC queues them in a ring; the
//   oldest shows in rx_payload, every DWORD, header first. A Completion goes
//   out the same way, through tx_payload and tx.send.
//==========================================================================

#ifndef OPENCOLOGNE_PCIE_H
#define OPENCOLOGNE_PCIE_H

#include <stdint.h>

// -------------------------------------------------------------------------
// CSR access: register offsets and field positions come from the headers
// PeakRDL generates out of 4.build/csr_build/csr.rdl, so hardware and
// software cannot drift apart.
// -------------------------------------------------------------------------
#include "csr_regs.h"

// A register alias reads it; its _WR form writes it (CSR_WR32)
#define PCIE_TX_SEND_WR(n)   CSR_WR32(tx.send, n)

#define PCIE_RX_VALID        CSR_REG32(rx.valid)
#define PCIE_RX_VALID_WR(v)  CSR_WR32(rx.valid, v)
#define PCIE_PHY_STATUS      CSR_REG32(status.phy)
#define PCIE_RESULT_WR(v)    CSR_WR32(status.result, v)
#define PCIE_CFG_ID          CSR_REG32(status.cfg_id)
#define PCIE_IRQ             CSR_REG32(status.irq)
#define PCIE_IRQ_WR(v)       CSR_WR32(status.irq, v)

// Entry i is DW i of the TLP, header first, on Rx and on Tx
#define PCIE_RX_PAYLOAD(i)   CSR_REG32(rx_payload.mem[i])
#define PCIE_TX_PAYLOAD_WR(i, v)  CSR_WR32(tx_payload.mem[i], v)
#define PAYLOAD_DW           (sizeof(((csr_t *)0)->rx_payload.mem) / sizeof(uint32_t))
#define TX_PAYLOAD_DW        (sizeof(((csr_t *)0)->tx_payload.mem) / sizeof(uint32_t))

// Field masks come from the generated csr.h
#define TX_BUSY_MASK         CSR__STATUS__PHY__TX_BUSY_bm
#define IRQ_REQ_MASK         CSR__STATUS__IRQ__REQ_bm
#define IRQ_MSI_EN_MASK      CSR__STATUS__IRQ__MSI_EN_bm
#define IRQ_BME_MASK         CSR__STATUS__IRQ__BME_bm
#define RX_VALID_MASK        CSR__RX__VALID__VALID_bm
#define CFG_ID_MASK          CSR__STATUS__CFG_ID__ID_bm

// -------------------------------------------------------------------------
// TLP header fields (PCI Express Base Specification), the same layout as
// the tl_pkg structs of the RTL
// -------------------------------------------------------------------------
// DW0, all TLPs
#define TLP_FMT(dw0)       (((dw0) >> 29) & 0x3)   // [0]: 4-DW header, [1]: with data
#define TLP_TYPE(dw0)      (((dw0) >> 24) & 0x1F)
// TC [22:20] and Attr [13:12] (Relaxed Ordering, No Snoop), copied from a
// request into its Completions (Base 2.1, 2.2.9). Not Attr[2] (IDO, bit 18):
// a Completer may set it only with IDO Completion Enable, which our Device
// Control 2 keeps 0, and need not copy it (2.2.6.4)
#define TLP_TC_ATTR(dw0)   ((dw0) & 0x00703000)
#define TLP_LENGTH(dw0)    ((dw0) & 0x3FF)         // in DW, 0 = 1024

#define FMT_3DW_NODATA     0x0
#define FMT_4DW_NODATA     0x1
#define FMT_3DW_DATA       0x2
#define FMT_4DW_DATA       0x3

#define TYPE_MEM           0x00  // MemRd / MemWr, by Fmt
#define TYPE_MSG_MASK      0x18  // Type[4:3] = 10: Message (posted)
#define TYPE_MSG           0x10
#define TYPE_CPL_MASK      0x1E  // Type 0101x: a Completion (Cpl, CplD; CplLk, CplDLk)
#define TYPE_CPL           0x0A

// Request DW1
#define REQ_REQUESTER_ID(dw1) (((dw1) >> 16) & 0xFFFF)
#define REQ_TAG(dw1)          (((dw1) >> 8) & 0xFF)
#define REQ_FIRST_BE(dw1)     ((dw1) & 0xF)
#define REQ_LAST_BE(dw1)      (((dw1) >> 4) & 0xF)

// Request headers
#define TLP_MWR32          0x40000000  // Fmt 10 (3 DW, data), Type 00000: Memory Write

// Completion headers
#define TLP_CPLD           0x4A000000  // Fmt 10 (3 DW, data), Type 01010
#define TLP_CPL            0x0A000000  // Fmt 00 (3 DW, no data), Type 01010

#define CPL_STAT_SC        0  // Successful Completion
#define CPL_STAT_UR        1  // Unsupported Request

// -------------------------------------------------------------------------
// Values the hardware and the host model know too: 4.build/sw_build
// check-consts.sh stops the firmware build when they differ from
// top_pkg.sv (BAR0_DOORBELL, BAR0_MSI_MARKER), soc_top.sv (FW_RESULT_PASS)
// or openPCIE_BFM's ep_msi.h (EP_MSI_DOORBELL, EP_MSI_MARKER)
// -------------------------------------------------------------------------
#define MSI_DOORBELL       0x0F80      // BAR0 offset of the doorbell, 32 DWORDs
#define MSI_MARKER         0x00200000  // the host's memory the doorbell's DWORD goes to

// Result markers written with PCIE_RESULT_WR
#define RESULT_RUNNING     0x00000001  // the EP: waiting for the host
#define RESULT_PASS        0x0000FACE  // PASS: the fw_pass LED (the EP: the host has read from us)

// One TLP as the Rx window captured it; the DWORDs after data stay in
// rx_payload until release_request()
typedef struct {
    uint32_t dw0;
    uint32_t dw1;
    uint32_t dw2;   // 3-DW request: the address
    uint32_t data;  // 3-DW MemWr: the 1st payload DWORD; 4-DW request: the low address
} tlp_t;

__attribute__((noreturn)) void halt(uint32_t marker);
void     wait_tx_ready(void);
void     send_tlp(uint32_t h0, uint32_t h1, uint32_t h2, const uint32_t *data, uint32_t n);
void     wait_for_request(tlp_t *req);
void     release_request(void);
uint32_t completer_id(void);
void     send_completion(const tlp_t *req, uint32_t status, int with_data, uint32_t data);
// A batch: any number of tx_add() / tx_cpld(), then tx_go() sends them with
// one tx.send. A full batch goes out by itself; tx_begin() drops one not
// sent yet. send_tlp() and send_completion() write entry 0: not inside a batch
#define TX_BATCH_MAX 255  // tx.send.count is 8 bits
void     tx_begin(void);
void     tx_add(uint32_t h0, uint32_t h1, uint32_t h2, const uint32_t *data, uint32_t n);
void     tx_cpld(const tlp_t *req, uint32_t byte_count, uint32_t lower_addr,
                 const uint32_t *data, uint32_t n);
void     tx_go(void);
uint32_t tlp_length(const tlp_t *req);
uint32_t req_addr(const tlp_t *req);
int      is_posted(const tlp_t *req);
uint32_t be_mask(uint32_t first_be);
void     send_mwr32(uint32_t addr, uint32_t data);
int      msi_send(void);

#endif // OPENCOLOGNE_PCIE_H

// -----------------------------------------------------------------------------
// Project:     openCologne-PCIE
// Description: NLnet-sponsored open-source implementation
// Version:     1.0
// Date:        April 2025
// -----------------------------------------------------------------------------
