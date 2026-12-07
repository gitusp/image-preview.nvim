#!/usr/bin/env python3
"""Run the scenarios under tests/scenarios against nvim, with a fake GUI attached.

    python3 tests/run.py [--show] [scenario...]

--show prints the grid after each step, with the image cells.

Standard library only. docs/design.md (自動のテスト) describes the fake GUI, the scenarios, the
audits, and the probes. The msgpack codec and the nvim driver come from markdown-style.nvim's
tests/run.py.
"""

import concurrent.futures
import functools
import http.server
import os
import select
import struct
import subprocess
import sys
import tempfile
import threading
import time
import tomllib
import zlib
from pathlib import Path

ROOT = Path(__file__).resolve().parents[1]
SCENARIOS = ROOT / "tests" / "scenarios"
NVIM = os.environ.get("NVIM_BIN", "nvim")
NVIM_ARGS = ["--embed", "--clean", "-n", "-i", "NONE"]
GUI_ATTRIBUTES = {
    "neovim_gui_scale": "1",
    "neovim_gui_image": "1",
    "neovim_gui_cell_width": "7",
    "neovim_gui_cell_height": "14",
}
IMAGE_GROUP = "NeovimGuiImage"
LIMIT = 112 * 112

# A step is over once nvim has answered the step's request and then writes nothing for QUIET
# seconds.
QUIET = 0.2
TIMEOUT = 10.0


class Fail(Exception):
    pass


class Timeout(Fail):
    pass


# ---------------------------------------------------------------- msgpack


class Incomplete(Exception):
    pass


def pack(obj):
    if obj is None:
        return b"\xc0"
    if obj is True:
        return b"\xc3"
    if obj is False:
        return b"\xc2"
    if isinstance(obj, int):
        if 0 <= obj < 0x80:
            return bytes([obj])
        if -32 <= obj < 0:
            return struct.pack(">b", obj)
        if obj >= 0:
            for tag, fmt, limit in ((0xCC, ">B", 1 << 8), (0xCD, ">H", 1 << 16), (0xCE, ">I", 1 << 32), (0xCF, ">Q", 1 << 64)):
                if obj < limit:
                    return bytes([tag]) + struct.pack(fmt, obj)
        for tag, fmt, limit in ((0xD0, ">b", 1 << 7), (0xD1, ">h", 1 << 15), (0xD2, ">i", 1 << 31), (0xD3, ">q", 1 << 63)):
            if -limit <= obj:
                return bytes([tag]) + struct.pack(fmt, obj)
        raise ValueError(f"integer out of range: {obj}")
    if isinstance(obj, float):
        return b"\xcb" + struct.pack(">d", obj)
    if isinstance(obj, str):
        data = obj.encode("utf-8")
        n = len(data)
        if n < 32:
            return bytes([0xA0 | n]) + data
        return _sized(n, 0xD9, 0xDA, 0xDB) + data
    if isinstance(obj, (list, tuple)):
        n = len(obj)
        head = bytes([0x90 | n]) if n < 16 else _sized(n, None, 0xDC, 0xDD)
        return head + b"".join(pack(x) for x in obj)
    if isinstance(obj, dict):
        n = len(obj)
        head = bytes([0x80 | n]) if n < 16 else _sized(n, None, 0xDE, 0xDF)
        return head + b"".join(pack(k) + pack(v) for k, v in obj.items())
    raise TypeError(f"cannot pack {type(obj).__name__}")


def _sized(n, tag8, tag16, tag32):
    if tag8 is not None and n < 1 << 8:
        return bytes([tag8, n])
    if n < 1 << 16:
        return bytes([tag16]) + struct.pack(">H", n)
    return bytes([tag32]) + struct.pack(">I", n)


_FIXED = {
    0xCA: ">f", 0xCB: ">d",
    0xCC: ">B", 0xCD: ">H", 0xCE: ">I", 0xCF: ">Q",
    0xD0: ">b", 0xD1: ">h", 0xD2: ">i", 0xD3: ">q",
}
_LENGTH = {0xC4: ">B", 0xC5: ">H", 0xC6: ">I", 0xC7: ">B", 0xC8: ">H", 0xC9: ">I",
           0xD9: ">B", 0xDA: ">H", 0xDB: ">I", 0xDC: ">H", 0xDD: ">I", 0xDE: ">H", 0xDF: ">I"}
_FIXEXT = {0xD4: 1, 0xD5: 2, 0xD6: 4, 0xD7: 8, 0xD8: 16}


def _take(buf, pos, n):
    if pos + n > len(buf):
        raise Incomplete
    return bytes(buf[pos:pos + n]), pos + n


def _struct(buf, pos, fmt):
    raw, pos = _take(buf, pos, struct.calcsize(fmt))
    return struct.unpack(fmt, raw)[0], pos


def unpack(buf, pos=0):
    """Decode one object at buf[pos:]. Returns (object, end). Raises Incomplete."""
    tag, pos = _struct(buf, pos, ">B")
    if tag <= 0x7F:
        return tag, pos
    if tag >= 0xE0:
        return tag - 0x100, pos
    if tag <= 0x8F:
        return _map(buf, pos, tag & 0x0F)
    if tag <= 0x9F:
        return _array(buf, pos, tag & 0x0F)
    if tag <= 0xBF:
        return _text(buf, pos, tag & 0x1F)
    if tag == 0xC0:
        return None, pos
    if tag == 0xC2:
        return False, pos
    if tag == 0xC3:
        return True, pos
    if tag in _FIXED:
        return _struct(buf, pos, _FIXED[tag])
    if tag in _FIXEXT:
        _, pos = _struct(buf, pos, ">b")
        return _take(buf, pos, _FIXEXT[tag])
    if tag in _LENGTH:
        n, pos = _struct(buf, pos, _LENGTH[tag])
        if tag <= 0xC6:
            return _take(buf, pos, n)
        if tag <= 0xC9:
            _, pos = _struct(buf, pos, ">b")
            return _take(buf, pos, n)
        if tag <= 0xDB:
            return _text(buf, pos, n)
        if tag <= 0xDD:
            return _array(buf, pos, n)
        return _map(buf, pos, n)
    raise Fail(f"invalid msgpack byte 0x{tag:02x}")


def _text(buf, pos, n):
    raw, pos = _take(buf, pos, n)
    return raw.decode("utf-8", "surrogateescape"), pos


def _array(buf, pos, n):
    out = []
    for _ in range(n):
        item, pos = unpack(buf, pos)
        out.append(item)
    return out, pos


def _map(buf, pos, n):
    out = {}
    for _ in range(n):
        key, pos = unpack(buf, pos)
        value, pos = unpack(buf, pos)
        out[key] = value
    return out, pos


# ---------------------------------------------------------------- nvim


class Nvim:
    """One nvim --embed process, started with --clean -n -i NONE and always stopped on exit.

    on_message is called with each message from nvim, in order, as soon as it is read."""

    def __init__(self, on_message):
        self.tmp = tempfile.TemporaryDirectory(prefix="image-preview-")
        self.dir = Path(self.tmp.name).resolve()
        env = {
            "PATH": os.environ.get("PATH", "/usr/bin:/bin"),
            "HOME": str(self.dir),
            "TMPDIR": str(self.dir),
            "LANG": "en_US.UTF-8",
            "LC_ALL": "en_US.UTF-8",
            "NVIM_LOG_FILE": str(self.dir / "nvim.log"),
            "IMAGE_PREVIEW_ROOT": str(ROOT),
        }
        for name in ("XDG_CONFIG_HOME", "XDG_DATA_HOME", "XDG_STATE_HOME", "XDG_CACHE_HOME"):
            env[name] = str(self.dir / name.lower())
        self.on_message = on_message
        self.stderr = open(self.dir / "stderr", "w+b")
        cmd = "lua vim.opt.rtp:prepend(vim.env.IMAGE_PREVIEW_ROOT) vim.opt.shortmess:append('I')"
        self.proc = subprocess.Popen([NVIM, *NVIM_ARGS, "--cmd", cmd],
                                     stdin=subprocess.PIPE, stdout=subprocess.PIPE,
                                     stderr=self.stderr, cwd=self.dir, env=env, bufsize=0)
        self.fd = self.proc.stdout.fileno()
        self.data = bytearray()
        self.parsed = 0
        self.msgs = []
        self.last_read = time.monotonic()
        self.next_id = 1

    def __enter__(self):
        return self

    def __exit__(self, *exc):
        self.close()

    def quit(self):
        if self.proc.poll() is None:
            try:
                self.notify("nvim_command", "qa!")
                self.proc.wait(timeout=5)
            except (Fail, OSError, subprocess.TimeoutExpired):
                self.proc.kill()
                self.proc.wait()

    def close(self):
        self.quit()
        self.proc.stdin.close()
        self.proc.stdout.close()
        self.stderr.close()
        self.tmp.cleanup()

    def _send(self, msg):
        try:
            self.proc.stdin.write(pack(msg))
        except BrokenPipeError:
            raise Fail(f"nvim exited: {self._stderr()}")

    def request(self, method, *params):
        msgid = self.next_id
        self.next_id += 1
        self._send([0, msgid, method, list(params)])
        return msgid

    def notify(self, method, *params):
        self._send([2, method, list(params)])

    def _stderr(self):
        self.stderr.seek(0)
        return self.stderr.read().decode("utf-8", "replace").strip() or "(no stderr)"

    def _read(self, timeout):
        """Read what nvim wrote within timeout seconds. Returns False on timeout."""
        ready, _, _ = select.select([self.fd], [], [], max(0.0, timeout))
        if not ready:
            return False
        chunk = os.read(self.fd, 1 << 16)
        if not chunk:
            raise Fail(f"nvim exited: {self._stderr()}")
        self.data += chunk
        self.last_read = time.monotonic()
        while True:
            try:
                obj, end = unpack(self.data, self.parsed)
            except Incomplete:
                return True
            self.msgs.append(obj)
            self.parsed = end
            self.on_message(obj)

    def wait_response(self, msgid):
        """The result of request msgid, waiting up to TIMEOUT."""
        deadline = time.monotonic() + TIMEOUT
        first = 0
        while True:
            for m in self.msgs[first:]:
                if m[0] == 1 and m[1] == msgid:
                    if m[2] is not None:
                        raise Fail(f"nvim returned an error: {m[2]}")
                    return m[3]
            first = len(self.msgs)
            if time.monotonic() >= deadline:
                raise Timeout(f"no response to request {msgid} within {TIMEOUT}s")
            self._read(deadline - time.monotonic())

    def wait_quiet(self, msgid):
        """The result of request msgid, after nvim then writes nothing for QUIET seconds."""
        result = self.wait_response(msgid)
        self.quiet()
        return result

    def quiet(self):
        deadline = time.monotonic() + TIMEOUT
        while True:
            quiet_at = self.last_read + QUIET
            now = time.monotonic()
            if now >= quiet_at and self.parsed == len(self.data):
                return
            if now >= deadline:
                raise Timeout(f"nvim did not go quiet within {TIMEOUT}s")
            self._read(min(quiet_at, deadline) - now if now < quiet_at else 0.05)

    def call(self, method, *params):
        return self.wait_quiet(self.request(method, *params))


# ---------------------------------------------------------------- image files


def png(width, height, dpi=None):
    """A PNG of one color, width × height pixels, with a pHYs chunk for dpi when given."""
    def chunk(kind, data):
        return struct.pack(">I", len(data)) + kind + data + struct.pack(">I", zlib.crc32(kind + data) & 0xFFFFFFFF)
    raw = (b"\x00" + b"\x30\x80\xc0" * width) * height
    phys = b""
    if dpi is not None:
        ppm = round(dpi / 0.0254)
        phys = chunk(b"pHYs", struct.pack(">IIB", ppm, ppm, 1))
    return (b"\x89PNG\r\n\x1a\n" + chunk(b"IHDR", struct.pack(">IIBBBBB", width, height, 8, 2, 0, 0, 0))
            + phys + chunk(b"IDAT", zlib.compress(raw)) + chunk(b"IEND", b""))


def natural_size(path):
    """The natural size in points of a PNG, as the GUI computes it: pixels × 72 / DPI, where the DPI
    is the horizontal one, and 72 without one. ImageIO rounds the DPI of pHYs to a whole number:
    sips reads 4000 pixels per meter as 102 DPI. Returns (width, height) or an error string."""
    try:
        data = Path(path).read_bytes()
    except OSError as e:
        return f"cannot read the file: {e.strerror}"
    if data[:8] != b"\x89PNG\r\n\x1a\n" or data[12:16] != b"IHDR":
        return "the file is not an image that the fake GUI reads"
    width, height = struct.unpack(">II", data[16:24])
    dpi = 72.0
    pos = 8
    while pos + 8 <= len(data):
        n, kind = struct.unpack(">I4s", data[pos:pos + 8])
        if kind == b"pHYs" and n == 9:
            ppx, _, unit = struct.unpack(">IIB", data[pos + 8:pos + 17])
            if unit == 1 and round(ppx * 0.0254) > 0:
                dpi = float(round(ppx * 0.0254))
        pos += 12 + n
    return (width * 72.0 / dpi, height * 72.0 / dpi)


def fill(text, directory, server):
    """The text with {dir} and {server} replaced by nvim's working directory and the server's URL.
    A list is filled item by item, and any other value comes back as it is."""
    if isinstance(text, list):
        return [fill(item, directory, server) for item in text]
    if not isinstance(text, str):
        return text
    return text.replace("{dir}", str(directory)).replace("{server}", server)


def write_files(directory, files, server):
    for name, spec in files.items():
        path = directory / name
        path.parent.mkdir(parents=True, exist_ok=True)
        if isinstance(spec, str):
            path.write_text(fill(spec, directory, server))
        elif "png" in spec:
            path.write_bytes(png(*spec["png"], spec.get("dpi")))
        elif spec.get("delete"):
            path.unlink(missing_ok=True)
        else:
            raise Fail(f"a file needs a string, png, or delete: {name}")


class Server:
    """An HTTP server on 127.0.0.1 for the files under a directory. It keeps the paths it was asked
    for."""

    def __init__(self, directory, stall=False):
        directory.mkdir(parents=True, exist_ok=True)
        self.requests = []
        self.peak = 0
        self.serve = threading.Event()
        if not stall:
            self.serve.set()
        server = self
        lock = threading.Lock()
        in_flight = 0

        class Quiet(http.server.SimpleHTTPRequestHandler):
            def log_message(self, *args):
                pass

            def do_GET(self):
                nonlocal in_flight
                with lock:
                    server.requests.append(self.path)
                    in_flight += 1
                    server.peak = max(server.peak, in_flight)
                try:
                    server.serve.wait()
                    super().do_GET()
                except ConnectionError:
                    pass
                finally:
                    with lock:
                        in_flight -= 1

        self.httpd = http.server.ThreadingHTTPServer(("127.0.0.1", 0), functools.partial(Quiet, directory=str(directory)))
        self.url = f"http://127.0.0.1:{self.httpd.server_address[1]}"
        self.thread = threading.Thread(target=self.httpd.serve_forever, daemon=True)
        self.thread.start()

    def close(self):
        self.serve.set()
        self.httpd.shutdown()
        self.httpd.server_close()


def copies_of_www(directory):
    www = directory / "www"
    served = {p.read_bytes() for p in www.rglob("*") if p.is_file()}
    return sorted(str(p.relative_to(directory)) for p in directory.rglob("*")
                  if p.is_file() and www not in p.parents and p.read_bytes() in served)


# ---------------------------------------------------------------- the fake GUI


def decode(text):
    """The (id, r, c, C) of an image cell's string, or None when it breaks the rules."""
    if len(text) != 9 or text[0] != " ":
        return None
    digits = [ord(ch) - 0x300 for ch in text[1:]]
    if any(not 0 <= d < 112 for d in digits):
        return None
    return tuple(digits[i] * 112 + digits[i + 1] for i in (0, 2, 4, 6))


class Gui:
    """Reads the messages of nvim as neovim-gui does: the image notifications, and the redraw events
    of one grid, auditing each flush (design.md 自動のテスト)."""

    def __init__(self, nv_dir, hold):
        self.nv = None
        self.dir = nv_dir
        self.hold = hold
        self.held = {}  # id -> path
        self.loading = {}  # id -> path
        # The ids it unloaded: dropped while the last flush showed their cells, parked once a flush
        # showed none. Cells of a parked id may come back (design.md 自動のテスト).
        self.parked = set()
        self.dropped = set()
        self.on_screen = set()  # the ids of the cells at the last flush
        self.queue = []  # ids whose replies wait for a release
        self.loads = []  # (id, path)
        self.unloads = []
        self.replies = []  # msgids of the replies
        self.errors = []
        self.step = 0
        self.flushes = 0
        self.cols = self.rows = 0
        self.cells = []
        self.cursor = (0, 0)
        self.mode = None
        self.image_hl = set()

    # The image notifications (spec.md 読み込み).

    def message(self, msg):
        if msg[0] != 2:
            return
        if msg[1] == "redraw":
            for name, *calls in msg[2]:
                for args in calls:
                    self.apply(name, args)
        elif msg[1] == "neovim_gui_image_load":
            self.load(*msg[2])
        elif msg[1] == "neovim_gui_image_unload":
            self.unload(*msg[2])

    def load(self, id=None, path=None, *rest):
        if not isinstance(id, int) or not 0 <= id < LIMIT or not isinstance(path, str):
            return
        self.loads.append((id, path))
        self.parked.discard(id)
        self.dropped.discard(id)
        if id in self.held or id in self.loading:
            self.reply({"id": id, "error": "the id is in use"})
        elif not os.path.isabs(path):
            self.reply({"id": id, "error": "the path is not absolute"})
        else:
            self.loading[id] = path
            if self.hold:
                self.queue.append(id)
            else:
                self.finish(id)

    def finish(self, id):
        path = self.loading.pop(id, None)
        if path is None:
            return
        size = natural_size(path)
        if isinstance(size, str):
            self.reply({"id": id, "error": size})
        else:
            self.held[id] = path
            self.reply({"id": id, "width": size[0], "height": size[1]})

    def release(self):
        queue, self.queue = self.queue, []
        for id in queue:
            self.finish(id)

    def unload(self, id=None, *rest):
        if not isinstance(id, int) or not 0 <= id < LIMIT:
            return
        self.unloads.append(id)
        if self.held.pop(id, None) is not None:
            (self.dropped if id in self.on_screen else self.parked).add(id)
        self.loading.pop(id, None)

    def reply(self, data):
        self.replies.append(self.nv.request("nvim_exec_autocmds", "User", {"pattern": "NeovimGuiImage", "data": data}))

    # The grid.

    def apply(self, name, args):
        handler = getattr(self, "on_" + name, None)
        if handler is not None:
            handler(*args)

    def on_grid_resize(self, grid, width, height):
        self.cells = [
            [self.cells[r][c] if r < self.rows and c < self.cols else (" ", 0) for c in range(width)]
            for r in range(height)
        ]
        self.cols, self.rows = width, height

    def on_grid_clear(self, grid):
        self.cells = [[(" ", 0)] * self.cols for _ in range(self.rows)]

    def on_grid_line(self, grid, row, col, cells, wrap=None):
        hl = 0
        line = self.cells[row]
        for cell in cells:
            text = cell[0]
            if len(cell) > 1:
                hl = cell[1]
            for _ in range(cell[2] if len(cell) > 2 else 1):
                line[col] = (text, hl)
                col += 1

    def on_grid_scroll(self, grid, top, bot, left, right, rows, cols):
        if rows > 0:
            order = range(top, bot - rows)
        else:
            order = range(bot - 1, top - rows - 1, -1)
        for r in order:
            self.cells[r][left:right] = self.cells[r + rows][left:right]

    def on_grid_cursor_goto(self, grid, row, col):
        self.cursor = (row, col)

    def on_hl_attr_define(self, hl_id, rgb_attr, cterm_attr, info):
        if any(item.get("hi_name") == IMAGE_GROUP for item in info):
            self.image_hl.add(hl_id)
        else:
            self.image_hl.discard(hl_id)

    def on_mode_change(self, mode, mode_idx):
        self.mode = mode

    def on_flush(self):
        self.flushes += 1
        self.errors.extend(f"step {self.step} flush {self.flushes}: audit {e}" for e in self.audit())
        self.on_screen = {id for id, _, _ in self.placements()}
        self.parked |= self.dropped - self.on_screen
        self.dropped &= self.on_screen

    def marked(self, r, c):
        return self.cells[r][c][1] in self.image_hl

    def placements(self):
        """The placements on the grid, by (id, row and col of their cell (0, 0)): C and the rows seen."""
        found = {}
        for y in range(self.rows):
            for x in range(self.cols):
                if self.marked(y, x) and (d := decode(self.cells[y][x][0])):
                    id, r, c, cols = d
                    p = found.setdefault((id, y - r, x - c), {"cols": set(), "rs": set()})
                    p["cols"].add(cols)
                    p["rs"].add(r)
        return found

    def audit(self):
        """The failed audits of docs/design.md (自動のテスト) on the grid as it is."""
        errors = []
        for y in range(self.rows):
            for x in range(self.cols):
                text = self.cells[y][x][0]
                d = decode(text)
                if not self.marked(y, x):
                    if d is not None:
                        errors.append(f"3: the cell at {y},{x} holds an image's string with no mark")
                    continue
                if d is None or d[2] >= d[3]:
                    errors.append(f"1: the image cell at {y},{x} holds {text!r}")
                    continue
                if d[0] not in self.held and d[0] not in self.parked:
                    errors.append(f"2: the image cell at {y},{x} shows id {d[0]}, which the GUI neither holds nor unloaded off screen")
                if x + 1 < self.cols and self.marked(y, x + 1) and (n := decode(self.cells[y][x + 1][0])):
                    if (n[0], n[1], n[3]) == (d[0], d[1], d[3]) and n[2] != d[2] + 1:
                        errors.append(f"4: the image cells at {y},{x} and {y},{x + 1} have c {d[2]} and {n[2]}")
        for (id, row, col), p in self.placements().items():
            rs = sorted(p["rs"])
            if rs != list(range(rs[0], rs[-1] + 1)) or len(p["cols"]) != 1:
                errors.append(f"5: the placement of id {id} at {row},{col} shows rows {rs} and widths {sorted(p['cols'])}")
        return errors

    def file_of(self, path):
        try:
            return str(Path(path).resolve().relative_to(self.dir))
        except ValueError:
            return path

    def images(self):
        """The placements as the probe `images` writes them."""
        out = []
        for (id, row, col), p in self.placements().items():
            path = self.held.get(id)
            out.append({"file": self.file_of(path) if path else None, "row": row, "col": col,
                        "cols": min(p["cols"]), "rows": len(p["rs"])})
        return sorted(out, key=lambda i: (i["row"], i["col"]))

    def row_text(self, r):
        return "".join(text for text, _ in self.cells[r]).rstrip()

    def tail(self):
        """The last rows that hold text: a prompt that waits for a key is there."""
        rows = [text for r in range(self.rows) if (text := self.row_text(r))]
        return [f"  |{text}" for text in rows[-6:]]

    def show(self):
        lines = [f"-- step {self.step}, mode {self.mode}, cursor {list(self.cursor)}"]
        for r in range(self.rows):
            text = "".join("#" if self.marked(r, c) else (t if decode(t) is None else "?") for c, (t, _) in enumerate(self.cells[r]))
            lines.append(f"{r:2}|{text}|")
        lines += [f"  image {i}" for i in self.images()]
        lines.append(f"  held {sorted((id, self.file_of(p)) for id, p in self.held.items())}")
        return "\n".join(lines)


# ---------------------------------------------------------------- probes


def check_probe(probe, gui, nv, server):
    errors = []
    if "requests" in probe and sorted(server.requests) != sorted(probe["requests"]):
        errors.append(f"requests {sorted(server.requests)}, probe {sorted(probe['requests'])}")
    if "concurrent" in probe and server.peak != probe["concurrent"]:
        errors.append(f"{server.peak} requests at once, probe {probe['concurrent']}")
    if "images" in probe:
        got = gui.images()
        want = sorted(probe["images"], key=lambda i: (i["row"], i["col"]))
        got_cmp = [{k: g[k] for k in w} for g, w in zip(got, want)]
        if len(got) != len(want) or got_cmp != want:
            errors.append(f"images {got}, probe {want}")
    if "held" in probe:
        got = sorted(gui.file_of(p) for p in gui.held.values())
        if got != sorted(probe["held"]):
            errors.append(f"held {got}, probe {sorted(probe['held'])}")
    if "loads" in probe and len(gui.loads) != probe["loads"]:
        errors.append(f"{len(gui.loads)} loads {[(i, gui.file_of(p)) for i, p in gui.loads]}, probe {probe['loads']}")
    if "ids" in probe and [i for i, _ in gui.loads] != probe["ids"]:
        errors.append(f"load ids {[i for i, _ in gui.loads]}, probe {probe['ids']}")
    if "unloads" in probe and sorted(gui.unloads) != sorted(probe["unloads"]):
        errors.append(f"unloads {gui.unloads}, probe {probe['unloads']}")
    if "marked" in probe:
        n = sum(gui.marked(r, c) for r in range(gui.rows) for c in range(gui.cols))
        if n != probe["marked"]:
            errors.append(f"{n} marked cells, probe {probe['marked']}")
    if "screen" in probe:
        row = probe["row"]
        if gui.row_text(row) != probe["screen"]:
            errors.append(f"row {row}: screen {gui.row_text(row)!r}, probe {probe['screen']!r}")
    if "cursor" in probe and list(gui.cursor) != probe["cursor"]:
        errors.append(f"cursor {list(gui.cursor)}, probe {probe['cursor']}")
    if "lua" in probe:
        got = nv.call("nvim_exec_lua", fill(probe["lua"], gui.dir, server.url), [])
        want = fill(probe["equals"], gui.dir, server.url)
        if got != want:
            errors.append(f"lua {probe['lua']!r}: {got!r}, probe {want!r}")
    return errors


# ---------------------------------------------------------------- scenarios


# What the driver reads after each step: v:errmsg, which it empties, and the grid rows [top, bottom)
# of the current window.
AFTER_STEP = """
local errmsg = vim.v.errmsg
vim.v.errmsg = ""
local win = vim.api.nvim_get_current_win()
local top = vim.fn.win_screenpos(win)[1] - 1
return { errmsg = errmsg, window = { top, top + vim.api.nvim_win_get_height(win) } }
"""

# A user of the API, as markdown-style.nvim is, that the scenarios drive with `lua` steps.
# consumer.hold(src, ...) holds the srcs for the current buffer and places their cells under its row
# 0, one image under another in the order held, each the widest within the text width × the text
# height − 1 of the buffer's window. It places them again on User ImagePreviewChanged, whose data.src
# it adds to consumer.events, after a flush of the cells as the event found them. consumer.placed is the number of images with cells. consumer.release()
# takes the cells away, lets go of the images, and returns them.
CONSUMER = """
local api = vim.api
local ip = require("image_preview")
local ns = api.nvim_create_namespace("consumer")
consumer = { imgs = {}, placed = 0, events = {} }

local function place()
	local info = vim.fn.getwininfo(vim.fn.bufwinid(consumer.buf))[1]
	local width, height = info and info.width - info.textoff or 0, info and info.height or 0
	local lines = {}
	consumer.placed = 0
	for _, img in ipairs(consumer.imgs) do
		local cells = ip.lines(img, width, height - 1)
		if cells then
			consumer.placed = consumer.placed + 1
			vim.list_extend(lines, cells)
		end
	end
	api.nvim_buf_clear_namespace(consumer.buf, ns, 0, -1)
	if #lines > 0 then
		api.nvim_buf_set_extmark(consumer.buf, ns, 0, 0, { virt_lines = lines })
	end
end

function consumer.hold(...)
	consumer.buf = api.nvim_get_current_buf()
	for _, src in ipairs({ ... }) do
		table.insert(consumer.imgs, ip.hold(src, consumer.buf))
	end
	place()
end

function consumer.release()
	local imgs = consumer.imgs
	consumer.imgs = {}
	place()
	for _, img in ipairs(imgs) do
		ip.release(img, consumer.buf)
	end
	return imgs
end

api.nvim_create_autocmd("User", {
	pattern = "ImagePreviewChanged",
	callback = function(args)
		table.insert(consumer.events, args.data.src)
		-- A flush of the cells as the event found them: the audits fail if the old id is gone.
		vim.cmd("redraw!")
		if consumer.buf then
			place()
		end
	end,
})
"""

STEP_KINDS = ("input", "command", "lua", "resize", "client_info", "focus", "release", "write", "wait", "requests", "serve")


def run_step(step, nv, gui, directory, server):
    kind = next(iter(step), None)
    if len(step) != 1 or kind not in STEP_KINDS:
        raise Fail(f"a step needs exactly one of {', '.join(STEP_KINDS)}: {step}")
    value = step[kind]
    if isinstance(value, str):
        value = fill(value, directory, server.url)
    if kind == "input":
        nv.call("nvim_input", value)
    elif kind == "command":
        nv.call("nvim_command", value)
    elif kind == "lua":
        nv.call("nvim_exec_lua", value, [])
    elif kind == "resize":
        nv.call("nvim_ui_try_resize", *value)
    elif kind == "client_info":
        nv.call("nvim_set_client_info", "neovim-gui", {}, "msgpack-rpc", {}, value)
    elif kind == "focus":
        nv.call("nvim_ui_set_focus", value)
    elif kind == "release":
        gui.release()
        nv.call("nvim_eval", "0")
    elif kind == "write":
        write_files(directory, value, server.url)
        nv.call("nvim_eval", "0")
    elif kind == "wait":
        deadline = time.monotonic() + TIMEOUT
        while not nv.call("nvim_exec_lua", f"return {value}", []):
            if time.monotonic() >= deadline:
                raise Timeout(f"{value} stayed false for {TIMEOUT}s")
            time.sleep(0.05)
    elif kind == "requests":
        deadline = time.monotonic() + TIMEOUT
        while len(server.requests) < value:
            if time.monotonic() >= deadline:
                raise Timeout(f"the server had {len(server.requests)} requests, not {value}, after {TIMEOUT}s")
            time.sleep(0.05)
        nv.call("nvim_eval", "0")
    elif kind == "serve":
        server.serve.set()
        nv.call("nvim_eval", "0")


def run_scenario(path, shown=None):
    """Run one scenario. Returns (number of flushes, [errors])."""
    sc = tomllib.loads(path.read_text())
    cols, rows = sc["size"]
    steps = sc.get("step", [])
    probes = sc.get("probe", [])
    errors = []
    gui = Gui(None, sc.get("hold", False))
    with Nvim(gui.message) as nv:
        gui.nv, gui.dir = nv, nv.dir
        server = Server(nv.dir / "www", sc.get("stall", False))
        step = 0

        def check(step):
            if shown is not None:
                shown.append(f"== {path.stem}\n" + gui.show())
            state = nv.call("nvim_exec_lua", AFTER_STEP, [])
            if state["errmsg"]:
                errors.append(f"step {step}: nvim error: {state['errmsg']}")
            top, bottom = state["window"]
            if not (gui.mode or "").startswith("cmdline") and not top <= gui.cursor[0] < bottom:
                errors.append(f"step {step}: audit window: the cursor is on grid row {gui.cursor[0]}, outside the window's rows {top} to {bottom - 1}")
            for i, probe in enumerate(probes):
                if probe["step"] == step:
                    errors.extend(f"step {step} probe {i}: {e}" for e in check_probe(probe, gui, nv, server))

        try:
            write_files(nv.dir, sc.get("files", {}), server.url)
            nv.wait_response(nv.request("nvim_set_client_info", "neovim-gui", {}, "msgpack-rpc", {},
                                        sc.get("attributes", GUI_ATTRIBUTES)))
            nv.call("nvim_ui_attach", cols, rows, {"ext_linegrid": True, "ext_hlstate": True, "rgb": True})
            if "before" in sc:
                nv.call("nvim_exec_lua", sc["before"], [])
            nv.call("nvim_exec_lua", "require('image_preview').setup()", [])
            nv.call("nvim_exec_lua", CONSUMER, [])
            if "open" in sc:
                nv.call("nvim_exec_lua", "vim.cmd.edit(vim.fn.fnameescape(...))", [sc["open"]])
            check(0)
            for step, s in enumerate(steps, 1):
                gui.step = step
                run_step(s, nv, gui, nv.dir, server)
                check(step)
        except Timeout as e:
            errors.append(f"step {step}: {e}. The grid ends with:")
            errors.extend(gui.tail())
        except Fail as e:
            errors.append(f"step {step}: {e}")
        finally:
            server.close()
        nv.quit()
        errors.extend(f"after nvim exited: {name} holds the bytes of a file under www" for name in copies_of_www(nv.dir))
        for m in nv.msgs:
            if m[0] == 1 and m[1] in gui.replies and m[2] is not None:
                errors.append(f"a reply's autocmd failed: {m[2]}")
        errors[:0] = gui.errors
        errors.extend(f"nvim wrote to stderr: {line}" for line in nv._stderr().splitlines() if line != "(no stderr)")
    return gui.flushes, errors


def main():
    args = sys.argv[1:]
    shown = [] if "--show" in args else None
    names = [a for a in args if a != "--show"] or sorted(p.stem for p in SCENARIOS.glob("*.toml"))
    paths = [SCENARIOS / f"{name}.toml" for name in names]
    missing = [p.name for p in paths if not p.is_file()]
    if missing:
        sys.exit(f"no scenario {', '.join(missing)}")
    failed = 0
    with concurrent.futures.ThreadPoolExecutor(max_workers=4) as pool:
        for path, (flushes, errors) in zip(paths, pool.map(lambda p: run_scenario(p, shown), paths)):
            if errors:
                failed += 1
                print(f"FAIL {path.stem}")
                for e in errors[:20]:
                    print(f"  {e if len(e) < 400 else e[:400] + ' ...'}")
                if len(errors) > 20:
                    print(f"  ... {len(errors) - 20} more")
            else:
                print(f"ok   {path.stem} ({flushes} flushes)")
    if shown:
        print("\n".join(shown))
    print(f"{len(paths) - failed} of {len(paths)} scenarios passed")
    sys.exit(1 if failed else 0)


if __name__ == "__main__":
    main()
