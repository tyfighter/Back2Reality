"""Folders that Windows and IRIX both use (host/share.asm, host/nfs.asm), tested without the emulator.

    python -I -X utf8 test/sharetest.py [build\\sharetest.dll] [SEED [TEST...]]      (build.ps1 -Test)

The two modules are loaded as a DLL (test/sharetest.asm), and this program is IRIX: it writes the
questions of a mount and of IRIX's NFS client byte by byte (RFC 1057, RFC 1094, and IRIX
6.5.5), reads every word of the answers, and looks at what has become of the files on Windows.
All of it happens in folders of its own, which are gone at the end.

  - the portmapper, mountd, and what they say to a question that makes no sense;
  - files written and read, emptied, with holes; names that Windows doesn't have, or takes for one;
    dates in a guest whose clock is years behind; permissions; links; renaming; removing;
  - folders of thousands of files, listed while files come and go;
  - what programs on Windows do to the same files in the meantime; folders that may only be read;
  - renaming and removing on a drive with another file system than NTFS;
  - what was dropped on the window: what IRIX takes out of there, and that nothing it can ask for changes
    anything of it on Windows;
  - thousands of steps at random, each checked against a small file system in Python;
  - questions with bytes changed at random: there is an answer or none, and nothing outside the
    shared folders is touched.
"""

import _winapi
import ctypes
import datetime
import importlib.util
import msvcrt
import os
import random
import shutil
import stat
import struct
import sys
import tempfile
import threading
import time

HERE = os.path.dirname(os.path.abspath(__file__))
DLL = os.path.abspath(sys.argv[1]) if len(sys.argv) > 1 else os.path.join(os.path.dirname(HERE), "build", "sharetest.dll")
SEED = int(sys.argv[2]) if len(sys.argv) > 2 else 1

spec = importlib.util.spec_from_file_location("cdromtest", os.path.join(HERE, "cdromtest.py"))
cdromtest = importlib.util.module_from_spec(spec)
spec.loader.exec_module(cdromtest)
Bad, need, looks_exec, long = (getattr(cdromtest, n) for n in "Bad need looks_exec long".split())

OK, PERM, NOENT, IO, ACCES, EXIST, XDEV, NOTDIR, ISDIR, INVAL, FBIG, NOSPC, ROFS = 0, 1, 2, 5, 13, 17, 18, 20, 21, 22, 27, 28, 30
LONG, NOTEMPTY, STALE = 63, 66, 70
MAP, NFS, MOUNT = 100000, 100003, 100005
REG, DIR, LNK = 1, 2, 5
(GETATTR, SETATTR, LOOKUP, READLINK, READ, WRITE, CREATE, REMOVE, RENAME, LINK, SYMLINK, MKDIR, RMDIR, READDIR, STATFS) = (
    1, 2, 4, 5, 6, 8, 9, 10, 11, 12, 13, 14, 15, 16, 17)
NOT = 0xffffffff                                                  # not to be set
NOW_US = 1000000
IO_MAX = 8192

# the guest's clock: the same day and time in 1999
_now = datetime.datetime.now(datetime.timezone.utc)
LAG = (_now.date() - datetime.date(1999, _now.month, min(_now.day, 28))).days * 86400

# ── the module ──────────────────────────────────────────────────────────────────────────────────

P, U = ctypes.c_void_p, ctypes.c_uint32
k32 = ctypes.WinDLL("kernel32", use_last_error=True)
k32.VirtualAlloc.restype = P
k32.VirtualAlloc.argtypes = [P, ctypes.c_size_t, U, U]
k32.VirtualProtect.argtypes = [P, ctypes.c_size_t, U, P]
k32.CreateFileW.restype = P
k32.CreateFileW.argtypes = [ctypes.c_wchar_p, U, U, P, U, U, P]
k32.CloseHandle.argtypes = [P]
k32.SetFileTime.argtypes = [P, P, P, P]
k32.DeviceIoControl.argtypes = [P, U, P, U, P, U, P, P]
k32.GetFileInformationByHandleEx.argtypes = [P, U, P, U]
lib = ctypes.WinDLL(DLL)
for name, res, args in (("nfs_call", None, [P]), ("nfs_report", None, []), ("share_init", U, []), ("share_add", U, [ctypes.c_wchar_p, U]),
                        ("share_drop", None, [U]), ("share_tick", None, []), ("share_enter", None, []), ("share_leave", None, []),
                        ("share_idle", ctypes.c_int, []), ("drop_new", U, [P]), ("drop_add", U, [U, ctypes.c_wchar_p, P]), ("drop_used", U, [U]), ("drop_taken", U, [U]),
                        ("stage_seen", U, [U])):
    f = getattr(lib, name)
    f.restype, f.argtypes = res, args
(D_LEN, D_DATA, D_ALEN, D_ADATA, D_SIZE, D_ROOM, S_NODE, S_NAME, S_BYTES, S_SIZE, SHARES, IF_PATH) = (U * 12).in_dll(lib, "g_places")
FULL, TWICE, BIG = 0x10001, 0x10002, 0x10004
TOP, DROPPED = 0x1a5e, 0x1a5f                                     # the numbers of /host's file system, and of the one that a drop is on
volume = U.in_dll(lib, "g_volume")
P.in_dll(lib, "g_real").value = P.from_address(ctypes.addressof(k32.GetVolumeInformationByHandleW)).value
P.in_dll(lib, "g_set").value = P.from_address(ctypes.addressof(k32.SetFileInformationByHandle)).value

# one datagram's room, with a page after it that can't be touched
PAGE = 4096
size = (D_SIZE + PAGE - 1) & -PAGE
room = k32.VirtualAlloc(None, size + PAGE, 0x3000, 4)
k32.VirtualProtect(room + size, PAGE, 1, ctypes.byref(U()))
room += size - D_SIZE


def log():
    n = ctypes.c_uint64.in_dll(lib, "g_text_n")
    t = ctypes.string_at(ctypes.addressof(ctypes.c_char.in_dll(lib, "g_text")), n.value).decode("latin-1")
    n.value = 0
    return t


def shared():
    """the folders that are shared: their names in IRIX, by their places"""
    base, out = ctypes.c_uint64.in_dll(lib, "g_shares_ptr").value, {}
    for i in range(SHARES):
        at = base + i * S_SIZE
        if U.from_address(at + S_NODE).value:
            out[i] = ctypes.string_at(at + S_NAME, U.from_address(at + S_BYTES).value)
    return out


# ── IRIX's side ─────────────────────────────────────────────────────────────────────────────────

w = struct.Struct(">I").pack


def string(b):
    return w(len(b)) + b + bytes(-len(b) & 3)


class Attr:
    def __init__(self, b, at=0):
        (self.type, self.mode, self.nlink, self.uid, self.gid, self.size, self.block, self.rdev, self.blocks, self.fsid, self.id,
         a, au, m, mu, c, cu) = struct.unpack_from(">17I", b, at)
        need({REG: 0o100000, DIR: 0o040000, LNK: 0o120000}.get(self.type) == self.mode & ~0o7777, "a file of type %d has the mode %o", self.type, self.mode)
        need(max(au, mu, cu) < 1000000, "microseconds of %d", max(au, mu, cu))
        need((self.block, self.rdev) == (IO_MAX, 0) and self.fsid, "block size, device or file system: %d %d %x", self.block, self.rdev, self.fsid)
        need(self.blocks == (self.size + 511) // 512, "%d blocks for %d bytes", self.blocks, self.size)
        need(self.id, "the file number 0")
        self.perm = self.mode & 0o7777
        self.atime, self.mtime, self.ctime = a + au / 1e6, m + mu / 1e6, c + cu / 1e6


def sattr(mode=NOT, uid=NOT, gid=NOT, size=NOT, atime=None, mtime=None):
    def t(x):
        return w(NOT) * 2 if x is None else struct.pack(">II", *x) if isinstance(x, tuple) else struct.pack(">iI", int(x // 1), round(x % 1 * 1e6))
    return struct.pack(">4I", mode, uid, gid, size) + t(atime) + t(mtime)


class Irix:
    """IRIX's kernel, and its mount"""
    disks = {}                                                    # {handle: the number of its file system}

    def on(self, fh, a, d=None):
        """a file's file system is always the same one, and that of the folder it is in, but for /host's"""
        same(a.fsid, self.disks.setdefault(fh, a.fsid), "the number of a file's file system, and what it was")
        up = self.disks.get(d, a.fsid)
        need((a.fsid == up) != (up == TOP and d is not None), "a file is on the file system %x, its folder on %x", a.fsid, up)

    def __init__(self, uid=1000, gid=20):
        self.xid, self.uid, self.gid, self.ahead = random.getrandbits(32), uid, gid, 0

    def time(self):
        return time.time() - LAG + self.ahead

    def cred(self):
        groups = [self.gid, 7, 9][:random.randrange(4)]
        b = w(int(self.time()) & NOT) + string(random.choice((b"IRIS", b"", b"crimson.b2r"))) + w(self.uid) + w(self.gid) + w(len(groups)) + b"".join(map(w, groups))
        return w(1) + string(b)

    def raw(self, q):
        """an answer's bytes; None: there was none"""
        need(len(q) <= D_ROOM - 8, "this test's question is too long")
        U.from_address(room + D_LEN).value = len(q)
        U.from_address(room + D_ALEN).value = 0x55555555
        ctypes.memset(room + D_DATA, 0xee, D_ROOM - 8)
        ctypes.memmove(room + D_DATA, q, len(q))
        lib.share_enter()
        lib.nfs_call(room)
        lib.share_leave()
        n = U.from_address(room + D_ALEN).value
        if not n:
            return None
        need(n <= D_ROOM - 8 and not n & 3, "an answer of %d bytes", n)
        return ctypes.string_at(room + D_ADATA, n)

    def rpc(self, prog, vers, proc, args=b"", cred=None, rpcvers=2):
        self.xid = self.xid + 1 & NOT
        a = self.raw(struct.pack(">6I", self.xid, 0, rpcvers, prog, vers, proc) + (self.cred() if cred is None else cred) + w(0) * 2 + args)
        need(a is not None, "no answer to program %d, procedure %d", prog, proc)
        need(len(a) >= 20 and a[:8] == struct.pack(">II", self.xid, 1), "an answer that isn't one: %s", a[:24].hex())
        return a[8:]

    def call(self, prog, vers, proc, args=b""):
        a = self.rpc(prog, vers, proc, args)
        need(a[:16] == bytes(16), "program %d, procedure %d: refused: %s", prog, proc, a[:16].hex())
        return a[16:]

    def nfs(self, proc, args, fits=None):
        """the error, and what comes after it"""
        a = self.call(NFS, 2, proc, args)
        e = struct.unpack_from(">I", a)[0]
        if e:
            need(len(a) == 4, "procedure %d: the error %d and %d bytes more", proc, e, len(a) - 4)
        elif fits is not None:
            need(len(a) == 4 + fits, "procedure %d: %d bytes", proc, len(a))
        return e, a[4:]

    def attr_of(self, r):
        return r[0], Attr(r[1]) if not r[0] else None

    def mount(self, path, vers=1):
        a = self.call(MOUNT, vers, 1, string(path))
        e = struct.unpack_from(">I", a)[0]
        need(len(a) == (4 if e else 36), "a mount's answer of %d bytes", len(a))
        return e, a[4:]

    def getattr(self, fh):
        e, a = self.attr_of(self.nfs(GETATTR, fh, 68))
        need(e or (a.uid, a.gid) == (self.uid, self.gid), "the owner isn't who asks")
        if not e:
            self.on(fh, a)
        return e, a

    def setattr(self, fh, **what):
        return self.attr_of(self.nfs(SETATTR, fh + sattr(**what), 68))

    def named(self, proc, args):
        e, a = self.nfs(proc, args, 100)
        if e:
            return e, None, None
        fh, a = a[:32], Attr(a, 32)
        if args[32:] not in (string(b"."), string(b"..")):
            self.on(fh, a, args[:32])
        return e, fh, a

    def lookup(self, d, name):
        return self.named(LOOKUP, d + string(name))

    def create(self, d, name, **what):
        return self.named(CREATE, d + string(name) + sattr(**what))

    def mkdir(self, d, name, **what):
        return self.named(MKDIR, d + string(name) + sattr(**what))

    def remove(self, d, name):
        return self.nfs(REMOVE, d + string(name), 0)[0]

    def rmdir(self, d, name):
        return self.nfs(RMDIR, d + string(name), 0)[0]

    def rename(self, d, name, d2, name2):
        return self.nfs(RENAME, d + string(name) + d2 + string(name2), 0)[0]

    def link(self, fh, d, name):
        return self.nfs(LINK, fh + d + string(name), 0)[0]

    def symlink(self, d, name, target):
        return self.nfs(SYMLINK, d + string(name) + string(target) + sattr(mode=0o777), 0)[0]

    def readlink(self, fh):
        e, a = self.nfs(READLINK, fh)
        if e:
            return e, None
        n = struct.unpack_from(">I", a)[0]
        need(len(a) == 4 + (n + 3 & ~3) and not any(a[4 + n:]), "a link's text of %d bytes in %d", n, len(a))
        return e, a[4:4 + n]

    def read(self, fh, at, n):
        e, a = self.nfs(READ, fh + struct.pack(">III", at, n, n))
        if e:
            return e, None, None
        got = struct.unpack_from(">I", a, 68)[0]
        need(len(a) == 72 + (got + 3 & ~3) and got <= n and not any(a[72 + got:]), "%d bytes read of %d, in %d", got, n, len(a))
        return e, a[72:72 + got], Attr(a)

    def write(self, fh, at, data):
        return self.attr_of(self.nfs(WRITE, fh + struct.pack(">III", 0, at, 0) + string(data), 68))

    def readdir(self, d, cookie, n=IO_MAX):
        """the error, the entries (number, name, cookie), and whether that was the end"""
        e, a = self.nfs(READDIR, d + struct.pack(">II", cookie, n))
        if e:
            return e, None, None
        need(len(a) + 4 <= n, "a listing of %d bytes for %d", len(a) + 4, n)
        at, out, dirents = 0, [], 0
        while struct.unpack_from(">I", a, at)[0]:
            number, length = struct.unpack_from(">II", a, at + 4)
            name = a[at + 12:at + 12 + length]
            at += 12 + (length + 3 & ~3)
            need(0 < length <= 255, "a name of %d bytes", length)
            out.append((number, name, struct.unpack_from(">I", a, at)[0]))
            at += 4
            dirents += 18 + length + 1 + 7 & ~7
        need(dirents < n, "the kernel has no room for the %d bytes of a listing for %d", dirents, n)
        need(len(a) == at + 8, "a listing with %d bytes after it", len(a) - at - 8)
        return e, out, struct.unpack_from(">I", a, at + 4)[0]

    def ls(self, d, n=None, each=None):
        """{name: number} of all that is in a folder"""
        out, cookie, end = {}, 0, 0
        while not end:
            e, some, end = self.readdir(d, cookie, n or random.choice((512, 1024, 4096, IO_MAX)))
            need(not e, "a listing ends with the error %d", e or 0)
            need(some or end, "a listing that doesn't go on")
            for number, name, cookie in some:
                need(name not in out, "%r is listed twice", name)
                out[name] = number
            if each:
                each([x[1] for x in some])
        need(b"." in out and b".." in out, "a folder without . and ..")
        return out

    def names(self, d, n=None):
        return set(self.ls(d, n)) - {b".", b".."}

    def statfs(self, fh):
        e, a = self.nfs(STATFS, fh, 20)
        return e, struct.unpack(">5I", a) if not e else None

    # what programs do
    def put(self, d, name, data, mode=0o644):
        e, fh, a = self.create(d, name, mode=mode, size=0)
        need(not e, "creating %r: error %d", name, e)
        for at in range(0, len(data), IO_MAX):
            e, a = self.write(fh, at, data[at:at + IO_MAX])
            need(not e, "writing to %r: error %d", name, e)
        return fh, a

    def get(self, fh):
        out = b""
        while True:
            e, b, a = self.read(fh, len(out), IO_MAX)
            need(not e, "reading: error %d", e)
            out += b
            if len(b) < IO_MAX or len(out) >= a.size:
                return out

    def walk(self, d, *names):
        for n in names:
            e, d, a = self.lookup(d, n)
            need(not e, "%r: error %d", n, e)
        return d


def same(got, want, what, *args):
    if got != want:
        if isinstance(got, set) and isinstance(want, set):
            got, want = got - want, want - got                    # (what is too much, and what is missing)
        raise Bad("%s: %.300r, not %.300r" % (what % args if args else what, got, want))


def filetime(t):
    return ctypes.byref(ctypes.c_uint64(round(t * 1e7) + 116444736000000000))


def dated(path, t):
    """a file's dates on Windows"""
    h = k32.CreateFileW(long(path), 0x100, 7, None, 3, 0x02000000, None)
    need(h != P(-1).value and k32.SetFileTime(h, None, filetime(t), filetime(t)), "this test can't set a date")
    k32.CloseHandle(h)


def sized(data, n):
    """data as it is when its file is made n bytes long"""
    return data[:n] + bytes(max(0, n - len(data)))


def new(path, data=b""):
    with open(long(path), "wb") as f:
        f.write(data)


def large(path, size):
    """a file of that size that takes no room on the disk"""
    with open(path, "wb") as f:
        n = ctypes.c_uint32()
        need(k32.DeviceIoControl(msvcrt.get_osfhandle(f.fileno()), 0x900c4, None, 0, None, 0, ctypes.byref(n), None), "FSCTL_SET_SPARSE")
        f.truncate(size)


class Place:
    """the folders, and what is shared of them"""

    def __init__(self):
        self.top = tempfile.mkdtemp(prefix="b2r-sharetest-", dir=os.path.realpath(tempfile.gettempdir()))
        need(lib.share_init() == 1 and lib.share_init() == 1, "no memory")
        self.irix = Irix()
        self.n = 0
        e, self.root = self.irix.mount(b"/")
        need(not e, "mounting /: error %d", e)

    def share(self, name=None, ro=0):
        """a new folder that is shared: its path on Windows, and IRIX's handle"""
        self.n += 1
        p = os.path.join(self.top, "%d" % self.n, name or "t%d" % self.n)
        os.makedirs(long(p))
        had = set(shared().values())
        e = lib.share_add(p, ro)
        need(not e, "sharing a folder: error %d", e)
        return p, self.irix.walk(self.root, (set(shared().values()) - had).pop())

    def rest(self):
        """nothing is asked for a while: its files are closed"""
        t = time.time()
        while True:
            lib.share_enter()
            n = lib.share_idle()
            lib.share_leave()
            if n == -1:
                return time.time() - t
            need(0 < n < 100 and time.time() - t < 3, "it waits %d ms", n)
            time.sleep(n / 1000)

    def drop(self):
        for i in shared():
            lib.share_drop(i)
        lib.share_tick()

    def close(self):
        def again(what, path, error):
            os.chmod(path, stat.S_IWRITE)                         # (read only)
            what(path)
        self.drop()
        shutil.rmtree(long(self.top), onexc=again)


# ── the tests ───────────────────────────────────────────────────────────────────────────────────

def t_rpc(p):
    i = p.irix
    port = lambda prog, vers, prot=17: i.call(MAP, 2, 3, struct.pack(">IIII", prog, vers, prot, 0))
    same(port(MAP, 2), w(111), "the portmapper's port")
    for v in (2, 3):
        same(port(NFS, v), w(2049), "NFS's port")
    for v in (1, 2, 3):
        same(port(MOUNT, v), w(2049), "mountd's port")
    same(port(NFS, 2, 6), w(0), "NFS's port over TCP")
    same(port(391004, 1), w(0), "the port of SGI's own mountd")
    same(port(100026, 1), w(0), "the port of a program that isn't there")
    a, at, got = i.call(MAP, 2, 4), 0, set()
    while struct.unpack_from(">I", a, at)[0]:
        got.add(struct.unpack_from(">4I", a, at + 4))
        at += 20
    same(got, {(MAP, 2, 17, 111), (NFS, 2, 17, 2049), (MOUNT, 1, 17, 2049)}, "the portmapper's list")
    same(i.call(MAP, 2, 1, struct.pack(">IIII", 1, 1, 17, 1)), w(0), "taking in another's program")
    for prog, vers in ((MAP, 2), (NFS, 2), (MOUNT, 1), (MOUNT, 2)):
        same(i.call(prog, vers, 0), b"", "the procedure that does nothing")
        same(i.rpc(prog, vers, 0, cred=w(0) * 2)[:16], bytes(16), "the same, asked by nobody")
    ok = struct.pack(">III", 0, 0, 0)
    same(i.rpc(NFS, 3, 1), ok + struct.pack(">III", 2, 2, 2), "NFS version 3")
    same(i.rpc(MOUNT, 3, 1), ok + struct.pack(">III", 2, 1, 2), "mountd's version 3")
    same(i.rpc(MAP, 3, 1), ok + struct.pack(">III", 2, 2, 2), "the portmapper's version 3")
    same(i.rpc(391004, 1, 1), ok + w(1), "SGI's own mountd")
    same(i.rpc(NFS, 2, 18), ok + w(3), "NFS's procedure 18")
    same(i.rpc(MOUNT, 1, 7), ok + w(3), "mountd's procedure 7")
    same(i.rpc(NFS, 2, 1), ok + w(4), "a question that is too short")
    same(i.rpc(NFS, 2, 4, p.root + w(5) + b"ab\0\0"), ok + w(4), "a name that is longer than the question")
    same(i.rpc(NFS, 2, 4, p.root + w(0xfffffffd) + b"ab\0\0"), ok + w(4), "a name of 4 GB")
    same(i.rpc(NFS, 2, 1, p.root, rpcvers=3), struct.pack(">IIII", 1, 0, 2, 2), "RPC version 3")
    same(i.rpc(NFS, 2, 1, p.root, cred=w(0) * 2), struct.pack(">III", 1, 1, 5), "a question by nobody")
    same(i.rpc(NFS, 2, 1, p.root, cred=w(1) + string(b"\0" * 8)), struct.pack(">III", 1, 1, 1), "credentials that are too short")
    same(i.rpc(NFS, 2, 1, p.root, cred=w(1) + string(w(1) + w(256) + bytes(300))), struct.pack(">III", 1, 1, 1), "a machine's name that is too long")
    good = struct.pack(">6I", 1, 0, 2, NFS, 2, 0) + bytes(16)
    need(i.raw(good) and i.raw(good[:39]) is None and i.raw(b"") is None, "half a question is answered")
    need(i.raw(good[:4] + w(1) + good[8:]) is None, "an answer is answered")
    need(i.raw(struct.pack(">6I", 1, 0, 2, MAP, 2, 5) + bytes(64)) is None, "a question to every machine is answered")
    same(i.getattr(bytes(32))[0], STALE, "a handle of zeros")
    for at in range(16):
        h = bytearray(p.root)
        h[at] ^= 0x41
        same(i.getattr(bytes(h))[0], STALE, "a handle with byte %d changed", at)


def t_top(p):
    i = p.irix
    same(i.ls(p.root), {b".": 1, b"..": 1}, "/host with nothing in it")
    e, a = i.getattr(p.root)
    need(not e and (a.type, a.perm, a.id) == (DIR, 0o555, 1), "/host isn't a folder that can be read")
    a1, h1 = p.share("Alpha")
    p.share("Two words & more")
    p.share("Alpha")
    p.share("gr\xfc\xdfe")
    want = {b"Alpha", b"Two words & more", b"Alpha~1", b"gr\xfc\xdfe"}
    same(i.names(p.root), want, "/host")
    ids = i.ls(p.root)
    for n in want:
        e, h, a = i.lookup(p.root, n)
        need(not e and a.id == ids[n] and a.type == DIR, "%r in /host", n)
        same(i.mount(b"/" + n), (0, h), "mounting it alone")
        same(i.lookup(h, b"..")[1], p.root, "what is above it")
        same(i.ls(h), {b".": a.id, b"..": 1}, "what is in it")
    same(i.lookup(p.root, b"..")[1], p.root, "what is above /host")
    same(i.lookup(p.root, b"alpha")[0], NOENT, "another spelling")
    same(i.lookup(p.root, b"Alpha2")[0], NOENT, "one that isn't there")
    os.makedirs(long(a1 + "\\sub dir\\deeper"))
    new(a1 + "\\sub dir\\file")
    deeper = i.walk(h1, b"sub dir", b"deeper")
    for path, want in ((b"/Alpha/sub dir/deeper", (0, deeper)), (b"//Alpha//sub dir/./deeper/", (0, deeper)), (b"", (0, p.root)), (b"/.", (0, p.root)),
                       (b"/Alpha/..", (0, p.root)), (b"/Alpha/../../..", (0, p.root)), (b"/Alpha/nothing", (NOENT, b"")), (b"/nothing/Alpha", (NOENT, b"")),
                       (b"/Alpha/sub dir/file", (NOTDIR, b"")), (b"/Alpha/sub dir/file/x", (NOTDIR, b"")), (b"/Alpha/" + b"x" * 1000, (LONG, b""))):
        same(i.mount(path, random.choice((1, 2))), want, "mounting %r", path)
    for proc in (5, 6):
        a, at, got = i.call(MOUNT, 1, proc), 0, []
        while struct.unpack_from(">I", a, at)[0]:
            n = struct.unpack_from(">I", a, at + 4)[0]
            got.append(a[at + 8:at + 8 + n])
            at += 8 + (n + 3 & ~3) + 4
        same(got, [b"/"] + [b"/" + n for n in shared().values()], "what mountd offers")
        same(len(a), at + 4, "the length of that")
    same(i.call(MOUNT, 1, 2), w(0), "who has mounted it")
    same(i.call(MOUNT, 1, 3, string(b"/")), b"", "the end of a mount")
    for e in (i.create(p.root, b"x", mode=0o644)[0], i.mkdir(p.root, b"x")[0], i.remove(p.root, b"Alpha"), i.rmdir(p.root, b"Alpha"),
              i.rename(p.root, b"Alpha", p.root, b"Beta"), i.symlink(p.root, b"x", b"y"), i.setattr(p.root, mode=0o777)[0], i.rename(h1, b"sub dir", p.root, b"x")):
        same(e, ROFS, "a change in /host")
    e, s = i.statfs(p.root)
    free = min(shutil.disk_usage(a1).free // IO_MAX, 0x7ffffff)
    need(not e and s[:2] == (IO_MAX, IO_MAX) and abs(s[4] - free) < 20000 and s[3] <= s[2], "the room on the disk: %r, %d", s, free)


def t_shares(p):
    i = p.irix
    log()
    a, ha = p.share("one")
    lib.share_tick()
    need("b2r: shared folder: /host/one is %s\n" % a in log(), "the log doesn't say what is shared")
    b, hb = p.share("two", 1)
    lib.share_tick()
    same(log(), "b2r: shared folder: /host/two is %s (read only)\n" % b, "the log")
    same(lib.share_add(a, 0), TWICE, "sharing it again")
    same(lib.share_add(a.upper() + "\\", 1), TWICE, "... in capitals")
    same(lib.share_add(a + "\\no", 0), 2, "sharing what isn't there")
    same(lib.share_add(a + "\\no\\more", 0), 3, "... nor where it is")
    new(a + "\\file")
    same(lib.share_add(a + "\\file", 0), 267, "sharing a file")
    cwd = os.getcwd()
    os.makedirs(a + "\\in")
    os.chdir(a)
    try:
        same(lib.share_add("in", 0), 0, "sharing a folder by a relative path")
    finally:
        os.chdir(cwd)
    _winapi.CreateJunction(a + "\\in", p.top + "\\other name")
    same(lib.share_add(p.top + "\\other name", 0), TWICE, "sharing a link to one")
    os.rmdir(p.top + "\\other name")
    h = i.walk(ha, b"in")
    i.put(h, b"f", b"abc")
    hi = i.walk(p.root, b"in")
    f = i.walk(hi, b"f")
    same(i.get(f), b"abc", "the same file by the other way")
    place = {n: k for k, n in shared().items()}
    lib.share_tick(), log()
    lib.share_drop(place[b"in"])
    for x in (hi, f):
        same(i.getattr(x)[0], STALE, "what isn't shared any more")
    same(i.get(i.walk(h, b"f")), b"abc", "the same file by the way that is left")
    lib.share_drop(place[b"in"])                                  # (again: nothing)
    lib.share_tick()
    same(log(), "b2r: shared folder: /host/in: not any more\n", "the log")
    same(i.names(p.root), {b"one", b"two"}, "what is left")
    i.mount(b"/")
    lib.share_tick()
    same(log(), "b2r: shared folders: IRIX has mounted them\n", "the log")
    for k in range(len(shared()), SHARES):
        p.share("f%d" % k)
    q = os.path.join(p.top, "much")
    os.makedirs(q)
    same(lib.share_add(q, 0), FULL, "one too many")
    same(len(i.names(p.root)), SHARES, "how many there are")
    # a whole drive, to be read only
    p.drop()
    drive = os.path.splitdrive(p.top)[0]
    same(lib.share_add(drive + "\\", 1), 0, "sharing a drive")
    same(list(shared().values()), [drive[:1].encode()], "its name")
    d = i.walk(p.root, drive[:1].encode())
    got, want = i.names(d), set(os.listdir(drive + "\\"))
    need({n.decode("latin-1") for n in got} <= want and len(got) > len(want) // 2, "a drive's files: %r, %r", got, want)
    odd = {}
    for n in got:
        e = i.lookup(d, n)[0]
        if e:
            odd[n] = e
    need(set(odd.values()) <= {FBIG, NOENT, ACCES}, "what its files say: %r", odd)
    parts = os.path.splitdrive(p.top)[1].strip("\\").split("\\")
    x = i.walk(d, *[s.encode("latin-1") for s in parts])
    same(i.create(x, b"no", mode=0o644)[0], ROFS, "a file on it")
    return "%d of a drive's %d files, %d of them not to be had" % (len(got), len(want), len(odd))


def t_files(p):
    i = p.irix
    d, h = p.share()
    e, f, a = i.create(h, b"new", mode=0o644, size=0)
    need(not e and (a.type, a.size, a.perm, a.nlink) == (REG, 0, 0o666, 1), "a new file: %d", e)
    same(open(d + "\\new", "rb").read(), b"", "it on Windows")
    same(i.read(f, 0, IO_MAX)[:2], (0, b""), "reading it")
    for length in (1, 3, 8191, 8192, 8193, 100000, 1 << 20):
        data = random.randbytes(length)
        f, a = i.put(h, b"f%d" % length, data)
        same(a.size, length, "the size after the last write")
        need(open(d + "\\f%d" % length, "rb").read() == data, "a file of %d bytes isn't right on Windows", length)
        need(i.get(f) == data, "a file of %d bytes isn't right when it is read", length)
        for _ in range(20):
            at, n = random.randrange(length + 5), random.randrange(IO_MAX + 1)
            need(i.read(f, at, n)[1] == data[at:at + n], "%d bytes of %d at %d", n, length, at)
    same(i.read(f, 0x7fffffff, 1)[:2], (0, b""), "reading far behind the end")
    same(i.read(f, 0xffffffff, 5)[:2], (0, b""), "reading at the very end of what can be said")
    same(len(i.nfs(READ, f + struct.pack(">III", 0, 60000, 60000))[1]) - 72, IO_MAX, "asking for too much")
    # in any order, and with holes
    data = bytearray()
    e, f, a = i.create(h, b"holes", mode=0o644)
    for _ in range(200):
        at, b = random.randrange(150000), random.randbytes(random.randrange(1, 3000))
        data += bytes(max(0, at + len(b) - len(data)))
        data[at:at + len(b)] = b
        e, a = i.write(f, at, b)
        need(not e and a.size == len(data), "a write at %d: error %d", at, e)
        if random.random() < .3:
            n = random.randrange(len(data) + 5000)
            data = sized(data, n)
            e, a = i.setattr(f, size=n)
            need(not e and a.size == n, "setting the size %d: error %d", n, e)
    need(i.get(f) == data and open(d + "\\holes", "rb").read() == data, "a file written in any order isn't right")
    same(i.write(f, 100, b"")[1].size, len(data), "writing nothing")
    # created again: it stays, unless it is to be emptied
    same(i.create(h, b"holes", mode=0o600)[2].size, len(data), "creating a file that is there")
    same(i.create(h, b"holes", mode=0o600, size=0)[2].size, 0, "... and emptying it")
    same(i.read(f, 0, 10)[:2], (0, b""), "... by its old handle")
    # too large for this way
    same(i.write(f, 0x7fffffff, b"x")[0], FBIG, "writing behind 2 GB")
    same(i.write(f, 0xffffffff, b"x")[0], FBIG, "writing behind 4 GB")
    same(i.setattr(f, size=0x80000000)[0], FBIG, "a size of 2 GB")
    large(d + "\\large", 1 << 31)
    same(i.lookup(h, b"large")[0], FBIG, "a file of 2 GB")
    need(b"large" in i.names(h), "a file of 2 GB isn't listed")
    with open(d + "\\large", "r+b") as x:
        x.truncate((1 << 31) - 1)
    e, f, a = i.lookup(h, b"large")
    need(not e and a.size == 0x7fffffff, "a file of 2 GB less 1: error %d", e)
    same(i.read(f, 0x7ffffff0, IO_MAX)[1], bytes(15), "its end")
    same(i.remove(h, b"large"), 0, "removing it")
    for e in (i.read(h, 0, 10)[0], i.write(h, 0, b"x")[0], i.setattr(h, size=0)[0]):
        same(e, ISDIR, "a folder read or written as a file")
    same(i.create(h, b"pipe", mode=0o010644)[0], PERM, "a pipe")
    same(i.create(h, b"file", mode=0o100644)[0], 0, "a file with a file's bits")
    same(i.lookup(f, b"x")[0], STALE, "a name in a file that is gone")
    f = i.walk(h, b"new")
    same(i.lookup(f, b"x")[0], NOTDIR, "a name in a file")
    same(i.create(f, b"x", mode=0o644)[0], NOTDIR, "a new file in a file")
    same(i.readdir(f, 0)[0], NOTDIR, "a listing of a file")
    same(i.readlink(f)[0], INVAL, "a file read as a link")


NAMES = (b"plain", b"with space", b"a:b", b"a*b?", b'"quoted"', b"<in>|out", b"back\\slash", b"dot.", b"dots..", b"space ", b" first", b". .", b"...",
         b"nul", b"NUL.txt", b"con", b"aux.c", b"com1", b"lpt9.x", b"CON.", b"prn ", b"caf\xe9", b"\xc4rger", b"\x80\x9f\xff", b"tab\tbell\a\x01\x1f", b"new\nline",
         "\u65e5\u672c\u8a9e".encode(), "\u20ac 5".encode(), "\U0001f600".encode(), "caf\xe9".encode(), b"\xe6\x97", b"~1", b"LONGFI~1.TXT", b".nfs0001", b".cshrc", b"a~", b"#x#", b"%41",
         b"..x", b"-rf", b"x" * 255, b"\xe9" * 255, "\u20ac".encode() * 85, b"$MFT", b"a\x7fb", b"\xef\x80\xba", b"x\xef\x84\x80", b"\xa0", b"desktop.ini")


def t_names(p):
    i = p.irix
    d, h = p.share()
    made, fhs = [], {}
    order = list(NAMES)
    random.shuffle(order)
    for n in order:
        before = set(os.listdir(long(d)))
        e, f, a = i.create(h, n, mode=0o644, size=0)
        need(not e, "creating %r: error %d", n, e)
        more = set(os.listdir(long(d))) - before
        need(len(more) == 1, "creating %r makes %r", n, more)
        made.append((n, more.pop()))
        need(not i.write(f, 0, n)[0], "writing to %r", n)
        fhs[n] = f
        same(i.lookup(h, n)[1], f, "%r", n)
    same(i.names(h), set(NAMES), "the names")
    for n, win in made:
        with open(long(d + "\\" + win), "rb") as x:
            same(x.read(), n, "what is in %r on Windows", win)
        same(i.get(fhs[n]), n, "what is in %r", n)
    plain = [n for n, win in made if win.encode("latin-1", "replace") == n]
    for n in (b"plain", b"with space", b"caf\xe9", b".cshrc", b"x" * 255, b"a~", b"LONGFI~1.TXT"):
        need(n in plain, "%r isn't %r on Windows", n, n)
    ids = i.ls(h)
    for n in NAMES:
        same(i.getattr(fhs[n])[1].id, ids[n], "the number of %r", n)
        same(i.remove(h, n), 0, "removing %r", n)
        same(i.lookup(h, n)[0], NOENT, "%r when it is gone", n)
        same(i.getattr(fhs[n])[0], STALE, "its handle")
    same(os.listdir(long(d)), [], "what is left")
    same(i.create(h, b"x" * 256, mode=0o644)[0], LONG, "a name of 256 bytes")
    same(i.lookup(h, b"x" * 256)[0], LONG, "looking for it")
    same(i.lookup(h, b"")[0], INVAL, "no name at all")
    same(i.create(h, b"a\0b", mode=0o644)[0], INVAL, "a name with a 0 in it")
    for n in (b"a/b", b"../x", b"..\\x", b"/etc", b"..\\..\\x", b"C:\\x", b"\\\\?\\C:\\x", b"x:stream", b"x::$DATA"):
        e, f, a = i.create(h, n, mode=0o644)
        same(e, 0, "creating %r", n)
        same(len(os.listdir(long(d))), 1, "files after %r", n)
        same(i.names(h), {n}, "its name")
        same(i.remove(h, n), 0, "removing it")
    same(os.listdir(long(d)), [], "what is left")
    for n in (b".", b".."):
        same((i.create(h, n, mode=0o644)[0], i.mkdir(h, n)[0], i.rmdir(h, n), i.remove(h, n)), (ISDIR, EXIST, INVAL, INVAL), "making and removing %r", n)
        same(i.symlink(h, n, b"x"), EXIST, "a link %r", n)
    # what comes from Windows
    for n, want in (("readme.txt", b"readme.txt"), ("Gr\xf6\xdfe.txt", b"Gr\xf6\xdfe.txt"), ("\u65e5\u672c", "\u65e5\u672c".encode()), ("a\uf03ab", b"a:b"),
                    ("\u20ac\xe9", "\u20ac\xe9".encode()), ("x\uf100\uf12a", None), ("\ud83d\ude00", "\U0001f600".encode()), ("\u65e5" * 86, b""), ("a\uf041", "a\uf041".encode())):
        new(d + "\\" + n)
        got = i.names(h)
        if want:
            same(got, {want}, "Windows' %r", n)
        else:
            same(len(got), 1 if want is None else 0, "how many names %r has", n)
        for g in got:
            e, f, a = i.lookup(h, g)
            need(not e, "%r, Windows' %r: error %d", g, n, e)
            same(i.remove(h, g), 0, "removing %r", g)
        if not got:
            os.remove(long(d + "\\" + n))
        same(os.listdir(long(d)), [], "what is left")


def t_capitals(p):
    """names that are the same for Windows"""
    i = p.irix
    d, h = p.share()
    pairs = ((b"makefile", b"Makefile"), (b"a", b"A"), (b"\xe9t\xe9", b"\xc9T\xc9"), ("\u03b1x".encode(), "\u0391X".encode()), (b"nul", b"NUL"), (b"x.C", b"x.c"),
             (b"dot.", b"DOT."), (b"q" * 250, b"Q" * 250))
    for pair in pairs:
        for one, two in (pair, pair[::-1]):
            f1, a = i.put(h, one, b"first")
            same(i.lookup(h, two)[0], NOENT, "%r when there is %r", two, one)
            f2, a = i.put(h, two, b"the second")
            same((i.get(f1), i.get(f2)), (b"first", b"the second"), "what is in the two")
            same(i.names(h), {one, two}, "their names")
            same(len(os.listdir(long(d))), 2, "how many Windows has")
            # the first goes: the second keeps its name, and a new first gets along with it
            same(i.remove(h, one), 0, "removing %r", one)
            same(i.names(h), {two}, "the one that is left")
            same(i.lookup(h, two)[1], f2, "its handle")
            same(i.get(f2), b"the second", "what is in it")
            same(i.lookup(h, one)[0], NOENT, "the other")
            f1, a = i.put(h, one, b"first again")
            same((i.get(f1), i.get(f2)), (b"first again", b"the second"), "what is in the two")
            same(i.names(h), {one, two}, "their names")
            # one takes the other's place
            same(i.rename(h, one, h, two), 0, "renaming %r to %r", one, two)
            same(i.names(h), {two}, "what is left")
            same((i.getattr(f2)[0], i.get(f1)), (STALE, b"first again"), "the one that it replaced, and the one that did")
            # and a name changes only its letters
            same(i.rename(h, two, h, one), 0, "renaming %r to %r", two, one)
            same(i.names(h), {one}, "its name")
            same(i.get(f1), b"first again", "what is in it")
            same(i.remove(h, one), 0, "removing it")
            same(os.listdir(long(d)), [], "what is left")
    # a name that looks like the second of two
    i.put(h, b"two", b"first")
    i.put(h, b"TWO", b"second")
    marked = [n for n in os.listdir(d) if n != "two"][0]
    i.put(h, marked.encode(), b"third")
    same((i.names(h), len(os.listdir(d))), ({b"two", b"TWO", marked.encode()}, 3), "three files")
    for n, data in ((b"two", b"first"), (b"TWO", b"second"), (marked.encode(), b"third")):
        same(i.get(i.walk(h, n)), data, "what is in %r", n)
        same(i.remove(h, n), 0, "removing %r", n)
    i.put(h, b"Readme", b"1")
    same(os.listdir(d), ["Readme"], "a name with capitals")
    same(i.rename(h, b"Readme", h, b"README"), 0, "renaming it")
    same(os.listdir(d), ["README"], "its name on Windows")
    e, sub, a = i.mkdir(h, b"readme")
    need(not e, "a folder: error %d", e)
    i.put(sub, b"x", b"2")
    same(i.get(i.walk(h, b"readme", b"x")), b"2", "a file in a folder with such a name")


def t_dates(p):
    i = p.irix
    d, h = p.share()
    i.getattr(p.root)
    date = lambda t: datetime.datetime.fromtimestamp(0, datetime.timezone.utc) + datetime.timedelta(seconds=t)
    near = lambda a, b, what, by=2: need(abs(a - b) <= by, "%s: %s, not %s (%+.6f s)", what, date(a), date(b), a - b)
    win = lambda n: os.stat(d + "\\" + n).st_mtime
    new(d + "\\win")
    near(i.lookup(h, b"win")[2].mtime, i.time(), "what Windows just wrote")
    f, a = i.put(h, b"irix", b"x")
    near(a.mtime, i.time(), "what IRIX just wrote")
    near(win("irix"), time.time(), "the same on Windows")
    near(i.getattr(p.root)[1].mtime, i.time(), "/host", 60)
    for name, then in (("y2010", 1262304000.25), ("y1998", 883612800.5), ("y1985", 473385600), ("y1970", 1)):
        new(d + "\\" + name)
        dated(d + "\\" + name, then)
        near(i.lookup(h, name.encode())[2].mtime, then - LAG if then > i.time() + 86400 else then, name, .000002)
    new(d + "\\y1960")
    dated(d + "\\y1960", -10 * 365.25 * 86400)
    same(i.lookup(h, b"y1960")[2].mtime, 0, "a date before 1970")
    # what IRIX sets: the present, as the kernel says it or as a program does; a while ago; long ago
    for k in range(3):
        dated(d + "\\irix", time.time() - 5000)
        what = ((5, NOW_US), i.time(), i.time() - 1)[k]
        e, a = i.setattr(f, atime=what, mtime=what)
        need(not e, "setting a date: error %d", e)
        near(win("irix"), time.time(), "the present")
        near(a.mtime, i.time(), "the present, in IRIX")
    for ago in (10, 3600, 100 * 86400, 360 * 86400):
        t = int(i.time()) - ago + .123456
        e, a = i.setattr(f, mtime=t)
        near(a.mtime, t, "a date that was set", .000002)
        near(win("irix"), t + LAG, "the same on Windows", .00001)
        near(i.lookup(h, b"irix")[2].mtime, t, "the same again", .000002)
    for t in (800000000.75, 500000000, 3):
        e, a = i.setattr(f, mtime=t, atime=t)
        near(a.mtime, t, "a date of long ago", .000002)
        near(a.atime, t, "the other one", .000002)
        near(win("irix"), t, "the same on Windows", .00001)
    # cp -p, tar: written, then dated, and it stays
    f, a = i.put(h, b"tar", b"abc")
    t = int(i.time()) - 7777
    i.write(f, 3, b"def")
    i.setattr(f, mtime=t, atime=t)
    same(i.getattr(f)[1].mtime, t, "the date after that")
    p.rest()
    same(i.getattr(f)[1].mtime, t, "the date when it is closed")
    i.write(f, 6, b"ghi")
    near(i.getattr(f)[1].mtime, i.time(), "the date when it is written again")
    # make: the one written later is the newer, on whatever side
    for k in range(6):
        if k & 1:
            i.put(h, b"m%d" % k, b"x")
        else:
            new(d + "\\m%d" % k)
        time.sleep(.02)
    times = [i.lookup(h, b"m%d" % k)[2].mtime for k in range(6)]
    same(times, sorted(times), "the order of files written one after another")
    need(len(set(times)) == 6, "files written one after another have the same date")
    # emptying a file changes its date, even an empty one's
    for name in (b"tar", b"empty"):
        f = i.create(h, name, mode=0o644)[1]
        dated(d + "\\" + name.decode(), time.time() - 5000)
        e, a = i.setattr(f, size=0)
        near(a.mtime, i.time(), "the date of a file that is emptied")
    # a folder's, when something comes into it
    e, s, a = i.mkdir(h, b"sub")
    near(a.mtime, i.time(), "a new folder")
    dated(d + "\\sub", time.time() - 5000)
    i.put(s, b"x", b"")
    near(i.getattr(s)[1].mtime, i.time(), "a folder with something new in it")
    # the guest's clock is set by hand: from then on it counts
    i.ahead = 400 * 86400
    f, a = i.put(h, b"later", b"x")
    near(a.mtime, i.time(), "what IRIX writes after its clock was set")
    i.ahead = LAG
    f, a = i.put(h, b"today", b"x")
    near(a.mtime, time.time(), "what it writes when its clock is right")
    near(i.lookup(h, b"y2010")[2].mtime, 1262304000.25, "an old file then", .000002)
    i.ahead = 0
    i.getattr(p.root)


def t_modes(p):
    i = p.irix
    d, h = p.share()
    ro = lambda n: not os.stat(d + "\\" + n).st_mode & stat.S_IWRITE
    script, elf = b"#!/bin/sh\necho hello\n" + b"x" * 30, b"\x7fELF\x01\x02\x01" + bytes(9) + b"\0\2\0\10" + bytes(40)
    for name, data, want in (("text", b"hello" * 9, 0o666), ("script", script, 0o777), ("program", elf, 0o777), ("empty", b"", 0o666)):
        new(d + "\\" + name, data)
        same(looks_exec(data), want == 0o777, "what cdromtest says of %s", name)
        same(oct(i.lookup(h, name.encode())[2].perm), oct(want), "the permissions of %s", name)
    # said by IRIX
    for mode in (0o644, 0o755, 0o600, 0o444, 0o555, 0o700, 0o200, 0o577, 0o411, 0o633):
        for data in (b"text" * 10, script):
            e, f, a = i.create(h, b"m", mode=mode, size=0)
            need(not e, "creating with %o: error %d", mode, e)
            same(ro("m"), not mode & 0o200, "whether a file made with %o is read only on Windows", mode)
            e, a = i.write(f, 0, data)
            need(not e, "writing to a file just made with %o: error %d", mode, e)
            want = (0o666 if mode & 0o200 else 0o444) | (0o111 if mode & 0o100 or data == script else 0)
            same(oct(a.perm), oct(want), "a file made with %o", mode)
            same(oct(i.getattr(f)[1].perm), oct(want), "... asked again")
            same(i.get(f), data, "what is in it")
            for again in (0o755, 0o644, 0o555, 0o400, 0o777, 0o577, 0o655, 0o722, 0o422, 0o644):
                e, a = i.setattr(f, mode=again)
                need(not e, "chmod %o: error %d", again, e)
                want = (0o666 if again & 0o200 else 0o444) | (0o111 if again & 0o100 else 0)
                same(oct(a.perm), oct(want), "chmod %o", again)
                same(oct(i.lookup(h, b"m")[2].perm), oct(want), "... looked up")
                same(ro("m"), not again & 0o200, "... on Windows")
                same(i.write(f, 0, data)[0], 0, "a write to it")
                same(i.get(f), data, "what is in it")
                same(oct(i.getattr(f)[1].perm), oct(want), "... after that")
            same(i.remove(h, b"m"), 0, "removing it")
    # an owner is taken and forgotten; a folder's permissions too
    f, a = i.put(h, b"own", b"x")
    e, a = i.setattr(f, uid=5, gid=6, mode=0o644)
    need(not e and (a.uid, a.gid) == (i.uid, i.gid), "chown: error %d", e)
    e, s, a = i.mkdir(h, b"dir", mode=0o700)
    same(oct(a.perm), oct(0o777), "a folder")
    e, a = i.setattr(s, mode=0o555)
    same((e, oct(a.perm)), (0, oct(0o777)), "chmod on a folder")
    a = Irix(0, 0).getattr(f)[1]
    same((a.uid, a.gid), (0, 0), "the owner, for root")
    # a program written over: its first bytes say what it is now, unless IRIX said so
    f, a = i.put(h, b"prog", script)
    same(oct(a.perm), oct(0o777), "a script")
    same(oct(i.write(f, 0, b"text" * 10)[1].perm), oct(0o666), "a script with other bytes over it")
    same(oct(i.write(f, 0, script)[1].perm), oct(0o777), "... and the old ones again")
    e, a = i.setattr(f, mode=0o644)
    same(oct(i.write(f, 0, script)[1].perm), oct(0o666), "a script that isn't to be run")
    # by two names
    same(i.link(f, h, b"prog2"), 0, "a second name")
    g = i.walk(h, b"prog2")
    i.getattr(g)
    i.setattr(f, mode=0o755)
    same(oct(i.getattr(g)[1].perm), oct(0o777), "the permissions by the other name")
    i.setattr(g, mode=0o444)
    same(oct(i.getattr(f)[1].perm), oct(0o444), "... and back")


def t_links(p):
    i = p.irix
    d, h = p.share()
    d2, h2 = p.share()
    f, a = i.put(h, b"file", b"abc")
    same(i.link(f, h, b"again"), 0, "a second name")
    e, g, a = i.lookup(h, b"again")
    same(a.nlink, 2, "how many names it has")
    same(i.getattr(f)[1].nlink, 2, "... by the first")
    i.write(g, 3, b"def")
    same(i.get(f), b"abcdef", "what was written by the other name")
    same(i.link(f, h, b"again"), EXIST, "a name that is there")
    same(i.link(f, h2, b"there"), XDEV, "a name in another shared folder")
    same(i.link(h, h, b"dir"), PERM, "a second name for a folder")
    same(i.remove(h, b"file"), 0, "removing the first")
    same((i.getattr(f)[0], i.getattr(g)[1].nlink, i.get(g)), (STALE, 1, b"abcdef"), "what is left")
    for n, t in ((b"l1", b"again"), (b"l2", b"../" * 100 + b"x"), (b"l3", b"/usr/people/guest"), (b"l4", b"no such\xe9 thing"), (b"l5", "\u65e5\u672c".encode()), (b"l6", b"x" * 1024),
                 (b"l7", b"\xff" * 1024), (b"l8", b"caf\xc3\xa9"), (b"l9", b"a:b\\c")):
        same(i.symlink(h, n, t), 0, "a symbolic link to %r", t[:30])
        e, l, a = i.lookup(h, n)
        need(not e and (a.type, a.perm, a.size, a.nlink) == (LNK, 0o777, len(t), 1), "%r: error %d", n, e)
        same(i.readlink(l), (0, t), "where it leads")
        same(i.symlink(h, n, b"x"), EXIST, "a link where there is one")
        same(i.create(h, n, mode=0o644)[0], EXIST, "a file where there is one")
        same((i.read(l, 0, 10)[0], i.write(l, 0, b"x")[0], i.setattr(l, size=0)[0]), (INVAL,) * 3, "a link as a file")
        same(i.setattr(l, mode=0o755)[0], 0, "chmod on a link")
        same(i.setattr(l, mtime=900000000)[0], 0, "setting a link's date")
        same(i.getattr(l)[1].mtime, 900000000, "a link's date")
    need({b"l%d" % k for k in range(1, 10)} <= i.names(h), "the links aren't listed")
    same(i.rpc(NFS, 2, SYMLINK, h + string(b"l0") + string(b"x" * 1025) + sattr())[12:], w(4), "a link's text of 1025 bytes")
    same(i.rename(h, b"l1", h, b"l2"), 0, "a link renamed over a link")
    same(i.readlink(i.walk(h, b"l2")), (0, b"again"), "where it leads")
    for n in i.names(h) - {b"again"}:
        same(i.remove(h, n), 0, "removing %r", n)
    same(os.listdir(d), ["again"], "what is left")
    # Windows' own
    os.makedirs(d + "\\real")
    new(d + "\\real\\x")
    _winapi.CreateJunction(d + "\\real", d + "\\junction")
    _winapi.CreateJunction(d, d + "\\real\\circle")
    same(i.names(h), {b"again", b"real"}, "a folder with a junction in it")
    same(i.lookup(h, b"junction")[0], NOENT, "the junction")
    same(i.create(h, b"junction", mode=0o644)[0], EXIST, "a file in its place")
    same((i.mkdir(h, b"junction")[0], i.rename(h, b"again", h, b"junction")), (EXIST, EXIST), "a folder in its place, and a file renamed to it")
    same(i.names(i.walk(h, b"real")), {b"x"}, "a folder with a circle in it")
    same(i.rmdir(h, b"real"), NOTEMPTY, "removing it")
    os.rmdir(d + "\\real\\circle")
    os.rmdir(d + "\\junction")
    try:
        os.symlink(d + "\\again", d + "\\winlink")
    except OSError:
        return "without Windows' own links to files: this user may not make one"
    os.symlink(d + "\\nothing", d + "\\dangling")
    os.symlink(d + "\\real", d + "\\dirlink", target_is_directory=True)
    same(i.names(h), {b"again", b"real", b"winlink"}, "a folder with Windows' links")
    same(i.get(i.walk(h, b"winlink")), b"abcdef", "what is in a file by such a link")
    same(i.remove(h, b"winlink"), 0, "removing the link")
    same(i.get(g), b"abcdef", "the file that it led to")


def t_rename(p):
    i = p.irix
    d, h = p.share()
    d2, h2 = p.share()
    f, a = i.put(h, b"a", b"aaa")
    g, a = i.put(h, b"b", b"bbb")
    ida = i.getattr(f)[1].id
    same(i.rename(h, b"a", h, b"c"), 0, "renaming a file")
    same((i.lookup(h, b"a")[0], i.lookup(h, b"c")[1], i.getattr(f)[1].id), (NOENT, f, ida), "its handle and its number")
    same(i.rename(h, b"c", h, b"b"), 0, "renaming it over another")
    same((i.get(f), i.getattr(g)[0], i.names(h)), (b"aaa", STALE, {b"b"}), "what is left")
    same(i.rename(h, b"b", h, b"b"), 0, "renaming it to itself")
    same(i.rename(h, b"no", h, b"b"), NOENT, "renaming nothing")
    e, s, a = i.mkdir(h, b"dir")
    e, t, a = i.mkdir(s, b"sub")
    x, a = i.put(t, b"x", b"deep")
    same(i.rename(h, b"dir", h, b"moved"), 0, "renaming a folder with files in it, one of them in use")
    same((i.get(x), i.walk(h, b"moved", b"sub", b"x")), (b"deep", x), "a file in it")
    same(i.rename(h, b"moved", t, b"in"), INVAL, "a folder into its own")
    same(i.rename(h, b"moved", s, b"in"), INVAL, "a folder into itself")
    same(i.rename(h, b"moved", h, b"b"), NOTDIR, "a folder over a file")
    same(i.rename(h, b"b", h, b"moved"), ISDIR, "a file over a folder")
    e, u, a = i.mkdir(h, b"empty")
    same(i.rename(h, b"empty", h, b"moved"), NOTEMPTY, "a folder over one with files in it")
    same(i.rename(h, b"moved", h, b"empty"), 0, "a folder over an empty one")
    same((i.get(x), i.getattr(u)[0], i.names(h)), (b"deep", STALE, {b"b", b"empty"}), "what is left")
    same(i.rename(h, b"b", t, b"b"), 0, "a file into a folder")
    same(i.get(i.walk(h, b"empty", b"sub", b"b")), b"aaa", "what is in it")
    same(i.rename(s, b"sub", h, b"up"), 0, "a folder out of one")
    same((i.get(x), i.lookup(t, b"..")[1]), (b"deep", h), "what is in it, and above it")
    same(i.rename(h, b"up", h2, b"over"), 0, "a folder into another shared one, on the same drive")
    same((i.get(x), i.names(h2), i.lookup(t, b"..")[1]), (b"deep", {b"over"}, h2), "what is in it, and above it")
    for n in (b".", b".."):
        same((i.rename(h, n, h, b"y"), i.rename(h, b"empty", h, n)), (INVAL, INVAL), "%r renamed", n)
    # read only, and in use
    f, a = i.put(h, b"ro1", b"1", 0o444)
    g, a = i.put(h, b"ro2", b"2", 0o444)
    i.read(f, 0, 1), i.read(g, 0, 1)
    same(i.rename(h, b"ro1", h, b"ro2"), 0, "a file that is read only over another")
    same((i.get(f), i.getattr(g)[0]), (b"1", STALE), "what is left")
    p.rest()
    with open(d + "\\ro2", "rb"):                                 # (Python's open doesn't let others rename it)
        same(i.rename(h, b"ro2", h, b"ro3"), ACCES, "a file that a program on Windows holds on to")
        same(i.remove(h, b"ro2"), ACCES, "removing it")
    same(i.get(f), b"1", "what is in it")
    same(i.rename(h, b"ro2", h, b"ro3"), 0, "when it has let it go")
    # a folder that a file is open in: Windows doesn't rename it then
    e, t, a = i.mkdir(h, b"busy")
    i.put(t, b"in", b"in it")
    p.rest()
    with open(d + "\\busy\\in", "rb"):
        began = time.perf_counter()
        same(i.rename(h, b"busy", h, b"free"), ACCES, "a folder that something is open in")
        need(time.perf_counter() - began < .6, "that took %.1f s", time.perf_counter() - began)

    # somebody has it only for a moment
    def held(name):
        there = open(d + name, "rb")
        threading.Timer(.06, there.close).start()
    held("\\busy\\in")
    same(i.rename(h, b"busy", h, b"free"), 0, "the same, when that is over in a moment")
    f = i.walk(h, b"free", b"in")
    held("\\free\\in")
    same((i.write(f, 0, b"on")[0], i.get(f)), (0, b"on it"), "a file that is written while a program on Windows reads it")
    p.rest()
    held("\\free\\in")
    same(i.rename(t, b"in", h, b"out"), 0, "... renamed")
    held("\\out")
    same((i.remove(h, b"out"), i.names(h) & {b"busy", b"free", b"out"}), (0, {b"free"}), "... and removed")


def t_remove(p):
    i = p.irix
    d, h = p.share()
    f, a = i.put(h, b"f", b"x", 0o444)
    same((i.rmdir(h, b"f"), i.remove(h, b"g"), i.rmdir(h, b"g")), (NOTDIR, NOENT, NOENT), "the wrong things removed")
    i.read(f, 0, 10)
    same(i.remove(h, b"f"), 0, "removing a file that is read only and in use")
    same((i.getattr(f)[0], i.read(f, 0, 1)[0], i.write(f, 0, b"x")[0], i.setattr(f, mode=0o644)[0]), (STALE,) * 4, "its handle")
    e, s, a = i.mkdir(h, b"s")
    same(i.mkdir(h, b"s")[0], EXIST, "a folder that is there")
    g, a = i.put(s, b"g", b"x")
    same((i.remove(h, b"s"), i.rmdir(h, b"s")), (ISDIR, NOTEMPTY), "a folder with a file in it")
    same(i.get(g), b"x", "the file")
    same((i.remove(s, b"g"), i.rmdir(h, b"s")), (0, 0), "the file, then the folder")
    same((i.getattr(s)[0], i.lookup(s, b"g")[0], i.create(s, b"g", mode=0o644)[0], i.readdir(s, 0)[0], i.mkdir(s, b"g")[0]), (STALE,) * 5, "the folder's handle")
    # numbers are used again, handles aren't
    old = []
    for _ in range(300):
        e, f, a = i.create(h, b"again", mode=0o644)
        old.append((f, a.id))
        same(i.remove(h, b"again"), 0, "removing it")
    handles, numbers = len({f for f, n in old}), len({n for f, n in old})
    need(handles == 300 and numbers < 10, "300 files had %d handles and %d numbers", handles, numbers)
    i.create(h, b"again", mode=0o644)
    need(all(i.getattr(x)[0] == STALE for x, n in old), "an old handle leads to a new file")


def t_big(p):
    i = p.irix
    d, h = p.share()
    n = 6000
    for k in range(n):
        os.close(os.open(d + "\\file %05d with a name" % k, os.O_CREAT | os.O_WRONLY))
    want = {b"file %05d with a name" % k for k in range(n)}
    t = time.perf_counter()
    need(i.names(h, IO_MAX) == want, "a folder of %d files isn't right", n)
    first = time.perf_counter() - t
    t = time.perf_counter()
    need(i.names(h, IO_MAX) == want, "the same again isn't right")
    again = time.perf_counter() - t
    need(i.names(h, 512) == want, "a folder of %d files, 512 bytes at a time, isn't right", n)
    # rm -r: each part is removed before the next is asked for, and other files come and go
    gone, extra = set(), [0]

    def each(some):
        for x in some:
            if x in want:
                same(i.remove(h, x), 0, "removing %r", x)
                gone.add(x)
        for _ in range(3):
            new(d + "\\extra %d" % extra[0])
            extra[0] += 1
    i.ls(h, IO_MAX, each)
    same(len(want - gone), 0, "files that a listing left out while others were removed")
    for x in i.names(h):
        same(i.remove(h, x), 0, "removing %r", x)
    same(os.listdir(d), [], "what is left")
    # many listings at once, each gone on with after its turn
    subs = []
    for k in range(20):
        e, s, a = i.mkdir(h, b"s%d" % k)
        for m in range(60):
            i.create(s, b"a name that is long enough for a few parts, %d in %d" % (m, k), mode=0o644)
        subs.append([s, 0, set()])
    left = list(subs)
    while left:
        x = random.choice(left)
        e, some, end = i.readdir(x[0], x[1], 512)
        need(not e and not x[2] & {m[1] for m in some}, "a listing among others: error %d", e)
        x[2] |= {m[1] for m in some}
        x[1] = some[-1][2] if some else x[1]
        if end:
            left.remove(x)
    need(all(len(x[2]) == 62 for x in subs), "listings that took turns aren't complete")
    return "%d files listed in %.0f ms, then in %.0f ms" % (n, first * 1e3, again * 1e3)


def t_readonly(p):
    i = p.irix
    d, h = p.share(ro=1)
    new(d + "\\f", b"abc")
    os.makedirs(d + "\\s")
    e, f, a = i.lookup(h, b"f")
    e, s, b = i.lookup(h, b"s")
    same((oct(a.perm), oct(b.perm)), (oct(0o444), oct(0o555)), "the permissions")
    same(i.get(f), b"abc", "what is in it")
    for e in (i.create(h, b"x", mode=0o644)[0], i.create(h, b"f", size=0)[0], i.mkdir(h, b"x")[0], i.remove(h, b"f"), i.rmdir(h, b"s"), i.rename(h, b"f", h, b"g"), i.rename(h, b"f", s, b"g"),
              i.link(f, h, b"g"), i.symlink(h, b"x", b"y"), i.write(f, 0, b"x")[0], i.setattr(f, size=0)[0], i.setattr(f, mode=0o777)[0], i.setattr(s, mtime=5)[0]):
        same(e, ROFS, "a change in a folder that may only be read")
    d2, h2 = p.share()
    i.put(h2, b"f", b"x")
    same((i.link(f, h2, b"g"), i.rename(h, b"f", h2, b"g"), i.rename(h2, b"f", h, b"g")), (XDEV, ROFS, ROFS), "a way around that")
    same(sorted(os.listdir(d)), ["f", "s"], "what is there")
    same(open(d + "\\f", "rb").read(), b"abc", "what is in the file")


def t_windows(p):
    """what programs on Windows do in the meantime"""
    i = p.irix
    d, h = p.share()
    path = d + "\\f"
    f, a = i.put(h, b"f", b"first")
    with open(path, "ab") as x:
        x.write(b", then more")
    same((i.getattr(f)[1].size, i.get(f)), (16, b"first, then more"), "a file that Windows wrote to")
    # an editor that writes a new file and puts it in the old one's place
    new(d + "\\new", b"new")
    i.read(f, 0, 5)
    p.rest()
    os.replace(d + "\\new", path)
    same(i.getattr(f)[1].size, 3, "a file that was replaced")
    same(i.get(f), b"new", "what is in it")
    i.read(f, 0, 3)
    os.remove(path)
    same(i.lookup(h, b"f")[0], NOENT, "a file that was deleted")
    same(i.getattr(f)[0], STALE, "its handle")
    f, a = i.put(h, b"f", b"again")
    i.read(f, 0, 3)
    os.rename(path, d + "\\g")
    same((i.getattr(f)[0], i.names(h)), (STALE, {b"g"}), "a file that was renamed")
    os.rename(d + "\\g", path)
    f = i.walk(h, b"f")
    os.remove(path)
    os.makedirs(path)
    same((i.getattr(f)[0], i.lookup(h, b"f")[2].type), (STALE, DIR), "a file that has become a folder")
    os.rmdir(path)
    # in use by a program that shares it with nobody
    i.put(h, b"f", b"mine")
    f = i.walk(h, b"f")
    i.getattr(f)
    k = k32.CreateFileW(path, 0xc0000000, 0, None, 3, 0, None)
    need(k != P(-1).value, "this test can't open its file")
    same((i.read(f, 0, 5)[0], i.write(f, 0, b"x")[0], i.remove(h, b"f")), (ACCES,) * 3, "a file that a program has for itself")
    same(i.getattr(f)[1].size, 4, "its size")
    need(b"f" in i.names(h), "it isn't listed")
    k32.CloseHandle(k)
    same(i.get(f), b"mine", "when it is free again")
    # a file that B2R has open just now can be renamed and deleted, but not replaced
    new(d + "\\new", b"new")
    i.read(f, 0, 4)
    try:
        os.replace(d + "\\new", path)
        need(False, "a file in use was replaced: then it needn't be closed so soon")
    except PermissionError:
        pass
    os.replace(path, d + "\\h")
    os.remove(d + "\\h")
    # the whole folder goes away, and comes back
    e, s, a = i.mkdir(h, b"sub")
    x, a = i.put(s, b"x", b"x")
    i.getattr(x)
    shutil.rmtree(d)
    same((i.getattr(x)[0], i.getattr(s)[0]), (STALE, STALE), "files of a shared folder that is gone")
    same((i.getattr(h)[0], i.readdir(h, 0)[0], i.lookup(h, b"x")[0], i.create(h, b"x", mode=0o644)[0]), (IO,) * 4, "a shared folder that is gone")
    os.makedirs(d)
    same((i.getattr(h)[0], i.names(h), i.create(h, b"x", mode=0o644)[0]), (0, set(), 0), "a shared folder that is there again")


def drop_new():
    """a drop's number and name"""
    b = ctypes.create_string_buffer(256)
    n = lib.drop_new(b)
    need(n, "no memory for a drop")
    return n, b.value


def drop_add(n, path):
    """the error, or the name that something dropped has got"""
    b = ctypes.create_string_buffer(256)
    return lib.drop_add(n, path, b) or b.value


def picture(top):
    """all that Windows knows of the files in a folder, also when anything about one was last changed"""
    out = {}
    for base, ds, fs in os.walk(long(top)):
        for n in ds + fs:
            f, b = os.path.join(base, n), ctypes.create_string_buffer(40)
            h = k32.CreateFileW(f, 0x80, 7, None, 3, 0x02200000, None)
            need(h != P(-1).value and k32.GetFileInformationByHandleEx(h, 0, b, 40), "this test can't look at %s", f)
            k32.CloseHandle(h)
            small = n in fs and os.path.getsize(f) < 1 << 20
            out[f] = b.raw[:8], b.raw[16:36], open(f, "rb").read() if small else os.lstat(f).st_size
    return out


def t_drops(p):
    """what was dropped on the window, in a folder of its own: IRIX takes it out of there, and Windows hears nothing of that"""
    i = p.irix
    top = os.path.join(p.top, "dropped")
    for x in ("tree\\sub\\deep", "tree\\none", "again\\more", "elsewhere"):
        os.makedirs(os.path.join(top, x))
    files = {"plain.txt": b"the first", "two words.txt": b"", "run.sh": b"#!/bin/sh\n", "ro.txt": b"read only", "\u20ac 5.txt": b"euro", "again\\plain.txt": b"the second",
             "again\\more\\plain.txt": b"the third", "tree\\top": random.randbytes(50000), "tree\\sub\\a": b"a", "tree\\sub\\b": b"b" * 9000, "tree\\sub\\run": b"#!/x",
             "tree\\sub\\deep\\c": b"c", "tree\\\u65e5\u672c": b"wide", "elsewhere\\other": random.randbytes(70000), "locked": b"x", "lost": b"x",
             "long": random.randbytes(70000), "longer": random.randbytes(90000)}
    for n, data in files.items():
        new(os.path.join(top, n), data)
    os.chmod(os.path.join(top, "ro.txt"), stat.S_IREAD)
    large(os.path.join(top, "large"), 1 << 31)
    _winapi.CreateJunction(os.path.join(top, "elsewhere"), os.path.join(top, "tree", "way out"))
    _winapi.CreateJunction(os.path.join(top, "elsewhere"), os.path.join(top, "way"))
    then = 883612800.5                                            # 1998
    dated(os.path.join(top, "tree"), then), dated(os.path.join(top, "plain.txt"), then)
    before = picture(top)
    ours, sh = p.share()
    own, a = i.put(sh, b"own", b"IRIX's")

    n, name = drop_new()
    need(name[:5] == b".drop" and int(name[5:]) > 0, "a drop's folder is called %r", name)
    need(name not in i.names(p.root), "a drop with nothing in it is listed")
    there = {}
    for w, want in (("plain.txt", b"plain.txt"), ("two words.txt", b"two words.txt"), ("run.sh", b"run.sh"), ("ro.txt", b"ro.txt"), ("\u20ac 5.txt", b"_ 5.txt"), ("tree\\", b"tree"),
                    ("again\\plain.txt", b"plain~1.txt"), ("again\\more\\plain.txt", b"plain~2.txt"), ("way", b"way"), ("lost", b"lost"), ("long", b"long"), ("longer", b"longer")):
        same(drop_add(n, os.path.join(top, w)), want, "the name of %r", w)
        there[want] = w.strip("\\")
    same(drop_add(n, os.path.join(top, "nothing")), 2, "a file that isn't there")
    same(drop_add(n, os.path.join(top, "no", "thing")), 3, "... nor where it is")
    same(drop_add(n, os.path.join(top, "large")), BIG, "a file of 2 GB")
    k = k32.CreateFileW(os.path.join(top, "locked"), 0x80000000, 0, None, 3, 0, None)
    same(drop_add(n, os.path.join(top, "locked")), 32, "a file that another program has for itself")
    k32.CloseHandle(k)
    same(lib.stage_seen(n), 0, "how many IRIX has found, before it looks")

    # what IRIX finds
    e, h, a = i.lookup(p.root, name)
    need(not e and (a.type, a.perm) == (DIR, 0o777), "the drop's folder: error %d", e)
    need(abs(a.mtime - i.time()) < 60, "the date of the drop's folder: %+.1f s", a.mtime - i.time())
    same(i.lookup(h, b"..")[1], p.root, "what is above it")
    ids = i.ls(h)
    same(set(ids), set(there) | {b".", b".."}, "what is in it")
    same((ids[b"."], ids[b".."], i.ls(p.root)[name]), (a.id, 1, a.id), "its number")
    same(i.mount(b"/" + name), (0, h), "mounting it alone")
    same(i.lookup(h, b"PLAIN.TXT")[0], NOENT, "another spelling")
    got, used = {}, 0
    for k, (x, w) in enumerate(sorted(there.items())):
        same((lib.stage_seen(n), lib.drop_used(n)), (k, used), "how many IRIX has found, and used")
        e, got[x], a = i.lookup(h, x)
        need(not e and a.id == ids[x], "%r: error %d", x, e)
        same((a.type, oct(a.perm)), (DIR, "0o755") if w in ("tree", "way") else (REG, {"run.sh": "0o755", "ro.txt": "0o444"}.get(w, "0o644")), "%r", x)
        need(abs(a.mtime - (then if w in ("tree", "plain.txt") else i.time())) < 60, "the date of %r: %r", x, a.mtime)
        if a.type == REG:
            if w == "longer":                                     # its start is read to see what kind of file it is
                i.read(got[x], 0x10000 - 1, 8192)
                same(lib.drop_used(n), used, "how many it has used, with the start of %r read", x)
            same(i.get(got[x]), files[w], "what is in %r", x)
            used += len(files[w]) > 0x10000
    i.lookup(h, b"plain.txt")
    same((lib.stage_seen(n), lib.drop_used(n)), (len(there), used), "how many IRIX has found, one of them twice")
    tree = got[b"tree"]
    same(i.names(tree), {b"top", b"sub", b"none", "\u65e5\u672c".encode()}, "what is in a dropped folder")
    same(i.names(got[b"way"]), {b"other"}, "what is in a folder that a link leads to")
    same(lib.drop_used(n), used, "what it has used, after it has looked at names")
    i.get(i.walk(got[b"way"], b"other"))
    same(lib.drop_used(n), used + 1, "... after it has read a file in a folder")
    same((i.rmdir(tree, b"none"), lib.drop_used(n)), (0, used + 2), "... and has taken a folder out of another")
    sub = i.walk(tree, b"sub")
    fa, deep = i.walk(sub, b"a"), i.walk(sub, b"deep")
    same([oct(i.getattr(x)[1].perm) for x in (sub, fa, i.walk(sub, b"run"))], ["0o755", "0o644", "0o755"], "the permissions in it")
    e, s = i.statfs(h)
    need(not e and i.statfs(tree)[1][2] > 0, "the room on the disk")

    # all that it can't do
    f = got[b"plain.txt"]
    for x in (h, f, tree, sub, fa):
        for what in (dict(mode=0o600), dict(size=0), dict(mtime=5.0), dict(mode=0o755, uid=3)):
            same(i.setattr(x, **what)[0], ROFS, "setting %r", what)
    for x in (f, fa):
        same(i.write(x, 0, b"spoilt")[0], ROFS, "writing")
    for x, y in ((h, b"plain.txt"), (tree, b"top"), (sub, b"a")):
        for e in (i.create(x, b"new", mode=0o644)[0], i.create(x, y, mode=0o644, size=0)[0], i.mkdir(x, b"new")[0], i.symlink(x, b"new", b"a"), i.rename(x, y, x, b"other"),
                  i.rename(sh, b"own", x, b"own"), i.rename(sh, b"own", x, y), i.rename(x, y, x, b".nfs")):
            same(e, ROFS, "a change in there")
        for e in (i.rename(x, y, sh, b"x"), i.rename(x, y, sh, b".nfs123"), i.link(own, x, b"x"), i.link(i.walk(x, y), sh, b"x")):
            same(e, XDEV, "from there to a shared folder, or the other way")
    same(i.link(f, h, b"x"), XDEV, "another name for what was dropped")
    same(i.link(fa, sub, b"x"), ROFS, "another name for a file in a dropped folder")
    same(i.names(sh), {b"own"}, "the shared folder")
    need(picture(top) == before, "a file on Windows isn't what it was")

    # what it takes out
    same(lib.drop_taken(n), 0, "how many it has taken out, before it has")
    same((i.remove(h, b"tree"), i.remove(sub, b"deep")), (ISDIR, ISDIR), "removing a folder as a file")
    same((i.rmdir(h, b"run.sh"), i.rmdir(sub, b"a")), (NOTDIR, NOTDIR), "removing a file as a folder")
    same((i.rmdir(h, b"tree"), i.rmdir(tree, b"sub"), i.rmdir(h, b"way")), (NOTEMPTY,) * 3, "removing a folder with something in it")
    same((i.remove(h, b"."), i.rmdir(h, b".."), i.remove(h, b"nothing")), (INVAL, INVAL, NOENT), "removing what can't be")
    for x, y in ((h, b"plain.txt"), (sub, b"a")):
        t0, fh = i.getattr(x)[1].mtime, i.walk(x, y)
        data = i.get(fh)
        time.sleep(.02)
        same(i.remove(x, y), 0, "removing %r", y)
        need(i.getattr(x)[1].mtime > t0, "the folder's date stays")
        same((i.lookup(x, y)[0], i.remove(x, y)), (NOENT, NOENT), "it is gone")
        same(lib.drop_taken(n), 1, "how many it has taken out (not what is in a folder)")
        need(y not in i.names(x), "it is still listed")
        same((i.getattr(fh)[0], i.get(fh)), (0, data), "who has it open still reads it")
    same(i.rename(sub, b"b", sub, b".nfs8A1"), 0, "a file that is to go while it is open")
    same((i.lookup(sub, b"b")[0], i.lookup(sub, b".nfs8A1")[0], i.remove(sub, b".nfs8A1")), (NOENT,) * 3, "that one")
    same(i.rename(sub, b"deep", sub, b".nfs8A2"), ISDIR, "... a folder")

    def remove_all(d, skip=()):
        """as rm -r does: a piece of the listing, what is in that, the next piece"""
        for x in sorted(i.names(d, 512) - set(skip)):
            e, fh, a = i.lookup(d, x)
            need(not e, "%r: error %d", x, e)
            if a.type == DIR:
                remove_all(fh)
                same(i.rmdir(d, x), 0, "removing the folder %r", x)
                same(i.lookup(d, x)[0], NOENT, "that folder")
            else:
                same(i.remove(d, x), 0, "removing %r", x)
    remove_all(h, {b"lost"})
    need(picture(top) == before, "a file on Windows isn't what it was")
    same((i.names(h), lib.drop_taken(n)), ({b"lost"}, len(there) - 1), "what is left in it, and how many it has taken out")
    need(name in i.names(p.root), "the folder isn't listed, with a file in it")
    fh = got[b"lost"]
    os.remove(os.path.join(top, "lost"))
    same((i.lookup(h, b"lost")[0], i.getattr(fh)[0], i.read(fh, 0, 5)[0], i.names(h)), (NOENT, STALE, STALE, set()), "a file that is gone on Windows")
    need(name not in i.names(p.root) and not i.getattr(h)[0] and not i.lookup(p.root, name)[0], "the folder with nothing in it")
    del before[long(os.path.join(top, "lost"))]

    # a folder that goes on Windows; a file that a new one takes the place of
    n, name2 = drop_new()
    need(int(name2[5:]) == int(name[5:]) + 1, "the next one is called %r", name2)
    os.makedirs(os.path.join(p.top, "short", "lived"))
    new(os.path.join(p.top, "short", "lived", "f"), b"f")
    new(os.path.join(p.top, "short", "text"), b"old")
    same((drop_add(n, os.path.join(p.top, "short", "lived")), drop_add(n, os.path.join(p.top, "short", "text"))), (b"lived", b"text"), "two more")
    h = i.walk(p.root, name2)
    x, t = i.walk(h, b"lived"), i.walk(h, b"text")
    f = i.walk(x, b"f")
    same(i.get(t), b"old", "a file")
    new(os.path.join(p.top, "short", "t"), b"a new one")
    p.rest()
    os.replace(os.path.join(p.top, "short", "t"), os.path.join(p.top, "short", "text"))
    same((i.getattr(t)[1].size, i.get(t)), (9, b"a new one"), "another file in its place")
    shutil.rmtree(os.path.join(p.top, "short"))
    same((i.getattr(f)[0], i.readdir(x, 0)[0], i.getattr(x)[0], i.lookup(h, b"lived")[0], i.lookup(h, b"text")[0]), (STALE, STALE, STALE, NOENT, NOENT), "what is gone on Windows")

    # names that a shared folder has, and a drop
    a, x = p.share(".drop%d" % (int(name2[5:]) + 1))
    n, name3 = drop_new()
    same(int(name3[5:]), int(name2[5:]) + 2, "a drop after a shared folder that has its name")
    p.share(name3.decode())
    need(name3 + b"~1" in i.names(p.root), "a shared folder that has a drop's name")
    # a whole drive
    drive = os.path.splitdrive(p.top)[0]
    same((drop_add(n, drive + "\\"), drop_add(n, drive + "\\")), (drive[:1].encode(), drive[:1].encode() + b"~1"), "a drive")
    h = i.walk(p.root, name3, drive[:1].encode())
    need(len(i.names(h)) > 3 and i.statfs(h)[1][2] > 0, "what is on it")
    need(picture(top) == before, "a file on Windows isn't what it was")

    # thousands of them
    many = os.path.join(p.top, "many")
    os.makedirs(many)
    for k in range(4000):
        new(os.path.join(many, "file %d" % k), b"%d" % k)
    n, name = drop_new()
    t0 = time.time()
    for k in range(4000):
        same(drop_add(n, os.path.join(many, "file %d" % k)), b"file %d" % k, "one of many")
    h, t1 = i.walk(p.root, name), time.time()
    same(len(i.names(h)), 4000, "how many are listed")
    for k in range(4000):
        same(i.lookup(h, b"file %d" % k)[0], 0, "one of many")
    return "4000 files dropped in %.1f s, found in %.1f s" % (t1 - t0, time.time() - t1)


def t_drives(p):
    """what is on another drive, and what was dropped, is on another file system in IRIX: so its desktop copies a file there, and renames it only within one"""
    i = p.irix
    same(i.getattr(p.root)[1].fsid, TOP, "/host's file system")
    n = U()
    need(k32.GetVolumeInformationW(os.path.splitdrive(p.top)[0] + "\\", None, 0, ctypes.byref(n), None, None, None, 0) and n.value, "this test can't ask for the drive's number")
    got = []
    for v in (0, 0, 0x1234abcd, 5, 0x1234abcd, NOT, NOT):         # (0: Windows says which; NOT: the drive has none)
        volume.value = v
        d, h = p.share()
        volume.value = 0
        same({i.getattr(h)[1].fsid, i.mkdir(h, b"in")[2].fsid, i.put(h, b"x", b"x")[1].fsid, i.getattr(i.walk(h, b"in"))[1].fsid}, {i.disks[h]}, "the file system of all that is in a folder")
        got.append(i.disks[h])
    same(got[:5], [n.value, n.value, 0x1234abcd, 5, 0x1234abcd], "the folders' drives")
    same(len({TOP, DROPPED, *got}), 7, "how many file systems there are")
    top = os.path.join(p.top, "drop it")
    os.makedirs(top + "\\tree\\in")
    new(top + "\\f"), new(top + "\\tree\\in\\g")
    n, name = drop_new()
    drop_add(n, top + "\\f"), drop_add(n, top + "\\tree")
    e, h, a = i.lookup(p.root, name)
    t = i.walk(h, b"tree", b"in")
    same({i.getattr(x)[1].fsid for x in (h, i.walk(h, b"f"), i.walk(h, b"tree"), t, i.walk(t, b"g"))}, {DROPPED}, "the file system of what was dropped")


def t_idle(p):
    """files are closed when nobody has used them for a while"""
    i = p.irix
    d, h = p.share()
    i.put(h, b"f", b"x")
    took = p.rest()
    need(.03 < took < .5, "a file was closed after %.3f s", took)
    k = k32.CreateFileW(d + "\\f", 0xc0000000, 0, None, 3, 0, None)
    need(k != P(-1).value, "it is still open")
    k32.CloseHandle(k)
    # more than it keeps open
    fs = [i.put(h, b"n%d" % k, b"%d" % k)[0] for k in range(100)]
    for k in random.sample(range(100), 100) * 2:
        same(i.read(fs[k], 0, 10)[1], b"%d" % k, "one of a hundred files")


def t_ahead(p):
    """files opened ahead of their turn, as if Windows took long for each: what IRIX is told stays the same, and nothing stays open"""
    i, slow = p.irix, U.in_dll(lib, "g_slow")
    was, slow.value = slow.value, 0
    try:
        d, h = p.share()
        script, want = b"#!/bin/sh\n", {}
        for a in range(20):
            os.mkdir(d + "\\d%d" % a)
            for b in range(random.choice((0, 1, 5, 60, 200))):
                x = random.random() < .3
                new(d + "\\d%d\\f%d" % (a, b), (script if x else b"text\n") + b"%d %d" % (a, b))
                want["d%d/f%d" % (a, b)] = 0o777 if x else 0o666
        deep = h                                                      # (too long a path to be one of those)
        for a in range(5):
            deep = i.mkdir(deep, b"long" * 40)[1]
        i.put(deep, b"script", script), i.put(deep, b"text", b"text")
        want.update({"/".join(["long" * 40] * 5 + [n]): m for n, m in (("script", 0o777), ("text", 0o666))})
        p.drop()                                                      # what was known of those two goes with it
        same(lib.share_add(d, 0), 0, "sharing it again")
        h = i.walk(p.root, list(shared().values())[-1])
        for a in range(20):                                           # renamed while files in it are opened
            g = i.lookup(h, b"d%d" % a)[1]
            for n in sorted(i.names(g))[:1]:
                i.lookup(g, n)
            same((i.rename(h, b"d%d" % a, h, b"r"), i.rename(h, b"r", h, b"d%d" % a)), (0, 0), "a folder that is looked through, renamed and back")
        stop, trouble = threading.Event(), []

        def windows():                                                # meanwhile, a program on Windows
            n = 0
            while not stop.is_set():
                name = d + "\\d%d\\w%d" % (n % 20, n % 7)
                for f in (lambda: new(name + "t", b"#!new"), lambda: os.replace(name + "t", name), lambda: os.remove(name)):
                    for k in range(200):                              # (it has to be let in, sooner or later)
                        try:
                            f()
                            break
                        except PermissionError:
                            time.sleep(.005)
                    else:
                        trouble.append(name)
                n += 1

        t = threading.Thread(target=windows)
        t.start()
        try:
            for again in range(3):
                seen = {}

                def walk(f, path):
                    for n in i.names(f):
                        e, g, a = i.lookup(f, n)
                        n = path + n.decode()
                        if e:
                            need("/w" in n, "%s: error %d", n, e)     # (those come and go)
                        elif a.type == DIR:
                            walk(g, n + "/")
                        elif "/w" not in n:
                            seen[n] = a.perm
                walk(h, "")
                need(seen == want, "walk %d: %d files, not %d, or other permissions", again, len(seen), len(want))
        finally:
            stop.set()
            t.join()
        need(not trouble, "Windows never got to %r", trouble[:3])
        p.rest()
        for n in want:                                                # nobody has them any more
            k = k32.CreateFileW("\\\\?\\" + os.path.join(d, n.replace("/", "\\")), 0xc0000000, 0, None, 3, 0, None)
            need(k != P(-1).value, "%s is still open", n)
            k32.CloseHandle(k)
        h = i.lookup(h, b"long" * 40)[1]                              # (Python's rmtree can't)
        for f in [h] + [h := i.lookup(h, b"long" * 40)[1] for a in range(4)]:
            pass
        i.remove(f, b"script"), i.remove(f, b"text")
        for a in range(4, -1, -1):
            f = i.walk(p.root, *([list(shared().values())[-1]] + [b"long" * 40] * a))
            same(i.rmdir(f, b"long" * 40), 0, "removing the deep folders")
        return "%d files" % len(want)
    finally:
        slow.value = was


# ── at random, against a file system in Python ──────────────────────────────────────────────────

class File:
    def __init__(self, mode):
        self.data, self.links = bytearray(), 0
        self.ro = not mode & 0o200
        self.x = True if mode & 0o100 else None                   # (None: nobody has said)

    def perm(self):
        x = looks_exec(bytes(self.data[:20])) if self.x is None else self.x
        return (0o444 if self.ro else 0o666) | (0o111 if x else 0)


class Dir:
    def __init__(self):
        self.items = {}


class Link:
    def __init__(self, target):
        self.target = target


class Entry:
    """a name: which folder it is in, what it is of, and IRIX's handle and number for it"""

    def __init__(self, up, name, what, fh, number):
        self.up, self.name, self.what, self.fh, self.id = up, name, what, fh, number
        if isinstance(what, File):
            what.links += 1


WORDS = (b"a", b"A", b"b.txt", b"B.TXT", b"B.txt", b"makefile", b"Makefile", b"x:y", b"X:Y", b"q?", b"t.", b"T.", b"nul", b"NUL", b"con.c", b"sp ", b"SP ", b"\xe9", b"\xc9",
         "\u65e5\u672c".encode(), b"l" * 200, b"L" * 200, b".hidden", b"z", b"b.txt~", b"t")


class Tree:
    """what there should be"""

    def __init__(self, p):
        self.i = p.irix
        self.tops = [p.share() for _ in range(2)]
        self.entries = [Entry(None, b"", Dir(), h, self.i.getattr(h)[1].id) for d, h in self.tops]
        self.dead = []

    def add(self, d, name, what, fh, a):
        e = d.what.items[name] = Entry(d, name, what, fh, a.id)
        self.entries.append(e)
        self.check(e, a)

    def gone(self, e):
        self.entries.remove(e)
        self.dead.append(e.fh)
        if isinstance(e.what, File):
            e.what.links -= 1

    def check(self, e, a):
        x = e.what
        same(a.id, e.id, "the number of %r", e.name)
        if isinstance(x, Dir):
            same((a.type, a.perm, a.nlink), (DIR, 0o777, 1), "the folder %r", e.name)
        elif isinstance(x, Link):
            same((a.type, a.size), (LNK, len(x.target)), "the link %r", e.name)
        else:
            same((a.type, a.size, oct(a.perm), a.nlink), (REG, len(x.data), oct(x.perm()), x.links), "the file %r", e.name)

    def check_all(self):
        i, seen = self.i, set()
        for e in self.entries:
            er, a = i.getattr(e.fh)
            need(not er, "%r: error %d", e.name, er)
            self.check(e, a)
            need(a.id not in seen, "two files with the number %d", a.id)
            seen.add(a.id)
            if isinstance(e.what, Dir):
                want = {n: x.id for n, x in e.what.items.items()}
                want[b"."], want[b".."] = e.id, e.up.id if e.up else 1
                same(i.ls(e.fh), want, "what is in %r", e.name)
            elif isinstance(e.what, Link):
                same(i.readlink(e.fh), (0, e.what.target), "where %r leads", e.name)
            else:
                need(i.get(e.fh) == e.what.data, "what is in %r isn't right", e.name)
        for fh in random.sample(self.dead, min(len(self.dead), 200)):
            same(i.getattr(fh)[0], STALE, "a handle of a file that is gone")
        on = sum(len(ds) + len(fs) for d, h in self.tops for b, ds, fs in os.walk(long(d)))
        same(on, len(self.entries) - 2, "how many files Windows has")

    def step(self, what):
        i = self.i
        files = [e for e in self.entries if isinstance(e.what, File)]
        dirs = [e for e in self.entries if isinstance(e.what, Dir)]
        if what in ("write", "read", "chmod", "size"):
            if files:
                e = random.choice(files)
                try:
                    getattr(self, what)(e, e.what)
                except Bad as x:
                    raise Bad("%s of %r in %r: %s" % (what, e.name, e.up.name, x))
            return
        d = random.choice(dirs)
        name = random.choice(WORDS) if random.random() < .5 or not d.what.items else random.choice(list(d.what.items))
        try:
            getattr(self, what)(d, name, d.what.items.get(name), dirs)
        except Bad as x:
            raise Bad("%s of %r in %r: %s" % (what, name, d.name, x))

    def create(self, d, name, there, dirs):
        mode, n = random.choice((0o644, 0o755, 0o444, 0o600)), random.choice((0, NOT, NOT, 3000))
        e, fh, a = self.i.create(d.fh, name, mode=mode, size=n)
        if not there:
            same(e, 0, "the error")
            f = File(mode)
            f.data = bytearray(0 if n == NOT else n)
            return self.add(d, name, f, fh, a)
        same(e, ISDIR if isinstance(there.what, Dir) else EXIST if isinstance(there.what, Link) else 0, "it is there: the error")
        if not e:
            if n != NOT:
                there.what.data = sized(there.what.data, n)
            same(fh, there.fh, "its handle")
            self.check(there, a)

    def mkdir(self, d, name, there, dirs):
        e, fh, a = self.i.mkdir(d.fh, name, mode=0o755)
        same(e, EXIST if there else 0, "the error")
        if not e:
            self.add(d, name, Dir(), fh, a)

    def remove(self, d, name, there, dirs):
        e = self.i.remove(d.fh, name)
        same(e, NOENT if not there else ISDIR if isinstance(there.what, Dir) else 0, "the error")
        if not e:
            del d.what.items[name]
            self.gone(there)

    def rmdir(self, d, name, there, dirs):
        e = self.i.rmdir(d.fh, name)
        same(e, NOENT if not there else NOTDIR if not isinstance(there.what, Dir) else NOTEMPTY if there.what.items else 0, "the error")
        if not e:
            del d.what.items[name]
            self.gone(there)

    def rename(self, d, name, there, dirs):
        d2 = random.choice(dirs)
        name2 = random.choice(WORDS) if random.random() < .6 or not d2.what.items else random.choice(list(d2.what.items))
        old = d2.what.items.get(name2)
        e = self.i.rename(d.fh, name, d2.fh, name2)
        isdir, olddir = (x and isinstance(x.what, Dir) for x in (there, old))
        within, up = False, d2
        while up:
            within |= up is there
            up = up.up
        want = (NOENT if not there else 0 if old is there else NOTDIR if old and isdir and not olddir else ISDIR if olddir and not isdir
                else INVAL if within else NOTEMPTY if olddir and old.what.items else 0)
        same(e, want, "to %r in %r: the error", name2, d2.name)
        if not e and old is not there:
            if old:
                self.gone(old)
            del d.what.items[name]
            d2.what.items[name2] = there
            there.name, there.up = name2, d2

    def link(self, d, name, there, dirs):
        f = random.choice(self.entries)
        top = lambda x: top(x.up) if x.up else x
        e = self.i.link(f.fh, d.fh, name)
        same(e, PERM if not isinstance(f.what, File) else XDEV if top(f) is not top(d) else EXIST if there else 0, "to %r: the error", f.name)
        if not e:
            e, fh, a = self.i.lookup(d.fh, name)
            same(e, 0, "looking it up")
            self.add(d, name, f.what, fh, a)

    def symlink(self, d, name, there, dirs):
        t = random.choice((b"..", b"/usr/bin/X11", b"a" * random.randrange(1, 300), b"\xe9\xe8", "\u65e5".encode()))
        e = self.i.symlink(d.fh, name, t)
        same(e, EXIST if there else 0, "the error")
        if not e:
            e, fh, a = self.i.lookup(d.fh, name)
            same(e, 0, "looking it up")
            self.add(d, name, Link(t), fh, a)

    def lookup(self, d, name, there, dirs):
        e, fh, a = self.i.lookup(d.fh, name)
        same(e, 0 if there else NOENT, "the error")
        if not e:
            same(fh, there.fh, "its handle")
            self.check(there, a)

    def write(self, f, x):
        at = random.choice((0, 0, len(x.data), random.randrange(30000)))
        b = random.choice((b"#!/bin/sh\n" + b"x" * 40, random.randbytes(random.randrange(1, IO_MAX + 1)), b"text " * 20))
        e, a = self.i.write(f.fh, at, b)
        same(e, 0, "the error")
        x.data += bytes(max(0, at + len(b) - len(x.data)))
        x.data[at:at + len(b)] = b
        self.check(f, a)

    def read(self, f, x):
        at, n = random.randrange(len(x.data) + 100), random.randrange(IO_MAX + 1)
        e, b, a = self.i.read(f.fh, at, n)
        same(e, 0, "the error")
        need(b == x.data[at:at + n], "%d bytes at %d aren't right", n, at)
        self.check(f, a)

    def chmod(self, f, x):
        mode = random.choice((0o644, 0o755, 0o444, 0o555, 0o600))
        e, a = self.i.setattr(f.fh, mode=mode)
        same(e, 0, "the error")
        if bool(mode & 0o100) != bool(x.perm() & 0o111):
            x.x = bool(mode & 0o100)
        x.ro = not mode & 0o200
        self.check(f, a)

    def size(self, f, x):
        n = random.choice((0, random.randrange(20000)))
        e, a = self.i.setattr(f.fh, size=n)
        same(e, 0, "the error")
        x.data = sized(x.data, n)
        self.check(f, a)


def t_other(p):
    """a drive that isn't NTFS (a USB stick's exFAT, a network's): files are removed and renamed the older way there"""
    other = U.in_dll(lib, "g_other")
    other.value = 1
    try:
        for t in t_rename, t_remove, t_windows, t_ahead:
            t(p)
            p.drop()
    finally:
        other.value = 0


def t_random(p):
    steps, tree = 12000, Tree(p)
    for step in range(steps):
        try:
            tree.step(random.choices(("create", "mkdir", "remove", "rmdir", "rename", "link", "symlink", "write", "read", "chmod", "size", "lookup"),
                                     (14, 5, 9, 5, 12, 4, 3, 16, 12, 5, 4, 8))[0])
            if step % 500 == 499 or step == steps - 1:
                tree.check_all()
        except Bad as x:
            raise Bad("step %d: %s" % (step, x))
        if step % 997 == 0:
            lib.share_enter(), lib.share_idle(), lib.share_leave()
    return "%d steps, %d files at the end, %d gone" % (steps, len(tree.entries), len(tree.dead))


def t_spoilt(p):
    """questions with something wrong in them"""
    i = p.irix
    outside = os.path.join(p.top, "outside")
    os.makedirs(outside)
    for k in range(20):
        new(outside + "\\%d" % k, b"%d" % k)
    before = set(os.listdir(p.top))
    d, h = p.share()
    e, s, a = i.mkdir(h, b"sub")
    f, a = i.put(h, b"file", b"abc" * 5000)
    i.put(s, b"x", b"abc")
    i.symlink(h, b"link", b"file")
    l = i.walk(h, b"link")
    # and what was dropped, of which nothing may change whatever is asked
    given = os.path.join(p.top, "given")
    os.makedirs(os.path.join(given, "folder", "in"))
    for x in ("file", "folder\\f", "folder\\in\\g"):
        new(os.path.join(given, x), b"given" * 2000)
    before.add("given")
    number, name = drop_new()
    same((drop_add(number, given + "\\file"), drop_add(number, given + "\\folder")), (b"file", b"folder"), "what was dropped")
    g = i.walk(p.root, name)
    gf, gd = i.walk(g, b"file"), i.walk(g, b"folder")
    gg = i.walk(gd, b"f")
    was = picture(given)
    base = []
    for fh, up, x in ((gf, g, b"file"), (gg, gd, b"f"), (i.walk(gd, b"in"), gd, b"in")):
        for proc, args in ((SETATTR, fh + sattr(mode=0o600, size=0)), (WRITE, fh + struct.pack(">III", 0, 10, 0) + string(b"abc" * 100)), (CREATE, up + string(x) + sattr(mode=0o644, size=0)),
                           (REMOVE, up + string(x)), (RENAME, up + string(x) + h + string(b"m")), (RENAME, up + string(x) + up + string(b".nfs12")), (RENAME, h + string(b"file") + up + string(x)),
                           (LINK, fh + h + string(b"k")), (MKDIR, up + string(b"z") + sattr()), (RMDIR, up + string(x)), (READDIR, up + struct.pack(">II", 0, 8192)), (LOOKUP, up + string(x))):
            base.append((NFS, 2, proc, args))
    for proc, args in ((GETATTR, f), (SETATTR, f + sattr(mode=0o644)), (LOOKUP, h + string(b"file")), (READLINK, l), (READ, f + struct.pack(">III", 0, 8192, 0)),
                       (WRITE, f + struct.pack(">III", 0, 10, 0) + string(b"abc" * 100)), (CREATE, h + string(b"n") + sattr(mode=0o644)), (REMOVE, h + string(b"n")),
                       (RENAME, h + string(b"n") + s + string(b"m")), (LINK, f + s + string(b"k")), (SYMLINK, h + string(b"y") + string(b"target") + sattr()), (MKDIR, h + string(b"z") + sattr()),
                       (RMDIR, h + string(b"z")), (READDIR, h + struct.pack(">II", 0, 8192)), (STATFS, h), (3, b""), (7, b""), (0, b"")):
        base.append((NFS, 2, proc, args))
    base += [(MOUNT, 1, 1, string(b"/t")), (MOUNT, 1, 5, b""), (MAP, 2, 3, struct.pack(">IIII", NFS, 2, 17, 0)), (MAP, 2, 4, b"")]
    words = (0, 1, 2, 3, 4, 7, 8, 255, 256, 1024, 1025, 8192, 8193, 9216, 0x7fffffff, 0x80000000, 0xffffffff, 0xfffffffc, 0xfffffff0)
    n = answered = 0
    stop = time.time() + 10
    while n < 60000 and time.time() < stop:
        prog, vers, proc, args = random.choice(base)
        q = bytearray(struct.pack(">6I", random.getrandbits(32), 0, 2, prog, vers, proc) + i.cred() + bytes(8) + args)
        for _ in range(random.randrange(1, 4)):
            k = random.randrange(5)
            at = random.randrange(len(q)) if q else 0
            if k == 0 and q:
                q[at] = random.getrandbits(8)
            elif k == 1 and len(q) > 8:
                struct.pack_into(">I", q, random.randrange(len(q) // 4) * 4, random.choice(words))
            elif k == 2:
                del q[at:]
            elif k == 3:
                q[at:at] = random.randbytes(random.randrange(1, 40))
            elif k == 4 and len(q) > 60:
                q[random.randrange(40, len(q)):] = random.randbytes(random.randrange(0, 300))
        q = bytes(q[:D_ROOM - 8])
        # (a write far behind a file's end makes Windows write all that is before it)
        if len(q) > 24 and q[23] == WRITE and any(0x100000 < struct.unpack_from(">I", q, x)[0] < 0x80000000 for x in range(40, len(q) - 3, 4)):
            continue
        n += 1
        a = i.raw(q)
        if a is not None:
            answered += 1
            need(len(a) >= 20 and a[:4] == q[:4] and a[4:8] == w(1), "an answer that isn't one")
            if a[8:12] == w(0):
                need(len(a) >= 24 and struct.unpack_from(">I", a, 20)[0] < 5, "an answer that isn't one")
    same(sorted(os.listdir(outside), key=int), ["%d" % k for k in range(20)], "what is beside the shared folders")
    need(all(open(outside + "\\%d" % k, "rb").read() == b"%d" % k for k in range(20)), "a file beside the shared folders was changed")
    same(set(os.listdir(p.top)), before | {"%d" % p.n}, "what is beside the shared folders")
    need(picture(given) == was, "what was dropped isn't on Windows what it was")
    need(not i.getattr(h)[0] and i.names(h) is not None, "it doesn't work any more")
    return "%d questions, %d answered" % (n, answered)


def speed(p):
    i = p.irix
    d, h = p.share()
    data = random.randbytes(4 << 20)
    f, a = i.put(h, b"f", data)

    def each(n, q, at=None):
        """us for a question, without this program's own part; at: where an offset is, which goes on"""
        ctypes.memmove(room + D_DATA, q, len(q))
        t = 0.0
        for k in range(n):
            if at:
                ctypes.memmove(room + D_DATA + at, w(k * IO_MAX % len(data)), 4)
            U.from_address(room + D_LEN).value = len(q)
            t0 = time.perf_counter()
            lib.nfs_call(room)
            t += time.perf_counter() - t0
        same(ctypes.string_at(room + D_ADATA + 20, 8), bytes(8), "an error while the time was taken")
        return t / n * 1e6
    q = lambda proc, args: struct.pack(">6I", 1, 0, 2, NFS, 2, proc) + w(1) + string(w(int(i.time())) + string(b"IRIS") + bytes(12)) + bytes(8) + args
    head = len(q(0, b""))
    r = each(4000, q(READ, f + struct.pack(">III", 0, IO_MAX, 0)), head + 32)
    wr = each(4000, q(WRITE, f + struct.pack(">III", 0, 0, 0) + string(data[:IO_MAX])), head + 36)
    g = each(4000, q(GETATTR, f))
    l = each(4000, q(LOOKUP, h + string(b"f")))
    return "us: 8 KB read %.0f, written %.0f, attributes %.0f, a name %.0f (%.0f and %.0f MB/s)" % (r, wr, g, l, IO_MAX / r, IO_MAX / wr)


def main():
    random.seed(SEED)
    tests = (t_rpc, t_top, t_shares, t_files, t_names, t_capitals, t_dates, t_modes, t_links, t_rename, t_remove, t_big, t_readonly, t_windows, t_drops, t_drives, t_idle, t_ahead, t_other, t_random, t_spoilt, speed)
    only, bad = sys.argv[3:], 0
    p = Place()
    try:
        for t in tests:
            name = t.__name__[2:] if t.__name__[:2] == "t_" else t.__name__
            if only and name not in only:
                continue
            t0 = time.time()
            try:
                r = t(p)
                print("%-10s ok%s  (%.1f s)" % (name, ": " + r if r else "", time.time() - t0), flush=True)
            except Bad as e:
                bad += 1
                print("%-10s FAILED: %s" % (name, e), flush=True)
            p.drop()
    finally:
        p.close()
    return bad


if __name__ == "__main__":
    sys.exit(main())
