# patinject.py [out_dir] -- check IRIS GL's polygon pattern (setpattern) on ep4's trace
# (build/re/ep4.mpgtrace, the RGB-mode IRIS GL state shadeinject.py uses).  One flat triangle is
# injected three ways: not at all, plainly (its footprint), and through a pattern.  setpattern's
# commands are u.hi 7B (32 words, the pattern's rows bottom first, bit 31 = left) then u.hi 7A = 1;
# the GE loads the rows into the glyph rows 0x4140-0x415F with 0x4182 / 0x4183 = 0 and sets
# 0x418E = 3 (raster.c poly).  The patterned run must draw exactly the footprint's pixels whose
# pattern bit is set: row y & 31, bit 31 - (x & 31), the pattern anchored to the screen.  Two
# patterns: a halftone and a diagonal.  The .rast files are left in out_dir (default
# build/run/patinject) for gfxview: regress.py compares its planes.
import os, sys, struct
from concurrent.futures import ThreadPoolExecutor
sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
import inject
from common import fb_read, fb_words

TRACE = os.path.join(inject.ROOT, 'build', 're', 'ep4.mpgtrace')
f2b = inject.f2b
PATTERNS = {
    'halftone': [0x55555555 if r % 2 == 0 else 0xaaaaaaaa for r in range(32)],
    'diagonal': [(0xf0000000 >> (r % 32)) | ((0xf0000000 << (32 - r % 32)) & 0xffffffff if r % 32 else 0) for r in range(32)],
}

def colour(path):
    """{(x, y): (r, g, b) of buffer 0, (r, g, b) of buffer 1} from rerast's frame-buffer dump (its rows bottom first: y is the raster y)."""
    w, h, px = fb_read(path)
    px = struct.unpack_from('<%dH' % (w * h * 4), px)
    W = 1280                                    # (each band: 3 of them, 4 since the accumulation buffer)
    return {(x, y): (px[4 * (y * w + x):4 * (y * w + x) + 3], px[4 * (y * w + W + x):4 * (y * w + W + x) + 3])
            for y in range(h) for x in range(W)}

def frame(path):
    """rerast's frame-buffer dump as (width, height, its 16-bit words), rows bottom first."""
    return fb_words(path)

def changed(a, b):
    """{(x, y)} whose colour in buffer 0 or 1 (r, g, b, as colour() gives them) differs between two
    frame()s: {p for p in A if A[p] != B[p]} of their colour()s, a row at a time (2026-12-02: the
    whole-screen dictionaries took a second a frame, ten frames a run in lsinject.py)."""
    (w, h, A), (_, _, B) = a, b
    W = 1280
    out = set()
    for y in range(h):
        for band in (0, 1):
            o = 4 * (y * w + band * W)
            if A[o:o + 4 * W] == B[o:o + 4 * W]: continue
            for x in range(W):
                i = o + 4 * x
                if A[i:i + 3] != B[i:i + 3]: out.add((x, y))
    return out

def run(out, name, pattern, draw=True):
    L = []
    if pattern: L += ['17b ' + ' '.join('%08x' % v for v in pattern), '17a 1']
    if draw:
        L += ['004 1']
        for x, y in [(-0.12, -0.1), (0.13, -0.06), (-0.02, 0.12)]:
            L += ['01e %08x %08x %08x %08x' % (f2b(1.0), f2b(1.0), f2b(1.0), f2b(1.0)), '00a %08x %08x' % (f2b(x), f2b(y))]
        L += ['008 1']
    if pattern: L += ['17a 0']
    inject.model(out, name, TRACE, L, 500, ['--prim', '1'])
    return os.path.join(out, name + '.fb')

def check(out):
    """The check, its files in out -> (whether it passed, its report's lines)."""
    os.makedirs(out, exist_ok=True)
    lines = []
    runs = [('none', None, False), ('full', None, True)] + [(n, p, True) for n, p in PATTERNS.items()]
    with ThreadPoolExecutor(len(runs)) as ex:      # (the model's replays at once: each its own files)
        fbs = dict(zip([r[0] for r in runs], ex.map(lambda r: run(out, *r), runs)))
    none = frame(fbs['none'])
    foot = changed(frame(fbs['full']), none)
    lines.append('footprint: %d pixels' % len(foot))
    ok = len(foot) > 100
    for name, pat in PATTERNS.items():
        drawn = changed(frame(fbs[name]), none)
        want = {(x, y) for (x, y) in foot if pat[y & 31] & (0x80000000 >> (x & 31))}
        lines.append('%-9s %d drawn, %d wanted, %d extra, %d missing' % (name, len(drawn), len(want), len(drawn - want), len(want - drawn)))
        ok &= drawn == want and 0 < len(want) < len(foot)
    return ok, lines + ['PASS' if ok else 'FAIL']

if __name__ == '__main__':
    out = sys.argv[1] if len(sys.argv) > 1 else os.path.join(inject.ROOT, 'build', 'run', 'patinject')
    ok, lines = check(out)
    print(chr(10).join(lines))
    sys.exit(0 if ok else 1)
