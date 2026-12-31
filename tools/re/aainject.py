# aainject.py [out_dir] -- what the GEs send the raster for smooth (antialiased) lines and points, on
# electropaint's trace (build/re/ep4.mpgtrace, lsinject.py's state): four lines (level, shallow,
# about 45 degrees, steep in ep4's object space) plainly, with linesmooth(SML_ON) and
# linesmooth(SML_SMOOTHER), and three points of size 4 with and without pntsmooth, each case on its
# own through repipe --inject, under blendfunction(BF_SA, BF_MSA) and setpattern(0).  Prints, per
# case, the coverage registers (COVGCtl 0x46, MaskSel1-4 0x47 0x4E 0x52 0x53), the passthrough
# table 0x4100-0x413F the GE loads, and per primitive the thresholds (0x09 / 0x0A) and the slopes
# of E3 (0x13: dE/dx in 24:0, dE/dy in 47:25, pixels).  docs/re-raster.md "Antialiasing" has what
# it showed (2026-11-30) and what was made of it; smoothinject.py is the check.  Nothing here is
# checked against hardware: there is no hardware output of a smooth line to check against.
# The commands: u.hi 59 linesmooth (SGI's cp_linesmooth; 0 off, 1 SML_ON, 2 SML_SMOOTHER), u.hi 5A
# pntsmooth, u.lo A9 / AA the line width / point size (floats), u.hi 41 blendfunction, u.hi 7A
# setpattern, u.lo 01 / 02 bgnpoint / bgnline, u.lo 1E c4f, u.lo 0A v2f, u.lo 08 end.
import os, sys, struct
sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
import inject, inproc
from common import sx

TRACE = os.path.join(inject.ROOT, 'build', 're', 'ep4.mpgtrace')
f2b = inject.f2b
SEGS = [((-0.6, 0.5), (0.4, 0.5)), ((-0.6, 0.2), (0.4, 0.45)), ((-0.6, -0.1), (-0.1, 0.4)), ((0.2, -0.5), (0.3, 0.3))]
PTS = [(-0.5, -0.4), (-0.3, -0.4), (-0.1, -0.4)]
COLOUR = '01e %08x %08x %08x %08x' % (f2b(1.0), f2b(1.0), f2b(0.2), f2b(1.0))
CASES = [('lines0', 'line', 0), ('lines1', 'line', 1), ('lines2', 'line', 2), ('points0', 'point', 0),
         ('points1', 'point', 1)]

def script(kind, smooth):
    L = ['17a 0', '141 00000004 00000005']
    if kind == 'line':
        L += ['159 %08x' % smooth, '0a9 %08x' % f2b(1.0)]
        for a, b in SEGS:
            L += ['002 1', COLOUR, '00a %08x %08x' % (f2b(a[0]), f2b(a[1])), COLOUR, '00a %08x %08x' % (f2b(b[0]), f2b(b[1])), '008 1']
        L += ['159 0']
    else:
        L += ['15a %08x' % smooth, '0aa %08x' % f2b(4.0)]
        for p in PTS:
            L += ['001 1', COLOUR, '00a %08x %08x' % (f2b(p[0]), f2b(p[1])), '008 1']
        L += ['15a 0', '0aa %08x' % f2b(1.0)]
    return L

def table(rast):
    """The passthrough writes to 0x4100-0x413F in a repipe .rast (GEF stores: {address, value}; a
    passthrough is the fst.d pair, the value at the register's address and the raster address at +4)."""
    d = open(rast, 'rb').read()
    recs = list(struct.iter_unpack('<II', d[:len(d) // 8 * 8]))
    loads = []
    for i in range(len(recs) - 1):
        a, v = recs[i]
        ga = a & 0x0fffffff
        if (ga >> 3) & 0x7f == 0x7f and not ga & 4 and (recs[i + 1][0] & 0x0fffffff) == ga + 4:
            reg = recs[i + 1][1] & 0xffff
            if 0x4100 <= reg < 0x4140:
                if reg == 0x4100: loads.append({})
                if loads: loads[-1][reg] = v
    return loads

def main(out):
    os.makedirs(out, exist_ok=True)
    for name, kind, smooth in CASES:
        sp, rast, png = (os.path.join(out, name + e) for e in ('.txt', '.rast', '.png'))
        open(sp, 'w').write('\n'.join(script(kind, smooth)) + '\n')
        inproc.run(['repipe', TRACE, '-', '--inject', '500', sp, '--rast', rast, '--prim', '1']).check()
        r = inproc.run(['rerast', rast, png], env=dict(os.environ, RERAST_REGLOG='1')).check()
        modes, prims, cur = [], [], {}
        for line in r.stderr.splitlines():
            t = line.split()
            if len(t) != 3 or t[0] != 'r': continue
            reg, w = int(t[1], 16), int(t[2], 16)
            if reg in (0x46, 0x47, 0x4e, 0x52, 0x53):
                modes.append('%02x=%x' % (reg, w & 0xffffffff))
            elif reg in (0x01, 0x02):
                prims.append(cur); cur = {}
            else:
                cur[reg] = w
        print('== %s: %s' % (name, ' '.join(modes) or 'no coverage registers'))
        for k, ld in enumerate(table(rast)):
            nz = [(reg, ld[reg]) for reg in sorted(ld) if ld[reg]]
            print('   table load %d: %s' % (k, ' '.join('%04x=%08x' % x for x in nz) if nz else 'all 0'))
        for p in prims:
            e3 = p.get(0x13, 0)
            print('   thresholds %012x %012x  E3 dE/dx %+.3f dE/dy %+.3f' % (
                p.get(0x09, 0), p.get(0x0a, 0), sx(e3, 25) / 0x80000, sx(e3 >> 25, 23) / 0x80000))

if __name__ == '__main__':
    main(sys.argv[1] if len(sys.argv) > 1 else os.path.join(inject.ROOT, 'build', 'run', 'aainject'))
