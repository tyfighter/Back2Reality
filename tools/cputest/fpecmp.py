"""fpecmp.py A B - two files that fpe.c wrote, number by number: the operations and rounding modes in which results or
FCR31's flags differ, with the first few operands (A's and B's answers side by side), and how many results differ."""
import sys

OPS = ('add.s sub.s mul.s div.s neg.s mas add.d sub.d mul.d div.d neg.d mad cvt.s.d cvt.d.s cvt.w.s cvt.w.d cvt.s.w cvt.d.w '
       'c.lt.s c.le.s c.eq.s c.lt.d c.le.d c.eq.d').split()
TO_DOUBLE = {'add.d', 'sub.d', 'mul.d', 'div.d', 'neg.d', 'mad', 'cvt.d.s', 'cvt.d.w'}
N = 4000                                          # pairs (fpe.c NMAX)


def main():
    a, b = (open(f, 'rb').read() for f in sys.argv[1:3])
    size = N * 24 + sum((N * (8 if x in TO_DOUBLE else 4) + N) * 4 for x in OPS)
    if not len(a) == len(b) == size or a[:N * 24] != b[:N * 24]:
        sys.exit('not two of its files, or not the same operands')

    def operands(i, double):
        at, n = (0, 8) if double else (N * 16, 4)
        return ' '.join(a[at + k * N * n + i * n:][:n].hex() for k in (0, 1))
    p, total = N * 24, 0
    for x in OPS:
        z = 8 if x in TO_DOUBLE else 4
        double = x == 'mad' or x.endswith('.d') and not x.startswith('cvt.d')
        for mode in ('RN', 'RZ', 'RP', 'RM'):
            q = p + N * z
            value = lambda d, i: d[p + i * z:p + i * z + z].hex()
            wrong = [i for i in range(N) if value(a, i) != value(b, i)]
            flags = [i for i in range(N) if a[q + i] != b[q + i]]
            total += len(wrong)
            if wrong or flags:
                print(x, mode, len(wrong), 'results differ,', len(flags), 'flags')
            for i in sorted(set(wrong[:3] + flags[:3])):
                print('   ', operands(i, double), '->', value(a, i), value(b, i), f'flags {a[q + i]:02x} {b[q + i]:02x}')
            p = q + N
    print('results that differ:', total)


if __name__ == '__main__':
    main()
