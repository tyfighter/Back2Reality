# tools/perf/pace.py FILE START END: how evenly a GL program's 60 Hz frames reach the screen, from
# the pipe's timeline (b2r -L FILE, gfx/pstat.asm), within START..END seconds of the run (as
# timeline.py; tools/perf/report.py prints the steady window).  For example, ideas alone:
#
#     PERF_SCRIPT=tools/perf/ideas.txt sh tools/perf/run.sh TAG -2
#     python tools/perf/pace.py build/perf/tl_TAG.bin 163 285
#
#   - the retraces: their spacing, and how late each comes against an exact 60 Hz grid (the
#     lowest residual within 2 s is the grid's phase, which only a host stall resets)
#   - the busiest display ID (the GL program): its swaps' spacing, how long after its retrace
#     each swap reaches the raster stage, and how many retraces each frame took
#   - swap -> present: from the swap to the end of the first present made after it (gfx/vk.asm
#     win_show: vkQueuePresentKHR took it; in a version 1 file, until 2026-12-13, the first
#     present, which with the Vulkan thread was the first asked for)
#   - on a monitor of 60, 144 and 240 Hz: how many refreshes each frame would stay on screen if
#     every present is shown at the next refresh (mailbox), averaged over the refresh's unknown
#     phase; a 0 is a frame never shown (a later one replaced it in the same refresh), and an even
#     60 Hz is 1, 2.4 and 4.  Then the same if each frame were shown at its next retrace.
# docs/re-renderer.md "Pacing" (2026-11-12) has the measurements.
import struct, sys, collections

def pct(v, p):
    v = sorted(v)
    return v[min(len(v) - 1, int(p / 100.0 * len(v)))] if v else float('nan')

def summary(name, v, unit='ms'):
    if not v: print('  %s: none' % name); return
    print('  %-34s n %6d  min %7.2f  p5 %7.2f  median %7.2f  p95 %7.2f  p99 %7.2f  max %7.2f %s'
          % (name, len(v), min(v), pct(v, 5), pct(v, 50), pct(v, 95), pct(v, 99), max(v), unit))

d = open(sys.argv[1], 'rb').read()
magic, ver, ncpu, npipe, dcpu, dpipe, hz, tsc0 = struct.unpack_from('<4sIIIIIQQ', d, 0)
assert magic == b'PSTL', magic
ev = [struct.unpack_from('<QIHBB', d, 64 + 16 * i) for i in range(ncpu + npipe)]
lo, hi = float(sys.argv[2]), float(sys.argv[3])
sec = lambda tsc: (tsc - tsc0) / float(hz)
R = sorted(sec(e[0]) for e in ev if e[3] == 2 and lo <= sec(e[0]) <= hi)
S = sorted((sec(e[0]), e[2]) for e in ev if e[3] == 3 and lo <= sec(e[0]) <= hi)
P = sorted(sec(e[0]) for e in ev if e[3] == (5 if ver >= 2 else 4) and lo <= sec(e[0]) <= hi + 1)
print('window %.1f-%.1f s: %d retraces, %d swaps, %d presents%s; dropped events cpu %d pipe %d'
      % (lo, hi, len(R), len(S), len(P), ' made' if ver >= 2 else '', dcpu, dpipe))

# the retraces against an exact 60 Hz grid: residual r_k = R_k - k T; lateness = r_k minus the
# lowest residual within +-2 s (the grid's phase, which only a host stall resets)
T = 1.0 / 60
iv = [(b - a) * 1000 for a, b in zip(R, R[1:])]
summary('retrace spacing', iv)
r = [R[k] - k * T for k in range(len(R))]
late = []
for k in range(len(R)):
    a, b = max(0, k - 120), min(len(R), k + 121)
    late.append((r[k] - min(r[a:b])) * 1000)
summary('retrace lateness vs a 60 Hz grid', late)

# the busiest display ID
ids = collections.Counter(i for _, i in S)
did = ids.most_common(1)[0][0] if ids else None
sw = [s for s, i in S if i == did]
print('display IDs by swaps: %s; the GL program: %s, %.2f swaps a second' % (dict(ids.most_common(5)), did, len(sw) / (hi - lo)))
summary('its swap spacing', [(b - a) * 1000 for a, b in zip(sw, sw[1:])])
import bisect
ph = []; per = collections.Counter()
for s in sw:
    j = bisect.bisect_right(R, s) - 1
    if j >= 0: ph.append((s - R[j]) * 1000)
for a, b in zip(sw, sw[1:]):
    per[bisect.bisect_right(R, b) - bisect.bisect_right(R, a)] += 1
summary('swap after its retrace', ph)
print('  retraces per frame: %s' % dict(sorted(per.items())))

# swap -> present (the first present after each swap)
pres = []
for s in sw:
    j = bisect.bisect_left(P, s)
    if j < len(P): pres.append(P[j])
summary('swap -> present', [(p - s) * 1000 for s, p in zip(sw, pres)])

# on a monitor: each frame's present shown at the next refresh; holds in refreshes
def holds(times, hzm, phases=97):
    per = 1.0 / hzm; c = collections.Counter()
    for k in range(phases):
        phi = per * k / phases
        disp = [phi + per * (int((t - phi) / per) + 1) for t in times]
        for a, b in zip(disp, disp[1:]): c[int(round((b - a) / per))] += 1
    n = float(sum(c.values()))
    return {h: round(100 * v / n, 2) for h, v in sorted(c.items())}
for hzm, ideal in ((60, 1), (144, 2.4), (240, 4)):
    print('  on a %3d Hz monitor, refreshes each frame stays (%% of frames; even 60 Hz = %s): %s'
          % (hzm, ideal, holds(pres, hzm)))
# what the same frames would do if each were shown at its own retrace (the guest's 60 Hz grid),
# still free-running against the monitor
rt = []
for s in sw:
    j = bisect.bisect_right(R, s)
    if j < len(R): rt.append(R[j])
print('  shown at the next retrace instead, on 240 Hz: %s' % holds(rt, 240))
