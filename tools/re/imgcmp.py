# imgcmp.py a b [--lut a.lut b.lut] -- compare two images of one size (PNG from rerast, 24-bit
# BMP from gfxview -W / b2r -W) pixel for pixel; with --lut, also two gamma table dumps
# (u32[4096], each the 12-bit value's DAC entry: gfxview -L, rerast --lut) entry for entry.
# Exit code 0 when identical.
import sys, struct, zlib

def png(p):
    d = open(p, 'rb').read(); i = 8; idat = b''
    while i < len(d):
        n, = struct.unpack('>I', d[i:i + 4]); t = d[i + 4:i + 8]
        if t == b'IHDR': w, h = struct.unpack('>II', d[i + 8:i + 16])
        if t == b'IDAT': idat += d[i + 8:i + 8 + n]
        i += 12 + n
    raw = zlib.decompress(idat); st = w * 3 + 1
    assert all(raw[y * st] == 0 for y in range(h)), 'PNG filter types other than 0'
    return w, h, [raw[y * st + 1:(y + 1) * st] for y in range(h)]

def bmp(p):
    d = open(p, 'rb').read()
    off, = struct.unpack_from('<I', d, 10); w, h = struct.unpack_from('<ii', d, 18)
    st = (w * 3 + 3) & ~3
    st3, out = w * 3, []
    for y in range(h):
        r = d[off + (h - 1 - y) * st: off + (h - 1 - y) * st + st3]
        q = bytearray(st3)                      # (B, G, R a pixel -> R, G, B)
        q[0::3], q[1::3], q[2::3] = r[2::3], r[1::3], r[0::3]
        out.append(bytes(q))
    return w, h, out

def load(p): return png(p) if p.lower().endswith('.png') else bmp(p)

def lut_differs(a, b):
    """Two gamma table dumps (gfxview -L, rerast --lut) -> the entries where they differ."""
    la, lb = (struct.unpack('<4096I', open(p, 'rb').read()) for p in (a, b))
    return [v for v in range(4096) if la[v] != lb[v]]

def compare(a, b):
    """Two images' files -> (how many pixels differ, how many there are, the first that does:
    (x, y, a's colour, b's) or None)."""
    (wa, ha, A), (wb, hb, B) = load(a), load(b)
    assert (wa, ha) == (wb, hb), 'sizes differ'
    n = 0; first = None
    for y in range(ha):
        if A[y] != B[y]:
            for x in range(wa):
                if A[y][3 * x:3 * x + 3] != B[y][3 * x:3 * x + 3]:
                    n += 1
                    if first is None: first = (x, y, tuple(A[y][3 * x:3 * x + 3]), tuple(B[y][3 * x:3 * x + 3]))
    return n, wa * ha, first

def report(n, of, first):
    """compare()'s result in words."""
    return 'pixels: %d of %d differ%s' % (n, of, (' (first x=%d y=%d %s vs %s)' % first) if first else '')

if __name__ == '__main__':
    args = sys.argv[1:]; bad = 0
    if '--lut' in args:
        i = args.index('--lut'); diff = lut_differs(args[i + 1], args[i + 2]); del args[i:i + 3]
        print('gamma table: %d of 4096 entries differ%s' % (len(diff), (' (first %s)' % diff[:5]) if diff else ''))
        bad += bool(diff)
    res = compare(args[0], args[1])
    print(report(*res))
    sys.exit(1 if (bad or res[0]) else 0)
