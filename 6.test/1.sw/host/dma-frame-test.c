// SPDX-FileCopyrightText: 2026 Chili.CHIPS
//
// SPDX-License-Identifier: BSD-3-Clause

//==========================================================================
// openCologne-PCIE * NLnet-sponsored open-source implementation
//--------------------------------------------------------------------------
// Description:
//   dma-frame-test: the DMA test (top_pkg PLUS_DMA_TEST) from the Linux host.
//   EP -> host (c2h): the EP's generator sends moving pictures through the
//   DMA Writer; this tool checks every frame, every pixel, against
//   dma_frame.h. host -> EP (h2c): it sends the same frames through the DMA
//   Reader; the EP's checker counts what is wrong, in its registers.
//
//   Idea and first seed: Goran Mahovlic (Intergalaktik): PLUS_DMA_FRAMESRC
//   and his host checker. This is our take, with moving scenes, both
//   directions and planted faults.
//
//   Planted faults prove the checkers: -f has the EP plant one kind into one
//   c2h frame in N, -F has this tool plant it into h2c frames. Each planted
//   fault must show in its checker. -S runs that self-test with no board.
//
//   Demo: -o - writes the c2h frames as raw RGB565 for ffplay, at most -r
//   frames a second. The overlay shows the scene, the frame and this tool's
//   MB/s and error count, which it writes into the EP every second.
//
//   Buffer words (always on): word 0 of every DMA buffer carries its number.
//   h2c: this tool numbers the buffers it fills, the EP checks them against
//   the buffers its Reader reads. c2h: the EP numbers them, this tool checks
//   them against the buffers it reads. bseq > 0: the wrong buffer, the
//   host's side (stale, skipped, repeated). bseq 0 with frame errors: the
//   data changed in the card or on the link.
//
//   First error: both checkers keep a record of it (kind, word expected
//   and received, buffer and word in it; the EP's also the time and
//   the link counters). -x stops at the first error:
//   the EP halts both ways, this tool stops reading, and the bad buffer is
//   dumped from host memory.
//
//   Build with a board: copy this file, dma_frame.h and dma_frame_logos.h
//   into LitePCIe's software/user (with our csr.h and soc.h, as for
//   litepcie_util), then
//     gcc -O2 -I../kernel -Iliblitepcie -o dma-frame-test dma-frame-test.c liblitepcie/liblitepcie.a
//   Without LitePCIe (self-test and pictures only):
//     gcc -O2 -DDFT_NO_BOARD -o dma-frame-test dma-frame-test.c
//
//   Exit 0 only with 0 errors of every kind and more than 0 frames checked
//   in each direction run; with planted faults, only when every one showed.
//==========================================================================

#include <errno.h>
#include <signal.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <strings.h>
#include <time.h>
#include <unistd.h>

#include "dma_frame.h"

#ifndef DFT_NO_BOARD
#include "liblitepcie.h"
#include "csr.h"
#define DFT_CSR          (CSR_CTRL_BASE + DFT_BANK)  // BAR0 0xC800
#endif

static volatile sig_atomic_t keep_running = 1;
static void on_sigint(int s)
{
    (void)s;
    keep_running = 0;
}

// zeroed memory, or the tool ends: it cannot run without it
static void *alloc0(size_t n)
{
    void *p = calloc(1, n);
    if (!p) {
        perror("calloc");
        exit(2);
    }
    return p;
}

#ifndef DFT_NO_BOARD
static double now_s(void)
{
    struct timespec t;
    clock_gettime(CLOCK_MONOTONIC, &t);
    return t.tv_sec + t.tv_nsec * 1e-9;
}
#endif

// a scene by its name or a start of it that fits one only, or its number;
// -1 when it fits more ("b": bars, ball, bird)
static int parse_scene(const char *s)
{
    int    hit = -1, hits = 0;
    size_t n   = strlen(s);
    for (unsigned i = 0; n && i < 5; i++) {
        if (!strncasecmp(s, dft_scene_name[i], n)) {
            hit = (int)i;
            hits++;
        }
    }
    if (hits) {
        return hits == 1 ? hit : -1;
    }
    return atoi(s);
}

// KIND[:N]: a fault kind by name or number, one frame in N (default 16)
static void parse_fault(const char *s, unsigned *kind, unsigned *every)
{
    char name[16] = {0};
    sscanf(s, "%15[^:]", name);
    *kind = (unsigned)atoi(name);
    for (unsigned i = 1; i < DFT_F_KINDS; i++) {
        if (!strcmp(name, dft_fault_name[i])) {
            *kind = i;
        }
    }
    const char *c = strchr(s, ':');
    *every        = c ? (unsigned)atoi(c + 1) : 16u;
    if (*kind == 0 || *kind >= DFT_F_KINDS || *every < 2) {  // every frame bad: no frame to resync on
        fprintf(stderr, "bad fault \"%s\": pix magic seq geom sum drop dup (or 1-7), :N of 2 or more\n", s);
        exit(2);
    }
}

#ifndef DFT_NO_BOARD
static void print_chk(const char *who, const dft_chk_t *c)
{
    printf("%s: %llu frames checked, errors: sync %llu, seq %llu, geom %llu, sum %llu, pixel words %llu", who,
           (unsigned long long)c->frames, (unsigned long long)c->sync, (unsigned long long)c->seqe,
           (unsigned long long)c->geom, (unsigned long long)c->sum, (unsigned long long)c->pixe);
    if (c->first_vld) {
        printf("; first at frame %u word %u", c->first_seq, c->first_pos);
    }
    printf("\n%s: %llu buffers checked, bseq %llu", who, (unsigned long long)c->bufs, (unsigned long long)c->bseqe);
    if (c->bfirst_vld) {
        printf("; first: buffer %u carried %u%s", c->bfirst_exp, c->bfirst_rcv, c->bfirst_nomg ? " (no buffer word)" : "");
    }
    printf("\n");
    if (c->rec_vld) {
        printf("%s: first error %s, buffer %u word %u, frame time %u us: expected %016llx, received %016llx\n", who,
               dft_err_name[c->rec_kind], c->rec_buf, c->rec_boff, c->rec_us, (unsigned long long)c->rec_exp,
               (unsigned long long)c->rec_rcv);
    }
}

// Words around 'at' of a buffer in host memory
static void dump_buf(const char *who, const uint64_t *w, unsigned at)
{
    unsigned n = DMA_BUFFER_SIZE / 8, a = at > 4 ? at - 4 : 0;
    printf("%s: the buffer in host memory, words %u to %u of %u:\n", who, a, a + 7 < n ? a + 7 : n - 1, n);
    for (unsigned i = a; i < a + 8 && i < n; i++) {
        printf("  %5u: %016llx%s\n", i, (unsigned long long)w[i], i == at ? "  <--" : "");
    }
}
#endif

// ---- Raw RGB565 frames for ffplay, at most 'fps' a second ------------------------

static FILE  *dump;
static double dump_fps = 30;

#ifndef DFT_NO_BOARD
static double dump_next;

static void dump_frame(const dft_geom_t *g, const uint64_t *w, unsigned n)
{
    if (!dump || n != dft_words(g) || now_s() < dump_next) {
        return;
    }
    dump_next = now_s() + 1.0 / dump_fps;
    fwrite(w + DFT_HDR_WORDS, 8, n - DFT_HDR_WORDS - 1, dump);
    fflush(dump);
}
#endif

// ---- Self-test: no board --------------------------------------------------------
// The checker against the generator, the words in DMA buffers of SELF_BW
// with their buffer words: clean, then each fault kind planted in one frame
// in 3, then a stale buffer in 4 (a copy of the one before). Each planted
// fault must show in its counter, a stale buffer in bseq, and a clean run
// must show nothing

#define SELF_BW          16u
#define SELF_STALE       DFT_F_KINDS  // the kind after the frame faults

// The words s[0..n) into buffers, each with its buffer word, into the
// checker; every stale-th buffer read as the one before. Returns those
static unsigned self_feed(dft_chk_t *chk, const uint64_t *s, unsigned n, unsigned stale)
{
    uint64_t b[SELF_BW], prev[SELF_BW] = {0};
    unsigned planted = 0;
    for (unsigned at = 0, k = 0; at < n; k++) {
        unsigned m = 0;
        b[m++]     = dft_bufw(k);
        while (m < SELF_BW && at < n) {
            b[m++] = s[at++];
        }
        int             st = stale && m == SELF_BW && k % stale == stale - 1;
        const uint64_t *r  = st ? prev : b;
        dft_chk_bstart(chk, k);
        dft_chk_buf(chk, r[0]);
        for (unsigned i = 1; i < m; i++) {
            dft_chk_word(chk, r[i]);
        }
        memcpy(prev, b, sizeof b);
        planted += (unsigned)st;
    }
    return planted;
}

static int self_test(const dft_geom_t *g0, unsigned frames)
{
    unsigned  fw   = dft_words(g0) + 1;
    uint64_t *buf  = alloc0(8 * fw * (frames + 1));
    int       fail = 0;
    for (unsigned scene = 0; scene < 5; scene++) {
        for (unsigned kind = 0; kind <= SELF_STALE; kind++) {
            unsigned   fault = kind == SELF_STALE ? DFT_F_OFF : kind;
            dft_geom_t g     = *g0;
            dft_gen_t  gen;
            dft_chk_t *chk = alloc0(sizeof *chk);
            unsigned   n   = 0;
            g.scene        = scene;
            dft_gen_start(&gen, &g, fault, fault ? 3 : 0);
            dft_chk_start(chk, &g);
            for (unsigned f = 0; f <= frames; f++) {
                if (f == frames) {  // a clean frame last: a drop shows in the frame after it
                    gen.fault = DFT_F_OFF;
                }
                gen.us = 1000u * f;
                n += dft_gen_frame(&gen, buf + n);
            }
            unsigned stale   = self_feed(chk, buf, n, kind == SELF_STALE ? 4 : 0);
            uint64_t planted = kind == SELF_STALE ? stale : gen.planted;
            uint64_t got     = kind == SELF_STALE ? chk->bseqe : dft_chk_count(chk, fault);
            int      ok;
            if (kind == SELF_STALE) {
                ok = planted > 0 && got == planted;
            }
            else if (kind) {
                ok = got >= planted && planted > 0 && chk->bseqe == 0;
            }
            else {
                ok = dft_chk_errors(chk) == 0 && chk->frames == frames + 1 && chk->bufs > 0;
            }
            printf("self-test %-5s %-5s planted %3llu, caught %3llu: %s\n", dft_scene_name[scene],
                   kind == SELF_STALE ? "stale" : dft_fault_name[kind], (unsigned long long)planted,
                   (unsigned long long)got, ok ? "ok" : "FAILED");
            fail |= !ok;
            free(chk);
        }
    }
    free(buf);
    printf("%s\n", fail ? "SELF-TEST FAILED" : "SELF-TEST PASSED");
    return fail;
}

// ---- Pictures: one frame of each scene, as PPM ----------------------------------

static void render(const dft_geom_t *g0, const char *prefix, uint32_t seq)
{
    uint64_t *buf = alloc0(8 * (dft_words(g0) + 1));
    uint8_t   host_text[16];
    memcpy(host_text, "OPENCOLOGNE-PCIE", 16);
    for (unsigned scene = 0; scene < 5; scene++) {
        dft_geom_t g = *g0;
        char       name[256];
        g.scene      = scene;
        dft_frame(&g, seq, 0, 0, host_text, DFT_F_OFF, buf);
        snprintf(name, sizeof name, "%s-%u.ppm", prefix, scene);
        FILE *f = fopen(name, "wb");
        if (!f) {
            perror(name);
            exit(2);
        }
        fprintf(f, "P6\n%u %u\n255\n", g.w, g.h);
        for (unsigned i = 0; i < g.w * g.h; i++) {
            unsigned p = (unsigned)(buf[DFT_HDR_WORDS + i / 4] >> (16 * (i % 4))) & 0xffffu;
            fputc(((p >> 11) & 31) << 3, f);
            fputc(((p >> 5) & 63) << 2, f);
            fputc((p & 31) << 3, f);
        }
        fclose(f);
        printf("%s: %s\n", name, dft_scene_name[scene]);
    }
    free(buf);
}

#ifndef DFT_NO_BOARD
// ---- With a board -----------------------------------------------------------------

static int fd;

static uint32_t rd(uint32_t r)
{
    return litepcie_readl(fd, DFT_CSR + r);
}

static void wr(uint32_t r, uint32_t v)
{
    litepcie_writel(fd, DFT_CSR + r, v);
}

// The overlay's host characters: MB/s and the errors so far
static void overlay_text(double mbs, uint64_t errors)
{
    char t[40];
    memset(t, ' ', sizeof t);  // 16 characters, e.g. "182.3MB/S ERR  0"
    snprintf(t, sizeof t, "%5.1fMB/S ERR%3llu", mbs > 999.9 ? 999.9 : mbs,
             (unsigned long long)(errors > 999 ? 999 : errors));
    for (unsigned i = 0; i < 4; i++) {
        wr(DFT_TEXT + 4 * i, (uint32_t)t[4 * i] | (uint32_t)t[4 * i + 1] << 8 | (uint32_t)t[4 * i + 2] << 16 |
                                 (uint32_t)t[4 * i + 3] << 24);
    }
}

typedef struct {
    int      c2h, h2c, seconds, stop;
    unsigned ep_fault, ep_every, host_fault, host_every;
} run_t;

// The EP checker's first-error record (DFT_REC); returns its valid bit
static int print_rec(void)
{
    uint32_t v[DFT_REC_WORDS];
    for (unsigned i = 0; i < DFT_REC_WORDS; i++) {
        v[i] = rd(DFT_REC + 4 * i);
    }
    if (!(v[0] >> 31)) {
        return 0;
    }
    unsigned k = v[0] & 7u;
    printf("host -> EP: first error %s%s at %u us, buffer %u word %u: expected %08x%08x, received %08x%08x\n",
           k < DFT_E_KINDS ? dft_err_name[k] : "?", (v[0] >> 8) & 1u ? " (halted)" : "", v[1], v[6], v[7], v[3], v[2],
           v[5], v[4]);
    printf("host -> EP: link counters then: code errors %u, Naks received %u, Recovery %u, replay timeouts %u, "
           "link downs %u (low 16 bits; now: ep-link-test -c)\n",
           v[8] & 0xffffu, v[8] >> 16, v[9] & 0xffffu, v[9] >> 16, v[10] & 0xffffu);
    return 1;
}

// Faults in the frames that fit whole in 'words' frame words, planted one
// frame in 'every' as the EP does; our own generator counts them. The EP's
// count (DFT_PLANTED) is higher: its generator runs ahead into the Writer's
// FIFO and past the end of the run, words we never read
static unsigned planted_in(const dft_geom_t *g, unsigned fault, unsigned every, uint64_t words)
{
    uint64_t *f  = alloc0(8 * (dft_words(g) + 1));
    uint64_t  at = 0;
    unsigned  n  = 0;
    dft_gen_t x;
    dft_gen_start(&x, g, fault, every);
    for (;;) {
        unsigned p = (unsigned)x.planted;
        at += dft_gen_frame(&x, f);
        if (at > words) {  // this frame cut off
            n = p;
            break;
        }
    }
    free(f);
    return n;
}

static int board(const char *dev, dft_geom_t *g, const run_t *r)
{
    static struct litepcie_dma_ctrl dma;
    dma.use_writer = r->c2h;
    dma.use_reader = r->h2c;
    dma.loopback   = 0;
    if (litepcie_dma_init(&dma, dev, 1)) {  // zero copy: the driver's own buffers
        return 2;
    }
    fd           = dma.fds.fd;
    uint32_t id  = rd(DFT_ID);
    if ((id & ~DFT_ID_LOGOS) != DFT_ID_VALUE) {
        fprintf(stderr, "0xC800 reads 0x%08x: this tool needs DMA test v%u (PLUS_DMA_TEST = 1, this repo's RTL)\n", id,
                DFT_VERSION);
        litepcie_dma_cleanup(&dma);
        return 2;
    }

    dft_chk_t *chk  = alloc0(sizeof *chk);
    unsigned   nw   = dft_words(g) + 1;
    uint64_t  *rx   = alloc0(8 * (nw + DMA_BUFFER_SIZE / 8));  // a frame being put together
    uint64_t  *tx   = alloc0(8 * nw);  // the frame being sent
    unsigned   rx_n = 0, tx_n = 0, tx_at = 0;
    uint64_t   c2h_bytes = 0, h2c_bytes = 0, lost = 0;
    uint32_t   c2h_bufs = 0, h2c_bufs = 0;  // buffers read, filled: their numbers
    dft_gen_t  gen;
    int        fail = 0, stopped = 0;
    g->logos = !!(id & DFT_ID_LOGOS);
    printf("EP: DMA test v%u%s; MPS %u, MRRS %u bytes; %ux%u, scene %s, frames of %u bytes, buffers of %u\n",
           id & 0xffu, g->logos ? " with logos" : "", litepcie_readl(fd, CSR_PCIE_PHY_MAX_PAYLOAD_SIZE_ADDR),
           litepcie_readl(fd, CSR_PCIE_PHY_MAX_REQUEST_SIZE_ADDR), g->w, g->h,
           g->demo ? "demo" : dft_scene_name[g->scene], 8 * dft_words(g), (unsigned)DMA_BUFFER_SIZE);

    // start: settings, then the engines, then generator and checker
    uint32_t ctrl = dft_ctrl(g) | DFT_CTRL_BUFW | (r->stop ? DFT_CTRL_STOP : 0);
    wr(DFT_CTRL, ctrl);
    wr(DFT_SIZE, g->w | g->h << 16);
    wr(DFT_LIMIT, 0);
    wr(DFT_FAULT, r->ep_fault | r->ep_every << 16);
    wr(DFT_BSIZE, DMA_BUFFER_SIZE);
    overlay_text(0, 0);
    dft_chk_start(chk, g);
    dft_gen_start(&gen, g, r->host_fault, r->host_fault ? r->host_every : 0);
    memcpy(gen.host_text, "HOST TO EP      ", 16);
    wr(DFT_CTRL, ctrl | (r->h2c ? DFT_CTRL_CHK : 0));  // the checker before the Reader: its buffer 0
    dma.writer_enable = r->c2h;
    dma.reader_enable = r->h2c;
    litepcie_dma_process(&dma);
    wr(DFT_CTRL, ctrl | (r->c2h ? DFT_CTRL_GEN : 0) | (r->h2c ? DFT_CTRL_CHK : 0));

    double t0 = now_s(), t_last = t0, end = t0 + r->seconds;
    uint64_t last_bytes = 0;
    while (keep_running && !stopped && now_s() < end) {
        litepcie_dma_process(&dma);
        if (r->c2h && dma.buffers_available_read > DMA_BUFFER_COUNT) {  // the host fell behind
            lost += dma.buffers_available_read - DMA_BUFFER_COUNT;
        }
        char *b;
        while (!stopped && (b = litepcie_dma_next_read_buffer(&dma)) != NULL) {  // EP -> host
            const uint64_t *w = (const uint64_t *)b;
            dft_chk_bstart(chk, c2h_bufs++);
            dft_chk_buf(chk, w[0]);
            for (unsigned i = 1; i < DMA_BUFFER_SIZE / 8; i++) {
                unsigned pos = chk->pos;
                dft_chk_word(chk, w[i]);
                rx[rx_n++] = w[i];
                if (pos != DFT_C_HDR0 && chk->pos == DFT_C_HDR0) {  // a frame ended
                    dump_frame(g, rx, rx_n);
                    rx_n = 0;
                }
                else if (chk->pos == DFT_C_HDR0 || rx_n == nw) {
                    rx_n = 0;
                }
            }
            c2h_bytes += DMA_BUFFER_SIZE;
            if (r->stop && chk->rec_vld) {  // stop here: this buffer is the bad one
                wr(DFT_CTRL, ctrl);
                dump_buf("EP -> host", w, chk->rec_boff);
                stopped = 1;
            }
        }
        while (!stopped && (b = litepcie_dma_next_write_buffer(&dma)) != NULL) {  // host -> EP
            uint64_t *w = (uint64_t *)b;
            w[0]        = dft_bufw(h2c_bufs++);
            for (unsigned i = 1; i < DMA_BUFFER_SIZE / 8; i++) {
                if (tx_at == tx_n) {
                    gen.us = (uint32_t)((now_s() - t0) * 1e6);  // our time: the EP sums it, no more
                    tx_n   = dft_gen_frame(&gen, tx);
                    tx_at  = 0;
                }
                w[i] = tx[tx_at++];
            }
            h2c_bytes += DMA_BUFFER_SIZE;
        }
        if (r->stop && r->h2c && !stopped && (rd(DFT_REC) >> 8 & 1u)) {  // the EP halted
            stopped = 1;
        }
        double t = now_s();
        if (t >= t_last + 1.0) {  // once a second: the rates, into the overlay too
            double mbs = (c2h_bytes + h2c_bytes - last_bytes) / (t - t_last) / 1e6;
            overlay_text(mbs, dft_chk_errors(chk) + lost);
            fprintf(stderr, "\r%6.1f s  %6.1f MB/s  c2h frames %llu, errors %llu   ", t - t0, mbs,
                    (unsigned long long)chk->frames, (unsigned long long)dft_chk_errors(chk));
            last_bytes = c2h_bytes + h2c_bytes;
            t_last     = t;
        }
    }
    double secs = now_s() - t0;
    fprintf(stderr, "\n");

    if (r->c2h) {
        print_chk("EP -> host", chk);
        printf("EP -> host: %.1f MB/s, %llu frames sent, %u faults planted, %llu buffers lost by the host\n",
               c2h_bytes / secs / 1e6, (unsigned long long)rd(DFT_SENT), rd(DFT_PLANTED), (unsigned long long)lost);
        if (r->ep_fault) {
            // every fault in the frames we got whole caught; a lost buffer breaks the count
            uint32_t planted = rd(DFT_PLANTED);
            unsigned whole   = planted_in(g, r->ep_fault, r->ep_every, (uint64_t)c2h_bufs * (DMA_BUFFER_SIZE / 8 - 1));
            int      ok      = lost == 0 && whole > 0 && planted >= whole && dft_chk_count(chk, r->ep_fault) >= whole;
            printf("EP -> host: planted %s faults, %u in whole frames: %s\n", dft_fault_name[r->ep_fault], whole,
                   ok ? "caught" : "NOT CAUGHT");
            fail |= !ok;
        }
        else {
            fail |= chk->frames == 0 || dft_chk_errors(chk) != 0 || lost != 0;
        }
    }
    if (r->h2c) {
        uint32_t e = rd(DFT_ERRS), pos = rd(DFT_FIRST_POS), be = rd(DFT_BERRS);
        uint32_t frames = rd(DFT_FRAMES), pix = rd(DFT_PIX), bufs = rd(DFT_BUFS);
        uint64_t errors = (e & 0xff) + ((e >> 8) & 0xff) + ((e >> 16) & 0xff) + (e >> 24) + pix + (be & 0xff);
        printf("host -> EP: %u frames checked, errors: sync %u, seq %u, geom %u, sum %u, pixel words %u", frames,
               e & 0xff, (e >> 8) & 0xff, (e >> 16) & 0xff, e >> 24, pix);
        if (pos >> 31) {
            printf("; first at frame %u word %u", rd(DFT_FIRST_SEQ), pos & 0xffffffu);
        }
        printf("\nhost -> EP: %u buffers checked, bseq %u", bufs, be & 0xff);
        if (be >> 31) {
            printf("; first: buffer %u carried %u%s", rd(DFT_BFIRST_EXP), rd(DFT_BFIRST_RCV),
                   (be >> 30) & 1u ? " (no buffer word)" : "");
        }
        printf("\n");
        if (print_rec() && r->stop) {  // the bad buffer, as it is in host memory now
            uint32_t n = rd(DFT_REC_BUF);
            dump_buf("host -> EP", (const uint64_t *)(dma.buf_wr + (n % DMA_BUFFER_COUNT) * DMA_BUFFER_SIZE),
                     rd(DFT_REC_BOFF));
        }
        printf("host -> EP: %.1f MB/s, %llu frames sent, %llu faults planted\n", h2c_bytes / secs / 1e6,
               (unsigned long long)gen.seq, (unsigned long long)gen.planted);
        if (r->host_fault) {
            dft_chk_t ep = {0};  // the EP's counts, for dft_chk_count()
            ep.sync = e & 0xff, ep.seqe = (e >> 8) & 0xff, ep.geom = (e >> 16) & 0xff, ep.sum = e >> 24, ep.pixe = pix;
            int ok = gen.planted > 0 && dft_chk_count(&ep, r->host_fault) > 0;
            printf("host -> EP: planted %s faults %s\n", dft_fault_name[r->host_fault], ok ? "caught" : "NOT CAUGHT");
            fail |= !ok;
        }
        else {
            fail |= frames == 0 || bufs == 0 || errors != 0;
        }
    }
    if (r->c2h || r->h2c) {
        printf("bseq > 0: the wrong buffer, the host's side; bseq 0 with frame errors: the card or the link\n");
    }
    wr(DFT_CTRL, dft_ctrl(g));  // generator and checker off, counts kept; a halt ends
    dma.writer_enable = dma.reader_enable = 0;
    litepcie_dma_process(&dma);
    litepcie_dma_cleanup(&dma);
    free(chk);
    free(rx);
    free(tx);
    return fail;
}
#endif

static void usage(void)
{
    fprintf(stderr,
            "usage: dma-frame-test [-c DEV] [-d c2h|h2c|both] [-t SEC] [-s SCENE] [-D N] [-p N] [-W W] [-H H] [-n]\n"
            "                      [-f KIND[:N]] [-F KIND[:N]] [-x] [-o FILE|-] [-r FPS] [-S] [-R PREFIX]\n"
            "  -c  the LitePCIe device (default /dev/litepcie0)   -d  direction (default c2h)\n"
            "  -t  seconds (default 10)                            -s  bars focus ball bird logos (or 0-4)\n"
            "  -D  demo: the scenes in turn, 2^N frames each       -p  pace: the picture steps every 2^N frames\n"
            "  -W  width, a multiple of 4 (default 320)           -H  height (default 240)\n"
            "  -n  no overlay\n"
            "  -f  the EP plants a fault into one c2h frame in N  -F  this tool, into one h2c frame in N\n"
            "      KIND: pix magic seq geom sum drop dup\n"
            "  -x  stop at the first error: the EP halts, the bad buffer is dumped\n"
            "  -o  c2h frames as raw RGB565 to a file or stdout   -r  at most FPS of them a second (default 30)\n"
            "  -S  self-test, no board                             -R  one frame of each scene, PREFIX-N.ppm\n"
            "Demo: sudo ./dma-frame-test -D 12 -p 4 -t 3600 -o - | ffplay -f rawvideo -pixel_format rgb565le"
            " -video_size 320x240 -\n");
    exit(2);
}

int main(int argc, char **argv)
{
    dft_geom_t  g      = {.w = 320, .h = 240, .scene = DFT_BARS, .overlay = 1, .logos = 1};
    const char *dev    = "/dev/litepcie0", *out = NULL, *prefix = NULL;
    int         self   = 0, stop = 0, c;
    unsigned    ep_fault = 0, ep_every = 0, host_fault = 0, host_every = 0, seconds = 10, c2h = 1, h2c = 0;

    while ((c = getopt(argc, argv, "c:d:t:s:D:p:W:H:nf:F:xo:r:SR:h")) != -1) {
        switch (c) {
        case 'c': dev = optarg; break;
        case 'd':
            c2h = !strcmp(optarg, "c2h") || !strcmp(optarg, "both");
            h2c = !strcmp(optarg, "h2c") || !strcmp(optarg, "both");
            if (!c2h && !h2c) {
                usage();
            }
            break;
        case 't': seconds = (unsigned)atoi(optarg); break;
        case 's': g.scene = (unsigned)parse_scene(optarg); break;
        case 'D': g.demo = (unsigned)atoi(optarg) & 31u; break;
        case 'p': g.pace = (unsigned)atoi(optarg) & 7u; break;
        case 'W': g.w = (unsigned)atoi(optarg); break;
        case 'H': g.h = (unsigned)atoi(optarg); break;
        case 'n': g.overlay = 0; break;
        case 'f': parse_fault(optarg, &ep_fault, &ep_every); break;
        case 'F': parse_fault(optarg, &host_fault, &host_every); break;
        case 'o': out = optarg; break;
        case 'r': dump_fps = atof(optarg); break;
        case 'x': stop = 1; break;
        case 'S': self = 1; break;
        case 'R': prefix = optarg; break;
        default: usage();
        }
    }
    if (g.w < 4 || g.w > DFT_W_MAX || g.w % 4 || g.h < 1 || g.h > DFT_H_MAX || g.scene > DFT_LOGOS) {
        fprintf(stderr, "bad size or scene: width 4..%u, a multiple of 4; height 1..%u; scene 0-4\n", DFT_W_MAX,
                DFT_H_MAX);
        return 2;
    }
    if (self) {
        dft_geom_t s = g;
        s.w = 32, s.h = 12, s.overlay = 1;
        return self_test(&s, 3 * (s.w + s.h));  // the slide round three times
    }
    if (prefix) {
        render(&g, prefix, 300);
        return 0;
    }
    if (out) {
        dump = strcmp(out, "-") ? fopen(out, "wb") : stdout;
        if (!dump) {
            perror(out);
            return 2;
        }
    }
    signal(SIGINT, on_sigint);
#ifdef DFT_NO_BOARD
    (void)dev, (void)ep_fault, (void)ep_every, (void)host_fault, (void)host_every, (void)seconds, (void)c2h, (void)h2c,
        (void)stop;
    fprintf(stderr, "built with DFT_NO_BOARD: -S and -R only\n");
    return 2;
#else
    run_t r = {.c2h = (int)c2h, .h2c = (int)h2c, .seconds = (int)seconds, .stop = stop, .ep_fault = ep_fault,
               .ep_every = ep_every, .host_fault = host_fault, .host_every = host_every};
    int   fail = board(dev, &g, &r);
    printf("%s\n", fail ? "FAIL" : "PASS");
    return fail;
#endif
}

// -----------------------------------------------------------------------------
// Project:     openCologne-PCIE
// Description: NLnet-sponsored open-source implementation
// Version:     1.0
// Date:        Dec 17, 2026
// -----------------------------------------------------------------------------
