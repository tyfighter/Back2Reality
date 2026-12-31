"""
efs.py - read files out of an SGI EFS filesystem inside a volume-header disk/CD image

    python tools/efs.py IMAGE ls [PATH]          list a directory (default /)
    python tools/efs.py IMAGE get PATH OUTFILE   copy a file out
    --part N                                     the partition (default: the first EFS one)

The image starts with an SGI volume header (magic 0x0be5a941); the filesystem is the first
partition of type 5 (SYSV: the IRIX CDs) or 7 (EFS: fx's disks) unless --part N says otherwise.
512-byte basic blocks throughout.
Layout (IRIX sys/fs/efs_*.h): superblock in block 1 of the partition; inodes are 128 bytes, 4 per
block, cgisize blocks of them at the start of each cylinder group (firstcg + cg * cgfsize);
up to 12 direct extents (8 bytes: magic:8 bn:24 length:8 offset:24), more go indirect.
Directory blocks: magic 0xbeef, firstused, slots, slot bytes (entry offset = byte << 1);
an entry is inode:32, namelen:8, name.
"""
import struct
import sys

BB = 512

class Efs:
    def __init__(self, path, part=None):
        self.f = path if hasattr(path, 'read') else open(path, 'rb')     # (fsput.py has it open)
        vh = self.read_abs(0, 1)
        assert struct.unpack('>I', vh[:4])[0] == 0x0be5a941, 'no SGI volume header'
        parts = []
        for i in range(16):
            n, s, t = struct.unpack('>III', vh[0x138 + 12 * i:0x138 + 12 * i + 12])
            parts.append((n, s, t))
        if part is None:
            part = next(i for i, p in enumerate(parts) if p[2] in (5, 7) and p[0])   # SYSV, EFS
        self.base = parts[part][1]
        sb = self.read(1, 1)
        (self.size, self.firstcg, self.cgfsize, self.cgisize, sectors, heads, self.ncg,
         dirty) = struct.unpack('>iiihhhhh', sb[:22])
        magic = struct.unpack('>i', sb[28:32])[0]
        assert magic in (0x072959, 0x07295a), 'not EFS: %x' % magic
        self.ipcg = self.cgisize * 4

    def read_abs(self, bn, n):
        self.f.seek(bn * BB)
        return self.f.read(n * BB)

    def read(self, bn, n):
        return self.read_abs(self.base + bn, n)

    def inode(self, ino):
        cg, i = divmod(ino, self.ipcg)
        bn = self.firstcg + cg * self.cgfsize + i // 4
        d = self.read(bn, 1)[(i % 4) * 128:(i % 4) * 128 + 128]
        mode, nlink, uid, gid, size = struct.unpack('>HhHHi', d[:12])
        nex = struct.unpack('>h', d[28:30])[0]
        raw = d[32:32 + 12 * 8]
        ext = []
        for k in range(min(nex, 12)):
            a, b = struct.unpack('>II', raw[8 * k:8 * k + 8])
            ext.append((a & 0xffffff, b >> 24, b & 0xffffff))     # bn, length, offset
        if nex > 12:                     # indirect: the 12 slots point at blocks of extents
            ind = ext
            ext = []
            for bn, ln, _ in ind:
                blk = self.read(bn, ln)
                for k in range(len(blk) // 8):
                    if len(ext) == nex:
                        break
                    a, b = struct.unpack('>II', blk[8 * k:8 * k + 8])
                    ext.append((a & 0xffffff, b >> 24, b & 0xffffff))
        return mode, size, ext

    def data(self, ino):
        mode, size, ext = self.inode(ino)
        out = bytearray(size)
        for bn, ln, off in ext:
            chunk = self.read(bn, ln)
            o = off * BB
            n = min(len(chunk), size - o)
            if n > 0:
                out[o:o + n] = chunk[:n]
        return bytes(out)

    def listdir(self, ino):
        d = self.data(ino)
        ents = []
        for b in range(0, len(d), BB):
            blk = d[b:b + BB]
            magic, first, slots = struct.unpack('>HBB', blk[:4])
            if magic != 0xbeef:
                continue
            for s in range(slots):
                o = blk[4 + s] << 1
                if o == 0:
                    continue
                ino2 = struct.unpack('>I', blk[o:o + 4])[0]
                n = blk[o + 4]
                ents.append((blk[o + 5:o + 5 + n].decode('latin-1'), ino2))
        return ents

    def lookup(self, path):
        ino = 2
        for comp in [c for c in path.split('/') if c]:
            ino = dict(self.listdir(ino))[comp]
        return ino

def main(argv):
    part = None
    if '--part' in argv:
        i = argv.index('--part')
        part = int(argv[i + 1])
        argv = argv[:i] + argv[i + 2:]
    img, cmd = argv[0], argv[1]
    fs = Efs(img, part)
    if cmd == 'ls':
        ino = fs.lookup(argv[2] if len(argv) > 2 else '/')
        for name, i in sorted(fs.listdir(ino)):
            mode, size, _ = fs.inode(i)
            print('%06o %10d  %s' % (mode, size, name))
    elif cmd == 'get':
        open(argv[3], 'wb').write(fs.data(fs.lookup(argv[2])))
        print('wrote', argv[3])

if __name__ == '__main__':
    main(sys.argv[1:])
