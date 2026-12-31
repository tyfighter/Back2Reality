"""
specab.py - compare tools/specwatch.py results: host seconds per benchmark, side by side.

    python tools/spec95/specab.py [--cyc] A.txt B.txt [C.txt ...]

Each file is a specwatch output (lines "T END name SECONDS s [cyc G G] rc=.. ok=.. bad=.."); the
last run of a benchmark in a file counts.  Prints a row per benchmark (seconds in each file, then
each file's speedup over the first) and the geometric mean of the speedups over the benchmarks
every file has.  --cyc compares the emulator's own CPU cycles instead (specwatch --proc; files
without them are skipped): not what else ran on the host.  --min takes a benchmark's fastest run in
a file instead of its last (a list that names benchmarks twice: the host's other work,
on a machine in use, slows some runs, never speeds one up).
"""
import math, re, sys


def load(path, cyc, best=False):
    r = {}
    for l in open(path, encoding='utf-8'):
        m = re.match(r'[\d.]+ END (\S+) ([\d.]+) s( cyc ([\d.]+) G)?(.*)$', l.strip())
        if m:
            if cyc:
                if m.group(4) is None:
                    continue
                v = (float(m.group(4)), m.group(5).strip())
            else:
                v = (float(m.group(2)), m.group(5).strip())
            if not best or m.group(1) not in r or v[0] < r[m.group(1)][0]:
                r[m.group(1)] = v
    return r


args = sys.argv[1:]
cyc = '--cyc' in args
best = '--min' in args
args = [x for x in args if x not in ('--cyc', '--min')]
runs = [load(p, cyc, best) for p in args]
names = sorted(set().union(*[set(r) for r in runs]))
print('%-14s' % 'benchmark' + ''.join('%12s' % ('run %d' % i) for i in range(len(runs)))
      + ''.join('%10s' % ('x%d' % i) for i in range(1, len(runs))))
logs = [[] for _ in runs[1:]]
for n in names:
    row = '%-14s' % n
    for r in runs:
        row += '%12s' % ('%.1f' % r[n][0] if n in r else '-')
    for i, r in enumerate(runs[1:]):
        if n in r and n in runs[0] and r[n][0] > 0:
            x = runs[0][n][0] / r[n][0]
            row += '%10.2f' % x
            logs[i].append(math.log(x))
        else:
            row += '%10s' % '-'
    bad = [r[n][1] for r in runs if n in r and 'bad=0' not in r[n][1]]
    if bad:
        row += '   ! ' + bad[0]
    print(row)
for i, l in enumerate(logs):
    if l:
        print('geomean x%d: %.3f over %d' % (i + 1, math.exp(sum(l) / len(l)), len(l)))
