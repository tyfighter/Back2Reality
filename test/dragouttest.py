"""Files dragged out of B2R's window (host/dragout.asm), tested without the emulator.

    python -I -X utf8 test/dragouttest.py [build\\dragouttest.dll] [SEED [TEST...]]      (build.ps1 -Test)

The module is loaded as a DLL (test/dragouttest.asm), and this program is all that is around it: IRIX's
X server and its desktop, the copier (host/copy.asm), B2R's window with its mouse
(gfx/screen.asm), Windows' drag and drop with the programs where files are dropped, and the person.
Only the folder in Windows is a real one.

Both of B2R's threads run, but one at a time: when one waits, this program says who goes on, and how
late it is then.  So a run is the same each time for a SEED, and it takes no longer than it has to.

  - out of the window and dropped: in a folder, on a program, on nothing, back in the window, Escape,
    another button; with a quick hand and a slow one, a quick IRIX and a slow one;
  - what can be dragged: names with blanks and quotes, files of another machine, printers, several
    folders, names that are the same to Windows, more than fits in one answer or in one copy;
  - what can go wrong: no X server, a connection that breaks at any byte, answers with bytes changed,
    copies that fail, a drag that doesn't end, no memory, no thread, no OLE;
  - persons who do anything at all, in any order.

With the desktop of 5.3 and 6.2, and (names that end in 65) with 6.5's, which says what it drags by way of
Motif.

After each run nothing may be left: no button down in IRIX, no drag there, no connection, no memory, no
folder that nobody needs.  And IRIX's icons never drop at the edge.
"""

import _winapi
import ctypes
import faulthandler
import os
import random
import shutil
import stat
import struct
import sys
import tempfile
import threading
import time
import traceback
from types import SimpleNamespace

HERE = os.path.dirname(os.path.abspath(__file__))
DLL = os.path.abspath(sys.argv[1]) if len(sys.argv) > 1 else os.path.join(os.path.dirname(HERE), "build", "dragouttest.dll")
SEED = int(sys.argv[2]) if len(sys.argv) > 2 else 1

FREE, ASKED, OPEN, DEAD = range(4)                                # tc_t.state
SILENT, REFUSED, RESET = 1, 2, 3                                  # tc_t.err
WAIT, DONE, PART, STOPPED, NOANSWER, NOSHELL, LOGIN, NOBODY, DIR, ROOM, THERE, CANTREAD, CANTWRITE, NONE, BROKEN, FAULT, DENIED = range(17)
OUT, BOTH = 2, 2                                                  # CJ_OUT, CJF_BOTH
L, M, R = 1, 2, 4                                                 # the mouse's buttons
OVER = {"in": 3, "rim": 2, "edge": 2, "frame": 1}                 # scr_over
OUT_DONE, OUT_NOTHING, OUT_NOX, OUT_STAYS = 1, 2, 3, 4            # MC_OUTED's answers

B2R, OURS, HWND_MESSAGE = 0x10ab4, 0x20cd6, (1 << 64) - 3         # windows
WM_KEYDOWN, WM_MOUSE, WM_CALL = 0x100, 0x200, 0x8200              # (the last one: a call that comes from another program)
S_DROP, S_CANCEL, S_CURSORS, E_NOINTERFACE, E_FAIL = 0x40100, 0x40101, 0x40102, 0x80004002, 0x80004005
COPY, SCROLL = 1, 0x80000000
INF = float("inf")
ESC = 0x1b

P, U, I, W, A, Z = ctypes.c_void_p, ctypes.c_uint32, ctypes.c_int32, ctypes.c_wchar_p, ctypes.c_char_p, ctypes.c_size_t
k32, ole, shell, user = ctypes.WinDLL("kernel32", use_last_error=True), ctypes.OleDLL("ole32"), ctypes.OleDLL("shell32"), ctypes.WinDLL("user32")
k32.GlobalAlloc.restype = k32.GlobalLock.restype = P
k32.GlobalAlloc.argtypes = [U, Z]
k32.GlobalLock.argtypes = k32.GlobalUnlock.argtypes = k32.GlobalFree.argtypes = [P]


class Bad(Exception):
    pass


def need(ok, why, *a):
    if not ok:
        raise Bad(why % a if a else why)


def same(got, want, what, *a):
    need(got == want, "%s: %s, not %s", what % a if a else what, got, want)


def pad(d):
    return d + bytes(-len(d) % 4)


def word(at):
    return U.from_address(at)


def quad(at):
    return ctypes.c_uint64.from_address(at)


base = tempfile.mkdtemp(prefix="b2r-dragouttest-")


def long(p):
    return p if p.startswith("\\\\?\\") else "\\\\?\\" + os.path.abspath(p)


def rmtree(p):
    def writable(fn, q, _):
        os.chmod(q, stat.S_IWRITE)
        fn(q)
    shutil.rmtree(long(p), onerror=writable)


# ── the module ──────────────────────────────────────────────────────────────────────────────────

SIGNS = dict(
    link_open=(P, U), link_put=(U, P, P, U), link_get=(U, P, P, U), link_shut=(None, P), link_close=(None, P), link_wait=(None, P, U, U),
    scr_leave=(U,), scr_return=(U,), scr_let_go=(None,), scr_keep=(None,), scr_over=(U,), scr_pressed=(U,),
    copy_new=(P, Z), copy_queue=(U, P), copy_answer=(U, U), copy_stop=(None, U), copy_name=(None, P, U, P),
    ole_fn=(P, A), drop_say=(None, W), GetTickCount64=(ctypes.c_uint64,), Sleep=(None, U), CloseHandle=(U, P), GetTempPathW=(U, U, P),
    LoadLibraryExA=(P, A, P, U), GetProcAddress=(P, P, A), RegisterClassExW=(U, P), DefWindowProcW=(P, P, U, P, P),
    PostMessageW=(U, P, U, P, P), DispatchMessageW=(P, P), ReleaseCapture=(U,), CreateThread=(P, P, Z, P, P, U, P),
    CreateWindowExW=(P, U, W, W, U, I, I, I, I, P, P, P, P), PeekMessageW=(U, P, P, U, U, U), MsgWaitForMultipleObjects=(U, U, P, U, U, U))


def guard(name):
    """the world's function of that name, as one that the module can call: what goes wrong is told at the end"""
    def g(*a):
        w = World.now
        try:
            return getattr(w, name)(*a) or 0
        except Exception as e:
            w.note(e)
            return 0
    return g


CALLS = {n: ctypes.WINFUNCTYPE(*t)(guard(n)) for n, t in SIGNS.items()}


class Module:
    """the DLL, with nothing in it from runs before: a copy of it each time"""
    all = []

    def __init__(self):
        Module.all.append(self)
        path = os.path.join(base, "module%d.dll" % len(Module.all))
        shutil.copyfile(DLL, path)
        lib = self.lib = ctypes.WinDLL(path)
        for f, res, args in (("out_push", None, [P]), ("out_request", ctypes.c_uint64, [P]), ("os_valloc", P, [Z]), ("os_vfree", None, [P])):
            f = getattr(lib, f)
            f.restype, f.argtypes = res, args
        at = ctypes.addressof(ctypes.c_char.in_dll(lib, "g_names"))
        names = []
        while s := ctypes.string_at(at):
            names.append(s.decode())
            at += len(s) + 1
        same(sorted(names), sorted(SIGNS), "what the module calls")
        (P * len(names)).in_dll(lib, "g_calls")[:] = [ctypes.cast(CALLS[n], P) for n in names]
        (P * 2).in_dll(lib, "g_real")[:] = [ctypes.cast(getattr(k32, f), P) for f in ("VirtualAlloc", "VirtualFree")]
        self.fail, self.blocks, self.crooked, self.press = (U.in_dll(lib, "g_" + n) for n in ("fail", "blocks", "crooked", "scr_press"))
        self.window = P.in_dll(lib, "g_windows")
        self.window.value = B2R

    def close(self):
        if self.lib:
            h, self.lib = self.lib._handle, None
            k32.FreeLibrary(P(h))


def places():
    lib = ctypes.WinDLL(DLL)
    v = list((U * 18).in_dll(lib, "g_places"))
    k32.FreeLibrary(P(lib._handle))
    return v


T_STATE, T_ERR, T_EOF, T_NEWS, T_SIZE, J_HWND, J_WIN, J_NAMES, J_GLOBS, J_KIND, J_FLAGS, J_USER, J_DIR, J_SIZE, W_HWND, WM_SCR_ESC, MC_OUT, MC_OUTED = places()


def method(obj, n, *types):
    """a COM object's function by its place in the vtable"""
    return ctypes.WINFUNCTYPE(U, P, *types)(quad(quad(obj).value + 8 * n).value)


def guid(s):
    g = ctypes.create_string_buffer(16)
    ole.CLSIDFromString(W("{" + s + "}"), g)
    return g


IID_UNKNOWN, IID_SOURCE, IID_TARGET, IID_DATA, IID_ASYNC, IID_FOLDER, IID_OTHER = map(guid, (
    "00000000-0000-0000-C000-000000000046", "00000121-0000-0000-C000-000000000046", "00000122-0000-0000-C000-000000000046", "0000010e-0000-0000-C000-000000000046",
    "3D8B0590-F691-11d2-8EA9-006097DF5BD4", "000214E6-0000-0000-C000-000000000046", "0000012B-0000-0000-C000-000000000046"))


# ── the names ───────────────────────────────────────────────────────────────────────────────────

DEVICES = {"con", "prn", "aux", "nul"} | {a + str(n) for a in ("com", "lpt") for n in range(10)}


def windows_name(s):
    """what host/copy.asm calls an IRIX name in Windows (test/copytest.py: t_names)"""
    out = "_" if s.split(".")[0].rstrip(" ").lower() in DEVICES else ""
    out += "".join("_" if c in '<>:"/\\|?*' or ord(c) < 32 or 127 <= ord(c) < 160 else c for c in s)
    out = out[:255]
    return out[:-1] + "_" if out[-1] in ". " else out


OWN = "IRIS"                                                      # the machine's name


class Icon:
    """something on IRIX's desktop.  goes: it can go to Windows"""

    def __init__(self, path, kind="File", host=None, goes=True, raw=None, folder=False):
        self.path, self.kind, self.host, self.goes, self.raw, self.folder = path, kind, host, goes, raw, folder
        if World.new and host is None:                            # (6.5's desktop names its own machine, too)
            self.host = OWN

    def record(self, r):
        """as libdesktopIcon writes one: a value is in quotes if C's isspace knows something in it, and every quote in it is there twice"""
        if self.raw is not None:
            return self.raw + b"\0"
        more = [("Type", "Directory"), ("X", "12"), ("View", "icon view"), ("Host", ""), ("Title", 'a "b" c'), ("Empty", "")]
        f = [("Category", self.kind)] + ([("Name", self.path)] if self.path is not None else []) + ([("Host", self.host)] if self.host is not None else [])
        f += r.sample(more[:3] + more[4:], r.randrange(3)) if self.host is not None else r.sample(more, r.randrange(3))
        if r.random() < .3:
            r.shuffle(f)
        out = []
        for k, v in f:
            v = v.replace('"', '""')
            out.append("%s:%s" % (k, '"%s"' % v if any(c in " \t\n\v\f\r" for c in v) else v))
        return ("".join(s + r.choice((" ", " ", " ", "  ", "\t")) for s in out[:-1]) + out[-1] + r.choice(("", "", " "))).encode("latin-1") + b"\0"


def whole(path):
    """a path as B2R has it: without a / at its end"""
    return path.rstrip("/")


def body(path):
    """what is in a file of IRIX's"""
    return b"<" + path.encode("latin-1") + b">"


def lots(icons):
    """how many copies it takes: of one folder each, 8 KB of names at most, and no two that are the same to Windows"""
    out = []
    for i in icons:
        if i.goes:
            d, _, n = whole(i.path).rpartition("/")
            low = windows_name(n).lower()
            for g in out:
                if g[0] == d and g[1] + len(n) < 8192 and low not in g[2]:
                    break
            else:
                g = [d, 0, set()]
                out.append(g)
            g[1] += len(n) + 1
            g[2].add(low)
    return len(out)


# ── IRIX: its X server and its desktop ──────────────────────────────────────────────────────────

class Client:
    """a connection of B2R's to IRIX's X server: the link's record of it (host/link.inc), and the server's end"""

    def __init__(self, w):
        self.w = w
        self.mem = ctypes.create_string_buffer(T_SIZE + 64)
        self.at = ctypes.addressof(self.mem) + 63 & ~63
        self.inp, self.down = b"", bytearray()                    # what the server has to read, and what B2R has
        self.let_in = self.shut = self.closed = False
        self.seq = self.sent = self.came = 0
        self.last = 0                                             # when the last of its answers so far arrives
        self.mine = set()                                         # its windows
        self.begged = 0                                           # it has asked for the keyboard, and not let go of it
        self.set(T_STATE, ASKED)
        h, ms = w.how, w.rnd.uniform(0, w.how.lag)
        if h.server in ("refused", "reset", "silent"):
            w.later(7000 if h.server == "silent" else ms, lambda: self.dies({"refused": REFUSED, "reset": RESET, "silent": SILENT}[h.server]))
        else:
            w.later(ms, lambda: self.get(T_STATE) == ASKED and (self.set(T_STATE, OPEN), self.news()))

    def get(self, f):
        return word(self.at + f).value

    def set(self, f, v):
        word(self.at + f).value = v

    def news(self):
        self.set(T_NEWS, self.get(T_NEWS) + 1 & 0xffffffff)

    def dies(self, err):
        if not self.closed and self.get(T_STATE) != DEAD:
            self.set(T_ERR, err)
            self.set(T_STATE, DEAD)
            self.news()
            self.over()

    def ends(self):
        if not self.closed and self.get(T_STATE) == OPEN:
            self.set(T_EOF, 1)
            self.news()
            self.over()

    def over(self):
        for n in self.mine:
            self.w.windows.pop(n, None)
        self.mine = set()

    def take(self, data):
        w = self.w
        self.came += len(data)
        if w.how.cut_up is not None and self.came > w.how.cut_up:
            w.how.cut_up = None
            return self.dies(RESET)
        self.inp += data
        while self.get(T_STATE) == OPEN and not self.get(T_EOF):
            if not self.let_in:
                if len(self.inp) < 12:
                    return
                same(self.inp[:12], b"B\0\0\x0b" + bytes(8), "the greeting")
                self.inp = self.inp[12:]
                self.greet()
                continue
            if len(self.inp) < 4:
                return
            op, b, n = struct.unpack(">BBH", self.inp[:4])
            need(n >= 1, "a request of no words")
            if len(self.inp) < 4 * n:
                return
            d, self.inp = self.inp[4:4 * n], self.inp[4 * n:]
            self.seq += 1
            w.asked.append(op)
            f = getattr(self, "r%d" % op, None)
            need(f, "request %d", op)
            if w.how.deaf is not None and len(w.asked) > w.how.deaf:
                self.begged = 0
                continue
            try:
                f(b, d)
            except Bad:                                           # (what it has been told was wrong)
                if not w.how.spoil:
                    raise
                self.error(1, 0, op)

    def send(self, data):
        w = self.w
        if w.how.spoil and self.let_in:
            data = w.how.spoil(data)
        self.last = max(self.last, w.ms + w.rnd.uniform(0, w.how.lag))

        def comes():
            if self.closed or self.get(T_STATE) != OPEN or self.get(T_EOF):
                return
            d = data
            if w.how.cut_down is not None and self.sent + len(d) >= w.how.cut_down:
                d, w.how.cut_down = d[:w.how.cut_down - self.sent], None
                self.down += d
                return self.dies(RESET) if w.rnd.random() < .5 else self.ends()
            self.sent += len(d)
            self.down += d
            self.news()
        w.later(self.last - w.ms, comes)

    def greet(self):
        w = self.w
        if w.how.server == "dumb":
            return
        if w.how.server == "no":
            r = b"Client is not authorized to connect to Server"
            self.send(struct.pack(">BBHHH", 0, len(r), 11, 0, (len(r) + 3) // 4) + pad(r))
            return
        self.base = w.rnd.randrange(3, 100) << 21
        while any(c is not self and c.mask(self.base) for c in w.clients if c.let_in):
            self.base = w.rnd.randrange(3, 100) << 21
        d = struct.pack(">IIIIHHBBBBBBBB4x", 5300, self.base, (1 << 21) - 1, 256, 4, 65535, 1, 1, 1, 1, 32, 32, 8, 255) + b"SGI " + bytes(8)
        d += struct.pack(">IIIIIHHHHHHIBBBB", ROOT, 33, 0, 1, 0, 1280, 1024, 300, 300, 1, 1, 34, 0, 0, 8, 0)
        self.send(struct.pack(">BxHHH", 1, 11, 0, len(d) // 4) + d)
        self.let_in = True

    def mask(self, n):
        return n & ~((1 << 21) - 1) == self.base

    def reply(self, b, body, more=b""):
        self.send(struct.pack(">BBHI", 1, b, self.seq & 0xffff, len(more) // 4) + body.ljust(24, b"\0") + more)

    def event(self, kind, body):
        self.send(struct.pack(">BxH", kind, self.seq & 0xffff) + body.ljust(28, b"\0"))

    def error(self, code, value, op):
        self.send(struct.pack(">BBHIHB", 0, code, self.seq & 0xffff, value, 0, op).ljust(32, b"\0"))

    def r1(self, depth, d):                                       # CreateWindow
        n, parent, x, y, wide, high, border, cls, visual, mask = struct.unpack(">IIhhHHHHII", d)
        need(self.mask(n) and n not in self.w.windows, "a window numbered %x", n)
        same((depth, parent, x, y, wide, high, border, cls, visual, mask), (0, ROOT, 0, 0, 1, 1, 0, 2, 0, 0), "the window")
        self.w.windows[n] = SimpleNamespace(client=self, props={}, gone=None)
        self.mine.add(n)

    def r16(self, only, d):                                       # InternAtom
        n, _ = struct.unpack(">HH", d[:4])
        same((len(d), d[4 + n:]), (4 + (n + 3 & ~3), bytes(-n % 4)), "InternAtom")
        name = d[4:4 + n].decode("latin-1")
        if only:
            need(name == "_SGI_FILEICON" or name.startswith("_SGI_ICON_HOST_") and 15 < n <= 270, "is there an atom %r?", name)
            self.w.sought.append(name)
            return self.reply(0, struct.pack(">I", self.w.atoms.get(name, 0)))
        self.reply(0, struct.pack(">I", self.w.atom(name)))

    def r20(self, delete, d):                                     # GetProperty
        n, prop, typ, start, most = struct.unpack(">IIIII", d)
        if World.new and n in (ROOT, MOTIF):
            same((delete, typ, start), (0, 0, 0), "GetProperty")
            p = self.w.desk.motif(n, next((k for k, v in self.w.atoms.items() if v == prop), None))
            v = p[2][:4 * most]
            return self.reply(p[1], struct.pack(">III", p[0], len(p[2]) - len(v), len(v) * 8 // p[1] if p[1] else 0), pad(v))
        same((delete, typ, start, n in self.mine), (1, 0, 0, True), "GetProperty")
        win = self.w.windows[n]
        p = win.props.get(prop)
        if p is None:
            return self.reply(0, bytes(12))
        v = p[2][:4 * most]
        self.reply(p[1], struct.pack(">III", p[0], len(p[2]) - len(v), len(v) * 8 // p[1]), pad(v))
        if len(v) == len(p[2]):
            del win.props[prop]
            if win.gone:
                self.w.later(self.w.rnd.uniform(0, self.w.how.lag), win.gone)

    def r23(self, b, d):                                          # GetSelectionOwner
        same(d, struct.pack(">I", self.w.atom("_SGI_ICON_DRAG")), "a selection")
        self.reply(0, struct.pack(">I", 0x1c00007 if self.w.desk.owns and not World.new else 0))

    def r24(self, b, d):                                          # ConvertSelection
        n, sel, target, prop, t = struct.unpack(">IIIII", d)
        a = self.w.atom
        same((n in self.mine, target, t), (True, a("_SGI_ICON" if World.new else "_SAVE"), 0), "ConvertSelection")
        desk = self.w.desk
        need(sel in ([a(p[0]) for p in desk.pairs] if World.new else [a("_SGI_ICON_DRAG")]), "the selection %d", sel)
        desk.wanted += 1
        if desk.owns and (not World.new or sel == a(desk.pair[0])):                               # (not if it was the last drag's)
            self.w.later(self.w.rnd.uniform(0, self.w.how.lag), lambda: self.w.desk.give(self, n, sel, target, prop))
        else:
            self.event(31, struct.pack(">IIIII", 1, n, sel, target, 0))

    def r31(self, b, d):                                          # GrabKeyboard
        n, t, mouse, keys = struct.unpack(">IIBBxx", d)
        same((n in self.mine, t, mouse, keys), (True, 0, 1, 1), "GrabKeyboard")
        need(not self.begged, "the keyboard asked for twice")
        self.begged = 1
        self.reply(1 if self.w.desk.keys else self.w.rnd.choice((3, 3, 0, 2, 4)), b"")

    def r32(self, b, d):                                          # UngrabKeyboard
        same((d, self.begged), (bytes(4), 1), "UngrabKeyboard")
        self.begged = 0


ROOT, MOTIF = 0x2c, 0x1800001


class Desk:
    """IRIX's desktop, with Motif, which drags its icons"""

    def __init__(self, w):
        self.w = w
        self.down = 0                                             # the buttons that IRIX has down
        self.owns = self.keys = self.drags = False                # it has the selection, the keyboard; it drags
        self.n = 0                                                # the press that is on
        self.drops, self.cancelled, self.begun, self.wanted = [], 0, 0, 0
        # 6.5's: the drags that Motif knows of: an atom's name, and when it began, or 0.  Some have never ended
        r = w.rnd
        self.pairs = [["_MOTIF_ATOM_%d" % k, r.choice((0, 0, r.randrange(1, 900)))] for k in range(r.choice((0, 1, 1, 2, 5, 120)))]
        self.pair, self.order = None, r.choice("BBl")

    def motif(self, n, what):
        """a property of the root's, or of Motif's window: its type, the bits of a piece of it, and its value"""
        w, how = self.w, self.w.how.motif
        if what == "_MOTIF_DRAG_WINDOW" and n == ROOT:
            return (0, 0, b"") if how == "no window" else (33, 8 if how == "bytes" else 32, struct.pack(">I", MOTIF))
        same((what, n), ("_MOTIF_DRAG_ATOMS", MOTIF), "a property")
        k, pairs, m = w.atom(what), self.pairs, ">" if self.order == "B" else "<"
        v = struct.pack(m + "cBHI", self.order.encode(), 0, len(pairs) + (how == "more"), 8 + 8 * len(pairs)) + b"".join(struct.pack(m + "II", w.atom(a), t) for a, t in pairs)
        if how == "beyond":                                       # (what comes after those that it says there are)
            v += struct.pack(m + "II", w.atom("_MOTIF_ATOM_999"), 0xffffffff)
        return {"no table": (0, 0, b""), "words": (k, 32, v), "short": (k, 8, v[:w.rnd.randrange(8)])}.get(how, (k, 8, v))

    def mouse(self, keys, place):
        was, self.down = self.down, keys
        if keys and not was:
            self.n += 1
            if self.w.icons is not None:
                self.w.later(self.w.how.begin, lambda n=self.n: self.n == n and self.down and self.begins())
        if was and not keys:
            self.n += 1
            if self.drags:
                self.drops.append(place)
                self.over()

    def begins(self):
        if not self.drags:
            self.owns = self.keys = self.drags = True
            self.begun += 1
            free = [p for p in self.pairs if not p[1]]
            if not free:
                self.pairs.append(["_MOTIF_ATOM_%d" % len(self.pairs), 0])
            self.pair = self.w.rnd.choice(free or self.pairs[-1:])
            self.pair[1] = 1000 + int(self.w.ms)

    def over(self, owns=False):
        self.owns, self.keys, self.drags = owns, False, False
        if self.pair and not owns:
            self.pair[1] = 0

    def escape(self):
        if not self.w.how.stuck:
            self.w.later(self.w.how.esc, self.cancel)

    def cancel(self):
        if self.drags:
            self.cancelled += 1
            self.over(self.w.how.stays)

    def give(self, client, n, sel, target, prop):
        """what it says of its icons, as the window n's property"""
        w, how = self.w, self.w.how.gives
        if how == "never" or n not in w.windows:
            return
        win = w.windows[n]
        told = lambda p: n in w.windows and client.event(31 | 0x80, struct.pack(">IIIII", 1, n, sel, target, p))
        if how == "no":
            return told(0)
        v = w.how.value if w.how.value is not None else b"".join(i.record(w.rnd) for i in w.icons)
        if how == "once":
            win.props[prop] = (target, 8, v)
            return told(prop)
        size = w.how.piece
        left = [v[k:k + size] for k in range(0, len(v), size)] + [b""]
        win.props[prop] = (w.atom("INCR"), 32, struct.pack(">I", len(v)))

        def piece():
            if left and n in w.windows:
                if how == "stops" and len(left) < 2:
                    return
                win.props[prop] = (target, 8, left.pop(0))
                if how == "again":
                    win.props[prop] = (w.atom("INCR"), 32, bytes(4))
        win.gone = piece
        told(prop)


# ── Windows: the shell's object for files, and where files are dropped ──────────────────────────

class Inner:
    """the shell's data object"""
    all, table = {}, None

    def __init__(self):
        self.mem = ctypes.create_string_buffer(16)
        quad(ctypes.addressof(self.mem)).value = ctypes.addressof(Inner.table)
        self.at, self.refs, self.paths, self.sets = ctypes.addressof(self.mem), 1, None, 0
        Inner.all[self.at] = self

    def query(self, iid, out):
        return E_NOINTERFACE

    def ref(self):
        self.refs += 1
        return self.refs

    def release(self):
        self.refs -= 1
        need(self.refs >= 0, "the shell's object let go too often")
        if not self.refs:
            del Inner.all[self.at]
        return self.refs

    def getdata(self, fmt, med):
        cf, ptd, aspect, index, tymed = struct.unpack("<H6xQIiI4x", ctypes.string_at(fmt, 32))
        if cf != 15 or self.paths is None:
            return 0x80040064
        d = struct.pack("<IiiII", 20, 0, 0, 0, 1) + "".join(p + "\0" for p in self.paths).encode("utf-16-le", "surrogatepass") + b"\0\0"
        h = k32.GlobalAlloc(0x42, len(d))
        ctypes.memmove(k32.GlobalLock(h), d, len(d))
        k32.GlobalUnlock(h)
        ctypes.memmove(med, struct.pack("<I4xQQ", 1, h, 0), 24)
        return 0

    def here(self, *a):
        return E_FAIL

    def setdata(self, fmt, med, ours):
        w = World.now
        cf, ptd, aspect, index, tymed = struct.unpack("<H6xQIiI4x", ctypes.string_at(fmt, 32))
        kind, h, unk = struct.unpack("<I4xQQ", ctypes.string_at(med, 24))
        need(ours == 1 and kind == tymed == 1 and (ptd, aspect, index, unk) == (0, 1, -1, 0), "SetData")
        if cf != 15:
            k32.GlobalFree(h)
            return 0
        self.sets += 1
        if self.sets in w.how.noset:
            return E_FAIL
        d = ctypes.string_at(k32.GlobalLock(h), k32.GlobalSize(P(h)))
        k32.GlobalUnlock(h)
        k32.GlobalFree(h)
        same(struct.unpack("<IiiII", d[:20]), (20, 0, 0, 0, 1), "DROPFILES")
        names, end, _ = d[20:20 + len(d) - 20 & ~1].decode("utf-16-le", "surrogatepass").partition("\0\0")
        need(end and names, "the paths: %r", d[20:100])
        self.paths = names.split("\0")
        return 0


def vtable(cls, *types):
    """functions with which the module can call an object of that class"""
    out = []
    for name, *t in types:
        def f(this, *a, name=name):
            try:
                return getattr(cls.all[this], name)(*a)
            except Exception as e:
                World.now.note(e)
                return E_FAIL
        out.append(ctypes.WINFUNCTYPE(U, P, *t)(f))
    cls.keep = out
    cls.table = (P * len(out))(*[ctypes.cast(f, P) for f in out])


vtable(Inner, ("query", P, P), ("ref",), ("release",), ("getdata", P, P), ("here", P, P), ("here", P), ("here", P, P), ("setdata", P, P, I), ("here", U, P), ("here", P, U, P, P), ("here", U), ("here", P))


def files_at(p):
    """a file or a folder that is there: what is in it, by its path from there"""
    if not os.path.isdir(long(p)):
        with open(long(p), "rb") as f:
            return f.read()
    return {n: files_at(p + "\\" + n) for n in os.listdir(long(p))}


class Target:
    """where files can be dropped in Windows.  kind: "folder", one of Explorer's; "slow folder": one that doesn't copy on a thread of its
    own; "program": one that opens them, and again later; "refuses": one that takes them, and then doesn't; "nothing": no place for files"""

    def __init__(self, w, kind):
        self.w, self.kind = w, kind

    def over(self, obj):
        return (0 if self.kind == "nothing" else COPY) | self.w.rnd.choice((0, 0, SCROLL))

    def paths(self, obj):
        fmt, med = ctypes.create_string_buffer(struct.pack("<H6xQIiI4x", 15, 0, 1, -1, 1)), ctypes.create_string_buffer(24)
        same(method(obj, 3, P, P)(obj, fmt, med), 0, "GetData")
        _, h, _ = struct.unpack("<I4xQQ", med.raw[:24])
        d = ctypes.string_at(k32.GlobalLock(h), k32.GlobalSize(P(h)))
        k32.GlobalUnlock(h)
        k32.GlobalFree(h)
        return d[20:20 + len(d) - 20 & ~1].decode("utf-16-le", "surrogatepass").partition("\0\0")[0].split("\0")

    def reads(self, paths):
        need(len(set(p.lower() for p in paths)) == len(paths), "a path twice: %r", paths)
        return [(p.rpartition("\\")[2], files_at(p)) for p in paths]

    def drop(self, obj):
        w = self.w
        if self.kind == "refuses":
            return 0
        if self.kind != "folder":                                 # (nobody can know whether it needs them once more: they stay)
            if self.kind == "slow folder":
                w.block(w.rnd.uniform(1, 500))
            paths = self.paths(obj)
            w.got.append((self.kind, self.reads(paths)))
            w.kept.update(p.partition("\\b2r\\")[2].partition("\\")[0] for p in paths)
            w.later(w.rnd.uniform(0, 5000), lambda: self.reads(paths))
            return COPY
        out = P()
        same(method(obj, 0, P, P)(obj, IID_ASYNC, ctypes.byref(out)), 0, "QueryInterface")
        a, yes = out.value, U(7)
        same((method(a, 4, P)(a, ctypes.byref(yes)), yes.value), (0, 1), "GetAsyncMode")
        same((method(a, 6, P)(a, ctypes.byref(yes)), yes.value), (0, 0), "InOperation")
        same(method(a, 5, P)(a, None), 0, "StartOperation")
        same((method(a, 6, P)(a, ctypes.byref(yes)), yes.value), (0, 1), "InOperation")
        need(method(obj, 1)(obj) > 1, "AddRef")

        def reads(paths):
            w.got.append((self.kind, self.reads(paths)))
            w.called(done)

        def begins():
            paths = self.paths(obj)
            w.later(w.rnd.uniform(0, w.how.explorer), lambda: reads(paths))

        def done():
            h = k32.GlobalAlloc(0x42, 4)
            same(method(obj, 7, P, P, I)(obj, struct.pack("<H6xQIiI4x", 0xc123, 0, 1, -1, 1), struct.pack("<I4xQQ", 1, h, 0), 1), 0, "SetData")
            method(a, 2)(a)
            method(obj, 2)(obj)
        w.later(w.rnd.uniform(0, 30), lambda: w.called(begins))
        return w.rnd.choice((0, COPY))


class Explorer(Target):
    """a real folder of Windows': its own drop target, which copies on a thread of its own"""

    def __init__(self, w, kind):
        super().__init__(w, kind)
        self.folder, item, f, t = tempfile.mkdtemp(prefix="to", dir=base), P(), P(), P()
        shell.SHParseDisplayName(W(self.folder), None, ctypes.byref(item), 0, None)
        shell.SHBindToObject(None, item, None, IID_FOLDER, ctypes.byref(f))
        same(method(f.value, 8, P, P, P)(f.value, None, IID_TARGET, ctypes.byref(t)), 0, "CreateViewObject")
        self.t, self.entered = t.value, False

    def over(self, obj):
        effect = U(COPY)
        if self.entered:
            same(method(self.t, 4, U, ctypes.c_int64, P)(self.t, L, 0, ctypes.byref(effect)), 0, "DragOver")
        else:
            same(method(self.t, 3, P, U, ctypes.c_int64, P)(self.t, obj, L, 0, ctypes.byref(effect)), 0, "DragEnter")
        self.entered = True
        return effect.value

    def drop(self, obj):
        effect = U(COPY)
        same(method(self.t, 6, P, U, ctypes.c_int64, P)(self.t, obj, 0, 0, ctypes.byref(effect)), 0, "Drop")
        self.w.called(self.waits)
        return effect.value

    def waits(self):
        """until it has let go of the object: then a thread of B2R's deletes the files"""
        w, msg = self.w, ctypes.create_string_buffer(64)
        was, end = len(w.tasks), time.perf_counter() + 20
        while len(w.tasks) == was:
            need(time.perf_counter() < end, "Explorer isn't done: %r", os.listdir(self.folder))
            while user.PeekMessageW(msg, None, 0, 0, 1):
                user.DispatchMessageW(msg)
            time.sleep(.001)
        method(self.t, 2)(self.t)
        w.got.append((self.kind, sorted(files_at(self.folder).items())))


# ── the world ───────────────────────────────────────────────────────────────────────────────────

class Task:
    """a thread of B2R's: it runs when it has the turn"""

    def __init__(self, w, body):
        self.w, self.body, self.turn = w, body, threading.Semaphore(0)
        self.at, self.ready = w.ms, None
        w.tasks.append(self)
        threading.Thread(target=self.go, daemon=True).start()

    def go(self):
        self.turn.acquire()
        try:
            self.body()
        except Exception as e:
            self.w.note(e)
        self.w.tasks.remove(self)
        self.w.next(None)


HOW = dict(server="yes", lag=3, chunk=1 << 20, cut_up=None, cut_down=None, deaf=None, spoil=None,      # IRIX's X server
           begin=60, esc=20, stuck=False, stays=False, gives="once", value=None, piece=1000, motif="",  # its desktop
           copy=30, each=1, says=(), queue=True,                                                        # the copier
           explorer=200, noset=(), noobject=False, nodrag=False, missing="", blind=False, front=True, shell=False,      # Windows (shell: its own object for files)
           threads=10 ** 9, posts=10 ** 9, leaves=False)                                                # (... that so many can be had; a folder may be left)


class World:
    now = None
    new = False                                                   # the desktop is 6.5's

    def __init__(self, seed=0):
        World.now = self
        self.rnd = random.Random("%s %s" % (SEED, seed))
        self.m = Module()
        self.temp = tempfile.mkdtemp(prefix="t", dir=base)
        self.boot = self.rnd.choice((1 << 33, 0xffffffff - 20000, 77))
        self.ms, self.proc, self.told = 0, None, 0
        self.number = self.handle = 0
        self.desk, self.scripted, self.kept = None, False, set()

    def close(self):
        self.m.close()
        rmtree(self.temp)

    def run(self, person, icons=(), desk=None, **how):
        """a person does something, until nothing happens any more.  icons: what they drag in IRIX; None: no icons there"""
        need(not set(how) - set(HOW), "what is %s?", set(how) - set(HOW))
        self.how = SimpleNamespace(**{**HOW, **how})
        self.icons = icons if icons is None or len(icons) else [Icon("/usr/people/guest/%s" % n) for n in ("a", "Makefile", "two words")]
        self.tasks, self.timers, self.order, self.queue, self.extra = [], [], 0, [], {}
        self.trouble, self.log, self.got, self.jobs, self.asked, self.sought = [], [], [], {}, [], []
        self.clients, self.windows, self.atoms, self.handles = [], {}, {}, set()
        for n in ("_SGI_FILEICON", "_SGI_ICON_HOST_" + OWN) if self.new else ():
            self.atom(n)
        self.btn, self.place, self.told = 0, "in", 0              # the mouse, and what messages have told of its buttons
        self.captured, self.btns, self.guest = True, 0, 0         # the window: whether it has the mouse, the buttons that it goes by, and those that IRIX has,
        self.left, self.stuck = 0, 0                              # those with which the cursor was let out, and those that stayed down then
        self.ole, self.outs, self.rest, self.steps = None, 0, False, 0
        self.follows = False                                      # Windows' drag has the mouse: no click comes to another window of this program's
        if not desk:
            desk = self.desk if self.desk and not (self.desk.drags or self.desk.owns or self.desk.down) else Desk(self)
        self.desk = desk
        self.desk.drops, self.desk.cancelled, self.desk.begun, self.desk.wanted = [], 0, 0, 0
        self.m.press.value &= ~7
        self.finished = threading.Event()
        self.ui = Task(self, self.loop)
        self.act(person(self))
        self.t0 = self.ms
        self.next(None)
        if not self.finished.wait(60):
            self.stop("it hangs")
        self.settled()
        return self

    def note(self, e):
        tb = [f for f in traceback.extract_tb(e.__traceback__) if f.name not in ("need", "same", "g")]
        self.trouble.append("%s: %s (%s)" % (type(e).__name__, e, ", ".join("%s %d" % (f.name, f.lineno) for f in tb[-3:])))
        if len(self.trouble) > 50:
            self.stop("too much of it")

    def stop(self, why):
        print("%s, %d ms: %s" % (why, self.ms, self.trouble[:3]), flush=True)
        os._exit(3)

    def settled(self):
        """nothing is left of it"""
        need(not self.trouble, "%s", "; ".join(self.trouble[:3]))
        same(self.m.crooked.value, 0, "calls with a crooked stack")
        same((self.left, self.captured or not self.guest or self.stuck > 0), (0, True), "the button")
        need(all(c.closed for c in self.clients), "a connection is left open")
        same(self.handles, set(), "handles")
        same(self.m.blocks.value, 0, "blocks of memory")
        need(not Inner.all, "the shell's object is left")
        same(self.there() if not self.how.leaves else 0, sorted(self.kept) if not self.how.leaves else 0, "the folders that are left")
        need(not (self.desk.drags or self.stuck) or STUCK in self.log, "IRIX still drags, or has the button down")
        need(self.steps < 40000, "%d steps", self.steps)

    def there(self):
        d = os.path.join(self.temp, "b2r")
        return sorted(os.listdir(d)) if os.path.isdir(d) else []

    # time, and whose turn it is
    def later(self, ms, f):
        self.order += 1
        self.timers.append((self.ms + max(0, ms), self.order, f))

    def block(self, ms, ready=None):
        """this thread waits so long, or until ready() says that it needn't; what others do meanwhile"""
        t = self.task
        t.at, t.ready = self.ms + ms, ready
        self.next(t)
        t.ready = None

    def next(self, me):
        while True:
            who, at = None, INF
            for t in self.tasks:
                a = self.ms if t.ready and t.ready() else max(t.at, self.ms)
                if a < at or a == at < INF and self.rnd.random() < .5:
                    who, at = t, a
            if self.timers:
                e = min(self.timers, key=lambda e: e[:2])
                if e[0] < at or e[0] == at and self.rnd.random() < .5:
                    self.timers.remove(e)
                    self.ms = max(self.ms, e[0])
                    try:
                        e[2]()
                    except Exception as x:
                        self.note(x)
                    continue
            if not self.tasks:
                self.finished.set()
                return
            self.steps += 1
            if at == INF:
                self.rest, who = True, self.ui
            else:
                self.ms = at
            if self.ms - self.t0 > 600000 or self.steps > 400000:
                self.stop("no end")
            if who is me:
                return
            self.task = who
            who.turn.release()
            if me:
                me.turn.acquire()
            return

    def GetTickCount64(self):
        return int(self.ms) + self.boot

    def Sleep(self, ms):
        need(0 < ms <= 250 and self.task is not self.ui, "asleep for %d ms", ms)
        self.block(ms)

    def CreateThread(self, sec, stack, start, param, flags, tid):
        same((sec, stack, flags, tid), (None, 0, 0, None), "CreateThread")
        if self.how.threads <= 0:
            return 0
        self.how.threads -= 1
        Task(self, lambda: ctypes.WINFUNCTYPE(U, P)(start)(param))
        self.handle += 1
        self.handles.add(0x500 + self.handle)
        return 0x500 + self.handle

    def CloseHandle(self, h):
        need(h in self.handles, "the handle %x closed", h or 0)
        self.handles.remove(h)
        return 1

    # B2R's other modules
    def atom(self, name):
        return self.atoms.setdefault(name, 70 + 3 * len(self.atoms))

    def link_open(self, port):
        same(port, 6000, "the port")
        if self.how.server == "none":
            return 0
        self.clients.append(Client(self))
        return self.clients[-1].at

    def client(self, c):
        for x in self.clients:
            if x.at == c:
                need(not x.closed, "a connection that is closed")
                return x
        raise Bad("no connection of ours")

    def link_put(self, c, p, n):
        x = self.client(c)
        n = min(n, self.rnd.randint(1, self.how.chunk))
        if x.get(T_STATE) != OPEN or x.get(T_EOF):
            return 0
        x.take(ctypes.string_at(p, n))
        return n

    def link_get(self, c, p, n):
        x = self.client(c)
        n = min(n, len(x.down), self.rnd.randint(1, self.how.chunk))
        ctypes.memmove(p, bytes(x.down[:n]), n)
        del x.down[:n]
        return n

    def link_shut(self, c):
        self.client(c).shut = True

    def link_close(self, c):
        x = self.client(c)
        x.closed = True
        need(not x.begged or x.get(T_STATE) == DEAD or x.get(T_EOF), "the keyboard isn't let go")
        x.over()

    def link_wait(self, c, seen, ms):
        x = self.client(c)
        need(0 < ms <= 100 and self.task is not self.ui, "waiting for %d ms", ms)
        self.block(ms, lambda: x.get(T_NEWS) != seen)

    def drop_say(self, text):
        self.log.append(text)

    # the copier
    def copy_new(self, n):
        j = self.m.lib.os_valloc(n + J_SIZE + 8)
        if j:
            quad(j + J_WIN).value = j + J_SIZE
        return j

    def copy_name(self, name, n, room):
        s = windows_name(ctypes.string_at(name, n).decode("latin-1")).encode("utf-16-le") + b"\0\0"
        ctypes.memmove(room, s, len(s))

    def copy_queue(self, j):
        same((word(j + J_KIND).value, word(j + J_FLAGS).value, ctypes.string_at(j + J_USER), quad(j + J_GLOBS).value), (OUT, BOTH, b"", 0), "what is to be copied")
        same(quad(j + J_HWND).value, 0 if self.scripted else B2R, "for whom")
        job = SimpleNamespace(win=ctypes.wstring_at(quad(j + J_WIN).value), dir=ctypes.string_at(j + J_DIR).decode("latin-1"), names=[], answer=0, over=False)
        at = quad(j + J_NAMES).value
        while s := ctypes.string_at(at):
            job.names.append(s.decode("latin-1"))
            at += len(s) + 1
        self.m.lib.os_vfree(j)
        if not self.how.queue:
            return 0
        need(all(x.answer for x in self.jobs.values()), "two copies at once")
        need(job.names and job.dir.startswith("/") and len(job.dir) < 1024, "the folder %r", job.dir)
        need(sum(len(n) + 1 for n in job.names) <= 8192 or len(job.names) == 1, "%d names at once", len(job.names))
        low = [windows_name(n).lower() for n in job.names]
        need(self.scripted or len(set(low)) == len(low), "two of them are the same to Windows: %r", job.names)
        need(all("\n" not in n and "/" not in n and n not in (".", "..") for n in job.names + [job.dir.replace("/", "")]), "names: %r", job.names)
        self.number += 1
        self.jobs[self.number] = job
        says = self.how.says[len(self.jobs) - 1] if len(self.jobs) <= len(self.how.says) else DONE
        names = list(job.names)
        if says in (PART, STOPPED):
            names = names[:len(names) // 2]
        elif says != DONE:
            names = []

        def step():
            if job.answer:
                return
            if not os.path.isdir(long(job.win)):
                job.answer = CANTWRITE | 3 << 16
            elif names:
                n = names.pop(0)
                self.copies(job.win, job.dir.rstrip("/") + "/" + n, n)
                self.later(self.rnd.uniform(0, 2 * self.how.each), step)
            else:
                job.answer = says | (self.rnd.randrange(1 << 16) << 16 if says == CANTWRITE else 0)
        self.later(self.rnd.uniform(0, 2 * self.how.copy), step)
        return self.number

    def copies(self, win, path, name):
        """a file or folder of IRIX's comes to a folder of Windows'"""
        first, k = long(win) + "\\" + windows_name(name), 0
        p = first
        while os.path.exists(p):
            need(self.scripted, "%s is there already", p)
            k += 1
            p = first + "~%d" % k
        if any(i.folder and whole(i.path) == path for i in self.icons):
            os.makedirs(p + "\\in it\\empty")
            with open(p + "\\a file", "wb") as f:
                f.write(body(path))
            return
        with open(p, "wb") as f:
            f.write(body(path))
        if self.rnd.random() < .2:
            os.chmod(p, stat.S_IREAD)

    def copy_answer(self, n):
        return self.jobs[n].answer

    def copy_stop(self, n):
        job = self.jobs[n]
        job.answer = job.answer or STOPPED

    # B2R's window (gfx/screen.asm), and the person's hand
    def hand(self, place=None, down=0, up=0, push=False):
        if place:
            need(not self.captured or place in ("in", "edge"), "the cursor can't leave the window")
            self.place = place
        self.btn = self.btn & ~up | down
        self.post(B2R, WM_MOUSE, (self.place, self.btn, push))

    def escape(self):
        self.post(B2R, WM_KEYDOWN, None)

    def post(self, hwnd, msg, what):
        self.order += 1
        self.extra[self.order] = what
        self.queue.append((hwnd, msg, ESC if msg == WM_KEYDOWN else 0, self.order))

    def called(self, f):
        """another program calls one of our objects: on the window's thread, when that looks at its messages"""
        self.post(B2R, WM_CALL, f)

    def push(self, every=16, times=200):
        """the mouse pushes on at the edge with the button held, until the cursor is let out"""
        for _ in range(times):
            if not self.captured:
                return
            self.hand("edge", push=True)
            yield every

    def act(self, person):
        def step():
            try:
                ms = next(person)
            except StopIteration:
                return
            except Exception as e:
                self.note(e)
                self.hand(up=self.btn)
                return
            self.later(ms, step)
        self.later(0, step)

    def in_window(self):
        need(self.task is self.ui, "that is the window's thread's")

    def pressed(self, keys):
        self.m.press.value = (self.m.press.value if self.btns else self.m.press.value + 8) & ~7 | keys
        self.btns = keys

    def buttons(self, keys):
        if keys != self.btns:
            self.pressed(keys)
            self.guest = keys
            self.desk.mouse(keys, self.place)

    def mouse(self, place, keys, push):
        """what the window does with a message of the mouse's"""
        was, self.told = self.told, keys
        if self.follows:
            return
        if self.captured:
            self.buttons(keys)
            if push and place == "edge" and self.btns:
                self.m.lib.out_push(B2R)
        elif not self.left and keys & ~was and OVER.get(place, 0) > 1:          # (the click that takes the mouse isn't IRIX's, but one that has stayed down there goes on with it)
            self.captured, self.btns = True, 0
            if self.stuck:
                self.pressed(self.stuck)
                self.stuck = 0

    def scr_leave(self):
        self.in_window()
        need(not self.left and not self.ole, "let out twice")
        if not self.captured or not self.btns or self.place != "edge":
            return 0
        self.captured, self.left, self.btns = False, self.btns, 0
        self.outs += 1
        return 1

    def scr_return(self):
        self.in_window()
        need(self.left and not self.captured and not self.ole and OVER.get(self.place, 0) > 1, "back in the window, at %s", self.place)
        if not self.how.front:
            return 0
        self.captured, self.btns, self.left = True, self.left, 0
        self.buttons(self.btn)
        return 1

    def scr_let_go(self):
        self.in_window()
        need(self.left and (not self.desk.drags or self.how.spoil), "the button goes up while IRIX drags")
        self.desk.mouse(0, "edge")
        self.left = self.guest = 0
        self.m.press.value &= ~7

    def scr_keep(self):
        self.in_window()
        need(self.left, "what is to be kept?")
        self.stuck, self.left = self.left, 0
        self.m.press.value &= ~7

    def scr_over(self):
        return OVER.get(self.place, 0)

    def scr_pressed(self):
        return self.btn

    # Windows
    def loop(self):
        """the window's thread"""
        while True:
            self.block(INF, lambda: self.queue)
            if self.rest:
                return
            self.deliver(*self.queue.pop(0))

    def deliver(self, hwnd, msg, wp, lp):
        self.in_window()
        if hwnd == OURS:
            return self.proc(hwnd, msg, wp, lp)
        same(hwnd, B2R, "a message's window")
        if msg == WM_SCR_ESC:
            return self.desk.escape()
        what = self.extra.pop(lp)
        if msg == WM_CALL:
            what()
        elif msg == WM_MOUSE:
            self.mouse(*what)
        elif msg == WM_KEYDOWN and self.captured:
            self.desk.escape()

    def RegisterClassExW(self, wc):
        need(self.proc is None or word(wc).value == 80, "a WNDCLASSEXW")
        same(ctypes.wstring_at(quad(wc + 64).value), "b2r_dragout", "the class")
        self.proc = ctypes.WINFUNCTYPE(P, P, U, P, P)(quad(wc + 8).value)
        return 0xc001

    def CreateWindowExW(self, ex, cls, title, style, x, y, wide, high, parent, menu, inst, param):
        self.in_window()
        same((cls, style, parent), ("b2r_dragout", 0, HWND_MESSAGE), "our window")
        return OURS if self.how.missing != "window" else 0

    def DefWindowProcW(self, hwnd, msg, wp, lp):
        return 0

    def PostMessageW(self, hwnd, msg, wp, lp):
        need(hwnd in (OURS, B2R), "a message for window %x", hwnd or 0)
        self.how.posts -= 1
        if self.how.posts == 0:
            return 0
        self.queue.append((hwnd, msg, wp or 0, lp or 0))
        return 1

    def PeekMessageW(self, at, hwnd, low, high, remove):
        same((hwnd, low, high, remove), (None, 0, 0, 1), "PeekMessage")
        if self.task is not self.ui:
            need(self.scripted, "a copy on another thread")
            return 0
        if self.ole and self.rnd.random() < .05:
            self.ole()                                            # (it asks again, from a timer's message)
        if not self.queue:
            return 0
        hwnd, msg, wp, lp = self.queue.pop(0)
        ctypes.memmove(at, struct.pack("<QI4xQQ", hwnd, msg, wp, lp), 32)
        return 1

    def DispatchMessageW(self, at):
        return self.deliver(*struct.unpack("<QI4xQQ", ctypes.string_at(at, 32)))

    def ReleaseCapture(self):
        self.in_window()
        need(self.ole, "somebody else's")
        self.follows = False
        return 1

    def MsgWaitForMultipleObjects(self, n, handles, both, ms, mask):
        need((n, handles, both, mask) == (0, None, 0, 0x4ff) and 0 < ms <= 100, "waiting for messages")
        need(not self.follows, "nobody can stop the copy with the mouse, or close its message: Windows' drag has it")
        self.block(ms, (lambda: self.queue) if self.task is self.ui else None)
        return 0

    def GetTempPathW(self, n, room):
        s = (self.temp + "\\").encode("utf-16-le") + b"\0\0"
        need(n * 2 >= len(s), "room for %d characters", n)
        ctypes.memmove(room, s, len(s))
        return len(s) // 2 - 1

    def ole_fn(self, name):
        same(name, b"OleInitialize", "a function of ole32's")
        return ctypes.cast(WINDOWS["init"], P).value if self.how.missing != "OleInitialize" else 0

    def LoadLibraryExA(self, name, file, flags):
        same((name, file, flags), (b"shell32.dll", None, 0x800), "LoadLibraryEx")
        return 0x7ff80000 if self.how.missing != "shell32.dll" else 0

    def GetProcAddress(self, lib, name):
        return ctypes.cast(WINDOWS[name.decode()], P).value if self.how.missing != name.decode() else 0

    def init(self, zero):
        self.in_window()
        if self.how.shell:
            ole.OleInitialize(None)
        return 0 if self.how.missing != "init" else E_FAIL

    def SHCreateDataObject(self, folder, n, items, inner, iid, out):
        same((folder, n, items, inner, ctypes.string_at(iid, 16)), (None, 0, None, None, IID_DATA.raw[:16]), "SHCreateDataObject")
        if self.how.noobject:
            return E_FAIL
        if self.how.shell:
            return shell.SHCreateDataObject(None, 0, None, None, P(iid), P(out))
        quad(out).value = Inner().at
        return 0

    def SHDoDragDrop(self, hwnd, obj, src, effects, out):
        """Windows' drag, as OLE has it: until the source says that it is over"""
        self.in_window()
        same((hwnd, effects, bool(self.ole)), (None, COPY, False), "SHDoDragDrop")
        if self.how.nodrag:
            return E_FAIL
        for iid, yes in ((IID_SOURCE, True), (IID_UNKNOWN, True), (IID_OTHER, False)):
            p = P(1)
            same((method(src, 0, P, P)(src, iid, ctypes.byref(p)), p.value), (0, src) if yes else (E_NOINTERFACE, None), "QueryInterface")
            if yes:
                method(src, 2)(src)
        for iid, yes in ((IID_DATA, True), (IID_UNKNOWN, True), (IID_OTHER, False), (IID_SOURCE, False)):
            p = P(1)
            same((method(obj, 0, P, P)(obj, iid, ctypes.byref(p)), p.value), (0, obj) if yes else (E_NOINTERFACE, None), "QueryInterface")
            if yes:
                method(obj, 2)(obj)
        paths = Target(self, "").paths(obj)                       # (programs are told them while the files pass over)
        if not self.how.spoil:
            same([p.rpartition("\\")[2] for p in paths], [windows_name(whole(i.path).rpartition("/")[2]) for i in self.icons if i.goes], "the names")
        ask, feed = method(src, 3, I, U), method(src, 4, U)
        keys, place, esc, effect, target, begun = self.told, None, 0, 0, None, False
        mk = lambda k: (0 if self.how.blind else k & L | (k & R) >> 1 | (k & M) << 3) | self.rnd.choice((0, 4, 8, 32))          # (MK_*, with Shift and Control)
        self.ole = lambda: same((ask(src, 0, mk(keys)), feed(src, 0)), (0, S_CURSORS), "asked while the files are copied")
        self.follows = True
        while True:
            self.block(55 if begun else INF, lambda: self.queue)
            need(not self.rest, "a drag without an end")
            if self.queue:
                m = self.queue.pop(0)
                if m[1] == WM_MOUSE:
                    place, keys, _ = self.extra.pop(m[3])
                    self.told = keys
                elif m[1] == WM_KEYDOWN:
                    self.extra.pop(m[3])
                    esc = 1
                else:
                    self.deliver(*m)
                    continue
                begun = True
            if not begun:
                continue
            r = ask(src, esc, mk(keys))
            if r:
                break
            kind = (place or "").partition(":")[2]
            if not target or target.kind != kind:
                target = (Explorer if kind == "Explorer" else Target)(self, kind) if kind else None
            effect = target.over(obj) if target else 0
            same(feed(src, effect), S_CURSORS, "GiveFeedback")
        self.ole, self.follows = None, False
        need(r in (S_DROP, S_CANCEL), "QueryContinueDrag: %x", r)
        done = 0
        if r == S_DROP:
            need(effect & COPY, "a drop where nothing takes it")
            done = target.drop(obj)
        word(out).value = done
        return r

    # a script (host/control.asm)
    def ask(self, what, data=b""):
        room = ctypes.create_string_buffer(data, len(data) + 1)
        return self.m.lib.out_request(ctypes.create_string_buffer(struct.pack("<QI4xQ", what, len(data), ctypes.addressof(room))))

    # what came of it
    def copied(self, *kinds, part=False):
        """all that can go has come there, whole"""
        want = [(windows_name(whole(i.path).rpartition("/")[2]), i) for i in self.icons if i.goes]
        want = [(n, {"in it": {"empty": {}}, "a file": body(whole(i.path))} if i.folder else body(whole(i.path))) for n, i in want]
        same([k for k, _ in self.got], list(kinds), "where they were dropped")
        for _, files in self.got:
            need(files == want if not part else files and all(f in want for f in files), "what came: %s, not %s", str(files)[:300], str(want)[:300])
        need(part or len(self.jobs) == lots(self.icons) * len(kinds), "%d copies, not %d", len(self.jobs), lots(self.icons))
        return self

    def ended(self, cancelled=1, drops=(), log=()):
        """IRIX's side of it"""
        same((self.desk.cancelled, self.desk.drops), (cancelled, list(drops)), "IRIX's drags")
        same(self.log, list(log), "the log")
        return self

    def nothing(self):
        same((self.got, len(self.jobs)), ([], 0), "what was copied")
        return self


SIGNS2 = dict(init=(U, P), SHCreateDataObject=(U, P, U, P, P, P, P), SHDoDragDrop=(U, P, P, P, U, P))
WINDOWS = {n: ctypes.WINFUNCTYPE(*t)(guard(n)) for n, t in SIGNS2.items()}


# ── persons ─────────────────────────────────────────────────────────────────────────────────────

def drags(*way, b=L, wait=(20, 400), every=16, times=250):
    """a person who drags icons out of the window, along a way of places, and lets go at its end"""
    def person(w):
        w.hand("in", down=b)
        yield w.rnd.uniform(*wait)
        yield from w.push(every, times)
        need(not w.captured, "the cursor isn't let out")
        for p in way:
            for _ in range(w.rnd.randrange(1, 5)):
                w.hand(p)
                yield w.rnd.uniform(5, 40)
        w.hand(up=b)
    return person


def tries(target, times=60):
    """... who gives up if the cursor isn't let out, and lets go where the icons came from"""
    def person(w):
        w.hand("in", down=L)
        yield 150
        yield from w.push(times=times)
        if w.captured:
            w.hand("in")
            yield 20
            w.hand(up=L)
            return
        for _ in range(3):
            w.hand(target)
            yield 30
        w.hand(up=L)
    return person


TAKERS = ("folder", "slow folder", "program")
X = "b2r: files can't be dragged out of the window: "
STUCK = "b2r: the drag in IRIX didn't end: its icons drop where the next click in the window is"
NODRAG = "b2r: Windows' drag and drop doesn't work"


def stays(n):
    return ["b2r: stays in IRIX, as only files of this machine can be dragged out: %d icon%s" % (n, "s" * (n != 1))] if n else []


# ── the tests ───────────────────────────────────────────────────────────────────────────────────

def t_out():
    """out of the window, over this and that, and dropped: in a folder, on a program; one drag after another"""
    w = World()
    for _ in range(60):
        r, target = w.rnd, w.rnd.choice(TAKERS)
        way = [r.choice(("none", "frame", "out:nothing", "out:refuses", "out:program")) for _ in range(r.randrange(4))] + ["out:" + target]
        w.run(drags(*way, b=r.choice((L, L, L, M))), chunk=r.choice((1 << 20, 50, 7)), lag=r.choice((0, 3, 60)), begin=r.choice((0, 60, 300)), esc=r.choice((0, 20, 200)),
              copy=r.choice((0, 30, 2000)), explorer=r.choice((0, 200, 3000)))
        w.copied(target).ended()
        same(w.outs, 1, "how often the cursor was let out")
    need(w.kept, "no program has had any")
    w.close()


def t_icons():
    """what can go, and what can't: names of every kind"""
    names = ["plain", "with a blank", " front", "end ", 'a"b', '"', '""', '"x', 'x"', '" "', 'two ""quotes""', "tab\there", "\x01\x02", "\x0b", "\r", "bell\x07 and blank", "a:b", "Name:x", "Category:File", "caf\xe9", "\xa0", "\xff",
             "con", "com1.txt", "dot.", "...", ".hidden", "-rf", "*", "?", "[a]", "$HOME", "`x`", "it's", "a\\b", "x" * 255, "#", "~", "{a}", ";"]
    w = World()
    for folder in ("/usr/people/guest", "/", "/a b/c\"d", "/" + "/".join(["d" * 200] * 4), "/Name:x y"):
        icons = [Icon(folder.rstrip("/") + "/" + n, folder=n in ("plain", "caf\xe9"), host="" if n == "a:b" else None) for n in names]
        w.run(drags("out:folder"), icons).copied("folder").ended()
        for i in w.rnd.sample(icons, 12):
            w.run(drags("out:folder"), [i]).copied("folder").ended()
    no = [Icon(p, goes=False, **k) for p, k in (
        ("/printer", dict(kind="Printer")), ("/dev/x", dict(kind="DeviceFile")), ("/a/b", dict(kind="")), ("/a/b", dict(kind="Files")), ("/a/b", dict(kind="Person")), ("/usr/people/guest/x", dict(host="other")),
        ("/a b", dict(host="an other")), ("/a/b", dict(host='"other')), ("/a/b", dict(host='an "other"')), ("relative", {}), ("", {}), ("/", {}), ("//", {}), (None, {}), ("/a/new\nline", {}), ("/a/..", {}), ("/a/.", {}), ("/a/" + "x" * 256, {}), ("/" + "d" * 1023 + "/x", {}),
        ("", dict(raw=b"nothing but words")), ("", dict(raw=b":")))]
    yes = [Icon("/usr/people/guest/a/"), Icon("/usr/people/guest/b//", folder=True), Icon("/" + "d" * 1022 + "/x"), Icon("/usr/people/guest/..."), Icon("/usr/people/guest/.a")]
    w.run(drags("out:folder"), yes).copied("folder").ended()
    w.run(drags("out:folder"), yes + no).copied("folder").ended(log=stays(len(no)))
    for i in no:
        w.run(drags("out:folder"), [i, yes[0]]).copied("folder").ended(log=stays(1))
        w.run(tries("out:folder"), [i]).nothing().ended(0, ["in"], stays(1))
    blank = [Icon("", raw=b, goes=False) for b in (b"", b"  ")]   # (these are nothing at all)
    w.run(drags("out:folder"), [blank[0], yes[0], blank[1]]).copied("folder").ended()
    w.close()


def t_several():
    """of several folders, more than one copy can take, or with names that are the same to Windows: in as few copies as can be"""
    w = World()
    for n, paths in ((1, ("/a/x", "/a/y")), (2, ("/a/x", "/b/x")), (2, ("/a/x", "/b/y", "/a/z", "/b/x")), (2, ("/a/Makefile", "/a/makefile", "/a/b")), (3, ("/a/MAKEFILE", "/a/makefile", "/a/b", "/a/Makefile")),
                     (2, ("/a/\xc9", "/a/\xe9")), (1, ("/a/\xd7", "/a/\xf7", "/a/\xdf", "/a/\xff")), (2, ("/a/a:b", "/a/a?b")), (2, ("/a/con", "/a/_con")), (2, ("/x", "/a/x")), (2, ("/ab/x", "/a/x")), (2, ("/a/b/x", "/a/x")),
                     (1, ("/a/[", "/a/{")), (1, ("/a/@", "/a/`")), (5, ["/%d/x" % k for k in range(5)])):
        w.run(drags("out:folder"), [Icon(p) for p in paths]).copied("folder").ended()
        same(len(w.jobs), n, "the copies of %s", paths)
    for many, size in ((600, 14), (100, 200), (34, 255)):
        w.run(drags("out:folder"), [Icon("/usr/people/guest/%0*d" % (size, k)) for k in range(many)], each=0).copied("folder").ended()
    w.run(drags("out:folder"), [Icon("/%d/%s" % (k % 7, "%s%d" % (n, k // 7))) for k in range(60) for n in ("a", "A", "b")], each=0).copied("folder").ended()
    for _ in range(12):
        r = w.rnd
        paths = {"/" + "/".join(r.choice(("a", "b", "B", "c" * 250)) for _ in range(r.randrange(1, 4))) + "/" + r.choice("xXyYzZ:?") * r.choice((1, 1, 2, 200)) for _ in range(r.randrange(1, 90))}
        w.run(drags("out:folder"), [Icon(p) for p in sorted(paths)], each=0).copied("folder").ended()
    w.close()


def t_quick():
    """a person who is quicker than IRIX, and one who waits at the edge, or leaves it again"""
    w = World()
    for begin in (0, 200, 400, 800, 3000):
        for every in (1, 16, 150):
            w.run(drags("out:folder", wait=(0, 5), every=every, times=4000 // every), begin=begin).copied("folder").ended()

    def once(w):
        w.hand("in", down=L)
        yield 10
        w.hand("edge", push=True)                                 # (one push is enough, if the drag begins soon after it)
        yield 900
        need(not w.captured, "the cursor isn't let out")
        w.hand("out:folder")
        yield 60
        w.hand(up=L)
    for lag in (0, 3, 30):
        w.run(once, begin=350, lag=lag).copied("folder").ended()

    def waits(w):
        w.hand("in", down=L)
        yield 10
        w.hand("edge", push=True)
        yield 20000                                               # (too long ago: nobody looks any more)
        need(w.captured, "the cursor is out")
        yield from w.push()
        w.hand("out:folder")
        yield 60
        w.hand(up=L)
    w.run(waits, begin=5000).copied("folder").ended()
    same(w.desk.wanted, 1, "how often the desktop was asked")

    def away(w):                                                  # the cursor has gone from the edge when the answer comes: not then
        w.hand("in", down=L)
        yield 100
        w.hand("edge", push=True)
        yield 1
        w.hand("in")
        yield 500
        need(w.captured, "the cursor is out")
        yield from w.push()
        need(not w.captured, "the cursor isn't let out")
        w.hand("out:folder")
        yield 60
        w.hand(up=L)
    for lag in (3, 60):
        w.run(away, lag=lag).copied("folder").ended()
        same(w.desk.wanted, 1, "how often the desktop was asked")

    def twice(w):                                                 # let go there, and pressed again, before it comes: it is of the first press
        w.hand("in", down=L)
        yield 100
        w.hand("edge", push=True)
        yield 5
        w.hand(up=L)
        yield 1
        w.hand(down=L)
        yield 900
        need(w.captured, "the cursor is out")
        w.hand("in", up=L)
    w.run(twice, lag=60).nothing().ended(0, ["edge", "in"])
    same(w.desk.wanted, 1, "how often the desktop was asked")
    w.close()


def t_no_drag():
    """a button held for something else: text is selected, a menu is open; or with a selection that an earlier drag has left"""
    def pushes(w):
        w.hand("in", down=L)
        yield 50
        yield from w.push(times=250)
        need(w.captured, "the cursor is out")
        w.hand("in", up=L)
    w = World()
    w.run(pushes, None).nothing().ended(0)
    need(w.asked.count(23) == w.asked.count(31) == w.asked.count(32) < 90 and len(w.clients) == 1, "%d questions", w.asked.count(23))
    same(w.desk.wanted, 0, "how often the desktop was asked")
    for owns, keys in ((True, False), (False, True)):
        d = w.desk = Desk(w)
        d.owns, d.keys = owns, keys
        w.run(pushes, None, desk=d).nothing().ended(0)
        if not (World.new and keys and any(t for _, t in d.pairs)):    # (a drag that has never ended: it is asked, and says nothing)
            same(d.wanted, 0, "how often the desktop was asked")
    w.close()
    # a drag that was cancelled over no window leaves the selection for good (6.2's Motif): the drag has ended nevertheless
    w = World()
    w.run(drags("out:folder"), stays=True).copied("folder").ended()
    d = w.desk
    need(d.owns and not d.drags, "the test's own desktop")
    w.run(pushes, None, desk=d).nothing().ended(0)
    w.run(drags("out:folder"), desk=d).copied("folder").ended()
    w.close()


def t_not():
    """let go where nothing takes files, Escape, another button: nothing is copied, and IRIX's drag is cancelled"""
    w = World()
    for way in (("none",), ("frame",), ("out:nothing",), ("out:folder", "none"), ("out:folder", "out:nothing"), ("out:program", "frame")):
        for _ in range(4):
            w.run(drags(*way)).nothing().ended()

    def ends(target, f, ms):
        def person(w):
            w.hand("in", down=L)
            yield 100
            yield from w.push()
            w.hand(target)
            yield 30
            f(w)
            yield ms
            w.hand("none", up=L | M | R)
        return person
    for target in ("none", "out:folder", "out:program", "frame"):
        for ms in (0, 5, 300):
            for f in (lambda w: w.escape(), lambda w: w.hand(down=M), lambda w: w.hand(down=R)):
                w.run(ends(target, f, ms)).nothing().ended()

    def at_once(place):
        def person(w):
            w.hand("in", down=L)
            yield 100
            yield from w.push(1)
            w.hand(place, up=L)                                   # (the first that Windows hears of the mouse)
        return person
    for target in ("none", "out:folder", "out:program"):
        w.run(drags("out:folder")).copied("folder").ended()
        w.run(at_once(target)).nothing().ended()
    w.run(drags("out:refuses")).ended()                           # (it did look as if it took them)
    same((w.got, len(w.jobs)), ([], 1), "what came of it")
    w.close()


def t_back():
    """back in the window with the button held: IRIX's drag goes on as if it had never been away"""
    w = World()

    def back(how, again=0):
        def person(w):
            w.hand("in", down=L)
            yield 100
            for k in range(again + 1):
                yield from w.push()
                for p in ("none", "out:folder", "frame", "rim", "rim"):
                    w.hand(p)
                    yield 30
                    need(not w.captured, "back at once")
                w.hand("in")
                yield 60
                need(w.captured and w.desk.drags, "not back in the window")
            if how == "in":
                w.hand("in", up=L)
                return
            yield from w.push()
            w.hand(how)
            yield 60
            w.hand(up=L)
        return person
    for again in (0, 1, 5):
        w.run(back("in", again)).nothing().ended(0, ["in"])
        w.run(back("none", again)).nothing().ended()
        for t in TAKERS:
            w.run(back("out:" + t, again)).copied(t).ended()
            same((w.outs, w.desk.wanted), (again + 2, 1), "how often it was let out, and the desktop asked")
    w.run(drags("out:folder", "rim")).nothing().ended(0, ["rim"])          # let go near the edge, or well inside before Windows has looked

    def jumps(w):
        w.hand("in", down=L)
        yield 100
        yield from w.push()
        w.hand("out:folder")
        yield 50
        w.hand("in")
        w.hand(up=L)
    w.run(jumps).nothing().ended(0, ["in"])
    w.run(drags("out:folder", "rim"), front=False).nothing().ended()       # Windows doesn't let our window be the active one: the drag is over

    def blocked(w):
        yield from drags("out:folder", "in", "in")(w)
        yield 100
    w.run(blocked, front=False).nothing().ended()
    w.close()


def t_messages():
    """what the messages say of the button, and what it does: they come later, they don't tell of it, or one doesn't come"""
    w = World()
    for t in TAKERS:
        w.run(drags("out:" + t), blind=True).copied(t).ended()
    w.run(drags("out:nothing"), blind=True).nothing().ended()
    w.run(drags("out:folder", "rim"), blind=True).nothing().ended(0, ["rim"])

    def lost(*places):                                            # nobody tells Windows that it was let go
        def person(w):
            w.hand("in", down=L)
            yield 100
            yield from w.push()
            for p in places:
                w.hand(p)
                yield 30
            w.btn = 0
            yield 200
            need(not w.jobs and not w.desk.cancelled, "too soon")
            yield 200
        return person
    w.run(lost("none", "out:folder")).copied("folder").ended()
    w.run(lost("none")).nothing().ended()

    def moves(w):                                                 # let go over a folder, and on at once, before Windows looks: it counts where it was let go
        w.hand("in", down=L)
        yield 100
        yield from w.push()
        w.hand("out:folder")
        yield 50
        w.hand("out:folder")
        w.hand(up=L)
        w.hand("out:nothing")
        yield 1
        w.hand("none")
    w.run(moves).copied("folder").ended()
    w.close()


def t_copies():
    """copies that fail, or not all of them; and one that the person stops"""
    w = World()
    three = [Icon("/%s/%s" % (d, n)) for d in "abc" for n in ("x", "y")]
    for t in TAKERS:
        w.run(drags("out:" + t), three).copied(t).ended()
        for says, jobs in (((PART,), 3), ((PART, PART, PART), 3), ((NONE, DONE), 3), ((DIR, DIR), 3), ((DONE, NOANSWER), 2), ((DONE, DONE, BROKEN), 3), ((DONE, CANTWRITE), 2), ((DONE, LOGIN), 2), ((PART, ROOM), 2)):
            w.run(drags("out:" + t), three, says=says).copied(t, part=True).ended()
            same(len(w.jobs), jobs, "the copies")
        for says, jobs in (((NONE, NONE, NONE), 3), ((DIR, NONE, DIR), 3), ((NOANSWER,), 1), ((NOSHELL,), 1), ((LOGIN,), 1), ((NOBODY,), 1), ((FAULT,), 1), ((DENIED,), 1), ((CANTWRITE,), 1), ((STOPPED,), 1), ((DONE, STOPPED), 2), ((DONE, DONE, STOPPED), 3)):
            w.run(drags("out:" + t), three, says=says).ended()
            same((w.got, len(w.jobs)), ([], jobs), "what came of it")

    def stops(w):
        yield from drags("out:folder")(w)
        yield 300
        w.hand("none")
        w.escape()
        w.hand("out:folder")
    for _ in range(5):
        w.run(stops, three, copy=1000).ended()
        need(not w.got and [j.answer & 0xffff for j in w.jobs.values()] in ([STOPPED], [DONE, STOPPED], [DONE, DONE, STOPPED]), "what came of it: %r", w.got)
    w.close()


def t_meanwhile():
    """while the files are copied the person goes on, in other windows and over ours"""
    def more(w):
        yield from drags("out:folder")(w)
        for _ in range(30):
            yield 20
            w.hand(w.rnd.choice(("none", "out:folder", "in", "frame")) if not w.captured else "in", **w.rnd.choice((dict(down=L), dict(up=L), {})))
        w.hand(up=L)
    w = World()
    for _ in range(10):
        w.run(more, copy=2000).copied("folder")                   # (what they do in our window once it is over is IRIX's)
        same((w.desk.cancelled, w.log, len(w.jobs)), (1, [], 1), "what came of it")

    def again(w):                                                 # ... and drag more icons out of it: those wait until the first ones are there
        yield from drags("out:folder")(w)
        yield 400                                                 # (IRIX's drag has ended)
        need(w.ole, "the files are there already")
        w.hand("in", down=L)
        yield 30
        w.hand(up=L)
        yield 50
        need(w.captured, "our window doesn't take the mouse")
        w.hand(down=L)
        yield 100
        need(w.desk.drags, "nothing is dragged in IRIX")
        yield from w.push(times=2000)                             # (scr_leave: not while Windows' first drag is on)
        need(not w.captured, "the cursor isn't let out")
        w.hand("out:program")
        yield 60
        w.hand(up=L)
    for copy in (3000, 8000):
        w.rnd.uniform = lambda a, b, was=w.rnd.uniform: (a + b) / 2 if b == 2 * copy else was(a, b)
        w.run(again, copy=copy).copied("folder", "program").ended(2)
        del w.rnd.uniform
    w.close()


def t_answers():
    """the ways in which the desktop can say what it drags: in one piece, in many, or not at all"""
    w = World()
    many = [Icon("/usr/people/guest/%s %d" % ("n" * 200, k)) for k in range(700)]
    for icons in (many[:1], many[:20], many):
        for gives, piece in (("once", 0), ("pieces", 1000), ("pieces", 65536), ("pieces", 250000), ("pieces", 7)):
            if len(icons) < 100 or piece > 1000:
                w.run(drags("out:folder", times=1000), icons, gives=gives, piece=piece, each=0, lag=w.rnd.choice((0, 3))).copied("folder").ended()
    for gives in ("no", "never", "stops", "again"):
        w.run(tries("out:folder", times=300), gives=gives).nothing().ended(0, ["in"])
    for value, log in ((b"", []), (bytes(1000), []), (b"x" * 294912, stays(1)), (b"x" * 294916, [])):                  # (the last one is more than there is room for at once)
        w.run(tries("out:folder"), value=value).nothing().ended(0, ["in"], log)
    for n, log in (((16 << 20) - 2, stays(1)), ((16 << 20) - 1, [])):                             # (... and at all)
        w.run(tries("out:folder", times=200), value=b"x" * n, gives="pieces", piece=262144, lag=0).nothing().ended(0, ["in"], log)
    w.close()


def t_nobody():
    """no X server in IRIX, or none that lets B2R in: the log says so once, and again only after it was there"""
    w = World()
    say = dict(none="all of B2R's connections to IRIX are in use", silent="IRIX's X server doesn't answer", refused="IRIX has no X server running", no="IRIX's X server doesn't let B2R in: Client is not authorized to connect to Server",
               reset="the connection to IRIX's X server broke off", dumb="IRIX's X server doesn't answer")
    for server, why in say.items():
        for _ in range(2):
            w.run(tries("out:folder", times=600), server=server).nothing().ended(0, ["in"], [X + why])
            need(len(w.clients) <= 1, "%d connections", len(w.clients))
            for _ in range(2):
                w.run(tries("out:folder", times=600), server=server).nothing().ended(0, ["in"])
            w.run(drags("out:folder")).copied("folder").ended()
    for deaf in range(1, 24):                                     # (it lets B2R in, and stops answering at some time)
        w.run(tries("out:folder", times=600), deaf=deaf)
        need(all(l.startswith(X) or l == STUCK for l in w.log), "the log: %r", w.log)
        w.run(drags("out:folder")).copied("folder").ended()
    w.close()


def t_stuck():
    """IRIX's drag doesn't end: the button stays down there, and the person's next click drops the icons"""
    def clicks(w):
        yield from drags("out:folder")(w)
        yield 5000
        need(w.desk.drags and w.stuck, "the button isn't down any more")
        w.hand("in")
        yield 100
        w.hand(down=L)
        yield 50
        need(w.desk.drags, "dropped already")
        w.hand("in", up=L)

    def again(w):                                                 # ... but they go on, and out again
        yield from drags("out:folder")(w)
        yield 5000
        w.hand("in")
        yield 100
        yield from drags("none", "out:program", "out:folder")(w)
    w = World()
    w.run(clicks, stuck=True).copied("folder").ended(0, ["in"], [STUCK])
    w.run(again, stuck=True).copied("folder", "folder").ended(0, (), [STUCK, STUCK])
    w.run(drags("out:nothing"), stuck=True).nothing().ended(0, (), [STUCK])
    w.run(drags("out:folder")).copied("folder").ended()
    w.run(drags("out:folder"), esc=2500).copied("folder").ended()          # (slow, but it ends)
    w.close()


def t_cut():
    """the connection breaks off, at any byte"""
    w, n = World(), 0
    w.run(drags("out:folder"))
    down, up = w.clients[0].sent, w.clients[0].came
    for k in list(range(0, down, 5)) + [None] * (up // 5):
        n += 1
        w.run(tries("out:folder"), chunk=w.rnd.choice((1 << 20, 9)), **(dict(cut_down=k) if k is not None else dict(cut_up=w.rnd.randrange(up))))
        need(not w.got or w.copied("folder"), "what came")
        need(all(l.startswith(X) or l == STUCK for l in w.log), "the log: %r", w.log)
        w.run(drags("out:folder")).copied("folder").ended()
    w.close()
    return "%d times" % n


def t_spoilt():
    """answers with bytes changed"""
    w, n = World(), 0
    for _ in range(250):
        r, p = w.rnd, w.rnd.choice((.01, .003, .0005))

        def spoil(d):
            d = bytearray(d)
            for i in range(len(d)):
                if r.random() < p:
                    d[i] = r.choice((0, 1, 255, r.randrange(256), d[i] ^ 1 << r.randrange(8)))
            return bytes(d)
        w.run(tries("out:folder"), spoil=spoil, gives=r.choice(("once", "pieces")), piece=r.choice((20, 1000)))
        n += len(w.got)
    w.run(drags("out:folder")).copied("folder").ended()
    w.close()
    return "%d came through" % n


def t_memory():
    """no memory, no thread, no room for a message, and no OLE"""
    w, k = World(), 0
    while not w.m.fail.value:
        k += 1
        need(k < 100, "it needs memory too often")
        w.m.fail.value = k
        w.run(tries("out:folder"), leaves=True)
        need(w.desk.cancelled + len(w.desk.drops) == 1 and all(l in (NODRAG, STUCK) or l.startswith(X) for l in w.log), "IRIX's drag: %d, %r, the log: %r", w.desk.cancelled, w.desk.drops, w.log)
        need(not w.got or w.copied("folder"), "what came")
        w.kept.update(w.there())                                  # (no memory to delete it with: later)
        if not w.m.fail.value:
            w.run(drags("out:folder")).copied("folder").ended()
    need(k > 8, "it needs memory %d times", k)
    w.m.fail.value = 0
    w.run(tries("out:folder"), threads=0).nothing().ended(0, ["in"])
    w.run(drags("out:folder"), threads=1, leaves=True).copied("folder").ended()          # (none to delete the folder with)
    w.kept.update(w.there())
    for posts in range(1, 12):
        w.run(drags("out:folder"), posts=posts).copied("folder").ended()
    for how in (dict(noobject=True), dict(nodrag=True), dict(noset=(1,))):
        w.run(tries("out:folder"), **how).nothing().ended(1, (), [NODRAG])
    w.run(drags("out:folder"), queue=False).nothing().ended()
    w.run(drags("out:folder"), noset=(2,)).ended()                # (the files are there, and Windows' object doesn't take their paths)
    same((w.got, len(w.jobs)), ([], 1), "what came of it")
    w.close()
    for missing in ("OleInitialize", "shell32.dll", "SHCreateDataObject", "SHDoDragDrop", "init", "window"):
        w = World()
        for _ in range(2):
            w.run(tries("out:folder"), missing=missing).nothing().ended(*(0, ["in"]) if missing == "window" else (1, (), [NODRAG]))
        w.run(drags("out:folder")).copied("folder").ended()
        w.close()
    return "%d times" % k


def t_shell():
    """with Windows' own object for files, and a real folder as the place: Explorer's thread copies them"""
    names = ["plain", "with a blank", "caf\xe9", "a:b", "con", "dot.", "x" * 40, "folder"]
    icons = [Icon("/%s/%s" % ("ab"[k % 2], n), folder=n == "folder") for k, n in enumerate(names)]
    want = sorted((windows_name(i.path[3:]), {"in it": {"empty": {}}, "a file": body(i.path)} if i.folder else body(i.path)) for i in icons)
    for says in ((), (PART, DONE)):                               # (then Windows' object is told of fewer files than before)
        w = World()
        w.run(drags("none", "out:Explorer"), icons, shell=True, says=says).ended()
        same([k for k, _ in w.got], ["Explorer"], "where they were dropped")
        need(w.got[0][1] == want if not says else len(w.got[0][1]) == 6 and all(f in want for f in w.got[0][1]), "what came: %r", w.got)
        w.close()
    w = World()
    w.run(drags("out:program"), icons, shell=True).copied("program").ended()
    w.close()


def t_sweep():
    """folders that are more than a day old go, and nothing else"""
    w = World()
    top = os.path.join(w.temp, "b2r")
    other = tempfile.mkdtemp(prefix="other", dir=base)
    with open(os.path.join(other, "stays"), "wb") as f:
        f.write(b"!")

    def old(name, days):
        """its own time, also if it is a link"""
        k32.CreateFileW.restype = P
        h = P(k32.CreateFileW(W(os.path.join(top, name)), 0x100, 7, None, 3, 0x02200000, None))
        t = ctypes.c_uint64(int((time.time() - days * 86400 + 11644473600) * 1e7))
        need(k32.SetFileTime(h, None, None, ctypes.byref(t)) and k32.CloseHandle(h), "SetFileTime")

    def make(name, days):
        p = os.path.join(top, name)
        os.makedirs(os.path.join(p, "1", "d", "e", "f"))
        os.makedirs(os.path.join(p, "2"))
        for n in ("1\\ro", "1\\d\\x", "1\\d\\e\\f\\" + "y" * 200, "2\\z", "1\\..hidden", "1\\...a"):
            with open(long(os.path.join(p, n)), "wb") as f:
                f.write(b"x")
        os.chmod(os.path.join(p, "1", "ro"), stat.S_IREAD)
        _winapi.CreateJunction(other, os.path.join(p, "1", "d", "link"))
        old(name, days)
    os.makedirs(top)
    for name, days in (("out-1-1", 1.01), ("out-99999-12", 400), ("out-2-2", .99), ("out-3-3", 0), ("other", 9), ("drop-1-1", 9), ("out", 9)):
        make(name, days)
    with open(os.path.join(top, "out-4-4"), "wb") as f:
        f.write(b"x")
    old("out-4-4", 9)
    w.kept.update(("out-2-2", "out-3-3", "out-4-4", "other", "drop-1-1", "out"))
    w.run(drags("out:folder")).copied("folder").ended()
    same(os.listdir(other), ["stays"], "what a link led to")
    _winapi.CreateJunction(other, os.path.join(top, "out-5-5"))          # (a link to a folder isn't one of ours)
    old("out-5-5", 9)
    w.kept.add("out-5-5")
    old("out-3-3", 2)
    with open(os.path.join(top, "out-3-3", "2", "z"), "rb"):             # (somebody has one of them open)
        w.run(drags("out:folder")).copied("folder").ended()
    old("out-3-3", 2)
    w.kept.remove("out-3-3")
    w.run(drags("out:folder")).copied("folder").ended()
    same(os.listdir(other), ["stays"], "what a link led to")
    for n in ("out-5-5", "out-2-2\\1\\d\\link", "other\\1\\d\\link", "drop-1-1\\1\\d\\link", "out\\1\\d\\link"):
        os.rmdir(os.path.join(top, n))
    w.close()


def parsed(value):
    """what is dragged, out of what the desktop says: the paths that can go, and how many icons can't.  (host/dragout.asm's
    records and value, once more, and in other words)"""
    paths, left = [], 0
    for rec in value.split(b"\0"):
        fields, p = [], 0
        while True:
            while p < len(rec) and rec[p] <= 32:
                p += 1
            if p == len(rec):
                break
            k = p
            while p < len(rec) and rec[p] > 32 and rec[p] != 58:
                p += 1
            if rec[p:p + 1] != b":":
                fields.append((rec[k:p], None))
                continue
            key, p = rec[k:p], p + 1
            quoted = (len(rec) - p - len(rec[p:].lstrip(b'"'))) % 2
            p, v = p + quoted, b""
            while p < len(rec):
                c = rec[p:p + 1]
                if c == b'"':
                    p += 1
                    if rec[p:p + 1] == b'"':
                        p += 1
                    elif quoted:
                        break
                elif not quoted and c in b" \t\n\v\f\r":
                    break
                else:
                    p += 1
                v += c
            fields.append((key, v))
        if not fields:
            continue
        name = next((v for k, v in fields if k == b"Name" and v is not None), b"").rstrip(b"/")
        d, _, n = name.rpartition(b"/")
        if (any(f == (b"Category", b"File") for f in fields) and not any(k == b"Host" and v and (not World.new or v != OWN.encode()) for k, v in fields) and name[:1] == b"/" and b"\n" not in name and len(d) < 1024 and 0 < len(n) < 256 and n not in (b".", b"..")):
            paths.append(name.decode("latin-1"))
        else:
            left += 1
    return paths, left


def script(folder):
    """a script that has what is dragged copied to a folder in Windows, while a button is down"""
    def person(w):
        path = (folder + "\0").encode("utf-16-le")
        w.hand("in", down=L)
        yield 150
        w.said, w.state = w.ask(MC_OUT, path), 0
        while w.said and not w.state:
            need(not w.ask(MC_OUT, path), "two at once")
            yield 25
            w.state = w.ask(MC_OUTED)
        w.hand("in", up=L)
    return person


def t_script():
    """a script's: without a drag of Windows'"""
    w = World()
    w.scripted = True

    def go(icons=(), **how):
        d = tempfile.mkdtemp(prefix="to", dir=base)
        w.run(script(d), icons, **how)
        return files_at(d)
    same((go(), w.state), ({n: body("/usr/people/guest/" + n) for n in ("a", "Makefile", "two words")}, OUT_DONE | DONE << 8 | 3 << 16), "what came of it")
    w.ended()
    here = go([Icon("/a/x"), Icon("/b/x"), Icon("/b/X"), Icon("/printer", kind="Printer", goes=False)])
    same((sorted(here.values()), w.state), ([b"</a/x>", b"</b/X>", b"</b/x>"], OUT_DONE | DONE << 8 | 3 << 16), "what came of it")
    w.ended(log=stays(1))
    for says, worst in (((PART,), PART), ((NONE,), NONE), ((NOANSWER,), NOANSWER), ((DONE, LOGIN), LOGIN)):
        go([Icon("/a/x"), Icon("/b/x")], says=says)
        same(w.state, OUT_DONE | worst << 8 | 2 << 16, "what came of it")
    same((go(None), w.state), ({}, OUT_NOTHING), "what came of it")
    same((go(server="refused"), w.state, w.log), ({}, OUT_NOX, [X + "IRIX has no X server running"]), "what came of it")
    same((go(gives="no"), w.state), ({}, OUT_NOTHING), "what came of it")
    same((go(stuck=True) != {}, w.state), (True, OUT_STAYS | DONE << 8 | 3 << 16), "what came of it")
    same((go(threads=0), w.said), ({}, 0), "what came of it")
    w.m.window.value = None
    same((go(), w.said), ({}, 0), "what came of it")
    w.m.window.value = B2R
    for bad in (b"", b"\0\0", b"x\0\0", "C:\\x".encode("utf-16-le"), ("C" * 340 + "\0").encode("utf-16-le")):
        same(w.ask(MC_OUT, bad), 0, "a request that makes no sense")
    same(w.ask(MC_OUTED + 1, b"x\0\0\0"), 0, "another request")
    go(value=b"".join(b"Category:File Name:/a/%d\0" % k for k in range(70000)), gives="pieces", piece=250000, says=(LOGIN,))
    same(w.state, OUT_DONE | LOGIN << 8 | 0xffff << 16, "how many")

    # what the desktop says, with bytes changed
    n = 0
    for _ in range(400):
        r = w.rnd
        v = bytearray(b"".join(Icon(r.choice(("/a/b", "/a b/c d", '/a/"', '/"a b"/c"', "/a/b/", "x", "/")), kind=r.choice(("File", "File", "File", "Printer")), host=r.choice((None, None, "", "h", "h h"))).record(r) for _ in range(r.randrange(1, 8))))
        for _ in range(r.choice((0, 1, 1, 2, 5, 40))):
            i = r.randrange(len(v) + 1)
            v[i:i + r.choice((0, 1, 1, 1, 2, 9))] = r.choice((b"", b'"', b'""', b" ", b"\t", b"\0", b":", b"/", b"\n", b"\x01", b"Name:/x/y", b"Category:File", b"Host:", b"Host:x ", bytes([r.randrange(256)])))
        paths, left = parsed(bytes(v))
        go(value=bytes(v))
        n += len(paths)
        same(w.state, OUT_DONE | DONE << 8 | len(paths) << 16 if paths else OUT_NOTHING, "what came of %r", bytes(v))
        tidy = lambda p: "/" + "/".join(k for k in p.split("/") if k)
        same(sorted(tidy(j.dir + "/" + m) for j in w.jobs.values() for m in j.names), sorted(map(tidy, paths)), "what was copied of %r", bytes(v))
        same(w.log, stays(left), "the log of %r", bytes(v))
    w.close()
    return "%d paths out of spoilt records" % n


def t_motif():
    """6.5's: the table of drags that Motif has, and the machines that files are on"""
    w = World()
    for order in "Bl":
        for pairs in (0, 1, 2, 7, 120):
            for old in ((0,), (1, 0), (999, 5, 0)):               # (some began, and never ended)
                desk = Desk(w)
                desk.order, desk.pairs = order, [["_MOTIF_ATOM_%d" % k, old[k % len(old)]] for k in range(pairs)]
                w.run(drags("out:folder"), desk=desk).copied("folder").ended()
    for how in ("no window", "bytes", "no table", "words", "short"):
        w.run(tries("out:folder"), motif=how).nothing().ended(0, ["in"])
        w.run(drags("out:folder")).copied("folder").ended()
    for how in ("more", "beyond"):
        for _ in range(8):
            w.run(drags("out:folder"), desk=Desk(w), motif=how).copied("folder").ended()
    # another program drags something, and the desktop nothing: it isn't asked for icons that it hasn't got
    w.run(tries("out:folder"), gives="no").nothing().ended(0, ["in"])
    # ... and one that a program has left for good isn't there when a menu has the keyboard
    for _ in range(20):
        d = Desk(w)
        d.keys, d.pairs = True, d.pairs + [["_MOTIF_ATOM_200", 5]]
        w.run(tries("out:folder"), None, desk=d).nothing().ended(0)
        need(d.wanted, "it isn't asked")
    here, names = lambda n, host=OWN, **k: Icon("/a/%d" % n, host=host, **k), ("other", "IRI", "IRISX", "iris", "IRIS.x.y", "two words", "caf\xe9", "h" * 255, "h" * 256, "h" * 2000)
    for other in names:
        for icons in ([here(0), here(1, other, goes=False)], [here(0, other, goes=False), here(1)], [here(k, (OWN, other)[k % 3 == 1], goes=k % 3 != 1) for k in range(9)]):
            w.run(drags("out:folder"), icons).copied("folder").ended(log=stays(sum(not i.goes for i in icons)))
    w.run(drags("out:folder"), [here(k) for k in range(500)], each=0).copied("folder").ended()
    same([n for n in w.sought if n != "_SGI_FILEICON"], ["_SGI_ICON_HOST_" + OWN], "the machines that were asked for")
    w.close()


def t_anything(count=300):
    """persons who do anything at all"""
    got = drops = outs = 0
    for k in range(count // 30):
        w = World(k)
        r = w.rnd

        def person(w):
            for _ in range(r.randrange(1, 5)):
                w.hand("in" if w.captured else None, down=r.choice((L, L, L, M, R)))
                yield r.choice((0, 5, r.uniform(0, 500)))
                for _ in range(r.randrange(0, 12)):
                    if not w.captured:
                        w.hand(r.choice(("none", "frame", "rim", "in", "out:folder", "out:folder", "out:slow folder", "out:program", "out:nothing", "out:refuses")))
                    elif r.random() < .3:
                        w.hand(r.choice(("in", "edge")))
                    else:
                        yield from w.push(r.choice((1, 16, 30)), r.randrange(1, 40))
                    if r.random() < .03:
                        w.escape()
                    if r.random() < .03:
                        w.hand(down=r.choice((L, M, R)))
                    yield r.choice((0, 5, 20, r.uniform(0, 300)))
                if not w.captured and r.random() < .5:
                    w.hand("out:" + r.choice(TAKERS))
                    yield r.choice((0, 5, 50))
                w.hand(up=L | M | R)
                yield r.choice((0, 5, 50, r.uniform(0, 1500)))
        for _ in range(30):
            icons = [Icon("/a/x"), Icon("/a/X"), Icon("/b/y z", folder=True)][:r.randrange(1, 4)]
            w.run(person, icons if r.random() < .9 else None, lag=r.choice((0, 3, 60)), chunk=r.choice((1 << 20, 11)), begin=r.choice((0, 60, 300)), esc=r.choice((0, 20, 400)), stuck=r.random() < .05, copy=r.choice((0, 30, 1000)),
                  blind=r.random() < .05, front=r.random() < .95, gives=r.choice(("once", "pieces")), says=r.choice(((), (), (), (PART,), (NONE,), (NOANSWER,), (STOPPED,))))
            outs, got, drops = outs + w.outs, got + len(w.got), drops + len(w.desk.drops)
        w.run(drags("out:folder")).copied("folder").ended()
        w.close()
    return "%d times out of the window, %d drops in Windows, %d in IRIX" % (outs, got, drops)


def main():
    faulthandler.enable()
    faulthandler.dump_traceback_later(300, exit=True)
    only, bad = sys.argv[3:], 0
    try:
        tests = t_out, t_icons, t_several, t_quick, t_no_drag, t_not, t_back, t_messages, t_copies, t_meanwhile, t_answers, t_nobody, t_stuck, t_cut, t_spoilt, t_memory, t_shell, t_sweep, t_script, t_anything
        same_for_both = t_several, t_not, t_messages, t_copies, t_meanwhile, t_shell, t_sweep     # (what comes after the desktop has said what it is)
        for World.new, t in [(False, t) for t in tests] + [(True, t) for t in tests + (t_motif,) if t not in same_for_both]:
            name = t.__name__[2:] + "65" * World.new
            if only and name not in only:
                continue
            t0 = time.time()
            try:
                said = t()
                print("%-13s ok%s  (%.1f s)" % (name, ": " + said if said else "", time.time() - t0), flush=True)
            except Exception as e:
                bad += 1
                tb = [f for f in traceback.extract_tb(e.__traceback__) if f.name not in ("need", "same")]
                print("%-13s FAILED: %s  (%s)" % (name, str(e)[:1500], ", ".join("%s %d" % (f.name, f.lineno) for f in tb[1:])), flush=True)
    finally:
        for m in Module.all:
            m.close()
        rmtree(base)
    print("dragouttest: %s" % ("%d of them failed (seed %d)" % (bad, SEED) if bad else "files out of the window: good"))
    return bad != 0


sys.exit(main())
