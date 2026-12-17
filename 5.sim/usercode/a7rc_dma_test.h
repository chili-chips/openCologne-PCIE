// SPDX-FileCopyrightText: 2026 Chili.CHIPS
//
// SPDX-License-Identifier: BSD-3-Clause

//==========================================================================
// openCologne-PCIE * NLnet-sponsored open-source implementation
//--------------------------------------------------------------------------
// Description:
//   The DMA test (top_pkg PLUS_DMA_TEST) through the whole stack, from
//   openPCIE's Artix-7 RC model: what dma-frame-test does on a board
//   (6.test/1.sw/host), on LitePCIe's registers as LitePcie() drives them.
//
//   The model includes this file after its LitePCIe stage
//   (-DA7RC_EP_CASES='"a7rc_dma_test.h"', with LITEPCIE=1). Its case
//   "dma-frame" runs:
//     c2h    the EP's generator through the Writer into the RC's memory;
//            every word checked by dma_frame.h, the host's own checker
//     faults each fault kind planted by the EP, one frame in 2: caught
//     h2c    frames from dma_frame.h through the Reader to the EP's checker,
//            clean, then with each fault kind: its registers as the host's
//            checker counts the same words
//     both   both ways at once
//   Frames of 64 x 16, the logos scene with the overlay: logo 0 sits at
//   0, 0 in frame 0, so the ROM is read too.
//
//   Rates: the clean runs move DFT_RATE_BYTES (DFT_BUFS buffers at
//   least). Both engines are set up first; the clock starts at the
//   trigger: the generator's enable (c2h), the Reader's enable (h2c), back
//   to back for both. The rate is taken in steady state, from the first
//   poll with DFT_SKIP_BYTES done to the last, from the buffers done
//   between them. Polls are DFT_POLL_NS apart, so their reads take little
//   of the link.
//==========================================================================

#ifndef A7RC_DMA_TEST_H
#define A7RC_DMA_TEST_H

#include "../../6.test/1.sw/host/dma_frame.h"

#define DFT_BUFS              16            // buffers a fault run, lp_bytes each
#define DFT_RATE_BYTES        65536         // ... a clean run: the rates
#define DFT_SKIP_BYTES        4096          // before the rate's window
#define DFT_POLL_NS           4000          // between polls of the engines
#define DFT_WAIT_NS           5000000       // a run's time limit

static uint32_t DftRd(pcieModelClass *pcie, const uint32_t r)
{
    return LpRd(pcie, DFT_BANK + r);
}

static void DftWr(pcieModelClass *pcie, const uint32_t r, const uint32_t v)
{
    LpWr(pcie, DFT_BANK + r, v);
}

// An engine set up as LpStart() does, but left disabled: LpWr(ENABLE, 1)
// starts it
static void DftArm(pcieModelClass *pcie, const uint32_t eng, const uint64_t base, const unsigned bufs)
{
    const uint32_t b = LP_DMA0 + eng;
    LpWr(pcie, b + LP_DMA_ENABLE, 0);
    LpWr(pcie, b + LP_DMA_FLUSH, 1);
    LpWr(pcie, b + LP_DMA_LOOP_PROG_N, 0);
    for (unsigned i = 0; i < bufs; i++)
    {
        uint64_t a = base + (uint64_t)i * lp_bytes;
        LpWr(pcie, b + LP_DMA_TABLE_VALUE_HI, LP_DMA_LAST_DISABLE | LP_DMA_IRQ_DISABLE | lp_bytes);
        LpWr(pcie, b + LP_DMA_TABLE_VALUE_LO, (uint32_t)a);
        LpWr(pcie, b + LP_DMA_TABLE_WE, (uint32_t)(a >> 32));
    }
}

// One engine's progress: buffers done at two polls, and when
typedef struct
{
    unsigned n;             // buffers done, last poll
    unsigned n0;            // ... at the window's first poll
    uint64_t t0, t1;        // the window, link time
} dft_prog_t;

static double DftRate(const dft_prog_t *p)
{
    return p->t1 > p->t0 ? (double)(p->n - p->n0) * lp_bytes * 1e3 / (double)(p->t1 - p->t0) : 0.0;
}

static void DftPoll(pcieModelClass *pcie, const uint32_t eng, const unsigned n, dft_prog_t *p)
{
    if (p->n >= n)
    {
        return;
    }
    p->n       = LpProgCount(LpRd(pcie, LP_DMA0 + eng + LP_DMA_LOOP_STATUS));
    uint64_t t = GetLinkTimeNs(rc_node);
    const unsigned skip = lp_bytes < DFT_SKIP_BYTES ? DFT_SKIP_BYTES / lp_bytes : 1;
    if (p->n0 == 0 && p->n >= skip)
    {
        p->n0 = p->n;
        p->t0 = t;
    }
    p->t1 = t;
}

// The engines' buffers done (Prog mode), up to DFT_WAIT_NS for n each
static void DftWait(pcieModelClass *pcie, const bool c2h, const bool h2c, const unsigned n, dft_prog_t *w,
                    dft_prog_t *r)
{
    const uint64_t t0 = GetLinkTimeNs(rc_node);
    *w = *r = (dft_prog_t){0, 0, 0, 0};
    while ((c2h && w->n < n) || (h2c && r->n < n))
    {
        if (GetLinkTimeNs(rc_node) >= t0 + DFT_WAIT_NS)
        {
            break;
        }
        uint64_t next = GetLinkTimeNs(rc_node) + DFT_POLL_NS;
        while (GetLinkTimeNs(rc_node) < next)
        {
            LinkIdle(20, rc_node);
        }
        if (c2h)
        {
            DftPoll(pcie, LP_DMA_WRITER, n, w);
        }
        if (h2c)
        {
            DftPoll(pcie, LP_DMA_READER, n, r);
        }
    }
}

// One run. c2h: the generator, fault 'ep_fault' one frame in 2; h2c: frames
// with 'host_fault' one in 2 into the Reader's buffers
static void DftRun(pcieModelClass *pcie, const dft_geom_t *g, const bool c2h, const bool h2c,
                   const unsigned ep_fault, const unsigned host_fault)
{
    const unsigned rate  = lp_bytes < DFT_RATE_BYTES / DFT_BUFS ? DFT_RATE_BYTES / lp_bytes : DFT_BUFS;
    const unsigned bufs  = (ep_fault || host_fault) ? DFT_BUFS : rate;
    const unsigned words = bufs * lp_bytes / 8;
    const uint32_t ctrl  = dft_ctrl(g);
    char           what[160];

    DftWr(pcie, DFT_CTRL, ctrl);   // both off
    DftWr(pcie, DFT_FAULT, ep_fault ? (ep_fault | 2u << 16) : 0);

    // the Reader's buffers: frames as dma-frame-test sends them, and the
    // host's checker over the same words
    static dft_chk_t ref;
    dft_chk_start(&ref, g);
    dft_gen_t gen;
    if (h2c)
    {
        uint64_t *f = (uint64_t *)malloc(8 * (dft_words(g) + 1));
        unsigned  n = 0, at = 0;
        dft_gen_start(&gen, g, host_fault, host_fault ? 2 : 0);
        for (unsigned i = 0; i < words; i++)
        {
            if (at == n)
            {
                n  = dft_gen_frame(&gen, f);
                at = 0;
            }
            dft_chk_word(&ref, f[at]);
            pcie->writeRamWord(lp_tx_base + 8 * i, (uint32_t)f[at], 1);
            pcie->writeRamWord(lp_tx_base + 8 * i + 4, (uint32_t)(f[at] >> 32), 1);
            at++;
        }
        free(f);
    }

    // the engines set up: the Writer waits for words, the Reader for its
    // enable. Then the trigger: the test's sides on (0 -> 1: frame 0), the
    // Reader on
    if (c2h)
    {
        DftArm(pcie, LP_DMA_WRITER, lp_rx_base, bufs);
        LpWr(pcie, LP_DMA0 + LP_DMA_WRITER + LP_DMA_ENABLE, 1);
    }
    if (h2c)
    {
        DftArm(pcie, LP_DMA_READER, lp_tx_base, bufs);
    }
    LinkIdle(200, rc_node);   // the set-up writes landed
    DftWr(pcie, DFT_CTRL, ctrl | (c2h ? DFT_CTRL_GEN : 0) | (h2c ? DFT_CTRL_CHK : 0));
    if (h2c)
    {
        LpWr(pcie, LP_DMA0 + LP_DMA_READER + LP_DMA_ENABLE, 1);
    }
    dft_prog_t pw, pr;
    DftWait(pcie, c2h, h2c, bufs, &pw, &pr);
    const unsigned w = pw.n, r = pr.n;
    LinkIdle(200, rc_node);   // the checker's last words
    DftWr(pcie, DFT_CTRL, ctrl);
    if (c2h)
    {
        LpStop(pcie, LP_DMA_WRITER);
    }
    if (h2c)
    {
        LpStop(pcie, LP_DMA_READER);
    }

    if (c2h)
    {
        snprintf(what, sizeof what, "DMA test, EP to host (fault %s): Writer buffers", dft_fault_name[ep_fault]);
        Check(what, w, bufs);
        static dft_chk_t chk;
        dft_chk_start(&chk, g);
        for (unsigned i = 0; i < words; i++)
        {
            uint64_t v = pcie->readRamWord(lp_rx_base + 8 * i, 1) |
                         (uint64_t)pcie->readRamWord(lp_rx_base + 8 * i + 4, 1) << 32;
            dft_chk_word(&chk, v);
        }
        uint32_t planted = DftRd(pcie, DFT_PLANTED);
        VPrint("===> DMA test, EP to host: %llu frames, %.1f MB/s; errors sync %llu, seq %llu, geom %llu, sum %llu, pixel "
               "words %llu; %s faults planted %u\n",
               (unsigned long long)chk.frames, DftRate(&pw), (unsigned long long)chk.sync,
               (unsigned long long)chk.seqe, (unsigned long long)chk.geom, (unsigned long long)chk.sum,
               (unsigned long long)chk.pixe, dft_fault_name[ep_fault], planted);
        if (ep_fault)
        {
            snprintf(what, sizeof what, "DMA test, EP to host: %s faults planted %u, caught", dft_fault_name[ep_fault], planted);
            Check(what, planted > 0 && dft_chk_count(&chk, ep_fault) + 1 >= planted, 1);   // the last may be cut off
        }
        else
        {
            Check("DMA test, EP to host: errors", (uint32_t)dft_chk_errors(&chk), 0);
            Check("DMA test, EP to host: frames > 1", chk.frames > 1, 1);
        }
    }
    if (h2c)
    {
        snprintf(what, sizeof what, "DMA test, host to EP (fault %s): Reader buffers", dft_fault_name[host_fault]);
        Check(what, r, bufs);
        uint32_t e = DftRd(pcie, DFT_ERRS), fr = DftRd(pcie, DFT_FRAMES), pix = DftRd(pcie, DFT_PIX);
        uint32_t fs = DftRd(pcie, DFT_FIRST_SEQ), fp = DftRd(pcie, DFT_FIRST_POS);
        uint32_t ee = 0;
        uint64_t s[4] = {ref.sync, ref.seqe, ref.geom, ref.sum};
        for (unsigned i = 0; i < 4; i++)
        {
            ee |= (uint32_t)(s[i] > 255 ? 255 : s[i]) << (8 * i);
        }
        VPrint("===> DMA test, host to EP: %u frames, %.1f MB/s; errors 0x%08x (sync, seq, geom, sum), pixel words %u; "
               "%s faults planted %llu\n",
               fr, DftRate(&pr), e, pix, dft_fault_name[host_fault],
               (unsigned long long)gen.planted);
        Check("DMA test, host to EP: frames checked", fr, (uint32_t)ref.frames);
        Check("DMA test, host to EP: errors sync, seq, geom, sum", e, ee);
        Check("DMA test, host to EP: pixel words wrong", pix, (uint32_t)ref.pixe);
        Check("DMA test, host to EP: first bad frame", fs, ref.first_vld ? ref.first_seq : 0);
        Check("DMA test, host to EP: first bad word", fp, ref.first_vld ? (0x80000000u | ref.first_pos) : 0);
        if (host_fault)
        {
            Check("DMA test, host to EP: a planted fault caught", gen.planted > 0 && dft_chk_count(&ref, host_fault) > 0, 1);
        }
        else
        {
            Check("DMA test, host to EP: frames > 1", fr > 1, 1);
        }
    }
}

static void DmaFrameTest(pcieModelClass *pcie)
{
    lp_csr       = (bar_base[0] ? bar_base[0] : FW_WINDOW_BASE) + EP_LITEPCIE_CSR;
    uint32_t cmd = CfgSweepRd(pcie, CFG_COMMAND);
    CfgSweepWr(pcie, CFG_COMMAND, (cmd & 0xffff) | 0x6);   // Memory Space and Bus Master Enable
    uint32_t id = DftRd(pcie, DFT_ID);
    Check("DMA test: its ID (top_pkg PLUS_DMA_TEST)", id & ~DFT_ID_LOGOS, DFT_ID_VALUE);
    if ((id & ~DFT_ID_LOGOS) != DFT_ID_VALUE)
    {
        return;
    }
    dft_geom_t g = {64, 16, DFT_LOGOS, 1, 0, 0, (id & DFT_ID_LOGOS) ? 1u : 0u};
    VPrint("===> DMA test: %ux%u, scene %s%s, frames of %u bytes, %u buffers of %u bytes a run\n", g.w, g.h,
           dft_scene_name[g.scene], g.logos ? " (logos built in)" : "", 8 * dft_words(&g), DFT_BUFS, lp_bytes);
    LpWr(pcie, LP_DMA0 + LP_DMA_LOOPBACK, 0);
    DftWr(pcie, DFT_SIZE, g.w | g.h << 16);
    DftWr(pcie, DFT_LIMIT, 0);

    DftRun(pcie, &g, true, false, DFT_F_OFF, DFT_F_OFF);
    DftRun(pcie, &g, false, true, DFT_F_OFF, DFT_F_OFF);
    for (unsigned f = 1; f < DFT_F_KINDS; f++)
    {
        DftRun(pcie, &g, true, false, f, DFT_F_OFF);
        DftRun(pcie, &g, false, true, DFT_F_OFF, f);
    }
    g.scene = DFT_BALL;   // both ways at once, another scene, no overlay
    g.overlay = 0;
    DftRun(pcie, &g, true, true, DFT_F_OFF, DFT_F_OFF);
}

#define EP_CASE_LIST          {"dma-frame", DmaFrameTest},
#define EP_CASE_RUN(pcie)     DmaFrameTest(pcie)

#endif

// -----------------------------------------------------------------------------
// Project:     openCologne-PCIE
// Description: NLnet-sponsored open-source implementation
// Version:     1.0
// Date:        Dec 17, 2026
// -----------------------------------------------------------------------------
