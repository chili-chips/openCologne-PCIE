#!/usr/bin/env python3
# SPDX-FileCopyrightText: 2026 Chili.CHIPS
#
# SPDX-License-Identifier: BSD-3-Clause

# ==========================================================================
# openCologne-PCIE * NLnet-sponsored open-source implementation
# --------------------------------------------------------------------------
# Description:
#   Demo, game and drawing page: the sender, on the RC side
# ==========================================================================

import argparse
import importlib.machinery
import importlib.util
import math
import os
import random
import struct
import sys
import threading
import time

from PIL import Image, ImageDraw

import live
import rc_loop
from rc_loop import BAD, DIM, GOOD, SetupError, rd, wr

_loader = importlib.machinery.SourceFileLoader("rc_send", os.path.join(rc_loop.HERE, "rc-send.py"))
rc_send = importlib.util.module_from_spec(importlib.util.spec_from_loader("rc_send", _loader))
_loader.exec_module(rc_send)

GO = 0xF2000000  # live mode: draw the scene and send it; [12:8] KB to sum, [7:0] a number
REPORT = rc_loop.REPORT + 4 * rc_loop.REP_PIC


# Scenes into the RC's memory, only the halfwords that changed
class Live:
    def __init__(self, rc):
        self.rc = rc
        self.there = None  # the scene the RC holds, as halfwords; None: not known
        self.wait = 40  # status reads in the scan, for the RC to draw and send
        self.words = self.sent = 0
        self.dma = 0.0
        self.link = []

    # Sends a scene; the RC sums its first 'kb' KB, all of it when more changed.
    # Errors: 1 stalled, 2 no loopback, 0x20 too large. Returns True while the tap is on
    def send(self, scene, kb):
        rc, scene = self.rc, bytes(scene)
        for _ in range(3):
            if not self.there or self.there[512 * kb:] != struct.unpack("<%dH" % (len(scene) // 2), scene)[512 * kb:]:
                kb = len(scene) // 1024
            r = self._go(scene, kb)
            if (r[3], r[4]) == live.sums(scene[:1024 * kb]):
                break
            self.there = None
            rc.retries += 1
        else:
            raise SetupError("JTAG does not get the scene into the RC")
        if r[1]:
            raise SetupError({1: "the picture did not get through the endpoint in time",
                              2: "no DMA in the endpoint (PLUS_DMA)",
                              0x20: "the picture is too large"}.get(r[1], "error %x" % r[1]))
        if r[6] != r[7] or r[8] or r[9]:
            raise SetupError("%d words read, %d written, %x stray requests, %d bus errors" % (r[6], r[7], r[8], r[9]))
        if r[13] >> 16 != rc_loop.TAP_ID:
            raise SetupError("the GateMate's bitstream has no way out to the other PC: build-ep.sh with SPI=1")
        self.sent += 1
        self.dma = r[5] / rc.khz / 1e3
        now = rc_loop.interop.Report._counters(r[10:13])
        self.link = [(e - s) & 0xFFFF for e, s in zip(now, rc.cnt0)]
        return bool(r[13] & rc_loop.TAP_ON)

    # One scan: the changed halfwords, the command, some status reads, then the report.
    # The reads adapt, 4 to 200, so the report is mostly ready when it is read
    def _go(self, scene, kb):
        rc, n = self.rc, len(scene) // 2
        new = struct.unpack("<%dH" % n, scene)
        old = self.there if self.there and len(self.there) == n else (None,) * n
        out = [wr(rc_loop.EIO_ARG, i << 16 | v) for i, v in enumerate(new) if v != old[i]]
        self.words, self.there = len(out), new
        rc.seq = rc.seq % 255 + 1
        out += [wr(rc_loop.EIO_ARG, new[0]), wr(rc_loop.EIO_ARG, GO | kb << 8 | rc.seq)]
        out += [rd(rc_loop.EIO_STATUS)] * self.wait
        at = len(out)
        got = rc.jtag.scan(b"".join(out) + rc_loop.rd_memory(REPORT, rc_loop.PIC_WORDS), 1)
        r = struct.unpack("<%dI" % rc_loop.PIC_WORDS, rc_loop.memory_of(got, at, rc_loop.PIC_WORDS))
        t0 = time.time()
        if r[0] == rc.seq:
            self.wait = max(4, self.wait - 1)
        else:
            self.wait = min(200, self.wait + 8)
        while r[0] != rc.seq:
            if time.time() - t0 > 6:
                raise SetupError("the RC does not answer: is it the build for the live demo (LIVE=1)?")
            r = rc.words(REPORT, rc_loop.PIC_WORDS)
        return r


# The bird, 52x44, as rows of colours 0 to 6 (0 clear). Drawn 8 times larger,
# then each pixel takes the colour that covers most of it
def bird(wing, tilt, left=False):
    dark, yellow, cream, orange, white, red = range(1, 7)
    w, h, n = 52, 44, 8
    big = Image.new("L", (w * n, h * n))
    d = ImageDraw.Draw(big)

    def at(*p):
        return [(v + (h if i % 2 else w) / 2) * n for i, v in enumerate(p)]

    for color, tail, crest in (
            (dark, (-12, -4, -24, -9, -21, -3, -25, 1, -20, 4, -10, 5), (-3, -10, -7, -18, 0, -15.5, 1, -19, 7, -10)),
            (red, (-12, -2, -21, -6, -18, -2, -21, 1, -17, 2, -10, 3), (-1, -10, -4, -15.5, 1, -13, 2, -16, 5, -10))):
        d.polygon(at(*tail), color)
        d.polygon(at(*crest), color)
    d.ellipse(at(-17, -13, 17, 14), dark)
    d.ellipse(at(-15.2, -11.2, 15.2, 12.2), yellow)
    d.ellipse(at(-8, 1, 13, 12.2), cream)
    d.polygon(at(12, -4, 25, 2.2, 13, 9), dark)
    d.polygon(at(13.5, -1.6, 22, 2.2, 14.5, 2.2), orange)
    d.polygon(at(14.5, 3.4, 20.5, 3.4, 14, 6.6), red)
    d.ellipse(at(3, -10.5, 14, 0.5), dark)
    d.ellipse(at(4.4, -9.1, 12.6, -0.9), white)
    d.ellipse(at(8.6, -7.2, 12.4, -2.6), dark)
    if wing == 1:
        d.ellipse(at(-20, -4, 2, 7), dark)
        d.ellipse(at(-18.2, -2.2, 0.2, 5.2), orange)
    else:
        for color, p in ((dark, ((-14, -1, -19, -15, -10, -13, 0, -4, 2, 4, -8, 6),
                                 (-13, -2, 2, -2, 1, 6, -8, 16, -16, 17, -16, 6))),
                         (orange, ((-12, -1, -16, -12.5, -10.5, -11, -2, -3, 0, 2.6, -8, 4),
                                   (-11.5, -0.2, 0, -0.2, -1, 5, -9, 14, -14, 15, -14, 6)))):
            d.polygon(at(*p[wing // 2]), color)
    big = big.rotate(tilt)
    if left:
        big = big.transpose(Image.FLIP_LEFT_RIGHT)
    much = [big.point([255 * (v == c) for v in range(256)]).resize((w, h), Image.BOX).tobytes() for c in range(7)]
    best = [max(range(7), key=lambda c: much[c][i]) for i in range(w * h)]
    return [best[w * y:w * y + w] for y in range(h)]


# The game: a bird through pipes. Idle, it flies about by itself
class Game:
    kb = live.Shapes.KB
    # 16 colours: 1 to 6 the bird's, then the pipes' and the game-over background
    COLORS = [(46, 62, 142), (40, 26, 30), (250, 196, 50), (255, 238, 170), (244, 120, 40), (255, 255, 255),
              (226, 70, 50), (0, 200, 0), (150, 250, 150), (0, 110, 0), (0, 230, 0)] + [(0, 0, 0)] * 5
    BLUE, WHITE, GREEN, LIGHT, DARK, OVER = 0, 5, 7, 8, 9, 10
    R, X = 16, 160  # the bird's radius; its x while playing
    TILTS = (18, 0, -25, -55)  # degrees, from rising to falling fast
    WIDE, GAP, APART = 54, 140, 240  # pipe width, the hole, pipe to pipe
    PULL, FLAP = 1100.0, -350.0  # gravity, pixels/s^2; a jump's speed, pixels/s
    DIGITS = (0x77, 0x24, 0x5D, 0x6D, 0x2E, 0x6B, 0x7B, 0x25, 0x7F, 0x6F)  # seven segments, 0 to 9

    # 15 bird figures: 4 tilts x 3 wings facing right, 3 wings facing left
    def __init__(self, seed=None):
        self.random = random.Random(seed)
        figures, self.first = {}, {}
        for left, tilts in ((False, self.TILTS), (True, (0,))):
            for tilt in tilts:
                for wing in range(3):
                    rows = [[c or None for c in row] for row in bird(wing, tilt, left)]
                    used = [y for y, row in enumerate(rows) if any(row)]
                    name = left, tilt, wing
                    self.first[name] = used[0] - len(rows) // 2
                    figures[name] = rows[used[0]:used[-1] + 1]
        self.shapes = live.Shapes(self.COLORS, figures)
        self.score = self.best = 0
        self.mode, self.until = "idle", 0.0
        self.x, self.y, self.vx, self.vy = 100.0, 80.0, 150.0, 0.0
        self.beat = 0.0
        self.pipes = []
        self.now = None

    def key(self, char, name):
        if name not in ("space", "Up", "Return", "click"):
            return
        if self.mode == "idle":
            self.mode, self.score = "play", 0
            self.pipes = [[live.W + 60 + i * self.APART, self.hole(), False] for i in range(3)]
        if self.mode == "play":
            self.vy = self.FLAP

    def hole(self):
        return self.random.randrange(36, live.H - self.GAP - 36)

    # Moves the game on to time 'now', 50 ms a step at most
    def step(self, now):
        dt = 0.0 if self.now is None else min(0.05, now - self.now)
        self.now = now
        if self.mode == "over":
            if now >= self.until:
                self.mode, self.pipes = "idle", []
                self.x, self.y, self.vx, self.vy = float(self.X), 80.0, 150.0, 0.0
            return
        r = self.R
        self.beat += dt * (12 if self.vy < 100 else 5)
        self.vy += self.PULL * dt
        self.y += self.vy * dt
        if self.y > live.H - r:
            self.y = 2 * (live.H - r) - self.y
            self.vy = -(2 * self.PULL * (live.H - r - 80)) ** 0.5 if self.mode == "idle" else -0.7 * abs(self.vy)
        if self.y < r:
            self.y, self.vy = float(r), abs(self.vy) * 0.5
        if self.mode == "idle":
            self.x += self.vx * dt
            if not 26 <= self.x <= live.W - 26:
                self.x, self.vx = min(live.W - 26, max(26, self.x)), -self.vx
            return
        self.x += (self.X - self.x) * min(1, 5 * dt)
        speed = min(260, 150 + 4 * self.score)
        for p in self.pipes:
            p[0] -= speed * dt
            if not p[2] and p[0] + self.WIDE < self.x - r:
                p[2] = True
                self.score += 1
            if self.hits(p):
                self.mode, self.until = "over", now + 1.6
                self.best = max(self.best, self.score)
        if self.pipes[0][0] < -self.WIDE:
            self.pipes = self.pipes[1:] + [[self.pipes[-1][0] + self.APART, self.hole(), False]]

    # True when the bird's circle, 3 pixels in, touches pipe p
    def hits(self, p):
        for y0, y1 in ((-1000, p[1]), (p[1] + self.GAP, live.H + 1000)):
            dx = self.x - min(max(self.x, p[0]), p[0] + self.WIDE)
            dy = self.y - min(max(self.y, y0), y1)
            if dx * dx + dy * dy < (self.R - 3) ** 2:
                return True
        return False

    # The number n as rectangles, centred, at row y
    def digits(self, n, y, size, color):
        w, t = 5 * size, size
        out, x = [], live.W // 2 - (len(str(n)) * (w + 2 * t) - 2 * t) // 2
        for d in str(n):
            bars = ((0, 0, w, t), (0, 0, t, w), (w - t, 0, w, w), (0, w - t, w, w), (0, w - t, t, 2 * w - t),
                    (w - t, w - t, w, 2 * w - t), (0, 2 * w - 2 * t, w, 2 * w - t))
            out += [(color, x + a, y + b, x + c, y + e) for i, (a, b, c, e) in enumerate(bars)
                    if self.DIGITS[int(d)] >> i & 1]
            x += w + 2 * t
        return out

    # The scene now: pipes and the score as rectangles, the bird as its figure
    def scene(self):
        if self.mode == "over":
            return self.shapes.make(self.OVER, self.digits(self.score, 110, 16, self.WHITE))
        rects = []
        for x, hole, _ in self.pipes:
            x = round(x)
            for y0, y1, lip in ((0, hole, hole - 14), (hole + self.GAP, live.H, hole + self.GAP)):
                rects += [(self.DARK, x, y0, x + self.WIDE, y1), (self.GREEN, x + 2, y0, x + self.WIDE - 2, y1),
                          (self.LIGHT, x + 8, y0, x + 16, y1), (self.DARK, x - 4, lip, x + self.WIDE + 4, lip + 14),
                          (self.GREEN, x - 2, lip + 2, x + self.WIDE + 2, lip + 12)]
        if self.mode == "play":
            rects += self.digits(self.score, 16, 6, self.WHITE)
        left = self.mode == "idle" and self.vx < 0
        tilt = 0 if self.mode == "idle" else self.TILTS[(self.vy > -120) + (self.vy > 220) + (self.vy > 420)]
        name = left, tilt, (0, 1, 2, 1)[int(self.beat) % 4]
        top = min(live.H - self.shapes.rows[name], max(0, round(self.y) + self.first[name]))
        return self.shapes.make(self.BLUE, rects, name, min(live.W - 52, max(0, round(self.x) - 26)), top)

    # Our window's picture: the RC's, made the same way here
    def picture(self, size):
        return live.picture(live.encode(self.scene())[live.HEAD.size:])

    def all(self):
        pass


# The drawing page. The pen marks cells dirty; a scene carries up to 32 pieces
class Drawing:
    kb = live.Pieces.KB
    SIZES = (3, 6, 12, 24)  # pen widths in pixels; the eraser's are 3 times

    def __init__(self):
        self.page, self.made = live.Page(), live.Pieces()
        self.lock = threading.Lock()
        self.color, self.size = 1, 1
        self.last = None
        self.dirty = {}
        self.used, self.again = [], 0
        self.now = self.due = 0.0
        self.changed = None

    def width(self):
        return self.SIZES[self.size] * (1 if self.color else 3)

    # A line from the last point to x, y, drawn 4 times larger for smooth edges;
    # each cell whose ink changed is marked
    def pen(self, x, y, down=False):
        with self.lock:
            a = (x, y) if down or self.last is None else self.last
            self.last = x, y
            w = self.width()
            box = live.join((*a, *a), (x, y, x, y))
            box = (box[0] - w, box[1] - w, box[2] + w + 1, box[3] + w + 1)
            c0, r0 = max(0, int(box[0]) // live.CW), max(0, int(box[1]) // live.CH)
            c1, r1 = min(live.COLS - 1, int(box[2]) // live.CW), min(live.ROWS - 1, int(box[3]) // live.CH)
            if c0 > c1 or r0 > r1:
                return
            x0, y0 = c0 * live.CW, r0 * live.CH
            size = (c1 + 1) * live.CW - x0, (r1 + 1) * live.CH - y0
            mask = Image.new("L", (4 * size[0], 4 * size[1]))
            d = ImageDraw.Draw(mask)
            (u0, v0), (u1, v1) = ((4 * (u - x0), 4 * (v - y0)) for u, v in (a, (x, y)))
            if a != self.last:
                d.line((u0, v0, u1, v1), fill=255, width=4 * w)
            for u, v in ((u0, v0), (u1, v1)):
                d.ellipse((u - 2 * w, v - 2 * w, u + 2 * w, v + 2 * w), fill=255)
            mask = mask.resize(size, Image.BOX).point([255 * (v > 127) for v in range(256)], "1")
            ink = self.page.ink
            was = ink.copy()
            ink.paste(self.color, (x0, y0), mask)
            for i in (live.COLS * row + col for row in range(r0, r1 + 1) for col in range(c0, c1 + 1)):
                at = live.Page.cell(i)
                if ink.crop(at).tobytes() != was.crop(at).tobytes():
                    self._touch(i)

    def up(self):
        self.last = None

    def _touch(self, i):
        self.dirty[i] = True
        if i not in self.used:
            self.used.append(i)
        at = live.Page.cell(i)
        self.changed = live.join(self.changed, at) if self.changed else at

    def clear(self):
        with self.lock:
            self.page.ink.paste(0, (0, 0) + self.page.ink.size)
            for i in list(self.used):
                self._touch(i)

    def step(self, now):
        self.now = now

    # The next scene, or None. With nothing new, every 0.25 s up to 16 used
    # cells go again, in turn, so a lost scene heals
    def scene(self):
        with self.lock:
            if not self.dirty:
                if self.now < self.due or not self.used:
                    return None
                self.due = self.now + 0.25
                for _ in range(min(16, len(self.used))):
                    self.again = (self.again + 1) % len(self.used)
                    self.dirty[self.used[self.again]] = True
            pieces = []
            for i in list(self.dirty):
                more = self.page.pieces(i)
                if len(pieces) + len(more) > live.FEW:
                    break
                pieces += more
                del self.dirty[i]
            return self.made.make(pieces)[:1024 * self.kb]

    # Every cell again: the other PC has a new background, or just started reading
    def all(self):
        with self.lock:
            self.dirty = dict.fromkeys(self.used + list(range(live.COLS * live.ROWS)), True)


# The default background: a sunset, a vertical blend
def night(size=(1280, 720)):
    stops = [(0, (18, 20, 58)), (0.45, (92, 44, 108)), (0.75, (222, 96, 84)), (1, (250, 176, 92))]
    line = Image.new("RGB", (1, 256))
    for y in range(256):
        t = y / 255
        (a, ca), (b, cb) = next((p, q) for p, q in zip(stops, stops[1:]) if t <= q[0])
        line.putpixel((0, y), tuple(round(u + (v - u) * (t - a) / (b - a)) for u, v in zip(ca, cb)))
    return line.resize(size, Image.BICUBIC)


# The window: the game with its keys, or the page with pens, sizes and the eraser.
# It draws every 10 ms; the boards run in loop()'s thread
class LiveWindow(rc_loop.Window):
    hops = rc_send.HOPS
    full = True

    def __init__(self, connect, app, background=None):
        self.app, self.behind, self.old = app, background, None
        self.closing = False
        super().__init__(connect, (live.W, live.H), "Root Complex", "")
        if isinstance(app, Game):
            self.root.bind("<Key>", lambda e: app.key(e.char, e.keysym))
            self.root.bind("<Button-1>", lambda e: app.key("", "click"))
        else:
            app.page.behind(self.behind)
            self.tools.lift()
            self.tip = self.shown = None
            c = self.left
            c.configure(cursor="none")
            c.bind("<Button-1>", lambda e: self.pen(e, True))
            c.bind("<B1-Motion>", self.pen)
            c.bind("<Motion>", self.hover)
            c.bind("<ButtonRelease-1>", lambda e: app.up())
            c.bind("<Leave>", lambda e: setattr(self, "tip", None))
            self.root.bind("<MouseWheel>", lambda e: self.thick(app.size + (1 if e.delta > 0 else -1)))
        self.tick()

    def buttons(self, frame):
        tk, k = self.tk, self.k
        if isinstance(self.app, Game):
            tk.Label(frame, text="Click or Space: play, and jump", bg=rc_loop.BG, fg=DIM,
                     font=self.font(20)).pack(pady=8)
            return
        self.button(frame, "Background", self.choose)
        self.button(frame, "Clear", self.app.clear)
        self.tools = tools = tk.Frame(self.root, bg=rc_loop.BG)
        tools.place(relx=0, rely=1, x=round(20 * k), y=-round(20 * k), anchor="sw")
        n = round(52 * k)
        self.colors, self.sizes = [], []
        for i in list(range(1, len(live.PENS))) + [0]:
            c = tk.Canvas(tools, width=n, height=n, bg=rc_loop.PANEL, highlightthickness=3, cursor="hand2")
            if i:
                c.create_oval(n * 0.2, n * 0.2, n * 0.85, n * 0.85, fill="#%02x%02x%02x" % live.PENS[i], outline=DIM)
            else:
                c.create_text(n * 0.54, n * 0.52, text="Erase", fill=rc_loop.INK, font=self.font(17, True))
            c.bind("<Button-1>", lambda e, i=i: self.paint(i))
            c.grid(row=0, column=len(self.colors), padx=round(4 * k), pady=round(4 * k))
            self.colors.append((i, c))
        for i, w in enumerate(self.app.SIZES):
            c = tk.Canvas(tools, width=n, height=n, bg=rc_loop.PANEL, highlightthickness=3, cursor="hand2")
            r = max(2, w * n / 60)
            c.create_oval(n / 2 + 3 - r, n / 2 + 3 - r, n / 2 + 3 + r, n / 2 + 3 + r, fill=rc_loop.INK, width=0)
            c.bind("<Button-1>", lambda e, i=i: self.thick(i))
            c.grid(row=1, column=i, padx=round(4 * k), pady=round(4 * k))
            self.sizes.append((i, c))
        self.paint(self.app.color)

    def paint(self, color):
        self.app.color = color
        for now, those in ((color, self.colors), (self.app.size, self.sizes)):
            for i, c in those:
                c.configure(highlightbackground=rc_loop.ACCENT if i == now else rc_loop.LINE)

    def thick(self, size):
        self.app.size = min(len(self.app.SIZES) - 1, max(0, size))
        self.paint(self.app.color)

    def page_size(self):
        s = min(self.view[0] / live.W, self.view[1] / live.H)
        return round(live.W * s), round(live.H * s)

    def hover(self, e):
        (w, h), (vw, vh) = self.page_size(), self.view
        self.tip = (e.x - 1 - (vw - w) // 2) * live.W / w, (e.y - 1 - (vh - h) // 2) * live.H / h
        return self.tip

    def pen(self, e, down=False):
        self.app.pen(*self.hover(e), down)

    def enable(self, on):
        pass

    def tick(self):
        self.app.step(time.time())
        if isinstance(self.app, Game):
            key = bytes(self.app.scene())
            if key != self.old:
                self.old = key
                self.draw_now(self.left, self.app.picture(self.view))
        else:
            self.draw_page()
        self.root.after(10, self.tick)

    # The page's changed boxes, and the pen's tip drawn over it for this frame only
    def draw_page(self):
        app, page, size = self.app, self.app.page, self.page_size()
        with app.lock:
            new = page.img is None or page.img.size != size
            box, app.changed = app.changed, None
            boxes = [page.draw(size, box)] if new or box else []
        tip = None
        if self.tip:
            s = size[0] / live.W
            x, y, r = self.tip[0] * s, self.tip[1] * s, max(2, app.width() * s / 2)
            tip = int(x - r) - 3, int(y - r) - 3, int(x + r) + 4, int(y + r) + 4
        if not boxes and (tip, app.color) == self.shown and not self.left.stale:
            return
        if self.shown and self.shown[0]:
            boxes.append(self.shown[0])
        self.shown = tip, app.color
        img = page.img
        if tip:
            boxes.append(tip)
            under = img.crop(tip)
            d = ImageDraw.Draw(img)
            at = x - r, y - r, x + r, y + r
            d.ellipse(at, fill=live.PENS[app.color], outline=(0, 0, 0))
            d.ellipse((at[0] - 1, at[1] - 1, at[2] + 1, at[3] + 1), outline=(255, 255, 255))
        self.draw_boxes(self.left, img, boxes)
        if tip:
            img.paste(under, tip[:2])

    def choose(self):
        from tkinter import filedialog
        name = filedialog.askopenfilename(
            title="Background", filetypes=[("Pictures", "*.png *.jpg *.jpeg *.bmp *.gif *.webp"), ("All", "*.*")])
        self.root.focus_force()
        if not name:
            return
        try:
            self.behind = background(name)
        except (OSError, ValueError) as e:
            self.say("Cannot read that picture: %s" % e, BAD)
            return
        self.app.page.behind(self.behind)

    def _connected(self, rc):
        self.rc = rc
        self.run(self.loop)

    def loop(self):
        def tell(on, what):
            self.ui(self.say, what, GOOD if on else DIM)
            self.ui(self.show_path, range(len(self.hops)) if on else (0, 1, 2, 3, 4), GOOD if on else rc_loop.ACCENT)
        run(self.rc, self.app, lambda: self.behind, tell, lambda: self.closing)

    def quit(self):
        self.closing = True
        time.sleep(0.1)
        super().quit()


# A background picture, 960x540
def background(name):
    from PIL import ImageOps
    img = ImageOps.exif_transpose(Image.open(name)).convert("RGB")
    return live.cover(img, (960, 540))


# The loop, until stop(): a scene when it changed, or every 0.5 s.
# Once the other PC reads, the background goes as a JPEG, then the whole page
def run(rc, app, behind, tell, stop):
    out, pictures = Live(rc), rc_send.Sender(rc)
    reads, back, last, said, sent = False, None, None, 0.0, []
    while not stop():
        if reads and behind() is not back:
            back = behind()
            data = rc_send.jpeg(back, 85)
            tell(True, "Sending the background")
            pictures.send(data, sent=lambda n: tell(True, "Sending the background: %d %%" % (100 * n // len(data))))
            out.there = None
            app.all()
        scene = app.scene()
        now = time.time()
        if scene is None or scene == last and now - sent[-1] < 0.5:
            time.sleep(0.004)
        else:
            on = out.send(scene, app.kb)
            last = scene
            sent = [t for t in sent if now - t < 1] + [now]
            if on and not reads:
                back = None
                app.all()
            reads = on
            if not on:
                tell(False, rc_loop.NOBODY[0].upper() + rc_loop.NOBODY[1:])
                time.sleep(0.3)
                continue
        if now - said > 0.5 and reads:
            said = now
            tell(True, "%s%d changes over JTAG, the picture %s by DMA over PCIe  |  %s" % (
                "%d pictures a second  |  " % len(sent) if isinstance(app, Game) else "",
                out.words, rc_send.ms(out.dma), rc_loop.link_text(out.link)))
    return out


def main():
    ap = argparse.ArgumentParser(description="A game, or a page to draw on, that the other PC shows too, over PCIe.")
    ap.add_argument("what", choices=("game", "draw"))
    ap.add_argument("--background", help="draw: the picture behind the drawing")
    ap.add_argument("--seconds", type=float, help="no window: play by itself, or draw, this long, and print the rate")
    rc_loop.add_options(ap)
    args = ap.parse_args()
    if args.background and not os.path.isfile(args.background):
        raise SetupError("no such file: " + args.background)
    app = Game() if args.what == "game" else Drawing()
    back = None if args.what == "game" else background(args.background) if args.background else night((960, 540))
    with rc_loop.Boards(args) as boards:
        if not args.seconds:
            LiveWindow(boards.connect, app, back).root.mainloop()
            return 0
        rc = boards.connect()
        print("PCIe link up, " + rc.link)
        end = time.time() + args.seconds

        # --seconds: the game plays idle; the pen draws a figure, its colour changing each second
        def stop():
            now = time.time()
            app.step(now)
            if isinstance(app, Drawing):
                app.color = 1 + int(now) % (len(live.PENS) - 1)
                app.pen(live.W * (0.5 + 0.45 * math.sin(2.1 * now)), live.H * (0.5 + 0.45 * math.sin(3.4 * now)))
            return now > end

        out = run(rc, app, lambda: back, lambda on, what: print(what), stop)
        print("%d pictures in %.0f s, %d sent again" % (out.sent, args.seconds, rc.retries))
        return 1 if any(out.link) else 0


if __name__ == "__main__":
    sys.stdout.reconfigure(line_buffering=True)
    try:
        sys.exit(main())
    except SetupError as e:
        print("rc-live: %s" % e, file=sys.stderr)
        sys.exit(2)
    except KeyboardInterrupt:
        sys.exit(2)

# -----------------------------------------------------------------------------
# Project:     openCologne-PCIE
# Description: NLnet-sponsored open-source implementation
# Version:     1.0
# Date:        Dec 26, 2026
# -----------------------------------------------------------------------------
