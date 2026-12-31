# pdbsyms.py -- the symbols of a build/*.pdb, in pure Python: name -> [(object, section, offset)].
#
#   python tools/pdbsyms.py build/b2r.pdb [NAME...]        list them, or look some up
#
# NASM's -g (CodeView) and MSVC link.exe's /debug write every label, not just the global ones, so a
# module's own .bss variables (vk.asm's rb_ptr, raster.asm's rc_x0) are here.  That is why the live
# reader (tools/livestate.py) needs no help from the emulator.  Local names aren't unique across
# modules (seen, tmp, rect), hence the object name with each: look up "raster:seen".
#
# The format is LLVM's "PDB File Format" notes.  MSF: a superblock, then the file cut into blocks;
# the stream directory says which blocks make each numbered stream.
#   stream 1  the PDB info: version, signature, age, GUID.  The GUID and age are what an image's
#             debug directory (its RSDS record) names, so an image and a PDB can be matched.
#   stream 3  the DBI: the modules, each with its symbol stream, and the stream of public and global
#             symbol records.
# A symbol record is u16 length, u16 kind, then by kind; only the kinds with an address are kept.
import struct
import sys

MAGIC = b'Microsoft C/C++ MSF 7.00\r\n\x1aDS\0\0\0'

# record kinds with an address: kind -> where in the record (after length and kind) the offset and
# section are, and where the name starts
S_LABEL32 = 0x1105      # offset, section, flags (1), name
S_LDATA32 = 0x110C      # type, offset, section, name
S_GDATA32 = 0x110D
S_PUB32 = 0x110E        # flags, offset, section, name
S_LPROC32 = 0x110F      # parent, end, next, length, dbg start, dbg end, type, offset, section, flags, name
S_GPROC32 = 0x1110
LAYOUT = {S_LABEL32: (0, 4, 7), S_LDATA32: (4, 8, 10), S_GDATA32: (4, 8, 10), S_PUB32: (4, 8, 10),
          S_LPROC32: (28, 32, 35), S_GPROC32: (28, 32, 35)}


class Pdb:
    def __init__(self, path):
        self.path = path
        with open(path, 'rb') as f:
            self.data = f.read()
        d = self.data
        if d[:len(MAGIC)] != MAGIC:
            raise ValueError('%s is not a PDB (MSF 7.00)' % path)
        self.bs, _, _, dirbytes, _, mapblock = struct.unpack_from('<6I', d, len(MAGIC))
        nblocks = (dirbytes + self.bs - 1) // self.bs
        dirblocks = struct.unpack_from('<%dI' % nblocks, d, mapblock * self.bs)
        directory = b''.join(d[b * self.bs:(b + 1) * self.bs] for b in dirblocks)[:dirbytes]
        nstreams = struct.unpack_from('<I', directory, 0)[0]
        sizes = struct.unpack_from('<%dI' % nstreams, directory, 4)
        p = 4 + 4 * nstreams
        self.streams = []
        for s in sizes:
            if s == 0xffffffff:
                s = 0
            n = (s + self.bs - 1) // self.bs
            self.streams.append((s, struct.unpack_from('<%dI' % n, directory, p)))
            p += 4 * n
        info = self.stream(1)
        self.age = struct.unpack_from('<I', info, 8)[0]
        self.guid = bytes(info[12:28])
        self._symbols = None
        self.modules = [name for name, _, _ in self._modules()]     # the object files' paths, as linked

    def _modules(self):
        """the DBI's modules: (the object file, its symbol stream, the symbols' bytes in it)"""
        dbi = self.stream(3)
        # 64 fixed bytes (the symbol stream at 34, its bytes at 36), two names, align 4
        p, end = 64, 64 + struct.unpack_from('<i', dbi, 24)[0]
        while p < end:
            modstream = struct.unpack_from('<H', dbi, p + 34)[0]
            symbytes = struct.unpack_from('<I', dbi, p + 36)[0]
            q = dbi.index(b'\0', p + 64)
            yield dbi[p + 64:q].decode('latin-1'), modstream, symbytes
            q = dbi.index(b'\0', q + 1)
            p = (q + 1 + 3) & ~3

    def pieces(self):
        """what the linker took: each piece's (object file, section (from 1), section flags, bytes)."""
        dbi = self.stream(3)
        modules, pieces = struct.unpack_from('<2i', dbi, 24)    # their bytes; the pieces after a version
        for sec, size, flags, mod in struct.iter_unpack('<H6x2IH10x', dbi[68 + modules:64 + modules + pieces]):
            yield self.modules[mod], sec, flags, size

    def stream(self, i):
        size, blocks = self.streams[i]
        return b''.join(self.data[b * self.bs:(b + 1) * self.bs] for b in blocks)[:size]

    def _records(self, s, start, module, out):
        p = start
        end = len(s)
        while p + 4 <= end:
            length, kind = struct.unpack_from('<HH', s, p)
            if length < 2:
                break
            layout = LAYOUT.get(kind)
            if layout:
                body = p + 4
                off = struct.unpack_from('<I', s, body + layout[0])[0]
                seg = struct.unpack_from('<H', s, body + layout[1])[0]
                name = s[body + layout[2]:p + 2 + length].split(b'\0', 1)[0].decode('latin-1')
                if name and seg:
                    out.setdefault(name, set()).add((module, seg, off))
            p += length + 2

    def symbols(self):
        """name -> sorted list of (object file's base name or '', section (from 1), offset)."""
        if self._symbols is not None:
            return self._symbols
        out = {}
        symrec = struct.unpack_from('<H', self.stream(3), 20)[0]
        for name, modstream, symbytes in self._modules():
            base = name.replace('\\', '/').rsplit('/', 1)[-1].rsplit('.', 1)[0]
            if modstream != 0xffff and symbytes > 4:
                # (a module's stream: a u32 signature, then its records)
                self._records(self.stream(modstream)[:symbytes], 4, base, out)
        if symrec != 0xffff:
            self._records(self.stream(symrec), 0, '', out)
        self._symbols = {k: sorted(v) for k, v in out.items()}
        return self._symbols


if __name__ == '__main__':
    pdb = Pdb(sys.argv[1])
    syms = pdb.symbols()
    print('# guid %s age %d, %d names' % (pdb.guid.hex(), pdb.age, len(syms)))
    for name in (sys.argv[2:] or sorted(syms)):
        for mod, seg, off in syms.get(name, []):
            print('%-32s %-12s %2d:%08x' % (name, mod, seg, off))
