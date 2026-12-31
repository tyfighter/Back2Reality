"""Files dropped on a place in IRIX (host/drop.asm, host/xclient.asm), tested without the emulator.

    python -I -X utf8 test/droptest.py [build\\droptest.dll] [SEED [TEST...]]      (build.ps1 -Test)

The modules are loaded as a DLL (test/droptest.asm), and this program is all that is around them: IRIX's
X server, which checks every request that comes; the programs that have windows there, the desktop
among them, with Motif's side of a drag, as libXm and SGI's programs were seen to do it on 5.3, 6.2 and
6.5 (docs/files.md "Drops"); the link, which takes and gives a few bytes at a time or many; and the clock.

  - on a folder's window, on the background, on an empty spot, on programs that don't take files, take
    others, don't answer, refuse, or stop in the middle;
  - on 6.5's desktop, whose background is a window without a name or a class;
  - names with everything that a name can have, thousands of files, and some that can't be read;
  - servers without a table of targets, with one that lacks ours or makes no sense, with several
    screens; that let nobody in, or aren't there;
  - two at once, and a person who drags something in IRIX with the mouse meanwhile: a window that has one
    drag doesn't hear of others;
  - the connection ends after every byte of a drop, either way; answers are damaged at random; there is
    no memory.

Whatever happens, the files are in IRIX, or they go to the Desktop, once and all of them, or somebody
was told there.
"""

import ctypes
import faulthandler
import os
import random
import struct
import sys
import time

HERE = os.path.dirname(os.path.abspath(__file__))
DLL = os.path.abspath(sys.argv[1]) if len(sys.argv) > 1 else os.path.join(os.path.dirname(HERE), "build", "droptest.dll")
SEED = int(sys.argv[2]) if len(sys.argv) > 2 else 1

ASKED, OPEN, DEAD = 1, 2, 3                                       # host/link.inc
SILENT, REFUSED, RESET = 1, 2, 3
BIG, NOMEM = 0x10004, 0x10003                                     # host/share.inc
ENTER, LEAVE, MOTION, SITE_ENTER, SITE_LEAVE, DROP = range(6)     # Motif's messages
MOVE, COPY = 1, 2
HWND, MUTEX = 0x1234567890, 0x7658
NOWHERE = 0xffffffff


class Bad(Exception):
    pass


def need(ok, why, *a):
    if not ok:
        raise Bad(why % a if a else why)


def pad(d):
    """d up to a whole number of words, as X's server does it: with whatever is there"""
    return d + bytes(random.choice((0, random.randint(1, 255))) for _ in range(-len(d) % 4))


def same(got, want, what, *a):
    need(got == want, "%s: %.300s, not %.300s", what % a if a else what, repr(got), repr(want))


# ── the module ──────────────────────────────────────────────────────────────────────────────────

P, U = ctypes.c_void_p, ctypes.c_uint32
lib, k32 = ctypes.WinDLL(DLL), ctypes.WinDLL("kernel32")
lib.drop_files.argtypes, lib.drop_files.restype = [P, P, ctypes.c_size_t, U], None
lib.drop_tick.argtypes, lib.drop_tick.restype = [], None
T_STATE, T_ERR, T_EOF, T_NEWS, T_SIZE = (U * 5).in_dll(lib, "g_places")
clock = ctypes.c_uint64.in_dll(lib, "g_now")
g_fail, g_blocks, g_nothread, g_nomutex, g_mutexes, g_handles, g_crooked, g_mounted = (
    U.in_dll(lib, n) for n in ("g_fail", "g_blocks", "g_nothread", "g_nomutex", "g_mutexes", "g_handles", "g_crooked", "g_mounted"))
(P * 2).in_dll(lib, "g_real")[:] = [ctypes.cast(k32.VirtualAlloc, P), ctypes.cast(k32.VirtualFree, P)]


class Link:
    """host/link.asm's side of a connection, and the rest that the modules call"""
    now = None                                                    # the run that is on: a Run
    calls = 0
    line = []                                                     # the log's line so far

    def __init__(self, port, server):
        need(port == 6000, "port %d", port)
        self.tc = ctypes.create_string_buffer(T_SIZE)
        self.at = ctypes.addressof(self.tc)
        self.server, self.down = server, bytearray()
        self.shut = self.closed = self.reset = False              # (reset: closed before the server had ended its side)
        self.sent = 0                                             # bytes that the server has been given
        self.put(T_STATE, ASKED)

    def put(self, field, v):
        struct.pack_into("<I", self.tc, field, v)

    def get(self, field):
        return struct.unpack_from("<I", self.tc, field)[0]

    def news(self):
        self.put(T_NEWS, self.get(T_NEWS) + 1)

    def dies(self, err):
        if self.get(T_STATE) != DEAD:
            self.put(T_ERR, err)
            self.put(T_STATE, DEAD)
            self.news()
            self.server.over()

    def ends(self):
        """the server closes its side"""
        if not self.get(T_EOF):
            self.put(T_EOF, 1)
            self.news()
            self.server.over()


def f_open(port):
    r = Link.now
    need(r.link is None, "a second connection")
    if r.server is None:
        return 0
    r.link = Link(port, r.server)
    r.server.link = r.link
    r.server.begin()
    return r.link.at


def f_put(c, p, n):
    x = Link.now.link
    need(x and c == x.at and not x.closed and not x.shut, "bytes for a connection that is over")
    x.server.wake()
    if x.get(T_STATE) != OPEN or x.get(T_EOF):
        return 0
    s = x.server
    if s.deaf and s.let_in or s.stall and random.random() < s.stall:
        s.later(random.randint(1, 3), x.news)                     # (there is room again)
        return 0
    n = min(n, random.randint(1, s.chunk))
    data = ctypes.string_at(p, n)
    if s.cut_up is not None and x.sent + n >= s.cut_up:
        s.take(data[:s.cut_up - x.sent])
        x.sent = s.cut_up
        s.cut_up = None
        x.dies(RESET) if random.random() < .5 else x.ends()
        return n
    x.sent += n
    s.take(data)
    return n


def f_get(c, p, n):
    x = Link.now.link
    need(x and c == x.at and not x.closed, "reading from a connection that is closed")
    n = min(n, len(x.down), random.randint(1, x.server.chunk))
    clock.value += x.server.slow
    ctypes.memmove(p, bytes(x.down[:n]), n)
    del x.down[:n]
    return n


def f_shut(c):
    x = Link.now.link
    need(x and c == x.at and not x.shut, "a connection ended twice")
    x.shut = True
    x.server.later(random.randint(0, 5) if x.server.end_ms is None else x.server.end_ms, x.ends)


def f_close(c):
    x = Link.now.link
    need(x and c == x.at and not x.closed, "a connection closed twice")
    x.closed = True
    x.reset = x.get(T_STATE) != DEAD and not x.get(T_EOF)
    x.server.over()


def f_wait(c, seen, ms):
    x = Link.now.link
    need(x and c == x.at and not x.closed, "waiting for a connection that is closed")
    need(0 < ms <= 100, "waiting for %d ms", ms)
    Link.calls += 1
    if Link.calls > 3000000:
        print("no end", flush=True)
        os._exit(3)
    if x.get(T_NEWS) == seen:
        x.server.run(clock.value + ms)
    Link.now.besides()


def f_sleep(ms):
    need(0 < ms <= 250, "asleep for %d ms", ms)
    clock.value += ms
    Link.now.besides()


def f_turn(mutex, ms):
    """B2R waits until it may drag"""
    r = Link.now
    same((mutex, ms), (None if g_nomutex.value else MUTEX, 0xffffffff), "what it waits for, and for how long")
    need(not r.held, "it has the turn already")
    clock.value += r.others
    r.besides()
    r.held, r.turns = True, r.turns + 1


def f_pass(mutex):
    r = Link.now
    need(mutex == (None if g_nomutex.value else MUTEX) and r.held, "somebody else's turn is over")
    need(not r.server.dragging or r.link.get(T_STATE) == DEAD or r.link.get(T_EOF), "its turn is over, but its drag isn't")
    r.held = False


def f_new(room):
    r = Link.now
    need(not r.stages or len(r.stages) == r.program.done, "another folder before the last one is done with")
    if len(r.stages) == r.nostage:
        return 0
    Run.folders += 1
    r.stages.append([Run.folders, 0])
    r.seen, r.used, r.out_at = 0, 0, None
    name = b".drop%d\0" % Run.folders
    ctypes.memmove(room, name, len(name))
    return Run.folders + 1000


def f_add(number, path, room):
    r = Link.now
    need(number == r.stages[-1][0] + 1000, "drop %d", number)
    path = ctypes.wstring_at(path)
    k = sum(n for _, n in r.stages)
    need(path == r.files[k][0], "file %d: %r", k, path)
    r.stages[-1][1] += 1
    clock.value += r.slow
    name = r.files[k][1]
    if isinstance(name, int):
        return name
    ctypes.memmove(room, name + b"\0", len(name) + 1)
    return 0


def f_seen(number):
    r = Link.now
    need(number == r.stages[-1][0] + 1000, "drop %d", number)
    now = clock.value
    used = r.used + sum(now >= t for t in r.beats)
    return (r.seen if now >= r.seen_at else 0) | used << 20 | (r.stages[-1][1] if r.out_at is not None and now >= r.out_at else 0) << 40


def f_copy(hwnd, paths):
    r = Link.now
    need(hwnd == HWND, "a copy for window %x", hwnd or 0)
    out, p = [], paths
    while True:
        s = ctypes.wstring_at(p)
        if not s:
            break
        out.append(s)
        p += 2 * len(s.encode("utf-16-le")) // 2 + 2
    r.copied.append(out)
    return 1


def f_tell(hwnd, text, how):
    need(hwnd == HWND and how == 0x30, "a message for window %x, of kind %x", hwnd or 0, how)
    Link.now.told.append(ctypes.wstring_at(text))
    return 1


def f_line(s):
    """a piece of the log's line; None: that is its end"""
    if s is None:
        Link.now.log.append("".join(Link.line))
        Link.line.clear()
    else:
        Link.line.append(s.decode("utf-8"))


def guard(f):
    """f as a callback: what goes wrong in it ends the connection, and is told by the test that runs"""
    def g(*a):
        r = Link.now
        try:
            return f(*a) or 0
        except Exception as e:
            t = e.__traceback__
            while t.tb_next and t.tb_next.tb_frame.f_code is not need.__code__ and t.tb_next.tb_frame.f_code is not same.__code__:
                t = t.tb_next
            r.trouble.append("%s: %s (line %d)" % (type(e).__name__, e, t.tb_lineno))
            if r.link:
                r.link.dies(RESET)
            return 0
    return g


CALLS = [ctypes.WINFUNCTYPE(*t)(guard(f)) for f, t in (
    (f_open, (P, U)), (f_put, (U, P, P, U)), (f_get, (U, P, P, U)), (f_shut, (None, P)), (f_close, (None, P)), (f_wait, (None, P, U, U)),
    (f_new, (U, P)), (f_add, (U, U, P, P)), (f_seen, (ctypes.c_uint64, U)), (f_copy, (U, P, P)), (f_tell, (U, P, P, U)), (f_line, (None, ctypes.c_char_p)),
    (f_turn, (U, P, U)), (f_pass, (U, P)), (f_sleep, (None, U)))]
(P * 15).in_dll(lib, "g_calls")[:] = [ctypes.cast(c, P) for c in CALLS]


# ── IRIX's X server ─────────────────────────────────────────────────────────────────────────────

NAMES = {1: "PRIMARY", 4: "ATOM", 19: "INTEGER", 31: "STRING", 33: "WINDOW", 39: "WM_NAME", 67: "WM_CLASS"}
BADWINDOW, BADMATCH, BADDRAWABLE = 3, 8, 9


class Window:
    """one, with what its program does with an event for it (takes)"""

    def __init__(self, server, parent, x=0, y=0, w=1, h=1, cls=None, name=None, ours=False, number=None):
        self.parent, self.x, self.y, self.w, self.h, self.ours = parent, x, y, w, h, ours
        self.kids, self.props, self.takes = [], {}, None
        self.looks = lambda: []                                   # what is to be seen in it: rectangles, each with its colour
        self.n = number or server.number(parent)
        server.windows[self.n] = self
        if parent:
            parent.kids.append(self)
        if cls:
            self.props[67] = (31, 8, b"".join(c.encode("latin-1") + b"\0" for c in cls))
        if name is not None:
            self.props[39] = (31, 8, name.encode("latin-1"))


class Server:
    """it answers what B2R asks, and nothing that isn't as the protocol has it"""
    others = True                                                 # there was a drag on one whose clock doesn't go round soon

    def __init__(self, screens=1, table=True, lists=3, chunk=1 << 20, stall=0, lag=3, size=(1280, 1024), slow=0, grain=1):
        self.chunk, self.stall, self.lag, self.slow = chunk, stall, lag, slow    # (slow: ms that Windows takes to read something)
        self.grain = grain                                        # ms by which its clock goes forward
        self.answers = "yes"                                      # "silent", "refused", "reset", "no": lets nobody in, "dumb"
        self.deaf = self.mute = False                             # once B2R is let in: takes nothing, says nothing
        self.end_ms = None                                        # ms until it ends its side when B2R has
        self.silence = 7000                                       # ms until the link gives up
        self.more_screens = 0                                     # how many it says that it has, and hasn't
        self.kinds = None                                         # the visuals of each depth (1000 or more: that's not true)
        self.vanish = False                                       # windows go as soon as B2R has heard of them
        self.sights = 10 ** 9                                     # so many pictures are to be had of windows
        self.reason = b"Client is not authorized to connect to Server"
        self.cut_up = self.cut_down = self.spoil = self.before_grab = None
        self.windows, self.owners, self.timers, self.out = {}, {}, [], []
        self.atoms = {n: a for a, n in NAMES.items()}
        bits = random.randint(18, 22)                             # (of a window's number: the rest says which program's it is)
        self.last_atom, self.counts, self.order = 68, {}, 0
        self.base, self.mask = random.randrange(200, 256) << bits, (1 << bits) - 1
        # its clock: for some it goes round soon, but not for two in a row: the second would go on where the first was
        self.round = Server.others and random.random() < .4
        self.t0 = 0xffffffff - clock.value & 0xffffffff if self.round else random.choice((12345, 0x7fffffff))
        Server.others = Server.others and not self.round
        self.roots = [Window(self, None, 0, 0, *size) for _ in range(screens)]
        self.visuals = random.randint(0, 40)
        self.link, self.life = None, None                         # ms until it closes the connection, whatever there is
        self.inp, self.seq, self.let_in, self.grabbed, self.down = b"", 0, False, False, 0
        self.asked = []                                           # the requests so far, by their numbers
        self.dragging, self.entered = False, []                   # a drag of B2R's is over a window; when each began
        self.presses = []                                         # from when to when a button of the mouse is down
        self.times = [None]                                       # the last drag's last time: Motif knows a drag by its time, so
                                                                  #   no two may have the same
        self.drag = None
        if table:
            self.drag = Window(self, self.roots[0], -100, -100, 10, 10)
            self.roots[0].props[self.atom("_MOTIF_DRAG_WINDOW")] = (33, 32, struct.pack(">I", self.drag.n))
            t = [[self.atom("A%d" % k) for k in range(random.randint(0, 4))] for _ in range(lists)]
            self.set_table(t + [[self.atom("_SGI_ICON")]])

    # its own things
    def number(self, beside=None):
        """for a window of that one's program; or of a new one, if that is the screen"""
        own = (beside.n & ~self.mask if beside and beside.parent else (len(self.counts) + 1) * (self.mask + 1))
        self.counts[own] = self.counts.get(own, 0) + 1
        need(own < self.base and self.counts[own] <= self.mask, "this test's windows")
        return own | self.counts[own]

    def atom(self, name):
        if name not in self.atoms:
            self.last_atom += random.randint(1, 9)
            self.atoms[name] = self.last_atom
        return self.atoms[name]

    def time(self):
        return (clock.value // self.grain * self.grain + self.t0) & 0xffffffff

    def set_table(self, lists, order=b"B"):
        b = b"".join(struct.pack(">H%dI" % len(t), len(t), *t) for t in lists)
        a = self.atom("_MOTIF_DRAG_TARGETS")
        self.drag.props[a] = (a, 8, struct.pack(">cBHI", order, 0, len(lists), 8 + len(b)) + b)

    def table(self):
        d = self.drag.props[self.atom("_MOTIF_DRAG_TARGETS")][2]
        order, version, n, size = struct.unpack(">cBHI", d[:8])
        same((order, version, size), (b"B", 0, len(d)), "the table's head")
        out, p = [], 8
        for _ in range(n):
            k = struct.unpack(">H", d[p:p + 2])[0]
            out.append(list(struct.unpack(">%dI" % k, d[p + 2:p + 2 + 4 * k])))
            p += 2 + 4 * k
        same(p, len(d), "the table's end")
        return out

    # time
    def later(self, ms, f):
        self.order += 1
        self.timers.append((clock.value + ms, self.order, f))

    def begin(self):
        ms = random.randint(0, self.lag)
        if self.life:
            self.later(self.life, self.link.ends)
        if self.answers == "silent":
            self.later(self.silence, lambda: self.link.dies(SILENT))
        elif self.answers in ("refused", "reset"):
            self.later(ms, lambda: self.link.dies(REFUSED if self.answers == "refused" else RESET))
        else:
            self.later(ms, lambda: (self.link.put(T_STATE, OPEN), self.link.news()))

    def run(self, until):
        """what happens up to then, or up to the first that B2R hears of"""
        x, seen = self.link, self.link.get(T_NEWS)
        while x.get(T_NEWS) == seen:
            due = min([t for t, _, _ in self.timers] + [t for t, _ in self.out[:1]] + [until])
            clock.value = max(clock.value, due)
            if self.out and self.out[0][0] <= clock.value:
                data = b""
                while self.out and self.out[0][0] <= clock.value:
                    data += self.out.pop(0)[1]
                if self.cut_down is not None and self.down + len(data) >= self.cut_down:
                    x.down += data[:self.cut_down - self.down]
                    self.cut_down = None
                    x.dies(RESET) if random.random() < .5 else x.ends()
                    return
                self.down += len(data)
                x.down += data
                x.news()
                return
            t = [t for t in self.timers if t[0] <= clock.value]
            if t:
                t = min(t, key=lambda e: e[:2])
                self.timers.remove(t)
                t[2]()
            elif clock.value >= until:
                return

    def wake(self):
        """what should have happened by now, while B2R slept"""
        while True:
            t = min((t for t in self.timers if t[0] <= clock.value), key=lambda e: e[:2], default=None)
            if not t:
                return
            self.timers.remove(t)
            t[2]()

    def send(self, data, ms=None):
        if self.mute and self.let_in:
            return
        if self.spoil and self.let_in:
            data = self.spoil(data)
        t = clock.value + (random.randint(0, self.lag) if ms is None else ms)
        self.out.append((max(t, self.out[-1][0] if self.out else 0), data))

    def over(self):
        """B2R is gone: so is all of its"""
        for n in [n for n, w in self.windows.items() if w.ours]:
            self.destroy(n)
        self.out, self.grabbed = [], False

    def destroy(self, n):
        w = self.windows.pop(n)
        w.parent.kids.remove(w)
        for a in [a for a, (o, _) in self.owners.items() if o == n]:
            del self.owners[a]

    # what comes
    def take(self, data):
        self.inp += data
        while self.link.get(T_STATE) == OPEN:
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
            need(1 <= n <= 4096, "a request of %d words", n)
            if len(self.inp) < 4 * n:
                return
            d, self.inp = self.inp[4:4 * n], self.inp[4 * n:]
            self.seq += 1
            self.asked.append(op)
            f = getattr(self, "r%d" % op, None)
            need(f, "request %d", op)
            f(b, d)

    def greet(self):
        if self.answers == "dumb":
            return
        if self.answers == "no":
            r = self.reason
            self.send(struct.pack(">BBHHH", 0, len(r), 11, 0, (len(r) + 3) // 4) + pad(r))
            self.later(20, self.link.ends)
            return
        vendor = b"Silicon Graphics Inc."[:random.randint(0, 21)]
        d = struct.pack(">IIIIHHBBBBBBBB4x", 5300, self.base, self.mask, 256, len(vendor), 65535, len(self.roots) + self.more_screens, 3, 1, 1, 32, 32, 8, 255)
        d += pad(vendor) + bytes(range(24))
        for r in self.roots:
            kinds = self.kinds or [random.randint(0, self.visuals) for _ in range(random.randint(0, 6))]
            d += struct.pack(">IIIIIHHHHHHIBBBB", r.n, 33, 0, 1, 0, r.w, r.h, 300, 300, 1, 1, 34, 0, 0, 8, len(kinds))
            d += b"".join(struct.pack(">BxH4x", 8, n) + bytes(24 * n if n < 1000 else 0) for n in kinds)
        self.send(struct.pack(">BxHHH", 1, 11, 0, len(d) // 4) + d)
        self.let_in = True

    def reply(self, b, body, more=b""):
        need(len(body) <= 24 and not len(more) % 4, "this test's answer")
        self.send(struct.pack(">BBHI", 1, b, self.seq & 0xffff, len(more) // 4) + body.ljust(24, b"\0") + more)

    def error(self, code, value, op):
        self.send(struct.pack(">BBHIHB", 0, code, self.seq & 0xffff, value, 0, op).ljust(32, b"\0"))

    def event(self, kind, body):
        """to B2R"""
        self.send(struct.pack(">BxH", kind, self.seq & 0xffff) + body.ljust(28, b"\0"))

    def r1(self, depth, d):                                       # CreateWindow
        w, parent, x, y, wide, high, border, cls, visual, mask, over, events = struct.unpack(">IIhhHHHHIIII", d)
        need(w & ~self.mask == self.base and w not in self.windows, "a window numbered %x", w)
        same((self.windows[parent] in self.roots, wide, high, border, cls, visual, mask, over, events, depth), (True, 1, 1, 0, 2, 0, 0xa00, 1, 1 << 22, 0), "the window")
        need(x < 0 and y < 0, "the window is at %d,%d", x, y)
        Window(self, self.windows[parent], x, y, 1, 1, ours=True, number=w)

    def r14(self, b, d):                                          # GetGeometry
        w = struct.unpack(">I", d)[0]
        if w not in self.windows:
            return self.error(BADDRAWABLE, w, 14)
        w = self.windows[w]
        r = w
        while r.parent:
            r = r.parent
        self.reply(8, struct.pack(">IhhHHH", r.n, w.x, w.y, w.w, w.h, 0))

    def r15(self, b, d):                                          # QueryTree
        w = struct.unpack(">I", d)[0]
        need(self.windows.get(w) in self.roots, "what is in window %x", w)
        kids = [k.n for k in self.windows[w].kids]
        self.reply(0, struct.pack(">IIH", w, 0, len(kids)), struct.pack(">%dI" % len(kids), *kids))

    def r16(self, only, d):                                       # InternAtom
        n, pad = struct.unpack(">HH", d[:4])
        same((only, pad, len(d), d[4 + n:]), (0, 0, 4 + (n + 3 & ~3), bytes(-n % 4)), "InternAtom")
        need(0 < n and all(32 < c < 127 for c in d[4:4 + n]), "an atom %r", d[4:4 + n])
        self.reply(0, struct.pack(">I", self.atom(d[4:4 + n].decode())))

    def r18(self, mode, d):                                       # ChangeProperty
        w, prop, typ, fmt, n = struct.unpack(">IIIB3xI", d[:20])
        v = d[20:]
        size = n * fmt // 8
        need(fmt in (8, 16, 32) and len(v) == (size + 3 & ~3) and not any(v[size:]), "ChangeProperty: %d of %d bits, %d bytes", n, fmt, len(v))
        need(prop in self.atoms.values() and typ in self.atoms.values(), "atoms %d, %d", prop, typ)
        if w not in self.windows:
            return self.error(BADWINDOW, w, 18)
        w, v = self.windows[w], v[:size]
        if mode:
            same(mode, 2, "ChangeProperty's mode")
            old = w.props[prop]
            same((typ, fmt), old[:2], "more of another type")
            v = old[2] + v
        w.props[prop] = (typ, fmt, v)
        if w.ours:
            self.event(28, struct.pack(">IIIB", w.n, prop, self.time(), 0))

    def r20(self, delete, d):                                     # GetProperty
        w, prop, typ, start, n = struct.unpack(">IIIII", d)
        same((delete, typ, start), (0, 0, 0), "GetProperty")
        need(w and prop in self.atoms.values(), "window %x, atom %d", w, prop)
        if w not in self.windows:
            return self.error(BADWINDOW, w, 20)
        p = self.windows[w].props.get(prop)
        if p is None:
            return self.reply(0, bytes(12))
        v = p[2][:4 * n]
        self.reply(p[1], struct.pack(">III", p[0], len(p[2]) - len(v), len(v) * 8 // p[1]), pad(v))

    def r22(self, b, d):                                          # SetSelectionOwner
        w, sel, t = struct.unpack(">III", d)
        need(sel in self.atoms.values() and (w == 0 or self.windows[w].ours), "an owner %x", w)
        t = t or self.time()
        need((self.time() - t & 0xffffffff) < 1 << 31, "the time %d is still to come", t)
        self.owners.pop(sel, None)
        if w:
            self.owners[sel] = w, t

    def pressed(self, ago=0):
        return any(a <= clock.value - ago and clock.value < b for a, b in self.presses)

    def r25(self, up, d):                                         # SendEvent
        w, mask = struct.unpack(">II", d[:8])
        same((up, mask, len(d)), (0, 0, 40), "SendEvent")
        if d[8] == 33:                                            # (a drag, from its first message to its last, only if it
            need(Link.now.held, "message %d, though it isn't its turn", d[20])     # is B2R's turn, and with no button down)
            need(not self.pressed({ENTER: 5 * self.lag, DROP: self.lag}.get(d[20], 1 << 40) + 1), "message %d while somebody drags something", d[20])
            self.dragging = d[20] in (ENTER, MOTION)
            if d[20] == ENTER:                                    # (with the time that it is, or a little later)
                self.entered.append(clock.value)
                Server.others = Server.others or not self.round
                late = self.time() - struct.unpack(">I", d[24:28])[0] + 100 & 0xffffffff
                need(late <= 100 + 8 * self.lag + self.grain or self.stall or self.slow, "a drag at another time: %d ms ago", late - 100)
        elif d[20:24] != struct.pack(">I", self.atom("_SGI_ICON_DRAG")) and d[28:32] != struct.pack(">I", self.atom("T0")):
            need(not Link.now.held, "the files are asked for, and nobody else can drag")
        if w not in self.windows:
            return self.error(BADWINDOW, w, 25)
        w = self.windows[w]
        need(w.takes, "an event for a window that wants none")
        w.takes(w, d[8:])

    def r36(self, b, d):                                          # GrabServer
        need(not self.grabbed, "grabbed twice")
        self.grabbed = True
        if self.before_grab:                                      # (another program was faster)
            self.before_grab()

    def r37(self, b, d):
        need(self.grabbed, "not grabbed")
        self.grabbed = False

    def r38(self, b, d):                                          # QueryPointer
        w = struct.unpack(">I", d)[0]
        need(self.windows[w] in self.roots, "the pointer in window %x", w)
        self.reply(random.randrange(2), struct.pack(">IIhhhhH", w, 0, -1, -1, -1, -1, random.randrange(256) | (256 << random.randrange(5)) * self.pressed()))

    def spot(self, w):
        """its screen, and where it is on that"""
        x = y = 0
        while w.parent:
            x, y, w = x + w.x, y + w.y, w.parent
        return w, x, y

    def r40(self, b, d):                                          # TranslateCoordinates
        src, dst, x, y = struct.unpack(">IIhh", d)
        for n in (src, dst):
            if n not in self.windows:
                return self.error(BADWINDOW, n, 40)
        w = self.windows[dst]
        (r1, x1, y1), (r2, x2, y2) = self.spot(self.windows[src]), self.spot(w)
        if r1 is not r2:
            return self.reply(0, bytes(8))
        x, y = x + x1 - x2, y + y1 - y2
        child = next((k.n for k in reversed(w.kids) if k.x <= x < k.x + k.w and k.y <= y < k.y + k.h), 0)
        self.reply(1, struct.pack(">Ihh", child, x, y))
        if child and self.vanish:
            self.destroy(child)

    def r73(self, how, d):                                        # GetImage
        n, x, y, w, h, planes = struct.unpack(">IhhHHI", d)
        same((how, planes), (2, 0xffffffff), "GetImage")
        if n not in self.windows:
            return self.error(BADDRAWABLE, n, 73)
        win = self.windows[n]
        root, ax, ay = self.spot(win)
        need(0 <= x and 0 <= y and 0 < w <= 1280 and 0 < h <= 60 and x + w <= win.w and y + h <= win.h, "a picture of %d,%d %d x %d of %d x %d", x, y, w, h, win.w, win.h)
        self.sights -= 1
        if self.sights < 0 or ax + x < 0 or ay + y < 0 or ax + x + w > root.w or ay + y + h > root.h:
            return self.error(BADMATCH, n, 73)
        wide = w + 3 & ~3
        data = bytearray(wide * h)
        for left, top, across, down, colour in win.looks():
            left, right = max(left - x, 0), min(left - x + across, w)
            for k in range(max(top - y, 0), min(top - y + down, h)) if left < right else ():
                data[k * wide + left:k * wide + right] = bytes([colour]) * (right - left)
        self.reply(8, struct.pack(">I", 34), bytes(data))

    # what programs do in it
    def mail(self, to, body):
        """a ClientMessage, as a program sends it to one of B2R's windows"""
        if to in self.windows:
            self.send(body)

    def convert(self, window, sel, target, prop, t):
        """ConvertSelection, asked by a program for that window of its"""
        owner = self.owners.get(sel)
        if owner:
            self.event(30, struct.pack(">IIIIII", t, owner[0], window.n, sel, target, prop))
        else:
            e = struct.pack(">BxHIIIII", 31, 0, t, window.n, sel, target, 0).ljust(32, b"\0")
            self.later(1, lambda: window.takes(window, e))


# ── programs in IRIX ────────────────────────────────────────────────────────────────────────────

def fields(rec):
    """a record of _SGI_ICON's, as libdesktopIcon's extractField reads it"""
    out, p = {}, 0
    while p < len(rec):
        k = rec.index(b":", p)
        key, p = rec[p:k], k + 1
        v = b""
        if rec[p:p + 1] == b'"' and rec[p + 1:p + 2] != b'"':
            p += 1
            while True:
                need(p < len(rec), "no end of %r", rec)
                if rec[p:p + 1] == b'"':
                    if rec[p + 1:p + 2] != b'"':
                        break
                    p += 1
                v, p = v + rec[p:p + 1], p + 1
            p += 1
        else:
            while p < len(rec) and rec[p] not in b" \t\n":
                v, p = v + rec[p:p + 1], p + 1
        out[key] = v
        while p < len(rec) and rec[p] in b" \t\n":
            p += 1
    return out


class Icon:
    """one in a folder's window: where it is there, if that isn't scrolled; takes: what may be dropped on it: "":
    nothing, so that it goes to the window's folder; "all": a folder, or a program; "some": a program that
    is particular"""

    def __init__(self, name, x, y, takes="", w=74, colour=None):
        self.name, self.x, self.y, self.takes, self.w, self.h = name, x, y, takes, w, 46
        self.colour = (2 if takes else 3) if colour is None else colour
        self.row = False

    def looks(self, lit):
        """its picture, which is blue if it is lit, and its name"""
        c = 4 if lit else self.colour
        if self.row:
            return (self.x + 2, self.y + 1, 16, 18, c), (self.x + 22, self.y + 3, 7 * len(self.name), 14, 1)
        return (self.x + self.w // 2 - 17, self.y, 34, 30, c), (self.x, self.y + 32, self.w, 14, 1)


class Program:
    """One with a window that takes drags.  What it does with one:
      site: its answers to DRAG_MOTION: (after how many ms, kind, status: 0, 1, 2 or 3)
      ask:  how it asks for the files: "several" (as Motif does), "one", "old", "odd", "hasty"; "": never;
            "end": it doesn't, but has its last word
      look: after how many ms it looks for them; None: there is no /host
      use:  how many it reads
      took: how many ms it needs; end: its last word; after: how many ms after the drop it asks
      busy: for how many ms it doesn't look at what comes, from the next drag on
      dies: after how many ms of those its window goes, and it with that
      out:  what it moves, it takes out of /host so many ms after its last word; None: it doesn't
      beats: and then it begins with another file every so many ms, so many times
      then: {1: (ms, what happens so long after the last word for the first portion), ...}
      order: the first byte of its words
      clock: its words have the time that it is, and not that of what they answer
      turns: {1: what is different with the second drag ...}
    And what is in its window, if that is a folder's, or the background:
      icons: some Icons; folders: the names of what is dropped that are folders; scroll: how far; rows: it shows
      a list, and sorts that; types: when it asks what is dragged there: "in", "dropped", "never"; hover: like
      site, for a drag that only looks where they would go: at the corner, and at the place
      beside: what else is to be seen there, a function: rectangles with their colours, as Icon.looks
      deaf: it doesn't answer while somebody drags something with the mouse
      skips: what it doesn't answer: (the drag, the DRAG_MOTION in it), from 1 on
      new:  it is 6.5's.  That asks the drag itself what is dragged, with the first DRAG_MOTION, and looks for the
      icon from the second on; what is to be copied onto its background becomes a file there; and it keeps the
      icon from drag to drag: kept: the one of the drag before
    """
    names = {}

    def __init__(self, run, win, site=((2, MOTION, 3),), ask="several", look=1, use=None, took=5, end="XmTRANSFER_SUCCESS", after=1, order="B", proxy=False, style=5, op=None, dies=None,
                 out=0, beats=(0, 0), then={}, turns={}, clock=False, icons=(), folders=(), scroll=(0, 0), rows=False, types="in", hover=None,
                 deaf=True, busy=0, beside=lambda: [], skips=(), panel=None, new=False, kept=None):
        self.run, self.s, self.win, self.site, self.ask, self.look = run, run.server, win, site, ask, look
        self.out, self.beats, self.then, self.clock = out, beats, then, clock
        self.use, self.took, self.end, self.after, self.order, self.op, self.dies, self.turns = use, took, end, after, order, op, dies, dict(turns)
        self.panel, self.icons, self.folders, self.scroll, self.rows, self.types = panel or win.kids[0], list(icons), folders, scroll, rows, types
        self.known = self.lit = None                              # the types of what is dragged; the icon under it, if that is lit
        self.went = []                                            # where each portion went: the window's title, the icon's name,
        self.at = []                                              #   and where in the window it was dropped
        self.hover, self.probed = hover, None                     # (the places that the last drag was at that only looked)
        self.deaf, self.busy, self.skips, self.drags = deaf, busy, skips, 0                       # (how many drags there have been)
        self.inside = False                                       # (Motif draws a frame round what a drag is over)
        w, h = self.panel.w, self.panel.h
        self.panel.looks = lambda: [(x - scroll[0], y - scroll[1], w, h, c) for i in self.icons for x, y, w, h, c in i.looks(i is self.lit)] + [
            (0, 0, w, 2, 9), (0, h - 2, w, 2, 9), (0, 0, 2, h, 9), (w - 2, 0, 2, h, 9)] * self.inside + beside()
        self.ground = win.props.get(67, (0, 0, b""))[2][:13] == b"FmBackground\0" or new and run.ground
        self.new, self.told = new, None                           # (told: the icon that it was last told of)
        self.kept = next((i for i in self.icons if i.name == kept), None)
        self.sort()
        s = self.s
        self.helper = Window(s, s.roots[0], -50, -50, 1, 1)       # (who asks for the selection)
        self.mail = Window(s, s.roots[0], -50, -50, 1, 1) if proxy else win
        a = s.atom("_MOTIF_DRAG_RECEIVER_INFO")
        win.props[a] = (a, 8, struct.pack("<>"[order == "B"] + "cBBxIHxxI", order.encode(), 0, style, self.mail.n if proxy else 0, 0, 16))
        self.mail.takes = self.helper.takes = lambda w, e: self.step(e)
        self.heard, self.files, self.places, self.said, self.done = [], None, [], None, 0
        self.queue, self.waits = [], False
        self.gen = self.play()
        self.go(None)

    def go(self, v):
        """on with it: until it waits for something again"""
        while True:
            try:
                ms = self.gen.send(v)
            except StopIteration:
                self.waits = None
                return
            if ms is None:
                if not self.queue:
                    self.waits = True
                    return
                v = self.queue.pop(0)
            else:
                self.waits = False
                self.s.later(ms, lambda: self.go(None))
                return

    def step(self, e):
        need(self.waits is not None, "an event after the end: %r", e)
        if self.waits:
            self.waits = False
            self.go(e)
        else:
            self.queue.append(e)

    def message(self, e, *kinds):
        """one of Motif's, as it has to be"""
        s = self.s
        head, typ = struct.unpack(">BBHI", e[:8]), struct.unpack(">I", e[8:12])[0]
        same((head, typ), ((33, 8, 0, self.win.n), s.atom("_MOTIF_DRAG_AND_DROP_MESSAGE")), "a message")
        kind, order, flags, t = struct.unpack(">BcHI", e[12:20])
        need(kind in kinds and order == b"B", "message %d, not %r", kind, kinds)
        self.heard.append(kind)
        return kind, flags, t, e[20:]

    def answer(self, src, kind, status, op, t):
        m = "<>"[self.order == "B"]
        flags = op | status << 4 | op << 8
        self.s.mail(src, struct.pack(">BBHII", 33 | 128, 8, 0, src, self.s.atom("_MOTIF_DRAG_AND_DROP_MESSAGE"))
                    + struct.pack(m + "BcHI12x", kind | 128, self.order.encode(), flags, self.s.time() if self.clock else t))

    # a folder's window
    def sort(self):
        for k, i in enumerate(sorted(self.icons, key=lambda i: i.name) if self.rows else ()):
            i.x, i.y, i.w, i.h, i.row = 0, 20 * k, 500, 20, True

    def title(self, words=None, state=1):
        """what it is called; or it is called something else from now on, and the window manager has done that
        with it: 0: put it away, 1: shown it, 3: made an icon of it"""
        p, a = self.win.props, self.s.atom("WM_STATE")
        if words:
            p[39] = (31, 8, words.encode("latin-1"))
            p[a] = (a, 32, struct.pack(">II", state, 0))
        return p[39][2].decode("latin-1") if 39 in p and (a not in p or p[a][2][:4] != bytes(4)) else None

    def view(self, x, y):
        """IconPanel::findView: the icon there"""
        _, px, py = self.s.spot(self.panel)
        x, y = x - px + self.scroll[0], y - py + self.scroll[1]
        return next((i for i in self.icons if i.x < x < i.x + i.w and i.y < y < i.y + i.h), None)

    def over(self, x, y):
        """IconPanel::dropHighlightView, for the icon there"""
        i = self.view(x, y)
        if i is not self.lit:
            self.lit = i if i and (self.known is None or i.takes == "all") else None

    def enters(self):
        """6.5's ImdDragManager::dropSiteEnter"""
        self.known = None
        if self.kept:
            self.lit = self.told = self.kept

    def moves(self, x, y):
        """... and its dragMotion, for the icon there"""
        i = self.view(x, y)
        if i and i is self.told:
            return
        self.told, self.lit = i, None
        self.kept = self.lit = i if i and self.known and i.takes == "all" else None

    def where(self, x, y):
        """... where that goes which is dropped there"""
        i = self.kept if self.new else self.view(x, y)
        return self.title(), i.name if i and i.takes else None

    def types_come(self, e):
        """what B2R says of the types (or nobody)"""
        sel, target, prop = struct.unpack(">III", e[12:24])
        if self.new:
            a, p = self.s.atom, self.helper.props
            same((target, prop), (a("MULTIPLE"), a("T0")), "a selection's answer")
            same(p.pop(prop), (a("T0"), 32, struct.pack(">4I", a("_SGI_FILETYPE"), 0, a("_SGI_ICON_TYPE"), a("T2"))), "the pairs")
            same(p.pop(a("T2")), (a("_SGI_ICON_TYPE"), 8, b"File:File\0"), "the types")
            self.known = b"File:File"
            return
        same((sel, target), (self.s.atom("_SGI_ICON_DRAG"), self.s.atom("_SGI_ICON_TYPE")), "a selection's answer")
        self.known = None
        if prop:
            same(self.helper.props.pop(prop), (target, 8, b"File:File\0"), "the types")
            self.known = b"File:File"

    def event(self):
        """what comes next, but for the types, which can come at any time (a generator)"""
        a = self.s.atom
        while True:
            e = yield
            if e[0] & 127 != 31 or e[12:16] != struct.pack(">I", a("_SGI_ICON_DRAG")) and not (self.new and e[20:24] == struct.pack(">I", a("T0"))):
                return e
            self.types_come(e)

    def get(self, target, prop, src, icc, t):
        """a target of the selection's: whether there is one (a generator)"""
        s = self.s
        s.convert(self.helper, icc, target, prop, t)
        e = yield from self.event()
        kind, zero, when, who, sel, tg, p = struct.unpack(">BxHIIIII", e[:24])
        same((kind, when, who, sel, tg), (31, t, self.helper.n, icc, target), "a selection's answer")
        need(p in (0, prop or target), "property %d", p)
        return p

    def play(self):
        e = yield
        while True:
            for k, v in self.turns.pop(self.done, {}).items():
                setattr(self, k, v)
            e = yield from self.drag(e)

    def drag(self, e):
        """one, from its first message, e, to the last word; or to the next one's first message, if nothing is dropped"""
        s = self.s
        if self.busy:
            ms, self.busy = self.busy, 0
            yield ms
        kind, flags, t, rest = self.message(e, ENTER)
        began = s.entered[self.drags]                             # (which may be long ago)
        self.drags += 1
        same((flags, rest[8:]), (0, bytes(4)), "TOP_LEVEL_ENTER")
        need(s.times[0] is None or (t - s.times[0] - 1 & 0xffffffff) < 1 << 31, "a drag at %d, after one at %s", t, s.times[0])
        src, icc = struct.unpack(">II", rest[:8])
        need(s.windows[src].ours, "it comes from window %x", src)
        typ, fmt, info = s.windows[src].props[icc]
        same((typ, fmt, len(info)), (s.atom("_MOTIF_DRAG_INITIATOR_INFO"), 8, 8), "the source's property")
        order, version, index, sel = struct.unpack(">cBHI", info)
        same((order, version, sel), (b"B", 0, icc), "what it says")
        same(s.table()[index], [s.atom("_SGI_ICON")], "list %d", index)
        need(s.owners[icc][0] == src and (t - s.owners[icc][1] & 0xffffffff) < 1 << 31, "the selection's owner: %r", s.owners[icc])
        name = next(n for n, a in s.atoms.items() if a == icc)
        need(name.startswith("_B2R_DROP_"), "the selection %s", name)
        same(Program.names.setdefault(name, s.base), s.base, "the connection that has %s", name)

        self.known = self.lit = None
        status, t2, spots, told = 0, t - 1, [], None
        look = not self.run.stages                                # (it is only to see where they all go)
        several = len(self.run.files) > self.run.portion
        places = [self.run.spot, (0, 0)][:1 + several]            # at the pointer, or in the corner, if there are more to come
        if self.ground and self.new and not several:              # (it takes one portion anywhere)
            look = False
        elif self.ground:                                         # (or far away, to see whether there is an icon that takes them)
            several, h = True, self.panel.h
            places = [self.run.spot, (0, h - 1 if 2 * self.run.spot[1] < h else 0)][:1 + look]
        need(look or self.run.can(), "a drag, with nothing to drop")
        while True:
            e = yield from self.event()
            if e[12] != MOTION:
                break
            before, (kind, flags, t2, rest) = t2, self.message(e, MOTION)
            need(0 < (t2 - before & 0xffffffff) < 1 << 31, "DRAG_MOTION at %d after %d", t2, before)
            op = flags & 15
            same((flags >> 4 & 15, flags >> 8, rest[4:]), (3, op, bytes(8)), "DRAG_MOTION")
            need(op in (MOVE, COPY) and self.op in (None, op), "operation %d", op)
            same(op, MOVE if several or not (self.ground and self.new) else COPY, "what 6.5's background is offered") if self.new else None
            x, y = struct.unpack(">hh", rest[:4])
            _, px, py = s.spot(self.panel)
            need(op == MOVE and several or not look, "a look where there is no need for one")
            need((x - px, y - py) in places[:1 + (op == MOVE)], "the drag is at %d,%d, with the window at %d,%d", x, y, px, py)
            if self.new:
                told = None                                       # (the second one is to be answered, too)
                if not spots:
                    self.helper.props[s.atom("T0")] = (s.atom("T0"), 32, struct.pack(">4I", s.atom("_SGI_FILETYPE"), s.atom("T1"), s.atom("_SGI_ICON_TYPE"), s.atom("T2")))
                    s.convert(self.helper, icc, s.atom("MULTIPLE"), s.atom("T0"), t2)
                need(bool(spots) == bool(self.known), "the types are known at motion %d: %r", len(spots), self.known)
            elif not spots and op == MOVE and self.types == "in":
                s.convert(self.helper, s.atom("_SGI_ICON_DRAG"), s.atom("_SGI_ICON_TYPE"), s.atom("T%d" % self.drags), t2)
            yield 2
            self.inside = True
            if not self.new:
                self.over(x, y)
            elif spots:
                self.moves(x, y)
            else:
                self.enters()
            spots.append((x, y))
            for ms, kind, status in () if (self.drags, len(spots)) in self.skips else self.hover[len(spots) % 2 - 1] if self.hover and look else self.site:
                yield ms
                if not self.deaf or not s.pressed():
                    self.answer(src, kind, status, COPY, t2)
                    if status and told is None:
                        told = clock.value
        self.lit = self.told = None
        self.inside = False
        kind, flags2, t3, rest = self.message(e, LEAVE)           # (always, also before it is dropped)
        same((flags2, rest), (0, struct.pack(">I", src) + bytes(8)), "TOP_LEVEL_LEAVE")
        need(spots and (t3 - t2 & 0xffffffff) < 1 << 31, "TOP_LEVEL_LEAVE at %d after %d", t3, t2)
        s.times[0] = t3
        e = yield from self.event()
        if e[12] == ENTER:
            if look:
                self.probed = spots
            else:
                need(told is None or told - began > 3000 - 5 * s.lag or any(a <= told + 2 * s.lag and told < b for a, b in s.presses), "another drag, after an answer")
            return e
        kind, flags2, t3, rest = self.message(e, DROP)
        s.times[0] = t3
        need(status == 3, "dropped where nothing takes it")
        same(spots, spots[:1] * (1 + self.new), "the places that it was at before it was dropped")
        same((flags2, rest), (flags, struct.pack(">hhII", *spots[0], icc, src)), "DROP_START")
        self.went.append(self.where(*spots[0]))
        need(not self.ground or self.went[-1][1] or self.new and op == COPY, "dropped on the background itself, which makes only references of them")
        self.at.append((x - px, y - py))
        yield 1
        self.answer(src, DROP, 3, op, t3)
        if self.types == "dropped":
            s.convert(self.helper, s.atom("_SGI_ICON_DRAG"), s.atom("_SGI_ICON_TYPE"), s.atom("T%d" % self.drags), t2)
            self.types_come((yield))
        if not self.ask:
            yield
        yield self.after
        if self.ask == "end":
            p = s.atom("P")
            same((yield from self.get(s.atom(self.end), p, src, icc, t3)), p, "the answer to its last word")
            yield
        icon, r = s.atom("_SGI_ICON"), self.run
        props = self.helper.props
        if self.ask == "several":
            p0, p1 = s.atom("_XT_SELECTION_0"), s.atom("_XT_SELECTION_1")
            props[p0] = (p0, 32, struct.pack(">II", icon, p1))
            need((yield from self.get(s.atom("MULTIPLE"), p0, src, icc, t3)) == p0, "MULTIPLE is refused")
            same(props[p0], (p0, 32, struct.pack(">II", icon, p1)), "the pairs")
            value = props[p1]
        elif self.ask == "odd":
            # what there isn't, alone and with others; another selection; a property that isn't there
            p0, p1, p2 = s.atom("P0"), s.atom("P1"), s.atom("P2")
            same((yield from self.get(s.atom("_SAVE"), p1, src, icc, t3)), 0, "a target that there isn't")
            same((yield from self.get(s.atom("MULTIPLE"), p0, src, icc, t3)), 0, "MULTIPLE without its property")
            props[p0] = (p0, 8, struct.pack(">II", icon, p1))
            same((yield from self.get(s.atom("MULTIPLE"), p0, src, icc, t3)), 0, "MULTIPLE with bytes in its property")
            other = s.atom("PRIMARY")
            s.owners[other] = src, t
            same((yield from self.get(icon, p1, src, other, t3)), 0, "another selection")
            props[p0] = (4, 32, struct.pack(">IIIIIII", s.atom("TARGETS"), p1, icon, p2, s.atom("STRING"), p1, icon))
            need((yield from self.get(s.atom("MULTIPLE"), p0, src, icc, t3)) == p0, "MULTIPLE is refused")
            same(props[p0], (4, 32, struct.pack(">IIIIII", s.atom("TARGETS"), 0, icon, p2, s.atom("STRING"), 0)), "the pairs")
            value = props[p2]
        elif self.ask == "hasty":
            # four questions at once, and the answers come in their order
            p = [s.atom("P%d" % k) for k in range(4)]
            props[p[0]] = (4, 32, struct.pack(">II", icon, p[1]))
            asked = [(s.atom("MULTIPLE"), p[0]), (s.atom("TARGETS"), p[2]), (icon, p[3]), (s.atom("TEXT"), p[2])]
            for target, prop in asked:
                s.convert(self.helper, icc, target, prop, t3)
            got = []
            for _ in asked:
                got.append(struct.unpack(">BxHIIIII", (yield)[:24])[5:])
            same(got, [(target, prop if prop != p[2] else 0) for target, prop in asked], "the answers")
            same(props[p[1]], props[p[3]], "the files")
            value = props[p[3]]
        else:
            p1 = 0 if self.ask == "old" else s.atom("P")
            need((yield from self.get(icon, p1, src, icc, t3)) == (p1 or icon), "the files are refused")
            value = props[p1 or icon]
        same(value[:2], (icon, 8), "the value")
        need(value[2][-1:] == b"\0", "the value's end")
        files = []
        for rec in value[2][:-1].split(b"\0"):
            f = fields(rec)
            same((sorted(f), f[b"Category"]), ([b"Category", b"Name", b"ViewX", b"ViewY"], b"File"), "%r", rec)
            name = f[b"Name"]
            same(b':"' in rec, any(c == 34 or not 32 < c < 127 for c in name), "quotes in %r", rec)
            files.append(name)
            _, px, py = s.spot(self.panel)
            x, y = int(f[b"ViewX"]) + spots[0][0] - px, int(f[b"ViewY"]) + spots[0][1] - py
            self.places.append((x - r.spot[0], y - r.spot[1]))    # (from where the pointer was)
            if self.went[-1][1] is None:
                name = name.split(b"/")[-1].decode("latin-1")
                self.icons.append(Icon(name, x + self.scroll[0], y + self.scroll[1], "all" if name in self.folders else ""))
        if r.folder and not self.new:
            path = min(len(self.title() or ""), 1023)             # (IRIX has no longer ones)
            need(sum(path + 1 + len(f.split(b"/")[-1]) + 1 for f in files) < 10000, "the desktop crashes at the next click, with %d files selected", len(files))
        need(self.new or sum(len(f.split(b"/")[-1]) + 67 for f in files) < 57344, "the desktop waits for fam, with %d files", len(files))
        need(len(files) <= 7000, "%d files at once", len(files))
        self.sort()
        self.files = (self.files or []) + files
        if self.look is not None:
            r.seen, r.seen_at = len(files), clock.value + self.look
        if self.use is None:
            r.used = len(files) if self.look is not None and self.end == "XmTRANSFER_SUCCESS" else 0
        else:
            r.used = self.use
        if self.dies is not None:
            yield self.dies
            for n in (self.win.n, self.helper.n):
                s.destroy(n)
            yield
        left = self.took
        while left > 0:
            ms = min(left, 60000)
            yield ms
            left -= ms
        if self.end is None:
            yield
        p, asked = s.atom("_XT_SELECTION_0"), clock.value
        same((yield from self.get(s.atom(self.end), p, src, icc, t3)), p, "the answer to its last word")
        need(clock.value - asked <= 3 * s.lag + r.away or s.stall, "its last word is answered after %d ms", clock.value - asked)
        same(props[p], (s.atom(self.end), 32, b""), "what is in it")
        self.said = self.end
        self.done += 1
        r.beats = [clock.value + (k + 1) * self.beats[0] for k in range(self.beats[1])]
        r.out_at = None if self.out is None or op == COPY else clock.value + self.out
        if self.done in self.then:
            s.later(*self.then[self.done])
        return (yield from self.event())


def most(longest, folder=True, title="/usr/people/guest"):
    """how many files with such names go at a time: as many as the desktop can tell fam of, and in a folder's
    window only as many as it can have selected"""
    return min([57344 // (longest + 81)] + [9000 // (longest + len(title) + 2)] * folder)


class Run:
    """a drop, and what comes of it"""
    folders = 0                                                   # how many /host/.drop* there have been

    def __init__(self, server, xy=(400, 300), pipe=0):
        self.server, self.xy, self.pipe = server, xy, pipe
        self.link, self.stages, self.portion = None, [], 0        # (stages: the folder's number, and how many files it was told of)
        self.nomemory = False
        self.nostage, self.slow, self.seen, self.seen_at, self.used, self.out_at, self.beats = None, 0, 0, 0, 0, None, []
        self.copied, self.told, self.log, self.trouble = [], [], [], []
        self.held, self.turns, self.others = False, 0, 0          # (it is its turn to drag; how often it was; for how many ms it
        self.besides, self.away = lambda: None, 0                 #   has to wait for that; what happens while it waits for anything,
                                                                  #   and how many ms that takes)
        self.at = server.roots[pipe] if server and pipe < len(server.roots) else None
        self.files, self.program = [], None

    def frame(self, title="/usr/people/guest", cls=("FileManager", "DesktopManager"), wide=290, left=95, top=140, state=1, **how):
        """a window with its frame around it, and a program that has it: the place is so far from its left side and top"""
        x, y = self.xy
        f = Window(self.server, self.at, x - left - 5, y - top - 20, wide + 10, 300)
        g = Window(self.server, f, 5, 20, wide, 270)
        w = Window(self.server, g, 0, 0, wide, 270, cls=cls, name=title)
        Window(self.server, w, 0, 10, wide, 200)
        if state is not None:                                     # (there is a window manager)
            a = self.server.atom("WM_STATE")
            w.props[a] = (a, 32, struct.pack(">II", state, 0))
        self.folder, self.ground = cls is not None and cls[0] == "FileManager", False
        self.first = max(0, 80 - left), max(0, 128 - top)         # (where the first icon is, from the place)
        self.room = wide - left - self.first[0]                   # (and from there to the window's right side)
        self.program = Program(self, w, **how)
        return self.program

    def background(self, icons=(), says=True, deep=True, **how):
        """the desktop's background: all of the screen, and nobody's window; says: it has the property by which a
        window says that it takes drags; deep: the icons are in a window that has more bits than the ones round
        it, whose pictures don't have it"""
        s, w = self.server, Window(self.server, self.at, 0, 0, self.at.w, self.at.h, cls=("FmBackground", "DesktopManager"))
        panel = Window(s, w, 0, 0, w.w, w.h)
        for _ in range(deep):
            panel = Window(s, panel, 0, 0, w.w, w.h)
        self.folder, self.ground = False, True
        self.first = max(0, 80 - self.xy[0]), max(0, 128 - self.xy[1])
        self.room = w.w - self.xy[0] - self.first[0]
        self.program = Program(self, w, icons=icons, panel=panel, **how)
        if not says:
            del w.props[s.atom("_MOTIF_DRAG_RECEIVER_INFO")]
        return self.program

    def background65(self, icons=(), named="FmBackground", at=0, others=0, own=True, cls=None, **how):
        """6.5's: a window of no class (cls: it has one), without a name; and another of the same program, which
        nobody sees, with both.  at: so many more of its windows come before that, others: and after; own: it
        is of that program"""
        s = self.server
        w = Window(s, self.at, 0, 0, self.at.w, self.at.h, cls=cls)
        kin = [Window(s, self.at, -9, -9, 1, 1, number=s.number(w)) for _ in range(at)]
        if named:
            kin.append(Window(s, self.at, 0, 0, 1, 1, cls=(named, "FileManager"), name="fm-1234", number=s.number(w if own else self.at)))
        kin += [Window(s, self.at, -9, -9, 1, 1, number=s.number(w)) for _ in range(others)]
        self.at.kids.remove(w)                                    # (the others are behind it, or before it)
        self.at.kids.insert(random.randint(0, len(self.at.kids)), w)
        self.folder, self.ground = False, True
        self.first = max(0, 80 - self.xy[0]), max(0, 128 - self.xy[1])
        self.room = w.w - self.xy[0] - self.first[0]
        self.program = Program(self, w, icons=icons, panel=Window(s, w, 0, 0, w.w, w.h), new=True, **how)
        return self.program

    def ready(self, files=None):
        """the files: (the path on Windows, the name in IRIX or why it can't be had); what drop_files is to get"""
        Link.now, Link.calls = self, 0
        self.files = files if files is not None else [("C:\\tmp\\a.txt", b"a.txt"), ("C:\\tmp\\two words", b"two words")]
        self.longest = max(sum(3 if ord(c) > 127 else 1 for c in f.split("\\")[-1]) for f, _ in self.files)
        p, self.spot, self.wanted = self.program, None, None
        title = p and (p.title() or "FileManager.DesktopManager.")[:1024]
        self.portion = 7000 if p and p.new else most(self.longest, bool(p) and self.folder, title or "")       # (how many go at a time)
        if p:                                                     # (the place, in the window, and where it goes from there)
            _, x, y = self.server.spot(p.panel)
            self.spot = self.xy[0] - x, self.xy[1] - y
            i = p.view(*self.xy)
            self.wanted = p.title(), i.name if i and (i.takes == "all" or i.takes and len(self.files) <= self.portion and not self.ground and not p.new) else None
        return ("\0".join(f for f, _ in self.files) + "\0\0").encode("utf-16-le")

    def drop(self, files=None, place=None):
        data = self.ready(files)
        if place is None:
            place = self.xy[0] | self.xy[1] << 12 | self.pipe << 27
        self.began = clock.value
        room = ctypes.create_string_buffer(data, len(data))
        had = g_blocks.value, g_handles.value                     # (nothing, if this one isn't in the middle of another)
        lib.drop_files(HWND, room, len(data), place)
        self.ms = clock.value - self.began
        lib.drop_tick()
        need(not self.trouble, "%s", "; ".join(self.trouble[:3]))
        same(room.raw, data, "the list of files")
        same((g_blocks.value, g_handles.value), had, "blocks of memory, and handles, that are left")
        need(not self.held, "it keeps the turn")
        same(g_crooked.value, 0, "calls with a crooked stack")
        need(self.link is None or self.link.closed, "the connection is left open")
        need(self.server is None or not self.server.grabbed, "the server is left grabbed")
        return self

    def can(self):
        """there is something in the last folder"""
        first = sum(n for _, n in self.stages[:-1])
        return bool(self.stages) and any(not isinstance(n, int) for _, n in self.files[first:first + self.stages[-1][1]])

    # what came of it
    def given(self, names):
        """their paths in IRIX: a folder for each portion"""
        return [b"/host/.drop%d/%s" % (self.stages[k // self.portion][0], x) for k, x in enumerate(names)]

    def rows(self):
        """the icons stand in rows, as far as the window goes, with room for their names; the first is under the
        pointer, if that isn't too near to the window's left side or its top"""
        at, (right, down) = self.program.places, self.first
        same(at[0], (right - 37, down - 15), "the first icon's place")
        same(len(set(at)), len(at), "places")
        step = next((s for s in (104, 156, 208, 260) if self.longest * 6.5 + 6 <= s), 312)
        n = 1
        while n * step + step // 2 + 25 <= self.room:
            n += 1
        n = max(n, (len(self.files) + 299) // 300)
        same(at, [(k % n * step + right - 37, k // n * 84 + down - 15) for k in range(len(at))], "the icons' places, with %d pixels", self.room)

    def taken(self, title="/usr/people/guest", op=None, left=0):
        names = [n for _, n in self.files if not isinstance(n, int)]
        need(not self.link.reset, "the connection is reset")
        same(self.copied, [], "copies to the Desktop, with the log %r", self.log)
        same(self.program.files, self.given(names), "the files")
        same(len(self.program.files), len(names), "the number of files")
        self.rows()
        same(set(self.program.went), {self.wanted}, "where they went")
        same(self.program.said, "XmTRANSFER_SUCCESS", "its last word")
        w = 'b2r: dropped into IRIX, on "%s": %s' % (title, bytes(c if c & 0x60 else 32 for c in names[0]).decode("latin-1"))
        if len(names) > 1:
            w += " and %d more" % (len(names) - 1)
        same(self.log, [w + (", left out: %d" % left if left else "")], "the log")
        same(len(self.told), min(left, 1), "messages")

    def desktop(self, why, after=0, left=0):
        """all of them, or the ones after the first that IRIX has taken; left: so many of those were left out"""
        need(not self.link or not self.link.reset or "X server" in why, "the connection is reset")
        k = n = 0
        while n < after:
            n += not isinstance(self.files[k][1], int)
            k += 1
        same(self.copied, [[f for f, _ in self.files[k:]]], "copies to the Desktop")
        same((self.log, len(self.told)), (["b2r: what was dropped goes to the Desktop%s: %s" % (", after the first %d" % after if after else "", why)], min(left, 1)), "the log, and messages")
        need(not left or self.told[0].startswith("Left out: %d. The first: %s (" % (left, next(f for f, n in self.files if isinstance(n, int)))), "a message: %r", self.told)

    def neither(self, why):
        same(self.copied, [], "copies to the Desktop")
        need(len(self.log) == 1 and self.log[0].startswith("b2r: not all of what was dropped may be in IRIX: %s: " % why), "the log: %r", self.log)


# ── the tests ───────────────────────────────────────────────────────────────────────────────────

def t_folder():
    """on a folder's window: the files are offered to be moved, and named as they are there"""
    g_nomutex.value = not g_mutexes.value                         # (the first of all: there is no mutex to be had)
    for _ in range(2):
        r = Run(Server())
        r.frame()
        r.drop().taken()
        g_nomutex.value = 0
    same(g_mutexes.value, 1, "mutexes")
    for how in (dict(), dict(chunk=1), dict(chunk=50), dict(stall=.7, chunk=200), dict(lag=0), dict(lag=40)):
        r = Run(Server(**how))
        r.frame(op=MOVE)
        r.drop().taken()
    names = [bytes([c]) for c in range(1, 256) if c not in b"/"] + [b'a"b', b'"', b'""', b'x""', b"a b", b" ", b" a", b"a ", b"a\tb", b"\xe9", b"~", b"a:b", b"Name:x", b"x" * 253, b'"' * 253]
    for k in range(0, len(names), 40):
        r = Run(Server())
        r.frame(op=MOVE)
        r.drop([("D:\\%d" % i, n) for i, n in enumerate(names[k:k + 40])])
        same(r.program.files, r.given(names[k:k + 40]), "the files")
    r = Run(Server())
    r.frame(title="a\nb\x1b\x9b\xe9\x7f" + "x" * 300)
    r.drop().taken(title="a b  \xe9\x7f" + "x" * 193)
    r = Run(Server())
    r.frame()
    r.drop([("C:\\one", b"one")]).taken()


def t_copying():
    """on other windows: offered to be copied"""
    for cls, title in ((("jot", "Jot"), None), (("jot", "Jot"), "a text"), (("FileManagerX", "x"), "x"), (("FmBackgroundX", "x"), "x"), (("iconbookX", "x"), "x"), (None, "no class")):
        r = Run(Server())
        r.frame(title=title, cls=cls, op=COPY)
        r.drop().taken(title=title or cls[0])
    r = Run(Server())
    r.frame(title=None, cls=None, op=COPY)
    r.drop().taken(title="")
    for _ in range(9):
        r = Run(Server())
        r.frame(title="x", op=COPY).win.props[67] = (31, 8, b"FileManager")                    # (without its 0)
        r.drop().taken(title="x")


def t_nobody():
    """where nothing takes drags, and where the program says that this place doesn't"""
    r = Run(Server())
    r.drop().desktop("nothing there takes files")
    s = Server()
    r = Run(s)
    Window(s, Window(s, r.at, 0, 0, 1000, 1000), 0, 0, 1000, 1000, cls=("xwsh", "XWsh"), name="a shell")
    r.drop().desktop("nothing there takes files")
    need(25 not in s.asked and 1 not in s.asked, "something was sent or made")
    r = Run(Server())                                             # (the kind of drag that it takes: none)
    r.frame(style=0)
    r.drop().desktop("nothing there takes files")
    for spoil in (lambda fmt, v: (32, v), lambda fmt, v: (fmt, v[:12])):
        r = Run(Server())
        p = r.frame().win.props
        a = r.server.atom("_MOTIF_DRAG_RECEIVER_INFO")
        p[a] = (a, *spoil(*p[a][1:]))
        r.drop().desktop("nothing there takes files")
    r = Run(Server())
    r.frame(title="Icon Catalog", cls=("iconbook", "DesktopManager"))
    r.drop().desktop('"Icon Catalog" takes no files there')
    same(r.program.heard, [], "what the Icon Catalog has heard")
    r = Run(Server())                                             # (the window that has its messages is of no class)
    r.frame(title="Icon Catalog", cls=("iconbook", "DesktopManager"), proxy=True)
    r.drop().desktop('"Icon Catalog" takes no files there')
    for site in (((1, MOTION, 1),), ((1, SITE_ENTER, 2),), ((0, SITE_LEAVE, 0), (1, MOTION, 0), (500, MOTION, 2))):
        r = Run(Server())
        r.frame(site=site)
        r.drop().desktop('"/usr/people/guest" takes no files there')
        same(r.program.heard, [ENTER, MOTION, LEAVE], "what it has heard")
    for site in ((), ((1, SITE_LEAVE, 0),), ((1, MOTION, 0),), ((1, MOTION, 0),) * 3500):                          # (it is asked three times)
        r = Run(Server())
        r.frame(site=site)
        r.drop().desktop('"/usr/people/guest" doesn\'t answer')
        same(r.program.heard, ([ENTER, MOTION, LEAVE] * 3)[:9 if len(site) < 2 else len(r.program.heard)], "what it has heard")
        need(9000 <= r.ms < 9300, "%d ms", r.ms)
    r = Run(Server(slow=7))                                       # (there is always something to read when the time is over,
    r.frame(site=(((0, MOTION, 0),) * 30 + ((40, MOTION, 0),)) * 60)               # and in the end more than can wait)
    r.drop()
    need(len(r.copied) == 1 and r.log[0].endswith(("doesn't answer", "makes no sense")), "the log: %r", r.log)
    need(3000 <= r.ms < 12600, "%d ms", r.ms)
    # a hundred windows, one in the other; one that goes while it is looked at
    s = Server()
    r = Run(s)
    w = r.at
    for _ in range(100):
        w = Window(s, w, 0, 0, 1000, 1000)
    r.drop().desktop("nothing there takes files")
    s = Server()
    s.vanish = True
    r = Run(s)
    r.frame()
    r.drop().desktop("nothing there takes files")


def t_site():
    """the ways in which a program says that it takes them"""
    for site in (((1, SITE_LEAVE, 0), (1, SITE_ENTER, 3)), ((1, SITE_LEAVE, 1), (1, MOTION, 3)), ((1, SITE_ENTER, 3),), ((1, MOTION, 0), (900, MOTION, 3)), ((1, MOTION, 3), (1, MOTION, 3), (1, SITE_ENTER, 3))):
        for how in (dict(), dict(order="l"), dict(proxy=True), dict(proxy=True, order="l")):
            r = Run(Server())
            r.frame(site=site, **how)
            r.drop().taken()


def t_asking():
    """the ways in which it asks for them, and what it can't have"""
    for ask in ("one", "old", "odd", "hasty"):
        for how in (dict(), dict(chunk=7, stall=.3)):
            r = Run(Server(**how))
            r.frame(ask=ask)
            r.drop().taken()
    for _ in range(20):
        r = Run(Server(lag=150))                                  # (it takes its time to ask, and the server to answer)
        r.frame(after=4850)
        r.drop().taken()
    r = Run(Server())
    r.frame(ask="")
    r.drop().desktop('"/usr/people/guest" doesn\'t answer')
    need(4900 < r.ms < 6500, "%d ms", r.ms)
    need(not r.server.owners, "the selection still has an owner")


def t_rows():
    """where the icons go: in rows, as many as there is room for, also if there is hardly any"""
    for wide, left, top in ((290, 95, 140), (290, 280, 129), (290, 0, 128), (400, 10, 127), (1200, 300, 0), (104 + 52 + 25, 79, 140), (104 + 52 + 25 + 80, 80, 140), (104 + 52 + 24 + 80, 80, 140),
                            (3 * 104 + 52 + 25 + 80, 0, 100), (3 * 104 + 52 + 24 + 81, 81, 140), (60, 30, 30)):
        for names in (1, 2, 7, 30):
            for longest in (1, 14, 15, 16, 23, 24, 31, 32, 39, 40, 47, 100):
                r = Run(Server(size=(4000, 3000)), xy=(1000, 900))
                r.frame(wide=wide, left=left, top=top)
                files = [("C:\\%s\\%02d" % ("d" * random.choice((1, 200)), k), b"%d" % k) for k in range(names)]
                files[random.randrange(names)] = "D:\\" + "n" * longest, b"n" * longest
                r.drop(files).taken()
    for n in (299, 300, 301, 600, 601, 2000, 8000):               # (more than X has places for, one below the other)
        for wide in (290, 700):
            r = Run(Server(size=(4000, 3000)), xy=(1000, 900))
            r.frame(wide=wide)
            r.drop([("C:\\%d" % k, b"%d" % k) for k in range(n)]).taken()
            need(max(y for _, y in r.program.places) < 300 * 84, "a place so far down: %r", max(r.program.places))
    r = Run(Server(size=(4000, 3000)), xy=(1000, 900))            # (a window that goes as it is asked how large it is)
    w = r.frame().win
    r14 = r.server.r14
    r.server.r14 = lambda b, d: r.server.error(BADDRAWABLE, w.n, 14)
    r.drop([("C:\\%d" % k, b"%d" % k) for k in range(5)])
    same(r.program.places, [(-37, k * 84 - 15) for k in range(5)], "the icons' places, one below the other")


def t_portions():
    """only so many at a time as the desktop can tell fam of, each portion as a drag of its own: that depends
    on how long their names are"""
    folder, other = ("FileManager", "x"), ("other", "x")

    def some(n, bad=(), longest=247):
        return [("C:\\files\\%0*d" % (longest, k), bad[k] if k in bad else b"%d" % k) for k in range(n)]

    def run(n, bad=(), cls=other, longest=247, **how):
        r = Run(Server())
        r.frame(cls=cls, **how)
        return r.drop(some(n, bad, longest))
    x = '"/usr/people/guest" '
    for longest, many in ((4, (391, 674)), (15, (264, 597)), (40, (152, 473)), (100, (75, 316)), (255, (32, 170))):
        for cls, m in zip((folder, other), many):
            r = run(2000, cls=cls, longest=longest)
            r.taken()
            same([k for _, k in r.stages], [m] * (2000 // m) + [2000 % m], "the portions")
            need((m + 1) * (longest + 82) > 57344 or cls == folder and (m + 1) * (longest + 20) > 9000, "%d with names of %d", m, longest)
    same([k for _, k in run(1000, cls=folder, longest=4, title="/").stages], [674, 326], "the portions in /")
    # the folder's path counts, however long it is, and so does what a letter needs in IRIX
    for title in ("/", "/" + "x" * 99, "/" + "x" * 250, "/" + "x" * 1022, "/" + "x" * 1400):
        r = run(100, cls=folder, longest=20, title=title)
        m = 9000 // (20 + min(1024, len(title)) + 2)
        same([k for _, k in r.stages], [m] * (100 // m) + [100 % m] * (100 % m > 0), "the portions, with a path of %d", len(title))
    for letter, name, m in (("\xe9", b"\xe9", 9000 // (3 * 60 + 19)), ("\u65e5", "\u65e5".encode(), 9000 // (3 * 60 + 19)), ("\x7f", b"\x7f", 9000 // (60 + 19)), ("\x80", b"\x80", 9000 // (3 * 60 + 19))):
        r = Run(Server())
        r.frame(cls=folder)
        r.drop([("C:\\files\\" + letter * 57 + "%03d" % k, name * 57 + b"%03d" % k) for k in range(200)]).taken()
        m += 0 if letter == "\x7f" else 9000 // (3 * 57 + 3 + 19) - m
        same([k for _, k in r.stages], [m] * (200 // m) + [200 % m] * (200 % m > 0), "the portions, with %r", letter)
    for cls, p in ((folder, 33), (other, 174)):
        for n in (1, p - 1, p, p + 1, 2 * p, 2 * p + 20, 5 * p + 1):
            r = run(n, cls=cls)
            r.taken()
            same([k for _, k in r.stages], [p] * (n // p) + [n % p] * (n % p > 0), "the portions")
            need(r.ms < 100 * len(r.stages), "%d portions in %d ms", len(r.stages), r.ms)
        n = 2 * p + 30
        for bad, stages in (({3: BIG, 30: 5, p + 3: 5}, [p + 2, p + 1, n - 2 * p - 3]), ({0: 5, p: 5, p + 1: 5}, [p + 3, p, n - 2 * p - 3]), ({k: 5 for k in range(3, n - p + 3)}, [n])):
            r = run(n, bad, cls)
            r.taken(left=len(bad))
            same([k for _, k in r.stages], stages, "the portions, some left out")
    for bad in ({k: 5 for k in range(p, p + 3)}, {k: BIG for k in range(p, 3 * p)}):                # (what is left can't be had, none of it)
        r = run(p + len(bad), bad)
        r.taken(left=len(bad))
        same(r.program.heard, [ENTER, MOTION, LEAVE, DROP], "what the program has heard")
    # it doesn't take the second, or the third
    for k in (1, 2):
        for cls, p in ((folder, 33), (other, 174)):
            n = 2 * p + 30
            for how, why in ((dict(site=((1, SITE_ENTER, 2),)), "takes no files there"), (dict(site=()), "doesn't answer"), (dict(ask=""), "doesn't answer"),
                             (dict(end="XmTRANSFER_FAILURE"), "didn't take them"), (dict(end="XmTRANSFER_FAILURE", ask="end"), "didn't take them")):
                run(n, cls=cls, turns={k: how}).desktop(x + why, after=k * p)
                run(n, {7: 5, 30: BIG}, cls, turns={k: how}).desktop(x + why, after=k * p, left=2)
                run(n, {k * p: 5}, cls, turns={k: how}).desktop(x + why, after=k * p)               # (that's the copy's to say)
            run(n, cls=cls, turns={k: dict(look=None)}).desktop("IRIX doesn't find it in /host", after=k * p)
            r = run(n, cls=cls, turns={k: dict(end="XmTRANSFER_FAILURE", use=1)})
            r.neither(x + "stopped before the end")
            same(r.log, ['b2r: not all of what was dropped may be in IRIX: "/usr/people/guest" stopped before the end: 0 and %d more' % (n - 1)], "the log")
            run(n, cls=cls, turns={k: dict(busy=29000)}).taken()
            run(n, cls=cls, turns={k: dict(busy=31000)}).desktop(x + "doesn't answer", after=k * p)
    r = Run(Server())
    r.frame(cls=other)
    r.nostage = 1                                                 # (there is no second folder to be had)
    r.drop(some(n)).desktop("Windows can't read any of it", after=p)


def t_waiting():
    """a folder's window that has a question for the person, who has ten minutes for it, or has stopped it:
    the next portion comes when IRIX has taken the last one out of its folder, and else no more of them"""
    x, p = '"/usr/people/guest" ', 33

    def run(n=2 * p + 1, cls=("FileManager", "x"), then=None, **how):
        r = Run(Server())
        r.frame(cls=cls, **how)
        if then:
            r.program.then = {1: (then[0], lambda: then[1](r))}
        return r.drop([("C:\\files\\%0247d" % k, b"%d" % k) for k in range(n)])
    for ms in (0, 100, 9000, 11000, 300000, 599000):
        r = run(out=ms)
        r.taken()
        need(2 * ms <= r.ms < 2 * (ms + 400), "%d ms, with %d to wait", r.ms, ms)
    for how, portions, least, most in ((dict(out=None), 1, 600000, 602000), (dict(out=603000), 1, 600000, 602000), (dict(turns={1: dict(out=None)}), 2, 600000, 602000),
                                       (dict(out=None, beats=(590000, 4)), 1, 4 * 590000 + 600000, 4 * 590000 + 602000)):
        r = run(**how)
        r.neither(x + "stopped before the end")
        same((len(r.stages), r.program.done), (portions, portions), "the portions that went")
        need(least <= r.ms < most, "%d ms", r.ms)
        need(r.server.asked.count(20) >= 2 * (r.ms // 10300), "it has been asked %d times in %d ms", r.server.asked.count(20), r.ms)
    run(out=2900000, beats=(590000, 5)).taken()                   # (it goes on, but slowly)
    for ms in (0, 5000, 100000):
        r = run(out=None, then=(ms, lambda r: r.server.destroy(r.program.win.n)))
        r.neither(x + "isn't open any more")
        need(ms < r.ms < ms + 12000, "%d ms", r.ms)
        r = run(out=None, beats=(1, 1), then=(ms, lambda r: r.link.ends()))
        r.neither("the connection to IRIX's X server broke off")
        need(ms < r.ms < ms + 12000, "%d ms", r.ms)
    # nobody waits for the last one, nor for what is only copied
    for how in (dict(n=p), dict(cls=("other", "x"))):
        r = run(out=None, **how)
        r.taken()
        need(r.ms < 300, "%d ms", r.ms)


def t_one_place():
    """thousands for a folder: all of them go where the first ones do, whatever has come under the pointer
    since then, and wherever the window is"""
    x, p, inner = '"/usr/people/guest" ', 33, lambda **a: Icon("inner", **dict(dict(x=60, y=110, takes="all"), **a))

    def run(n=3 * p + 1, then=None, folders=("a", "b"), size=(1280, 1024), xy=(400, 300), sights=10 ** 9, stall=0, lag=3, late=0, **how):
        s = Server(size=size, stall=stall, lag=lag)
        if late:                                                  # (what is asked for before the drag is there after so many ms, and
            r20, table = s.r20, s.atom("_MOTIF_DRAG_TARGETS")     # then the server takes nothing for a while)

            def slow(b, d):
                r20(b, d)
                if struct.unpack(">I", d[4:8])[0] == table:
                    s.out.append((clock.value + late, s.out.pop()[1]))
                    s.later(late, lambda: setattr(s, "deaf", True))
                    s.later(late + 300, lambda: (setattr(s, "deaf", False), s.link.news()))
            s.r20 = slow
        s.sights = sights
        r = Run(s, xy=xy)
        r.frame(folders=folders, **how)
        r.program.then = {k: (ms, lambda f=f: f(r)) for k, (ms, f) in (then or {}).items()}
        names = [b"a", b"b"] + [b"%d" % k for k in range(n - 2)]
        return r.drop([("C:\\files\\%s%s" % ("_" * (247 - len(b)), b.decode()), b) for b in names])

    def one(r, where=None, corner=True):
        """they are all there (which taken() says too, but not if the desktop puts the icons where it likes), and
        were dropped on an icon that takes them, or in the window's corner"""
        same((r.copied, r.program.said, r.program.files), ([], "XmTRANSFER_SUCCESS", r.given([n for _, n in r.files])), "what came of it")
        same(r.program.went, [("/usr/people/guest", where)] * 4, "where they went")
        same(r.program.at, [r.spot if where or not corner else (0, 0)] * 4, "the places")
    r = run()
    r.taken()
    one(r)
    same(r.program.probed, [(305, 170), (400, 300)] * 2 + [(305, 170)], "the places that it was at first")
    need(not run(p).server.asked.count(73), "a picture for a drop that goes in one portion")
    # an icon under the pointer, which is everywhere on it: a folder's, a program's, or one that takes nothing
    for dx, dy in ((1, 1), (37, 15), (73, 45), (1, 45), (73, 1)):
        for takes in ("all", "some", ""):
            for also in ((), (Icon("other", 130, 110, "all"),)):
                r = run(icons=(inner(x=95 - dx, y=130 - dy, takes=takes),) + also)
                r.taken()
                one(r, "inner" if takes == "all" else None)
    for wide, left in ((1270, 300), (1270, 1000), (1200, 1199), (700, 699), (300, 6)):            # (a name as long as the window)
        one(run(wide=wide, left=left, xy=(left + 3, 300), icons=(inner(x=5, w=wide),)), "inner")
    for at in (1000 - 1279, 999):                                                                 # (and as long as it may be)
        one(run(size=(2000, 1024), wide=1900, left=1000, xy=(1005, 300), icons=(inner(x=at, w=1280),)), "inner")
    for top, y, there in ((10, -14, 1), (10, -1, 1), (10, 0, 0), (12, 1, 1), (12, 2, 0), (209, 196, 1), (209, 154, 1), (209, 153, 0), (10, -40, 0)):
        one(run(top=top, icons=(inner(y=y),)), "inner" if there else None)                        # (at the top, at the bottom; the last one's picture is out of sight)
    # a list, sorted: folders that come are in it, under the pointer too
    for names, where in ((("c", "d"), None), (("c", "d", "a0"), None), (("inner", "c"), None), (("inner", "c", "d", "e", "f", "g", "h"), "inner")):
        one(run(rows=True, icons=[Icon(n, 0, 0, "all" if n == "inner" else "") for n in names]), where)
    # scrolled: down, so that the corner is free, and both ways, with an icon there
    one(run(scroll=(0, 300), icons=(inner(x=25, y=290),)))
    one(run(scroll=(0, 300), icons=(inner(x=60, y=410),)), "inner")
    for takes in ("all", ""):
        r = run(scroll=(30, 300), icons=(inner(x=25, y=290, takes=takes),), folders=())
        one(r, None, takes == "")                                                                 # (one that takes none leaves them to the window)
        same(r.program.probed, [(305, 170), (400, 300)] * 2 + [(305, 170)], "the places that it was at first")
    # something moves by itself in it, or before it: beside the icon, or in an empty window; in the corner too
    t = [0]

    def other():
        t[0] += 1
        return 10 + t[0] % 200
    for beside in (lambda: [(0, 0, 60, 200, other())], lambda: [(150, 100, 100, 100, other())], lambda: [(160 + other() * 7 % 90, 120, 6, 6, 7)], lambda: [(0, 0, 60, 40, other()), (140, 100, 150, 60, other())]):
        one(run(beside=beside))
        one(run(icons=(inner(),), beside=beside), "inner")
        one(run(icons=(inner(takes=""),), beside=beside))
    # the window is moved, or made an icon of and shown again, when it has a portion
    def move(x, y):
        def f(r):
            w = r.program.win.parent.parent
            w.x, w.y = w.x + x, w.y + y
        return f
    for how, where in ((dict(), None), (dict(icons=(inner(),)), "inner")):
        for ms in (0, 20):
            run(then={1: (ms, move(200, -100)), 2: (ms, move(-500, 320)), 3: (ms, move(9, 9))}, out=50, **how).taken()
            one(run(then={1: (ms, lambda r: r.program.title(r.program.title(), 3)), 3: (ms, lambda r: r.program.title(r.program.title(), 1))}, out=50, **how), where)
            one(run(then={1: (ms, lambda r: r.program.title(r.program.title(), 1))}, state=3, out=50, **how), where)
    # it is closed, shows another folder, or goes: the rest is for the Desktop
    for f in [lambda r, w=w, state=state: r.program.title(w, state) for w, state in (("/usr/people/guest", 0), ("/other", 0), ("/other", 1), ("/usr/people/guest2", 1), ("/usr/people/gues", 1), ("/usr/people/gueSt", 3))] + [
            lambda r: r.program.win.props.pop(39), lambda r: r.program.win.props.pop(r.server.atom("WM_STATE")), lambda r: r.server.destroy(r.program.win.n), lambda r: r.server.destroy(r.program.panel.n)]:
        for k in (1, 2):
            for ms in (0, 20):
                r = run(out=50, then={k: (ms, f)})
                r.desktop(x + "isn't open any more", after=k * p)
                same(r.program.went, [("/usr/people/guest", None)] * k, "where they went")
                need(r.ms < 400 * k, "%d ms", r.ms)
    one(run(state=None))                                                                          # (there is no window manager)
    run(title="/" + "x" * 250).taken("/" + "x" * 199)
    run(state=None, then={1: (0, lambda r: r.program.win.props.update({39: (31, 8, b"/other")}))}).desktop(x + "isn't open any more", after=p)
    run(out=None, then={1: (30000, lambda r: r.program.title("/other"))}).neither(x + "isn't open any more")
    # nothing is to be learnt: they go where the pointer was
    yes, no = ((1, MOTION, 3),), ((1, MOTION, 2),)
    for how, places, least in (*((dict(sights=k), (k + 3) // 2, 0) for k in range(9)), (dict(hover=(no, yes)), 1, 0), (dict(hover=((), yes)), 1, 9000), (dict(hover=(yes, no)), 2, 0), (dict(hover=(yes, ())), 2, 9000), (dict(clock=True), 1, 9000)):
        for icons, where in (((), None), ((inner(takes=""),), None), ((inner(),), "inner")):
            r = run(icons=icons, folders=(), **how)
            r.taken()
            one(r, where, False)
            same(len(r.program.probed or ()), places, "the places that it was at first")
            need(least <= r.ms < least + 500, "%d ms", r.ms)
    # one answer too many to the first; types that it doesn't ask for, or late; a server that stalls
    for how in (dict(hover=(((1, SITE_ENTER, 3), (1, MOTION, 3)), yes)), dict(hover=(((1, SITE_LEAVE, 0), (1, SITE_ENTER, 0), (1, SITE_ENTER, 3)), ((1, SITE_LEAVE, 3), (1, SITE_ENTER, 3)))), dict(types="never"), dict(types="dropped"), dict(stall=.5)):
        one(run(**how))
        one(run(icons=(inner(),), **how), "inner")
        one(run(icons=(inner(takes=""),), **how), None, how.get("types", "in") == "in")               # (it lights any icon up then)
    for how in (dict(), dict(n=p), dict(hover=(((2900, MOTION, 3),),) * 2), dict(site=((2900, MOTION, 3),), took=0)):       # (slow, but not too slow)
        for icons in ((), (inner(),)):
            r = run(icons=icons, late=4900, lag=0, **how)
            r.taken()
            need(r.ms >= 5200, "%d ms", r.ms)
    r = run(types="dropped", ask="")
    r.desktop(x + "doesn't answer")
    need(4900 < r.ms < 6500, "%d ms", r.ms)


def t_background():
    """on the desktop's background, which has a use only for what is dropped on an icon that takes files: anything
    else goes to the user's Desktop, also from a place beside such an icon"""
    nowhere, looked = '"FmBackground" takes no files there', [ENTER] + [MOTION] * 5 + [LEAVE]

    def run(n=2, xy=(400, 300), icons=(), size=(1280, 1024), then=None, pipe=0, kw={}, **how):
        """icons: (name, from the pointer, ...)"""
        r = Run(Server(size=size, screens=pipe + 1, **kw), xy=xy, pipe=pipe)
        r.background(icons=[Icon(name, xy[0] + dx, xy[1] + dy, *a) for name, dx, dy, *a in icons], **how)
        r.program.then = {k: (ms, lambda f=f: f(r)) for k, (ms, f) in (then or {}).items()}
        return r.drop([("C:\\files\\%0247d" % k, b"%d" % k) for k in range(n)])

    def there(r, where="guest", portions=1):
        r.taken("FmBackground")
        same((r.wanted, r.program.went), ((None, where), [(None, where)] * portions), "where they went")
        same(r.server.asked.count(73), 5, "pictures")
        away = 0, r.at.h - 1 if 2 * r.xy[1] < r.at.h else 0
        same((r.program.probed, r.program.at), ([away, r.xy] * 2 + [away], [r.xy] * portions), "the places")
        same(r.program.heard, looked + [ENTER, MOTION, LEAVE, DROP] * portions, "what the desktop has heard")
        need(r.ms < 250 * (portions + 1), "%d ms", r.ms)

    def none(r, why=nowhere, heard=looked):
        r.desktop(why)
        same((r.program.heard, r.program.went), (heard, []), "what the desktop has heard, and got")
    guest = ("guest", -37, -15, "all")
    for n in (1, 2, 174):
        there(run(n, icons=[guest]))
        none(run(n))
        none(run(n, icons=[("a text", -37, -15)]))
        none(run(n, icons=[("a program", -37, -15, "some")]))
    there(run(icons=[guest], deep=False))
    none(run(icons=[("a text", -37, -15)], deep=False))
    for n, m in ((175, 2), (500, 3)):
        there(run(n, icons=[guest]), portions=m)
        none(run(n))
    for n in (1, 500):                                            # (5.3's seldom has the property)
        r = run(n, icons=[guest], says=False)
        none(r, "nothing there takes files", [])
        need(r.ms < 100 and 73 not in r.server.asked, "%d ms, or pictures", r.ms)
    for how in (dict(order="l"), dict(proxy=True), dict(ask="one"), dict(kw=dict(stall=.5, lag=0, chunk=9000)), dict(kw=dict(table=False)), dict(pipe=1)):
        if how.get("kw") == dict(table=False):
            none(run(icons=[guest], **how), "IRIX has no table of what can be dragged", [])
        elif "stall" in how.get("kw", {}):
            run(icons=[guest], **how).taken("FmBackground")
        else:
            there(run(icons=[guest], **how))
            none(run(**how))
    # anywhere on it, in every corner of the screen, if its picture isn't all outside; and beside it, however near
    for xy in ((400, 300), (3, 3), (1276, 3), (3, 1020), (1276, 1020), (640, 511), (640, 512), (640, 513), (0, 0), (1279, 1023)):
        for dx, dy in ((1, 1), (37, 15), (73, 45), (1, 45), (73, 1)):
            for icon in (("guest", -dx, -dy, "all"), ("guest", -dx, -dy)):
                for also in ((), (("left", -dx - 74, -dy, "all"),), (("right", 74 - dx, -dy, "all"), ("below", -dx, 46 - dy, "all"))):
                    r = run(xy=xy, icons=(icon,) + also)
                    seen = -52 < xy[0] - dx < 1258 and -28 < xy[1] - dy < 1022     # (and not behind Motif's frame)
                    there(r) if len(icon) > 3 and seen else none(r)
                    if also:
                        none(run(xy=xy, icons=also))
    for xy in ((90, 20), (20, 60), (90, 1000), (20, 970), (600, 20), (600, 1000)):                # (near an icon that the drag may light up in the corner)
        for y in (-20, -1, 985, 1000, 1022):
            none(run(xy=xy, icons=[("guest", -5 - xy[0], y - xy[1], "all")] if not (-5 < xy[0] < 69 and y < xy[1] < y + 46) else []))
    for size in ((1280, 1024), (4096, 4096), (640, 480), (70, 60), (9, 7)):                       # (the last is smaller than an icon)
        r = run(xy=(size[0] // 2, size[1] // 3), size=size, icons=[guest])
        there(r) if size[0] > 9 else none(r)
        none(run(xy=(size[0] // 2, size[1] // 3), size=size))
    for w, dx in ((1250, 630), (1250, 10), (1250, 1240), (600, 1)):                               # (a long name)
        there(run(xy=(1260, 500), icons=[("guest", -dx, -15, "all", w)], size=(3000, 1024)))
    # what moves by itself beside the icon, or over a part of it, doesn't matter; if nothing can be seen of the icon, it isn't there
    t = [0]

    def other():                                                  # (another colour at every look)
        t[0] += 1
        return 10 + t[0] % 200
    for beside, seen in ((lambda: [(0, 0, 340, 1024, other())], True), (lambda: [(440, 0, 800, 1024, other())], True), (lambda: [(0, 0, 380, 1024, other()), (420, 0, 800, 1024, other())], True),
                         (lambda: [(380, 250, 40, 100, other())], False), (lambda: [(0, 0, 1280, 1024, other())], False), (lambda: [(200, 0, 400, 1024, 77)], False)):
        for n, portions in ((2, 1), (200, 2)):
            r = run(n, icons=[guest], beside=beside)
            there(r, portions=portions) if seen else none(r)
            none(run(n, beside=beside))
            none(run(n, icons=[("a text", -37, -15)], beside=beside))
    for k in range(6):                                            # (there in one picture only; or a ball, which flies)
        t[0] = 0
        blink = lambda: [(500, 290, 20, 20, 7)] if other() == 10 + k else []
        none(run(beside=blink))
        t[0] = 0
        there(run(icons=[guest], beside=blink))
    for k in range(3 ** 5):                                       # (any change at all, but for the one that is an icon's)
        colours = [7 + k // 3 ** j % 3 for j in range(5)]
        if colours != [colours[0], colours[1]] * 2 + [colours[0]] or colours[0] == colours[1]:
            t[0] = 0
            none(run(beside=lambda: [(500, 290, 20, 20, colours[other() - 11])]))
    for step in (3, 12, 50, 130, 333):
        ball = lambda: [(450 + other() * step % 500, 290, 12, 12, 7)]
        for _ in range(20):
            none(run(beside=ball))
            there(run(icons=[guest], beside=ball))
    there(run(icons=[("guest", -37, -1, "all", 74, 0)]))          # (nothing but zeros in the picture: the name is below it)
    s = Server()                                                  # (it says that it has no height)
    r = Run(s, xy=(400, 700))
    w = r.background(icons=[Icon("guest", 363, 685, "all")]).panel
    r14 = s.r14
    s.r14 = lambda b, d: s.reply(8, struct.pack(">IhhHHH", s.roots[0].n, 0, 0, 1280, 0, 0)) if d == struct.pack(">I", w.n) else r14(b, d)
    none(r.drop(), heard=[ENTER, MOTION, LEAVE])
    same(s.asked.count(73), 0, "pictures")
    for k in range(5):                                            # (there are no pictures, or no more)
        s = Server()
        s.sights = k
        r = Run(s)
        r.background(icons=[Icon("guest", 363, 285, "all")])
        none(r.drop(), heard=[ENTER] + [MOTION] * (k + 1) + [LEAVE])
    # it doesn't answer, says no, or only after a while
    no, yes = ((1, MOTION, 2),), ((1, MOTION, 3),)
    for hover, heard in (((no, yes), [ENTER, MOTION, LEAVE]), ((yes, no), [ENTER, MOTION, MOTION, LEAVE])):
        none(run(icons=[guest], hover=hover), heard=heard)
    for hover, heard in (((), [ENTER, MOTION, LEAVE]), ((yes, ()), [ENTER, MOTION, MOTION, LEAVE])):
        for n in (2, 200):
            r = run(n, icons=[guest], **(dict(hover=hover) if hover else dict(site=())))
            none(r, '"FmBackground" doesn\'t answer', heard * 3)
            need(9000 <= r.ms < 9400, "%d ms", r.ms)
    for k in range(1, 6):                                         # (the next look has nothing of the last one, which was cut off)
        for n, icons in ((2, [guest]), (200, [guest]), (2, [])):
            r = run(n, icons=icons, skips=[(1, k)])
            r.taken("FmBackground") if icons else r.desktop(nowhere)
            same(r.program.heard[:k + 2], [ENTER] + [MOTION] * k + [LEAVE], "what the desktop has heard")
    run(icons=[guest], busy=4000).taken("FmBackground")
    run(icons=[guest], busy=8000).taken("FmBackground")
    none(run(icons=[guest], busy=20000), '"FmBackground" doesn\'t answer', [])
    # it stops in the middle, or isn't there any more
    x = '"FmBackground" '
    for ms in (0, 20, 15000):
        r = run(400, icons=[guest], out=None, then={1: (ms, lambda r: r.server.destroy(r.program.win.n))})
        r.neither(x + "isn't open any more")
        need(r.ms < ms + 12000, "%d ms", r.ms)
        r = run(400, icons=[guest], out=ms, then={1: (0, lambda r: r.server.destroy(r.program.win.n))})
        r.desktop(x + "isn't open any more", after=174) if ms < 10000 else r.neither(x + "isn't open any more")
    r = run(400, icons=[guest], out=None)
    r.neither(x + "stopped before the end")
    need(600000 <= r.ms < 602000, "%d ms", r.ms)
    run(400, icons=[guest], out=40000).taken("FmBackground")
    r = run(400, icons=[guest], turns={1: dict(end="XmTRANSFER_FAILURE")})
    r.desktop(x + "didn't take them", after=174)
    # a window before it, which takes them, or is nothing for them
    for cls, takes in ((("FileManager", "x"), True), (("xwsh", "XWsh"), False)):
        s = Server()
        r = Run(s)
        ground = r.background(icons=[Icon("guest", 363, 285, "all")])
        if takes:
            r.frame()
            r.drop().taken()
        else:
            Window(s, Window(s, r.at, 100, 100, 600, 600), 0, 0, 600, 600, cls=cls, name="a shell")
            r.drop().desktop("nothing there takes files")
        same(ground.heard, [], "what the background has heard")


def t_desktop65():
    """on 6.5's desktop: the background takes one portion anywhere, and more only on an icon; an icon is found from
    the second DRAG_MOTION on, and the last drag's is still lit at the first"""
    one, looked = [ENTER, MOTION, MOTION, LEAVE, DROP], [ENTER] + [MOTION] * 6 + [LEAVE]
    guest, other, text = ("guest", -37, -15, "all"), ("dumpster", -37, 65, "all"), ("a text", -37, -15)

    def files(n):
        return [("C:\\files\\%0247d" % k, b"%d" % k) for k in range(n)]

    def ground(n=2, icons=(guest, other), xy=(400, 300), kw={}, **how):
        r = Run(Server(**kw), xy=xy)
        r.background65(icons=[Icon(name, xy[0] + dx, xy[1] + dy, *a) for name, dx, dy, *a in icons], **how)
        return r.drop(files(n))

    def there(r, where, portions=1, title="FmBackground", first=looked):
        r.taken(title)
        same(r.program.went, [(r.wanted[0], where)] * portions, "where they went")
        same(r.program.heard, first * (portions > 1) + one * portions, "what the desktop has heard")
        same(r.server.asked.count(73), 5 * (1 + r.folder) * (portions > 1), "pictures")
        need(r.ms < 250 * (portions + 1), "%d ms", r.ms)
    for kept in (None, "guest", "dumpster"):
        for n in (1, 2, 174):
            there(ground(n, kept=kept), "guest")
            there(ground(n, icons=(text, other), kept=kept), None)
            there(ground(n, icons=(("jot", -37, -15, "some"), other), kept=kept), None)
            there(ground(n, icons=(other,), kept=kept), None)
        for n, m in ((7000, 1), (7001, 2), (14001, 3)):
            there(ground(n, kept=kept), "guest", m)
            if m == 1:
                continue
            for icons in ((text, other), (other,)):
                r = ground(n, icons=icons, kept=kept)
                r.desktop('"FmBackground" takes so many only on a folder')
                same((r.program.heard, r.program.went), (looked, []), "what the desktop has heard, and got")
    for how in (dict(order="l"), dict(proxy=True), dict(kw=dict(lag=0)), dict(kw=dict(lag=40)), dict(kw=dict(lag=0, grain=60000)), dict(ask="hasty")):
        for n in (2, 7001):
            ground(n, kept="dumpster", **how).taken("FmBackground")
    for k in (1, 2):                                              # (one isn't answered: the drag begins again)
        for n in (2, 7001):
            r = ground(n, kept="dumpster", skips=[(1, k)])
            r.taken("FmBackground")
            same(r.program.heard[:k + 2], [ENTER] + [MOTION] * k + [LEAVE], "what the desktop has heard")
            need(3000 <= r.ms < 4000, "%d ms", r.ms)
    # how the background is known: by another window of its program, if that isn't too far behind
    for how in (dict(at=15), dict(others=40), dict(at=7, others=40)):
        there(ground(**how), "guest")
    for how in (dict(at=16), dict(named=None), dict(named=None, others=3), dict(named="FmBackdrop"), dict(own=False)):
        r = ground(**how)
        r.taken("")
        same(r.server.asked.count(15), 1, "questions for the windows there are")
    r = ground(cls=("fmDialog", "FileManager"))
    r.taken("fmDialog")
    same(r.server.asked.count(15), 0, "questions for the windows there are")
    r = Run(Server())                                             # (a window of no class before it: somebody else's)
    g = r.background65(icons=[Icon("guest", 363, 285, "all")])
    w = r.frame(title=None, cls=None, op=COPY)
    r.drop().taken("")
    same((g.heard, w.went), ([], [(None, None)]), "what the background has heard, and where they went")

    # a folder's window: everything is as in the others, but for the second DRAG_MOTION, and how many it takes
    def window(n=2, icons=(), **how):
        r = Run(Server())
        r.frame(cls=("FileManager", "FileManager"), icons=icons, new=True, **how)
        return r.drop(files(n))
    inner, beside = Icon("inner", 60, 110, "all"), Icon("beside", 170, 110, "all")
    for kept in (None, "inner", "beside"):
        for n, m in ((1, 1), (34, 1), (7000, 1), (7001, 2)):
            t = "/usr/people/guest"
            there(window(n, (inner, beside), kept=kept), "inner", m, t)
            there(window(n, (Icon("a text", 60, 110), beside), kept=kept), None, m, t)
            there(window(n, (Icon("jot", 60, 110, "some"), beside), kept=kept), None, m, t)
            there(window(n, (beside,), kept=kept), None, m, t)
    # the connection ends after every byte, either way
    def cut(n, which=None, k=0):
        s = Server(lag=0)
        s.visuals = 0
        r = Run(s)
        r.background65(icons=[Icon("guest", 363, 285, "all")], took=20)
        if which:
            setattr(s, "cut_" + which, k)
        return r.drop(files(n))
    for n in (2, 200, 7001):
        r = cut(n)
        for which, size in (("up", r.link.sent), ("down", r.server.down)):
            for k in random.sample(range(size + 1), min(size, 800 if n < 7000 else 8)):
                r = cut(n, which, k)
                o = outcome(r)
                need(r.ms < 14000 and (o == "taken" or "broke off" in r.log[0]), "%d ms, log %r", r.ms, r.log)


def t_turns():
    """one drag at a time: B2R's wait for each other, and for a button of IRIX's mouse, with which somebody
    may drag something there: the window doesn't answer then"""
    x, p = '"/usr/people/guest" ', 33
    files = [("C:\\files\\%0247d" % k, b"%d" % k) for k in range(2 * p + 5)]

    def run(presses=(), files=None, cls=("FileManager", "x"), others=0, **how):
        """presses: from when to when a button is down, in ms from the drop on"""
        r = Run(Server())
        r.frame(cls=cls, **how)
        r.others, r.server.presses = others, [(clock.value + a, clock.value + b) for a, b in presses]
        r.drop(files)
        r.entered = [t - r.began for t in r.server.entered]
        return r
    r = run()
    r.taken()
    same((r.turns, len(r.entered)), (1, 1), "turns, and drags")
    r = run(files=files)
    r.taken()
    same((r.turns, len(r.entered)), (4, 4), "turns, and drags (one to see where they go)")
    for f in (None, files):                                       # (another drop has the turn for long)
        for wait in (3000, 100000):
            r = run(files=f, others=wait)
            r.taken()
            need(r.ms < r.turns * wait + 300, "%d ms, with %d turns", r.ms, r.turns)
    # somebody has a button down when it is dropped: for a moment, for longer, or all the time
    for f in (None, files):
        for ms in (0, 50, 249, 250, 251, 5000, 59000):
            r = run([(0, ms)], f)
            r.taken()
            need(ms + (250 if ms else 0) <= r.entered[0] < ms + 550, "the drag begins after %d ms, with the button down for %d", r.entered[0], ms)
            same(r.turns, len(r.entered), "turns")
        for ms in (61000, 10 ** 9):
            r = run([(0, ms)], f)
            r.desktop("a button of IRIX's mouse is down all the time")
            same((r.entered, r.turns), ([], 1), "drags, and turns")
            need(60000 <= r.ms < 60700, "%d ms", r.ms)
        for a, b in ((5050, 7000), (5200, 5230), (5200, 7000)):   # (it is pressed again at once)
            r = run([(0, 5000), (a, b)], f)
            r.taken()
            need(r.entered[0] >= (b + 250 if b == 7000 else 5250), "the drag begins after %d ms", r.entered[0])
    # ... or presses it while the window makes up its mind: there is no answer, or one that comes too late to drop them
    for busy, a, b, drags in ((400, 200, 2000, 2), (400, 200, 300, 1), (400, 200, 10000, 2), (2900, 100, 2800, 1), (2900, 2000, 20000, 2)):
        for deaf in (True, False):
            for f in (None, files):
                r = run([(a, b)], f, busy=busy, deaf=deaf)
                r.taken()
                need(r.entered[1:2] >= [b + 250] or drags == 1, "drags at %r", r.entered)
                same((len(r.entered), r.turns), ((4 if f else 1) + (drags > 1 and (deaf or not f)),) * 2, "drags, and turns")       # (a look needs only the answer)
    # ... before a portion, while the last one is copied, or all the time: the rest is for the Desktop
    for k in (1, 2):
        for cls in (("FileManager", "x"), ("other", "x")):
            n = (p if cls[0] == "FileManager" else 174) * 2 + 5
            many = [("C:\\files\\%0247d" % i, b"%d" % i) for i in range(n)]
            for ms in (300, 30000, 10 ** 9):
                r = Run(Server())
                r.frame(cls=cls, out=100)
                r.program.then = {k: (0, lambda: r.server.presses.append((clock.value, clock.value + ms)))}
                r.drop(many)
                if ms < 10 ** 9:
                    r.taken()
                    need(ms < r.ms < ms + 1500, "%d ms", r.ms)
                else:
                    r.desktop("a button of IRIX's mouse is down all the time", after=k * (n // 2 - 2))
                    need(60000 <= r.ms < 61000, "%d ms", r.ms)
    got = {}
    for _ in range(300):                                          # (and at any time)
        t, presses = 0, []
        for _ in range(random.randint(1, 12)):
            t += random.choice((0, 100, 400, 1000, 3000)) + random.randint(0, 300)
            presses.append((t, t + random.choice((30, 300, 2000, 8000))))
            t = presses[-1][1]
        r = run(presses, files, took=random.choice((5, 300, 2000)), out=random.choice((0, 300, 2000)), deaf=random.random() < .7, site=((random.choice((2, 200, 1500)), MOTION, 3),))
        o = outcome(r)
        got[o] = got.get(o, 0) + 1
        need(o == "taken" or o == "desktop" and r.log[0].endswith(("doesn't answer", "is down all the time")), "the log: %r", r.log)
    need(got["taken"] > 270, "what came of it: %r", got)
    # two at once, in the same IRIX: one has its way whenever the other one waits for something and it isn't its turn
    for one, two in ((None, None), (files, None), (None, files), (files, files)):
        for k in list(range(30)) + [40, 60, 100, 200]:
            grain = random.choice((1, 10, 90))                    # (its clock may stand still for a while)
            r, q = Run(Server(grain=grain)), Run(Server(grain=grain))
            q.server.t0, q.server.round, q.server.times = r.server.t0, r.server.round, r.server.times
            r.frame(out=600)
            q.frame(title="/usr/people/second", out=600)
            waits = [k]

            def besides():
                if waits and not r.held:
                    waits[0] -= 1
                    if waits[0] < 0:
                        waits.clear()
                        q.drop(two).taken("/usr/people/second")
                        Link.now, r.away = r, q.ms
            r.besides = besides
            r.drop(one).taken()
            need(q.link or k > 12, "there was no second one, with %d", k)
    same(g_mutexes.value, 1, "mutexes")


def t_failure():
    """it doesn't want them after all; or it had begun, so that a person has stopped it"""
    for how in (dict(), dict(look=None), dict(took=20000), dict(ask="end")):
        r = Run(Server())
        r.frame(end="XmTRANSFER_FAILURE", **how)
        r.drop().desktop('"/usr/people/guest" didn\'t take them')
    for how in (dict(use=1), dict(use=1, took=20000)):
        r = Run(Server())
        r.frame(end="XmTRANSFER_FAILURE", **how)
        r.drop().neither('"/usr/people/guest" stopped before the end')


def t_gone():
    """its window goes while it has the names: it has looked for them, or it hasn't"""
    for ms in (0, 100, 25000, 100000):
        for look, use in ((1, 0), (1, 2), (ms + 100, 0)):
            r = Run(Server())
            r.frame(dies=ms, look=look, use=use)
            r.drop().neither('"/usr/people/guest" is gone')
            need(ms < r.ms < ms + 12000, "%d ms", r.ms)
        r = Run(Server())
        r.frame(dies=ms, look=None)
        r.drop().desktop('"/usr/people/guest" is gone')
        need(ms < r.ms < ms + 12000, "%d ms", r.ms)


def t_nohost():
    """the desktop says that all is well, but it has found nothing: /host isn't there"""
    r = Run(Server())
    r.frame(look=None)
    r.drop().desktop("IRIX doesn't find it in /host")
    need(1000 <= r.ms < 1400, "%d ms", r.ms)
    r = Run(Server())
    r.frame(look=700)                                             # (it starts a program, which looks)
    r.drop().taken()
    g_mounted.value = 0
    r = Run(Server())
    r.frame()
    r.drop()
    g_mounted.value = 1
    same((r.copied, r.log, r.link), ([[f for f, _ in r.files]], [], None), "a drop before there is a /host")
    r = Run(Server())
    r.frame()
    r.drop(place=NOWHERE)
    same((r.copied, r.log, r.link), ([[f for f, _ in r.files]], [], None), "a drop beside the display")


def t_left():
    """some can't be had: that is said when the rest is there; all: that is the copy's to say"""
    r = Run(Server())
    r.frame()
    r.drop([("C:\\big", BIG), ("C:\\a", b"a"), ("C:\\locked", 5), ("C:\\b", b"b")]).taken(left=2)
    same(r.told, ["Left out: 2. The first: C:\\big (2 GB or more: too big for IRIX)"], "the message")
    for why, words in ((5, "errorF"), (NOMEM, "there is no memory for it")):
        r = Run(Server())
        r.frame()
        r.drop([("C:\\a", b"a"), ("C:\\" + "n" * 900, why)]).taken(left=1)
        same(r.told, ["Left out: 1. The first: C:\\" + "n" * 597 + " (" + words + ")"], "the message")
    r = Run(Server())
    r.frame()
    r.drop([("C:\\big", BIG), ("C:\\locked", 5)]).desktop("Windows can't read any of it")
    same(r.program.heard, [], "what the program has heard")
    r = Run(Server())
    r.frame()
    r.nostage = 0
    r.drop().desktop("Windows can't read any of it")


def t_table():
    """the table of targets: ours is in it, has to go into it, or it is of no use"""
    for lists in (0, 1, 30):
        r = Run(Server(lists=lists))
        r.frame()
        r.drop().taken()
        need(36 not in r.server.asked, "the server was grabbed for nothing")
    for n in (0, 1, 5, 800):
        s = Server()
        icon = s.atom("_SGI_ICON")
        t = [[icon, s.atom("X")], [], [s.atom("X")]] * n
        s.set_table(t)
        r = Run(s)
        r.frame()
        r.drop().taken()
        same(s.table(), t + [[icon]], "the table")
        g = s.asked.index(36)
        same(s.asked[g:g + 4], [36, 20, 18, 37], "what was asked while the server was grabbed")
    for t in (("ours", "X"), ("X", "ours", "both"), ("both", "ours", "both"), ("ours", "ours")):
        s = Server()
        s.set_table([dict(ours=[s.atom("_SGI_ICON")], X=[s.atom("X")], both=[s.atom("_SGI_ICON"), s.atom("X")])[k] for k in t])
        r = Run(s)
        r.frame()
        r.drop().taken()
        need(36 not in s.asked, "the server was grabbed for nothing")
    s = Server()
    icon = s.atom("_SGI_ICON")
    s.set_table([[s.atom("X")]])
    s.before_grab = lambda: s.set_table([[s.atom("X")], [s.atom("Y")], [icon]])
    r = Run(s)
    r.frame()
    r.drop().taken()
    same(s.table(), [[s.atom("X")], [s.atom("Y")], [icon]], "the table that another program has changed")
    for spoil in ("order", "short", "count", "last", "more", "tiny", "long", "none", "type", "screen", "kind", "windowless"):
        s = Server()
        a, icon = s.atom("_MOTIF_DRAG_TARGETS"), s.atom("_SGI_ICON")
        typ, fmt, d = s.drag.props[a]
        if spoil == "order":
            s.set_table([[icon]], b"l")
        elif spoil == "short":
            s.drag.props[a] = (typ, fmt, d[:random.randrange(8, len(d) - 1)])
        elif spoil == "count":
            s.drag.props[a] = (typ, fmt, d[:8] + b"\xff\xff" + d[10:])
        elif spoil == "last":
            s.set_table([[s.atom("X")]])
            d = s.drag.props[a][2]
            s.drag.props[a] = (typ, fmt, d[:8] + b"\0\2" + d[10:])
        elif spoil == "more":
            s.set_table([[s.atom("X")]])
            d = s.drag.props[a][2]
            s.drag.props[a] = (typ, fmt, d[:2] + b"\0\2" + d[4:])
        elif spoil == "tiny":
            s.drag.props[a] = (typ, fmt, b"B\0\0\0")
        elif spoil == "kind":
            w = s.atom("_MOTIF_DRAG_WINDOW")
            s.roots[0].props[w] = (33, 8, s.roots[0].props[w][2])
        elif spoil == "long":
            s.set_table([[s.atom("X")] * 20000])
        elif spoil == "none":
            del s.drag.props[a]
        elif spoil == "type":
            s.drag.props[a] = (typ, 32, d + bytes(-len(d) % 4))
        elif spoil == "screen":
            del s.roots[0].props[s.atom("_MOTIF_DRAG_WINDOW")]
        else:
            s.destroy(s.drag.n)
        r = Run(s)
        r.frame()
        r.drop().desktop("IRIX has no table of what can be dragged")
        same(r.program.heard, [], "what the program has heard")


def t_screens():
    """two displays are two screens; the table belongs to all of them"""
    for pipe in range(3):
        for where in range(3):
            s = Server(screens=3)
            w = s.roots[0].props.pop(s.atom("_MOTIF_DRAG_WINDOW"))
            s.roots[where].props[s.atom("_MOTIF_DRAG_WINDOW")] = w
            for k in range(where):                                # (what screens before it say makes no sense)
                s.roots[k].props[s.atom("_MOTIF_DRAG_WINDOW")] = (33, 32, b"") if random.random() < .5 else (33, 8, w[2])
            r = Run(s, xy=(random.randint(0, 1279), random.randint(0, 1023)), pipe=pipe)
            r.frame()
            r.drop().taken()
    r = Run(Server(), pipe=1)
    r.drop().desktop("IRIX shows no windows on that display")
    r = Run(Server(screens=12), pipe=7)
    r.frame()
    r.drop().taken()
    for xy in ((0, 0), (4095, 4095), (1279, 0)):
        s = Server(size=(4096, 4096))
        r = Run(s, xy=xy)
        r.frame()
        r.drop().taken()


def t_nobody_in():
    """there is no server, or it lets nobody in"""
    r = Run(None)
    r.drop().desktop("all of B2R's connections to IRIX are in use")
    silent, late, broken, odd = "IRIX's X server doesn't answer", "IRIX's X server takes too long", "the connection to IRIX's X server broke off", "what IRIX's X server says makes no sense"
    for how, why, least, most in ((dict(answers="refused"), "IRIX has no X server running", 0, 10), (dict(answers="reset"), broken, 0, 10),
                                  (dict(answers="silent"), silent, 4900, 5200), (dict(answers="silent", silence=3000), silent, 2900, 3200),
                                  (dict(answers="dumb"), silent, 4900, 5200), (dict(mute=True), late, 4900, 5200), (dict(deaf=True), late, 4900, 5200),
                                  (dict(more_screens=1), odd, 0, 50), (dict(more_screens=-1), odd, 0, 50),
                                  (dict(kinds=[3, 65535, 1]), odd, 0, 50), (dict(kinds=[65535] * 255), odd, 0, 50)):
        s = Server()
        s.visuals = 0
        for k, v in how.items():
            setattr(s, k, v)
        r = Run(s)
        r.frame()
        r.drop().desktop(why)
        need(least <= r.ms <= most, "%s: %d ms", how, r.ms)
    for reason in (b"Client is not authorized to connect to Server", b"", b"a\nb", b"x" * 255):
        s = Server()
        s.answers, s.reason = "no", reason
        r = Run(s)
        r.drop().desktop("IRIX's X server doesn't let B2R in: " + reason.replace(b"\n", b" ").decode()[:127])


def t_end():
    """the server takes its time to end its side, or never does"""
    for ms, least, most in ((700, 700, 900), (10 ** 9, 1000, 1200)):
        s = Server()
        s.end_ms = ms
        r = Run(s)
        r.frame()
        r.drop()
        same((r.copied, r.program.said, r.link.reset), ([], "XmTRANSFER_SUCCESS", ms > 1000), "what came of it")
        need(least <= r.ms <= most, "%d ms", r.ms)


def t_busy():
    """events all the time while the desktop copies, many more than can wait"""
    s = Server()
    r = Run(s)
    r.frame(took=3000)

    def more():
        if not r.link.closed:
            s.send(b"".join(bytes([random.choice((22, 31, 33, 34, 161))]) + random.randbytes(31) for _ in range(random.randint(1, 20))))
            s.later(10, more)
    s.later(200, more)
    r.drop().taken()


def t_long_answer():
    """the longest answer that there is room for, one word more, and much more: all of it comes.  And one
    whose value is longer than it says"""
    for words, good in ((81912, True), (81913, False), (1 << 20, False), (1 << 24, False)):
        s = Server()
        a = s.atom("_MOTIF_DRAG_RECEIVER_INFO")

        def spoil(d):
            if d[0] == 1 and d[1] == 8 and d[8:12] == struct.pack(">I", a):
                d = d[:4] + struct.pack(">I", words) + d[8:] + bytes([0xa5]) * (4 * words - (len(d) - 32))
            return d
        s.spoil, s.end_ms = spoil, 500
        r = Run(s)
        r.frame()
        r.drop()
        r.taken() if good else r.desktop("what IRIX's X server says makes no sense")
        need(good or r.ms < 100, "%d ms", r.ms)
    s = Server()                                                  # (more than was asked for)
    s.spoil = lambda d: d[:4] + struct.pack(">IIII", 5000, 31, 0, 20000) + d[20:32] + b"t" * 20000 if d[0] == 1 and d[1] == 8 and d[32:38] == b"title!" else d
    r = Run(s)
    r.frame(title="title!")
    r.drop().taken(title="t" * 200)
    s = Server()
    a = s.atom("_MOTIF_DRAG_TARGETS")
    s.spoil = lambda d: d[:16] + struct.pack(">I", 1 << 30) + d[20:34] + b"\xff\xff" + d[36:] if d[0] == 1 and d[1] == 8 and d[8:12] == struct.pack(">I", a) else d
    r = Run(s)
    r.frame()
    r.drop().desktop("IRIX has no table of what can be dragged")


def t_many():
    """thousands of files, and a server that takes them slowly"""
    for n, how in ((5000, dict()), (1500, dict(chunk=900, stall=.5, lag=0))):
        r = Run(Server(**how))
        r.frame()
        r.slow = 2
        r.drop([("C:\\files\\number %d" % k, b"number %d" % k) for k in range(n)]).taken()
    r = Run(Server(stall=.95))                                    # (reading them took longer than anything else may)
    r.frame()
    r.slow = 20000
    r.drop().taken()


def t_long():
    """a copy that takes an hour: the server hears of us now and then, and nothing else happens"""
    r = Run(Server())
    r.frame(took=3600000)
    r.drop().taken()
    n = r.server.asked.count(14)
    need(300 <= n <= 361 and 3600000 < r.ms < 3601000, "%d questions in %d ms", n, r.ms)
    r = Run(Server(stall=.6))
    r.frame(took=300000)
    r.drop().taken()


def t_noise():
    """events that nobody asked for, and errors, among the answers; too many of them"""
    def more(d):
        e = b""
        for _ in range(random.randint(0, 3)):
            k = random.choice((0, 2, 12, 14, 17, 18, 19, 22, 29, 31, 33, 33 | 128, 34, 161))
            e += bytes([k, 8]) + (b"\xff\xfe" if k == 0 else b"\0\1") + random.randbytes(28)
        return e + d
    for _ in range(60):
        s = Server()
        s.spoil = more
        r = Run(s)
        r.frame()
        r.drop().taken()
    s = Server()                                                  # (that many, but nobody waits for those)
    s.spoil = lambda d: b"".join(bytes([random.choice((0, 12, 22, 31, 33, 34, 158)), 8]) + (b"\xff\xfe" + bytes(28)) for _ in range(100)) + d
    r = Run(s)
    r.frame()
    r.drop().taken()
    s = Server()
    s.spoil = lambda d: (bytes([33 | 128, 8]) + bytes(30)) * 100 + d
    r = Run(s)
    r.frame()
    r.drop().desktop("what IRIX's X server says makes no sense")


def outcome(r):
    """whatever happened, it went one way"""
    same(len(r.log), 1, "lines in the log")
    if r.log[0].startswith("b2r: what was dropped goes"):
        n = r.log[0].split("after the first ")
        n = int(n[1].split(":")[0]) if len(n) > 1 else 0
        same(r.copied, [[f for f, _ in r.files[n:]]], "copies to the Desktop")
        need(not r.used or len(r.stages) == n // r.portion, "a copy to the Desktop of what IRIX has")
        return "desktop"
    same(r.copied, [], "copies to the Desktop")
    need(r.program and r.program.files is not None, "IRIX has nothing: %s", r.log[0])
    return "taken" if r.log[0].startswith("b2r: dropped into") else "neither"


def t_cut():
    """the connection ends after every byte, either way"""
    def run(files, which=None, k=0):
        s = Server(lag=0)
        s.visuals = 0
        r = Run(s)
        r.frame(title="x", took=20, wide=160)
        if which:
            setattr(s, "cut_" + which, k)
        return r.drop(files)
    words = []
    for files in (None, [("C:\\files\\%0247d" % k, b"%d" % k) for k in range(40)]):               # (one portion, and two)
        r, got = run(files), {}
        r.taken("x")
        up, down = r.link.sent, r.server.down
        for which, n in (("up", up), ("down", down)):
            for k in range(n + 1) if files is None else random.sample(range(n + 1), 800):
                r = run(files, which, k)
                o = outcome(r)
                got[o] = got.get(o, 0) + 1
                need(r.ms < 14000 and (o == "taken" or "broke off" in r.log[0]), "%d ms, log %r", r.ms, r.log)
        same(set(got) | {"taken"}, {"desktop", "neither", "taken"}, "what came of it")
        words.append("%d bytes there, %d back: %d to the Desktop, %d with a word, %d taken" % (up, down, got["desktop"], got["neither"], got.get("taken", 0)))
    return "; ".join(words)


def t_spoilt():
    """a server whose answers are damaged: anything may come of it, but it comes to an end"""
    got = {}
    for _ in range(4000):
        s = Server(lag=random.choice((0, 3)))
        rate = random.choice((.02, .1, .3))

        def spoil(d):
            if random.random() > rate:
                return d
            d = bytearray(d)
            how = random.randrange(6)
            if how < 3:
                for _ in range(random.randint(1, 4)):
                    d[random.randrange(len(d))] = random.choice((0, 1, 8, 31, 127, 128, 255, random.randrange(256)))
            elif how == 3:
                d[4:8] = struct.pack(">I", random.choice((1, 7, 1000, 65535, 81911, 81912, 81913, 1 << 20, 1 << 30, 0xffffffff)))
            elif how == 4:
                del d[random.randrange(len(d)):]
            else:
                d += random.randbytes(random.randint(1, 200))
            return bytes(d)
        s.spoil, s.life = spoil, 60000
        r = Run(s)
        files = None
        if random.random() < .2:                                  # (several portions; a place with an icon, or without)
            r.frame(icons=(Icon("inner", 60, 110, random.choice(("all", ""))),)[:random.randrange(2)], out=random.choice((0, 300, None)))
            files = [("C:\\files\\%0247d" % k, b"%d" % k) for k in range(40)]
        else:
            r.frame()
        Link.now = r
        try:
            r.drop(files)
        except Bad as e:
            need(r.trouble and not str(e).startswith("AccessViolation"), "%s", e)   # (the server doesn't know what is asked of it then)
            need(len(r.copied) <= 1 and len(r.log) == 1 and g_blocks.value == 0, "%d copies, log %r, %d blocks", len(r.copied), r.log, g_blocks.value)
            o = "confused"
        else:
            o = outcome(r)
        got[o] = got.get(o, 0) + 1
        need(r.ms < 150000, "%d ms", r.ms)
    return ", ".join("%d %s" % (n, o) for o, n in sorted(got.items()))


def t_greetings():
    """a server whose greeting is damaged"""
    class Odd(Server):
        def greet(self):
            super().greet()
            t, d = self.out.pop()
            self.let_in = True
            d = bytearray(d)
            for _ in range(random.randint(1, 3)):
                k = random.choice((random.randrange(8), 24 + random.randrange(16), random.randrange(len(d))))
                d[k] = random.choice((0, 1, 2, 255, random.randrange(256)))
            if random.random() < .3:
                d = d[:random.randrange(8, len(d))]
            self.out.append((t, bytes(d)))
    for _ in range(3000):
        s = Odd(screens=random.randint(1, 3))
        s.life = 10000
        r = Run(s)
        r.frame()
        Link.now = r
        try:
            r.drop()
        except Bad as e:
            need(r.trouble and len(r.copied) <= 1 and len(r.log) == 1 and g_blocks.value == 0, "%s", e)
        else:
            outcome(r)
        need(r.ms < 20000, "%d ms", r.ms)


def t_memory():
    """there is no memory, or no thread"""
    for k in range(1, 5):
        r = Run(Server())
        r.frame()
        data, r.nomemory = r.ready([("C:\\a", b"a")]), True
        g_fail.value = k
        lib.drop_files(HWND, data, len(data), 400 | 300 << 12)
        g_fail.value = 0
        lib.drop_tick()
        need(not r.trouble, "%s", r.trouble)
        same(g_blocks.value, 0, "with call %d failing: blocks of memory that are left", k)
        need((r.copied == [["C:\\a"]]) != bool(r.program.said), "with call %d failing: %r, %r", k, r.copied, r.program.said)
    g_nothread.value = 1
    r = Run(Server())
    r.frame()
    r.drop()
    g_nothread.value = 0
    same((r.copied, r.log), ([[f for f, _ in r.files]], []), "without a thread")


def t_lines():
    """lines that wait for the log come in their order"""
    r = Run(Server())
    Link.now = r
    for name in "abc":
        q = Run(Server())
        q.frame(title=name)
        data = q.ready([("C:\\x", b"x")])
        lib.drop_files(HWND, data, len(data), 400 | 300 << 12)
        need(not q.trouble and not q.log, "%r, %r", q.trouble, q.log)
    Link.now = r
    lib.drop_tick()
    same(r.log, ['b2r: dropped into IRIX, on "%s": x' % n for n in "abc"], "the log")
    same(g_blocks.value, 0, "blocks of memory that are left")


def main():
    faulthandler.enable()
    faulthandler.dump_traceback_later(300, exit=True)
    only, bad = sys.argv[3:], 0
    for t in (t_folder, t_copying, t_nobody, t_site, t_asking, t_rows, t_portions, t_waiting, t_one_place, t_background, t_desktop65, t_turns, t_failure, t_gone, t_nohost, t_left, t_table, t_screens, t_nobody_in, t_end, t_busy, t_long_answer, t_many,
              t_long, t_noise, t_cut, t_spoilt, t_greetings, t_memory, t_lines):
        name = t.__name__[2:]
        if only and name not in only:
            continue
        random.seed("%d %s" % (SEED, name))
        t0 = time.time()
        try:
            said = t()
            print("%-11s ok%s  (%.1f s)" % (name, ": " + said if said else "", time.time() - t0), flush=True)
        except Exception as e:
            bad += 1
            print("%-11s FAILED: %s  (line %s)" % (name, e, e.__traceback__.tb_next.tb_lineno if e.__traceback__.tb_next else "?"), flush=True)
            g_fail.value = g_nothread.value = g_blocks.value = 0
            g_mounted.value = 1
    if bad:
        print("droptest: %d of them failed (seed %d)" % (bad, SEED))
    sys.exit(bad != 0)


main()
