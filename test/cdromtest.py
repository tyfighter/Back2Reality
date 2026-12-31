"""The emulated CD-ROM drive's test: cdromtest.exe's two halves (test/cdromtest.asm).

    python -I -X utf8 test/cdromtest.py [build\\cdromtest.exe]   everything (build.ps1 -Test)
    python -I -X utf8 test/cdromtest.py --read IMAGE [FOLDER]    an image: checked, listed, and
                                                                 compared with FOLDER

The drive: cdromtest.exe's own list of SCSI commands.

The image: folders made here, each made a CD image by host/iso9660.asm and read back with a reader
written apart from it, twice over:
  - by the standards (ECMA-119, SUSP, Rock Ridge): both byte orders agree, the directories are in
    order and within their blocks, the path tables say what the directories say, no two things
    share a block, every field is where its length says;
  - as IRIX's mount_iso9660 reads it (IRIX 6.5.5): the same
    steps and the same sums, so a disc it would misread fails here: no read past the disc's end,
    "end of the directory" at the right entry whatever size the buffer, dates, modes, names.
What IRIX's way gives is then compared with the folder: names, bytes, dates, modes, links.
"""

import ctypes
import datetime
import os
import random
import shutil
import stat
import struct
import subprocess
import sys
import tempfile

BLK = 2048


class Bad(Exception):
    pass


def need(ok, what, *args):
    if not ok:
        raise Bad(what % args if args else what)


def both32(b, at, what):
    le, be = struct.unpack_from("<I", b, at)[0], struct.unpack_from(">I", b, at + 4)[0]
    need(le == be, "%s: %d little-endian, %d big-endian", what, le, be)
    return le


def both16(b, at, what):
    le, be = struct.unpack_from("<H", b, at)[0], struct.unpack_from(">H", b, at + 2)[0]
    need(le == be, "%s: %d little-endian, %d big-endian", what, le, be)
    return le


# ── by the standards ──────────────────────────────────────────────────────────────────────────


class Rec:
    """A directory record: its fields and its system use fields, with continuation areas."""

    def __init__(self, image, at, top):
        b = image.data
        self.at = at
        self.len = b[at]
        need(self.len >= 34 and self.len % 2 == 0, "record at %#x: %d bytes", at, self.len)
        r = b[at:at + self.len]
        need(r[1] == 0, "record at %#x: extended attributes", at)
        self.extent = both32(r, 2, "record at %#x: its place" % at)
        self.size = both32(r, 10, "record at %#x: its size" % at)
        self.date = r[18:25]
        self.flags = r[25]
        need(r[26] == 0 and r[27] == 0, "record at %#x: interleaved", at)
        need(both16(r, 28, "record at %#x: its volume" % at) == 1, "record at %#x: its volume", at)
        n = r[32]
        self.id = bytes(r[33:33 + n])
        use = 33 + n + (1 - n % 2)
        need(use <= self.len, "record at %#x: a name of %d bytes in %d", at, n, self.len)
        self.isdir = bool(self.flags & 2)
        self.fields = []
        self.ce = None
        self._fields(image, r[use:], top)
        self.name = None
        for sig, f in self.fields:
            if sig == b"NM":
                self.name = (self.name or b"") + f[5:]

    def _fields(self, image, area, top):
        while True:
            ce = None
            at = 0
            while len(area) - at >= 4:
                sig, n, ver = bytes(area[at:at + 2]), area[at + 2], area[at + 3]
                need(n >= 4 and at + n <= len(area), "record at %#x: field %r of %d bytes", self.at, sig, n)
                need(ver == 1, "record at %#x: field %r version %d", self.at, sig, ver)
                f = bytes(area[at:at + n])
                if sig == b"CE":
                    need(ce is None, "record at %#x: two CE", self.at)
                    ce = (both32(f, 4, "CE block"), both32(f, 12, "CE offset"), both32(f, 20, "CE length"))
                self.fields.append((sig, f))
                at += n
            need(len(area) - at <= 1 and not any(area[at:]), "record at %#x: %d bytes left over", self.at, len(area) - at)
            if ce is None:
                return
            need(ce[1] + ce[2] <= BLK, "record at %#x: a continuation over a block's end", self.at)
            image.use(ce[0], 1, "continuation", shared=True)
            at = ce[0] * BLK + ce[1]
            area = image.data[at:at + ce[2]]
            self.ce = ce

    def field(self, sig):
        fs = [f for s, f in self.fields if s == sig]
        need(len(fs) == 1, "record at %#x: %d of %r", self.at, len(fs), sig)
        return fs[0]


class Image:
    """An ISO 9660 image with Rock Ridge, checked as it is read."""

    def __init__(self, data):
        self.data = data
        need(len(data) % BLK == 0, "%d bytes: not whole blocks", len(data))
        self.blocks = len(data) // BLK
        self.used = {}
        need(not any(data[:16 * BLK]), "the system area isn't zeros")
        v = data[16 * BLK:17 * BLK]
        need(v[0:7] == b"\x01CD001\x01", "no primary volume descriptor")
        need(data[17 * BLK:17 * BLK + 7] == b"\xffCD001\x01" and not any(data[17 * BLK + 7:18 * BLK]), "no descriptor set terminator")
        need(both32(v, 80, "volume size") == self.blocks, "volume size")
        need(both16(v, 120, "set size") == 1 and both16(v, 124, "sequence") == 1, "volume set")
        need(both16(v, 128, "block size") == BLK, "block size")
        need(v[881] == 1 and v[882] == 0, "file structure version")
        self.label = v[40:72].decode("ascii")
        need(all(c in "ABCDEFGHIJKLMNOPQRSTUVWXYZ0123456789_ " for c in self.label), "volume name %r", self.label)
        for at in (813, 830):
            need(v[at:at + 16].isdigit() and v[at + 16] == 0, "a date of the volume: %r", v[at:at + 17])
        for at in (847, 864):
            need(v[at:at + 17] == b"0" * 16 + b"\0", "a date of the volume: %r", v[at:at + 17])
        self.made = v[813:829].decode()
        self.use(0, 18, "descriptors")
        self.root = Rec(self, 16 * BLK + 156, True)
        need(self.root.len == 34 and self.root.id == b"\0" and self.root.isdir, "the top folder's record")
        self._dirs()
        self._tables(v)
        end = max(self.used) + 1
        need(self.blocks - end >= 1 and not any(data[end * BLK:]), "nothing but zeros at the end")
        need(self.blocks >= 64, "%d blocks: IRIX 6.2 doesn't mount fewer than 64", self.blocks)

    def use(self, block, n, what, shared=False):
        need(block + n <= self.blocks, "%s at block %d: past the end", what, block)
        for b in range(block, block + n):
            have = self.used.get(b)
            need(have is None or (shared and have == what), "block %d: %s and %s", b, have, what)
            self.used[b] = what

    def _dirs(self):
        self.dirs = []                             # (record in its parent, its records), breadth first
        queue = [(self.root, None)]
        while queue:
            rec, up = queue.pop(0)
            need(rec.size % BLK == 0 and rec.size, "directory %r: %d bytes", rec.id, rec.size)
            self.use(rec.extent, rec.size // BLK, "directory")
            at, end = rec.extent * BLK, rec.extent * BLK + rec.size
            recs = []
            while at < end:
                if self.data[at] == 0:
                    to = (at // BLK + 1) * BLK
                    need(not any(self.data[at:to]), "directory %r: bytes after its records", rec.id)
                    at = to
                    continue
                r = Rec(self, at, rec is self.root)
                need(at // BLK == (at + r.len - 1) // BLK, "record at %#x: over a block's end", at)
                recs.append(r)
                at += r.len
            need(len(recs) >= 2 and recs[0].id == b"\0" and recs[1].id == b"\1", "directory %r: no . and ..", rec.id)
            up = up or rec
            for r, of in ((recs[0], rec), (recs[1], up)):
                need((r.extent, r.size, r.isdir, r.date) == (of.extent, of.size, True, of.date), "directory %r: %r", rec.id, r.id)
            subs = [r for r in recs[2:] if r.isdir]
            need(struct.unpack_from("<I", recs[0].field(b"PX"), 12)[0] == 2 + len(subs), "directory %r: links", rec.id)
            keys = []
            for r in recs[2:]:
                id = r.id.decode("ascii")
                if not r.isdir:
                    need(id.endswith(";1"), "name %r", id)
                    id = id[:-2]
                    need(id.count(".") == 1 and 2 <= len(id) <= 31, "name %r", id)
                else:
                    need("." not in id and 1 <= len(id) <= 31, "name %r", id)
                need(all(c in "ABCDEFGHIJKLMNOPQRSTUVWXYZ0123456789_." for c in id), "name %r", id)
                stem, _, ext = id.partition(".")
                keys.append((stem.ljust(31), ext.ljust(31), not r.isdir))
                if r.size and not r.isdir:
                    self.use(r.extent, (r.size + BLK - 1) // BLK, "file")
            need(all(a < b for a, b in zip(keys, keys[1:])), "directory %r: not in order", rec.id)
            self.dirs.append((rec, recs, up))
            queue += [(r, rec) for r in subs]
        top = self.dirs[0][1][0]
        need(top.fields[0][0] == b"SP" and top.fields[0][1][4:] == b"\xbe\xef\0", "no SP in the top folder")
        er = top.field(b"ER")
        need(er[4] == 10 and er[8:18] == b"RRIP_1991A" and len(er) == 8 + er[4] + er[5] + er[6], "ER")
        for _, recs, _ in self.dirs:
            for r in recs:
                px, tf = r.field(b"PX"), r.field(b"TF")
                need(len(px) == 36, "PX: %d bytes", len(px))
                for at in (4, 12, 20, 28):
                    both32(px, at, "PX")
                need(len(tf) == 26 and tf[4] == 7 and tf[5:12] == tf[12:19] == tf[19:26] == r.date, "TF %r", tf)

    def _tables(self, v):
        n = both32(v, 132, "path table size")
        need(not any(v[144:148]) and not any(v[152:156]), "optional path tables")
        number = {rec.extent: i + 1 for i, (rec, _, _) in enumerate(self.dirs)}
        for at, order in ((140, "<"), (148, ">")):
            block = struct.unpack_from(order + "I", v, at)[0]
            self.use(block, (n + BLK - 1) // BLK, "path table")
            t = self.data[block * BLK:block * BLK + n]
            at = 0
            for rec, _, up in self.dirs:
                k = t[at]
                extent, parent = struct.unpack_from(order + "IH", t, at + 2)
                need(t[at + 1] == 0 and extent == rec.extent and parent == number[up.extent] and t[at + 8:at + 8 + k] == rec.id,
                     "path table (%s): %r", order, bytes(t[at:at + 8 + k]))
                at += 8 + k + k % 2
            need(at == n, "path table: %d bytes of %d", at, n)


# ── as IRIX's mount_iso9660 ───────────────────────────────────────────────────────────────────


class Irix:
    """mount_iso9660's way through a disc.  File numbers are byte offsets, as there."""

    def __init__(self, data):
        self.data = data
        v = self.read(16 * BLK, BLK)
        need(v[1:6] == b"CD001", "EIO: not ISO 9660")
        need(struct.unpack_from(">H", v, 130)[0] == BLK, "block size")
        self.root = self.be(v, 156 + 6) * BLK
        self.ext = self.check_for_extensions()

    def read_block(self, block, n):
        need(0 <= block and (block + n) * BLK <= len(self.data), "EIO: blocks %d+%d, past the disc's end", block, n)
        return self.data[block * BLK:(block + n) * BLK]

    def read(self, off, count):                    # cd_read, with its extra read of the next block
        need(off + count < 1 << 31, "offset %d: negative to it", off)
        out = b""
        slop = off % BLK
        if slop:
            b = self.read_block(off // BLK, 1)
            n = min(BLK - slop, count)
            out += b[slop:slop + n]
            count -= n
            off = (off + BLK - 1) // BLK * BLK
        if count // BLK:
            out += self.read_block(off // BLK, count // BLK)
            off += count - count % BLK
        slop = count % BLK
        if slop:
            off += count // BLK
            out += self.read_block(off // BLK, 1)[:slop]
        return out

    @staticmethod
    def be(b, at):
        return struct.unpack_from(">I", b, at)[0]

    def fields(self, d, area_at, length):          # ext_first_field, ext_next_field, ext_process_fields
        buf, cur, base, ce = d, area_at, area_at, None
        while True:
            if cur - base >= length or buf[cur + 2] == 0:
                if ce is None:
                    return
                buf = self.read(ce[0] * BLK + ce[1], ce[2]) + b"\xff" * 4
                cur = base = 0
                length, ce = ce[2], None
            if buf[cur + 3] != 1:
                cur += buf[cur + 2]
                continue
            sig = bytes(buf[cur:cur + 2])
            if sig == b"ST":
                return
            if sig == b"CE":
                ce = (self.be(buf, cur + 8), self.be(buf, cur + 16), self.be(buf, cur + 24))
            elif sig != b"PD":
                yield sig, buf[cur:cur + max(buf[cur + 2], 40)]
            cur += buf[cur + 2]

    def area(self, d):
        length = d[0] - 34 - d[32] + 1
        if d[32] % 2 == 0:
            length -= 1
        return (d[0] - length, length) if length >= 2 else None

    def check_for_extensions(self):
        d = self.read_dir_entry(self.root)
        c = self.read_dir(d)
        a = self.area(c)
        has = rr = False
        for i, (sig, f) in enumerate(self.fields(c, *a) if a else ()):
            if i == 0 and sig == b"SP" and f[2] == 7 and f[4:6] == b"\xbe\xef":
                has = True
                need(f[6] == 0, "bytes to skip")
            elif has and sig == b"ER":
                if f[4] != 10 or f[8:18] != b"RRIP_1991A":
                    return False
                rr = True
        return has and rr

    def parse(self, d):                            # ext_parse_extensions
        e = {"name": None, "mode": None, "times": {}}
        a = self.area(d)
        for sig, f in self.fields(d, *a) if a else ():
            if sig == b"NM":
                part = f[5:f[2]]
                have = e["name"] or b""
                if len(have) + len(part) < 254:
                    e["name"] = have + part
                else:
                    e["name"] = have
            elif sig == b"PX":
                e["mode"], e["nlink"], e["uid"], e["gid"] = (self.be(f, at) for at in (8, 16, 24, 32))
            elif sig == b"TF":
                need(not f[4] & 0x80, "long dates")
                at = 5
                for bit, what in ((1, "ctime"), (2, "mtime"), (4, "atime")):
                    if f[4] & bit:
                        e["times"][what] = self.seconds(f[at:at + 7])
                        at += 7
            elif sig in (b"CL", b"PL", b"RE", b"SL", b"PN"):
                raise Bad("field %r" % sig)
        return e

    @staticmethod
    def seconds(t):                                # convert_to_seconds, its leap years' 29 February too
        y, mo, d, h, mi, s, gw = t
        y = max(y + 1900, 1970)
        leap = y % 4 == 0 and (y % 100 != 0 or y % 400 == 0)
        if not 1 <= mo <= 12:
            mo = 1
        days = [31, 28, 31, 30, 31, 30, 31, 31, 30, 31, 30, 31]
        if not (1 <= d <= days[mo - 1] or (not leap and mo == 2 and 1 <= d <= 29)):
            d = 1
        h, mi, s = (h if h <= 23 else 0), (mi if mi <= 59 else 0), (s if s <= 59 else 0)
        n = d - 1 + sum(days[:mo - 1]) + (1 if leap and mo > 2 else 0)
        return ((((y - 1970) * 365 + (y - 1969) // 4 + n) * 24 + h) * 60 + mi - gw * 15) * 60 + s

    def read_dir_entry(self, fd):
        d = self.read(fd, BLK)
        need(d[0] >= 34 and d[32] <= d[0] - 34 + 1, "ENOTDIR at %d", fd)
        return d

    def read_dir(self, d):
        need(d[25] & 2, "ENOTDIR")
        n = self.be(d, 14)
        # what is past the directory's end in its memory is whatever was there
        return self.read(self.be(d, 6) * BLK, n) + b"\xff" * 8

    def fd_of(self, up, at, c):
        return self.be(c, at + 6) * BLK if c[at + 25] & 2 else self.be(up, 6) * BLK + at

    def next(self, c, n, at):                      # first_dir, next_dir: None after the last
        if not c[at] and at < n:
            b = (at + BLK - 1) // BLK
            if b * BLK < n:
                at = b * BLK
        return at if at < n and c[at] else None

    def readdir(self, fd, count):                  # iso_readdir, call after call as NFS does
        cookie, out, calls = 0, [], 0
        while True:
            calls += 1
            need(calls < 100000, "readdir never ends")
            d = self.read_dir_entry(fd)
            c = self.read_dir(d)
            n = self.be(d, 14)
            need(n >= 68, "EIO: a short directory")
            if cookie >= n:
                return out
            got = []
            at = self.next(c, n, cookie)
            need(at is not None, "EIO: nothing at the cookie")
            used = 0
            if cookie == 0:
                got.append((b".", fd, at + c[at]))
                at = self.next(c, n, at + c[at])
                need(at is not None, "EIO: no ..")
            if cookie < 68:
                got.append((b"..", self.parent(fd), at + c[at]))
                at = self.next(c, n, at + c[at])
            used = 2 * 16 if got else 0
            while at is not None and used + 16 + 255 + 1 < count:
                e = self.parse(c[at:at + c[at] + 8])
                need(not c[at + 25] & 0x84, "an associated file, or more than one extent")
                got.append((e["name"], self.fd_of(d, at, c), at + c[at]))
                used += 16 + (len(e["name"]) + 4) // 4 * 4
                at = self.next(c, n, at + c[at])
            eof = at is None or not c[at] or at + c[at] >= n
            need(not (eof and at is not None), "the end of the directory said one entry early")
            out += got
            if eof or not got:
                return out
            cookie = got[-1][2]

    def parent(self, fd):
        d = self.read_dir_entry(fd)
        c = self.read_dir(d)
        return self.be(c, c[0] + 6) * BLK

    def lookup(self, fd, name):
        d = self.read_dir_entry(fd)
        c = self.read_dir(d)
        n, at = self.be(d, 14), self.next(c, self.be(d, 14), 0)
        while at is not None:
            if self.parse(c[at:at + c[at] + 8])["name"] == name:
                return self.fd_of(d, at, c)
            at = self.next(c, n, at + c[at])
        raise Bad("ENOENT: %r" % name)

    def getattr(self, fd):
        d = self.read_dir_entry(fd)
        e = self.parse(d)
        need(e["mode"] is not None and len(e["times"]) == 3, "no mode or dates at %d", fd)
        e["size"] = self.be(d, 14)
        return e

    def readfile(self, fd):                        # iso_read in NFS' 8 KiB pieces
        d = self.read_dir_entry(fd)
        size, block = self.be(d, 14), self.be(d, 6)
        out = bytearray()
        for off in range(0, size, 8192):
            count = min(8192, size - off)
            whole = count // BLK
            if whole:
                out += self.read_block(block + off // BLK, whole)
            if count % BLK:
                out += self.read_block(block + off // BLK + whole, 1)[:count % BLK]
        return bytes(out)

    def tree(self, fd=None, count=8192, path=b""):
        """{path: (attributes, bytes or None)} of everything, by readdir, lookup, getattr, read."""
        fd = self.root if fd is None else fd
        out = {path: (self.getattr(fd), None)}
        names = self.readdir(fd, count)
        need([n for n, _, _ in names[:2]] == [b".", b".."], "no . and .. first")
        need(len({n for n, _, _ in names}) == len(names), "a name twice in %r", path)
        every = len(names) < 300                   # (a lookup reads the directory from its start)
        for i, (name, at, _) in enumerate(names[2:]):
            if every or i % 97 == 0:
                need(self.lookup(fd, name) == at, "lookup of %r", name)
            a = self.getattr(at)
            p = path + b"/" + name
            if stat.S_ISDIR(a["mode"]):
                out.update(self.tree(at, count, p))
            else:
                out[p] = (a, self.readfile(at))
        return out


# ── folders to try ────────────────────────────────────────────────────────────────────────────

NOW = datetime.datetime(1999, 12, 15, 12, 34, 56, tzinfo=datetime.timezone.utc)
YEARS = 27


def irix_date(t):
    """What a Windows date (seconds since 1970) should be in IRIX: host/iso9660.asm's rule."""
    d = datetime.datetime.fromtimestamp(0, datetime.timezone.utc) + datetime.timedelta(seconds=int(t // 1))
    if d > NOW:
        try:
            d = d.replace(year=d.year - YEARS)
        except ValueError:
            d = d.replace(year=d.year - YEARS, day=28)
        d = min(d, NOW)
    return max(int(d.timestamp()), 0)


def looks_exec(b):
    if b[:2] == b"#!":
        return True
    if len(b) < 20:
        return False
    if b[:4] == b"\x7fELF":
        return bytes(b[16:18]) in (b"\0\2", b"\2\0", b"\0\3", b"\3\0")
    return b[:2] in (b"\x01\x60", b"\x01\x63", b"\x01\x40") and bool(b[19] & 2)


def latin(name):
    """A Windows name in IRIX, and whether that is it exactly."""
    out, exact = "", True
    u = name.encode("utf-16-le", "surrogatepass")
    for i in range(0, len(u), 2):
        c = u[i] | u[i + 1] << 8
        if 0xdc00 <= c < 0xe000:
            exact = False
        elif 0x20 <= c < 0x7f or 0xa0 <= c < 0x100:
            out += chr(c)
        else:
            out += "_"
            exact = False
    return (out[:253] or "_").encode("latin-1"), exact and len(out) <= 253


def apart(name):
    """A name without host/iso9660.asm's "~N"."""
    import re
    return re.sub(rb"~\d+(?=\.[^.]*$|$)", b"", name, count=1)


def long(p):
    return "\\\\?\\" + os.path.abspath(p)


def compare(folder, tree, skip=()):
    """tree (Irix.tree) is folder's: every file and folder once, and nothing else."""
    left = dict(tree)

    def one(path, b):
        st = os.stat(path)
        a, data = left.pop(b)
        need(a["uid"] == 0 and a["gid"] == 0, "%s: its owner", path)
        for what in ("ctime", "mtime", "atime"):
            want = irix_date(st.st_mtime_ns // 10 ** 9)
            have = a["times"][what]
            d = datetime.datetime.fromtimestamp(0, datetime.timezone.utc) + datetime.timedelta(seconds=want)
            if (d.month, d.day) == (2, 29):        # (mount_iso9660 makes it the 1st: convert_to_seconds)
                want -= 28 * 86400
            need(have == want, "%s: %s %s, not %s", path, what, have, want)
        if os.path.isdir(path):
            need(a["mode"] == 0o40755, "%s: mode %o", path, a["mode"])
            subs = 0
            for name in sorted(os.listdir(path)):
                p = path + "\\" + name
                if name in skip:
                    continue
                want, exact = latin(name)
                key = b + b"/" + want
                if not exact or key not in left:
                    data = None if os.path.isdir(p) else open(p, "rb").read()
                    cands = [k for k in left if k.rpartition(b"/")[0] == b and (k == key or apart(k.rpartition(b"/")[2])[:200] == want[:200])
                             and left[k][1] == data]
                    need(not exact and cands, "%s: not on the disc as %r", p, key)
                    key = cands[0]
                subs += os.path.isdir(p)
                one(p, key)
            need(a["nlink"] == 2 + subs, "%s: %d links", path, a["nlink"])
        else:
            want = open(path, "rb").read()
            need(data == want, "%s: its bytes (%d, not %d)", path, len(data or b""), len(want))
            need(a["size"] == len(want) and a["nlink"] == 1, "%s: size or links", path)
            mode = 0o100444 if st.st_file_attributes & stat.FILE_ATTRIBUTE_READONLY else 0o100644
            need(a["mode"] == mode | (0o111 if looks_exec(want) else 0), "%s: mode %o", path, a["mode"])

    one(long(folder), b"")
    need(not left, "on the disc, not in the folder: %r", list(left)[:5])


def check(image, folder=None, skip=()):
    data = open(image, "rb").read()
    im = Image(data)
    irix = Irix(data)
    need(irix.ext, "IRIX wouldn't see Rock Ridge")
    tree = irix.tree()
    if len(data) < 40 << 20:
        for count in (1024, 4096, 600):            # other buffers: the same names
            small = irix.tree(count=count) if len(tree) < 400 else tree
            need(small.keys() == tree.keys(), "other names with a buffer of %d", count)
    if folder:
        compare(folder, tree, skip)
    return im, tree


def write(path, data=b"", when=None):
    with open(long(path), "wb") as f:
        f.write(data)
    if when is not None:
        ts = datetime.datetime(*when, tzinfo=datetime.timezone.utc)
        t = int((ts - datetime.datetime.fromtimestamp(0, datetime.timezone.utc)).total_seconds())
        os.utime(long(path), (t, t))


def main():
    if len(sys.argv) > 2 and sys.argv[1] == "--read":
        im, tree = check(sys.argv[2], sys.argv[3] if len(sys.argv) > 3 else None)
        for p, (a, data) in sorted(tree.items()):
            when = datetime.datetime.fromtimestamp(a["times"]["mtime"], datetime.timezone.utc)
            print("%06o %3d %9d %s %s" % (a["mode"], a["nlink"], a["size"], when.strftime("%Y-%m-%d %H:%M:%S"), p.decode("latin-1") or "/"))
        print("%s: %d blocks, made %s: good" % (im.label.strip(), im.blocks, im.made))
        return 0
    exe = os.path.abspath(sys.argv[1] if len(sys.argv) > 1 else os.path.join(os.path.dirname(__file__), "..", "build", "cdromtest.exe"))
    failed = 0
    r = subprocess.run([exe], capture_output=True, text=True)
    bad = [l for l in r.stdout.splitlines() if not l.startswith("ok ")]
    if r.returncode:
        failed += 1
        print("\n".join(bad))
    base = tempfile.mkdtemp(prefix="b2r-cdromtest-")
    rnd = random.Random(1)
    held = []

    def build(folder, want=0):
        out = os.path.join(base, "out.iso")
        r = subprocess.run([exe, folder, out, NOW.strftime("%Y%m%d%H%M%S"), str(YEARS)], capture_output=True, encoding="utf-8")
        need(r.stdout.startswith("iso %d " % want), "iso_build: %r", r.stdout)
        words = r.stdout.split()
        return out, dict(zip(words[2::2], words[3::2])), r.stdout

    def case(name, fill, skip=(), left=0):
        nonlocal failed
        folder = os.path.join(base, name)
        os.mkdir(folder)
        try:
            fill(folder)
            out, said, line = build(folder)
            im, tree = check(out, folder, skip)
            files = sum(d is not None for _, d in tree.values())
            need((int(said["files"]), int(said["dirs"]), int(said["left"])) == (files, len(tree) - files - 1, left), "counts: %s", line)
            print("ok      %-12s %6d files %5d folders %7d blocks" % (name, files, len(tree) - files - 1, im.blocks))
        except (Bad, AssertionError, KeyError, IndexError, struct.error) as e:
            failed += 1
            print("FAILED  %s: %s: %s" % (name, type(e).__name__, e))

    def sizes(d):
        for n in (0, 1, 19, 20, 2047, 2048, 2049, 4095, 4096, 8191, 8192, 8193, 100000, 4 * 1048576 - 1, 4 * 1048576, 4 * 1048576 + 1, 9000000):
            write(os.path.join(d, "f%d.bin" % n), rnd.randbytes(n))

    def kinds(d):
        for e, t in (("msb", b"\0\2"), ("msb", b"\0\3"), ("msb", b"\0\1"), ("lsb", b"\2\0"), ("lsb", b"\1\0")):
            write(os.path.join(d, "elf_%s_%s" % (e, t.hex())), b"\x7fELF\1\2\1" + b"\0" * 9 + t + b"\0" * 40)
        for m in (0x160, 0x163, 0x140, 0x162):
            for f in (0, 2, 7, 0x100):
                write(os.path.join(d, "coff_%x_%x" % (m, f)), struct.pack(">HHIIIHH", m, 3, 0, 0, 0, 56, f) + b"\0" * 60)
        write(os.path.join(d, "script"), b"#!/bin/sh\necho hello\n")
        write(os.path.join(d, "two"), b"#!")
        write(os.path.join(d, "one"), b"#")
        write(os.path.join(d, "text.txt"), b"hello\r\n")
        for n in ("ro.txt", "ro.sh"):
            write(os.path.join(d, n), b"#!/bin/sh\n" if n == "ro.sh" else b"x")
            os.chmod(os.path.join(d, n), stat.S_IREAD)

    def names(d):
        for n in (".cshrc", ".profile", "Makefile", "makefile~", "a b c.txt", "READ.ME.FIRST", "x.tar.gz", "café.txt", "über",
                  "日本語.txt", "中国語.txt", "文.txt", "字.txt", "___.txt", "\U0001f600.txt", "\U0001f601", "\U0001f602", "_", "_.txt",
                  "café.txt", "€.txt", "\x80\x9f.txt", "\xa0nbsp", "foo;1", "foo,v", "#auto#", "core",
                  "Škoda.c", "škoda.c", "no_ext_but_long_" + "x" * 30, "y" * 120, "y" * 121, "y" * 122, "z" * 246 + ".txt", "z" * 247 + ".txt", "w" * 248, "v" * 249, "u" * 252, "t" * 253, "t" * 254, "t" * 255,
                  "漢" * 255, "漢" * 254, "漢" * 200 + "." + "漢" * 50):
            write(os.path.join(d, n), n.encode("utf-8", "surrogatepass"))
        for n in ("sub", "Sub2", "sub.d", "日本", "中国", "q" * 130, "漢" * 140):
            os.mkdir(long(os.path.join(d, n)))
            write(os.path.join(d, n, "in " + n[:20]), b"here")

    def same(d):                                   # the same first characters: the ISO names repeat
        for i in range(700):
            write(os.path.join(d, "the_same_thirty_characters_at_the_front_%d.%s" % (i, "c" if i % 3 else "extension_%d" % (i % 7))), b"%d" % i)
        for i in range(60):
            os.mkdir(os.path.join(d, "a-folder-whose-name-starts-the-same-way-%d" % i))
        write(os.path.join(d, "THE_SAME_THIRTY_0000001.C"), b"the number's own name")
        write(os.path.join(d, "The Same Thirty_0000002.c"), b"and another")

    def dates(d):
        for i, w in enumerate(((1995, 3, 1, 12, 0, 0), (1999, 12, 15, 12, 34, 56), (1999, 12, 15, 12, 34, 57), (2026, 12, 15, 1, 2, 3), (2026, 12, 15, 23, 59, 59),
                               (2024, 2, 29, 5, 6, 7), (2023, 2, 28, 0, 0, 0), (1996, 2, 29, 0, 0, 1), (2000, 1, 1, 0, 0, 0), (2027, 6, 1, 0, 0, 0), (1970, 1, 1, 0, 0, 0),
                               (1985, 7, 4, 1, 1, 1), (2150, 1, 1, 0, 0, 0))):
            write(os.path.join(d, "d%d" % i), b"", w)
        write(os.path.join(d, "d1960"))
        h = ctypes.windll.kernel32.CreateFileW(long(os.path.join(d, "d1960")), 0x100, 7, None, 3, 0x80, None)
        ft = ctypes.c_uint64(int((datetime.datetime(1960, 5, 5) - datetime.datetime(1601, 1, 1)).total_seconds()) * 10 ** 7)
        ctypes.windll.kernel32.SetFileTime(ctypes.c_void_p(h), None, None, ctypes.byref(ft))
        ctypes.windll.kernel32.CloseHandle(ctypes.c_void_p(h))

    def deep(d):
        p = long(d)
        for i in range(60):
            p += "\\level_%02d" % i
            os.mkdir(p)
            with open(p + "\\file", "wb") as f:
                f.write(b"level %d" % i)

    def many(d):
        for i in range(3000):
            write(os.path.join(d, "file%04d%s" % (i, "x" * rnd.randrange(60))), b"" if i % 4 else b"%d" % i)

    def folders(d):
        for i in range(40):
            os.mkdir(os.path.join(d, "d%d" % i))
            for j in range(30):
                os.mkdir(os.path.join(d, "d%d" % i, "sub folder %d" % j))
                if j % 7 == 0:
                    write(os.path.join(d, "d%d" % i, "sub folder %d" % j, "f"), b"x" * j)

    def brim(d):                                   # directories whose last record ends at each place around the
        for k in range(0, 60):                     # end of a block (exactly there at k = 34)
            s = os.path.join(d, "k%02d" % k)
            os.mkdir(s)
            for i in range(8):
                write(os.path.join(s, "%02d%s" % (i, "n" * 60)))
            write(os.path.join(s, "m" * 8))
            write(os.path.join(s, "z" + "e" * k))

    def unreadable(d):
        write(os.path.join(d, "before.txt"), b"before")
        write(os.path.join(d, "locked.txt"), b"locked")
        write(os.path.join(d, "after.txt"), b"after")
        h = ctypes.windll.kernel32.CreateFileW(os.path.join(d, "locked.txt"), 0x80000000, 0, None, 3, 0x80, None)
        held.append(h)
        # a file whose second 5 MiB can't be read: what it took is given back
        write(os.path.join(d, "half.bin"), b"h" * (10 << 20))
        f = ctypes.windll.kernel32.CreateFileW(os.path.join(d, "half.bin"), 0xc0000000, 7, None, 3, 0x80, None)
        need(ctypes.windll.kernel32.LockFile(ctypes.c_void_p(f), 5 << 20, 0, 1 << 20, 0), "LockFile")
        held.append(f)
        os.mkdir(os.path.join(d, "target"))
        subprocess.run(["cmd", "/c", "mklink", "/J", os.path.join(d, "junction"), os.path.join(d, "target")], capture_output=True, check=True)
        write(os.path.join(d, "zlast.txt"), b"last")

    def rand(d):
        def fill(p, depth):
            for i in range(rnd.randrange(0, 16)):
                name = "".join(rnd.choice("abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ0123456789-_+=@#$%&()[]{} ,;'!~.éß一") for _ in range(rnd.choice((1, 3, 8, 12, 30, 60, 125))))
                name = name.strip(" .") or "x"
                q = p + "\\" + name
                if os.path.exists(q):
                    continue
                if depth < 4 and rnd.random() < 0.25:
                    os.mkdir(q)
                    fill(q, depth + 1)
                else:
                    with open(q, "wb") as f:
                        f.write(rnd.randbytes(rnd.choice((0, 5, 100, 2048, 5000, 30000))))
        fill(long(d), 0)

    try:
        case("empty", lambda d: None)
        case("sizes", sizes)
        case("kinds", kinds)
        case("names", names)
        case("same", same)
        case("dates", dates)
        case("deep", deep)
        case("many", many)
        case("folders", folders)
        case("brim", brim)
        case("unreadable", unreadable, skip=("locked.txt", "half.bin", "junction"), left=3)
        for i in range(8):
            case("random%d" % i, rand)
        try:                                       # what must be refused
            build(os.path.join(base, "nothing there"), 1)
            big = os.path.join(base, "big")
            os.mkdir(big)
            with open(os.path.join(big, "big.bin"), "wb") as f:
                subprocess.run(["fsutil", "sparse", "setflag", f.name], capture_output=True)
                f.truncate(3 << 30)
            build(big, 2)
            print("ok      refused: no such folder, 3 GiB")
        except Bad as e:
            failed += 1
            print("FAILED  refused: %s" % e)
        left = [n for n in os.listdir(tempfile.gettempdir()) if n.lower().startswith("icd") and n.lower().endswith(".tmp")]
        if left:
            failed += 1
            print("FAILED  temporary files left behind: %s" % left[:5])
    finally:
        for h in held:
            ctypes.windll.kernel32.CloseHandle(ctypes.c_void_p(h))

        def writable(fn, p, _):
            os.chmod(p, stat.S_IWRITE)
            fn(p)
        shutil.rmtree(long(base), onerror=writable)
    print("cdromtest: %s" % ("%d failed" % failed if failed else "the drive and the images: good"))
    return 1 if failed else 0


if __name__ == "__main__":
    ctypes.windll.kernel32.CreateFileW.restype = ctypes.c_void_p
    sys.exit(main())
