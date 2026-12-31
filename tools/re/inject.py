# inject.py -- run triangles of known geometry and colour through the reference model from a GL
# trace's state, and pair what the GEs computed with what the raster model decodes.  The common
# part of polyinject.py, shadeinject.py and zinject.py (and of the next decoding experiment).
#
# repipe.exe --inject replays the trace up to its K-th polygon (u.lo 04 = 1: the window is up by
# then), then feeds the CP the commands of a script - per triangle: "mark", optionally
# shademodel(GOURAUD) (u.lo 94 = 1), bgnpolygon (04), per vertex an optional c4f (1E) and a v2f
# (0A) or v3f (0F), endpolygon (08) - and prints each XY_Poly with the raster registers written since the
# mark and the drawing GE's vertex table (GEF RAM 0x3880 + 0x80 k: words 8 / 9 the window x / y
# plus 11484 / 11560, words 24-27 the colour x 4095).  rerast.exe --polys decodes the same stream
# (the .rast of what the script made): each XY_Poly's triangle, scan senses (sg, c) and colour
# planes.
#
# model() is the injected checks' run of the model (steninject.py, blendinject.py, lopinject.py,
# patinject.py, lsinject.py, smoothinject.py), kept while nothing it depends on changes, and kept()
# what such a check made of its runs.  Both programs run in this process (inproc.py).
import ast, os, sys, tempfile, hashlib, json, threading
sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
import inproc, mpgtrace
from common import ROOT, f2b, b2f, sha_file  # (the injectors use inject's names)

RE = os.path.dirname(os.path.abspath(__file__))
REPIPE_SOURCES = os.path.join(RE, 'repipe')
fresh = False                                   # (regress.py --fresh: nothing kept counts)

_lock, _keys = threading.Lock(), {}

def _sha(path):
    """A file's SHA-256, once a process (a script's runs share its trace)."""
    with _lock:
        if path not in _keys: _keys[path] = sha_file(path)
        return _keys[path]

def model_key():
    """What the model's runs depend on besides their inputs: repipe.exe's and rerast.exe's sources,
    tools/re/repipe (build.ps1), as regress.py's pipe_key has the replay's."""
    with _lock:
        if None not in _keys:
            h = hashlib.sha256()
            for f in sorted(os.listdir(REPIPE_SOURCES)):
                h.update(f.encode() + b'\0' + open(os.path.join(REPIPE_SOURCES, f), 'rb').read())
            _keys[None] = h.hexdigest()
        return _keys[None]

_found = {}                                     # commands()'s: (trace, the numbers) -> the commands
_finding = threading.Lock()

def commands(trace, *ks):
    """The trace's FIFO commands numbered ks (mpgtrace.fifo_commands), as lines of a script, once a
    process (two checks use the same ones, and finding them takes seconds)."""
    with _finding:
        if (trace, ks) not in _found:
            c = mpgtrace.fifo_commands(trace)
            _found[trace, ks] = ['%03x %s' % (c[k][0], ' '.join('%x' % w for w in c[k][1])) for k in ks]
        return list(_found[trace, ks])

def model(out, name, trace, script, at, sel=(), whole=True, draw=True, fb=True, rerast=(), reglog=None):
    """The model's run of an injection, its files in out: repipe TRACE - --inject AT NAME.txt --rast
    NAME.rast SEL [--whole] (script: the commands, a line each), then (draw) rerast NAME.rast NAME.png
    [NAME.fb] RERAST, with RERAST_REGLOG when reglog is given (RERAST_REGLOG_ONLY=reglog unless it is
    'all').  Returns (repipe's output, rerast's, rerast's stderr: the register log).

    Kept: NAME.key holds the run's key (the model's sources, the trace's SHA-256, the script and
    these arguments) and its outputs, and a run with the same key is answered from it and the files
    already in out (2026-12-02: regress.py's injected checks replayed ep4's or bt1's first part about
    85 times a run, 2.8 s each, with nothing changed).  The key goes first, so a run cut short isn't
    kept."""
    sp, rast, png, fbp, kp = (os.path.join(out, name + e) for e in ('.txt', '.rast', '.png', '.fb', '.key'))
    args = [list(sel), whole, draw, fb, list(rerast), reglog]
    key = hashlib.sha256('\0'.join([model_key(), _sha(trace), json.dumps(args), '\n'.join(script)]).encode()).hexdigest()
    files = [sp, rast] + ([png] + ([fbp] if fb else []) if draw else [])
    try:
        k = json.load(open(kp))
        if k['key'] == key and all(os.path.exists(p) for p in files) and not fresh:
            return k['repipe'], k['rerast'], k['err']
    except (OSError, ValueError, KeyError): pass
    if os.path.exists(kp): os.remove(kp)
    open(sp, 'w').write(chr(10).join(script) + chr(10))
    rp = inproc.run(['repipe', trace, '-', '--inject', at, sp, '--rast', rast] + list(sel) + (['--whole'] if whole else []),
                    env={}).check().stdout
    ro = err = ''
    if draw:
        env = {}
        if reglog:
            env['RERAST_REGLOG'] = '1'
            if reglog != 'all': env['RERAST_REGLOG_ONLY'] = reglog
        r = inproc.run(['rerast', rast, png] + ([fbp] if fb else []) + list(rerast), env=env).check()
        ro, err = r.stdout, r.stderr
    json.dump({'key': key, 'repipe': rp, 'rerast': ro, 'err': err}, open(kp, 'w'))
    return rp, ro, err

_parsing, _imports = threading.Lock(), {}

def _scripts(name, seen):
    """A script of this folder and those of it that it imports, theirs too: their paths, into seen."""
    path = os.path.join(RE, name + '.py')
    if path in seen or not os.path.exists(path): return seen
    seen.add(path)
    with _parsing:                              # (each script parsed once a process)
        if path not in _imports:
            _imports[path] = [m for node in ast.walk(ast.parse(open(path, encoding='utf-8').read()))
                              for m in ([a.name for a in node.names] if isinstance(node, ast.Import) else
                                        [node.module] if isinstance(node, ast.ImportFrom) else [])]
    for m in _imports[path]: _scripts(m, seen)
    return seen

def kept(out, name, check):
    """check(out), the verdict of the script NAME.py on its runs of the model -> (whether it passed,
    its report's lines), kept in out/verdict.json while the model, the script and those it imports,
    the traces and the runs' files are the same: all it depends on (2026-12-10: the six scripts'
    took regress.py 15 s of Python a run, the only thing in one process that can't go at once)."""
    h = hashlib.sha256(model_key().encode())
    for p in sorted(_scripts(name, set())): h.update(open(p, 'rb').read())
    for t in ('ep4', 'bt1', 'bt2'):
        t = os.path.join(ROOT, 'build', 're', t + '.mpgtrace')
        h.update((_sha(t) if os.path.exists(t) else '-').encode())
    def files():                                # (the runs', model()'s)
        runs = sorted(f[:-4] for f in os.listdir(out) if f.endswith('.key')) if os.path.isdir(out) else []
        there = [p for p in (os.path.join(out, r + x) for r in runs for x in ('.key', '.rast', '.png', '.fb')) if os.path.exists(p)]
        return [[os.path.basename(p), os.path.getsize(p), os.stat(p).st_mtime_ns] for p in there]
    path, key = os.path.join(out, 'verdict.json'), h.hexdigest()
    try:
        v = json.load(open(path))
        if not fresh and v['key'] == key and v['files'] == files(): return v['ok'], v['lines']
    except (OSError, ValueError, KeyError): pass
    ok, lines = check(out)
    json.dump({'key': key, 'ok': ok, 'lines': lines, 'files': files()}, open(path, 'w'))
    return ok, lines

def triangles(trace, tris, at=500, smooth=False, prim=1):
    """tris: [[((x, y) or (x, y, z), (r, g, b[, a]) or None) x 3], ...] in the program's object space; at
    counts the trace's polygons begun by u.lo 04 = prim (repipe --prim).  Returns, per
    triangle, a list of its XY_Polys: {'word', 'ge', 'regs': {reg: word}, 'vtx': [[32 floats] x 3],
    'decode': None or {'tri': [(x, y) x 3], 'sg', 'c', 'planes': [(start x 4, dx, dy) x 3]}}."""
    with tempfile.TemporaryDirectory() as d:
        script, rast = os.path.join(d, 'script.txt'), os.path.join(d, 'inj.rast')
        with open(script, 'w') as f:
            for t in tris:
                f.write('mark\n')
                if smooth: f.write('094 1\n')
                f.write('004 1\n')
                for p, c in t:
                    if c is not None: f.write('01e %08x %08x %08x %08x\n' % tuple(f2b(v) for v in (tuple(c) + (1.0,))[:4]))
                    if len(p) == 3: f.write('00f %08x %08x %08x\n' % tuple(f2b(v) for v in p))   # v3f
                    else: f.write('00a %08x %08x\n' % tuple(f2b(v) for v in p))                  # v2f
                f.write('008 1\n')
        out = inproc.run(['repipe', trace, '-', '--inject', at, script, '--rast', rast, '--prim', prim], env={}).check().stdout
        dec = inproc.run(['rerast', rast, os.path.join(d, 'x.png'), '--polys'], env={}).check().stdout
    decodes = []
    for line in dec.splitlines():
        t = line.split()
        if not t or t[0] != 'poly': continue
        if t[2] == 'none': decodes.append((int(t[1], 16), None)); continue
        v = [float(x) for x in t[3:9]]
        p = [int(x) for x in t[14:23]]
        decodes.append((int(t[1], 16), {'tri': [(v[0], v[1]), (v[2], v[3]), (v[4], v[5])],
                                        'sg': int(t[10]), 'c': int(t[12]),
                                        'planes': [tuple(p[3 * k:3 * k + 3]) for k in range(3)]}))
    res = []; cur = None; k = 0
    for line in out.splitlines():
        t = line.split()
        if not t: continue
        if t[0] == 'mark': cur = []; res.append(cur)
        elif t[0] == 'poly':
            word = int(t[2], 16)
            dw, d = decodes[k]; k += 1
            if dw != word: raise RuntimeError('XY_Poly %012x decoded as %012x' % (word, dw))
            cur.append({'word': word, 'ge': int(t[1]), 'regs': {}, 'vtx': [], 'decode': d})
        elif t[0] == 'reg': cur[-1]['regs'][int(t[1], 16)] = int(t[2], 16)
        elif t[0] == 'vtx': cur[-1]['vtx'].append([b2f(int(x, 16)) for x in t[2:]])
    return res

def match(tri, vt, tol=1e-3):
    """The vertex-table points in the decoded triangle's order, moved by the one translation that
    puts them on it, and that translation; None when no order fits."""
    for perm in ((0, 1, 2), (0, 2, 1), (1, 0, 2), (1, 2, 0), (2, 0, 1), (2, 1, 0)):
        d = [(tri[k][0] - vt[perm[k]][0], tri[k][1] - vt[perm[k]][1]) for k in range(3)]
        if max(abs(d[k][0] - d[0][0]) + abs(d[k][1] - d[0][1]) for k in range(3)) < tol:
            return [(vt[p][0] + d[0][0], vt[p][1] + d[0][1]) + tuple(vt[p][2:]) for p in perm], d[0]
    return None
