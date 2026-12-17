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

static volatile int keep_running = 1;
static void on_sigint(int s)
{
    (void)s;
    keep_running = 0;
}

#ifndef DFT_NO_BOARD
static double now_s(void)
{
    struct timespec t;
    clock_gettime(CLOCK_MONOTONIC, &t);
    return t.tv_sec + t.tv_nsec * 1e-9;
}
#endif

static int parse_scene(const char *s)
{
    for (unsigned i = 0; i < 5; i++) {
        if (!strncasecmp(s, dft_scene_name[i], strlen(s))) {
            return (int)i;
        }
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
    printf("\n");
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
// The checker against the generator: clean, then each fault kind planted in
// one frame in 3. Each planted fault must show in its counter, and a clean
// run must show nothing

static int self_test(const dft_geom_t *g0, unsigned frames)
{
    uint64_t *buf  = malloc(8 * (dft_words(g0) + 1));
    int       fail = 0;
    for (unsigned scene = 0; scene < 5; scene++) {
        for (unsigned kind = 0; kind < DFT_F_KINDS; kind++) {
            dft_geom_t g = *g0;
            dft_gen_t  gen;
            dft_chk_t *chk = malloc(sizeof *chk);
            g.scene        = scene;
            dft_gen_start(&gen, &g, kind, kind ? 3 : 0);
            dft_chk_start(chk, &g);
            for (unsigned f = 0; f <= frames; f++) {
                if (f == frames) {  // a clean frame last: a drop shows in the frame after it
                    gen.fault = DFT_F_OFF;
                }
                unsigned n = dft_gen_frame(&gen, buf);
                for (unsigned i = 0; i < n; i++) {
                    dft_chk_word(chk, buf[i]);
                }
            }
            uint64_t got = dft_chk_count(chk, kind);
            int      ok  = kind ? (got >= gen.planted && gen.planted > 0) : (dft_chk_errors(chk) == 0 && chk->frames == frames + 1);
            printf("self-test %-5s %-5s planted %3llu, caught %3llu: %s\n", dft_scene_name[scene], dft_fault_name[kind],
                   (unsigned long long)gen.planted, (unsigned long long)got, ok ? "ok" : "FAILED");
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
    uint64_t *buf = malloc(8 * (dft_words(g0) + 1));
    uint8_t   host_text[16];
    memcpy(host_text, "OPENCOLOGNE-PCIE", 16);
    for (unsigned scene = 0; scene < 5; scene++) {
        dft_geom_t g = *g0;
        char       name[256];
        g.scene      = scene;
        dft_frame(&g, seq, 0, host_text, DFT_F_OFF, buf);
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
    int      c2h, h2c, seconds;
    unsigned ep_fault, ep_every, host_fault, host_every;
} run_t;

static int board(const char *dev, dft_geom_t *g, const run_t *r)
{
    static struct litepcie_dma_ctrl dma;
    dft_chk_t *chk  = calloc(1, sizeof *chk);
    unsigned   nw   = dft_words(g) + 1;
    uint64_t  *rx   = malloc(8 * (nw + DMA_BUFFER_SIZE / 8));  // a frame being put together
    uint64_t  *tx   = malloc(8 * nw);  // the frame being sent
    unsigned   rx_n = 0, tx_n = 0, tx_at = 0;
    uint64_t   c2h_bytes = 0, h2c_bytes = 0, lost = 0;
    dft_gen_t  gen;
    int        fail = 0;

    dma.use_writer = r->c2h;
    dma.use_reader = r->h2c;
    dma.loopback   = 0;
    if (litepcie_dma_init(&dma, dev, 1)) {  // zero copy: the driver's own buffers
        return 2;
    }
    fd           = dma.fds.fd;
    uint32_t id  = rd(DFT_ID);
    if ((id & ~DFT_ID_LOGOS) != DFT_ID_VALUE) {
        fprintf(stderr, "no DMA test in this bitstream (0xC800 reads 0x%08x): build it with PLUS_DMA_TEST = 1\n", id);
        return 2;
    }
    g->logos = !!(id & DFT_ID_LOGOS);
    printf("EP: DMA test v%u%s; MPS %u, MRRS %u bytes; %ux%u, scene %s, frames of %u bytes\n", id & 0xffu,
           g->logos ? " with logos" : "", litepcie_readl(fd, CSR_PCIE_PHY_MAX_PAYLOAD_SIZE_ADDR),
           litepcie_readl(fd, CSR_PCIE_PHY_MAX_REQUEST_SIZE_ADDR), g->w, g->h,
           g->demo ? "demo" : dft_scene_name[g->scene], 8 * dft_words(g));

    // start: settings, then the engines, then generator and checker
    wr(DFT_CTRL, dft_ctrl(g));
    wr(DFT_SIZE, g->w | g->h << 16);
    wr(DFT_LIMIT, 0);
    wr(DFT_FAULT, r->ep_fault | r->ep_every << 16);
    overlay_text(0, 0);
    dft_chk_start(chk, g);
    dft_gen_start(&gen, g, r->host_fault, r->host_fault ? r->host_every : 0);
    memcpy(gen.host_text, "HOST TO EP      ", 16);
    dma.writer_enable = r->c2h;
    dma.reader_enable = r->h2c;
    litepcie_dma_process(&dma);
    wr(DFT_CTRL, dft_ctrl(g) | (r->c2h ? DFT_CTRL_GEN : 0) | (r->h2c ? DFT_CTRL_CHK : 0));

    double t0 = now_s(), t_last = t0, end = t0 + r->seconds;
    uint64_t last_bytes = 0;
    while (keep_running && now_s() < end) {
        litepcie_dma_process(&dma);
        if (r->c2h && dma.buffers_available_read > DMA_BUFFER_COUNT) {  // the host fell behind
            lost += dma.buffers_available_read - DMA_BUFFER_COUNT;
        }
        char *b;
        while ((b = litepcie_dma_next_read_buffer(&dma)) != NULL) {  // EP -> host
            const uint64_t *w = (const uint64_t *)b;
            for (unsigned i = 0; i < DMA_BUFFER_SIZE / 8; i++) {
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
        }
        while ((b = litepcie_dma_next_write_buffer(&dma)) != NULL) {  // host -> EP
            uint64_t *w = (uint64_t *)b;
            for (unsigned i = 0; i < DMA_BUFFER_SIZE / 8; i++) {
                if (tx_at == tx_n) {
                    tx_n  = dft_gen_frame(&gen, tx);
                    tx_at = 0;
                }
                w[i] = tx[tx_at++];
            }
            h2c_bytes += DMA_BUFFER_SIZE;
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
    wr(DFT_CTRL, dft_ctrl(g));  // generator and checker off, counts kept
    dma.writer_enable = dma.reader_enable = 0;
    litepcie_dma_process(&dma);
    fprintf(stderr, "\n");

    if (r->c2h) {
        print_chk("EP -> host", chk);
        printf("EP -> host: %.1f MB/s, %llu frames sent, %u faults planted, %llu buffers lost by the host\n",
               c2h_bytes / secs / 1e6, (unsigned long long)rd(DFT_SENT), rd(DFT_PLANTED), (unsigned long long)lost);
        if (r->ep_fault) {
            uint32_t planted = rd(DFT_PLANTED);
            int      ok      = planted > 0 && dft_chk_count(chk, r->ep_fault) >= planted - 1;  // the last may be cut off
            printf("EP -> host: planted %s faults %s\n", dft_fault_name[r->ep_fault], ok ? "caught" : "NOT CAUGHT");
            fail |= !ok;
        }
        else {
            fail |= chk->frames == 0 || dft_chk_errors(chk) != 0 || lost != 0;
        }
    }
    if (r->h2c) {
        uint32_t e = rd(DFT_ERRS), pos = rd(DFT_FIRST_POS);
        uint32_t frames = rd(DFT_FRAMES), pix = rd(DFT_PIX);
        uint64_t errors = (e & 0xff) + ((e >> 8) & 0xff) + ((e >> 16) & 0xff) + (e >> 24) + pix;
        printf("host -> EP: %u frames checked, errors: sync %u, seq %u, geom %u, sum %u, pixel words %u", frames,
               e & 0xff, (e >> 8) & 0xff, (e >> 16) & 0xff, e >> 24, pix);
        if (pos >> 31) {
            printf("; first at frame %u word %u", rd(DFT_FIRST_SEQ), pos & 0xffffffu);
        }
        printf("\nhost -> EP: %.1f MB/s, %llu frames sent, %llu faults planted\n", h2c_bytes / secs / 1e6,
               (unsigned long long)gen.seq, (unsigned long long)gen.planted);
        if (r->host_fault) {
            dft_chk_t ep = {0};  // the EP's counts, for dft_chk_count()
            ep.sync = e & 0xff, ep.seqe = (e >> 8) & 0xff, ep.geom = (e >> 16) & 0xff, ep.sum = e >> 24, ep.pixe = pix;
            int ok = gen.planted > 0 && dft_chk_count(&ep, r->host_fault) > 0;
            printf("host -> EP: planted %s faults %s\n", dft_fault_name[r->host_fault], ok ? "caught" : "NOT CAUGHT");
            fail |= !ok;
        }
        else {
            fail |= frames == 0 || errors != 0;
        }
    }
    litepcie_dma_cleanup(&dma);
    return fail;
}
#endif

static void usage(void)
{
    fprintf(stderr,
            "usage: dma-frame-test [-c DEV] [-d c2h|h2c|both] [-t SEC] [-s SCENE] [-D N] [-p N] [-W W] [-H H] [-n]\n"
            "                      [-f KIND[:N]] [-F KIND[:N]] [-o FILE|-] [-r FPS] [-S] [-R PREFIX]\n"
            "  -c  the LitePCIe device (default /dev/litepcie0)   -d  direction (default c2h)\n"
            "  -t  seconds (default 10)                            -s  bars focus ball bird logos (or 0-4)\n"
            "  -D  demo: the scenes in turn, 2^N frames each       -p  pace: the picture steps every 2^N frames\n"
            "  -W  width, a multiple of 4 (default 320)           -H  height (default 240)\n"
            "  -n  no overlay\n"
            "  -f  the EP plants a fault into one c2h frame in N  -F  this tool, into one h2c frame in N\n"
            "      KIND: pix magic seq geom sum drop dup\n"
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
    int         self   = 0, c;
    unsigned    ep_fault = 0, ep_every = 0, host_fault = 0, host_every = 0, seconds = 10, c2h = 1, h2c = 0;

    while ((c = getopt(argc, argv, "c:d:t:s:D:p:W:H:nf:F:o:r:SR:h")) != -1) {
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
    (void)dev, (void)ep_fault, (void)ep_every, (void)host_fault, (void)host_every, (void)seconds, (void)c2h, (void)h2c;
    fprintf(stderr, "built with DFT_NO_BOARD: -S and -R only\n");
    return 2;
#else
    run_t r = {.c2h = (int)c2h, .h2c = (int)h2c, .seconds = (int)seconds, .ep_fault = ep_fault, .ep_every = ep_every,
               .host_fault = host_fault, .host_every = host_every};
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
