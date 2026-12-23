// SPDX-FileCopyrightText: 2026 Chili.CHIPS
//
// SPDX-License-Identifier: BSD-3-Clause

//==========================================================================
// openCologne-PCIE * NLnet-sponsored open-source implementation
//--------------------------------------------------------------------------
// Description:
//   tb_dma_frame_dpi.c: the reference model for tb_dma_frame, through DPI.
//   It is the host's own code, 6.test/1.sw/host/dma_frame.h, so the bench
//   holds the RTL to what dma-frame-test checks on a board.
//     gen   the frames the EP's generator must send, word by word
//     hchk  the host's checker, fed what the EP's generator sent
//     src   frames for the EP's checker, with the host's faults
//     echk  the host's checker fed the same: the EP's counts must match it
//
//   Buffers: a buffer of bl words, word 0 a buffer word with bufw. The host's
//   side (hchk) takes them as dma-frame-test does; src cuts its frames into
//   them, and says which word is a buffer's first and last (the Reader).
//   stale: every stale-th buffer comes as a copy of the one before, as a
//   host would leave a buffer stale: bseq must count each.
//
//   Verilator builds it as C++: the functions keep C names for DPI.
//==========================================================================

#include <stdint.h>
#include <stdlib.h>
#include <string.h>

#include "dma_frame.h"

#ifdef __cplusplus
extern "C" {
#endif

static dft_geom_t g;
static dft_gen_t  gen, src;
static dft_chk_t  hchk, echk;
static uint64_t  *gbuf, *sbuf;
static unsigned   gn, gat, sn, sat;
static unsigned   bl, bufw, stale;  // buffers: words, buffer words on, a stale one in 'stale'
static unsigned   gpos;             // gen: the word in its buffer ...
static uint32_t   gbn;              // ... the buffer
static uint64_t  *hcur, *hprev;     // hchk: the buffer being read, the one before
static unsigned   hn, hplanted;
static uint32_t   hbn;
static uint64_t  *scur, *sprev, *ssend;  // src: the buffer made, the one before, the one sent
static unsigned   spos, slast, splanted;
static uint32_t   sbn;

void ref_cfg(int w, int h, int scene, int overlay, int pace, int demo, int logos)
{
    g = (dft_geom_t){(unsigned)w, (unsigned)h, (unsigned)scene, (unsigned)overlay, (unsigned)pace, (unsigned)demo,
                     (unsigned)logos};
    free(gbuf);
    free(sbuf);
    gbuf = (uint64_t *)malloc(8 * (dft_words(&g) + 1));
    sbuf = (uint64_t *)malloc(8 * (dft_words(&g) + 1));
}

// the buffers, for the next starts: words (2 or more), buffer words, stale
void ref_buf(int words, int on, int stale_every)
{
    bl    = (unsigned)words;
    bufw  = (unsigned)on;
    stale = (unsigned)stale_every;
    free(hcur), free(hprev), free(scur), free(sprev), free(ssend);
    hcur  = (uint64_t *)calloc(bl, 8);
    hprev = (uint64_t *)calloc(bl, 8);
    scur  = (uint64_t *)calloc(bl, 8);
    sprev = (uint64_t *)calloc(bl, 8);
    ssend = (uint64_t *)calloc(bl, 8);
}

static int is_stale(uint32_t n)
{
    return bufw && stale && n % stale == stale - 1;
}

// the overlay's host characters, 4 per int, the first in [7:0]
static void set_text(uint8_t *t, int t0, int t1, int t2, int t3)
{
    int v[4] = {t0, t1, t2, t3};
    for (unsigned i = 0; i < 16; i++) {
        t[i] = (uint8_t)((unsigned)v[i / 4] >> (8 * (i % 4)));
    }
}

void ref_gen_start(int fault, int every, int t0, int t1, int t2, int t3)
{
    dft_gen_start(&gen, &g, (unsigned)fault, (unsigned)every);
    set_text(gen.host_text, t0, t1, t2, t3);
    dft_chk_start(&hchk, &g);
    gn = gat = gpos = gbn = hn = hbn = hplanted = 0;
}

// the generator's next word; us: its time at the header (dma_frame_gen f_us)
long long ref_gen_word(int us)
{
    uint64_t w;
    if (bufw && gpos == 0) {
        w = dft_bufw(gbn++);
    }
    else {
        if (gat == gn) {
            gen.us = (uint32_t)us;
            gn     = dft_gen_frame(&gen, gbuf);
            gat    = 0;
        }
        w = gbuf[gat++];
    }
    if (bufw) {
        gpos = (gpos + 1 == bl) ? 0 : gpos + 1;
    }
    return (long long)w;
}

int ref_gen_planted(void)
{
    return (int)gen.planted;
}

// a buffer read by the host, a stale one in place of it
static void hchk_feed(unsigned n)
{
    int st = is_stale(hbn);
    const uint64_t *b = st ? hprev : hcur;
    dft_chk_bstart(&hchk, hbn);
    for (unsigned i = 0; i < n; i++) {
        if (bufw && i == 0) {
            dft_chk_buf(&hchk, b[0]);
        }
        else {
            dft_chk_word(&hchk, b[i]);
        }
    }
    hplanted += st;
    memcpy(hprev, hcur, 8 * bl);
    hbn++;
    hn = 0;
}

void ref_hchk_word(long long w)
{
    hcur[hn++] = (uint64_t)w;
    if (hn == bl) {
        hchk_feed(bl);
    }
}

void ref_hchk_flush(void)  // the last buffer, cut short
{
    if (hn) {
        hchk_feed(hn);
    }
}

long long ref_hchk_count(int fault)
{
    return (long long)dft_chk_count(&hchk, (unsigned)fault);
}

long long ref_hchk_frames(void)
{
    return (long long)hchk.frames;
}

void ref_src_start(int fault, int every, int t0, int t1, int t2, int t3)
{
    dft_gen_start(&src, &g, (unsigned)fault, (unsigned)every);
    set_text(src.host_text, t0, t1, t2, t3);
    dft_chk_start(&echk, &g);
    sn = sat = spos = sbn = splanted = 0;
    slast = 0;
}

static uint64_t src_frame_word(void)
{
    if (sat == sn) {
        src.us = 0x1000u + 3u * src.seq;  // the host's time: not checked, but in the sums
        sn     = dft_gen_frame(&src, sbuf);
        sat    = 0;
    }
    return sbuf[sat++];
}

// the next word for the EP's checker, fed to the reference checker too
long long ref_src_word(void)
{
    if (spos == 0) {  // the next buffer: made, then sent, or a stale one in its place
        int st = is_stale(sbn);
        for (unsigned i = 0; i < bl; i++) {
            scur[i] = (bufw && i == 0) ? dft_bufw(sbn) : src_frame_word();
        }
        memcpy(ssend, st ? sprev : scur, 8 * bl);
        memcpy(sprev, scur, 8 * bl);
        splanted += st;
        dft_chk_bstart(&echk, sbn);
    }
    uint64_t w = ssend[spos];
    if (bufw && spos == 0) {
        dft_chk_buf(&echk, w);
    }
    else {
        dft_chk_word(&echk, w);
    }
    slast = (spos + 1 == bl);
    spos  = slast ? 0 : spos + 1;
    sbn  += slast;
    return (long long)w;
}

int ref_src_last(void)  // the word just given ends a buffer
{
    return (int)slast;
}

int ref_src_planted(void)
{
    return (int)src.planted;
}

int ref_stale_planted(int ep)  // stale buffers: 0 the host's checker, 1 the EP's
{
    return (int)(ep ? splanted : hplanted);
}

long long ref_echk_count(int fault)
{
    return (long long)dft_chk_count(&echk, (unsigned)fault);
}

// a checker's count: 0 bseq, 1 buffer words, 2 sync, 3 seq, 4 geom, 5 sum, 6 pixel words, 7 the
// record's kind (0: none), 8 its buffer; ep: 0 the host's, 1 the EP's
long long ref_chk_val(int ep, int f)
{
    const dft_chk_t *c = ep ? &echk : &hchk;
    switch (f) {
    case 0: return (long long)c->bseqe;
    case 1: return (long long)c->bufs;
    case 2: return (long long)c->sync;
    case 3: return (long long)c->seqe;
    case 4: return (long long)c->geom;
    case 5: return (long long)c->sum;
    case 6: return (long long)c->pixe;
    case 7: return c->rec_vld ? (long long)c->rec_kind : 0;
    default: return (long long)c->rec_buf;
    }
}

static uint32_t sat8(uint64_t v)
{
    return (uint32_t)(v > 255 ? 255 : v);
}

// what the EP's registers must read: 0 frames, 1 errs, 2 pix, 3 first_seq, 4 first_pos,
// 5 bufs, 6 berrs, 7 bfirst_exp, 8 bfirst_rcv; the record: 9 kind and valid (not halted),
// 10, 11 expected, 12, 13 received, 14 its buffer, 15 its word
int ref_echk_reg(int r)
{
    const dft_chk_t *c = &echk;
    switch (r) {
    case 0: return (int)(uint32_t)c->frames;
    case 1: return (int)(sat8(c->sync) | sat8(c->seqe) << 8 | sat8(c->geom) << 16 | sat8(c->sum) << 24);
    case 2: return (int)(uint32_t)(c->pixe > 0xffffffffull ? 0xffffffffull : c->pixe);
    case 3: return c->first_vld ? (int)c->first_seq : 0;
    case 4: return c->first_vld ? (int)(0x80000000u | c->first_pos) : 0;
    case 5: return (int)(uint32_t)c->bufs;
    case 6:
        return (int)(sat8(c->bseqe) | (c->bfirst_vld ? 0x80000000u : 0) | (c->bfirst_nomg ? 0x40000000u : 0));
    case 7: return (int)c->bfirst_exp;
    case 8: return (int)c->bfirst_rcv;
    case 9: return c->rec_vld ? (int)(0x80000000u | c->rec_kind) : 0;
    case 10: return (int)(uint32_t)c->rec_exp;
    case 11: return (int)(uint32_t)(c->rec_exp >> 32);
    case 12: return (int)(uint32_t)c->rec_rcv;
    case 13: return (int)(uint32_t)(c->rec_rcv >> 32);
    case 14: return (int)c->rec_buf;
    default: return (int)c->rec_boff;
    }
}

#ifdef __cplusplus
}
#endif

// -----------------------------------------------------------------------------
// Project:     openCologne-PCIE
// Description: NLnet-sponsored open-source implementation
// Version:     1.0
// Date:        Dec 17, 2026
// -----------------------------------------------------------------------------
