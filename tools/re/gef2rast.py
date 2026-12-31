# gef2rast.py in.gef out.rast [-v] -- an SGI Triangle Bus test stream (the RE diagnostics'
# /usr/diags/RE/data/rm4/tbus_archive/*/*.gef) as a raster stream file for rerast and
# gfxview.exe.
#
# A .gef file is text: one Triangle Bus word per line, "RR WWWWWWWWWWWW" (register and 48-bit
# word, hex), and comment lines starting with '#'.  The comments mark where the test's CRCs are
# taken ("# start CRC", "# extract CRC", "# end CRC") and give the expected CRC of each internal
# bus after it ("# pgcrc_0_0 ...", tacrc, tdcrc, ibcrc: per RM, per unit).  Those are printed
# with -v; nothing here checks them yet.
#
# Each word becomes two 8-byte records: (0x0E000000 | register, bits 31:0), then (0, bits 47:32).
import sys, struct

def convert(src, dst, verbose=False):
    out = bytearray(); n = 0; regs = {}
    for line in open(src, encoding='latin-1'):
        line = line.strip()
        if not line: continue
        if line.startswith('#'):
            if verbose: print(line)
            continue
        r, w = line.split()[:2]
        r = int(r, 16); w = int(w, 16)
        out += struct.pack('<IIII', 0x0e000000 | r, w & 0xffffffff, 0, (w >> 32) & 0xffff)
        n += 1; regs[r] = regs.get(r, 0) + 1
    open(dst, 'wb').write(out)
    return n, regs

if __name__ == '__main__':
    args = [a for a in sys.argv[1:] if a != '-v']
    n, regs = convert(args[0], args[1], '-v' in sys.argv)
    print('%d words, %d registers' % (n, len(regs)))
