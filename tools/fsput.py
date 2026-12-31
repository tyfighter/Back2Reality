"""
fsput.py - put a file's bytes into a file inside an IRIX disk image, in place, with nothing booted

    python tools/fsput.py IMAGE PATH FILE      FILE's bytes into PATH, which has to exist there
    python tools/fsput.py IMAGE PATH --info    PATH's size, its pieces on the disk, and what is in it
    --part N      the partition (default: the first EFS or XFS one)
    --year Y      the time stamped on it in that year (IRIX 5.3 and 6.2 run in 1999 here)

PATH keeps its size: FILE's bytes, then zeros.  So it allocates nothing and moves nothing, and whoever makes
PATH gives it room to grow (`dd if=/dev/zero of=PATH bs=1024k count=16`).  An ELF program and a Quake pak
don't mind zeros behind them.  What it writes is the file's own blocks and the two times in its inode;
then it reads PATH back through efs.py or xfs.py and compares.

It refuses, before a byte is written:
  exit code 3   another program has the image open.  The emulator keeps its disks open while it runs, and
                this asks for the image alone, so neither can meet the other
  exit code 4   FILE is larger than PATH
  exit code 5   the filesystem wasn't left in order.  EFS: its dirty word isn't 0.  XFS: the part of its log
                that the next mount will run again names PATH's inode, so PATH may have moved since its
                inode was written.  (There is such a part after every shutdown: IRIX flushes its root
                filesystem but doesn't unmount it, xfs_mountroot's ROOT_UNMOUNT.)
"""
import argparse
import ctypes
import datetime
import hashlib
import msvcrt
import os
import struct
import sys

sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
import efs
import xfs

BB = 512
LOG_MAGIC = 0xfeedbabe                          # XLOG_HEADER_MAGIC_NUM


class Refused(Exception):
    code = 2


class InUse(Refused):
    code = 3


class NoRoom(Refused):
    code = 4


class NotClean(Refused):
    code = 5


def open_alone(path):
    """the image for reading and writing, with no other handle on it, or InUse"""
    k = ctypes.WinDLL('kernel32', use_last_error=True)
    k.CreateFileW.restype = ctypes.c_void_p
    k.CreateFileW.argtypes = [ctypes.c_wchar_p, ctypes.c_uint32, ctypes.c_uint32, ctypes.c_void_p,
                              ctypes.c_uint32, ctypes.c_uint32, ctypes.c_void_p]
    h = k.CreateFileW(os.path.abspath(path), 0xc0000000, 0, None, 3, 0x80, None)    # read + write, shared with nobody, OPEN_EXISTING
    if h == ctypes.c_void_p(-1).value:
        e = ctypes.get_last_error()
        if e in (32, 33):                       # ERROR_SHARING_VIOLATION, ERROR_LOCK_VIOLATION
            raise InUse('%s is in use' % path)
        raise ctypes.WinError(e)
    return os.fdopen(msvcrt.open_osfhandle(h, os.O_BINARY | os.O_RDWR), 'r+b', buffering=0)


def find_part(f, part=None):
    """(partition number, 'efs' or 'xfs') from the volume header"""
    f.seek(0)
    vh = f.read(BB)
    if struct.unpack('>I', vh[:4])[0] != 0x0be5a941:
        raise Refused('no SGI volume header')
    kinds = {5: 'efs', 7: 'efs', 10: 'xfs'}
    for i in range(16) if part is None else [part]:
        n, _, t = struct.unpack('>III', vh[0x138 + 12 * i:0x138 + 12 * i + 12])
        if n and t in kinds:
            return i, kinds[t]
    raise Refused('no EFS or XFS partition')


class XfsFile:
    """a file of an XFS filesystem: where its bytes and its inode are in the image"""
    isize = 96                                                  # (the core: the rest of the inode isn't touched)

    def __init__(self, f, part, path):
        x = xfs.Xfs(f, part)
        ip = x.lookup(path)
        if ip['mode'] & 0o170000 != 0o100000:
            raise Refused('%s is no regular file' % path)
        self.in_order(x, ip['ino'])
        self.size = ip['size']
        bits = x.agblklog + x.inopblog
        agno, agino = ip['ino'] >> bits, ip['ino'] & ((1 << bits) - 1)
        self.ioff = x.base + ((agno * x.agblocks + (agino >> x.inopblog)) << x.blocklog) + (agino & ((1 << x.inopblog) - 1)) * x.inodesize
        self.runs, at = [], 0                                   # (place in the image, bytes) of the file's blocks, in order
        if ip['format'] in (2, 3):
            for (off, blk, cnt), unwritten in x.extents(ip, lambda b: (x.rec(b), b[0] >> 7)):
                if (at << x.blocklog) >= self.size:
                    break                                       # (blocks past the end)
                if off != at or unwritten:
                    raise Refused('%s has holes' % path)
                self.runs.append((x.fsb_off(blk), cnt << x.blocklog))
                at += cnt
        if (at << x.blocklog) < self.size:
            raise Refused('%s has holes' % path)

    @staticmethod
    def in_order(x, ino):
        """the part of the log that the next mount runs again must not name the inode (xlog_find_tail)"""
        sb = x.pread(x.base, BB)
        start, blocks = struct.unpack('>Q', sb[48:56])[0], struct.unpack('>I', sb[96:100])[0]
        if sb[126] or not start:                                # sb_inprogress; a log on another device
            raise NotClean('XFS: no log to read')
        log = x.pread(x.fsb_off(start), blocks << x.blocklog)
        n = len(log) // BB
        words = [struct.unpack('>II', log[BB * i:BB * i + 8]) for i in range(n)]
        cycle = [b if a == LOG_MAGIC else a for a, b in words]
        turns = [i for i in range(1, n) if cycle[i] != cycle[i - 1]]
        if len(turns) > 1 or (turns and cycle[turns[0]] > cycle[0]):
            raise NotClean('XFS: the log has holes')            # (a crash in the middle of its writes)
        head = turns[0] if turns else 0                         # where the log's next record goes
        last = (head - 1) % n
        while words[last][0] != LOG_MAGIC:
            last = (last - 1) % n
            if last == head:
                raise NotClean('XFS: no record in the log')
        ops, = struct.unpack('>I', log[BB * last + 40:BB * last + 44])                      # h_num_logops
        if head == (last + 2) % n and ops == 1 and log[BB * ((last + 1) % n) + 9] & 0x20:   # XLOG_UNMOUNT_TRANS
            return                                              # (unmounted: nothing runs again)
        tcycle, i = struct.unpack('>II', log[BB * last + 24:BB * last + 32])                # h_tail_lsn
        live, seen = b'', 0
        while True:                                             # the records from the tail to the head
            h = log[BB * i:BB * i + BB]
            magic, c, _, length = struct.unpack('>IIii', h[:16])
            k = (length + BB - 1) // BB
            seen += k + 1
            if magic != LOG_MAGIC or c not in (tcycle, tcycle + 1) or not 0 < k <= 64 or seen > n:
                raise NotClean('XFS: the log does not read')
            for j in range(k):                                  # (each block's first word is in the header: the cycle stands in its place)
                b = (i + 1 + j) % n
                live += h[44 + 4 * j:48 + 4 * j] + log[BB * b + 4:BB * b + BB]
            if i == last:
                break
            i = (i + 1 + k) % n
        if ino.to_bytes(8, 'big') in live:
            raise NotClean('XFS: the log has changes to the file that are still to be made')

    @staticmethod
    def stamp(d, t):
        struct.pack_into('>iiii', d, 40, t, 0, t, 0)            # di_mtime, di_ctime


class EfsFile:
    """the same of an EFS one"""
    isize = 128

    def __init__(self, f, part, path):
        e = efs.Efs(f, part)
        dirty, = struct.unpack('>H', e.read(1, 1)[20:22])
        if dirty:                                               # (EFS_CLEAN is 0)
            raise NotClean('EFS: dirty (0x%x)' % dirty)
        ino = e.lookup(path)
        mode, self.size, ext = e.inode(ino)
        if mode & 0o170000 != 0o100000:
            raise Refused('%s is no regular file' % path)
        cg, i = divmod(ino, e.ipcg)
        self.ioff = (e.base + e.firstcg + cg * e.cgfsize + i // 4) * BB + (i % 4) * 128
        self.runs, at = [], 0
        for bn, ln, off in ext:
            if off != at:
                raise Refused('%s has holes' % path)
            self.runs.append(((e.base + bn) * BB, ln * BB))
            at += ln
        if at * BB < self.size:
            raise Refused('%s has holes' % path)

    @staticmethod
    def stamp(d, t):
        struct.pack_into('>ii', d, 16, t, t)                    # di_mtime, di_ctime


def attach(f, path, part=None):
    n, kind = find_part(f, part)
    try:
        return (XfsFile if kind == 'xfs' else EfsFile)(f, n, path), kind, n
    except (KeyError, FileNotFoundError):
        raise Refused('%s is not there' % path)


def read_runs(f, fi):
    b = []
    for off, n in fi.runs:
        f.seek(off)
        b.append(f.read(n))
    return b''.join(b)


def write_runs(f, fi, blocks):
    at = 0
    for off, n in fi.runs:
        f.seek(off)
        assert f.write(blocks[at:at + n]) == n
        at += n


def now(year=None):
    t = datetime.datetime.now(datetime.timezone.utc)
    if year:
        t = t.replace(year=year, day=28 if (t.month, t.day) == (2, 29) else t.day)
    return int(t.timestamp())


def reader(image, path, part, kind):
    """the file through the plain reader"""
    with open(image, 'rb') as f:
        if kind == 'xfs':
            x = xfs.Xfs(f, part)
            return x.read(x.lookup(path))
        e = efs.Efs(f, part)
        return e.data(e.lookup(path))


def info(image, path, part=None):
    with open_alone(image) as f:
        fi, kind, n = attach(f, path, part)
        return kind, n, fi, read_runs(f, fi)[:fi.size]


def put(image, path, data, part=None, year=None):
    """'same' (nothing written) or 'written'; raises Refused"""
    with open_alone(image) as f:
        fi, kind, n = attach(f, path, part)
        if len(data) > fi.size:
            raise NoRoom('%s has room for %d bytes, not %d' % (path, fi.size, len(data)))
        old = read_runs(f, fi)
        want = data + bytes(fi.size - len(data))
        if old[:fi.size] == want:
            return 'same'
        f.seek(fi.ioff)
        inode = f.read(fi.isize)
        try:
            write_runs(f, fi, want + old[fi.size:])
            os.fsync(f.fileno())
            d = bytearray(inode)
            fi.stamp(d, now(year))
            f.seek(fi.ioff)
            assert f.write(d) == len(d)
            os.fsync(f.fileno())
            back, _, _ = attach(f, path, n)                     # looked up anew
            if back.runs != fi.runs or read_runs(f, back)[:back.size] != want:
                raise OSError('it reads back as something else')
        except BaseException:                                   # as it was
            write_runs(f, fi, old)
            f.seek(fi.ioff)
            f.write(inode)
            os.fsync(f.fileno())
            raise
    if reader(image, path, n, kind) != want:
        raise OSError('%s: %s.py reads something else' % (path, kind))
    return 'written'


def main():
    ap = argparse.ArgumentParser(description="Puts a file's bytes into a file inside an IRIX disk image, in place.")
    ap.add_argument('image')
    ap.add_argument('path')
    ap.add_argument('file', nargs='?')
    ap.add_argument('--info', action='store_true', help="show the file, write nothing")
    ap.add_argument('--part', type=int)
    ap.add_argument('--year', type=int, help='stamp the time in this year')
    a = ap.parse_args()
    if a.info == bool(a.file):
        ap.error('FILE or --info')
    try:
        if a.info:
            kind, n, fi, b = info(a.image, a.path, a.part)
            used = len(b.rstrip(b'\0'))
            print('%s: %s, partition %d, %d bytes in %d pieces, the last %d of them zeros, sha256 %s'
                  % (a.path, kind, n, fi.size, len(fi.runs), fi.size - used, hashlib.sha256(b).hexdigest()[:16]))
        else:
            data = open(a.file, 'rb').read()
            print('%s: %s, %d bytes' % (a.path, put(a.image, a.path, data, a.part, a.year), len(data)))
    except Refused as e:
        print('fsput: %s; nothing written' % e)
        sys.exit(e.code)


if __name__ == '__main__':
    main()
