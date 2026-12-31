# pickscan.py -- GL picking, selection and feedback in an MPG trace (b2r -G ... -g FILE), and
# what the host gets back (docs/re-pick.md).
#
#   python tools/re/pickscan.py trace [--words]
#
# The kernel brackets every pick (IRIS GL pick/gselect, feedback; also its DMA reads) with p.hi 11
# (the user buffer's page list, offset, word count) and p.hi 12 (CPU, 5 = PICKFEED, a cookie); the
# GEs answer the second with a GEF message whose third word, kcomm[2], gives the words left in the
# buffer (22:0) and "no overrun" (bit 23).  The script replays the GEs' ODMA stores in trace order
# as sys/mpg.asm odma_run does (two register sets, Swap, the count) twice: without the Save
# registers 0x67-0x6a (the emulator before 2026-11-13) and with them (the other set's register as
# one data word), and prints per pickfeed: the FIFO side, the hit records written into the buffer
# (IRIS GL's 16-bit n, seq, names...) and the count each model gives endpick / endselect.
# --words lists every ODMA word of the pickfeed.  Records are streamed: GBs are fine (~50 MB/s).
import struct, sys

TAGS = {0x311: 'p.hi 11 start pickfeed', 0x312: 'p.hi 12 finish pickfeed', 0x149: 'u.hi 49 select mode',
        0x148: 'u.hi 48 feedback mode', 0x0b7: 'u.lo B7 initnames', 0x0b8: 'u.lo B8 loadname',
        0x0b9: 'u.lo B9 pushname', 0x0ba: 'u.lo BA popname'}

class Odma:
    """The MPG's two ODMA register sets as sys/mpg.asm keeps them: [list, position, count]."""
    def __init__(self, saves):
        self.saves = saves
        self.cur, self.oth = [0, 0, 0], [0, 0, 0]
        self.mem = {}                              # (list, byte position) -> the last word there
        self.log = None                            # [(list, pos, word, how)] while following a pick
    def word(self, w, how):
        c = self.cur
        if c[2] & 0x7fffff:
            c[2] -= 1
            self.mem[(c[0], c[1])] = w
            if self.log is not None: self.log.append((c[0], c[1], w, how))
            c[1] += 4
        else:
            if c[2] & 0x800000: how += ' (overrun: dropped, bit 23 cleared)'
            else: how += ' (dropped)'
            c[2] &= ~0x800000
            if self.log is not None: self.log.append((c[0], c[1], w, how))
    def store(self, reg, v):
        if reg in (0x60, 0x160): self.word(v, 'data')
        elif reg == 0x61: self.cur[1] = v
        elif reg == 0x62: self.cur[0] = v
        elif reg == 0x63: self.cur[2] = v
        elif reg == 0x66: self.cur, self.oth = self.oth, self.cur
        elif 0x67 <= reg <= 0x6a and self.saves:   # Offset, WC, PTP Save (LE: not followed here)
            self.word((self.oth[1], self.oth[2], self.oth[0], 0)[reg - 0x67], 'save %02x' % reg)

def records(path):
    with open(path, 'rb') as f:
        while True:
            b = f.read(1 << 26)
            if not b: break
            yield from struct.iter_unpack('<II', b[:len(b) // 8 * 8])

def hits(words):
    """IRIS GL hit records in 16-bit halves: n, seq, n names, padded to a word (ge.u sub_FFEB3618)."""
    h = []
    for w in words: h += [w >> 16, w & 0xffff]
    out, i = [], 0
    while i < len(h):
        n = h[i]
        if n == 0: out.append('0'); i += 2; continue
        out.append('[n=%d seq=%d names=%s]' % (n, h[i + 1] if i + 1 < len(h) else -1,
                                                ','.join(str(x) for x in h[i + 2:i + 2 + n])))
        i += 2 + n + (n & 1)
    return ' '.join(out) or '(none)'

def main():
    path = sys.argv[1]
    show_words = '--words' in sys.argv
    old, new = Odma(False), Odma(True)
    kcomm = None                                   # the GEF messages' (list, offset)
    msg_open = False                               # 0x50 = 0 seen: the next data word is a code
    pick = None
    cmd, cmdwords = None, []
    npicks = 0

    def endcmd():
        nonlocal cmd, cmdwords, pick
        if cmd in TAGS:
            if cmd == 0x311:
                pick = {'start': cmdwords[:], 'events': [], 'log': []}
                new.log = pick['log']
            if pick is not None:
                pick['events'].append('%-24s %s' % (TAGS[cmd], ' '.join('%08x' % w for w in cmdwords)))
        cmd, cmdwords = None, []

    for a, v in records(path):
        kind, off = a >> 28, a & 0xffffff
        if kind == 1:                              # FIFO store
            tag = (off >> 3) & 0x3ff
            if tag:
                endcmd()
                cmd, cmdwords = tag, [v]
                if tag == 0x312 and pick is not None: pick['finish'] = True
            elif cmd is not None:
                cmdwords.append(v)
        elif kind == 6:                            # GE MPG-side store
            reg = off & 0x1ff
            if reg == 0x50 and not (v & 0x1000): msg_open = True
            old.store(reg, v); new.store(reg, v)
            if reg in (0x60, 0x160) and msg_open:
                msg_open = False
                kcomm = (old.cur[0], old.cur[1] - 4)
                if pick is not None and pick.get('finish') and v == 5: pick['msg'] = True
        elif kind == 7 and pick is not None and pick.get('msg'):   # the PICKFEED interrupt
            endcmd()
            npicks += 1
            p, st = pick, pick['start']
            print('=== pickfeed %d: list %08x, offset %x, %d words' % (npicks, st[0], st[1] if len(st) > 1 else 0,
                                                                     st[2] if len(st) > 2 else 0))
            names = sum(1 for e in p['events'] if 'name' in e)
            for e in p['events']:
                if 'name' not in e or names <= 8: print('   ', e)
            if names > 8: print('    (%d name-stack commands)' % names)
            buf = [w for (l, pos, w, how) in p['log'] if l == st[0] and how == 'data']
            print('    hit words in the buffer: %d: %s' % (len(buf), hits(buf)[:1500]))
            if show_words:
                for (l, pos, w, how) in p['log']: print('      list %08x pos %05x  %08x  %s' % (l, pos, w, how))
            total = st[2] if len(st) > 2 else 0
            for name, o in (('Saves dropped (before)', old), ('Saves modelled (now)', new)):
                k = [o.mem.get((kcomm[0], kcomm[1] + 4 * i)) for i in range(3)]
                s = '    %-22s kcomm[0..2] %s' % (name, ' '.join('%08x' % x if x is not None else '--------' for x in k))
                if k[2] is not None:
                    s += ' -> endpick: %d words, overrun %d' % (total - (k[2] & 0x7fffff), 0 if k[2] & 0x800000 else 1)
                print(s)
            pick = None
            new.log = None
    print('%d pickfeeds' % npicks)

if __name__ == '__main__':
    main()
