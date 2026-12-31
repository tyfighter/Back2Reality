"""
ecoffsym.py - external symbols of a MIPS ECOFF executable (an IRIX 5.3 kernel, sash, ide...)

    python tools/ecoffsym.py FILE                 every external symbol, sorted by address
    python tools/ecoffsym.py FILE ADDR [ADDR...]  the symbol + offset each address falls in
    python tools/ecoffsym.py FILE =NAME           the address of a symbol

The symbolic header (HDRR, magic 0x7009) sits at the file header's f_symptr.  External symbols
(EXTR, 16 bytes: flags/ifd, then a SYMR: iss, value, st:6 sc:5 reserved:1 index:20) have their
names in the external string table.  Only global, static and procedure symbols with a non-zero
value are kept.
"""
import bisect
import struct
import sys


def load(path):
    d = open(path, 'rb').read()
    magic, nscns, ts, symptr, nsyms, opthdr, flags = struct.unpack('>HHiiiHH', d[:20])
    h = struct.unpack('>hh23i', d[symptr:symptr + 96])
    assert h[0] == 0x7009, 'no ECOFF symbolic header'
    iss_ext_off = h[18]                  # cbSsExtOffset
    iext_max, ext_off = h[23], h[24]     # iextMax, cbExtOffset
    syms = []
    for i in range(iext_max):
        e = ext_off + 16 * i
        iss, value, bits = struct.unpack('>iII', d[e + 4:e + 16])
        st = bits >> 26
        if st not in (1, 2, 6, 14) or value == 0:     # global, static, proc, staticproc
            continue
        n = d.index(b'\0', iss_ext_off + iss)
        syms.append((value, d[iss_ext_off + iss:n].decode('latin-1')))
    syms.sort()
    return syms


def find(syms, addr):
    i = bisect.bisect_right([v for v, _ in syms], addr) - 1
    if i < 0:
        return '?'
    v, n = syms[i]
    return '%s+0x%x' % (n, addr - v)


def main(argv):
    syms = load(argv[0])
    if len(argv) == 1:
        for v, n in syms:
            print('%08x %s' % (v, n))
        return
    for a in argv[1:]:
        if a.startswith('='):
            print(' '.join('%08x' % v for v, n in syms if n == a[1:]) or 'not found')
        else:
            print('%s  %s' % (a, find(syms, int(a, 16))))


if __name__ == '__main__':
    main(sys.argv[1:])
