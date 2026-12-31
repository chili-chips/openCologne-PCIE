# SPDX-FileCopyrightText: 2026 Chili.CHIPS
#
# SPDX-License-Identifier: BSD-3-Clause

# ==========================================================================
# openCologne-PCIE * NLnet-sponsored open-source implementation
# --------------------------------------------------------------------------
# Description:
#   Demos: the RC over JTAG, and the window
# ==========================================================================

import importlib.machinery
import importlib.util
import os
import queue
import socket
import struct
import subprocess
import tempfile
import threading
import time
from itertools import accumulate

HERE = os.path.dirname(os.path.abspath(__file__))
INTEROP = os.path.join(HERE, "rc-interop.py")
if not os.path.isfile(INTEROP):
    INTEROP = os.path.join(HERE, "..", "1.interop-test", "rc-interop.py")
_loader = importlib.machinery.SourceFileLoader("rc_interop", INTEROP)
interop = importlib.util.module_from_spec(importlib.util.spec_from_loader("rc_interop", _loader))
_loader.exec_module(interop)
SetupError, COUNTERS = interop.SetupError, interop.COUNTERS

EIO_ID, EIO_DATA, EIO_STATUS, EIO_ADDR, EIO_ARG = 0x8000, 0x8010, 0x8018, 0x8100, 0x8104
RC_RESET = 0x80000000
REPORT = 0x3F000
REP_STAGE, REP_CPU_KHZ, REP_LINK, REP_CNT_START, REP_PIC = 2, 4, 6, 11, 80
PIC_WORDS = 15
STAGE_PICTURE = 5
PIC_IDLE, PIC_GO = 0xF0000000, 0xF1000000
BY = {"dma": 0, "pio": 1, "burst": 2}
TAP_ID, TAP_ON = 0x5031, 0x8000
NOBODY = "nobody reads the GateMate: start ep-receive on the other PC first"
BUF = 8192
PART = 15 * BUF
SCANS = 4096


class Jtag:
    def __init__(self, xsdb, logdir):
        srv = socket.socket()
        srv.bind(("127.0.0.1", 0))
        srv.listen(1)
        srv.settimeout(1)
        self.log = open(os.path.join(logdir, "xsdb.log"), "wb")
        self.proc = subprocess.Popen([xsdb, os.path.join(HERE, "rc-loop.tcl"), str(srv.getsockname()[1])],
                                     cwd=logdir, stdin=subprocess.DEVNULL, stdout=self.log, stderr=subprocess.STDOUT)
        t0 = time.time()
        while True:
            try:
                self.sock = srv.accept()[0]
                break
            except socket.timeout:
                if self.proc.poll() is not None or time.time() - t0 > 60:
                    raise SetupError("xsdb did not start, see " + self.log.name)
        srv.close()
        self.sock.settimeout(60)
        self.sock.setsockopt(socket.IPPROTO_TCP, socket.TCP_NODELAY, 1)
        self.file = self.sock.makefile("rb")
        self._answer()

    def _answer(self):
        try:
            line = self.file.readline().decode(errors="replace").strip()
            if line.startswith("ok"):
                return self.file.read(int(line[3:]))
        except socket.timeout:
            line = "error no answer"
        why = line[6:] or "xsdb ended, see " + self.log.name
        if "no targets found" in why or "target list is empty" in why:
            why = "no Artix-7 on the JTAG cable: is the board powered, and the cable in?"
        raise SetupError(why)

    def program(self, bit):
        self.sock.sendall(("program {%s}\n" % os.path.abspath(bit).replace("\\", "/")).encode())
        self._answer()

    def clock(self, hz):
        self.sock.sendall(b"clock %d\n" % hz)
        return int(self._answer())

    def scan(self, data, capture):
        self.sock.sendall(b"scan %d %d\n" % (len(data) // 7, capture) + data)
        return self._answer()

    def close(self):
        try:
            self.sock.shutdown(socket.SHUT_WR)
            self.proc.wait(10)
        except (OSError, subprocess.TimeoutExpired):
            self.proc.kill()
        self.log.close()


def wr(addr, data):
    return struct.pack("<IHB", data, addr, 1)


def rd(addr):
    return struct.pack("<IHB", 0, addr, 0)


def rd_memory(off, n):
    return wr(EIO_ADDR, off) + b"".join(rd(EIO_DATA) + wr(EIO_ADDR, off + 4 * i) for i in range(1, n + 1))


def memory_of(out, at, n):
    return b"".join(out[7 * k:7 * k + 4] for k in range(at + 2, at + 2 * n + 1, 2))


class Rc:
    def __init__(self, jtag):
        self.jtag = jtag
        self.src = bytearray(PART)
        self.known = 0
        self.retries = 0
        self.tap = None

    def write(self, addr, data):
        self.jtag.scan(wr(addr, data), 0)

    def read(self, addr):
        return struct.unpack_from("<I", self.jtag.scan(rd(addr) * 2, 1), 7)[0]

    def memory(self, off, n):
        return memory_of(self.jtag.scan(rd_memory(off, n), 1), 0, n)

    def words(self, off, n):
        return struct.unpack("<%dI" % n, self.memory(off, n))

    def start(self):
        if self.read(EIO_ID) & 0xFFFF != 0x494F:
            raise SetupError("no openPCIE interop build in the Artix-7: load it, --rc-bit")
        self.write(EIO_ARG, PIC_IDLE)
        self.write(EIO_ADDR, RC_RESET | REPORT)
        time.sleep(0.1)
        self.write(EIO_ADDR, REPORT)
        t0 = time.time()
        time.sleep(0.2)
        while True:
            w = self.words(REPORT, 14)
            if w[REP_STAGE] == STAGE_PICTURE:
                break
            if time.time() - t0 > 5:
                st = self.read(EIO_STATUS)
                if w[REP_STAGE]:
                    raise SetupError("the RC's firmware has no picture mode: load a newer build, --rc-bit")
                raise SetupError("no PCIe link to the GateMate (LTSSM state %02x, link %s): is it loaded?"
                                 % (st & 0x3F, "up" if st & 0x40 else "down"))
            time.sleep(0.1)
        self.khz = w[REP_CPU_KHZ]
        self.link = "Gen%d x%d" % (w[REP_LINK] >> 16 & 0xF, w[REP_LINK] >> 20 & 0x3F)
        self.cnt0 = interop.Report._counters(w[REP_CNT_START:REP_CNT_START + 3])
        self.seq = 0

    def _put(self, data):
        bufs = (len(data) + BUF - 1) // BUF
        end = len(data) + len(data) % 2
        if self.known < bufs * BUF:
            end = bufs * BUF
            self.known = end
        self.src[:end] = data + bytes(end - len(data))
        return struct.unpack("<%dH" % (end // 2), self.src[:end]), bufs

    def _go(self, bufs, by="dma"):
        self.seq = self.seq % 255 + 1
        return wr(EIO_ARG, struct.unpack_from("<H", self.src)[0]) + wr(EIO_ARG, PIC_GO | BY[by] << 13 | bufs << 8 | self.seq)

    def _done(self, r=None):
        t0 = time.time()
        while r is None or r[0] != self.seq:
            if time.time() - t0 > 12:
                raise SetupError("the RC does not answer: did the link go down?")
            r = self.words(REPORT + 4 * REP_PIC, PIC_WORDS)
        return r

    def _arrived(self, r, bufs):
        w = struct.unpack("<%dI" % (bufs * BUF // 4), self.src[:bufs * BUF])
        if (r[3], r[4]) == (sum(w) & 0xFFFFFFFF, sum(accumulate(w)) & 0xFFFFFFFF):
            return True
        self.known = 0
        self.retries += 1
        return False

    def _check(self, r, bufs, by="dma"):
        n = bufs * BUF // 4 if by == "dma" else 0
        if by != "dma" and r[14] != BY[by] + 1:
            raise SetupError("the RC's firmware only knows DMA: load a newer build, --rc-bit")
        self.tap = r[13] if r[14] else None
        if r[1]:
            raise SetupError({1: "the bytes did not come back from the endpoint in time",
                              2: "no DMA in the endpoint (PLUS_DMA)",
                              4: NOBODY,
                              8: "the endpoint did not take every word"}.get(r[1], "error %x" % r[1]))
        if r[6] != n or r[7] != n or r[8] or r[9]:
            raise SetupError("%d of %d words read, %d written, %x stray requests, %d bus errors"
                             % (r[6], n, r[7], r[8], r[9]))
        now = interop.Report._counters(r[10:13])
        return r[5] / self.khz / 1e3, [(e - s) & 0xFFFF for e, s in zip(now, self.cnt0)]

    def push(self, data, sent=lambda n: None, by="dma"):
        for _ in range(3):
            hw, bufs = self._put(data)
            for a in range(0, len(hw), SCANS):
                self.jtag.scan(b"".join(wr(EIO_ARG, i << 16 | hw[i]) for i in range(a, min(a + SCANS, len(hw)))), 0)
                sent(min(2 * (a + SCANS), len(data)))
            self.jtag.scan(self._go(bufs, by), 0)
            r = self._done()
            if self._arrived(r, bufs):
                return self._check(r, bufs, by)
        raise SetupError("JTAG does not get the bytes into the RC")


def link_text(link):
    return ", ".join("%d %s" % (n, c) for n, c in zip(link, COUNTERS) if n) or "no link errors"


def add_options(ap):
    ap.add_argument("--rc-bit", help="the RC's bitstream; without it, the Artix-7 is not loaded")
    ap.add_argument("--tck", type=int, metavar="HZ", help="the Artix-7 cable's clock, up to 20000000 (the cable's own)")


def box_of(ap, size):
    try:
        box = tuple(int(x) for x in size.split("x"))
        if len(box) == 2 and all(16 <= x <= 2048 for x in box):
            return box
    except ValueError:
        pass
    ap.error("--size as 480x360, 16 to 2048 each")


class Boards:
    def __init__(self, args):
        if args.rc_bit and not os.path.isfile(args.rc_bit):
            raise SetupError("no such file: " + args.rc_bit)
        self.args, self.jtag = args, None

    def __enter__(self):
        return self

    def __exit__(self, *exc):
        if self.jtag:
            self.jtag.close()

    def connect(self, say=print):
        args = self.args
        xsdb = interop.find_tool("xsdb", "XSDB", ["C:/Xilinx/Vivado", "/tools/Xilinx/Vivado", "/opt/Xilinx/Vivado",
                                                  os.path.expanduser("~/Xilinx/Vivado")])
        self.jtag = Jtag(xsdb, tempfile.mkdtemp(prefix="rc-loop."))
        if args.rc_bit:
            say("Loading the Artix-7...")
            self.jtag.program(args.rc_bit)
        if args.tck:
            self.jtag.clock(args.tck)
        say("Bringing the PCIe link up...")
        rc = Rc(self.jtag)
        rc.start()
        return rc


BG, PANEL, LINE, INK, DIM = "#12161c", "#1b212a", "#2e3846", "#eef2f6", "#8b98a8"
ACCENT, GOOD, BAD = "#f2a33a", "#4cc38a", "#ff6b5e"


def blit(canvas, parts):
    import ctypes
    from PIL import ImageWin
    user32 = ctypes.WinDLL("user32")
    user32.GetDC.argtypes, user32.GetDC.restype = [ctypes.c_void_p], ctypes.c_ssize_t
    user32.ReleaseDC.argtypes = [ctypes.c_void_p, ctypes.c_void_p]
    window = canvas.winfo_id()
    dc = user32.GetDC(window)
    try:
        for img, box in parts:
            ImageWin.Dib(img).draw(dc, box)
    finally:
        user32.ReleaseDC(window, dc)


class Window:
    hops = ()
    wide = 640
    full = False

    def __init__(self, connect, box, title, left):
        import tkinter as tk
        self.tk = tk
        if os.name == "nt":
            import ctypes
            try:
                ctypes.windll.shcore.SetProcessDpiAwareness(1)
            except (AttributeError, OSError):
                pass
        self.root = r = tk.Tk()
        r.title(title)
        r.configure(bg=BG)
        r.resizable(self.full, self.full)
        self.connect, self.box, self.rc, self.busy = connect, box, None, True
        self.q = queue.Queue()
        w, h = r.winfo_screenwidth(), r.winfo_screenheight()
        self.k = k = 0.7 * min(w / 1640, h / 900) if self.full else min(1.0, w / 1640, h / 900)
        self.view = (round(self.wide * k), round(self.wide * k * box[1] / box[0]))

        tk.Label(r, text=title + ":  openPCIE  \u2194  openCologne-PCIE", bg=BG, fg=INK,
                 font=self.font(28, True)).grid(row=0, column=0, columnspan=3, pady=(round(22 * k), round(14 * k)))
        self.left = self._panel(0, left)
        mid = tk.Frame(r, bg=BG)
        if self.full:
            r.grid_rowconfigure(1, weight=1)
            r.grid_columnconfigure(0, weight=1)
            r.geometry("%dx%d+%d+%d" % (w * 3 // 4, h * 3 // 4, w // 8, h // 8))
            r.attributes("-fullscreen", True)
            r.bind("<Escape>", lambda e: r.attributes("-fullscreen", False))
            r.bind("<F11>", lambda e: r.attributes("-fullscreen", not r.attributes("-fullscreen")))
            mid.place(relx=1, rely=1, x=-round(20 * k), y=-round(6 * k), anchor="se")
        else:
            mid.grid(row=1, column=1, padx=round(10 * k))
        self.buttons(mid)
        self.path = tk.Canvas(r, bg=BG, highlightthickness=0, width=round(1500 * k), height=round(92 * k))
        self.path.grid(row=2, column=0, columnspan=3, pady=(round(18 * k), 0))
        self.status = tk.Label(r, bg=BG, fg=DIM, font=self.font(20, True))
        self.status.grid(row=3, column=0, columnspan=3, pady=(round(10 * k), round(20 * k)))
        self.show_path(())
        self.enable(False)
        self.say("Connecting to the boards...")
        r.protocol("WM_DELETE_WINDOW", self.quit)
        self.run(self._connect)
        r.after(15, self.poll)

    def font(self, size, bold=False):
        return "Segoe UI", -round(size * self.k), "bold" if bold else "normal"

    def _panel(self, col, title):
        tk, k = self.tk, self.k
        f = tk.Frame(self.root, bg=BG)
        if self.full:
            f.grid(row=1, column=0, columnspan=3, sticky="nsew")
        else:
            f.grid(row=1, column=col, padx=round(26 * k))
            tk.Label(f, text=title, bg=BG, fg=DIM, font=self.font(20)).pack(pady=(0, round(8 * k)))
        c = tk.Canvas(f, width=self.view[0], height=self.view[1], bg=PANEL, highlightthickness=1,
                      highlightbackground=LINE)
        c.bar = tk.Canvas(f, width=self.view[0], height=round(6 * k), bg=PANEL, highlightthickness=0)
        c.img, c.done, c.stale = None, (0, ACCENT), False
        if self.full:
            c.bar.pack(side="bottom", fill="x", pady=(round(8 * k), 0))
            c.pack(fill="both", expand=True)
            c.bind("<Configure>", lambda e: self._resized(c, e))
            c.bind("<Expose>", lambda e: setattr(c, "stale", True))
        else:
            c.pack()
            c.bar.pack(pady=(round(8 * k), 0))
        return c

    def _resized(self, canvas, e):
        self.view = max(1, e.width - 2), max(1, e.height - 2)
        if canvas.img:
            self.draw(canvas, canvas.img)
        self.bar(canvas, *canvas.done)

    def button(self, parent, text, cmd, main=False):
        k = self.k
        b = self.tk.Button(parent, text=text, command=cmd, bg=ACCENT if main else LINE, fg="#1a1205" if main else INK,
                           activebackground=ACCENT if main else LINE, activeforeground="#1a1205" if main else INK,
                           disabledforeground=DIM, relief="flat", bd=0, cursor="hand2",
                           font=self.font(26 if main else 17, main), padx=round(22 * k), pady=round(12 * k))
        b.pack(fill="x", pady=(0, round(14 * k)))
        return b

    def draw(self, canvas, img):
        from PIL import Image, ImageTk
        canvas.img = img
        s = min(self.view[0] / img.width, self.view[1] / img.height)
        size = max(1, round(img.width * s)), max(1, round(img.height * s))
        view = img.resize(size, Image.BICUBIC)
        canvas.photo = ImageTk.PhotoImage(view, master=canvas)
        canvas.delete("all")
        canvas.create_image((self.view[0] - size[0]) // 2 + 1, (self.view[1] - size[1]) // 2 + 1,
                            image=canvas.photo, anchor="nw")

    def draw_now(self, canvas, img):
        canvas.img = img
        if os.name != "nt":
            self.draw(canvas, img)
            return
        from PIL import Image
        s = min(self.view[0] / img.width, self.view[1] / img.height)
        w, h = round(img.width * s), round(img.height * s)
        if img.width < w:
            img = img.resize((min(w, 2 * img.width), min(h, 2 * img.height)), Image.BILINEAR)
        if canvas.find_all():
            canvas.delete("all")
            canvas.update_idletasks()
        x, y = (self.view[0] - w) // 2 + 1, (self.view[1] - h) // 2 + 1
        blit(canvas, [(img, (x, y, x + w, y + h))])

    def draw_boxes(self, canvas, img, boxes):
        canvas.img = img
        if os.name != "nt":
            self.draw(canvas, img)
            return
        if canvas.stale or canvas.find_all():
            canvas.delete("all")
            canvas.update_idletasks()
            canvas.stale, boxes = False, [(0, 0) + img.size]
        x, y = (self.view[0] - img.width) // 2 + 1, (self.view[1] - img.height) // 2 + 1
        parts = []
        for a, b, c, d in boxes:
            a, b, c, d = max(0, a), max(0, b), min(img.width, c), min(img.height, d)
            if a < c and b < d:
                parts.append((img.crop((a, b, c, d)), (x + a, y + b, x + c, y + d)))
        blit(canvas, parts)

    def bar(self, canvas, part, color=ACCENT):
        canvas.done = part, color
        canvas.bar.delete("all")
        canvas.bar.create_rectangle(0, 0, round(self.view[0] * part), 99, fill=color, width=0)

    def show_path(self, on, color=ACCENT):
        c, k = self.path, self.k
        c.delete("all")
        n = len(self.hops) // 2
        bw, lw, h = 176 * k, 141 * k, 62 * k
        x, y = (1500 * k - (n + 1) * bw - n * lw) / 2, 46 * k
        for i, name in enumerate(self.hops):
            lit = i in on
            if i % 2 == 0:
                c.create_rectangle(x, y - h / 2, x + bw, y + h / 2, fill=PANEL, outline=color if lit else LINE,
                                   width=2 if lit else 1)
                c.create_text(x + bw / 2, y, text=name, fill=INK if lit else DIM, font=self.font(17, True),
                              justify="center")
                x += bw
            else:
                c.create_line(x + 8 * k, y, x + lw - 8 * k, y, fill=color if lit else LINE, width=3 * k, arrow="last")
                c.create_text(x + lw / 2, y - 16 * k, text=name, fill=color if lit else DIM, font=self.font(16, True))
                x += lw

    def say(self, text, color=DIM):
        self.status.configure(text=text, fg=color)

    def run(self, job):
        def body():
            try:
                job()
            except SetupError as e:
                self.ui(self.failed, str(e))
            except Exception as e:
                self.ui(self.failed, "%s: %s" % (type(e).__name__, e))
        threading.Thread(target=body, daemon=True).start()

    def ui(self, what, *args):
        self.q.put((what, args))

    def poll(self):
        try:
            while True:
                what, args = self.q.get_nowait()
                what(*args)
        except queue.Empty:
            pass
        self.root.after(15, self.poll)

    def failed(self, why):
        self.say(why, BAD)
        self.enable(True)

    def _connect(self):
        rc = self.connect(lambda text: self.ui(self.say, text))
        self.ui(self._connected, rc)

    def _connected(self, rc):
        self.rc = rc
        self.say("Ready. PCIe link up, %s" % rc.link)
        self.enable(True)

    def quit(self):
        self.root.destroy()

# -----------------------------------------------------------------------------
# Project:     openCologne-PCIE
# Description: NLnet-sponsored open-source implementation
# Version:     1.0
# Date:        Dec 25, 2026
# -----------------------------------------------------------------------------
