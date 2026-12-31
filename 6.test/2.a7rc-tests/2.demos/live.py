# SPDX-FileCopyrightText: 2026 Chili.CHIPS
#
# SPDX-License-Identifier: BSD-3-Clause

# ==========================================================================
# openCologne-PCIE * NLnet-sponsored open-source implementation
# --------------------------------------------------------------------------
# Description:
#   Demo, game and drawing page: scenes and pictures
# ==========================================================================

import struct
from itertools import accumulate

from PIL import Image, ImageChops, ImageDraw, ImageFilter

# The scene goes into the RC's memory; its CPU makes the picture from it, and
# our DMA fetches that. Layouts: openPCIE 3.sw/README.md, "Layouts of the
# interoperability test". Offsets here are in halfwords
W, H = 640, 360
MAGIC = b"oCP-live"
HEAD = struct.Struct("<8sIIIIII")  # "oCP-live", number, bytes, size, kind, two sums
SHAPES, PIECES = 1, 2  # the scene's kind, in halfword 0
SCENE = 8192  # bytes of a scene, at most
MOST = 8192  # bytes of a picture, at most
RUNS = 48  # runs in one row, at most
COLORS, RECTS, FIGURES = 16, 24, 512  # shapes: 16 colours; rectangles from 24; figure rows from 512
CELLS, FONT = 256, 512  # pieces: the cell map from 256; the pieces' pixels from 512
COLS, ROWS, CW, CH = 40, 12, 16, 32  # the page in cells of 16x32 pixels
TABLE, SLOTS, FEW = 11, 48, 32  # the cell row drawn; pieces in the RC; entries a scene
FIRST, END = 0x8000, 0xFFFF  # an entry's "clear the cell first"; the table's end
PENS = [None, (255, 255, 255), (250, 214, 60), (240, 70, 60), (70, 200, 90), (70, 150, 255), (20, 20, 24)]


# The two 32-bit sums: of the words, and of those sums
def sums(data):
    w = struct.unpack("<%dI" % (len(data) // 4), data)
    return sum(w) & 0xFFFFFFFF, sum(accumulate(w)) & 0xFFFFFFFF


def rgb565(c):
    return (c[0] >> 3) << 11 | (c[1] >> 2) << 5 | c[2] >> 3


def rgb(v):
    r, g, b = v >> 11, v >> 5 & 63, v & 31
    return r << 3 | r >> 2, g << 2 | g >> 4, b << 3 | b >> 2


# A figure's pixel rows, None for clear, as the RC reads them. Each row is one
# or more parts between clear pixels. A part: [7:0] runs, [14:8] where its last
# run ends, [15] more parts in this row; then its runs, [11:0] first x, [15:12] colour
def figure(rows):
    out = []
    for row in rows:
        runs = [i for i in range(len(row) + 1) if i in (0, len(row)) or row[i] != row[i - 1]]
        parts = [[]]
        for a, b in zip(runs, runs[1:]):
            if row[a] is None:
                parts.append([])
            else:
                parts[-1].append((a, b, row[a]))
        parts = [p for p in parts if p]
        for i, p in enumerate(parts):
            out.append(len(p) | p[-1][1] << 8 | (i < len(parts) - 1) << 15)
            out += [a | c << 12 for a, _, c in p]
    return out


# Scenes of rectangles with one figure in front, for the game.
# The figures sit from halfword 512 and go to the RC once: a frame changes the first KB only
class Shapes:
    KB = 1

    def __init__(self, palette, figures):
        self.at, self.rows, more = {}, {}, []
        for name, rows in figures.items():
            self.at[name], self.rows[name] = FIGURES + len(more), len(rows)
            more += figure(rows)
        if 2 * (FIGURES + len(more)) > SCENE:
            raise ValueError("too many figures")
        self.head = struct.pack("<%dH" % COLORS, *(rgb565(c) for c in palette))
        self.more = struct.pack("<%dH" % len(more), *more)
        self.more += bytes(-len(self.more) % 1024)

    # A scene: rectangles (colour, x0, y0, x1, y1), clipped to the picture; the figure
    # 'name' at x, y. Halfwords: 0 kind, 1 rectangles, 2 background [15:12], 3-18 colours,
    # 19-22 the figure's x, top, rows and first row; from 24, four per rectangle
    def make(self, background, rects, name=None, x=0, y=0):
        clipped = []
        for c, x0, y0, x1, y1 in rects:
            x0, y0, x1, y1 = max(0, x0), max(0, y0), min(W, x1), min(H, y1)
            if x0 < x1 and y0 < y1:
                clipped.append(struct.pack("<4H", c << 12 | x0, x1, y0, y1))
        if len(clipped) > (FIGURES - RECTS) // 4:
            raise ValueError("too many rectangles")
        s = struct.pack("<3H", SHAPES, len(clipped), background << 12) + self.head
        s += struct.pack("<4H", x, y, self.rows.get(name, 0), self.at.get(name, FIGURES)) + bytes(2)
        return (s + b"".join(clipped)).ljust(2 * FIGURES, b"\0") + self.more


# Scenes of pieces of 16x32 pixels, for the drawing page: 4 KB.
# Slot 0 holds the table, a list of up to 32 entries: [8:0] the cell, [11:9] the pen,
# [15] clear the cell first. Slots 1 to 47 hold the pieces' pixels, a halfword a row.
# The RC draws cell row 11: slot 0, then the slots in the table's order.
# The DMA so fetches the table and the pieces as 32 rows of pixels
class Pieces:
    KB = (FONT + 32 * SLOTS) * 2 // 1024

    def __init__(self):
        self.scene = bytearray(SCENE)
        self.at = {}  # (cell, pen) to its slot
        self.old = list(range(1, SLOTS))  # slots, least recently used first

    def _glyph(self, i):
        return self.scene[2 * FONT + 64 * i:2 * FONT + 64 * i + 64]

    # The scene for a list of (entry, pixels). A new piece takes the older half's
    # slot that differs least from it, so fewer halfwords cross JTAG
    def make(self, pieces):
        table = [e for e, _ in pieces]
        struct.pack_into("<32H", self.scene, 2 * FONT, *table + [END] * (FEW - len(table)))
        pieces = [(e & 0xFFF, g) for e, g in pieces if g]
        slots = {key: self.at[key] for key, _ in pieces if key in self.at}
        for key, g in pieces:
            if key not in slots:
                free = [i for i in self.old if i not in slots.values()]
                slots[key] = min(free[:len(free) // 2 + 1], key=lambda i: sum(map(int.__ne__, self._glyph(i), g)))
                self.at = {k: i for k, i in self.at.items() if i != slots[key]}
                self.at[key] = slots[key]
            self.scene[2 * FONT + 64 * slots[key]:2 * FONT + 64 * slots[key] + 64] = g
        numbers = [slots[key] for key, _ in pieces]
        self.old = [i for i in self.old if i not in numbers] + numbers
        self.scene[2 * CELLS + COLS * TABLE:2 * CELLS + COLS * TABLE + 1 + len(numbers)] = bytes([0] + numbers)
        struct.pack_into("<4H", self.scene, 0, PIECES, TABLE, 0, 1 + len(numbers))
        return bytes(self.scene)


# Puts runs (x, colour) over a row of runs, up to x1. With too many runs the
# row stays as it is, as in the RC
def _span(row, runs, x1):
    if len(row) + len(runs) >= RUNS:
        return row
    x0, out = runs[0][0], []
    for (a, col), b in zip(row, [r[0] for r in row[1:]] + [W]):
        if a < x0:
            out.append((a, col))
        if a <= x0 < b:
            out += runs
        if b > x1:
            out.append((max(a, x1), col))
    return out


# The picture the RC makes from a scene, as the DMA fetches it; None when it
# would pass 8 KB. Shapes: 16 colours, then groups of rows alike, each [8:0] rows,
# [15:9] runs, then its runs, [11:0] pixels, [15:12] colour. Pieces: the 32 rows
# of the cells drawn
def encode(scene, number=0):
    h = struct.unpack("<%dH" % (len(scene) // 2), scene)
    size, out = W | H << 16, []
    if h[0] == PIECES:
        size = h[1] | h[2] << 8 | h[3] << 16
        cell = scene[2 * CELLS + COLS * h[1]:]
        out = [h[FONT + 32 * cell[c] + k] for k in range(CH) for c in range(h[2], h[3])]
    else:
        out += h[3:3 + COLORS]
        x, top, rows, at = h[3 + COLORS:7 + COLORS]
        rects = [(h[i] & 0xFFF, h[i + 1], h[i + 2], h[i + 3], h[i] >> 12) for i in range(RECTS, RECTS + 4 * h[1], 4)]
        y = 0
        while y < H:  # one group of rows; 'near' collects where the next change is
            row, near = [(0, h[2] >> 12)], [H]
            for x0, x1, y0, y1, c in rects:
                if y < y0:
                    near.append(y0)
                elif y < y1:
                    near.append(y1)
                    row = _span(row, [(x0, c)], x1)
            if y < top:
                near.append(top)
            elif y < top + rows:
                near, more = [y + 1], True
                while more:
                    n, end, more = h[at] & 0xFF, h[at] >> 8 & 0x7F, h[at] >> 15
                    row = _span(row, [((v & 0xFFF) + x, v >> 12) for v in h[at + 1:at + 1 + n]], x + end)
                    at += 1 + n
            if HEAD.size // 2 + len(out) + len(row) >= MOST // 2:
                return None
            out.append(min(near) - y | len(row) << 9)
            out += [(b - a) | c << 12 for (a, c), b in zip(row, [r[0] for r in row[1:]] + [W])]
            y = min(near)
    data = struct.pack("<%dH" % len(out), *out)
    data += bytes(-len(data) % 8)
    head = struct.pack("<4I", number, HEAD.size + len(data), size, h[0])
    return MAGIC + head + struct.pack("<2I", *sums(head + data)) + data


# A picture at the start of buf: ((number, kind, size, data), its bytes);
# None while bytes are missing; False when the head or the sums are wrong
def take(buf):
    if len(buf) < HEAD.size:
        return None
    _, number, n, size, kind, s1, s2 = HEAD.unpack_from(buf)
    if not HEAD.size <= n <= MOST or n % 8 or kind not in (SHAPES, PIECES):
        return False
    if len(buf) < n:
        return None
    if sums(bytes(buf[8:24]) + bytes(buf[HEAD.size:n])) != (s1, s2):
        return False
    return (number, kind, size, bytes(buf[HEAD.size:n])), n


# A shapes picture, as encode() packs it, unpacked into an image
def picture(data):
    h = struct.unpack("<%dH" % (len(data) // 2), data)
    colors = [rgb(v) for v in h[:COLORS]]
    img = Image.new("RGB", (W, H))
    d = ImageDraw.Draw(img)
    i, y = COLORS, 0
    while y < H:
        rows, n = h[i] & 0x1FF, h[i] >> 9
        x = 0
        for r in h[i + 1:i + 1 + n]:
            if r & 0xFFF:
                d.rectangle((x, y, x + (r & 0xFFF) - 1, y + rows - 1), colors[r >> 12])
            x += r & 0xFFF
        if x != W or not rows:
            raise ValueError("not a picture")
        i += 1 + n
        y += rows
    return img


# Contrast 3.5 about the middle: a blurred pen line gets a soft, narrow edge
EDGE = [min(255, max(0, round((v - 128) * 3.5 + 128))) for v in range(256)]


# The drawing page: the ink, a pen number per pixel, and its picture over a background
class Page:
    def __init__(self):
        self.ink = Image.new("L", (W, ROWS * CH))
        self.source = self.img = None

    def behind(self, img):
        self.source, self.img = img, None

    @staticmethod
    def cell(i):
        x, y = i % COLS * CW, i // COLS * CH
        return x, y, x + CW, y + CH

    # Cell i as entries and pixels, one piece per pen in it, leftmost pixel in [15].
    # The first clears the cell; an empty cell is a clear alone
    def pieces(self, i):
        img = self.ink.crop(self.cell(i))
        out = []
        for c in sorted(c for _, c in img.getcolors() if c):
            bits = img.point([255 * (v == c) for v in range(256)], "1").tobytes()
            out.append((i | c << 9, struct.pack("<32H", *struct.unpack(">32H", bits))))
        return [(out[0][0] | FIRST, out[0][1])] + out[1:] if out else [(i | FIRST, None)]

    # Puts a fetched pieces picture into the ink; returns the box it changed.
    # size: [7:0] the row, 11; [15:8] the first cell, 0; [23:16] the cells.
    # Column k of each pixel row is piece k, 0 the table
    def put(self, size, data):
        m = size >> 16
        if size & 0xFFFF != TABLE or not 0 < m <= SLOTS or len(data) != 64 * m:
            raise ValueError("not a drawing")
        h = struct.unpack("<%dH" % (32 * m), data)
        table = [e for e in h[::m] if e != END]
        if sum(1 for e in table if e >> 9 & 7) != m - 1:
            raise ValueError("not a drawing")
        if any(e & 0x1FF >= COLS * ROWS or e >> 9 & 7 >= len(PENS) for e in table):
            raise ValueError("not a drawing")
        k = 0
        for e in table:
            box, c = self.cell(e & 0x1FF), e >> 9 & 7
            if e & FIRST:
                self.ink.paste(0, box)
            if c:
                k += 1
                bits = struct.pack(">32H", *h[k::m])
                self.ink.paste(c, box, Image.frombytes("1", (CW, CH), bits))
        boxes = [self.cell(e & 0x1FF) for e in table]
        return join(*boxes) if boxes else None

    # Draws the ink in 'box' onto the picture at 'size', smooth and with a shadow;
    # returns the box drawn, in its pixels
    def draw(self, size, box=None):
        if self.img is None or self.img.size != size:
            back = self.source.convert("RGB") if self.source else Image.new("RGB", (16, 9), (20, 26, 44))
            self.back, box = cover(back, size), None
            self.img = self.back.copy()
        s, off = size[0] / W, max(1, size[1] // 240)
        x0, y0, x1, y1 = box or (0, 0, W, H)
        x0, y0 = max(0, int((x0 - 6) * s)), max(0, int((y0 - 6) * s))
        x1, y1 = min(size[0], int((x1 + 6) * s) + off + 1), min(size[1], int((y1 + 6) * s) + off + 1)
        if x0 >= x1 or y0 >= y1:
            return None
        ax, ay = max(0, x0 - off), max(0, y0 - off)
        img = self.back.crop((ax, ay, x1, y1))
        cx, cy = max(0, int(ax / s) - 8), max(0, int(ay / s) - 8)
        ink = self.ink.crop((cx, cy, min(W, int(x1 / s) + 9), min(ROWS * CH, int(y1 / s) + 9)))
        at = [ax / s - cx, ay / s - cy, min(ink.width, x1 / s - cx), min(ink.height, y1 / s - cy)]

        def big(*colors):
            mask = ink.point([255 * (v in colors) for v in range(256)])
            return mask.filter(ImageFilter.GaussianBlur(1.1)).resize(img.size, Image.BICUBIC, at)

        pens = sorted(c for _, c in ink.getcolors() if c)
        if pens:
            whole = big(*pens).point(EDGE)
            color, most = Image.new("RGB", img.size, PENS[pens[0]]), big(pens[0])
            for c in pens[1:]:
                soft = big(c)
                color.paste(PENS[c], (0, 0), ImageChops.subtract(soft, most, 1, 128).point(EDGE))
                most = ImageChops.lighter(most, soft)
            img.paste((0, 0, 0), (off, off), whole.point([v * 5 // 8 for v in range(256)]))
            img.paste(color, (0, 0), whole)
        self.img.paste(img.crop((x0 - ax, y0 - ay, x1 - ax, y1 - ay)), (x0, y0))
        return x0, y0, x1, y1


# The box around all boxes
def join(*boxes):
    a = list(zip(*boxes))
    return min(a[0]), min(a[1]), max(a[2]), max(a[3])


# img scaled to fill 'size', its middle cut out
def cover(img, size):
    s = max(size[0] / img.width, size[1] / img.height)
    w, h = min(img.width, size[0] / s), min(img.height, size[1] / s)
    x, y = (img.width - w) / 2, (img.height - h) / 2
    return img.resize(size, Image.BICUBIC, (x, y, x + w, y + h))

# -----------------------------------------------------------------------------
# Project:     openCologne-PCIE
# Description: NLnet-sponsored open-source implementation
# Version:     1.0
# Date:        Dec 26, 2026
# -----------------------------------------------------------------------------
