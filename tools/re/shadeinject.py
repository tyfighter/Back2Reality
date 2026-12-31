# shadeinject.py trace [n] [seed] [--at k] -- check the raster model's Gouraud decoding on
# triangles of known colour: n random smooth-shaded triangles (a c4f before each vertex) fed
# through the CP and GEs from an RGB-mode IRIS GL trace's state (ep4: recorded since the context
# restore works), at its k-th polygon (default 500), through inject.py; for each XY_Poly, the
# colour planes the raster model decodes (rerast --polys) against ge.u's own vertex table.
#
# The alpha plane too (registers 0x1E / 0x1F / 0x20 in R's form, against the vertex table's word
# 27).
# Every channel must give the plane through the three vertices: the start value at the start
# pixel's centre (modulo 8192: the field wraps) and dC/dx, dC/dy, to 1/512 and 1/1024 of a colour
# unit, the tolerances growing with the gradient: ge.u computes in single precision, on window
# coordinates biased by about 11,500 (a last place of 2^-10 pixel), and slivers reach 24,000
# colour units a pixel.
import sys, os, random
sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
import inject
from common import sx

def unx(xp): return (xp >> 4) * 10 + ((xp >> 1) & 7) * 2 + (xp & 1)
def sy(w):
    y = (w >> 34) & 0x3fff
    return y - 0x4000 if y & 0x2000 else y

def check(p):
    """None when the decoded planes match the vertex table, else what differs."""
    d = p['decode']
    if d is None: return 'no triangle'
    m = inject.match(d['tri'], [(v[8], v[9], v[24], v[25], v[26], v[27]) for v in p['vtx']])
    if m is None: return 'shape differs from the vertex table'
    pts, _ = m
    x0, y0 = unx(p['word'] & 0x1fff), sy(p['word'])
    (xa, ya, *ca), (xb, yb, *cb), (xc, yc, *cc) = pts
    det = (xb - xa) * (yc - ya) - (xc - xa) * (yb - ya)
    r = p['regs']
    planes = list(d['planes']) + [(((r.get(0x20, 0) >> 25) & 0x7fffff) * 4, d['c'] * sx(r.get(0x1e, 0), 48), d['sg'] * sx(r.get(0x1f, 0), 48))]
    for ch in range(4):
        a = ((cb[ch] - ca[ch]) * (yc - ya) - (cc[ch] - ca[ch]) * (yb - ya)) / det
        b = ((xb - xa) * (cc[ch] - ca[ch]) - (xc - xa) * (cb[ch] - ca[ch])) / det
        start = ca[ch] + a * (x0 + 0.5 - xa) + b * (y0 + 0.5 - ya)
        s, dx, dy = planes[ch]
        tol = 1 / 512 + (abs(a) + abs(b)) * 2 ** -10    # (ge.u's singles: window x, y near 11500)
        if (abs((s / 4096 - start + 4096) % 8192 - 4096) > tol or abs(dx / 4096 - a) > 1 / 1024 + abs(a) * 2 ** -20
                or abs(dy / 4096 - b) > 1 / 1024 + abs(b) * 2 ** -20):
            return 'channel %d: start %.4f / %.4f, d/dx %.5f / %.5f, d/dy %.5f / %.5f' % (
                ch, s / 4096, start, dx / 4096, a, dy / 4096, b)
    return None

if __name__ == '__main__':
    args = sys.argv[1:]
    at = 500
    if '--at' in args:
        i = args.index('--at'); at = int(args[i + 1]); args = args[:i] + args[i + 2:]
    n = int(args[1]) if len(args) > 1 else 16
    random.seed(int(args[2]) if len(args) > 2 else 7)
    tris = [[((random.uniform(-0.15, 0.15), random.uniform(-0.15, 0.15)),
              (random.random(), random.random(), random.random(), random.random())) for _ in range(3)] for _ in range(n)]
    found = ok = 0
    for polys in inject.triangles(args[0], tris, at, smooth=True):
        for p in polys:
            found += 1
            why = check(p)
            if why: print('  XY_Poly %012x: %s' % (p['word'], why))
            else: ok += 1
    print('%d XY_Poly from %d smooth-shaded triangles: %d with every colour plane (R, G, B, A) exact' % (found, n, ok))
