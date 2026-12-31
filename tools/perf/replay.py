# tools/perf/replay.py TRACE [--rec TAG] [--runs N] [--exe GETEST] [--dump]: the offline benchmark.
#
# Replays an MPG trace (b2r -g) through the pipe with getest -t and nothing logged
# (GETEST_NOLOG, as the GEs run live), N times (default 3), and prints each run's seconds and the
# counters of the last (GETEST_PSTAT: packets, GE units, GEF words, raster records, the GE runs'
# share).  No Vulkan: this is the pipe's CPU work alone, on one thread.
#
# With --rec TAG, TAG being the tools/perf/run.sh run that recorded TRACE (with its timeline, -L):
# the pipe's offline time per guest swap over the recording's steady part, from 10 s after the
# "demos" stamp to the "steady" stamp (tools/perf/trace3d.txt).  The two timelines share an axis,
# the number of FIFO stores so far: the recording's swaps carry it (it ran the pipe on its own
# thread's side, -g), and the replay logs it every 4096 stores with its time (GETEST_TL).  So the
# replay's seconds between the stores of the first and last swap in the window, over the swaps
# between, is "pipe ms per swap, offline", which docs/tuning.md goes by.
#
# With --dump, first the profiling image's pass 1 (docs/re-ge.md "Profiling the GEs"): the
# replay records its GE blocks (GETEST_GEDUMP) to build/perf/aot_NAME.dump, and the commands for the
# rest are printed: build.ps1 -Aot links getest_aot.exe with that image (an image matched to the
# trace, so uProf sees the GE code), then --exe build/getest_aot.exe replays under
# scripts/uprof.ps1.  (Not run from here: a build writes build/, which no live run may share.)
#
# Written for Phase 0 (2026-11-09).
import os, re, struct, subprocess, sys, time, bisect

def timeline(path):
    d = open(path, 'rb').read()
    magic, ver, ncpu, npipe, dcpu, dpipe, hz, tsc0 = struct.unpack_from('<4sIIIIIQQ', d, 0)
    assert magic == b'PSTL', path
    ev = [struct.unpack_from('<QIHBB', d, 64 + 16 * i) for i in range(ncpu + npipe)]
    sec = lambda tsc: (tsc - tsc0) / float(hz)
    return [(sec(e[0]), e[1], e[2], e[3]) for e in ev]      # (seconds, value, aux, kind)

def main():
    a = sys.argv[1:]
    trace = a[0]
    rec = a[a.index('--rec') + 1] if '--rec' in a else None
    runs = int(a[a.index('--runs') + 1]) if '--runs' in a else 3
    exe = os.path.abspath(a[a.index('--exe') + 1] if '--exe' in a else 'build/getest.exe')
    base = os.path.splitext(os.path.basename(trace))[0]
    out = 'build/perf/replay_%s.bin' % base
    rtl = 'build/perf/rtl_%s.bin' % base
    if '--dump' in a:
        dump = 'build/perf/aot_%s.dump' % base
        env = dict(os.environ, GETEST_NOLOG='1', GETEST_GEDUMP=os.path.abspath(dump))
        r = subprocess.run([exe, '-t', trace, out], env=env, capture_output=True, text=True, errors='replace')
        print('%s: the GE blocks to %s (getest exit %d).  Then, with no emulator running:' % (trace, dump, r.returncode))
        print('  powershell -NoProfile -ExecutionPolicy Bypass -File build.ps1 -Aot %s' % dump)
        print('  python tools/perf/replay.py %s --exe build/getest_aot.exe --runs 20   (and meanwhile:)' % trace)
        print('  powershell -File scripts/uprof.ps1 -Name replay_%s -Proc getest_aot -Seconds 30' % base)
        return
    times = []
    for i in range(runs):
        env = dict(os.environ, GETEST_NOLOG='1', GETEST_PSTAT='1', GETEST_TL=os.path.abspath(rtl))
        t0 = time.perf_counter()
        r = subprocess.run([exe, '-t', trace, out], env=env, capture_output=True, text=True, errors='replace')
        times.append(time.perf_counter() - t0)
        if r.returncode:
            print('getest exit %d' % r.returncode)
    print('%s: replay %s s (%d runs; median %.2f)' % (trace, ' '.join('%.2f' % t for t in times), runs, sorted(times)[runs // 2]))
    text = r.stdout + r.stderr
    for l in text.splitlines():
        if l.startswith('pstat pipe') or l.startswith('pstat ge') or l.startswith('pstat cpu side'):
            print('  ' + l[:230])
    kv = dict(re.findall(r'([a-z_]+) ([\d.]+)', ' '.join(l for l in text.splitlines() if l.startswith('pstat pipe'))))
    if kv.get('packets'):
        print('  units a packet %.0f; GE runs %.0f%% of the replay (sampled)'
              % (float(kv['units']) / float(kv['packets']), 100 * float(kv.get('ge', 0)) / float(kv.get('wall', 1))))
    if not rec:
        return
    st = {}
    for l in open('build/run/drive_stamps_%s.txt' % rec):
        t, n = l.split(None, 1); st[n.strip()] = float(t)
    lo, hi = st['demos'] - st['start'] + 10, st['steady'] - st['start']
    ev = timeline('build/perf/tl_%s.bin' % rec)
    sw = [(t, v) for t, v, aux, k in ev if k == 3 and lo <= t <= hi]
    if len(sw) < 2:
        print('  --rec %s: %d swaps in %.0f-%.0f s: too few' % (rec, len(sw), lo, hi)); return
    rp = [(v, t) for t, v, aux, k in timeline(rtl) if k == 1]
    iv = [p[0] for p in rp]
    sw = [x for x in sw if iv and iv[0] <= x[1] < iv[-1]]           # (inside the replay's checkpoints)
    if len(sw) < 2:
        print('  --rec %s: too few swaps inside the replay checkpoints' % rec); return
    f0, f1 = sw[0][1], sw[-1][1]
    def at(idx):                                         # the replay's time at store idx
        k = bisect.bisect_right(iv, idx) - 1
        if k < 0 or k + 1 >= len(rp):
            return None
        (i0, t0), (i1, t1) = rp[k], rp[k + 1]
        return t0 + (t1 - t0) * (idx - i0) / float(i1 - i0)
    r0, r1 = at(f0), at(f1)
    if r0 is None or r1 is None:
        print('  --rec %s: the window\'s stores (%d-%d) are outside the replay\'s checkpoints' % (rec, f0, f1)); return
    n = len(sw) - 1
    live = sw[-1][0] - sw[0][0]
    print('  recording %s, %.0f-%.0f s: %d swaps over FIFO stores %d-%d (%.0f a swap) in %.1f s live (%.1f swaps/s, -g on one thread)'
          % (rec, lo, hi, n, f0, f1, (f1 - f0) / float(n), live, n / live))
    print('  offline: %.3f s of replay for them: %.2f ms a swap (%.0f swaps/s of pipe alone, no Vulkan)'
          % (r1 - r0, 1000 * (r1 - r0) / n, n / (r1 - r0)))

main()
