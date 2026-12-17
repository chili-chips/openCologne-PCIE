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
//   Verilator builds it as C++: the functions keep C names for DPI.
//==========================================================================

#include <stdint.h>
#include <stdlib.h>

#include "dma_frame.h"

#ifdef __cplusplus
extern "C" {
#endif

static dft_geom_t g;
static dft_gen_t  gen, src;
static dft_chk_t  hchk, echk;
static uint64_t  *gbuf, *sbuf;
static unsigned   gn, gat, sn, sat;

void ref_cfg(int w, int h, int scene, int overlay, int pace, int demo, int logos)
{
    g = (dft_geom_t){(unsigned)w, (unsigned)h, (unsigned)scene, (unsigned)overlay, (unsigned)pace, (unsigned)demo,
                     (unsigned)logos};
    free(gbuf);
    free(sbuf);
    gbuf = (uint64_t *)malloc(8 * (dft_words(&g) + 1));
    sbuf = (uint64_t *)malloc(8 * (dft_words(&g) + 1));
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
    gn = gat = 0;
}

long long ref_gen_word(void)
{
    if (gat == gn) {
        gn  = dft_gen_frame(&gen, gbuf);
        gat = 0;
    }
    return (long long)gbuf[gat++];
}

int ref_gen_planted(void)
{
    return (int)gen.planted;
}

void ref_hchk_word(long long w)
{
    dft_chk_word(&hchk, (uint64_t)w);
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
    sn = sat = 0;
}

// the next word for the EP's checker, fed to the reference checker too
long long ref_src_word(void)
{
    if (sat == sn) {
        sn  = dft_gen_frame(&src, sbuf);
        sat = 0;
    }
    dft_chk_word(&echk, sbuf[sat]);
    return (long long)sbuf[sat++];
}

int ref_src_planted(void)
{
    return (int)src.planted;
}

long long ref_echk_count(int fault)
{
    return (long long)dft_chk_count(&echk, (unsigned)fault);
}

// what the EP's registers must read: 0 frames, 1 errs, 2 pix, 3 first_seq, 4 first_pos
int ref_echk_reg(int r)
{
    uint64_t s[4] = {echk.sync, echk.seqe, echk.geom, echk.sum};
    uint32_t v    = 0;
    switch (r) {
    case 0: return (int)(uint32_t)echk.frames;
    case 1:
        for (unsigned i = 0; i < 4; i++) {
            v |= (uint32_t)(s[i] > 255 ? 255 : s[i]) << (8 * i);
        }
        return (int)v;
    case 2: return (int)(uint32_t)(echk.pixe > 0xffffffffull ? 0xffffffffull : echk.pixe);
    case 3: return echk.first_vld ? (int)echk.first_seq : 0;
    default: return echk.first_vld ? (int)(0x80000000u | echk.first_pos) : 0;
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
