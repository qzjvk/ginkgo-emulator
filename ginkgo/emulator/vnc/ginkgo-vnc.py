#!/usr/bin/env python3
"""Standalone VNC server for the QEMU ginkgo Android emulator.

Serves the raw RGB565 frame stream written by the guest `ginkgo-fbstream`
helper (via a dedicated virtio-blk disk) to any standard VNC client, including
phone VNC apps. Touch/pointer and basic key events are forwarded back to the
guest through a second raw virtio-blk disk (guest helper runs `input ...`).

If no live frame has arrived yet, an existing PNG screenshot is served as a
placeholder so the phone shows something immediately. No VNC authentication:
run it only on a trusted LAN (bind address/port configurable).
"""
from __future__ import annotations

import argparse
import os
import select
import socket
import socketserver
import struct
import sys
import threading
import time
import zlib
from pathlib import Path

FB_HDR_SZ = 4096
FB_SLOT_SZ = 2 * 1024 * 1024
FB_MAGIC = b"GKF1"
IN_MAGIC = b"GKI1"

KEY_BACK = 0xFF08
KEY_ESC = 0xFF1B
KEY_HOME = 0xFF50
KEY_RETURN = 0xFF0D
KEY_LEFT = 0xFF51
KEY_UP = 0xFF52
KEY_RIGHT = 0xFF53
KEY_DOWN = 0xFF54


def load_png_rgb565(path: Path) -> tuple[bytes, bytes | None, int, int]:
    data = path.read_bytes()
    if data[:8] != b"\x89PNG\r\n\x1a\n":
        raise ValueError("not a PNG")
    pos = 8
    w = h = None
    idat = bytearray()
    while pos + 8 <= len(data):
        n = struct.unpack(">I", data[pos:pos + 4])[0]
        typ = data[pos + 4:pos + 8]
        chunk = data[pos + 8:pos + 8 + n]
        pos += 12 + n
        if typ == b"IHDR":
            w, h, bd, ct, comp, flt, inter = struct.unpack(">IIBBBBB", chunk)
            if bd != 8 or ct != 6 or inter != 0:
                raise ValueError(f"unsupported PNG format bd={bd} ct={ct} inter={inter}")
        elif typ == b"IDAT":
            idat += chunk
        elif typ == b"IEND":
            break
    if not w or not h:
        raise ValueError("missing IHDR")
    raw = zlib.decompress(bytes(idat))
    bpp = 4
    stride = w * bpp
    if len(raw) < h * (stride + 1):
        raise ValueError("truncated PNG data")
    rows = bytearray(h * stride)
    prev = bytearray(stride)
    p = 0
    for y in range(h):
        f = raw[p]
        p += 1
        cur = bytearray(raw[p:p + stride])
        p += stride
        if f == 1:
            for i in range(bpp, stride):
                cur[i] = (cur[i] + cur[i - bpp]) & 255
        elif f == 2:
            for i in range(stride):
                cur[i] = (cur[i] + prev[i]) & 255
        elif f == 3:
            for i in range(stride):
                a = cur[i - bpp] if i >= bpp else 0
                cur[i] = (cur[i] + ((a + prev[i]) >> 1)) & 255
        elif f == 4:
            for i in range(stride):
                a = cur[i - bpp] if i >= bpp else 0
                b = prev[i]
                c = prev[i - bpp] if i >= bpp else 0
                pa = abs(b - c)
                pb = abs(a - c)
                pc = abs(a + b - 2 * c)
                pr = a if (pa <= pb and pa <= pc) else (b if pb <= pc else c)
                cur[i] = (cur[i] + pr) & 255
        elif f != 0:
            raise ValueError(f"unsupported PNG filter {f}")
        rows[y * stride:(y + 1) * stride] = cur
        prev = cur
    rgb565 = bytearray(w * h * 2)
    o = 0
    for i in range(0, len(rows), 4):
        r = rows[i]
        g = rows[i + 1]
        b = rows[i + 2]
        v = ((r >> 3) << 11) | ((g >> 2) << 5) | (b >> 3)
        rgb565[o] = v & 0xFF
        rgb565[o + 1] = (v >> 8) & 0xFF
        o += 2
    return bytes(rgb565), None, w, h


def scale_rgb565(src: bytes, sw: int, sh: int, dw: int, dh: int) -> bytes:
    """Nearest-neighbour RGB565 scale (cheap, runs only on frame arrival)."""
    if (sw, sh) == (dw, dh):
        return src
    out = bytearray(dw * dh * 2)
    xmap = [(x * sw) // dw for x in range(dw)]
    for y in range(dh):
        sy = (y * sh) // dh
        srow = sy * sw * 2
        drow = y * dw * 2
        for x, sx in enumerate(xmap):
            si = srow + sx * 2
            di = drow + x * 2
            out[di] = src[si]
            out[di + 1] = src[si + 1]
    return bytes(out)


class FrameSource:
    """Thread-safe holder of the latest RGB565 frame, polled from fb.raw."""

    def __init__(self, fb_path: Path, initial_png: Path | None, width: int = 360,
                 height: int = 640, log=print):
        self.fb_path = fb_path
        self.log = log
        self.lock = threading.Lock()
        self.width = width
        self.height = height
        self.rgb565 = bytes(width * height * 2)
        self.version = 0
        self.last_guest_seq = 0
        self.is_live = False
        self.stop = threading.Event()
        if initial_png and initial_png.is_file():
            try:
                rgb, _, iw, ih = load_png_rgb565(initial_png)
                rgb = scale_rgb565(rgb, iw, ih, width, height)
                with self.lock:
                    self.rgb565 = rgb
                    self.version = 1
                self.log(f"[vnc] placeholder frame: {initial_png} ({iw}x{ih} -> {width}x{height})")
            except Exception as e:
                self.log(f"[vnc] placeholder load failed: {e}")
        self.fb_fd: int | None = None
        self.thread = threading.Thread(target=self._poll, name="frame-poller", daemon=True)
        self.thread.start()

    def _open_fb(self) -> bool:
        if self.fb_fd is not None:
            return True
        try:
            self.fb_fd = os.open(self.fb_path, os.O_RDONLY)
            return True
        except OSError:
            return False

    def _poll(self):
        while not self.stop.is_set():
            try:
                if self._open_fb():
                    hdr = os.pread(self.fb_fd, 4096, 0)
                    if len(hdr) >= 32 and hdr[:4] == FB_MAGIC:
                        magic, ver, seq, w, h, fmt, length, slot = struct.unpack_from("<4sIIIIIII", hdr, 0)
                        if (seq and seq != self.last_guest_seq and fmt == 1
                                and 0 < w <= 2048 and 0 < h <= 4096
                                and length == w * h * 2 and length <= FB_SLOT_SZ
                                and slot in (0, 1)):
                            payload = os.pread(self.fb_fd, length, FB_HDR_SZ + slot * FB_SLOT_SZ)
                            if len(payload) == length:
                                if (w, h) != (self.width, self.height):
                                    payload = scale_rgb565(payload, w, h, self.width, self.height)
                                with self.lock:
                                    self.rgb565 = payload
                                    self.version += 1
                                    self.last_guest_seq = seq
                                    self.is_live = True
                                self.log(f"[vnc] live frame seq={seq} {w}x{h} -> {self.width}x{self.height} {len(payload)}B")
            except Exception as e:
                self.log(f"[vnc] frame poll error: {e}")
            self.stop.wait(0.25)

    def snapshot(self):
        with self.lock:
            return self.rgb565, self.width, self.height, self.version


class InputWriter:
    def __init__(self, in_path: Path, log=print):
        self.path = in_path
        self.log = log
        self.lock = threading.Lock()
        self.seq = 0

    def send(self, typ: int, a: int = 0, b: int = 0, c: int = 0, d: int = 0):
        with self.lock:
            try:
                self.seq += 1
                buf = bytearray(4096)
                struct.pack_into("<4sIIiiii", buf, 0, IN_MAGIC, self.seq, typ, a, b, c, d)
                fd = os.open(self.path, os.O_RDWR | os.O_CREAT, 0o644)
                try:
                    os.pwrite(fd, buf, 0)
                finally:
                    os.close(fd)
                self.log(f"[vnc] input seq={self.seq} type={typ} args=({a},{b},{c},{d})")
            except Exception as e:
                self.log(f"[vnc] input write error: {e}")


def recv_exact(sock: socket.socket, n: int) -> bytes:
    buf = bytearray()
    while len(buf) < n:
        chunk = sock.recv(n - len(buf))
        if not chunk:
            raise EOFError
        buf += chunk
    return bytes(buf)


class PixelFormat:
    def __init__(self, raw: bytes | None = None):
        if raw is None:
            raw = struct.pack(">BBBBHHHBBBxxx", 32, 24, 0, 1, 255, 255, 255, 16, 8, 0)
        self.raw = raw
        self.bpp, self.depth, self.big_endian, self.true_colour = struct.unpack_from(">BBBB", raw, 0)
        self.rmax, self.gmax, self.bmax = struct.unpack_from(">HHH", raw, 4)
        self.rshift, self.gshift, self.bshift = struct.unpack_from(">BBB", raw, 10)

    def pack(self, rgb565: bytes, w: int, h: int) -> bytes:
        if not self.true_colour:
            raise ValueError("only true-colour clients are supported")
        bpp = self.bpp
        out = bytearray(w * h * (bpp // 8))
        rmax, gmax, bmax = self.rmax, self.gmax, self.bmax
        rs, gs, bs = self.rshift, self.gshift, self.bshift
        rt = [(((i * rmax + 15) // 31) << rs) for i in range(32)]
        gt = [(((i * gmax + 31) // 63) << gs) for i in range(64)]
        bt = [(((i * bmax + 15) // 31) << bs) for i in range(32)]
        if bpp == 32:
            order = "big" if self.big_endian else "little"
            o = 0
            for i in range(0, len(rgb565), 2):
                v = rgb565[i] | (rgb565[i + 1] << 8)
                px = rt[v >> 11] | gt[(v >> 5) & 63] | bt[v & 31]
                out[o:o + 4] = px.to_bytes(4, order)
                o += 4
        elif bpp == 16:
            order = "big" if self.big_endian else "little"
            o = 0
            for i in range(0, len(rgb565), 2):
                v = rgb565[i] | (rgb565[i + 1] << 8)
                px = rt[v >> 11] | gt[(v >> 5) & 63] | bt[v & 31]
                out[o:o + 2] = (px & 0xFFFF).to_bytes(2, order)
                o += 2
        else:
            raise ValueError(f"unsupported client bpp={bpp}")
        return bytes(out)


class VNCHandler(socketserver.BaseRequestHandler):
    def handle(self):
        sock = self.request
        source: FrameSource = self.server.source
        inp: InputWriter = self.server.inp
        try:
            sock.sendall(b"RFB 003.008\n")
            ver = recv_exact(sock, 12)
            minor = int(ver[8:11]) if ver[4:7] == b"003" else 3
            if minor >= 8:
                sock.sendall(b"\x01\x01")  # one security type: None (1)
                chosen = recv_exact(sock, 1)[0]
                if chosen != 1:
                    return
                sock.sendall(struct.pack(">I", 0))  # SecurityResult OK
            else:
                sock.sendall(struct.pack(">I", 1))  # security type None
            recv_exact(sock, 1)  # ClientInit shared
            rgb, w, h, ver = source.snapshot()
            pf = PixelFormat()
            name = b"ginkgo Android (QEMU)"
            sock.sendall(struct.pack(">HH", w, h) + pf.raw + struct.pack(">I", len(name)) + name)
            self.server.log(f"[vnc] client connected {self.client_address} (rfb 3.{minor})")
            pending = None
            last_sent = -1
            down_pos = None
            down_time = 0.0
            sock.settimeout(0.15)

            def read_rest(n: int, timeout: float = 2.0) -> bytes:
                old = sock.gettimeout()
                sock.settimeout(timeout)
                try:
                    return recv_exact(sock, n)
                finally:
                    sock.settimeout(old)

            def send_all(data: bytes):
                old = sock.gettimeout()
                sock.settimeout(30.0)
                try:
                    sock.sendall(data)
                finally:
                    sock.settimeout(old)

            while not source.stop.is_set():
                try:
                    mtype = recv_exact(sock, 1)[0]
                except socket.timeout:
                    mtype = None
                if mtype is not None:
                        if mtype == 0:  # SetPixelFormat
                            _pad = read_rest(3)
                            pf = PixelFormat(read_rest(16))
                        elif mtype == 2:  # SetEncodings
                            _pad = read_rest(1)
                            n = struct.unpack(">H", read_rest(2))[0]
                            if n:
                                read_rest(4 * n)
                        elif mtype == 3:  # FramebufferUpdateRequest
                            inc = read_rest(1)[0]
                            x, y, rw, rh = struct.unpack(">HHHH", read_rest(8))
                            pending = (inc, x, y, rw, rh)
                        elif mtype == 4:  # KeyEvent
                            down = read_rest(1)[0]
                            read_rest(2)
                            keysym = struct.unpack(">I", read_rest(4))[0]
                            if down:
                                keymap = {
                                    KEY_BACK: 4, KEY_ESC: 4, KEY_HOME: 3, KEY_RETURN: 66,
                                    KEY_LEFT: 21, KEY_UP: 19, KEY_RIGHT: 22, KEY_DOWN: 20,
                                }
                                code = keymap.get(keysym)
                                if code:
                                    inp.send(3, code, 0, 0, 0)
                        elif mtype == 5:  # PointerEvent
                            mask = read_rest(1)[0]
                            x, y = struct.unpack(">HH", read_rest(4))
                            if mask & 1:
                                if down_pos is None:
                                    down_pos = (x, y)
                                    down_time = time.time()
                            elif down_pos is not None:
                                x0, y0 = down_pos
                                dt = time.time() - down_time
                                down_pos = None
                                dist = abs(x - x0) + abs(y - y0)
                                if dist >= 12 or dt > 0.8:
                                    inp.send(2, x0, y0, x, y)
                                else:
                                    inp.send(1, x, y, 0, 0)
                        elif mtype == 6:  # ClientCutText
                            read_rest(3)
                            ln = struct.unpack(">I", read_rest(4))[0]
                            if ln:
                                read_rest(ln)
                # Flush a pending update if needed/new frame available.
                if pending is not None:
                    inc, x, y, rw, rh = pending
                    rgb, w, h, ver = source.snapshot()
                    if ver != last_sent or not inc:
                        x = max(0, min(x, w))
                        y = max(0, min(y, h))
                        rw = max(1, min(rw, w - x))
                        rh = max(1, min(rh, h - y))
                        if x == 0 and y == 0 and rw == w and rh == h:
                            crop = rgb
                        else:
                            crop = bytearray(rw * rh * 2)
                            for row in range(rh):
                                src = ((y + row) * w + x) * 2
                                crop[row * rw * 2:(row + 1) * rw * 2] = rgb[src:src + rw * 2]
                            crop = bytes(crop)
                        packed = pf.pack(crop, rw, rh)
                        hdr = struct.pack(">BBHHHHHi", 0, 0, 1, x, y, rw, rh, 0)
                        send_all(hdr + packed)
                        last_sent = ver
                        pending = None
        except (EOFError, ConnectionError, BrokenPipeError, OSError, ValueError):
            pass
        finally:
            try:
                sock.close()
            except OSError:
                pass
            self.server.log(f"[vnc] client disconnected {self.client_address}")


class ThreadedVNCServer(socketserver.ThreadingTCPServer):
    allow_reuse_address = True
    daemon_threads = True


def main() -> int:
    ap = argparse.ArgumentParser()
    ap.add_argument("--bind", default="0.0.0.0")
    ap.add_argument("--port", type=int, default=5900)
    ap.add_argument("--fb", default="/tmp/opencode/ginkgo-real/fb.raw")
    ap.add_argument("--input", default="/tmp/opencode/ginkgo-real/input.raw")
    ap.add_argument("--width", type=int, default=360)
    ap.add_argument("--height", type=int, default=640)
    ap.add_argument("--initial", default=str(Path(__file__).resolve().parent.parent / "evidence" / "real-android-home-2.png"))
    args = ap.parse_args()

    def log(msg: str):
        print(time.strftime("%H:%M:%S"), msg, flush=True)

    if not Path(args.input).exists():
        Path(args.input).write_bytes(b"\0" * 4096)
    source = FrameSource(Path(args.fb), Path(args.initial) if args.initial else None,
                         args.width, args.height, log)
    inp = InputWriter(Path(args.input), log)
    srv = ThreadedVNCServer((args.bind, args.port), VNCHandler)
    srv.source = source
    srv.inp = inp
    srv.log = log
    log(f"[vnc] listening on {args.bind}:{args.port} ({args.port - 5900 if args.port >= 5900 else 0})")
    try:
        srv.serve_forever(poll_interval=0.2)
    except KeyboardInterrupt:
        pass
    finally:
        source.stop.set()
        srv.server_close()
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
