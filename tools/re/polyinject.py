# polyinject.py trace [n] [seed] [--at k] -- check the raster model's XY_Poly decoding on
# triangles of known geometry: n random flat triangles (object-space x, y in [-0.15, 0.15]) fed
# through the CP and GEs from an IRIS GL trace's state at its k-th polygon (default 500), through
# inject.py; the triangle the raster model decodes from the registers (rerast --polys) against
# ge.u's own vertex table (window coordinates plus a bias).  Triangles facing away are culled and
# write nothing.
#
# The decoded triangles must equal the true ones up to one translation for all of them: the
# window's place on the screen.
import sys, os, random
sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
import inject

if __name__ == '__main__':
    args = sys.argv[1:]
    at = 500
    if '--at' in args:
        i = args.index('--at'); at = int(args[i + 1]); args = args[:i] + args[i + 2:]
    n = int(args[1]) if len(args) > 1 else 50
    random.seed(int(args[2]) if len(args) > 2 else 1)
    tris = [[((random.uniform(-0.15, 0.15), random.uniform(-0.15, 0.15)), None) for _ in range(3)] for _ in range(n)]
    found = ok = 0; offs = []
    for polys in inject.triangles(args[0], tris, at):
        for p in polys:
            found += 1
            vt = [(v[8], v[9]) for v in p['vtx']]
            if p['decode'] is None:
                print('  no triangle for', ['(%.3f,%.3f)' % v for v in vt]); continue
            m = inject.match(p['decode']['tri'], vt, 1e-6)
            if m is None:
                print('  mismatch', ['(%.3f,%.3f)' % v for v in vt], ['(%.3f,%.3f)' % v for v in p['decode']['tri']]); continue
            ok += 1; offs.append(m[1])
    same = offs and all(abs(o[0] - offs[0][0]) < 1e-6 and abs(o[1] - offs[0][1]) < 1e-6 for o in offs)
    print('%d XY_Poly from %d triangles: %d decoded exactly in shape; %s'
          % (found, n, ok, 'all at the same offset (the window): %.4f, %.4f' % offs[0] if same else
             'offsets differ: x %.4f .. %.4f' % (min(o[0] for o in offs), max(o[0] for o in offs)) if offs else 'none'))
