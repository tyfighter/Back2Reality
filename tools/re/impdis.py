# impdis.py FILE.gef|FILE.rast [...] -- the "imp ucode" (passthrough 0x8000-0x807F) at every fill
# (a write to 0x4194), each distinct state once, with the 0x8040 table disassembled.
#
# The table is 64 words of two 16-bit entries each, high half first.  An entry is stored
# inverted; inverted, its fields read (GUESS: fitted to the 'white' / 'black' fast clears, the
# PROM's and the X server's fills and GL's clears, see docs/re-raster.md):
#   bit 15      the last entry (the raw entry has bit 15 clear)
#   bits 14:12  an operation (3 = a colour write: the raw kinds 0xC, and 4 when last)
#   bits 11:3   the address: block x (words a pixel) + word, the block 80 pixels from the fill's
#               x0 and the word a 16-bit word within the pixel (CONFIRMED 2026-12-07 from ge.u's
#               builder, sub_FFE86620); the words a pixel 16, 32 or 64 for small, medium or large
#               pixels, by 0x8001 bits 6:5 (0, 1, 2), so with small pixels bits 11:7 the block and
#               6:3 the word (16 words: 256 bits, an image engine's 256K x 16 DRAM holding
#               1280 x 1024 / 80 pixels: a GUESS from the arithmetic)
#   bits 2:0    a sub-field: GL's three colour words take 0 / 1 / 2, the PROM's 0 / 2 / 4, white's
#               0 / 0 / 0 (unknown: a source register, a shift?)
# Printed as op.block:word.sub, '|' after the last entry, block and word by the state's 0x8001
# (other programs than fills use bits 11:7 otherwise: docs/re-raster.md).  A .rast of getest -c's
# cuts (rerast --pt's "cut N" lines) tells its stages apart: each state's line says after which cut
# it was first seen ("after cut N"; none: before the first).
import sys, os, struct
sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
from common import exe

def dis(h, d=0):
    i = ~h & 0xffff
    a = (i >> 3) & 0x1ff
    return '%d.%d:%d.%d%s' % ((i >> 12) & 7, a >> (4 + d), a & ((16 << d) - 1), i & 7, '|' if i >> 15 else '')

def table(pt):
    out = []
    for k in range(0x8040, 0x8080):
        v = pt.get(k, 0)
        out += [v >> 16, v & 0xffff]
    while out and out[-1] == 0: out.pop()
    return out

def words_gef(path):
    for line in open(path, encoding='latin-1'):
        f = line.split()
        if len(f) >= 2 and f[0] != '#':
            yield int(f[0], 16), int(f[1], 16)

def words_rast(path):
    # every passthrough write, from build/rerast.exe --pt (the raster model decodes the stream)
    import subprocess, tempfile
    with tempfile.TemporaryDirectory() as d:
        out = subprocess.run([exe('rerast'), path, os.path.join(d, 'x.png'), '--pt'],
                             capture_output=True, text=True, check=True).stdout
    for line in out.splitlines():
        f = line.split()
        if f and f[0] == 'pt': yield 0x7f, int(f[1], 16) << 32 | int(f[2], 16)
        elif f and f[0] == 'cut': yield 0x09, int(f[1])

def main(argv):
    for path in argv:
        ws = words_gef(path) if path.endswith('.gef') else words_rast(path)
        pt, seen, stage = {}, {}, 0
        for r, w in ws:
            if r == 0x09: stage = w + 1; continue       # (after cut w)
            if r != 0x7f: continue
            a, v = (w >> 32) & 0xffff, w & 0xffffffff
            pt[a] = v
            if a == 0x4194:
                key = (v,) + tuple(pt.get(k, 0) for k in range(0x8000, 0x8040)) + tuple(table(pt))
                if key in seen: seen[key][0] += 1; continue
                seen[key] = [1, dict(pt), stage]
        print('== %s: %d fills, %d states' % (path, sum(e[0] for e in seen.values()), len(seen)))
        for key, (n, p, s) in seen.items():
            regs = ' '.join('%04x=%08x' % (k, p[k]) for k in range(0x8000, 0x8040) if p.get(k))
            print('%6d x op %x%s  %s' % (n, key[0], '  after cut %d' % (s - 1) if s else '', regs))
            t, d = table(p), min((p.get(0x8001, 0) >> 5) & 3, 2)
            for i in range(0, len(t), 16):
                print('        %02x: %s' % (i, ' '.join(dis(h, d) if h else '-' for h in t[i:i + 16])))

if __name__ == '__main__':
    main(sys.argv[1:])
