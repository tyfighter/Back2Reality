# hlerecs.py JIT_RECS HLE_RECS [-n N] [--types]: the draw records venice HLE made against the JIT's
# raster stage's, for the same trace (docs/re-hle.md).
#
#   GETEST_RECS=jit.recs build/getest.exe -t trace.mpgtrace out.bin
#   GETEST_HLE=1 GETEST_RECS=hle.recs build/getest.exe -t trace.mpgtrace out.bin
#   python tools/re/hlerecs.py jit.recs hle.recs
#
# Each file is the records vk.asm would have drawn, in order (gfx/gfx.inc draw_t, 28 u32s each:
# getest's vk_draw writes them).  Both runs have the PROM's textport records (the JIT draws them in
# both); from gfxinit on, the JIT's come from the GEs' words and the HLE's from the X server's
# commands.  Prints each file's count by type, then the first N differences (default 1) with the
# records before them, field by field; getest's markers (a record 0xFFFF0000 | tag before each
# tagged FIFO command) show which command made what.  --dump RECS FROM[:TO] prints records.
import sys, os, struct, collections
sys.path.insert(0, os.path.join(os.path.dirname(os.path.abspath(__file__)), '..', '..', 'gfx'))
import layout as lay                    # gfx/layout.py: the records' words by name

W = lay.DRAW_WORDS
TYPES = {0: 'cont', lay.DRAW_FILL: 'Fill', lay.DRAW_SNAP: 'Snap', lay.DRAW_TRI: 'Tri', lay.DRAW_EDGE: 'Edge',
         lay.DRAW_IMAGE: 'Image'}
FIELDS = ['[%d]' % i for i in range(W)]           # (the header's words by draw_t's names)
for n, fld in lay.DRAW_T.items(): FIELDS[lay.V[n]] = fld

def load(path):
    d = open(path, 'rb').read()
    n = len(d) // (4 * W)
    return [struct.unpack_from('<%dI' % W, d, i * 4 * W) for i in range(n)]

R = ['u.lo', 'u.hi', 'p.lo', 'p.hi']
def show(r):
    if r is None: return '(none)'
    if r[0] >> 16 == 0xFFFF:                       # getest's marker: the command these follow
        t = r[0] & 0x3ff
        return '-- %s %02X %08x' % (R[t >> 8], t & 0xff, r[1])
    t = TYPES.get(r[0], str(r[0]))
    return '%s %s' % (t, ' '.join('%s=%x' % (FIELDS[i], r[i]) for i in range(1, W) if r[i]))

def main():
    args = sys.argv[1:]
    limit = 1
    if '-n' in args:
        i = args.index('-n'); limit = int(args[i + 1]); del args[i:i + 2]
    if len(args) == 3 and args[0] == '--dump':     # --dump RECS FROM[:TO]: records in range
        recs = load(args[1]); lo, _, hi = args[2].partition(':')
        lo = int(lo); hi = int(hi) if hi else lo + 40
        for i in range(lo, min(hi, len(recs))): print('%7d %s' % (i, show(recs[i])))
        return
    if len(args) != 2: sys.exit('usage: hlerecs.py JIT_RECS HLE_RECS [-n N] | --dump RECS FROM[:TO]')
    a, b = load(args[0]), load(args[1])
    for name, recs in (('JIT', a), ('HLE', b)):
        c = collections.Counter(TYPES.get(r[0], 'marker' if r[0] >> 16 == 0xFFFF else r[0]) for r in recs)
        print('%s: %d records: %s' % (name, len(recs), ', '.join('%s %d' % kv for kv in sorted(c.items(), key=str))))
    bad = 0
    for i in range(max(len(a), len(b))):
        x = a[i] if i < len(a) else None
        y = b[i] if i < len(b) else None
        if x == y: continue
        bad += 1
        print('difference at record %d:' % i)
        m = next((j for j in range(i - 1, -1, -1) if a[j][0] >> 16 == 0xFFFF), None)
        if m is not None and m < i - 3: print('   after: %s (record %d)' % (show(a[m]), m))
        for j in range(max(0, i - 3), i): print('   both: %s' % show(a[j]))
        print('   JIT:  %s' % show(x))
        print('   HLE:  %s' % show(y))
        if bad >= limit: break
    print('the same' if not bad else 'stopped at a difference')
    sys.exit(1 if bad else 0)

main()
