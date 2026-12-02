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
// Description:
//   EP firmware: a PIO target. The host (openPCIE Artix-7 RC, Raspberry Pi or
//   PC) enumerates the EP and gives BAR0 an address -- the TL handles all of
//   that -- then reads and writes inside BAR0. Each Memory request reaches
//   the firmware here:
//     - MemWr, 3-DW or 4-DW header: every payload DWORD is stored, First and
//       Last DW Byte Enables honoured; posted, so no answer
//     - MemRd: the stored DWORDs go back in Completions with Data, split at
//       the Read Completion Boundary
//     - any other non-posted request: a Completion with Unsupported Request
//   The PIO window is an array in the SOC RAM, PIO_WORDS DWORDs (4 KB);
//   BAR0 (64 KB) aliases it: an access past its end wraps around to its start.
//   The MSI doorbell (openPCIE_BFM's ep_msi.h): a 1-DW MemWr to one of the 32
//   DWORDs from BAR0 offset MSI_DOORBELL, with MSI on, writes that DWORD to
//   the host's memory at MSI_MARKER, then sends one MSI, which the TL sends
//   after the marker.
//==========================================================================

#include "pcie.h"

#define PIO_WORDS    1024         // 4 KB of the 8 KB RAM; BAR0 (64 KB, top_pkg BAR0_SIZE_BITS) aliases it
#define PIO_INDEX(a) (((a) >> 2) & (PIO_WORDS - 1))
#define RCB_BYTES    128          // an Endpoint's Read Completion Boundary (2.3.1.1)

#define MSI_DOORBELL 0x0F80       // BAR0 offset, 32 DWORDs (EP_MSI_DOORBELL, EP_MSI_SLOTS)
#define MSI_MARKER   0x00200000   // the host's memory (EP_MSI_MARKER)

// Result markers written to PCIE_RESULT
#define RESULT_RUNNING 0x00000001 // waiting for the host
#define RESULT_PASS    0x0000FACE // the host has read from us: the PIO path works end to end

static uint32_t pio_mem[PIO_WORDS];

// First and last enabled byte of a DWORD's Byte Enables; none enabled counts
// as byte 0
static uint32_t be_first(uint32_t be) {
    uint32_t i = 0;

    while (i < 3 && !(be & (1u << i))) i++;
    return i;
}

static uint32_t be_last(uint32_t be) {
    uint32_t i = 3;

    while (i > 0 && !(be & (1u << i))) i--;
    return i;
}

// One payload DWORD into pio_mem[w], only its enabled bytes
static void merge_dw(uint32_t w, uint32_t data, uint32_t be) {
    uint32_t mask = be_mask(be);

    pio_mem[w] = (pio_mem[w] & ~mask) | (data & mask);
}

// MemWr: payload DWORD i is rx_payload entry 3+i, or 4+i behind a 4-DW header.
// Only the first and the last DWORD have Byte Enables; the ones between are
// copied whole, in runs up to the end of pio_mem, where BAR0's alias wraps.
// The CPU's time per DWORD is the PIO's speed
static void mem_write(const tlp_t *req) {
    uint32_t len   = tlp_length(req);
    uint32_t first = 3 + (TLP_FMT(req->dw0) & 0x1);
    uint32_t idx   = PIO_INDEX(req_addr(req));

    if (len > PAYLOAD_DW - first) {
        len = PAYLOAD_DW - first;
    }
    merge_dw(idx, PCIE_RX_PAYLOAD(first), REQ_FIRST_BE(req->dw1));
    if (len == 1) {
        return;
    }

    uint32_t src = first + 1;
    uint32_t w   = (idx + 1) & (PIO_WORDS - 1);
    uint32_t n   = len - 2;  // the whole DWORDs
    while (n != 0) {
        uint32_t run = PIO_WORDS - w;
        if (run > n) {
            run = n;
        }
        uint32_t i = 0;
        for (; i + 4 <= run; i += 4) {
            pio_mem[w + i]     = PCIE_RX_PAYLOAD(src + i);
            pio_mem[w + i + 1] = PCIE_RX_PAYLOAD(src + i + 1);
            pio_mem[w + i + 2] = PCIE_RX_PAYLOAD(src + i + 2);
            pio_mem[w + i + 3] = PCIE_RX_PAYLOAD(src + i + 3);
        }
        for (; i < run; i++) {
            pio_mem[w + i] = PCIE_RX_PAYLOAD(src + i);
        }
        src += run;
        n   -= run;
        w    = 0;
    }
    merge_dw((idx + len - 1) & (PIO_WORDS - 1), PCIE_RX_PAYLOAD(first + len - 1), REQ_LAST_BE(req->dw1));
}

// The MSI doorbell: the DWORD written goes to the host's memory, then the MSI.
// Only with MSI Enable and Bus Master Enable on: without BME the TL would
// hold the marker, and the Completions queued behind it
static void msi_doorbell(const tlp_t *req) {
    if (tlp_length(req) != 1 || (req_addr(req) & 0xFF80) != MSI_DOORBELL ||
        (PCIE_IRQ & (IRQ_MSI_EN_MASK | IRQ_BME_MASK)) != (IRQ_MSI_EN_MASK | IRQ_BME_MASK)) {
        return;
    }
    send_mwr32(MSI_MARKER, PCIE_RX_PAYLOAD(3 + (TLP_FMT(req->dw0) & 0x1)));
    msi_send();
}

// MemRd: one Completion per RCB block the read touches. Byte Count is what is
// left of the read from the Completion's first byte on, Lower Address that
// first byte (Base Specification 2.1, 2.3.1.1 and 2.2.9). A block never
// crosses the end of pio_mem (4 KB, a multiple of the RCB), so each
// Completion's data goes straight from pio_mem into tx_payload
static void mem_read(const tlp_t *req) {
    uint32_t len  = tlp_length(req);
    uint32_t addr = req_addr(req) & ~0x3u;
    uint32_t fbe  = REQ_FIRST_BE(req->dw1);
    uint32_t lbe  = (len == 1) ? fbe : REQ_LAST_BE(req->dw1);
    // A zero-length read (1 DW, no byte enabled): Byte Count 1, Lower
    // Address [1:0] 00 (Base 2.1 table 2-32)
    uint32_t lo   = (fbe == 0) ? 0 : be_first(fbe);
    uint32_t hi   = (fbe == 0 && len == 1) ? 0 : be_last(lbe);
    uint32_t left = len * 4 - lo - (3 - hi);  // Byte Count of the whole read
    uint32_t dw   = 0;

    tx_begin();  // all Completions of the read, one tx.send
    while (dw < len) {
        uint32_t a = addr + dw * 4;
        uint32_t n = (RCB_BYTES - (a & (RCB_BYTES - 1))) / 4;

        if (n > len - dw) {
            n = len - dw;
        }
        tx_cpld(req, left, (dw == 0) ? (a | lo) : a, &pio_mem[PIO_INDEX(a)], n);

        left -= n * 4 - ((dw == 0) ? lo : 0);
        dw   += n;
    }
    tx_go();
}

int main() {

    PCIE_RESULT = RESULT_RUNNING;

    // 8 DWORDs a turn: clearing the 4 KB PIO memory word by word kept the
    // host's first read waiting about 1 ms
    for (uint32_t *p = pio_mem; p < pio_mem + PIO_WORDS; p += 8) {
        p[0] = 0; p[1] = 0; p[2] = 0; p[3] = 0;
        p[4] = 0; p[5] = 0; p[6] = 0; p[7] = 0;
    }

    while (1) {
        tlp_t req;

        wait_for_request(&req);

        uint32_t fmt  = TLP_FMT(req.dw0);
        uint32_t type = TLP_TYPE(req.dw0);

        if (type == TYPE_MEM && (fmt == FMT_3DW_DATA || fmt == FMT_4DW_DATA)) {
            mem_write(&req);
            msi_doorbell(&req);

        } else if (type == TYPE_MEM && (fmt == FMT_3DW_NODATA || fmt == FMT_4DW_NODATA)) {
            mem_read(&req);
            PCIE_RESULT = RESULT_PASS;

        } else if (!is_posted(&req)) {
            send_completion(&req, CPL_STAT_UR, 0, 0);
        }
        // anything else posted (a Message) is dropped

        release_request();
    }
}

// -----------------------------------------------------------------------------
// Project:     openCologne-PCIE
// Description: NLnet-sponsored open-source implementation
// Version:     1.0
// Date:        April 2025
// -----------------------------------------------------------------------------
