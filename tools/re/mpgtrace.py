# mpgtrace.py -- read an MPG trace written by the emulator (b2r -G GE8prom.u -g file;
# format in sys/mpg.asm): 8-byte records, u32 kind << 28 | be << 24 | offset, u32 data.
#
#   python mpgtrace.py trace            summary: record counts, FIFO commands in order
#   import mpgtrace; mpgtrace.records(path) -> iterator of (kind, be, offset, data)
import struct, sys, collections

FIFO, RWRITE, RREAD, VCWRITE, VCREAD, GESTORE, GEFINTR, THREEWAY = 1, 2, 3, 4, 5, 6, 7, 8
KIND = {1: 'fifo', 2: 'reg write', 3: 'reg read', 4: 'vc write', 5: 'vc read',
        6: 'GE MPG-side store', 7: 'GEF interrupt', 8: '3-way write'}   # 8: be = end, off = halfword, data = pa
# 6: off = register | high word << 8 (address bit 2; traces from 2026-11-02 on)

def records(path):
    d = open(path, 'rb').read()
    for a, v in struct.iter_unpack('<II', d[:len(d) // 8 * 8]):
        yield a >> 28, (a >> 24) & 15, a & 0xffffff, v

def fifo_commands(path):
    """FIFO stores grouped into commands: (tag, [command word, data words...])."""
    cmds = []
    for k, be, off, v in records(path):
        if k != FIFO: continue
        tag = (off >> 3) & 0x3ff
        if tag == 0 and cmds: cmds[-1][1].append(v)
        else: cmds.append((tag, [v]))
    return cmds

def tagname(tag):
    region = ('u.lo', 'u.hi', 'p.lo', 'p.hi')[tag >> 8]
    return '%s %02x' % (region, tag & 0xff)

if __name__ == '__main__':
    path = sys.argv[1]
    c = collections.Counter(); regs = collections.Counter()
    for k, be, off, v in records(path):
        c[KIND.get(k, k)] += 1
        if k in (RWRITE, RREAD): regs[(KIND[k], off)] += 1
    print('records:', dict(c))
    print('registers:', ', '.join('%s %03x x%d' % (k, o, n) for (k, o), n in sorted(regs.items(), key=lambda x: (x[0][1], x[0][0]))))
    cmds = fifo_commands(path)
    print('%d FIFO commands:' % len(cmds))
    run = None
    for tag, words in cmds + [(None, [])]:
        key = (tag, len(words))
        if run and run[0] == key: run[1] += 1; continue
        if run: print('  %-8s %4d words%s' % (tagname(run[0][0]), run[0][1], ' x%d' % run[1] if run[1] > 1 else '') + ('   first %s' % ' '.join('%08x' % w for w in run[2][:6])))
        run = [key, 1, words] if tag is not None else None
