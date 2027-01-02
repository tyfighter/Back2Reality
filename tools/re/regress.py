# regress.py -- run every check over the trace corpus and report pass / fail per item.
#
#   python tools/re/regress.py [NAME...] [--jobs N] [--no-r3k] [--no-inject] [--no-pipe] [--no-screen]
#                              [--no-capture] [--fresh]
#   python tools/re/regress.py --approve NAME...    accept NAME's current model screen
#
# The corpus is tools/re/corpus.txt: one line per MPG trace (in build/re), the checks to run on
# it, and the approved screen's hash.  For each trace:
#   pipe     the whole translated pipe against the reference model: repipe (tools/re/repipe: CP,
#            GEs) and getest -t (gfx/: the translators) must write identical result records.
#   screen   the raster stage: the replay's GE output stream (.rast) drawn by the reference model
#            (rerast) and by gfxview (the emulator's raster.asm, Vulkan);
#            the two images must be equal, gamma table included (imgcmp.py), and so must their
#            frame buffers, plane by plane (fbcmp.py: colour, index, colour-index flag, popup).
#            Then the model's
#            image must hash to the approved hash: a change that alters a screen fails until the
#            image (build/regress/NAME/model.png) has been looked at and approved.  Approved
#            images are kept in build/re/approved/NAME.png.
#            Then getest -r, the fast way from a trace to a stream: the model must draw the same
#            screen and planes from its stream as from the replay's.
# And, unless --no-r3k, the R3000 directed tests on both core builds and the reference model's
# check of them (what build.ps1 -Test runs, without rebuilding).  And, unless --no-inject, the
# injected checks of what no corpus program draws: steninject.py (the stencil test, from
# backtrace's trace build/re/bt1.mpgtrace, when it's there) and blendinject.py (blending, from the
# same state), then, when build/re/ep4.mpgtrace is there, lopinject.py (logic ops, IRIS GL's on
# ep4's state and OpenGL's on bt1's), patinject.py (the polygon pattern),
# lsinject.py (line stipple) and smoothinject.py (smooth lines, points and polygons: the GEs' tables
# and edges, the polygons' counts, venice HLE's), on
# the reference model, and gfxview against the model on their streams, plane by plane.  And
# hleprobe.py's injected probes (tools/re/probes/, docs/re-tests.md "Injected probes"): GL commands
# no corpus trace has, spliced into a recorded program's state, venice HLE against venice JIT, each
# against its approved result (its own traces: a probe whose trace isn't here is skipped).  And
# venice HLE's answers to gt3's host reads (build/gltest/live/gt3, when it's there) on getest's
# made-up pixels, as hlereads.py explains them, against tools/re/probes/reads_gt3.txt, and venice
# JIT's depth and stencil reads there (the GEs' packer words: ge.u's floats of the made-up depths,
# the made-up stencil).  And the X
# server's ReadDisplay (tools/re/probes/rd1.txt spliced into wm1, when build/re/wm1.mpgtrace is
# there): venice HLE's answers so, against reads_rd1.txt, and venice JIT's host reads (gfxview -S,
# under the validation layer) against the model's (rerast --snaps), read by read.  And venice HLE's
# images, text and lines, each drawn at its last word (tools/re/probes/lw1.txt, spliced into wm1, and
# lw2.txt, into ep4).
#
# And, unless --no-capture, captures (gfx/capture.asm, docs/re-renderer.md "Captures"): capcheck.py on promG's
# and click6's streams, every redraw of a capture equal to the straight run (CAPTURE_TRACES).  And
# with them other video formats' displays (vof_check): promG's stream drawn by gfxview --vof at
# 1025x768_60, 1200x900_72, 850x850_60, 800x600_60 and 640x480_60 (SGI's files,
# tools/re/venicefiles.py extract), each the 1280x1024 screen's bottom-left W x H exactly, under the
# validation layer.  And formats past 1280 x 1024, 1600x1200_60 on two RMs and 1920x1080_60 on four:
# (vof_large_check) promG's stream and one of SGI's, moved into the screen's new part (rastmove.py),
# drawn the same by both models, planes and screen, and as at 1280 x 1024; and (vof_large_replays),
# when build/re/shadow62.mpgtrace is there, shadow62 rewritten for them (rmcount.py), shad's window
# in the new part, its picture through venice JIT and venice HLE as at 1280 x 1024.
# And the pixel size in the fill programs (imp_check): SGI's one-RM multisample
# test mstri, large pixels at 640x480, drawn the same by both models, within its 640 x 480; and
# (imp_gl_check), when build/vof/live/vl3/vl3.mpgtrace is there, live run vl3's ogl window in large
# pixels, its depth in pixel words 16-17, drawn the same by both models, the depth cleared.  And
# (ms_check), when build/vof/live/vl4/vl4.mpgtrace is there, multisampling's sample masks, alpha to
# mask and to one, multisampled lines and points, and blending, a colour mask and a logic op over
# the samples, injected into vl4's ideas_ogl (16 samples): drawn the same by both models, each
# quad's samples as the masks and the operations make them, and by venice HLE as venice JIT draws
# them; and shaded shapes, no pixel covered in part in a colour that wrapped.  And (stereo_check),
# when build/ip25/run/mol1.trace is there, a stereo window's samples (IRIX
# 6.5.22's OpenGL, layout 0x45A2): two pictures, one a colour buffer, drawn the same by both models,
# and by venice HLE as venice JIT draws them.  And (rsub_check), when gt3's trace is there, reverse subtract with alpha factors in its
# ogl copypixels cell (IRIX 6.2's ge.u): drawn the same by both models, each square as GL's
# arithmetic gives it, and so by venice HLE.  And (rp_check), with vl4's trace, round multisampled
# points (u.hi 07) in its windows of 4, 8 and 16 samples: drawn the same by both models, and by
# venice HLE as venice JIT's model draws SGI's microcode's.  And (sph_check), when
# build/re/ideas1.mpgtrace is there, fast spheres (u.hi CC, D4, D3) with the library's texture in
# its window: venice HLE's depth, radius and colour words and corners the GEs' (IRIX 5.3's ge.u,
# through venice JIT), and its picture by its rule.  And (msways.py), when build/re/bt2.mpgtrace is
# there, venice HLE's multisampled drawing
# both ways gfx/vk.asm has, in passes of N samples a pixel and (gfxview -M) a fragment a pixel, the
# same but for the rounding: backtrace's frame made multisampled, 8 samples on two RM4s and 16 on
# four, with each test, blend, logic op and mask over it.  And two and four RM4s
# (rms_models_check): SGI's two-RM mstri and linesmooth and four-RM linesmooth drawn the same by
# both models at their count; and
# (rms_replay_check), when build/re/shad62.mpgtrace is there, shad62 rewritten for two and four RMs
# (rmcount.py) and replayed at that count through venice JIT and venice HLE, its frames as on one
# RM, the GEs' pixel size and tiles a line the count's.  And images that start off the screen
# (images_off_check): SGI's one- and four-RM img_x_prm_rm1, with image spans from left of it,
# drawn the same by both models, each pixel on the screen its word's; and the probes im2 and pz3 in
# windows moved off the left and the bottom edge (rmcount.py), through venice JIT and venice HLE.
# And an RM5's texture memory (rm5_check, tools/re/rm5check.py, when gt3's trace is there): texture
# probes with their places moved past an RM4's memory drawn on an RM5 as at their own places,
# through venice JIT, venice HLE and rerast, and drawn otherwise on an RM4 (venice JIT's).
# And random vertices (vertchk.py, unless --no-pipe): triangles with matrices, lights, materials and
# texgen of their own in IRIS GL's and OpenGL's states of each IRIX, whose corners' places, colours
# and texture coordinates venice HLE's shader makes as SGI's microcode does through venice JIT.
# And two RealityEngine pipes: (twin_check) a trace into one pipe and into two at once, each putting
# out the same, through venice JIT and venice HLE, on one thread and on the emulators' threads; and
# (two_pipes_check) two streams into two pipes of gfxview, each one's frame buffer and screen as it
# draws alone, and the window's picture the two displays where each --layout puts them.
#
# Work goes in build/regress/NAME/.  All of it runs in this one process (tools/re/inproc.py): the
# programs as DLLs, called from threads, and every drawing on one Vulkan device, under the
# validation layer with BREAK and sync, with no window (2026-12-10; before, a run started some
# 600 processes, 200 of them gfxviews, each with a window and a device of its own).  Traces run in
# parallel (--jobs, default 8), the captures' traces first, then the largest, each trace's steps at
# once; beside them from the start the injected checks (each its own task), the probes (PROBES at
# once) and the captures (each once its trace's replay is there); drawings at most VIEWERS at once
# (inproc.py).  The last line names the longest tasks.  Exit code 0 when everything passes.  If a
# drawing faults or hangs, or the validation layer logs anything, nothing more is drawn: every check
# that would have fails, with that as its reason.
#
# The replay: repipe over the whole trace, writing the golden result file and the .rast.
#
# The caches.  What the reference model gives depends only on its inputs and its sources
# (tools/re/repipe), so it is kept while they are the same, and what runs every time is what is
# being checked, getest and gfxview (2026-12-02: the model's drawings and the injected checks'
# replays were most of a run's work).  Each trace keeps NAME/pipe.json:
#   key, golden, records   the replay's key (the trace, the sources but raster.c), the golden result
#                          file's SHA-256 and record count (the file itself is up to 8 GB, so it
#                          isn't kept), with NAME/trace.rast;
#   model                  rerast's sources' key (raster_key) while NAME/model.png and model.fb are
#                          its drawing of trace.rast;
#   fast                   getest -r's last stream's SHA-256 and the hashes of the model's drawing
#                          of it, with rerast's key: the same stream draws the same.
# The pipe check compares getest -t's hash (getest hashes its records as it makes them: -t TRACE -)
# with the kept one; only a mismatch replays again (to report the first differing record).  The
# injected checks' runs of the model are kept the same way, by inject.model (NAME.key beside each
# run's files), and what their scripts make of them, by inject.kept (verdict.json); and what
# the checks of host reads make of getest's stores, while those hash the same (kept()).  --fresh
# ignores every cache.
import sys, os, hashlib, importlib, io, math, random, shutil, re, time, json, threading, traceback, struct
from concurrent.futures import ThreadPoolExecutor

RE = os.path.dirname(os.path.abspath(__file__))
sys.path.insert(0, RE)
from common import ROOT, fb_band, fb_read, f2b, b2f, f32, sha_file, sha_handle
sys.path.insert(0, os.path.join(ROOT, 'test', 'gen'))
import capcheck, cutdraw, fbcmp, gef2rast, hleprobe, hlereads, imgcmp, inject, inproc, rastmove, refmodel
import msways, rescmp, rmcount, rm5check, splice, vertchk
sys.path.insert(0, os.path.join(ROOT, 'gfx'))
import layout as lay                            # (gfx/layout.py: venice HLE's records' words by name)
from inproc import Failed
CORPUS = os.path.join(RE, 'corpus.txt')
TRACES = os.path.join(ROOT, 'build', 're')
WORK = os.path.join(ROOT, 'build', 'regress')
APPROVED = os.path.join(ROOT, 'build', 're', 'approved')
REPIPE_SOURCES = os.path.join(RE, 'repipe')
PROBES = 20                                     # (probes at once: main's checks beside them)

def pipe_key(trace):
    """What a replay's results depend on: the trace and the model's sources, but raster.c, which only
    rerast is built from (build.ps1): the screen check redraws the kept .rast with rerast anyway, so a
    change to the raster model no longer replays the whole corpus (427 s cold, 2026-12-01)."""
    h = hashlib.sha256(sha_file(trace).encode())
    for f in sorted(os.listdir(REPIPE_SOURCES)):
        if f != 'raster.c': h.update(open(os.path.join(REPIPE_SOURCES, f), 'rb').read())
    return h.hexdigest()

def read_corpus():
    ents = []
    for line in open(CORPUS, encoding='utf-8'):
        line = line.split('#', 1)[0].split()
        if not line: continue
        name, trace, checks = line[0], line[1], line[2].split(',')
        ents.append({'name': name, 'trace': trace, 'checks': checks,
                     'hash': line[3] if len(line) > 3 else '-'})
    return ents

def write_hash(name, h):
    lines = open(CORPUS, encoding='utf-8').read().split('\n')
    for i, line in enumerate(lines):
        f = line.split('#', 1)[0].split()
        if f and f[0] == name:
            body, sep, comment = line.partition('#')
            f = body.split()
            f = f[:3] + [h]
            lines[i] = '%-10s %-18s %-14s %s' % tuple(f) + ((' #' + comment) if sep else '')
    open(CORPUS, 'w', encoding='utf-8', newline='\n').write('\n'.join(lines))

log_lock = threading.Lock()

def run(args, log):
    """A program run in this process (inproc.py; getest with none of its variables) -> its Result;
    what it printed appended to log when it ends (a trace's steps run at once)."""
    r = inproc.run(args, env={}, timeout=600)
    with log_lock, open(log, 'a', encoding='utf-8') as f:
        f.write('$ %s\n' % ' '.join(map(str, args))); f.write(r.stdout + r.stderr)
    return r

def ran(args, env={}):
    """A program run -> its Result; Failed when it fails."""
    r = inproc.run(args, env=env)
    if r.returncode: raise Failed('%s failed (exit %x): %s' % (args[0], r.returncode, cutdraw.tail(r.stdout + r.stderr)))
    return r

def draw(rast, *args):
    """A stream drawn by gfxview (inproc.py: on the one Vulkan device, under the validation layer,
    with no window) -> its Result; Failed when it fails."""
    return ran(['gfxview', rast, '-q', *args])

def draw_both(rast, mfb, vfb, rms=1, vof=None, png='-', bmp=None):
    """The stream rast drawn by rerast into mfb and by gfxview into vfb (inproc.py's Mems), on rms
    RM4s, in the video format file vof (None: 1280x1024_60), each one's screen into a file, png
    and bmp, if it's given."""
    args = cutdraw.view_args(vof, rms)
    with ThreadPoolExecutor(1) as ex:
        m = ex.submit(ran, ['rerast', rast, png, mfb] + args)
        draw(rast, '-F', vfb, *(['-W', bmp] if bmp else []), *args)
        m.result()

def planes(a, b):
    """Two frame buffer dumps (files, or inproc.py's Mems) plane by plane -> (whether they're the
    same, how many pixels of each plane differ)."""
    d = fbcmp.compare(a, b)
    return not any(d.values()), ', '.join('%s %d' % (k, len(v)) for k, v in d.items())

def dump(fb):
    """A frame buffer dump -> (its width, its height, its pixels, bytes: slices that compare fast)."""
    w, h, px = fb_read(fb)
    return w, h, bytes(px)

fresh = False                                   # (main, --fresh: nothing kept counts)

def kept(path, key, make):
    """make()'s value, kept in the file path while key is the same."""
    try:
        k = json.load(open(path))
        if k['key'] == key and not fresh: return k['value']
    except (OSError, ValueError, KeyError): pass
    v = make()
    json.dump({'key': key, 'value': v}, open(path, 'w'))
    return v

def screen_hash(png):
    w, h, rows = imgcmp.png(png)
    return hashlib.sha256(b''.join(rows)).hexdigest()[:16]

RASTER_SOURCES = ('gefconv.c', 'raster.c', 'repipe.h', 'util.c')   # rerast.exe's (build.ps1)
_raster_key = []

def raster_key():
    """What the model's drawing of a stream (rerast) depends on besides the stream: its sources, as
    pipe_key has the replay's."""
    if not _raster_key:
        h = hashlib.sha256()
        for f in RASTER_SOURCES: h.update(open(os.path.join(REPIPE_SOURCES, f), 'rb').read())
        _raster_key.append(h.hexdigest())
    return _raster_key[0]

CACHE_FIELDS = ('key', 'golden', 'records', 'model', 'fast')

def save_cache(out, cache):
    json.dump({k: cache[k] for k in CACHE_FIELDS if k in cache}, open(os.path.join(out, 'pipe.json'), 'w'))

def replay(trace, out, log, cache):
    """The model's replay: NAME/trace.rast and the golden result file's hash, the cache updated (the
    file itself removed).  False when it failed.  The key and the model's drawing leave the cache
    first, so a replay cut short isn't taken for one that finished."""
    g, rast = os.path.join(out, 'golden.bin'), os.path.join(out, 'trace.rast')
    for k in ('key', 'model'): cache.pop(k, None)
    save_cache(out, cache)
    ok = run(['repipe', trace, g, '--rast', rast], log).returncode == 0
    if ok:
        cache.update(key=cache['want'], golden=sha_file(g), records=os.path.getsize(g) // 16)
        save_cache(out, cache)
    if os.path.exists(g): os.remove(g)         # (up to 8 GB)
    return ok

def pipe_hash(trace, log):
    """getest -t's result records' SHA-256, hashed by getest as it goes (no file: ideas3's are
    8.4 GB), or None when it failed."""
    r = run(['getest', '-t', trace, '-'], log)
    m = re.search(r'^results \d+ bytes, SHA-256 ([0-9a-f]{64})$', r.stdout + r.stderr, re.M)
    return m.group(1) if r.returncode == 0 and m else None

def stream_hash(trace, log):
    """The SHA-256 of getest -r's stream, hashed as it comes through a pipe (ideas3's is 2.5 GB), or
    None when it failed."""
    r, h = inproc.piped(['getest', '-r', trace, '-'], sha_handle, env={}, timeout=600)
    with log_lock, open(log, 'a', encoding='utf-8') as f: f.write('$ %s\n%s' % (' '.join(r.args), r.stderr))
    return h if r.returncode == 0 else None

def check_trace(e, do_pipe, do_screen, ready=None):
    """e's checks.  ready (a threading.Event, for its capture check) is set once trace.rast is there
    (ready.replayed True: the replay this run made or found), or the check has ended without it."""
    try: return check_trace1(e, do_pipe, do_screen, ready)
    finally:
        if ready is not None: ready.set()

def check_trace1(e, do_pipe, do_screen, ready):
    name = e['name']; out = os.path.join(WORK, name); os.makedirs(out, exist_ok=True)
    log = os.path.join(out, 'log.txt'); open(log, 'w').close()
    trace = os.path.join(TRACES, e['trace'])
    res = []
    if not os.path.exists(trace):
        return [(name, 'trace', False, 'missing ' + trace)]
    pipe, screen = do_pipe and 'pipe' in e['checks'], do_screen and 'screen' in e['checks']
    if not pipe and not screen: return res
    rast = os.path.join(out, 'trace.rast')
    cache = {}
    try: cache = json.load(open(os.path.join(out, 'pipe.json')))
    except (OSError, ValueError): pass
    cache['want'] = pipe_key(trace)
    hit = not fresh and cache.get('key') == cache['want'] and os.path.exists(rast)
    if not hit and not replay(trace, out, log, cache):
        return [(name, 'replay', False, 'the replay failed (see %s)' % log)]
    if ready is not None: ready.replayed = True; ready.set()
    mpng, mfb = os.path.join(out, 'model.png'), os.path.join(out, 'model.fb')
    vbmp, lut, mlut = (os.path.join(out, f) for f in ('gfxview.bmp', 'lut.bin', 'model.lut'))
    fast, fpng, ffb = (os.path.join(out, 'fast' + x) for x in ('.rast', '.png', '.fb'))
    # The model's drawing of the replay's stream is kept with it while rerast's sources are the same
    # (pipe.json "model"; 2026-12-02: ideas3's took 19 s a run); out of the cache while it's redrawn
    rk = raster_key()
    drawn = (screen and hit and cache.get('model') == rk and all(os.path.exists(p) for p in (mpng, mfb, mlut)))
    if screen and not drawn and 'model' in cache:
        del cache['model']; save_cache(out, cache)

    def ok(args): return run(args, log).returncode == 0

    def fast_drawing():
        """getest -r's stream drawn by the model: (its planes' SHA-256, its screen's hash), None when
        a tool failed.  Kept (pipe.json "fast") while the stream hashes the same and rerast's
        sources are the same: then it can only draw as it did (ideas3's: 18 s, the hash 3 s)."""
        h, f = stream_hash(trace, log), cache.get('fast') or {}
        if h is None: return None
        if not fresh and f.get('rast') == h and f.get('model') == rk: return f['fb'], f['screen']
        if not (ok(['getest', '-r', trace, fast]) and ok(['rerast', fast, fpng, ffb])): return None
        f = {'rast': sha_file(fast), 'model': rk, 'fb': sha_file(ffb), 'screen': screen_hash(fpng)}
        for p in (fast, ffb): os.remove(p)
        cache['fast'] = f                      # (saved once the steps are done)
        return f['fb'], f['screen']

    # the pipe's run and the screen's three pictures at once, each to its own files (2026-12-02:
    # one after another, ideas3's took 70 s, the model's two drawings 37 s of them)
    with inproc.frames(1) as (vfb,):
        with ThreadPoolExecutor(4) as px:
            pt = px.submit(pipe_hash, trace, log) if pipe else None
            pm = px.submit(ok, ['rerast', rast, mpng, mfb, '--lut', mlut]) if screen and not drawn else None
            pv = px.submit(ok, ['gfxview', rast, '-W', vbmp, '-L', lut, '-F', vfb, '-q']) if screen else None
            pf = px.submit(fast_drawing) if screen else None
        if pm is not None and pm.result(): cache['model'] = rk
        if screen: save_cache(out, cache)
        if pipe:
            h = pt.result()
            if h is None:
                res.append((name, 'pipe', False, 'getest failed (see %s)' % log))
            elif h == cache['golden']:
                res.append((name, 'pipe', True, 'identical: %d records%s' % (cache['records'], ' (cached replay)' if hit else '')))
            else:                              # (the first difference needs both files: the replay
                g, j = os.path.join(out, 'golden.bin'), os.path.join(out, 'getest.bin')     # again
                ok(['getest', '-t', trace, j])  # without its stream, which a capture check may be
                ok(['repipe', trace, g])       # reading)
                res.append((name, 'pipe', False, rescmp.compare(g, j)[1][0]))
                for p in (g, j): os.remove(p)  # (up to 8 GB each)
        if screen and ((pm is not None and not pm.result()) or not pv.result()):
            res.append((name, 'screen', False, 'a tool failed (see %s)' % log))
        elif screen:
            gamma, (n, of, first) = imgcmp.lut_differs(lut, mlut), imgcmp.compare(mpng, vbmp)
            res.append((name, 'gfxview == model', not gamma and not n, imgcmp.report(n, of, first)
                        + (', gamma table: %d of 4096 entries' % len(gamma) if gamma else '')))
            same, msg = planes(mfb, vfb)
            if not same: vfb.save(os.path.join(out, 'gfxview.fb'))      # (to look at)
            res.append((name, 'planes', same, msg))
            h = screen_hash(mpng)
            res.append((name, 'approved screen', h == e['hash'], 'hash %s%s' % (h, '' if h == e['hash'] else
                        ' (approved %s): look at %s, then --approve %s' % (e['hash'], mpng, name))))
            # the fast way from a trace to a stream (getest -r): the model must draw the same
            # screen and planes from it as from its own replay's
            f = pf.result()
            if f is None:
                res.append((name, 'getest -r', False, 'a tool failed (see %s)' % log))
            else:
                same = f == (sha_file(mfb), h)
                res.append((name, 'getest -r', same, 'the same screen and planes' if same else
                            'differs from the model\'s replay: %s' % fpng))
    return res

def trace_size(e):
    t = os.path.join(TRACES, e['trace'])
    return os.path.getsize(t) if os.path.exists(t) else 0

def r3k_checks():
    res = []
    tests = os.path.join(ROOT, 'build', 'tests')
    for x in ('r3ktest', 'r3ktest_rmw'):
        r = inproc.run([x, '-q', tests])
        res.append(('r3k', x, r.returncode == 0, (r.stdout.strip().split('\n') or [''])[-1]))
    # (the reference model's own run of them is Python, 2 s of it: kept while it and they are the same)
    images = sorted(os.path.join(tests, f) for f in os.listdir(tests) if f.endswith('.r3kt'))
    os.makedirs(WORK, exist_ok=True)
    key = ' '.join(sha_file(f) for f in [refmodel.__file__] + images)
    for p in ('inval', 'rmw'):
        def model():
            bad, lines = refmodel.check(images, p, io.StringIO())
            return bad, lines[-1]
        bad, said = kept(os.path.join(WORK, 'refmodel_%s.json' % p), key, model)
        res.append(('r3k', 'refmodel ' + p, not bad, said))
    return res

def inject_checks():
    """The injected checks of what no corpus program draws, a task each, which main runs beside the
    traces from the start (2026-12-02: one after another behind the traces they took 450 of a run's
    475 s): each script's check of the reference model, then gfxview against the model on each of
    its runs' streams, plane by plane.  And the injected probes, venice HLE against venice JIT
    (hleprobe.py: each skips itself when its trace isn't here)."""
    tasks = [inject_probes]
    if os.path.exists(READS_TRACE): tasks += [inject_reads, inject_jit_reads]
    if os.path.exists(RD_TRACE): tasks.append(inject_readdisplay)
    tasks.append(inject_last_words)
    if not os.path.exists(os.path.join(ROOT, 'build', 're', 'bt1.mpgtrace')): return tasks
    tasks += [inject_stencil, inject_blend]
    if os.path.exists(os.path.join(ROOT, 'build', 're', 'ep4.mpgtrace')):
        tasks += [inject_logicop, inject_pattern, inject_stipple, inject_smooth]
    return tasks

def injected(name):
    """An injected check's script, tools/re/NAME.py -> (its module, its folder, its verdict on the
    model (inject.kept): whether it passed, its report's lines)."""
    out = os.path.join(WORK, name)
    mod = importlib.import_module(name)
    return mod, out, *inject.kept(out, name, mod.check)

def runs_planes(out, runs):
    """Injected runs' streams (out/N.rast), each drawn by gfxview from the state at the start, as many
    at once as may be, against the model's planes (out/N.fb) -> {N: (whether they're the same, how
    many pixels of each plane differ)}."""
    def one(n):
        with inproc.frames(1) as (fb,):
            draw(os.path.join(out, n + '.rast'), '-F', fb)
            same, msg = planes(os.path.join(out, n + '.fb'), fb)
            if not same: fb.save(os.path.join(out, n + '.gfxview.fb'))  # (to look at)
            return same, msg
    with ThreadPoolExecutor(inproc.VIEWERS) as ex: return dict(zip(runs, ex.map(one, runs)))

def runs_result(name, out, runs):
    """Their line of the report: whether gfxview draws every one of the runs as the model does."""
    bad = [n for n, (same, _) in runs_planes(out, list(runs)).items() if not same]
    return name, 'planes (%d runs)' % len(runs), not bad, 'gfxview equals the model' if not bad else 'differ: ' + ', '.join(bad)

def inject_stencil():
    # the stencil test (steninject.py, backtrace's state)
    _, out, ok, said = injected('steninject')
    return [('stencil', 'model (injected)', ok, ' '.join(said[-2:]))] \
        + [('stencil', 'planes ' + n, same, msg)
           for n, (same, msg) in runs_planes(out, ('a', 'b_always', 'b_equal', 'b_notequal')).items()]

def wrong(said):
    """The lines of a report that say anything is wrong."""
    return ' '.join(l for l in said if 'wrong' in l and ' 0 of' not in l)[:200]

def inject_blend():
    # blending (blendinject.py, the same state): the model against GL's formula, then gfxview
    # against the model on every run's stream
    m, out, ok, said = injected('blendinject')
    return [('blend', 'model (injected)', ok, 'all modes exact' if ok else wrong(said)),
            runs_result('blend', out, ['a', 'b'] + [x[0] for x in m.MODES])]

def inject_logicop():
    # logic ops (lopinject.py: ep4's state for IRIS GL's logicop, bt1's for OpenGL's): the model
    # against GL's ops, then gfxview against the model on lopinject.RUNS' streams
    m, out, ok, said = injected('lopinject')
    return [('logicop', 'model (injected)', ok, 'all ops exact' if ok else wrong(said)), runs_result('logicop', out, m.RUNS)]

def inject_pattern():
    # the polygon pattern (patinject.py, ep4's state): the model against the pattern, then gfxview
    m, out, ok, said = injected('patinject')
    return [('pattern', 'model (injected)', ok, ' '.join(said[1:3])), runs_result('pattern', out, ['none', 'full'] + list(m.PATTERNS))]

def inject_stipple():
    # line stipple (lsinject.py, ep4's state): StippleInit's decode and the model's pixels, then gfxview
    m, out, ok, said = injected('lsinject')
    return [('stipple', 'model (injected)', ok, said[-2]),
            runs_result('stipple', out, ['none', 'plain'] + ['seg%d' % k for k in range(len(m.POLY) - 1)] + [c[0] for c in m.CASES])]

def inject_smooth():
    # smooth lines, points and polygons (smoothinject.py, ep4's state; bt2's for OpenGL's polygons):
    # the GEs' coverage tables, bands and polygon edges against ge.u's function, the model's polygon
    # counts, venice HLE's records (every time: the rest is the model's), then gfxview against the
    # model on every run's stream
    m, out, ok, said = injected('smoothinject')
    hok, hsaid = m.check_hle(out)
    return [('smooth', 'GEs, HLE (injected)', ok and hok, ' '.join(said[:3] if hok else hsaid)[:200]), runs_result('smooth', out, m.RUNS)]

def inject_probes():
    # the injected probes (hleprobe.py, tools/re/probes/): GL commands no corpus trace has, spliced
    # into a program's state, venice HLE against venice JIT, each against its approved result;
    # PROBES at once (each replays its trace twice, a frame probe both into a drawing)
    res = []
    for e, got, v, why, note, dt in hleprobe.run_all([e for e in hleprobe.read_list() if hleprobe.here(e)], PROBES):
        msg = (hleprobe.fmt(got) if got else '') + ('  (%s)' % why if why else '')
        res.append((e['name'], 'probe (%s)' % e['kind'], v in ('pass', 'better'), (v + ': ' if v != 'pass' else '') + msg[:160]))
    return res

READS_TRACE = os.path.join(ROOT, 'build', 'gltest', 'live', 'gt3', 'gt3.mpgtrace')
READS_APPROVED = os.path.join(RE, 'probes', 'reads_gt3.txt')

def inject_reads():
    # venice HLE's answers to gt3's host reads (glReadPixels' formats and types through u.hi 87 and
    # the GEs' float path, u.hi 86; the depth as floats; the X server's index reads), each on getest's
    # made-up pixels (GETEST_FAKEFB: a pixel's value says where it is), as hlereads.py explains them:
    # its summary, mode by mode, must be the approved one (reads_gt3.txt; to approve a change, its
    # output over build/regress/reads/gt3.seq is the new file).
    out = os.path.join(WORK, 'reads')
    os.makedirs(out, exist_ok=True)
    seq = os.path.join(out, 'gt3.seq')
    ran(['getest', '-r', READS_TRACE, 'NUL'], cutdraw.getest_env(True, gw=False, GETEST_FAKEFB='1', GETEST_HLESEQ=seq))
    return [('gt3', 'reads', *reads_as(seq, out, READS_APPROVED))]

def reads_as(seq, out, approved):
    """Whether hlereads.py explains a run's host reads (its GETEST_HLESEQ file) as approved -> (that,
    what to say).  Its report is kept (out/reads.json) while the file hashes the same."""
    got = kept(os.path.join(out, 'reads.json'), sha_file(seq) + sha_file(hlereads.__file__), lambda: hlereads.explain(seq))
    open(os.path.join(out, 'reads.txt'), 'w', encoding='utf-8').write(''.join(l + '\n' for l in got))
    try: want = open(approved, encoding='utf-8').read().splitlines()
    except OSError: return False, 'no approved summary: %s' % approved
    for i, (g, w) in enumerate(zip(got, want)):
        if g != w: return False, 'line %d differs: %s' % (i + 1, g[:140])
    if len(got) != len(want): return False, '%d lines, approved %d' % (len(got), len(want))
    return True, '%d reads, each explained as approved' % sum(int(l.split()[2]) for l in got if l.startswith('bank '))

def inject_jit_reads():
    # venice JIT's depth and stencil host reads (2026-12-08: its CP gives the GEs the pixels'
    # values, gfx/raster.asm raster_read_entry; docs/re-raster.md "Depth and stencil reads"): gt3's
    # trace through venice JIT's GEs on getest's made-up pixels (GETEST_FAKEFB: the depth band's
    # D = (y & 0xFF) << 20 | 3 << 12 | (x & 0xFF) << 4 | (y & 0xF), its stencil B's low byte, 0x30),
    # every GE store to the packer kept (GETEST_MPGF).  ogl's three depth reads (Comp0 5) must give
    # the packer ge.u's float of a made-up depth, b + s D in single precision (s = 0x2F804028, b =
    # 0x3F004018; the sum exact in a double, s D being 2^-19 or more here), in each of their 5,124
    # words, and its drawstencil read (8 pixels) field 0 = 0x300 in each entry, which the packer's
    # TruncPad 2 makes the made-up stencil.  Before, the GEs converted the CP's references: floats
    # of about 0.5005 and the stencil read's x0.  The PackerData stores are the entries' low and
    # high words (code 1: 12-bit fields from 16-bit halves) or the stage's 32-bit words.
    out = os.path.join(WORK, 'jitreads')
    os.makedirs(out, exist_ok=True)
    mpgf = os.path.join(out, 'gt3.mpgf')
    ran(['getest', '-r', READS_TRACE, 'NUL'], cutdraw.getest_env(False, gw=False, GETEST_FAKEFB='1', GETEST_MPGF=mpgf))
    def count():
        s, b = b2f(0x2F804028), b2f(0x3F004018)
        made = {f2b(f32(b + f32(s * f32(y << 20 | 3 << 12 | x << 4 | (y & 15))))) for x in range(256) for y in range(256)}
        reads = []; cur = None                                    # [u.hi tag, low stores, Comp0]
        for m, reg, val, hc in struct.iter_unpack('<4I', open(mpgf, 'rb').read()):
            if m == 0xFFFFFFFB:                                   # (a command's marker)
                if reg in (0x186, 0x187): cur = [reg, [], None]; reads.append(cur)
            elif m == 0xFFFFFFFD and cur is not None:             # (a store: reg, value, high | code << 8)
                if reg == 0x20 and not hc & 1: cur[1].append(val)
                elif reg == 0x24: cur[2] = val
        return [len(reads), [len(w) for t, w, c in reads if c == 5 and w and all(v in made for v in w)],
                [len(w) for t, w, c in reads if c == 1 and w and all(v & 0xFFFF == 0x3000 for v in w)]]
    n, depth, sten = kept(os.path.join(out, 'reads.json'), sha_file(mpgf) + sha_file(__file__), count)
    ok = len(depth) == 3 and sum(depth) == 5124 and sten == [8]
    return [('gt3', 'JIT reads', ok, '%d reads: depth reads giving ge.u floats of the made-up depths %s words (3, 5124 wanted), '
             'stencil reads giving the made-up stencil %s pixels ([8] wanted)' % (n, depth, sten))]

RD_TRACE = os.path.join(ROOT, 'build', 're', 'wm1.mpgtrace')
RD_APPROVED = os.path.join(RE, 'probes', 'reads_rd1.txt')

def inject_readdisplay():
    # the X server's ReadDisplay (2026-12-07; tools/re/probes/rd1.txt, spliced into wm1 just before
    # its 37th u.lo C3 as hleprobe.py splices a probe; no recorded trace has one): venice HLE's
    # answers on getest's made-up pixels, as hlereads.py explains them, against reads_rd1.txt (to
    # approve a change, its output over build/regress/rd1/hle.seq is the new file); and venice JIT's
    # host reads against the model's: the JIT's stream through gfxview -S (gfx/raster.asm
    # raster_snap_pixel and raw_word on the GPU's pixels) and rerast --snaps (raster.c
    # snap_fields), each read's sum the same.  (hleprobe.py's words probes can't do the second:
    # getest -t doesn't make a host read's pixels.)
    out = os.path.join(WORK, 'rd1')
    os.makedirs(out, exist_ok=True)
    trace, ins, _ = hleprobe.spliced(dict(name='rd1', kind='words', trace=os.path.relpath(RD_TRACE, ROOT), at='0C3:37'), out)
    seq, rast = os.path.join(out, 'hle.seq'), os.path.join(out, 'jit.rast')
    ran(['getest', '-r', trace, 'NUL'], cutdraw.getest_env(True, gw=False, splice=ins, GETEST_FAKEFB='1', GETEST_HLESEQ=seq))
    res = [('rd1', 'reads (venice HLE)', *reads_as(seq, out, RD_APPROVED))]
    ran(['getest', '-r', trace, rast], cutdraw.getest_env(False, gw=False, splice=ins))
    g, m = draw(rast, '-S'), ran(['rerast', rast, os.path.join(out, 'model.png'), '--snaps'])
    gs, ms = ([l for l in (r.stdout + r.stderr).splitlines() if l.startswith('snap ')] for r in (g, m))
    open(os.path.join(out, 'snaps.txt'), 'w', encoding='utf-8').write(''.join(l + '\n' for l in gs))
    bad = [i for i, (a, b) in enumerate(zip(gs, ms)) if a != b]
    why = None
    if bad: why = 'read %d: gfxview %s, model %s' % (bad[0] + 1, gs[bad[0]], ms[bad[0]])
    elif len(gs) != len(ms) or not gs: why = 'gfxview %d reads, the model %d' % (len(gs), len(ms))
    return res + [('rd1', 'reads (venice JIT)', why is None, why or '%d reads, gfxview = the model' % len(gs))]

LAST_WORDS = (('lw1', 'wm1.mpgtrace', '0C3:37'), ('lw2', 'ep4.mpgtrace', '004:500'))
LAST_MARK = 0x00E0E0                            # (a VC address nothing here writes)

def inject_last_words():
    # venice HLE's images, text and lines, each drawn at its last word (2026-12-10: most waited for
    # the next command, and the last thing X drew on a quiet desktop could wait for good; gfx/hle.asm
    # cmd_table's W_CNT): tools/re/probes/lw1.txt, X's, and lw2.txt, IRIS GL's, spliced into their
    # LAST_WORDS trace's state.  Each "mark" of theirs is a write of the VC bus, which getest -r puts
    # into the stream where it comes, so the draw records between two are what the commands there
    # had drawn by the second: something, at a mark with a name (and with a "+" to it, as much as the
    # one before it), and nothing at one without.
    out = os.path.join(WORK, 'lastwords')
    os.makedirs(out, exist_ok=True)
    res = []
    for name, trace, at in LAST_WORDS:
        trace = os.path.join(TRACES, trace)
        if not os.path.exists(trace): continue
        names, ins = [], b''
        for line in open(os.path.join(RE, 'probes', name + '.txt'), encoding='utf-8'):
            tok = line.split('#', 1)[0].split()
            if tok[:1] == ['mark']:
                ins += struct.pack('<II', 4 << 28 | 0xF << 24 | LAST_MARK, len(names))
                names.append(' '.join(tok[1:]))
            else: ins += splice.records([line])
        rec, rast = (os.path.join(out, name + e) for e in ('.rec', '.rast'))
        with open(rec, 'wb') as f: f.write(ins)
        ran(['getest', '-r', trace, rast],
            cutdraw.getest_env(True, gw=False, splice=(hleprobe.where(trace, at), rec)))
        with open(rast, 'rb') as f:
            f.seek(max(0, os.path.getsize(rast) - (1 << 20)) // 8 * 8)     # (the script's end it)
            d = f.read()
        i, drawn, n = d.index(struct.pack('<II', 0x0F000000 | LAST_MARK, 0)), [], 0
        while i < len(d):
            a, v = struct.unpack_from('<II', d, i)
            if a == 0x0F000000 | LAST_MARK: drawn.append(n); n = 0
            k = a & 0xffffff if a >> 24 == 0x0C else 0      # (k draw records, 14 of these each)
            n += k
            i += 8 * (1 + 14 * k)
        bad, last = [], ('', 0)
        for what, n in zip(names, drawn):
            if not what: bad += ['%s drew after its last word' % last[0]] * (n > 0); continue
            if not n: bad.append('%s not drawn at its last word' % what)
            elif what[-1] == '+' and n != last[1]:
                bad.append("%s's words past its last not dropped" % what[:-1])
            last = what, n
        if len(drawn) != len(names): bad.append('%d of %d marks' % (len(drawn), len(names)))
        good = '%d commands, each drawn at its last word' % sum(map(bool, names))
        res.append((name, 'last words', not bad, '; '.join(bad) or good))
    return res

# ---- two pipes ----

TWIN_TRACES = ('bt2', 'shadow62')       # 5.3's microcode and 6.2's (texture copies, host reads)
TWIN_THREADS = {'GETEST_THREAD': '1', 'GETEST_PUB': '1', 'GETEST_GW': '1'}      # the emulators'

def twin_check():
    """Two RealityEngine pipes at once, what comes before the raster (2026-12-10; gfx/pipes.asm,
    docs/re-pipes.md): each of TWIN_TRACES replayed into one pipe, and into two, pipe 1 some
    records behind pipe 0 (getest's GETEST_TWIN), through venice JIT and venice HLE, all on one
    thread and on a pipe's own thread and GE workers: every pipe puts out the same words, stores
    and draw records in the same order."""
    runs = [(t, hle, how, n) for t in TWIN_TRACES if os.path.exists(os.path.join(TRACES, t + '.mpgtrace'))
            for hle in (0, 1) for how in ({}, TWIN_THREADS) for n in (1, 2)]
    if not runs: return []
    def one(x):
        t, hle, how, n = x
        r = ran(['getest', '-t', os.path.join(TRACES, t + '.mpgtrace'), '-'],
                env=dict(how, GETEST_TWIN=str(n), **({'GETEST_HLE': '1'} if hle else {})))
        return re.findall(r'^getest: pipe \d+: (words.*)$', r.stdout + r.stderr, re.M)
    with ThreadPoolExecutor(8) as ex: got = dict(zip([(t, h, len(w), n) for t, h, w, n in runs], ex.map(one, runs)))
    msgs, ok = [], True
    for t, hle in sorted({k[:2] for k in got}):
        said = [got[t, hle, w, n] for w in (0, len(TWIN_THREADS)) for n in (1, 2)]
        same = [len(x) for x in said] == [1, 2, 1, 2] and len({l for x in said for l in x}) == 1
        ok = ok and same
        msgs.append('%s %s: %s' % (t, 'HLE' if hle else 'JIT', said[0][0] if same else 'DIFFERS: %r' % said))
    return [('pipes', 'twin', ok, '; '.join(msgs))]

def two_pipes_check(ready=None, ready1=None):
    """Two pipes' displays (2026-12-10; gfxview with two streams; gfx/screen.asm, docs/re-pipes.md):
    promG's stream and click6's drawn by pipe 0 and pipe 1, in turns: each pipe's frame buffer and
    screen (-F, -W) as the stream's drawn alone, on one thread and with each pipe's Vulkan on a
    thread of its own (GFXVIEW_VT); and the window's picture (-O), the two displays where each
    layout puts them and black elsewhere, with two pipes alike and with pipe 0 at 1600 x 1200 on two
    RMs."""
    for r in (ready, ready1):
        if r is not None: r.wait()
    out = os.path.join(WORK, 'pipes'); os.makedirs(out, exist_ok=True)
    rasts = [os.path.join(WORK, n, 'trace.rast') for n in CAPTURE_TRACES]
    for r in rasts:
        if not os.path.exists(r): return [('pipes', 'displays', False, 'no stream: %s' % r)]
    norm, big = vof_file('1280x1024_60'), vof_file('1600x1200_60')
    if not norm or not big: return [('pipes', 'displays', False, NO_FORMATS)]
    at = lambda n: os.path.join(out, n)
    small, large = (norm, 1), (big, 2)
    def alone(x):                           # (a stream, its pipe's format and count)
        i, (vof, rms) = x
        b = at('alone%d_%d.bmp' % (i, rms)); f = at('alone%d_%d.fb' % (i, rms))
        draw(rasts[i], '-W', b, '-F', f, *cutdraw.view_args(vof, rms))
        return (i, vof), (bmp_rows(b), sha_file(b), sha_file(f))
    with ThreadPoolExecutor(4) as ex:
        want = dict(ex.map(alone, ((0, small), (1, small), (0, large))))
    msgs, bad = [], []
    def two(name, pipes, layout, places, env={}):
        """The two streams on pipes, two (format, count)s, in a layout; places: where the window has
        each display, or None where it isn't"""
        b, f, o = at(name + '.bmp'), at(name + '.fb'), at(name + '-window.bmp')
        (v0, r0), (v1, r1) = pipes
        ran(['gfxview', *rasts, '-q', '-W', b, '-F', f, '-O', o, '--layout', layout,
             '--vof', '%s,%s' % (v0, v1), '--rms', '%d,%d' % (r0, r1)], env=env)
        shown = [want[i, pipes[i][0]] for i in (0, 1)]
        for i, (bb, ff) in enumerate(((b, f), (b[:-4] + '_p1.bmp', f[:-3] + '_p1.fb'))):
            if (sha_file(bb), sha_file(ff)) != shown[i][1:]: bad.append('%s: pipe %d not as alone' % (name, i))
        W = max(x + s[0][0] for s, p in zip(shown, places) if p for x in p[:1])
        H = max(y + s[0][1] for s, p in zip(shown, places) if p for y in p[1:])
        pic = [bytearray(W * 3) for _ in range(H)]
        for ((w, h, rows), *_), p in zip(shown, places):
            if p:
                for y, r in enumerate(rows): pic[p[1] + y][p[0] * 3:(p[0] + w) * 3] = r
        w, h, rows = bmp_rows(o)
        if (w, h) != (W, H) or any(a != b for a, b in zip(rows, pic)): bad.append("%s: the window's picture (%d x %d)" % (name, w, h))
        msgs.append(layout)
    two('side', (small, small), 'side', ((0, 0), (1280, 0)))
    two('side-vt', (small, small), 'side', ((0, 0), (1280, 0)), {'GFXVIEW_VT': '1'})
    two('swap', (small, small), 'side,swap', ((1280, 0), (0, 0)))
    two('stack', (small, small), 'stack', ((0, 0), (0, 1024)))
    two('at', (small, small), '-1300+50', ((1300, 0), (0, 50)))
    two('docked', (small, small), 'docked', ((0, 0), None))
    two('unlike', (large, small), 'side', ((0, 0), (1600, 0)))
    two('unlike-vt', (large, small), 'stack,swap', ((0, 1024), (0, 0)), {'GFXVIEW_VT': '1'})
    if not bad: shutil.rmtree(out)
    return [('pipes', 'displays', not bad, '; '.join(bad) or 'each pipe as alone, the window as laid out: ' + ', '.join(dict.fromkeys(msgs)))]

CAPTURE_TRACES = ('promG', 'click6')    # an image span (the logo); a texture download too

def capture_check(name, ready=None):
    """Captures (gfx/capture.asm, docs/re-renderer.md "Captures"): capcheck.py on NAME's replay stream,
    build/regress/NAME/trace.rast, once it's there (ready: set by its trace's check, when this run
    checks it, as soon as its replay is done or found in the cache): a capture's redraw must equal the
    straight run, from the start, the middle, mid image span and mid texture download."""
    rast = os.path.join(WORK, name, 'trace.rast')
    if ready is not None:                   # (not pipe.json: the trace's check rewrites it meanwhile,
        ready.wait()                        # and a read of it half written once failed click6's
        replayed = getattr(ready, 'replayed', False)    # capture, 2026-12-02)
    else:
        try: replayed = 'key' in json.load(open(os.path.join(WORK, name, 'pipe.json')))
        except (OSError, ValueError): replayed = False
    if not os.path.exists(rast) or not replayed:
        return [(name, 'capture', False, 'no stream: its replay failed or never ran')]
    lines, status = capcheck.check(rast, os.path.join(WORK, 'capcheck'))
    n = sum(1 for l in lines if ' same' in l or 'DIFFERS' in l)
    return [(name, 'capture', status == 0,
             '%d redraws the same as the straight run' % n if status == 0 else lines[-1])]

VOF_FORMATS = ('1025x768_60', '1200x900_72', '850x850_60',   # (IRIX 6.2's files: small pixels,
               '800x600_60', '640x480_60')                   # medium, large)

NO_FORMATS = 'no format files: tools/re/venicefiles.py extract --kind "video formats"'

def vof_file(name, release='6.2'):
    """SGI's video format file NAME.u of RELEASE, as tools/re/venicefiles.py extracted it into
    build/re/venice/files, or None."""
    try: ex = json.load(open(os.path.join(TRACES, 'venice', 'extracted.json'), encoding='utf-8'))
    except (OSError, ValueError): return None
    for e in ex:
        if e['path'].endswith('/dg2/vof/%s.u' % name) and e['release'] == release:
            f = os.path.join(TRACES, 'venice', 'files', e['sha256'][:12], name + '.u')
            if os.path.exists(f): return f
    return None

def bmp_rows(path):
    """A 24-bit BMP's width, height and rows, the top one first, each w * 3 bytes."""
    b = open(path, 'rb').read()
    off = int.from_bytes(b[10:14], 'little'); w = int.from_bytes(b[18:22], 'little')
    h = int.from_bytes(b[22:26], 'little'); row = (w * 3 + 3) & ~3
    return w, h, [b[off + (h - 1 - y) * row: off + (h - 1 - y) * row + w * 3] for y in range(h)]

def vof_check(ready=None):
    """Other video formats' displays (gfxview --vof: gfx/vof.asm vof_fits, present.comp): promG's
    stream drawn at each of VOF_FORMATS must show exactly the 1280x1024 screen's bottom-left W x H
    (display row r the raster's row H - 1 - r), its BMP W x H with rows padded to 4 bytes.  (promG has
    no cursor, whose place is the format's.)"""
    if ready is not None: ready.wait()
    out = os.path.join(WORK, 'vof'); os.makedirs(out, exist_ok=True)
    rast = os.path.join(WORK, 'promG', 'trace.rast')
    files = {n: vof_file(n) for n in VOF_FORMATS}
    if not os.path.exists(rast): return [('vof', 'screens', False, "no stream: promG's replay failed or never ran")]
    if not all(files.values()): return [('vof', 'screens', False, NO_FORMATS)]
    names = ('1280x1024',) + VOF_FORMATS
    with ThreadPoolExecutor(len(names)) as ex:
        list(ex.map(lambda n: draw(rast, '-W', os.path.join(out, n + '.bmp'), *cutdraw.view_args(files.get(n))), names))
    W, H, ref = bmp_rows(os.path.join(out, '1280x1024.bmp'))
    msgs, ok = [], True
    for n in VOF_FORMATS:
        w, h, rows = bmp_rows(os.path.join(out, n + '.bmp'))
        want = [r[:w * 3] for r in ref[H - h:]]
        size = os.path.getsize(os.path.join(out, n + '.bmp')) == 54 + ((w * 3 + 3) & ~3) * h
        same = sum(a != b for a, b in zip(rows, want))
        ok = ok and size and same == 0 and len(rows) == len(want)
        msgs.append('%s %dx%d %s' % (n, w, h, 'the same' if size and same == 0 else '%d rows differ%s' % (same, '' if size else ", the file's size wrong")))
    return [('vof', 'screens', ok, ', '.join(msgs) + ' as the 1280x1024 screen')]

DIAG = os.path.join(ROOT, 'build', 'diag62', 'usr', 'diags', 'RE', 'data', 'rm4', 'tbus_archive')

def rewritten(src, dst, *args):
    """rmcount.rewrite(src, dst, *args), dst kept while src and rmcount.py are the same files."""
    stamps = [(p, os.path.getsize(p), os.stat(p).st_mtime_ns) for p in (src, rmcount.__file__)]
    def make():
        rmcount.rewrite(src, dst, *args)
    if not os.path.exists(dst) and os.path.exists(dst + '.json'): os.remove(dst + '.json')
    kept(dst + '.json', repr((stamps, args)), make)

def rect(d, W, x, y, w, h):
    """The rows of a w x h rectangle at (x, y) of a frame buffer dump's pixels d, W pixels a row."""
    return [d[(yy * W + x) * 8:(yy * W + x + w) * 8] for yy in range(y, y + h)]

def zeros(d): return d == bytes(len(d))

# Formats past 1280 x 1024: each, the RM4s it's drawn on (two: 1600 x 1200 in small pixels; four:
# 1920 x 1080 in medium, the multisample store's 8 samples), SGI's stream that is moved into its
# new part and by how much, and how far LARGE_TRACE's GL window (LARGE_WINDOW: p.hi 1D's) moves.
LARGE_FORMATS = (('1600x1200_60', 2, ('2rm', 'linesmooth'), (960, 672), (896, 200)),
                 ('1920x1080_60', 4, ('4rm', 'linesmooth'), (1280, 544), (1240, 80)))
LARGE_TRACE = os.path.join(TRACES, 'shadow62.mpgtrace')
LARGE_WINDOW = (32, 480, 640, 512)

def vof_large_check(ready=None):
    """Formats past 1280 x 1024 in the raster models and the display (2026-12-09; docs/re-raster.md
    "Formats past 1280 x 1024"): at each of LARGE_FORMATS, promG's stream and one of SGI's, moved
    into the part of the screen that 1280 x 1024 doesn't have (rastmove.py), drawn the same by
    rerast and gfxview, plane by plane and as shown; promG's frame buffer the 1280 x 1024 one's in
    its bottom-left corner with nothing drawn outside it, and the moved stream's picture the unmoved
    one's."""
    if ready is not None: ready.wait()
    out = os.path.join(WORK, 'vof_large'); os.makedirs(out, exist_ok=True)
    promg = os.path.join(WORK, 'promG', 'trace.rast')
    if not os.path.exists(promg): return [('vof', 'large', False, "no stream: promG's replay failed or never ran")]
    def check(f):
        fmt, n, (rm, name), move, _ = f
        vof, gef = vof_file(fmt), os.path.join(DIAG, rm, name + '.gef')
        if not vof: return NO_FORMATS, ''
        if not os.path.exists(gef): return "no %s (IRIX 6.2's diagnostics)" % gef, ''
        tag = '%s_%s' % (rm, name)
        rast, moved = (os.path.join(out, '%s_%s' % (tag, s)) for s in ('a.rast', 'b.rast'))
        gef2rast.convert(gef, rast); rastmove.move(rast, moved, *move)
        with inproc.frames(6) as (pref, ref, pm, pv, mm, mv):
            for r, o in ((promg, pref), (rast, ref)):           # (as they are, at 1280 x 1024)
                ran(['rerast', r, '-', o, '--rms', n])
            for r, t, a, b in ((promg, 'promG_' + fmt, pm, pv), (moved, tag + '_' + fmt, mm, mv)):
                t = os.path.join(out, t)
                draw_both(r, a, b, n, vof, t + '.png', t + '.bmp')
                if not planes(a, b)[0]: return '%s: the models differ' % t, ''
                if imgcmp.compare(t + '.png', t + '.bmp')[0]: return '%s: the screens differ' % t, ''
            W, H, d = dump(pm); w = fb_band(W)
            Wp, Hp, p = dump(pref)
            for k in range(6):
                if rect(d, W, k * w, 0, 1280, 1024) != rect(p, Wp, k * 1280, 0, 1280, 1024):
                    return "%s: promG's corner isn't the 1280x1024 one's (band %d)" % (fmt, k), ''
                if not all(zeros(r) for r in rect(d, W, k * w + 1280, 0, w - 1280, 1024)) or not zeros(d[1024 * W * 8:]):
                    return '%s: promG drew outside 1280 x 1024' % fmt, ''
            W, H, d = dump(mm)
            _, _, p = dump(ref)
        dx, dy = move; cw, ch = min(1280, w - dx), min(1024, H - dy)
        for k in range(6):
            if rect(d, W, k * w + dx, dy, cw, ch) != rect(p, Wp, k * 1280, 0, cw, ch):
                return "%s: %s's moved picture isn't the unmoved one's (band %d)" % (fmt, name, k), ''
        new = sum(1 for k in range(6) for y, r in enumerate(rect(d, W, k * w, 0, w, H)) if not zeros(r[1280 * 8:] if y < 1024 else r))
        if not new: return '%s: %s drew nothing past 1280 x 1024' % (fmt, name), ''
        return None, "%s on %d RMs (%s/%s at +%d, +%d)" % (fmt, n, rm, name, dx, dy)
    with ThreadPoolExecutor(len(LARGE_FORMATS)) as ex: res = list(ex.map(check, LARGE_FORMATS))
    bad = [b for b, m in res if b]
    if bad: return [('vof', 'large', False, '; '.join(bad))]
    return [('vof', 'large', True, "promG's and SGI's streams drawn the same by both models, as at 1280x1024: " + ', '.join(m for b, m in res))]

def window_diff(a, b, win, move):
    """Two dumps' colours, both buffers', over the GL window win (x, y, w, h), in b moved by move ->
    (the pixels that differ, those that do by 16/4095 or more)."""
    Wa, _, A = dump(a); Wb, _, B = dump(b)
    x, y, w, h = win; n = big = 0
    for k in (0, 1):
        for p, q in zip(rect(A, Wa, k * fb_band(Wa) + x, y, w, h), rect(B, Wb, k * fb_band(Wb) + x + move[0], y + move[1], w, h)):
            if p == q: continue
            for i in range(0, len(p), 8):
                if p[i:i + 8] == q[i:i + 8]: continue
                u, v = struct.unpack_from('<4H', p, i), struct.unpack_from('<4H', q, i)
                n += 1; big += max(abs(u[c] - v[c]) for c in range(3)) >= 16
    return n, big

def vof_large_replays():
    """Formats past 1280 x 1024 through the pipe (2026-12-09): shadow62 (IRIX 6.2's shad with its
    three lights, at 1280 x 1024), its size and count words rewritten for each of LARGE_FORMATS and
    its GL window moved into the new part of the screen (rmcount.py), replayed at that size and
    count through venice JIT and venice HLE into gfxview.  At 7/8 of the trace (X's desktop, the
    lights' depth copies) the two give the same frame buffer, plane by plane; at its end shad's picture is the 1280 x 1024 one's: through venice JIT every pixel of both
    colour buffers, through venice HLE none 16/4095 or more off (its floats, at another place: 398
    pixels of each buffer, at most 6/4095, at 1600 x 1200)."""
    out = os.path.join(WORK, 'vof_large'); os.makedirs(out, exist_ok=True)
    size = os.path.getsize(LARGE_TRACE)
    cuts = [size * k // 8 // 8 * 8 for k in (7, 8)]
    runs = []
    for fmt, n, _, _, move in (('1280x1024', 1, None, None, (0, 0)),) + LARGE_FORMATS:
        trace, vof = LARGE_TRACE, None
        if fmt != '1280x1024':
            trace, vof = os.path.join(out, 'shadow62_%s.mpgtrace' % fmt), vof_file(fmt)
            if not vof: return [('vof', 'large replays', False, NO_FORMATS)]
            rewritten(LARGE_TRACE, trace, n, tuple(map(int, fmt.split('_')[0].split('x'))), move)
        for hle in (False, True): runs.append((fmt, n, trace, vof, hle))
    with inproc.frames(2 * len(runs)) as mems:
        fbs = {(r[0], r[4]): mems[2 * i:2 * i + 2] for i, r in enumerate(runs)}
        def replay(r):
            fmt, n, trace, vof, hle = r
            cutdraw.replay_draw(trace, cuts, hle, fbs[fmt, hle], bmp=False, vof=vof, rms=n, gw=False)
        with ThreadPoolExecutor(len(runs)) as ex: list(ex.map(replay, runs))
        msgs, ok = [], True
        for fmt, n, _, _, move in LARGE_FORMATS:
            both = fbcmp.same(fbs[fmt, False][0], fbs[fmt, True][0])
            j = window_diff(fbs['1280x1024', False][1], fbs[fmt, False][1], LARGE_WINDOW, move)
            h = window_diff(fbs['1280x1024', True][1], fbs[fmt, True][1], LARGE_WINDOW, move)
            ok = ok and both and j[0] == 0 and h[1] == 0
            msgs.append("%s on %d RMs: X's desktop %s in both modes, shad's picture at +%d, +%d %d pixels off through venice JIT, %d (%d by 16/4095 or more) through venice HLE"
                        % (fmt, n, 'the same' if both else 'DIFFERENT', move[0], move[1], j[0], h[0], h[1]))
        for (fmt, hle), t in fbs.items():
            for i, f in enumerate(t):
                if not ok: f.save(os.path.join(out, 'shadow62_%s_%s_%d.fb' % (fmt, 'hle' if hle else 'jit', i)))    # (to look at)
    return [('vof', 'large replays', ok, '; '.join(msgs))]

def imp_check():
    """The pixel size in the fill programs (raster.c and raster.asm imp_size): SGI's one-RM
    multisample test mstri (DIAG/1rm/mstri.gef: 640x480_60 in large pixels, 0x8001 = 0x40, a clear of
    words 1 and 4-6 on blocks 0-7, then a fill of the samples' words 31-49) drawn by both models
    (gfxview at 640x480_60, its multisample store that size), the same plane by plane; nothing outside
    640 x 480, and colour buffer 1 untouched (its layout 0x41DF, 8 samples, keeps them in the
    models' multisample stores, raster.c ms_fill; read as small pixels, as before 2026-12-07, its
    words were blocks 1-31's words 0-15, buffer 1's among them)."""
    gef = os.path.join(DIAG, '1rm', 'mstri.gef')
    if not os.path.exists(gef): return [('imp', 'pixel sizes', False, "no %s (IRIX 6.2's diagnostics)" % gef)]
    out = os.path.join(WORK, 'imp'); os.makedirs(out, exist_ok=True)
    rast, vof = os.path.join(out, 'mstri.rast'), vof_file('640x480_60')
    if not vof: return [('imp', 'pixel sizes', False, NO_FORMATS)]
    gef2rast.convert(gef, rast)
    with inproc.frames(2) as (mfb, vfb):
        ran(['rerast', rast, '-', mfb])
        draw(rast, '-F', vfb, '--vof', vof)
        same = fbcmp.same(mfb, vfb)
        w, h, px = dump(mfb); row = w * 8
    zero = bytes(row); outside = buf1 = 0          # (rows: raster order, row 0 the bottom)
    for y in range(h):
        q = px[y * row:(y + 1) * row]
        buf1 += q[1280 * 8:2560 * 8] != zero[:1280 * 8]
        if y >= 480: outside += q != zero
        else: outside += any(q[(b * 1280 + 640) * 8:(b + 1) * 1280 * 8] != zero[:640 * 8] for b in range(w // 1280))
    ok = same and outside == 0 and buf1 == 0
    return [('imp', 'pixel sizes', ok, 'mstri (large pixels): the models %s, %s outside 640 x 480, colour buffer 1 %s' % (
        'the same' if same else 'differ', 'nothing' if not outside else '%d rows drawn' % outside,
        'untouched' if not buf1 else 'drawn in %d rows' % buf1))]

VL3_TRACE = os.path.join(ROOT, 'build', 'vof', 'live', 'vl3', 'vl3.mpgtrace')
VL3_SHOT4 = 84802376                # (its shot 4: ogl's window, every test drawn)

def imp_gl_check():
    """GL's single-sample layout in large pixels (raster.c and raster.asm imp_size, 2026-12-07): live
    run vl3's trace (the Crimson, IRIX 6.2, --vof 640x480_60, recorded through venice JIT) cut at its
    shot 4, ogl's window with every test drawn in OpenGL's visual 0x58 (single-buffered, two aux
    buffers: 0x8005 = 0x4410, the accumulation in pixel words 13-15, the depth 16-17, the stencil 18),
    drawn by both models, the same plane by plane; the depth cleared over most of the window (the clears' 0x7F800000), and poffset's cell (cell 4, raster x 256-319, y
    96-159) as at 1280 x 1024 in gt6: a whole triangle, 2048 blue pixels (1024 and no depth cleared
    while the words past 15 were dropped, until 2026-12-07)."""
    out = os.path.join(WORK, 'imp'); os.makedirs(out, exist_ok=True)
    rast, vof = os.path.join(out, 'vl3s4.rast'), vof_file('640x480_60')     # (the format it was recorded in)
    if not vof: return [('imp', 'GL layout', False, NO_FORMATS)]
    cutdraw.replay(VL3_TRACE, rast, [VL3_SHOT4], False, gw=False)
    with inproc.frames(2) as (mfb, vfb):
        with ThreadPoolExecutor(1) as ex:
            m = ex.submit(ran, ['rerast', rast, '-', mfb])
            draw(rast, '-F', vfb, '--vof', vof)
            m.result()
        same = fbcmp.same(mfb, vfb)
        w, _, px = dump(mfb)
    def at(x, y): return struct.unpack_from('<4H', px, (y * w + x) * 8)
    cleared = sum(1 for y in range(96, 480) for x in range(512) if at(2560 + x, y)[:2] == (0, 0x7f80))
    blue = sum(1 for y in range(96, 160) for x in range(256, 320) if at(x, y)[:3] == (0, 0, 4095))
    ok = same and cleared * 2 > 512 * 384 and blue == 2048
    return [('imp', 'GL layout', ok, "vl3's ogl (0x8005 = 0x4410, large pixels): the models %s, the depth cleared at %d of "
             "the window's %d pixels, poffset's cell %d blue pixels (2048 wanted)" % (
             'the same' if same else 'differ', cleared, 512 * 384, blue))]

VL4_TRACE = os.path.join(ROOT, 'build', 'vof', 'live', 'vl4', 'vl4.mpgtrace')
VL4_IDEAS = 542583280               # (ideas_ogl's glClear: its 16-sample RGB 8/8/8 layout 0x4220 current)
# ms_check's commands (splice.py's script, tag first), before ideas_ogl's glClear: four quads in the
# window's lower half, then points and lines in its upper half, all in the back buffer, buffer 0
# (glDrawBuffer(BACK); until 2026-12-08 FRONT, which venice JIT drew into buffer 0 as well: in a
# multisample layout the models take the draw bank from 0x807C, which follows glReadBuffer, while
# glDrawBuffer moves 0x8040's bank: docs/re-raster.md "Multisampling", OPEN); last, in the upper
# half's right part, a strip of (0.2, 0.6, 1.0) and over it three quads: blended (SRC_ALPHA,
# ONE_MINUS_SRC_ALPHA) at alpha 0.6, under glColorMask(1, 0, 1, 1), and under logicop XOR (u.hi 43)
MS_SCRIPT = '''
8B 1;6B 1.0 0 0 0 0 1.0 0 0 0 0 1.0 0 0 0 0 1.0;8B 2;6B 1.0 0 0 0 0 1.0 0 0 0 0 1.0 0 0 0 0 1.0
99 B50;99 B71;99 BE2;99 B60;99 B44;99 BC0;99 B10;99 B20;F1 405;73 1.0 1.0 1.0 1.0
5B 0;F -0.95 -0.9 0;F -0.55 -0.9 0;F -0.55 -0.1 0;F -0.95 -0.9 0;F -0.55 -0.1 0;F -0.95 -0.1 0;8 0
97 0 0.3 0;98 80a0
5B 0;F -0.45 -0.9 0;F -0.05 -0.9 0;F -0.05 -0.1 0;F -0.45 -0.9 0;F -0.05 -0.1 0;F -0.45 -0.1 0;8 0
99 80a0;98 809e;73 1.0 1.0 1.0 0.25
5B 0;F 0.05 -0.9 0;F 0.45 -0.9 0;F 0.45 -0.1 0;F 0.05 -0.9 0;F 0.45 -0.1 0;F 0.05 -0.1 0;8 0
98 809f;98 BE2;A2 302 303
5B 0;F 0.55 -0.9 0;F 0.95 -0.9 0;F 0.95 -0.1 0;F 0.55 -0.9 0;F 0.95 -0.1 0;F 0.55 -0.1 0;8 0
99 809e;99 809f;99 BE2;73 1.0 1.0 1.0 1.0
AA 1.0;57 0;F -0.9 0.9 0;F -0.8 0.85 0;F -0.7 0.8 0;8 0
AA 4.0;57 0;F -0.5 0.8 0;F -0.3 0.75 0;8 0
A9 1.0;58 0;F -0.9 0.1 0;F 0.9 0.4 0;8 0
A9 3.0;58 0;F -0.9 0.6 0;F 0.9 0.45 0;8 0
73 0.2 0.6 1.0 1.0;5B 0;F 0.05 0.62 0;F 0.95 0.62 0;F 0.95 0.95 0;F 0.05 0.62 0;F 0.95 0.95 0;F 0.05 0.95 0;8 0
98 BE2;A2 302 303;73 1.0 0.0 0.2 0.6
5B 0;F 0.06 0.62 0;F 0.32 0.62 0;F 0.32 0.95 0;F 0.06 0.62 0;F 0.32 0.95 0;F 0.06 0.95 0;8 0
99 BE2;A4 1 0 1 1;73 1.0 1.0 0.0 1.0
5B 0;F 0.37 0.62 0;F 0.63 0.62 0;F 0.63 0.95 0;F 0.37 0.62 0;F 0.63 0.95 0;F 0.37 0.95 0;8 0
A4 1 1 1 1;143 6
5B 0;F 0.68 0.62 0;F 0.94 0.62 0;F 0.94 0.95 0;F 0.68 0.62 0;F 0.94 0.95 0;F 0.68 0.95 0;8 0
143 3
'''

# ms_check's second frame, the samples' tags (glTagSampleBufferSGIX: u.lo 85 {7, 0, 0}), by cells of
# 20 x 26 pixels from the window's lower left, five a row: in each a red quad at z -0.5 (cell 10: a
# red clear), under LESS, then what tag_script says; and the cell's colours, its left half's and its
# right half's, by SGI's rule (docs/re-raster.md "Multisampling": the models') and by venice HLE,
# which makes the samples' depth the farthest instead
TAG_CELLS = ('no tag', 'far quad', 'nearer over it', 'farther under it', 'GREATER', 'two halves', 'one half',
             'colour cleared', 'stencil kept', 'half the cell', 'masked over a clear', 'two frames')
RED, GREEN, BLUE, WHITE, HALF = (4095, 0, 0), (0, 4095, 0), (0, 0, 4095), (4095, 4095, 4095), 0x7f7
TAG_WANT = {0: (RED, RED), 1: (BLUE, BLUE), 2: (GREEN, GREEN), 3: (BLUE, BLUE), 4: (BLUE, BLUE),
            5: ((0, HALF, HALF),) * 2, 6: (RED, RED), 7: (GREEN, GREEN), 8: (BLUE, RED), 9: (BLUE, RED),
            10: ((4095, 0, 4095),) * 2, 11: (GREEN, GREEN)}
TAG_WANT_HLE = {**TAG_WANT, 6: ((HALF, 0, HALF),) * 2, 7: (BLUE, BLUE)}     # (docs/re-hle.md "Multisampling")

# ... and what it and the two after it begin with: no matrices, nothing enabled, BACK drawn into
MS_STATE = [c + ' 1.0 0 0 0 0 1.0 0 0 0 0 1.0 0 0 0 0 1.0' * (c == '6B') for c in ('8B 1', '6B', '8B 2', '6B')] + [
    '99 ' + c for c in ('B50', 'B71', 'BE2', 'B60', 'B44', 'BC0', 'B10', 'B20', 'B90', 'C11', '809E', '809F', '80A0')] + [
    'F1 405', 'A4 1 1 1 1']

def ms_box(c, half=False):
    """Cell c inside its edges (its left half): x, y, width and height in the window."""
    return c % 5 * 20 + 2, c // 5 * 26 + 2, 8 if half else 16, 22

def ms_quad(c, rgb, z, half=False, a=1.0):
    """The commands of a quad over that, its colour in 12 bits."""
    x, y, w, h = ms_box(c, half)
    x0, x1, y0, y1 = x / 50 - 1, (x + w) / 50 - 1, y / 40 - 1, (y + h) / 40 - 1
    return ['73 %.1f %.1f %.1f %.1f' % (*(v / 4095 for v in rgb), a), '5B 0'] + [
        'F %.6f %.6f %.2f' % (*p, z) for p in ((x0, y0), (x1, y0), (x1, y1), (x0, y0), (x1, y1), (x0, y1))] + ['8 0']

def tag_script():
    """The commands of ms_check's second frame (splice.py's script)."""
    cmds = MS_STATE + ['83 1', '88 4000 0.0 0.0 0.0 0.0', '89 1.0', '8A 0', '87 4500', '98 B71', '95 1']
    def quad(*a): cmds.extend(ms_quad(*a))
    def inside(c, cmd, half=False): cmds.extend(['C8 %x %x %x %x' % ms_box(c, half), '98 C11', cmd, '99 C11'])
    def tag(c, half=False): inside(c, '85 7 0 0', half)
    for c in range(len(TAG_CELLS)):
        if c != 10: quad(c, RED, -.5)
    quad(0, BLUE, .5)
    tag(1); quad(1, BLUE, .5)
    tag(2); quad(2, BLUE, .5); quad(2, GREEN, 0); quad(2, WHITE, .25)
    tag(3); quad(3, BLUE, .5); quad(3, WHITE, .8)
    cmds.append('95 4'); tag(4); quad(4, BLUE, -.8); quad(4, WHITE, -.9); cmds.append('95 1')
    tag(5); cmds.extend(['98 80A0', '97 0 0.5 0']); quad(5, BLUE, .5); cmds.append('97 1 0.5 0'); quad(5, GREEN, .6)
    tag(6); cmds.append('97 0 0.5 0'); quad(6, BLUE, .5); cmds.append('99 80A0')
    tag(7); cmds.append('88 4000 0.0 1.0 0.0 0.0'); inside(7, '87 4000'); quad(7, BLUE, .5)
    cmds.extend(['98 B90', 'A5 207 1 1', 'A6 1E01 1E01 1E01']); quad(8, RED, -.6, True)
    tag(8); cmds.extend(['A5 202 1 1', 'A6 1E00 1E00 1E00']); quad(8, BLUE, .5); cmds.append('99 B90')
    tag(9, True); quad(9, BLUE, .5)
    cmds.append('88 4000 1.0 0.0 0.0 0.0'); inside(10, '87 4000'); tag(10)
    cmds.append('A4 0 0 1 1'); quad(10, BLUE, .5); cmds.append('A4 1 1 1 1')
    tag(11); quad(11, BLUE, .5); tag(11); quad(11, GREEN, .8)
    return cmds

def place_script():
    """The commands of ms_check's third frame (splice.py's script): where a pixel covered in part takes
    its colour and its alpha (docs/re-raster.md "The colour of a pixel covered in part").  Shaded
    shapes over black, red 1.0 at some corners and 0.4 at the others, green the other way round, blue
    0.5: in the window's lowest 17 rows six triangles; in the next 17 (PLACE_BLEND) six flat red ones
    and over each the same one in green, blended, its alpha 1.0, 1.0 and 0.4; above them lines of
    widths 1 to 3, level, upright and slanted.  Just past a bright corner or edge a channel's plane is
    past 1.0."""
    cmds = MS_STATE + ['88 4000 0.0 0.0 0.0 0.0', '87 4000', '94 1', 'A2 302 303']
    def shape(begin, corners, *colours):
        cmds.append(begin)
        for (x, y), c in zip(corners, colours):
            cmds.extend(['73 %.1f %.1f %.1f %.1f' % c, 'F %.6f %.6f 0.0' % (x / 50 - 1, y / 40 - 1)])
        cmds.append('8 0')
    def tri(x, y, a): return [(x + 7.2 * math.cos(a + k * math.tau / 3), y + 7.2 * math.sin(a + k * math.tau / 3)) for k in range(3)]
    red, green, r, g, faint = (1.0, .4, .5, 1.0), (.4, 1.0, .5, 1.0), (1.0, .0, .0, 1.0), (.0, 1.0, .0, 1.0), (.0, 1.0, .0, .4)
    for k in range(6):
        shape('5B 0', tri(9 + 16.3 * k, 9.3, .21 * k), red, red, green)
        t = tri(9 + 16.3 * k, 25.7, .5 + .17 * k)
        shape('5B 0', t, r, r, r)
        cmds.append('98 BE2'); shape('5B 0', t, g, g, faint); cmds.append('99 BE2')
    for k in range(8):
        cmds.append('A9 %.1f' % (1 + k % 3))
        x, y = 3.13 + 12.27 * k, 38.31 + .37 * k
        for a, b, c, d in ((0, 0, 7.4, 0), (3.6, 10.9, 3.6, 4.2), (0, 15 + k, 9.5, 33 - 2 * k)):
            shape('58 0', ((x + a, y + b), (x + c, y + d)), red, green)
    return cmds
PLACE_BLEND = range(17, 34)

# ms_check's fourth frame, the buffers drawn and read: over FRONT (buffer 0, on display) in one colour and
# BACK in another, each cell a green quad of alpha 0.6, or a copy, and both buffers' colours in it after
# that by the GEs' rule (docs/re-raster.md "The draws' buffers"): what is drawn goes over the samples,
# which both have in common and which took one buffer's colour, the last one's in the program, and their
# average into each buffer named.  Blending is switched on before the buffers are named
BUF_F, BUF_B, BUF_MODES = (4095, 819, 0), (0, 819, 4095), (('FRONT', 0x404), ('BACK', 0x405), ('FRONT_AND_BACK', 0x408), ('NONE', 0), ('LEFT', 0x406))
BUF_CELLS = [n + o for o in ('', ' blended') for n, _ in BUF_MODES] + ['FRONT copied', 'BACK copied', 'masked', 'XOR']

def buf_want():
    """ms_check's fourth frame's cells -> [(FRONT's colour, BACK's)]."""
    mix = lambda d: tuple(.6 * s + .4 * v for s, v in zip(GREEN, d))
    def five(op): return [(op(BUF_F), BUF_B), (BUF_F, op(BUF_B)), (op(BUF_F),) * 2, (BUF_F, BUF_B), (op(BUF_F),) * 2]
    return five(lambda d: GREEN) + five(mix) + [(BUF_F,) * 2, (BUF_B,) * 2, ((0, BUF_F[1], 0),) * 2, (tuple(s ^ v for s, v in zip(GREEN, BUF_F)),) * 2]

def buf_script():
    """Its commands (splice.py's script)."""
    cmds = ['339 0 0'] + MS_STATE
    for buf, rgb in (('404', BUF_F), ('405', BUF_B)): cmds += ['F1 ' + buf, '88 4000 %.1f %.1f %.1f 1.0' % tuple(v / 4095 for v in rgb), '87 4000']
    for c, blend in ((0, []), (5, ['98 BE2', 'A2 302 303'])):
        cmds += blend
        for k, (_, mode) in enumerate(BUF_MODES): cmds += ['F1 %x' % mode] + ms_quad(c + k, GREEN, 0, a=.6)
    cmds.append('99 BE2')
    for c, read, draw in ((10, '404', '405'), (11, '405', '404')):
        x, y, w, h = ms_box(c)
        cmds += ['F2 ' + read, 'F1 ' + draw, 'F3 %.6f %.6f' % (x / 50 - 1, y / 40 - 1), '17C B 0', '17C D 0', '189 %x %x %x %x 0 0 F F' % (w, h, x, y), '1FF 0']
    cmds += ['F1 408', 'A4 1 0 1 1'] + ms_quad(12, GREEN, 0) + ['A4 1 1 1 1', '143 6'] + ms_quad(13, GREEN, 0) + ['143 3', 'F1 405', 'F2 405']
    return cmds

def ms_check():
    """Multisampling's masks, lines and points (raster.c's ms header, ms_px and ms_edge; raster.asm
    ms_ensure and ed_widen; raster.comp frag and ms_edge; 2026-12-07): MS_SCRIPT spliced into live
    run vl4's trace (the Crimson, IRIX 6.2, --vof 640x480_60, recorded through venice JIT) before
    ideas_ogl's glClear, its window (raster x 96-195, y 304-383) in the 16-sample RGB 8/8/8 layout
    0x4220 under COVGCtl 0x2A, run through venice JIT's GEs (getest -c, cut before a closing
    glSampleMaskSGIS(1.0)) and drawn by both models, the same plane by plane.  Over the black window's lower half four white quads: plain, all 16 samples (4095);
    under glSampleMaskSGIS(0.3), round(0.3 x 64) = 19 samples over the four masks, 4 where x and y
    are even, else 5 (the resolve 63 / 79 x 17: 1011 / 1268, RGB 8/8/8's 255 a sample); under
    SAMPLE_ALPHA_TO_MASK_SGIS with alpha 0.25 (1023 >> 8 = entry 3, 3 samples: 754); the same with
    SAMPLE_ALPHA_TO_ONE_SGIS and blending (white, the alpha 1 for the blend: 754).  In the upper
    half points of sizes 1 and 4 and lines of widths 1 and 3, each pixel any sample reaches (the
    bands widened) drawn with its samples inside the outline: partly covered pixels between black
    and white, where the model drew whole pixels until 2026-12-07.  To their right the fragment
    operations over the samples (raster.c imp_prog: in a multisample layout ge.u writes the program
    at 0x8040, where the models read 0x8044's until 2026-12-11 and drew it all unblended, unmasked
    and without the logic op; ms_ops).  And venice HLE's multisampling
    (gfx/hlegl.asm ms_on and ms_block, gl.vert ms_seg and ms_point, gl.frag's per-sample path;
    2026-12-08): the same trace through venice HLE (GETEST_HLE, GETEST_VOF: the store's size) into
    gfxview, the quads' pixels as above and every pixel of the window's colour venice JIT's model's
    within 16 / 4095 (equal 2026-12-08), where venice HLE drew it single-sampled before.  Then the
    same replays go on through tag_script into a second frame, the samples' tags (2026-12-22:
    ms_tags; nothing carried them out before, and Performer's viewer, which clears by them, drew
    each frame against the depth of all those before it), through place_script into a third
    (2026-12-27: ms_places) and through buf_script into a fourth (2027-01-01: ms_bufs)."""
    out = os.path.join(WORK, 'ms'); os.makedirs(out, exist_ok=True)
    rast, scr, rec = (os.path.join(out, f) for f in ('ms.rast', 'ms.txt', 'ms.rec'))
    vof = vof_file('640x480_60')                # (the format it was recorded in: the store)
    if not vof: return [('ms', 'masks', False, NO_FORMATS)]
    cmds = [c.strip() for l in MS_SCRIPT.strip().splitlines() for c in l.split(';') if c.strip()]
    open(scr, 'w', newline='\n').write('\n'.join(cmds) + '\n')
    ins = splice.script_records(scr)
    open(scr, 'w', newline='\n').write('97 0 1.0 0\n')
    end = splice.script_records(scr)
    frames = [ins]
    for script in tag_script, place_script, buf_script: frames.append(frames[-1] + end + splice.records(script()))
    with open(rec, 'wb') as f: f.write(frames[-1] + end)
    cut, sp = [VL4_IDEAS + len(f) for f in frames], (VL4_IDEAS, rec)
    with inproc.frames(12) as fb:
        (mfb, vfb, hfb), *rest = by = [fb[k:k + 3] for k in range(0, 12, 3)]        # (each frame's: the model's, venice JIT's, venice HLE's)
        with ThreadPoolExecutor(2) as ex:
            h = ex.submit(cutdraw.replay_draw, VL4_TRACE, cut, True, [f[2] for f in by], bmp=False, vof=vof, gw=False, splice=sp)
            cutdraw.replay(VL4_TRACE, rast, cut, False, gw=False, splice=sp)
            m = ex.submit(ran, ['rerast', rast, '-'] + [a for f in by for a in ('--cut', '-', f[0])])
            draw(rast, *(a for f in by for a in ('-F', f[1])), '--vof', vof)
            m.result(); h.result()
        return ms_models(mfb, vfb) + ms_ops_check(mfb, hfb) + ms_hle(hfb, mfb) + ms_tags(*rest[0]) + ms_places(*rest[1]) + ms_bufs(*rest[2])

MOL_TRACE = os.path.join(ROOT, 'build', 'ip25', 'run', 'mol1.trace')
MOL_CUT = 33027128                  # (a picture's glClear: the two before it, one a colour buffer)
MOL_LIT = 922803                    # (the molecule's pixels in each; 13 fewer until 2026-12-27: ms_places)
MOL_FAR = 4000                      # (venice HLE's pixels that may be 16 / 4095 or more off: 82 until 2026-12-27, when venice
                                    # JIT began to take the colour of a pixel covered in part at a sample inside, and venice
                                    # HLE didn't: 2 x 1,954 more, by the model drawn both ways, and just 4,000 in all on the
                                    # card that day; docs/re-hle.md "Known differences from the JIT")

def stereo_check():
    """A stereo window's layout (raster.c and raster.asm ms_layout; docs/re-raster.md "The layout",
    0x45A2: a 24-bit accumulation buffer in words 16-21, four 12-bit colour buffers of 4 samples
    from 22, the depth and stencil from 34, which OpenGL on IRIX 6.5.22 gives a stereo visual): the
    OpenGL Multipipe SDK's demo on an Onyx with four RM5s, recorded through venice JIT (2026-12-22),
    cut at a picture's glClear, the two before it each in a colour buffer over the whole screen.
    Run through venice JIT's GEs (getest -c) and drawn by both models, the same plane by plane,
    MOL_LIT pixels lit in each buffer (none until 2026-12-22: the models' rule for the samples'
    words didn't hold with a 24-bit accumulation buffer before them); and through venice HLE into
    gfxview, at most MOL_FAR pixels of the two buffers 16 / 4095 or more off the models'."""
    out = os.path.join(WORK, 'stereo'); os.makedirs(out, exist_ok=True)
    rast, args = os.path.join(out, 'mol1.rast'), cutdraw.view_args(None, 4, 5)
    with inproc.frames(3) as (mfb, vfb, hfb):
        with ThreadPoolExecutor(2) as ex:
            h = ex.submit(cutdraw.replay_draw, MOL_TRACE, [MOL_CUT], True, [hfb], bmp=False, rms=4, rmt=5, gw=False)
            cutdraw.replay(MOL_TRACE, rast, [MOL_CUT], False, rms=4, rmt=5, gw=False)
            m = ex.submit(ran, ['rerast', rast, '-', mfb] + args)
            draw(rast, '-F', vfb, *args)
            m.result(); h.result()
        same, msg = planes(mfb, vfb)
        lit = stereo_lit(mfb)
        n, far = window_diff(mfb, hfb, (0, 0, 1280, 1024), (0, 0))
    return [('ms', 'stereo', same and lit == [MOL_LIT] * 2 and far <= MOL_FAR,
             "a stereo window (0x8005 = 0x45A2, 4 samples), two pictures: the models %s, %d and %d pixels lit in "
             "the colour buffers (%d wanted); venice HLE's %d pixels off, %d by 16 / 4095 or more (at most %d)" % (
             'the same' if same else 'DIFFER (%s)' % msg, *lit, MOL_LIT, n, far, MOL_FAR))]

def stereo_lit(fb):
    """The screen's pixels that aren't black in a frame's colour buffers 0 and 1."""
    w, _, px = dump(fb)
    return [sum(1 for y in range(1024) for v in memoryview(px)[(y * w + 1280 * k) * 8:(y * w + 1280 * k + 1280) * 8].cast('Q')
                if v & 0xFFFFFFFFFFFF) for k in (0, 1)]

def ms_at(fb, buf=0):
    """A frame's colour buffer (raster coordinates) -> at(x, y) = (R, G, B)."""
    w, _, px = dump(fb)
    return lambda x, y: struct.unpack_from('<3H', px, (y * w + w // 6 * buf + x) * 8)

def ms_quads(at):
    """ms_check's four quads' pixels that aren't as the masks keep them (inside each quad's edges by
    two pixels), and the upper half's pixels partly and wholly covered by its lines and points."""
    def quad(x0, x1, want):
        return sum(at(x, y) != (want(x, y),) * 3 for y in range(310, 338) for x in range(x0, x1 + 1))
    bad = [quad(101, 114, lambda x, y: 4095), quad(126, 139, lambda x, y: 1011 if not (x | y) & 1 else 1268),
           quad(151, 164, lambda x, y: 754), quad(176, 189, lambda x, y: 754)]
    part = full = 0
    for y in range(344, 384):
        for x in range(96, 196):
            c = at(x, y)
            if c[0] == c[1] == c[2] and 0 < c[0] < 4095: part += 1
            elif c == (4095,) * 3: full += 1
    return bad, part, full

# ms_check's fragment operations: each quad's x range and what its pixels are (inside its edges by
# two pixels, rows 371-379), every sample the same: over the strip's (0x333, 0x999, 0xFFF), RGB
# 8/8/8's 0.2, 0.6 and 1.0, the source (4095, 0, 819) at alpha 0.6 = 2457 blended as (s a + d (4095
# - a)) / 4095, truncated, the samples' 8 bits widened (174, 61, 133: GL's 0.68, 0.24 and 0.52 of
# 255 within a step); (1.0, 1.0, 0.0) with green masked; (1.0, 1.0, 0.0) XOR the strip
MS_OPS = (('blend', 151, 159, (0xaea, 0x3d3, 0x858)), ('mask', 167, 174, (0xfff, 0x999, 0x000)),
          ('XOR', 182, 190, (0xccc, 0x666, 0xfff)))

def ms_ops(at):
    """ms_check's fragment operations' pixels that aren't as MS_OPS has them, one count a quad."""
    return [sum(at(x, y) != want for y in range(371, 380) for x in range(x0, x1 + 1)) for _, x0, x1, want in MS_OPS]

def ms_ops_check(mfb, hfb):
    """ms_check's blended, masked and XORed quads, drawn by venice JIT's model (mfb: the same as the
    other model's, ms_models) and by venice HLE (hfb)."""
    m, h = ms_ops(ms_at(mfb)), ms_ops(ms_at(hfb))
    ok = not any(m) and not any(h)
    say = lambda bad: ', '.join('%s %d of %d' % (o[0], n, 9 * (o[2] - o[1] + 1)) for o, n in zip(MS_OPS, bad))
    return [('ms', 'operations', ok, "the same window's fragment operations over the samples, pixels wrong: "
             "venice JIT %s; venice HLE %s" % (say(m), say(h)))]

def tag_wrong(at, want):
    """ms_check's second frame's cells with a pixel that isn't as want has it, inside each half's edges
    by a pixel -> [(the cell's name, how many, the first one's colour)]."""
    out = []
    for c, halves in want.items():
        x, y = 96 + c % 5 * 20 + 2, 304 + c // 5 * 26 + 2
        bad = [p for k, w in enumerate(halves) for v in range(y + 1, y + 21) for u in range(x + 8 * k + 1, x + 8 * k + 7)
               for p in (at(u, v),) if p != w]
        if bad: out.append((TAG_CELLS[c], len(bad), bad[0]))
    return out

def ms_tags(mtg, vtg, htg):
    """ms_check's second frame, by the two models (mtg, vtg) and by venice HLE (htg)."""
    same, m, h = fbcmp.same(mtg, vtg), tag_wrong(ms_at(mtg), TAG_WANT), tag_wrong(ms_at(htg), TAG_WANT_HLE)
    say = lambda bad: 'none' if not bad else ', '.join('%s (%d pixels, %s)' % b for b in bad)
    return [('ms', 'tags', same and not m and not h, "glTagSampleBufferSGIX in %d cells of the same window: the models %s; cells "
             "wrong: venice JIT %s; venice HLE %s" % (len(TAG_WANT), 'the same' if same else 'differ', say(m), say(h)))]

def place_wrong(at):
    """ms_check's third frame -> (its pixels whose colour no point of their shape has, the lit ones): red
    or green under half the blue or, where green is blended over red, green under half the red."""
    bad = lit = 0
    for y in range(80):
        for x in range(100):
            r, g, b = at(96 + x, 304 + y)
            bad += 2 * g < r if y in PLACE_BLEND else 2 * min(r, g) < b
            lit += (r, g, b) != (0, 0, 0)
    return bad, lit

def ms_places(mpl, vpl, hpl):
    """ms_check's third frame, by the two models and by venice HLE.  A plane past 4095 that wraps to 0
    shows in the pixel itself: raster.c and venice JIT had 139 such, the dark and yellow hairlines of
    a highlight's edge, until 2026-12-27, when they came to take the colour of a pixel whose middle is
    outside its shape at a sample inside; venice HLE clamps the middle's."""
    same, (m, lit), (h, hlit) = fbcmp.same(mpl, vpl), place_wrong(ms_at(mpl)), place_wrong(ms_at(hpl))
    return [('ms', 'colours', same and not m and not h and min(lit, hlit) > 1000, "shaded triangles, alpha and lines in the same "
             "window: the models %s; wrapped colours: venice JIT %d of %d pixels, venice HLE %d of %d" % (
             'the same' if same else 'DIFFER', m, lit, h, hlit))]

def buf_wrong(fb):
    """ms_check's fourth frame's cells that aren't buf_want's, inside their edges by a pixel (two steps of 8 bits
    at most) -> [(the cell's name, FRONT or BACK, its middle's colour)]."""
    out = []
    for buf, name in ((0, 'FRONT'), (1, 'BACK')):
        at = ms_at(fb, buf)
        for c, want in enumerate(buf_want()):
            x, y, w, h = ms_box(c)
            if any(abs(p - q) > 32 for v in range(y + 1, y + h - 1) for u in range(x + 1, x + w - 1) for p, q in zip(at(96 + u, 304 + v), want[buf])):
                out.append((BUF_CELLS[c], name, at(96 + x + w // 2, 304 + y + h // 2)))
    return out

def ms_bufs(mbf, vbf, hbf):
    """ms_check's fourth frame, by the two models and by venice HLE.  Until 2027-01-01 venice JIT and raster.c
    took one buffer for every draw, FRONT's went into BACK here, and a read took the draws' buffer."""
    same, m, h = fbcmp.same(mbf, vbf), buf_wrong(mbf), buf_wrong(hbf)
    say = lambda bad: 'none' if not bad else ', '.join('%s (%s %s)' % b for b in bad)
    return [('ms', 'buffers', same and not m and not h, "glDrawBuffer and glReadBuffer in %d cells of the same window: the models %s; "
             "cells wrong: venice JIT %s; venice HLE %s" % (len(BUF_CELLS), 'the same' if same else 'DIFFER', say(m), say(h)))]

def ms_models(mfb, vfb):
    """ms_check's frames drawn by the two models."""
    same = fbcmp.same(mfb, vfb)
    bad, part, full = ms_quads(ms_at(mfb))
    ok = same and not any(bad) and part > 0 and full > 0
    return [('ms', 'masks', ok, "vl4's ideas_ogl (0x4220, 16 samples): the models %s; quads' pixels wrong: plain %d, "
             "mask 0.3 %d, alpha to mask %d, and to one %d; lines and points: %d pixels partly covered, %d whole" % (
             'the same' if same else 'differ', bad[0], bad[1], bad[2], bad[3], part, full))]

def ms_hle(hfb, mfb):
    """ms_check's frame through venice HLE (hfb), against venice JIT's model's (mfb) in the window."""
    h, m = ms_at(hfb), ms_at(mfb)
    bad, part, full = ms_quads(h)
    n = n16 = 0
    for y in range(304, 384):
        for x in range(96, 196):
            a, b = h(x, y), m(x, y)
            if a != b:
                n += 1; n16 += max(abs(a[k] - b[k]) for k in range(3)) >= 16
    ok = not any(bad) and part > 0 and full > 0 and n16 == 0
    return [('ms', 'venice HLE', ok, "the same through venice HLE: quads' pixels wrong %d %d %d %d; lines and points: "
             "%d partly covered, %d whole; the window's colour against venice JIT's: %d pixels differ, %d by "
             "16 / 4095 or more" % (bad[0], bad[1], bad[2], bad[3], part, full, n, n16))]

# rp_check's points (docs/re/hle-irisgl.md "u.hi 07 (1 word): round multisampled points"): RP_POINTS
# white points a window, their sizes RP_SIZES in turn, each at a place from random.Random(the
# window's samples) in its NDC (2026-12-21's check on the graphics card, these points exactly),
# spliced into vl4 (RP_RUNS: the samples, the byte, OpenGL or IRIS GL, the window in raster x0, y0,
# x1, y1): IRIS GL's colour-index windows of 4 and 8 samples before their czclear, the first half
# of the points under subpixel(TRUE) and the rest under subpixel(FALSE), and ideas_ogl's RGB window
# of 16 before its glClear
RP_POINTS = 600
RP_SIZES = (0.5, 0.75, 1.0, 1.01, 1.02, 1.25, 1.5, 1.75, 1.85, 1.9, 1.95, 2.0, 2.1, 2.2, 2.25, 2.5, 2.75, 3.0,
            3.25, 3.3, 3.4, 3.5, 4.0, 5.0, 8.0)
RP_RUNS = ((4, 91500248, False, (32, 348, 156, 447)), (8, 92537488, False, (64, 316, 163, 415)),
           (16, VL4_IDEAS, True, (96, 304, 195, 383)))

def rp_script(n, ogl):
    """rp_check's commands for its window of n samples (splice.py's script) -> (them, the closing
    command after the cut): the identity matrices (u.lo 8B, 6B), white (cpack u.lo 22, glColor4f
    u.lo 73), u.hi 07 {1}, each point's size (pntsizef, glPointSize: u.lo AA) and the point alone
    (bgnpoint u.lo 01 or glBegin(POINTS) u.lo 57, v3f u.lo 0F, u.lo 08), u.hi 07 {0}; for OpenGL
    first what ms_check's quads have off (u.lo 99) and glDrawBuffer(BACK), glSampleMaskSGIS (u.lo 97)
    set again before and after; for IRIS GL subpixel (u.hi 3A).  Before them all, the kernel's
    commands for the GEs' memory the tables go in: 8 pool pages (p.hi 09 {0} to {7}) bound as the
    context's window 2 (p.hi 20 {0, 2, 8}), whose address SGI's round point routines take as their
    tables' (the context's + 0x6BA8: GE_PAGEKEY keeps window n's at + 0x6BA0 + 4n; vl4's own
    kernel sent such pairs for windows 0, 1 and 3, every one unmapped before the cuts).  Which
    window and how many pages IRIS GL's ioctl 0x272C asks for is INFERRED (no recording has it):
    the window is the one the routines read, the size libgl's 0x8000 bytes.  Without them the GEs
    build the tables over their own low memory (window 2 at 0) and venice JIT's never leave the
    routine (2026-12-22, the 159th point of 4 samples)."""
    rnd, I = random.Random(n), '1.0 0 0 0 0 1.0 0 0 0 0 1.0 0 0 0 0 1.0'
    cmds = ['309 %x' % k for k in range(8)] + ['320 0 2 8']
    cmds += ['8B 1', '6B ' + I, '8B 2', '6B ' + I]
    if ogl: cmds += ['99 ' + c for c in ('B50', 'B71', 'BE2', 'B60', 'B44', 'BC0', 'B10', 'B20')] + [
        'F1 405', '73 1.0 1.0 1.0 1.0', '97 0 0.5 0', '97 0 1.0 0']
    else: cmds.append('22 ffffffff')
    cmds.append('107 1')
    for i in range(RP_POINTS):
        if not ogl and i in (0, RP_POINTS // 2): cmds.append('13A %x' % (i == 0))
        mx, my = rnd.randrange(-1900, 1900), rnd.randrange(-1800, 1800)
        cmds += ['AA %.6f' % RP_SIZES[i % len(RP_SIZES)], '57 0' if ogl else '1 0',
                 'F %.9f %.9f 0.0' % (mx / 2048, my / 2048), '8 0']
    cmds += ['107 0'] + (['97 0 0.5 0', '97 0 1.0 0'] if ogl else [])
    return cmds, ['97 0 1.0 0' if ogl else '107 0']

def rp_compare(h, m, win):
    """Two frames (dump()s) in a window (raster x0, y0, x1, y1), colour buffer 0 as displayed (a
    colour-index pixel's index alone) -> (pixels, lit in each (a channel over 600 / 4095), pixels
    that differ, by 16 / 4095 or more, the first such, h's grey levels, its pixels between black and
    white)."""
    (w, _, a), (_, _, b) = h, m
    x0, y0, x1, y1 = win
    n = n16 = lh = lm = part = 0; first = None; levels = set()
    for y in range(y0, y1 + 1):
        for x in range(x0, x1 + 1):
            p, q = struct.unpack_from('<4H', a, (y * w + x) * 8), struct.unpack_from('<4H', b, (y * w + x) * 8)
            ci = p[3] & 1, q[3] & 1
            k = 1 if ci == (1, 1) else 3
            lh += max(p[:k]) > 600; lm += max(q[:k]) > 600
            if ci == (0, 0) and p[0] == p[1] == p[2]:
                levels.add(p[0]); part += 0 < p[0] < 4095
            d = 4096 if ci[0] != ci[1] else max(abs(p[i] - q[i]) for i in range(k))
            if d:
                n += 1
                if d >= 16:
                    n16 += 1
                    if first is None: first = '(%d, %d) %s, not %s' % (x, y, p[:k], q[:k])
    return (x1 - x0 + 1) * (y1 - y0 + 1), lh, lm, n, n16, first, len(levels), part

def rp_check():
    """Round multisampled points (u.hi 07, GE_MSPNTSHAPE; venice HLE's since 2026-12-21: hlegl.asm
    rp_kind and rp_build, gl.vert ms_point, gl.frag rp_mask; docs/re-raster.md "Round points"):
    rp_script's points in RP_RUNS' windows, each run through venice JIT's GEs (getest -c, cut before
    its closing command: SGI's microcode makes the footprints and their samples' masks) and drawn by
    both models, the same plane by plane, and through venice HLE into gfxview, every pixel of the
    window venice JIT's model's within 16 / 4095 (2026-12-21: every one the same; lit 1,326, 627 and
    3,601; the RGB window's in all 17 levels of 16 samples, 2,548 between black and white).  The
    GEs' tables go in window 2, which rp_script's paging commands map first (2026-12-22: venice
    JIT's GEs so draw what 2026-12-21's model drew with a table area given it by hand, every pixel
    the same).  Before 2026-12-21 venice HLE drew them square."""
    out = os.path.join(WORK, 'rp'); os.makedirs(out, exist_ok=True)
    vof = vof_file('640x480_60')                # (the format vl4 was recorded in: the store)
    if not vof: return [('rp', 'round points', False, NO_FORMATS)]
    def one(run):
        n, at, ogl, win = run
        cmds, close = rp_script(n, ogl)
        ins = splice.records(cmds)
        rec, rast = (os.path.join(out, 'rp%d.%s' % (n, e)) for e in ('rec', 'rast'))
        with open(rec, 'wb') as f: f.write(ins + splice.records(close))
        cut, sp = [at + len(ins)], (at, rec)
        with inproc.frames(3) as (mfb, vfb, hfb):
            with ThreadPoolExecutor(2) as ex:
                h = ex.submit(cutdraw.replay_draw, VL4_TRACE, cut, True, [hfb], bmp=False, vof=vof, gw=False, splice=sp)
                cutdraw.replay(VL4_TRACE, rast, cut, False, gw=False, splice=sp)
                m = ex.submit(ran, ['rerast', rast, '-', mfb])
                draw(rast, '-F', vfb, '--vof', vof)
                m.result(); h.result()
            return n, fbcmp.same(mfb, vfb), rp_compare(dump(hfb), dump(mfb), win)
    with ThreadPoolExecutor(len(RP_RUNS)) as ex: got = list(ex.map(one, RP_RUNS))
    same = all(g[1] for g in got)
    say, ok = [], True
    for n, _, (tot, lh, lm, d, d16, first, levels, part) in got:
        ok &= d16 == 0 and lh > 0 and (n < 16 or part > 0)
        say.append('%d samples, %d pixels: lit %d (venice JIT\'s %d), %d differ, %d by 16 / 4095 or more%s%s' % (
            n, tot, lh, lm, d, d16, ' (%s)' % first if first else '',
            ', %d between black and white in %d levels' % (part, levels) if n == 16 else ''))
    return [('rp', 'models', same, "vl4's windows of 4, 8 and 16 samples, %d round points each through venice JIT: "
             "the models %s" % (RP_POINTS, ', '.join('%d samples %s' % (g[0], 'the same' if g[1] else 'DIFFER') for g in got))),
            ('rp', 'venice HLE', ok, 'the same through venice HLE: ' + '; '.join(say))]

# sph_check's spheres (docs/re/hle-irisgl.md "Fast spheres: u.hi CC, D4, D3"), spliced into ideas1
# (IRIX 5.3's microcode, whose D3 draws both triangles) at SPH_AT, where its window (800 x 800 at
# raster (240, 112), SPH_WIN: RGB, zbuffer on, a layout the GEs take CC {1} in) is current: czclear
# (u.lo 85) to SPH_CLEAR's bytes and the far depth, a perspective (glFrustum(-1.2, 1.0, -0.9, 1.1,
# 2, 20), SPH_P) and a modelview turned and stretched (translate(0.3, -0.2, -8), rotate(30, (1, 1,
# 0.3)), scale(1.5, 1.25, 1.75): SPH_V; u.lo 8B, 6B column by column), the library's texture
# (sph_texel) loaded with u.hi 5F at bank 1, 0x10000 and bound with u.lo 6D (RGBA_8: 0x7200 = 9,
# 0x1003 = 4; point sampled, modulate), sphbgnbitmap (CC {1}), SPH_SPHERES in SPH_COLOURS
# (sphcolor, D4, at each change; sphdraw, D3: x, y, z, radius), sphendbitmap (CC {0}).  The last
# sphere is behind the eye (none), the white one cuts into the first, the others stand apart or in
# front of each other.  ideas1 draws into colour buffer 1 there (SPH_BUF: venice JIT's frame
# through rerast has the czclear's colour and the spheres in buffer 1, buffer 0 another of
# ideas1's frames; 2026-12-22)
IDEAS1_TRACE = os.path.join(TRACES, 'ideas1.mpgtrace')
SPH_AT, SPH_WIN, SPH_CLEAR = 177474656, (240, 112, 1039, 911), (0x20, 0x30, 0x40)
SPH_P = '1.8181819 0 0 0 0 2.0 0 0 -0.09090909 0.1 -1.2222222 -1.0 0 0 -4.4444447 0'
SPH_V = ('1.3951921 0.25178978 -0.48993963 0 -0.049568117 1.1626601 0.45636004 0 0.63890404 -0.57159626 1.5256406 0 '
         '0.3 -0.2 -8.0 1.0')
SPH_COLOURS = ((1.0, 0.5, 0.25), (0.2, 0.4, 1.0), (1.0, 1.0, 1.0))
SPH_SPHERES = ((0, 0.0, 0.0, 0.0, 0.5), (0, 1.0, 0.5, -0.5, 0.3), (0, -1.0, -0.8, 0.7, 0.25), (1, 0.3, -1.2, 1.0, 0.6),
               (1, -0.5, 1.1, -1.0, 0.4), (1, 1.6, 1.3, 0.9, 0.15), (2, 0.35, 0.3, 0.25, 0.4), (1, 0.0, 0.0, 9.0, 0.5))
SPH_TOL = 16                                    # (16 / 4095: the visible difference)
SPH_EPS = 1 / 16                                # (a texel: the device's interpolation either side)
SPH_BUF = 1                                     # (the colour buffer the spheres are drawn into)

def sph_texel(i, j):
    """libsphere's texel (i, j), row j from the bottom, as the test makes it (IRIX 6.2's libsphere.a's
    rule, docs/re/hle-irisgl.md "The library's picture") -> (R, G, B, A) bytes"""
    x, y = 2 * i / 255 - 1, 2 * j / 255 - 1
    if x * x + y * y > 0.9999: return (0, 0, 0, 0)
    h = math.sqrt(max(0.0, 1 - x * x - y * y))
    ndl = 0.5 * x + 0.5 * y + h / math.sqrt(2)
    r = min(max(2 * ndl * h - 1 / math.sqrt(2), 0.0), 1.0) ** 4 / 2
    return (int(r * 255), int((max(ndl, 0.0) + 0.2) / 1.2 / 2 * 255), int(h * 255), 255)

def sph_script(tex):
    """sph_check's commands (splice.py's script; tex: sph_texel's 65536 texels, row by row)"""
    hx = lambda ws: ' '.join('%x' % w for w in ws)
    load = [0] * 39                             # (u.hi 5F: texloadchk.py's form, plain-order bytes)
    load[2], load[3], load[5], load[6], load[7], load[8], load[9] = 1 << 20, 0x10000, 3, 256, 256, 1, 0x1400 | 7
    load[10:18] = [0, 0, 255, 255] + [0x3f800000] * 4
    load[23:27] = 4, 4, 2, 1
    load[28:35] = [3 << 28 | 0xffff, 0x08080808, 0x08080808] + [0x1111] * 4
    load[35:38] = len(tex), 255, 255
    bind = [1, 9, 0x3f800000, 0x3f800000, 4, 0x88, 0, 0, 0, 0, 0, 0x60, 1 << 20 | 0x10000] + [0] * 15 + [8, 0]
    cmds = ['85 4 %x 7fffffff' % (SPH_CLEAR[2] << 16 | SPH_CLEAR[1] << 8 | SPH_CLEAR[0]), '8B 1', '6B ' + SPH_P,
            '8B 2', '6B ' + SPH_V, '15F ' + hx(load + [r << 24 | g << 16 | b << 8 | a for r, g, b, a in tex]),
            '6D ' + hx(bind), '1CC 1']
    last = None
    for c, x, y, z, rad in SPH_SPHERES:
        if c != last: cmds.append('1D4 %r %r %r 1.0' % SPH_COLOURS[c]); last = c
        cmds.append('1D3 %r %r %r %r' % (x, y, z, rad))
    return cmds + ['1CC 0']

def sph_tail(rast, cuts):
    """A stream's records between getest -c's two cuts (their 0x09 marks: cut N before the trace's
    record byte / 8)."""
    d = open(rast, 'rb').read()
    at = []
    for n, b in enumerate(cuts):
        key = struct.pack('<II', 0x09000000 | n, b // 8)
        i = d.find(key)
        while i >= 0 and i % 8: i = d.find(key, i + 1)
        if i < 0: raise Failed('%s: no mark for its cut %d (byte %d)' % (rast, n, b))
        at.append(i)
    return d[at[0] + 8:at[1]]

def sph_jit(tail):
    """venice JIT's stream between the cuts -> each XY_Poly's passthroughs 0x800C-0x800F, as a sphere
    sends them (D4's colour, D3's depth and depth radius)."""
    pt, tris = {}, []
    for a, v in struct.iter_unpack('<II', tail):
        if a >> 24 != 0x0D: continue           # (a Triangle Bus word: getest -r's form)
        reg = a >> 16 & 0xff
        if reg == 0x7f: pt[a & 0xffff] = v
        elif reg == 0: tris.append(tuple(pt.get(r, 0) for r in (0x800c, 0x800d, 0x800e, 0x800f)))
    return tris

def sph_records(tail):
    """venice HLE's stream between the cuts -> its spheres in draw order (hlegl.asm sph_flush's GL
    records, [7] GL_F_SPH: six vertices a sphere, the square's lower left, lower right and upper
    right, then upper right, upper left and lower left): (the corners in raster pixels, from the
    viewport as the GEs make them, the texture coordinates of the first and third in texels, and the
    GL_V_SPH words: the depth (24 bits, signed), the depth radius, R | G << 12, B)."""
    f = lambda w: struct.unpack('<f', struct.pack('<I', w))[0]
    D, out, i = lay.DRAW_WORDS, [], 0
    while i + 8 <= len(tail):
        a = struct.unpack_from('<I', tail, i)[0]; k = a >> 24
        if k == 0x0c:
            cnt = a & 0xffffff
            w = struct.unpack_from('<%dI' % (cnt * D), tail, i + 8)
            j = 0
            while j < cnt:
                e = w[j * D:]
                ents = max(e[lay.GL_ENTS], 1) if e[0] == lay.DRAW_GL else 1
                if e[0] == lay.DRAW_GL and e[lay.GL_FLAGS] & lay.GL_F_SPH:
                    r = w[j * D:(j + ents) * D]
                    vx, vy, vw, vh = (f(r[lay.GL_VIEW + q]) for q in range(4))
                    vs = [r[r[lay.GL_VTX] + q * r[lay.GL_STRIDE]:][:r[lay.GL_STRIDE]] for q in range(r[lay.GL_VERTS])]
                    for s in range(0, len(vs) - 5, 6):
                        win = [(vx + (f(v[lay.GL_V_POS]) + 1) * vw / 2, vy + (f(v[lay.GL_V_POS + 1]) + 1) * vh / 2)
                               for v in vs[s:s + 6]]
                        v0, v2 = vs[s], vs[s + 2]
                        tc = tuple(f(v[lay.GL_V_TEX + q]) for v in (v0, v2) for q in range(2))
                        z, rz, rg, b = v0[lay.GL_V_SPH:lay.GL_V_SPH + 4]
                        out.append((win, tc, (z - (z >> 31 << 32), rz, rg, b)))
                j += ents
            i += 8 + cnt * D * 4
        elif k in (0x07, 0x0b): i += 8 + ((a & 0xffffff) + 1) // 2 * 8
        elif k in (0x0a, 0x0e): i += 16
        else: i += 8
    return out

def sph_pixel(sph, tex, x, y):
    """The colours gl.frag's sphere rule allows at raster pixel (x, y), drawn from the records' squares
    and words (sph_records) and the texels (tex): None for the colour there before; the texel at the
    pixel's middle (TX_POINT), or either where the middle is within SPH_EPS of a texel's edge; none
    where its alpha is 0; else the colour sphcolor x 2G / 4095 + 2R (12-bit G and R, x << 4 | x >> 4)
    rounded and the depth the middle's less B x the depth radius / 256; the nearest of them, or
    either where they are level (LEQUAL)."""
    cand, cx, cy = [], x + 0.5, y + 0.5
    for win, (s0, t0, s1, t1), (z24, rz, rg, b) in sph:
        (x0, y0), (x1, y1) = win[0], win[2]
        if not (x0 <= cx <= x1 and y0 <= cy <= y1): continue
        u, v = s0 + (cx - x0) / (x1 - x0) * (s1 - s0), t0 + (cy - y0) / (y1 - y0) * (t1 - t0)
        sc = rg & 0xfff, rg >> 12 & 0xfff, b & 0xfff
        here = set()
        for i in {min(max(math.floor(u + e), 0), 255) for e in (-SPH_EPS, SPH_EPS)}:
            for j in {min(max(math.floor(v + e), 0), 255) for e in (-SPH_EPS, SPH_EPS)}:
                R, G, B, A = tex[j * 256 + i]
                if not A: here.add(None); continue
                g2, r2 = 2.0 * (G << 4 | G >> 4) / 4095.0, 2.0 * (R << 4 | R >> 4)
                c = tuple(min(math.floor(sc[k] * g2 + r2 + 0.5), 4095) for k in range(3))
                here.add((z24 - ((rz >> 8) * B + (((rz & 255) * B) >> 8)), c))
        cand.append(here)
    out = set()
    def walk(k, best):
        if k == len(cand): out.add(best and best[1]); return
        for c in cand[k]:
            if c is None or best is not None and c[0] > best[0]: walk(k + 1, best)
            else:
                walk(k + 1, c)
                if best is not None and c[0] == best[0]: walk(k + 1, best)
    walk(0, None)
    return out

def sph_picture(frame, sph, tex):
    """venice HLE's frame (dump()) in SPH_WIN, colour buffer SPH_BUF, against sph_pixel's colours,
    the window's own colour SPH_CLEAR's -> (pixels, a sphere's surely, more than one colour allowed,
    wrong by SPH_TOL or more, the first such)."""
    w, _, px = frame
    w0 = SPH_BUF * fb_band(w)                   # (the buffer's band: fbcmp.py)
    x0, y0, x1, y1 = SPH_WIN
    bg = tuple(v << 4 | v >> 4 for v in SPH_CLEAR)
    n = drawn = amb = bad = 0; first = None
    for y in range(y0, y1 + 1):
        for x in range(x0, x1 + 1):
            ok = sph_pixel(sph, tex, x, y)
            got = struct.unpack_from('<3H', px, (y * w + w0 + x) * 8)
            n += 1; drawn += None not in ok; amb += len(ok) > 1
            if not any(max(abs(p - q) for p, q in zip(bg if c is None else c, got)) < SPH_TOL for c in ok):
                bad += 1
                if first is None: first = '(%d, %d) %s, not %s' % (x, y, got, ' or '.join(str(bg if c is None else c) for c in ok))
    return n, drawn, amb, bad, first

def sph_check():
    """Fast spheres (u.hi CC, D4, D3; venice HLE's since 2026-12-21: hlegl.asm hgl_sphmode, hgl_sphcolor,
    hgl_sphdraw, gl.frag's sphere path): sph_script's spheres run through venice JIT's GEs and through
    venice HLE (getest -c, cuts before and after them).  D3's arithmetic (CONFIRMED): each sphere
    venice HLE draws two triangles of venice JIT's (the GEs: XY_Polys), its depth, depth radius and
    colour words those triangles' passthroughs 0x800E, 0x800F and 0x800C-D bit for bit, its corners
    theirs within 1/512 pixel (rerast --polys on the stream between the cuts); the sphere behind the
    eye drawn by neither.  The picture (venice HLE's rule, the library's intent: a GUESS), drawn by
    gfxview: every pixel of the window within 16 / 4095 of a colour sph_pixel allows.  Before
    2026-12-21 venice HLE drew no spheres."""
    out = os.path.join(WORK, 'sph'); os.makedirs(out, exist_ok=True)
    jrast, hrast, jtail, rec = (os.path.join(out, f) for f in ('jit.rast', 'hle.rast', 'tail.rast', 'sph.rec'))
    tex = [sph_texel(i, j) for j in range(256) for i in range(256)]
    ins = splice.records(sph_script(tex))
    with open(rec, 'wb') as f: f.write(ins + splice.records(['8B 2']))
    cuts, sp = [SPH_AT, SPH_AT + len(ins)], (SPH_AT, rec)
    with inproc.frames(2) as (h0, hfb):       # (h0: the frame at the first cut, not looked at)
        with ThreadPoolExecutor(2) as ex:
            h = ex.submit(cutdraw.replay_draw, IDEAS1_TRACE, cuts, True, [h0, hfb], bmp=False, rast=hrast, gw=False, splice=sp)
            cutdraw.replay(IDEAS1_TRACE, jrast, cuts, False, gw=False, splice=sp)
            h.result()
        frame = dump(hfb)
    tail = sph_tail(jrast, cuts)
    with open(jtail, 'wb') as f: f.write(tail)
    polys = [l.split() for l in ran(['rerast', jtail, '-', '--polys']).stdout.splitlines() if l.startswith('poly ')]
    tris, sph = sph_jit(tail), sph_records(sph_tail(hrast, cuts))
    bad, worst = [], 0.0
    if not (len(tris) == len(polys) == 2 * len(sph) == 2 * (len(SPH_SPHERES) - 1)):
        bad.append('venice HLE %d spheres, venice JIT %d XY_Polys (%d decoded)' % (len(sph), len(tris), len(polys)))
    for k, (win, _, (z24, rz, rg, b)) in enumerate(sph[:len(tris) // 2]):
        p = tris[2 * k]
        jz, jrz = (p[2] & 0xff) << 16 | p[3] >> 16, p[2] >> 8
        c = (p[0] << 32 | p[1]) >> 16
        if tris[2 * k + 1] != p or (z24 & 0xffffff, rz, rg, b) != (jz, jrz, c & 0xffffff, c >> 24 & 0xfff):
            bad.append('sphere %d: depth %06x, radius %d, colour %06x %03x; the GEs\' %06x, %d, %06x %03x' % (
                k, z24 & 0xffffff, rz, rg, b, jz, jrz, c & 0xffffff, c >> 24 & 0xfff))
        for t, corners in ((2 * k, win[0:3]), (2 * k + 1, win[3:6])):
            if len(polys) <= t: continue
            if polys[t][2] != 'tri': bad.append('sphere %d triangle %d: rerast decodes no triangle' % (k, t & 1)); continue
            ge = sorted(zip(map(float, polys[t][3:9:2]), map(float, polys[t][4:9:2])))
            d = max(abs(g - h) for a, b2 in zip(ge, sorted(corners)) for g, h in zip(a, b2))
            worst = max(worst, d)
            if d >= 1 / 512: bad.append('sphere %d triangle %d: corners %s, the GEs\' %s' % (k, t & 1, sorted(corners), ge))
    n, drawn, amb, wrong, first = sph_picture(frame, sph, tex)
    return [('sph', 'GE words', not bad, "ideas1 (5.3's ge.u), %d spheres sent: venice HLE drew %d, venice JIT's GEs "
             "%d triangles; corners within %.5f pixel%s" % (len(SPH_SPHERES), len(sph), len(tris), worst,
             '; ' + '; '.join(bad[:4]) if bad else ', every depth, radius and colour word the same')),
            ('sph', 'venice HLE', wrong == 0 and drawn > 0, "the window's %d pixels: %d a sphere's, %d where the "
             "texel or depth leave two colours, %d wrong by 16 / 4095 or more%s" % (
             n, drawn, amb, wrong, ' (%s)' % first if first else ''))]

# rsub_check's squares: their glBlendFunc under FUNC_REVERSE_SUBTRACT_EXT (GL's enums; None: drawn
# without blending), a 4 x 2 grid in gt3's ogl copypixels cell, bottom row first, left to right;
# each square's colour RSUB_S, the ground RSUB_D (their 12-bit values as drawn: GL's (0.4, 0.2,
# 0.8, 0.25) and (0.6, 0.3, 0.1, 0.75)); the cell's square i at raster x 257 + 16 (i % 4), y 705
# + 16 (i // 4), 14 pixels a side (RSUB_CELL: the cell's corner, the scissor's (256, 64) in the
# window), each square's middle 8 x 8 checked
RSUB_SQUARES = (None, (0, 0x302), (0, 0x304), (0x302, 1), (0x304, 1), (0x303, 0x302), (0x305, 0x304), (1, 0))
RSUB_S, RSUB_D, RSUB_CELL = (1638, 819, 3276, 1023), (2457, 1229, 410, 3071), (256, 704)
RSUB_AT = '172:13'                              # (gt3's 13th glFinish: the copypixels cell's, as da1)

def rsub_factor(f, ch, s, d):
    """GL's blend factor f (an enum of RSUB_SQUARES') for channel ch (3: A) of s and d, of 4095."""
    return {0: 0, 1: 4095, 0x302: s[3], 0x303: 4095 - s[3], 0x304: d[3], 0x305: 4095 - d[3]}[f]

def rsub_want(sq):
    """A square's pixel by GL's arithmetic, RSUB_D df - RSUB_S sf over 4095, 0 if negative."""
    if sq is None: return RSUB_S
    f = lambda e, ch: rsub_factor(e, ch, RSUB_S, RSUB_D)
    return tuple(max(RSUB_D[ch] * f(sq[1], ch) - RSUB_S[ch] * f(sq[0], ch), 0) / 4095 for ch in range(4))

def rsub_check():
    """Reverse subtract's alpha factors (2026-12-11; raster.c blend_factor, docs/re-raster.md "Reverse
    subtract's operands"): the squares of RSUB_SQUARES spliced into gt3's state at the ogl copypixels
    cell's glFinish (IRIX 6.2 patch 2739's ge.u, an RGBA window with alpha planes, the cell's
    scissor on), run through venice JIT's GEs (getest -c, cut before a closing glBlendEquationEXT)
    and drawn by both models, the same plane by plane, each square's pixels (R, G, B and A) within
    1 / 4095 of GL's (the models truncate), and through venice HLE within 16 / 4095.  Until
    2026-12-11 the models drew SRC_ALPHA as DST_ALPHA and DST_ALPHA as SRC_ALPHA there: they read
    the factors' alpha operands exchanged under reverse subtract, as IRIX 5.3's ge.u sends them,
    while 6.2's rollups send them as under every other equation."""
    out = os.path.join(WORK, 'rsub'); os.makedirs(out, exist_ok=True)
    rast, scr, rec = (os.path.join(out, f) for f in ('rsub.rast', 'rsub.txt', 'rsub.rec'))
    cmds, blend = ['88 4000 0.6 0.3 0.1 0.75', '87 4000'], False
    for i, sq in enumerate(RSUB_SQUARES):
        if sq is None: cmds.append('99 BE2'); blend = False
        else:
            if not blend: cmds += ['98 BE2', 'A3 800B']; blend = True
            cmds.append('A2 %x %x' % sq)
        x0, y0 = -0.97 + 0.5 * (i % 4), -0.97 + 0.5 * (i // 4)
        cmds += ['73 0.4 0.2 0.8 0.25', 'F9 %.2f %.2f %.2f %.2f' % (x0, y0, x0 + 0.44, y0 + 0.44)]
    cmds += ['A2 1 0', '99 BE2']
    open(scr, 'w', newline='\n').write('\n'.join(cmds) + '\n')
    ins = splice.script_records(scr)
    open(scr, 'w', newline='\n').write('A3 8006\n')
    with open(rec, 'wb') as f: f.write(ins + splice.script_records(scr))
    at = hleprobe.where(READS_TRACE, RSUB_AT)
    cut, sp = [at + len(ins)], (at, rec)
    with inproc.frames(3) as (mfb, vfb, hfb):
        with ThreadPoolExecutor(2) as ex:
            h = ex.submit(cutdraw.replay_draw, READS_TRACE, cut, True, [hfb], bmp=False, gw=False, splice=sp)
            cutdraw.replay(READS_TRACE, rast, cut, False, gw=False, splice=sp)
            m = ex.submit(ran, ['rerast', rast, '-', mfb])
            draw(rast, '-F', vfb)
            m.result(); h.result()
        same = fbcmp.same(mfb, vfb)
        frames = [(n, dump(fb), tol) for n, fb, tol in (('the models', mfb, 1), ('venice HLE', hfb, 16))]
    say, ok = [], same
    for n, (w, _, px), tol in frames:
        bad, first = 0, None
        for i, sq in enumerate(RSUB_SQUARES):
            want = rsub_want(sq)
            x0, y0 = RSUB_CELL[0] + 16 * (i % 4) + 4, RSUB_CELL[1] + 16 * (i // 4) + 4
            for y in range(y0, y0 + 8):
                for x in range(x0, x0 + 8):
                    r, g, b, a = struct.unpack_from('<4H', px, (y * w + x) * 8)
                    got = (r, g, b, a >> 4)
                    if any(abs(got[ch] - want[ch]) > tol for ch in range(4)):
                        bad += 1
                        if first is None:
                            first = 'square %d %s: %s, not %s' % (i, sq, got, tuple(round(v) for v in want))
        ok &= not bad
        say.append('%s %d of %d pixels wrong%s' % (n, bad, 64 * len(RSUB_SQUARES), ' (%s)' % first if first else ''))
    return [('rsub', 'alpha factors', ok, "gt3's copypixels cell (6.2's ge.u) under reverse subtract with SRC_ALPHA "
             "and DST_ALPHA factors: the models %s; %s" % ('the same' if same else 'differ', '; '.join(say)))]

RMS_STREAMS = (('2rm', 'mstri', 2), ('2rm', 'linesmooth', 2), ('4rm', 'linesmooth', 4))
RMS_TRACE = os.path.join(ROOT, 'build', 're', 'shad62.mpgtrace')

def rms_models_check():
    """Two and four RM4s in the raster models (2026-12-09; docs/re-raster.md "Tiles, pixel sizes and
    the RM count"): SGI's two-RM streams mstri (1280 x 1024 in medium pixels, 0x8001 = 0x20: the
    multisample store's eight samples a pixel) and linesmooth, and the four-RM linesmooth (large
    pixels: the store's 16 samples, 320 MiB), each drawn by both models at its count (rerast and
    gfxview --rms: a fill's block 160 or 320 pixels), the same plane by plane."""
    out = os.path.join(WORK, 'rms'); os.makedirs(out, exist_ok=True)
    msgs, ok = [], True
    for rm, name, n in RMS_STREAMS:
        gef = os.path.join(DIAG, rm, name + '.gef')
        if not os.path.exists(gef): return [('rms', 'models', False, "no %s (IRIX 6.2's diagnostics)" % gef)]
        tag = rm + '_' + name
        rast = os.path.join(out, tag + '.rast')
        gef2rast.convert(gef, rast)
        with inproc.frames(2) as (mfb, vfb):
            draw_both(rast, mfb, vfb, n)
            eq = fbcmp.same(mfb, vfb)
        ok = ok and eq
        msgs.append('%s %s %s' % (rm, name, 'the same' if eq else 'DIFFER'))
    return [('rms', 'models', ok, ', '.join(msgs) + ' (both models at the stream\'s RM count)')]

def rast_words(rast, reg):
    """The values a raster stream (.rast) writes to passthrough reg, in order."""
    d = open(rast, 'rb').read()
    key, vals, i = struct.pack('<I', 0x0D7F0000 | reg), [], 0
    while True:
        i = d.find(key, i)
        if i < 0: return vals
        if i % 8 == 0: vals.append(struct.unpack_from('<I', d, i + 4)[0])
        i += 1

def rms_replay_check():
    """shad62 (IRIX 6.2's shad on the Crimson at 1280 x 1024: X, texture copies from the frame
    buffer, u.hi 60 / 83) rewritten for two and four RM4s (rmcount.py: its CP_INIT, GE_INIT,
    textport setup and X xinit words, the last two by the kernel's rule) and replayed at that count
    (getest GETEST_RMS) through venice JIT and venice HLE into gfxview --rms (2026-12-09): its
    frames at three cuts the same as one RM's, plane by plane (X's clears in medium and large
    pixels, ge.u's fills in blocks of 160 and 320 pixels); and venice JIT's GEs' words for the
    count: every write of 0x8001 0x20 and of 0x418B 8 on two RMs, 0x40
    and 4 on four (ge.u's start, the textport's setup and X's xinit, all at 1280 x 1024 here:
    docs/re-raster.md "How the pixel size reaches the raster"), where one RM's are 0 and 16."""
    out = os.path.join(WORK, 'rms'); os.makedirs(out, exist_ok=True)
    size = os.path.getsize(RMS_TRACE)
    cuts = [size * k // 8 // 8 * 8 for k in (3, 6, 8)]
    runs, words = [(hle, n) for n in (1, 2, 4) for hle in (False, True)], {}
    with inproc.frames(len(cuts) * len(runs)) as mems:
        fbs = {r: mems[len(cuts) * i:len(cuts) * (i + 1)] for i, r in enumerate(runs)}
        for n in (2, 4): rewritten(RMS_TRACE, os.path.join(out, 'shad62_r%d.mpgtrace' % n), n)
        def replay(r):
            hle, n = r
            rast = os.path.join(out, 'shad62_r%d.rast' % n) if n > 1 and not hle else None
            cutdraw.replay_draw(RMS_TRACE if n == 1 else os.path.join(out, 'shad62_r%d.mpgtrace' % n), cuts, hle, fbs[r],
                                bmp=False, rast=rast, rms=n, gw=False)
            if rast: words[n] = rast_words(rast, 0x8001), rast_words(rast, 0x418B)
        with ThreadPoolExecutor(len(runs)) as ex: list(ex.map(replay, runs))
        ok, msgs = True, []
        for hle in (False, True):
            for n in (2, 4):
                differ = sum(not fbcmp.same(a, b) for a, b in zip(fbs[hle, 1], fbs[hle, n]))
                ok = ok and differ == 0
                msgs.append('%s on %d RMs %s' % ('venice HLE' if hle else 'venice JIT', n,
                                                 'the same' if not differ else 'differs at %d of %d cuts' % (differ, len(cuts))))
        if not ok:                              # (to look at)
            for (hle, n), t in fbs.items():
                for i, f in enumerate(t): f.save(os.path.join(out, 'shad62_%s_r%d_%d.fb' % ('hle' if hle else 'jit', n, i)))
    want = {2: (0x20, 8), 4: (0x40, 4)}
    for n in (2, 4):
        px, tl = words[n]
        good = set(px) == {want[n][0]} and set(tl) == {want[n][1]}
        ok = ok and good
        msgs.append('the GEs on %d RMs 0x8001 %s, 0x418B %s%s' % (n, '/'.join('%x' % v for v in sorted(set(px))),
                                                               '/'.join('%d' % v for v in sorted(set(tl))), '' if good else ' (WRONG)'))
    return [('rms', 'replays', ok, 'shad62 at three cuts as on one RM: ' + ', '.join(msgs))]

OFF_STREAMS = (('1rm', 1), ('4rm', 4))          # images_off_check: img_x_prm_rm1's folders, their RMs
OFF_PROBES = (('im2', (-520, 0)), ('pz3', (0, -922)))   # and probes, how far each one's window moves

def image_spans(gef):
    """The image spans of one of SGI's streams (.gef), in order: [(row, x0, x1, how many rows, the
    scissor's first and last column, the Load Data words)], x signed (docs/re-raster.md
    "Coordinates")."""
    def x(v):
        v = (v & 0x1fff ^ 0x1000) - 0x1000
        return (v >> 4) * 10 + (v >> 1 & 7) * 2 + (v & 1)
    reg, spans, words = {}, [], None
    for line in open(gef, encoding='latin-1'):
        if line[:1] == '#' or not line.strip(): continue
        r, w = (int(v, 16) for v in line.split()[:2])
        reg[r] = w
        if r == 0x49 and words is not None: words.append(w)
        elif r == 0x03:
            words, clip = [], reg.get(0x4d, 0)
            spans.append((w >> 34 & 0xfff, x(w), x(w >> 13), reg.get(0x0f, 0) >> 19 or 1,
                          x(clip & 0xfff), x(clip >> 12 & 0xfff), words))
        elif r < 6: words = None                # (another primitive, or a texture's download)
    return spans

def wide_images(b):
    """One of SGI's streams as gef2rast.py converts it (bytes), with the image spans that start on
    the screen made to end 2,560 columns after they start: (the stream, how many)."""
    b, n = bytearray(b), 0
    for i in range(0, len(b), 16):
        a, v = struct.unpack_from('<II', b, i)
        if a == 0x0e000003 and not v & 0x1000:
            x1 = (v & 0x1fff) + 0x1000          # (256 groups of 10 columns)
            struct.pack_into('<I', b, i + 4, v & ~(0x1fff << 13) & 0xffffffff | x1 << 13); n += 1
    return bytes(b), n

def images_off_check():
    """Images that start off the screen: what reaches it is drawn (2026-12-10; docs/re-raster.md
    "Coordinates").  SGI's img_x_prm_rm1 at one and four RMs (OFF_STREAMS), whose image spans start as far
    left as x = -11: both models draw the same, and every pixel of those spans on the screen has
    in its stencil, which they write, its word's; and with the spans that start on the screen
    made to end 2,560 columns on, past column 2559 (wide_images), the same picture again, their
    words being as many as before.  And two probes with their windows moved from the
    start of their traces (rmcount.py; OFF_PROBES): im2 520 pixels left, its images across the
    left edge, and pz3 922 rows down, rows of its zoomed images reaching up over the bottom one:
    venice JIT's and venice HLE's scripts change as many pixels, and differ in no more than the
    probe's approval has."""
    out = os.path.join(WORK, 'off'); os.makedirs(out, exist_ok=True)
    msgs, ok = [], True
    for rm, n in OFF_STREAMS:
        gef = os.path.join(DIAG, rm, 'img_x_prm_rm1.gef')
        if not os.path.exists(gef): return [('images', 'off screen', False, "no %s (IRIX 6.2's diagnostics)" % gef)]
        rast = os.path.join(out, rm + '.rast')
        gef2rast.convert(gef, rast)
        wide = os.path.join(out, rm + '-wide.rast')
        with open(rast, 'rb') as f: b = f.read()
        b, spans = wide_images(b)
        with open(wide, 'wb') as f: f.write(b)
        seen = wrong = 0
        with inproc.frames(4) as (mfb, vfb, wmfb, wvfb):
            draw_both(rast, mfb, vfb, n)
            draw_both(wide, wmfb, wvfb, n)
            same = fbcmp.same(mfb, vfb)
            far = spans > 0 and fbcmp.same(mfb, wmfb) and fbcmp.same(vfb, wvfb)
            w, _, px = dump(vfb)
            for y, x0, x1, rows, c0, c1, words in image_spans(gef):
                if x0 >= 0: continue            # (word k is column x0 + k's)
                for c in range(max(c0, 0), min(c1, x1, x0 + len(words) - 1) + 1):
                    got = [px[((y + r) * w + 2 * fb_band(w) + c) * 8 + 4] for r in range(rows)]
                    seen += rows; wrong += sum(v != words[c - x0] & 0xff for v in got)
        ok = ok and same and far and seen > 0 and not wrong
        msgs.append("%s img_x_prm_rm1: the models %s, %d of %d pixels their words', %d spans 2,560 "
                    "wide %s" % (rm, 'the same' if same else 'DIFFER', seen - wrong, seen, spans,
                                 'the same' if far else 'DIFFER'))
    ents = {e['name']: e for e in hleprobe.read_list()}
    for name, move in OFF_PROBES:
        e = ents[name]
        if not hleprobe.here(e): msgs.append('%s skipped: no %s' % (name, e['trace'])); continue
        dst = os.path.join(out, name); os.makedirs(dst, exist_ok=True)
        own, (at, _), _ = hleprobe.spliced(e, dst)
        trace = os.path.join(dst, 'moved.mpgtrace')
        rewritten(own, trace, 1, None, move, at)
        res, _ = hleprobe.run_frame(e, dst, trace=trace)
        may = dict(t.split('=') for t in e['approved'].split())
        more = [k for k, v in res.items() if k not in ('jit', 'hle') and v > int(may.get(k, 0))]
        ok = ok and res['jit'] == res['hle'] > 0 and not more
        msgs.append('%s at %+d, %+d: %s' % (name, move[0], move[1], hleprobe.fmt(res)))
    return [('images', 'off screen', ok, '; '.join(msgs))]

def rm5_check():
    """rm5check.py's probes whose traces are here (docs/re-raster.md "Texture memory and the RM
    type")."""
    ents = {e['name']: e for e in hleprobe.read_list()}
    here = [ents[n] for n in rm5check.QUICK if os.path.exists(os.path.join(ROOT, ents[n]['trace']))]
    with ThreadPoolExecutor(len(here) or 1) as ex:      # (the probes at once)
        got = list(ex.map(lambda e: rm5check.run(e, False, quick=True), here))
    ok = all(not notes for _, notes in got)
    msgs = ['%s %s' % (e['name'], '; '.join(notes) if notes else 'the same') for e, (_, notes) in zip(here, got)]
    msgs += ['%s: no %s' % (n, ents[n]['trace']) for n in rm5check.QUICK if ents[n] not in here]
    return [('rm5', 'places', ok, ', '.join(msgs) + ' (each moved past an RM4\'s memory, on an RM5)')]

FLAGS = ('--no-r3k', '--no-inject', '--no-pipe', '--no-screen', '--no-capture', '--fresh')

def main(argv):
    global fresh
    odd = [a for i, a in enumerate(argv) if a.startswith('-') and a not in FLAGS and a != '--jobs'
           and not (a == '--approve' and i == 0)]
    if odd:                                     # (--help too: the full run, the graphics card in it,
        print(''.join(l[2:] or '\n' for l in open(__file__, encoding='utf-8').readlines()[2:5]), end='')
        return 2                                # starts only when nothing else is asked)
    if argv[:1] == ['--approve']:
        os.makedirs(APPROVED, exist_ok=True)
        for name in argv[1:]:
            png = os.path.join(WORK, name, 'model.png')
            h = screen_hash(png)
            shutil.copy(png, os.path.join(APPROVED, name + '.png'))
            write_hash(name, h)
            print('approved %s: %s' % (name, h))
        return 0
    jobs = 8
    if '--jobs' in argv:
        i = argv.index('--jobs'); jobs = int(argv[i + 1]); del argv[i:i + 2]
    flags = {a for a in argv if a.startswith('--')}
    fresh = inject.fresh = '--fresh' in flags
    names = [a for a in argv if not a.startswith('--')]
    ents = [e for e in read_corpus() if not names or e['name'] in names]
    injects = inject_checks() if '--no-inject' not in flags and not names else []
    captures = CAPTURE_TRACES if '--no-capture' not in flags and '--no-screen' not in flags else ()
    t0 = time.time(); results = []; took = []
    def timed(label, f, *a):
        t = time.time()
        try: return f(*a)
        except Failed as x: return [(label, 'failed', False, str(x))]
        except Exception as x:
            at = traceback.extract_tb(x.__traceback__)[-1]
            return [(label, 'crashed', False, '%r (%s line %d)' % (x, os.path.basename(at.filename), at.lineno))]
        finally: took.append((time.time() - t, label))
    # the r3k checks and the traces on --jobs workers; beside them from the start the injected
    # checks, and each capture check once its trace's replay is done (or found in the cache)
    readies = {e['name']: threading.Event() for e in ents if e['name'] in captures}
    with ThreadPoolExecutor(max_workers=jobs + 1) as ex, \
         ThreadPoolExecutor(max_workers=max(1, len(injects) + len(captures) + 15)) as side:
        ifuts = [side.submit(timed, f.__name__, f) for f in injects]
        futs = [ex.submit(timed, 'r3k', r3k_checks)] if '--no-r3k' not in flags and not names else []
        tfuts = {e['name']: ex.submit(timed, e['name'], check_trace, e, '--no-pipe' not in flags,
                                      '--no-screen' not in flags, readies.get(e['name']))
                 for e in sorted(ents, key=lambda e: (e['name'] not in readies, -trace_size(e)))}
        # (the captures' traces first, which their checks wait on, then the largest, the longest)
        cfuts = [side.submit(timed, n + ' capture', capture_check, n, readies.get(n)) for n in captures]
        if 'promG' in readies: cfuts.append(side.submit(timed, 'vof', vof_check, readies['promG']))
        if all(n in readies for n in CAPTURE_TRACES):
            cfuts.append(side.submit(timed, 'two pipes', two_pipes_check, *(readies[n] for n in CAPTURE_TRACES)))
        if '--no-pipe' not in flags and not names:
            cfuts += side.submit(timed, 'twin', twin_check), side.submit(timed, 'vertices', lambda: list(vertchk.check()))
        if '--no-screen' not in flags and not names:
            cfuts.append(side.submit(timed, 'imp', imp_check))
            if os.path.exists(VL3_TRACE): cfuts.append(side.submit(timed, 'imp gl', imp_gl_check))
            if os.path.exists(VL4_TRACE): cfuts.append(side.submit(timed, 'ms', ms_check))
            if os.path.exists(MOL_TRACE): cfuts.append(side.submit(timed, 'ms stereo', stereo_check))
            if os.path.exists(READS_TRACE): cfuts.append(side.submit(timed, 'rsub', rsub_check))
            if os.path.exists(VL4_TRACE): cfuts.append(side.submit(timed, 'rp', rp_check))
            if os.path.exists(IDEAS1_TRACE): cfuts.append(side.submit(timed, 'sph', sph_check))
            if os.path.exists(msways.TRACE): cfuts.append(side.submit(timed, 'ms two ways', msways.check))
            if 'promG' in readies: cfuts.append(side.submit(timed, 'vof large', vof_large_check, readies['promG']))
            if os.path.exists(LARGE_TRACE): cfuts.append(side.submit(timed, 'vof large replays', vof_large_replays))
            cfuts.append(side.submit(timed, 'rms models', rms_models_check))
            if os.path.exists(RMS_TRACE): cfuts.append(side.submit(timed, 'rms replays', rms_replay_check))
            cfuts.append(side.submit(timed, 'images off', images_off_check))
            if os.path.exists(READS_TRACE): cfuts.append(side.submit(timed, 'rm5', rm5_check))
        try:
            for f in futs + [tfuts[e['name']] for e in ents] + ifuts + cfuts: results += f.result()
        except KeyboardInterrupt: os._exit(130)     # (now: the pools would wait for their threads)
    bad = 0
    for name, what, ok, msg in results:
        print('%-4s %-10s %-18s %s' % ('PASS' if ok else 'FAIL', name, what, msg))
        bad += not ok
    print('%d checks, %d failed, %.0f s' % (len(results), bad, time.time() - t0))
    print('longest: ' + ', '.join('%s %.0f s' % (l, t) for t, l in sorted(took, reverse=True)[:6]))
    if inproc.broken:                           # (a stopped drawing's threads may not end)
        print('nothing more was drawn after: %s' % inproc.broken)
        sys.stdout.flush(); os._exit(1)
    return 1 if bad else 0

if __name__ == '__main__':
    sys.exit(main(sys.argv[1:]))
