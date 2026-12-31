# hlewords.py JIT_OUT HLE_OUT [-n N] | --dump OUT TAG [K]: the Triangle Bus words venice HLE sends
# the raster stage against the GEs' own, command by command (docs/re-hle.md).
#
#   GETEST_NOLOG=1 GETEST_WORDS=1 build/getest.exe -t trace.mpgtrace jit.bin
#   GETEST_NOLOG=1 GETEST_WORDS=1 GETEST_HLE=1 build/getest.exe -t trace.mpgtrace hle.bin
#   python tools/re/hlewords.py jit.bin hle.bin
#
# getest's out.bin with GETEST_WORDS has, in order, a 4-word record per raster word (0xFFFFFFFC,
# register, bits 31:0, bits 47:32) and, before each tagged FIFO command, a marker (0xFFFFFFFB, tag,
# its word, 0).  The words are grouped under the command they followed and compared command by
# command (the GEs run inside the CP's sends, so a command's words are the ones before the next
# command's marker; a command the CP runs as a stream until the next tag shows its words there).
# Prints the first N commands whose words differ (default 1), with the words of both.
# --dump OUT TAG [K]: the words of the first K (default 3) commands with that tag (hex, 0x1C0 = u.hi C0).
import sys, struct

R = ['u.lo', 'u.hi', 'p.lo', 'p.hi']
def tname(t): return '%s %02X' % (R[t >> 8], t & 0xff)

def commands(path):
    d = open(path, 'rb').read()
    w = struct.unpack('<%dI' % (len(d) // 4), d[:len(d) // 4 * 4])
    cmds = []                                     # [tag, word, [(reg, 48-bit word)]]
    i = 0
    while i + 3 < len(w):
        k = w[i]
        if k == 0xFFFFFFFB:
            cmds.append([w[i + 1], w[i + 2], []]); i += 4; continue
        if k == 0xFFFFFFFC:
            if cmds: cmds[-1][2].append((w[i + 1], w[i + 3] << 32 | w[i + 2]))
            i += 4; continue
        i += 1
    return cmds

def fmt(words, limit=60):
    return ' '.join('%02x:%012x' % x for x in words[:limit]) + (' ...(%d)' % len(words) if len(words) > limit else '')

def main():
    a = sys.argv[1:]
    if a and a[0] == '--dump':
        cmds = commands(a[1]); tag = int(a[2], 16); k = int(a[3]) if len(a) > 3 else 3
        for i, (t, w0, words) in enumerate(cmds):
            if t == tag and k > 0:
                k -= 1
                print('command %d, %s %08x: %d words' % (i, tname(t), w0, len(words)))
                print('   ' + fmt(words, 200))
        return
    limit = 1
    if '-n' in a:
        i = a.index('-n'); limit = int(a[i + 1]); del a[i:i + 2]
    if len(a) != 2: sys.exit('usage: hlewords.py JIT_OUT HLE_OUT [-n N] | --dump OUT TAG [K]')
    x, y = commands(a[0]), commands(a[1])
    if len(x) != len(y): print('commands: JIT %d, HLE %d' % (len(x), len(y)))
    bad = same = 0
    for i, (p, q) in enumerate(zip(x, y)):
        if p[0] != q[0]:
            print('the commands themselves differ at %d: %s / %s' % (i, tname(p[0]), tname(q[0]))); bad += 1; break
        if p[2] == q[2]:
            same += 1 if p[2] else 0; continue
        bad += 1
        if bad <= limit:
            print('command %d, %s %08x: JIT %d words, HLE %d' % (i, tname(p[0]), p[1], len(p[2]), len(q[2])))
            print('   JIT: ' + fmt(p[2]))
            print('   HLE: ' + fmt(q[2]))
        if bad >= limit: break
    print('%d commands with words the same%s' % (same, ', stopped at a difference' if bad else ''))
    sys.exit(1 if bad else 0)

main()
