#!/usr/bin/env python3
# SPDX-FileCopyrightText: 2026 Chili.CHIPS
#
# SPDX-License-Identifier: BSD-3-Clause

# ==========================================================================
# openCologne-PCIE * NLnet-sponsored open-source implementation
# --------------------------------------------------------------------------
# Description:
#   Demo, picture from PC to PC: the sender, on the RC side
# ==========================================================================

import argparse
import io
import os
import random
import sys
import time

from PIL import Image, ImageDraw, ImageOps

import ep_tap
import rc_loop
from rc_loop import ACCENT, BAD, BG, DIM, GOOD, INK, LINE, PANEL, SetupError

HOPS = ("This PC", "JTAG", "Artix-7\nRoot Complex", "PCIe", "GateMate\nEndpoint", "SPI", "The other PC")
BUFS = 4  # 8 KB buffers a part: 32 KB, the GateMate's FIFO
NAMES = {"dma": "DMA", "burst": "Burst PIO", "pio": "Singular PIO"}


# A picture file, on white, fitted into box
def load_picture(name, box):
    img = ImageOps.exif_transpose(Image.open(name)).convert("RGBA")
    img = Image.alpha_composite(Image.new("RGBA", img.size, "white"), img).convert("RGB")
    k = min(box[0] / img.width, box[1] / img.height)
    return img.resize((max(1, round(img.width * k)), max(1, round(img.height * k))), Image.LANCZOS)


# The default picture: colour bars, a grey ramp, a ring
def test_card(box):
    img = Image.new("RGB", box)
    d = ImageDraw.Draw(img)
    w, h = box
    colors = ("#ffffff", "#ffe000", "#00d8e8", "#00c040", "#e000d0", "#e02020", "#2030e0", "#101010")
    for i, c in enumerate(colors):
        d.rectangle((i * w // 8, 0, (i + 1) * w // 8, h * 3 // 4), fill=c)
    for x in range(w):
        d.line((x, h * 3 // 4, x, h), fill=(x * 255 // (w - 1),) * 3)
    d.ellipse((w // 2 - h // 5, h * 3 // 8 - h // 5, w // 2 + h // 5, h * 3 // 8 + h // 5), fill="#12161c",
              outline="#f2a33a", width=5)
    return img


def jpeg(img, quality):
    f = io.BytesIO()
    img.save(f, "JPEG", quality=quality)
    return f.getvalue()


# Sends pictures part by part. The numbers start at random, so the receiver
# hardly ever mixes a new picture with parts of an old run's
class Sender:
    def __init__(self, rc):
        self.rc = rc
        self.number = random.randrange(1 << 32)

    # Returns the seconds in all, the seconds on PCIe, the bytes, the link counters.
    # Each part checks the tap is there and on: someone reads the GateMate
    def send(self, data, by="dma", sent=lambda n: None):
        self.number = (self.number + 1) & 0xFFFFFFFF
        t0, pcie, link, done = time.time(), 0.0, [], 0
        for p in ep_tap.packets(self.number, data, BUFS):
            t, link = self.rc.push(p, lambda n: sent(min(done + n, len(data))), by)
            if self.rc.tap is not None:
                if self.rc.tap >> 16 != rc_loop.TAP_ID:
                    raise SetupError("the GateMate's bitstream has no way out to the other PC: build-ep.sh with SPI=1")
                if not self.rc.tap & rc_loop.TAP_ON:
                    raise SetupError(rc_loop.NOBODY)
            pcie += t
            done += len(p)
        return time.time() - t0, pcie, done, link


def ms(s):
    return "{:.{}f} ms".format(1e3 * s, 2 if s < 0.01 else 1)


def rate(res):
    return "{:.{}f} MB/s".format(res[2] / res[1] / 1e6, 0 if res[2] / res[1] > 1e8 else 1)


def result(by, res):
    return "{}: {:,} bytes in {} over PCIe, {}  |  {:.1f} s with JTAG  |  {}".format(
        NAMES[by], res[2], ms(res[1]), rate(res), res[0], rc_loop.link_text(res[3]))


# The window: the picture, Send, Choose picture, and the way with its last time and rate
class SendWindow(rc_loop.Window):
    hops = HOPS

    def __init__(self, connect, box, img, quality, by="dma"):
        self.first_by = by
        super().__init__(connect, box, "Root Complex", "This picture goes to the other PC")
        self.quality = quality
        self.show(img)

    def buttons(self, frame):
        self.b_send = self.button(frame, "Send  \u2192", self.send, True)
        self.b_open = self.button(frame, "Choose picture", self.choose)
        tk, k = self.tk, self.k
        f = tk.Frame(frame, bg=BG)
        f.pack(fill="x", pady=(round(16 * k), 0))
        tk.Label(f, text="Over PCIe by", bg=BG, fg=DIM, font=self.font(17)).grid(row=0, column=0, sticky="w")
        self.by = tk.StringVar(self.root, self.first_by)
        self.b_by, self.took = [], {}
        for i, (by, name) in enumerate(NAMES.items(), 1):
            b = tk.Radiobutton(f, text=name, value=by, variable=self.by, indicatoron=False, bg=PANEL, fg=INK,
                               selectcolor=ACCENT, activebackground=LINE, activeforeground=INK,
                               disabledforeground=DIM, relief="flat", offrelief="flat", bd=0, cursor="hand2",
                               font=self.font(18, True), width=12, pady=round(9 * k), command=self.mark)
            b.grid(row=i, column=0, sticky="w", pady=round(4 * k))
            self.b_by.append(b)
            self.took[by] = [tk.Label(f, bg=BG, fg=GOOD, font=self.font(18, True), width=w, anchor="e")
                             for w in (8, 9)]
            for c, label in enumerate(self.took[by], 1):
                label.grid(row=i, column=c, padx=(round(8 * k), 0))
        self.mark()

    def mark(self):
        for b in self.b_by:
            b.configure(fg="#1a1205" if b["value"] == self.by.get() else INK)

    def enable(self, on):
        self.busy = not on
        self.b_open.configure(state="normal" if on else "disabled")
        self.b_send.configure(state="normal" if on and self.rc else "disabled", bg=ACCENT if on and self.rc else LINE)
        for b in self.b_by:
            b.configure(state="normal" if on else "disabled")

    def show(self, img):
        self.img = img
        self.draw(self.left, img)
        self.bar(self.left, 0)
        self.show_path(())
        for labels in self.took.values():
            for label in labels:
                label.configure(text="")

    def choose(self):
        from tkinter import filedialog
        name = filedialog.askopenfilename(
            title="Choose picture", filetypes=[("Pictures", "*.png *.jpg *.jpeg *.bmp *.gif *.webp"), ("All", "*.*")])
        if not name:
            return
        try:
            self.show(load_picture(name, self.box))
        except (OSError, ValueError) as e:
            self.say("Cannot read that picture: %s" % e, BAD)
            return
        if self.rc:
            self.say("Ready", DIM)

    def _connected(self, rc):
        self.sender = Sender(rc)
        super()._connected(rc)

    def send(self):
        if self.busy:
            return
        self.enable(False)
        data, by = jpeg(self.img, self.quality), self.by.get()

        def show_sent(n):
            self.bar(self.left, n / len(data))
            self.show_path((0, 1, 2, 3, 4))
            self.say("Sending: {:,} of {:,} bytes".format(n, len(data)))

        def show_done(res):
            color = BAD if any(res[3]) else GOOD
            for label, text in zip(self.took[by], (ms(res[1]), rate(res))):
                label.configure(text=text)
            self.bar(self.left, 1, color)
            self.show_path((0, 1, 2, 3, 4), color)
            self.say(result(by, res), color)
            self.enable(True)

        self.run(lambda: self.ui(show_done, self.sender.send(data, by, lambda n: self.ui(show_sent, n))))


def main():
    ap = argparse.ArgumentParser(
        description="A picture into openPCIE's Artix-7 Root Complex and over PCIe, to the PC with ep-receive.py.")
    ap.add_argument("--picture", help="the picture to start with (a test card)")
    ap.add_argument("--size", default="800x600", help="the picture is fitted into this many pixels (800x600)")
    ap.add_argument("--quality", type=int, default=88, help="of the JPEG it is sent as (88)")
    ap.add_argument("--by", choices=[*NAMES, "all"], default="dma",
                    help="over PCIe by DMA, Burst PIO or Singular PIO; all: one after the other, with --once (dma)")
    ap.add_argument("--once", action="store_true", help="no window: send the picture once")
    rc_loop.add_options(ap)
    args = ap.parse_args()
    box = rc_loop.box_of(ap, args.size)
    if args.by == "all" and not args.once:
        ap.error("--by all needs --once")
    if args.picture and not os.path.isfile(args.picture):
        raise SetupError("no such file: " + args.picture)
    img = load_picture(args.picture, box) if args.picture else test_card(box)

    with rc_loop.Boards(args) as boards:
        if not args.once:
            SendWindow(boards.connect, box, img, args.quality, args.by).root.mainloop()
            return 0
        rc = boards.connect()
        print("PCIe link up, " + rc.link)
        data = jpeg(img, args.quality)
        sender = Sender(rc)
        for by in NAMES if args.by == "all" else (args.by,):
            res = sender.send(data, by)
            print(result(by, res))
        if rc.retries:
            print("%d parts sent again: JTAG lost words" % rc.retries)
        return 1 if any(res[3]) else 0


if __name__ == "__main__":
    sys.stdout.reconfigure(line_buffering=True)
    try:
        sys.exit(main())
    except SetupError as e:
        print("rc-send: %s" % e, file=sys.stderr)
        sys.exit(2)
    except KeyboardInterrupt:
        sys.exit(2)

# -----------------------------------------------------------------------------
# Project:     openCologne-PCIE
# Description: NLnet-sponsored open-source implementation
# Version:     1.0
# Date:        Dec 25, 2026
# -----------------------------------------------------------------------------
