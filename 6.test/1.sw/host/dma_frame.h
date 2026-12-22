// SPDX-FileCopyrightText: 2026 Chili.CHIPS
//
// SPDX-License-Identifier: BSD-3-Clause

//==========================================================================
// openCologne-PCIE * NLnet-sponsored open-source implementation
//--------------------------------------------------------------------------
// Description:
//   dma_frame.h: the DMA test's frames (PLUS_DMA_TEST), the reference model.
//   The EP's generator and checker (2.rtl/8.dma/test/dma_frame_*.sv) match it bit
//   for bit. dma-frame-test, the co-simulation case and the block bench all
//   use this one file.
//
//   Idea and first seed: Goran Mahovlic (Intergalaktik), PLUS_DMA_FRAMESRC:
//   a frame source in front of the DMA Writer, checked frame by frame on the
//   host. The scenes follow eduBOS5's HDMI labs (02.HDMI123).
//
//   A frame, in 64-bit words, little-endian (version 2):
//     word 0       magic "OCPF" [31:0], sequence number [63:32]
//     word 1       the settings and k (dft_hdr1), the version in [63:61]
//     word 2       the sender's time [31:0], microseconds; [63:32] 0
//     words 3-6    the overlay's text, 32 characters
//     pixels       W * H / 4 words, row by row; RGB565, 4 pixels a word
//     trailer      Fletcher sums over words 2 to the last pixel: s1, s2
//
//   Buffer words (DFT_CTRL_BUFW): word 0 of each DMA buffer is magic "OCPB"
//   [31:0] and the buffer's number [63:32], from 0; the frames go on in the
//   rest. The sender numbers the buffers as it fills them; the checker knows
//   which buffer it reads (the EP from its Reader). So a wrong buffer number
//   is the host's side: a buffer stale, skipped or repeated. Words changed
//   inside the card show in the frames only (sync, sum), with bseq 0.
//
//   The first-error record: the first error of any kind, with the words
//   expected and received, its buffer and the word in it (dft_chk_t rec_*;
//   the EP's at DFT_REC).
//
//   Every pixel is a function of the header: scene, sequence number, k, the
//   text, and x, y. So both checkers work out each expected pixel.
//
//   What is drawn, top layer first:
//     overlay  rows 0-9, 32 characters: the generator's 16 (scene, frame
//              number), then 16 from the host's TEXT registers (MB/s,
//              errors). Both checkers take the text as received, guarded
//              by the trailer, and draw its pixels from it exactly
//     logos    scene LOGOS: five 128 x 48 logos (dma_frame_logos.h),
//              bouncing in frame coordinates, 4 colours each
//     scene    bars, focus chart, ball, bird (eduBOS5 labs 2 and 6), slid
//              as below; the low bits of each colour from x ^ y
//   Demo mode (demo > 0): the scenes in turn, 2^demo frames each, the logos
//   every other turn.
//
//   The slide: step k of every H + W / 4 shows the scene moved down by k
//   rows (k < H), then right by 4 (k - H) columns, a word a step, with every
//   bit inverted. So rows cross the DMA buffers at every offset, and every
//   bit is seen as 0 and 1.
//   Pace p: k and the motion step once every 2^p frames (p 0: every frame).
//
//   The trailer: the pixels are checked one by one against the formula, so
//   the trailer guards the text and words lost, doubled or swapped. Two
//   32-bit sums do that with 64 flip-flops; a CRC-32 over 64 bits a clock
//   would need a large XOR network.
//==========================================================================

#ifndef DMA_FRAME_H
#define DMA_FRAME_H

#include <stdint.h>
#include <string.h>

// ---- Registers --------------------------------------------------------------
// In BAR0 at 0xC800: from LitePCIe's registers (0x8000), 0x4800
#define DFT_BANK         0x4800u
#define DFT_ID           0x00u   // DFT_ID_VALUE when PLUS_DMA_TEST is built in, else 0; [8] logos
#define DFT_CTRL         0x04u   // see DFT_CTRL_*; a 0 -> 1 of [0] or [1] restarts that side
#define DFT_SIZE         0x08u   // [11:0] width, a multiple of 4; [27:16] height
#define DFT_LIMIT        0x0cu   // frames the generator sends, 0: no end
#define DFT_SENT         0x10u   // frames sent
#define DFT_FAULT        0x14u   // [2:0] fault kind, [31:16] one frame in N
#define DFT_PLANTED      0x18u   // faults planted
#define DFT_FRAMES       0x20u   // frames checked
#define DFT_ERRS         0x24u   // [7:0] sync, [15:8] seq, [23:16] geom, [31:24] sum; each stops at 255
#define DFT_PIX          0x28u   // pixel words wrong; stops at 2^32 - 1
#define DFT_FIRST_SEQ    0x2cu   // the first bad word: its frame's sequence number
#define DFT_FIRST_POS    0x30u   // ... its word in the frame [23:0]; [31] valid
#define DFT_BSIZE        0x1cu   // [23:3] the Writer's buffer, bytes: its buffer words' spacing
#define DFT_US           0x34u   // the EP's time now, microseconds
#define DFT_BUFS         0x38u   // buffer words checked
#define DFT_BERRS        0x3cu   // [7:0] bseq, stops at 255; the first bad one: [30] no magic, [31] valid
#define DFT_TEXT         0x40u   // 4 registers: overlay characters 16-31, the first in [7:0]
#define DFT_BFIRST_EXP   0x50u   // the first bad buffer word: the number expected ...
#define DFT_BFIRST_RCV   0x54u   // ... and received
#define DFT_REC          0x60u   // the first-error record: [2:0] kind (DFT_E_*), [8] halted, [31] valid
#define DFT_REC_US       0x64u   // ... when, the EP's microseconds
#define DFT_REC_EXP      0x68u   // ... the word expected, 2 registers, [31:0] first
#define DFT_REC_RCV      0x70u   // ... and received, 2 registers
#define DFT_REC_BUF      0x78u   // ... its buffer: the Reader's buffers since the start
#define DFT_REC_BOFF     0x7cu   // ... the word in it, from 0
#define DFT_REC_LNK      0x80u   // ... the link counters then: [15:0] code errors, [31:16] Naks received;
                                 //     +4: [15:0] Recovery, [31:16] replay timeouts; +8: [15:0] link downs
#define DFT_REC_WORDS    11u     // the record's registers

#define DFT_CTRL_GEN     (1u << 0)
#define DFT_CTRL_CHK     (1u << 1)
#define DFT_CTRL_SCENE(s)   (((s) & 7u) << 2)
#define DFT_CTRL_OVERLAY (1u << 5)
#define DFT_CTRL_BUFW    (1u << 6)            // buffer words, both ways
#define DFT_CTRL_STOP    (1u << 7)            // halt both ways at the EP checker's first error
#define DFT_CTRL_PACE(p)    (((p) & 7u) << 8)    // k and the motion step every 2^p frames
#define DFT_CTRL_DEMO(d)    (((d) & 31u) << 11)  // scenes in turn, 2^d frames each; 0: off

#define DFT_ID_VALUE     0x46540002u  // without logos; DFT_ID_LOGOS with them; [7:0] the version
#define DFT_ID_LOGOS     (1u << 8)
#define DFT_MAGIC        0x4650434fu  // "OCPF" in memory
#define DFT_BMAGIC       0x4250434fu  // "OCPB": a buffer word
#define DFT_VERSION      2u
#define DFT_W_MAX        4092u
#define DFT_H_MAX        4095u
#define DFT_TEXT_N       32u          // overlay characters: 16 from the generator, 16 from the host
#define DFT_HDR_WORDS    7u           // words before the pixels

// The first error's kind
enum dft_err { DFT_E_NONE, DFT_E_SYNC, DFT_E_SEQ, DFT_E_GEOM, DFT_E_PIX, DFT_E_SUM, DFT_E_BSEQ, DFT_E_KINDS };
static const char *const dft_err_name[DFT_E_KINDS] = {"none", "sync", "seq", "geom", "pix", "sum", "bseq"};

enum dft_scene { DFT_BARS = 0, DFT_FOCUS = 1, DFT_BALL = 2, DFT_BIRD = 3, DFT_LOGOS = 4 };  // 5-7: logos too

// Planted faults: the generator puts one into one frame in N
enum dft_fault {
    DFT_F_OFF   = 0,
    DFT_F_PIX   = 1,  // one bit of the first pixel word flipped: bit 13 * seq mod 64
    DFT_F_MAGIC = 2,  // bit 0 of the magic flipped
    DFT_F_SEQ   = 3,  // a sequence number skipped
    DFT_F_GEOM  = 4,  // bit 0 of k in word 1 flipped
    DFT_F_SUM   = 5,  // bit 0 of the trailer flipped
    DFT_F_DROP  = 6,  // the last pixel word left out
    DFT_F_DUP   = 7,  // the first pixel word sent twice
    DFT_F_KINDS = 8
};

static const char *const dft_fault_name[DFT_F_KINDS] = {"off", "pix", "magic", "seq", "geom", "sum", "drop", "dup"};
static const char *const dft_scene_name[5]           = {"BARS ", "FOCUS", "BALL ", "BIRD ", "LOGOS"};

// The settings, as in DFT_CTRL and DFT_SIZE; logos: DFT_ID_LOGOS
typedef struct {
    unsigned w, h, scene, overlay, pace, demo, logos;
} dft_geom_t;

static inline unsigned dft_words(const dft_geom_t *g)  // a frame, 64-bit words
{
    return DFT_HDR_WORDS + 1u + g->w * g->h / 4u;
}

static inline uint32_t dft_ctrl(const dft_geom_t *g)
{
    return DFT_CTRL_SCENE(g->scene) | (g->overlay ? DFT_CTRL_OVERLAY : 0) | DFT_CTRL_PACE(g->pace) |
           DFT_CTRL_DEMO(g->demo);
}

// The scene of frame seq. Demo mode: 8 turns of 2^demo frames, the logos
// every other turn: bars, logos, focus, logos, ball, logos, bird, logos
static inline unsigned dft_scene_of(const dft_geom_t *g, uint32_t seq)
{
    unsigned turn = (seq >> g->demo) & 7u;
    unsigned s    = g->demo ? ((turn & 1u) ? DFT_LOGOS : turn >> 1) : g->scene;
    return (s > DFT_LOGOS) ? DFT_LOGOS : s;
}

// k steps after a frame whose seq has its low 'pace' bits all ones
static inline int dft_steps(const dft_geom_t *g, uint32_t seq)
{
    uint32_t m = (1u << g->pace) - 1u;
    return (seq & m) == m;
}

// ---- Colours, RGB565 ----------------------------------------------------------

#define DFT_WHITE        0xffffu
#define DFT_BLACK        0x0000u
#define DFT_SKY_DARK     0x2104u  // 21 21 21 (eduBOS5 lab 2)
#define DFT_YELLOW       0xfe85u  // FF D1 28, the ball
#define DFT_GREEN        0x5445u  // 55 8B 2F, ground and pipes
#define DFT_SKY_BLUE     0x4e19u  // 4E C0 CA
#define DFT_ORANGE       0xf406u  // F0 80 30, the beak

static inline uint16_t dft_rgb(unsigned r, unsigned g, unsigned b)
{
    return (uint16_t)(((r >> 3) << 11) | ((g >> 2) << 5) | (b >> 3));
}

// ---- What moves: from the step t = seq >> pace, once a frame ---------------------

typedef struct {
    unsigned ball_cx;   // 0..255, a triangle over 512 steps
    unsigned ball_cy;   // 0..127, over 256
    unsigned bird_by;   // the bird's top row: 40..103, over 128
    unsigned wing;      // 0..3, a phase every 4 steps
    unsigned pipe_off;  // 4 pixels a step, 0..1023
    unsigned logo_x[5]; // the logos' corners: x a multiple of 4, 0..188
    unsigned logo_y[5]; // 0..189
} dft_anim_t;

static inline unsigned dft_tri64(unsigned u)  // 0..63 and back, over 128
{
    return (u & 64u) ? (~u & 63u) : (u & 63u);
}

static inline dft_anim_t dft_anim(uint32_t t)
{
    dft_anim_t a;
    unsigned   t1 = (t * 3u) & 511u;
    unsigned   t2 = (t * 2u) & 255u;
    unsigned   t3 = t & 127u;
    a.ball_cx  = (t1 & 256u) ? (~t1 & 255u) : (t1 & 255u);
    a.ball_cy  = (t2 & 128u) ? (~t2 & 127u) : (t2 & 127u);
    a.bird_by  = 40u + ((t3 & 64u) ? (~t3 & 63u) : (t3 & 63u));
    a.wing     = (t >> 2) & 3u;
    a.pipe_off = (t * 4u) & 1023u;
    for (unsigned i = 0; i < 5; i++) {  // each its own phase, x and y at different speeds
        a.logo_x[i] = (3u * dft_tri64(t + 26u * i)) & ~3u;
        a.logo_y[i] = 3u * dft_tri64(2u * t + 51u * i);
    }
    return a;
}

// Half widths of the discs, row d from the centre: floor(sqrt(R^2 - d^2))
static const uint8_t dft_hw16[17] = {16, 15, 15, 15, 15, 15, 14, 14, 13, 13, 12, 11, 10, 9, 7, 5, 0};

// ---- The scenes ---------------------------------------------------------------------

// Bars, after eduBOS5's hdmi_test_pattern: a white cross at x 0 and y 0, then
// bands of 64 rows: colour bars 32 wide, a grey ramp, a tartan of x and y bits
static inline uint16_t dft_bars(unsigned sx, unsigned sy)
{
    if (sx == 0 || sy == 0) {
        return DFT_WHITE;
    }
    if (!(sy & 64u)) {
        unsigned bar = (sx >> 5) & 7u;
        return (uint16_t)(((bar & 2u) ? 0 : 0xf800u) | ((bar & 4u) ? 0 : 0x07e0u) | ((bar & 1u) ? 0 : 0x001fu));
    }
    if (!(sy & 32u)) {
        return dft_rgb(sx & 255u, sx & 255u, sx & 255u);
    }
    unsigned x5 = (sx >> 5) & 1u, x3 = (sx >> 3) & 1u, x7 = (sx >> 7) & 1u;
    unsigned y5 = (sy >> 5) & 1u, y6 = (sy >> 6) & 1u, y1 = (sy >> 1) & 1u;
    return dft_rgb((y5 << 7) | (x5 << 6) | (y5 << 5) | (x5 << 4) | 4u, (y6 << 7) | (x3 << 6) | (y6 << 5) | (x3 << 4) | 3u,
                   (x7 << 7) | (y1 << 6) | (x7 << 5) | (y1 << 4) | 2u);
}

// Focus chart, in tiles of 128 x 64: vertical lines, horizontal lines, a
// 1-pixel checkerboard, checkers of 1, 2, 4, 8 pixels by the row band
static inline uint16_t dft_focus(unsigned sx, unsigned sy)
{
    unsigned on;
    switch (((sy >> 5) & 2u) | ((sx >> 7) & 1u)) {
    case 0: on = sx & 1u; break;
    case 1: on = sy & 1u; break;
    case 2: on = (sx ^ sy) & 1u; break;
    default: on = ((sx ^ sy) >> ((sy >> 4) & 3u)) & 1u; break;
    }
    return on ? DFT_WHITE : DFT_BLACK;
}

// A ball bouncing in tiles of 256 x 128 (eduBOS5 lab 2), radius 16, on
// the ground from row 120 of a tile
static inline uint16_t dft_ball(const dft_anim_t *a, unsigned sx, unsigned sy)
{
    int dx = (int)((sx - a->ball_cx) & 255u);
    int dy = (int)((sy - a->ball_cy) & 127u);
    dx     = (dx >= 128) ? dx - 256 : dx;
    dy     = (dy >= 64) ? dy - 128 : dy;
    unsigned adx = (unsigned)(dx < 0 ? -dx : dx), ady = (unsigned)(dy < 0 ? -dy : dy);
    if (ady <= 16u && adx <= dft_hw16[ady]) {
        return DFT_YELLOW;
    }
    return ((sy & 127u) >= 120u) ? DFT_GREEN : DFT_SKY_DARK;
}

// A bird in constant flight, no user input (eduBOS5 lab 6): a 16 x 12
// sprite at x 64, 2 bits a pixel (the first in [1:0]), 4 wing phases. It
// bobs, and pipes scroll past, 128 apart, each with a gap of 72
//   body                 wing (rows 1, 4, 7, 4 down)
//   ....YYYYYY......     .WWWWW..
//   ..YYYYYYYYYY....     WWWWWWW.
//   .YYYYYYYYWWYY...     .WWWWW..
//   YYYYYYYYYWWYY...
//   YYYYYYYYYYYYY...     Y yellow, W white, O orange
//   YYYYYYYYYYYYOOOO
//   YYYYYYYYYYYYOOO.
//   YYYYYYYYYYYYOO..
//   .YYYYYYYYYYY....
//   ..YYYYYYYYYY....
//   ....YYYYYY......
static const uint32_t dft_bird_spr[4][12] = {
    {0x00055500u, 0x00555aa8u, 0x01696aaau, 0x01695aa9u, 0x01555555u, 0xff555555u,
     0x3f555555u, 0x0f555555u, 0x00555554u, 0x00555550u, 0x00055500u, 0x00000000u},
    {0x00055500u, 0x00555550u, 0x01695554u, 0x01695555u, 0x01555aa9u, 0xff556aaau,
     0x3f555aa9u, 0x0f555555u, 0x00555554u, 0x00555550u, 0x00055500u, 0x00000000u},
    {0x00055500u, 0x00555550u, 0x01695554u, 0x01695555u, 0x01555555u, 0xff555555u,
     0x3f555555u, 0x0f555aa9u, 0x00556aaau, 0x00555aa8u, 0x00055500u, 0x00000000u},
    {0x00055500u, 0x00555550u, 0x01695554u, 0x01695555u, 0x01555aa9u, 0xff556aaau,
     0x3f555aa9u, 0x0f555555u, 0x00555554u, 0x00555550u, 0x00055500u, 0x00000000u},
};
static const uint16_t dft_bird_pal[4] = {0, DFT_YELLOW, DFT_WHITE, DFT_ORANGE};

static inline uint16_t dft_bird(const dft_anim_t *a, unsigned sx, unsigned sy)
{
    unsigned wx = (sx + a->pipe_off) & 1023u, j = wx >> 7;
    unsigned gt = 24u + 8u * ((j ^ (j >> 1)) & 7u);  // the gap's top row
    unsigned r = sy - a->bird_by, c = sx - 64u;  // in the sprite: below 12, below 16
    if (r < 12u && c < 16u) {
        unsigned v = (dft_bird_spr[a->wing][r] >> (2u * c)) & 3u;
        if (v) {
            return dft_bird_pal[v];
        }
    }
    if ((wx & 127u) < 20u && (sy < gt || sy >= gt + 72u)) {
        return DFT_GREEN;  // pipe
    }
    return DFT_SKY_BLUE;
}

// One pixel of the scene at (sx, sy); the low bit of each colour carries bits
// of x ^ y, so flat areas toggle them too
static inline uint16_t dft_scene_pix(unsigned scene, const dft_anim_t *a, unsigned sx, unsigned sy)
{
    uint16_t p;
    unsigned h = sx ^ sy;
    switch (scene) {
    case DFT_BARS: p = dft_bars(sx, sy); break;
    case DFT_FOCUS: p = dft_focus(sx, sy); break;
    case DFT_BALL: p = dft_ball(a, sx, sy); break;
    case DFT_BIRD: p = dft_bird(a, sx, sy); break;
    default: p = dft_rgb((sx & 255u) >> 2, (sy & 255u) >> 2, 0x80u); break;  // under the logos: a blue gradient
    }
    return (uint16_t)(p ^ (h & 1u) ^ (((h >> 1) & 1u) << 5) ^ (((h >> 2) & 1u) << 11));
}

// ---- The overlay: 32 characters of 8 x 10 pixels at the top left ------------------
// White on black, in frame coordinates: the scene slides under it. A 5 x 7
// glyph per character, ASCII 0x20-0x5F; lower case shows as upper case,
// anything else as a space

#define DFT_OVL_W        (8u * DFT_TEXT_N)
#define DFT_OVL_H        10u

static const uint8_t dft_font[64][7] = {
    {0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00}, {0x04, 0x04, 0x04, 0x04, 0x04, 0x00, 0x04},  //   !
    {0x0a, 0x0a, 0x00, 0x00, 0x00, 0x00, 0x00}, {0x0a, 0x0a, 0x1f, 0x0a, 0x1f, 0x0a, 0x0a},  // " #
    {0x04, 0x0f, 0x14, 0x0e, 0x05, 0x1e, 0x04}, {0x18, 0x19, 0x02, 0x04, 0x08, 0x13, 0x03},  // $ %
    {0x0c, 0x12, 0x14, 0x08, 0x15, 0x12, 0x0d}, {0x04, 0x04, 0x00, 0x00, 0x00, 0x00, 0x00},  // & '
    {0x02, 0x04, 0x08, 0x08, 0x08, 0x04, 0x02}, {0x08, 0x04, 0x02, 0x02, 0x02, 0x04, 0x08},  // ( )
    {0x00, 0x04, 0x15, 0x0e, 0x15, 0x04, 0x00}, {0x00, 0x04, 0x04, 0x1f, 0x04, 0x04, 0x00},  // * +
    {0x00, 0x00, 0x00, 0x00, 0x0c, 0x04, 0x08}, {0x00, 0x00, 0x00, 0x1f, 0x00, 0x00, 0x00},  // , -
    {0x00, 0x00, 0x00, 0x00, 0x00, 0x0c, 0x0c}, {0x00, 0x01, 0x02, 0x04, 0x08, 0x10, 0x00},  // . /
    {0x0e, 0x11, 0x13, 0x15, 0x19, 0x11, 0x0e}, {0x04, 0x0c, 0x04, 0x04, 0x04, 0x04, 0x0e},  // 0 1
    {0x0e, 0x11, 0x01, 0x02, 0x04, 0x08, 0x1f}, {0x1f, 0x02, 0x04, 0x02, 0x01, 0x11, 0x0e},  // 2 3
    {0x02, 0x06, 0x0a, 0x12, 0x1f, 0x02, 0x02}, {0x1f, 0x10, 0x1e, 0x01, 0x01, 0x11, 0x0e},  // 4 5
    {0x06, 0x08, 0x10, 0x1e, 0x11, 0x11, 0x0e}, {0x1f, 0x01, 0x02, 0x04, 0x08, 0x08, 0x08},  // 6 7
    {0x0e, 0x11, 0x11, 0x0e, 0x11, 0x11, 0x0e}, {0x0e, 0x11, 0x11, 0x0f, 0x01, 0x02, 0x0c},  // 8 9
    {0x00, 0x0c, 0x0c, 0x00, 0x0c, 0x0c, 0x00}, {0x00, 0x0c, 0x0c, 0x00, 0x0c, 0x04, 0x08},  // : ;
    {0x02, 0x04, 0x08, 0x10, 0x08, 0x04, 0x02}, {0x00, 0x00, 0x1f, 0x00, 0x1f, 0x00, 0x00},  // < =
    {0x08, 0x04, 0x02, 0x01, 0x02, 0x04, 0x08}, {0x0e, 0x11, 0x01, 0x02, 0x04, 0x00, 0x04},  // > ?
    {0x0e, 0x11, 0x01, 0x0d, 0x15, 0x15, 0x0e}, {0x0e, 0x11, 0x11, 0x11, 0x1f, 0x11, 0x11},  // @ A
    {0x1e, 0x11, 0x11, 0x1e, 0x11, 0x11, 0x1e}, {0x0e, 0x11, 0x10, 0x10, 0x10, 0x11, 0x0e},  // B C
    {0x1c, 0x12, 0x11, 0x11, 0x11, 0x12, 0x1c}, {0x1f, 0x10, 0x10, 0x1e, 0x10, 0x10, 0x1f},  // D E
    {0x1f, 0x10, 0x10, 0x1e, 0x10, 0x10, 0x10}, {0x0e, 0x11, 0x10, 0x17, 0x11, 0x11, 0x0f},  // F G
    {0x11, 0x11, 0x11, 0x1f, 0x11, 0x11, 0x11}, {0x0e, 0x04, 0x04, 0x04, 0x04, 0x04, 0x0e},  // H I
    {0x07, 0x02, 0x02, 0x02, 0x02, 0x12, 0x0c}, {0x11, 0x12, 0x14, 0x18, 0x14, 0x12, 0x11},  // J K
    {0x10, 0x10, 0x10, 0x10, 0x10, 0x10, 0x1f}, {0x11, 0x1b, 0x15, 0x15, 0x11, 0x11, 0x11},  // L M
    {0x11, 0x11, 0x19, 0x15, 0x13, 0x11, 0x11}, {0x0e, 0x11, 0x11, 0x11, 0x11, 0x11, 0x0e},  // N O
    {0x1e, 0x11, 0x11, 0x1e, 0x10, 0x10, 0x10}, {0x0e, 0x11, 0x11, 0x11, 0x15, 0x12, 0x0d},  // P Q
    {0x1e, 0x11, 0x11, 0x1e, 0x14, 0x12, 0x11}, {0x0f, 0x10, 0x10, 0x0e, 0x01, 0x01, 0x1e},  // R S
    {0x1f, 0x04, 0x04, 0x04, 0x04, 0x04, 0x04}, {0x11, 0x11, 0x11, 0x11, 0x11, 0x11, 0x0e},  // T U
    {0x11, 0x11, 0x11, 0x11, 0x11, 0x0a, 0x04}, {0x11, 0x11, 0x11, 0x15, 0x15, 0x15, 0x0a},  // V W
    {0x11, 0x11, 0x0a, 0x04, 0x0a, 0x11, 0x11}, {0x11, 0x11, 0x11, 0x0a, 0x04, 0x04, 0x04},  // X Y
    {0x1f, 0x01, 0x02, 0x04, 0x08, 0x10, 0x1f}, {0x0e, 0x08, 0x08, 0x08, 0x08, 0x08, 0x0e},  // Z [
    {0x00, 0x10, 0x08, 0x04, 0x02, 0x01, 0x00}, {0x0e, 0x02, 0x02, 0x02, 0x02, 0x02, 0x0e},  // \ ]
    {0x04, 0x0a, 0x11, 0x00, 0x00, 0x00, 0x00}, {0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x1f},  // ^ _
};

static inline unsigned dft_glyph(uint8_t ch)
{
    return (ch >= 0x20u && ch < 0x60u) ? ch - 0x20u : (ch >= 0x60u && ch < 0x80u) ? ch - 0x40u : 0u;
}

// The overlay's pixel at (x, y), or -1 outside it
static inline int dft_overlay(const uint8_t *text, unsigned x, unsigned y)
{
    if (x >= DFT_OVL_W || y >= DFT_OVL_H) {
        return -1;
    }
    unsigned col = x & 7u, row = y - 1u;
    if (col >= 5u || y < 1u || y > 7u) {
        return DFT_BLACK;
    }
    return ((dft_font[dft_glyph(text[x >> 3])][row] >> (4u - col)) & 1u) ? DFT_WHITE : DFT_BLACK;
}

// ---- The logos: 128 x 48 each, in frame coordinates, bouncing -------------------
// With DFT_ID_LOGOS only. Each starts at a multiple of 4 pixels, so one ROM
// byte gives a word's 4 pixels. Logo 0 is drawn on top

#include "dma_frame_logos.h"

// The logos' pixel at (x, y), or -1 where none is
static inline int dft_logo(const dft_anim_t *a, unsigned x, unsigned y)
{
    for (unsigned i = 0; i < DFT_LOGO_N; i++) {
        unsigned u = x - a->logo_x[i], v = y - a->logo_y[i];
        if (x >= a->logo_x[i] && u < DFT_LOGO_W && y >= a->logo_y[i] && v < DFT_LOGO_H) {
            unsigned b = dft_logo_rom[i * DFT_LOGO_BYTES + (v * DFT_LOGO_W + u) / 4u];
            return dft_logo_pal[i][(b >> (2u * (u & 3u))) & 3u];
        }
    }
    return -1;
}

// The generator's 16 characters: scene name, '#', the sequence number in hex
static inline void dft_text_gen(unsigned scene, uint32_t seq, uint8_t *t)
{
    memcpy(t, dft_scene_name[scene], 5);
    t[5] = ' ';
    t[6] = '#';
    for (unsigned i = 0; i < 8; i++) {
        unsigned d = (seq >> (28u - 4u * i)) & 15u;
        t[7 + i]   = (uint8_t)(d < 10u ? '0' + d : 'A' + d - 10u);
    }
    t[15] = ' ';
}

// ---- A frame --------------------------------------------------------------------

typedef struct {
    unsigned dx, dy, inv;
} dft_slide_t;

// The slide's steps: H rows down, then W / 4 words across
static inline unsigned dft_kn(const dft_geom_t *g)
{
    return g->h + g->w / 4u;
}

static inline dft_slide_t dft_slide(const dft_geom_t *g, unsigned k)
{
    dft_slide_t s;
    s.inv = (k >= g->h);
    s.dx  = s.inv ? 4u * (k - g->h) : 0;
    s.dy  = s.inv ? 0 : k;
    return s;
}

static inline uint64_t dft_hdr0(uint32_t seq)
{
    return DFT_MAGIC | ((uint64_t)seq << 32);
}

static inline uint64_t dft_hdr1(const dft_geom_t *g, uint32_t seq, unsigned k)
{
    return g->w | ((uint64_t)g->h << 16) | ((uint64_t)k << 32) | ((uint64_t)dft_scene_of(g, seq) << 48) |
           ((uint64_t)(g->overlay & 1u) << 51) | ((uint64_t)(g->pace & 7u) << 52) | ((uint64_t)(g->demo & 31u) << 55) |
           ((uint64_t)(g->logos & 1u) << 60) | ((uint64_t)DFT_VERSION << 61);
}

// What a frame's pixels depend on
typedef struct {
    const dft_geom_t *g;
    unsigned          scene, k;
    dft_anim_t        a;
    dft_slide_t       s;
    uint8_t           text[DFT_TEXT_N];
} dft_pic_t;

static inline void dft_pic(dft_pic_t *p, const dft_geom_t *g, uint32_t seq, unsigned k, const uint8_t *text)
{
    p->g     = g;
    p->scene = dft_scene_of(g, seq);
    p->k     = k;
    p->a     = dft_anim(seq >> g->pace);
    p->s     = dft_slide(g, k);
    memcpy(p->text, text, DFT_TEXT_N);
}

// Row y of a frame, W pixels
static inline void dft_row(const dft_pic_t *p, unsigned y, uint16_t *row)
{
    const dft_geom_t *g   = p->g;
    unsigned          sy  = (y >= p->s.dy) ? y - p->s.dy : y + g->h - p->s.dy;
    unsigned          sx  = p->s.dx ? g->w - p->s.dx : 0;
    uint16_t          inv = p->s.inv ? 0xffffu : 0;
    for (unsigned x = 0; x < g->w; x++) {
        int o = g->overlay ? dft_overlay(p->text, x, y) : -1;
        if (o < 0 && g->logos && p->scene == DFT_LOGOS) {
            o = dft_logo(&p->a, x, y);
        }
        row[x] = (uint16_t)((o >= 0 ? (unsigned)o : dft_scene_pix(p->scene, &p->a, sx, sy)) ^ inv);
        sx     = (sx + 1 == g->w) ? 0 : sx + 1;
    }
}

static inline uint64_t dft_pack(const uint16_t *p)
{
    return p[0] | ((uint64_t)p[1] << 16) | ((uint64_t)p[2] << 32) | ((uint64_t)p[3] << 48);
}

static inline uint64_t dft_pack8(const uint8_t *t)
{
    uint64_t w = 0;
    for (unsigned i = 0; i < 8; i++) {
        w |= (uint64_t)t[i] << (8 * i);
    }
    return w;
}

static inline void dft_sum(uint32_t *s1, uint32_t *s2, uint64_t w)
{
    *s2 += *s1;
    *s1 += (uint32_t)w + (uint32_t)(w >> 32);
}

static inline uint64_t dft_hdr2(uint32_t us)  // the sender's time
{
    return us;
}

static inline uint64_t dft_bufw(uint32_t n)  // word 0 of buffer n
{
    return DFT_BMAGIC | ((uint64_t)n << 32);
}

// A whole frame into out (dft_words() + 1 words), with fault 'f' planted (or
// DFT_F_OFF); us: its time word; host_text: the overlay's characters 16-31.
// Returns its length
static inline unsigned dft_frame(const dft_geom_t *g, uint32_t seq, unsigned k, uint32_t us, const uint8_t *host_text,
                                 unsigned f, uint64_t *out)
{
    dft_pic_t p;
    uint8_t   text[DFT_TEXT_N];
    unsigned  n = 0, cols = g->w / 4u;
    uint32_t  s1 = 0, s2 = 0;
    uint16_t  row[DFT_W_MAX];
    dft_text_gen(dft_scene_of(g, seq), seq, text);
    memcpy(text + 16, host_text, 16);
    dft_pic(&p, g, seq, k, text);
    out[n++] = dft_hdr0(seq) ^ (f == DFT_F_MAGIC);
    out[n++] = dft_hdr1(g, seq, k) ^ ((uint64_t)(f == DFT_F_GEOM) << 32);
    out[n]   = dft_hdr2(us);
    dft_sum(&s1, &s2, out[n++]);
    for (unsigned i = 0; i < 4; i++) {
        out[n] = dft_pack8(text + 8 * i);
        dft_sum(&s1, &s2, out[n++]);
    }
    for (unsigned y = 0; y < g->h; y++) {
        dft_row(&p, y, row);
        for (unsigned c = 0; c < cols; c++) {
            uint64_t w     = dft_pack(&row[4 * c]);
            int      first = (y == 0 && c == 0), last = (y == g->h - 1 && c == cols - 1);
            if (f == DFT_F_DROP && last) {
                continue;
            }
            if (f == DFT_F_PIX && first) {
                w ^= 1ull << ((13u * seq) & 63u);  // a different bit each time, over all 64
            }
            out[n++] = w;
            dft_sum(&s1, &s2, w);
            if (f == DFT_F_DUP && first) {
                out[n++] = w;
                dft_sum(&s1, &s2, w);
            }
        }
    }
    out[n++] = (s1 | ((uint64_t)s2 << 32)) ^ (f == DFT_F_SUM);
    return n;
}

// ---- The generator: frames one after another, faults as the EP plants them -----

typedef struct {
    dft_geom_t g;
    uint32_t   seq, us;  // us: the next frame's time word
    unsigned   k, fault, every, fcnt;
    uint64_t   planted;
    uint8_t    host_text[16];
} dft_gen_t;

static inline void dft_gen_start(dft_gen_t *x, const dft_geom_t *g, unsigned fault, unsigned every)
{
    memset(x, 0, sizeof *x);
    x->g     = *g;
    x->fault = fault;
    x->every = every;
    x->fcnt  = every ? every - 1 : 0;
    memset(x->host_text, ' ', 16);
}

// The next frame into out; returns its length in words
static inline unsigned dft_gen_frame(dft_gen_t *x, uint64_t *out)
{
    int      on = x->fault != DFT_F_OFF && x->every && x->fcnt == 0;
    unsigned f  = on ? x->fault : DFT_F_OFF;
    if (x->every) {
        x->fcnt = on ? x->every - 1 : x->fcnt - 1;
    }
    x->planted += on;
    if (f == DFT_F_SEQ) {
        x->seq++;
    }
    unsigned n = dft_frame(&x->g, x->seq, x->k, x->us, x->host_text, f, out);
    if (dft_steps(&x->g, x->seq)) {
        x->k = (x->k + 1 == dft_kn(&x->g)) ? 0 : x->k + 1;
    }
    x->seq++;
    return n;
}

// ---- The checker: word by word, as the EP's (dma_frame_chk) ------------------------
// With DMA buffers: dft_chk_bstart() as each buffer starts, then, with
// buffer words, dft_chk_buf() for its word 0; dft_chk_word() for the rest

enum { DFT_C_HDR0, DFT_C_HDR1, DFT_C_TIM, DFT_C_TXT, DFT_C_PIX, DFT_C_TRL };

typedef struct {
    dft_geom_t g;
    unsigned   pos, n, k, hunt, resync, first_vld;
    uint32_t   e, seq, s1, s2, first_seq, first_pos;
    uint32_t   us;            // the last time word: the sender's
    uint64_t   frames, sync, seqe, geom, pixe, sum;
    uint32_t   bnum, boff;    // this word's buffer, and its place in it
    uint64_t   bufs, bseqe;   // buffer words checked, wrong
    unsigned   bfirst_vld, bfirst_nomg;
    uint32_t   bfirst_exp, bfirst_rcv;
    unsigned   rec_vld, rec_kind;  // the first-error record, as the EP's
    uint64_t   rec_exp, rec_rcv;
    uint32_t   rec_us, rec_buf, rec_boff;  // rec_us: the frame's time word
    uint8_t    text[DFT_TEXT_N];
    dft_pic_t  p;
    uint16_t   row[DFT_W_MAX];
} dft_chk_t;

static inline void dft_chk_start(dft_chk_t *c, const dft_geom_t *g)
{
    memset(c, 0, sizeof *c);
    c->g = *g;
}

static inline void dft_chk_rec(dft_chk_t *c, unsigned kind, uint64_t exp, uint64_t rcv)
{
    if (!c->rec_vld) {
        c->rec_vld  = 1;
        c->rec_kind = kind;
        c->rec_exp  = exp;
        c->rec_rcv  = rcv;
        c->rec_us   = c->us;
        c->rec_buf  = c->bnum;
        c->rec_boff = c->boff;
    }
}

static inline void dft_chk_bad(dft_chk_t *c, unsigned kind, uint32_t seq, uint32_t pos, uint64_t exp, uint64_t rcv)
{
    if (!c->first_vld) {
        c->first_vld = 1;
        c->first_seq = seq;
        c->first_pos = pos;
    }
    dft_chk_rec(c, kind, exp, rcv);
}

// Buffer n starts: the next word is its word 0
static inline void dft_chk_bstart(dft_chk_t *c, uint32_t n)
{
    c->bnum = n;
    c->boff = 0;
}

// Word 0 of the buffer, a buffer word (DFT_CTRL_BUFW)
static inline void dft_chk_buf(dft_chk_t *c, uint64_t w)
{
    c->bufs++;
    if (w != dft_bufw(c->bnum)) {
        c->bseqe++;
        if (!c->bfirst_vld) {
            c->bfirst_vld  = 1;
            c->bfirst_nomg = (uint32_t)w != DFT_BMAGIC;
            c->bfirst_exp  = c->bnum;
            c->bfirst_rcv  = (uint32_t)(w >> 32);
        }
        dft_chk_rec(c, DFT_E_BSEQ, dft_bufw(c->bnum), w);
    }
    c->boff++;
}

static inline void dft_chk_frame_word(dft_chk_t *c, uint64_t w)
{
    unsigned cols = c->g.w / 4u;
    switch (c->pos) {
    case DFT_C_HDR0:
        if ((uint32_t)w != DFT_MAGIC) {
            if (!c->hunt) {  // lost: hunt for the next magic
                c->hunt = 1;
                c->sync++;
                dft_chk_bad(c, DFT_E_SYNC, c->e, 0, dft_hdr0(c->e), w);
            }
            return;
        }
        c->seq = (uint32_t)(w >> 32);
        if (c->hunt) {  // found: take its k from word 1
            c->hunt   = 0;
            c->resync = 1;
        }
        else if (c->seq != c->e) {
            c->seqe++;
            dft_chk_bad(c, DFT_E_SEQ, c->seq, 0, dft_hdr0(c->e), w);
        }
        c->e  = c->seq;
        c->s1 = c->s2 = 0;
        c->pos        = DFT_C_HDR1;
        return;
    case DFT_C_HDR1:
        if (c->resync) {
            unsigned k = (unsigned)(w >> 32) & 0xffffu;
            c->resync  = 0;
            if ((w & ~(0xffffull << 32)) != dft_hdr1(&c->g, c->seq, 0) || k >= dft_kn(&c->g)) {
                c->hunt = 1;  // not a header after all
                c->pos  = DFT_C_HDR0;
                return;
            }
            c->k = k;
        }
        else if (w != dft_hdr1(&c->g, c->seq, c->k)) {
            c->geom++;
            dft_chk_bad(c, DFT_E_GEOM, c->seq, 1, dft_hdr1(&c->g, c->seq, c->k), w);
        }
        c->pos = DFT_C_TIM;
        return;
    case DFT_C_TIM:  // the sender's: in the sums, not checked
        c->us = (uint32_t)w;
        dft_sum(&c->s1, &c->s2, w);
        c->n   = 0;
        c->pos = DFT_C_TXT;
        return;
    case DFT_C_TXT:  // the text, as it came: the trailer guards it
        for (unsigned i = 0; i < 8; i++) {
            c->text[8 * c->n + i] = (uint8_t)(w >> (8 * i));
        }
        dft_sum(&c->s1, &c->s2, w);
        if (++c->n == 4) {
            dft_pic(&c->p, &c->g, c->seq, c->k, c->text);
            c->n   = 0;
            c->pos = DFT_C_PIX;
        }
        return;
    case DFT_C_PIX: {
        if (c->n % cols == 0) {
            dft_row(&c->p, c->n / cols, c->row);
        }
        uint64_t e = dft_pack(&c->row[4 * (c->n % cols)]);
        if (w != e) {
            c->pixe++;
            dft_chk_bad(c, DFT_E_PIX, c->seq, DFT_HDR_WORDS + c->n, e, w);
        }
        dft_sum(&c->s1, &c->s2, w);
        if (++c->n == cols * c->g.h) {
            c->pos = DFT_C_TRL;
        }
        return;
    }
    default: {
        uint64_t s = c->s1 | ((uint64_t)c->s2 << 32);
        if (w != s) {
            c->sum++;
            dft_chk_bad(c, DFT_E_SUM, c->seq, DFT_HDR_WORDS + c->n, s, w);
        }
        c->frames++;
        c->e = c->seq + 1;
        if (dft_steps(&c->g, c->seq)) {
            c->k = (c->k + 1 == dft_kn(&c->g)) ? 0 : c->k + 1;
        }
        c->pos = DFT_C_HDR0;
        return;
    }
    }
}

static inline void dft_chk_word(dft_chk_t *c, uint64_t w)
{
    dft_chk_frame_word(c, w);
    c->boff++;
}

static inline uint64_t dft_chk_errors(const dft_chk_t *c)
{
    return c->sync + c->seqe + c->geom + c->pixe + c->sum + c->bseqe;
}

// The counter a planted fault must make grow in the checker that gets it. A
// dropped word costs the next frame too (sync); a doubled one shifts the
// rest of its frame (sum)
static inline uint64_t dft_chk_count(const dft_chk_t *c, unsigned fault)
{
    switch (fault) {
    case DFT_F_PIX: return c->pixe;
    case DFT_F_MAGIC: return c->sync;
    case DFT_F_SEQ: return c->seqe;
    case DFT_F_GEOM: return c->geom;
    case DFT_F_SUM: return c->sum;
    case DFT_F_DROP: return c->sync;
    case DFT_F_DUP: return c->sum;
    default: return dft_chk_errors(c);
    }
}

#endif

// -----------------------------------------------------------------------------
// Project:     openCologne-PCIE
// Description: NLnet-sponsored open-source implementation
// Version:     1.0
// Date:        Dec 17, 2026
// -----------------------------------------------------------------------------
