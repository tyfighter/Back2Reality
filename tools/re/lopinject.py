# lopinject.py [out_dir] -- check the logic ops (docs/re-raster.md "Logic ops").  IRIS GL's: on
# ep4's trace (build/re/ep4.mpgtrace, patinject.py's RGB-mode state and triangle), a flat triangle
# A, then a flat triangle B over it, first plainly (logicop(LO_SRC): B's own colour on its
# footprint), then under each of the 16 logicop ops (u.hi 43, LO_ZERO 0 .. LO_ONE 15).  OpenGL's:
# on backtrace's trace (build/re/bt1.mpgtrace, blendinject.py's state and primitives), B over A
# under glBlendEquationEXT(LOGIC_OP) with BLEND on (EXT_blend_logic_op: u.lo 98 0x0BE2, u.lo A3
# 0x0BF1) and glLogicOp (u.lo A1, GL_CLEAR 0x1500 .. GL_SET 0x150F), four ops.  Each footprint
# pixel must be the op of B's colour (the source) and A's (the stored pixel) on each 12-bit
# channel, bit 3 - (2 s + d) of the code the result for source bit s and stored bit d (raster.c
# lopf); pixels outside B unchanged.  What this checks is the decode of ge.u's program (which
# input is the source for the ops that aren't symmetric is a GUESS: only XOR has been seen on
# the hardware, newtoy's gold images).  The .rast and .fb files (repipe --whole, rerast) are left
# in out_dir (default build/run/lopinject) for gfxview: regress.py compares its planes on RUNS.
import os, sys
from concurrent.futures import ThreadPoolExecutor
sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
import inject
from common import fb_words

EP4 = os.path.join(inject.ROOT, 'build', 're', 'ep4.mpgtrace')
BT1 = os.path.join(inject.ROOT, 'build', 're', 'bt1.mpgtrace')
f2b = inject.f2b

def lopf(op, s, d):
    r = 0
    if op & 8: r |= ~s & ~d
    if op & 4: r |= ~s & d
    if op & 2: r |= s & ~d
    if op & 1: r |= s & d
    return r & 0xfff

class Frame:
    """rerast's frame-buffer dump: f[(x, y)] = buffer 0's r, g, b, buffer 1's r, g, b;
    stencil(p) the stencil (the depth band's B); changed(other) the pixels where the colour
    buffers differ."""
    def __init__(self, path):
        self.w, self.h, self.px = fb_words(path)
    def __getitem__(self, p):
        x, y = p; px = self.px
        i, j = 4 * (y * self.w + x), 4 * (y * self.w + 1280 + x)
        return (px[i], px[i + 1], px[i + 2], px[j], px[j + 1], px[j + 2])
    def stencil(self, p):
        x, y = p
        return self.px[4 * (y * self.w + 2 * 1280 + x) + 2]
    def stencil_row(self, y):
        return self.px[4 * (y * self.w + 2 * 1280) + 2:4 * (y * self.w + 3 * 1280):4]
    def changed(self, other):
        """The pixels whose colour (either buffer) differs from other's."""
        out = []
        for y in range(self.h):
            a, b = 4 * y * self.w, 4 * (y * self.w + 2 * 1280)
            if self.px[a:b] == other.px[a:b]: continue
            out += [(x, y) for x in range(1280) if self[(x, y)] != other[(x, y)]]
        return out

def tri(pts, rgb):
    L = ['004 1']
    for x, y in pts:
        L += ['01e %08x %08x %08x %08x' % (f2b(rgb[0]), f2b(rgb[1]), f2b(rgb[2]), f2b(1.0)), '00a %08x %08x' % (f2b(x), f2b(y))]
    return L + ['008 1']

OPS = [op for op in range(16) if op != 3]                    # logicop's, all but LO_SRC
GOPS = (0x1506, 0x1501, 0x1502, 0x150a)                     # glLogicOp's: XOR, AND, AND_REVERSE, INVERT
RUNS = ['ep4_a', 'ep4_src', 'ep4_op6', 'ep4_op1', 'ep4_opc', 'bt_a', 'bt_op1506']   # (regress.py: gfxview's)

A_PTS, A_RGB = [(-0.20, -0.14), (0.08, -0.12), (-0.08, 0.10)], (0.30, 0.62, 0.91)
B_PTS, B_RGB = [(-0.12, -0.10), (0.13, -0.06), (-0.02, 0.12)], (0.83, 0.47, 0.16)

def run_ep4(out, name, op):
    L = tri(A_PTS, A_RGB)
    if op is not None: L += ['143 %x' % op] + tri(B_PTS, B_RGB) + ['143 3']
    return run(out, name, EP4, L, ['--prim', '1', '--inject', '500'])

def run(out, name, trace, script, sel):
    """The model's run (inject.model: kept while its inputs are the same), its frame's file."""
    inject.model(out, name, trace, script, int(sel[3]), sel[:2])
    return os.path.join(out, name + '.fb')

def check_op(label, base, src, res, op, lines, foot=None):
    """The footprint (by default the pixels B plainly changed; given, the stencil's, where B
    drew buffer 1): there, each changed buffer's channels must be lopf(op, B, A); elsewhere
    nothing may change."""
    marked = foot is not None
    if foot is None: foot = src.changed(base)
    bad = 0
    for p in foot:
        for b in (0, 3):                        # (each buffer: the one B drew, where it changed)
            s, d, r = src[p][b:b + 3], base[p][b:b + 3], res[p][b:b + 3]
            want = tuple(lopf(op, s[k], d[k]) for k in range(3))
            if s != d or (marked and b == 3): bad += r != want
            else: bad += r != d and r != want   # (not drawn there, or B's colour was A's)
    fs = set(foot)
    off = sum(1 for p in res.changed(base) if p not in fs)
    lines.append('%-26s %d of %d wrong%s' % (label, bad, len(foot), ', %d outside B changed' % off if off else ''))
    return len(foot) > 0 and not bad and not off

def check(out):
    """The check, its files in out -> (whether it passed, its report's lines)."""
    os.makedirs(out, exist_ok=True)
    lines = []
    ok = True
    # The OpenGL runs' state (EXT_blend_logic_op).  backtrace redraws a frame over the last one, so
    # B's footprint is marked in the stencil (blendinject.py's way: GL_ALWAYS / REPLACE 1), and only
    # buffer 1 is drawn there
    c = inject.commands(BT1, 16985, 16986, 16991, 16992)
    A, B = c[:2], c[2:]
    pre = ['099 b71', '099 b90', '099 be2', '0a4 1 1 1 1'] + A + ['08a 0', '087 400', '098 b90', '0a5 207 1 ff', '0a6 1e00 1e00 1e01']
    sel = ['--tag', str(0x5f), '--inject', '1']
    # every run at once (2026-12-02: in four rounds, 30 s), then each checked in turn
    runs = [('ep4_a', None), ('ep4_src', 3)] + [('ep4_op%x' % op, op) for op in OPS]
    bts = [('bt_a', pre), ('bt_src', pre + B)] + [('bt_op%x' % op, pre + ['098 be2', '0a3 bf1', '0a1 %x' % op] + B) for op in GOPS]
    with ThreadPoolExecutor(len(runs) + len(bts)) as ex:
        fbs = {n: ex.submit(run_ep4, out, n, op) for n, op in runs}
        fbs.update((n, ex.submit(run, out, n, BT1, L, sel)) for n, L in bts)
    fbs = {n: f.result() for n, f in fbs.items()}
    # IRIS GL
    base, src = Frame(fbs['ep4_a']), Frame(fbs['ep4_src'])
    foot = src.changed(base)
    lines.append('ep4: B covers %d pixels' % len(foot))
    ok &= len(foot) > 100
    for op in OPS:
        ok &= check_op('logicop(%d)' % op, base, src, Frame(fbs['ep4_op%x' % op]), op, lines)
    # OpenGL
    bt_a, bt_src = Frame(fbs['bt_a']), Frame(fbs['bt_src'])
    foot = [(x, y) for y in range(bt_src.h) for x, v in enumerate(bt_src.stencil_row(y)) if v == 1]
    lines.append('bt1: B covers %d pixels' % len(foot))
    ok &= len(foot) > 100
    for op in GOPS:
        ok &= check_op('glLogicOp(0x%x)' % op, bt_a, bt_src, Frame(fbs['bt_op%x' % op]), op - 0x1500, lines, foot)
    return ok, lines + ['PASS' if ok else 'FAIL']

if __name__ == '__main__':
    out = sys.argv[1] if len(sys.argv) > 1 else os.path.join(inject.ROOT, 'build', 'run', 'lopinject')
    ok, lines = check(out)
    print(chr(10).join(lines))
    sys.exit(0 if ok else 1)
