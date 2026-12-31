"""
media.py - walk the files inside directories, CD images and archives, nested to any depth

The IRIX software of a collection comes in every wrapping: distribution directories copied off
CDs, CD images (SGI volume header + EFS, or ISO 9660), raw 2352-byte-sector and Nero images,
tar archives (.tardist is a tar) compressed or not, zip, rar and 7z.  walk() gives every file of
every layer as an Entry; an Entry that is itself a container can be opened with walk() again.

Locations are strings: an outer path, then "!" and the path inside each layer, e.g.
    I:/IRIX 6.2/irix62patch.iso!/dist/6.2_Challenge_DM_L_XL_and_Onyx/patchSG0003238
    I:/IDO-7.4.tbz2!/IDO-7.4/dist/c_fe
open_location() follows such a string back to the file.

Readers:
  directory   os.scandir (sizes come with the listing, no stat per file: fast over SMB)
  EFS         SGI volume header (0x0be5a941), the first EFS partition (type 5 SYSV / 7 EFS), or a
              bare EFS filesystem (superblock magic 0x072959 / 0x07295a in block 1);
              layout as in tools/efs.py, with file data read by extent instead of whole
  ISO 9660    primary volume descriptor at 0x8000; Rock Ridge NM names, else Joliet, else the
              ISO name without its ";1"
  raw CD      2352-byte sectors (sync 00 ff*10 00): the 2048 user bytes of each sector
  Nero .nrg   the data is a plain image from offset 0 (single-track discs, which is what these are)
  tar         Python tarfile in stream mode: gzip, bzip2, xz; unix compress (.Z) by unlzw below
  zip         zipfile
  rar, 7z     7z.exe ("C:/Program Files/7-Zip/7z.exe" or on PATH), listing with -slt, members by -so
A member that is itself a container is read in place when its layer can seek (a tar that isn't
compressed, an EFS or ISO image), else copied to a temporary file first.
"""
import bz2
import io
import lzma
import os
import shutil
import struct
import subprocess
import tarfile
import tempfile
import zipfile
import zlib

BB = 512
SEVENZ = next((p for p in (r'C:\Program Files\7-Zip\7z.exe', r'C:\Program Files (x86)\7-Zip\7z.exe')
               if os.path.exists(p)), shutil.which('7z') or shutil.which('7za'))

ARCHIVE_EXT = ('.tar', '.tardist', '.tgz', '.tbz', '.tbz2', '.txz', '.taz', '.zip', '.rar',
               '.7z', '.gz', '.bz2', '.xz', '.z')
IMAGE_EXT = ('.iso', '.img', '.efs', '.nrg', '.bin', '.raw', '.cdr', '.toast', '.image', '.dd')

class Entry:
    """A file somewhere: loc is its location string, size its length (None if unknown)."""
    __slots__ = ('loc', 'name', 'size', 'mtime', 'opener', 'seekable')

    def __init__(self, loc, name, size, mtime, opener, seekable):
        self.loc, self.name, self.size, self.mtime = loc, name, size, mtime
        self.opener, self.seekable = opener, seekable

    def open(self):
        return self.opener()

    def read(self, limit=None):
        with self.open() as f:
            return f.read() if limit is None else f.read(limit)

    def __repr__(self):
        return 'Entry(%r, %s)' % (self.loc, self.size)

# ---- file views ----

class SubFile(io.RawIOBase):
    """Bytes [off, off + size) of a seekable file object, as a seekable file."""

    def __init__(self, f, off, size):
        self.f, self.off, self.size, self.pos = f, off, size, 0

    def readable(self):
        return True

    def seekable(self):
        return True

    def seek(self, pos, whence=0):
        self.pos = pos if whence == 0 else self.pos + pos if whence == 1 else self.size + pos
        return self.pos

    def tell(self):
        return self.pos

    def readinto(self, b):
        n = max(0, min(len(b), self.size - self.pos))
        if not n:
            return 0
        self.f.seek(self.off + self.pos)
        d = self.f.read(n)
        b[:len(d)] = d
        self.pos += len(d)
        return len(d)

class Prepended(io.RawIOBase):
    """A stream whose first bytes were already read (to sniff it), read again from the start."""

    def __init__(self, head, f):
        self.head, self.f, self.pos = head, f, 0

    def readable(self):
        return True

    def readinto(self, b):
        if self.pos < len(self.head):
            n = min(len(b), len(self.head) - self.pos)
            b[:n] = self.head[self.pos:self.pos + n]
        else:
            d = self.f.read(len(b))
            n = len(d)
            b[:n] = d
        self.pos += n
        return n

    def close(self):
        try:
            self.f.close()
        finally:
            super().close()

class Raw2352(io.RawIOBase):
    """The 2048-byte user data of a raw CD image: 2352-byte sectors from byte `start` (where the
    first sync pattern is: Nero images and some .iso files have headers or pregaps before it),
    user data 16 bytes into each sector (mode 1) or 24 (mode 2 form 1)."""

    def __init__(self, f, size, start=0, data=16):
        self.f, self.size, self.pos = f, (size - start) // 2352 * 2048, 0
        self.start, self.data = start, data

    def readable(self):
        return True

    def seekable(self):
        return True

    def seek(self, pos, whence=0):
        self.pos = pos if whence == 0 else self.pos + pos if whence == 1 else self.size + pos
        return self.pos

    def tell(self):
        return self.pos

    def readinto(self, b):
        out = 0
        while out < len(b) and self.pos < self.size:
            sec, o = divmod(self.pos, 2048)
            n = min(len(b) - out, 2048 - o)
            self.f.seek(self.start + sec * 2352 + self.data + o)
            d = self.f.read(n)
            if not d:
                break
            b[out:out + len(d)] = d
            out += len(d)
            self.pos += len(d)
        return out

class ExtentFile(io.RawIOBase):
    """A file made of (byte offset in file, byte offset in image, length) pieces."""

    def __init__(self, f, pieces, size):
        self.f, self.pieces, self.size, self.pos = f, pieces, size, 0

    def readable(self):
        return True

    def seekable(self):
        return True

    def seek(self, pos, whence=0):
        self.pos = pos if whence == 0 else self.pos + pos if whence == 1 else self.size + pos
        return self.pos

    def tell(self):
        return self.pos

    def readinto(self, b):
        out = 0
        while out < len(b) and self.pos < self.size:
            for fo, io_, ln in self.pieces:
                if fo <= self.pos < fo + ln:
                    n = min(len(b) - out, fo + ln - self.pos, self.size - self.pos)
                    self.f.seek(io_ + self.pos - fo)
                    d = self.f.read(n)
                    if not d:                        # past the end of a truncated image (the
                        return out                   # Cosmo Software CD on archive.org): stop
                    b[out:out + len(d)] = d
                    out += len(d)
                    self.pos += len(d)
                    break
            else:                                    # a hole: zeros
                nxt = min([fo for fo, _, _ in self.pieces if fo > self.pos] + [self.size])
                n = min(len(b) - out, nxt - self.pos)
                b[out:out + n] = bytes(n)
                out += n
                self.pos += n
        return out

def buffered(raw):
    return io.BufferedReader(raw, 1 << 16)

# ---- unix compress (.Z) ----

class UnLZW(io.RawIOBase):
    """A stream decoder for compress(1) data (1F 9D): LZW, LSB-first codes, group padding on a
    code width change and after CLEAR (as tools/re/idbx.py, here incremental)."""

    def __init__(self, f):
        hdr = f.read(3)
        if hdr[:2] != b'\x1f\x9d':
            raise ValueError('not compress data')
        self.f = f
        self.maxbits = hdr[2] & 0x1f
        self.block = hdr[2] & 0x80
        self.buf = b''
        self.bitpos = 0
        self.out = bytearray()
        self.eof = False
        self.reset()

    def reset(self):
        self.tab = [bytes([i]) for i in range(256)]
        if self.block:
            self.tab.append(b'')
        self.n_bits = 9
        self.prev = None
        self.grp_start = self.bitpos

    def readable(self):
        return True

    def _fill(self, nbytes):
        if self.eof:
            return
        d = self.f.read(nbytes)
        if not d:
            self.eof = True
        consumed = self.bitpos >> 3
        self.buf = self.buf[consumed:] + d
        self.bitpos -= consumed * 8
        self.grp_start -= consumed * 8

    def _pad(self):
        used = self.bitpos - self.grp_start
        g = self.n_bits * 8
        self.bitpos = self.grp_start + (used + g - 1) // g * g
        self.grp_start = self.bitpos

    def _step(self):
        if (self.bitpos + self.n_bits) > len(self.buf) * 8:
            self._fill(1 << 16)
            if (self.bitpos + self.n_bits) > len(self.buf) * 8:
                return False
        byte = self.bitpos >> 3
        v = int.from_bytes(self.buf[byte:byte + 4], 'little') >> (self.bitpos & 7)
        code = v & ((1 << self.n_bits) - 1)
        self.bitpos += self.n_bits
        if self.block and code == 256:
            self._pad()
            self.reset()
            return True
        tab = self.tab
        if code < len(tab) and (code != 256 or not self.block):
            ent = tab[code]
            if self.prev is not None:
                tab.append(self.prev + ent[:1])
        else:
            if self.prev is None:
                return False
            ent = self.prev + self.prev[:1]
            tab.append(ent)
        self.out += ent
        self.prev = ent
        if len(tab) >= (1 << self.n_bits) and self.n_bits < self.maxbits:
            self._pad()
            self.n_bits += 1
        return True

    def readinto(self, b):
        while len(self.out) < len(b):
            if not self._step():
                break
        n = min(len(b), len(self.out))
        b[:n] = self.out[:n]
        del self.out[:n]
        return n

# ---- sniffing ----

def sniff(head, name=''):
    """What the first bytes (64 KiB is best) say a file is, or None."""
    if len(head) >= 4 and struct.unpack('>I', head[:4])[0] == 0x0be5a941:
        return 'sgivh'
    if head[:5] == b'pd001':
        return 'pd'
    if head[:2] == b'\x1f\x8b':
        return 'gzip'
    if head[:3] == b'BZh':
        return 'bzip2'
    if head[:6] == b'\xfd7zXZ\x00':
        return 'xz'
    if head[:2] == b'\x1f\x9d':
        return 'compress'
    if head[:4] == b'PK\x03\x04':
        return 'zip'
    if head[:4] == b'Rar!':
        return 'rar'
    if head[:6] == b'7z\xbc\xaf\x27\x1c':
        return '7z'
    if len(head) >= 512 and (head[257:262] == b'ustar' or _oldtar(head)):
        return 'tar'
    if head[:12] == b'\x00' + b'\xff' * 10 + b'\x00':
        return 'raw2352'
    if len(head) >= 0x8006 and head[0x8001:0x8006] == b'CD001':
        return 'iso9660'
    if len(head) >= 1024 and struct.unpack('>i', head[512 + 28:512 + 32])[0] in (0x072959, 0x07295a):
        return 'efs'
    return None

def _oldtar(h):
    try:
        chk = int(h[148:156].split(b'\0')[0].strip() or b'-1', 8)
    except ValueError:
        return False
    return chk == sum(h[:148]) + 256 + sum(h[156:512]) and h[0] != 0

# ---- EFS ----

class Efs:
    def __init__(self, f, base=None):
        self.f = f
        if base is None:
            f.seek(0)
            vh = f.read(BB)
            if struct.unpack('>I', vh[:4])[0] == 0x0be5a941:
                parts = [struct.unpack('>III', vh[0x138 + 12 * i:0x138 + 12 * i + 12]) for i in range(16)]
                base = next((p[1] for p in parts if p[2] in (5, 7) and p[0]), None)
                if base is None:
                    kinds = sorted({p[2] for p in parts if p[0]})
                    raise ValueError('no EFS partition in the volume header (partition types %s%s)'
                                     % (kinds, '; XFS (10) is not read' if 10 in kinds else ''))
            else:
                base = 0
        self.base = base
        sb = self.read(1, 1)
        (self.size, self.firstcg, self.cgfsize, self.cgisize, _, _, self.ncg,
         _) = struct.unpack('>iiihhhhh', sb[:22])
        magic = struct.unpack('>i', sb[28:32])[0]
        if magic not in (0x072959, 0x07295a):
            raise ValueError('not EFS (magic %x)' % magic)
        self.ipcg = self.cgisize * 4

    def read(self, bn, n):
        self.f.seek((self.base + bn) * BB)
        return self.f.read(n * BB)

    def inode(self, ino):
        cg, i = divmod(ino, self.ipcg)
        bn = self.firstcg + cg * self.cgfsize + i // 4
        d = self.read(bn, 1)[(i % 4) * 128:(i % 4) * 128 + 128]
        mode, _, _, _, size = struct.unpack('>HhHHi', d[:12])
        mtime = struct.unpack('>i', d[16:20])[0]
        nex = struct.unpack('>h', d[28:30])[0]
        raw = d[32:32 + 96]
        ext = []
        for k in range(min(nex, 12)):
            a, b = struct.unpack('>II', raw[8 * k:8 * k + 8])
            ext.append((a & 0xffffff, b >> 24, b & 0xffffff))
        if nex > 12:
            ind, ext = ext, []
            for bn, ln, _ in ind:
                blk = self.read(bn, ln)
                for k in range(len(blk) // 8):
                    if len(ext) == nex:
                        break
                    a, b = struct.unpack('>II', blk[8 * k:8 * k + 8])
                    ext.append((a & 0xffffff, b >> 24, b & 0xffffff))
        return mode, size, mtime, ext

    def file(self, ino):
        mode, size, _, ext = self.inode(ino)
        pieces = [(off * BB, (self.base + bn) * BB, ln * BB) for bn, ln, off in ext]
        return buffered(ExtentFile(self.f, pieces, size))

    def listdir(self, ino):
        with self.file(ino) as fh:
            d = fh.read()
        ents = []
        for b in range(0, len(d), BB):
            blk = d[b:b + BB]
            if len(blk) < 4 or struct.unpack('>H', blk[:2])[0] != 0xbeef:
                continue
            for s in range(blk[3]):
                o = blk[4 + s] << 1
                if o:
                    ino2 = struct.unpack('>I', blk[o:o + 4])[0]
                    ents.append((blk[o + 5:o + 5 + blk[o + 4]].decode('latin-1'), ino2))
        return ents

    def walk(self, ino=2, path='', seen=None):
        """Every regular file under directory ino.  An entry that can't be read (an inode past
        the end of a truncated image) is skipped, and so is a directory met twice (a cycle in a
        damaged filesystem), so whatever is readable still comes out."""
        seen = set() if seen is None else seen
        try:
            ents = self.listdir(ino)
        except (struct.error, ValueError, IndexError):
            return
        for name, i in ents:
            if name in ('.', '..'):
                continue
            try:
                mode, size, mtime, _ = self.inode(i)
            except (struct.error, ValueError, IndexError):
                continue
            t = mode & 0o170000
            if t == 0o040000:
                if i not in seen:
                    seen.add(i)
                    yield from self.walk(i, path + '/' + name, seen)
            elif t == 0o100000:
                yield path + '/' + name, size, mtime, i

    def lookup(self, path):
        ino = 2
        for comp in [c for c in path.split('/') if c]:
            ino = dict(self.listdir(ino))[comp]
        return ino

# ---- ISO 9660 ----

class Iso:
    def __init__(self, f):
        self.f = f
        self.root = self.joliet = None
        for sec in range(16, 64):
            d = self._sec(sec, 1)
            if d[1:6] != b'CD001':
                break
            if d[0] == 1 and self.root is None:
                self.root = d[156:190]
            elif d[0] == 2 and d[88:91] in (b'%/@', b'%/C', b'%/E'):
                self.joliet = d[156:190]
            elif d[0] == 255:
                break
        if self.root is None:
            raise ValueError('no ISO 9660 primary volume descriptor')

    def _sec(self, lba, n):
        self.f.seek(lba * 2048)
        return self.f.read(n * 2048)

    def _records(self, rec):
        lba, size = struct.unpack('<I', rec[2:6])[0], struct.unpack('<I', rec[10:14])[0]
        d = self._sec(lba, (size + 2047) // 2048)[:size]
        p = 0
        while p < len(d):
            n = d[p]
            if n == 0:
                p = (p // 2048 + 1) * 2048
                continue
            yield d[p:p + n]
            p += n

    def _name(self, r, joliet):
        nl = r[32]
        raw = r[33:33 + nl]
        if not joliet:
            su = r[33 + nl + ((nl + 1) & 1):]
            i = 0
            while i + 4 <= len(su):
                sig, ln = su[i:i + 2], su[i + 2]
                if ln < 4:
                    break
                if sig == b'NM':
                    return su[i + 5:i + ln].decode('latin-1')
                i += ln
            name = raw.decode('latin-1')
        else:
            name = raw.decode('utf-16-be', 'replace')
        return name.split(';')[0].rstrip('.') if ';' in name else name

    def walk(self):
        joliet = self.joliet is not None
        stack = [(self.joliet or self.root, '')]
        while stack:
            rec, path = stack.pop()
            for r in self._records(rec):
                if r[33] in (0, 1) and r[32] == 1:
                    continue
                name = self._name(r, joliet)
                lba, size = struct.unpack('<I', r[2:6])[0], struct.unpack('<I', r[10:14])[0]
                if r[25] & 2:
                    stack.append((r, path + '/' + name))
                else:
                    yield path + '/' + name, size, lba

    def file(self, lba, size):
        return buffered(SubFile(self.f, lba * 2048, size))

# ---- the walker ----

def _decompress(f, kind):
    if kind == 'gzip':
        import gzip
        return gzip.GzipFile(fileobj=f)
    if kind == 'bzip2':
        return bz2.BZ2File(f)
    if kind == 'xz':
        return lzma.LZMAFile(f)
    if kind == 'compress':
        if GZIP:
            return _gzip_pipe(f)
        return buffered(UnLZW(f))
    return f

# gzip -dc reads compress(1) data too, about 50 times faster than UnLZW in Python
GZIP = shutil.which('gzip') or next((p for p in (r'C:\Program Files\Git\usr\bin\gzip.exe',)
                                     if os.path.exists(p)), None)

class GzipPipe(io.RawIOBase):
    """compress(1) data from f through `gzip -dc`: a thread feeds gzip, reads come from its
    stdout.  close() kills gzip and waits for the feeder, so nothing reads f after it returns (f
    may be a member of a tar stream the caller goes on reading).  A reader that stops after the
    first bytes - sniffing - must close it, or gzip waits for ever with the feeder behind it (92
    such pairs piled up in the first full scan, 2026-11-14)."""

    def __init__(self, f):
        import threading
        self.src = f
        self.p = subprocess.Popen([GZIP, '-dc'], stdin=subprocess.PIPE, stdout=subprocess.PIPE,
                                  stderr=subprocess.DEVNULL)
        self.t = threading.Thread(target=self._feed, daemon=True)
        self.t.start()

    def _feed(self):
        try:
            while True:
                b = self.src.read(1 << 20)
                if not b:
                    break
                self.p.stdin.write(b)
        except (OSError, ValueError):
            pass
        finally:
            try:
                self.p.stdin.close()
            except OSError:
                pass

    def readable(self):
        return True

    def readinto(self, b):
        d = self.p.stdout.read(len(b))
        b[:len(d)] = d
        return len(d)

    def close(self):
        if not self.closed:
            try:
                self.p.kill()
            except OSError:
                pass
            self.t.join(60)
            for s in (self.p.stdout, self.p.stdin):
                try:
                    s.close()
                except OSError:
                    pass
            try:
                self.p.wait(10)
            except Exception:
                pass
        super().close()

def _gzip_pipe(f):
    return buffered(GzipPipe(f))

def _tmpcopy(src, size=None):
    t = tempfile.NamedTemporaryFile(prefix='irixsw_', delete=False)
    shutil.copyfileobj(src, t, 1 << 20)
    t.close()
    return t.name

def container_kind(name, head):
    """'image', 'tar', 'zip', '7z', 'compressed:<kind>' or None."""
    k = sniff(head, name)
    if k in ('sgivh', 'iso9660', 'efs', 'raw2352'):
        return 'image'
    if k in ('tar', 'zip'):
        return k
    if k in ('rar', '7z'):
        return '7z'
    if k in ('gzip', 'bzip2', 'xz', 'compress'):
        return 'compressed:' + k
    if name.lower().endswith(IMAGE_EXT):
        return 'image'                   # locate() looks further in (pregaps, odd headers)
    return None

SYNC = b'\x00' + b'\xff' * 10 + b'\x00'

def locate(f):
    """(file, kind) for the filesystem in an image open as f: raw 2352-byte sectors are unwrapped
    from wherever their sync pattern starts, then the SGI volume header, EFS superblock or ISO 9660
    descriptor is looked for in the first 4 MB (a Nero image has a 150-sector pregap first; the
    Alias Composer .iso has 912 bytes of something else).  kind None: nothing found."""
    f.seek(0, 2)
    size = f.tell()
    f.seek(0)
    head = f.read(4 << 20)
    i = head.find(SYNC)
    while 0 <= i < len(head) - 2352 - 12:
        if head[i + 2352:i + 2352 + 12] == SYNC:
            f = buffered(Raw2352(f, size, i, 24 if head[i + 15] == 2 else 16))
            f.seek(0, 2)
            size = f.tell()
            f.seek(0)
            head = f.read(4 << 20)
            break
        i = head.find(SYNC, i + 1)
    k = sniff(head)
    if k in ('sgivh', 'efs', 'iso9660'):
        return f, k
    for off in range(512, len(head) - 1024, 512):
        if head[off:off + 4] == b'\x0b\xe5\xa9\x41':
            return buffered(SubFile(f, off, size - off)), 'sgivh'
        if struct.unpack('>i', head[off + 512 + 28:off + 512 + 32])[0] in (0x072959, 0x07295a):
            return buffered(SubFile(f, off, size - off)), 'efs'
        if off % 2048 == 0 and head[off + 0x8001:off + 0x8006] == b'CD001':
            return buffered(SubFile(f, off, size - off)), 'iso9660'
    return f, None

def walk_image(f, loc):
    """Entries of a CD or disk image open as f (seekable)."""
    f, k = locate(f)
    if k in ('sgivh', 'efs'):
        fs = Efs(f)
        for path, size, mtime, ino in fs.walk():
            yield Entry(loc + '!' + path, path.rsplit('/', 1)[-1], size, mtime,
                        (lambda fs=fs, ino=ino: fs.file(ino)), True)
    elif k == 'iso9660':
        iso = Iso(f)
        for path, size, lba in iso.walk():
            yield Entry(loc + '!' + path, path.rsplit('/', 1)[-1], size, None,
                        (lambda iso=iso, lba=lba, size=size: iso.file(lba, size)), True)
    # else: nothing this reads (a .bin of data, a UDF-only DVD): no entries, no error

def walk_tar(f, loc, seekable):
    """Entries of a tar stream.  Members can only be opened while the walk is at them (the stream
    moves on), so each Entry's data is read when the caller asks, during the iteration."""
    if seekable:
        t = tarfile.open(fileobj=f, mode='r:')
        for m in t:
            if m.isfile():
                yield Entry(loc + '!/' + m.name.lstrip('./'), m.name.rsplit('/', 1)[-1], m.size,
                            m.mtime, (lambda m=m: buffered(SubFile(f, m.offset_data, m.size))), True)
    else:
        t = tarfile.open(fileobj=f, mode='r|')
        for m in t:
            if m.isfile():
                yield Entry(loc + '!/' + m.name.lstrip('./'), m.name.rsplit('/', 1)[-1], m.size,
                            m.mtime, (lambda m=m: t.extractfile(m)), False)

def walk_zip(path_or_f, loc):
    z = zipfile.ZipFile(path_or_f)
    for i in z.infolist():
        if not i.is_dir():
            yield Entry(loc + '!/' + i.filename, i.filename.rsplit('/', 1)[-1], i.file_size, None,
                        (lambda i=i: z.open(i)), False)

def walk_7z(path, loc):
    if not SEVENZ:
        raise ValueError('7z.exe not found (needed for rar / 7z)')
    out = subprocess.run([SEVENZ, 'l', '-slt', '-ba', path], capture_output=True).stdout.decode('utf-8', 'replace')
    cur = {}
    for line in out.splitlines() + ['']:
        if not line.strip():
            if cur.get('Path') and cur.get('Folder') != '+' and 'D' not in cur.get('Attributes', ''):
                p = cur['Path'].replace('\\', '/')
                size = int(cur.get('Size') or 0)
                yield Entry(loc + '!/' + p, p.rsplit('/', 1)[-1], size, None,
                            (lambda p=p: _7z_member(path, p)), False)
            cur = {}
        elif ' = ' in line:
            k, v = line.split(' = ', 1)
            cur[k.strip()] = v

def _7z_member(path, member):
    r = subprocess.run([SEVENZ, 'e', '-so', path, member], capture_output=True)
    return io.BytesIO(r.stdout)

def file_entry(path):
    """An Entry for a file on disk."""
    st = os.stat(path)
    p = path.replace('\\', '/')
    return Entry(p, p.rsplit('/', 1)[-1], st.st_size, st.st_mtime, (lambda: open(path, 'rb')), True)

def list_dir(top, skip=None):
    """(directory, [Entry...]) for every directory under top, files only, sorted by name.
    skip(path) -> True leaves a directory out.  os.scandir gives sizes with the listing, so this
    costs one round trip per directory over SMB."""
    stack = [top]
    while stack:
        d = stack.pop()
        try:
            it = sorted(os.scandir(d), key=lambda e: e.name)
        except OSError:
            continue
        files = []
        subdirs = []
        for e in it:
            try:
                if e.is_dir(follow_symlinks=False):
                    if not (skip and skip(e.path.replace('\\', '/'))):
                        subdirs.append(e.path)
                elif e.is_file(follow_symlinks=False):
                    st = e.stat()
                    p = e.path.replace('\\', '/')
                    files.append(Entry(p, e.name, st.st_size, st.st_mtime,
                                       (lambda p=e.path: open(p, 'rb')), True))
            except OSError:
                pass
        stack.extend(reversed(subdirs))
        yield d.replace('\\', '/'), files

def open_container(ent):
    """(kind, iterator of Entries) for an Entry that is a container, or (None, None).  An entry
    that can't seek (a member of a compressed tar) is opened once: its head is sniffed and then
    read again from a Prepended stream."""
    f = ent.open()
    head = f.read(0x8800)
    kind = container_kind(ent.name, head)
    if kind is None:
        f.close()
        return None, None
    if ent.seekable:
        f.close()
        return kind, _iter_container(ent, kind)
    return kind, _iter_stream(buffered(Prepended(head, f)), ent, kind)

def no_efs(head):
    """A disk image whose SGI volume header has no EFS partition (an XFS disk): nothing here can
    read it, so don't decompress gigabytes of it (an XFS dd image of 16 GB, 2026-11-14)."""
    if len(head) < 512 or struct.unpack('>I', head[:4])[0] != 0x0be5a941:
        return False
    parts = [struct.unpack('>III', head[0x138 + 12 * i:0x138 + 12 * i + 12]) for i in range(16)]
    return not any(p[2] in (5, 7) and p[0] for p in parts)

def _inner_kind(ent, head):
    inner = container_kind(ent.name[:-3] if ent.name.lower().endswith('.gz') else ent.name, head)
    if inner == 'image' and no_efs(head):
        raise ValueError('a compressed disk image with no EFS partition (XFS is not read)')
    return inner

def _iter_stream(stream, ent, kind):
    tmp = None
    d = None
    try:
        if kind == 'tar':
            yield from walk_tar(stream, ent.loc, False)
            return
        if kind.startswith('compressed:'):
            d = _decompress(stream, kind.split(':')[1])
            dhead = d.read(0x8800)
            inner = _inner_kind(ent, dhead)
            ds = buffered(Prepended(dhead, d))
            if inner == 'tar':
                yield from walk_tar(ds, ent.loc, False)
                return
            if inner is None:
                return
            stream, kind = ds, inner
        tmp = _tmpcopy(stream)                       # an image, zip or rar needs to seek
        sub = Entry(ent.loc, ent.name, os.path.getsize(tmp), None, (lambda: open(tmp, 'rb')), True)
        yield from _iter_container_at(sub, kind, ent.loc, path=tmp)
    finally:
        if d is not None:
            d.close()
        stream.close()
        if tmp:
            try:
                os.unlink(tmp)
            except OSError:
                pass

def _iter_container(ent, kind):
    tmp = None
    try:
        if kind.startswith('compressed:'):
            ck = kind.split(':')[1]
            with ent.open() as f:
                d = _decompress(f, ck)
                try:
                    head = d.read(0x8800)
                finally:
                    d.close()
            inner = _inner_kind(ent, head)
            if inner is None:                    # a compressed file of something else: done
                return
            with ent.open() as f:
                d = _decompress(f, ck)
                try:
                    if inner == 'tar':
                        yield from walk_tar(d, ent.loc, False)
                        return
                    tmp = _tmpcopy(d)            # a compressed image or zip: it has to seek
                finally:
                    d.close()
            sub = Entry(ent.loc, os.path.basename(tmp), os.path.getsize(tmp), None,
                        (lambda: open(tmp, 'rb')), True)
            yield from _iter_container_at(sub, inner, ent.loc, path=tmp)
            return
        yield from _iter_container_at(ent, kind, ent.loc)
    finally:
        if tmp:
            try:
                os.unlink(tmp)
            except OSError:
                pass

def _iter_container_at(ent, kind, loc, path=None):
    tmp = None
    try:
        if kind == 'image':
            f = ent.open()
            if not ent.seekable:
                tmp = _tmpcopy(f)
                f.close()
                f = open(tmp, 'rb')
            yield from walk_image(f, loc)
        elif kind == 'tar':
            f = ent.open()
            yield from walk_tar(f, loc, ent.seekable)
        elif kind == 'zip':
            f = ent.open()
            if not ent.seekable:
                tmp = _tmpcopy(f)
                f.close()
                f = open(tmp, 'rb')
            yield from walk_zip(f, loc)
        elif kind == '7z':
            if path is None and ent.seekable and os.path.exists(ent.loc):
                path = ent.loc
            if path is None:
                with ent.open() as f:
                    tmp = _tmpcopy(f)
                path = tmp
            yield from walk_7z(path, loc)
    finally:
        if tmp:
            try:
                os.unlink(tmp)
            except OSError:
                pass
