# blendinject.py [out_dir] -- check the blending path on backtrace's trace (build/re/bt1.mpgtrace,
# steninject.py's state: its first u.lo 5F primitive, the depth test off).  One of backtrace's
# own primitives (A, steninject's) is drawn unblended, then another (B) over it, with B's
# footprint marked in the stencil (GL_ALWAYS / REPLACE 1):
#   - unblended, which gives B's own colour (the source) on its footprint;
#   - then blended, one run per mode below, against A alone (the destination).
# Every footprint pixel must be GL's blend of the two, in raster.c's 12-bit arithmetic (the
# arithmetic is a GUESS; what this checks is the decode: that the program ge.u builds for each
# glBlendFunc / glBlendEquationEXT / glBlendColorEXT reads back as that mode).  The modes use no
# source alpha: backtrace's primitives are lit, so their alpha isn't known here (the constant
# alpha stands in for the alpha factors).  The .rast files (the whole replay, repipe --whole) are
# left in out_dir (default build/run/blendinject) for gfxview: regress.py compares its planes.
# The OpenGL commands (libGLcore.so __glvenim_*; GL's own enums): u.lo 98 glEnable (0x0BE2
# GL_BLEND), A2 glBlendFunc, A3 glBlendEquationEXT, 96 glBlendColorEXT (four floats), A4
# glColorMask (three runs: masked-off channels keep the destination, with and without blending).
import os, sys
from concurrent.futures import ThreadPoolExecutor
sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
import inject
from patinject import frame

TRACE = os.path.join(inject.ROOT, 'build', 're', 'bt1.mpgtrace')
K = (0.25, 0.5, 0.75, 0.6)                      # the constant colour (R, G, B, A)
K12 = [int(v * 4095) for v in K]                # (ge.u: as the clear colour, x 4095 truncated)

# name, the commands after glEnable(GL_BLEND), sfactor, dfactor, equation (raster.c's names)
MODES = [
    ('add_one_one', ['0a2 1 1'], 'one', 'one', 'add'),
    ('multiply', ['0a2 306 0'], 'dc', 'zero', 'add'),
    ('screen', ['0a2 1 301'], 'one', '1-sc', 'add'),
    ('mdc_sc', ['0a2 307 300'], '1-dc', 'sc', 'add'),
    ('sub', ['0a2 1 1', '0a3 800a'], 'one', 'one', 'sub'),
    ('rsub', ['0a2 1 1', '0a3 800b'], 'one', 'one', 'rsub'),
    ('min', ['0a3 8007'], 'one', 'zero', 'min'),
    ('max', ['0a3 8008'], 'one', 'zero', 'max'),
    ('const_colour', ['096 %s' % ' '.join('%08x' % inject.f2b(v) for v in K), '0a2 8001 8002'], 'cc', '1-cc', 'add'),
    ('const_alpha', ['096 %s' % ' '.join('%08x' % inject.f2b(v) for v in K), '0a2 8003 8004'], 'ca', '1-ca', 'add'),
    # glColorMask (u.lo A4: r, g, b, a): the masked-off channels keep the destination
    ('mask_r', ['099 be2', '0a4 1 0 0 0'], 'one', 'zero', 'add', (1, 0, 0)),
    ('mask_gb', ['099 be2', '0a4 0 1 1 0'], 'one', 'zero', 'add', (0, 1, 1)),
    ('mask_add_g', ['0a2 1 1', '0a4 0 1 0 0'], 'one', 'one', 'add', (0, 1, 0)),
]

def planes(path):
    """From rerast's frame-buffer dump: colour buffer 1's rows (backtrace draws into its back buffer
    here), 4 words a pixel (r, g, b first), and the stencil's (the depth band's B), an array each
    (2026-12-02: a dictionary of the whole screen took a second a frame, fifteen frames a run)."""
    w, h, px = frame(path)
    W = 1280                                    # (each band: 3 of them, 4 since the accumulation buffer)
    return ([px[4 * (y * w + W):4 * (y * w + 2 * W)] for y in range(h)],
            [px[4 * (y * w + 2 * W) + 2:4 * (y * w + 3 * W):4] for y in range(h)])

def rgb(rows, p):
    x, y = p
    return tuple(rows[y][4 * x:4 * x + 3])

def run(out, name, script):
    inject.model(out, name, TRACE, script, 1, ['--tag', str(0x5f)])
    return os.path.join(out, name + '.fb')

def factor(f, ch, s, d):
    sc, dc = s[ch], d[ch]
    return {'zero': 0, 'one': 4095, 'sc': sc, '1-sc': 4095 - sc, 'dc': dc, '1-dc': 4095 - dc,
            'cc': K12[ch], '1-cc': 4095 - K12[ch], 'ca': K12[3], '1-ca': 4095 - K12[3]}[f]

def expect(s, d, sf, df, eq, mask=(1, 1, 1)):
    out = []
    for ch in range(3):
        if not mask[ch]: out.append(d[ch]); continue
        x, y = s[ch] * factor(sf, ch, s, d), d[ch] * factor(df, ch, s, d)
        v = {'add': (x + y) // 4095, 'sub': max(x - y, 0) // 4095, 'rsub': max(y - x, 0) // 4095,
             'min': min(s[ch], d[ch]), 'max': max(s[ch], d[ch])}[eq]
        out.append(min(max(v, 0), 4095))
    return tuple(out)

def check(out):
    """The check, its files in out -> (whether it passed, its report's lines)."""
    os.makedirs(out, exist_ok=True)
    lines = []
    c = inject.commands(TRACE, 16985, 16986, 16991, 16992)
    A, B = c[:2], c[2:]
    pre = ['099 b71', '099 b90', '099 be2', '0a4 1 1 1 1'] + A + ['08a 0', '087 400', '098 b90', '0a5 207 1 ff', '0a6 1e00 1e00 1e01']
    runs = {'a': pre, 'b': pre + B}
    runs.update((m[0], pre + ['098 be2'] + m[1] + B) for m in MODES)
    with ThreadPoolExecutor(len(runs)) as ex:      # (the model's replays at once: each its own files)
        fbs = dict(zip(runs, ex.map(lambda n: run(out, n, runs[n]), runs)))
    (dst, _), (src, sst) = planes(fbs['a']), planes(fbs['b'])
    foot = [(x, y) for y, r in enumerate(sst) if 1 in r for x, v in enumerate(r) if v == 1]
    moved = sum(1 for p in foot if rgb(src, p) != rgb(dst, p))
    lines.append('B: %d pixels, %d of them a different colour from A' % (len(foot), moved))
    ok = len(foot) > 0 and moved > 0
    for name, cmds, sf, df, eq, *mask in MODES:
        mask = mask[0] if mask else (1, 1, 1)
        res, rst = planes(fbs[name])
        bad = [p for p in foot if rgb(res, p) != expect(rgb(src, p), rgb(dst, p), sf, df, eq, mask)]
        off = [(x, y) for y in range(len(res)) if res[y] != dst[y]
               for x in range(len(rst[y])) if rst[y][x] != 1 and rgb(res, (x, y)) != rgb(dst, (x, y))]
        lines.append('%-13s %s / %s / %s: %d of %d wrong%s' % (name, sf, df, eq, len(bad), len(foot),
              ', %d outside B changed' % len(off) if off else ''))
        ok &= not bad and not off
    return ok, lines + ['PASS' if ok else 'FAIL']

if __name__ == '__main__':
    out = sys.argv[1] if len(sys.argv) > 1 else os.path.join(inject.ROOT, 'build', 'run', 'blendinject')
    ok, lines = check(out)
    print(chr(10).join(lines))
    sys.exit(0 if ok else 1)
