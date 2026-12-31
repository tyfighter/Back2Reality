# rastmove.py -- a raster stream (.rast) moved on the screen (2026-12-09): every absolute coordinate
# in its Triangle Bus words DX pixels further right and DY rows further up, so that it draws the
# same picture there. For the part of a larger video format's screen that no stream recorded at
# 1280 x 1024 reaches (regress.py's "vof large"; docs/re-raster.md "Formats past 1280 x 1024").
#
#   python tools/re/rastmove.py IN.rast OUT.rast DX DY
#
# The stream is one of Triangle Bus words: getest -r's through venice JIT, or gef2rast.py's. (Not
# repipe's, whose records are the GEs' stores before the GEF converts them, and not venice HLE's,
# of draw records.)
#
# DX is a multiple of 320 and DY of 32, so that what depends on a pixel's place stays in phase:
# the x interleave's groups of 10 pixels, a fill's blocks (80, 160 or 320 pixels on one, two or
# four RMs) and the polygon pattern's 32 x 32. The words that hold a place (docs/re-raster.md "The
# Triangle Bus registers"): the XY words (0x00-0x04), the scissor (0x45, 0x4D), a fill's or a
# read's rectangle (passthroughs 0x4190-0x4193) and a copy's references (Load Data with field 3 =
# 0xFFE). The cursor's chips and the display tables stay as they are, and a stream that never sets
# the scissor draws to the larger screen's edges, where it drew to the smaller one's.
import struct, sys

XY, IMAGE, XY_X, TEXLOAD, SCISSOR1, SCISSOR2, LOAD, PASS = range(5), 0x03, 0x04, 0x05, 0x45, 0x4D, 0x49, 0x7F
REGS = frozenset(XY) | {TEXLOAD, SCISSOR1, SCISSOR2, LOAD, PASS}
KINDS = (0x08, 0x09, 0x0D, 0x0E, 0x0F)          # (records: the next stream, a cut, words, a VC write)

def word(reg, w, dx, dy, img):
    """Register reg's 48-bit word w, moved; img: Load Data holds an image's pixels now."""
    gx = dx // 10 << 4                          # (the interleave: a group of 10 pixels, 4 bits in it)
    if reg in XY:
        y, x1, x0 = w >> 34, w >> 13 & 0x1fff, w & 0x1fff
        y = (y & 0x3ff) + dy if reg == XY_X else y + dy & 0x3fff    # (XY_X's row: its low bits only)
        if reg: x1 = x1 + gx & 0x1fff           # (XY_Poly's is no place)
        return y << 34 | w & 0xff << 26 | x1 << 13 | x0 + gx & 0x1fff
    if reg == SCISSOR1:
        return w & ~0x3fffff | min((w >> 11 & 0x7ff) + dy, 0x7ff) << 11 | min((w & 0x7ff) + dy, 0x7ff)
    if reg == SCISSOR2:
        return w & ~0xffffff | min((w >> 12 & 0xfff) + gx, 0xfff) << 12 | min((w & 0xfff) + gx, 0xfff)
    if reg == LOAD and img and w >> 36 == 0xffe:
        return w & ~0xffffff000 | ((w >> 24 & 0xfff) + dx & 0xfff) << 24 | ((w >> 12 & 0xfff) + dy & 0xfff) << 12
    if reg == PASS:
        a, v = w >> 32, w & 0xffffffff
        if a in (0x4190, 0x4192): return a << 32 | v & ~0x1fff | (v & 0x1fff) + gx & 0x1fff
        if a in (0x4191, 0x4193): return a << 32 | v & ~0x1ffffff | (v & 0x1ffffff) + dy & 0x1ffffff
    return w

def move(src, dst, dx, dy):
    """src's stream moved by (dx, dy) written to dst -> how many of its words moved."""
    assert dx % 320 == 0 and dy % 32 == 0, (dx, dy)
    d = bytearray(open(src, 'rb').read())
    img, n, high = False, 0, None               # (high: an 0x0E record's register, whose word's bits
    for i, (a, v) in enumerate(struct.iter_unpack('<II', bytes(d))):    # 47:32 the next record has)
        if high is not None:
            reg, lo = high; high = None
            w = (v & 0xffff) << 32 | lo
        elif a >> 24 == 0x0E and a & 0xff in REGS: high = a & 0xff, v; continue
        elif a >> 24 == 0x0D and a >> 16 & 0xff in REGS: reg, w = a >> 16 & 0xff, (a & 0xffff) << 32 | v
        elif a >> 24 in KINDS or a == 0: continue
        else: raise ValueError('%s: record %d, %08x, is none of a Triangle Bus stream' % (src, i, a))
        if reg in XY: img = reg == IMAGE
        elif reg == TEXLOAD: img = False
        m = word(reg, w, dx, dy, img)
        if m == w: continue
        n += 1
        if a >> 24 == 0x0D: struct.pack_into('<II', d, i * 8, 0x0D000000 | reg << 16 | m >> 32, m & 0xffffffff)
        else:
            struct.pack_into('<I', d, i * 8 - 4, m & 0xffffffff)
            struct.pack_into('<I', d, i * 8 + 4, m >> 32)
    open(dst, 'wb').write(d)
    return n

if __name__ == '__main__':
    if len(sys.argv) != 5: sys.exit('usage: rastmove.py IN.rast OUT.rast DX DY (multiples of 320 and 32)')
    print('%d words moved' % move(sys.argv[1], sys.argv[2], int(sys.argv[3]), int(sys.argv[4])))
