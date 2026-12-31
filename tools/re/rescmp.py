# rescmp.py a.bin b.bin -- compare two pipe result files (repipe's golden.bin, getest -t's out.bin:
# 16-byte records, see tools/re/repipe/pipe.c) and report the first difference, with the six
# records before it.  Exit code 0 when identical.
import sys, struct

def compare(a, b):
    """-> (whether they are identical, the report's lines)."""
    A = open(a, 'rb').read(); B = open(b, 'rb').read()
    n = min(len(A), len(B)) // 16
    rec = lambda d, i: ' '.join('%08x' % x for x in struct.unpack_from('<4I', d, 16 * i))
    for i in range(n):
        if A[16 * i:16 * i + 16] != B[16 * i:16 * i + 16]:
            return False, ['first difference at record %d:' % i, '  ' + rec(A, i), '  ' + rec(B, i)] \
                          + ['  before: ' + rec(A, j) for j in range(max(0, i - 6), i)]
    if len(A) != len(B):
        return False, ['identical for %d records, then lengths differ: %d vs %d records' % (n, len(A) // 16, len(B) // 16)]
    return True, ['identical: %d records' % n]

if __name__ == '__main__':
    same, lines = compare(sys.argv[1], sys.argv[2])
    print('\n'.join(lines))
    sys.exit(0 if same else 1)
