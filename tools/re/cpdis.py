# cpdis.py <raw cp image>
# Python port of Ty's cpdisasm decoder (ucsrc.h) for RAW CP images:
# big-endian 32-bit words, a dispatch table of 16-bit uop addresses (two per word,
# low half first, as cpdisasm reads them after its dword swap), then uops.
# The table's length is the smallest target address in it; uop i is at address
# table_words + i.  Dispatch index: < 0x4000 -> user lo, (state_lo << 8) | cmd;
# >= 0x4000 -> (state_hi << 10) | (region << 8) | cmd, region 0..3 =
# USER_XX, USER_HI, PRIV_LO, PRIV_HI.  Names: cpdisasm's where nothing better is known, and
# where the ide's CP2_func tests pinned the behaviour down (tools/re/repipe/cp.c has the semantics):
#   SHPUSH / SHCOPY / SHSWAP   shadow stages: 1 -> 2 and 0 -> 1 / 0 -> 1 / swap 1 and 2
#   WR flags: OUT the packet slot, SH its shadow (stage 0), ORL imm | latch, SHL16 imm << 16;
#   .END closes the packet (.26 on slot 01), .NEXT steps to the next GE (.27), .ALL broadcasts
#   WR.D sources: POP, POP.SW (through the swap modes), PEEK, SH0-SH2 (shadow stages), a register
#   WR.D conversion of a FIFO word, one token: u/s (signed) 8/12/16/32, n normalised, .b0-3 byte,
#   .f0-1 12-bit field, .h0-1 half, /256 /4096 /65536 scale, ~ follows CVSWAP; f32 (denormals
#   flushed), f64.hi / f64.lo (double -> single), raw, raw64.hi / raw64.lo, h16 / h16<<16 /
#   h16|L / h16s (the low half: as is, shifted, ORed into the latch, sign-extended)
import sys, struct, collections

d = open(sys.argv[1], 'rb').read()
W = struct.unpack('>%dI' % (len(d) // 4), d[:len(d) // 4 * 4])
n = len(W)
tab = []
lim = n
for i, w in enumerate(W):
    if i >= lim: break
    for h in (w & 0xffff, w >> 16):
        tab.append(h)
    lim = min(lim, w & 0xffff, w >> 16)
tab = tab[:lim * 2]
base = lim
uops = W[base:]

REG = {0x00: 'TEMP', 0x09: 'NONFILLPOLYMODE', 0x0a: 'LINESTYLE', 0x0b: 'POLYSMOOTH', 0x0c: 'RGBMODE',
       0x0d: 'GLFLAT', 0x0e: 'CONCAVE', 0x0f: 'TEXTURING', 0x13: 'CTR0', 0x14: 'CTR1', 0x1a: 'PBCOUNT',
       0x1b: 'PBEND', 0x1c: 'PBCONTINUE', 0x1d: 'STATE', 0x38: 'PC', 0x39: 'RESTART',
       0x10: 'FLAGSRC', 0x11: 'FLAGCLR', 0x12: 'FLAGSET',      # FLAGS n (GUESS: cp.c)
       0x2a: 'SWMODE',                                         # reads SWSEL << 8 | SWBYTE << 4 | SWEN
       0x50: 'CVSWAP', 0x51: 'F64SWAP', 0x52: 'CLAMP',         # conversion modes (bit 0)
       0x70: 'SWEN', 0x71: 'SWBYTE', 0x72: 'SWSEL'}            # POP.SW modes
def reg(r): return REG.get(r, '[%d][%d%x]' % ((r >> 5) & 3, (r >> 4) & 1, r & 0xf))

# Labels: dispatch entries grouped per target.  States are collapsed into a mask.
REGION = ['USER,XX', 'USER,HI', 'PRIV,LO', 'PRIV,HI']
lab = collections.defaultdict(lambda: collections.defaultdict(set))
for e, a in enumerate(tab):
    if e < 0x4000: lab[a][('USER,LO', e & 0xff)].add('L%d' % ((e >> 8) & 0x3f))
    else:
        e2 = e - 0x4000 if e >= 0x4000 else e
        lab[a][(REGION[(e >> 8) & 3], e & 0xff)].add('H%d' % ((e >> 10) & 0xf))
# Most commands in most states go to a common "invalid" handler; find it to keep output short.
cnt = collections.Counter(tab)
common = {a for a, c in cnt.most_common(3) if c > 256}

def cv(u):
    """The WR.D conversion token (bits 17:11) of a FIFO word."""
    f = (u >> 15) & 7; sg = 's' if (u >> 14) & 1 else 'u'; n = (u >> 13) & 1; sel = (u >> 11) & 3
    tilde = '~' if (u >> 17) & 1 else ''
    if f == 7:
        if n and (u >> 14) & 1: return ('h16', 'h16<<16', 'h16|L', 'h16s')[sel]
        if n: return ('raw', 'raw', 'raw64.lo', 'raw64.hi')[sel] if not (u >> 14) & 1 else 'raw'
        if (u >> 14) & 1: return 'f32'
        if (u >> 12) & 1: return 'f64.lo' if sel & 1 else 'f64.hi'
        return 'raw'
    if f in (0, 4): return '%s8%s.b%d%s' % (sg, 'n' if n else '', sel, tilde)
    if f in (1, 5): return '%s12%s.f%d%s' % (sg, 'n' if n else '', sel & 1, tilde)
    if f in (2, 6):
        b12 = (u >> 12) & 1
        tail = 'n' if n and b12 else ''
        sc = '' if (n and b12) else '/4096' if n else '/256' if b12 else ''
        return '%s16%s.h%d%s%s' % (sg, tail, sel & 1, sc, tilde)
    return '%s32%s' % (sg, 'n' if n else ('', '/256', '/4096', '/65536')[sel])

def flags(u):
    return (('.ALL' if u >> 28 & 1 else '') + ('.NEXT' if u >> 27 & 1 else '') +
            (('.END' if (u >> 21) & 0x1f == 1 else '.26') if u >> 26 & 1 else ''))

def dis(u):
    c = u >> 30
    if c == 0:
        op = (u >> 25) & 0xf; r = (u >> 18) & 0x7f; imm = u & 0xffff
        nm = ["NOP", "MOV", "POP", "DEC", "INC", "FLAGS", "A06", "A07", "SHSWAP", "SHCOPY", "SHPUSH", "A0B", "A0C", "A0D", "A0E", "A0F"][op]
        if op == 0 or op >= 8: return nm
        if op == 5: return 'FLAGS 0x%x' % r
        s = nm + ' ' + reg(r)
        if op == 1:
            if r == 0x1d: s += ', STATE_HI_LO(H%d, L%d)' % ((imm >> 6) & 0xf, imm & 0x3f)
            elif r in (0x1b, 0x1c): s += ', loc_%04x' % imm
            else: s += ', 0x%04x' % imm
        return s
    if c == 1:
        op = (u >> 28) & 3; dst = (u >> 23) & 0x1f; inv = (u >> 22) & 1; src = (u >> 16) & 0x3f; imm = u & 0xffff
        s = ["BR", "BEQ", "BNE", "B03"][op] + ('.I' if inv else '')
        if op in (1, 2, 3): s += ' %s, 0x%x,' % (reg(dst), src)
        return s + ' loc_%04x' % imm
    if c == 2:
        if u in (0x90000000, 0xb0000000): return 'SYNC'
        s = 'WR.I' + flags(u) + ' [%02x], ' % ((u >> 21) & 0x1f)
        for b, nm in ((20, 'OUT'), (19, 'SH'), (18, 'ORL'), (17, 'SHL16'), (16, '16')):
            if u >> b & 1: s += nm + ', '
        return s + '0x%04x' % (u & 0xffff)
    s = 'WR.D' + flags(u) + ' [%02x]' % ((u >> 21) & 0x1f)
    for b, nm in ((20, 'OUT'), (19, 'SH')):
        if u >> b & 1: s += ', ' + nm
    src = (u >> 8) & 7; fifo = True
    if (u >> 18) & 1: s += ', POP.SW' if src & 1 else ', POP'
    elif src == 7: s += ', ' + reg((u >> 1) & 0x3f); fifo = False
    elif src >= 4: s += ', SH%d' % (src - 4); fifo = False
    elif src == 0: s += ', PEEK'
    else: s += ', src%d?' % src; fifo = False
    if fifo: s += ', ' + cv(u)
    if src != 7 and (u >> 1) & 0x3f: s += ', bits6:1=0x%x?' % ((u >> 1) & 0x3f)
    return s

targets = set()
for u in uops:
    if u >> 30 == 1: targets.add(u & 0xffff)
    if u >> 30 == 0 and ((u >> 25) & 0xf) == 1 and ((u >> 18) & 0x7f) in (0x1b, 0x1c): targets.add(u & 0xffff)
print('// table %d entries (%d words), %d uops at 0x%04x; common handlers %s' % (len(tab), base, len(uops), base,
      ' '.join('%04x(x%d)' % (a, cnt[a]) for a in sorted(common))))
for i, u in enumerate(uops):
    a = base + i
    if a in lab or a in targets:
        print()
        for (rg, cmd), st in sorted(lab.get(a, {}).items()):
            if a in common: continue
            print('CMD(%s,%02X,%s)' % (rg, cmd, ','.join(sorted(st, key=lambda x: (x[0], int(x[1:])))) if len(st) < 8 else '%d states' % len(st)))
        if a in common: print('// common handler (%d dispatch entries)' % cnt[a])
        if a in targets: print('loc_%04x:' % a)
    stop = 'STOP' if (0b10100010 >> ((u >> 29) & 7)) & 1 else '    '
    print('%s    %-60s // %04x %08x' % (stop, dis(u), a, u))
