# gef_scan.py OUT.bin: the GE -> MPG-side stores in a getest -t result (out.bin's log records), by
# register, and the GEF messages among them (0x50 = 0 ... 0x60 = code, arguments ... 0x50 = enable),
# by code, with PRINTF's text.  Written on 2026-11-09.
import sys, array, collections
f = open(sys.argv[1], 'rb')
regs = collections.Counter(); codes = collections.Counter(); texts = collections.Counter()
msg = None; nrec = 0; nmark = 0; per_ge = collections.Counter()
while True:
    b = f.read(64 << 20)
    if not b: break
    a = array.array('I'); a.frombytes(b[:len(b) & ~15])
    n = len(a) // 4
    nrec += n
    k = a[0::4]; ad = a[1::4]; va = a[2::4]; ge = a[3::4]
    for i in range(n):
        x = ad[i]
        if not (x & 0x10000): continue
        kk = k[i]
        if kk >= 0xFFFFFFF0: nmark += 1; continue
        if (kk & 0xff) != 1: continue
        r = (x >> 3) & 0x7f
        regs[r] += 1
        if r == 0x50:
            if va[i] == 0: msg = []
            elif msg is not None:
                if msg:
                    codes[msg[0]] += 1
                    if msg[0] == 1:
                        s = b''.join(w.to_bytes(4, 'big') for w in msg[1:])
                        s = s.split(b'\0')[0][:60]
                        texts[s] += 1; per_ge[ge[i]] += 1
                msg = None
        elif r == 0x60 and msg is not None and not (x & 4):
            msg.append(va[i])
print('records %d, markers on MPG-side addresses %d' % (nrec, nmark))
print('MPG-side stores by register:', ', '.join('%02x x%d' % (r, c) for r, c in regs.most_common()))
print('GEF messages by code:', dict(codes))
print('PRINTF by GE:', dict(per_ge))
for s, c in texts.most_common(12): print('  x%-6d %r' % (c, s))
