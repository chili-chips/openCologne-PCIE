# SPDX-FileCopyrightText: 2026 Chili.CHIPS
#
# SPDX-License-Identifier: BSD-3-Clause

# ==========================================================================
# openCologne-PCIE * NLnet-sponsored open-source implementation
# --------------------------------------------------------------------------
# Description:
#   Demos: the EP over SPI, through the Pico
# ==========================================================================

import os
import struct
import time
import zlib

import live

MAGIC = b"oCP-pic1"
HEAD = struct.Struct("<8sIIIIII")
BUF = 8192

FRAME = 512
KEY = bytes.fromhex("4F435031")
TAP_ID = 0x5031
VID, PID, EP_OUT, EP_IN = 0x1209, 0xC0CA, 0x01, 0x82
TCK, TDI, TMS = 0x02, 0x04, 0x10
CMD_FREQ, CMD_XFER, CMD_SETSIG, CMD_INFO = 2, 3, 4, 1
LONG = 0x40
XFER = 62


class TapError(Exception):
    pass


def packet(number, data, at, part):
    h = struct.pack("<8sIIIII", MAGIC, number, len(data), at, len(part), zlib.crc32(part))
    p = h + struct.pack("<I", zlib.crc32(h)) + part
    return p + bytes(-len(p) % BUF)


def packets(number, data, bufs):
    n = bufs * BUF - HEAD.size
    return [packet(number, data, a, data[a:a + n]) for a in range(0, max(1, len(data)), n)]


class Parser:
    def __init__(self):
        self.buf = bytearray()
        self.number = None
        self.data = bytearray()
        self.have = {}
        self.bad = 0
        self.live = []

    def part(self):
        return sum(self.have.values()), len(self.data)

    def feed(self, piece):
        self.buf += piece
        done = []
        while True:
            found = [at for at in (self.buf.find(MAGIC), self.buf.find(live.MAGIC)) if at >= 0]
            if not found:
                del self.buf[:max(0, len(self.buf) - len(MAGIC) + 1)]
                return done
            del self.buf[:min(found)]
            if self.buf.startswith(live.MAGIC):
                got = live.take(self.buf)
                if got is None:
                    return done
                if got:
                    self.live.append(got[0])
                else:
                    self.bad += 1
                del self.buf[:got[1] if got else len(MAGIC)]
                continue
            if len(self.buf) < HEAD.size:
                return done
            _, number, size, pos, n, crc, hcrc = HEAD.unpack_from(self.buf)
            if zlib.crc32(self.buf[:HEAD.size - 4]) != hcrc or pos + n > size:
                del self.buf[:len(MAGIC)]
                continue
            if len(self.buf) < HEAD.size + n:
                return done
            part = bytes(self.buf[HEAD.size:HEAD.size + n])
            if zlib.crc32(part) != crc:
                self.bad += 1
                del self.buf[:len(MAGIC)]
                continue
            del self.buf[:HEAD.size + n]
            if number != self.number or size != len(self.data):
                self.number, self.data, self.have = number, bytearray(size), {}
            self.data[pos:pos + n] = part
            self.have[pos] = n
            if sum(self.have.values()) == size:
                done.append((number, bytes(self.data)))
                self.number = None


def _backend():
    import usb.backend.libusb1 as b
    for d in (os.environ.get("LIBUSB_DIR"), os.path.dirname(os.environ.get("OPENFPGALOADER") or "")):
        dll = os.path.join(d or "", "libusb-1.0.dll")
        if d and os.path.isfile(dll):
            os.add_dll_directory(d)
            return b.get_backend(find_library=lambda x: dll)
    return None


class Probe:
    def __init__(self, khz=1000, ahead=1):
        try:
            import usb.core
            import usb.util
        except ImportError:
            raise TapError("Python's pyusb is missing: pip install pyusb")
        self.usb = usb
        try:
            self.dev = usb.core.find(idVendor=VID, idProduct=PID, backend=_backend())
        except usb.core.NoBackendError:
            raise TapError("no libusb: set LIBUSB_DIR to the folder of libusb-1.0.dll")
        if self.dev is None:
            raise TapError("no DirtyJTAG probe on USB: is the Pico's cable in?")
        self.ahead = ahead
        self._call(usb.util.claim_interface, self.dev, 0)
        self.drain()
        self.dev.write(EP_OUT, bytes((CMD_FREQ, khz >> 8, khz & 0xFF, 0)))
        self.start()

    def _call(self, what, *args):
        try:
            return what(*args)
        except self.usb.core.USBError as e:
            raise TapError("the DirtyJTAG probe: %s" % e)

    def drain(self):
        while True:
            try:
                self.dev.read(EP_IN, 64, 30)
            except self.usb.core.USBError:
                return

    def start(self):
        lines = TCK | TDI | TMS
        self._call(self.dev.write, EP_OUT, bytes((CMD_SETSIG, lines, TMS)) * 6 + bytes((CMD_SETSIG, lines, 0, 0)))

    def xfer(self, out):
        got = bytearray()
        sent = []
        at = 0
        while len(got) < len(out):
            while at < len(out) and len(sent) < self.ahead:
                p = out[at:at + XFER]
                bits = 8 * len(p)
                head = bytes((CMD_XFER | LONG, bits - 256)) if bits > 255 else bytes((CMD_XFER, bits))
                self._call(self.dev.write, EP_OUT, head + p)
                sent.append(len(p))
                at += len(p)
            n = sent.pop(0)
            r = b""
            while len(r) < n:
                r += bytes(self._call(self.dev.read, EP_IN, 64, 1000))
            if len(r) != n:
                raise TapError("the DirtyJTAG probe answered %d bytes, not %d" % (len(r), n))
            got += r
        return bytes(got)

    def close(self):
        try:
            self.start()
        except TapError:
            pass
        self.usb.util.dispose_resources(self.dev)


class Tap:
    def __init__(self, probe):
        self.probe = probe
        self.link = False
        self.bytes = 0

    def read(self):
        p = self.probe
        p.start()
        ident, level, taken = struct.unpack(">HHI", p.xfer(KEY + bytes(8))[4:])
        if ident != TAP_ID:
            return None
        self.link, level = bool(level >> 15), level & 0x7FFF
        self.bytes = 8 * taken
        return p.xfer(bytes(8 * min(level, FRAME))) if level else b""

    def there(self):
        return any(self.read() is not None or time.sleep(0.05) for _ in range(3))

# -----------------------------------------------------------------------------
# Project:     openCologne-PCIE
# Description: NLnet-sponsored open-source implementation
# Version:     1.0
# Date:        Dec 25, 2026
# -----------------------------------------------------------------------------
