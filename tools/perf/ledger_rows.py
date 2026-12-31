# tools/perf/ledger_rows.py TAG...: one docs/perf-ledger.md table row per tools/perf/run.sh run,
# from what report.py prints (build/perf/runsh_TAG.txt, or report.py's output made now).
#   date time | tag | build | arguments | disks | swaps/s (programs to killed) | swaps/s in the window
#   (the timeline's) | host cores in the window | ms of host CPU a swap | the pipe thread's share of
#   a core | the GPU's mean use
import os, re, subprocess, sys

def row(tag):
    p = 'build/perf/runsh_%s.txt' % tag
    if os.path.exists(p):
        t = open(p, errors='replace').read()
    else:
        t = subprocess.run([sys.executable, 'tools/perf/report.py', tag], capture_output=True, text=True).stdout
    g = lambda rx, d='-': (re.search(rx, t, re.M).group(1) if re.search(rx, t, re.M) else d)
    started = g(r'^started (\S+ \S+)')
    build = g(r'^build (\S+)')
    args = g(r'^args (.*)$').replace(' -L build/perf/tl_%s.bin' % tag, ' -L').strip()
    disks = g(r'^disks (\w+)')
    vvl = g(r'validation (\d)')
    sw = g(r'guest swaps / \(programs -> killed, \d+ s\): ([\d.]+) per s')
    win = g(r'^    all: \d+ swaps, ([\d.]+) per s', '')
    if not win:
        win = g(r'per second: swaps ([\d.]+)', '-')
    cores = g(r'all threads: ([\d.]+) host cores')
    gpu = g(r'GPU utilisation in the window: mean (\d+)%')
    ms = '-'
    try:
        ms = '%.1f' % (float(cores) * 1000.0 / float(win if win != '-' else sw))
    except (ValueError, ZeroDivisionError):      # (no number, or no swaps: the idle desktop)
        pass
    # the pipe thread: the busiest thread after the first (the CPU side) with -H; report lists them
    thr = re.findall(r'tid +\d+ +created \+ *([\d.]+) s +([\d.]+)%', t)
    pipe = '-'
    if len(thr) >= 3:
        pipe = thr[2][1] + '%'
    return '| %s | %s | %s | `%s`%s | %s | %s | %s | %s | %s | %s | %s |' % (
        started, tag, build, args, ' (validation)' if vvl == '1' else '', disks, sw, win, cores, ms, pipe, gpu + '%' if gpu != '-' else '-')

print('| started | tag | build | arguments | disks | swaps/s, programs to killed | swaps/s, window | host cores | ms CPU a swap | 3rd thread | GPU |')
print('|---|---|---|---|---|---|---|---|---|---|---|')
for tag in sys.argv[1:]:
    print(row(tag))
