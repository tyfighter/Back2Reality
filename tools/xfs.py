"""
xfs.py - read files out of an IRIX XFS filesystem (version 1 and 2 directories) in a volume-header
disk image.  Read-only: the image is opened for reading and nothing is ever written.

    python tools/xfs.py IMAGE ls [PATH]          list a directory (default /): mode, links, size,
                                                 mtime (UTC), inode, name
    python tools/xfs.py IMAGE cat PATH           a file's bytes to stdout
    python tools/xfs.py IMAGE get PATH OUTFILE   copy a file out
    python tools/xfs.py IMAGE info               the superblock
    --part N                                     the partition (default: the first XFS one, type 10)

Why: the IP17's IRIX 6.2 disks are XFS (2026-11-15: the SPEC CPU95 runs' logs and the benchmarks'
outputs, tools/spec95/specrun.sh KEEP=1).  Linux can't read them: it never had XFS's version 1
directories.  IRIX 6.5's mkfs makes version 2 ones, so the Onyx's disks have those (2026-12-16).  The
layouts are IRIX 6.5.5's:

  Superblock, the partition's first sector: magic 'XFSB', blocksize +4, agblocks +84,
  agcount +88, versionnum +100 (low 4 bits the version; 0x2000 = version 2 directories),
  inodesize +104, inopblock +106, blocklog +120, inopblog +123, agblklog +124, rootino
  +56, dirblklog +192.  Big-endian throughout.
  Block numbers in extents are AG-relative: agno << agblklog | agbno, the AG's blocks at
  agno * agblocks.  An inode number is agno | agbno | the inode's index in its block, the fields
  agblklog and inopblog bits wide.
  Inodes: a 96-byte core - magic 'IN' +0, mode +2, version +4, format +5, onlink
  +6, uid +8, gid +12, nlink +16 (version 2), mtime +40, size +56, nextents +76, forkoff +82
  (the attribute fork's offset / 8, 0: none) - then di_next_unlinked, then the data fork at +100:
  local bytes (format 1), extent records (2), or a bmap btree root (3).
  Extent records: 128 bits, big-endian - an unwritten flag, startoff 54 bits,
  startblock 52, blockcount 21.  Btree root in the inode: level, numrecs (2 bytes each), then
  maxrecs keys and the pointers; on-disk btree blocks: 'BMAP', level, numrecs, left, right (24
  bytes), then the records (a leaf) or keys and pointers (a node).
  Version 1 directories: short form in the inode -
  the parent's inode number (8 bytes, unaligned), a count, then entries of inode number (8),
  namelen (1), name; else directory blocks of the filesystem's block size: a leaf (magic 0xfeeb
  at +8) has count +12 and 8-byte entries from +32 (hash, nameidx, namelen), each name at
  nameidx (inode number, then the name); node blocks (0xfebe) only index the leaves.
  Version 2 directories: short form in the
  inode - a count, the count of 8-byte inode numbers (0: every number in the directory takes 4),
  the parent's number, then entries of namelen (1), an offset (2), the name, the number; else
  data blocks of the directory block size ('XD2D', or 'XD2B' when the only block also holds the
  index at its end: 8-byte leaf entries, then their count and the stale ones' at the last 8
  bytes), a 16-byte header, then entries rounded up to 8 bytes: inode number (8), namelen (1),
  the name, a tag (2); 0xffff where the number would be is free space, its length behind it.
  The index blocks start at byte 1 << 35, past di_size, and aren't needed here.
"""
import struct
import sys
import time

BB = 512
S_IFMT, S_IFDIR, S_IFREG, S_IFLNK = 0o170000, 0o040000, 0o100000, 0o120000


class Xfs:
    def __init__(self, path, part=None):
        self.f = path if hasattr(path, 'read') else open(path, 'rb')     # (fsput.py has it open)
        vh = self.pread(0, BB)
        assert struct.unpack('>I', vh[:4])[0] == 0x0be5a941, 'no SGI volume header'
        parts = [struct.unpack('>III', vh[0x138 + 12 * i:0x138 + 12 * i + 12]) for i in range(16)]
        if part is None:
            part = next(i for i, p in enumerate(parts) if p[2] == 10 and p[0])
        self.base = parts[part][1] * BB
        sb = self.pread(self.base, BB)
        assert sb[:4] == b'XFSB', 'not XFS: %r' % sb[:4]
        self.blocksize, = struct.unpack('>I', sb[4:8])
        self.dblocks, = struct.unpack('>Q', sb[8:16])
        self.rootino, = struct.unpack('>Q', sb[56:64])
        self.agblocks, self.agcount = struct.unpack('>II', sb[84:92])
        self.version, self.sectsize, self.inodesize, self.inopblock = struct.unpack('>HHHH', sb[100:108])
        self.fname = sb[108:114].rstrip(b'\0').decode('latin-1')
        self.blocklog, self.sectlog, self.inodelog, self.inopblog, self.agblklog = sb[120:125]
        self.dirblklog = sb[192]
        self.dir2 = bool(self.version & 0x2000)
        self.dirblksize = self.blocksize << self.dirblklog

    def pread(self, off, n):
        self.f.seek(off)
        b = self.f.read(n)
        assert len(b) == n, 'short read at %d' % off
        return b

    # ── blocks and inodes ────────────────────────────────────────────────────────────────────
    def fsb_off(self, fsb):
        """a filesystem block number (agno << agblklog | agbno) -> its byte offset in the image"""
        agno = fsb >> self.agblklog
        agbno = fsb & ((1 << self.agblklog) - 1)
        return self.base + ((agno * self.agblocks + agbno) << self.blocklog)

    def inode(self, ino):
        bits = self.agblklog + self.inopblog
        agno = ino >> bits
        agino = ino & ((1 << bits) - 1)
        agbno = agino >> self.inopblog
        idx = agino & ((1 << self.inopblog) - 1)
        off = self.base + ((agno * self.agblocks + agbno) << self.blocklog) + idx * self.inodesize
        d = self.pread(off, self.inodesize)
        assert d[:2] == b'IN', 'inode %d: bad magic %r' % (ino, d[:2])
        mode, version, fmt, onlink = struct.unpack('>HbbH', d[2:8])
        nlink, = struct.unpack('>I', d[16:20])
        mtime, = struct.unpack('>i', d[40:44])
        size, = struct.unpack('>q', d[56:64])
        nextents, = struct.unpack('>i', d[76:80])
        forkoff = d[82]
        fork = d[100:100 + forkoff * 8] if forkoff else d[100:]
        return {'ino': ino, 'mode': mode, 'format': fmt, 'size': size, 'mtime': mtime,
                'nlink': nlink if version == 2 else onlink, 'nextents': nextents, 'fork': fork}

    # ── the data fork's extents ──────────────────────────────────────────────────────────────
    @staticmethod
    def rec(b):
        """an extent record -> (startoff, startblock, blockcount) in filesystem blocks"""
        v = int.from_bytes(b[:16], 'big')
        return (v >> 73) & ((1 << 54) - 1), (v >> 21) & ((1 << 52) - 1), v & ((1 << 21) - 1)

    def extents(self, ip, rec=None):
        rec = rec or self.rec                            # (what to make of a record)
        fork = ip['fork']
        if ip['format'] == 2:
            return [rec(fork[16 * i:16 * i + 16]) for i in range(ip['nextents'])]
        assert ip['format'] == 3, 'inode %d: format %d has no extents' % (ip['ino'], ip['format'])
        level, numrecs = struct.unpack('>HH', fork[:4])
        maxrecs = (len(fork) - 4) // 16                  # (the root's keys, then its pointers)
        ptr, = struct.unpack('>Q', fork[4 + maxrecs * 8:4 + maxrecs * 8 + 8])
        level -= 1                                       # (the level ptr's block is at)
        while level > 0:                                 # down the leftmost pointers to a leaf
            blk = self.pread(self.fsb_off(ptr), self.blocksize)
            assert blk[:4] == b'BMAP' and struct.unpack('>H', blk[4:6])[0] == level
            maxrecs = (self.blocksize - 24) // 16
            ptr, = struct.unpack('>Q', blk[24 + maxrecs * 8:24 + maxrecs * 8 + 8])
            level -= 1
        out = []
        while ptr != (1 << 64) - 1:                      # the leaves, left to right
            blk = self.pread(self.fsb_off(ptr), self.blocksize)
            assert blk[:4] == b'BMAP'
            lvl, n = struct.unpack('>HH', blk[4:8])
            assert lvl == 0
            out += [rec(blk[24 + 16 * i:40 + 16 * i]) for i in range(n)]
            ptr, = struct.unpack('>Q', blk[16:24])       # right sibling
        return out

    def read(self, ip):
        if ip['format'] == 1:
            return ip['fork'][:ip['size']]
        size = ip['size']
        out = bytearray(size)
        for off, blk, cnt in self.extents(ip):
            start = off << self.blocklog
            if start >= size:
                continue
            n = min(cnt << self.blocklog, size - start)
            out[start:start + n] = self.pread(self.fsb_off(blk), n)
        return bytes(out)

    # ── directories ──────────────────────────────────────────────────────────────────────────
    def readdir(self, ip):
        """-> [(name, inode number)] (with . and ..)"""
        assert ip['mode'] & S_IFMT == S_IFDIR, 'inode %d is not a directory' % ip['ino']
        if self.dir2:
            return self.readdir2(ip)
        if ip['format'] == 1:                            # short form
            fork = ip['fork']
            parent = int.from_bytes(fork[:8], 'big')
            count = fork[8]
            out = [('.', ip['ino']), ('..', parent)]
            p = 9
            for _ in range(count):
                ino = int.from_bytes(fork[p:p + 8], 'big')
                n = fork[p + 8]
                out.append((fork[p + 9:p + 9 + n].decode('latin-1'), ino))
                p += 9 + n
            return out
        data = self.read(ip)
        out = []
        for b in range(0, len(data), self.dirblksize):
            blk = data[b:b + self.dirblksize]
            magic, = struct.unpack('>H', blk[8:10])
            if magic != 0xfeeb:                          # (0xfebe: an index block)
                continue
            count, = struct.unpack('>H', blk[12:14])
            for i in range(count):
                h, nameidx, namelen = struct.unpack('>IHB', blk[32 + 8 * i:39 + 8 * i])
                ino = int.from_bytes(blk[nameidx:nameidx + 8], 'big')
                out.append((blk[nameidx + 8:nameidx + 8 + namelen].decode('latin-1'), ino))
        return out

    def readdir2(self, ip):
        """a version 2 directory"""
        if ip['format'] == 1:                            # short form
            fork = ip['fork']
            w = 8 if fork[1] else 4
            out = [('.', ip['ino']), ('..', int.from_bytes(fork[2:2 + w], 'big'))]
            p = 2 + w
            for _ in range(fork[0]):
                n = fork[p]
                name = fork[p + 3:p + 3 + n].decode('latin-1')
                p += 3 + n
                out.append((name, int.from_bytes(fork[p:p + w], 'big')))
                p += w
            return out
        data = self.read(ip)
        out = []
        for b in range(0, len(data), self.dirblksize):
            blk = data[b:b + self.dirblksize]
            end = self.dirblksize
            if blk[:4] == b'XD2B':                       # (the index at the block's end)
                end -= 8 + 8 * int.from_bytes(blk[-8:-4], 'big')
            elif blk[:4] != b'XD2D':
                continue
            p = 16
            while p < end:
                if blk[p:p + 2] == b'\xff\xff':
                    p += int.from_bytes(blk[p + 2:p + 4], 'big')
                    continue
                n = blk[p + 8]
                out.append((blk[p + 9:p + 9 + n].decode('latin-1'), int.from_bytes(blk[p:p + 8], 'big')))
                p += (9 + n + 2 + 7) & ~7
        return out

    def lookup(self, path):
        ip = self.inode(self.rootino)
        for part in [p for p in path.split('/') if p]:
            ents = dict(self.readdir(ip))
            if part not in ents:
                raise FileNotFoundError(path)
            ip = self.inode(ents[part])
        return ip


def modestr(m):
    t = {S_IFDIR: 'd', S_IFREG: '-', S_IFLNK: 'l'}.get(m & S_IFMT, '?')
    s = ''
    for i in range(3):
        bits = (m >> (6 - 3 * i)) & 7
        s += ('r' if bits & 4 else '-') + ('w' if bits & 2 else '-') + ('x' if bits & 1 else '-')
    return t + s


def main(argv):
    part = None
    if '--part' in argv:
        i = argv.index('--part')
        part = int(argv[i + 1])
        argv = argv[:i] + argv[i + 2:]
    if len(argv) < 2:
        sys.exit(__doc__)
    fs = Xfs(argv[0], part)
    cmd = argv[1]
    if cmd == 'info':
        print('blocksize %d, %d blocks, %d AGs of %d, version 0x%x, inodes %d bytes (%d a block), '
              'root inode %d, directory blocks %d bytes, name %r'
              % (fs.blocksize, fs.dblocks, fs.agcount, fs.agblocks, fs.version, fs.inodesize,
                 fs.inopblock, fs.rootino, fs.dirblksize, fs.fname))
    elif cmd == 'ls':
        ip = fs.lookup(argv[2] if len(argv) > 2 else '/')
        for name, ino in sorted(fs.readdir(ip)):
            c = fs.inode(ino)
            t = time.strftime('%Y-%m-%d %H:%M', time.gmtime(c['mtime']))
            print('%s %3d %10d %s %10d %s' % (modestr(c['mode']), c['nlink'], c['size'], t, ino, name))
    elif cmd == 'cat':
        sys.stdout.buffer.write(fs.read(fs.lookup(argv[2])))
    elif cmd == 'get':
        open(argv[3], 'wb').write(fs.read(fs.lookup(argv[2])))
    else:
        sys.exit(__doc__)


if __name__ == '__main__':
    main(sys.argv[1:])
