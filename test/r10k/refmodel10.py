"""
refmodel10.py - the Python reference model of the R10000 execution model (r10k/r10k.inc).

It is refmodel4.py's R4000 with what r10k.inc lists as different, and is chosen by an image's PRId
(0x09xx): refmodel4.py's `check` and `trace` commands and fuzz4.py use it by themselves.  Like that
model it is the second, independent implementation of the specification, written for obviousness:
the caches are arrays of named fields, not packed words; MADD computes with exact fractions; every
TLB write compares the new entry with all the others.

What r10k.inc leaves open, and so what the random tests keep away from (a "gap", refmodel4.py's
docstring), is what is left of refmodel4.py's list: TLBP's index bits after a miss, page masks that
aren't legal, FCR1 to FCR30, links that read what they write, COP0 codes without a name.
"""

import os
import sys

sys.path.append(os.path.join(os.path.dirname(os.path.abspath(__file__)), '..', 'r4k'))
import refmodel4 as rm
from refmodel4 import (M32, M64, KERNEL, SUPERVISOR, USER, SR_EXL, SR_ERL, SR_UX, SR_SX, SR_KX, SR_TS, SR_BEV,
                       Exc, sext, sext16, sext32)

PA40 = (1 << 40) - 1                        # physical addresses have 40 bits (um 237)
VPN2_R = 0xC0000FFFFFFFE000                 # R (63:62) and VPN2 (43:13) of a va / EntryHi
SR_XX, SR_CH, SR_CU2 = 1 << 31, 1 << 18, 1 << 30
C0_FRAMEMASK, C0_DIAG, C0_PERF = 21, 22, 25
PERF = 32                                   # where the model keeps register 25's four (bits 1:0)

C0_WMASK = dict(rm.C0_WMASK)
C0_WMASK.update({
    rm.C0_ENTRYLO0: 0xC0000003FFFFFFFF, rm.C0_ENTRYLO1: 0xC0000003FFFFFFFF, rm.C0_ENTRYHI: 0xC0000FFFFFFFE0FF,
    rm.C0_STATUS: 0xF67DFFFF, rm.C0_CONFIG: 0x7, rm.C0_WATCHHI: 0xFF, rm.C0_XCONTEXT: 0xFFFFFFE000000000,
    rm.C0_ECC: 0x3FF, C0_FRAMEMASK: 0xFFFF, C0_DIAG: 0x0043CFFB,
    PERF: 0x1FF, PERF + 1: M32, PERF + 2: 0x1FF, PERF + 3: M32})
C0_EXISTS = set(rm.C0_EXISTS) | {C0_FRAMEMASK, C0_DIAG, PERF, PERF + 1, PERF + 2, PERF + 3}

# ════════════════════════════════════════════════════════════════════════════════════════════════
#  The decoder: MIPS IV (isa tables A-40 to A-42, B-12 to B-14)
# ════════════════════════════════════════════════════════════════════════════════════════════════
COP1X = {0: 'LWXC1', 1: 'LDXC1', 8: 'SWXC1', 9: 'SDXC1', 15: 'PREFX', 32: 'FMA', 33: 'FMA', 40: 'FMA', 41: 'FMA',
         48: 'FMA', 49: 'FMA', 56: 'FMA', 57: 'FMA'}
FMA = {4: ('ADD', False), 5: ('SUB', False), 6: ('ADD', True), 7: ('SUB', True)}     # funct 5:3 -> op, negated


def decode(w):
    """refmodel4.decode's tuple.  New names: MOVZ MOVN MOVCI PREF, LWXC1 ... FMA, 'COP1XU' a COP1X
    function that doesn't exist, 'COP1U' a COP1 rs below 16 that doesn't."""
    op, rs, fn = w >> 26, (w >> 21) & 31, w & 63
    d = rm.decode(w)
    name = d[0]
    if op == 0 and fn in (1, 10, 11):
        name = {1: 'MOVCI', 10: 'MOVZ', 11: 'MOVN'}[fn]
    elif op == 16 and rs >= 16 and fn == 16:
        name = 'RI'                                     # RFE (um 357)
    elif op == 17 and name == 'COP1X':
        name = 'COP1U'
    elif op == 19:
        name = COP1X.get(fn, 'COP1XU')
    elif op == 51:
        name = 'PREF'
    elif op == 59:
        name = 'RI'                                     # (the R4000's SWC3)
    return (name,) + d[1:]


# ════════════════════════════════════════════════════════════════════════════════════════════════
#  COP1: MIPS IV's operations (r10k.inc 8)
# ════════════════════════════════════════════════════════════════════════════════════════════════
def fp_fma(sub, neg, f, a, b, c, rmode, fs, en):
    """MADD and its kin: a * b, rounded, then + or - c, rounded -> (result, cause)"""
    kinds = [rm.fp_unpack(x, f)[0] for x in (a, b, c)]
    if 'qnan' in kinds or 'den' in kinds:
        return None, rm.FX_E
    if 'snan' in kinds:
        return rm.DEFAULT_NAN[f], rm.FX_V
    p, c1 = rm.fp_operation('MUL', f, f, 0, a, b, rmode, fs, en)
    if c1 & (rm.FX_E | rm.FX_V):
        return p, c1
    r, c2 = rm.fp_operation(sub, f, f, 0, p, c, rmode, fs, en)
    if c2 & rm.FX_E:
        return None, rm.FX_E
    if neg and not c2 & rm.FX_V:
        r ^= 1 << (rm.FMT_WIDTH[f] - 1)
    return r, c1 | c2


def fp_recip(root, f, a, rmode, fs, en):
    """RECIP = 1 / a, RSQRT = 1 / sqrt(a), each step rounded -> (result, cause)"""
    c1 = 0
    if root:
        a, c1 = rm.fp_operation('SQRT', f, f, 0, a, 0, rmode, fs, en)
        if c1 & (rm.FX_E | rm.FX_V):
            return a, c1
    one = {'S': 0x3F800000, 'D': 0x3FF0000000000000}[f]
    r, c2 = rm.fp_operation('DIV', f, f, 0, one, a, rmode, fs, en)
    return (None, rm.FX_E) if c2 & rm.FX_E else (r, c1 | c2)


# ════════════════════════════════════════════════════════════════════════════════════════════════
#  The caches, as CACHE sees them (r10k/r10kcache.asm's header, um 187-202, 279-283)
# ════════════════════════════════════════════════════════════════════════════════════════════════
# The secondary tag's check bits: bit i = the parity of the 26 bits {pa[39:18], PIdx, state} & [i] (um 178)
STAG_ECC = (0x1FF1111, 0x245222F, 0x10A40FF, 0x29184F0, 0x2620F42, 0x114FF04, 0x0A8F888)


class Line:
    """one line's tag: the fields that its cache has"""

    def __init__(self):
        self.pa = 0                                     # pa[39:12] (I, D) or pa[39:18] (S), as a number
        self.state = 0
        self.sp = self.tp = 0                           # parity of the state, of the tag (I, D)
        self.way = 0                                    # the secondary's way (D)
        self.mod = 0                                    # StateMod (D)
        self.pidx = self.ecc = 0                        # S


class Caches:
    def __init__(self, config):
        self.ssize = (512 << 10) << (config >> 16 & 7)
        self.sline = 128 if config >> 13 & 1 else 64
        self.i = [[Line() for _ in range(256)] for _ in range(2)]
        self.d = [[Line() for _ in range(512)] for _ in range(2)]
        self.s = {}                                     # (way, set) -> Line, made when touched
        self.lru_i, self.lru_d, self.mru = [0] * 256, [0] * 512, {}
        self.data = {}                                  # (cache, way, index) -> (value, check bits)

    def sec(self, way, n):
        return self.s.setdefault((way, n), Line())


# ════════════════════════════════════════════════════════════════════════════════════════════════
#  The CPU
# ════════════════════════════════════════════════════════════════════════════════════════════════
class R10000(rm.R4000):
    decode = staticmethod(decode)
    NTLB = 64
    FCR31_WMASK = 0xFF83FFFF
    # refmodel4.py's gaps that r10k.inc decides
    DECIDED = {'64-bit-op-in-32-bit-mode', 'status-ts-write', 'lladdr-high-bits', 'line-size-change-with-tags',
               'bc-rt-high-bits', 'fpu-unused-field', 'cop1-unnamed-rs'}

    def __init__(self, m, img):
        super().__init__(m, img)
        self.cp0 += [0] * 4                             # register 25's four
        self.dead = [True] * self.NTLB                  # entries that match nothing (r10k.inc 4, 5)

    def make_caches(self, img):
        self.caches = Caches(img.config)
        self.no_arrays = bool(img.flags & 4)            # r4k_cache_mode(cpu, 0)

    def gap(self, what):
        if what not in self.DECIDED:
            super().gap(what)

    def mips4(self):
        """MIPS IV's instructions work: any mode but user, or Status.XX (um 356)"""
        return self.mode() != USER or bool(self.cp0[rm.C0_STATUS] & SR_XX)

    def xmode(self, mode=None):
        """addresses are 64 bits wide: the kernel's without KX too, the others' with SX or UX (r10k.inc 4)"""
        mode = self.mode() if mode is None else mode
        return mode == KERNEL or super().xmode(mode)

    def ops64(self):
        return self.mode() == KERNEL or self.xmode()

    # ── exceptions (r10k.inc 5) ──────────────────────────────────────────────────────────────
    def take_exception(self, e):
        st, cause = self.cp0[rm.C0_STATUS], self.cp0[rm.C0_CAUSE]
        va = e.badva
        if va is not None and not self.xmode():
            va = sext32(va)                             # 32-bit mode: the address as used
        offset = 0x180
        if not st & SR_EXL:
            self.cp0[rm.C0_EPC] = (self.pc - (4 if self.in_ds else 0)) & M64
            cause = (cause | 1 << 31) if self.in_ds else (cause & ~(1 << 31))
            if e.refill:                                # by the space the address is in (um 334)
                wide = {0: SR_UX, 1: SR_SX, 3: SR_KX}[va >> 62]
                offset = 0x080 if st & wide else 0x000
        cause = (cause & ~0x7C) | e.code << 2
        if e.code == rm.EXC_CPU:
            cause = (cause & ~(3 << 28)) | e.ce << 28
        self.cp0[rm.C0_CAUSE] = cause & M32
        if va is not None:
            self.cp0[rm.C0_BADVADDR] = va
            if e.tlb:
                vpn2 = va >> 13
                self.cp0[rm.C0_ENTRYHI] = (va & VPN2_R) | (self.cp0[rm.C0_ENTRYHI] & 0xFF)
                self.cp0[rm.C0_CONTEXT] = (self.cp0[rm.C0_CONTEXT] >> 23 << 23) | (vpn2 & 0x7FFFF) << 4
                self.cp0[rm.C0_XCONTEXT] = ((self.cp0[rm.C0_XCONTEXT] >> 37 << 37) | (va >> 62) << 35
                                            | (vpn2 & 0x7FFFFFFF) << 4)
        self.cp0[rm.C0_STATUS] = st | SR_EXL
        self.pc = ((0xFFFFFFFFBFC00200 if st & SR_BEV else 0xFFFFFFFF80000000) + offset) & M64
        self.in_ds = False
        self.nexc += 1

    # ── addresses (r10k.inc 4) ───────────────────────────────────────────────────────────────
    def translate(self, va, acc):
        st, mode = self.cp0[rm.C0_STATUS], self.mode()
        if not self.xmode(mode):
            return super().translate(va, acc)           # 32-bit user or supervisor mode: as the R4000
        space, offset = va >> 62, va & ((1 << 62) - 1)
        if space == 0:
            if va < 1 << 31:
                return va if st & SR_ERL else self.tlb_map(va, acc)
            if va < 1 << 44 and st & SR_UX and not st & SR_ERL:
                return self.tlb_map(va, acc)
        elif space == 1:
            if mode != USER and offset < 1 << 44 and st & SR_SX:
                return self.tlb_map(va, acc)
        elif space == 2:
            c = va >> 59 & 7
            unused = (va >> 40) & (0x1FFFF if c in (2, 7) else 0x7FFFF)     # va[56:40] or va[58:40]
            if mode == KERNEL and st & SR_KX and unused == 0:
                return va & PA40
        elif va >= 0xFFFFFFFF80000000:
            seg = (va & M32) >> 29                      # 4 kseg0, 5 kseg1, 6 sseg, 7 kseg3
            if mode == KERNEL and seg in (4, 5):
                return va & 0x1FFFFFFF
            if mode == KERNEL or (mode == SUPERVISOR and seg == 6):
                return self.tlb_map(va, acc)
        elif mode == KERNEL and st & SR_KX and va < 0xC0000FFF00000000:
            return self.tlb_map(va, acc)
        raise Exc(rm.EXC_ADES if acc == 's' else rm.EXC_ADEL, badva=va)

    def tlb_lookup(self, va, asid):
        """the entry that matches: never more than one (tlb_write)"""
        hits = [i for i, (mask, hi, lo0, lo1) in enumerate(self.tlb)
                if not self.dead[i] and (va ^ hi) & VPN2_R & ~mask == 0 and (lo0 & 1 or hi & 0xFF == asid)]
        assert len(hits) <= 1, 'two TLB entries match %x' % va
        return hits[0] if hits else -1

    def tlb_map(self, va, acc):
        store = acc == 's'
        code = rm.EXC_TLBS if store else rm.EXC_TLBL
        i = self.tlb_lookup(va, self.cp0[rm.C0_ENTRYHI] & 0xFF)
        if i < 0:
            raise Exc(code, badva=va, tlb=True, refill=True)
        mask, hi, lo0, lo1 = self.tlb[i]
        page = ((mask >> 1) | 0xFFF) + 1                # a page's bytes, and the bit that picks one of two
        lo = lo1 if va & page else lo0
        if not lo & 2:
            raise Exc(code, badva=va, tlb=True)
        if store and not lo & 4:
            raise Exc(rm.EXC_MOD, badva=va, tlb=True)
        return ((lo >> 6 & 0xFFFFFFF) << 12) + (va & (page - 1))

    def tlb_write(self, i):
        mask = self.cp0[rm.C0_PAGEMASK] & 0x01FFE000
        if mask not in rm.LEGAL_MASKS:
            super().gap('illegal-pagemask')
        lo0, lo1 = self.cp0[rm.C0_ENTRYLO0], self.cp0[rm.C0_ENTRYLO1]
        g = lo0 & lo1 & 1
        hi = self.cp0[rm.C0_ENTRYHI] & (VPN2_R | 0xFF) & ~mask
        for j in range(self.NTLB):                      # what could match an address together with it goes
            jmask, jhi, jlo0, jlo1 = self.tlb[j]
            if j == i or self.dead[j]:
                continue
            if (hi ^ jhi) & VPN2_R & ~mask & ~jmask == 0 and (g or jlo0 & 1 or hi & 0xFF == jhi & 0xFF):
                self.dead[j] = True
                self.tlb[j] = (jmask, jhi, jlo0 & ~2, jlo1 & ~2)
                self.cp0[rm.C0_STATUS] |= SR_TS
        frame = (mask >> 13) | (self.cp0[C0_FRAMEMASK] << 12)       # PFN bits that are stored 0
        keep = M64 & ~(frame << 6) & ~1
        self.tlb[i] = (mask, hi, lo0 & keep | g, lo1 & keep | g)
        self.dead[i] = False

    # ── CP0 (r10k.inc 6) ─────────────────────────────────────────────────────────────────────
    def cp0_read(self, r):
        if r in (rm.C0_RANDOM, rm.C0_COUNT, rm.C0_CAUSE):
            return super().cp0_read(r)
        return self.cp0[r] if r in C0_EXISTS else 0

    def cp0_write(self, r, v):
        if r in (rm.C0_COUNT, rm.C0_COMPARE):
            return super().cp0_write(r, v)
        mask = C0_WMASK.get(r)
        if mask is None:
            return
        self.cp0[r] = (self.cp0[r] & ~mask & M64) | (v & mask)
        if r == rm.C0_WIRED:
            self.random_epoch = self.now + 1

    @staticmethod
    def c0num(d):
        """register 25 is four, by the instruction's bits 1:0 (um 264)"""
        return PERF + (d[6] & 3) if d[3] == C0_PERF else d[3]

    def i_mfc0(self, d):
        self.cp0_usable()
        v = self.cp0_read(self.c0num(d))
        self.w(d[2], sext32(v) if d[0] == 'MFC0' else v)

    def i_mtc0(self, d):
        """MTC0 writes all of a 64-bit register too (um 286)"""
        self.cp0_usable()
        self.cp0_write(self.c0num(d), self.gpr[d[2]])

    def i_tlbr(self, d):
        self.cp0_usable()
        (self.cp0[rm.C0_PAGEMASK], self.cp0[rm.C0_ENTRYHI], self.cp0[rm.C0_ENTRYLO0],
         self.cp0[rm.C0_ENTRYLO1]) = self.tlb[self.cp0[rm.C0_INDEX] & 63]

    def i_tlbwi(self, d):
        self.cp0_usable()
        self.tlb_write(self.cp0[rm.C0_INDEX] & 63)

    def i_tlbp(self, d):
        self.cp0_usable()
        hi = self.cp0[rm.C0_ENTRYHI]
        i = self.tlb_lookup(hi & VPN2_R, hi & 0xFF)
        if i < 0 and self.cp0[rm.C0_INDEX] & 63:
            self.gap('tlbp-miss-index-bits')
        self.cp0[rm.C0_INDEX] = i if i >= 0 else (self.cp0[rm.C0_INDEX] & 63) | 0x80000000

    def i_load(self, d):
        """as the R4000's, but LL and LLD leave LLAddr alone (um 257)"""
        lladdr = self.cp0[rm.C0_LLADDR]
        super().i_load(d)
        self.cp0[rm.C0_LLADDR] = lladdr

    # ── CACHE (r10kcache.asm's header) ───────────────────────────────────────────────────────
    def i_cache(self, d):
        self.cp0_usable()
        va = self.vaddr(d)
        pa = self.translate(va, 'c')                    # (TLB refill, invalid, address error, as a load)
        code, which = d[2] >> 2, 'ID?S'[d[2] & 3]
        way = va & 1
        c = self.caches
        if which == '?' or (which == 'I' and code in (3, 5)) or (which != 'I' and code == 3):
            return                                      # (I's code 5 is the Cache Barrier)
        if self.no_arrays:                              # the loads give 0, nothing else is seen
            if code in (1, 6):
                self.cp0[rm.C0_TAGLO] = self.cp0[rm.C0_TAGHI] = 0
            if code == 6:
                self.cp0[rm.C0_ECC] = 0
            return
        if code in (6, 7):
            return self.cache_data(c, which, code == 7, way, va, pa)
        if which == 'S':
            n = (pa % (c.ssize // 2)) // c.sline
            lines = [c.sec(w, n) for w in (0, 1)]
        else:
            n = va // 64 % 256 if which == 'I' else va // 32 % 512
            lines = [(c.i if which == 'I' else c.d)[w][n] for w in (0, 1)]
        if code == 0:
            if which == 'S':
                if lines[way].state:
                    self.sec_invalidate(c, way, n, va, pa)
            else:
                self.pri_invalidate(which, lines[way])
        elif code == 1:
            self.load_tag(c, which, lines[way], n)
        elif code == 2:
            self.store_tag(c, which, lines[way], n)
        else:                                           # 4, 5: Hit Invalidate, Hit Writeback Invalidate
            hits = [w for w in (0, 1) if lines[w].state and lines[w].pa == pa >> (18 if which == 'S' else 12)]
            if which == 'S':
                self.cp0[rm.C0_STATUS] &= ~SR_CH
                if hits:
                    self.cp0[rm.C0_STATUS] |= SR_CH
                    self.sec_invalidate(c, hits[0], n, va, pa)
            else:
                for w in hits:
                    self.pri_invalidate(which, lines[w])

    @staticmethod
    def pri_invalidate(which, line):
        line.state = line.sp = 0
        if which == 'D':
            line.way, line.mod = 0, 1

    @staticmethod
    def sec_invalidate(c, way, n, va, pa):
        """(um 193, 198, 200) the tag becomes the address's, with its ECC; MRU the other way"""
        line = c.sec(way, n)
        line.state, line.pa, line.pidx = 0, pa >> 18, va >> 12 & 3
        bits = line.pa << 4 | line.pidx << 2
        line.ecc = sum((bin(bits & m).count('1') & 1) << i for i, m in enumerate(STAG_ECC))
        c.mru[n % 8192] = way ^ 1

    def load_tag(self, c, which, t, n):
        if which == 'I':
            lo = (t.pa & 0xFFFFFF) << 8 | t.state << 6 | c.lru_i[n] << 3 | t.sp << 2 | t.tp
            hi = t.pa >> 24
        elif which == 'D':
            lo = (t.pa & 0xFFFFFF) << 8 | t.state << 6 | c.lru_d[n] << 3 | t.sp << 2 | t.way << 1 | t.tp
            hi = t.mod << 29 | t.pa >> 24
        else:
            lo = (t.pa & 0x3FFFF) << 14 | t.state << 10 | t.pidx << 7 | t.ecc
            hi = c.mru.get(n % 8192, 0) << 31 | t.pa >> 18
        self.cp0[rm.C0_TAGLO], self.cp0[rm.C0_TAGHI] = lo, hi

    def store_tag(self, c, which, t, n):
        lo, hi = self.cp0[rm.C0_TAGLO], self.cp0[rm.C0_TAGHI]
        if which == 'S':
            t.pa, t.state, t.pidx, t.ecc = (hi & 15) << 18 | lo >> 14, lo >> 10 & 3, lo >> 7 & 3, lo & 0x7F
            c.mru[n % 8192] = hi >> 31
            return
        t.pa, t.sp, t.tp = (hi & 15) << 24 | lo >> 8, lo >> 2 & 1, lo & 1
        if which == 'I':
            t.state = lo >> 6 & 1
            c.lru_i[n] = lo >> 3 & 1
        else:
            t.state, t.way, t.mod = lo >> 6 & 3, lo >> 1 & 1, hi >> 29
            c.lru_d[n] = lo >> 3 & 1

    def cache_data(self, c, which, store, way, va, pa):
        lo, hi, ecc = self.cp0[rm.C0_TAGLO], self.cp0[rm.C0_TAGHI], self.cp0[rm.C0_ECC]
        if which == 'S':                                # doublewords; the check bits are a quadword's
            n = pa % (c.ssize // 2) // 8
            if store:
                c.data['S', way, n], c.data['S', way, n ^ 1] = hi << 32 | lo, 0
                c.data['E', way, n // 2] = ecc
            else:
                v = c.data.get(('S', way, n), 0)
                self.cp0[rm.C0_TAGLO], self.cp0[rm.C0_TAGHI] = v & M32, v >> 32
                self.cp0[rm.C0_ECC] = c.data.get(('E', way, n // 2), 0)
            return
        key = which, way, va // 4 % 4096                # words, or instructions of 36 bits
        if store:
            c.data[key] = ((hi & 15) << 32 | lo, ecc & 1) if which == 'I' else (lo, ecc & 15)
        else:
            v, self.cp0[rm.C0_ECC] = c.data.get(key, (0, 0))
            self.cp0[rm.C0_TAGLO] = v & M32
            if which == 'I':
                self.cp0[rm.C0_TAGHI] = v >> 32

    # ── MIPS IV and what else is another exception (r10k.inc 5, 8, 9) ────────────────────────
    def need_mips4(self):
        if not self.mips4():
            raise Exc(rm.EXC_RI)

    def fcc(self, cc):
        return self.fcr31 >> (24 + cc if cc else 23) & 1

    def fp_e(self):
        """an unimplemented operation"""
        self.fcr31 = (self.fcr31 & ~rm.FCR31_CAUSE) | rm.FX_E << 12
        raise Exc(rm.EXC_FPE)

    def i_copz(self, d):
        """COP2 and its loads and stores: never there"""
        if not self.cp0[rm.C0_STATUS] & SR_CU2:
            raise Exc(rm.EXC_CPU, ce=2)
        raise Exc(rm.EXC_RI)

    def i_cop1u(self, d):
        self.cop1_usable()
        raise Exc(rm.EXC_RI)

    def i_cop1xu(self, d):
        self.need_mips4()
        self.cop1_usable()
        raise Exc(rm.EXC_RI)

    def i_movc(self, d):
        self.need_mips4()
        if (self.gpr[d[2]] == 0) == (d[0] == 'MOVZ'):
            self.w(d[3], self.gpr[d[1]])

    def i_movci(self, d):
        self.need_mips4()
        self.cop1_usable()
        if self.fcc(d[2] >> 2) == d[2] & 1:
            self.w(d[3], self.gpr[d[1]])

    def i_pref(self, d):
        self.need_mips4()
        if d[0] == 'PREFX':
            self.cop1_usable()

    def i_cop1_move(self, d):
        if d[0] in ('DMFC1', 'DMTC1'):
            self.cop1_usable()
            if not self.ops64():
                raise Exc(rm.EXC_RI)
        super().i_cop1_move(d)

    def i_bc1(self, d):
        self.cop1_usable()
        cc = d[2] >> 2
        if cc:
            self.need_mips4()
        self.br = (self.fcc(cc) == d[2] & 1, (self.pc + 4 + (sext16(d[5]) << 2)) & M64, bool(d[2] & 2))

    def i_index(self, d):
        """LWXC1, LDXC1, SWXC1, SDXC1: at rs + rt; fd in bits 10:6, a store's fs in 15:11"""
        self.need_mips4()
        self.cop1_usable()
        size = 4 if d[0][1] == 'W' else 8
        load = d[0][0] == 'L'
        va = (self.gpr[d[1]] + self.gpr[d[2]]) & M64
        if va % size:
            raise Exc(rm.EXC_ADEL if load else rm.EXC_ADES, badva=va)
        pa = self.translate(va, 'l' if load else 's')
        if load:
            self.fpr_set(d[4], 8 * size, self.read_pa(pa, size))
        else:
            self.store(pa, size, self.fpr_get(d[3], 8 * size))

    FS_RULE = 2                                         # FCR31.FS: a tiny result is 0, nothing raised

    def fpr_set(self, n, width, v):
        """a single or a word clears an FPR's high half when FR = 1 (um 306, 313)"""
        if width == 32 and self.cp0[rm.C0_STATUS] & rm.SR_FR:
            self.fpr[n] = v & 0xFFFFFFFF
        else:
            super().fpr_set(n, width, v)

    def fp_result(self, fd, f, result, cause):
        """Cause, the trap, Flags, the result (r4k.inc 8)"""
        if rm.IEEE_GAPS and cause == rm.FX_E:
            self.gap('ieee-result')
        c = self.fcr31 = (self.fcr31 & ~rm.FCR31_CAUSE) | cause << 12
        if cause & (rm.FX_E | c >> 7 & 0x1F):
            raise Exc(rm.EXC_FPE)
        self.fcr31 |= (cause & 0x1F) << 2
        self.fpr_set(fd, rm.FMT_WIDTH[f], result)

    def i_fma(self, d):
        self.need_mips4()
        self.cop1_usable()
        w = d[6]
        op, neg = FMA[w >> 3 & 7]
        f = 'SD'[w & 1]
        a, b, c = (self.fpr_get(n, rm.FMT_WIDTH[f]) for n in (d[3], d[2], d[1]))        # fs, ft, fr
        x = self.fcr31
        if rm.IEEE_GAPS and rm.fp_unpack(c, f)[0] == 'snan':
            p = rm.fp_operation('MUL', f, f, 0, a, b, x & 3, 0, 0)[1]
            if p & rm.FX_O:                             # (the block's product has overflowed by then: Flags.O)
                self.gap('ieee-result')
        self.fp_result(d[4], f, *fp_fma(op, neg, f, a, b, c, x & 3, self.FS_RULE * bool(x & rm.FCR31_FS), x >> 7 & 0x1F))

    def i_fpu(self, d):
        self.cop1_usable()
        fmt, ft, fs, fd, fn = d[1], d[2], d[3], d[4], d[6] & 63
        f = {16: 'S', 17: 'D'}.get(fmt)
        x = self.fcr31
        if fn in (17, 18, 19):                          # MOVF.fmt and MOVT.fmt, MOVZ.fmt, MOVN.fmt
            if f is None or not self.mips4():
                self.fp_e()
            if fn == 17:
                move = self.fcc(ft >> 2) == ft & 1
            else:
                move = (self.gpr[ft] == 0) == (fn == 18)
            n = fs if move else fd                      # (a single clears the high half in any case)
            self.fpr_set(fd, rm.FMT_WIDTH[f], self.fpr_get(n, rm.FMT_WIDTH[f]))
            return
        if fn in (21, 22):                              # RECIP, RSQRT
            if f is None or not self.mips4():
                self.fp_e()
            a = self.fpr_get(fs, rm.FMT_WIDTH[f])
            return self.fp_result(fd, f, *fp_recip(fn == 22, f, a, x & 3, self.FS_RULE * bool(x & rm.FCR31_FS), x >> 7 & 0x1F))
        if (fmt == 21 or fn in (8, 9, 10, 11, 37)) and not self.ops64():
            self.fp_e()                                 # the L format (um 357)
        if fn >= 48 and f:                              # C.cond.fmt cc
            cc = fd >> 2
            if cc and not self.mips4():
                self.fp_e()
            old = x >> 23 & 1
            super().i_fpu(d)                            # (into cc 0's bit; then where it belongs)
            if cc:
                c = self.fcr31 >> 23 & 1
                bit = 24 + cc
                self.fcr31 = (self.fcr31 & ~(1 << 23 | 1 << bit)) | old << 23 | c << bit
            return
        super().i_fpu(d)


H = dict(rm.HANDLERS)
for _n, _f in rm.HANDLERS.items():                      # the methods replaced above, by the same name
    H[_n] = getattr(R10000, _f.__name__)
H.update(BC0=R10000.i_ri, MOVZ=R10000.i_movc, MOVN=R10000.i_movc, MOVCI=R10000.i_movci, PREF=R10000.i_pref,
         PREFX=R10000.i_pref, LWXC1=R10000.i_index, LDXC1=R10000.i_index, SWXC1=R10000.i_index,
         SDXC1=R10000.i_index, FMA=R10000.i_fma, COP1XU=R10000.i_cop1xu, COP1U=R10000.i_cop1u)
R10000.HANDLERS = H


if __name__ == '__main__':
    print(__doc__)
    sys.exit(2)
