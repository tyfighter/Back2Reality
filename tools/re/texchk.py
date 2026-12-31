"""texchk.py [TRACE ...]: MPG traces through the checking replay (build.ps1 -Check:
build/getest_chk.exe), each with venice HLE and with venice JIT: no graphics card, no window.

It says for each whether a draw got a texture that isn't what texture memory has, or a decode went
over one that a draw still needs (gfx/test/texchk.c, docs/re-raster.md "Which textures stay
decoded"), or a kept decode of the plane table was stale (td_check).  Without TRACE: every trace
of tools/re/corpus.txt in build/re, and the larger ones under build/gltest/live, build/vof/live and
build/ip17/shad that are there.  --hle or --jit: one way only; --jobs N: so many at once (4).
Exit 1 if any had an error."""
import argparse, glob, os, re, subprocess, sys
from concurrent.futures import ThreadPoolExecutor

ROOT = os.path.dirname(os.path.dirname(os.path.dirname(os.path.abspath(__file__))))
EXE = os.path.join(ROOT, 'build', 'getest_chk.exe')

def traces():
    got = []
    for line in open(os.path.join(ROOT, 'tools', 're', 'corpus.txt'), encoding='utf-8'):
        w = line.split('#')[0].split()
        if len(w) >= 2: got.append(os.path.join(ROOT, 'build', 're', w[1]))
    for d in ('gltest/live/*', 'vof/live/*', 'ip17/shad'): got += glob.glob(os.path.join(ROOT, 'build', *d.split('/'), '*.mpgtrace'))
    return sorted({os.path.normpath(p) for p in got if os.path.exists(p) and os.path.getsize(p) > 10000}, key=os.path.getsize, reverse=True)

def one(job):
    trace, hle = job
    env = {k: v for k, v in os.environ.items() if not k.startswith('GETEST_')}
    env['GETEST_NOLOG'] = '1'
    if hle: env['GETEST_HLE'] = '1'
    r = subprocess.run([EXE, '-t', trace, 'NUL'], env=env, capture_output=True, text=True, errors='replace', cwd=ROOT)
    lines = (r.stdout + r.stderr).splitlines()
    bad = [l for l in lines if 'texchk: ERROR' in l or 'kept decode is stale' in l]
    last = [l for l in lines if l.startswith('texchk: errors')]
    if r.returncode: bad.append('exit %x' % (r.returncode & 0xffffffff))
    return trace, hle, bad, last[-1][len('texchk: '):] if last else 'no textured draw'

if __name__ == '__main__':
    ap = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    ap.add_argument('trace', nargs='*'); ap.add_argument('--hle', action='store_true'); ap.add_argument('--jit', action='store_true')
    ap.add_argument('--jobs', type=int, default=4)
    a = ap.parse_args()
    if not os.path.exists(EXE): sys.exit('no %s: build.ps1 -Check makes it' % EXE)
    ways = [True] if a.hle and not a.jit else [False] if a.jit and not a.hle else [True, False]
    failed = 0
    with ThreadPoolExecutor(a.jobs) as ex:
        for trace, hle, bad, last in ex.map(one, [(t, w) for t in (a.trace or traces()) for w in ways]):
            failed += bool(bad)
            print('%-4s %s %-24s %s' % ('BAD' if bad else 'ok', 'HLE' if hle else 'JIT', os.path.basename(trace), bad[0] if bad else last), flush=True)
    print('%d with errors' % failed if failed else 'all good')
    sys.exit(1 if failed else 0)
