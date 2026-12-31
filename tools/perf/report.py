# tools/perf/report.py TAG: what one tools/perf/run.sh run of tools/perf/load3d.txt measured.
#   - the run's record (build/perf/run_TAG.txt): when, the commit, the build id, disks, arguments
#   - the script's stamps: start to the login screen, to the desktop, the programs, the window
#   - SolidView's frame counts at the "steady" and "steady_end" stamps (its -stats lines), so its rate
#   - the emulator's exit statistics (presents, guest swaps), GE halts
#   - each host thread's CPU share inside the steady window (thr_TAG.csv from thr_sample.ps1: the
#     threads' cycle counts since 2026-11-26, Windows' thread times before),
#     threads in the order they were created, and the GPU's utilisation
#   - each guest CPU's retired instructions per host second in the window (the -P reports)
#   - the validation layer's log, when the run had the layer: empty means no errors
# Written as build/perf_review/thr_report.py (2026-11-09); moved here in
# Phase 0, where it learnt to report a run that didn't finish.
import re, sys, os
tag = sys.argv[1]
B = 'build'
P = os.path.join(B, 'perf')

def read(p):
    try:
        return open(p, errors='replace').read()
    except OSError:
        return None

run = read(os.path.join(P, 'run_%s.txt' % tag))
if run:
    print(run.rstrip())
st = {}
for l in (read(os.path.join(B, 'run', 'drive_stamps_%s.txt' % tag)) or '').splitlines():
    f = l.split(None, 1)
    if len(f) == 2:
        st[f[1].strip()] = float(f[0])
def since(n):
    return ('%.0f s' % (st[n] - st['start'])) if n in st and 'start' in st else '-'
print('%s: from the start: login screen %s, desktop %s, programs %s, steady %s, steady_end %s, killed %s'
      % (tag, since('clogin'), since('ready'), since('demos'), since('steady'), since('steady_end'), since('killed')))
win = 'steady' in st and 'steady_end' in st
w0, w1 = (st['steady'], st['steady_end']) if win else (0.0, 0.0)
if win:
    print('  steady window %.1f s' % (w1 - w0))
else:
    print('  no steady window: the script did not get that far')

out = read(os.path.join(P, 'out_%s.txt' % tag)) or ''
fr = [int(x) for x in re.findall(r'Frame (\d+) = ', out)]
if win and len(fr) >= 2:
    print('  SolidView: frame %d at steady, %d at steady_end: %.1f frames/s (+-%.1f)'
          % (fr[0], fr[-1], (fr[-1] - fr[0]) / (w1 - w0), 100 / (w1 - w0)))
else:
    print('  SolidView: frame lines', fr)
m = re.search(r'drive\.py.*(timeout|timed out)[^\n]*', out)
if m:
    print('  drive.py: ' + m.group(0)[:200])

log = (read(os.path.join(B, 'run', 'drive_log_%s.txt' % tag)) or '').splitlines()
for l in log:
    if (l.startswith('pipe:') and 'thread' in l) or l.startswith(('b2r: -O', 'veduta: -O', 'insane: -O')) \
       or l.startswith('vk: presents') or l.startswith('vk: gaps between presents') \
       or l.startswith('vk: guest swaps a present') or l.startswith('--- stopped') or 'halted' in l:
        print('  ' + l[:220])
m = re.search(r'guest swaps (\d+)', '\n'.join(log))
if m and 'killed' in st and 'demos' in st:
    print('  guest swaps / (programs -> killed, %.0f s): %.1f per s' % (st['killed'] - st['demos'],
          int(m.group(1)) / (st['killed'] - st['demos'])))

# -P reports: their host times add up from the start stamp
if win and 'start' in st:
    t = st['start']; acc = None; host = 0.0
    for l in log:
        m = re.match(r'rates: (\d+) ms host, MIPS(.*)', l)
        if not m:
            continue
        ms = int(m.group(1)) / 1000.0
        a, b = t, t + ms; t = b
        ov = max(0.0, min(b, w1) - max(a, w0))
        if ov <= 0:
            continue
        v = [float(x) for x in re.findall(r'cpu\d+ ([\d.]+)', m.group(2))]
        if acc is None:
            acc = [0.0] * len(v)
        for i, x in enumerate(v):
            acc[i] += x * ov
        host += ov
    if acc:
        print('  guest MIPS in the window (retired per host s, from %.0f s of reports): ' % host
              + '  '.join('cpu%d %.1f' % (i, x / host) for i, x in enumerate(acc)) + '   sum %.0f' % (sum(acc) / host))

# pstat lines (gfx/pstat.asm), after each -P report's rates line: summed over the reports inside
# the window (a report straddling an edge counts in proportion)
if win and 'start' in st:
    t = st['start']; w = 0.0; acc = {}; covered = 0.0
    for l in log:
        m = re.match(r'rates: (\d+) ms host', l)
        if m:
            ms = int(m.group(1)) / 1000.0
            a, b = t, t + ms; t = b
            ov = max(0.0, min(b, w1) - max(a, w0))
            w = ov / ms if ms > 0 else 0.0
            covered += ov
            continue
        if l.startswith('--- stopped'):
            w = 0.0                                      # (the exit's totals come after this)
            continue
        m = re.match(r'pstat ([a-z0-9 ]+?)( ms)?:(.*)', l)
        if not m or w <= 0:
            continue
        grp = m.group(1) + (' ms' if m.group(2) else '')
        body = m.group(3)
        if grp == 'ge packets':
            pk, _, un = body.partition('units:')
            for i, x in enumerate(pk.split()):
                acc[('ge', 'packets%d' % i)] = acc.get(('ge', 'packets%d' % i), 0.0) + float(x) * w
            for i, x in enumerate(un.split()):
                acc[('ge', 'units%d' % i)] = acc.get(('ge', 'units%d' % i), 0.0) + float(x) * w
            continue
        for k, v in re.findall(r'([a-z_0-9]+) ([\d.]+)', body):
            acc[(grp, k)] = acc.get((grp, k), 0.0) + float(v) * w
    if acc:
        g = lambda grp, k: acc.get((grp, k), 0.0)
        wall = g('pipe ms', 'wall')
        pc = lambda x: 100.0 * x / wall if wall else 0.0
        print('  pstat in the window (%.0f s of reports):' % covered)
        work = g('pipe ms', 'work')
        print('    pipe thread, share of its time: work %.1f%%, frame %.1f%%, asleep %.1f%%, lock %.1f%%, yield %.1f%%'
              % (pc(work), pc(g('pipe ms', 'frame')), pc(g('pipe ms', 'asleep')), pc(g('pipe ms', 'lock')), pc(g('pipe ms', 'yield'))))
        print('    pipe parts, share of its time: GE runs %.1f%% (CP and the rest of work %.1f%%), vk_draw %.1f%%, vk_present %.1f%%'
              % (pc(g('pipe ms', 'ge')), pc(work - g('pipe ms', 'ge')), pc(g('pipe ms', 'vk_draw')), pc(g('pipe ms', 'vk_present'))))
        sw = g('pipe', 'swaps')
        per = lambda x: x / sw if sw else 0.0
        secs = covered if covered else 1.0
        print('    per second: swaps %.1f, presents %.1f (made %.1f), FIFO stores %.0f, packets %.0f, units %.0f, GEF words %.0f, records %.0f, vk_draws %.0f, dispatches %.0f'
              % (sw / secs, g('pipe', 'presents') / secs, g('pipe', 'made') / secs, g('cpu side', 'fifo') / secs, g('pipe', 'packets') / secs,
                 g('pipe', 'units') / secs, g('pipe', 'gef_words') / secs, g('pipe', 'records') / secs,
                 g('pipe', 'vk_draws') / secs, g('pipe', 'dispatches') / secs))
        print('    per guest swap: FIFO stores %.0f (direct %.0f, 3-way accesses %.0f), packets %.0f, units %.0f (%.0f a packet), GEF words %.0f, records %.0f; pipe work %.2f ms (GE runs %.2f, the rest %.2f), frame %.2f ms'
              % (per(g('cpu side', 'fifo')), per(g('cpu side', 'direct')), per(g('cpu side', '3way')), per(g('pipe', 'packets')),
                 per(g('pipe', 'units')), g('pipe', 'units') / g('pipe', 'packets') if g('pipe', 'packets') else 0,
                 per(g('pipe', 'gef_words')), per(g('pipe', 'records')), per(work), per(g('pipe ms', 'ge')),
                 per(work - g('pipe ms', 'ge')), per(g('pipe ms', 'frame'))))
        print('    CPU side, per second: register reads %.0f, writes %.0f, MPG accesses %.0f (~%.1f ms of each second, sampled), full-ring waits %.0f (%.1f ms), pipe_syncs %.0f (%.1f ms)'
              % (g('cpu side', 'reg_reads') / secs, g('cpu side', 'reg_writes') / secs, g('cpu side', 'mpg') / secs,
                 g('cpu side', 'mpg_ms') / secs, g('cpu side', 'full') / secs, g('cpu side', 'full_ms') / secs,
                 g('cpu side', 'sync') / secs, g('cpu side', 'sync_ms') / secs))
        if g('cpu side', 'bus'):
            print('    the cores\' bus callbacks a second: %.0f, ~%.1f ms of each second (sampled; the MPG\'s are inside)'
                  % (g('cpu side', 'bus') / secs, g('cpu side', 'bus_ms') / secs))
        lw = wall if wall else secs * 1000.0
        print('    run loop, share of the time: cores %.1f%%, ticks %.1f%%, host side %.1f%%, dev_wait %.1f%%, system thread waits %.1f%%; idle skips %.0f per s'
              % (100 * g('loop ms', 'core') / lw, 100 * g('loop ms', 'ticks') / lw, 100 * g('loop ms', 'host') / lw,
                 100 * g('loop ms', 'dev_wait') / lw, 100 * g('loop ms', 'sys_wait') / lw, g('loop ms', 'skips') / secs))
        for c in range(8):
            grp = 'cpu%d ms' % c
            if (grp, 'run') not in acc:
                continue
            print('    cpu%d thread, share of the time: run %.1f%%, idle %.1f%%, ahead %.1f%%, barrier %.1f%%, tick %.1f%%, device lock ~%.1f%%; device accesses %.0f per s'
                  % (c, 100 * g(grp, 'run') / lw, 100 * g(grp, 'idle') / lw, 100 * g(grp, 'ahead') / lw,
                     100 * g(grp, 'barrier') / lw, 100 * g(grp, 'tick') / lw, 100 * g(grp, 'lock') / lw, g(grp, 'device') / secs))
        dn = ['ram', 'mpg', 'io', 'sbcc', 'board', 'pit', 'duart', 'other']
        if any(g('devices', d + '_r') for d in dn):
            print("    the cores' bus accesses a second, reads + writes: "
                  + ', '.join('%s %.0f + %.0f' % (d, g('devices', d + '_r') / secs, g('devices', d + '_w') / secs) for d in dn))
        pk = [acc.get(('ge', 'packets%d' % i)) for i in range(12)]
        un = [acc.get(('ge', 'units%d' % i)) for i in range(12)]
        if any(pk):
            print('    per GE, packets: ' + ' '.join('%.0f' % (x / secs) for x in pk if x is not None) + ' per s; units: '
                  + ' '.join('%.0f' % (x / secs) for x in un if x is not None) + ' per s')
for l in log:
    if l.startswith('pstat reg') or l.startswith('pstat gef messages') or l.startswith('pstat: '):
        print('  ' + l[:240])
tl = os.path.join(P, 'tl_%s.bin' % tag)
if os.path.exists(tl) and win and 'start' in st:
    import subprocess
    r = subprocess.run([sys.executable, os.path.join(os.path.dirname(os.path.abspath(__file__)), 'timeline.py'), tl,
                        '%.1f' % (w0 - st['start']), '%.1f' % (w1 - st['start'])], capture_output=True, text=True)
    for l in (r.stdout + r.stderr).splitlines():
        print('  ' + l)

# threads.  A thread's CPU ms: its cycle counts (thr_sample.ps1's cyc_ms, written since 2026-11-26)
# when the file has them, else Windows' thread times (cpu_ms), which are charged a clock tick at a
# time and came out from a tenth to twice the real work under the waker (thr_sample.ps1's header).  With
# cycle counts, the threads' total by Windows' thread times is printed beside it.
rows = {}
gpu = []
col = None
for l in (read(os.path.join(P, 'thr_%s.csv' % tag)) or '').splitlines():
    f = [x.strip() for x in l.split(',')]
    if f[0] == 't_ms':
        col = f.index('cyc_ms') if 'cyc_ms' in f else None
        continue
    if len(f) < 4 or not all(x.isdigit() for x in f[:4]):
        continue                                 # (a thread that ended as it was sampled: no start)
    tm, tid, sticks, tpt = int(f[0]) / 1000.0, int(f[1]), int(f[2]), int(f[3])
    if col is None:
        cpu = tpt
    elif col < len(f) and f[col].isdigit():
        cpu = int(f[col])
    else:
        continue                                 # (no cycle count: the thread had just ended)
    rows.setdefault(tid, []).append((tm, cpu, sticks, tpt))
    if len(f) > 4 and f[4].isdigit():
        gpu.append((tm, int(f[4])))
def at(samples, tm, k=1):                        # CPU ms at host time tm (linear between samples)
    prev = None                                  # (k = 3: Windows' thread times)
    for s in samples:
        if s[0] >= tm:
            if prev is None:
                return s[k]
            q = (tm - prev[0]) / (s[0] - prev[0]) if s[0] > prev[0] else 0
            return prev[k] + q * (s[k] - prev[k])
        prev = s
    return prev[k]
if rows and win:
    first = min(s[0][2] for s in rows.values())
    lst = sorted(rows.items(), key=lambda kv: kv[1][0][2])
    tot = 0.0; tot_w = 0.0
    if col is None:
        print('  threads (by creation; share of one host core inside the window; CPU s over its life):')
    else:
        print('  threads (by creation; share of one host core inside the window, from cycle counts; CPU s over its life):')
    for tid, s in lst:
        if s[0][0] > w1 or s[-1][0] < w0:
            sh = sw = 0.0
        else:
            sh = (at(s, w1) - at(s, w0)) / ((w1 - w0) * 1000.0)
            sw = (at(s, w1, 3) - at(s, w0, 3)) / ((w1 - w0) * 1000.0)
        tot += sh; tot_w += sw
        if sh >= 0.005 or s[-1][1] >= 1000:
            print('    tid %6d  created +%7.2f s  %5.1f%%   %7.1f s' % (tid, (s[0][2] - first) / 1e7, 100 * sh, s[-1][1] / 1000.0))
    if col is None:
        print('    all threads: %.2f host cores' % tot)
    else:
        print("    all threads: %.2f host cores (by Windows' thread times: %.2f)" % (tot, tot_w))
    g = [x for tm, x in set(gpu) if w0 <= tm <= w1]
    if g:
        print('  GPU utilisation in the window: mean %.0f%%, max %d%% (%d samples)' % (sum(g) / len(g), max(g), len(g)))

if run and 'validation 1' in run:
    v = read(os.path.join(P, 'vvl_%s.log' % tag))
    if v is None:
        print('  validation layer: no log file (the layer may not have loaded)')
    elif not v.strip():
        print('  validation layer: log empty (no errors or warnings)')
    else:
        ls = v.strip().splitlines()
        print('  validation layer: %d log lines; the first:' % len(ls))
        for l in ls[:4]:
            print('    ' + l[:200])
