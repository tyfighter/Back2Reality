# tools/perf/report62.py TAG...: what tools/perf/run62.sh runs of tools/perf/load62.txt measured, one
# line per window (the script's stamps NAME and NAME_end) per run (2026-11-25).
#   - swaps, presents asked for and presents made a second (made: vkQueuePresentKHR took them,
#     since 2026-12-13), the guest's MIPS (the -P reports' pstat lines and rates lines, a report
#     straddling a window's edge counting in proportion);
#   - the run loop's share of the window: the core (the R4000 and its JIT), ticks (the devices),
#     the host side, and dev_wait (the CPU thread asleep: the guest had nothing to run);
#   - the pipe thread's work and its sleep (pstat pipe ms);
#   - host milliseconds per guest swap: the CPU thread's (core + ticks + host side), the pipe
#     thread's work, and every thread of the process together (thr_TAG.csv: the threads' cycle
#     counts since 2026-11-26, Windows' thread times before; tools/perf/thr_sample.ps1's header);
#   - the threads' shares of a core in the window by role: the CPU thread (the first created: the
#     main thread, the CPU and the run loop), the pipe thread (the most CPU over its life after
#     it), the eight GE workers (the eight created after the pipe thread), the Vulkan thread (-2:
#     the one created just before the pipe thread) and the rest; and the GPU's use.
# Several tags: each run's table in turn.  -t adds, for every window, the CPU side's traffic a swap
# (FIFO stores, 3-way accesses, MPG register reads and writes), the window's guest cycles (for
# tools/r4kprof.py --now) and the threads one by one.
#   -g A=t1,t2,t3 -g B=t4,t5,t6: the best of each group per window (most swaps a second; the least
#   host CPU a swap) and, for two groups, B against A.
import re, sys, os
B = 'build'
P = os.path.join(B, 'perf')
WINDOWS = ['idle', 'ep', 'skyfly', 'atlantis', 'ideas', 'shad', 'perfly', 'mix']

def read(p):
    try:
        return open(p, errors='replace').read()
    except OSError:
        return None

def load(tag):
    st = {}
    for l in (read(os.path.join(B, 'run', 'drive_stamps_%s.txt' % tag)) or '').splitlines():
        f = l.split(None, 1)
        if len(f) == 2:
            st[f[1].strip()] = float(f[0])
    log = (read(os.path.join(B, 'run', 'drive_log_%s.txt' % tag)) or '').splitlines()
    ivs = []                                     # (start, end, mips, {(group, key): value})
    t = st.get('start', 0.0); cur = None
    ins = None; ins_prev = None; now = 0         # (each sample's "cpu0 r4k ... instret N" line comes
    for l in log:                                # before its rates line: the R4000 reports no MIPS)
        m = re.match(r'cpu0 r4k pc \S+\s+now (\d+)\s+instret (\d+)', l)
        if m:
            now = int(m.group(1)); ins = int(m.group(2))
            continue
        m = re.match(r'rates: (\d+) ms host, MIPS(.*)', l)
        if m:
            ms = int(m.group(1)) / 1000.0
            mips = (ins - ins_prev) / (ms * 1e6) if ins is not None and ins_prev is not None and ms > 0 else 0.0
            ins_prev = ins
            cur = (t, t + ms, mips, {}, now)            # (now: the guest's cycles at its end)
            ivs.append(cur); t += ms
            continue
        if l.startswith('--- stopped'):
            cur = None
            continue
        m = re.match(r'pstat ([a-z0-9 ]+?)( ms)?:(.*)', l)
        if not m or cur is None:
            continue
        grp = m.group(1) + (' ms' if m.group(2) else '')
        if grp in ('ge packets', 'reg reads', 'reg writes', 'gef messages'):
            continue
        for k, v in re.findall(r'([a-z_0-9]+) ([\d.]+)', m.group(3)):
            cur[3][(grp, k)] = cur[3].get((grp, k), 0.0) + float(v)
    rows = {}; gpu = []; col = None              # (a sample: host s, CPU ms, start ticks, Windows' ms)
    for l in (read(os.path.join(P, 'thr_%s.csv' % tag)) or '').splitlines():
        f = [x.strip() for x in l.split(',')]
        if f[0] == 't_ms':                       # cycle counts (cyc_ms) since 2026-11-26
            col = f.index('cyc_ms') if 'cyc_ms' in f else None
            continue
        if len(f) < 4 or not all(x.isdigit() for x in f[:4]):
            continue
        tm, tid, sticks, tpt = int(f[0]) / 1000.0, int(f[1]), int(f[2]), int(f[3])
        if col is None:
            cpu = tpt
        elif col < len(f) and f[col].isdigit():
            cpu = int(f[col])
        else:
            continue                             # (no cycle count: the thread had just ended)
        rows.setdefault(tid, []).append((tm, cpu, sticks, tpt))
        if len(f) > 4 and f[4].isdigit():
            gpu.append((tm, int(f[4])))
    thr = sorted(rows.items(), key=lambda kv: kv[1][0][2])
    roles = {}
    if len(thr) > 10:
        roles[0] = 'cpu'
        ip = max(range(1, len(thr)), key=lambda i: thr[i][1][-1][1])
        roles[ip] = 'pipe'
        for i in range(ip + 1, min(ip + 9, len(thr))):
            roles[i] = 'gew'
        if ip - 1 > 0:
            roles[ip - 1] = 'vk'
    return st, ivs, thr, sorted(set(gpu)), log, roles, col is not None

def at(samples, tm, k=1):                        # a thread's CPU ms at host time tm (k = 3: Windows')
    prev = None
    for s in samples:
        if s[0] >= tm:
            if prev is None:
                return s[k]
            q = (tm - prev[0]) / (s[0] - prev[0]) if s[0] > prev[0] else 0
            return prev[k] + q * (s[k] - prev[k])
        prev = s
    return prev[k] if prev else 0.0

def window(run, name):
    st, ivs, thr, gpu, log, roles, cyc_counts = run
    if name not in st or name + '_end' not in st:
        return None
    w0, w1 = st[name], st[name + '_end']
    acc = {}; covered = 0.0; mips = 0.0
    for a, b, mp, d, _ in ivs:
        ov = max(0.0, min(b, w1) - max(a, w0))
        if ov <= 0 or b <= a:
            continue
        w = ov / (b - a)
        covered += ov; mips += mp * ov
        for k, v in d.items():
            acc[k] = acc.get(k, 0.0) + v * w
    g = lambda grp, k: acc.get((grp, k), 0.0)
    secs = w1 - w0
    r = {'secs': secs, 'covered': covered}
    r['swaps'] = g('pipe', 'swaps') / secs
    r['presents'] = g('pipe', 'presents') / secs
    r['made'] = g('pipe', 'made') / secs
    r['mips'] = mips / covered if covered else 0.0
    lw = g('pipe ms', 'wall') or secs * 1000.0
    r['core'] = 100 * g('loop ms', 'core') / lw
    r['ticks'] = 100 * g('loop ms', 'ticks') / lw
    r['host'] = 100 * g('loop ms', 'host') / lw
    r['wait'] = 100 * g('loop ms', 'dev_wait') / lw
    r['pwork'] = 100 * g('pipe ms', 'work') / lw
    r['pasleep'] = 100 * g('pipe ms', 'asleep') / lw
    sw = g('pipe', 'swaps')
    r['cpu_ms'] = (g('loop ms', 'core') + g('loop ms', 'ticks') + g('loop ms', 'host')) / sw if sw else 0.0
    r['pipe_ms'] = g('pipe ms', 'work') / sw if sw else 0.0
    r['fifo'] = g('cpu side', 'fifo') / sw if sw else 0.0
    r['units'] = g('pipe', 'units') / sw if sw else 0.0
    r['side'] = {k: g('cpu side', k) / sw if sw else 0.0 for k in ('fifo', 'direct', '3way', 'reg_reads', 'reg_writes', 'sync', 'full')}
    sh = []; win_all = 0.0
    for i, (tid, s) in enumerate(thr):
        out = s[0][0] > w1 or s[-1][0] < w0
        x = 0.0 if out else (at(s, w1) - at(s, w0)) / (secs * 1000.0)
        win_all += 0.0 if out else (at(s, w1, 3) - at(s, w0, 3)) / (secs * 1000.0)
        sh.append((i, tid, x))
    def cyc(tm):                                 # the guest's cycles at host time tm
        prev = (ivs[0][0], 0) if ivs else (0.0, 0)
        for a, b, mp, d, nw in ivs:
            if b >= tm:
                k = (tm - prev[0]) / (b - prev[0]) if b > prev[0] else 0
                return int(prev[1] + k * (nw - prev[1]))
            prev = (b, nw)
        return prev[1]
    r['cycles'] = (cyc(w0), cyc(w1))
    r['threads'] = sh
    r['all'] = sum(x for _, _, x in sh)
    r['all_windows'] = win_all                   # (the same by Windows' thread times)
    for role in ('cpu', 'pipe', 'gew', 'vk'):
        r['t_' + role] = sum(x for i, _, x in sh if roles.get(i) == role)
    r['t_other'] = r['all'] - sum(r['t_' + role] for role in ('cpu', 'pipe', 'gew', 'vk'))
    r['all_ms'] = 1000 * r['all'] * secs / sw if sw else 0.0
    gg = [x for tm, x in gpu if w0 <= tm <= w1]
    r['gpu'] = sum(gg) / len(gg) if gg else -1
    return r

def show(tag, run, verbose):
    st, ivs, thr, gpu, log, roles, cyc_counts = run
    print(open(os.path.join(P, 'run_%s.txt' % tag)).read().rstrip() if os.path.exists(os.path.join(P, 'run_%s.txt' % tag)) else tag)
    if 'start' in st:
        print('  from the start: login screen %s, desktop %s, shut down %s' % tuple(
            ('%.0f s' % (st[n] - st['start'])) if n in st else '-' for n in ('clogin', 'desktop', 'down')))
    for l in log:
        if l.startswith('vk: presents') or l.startswith('--- stopped') or 'halted' in l:
            print('  ' + l[:200])
    if cyc_counts:
        print("  the threads' CPU time: their cycle counts (-t: and Windows' thread times beside them)")
    print('  %-8s %5s %7s %6s %6s %6s | %5s %5s %5s %5s | %5s %5s | %6s %6s %6s | %5s %4s | %s'
          % ('window', 's', 'swaps/s', 'pres/s', 'made/s', 'MIPS', 'core', 'ticks', 'host', 'wait', 'pwork', 'psleep',
             'cpu ms', 'pipe', 'all ms', 'cores', 'GPU', 'threads, % of a core: cpu pipe GE-workers(8) vk other'))
    for n in WINDOWS:
        r = window(run, n)
        if r is None:
            print('  %-8s (no window)' % n)
            continue
        print('  %-8s %5.1f %7.1f %6.1f %6.1f %6.1f | %5.1f %5.1f %5.1f %5.1f | %5.1f %5.1f | %6.2f %6.2f %6.2f | %5.2f %4.0f | %5.1f %5.1f %5.1f %5.1f %5.1f'
              % (n, r['secs'], r['swaps'], r['presents'], r['made'], r['mips'], r['core'], r['ticks'], r['host'], r['wait'],
                 r['pwork'], r['pasleep'], r['cpu_ms'], r['pipe_ms'], r['all_ms'], r['all'], r['gpu'],
                 100 * r['t_cpu'], 100 * r['t_pipe'], 100 * r['t_gew'], 100 * r['t_vk'], 100 * r['t_other']))
        if verbose:
            print('           FIFO stores a swap %.0f, GE units a swap %.0f; guest cycles %d %d (r4kprof --now)'
                  % (r['fifo'], r['units'], r['cycles'][0], r['cycles'][1]))
            print('           CPU side a swap: ' + ', '.join('%s %.0f' % kv for kv in r['side'].items()))
            if cyc_counts:
                print("           all threads: %.2f host cores by cycle counts, %.2f by Windows' thread times"
                      % (r['all'], r['all_windows']))
            for i, tid, x in r['threads']:
                if x >= 0.002:
                    print('           c%-3d %-4s tid %6d %5.1f%%' % (i, roles.get(i, ''), tid, 100 * x))
    v = None
    if os.path.exists(os.path.join(P, 'run_%s.txt' % tag)) and 'validation 1' in open(os.path.join(P, 'run_%s.txt' % tag)).read():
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

args = sys.argv[1:]
verbose = '-t' in args
groups = []
tags = []
i = 0
while i < len(args):
    a = args[i]
    if a == '-t':
        pass
    elif a == '-g':
        i += 1
        nm, _, ts = args[i].partition('=')
        groups.append((nm, ts.split(',')))
        tags += [t for t in ts.split(',') if t not in tags]
    else:
        tags.append(a)
    i += 1
runs = {t: load(t) for t in tags}
if not groups:
    for t in tags:
        show(t, runs[t], verbose)
else:
    print('best of each group per window: the most swaps a second, the least host CPU ms a swap (CPU thread / all threads)')
    best = {}
    for nm, ts in groups:
        for n in WINDOWS:
            rs = [window(runs[t], n) for t in ts]
            rs = [r for r in rs if r]
            if not rs:
                continue
            best[(nm, n)] = (max(r['swaps'] for r in rs), min(r['cpu_ms'] for r in rs if r['cpu_ms'] > 0) if any(r['cpu_ms'] > 0 for r in rs) else 0,
                             min(r['all_ms'] for r in rs if r['all_ms'] > 0) if any(r['all_ms'] > 0 for r in rs) else 0,
                             min(r['core'] + r['ticks'] + r['host'] for r in rs), len(rs))
    print('  %-8s ' % 'window' + ' '.join('%-30s' % ('%s: swaps/s cpu ms all ms busy%%' % nm) for nm, _ in groups)
          + ('  %s/%s' % (groups[1][0], groups[0][0]) if len(groups) == 2 else ''))
    for n in WINDOWS:
        cells = []
        for nm, _ in groups:
            b = best.get((nm, n))
            cells.append('%-30s' % (('%7.1f %6.2f %6.2f %5.1f (%d)' % b) if b else '-'))
        extra = ''
        if len(groups) == 2 and best.get((groups[0][0], n)) and best.get((groups[1][0], n)):
            a, b = best[(groups[0][0], n)], best[(groups[1][0], n)]
            extra = '  swaps x%.2f, cpu ms x%.2f, all ms x%.2f' % (b[0] / a[0] if a[0] else 0, a[1] / b[1] if b[1] else 0, a[2] / b[2] if b[2] else 0)
        print('  %-8s ' % n + ' '.join(cells) + extra)
