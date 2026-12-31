# gpcuts.py: which GLperf test each cut of a live run's trace belongs to (docs/re-tests.md
# "Checking"), for tools/gltest/check.py's lines past ogl's and igl's.
#
#   python tools/gltest/gpcuts.py RES TRACE [--first K] [--scripts prim,light,frag,tex,pix,misc]
#
# RES is the run's res/ (gp_NAME.txt, each script's output), TRACE its -g trace; K the first GLperf
# cut (default 100: ogl's 47 and igl's 53 come first).  One line a cut: the cut, the script, the
# test's number in its script, the cut's role and, for a test's last cut, its test type and the
# properties that changed from the test before (GLperf prints all of them when the type changes),
# with the GL error GLperf reported after it.  A summary line ends each script.
#
# GLperf 3.1.2 (C:\src\glperf, Test.c) calls glFinish: in Test__ClearBuffers, before an Immediate,
# CallList or CompileExecute run (role "clear"); after the timed run ("draw"; a Compile run has only
# this one, a DestroyList run two); in TexImage__Initialize, once an object for the texture objects'
# source (TexObj: "tri"); and in tkCloseWindow, when a test needs another visual ("close", before
# its first) and at the script's end (yyclose).  Suite__Run runs the tests grouped by class, and
# gp_NAME.txt prints them in the order run.  Each script is a process with a GL context of its own,
# which venice starts with p.hi 13: its first cut is the first after the next p.hi 13 (a new visual
# makes one too), so a script whose count drifts can't move the next one's.  check.py's labels come
# from ogl's and igl's T lines; GLperf prints none.
import os, re, sys, bisect

sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
import check

SKIP = {'GLperf Script File Name', 'Print Mode Delta', 'Print Mode Delta from Default State',
        'Print Mode Microseconds', 'Print Mode Pixels Per Second', 'GLperf Version', 'Month', 'Day',
        'Year', 'Host', 'Operating System', 'Operating System Version', 'Host Vendor', 'Host Model',
        'Host CPU', 'Host CPU Count', 'Host Memory Size', 'Host Primary Cache Size',
        'Host Secondary Cache Size', 'Window System', 'Driver Version', 'OpenGL Vendor',
        'OpenGL Version', 'OpenGL Renderer', 'OpenGL Extensions', 'Test Type'}

def tests(path):
    """gp_NAME.txt -> each test's result line and printed properties, in the order run"""
    out, cur = [], None
    for line in open(path, encoding='utf-8', errors='replace'):
        m = re.match(r'^\s*([\d.]+)\s+(\S.*per second.*)$', line)
        if m:
            cur = {'rate': m.group(1), 'what': m.group(2).strip(), 'props': {}}
            out.append(cur)
        elif line.startswith('WARNING') and cur is not None:
            cur['warn'] = line.strip()          # (CheckForError: after the test's own lines)
        else:
            m = re.match(r'^    (\S.*?)\s{2,}(\S.*)$', line.rstrip('\n'))
            if m and cur is not None: cur['props'][m.group(1)] = m.group(2).strip()
    return out

def roles(state, first, newvis):
    """the glFinishes of one test, in order"""
    r = ['close'] if newvis and not first else []
    if state.get('Source of Texture Image') == 'TexObj' and state.get('Test Type') == 'TexImageTest':
        r += ['tri'] * int(state.get('Number of Objects', '1'))
    mode = state.get('Execute Mode', 'Immediate')
    if mode in ('Immediate', 'CallList', 'CompileExecute'): r.append('clear')
    if mode == 'DestroyList': r.append('compiled')
    return r + ['draw']

def main(argv):
    opt = lambda k, d=None: argv[argv.index(k) + 1] if k in argv else d
    rest = [a for i, a in enumerate(argv) if not a.startswith('--') and not (i and argv[i - 1].startswith('--'))]
    if len(rest) != 2: sys.exit('usage: gpcuts.py RES TRACE [--first K] [--scripts prim,light,...]')
    res, trace = rest
    first = int(opt('--first', '100'))
    fin = check.finishes(trace, '0x172')
    out = check.inproc.run(['tracescan', trace, '--tag', '313', '--words', '1']).check().stdout
    starts = [bisect.bisect_left(fin, int(l.split()[0])) for l in out.splitlines() if 'p.hi' in l]
    print('# %d cuts; GLperf from %d; contexts start before cuts %s' % (len(fin), first, starts))
    k = last = first - 1
    for s in opt('--scripts', 'prim,light,frag,tex,pix,misc').split(','):
        p = os.path.join(res, 'gp_%s.txt' % s)
        if not os.path.exists(p):
            print('# %s: no output' % s)
            continue
        nxt = [x for x in starts if x > last]
        k = last = nxt[0] if nxt else k + 1
        k0, state, vis = k, {}, None
        ts = tests(p)
        for i, t in enumerate(ts):
            prev = dict(state)
            state.update(t['props'])
            v = (state.get('Visual ID'), state.get('RGBA'))
            chg = ' '.join('%s=%s' % kv for kv in t['props'].items() if kv[0] not in SKIP and prev.get(kv[0]) != kv[1])
            for r in roles(state, i == 0, v != vis):
                if r == 'draw':
                    print('%4d %-5s %3d %-8s %-18s %s%s' % (k, s, i, r, state.get('Test Type', '?'), chg if i else '',
                          '  [%s]' % t['warn'] if 'warn' in t else ''))
                else:
                    print('%4d %-5s %3d %s' % (k, s, i, r))
                k += 1
            vis = v
        print('%4d %-5s     close (yyclose)' % (k, s))
        k += 1
        print('# %s: %d tests, cuts %d-%d' % (s, len(ts), k0, k - 1))
    print('# labelled up to cut %d; the trace has %d' % (k - 1, len(fin)))

if __name__ == '__main__':
    main(sys.argv[1:])
