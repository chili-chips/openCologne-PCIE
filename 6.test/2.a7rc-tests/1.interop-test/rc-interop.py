#!/usr/bin/env python3
# SPDX-FileCopyrightText: 2026 Chili.CHIPS
#
# SPDX-License-Identifier: BSD-3-Clause

# ==========================================================================
# openCologne-PCIE * NLnet-sponsored open-source implementation
# --------------------------------------------------------------------------
# Description:
#   The interoperability test: our EP against the Artix-7 RC, one command
# ==========================================================================

import argparse
import datetime
import json
import os
import re
import shutil
import socket
import struct
import subprocess
import sys
import time
import zlib

HERE = os.path.dirname(os.path.abspath(__file__))

# The RC firmware's report, its first 80 words at 0x3F000 of its memory (openPCIE
# 3.sw/common/interop.h: REP_*). It starts with "RCP1"
MAGIC = 0x52435031
PASS = 0x0000FACE  # fw_result: the self-test passed
# fw_result codes from openPCIE's RC firmware
RESULTS = {
    0xBAD00000: "no device answered at bus 1",
    0xBAD00002: "a configuration request failed",
    0xBAD00003: "BAR0 is missing or does not fit",
    0xBAD00004: "a PIO burst came back wrong",
    0xBAD00005: "the RC's transmit side stayed busy",
    0xBAD00006: "the interop test failed",
}
# our EP's five link counters, 16 bits each (6.test README, Link counters)
COUNTERS = ("code errors", "Naks received", "Recoveries", "replay timeouts", "link downs")
# A DMA test frame: 7 header words, 4 pixels of RGB565 a word, 1 trailer word.
# Each 8 KB buffer (1024 words) starts with one word of its own
FRAME_W, FRAME_H = 160, 120
FRAME_WORDS = 7 + FRAME_W * FRAME_H // 4 + 1
BUF_WORDS = 1024


# The test could not run: exit code 2, not a FAIL
class SetupError(Exception):
    pass


# A tool from its variable, PATH, or the newest version under one of places
def find_tool(name, env, places):
    if os.environ.get(env):
        return os.environ[env]
    found = shutil.which(name)
    if found:
        return found
    for p in places:
        if os.path.isdir(p):
            for v in sorted(os.listdir(p), reverse=True):
                for exe in (name, name + ".bat"):
                    f = os.path.join(p, v, "bin", exe)
                    if os.path.isfile(f) and (os.name != "nt" or f.endswith(".bat")):
                        return f
    raise SetupError("%s not found: put it on PATH, or set %s" % (name, env))


# The RC over JTAG: Vivado runs rc-interop.tcl, which connects back to our
# socket. One command a line; each answer is "ok ..." or "error <message>"
class Rc:
    def __init__(self, vivado, logdir):
        srv = socket.socket()
        srv.bind(("127.0.0.1", 0))
        srv.listen(1)
        srv.settimeout(1)
        self.log = os.path.join(logdir, "vivado.log")
        self.proc = subprocess.Popen(
            [vivado, "-mode", "batch", "-nojournal", "-log", self.log,
             "-source", os.path.join(HERE, "rc-interop.tcl"), "-tclargs", str(srv.getsockname()[1])],
            cwd=logdir, stdin=subprocess.DEVNULL, stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL)
        t0 = time.time()
        while True:
            try:
                self.sock = srv.accept()[0]
                break
            except socket.timeout:
                if self.proc.poll() is not None or time.time() - t0 > 120:
                    raise SetupError("Vivado did not start, see " + self.log)
        srv.close()
        self.file = self.sock.makefile("r")
        self._answer(60)

    def _answer(self, timeout):
        self.sock.settimeout(timeout)
        try:
            line = self.file.readline()
        except socket.timeout:
            raise SetupError("no answer from Vivado, see " + self.log)
        if not line.startswith("ok"):
            raise SetupError("RC: " + (line[6:].strip() or "Vivado ended, see " + self.log))
        return line[2:].split()

    def cmd(self, line, timeout):
        self.sock.sendall((line + "\n").encode())
        return self._answer(timeout)

    def program(self, bit):
        return self.cmd("program {%s}" % os.path.abspath(bit).replace("\\", "/"), 180)[0]

    # Reset the RC, let its firmware test for up to 'seconds', read the report.
    # Answer: fw_result, the status word, milliseconds, 80 report words
    def run(self, rounds, seconds, bar2):
        a = self.cmd("run %d %d" % (rounds, seconds * 1000), seconds + 60)
        return Report(int(a[0], 16), int(a[1], 16), int(a[2]) / 1000, [int(x, 16) for x in a[3:]],
                      rounds, bar2)

    # 'words' DWs of the RC's memory from byte 'offset'

    def dump(self, offset, words):
        return [int(x, 16) for x in self.cmd("dump %d %d" % (offset, words), 300)]

    def close(self):
        try:
            self.sock.shutdown(socket.SHUT_WR)
            self.proc.wait(30)
        except (OSError, subprocess.TimeoutExpired):
            self.proc.kill()


# One run's report, and why it fails: an empty list is a PASS.
# Words: [0] magic, [2] stage, [4] CPU kHz, [5] the EP's vendor and device ID, [6] link
# width and speed, [7] DMA rounds, [8:11] the link counters at the end,
# [11:14] at the start, [14:22] PIO in BAR0, [22:30] in BAR2, [32:56] DMA at
# MPS 128, [56:80] at 256
class Report:
    def __init__(self, result, status, seconds, words, rounds, bar2):
        self.result, self.status, self.seconds, self.w = result, status, seconds, words
        self.want_rounds, self.want_pio = rounds, 2 if bar2 else 1
        w = words
        self.whole = w[0] == MAGIC and result != 0
        self.khz = w[4]
        self.ep_id = "%04x:%04x" % (w[5] & 0xFFFF, w[5] >> 16)
        self.gen, self.width = (w[6] >> 16) & 0xF, (w[6] >> 20) & 0x3F
        self.rounds = w[7]
        # a PIO block counts when its BAR ([7]) is set; a DMA block when its MPS is
        self.pio = [self._pio(w[14 + 8 * b:22 + 8 * b]) for b in range(2) if w[21 + 8 * b]]
        self.dma = [self._dma(w[32 + 24 * m:56 + 24 * m]) for m in range(2) if w[32 + 24 * m]]
        ends, starts = self._counters(w[8:11]), self._counters(w[11:14])
        self.link = [(e - s) & 0xFFFF for e, s in zip(ends, starts)]  # 16-bit counters wrap
        self.why = self._why()

    # three words: code errors | Naks, Recoveries | replay timeouts, link downs
    @staticmethod
    def _counters(w):
        return w[0] & 0xFFFF, w[0] >> 16, w[1] & 0xFFFF, w[1] >> 16, w[2] & 0xFFFF

    # MB/s from bytes and CPU clocks
    def _mb(self, count, clocks):
        return count * self.khz / clocks / 1000 if clocks else 0.0

    # A PIO block: [0] runs, [1:5] CPU clocks for write and read, a DW a TLP
    # and 32 DWs in one, [6] bad runs, [7] the BAR. 128 bytes a run each way
    def _pio(self, p):
        n = p[0] * 128
        return {"bar": p[7], "runs": p[0], "bad": p[6],
                "write 1 DW": self._mb(n, p[1]), "read 1 DW": self._mb(n, p[3]),
                "write 32 DW": self._mb(n, p[2]), "read 32 DW": self._mb(n, p[4])}

    # A DMA block, openPCIE interop.h REP_D_*: 64-bit DW and clock counts
    # each way, then the checker's counts, the control (1 pixel, 1 sum)
    def _dma(self, d):
        u64 = lambda i: d[i] | d[i + 1] << 32
        return {"mps": d[0], "rounds": d[1], "bytes": d[1] * d[19],
                "write": self._mb(4 * u64(2), u64(4)), "read": self._mb(4 * u64(6), u64(8)),
                "clocks": u64(4) + u64(8), "frames": d[10], "pixel words": d[11], "frame errors": d[12],
                "buffer errors": d[13], "stalls": d[14], "stray requests": d[15], "bus errors": d[16],
                "control": (d[17], d[18])}

    def _why(self):
        why = []
        if self.result == 0:
            return ["no result: LTSSM state %02x, link %s, test stage %d"
                    % (self.status & 0x3F, "up" if self.status & 0x40 else "down", self.w[2])]
        if self.result != PASS:
            why.append("result %08x: %s" % (self.result, RESULTS.get(self.result, "see openPCIE 3.sw/README.md")))
        if self.w[0] != MAGIC:
            return why + ["no whole report"]
        if (self.gen, self.width) != (1, 1):
            why.append("link Gen%d x%d, not Gen1 x1" % (self.gen, self.width))
        if self.rounds != self.want_rounds:
            why.append("%d DMA rounds in the report, not %d" % (self.rounds, self.want_rounds))
        if len(self.pio) != self.want_pio:
            why.append("PIO in %d BAR(s), not %d (BAR2: PLUS_BAR2_BURSTPIO; --no-bar2 without it)"
                       % (len(self.pio), self.want_pio))
        for p in self.pio:
            if p["bad"] or not p["runs"]:
                why.append("PIO at %08x: %d bad runs" % (p["bar"], p["bad"]))
        if len(self.dma) != 2:
            why.append("no DMA test in the endpoint (PLUS_DMA, PLUS_DMA_TEST)")
        for d in self.dma:
            for k in ("pixel words", "frame errors", "buffer errors", "stalls", "stray requests", "bus errors"):
                if d[k]:
                    why.append("DMA, %d bytes a TLP: %d %s" % (d["mps"], d[k], k))
            if not d["frames"] or d["rounds"] != self.rounds:
                why.append("DMA, %d bytes a TLP: %d of %d rounds" % (d["mps"], d["rounds"], self.rounds))
            if d["control"] != (1, 1):
                why.append("DMA, %d bytes a TLP: the flipped bit was not found" % d["mps"])
        for name, n in zip(COUNTERS, self.link):
            if n:
                why.append("%d %s" % (n, name))
        return why

    def as_dict(self):
        return {"pass": not self.why, "why": self.why, "result": "%08x" % self.result, "endpoint": self.ep_id,
                "link": "Gen%d x%d" % (self.gen, self.width), "seconds": self.seconds, "pio": self.pio,
                "dma": self.dma, "link counters": dict(zip(COUNTERS, self.link)),
                "report": ["%08x" % x for x in self.w]}


# openFPGALoader, up to 3 tries: the Pico's DirtyJTAG fails now and then
def load_ep(tool, args):
    cmd = [tool, "-c", args.ep_cable, "--freq", str(args.ep_freq), args.ep_bit]
    for _ in range(3):
        p = subprocess.run(cmd, stdout=subprocess.PIPE, stderr=subprocess.STDOUT, stdin=subprocess.DEVNULL)
        if p.returncode == 0:
            return
        time.sleep(1)
    raise SetupError("openFPGALoader: " + p.stdout.decode(errors="replace").strip()[-300:])


# A plain RGB PNG, each pixel scale x scale: zlib and struct only, no packages
def write_png(name, w, h, rgb, scale=4):
    rows = b""
    for y in range(h):
        row = b"".join(bytes(px) * scale for px in rgb[y * w:(y + 1) * w])
        rows += (b"\0" + row) * scale
    chunk = lambda t, d: struct.pack(">I", len(d)) + t + d + struct.pack(">I", zlib.crc32(t + d))
    with open(name, "wb") as f:
        f.write(b"\x89PNG\r\n\x1a\n" + chunk(b"IHDR", struct.pack(">IIBBBBB", w * scale, h * scale, 8, 2, 0, 0, 0))
                + chunk(b"IDAT", zlib.compress(rows, 9)) + chunk(b"IEND", b""))


# Frame 'number' out of the RC's memory, as a PNG. Its words are spread over
# buffers whose first word is the buffer's own: pos() skips those
def save_frame(rc, name, number):
    first = number * FRAME_WORDS
    pos = lambda i: i + i // (BUF_WORDS - 1) + 1
    lo, hi = pos(first), pos(first + FRAME_WORDS - 1)
    dws = rc.dump(8 * lo, 2 * (hi - lo + 1))
    word = lambda i: dws[2 * (pos(first + i) - lo)] | dws[2 * (pos(first + i) - lo) + 1] << 32
    if word(0) & 0xFFFFFFFF != 0x4650434F:  # "OCPF", dma_frame_pkg FT_MAGIC
        raise SetupError("no frame in the RC's memory (%016x)" % word(0))
    rgb = []
    for i in range(FRAME_W * FRAME_H // 4):
        for k in range(4):
            c = word(7 + i) >> (16 * k) & 0xFFFF
            r, g, b = c >> 11, c >> 5 & 0x3F, c & 0x1F
            rgb.append((r * 255 // 31, g * 255 // 63, b * 255 // 31))
    write_png(name, FRAME_W, FRAME_H, rgb)


# The rates, the mean over the good runs
def table(reports):
    mean = lambda f: sum(f(r) for r in reports) / len(reports)
    rows = [("Singular PIO", "4", mean(lambda r: r.pio[0]["write 1 DW"]), mean(lambda r: r.pio[0]["read 1 DW"])),
            ("Burst PIO", "128", mean(lambda r: r.pio[0]["write 32 DW"]), mean(lambda r: r.pio[0]["read 32 DW"]))]
    if all(len(r.dma) == 2 for r in reports):
        rows += [("DMA", str(r0["mps"]), mean(lambda r: r.dma[m]["write"]), mean(lambda r: r.dma[m]["read"]))
                 for m, r0 in enumerate(reports[0].dma)]
    out = ["%-14s %8s %14s %14s" % ("MB/s", "B a TLP", "write", "read")]
    for n, b, w, r in rows:
        fmt = "%-14s %8s %14.1f %14.1f" if w >= 100 else "%-14s %8s %14.2f %14.2f"
        out.append(fmt % (n, b, w, r))
    return "\n".join(out + ["PIO: the RC writes and reads the endpoint. DMA: the endpoint writes and reads",
                            "the RC's memory. MB/s: 10^6 bytes of data a second."])


def main():
    ap = argparse.ArgumentParser(
        description="openCologne-PCIE's endpoint against openPCIE's Artix-7 Root Complex: load, run, judge.")
    ap.add_argument("--rc-bit", help="the RC's bitstream; without it, the Artix-7 is not loaded")
    ap.add_argument("--ep-bit", help="the endpoint's bitstream; without it, the GateMate is not loaded")
    ap.add_argument("--loads", type=int, default=1, help="how many times to load the endpoint and test (1)")
    ap.add_argument("--rounds", type=int, default=100,
                    help="DMA rounds at each packet size; 100 take 0.6 s, 200000 about 20 minutes (100)")
    ap.add_argument("--out", help="folder for the log, the results and the picture (rc-interop.<time>)")
    ap.add_argument("--picture", action="store_true", help="save a frame from the RC's memory as frame.png")
    ap.add_argument("--ep-cable", default="dirtyJtag", help="openFPGALoader's cable (dirtyJtag)")
    ap.add_argument("--ep-freq", type=int, default=250000, help="... and its clock, Hz (250000)")
    ap.add_argument("--no-bar2", action="store_true", help="an endpoint without BAR2: PIO in BAR0 only")
    args = ap.parse_args()
    if args.loads < 1 or not 1 <= args.rounds < 1 << 24:
        ap.error("--loads from 1, --rounds from 1 to 16777215")
    for f in (args.rc_bit, args.ep_bit):
        if f and not os.path.isfile(f):
            raise SetupError("no such file: " + f)

    now = datetime.datetime.now()
    out = os.path.abspath(args.out or now.strftime("rc-interop.%Y-%m-%d.%H%M%S"))
    os.makedirs(out, exist_ok=True)
    vivado = find_tool("vivado", "VIVADO", ["C:/Xilinx/Vivado", "/tools/Xilinx/Vivado", "/opt/Xilinx/Vivado",
                                            os.path.expanduser("~/Xilinx/Vivado")])
    loader = find_tool("openFPGALoader", "OPENFPGALOADER", []) if args.ep_bit else None

    print("openCologne-PCIE endpoint, openPCIE Root Complex: interoperability test, " + now.strftime("%Y-%m-%d %H:%M"))
    rc, reports = Rc(vivado, out), []
    try:
        if args.rc_bit:
            print("RC: %s loaded into the %s" % (os.path.basename(args.rc_bit), rc.program(args.rc_bit)))
        if args.ep_bit:
            print("EP: %s" % os.path.basename(args.ep_bit))
        # the time a run may take: 10 s, and 6 s for each 250 rounds
        limit = 10 + args.rounds * 6 // 250
        for n in range(1, args.loads + 1):
            if args.ep_bit:
                load_ep(loader, args)
            r = rc.run(args.rounds, limit, not args.no_bar2)
            reports.append(r)
            what = ""
            if r.whole:
                what = ", %s at Gen%d x%d, %.1f GB by DMA in %.1f s" % (
                    r.ep_id, r.gen, r.width, 2 * sum(d["bytes"] for d in r.dma) / 1e9, r.seconds)
            print("%s %d of %d: %s%s" % ("load" if args.ep_bit else "run", n, args.loads,
                                         "FAIL" if r.why else "PASS", what))
            for y in r.why:
                print("    " + y)
        if args.picture:
            save_frame(rc, os.path.join(out, "frame.png"), 5)
            print("picture: " + os.path.join(out, "frame.png"))
    finally:
        rc.close()

    good = [r for r in reports if r.whole and r.pio]
    if good:
        print("\n" + table(good) + "\n")
        checked = sum(d["frames"] for r in good for d in r.dma)
        moved = 2 * sum(d["bytes"] for r in good for d in r.dma)
        print("data:  %.1f GB by DMA, %d frames checked pixel by pixel" % (moved / 1e9, checked))
        print("link:  " + ", ".join("%d %s" % (sum(r.link[i] for r in good), c) for i, c in enumerate(COUNTERS)))
        # no code error: a bound of the RC-to-EP BER, 3 / bits at 95 %, at 2.5 Gb/s
        if not sum(r.link[0] for r in good):
            bits = 2.5e9 * sum(d["clocks"] / r.khz / 1e3 for r in good for d in r.dma)
            print("       RC to EP: %.1e bits while the DMA ran, 0 errors: BER < %.0e (95 %%)" % (bits, 3 / bits))
    failed = sum(bool(r.why) for r in reports)
    with open(os.path.join(out, "results.json"), "w") as f:
        json.dump({"time": now.isoformat(timespec="seconds"), "rc_bit": args.rc_bit, "ep_bit": args.ep_bit,
                   "rounds": args.rounds, "runs": [r.as_dict() for r in reports]}, f, indent=1)
    print("\n%s: %d of %d" % ("FAIL" if failed else "PASS", len(reports) - failed, len(reports)))
    return 1 if failed else 0


if __name__ == "__main__":
    sys.stdout.reconfigure(line_buffering=True)
    try:
        sys.exit(main())
    except SetupError as e:
        print("rc-interop: %s" % e, file=sys.stderr)
        sys.exit(2)
    except KeyboardInterrupt:
        sys.exit(2)

# -----------------------------------------------------------------------------
# Project:     openCologne-PCIE
# Description: NLnet-sponsored open-source implementation
# Version:     1.0
# Date:        Dec 23, 2026
# -----------------------------------------------------------------------------
