# glinject.py trace k prim "cmd" ["cmd" ...] -- feed GL's FIFO commands to the CP and GEs from a
# trace's state (repipe --inject at its k-th polygon begun by u.lo 04 = prim; a prim of the form
# tN counts the commands of tag N instead, hex: OpenGL's primitives) and print what the
# raster sees: each distinct fill's passthroughs with its plane table disassembled
# (impdis.py), the raster registers of each XY_Poly, and with -v every passthrough
# write (rerast --pt).  A cmd is a line of the injection script
# ("tag word word ...", hex; a word with '.' is a float), several separated by ';'.  For finding
# where a GL call lands: e.g. `stencil` (u.hi 4C), `sclear` (u.lo 85 = 1).
import sys, os, tempfile
sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
import impdis, inproc

def run(trace, k, prim, cmds):
    sel = ['--tag', str(int(prim[1:], 16))] if isinstance(prim, str) else ['--prim', str(prim)]
    with tempfile.TemporaryDirectory() as d:
        script, rast = os.path.join(d, 'script.txt'), os.path.join(d, 'inj.rast')
        with open(script, 'w') as f:
            for c in cmds:
                for line in c.split(';'): f.write(line.strip() + '\n')
        out = inproc.run(['repipe', trace, '-', '--inject', k, script, '--rast', rast] + sel).check().stdout
        pt = inproc.run(['rerast', rast, os.path.join(d, 'x.png'), '--pt']).check().stdout
        impdis.main([rast])
        return out, pt

if __name__ == '__main__':
    trace, k, prim = sys.argv[1], int(sys.argv[2]), sys.argv[3]
    prim = prim if prim.startswith('t') else int(prim, 0)
    verbose = '-v' in sys.argv; sys.argv = [a for a in sys.argv if a != '-v']
    out, pt = run(trace, k, prim, sys.argv[4:])
    if verbose: print(pt, end='')
    for line in out.splitlines():
        if line.startswith(('poly', 'reg')): print(line)
