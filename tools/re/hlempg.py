# hlempg.py TRACE HLE_SEQ [-n N]: venice HLE's MPG-side stores against the GEs' own (docs/re-hle.md
# "The decoder's check").
#
#   GETEST_HLE=1 GETEST_NOLOG=1 GETEST_HLESEQ=hle.txt build/getest.exe -t trace.mpgtrace out.bin
#   python tools/re/hlempg.py trace.mpgtrace hle.txt
#
# The trace's kind 6 records are the stores the GEs made running the guest's microcode, live (the
# JIT); the HLE's are the "> reg value high" lines GETEST_HLESEQ writes after each command.  Both
# are taken over the GL era (gfxinit's p.hi 01, its first word 5 or more) and given to the tagged
# command they came after (in-band commands are data words in the trace).  Only the registers the
# MPG acts on count (sys/mpg.asm mpg_gef_store): 0x10, 0x50, 0x60-0x63, 0x65-0x6a (the host's:
# compared command by command) and 0x41 / 0x42 (the DG2's: compared as one stream, since ge.u
# sends some of a command's last DG2 write with the next command's first store).
#
# What the HLE makes differently on purpose, and isn't counted as a difference:
#   - the light save's content (p.hi 15): the 156 words after 0x319, and the PC and RESTART;
#   - PRINTF's characters (kmap's own string);
#   - a read's pixels (u.hi FF after u.hi 87, 86, 80, 81 or 82): the HLE sends them as ODMA data
#     words (0x60), the GEs as reference words through the MPG's packer (0x20-0x31: not compared
#     here; hleprobe.py's "reads" probes do); the count before readpixels' and readRGB's (u.hi 81,
#     82) is compared; a DMA read's (u.hi FF while p.hi 11's buffer is open: no rdata set-up, no
#     flag, only the pixels) are counted apart, with the HLE's words;
# Counted apart:
#   - the trace's other PRINTF messages: errors the emulator that recorded the 2026-11-01 corpus made
#     the GEs print (ideas1's "GEcount not valid", bt2's "Bad CP command order"; today's JIT
#     replaying them prints none);
# What the HLE doesn't make yet, counted apart:
#   - readbacks through the context's rmap pages (IRIS GL's get* and the like).
# Must be a trace recorded with the pipe on the CPU's thread (no -H), so that each store follows the
# command that made it: the corpus of 2026-11-01 (wm1, xt5, bt2, click6, ep4, ov*, ideas*).
#
# An Onyx's trace (its first record reads the FCG's board ID at 0) has the same commands and registers
# under other numbers (sys/mpg.asm fcg_regs, gfx/hlefcg.inc): the class Fcg below.
import sys, os, collections
sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
import mpgtrace

class Mpg:
    HOST = {0x10, 0x50, 0x60, 0x61, 0x62, 0x63, 0x65, 0x66, 0x67, 0x68, 0x69, 0x6a}
    VC = {0x41, 0x42}
    PAGE, AT = 0x62, 0                            # the ODMA's page register; a page command's word with it
    CTX = 0x319                                   # the light context's first word
    LSAVE, KMAP, PIXGO, RMAP, BUF, FEED, INITCTX = 0x315, 0x30b, 0x1ff, 0x30c, 0x311, 0x312, 0x313
    READS, SPANS = {0x180, 0x181, 0x182, 0x186, 0x187}, {0x181, 0x182}    # (the reads; those with a count)
class Fcg:
    HOST = {0x10, 0x60, 0x61, 0x63, 0x65, 0x66, 0x67, 0x68, 0x6f}
    VC = {0x40, 0x41}
    PAGE, AT = 0x61, 1
    CTX = 0x3ed
    LSAVE, KMAP, PIXGO, RMAP, BUF, FEED, INITCTX = 0x3ee, 0x320, 0x180, 0x382, 0x358, 0x398, 0x38a
    READS, SPANS = {0x1c6, 0x154, 0x194, 0x0e1, 0x086}, {0x154, 0x194}
B = Mpg                                           # (main: the trace's)
R = ['u.lo', 'u.hi', 'p.lo', 'p.hi']
def tname(t): return '%s %02X' % (R[t >> 8], t & 0xff)

def from_trace(path):
    cmds = []                                     # [tag, first words, [host stores], [vc stores]]
    gl = False
    for kind, be, off, data in mpgtrace.records(path):
        if kind == 1:
            tag = (off >> 3) & 0x3ff
            if tag == 0x301: gl = data >= 5
            if tag == 0x3f7: continue             # (a CP load, a second gfxinit's: the pipe's)
            if gl and tag: cmds.append([tag, [data], [], []])
            elif gl and len(cmds[-1][1]) < 2: cmds[-1][1].append(data)
        elif kind == 6 and cmds:
            r = off & 0xff                        # (newer traces: bit 8 = the high word of a
            if r in B.HOST: cmds[-1][2].append((r, data))   # 64-bit store, sys/mpg.asm)
            elif r in B.VC: cmds[-1][3].append((r, data))
    return cmds

def from_hle(path):
    cmds = []
    for line in open(path):
        if line.startswith('>'):
            if not cmds: continue
            p = line.split()
            reg, val = int(p[1], 16), int(p[2], 16)
            if reg in B.HOST: cmds[-1][2].append((reg, val))
            elif reg in B.VC: cmds[-1][3].append((reg, val))
            continue
        p = line.split()
        if len(p) < 4 or 'i' in p[3]: continue    # (an in-band command: its stores go with the
        tag = int(p[2], 16)                       # tagged one before it, as in the trace)
        cmds.append([tag, [int(x, 16) for x in p[4:6]], [], []])
    return cmds

def canon(tag, st, span=False):
    # the light save's content, PRINTF's characters and a read's pixels out of the comparison (span:
    # the read that this u.hi FF makes has a count before them)
    out = []; i = 0
    while i < len(st):
        r, v = st[i]
        if tag == B.LSAVE and r == 0x60 and v == B.CTX:
            j = i + 1
            while j < len(st) and st[j][0] == 0x60: j += 1
            out.append((0x60, 'LIGHT CONTEXT (%d words)' % (j - i))); i = j; continue
        if r == 0x63 and tag == B.LSAVE and i + 6 <= len(st) and all(x[0] == 0x60 for x in st[i + 1:i + 6]):
            out.append((r, v)); out += [(0x60, 0)] * 3 + [(0x60, 'PC'), (0x60, 'RESTART')]; i += 6; continue
        if r == 0x60 and v == 1 and out and out[-1] == (0x65, 0):
            j = i + 1
            while j < len(st) and st[j][0] == 0x60: j += 1
            out.append((0x60, 'PRINTF TEXT')); i = j; continue
        if tag == B.PIXGO and r == 0x60 and v == 0 and out and out[-1] == (0x65, 0):
            j = i + 1                             # (a read's pixels: the HLE's as ODMA data, the
            while j < len(st) and st[j][0] == 0x60: j += 1   # GEs' through the packer)
            count = [(0x60, 'COUNT %x' % st[i + 1][1])] if span and j > i + 1 else []
            out += [(0x60, 0)] + count + [(0x60, 'READ PIXELS')]; i = j; continue
        out.append((r, v)); i += 1
    return out

def kinds(tag, st, rm):
    # what a store list is, for what the HLE doesn't make yet
    codes = [st[i + 1][1] for i in range(len(st) - 1) if st[i] == (0x65, 0) and st[i + 1][0] == 0x60]
    if codes and all(c == 1 for c in codes) and tag != B.KMAP: return 'PRINTF (the recording emulator\'s errors)'
    if rm and any(r == B.PAGE and v == rm for r, v in st): return 'readback (phase 3)'
    return None

def main():
    global B
    args = sys.argv[1:]
    limit = 3
    if '-n' in args:
        i = args.index('-n'); limit = int(args[i + 1]); del args[i:i + 2]
    if len(args) != 2: sys.exit('usage: hlempg.py TRACE HLE_SEQ [-n N]')
    first = next(mpgtrace.records(args[0]), None)
    if first and first[0] == 3 and first[2] == 0 and first[3] == 0xee180000: B = Fcg
    a, b = from_trace(args[0]), from_hle(args[1])
    if len(a) != len(b) or any(x[0] != y[0] for x, y in zip(a, b)):
        n = next((i for i, (x, y) in enumerate(zip(a, b)) if x[0] != y[0]), min(len(a), len(b)))
        if n < min(len(a), len(b)):
            print('the tagged commands differ at %d (trace %d, HLE %d): run hleseq.py first' % (n, len(a), len(b)))
            sys.exit(2)
        print('the first %d tagged commands compared (trace %d, HLE %d: the rest at the end only, as a'
              ' trace cut short leaves them)' % (n, len(a), len(b)))
        a, b = a[:n], b[:n]
    same = diff = 0; skipped = collections.Counter(); shown = 0; rm = None
    va, vb = [], []
    pf = False; dma = []; read = None
    for k, (x, y) in enumerate(zip(a, b)):
        tag = x[0]
        if tag in B.READS: read = tag             # (the next u.hi FF's)
        if tag == B.RMAP: rm = x[1][B.AT]         # (the active context's readback pages)
        if tag == B.BUF: pf = True                # (p.hi 11's buffer open: a read's pixels go there,
        elif tag in (B.FEED, B.INITCTX): pf = False   # gfx/hle.asm dma_read)
        va += x[3]
        vb += y[3]
        if not x[2] and not y[2]: continue
        if pf and tag == B.PIXGO and not x[2] and all(r == 0x60 for r, v in y[2]):
            dma.append(len(y[2])); continue
        cx, cy = (canon(tag, z[2], read in B.SPANS) for z in (x, y))
        if cx == cy: same += 1; continue
        kd = kinds(tag, x[2], rm) if not y[2] else None
        if kd: skipped[kd] += 1; continue
        diff += 1
        if shown < limit:
            shown += 1
            print('command %d, %s: the GEs\' stores and the HLE\'s differ' % (k, tname(tag)))
            print('   GEs: %s' % ' '.join('%02x=%s' % (r, v if isinstance(v, str) else '%x' % v) for r, v in cx[:40]))
            print('   HLE: %s' % ' '.join('%02x=%s' % (r, v if isinstance(v, str) else '%x' % v) for r, v in cy[:40]))
    print('%d tagged commands; host stores: %d commands the same, %d differ' % (len(a), same, diff))
    if dma: print('   DMA reads (the GEs\' pixels through the packer, not compared): %d, the HLE\'s %d ODMA words' % (len(dma), sum(dma)))
    for kd, n in skipped.items(): print('   not made yet: %s: %d' % (kd, n))
    vsame = va == vb
    if not vsame:
        n = next((i for i, (p, q) in enumerate(zip(va, vb)) if p != q), min(len(va), len(vb)))
        print('DG2 writes differ at store %d of %d / %d:' % (n, len(va), len(vb)))
        print('   GEs: %s' % ' '.join('%02x=%x' % s for s in va[max(0, n - 4):n + 8]))
        print('   HLE: %s' % ' '.join('%02x=%x' % s for s in vb[max(0, n - 4):n + 8]))
    else:
        print('DG2 writes: %d stores, the same' % len(va))
    sys.exit(0 if not diff and vsame else 1)

main()
