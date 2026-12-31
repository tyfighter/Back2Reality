# hlereads.py SEQ [--all]: what venice HLE answered to each host read (u.hi 87, and IRIS GL's
# rectread, u.hi 80, since 2026-12-06, readpixels and readRGB, u.hi 81 and 82, since 2026-12-17;
# answered at u.hi FF: gfx/hle.asm h_pixgo, gfx/hlex.asm hx_read), from a getest run with
# GETEST_HLE=1, GETEST_FAKEFB=1 and GETEST_HLESEQ=SEQ (the Crimson's and the 4D/480's command
# numbers only: SEQ has the Onyx's own, and they aren't looked up here):
#
#   GETEST_HLE=1 GETEST_FAKEFB=1 GETEST_HLESEQ=x.seq build/getest.exe -r TRACE x.rast [BYTE]
#   python tools/re/hlereads.py x.seq
#
# With GETEST_FAKEFB getest's vk_read_fb makes up pixels that say where they are (gfx/test/
# getest.asm: R = src << 12 | (x & 0xFF) << 4 | (y & 0xF), G = (y & 0xFF) << 4, B = src << 4, A =
# x >> 8 | (y >> 8) << 4 | src << 8), so an answer names the buffer, the rows and the columns it
# was read from.  Each answer (the 0x60 stores between rdata's clear of word 0 and its flag; while
# p.hi 11's buffer is open, the kernel's DMA read, all the 0x60 stores after u.hi FF: gfx/hle.asm
# dma_read, at most the count and one more word, "DMA" on its line) is
# matched against the read modes hx_read can have: the buffer (vk_read_fb's source 0, 1, 3 the
# depth, or 4 the plane words), the origin added to u.hi 87's x and y (none, or the bank's window,
# p.hi 1D), the row order (bottom first, or top first), what a pixel holds (INDEX; INDEXF, the
# index as a float: OpenGL's GL_COLOR_INDEX floats, since 2026-12-04; POPUP, ABGR, RGBA, DEPTH,
# DEPTHF: the depth as ge.u's float, OpenGL's GL_DEPTH_COMPONENT reads since 2026-12-04; OVERLAY0,
# OVERLAY1 and UNDERLAY, the overlay's banks and the underlay from the plane words, IRIS GL's reads
# in OVERDRAW and UNDERDRAW since 2026-12-06) and its bits (8, 16, 32; a rectread's 16 alone),
# or for the X server's ReadDisplay (u.lo C7 {6, w} before the read, until {6, 0xFFFE} or a GC's
# select, u.lo C3: gfx/hlex.asm rd_raw) "RAW w", pixel word w of each pixel from the four bands
# (sources 0, 1, 3 and 4: raw() below, as gfx/raster.asm raw_word and raster.c snap_fields make
# it, with no display tables: getest's), and zeros before the first {6, w} ("RAW -"),
# or for an OpenGL read whose format and type (u.hi 7C 0x0D, 0x0E) hx_read packs as GL does
# (RDK_GL, 2026-12-04: GL_RGB, GL_ALPHA, GL_RED .. GL_BLUE, GL_STENCIL_INDEX, and GL_ABGR_EXT and
# GL_RGBA as shorts; every other type, and the depth as integers, since 2026-12-22) "GL fmt/bits",
# its components packed: the first mode that gives the answer word for word.  A read through the
# GEs' float path (u.hi 86, 2026-12-04: hx_read's RDK_FLOAT) is matched against "GLF fmt/bits": each
# channel c 4097 / 2^24, u.hi 8F's scale and bias in single precision, L = R + G + B, clamped to
# [0, 1], then a float, or an integer: the 12 bits min(4095, floor(v 4096)), v x 0x3EFFFFFF for a
# signed type, in 8, 16 or 32 bits (MAP_COLOR's maps aren't modelled here: such a read is marked).
# "signed", "unsigned" and "float" name the types that aren't the first ones' (unsigned bytes and
# shorts; GLF's floats).  readpixels' and readRGB's words name no place (the row begins at the character
# position): their line has the count they answer and the place their pixels name (span_at), and
# their values are checked against venice JIT's, word by word, by the probes rp1-rp3 (hleprobe.py).
# Alpha is the alpha planes' 12 bits, the made-up A's bits 15:4, as hx_read takes them
# (since 2026-12-06: all ones before), and POPUP the plane words' B bits 15:14 (src 4: 0 in the
# made-up pixels, whose B says only the source).  Runs of reads in one bank with the
# same size and match are printed as one line, with the state the bank had at the run's first read:
# u.hi A2's word 7 (IRIS GL's read bank, -1 the depth), its draw mode, the colour mode (u.hi 37),
# PM_SIZE and PM_TTOB, the read format and type (u.hi 7C 0x0D / 0x0E), OpenGL's bank on display
# (p.hi 37 / 39) and the window's origin.  A read no mode explains is printed with its first words.
# Rows and columns are read modulo 256 (an 8-bit index's modulo 16), so a one-row read can't tell
# the row orders apart, an 8- or 16-bit ABGR or RGBA pixel (one or two channels) can't tell the
# buffer or the rows, and a read wholly left or right of the screen (zeros) matches the first mode
# tried (the run's before it).  A row off the screen is row y mod 1024 (the RE's, hx_read: below
# since 2026-12-01, above since 2026-12-02).
# --all prints every read.
import sys, os, collections, struct
sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
from common import f32, f2b, b2f

FB_W, FB_H = 1280, 1024
DSCL, DBIAS = 0x2F804028, 0x3F004018                   # (ge.u's depth stage: gfx/hlex.asm)

def pix(x, y, src):
    return ((src << 12) | ((x & 0xff) << 4) | (y & 0xf), (y & 0xff) << 4, src << 4,
            (x >> 8) | ((y >> 8) << 4) | (src << 8))

def val(kind, p):
    r, g, b, a = p
    if kind == 'INDEX': return r
    if kind == 'INDEXF': return struct.unpack('<I', struct.pack('<f', float(r)))[0]
    if kind == 'POPUP': return (b >> 14) & 3            # (the plane words' B: word 0's 15:14)
    if kind == 'OVERLAY0': return (r >> 8) & 0xff        # (the plane words: R = word 3, G = word 2)
    if kind == 'OVERLAY1': return r & 0xff
    if kind == 'UNDERLAY': return (g >> 8) & 0xff
    if kind == 'ABGR': return ((r >> 4) & 0xff) | ((g >> 4) & 0xff) << 8 | ((b >> 4) & 0xff) << 16 | ((a >> 8) & 0xff) << 24
    if kind == 'RGBA': return ((r >> 4) & 0xff) << 24 | ((g >> 4) & 0xff) << 16 | ((b >> 4) & 0xff) << 8 | ((a >> 8) & 0xff)
    d = r | g << 16                                       # DEPTH
    if kind == 'DEPTH': return d
    # DEPTHF: ge.u's float, bias + scale x D in single precision, D signed (gfx/hlex.asm
    # RDK_DEPTHF, since 2026-12-08; no clamp); the sum is exact in a double here, a made-up
    # depth being 0x3000 or more (R's source 3 << 12), the product 2^-19 or more
    d = d - (1 << 32) if d & 0x80000000 else d
    return f2b(f32(f32(f32(d) * b2f(DSCL)) + b2f(DBIAS)))

def raw(word, x, y):
    """ReadDisplay's pixel word w (gfx/raster.asm raw_word, raster.c snap_fields) from the made-up
    pixels of buffers 0 and 1, the depth and the plane words, under an IMP entry of 0 (getest has no
    display tables: the layout neither CIMODE, 8BIT nor GAMMA)"""
    p0, p1, pd, pp = (pix(x, y, src) for src in (0, 1, 3, 4))
    if word in (0, 2):
        if word == 0:                                     # (the overlay's banks' flags in 9:8;
            a = pp[2] | (0x200 if pp[0] & 0xff else 0) | (0x100 if pp[0] & 0xff00 else 0)
            b = (pd[3] & 63) << 2                         # word 1 the clip ID << 2)
        else:
            a, b = pp[1], pp[0]
        return (a & 0xff) << 24 | (a >> 8 & 0xff) << 16 | (b & 0xff) << 8 | (b >> 8 & 0xff)
    ra, ga, ba = ((p0[i] & 0xfff) >> 4 for i in range(3))
    rb, gb, bb = ((p1[i] & 0xfff) >> 4 for i in range(3))
    if word == 4: return ga | ba << 12 | 0xff << 24
    if word == 6: return ra << 20 | bb >> 4 | 0xff << 8
    if word == 8: return rb << 4 | gb << 16 | (bb & 0xf) << 28
    return 0

def matches_raw(got, w, h, x, y, word, caps):
    """a ReadDisplay answer (hx_read's RDK_RAW): a word a pixel, the top row first; word None: zeros"""
    w = 0 if w > 4096 else w
    h = 0 if h > 4096 else h
    n = len(got)
    if n != w * h and not (w * h > n and n in caps): return False
    for r in range(h):
        yr = (y + h - 1 - r) & (FB_H - 1)
        for c in range(w):
            i = r * w + c
            if i >= n: return True
            xr = x + c
            v = raw(word, xr, yr) if word is not None and 0 <= xr < FB_W else 0
            if v != got[i]: return False
    return True

GLN = {0: (3, 2, 1, 0), 2: (0, 1, 2, 3), 3: (0, 1, 2), 6: (3,), 7: (5,), 8: (4,), 9: (6,), 10: (0,), 11: (1,), 12: (2,)}
TYPES = {1: (8, 's'), 2: (8, 'u'), 5: (16, 's'), 6: (16, 'u'), 7: (32, 's'), 8: (32, 'u'), 9: (32, 'f')}   # (0x0E's: bits,
                                                          # signed, unsigned or a float)
def c12(c, bits):
    """12 bits in an integer's 8, 16 or 32 (ge.u's packer settings)"""
    return c >> 4 if bits == 8 else c << 4 | c >> 8 if bits == 16 else c << 20 | c << 8 | c >> 4

def f12(v, bits, ty):
    """a float as an integer: the GEF's 12 bits of it, a signed type's scaled first (hlex.asm hx_fint)"""
    if ty == 's': v = f32(v * b2f(0x3EFFFFFF))
    return c12(min(4095, max(0, int(f32(v * 4096.0)))), bits)

def gl_comp(p, src, bits, ty):
    """RDK_GL's component: R, G, B or A (12 bits, A's the field's bits 15:4), the stencil, the index or
    the depth"""
    if src == 6: return f12(b2f(val('DEPTHF', p)), bits, ty)
    if src in (4, 5):
        v = p[2] & 0xff if src == 4 else p[0] & 0xffff
        return f2b(float(v)) if ty == 'f' else v & (0x7f if (bits, ty) == (8, 's') else (1 << bits) - 1)
    return c12((p[3] >> 4 if src == 3 else p[src]) & 0xfff, bits)

def matches_gl(got, w, h, x, y, band, ttob, fmt, bits, ty, caps):
    """an RDK_GL answer: each row from a word's bit 31, the pixels' components packed"""
    w = 0 if w > 4096 else w
    h = 0 if h > 4096 else h
    srcs = GLN[fmt]
    wpr = (w * len(srcs) * bits + 31) // 32
    n = len(got)
    if n != wpr * h and not (wpr * h > n and n in caps): return False
    for r in range(h):
        yr = (y + h - 1 - r if ttob else y + r) & (FB_H - 1)
        row = [0] * wpr
        for c in range(w):
            xr = x + c
            p = pix(xr, yr, band) if 0 <= xr < FB_W else None
            for j, src in enumerate(srcs):
                v = gl_comp(p, src, bits, ty) if p else 0
                off = (c * len(srcs) + j) * bits
                row[off >> 5] |= v << (32 - bits - (off & 31))
        for k in range(wpr):
            i = r * wpr + k
            if i >= n: return True
            if row[k] != got[i]: return False
    return True

FN = {0: (3, 2, 1, 0), 2: (0, 1, 2, 3), 3: (0, 1, 2), 4: (4,), 5: (4, 3), 6: (3,), 10: (0,), 11: (1,), 12: (2,)}

def float_comps(p, st):
    """RDK_FLOAT: R, G, B, A, L as floats, through u.hi 8F's scales and biases (keys 1-8)"""
    v = []
    for c in range(4):
        q = (p[3] >> 4 if c == 3 else p[c]) & 0xfff
        f = (q * 4097) / 16777216.0
        sc = b2f(st['pt%x' % (1 + 2 * c)]) if ('pt%x' % (1 + 2 * c)) in st else 1.0
        bi = b2f(st['pt%x' % (2 + 2 * c)]) if ('pt%x' % (2 + 2 * c)) in st else 0.0
        v.append(f32(f32(f * sc) + bi))
    v.append(f32(f32(v[0] + v[1]) + v[2]))
    return v

def float_out(v, bits, ty):
    v = 0.0 if v != v else min(max(v, 0.0), 1.0)
    return f2b(v) if ty == 'f' else f12(v, bits, ty)

def matches_float(got, w, h, x, y, band, ttob, fmt, bits, ty, st, caps):
    """an RDK_FLOAT answer: each row from a fresh word, its pixels' components (FN[fmt])"""
    w = 0 if w > 4096 else w
    h = 0 if h > 4096 else h
    srcs = FN[fmt]
    wpr = (w * len(srcs) * bits + 31) // 32
    n = len(got)
    if n != wpr * h and not (wpr * h > n and n in caps): return False
    for r in range(h):
        yr = (y + h - 1 - r if ttob else y + r) & (FB_H - 1)
        row = [0] * wpr
        for c in range(w):
            xr = x + c
            v = float_comps(pix(xr, yr, band), st) if 0 <= xr < FB_W else None
            for j, src in enumerate(srcs):
                q = float_out(v[src], bits, ty) if v else 0
                off = (c * len(srcs) + j) * bits
                row[off >> 5] |= q << (32 - bits - (off & 31))
        for k in range(wpr):
            i = r * wpr + k
            if i >= n: return True
            if row[k] != got[i]: return False
    return True

def matches(got, w, h, x, y, band, ttob, kind, bpp, caps=(0x7ff, 0x800), st=None):
    """hx_read's answer, word by word against got (False at the first that differs)"""
    if kind == 'RAW': return matches_raw(got, w, h, x, y, bpp, caps)
    if kind == 'GL': return matches_gl(got, w, h, x, y, band, ttob, *bpp, caps)
    if kind == 'GLF': return matches_float(got, w, h, x, y, band, ttob, *bpp, st, caps)
    w = 0 if w > 4096 else w
    h = 0 if h > 4096 else h
    wpr = (w * bpp + 31) // 32
    n = len(got)                                          # wpr h words, or fewer when that's more
    if n != wpr * h and not (wpr * h > n and n in caps): return False   # than caps allow (the rmap
                                                          # count's: 5.3, 6.2; a DMA read's count + 1)
    for r in range(h):
        yr = y + h - 1 - r if ttob else y + r
        for k in range(wpr):
            i = r * wpr + k
            if i >= n: return True
            word = 0
            for j in range(32 // bpp if bpp < 32 else 1):
                c = (k * 32) // bpp + j
                if c >= w: break
                xr = x + c
                v = 0
                yw = yr & (FB_H - 1)                      # (a row off the screen: y mod 1024, hx_read)
                if 0 <= xr < FB_W and 0 <= yw < FB_H: v = val(kind, pix(xr, yw, band))
                if bpp == 32: word = v
                else: word |= (v & ((1 << bpp) - 1)) << (32 - bpp - ((c * bpp) & 31))
            if word != got[i]: return False
    return True

SPANS = {'181': 'readpixels', '182': 'readRGB'}

def span_at(tag, n, got):
    """where readpixels' or readRGB's row of n pixels came from, in words: the made-up R's 12 bits
    tell x mod 256 and y mod 16, readRGB's bytes x and y mod 256 and the buffer"""
    v = [got[i >> 1] >> (0 if i & 1 else 16) & 0xffff for i in range(min(n, 2 * len(got)))] if tag == '181' else got[:n]
    i = next((i for i, p in enumerate(v) if p), None)
    if i is None: return 'zeros'                          # (off the screen, or readpixels of the depth)
    p = v[i]
    x, y, src = (p >> 4 & 0xff, p & 15, 0) if tag == '181' else (p & 0xff, p >> 8 & 0xff, p >> 16 & 0xff)
    px = (lambda q: q[0] & 0xfff) if tag == '181' else (lambda q: val('ABGR', q))
    for x0 in range(x - i, FB_W, 256):
        if all(p == (px(pix(x0 + k, y, src)) if 0 <= x0 + k < FB_W else 0) for k, p in enumerate(v)):
            return 'the row from x %d mod 256, y %d mod %d%s' % (x0 & 0xff if x0 >= 0 else x0, y, *((16, '') if tag == '181' else (256, ', source %d' % src)))
    return "not a colour buffer's row (the planes, the depth): first words %s" % ['%08x' % w for w in got[:4]]

def parse(path):
    state = collections.defaultdict(dict)
    feed = {}                                             # a bank's open buffer: p.hi 11's count
    bank = None; pending = None; cur = None; reads = []
    with open(path) as f:
        for line in f:
            t = line.split()
            if not t: continue
            if t[0] == '>':
                if cur is not None: cur.append((int(t[1], 16), int(t[2], 16)))
                continue
            cur = None
            if len(t) < 3: continue
            tag = t[2]
            try: words = [int(v, 16) for v in t[4:]]
            except ValueError: continue
            s = state[bank]
            if tag == '314' and words: bank = words[0]
            elif tag == '1a2' and len(words) >= 8: s['w7'] = words[7]; s['mode'] = words[1]
            elif tag == '137' and words: s['rgb'] = words[0]
            elif tag == '17c' and len(words) >= 2: s['pm%x' % words[0]] = words[1]
            elif tag in ('337', '339') and words: s['disp'] = words[-1] & 1 if tag == '337' and len(words) == 3 else words[0] & 1
            elif tag == '31d' and len(words) >= 2:
                ox, oy = words[1] >> 16, words[1] & 0xffff
                s['org'] = (ox - 0x10000 if ox & 0x8000 else ox, oy - 0x10000 if oy & 0x8000 else oy)
            elif tag == '311' and len(words) >= 3: feed[bank] = words[2]
            elif tag in ('312', '313'): feed[bank] = 0
            elif tag == '18f' and len(words) >= 2: s['pt%x' % words[0]] = words[1]
            elif tag == '0c7' and len(words) >= 2 and words[0] == 6:      # (ReadDisplay's: hlex.asm
                if words[1] == 0xfffe: s.pop('rd', None)                  # rd_raw, rd_word)
                else: s['rd'] = words[1]
            elif tag == '0c3': s.pop('rd', None)
            elif tag in ('187', '186', '180', *SPANS): pending = (bank, words, dict(state[bank]), tag)
            elif tag == '1ff' and pending is not None:
                cur = []; reads.append(pending + (feed.get(bank, 0), cur)); pending = None
    return reads

def dma_words(st):
    """a DMA read's answer (gfx/hle.asm dma_read): its 0x60 stores, nothing around them"""
    return [v for reg, v in st if reg == 0x60]

def answer_words(st):
    vals = []; on = False; cleared = False
    for reg, v in st:
        if reg == 0x65: on = True; cleared = False; continue
        if on and reg == 0x60:
            if not cleared: cleared = True; continue
            vals.append(v); continue
        if on and reg == 0x62 and cleared: break
    return vals

def explain(seq, every=False):
    """The report on a run's reads (its GETEST_HLESEQ file) -> its lines."""
    reads = parse(seq)
    modes = [(band, ttob, kind, bpp) for kind, bpps in (('ABGR', (32, 8, 16)), ('INDEX', (8, 32, 16)), ('RGBA', (32,)),
             ('DEPTH', (32,)), ('DEPTHF', (32,)), ('INDEXF', (32,))) for bpp in bpps for band in (0, 1, 3) for ttob in (0, 1)]
    modes += [(4, ttob, kind, bpp) for kind in ('OVERLAY0', 'OVERLAY1', 'UNDERLAY', 'POPUP') for bpp in (8, 16, 32) for ttob in (0, 1)]
    runs = []; last = None
    for i, (b, w87, s, tag, pf, st) in enumerate(reads):
        if len(w87) < (1 if tag in SPANS else 4): continue
        w, h, x, y = w87[:4] if tag not in SPANS else (w87[0], 1, None, None)
        got = dma_words(st) if pf else answer_words(st)
        caps = ((pf & 0x7fffff) + 1,) if pf else (0x7ff, 0x800)
        origins = [(0, 0)] + ([s['org']] if s.get('org', (0, 0)) != (0, 0) else [])
        glm = []                                          # (an OpenGL read hx_read packs as GL)
        fmt, ty = s.get('pmd'), TYPES.get(s.get('pme'))
        glf = [(band, ttob, 'GLF', (fmt, *ty)) for band in (0, 1) for ttob in (0, 1)] if fmt in FN and ty else []
        if tag in SPANS: tried = []                       # (the count, then the row)
        elif tag == '186': tried = [(o, m) for o in origins for m in glf]   # (the float path: nothing else)
        elif tag == '187' and 'rd' in s:                 # (ReadDisplay's: its word, nothing else)
            tried = [((0, 0), (None, 1, 'RAW', s['rd'] if s['rd'] <= 63 else None))]
        else:
            if fmt in GLN and ty and (ty[1] == 'u' and fmt != 7 or fmt == 8 or fmt in (7, 9) and ty[1] == 's'):
                glm = [(band, ttob, 'GL', (fmt, *ty)) for band in ((3,) if fmt in (8, 9) else (0, 1)) for ttob in (0, 1)]   # (the others INDEX,
            elif fmt not in (7, 8, 9): glm = glf          # INDEXF and DEPTHF below, or hgl_rdmode's float path)
            tried = ([last] if last and last[1][2] not in ('GLF', 'RAW') else []) + [(o, m) for o in origins for m in glm + modes]
            if tag == '180': tried = [(o, m) for o, m in tried if m[2] not in ('GL', 'GLF') and m[3] == 16]
        hit = None
        for o, m in tried:
            if matches(got, w, h, x + o[0], y + o[1], *m, caps=caps, st=s): hit = (o, m); break
        info = 'A2 word 7 %s, mode %s, RGB %s, PM_SIZE %s, PM_TTOB %s, 0x0D %s, 0x0E %s, on display %s, window %s' % tuple(
            ('%x' % s[k]) if isinstance(s.get(k), int) else s.get(k) for k in ('w7', 'mode', 'rgb', 'pm5', 'pm8', 'pmd', 'pme', 'disp', 'org'))
        if tag == '186': info = 'u.hi 86%s, ' % (' MAP_COLOR (not modelled here)' if s.get('pt0') else '') + info
        if tag == '180': info = 'u.hi 80 (rectread), ' + info
        if tag in SPANS:
            info = 'u.hi %s (%s), ' % (tag[1:].upper(), SPANS[tag]) + info
            if got: hit = (None, (None, None, 'SPAN', 'count %d, %s' % (got[0], span_at(tag, w, got[1:]))))
        if pf: info = 'DMA (count %x), ' % pf + info
        key = (b, w, h, hit, info)
        if every or not runs or runs[-1][0] != key:
            runs.append([key, 1, (x, y), got[:4]])
        else:
            runs[-1][1] += 1
        if hit and tag not in SPANS: last = hit
    lines = []
    for (b, w, h, hit, info), n, xy, first in runs:
        if hit is None:
            lines.append('bank %s %5d x %d x %d at %s: NOT EXPLAINED, first words %s; %s' % (b, n, w, h, xy, ['%08x' % v for v in first], info))
            continue
        o, (band, ttob, kind, bpp) = hit
        if kind == 'SPAN':
            lines.append('bank %s %5d x %d x %d: %s; %s' % (b, n, w, h, bpp, info))
            continue
        if kind == 'RAW':
            lines.append('bank %s %5d x %d x %d at %s: the four bands, top first, RAW %s; %s' % (
                         b, n, w, h, xy, '-' if bpp is None else bpp, info))
            continue
        if kind in ('GL', 'GLF'):
            fmt, bits, ty = bpp
            named = {'s': ' signed', 'f': ' float' if kind == 'GL' else '', 'u': ' unsigned' if bits == 32 else ''}[ty]
            kind, bpp = '%s %d%s' % (kind, fmt, named), bits
        lines.append('bank %s %5d x %d x %d at %s: source %d, origin %s, %s first, %s %d bits; %s' % (
                     b, n, w, h, xy, band, o, 'top' if ttob else 'bottom', kind, bpp, info))
    return lines

def main(argv):
    if not argv: sys.exit('usage: hlereads.py SEQ [--all]')
    for line in explain(argv[0], '--all' in argv): print(line)

if __name__ == '__main__':
    main(sys.argv[1:])
