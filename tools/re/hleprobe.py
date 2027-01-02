# hleprobe.py -- the injected probes: venice HLE against venice JIT on GL commands that no recorded
# trace has, each run inside a recorded program's own GL state (docs/re-tests.md "Injected probes").
#
#   python tools/re/hleprobe.py [NAME...] [--jobs N] [--keep] [--approve]
#
# A probe is an injection script, tools/re/probes/NAME.txt (tools/re/splice.py's format: a FIFO
# command a line, "tag word...", the tag in hex), and a line in tools/re/probes/probes.txt:
#
#   NAME  KIND  TRACE  AT  OPTIONS  APPROVED...
#
# TRACE is a recorded MPG trace, from the tree's top (not in git: a probe whose trace isn't here is
# skipped).  AT is the program's own command the script goes just before: TAG:K, the K-th command
# of TAG (hex: 172 is u.hi 72, glFinish), or TAG@R, record R, which must be a TAG command.  The
# trace is replayed up to there, then the script's commands (getest's GETEST_SPLICE); a frame
# probe's end with that one command record after them (for the cut), and nothing after it runs.
# The command numbers in both files are the Crimson's, also for an Onyx's trace, whose own numbers
# (gfx/hlefcg.inc) this puts in.
# KIND is what is compared:
#
#   words  what the program could read back: the host-memory words venice JIT's GEs and venice HLE
#          write through the output DMA (G_ODMA_DATA and its registers, followed as the MPG takes
#          them: writes() below) for each injected command, from getest -t with GETEST_WORDS (a
#          marker before each tagged FIFO command) and GETEST_MPGW (every MPG-side store).  Each
#          word the JIT writes must be in the HLE's memory once the same command is done (words the
#          HLE writes besides, an answer's padding, nobody reads).  Result: words=N, the JIT's, and
#          diff=D, the ones that differ, with sig=, the CRC-32 of their list (build/hleprobe/NAME/
#          diff.txt, kept).  OPTIONS ignore=TAG:I,... leaves out word I of every TAG command's
#          destination (the byte position / 4: an rdata page's word I).  EXT_histogram's and
#          EXT_minmax's answers (u.hi 91 and 93: eight GEs' blocks, which libGLcore sums or
#          reduces) are compared as libGLcore takes them: fold() below.
#   reads  the same, for scripts that read pixels back: getest -r, on the pixels its GETEST_FAKEFB
#          makes up (each says where it is and in which buffer), so that the pixels of an answer are
#          compared too, with venice JIT's as the MPG's packer would send them (mpgpack.py: getest
#          -t, with no board and no frame buffer, has neither).
#   image  for scripts whose only drawing is images, without the graphics card: the pixels they leave
#          in the draw list (getest -t with GETEST_RECS; gfx/layout.py, Image), each with its
#          buffer, its colour in the bits the colour mask lets through and its fragment operations,
#          which nothing here carries out.  Result: jit=N and hle=M, the pixels, and the counts that
#          aren't 0: vis (only one draws it, or a channel 16/4095 or more apart), <16 (the other
#          colours that differ), state (the same colour, other operations).
#   frame  what is drawn: the replay through each into gfxview (tools/re/cutdraw.py: under the
#          validation layer with BREAK and sync), cut just before the script and just after it,
#          and the pixels the script changed in either compared plane by plane as
#          tools/gltest/check.py compares (docs/re-tests.md "Checking": vis is 16/4095 or more in
#          a channel, visible; <16 less).  Result: jit=N and hle=M, the pixels each one's script
#          changed (all planes), then each plane's count of pixels that differ, those that aren't 0.
#          A difference beyond small colour ones gets build/hleprobe/NAME/cut.png (venice JIT |
#          venice HLE | the difference, as check.py's), kept.  OPTIONS rms=N,rmtype=T: the raster
#          managers of the machine the trace was recorded on (one RM4 without): multisampling needs
#          more than one.
#
# A probe passes when its result is the approved one (APPROVED: the result's words, '-' for none
# yet): words= and jit= the same, every difference count no more than approved (fewer is reported,
# to be approved), as many words differing as approved only with the same sig=, and for a frame
# probe nothing in the validation layer's log.  --approve writes
# each probe's result as approved (the named ones, else every one that runs).  Everything runs in
# this process (tools/re/inproc.py), probes --jobs at once (default 20), the longest first (by each
# one's last time, build/hleprobe/times.txt), a probe's two replays at once.  Work in
# build/hleprobe/NAME/, removed once compared unless --keep (the frames stay in memory, and
# --keep writes them there too).  Exit code 0 when every probe that ran passes.
# tools/re/regress.py runs every probe (its injected checks).
import os, sys, re, struct, subprocess, threading, time, shutil, zlib
from concurrent.futures import ThreadPoolExecutor

RE = os.path.dirname(os.path.abspath(__file__))
sys.path.insert(0, RE)
from common import ROOT
PROBES = os.path.join(RE, 'probes')
LIST = os.path.join(PROBES, 'probes.txt')
WORK = os.path.join(ROOT, 'build', 'hleprobe')
TIMES = os.path.join(WORK, 'times.txt')          # (each probe's last time: the longest start first)
PLACES = os.path.join(WORK, 'places.txt')        # (where its commands go in its trace)
sys.path.insert(0, os.path.join(ROOT, 'tools', 'gltest'))
import splice, inproc, cutdraw, check, mpgpack
sys.path.insert(0, os.path.join(ROOT, 'gfx'))
import layout as lay                             # (the draw records' words by name)

FIFO = 1
MARK, RAST, MPG = 0xFFFFFFFB, 0xFFFFFFFC, 0xFFFFFFFD      # getest -t's records (gfx/test/getest.asm)
SAME = ('words', 'jit')                                   # must be as approved; 'hle' is shown only

class Bad(inproc.Failed):
    pass

def onyx(trace):
    """Is it an Onyx's?  Its first record reads the FCG's board ID at 0 (tools/re/hlempg.py)"""
    with open(trace, 'rb') as f: a, v = struct.unpack('<II', f.read(8))
    return a & 0xf0ffffff == 3 << 28 and v == 0xee180000

def fcg_numbers():
    """gfx/hlefcg.inc -> {a command's number: the Onyx's}"""
    s = open(os.path.join(ROOT, 'gfx', 'hlefcg.inc'), encoding='utf-8').read()
    return {int(b, 16): int(a, 16) for a, b in re.findall(r'^\s*FCGC (\w+), (\w+)', s, re.M)}

FCG = fcg_numbers()

def read_list():
    """probes.txt -> [{name, kind, trace, at, opts, approved, line}] ('#' lines are comments)."""
    ents = []
    for i, line in enumerate(open(LIST, encoding='utf-8')):
        f = line.split('#', 1)[0].split()
        if not f: continue
        if len(f) < 6 or f[1] not in ('words', 'reads', 'image', 'frame'): sys.exit('%s line %d: %s' % (LIST, i + 1, line.strip()))
        ents.append(dict(name=f[0], kind=f[1], trace=f[2], at=f[3], opts=f[4], line=i,
                         approved=None if f[5:] == ['-'] else ' '.join(f[5:])))
    return ents

def write_approved(results):
    lines = open(LIST, encoding='utf-8').read().split('\n')
    for e, res in results:
        f = lines[e['line']].split()
        lines[e['line']] = '%-7s %-5s %-31s %-14s %-12s %s' % (f[0], f[1], f[2], f[3], f[4], res)
    open(LIST, 'w', encoding='utf-8', newline='\n').write('\n'.join(lines))

places, places_lock = None, threading.Lock()     # (where's, from PLACES)

def where(trace, at):
    """AT -> the byte offset of that command of the trace's: scan's, kept in PLACES while the trace
    is the same file (a scan reads up to a gigabyte)."""
    global places
    st = os.stat(trace)
    key = '%s %d %d %s' % (os.path.relpath(trace, ROOT).replace(os.sep, '/'), st.st_size, st.st_mtime_ns, at)
    with places_lock:
        if places is None:
            try: places = {k: int(v) for k, v in (l.rsplit(' ', 1) for l in open(PLACES, encoding='utf-8'))}
            except (OSError, ValueError): places = {}
        if key in places: return places[key]
    off = scan(trace, at)
    with places_lock:
        places[key] = off
        with open(PLACES, 'w', encoding='utf-8', newline='\n') as f:
            f.write(''.join('%s %d\n' % kv for kv in sorted(places.items())))
    return off

def scan(trace, at):
    """where's, looked for in the trace."""
    number = FCG.get if onyx(trace) else lambda t: t
    if '@' in at:
        tag, r = at.split('@'); tag = number(int(tag, 16)); off = int(r) * 8
        with open(trace, 'rb') as f:
            f.seek(off); a = struct.unpack('<I', f.read(8)[:4])[0]
        if a >> 28 != FIFO or (a >> 3) & 0x3ff != tag: raise Bad('record %s is %08x, not a %03x command' % (r, a, tag))
        return off
    tag, k = at.split(':')
    t, k = number(int(tag, 16)), int(k)
    kind, code = ('u.hi' if t & 0x100 else 'u.lo') if t < 0x200 else ('p.hi' if t & 0x100 else 'p.lo'), '%02x' % (t & 0xff)
    out = inproc.run(['tracescan', trace, '--tag', '0x%03x' % t, '--limit', str(k + 100), '--words', '1']).check().stdout
                                                # (--limit counts its RESET lines too)
    offs = [int(f[0]) for f in (l.split() for l in out.splitlines()) if len(f) >= 3 and f[1] == kind and f[2] == code]
    if len(offs) < k: raise Bad('the trace has %d %03x commands, not %d' % (len(offs), t, k))
    return offs[k - 1]

def tags(script):
    """The script's commands' tags, in order (splice.py's parse)."""
    out = []
    for line in open(script, encoding='utf-8'):
        tok = line.split('#', 1)[0].split()
        if tok and tok[0] != 'mark': out.append(int(tok[0], 16) & 0x3ff)
    return out

def spliced(e, out):
    """The probe's trace, the script's records in a file of out to go in at their place in it
    (getest's GETEST_SPLICE) -> (the trace, (byte, the file), the byte the script ends at)."""
    trace = os.path.join(ROOT, e['trace'])
    at = where(trace, e['at'])
    ins = splice.script_records(os.path.join(PROBES, e['name'] + '.txt'))
    if onyx(trace):
        ins = b''.join(struct.pack('<II', a & ~0x1ff8 | FCG.get(a >> 3 & 0x3ff, 0) << 3, v) for a, v in struct.iter_unpack('<II', ins))
    path = os.path.join(out, e['name'] + '.rec')
    with open(trace, 'rb') as f, open(path, 'wb') as o:
        f.seek(at)
        o.write(ins)
        if e['kind'] == 'frame': o.write(f.read(8))    # (the command it went in before: the last cut)
    return trace, (at, path), at + len(ins)

def copy(e, out):
    """The same as a trace of its own, in out (to look at, or to change) -> (its path, byte offset of
    the script, of the record after it)."""
    trace, (at, rec), end = spliced(e, out)
    path = os.path.join(out, e['name'] + '.mpgtrace')
    with open(trace, 'rb') as f, open(rec, 'rb') as r, open(path, 'wb') as o:
        left = at
        while left:
            b = f.read(min(left, 64 << 20)); o.write(b); left -= len(b)
        o.write(r.read())
    return path, at, end

def stores(path):
    """getest -t's out.bin -> its markers and MPG-side stores: [(kind, register or tag, value)]"""
    d = open(path, 'rb').read()
    lows = d[0::16]                             # (16-byte records, their first bytes; the final
    recs = [16 * m.start() for m in re.finditer(b'[\xfb\xfd]', lows)]   # state's words after them)
    recs = (struct.unpack_from('<3I', d, p) for p in recs if p + 16 <= len(d))
    return [r for r in recs if r[0] in (MARK, MPG)]

def writes(recs, n, fcg=False):
    """stores()'s records -> [(tag, its word, {(list, byte): word})] for the last n tagged commands:
    the host-memory words each one's output DMA stores wrote (each place's last), as the MPG takes them
    (docs/re-mpg.md "G_ODMA_DATA"): two register sets, list (0x62), offset (0x61) and count (0x63),
    exchanged by G_ODMA_SWAP (0x66); a data word (0x60) goes to the list's pages at the position and
    steps it while the count's bits 22:0 aren't 0, else it is dropped; G_ODMA_LITTLE (0x65) puts it
    at the position ^ 4; a save register's store (0x67-0x6A) sends the other set's offset, count,
    list or the endianness as a data word.  At the script's first command both sets are made
    transfers to lists of their own (-1 and -2) from 0, as long as they go: what a program's
    feedback or selection gets from the kernel (pickfeed's p.hi 11, which no script sends), and
    the same start for both, whatever the program's own commands left in the registers.
    fcg: an Onyx's, whose 0x61 is the whole address (list 0 here) and which has no 0x62 and only
    the first two save registers."""
    marks = sum(1 for r in recs if r[0] == MARK)
    if marks < n: raise Bad('%d markers, the script has %d commands' % (marks, n))
    cur, other, little = [0, 0, 0], [0, 0, 0], 0   # (list, position, count)
    out, seen = [], 0
    for k, reg, v in recs:
        if k == MARK:
            seen += 1
            if seen == marks - n + 1: cur, other, little = [-1, 0, 0x7fffff], [-2, 0, 0x7fffff], 0
            if seen > marks - n: out.append((reg, v, {}))
            continue
        reg &= 0xff
        if reg == 0x61: cur[:2] = [0, v] if fcg else [cur[0], v]
        elif reg == 0x62: cur[0] = v
        elif reg == 0x63: cur[2] = v
        elif reg == 0x65: little = v & 1
        elif reg == 0x66: cur, other = other, cur
        elif reg == 0x60 or 0x67 <= reg <= 0x6a:
            if reg != 0x60: v = (other[1], other[2], other[0], little)[reg - 0x67]
            if cur[2] & 0x7fffff:
                cur[2] -= 1
                if out: out[-1][2][(cur[0], cur[1] ^ (4 if little else 0))] = v
                cur[1] += 4
    return out

def fold(cmds):
    """EXT_histogram's and EXT_minmax's answers as libGLcore takes them (docs/re/hle-opengl.md
    "EXT_histogram and EXT_minmax"): u.hi 91's is the rdata flag, then each of the GEs' tables, n
    words a GE, which libGLcore sums; u.hi 93's the flag, then each GE's eight floats (R's least and
    greatest, then G's, B's and A's), of which it takes the least and the greatest.  There are eight
    GEs in these probes' trace, a GE8's (an Onyx's has twelve).  Venice JIT's GEs each count the
    pixels they're given, venice HLE keeps one table, so both are compared folded: in the first
    block the eight's sums, the others 0, or in every block the least and the greatest (by the
    floats' order; a NaN, which no probe sends, after infinity)."""
    key = lambda b: b if b < 0x80000000 else 0x7fffffff - b
    out = []
    for tag, w0, mem in cmds:
        ps = sorted(mem)
        if tag in (0x191, 0x193) and len(ps) > 1 and (len(ps) - 1) % 8 == 0 and \
           all(p == (ps[0][0], ps[0][1] + 4 * i) for i, p in enumerate(ps)):
            v = [mem[p] for p in ps]
            n = (len(ps) - 1) // 8
            if tag == 0x191:
                f = [sum(v[1 + g * n + j] for g in range(8)) & 0xffffffff for j in range(n)]
                f += [0] * (7 * n)
            elif n == 8:
                f = [(min if k % 2 == 0 else max)((v[1 + g * 8 + k] for g in range(8)), key=key)
                     for k in range(8)] * 8
            else:
                f = v[1:]
            mem = dict(zip(ps, v[:1] + f))
        out.append((tag, w0, mem))
    return out

def compare_writes(J, H, ign):
    """Each command's writes through venice JIT against what venice HLE's memory holds there once the
    same command is done -> (words written, [(command, tag, word, JIT's, HLE's)] that differ)."""
    mem, words, diffs = {}, 0, []
    for k, (cj, ch) in enumerate(zip(J, H)):
        mem.update(ch[2])
        for (lst, pos), v in sorted(cj[2].items()):
            words += 1
            hv = mem.get((lst, pos))
            if hv != v and (cj[0], pos // 4) not in ign:
                diffs.append((k, cj[0], pos // 4, v, hv))
    return words, diffs

def both(f):
    """f('jit') and f('hle') at once, each a replay of its own (a probe takes as long as the slower
    one, not the two: 2026-12-04) -> {'jit': .., 'hle': ..}, or the first one's exception."""
    with ThreadPoolExecutor(2) as ex:
        futs = {m: ex.submit(f, m) for m in ('jit', 'hle')}
    return {m: futs[m].result() for m in ('jit', 'hle')}

def getest(how, m, out, ins, **env):
    """One replay through venice JIT or HLE (m), its messages kept in out; Bad unless it ends well"""
    r = inproc.run(['getest'] + how, env=cutdraw.getest_env(m == 'hle', gw=False, splice=ins, **env))
    open(os.path.join(out, m + '.log'), 'w', encoding='utf-8').write(r.stdout + r.stderr)
    if r.returncode: raise Bad('getest %s (%s) exit %d: %s' % (how[0], m, r.returncode, cutdraw.tail(r.stdout + r.stderr, 300)))

def images(path, n):
    """GETEST_RECS's file -> {(buffer, x, y): (colour, state, command)}: the pixels that the images of
    the last n tagged commands leave in the draw list, the colour's four channels in the bits the
    mask lets through, the state the other words that say what becomes of it.  (Venice JIT's GEs send
    an image's last packet at a later command at times: so the commands aren't told apart.)"""
    V, W = lay.V, lay.DRAW_WORDS
    d = open(path, 'rb').read()
    recs = [struct.unpack_from('<%dI' % W, d, p) for p in range(0, len(d) - 4 * W + 1, 4 * W)]
    marks = [i for i, r in enumerate(recs) if r[0] >> 16 == 0xFFFF]
    if len(marks) < n: raise Bad('%d markers, the script has %d commands' % (len(marks), n))
    out, cmd, i = {}, -1, marks[-n]
    while i < len(recs):
        r = recs[i]; i += 1
        if r[0] >> 16 == 0xFFFF: cmd += 1; continue
        if r[0] != lay.DRAW_IMAGE: raise Bad('command %d: a draw record of type %d: more than images (a frame probe\'s)' % (cmd, r[0]))
        w, cm = (lambda k: r[V[k]]), (r[V['DR_CMRG']], r[V['DR_CMBA']])
        mask = tuple(v >> s & 0xfff for v in cm for s in (0, 16)) if cm[0] >> 31 else (0xfff,) * 4
        test, blend = w('IMG_SMODE') & 0x20, w('DR_BLEND')
        state = (w('IMG_A'), w('IMG_KIND'), w('DR_WID'), test and w('IMG_SMODE'), test and w('IMG_SREF'),
                 blend, blend and w('DR_BKRG'), blend and w('DR_BKBA'), mask)
        buf, rows = w('DR_BUF') if any(mask) else 3, w('IMG_ROWS') or 1
        rows = range(rows) if rows < 1 << 31 else range(0, rows - (1 << 32), -1)
        for k in range(w('IMG_N')):
            q = recs[i + k // lay.IMG_PER][1 + 2 * (k % lay.IMG_PER):]
            q = (q[0] & 0xfff, q[0] >> 12 & 0xfff, q[0] >> 24 | q[1] << 8 & 0xf00, q[1] >> 4 & 0xfff)
            for y in rows: out[(buf, w('DR_X0') + k, w('DR_Y0') + y)] = (tuple(a & b for a, b in zip(q, mask)), state, cmd)
        i += -(-w('IMG_N') // lay.IMG_PER)
    return out

def run_image(e, out):
    trace, ins, end = spliced(e, out)
    script = tags(os.path.join(PROBES, e['name'] + '.txt'))
    def replay(m):
        recs = os.path.join(out, m + '.recs')
        getest(['-t', trace, os.path.join(out, m + '.bin')], m, out, ins, GETEST_RECS=recs)
        return images(recs, len(script))
    got = both(replay)
    J, H = got['jit'], got['hle']
    res, lines = {'jit': len(J), 'hle': len(H), 'vis': 0, '<16': 0, 'state': 0}, []
    show = lambda v: '%03x %03x %03x %03x %s, command %d (%03x)' % (v[0] + (v[1], v[2], script[v[2]])) if v else '-'
    for p in sorted(set(J) | set(H), key=lambda p: ((J.get(p) or H[p])[2], p[0], p[2], p[1])):
        j, h = J.get(p), H.get(p)
        if j and h and j[:2] == h[:2]: continue
        far = not j or not h or any(abs(a - b) >= 16 for a, b in zip(j[0], h[0]))
        res['vis' if far else '<16' if j[0] != h[0] else 'state'] += 1
        lines.append('buffer %d (%d, %d): venice JIT %s; venice HLE %s' % (p + (show(j), show(h))))
    open(os.path.join(out, 'diff.txt'), 'w', encoding='utf-8').write(''.join(l + '\n' for l in lines))
    return {k: v for k, v in res.items() if v or k in ('jit', 'hle')}, (lines[0] + ' (all: %s)' % os.path.join(out, 'diff.txt')) if lines else None

def run_words(e, out):
    trace, ins, end = spliced(e, out)
    script = tags(os.path.join(PROBES, e['name'] + '.txt'))
    fcg = onyx(trace)
    def replay(m):
        ob, ra = os.path.join(out, m + '.bin'), os.path.join(out, m + '.rast')
        how, more = ['-t', trace, ob], dict(GETEST_WORDS='1', GETEST_MPGW='1')
        if e['kind'] == 'reads': how, more = ['-r', trace, ra], dict(GETEST_FAKEFB='1', GETEST_MPGF=ob)
        getest(how, m, out, ins, **more)
        if e['kind'] == 'reads' and m == 'jit':    # (venice HLE sends the pixels themselves)
            recs = mpgpack.resolve(open(ob, 'rb').read(), open(ra, 'rb').read(), script.count(0x1ff), fcg)
        else: recs = stores(ob)
        w = writes(recs, len(script), fcg)
        if fcg: w = [(next((t for t in script if FCG.get(t) == c[0]), c[0]),) + c[1:] for c in w]
        if [c[0] for c in w] != script:
            raise Bad('%s: the last %d commands are not the script\'s' % (m, len(script)))
        return w
    got = both(replay)
    ign = set()
    for o in e['opts'].split(','):
        if o.startswith('ignore='): o = o[7:]
        if ':' in o: t, k = o.split(':'); ign.add((int(t, 16), int(k)))
    words, diffs = compare_writes(fold(got['jit']), fold(got['hle']), ign)
    lines = ['command %d (%03x): word %d %08x, venice HLE %s' % (k, t, i, v, '-' if h is None else '%08x' % h)
             for k, t, i, v, h in diffs]
    open(os.path.join(out, 'diff.txt'), 'w', encoding='utf-8').write(''.join(l + '\n' for l in lines))
    res = {'words': words, 'diff': len(diffs)}
    if diffs: res['sig'] = zlib.crc32('\n'.join(lines).encode())
    return res, (lines[0] + (' (all: %s)' % os.path.join(out, 'diff.txt')) if diffs else None)

def run_frame(e, out, keep=False, trace=None):
    """A frame probe's result (as fmt shows it), and a note.  trace: played in place of the probe's
    own up to the script, as long as that (regress.py's images_off_check: a window moved)."""
    own, ins, end = spliced(e, out)
    trace = trace or own
    o = dict(t.split('=') for t in e['opts'].split(',') if t.startswith('rm'))
    o = dict(rms=int(o.get('rms', 0)), rmt=int(o.get('rmtype', 0)))
    with inproc.frames(4) as fbs:               # (venice JIT's before and after, venice HLE's)
        jit, hle = fbs[:2], fbs[2:]
        both(lambda m: cutdraw.replay_draw(trace, [ins[0], end], m == 'hle', jit if m == 'jit' else hle, bmp=False,
                                           timeout=120, gw=False, splice=ins, **o))  # (the GEs on one thread: cutdraw.py)
        cnt, box = check.compare(jit[1], hle[1], os.path.join(out, 'cut.png'), base=(jit[0], hle[0]))
        if keep:
            for fb, n in zip(fbs, ('jit_before', 'jit_after', 'hle_before', 'hle_after')):
                fb.save(os.path.join(out, n + '.fb'))
    res = {'jit': cnt['jit'], 'hle': cnt['hle']}
    res.update((k, cnt[k]) for k in check.KEYS if cnt[k])
    return res, ('box %s, buffer %d: %s' % ((box[1:],) + box[:1] + (os.path.join(out, 'cut.png'),)) if box else None)

def read_times():
    """TIMES -> {probe: seconds its last run took}."""
    try: return {f[0]: float(f[1]) for f in (l.split() for l in open(TIMES, encoding='utf-8')) if len(f) == 2}
    except (OSError, ValueError): return {}

def write_times(took, done):
    took.update((e['name'], round(dt, 1)) for e, res, v, why, note, dt in done)
    with open(TIMES, 'w', encoding='utf-8', newline='\n') as f:
        f.write(''.join('%s %.1f\n' % kv for kv in sorted(took.items())))

def fmt(res):
    return ' '.join(('%s=%08x' if k == 'sig' else '%s=%d') % (k, v) for k, v in res.items())

def verdict(res, approved):
    """-> ('pass' | 'FAIL' | 'better' | 'new', why).  words= and jit= must be the approved ones,
    every count of differences no more than approved; with as many words differing as approved,
    sig= (their CRC-32) the approved one too: the same differences."""
    if approved is None: return 'new', 'nothing approved yet'
    ap = dict((k, int(v, 16) if k == 'sig' else int(v)) for k, v in (t.split('=') for t in approved.split()))
    counts = [k for k in set(res) | set(ap) if k not in SAME and k not in ('hle', 'sig')]
    worse = [k for k in counts if res.get(k, 0) > ap.get(k, 0)]
    moved = [k for k in SAME if k in res and res[k] != ap.get(k)]
    if res.get('diff') and res.get('diff') == ap.get('diff') and res.get('sig') != ap.get('sig'): moved.append('sig')
    if worse or moved:
        return 'FAIL', ', '.join('%s %s (approved %s)' % (k, fmt({k: res.get(k, 0)}).split('=')[1],
                                                         fmt({k: ap.get(k, 0)}).split('=')[1]) for k in moved + worse)
    if any(res.get(k, 0) < ap.get(k, 0) for k in counts):
        return 'better', 'approved %s' % approved
    return 'pass', ''

def run(e, keep):
    out = os.path.join(WORK, e['name'])
    if os.path.isdir(out): shutil.rmtree(out)
    os.makedirs(out)
    t = time.perf_counter()
    try:
        kinds = dict(words=run_words, reads=run_words, image=run_image)
        res, note = run_frame(e, out, keep) if e['kind'] == 'frame' else kinds[e['kind']](e, out)
        v, why = verdict(res, e['approved'])
    except (inproc.Failed, subprocess.SubprocessError, ValueError, OSError) as x:
        res, note, v, why = None, None, 'FAIL', str(x)
        with open(os.path.join(out, 'fail.log'), 'w', encoding='utf-8') as f: f.write(why + '\n')
    if not keep:                                # (a difference's picture is kept)
        for f in os.listdir(out):
            if f not in ('cut.png', 'diff.txt') and not f.endswith('.log'): os.remove(os.path.join(out, f))
    return e, res, v, why, note, time.perf_counter() - t

def run_all(ents, jobs, keep=False):
    """The probes, jobs of them at once, the longest first (the run ends on short ones), and beside
    those that draw a few that don't (they wait on other things) -> run()'s results, in ents'
    order."""
    took = read_times()
    first = sorted(ents, key=lambda e: -took.get(e['name'], 6.0 if e['kind'] == 'frame' else 2.0))
    few = max(1, jobs // 4)
    with ThreadPoolExecutor(max(1, jobs - few)) as fx, ThreadPoolExecutor(few) as wx:
        futs = {e['name']: (fx if e['kind'] == 'frame' else wx).submit(run, e, keep) for e in first}
    done = [futs[e['name']].result() for e in ents]
    write_times(took, done)
    return done

def here(e):
    """Whether a probe's trace is here."""
    return os.path.exists(os.path.join(ROOT, e['trace']))

def main(argv):
    jobs = 20
    if '--jobs' in argv:
        i = argv.index('--jobs'); jobs = int(argv[i + 1]); del argv[i:i + 2]
    keep, approve = '--keep' in argv, '--approve' in argv
    names = [a for a in argv if not a.startswith('--')]
    ents = read_list()
    known = set(e['name'] for e in ents)
    for n in names:
        if n not in known: sys.exit('hleprobe: no probe %s in %s' % (n, LIST))
    ents = [e for e in ents if not names or e['name'] in names]
    todo = [e for e in ents if here(e)]
    for e in ents:
        if e not in todo: print('%-7s skipped: no %s' % (e['name'], e['trace']))
    t0 = time.perf_counter()
    done = run_all(todo, jobs, keep)
    bad = 0
    for e, res, v, why, note, dt in done:
        print('%-7s %-5s %-6s %5.1f s  %s%s' % (e['name'], e['kind'], v, dt, fmt(res) if res else '',
                                                 ('  (%s)' % why) if why else ''))
        if note and v != 'pass': print('        %s' % note)
        bad += v == 'FAIL' and not (approve and res)
    if approve:
        ok = [(e, fmt(res)) for e, res, v, why, note, dt in done if res]
        write_approved(ok)
        print('hleprobe: approved %d' % len(ok))
    print('hleprobe: %d of %d probes pass (%d skipped), %.1f s' % (len(done) - bad, len(done), len(ents) - len(todo),
                                                                  time.perf_counter() - t0))
    return 1 if bad else 0

if __name__ == '__main__':
    sys.exit(main(sys.argv[1:]))
