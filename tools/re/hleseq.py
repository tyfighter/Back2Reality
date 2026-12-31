# hleseq.py REPIPE_CMDSEQ HLE_SEQ [-n N]: venice HLE's decoder against the CP's own (docs/re-hle.md
# "The decoder's check").
#
#   build/repipe.exe trace.mpgtrace - --cmdseq cp.txt
#   GETEST_HLE=1 GETEST_HLESEQ=hle.txt build/getest.exe -t trace.mpgtrace out.bin
#   python tools/re/hleseq.py cp.txt hle.txt
#
# Both files have a line per command: "n state tag flags words..." (flags: i in-band, f fed to the
# CP by the GEs).  repipe's is taken from the GL era on (gfxinit's p.hi 01, whose first word, the
# GE count - 1, is 5 or more), without the fed commands, which the HLE never sees.  The HLE writes
# only while it has the pipe, which is that era.  Every line must agree on the tag, the in-band
# flag and the words.  Prints the first N differences (default 1) with the lines before them.
import sys

def cp_lines(path):
    gl = False
    for line in open(path):
        p = line.split()
        if len(p) < 4: continue
        tag = int(p[2], 16)
        if tag == 0x301: gl = int(p[4], 16) >= 5
        if gl and 'f' not in p[3]:
            yield (tag, 'i' in p[3], tuple(p[4:]))

def hle_lines(path):
    for line in open(path):
        if line.startswith('>'): continue          # (an MPG-side store the command made: hlempg.py)
        p = line.split()
        if len(p) < 4: continue
        yield (int(p[2], 16), 'i' in p[3], tuple(p[4:]))

R = ['u.lo', 'u.hi', 'p.lo', 'p.hi']
def show(c):
    if c is None: return '(none)'
    tag, inb, w = c
    s = '%s %02X%s %d words:' % (R[tag >> 8], tag & 0xff, ' in-band' if inb else '', len(w))
    return s + ' ' + ' '.join(w[:12]) + (' ...' if len(w) > 12 else '')

def main():
    args = sys.argv[1:]
    limit = 1
    if '-n' in args:
        i = args.index('-n'); limit = int(args[i + 1]); del args[i:i + 2]
    if len(args) != 2: sys.exit('usage: hleseq.py REPIPE_CMDSEQ HLE_SEQ [-n N]')
    a, b = cp_lines(args[0]), hle_lines(args[1])
    n = bad = 0
    hist = []
    while True:
        x, y = next(a, None), next(b, None)
        if x is None and y is None: break
        if x != y:
            bad += 1
            if bad <= limit:
                print('difference at command %d of the GL era:' % n)
                for h in hist[-4:]: print('   both: %s' % show(h))
                print('   CP:   %s' % show(x))
                print('   HLE:  %s' % show(y))
            if x is None or y is None or bad >= limit: break   # (past a difference the two
        hist.append(x)                                         # are out of step anyway)
        if len(hist) > 8: hist = hist[-4:]
        n += 1
    print('%d commands compared%s' % (n, ', stopped at a difference' if bad else ': the same'))
    sys.exit(1 if bad else 0)

main()
