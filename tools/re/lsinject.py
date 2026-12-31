# lsinject.py [out_dir] -- check IRIS GL's line stipple (setlinestyle / lsrepeat) on ep4's trace
# (build/re/ep4.mpgtrace, the state patinject.py uses).  A polyline of four segments in several
# directions is injected plainly, each segment alone, and through four patterns / repeats;
# setlinestyle's command is u.hi 78 (word 1 = the 16-bit pattern), lsrepeat's u.hi 79 (the
# factor), with setpattern(0) (u.hi 7A = 0) first so 0x418E = 0 and lines are edge primitives.
# The GE sends LineStp1 (0x42), LineStpCtl (0x4C) and before each segment StippleInit (0x51)
# (raster.c prim).  Two checks:
#   - StippleInit decodes as index = (n / repeat) & 15, count = n % repeat - repeat with the same
#     running count n under every repeat (n is the GE's: each segment's major-axis length at its
#     own precision, within 2 pixels of the XY_Line words' starts);
#   - the stippled run draws exactly the pixels of the segments drawn alone whose bit is set,
#     pixel i steps along the segment's major axis from its first vertex (x0, ys) taking bit
#     (index + (count + repeat + i) / repeat) & 15, the low bit first: the model's rule (the count
#     along the major axis: SGI's image of newtoy's fat_tex_stip_line, 2026-12-05; max(dx, dy)
#     until then, which put 1 or 2 of these segments' first pixels a bit on).
import os, sys
from concurrent.futures import ThreadPoolExecutor
sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
import inject
from patinject import frame, changed

TRACE = os.path.join(inject.ROOT, 'build', 're', 'ep4.mpgtrace')
f2b = inject.f2b
POLY = [(-0.3, -0.2), (0.25, -0.12), (0.2, 0.25), (-0.15, 0.2), (-0.12, -0.25)]
CASES = [('dash', 0x3333, 1), ('dash3', 0x3333, 3), ('dots', 0x0101, 2), ('long', 0x00ff, 1)]
def unx(xp): return (xp >> 4) * 10 + ((xp >> 1) & 7) * 2 + (xp & 1)

def run(out, name, style=None, poly=None, regs=False):
    """One run of the model (repipe --whole, rerast; inject.model: kept while its inputs are the
    same): the path of its frame-buffer dump and, with regs, the raster registers lsinject reads as
    they were written, [(reg, word)]: XY_Line (0x01) and StippleInit (0x51), RERAST_REGLOG_ONLY's
    (the whole log, ep4's replay's 8 million writes, took 17 s a run).  poly: the polyline (POLY);
    style: (pattern, repeat), or False for none."""
    L = ['17a 0']
    if style: L += ['178 00000000 %08x' % style[0], '179 %08x' % style[1]]
    if style is not False:
        L += ['002 1']
        for x, y in POLY if poly is None else poly:
            L += ['01e %08x %08x %08x %08x' % (f2b(1.0), f2b(1.0), f2b(1.0), f2b(1.0)), '00a %08x %08x' % (f2b(x), f2b(y))]
        L += ['008 1']
    if style: L += ['178 00000000 0000ffff', '179 00000001']
    err = inject.model(out, name, TRACE, L, 500, ['--prim', '1'], reglog='01,51' if regs else None)[2]
    return os.path.join(out, name + '.fb'), [(int(l.split()[1], 16), int(l.split()[2], 16)) for l in err.splitlines() if l.startswith('r ')]

def starts(regs):
    """The injected segments' first vertices (x0, ys), from the last len(POLY) - 1 XY_Line words."""
    w = [v for r, v in regs if r == 0x01][-(len(POLY) - 1):]
    return [(unx(v & 0x1fff), (v >> 34) & 0x3fff) for v in w], unx((w[-1] >> 13) & 0x1fff)

def check(out):
    """The check, its files in out -> (whether it passed, its report's lines)."""
    os.makedirs(out, exist_ok=True)
    lines = []
    # the runs at once (each its own files): nothing, the polyline plainly, each segment alone and
    # plainly, the polyline through each case's stipple
    runs = ([('none', False), ('plain', None, None, True)]
            + [('seg%d' % k, None, POLY[k:k + 2]) for k in range(len(POLY) - 1)]
            + [(name, (pat, rep), None, True) for name, pat, rep in CASES])
    with ThreadPoolExecutor(len(runs)) as ex:
        res = dict(zip([r[0] for r in runs], ex.map(lambda r: run(out, *r), runs)))
    none = frame(res['none'][0])
    line = changed(frame(res['plain'][0]), none)
    st, xend = starts(res['plain'][1])
    segs = [changed(frame(res['seg%d' % k][0]), none) for k in range(len(st))]
    # where the next segment starts, as an estimate of each one's major-axis length
    lens = [max(abs(st[k + 1][0] - st[k][0]), abs(st[k + 1][1] - st[k][1])) for k in range(len(st) - 1)]
    lines.append('plain: %d pixels (segments alone: %s), starts %s' % (len(line), [len(s) for s in segs], st))
    ok = len(line) > 100 and set().union(*segs) == line
    implied = []                                # (repeat, [running count mod 16 x repeat per segment])
    for name, pat, rep in CASES:
        got, regs = res[name]
        drawn = changed(frame(got), none)
        inits = [v & 0xfff for r, v in regs if r == 0x51][-len(st):]
        want = set()
        for k, (xa, ya) in enumerate(st):
            idx, cnt = inits[k] >> 8, (inits[k] & 0xff) - 256 + rep
            xs, ys = [x for x, y in segs[k]], [y for x, y in segs[k]]
            xm = max(xs) - min(xs) >= max(ys) - min(ys)         # (the major axis: none is near 45)
            for (x, y) in segs[k]:
                if pat >> ((idx + (cnt + (abs(x - xa) if xm else abs(y - ya))) // rep) & 15) & 1: want.add((x, y))
        implied.append((rep, [((v >> 8) * rep + (v & 0xff) - 256 + rep) % (16 * rep) for v in inits]))
        lines.append('%-6s %04x x%d: StippleInit %s; %d drawn, %d wanted, %d extra, %d missing' % (name, pat, rep,
              ' '.join('%03x' % v for v in inits), len(drawn), len(want), len(drawn - want), len(want - drawn)))
        ok &= drawn == want and 0 < len(want) < len(line)
    # one running count n per segment start must give every repeat's StippleInit
    # (fixed mod 16 x the repeats' common multiple: the one nearest the words' estimate)
    est = [sum(lens[:k]) for k in range(len(st))]
    counts = []
    for k in range(len(st)):
        fit = [n for n in range(4096) if all(n % (16 * r) == imp[k] for r, imp in implied)]
        counts.append(min(fit, key=lambda n: abs(n - est[k])) if fit else None)
    lines.append('running count: %s from StippleInit, %s from the words' % (counts, est))
    ok &= all(n is not None and abs(n - e) <= 2 * k for k, (n, e) in enumerate(zip(counts, est)))
    return ok, lines + ['PASS' if ok else 'FAIL']

if __name__ == '__main__':
    out = sys.argv[1] if len(sys.argv) > 1 else os.path.join(inject.ROOT, 'build', 'run', 'lsinject')
    ok, lines = check(out)
    print(chr(10).join(lines))
    sys.exit(0 if ok else 1)
