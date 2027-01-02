"""vertchk.py [NAME...] [--cases N] [--seed S] [--show K]: does venice HLE make of a vertex what SGI's microcode does?
No graphics card, no window (docs/re-tests.md "Random vertices").  regress.py runs it too.

Random triangles go into recorded programs' states (CHECKS: IRIS GL's and OpenGL's, of each IRIX), in RGB and in
colour-index mode, each with matrices, a scale command, materials, lights, a lighting model, a tracked colour and texgen
of its own.  They go through getest twice:

  - venice JIT runs SGI's own ge.u and gives the triangles as the GEs hand them to the rasterizer: the edges, and the
    planes of the colours and the texture coordinates, which are taken at the corners here;
  - venice HLE gives its draw records, and gl.vert itself, translated to C++ (spvsame.py; clang-cl compiles it), makes
    the corners' places, colours and texture coordinates of them.

A triangle fails that is off by more than LIMITS at a corner.  The triangles stay clear of the slips of SGI's that venice
HLE leaves out on purpose: scene() names them.

  NAME        these checks only ("opengl 6.5", "opengl 6.5 index"); one whose recording isn't there is left out
  --cases N   so many triangles a check (400)
  --seed S    others than the usual ones
  --show K    each check's K worst: what the two made of each corner, and the commands
Exit 1 if a triangle failed."""
import argparse, ctypes, math, os, random, re, struct, sys, zlib
from types import SimpleNamespace as Scene
sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
import hleprobe as h, spvsame as spv
from common import ROOT, f2b
lay, V = h.lay, h.lay.V
WORK = os.path.join(ROOT, 'build', 'run', 'vertchk')

CHECKS = [                                      # name, recording, the place in it, the viewport there, library
    ('irisgl 5.3', 'build/re/hle/live/rec8.mpgtrace', '086:12', (1280, 1024), 'iris'),
    ('irisgl 6.2', 'build/gltest/live/gt5/gt5.mpgtrace', '172:62', (64, 64), 'iris'),
    ('opengl 5.3', 'build/re/bt2.mpgtrace', '172:1', (798, 763), 'gl53'),
    ('opengl 6.2', 'build/gltest/live/gt6/gt6.mpgtrace', '172:144', (256, 256), 'gl'),
    ('opengl 6.5', 'build/ip25/run/og1.trace', '187:7', (64, 64), 'gl')]
CASES = 400
# the most that a corner may be off, in RGB and in colour-index mode.  (The GEs take a highlight from a table of 256
# powers, the HLE from pow: half a step of it is 50 / 4095 a light, or 3 of 255 indexes.)
LIMITS = {'%.5f pixel': 1 / 64, '%.1f / 4095': 50, '%.6f texture': 1 / 1024}, {'%.5f pixel': 1 / 64, '%.1f index': 4}

# ---- the shader, as a program

MAIN = r'''
static Env env; static jmp_buf jb;
static void barrier() {}
/* rec's first n vertices through the shader: 16 floats each into out, gl_Position, col, colb and tc;
   its words' number, or 1 << 31 with a loop that doesn't end */
extern "C" __declspec(dllexport) u32 verts(const u32 *rec, u32 words, u32 n, const u32 *spec, u32 *out) {
    if (words > WORDS) return 1u << 31;
    for (u32 k = 0; k < n; k++) {
        E = &env; memset(E, 0, sizeof *E); memcpy(E->spec, spec, 64); memcpy(E->mem[1], rec, words * 4);
        E->in[%d][0] = k; budget = 1 << 20; enough = &jb; if (setjmp(jb)) return 1u << 31;
        vs_::setup(); vs_::run();
        for (int s = 0; s < 4; s++) { memcpy(out, E->out[s ? s - 1 : %d], 16); out += 4; } }
    return words; }
'''
FRAME = V['FB_W'], V['FB_H']
ALL = 2 ** 32 - 1                               # (layout.py's SPEC: every kind of record, every flag)
SPEC = struct.pack('<16I', *FRAME, 0, ALL, ALL, 0, ALL, ALL, *[0] * 8)

def shader():
    """build/gfx/gl_vert.spv as a function: a record's words -> its first three vertices, each (its place on the
    raster, the colour, the back's colour, s, t, 0, q in texels).  Translated and compiled when it is another"""
    src = open(os.path.join(h.inproc.BUILD, 'gfx', 'gl_vert.spv'), 'rb').read()
    dll = os.path.join(WORK, 'gl_vert_%08x.dll' % zlib.crc32(src + MAIN.encode()))
    if not os.path.exists(dll):
        for f in os.listdir(WORK):
            if f.startswith('gl_vert_'): os.remove(os.path.join(WORK, f))
        spv.S.G = spv.S.Grammar()
        try: spv.compiled(spv.HEAD + 'enum { GROUP = 1, ROUNDS = 1 };\nstatic int cur;\n#define cur_ u32(cur)\n'
                          + spv.Cpp(spv.S.Module(src), 'vs_').text() + MAIN % (spv.BUILTIN[42], spv.BUILTIN[0]), dll)
        except (SystemExit, OSError) as x: raise h.Bad('gl.vert as C++ doesn\'t compile: %s' % x)
    f = ctypes.CDLL(dll).verts; f.restype = ctypes.c_uint32
    def run(rec):
        out = ctypes.create_string_buffer(64 * 3)
        if f(struct.pack('<%dI' % len(rec), *rec), len(rec), 3, SPEC, out) != len(rec):
            raise h.Bad('a record of %d words doesn\'t go through the shader' % len(rec))
        return [(((1 - x / w) * FRAME[0] / 2, (1 - y / w) * FRAME[1] / 2), c[:4], c[4:8], c[8:])   # (it lies turned)
                for x, y, z, w, *c in (struct.unpack_from('<16f', out, 64 * k) for k in range(3))]
    return run

# ---- the triangles

dot = lambda a, b: sum(x * y for x, y in zip(a, b))
cross = lambda a, b: [a[1] * b[2] - a[2] * b[1], a[2] * b[0] - a[0] * b[2], a[0] * b[1] - a[1] * b[0]]
UNIT, ZERO = ([1.0, 0.0, 0.0], [0.0, 1.0, 0.0], [0.0, 0.0, 1.0]), [0.0] * 3
FRONT, BACK, BOTH = 0x404, 0x405, 0x408
EYE, OBJECT, SPHERE = 1, 2, 3                   # (texgen: OpenGL's modes from 0x2400 on, IRIS GL's from 2)

def inverse(M):
    d = dot(M[0], cross(M[1], M[2]))
    return [[x / d for x in cross(M[k - 2], M[k - 1])] for k in range(3)]    # (its rows)

class Dice(random.Random):
    def some(self, p): return self.random() < p
    def vec(self, lo, hi, n=3): return [self.uniform(lo, hi) for _ in range(n)]
    def unit(self):
        v = [self.gauss(0, 1) for _ in range(3)]; n = math.sqrt(dot(v, v))
        return [x / n for x in v]
    def matrix(self):
        """A turn, a turn with one scale, or one with a scale each way: its columns, and a move"""
        x, z = self.unit(), self.unit(); y = cross(z, x); n = math.sqrt(dot(y, y)); y = [a / n for a in y]
        s = self.vec(.3, 3); s = self.choice(([1.0] * 3, s[:1] * 3, s))
        return [[a * k for a in v] for v, k in zip((x, y, cross(x, y)), s)], self.vec(-.3, .3)
    def material(self, least):
        return Scene(em=self.vec(0, .3) if self.some(.3) else ZERO, am=self.vec(0, 1), df=self.vec(0, 1),
                     al=self.random(), sp=self.vec(0, 1), ix=sorted(self.vec(0, 255)),
                     sh=self.choice([s for s in (0.0, 1.0, 2.7, 10.0, 50.5, 128.0) if s >= least]))
    def light(self, i, widest):
        l = Scene(i=i, am=self.vec(0, .3) if self.some(.4) else ZERO, df=self.vec(0, 1), sp=self.vec(0, 1),
                  at=self.unit() + [0.0], to=[0.0, 0.0, -1.0], exp=0.0, cut=180.0, att=[1.0, 0.0, 0.0])
        if self.some(.6):                       # (at a place: a spot, attenuated, both or neither)
            l.at = self.vec(-2, 2) + [self.choice((1.0, 1.0, 1.0, self.uniform(.5, 2)))]
            if self.some(.5):
                l.to = [a - b for a, b in zip(self.vec(-.5, .5), l.at)]
                l.exp = self.choice((0.0, 1.0, 5.3, 20.0, 128.0))
                l.cut = self.choice((180.0, 90.0, self.uniform(10, widest)))
            if self.some(.5): l.att = [self.uniform(.2, 1), self.random(), self.random()]
        return l

def scene(r, lib, index, size):
    """A random triangle in a viewport of this size, and all that it is drawn with"""
    c = Scene(gl=lib != 'iris', local=r.some(.5), two=r.some(.3), unit=r.some(.5), model=r.vec(0, .3),
              track=r.randrange(6), face=r.choice((FRONT, BACK, BOTH)), colour=r.vec(0, 1, 4), at=r.matrix())
    c.lights = [r.light(i, 90 if c.gl else 180) for i in r.sample(range(8), r.choice((1, 1, 2, 3, 8)))]
    c.att = r.choice(c.lights).att              # (IRIS GL's one attenuation, the lighting model's)
    # Clear of SGI's slips (docs/re/hle-opengl.md "The ambient of a near light", "The one-light path").  COLOR_MATERIAL
    # counts in colour-index mode too; from a near light's ambient the GEs take off what a register holds, and from the
    # emission behind what a vertex before left there
    if c.gl and index: c.track = 0
    if c.gl and c.track in (2, 5) and (c.face != FRONT or c.track == 5 and lib == 'gl53'):
        for l in c.lights: l.exp, l.cut, l.att = 0.0, 180.0, [1.0, 0.0, 0.0]
    if c.gl and c.track == 1 and c.face != FRONT: c.two = False
    # With one light at infinity OpenGL's GEs light three vertices at a time, and the second and the third have a
    # highlight of shininess 0 behind them too
    least = 1 if c.gl and len(c.lights) == 1 else 0
    # Normals longer than 1 reach past the end of the front's table of powers into the back's (hle-irisgl.md "Past the
    # table's end"), and then into the lights': so they are no longer than that (top), and light no back.  IRIS GL
    # leaves old tables there: without a shininess, without a back and in colour-index mode
    long = r.some(.3) and (c.gl or not index)
    if long: c.two, least = False, max(least, not c.gl)
    c.front, c.back = r.material(least), r.material(least) if long or r.some(.7) else None
    top = 2 - .002 ** (1 / math.ceil(c.front.sh or 1)) if long else 1
    # the modelview M, t, a scale command after it, and N, the columns by which the GEs turn a normal: OpenGL's the
    # inverse's, after most scale commands 15 times too long (SGI's slip); IRIS GL's without M's scale, or of length 1
    M, t = c.view = r.matrix(); N = inverse(M) if c.gl else [[a / math.sqrt(dot(v, v)) for a in v] for v in M]
    s = [r.choice((1.0, 2.0, .5, -1.0, r.uniform(.2, 4))) for _ in range(3)]
    c.scale = r.choice((None, None, s[:1] * 3, s))
    if c.scale:
        M = [[a * k for a in v] for v, k in zip(M, c.scale)]
        if c.gl and f2b(s[0]) & f2b(c.scale[1]) & f2b(c.scale[2]) & 0x7fffffff:
            N = [[a * 15 / k for a in v] for v, k in zip(N, c.scale)]
    # texgen, and a texture matrix, whose q isn't 1 where s lies from 0 to 1.  A flat triangle has no sphere map: the GEs
    # make only the normal that they light 1 long for it, the HLE each
    c.gen, c.plane = r.randrange(4), [r.vec(-1, 1, 4), r.vec(-1, 1, 4)]
    c.turn = (*r.matrix(), [r.uniform(-.5, .5) * (c.gen in (0, SPHERE)), 0.0, 0.0]) if r.some(.5) else (UNIT, ZERO)
    c.smooth = c.gen == SPHERE or r.some(.7)
    # the corners, placed in eye space (w = 1 + c.w z): on whole pixels, on sixteenths (the GEs' grid) or on 256ths, but
    # for their rounding, so never where that alone decides between two places of the grid
    c.w, inv, e, grid = r.choice((0.0, r.uniform(-.6, .6))), inverse(M), r.vec(-.7, .7), r.choice((1, 16, 256, 256))
    area = 0
    while abs(area) < .02:                      # (not too thin)
        P = [[round((x + y + 1) * a / 2 * grid) / grid * 2 / a - 1 for x, y, a in zip(e, r.vec(-.25, .25), size)]
             for _ in range(3)]
        (ax, ay), (bx, by), (cx, cy) = P; area = (bx - ax) * (cy - ay) - (cx - ax) * (by - ay)
    c.points = []
    for x, y in P:
        z = (e[2] + r.uniform(-.5, .5)) / 2; w = 1 + c.w * z; q = [a - b for a, b in zip((x * w, y * w, z), t)]
        n = r.unit(); m = [sum(N[k][j] * n[k] for k in range(3)) for j in range(3)]
        n = [a * r.uniform(.3, top) / math.sqrt(dot(m, m)) for a in n]
        c.points.append((r.vec(0, 1, 2), n, [dot(v, q) for v in inv]))
    return c

# ---- their commands, in hex as splice.py takes them: a whole number as it is, a float by its bits

words = lambda *v: ' '.join('%x' % (x if isinstance(x, int) else f2b(x)) for x in v)
load = lambda M, t, q=(0.0, 0.0, 0.0): '6b ' + words(*(x for v, k in zip(M, q) for x in (*v, k)), *t, 1.0)

TEX = 128                                       # (the texture's size, which TEXTURE binds)
TEXTURE = '6d 1 9 3f800000 3f800000 4 77 0 0 0 0 0 65 0 0 0 0 0 0 0 0 0 0 0 0 0 0 0 0 8 0'
END = ['184 3f800000 3f800000'] * 40            # (commands that draw nothing: the GEs' last batch comes out)
TRACKED = 0, 0x1600, 0x1200, 0x1201, 0x1202, 0x1602     # (COLOR_MATERIAL's modes, by lmcolor's numbers)
# every light's ambient product 0 in every GE, whatever the triangle before left there
CLEAR = [x % (0x4000 + i) for i in range(8) for x in ('79 %x 1203 0 0 0 3f800000', '79 %x 1207 40000000 0 0 0',
                                                      '79 %x 1200 0 0 0 0', '98 %x')]

def setup(lib, index):
    o = ['8b 2', load(UNIT, ZERO)] + (['137 0', '150 ' + words(4095.0)] if index else [TEXTURE])
    return o + (['132 ' + words(1.0)] if lib == 'iris' else ['%x de1' % (0x98 + index), '98 b50'] + [
        '99 %x' % cap for cap in (0xb71, 0xbe2, 0xbc0, 0xb60, 0xb44, 0xde0)])

def script(c):
    """The scene's commands (docs/re/hle-opengl.md, hle-irisgl.md)"""
    first, lights, colour, begin = (opengl if c.gl else irisgl)(c)
    push, pop = ('8e 0', '8f 0') if c.gl else ('8e deadbeef', '8f deadbeef')
    return ['8b 1', load(UNIT, ZERO, (0.0, 0.0, c.w)), '8b 3', load(*c.turn), '8b 2', '94 %d' % c.smooth, *first,
            push, load(*c.at), *lights, pop, *colour,
            push, load(*c.view), *(['8d ' + words(*c.scale)] if c.scale else []), begin,
            *(x + words(*v) for p in c.points for x, v in zip(('31 ', '19 ', '0f '), p)), '08 0', pop]

def opengl(c):
    """What OpenGL sends before the lights, at them (under their matrix) and after them, and its glBegin"""
    on = lambda b, cap: '%x %x' % (0x98 if b else 0x99, cap)
    each = lambda tag, of, rows: ['%x %x %x %s' % (tag, of, name, words(*v, *[0] * (4 - len(v)))) for name, v in rows]
    first = ['99 b57', *CLEAR, *(on(False, 0x4000 + i) for i in range(8)), on(c.unit, 0xba1),
             *('80 %x %s 0 0 0' % (x, words(float(b))) for x, b in ((0xb51, c.local), (0xb52, c.two))),
             '80 b53 ' + words(*c.model, 1.0)]
    for face, m in (BOTH, c.front), (BACK, c.back):
        if m: first += each(0x77, face, ((0x1600, m.em + [1.0]), (0x1200, m.am + [1.0]), (0x1201, m.df + [m.al]),
                                         (0x1202, m.sp + [1.0]), (0x1601, [m.sh]), (0x1603, m.ix)))
    lights = []
    for l in c.lights:
        lights += each(0x79, 0x4000 + l.i, (
            (0x1200, l.am + [1.0]), (0x1201, l.df + [1.0]), (0x1202, l.sp + [1.0]), (0x1203, l.at), (0x1204, l.to),
            (0x1205, [l.exp]), (0x1206, [l.cut]), *((0x1207 + k, [a]) for k, a in enumerate(l.att))))
        lights.append(on(True, 0x4000 + l.i))
    for k, p in enumerate(c.plane):
        if c.gen in (EYE, OBJECT): lights.append('ab %x %x %s' % (0x2000 + k, 0x2503 - c.gen, words(*p)))
        if c.gen: lights.append('ac %x 2500 %s' % (0x2000 + k, words(float(0x23ff + c.gen))))
        lights.append(on(c.gen, 0xc60 + k))
    track = ['56 %x %x' % (c.face, TRACKED[c.track]), '98 b57'] if c.track else []
    return first, lights, track + ['73 ' + words(*c.colour)], '5b 0'

def irisgl(c):
    """The same in IRIS GL"""
    made = lambda tag, m: tag + ' ' + words(*m.em, *m.am, *m.df, m.al, *m.sp, 0, m.sh, m.ix[0], m.ix[1] - m.ix[0],
                                            m.ix[2] - m.ix[0])
    first = [*('135 %d' % i for i in range(8)), made('4b', c.front), made('4c', c.back) if c.back else '133 deadbeef',
             '136 ' + words(*c.model, float(c.local), float(c.two), *c.att), '124 %d' % c.unit]
    lights = ['134 %x %s f' % (l.i, words(*l.am, *l.df, *l.at, l.exp, l.cut, *l.to)) for l in c.lights]
    for k, p in enumerate(c.plane):
        if c.gen: lights.append('16a %d %d %s' % (k, c.gen + 1, words(*p)))
        lights.append('169 %d %d' % (k, c.gen > 0))
    return first, lights, ['4d %d' % c.track, '1e ' + words(*c.colour)], '04 0'

# ---- what the two modes make of them

s32 = lambda v: v - (v >> 31 << 32)
s64 = lambda lo, hi: (lo | hi << 32) - (hi >> 31 << 64)

def records(path, n):
    """GETEST_RECS's file from its n-th last marker on, as records"""
    d, W = open(path, 'rb').read(), lay.DRAW_WORDS
    marks = [m.start() for m in re.finditer(b'\xff', d[3::4 * W]) if d[4 * W * m.start() + 2] == 255]
    return [struct.unpack_from('<%dI' % W, d, 4 * W * k) for k in range(marks[-n], len(d) // (4 * W))]

def triangle(r, a, b, p):
    """Venice JIT's triangle of these entries (p the perspective one, or None) -> its corners; its colour (R, G, B, A
    of 4095) and texture coordinate (s, t) as a function of a place on the raster"""
    x0, y0 = r[lay.TRI_XS] + .5, r[lay.TRI_YS] + .5; sg, c = s32(a[lay.TRI1_SG]), s32(a[lay.TRI1_C])
    E = [(s64(*a[lay.TRI1_E + 2 * k:lay.TRI1_E + 2 * k + 2]), s32(a[lay.TRI1_EA + k]) * c,
          s32(a[lay.TRI1_EB + k]) * sg) for k in range(3)]
    at = []
    for (e, i, j), (f, u, v) in ((E[0], E[1]), (E[0], E[2]), (E[1], E[2])):
        det = i * v - j * u; at.append((x0 + (j * f - v * e) / det, y0 + (u * e - i * f) / det))
    P = [(s32(a[lay.TRI1_COL + k]), s32(b[lay.TRI2_COLDX + k]), s32(b[lay.TRI2_COLDY + k])) for k in range(4)]
    if p: P += [[s64(*p[w + 2 * k:w + 2 * k + 2]) for k in range(3)] for w in (lay.TRIP_S, lay.TRIP_T, lay.TRIP_W)]
    else: P += [[*map(s32, b[w:w + 3])] for w in (lay.TRI2_U, lay.TRI2_V)] + [(1 << 16, 0, 0)]
    def planes(x, y):
        *col, s, t, w = (v + dx * (x - x0) + dy * (y - y0) for v, dx, dy in P); w *= TEX * (4 if p else 1)
        return [v / 4096 for v in col] + [s / w, t / w]
    return at, planes

def triangles(R):
    return [triangle(*R[i:i + 3], R[i + 3 + (r[lay.TRI_FLAGS] >> 3 & 1)] if r[lay.TRI_FLAGS] & 4 else None)
            for i, r in enumerate(R) if r[0] == lay.DRAW_TRI]

def draws(R):
    """Venice HLE's GL records, each all its words"""
    return [sum(R[i:i + r[V['GL_ENTS']]], ()) for i, r in enumerate(R) if r[0] == lay.DRAW_GL and r[V['GL_ENTS']]]

def run(name, trace, at, size, lib, index, cases, seed):
    """A check's triangles through both modes -> their scenes, each with c.off, the most its corners are off (LIMITS'
    order), and c.said, where the two have them and what they made of them"""
    out = os.path.join(WORK, name.replace(' ', '_')); path = os.path.join(out, 'case')
    for d in out, h.WORK: os.makedirs(d, exist_ok=True)
    r = Dice('%s %d' % (name, seed)); S = [scene(r, lib, index, size) for _ in range(cases)]
    L = setup(lib, index) + [l for c in S for l in script(c)] + END
    with open(path + '.txt', 'w') as f: f.write('\n'.join(L) + '\n')
    trace, ins, _ = h.spliced(dict(name=path, kind='words', trace=trace, at=at), out)
    def replay(m):
        recs = os.path.join(out, m + '.recs')
        try: h.getest(['-t', trace, 'NUL'], m, out, ins, GETEST_RECS=recs); return records(recs, len(L))
        finally: os.path.exists(recs) and os.remove(recs)       # (up to 90 MB)
    got = h.both(replay); T, G = triangles(got['jit']), draws(got['hle'])
    if len(T) != cases or len(G) != cases: raise h.Bad('%d and %d triangles of %d' % (len(T), len(G), cases))
    shade = shader()
    for c, (corners, planes), g in zip(S, T, G):
        P = shade(g); (ax, ay), (bx, by), (cx, cy) = (p[0] for p in P); c.off, c.said = [0.0] * 3, []
        back = c.two and (bx - ax) * (cy - ay) < (cx - ax) * (by - ay)      # (clockwise)
        for (x, y), col, colb, (s, t, _, q) in P:
            u, v = min(corners, key=lambda o: abs(o[0] - x) + abs(o[1] - y))
            jit, hle = planes(u, v), [*(colb if back else col), s / q / TEX, t / q / TEX]
            if index: jit, hle = jit[:1], hle[:1]
            # (a colour's field in the GEs' triangle has 25 bits; a coordinate's loses its whole textures)
            apart = ([x - u, y - v], [(a - b + 4096) % 8192 - 4096 for a, b in zip(jit[:4], hle)],
                     [(a - b + .5) % 1 - .5 for a, b in zip(jit[4:], hle[4:])] or [0])
            c.off = [max(o, *(abs(v) if v == v else math.inf for v in k)) for o, k in zip(c.off, apart)]    # (a NaN is off)
            c.said.append(((u, v), jit, (x, y), hle))
    return S

def check(names=(), cases=CASES, seed=1, show=0):
    """Every check, or the named ones, whose recording is there -> regress.py's rows: group, name, passed, what was seen"""
    told = lambda v: ' '.join('%.6g' % x for x in v)
    for name, trace, *how in CHECKS:
        for index, limits in enumerate(LIMITS):
            full = name + ' index' * index
            if names and full not in names or not os.path.exists(os.path.join(ROOT, trace)): continue
            try: S = run(full, trace, *how, index, cases, seed)
            except h.inproc.Failed as x: yield 'vertices', full, False, str(x); continue
            far = lambda c: max(a / b for a, b in zip(c.off, limits.values())); bad = sum(far(c) > 1 for c in S)
            yield 'vertices', full, not bad, '%d triangles, %d off; the most: %s' % (cases, bad, ', '.join(
                said % max(c.off[k] for c in S) for k, said in enumerate(limits)))
            for c in sorted(S, key=far, reverse=True)[:show]:
                print('triangle %d, off %s' % (S.index(c), told(c.off)))
                for a, jit, b, hle in c.said:
                    print('  venice JIT  %s: %s\n  venice HLE  %s: %s' % (told(a), told(jit), told(b), told(hle)))
                print('    ' + '\n    '.join(script(c)))

def main():
    ap = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    ap.add_argument('names', nargs='*', metavar='NAME')
    for name, usual in ('--cases', CASES), ('--seed', 1), ('--show', 0): ap.add_argument(name, type=int, default=usual)
    a = ap.parse_args(); passed = []
    for _, name, ok, said in check(a.names, a.cases, a.seed, a.show):
        print('%s %-16s %s' % ('PASS' if ok else 'FAIL', name, said)); passed.append(ok)
    if not passed: print('no such check, or none of the recordings is there')
    return 0 if passed and all(passed) else 1

if __name__ == '__main__': sys.exit(main())
