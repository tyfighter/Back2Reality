"""B2R's window with the mouse and the keyboard (gfx/screen.asm), tested without a window.

    python -I -X utf8 test/screentest.py [build\\screentest.dll] [SEED [TEST...]]      (build.ps1 -Test)

The module is loaded as a DLL (test/screentest.asm), and this program is all that is around it: Windows with
its cursor, its windows and its messages; the person's hand; the guest, which takes what the window has for
its mouse and its keyboard (sys/mouse.asm, sys/kbd.asm); and the host, which lets dragged files out of the
window (host/dragout.asm).  Nothing is drawn.

  - the window takes the mouse at a click and gives it back, and what the guest hears of that;
  - pushing on past an edge with a button held: at which edge, how far, and when it doesn't count;
  - the cursor let out of the window, and the ways in which that ends: back in the window, the guest's button
    up, or left down;
  - two windows: from one into the other, and out of both;
  - a window of any size: where its picture is, which of the guest's pixels is where, the cursor's own
    pixels, sizing it, maximising it, filling the screen, and the guest's displays getting another size;
  - the window as a part of one of B2R's interface, over the whole screen from there, and by itself again
    when the interface has gone;
  - persons who do anything at all, in any order.
"""

import ctypes
import faulthandler
import os
import random
import shutil
import struct
import sys
import tempfile
import time
import traceback
from fractions import Fraction
from types import SimpleNamespace

HERE = os.path.dirname(os.path.abspath(__file__))
DLL = os.path.abspath(sys.argv[1]) if len(sys.argv) > 1 else os.path.join(os.path.dirname(HERE), "build", "screentest.dll")
SEED = int(sys.argv[2]) if len(sys.argv) > 2 else 1

L, M, R = 1, 2, 4                                                 # the mouse's buttons, as the guest has them
MK = {L: 1, R: 2, M: 16}                                          # ... in Windows' messages,
DOWN = {L: 0x201, R: 0x204, M: 0x207}                             #   those that tell of them (up: one more),
RAW = {L: 1, R: 4, M: 16}                                         #   and in raw input (up: twice that)
NONE, FRAME, RIM, IN = range(4)                                   # OVER_*
PUSH, NEAR, EDGE = 64, 2, 8                                       # OUT_PUSH, OUT_NEAR, OUT_RIM
WM_ACTIVATE, WM_KILLFOCUS, WM_SETCURSOR, WM_INPUT, WM_TIMER, WM_MOUSEMOVE = 0x06, 0x08, 0x20, 0xff, 0x113, 0x200
WM_MOVE, WM_MOVING, WM_ENTERSIZEMOVE, WM_EXITSIZEMOVE = 0x03, 0x216, 0x231, 0x232
WM_SIZE, WM_SIZING, WM_GETMINMAXINFO, WM_DPICHANGED, WM_SYSCOMMAND, WM_KEYDOWN, WM_KEYUP = 0x05, 0x214, 0x24, 0x2e0, 0x112, 0x100, 0x101
WM_CLOSE = 0x10
SCRIPTED = 0x1000
CTRL, ALT, ENTER = (0x11, 0x1d), (0x12, 0x38), (0x0d, 0x1c)       # keys: Windows' code, the scan code
FRAMED, SHOWN = 0x00cf0000, 0x10000000                            # a window's style
SNAP, ZOOM = 8, 4                                                 # SIZE_SNAP, CUR_ZOOM
WM_INITMENUPOPUP = 0x117
LEAST, GOOD = (640, 480), (1024, 720)                             # DESK_MINW and DESK_MINH, WANT_MINW and WANT_MINH
SIDES = dict(left=1, right=2, top=3, topleft=4, topright=5, bottom=6, bottomleft=7, bottomright=8)       # WMSZ_*

WIDE, HIGH, BAR = 3840, 2160, 72                                  # Windows' screen, and its taskbar's height
OTHER = 0x9999                                                    # any other window
BORDER = 8, 31, 8, 8                                              # what a window has around its client area
ARROW, GLYPH, HOOK, INPUT = 0x10003, 0x20005, 0x3007, 0x4009      # handles
FREE, TAKEN = b"click to capture", b"Ctrl+Alt releases"           # the window's titles

P, U, I, A, Q = ctypes.c_void_p, ctypes.c_uint32, ctypes.c_int32, ctypes.c_char_p, ctypes.c_uint64
k32 = ctypes.WinDLL("kernel32")
k32.GetProcAddress.restype, k32.GetProcAddress.argtypes = P, [P, A]
base = tempfile.mkdtemp(prefix="b2r-screentest-")


class Bad(Exception):
    """the module does something that it shouldn't"""


def need(ok, why, *a):
    if not ok:
        raise Bad(why % a if a else why)


def same(got, want, what, *a):
    need(got == want, "%s: %r, not %r", what % a if a else what, got, want)


def signed(v):
    return v - (1 << 32) if v & 1 << 31 else v


# where a window's picture is, and which pixel of the guest's is where: worked out here as the module's
# comments have it (scr_fit, pic_in, pic_out), with numbers that are exact

def nearest(v):
    return int(v + Fraction(1, 2))


def fit(cw, ch, w, h, big):
    """a picture of w x h in a client area of cw x ch: (x, y, width, height)"""
    scale = min(Fraction(cw, w), Fraction(ch, h))
    whole = int(scale)
    if whole and nearest(w * scale) <= whole * w * (1 + Fraction(1, 5 if big else 50)):
        scale = Fraction(whole)
    pw, ph = max(1, nearest(w * scale)), max(1, nearest(h * scale))
    return (cw - pw) // 2, (ch - ph) // 2, pw, ph


def inwards(v, size, guests):
    """the guest's pixel at the middle of the host's v'th, of size; the edges' ones are the edges'"""
    return v if v <= 0 else guests - 1 + v - (size - 1) if v >= size - 1 else int((v + Fraction(1, 2)) * guests / size)


def outwards(v, size, guests):
    return int((v + Fraction(1, 2)) * size / guests)


def tiles(w, h, rms):
    """whether so many raster managers show a desktop of w x h (gfx/vof.asm vof_rms)"""
    return w <= 2560 and h <= 2048 and -(-w // (80 * rms)) * -(-h // 8) <= 2048


def filling(sw, sh, rms):
    """the desktop that fills sw x sh of the host's pixels, and how good it is (scr_want)"""
    k = 1
    while k == 1 or sw // k >= GOOD[0] and sh // k >= GOOD[1]:
        size = max(sw // k, LEAST[0]), max(sh // k, LEAST[1])
        if tiles(*size, rms):
            return size, k if size == (sw // k, sh // k) else 0
        k += 1
    for w in range(sw, LEAST[0] - 1, -1):
        size = w, max(nearest(Fraction(w * sh, sw)), LEAST[1])
        if tiles(*size, rms):
            return size, 0
    return LEAST, 0


# ── the module ──────────────────────────────────────────────────────────────────────────────────

SIGNS = dict(
    out_told=(None, P), close_asked=(U, P), vof_room_of=(U, U, U, U), os_thread=(P, P, P, U), log_str=(None, A), log_nl=(None,), vk_init=(U,), vk_pipe=(U,), vk_show=(U, P), vt_none=(None,),
    GetModuleHandleA=(P, A), RegisterClassExA=(U, P), DefWindowProcA=(P, P, U, P, P), ShowWindow=(U, P, I), GetMessageA=(I, P, P, U, U), TranslateMessage=(U, P),
    DispatchMessageA=(P, P), AdjustWindowRect=(U, P, U, U), LoadCursorA=(P, P, P), LoadIconA=(P, P, P), CreateEventA=(P, P, U, U, P), SetEvent=(U, P), WaitForSingleObject=(U, P, U),
    RegisterRawInputDevices=(U, P, U, U), SetWindowsHookExA=(P, I, P, P, U), UnhookWindowsHookEx=(U, P), CallNextHookEx=(P, P, I, P, P), ClipCursor=(U, P),
    GetClientRect=(U, P, P), MapWindowPoints=(I, P, P, P, U), SetCursor=(P, P), SetWindowTextA=(U, P, A), GetWindowRect=(U, P, P), IsIconic=(U, P), GetKeyState=(ctypes.c_int16, I),
    GetAsyncKeyState=(ctypes.c_int16, I), GetSystemMetrics=(I, I), WindowFromPoint=(P, Q), GetForegroundWindow=(P,), SetForegroundWindow=(U, P),
    DwmGetWindowAttribute=(U, P, U, P, U), SetProcessDpiAwarenessContext=(U, P), SetTimer=(P, P, P, U, P), KillTimer=(U, P, P), SetCursorPos=(U, I, I),
    GetCursorPos=(U, P), ScreenToClient=(U, P, P), ClientToScreen=(U, P, P), DestroyCursor=(U, P), MonitorFromWindow=(P, P, U), GetMonitorInfoW=(U, P, P),
    EnumDisplaySettingsW=(U, P, U, P), QueryPerformanceCounter=(U, P), QueryPerformanceFrequency=(U, P),
    CreateWindowExA=(P, U, A, A, U, I, I, I, I, P, P, P, P), SetWindowPos=(U, P, P, I, I, I, I, U), GetRawInputData=(U, P, U, P, P, U),
    CreateIconFromResourceEx=(P, P, U, U, U, I, I, U), PostMessageA=(U, P, U, P, P), IsZoomed=(U, P), GetWindowLongPtrA=(P, P, I), SetWindowLongPtrA=(P, P, I, P),
    GetWindowPlacement=(U, P, P), SetWindowPlacement=(U, P, P), GetSystemMenu=(P, P, U), AppendMenuA=(U, P, U, P, A), GetTickCount=(U,),
    SetParent=(P, P, P), SetFocus=(P, P), IsWindow=(U, P), PostThreadMessageA=(U, U, U, P, P), GetCurrentThreadId=(U,), GetCurrentProcessId=(U,))


def guard(name):
    def g(*a):
        try:
            return getattr(Host.now, name)(*a) or 0
        except Exception as e:
            tb = [f for f in traceback.extract_tb(e.__traceback__) if f.name not in ("need", "same", "g")]
            Host.now.trouble.append("%s: %s (%s)" % (type(e).__name__, e, ", ".join("%s %d" % (f.name, f.lineno) for f in tb[-3:])))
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
        lib.call_it.restype, lib.call_it.argtypes = Q, [P, P]
        at, names = ctypes.addressof(ctypes.c_char.in_dll(lib, "g_names")), []
        while s := ctypes.string_at(at):
            names.append(s.decode())
            at += len(s) + 1
        same(sorted(names), sorted(SIGNS), "what the module calls")
        (P * len(names)).in_dll(lib, "g_calls")[:] = [ctypes.cast(CALLS[n], P) for n in names]
        (self.PIPE, self.LUT, self.SEQ, self.CMD, self.VW, self.VH, self.NO, self.TABLES, self.CUR_RAM, self.CUR_COL, self.WIN, self.HWND, self.W, self.H, self.ESC,
         self.SWIN, self.SX, self.SY, self.PIPES, self.SIZE, self.FULL, self.ACTUAL, self.STALE, self.CW, self.CH, self.BIG, self.AGAIN,
         self.HIDDEN, self.HOST, self.WHOLE, self.FRONT, self.UNDER, self.HOSTED, self.LOST) = (U * 34).in_dll(lib, "g_places")

    def at(self, name):
        """where it has that function"""
        return k32.GetProcAddress(P(self.lib._handle), name.encode())

    def __getitem__(self, name):
        return U.in_dll(self.lib, name).value

    def __setitem__(self, name, v):
        U.in_dll(self.lib, name).value = v

    def close(self):
        if self.lib:
            h, self.lib = self.lib._handle, None
            k32.FreeLibrary(P(h))


# ── Windows, the person's hand, the guest ───────────────────────────────────────────────────────

class Window:
    """one of Windows': where its frame is, how wide that is at each side, and so where its client area is"""

    def __init__(self, x, y, fw, fh, title):
        self.border, self.style, self.dpi, self.zoomed, self.iconic, self.title = BORDER, FRAMED | SHOWN, 96, False, False, title
        self.l, self.t, self.fw, self.fh = x - BORDER[0], y - BORDER[1], fw, fh
        self.normal, self.told, self.menu = None, None, []        # its frame before it was maximised; the client area it has heard of; its menu's items

    x = property(lambda w: w.l + w.border[0], lambda w, v: setattr(w, "l", v - w.border[0]))
    y = property(lambda w: w.t + w.border[1], lambda w, v: setattr(w, "t", v - w.border[1]))
    w = property(lambda w: w.fw - w.border[0] - w.border[2])
    h = property(lambda w: w.fh - w.border[1] - w.border[3])
    full = property(lambda w: not w.style & FRAMED)
    big = property(lambda w: w.zoomed or w.full)
    frame = property(lambda w: (w.l, w.t, w.l + w.fw, w.t + w.fh))

    def edged(self):
        """its frame as its style and its monitor's scale have it now"""
        self.border = (0, 0, 0, 0) if self.full else tuple(b * self.dpi // 96 for b in BORDER)


class Host:
    now = None

    def __init__(self, displays=((1280, 1024),), layout=None, at=((600, 300),), raw=False, seed=0, hidden=False, monitor=False, dwm=False, quiet=False, home=False):
        """the window, or two, at these places of the screen; the cursor is somewhere else, and another window is in front"""
        self.quiet = quiet                                        # a test's windows (-N): never the active one, nor over another
        self.home, self.made = home, 0                            # B2R's interface runs the machine; how many windows there have been
        self.screen = (WIDE, HIGH) if monitor is True else monitor         # Windows says which monitor a window is on: one of that size
        self.dwm = dwm                                            # ... and what is seen of a frame
        self.held, self.ticks, self.last, self.post = set(), 100000, None, []             # the keys that Windows knows to be held, its clock, where the module put the cursor, messages posted
        self.look, self.icons, self.bounds = False, 0, None       # the cursor's own pixels are looked at; how many were made; the guest's pointer's bounds
        self.shown, self.vulkan, self.nones = [], 0, 0            # the windows shown, what was asked of Vulkan, the pipes that draw nothing
        self.rms, self.origin = [4] * 3, (0, 0)                   # each pipe's raster managers; where Windows' screen is among several
        Host.now = self
        self.rnd = random.Random("%s %s" % (SEED, seed))
        self.m = m = Module()
        self.trouble, self.log = [], []
        self.x, self.y, self.clip, self.shape = 50, 50, None, ARROW
        self.keys, self.swapped, self.front, self.lets = 0, False, OTHER, True
        self.shift = False                                        # (Shift held: docking)
        self.wins, self.order, self.above, self.hook, self.timer = {}, [], [], None, None
        self.ole = False                                          # Windows' drag is on: it has the mouse
        self.tells, self.out = [], None                           # where the host was told of pushes; what it let out
        self.guest, self.presses = 0, 0                           # the guest's buttons, and how often it got one
        self.ui, self.want, self.kept = 0, 0, 0                   # the buttons that the window should go by, those that the guest should have, and those that stayed down
        self.blocks = []
        for n, (w, h) in enumerate(displays):
            b, t = ctypes.create_string_buffer(m.PIPE), ctypes.create_string_buffer(m.TABLES * 4)
            self.blocks += [b, t]
            at0 = ctypes.addressof(b)
            (P * m.PIPES).in_dll(m.lib, "g_pipes")[n] = at0
            ctypes.c_uint64.from_address(at0 + m.LUT).value = ctypes.addressof(t)
            for k, v in ((m.VW, w), (m.VH, h), (m.NO, n), (m.CMD, 0x48), (m.SEQ, 1)):
                U.from_address(at0 + k).value = v
            for k in range(256):                                  # (a pointer that isn't empty)
                U.from_address(ctypes.addressof(t) + (m.CUR_RAM + k) * 4).value = 0x3c3c3c3c
        m["g_npipes"] = len(displays)
        m["g_host_cursor"] = not raw
        m["g_vk_none"] = hidden
        m["g_vk_quiet"] = quiet
        m["g_scr_home"] = home
        ctypes.c_uint64.in_dll(m.lib, "g_scr_out").value = m.at("out_told")
        if layout:
            same(self.call("scr_layout", ctypes.cast(A(layout), P).value), 1, "the layout")
        same(self.call("screen_init"), 0, "screen_init")
        m["g_spoilt"] = 0                                         # (a thread's function needn't keep them)
        for w, (x, y) in zip(self.wins.values(), at):
            w.x, w.y = x, y
        self.check()

    def call(self, f, *a):
        args = (Q * 4)(*(v & (1 << 64) - 1 for v in a))
        return self.m.lib.call_it(self.m.at(f) if isinstance(f, str) else f, args)

    def send(self, h, msg, wp=0, lp=0):
        return self.call(self.proc, h, msg, wp, lp)

    # the start
    def GetModuleHandleA(self, name):
        return 0x400000

    def GetCurrentThreadId(self):
        return 0x1234

    def SetProcessDpiAwarenessContext(self, c):
        return 1

    def CreateEventA(self, *a):
        return 0x77

    def SetEvent(self, e):
        return 1

    def os_thread(self, f, arg, stack):
        self.thread = f
        return 0x78

    def WaitForSingleObject(self, e, ms):
        self.call(self.thread)                                    # (its loop for messages ends at once: GetMessage)
        return 0

    def GetMessageA(self, *a):
        return 0

    def RegisterClassExA(self, wc):
        self.proc = Q.from_address(wc + 8).value
        return 0xc001

    def AdjustWindowRect(self, r, style, menu):
        r = (I * 4).from_address(r)
        r[0], r[1], r[2], r[3] = r[0] - BORDER[0], r[1] - BORDER[1], r[2] + BORDER[2], r[3] + BORDER[3]
        return 1

    def CreateWindowExA(self, ex, cls, title, style, x, y, w, h, parent, menu, inst, param):
        hwnd = 0x1000 + 0x10 * self.made
        self.made += 1
        same((style, ex & 0x8000000), (FRAMED, 0x8000000 * self.quiet), "a window's style, and whether a click activates it")
        self.order.append(hwnd)
        self.wins[hwnd] = Window(100, 100, w, h, title)
        self.wins[hwnd].told = self.wins[hwnd].x, self.wins[hwnd].y, self.wins[hwnd].w, self.wins[hwnd].h
        return hwnd

    def RegisterRawInputDevices(self, d, n, size):
        page, usage, flags, self.raws = struct.unpack("<HHIQ", ctypes.string_at(d, 16))
        self.sink = flags                                         # RIDEV_INPUTSINK: also while another window is in front
        same((page, usage, flags & ~(0x100 * self.home), n, size, self.raws), (1, 2, 0, 1, 16, 0 if len(self.wins) > 1 else next(iter(self.wins))), "RegisterRawInputDevices")
        return 1

    def ShowWindow(self, h, how):
        if h not in self.shown:
            self.shown.append(h)
        w = self.wins[h]
        need(not self.quiet or how in (4, 7), "ShowWindow(%d) activates a test's window", how)
        if how == 7:                                              # SW_SHOWMINNOACTIVE
            self.state(h, iconic=True)
        elif w.iconic:                                            # SW_SHOW, SW_SHOWNOACTIVATE, SW_RESTORE
            self.state(h, iconic=False)
        elif how in (4, 9) and w.zoomed:                          # (SW_SHOWNOACTIVATE: the same without activating it)
            self.state(h, zoomed=False)
        return 1

    def vk_init(self):
        self.vulkan += 1
        return 0

    def vt_none(self):
        self.nones += 1

    vk_pipe = vk_init

    def log_str(self, s):
        self.log.append(s)

    def log_nl(self):
        pass

    def MonitorFromWindow(self, h, how):
        return 0x6001 if self.screen else 0

    def GetMonitorInfoW(self, m, at):
        same(m, 0x6001, "GetMonitorInfo")
        need(U.from_address(at).value in (40, 104), "a MONITORINFO's size")
        (x, y), (w, h) = self.origin, self.screen
        (I * 8).from_address(at + 4)[:] = x, y, x + w, y + h, x, y, x + w, y + h - BAR
        return 1

    def vof_room_of(self, w, h, pipe):
        return tiles(w, h, self.rms[pipe])

    # the windows
    def SetWindowTextA(self, h, text):
        self.wins[h].title = text
        return 1

    def frame(self, h):
        return self.wins[h].frame

    def seen(self, h):
        """what is drawn of its frame: with dwm its sides and bottom are invisible but for a line"""
        l, t, r, b = self.wins[h].frame
        return (l + 7, t, r - 7, b - 7) if self.dwm and not self.wins[h].big else (l, t, r, b)

    def GetWindowRect(self, h, r):
        (I * 4).from_address(r)[:] = self.frame(h)
        return 1

    def DwmGetWindowAttribute(self, h, what, r, size):
        same((what, size), (9, 16), "DwmGetWindowAttribute")
        if not self.dwm:
            return 0x80004005
        (I * 4).from_address(r)[:] = self.seen(h)
        return 0

    def placed(self, h, l, t, fw, fh, framed=False):
        """its frame goes there; then it hears where its client area is now, and how large (as from DefWindowProc: the place first), all before SetWindowPos returns"""
        w = self.wins[h]
        if (fw, fh) != (w.fw, w.fh) and not w.zoomed:             # (it says how small and how large it may be)
            info = (I * 10)(0, 0, 9, 9, 9, 9, 200, 40, WIDE + 16, HIGH + 16)
            self.send(h, WM_GETMINMAXINFO, 0, ctypes.addressof(info))
            fw, fh = min(max(fw, info[6]), info[8]), min(max(fh, info[7]), info[9])
        if framed or (fw, fh) != (w.fw, w.fh):
            w.edged()
        w.l, w.t, w.fw, w.fh = l, t, fw, fh
        self.tells_place(h)

    def tells_place(self, h, state=False):
        w = self.wins[h]
        was, w.told = w.told, (w.x, w.y, w.w, w.h)
        if w.iconic:
            if state:
                self.send(h, WM_SIZE, 1, 0)
            return
        if was[:2] != w.told[:2]:
            self.send(h, WM_MOVE, 0, (w.x & 0xffff) | (w.y & 0xffff) << 16)
        if state or was[2:] != w.told[2:]:
            self.last = None
            self.send(h, WM_SIZE, 2 if w.zoomed else 0, w.told[2] | w.told[3] << 16)

    def state(self, h, **to):
        """a window is maximised, minimised, or restored"""
        w = self.wins[h]
        for k, v in to.items():
            if getattr(w, k) == v:
                return
            setattr(w, k, v)
        if "zoomed" in to:
            if w.zoomed:
                w.normal = w.frame
                sw, sh = self.screen or (WIDE, HIGH)
                (l, t, _, b), frame = w.border, w.frame
                w.l, w.t, w.fw, w.fh = -l, -b, sw + 2 * l, sh - BAR + 2 * b                    # (its borders are off the screen)
            else:
                l, t, r, b = w.normal
                w.l, w.t, w.fw, w.fh = l, t, r - l, b - t
        self.tells_place(h, True)

    def raises(self, h, after=0):
        """it is on top of all of them, below them (1), or right behind another"""
        self.order.remove(h)
        self.order.insert({0: 0, 1: len(self.order)}.get(after) if after in (0, 1) else self.order.index(after) + 1, h)

    def SetWindowPos(self, h, after, x, y, w, high, flags):
        need(not self.quiet or flags & 0x10 and (flags & 4 or after == 1), "SetWindowPos(after %s, flags %#x): a test's window is activated, or over others", after, flags)
        if not flags & 4:
            self.raises(h, after or 0)
        if flags & 0x23 == 3:                                     # (neither its place nor its size, nor another frame)
            return 1
        l, t, r, b = self.frame(h)
        x, y = (l, t) if flags & 2 else (x, y)
        w, high = (r - l, b - t) if flags & 1 else (w, high)
        self.placed(h, x, y, w, high, flags & 0x20)
        return 1

    def GetWindowLongPtrA(self, h, what):
        same(what, -16, "GetWindowLongPtr")
        return self.wins[h].style

    def SetWindowLongPtrA(self, h, what, v):
        same(what, -16, "SetWindowLongPtr")
        was, self.wins[h].style = self.wins[h].style, v & 0xffffffff
        return was

    def GetWindowPlacement(self, h, p):
        same(U.from_address(p).value, 44, "GetWindowPlacement")
        w = self.wins[h]
        (U * 2).from_address(p + 4)[:] = 0, 3 if w.zoomed else 1
        (I * 8).from_address(p + 12)[:] = -1, -1, -1, -1, *(w.normal if w.zoomed else w.frame)
        return 1

    def SetWindowPlacement(self, h, p):
        same(U.from_address(p).value, 44, "SetWindowPlacement")
        need(not self.quiet or U.from_address(p + 8).value != 1, "SetWindowPlacement(SW_SHOWNORMAL) activates a test's window")
        w, (l, t, r, b) = self.wins[h], (I * 4).from_address(p + 28)
        if U.from_address(p + 8).value == 3:
            w.zoomed = False                                      # (as it is with WS_MAXIMIZE and its frame anew)
            w.edged()
            w.l, w.t, w.fw, w.fh = l, t, r - l, b - t
            self.state(h, zoomed=True)
        else:
            w.zoomed = False
            self.placed(h, l, t, r - l, b - t)
        return 1

    def IsZoomed(self, h):
        return self.wins[h].zoomed

    def GetSystemMenu(self, h, revert):
        return 0x5000 + h

    def AppendMenuA(self, menu, flags, item, text):
        self.wins[menu - 0x5000].menu.append((flags, item, text))
        return 1

    def PostMessageA(self, h, msg, wp, lp):
        self.post.append((h, msg, wp or 0, lp or 0))
        return 1

    def pump(self):
        """the messages that were posted"""
        while self.post:
            self.send(*self.post.pop(0))

    def GetTickCount(self):
        return self.ticks

    def GetClientRect(self, h, r):
        w = self.wins[h]
        (I * 4).from_address(r)[:] = (0, 0, 0, 0) if w.iconic else (0, 0, w.w, w.h)
        return 1

    def MapWindowPoints(self, a, b, p, n):
        same((b, n), (None, 2), "MapWindowPoints")
        p, w = (I * 4).from_address(p), self.wins[a]
        p[:] = p[0] + w.x, p[1] + w.y, p[2] + w.x, p[3] + w.y
        return 1

    def ScreenToClient(self, h, p):
        p, w = (I * 2).from_address(p), self.wins[h]
        p[:] = p[0] - w.x, p[1] - w.y
        return 1

    def ClientToScreen(self, h, p):
        self.asked = h
        p, w = (I * 2).from_address(p), self.wins[h]
        p[:] = p[0] + w.x, p[1] + w.y
        return 1

    def over(self, x, y):
        """the window at a place of the screen"""
        for l, t, r, b in self.above:
            if l <= x < r and t <= y < b:
                return OTHER
        for h in self.order:                                      # (the one on top first)
            l, t, r, b = self.frame(h)
            if not self.wins[h].iconic and l <= x < r and t <= y < b:
                return h
        return OTHER if 0 <= x < WIDE and 0 <= y < HIGH else 0

    def WindowFromPoint(self, p):
        return self.over(signed(p & 0xffffffff), signed(p >> 32))

    def GetForegroundWindow(self):
        return self.front

    def SetForegroundWindow(self, h):
        if not self.lets and h != self.front:
            return 0
        self.activate(h)
        return 1

    def activate(self, h):
        """another window is in front now"""
        was, self.front = self.front, h
        if h in self.wins:
            self.raises(h)
        if was == h:
            return
        if was in self.wins:
            self.send(was, WM_ACTIVATE, 0, h if h in self.wins else 0)
            self.send(was, WM_KILLFOCUS, h if h in self.wins else 0)
        self.given_back()
        if h in self.wins:
            self.send(h, WM_ACTIVATE, 1, was if was in self.wins else 0)

    def given_back(self):
        """the window has given the mouse back while the guest had a button: that goes up"""
        if not self.hook and self.ui:
            self.ui = self.want = 0

    def IsIconic(self, h):
        return self.wins[h].iconic

    def DefWindowProcA(self, *a):
        return 0

    # the cursor, the timer, the keyboard's hook
    def GetCursorPos(self, p):
        (I * 2).from_address(p)[:] = self.x, self.y
        return 1

    def within(self, x, y):
        l, t, r, b = self.clip or (0, 0, WIDE, HIGH)
        return min(max(x, l), r - 1), min(max(y, t), b - 1)

    def SetCursorPos(self, x, y):
        self.x, self.y = self.within(x, y)
        w = self.wins[self.asked]
        self.last = list(self.wins).index(self.asked), self.x - w.x, self.y - w.y
        return 1

    def ClipCursor(self, r):
        self.clip = tuple((I * 4).from_address(r)) if r else None
        need(not self.clip or self.clip[0] < self.clip[2] and self.clip[1] < self.clip[3], "ClipCursor: %r", self.clip)
        self.x, self.y = self.within(self.x, self.y)
        return 1

    def LoadIconA(self, inst, name):
        same(name, 1, "the program's icon")
        return 0x9001

    def LoadCursorA(self, inst, name):
        same(name, 32512, "a cursor of Windows'")
        return ARROW

    def CreateIconFromResourceEx(self, at, size, icon, version, w, h, flags):
        same((icon, version, h, flags), (0, 0x30000, w, 0), "CreateIconFromResourceEx")
        same((w % 64, w // 64 in range(1, ZOOM + 1), size), (0, True, 44 + w * w * 4 + w * w // 8), "the cursor's resource")
        self.icons += 1
        self.glyph = ctypes.string_at(at, size) if self.look else None
        return GLYPH

    def SetCursor(self, c):
        was, self.shape = self.shape, c or 0
        return was

    def DestroyCursor(self, c):
        same(c, GLYPH, "a cursor destroyed")
        need(self.shape != GLYPH or self.hook, "the cursor that is shown is destroyed")
        return 1

    def SetTimer(self, h, n, ms, f):
        self.timer = h, n
        return n

    def KillTimer(self, h, n):
        same((h, n), self.timer, "KillTimer")
        self.timer = None
        return 1

    def tick(self, moves=False):
        if self.timer:
            was = self.x, self.y
            self.send(self.timer[0], WM_TIMER, self.timer[1])
            if moves or (self.x, self.y) != was:                  # (the module has moved the cursor: Windows says so, too)
                self.message(WM_MOUSEMOVE)
            self.check()

    def SetWindowsHookExA(self, kind, f, inst, thread):
        same((kind, thread, self.hook), (13, 0, None), "SetWindowsHookEx")
        self.hook = f
        return HOOK

    def UnhookWindowsHookEx(self, h):
        need(h == HOOK and self.hook, "UnhookWindowsHookEx")
        self.hook = None
        return 1

    def CallNextHookEx(self, *a):
        return 0

    def key(self, vk, scan, down, extended=0):
        """a key of the host's"""
        if not self.hook:
            return
        k = ctypes.create_string_buffer(struct.pack("<IIIIQ", vk, scan, extended | (0 if down else 0x80), 0, 0))
        same(self.call(self.hook, 0, 0x100 + (not down), ctypes.addressof(k)), 1, "a key while the window has the keyboard")

    def GetKeyState(self, k):
        return -32768 if k == 0x10 and self.shift or k in self.held else 0

    def GetAsyncKeyState(self, k):
        b = {1: R if self.swapped else L, 2: L if self.swapped else R, 4: M}[k]
        return -32768 if self.keys & b else self.rnd.choice((0, 1))                    # (bit 0: it has been down since the last call)

    def GetSystemMetrics(self, n):
        same(n, 23, "GetSystemMetrics")
        return self.swapped

    # the hand
    def GetRawInputData(self, h, what, at, size, header):
        same((h, what, header, U.from_address(size).value), (INPUT, 0x10000003, 24, 64), "GetRawInputData")
        d = struct.pack("<IIQQHHHHIiiI", 0, 48, 0, 0, 0, 0, self.mouse[2], 0, 0, self.mouse[0], self.mouse[1], 0)
        ctypes.memmove(at, d, len(d))
        return len(d)

    def raw(self, dx, dy, flags=0):
        if self.front in self.wins:                               # (only the window in front hears of it)
            self.mouse = dx, dy, flags
            self.send(self.raws or self.front, WM_INPUT, 0, INPUT)

    def message(self, msg):
        h = self.over(self.x, self.y)
        if self.ole or h not in self.wins:
            return
        w = self.wins[h]
        x, y = self.x - w.x, self.y - w.y
        if 0 <= x < w.w and 0 <= y < w.h:
            self.send(h, WM_SETCURSOR, h, 1 | msg << 16)
            self.send(h, msg, sum(MK[b] for b in MK if self.keys & b), x | y << 16)

    def tell(self, *what):
        """Windows' two messages, in either order"""
        for f in self.rnd.sample(what, len(what)):
            f()
        self.check()

    def move(self, dx, dy):
        """the mouse moves so many counts, and the cursor as many pixels, as far as it may"""
        was = self.x, self.y
        self.x, self.y = self.within(self.x + dx, self.y + dy)
        self.tell(lambda: self.raw(dx, dy), lambda: self.message(WM_MOUSEMOVE) if (self.x, self.y) != was or self.rnd.random() < .5 else None)

    def to(self, x, y, win=0):
        """the cursor goes to a pixel of a window"""
        w = list(self.wins.values())[win]
        self.move(w.x + x - self.x, w.y + y - self.y)

    def down(self, b):
        was, self.keys = self.keys, self.keys | b
        if was == self.keys:
            return
        h = self.over(self.x, self.y)
        if not self.ole:
            self.activate(h)
        self.counts(lambda: self.raw(0, 0, RAW[b]), lambda: self.message(DOWN[b]))

    def up(self, b):
        was, self.keys = self.keys, self.keys & ~b
        if was == self.keys:
            return
        self.counts(lambda: self.raw(0, 0, RAW[b] * 2), lambda: self.message(DOWN[b] + 1))

    def counts(self, *what):
        """a button, and what it should be to the guest"""
        if self.hook:
            if self.keys != self.ui:
                self.ui = self.want = self.keys
        for f in self.rnd.sample(what, len(what)):
            had = self.hook
            f()
            if self.hook and not had:                             # (the click that takes the mouse: its end is nothing to the guest, unless a button has stayed down there)
                self.ui, self.kept = self.kept, 0
        self.check()

    def frees(self):
        """Ctrl and Alt: the window gives the mouse back"""
        for k in ((0x11, 0x1d, 1), (0x12, 0x38, 1), (0x12, 0x38, 0), (0x11, 0x1d, 0)):
            self.key(*k)
        self.check()

    # the guest
    def heard(self):
        """what its mouse has got since the last time: (x, y, pipe, buttons), or ("moved", dx, dy, buttons)"""
        m, out = self.m, []
        ring = (U * 64).in_dll(m.lib, "g_ms_ring")
        while m["g_ms_head"] != m["g_ms_tail"]:
            v = ring[m["g_ms_head"]]
            m["g_ms_head"] = (m["g_ms_head"] + 1) % 64
            b = v >> 24 & 7
            if b and not self.guest:
                self.presses += 1
            self.guest = b
            if v >> 31:
                out.append(("moved", (v & 0xfff ^ 0x800) - 0x800, (v >> 12 & 0xfff ^ 0x800) - 0x800, b))
            else:
                out.append((v & 0xfff, v >> 12 & 0xfff, v >> 27 & 15, b))
        if m["g_ms_host"]:                                        # (sys/mouse.asm has no use for it then)
            m["g_ms_rdx"] = m["g_ms_rdy"] = 0
        return out

    def typed(self):
        m, ring = self.m, (ctypes.c_uint8 * 64).in_dll(self.m.lib, "g_kb_ring")
        out = []
        while m["g_kb_head"] != m["g_kb_tail"]:
            out.append(ring[m["g_kb_head"]])
            m["g_kb_head"] = (m["g_kb_head"] + 1) % 64
        return out

    def place(self):
        v = self.m["g_ms_hpos"]
        return v & 0xfff, v >> 12 & 0xfff, v >> 27

    def picture(self, k):
        """where window k's picture is on the screen: (x, y, width, height), and its size in the guest's pixels"""
        w, (gw, gh) = list(self.wins.values())[k], self.size(k)
        x, y, pw, ph = fit(w.w, w.h, gw, gh, w.big)
        return w.x + x, w.y + y, pw, ph, gw, gh

    def pixel(self, k, x, y):
        """the guest's pixel in window k that is at a place of the screen"""
        l, t, pw, ph, gw, gh = self.picture(k)
        return inwards(x - l, pw, gw), inwards(y - t, ph, gh)

    def shows(self, k, x, y):
        """the place of the screen where a pixel of the guest's in window k is"""
        l, t, pw, ph, gw, gh = self.picture(k)
        return l + outwards(x, pw, gw), t + outwards(y, ph, gh)

    def grows(self, k, w, h):
        """a person gives window k a client area of that size"""
        hwnd = list(self.wins)[k]
        l, t, r, b = self.frame(hwnd)
        self.placed(hwnd, l, t, w + r - l - self.wins[hwnd].w, h + b - t - self.wins[hwnd].h)
        self.settles()

    def item(self, k, which):
        """an item of window k's own in its title bar's menu"""
        self.send(list(self.wins)[k], WM_SYSCOMMAND, which)
        self.settles()

    def maximised(self, k, on=True):
        self.state(list(self.wins)[k], zoomed=on)
        self.settles()

    def types(self, key, down, again=False):
        """a key of the host's: the hook's, or a message for the window in front"""
        vk, scan = key
        if self.hook:
            self.key(vk, scan, down)
            return
        alt, h = 0x12 in self.held, self.keyed()
        self.held = self.held | {vk} if down else self.held - {vk}
        if h in self.wins:
            self.send(h, (WM_KEYDOWN if down else WM_KEYUP) + 4 * alt, vk, 1 | scan << 16 | (again or not down) << 30 | (not down) << 31)

    def keyed(self):
        """the window that has the keyboard"""
        return self.front

    def loads(self, *sizes):
        """the guest's displays get other sizes (gfx/vk.asm disp_format), and the windows hear of it"""
        for n, (w, h) in enumerate(sizes):
            at = (P * self.m.PIPES).in_dll(self.m.lib, "g_pipes")[n]
            U.from_address(at + self.m.VW).value, U.from_address(at + self.m.VH).value = w, h
            self.call("scr_place")
            self.call("sized", at)
        same([p[1] for p in self.post], [self.m.SIZE] * len(sizes), "what is posted to the windows")
        self.last = None
        self.pump()
        self.settles()

    def settles(self):
        """what was posted, and Windows' own message about the mouse, after a window has changed under the cursor"""
        self.pump()
        self.tell(lambda: self.message(WM_MOUSEMOVE))

    def field(self, k, at):
        return U.from_address(ctypes.addressof(ctypes.c_char.in_dll(self.m.lib, "g_windows")) + k * self.m.WIN + at)

    def spot(self, n):
        """pipe n's display: the window it is in (its number), and where in that"""
        at = (P * self.m.PIPES).in_dll(self.m.lib, "g_pipes")[n]
        wins = ctypes.addressof(ctypes.c_char.in_dll(self.m.lib, "g_windows"))
        return ((Q.from_address(at + self.m.SWIN).value - wins) // self.m.WIN, signed(U.from_address(at + self.m.SX).value),
                signed(U.from_address(at + self.m.SY).value))

    def size(self, k):
        """window k's picture, in the guest's pixels, as the module has it"""
        return self.field(k, self.m.W).value, self.field(k, self.m.H).value

    def corner(self, k):
        """where window k is: its corner that is seen"""
        return self.seen(list(self.wins)[k])[:2]

    def drag(self, k, dx, dy):
        """window k moved by the person"""
        h = list(self.wins)[k]
        l, t, r, b = self.frame(h)
        self.placed(h, l + dx, t + dy, r - l, b - t)

    def press(self):
        """g_scr_press: how often a button has been pressed, and which are held"""
        v = self.m["g_scr_press"]
        return v >> 3, v & 7

    # the host (host/dragout.asm)
    def close_asked(self, h):
        self.closes.append(h)
        return self.stays

    def out_told(self, h):
        need(h in self.wins, "told of a window that isn't ours: %x", h or 0)
        need(self.hook and self.keys | self.guest, "told without a button, or without the mouse")
        self.tells.append(h)

    def told(self):
        n, self.tells = len(self.tells), []
        return n

    def leaves(self):
        """the cursor is let out, if it can be: then Windows has the mouse for its drag"""
        self.heard()
        was, self.m["g_ms_rdx"], self.m["g_ms_rdy"] = self.press(), 5, 3                # (the hand has moved since the guest looked last)
        ok = self.call("scr_leave")
        if ok:
            need(not self.out, "let out twice")
            self.out, self.ole, self.left, self.ui = SimpleNamespace(guest=self.guest, press=was, place=self.place()), True, self.ui, 0
        self.check()
        return ok

    def returns(self):
        """back in the window: 1, and 0 if Windows doesn't let it be the one in front"""
        self.ole = False
        need(self.call("scr_over") in (RIM, IN), "that isn't over the window")          # (as the host knows that they are back)
        ok = self.call("scr_return")
        if ok:
            self.out, self.ui = None, self.left
            if self.keys != self.ui:
                self.ui = self.want = self.keys
        self.check()
        return ok

    def ends(self, how):
        """Windows' drag is over, and then IRIX's: the guest's button goes up, or it doesn't end: the button stays"""
        self.ole = False
        self.check()
        self.call(how)
        self.out = None
        self.want, self.kept = (0, 0) if how == "scr_let_go" else (self.want, self.left)
        self.check()

    # what is always so
    def check(self):
        m, has = self.m, [h for h, w in self.wins.items() if TAKEN in w.title]
        need(not self.trouble, "%s", "; ".join(self.trouble[:3]))
        same((m["g_crooked"], m["g_spoilt"]), (0, 0), "calls with a crooked stack, registers that weren't kept")
        need(len(has) == bool(self.hook) and all(TAKEN in w.title or FREE in w.title for w in self.wins.values()), "the titles: %r", [w.title for w in self.wins.values()])
        self.given_back()
        if not self.hook:
            need(self.clip is None and not m["g_ms_host"] and not self.timer and self.shape == ARROW, "the mouse isn't free: clipped to %r, host mode %d, the timer %r, the cursor %x", self.clip, m["g_ms_host"], self.timer, self.shape)
        else:
            n = list(self.wins).index(has[0])
            l, t, pw, ph, gw, gh = self.picture(n)
            if self.bounds:                                       # (a grab's, of the guest's pixels)
                (x0, y0), (x1, y1) = self.shows(n, *self.bounds[:2]), self.shows(n, *self.bounds[2:])
                same(self.clip, (x0, y0, x1 + 1, y1 + 1), "where the cursor is kept: the guest's bounds")
            else:
                same(self.clip, (l, t, l + pw, t + ph), "where the cursor is kept")
            need(not self.out, "the window has the mouse, and the cursor is out of it")
            if m["g_ms_host"]:
                x, y, p = self.place()
                if (n, self.x - self.wins[has[0]].x, self.y - self.wins[has[0]].y) == self.last:      # (where the module put it: the place it meant is shown there)
                    same((self.shows(n, x, y), p), ((self.x, self.y), n), "the place for the guest's pointer, where the cursor was put")
                else:
                    x1, y1 = self.pixel(n, self.x, self.y)
                    if self.bounds:
                        x1, y1 = min(max(x1, self.bounds[0]), self.bounds[2]), min(max(y1, self.bounds[1]), self.bounds[3])
                    same((x, y, p), (x1, y1, n), "the place for the guest's pointer")
        for k, w in enumerate(self.wins.values()):                # what the module has of the windows' sizes
            if not w.iconic:
                same((self.field(k, m.CW).value, self.field(k, m.CH).value, self.field(k, m.BIG).value), (w.w, w.h, int(w.big)), "window %d's client area, and whether it's a large one", k)
        for e in self.heard():
            need(e[0] == "moved" or e[:3] == self.place(), "a button's place: %r, not %r", e[:3], self.place())
        if self.out:
            same((self.guest, self.press()), (self.out.guest, self.out.press), "the guest's buttons while the cursor is out")
            same((m["g_ms_rdx"], m["g_ms_rdy"], self.place()), (0, 0, self.out.place), "the guest's pointer while the cursor is out")
        if not self.raws:                                         # (with --raw-mouse Windows' raw input tells of the click that takes the mouse as well)
            same(self.guest, self.want, "the guest's buttons")
            if not self.out:
                same(self.press()[1], self.ui, "g_scr_press")


class Home(Host):
    """the window of a machine that B2R's interface runs (b2r --home): what that says to it (host/page.inc), and that's own windows: a tab's, and one of
    a tab that was pulled off"""
    TAB, OWN, PID = 0x7001, 0x7002, 4321

    def __init__(self, **how):
        self.frames = {self.TAB: (200, 100, 1500, 1100), self.OWN: (1900, 300, 1200, 900)}         # their client areas: left, top, width, height
        self.parent, self.owner, self.hid, self.focus, self.under = {}, {}, set(), 0, 0
        self.freed, self.threads = 0, []                          # how often the interface was told that the mouse is free; what the windows' thread was told
        super().__init__(home=True, monitor=True, at=(), **how)

    it = property(lambda h: next(iter(h.wins)))
    out_of_sight = property(lambda h: (h.it in h.hid, h.field(0, h.m.HIDDEN).value))

    def lies(self, frame, x, y, wide, high):
        """the interface says where in one of its windows the machine's is to lie"""
        self.send(self.it, self.m.HOST, frame, x | y << 16 | wide << 32 | high << 48)
        self.settles()

    def SetParent(self, h, p):
        was, self.parent[h] = self.parent.get(h), p
        return was

    def IsWindow(self, h):
        return h in self.wins

    def SetFocus(self, h):
        was, self.focus = self.focus, h
        return was

    def GetCurrentProcessId(self):
        return self.PID

    def PostThreadMessageA(self, thread, msg, wp, lp):
        self.threads.append((thread, msg, wp or 0, lp or 0))
        return 1

    def PostMessageA(self, h, msg, wp, lp):
        if h not in self.frames:
            return super().PostMessageA(h, msg, wp, lp)
        same((msg, wp or 0, lp, self.held), (self.m.HOSTED, 0, self.PID, set()), "what the interface is told, and the keys held then")
        self.freed += 1
        self.focus = 0                                            # (it takes the keyboard)
        return 1

    def SetWindowLongPtrA(self, h, what, v):
        if what != -8:
            return super().SetWindowLongPtrA(h, what, v)
        was, self.owner[h] = self.owner.get(h), v
        return was

    def SetWindowPos(self, h, after, x, y, w, high, flags):
        if self.parent.get(h) and not flags & 2:                  # (a part of another's client area: from its corner)
            x, y = x + self.frames[self.parent[h]][0], y + self.frames[self.parent[h]][1]
        if flags & 0x40:
            self.hid.discard(h)
        return super().SetWindowPos(h, after, x, y, w, high, flags)

    def raises(self, h, after=0):
        if after in (0, 1) or after in self.order:
            super().raises(h, after)
        else:
            self.under = after

    def ShowWindow(self, h, how):
        if how == 0:
            self.hid.add(h)
            return 1
        self.hid.discard(h)
        return super().ShowWindow(h, how)

    def over(self, x, y):
        was, self.order = self.order, [h for h in self.order if h not in self.hid]
        h, self.order = super().over(x, y), was
        return next((f for f, (l, t, w, b) in self.frames.items() if l <= x < l + w and t <= y < t + b), h) if h == OTHER else h

    def activate(self, h):
        """a click in a part of another window makes that one the window in front; the interface tells the machine's, at once or a little later"""
        ours, was = next(iter(self.wins), 0), self.front
        lies, top = self.parent.get(ours), self.parent.get(h) or h
        super().activate(top)
        if lies and was != top and lies in (was, top):
            if top != lies and self.focus == ours:
                self.focus = 0
                self.send(ours, WM_KILLFOCUS)
                self.given_back()
            say = ours, self.m.FRONT, int(top == lies), 0
            if self.rnd.random() < .5: self.send(*say)
            else: self.post.append(say)

    def raw(self, dx, dy, flags=0):
        lies = self.parent.get(self.it)
        if self.front == self.it or lies and self.front == lies and self.sink:
            self.mouse = dx, dy, flags
            self.send(self.raws, WM_INPUT, int(self.front != self.it), INPUT)

    def keyed(self):
        return self.front if self.front in self.wins else self.focus if self.front in self.frames else 0

    def frees(self):
        for key, down in ((CTRL, 1), (ALT, 1), (ALT, 0), (CTRL, 0)):          # (once it's free the keys come as messages: that's when the interface is told)
            self.types(key, down)
        self.check()

    def check(self):
        self.pump()
        super().check()


# ── the tests ───────────────────────────────────────────────────────────────────────────────────

WAYS = dict(left=(-1, 0, 0, 500), right=(1, 0, 1279, 500), top=(0, -1, 600, 0), bottom=(0, 1, 600, 1023))


def takes(h, x=None, y=None, win=0):
    """the person clicks in the window, in its middle if nowhere else: it has the mouse"""
    w = list(h.wins.values())[win]
    h.to(w.w // 2 if x is None else x, w.h // 2 if y is None else y, win)
    h.down(L)
    h.up(L)
    need(h.hook, "the window hasn't taken the mouse")


def t_capture():
    """the window takes the mouse at a click, and gives it back"""
    for b, other in ((L, R), (M, L), (R, M)):
        h = Host()
        h.to(100, 200)
        need(not h.hook, "taken without a click")
        h.down(b)
        need(h.hook, "the window hasn't taken the mouse")
        h.up(b)
        same((h.guest, h.presses, h.press()), (0, 0, (0, 0)), "what the guest has of the click that takes the mouse")
        h.down(b)
        same((h.guest, h.press()), (b, (1, b)), "a button")
        h.move(5, -3)
        same(h.place(), (105, 197, 0), "the place")
        h.down(other)
        same((h.guest, h.press()), (b | other, (1, b | other)), "another one as well")
        h.up(b)
        same((h.guest, h.press()), (other, (1, other)), "the first one up")
        h.up(other)
        same((h.guest, h.press()), (0, (1, 0)), "all up")
        h.down(b)
        same((h.guest, h.press()), (b, (2, b)), "the next press")
        h.frees()
        need(not h.hook, "Ctrl and Alt haven't freed the mouse")
        same((h.guest, h.press()), (0, (2, 0)), "the buttons when the mouse is free")
        keys = h.typed()
        same((len(keys), {k | 0x80 for k in keys[:2]}), (4, set(keys[2:])), "Ctrl and Alt, down and up")
        h.up(b)
        h.move(3, 3)
        same((h.guest, h.presses, h.told()), (0, 2, 0), "what the guest hears afterwards")
        h.activate(OTHER)
        takes(h)
        h.down(L)
        h.key(0x41, 0x1e, 1)
        a = h.typed()
        h.activate(OTHER)
        h.check()
        same((bool(h.hook), h.guest, h.press(), h.typed()), (False, 0, (3, 0), [a[0] | 0x80]), "with another window in front")
        h.up(L)


def t_edges():
    """pushing on past an edge with a button held"""
    h = Host()
    takes(h)
    for name, (dx, dy, x, y) in WAYS.items():
        push = lambda n: h.move(n * dx, n * dy)
        h.to(x, y)
        push(500)
        same(h.told(), 0, "%s: told without a button", name)
        h.down(L)
        push(PUSH - 1)
        same(h.told(), 0, "%s: not far enough", name)
        push(1)
        same(h.told(), 1, "%s: far enough", name)
        for _ in range(PUSH // 4):
            push(8)
        same(h.told(), 2, "%s: in small steps", name)
        push(1000)
        same(h.told(), 1, "%s: at once", name)
        for k in range(10):                                       # (along the edge)
            h.move(9 * (-1) ** k * (dy != 0), 9 * (-1) ** k * (dx != 0))
        same(h.told(), 0, "%s: along the edge", name)
        push(40)
        push(-NEAR)                                               # (no longer at the edge)
        push(NEAR)
        push(PUSH - NEAR - 1)
        same(h.told(), 0, "%s: and back in between", name)
        push(1)
        same(h.told(), 1, "%s: and again", name)
        push(40)
        h.up(L)
        push(40)
        h.down(L)
        push(40)
        same(h.told(), 0, "%s: with the button up in between", name)
        push(40)
        h.m["g_cur_blank"] = 1                                    # (the guest has a program with the pointer hidden: its motion is relative)
        push(500)
        same(h.told(), 1, "%s: with the pointer hidden", name)
        h.m["g_cur_blank"] = 0
        h.up(L)
    h.to(0, 0)
    h.down(L)
    h.move(-32, -32)
    same(h.told(), 1, "past two edges at a corner")
    h.up(L)
    h.frees()
    h.to(-300, 400)
    h.down(L)
    h.move(-500, 0)
    same(h.told(), 0, "a push without the mouse")
    h = Host(raw=True)
    takes(h)                                                      # (the guest may have heard of that click: Windows' raw input tells of it, too)
    number = h.press()[0] + 1
    h.to(0, 400)
    h.down(L)
    for _ in range(9):
        h.move(-500, 0)
    same((h.told(), h.leaves(), h.guest, h.press()), (0, 0, L, (number, L)), "with --raw-mouse")
    h.up(L)
    same((h.guest, h.press()), (0, (number, 0)), "the button up, with --raw-mouse")


def out(h, way="left", b=L):
    """a person holds a button and pushes on past an edge, and the cursor is let out"""
    dx, dy, x, y = WAYS[way]
    h.down(b)
    h.to(x, y)
    h.move(PUSH * dx, PUSH * dy)
    need(h.told(), "the host isn't told")
    number = h.press()
    need(h.leaves(), "the cursor isn't let out")
    need(not h.hook and h.clip is None, "the window still has the mouse")
    same((h.guest, h.press(), h.place()[:2]), (b, number, (x, y)), "the guest, with the cursor out")
    return number


def works(h):
    """after all that the window is as ever"""
    h.activate(OTHER)
    n = h.presses
    number = h.press()[0]
    w = next(iter(h.wins.values()))
    takes(h, min(300, w.w // 2), min(300, w.h // 2))
    for b in (L, R):
        h.down(b)
        same((h.guest, h.press()), (b, (number + 1, b)), "a button, later")
        h.move(1, 2)
        h.up(b)
        number += 1
    same((h.guest, h.presses), (0, n + 2), "the guest's buttons, later")
    h.frees()


def t_out():
    """the cursor is let out of the window, and back in: all goes on as if it had never been away"""
    for way in WAYS:
        for b in (L, M, R):
            h = Host()
            takes(h)
            number = out(h, way, b)
            for p in ((-100, 300), (700, -200), (400, 400), (1500, 1100)):
                h.to(*p)
            same(h.call("scr_over"), NONE, "the place")
            h.to(400, 300)
            same((h.guest, h.press()), (b, number), "the guest, with the cursor out")
            same((h.call("scr_over"), h.call("scr_pressed")), (IN, b), "the place and the button")
            need(h.returns(), "not back in the window")
            same((bool(h.hook), h.guest, h.press(), h.presses, h.place()), (True, b, number, 1, (400, 300, 0)), "back in the window")
            h.move(10, 10)
            dx, dy, x, y = WAYS[way]
            h.to(x - 9 * dx, y - 9 * dy)
            h.move(PUSH * dx, PUSH * dy)
            same((h.told(), h.press()), (1, number), "pushes, again")
            need(h.leaves(), "the cursor isn't let out again")
            h.to(200, 100)
            need(h.returns(), "not back in the window")
            h.up(b)
            same((h.guest, h.press(), h.presses), (0, (number[0], 0), 1), "let go in the window")
            works(h)


def t_returns():
    """back in the window with other buttons, or while another window is in front"""
    h = Host()
    takes(h)
    number = out(h)
    h.keys = 0                                                    # (let go as it came back: nobody has told the window)
    h.to(500, 600)
    need(h.returns(), "not back in the window")
    same((h.guest, h.place(), h.press()), (0, (500, 600, 0), (number[0], 0)), "let go outside, back in the window")
    works(h)
    takes(h)
    number = out(h, b=R)
    h.down(L)
    h.to(700, 100)
    need(h.returns(), "not back in the window")
    same((h.guest, h.press()), (L | R, (number[0], L | R)), "with another button")
    h.up(L)
    h.up(R)
    works(h)
    takes(h)
    number = out(h)
    h.activate(OTHER)                                             # (the drag has brought another window to the front)
    h.to(700, 100)
    h.lets = False
    need(not h.returns(), "back in the window, with another one in front")
    same((bool(h.hook), h.guest, h.press()), (False, L, number), "Windows doesn't let it")
    h.lets = True
    need(h.returns(), "not back in the window")
    same((h.front in h.wins, h.guest, h.press()), (True, L, number), "with the window in front again")
    h.up(L)
    works(h)
    takes(h)
    number = out(h)
    h.front = 0                                                   # (none is)
    h.to(700, 100)
    need(h.returns() and h.front in h.wins, "not back in the window")
    h.up(L)
    works(h)
    need(not h.call("scr_return"), "back without having been out")
    h.call("scr_let_go")
    same((h.heard(), bool(h.hook)), ([], False), "let go without having been out")


def t_ends():
    """the drag is over, somewhere else: the guest's button goes up where its pointer is, or it stays down until the person's next click"""
    for way, (dx, dy, x, y) in WAYS.items():
        for b in (L, M):
            h = Host()
            takes(h)
            number = out(h, way, b)
            h.to(-200, 200)
            h.up(b)
            same(h.guest, b, "the guest's button, with the files dropped")
            h.ole, h.out, h.want = False, None, 0
            h.call("scr_let_go")
            same((h.heard(), h.press()), ([(x, y, 0, 0)], (number[0], 0)), "the guest's button goes up")
            h.call("scr_let_go")
            same(h.heard(), [], "a second time")
            works(h)
    h = Host()
    takes(h)
    number = out(h)
    h.to(-200, 200)
    h.up(L)
    h.ole = False
    for p in ((300, 300), (-100, 300), (400, 400)):               # IRIX's drag isn't over yet: clicks in the window don't count
        h.to(*p)
        h.down(L)
        need(not h.hook, "taken while the guest has the old button down")
        h.up(L)
    same((h.guest, h.press(), h.presses), (L, number, 1), "clicks before the drag is over")
    h.ends("scr_keep")
    same((h.guest, h.press(), h.presses), (L, (number[0], 0), 1), "the button stays down")
    h.to(-100, 300)
    h.down(L)
    h.up(L)
    h.to(300, 300)
    h.down(L)                                                     # this one takes the mouse: what the guest drags is there now,
    same((bool(h.hook), h.guest, h.presses, h.press(), h.place()), (True, L, 1, (number[0] + 1, L), (300, 300, 0)), "the click that takes the mouse")
    h.move(200, 50)
    h.up(L)                                                       # and drops here
    same((h.guest, h.presses, h.press(), h.place()), (0, 1, (number[0] + 1, 0), (500, 350, 0)), "let go")
    h.frees()
    works(h)
    for how in ("frees", "out"):                                  # the same, but without letting go there
        takes(h)
        out(h)
        h.ends("scr_keep")
        h.up(L)
        h.to(300, 300)
        h.down(R)
        need(h.hook and h.guest == L, "the click that takes the mouse")
        if how == "out":                                          # (they can go out again)
            h.to(9, 300)
            h.move(-PUSH, 0)
            same((h.told(), h.leaves()), (1, 1), "out again")
            h.ends("scr_let_go")
        else:
            h.frees()
        same((h.guest, h.press()[1], h.kept), (0, 0, 0), "the guest's button")
        h.up(R)
        works(h)


def t_refused():
    """the cursor isn't let out: without the mouse, without a button, or when it has gone from the edge"""
    h = Host()
    same(h.leaves(), 0, "before the window has the mouse")
    takes(h)
    h.to(0, 300)
    same(h.leaves(), 0, "without a button")
    h.down(L)
    for p, ok in (((NEAR, 300), 0), ((300, NEAR), 0), ((1279 - NEAR, 300), 0), ((300, 1023 - NEAR), 0), ((1280 - NEAR, 300), 1)):
        h.to(*p)
        number = h.press()
        same(h.leaves(), ok, "at %d, %d" % p)
        if not ok:
            same((bool(h.hook), h.guest, h.press()), (True, L, number), "as if nothing had been")
    h.ends("scr_let_go")
    h.up(L)
    works(h)
    h.send(next(iter(h.wins)), WM_MOUSEMOVE, SCRIPTED, 100 | 100 << 16)                   # (a script's: from then on the mouse is its own)
    same(h.heard(), [(100, 100, 0, 0)], "a script's motion")
    h.to(100, 100)
    h.down(L)
    h.up(L)
    need(not h.hook, "the window takes the mouse from a script")
    same(h.leaves(), 0, "from a script")


def t_over():
    """where the cursor is: over the window, near its edges, over its frame, over another one"""
    h = Host(displays=((1280, 1024), (800, 600)), layout=b"side,apart", at=((100, 100), (2000, 900)))
    for n, w in enumerate(h.wins.values()):
        l, t, r, b = BORDER
        lines = [(x, y) for x in list(range(-l - 3, 12)) + list(range(w.w - 12, w.w + r + 3)) for y in (-t, -1, 0, 5, EDGE, 300, w.h - EDGE, w.h - 1, w.h, w.h + b)]
        lines += [(x, y) for y in list(range(-t - 3, 12)) + list(range(w.h - 12, w.h + b + 3)) for x in (-1, 0, EDGE - 1, EDGE, 300, w.w - EDGE - 1, w.w - EDGE, w.w)]
        for x, y in lines:
            h.x, h.y = w.x + x, w.y + y
            near = min(x, y, w.w - 1 - x, w.h - 1 - y)            # how far inside
            want = NONE if not (-l <= x < w.w + r and -t <= y < w.h + b) else FRAME if near < 0 else RIM if near < EDGE else IN
            same(h.call("scr_over") & 0xffffffff, want, "window %d at %d, %d", n, x, y)
    h.x, h.y = 400, 400
    same(h.call("scr_over"), IN, "over it")
    h.above = [(300, 300, 900, 900)]                              # (there is another one over it)
    same(h.call("scr_over"), NONE, "over another")
    h.x = h.y = -5
    same(h.call("scr_over"), NONE, "over nothing")
    h.check()


def t_pressed():
    """the buttons that are held, as Windows' messages name them"""
    h = Host()
    for h.swapped in (False, True):
        for h.keys in range(8):
            same(h.call("scr_pressed"), h.keys, "the buttons, %s", "changed about" if h.swapped else "as they are")


def t_escape():
    """the Esc key, typed for the host: as if the person had"""
    h = Host()
    first = next(iter(h.wins))
    h.send(first, h.m.ESC)
    esc = h.typed()
    takes(h)
    h.key(0x1b, 1, 1)
    h.key(0x1b, 1, 0)
    same((esc, len(esc), esc[1] - esc[0]), (h.typed(), 2, 0x80), "the Esc key")
    h.key(0x1b, 1, 1)
    h.typed()
    h.down(L)
    h.to(0, 300)
    h.move(-PUSH, 0)
    need(h.leaves(), "the cursor isn't let out")
    same(h.typed(), [esc[1]], "a key that is held goes up when the cursor is let out")
    h.send(first, h.m.ESC)
    same(h.typed(), esc, "the Esc key, with the cursor out")
    h.ends("scr_let_go")
    h.up(L)
    h.frees()
    h.typed()
    h.send(first, h.m.AGAIN)                                      # the keys that end IRIX's X server, likewise
    again = h.typed()
    takes(h)
    for down in 1, 0:
        for key in ((0xa2, 0x1d, down), (0xa0, 0x2a, down), (0x7b, 0x58, down), (0x6f, 0x35, down, 1)):
            h.key(*key)
    same((again, len(again)), (h.typed(), 8), "left Ctrl, left Shift, F12 and the keypad's /")


def t_two():
    """two windows: from one into the other with a button held, and out of both"""
    h = Host(displays=((1280, 1024), (1280, 1024)), layout=b"side,apart", at=((100, 100), (2000, 900)))
    one, two = h.wins
    takes(h)
    h.down(L)
    number = h.press()
    h.to(1270, 400)
    h.move(PUSH, 0)
    h.tick()
    same((h.told(), TAKEN in h.wins[two].title, h.place()), (0, True, (0, 400, 1)), "from the first into the second")
    same((h.guest, h.press()), (L, number), "the button")
    h.move(-PUSH, 0)
    same((h.told(), TAKEN in h.wins[one].title, h.place()), (0, True, (1279, 400, 0)), "and back")
    for win, (dx, dy, x, y) in ((0, WAYS["left"]), (0, WAYS["top"]), (0, WAYS["bottom"]), (1, WAYS["right"]), (1, WAYS["top"]), (1, WAYS["bottom"])):
        if win:
            h.to(1270, 400)
            h.move(PUSH, 0)
            need(TAKEN in h.wins[two].title, "not in the second")
        h.to(x - 9 * dx, y - 9 * dy, win)
        h.move(dx * PUSH, dy * PUSH)
        same(h.tells, [(one, two)[win]], "told of the window")
        h.tells = []
        need(h.leaves(), "the cursor isn't let out")
        for back in (1 - win, win):                               # (into either of them)
            h.to(100, 200, back)
            same(h.call("scr_over"), IN, "in the window")
            if back == win or h.rnd.random() < .5:
                break
        need(h.returns(), "not back in a window")
        same((h.guest, h.press(), h.place(), TAKEN in h.wins[(one, two)[back]].title), (L, number, (100, 200, back), True), "back in window %d" % back)
        if back:
            h.to(0, 200, 1)
            h.move(-1, 0)
        need(TAKEN in h.wins[one].title, "not in the first")
    h.m["g_ms_wall"] = 1                                          # (X keeps the pointer to its screen: that edge is one, too)
    h.to(1270, 400)
    h.move(PUSH, 0)
    same((h.told(), TAKEN in h.wins[one].title), (1, True), "at a wall")
    h.up(L)


def t_behind():
    """two windows, one of them over the other: the one that the mouse goes to comes to the top"""
    for how in ("crossing", "back from outside"):
        h = Host(displays=((1280, 1024), (1280, 1024)), layout=b"side,apart", at=((100, 100), (2000, 900)), monitor=True)
        one, two = h.wins
        if how == "crossing":                                     # (the first one fills the screen)
            h.item(0, h.m.FULL)
            takes(h, 1920, 1000)
            x, y, w, *_ = h.picture(0)
            h.down(L)
            h.move(x + w - 1 - h.x, 0)
            h.move(PUSH, 0)
            h.tick()
        else:
            h.grows(0, 2200, 1200)                                # (it is over the second one's corner)
            h.activate(two)
            takes(h, 1000, 900, 1)
            h.down(L)
            h.to(1279, 900, 1)
            h.move(PUSH, 0)
            need(h.leaves(), "the cursor isn't let out")
            h.activate(one)
            h.to(1100, 900, 1)
            need(h.returns(), "not back in the window")
        same((h.order[0], TAKEN in h.wins[two].title), (two, True), "%s: the second one is on top, and has the mouse", how)
        h.move(-300, -50)
        h.up(L)
        works(h)
        h.m.close()


def t_three():
    """three displays (the Onyx's three pipes): the layouts, the mouse across them all, docked windows"""
    three, mixed = ((1280, 1024),) * 3, ((1280, 1024), (800, 600), (1024, 768))
    for displays, layout, places, size in (
            (three, b"side", ((0, 0), (1280, 0), (2560, 0)), (3840, 1024)),
            (three, b"stack", ((0, 0), (0, 1024), (0, 2048)), (1280, 3072)),
            (three, b"side,swap", ((2560, 0), (1280, 0), (0, 0)), (3840, 1024)),
            (three, b"+1300+20", ((0, 0), (1300, 20), (2600, 40)), (3880, 1064)),
            (three, b"-1280-1024", ((2560, 2048), (1280, 1024), (0, 0)), (3840, 3072)),
            (three, b"+10+10", ((0, 0), (1280, 0), (2560, 0)), (3840, 1024)),          # (one over another: side by side)
            (mixed, b"side", ((0, 0), (1280, 0), (2080, 0)), (3104, 1024)),
            (mixed, b"stack,swap", ((0, 1368), (0, 768), (0, 0)), (1280, 2392))):
        h = Host(displays=displays, layout=layout)
        same([h.spot(n) for n in range(3)], [(0, x, y) for x, y in places], "%s: the displays' places", layout)
        same((len(h.wins), h.size(0)), (1, size), "%s: the window", layout)
        h.m.close()
    # a window each: the cursor from the first into the second, on into the third, and back
    h = Host(displays=three, layout=b"side,apart", at=((10, 40), (1320, 1110), (2540, 40)))
    same([h.spot(n) for n in range(3)], [(n, 0, 0) for n in range(3)], "a window each")
    one, two, last = h.wins
    same([b"pipe %d (" % n in h.wins[w].title for n, w in enumerate(h.wins)], [True] * 3, "each window's title: its pipe's")
    takes(h)
    h.down(L)
    for k, w in ((0, two), (1, last)):
        h.to(1270, 400, k)
        h.move(PUSH, 0)
        h.tick()
        same((h.told(), TAKEN in h.wins[w].title, h.place()), (0, True, (0, 400, k + 1)), "from window %d into the next", k)
    for k, w in ((2, two), (1, one)):
        h.to(5, 300, k)
        h.move(-PUSH, 0)
        same((h.told(), TAKEN in h.wins[w].title, h.place()), (0, True, (1279, 300, k - 1)), "from window %d back into the one before", k)
    h.up(L)
    h.m.close()
    # docked: edge to edge, moving as one; Shift takes one away, and an edge on another's docks it again
    h = Host(displays=three, layout=b"side,docked", at=())
    c = [h.corner(k) for k in range(3)]
    fw = 1280 + BORDER[0] + BORDER[2]
    same(c[1:], [(c[0][0] + fw, c[0][1]), (c[0][0] + 2 * fw, c[0][1])], "docked: side by side")
    h.drag(1, 30, 20)
    same([h.corner(k) for k in range(3)], [(x + 30, y + 20) for x, y in c], "one moved: all of them")
    c = [h.corner(k) for k in range(3)]
    rect = (I * 4)(*h.frame(list(h.wins)[2]))
    h.shift = True
    h.send(list(h.wins)[2], WM_MOVING, 0, ctypes.addressof(rect))
    h.shift = False
    h.drag(0, -10, 5)
    same([h.corner(k) for k in range(3)], [(c[0][0] - 10, c[0][1] + 5), (c[1][0] - 10, c[1][1] + 5), c[2]], "Shift: the third one apart")
    c = [h.corner(k) for k in range(3)]
    h.wins[list(h.wins)[2]].x += c[1][0] + fw - c[2][0]          # (its left edge on the second's right one)
    h.wins[list(h.wins)[2]].y += c[1][1] + 7 - c[2][1]
    h.send(list(h.wins)[2], WM_EXITSIZEMOVE)
    c = [h.corner(k) for k in range(3)]
    h.drag(2, 3, 4)
    same([h.corner(k) for k in range(3)], [(x + 3, y + 4) for x, y in c], "docked again: all of them")
    h.m.close()
    # apart: a window dragged near another's edge goes to it
    h = Host(displays=three, layout=b"side,apart", at=((10, 40), (1320, 1110), (2540, 40)))
    w = list(h.wins)
    c = [h.corner(k) for k in range(3)]
    h.x, h.y = c[2][0] + 100, c[2][1] + 10                         # (the cursor on its title bar)
    h.send(w[2], WM_ENTERSIZEMOVE)
    h.x, h.y = c[1][0] + fw + 5 + 100, c[1][1] + 12 + 10           # 5 right of the second's edge, 12 below its top
    rect = (I * 4)(*h.frame(w[2]))
    h.send(w[2], WM_MOVING, 0, ctypes.addressof(rect))
    same(tuple(rect)[:2], (c[1][0] + fw, c[1][1]), "snapped to the second's edge, the tops level")
    h.m.close()


def sizes(r):
    """a display's size, and a client area's: any"""
    return r.choice(((1280, 1024), (1280, 1024), (1024, 768), (640, 480), (1600, 1200), (1920, 1080), (r.randrange(640, 2561), r.randrange(480, 2049))))


def t_picture():
    """a window of any size: where its picture is, and which of the guest's pixels is where"""
    for (cw, ch), (w, h), big, want in (
            ((1280, 1024), (1280, 1024), 0, (0, 0, 1280, 1024)),
            ((1300, 1040), (1280, 1024), 0, (10, 8, 1280, 1024)),      # (a little more room than 1:1 takes: 1:1)
            ((1306, 1045), (1280, 1024), 0, (0, 0, 1306, 1045)),
            ((1920, 1080), (1280, 1024), 0, (285, 0, 1350, 1080)),
            ((1920, 1080), (1280, 1024), 1, (320, 28, 1280, 1024)),    # (maximised: 1:1 up to a fifth more)
            ((3840, 2160), (1280, 1024), 0, (570, 0, 2700, 2160)),
            ((3840, 2160), (1280, 1024), 1, (640, 56, 2560, 2048)),
            ((3840, 2160), (1024, 768), 1, (480, 0, 2880, 2160)),
            ((2560, 1440), (1280, 1024), 1, (380, 0, 1800, 1440)),
            ((640, 512), (1280, 1024), 0, (0, 0, 640, 512)),
            ((640, 900), (1280, 1024), 0, (0, 194, 640, 512))):
        same(fit(cw, ch, w, h, big), want, "%d x %d in %d x %d" % (w, h, cw, ch))
    n = 0
    for k in range(40):
        h = Host(displays=(sizes(random.Random(k)),), seed=k, monitor=k % 2 and (7680, 4320), dwm=k % 3 == 0, at=((100, 100),))
        r = h.rnd
        for _ in range(6):
            if r.random() < .3:
                h.maximised(0, not h.wins[next(iter(h.wins))].zoomed)
            elif r.random() < .3:
                h.loads(sizes(r))
            else:
                h.grows(0, r.randrange(300, 5000), r.randrange(200, 4000))
            x, y, pw, ph, gw, gh = h.picture(0)
            w = h.wins[next(iter(h.wins))]
            need(w.x <= x and w.y <= y and x + pw <= w.x + w.w and y + ph <= w.y + w.h, "the picture isn't in the window")
            need(abs(2 * (x - w.x) + pw - w.w) < 2 and abs(2 * (y - w.y) + ph - w.h) < 2, "nor in its middle")
            need(abs(Fraction(pw, gw) - Fraction(ph, gh)) <= Fraction(1, gw) + Fraction(1, gh), "its shape: %d x %d of %d x %d", pw, ph, gw, gh)
            need(pw == w.w or ph == w.h or pw % gw == ph % gh == 0, "it could be larger")
            spots = [(x + a, y + b) for a in (0, 1, pw // 3, pw - 2, pw - 1) for b in (0, 1, ph // 2, ph - 1)] + [(w.x, w.y), (w.x + w.w - 1, w.y + w.h - 1)]
            for sx, sy in spots:                                  # (host/media.asm's question: files dropped there)
                px, py = h.pixel(0, sx, sy)
                got = h.call("spot", next(iter(h.wins)), sx - w.x, sy - w.y)
                same((got & 0xfff, got >> 12 & 0xfff), (min(max(px, 0), gw - 1), min(max(py, 0), gh - 1)), "the guest's pixel at %d, %d", sx - w.x, sy - w.y)
                n += 1
            takes(h, *(v - o for v, o in zip((x + pw // 2, y + ph // 2), (w.x, w.y))))
            for sx, sy in r.sample(spots, 6):
                h.move(sx - h.x, sy - h.y)
                h.down(L)
                h.up(L)
            h.move(-9999, -9999)
            same(h.place()[:2], (0, 0), "the first of the guest's pixels")
            h.move(9999, 9999)
            same(h.place()[:2], (gw - 1, gh - 1), "the last of the guest's pixels")
            h.frees()
            h.move(-99, -99)
        h.m.close()
    return "%d pixels looked up" % n


def t_scaled():
    """a window with another size than its picture: pushing past the picture's edges, out and in again, the black beside it"""
    for cw, ch in ((1280, 1300), (1700, 1024), (2000, 1700), (900, 500), (2560, 2048)):
        h = Host(at=((100, 100),))
        h.grows(0, cw, ch)
        x, y, pw, ph, _, _ = h.picture(0)
        x, y = x - 100, y - 100
        for way, (dx, dy) in dict(left=(-1, 0), right=(1, 0), top=(0, -1), bottom=(0, 1)).items():
            takes(h, cw // 2, ch // 2)
            h.to(*{"left": (x, ch // 2), "right": (x + pw - 1, ch // 2), "top": (cw // 2, y), "bottom": (cw // 2, y + ph - 1)}[way])
            h.move(PUSH * dx, PUSH * dy)
            same(h.told(), 0, "%s: without a button", way)
            h.down(L)
            h.move((PUSH - 1) * dx, (PUSH - 1) * dy)
            same(h.told(), 0, "%s: not far enough", way)
            h.move(dx, dy)
            same(h.told(), 1, "%s: far enough", way)
            need(h.leaves(), "%s: the cursor isn't let out" % way)
            for p in ((cw // 2, ch // 2), (x + EDGE, y + EDGE), (x + pw - 1 - EDGE, y + ph - 1 - EDGE)):
                h.to(*p)
                same(h.call("scr_over"), IN, "inside")
            for p in ((x, ch // 2), (x + EDGE - 1, y + 50), (x + pw - 1, ch // 2), (cw // 2, y + ph - EDGE)):
                h.to(*p)
                same(h.call("scr_over"), RIM, "near the picture's edge")
            for p in ((x - 1, ch // 2), (cw // 2, y + ph), (x + pw, 3), (cw // 2, y - 1)):
                h.to(*p)
                same(h.call("scr_over"), FRAME, "beside the picture")
            h.to(cw // 3, ch // 2)
            need(h.returns(), "not back in the window")
            h.up(L)
            h.frees()
            h.activate(OTHER)
        h.m.close()


def t_moved():
    """the guest moves its pointer itself, or keeps it to a part of its display"""
    for k in range(40):
        gw, gh = sizes(random.Random(k * 7))
        h = Host(displays=((gw, gh),), seed=k, at=((100, 100),))
        r = h.rnd
        h.grows(0, r.randrange(320, 4000), r.randrange(240, 3000))
        w = h.wins[next(iter(h.wins))]
        takes(h, w.w // 2, w.h // 2)
        for _ in range(20):
            x, y = r.choice((0, gw - 1, r.randrange(gw))), r.choice((0, gh - 1, r.randrange(gh)))
            h.m["g_ms_warp"] = 1 << 31 | x | y << 12
            seq = h.m["g_ms_wseq"]
            h.tick()
            same((h.place(), h.m["g_ms_wseq"] - seq, (h.x, h.y)), ((x, y, 0), 1, h.shows(0, x, y)), "the guest has moved its pointer")
            h.message(WM_MOUSEMOVE)                               # (Windows' message about it: the same place)
            same(h.place(), (x, y, 0), "and it stays there")
            h.down(L)
            same(h.place(), (x, y, 0), "a button there")
            h.up(L)
            x0, y0 = r.randrange(gw), r.randrange(gh)
            b = x0, y0, r.randrange(x0, gw), r.randrange(y0, gh)
            h.m["g_ms_bx"], h.m["g_ms_by"], h.m["g_ms_pipe"] = b[0] | b[2] << 16, b[1] | b[3] << 16, 0
            h.bounds = b if (b[0] | b[2] << 16) else None         # (no bounds at all: 0)
            h.tick()
            for _ in range(5):
                h.move(r.randrange(-900, 901), r.randrange(-900, 901))
                x, y, _ = h.place()
                need(not h.bounds or b[0] <= x <= b[2] and b[1] <= y <= b[3], "outside its bounds")
            h.m["g_ms_bx"], h.m["g_ms_by"], h.bounds = (gw - 1) << 16, (gh - 1) << 16, None
            h.tick(True)
        h.frees()
        h.m.close()


def t_cursor():
    """the cursor's own pixels: the guest's glyph, as large as the picture's scale has it, and nothing of it past the picture's edges"""
    zooms = set()
    for k in range(30):
        gw, gh = sizes(random.Random(k * 3))
        h = Host(displays=((gw, gh),), seed=k, at=((100, 100),))
        r, m = h.rnd, h.m
        at = (P * m.PIPES).in_dll(m.lib, "g_pipes")[0]
        tables = (U * m.TABLES).from_address(ctypes.c_uint64.from_address(at + m.LUT).value)
        planes = [[r.getrandbits(64) for _ in range(64)] for _ in range(2)]                    # (the chip with bit 1, and that with bit 0)
        for p, rows in enumerate(planes):
            for y, row in enumerate(rows):
                tables[m.CUR_RAM + p * 128 + y * 2:m.CUR_RAM + p * 128 + y * 2 + 2] = struct.unpack("<II", row.to_bytes(8, "big"))
        colours = [None] + [r.getrandbits(24) for _ in range(3)]
        tables[m.CUR_COL + 1:m.CUR_COL + 4] = colours[1:]
        hot = r.randrange(64), r.randrange(64)
        m["g_ms_hot"], m["g_ms_hot_ok"] = hot[0] | hot[1] << 16, 1
        U.from_address(at + m.SEQ).value += 1
        h.look = True
        h.grows(0, r.randrange(320, 6000), r.randrange(240, 5000))
        w = h.wins[next(iter(h.wins))]
        x, y, pw, ph, _, _ = h.picture(0)
        z = min(max(nearest(Fraction(pw, gw)), 1), ZOOM)
        zooms.add(z)
        takes(h, w.w // 2, w.h // 2)
        for _ in range(8):
            h.move(r.choice((-9999, 9999, r.randrange(-400, 401))), r.choice((-9999, 9999, r.randrange(-400, 401))))
            g = h.glyph
            n = 64 * z
            same(len(g), 44 + n * n * 4 + n * n // 8, "the cursor's size, for a scale of %.2f", pw / gw)
            same(struct.unpack_from("<HHIiiHHIIiiII", g), (hot[0] * z + z // 2, hot[1] * z + z // 2, 40, n, 2 * n, 1, 32, 0, 0, 0, 0, 0, 0), "its hot spot and header")
            hx, hy = hot[0] * z + z // 2, hot[1] * z + z // 2
            for row in r.sample(range(n), 24):
                up = n - 1 - row
                pixels = struct.unpack_from("<%dI" % n, g, 44 + up * n * 4)
                mask = int.from_bytes(g[44 + n * n * 4 + up * n // 8:][:n // 8], "big")
                want, clear = [], 0
                for c in range(n):
                    v = (planes[0][row // z] >> 63 - c // z & 1) * 2 + (planes[1][row // z] >> 63 - c // z & 1)
                    if not (x <= h.x - hx + c < x + pw and y <= h.y - hy + row < y + ph):
                        v = 0
                    rgb = colours[v]
                    want.append((rgb & 0xff) << 16 | rgb & 0xff00 | rgb >> 16 | 0xff000000 if v else 0)
                    clear = clear << 1 | (v == 0)
                same((list(pixels), mask), (want, clear), "the cursor's row %d", row)
        h.frees()
        h.m.close()
    same(zooms, set(range(1, ZOOM + 1)), "the sizes seen")


def t_sizing():
    """a person drags a side or a corner of the window: near a whole multiple of the picture, or near its shape, it goes there"""
    n = 0
    for k in range(60):
        gw, gh = sizes(random.Random(k * 5))
        h = Host(displays=((gw, gh),), seed=k, at=((100, 100),))
        r, hwnd = h.rnd, next(iter(h.wins))
        w = h.wins[hwnd]
        h.grows(0, r.randrange(400, 3000), r.randrange(300, 2500))
        for _ in range(40):
            side = r.choice(list(SIDES))
            l, t, right, b = w.frame
            aim = r.random()                                      # near a multiple of the picture's width or height, near its shape, or anywhere
            cw = r.randrange(1, 4) * gw + r.randrange(-12, 13) if aim < .4 else r.randrange(400, 3000)
            ch = r.randrange(1, 4) * gh + r.randrange(-12, 13) if .2 < aim < .6 else nearest(Fraction(cw * gh, gw)) + r.randrange(-12, 13) if aim < .8 else r.randrange(300, 2500)
            cw, ch = cw if "left" in side or "right" in side else w.w, ch if "top" in side or "bottom" in side else w.h
            bw, bh = w.fw - w.w, w.fh - w.h
            rect = (I * 4)(right - cw - bw if "left" in side else l, b - ch - bh if "top" in side else t,
                           right if "left" in side else l + cw + bw, b if "top" in side else t + ch + bh)
            free, want = ["left" in side or "right" in side, "top" in side or "bottom" in side], [cw, ch]
            for d, g in enumerate((gw, gh)):
                near = nearest(Fraction(want[d], g)) * g
                if free[d] and near and abs(near - want[d]) <= SNAP:
                    free[d], want[d] = False, near
            for d in (0, 1):
                shape = nearest(Fraction(want[1 - d] * (gw, gh)[d], (gw, gh)[1 - d]))
                if free[d] and abs(shape - want[d]) <= SNAP:
                    want[d] = shape
                    break
            h.send(hwnd, WM_ENTERSIZEMOVE)
            h.send(hwnd, WM_SIZING, SIDES[side], ctypes.addressof(rect))
            same((rect[2] - rect[0] - bw, rect[3] - rect[1] - bh), tuple(want), "%s: a client area of %d x %d, the picture's %d x %d", side, cw, ch, gw, gh)
            same((rect[0] if "left" not in side else rect[2], rect[1] if "top" not in side else rect[3]),
                 (l if "left" not in side else right, t if "top" not in side else b), "%s: the sides that stay", side)
            h.placed(hwnd, rect[0], rect[1], rect[2] - rect[0], rect[3] - rect[1])
            h.send(hwnd, WM_EXITSIZEMOVE)
            h.settles()
            n += want != [cw, ch]
        h.m.close()
    return "%d times to another size than the hand's" % n


def t_start():
    """a new window: as large as its picture, or as its monitor has room for; and when IRIX loads another size"""
    for screen, dwm in ((None, False), ((3840, 2160), False), ((3840, 2160), True), ((1920, 1080), True), ((1366, 768), False), ((1280, 1024), True)):
        for gw, gh in ((1280, 1024), (1920, 1200), (2560, 1440), (1024, 768), (640, 480)):
            h = Host(displays=((gw, gh),), at=(), monitor=screen, dwm=dwm)
            hwnd = next(iter(h.wins))
            w = h.wins[hwnd]

            def made_for(gw, gh, when):
                """it has the size that B2R gives a window with that picture"""
                same(h.size(0), (gw, gh), "the picture's size")
                l, t, r, b = h.seen(hwnd)
                bw, bh = r - l - w.w, b - t - w.h
                if not screen or gw + (gw != screen[0]) * bw <= screen[0] and gh + bh <= screen[1] - BAR:
                    same((w.w, w.h), (gw, gh), "%s: the window's size: its picture's, on %r", when, screen)
                else:
                    room, say = (screen[0] - bw, screen[1] - BAR - bh), "%s: %d x %d on %r: " % (when, gw, gh, screen)
                    need(w.w <= room[0] and w.h <= room[1], "%sthe window is too large: %d x %d", say, w.w, w.h)
                    need(room[0] - w.w < 1 + gw / gh or room[1] - w.h < 1 + gh / gw, "%sit could be larger: %d x %d", say, w.w, w.h)
                    same(fit(w.w, w.h, gw, gh, False), (0, 0, w.w, w.h), "%sa picture without black at a side", say)
                if screen and gw < screen[0]:
                    need(l >= 0 and t >= 0 and r <= screen[0] and b <= screen[1] - BAR, "%s: %d x %d on %r: past the screen's edge: %r", when, gw, gh, screen, (l, t, r, b))

            for gw, gh in ((gw, gh), (1600, 1200), (1025, 768), (1733, 977)):
                if (gw, gh) != h.size(0):
                    h.loads((gw, gh))
                made_for(gw, gh, "a window of B2R's size")
                works(h)
                h.activate(OTHER)
            h.grows(0, 777, 600)                                  # one that a person has sized: it stays so
            h.loads((1280, 1024))
            same((w.w, w.h), (777, 600), "a window of a person's size")
            h.item(0, h.m.ACTUAL)
            same((w.w, w.h), (1280, 1024), "Actual size")
            h.loads((800, 600))                                   # (and one at 1:1 follows, whoever made it so)
            same((w.w, w.h), (800, 600), "a window at 1:1")
            h.maximised(0)
            was = w.frame
            h.loads((1280, 1024))
            same(w.frame, was, "a maximised window")
            h.item(0, h.m.ACTUAL)
            same((w.zoomed, w.w, w.h), (False, 1280, 1024), "Actual size, from a maximised one")
            h.state(hwnd, iconic=True)                            # one that was none to go with it at that moment: it does once it is again
            h.loads((1024, 768))
            need(w.iconic, "a minimised window is shown")
            h.state(hwnd, iconic=False)
            h.settles()
            made_for(1024, 768, "minimised meanwhile")
            h.maximised(0)
            was = w.frame
            h.loads((1440, 900))
            h.loads((1733, 977))
            same(w.frame, was, "a maximised window")
            h.maximised(0, False)
            made_for(1733, 977, "maximised meanwhile")
            for size in ((777, w.h), (w.w, 555)):                 # ... but not if a person has sized it, and be it one side
                h.grows(0, *size)
                for how in ("iconic", "zoomed"):
                    h.state(hwnd, **{how: True})
                    h.loads((1280, 1024) if how == "iconic" else (800, 600))
                    h.state(hwnd, **{how: False})
                    h.settles()
                    same((w.w, w.h), size, "a window of a person's size, %s meanwhile", how)
            h.item(0, h.m.ACTUAL)
            works(h)
            h.m.close()


def t_full():
    """the window fills the screen, by its menu and by Ctrl+Alt+Enter, and is as before after that"""
    for k, (screen, dwm) in enumerate((((3840, 2160), False), ((1920, 1080), True))):
        h = Host(monitor=screen, dwm=dwm, at=((100, 40),), seed=k)
        hwnd = next(iter(h.wins))
        w = h.wins[hwnd]
        same(w.menu, [(0x800, None, None), (0, h.m.FULL, b"&Full screen\tCtrl+Alt+Enter"), (0, h.m.ACTUAL, b"&Actual size (1:1)")], "the menu's items")

        def fills(on, was):
            same((w.full, w.frame == (0, 0, *screen), w.w, w.h), (True, True, *screen) if on else (False, False, *was[2:]), "%s the screen", "filling" if on else "not filling")
            if not on:
                same((w.x, w.y, w.w, w.h, w.style), (*was, FRAMED | SHOWN), "the window, as it was")

        def combo(captured):
            """Ctrl+Alt+Enter"""
            for key in (CTRL, ALT) if h.rnd.random() < .5 else (ALT, CTRL):
                h.types(key, 1)
            need(not h.hook, "Ctrl and Alt haven't freed the mouse")
            h.settles()
            h.types(ENTER, 1)
            for _ in range(3):                                    # (held)
                h.types(ENTER, 1, True)
            need(not h.hook, "it has the mouse while the keys are held")
            for key in h.rnd.sample((CTRL, ALT, ENTER), 3):
                need(not h.hook, "it has the mouse while the keys are held")
                h.types(key, 0)
            same(bool(h.hook), captured, "the mouse afterwards")
            h.settles()

        for size in ((1280, 1024), (900, 700)):
            h.grows(0, *size)
            was = w.x, w.y, w.w, w.h
            for how in ("menu", "keys", "captured"):
                if how == "captured":
                    takes(h, size[0] // 2, size[1] // 2)
                h.typed()
                for on in (True, False, True, False):
                    if how == "menu":
                        h.item(0, h.m.FULL)
                    else:
                        h.activate(hwnd)
                        combo(how == "captured")
                    fills(on, was)
                    if how == "captured":                         # the guest: Ctrl and Alt, down and up, and no more
                        a = h.typed()
                        same((len(a), {c | 0x80 for c in a[:2]}), (4, set(a[2:])), "the guest's keys")
                    else:
                        same(h.typed(), [], "the guest's keys")
                if how == "captured":
                    h.frees()
                h.activate(OTHER)
            h.item(0, h.m.FULL)                                   # another size meanwhile: it is the window's afterwards only if it had the old one's
            h.loads((1024, 768))
            fills(True, was)
            h.item(0, h.m.FULL)
            if size == (1280, 1024):
                same((w.full, w.zoomed, w.w, w.h), (False, False, 1024, 768), "a window at 1:1, that filled the screen meanwhile")
            else:
                fills(False, was)
            h.item(0, h.m.FULL)
            h.item(0, h.m.ACTUAL)
            same((w.full, w.w, w.h), (False, 1024, 768), "Actual size, from the full screen")
            h.loads((1280, 1024))
        h.item(0, h.m.ACTUAL)
        h.maximised(0)                                            # from a maximised window, and back to that
        was = w.frame
        h.item(0, h.m.FULL)
        same((w.full, w.w, w.h), (True, *screen), "from a maximised one")
        h.item(0, h.m.FULL)
        same((w.full, w.zoomed, w.frame), (False, True, was), "maximised again")
        h.maximised(0, False)
        same((w.w, w.h), h.size(0), "and restored")
        for what in ("later", "another", "alone", "up"):          # these keys are something else
            takes(h, 300, 300)
            for key in (CTRL, ALT):
                h.types(key, 1)
            if what == "later":
                h.ticks += 4001
            elif what == "another":
                h.types((0x41, 0x1e), 1)
                h.types((0x41, 0x1e), 0)
            elif what == "alone":
                h.activate(OTHER)
                h.activate(hwnd)
            else:
                h.types(CTRL, 0)
                h.types(ALT, 0)
            h.types(ENTER, 1)
            h.types(ENTER, 0)
            h.types(CTRL, 0)
            h.types(ALT, 0)
            same((w.full, bool(h.hook)), (False, False), "Ctrl, Alt, then %s, then Enter", what)
            h.activate(OTHER)
        works(h)
        h.m.close()


def t_home():
    """the window in B2R's interface: a part of one of that's, out of sight, over the whole screen, a window of its own again, also when the interface has gone"""
    PART, WHOLE = 0x40000000, 0x80000000                         # WS_CHILD, WS_POPUP
    for seed in range(8):
        h = Home(seed=seed)
        hwnd, w = h.it, h.wins[h.it]
        kind = lambda: w.style & 0xc0cf0000
        same((h.shown, h.out_of_sight), ([], (True, 1)), "at the start: what was shown, and that it is out of sight")

        def at(frame, x, y, wide, high):
            fx, fy = h.frames[frame][:2]
            same((h.parent.get(hwnd), kind(), h.out_of_sight, w.frame), (frame, PART, (False, 0), (fx + x, fy + y, fx + x + wide, fy + y + high)), "as a part of the interface's window")

        def used(times=1):
            """the mouse and the keyboard work, and the interface hears when they are free"""
            was = h.freed
            works(h)
            same(h.freed - was, times, "how often the interface was told that the mouse is free")

        for place in ((272, 92, 1200, 800), (0, 0, 1500, 1100), (272, 92, 300, 200)):
            h.lies(h.TAB, *place)
            at(h.TAB, *place)
            used()
        same(h.shown, [], "windows shown by ShowWindow: it would activate them")
        h.lies(h.TAB, 272, 92, 1200, 800)
        takes(h)                                                  # another tab comes to the front while the machine has the mouse
        h.lies(h.TAB, 0, 0, 0, 0)
        need(not h.hook and h.out_of_sight == (True, 1), "out of sight: the mouse %r, %r", h.hook, h.out_of_sight)
        h.typed()
        h.lies(h.TAB, 272, 92, 1200, 800)
        at(h.TAB, 272, 92, 1200, 800)
        takes(h)                                                  # another program's window comes to the front
        h.activate(OTHER)
        h.check()
        need(not h.hook, "it keeps the mouse behind another window")
        h.typed()
        h.lies(h.OWN, 0, 92, 1200, 760)                           # the tab is pulled off
        at(h.OWN, 0, 92, 1200, 760)
        used()
        same((h.send(hwnd, WM_CLOSE), h.m["g_vk_closed"]), (0, 0), "a window in the interface doesn't close")

        # over the whole screen, and back
        def full(on, how):
            if how == "asked":
                h.send(hwnd, h.m.WHOLE, on)
            else:
                if how == "taken":
                    takes(h, 200, 200)
                else:
                    h.activate(hwnd)
                    h.SetFocus(hwnd)
                for key in (CTRL, ALT):
                    h.types(key, 1)
                h.types(ENTER, 1)
                for key in (ENTER, ALT, CTRL):
                    h.types(key, 0)
                need(bool(h.hook) == (how == "taken"), "the mouse after Ctrl+Alt+Enter: %s, on %d, front %x, focus %x, owner %r", how, on, h.front, h.focus or 0, h.owner)
            h.settles()
            if on:
                same((w.frame, kind(), h.owner[hwnd], h.parent[hwnd], h.front, h.out_of_sight), ((0, 0, WIDE, HIGH), WHOLE, h.OWN, None, hwnd, (False, 0)), "over the whole screen")
        for how in ("asked", "keys", "taken"):
            full(1, how)
            if how == "asked":
                h.send(hwnd, h.m.UNDER, 0x7777)
                same((h.under, h.front), (0x7777, hwnd), "right behind a question of the interface's")
            h.lies(h.OWN, 0, 92, 1100, 700)                       # (its place there changes meanwhile)
            if how == "taken":
                need(h.hook, "the mouse is given back")
                h.frees()
            used()
            full(0, how)
            at(h.OWN, 0, 92, 1100, 700)
            same(h.front, h.OWN, "the window in front afterwards")
            if how == "taken": h.frees()
            used()
            h.lies(h.OWN, 0, 92, 1200, 760)
            h.activate(OTHER)
        h.typed()

        # a window of its own, in none, and in one again
        h.send(hwnd, h.m.HOST, 0, 0)
        same((h.parent[hwnd], h.out_of_sight, kind()), (None, (True, 1), FRAMED), "in none")
        h.send(hwnd, h.m.HOST, 0, 1)
        h.settles()
        same((h.parent[hwnd], h.out_of_sight, kind(), (w.w, w.h)), (None, (False, 0), FRAMED, (1280, 1024)), "a window of its own")
        used(0)
        h.lies(h.TAB, 10, 20, 1000, 900)
        at(h.TAB, 10, 20, 1000, 900)
        used()

        # the interface has gone, and its windows with it: another window
        if seed & 1:
            takes(h)
        if seed & 2:
            h.send(hwnd, h.m.WHOLE, 1)
        h.threads.clear()
        h.send(hwnd, 0x82)                                        # (WM_NCDESTROY)
        same(h.threads, [(0x1234, h.m.HOST, 0, 0)], "what the windows' thread is told")
        h.order.remove(hwnd)
        del h.wins[hwnd]
        h.front = OTHER
        h.typed()
        h.ui = h.want = h.focus = 0
        h.call("owned", (P * 1).in_dll(h.m.lib, "g_pipes")[0])
        hwnd, w = h.it, h.wins[h.it]
        h.settles()
        same((h.parent.get(hwnd), h.out_of_sight, kind(), (w.w, w.h)), (None, (False, 0), FRAMED, (1280, 1024)), "the new window")
        need(h.field(0, h.m.STALE).value & h.m.LOST, "its surface is the old one's")
        used(0)
        h.lies(h.OWN, 0, 92, 1100, 700)                           # another interface has it
        at(h.OWN, 0, 92, 1100, 700)
        used()
        h.call("scr_own")                                         # ... and ends without taking it along
        same(h.threads.pop(), (0x1234, h.m.HOST, 0, 0), "what the windows' thread is told")
        h.call("owned", (P * 1).in_dll(h.m.lib, "g_pipes")[0])
        h.settles()
        same((h.parent[hwnd], h.out_of_sight, kind()), (None, (False, 0), FRAMED), "by itself")
        used(0)
        h.m.close()


def t_quiet():
    """a test's window (-N) is under all others, and is never the active one, whatever is asked of it (what is checked: Host's ShowWindow, SetWindowPos, SetWindowPlacement)"""
    h = Host(monitor=(1920, 1080), at=((100, 40),), quiet=True)
    hwnd = next(iter(h.wins))
    w = h.wins[hwnd]
    for size in ((1280, 1024), (900, 700)):
        h.grows(0, *size)
        was = w.x, w.y, w.w, w.h
        for how in ("full", "full, another size", "full, actual", "maximised, full", "maximised, actual"):
            if "maximised" in how:
                h.maximised(0)
            if "full" in how:
                h.item(0, h.m.FULL)
                same((w.full, w.w, w.h), (True, 1920, 1080), how)
            if "another" in how:
                h.loads((1024, 768))
                h.loads((1280, 1024))
            h.item(0, h.m.ACTUAL if "actual" in how else h.m.FULL)
            if how == "maximised, full":
                same((w.full, w.zoomed), (False, True), how)
                h.maximised(0, False)
            same((w.full, w.zoomed, w.w, w.h), (False, False, *(h.size(0) if "actual" in how else was[2:])), how)
            h.grows(0, *size)
            w.x, w.y = was[:2]
        same((h.front, h.order[-1]), (OTHER, hwnd), "the window that is in front, and the last one")
    h.m.close()
    Host(displays=((1280, 1024), (1280, 1024)), layout=b"apart", at=((0, 0), (1300, 0)), quiet=True).m.close()


def t_closing():
    """a window that somebody closes: the run ends, unless there is a host to ask, which is told which window it is, and says no"""
    for asked, stays in ((False, 0), (True, 0), (True, 1)):
        h = Host(displays=((1280, 1024), (1280, 1024)), layout=b"apart", at=((0, 0), (1300, 0)))
        h.closes, h.stays = [], stays
        if asked:
            ctypes.c_uint64.in_dll(h.m.lib, "g_scr_close").value = h.m.at("close_asked")
        for hwnd in list(h.wins)[::-1]:
            h.m["g_vk_closed"] = 0
            h.closes.clear()
            same(h.send(hwnd, WM_CLOSE), 0, "WM_CLOSE's answer")
            same((h.closes, h.call("scr_pump")), ([hwnd] * asked, 1 - stays), "who was asked, and whether the run ends")
        h.check()
        h.m.close()


def t_docked():
    """docked windows of other sizes: they stay edge to edge"""
    for way, displays in ((b"side,docked", ((1280, 1024),) * 3), (b"stack,docked", ((1024, 768),) * 3), (b"side,docked,swap", ((1280, 1024), (800, 600), (1024, 768)))):
        for dwm in (False, True):
            h = Host(displays=displays, layout=way, at=(), dwm=dwm)
            r, order = h.rnd, [2, 1, 0] if b"swap" in way else [0, 1, 2]
            seen = lambda: [h.seen(list(h.wins)[k]) for k in order]

            def joined(what):
                a = seen()
                for one, two in zip(a, a[1:]):
                    same((one[2], one[1]) if b"side" in way else (one[3], one[0]), (two[0], two[1]) if b"side" in way else (two[1], two[0]), "%s: edge to edge", what)
                same([(h.wins[x].w, h.wins[x].h) == h.size(k) for k, x in enumerate(h.wins)].count(False), len(sized), "%s: those of another size", what)

            sized = set()
            joined("at the start")
            for _ in range(30):
                k = r.randrange(3)
                hwnd = list(h.wins)[k]
                w = h.wins[hwnd]
                do = r.random()
                if do < .5:                                       # a side or a corner of one is dragged
                    side = r.choice(list(SIDES))
                    l, t, right, b = w.frame
                    cw = r.randrange(500, 2000) if "left" in side or "right" in side else w.w
                    ch = r.randrange(400, 1600) if "top" in side or "bottom" in side else w.h
                    fw, fh = cw + w.fw - w.w, ch + w.fh - w.h
                    h.placed(hwnd, right - fw if "left" in side else l, b - fh if "top" in side else t, fw, fh)
                    sized = sized - {k} if (w.w, w.h) == h.size(k) else sized | {k}
                    joined("%s of window %d" % (side, k))
                elif do < .65:
                    h.drag(k, r.randrange(-50, 51), r.randrange(-50, 51))
                    joined("moved")
                elif do < .8:                                     # one maximised, or filling the screen: the others stay, and it comes back to its place
                    was = seen()
                    h.screen = WIDE, HIGH
                    if r.random() < .5:
                        h.maximised(k)
                        now = seen()
                        h.maximised(k, False)
                    else:
                        h.item(k, h.m.FULL)
                        now = seen()
                        h.item(k, h.m.FULL)
                    h.screen = None
                    same([a for a, x in zip(now, order) if x != k], [a for a, x in zip(was, order) if x != k], "the others, while one is large")
                    same(seen(), was, "all of them after that")
                else:                                             # one display gets another size
                    h.loads(*(sizes(r) if n == k else h.size(n) for n in range(3)))
                    joined("another picture")
                h.check()
            h.m.close()


def t_want():
    """the size that IRIX's desktop has to have to fill the window, or the screen, a pixel for each of the
    host's, or as good as its raster managers have room for; and the menu that says so, told as it opens"""
    n = 0

    def want(h, k, full=0):
        """for window k: a size a pipe, None for one that isn't in it; and how good"""
        got = (U * 3)(*[77] * 3)
        good = h.call("scr_want", list(h.wins)[k], ctypes.addressof(got), full) & 0xffffffff
        return [(v & 0xffff, v >> 16) if v else None for v in got], good

    h = Host(monitor=(3840, 2160))
    h.origin = -3840, 300
    for (w, high), rms, want0 in (((1000, 700), 1, ((1000, 700), 1)), ((1280, 1024), 1, ((1280, 1024), 1)), ((1733, 977), 4, ((1733, 977), 1)), ((1733, 977), 1, ((1519, 856), 0)),
                                  ((2560, 1440), 4, ((2560, 1440), 1)), ((2560, 1440), 2, ((1280, 720), 2)), ((3840, 2088), 4, ((1920, 1044), 2)), ((500, 300), 4, ((640, 480), 0))):
        h.rms[0] = rms
        h.grows(0, w, high)
        same(want(h, 0), ([want0[0], None, None], want0[1]), "%d x %d with %d raster managers", w, high, rms)
    for rms, want0 in ((4, ((1920, 1080), 2)), (2, ((1920, 1080), 2)), (1, ((1280, 720), 3))):
        h.rms[0] = rms
        same(want(h, 0, 1), ([want0[0], None, None], want0[1]), "the whole screen with %d raster managers", rms)
    h.screen = None                                               # (Windows doesn't say: as the window is)
    same(want(h, 0, 1), want(h, 0), "no monitor")
    h.state(next(iter(h.wins)), iconic=True)
    same(want(h, 0), ([(640, 480), None, None], 0), "a minimised window")
    got = (U * 3)(*[77] * 3)
    same((h.call("scr_want", 0x4444, ctypes.addressof(got), 0) & 0xffffffff, list(got)), (0, [0] * 3), "another program's window")

    opened = []
    tell = ctypes.WINFUNCTYPE(None, P, P)(lambda hwnd, menu: opened.append((hwnd, menu)))
    hwnd = next(iter(h.wins))
    h.send(hwnd, WM_INITMENUPOPUP, 0x5511)
    P.in_dll(h.m.lib, "g_scr_popup").value = ctypes.cast(tell, P).value
    h.send(hwnd, WM_INITMENUPOPUP, 0x5511)
    same(opened, [(hwnd, 0x5511)], "told of a menu about to open")
    h.m.close()

    for k in range(36):
        r = random.Random("%s want %d" % (SEED, k))
        layout = r.choice((b"side", b"stack", b"side,apart", b"side,docked", b"+300+900"))
        displays = [sizes(r) for _ in range(k % 3 + 1)]
        h = Host(displays=displays, layout=layout if len(displays) > 1 else None, at=(), monitor=r.choice(((3840, 2160), (1920, 1200), (1440, 2560), (5120, 1440))), seed=k)
        h.rms = [r.choice((1, 2, 4)) for _ in range(3)]
        h.origin = r.randrange(-4000, 4000), r.randrange(-2000, 2000)
        for win in range(len(h.wins)):
            h.grows(win, r.choice((r.randrange(300, 5000), 1280, 2560)), r.choice((r.randrange(200, 3000), 1024, 1440)))
            w = list(h.wins.values())[win]
            for full in 0, 1:
                (gw, gh), room = h.size(win), h.screen if full else (w.w, w.h)
                each = [filling(nearest(Fraction(a * room[0], gw)), nearest(Fraction(b * room[1], gh)), h.rms[i]) if h.spot(i)[0] == win else None
                        for i, (a, b) in enumerate(displays)]
                good = {e[1] for e in each if e}
                same(want(h, win, full), ([e and e[0] for e in each] + [None] * (3 - len(each)), good.pop() if len(good) == 1 else 0),
                     "window %d of %s, %r with %r raster managers in %r", win, layout, displays, h.rms, room)
                n += 1
        h.m.close()
    return "%d windows and screens" % n


def t_monitors():
    """a window on a monitor of another scale: its frame is another, its client area keeps its size"""
    h = Host()
    hwnd = next(iter(h.wins))
    w = h.wins[hwnd]
    for size in ((1280, 1024), (1700, 1100)):
        h.grows(0, *size)
        for dpi in (144, 96, 192, 120, 96):
            w.dpi = dpi
            rect = (I * 4)(*w.frame)
            h.send(hwnd, WM_DPICHANGED, dpi | dpi << 16, ctypes.addressof(rect))
            h.settles()
            same((w.w, w.h, w.border), (*size, tuple(b * dpi // 96 for b in BORDER)), "at %d dpi", dpi)
    works(h)


def t_hidden():
    """b2r --no-display: the window is there for drive.py's mouse and keys, nobody sees it, and Vulkan isn't started"""
    for n in 1, 2:
        for hidden in True, False:
            h = Host(displays=((1280, 1024),) * n, layout=b"side,apart" if n == 2 else None, at=((100, 100), (2000, 900)), hidden=hidden)
            same((len(h.wins), len(h.shown), h.vulkan, h.nones), (n, 0, 0, n) if hidden else (n, n, 1 + n, 0), "windows, shown, Vulkan's calls, pipes that draw nothing")
            works(h)
            h.m.close()


def t_anything(count=60):
    """persons who do anything at all"""
    outs = backs = kepts = changes = 0
    for k in range(count):
        two = k % 3 == 2
        h = Host(displays=((1280, 1024),) * (1 + two), layout=b"side,apart" if two else None, at=((100, 100), (2000, 900)), seed=k)
        r = h.rnd
        for _ in range(400):
            do = r.random()
            has = [w for w in h.wins if h.hook and TAKEN in h.wins[w].title]                   # (the window with the mouse)
            if k % 2 and r.random() < .06 and not h.out:          # (every other person has windows of many sizes)
                which, changes = r.randrange(1 + two), changes + 1
                h.screen = r.choice((None, (WIDE, HIGH)))
                what = r.random()
                if h.hook and what > .7:                          # (a menu is no longer in reach)
                    what /= 2
                if what < .4:
                    h.grows(which, r.randrange(320, 3000), r.randrange(240, 2000))
                elif what < .6:
                    h.loads(*(sizes(r) for _ in range(1 + two)))
                elif what < .7:
                    h.maximised(which, not list(h.wins.values())[which].zoomed)
                elif what < .8 and h.screen:
                    h.item(which, h.m.FULL)
                elif what < .9:
                    h.item(which, h.m.ACTUAL)
                else:
                    h.drag(which, r.randrange(-200, 201), r.randrange(-100, 101))
                    h.settles()
            if do < .45:
                edge = r.random() < .5 and h.hook
                if edge:
                    dx, dy, _, _ = r.choice(list(WAYS.values()))
                    h.move(dx * r.choice((20, PUSH, 3000)) + r.randrange(-3, 4), dy * r.choice((20, PUSH, 3000)) + r.randrange(-3, 4))
                else:
                    h.move(r.randrange(-400, 401), r.randrange(-400, 401))
            elif do < .6:
                h.down(r.choice((L, L, L, M, R)))
            elif do < .72:
                h.up(r.choice((L, L, L, M, R)))
            elif do < .76:
                h.tick()
            elif do < .78:
                h.frees()
            elif do < .8:
                h.activate(r.choice([OTHER] + (has or list(h.wins))) if not h.ole else OTHER)
            elif do < .82 and h.hook:
                h.key(0x41, 0x1e, r.random() < .5)
            elif not h.out and h.hook and (h.tells or r.random() < .1):
                n, g = h.press(), h.guest
                if h.leaves():
                    outs += 1
                else:
                    same((h.press(), h.guest), (n, g), "as if nothing had been")
            elif h.out and not h.ole:
                h.ends(r.choice(("scr_let_go", "scr_keep")))
                kepts += h.kept > 0
            elif h.out and h.call("scr_over") == IN and r.random() < .7:
                h.lets = r.random() < .8
                backs += h.returns()
                h.lets = True
            elif h.out and r.random() < .5:
                h.ole = False                                     # (the drag is over in Windows: the guest's will be, too)
            h.told()
        if h.out:
            h.ends("scr_let_go")
        for b in (L, M, R):
            h.up(b)
        h.frees()
        same(h.guest, h.kept, "the guest's buttons at the end")
        h.activate(OTHER)
        if h.guest:                                               # (one stayed down)
            takes(h)
            same(h.guest, 0, "the guest's buttons after a click")
            h.frees()
        works(h)
        h.m.close()
    return "%d times out of the window, %d times back, %d times with a button left down, %d changes of size" % (outs, backs, kepts, changes)


def main():
    faulthandler.enable()
    faulthandler.dump_traceback_later(120, exit=True)
    only, bad = sys.argv[3:], 0
    try:
        for t in (t_capture, t_edges, t_out, t_returns, t_ends, t_refused, t_over, t_pressed, t_escape, t_two, t_behind, t_three, t_picture, t_scaled, t_moved, t_cursor, t_sizing, t_start,
                  t_full, t_home, t_quiet, t_closing, t_docked, t_want, t_monitors, t_hidden, t_anything):
            name = t.__name__[2:]
            if only and name not in only:
                continue
            t0 = time.time()
            try:
                said = t()
                print("%-11s ok%s  (%.1f s)" % (name, ": " + said if said else "", time.time() - t0), flush=True)
            except Exception as e:
                bad += 1
                tb = [f for f in traceback.extract_tb(e.__traceback__) if f.name not in ("need", "same")]
                print("%-11s FAILED: %s  (%s)" % (name, str(e)[:1500], ", ".join("%s %d" % (f.name, f.lineno) for f in tb[1:])), flush=True)
    finally:
        for m in Module.all:
            m.close()
        shutil.rmtree(base, ignore_errors=True)
    print("screentest: %s" % ("%d of them failed (seed %d)" % (bad, SEED) if bad else "the window's mouse: good"))
    return bad != 0


sys.exit(main())
