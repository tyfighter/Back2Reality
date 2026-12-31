# zinject.py trace [n] [seed] [--at k] [--prim v] -- check the raster model's depth decoding on
# triangles of known depth: n random triangles with a random z per vertex (v3f) fed through the
# CP and GEs from a Z-buffered IRIS GL trace's state (newtoy's: its triangles begin with u.lo 04 =
# 3, hence the default --prim 3), at its k-th polygon (default 2000), through inject.py; for each
# XY_Poly, the depth plane 0x21-0x23 against the depths of ge.u's own vertex table.
#
# A vertex's window depth isn't in the vertex table; word 10 is the clip-space z and word 11 1/w,
# and newtoy's constant-depth triangles give Z = 2^20 (2044 z/w - 4) (FITTED, 2026-11-01: the
# window depth from -2^31 at the near plane to 0x7F800000 at the far one).  The plane must be
# that through the three vertices: 0x21 the depth at the start pixel's centre and 0x22 / 0x23 the
# steps in its x direction (c) and row direction (sg), all x 4096 (the colour planes' layout,
# 48-bit signed), to a tolerance for the reference's precision: each vertex's z/w is a single (a
# last place of about 128 depth units near 2^31), so each vertex depth is good to +-256, and that
# goes through the plane's coefficients (on a small triangle, a slope error of several units).
import sys, os, random
sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
import inject

def unx(xp): return (xp >> 4) * 10 + ((xp >> 1) & 7) * 2 + (xp & 1)
def sy(w):
    y = (w >> 34) & 0x3fff
    return y - 0x4000 if y & 0x2000 else y
def s48(v): return v - (1 << 48) if v >> 47 else v

def depth(v): return 2 ** 20 * (2044 * v[10] * v[11] - 4)

def check(p):
    """None when the decoded depth plane matches the vertex table, else what differs."""
    d = p['decode']
    if d is None: return 'no triangle'
    m = inject.match(d['tri'], [(v[8], v[9], depth(v)) for v in p['vtx']])
    if m is None: return 'shape differs from the vertex table'
    (xa, ya, za), (xb, yb, zb), (xc, yc, zc) = m[0]
    x0, y0 = unx(p['word'] & 0x1fff), sy(p['word'])
    det = (xb - xa) * (yc - ya) - (xc - xa) * (yb - ya)
    a = ((zb - za) * (yc - ya) - (zc - za) * (yb - ya)) / det
    b = ((xb - xa) * (zc - za) - (xc - xa) * (zb - za)) / det
    start = za + a * (x0 + 0.5 - xa) + b * (y0 + 0.5 - ya)
    # each vertex's weight in a, b and the start (the plane is linear in the three depths)
    wa = [(yb - yc) / det, (yc - ya) / det, (ya - yb) / det]
    wb = [(xc - xb) / det, (xa - xc) / det, (xb - xa) / det]
    ws = [(k == 0) + wa[k] * (x0 + 0.5 - xa) + wb[k] * (y0 + 0.5 - ya) for k in range(3)]
    ta, tb, ts = (1 + 256 * sum(abs(w) for w in ww) for ww in (wa, wb, ws))
    r = p['regs']
    s, dx, dy = s48(r.get(0x21, 0)) / 4096, d['c'] * s48(r.get(0x22, 0)) / 4096, d['sg'] * s48(r.get(0x23, 0)) / 4096
    if abs(s - start) > ts or abs(dx - a) > ta or abs(dy - b) > tb:
        return 'start %.1f / %.1f, dZ/dx %.2f / %.2f, dZ/dy %.2f / %.2f' % (s, start, dx, a, dy, b)
    return None

if __name__ == '__main__':
    args = sys.argv[1:]
    at, prim = 2000, 3
    for flag in ('--at', '--prim'):
        if flag in args:
            i = args.index(flag); v = int(args[i + 1]); args = args[:i] + args[i + 2:]
            if flag == '--at': at = v
            else: prim = v
    n = int(args[1]) if len(args) > 1 else 16
    random.seed(int(args[2]) if len(args) > 2 else 7)
    tris = [[((random.uniform(-0.4, 0.4), random.uniform(-0.4, 0.4), random.uniform(-1.5, 1.5)), None)
             for _ in range(3)] for _ in range(n)]
    found = ok = 0
    for polys in inject.triangles(args[0], tris, at, prim=prim):
        for p in polys:
            found += 1
            why = check(p)
            if why: print('  XY_Poly %012x: %s' % (p['word'], why))
            else: ok += 1
    print('%d XY_Poly from %d triangles: %d with the depth plane exact' % (found, n, ok))
