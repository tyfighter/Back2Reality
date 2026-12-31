# steninject.py [out_dir] -- check the stencil path on backtrace's trace (build/re/bt1.mpgtrace, the
# OpenGL reflection demo; its GEs derail before it draws with the stencil, so the test is injected).
# From its state at its first u.lo 5F primitive, with the depth test off, the stencil is cleared to
# 0 and one of its own primitives (A: u.lo 60 at command 16985, a fan over about x 432-659, y
# 412-542) drawn with glStencilFunc(GL_ALWAYS, 1, 0xFF) / glStencilOp(KEEP, KEEP, REPLACE); then
# another (B: u.lo 60 at 16991, x 504-684, y 396-498), three ways, the stencil itself the witness
# of what B drew (the colours can match where they overlap):
#   ALWAYS, zpass INCR        B's footprint: 1 outside A, 2 inside
#   EQUAL 1, zpass INCR       2 exactly on B's footprint inside A, the rest as after A
#   NOTEQUAL 1, fail INVERT   0xFE exactly on B's footprint inside A (the test fails there)
# The reference model must agree; the .rast files (the whole replay, repipe --whole) are left in
# out_dir (default build/run/steninject) for gfxview / getest.
# The OpenGL commands (libGLcore.so __glvenim_*; the words are GL's own enums): u.lo 98 glEnable,
# 99 glDisable, 8A glClearStencil, 87 glClear, A5 glStencilFunc, A6 glStencilOp.
import os, sys
from concurrent.futures import ThreadPoolExecutor
sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
import inject
from patinject import frame

TRACE = os.path.join(inject.ROOT, 'build', 're', 'bt1.mpgtrace')

def stencil(path):
    """The stencil from rerast's frame-buffer dump (the depth band's B): its rows, an array each
    (2026-12-02: a dictionary of the whole screen took a second a frame)."""
    w, h, px = frame(path)
    W = 1280                                    # (each band: 3 of them, 4 since the accumulation buffer)
    return [px[4 * (y * w + 2 * W) + 2:4 * (y * w + 3 * W):4] for y in range(h)]

def pixels(rows, v):
    """{(x, y)} where the rows hold v."""
    return {(x, y) for y, r in enumerate(rows) if v in r for x, u in enumerate(r) if u == v}

def wrong(res, sa, both, v):
    """The pixels of res that aren't v on both, and sa's elsewhere."""
    on = {}
    for x, y in both: on.setdefault(y, set()).add(x)
    out = []
    for y, (r, a) in enumerate(zip(res, sa)):
        b = on.get(y, ())
        if not b and r == a: continue
        out += [(x, y) for x in range(len(r)) if r[x] != (v if x in b else a[x])]
    return out

def run(out, name, script):
    inject.model(out, name, TRACE, script, 1, ['--tag', str(0x5f)])
    return os.path.join(out, name + '.fb')

def check(out):
    """The check, its files in out -> (whether it passed, its report's lines)."""
    os.makedirs(out, exist_ok=True)
    lines = []
    c = inject.commands(TRACE, 16985, 16986, 16991, 16992)
    A, B = c[:2], c[2:]
    pre = ['099 b71', '08a 0', '087 400', '098 b90', '0a5 207 1 ff', '0a6 1e00 1e00 1e01'] + A
    runs = {'a': pre, 'b_always': pre + ['0a5 207 1 ff', '0a6 1e00 1e00 1e02'] + B,
            'b_equal': pre + ['0a5 202 1 ff', '0a6 1e00 1e00 1e02'] + B,
            'b_notequal': pre + ['0a5 205 1 ff', '0a6 150a 1e00 1e00'] + B}
    with ThreadPoolExecutor(len(runs)) as ex:      # (the model's replays at once: each its own files)
        fbs = dict(zip(runs, ex.map(lambda n: run(out, n, runs[n]), runs)))
    sa, sall, seq, sne = (stencil(fbs[n]) for n in ('a', 'b_always', 'b_equal', 'b_notequal'))
    inA = pixels(sa, 1)
    foot = {(x, y) for y, (r, a) in enumerate(zip(sall, sa)) if r != a for x in range(len(r)) if r[x] != a[x]}
    both = foot & inA
    lines.append('A: %d pixels with stencil 1 (others %s)' % (len(inA), sorted(set().union(*map(set, sa)) - {1})))
    lines.append('B: %d pixels, %d inside A' % (len(foot), len(both)))
    ok = len(inA) > 0 and len(both) > 0 and len(foot - inA) > 0
    ok &= all(sall[y][x] == (2 if (x, y) in inA else 1) for x, y in foot)
    bad_eq = wrong(seq, sa, both, 2)
    bad_ne = wrong(sne, sa, both, 0xfe)
    lines.append('EQUAL 1 / INCR: %d pixels wrong; NOTEQUAL 1 / fail INVERT: %d pixels wrong' % (len(bad_eq), len(bad_ne)))
    ok &= not bad_eq and not bad_ne
    return ok, lines + ['PASS' if ok else 'FAIL']

if __name__ == '__main__':
    out = sys.argv[1] if len(sys.argv) > 1 else os.path.join(inject.ROOT, 'build', 'run', 'steninject')
    ok, lines = check(out)
    print(chr(10).join(lines))
    sys.exit(0 if ok else 1)
