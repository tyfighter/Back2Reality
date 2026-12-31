# cutdraw.py -- many frames from one replay and one draw, for tools/re/hlesweep.py, ntgold.py,
# hleprobe.py, regress.py and tools/gltest/check.py (2026-12-02).  getest -c replays a trace with a
# cut at each byte asked (just before the first tagged FIFO store at or after it: gfx/pipe.asm
# pipe_cut) and gfxview draws the stream, writing each cut's frame when it reaches the cut's 0x09
# record (-F, and the screen as shown, -W).  Both run in this process (inproc.py: one Vulkan
# device for every draw, under the validation layer with BREAK and sync, no window), the stream
# going from one to the other through a pipe, so the replay and the draw run at once, the slower
# setting the pace, and nothing goes to disk (dm1's streams are 2.3 GB through venice JIT and 6.1
# GB through venice HLE).  With rast it goes through that file instead, which is kept (for rerast,
# or another look).
#
# gw: the GEs run on threads of their own (GETEST_GW: the same stream), but for hleprobe.py's and
# regress.py's replays (gw=False): many at once, the workers mostly wait for sends, spinning, and
# qt3's replay to li6 took 1.6 s and 9-10 s of CPU with them, 1.2 s and 1.2 s without (2026-12-04).
# vof: the video format file the trace ran in (SGI's dg2/vof/*.u), for both: gfxview's --vof (its
# display and multisample store) and getest's GETEST_VOF (the store's size in venice HLE's
# multisampled records, gfx/hlegl.asm ms_on); a trace doesn't record its format (2026-12-08).
# rms: the count of RM4s the trace is to run on (1, 2 or 4), for both: gfxview's --rms and getest's
# GETEST_RMS (regress.py's rms_replay_check, a trace rewritten by rmcount.py; 2026-12-09); a trace
# doesn't record its count either.  rmt: the RMs' type, 4 or 5 (an RM5's texture memory), for both:
# gfxview's --rmtype and getest's GETEST_RMTYPE (rm5check.py; 2026-12-12), nor that.  splice: (byte,
# file), getest's GETEST_SPLICE: the trace up to that byte, then the file's records (hleprobe.py's
# probes).
import os, re, subprocess, sys
sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
import inproc
from inproc import Failed

CUT = re.compile(r"getest: cut (\d+) at byte (\d+) \(asked (\d+)\)(.*)")

def tail(log, n=400):
    """A failed run's log for its message: its last n characters, or from getest's crash report on
    (gfx/test/getest.asm crash_report: where a fault was, which thread, the stack's addresses in
    getest; 2026-12-04, for the intermittent access violations under load)."""
    i = log.find('getest: crashed')
    return log[i:] if i >= 0 else log[-n:]

def getest_env(hle, gw=True, vof=None, rms=None, splice=None, rmt=None, **more):
    """getest's variables for a replay (inproc.run's env): this process's own of the same names
    count only where this doesn't set them.  more: others, by name (GETEST_...)."""
    env = {k: v for k, v in os.environ.items() if k.startswith('GETEST_')
           and k not in ('GETEST_GW', 'GETEST_HLE', 'GETEST_VOF', 'GETEST_RMS', 'GETEST_RMTYPE', 'GETEST_SPLICE')}
    env['GETEST_NOLOG'] = '1'
    if gw: env['GETEST_GW'] = '1'
    if hle: env['GETEST_HLE'] = '1'
    if vof: env['GETEST_VOF'] = vof
    if rms: env['GETEST_RMS'] = str(rms)
    if rmt: env['GETEST_RMTYPE'] = str(rmt)
    if splice: env['GETEST_SPLICE'] = '%d,%s' % splice
    env.update(more)
    return env

def view_args(vof, rms=None, rmt=None):
    return (['--vof', vof] if vof else []) + (['--rms', str(rms)] if rms else []) + (['--rmtype', str(rmt)] if rmt else [])

def cuts(log, n):
    """getest's log (stderr) -> {cut N: (byte used, byte asked, the rest of its line)}."""
    used = {}
    for line in log.splitlines():
        m = CUT.match(line)
        if m: used[int(m.group(1))] = (int(m.group(2)), int(m.group(3)), m.group(4).strip(', '))
    if len(used) != n: raise Failed('getest -c made %d of %d cuts' % (len(used), n))
    return used

def replay(trace, rast, bytes_, hle, vof=None, rms=None, gw=True, splice=None, timeout=300, stdout=None, rmt=None):
    """getest -c TRACE RAST BYTES, the stream to a file (or, RAST '-', to stdout) -> cuts()."""
    try: r = inproc.run(['getest', '-c', trace, rast, ','.join(map(str, bytes_))],
                        env=getest_env(hle, gw, vof, rms, splice, rmt), stdout=stdout, timeout=timeout)
    except subprocess.TimeoutExpired: raise Failed('getest -c took over %d s' % timeout)
    if r.returncode: raise Failed('getest -c failed (exit %x): %s' % (r.returncode, tail(r.stdout + r.stderr)))
    return cuts(r.stderr, len(bytes_))

def replay_draw(trace, bytes_, hle, fbs, bmp=True, rast=None, timeout=300, vof=None, rms=None, gw=True, splice=None,
                rmt=None):
    """The replay into gfxview: fbs[N], a file or an inproc.Mem (and, with bmp, the screen to the
    file's .bmp), written at cut N -> cuts().  Through a pipe, or rast kept."""
    args = ['gfxview', rast or '-']
    for fb in fbs:
        if isinstance(fb, inproc.Mem): fb.clear()
        else:                                   # (gfxview writes every -F, at its cut or the end)
            for f in (fb, fb[:-3] + '.bmp'):
                if os.path.exists(f): os.remove(f)
        args += ['-F', fb] + (['-W', fb[:-3] + '.bmp'] if bmp else [])
    args += ['-q'] + view_args(vof, rms, rmt)
    used = []
    def feed(h=None): used.append(replay(trace, rast or '-', bytes_, hle, vof, rms, gw, splice, timeout, h, rmt))
    if rast: feed()
    v = inproc.view(list(map(str, args)), feed=None if rast else feed, timeout=timeout)
    if v.returncode: raise Failed('gfxview failed (exit %x): %s' % (v.returncode, (v.stdout + v.stderr)[-400:]))
    return used[0]
