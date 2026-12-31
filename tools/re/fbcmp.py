# fbcmp.py a.bin b.bin -- compare two frame-buffer dumps (gfxview -F / B2R's vk_dump_fb, and
# rerast's third argument: raster.c fbdump) plane by plane.  The format: "B2R-FBUF", u32
# width (six bands of the frame buffer's width W, 1280, or more in a larger video format: colour
# buffer 0, then buffer 1 at x + W, the depth at x + 2 W, the accumulation buffer at x + 3 W, a
# 24-bit one's high 12 bits at x + 4 W, the plane words at x + 5 W; five, four and three bands of
# 1280 before them), height, then raster order (row 0 = bottom), four u16 a pixel: R, G, B, A (A
# bit 0 = colour index, bits 15:4 the alpha planes; until 2026-12-06 buffer 0's bits 5:4 were the
# popup planes and 12:8 the window ID; the depth's R = bits 15:0, G = 31:16, B the stencil, A the
# clip ID; the accumulation buffer's R, G, B signed, or a 24-bit buffer's low 12 bits; the plane
# words' R = word 3, the overlay's banks, G = word 2, the underlay, its enable and clip IDs, B =
# word 0 but its bits 9:8: the popup planes 15:14, X's opaque-normal bits 13:10, the window ID 7:3
# and the overlay display ID 2:0: gfx/gfx.inc).
#
# Reported separately: the colour-index flag; the index (R of colour-index pixels); the 12-bit
# colour (R, G, B of RGB pixels); the alpha planes, each per buffer; the popup planes; the window
# IDs; the depth; the stencil; the clip IDs; the accumulation buffer (both bands); the overlay; the
# underlay (word 2); the overlay display ID and opaque-normal bits.  The G and B of colour-index
# pixels aren't compared (nothing displays them).  Exit code 0 when all agree.
import os, struct, sys
sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
from common import fb_band, fb_diff, fb_read

def compare(a, b):
    """Two dumps (files, or inproc.py's Mems) -> {plane: its pixels that differ}."""
    wa, ha, A = fb_read(a); wb, hb, B = fb_read(b)
    assert (wa, ha) == (wb, hb), 'sizes differ'
    diff = {k: [] for k in ('ci flag', 'index', 'colour', 'alpha', 'ci flag 1', 'index 1', 'colour 1',
                            'alpha 1', 'popup', 'window ID', 'depth', 'stencil', 'clip ID', 'accum',
                            'overlay', 'underlay', 'ODID, opaque')}
    bw = fb_band(wa)
    for n in fb_diff(A, B)[0]:
        ra, ga, ba, aa = struct.unpack_from('<4H', A, 8 * n); rb, gb, bb, ab = struct.unpack_from('<4H', B, 8 * n)
        x, y = n % wa, n // wa
        p = (x % bw, y)
        if x >= 5 * bw:
            if ra != rb: diff['overlay'].append(p)
            if ga != gb: diff['underlay'].append(p)
            if (ba ^ bb) & 0xc000: diff['popup'].append(p)
            if (ba ^ bb) & 0xf8: diff['window ID'].append(p)
            if (ba ^ bb) & 0x3c07: diff['ODID, opaque'].append(p)
            continue
        if x >= 3 * bw:
            diff['accum'].append(p)
            continue
        if x >= 2 * bw:
            if (ra, ga) != (rb, gb): diff['depth'].append(p)
            if ba != bb: diff['stencil'].append(p)
            if aa != ab: diff['clip ID'].append(p)
            continue
        s = ' 1' if x >= bw else ''
        if (aa ^ ab) & 1: diff['ci flag' + s].append(p)
        elif aa & 1:
            if ra != rb: diff['index' + s].append(p)
        elif (ra, ga, ba) != (rb, gb, bb): diff['colour' + s].append(p)
        if (aa ^ ab) & 0xfff0: diff['alpha' + s].append(p)
    return diff

def same(a, b):
    """Whether two dumps agree in every plane."""
    return not any(compare(a, b).values())

if __name__ == '__main__':
    diff = compare(sys.argv[1], sys.argv[2])
    for k, v in diff.items():
        print('%-10s %7d pixels differ%s' % (k, len(v), (' (first x=%d y=%d, raster coordinates)' % v[0]) if v else ''))
    sys.exit(1 if any(diff.values()) else 0)
