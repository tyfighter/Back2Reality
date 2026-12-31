# smoothinject.py [out_dir] -- check smooth (antialiased) lines, points and polygons on electropaint's
# trace (build/re/ep4.mpgtrace, lsinject.py's state; docs/re-raster.md "Antialiasing"), and OpenGL's
# polygons on bt2's.  Checks of what the GEs send and what venice HLE makes of it, then streams for
# regress.py to draw:
#   - the tables: linesmooth (u.hi 59) / pntsmooth (u.hi 5A) in both modes and the line width / point
#     size (u.lo A9 / AA) through a range of sizes, injected through repipe: every coverage table the
#     GEs load (passthrough 0x4100-0x413F) must equal ge_table / ge_pt_table, this file's
#     transcriptions of ge.u's own computation (read in 918's ge.u: sub_FFED3E38 the sizes' state,
#     sub_FFED4EB8 / sub_FFED4BA0 the line table, sub_FFED5440 / sub_FFED5060 the point table), which
#     gfx/hlegl.asm's sm_block also is;
#   - the bands: each injected smooth line's E1 and E2 2 units apart with slopes of length 1 / S
#     (S = ge_params' half width), so the band is 2 S pixels across; each smooth point's E1 / E2 and
#     E3 / E3 + E4 likewise, a square 2 S pixels across;
#   - venice HLE: smooth lines and points spliced into ep4's GL context and replayed by getest -c
#     with GETEST_HLE (hle_stream): the smooth block (gfx.inc DRAW_GL) of each line's kind-5 and each
#     point's kind-6 record must hold ge_params' S and the table for its mode and size;
#   - smooth polygons: polysmooth (u.hi 5B) PYSM_ON and PYSM_SHRINK, and OpenGL's POLYGON_SMOOTH
#     (u.lo 98 / 99 {0x0B41}) under each hint (u.lo BF {0x0C53}): COVGCtl 0x10 and each edge the plain
#     triangle's scaled so its larger slope part is 1, nothing else changed, the same for every mode
#     and hint; the model's count at each pixel (white triangles under blendfunction(BF_SA, BF_ZERO):
#     4095 count / 64) against the count of the 64 samples from the vertices the GEs drew (rerast
#     --polys), in exact integers; venice HLE's records of them kind 7, IRIS GL's and OpenGL's;
#   - the streams: smooth lines, points and polygons in several modes and sizes injected with --whole
#     (drawn over ep4's state), each run's .rast drawn by the reference model (rerast: NAME.fb), for
#     regress.py to compare gfxview's planes with (the JIT's raster against its model); and no
#     shaded polygon's pixel in a colour that wrapped (shade_wrong).
# Nothing here is checked against hardware: SGI's own frames, which have smooth lines and points, are
# (tools/re/venfb.py, ntgold.py; the coverage's scale and the lines' ends come from them: re-raster.md
# "Antialiasing"); no hardware output of a smooth polygon exists (its samples: INFERRED / GUESS).
# Exit code 0 when every check passes.  (check() is the model's checks, which hold while the model
# and this script are the same: regress.py keeps its verdict, inject.kept.  check_hle() is venice
# HLE's, which it runs every time.)
import os, sys, struct, math
from concurrent.futures import ThreadPoolExecutor
sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
import cutdraw, hleprobe, inject, splice
from common import fb_words, f32, b2f, sx
from aainject import table as table_loads

TRACE = os.path.join(inject.ROOT, 'build', 're', 'ep4.mpgtrace')
GLTRACE = os.path.join(inject.ROOT, 'build', 're', 'bt2.mpgtrace')
f2b = inject.f2b
WIDTHS = [0.5, 1.0, 1.25, 1.5, 1.75, 2.0, 2.5, 3.0, 4.5, 7.0, 16.0]
SIZES = [0.5, 1.0, 1.5, 2.0, 3.0, 4.0, 7.0, 12.0]
SEGS = [((-0.6, 0.5), (0.4, 0.5)), ((-0.6, 0.2), (0.4, 0.45)), ((-0.6, -0.1), (-0.1, 0.4)), ((0.2, -0.5), (0.3, 0.3))]
COLS = [(1.0, 1.0, 0.2, 1.0), (0.2, 1.0, 1.0, 1.0), (1.0, 0.3, 1.0, 1.0), (1.0, 1.0, 1.0, 0.5)]
PTS = [(-0.5, -0.4), (-0.31, -0.37), (-0.1, -0.42), (0.13, -0.3)]
TRIS = [[(-0.5, -0.3), (0.3, -0.2), (-0.1, 0.4)], [(0.35, -0.45), (0.6, -0.4), (0.4, 0.45)],     # (apart: the
        [(-0.7, 0.45), (-0.2, 0.47), (-0.69, 0.3)], [(0.65, 0.1), (0.7, 0.12), (0.64, 0.35)]]      # cover check)
TCOLS = [(1.0, 0.6, 0.2, 1.0), (0.2, 1.0, 0.4, 0.8), (0.3, 0.5, 1.0, 1.0), (1.0, 1.0, 1.0, 0.6)]
# the streams: name -> (kind, the smoothing word, width or size, blending SA / MSA); 'none' draws nothing
RUNS = {'none': None, 'plain': ('line', 0, 1.0, True), 'on1': ('line', 1, 1.0, True), 'sm1': ('line', 2, 1.0, True),
        'on3': ('line', 1, 3.0, True), 'sm3': ('line', 2, 3.0, True), 'sm1_5': ('line', 3, 1.5, True),
        'on1_noblend': ('line', 1, 1.0, False), 'pt_plain4': ('point', 0, 4.0, True), 'pt_on1': ('point', 1, 1.0, True),
        'pt_on4': ('point', 1, 4.0, True), 'pt_sm4': ('point', 2, 4.0, True), 'pt_sm1_5': ('point', 2, 1.5, True),
        'pt_on4_noblend': ('point', 1, 4.0, False), 'py_plain': ('poly', 0, 0, True), 'py_on': ('poly', 1, 0, True),
        'py_shrink': ('poly', 2, 0, True), 'py_noblend': ('poly', 1, 0, False), 'py_shade': ('poly', 1, 1, False)}    # (1: shaded)
# py_shade's corners: every edge of a triangle has a channel at 1.0 along it, and none is under 0.4
SHADES = [(1.0, 0.4, 1.0, 1.0), (1.0, 1.0, 0.4, 0.4), (0.4, 1.0, 1.0, 1.0)]

def ge_params(mode, w):
    """ge.u's half size S ([0x3348] for lines, [0x3328] for points) and HW ([0xFFF227E0] /
    [0xFFF227E4]) for the smoothing mode and the line width or point size w (the same rule)"""
    w = f32(w)
    hw = f32(f32(w * 0.5) - 0.5)
    if not (0.0 <= hw): hw = 0.0
    if mode == 1: s = 1.0 if w < 1.0 else f32(w * 0.5 + 0.5)
    else: s = 1.5 if w < 1.0 else f32(w * 0.5 + 1.0)
    return s, hw

def smooth_step(a, v, hw):
    """the smoother's profile at distance a, v = a - HW (sub_FFED4BA0 / sub_FFED5060): 1 below -1/2,
    two quartics to 0 at 3/2, the first another for lines under 2 pixels"""
    if not (0.5 > v):
        u = f32(v - 0.5)
        return f32(0.5 - u * ((u * 0.5 - 1.0) * f32(u * u) + 1.0))
    if not (-0.5 > v):
        p = f32(0.5 - v); q = f32(v + 0.5); w2 = f32(hw + hw)
        if p > w2:
            d26 = (1.5 - a - hw * 0.5) - a - hw * (0.25 - a - hw - 1.0)
            return f32(((0.5 - a) - hw * d26) + (q * ((q * 0.5 - 1.0) * f32(q * q) + 1.0) + w2))
        return f32(p + q * ((q * 0.5 - 1.0) * f32(q * q) + 1.0))
    return 1.0

def to_byte(r, w):
    if w < 1.0: r = f32(f32(w) * r)
    n = math.trunc(r * 256.0)
    return 255 if n > 255 or n < 0 else n

def ge_coverage(mode, w, t):
    """ge.u's line entry for the distance t (of the half band) from the middle: sub_FFED4BA0, its
    single (f32) and double steps as the GE takes them"""
    s, hw = ge_params(mode, w)
    a = f32(s * t)
    v = f32(a - hw)
    if mode == 1:                                   # SML_ON: the box filter
        if v < 0.0: v = 0.0
        r = f32(1.0 - v)
    else:
        r = smooth_step(a, v, hw)
    return to_byte(r, w)

def ge_table(mode, w):
    """The 64 passthrough words 0x4100-0x413F as the GEs load them for lines (sub_FFED4EB8): entry k,
    at t = (k + 1/2) / 64, in byte k & 3 of word 0x20 + (k >> 3) 4 + ((k >> 2) & 1); the rest 0"""
    words = [0] * 64
    t = f32(1.0 / 128)
    for k in range(64):
        words[0x20 + (k >> 3) * 4 + ((k >> 2) & 1)] |= ge_coverage(mode, w, t) << (8 * (k & 3))
        t = f32(t + 1.0 / 64)
    return words

def ge_pt_coverage(mode, w, x, y):
    """ge.u's point entry for the distances (x, y) (of S) from the middle: sub_FFED5060.  SMP_ON: a
    separable box filter (a square point); the smoother: the smooth step over the radius, 0 past 3/2
    (a round one)"""
    s, hw = ge_params(mode, w)
    ax, ay = f32(s * x), f32(s * y)
    if mode == 1:
        ax = 0.0 if ax < hw else f32(ax - hw)
        ay = 0.0 if ay < hw else f32(ay - hw)
        r = f32(((1.0 - ax) - ay) + f32(ax * ay))
    else:
        d = f32(math.sqrt(f32(f32(ax * ax) + f32(ay * ay))))   # (the GE's frsqr and two steps: the
        v = f32(d - hw)                                        # rounded root on every table seen)
        r = 0.0 if not (1.5 > v) else smooth_step(d, v, hw)
    return to_byte(r, w)

def ge_pt_table(mode, w, words=None):
    """The 64 words as the GEs load them for points (sub_FFED5440): a 16 x 16 grid, entry (i, j) at
    ((i + 1/2) / 16, (j + 1/2) / 16) in byte i & 3 of word 4 j + (i >> 2), every word but the line
    table's (bit 5 set, bit 1 clear: j >= 8 and i < 8), which keep what they hold (words)"""
    words = list(words or [0] * 64)
    yv = f32(1.0 / 32)
    for j in range(16):
        for q in range(4):
            wi = 4 * j + q
            if (wi & 0x20) and not (wi & 2): continue
            x0, word = f32(1.0 / 32 + q * 0.25), 0
            for b in range(4): word |= ge_pt_coverage(mode, w, f32(x0 + b / 16.0), yv) << (8 * b)
            words[wi] = word
        yv = f32(yv + 1.0 / 16)
    return words

def dense(words):
    """ge_table's 16 used words as venice HLE's smooth block has them: word j = 0x20 + (j >> 1) 4 + (j & 1)"""
    return [words[0x20 + (j >> 1) * 4 + (j & 1)] for j in range(16)]

def pt_dense(words):
    """ge_pt_table's 48 words outside the line table's quarter, in order (the smooth block's, raster.asm
    ed_smooth's): 0x00-0x1F, then 0x22 + ((d - 32) >> 1) 4 + (d & 1)"""
    return words[:32] + [words[0x22 + ((d - 32) >> 1) * 4 + (d & 1)] for d in range(32, 48)]

def lines(mode, w, blend=True):
    L = ['141 00000004 00000005' if blend else '141 00000001 00000000', '159 %08x' % mode, '0a9 %08x' % f2b(w)]
    for (a, b), c in zip(SEGS, COLS):
        cw = '01e %08x %08x %08x %08x' % tuple(f2b(v) for v in c)
        L += ['002 1', cw, '00a %08x %08x' % (f2b(a[0]), f2b(a[1])), cw, '00a %08x %08x' % (f2b(b[0]), f2b(b[1])), '008 1']
    return L

def points(mode, w, blend=True):
    L = ['141 00000004 00000005' if blend else '141 00000001 00000000', '15a %08x' % mode, '0aa %08x' % f2b(w)]
    for (x, y), c in zip(PTS, COLS):
        L += ['001 1', '01e %08x %08x %08x %08x' % tuple(f2b(v) for v in c), '00a %08x %08x' % (f2b(x), f2b(y)), '008 1']
    return L

def polys(mode, blend=True, white=False, shade=False):
    """TRIS under polysmooth(mode), blended by SA / MSA (white: every one white, by SA / ZERO, so a pixel is
    4095 count / 64), or not blended; shade: their corners in SHADES"""
    L = ['141 00000004 00000000' if white else '141 00000004 00000005' if blend else '141 00000001 00000000', '15b %08x' % mode]
    for t, c in zip(TRIS, TCOLS):
        cw = '01e %08x %08x %08x %08x' % tuple(f2b(v) for v in ((1.0, 1.0, 1.0, 1.0) if white else c))
        L.append('004 1')
        for k, (x, y) in enumerate(t):
            if shade: cw = '01e %08x %08x %08x %08x' % tuple(f2b(v) for v in SHADES[k])
            L += [cw, '00a %08x %08x' % (f2b(x), f2b(y))]
        L.append('008 1')
    return L

def case_script(case):
    kind, mode, w, blend = case
    if kind == 'line': return lines(mode, w, blend) + ['159 0', '0a9 %08x' % f2b(1.0), '141 00000001 00000000']
    if kind == 'poly': return ['094 1'] * w + polys(mode, blend, shade=w != 0) + ['15b 0', '141 00000001 00000000']
    return points(mode, w, blend) + ['15a 0', '0aa %08x' % f2b(1.0), '141 00000001 00000000']

def check_tables(out):
    """Both modes through WIDTHS (lines) and SIZES (points), one injection each: each load against
    ge_table / ge_pt_table.  The GE loads the table when the mode changes to one that smooths and
    when the size changes while it does (0 loads nothing), so the loads are, in order: the mode at
    size 1, each other size, size 1 again.  A point load carries the line table's words as they are"""
    ok, rep = True, []
    for kind, cmd, scmd, sizes, fn in (('lines', '159', '0a9', WIDTHS, None), ('points', '15a', '0aa', SIZES, ge_pt_table)):
        L, want = ['17a 0'], []
        for mode in (2, 1):
            L.append('%s %08x' % (cmd, mode)); want.append((mode, 1.0))
            for w in sizes:
                if w != 1.0: L.append('%s %08x' % (scmd, f2b(w))); want.append((mode, w))
            L += ['%s %08x' % (scmd, f2b(1.0)), '%s 0' % cmd]
            want.append((mode, 1.0))
        inject.model(out, kind + '_tables', TRACE, L, 500, whole=False, draw=False)
        loads = [[ld.get(0x4100 + j, 0) for j in range(64)] for ld in table_loads(os.path.join(out, kind + '_tables.rast'))]
        if fn: bad = [('mode %d size %g' % mw) for mw, ld in zip(want, loads) if ld != fn(mw[0], mw[1], ld)]
        else: bad = [('mode %d width %g' % mw) for mw, ld in zip(want, loads) if ld != ge_table(*mw)]
        if len(loads) != len(want): bad.append('%d loads, %d wanted' % (len(loads), len(want)))
        rep.append('%s\' tables: %d of %d (both modes, %g-%g) equal ge.u\'s function%s' % (kind, len(want) - len(bad),
                   len(want), sizes[0], sizes[-1], '' if not bad else '; wrong: ' + ', '.join(bad)))
        ok = ok and not bad
    return ok, rep

def check_band(out):
    """Smooth lines and points in both modes at sizes 1 and 3: each pair of edges 2 units apart with
    slopes 1 / S long: a line's E1 / E2 across it; a point's E1 / E2 and E3 / E3 + E4"""
    bad, n = [], {'line': 0, 'point': 0}
    cases = [(kind, mode, w) for kind in ('line', 'point') for mode in (1, 2) for w in (1.0, 3.0)]
    def one(case):                                      # (each its own injection, at once)
        kind, mode, w = case
        return inject.model(out, 'band_%s%d_%g' % (kind, mode, w), TRACE, ['17a 0'] + case_script((kind, mode, w, True)),
                            500, whole=False, fb=False, reglog='all')[2]
    with ThreadPoolExecutor(8) as ex: logs = list(ex.map(one, cases))
    for (kind, mode, w), err in zip(cases, logs):
        cur, s = {}, ge_params(mode, w)[0]
        for l in err.splitlines():
            t = l.split()
            if len(t) != 3 or t[0] != 'r': continue
            reg, v = int(t[1], 16), int(t[2], 16)
            cur[reg] = v
            if reg != (0x01 if kind == 'line' else 0x02): continue
            n[kind] += 1
            pairs = [(0x0c, 0x0f, 0x0d, False)] + ([(0x12, 0x40, 0x13, True)] if kind == 'point' else [])
            for ra, rb, rs, offset in pairs:
                ea = sx(cur[ra], 34) / 2.0 ** 19
                eb = (ea + sx(cur[rb], 34) / 2.0 ** 19) if offset else sx(cur[rb], 34) / 2.0 ** 19
                g = math.hypot(sx(cur[rs], 25), sx(cur[rs] >> 25, 23)) / 2.0 ** 19
                if abs(abs(eb - ea) - 2.0) > 1e-3 or abs(g * s - 1.0) > 2e-3:
                    bad.append('%s mode %d size %g: %.4f apart, slope x S %.4f' % (kind, mode, w, abs(eb - ea), g * s))
    return n['line'] > 0 and n['point'] > 0 and not bad, [
        'bands: %d smooth lines and %d smooth points, each 2 units across 2 S pixels%s' % (n['line'], n['point'],
        '' if not bad else '; wrong: ' + '; '.join(bad[:4]))]

def hle_stream(out, name, trace, at, L):
    """The commands L (a script's lines) through venice HLE in a trace's state: spliced in at
    hleprobe.py's AT (TAG:K; None: at the trace's end) -> what getest -c makes of them, the .rast's
    bytes from their first on.  (A glFinish after them, before which the last cut is made and the
    replay stops.)"""
    sp, rec, rast = (os.path.join(out, name + e) for e in ('.txt', '.rec', '.rast'))
    open(sp, 'w').write(chr(10).join(L + ['172 0']) + chr(10))
    ins = splice.script_records(sp)
    with open(rec, 'wb') as f: f.write(ins)
    byte = hleprobe.where(trace, at) if at else os.path.getsize(trace) // 8 * 8
    cutdraw.replay(trace, rast, [byte, byte + len(ins) - 8], True, gw=False, splice=(byte, rec))
    d, key, i = open(rast, 'rb').read(), struct.pack('<II', 0x09000000, byte // 8), -1
    while True:                                         # (cut 0's record: gfx/test/getest.asm)
        i = d.index(key, i + 1)
        if i % 8 == 0: return d[i:]

def hle_records(d, kinds):
    """The primitives of venice HLE's DRAW_GL records of the given kinds in a stream (0x0C000000 | k
    groups: k draw_ts in the next 14 k records, gfxview.asm), each with its record's (kind, the size
    [17], the smooth block).  kinds: {kind: the vertices of a primitive}"""
    got, i, n = [], 0, len(d) // 8
    while i < n:
        a, = struct.unpack_from('<I', d, 8 * i)
        if a >> 24 != 0x0c: i += 1; continue
        k = a & 0xffffff
        ws = struct.unpack_from('<%dI' % (28 * k), d, 8 * (i + 1))
        j = 0
        while j < k:
            if ws[28 * j] == 12 and ws[28 * j + 1]:
                r = ws[28 * j:28 * (j + ws[28 * j + 1])]
                if r[3] in kinds:
                    fl = r[7]
                    sb = r[27] + (25 if fl & 128 else 0) + (32 if fl & 256 else 0) + (7 if fl & 512 else 0) \
                         + (16 if fl & 2048 else 0) + (25 if fl & 4096 else 0)
                    got += [(r[3], b2f(r[17]), b2f(r[sb]), list(r[sb + 1:sb + 49]))] * (r[2] // kinds[r[3]])
                j += ws[28 * j + 1]
            else:
                j += 1
        i += 1 + 14 * k
    return got

def check_hle_lines(out):
    """venice HLE's kind-5 and kind-6 records (smooth lines and points spliced into ep4's GL
    context): each line's and point's smooth block against ge_params and the tables (those that
    follow each other in one mode and size share a record)"""
    lgroups = [(1, 1.0), (2, 1.0), (1, 3.0), (2, 1.5), (3, 0.5), (1, 2.25)]
    pgroups = [(1, 1.0), (2, 1.0), (1, 4.0), (2, 4.0), (2, 1.5), (1, 0.5), (3, 7.0)]
    L = ['17a 0']
    for mode, w in lgroups: L += lines(mode, w)
    L += ['159 0', '0a9 1.0']
    for mode, w in pgroups: L += points(mode, w)
    L += ['15a 0', '0aa 1.0', '141 00000001 00000000']
    got = hle_records(hle_stream(out, 'hle', TRACE, '004:11739', L), {5: 2, 6: 1})
    want = [(5, m, w) for m, w in lgroups for _ in SEGS] + [(6, m, w) for m, w in pgroups for _ in PTS]
    bad = []
    for (kind, m, w), (gk, gw, s, blk) in zip(want, got):
        tab = dense(ge_table(m, w)) if kind == 5 else pt_dense(ge_pt_table(m, w))
        if gk != kind or gw != f32(w) or s != ge_params(m, w)[0] or blk[:len(tab)] != tab:
            bad.append('%s mode %d size %g' % ('line' if kind == 5 else 'point', m, w))
    return len(got) == len(want) and not bad, [
        'venice HLE: %d smooth lines and %d smooth points (%d, %d wanted), %d with ge.u\'s S and table%s' % (
        sum(1 for g in got if g[0] == 5), sum(1 for g in got if g[0] == 6), len(lgroups) * len(SEGS),
        len(pgroups) * len(PTS), len(got) - len(bad), '' if not bad else '; wrong: ' + ', '.join(bad[:6]))]

def xy_polys(err):
    """Each XY_Poly in a run's register log (inject.model's, reglog 'all'), with the raster registers
    in force: {reg: word, 'word': its word}"""
    cur, polys = {}, []
    for l in err.splitlines():
        t = l.split()
        if len(t) != 3 or t[0] != 'r': continue
        reg, v = int(t[1], 16), int(t[2], 16)
        cur[reg] = v
        if reg == 0x00: polys.append(dict(cur, word=v))
    return polys

def poly_geom(p):
    """An XY_Poly's start pixel, scan directions and edges (V, a, b): raster.c tri_setup"""
    x0 = (p['word'] & 0x1fff) >> 4; x0 = x0 * 10 + ((p['word'] >> 1) & 7) * 2 + (p['word'] & 1)
    y0 = sx(p['word'] >> 34, 14)
    eds = [(sx(p.get(er, 0), 34), sx(p.get(sr, 0), 25), sx(p.get(sr, 0) >> 25, 23)) for er, sr in ((0x0c, 0x0d), (0x0f, 0x10), (0x12, 0x13))]
    sg = (1 if eds[0][2] > 0 else -1) if eds[0][2] else (1 if eds[0][0] > 0 else -1)
    return x0, y0, -1 if x0 & 1 else 1, sg, eds

TRI_REGS = (0x0c, 0x0d, 0x0f, 0x10, 0x12, 0x13, 0x15, 0x16, 0x17, 0x18, 0x19, 0x1a, 0x1b, 0x1c, 0x1d, 0x1e, 0x1f, 0x20, 0x21, 0x22, 0x23)

def smooth_edges(plain, sm):
    """'' when sm's edges are plain's scaled so each one's larger slope part is 1 (2^19) exactly, the
    same lines (at sm's start pixel the plain edge times the scale is sm's, within 1/1000 of a unit);
    else what isn't"""
    px, py, pc, psg, pe = poly_geom(plain)
    qx, qy, qc, qsg, qe = poly_geom(sm)
    for k in range(3):
        (V0, a0, b0), (V1, a1, b1) = pe[k], qe[k]
        g0, g1 = (a0 * pc, b0 * psg), (a1 * qc, b1 * qsg)
        if max(abs(a1), abs(b1)) != 1 << 19: return 'E%d slope (%d, %d)' % (k + 1, a1, b1)
        big = 0 if abs(g0[0]) > abs(g0[1]) else 1
        r = g1[big] / g0[big]
        if abs(g1[1 - big] - r * g0[1 - big]) > 2: return 'E%d not parallel' % (k + 1)
        Ep = V0 + g0[0] * (qx - px) + g0[1] * (qy - py)
        if abs(V1 - r * Ep) > (1 << 19) / 1000: return 'E%d moved %.4f' % (k + 1, (V1 - r * Ep) / 2.0 ** 19)
    return ''

def check_poly_edges(out):
    """TRIS plainly, under PYSM_ON and under PYSM_SHRINK (ep4), and one triangle in bt2's OpenGL state
    plainly, under POLYGON_SMOOTH with each hint (DONT_CARE, NICEST, FASTEST), plainly again: COVGCtl
    (0x46) bits 5:4 1 exactly while smoothing, each edge the plain one scaled (smooth_edges), every
    smooth version's registers the same"""
    bad, n = [], len(TRIS)
    ps = xy_polys(inject.model(out, 'poly_edges', TRACE, ['17a 0'] + polys(0) + polys(1) + polys(2) + ['15b 0', '141 00000001 00000000'],
                               500, whole=False, fb=False, reglog='all')[2])
    if len(ps) != 3 * n: bad.append('%d XY_Polys, %d wanted' % (len(ps), 3 * n))
    else:
        for k in range(n):
            p, on, sh = ps[k], ps[n + k], ps[2 * n + k]
            if (p.get(0x46, 0) & 0x3f, on.get(0x46, 0) & 0x3f, sh.get(0x46, 0) & 0x3f) != (0, 0x10, 0x10): bad.append('IRIS GL %d: COVGCtl' % k)
            if any(on.get(r) != sh.get(r) for r in TRI_REGS) or on['word'] != sh['word']: bad.append('IRIS GL %d: SHRINK differs' % k)
            e = smooth_edges(p, on)
            if e: bad.append('IRIS GL %d: %s' % (k, e))
    tri = ['05b 00000000', '073 1.0 0.6 0.2 1.0', '00f -0.5 -0.3 0.0', '00f 0.3 -0.2 0.0', '00f -0.1 0.4 0.0', '008 00000000']
    L = ['08b 00000001', '06b 1.0 0 0 0 0 1.0 0 0 0 0 1.0 0 0 0 0 1.0', '08b 00000002', '06b 1.0 0 0 0 0 1.0 0 0 0 0 1.0 0 0 0 0 1.0',
         '099 00000b50', '099 00000b71'] + tri + ['098 00000b41'] + tri + ['0bf 00000c53 00001102'] + tri \
        + ['0bf 00000c53 00001101'] + tri + ['099 00000b41'] + tri + ['0bf 00000c53 00001100', '172 00000000']
    gs = xy_polys(inject.model(out, 'poly_gl', GLTRACE, L, 1, ['--tag', '0x087'], whole=False, fb=False, reglog='all')[2])
    if len(gs) != 5: bad.append('OpenGL: %d XY_Polys, 5 wanted' % len(gs))
    else:
        if [g.get(0x46, 0) & 0x3f for g in gs] != [0, 0x10, 0x10, 0x10, 0]: bad.append('OpenGL: COVGCtl')
        if any(gs[k].get(r) != gs[1].get(r) for k in (2, 3) for r in TRI_REGS): bad.append('OpenGL: a hint changes the edges')
        e = smooth_edges(gs[0], gs[1])
        if e: bad.append('OpenGL: %s' % e)
    return not bad, ['smooth polygons: %d IRIS GL triangles under PYSM_ON and PYSM_SHRINK, 1 OpenGL under POLYGON_SMOOTH and its '
                     'three hints: COVGCtl 0x10, the plain edges scaled to slope 1, alike%s' % (n, '' if not bad else '; wrong: ' + '; '.join(bad[:4]))]

def tri_count(t, px, py):
    """The count of the 64 samples ((2 i + 1) / 16 of pixel (px, py), which spans [px, px + 1)) inside
    triangle t (three vertices in 1/32 pixels, integers), ties a plain triangle's (raster.c tri_cover)"""
    o = 1 if (t[1][0] - t[0][0]) * (t[2][1] - t[0][1]) - (t[1][1] - t[0][1]) * (t[2][0] - t[0][0]) > 0 else -1
    sx0, sy0, es = 32 * px + 2, 32 * py + 2, []
    for e in range(3):
        a, b = t[e], t[(e + 1) % 3]
        ex, ey = o * (b[0] - a[0]), o * (b[1] - a[1])
        gx, gy = -ey, ex                                # (per 1/32 pixel; samples 4 apart)
        tie = gx < 0 or (gx == 0 and gy < 0)
        base = ex * (sy0 - a[1]) - ey * (sx0 - a[0])
        hi = base + max(28 * gx, 0) + max(28 * gy, 0)
        if (hi < 0) if tie else (hi <= 0): return 0
        es.append((base, 4 * gx, 4 * gy, tie, base + min(28 * gx, 0) + min(28 * gy, 0)))
    if all((lo >= 0) if tie else (lo > 0) for base, gx, gy, tie, lo in es): return 64
    n = 0
    for j in range(8):
        for i in range(8):
            n += all((v >= 0) if tie else (v > 0) for v, tie in ((base + gx * i + gy * j, tie) for base, gx, gy, tie, lo in es))
    return n

def check_poly_cover(out):
    """The model's count at each pixel against tri_count from the vertices the GEs drew: TRIS white
    under PYSM_ON and blendfunction(BF_SA, BF_ZERO), over ep4's state (--whole), a pixel 4095 count /
    64 where the triangle reaches; the vertices from the plain triangles' decode (rerast --polys: on
    the 1/16-pixel grid's middles, exact in 1/32 pixels).  Each pixel must be within one sample of the
    count (the GEs' edges are fixed-point: a sample on or a hair from an edge can fall either way)"""
    def one(job):                                       # (the three injections at once)
        name, L, whole = job
        if not whole: return inject.model(out, name, TRACE, L, 500, ['--prim', '1'], whole=False, fb=False, rerast=['--polys'])[1]
        inject.model(out, name, TRACE, L, 500, ['--prim', '1'])
        return fb_words(os.path.join(out, name + '.fb'))
    jobs = [('cover_plain', ['17a 0'] + polys(0, white=True) + ['141 00000001 00000000'], False),
            ('cover_none', ['17a 0'], True),
            ('cover_smooth', ['17a 0'] + polys(1, white=True) + ['15b 0', '141 00000001 00000000'], True)]
    with ThreadPoolExecutor(3) as ex: dec, (w, h, N), (_, _, M) = list(ex.map(one, jobs))
    tris = []
    for line in dec.splitlines():
        t = line.split()
        if t and t[0] == 'poly' and t[2] != 'none':
            v = [float(x) * 32 for x in t[3:9]]
            if any(c != int(c) for c in v): return False, ['cover: a vertex off the 1/32 grid']
            tris.append([(int(v[0]), int(v[1])), (int(v[2]), int(v[3])), (int(v[4]), int(v[5]))])
    band = 1                                            # (ep4 draws into buffer 1 here: words 7-9)
    want = {}                                           # (in drawing order: a later triangle's pixel
    for t in tris:                                      # replaces an earlier one's)
        xs, ys = [p[0] for p in t], [p[1] for p in t]
        for py in range(min(ys) // 32 - 1, max(ys) // 32 + 2):
            for px in range(min(xs) // 32 - 1, max(xs) // 32 + 2):
                c = tri_count(t, px, py)
                if c: want[(px, py)] = 4095 * c // 64
                else: want.setdefault((px, py), 0)
    same = near = far = 0
    for (px, py), exp in want.items():
        if not (0 <= py < h and 0 <= px < 1280): continue
        i = (py * w + band * 1280 + px) * 4
        got = M[i] & 0xfff if M[i:i + 3] != N[i:i + 3] else 0
        if got == exp: same += 1
        elif abs(got - exp) <= 64: near += 1
        else: far += 1
    return len(tris) == len(TRIS) and far == 0 and near * 200 <= same, [
        'smooth polygons\' counts: %d of %d pixels as the vertices give, %d one sample apart, %d more%s' % (
        same, same + near + far, near, far, '' if len(tris) == len(TRIS) else '; %d of %d triangles decoded' % (len(tris), len(TRIS)))]

def gl_kinds(d):
    """Every DRAW_GL record in a stream (hle_stream's), in order: (kind [3], vertices [2])"""
    recs, i, n = [], 0, len(d) // 8
    while i < n:
        a, = struct.unpack_from('<I', d, 8 * i)
        if a >> 24 != 0x0c: i += 1; continue
        k = a & 0xffffff
        ws = struct.unpack_from('<%dI' % (28 * k), d, 8 * (i + 1))
        j = 0
        while j < k:
            if ws[28 * j] == 12 and ws[28 * j + 1]: recs.append((ws[28 * j + 3], ws[28 * j + 2])); j += ws[28 * j + 1]
            else: j += 1
        i += 1 + 14 * k
    return recs

def check_hle_poly(out):
    """venice HLE's records of smooth triangles: TRIS spliced into ep4's GL context plainly, under
    PYSM_ON, under PYSM_SHRINK, plainly; and bt2's triangle under POLYGON_SMOOTH as in check_poly_edges,
    spliced after bt2's end: kind 7 holding exactly the smoothed triangles' vertices"""
    bad = []
    for name, trace, L, at, want in (
            ('hlepoly', TRACE, ['17a 0'] + polys(0) + polys(1) + polys(2) + ['15b 0'] + polys(0) + ['141 00000001 00000000'],
             '004:11739', 2 * 3 * len(TRIS)),
            ('hlepoly_gl', GLTRACE, ['08b 00000001', '06b 1.0 0 0 0 0 1.0 0 0 0 0 1.0 0 0 0 0 1.0', '08b 00000002',
             '06b 1.0 0 0 0 0 1.0 0 0 0 0 1.0 0 0 0 0 1.0', '099 00000b50', '099 00000b71', '05b 00000000', '073 1.0 0.6 0.2 1.0',
             '00f -0.5 -0.3 0.0', '00f 0.3 -0.2 0.0', '00f -0.1 0.4 0.0', '008 00000000', '098 00000b41', '05b 00000000',
             '073 1.0 0.6 0.2 1.0', '00f -0.5 -0.3 0.0', '00f 0.3 -0.2 0.0', '00f -0.1 0.4 0.0', '008 00000000', '0bf 00000c53 00001102',
             '05b 00000000', '073 1.0 0.6 0.2 1.0', '00f -0.5 -0.3 0.0', '00f 0.3 -0.2 0.0', '00f -0.1 0.4 0.0', '008 00000000',
             '099 00000b41', '05b 00000000', '073 1.0 0.6 0.2 1.0', '00f -0.5 -0.3 0.0', '00f 0.3 -0.2 0.0', '00f -0.1 0.4 0.0',
             '008 00000000'], None, 6)):
        got = sum(v for k, v in gl_kinds(hle_stream(out, name, trace, at, L)) if k == 7)
        if got != want: bad.append('%s: %d kind-7 vertices, %d wanted' % (name, got, want))
    return not bad, ['venice HLE: smooth triangles in kind-7 records, IRIS GL\'s (PYSM_ON, PYSM_SHRINK) and OpenGL\'s (POLYGON_SMOOTH)%s' % (
                     '' if not bad else '; wrong: ' + '; '.join(bad))]

def shade_wrong(out):
    """py_shade's pixels -> (how many have a channel under its corners' 0.4, how many there are): with
    blending off a smooth polygon's pixel has the fragment's colour whole, and a plane past 1.0 that
    wraps gives 0 (docs/re-raster.md "The colour of a pixel covered in part": 697 did until 2026-12-27)"""
    (w, h, N), (_, _, P) = (fb_words(os.path.join(out, n + '.fb')) for n in ('none', 'py_shade'))
    bad = lit = 0
    for i in range(1280 * 4, w * h * 4, w * 4):         # (ep4 draws into buffer 1 here)
        if N[i:i + 5120] == P[i:i + 5120]: continue
        for j in range(i, i + 5120, 4):
            if N[j:j + 3] != P[j:j + 3]:
                lit += 1; bad += min(v & 0xfff for v in P[j:j + 3]) < 1636
    return bad, lit

def streams(out):
    """RUNS over ep4's whole state, each drawn by the model (NAME.fb) for regress.py's gfxview check; and
    py_shade's colours"""
    def one(item):
        name, case = item
        inject.model(out, name, TRACE, ['17a 0'] + (case_script(case) if case else []), 500, ['--prim', '1'])
    with ThreadPoolExecutor(len(RUNS)) as ex: list(ex.map(one, RUNS.items()))
    bad, lit = shade_wrong(out)
    return lit > 1000 and not bad, ['streams: %d runs drawn by the model (%s); %d of %d shaded polygons\' pixels wrapped'
                                    % (len(RUNS), ', '.join(RUNS), bad, lit)]

def parts(out, checks):
    """The checks at once (they wait on the model's runs) -> (whether all pass, their reports' lines)."""
    os.makedirs(out, exist_ok=True)
    with ThreadPoolExecutor(len(checks)) as ex: got = list(ex.map(lambda f: f(out), checks))
    return all(ok for ok, _ in got), [l for _, ls in got for l in ls]

def check(out):
    """The model's checks and the streams, their files in out -> (whether they pass, the lines)."""
    return parts(out, (check_tables, check_band, check_poly_edges, check_poly_cover, streams))

def check_hle(out):
    """Venice HLE's -> the same."""
    return parts(out, (check_hle_lines, check_hle_poly))

if __name__ == '__main__':
    out = sys.argv[1] if len(sys.argv) > 1 else os.path.join(inject.ROOT, 'build', 'run', 'smoothinject')
    (ok, rep), (hok, hrep) = check(out), check_hle(out)
    ok = ok and hok
    print(chr(10).join(rep + hrep + ['smooth lines, points and polygons: %s' % ('every check passed' if ok else 'FAILED')]))
    sys.exit(0 if ok else 1)
