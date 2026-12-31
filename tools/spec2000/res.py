"""res.py TAGA TAGB [user] - two runs of run.sh side by side: each program's seconds, how many times as fast B is,
and which outputs differ.  The host's seconds if both runs had MARKS=1 (one worker then), else the guest's: elapsed
ones, or with `user' the program's own."""
import math
import os
import sys

ROOT = os.path.dirname(os.path.dirname(os.path.dirname(os.path.abspath(__file__))))


def results(tag):
    seconds, sums, bad = {}, {}, set()
    for w in map(str.split, open(f'{ROOT}/build/spec2k/runs/{tag}.res')):
        if w[0] == 'RES':
            seconds.setdefault(w[1], []).append(float(w[4 if 'user' in sys.argv else 3]))
            if w[-1] != 'rc=0':
                bad.add(w[1])
        elif w[0] == 'SUM':
            sums[w[1]] = w[2:]
    marks = [w.split() for w in open(f'{ROOT}/build/run/drive_stamps_{tag}.txt')]
    host = {a[1]: float(b[0]) - float(a[0]) for a, b in zip(marks, marks[1:]) if a[1] in seconds}
    return {b: min(s) for b, s in seconds.items()}, sums, bad, host


def main():
    a, b = results(sys.argv[1]), results(sys.argv[2])
    host = a[3] and b[3] and 'user' not in sys.argv
    x, y = (a[3], b[3]) if host else (a[0], b[0])
    both = [n for n in sorted(x) if n in y]
    for n in both:
        print(f'{n:9} {x[n]:8.2f} {y[n]:8.2f}  {x[n] / max(y[n], .01):.2f}x{"  failed" if n in a[2] | b[2] else ""}'
              f'{"" if a[1].get(n) == b[1].get(n) else "  another output"}')
    s, t = sum(x[n] for n in both), sum(y[n] for n in both)
    mean = math.exp(sum(math.log(x[n] / max(y[n], .01)) for n in both) / len(both))
    print(f'{"sum":9} {s:8.2f} {t:8.2f}  {s / t:.2f}x   geometric mean {mean:.3f}x, {"host" if host else "guest"} seconds')


if __name__ == '__main__':
    main()
