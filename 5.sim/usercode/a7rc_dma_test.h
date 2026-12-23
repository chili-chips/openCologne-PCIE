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
//            checker counts the same words; the first-error record as the
//            host's
//     stale  h2c, every 4th buffer a copy of the one before: bseq counts each
//     both   both ways at once
//   Frames of 64 x 16, the logos scene with the overlay: logo 0 sits at
//   0, 0 in frame 0, so the ROM is read too. Word 0 of each buffer is its
//   buffer word, both ways.
//
//   Rates: the clean runs move DFT_RATE_BYTES (DFT_RUN_BUFS buffers at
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

#define DFT_RUN_BUFS          16            // buffers a fault run, lp_bytes each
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

// Faults in the frames that fit whole in 'words' frame words, one frame in
// 2, as the EP plants them. The host's own generator counts them. The EP's
// count (DFT_PLANTED) is higher: its generator runs ahead into the Writer's
// FIFO (DMA_FIFO_DEPTH), words the host never gets
static unsigned DftPlantedIn(const dft_geom_t *g, const unsigned fault, const uint64_t words)
{
    uint64_t *f = (uint64_t *)malloc(8 * (dft_words(g) + 1));
    dft_gen_t x;
    uint64_t  at = 0;
    unsigned  n  = 0;
    dft_gen_start(&x, g, fault, 2);
    while (true)
    {
        const unsigned p = (unsigned)x.planted;
        at += dft_gen_frame(&x, f);
        if (at > words)   // this frame cut off
        {
            n = p;
            break;
        }
    }
    free(f);
    return n;
}

// One run. c2h: the generator, fault 'ep_fault' one frame in 2; h2c: frames
// with 'host_fault' one in 2 into the Reader's buffers, and with 'stale'
// every stale-th buffer a copy of the one before. Each buffer starts with
// its buffer word, both ways
static void DftRun(pcieModelClass *pcie, const dft_geom_t *g, const bool c2h, const bool h2c,
                   const unsigned ep_fault, const unsigned host_fault, const unsigned stale)
{
    const unsigned rate  = lp_bytes < DFT_RATE_BYTES / DFT_RUN_BUFS ? DFT_RATE_BYTES / lp_bytes : DFT_RUN_BUFS;
    const unsigned bufs  = (ep_fault || host_fault || stale) ? DFT_RUN_BUFS : rate;
    const unsigned bw    = lp_bytes / 8;   // words a buffer
    const uint32_t ctrl  = dft_ctrl(g) | DFT_CTRL_BUFW;
    unsigned       nst   = 0;              // stale buffers written
    char           what[160];

    DftWr(pcie, DFT_CTRL, ctrl);   // both off
    DftWr(pcie, DFT_FAULT, ep_fault ? (ep_fault | 2u << 16) : 0);
    DftWr(pcie, DFT_BSIZE, lp_bytes);

    // the Reader's buffers: frames as dma-frame-test sends them, and the
    // host's checker over the same words
    static dft_chk_t ref;
    dft_chk_start(&ref, g);
    dft_gen_t gen;
    if (h2c)
    {
        uint64_t *f = (uint64_t *)malloc(8 * (dft_words(g) + 1));
        uint64_t *b = (uint64_t *)malloc(8 * bw), *prev = (uint64_t *)calloc(bw, 8);
        unsigned  n = 0, at = 0;
        dft_gen_start(&gen, g, host_fault, host_fault ? 2 : 0);
        for (unsigned k = 0; k < bufs; k++)
        {
            b[0] = dft_bufw(k);
            for (unsigned i = 1; i < bw; i++)
            {
                if (at == n)
                {
                    n  = dft_gen_frame(&gen, f);
                    at = 0;
                }
                b[i] = f[at++];
            }
            const bool      st = stale && k % stale == stale - 1;
            const uint64_t *o  = st ? prev : b;
            dft_chk_bstart(&ref, k);
            dft_chk_buf(&ref, o[0]);
            for (unsigned i = 0; i < bw; i++)
            {
                if (i)
                {
                    dft_chk_word(&ref, o[i]);
                }
                uint64_t a = lp_tx_base + (uint64_t)k * lp_bytes + 8 * i;
                pcie->writeRamWord(a, (uint32_t)o[i], 1);
                pcie->writeRamWord(a + 4, (uint32_t)(o[i] >> 32), 1);
            }
            memcpy(prev, b, 8 * bw);
            nst += st;
        }
        free(f);
        free(b);
        free(prev);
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
        for (unsigned i = 0; i < bufs * bw; i++)
        {
            uint64_t v = pcie->readRamWord(lp_rx_base + 8 * i, 1) |
                         (uint64_t)pcie->readRamWord(lp_rx_base + 8 * i + 4, 1) << 32;
            if (i % bw == 0)
            {
                dft_chk_bstart(&chk, i / bw);
                dft_chk_buf(&chk, v);
            }
            else
            {
                dft_chk_word(&chk, v);
            }
        }
        uint32_t planted = DftRd(pcie, DFT_PLANTED);
        VPrint("===> DMA test, EP to host: %llu frames, %.1f MB/s; errors sync %llu, seq %llu, geom %llu, sum %llu, pixel "
               "words %llu, bseq %llu of %llu buffers; %s faults planted %u\n",
               (unsigned long long)chk.frames, DftRate(&pw), (unsigned long long)chk.sync,
               (unsigned long long)chk.seqe, (unsigned long long)chk.geom, (unsigned long long)chk.sum,
               (unsigned long long)chk.pixe, (unsigned long long)chk.bseqe, (unsigned long long)chk.bufs,
               dft_fault_name[ep_fault], planted);
        Check("DMA test, EP to host: buffers checked", (uint32_t)chk.bufs, bufs);
        Check("DMA test, EP to host: buffer words wrong (bseq)", (uint32_t)chk.bseqe, 0);
        if (ep_fault)
        {
            // each fault in the frames received whole caught; one cut off may show too
            const unsigned whole = DftPlantedIn(g, ep_fault, (uint64_t)bufs * (bw - 1));
            snprintf(what, sizeof what, "DMA test, EP to host: %s faults planted %u, %u in whole frames, caught",
                     dft_fault_name[ep_fault], planted, whole);
            Check(what, whole > 0 && planted >= whole && dft_chk_count(&chk, ep_fault) >= whole, 1);
        }
        else
        {
            Check("DMA test, EP to host: errors", (uint32_t)dft_chk_errors(&chk), 0);
            Check("DMA test, EP to host: frames > 1", chk.frames > 1, 1);
        }
    }
    if (h2c)
    {
        snprintf(what, sizeof what, "DMA test, host to EP (fault %s%s): Reader buffers", dft_fault_name[host_fault],
                 stale ? ", stale buffers" : "");
        Check(what, r, bufs);
        uint32_t e = DftRd(pcie, DFT_ERRS), fr = DftRd(pcie, DFT_FRAMES), pix = DftRd(pcie, DFT_PIX);
        uint32_t fs = DftRd(pcie, DFT_FIRST_SEQ), fp = DftRd(pcie, DFT_FIRST_POS);
        uint32_t nb = DftRd(pcie, DFT_BUFS), be = DftRd(pcie, DFT_BERRS);
        uint32_t ee = 0;
        uint64_t s[4] = {ref.sync, ref.seqe, ref.geom, ref.sum};
        for (unsigned i = 0; i < 4; i++)
        {
            ee |= (uint32_t)(s[i] > 255 ? 255 : s[i]) << (8 * i);
        }
        VPrint("===> DMA test, host to EP: %u frames, %.1f MB/s; errors 0x%08x (sync, seq, geom, sum), pixel words %u, "
               "bseq %u of %u buffers; %s faults planted %llu, %u stale buffers\n",
               fr, DftRate(&pr), e, pix, be & 0xffu, nb, dft_fault_name[host_fault],
               (unsigned long long)gen.planted, nst);
        Check("DMA test, host to EP: frames checked", fr, (uint32_t)ref.frames);
        Check("DMA test, host to EP: errors sync, seq, geom, sum", e, ee);
        Check("DMA test, host to EP: pixel words wrong", pix, (uint32_t)ref.pixe);
        Check("DMA test, host to EP: first bad frame", fs, ref.first_vld ? ref.first_seq : 0);
        Check("DMA test, host to EP: first bad word", fp, ref.first_vld ? (0x80000000u | ref.first_pos) : 0);
        Check("DMA test, host to EP: buffers checked", nb, (uint32_t)ref.bufs);
        Check("DMA test, host to EP: bseq", be & 0xffu, (uint32_t)ref.bseqe);
        Check("DMA test, host to EP: first bad buffer", DftRd(pcie, DFT_BFIRST_EXP), ref.bfirst_vld ? ref.bfirst_exp : 0);

        // the first-error record: as the host's
        uint32_t rec = DftRd(pcie, DFT_REC);
        Check("DMA test, host to EP: record valid, kind",
              rec & 0x80000007u, ref.rec_vld ? (0x80000000u | ref.rec_kind) : 0);
        if (ref.rec_vld)
        {
            uint64_t exp = DftRd(pcie, DFT_REC_EXP) | (uint64_t)DftRd(pcie, DFT_REC_EXP + 4) << 32;
            uint64_t rcv = DftRd(pcie, DFT_REC_RCV) | (uint64_t)DftRd(pcie, DFT_REC_RCV + 4) << 32;
            Check("DMA test, host to EP: record, word expected (low)", (uint32_t)exp, (uint32_t)ref.rec_exp);
            Check("DMA test, host to EP: record, word expected (high)", (uint32_t)(exp >> 32), (uint32_t)(ref.rec_exp >> 32));
            Check("DMA test, host to EP: record, word received (low)", (uint32_t)rcv, (uint32_t)ref.rec_rcv);
            Check("DMA test, host to EP: record, word received (high)", (uint32_t)(rcv >> 32), (uint32_t)(ref.rec_rcv >> 32));
            Check("DMA test, host to EP: record, buffer", DftRd(pcie, DFT_REC_BUF), ref.rec_buf);
            Check("DMA test, host to EP: record, word in it", DftRd(pcie, DFT_REC_BOFF), ref.rec_boff);
        }
        if (stale)
        {
            Check("DMA test, host to EP: each stale buffer in bseq", nst > 0 && (be & 0xffu) == nst, 1);
        }
        else if (host_fault)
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
           dft_scene_name[g.scene], g.logos ? " (logos built in)" : "", 8 * dft_words(&g), DFT_RUN_BUFS, lp_bytes);
    LpWr(pcie, LP_DMA0 + LP_DMA_LOOPBACK, 0);
    DftWr(pcie, DFT_SIZE, g.w | g.h << 16);
    DftWr(pcie, DFT_LIMIT, 0);

    DftRun(pcie, &g, true, false, DFT_F_OFF, DFT_F_OFF, 0);
    DftRun(pcie, &g, false, true, DFT_F_OFF, DFT_F_OFF, 0);
    DftRun(pcie, &g, false, true, DFT_F_OFF, DFT_F_OFF, 4);   // every 4th buffer stale: bseq
    for (unsigned f = 1; f < DFT_F_KINDS; f++)
    {
        DftRun(pcie, &g, true, false, f, DFT_F_OFF, 0);
        DftRun(pcie, &g, false, true, DFT_F_OFF, f, 0);
    }
    g.scene = DFT_BALL;   // both ways at once, another scene, no overlay
    g.overlay = 0;
    DftRun(pcie, &g, true, true, DFT_F_OFF, DFT_F_OFF, 0);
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
