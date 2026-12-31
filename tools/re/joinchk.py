"""joinchk.py [TRACE ...] [--random A-B] [--with EXE] [--jobs N]: do venice HLE's joined records draw
what a record a primitive draws?  No graphics card, no window.

venice HLE puts neighbouring primitives into one draw record (gfx/hlegl.asm hgl_end_r, rec_split;
docs/re-hle.md "Primitives that follow each other").  Each trace goes through build/getest.exe twice,
in runs as the pipe's thread takes the FIFO (they join) and one store at a time (GETEST_ONE=1: they
don't), and build/primhash.exe takes both streams of records apart: the same primitives, in the
same order, in the same states, or it says which trace they differ in.

  TRACE ...       these; without any and without --random, corpus.txt's, gltest's, the probes', shadow's
                  and build/perf's
  --random A-B    random streams of primitives, attributes and state commands (seeds A to B, an IRIS GL
                  and an OpenGL one each) after a recorded program's trace or inside it, in whose
                  context they are drawn.  The state commands' words are recorded programs'.  A stream
                  that fails stays in build/run/joinchk
  --wild          with --random: states change inside long primitives too.  No GL allows that, and which
                  record a change counts from depends on where the records are full, so only the
                  number of primitives is compared (and that nothing crashes)
  --with EXE      a third way: another build's getest.exe
  --jobs N        so many at once (8)
Exit 1 if any differed."""
import argparse, array, glob, os, random, re, struct, subprocess, sys
from concurrent.futures import ThreadPoolExecutor

HERE = os.path.dirname(os.path.abspath(__file__))
ROOT = os.path.dirname(os.path.dirname(HERE))
BUILD = os.path.join(ROOT, 'build')
GETEST, PRIMHASH = os.path.join(BUILD, 'getest.exe'), os.path.join(BUILD, 'primhash.exe')
KEEP = os.path.join(BUILD, 'run', 'joinchk')

# the programs whose contexts the random streams are drawn in, each with the part of its trace that comes
# first (1: all of it; a shadow map is on at shad62's end, a texture where gt5 and qt3 are cut), and
# those whose state commands they use
BASES = {'irisgl': [('re/ep4', 1), ('re/shad62', 1), ('hleprobe/pq1/pq1', 1), ('gltest/live/gt5/gt5', 0.14), ('ip17/shad/sh1', 1)],
         'opengl': [('gltest/live/gt3/gt3', 1), ('quake/qt3', 0.14), ('hleprobe/so5/so5', 1), ('quake/qt3', 0.2)]}
WORDS = ['re/ideas1', 're/ep4', 're/rec8', 'ip17/shad/sh1', 'gltest/live/gt3/gt3', 'gltest/live/gt5/gt5', 'gltest/live/gt6/gt6', 'hleprobe/pq1/pq1', 'hleprobe/so5/so5']
STATES = {                                              # commands by tag (gfx/hle.asm hnd_table)
    'irisgl': [0x94, 0x132, 0x4D, 0x4B, 0x4C, 0x133, 0x136, 0x134, 0x135, 0x13C, 0x138, 0xA9, 0x178, 0x179, 0x17A, 0x17B, 0x8C, 0x8D, 0x8E, 0x8F, 0x127, 0x128, 0x129, 0x141, 0x13E, 0x95, 0x83,
               0x143, 0x146, 0x151, 0x152, 0x153, 0x154, 0x139, 0x13A, 0xAA, 0x159, 0x15A, 0x15B, 0x15D, 0x6D, 0x169, 0x16A, 0x14A, 0x14C, 0x84, 0x12F, 0x100, 0x93, 0x130, 0x6C, 0x144, 0x145,
               0x113, 0x115, 0x117, 0x119],
    'opengl': [0x90, 0x98, 0x99, 0x9B, 0x9C, 0x77, 0x78, 0x79, 0x81, 0x80, 0x56, 0xA5, 0xA6, 0xA4, 0xA2, 0xA3, 0x9A, 0x92, 0xA7, 0xA8, 0xAB, 0xAC, 0xBF, 0x9E, 0x9D, 0x96, 0xD4, 0xD7, 0x8C,
               0x8D, 0x8E, 0x8F, 0x6C, 0x94, 0x95, 0x83, 0xA9, 0xAA, 0xA1, 0xB3, 0x6D, 0x15D, 0xF9, 0x97, 0xC8]}

def trace(name): return os.path.join(BUILD, *name.split('/')) + '.mpgtrace'

def records(path):
    """how far GETEST_SPLICE lets the trace run: all of its 8-byte records"""
    return os.path.getsize(path) // 8 * 8

def place(path, part):
    """the byte a stream goes in at: the trace's end, or the first begin after so much of it"""
    n = records(path); at = int(n * part) // 8 * 8
    if at == n: return n
    with open(path, 'rb') as f: f.seek(at); w = array.array('I'); w.frombytes(f.read(min(n - at, 16 << 20)))
    for k in range(0, len(w), 2):
        if w[k] >> 28 == 1 and ((w[k] >> 3 & 0x3ff) in range(1, 7) or (w[k] >> 3 & 0x3ff) in range(0x57, 0x61)): return at + 4 * k
    return n

def harvest():
    """tag -> the lists of words that recorded programs sent with it (the last 32 MB of each trace)"""
    want = set(STATES['irisgl']) | set(STATES['opengl']); pool = {}
    for p in filter(os.path.exists, map(trace, WORDS)):
        with open(p, 'rb') as f:
            f.seek(max(0, records(p) - (32 << 20))); w = array.array('I'); w.frombytes(f.read() [: records(p)]) if records(p) < 32 << 20 else w.frombytes(f.read(32 << 20))
        cur = None
        for h, v in zip(w[0::2], w[1::2]):
            if h >> 28 != 1: continue                  # (not a FIFO store)
            tag = h >> 3 & 0x3ff
            if not tag:
                if cur is not None: cur.append(v)
                continue
            if cur and len(cur) < 80: pool.setdefault(of, {})[tuple(cur)] = 1
            of, cur = tag, [v] if tag in want and len(pool.get(tag, ())) < 60 else None
    return {k: list(v) for k, v in pool.items()}

def f32(x): return struct.unpack('<I', struct.pack('<f', x))[0]
def i32(x): return x & 0xffffffff
def f64(x): return list(struct.unpack('>II', struct.pack('>d', x)))

class Stream:
    """a random stream of FIFO stores (mpgtrace.py's records)"""
    def __init__(self, seed, api, pool, n, wild):
        self.r = random.Random(seed); self.api = api; self.pool = pool; self.wild = wild; self.out = []; self.n = self.stores = 0
        self.tags = [t for t in STATES[api] if pool.get(t)]
        igl = api == 'irisgl'; r = self.r; begin = None; calm = 0; self.ends = r.choice([0.995, 0.995, 0.93])
        while self.n < n:
            q = r.random()
            if r.random() < 0.004: self.corner(); begin = None; continue
            if not calm:
                self.still = False
                if r.random() < 0.01:                   # a long stretch in one state, of short vertices mostly: full
                    calm = r.randint(100, 800); begin = None; still = r.random() < 0.15     # records (a run has 1,024 stores)
            if q < 0.12 and not calm:                   # some state, then primitives of another kind at times
                for _ in range(r.choice([1, 1, 2, 4])): self.state()
                if r.random() < 0.3: begin = None
            elif q < 0.2: r.choice([self.colour, self.normal, self.texcoord])()
            else:
                if calm: calm -= 1; self.still = still and r.random() < 0.98    # (all in one place: no lighting places)
                if begin is None or r.random() < 0.05:
                    begin = r.choice([4, 4, 4, 5, 6] if calm and r.random() < 0.9 else [1, 2, 3, 4, 4, 4, 5, 5, 6]) if igl else 0x57 + r.choice([4, 5, 6, 7, 8, 9, 9] if calm and r.random() < 0.9 else [0, 1, 2, 3, 4, 4, 5, 5, 6, 7, 7, 8, 9, 9])
                    vertex = r.choice([0x0F, 0x0F, 0x0F, 0x0A, 0x14, 0x11, 0x26, 0x25]); most = r.choice([3, 4, 5, 6, 9, 12, 14])
                    often = r.choice([(0, 0, 0), (1, 0, 0), (0, 1, 0), (0, 0, 1), (1, 0, 1), (0.3, 0.3, 0.3), (0, 0.2, 1)])
                    if calm and r.random() < 0.8: vertex = r.choice([0x0D, 0x0D, 0x0E, 0x0C, 0x12]); often = (0.02, 0.02, 0.02)
                self.primitive(begin, vertex, most, often)

    def corner(self):
        """what random primitives hardly ever do, from a run's first store on (RUN_MAX in getest.asm): a record
        fills up within a run only with vertices of one word"""
        r = self.r; igl = self.api == 'irisgl'; poly, strip = (4, 5) if igl else (0x60, 0x5C)
        def some(n, same=False):
            for _ in range(n): self.put(0x0D, 0x00020003 if same else self.any())
        def prim(begin, n, same=False, end=True):
            self.put(begin, 0); some(n, same)
            if end: self.put(8, 0)
        def lit(on): self.put(*(0x132, f32(on)) if igl else (0x98 if on else 0x99, 0xB50))
        while self.stores % 1024: self.put(*(0x22, self.any()) if igl else (0xBE, 1))
        self.still = False; k = r.randrange(6 if igl else 4)
        self.put(0x94, int(r.random() < 0.2)); lit(int(r.random() < 0.8))           # (flat and lit, mostly)
        if k == 0:                                      # strips all in one place, then a polygon that needs its lighting places
            for _ in range(r.randint(59, 70)): prim(strip, 10, True)
            prim(poly, 5)
        elif k == 1 and self.wild:                      # lighting comes on in the middle of a long strip or polygon
            lit(0); self.put(strip if igl else poly, 0); some(r.randint(467, 570)); lit(1); some(30); self.put(8, 0)
        elif k == 2:                                    # a polygon drawn as edges, its record out before END
            self.put(*(0x13C, 1) if igl else (0x9D, 0x408, 0x1B01)); self.put(poly, 0); some(r.randint(3, 11)); self.put(0x8D, *[f32(1.0)] * 3); self.put(8, 0)
            self.put(*(0x13C, 2) if igl else (0x9D, 0x408, 0x1B02))
        elif k < 4:                                     # polygons over a record's end, at times after one without END
            if r.random() < 0.5: prim(poly, r.randint(3, 11), end=False)
            for _ in range(70): prim(poly, r.randint(9, 11))
        else:                                           # points after a draw (a line record takes them), then lines
            prim(1, r.randint(0, 2), end=False); self.put(0x115, self.x(), self.x(), self.x()); some(r.randint(1, 3)); self.put(8, 0); prim(2, r.randint(2, 5))

    def put(self, tag, *words):
        words = words or (0,); self.stores += len(words)
        self.out.append(struct.pack('<II', 1 << 28 | 0xF << 24 | tag << 3, words[0]) + b''.join(struct.pack('<II', 1 << 28 | 0xF << 24, w) for w in words[1:])); self.n += 1

    def primitive(self, begin, vertex, most, often):
        r = self.r; igl = self.api == 'irisgl'; long = r.random() < 0.05
        self.put(begin, 0)
        # (an IRIS GL polygon has 255 vertices at most: a longer one's flat colour is its last record's)
        for _ in range(r.randint(100, 255 if igl and begin == 4 and not self.wild else 900) if long else r.choice([0, 1, 2]) if r.random() < 0.04 else r.randint(2, most)):
            if r.random() < often[0]: self.colour()
            if r.random() < often[1]: self.normal()
            if r.random() < often[2]: self.texcoord()
            if r.random() < 0.004 and (self.wild or not long): self.state()
            if r.random() < 0.03: self.put(0x09 if igl else 0xBE, r.randint(0, 1))      # swaptmesh, glEdgeFlag
            self.vertex(vertex if r.random() < 0.97 else r.choice([*range(0x0A, 0x19), 0x26, 0x25]))
        if r.random() < 0.02 and (self.wild or not long): self.state()      # (a context switch's commands can come here)
        if r.random() < self.ends: self.put(8 if not igl or r.random() < 0.97 else 0x52, 0)  # (END, pclos's end, or none)

    def state(self):
        r = self.r; igl = self.api == 'irisgl'
        if r.random() < 0.06:                           # a texture matrix (mmode 3: both APIs')
            k = r.randrange(3); m = [float(i % 5 == 0) for i in range(16)]
            if k == 1: m[0], m[5], m[12], m[13] = (r.uniform(-2, 2) for _ in range(4))
            elif k == 2: m = [r.uniform(-1, 1) for _ in range(12)] + [0.0, 0.0, 0.0, 1.0]
            self.put(0x8B, 3); self.put(0x6B, *map(f32, m)); self.put(0x8B, 2); return
        if r.random() > 0.45:
            t = r.choice(self.tags); self.put(t, *r.choice(self.pool[t])); return
        self.put(*r.choice([(0x94, r.randint(0, 1)), (0x132, f32(r.randint(0, 1))), (0x4D, r.randint(0, 6)), (0x13C, r.choice([0, 1, 1, 1, 2, 3])), (0x139, r.randint(0, 1)), (0x15D, 0), (0x151, 0),
                            (0x178, 0, r.choice([0xffff, 0x0f0f])), (0x113, self.x(), self.x(), self.x()), (0x115, self.x(), self.x(), self.x())] if igl else
                           [(0x94, r.randint(0, 1)), (0x98, r.choice([0xB50, 0xB57, 0xB44, 0xDE1, 0xB24, 0xB20, 0xBA1])), (0x99, r.choice([0xB50, 0xB57, 0xB44, 0xDE1, 0xB24, 0xB20, 0xB41, 0xBA1, 0xB10])),
                            (0x56, r.choice([0x404, 0x405, 0x408]), r.choice([0x1600, 0x1200, 0x1201, 0x1202, 0x1602])), (0x9D, 0x408, 0x1B02), (0x9D, r.choice([0x404, 0x405]), r.choice([0x1B00, 0x1B01, 0x1B02]))]))

    def x(self): return f32(self.r.uniform(-3, 3))
    def c(self): return f32(self.r.choice([0.0, 1.0, self.r.random(), self.r.uniform(-0.5, 1.5)]))
    def i(self): return i32(self.r.randint(-300, 300))
    def any(self): return self.r.randint(0, 0xffffffff)

    def colour(self):
        r = self.r
        k = r.choice([0x1A, 0x1B, 0x1E, 0x1F, 0x22, 0x1C, 0x1D, 0x20, 0x21, 0x22, 0x1A, 0x23] if self.api == 'irisgl' else [0x72, 0x73, 0x75, 0x74, 0x75, *range(0x61, 0x6B), 0x72])
        if k in (0x1A, 0x72): self.put(k, *[self.c() for _ in range(3)])
        elif k in (0x1E, 0x73): self.put(k, *[self.c() for _ in range(4)])
        elif k in (0x1B, 0x1F): self.put(k, *[r.randint(0, 255) for _ in range(3 + (k == 0x1F))])
        elif k in (0x22, 0x23): self.put(k, self.any())
        elif k in (0x1C, 0x1D, 0x20, 0x21): self.put(k, *[self.any() for _ in range(2 + (k == 0x21))])
        else: self.put(k, *[r.choice([r.randint(0, 255), self.any()]) for _ in range(3 if k in (0x61, 0x63, 0x65, 0x67, 0x69, 0x74) else 4)])

    def normal(self):
        if self.api == 'irisgl' or self.r.random() < 0.6: self.put(0x19 if self.api == 'irisgl' else 0x6E, self.x(), self.x(), self.x())
        else: self.put(self.r.choice([0x6F, 0x7A, 0x7B]), *[i32(self.r.randint(-32768, 32767)) for _ in range(3)])

    def s(self): return f32(self.r.uniform(-3, 3) if self.r.random() < 0.9 else self.r.choice([0.0, -0.0, 1.0]))

    def texcoord(self):
        k, n, w = self.r.choice([(0x31, 2, self.s)] * 6 + [(0x2C, 3, self.s), (0x36, 1, self.s), (0x27, 4, self.s), (0x33, 2, self.i), (0x38, 1, self.i), (0x29, 4, self.i), (0x2E, 3, self.i),
                                (0x34, 1, self.any), (0x35, 2, self.any), (0x2F, 2, self.any), (0x30, 2, self.any), (0x2A, 2, self.any), (0x2B, 3, self.any)])
        self.put(k, *[w() for _ in range(n)])

    def vertex(self, k):
        if self.still: self.put(0x0D, 0x00020003)
        elif k in (0x0A, 0x0F, 0x26): self.put(k, *[self.x() for _ in range({0x0A: 2, 0x0F: 3, 0x26: 6}[k])])
        elif k == 0x14: self.put(k, self.x(), self.x(), self.x(), f32(self.r.choice([1.0, 1.0, self.r.uniform(0.5, 2)])))
        elif k in (0x0C, 0x11, 0x16): self.put(k, *[self.i() for _ in range({0x0C: 2, 0x11: 3, 0x16: 4}[k])])
        elif k in (0x0B, 0x10, 0x15): self.put(k, *sum((f64(self.r.uniform(-3, 3)) for _ in range({0x0B: 2, 0x10: 3, 0x15: 4}[k])), []))
        elif k == 0x25: self.put(k, *[self.c() for _ in range(4)], *[self.x() for _ in range(3)])
        else: self.put(k, *[self.any() for _ in range({0x0D: 1, 0x0E: 2, 0x12: 2, 0x13: 2, 0x17: 2, 0x18: 3}[k])])

def draws(exe, path, one=False, splice=None):
    """(getest's exit code, the hash, primitives, records, records that primhash calls bad, what it said)"""
    env = {k: v for k, v in os.environ.items() if not k.startswith('GETEST_')}; env.update(GETEST_HLE='1', GETEST_NOLOG='1')
    if one: env['GETEST_ONE'] = '1'
    if splice: env['GETEST_SPLICE'] = '%d,%s' % splice
    a = subprocess.Popen([exe, '-r', path, '-'], stdout=subprocess.PIPE, stderr=subprocess.DEVNULL, env=env, cwd=ROOT)
    b = subprocess.Popen([PRIMHASH], stdin=a.stdout, stdout=subprocess.PIPE, text=True); a.stdout.close()
    said = b.communicate()[0].strip(); a.wait()
    m = re.search(r'primhash (\w+): (\d+) primitives in (\d+) records \(\d+ of several\), \d+ other groups, (\d+) bad, (\d+) words', said)
    return (a.returncode, m.group(1), int(m.group(2)), int(m.group(3)), int(m.group(4)) + int(m.group(5)), said) if m else (a.returncode or 1, '', 0, 0, 1, said)

def compare(name, path, splice=None, wild=False):
    r = [draws(GETEST, path, False, splice), draws(GETEST, path, True, splice)] + ([draws(os.path.abspath(arg.other), path, False, splice)] if arg.other else [])
    if not splice and r[0][0] and not r[0][2]: return None, name + ': cannot be read', 0, 0, 0
    # (a state change inside a primitive can leave a vertex over: the same one every way)
    ok = not any(x[0] for x in r) and len({x[2] if wild else (x[1], x[2], x[4]) for x in r}) == 1 and (bool(splice) or not r[0][4])
    return ok, '%s: %d primitives, %d records for %d' % (name, r[0][2], r[0][3], r[1][3]) if ok else name + ':\n' + '\n'.join('      exit %x: %s' % (x[0] & 0xffffffff, x[5]) for x in r), r[0][2], r[0][3], r[1][3]

def stream(job):
    seed, api, (base, part) = job; path = os.path.join(KEEP, '%s_%d%s.bin' % (api, seed, '_wild' if arg.wild else ''))
    with open(path, 'wb') as f: f.write(b''.join(Stream(seed, api, POOL, 60000, arg.wild).out))
    got = compare('%s stream %d %s %s' % (api, seed, 'after' if part == 1 else 'inside', os.path.basename(base)), base, (place(base, part), path), arg.wild)
    if got[0]: os.remove(path)
    return got

def traces():
    got = []
    for line in open(os.path.join(HERE, 'corpus.txt'), encoding='utf-8'):
        w = line.split('#')[0].split()
        if len(w) >= 2: got.append(os.path.join(BUILD, 're', w[1]))
    for d in ('gltest/live/*', 'hleprobe/*', 'ip17/shad', 'perf'): got += glob.glob(os.path.join(BUILD, *d.split('/'), '*.mpgtrace'))
    return sorted({os.path.normpath(p) for p in got if os.path.exists(p) and os.path.getsize(p) > 10000}, key=os.path.getsize, reverse=True)

if __name__ == '__main__':
    ap = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    ap.add_argument('trace', nargs='*'); ap.add_argument('--random', metavar='A-B'); ap.add_argument('--wild', action='store_true')
    ap.add_argument('--with', dest='other', metavar='EXE'); ap.add_argument('--jobs', type=int, default=8)
    arg = ap.parse_args()
    for x in (GETEST, PRIMHASH):
        if not os.path.exists(x): sys.exit('no %s: build.ps1 makes it' % x)
    if arg.random:
        os.makedirs(KEEP, exist_ok=True); POOL = harvest(); a, b = (arg.random.split('-') * 2)[:2]
        bases = {k: [(trace(p), part) for p, part in v if os.path.exists(trace(p))] for k, v in BASES.items()}
        jobs = [(s, k, v[s % len(v)]) for s in range(int(a), int(b) + 1) for k, v in bases.items() if v]; work = stream
    else:
        jobs = arg.trace or traces(); work = lambda p: compare(os.path.basename(p), p)
    bad = n = joined = apart = 0
    with ThreadPoolExecutor(arg.jobs) as ex:
        for ok, line, p, j, o in ex.map(work, jobs):
            bad += ok is False; n += p; joined += j; apart += o
            print({True: 'ok  ', False: 'BAD ', None: '--  '}[ok], line, flush=True)
    print('%d of %d differ: %d primitives, %d records for %d' % (bad, len(jobs), n, joined, apart))
    sys.exit(bad != 0)
