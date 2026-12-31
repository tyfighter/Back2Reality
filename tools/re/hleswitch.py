# hleswitch.py TRACE [-n N] [-s SEED]: an Onyx's context switch in the middle of every kind of command,
# through venice HLE (gfx/hle.asm cmd_end, suspend, h_resume; docs/re-hle.md "The Onyx's
# RealityEngine2").
#
# A switch can stop a program between any two words of a command.  How often it does depends on the
# program (1 of 1,584 switches in one recording, 255 of 874 in another, 2026-12-17), and the pixel
# and texture streams, whose words go up to the next command, are the ones with the most to lose.
# So this takes a recording (b2r -g) and, for each of the first N uses of each command (default
# 20), stops the command at a place of its words picked at random and puts in what IRIX sends to
# switch the context away and back (fcg_cp.u's 3EE, 399, 38B, 342, 308, 3CA, 312, the light context
# in-band, 381).  getest decodes both traces with the HLE, and every command must come out with the
# same words: a stopped one's line has its words so far, and 381's line the rest.  The stores to the
# host must be the same too, but for those of the switches, and so must what is drawn (GETEST_RECS).
# No GPU, no window.
#
# Its own test (2026-12-17): seven mistakes planted in that code, one at a time.  It notices six; the
# seventh, a stopped command's in-band flag lost, changes nothing on an Onyx, whose programs' commands
# never come in-band.
import sys, os, struct, random, subprocess, collections
sys.path.insert(0, os.path.join(os.path.dirname(os.path.abspath(__file__)), '..', '..', 'gfx'))
import layout as lay                              # gfx/layout.py: a draw record's words

ROOT = os.path.dirname(os.path.dirname(os.path.dirname(os.path.abspath(__file__))))
OUT = os.path.join(ROOT, 'build', 'run', 'hleswitch')
FIFO = 1 << 28 | 0xf << 24
LIGHT = 156                                       # the light context's words after 0x3ED
SAVE, RESUME = 0x3ee, 0x381

def rec(tag, word): return struct.pack('<II', FIFO | tag << 3, word & 0xffffffff)
def cmd(tag, *w): return rec(tag, w[0]) + b''.join(rec(0, x) for x in w[1:])

def switch(bank, ctx):
    if ctx == 0x12345678: ctx = 0x0a000000 + bank # (a new context's word the first time only)
    away = (cmd(SAVE, 0x800, 0, 0, 0, 0, 0, 0, 0x30a, 1, 0xbad2babe, 1) + cmd(0x399, 0x3c1, 0x3cb, 0xa1b2c3d4)
            + cmd(0x38b, 0xf1f0f1f0) + cmd(0x342, 8, 2, 3)
            + cmd(0x308, 0xbadbadba, 0xaaaaaaaa, 0xbbbbbbbb, 0xcccccccc)
            + cmd(0x308, 0xfeedfeed, 0x11111111, 0x22222222, 0x33333333))
    back = (cmd(0x3ca, bank) + cmd(0x312, ctx) + rec(0, 0x3ed) + b''.join(rec(0, 0) for _ in range(LIGHT))
            + cmd(RESUME, 0x1234, 3))
    return away + back

def build(path, n, rnd):
    d = open(path, 'rb').read()
    d = d[:len(d) // 8 * 8]
    recs = [(i, a, v) for i, (a, v) in enumerate(struct.iter_unpack('<II', d))]
    if recs[0][1] & 0xf0ffffff != 3 << 28 or recs[0][2] != 0xee180000: sys.exit('not an Onyx\'s trace')
    out = []; last = 0; seen = collections.Counter(); at = []
    gl = False; bank = ctx = None
    i = 0
    fifo = [(i, (a >> 3) & 0x3ff, v) for i, a, v in recs if a >> 28 == 1]
    k = 0
    while k < len(fifo):
        i, tag, v = fifo[k]
        j = k + 1
        while j < len(fifo) and fifo[j][1] == 0: j += 1
        if tag == 0x301: gl = v >= 5; bank = ctx = None
        elif tag == 0x3ca: bank = v
        elif tag == 0x312: ctx = v
        elif gl and 0 < tag < 0x200 and ctx is not None and bank is not None and j - k > 1:
            if seen[tag] < n:                     # (stopped after word w of its j - k)
                seen[tag] += 1
                w = rnd.choice([1, j - k - 1, j - k, rnd.randint(1, j - k)])
                cut = fifo[k + w - 1][0] + 1
                out.append(d[last * 8:cut * 8]); last = cut
                out.append(switch(bank, ctx))
        k = j
    out.append(d[last * 8:])
    return b''.join(out), seen

def getest(trace, log):
    env = dict(os.environ, GETEST_HLE='1', GETEST_HLESEQ=log, GETEST_FAKEFB='1', GETEST_RECS=log + '.recs')
    if os.path.exists(log): os.remove(log)
    r = subprocess.run([os.path.join(ROOT, 'build', 'getest.exe'), '-t', trace, log + '.bin'], env=env,
                       stdout=subprocess.PIPE, stderr=subprocess.STDOUT, cwd=ROOT)
    os.remove(log + '.bin')
    if r.returncode: sys.exit('getest: exit %d\n%s' % (r.returncode, r.stdout.decode(errors='replace')[-2000:]))
    return r.stdout.decode(errors='replace')

def lines(path):
    # [tag, flags, words, stores] a command; a store's line is "> reg value high"
    c = []
    for l in open(path):
        p = l.split()
        if l[0] == '>':
            if c: c[-1][3].append(tuple(p[1:]))
        else: c.append([int(p[2], 16), p[3], p[4:], []])
    return c

def records(path):
    # the draw records, without getest's marker before each command.  A GL draw (venice HLE's triangles,
    # lines or points) comes a primitive at a time: what's pending when its context is switched away is
    # drawn then, so a draw can be in two pieces
    d = open(path, 'rb').read(); n = lay.DRAW_WORDS; w = memoryview(d[:len(d) // (4 * n) * 4 * n]).cast('I')
    out = []; i = 0
    while i < len(w):
        t = w[i]
        if t >> 16 == 0xffff: i += n; continue
        k = n * (w[i + lay.GL_ENTS] if t == lay.DRAW_GL else 1)
        r = w[i:i + k].tolist(); i += k
        per = {0: 3, 1: 2, 2: 1}.get(r[lay.GL_KIND]) if t == lay.DRAW_GL else None
        if not per: out.append(tuple(r)); continue
        v, s, at = r[lay.GL_VERTS], r[lay.GL_STRIDE], r[lay.GL_VTX]
        state = hash(tuple(r[lay.GL_KIND:lay.GL_VTX] + r[lay.GL_VTX + 1:at]))
        for p in range(0, v, per):
            x = r[at + p * s:at + (p + per) * s]
            if r[lay.GL_FLAGS] & lay.GL_F_LPOS: x += r[at + v * s + 4 * p:at + v * s + 4 * (p + per)]
            out.append((t, state) + tuple(x))
    return out

def joined(c):
    # the switches taken out: a stopped command and its 381's words together again
    out = []; i = 0; n = whole = 0
    while i < len(c):
        if c[i][0] == SAVE and c[i][2][0] == '00000800':
            j = i
            while c[j][0] != RESUME: j += 1
            n += 1
            rest = c[j][2][2:]
            if rest: out[-1][2] = out[-1][2] + rest   # (its stores came when it was done)
            else: whole += 1
            if c[j][3]: out[-1][3] = out[-1][3] + c[j][3]
            i = j + 1
        else: out.append(c[i]); i += 1
    return out, n, whole

def main():
    args = sys.argv[1:]; n = 20; seed = 1
    if '-n' in args: i = args.index('-n'); n = int(args[i + 1]); del args[i:i + 2]
    if '-s' in args: i = args.index('-s'); seed = int(args[i + 1]); del args[i:i + 2]
    if len(args) != 1: sys.exit('usage: hleswitch.py TRACE [-n N] [-s SEED]')
    os.makedirs(OUT, exist_ok=True)
    d, seen = build(args[0], n, random.Random(seed))
    p = os.path.join(OUT, 'switched.trace'); open(p, 'wb').write(d)
    getest(args[0], os.path.join(OUT, 'a.txt')); log = getest(p, os.path.join(OUT, 'b.txt'))
    for l in log.splitlines():
        if 'interrupted' in l: print(l)
    a = lines(os.path.join(OUT, 'a.txt')); b, k, whole = joined(lines(os.path.join(OUT, 'b.txt')))
    print('%d switches in %d kinds of commands, %d of them after the last word' % (k, len(seen), whole))
    bad = 0
    for i, (x, y) in enumerate(zip(a, b)):
        if x != y:
            bad += 1
            if bad <= 3:
                print('command %d:' % i)
                print('   as recorded: %03x %s %d words %s, %d stores' % (x[0], x[1], len(x[2]), ' '.join(x[2][:8]), len(x[3])))
                print('   switched:    %03x %s %d words %s, %d stores' % (y[0], y[1], len(y[2]), ' '.join(y[2][:8]), len(y[3])))
    if len(a) != len(b): print('%d commands, %d when switched' % (len(a), len(b))); bad += 1
    print('%d commands: %s' % (len(a), 'the same' if not bad else '%d differ' % bad))
    a, b = records(os.path.join(OUT, 'a.txt.recs')), records(os.path.join(OUT, 'b.txt.recs'))
    i = next((i for i, (x, y) in enumerate(zip(a, b)) if x != y), min(len(a), len(b)))
    if i < max(len(a), len(b)): print('draws: %d, %d when switched; the first difference at %d' % (len(a), len(b), i))
    else: print('%d draws: the same' % len(a))
    sys.exit(1 if bad or a != b else 0)

main()
