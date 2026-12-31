"""Files into IRIX and out of it (host/copy.asm), tested without the emulator.

    python -I -X utf8 test/copytest.py [build\\copytest.dll] [SEED [TEST...]]      (build.ps1 -Test)

The module is loaded as a DLL (test/copytest.asm), and this program is all that is around it: IRIX
with its rshd, its shell scripts' work and its tar, the link to it, and the person who is asked.
IRIX's side is written after 6.5.5 (rshd, tar) and what 5.3 and 6.2 did when tried
(docs/files.md "Copies"); every command and every byte of every archive that comes is checked.

  - trees of files both ways, with every kind of name, size, date and mode, over a link that takes and
    gives a few bytes at a time or many;
  - who is asked for, who is let in, what is there already, no room, files that can't be read;
  - stopped in the middle, broken off in the middle: no half of a file stays;
  - archives that lie: names that lead out of the folder, Windows' own names, links, wrong sums and
    sizes, and archives with bytes changed at random.  Nothing is ever written outside the folder.
"""

import ctypes
import fnmatch
import importlib.util
import os
import random
import shutil
import stat
import struct
import subprocess
import sys
import tempfile
import threading
import time

HERE = os.path.dirname(os.path.abspath(__file__))
DLL = os.path.abspath(sys.argv[1]) if len(sys.argv) > 1 else os.path.join(os.path.dirname(HERE), "build", "copytest.dll")
SEED = int(sys.argv[2]) if len(sys.argv) > 2 else 1

spec = importlib.util.spec_from_file_location("cdromtest", os.path.join(HERE, "cdromtest.py"))
cdromtest = importlib.util.module_from_spec(spec)
spec.loader.exec_module(cdromtest)
Bad, need, NOW, YEARS, irix_date, looks_exec, latin, apart, long, write = (
    getattr(cdromtest, n) for n in "Bad need NOW YEARS irix_date looks_exec latin apart long write".split())

FREE, ASKED, OPEN, DEAD = range(4)
SILENT, REFUSED, RESET = 1, 2, 3
IN, OUT, LIST = 1, 2, 3
OVER, BOTH = 1, 2
(WAIT, DONE, PART, STOPPED, NOANSWER, NOSHELL, LOGIN, NOBODY, DIR, ROOM, THERE, CANTREAD, CANTWRITE, NONE, BROKEN, FAULT, DENIED) = range(17)
YES, NO, CANCEL, OK = 6, 7, 2, 1
TAPE = 10240

# ── the module ──────────────────────────────────────────────────────────────────────────────────

P, U = ctypes.c_void_p, ctypes.c_uint32
lib = ctypes.WinDLL(DLL)
for name, res, args in (("copy_new", P, [ctypes.c_size_t]), ("copy_queue", U, [P]), ("copy_answer", U, [U]), ("copy_stop", None, [U]),
                        ("copy_tick", None, []), ("copy_name", None, [ctypes.c_char_p, U, P]), ("os_vfree", None, [P])):
    f = getattr(lib, name)
    f.restype, f.argtypes = res, args
T_STATE, T_ERR, T_EOF, T_NEWS, T_SIZE, J_HWND, J_WIN, J_NAMES, J_GLOBS, J_KIND, J_FLAGS, J_USER, J_DIR = (U * 13).in_dll(lib, "g_places")
ctypes.c_uint64.in_dll(lib, "g_rtc_date").value = (NOW.year << 40 | NOW.month << 32 | NOW.day << 24 | NOW.hour << 16 | NOW.minute << 8 | NOW.second)
U.in_dll(lib, "g_rtc_years").value = YEARS


class Gone(Exception):
    """the other side has closed the connection"""


class End:
    """IRIX's end of a connection, and the link's record of it (host/link.inc's tc_t)"""
    WINDOW = 60000

    def __init__(self, chunk):
        self.mem = ctypes.create_string_buffer(T_SIZE + 64)
        self.c = (ctypes.addressof(self.mem) + 63) & ~63
        self.cv = threading.Condition()
        self.up, self.down = bytearray(), bytearray()             # to IRIX, and from it
        self.shut = self.closed = False
        self.chunk = chunk
        self.set(T_STATE, ASKED)

    def get(self, f):
        return U.from_address(self.c + f).value

    def set(self, f, v):
        U.from_address(self.c + f).value = v

    def news(self):
        self.set(T_NEWS, self.get(T_NEWS) + 1 & 0xffffffff)
        self.cv.notify_all()

    def become(self, state, err=0):
        with self.cv:
            self.set(T_ERR, err)
            self.set(T_STATE, state)
            self.news()

    # IRIX's side
    def read(self, n):
        """n bytes; fewer only at the stream's end"""
        out = bytearray()
        with self.cv:
            while len(out) < n:
                self.cv.wait_for(lambda: self.up or self.shut or self.closed, 30)
                if self.closed and not self.up:
                    raise Gone
                if not self.up:
                    break
                k = min(n - len(out), len(self.up))
                out += self.up[:k]
                del self.up[:k]
                self.news()
        return bytes(out)

    def string(self):
        out = bytearray()
        while (b := self.read(1)) != b"\0":
            need(b, "a string without its 0: %r", bytes(out))
            out += b
        return bytes(out).decode("latin-1")

    def line(self):
        """a line as sh's read takes it: a \\ makes the next character itself"""
        out = bytearray()
        while (b := self.read(1)) != b"\n":
            need(b, "a line that doesn't end: %r", bytes(out))
            if b == b"\\":
                b = self.read(1)
                need(b == b"\\", "a lone \\ before %r", b)
            out += b
        return bytes(out).decode("latin-1")

    def write(self, b):
        if isinstance(b, str):
            b = b.encode("latin-1")
        with self.cv:
            for i in range(0, len(b), self.WINDOW):
                self.cv.wait_for(lambda: len(self.down) < self.WINDOW or self.closed, 30)
                if self.closed:
                    raise Gone
                self.down += b[i:i + self.WINDOW]
                self.news()

    def end(self):
        with self.cv:
            if self.get(T_STATE) != DEAD:
                self.set(T_EOF, 1)
                self.news()


class Link:
    """host/link.asm's functions, and the rest the module calls"""
    ends = {}
    irix = None
    log = []
    tells = []
    answers = []
    trouble = []
    num = 0                                                       # the number of the copy that was asked for last

    def open(port):
        w = Link.irix
        e = End(w.chunk)
        Link.ends[e.c] = e
        need(port == 514 or w.screen_port and port == 6000, "port %d", port)
        if w.answers != "yes" or port == 6000:
            e.become(DEAD, SILENT if w.answers == "silent" else REFUSED)
        else:
            threading.Thread(target=w.serve, args=(e,), daemon=True).start()
        return e.c

    def put(c, p, n):
        e = Link.ends[c]
        with e.cv:
            k = min(n, e.WINDOW - len(e.up), random.randint(1, e.chunk))
            if e.get(T_STATE) != OPEN or e.shut or k <= 0:
                return 0
            e.up += ctypes.string_at(p, k)
            e.cv.notify_all()
        w = Link.irix
        w.put += k
        if w.stop_at is not None and w.put >= w.stop_at:
            w.stop_at = None
            lib.copy_stop(0)
        return k

    def get(c, p, n):
        e = Link.ends[c]
        with e.cv:
            k = min(n, len(e.down), random.randint(1, e.chunk))
            ctypes.memmove(p, bytes(e.down[:k]), k)
            del e.down[:k]
            e.cv.notify_all()
        w = Link.irix
        w.got += k
        if w.stop_got is not None and w.got >= w.stop_got:
            w.stop_got = None
            lib.copy_stop(0)
        return k

    def shut(c):
        e = Link.ends[c]
        with e.cv:
            e.shut = True
            e.cv.notify_all()

    def close(c):
        e = Link.ends[c]
        with e.cv:
            need(not e.closed, "a connection closed twice")
            e.closed = True
            e.cv.notify_all()

    def wait(c, seen, ms):
        e = Link.ends[c]
        with e.cv:
            e.cv.wait_for(lambda: e.get(T_NEWS) != seen, ms / 1000)

    def tell(hwnd, text, how):
        Link.tells.append((hwnd, ctypes.wstring_at(text), how))
        need(how & 15 or lib.copy_answer(Link.num) != WAIT, "whoever waits for the copy has to wait until the message is read")
        return Link.answers.pop(0) if Link.answers else OK

    def line(s):
        Link.log.append(s.decode("utf-8"))


def guard(f):
    """f as a callback: what goes wrong in it is told by the test that runs"""
    def g(*a):
        try:
            return f(*a) or 0
        except Exception as e:
            Link.trouble.append("%s: %s" % (type(e).__name__, e))
            return 0
    return g


CALLS = [ctypes.WINFUNCTYPE(*t)(guard(f)) for f, t in (
    (Link.open, (P, U)), (Link.put, (U, P, P, U)), (Link.get, (U, P, P, U)), (Link.shut, (None, P)), (Link.close, (None, P)),
    (Link.wait, (None, P, U, U)), (Link.tell, (U, P, P, U)), (Link.line, (None, ctypes.c_char_p)))]
table = (P * 8).in_dll(lib, "g_calls")
for i, c in enumerate(CALLS):
    table[i] = ctypes.cast(c, P)


# ── IRIX ────────────────────────────────────────────────────────────────────────────────────────

class File:
    def __init__(self, kind, data=b"", mode=None, mtime=800000000, owner="root", link=""):
        self.kind, self.data, self.mtime, self.owner, self.link = kind, bytes(data), mtime, owner, link
        self.mode = (0o755 if kind == "d" else 0o644) if mode is None else mode


def octal(b, what):
    need(b[-1:] == b"\0" and all(48 <= c < 56 for c in b[:-1]), "%s: %r", what, b)
    return int(b[:-1], 8)


def record(name, kind="0", data=b"", mode=0o644, mtime=800000000, link="", size=None, total=None, magic=b"ustar\x0000", prefix=None):
    """an archive's entry as IRIX's tar writes it, or as it never would"""
    name = name if isinstance(name, bytes) else name.encode("latin-1")
    link = link if isinstance(link, bytes) else link.encode("latin-1")
    if prefix is None:
        prefix = b""
        if len(name) > 100:
            k = name.index(b"/", len(name) - 101)
            prefix, name = name[:k], name[k + 1:]
    h = bytearray(512)
    h[0:len(name)] = name
    h[100:108], h[108:116], h[116:124] = b"%07o\0" % mode, b"%07o\0" % 998, b"%07o\0" % 998
    h[124:136] = size if isinstance(size, bytes) else b"%011o\0" % (len(data) if size is None else size)
    h[136:148] = mtime if isinstance(mtime, bytes) else b"%011o\0" % mtime
    h[156:157] = kind.encode()
    h[157:157 + len(link)] = link
    h[257:265] = magic
    h[345:345 + len(prefix)] = prefix
    h[148:156] = b" " * 8
    h[148:156] = b"%06o\0 " % (sum(h) if total is None else total)
    need(len(h) == 512, "a header of %d bytes", len(h))
    return bytes(h) + data + b"\xa5" * (-len(data) % 512)         # (tar writes what its buffer has)


def tape(entries, flush=True):
    """entries (bytes) as a whole archive: whole records, and one more when the last one is full"""
    b = b"".join(entries) + bytes(1024)
    full = len(b) % TAPE == 0
    b += b"\x5a" * (-len(b) % TAPE)
    return b + (b"\x5a" * TAPE if full and flush else b"")


class Irix:
    def __init__(self, chunk=1 << 20):
        self.fs = {"/": File("d"), "/usr": File("d"), "/usr/people": File("d"), "/var": File("d"), "/var/tmp": File("d", mode=0o1777)}
        self.users = {"root": "open", "lp": "open", "guest": "open"}
        self.home = {"root": "/", "lp": "/var/spool/lp"}
        self.screen, self.screen_port = None, False               # (who is logged in there; True: its X server may be asked for)
        self.answers, self.chunk, self.free = "yes", chunk, 500000
        self.noise = self.says = ""
        self.icons, self.removed, self.ran = [], [], []
        self.put = self.got = 0
        self.stop_at = self.stop_got = None                       # stop it once so many bytes have gone, or come
        self.gives_up = self.breaks = self.hangs = None           # tar's end, the line's, IRIX's, after so many
        self.archive = None                                       # what tar writes, whatever is asked
        self.hold = None                                          # an event: it goes on with files only then
        self.patterns = self.names = None
        self.user("guest")

    def user(self, name, how="open"):
        self.users[name], self.home[name] = how, "/usr/people/" + name
        self.fs["/usr/people/" + name] = File("d", owner=name)

    def add(self, path, *a, **k):
        up = path.rpartition("/")[0] or "/"
        if up not in self.fs:
            self.add(up, "d")
        self.fs[path] = File(*a, **k)

    def join(self, d, name):
        out = [] if name.startswith("/") else [p for p in d.split("/") if p]
        for p in name.split("/"):
            if p == "..":
                out = out[:-1]
            elif p not in ("", "."):
                out.append(p)
        return "/" + "/".join(out)

    def within(self, d):
        """the names in the folder d"""
        d = d.rstrip("/") + "/"
        return sorted(k[len(d):] for k in self.fs if k.startswith(d) and k != d and "/" not in k[len(d):])

    def under(self, d):
        """all that is under the folder d, by its path from there"""
        d = d.rstrip("/") + "/"
        return {k[len(d):]: f for k, f in self.fs.items() if k.startswith(d) and k != d}

    def serve(self, e):
        try:
            self.rshd(e)
        except Gone:
            pass
        except Exception as x:
            Link.trouble.append("IRIX: %s: %s" % (type(x).__name__, x))
        e.end()

    def rshd(self, e):
        e.become(OPEN)
        need(e.string() == "", "a port for errors")
        ours, user, cmd = e.string(), e.string(), e.string()
        need(ours == user, "users %s and %s", ours, user)
        need(len(cmd) < 1010 and cmd.startswith("exec /bin/sh -c '") and cmd.endswith("'") and "'" not in cmd[17:-1] and "!" not in cmd and "\n" not in cmd, "the command: %s", cmd)
        how = self.users.get(user)
        if how != "open":
            e.write("\1" + ("Login incorrect.\n" if how is None else "Permission denied.\n"))
            return
        e.write("\0" + self.noise)
        need("echo b2r-begin; " in cmd, "no start")
        what = next(k for k in ("tar xoBf", "tar c", "ps -ef", "ls -ap", "telldesktop", "rm -f") if k in cmd)
        self.ran.append((what, user))
        e.write("b2r-begin\n")
        {"tar xoBf": self.files_in, "tar c": self.files_out, "ps -ef": self.who, "ls -ap": self.ls, "telldesktop": self.telldesktop, "rm -f": self.rm}[what](e, user)

    def who(self, e, user):
        e.write((self.screen + "\n" if self.screen else "") + "b2r-end 0\n")

    def lines(self, e):
        out = []
        while line := e.line():
            out.append(line)
        return out

    def cd(self, e, user, d):
        p = self.join(self.home[user], d)
        if p not in self.fs or self.fs[p].kind != "d":
            e.write("/bin/sh: %s:  does not exist\nb2r-end 1\n" % d)
            return None
        return p

    def may(self, user, path):
        """whether the user can write what is there"""
        f = self.fs[path]
        return user == "root" or f.owner == user and f.mode & 0o200 or f.mode & 0o002

    def files_in(self, e, user):
        d = e.line()
        if d == "":
            d = self.join(self.home[user], "Desktop")
            if d not in self.fs:
                self.add(d, "d", owner=user)
        d = self.cd(e, user, d)
        if d is None:
            return
        e.write("b2r-at\n%s\n/dev/root             xfs  9000000 1000000 %7d  12  /\n%d\n" % (d, self.free, not self.may(user, d)))
        if self.hold:
            self.hold.wait(30)
        while line := e.line():
            need(line not in (".", "..") and "/" not in line, "a name: %r", line)
            e.write("has\n" if self.join(d, line) in self.fs else "not\n")
        if self.hangs:
            with e.cv:
                e.cv.wait_for(lambda: e.closed, 30)
            return
        code = self.untar(e, d, user)
        if code is not None:
            e.write(self.says + "b2r-end %d\n" % code)

    def untar(self, e, d, user):
        read, seen = 0, set()

        def take(n):
            nonlocal read
            if self.breaks is not None and read + n > self.breaks:
                e.become(DEAD, RESET)
                raise Gone
            b = e.read(n)
            read += len(b)
            return b

        while True:
            h = take(512)
            if len(h) < 512:
                need(not h, "%d bytes of a header", len(h))
                e.write("tar: tape read error\n")
                return 2
            if not h[0]:
                break
            if self.gives_up is not None and read > self.gives_up:
                e.write("tar: write error: No space left on device\nb2r-end 2\n")
                return None
            need(h[257:265] == b"ustar\x0000" and h[148:156] == b"%06o\0 " % (sum(h[:148]) + 256 + sum(h[156:])), "a header: %r", h[:157])
            name = (h[345:500].rstrip(b"\0") + b"/" if h[345] else b"") + h[:100].rstrip(b"\0")
            need(b"\0" not in name and h[99] == 0 and not any(h[500:]) and not any(h[157:257]) and not any(h[265:345]), "a header's fields: %r", name)
            name, kind, size = name.decode("latin-1"), chr(h[156]), octal(h[124:136], "a size")
            mode, when = octal(h[100:108], "a mode"), octal(h[136:148], "a date")
            need(octal(h[108:116], "an owner") == octal(h[116:124], "a group") == 0, "an owner")
            need(name not in seen, "%s twice", name)
            seen.add(name)
            parts = name.rstrip("/").split("/")
            need(all(p not in ("", ".", "..") for p in parts) and (len(parts) == 1 or "/".join(parts[:-1]) + "/" in seen), "a path: %r", name)
            p = self.join(d, name)
            if kind == "5":
                need(name.endswith("/") and size == 0 and mode == 0o755, "a folder: %r", name)
                if p not in self.fs:
                    self.fs[p] = File("d", mtime=when, owner=user)
                continue
            need(kind == "0" and not name.endswith("/"), "type %r", kind)
            can = self.may(user, p if p in self.fs else p.rpartition("/")[0] or "/")
            if not can:
                e.write("tar: cannot create %s: Permission denied\n" % name)
            data = take(size + (-size % 512))
            if can:
                self.fs[p] = File("f", data[:size], mode, when, user)
            if len(data) < size + (-size % 512):
                e.write("tar: tape read error\n")
                return 2
            need(not any(data[size:]), "what fills the last block of %s", name)
        rest = b"".join(iter(lambda: take(TAPE), b""))
        need(not any(rest) and read % TAPE == 0 and 512 <= len(rest), "the end: %d bytes in all, %d after the first block of zeros", read, len(rest))
        return 0

    def files_out(self, e, user):
        d = self.cd(e, user, e.line())
        if d is None:
            return
        self.names, self.patterns = self.lines(e), self.lines(e)
        e.write("b2r-size\n")
        if self.archive is not None:
            e.write("77\tsomething\nb2r-tar\n")
            e.write(self.archive)
            if self.breaks is not None:
                with e.cv:
                    e.cv.wait_for(lambda: not e.down, 10)
                e.become(DEAD, RESET)
                raise Gone
            e.write("b2r-end 0\n%s\n" % self.says)
            return
        names, entries, says = list(self.names), [], ""
        for p in self.patterns:
            here = [n for n in self.within(d) if not n.startswith(".") and fnmatch.fnmatchcase(n, p)]
            names += here or [p]
        first, size = {}, 0

        def one(name, p):
            nonlocal says, size
            f = self.fs.get(p)
            if f is None:
                says += "tar: %s: No such file or directory\n" % name
            elif f.kind == "d":
                entries.append(record(name + "/", "5", mode=f.mode, mtime=f.mtime))
                for k in self.within(p):
                    one(name + "/" + k, p.rstrip("/") + "/" + k)
            elif f.kind == "l":
                entries.append(record(name, "2", link=f.link, mode=0o777, mtime=f.mtime))
            elif f.kind in "346":
                entries.append(record(name, f.kind, mtime=f.mtime))
            elif id(f) in first:
                entries.append(record(name, "1", link=first[id(f)], mode=f.mode, mtime=f.mtime))
            else:
                first[id(f)] = name
                entries.append(record(name, "0", f.data, f.mode, f.mtime))
                size += len(f.data)

        for n in names:
            one(n, self.join(d, n))
        e.write("%d\t%s\nb2r-tar\n" % (size // 1024 + 1, names[0]))
        e.write(tape(entries))
        e.write("b2r-end 0\n%s\n" % (says + self.says))

    def ls(self, e, user):
        d = self.cd(e, user, e.line())
        if d is None:
            return
        here = [n + ("/" if self.fs[self.join(d, n)].kind == "d" else "") for n in self.within(d)]
        e.write("b2r-at\n%s\n./\n../\n%sb2r-end 0\n" % (d, "".join(n + "\n" for n in here)))

    def telldesktop(self, e, user):
        self.icons += self.lines(e)
        e.write("b2r-end 0\n")

    def rm(self, e, user):
        for p in self.lines(e):
            need(p in self.fs and self.fs[p].kind == "f", "%s is to go, and isn't there", p)
            self.removed.append(p)
            del self.fs[p]
        e.write("b2r-end 0\n")


# ── a copy ──────────────────────────────────────────────────────────────────────────────────────

class Copy:
    def __init__(self, irix, kind, win=(), names=(), globs=(), dir="", user="", flags=0, hwnd=0, answers=(), wait=True):
        if wait:
            Link.ends, Link.log, Link.tells, Link.answers, Link.trouble = {}, [], [], list(answers), []
        Link.irix, self.irix, self.kind, self.hwnd = irix, irix, kind, hwnd
        w = ("".join(p + "\0" for p in win) + "\0").encode("utf-16-le", "surrogatepass")
        n, g = (b"".join(x.encode("latin-1") + b"\0" for x in l) + b"\0" for l in (names, globs))
        j = lib.copy_new(len(w) + len(n) + len(g))
        room = P.from_address(j + J_WIN).value
        ctypes.memmove(room, w + n + g, len(w + n + g))
        if names:
            P.from_address(j + J_NAMES).value = room + len(w)
        if globs:
            P.from_address(j + J_GLOBS).value = room + len(w) + len(n)
        U.from_address(j + J_KIND).value, U.from_address(j + J_FLAGS).value, P.from_address(j + J_HWND).value = kind, flags, hwnd
        for f, s in ((J_USER, user), (J_DIR, dir)):
            s = s.encode("latin-1") + b"\0"
            ctypes.memmove(j + f, s, len(s))
        self.t = time.perf_counter()
        Link.num += 1
        self.num = lib.copy_queue(j)
        need(self.num == Link.num, "number %d, not %d", self.num, Link.num)
        if wait:
            self.wait()

    def wait(self, limit=30):
        while not (a := lib.copy_answer(self.num)):
            need(time.perf_counter() - self.t < limit, "not done after %d s: %s", limit, Link.trouble[:5])
            time.sleep(0.0005)
        self.took = time.perf_counter() - self.t
        self.cr, self.err = a & 0xffff, a >> 16
        while self.hwnd and self.cr not in (DONE, STOPPED) and all(how & 15 for _, _, how in Link.tells):          # (the message comes after it)
            need(time.perf_counter() - self.t < limit, "no message: %s", Link.trouble[:5])
            time.sleep(0.0005)
        lib.copy_tick()
        self.log, self.tells = Link.log, Link.tells
        need(not Link.trouble, "%s", "; ".join(Link.trouble))
        need(all(e.closed for e in Link.ends.values()), "a connection left open")
        need(len(self.log) == (self.kind != LIST), "lines for the log: %r", self.log)

    def be(self, cr, what=""):
        need(self.cr == cr, "%s: %d, not %d (error %d): %r %r", what or "the answer", self.cr, cr, self.err, self.log, self.tells)
        return self


def copied(win, at, owner, left, skip=()):
    """the Windows file or folder win is the IRIX one at, of those in left (and what is in it: gone
    from there)"""
    st, f = os.stat(long(win)), left.pop(at)
    need(f.owner == owner, "%s: %s's", at, f.owner)
    need(f.mtime == irix_date(st.st_mtime_ns // 10 ** 9), "%s: %d, not %d", at, f.mtime, irix_date(st.st_mtime_ns // 10 ** 9))
    if not os.path.isdir(long(win)):
        with open(long(win), "rb") as h:
            data = h.read()
        need(f.kind == "f" and f.data == data, "%s: its bytes (%d, not %d)", at, len(f.data), len(data))
        mode = (0o444 if st.st_file_attributes & stat.FILE_ATTRIBUTE_READONLY else 0o644) | (0o111 if looks_exec(data) else 0)
        need(f.mode == mode, "%s: mode %o, not %o", at, f.mode, mode)
        return
    need(f.kind == "d", "%s: not a folder", at)
    for name in sorted(os.listdir(long(win))):
        p = win + "\\" + name
        if name in skip:
            continue
        want, exact = latin(name)
        key = at + "/" + want.decode("latin-1")
        if not exact or key not in left:
            data = None
            if not os.path.isdir(long(p)):
                with open(long(p), "rb") as h:
                    data = h.read()
            near = [k for k in left if k.rpartition("/")[0] == at and (k == key or apart(k.rpartition("/")[2].encode("latin-1"))[:200] == want[:200])
                    and (left[k].kind == "d") == (data is None) and (data is None or left[k].data == data)]
            need(not exact and near, "%s isn't there as %r", p, key)
            key = near[0]
        copied(p, key, owner, left, skip)


def whole(win, irix, at, owner="guest", skip=()):
    """... and nothing else is there"""
    left = {k: f for k, f in irix.fs.items() if k == at or k.startswith(at + "/")}
    copied(win, at, owner, left, skip)
    need(not left, "there, and not in Windows: %r", sorted(left)[:5])


# ── the tests ───────────────────────────────────────────────────────────────────────────────────

base = None                                                      # the tests' folder: main makes it, as test/uitest.py loads this file too
rnd = random.Random(SEED)
held = []


def sub(d, name):
    p = os.path.join(d, name)
    os.mkdir(long(p))
    return p


def folder(name):
    return sub(base, name)


def bytes_of(*path):
    p = os.path.join(*path)
    with open(p if p.startswith("\\\\?\\") else long(p), "rb") as f:
        return f.read()


def rmtree(p):
    def writable(fn, q, _):
        os.chmod(q, stat.S_IWRITE)
        fn(q)
    shutil.rmtree(long(p), onerror=writable)


def make_tree(d):
    """files of every kind in the folder d"""
    p = sub(d, "sizes")
    for n in (0, 1, 19, 20, 511, 512, 513, 1023, 1024, 1025, 10239, 10240, 10241, 65535, 65536, 262143 - 512, 262144 - 512, 262144, 262145, 700000, 5000001):
        write(os.path.join(p, "f%d.bin" % n), rnd.randbytes(n))
    p = sub(d, "kinds")
    for t in (b"\0\2", b"\0\3", b"\0\1", b"\2\0"):
        write(os.path.join(p, "elf_" + t.hex()), b"\x7fELF\1\2\1" + b"\0" * 9 + t + b"\0" * 40)
    for f in (0, 2, 7):
        write(os.path.join(p, "coff_%x" % f), struct.pack(">HHIIIHH", 0x160, 3, 0, 0, 0, 56, f) + b"\0" * 60)
    write(os.path.join(p, "script"), b"#!/bin/sh\necho hello\n")
    write(os.path.join(p, "text.txt"), b"hello\r\n")
    for n, b in (("ro.txt", b"x"), ("ro.sh", b"#!/bin/sh\n")):
        write(os.path.join(p, n), b)
        os.chmod(os.path.join(p, n), stat.S_IREAD)
    p = sub(d, "names")
    for n in (".cshrc", "Makefile", "a b c.txt", " front", "x.tar.gz", "café.txt", "über", "日本語.txt", "中国語.txt", "文.txt", "字.txt", "___.txt", "\U0001f600.txt",
              "\U0001f601", "_", "_.txt", "€.txt", "\x80\x9f.txt", "\xa0nbsp", "foo;1", "#auto#", "-rf", "$HOME", "`id`", "it's", "Škoda.c", "škoda.c", "{a,b}", "[x]", "!!",
              "y" * 99, "漢" * 98, "漢" * 90 + ".txt"):
        write(os.path.join(p, n), n.encode("utf-8"))
    p = sub(d, "dates")
    for i, w in enumerate(((1995, 3, 1, 12, 0, 0), (1999, 12, 15, 12, 34, 56), (2026, 12, 15, 1, 2, 3), (2024, 2, 29, 5, 6, 7), (2000, 2, 29, 5, 6, 7), (2001, 3, 1, 0, 0, 0),
                           (1996, 12, 31, 23, 59, 59), (1997, 1, 1, 0, 0, 0), (2000, 12, 31, 1, 1, 1), (1970, 1, 1, 0, 0, 0), (1985, 7, 4, 1, 1, 1), (2150, 1, 1, 0, 0, 0))):
        write(os.path.join(p, "d%d" % i), b"", w)
    p = sub(d, "deep")
    for i in range(12):
        p = sub(p, "level_%02d" % i)
        write(os.path.join(p, "file"), b"level %d" % i)
    sub(d, "empty")


def t_in():
    """trees of files in, as they are"""
    d = folder("tree")
    make_tree(d)
    one = os.path.join(base, "one file.txt")
    write(one, b"one", (2026, 5, 5, 5, 5, 5))
    out, home = [], "/usr/people/guest/in here"
    for chunk in (1 << 20, 900, 37):
        x = Irix(chunk)
        x.add(home, "d", owner="guest")
        if chunk == 37:
            x.noise = "stty: : Invalid argument\r\nWelcome to IRIX\n"
            rmtree(os.path.join(d, "sizes"))
        c = Copy(x, IN, [d, one, os.path.join(d, "kinds", "script")], dir="in here", user="guest").be(DONE)
        whole(d, x, home + "/tree")
        whole(one, x, home + "/one file.txt")
        whole(os.path.join(d, "kinds", "script"), x, home + "/script")
        need(not x.icons and not c.tells and x.ran == [("tar xoBf", "guest")], "what else it did: %r %r", x.icons, x.ran)
        need(" to guest's /usr/people/guest/in here, in " in c.log[0] and c.log[0].startswith("b2r: copied into IRIX: "), "the log: %r", c.log)
        out.append("%.1f s" % c.took)
    # everything else a path can be
    x = Irix()
    Copy(x, IN, [os.path.join(d, "kinds") + "\\", os.path.join(d, "dates", "..", "empty"), d.replace("\\", "/") + "/names"], dir="/var/tmp", user="lp").be(DONE)
    for n in ("kinds", "empty", "names"):
        whole(os.path.join(d, n), x, "/var/tmp/" + n, "lp")
    return ", ".join(out)


def t_desktop():
    """what is dropped: to the Desktop of whoever is logged in, with icons"""
    d = folder("drop")
    for n in ("with two spaces.txt", "plain", "other"):
        write(os.path.join(d, n), n.encode())
    write(os.path.join(sub(d, "a folder"), "in it"), b"here")
    x = Irix(500)
    x.user("ty")
    x.screen, x.users["lp"] = "ty", "no"
    desk = "/usr/people/ty/Desktop"
    paths = [os.path.join(d, n) for n in ("with two spaces.txt", "plain", "a folder")]
    c = Copy(x, IN, paths, hwnd=77).be(DONE)
    need(sorted(x.under(desk)) == ["a_folder", "a_folder/in it", "plain", "with_two_spaces.txt"], "there: %r", sorted(x.under(desk)))
    need(sorted(x.icons) == [desk + "/" + n for n in ("a_folder", "plain", "with_two_spaces.txt")], "icons: %r", x.icons)
    need(x.ran == [("ps -ef", "guest"), ("tar xoBf", "ty"), ("telldesktop", "ty")] and not c.tells, "what it did: %r", x.ran)
    need(all(f.owner == "ty" for f in x.under("/usr/people/ty").values()), "owners")
    # again, with another: the person is asked
    for answer, cr, icons in ((YES, DONE, ["other"]), (NO, DONE, ["other", "plain~1"]), (CANCEL, STOPPED, [])):
        y = Irix()
        y.user("ty")
        y.screen = "ty"
        y.fs = {k: File(f.kind, f.data, f.mode, f.mtime, f.owner) for k, f in x.fs.items()}
        y.fs[desk + "/plain"].data = b"the old one"
        c = Copy(y, IN, [paths[1], os.path.join(d, "other")], hwnd=77, answers=[answer]).be(cr)
        need(len(c.tells) == 1 and c.tells[0][0] == 77 and c.tells[0][1].startswith('IRIX already has "plain" in %s.\n' % desk), "the question: %r", c.tells)
        need(sorted(i.rpartition("/")[2] for i in y.icons) == icons, "icons: %r", y.icons)
        need(y.fs[desk + "/plain"].data == (b"plain" if answer == YES else b"the old one"), "plain, after %d", answer)
        need(len(y.under(desk)) == 4 + len(icons), "there: %r", sorted(y.under(desk)))
    # more than one; and nobody to ask
    c = Copy(x, IN, paths, hwnd=77, answers=[CANCEL]).be(STOPPED)
    need('"with_two_spaces.txt" and more of these in /usr' in c.tells[0][1], "the question: %r", c.tells)
    c = Copy(x, IN, paths).be(THERE)
    need(c.log == ["b2r: not copied into IRIX: IRIX already has something of that name: with_two_spaces.txt"], "the log: %r", c.log)
    for n in (1, 2):
        Copy(x, IN, paths, flags=BOTH).be(DONE)
        need({"plain~%d" % n, "a_folder~%d/in it" % n, "with_two_spaces~%d.txt" % n} <= set(x.under(desk)), "there: %r", sorted(x.under(desk)))
    Copy(x, IN, paths, flags=OVER).be(DONE)
    need(len(x.under(desk)) == 4 + 2 * 4, "there: %r", sorted(x.under(desk)))
    # the same name from two folders
    write(os.path.join(folder("drop2"), "plain"), b"the second")
    x = Irix()
    x.screen = "guest"
    Copy(x, IN, [os.path.join(d, "plain"), os.path.join(base, "drop2", "plain")]).be(DONE)
    here = {k: f.data for k, f in x.under("/usr/people/guest/Desktop").items()}
    need(here == {"plain~1": b"plain", "plain": b"the second"}, "two of a name: %r", here)


def t_refusals():
    """why not"""
    d = folder("refused")
    f = os.path.join(d, "f.txt")
    write(f, b"x" * 5000)

    def case(cr, log, win=(f,), change=None, **kw):
        x = Irix()
        x.screen = "guest"
        if change:
            change(x)
        before = sorted(x.fs)
        for hwnd in (0, 5):
            c = Copy(x, IN, win, hwnd=hwnd, **kw).be(cr, log)
            head = "b2r: not copied into IRIX: "
            need(c.log[0].startswith(head + log), "the log: %r", c.log)
            need([t[1].replace("\n\n", " ").replace("\n", " ") for t in c.tells] == ([c.log[0][len(head):]] if hwnd else []), "told: %r", c.tells)
        left = sorted(x.fs)
        need(left == before or left == sorted(before + ["/usr/people/guest/Desktop"]), "there now: %r", sorted(set(left) - set(before)))
        return c

    case(NOANSWER, "IRIX doesn't answer B2R.", change=lambda x: setattr(x, "answers", "silent"))
    case(NOSHELL, "IRIX's remote shell service (rshd", change=lambda x: setattr(x, "answers", "refused"))
    case(LOGIN, "IRIX doesn't let B2R in as lp: Permission denied. If that", change=lambda x: x.users.update(lp="no", guest="no", root="no"))
    case(LOGIN, "IRIX doesn't let B2R in as nobody: Login incorrect. If that", user="nobody")
    case(NOBODY, "Nobody is logged in on IRIX's screen", change=lambda x: setattr(x, "screen", None))
    case(DIR, "The folder in IRIX can't be used. IRIX says: /bin/sh: /no/where:  does not exist", dir="/no/where", user="guest")
    case(DENIED, "IRIX doesn't let guest write in /etc.", dir="/etc", user="guest", change=lambda x: x.add("/etc", "d"))
    case(ROOM, "There isn't room for that in IRIX: it takes 1 MB, and there are 0 MB free on the disk that has /usr/people/guest/Desktop.", change=lambda x: setattr(x, "free", 5))
    c = case(CANTREAD, "Windows can't read it: %s\\nothing here (error 2)" % d, win=(d + "\\nothing here",))
    need(c.err == 2, "error %d", c.err)
    # just enough room; and a part of it can't be read
    x = Irix()
    x.free = 7
    Copy(x, IN, [f], dir="/var/tmp", user="guest").be(DONE)
    x = Irix()
    c = Copy(x, IN, [d + "\\nothing", f], dir="/var/tmp", user="guest", hwnd=9).be(PART)
    need("/var/tmp/f.txt" in x.fs and c.tells[0][1] == "Not everything was copied.\n\nLeft out: 1. The first: %s\\nothing (error 2)" % d, "told: %r", c.tells)
    # a folder that the user can't write in: root can, and what is there already may be the user's
    write(os.path.join(d, "g.txt"), b"g")
    x = Irix()
    x.add("/etc/f.txt", "f", b"guest's", owner="guest")
    for win, flags, cr in (([f], OVER, DONE), ([f], BOTH, DENIED), ([f, os.path.join(d, "g.txt")], OVER, DENIED), ([f, os.path.join(d, "g.txt")], 0, DENIED)):
        Copy(x, IN, win, dir="/etc", user="guest", flags=flags).be(cr)
        need(x.within("/etc") == ["f.txt"] and x.fs["/etc/f.txt"].data == b"x" * 5000, "in /etc: %r", x.within("/etc"))
    Copy(x, IN, [f], dir="/etc", user="guest", hwnd=9, answers=[NO]).be(DENIED)     # (No: keep both)
    Copy(x, IN, [os.path.join(d, "g.txt")], dir="/etc", user="root").be(DONE)
    # a file that IRIX won't write
    x = Irix()
    x.add("/var/tmp/f.txt", "f", b"root's", 0o600)
    c = Copy(x, IN, [f], dir="/var/tmp", user="guest", flags=OVER, hwnd=9).be(PART)
    need(x.fs["/var/tmp/f.txt"].data == b"root's", "root's file")
    need(c.tells[0][1].endswith("\n\nIRIX says: tar: cannot create f.txt: Permission denied") and c.tells[0][1].startswith("IRIX complains"), "told: %r", c.tells)


def t_left():
    """what can't be read, isn't a file, or is too long: left out, and the rest goes"""
    d = folder("left")
    for n in ("before.txt", "locked.txt", "zlast.txt"):
        write(os.path.join(d, n), n.encode())
    k = ctypes.windll.kernel32
    held.append(k.CreateFileW(os.path.join(d, "locked.txt"), 0x80000000, 0, None, 3, 0x80, None))
    write(os.path.join(d, "half.bin"), b"h" * (10 << 20))
    h = k.CreateFileW(os.path.join(d, "half.bin"), 0xc0000000, 7, None, 3, 0x80, None)
    need(k.LockFile(P(h), 5 << 20, 0, 1 << 20, 0), "LockFile")
    held.append(h)
    write(os.path.join(sub(d, "target"), "t"), b"t")
    subprocess.run(["cmd", "/c", "mklink", "/J", os.path.join(d, "junction"), os.path.join(d, "target")], capture_output=True, check=True)
    with open(os.path.join(d, "big.bin"), "wb") as f:
        subprocess.run(["fsutil", "sparse", "setflag", f.name], capture_output=True)
        f.truncate(2 << 30)
    p = sub(d, "n" * 100)                                         # "left/" + 100: as long as a name can be is 99
    q = sub(d, "p" * 45)                                          # left/ppp.../: 51 bytes
    write(os.path.join(q, "m" * 99), b"as long as a name can be"), write(os.path.join(q, "m" * 100), b"one too long"), write(os.path.join(p, "x"), b"not reached")
    r = sub(q, "q" * 98)                                          # ... 150 bytes with its /
    write(os.path.join(r, "f" * 99), b"149 and 99"), write(os.path.join(r, "f" * 100), b"one too long")
    s = sub(r, "gggg")                                            # ... 155 bytes with its /
    write(os.path.join(s, "h" * 99), b"154 and 99")
    t = sub(s, "i")                                               # ... 157
    write(os.path.join(t, "j" * 97), b"one that splits before the i"), write(os.path.join(t, "j" * 98), b"one that can't be split")
    for chunk in (1 << 20, 5000):
        x = Irix(chunk)
        c = Copy(x, IN, [d], dir="/var/tmp", user="guest", hwnd=3).be(PART)
        need(x.removed == ["/var/tmp/left/half.bin"], "removed: %r", x.removed)
        whole(d, x, "/var/tmp/left", skip=("locked.txt", "half.bin", "junction", "big.bin", "n" * 100, "m" * 100, "f" * 100, "j" * 98))
        need("Left out: 8. The first: %s" % d in c.tells[0][1], "told: %r", c.tells)


def t_stop():
    """stopped by the person: the files that went are whole, and the one that didn't is gone"""
    d = folder("stop")
    for i in range(60):
        write(os.path.join(d, "f%02d" % i), rnd.randbytes(rnd.choice((0, 100, 5000, 30000, 400000))))
    n = middle = 0
    desk = "/usr/people/guest/Desktop/"
    for where in [1, 2, 8, 400, 1400, 1800] + [rnd.randrange(1500, 5000000) for _ in range(40)]:
        x = Irix(rnd.choice((1 << 20, 3000)))
        x.screen, x.stop_at = "guest", where
        c = Copy(x, IN, [d, os.path.join(d, "f01")], hwnd=3)
        if c.cr == DONE and where > 1800:                         # (it was over before that)
            continue
        c.be(STOPPED, "a stop at %d" % where)
        need(not c.tells and c.took < 5, "told %r, after %.1f s", c.tells, c.took)
        for name, f in x.under(desk + "stop").items():
            need(f.data == bytes_of(d, name), "half of %s stays, of %d at %d", name, len(f.data), where)
        need(sorted(x.icons) == [desk + i for i in ("f01", "stop") if desk + i in x.fs], "icons %r", x.icons)
        n += 1
        middle += len(x.removed)
    need(n > 20 and middle > 5, "stopped %d times, %d files in the middle", n, middle)
    # IRIX doesn't go on any more
    x = Irix()
    x.hangs, x.stop_at = True, 50000
    c = Copy(x, IN, [d], dir="/var/tmp", user="guest").be(STOPPED)
    need(4.5 < c.took < 8, "wound up in %.1f s", c.took)
    # out of it: likewise
    m = 0
    for k in range(25):
        x = Irix(rnd.choice((1 << 20, 3000)))
        for i in range(30):
            x.add("/var/tmp/o/f%02d" % i, "f", rnd.randbytes(rnd.choice((0, 100, 5000, 200000))))
        to = folder("stopped%d" % k)
        x.stop_got = rnd.randrange(1, 2000000)
        c = Copy(x, OUT, [to], ["o"], dir="/var/tmp", user="guest")
        if c.cr == DONE:
            continue
        c.be(STOPPED)
        here = os.path.join(to, "o")
        for name in os.listdir(here) if os.path.isdir(here) else ():
            need(bytes_of(here, name) == x.fs["/var/tmp/o/" + name].data, "half of %s stays", name)
        m += 1
    need(m > 5, "out: stopped %d times", m)
    return "%d times in, %d in the middle of a file; %d times out" % (n, middle, m)


def t_breaks():
    """IRIX, its tar or the line gives up in the middle"""
    d = folder("breaks")
    for i in range(20):
        write(os.path.join(d, "f%02d" % i), rnd.randbytes(50000))
    for where in (600, 40000, 600000):
        x = Irix()
        x.gives_up = where
        c = Copy(x, IN, [d], dir="/var/tmp", user="guest", hwnd=4).be(PART)
        need("IRIX says: tar: write error: No space left on device" in c.tells[0][1], "told: %r", c.tells)
        x = Irix()
        x.breaks = where
        c = Copy(x, IN, [d], dir="/var/tmp", user="guest", hwnd=4).be(BROKEN)
        need(c.tells[0][1].startswith("The connection to IRIX broke off.") and c.took < 3, "told: %r, after %.1f s", c.tells, c.took)
    files = [record("o/f%d" % i, data=rnd.randbytes(30000)) for i in range(5)]
    for cut in (0, 100, 511, 512, 700, 31000, 31232, 31300, 100000):
        for how in ("line", "tar"):
            to = folder("cut%d%s" % (cut, how))
            x = Irix()
            x.archive, x.breaks = b"".join(files)[:cut], 1 if how == "line" else None
            c = Copy(x, OUT, [to], ["o"], dir="/var/tmp", user="guest")
            need(c.cr == BROKEN if how == "line" else c.cr in (BROKEN, FAULT), "cut at %d (%s): %d", cut, how, c.cr)
            got = os.listdir(os.path.join(to, "o")) if os.path.isdir(os.path.join(to, "o")) else []
            need(len(got) == sum(cut >= 31232 * k + 30512 for k in range(5)), "cut at %d: %r", cut, got)
            for n in got:
                need(bytes_of(to, "o", n) == files[int(n[1:])][512:30512], "cut at %d: %s", cut, n)


def same_out(fs, d, to):
    """what is in the IRIX folder d is in the Windows folder to, and nothing else"""
    seen = set()
    for k, f in fs.items():
        if not k.startswith(d + "/"):
            continue
        k = k[len(d) + 1:]
        p = long(os.path.join(to, *k.split("/")))
        if f.kind not in "fd":
            need(not os.path.lexists(p), "%s: a link or a device", k)
            continue
        seen.add(p.lower())
        need(os.path.exists(p), "%s isn't there", k)
        need(os.path.isdir(p) == (f.kind == "d"), "%s: what it is", k)
        if f.kind == "f":
            st = os.stat(p)
            need(bytes_of(p) == f.data, "%s: its bytes", k)
            need(st.st_mtime_ns == f.mtime * 10 ** 9, "%s: its date, %d, not %d", k, st.st_mtime_ns // 10 ** 9, f.mtime)
            need(bool(st.st_file_attributes & stat.FILE_ATTRIBUTE_READONLY) == (not f.mode & 0o200), "%s: read-only", k)
    for r, ds, fs_ in os.walk(long(to)):
        for n in ds + fs_:
            need((r + "\\" + n).lower() in seen, "there, and not in IRIX: %s", r + "\\" + n)


def t_out():
    """trees of files out, as they are"""
    d = "/usr/people/guest/src"

    def fill(x):
        for n in (0, 1, 511, 512, 513, 10240, 65536, 300000):
            x.add(d + "/sizes/f%d" % n, "f", rnd.randbytes(n), rnd.choice((0o644, 0o755, 0o444, 0o600)), rnd.randrange(0, 1 << 31))
        for n in (".cshrc", "Makefile", "a b", "café", "über", "READ.ME", "-x", "$y", "it's", "\xff", "\xa0\xa1", "x" * 99):
            x.add(d + "/names/" + n, "f", n.encode("latin-1"))
        p = d + "/deep"
        for i in range(20):
            p += "/l%02d" % i
            x.add(p + "/file", "f", b"%d" % i)
        x.add(d + "/" + "long" * 10 + "/" + "er" * 45 + "/" + "z" * 99, "f", b"long")
        x.add(d + "/empty", "d")
        x.add(d + "/dev/null", "3"), x.add(d + "/dev/dsk", "4"), x.add(d + "/dev/pipe", "6"), x.add(d + "/link", "l", link="/etc/passwd")
        f = File("f", b"one file", 0o644)
        x.fs[d + "/first"], x.fs[d + "/second"], x.fs[d + "/sub"], x.fs[d + "/sub/third"] = f, f, File("d"), f
    out = []
    for i, chunk in enumerate((1 << 20, 1000, 41)):
        x = Irix(chunk)
        fill(x)
        to = folder("out%d" % i)
        x.noise = "hello\n" if i else ""
        c = Copy(x, OUT, [to], ["src"], user="guest", hwnd=2).be(PART)
        same_out(x.fs, "/usr/people/guest", to)
        need(c.tells[0][1] == "Not everything was copied.\n\nLeft out: 4. The first: src/dev/dsk (a device or a pipe)", "told: %r", c.tells)
        out.append("%.1f s" % c.took)
    # by pattern, several, and all that is there
    x = Irix()
    for n in ("a.c", "b.c", "c.h", "d e.c", "back\\slash"):
        x.add("/var/tmp/p/" + n, "f", n.encode())
    p = dict(dir="/var/tmp/p", user="guest")
    to = folder("patterns")
    c = Copy(x, OUT, [to], ["c.h", "back\\slash"], ["*.c", "no*"], hwnd=2, **p).be(PART)
    need(sorted(os.listdir(to)) == ["a.c", "b.c", "back_slash", "c.h", "d e.c"] and x.names == ["c.h", "back\\slash"] and x.patterns == ["*.c", "no*"], "by pattern: %r", os.listdir(to))
    need(c.tells[0][1] == "IRIX complains about something, so not everything may be there.\n\nIRIX says: tar: no*: No such file or directory", "told: %r", c.tells)
    to = folder("pattern")
    Copy(x, OUT, [to], (), ["c*"], **p).be(DONE)
    need(os.listdir(to) == ["c.h"] and x.names == [], "only a pattern: %r", os.listdir(to))
    to = folder("all")
    c = Copy(x, OUT, [to], **p).be(DONE)
    need(len(os.listdir(to)) == 5 and x.names == ["."], "all that is there: %r", os.listdir(to))
    need(c.log[0].startswith("b2r: copied out of IRIX: 5 files, 0 folders, 0 KB, to %s, in " % to), "the log: %r", c.log)
    c = Copy(x, OUT, [to], ["nothing"], **p).be(NONE)
    need("IRIX has nothing to copy there. IRIX says: tar: nothing: No such" in c.log[0], "the log: %r", c.log)
    need(Copy(x, OUT, [os.path.join(base, "not there")], ["a.c"], **p).be(CANTWRITE).err == 2, "a folder that isn't there")
    need(Copy(x, OUT, [os.path.join(to, "a.c")], ["a.c"], **p).be(CANTWRITE).err == 267, "a folder that is a file")
    Copy(x, OUT, [to], ["a.c"], dir="/nowhere", user="guest").be(DIR)
    Copy(x, OUT, [to], ["a.c"]).be(NOBODY)
    # what is there already
    a = os.path.join(to, "a.c")
    for answer, flags, cr, data, n in ((YES, 0, DONE, b"a.c", 5), (NO, 0, DONE, b"old", 6), (CANCEL, 0, STOPPED, b"old", 6), (0, OVER, DONE, b"a.c", 6), (0, BOTH, DONE, b"old", 7), (0, 0, THERE, b"old", 7)):
        write(a, b"old")
        c = Copy(x, OUT, [to], ["a.c"], flags=flags, hwnd=8 if answer else 0, answers=[answer], **p).be(cr)
        need(bytes_of(a) == data and len(os.listdir(to)) == n, "%d, %d: %r", answer, flags, os.listdir(to))
        need(len(c.tells) == (answer != 0) and (not c.tells or c.tells[0][1].startswith("Windows already has %s.\n" % a)), "asked: %r", c.tells)
    need({"a~1.c", "a~2.c"} <= set(os.listdir(to)), "both: %r", os.listdir(to))
    os.chmod(a, stat.S_IREAD)                                     # (one that can't be written, but that it is to be was said)
    Copy(x, OUT, [to], ["a.c"], flags=OVER, **p).be(DONE)
    need(bytes_of(a) == b"a.c" and os.access(a, os.W_OK), "over a read-only file")
    return ", ".join(out)


def t_names():
    """IRIX's names that Windows can't have"""
    pairs = (("con", "_con"), ("Con.txt", "_Con.txt"), ("aux", "_aux"), ("com1", "_com1"), ("COM9.c", "_COM9.c"), ("lpt0", "_lpt0"), ("nul .x", "_nul .x"), ("com", "com"), ("com12", "com12"),
             ("console", "console"), ("a:b", "a_b"), ("what?", "what_"), ("a<b>c|d\"e*f", "a_b_c_d_e_f"), ("back\\slash", "back_slash"), ("dot.", "dot_"), ("dots...", "dots.._"), ("space ", "space_"),
             ("tab\there", "tab_here"), ("new\nline", "new_line"), ("\x80\x9f", "__"), ("\x7f", "_"), ("...", ".._"))
    same = {"Makefile": "Makefile", "makefile~1": "makefile", "MAKEFILE~2": "MAKEFILE", "\xc9t\xe9": "\xc9t\xe9", "\xe9t\xe9~1": "\xe9t\xe9", "_con": "_con", "con~1": "con", "a_b": "a?b", "a_b~1": "a*b",
            "a_b~2": "a_b", "x.tar~1.gz": "X.TAR.GZ", "x.tar.gz": "x.tar.gz"}
    for chunk in (1 << 20, 100):
        x = Irix(chunk)
        x.archive = tape([record(a, data=a.encode("latin-1")) for a, _ in pairs] + [record("d/" + a + "/in", data=a.encode("latin-1")) for a, _ in pairs] +
                         [record("same/" + n, data=n.encode("latin-1")) for n in ("Makefile", "makefile", "MAKEFILE", "\xc9t\xe9", "\xe9t\xe9", "_con", "con", "a?b", "a*b", "a_b", "x.tar.gz", "X.TAR.GZ")])
        to = folder("names%d" % chunk)
        Copy(x, OUT, [to], ["x"], dir="/var/tmp", user="guest").be(DONE)
        for a, b in pairs:
            need(bytes_of(to, b) == a.encode("latin-1"), "%r isn't %r", a, b)
            need(bytes_of(to, "d", b, "in") == a.encode("latin-1"), "the folder %r isn't %r", a, b)
        need(len(os.listdir(to)) == len(pairs) + 2, "%d names", len(os.listdir(to)))
        here = {n: bytes_of(to, "same", n).decode("latin-1") for n in os.listdir(os.path.join(to, "same"))}
        need({k.lower(): v for k, v in here.items()} == {k.lower(): v for k, v in same.items()}, "the same to Windows: %r", here)
    for a, b in pairs + (("x" * 255, "x" * 255), ("x" * 256, "x" * 255), ("con" + "x" * 300, "con" + "x" * 252), ("aux." + "?" * 300, "_aux." + "_" * 250), ("a", "a")):     # (asked before a copy)
        room = ctypes.create_unicode_buffer("\x7e" * 260, 260)
        lib.copy_name(a.encode("latin-1"), len(a), room)
        need(room.value == b and room[256:260] == "\x7e" * 4, "%r would be %r", a, room.value)


def outside(top):
    """nothing is in top but the folder "here", and the file beside it is as it was"""
    need(sorted(os.listdir(top)) == ["beside.txt", "here"] and bytes_of(top, "beside.txt") == b"not to be touched", "outside: %r", os.listdir(top))


def t_lies():
    """archives that try to write elsewhere, or make no sense"""
    top = folder("lies")
    write(os.path.join(top, "beside.txt"), b"not to be touched")
    to = sub(top, "here")
    good = record("good", data=b"good")
    p = dict(dir="/var/tmp", user="guest")
    bad = [("../beside.txt", None), ("../../x", None), ("a/../../beside.txt", None), ("..", None), ("a/..", None), ("./../beside.txt", None), ("/../beside.txt", None),
           ("/abs/file", "abs/file"), ("//abs2//file", "abs2/file"), ("./././dot", "dot"), ("C:\\windows\\x", "C__windows_x"), ("..\\beside.txt", ".._beside.txt"), ("c:/x", "c_/x"),
           ("\\\\?\\C:\\x", "____C__x"), ("file:stream", "file_stream"), (".. /x", ".._/x"), ("..../x", "..._/x")]
    for name, at in bad:
        x = Irix(rnd.choice((1 << 20, 99)))
        x.archive = tape([record(name, data=b"bad"), good])
        c = Copy(x, OUT, [to], ["x"], flags=OVER, **p).be(DONE if at else PART, name)
        outside(top)
        need(bytes_of(to, "good") == b"good", "%s: what comes after it", name)
        if at:
            need(bytes_of(to, *at.split("/")) == b"bad", "%s isn't %s", name, at)
        else:
            need("Left out: 1. The first: %s (a path that leads out of the folder)" % name in c.log[0], "the log: %r", c.log)
    need(sorted(os.listdir(to)) == sorted({"good", "a"} | {a.split("/")[0] for _, a in bad if a}), "there: %r", os.listdir(to))
    # links: a way out, then a file through it; a hard link to what isn't of the archive; names twice
    x = Irix()
    x.archive = tape([record("way", "2", link=".."), record("way/beside.txt", data=b"through"), record("hard", "1", link="../beside.txt"), record("hard2", "1", link="/etc/passwd"),
                      record("hard3", "1", link="good"), good, record("hard4", "1", link="good"), record("good", "5"), record("good/in", data=b"a file's"), record("dir", "5"), record("dir", data=b"no")])
    c = Copy(x, OUT, [to], ["x"], flags=OVER, **p).be(PART)
    outside(top)
    need(bytes_of(to, "way", "beside.txt") == b"through" and "hard4" in os.listdir(to) and not {"hard", "hard2", "hard3"} & set(os.listdir(to)), "links: %r", os.listdir(to))
    need("Left out: 7." in c.log[0], "the log: %r", c.log)
    # sizes, sums, dates
    for what, a, cr in (("a wrong sum", [good, record("x", total=5), good], (FAULT,)), ("a size that isn't a number", [record("x", size=b"zzz\0" * 3), good], (DONE,)),
                        ("a huge size", [record("x", size=b"77777777777\0"), good], (BROKEN, CANTWRITE)), ("a size in GNU's form", [record("x", size=b"\x80" + b"\0" * 10 + b"\5"), good], (DONE,)),
                        ("no name", [record(b""), good], (NONE, FAULT)), ("text", [b"tar: usage: tar -{txruc}[vwfb]\n"], (FAULT, BROKEN)), ("nothing", [], (NONE,)),
                        ("an old one", [record("old/", "\0", magic=b"\0" * 8), record("old/f", "\0", data=b"old", magic=b"\0" * 8)], (DONE,)),
                        ("a date that isn't one", [record("x", mtime=b"\xff" * 12), good], (DONE,)), ("a date past all", [record("x", mtime=b"777777777777"), good], (DONE,)),
                        ("255 bytes of a name", [record(b"n" * 100, prefix=b"p" * 155), good], (DONE,))):
        t2 = sub(to, "case " + what)
        x = Irix(rnd.choice((1 << 20, 200)))
        x.archive = a[0] if what == "text" else tape(a)
        c = Copy(x, OUT, [t2], ["x"], **p)
        need(c.cr in cr, "%s: %d, %r", what, c.cr, c.log)
        outside(top)
    need(bytes_of(to, "case an old one", "old", "f") == b"old", "an old archive's file")
    # archives of every length, with a record too many or not
    for k in range(16, 22):
        x = Irix(rnd.choice((1 << 20, 3000)))
        x.archive = tape([record("f%d" % i) for i in range(k)], flush=k & 1 == 0)
        t2 = sub(to, "length %d" % k)
        Copy(x, OUT, [t2], ["x"], **p).be(DONE, "%d files" % k)
        need(len(os.listdir(t2)) == k, "%d files", k)
    # many names that are the same to Windows
    x = Irix()
    x.archive = tape([record("".join(c.upper() if i >> k & 1 else c for k, c in enumerate("samename")), data=b"%d" % i) for i in range(256)])
    t2 = sub(to, "same")
    Copy(x, OUT, [t2], ["x"], **p).be(DONE)
    need(len(os.listdir(t2)) == 256, "names: %d", len(os.listdir(t2)))


def t_fuzz(count=400):
    """archives with bytes changed at random"""
    top = folder("fuzz")
    write(os.path.join(top, "beside.txt"), b"not to be touched")
    seen = {}
    for i in range(count):
        to = sub(top, "here")
        recs = []
        for k in range(rnd.randrange(1, 12)):
            name = rnd.choice(("a", "a/b", "a/b/c", "d", "e/f", "../x", "g" * 99, "h" * 60 + "/" + "i" * 80, "\xe9", "con", "a b")) + str(rnd.randrange(3))
            kind = rnd.choice("0000001235")
            b = bytearray(record(name, kind, rnd.randbytes(rnd.choice((0, 5, 512, 3000))) if kind == "0" else b"", link=rnd.choice(("a", "a/b0", "d1", "..", "/etc/passwd"))))
            if rnd.random() < .4:
                for _ in range(rnd.randrange(1, 4)):
                    b[rnd.choice((rnd.randrange(512), rnd.randrange(100), 156, rnd.randrange(124, 136), rnd.randrange(345, 500)))] = rnd.choice((0, 46, 47, 48, 92, 255, rnd.randrange(256)))
                if rnd.random() < .9:
                    b[148:156] = b" " * 8
                    b[148:156] = b"%06o\0 " % sum(b[:512])
            recs.append(bytes(b))
        x = Irix(rnd.choice((1 << 20, 700, 60)))
        x.archive = tape(recs)
        if rnd.random() < .2:
            x.archive = x.archive[:rnd.randrange(len(x.archive))]
        c = Copy(x, OUT, [to], ["x"], dir="/var/tmp", user="guest", flags=rnd.choice((0, OVER, BOTH)))
        need(c.cr <= FAULT, "an answer: %d", c.cr)
        seen[c.cr] = seen.get(c.cr, 0) + 1
        outside(top)
        rmtree(to)
    return ", ".join("%d: %d" % k for k in sorted(seen.items()))


def t_list():
    """a folder's names, for the dialog"""
    u = ctypes.windll.user32
    u.CreateWindowExW.restype = P
    u.CreateWindowExW.argtypes = [U, ctypes.c_wchar_p, ctypes.c_wchar_p, U, ctypes.c_int, ctypes.c_int, ctypes.c_int, ctypes.c_int, P, P, P, P]
    h = u.CreateWindowExW(0, "STATIC", None, 0, 0, 0, 0, 0, ctypes.c_void_p(-3), None, None, None)
    need(h, "a window")

    class Msg(ctypes.Structure):
        _fields_ = [("hwnd", P), ("msg", U), ("w", P), ("l", P), ("rest", P * 4)]

    def ask(x, **kw):
        c = Copy(x, LIST, hwnd=h, **kw)
        m, t = Msg(), time.perf_counter()
        while not u.PeekMessageW(ctypes.byref(m), P(h), 0x8010, 0x8010, 1):                  # (it comes after a message, if there is one)
            need(time.perf_counter() - t < 5, "nothing posted")
            time.sleep(0.0005)
        need((m.w or 0) == c.cr, "posted %r, not %d", m.w, c.cr)
        if not m.l:
            return c, None
        out, p = [], m.l
        while (b := ctypes.string_at(p)):
            out.append(b.decode("latin-1"))
            p += len(b) + 1
        lib.os_vfree(m.l)
        return c, out
    x = Irix(50)
    x.screen = "guest"
    for n in ("b", "a b", ".x", "\xe9", "...", "..d"):
        x.add("/usr/people/guest/" + n, "f")
    x.add("/usr/people/guest/d/e", "f")
    for kw, want in (({}, ["/usr/people/guest", "...", "..d", ".x", "a b", "b", "d/", "\xe9"]), (dict(dir="/usr/people/guest/../../.."), ["/", "usr/", "var/"]), (dict(dir="d"), ["/usr/people/guest/d", "e"])):
        c, names = ask(x, **kw)
        need(c.cr == DONE and names == want, "a list: %r", names)
    for i in range(5000):
        x.add("/var/tmp/many/file %d" % i, "f")
    x.chunk = 1 << 20
    need(len(ask(x, dir="/var/tmp/many")[1]) == 5001, "many")
    c, none = ask(x, dir="/nowhere")
    need(c.cr == DIR and none is None and "does not exist" in c.tells[0][1], "nowhere: %r", c.tells)


def t_queue():
    """several at once: one after another, and a stop is only for the one it names"""
    d = folder("queue")
    write(os.path.join(d, "f"), rnd.randbytes(100000))
    for stops in ((), (7,), (0,), (19, 1, 8, 7), (18, 19, 0, 1), tuple(range(1, 20)), tuple(range(19, -1, -1))):
        x = Irix()
        x.hold = threading.Event()
        Link.ends, Link.log, Link.tells, Link.answers, Link.trouble = {}, [], [], [], []
        for i in range(20):
            x.add("/var/tmp/%d" % i, "d", owner="guest")
        jobs = [Copy(x, IN, [os.path.join(d, "f")], dir="/var/tmp/%d" % i, user="guest", wait=False) for i in range(20)]
        while not x.ran:                                          # (the first is being done, and all others wait)
            time.sleep(0.001)
        late = stops[stops.index(0):] if 0 in stops else ()       # (the first is being done: it is over sometime after its
        for i in stops:                                           # stop, and then the next may be begun before its own comes)
            for _ in range(2):
                lib.copy_stop(jobs[i].num)
            need(lib.copy_answer(jobs[i].num) in ((WAIT, STOPPED) if i in late else (STOPPED,)), "number %d waited, and isn't stopped", i)
        x.hold.set()
        for j in jobs:
            while not lib.copy_answer(j.num):
                need(time.perf_counter() - j.t < 20, "not done")
                time.sleep(0.001)
        lib.copy_stop(jobs[2].num)                                # (one that is over, and none is being done)
        lib.copy_tick()
        need(not Link.trouble, "%s", Link.trouble)
        there = [i for i in range(20) if i not in stops]
        came = [lib.copy_answer(j.num) for j in jobs]
        need(came == [DONE if i in there else STOPPED for i in range(20)], "what came of them, %r stopped: %r, %r", stops, came, Link.log)
        need([i for i in range(20) if "/var/tmp/%d/f" % i in x.fs and len(x.fs["/var/tmp/%d/f" % i].data) == 100000] == there, "what is there")
        said = [l.partition("/var/tmp/")[2].split(",")[0] or l for l in Link.log]
        n, stopped = len(said), "b2r: not copied into IRIX: Stopped."
        if late:
            said = said[:1] + [l for l in said[1:] if l != stopped]
        n -= len(said)                                            # (so many had been begun)
        need(n < max(len(late), 1) and said == [str(i) if i in there else stopped for i in range(20) if i in there or i == 0][:16 - n], "the log: %r", Link.log)
    # many names at once, on a narrow line: the answers mustn't fill the way back
    e = folder("queue2")
    for i in range(3000):
        open(os.path.join(e, "%04d" % i), "wb").close()
    x, window = Irix(), End.WINDOW
    End.WINDOW = 5000
    Copy(x, IN, [os.path.join(e, "%04d" % i) for i in range(3000)], dir="/var/tmp", user="guest").be(DONE)
    End.WINDOW = window
    need(len(x.under("/var/tmp")) == 3000, "3000 names")


def t_speed():
    d = folder("speed")
    write(os.path.join(d, "big"), rnd.randbytes(1 << 20) * 64)
    x, window = Irix(1 << 22), End.WINDOW
    End.WINDOW = 1 << 22
    a = Copy(x, IN, [os.path.join(d, "big")], dir="/var/tmp", user="guest").be(DONE).took
    to = sub(d, "to")
    b = Copy(x, OUT, [to], ["big"], dir="/var/tmp", user="guest").be(DONE).took
    End.WINDOW = window
    need(bytes_of(to, "big") == bytes_of(d, "big"), "64 MB, there and back")
    return "64 MB in: %.2f s, out: %.2f s" % (a, b)


def main():
    global base
    random.seed(SEED)
    bad = 0
    tests = [t_in, t_desktop, t_refusals, t_left, t_stop, t_breaks, t_out, t_names, t_lies, t_fuzz, t_list, t_queue, t_speed]
    if len(sys.argv) > 3:
        tests = [t for t in tests if t.__name__.replace("t_", "") in sys.argv[3:]]
    base = tempfile.mkdtemp(prefix="b2r-copytest-")
    try:
        for t in tests:
            t0 = time.time()
            try:
                r = t()
                print("%-10s ok%s  (%.1f s)" % (t.__name__.replace("t_", ""), ": " + r if r else "", time.time() - t0), flush=True)
            except (Bad, KeyError, OSError) as e:
                bad += 1
                print("%-10s FAILED: %s: %s" % (t.__name__.replace("t_", ""), type(e).__name__, e), flush=True)
    finally:
        for h in held:
            ctypes.windll.kernel32.CloseHandle(P(h))
        rmtree(base)
    print("copytest: %s" % ("%d failed" % bad if bad else "files in and out: good"))
    return 1 if bad else 0


if __name__ == "__main__":
    ctypes.windll.kernel32.CreateFileW.restype = P
    sys.exit(main())
