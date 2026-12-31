"""
ttf.py - read a TrueType font, measure text in it and cut out the glyphs a document uses

Used by mkmanual.py; needs nothing but Python. Font(PATH) reads the character map, the advance
widths and the pair kerning ('kern' table, format 0); use(CH) gives a glyph a number in the subset;
subset() returns the bytes of a font file that holds only those glyphs, for embedding in a PDF as
a CIDFontType2 with an identity mapping.
"""
import struct

ARGS_ARE_WORDS, HAVE_SCALE, MORE, XY_SCALE, TWO_BY_TWO = 0x1, 0x8, 0x20, 0x40, 0x80
KEEP = ('cvt ', 'fpgm', 'prep')                 # the hinting programs go along unchanged


class Font:
    def __init__(self, path):
        b = self.b = open(path, 'rb').read()
        self.t = {}
        for i in range(struct.unpack('>H', b[4:6])[0]):
            tag, _, off, n = struct.unpack('>4sIII', b[12 + 16 * i:28 + 16 * i])
            self.t[tag.decode()] = (off, n)
        head, hhea = self.t['head'][0], self.t['hhea'][0]
        self.upm = struct.unpack('>H', b[head + 18:head + 20])[0]
        self.bbox = struct.unpack('>4h', b[head + 36:head + 44])
        self.longloca = struct.unpack('>h', b[head + 50:head + 52])[0]
        self.asc, self.desc = struct.unpack('>hh', b[hhea + 4:hhea + 8])
        self.nhm = struct.unpack('>H', b[hhea + 34:hhea + 36])[0]
        self.italic = struct.unpack('>i', b[self.t['post'][0] + 4:self.t['post'][0] + 8])[0] / 65536
        os2 = self.t['OS/2'][0]
        self.cap = struct.unpack('>h', b[os2 + 88:os2 + 90])[0]
        self.name = self._psname()
        self.cmap = self._cmap()
        self.kern = self._kern()
        self.new = {0: 0}                       # glyph -> its number in the subset
        self.uni = {}                           # number in the subset -> character

    def _psname(self):
        b, o = self.b, self.t['name'][0]
        _, n, so = struct.unpack('>3H', b[o:o + 6])
        for i in range(n):
            p, _, _, nid, ln, off = struct.unpack('>6H', b[o + 6 + 12 * i:o + 18 + 12 * i])
            if nid == 6 and p == 3:
                return b[o + so + off:o + so + off + ln].decode('utf-16-be')
        return 'Font'

    def _cmap(self):
        b, o = self.b, self.t['cmap'][0]
        best = None
        for i in range(struct.unpack('>H', b[o + 2:o + 4])[0]):
            off = o + struct.unpack('>I', b[o + 8 + 8 * i:o + 12 + 8 * i])[0]
            fmt = struct.unpack('>H', b[off:off + 2])[0]
            if fmt == 4 and best is None or fmt == 12:
                best = (fmt, off)
        fmt, q = best
        m = {}
        if fmt == 12:
            for i in range(struct.unpack('>I', b[q + 12:q + 16])[0]):
                s, e, g = struct.unpack('>III', b[q + 16 + 12 * i:q + 28 + 12 * i])
                for c in range(s, e + 1):
                    m[c] = g + c - s
            return m
        n = struct.unpack('>H', b[q + 6:q + 8])[0] // 2
        arr = lambda k: struct.unpack('>%dH' % n, b[q + 14 + 2 * k * n + (2 if k else 0):
                                                    q + 14 + 2 * (k + 1) * n + (2 if k else 0)])
        end, start, delta, ro = arr(0), arr(1), arr(2), arr(3)
        for i in range(n):
            for c in range(start[i], min(end[i], 0xfffe) + 1):
                g = c + delta[i]
                if ro[i]:
                    a = q + 16 + 6 * n + 2 * i + ro[i] + 2 * (c - start[i])
                    g = struct.unpack('>H', b[a:a + 2])[0]
                    g = g + delta[i] if g else 0
                if g & 0xffff:
                    m[c] = g & 0xffff
        return m

    def _kern(self):
        k = {}
        if 'kern' not in self.t:
            return k
        b, o = self.b, self.t['kern'][0]
        q = o + 4
        for _ in range(struct.unpack('>H', b[o + 2:o + 4])[0]):
            _, ln, cov, n = struct.unpack('>4H', b[q:q + 8])
            if cov >> 8 == 0 and cov & 1:
                for i in range(n):
                    l, r, v = struct.unpack('>HHh', b[q + 14 + 6 * i:q + 20 + 6 * i])
                    k[l, r] = v
            q += 14 + 6 * n                     # (the length field overflows on large tables)
        return k

    def has(self, ch):
        return ord(ch) in self.cmap

    def adv(self, g):
        o = self.t['hmtx'][0] + 4 * min(g, self.nhm - 1)
        return struct.unpack('>H', self.b[o:o + 2])[0]

    def width(self, s, kern=True):
        """the width of a string in thousandths of the font size"""
        g = [self.cmap.get(ord(c), 0) for c in s]
        w = sum(self.adv(x) for x in g)
        if kern and self.kern:
            w += sum(self.kern.get(p, 0) for p in zip(g, g[1:]))
        return w * 1000 / self.upm

    def use(self, ch):
        """the subset's number for a character's glyph"""
        g = self.cmap.get(ord(ch), 0)
        if g not in self.new:
            self.new[g] = len(self.new)
        self.uni.setdefault(self.new[g], ch)
        return self.new[g]

    def pair(self, a, b):
        """the kerning between two characters, in thousandths"""
        if not self.kern:
            return 0
        return self.kern.get((self.cmap.get(ord(a), 0), self.cmap.get(ord(b), 0)), 0) \
            * 1000 / self.upm

    def _glyph(self, g):
        o = self.t['loca'][0]
        if self.longloca:
            s, e = struct.unpack('>II', self.b[o + 4 * g:o + 4 * g + 8])
        else:
            s, e = (2 * x for x in struct.unpack('>HH', self.b[o + 2 * g:o + 2 * g + 4]))
        q = self.t['glyf'][0]
        return self.b[q + s:q + e]

    def _parts(self, d):
        """the offsets of a composite glyph's component numbers"""
        out, q, more = [], 10, True
        while more:
            fl = struct.unpack('>H', d[q:q + 2])[0]
            out.append(q + 2)
            q += 4 + (4 if fl & ARGS_ARE_WORDS else 2)
            q += 2 if fl & HAVE_SCALE else 4 if fl & XY_SCALE else 8 if fl & TWO_BY_TWO else 0
            more = fl & MORE
        return out

    def widths(self):
        """the advance widths of the subset's glyphs, in thousandths"""
        old = sorted(self.new, key=self.new.get)
        return [self.adv(g) * 1000 / self.upm for g in old]

    def subset(self):
        order, data = list(sorted(self.new, key=self.new.get)), []
        i = 0
        while i < len(order):                   # a composite's parts join the end of the list
            d = bytearray(self._glyph(order[i]))
            if d and struct.unpack('>h', d[:2])[0] < 0:
                for q in self._parts(d):
                    g = struct.unpack('>H', d[q:q + 2])[0]
                    if g not in self.new:
                        self.new[g] = len(self.new)
                        order.append(g)
                    d[q:q + 2] = struct.pack('>H', self.new[g])
            data.append(bytes(d) + b'\0' * (-len(d) % 4))
            i += 1
        loca, pos = [], 0
        for d in data:
            loca.append(pos)
            pos += len(d)
        loca.append(pos)
        n = len(data)
        hmtx, o = b'', self.t['hmtx'][0]
        for g in order:
            if g < self.nhm:
                lsb = self.b[o + 4 * g + 2:o + 4 * g + 4]
            else:
                q = o + 4 * self.nhm + 2 * (g - self.nhm)
                lsb = self.b[q:q + 2]
            hmtx += struct.pack('>H', self.adv(g)) + lsb
        raw = lambda t: self.b[self.t[t][0]:self.t[t][0] + self.t[t][1]]
        head = bytearray(raw('head'))
        head[8:12] = b'\0' * 4
        head[50:52] = struct.pack('>h', 1)
        hhea = bytearray(raw('hhea'))
        hhea[34:36] = struct.pack('>H', n)
        maxp = bytearray(raw('maxp'))
        maxp[4:6] = struct.pack('>H', n)
        tabs = {'head': bytes(head), 'hhea': bytes(hhea), 'maxp': bytes(maxp), 'hmtx': hmtx,
                'loca': struct.pack('>%dI' % (n + 1), *loca), 'glyf': b''.join(data)}
        tabs.update((t, raw(t)) for t in KEEP if t in self.t)
        return _pack(tabs)


def _sum(d):
    d += b'\0' * (-len(d) % 4)
    return sum(struct.unpack('>%dI' % (len(d) // 4), d)) & 0xffffffff


def _pack(tabs):
    n = len(tabs)
    e = n.bit_length() - 1
    out = struct.pack('>I4H', 0x10000, n, 16 << e, e, 16 * n - (16 << e))
    pos, body = 12 + 16 * n, b''
    for t in sorted(tabs):
        d = tabs[t]
        out += struct.pack('>4sIII', t.encode(), _sum(d), pos + len(body), len(d))
        body += d + b'\0' * (-len(d) % 4)
    return out + body
