# msways.py -- venice HLE's multisampled drawing done both ways the GPU can do it, compared: for
# regress.py ("ms two ways"; 2026-12-11), or by itself:
#
#   python tools/re/msways.py [DIR]         (DIR: the frames kept there, msN.fb and msN_M.fb)
#
# gfx/vk.asm draws a multisampled record in a pass that has as many samples a pixel as the RE: the
# device finds the samples a triangle covers, its fragment is shaded once, and the pixels' samples
# are averaged after the pass (resolve.comp).  On a device that can't place its samples where the
# RE has them the pass has one sample a pixel, and gl.frag finds the RE's samples in it and
# averages them in each fragment (gl_pass; gfxview -M asks for that).  The two share the tests' and
# the writes' rules but not their code, and on a device that can do the first, nothing else draws
# the second.
#
# What is drawn: backtrace (IRIX 5.3's OpenGL; build/re/bt2.mpgtrace) from one of its glClears to
# the next, its context made multisampled as the GEs are told to (u.hi 44, 45 and 4F,
# docs/re/hle-irisgl.md: the samples, their places as IRIX 6.2 sends them, the colour's bits), on
# two RM4s with 8 samples of 12-bit colour and on four with 16 of RGB 8/8/8; then over it, a cell a
# line of OPS, triangles, lines and points at random through each thing a sample can go through,
# the two upper rows over the clear colour.
# They agree but for the rounding of what the device interpolates, which logic ops and tests at the
# samples make more of: a pixel in some thousand.  Venice JIT isn't in the comparison, which is of
# venice HLE's two ways (its blending, colour mask and logic op over the samples, which until
# 2026-12-11 it drew without, are regress.py's "ms operations": docs/re-raster.md "The program in
# a multisample layout").
import math, os, random, re, struct, sys
from concurrent.futures import ThreadPoolExecutor
sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
import cutdraw, inproc, splice
from common import ROOT, fb_band, fb_diff, fb_read

TRACE = os.path.join(ROOT, 'build', 're', 'bt2.mpgtrace')
FROM, TO = 77014160, 77339656           # (its first glClear, and its second)
ON = {2: ['144 1 0 2 1.0 8 20 0', '145 0 3f 1a c 20 2d 1 16 33', '14F 2228428A'],
      4: ['144 1 0 2 1.0 10 20 0', '145 0 1 25 14 2b 1a 3e f 30 11 2e d 32 3 3c 1f 20', '14F 18000000']}
WHAT = {2: '8 samples of 12-bit colour', 4: '16 samples of RGB 8/8/8'}
FEW = 100                               # (the pixels that may differ by over 64 / 4095)

# splice.py's commands, tag first; G the geometry, Q a square over the cell, S a polygon pattern
OPS = '''
G
98 BE2;A2 302 303;G
98 BE2;A2 1 1;A3 8007;G
98 BE2;A2 1 1;A3 800B;G
98 BE2;A2 306 300;G
A4 1 0 0 1;G
98 BE2;A2 302 303;A4 0 1 1 0;G
143 6;G
143 1;A4 1 1 0 1;G
98 B71;G
98 B71;95 3;G;98 BE2;A2 302 303;Q
98 B71;G;95 6;83 0;98 BE2;A2 1 1;Q
98 B71;A4 0 0 0 0;G;A4 1 1 1 1;Q
98 B90;A5 207 1 1;A6 1E00 1E00 150A;G;A5 202 1 1;A6 1E00 1E00 1E00;Q
98 B71;98 B90;A5 207 1 1;A6 1E00 150A 1E01;G;99 B71;A5 202 1 1;A6 1E00 1E00 1E00;98 BE2;A2 302 303;Q
98 B44;9B 405;G
98 B44;9B 404;98 B71;G
94 0;G
98 809E;98 B71;G
98 809E;98 809F;98 BE2;A2 302 303;G
97 0 0.55 0;98 80A0;98 BE2;A2 302 303;G
97 1 0.55 0;98 80A0;98 B71;G
98 BC0;9A 204 0.4;G
B3 0 S;98 B42;98 BE2;A2 302 303;G
F1 408;98 BE2;A2 302 303;G
98 B10;98 B20;98 BE2;A2 302 303;G
'''.split('\n')[1:-1]
COLS, ROWS = 6, 5
RESET = ['99 ' + cap for cap in 'B50 B71 BE2 B60 B44 BC0 B10 B20 B41 BF2 B90 B42 DE1 809E 809F 80A0'.split()] + [
    'F1 405', 'A4 1 1 1 1', '143 3', '83 1', '95 1', 'A3 8006', '94 1', '97 0 1.0 0']

def floats(*v): return ' '.join('%.5f' % x for x in v)

def matrix(sx, sy, x, y): return '6B ' + floats(sx, 0, 0, 0, 0, sy, 0, 0, 0, 0, 1, 0, x, y, 0, 1)

def commands():
    """OPS, as splice.py's commands: the depth and the stencil cleared, the upper rows' colour too (a
    pixel a clear writes is tagged: its samples are its colour, kept in the buffer alone), then each
    line's cell."""
    rnd = random.Random(1)
    u = lambda a=1.0: rnd.uniform(-a, a)
    colour = lambda: '73 ' + floats(*(rnd.random() for _ in range(4)))
    def some(begin, n):
        out = [begin + ' 0']
        for _ in range(n): out += [colour(), 'F ' + floats(u(), u(), u(.9))]
        return out + ['8 0']
    fan = ['5D 0', colour(), 'F 0.1 0.05 0.2']
    for i in range(14): fan += [colour(), 'F ' + floats(.8 * math.cos(i * .4833), .8 * math.sin(i * .4833), u(.5))]
    geometry = some('5B', 24) + fan + ['8 0', 'A9 3.0'] + some('58', 8) + ['AA 5.0'] + some('57', 4)
    square = ['73 1.0 0.0 1.0 0.5', '5B 0'] + [
        'F %d.0 %d.0 0.0' % xy for xy in ((-1, -1), (1, -1), (1, 1), (-1, -1), (1, 1), (-1, 1))] + ['8 0']
    pattern = ' '.join('%X' % (0xF0F0F0F0 if i & 4 else 0x0F0F0F0F) for i in range(32))
    out = RESET + ['8B 1', matrix(1, 1, 0, 0), '8B 2', matrix(1, 1, 0, 0), '89 1.0', '8A 0', '87 500', '8B 1',
                   '88 4000 0.25 0.5 0.75 1.0', '98 C11', 'C8 0 190 400 190', '87 4000', '99 C11']
    for k, ops in enumerate(OPS):
        x, y = (2 * (k % COLS) + 1) / COLS - 1, (2 * (k // COLS) + 1) / ROWS - 1
        out += RESET + [matrix(.95 / COLS, .95 / ROWS, x, y)]
        for c in ops.split(';'): out += geometry if c == 'G' else square if c == 'Q' else [c.replace('S', pattern)]
    return out + RESET

def draw(rms, rec, cut, fb, how):
    """One way's frame into fb -> how many passes' samples it averaged (gfxview -T's log)."""
    feed = lambda h: cutdraw.replay(TRACE, '-', [cut], True, rms=rms, gw=False, splice=(FROM, rec), stdout=h)
    v = inproc.view(['gfxview', '-', '-F', str(fb), '-q', '-T', *how, *cutdraw.view_args(None, rms)], feed=feed)
    log = v.stdout + v.stderr
    if v.returncode: raise inproc.Failed('gfxview failed (exit %x): %s' % (v.returncode, log[-400:]))
    m = re.search(r"GPU's time: resolve \d+ us in (\d+) passes", log)
    return int(m.group(1)) if m else 0

def differing(a, b):
    """Two frames -> the colour buffers' pixels that differ, those by 16 / 4095 or more and those
    by over 64; the other planes' pixels that differ."""
    w, _, A = fb_read(a)
    B, band, n, other = fb_read(b)[2], fb_band(w), [0, 0, 0], 0
    for i in fb_diff(A, B)[0]:
        if i % w >= 2 * band: other += 1; continue
        d = max(abs(p - q) for p, q in zip(struct.unpack_from('<3H', A, 8 * i), struct.unpack_from('<3H', B, 8 * i)))
        n[0] += d > 0; n[1] += d >= 16; n[2] += d > 64
    return n, other

def check(keep=None):
    """The check, at each of ON's RM counts -> regress.py's results."""
    out = keep or os.path.join(inproc.WORK, 'msways'); os.makedirs(out, exist_ok=True)
    with open(TRACE, 'rb') as f:
        f.seek(FROM); frame = f.read(TO - FROM)
    results = []
    with inproc.frames(2 * len(ON)) as mems, ThreadPoolExecutor(2 * len(ON)) as ex:
        runs = []
        for k, (rms, on) in enumerate(ON.items()):
            recs = splice.records(on) + frame + splice.records(commands())
            rec = os.path.join(out, 'ms%d.rec' % rms)
            with open(rec, 'wb') as f: f.write(recs + splice.records(['97 0 1.0 0']))
            fbs = mems[2 * k:2 * k + 2]
            runs.append((rms, fbs, [ex.submit(draw, rms, rec, FROM + len(recs), fb, how) for fb, how in zip(fbs, ([], ['-M']))]))
        for rms, fbs, (a, b) in runs:
            passes, none = a.result(), b.result()
            n, other = differing(*fbs)
            if keep:
                for fb, name in zip(fbs, ('ms%d.fb', 'ms%d_M.fb')): open(os.path.join(keep, name % rms), 'wb').write(fb.data())
            results.append(('ms', 'two ways', passes > 0 and not none and not other and n[2] <= FEW,
                "venice HLE's, %s: in %d N-sample passes, and (gfxview -M) a fragment a pixel: %d colours differ, %d by "
                "16 / 4095 or more, %d by over 64%s" % (WHAT[rms], passes, *n, ', and %d other pixels' % other if other else '')))
    return results

if __name__ == '__main__':
    results = check(sys.argv[1] if len(sys.argv) > 1 else None)
    for name, what, ok, msg in results: print('%-4s %s %s: %s' % ('PASS' if ok else 'FAIL', name, what, msg))
    sys.exit(not all(r[2] for r in results))
