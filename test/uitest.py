"""The menus "Copy files", "Shared folders" and "Desktop size", their dialogs, messages and progress
window, and the question before a window closes, tested without the emulator.

    python -I -X utf8 test/uitest.py [--shots] [TEST...]        (by hand, after build.ps1; about 30 s)

The modules are loaded as a DLL (test/uitest.asm), with the real copier and the real shared folders
behind them, and the IRIX that test/copytest.py plays behind the copier.  Everything happens on a
Windows desktop of its own that nobody sees: no window appears, and none takes the focus.  This
program makes that desktop and runs itself on it; there it has a window in the emulator's place,
chooses from its menu, drops files on it, and answers what comes up by sending the dialogs what a
mouse and a keyboard would.

--shots writes a picture of each dialog to build\\uitest\\*.png.
"""

import ctypes
import faulthandler
import importlib.util
import os
import struct
import sys
import threading
import time
import traceback
import zlib
from ctypes import wintypes as wt

HERE = os.path.dirname(os.path.abspath(__file__))
ROOT = os.path.dirname(HERE)
DLL = os.path.join(ROOT, "build", "uitest.dll")
OUT = os.path.join(ROOT, "build", "run", "uitest")
P, U = ctypes.c_void_p, ctypes.c_uint32
u32, k32, g32 = ctypes.WinDLL("user32", use_last_error=True), ctypes.WinDLL("kernel32", use_last_error=True), ctypes.WinDLL("gdi32")


# ── outside: the desktop, and this program on it ─────────────────────────────────────────────────

class StartupInfo(ctypes.Structure):
    _fields_ = [("cb", U), ("r", wt.LPWSTR), ("desktop", wt.LPWSTR), ("title", wt.LPWSTR), ("x", U * 8), ("show", ctypes.c_ushort),
                ("r2", ctypes.c_ushort), ("r3", P), ("stdin", P), ("stdout", P), ("stderr", P)]


class ProcessInfo(ctypes.Structure):
    _fields_ = [("process", P), ("thread", P), ("pid", U), ("tid", U)]


def outside():
    os.makedirs(OUT, exist_ok=True)
    u32.CreateDesktopW.restype = P
    u32.CreateDesktopW.argtypes = [wt.LPCWSTR, P, P, U, U, P]
    name = "b2r-test-%d" % os.getpid()
    if not u32.CreateDesktopW(name, None, None, 0, 0x10000000, None):              # GENERIC_ALL
        sys.exit("uitest: no desktop: error %d" % ctypes.get_last_error())
    log = os.path.join(OUT, "uitest.txt")
    si, pi = StartupInfo(cb=ctypes.sizeof(StartupInfo), desktop=name), ProcessInfo()
    cmd = ctypes.create_unicode_buffer('"%s" -I -X utf8 "%s" --there "%s" %s' % (sys.executable, os.path.abspath(__file__), log, " ".join(sys.argv[1:])))
    k32.CreateProcessW.argtypes = [wt.LPCWSTR, wt.LPWSTR, P, P, wt.BOOL, U, P, wt.LPCWSTR, P, P]
    if not k32.CreateProcessW(None, cmd, None, None, False, 0x08000000, None, ROOT, ctypes.byref(si), ctypes.byref(pi)):   # CREATE_NO_WINDOW
        sys.exit("uitest: no process: error %d" % ctypes.get_last_error())
    for f in (k32.WaitForSingleObject, k32.TerminateProcess, k32.GetExitCodeProcess): f.argtypes = [P, P]
    if k32.WaitForSingleObject(pi.process, 100000):
        k32.TerminateProcess(pi.process, 9)
        k32.WaitForSingleObject(pi.process, 5000)
        print("ended after 100 s")
    code = U()
    k32.GetExitCodeProcess(pi.process, ctypes.byref(code))
    print(open(log, encoding="utf-8", errors="replace").read(), end="")
    sys.exit(code.value)


if "--there" not in sys.argv: outside()

# ── on the desktop ──────────────────────────────────────────────────────────────────────────────

at = sys.argv.index("--there")
sys.stdout = sys.stderr = open(sys.argv[at + 1], "w", encoding="utf-8", buffering=1)
SHOTS = "--shots" in sys.argv
ONLY = [a for a in sys.argv[at + 2:] if a != "--shots"]
faulthandler.enable(sys.stderr)
u32.SetProcessDpiAwarenessContext(P(-4))

sys.argv = ["copytest.py", DLL, "3"]
spec = importlib.util.spec_from_file_location("copytest", os.path.join(HERE, "copytest.py"))
ct = importlib.util.module_from_spec(spec)
spec.loader.exec_module(ct)
lib, need, Link, Irix = ct.lib, ct.need, ct.Link, ct.Irix
BASE = os.path.join(OUT, "files")
HOME = "/usr/people/guest"

ENUM = ctypes.WINFUNCTYPE(wt.BOOL, P, P)
for f in ("GetWindow", "GetDlgItem", "GetParent", "GetSystemMenu", "GetSubMenu", "CreateWindowExW"): getattr(u32, f).restype = P
for f in ("IsWindow", "IsWindowVisible", "IsWindowEnabled", "GetDlgCtrlID", "GetMenuItemCount", "GetParent"): getattr(u32, f).argtypes = [P]
for f in ("GetDlgItem", "GetMenuItemID", "GetSubMenu", "GetWindow", "GetSystemMenu"): getattr(u32, f).argtypes = [P, ctypes.c_int]
u32.SendMessageW.argtypes = u32.PostMessageW.argtypes = [P, U, P, P]
u32.SendMessageW.restype = ctypes.c_ssize_t
u32.GetMenuStringW.argtypes = [P, U, P, ctypes.c_int, U]
u32.GetWindowThreadProcessId.argtypes = u32.GetWindowRect.argtypes = [P, P]
u32.GetClassNameW.argtypes = [P, P, ctypes.c_int]
u32.EnumChildWindows.argtypes = [P, ENUM, P]
u32.EnumWindows.argtypes = [ENUM, P]
u32.PrintWindow.argtypes = [P, P, U]
for f in (k32.GlobalAlloc, k32.GlobalLock): f.restype = P
for f in (k32.GlobalLock, k32.GlobalUnlock): f.argtypes = [P]
WM_SETTEXT, WM_GETTEXT, WM_COMMAND, BM_CLICK = 0x0C, 0x0D, 0x111, 0xF5
LB_SETSEL, LB_GETTEXT, LB_GETCOUNT, LB_SETCARETINDEX = 0x185, 0x189, 0x18B, 0x19E
OK, CANCEL, YES, NO = 1, 2, 6, 7
PATH, LIST, NOTE, COPY = 100, 101, 102, 103                       # the controls of "Copy files out of IRIX" (host/copyui.asm)
INTO, FOLDER, OUTOF, STOP, SETUP = range(5)                       # the items of "Copy files", by their numbers
SHARE, SHARE_RO, UNSHARE = range(3)                               # and of "Shared folders" (UNSHARE + n: the nth folder)
MENU_SHARE, MENU_SIZE = 0x1800, 0x1C00                            # where the two menus' items begin
NOW, WINDOW, SCREEN, FIXED = range(4)                             # the items of "Desktop size" (FIXED + n: the nth size)
AGAIN = 0x8000 + 4003                                             # the message for the X server's restart (gfx/screen.inc)


def cls(h):
    b = ctypes.create_unicode_buffer(100)
    u32.GetClassNameW(h, b, 100)
    return b.value


def text(h):
    b = ctypes.create_unicode_buffer(5000)
    u32.SendMessageW(h, WM_GETTEXT, 5000, ctypes.cast(b, P))
    return b.value


def settext(h, s):
    b = ctypes.create_unicode_buffer(s)
    u32.SendMessageW(h, WM_SETTEXT, None, ctypes.cast(b, P))


def kids(h):
    out = []
    u32.EnumChildWindows(h, ENUM(lambda w, _: out.append(w) or True), None)
    return out


def tops():
    """this program's windows"""
    out, pid = [], U()

    def one(w, _):
        u32.GetWindowThreadProcessId(w, ctypes.byref(pid))
        if pid.value == os.getpid() and u32.IsWindowVisible(w): out.append(w)
        return True
    u32.EnumWindows(ENUM(one), None)
    return out


def until(what, f, limit=20):
    """what f gives, once it is something"""
    end = time.time() + limit
    while True:
        got = f()
        if got: return got
        need(time.time() < end, "%s: not in %d s; there: %r", what, limit, [(cls(w), text(w)) for w in tops()])
        time.sleep(0.02)


def dialog(title):
    """the dialog or message with that title, once there is one"""
    return until("the dialog %r" % title, lambda: [w for w in tops() if cls(w) == "#32770" and text(w) == title])[0]


def gone(h):
    until("the end of a dialog", lambda: not u32.IsWindow(h))


def click(h, i):
    u32.PostMessageW(u32.GetDlgItem(h, i), BM_CLICK, None, None)


def message(button, shot=None, says=""):
    """B2R's message is there and says that; its button"""
    h = dialog("Back2Reality")
    if shot: snap(h, shot)
    words = " ".join(text(k) for k in kids(h))
    need(says in words, "the message: %r", words)
    click(h, button)
    gone(h)


def snap(h, name):
    """the window as a picture"""
    if not SHOTS: return
    r = wt.RECT()
    u32.GetWindowRect(h, ctypes.byref(r))
    w, hh = r.right - r.left, r.bottom - r.top
    for f in ("CreateCompatibleDC", "CreateDIBSection", "SelectObject"): getattr(g32, f).restype = P
    g32.CreateCompatibleDC.argtypes = [P]
    g32.CreateDIBSection.argtypes = [P, ctypes.c_char_p, U, P, P, U]
    g32.SelectObject.argtypes = [P, P]
    dc, bits = g32.CreateCompatibleDC(None), P()
    bm = g32.CreateDIBSection(dc, struct.pack("<IiiHHIIiiII", 40, w, -hh, 1, 32, 0, 0, 0, 0, 0, 0), 0, ctypes.byref(bits), None, 0)
    g32.SelectObject(dc, bm)
    u32.PrintWindow(h, dc, 0)
    d = ctypes.string_at(bits, w * hh * 4)
    rgb = bytearray(w * hh * 3)
    rgb[0::3], rgb[1::3], rgb[2::3] = d[2::4], d[1::4], d[0::4]
    rows = b"".join(b"\0" + bytes(rgb[y * w * 3:(y + 1) * w * 3]) for y in range(hh))
    part = lambda t, b: struct.pack(">I", len(b)) + t + b + struct.pack(">I", zlib.crc32(t + b))
    open(os.path.join(OUT, name + ".png"), "wb").write(b"\x89PNG\r\n\x1a\n" + part(b"IHDR", struct.pack(">IIBBBBB", w, hh, 8, 2, 0, 0, 0))
                                                        + part(b"IDAT", zlib.compress(rows)) + part(b"IEND", b""))


# the emulator's window, on a thread of its own, as gfx/screen.asm has it; a static control will do.
# POSTED: the messages for it that are B2R's own
WIN, POSTED = [], []


def window(menu=True):
    h = u32.CreateWindowExW(0, "STATIC", "the emulator", 0x10CF0000, 50, 50, 700, 500, None, None, None, None)
    if menu: ctypes.WINFUNCTYPE(None, P, U)(P.in_dll(lib, "g_scr_menu").value)(h, len(WIN))
    WIN.append(h)
    m = ctypes.create_string_buffer(64)
    while u32.GetMessageW(m, None, 0, 0) > 0:
        n = U.from_buffer(m, 8).value
        if 0x8000 <= n < 0xC000: POSTED.append(n)
        u32.TranslateMessage(m)
        u32.DispatchMessageW(m)


lib.share_init()
lib.ctl_init()
lib.ctl_start()
threading.Thread(target=window, daemon=True).start()
until("the window", lambda: WIN and P.in_dll(lib, "g_ctl_hwnd").value)
EMU = WIN[0]
SYSCMD = ctypes.WINFUNCTYPE(U, P, U)(P.in_dll(lib, "g_scr_syscmd").value)
POPUP = ctypes.WINFUNCTYPE(None, P, P)(P.in_dll(lib, "g_scr_popup").value)
DROP = ctypes.WINFUNCTYPE(None, P, P)(P.in_dll(lib, "g_scr_drop").value)
CLOSE = ctypes.WINFUNCTYPE(U, P)(P.in_dll(lib, "g_scr_close").value)


def choose(n, menu=0x1400):
    """an item of the menu "Copy files", or of that other one, as the window's procedure gives it on
    (WM_SYSCOMMAND)"""
    need(SYSCMD(EMU, menu + n * 16) == 1, "item %d isn't taken", n)


def menus():
    """the window's menu, as [(line, the menu that it opens or None)], and how to read another"""
    def items(m):
        b, out = ctypes.create_unicode_buffer(1000), []
        for i in range(u32.GetMenuItemCount(m)):
            b.value = ""
            u32.GetMenuStringW(m, i, b, 1000, 0x400)
            out.append(b.value)
        return out
    m = u32.GetSystemMenu(EMU, 0)
    return [(t, u32.GetSubMenu(m, i)) for i, t in enumerate(items(m))], items


def drop(paths, wide=True, at=(0, 0), frame=False):
    """files dropped on the window, as Windows gives them (a DROPFILES, WM_DROPFILES): there, or on its
    frame"""
    names = "\0".join(paths) + "\0\0"
    data = struct.pack("<IiiII", 20, *at, frame, wide) + (names.encode("utf-16-le") if wide else names.encode())
    h = k32.GlobalAlloc(0x42, ctypes.c_size_t(len(data)))
    ctypes.memmove(k32.GlobalLock(h), data, len(data))
    k32.GlobalUnlock(h)
    DROP(EMU, h)


def start(x, who="guest"):
    """IRIX, with that user logged in on its screen"""
    x.screen = who
    Link.ends, Link.log, Link.tells, Link.answers, Link.trouble = {}, [], [], [], []
    Link.irix = x
    return x


def logged(n=1, limit=30):
    """the log's line n, once it is there"""
    def one():
        lib.drop_tick()
        lib.copy_tick()
        need(not Link.trouble, "%s", Link.trouble)
        return len(Link.log) >= n
    until("line %d of the log" % n, one, limit)
    return Link.log[n - 1]


def folder(name, files):
    d = os.path.join(BASE, name)
    os.makedirs(d)
    for n in files: ct.write(os.path.join(d, n), n.encode())
    return d


def pick(title, what, shot=None):
    """Windows' own dialog for files or a folder: what typed into its box for the name, and OK"""
    d = dialog(title)

    def box():
        return [k for k in kids(d) if cls(k) == "Edit" and u32.IsWindowVisible(k)
                and (u32.GetDlgCtrlID(k) in (1148, 1152) or cls(u32.GetParent(k)) == "ComboBox")]
    e = until("the box for the name", box)[0]
    time.sleep(0.3)                                                                # (it fills the box itself at first)
    if shot: snap(d, shot)
    settext(e, what)
    time.sleep(0.2)
    click(d, OK)
    gone(d)


# ── the tests ───────────────────────────────────────────────────────────────────────────────────

def t_steps():
    """The sources of the interface (ui/): no label on the line of a step (steps.inc): the row would begin there twice."""
    import glob
    import re
    files = {f: open(f, encoding="utf-8").read() for f in glob.glob(os.path.join(ROOT, "ui", "*.asm")) + glob.glob(os.path.join(ROOT, "ui", "*.inc"))}
    macros = {}
    for s in files.values():
        for name, body in re.findall(r"^%macro\s+(\w+)[^\n]*\n(.*?)^%endmacro", s, re.M | re.S): macros.setdefault(name, "")
        for name, body in re.findall(r"^%macro\s+(\w+)[^\n]*\n(.*?)^%endmacro", s, re.M | re.S): macros[name] += body
    steps = {"STEP"}
    while True:
        more = {n for n, b in macros.items() if n not in steps and any(re.match(r"\s*(\w+)", l) and re.match(r"\s*(\w+)", l)[1] in steps for l in b.split("\n"))}
        if not more: break
        steps |= more
    need(len(steps) > 20, "only %d macros are steps", len(steps))
    bad = ["%s:%d: %s" % (os.path.basename(f), i + 1, l.strip()[:60]) for f, s in files.items() for i, l in enumerate(s.split("\n"))
           if re.match(r"[\w.$@%]+:\s*(\w+)", l) and re.match(r"[\w.$@%]+:\s*(\w+)", l)[1] in steps]
    need(not bad, "a label on a step's line: %r", bad)


def t_menu():
    """the window's menu has "Copy files" and "Shared folders", and their items"""
    m, items = menus()
    need([t for t, _ in m[-3:]] == ["Copy files", "Shared folders", "Desktop size"], "the menu: %r", m)
    got = items(m[-3][1])
    need(len(got) == 6 and got[4] == "" and got[3] == "Stop copying", "its items: %r", got)
    got = items(m[-2][1])
    need(got == ["Share a folder...", "Share a folder, read only..."], "its items: %r", got)
    got = items(m[-1][1])
    need(len(got) == 12 and not any(got), "its items, not opened yet: %r", got)


def t_drop():
    """dropped on the window: names of every kind, many at once, and the old form of a drop"""
    names = ["a.txt", "b c.txt", "日本.txt", "é.txt"] + ["f%04d" % i for i in range(3000)]
    d = folder("drop", names)
    x = start(Irix())
    drop([os.path.join(d, n) for n in names])
    need("3004 files, 0 folders" in logged(), "the log: %r", Link.log)
    there = x.under(HOME + "/Desktop")
    need(len(there) == 3004 and len(x.icons) == 3004, "there: %d, icons: %d", len(there), len(x.icons))
    drop([])
    x.fs = {k: f for k, f in x.fs.items() if "a.txt" not in k}
    drop([os.path.join(d, "a.txt")], wide=False)
    need("1 file, 0 folders" in logged(2), "the log: %r", Link.log)


def t_place():
    """dropped on a place in IRIX, which has no X server to ask what is there: so to the Desktop.  (What
    there is to that otherwise: test/droptest.py)"""
    d = folder("place", ["p.txt", "q.txt"])
    files = [os.path.join(d, n) for n in ("p.txt", "q.txt")]
    mounted, hit = U.in_dll(lib, "g_mounted"), (ctypes.c_int * 3).in_dll(lib, "g_hit")
    x = start(Irix())
    x.screen_port = True
    mounted.value = 1
    try:
        n = hit[2]
        drop(files, at=(321, 123))
        need(logged() == "b2r: what was dropped goes to the Desktop: IRIX has no X server running", "the log: %r", Link.log)
        need("2 files, 0 folders" in logged(2), "the log: %r", Link.log)
        need((list(hit), P.in_dll(lib, "g_hit_win").value) == ([321, 123, n + 1], EMU), "asked for the place %r", list(hit))
        x.screen_port = False
        x.fs = {k: f for k, f in x.fs.items() if ".txt" not in k}
        drop(files, at=(-5, -20), frame=True)
        need("2 files, 0 folders" in logged(3), "the log: %r", Link.log)
        need(hit[2] == n + 1, "asked for a place on the window's frame")
    finally:
        mounted.value = 0


def t_nobody():
    """nobody is logged in: a message over the window, which takes no input until it is answered"""
    d = folder("nobody", ["m.txt"])
    start(Irix(), None)
    drop([os.path.join(d, "m.txt")])
    h = dialog("Back2Reality")
    need(not u32.IsWindowEnabled(EMU), "the window still takes input")
    message(CANCEL, "nobody")
    need("Nobody is logged in" in logged(), "the log: %r", Link.log)
    need(u32.IsWindowEnabled(EMU), "the window takes no input after it")


def t_into():
    """Files into IRIX..., A folder into IRIX..., and the question about a name that is there"""
    d = folder("in", ["one.txt", "two words.txt", "three"])
    x = start(Irix())
    files, afolder = "Files to copy to the Desktop in IRIX", "A folder to copy to the Desktop in IRIX"
    choose(INTO)
    pick(files, '"%s" "%s"' % (os.path.join(d, "one.txt"), os.path.join(d, "two words.txt")), "files")
    need("2 files, 0 folders" in logged(), "the log: %r", Link.log)
    choose(FOLDER)
    pick(afolder, d, "folder")
    need("3 files, 1 folder," in logged(2), "the log: %r", Link.log)
    choose(FOLDER)
    pick(afolder, d)
    message(NO, "question")                                                        # no: both
    need("3 files, 1 folder," in logged(3) and HOME + "/Desktop/in~1/three" in x.fs, "both: %r", Link.log)
    choose(INTO)
    h = dialog(files)
    time.sleep(0.3)
    click(h, CANCEL)
    gone(h)
    time.sleep(0.2)
    lib.copy_tick()
    need(len(Link.log) == 3, "cancelled: %r", Link.log)


def lines(d):
    h = u32.GetDlgItem(d, LIST)
    out = []
    for i in range(u32.SendMessageW(h, LB_GETCOUNT, None, None)):
        b = ctypes.create_unicode_buffer(300)
        u32.SendMessageW(h, LB_GETTEXT, i, ctypes.cast(b, P))
        out.append(b.value)
    return out


def shown(d, want):
    """the list of "Copy files out of IRIX", once it is that folder's"""
    until("the folder %s" % want, lambda: text(u32.GetDlgItem(d, PATH)) == want and text(u32.GetDlgItem(d, NOTE)).startswith("Double"))
    return lines(d)


def t_outof():
    """Out of IRIX...: looking through folders, several chosen, a double click, names that are there"""
    title, where = "Copy files out of IRIX", "Where in Windows to copy it to"
    x = Irix()
    for n in ("letter", "a b.txt", ".cshrc", "é", "src/main.c", "src/deep/er/x", "z/y"): x.add(HOME + "/" + n, "f", n.encode("latin-1"))
    start(x)
    choose(OUTOF)
    d = dialog(title)
    here = shown(d, HOME)
    snap(d, "outof")
    need(here == ["../", ".cshrc", "a b.txt", "letter", "src/", "z/", "é"], "the list: %r", here)
    need(not u32.IsWindowEnabled(EMU), "the window still takes input")
    lst = u32.GetDlgItem(d, LIST)

    def select(*names):
        u32.SendMessageW(lst, LB_SETSEL, 0, -1)
        now = lines(d)
        for n in names: u32.SendMessageW(lst, LB_SETSEL, 1, now.index(n))

    def double(n):
        select(n)
        u32.SendMessageW(lst, LB_SETCARETINDEX, lines(d).index(n), None)
        u32.PostMessageW(d, WM_COMMAND, 2 << 16 | LIST, lst)                       # LBN_DBLCLK

    def go(path):
        settext(u32.GetDlgItem(d, PATH), path)
        click(d, OK)
    click(d, COPY)                                                                 # nothing chosen
    until("the note about it", lambda: text(u32.GetDlgItem(d, NOTE)).startswith("Choose"))
    double("src/")
    need(shown(d, HOME + "/src") == ["../", "deep/", "main.c"], "src: %r", lines(d))
    double("../")
    shown(d, HOME)
    double("../")
    need(shown(d, "/usr/people") == ["../", "guest/"], "people: %r", lines(d))
    go("/")
    need(shown(d, "/") == ["usr/", "var/"], "the top: %r", lines(d))
    go("/no/where")
    message(CANCEL, "nowhere", "/no/where")
    go(HOME)
    shown(d, HOME)
    to = folder("out", [])
    select("../", "a b.txt", "src/", "é")
    click(d, COPY)
    pick(where, to)
    gone(d)
    need("4 files, 3 folders" in logged(), "the log: %r", Link.log)
    got = sorted(os.path.relpath(os.path.join(r, f), to) for r, _, fs in os.walk(to) for f in fs)
    need(got == ["a b.txt", "src\\deep\\er\\x", "src\\main.c", "é"], "there: %r", got)
    need(u32.IsWindowEnabled(EMU), "the window takes no input after it")
    choose(OUTOF)                                                                  # again: it opens where it was
    d = dialog(title)
    shown(d, HOME)
    lst = u32.GetDlgItem(d, LIST)
    double("a b.txt")
    pick(where, to)
    message(YES, "question2")
    need("1 file," in logged(2), "the log: %r", Link.log)
    x.chunk = 1                                                                    # closed while IRIX is still asked
    choose(OUTOF)
    d = dialog(title)
    u32.PostMessageW(d, WM_COMMAND, CANCEL, None)
    gone(d)
    time.sleep(0.5)


def t_silent():
    """IRIX isn't set up for it: Out of IRIX... says so, and what to do"""
    x = Irix()
    x.answers = "silent"
    start(x, None)
    choose(OUTOF)
    d = dialog("Copy files out of IRIX")
    message(CANCEL, "silent")
    snap(d, "silent2")
    need(lines(d) == [], "the list: %r", lines(d))
    u32.PostMessageW(d, WM_COMMAND, CANCEL, None)
    gone(d)


def t_setup():
    """Set IRIX up for this...: a CD with the two files of tools/guest, if the person says so"""
    start(Irix(), None)
    got = []

    def setup(hwnd, path, how):
        f = ctypes.wstring_at(path)
        got.append((hwnd, f, {n: open(os.path.join(f, n), "rb").read() for n in os.listdir(f)}))
        return Link.answers.pop(0)
    ct.CALLS[6] = ctypes.WINFUNCTYPE(U, P, P, U)(ct.guard(setup))
    ct.table[6] = ctypes.cast(ct.CALLS[6], P)
    for answer in (1, 0, 0xFFFFFFFF):                                               # (done; the drive isn't free; no drive)
        Link.answers = [answer]
        choose(SETUP)
        message(OK, "setup" if answer == 1 else None, "/CDROM/setup")
        if answer == 0xFFFFFFFF: message(CANCEL, "nodrive")
        time.sleep(0.2)
    want = {n: open(os.path.join(ROOT, "tools", "guest", n), "rb").read() for n in ("setup", "b2r.rc")}
    need(len(got) == 3 and all(g[0] == EMU and g[2] == want for g in got), "set up %d times, files %r", len(got), [sorted(g[2]) for g in got])
    need(not any(os.path.exists(g[1]) for g in got), "the folder stays")
    choose(SETUP)
    message(CANCEL)
    time.sleep(0.2)
    need(len(got) == 3, "cancelled")


def t_share():
    """the menu "Shared folders": a folder to use, one to read, the same again, one that stops; and
    tools/drive.py's share and unshare"""
    # (a message with one button: that is CANCEL)
    def lines(want, n):
        """the lines for the folders, once there are so many"""
        m, items = menus()
        got = until("%d folders in the menu" % n, lambda: [x] if len(x := items(dict(m)["Shared folders"])[2:]) == n + (n > 0) else None)[0]
        need(not got or got[0] == "", "the menu: %r", got)
        need(sorted(got[1:]) == sorted(want), "the menu: %r, not %r", got[1:], want)

    def short(p):
        return ("..." + p[-64:] if len(p) > 64 else p).replace("&", "&&")
    mounted = U.in_dll(lib, "g_mounted")
    use, read = "A folder for IRIX to use", "A folder for IRIX to read"
    a, b, c = folder("share\\Holiday & more", ["f"]), folder("share\\2\\Holiday & more", []), folder("share\\日本", [])
    far = folder("share\\" + "long-name-" * 9 + "\\games", [])
    line = lambda p, n, ro="": "Stop sharing %s  (/host/%s%s)" % (short(p), n.replace("&", "&&"), ro)
    lines([], 0)
    choose(SHARE, MENU_SHARE)
    pick(use, a, "share")
    message(CANCEL, "shared1", "/host/Holiday & more\n\nIRIX hasn't asked")
    A = line(a, "Holiday & more")
    lines([A], 1)
    mounted.value = 1                                                # (IRIX has asked)
    choose(SHARE_RO, MENU_SHARE)
    pick(read, b)
    h = dialog("Back2Reality")
    need(any(text(k) == "In IRIX this folder is /host/Holiday & more~1" for k in kids(h)), "the message: %r", [text(k) for k in kids(h)])
    message(CANCEL)
    B = line(b, "Holiday & more~1", ", read only")
    lines([A, B], 2)
    choose(SHARE_RO, MENU_SHARE)
    pick(read, a)
    message(CANCEL, "shared2", "It is shared already, as /host/Holiday & more")
    lines([A, B], 2)
    choose(SHARE, MENU_SHARE)                                            # nothing chosen after all
    d = dialog(use)
    time.sleep(0.3)
    click(d, CANCEL)
    gone(d)
    lines([A, B], 2)

    spec = importlib.util.spec_from_file_location("drive", os.path.join(ROOT, "tools", "drive.py"))
    drive = importlib.util.module_from_spec(spec)
    spec.loader.exec_module(drive)

    class Here:
        pid = os.getpid()
        poll = staticmethod(lambda: None)
    ctl = drive.Control(Here, 10, None, None)
    step = lambda cmd, arg: drive.control_step(ctl, cmd, arg)
    need(step("share", '"%s" ro' % c) is True, "share")
    need(step("share", c) is False, "shared twice")
    need(step("share", '"%s"' % far) is True, "share, a long path")
    need(step("share", c + "nowhere") is False and step("share", '"%s"' % os.path.join(a, "f")) is False, "no folder")
    need(step("share", "") is False, "no path")
    C, F = line(c, "日本", ", read only"), line(far, "games")
    lines([A, B, C, F], 4)
    need(step("unshare", "games") is True and step("unshare", "games") is False, "unshare")
    lines([A, B, C], 3)
    need(step("unshare", "日本") is True and step("unshare", "") is False, "unshare")
    lines([A, B], 2)
    for bad in (b"", b"\0", b"\0\0", b"a\0b", b"ro\0\0", "ro\0".encode("utf-16-le"), b"x" * 70001, b"\0\0\0\0"):
        for what in (8, 9, 10):
            got = ctl.request(what, bad)
            need(got != 1, "request %d %r: %r", what, bad[:20], got)
    lines([A, B], 2)
    choose(UNSHARE, MENU_SHARE)
    lines([B], 1)
    choose(UNSHARE + 1, MENU_SHARE)
    lines([], 0)
    choose(UNSHARE + 1, MENU_SHARE)                                      # (it isn't there any more)
    mounted.value = 0


class Screen:
    """The displays: which sizes would fill the window, what each pipe's raster managers and its
    EEPROM are (gfx/screen.asm's scr_want, and what test/uitest.asm has in sys/mpg.asm's place)"""
    fills = {0: (1, [(1280, 1024)]), 1: (1, [(1280, 1024)])}      # how well, and a size a pipe (None: not in
    asked = []                                                     #   this window); 0 as it is, 1 full screen

    @staticmethod
    def want(win, sizes, full):
        good, each = Screen.fills[full]
        Screen.asked.append((win, full))
        for i in range(3):
            w, h = (each + [None] * 3)[i] or (0, 0)
            sizes[i] = w | h << 16
        return good

    @staticmethod
    def pipe(n, field, *values):
        """a pipe's fields from that one on: read, or set"""
        a = ctypes.cast((P * 3).in_dll(lib, "g_pipes")[n] + Screen.places[field], ctypes.POINTER(U))
        for i, v in enumerate(values): a[i] = v
        return a[0]

    @staticmethod
    def pipes(*rms):
        """so many pipes, each with that many raster managers, 1280 x 1024 now and next"""
        n = U.in_dll(lib, "g_npipes")
        while n.value < len(rms): lib.new_pipe()
        for i, r in enumerate(rms):
            Screen.pipe(i, "w", 1280)
            Screen.pipe(i, "h", 1024)
            Screen.pipe(i, "rms", r)
            Screen.next(i, (1280, 1024))

    @staticmethod
    def next(n, size=None):
        """the size in a pipe's EEPROM"""
        v = Screen.pipe(n, "eeprom", *([size[0] | size[1] << 16] if size else []))
        return v & 0xffff, v >> 16


Screen.places = dict(zip(("w", "h", "rms", "eeprom"), (U * 17).in_dll(lib, "g_places")[13:]))
Screen.call = ctypes.CFUNCTYPE(U, P, ctypes.POINTER(U), U)(ct.guard(Screen.want))
(P * 9).in_dll(lib, "g_calls")[8] = ctypes.cast(Screen.call, P)


def t_size():
    """the menu "Desktop size": its lines, what can't be chosen, the question about IRIX's X server; a
    window with one display and with two; tools/drive.py's size; a machine that stands still"""
    menu = dict(menus()[0])["Desktop size"]
    state = u32.GetMenuState
    state.argtypes = [P, U, U]

    def lines():
        """the menu as it opens: the lines' words, those with a check mark, those that are grey"""
        POPUP(EMU, menu)
        got = menus()[1](menu)
        need(got[1] == got[4] == "" and len(got) == 12, "the menu: %r", got)
        got = got[:1] + got[2:4] + got[5:]
        flags = [state(menu, MENU_SIZE + i * 16, 0) for i in range(len(got))]
        return got, [i for i, f in enumerate(flags) if f & 8], [i for i, f in enumerate(flags) if f & 3]

    def pick_size(n, button, *says):
        """an item chosen, and that message answered: the machine's thread does its part meanwhile"""
        POSTED.clear()
        choose(n, MENU_SIZE)
        h = until("a message", lambda: lib.ctl_tick() and None or [w for w in tops() if cls(w) == "#32770" and text(w) == "Back2Reality"])[0]
        words = " ".join(text(k) for k in kids(h))
        for s in says: need(s in words, "%r isn't in the message: %r", s, words)
        need(not u32.IsWindowEnabled(EMU), "the window still takes input")
        click(h, button)
        gone(h)
        time.sleep(0.05)
        return list(POSTED)

    # one display, one raster manager
    Screen.pipes(1)
    Screen.fills = {0: (1, [(1000, 700)]), 1: (2, [(1280, 720)])}
    fixed = ["1024 x 768", "1280 x 1024 (SGI's own)", "1440 x 900", "1600 x 1200 (takes 2 raster managers)", "1920 x 1080 (takes 2 raster managers)",
             "1920 x 1200 (takes 2 raster managers)", "2560 x 1440 (takes 4 raster managers)"]
    got = lines()
    need(got == (["Now 1280 x 1024", "This window's: 1000 x 700", "The whole screen's: 1280 x 720 (each pixel 2 x 2)"] + fixed, [4], [0, 6, 7, 8, 9]), "the menu: %r", got)
    need(Screen.asked == [(EMU, 0), (EMU, 1)], "asked for %r", Screen.asked)
    POPUP(EMU, dict(menus()[0])["Copy files"])
    need(len(Screen.asked) == 2, "another menu that opens isn't ours")
    got = pick_size(WINDOW, NO, "For a desktop of 1000 x 700, IRIX's X server has to start again.", "--size 1000x700")
    need(got == [] and Screen.next(0) == (1000, 700), "with no: %r, %r", got, Screen.next(0))
    got = lines()
    need((got[0][0], got[1], got[2]) == ("Now 1280 x 1024, and 1000 x 700 once IRIX's X server starts again", [1], [0, 6, 7, 8, 9]), "the menu: %r", got)
    got = pick_size(SCREEN, YES, "For a desktop of 1280 x 720,")
    need(got == [AGAIN] and Screen.next(0) == (1280, 720), "with yes: %r, %r", got, Screen.next(0))
    got = pick_size(FIXED + 1, CANCEL, "IRIX's desktop stays 1280 x 1024.")
    need(got == [] and Screen.next(0) == (1280, 1024), "as it is: %r, %r", got, Screen.next(0))
    got = pick_size(FIXED + 3, CANCEL, "too few raster managers for a desktop of 1600 x 1200.")
    need(got == [] and Screen.next(0) == (1280, 1024), "too large: %r, %r", got, Screen.next(0))
    Screen.next(0, (0, 0))
    got = pick_size(FIXED, CANCEL, "holds no video format")
    need(got == [] and Screen.next(0) == (0, 0), "no format: %r, %r", got, Screen.next(0))
    Screen.fills[0] = (0, [(1200, 800)])                              # no room for that size: scaled
    Screen.pipes(4)
    got = lines()
    need(got[0][1] == "This window's: 1200 x 800 (scaled)" and got[2] == [0], "the menu: %r", got)
    need(got[0][3:] == [t.split(" (takes")[0] for t in fixed], "the sizes: %r", got[0])

    # two in one window, the other pipe with one raster manager; and the second one's own window
    Screen.pipes(4, 1)
    Screen.fills = {0: (1, [(960, 1080), (960, 1080)]), 1: (1, [(1280, 1440), (1280, 1440)])}
    got = lines()
    need(got[0][:3] == ["Now 1280 x 1024 and 1280 x 1024", "This window's: 960 x 1080 and 960 x 1080", "The whole screen's: 1280 x 1440 and 1280 x 1440"], "the menu: %r", got[0])
    need(got[0][3:] == fixed and got[1:] == ([4], [0, 6, 7, 8, 9]), "the sizes: %r", got)
    got = pick_size(WINDOW, YES, "For a desktop of 960 x 1080 and 960 x 1080,", "--size 960x1080,960x1080")
    need(got == [AGAIN] and [Screen.next(i) for i in (0, 1)] == [(960, 1080)] * 2, "both: %r", got)
    Screen.fills = {0: (1, [None, (800, 600)]), 1: (1, [None, (1024, 768)])}
    got = lines()
    need(got[0][:2] == ["Now 1280 x 1024, and 960 x 1080 once IRIX's X server starts again", "This window's: 800 x 600"] and got[1] == [], "the menu: %r", got)
    pick_size(FIXED, NO, "For a desktop of 1024 x 768,", "--size 960x1080,1024x768")
    need([Screen.next(i) for i in (0, 1)] == [(960, 1080), (1024, 768)], "the second one's")

    # another program's (tools/drive.py's size), while the machine runs, and while it doesn't
    spec = importlib.util.spec_from_file_location("drive", os.path.join(ROOT, "tools", "drive.py"))
    drive = importlib.util.module_from_spec(spec)
    spec.loader.exec_module(drive)

    class Here:
        pid = os.getpid()
        poll = staticmethod(lambda: None)
    ctl = drive.Control(Here, 10, None, None)

    def asked(arg, tick=True):
        got = []
        t = threading.Thread(target=lambda: got.append(ctl.size(arg)))
        t.start()
        until("an answer", lambda: tick and lib.ctl_tick() and None or got)
        t.join()
        return got[0]
    done, room, none, bad = "done", ctl.SIZE[2], ctl.SIZE[3], ctl.SIZE[5]
    for arg, says, now in (("1440x900", done, [(1440, 900)] * 2), ("1920X1080,1024x768", done, [(1920, 1080), (1024, 768)]), ("640x480", done, [(640, 480)] * 2),
                           ("1920x1080", room, None), ("639x480", room, None), ("640x479", room, None), ("2561x480,1024x768", room, None),
                           ("1024x768,1024x768,1024x768", none, None), ("", bad, None), ("1024", bad, None), ("1024x", bad, None), ("x768", bad, None),
                           ("1024x768,", bad, None), ("1024x768 ", bad, None), ("1024x768,1024x768,1024x768,1024x768", bad, None), ("66560x768", bad, None),
                           ("1024x768," + "9" * 60, bad, None), ("1024x768x2", bad, None)):
        was = [Screen.next(i) for i in (0, 1)]
        got = asked(arg)
        need(got == (says == done, says) and [Screen.next(i) for i in (0, 1)] == (now or was), "size %s: %r, %r", arg, got, [Screen.next(i) for i in (0, 1)])
    was = Screen.next(0)
    got = asked("1024x768", False)
    need(got == (False, "the machine doesn't answer") and Screen.next(0) == was, "standing still: %r", got)
    lib.ctl_tick()
    need(Screen.next(0) == was, "done after all")
    need(asked("1024x768") == (True, "done"), "running again")


def t_home():
    """a machine that B2R's interface runs: no message boxes, but questions to the interface (host/page.asm
    page_ask), without a word of options; and a message box again where nobody shows them"""
    start(Irix(), None)
    home, asked, answers = ctypes.c_uint64.in_dll(lib, "g_home"), [], []

    def ask(words, kind):
        asked.append((ctypes.wstring_at(words), kind))
        return answers.pop(0)
    call = ctypes.WINFUNCTYPE(U, P, U)(ct.guard(ask))
    (P * 10).in_dll(lib, "g_calls")[9] = ctypes.cast(call, P)

    def chosen(n, menu, *says):
        """an item chosen, and what the interface answers to what is asked then"""
        asked.clear()
        POSTED.clear()
        answers[:] = says
        choose(n, menu)
        until("a question", lambda: lib.ctl_tick() and None or not answers)
        time.sleep(0.2)
        need(not [w for w in tops() if cls(w) == "#32770"], "a message box")
        return list(asked), list(POSTED)
    Screen.pipes(1)
    Screen.fills = {0: (1, [(1000, 700)]), 1: (2, [(1280, 720)])}
    home.value = 1
    try:
        got, posted = chosen(WINDOW, MENU_SIZE, NO)
        need(len(got) == 1 and got[0][1] & 0x30f == 0x104 and got[0][0].startswith("For a desktop of 1000 x 700, IRIX's") and got[0][0].endswith("A logout alone doesn't do that."),
             "asked: %r", got)
        need(posted == [] and Screen.next(0) == (1000, 700), "with no: %r", posted)
        got, posted = chosen(SCREEN, MENU_SIZE, YES)
        need(posted == [AGAIN] and Screen.next(0) == (1280, 720), "with yes: %r", posted)
        ct.CALLS[6] = ctypes.WINFUNCTYPE(U, P, P, U)(lambda h, path, how: 0xFFFFFFFF)          # no CD-ROM drive
        ct.table[6] = ctypes.cast(ct.CALLS[6], P)
        got, posted = chosen(SETUP, 0x1400, OK, OK)
        need(len(got) == 2 and "settings" in got[1][0] and " -R " not in got[1][0], "asked: %r", got)
        answers[:] = [0]                                                                       # the interface has gone
        choose(SETUP)
        message(CANCEL, says="/CDROM/setup")
    finally: home.value = 0


def t_close():
    """a window that somebody closes: at once while no IRIX is up, and in a test; else they are asked, once, and also while the
    control thread is at something else"""
    up, quiet, closed = (U.in_dll(lib, n) for n in ("g_up", "g_vk_quiet", "g_vk_closed"))

    def boxes(): return [w for w in tops() if cls(w) == "#32770"]

    def asked(h=EMU, others=0):
        """the window is closed, and closed again: one question over it; -> that"""
        need(CLOSE(h) == 1, "it closes with IRIX up")
        d = dialog("Back2Reality")
        need(CLOSE(h) == 1, "it closes while the question is open")
        time.sleep(0.2)
        need(len(boxes()) == 1 + others, "%d boxes", len(boxes()))
        words = " ".join(text(k) for k in kids(d))
        for s in ("IRIX hasn't been shut down.", "whatever isn't saved is lost", "System menu of its Toolchest", "Close the window anyway?"):
            need(s in words, "%r isn't in the question: %r", s, words)
        need(u32.GetWindow(d, 4) == h and not u32.IsWindowEnabled(h), "the window still takes input")        # (GW_OWNER)
        need(u32.SendMessageW(d, 0x400, None, None) & 0xffff == NO, "No isn't what Enter means")               # (DM_GETDEFID)
        return d

    def answered(d, button, h=EMU):
        click(d, button)
        gone(d)
        until("the window to take input", lambda: u32.IsWindowEnabled(h))
        time.sleep(0.05)
        return closed.value

    need(CLOSE(EMU) == 0, "no IRIX is up, and it doesn't close at once")
    up.value = quiet.value = 1
    need(CLOSE(EMU) == 0, "a test's window doesn't close at once")
    quiet.value = 0
    need(not boxes() and closed.value == 0, "a question without a reason: %r", boxes())
    d = asked()
    snap(d, "close")
    need(answered(d, NO) == 0, "it closes with No")
    threading.Thread(target=window, args=(False,), daemon=True).start()            # another pipe's window, and the control thread
    second = until("a second window", lambda: WIN[1:])[0]                          # has a dialog open over the first
    choose(INTO)
    other = until("a dialog", boxes)[0]
    need(answered(asked(second, 1), NO, second) == 0, "it closes with No")
    u32.PostMessageW(other, WM_COMMAND, CANCEL, None)
    gone(other)
    u32.PostMessageW(second, 0x10, None, None)                                     # (WM_CLOSE)
    gone(second)
    need(answered(asked(), YES) == 1, "it doesn't close with Yes")
    up.value = closed.value = 0


def t_progress():
    """a copy that takes long: Windows' progress window, its Cancel, and the menu's Stop copying"""
    d = folder("long", [])
    for n in range(300): ct.write(os.path.join(d, "file number %d" % n), bytes(20000))
    put = Link.put

    def slow(c, p, n):
        time.sleep(0.0012)
        return put(c, p, n)
    try:
        ct.CALLS[1] = ctypes.WINFUNCTYPE(U, P, P, U)(ct.guard(slow))
        ct.table[1] = ctypes.cast(ct.CALLS[1], P)
        for how in ("end", "cancel", "menu"):
            start(Irix(3000))
            drop([d])
            w = dialog("Copying into IRIX")
            time.sleep(1)
            if how == "end": snap(w, "progress")
            if how == "menu": choose(STOP)
            if how == "cancel":
                b = [k for k in kids(w) if cls(k) == "Button" and u32.GetDlgCtrlID(k) == CANCEL]
                if b: u32.PostMessageW(b[0], BM_CLICK, None, None)
                else: u32.PostMessageW(w, WM_COMMAND, CANCEL, None)
            t = time.time()
            line = logged()
            need(("copied into IRIX: 300 files" in line) == (how == "end"), "%s: the log: %r", how, line)
            need(how == "end" or time.time() - t < 2, "%s: it stopped after %.1f s", how, time.time() - t)
            until("the end of the progress window", lambda: not u32.IsWindow(w), 5)
    finally:
        ct.CALLS[1] = ctypes.WINFUNCTYPE(U, P, P, U)(ct.guard(put))
        ct.table[1] = ctypes.cast(ct.CALLS[1], P)


if os.path.isdir(BASE): ct.rmtree(BASE)
bad = 0
for t in (t_steps, t_menu, t_drop, t_place, t_nobody, t_into, t_outof, t_silent, t_setup, t_share, t_size, t_home, t_close, t_progress):
    if ONLY and t.__name__[2:] not in ONLY: continue
    t0 = time.time()
    try:
        t()
        print("%-9s ok (%.1f s)" % (t.__name__[2:], time.time() - t0))
    except Exception:
        bad += 1
        traceback.print_exc()
        print("%-9s FAILED" % t.__name__[2:])
        for w in tops():
            if w != EMU:
                print("   open: %s %r %r" % (cls(w), text(w), [text(k) for k in kids(w)][:6]))
                u32.PostMessageW(w, WM_COMMAND, CANCEL, None)
        time.sleep(0.5)
if os.path.isdir(BASE): ct.rmtree(BASE)
print("uitest: %s" % ("%d failed" % bad if bad else "good"))
sys.stdout.flush()
os._exit(1 if bad else 0)                                        # (threads of the DLL still run)
