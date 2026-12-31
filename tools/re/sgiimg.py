# sgiimg.py in.img out.png -- an SGI image file (the RE diagnostics' reference images,
# /usr/diags/RE/gold/CRC_*/*.img) as a PNG; as a module, read(path) -> (w, h, rows of RGB bytes,
# top row first).
#
# The SGI image format (Paul Haeberli's, as in IRIX's libimage): a 512-byte big-endian header -
# magic 474 (u16), storage (u8: 0 verbatim, 1 RLE), bytes per channel (u8), dimension (u16),
# xsize, ysize, zsize (u16), pixmin, pixmax (u32), 4 dummy bytes, a 80-byte name, colormap id
# (u32) - then, for RLE, tables of each scanline's start offset and length (u32 each, ysize *
# zsize entries, channel-major), then the runs: a count byte, bit 7 set = that many literal bytes
# follow, clear = the next byte repeated that many times, 0 ends the row.  Rows are stored bottom
# first; channels are R, G, B (and A).  Only 1 byte per channel is handled (all the diagnostics'
# images).
import os, struct, sys
sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
from common import png                  # (goldcmp.py and venfb.py call sgiimg.png)

def read(path):
    d = open(path, 'rb').read()
    magic, storage, bpc, dim, xs, ys, zs = struct.unpack_from('>HBBHHHH', d, 0)
    assert magic == 474, 'not an SGI image'
    assert bpc == 1, 'only 1 byte per channel'
    if dim == 1: ys = zs = 1
    elif dim == 2: zs = 1
    chans = []
    if storage == 0:
        for z in range(zs):
            chans.append([d[512 + (z * ys + y) * xs: 512 + (z * ys + y + 1) * xs] for y in range(ys)])
    else:
        n = ys * zs
        starts = struct.unpack_from('>%dI' % n, d, 512)
        for z in range(zs):
            rows = []
            for y in range(ys):
                p = starts[z * ys + y]; row = bytearray()
                while True:
                    c = d[p]; p += 1; cnt = c & 0x7f
                    if not cnt: break
                    if c & 0x80: row += d[p:p + cnt]; p += cnt
                    else: row += bytes([d[p]]) * cnt; p += 1
                rows.append(bytes(row[:xs]).ljust(xs, b'\0'))
            chans.append(rows)
    while len(chans) < 3: chans.append(chans[0])
    out = []
    for y in range(ys - 1, -1, -1):                   # (stored bottom row first)
        r, g, b = chans[0][y], chans[1][y], chans[2][y]
        out.append(bytes(v for x in range(xs) for v in (r[x], g[x], b[x])))
    return xs, ys, out

if __name__ == '__main__':
    w, h, rows = read(sys.argv[1])
    png(sys.argv[2], w, h, rows)
    print('%d x %d' % (w, h))
