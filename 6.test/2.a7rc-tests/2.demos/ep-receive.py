#!/usr/bin/env python3
# SPDX-FileCopyrightText: 2026 Chili.CHIPS
#
# SPDX-License-Identifier: BSD-3-Clause

# ==========================================================================
# openCologne-PCIE * NLnet-sponsored open-source implementation
# --------------------------------------------------------------------------
# Description:
#   Demos from PC to PC: the receiver, on the EP side
# ==========================================================================

import argparse
import io
import os
import sys
import time

from PIL import Image

import ep_tap
import live
import rc_loop
from ep_tap import TapError
from rc_loop import BAD, DIM, GOOD, SetupError

HOPS = ("The other PC", "JTAG", "Artix-7\nRoot Complex", "PCIe", "GateMate\nEndpoint", "SPI", "This PC")
DAMAGED = "A part came damaged and was dropped. If no picture follows, send it again"


# The GateMate's side: the probe, the tap, and what comes out of it
class Receiver:
    def __init__(self, args):
        self.args = args
        self.probe = None

    # Finds the tap; loads --ep-bit only when none answers
    def connect(self, say):
        args = self.args
        say("Looking for the GateMate...")
        self.probe = ep_tap.Probe(args.khz, args.ahead)
        tap = ep_tap.Tap(self.probe)
        if tap.there():
            return tap
        if not args.ep_bit:
            raise SetupError("the GateMate does not answer: load a build with the tap, --ep-bit")
        self.close()
        say("Loading the GateMate...")
        try:
            rc_loop.interop.load_ep(rc_loop.interop.find_tool("openFPGALoader", "OPENFPGALOADER", []), args)
            why = ""
        except SetupError as e:
            why = str(e)
        self.probe = ep_tap.Probe(args.khz, args.ahead)
        tap = ep_tap.Tap(self.probe)
        if not tap.there():
            raise SetupError(why or "the GateMate is loaded but does not answer: turn the boards off and on, try again")
        return tap

    # Reads the tap for ever; yields each whole picture as (number, bytes, seconds).
    # Calls back on a link change, a part, a damaged part, and live scenes.
    # 20 reads without an answer, about 1 s, end it
    def pictures(self, tap, state, part=lambda n, size: None, damaged=lambda: None, moving=lambda packets: None):
        parser = ep_tap.Parser()
        link, silent, t0, bad, last = None, 0, 0.0, 0, 0.0
        while True:
            piece = tap.read()
            if piece is None:
                silent += 1
                if silent > 20:
                    raise SetupError("the GateMate does not answer any more: is the board on?")
                time.sleep(0.05)
                continue
            silent = 0
            if tap.link != link:
                link = tap.link
                state(link)
            if not piece:  # nothing waits: ask again soon, sooner while scenes come
                time.sleep(0.001 if time.time() - last < 1 else 0.01)
                continue
            if parser.number is None and not parser.buf:
                t0 = time.time()
            done = parser.feed(piece)
            if parser.live:
                moving(parser.live)
                parser.live, last = [], time.time()
            if parser.bad != bad:
                bad = parser.bad
                damaged()
            if parser.number is not None:
                part(*parser.part())
            for number, data in done:
                yield number, data, time.time() - t0

    def close(self):
        if self.probe:
            self.probe.close()
            self.probe = None


def waiting(link):
    return "PCIe link up. Waiting for a picture" if link else "The GateMate is ready. Waiting for the PCIe link: start " \
        "rc-send on the other PC"


# The full-screen window: a picture, or the game's and the drawing's scenes
class ReceiveWindow(rc_loop.Window):
    hops = HOPS
    full = True

    def __init__(self, receiver):
        self.receiver, self.count = receiver, 0
        self.page, self.came, self.times, self.lost, self.last, self.said = live.Page(), [], [], 0, None, 0.0
        self.drawing, self.changed = False, None
        super().__init__(None, (800, 600), "Endpoint", "")

    def buttons(self, frame):
        self.b_again = self.button(frame, "Connect again", self.again)

    def enable(self, on):
        if on:
            self.b_again.pack()
        else:
            self.b_again.pack_forget()

    def again(self):
        self.enable(False)
        self.run(self._connect)

    def _connect(self):
        try:
            self.receiver.close()
            tap = self.receiver.connect(lambda text: self.ui(self.say, text))
            for number, data, took in self.receiver.pictures(
                    tap, lambda link: self.ui(self.show_link, link), lambda n, size: self.ui(self.show_part, n, size),
                    lambda: self.ui(self.say, DAMAGED, BAD), self.came.extend):
                self.ui(self.show_picture, data, took)
        except TapError as e:
            raise SetupError(str(e))

    def show_link(self, link):
        self.say(waiting(link), GOOD if link else DIM)
        self.show_path((2, 3, 4, 5, 6) if link else (4, 5, 6))

    def poll(self):
        super().poll()
        packets = []
        while self.came:
            packets.append(self.came.pop(0))
        if packets:
            self.show_live(packets)
        elif self.drawing and self.left.stale:
            self.draw_live(None)

    # Live scenes: each drawing piece goes into the page; the last scene is shown.
    # A gap in the numbers counts as lost; a jump of 1000 or more is a new run
    def show_live(self, packets):
        now = time.time()
        for number, kind, size, data in packets:
            if self.last is not None and 1 < number - self.last < 1000:
                self.lost += number - self.last - 1
            self.last = number
            self.times.append(now)
            if kind == live.PIECES:
                box = self.page.put(size, data)
                self.changed = live.join(*filter(None, (box, self.changed))) if box else self.changed
        self.drawing = packets[-1][1] == live.PIECES
        self.draw_live(packets[-1][3])
        if now - self.said > 0.5:
            self.said, self.times = now, [t for t in self.times if now - t < 1]
            self.bar(self.left, 1, GOOD)
            self.show_path(range(len(HOPS)), GOOD)
            what = "A drawing from the other PC" if self.drawing else "%d pictures a second" % len(self.times)
            self.say(what + ", made by the Root Complex  |  sums right" +
                     ("  |  %d lost" % self.lost if self.lost else ""), GOOD)

    def draw_live(self, data):
        if self.drawing:
            s = min(self.view[0] / live.W, self.view[1] / live.H)
            size, new = (round(live.W * s), round(live.H * s)), self.page.img is None
            if new or self.changed or self.page.img.size != size:
                box, self.changed = self.page.draw(size, self.changed), None
                self.draw_boxes(self.left, self.page.img, [box] if box else [])
            elif self.left.stale:
                self.draw_boxes(self.left, self.page.img, [])
        else:
            self.draw_now(self.left, live.picture(data))

    def show_part(self, n, size):
        self.bar(self.left, n / max(1, size))
        self.show_path(range(1, len(HOPS)))
        self.say("Coming in: {:,} of {:,} bytes".format(n, size))

    # A whole JPEG: shown, and kept as the drawing page's background
    def show_picture(self, data, took):
        self.count += 1
        try:
            img = Image.open(io.BytesIO(data)).convert("RGB")
            self.draw(self.left, img)
            self.page.behind(img)
        except (OSError, ValueError) as e:
            self.say("Not a picture: %s" % e, BAD)
            return
        self.bar(self.left, 1, GOOD)
        self.show_path(range(len(HOPS)), GOOD)
        self.say("Picture {}: {:,} bytes over PCIe, checksums right, {:.1f} s".format(self.count, len(data), took),
                 GOOD)


def main():
    ap = argparse.ArgumentParser(
        description="Shows the pictures that came over PCIe into openCologne-PCIE's endpoint, from rc-send.py.")
    ap.add_argument("--save", metavar="JPG", help="no window: wait for one picture and save it")
    ap.add_argument("--ep-bit", help="the endpoint's bitstream, built with SPI=1; loaded if none answers")
    ap.add_argument("--ep-cable", default="dirtyJtag", help="openFPGALoader's cable (dirtyJtag)")
    ap.add_argument("--ep-freq", type=int, default=250000, help="... and its clock, Hz (250000)")
    ap.add_argument("--khz", type=int, default=1000, help="the clock to read with, kHz, up to 2500 (1000)")
    ap.add_argument("--ahead", type=int, default=1, help="USB packets on the way at once, up to 4 (1)")
    args = ap.parse_args()
    if not 1 <= args.khz <= 2500 or not 1 <= args.ahead <= 4:
        ap.error("--khz 1 to 2500, --ahead 1 to 4")
    if args.ep_bit and not os.path.isfile(args.ep_bit):
        raise SetupError("no such file: " + args.ep_bit)
    receiver = Receiver(args)
    try:
        if not args.save:
            ReceiveWindow(receiver).root.mainloop()
            return 0
        tap = receiver.connect(print)
        for number, data, took in receiver.pictures(tap, lambda link: print(waiting(link)),
                                                    damaged=lambda: print(DAMAGED)):
            with open(args.save, "wb") as f:
                f.write(data)
            print("{:,} bytes over PCIe, checksums right, {:.1f} s: {}".format(len(data), took, args.save))
            return 0
    except TapError as e:
        raise SetupError(str(e))
    finally:
        receiver.close()


if __name__ == "__main__":
    sys.stdout.reconfigure(line_buffering=True)
    try:
        sys.exit(main())
    except SetupError as e:
        print("ep-receive: %s" % e, file=sys.stderr)
        sys.exit(2)
    except KeyboardInterrupt:
        sys.exit(2)

# -----------------------------------------------------------------------------
# Project:     openCologne-PCIE
# Description: NLnet-sponsored open-source implementation
# Version:     1.0
# Date:        Dec 25, 2026
# -----------------------------------------------------------------------------
