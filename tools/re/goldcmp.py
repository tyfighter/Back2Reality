# goldcmp.py GOLD OURS [OUT.png] [--shift DX,DY]: compare a frame with one of SGI's gold frames.
#
# GOLD is SGI's reference, gold/fbNAME.ven{1,2,4} (the RE diagnostics' screen compares, made on
# RealityEngine hardware by grabfb: docs/re-tests.md "SGI's gold frames"); OURS is the same test's
# frame grabbed in the emulator by the same grabfb (tools/gltest/gold.sh: res/fbNAME.img).  Both
# are in the format tools/re/venfb.py reads: 8 bits a component, as lrectread gives them.  Printed:
# the pixels equal, the largest difference in any component, how many pixels differ by more than
# 1, 4 and 16 / 255, and the box around those over 16; OUT.png shows gold, ours and the difference
# (x 8, saturated) side by side at half size.  --shift DX,DY compares our pixel (x + DX, y + DY)
# with gold's (x, y) (a window placed elsewhere; outside ours counts as different).
import os, sys
sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
import venfb, sgiimg

def main(argv):
    shift = (0, 0)
    if '--shift' in argv:
        i = argv.index('--shift'); shift = tuple(int(v) for v in argv[i + 1].split(','))
        del argv[i:i + 2]
    if len(argv) < 2:
        print(__doc__ if __doc__ else 'usage: goldcmp.py GOLD OURS [OUT.png] [--shift DX,DY]')
        return 2
    gw, gh, grows = venfb.read(argv[0])
    ow, oh, orows = venfb.read(argv[1])
    dx, dy = shift
    eq = over1 = over4 = over16 = 0; dmax = 0
    box = [gw, gh, -1, -1]
    diff_rows = []; our_rows = []
    hist = [0] * 256
    for y in range(gh):
        g = grows[y]; oy = y + dy
        o = orows[oy] if 0 <= oy < oh else None
        drow = bytearray(gw * 3); orow = bytearray(gw * 3)
        for x in range(gw):
            ox = x + dx
            if o is None or not 0 <= ox < ow:
                d = 255; op = (255, 0, 255)
            else:
                op = o[ox * 3:ox * 3 + 3]
                d = max(abs(g[x * 3] - op[0]), abs(g[x * 3 + 1] - op[1]), abs(g[x * 3 + 2] - op[2]))
            orow[x * 3:x * 3 + 3] = bytes(op)
            hist[d] += 1
            if d == 0: eq += 1
            if d > dmax: dmax = d
            if d > 1: over1 += 1
            if d > 4: over4 += 1
            if d > 16:
                over16 += 1
                if x < box[0]: box[0] = x
                if y < box[1]: box[1] = y
                if x > box[2]: box[2] = x
                if y > box[3]: box[3] = y
            v = min(255, d * 8); drow[x * 3:x * 3 + 3] = bytes((v, v, v))
        diff_rows.append(bytes(drow)); our_rows.append(bytes(orow))
    n = gw * gh
    print('%s: %d x %d; equal %d (%.3f%%), max difference %d, > 1: %d, > 4: %d, > 16: %d (%.3f%%)%s' % (
        os.path.basename(argv[1]), gw, gh, eq, 100.0 * eq / n, dmax, over1, over4, over16,
        100.0 * over16 / n, ', box x %d-%d, y %d-%d (top row 0)' % (box[0], box[2], box[1], box[3])
        if over16 else ''))
    print('  differences: ' + ', '.join('%d: %d' % (d, c) for d, c in enumerate(hist) if c and d)[:400])
    if len(argv) > 2:
        w2, h2 = gw // 2, gh // 2
        out = []
        for y in range(h2):
            row = bytearray()
            for rows in (grows, our_rows, diff_rows):
                r = rows[y * 2]
                row += b''.join(r[x * 6:x * 6 + 3] for x in range(w2))
            out.append(bytes(row))
        sgiimg.png(argv[2], w2 * 3, h2, out)
    return 0

if __name__ == '__main__':
    sys.exit(main(sys.argv[1:]))
