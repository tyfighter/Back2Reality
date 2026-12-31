"""texloadchk.py [--seeds A-B] [--with EXE] [--jobs N]: does venice HLE load textures as SGI's microcode does?
No graphics card, no window.

OpenGL's texture loads (u.hi 5F: docs/re/hle-opengl.md "Part of a level: glTexSubImage2D"), random ones of every
texel kind, from components of 8 or 16 bits in GL's order or GL_ABGR_EXT's: whole levels, parts of them as
glTexSubImage2D's come, in multiples of 32 columns and rows, whole 3D textures (libGLcore's glTexSubImage3DEXT is
empty), and levels with a side of 512 to 4096.  They go into a recorded program's state (gt3: ogl on the Crimson) and
through build/getest.exe twice: venice JIT runs SGI's own ge.u, venice HLE its handler (gfx/hle.asm h_texnocopy).
Both must

  - write the same words at the same places of texture memory, and nothing else;
  - send the same words to the host, for the loads that go there (word 9 bit 8).

Not compared: what ge.u fills with what a register held, which nothing reads (RGB_12's fourth slice, and the alpha of
RGBA_8 made from three components), and the word or two of zeros it writes past the end of a level 2 texels wide.

Then, where build.ps1 -Check has made build/getest_chk.exe, textures are drawn and parts of them loaded anew by turns,
and gfx/test/texchk.c looks at what each draw gets: what texture memory holds at that point.

  --seeds A-B   these seeds (1-6): 40 loads of each sort a seed, 8 of the large levels
  --with EXE    another build's getest.exe for venice HLE (the draws still go through build/getest_chk.exe)
  --jobs N      so many at once (4)
Exit 1 if anything differed."""
import argparse, os, random, struct, subprocess, sys
from concurrent.futures import ThreadPoolExecutor

HERE = os.path.dirname(os.path.abspath(__file__))
sys.path.insert(0, HERE)
from common import ROOT
sys.path.insert(0, os.path.join(ROOT, 'tools', 'gltest'))
import hleprobe, splice

BUILD = os.path.join(ROOT, 'build')
GETEST, CHECK = os.path.join(BUILD, 'getest.exe'), os.path.join(BUILD, 'getest_chk.exe')
TRACE, PLACE = os.path.join(BUILD, 'gltest', 'live', 'gt3', 'gt3.mpgtrace'), '172:12'   # (ogl's tex3d, its glFinish)
WORK = os.path.join(BUILD, 'run', 'texloadchk')
BANK = 1 << 19                                          # an RM4's texture memory: two banks of so many words

SORTS = ('whole levels', 'parts', '3D textures', 'large levels')
# word 9's low byte, the texel kind (DST_TEXEL_*): the counts of components it takes, and its slices of 16 bits a texel
KINDS = {1: ((1,), 1), 2: ((1, 2), 1), 3: ((1, 2), 1), 4: ((3,), 1), 5: ((4,), 1), 6: ((2,), 2), 7: ((3, 4), 2), 8: ((3,), 4), 9: ((4,), 4)}
PICK = [4, 4, 1, 2, 2, 3, 3, 5, 6, 7, 7, 8, 9]          # (the kinds programs use more often)
TO_HOST, IN_3D = 0x100, 0x20000                         # word 9's bits: to the host; a 3D texture

class Load:
    """a load: a level of w x h texels, the columns x0-x1 and rows y0-y1 of it that come, and their texels; with d, a
    3D texture of that depth, its slices' rows one after another"""
    def __init__(self, r, kind, w, h, rect, d=0):
        self.kind, self.w, self.h, self.d = kind, w, h, d
        self.x0, self.y0, self.x1, self.y1 = rect
        self.nc, self.ns = r.choice(KINDS[kind][0]), KINDS[kind][1]
        self.flip = r.random() < 0.3 and self.nc * w >= 4   # (GL_ABGR_EXT's: the CP turns round every four values; of a
                                                        # shorter row it leaves two of a packet's unwritten)
        one, order = r.choice([(8, 0), (8, 0), (16, 0x202)])
        self.fields = [(one, one, order << 16 | 0x1111)] * self.nc  # each one's bits, how far it moves, its order word
        if r.random() < 0.4:                            # one over what the texel leaves out of a pixel of four, as
            pad = one * (5 - self.nc)                   # libGLcore sends them: GL_RGBA's last with its first component,
            if self.flip: self.fields[self.nc == 2] = pad, pad, order + one // 8 * 0x2222 * (4 - self.nc) << 16 | 0x1111
            else: self.fields[-1] = r.choice([one, pad]), pad, order << 16 | 0x1111     # GL_ABGR_EXT's with its last
        self.bits = sum(f[1] for f in self.fields)
        self.size = (w * h * (d or 1) * self.ns + 1) // 2   # the level's words in texture memory
        self.bank = self.at = 0                         # its place: the offset in units of 2 words
        self.texels(r)

    def texels(self, r):
        self.rows = [[r.getrandbits(self.bits) for _ in range(self.x0, self.x1 + 1)] for _ in range(self.y0, self.y1 + 1)]

    def base(self): return self.bank * BANK + self.at * 2

    def room(self): return self.size + 63 & ~63         # (ge.u writes a word or two past a narrow level's end: zeros)

    def records(self, flags=0):
        """the command's FIFO stores: its 39 words, then the texels, each row's from a word's top on"""
        data = []
        for row in self.rows:
            for k in range(0, len(row), 32):            # (32 texels at a time: whole words)
                part = row[k:k + 32]; n = len(part) * self.bits; words = (n + 31) // 32
                v = 0
                for t in part: v = v << self.bits | t
                v <<= 32 * words - n
                data += [v >> 32 * (words - 1 - i) & 0xffffffff for i in range(words)]
        c = [0] * 39
        c[2], c[3], c[5], c[6], c[7], c[8] = self.bank << 20, self.at, 3, self.w, self.h, self.d or 1
        c[9] = 0x1400 | self.kind | flags | (IN_3D if self.d else 0)
        c[10:14] = self.x0, self.y0, self.x1, self.h - 1 if self.d else self.y1
        c[14:18] = [0x3f800000] * 4                     # (no scale, no bias)
        c[23] = c[24] = self.nc
        c[25], c[26], c[27] = 2, 1, self.flip
        c[28] = self.nc - 1 << 28 | 0xffff
        for k, (bits, move, order) in enumerate(self.fields):
            c[29] |= bits << 8 * k
            c[30] |= move << 8 * k
            c[31 + k] = order
        c[35], c[36], c[37] = len(data), self.y1 - self.y0, self.x1 - self.x0
        return stores(0x15F, c + data)

    def mask(self, i):
        """the bits of the level's word i that both must have alike"""
        if self.kind == 8 and i >> 1 & 3 == 3: return 0
        if self.kind == 7 and self.nc == 3 and not i >> 1 & 1: return 0x00ff00ff
        return 0xffffffff

    def __str__(self):
        what = 'kind %d of %d components%s, %d x %d' % (self.kind, self.nc, ' flipped' * self.flip, self.w, self.h)
        return what + (' x %d' % self.d if self.d else ', columns %d-%d, rows %d-%d' % (self.x0, self.x1, self.y0, self.y1))

def stores(tag, words):
    return b''.join([struct.pack('<II', 0x1F000000 | tag << 3, words[0])] + [struct.pack('<II', 0x1F000000, w) for w in words[1:]])

def some_part(r, w, h):
    """a part of a w x h level as libGLcore sends it: widened to multiples of 32 both ways"""
    x0, y0 = r.randrange(0, w, 32), r.randrange(0, h, 32)
    return x0, y0, r.randrange(x0 + 32, w + 1, 32) - 1, r.randrange(y0 + 32, h + 1, 32) - 1

def some_loads(seed, sort, n=40):
    """n random loads of a sort (SORTS), each level at a place of its own"""
    r = random.Random('%d %s' % (seed, {'parts': True, 'whole levels': False}.get(sort, sort)))
    out, room = [], [0, 0]
    while len(out) < n:
        if sort == '3D textures':
            w, h, d = r.choice([2, 4, 8, 16, 32, 64]), r.choice([2, 4, 8, 16, 32, 64]), r.choice([1, 2, 4, 8, 16, 32])
            l = Load(r, r.choice(PICK), w, h, (0, 0, w - 1, h * d - 1), d)
        elif sort == 'large levels':
            if len(out) == 8: break
            w, h = r.choice([512, 1024, 2048, 4096]), r.choice([2, 4, 8, 16, 32])
            if r.random() < 0.5: w, h = h, w
            l = Load(r, r.choice(PICK), w, h, (0, 0, w - 1, h - 1))
        else:
            if sort == 'parts': w, h = r.choice([32, 64, 64, 128, 128, 128, 256]), r.choice([32, 64, 64, 128, 128])
            else: w, h = r.choice([2, 4, 8, 16, 32, 64, 128, 256]), r.choice([2, 4, 8, 16, 32, 64, 128])    # (mipmaps' levels too: none of
                                                                                                  # 1 texel, which libGLcore never sends)
            l = Load(r, r.choice(PICK), w, h, some_part(r, w, h) if sort == 'parts' else (0, 0, w - 1, h - 1))
        l.bank = r.randint(0, 1)
        if room[l.bank] + l.size > BANK: l.bank ^= 1
        if room[l.bank] + l.size > BANK: break
        l.at = room[l.bank] // 2
        room[l.bank] += l.room()
        out.append(l)
    return out

def environment(hle, splice_, **more):
    env = {k: v for k, v in os.environ.items() if not k.startswith('GETEST_')}
    env.update(GETEST_NOLOG='1', GETEST_SPLICE=splice_, **more)
    if hle: env['GETEST_HLE'] = '1'
    return env

def replay(exe, name, at, recs, hle, args, **more):
    """getest with recs in the trace's place from byte at on -> its output file's bytes"""
    path, out = os.path.join(WORK, name + '.rec'), os.path.join(WORK, name + '.out')
    with open(TRACE, 'rb') as f: f.seek(at); after = f.read(8)  # (the command that came there: the cut's end)
    with open(path, 'wb') as f: f.write(recs + after)
    try:
        q = subprocess.run([exe] + args(out, at, at + len(recs)), env=environment(hle, '%d,%s' % (at, path), **more),
                           capture_output=True, text=True, errors='replace', cwd=ROOT)
        if q.returncode: raise SystemExit('%s: exit %x: %s' % (name, q.returncode & 0xffffffff, (q.stdout + q.stderr)[-400:]))
        with open(out, 'rb') as f: return f.read()
    finally:
        for p in (path, out):
            if os.path.exists(p): os.remove(p)

def into_memory(exe, name, at, recs, hle):
    """-> {word of texture memory: what was written there}, by the records after the place (getest -c's .rast)"""
    d = replay(exe, name, at, recs, hle, lambda out, a, b: ['-c', TRACE, out, '%d,%d' % (a, b)])
    i = d.find(b'\0\0\0\x09')                           # (the first cut's record)
    while i % 8: i = d.find(b'\0\0\0\x09', i + 1)
    if i < 0: raise SystemExit(name + ': no cut in the replay')
    words, bank, last, pos = {}, 0, 0, -1
    i += 8
    while i + 8 <= len(d):
        a, v = struct.unpack_from('<II', d, i)
        i += 8
        if a >> 24 == 0x0B:                             # venice HLE: n words for a place
            n = a & 0xffffff
            for k, w in enumerate(struct.unpack_from('<%dI' % n, d, i)): words[v + k] = w
            i += (n + 1 & ~1) * 4
        elif a >> 24 == 0x09: break
        elif a >> 24 == 0x0D:                           # the GEs: registers (raster.c "a download")
            reg = a >> 16 & 0xff
            if reg == 0x7f and a & 0xffff == 0x3010: bank = v
            elif reg == 0x05:
                if bank & 0xe00000 == 0x600000: last = bank
                pos = (last >> 20 & 1) * BANK + (v >> 12 & 0xfffff) * 2
            elif reg == 0x49 and pos >= 0: words[pos] = v; pos += 1
    return words

def to_host(exe, name, at, recs, hle):
    """-> the words the loads send to the host (getest -t: the stores to the MPG's 0x60)"""
    d = replay(exe, name, at, recs, hle, lambda out, a, b: ['-t', TRACE, out], GETEST_MPGW='1')
    return [w for a, reg, w, _ in struct.iter_unpack('<IIII', d[: len(d) // 16 * 16]) if a == 0xFFFFFFFD and reg == 0x60]

def compare(job):
    seed, sort, hle_exe, at = job
    loads = some_loads(seed, sort)
    name = '%s%d' % (sort[0], seed)
    recs = b''.join(l.records() for l in loads)
    jit, hle = into_memory(GETEST, 'j' + name, at, recs, False), into_memory(hle_exe, 'h' + name, at, recs, True)
    bad, where = [], set()
    for l in loads:
        base = l.base(); own = range(base, base + l.size)
        where.update(own)
        wrong = sum(1 for k in own if l.mask(k - base) and ((k in jit) != (k in hle) or (jit.get(k, 0) ^ hle.get(k, 0)) & l.mask(k - base)))
        if wrong: bad.append('%s: %d words' % (l, wrong))
    stray = len(hle.keys() - where)
    if stray: bad.append('%d words written outside the levels' % stray)
    back = [l for l in loads if l.mask(0) == 0xffffffff and l.kind != 8]
    recs = b''.join(l.records(TO_HOST) for l in back) + stores(0x5E, [0])
    a, b = to_host(GETEST, 'J' + name, at, recs, False), to_host(hle_exe, 'H' + name, at, recs, True)
    if a != b: bad.append('to the host: %d words, not the same as ge.u\'s %d' % (len(b), len(a)))
    return 'seed %d, %d %s, %d words; %d to the host, %d words' % (seed, len(loads), sort, len(hle), len(back), len(b)), bad

def drawn(job):
    """textures drawn, parts of them loaded anew, drawn again ...: getest_chk's look at each draw"""
    seed, at = job
    r = random.Random('drawn %d' % seed)
    texs = []
    for k in range(5):
        w, h = 1 << r.randint(5, 7), 1 << r.randint(5, 7)
        if k == 4: w, h = r.choice([(1024, 32), (32, 1024), (2048, 32)])
        l = Load(r, 4, w, h, (0, 0, 31, 31))
        l.bank, l.at = r.randint(0, 1), k * 0x1000
        texs.append(l)
    def load(l, rect): l.x0, l.y0, l.x1, l.y1 = rect; l.texels(r); return l.records()
    def draw(l):                                        # the bind (u.lo 6D, RGB_5's words), and a polygon of it
        size = (l.h.bit_length() - 1) << 4 | l.w.bit_length() - 1
        corners = ('0.0 0.0', '-0.875 -0.875'), ('1.0 0.0', '-0.125 -0.875'), ('1.0 1.0', '-0.125 -0.125'), ('0.0 1.0', '-0.875 -0.125')
        return splice.records(['6D 1 5 3F800000 3F800000 5 %X 0 0 0 0 0 60 %X%s 8 1' % (size, l.bank << 20 | l.at, ' 0' * 15), '5E 0']
                              + [line for st, xy in corners for line in ('31 ' + st, '0A ' + xy)] + ['08 0'])
    recs = splice.records(['73 0.5 0.5 0.5 1.0', 'F9 -1.0 -1.0 1.0 1.0', '98 BE2', 'A2 302 303', '72 1.0 1.0 1.0'])
    for l in texs: recs += load(l, (0, 0, l.w - 1, l.h - 1)) + draw(l)
    parts = draws = 0
    for _ in range(300):
        l = r.choice(texs)
        if r.random() < 0.5: recs += load(l, some_part(r, l.w, l.h)); parts += 1
        else: recs += draw(l); draws += 1
    path = os.path.join(WORK, 'd%d.rec' % seed)
    with open(path, 'wb') as f: f.write(recs + splice.records(['5E 0']))
    q = subprocess.run([CHECK, '-t', TRACE, 'NUL'], env=environment(True, '%d,%s' % (at, path)), capture_output=True, text=True,
                       errors='replace', cwd=ROOT)
    os.remove(path)
    lines = (q.stdout + q.stderr).splitlines()
    bad = [l for l in lines if 'texchk: ERROR' in l or 'kept decode is stale' in l or 'not loaded' in l]
    if q.returncode: bad.append('exit %x' % (q.returncode & 0xffffffff))
    said = [l for l in lines if l.startswith('texchk: errors')]
    if not said: bad.append('no textured draw was looked at')
    elif 'untextured 0,' not in said[-1]: bad.append('drawn without its texture: ' + said[-1])
    return 'seed %d, drawn: %d parts loaded between %d draws' % (seed, parts, draws + len(texs)), bad

def main():
    ap = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    ap.add_argument('--seeds', default='1-6'); ap.add_argument('--with', dest='exe', default=GETEST); ap.add_argument('--jobs', type=int, default=4)
    a = ap.parse_args()
    if not os.path.exists(TRACE): sys.exit('no ' + TRACE)
    first, _, last = a.seeds.partition('-')
    seeds = range(int(first), int(last or first) + 1)
    os.makedirs(WORK, exist_ok=True)
    os.makedirs(hleprobe.WORK, exist_ok=True)           # (hleprobe.where keeps the places it finds there)
    at, failed = hleprobe.where(TRACE, PLACE), 0
    jobs = [(compare, (s, sort, a.exe, at)) for s in seeds for sort in SORTS]
    if os.path.exists(CHECK): jobs += [(drawn, (s, at)) for s in seeds]
    else: print('no %s (build.ps1 -Check): the draws aren\'t looked at' % CHECK)
    with ThreadPoolExecutor(a.jobs) as ex:
        for text, bad in ex.map(lambda j: j[0](j[1]), jobs):
            failed += bool(bad)
            print('%-4s %s%s' % ('BAD' if bad else 'ok', text, ''.join('\n       ' + b for b in bad[:6])), flush=True)
    print('%d of %d differ' % (failed, len(jobs)) if failed else 'all %d the same' % len(jobs))
    return 1 if failed else 0

if __name__ == '__main__':
    sys.exit(main())
