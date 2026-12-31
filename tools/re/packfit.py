# packfit.py trace.mpgtrace ide.log -- check the MPG packer's rules (sys/mpg.asm pk_store,
# docs/re-gef.md "The packer") against the RE diagnostics' MPG1_func.
#
# The run: under IRIX, /usr/gfx/gfxinit, then /usr/diags/RE/bin/ide with
# "printmask=15;exitmask=0;logmask=15;" and "MPG1_func", recorded with -g (build/old/p4/pack2_drive.txt).
# The Packer, Converter and Pack Convert subtests print each word they got wrong with the word
# they expected ("data[i] is X, should be Y"); with an emulator that doesn't model the packer
# every word is wrong, so the log holds all 256 expected words.  The trace's
# GE MPG-side stores (kind 6, register | high word << 8) are what each subtest's GE program sent;
# each subtest starts with its ODMA word count (0x9a, 0x60, 6).  This replays the stores through
# the rules and compares.  The rules here are the emulator's, written out slowly.
# Its inputs, that run's trace and log (build/re/pack2.mpgtrace, build/re/pack2.drive.log), are
# gone (retired 2026-11-29).
import sys, re
import os
sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
import mpgtrace

SIZE = [1, 4, 8, 12, 16, 24, 32, 32]                    # ComponentSize -> bits

def unitrev(w, ds):
    """The units of 1 << ds bytes in the word, in reverse order."""
    b = w.to_bytes(4, 'big'); u = 1 << min(ds, 2)
    return int.from_bytes(b''.join([b[i:i + u] for i in range(0, 4, u)][::-1]), 'big')

def bytesrev(w): return int.from_bytes(w.to_bytes(4, 'big')[::-1], 'big')

class Packer:
    def __init__(s):
        s.comp = [5, 0, 0, 0]; s.tp = 0; s.mask = 0xffffffff; s.cs = 6; s.so = 0; s.dir = 0
        s.end = 3; s.ds = 2; s.img = [0, 0]; s.buf = 0; s.pos = 0; s.dirty = 0; s.out = []
        s.lo = None

    def emit(s):
        w, e = s.img[s.buf], s.end
        if e == 0: w = unitrev(w, s.ds)                  # the units reversed
        elif e == 1: w = bytesrev(unitrev(w, s.ds))      # the bytes inside each unit swapped
        elif e == 2: w = bytesrev(w)
        s.out.append(w); s.dirty = 0

    def conv(s, x, ci):
        if ci == 5:
            if s.tp == 0: return x & 0xffffffff
            f = x & 0xfff
        else: f = (x >> (12 * (ci - 1))) & 0xfff
        return [f, f >> 8, f >> 4, (f << 4) | (f >> 8)][s.tp]

    def put(s, v, n):
        m = (1 << n) - 1
        sh = s.pos if s.dir else 32 - s.pos - n
        s.img[s.buf] = (s.img[s.buf] & ~(m << sh) & 0xffffffff) | ((v & m) << sh)
        s.dirty = 1; s.pos += n
        if s.pos >= 32: s.emit(); s.pos = 0; s.buf ^= 1  # a full word: the other buffer

    def insert(s, v):
        n = SIZE[s.cs]; v &= (1 << n) - 1; k = 32 - s.pos
        if n <= k: s.put(v, n)
        elif s.dir: s.put(v, k); s.put(v >> k, n - k)  # the low bits first
        else: s.put(v >> (n - k), k); s.put(v, n - k)  # the high bits first

    def pixel(s, x):
        for ci in s.comp:
            if ci == 0: break                          # (ends the list: ge.u writes no further)
            if 1 <= ci <= 5: s.insert(s.conv(x, ci) & s.mask)

    def store(s, reg, v, high):                        # (the diagnostics use conversion code 0)
        if reg == 0x20:
            if high: s.pixel((s.lo or 0) | (v & 0xffff) << 32); s.lo = None
            else:
                if s.lo is not None: s.pixel(s.lo)
                s.lo = v
            return
        if s.lo is not None: s.pixel(s.lo); s.lo = None
        if high: return
        if reg == 0x21: s.pos = s.so; s.dirty = 0; s.buf = s.dir
        elif reg == 0x22:
            if s.dirty: s.emit()
            s.pos = 0
        elif 0x24 <= reg <= 0x27: s.comp[reg - 0x24] = v & 7
        elif reg == 0x28: s.tp = v & 3
        elif reg == 0x29: s.mask = v
        elif reg == 0x2a: s.cs = v & 7
        elif reg == 0x2b: s.so = v & 31
        elif reg == 0x2c: s.dir = v & 1
        elif reg == 0x30: s.end = v & 3
        elif reg == 0x31: s.ds = v & 3

def expected(log):
    exp = {}
    for l in open(log, encoding='latin1'):
        m = re.search(r'MPG1_func: ([\w ]+): data\[(\d+)\] is 0x([0-9a-f]+), should be 0x([0-9a-f]+)', l)
        if m: exp.setdefault(m.group(1), {})[int(m.group(2))] = int(m.group(4), 16)
    return exp

if __name__ == '__main__':
    exp = expected(sys.argv[2])
    runs = []; cur = None
    for k, be, off, v in mpgtrace.records(sys.argv[1]):
        if k != mpgtrace.GESTORE: continue
        reg, high = off & 0xff, (off >> 8) & 1
        if reg == 0x63 and v in (0x9a, 0x60, 0x6): cur = Packer(); runs.append(cur); continue
        if cur and 0x20 <= reg < 0x40: cur.store(reg, v, high)
    ok = True
    for name, p in zip(['Packer', 'Converter', 'Pack Convert'], runs[-3:]):
        want = [exp.get(name, {})[i] for i in sorted(exp.get(name, {}))]
        bad = [i for i in range(max(len(want), len(p.out)))
               if i >= len(p.out) or i >= len(want) or p.out[i] != want[i]]
        print('%-12s %d words expected, %d made, %d differ' % (name, len(want), len(p.out), len(bad)))
        for i in bad[:8]:
            print('   [%d] made %s, expected %s' % (i, '%08x' % p.out[i] if i < len(p.out) else '-',
                                                   '%08x' % want[i] if i < len(want) else '-'))
        ok &= not bad and len(want) > 0
    print('PASS' if ok else 'FAIL')
    sys.exit(0 if ok else 1)
