# venfb.py in.venN out.png -- a frame-buffer dump from the RE diagnostics' reference results
# (/usr/diags/RE/gold/fb{fly,ge,ppep,ras,shad,spin}.ven{1,2,4}: the screen after a named GL test,
# for 1, 2 or 4 RM boards) as a PNG; as a module, read(path) -> (w, h, rows of RGB bytes, top
# row first).
# venfb.py --sums in.venN N -- the text SGI's screen compares make of a frame on N RMs and compare
# with gold/NAME.venN by cmp, an exact match or a failure (spansum -i, read in IDA 2026-12-26): for
# each image engine the sum of bits 25:4 of its pixels in the frame's middle eighth, rows 448-575.
# Checked: it makes all 18 of SGI's files from SGI's frames (docs/re-tests.md "SGI's gold frames").
#
# The format, decoded 2026-10-31 (CONFIRMED 2026-12-26: SGI's sums come out of it to the bit):
# big-endian u32 words.  A header of 10 words: magic 0xFBBB1234, 2 (version?), 0, 0, x max
# (0x4FF), y max (0x3FF), four zeros.  Then one record per row: the number of words that follow for it,
# then runs - a count n > 0 followed by one pixel repeated n times, or a count -n followed by n
# literal pixels - until the row's width is covered.  A pixel is 0xAABBGGRR (alpha, blue, green,
# red; 8 bits each: lrectread's).  Rows are bottom first, as GL's.
import struct, sys
sys.path.insert(0, __import__('os').path.dirname(__import__('os').path.abspath(__file__)))

def words(path):
    """-> (w, h, rows of pixel words 0xAABBGGRR, bottom row first)"""
    d = open(path, 'rb').read()
    w = struct.unpack('>%dI' % (len(d) // 4), d[:len(d) // 4 * 4])
    assert w[0] == 0xfbbb1234, 'not a frame-buffer dump'
    xs, ys = w[4] + 1, w[5] + 1
    i = 10; rows = []
    while len(rows) < ys and i < len(w):
        n = w[i]; i += 1; end = i + n; row = []
        while i < end:
            c = w[i]; i += 1
            if c & 0x80000000:
                c = 0x100000000 - c; row += w[i:i + c]; i += c
            else:
                row += [w[i]] * c; i += 1
        assert len(row) == xs, 'row %d: %d pixels' % (len(rows), len(row))
        rows.append(row)
    return xs, ys, rows

def read(path):
    xs, ys, rows = words(path)
    return xs, ys, [bytes(v for p in row for v in (p & 0xff, (p >> 8) & 0xff, (p >> 16) & 0xff))
                    for row in reversed(rows)]

# which pair of a column's 16 image engines holds a pixel, by its row mod 8 and its group of ten
# columns, counted on its own RM, mod 8 (docs/re-raster-inventory.md "The chips and their connections")
PAIRS = ('23016745', '32670154', '67325401', '76543210', '54761032', '45107623', '10452376', '01234567')

def engine(x, y, rms):
    """The image engine that holds pixel (x, y), y from the bottom -> (RM, column 0-4, engine 0-15)"""
    t = x // 10
    return t % rms, x % 10 // 2, 2 * int(PAIRS[y % 8][t // rms % 8]) + x % 2

def sums(path, rms):
    """spansum -i's text for a frame on so many RMs"""
    xs, ys, rows = words(path); s = {}
    for y in range(ys // 16 * 7, ys // 16 * 9):
        for x, p in enumerate(rows[y]):
            e = engine(x, y, rms); s[e] = s.get(e, 0) + ((p & 0x3ffffff) >> 4) & 0xffffffff
    return '\n' + ''.join('RM %d Span %c:' % (r, 65 + c) + ''.join(' IE%x: %8x' % (k, s[r, c, k]) for k in
                          range(q, q + 4)) + '\n' for r in range(rms) for c in range(5) for q in (0, 4, 8, 12))

if __name__ == '__main__':
    if sys.argv[1] == '--sums':
        sys.stdout.write(sums(sys.argv[2], int(sys.argv[3]))); sys.exit()
    import sgiimg
    w, h, rows = read(sys.argv[1])
    sgiimg.png(sys.argv[2], w, h, rows)
    print('%d x %d' % (w, h))
