# idbx.py <dist dir> <product> <outdir> <regex>
# Extract files from an IRIX inst image (product.idb + product.sw) whose idb line matches regex.
# Record in .sw: the destination path string, then the data: a unix compress (.Z, 1F 9D)
# stream of cmpsize bytes, or `size` raw bytes when the idb line has no cmpsize.
import sys, re, os

def unlzw(d):
    # unix compress(1) decoder: 1F 9D, flags byte (maxbits | 0x80 block mode), then LZW codes
    # packed LSB-first, emitted in groups of n_bits bytes (the group padding on a width change).
    assert d[0] == 0x1f and d[1] == 0x9d
    maxbits = d[2] & 0x1f; block = d[2] & 0x80
    out = bytearray(); pos = 3 * 8; end = len(d) * 8
    n_bits = 9; tab = [bytes([i]) for i in range(256)]
    if block: tab.append(None)            # 256 = CLEAR
    prev = None; grp_start = pos
    while True:
        if len(tab) > (1 << n_bits) - 1 and n_bits < maxbits or False:
            pass
        if pos + n_bits > end: break
        byte = pos >> 3; v = int.from_bytes(d[byte:byte + 4], 'little') >> (pos & 7)
        code = v & ((1 << n_bits) - 1); pos += n_bits
        if block and code == 256:
            # skip the rest of this n_bits-byte group, reset
            used = pos - grp_start; g = n_bits * 8
            pos = grp_start + ((used + g - 1) // g) * g
            tab = tab[:257]; n_bits = 9; grp_start = pos; prev = None
            continue
        if code < len(tab) and tab[code] is not None:
            ent = tab[code]
            if prev is not None: tab.append(prev + ent[:1])
        else:
            ent = prev + prev[:1]; tab.append(ent)
        out += ent; prev = ent
        if len(tab) >= (1 << n_bits) and n_bits < maxbits:
            used = pos - grp_start; g = n_bits * 8
            pos = grp_start + ((used + g - 1) // g) * g
            n_bits += 1; grp_start = pos
    return bytes(out)

dist, prod, outdir, rx = sys.argv[1:5]
rx = re.compile(rx)
sw = {}
for line in open(os.path.join(dist, prod + '.idb'), encoding='latin-1'):
    f = line.split()
    if len(f) < 7 or f[0] != 'f' or not rx.search(line): continue
    dst = f[4]
    subsys = next(x for x in f[6:] if re.match(r'\w+\.(sw|man)\d*\.\w', x))   # (e.g. eoe1.sw.unix)
    swname = subsys.split('.')[0] + '.' + subsys.split('.')[1]
    if swname not in sw: sw[swname] = open(os.path.join(dist, swname), 'rb').read()
    data = sw[swname]
    m = re.search(r'cmpsize\((\d+)\)', line); size = int(re.search(r' size\((\d+)\)', line).group(1))
    i = data.find(dst.encode())
    if m:      # (the path can also occur in another file's data - a list of files - so take the
               # occurrence the compress stream follows)
        while i >= 0 and data[i + len(dst):i + len(dst) + 2] != b'\x1f\x9d':
            i = data.find(dst.encode(), i + 1)
    if i < 0: print('MISSING', dst); continue
    j = i + len(dst)
    if m:
        blob = unlzw(data[j:j + int(m.group(1))])
    else:
        blob = data[j:j + size]
    ok = 'ok' if len(blob) == size else 'SIZE %d != %d' % (len(blob), size)
    p = os.path.join(outdir, dst); os.makedirs(os.path.dirname(p), exist_ok=True)
    open(p, 'wb').write(blob)
    print(ok, dst, size)
