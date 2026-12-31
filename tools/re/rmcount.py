# rmcount.py -- an MPG trace (b2r -g; sys/mpg.asm) rewritten for another count of RM4 boards
# (2026-12-09): the words the kernel and the X server send by the count, so that a trace recorded
# on one RM4 replays as on two or four (getest GETEST_RMS, gfxview --rms; regress.py's "rms
# replays"), and for another screen's size, its GL windows moved on it (regress.py's "vof large
# replays").  The words:
#   p.hi 01 (cp_init_cp)   {GE count - 1, RM count - 1}
#   p.hi 02 (cp_init_ge)   {GE count, RM count, ...}
#   p.hi 06 (the textport's setup, mode 0) {mode, xres, yres, pixel_depth, tiles_per_line, console}
#   u.hi C0 (X's xinit)    {width, height, words a pixel, tiles_per_line, baseTileAddr}
#   p.hi 1D (a GL window)  {its clip ID, x << 16 | y (its lower left corner), width << 16 | height, ..}
#   p.hi 37 (from IRIX 6.1 and patch 0918) {x, y, 0}, the same corner, where a copy's read starts
# pixel_depth and tiles_per_line by IRIX 6.2's kernel's rule (venice_calcframebuffer, CONFIRMED:
# docs/re-raster.md "Tiles, pixel sizes and the RM count"): tiles_per_line = ceil(w / (80 n)),
# the tiles that times ceil(h / 8), large pixels (2: 64 words) up to 512 tiles, medium (1: 32)
# up to 1024, small (0: 16) up to 2048.  What the programs ask stays the one-RM session's: a
# session on n RMs would differ past these words (X's visuals, GL's multisample configurations;
# on a larger screen, where X puts everything), so a rewritten trace tests the pipe's side of the
# count and the size (ge.u's, the CP's, venice HLE's, the raster models'), not the guest's.
#
#   python tools/re/rmcount.py IN.mpgtrace OUT.mpgtrace N [WxH [DX,DY]]
#                  N: 1, 2 or 4; WxH: the screen's size; DX,DY: how far its GL windows move, and
#                  what their programs draw with them (X's drawing stays where it was)
#
# A command's first word is its FIFO store's record, (0x1F000000 | tag << 3, word), and each word
# after it the next FIFO store's, (0x1F000000, word), whatever records come between (mpgtrace.py:
# kind 1, all four bytes).
import struct, sys

TAGS = {0x301: 'p.hi 01', 0x302: 'p.hi 02', 0x306: 'p.hi 06', 0x1C0: 'u.hi C0', 0x31D: 'p.hi 1D',
        0x337: 'p.hi 37'}

def depth(w, h, n):
    """(pixel_depth, tiles_per_line) of a w x h screen on n RMs."""
    tpl = -(-w // (80 * n))
    tiles = tpl * ((h + 7) >> 3)
    return (2 if tiles <= 512 else 1 if tiles <= 1024 else 0), tpl

def commands(d):
    """The trace's commands that carry the count or a place: [(tag, [the records of its words])],
    in order."""
    out, n = [], len(d) // 8
    for tag in TAGS:
        key = struct.pack('<I', 0x1F000000 | tag << 3)
        i = d.find(key)
        while i >= 0:
            if i % 8 == 0:
                ix, j = [i // 8], i // 8 + 1
                while j < n and len(ix) < 6:
                    a = struct.unpack_from('<I', d, j * 8)[0]
                    if a >> 28 == 1:
                        if (a >> 3) & 0x3ff: break      # (the next command)
                        ix.append(j)
                    j += 1
                out.append((tag, ix))
            i = d.find(key, i + 1)
    return sorted(out, key=lambda c: c[1][0])

def rewrite(src, dst, n, size=None, move=(0, 0), end=None):
    """src's trace (its first end bytes, if given) with its count-bearing words for n RMs (and those
    that carry the screen's size for size, w x h pixels, and its GL windows moved by move, (dx,
    dy)) written to dst -> [(command, record, words before, words after)]."""
    assert n in (1, 2, 4), n
    with open(src, 'rb') as f: d = bytearray(f.read(end))
    done = []
    for tag, ix in commands(d):
        w = [struct.unpack_from('<I', d, i * 8 + 4)[0] for i in ix]
        new = list(w)
        if tag == 0x301 and len(w) >= 2: new[1] = n - 1
        elif tag == 0x302 and len(w) >= 2: new[1] = n
        elif tag == 0x306 and len(w) >= 5 and w[0] == 0:
            if size: new[1:3] = size
            new[3], new[4] = depth(new[1], new[2], n)
        elif tag == 0x1C0 and len(w) >= 4:
            if size: new[0:2] = size
            dp, new[3] = depth(new[0], new[1], n)
            new[2] = 16 << dp
        elif tag == 0x31D and len(w) >= 2:
            new[1] = ((w[1] >> 16) + move[0] & 0xffff) << 16 | w[1] + move[1] & 0xffff
        elif tag == 0x337 and len(w) >= 3:
            new[:2] = [v + m & 0xffffffff for v, m in zip(w, move)]
        for i, v in zip(ix, new): struct.pack_into('<I', d, i * 8 + 4, v)
        done.append((TAGS[tag], ix[0], w, new))
    open(dst, 'wb').write(d)
    return done

if __name__ == '__main__':
    if not 4 <= len(sys.argv) <= 6 or sys.argv[3] not in ('1', '2', '4'):
        sys.exit('usage: rmcount.py IN.mpgtrace OUT.mpgtrace N (1, 2 or 4) [WxH [DX,DY]]')
    size = tuple(map(int, sys.argv[4].split('x'))) if len(sys.argv) > 4 else None
    move = tuple(map(int, sys.argv[5].split(','))) if len(sys.argv) > 5 else (0, 0)
    for cmd, rec, w, new in rewrite(sys.argv[1], sys.argv[2], int(sys.argv[3]), size, move):
        print('%s at record %d: %s -> %s' % (cmd, rec, ' '.join('%x' % v for v in w),
                                              ' '.join('%x' % v for v in new)))
