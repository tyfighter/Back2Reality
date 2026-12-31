# mpgpack.py: what a program gets from venice JIT's host reads, worked out offline, on getest's made-up
# pixels (no graphics card, no emulator; tools/re/hleprobe.py's "reads" probes).
#
# The GEs answer a host read through the MPG's packer (GE registers 0x20-0x31; docs/re-gef.md "The
# packer"), and what venice JIT's GEs put into it isn't the pixels: the CP's entries name them, each by
# its place (docs/re-raster.md "The readback path"), and sys/mpg.asm looks the pixel up when the store
# comes.  getest has no MPG board and no frame buffer, so here are both: Packer is sys/mpg.asm's
# pk_store, and pixel_of the lookup (pk_ref, and gfx/raster.asm raster_snap_pixel), in the pixels that
# GETEST_FAKEFB=1 makes up (hlereads.py pix), from the buffer the read's raster registers name
# (raster.asm pmode, raster_read_kind).
#
#   resolve(MPGF, RAST, N) -> MPGF's records, each packer store replaced by the host words it sends out
#
# The Onyx's board has a packer of its own, at other registers (FcgPacker: sys/fcg.asm's fcg_pk_config
# and fcg_pk_pixel), and what the GEs put into it is the same: resolve(..., onyx=True).
#
# MPGF is getest -r's GETEST_MPGF file (the GEs' MPG-side stores), RAST its .rast, N the pixel transfers
# (u.hi FF) at their end to resolve.  A depth or stencil read's entries are values, not places
# (raster.asm raster_read_entry), and pass as they are.
#
# A host word's bits that no pixel went into keep what the packer's buffer held in the hardware
# (docs/re-gef.md "Two word buffers").  Here they are 0, as venice HLE leaves them: a program has no
# use for them.
import os, struct, sys
sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
import hlereads

MARK, MPG = 0xFFFFFFFB, 0xFFFFFFFD               # getest's records (gfx/test/getest.asm)
BITS = (1, 4, 8, 12, 16, 24, 32, 32)             # ComponentSize (7: not seen)
M32 = 0xffffffff

def swap(v): return int.from_bytes(v.to_bytes(4, 'little'), 'big')

class Packer:
    """sys/mpg.asm's packer, registers as at power-up.  store() -> the host words a store sends out;
    pixel: what an input names, for the current read (pixel_of), or None (an input is the pixel)."""
    def __init__(self):
        self.reg = {0x24: 5, 0x25: 0, 0x26: 0, 0x27: 0, 0x28: 0, 0x29: M32, 0x2a: 6, 0x2b: 0, 0x2c: 0, 0x30: 3, 0x31: 2}
        self.word, self.put, self.cur, self.pos = [0, 0], [0, 0], 0, 0    # (two buffers; the bits put)
        self.low, self.pixel, self.out = None, None, []

    def store(self, reg, v, high, code):
        self.out = []
        if reg == 0x20:
            if code == 1: v = (v >> 4 & 0xfff) | (v >> 20) << 12         # (C12p4RGBA: two fields)
            elif high: v &= 0xffff
            if high:
                v = v << (24 if code == 1 else 32) | (self.low or 0)
                self.low = None
                self.input(self.pixel(v) if code == 1 and self.pixel else v)
            else:
                self.pending(); self.low = v
            return self.out
        self.pending()
        if high: return self.out
        if reg == 0x21: self.pos, self.cur, self.put = self.reg[0x2b] & 31, self.reg[0x2c] & 1, [0, 0]
        elif reg == 0x22:
            if self.put[self.cur]: self.emit()
            self.pos = 0
        elif reg in self.reg: self.reg[reg] = v
        return self.out

    def pending(self):
        if self.low is not None: v, self.low = self.low, None; self.input(v)

    def input(self, v):
        """One 48-bit input: Comp 0-3 in turn, up to the first 0"""
        trunc, n = self.reg[0x28] & 3, BITS[self.reg[0x2a] & 7]
        for k in range(4):
            c = self.reg[0x24 + k] & 7
            if not c: break
            if c > 5: continue
            f = (v & M32 if not trunc else v & 0xfff) if c == 5 else v >> 12 * (c - 1) & 0xfff
            f = (f, f >> 8, f >> 4, f << 4 | f >> 8)[trunc] & self.reg[0x29] & ((1 << n) - 1)
            self.component(f, n)

    def component(self, f, n):
        """The n bits f into the words, those past the end of one at the start of the next"""
        left = 32 - self.pos
        if n <= left: self.bits(f, n)
        elif self.reg[0x2c] & 1: self.bits(f & ((1 << left) - 1), left); self.bits(f >> left, n - left)
        else: self.bits(f >> (n - left), left); self.bits(f & ((1 << (n - left)) - 1), n - left)

    def bits(self, f, n):
        sh = self.pos if self.reg[0x2c] & 1 else 32 - self.pos - n
        m = ((1 << n) - 1) << sh
        self.word[self.cur] = self.word[self.cur] & ~m | f << sh
        self.put[self.cur] |= m
        self.pos += n
        if self.pos == 32: self.emit(); self.pos = 0; self.cur ^= 1

    def emit(self):
        v, end, unit = self.word[self.cur] & self.put[self.cur], self.reg[0x30] & 3, self.reg[0x31] & 3
        self.put[self.cur] = 0
        if end < 2: v = swap(v) if unit == 0 else (v << 16 | v >> 16) & M32 if unit == 1 else v
        self.out.append(swap(v) if end in (1, 2) else v)

class FcgPacker(Packer):
    """The Onyx's (docs/ip19.md): in each of up to four cycles NIBSEL picks eight nibbles of the input
    (12 zeros, 13 ones), and SIZE says how many bits of them go out."""
    SAME = {0x34: (0x2c, None), 0x36: (0x2b, None), 0x37: (0x30, (3, 2, 0, 1)), 0x38: (0x31, None)}    # (the
                                                 # registers the two share: the MPG's, and its values)
    def __init__(self):
        Packer.__init__(self)
        self.nib, self.size, self.used, self.last, self.cycle = [0] * 4, [0] * 4, 0, 0, 0

    def store(self, reg, v, high, code):
        if reg <= 0x22 or high:
            if reg == 0x21 and not high: self.pending(); self.cycle = 0
            return Packer.store(self, reg, v, high, code)
        self.out = []
        self.pending()
        if 0x2a <= reg <= 0x2d: self.nib[reg - 0x2a] = v
        elif 0x30 <= reg <= 0x33: self.size[reg - 0x30] = v & 15
        elif reg == 0x2e: self.last = v & 3
        elif reg == 0x2f: self.used = v & 15
        elif reg == 0x35:                                                # (all of it in one word)
            self.size = [v >> 4 * k & 15 for k in range(4)]
            self.reg[0x2c], self.used, self.last = v >> 16 & 1, v >> 20 & 15, v >> 24 & 3
        elif reg in self.SAME:
            r, values = self.SAME[reg]
            self.reg[r] = values[v & 3] if values else v
        return self.out

    def input(self, v):
        v |= 0xf << 52
        while True:
            c, z = self.cycle, self.size[self.cycle]
            f = sum((v >> 4 * (self.nib[c] >> 4 * k & 15) & 15) << 4 * k for k in range(8))
            if 1 <= z <= 4: self.component(f >> z - 1 & 1, 1)
            elif z: n = min(4 * z - 16, 32); self.component(f & ((1 << n) - 1), n)
            self.cycle = 0 if c == self.last else c + 1
            if c == self.last or self.used >> c & 1: break

def regs_at(rast, at):
    """The raster registers a read goes by, as the stream has them at byte at: its last word to each"""
    def last(r):
        tag = struct.pack('<I', 0x0d7f0000 | r); i = at + 8
        while True:
            i = rast.rfind(tag, 0, i)
            if i < 0: return 0
            if i % 8 == 0: return struct.unpack_from('<I', rast, i + 4)[0]
            i += 3
    return {r: last(r) for r in (0x8000, 0x8005, 0x800e, 0x800f, 0x8040)}

def pixel_of(g):
    """What a read's entries name under the registers g -> a function of one entry (a 48-bit input of the
    packer), or None when they are the depth's or the stencil's values"""
    r8000, r8005, r8040 = g[0x8000], g[0x8005], g[0x8040]
    if not r8040 & 2 or (r8005 & 0xfff and not (r8005 >> 12 ^ r8005) & 63): return None   # (raster_read_kind)
    band = int(not r8040 & 1) if r8000 & 0x3f000000 or (r8000 & 0x4000 and r8040) else 0  # (pmode: rbuf)
    plane = None
    if r8000 >> 21 & 7 < 2 and r8040 >> 28 == 3:                                          # (pmode: pl_a)
        plane = ('OVERLAY0' if g[0x800f] >> 20 & 0xff else 'OVERLAY1' if g[0x800e] & 0xff else
                 'UNDERLAY' if g[0x800e] >> 12 & 0xff and not r8040 & 1 else 'POPUP')
    def fields(x, y):
        if x >= hlereads.FB_W or y >= hlereads.FB_H: return 0
        if plane: return hlereads.val(plane, hlereads.pix(x, y, 4))
        r, gr, b, a = hlereads.pix(x, y, band)                                            # (raster_snap_pixel)
        return r & 0xfff | gr << 12 | b << 24 | a >> 4 << 36                              # (r names its source above that)
    def named(v):                                                                         # (pk_ref)
        f = [v >> 12 * k & 0xfff for k in range(4)]
        if f[3] != 0xffe: return v
        if f[2] >> 8 == 0xe:
            return v if (f[1] >> 4 ^ f[2]) & 15 else fields(f[1] >> 4 | (f[2] >> 4 & 15) << 8, f[0])
        p = fields(f[2], f[1])
        if f[0] == 0xfff: return p
        return p & ~0xfff | ((p & 0xfff) * (f[0] & -f[0]) & f[0])
    return named

def resolve(mpgf, rast, n, onyx=False):
    """See the top.  mpgf, rast: the files' bytes -> a list of (record kind, register, value)"""
    pk, last, ff = (FcgPacker(), 0x38, 0x180) if onyx else (Packer(), 0x31, 0x1ff)
    reads, i = [], len(rast)
    while len(reads) < n:                        # the reads for the CP: 0x4194 with bit 3, 0x4196 = 1
        i = rast.rfind(b'\x94\x41\x7f\x0d', 0, i)
        if i < 0: raise ValueError('%d reads in the stream, not %d' % (len(reads), n))
        if i % 8 == 0 and rast[i + 4] & 8: reads.insert(0, regs_at(rast, i))
    out, at = [], 0
    go = sum(1 for p in range(0, len(mpgf), 16) if struct.unpack_from('<2I', mpgf, p) == (MARK, ff)) - n
    for k, reg, v, hc in struct.iter_unpack('<4I', mpgf):
        if k == MARK:
            if reg == ff:
                if go: go -= 1
                else: pk.pixel = pixel_of(reads[at]); at += 1
            out.append((k, reg, v))
        elif 0x20 <= reg & 0xff <= last: out += [(MPG, 0x60, w) for w in pk.store(reg & 0xff, v, hc & 1, hc >> 8 & 0xff)]
        else: out.append((k, reg, v))
    return out
