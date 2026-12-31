"""
refmodel4.py - the Python reference model of the R4000 execution model specified in r4k/r4k.inc.

This is the second, independent implementation of the specification the NASM core (r4k/r4k.asm)
implements, written for obviousness, not speed.  It is the oracle for the random tests (fuzz4.py
computes every expectation with it) and a cross-check of the directed tests, whose expectations
were worked out by hand from the R4000 manual:

    python refmodel4.py check IMG...      run every image and compare it with its expectations:
                                          one PASS/FAIL line per image (with the first
                                          mismatches); exit status 1 if any failed
    python refmodel4.py trace IMG [N]     print the first N instructions (default 200): cycle, pc,
                                          the instruction and the registers it changed

and, for fuzz4.py, run_image(path_or_bytes) -> Result (the final state).

It is an instruction-level model, as the specification is (r4k.inc section 3): one instruction at
a time, a check (timer, interrupts, the end of the run) before each one.  An interrupt gives way to
what the instruction's own fetch raises.  Where the NASM core
takes shortcuts that are equivalent to the specification (decoded pages, the D-TLB cache, host
lanes), this model does the literal thing: memory is a bytearray in the guest's (big-endian) byte
order, every mapped access searches all 48 TLB entries, every instruction is decoded from its word.
The FPU computes on exact rationals (fractions.Fraction) and rounds them itself, so it does not
share the host FPU the NASM core uses.

Spec gaps and the choices made
==============================
Where r4k.inc is silent this model follows the R4000 manual, or guesses (GUESS).  Each numbered
item is a decision the specification should take over.  A run records a "gap hit" (Result.gaps)
whenever an instruction depends on one of the starred (*) choices; fuzz4.py replaces such
instructions with NOPs, so the random images rely on the specification's text alone.

 1.* 64-bit operations in 32-bit User or Supervisor mode (UX / SX = 0) raise RI, as the manual
     says (section 5 "Reserved Instruction Exception"; every such instruction's page in appendix A):
     DADD DADDI DADDIU DADDU DSUB DSUBU DMULT DMULTU DDIV DDIVU DSLL DSRL DSRA DSLL32 DSRL32 DSRA32
     DSLLV DSRLV DSRAV LD LDL LDR LLD LWU SD SDL SDR SCD DMFC0 DMTC0 (not DMFC1, DMTC1, LDC1, SDC1).
     RI comes before CpU (r4k.inc 5's order).  r4k.inc 1 lists the instructions but not this rule.
 2.* TLBP that finds no entry sets Index.P and leaves Index[5:0] as they were (manual: undefined).
 3.* TLBWI and TLBR with Index[5:0] >= 48 do nothing (manual: unspecified).
 4.* A PageMask that is not one of the seven legal values (manual table 4-9: undefined): the
     entry's even/odd bit is ((mask >> 1) | 0xfff) + 1.  PFN bits under a big page's offset are
     ignored (pa = PFN << 12 with the offset bits taken from va instead).
 5.* ERL = 1 in 64-bit kernel mode: all of xkuseg is unmapped, pa = va[35:0] (manual: the
     region becomes 2^31 bytes unmapped; r4k.inc 4 says the whole xkuseg).
 6.* CACHE translates its address as a load does (manual A-43: "TLB Refill and TLB Invalid
     exceptions can occur on any operation"), Index operations too: TLB refill / invalid as TLBL,
     address errors as AdEL, never Mod or a bus error, no alignment check.  Gap hits: an Index
     operation that raises a TLB exception, any CACHE that raises an address error.
 7.* SC / SCD translate as stores whether or not the LL bit is set (manual A-125 pseudo-code:
     AddressTranslation comes before the LLbit test); a failing SC on a page with D = 0 takes Mod.
 8.* Encodings r4k.inc doesn't name: COP1 rs = 3, 7, 9-15 raise E (as a reserved format, r4k.inc 8);
     BC0 / BC1 decode rt[1:0] (F, T, FL, TL) and ignore rt[4:2]; COP0 rs other than MF, DMF, MT, DMT,
     BC and CO is a C0NOP; BC2x / BC3x with the coprocessor usable are no-ops like the rest of COP2
     and COP3 (no delay slot, nothing nullified).  The unused ft of one-operand FPU operations and
     the fd of C.cond are ignored.
 9.* CFC1 of FCR1-30 reads 0; CTC1 to FCR0-30 is ignored (r4k.inc 8 names FCR0 and FCR31 only).
10.* LLAddr writes go through 0xffffffff (r4k.inc 6 gives no mask; the register is PAddr(35:4)).
11.* Status.TS is read only: R4K_SR_WMASK = 0xff57ffff.  The text of r4k.inc 6 says "mask
     0xff77ffff - TS is kept", which would make TS writable.  Gap hit: a write that would change TS.
12.* The test machine: loads from the halt, putc and pins registers are bus errors (they are
     write-only); the PROM window reads 0 outside the loaded segments; a halting SB / SH / SD
     reports the stored word with the unselected bytes 0 (r4k.inc 13 only says "its data").
13.* At the check after the halting store an interrupt that is requested is taken before the run
     ends (r4k.inc 3 read literally: the check takes interrupts, then ends the run).
14.* JALR rd, rs with rd = rs, and BLTZAL / BGEZAL / BLTZALL / BGEZALL with rs = 31: the condition
     and the target read rs before the link is written (manual: such instructions are not
     restartable).
15.  Cause.CE is written by CpU only; every other exception leaves it (r4k.inc 5: "Cause ExcCode
     (and CE for CpU) are set"; the manual's pseudo-code writes CE always, undefined unless CpU).
16.  The image's init_status is stored as given; init_fcr31 through FCR31's write mask, with no
     FPE however Cause and the enables are set (r4k.inc 13 says neither).
17.  MTC0 Compare with the timer off doesn't change Cause.IP7 (it is pin 5 then).
18.  TLBP compares R too (r4k.inc 4's match rule; the manual's TLBP pseudo-code omits R).
19.  A 64-bit write of a 32-bit CP0 register (DMTC0) keeps only the bits of its write mask, so
     DMFC0 of Status, Cause, Index ... returns the value zero-extended (r4k.inc 6 read literally).
20.* A primary cache's tags are an array with an entry per 16 bytes, indexed by line number
     ((va mod size) / the line Config.IB / DB give now), so a line size change reinterprets the
     same entries.  Gap hit: a Config write that changes IB or DB while that cache has a tag.
21.* CACHE's cache field 2 (SI) reaches the unified secondary like 3 (SD) (manual A-43: "3 SD
     secondary data (or combined instruction/data)"; it doesn't say what SI does on a joint one).

Everything else - cycle accounting, Count, Random, the timer, FPU operand precedence, the cache
geometry of the test machine - is now written in r4k.inc (sections 3, 6, 8, 13) and done as written.
"""

import os
import struct
import sys
from fractions import Fraction
from math import isqrt

M32 = 0xFFFFFFFF
M64 = 0xFFFFFFFFFFFFFFFF
PA_MASK = (1 << 36) - 1                     # physical addresses are 36 bits (r4k.inc 4)


def sext(v, bits):
    """the low `bits` bits of v, sign-extended, as an unsigned 64-bit value"""
    v &= (1 << bits) - 1
    if v >> (bits - 1):
        v -= 1 << bits
    return v & M64


def sext32(v):
    return sext(v, 32)


def s32(v):
    """the low 32 bits of v as a signed integer (r4k.inc 9: 32-bit operations use them)"""
    v &= M32
    return v - (1 << 32) if v >> 31 else v


def s64(v):
    v &= M64
    return v - (1 << 64) if v >> 63 else v


def sext16(v):
    return sext(v, 16)


# ════════════════════════════════════════════════════════════════════════════════════════════════
#  The test image (r4k.inc section 13)
# ════════════════════════════════════════════════════════════════════════════════════════════════
#
# Every header field: (name, offset, struct format).  asm4.py writes images with the same table.
R4KT_HDR = 2048
R4KT_FIELDS = [
    ('magic', 0, '4s'), ('version', 4, '<I'), ('name', 8, '56s'),
    ('ram_size', 64, '<Q'), ('max_cycles', 72, '<Q'), ('init_pc', 80, '<Q'), ('init_status', 88, '<Q'),
    ('prid', 96, '<I'), ('config', 100, '<I'), ('fcr0', 104, '<I'), ('init_pins', 108, '<I'),
    ('flags', 112, '<I'), ('nseg', 116, '<I'), ('seg_off', 120, '<Q'),
    ('init_regs', 128, '<32Q'), ('init_hi', 384, '<Q'), ('init_lo', 392, '<Q'),
    ('init_fpr', 400, '<32Q'), ('init_fcr31', 656, '<I'),
    ('exp_reg_mask', 664, '<Q'), ('exp_fpr_mask', 672, '<Q'),
    ('exp_regs', 680, '<32Q'), ('exp_hi', 936, '<Q'), ('exp_lo', 944, '<Q'),
    ('exp_fpr', 952, '<32Q'), ('exp_fcr31', 1208, '<I'), ('exp_halt', 1212, '<I'),
    ('exp_cp0_mask', 1216, '<Q'), ('exp_cp0', 1224, '<32Q'),
    ('nmem', 1480, '<I'), ('mem_off', 1488, '<Q'), ('exp_instret', 1496, '<Q'),
]
R4KT_FIELD = {n: (o, f) for n, o, f in R4KT_FIELDS}
FLAG_TIMER = 1                              # flags bit 0: Cause.IP7 is the timer
FLAG_CLOCK = 2                              # flags bit 1: Count on the test machine's clock
KNOWN = 1 << 26                             # (R4K_KNOWN)
EXP_HI, EXP_LO, EXP_FCR31 = 32, 33, 34      # exp_reg_mask bits beyond the GPRs
PROM_PA, PROM_SIZE = 0x1FC00000, 0x100000
HALT_PA, PUTC_PA, PINS_PA, CLOCK_PA, ENDRUN_PA = 0x1F000000, 0x1F000004, 0x1F000008, 0x1F00000C, 0x1F000010
CHECK_PA, EMPTY_PA, LOG_PA, LOG_SIZE = 0x1F000100, 0x1F000104, 0x1F010000, 0x10000


class Image:
    """A .r4kt image, read only (asm4.write_image makes them)."""

    def __init__(self, data):
        self.data = bytes(data)
        if self.data[0:4] != b'R4KT':
            raise ValueError('not an R4KT image')
        for name, off, fmt in R4KT_FIELDS:
            v = struct.unpack_from(fmt, self.data, off)
            setattr(self, name, list(v) if len(v) > 1 else v[0])
        self.name = self.name.split(b'\0')[0].decode('latin-1')

    def _table(self, off, n):
        """segment or memory check entries: u64 pa, u32 size, u32 file offset -> [(pa, bytes)]"""
        out = []
        for i in range(n):
            pa, size, foff = struct.unpack_from('<QII', self.data, off + 16 * i)
            out.append((pa, self.data[foff:foff + size]))
        return out

    def segments(self):
        return self._table(self.seg_off, self.nseg)

    def memchecks(self):
        return self._table(self.mem_off, self.nmem)


def host_words_to_guest(data):
    """guest words stored host-native (little-endian u32, r4k.inc 2) -> guest byte order"""
    n = len(data) // 4
    return b''.join(w.to_bytes(4, 'big') for w in struct.unpack('<%dI' % n, data))


# ════════════════════════════════════════════════════════════════════════════════════════════════
#  COP1 arithmetic (r4k.inc section 8) - pure functions on raw register bits
# ════════════════════════════════════════════════════════════════════════════════════════════════
#
# Exceptions as the 6-bit Cause field: E V Z O U I.
FX_I, FX_U, FX_O, FX_Z, FX_V, FX_E = 0x01, 0x02, 0x04, 0x08, 0x10, 0x20
FMT_EF = {'S': (8, 23), 'D': (11, 52)}                 # exponent bits, fraction bits
FMT_WIDTH = {'S': 32, 'W': 32, 'D': 64, 'L': 64}
DEFAULT_NAN = {'S': 0x7FBFFFFF, 'D': 0x7FF7FFFFFFFFFFFF}   # MIPS legacy: quiet, fraction MSB clear
INF = float('inf')


def pow2(n):
    return Fraction(1 << n) if n >= 0 else Fraction(1, 1 << -n)


def fp_unpack(bits, f):
    """S or D bits -> (kind, sign, value): kind zero / den / num / inf / qnan / snan, value the
    exact signed Fraction (None for inf and NaN).  A set fraction MSB means signalling (MIPS
    legacy encoding, r4k.inc 8)."""
    E, F = FMT_EF[f]
    sign = (bits >> (E + F)) & 1
    exp = (bits >> F) & ((1 << E) - 1)
    frac = bits & ((1 << F) - 1)
    bias = (1 << (E - 1)) - 1
    if exp == (1 << E) - 1:
        if frac == 0:
            return 'inf', sign, None
        return ('snan' if frac >> (F - 1) else 'qnan'), sign, None
    if exp == 0:
        if frac == 0:
            return 'zero', sign, Fraction(0)
        v = Fraction(frac) * pow2(1 - bias - F)
        return 'den', sign, -v if sign else v
    v = Fraction((1 << F) | frac) * pow2(exp - bias - F)
    return 'num', sign, -v if sign else v


def fp_bits(sign, bexp, frac, f):
    E, F = FMT_EF[f]
    return (sign << (E + F)) | (bexp << F) | frac


def fp_inf(sign, f):
    return fp_bits(sign, (1 << FMT_EF[f][0]) - 1, 0, f)


def fp_zero(sign, f):
    return fp_bits(sign, 0, 0, f)


def fp_max(sign, f):
    E, F = FMT_EF[f]
    return fp_bits(sign, (1 << E) - 2, (1 << F) - 1, f)


def fp_min_normal(sign, f):
    return fp_bits(sign, 1, 0, f)


def floor_log2(a):
    """a > 0 (Fraction) -> e with 2^e <= a < 2^(e+1)"""
    e = a.numerator.bit_length() - a.denominator.bit_length()
    if pow2(e) > a:
        e -= 1
    return e


def classify(r):
    """the part of a rounded-off last place, r in [0, 1): 0 exact, 1 below half, 2 half, 3 above"""
    if r == 0:
        return 0
    h = Fraction(1, 2)
    return 1 if r < h else 2 if r == h else 3


def rounds_up(m, cls, rm, neg):
    """Does the magnitude m (with the rest cls) round up to m + 1 in rounding mode rm (FCR31.RM:
    0 nearest even, 1 toward zero, 2 toward +inf, 3 toward -inf)?"""
    if cls == 0:
        return False
    if rm == 0:
        return cls == 3 or (cls == 2 and m & 1 == 1)
    if rm == 1:
        return False
    if rm == 2:
        return not neg
    return neg


def fp_finish(neg, m, cls, e, f, rm, fs, en):
    """The magnitude (m + rest) * 2^(e - F), m in [2^F, 2^(F+1)), rest described by cls: round it
    to the format f and apply the overflow and tiny rules of r4k.inc 8.  -> (bits or None, cause).
      overflow (exponent above the format's after rounding): O and I, the rounding mode's result;
      tiny (rounded with an unbounded exponent, below the smallest normal): E, unless FS = 1 and
        the U and I enables are both clear: then flushed (manual table 7-1, r4k.inc 8), U and I.
        fs = 2, the R10000's FS: 0 of its sign, nothing raised (r10k.inc 8)."""
    E, F = FMT_EF[f]
    bias = (1 << (E - 1)) - 1
    if rounds_up(m, cls, rm, neg):
        m += 1
        if m == 1 << (F + 1):
            m >>= 1
            e += 1
    inexact = cls != 0
    s = int(neg)
    if e > bias:
        if rm == 0 or (rm == 2 and not neg) or (rm == 3 and neg):
            return fp_inf(s, f), FX_O | FX_I
        return fp_max(s, f), FX_O | FX_I
    if e < 1 - bias:
        if fs == 2:
            return fp_zero(s, f), 0
        if fs and not en & (FX_U | FX_I):
            if (rm == 2 and not neg) or (rm == 3 and neg):
                return fp_min_normal(s, f), FX_U | FX_I
            return fp_zero(s, f), FX_U | FX_I
        return None, FX_E
    return fp_bits(s, e + bias, m - (1 << F), f), FX_I if inexact else 0


def fp_round_value(v, f, rm, fs, en):
    """a nonzero exact value -> (bits or None, cause) in format f"""
    F = FMT_EF[f][1]
    neg = v < 0
    a = -v if neg else v
    e = floor_log2(a)
    q = a / pow2(e - F)                                 # in [2^F, 2^(F+1))
    m = q.numerator // q.denominator
    return fp_finish(neg, m, classify(q - m), e, f, rm, fs, en)


def fp_sqrt_value(a, f, rm, fs, en):
    """the square root of a positive exact value, correctly rounded, with integer square roots:
    q = sqrt(a) / 2^(e - F) = sqrt(N) for N = a * 2^(2(F - e)), q in [2^F, 2^(F+1))."""
    F = FMT_EF[f][1]
    e = floor_log2(a) >> 1                              # 2^e <= sqrt(a) < 2^(e+1)
    N = a * pow2(2 * (F - e))
    m = isqrt(N.numerator // N.denominator)             # floor(sqrt(N))
    if m * m == N:
        cls = 0
    else:
        half = Fraction(4 * m * m + 4 * m + 1, 4)       # (m + 1/2)^2
        cls = 1 if N < half else 2 if N == half else 3
    return fp_finish(False, m, cls, e, f, rm, fs, en)


def fp_to_int(v, rm):
    """an exact value -> (integer rounded by rm, inexact)"""
    neg = v < 0
    a = -v if neg else v
    m = a.numerator // a.denominator
    cls = classify(a - m)
    if rounds_up(m, cls, rm, neg):
        m += 1
    return (-m if neg else m), cls != 0


# FPU functions (manual appendix B, figure B-3): funct -> (name, valid source formats, result format)
# (None as the result format: the source format)
FP_FUNCT = {0: ('ADD', 'SD', None), 1: ('SUB', 'SD', None), 2: ('MUL', 'SD', None),
            3: ('DIV', 'SD', None), 4: ('SQRT', 'SD', None), 5: ('ABS', 'SD', None),
            6: ('MOV', 'SD', None), 7: ('NEG', 'SD', None),
            8: ('ROUND', 'SD', 'L'), 9: ('TRUNC', 'SD', 'L'), 10: ('CEIL', 'SD', 'L'), 11: ('FLOOR', 'SD', 'L'),
            12: ('ROUND', 'SD', 'W'), 13: ('TRUNC', 'SD', 'W'), 14: ('CEIL', 'SD', 'W'), 15: ('FLOOR', 'SD', 'W'),
            32: ('CVT', 'DWL', 'S'), 33: ('CVT', 'SWL', 'D'), 36: ('CVT', 'SD', 'W'), 37: ('CVT', 'SD', 'L')}
FP_FMT = {16: 'S', 17: 'D', 20: 'W', 21: 'L'}
FP_BINARY = ('ADD', 'SUB', 'MUL', 'DIV', 'C')
ROUND_MODE = {'ROUND': 0, 'TRUNC': 1, 'CEIL': 2, 'FLOOR': 3}


def fp_decode(fmt_code, funct):
    """an FPU operation (COP1 with rs = fmt) -> (name, source fmt, result fmt, cond), or None for
    a reserved function or format, or CVT to its own format (E, r4k.inc 8)."""
    sf = FP_FMT.get(fmt_code)
    if sf is None:
        return None
    if funct >= 48:
        return ('C', sf, None, funct & 15) if sf in 'SD' else None
    d = FP_FUNCT.get(funct)
    if d is None or sf not in d[1]:
        return None
    return d[0], sf, d[2] or sf, 0


# True (fuzz4.py --ieee-safe): an operation that raises E here but has an IEEE result under r4k_t.fp_ieee in a
# block - a denormal operand, or a tiny result - is noted as a gap (a denormal's conversion to an integer too,
# 2026-12-25); and CVT.S.D's tiny result, which stays E but leaves the host's underflow flag for Flags.U, as the
# kernel's answer to that E does
IEEE_GAPS = False
IEEE_OPS = ('ADD', 'SUB', 'MUL', 'DIV', 'SQRT', 'CVT')


def fp_operation(name, sf, df, cond, a, b, rm, fs, en):
    """One FPU operation on raw operand bits (r4k.inc section 8).
    -> (result, cause): result = the destination's bits (C.cond: the condition, 0 or 1), None when
    the operation raises E; cause = the 6-bit Cause, or None for MOV (which leaves Cause alone).
    rm: FCR31.RM; fs: FCR31.FS, or 2 (fp_finish); en: the Enables field (V Z O U I)."""
    if name == 'MOV':
        return a, None
    if name in ('ABS', 'NEG'):                          # sign bit only, never an exception
        sb = 1 << (FMT_WIDTH[sf] - 1)
        return (a & ~sb if name == 'ABS' else a ^ sb), 0
    if name == 'C':
        ka, sa, va = fp_unpack(a, sf)
        kb, sb, vb = fp_unpack(b, sf)
        nan = ka in ('qnan', 'snan') or kb in ('qnan', 'snan')
        inv = ka == 'snan' or kb == 'snan' or (nan and cond & 8)
        if nan:
            c = cond & 1
        else:
            x = (-INF if sa else INF) if ka == 'inf' else va
            y = (-INF if sb else INF) if kb == 'inf' else vb
            c = (cond & 4 and x < y) or (cond & 2 and x == y)
        return int(bool(c)), FX_V if inv else 0
    if sf in ('W', 'L'):                                # CVT.S / CVT.D from a fixed-point value
        i = s64(sext(a, FMT_WIDTH[sf]))
        if i == 0:
            return fp_zero(0, df), 0
        return fp_round_value(Fraction(i), df, rm, fs, en)
    ops = [fp_unpack(a, sf)]
    if name in FP_BINARY:
        ops.append(fp_unpack(b, sf))
    kinds = [o[0] for o in ops]
    if df in ('W', 'L'):                                # to fixed point: NaN, inf, out of range: E
        if any(k in ('qnan', 'snan', 'inf', 'den') for k in kinds):
            return None, FX_E
        if kinds[0] == 'zero':
            return 0, 0
        n, inexact = fp_to_int(ops[0][2], rm if name == 'CVT' else ROUND_MODE[name])
        w = FMT_WIDTH[df]
        if not -(1 << (w - 1)) <= n < 1 << (w - 1):
            return None, FX_E
        return n & ((1 << w) - 1), FX_I if inexact else 0
    # operands in order: E (a quiet NaN, a denormal) first, then a signalling NaN's V
    if any(k in ('qnan', 'den') for k in kinds):
        return None, FX_E
    if 'snan' in kinds:
        return DEFAULT_NAN[df], FX_V
    if name == 'CVT':                                   # CVT.S.D, CVT.D.S
        k, s, v = ops[0]
        if k == 'inf':
            return fp_inf(s, df), 0
        if k == 'zero':
            return fp_zero(s, df), 0
        return fp_round_value(v, df, rm, fs, en)
    if name == 'SQRT':
        k, s, v = ops[0]
        if k == 'zero':
            return fp_zero(s, df), 0                    # sqrt(-0) = -0
        if s:
            return DEFAULT_NAN[df], FX_V                # negative nonzero, -inf too
        if k == 'inf':
            return fp_inf(0, df), 0
        return fp_sqrt_value(v, df, rm, fs, en)
    (ka, sa, va), (kb, sb, vb) = ops
    if name == 'SUB':
        sb ^= 1
        vb = -vb if vb is not None else None
        name = 'ADD'
    if name == 'ADD':
        if ka == 'inf' or kb == 'inf':
            if ka == 'inf' and kb == 'inf' and sa != sb:
                return DEFAULT_NAN[df], FX_V            # inf - inf
            return fp_inf(sa if ka == 'inf' else sb, df), 0
        v = va + vb
        if v == 0:
            if ka == 'zero' and kb == 'zero' and sa == sb:
                return fp_zero(sa, df), 0
            return fp_zero(1 if rm == 3 else 0, df), 0  # exact zero sum: -0 only toward -inf
        return fp_round_value(v, df, rm, fs, en)
    s = sa ^ sb
    if name == 'MUL':
        if (ka == 'inf' and kb == 'zero') or (ka == 'zero' and kb == 'inf'):
            return DEFAULT_NAN[df], FX_V                # 0 * inf
        if ka == 'inf' or kb == 'inf':
            return fp_inf(s, df), 0
        if ka == 'zero' or kb == 'zero':
            return fp_zero(s, df), 0
        return fp_round_value(va * vb, df, rm, fs, en)
    # DIV
    if (ka == 'zero' and kb == 'zero') or (ka == 'inf' and kb == 'inf'):
        return DEFAULT_NAN[df], FX_V                    # 0 / 0, inf / inf
    if ka == 'inf':
        return fp_inf(s, df), 0
    if kb == 'inf':
        return fp_zero(s, df), 0
    if kb == 'zero':
        return fp_inf(s, df), FX_Z                      # finite nonzero / 0
    if ka == 'zero':
        return fp_zero(s, df), 0
    return fp_round_value(va / vb, df, rm, fs, en)


# ════════════════════════════════════════════════════════════════════════════════════════════════
#  Constants: CP0 (r4k.inc section 6), exceptions (section 5)
# ════════════════════════════════════════════════════════════════════════════════════════════════
C0_INDEX, C0_RANDOM, C0_ENTRYLO0, C0_ENTRYLO1, C0_CONTEXT, C0_PAGEMASK, C0_WIRED = 0, 1, 2, 3, 4, 5, 6
C0_BADVADDR, C0_COUNT, C0_ENTRYHI, C0_COMPARE, C0_STATUS, C0_CAUSE, C0_EPC = 8, 9, 10, 11, 12, 13, 14
C0_PRID, C0_CONFIG, C0_LLADDR, C0_WATCHLO, C0_WATCHHI, C0_XCONTEXT = 15, 16, 17, 18, 19, 20
C0_ECC, C0_CACHEERR, C0_TAGLO, C0_TAGHI, C0_ERROREPC = 26, 27, 28, 29, 30
# the secondary tag's ECC (r4k.inc 7; manual figure 16-4): bit i = parity(d & STAG_ECC_MASK[i])
STAG_ECC_MASK = (0x1FF1111, 0x045222F, 0x10A40FF, 0x09184F0, 0x0620F42, 0x114FF04, 0x0A8F888)
C0_NAMES = {0: 'Index', 1: 'Random', 2: 'EntryLo0', 3: 'EntryLo1', 4: 'Context', 5: 'PageMask',
            6: 'Wired', 8: 'BadVAddr', 9: 'Count', 10: 'EntryHi', 11: 'Compare', 12: 'Status',
            13: 'Cause', 14: 'EPC', 15: 'PRId', 16: 'Config', 17: 'LLAddr', 18: 'WatchLo',
            19: 'WatchHi', 20: 'XContext', 26: 'ECC', 27: 'CacheErr', 28: 'TagLo', 29: 'TagHi',
            30: 'ErrorEPC'}

# Write masks (MTC0 / DMTC0).  Count (9) and Compare (11) are written specially; Random (1),
# BadVAddr (8), PRId (15) and CacheErr (27) are read only; 7, 21-25 and 31 don't exist.
C0_WMASK = {C0_INDEX: 0x3F, C0_ENTRYLO0: 0x3FFFFFFF, C0_ENTRYLO1: 0x3FFFFFFF,
            C0_CONTEXT: 0xFFFFFFFFFF800000, C0_PAGEMASK: 0x01FFE000, C0_WIRED: 0x3F,
            C0_ENTRYHI: 0xC00000FFFFFFE0FF, C0_STATUS: 0xFF57FFFF, C0_CAUSE: 0x300, C0_EPC: M64,
            C0_CONFIG: 0x3F, C0_LLADDR: M32, C0_WATCHLO: 0xFFFFFFFB, C0_WATCHHI: 0xF,
            C0_XCONTEXT: 0xFFFFFFFE00000000, C0_ECC: 0xFF, C0_TAGLO: M32, C0_TAGHI: M32,
            C0_ERROREPC: M64}
C0_EXISTS = set(C0_NAMES)

SR_IE, SR_EXL, SR_ERL, SR_KSU = 0x1, 0x2, 0x4, 0x18
SR_UX, SR_SX, SR_KX = 0x20, 0x40, 0x80
SR_TS, SR_BEV, SR_FR = 1 << 21, 1 << 22, 1 << 26
SR_CU0, SR_CU1 = 1 << 28, 1 << 29

EXC_INT, EXC_MOD, EXC_TLBL, EXC_TLBS, EXC_ADEL, EXC_ADES, EXC_IBE, EXC_DBE = 0, 1, 2, 3, 4, 5, 6, 7
EXC_SYS, EXC_BP, EXC_RI, EXC_CPU, EXC_OV, EXC_TR, EXC_FPE = 8, 9, 10, 11, 12, 13, 15
EXC_NAMES = {0: 'Int', 1: 'Mod', 2: 'TLBL', 3: 'TLBS', 4: 'AdEL', 5: 'AdES', 6: 'IBE', 7: 'DBE',
             8: 'Sys', 9: 'Bp', 10: 'RI', 11: 'CpU', 12: 'Ov', 13: 'Tr', 15: 'FPE'}

KERNEL, SUPERVISOR, USER = 0, 1, 2
VPN2_R = 0xC00000FFFFFFE000                 # R (63:62) and VPN2 (39:13) of a va / EntryHi
TLB_ENTRIES = 48
FCR31_WMASK = 0x0183FFFF
FCR31_CAUSE = 0x3F << 12
FCR31_C = 1 << 23
FCR31_FS = 1 << 24

# 64-bit operations: RI in 32-bit User or Supervisor mode (gap 1)
OPS64 = frozenset('DADD DADDI DADDIU DADDU DSUB DSUBU DMULT DMULTU DDIV DDIVU DSLL DSRL DSRA DSLL32 '
                  'DSRL32 DSRA32 DSLLV DSRLV DSRAV LD LDL LDR LLD LWU SD SDL SDR SCD DMFC0 DMTC0'.split())


class Exc(Exception):
    """An exception an instruction (or a fetch) raises (r4k.inc section 5).
    badva: the address for BadVAddr (None: BadVAddr unchanged); tlb: also EntryHi, Context and
    XContext; refill: a TLB miss (the refill vectors when EXL = 0); ce: Cause.CE for CpU."""

    def __init__(self, code, badva=None, tlb=False, refill=False, ce=0):
        super().__init__(EXC_NAMES.get(code, code))
        self.code, self.badva, self.tlb, self.refill, self.ce = code, badva, tlb, refill, ce


class BusError(Exception):
    pass


# ════════════════════════════════════════════════════════════════════════════════════════════════
#  The decoder (manual appendix A figure A-2, appendix B figure B-3)
# ════════════════════════════════════════════════════════════════════════════════════════════════
OPCODE = {2: 'J', 3: 'JAL', 4: 'BEQ', 5: 'BNE', 6: 'BLEZ', 7: 'BGTZ', 8: 'ADDI', 9: 'ADDIU',
          10: 'SLTI', 11: 'SLTIU', 12: 'ANDI', 13: 'ORI', 14: 'XORI', 15: 'LUI', 16: 'COP0',
          17: 'COP1', 18: 'COP2', 19: 'COP3', 20: 'BEQL', 21: 'BNEL', 22: 'BLEZL', 23: 'BGTZL',
          24: 'DADDI', 25: 'DADDIU', 26: 'LDL', 27: 'LDR', 32: 'LB', 33: 'LH', 34: 'LWL', 35: 'LW',
          36: 'LBU', 37: 'LHU', 38: 'LWR', 39: 'LWU', 40: 'SB', 41: 'SH', 42: 'SWL', 43: 'SW',
          44: 'SDL', 45: 'SDR', 46: 'SWR', 47: 'CACHE', 48: 'LL', 49: 'LWC1', 50: 'LWC2',
          51: 'LWC3', 52: 'LLD', 53: 'LDC1', 54: 'LDC2', 55: 'LD', 56: 'SC', 57: 'SWC1',
          58: 'SWC2', 59: 'SWC3', 60: 'SCD', 61: 'SDC1', 62: 'SDC2', 63: 'SD'}
SPECIAL = {0: 'SLL', 2: 'SRL', 3: 'SRA', 4: 'SLLV', 6: 'SRLV', 7: 'SRAV', 8: 'JR', 9: 'JALR',
           12: 'SYSCALL', 13: 'BREAK', 15: 'SYNC', 16: 'MFHI', 17: 'MTHI', 18: 'MFLO', 19: 'MTLO',
           20: 'DSLLV', 22: 'DSRLV', 23: 'DSRAV', 24: 'MULT', 25: 'MULTU', 26: 'DIV', 27: 'DIVU',
           28: 'DMULT', 29: 'DMULTU', 30: 'DDIV', 31: 'DDIVU', 32: 'ADD', 33: 'ADDU', 34: 'SUB',
           35: 'SUBU', 36: 'AND', 37: 'OR', 38: 'XOR', 39: 'NOR', 42: 'SLT', 43: 'SLTU',
           44: 'DADD', 45: 'DADDU', 46: 'DSUB', 47: 'DSUBU', 48: 'TGE', 49: 'TGEU', 50: 'TLT',
           51: 'TLTU', 52: 'TEQ', 54: 'TNE', 56: 'DSLL', 58: 'DSRL', 59: 'DSRA', 60: 'DSLL32',
           62: 'DSRL32', 63: 'DSRA32'}
REGIMM = {0: 'BLTZ', 1: 'BGEZ', 2: 'BLTZL', 3: 'BGEZL', 8: 'TGEI', 9: 'TGEIU', 10: 'TLTI',
          11: 'TLTIU', 12: 'TEQI', 14: 'TNEI', 16: 'BLTZAL', 17: 'BGEZAL', 18: 'BLTZALL',
          19: 'BGEZALL'}
COP0_FUNCT = {1: 'TLBR', 2: 'TLBWI', 6: 'TLBWR', 8: 'TLBP', 24: 'ERET'}
COPZ_LS = {'LWC2': 2, 'LWC3': 3, 'SWC2': 2, 'SWC3': 3, 'LDC2': 2, 'SDC2': 2}


def decode(w):
    """word -> (name, rs, rt, rd, sa, imm16, word).  Names are the manual's; COP0 / COP1 decode
    to their move, branch and operation names; 'C0NOP' a COP0 no-op, 'COP1X' a COP1 encoding with
    no operation (E, gap 8), 'COPZ' anything of COP2 / COP3, 'RI' a reserved instruction."""
    op, rs, rt, rd, sa, fn = w >> 26, (w >> 21) & 31, (w >> 16) & 31, (w >> 11) & 31, (w >> 6) & 31, w & 63
    imm = w & 0xFFFF
    if op == 0:
        name = SPECIAL.get(fn, 'RI')
    elif op == 1:
        name = REGIMM.get(rt, 'RI')
    else:
        name = OPCODE.get(op, 'RI')
    if name == 'COP0':
        if rs >= 16:
            name = COP0_FUNCT.get(fn, 'C0NOP')
        else:
            name = {0: 'MFC0', 1: 'DMFC0', 4: 'MTC0', 5: 'DMTC0', 8: 'BC0'}.get(rs, 'C0NOP')
    elif name == 'COP1':
        if rs >= 16:
            name = 'FPU'
        else:
            name = {0: 'MFC1', 1: 'DMFC1', 2: 'CFC1', 4: 'MTC1', 5: 'DMTC1', 6: 'CTC1', 8: 'BC1'}.get(rs, 'COP1X')
    elif name in ('COP2', 'COP3') or name in COPZ_LS:
        name = 'COPZ'
    return name, rs, rt, rd, sa, imm, w


# ════════════════════════════════════════════════════════════════════════════════════════════════
#  The test machine (r4k.inc section 13)
# ════════════════════════════════════════════════════════════════════════════════════════════════
class Machine:
    """RAM at pa 0, the halt / putc / pins registers, the PROM.  The CPU reads and writes RAM
    itself; everything else comes here through bus_read / bus_write (r4k.inc 12)."""

    def __init__(self, img, out=None):
        self.ram = bytearray(img.ram_size)
        self.prom = bytearray(PROM_SIZE)
        self.prom_loaded = []                       # [start, end) pa ranges with data (gap 12)
        for pa, data in img.segments():
            g = host_words_to_guest(data)
            if PROM_PA <= pa < 0x20000000:
                if pa + len(g) > PROM_PA + PROM_SIZE:
                    raise ValueError('PROM segment %x outside the 1 MiB window' % pa)
                self.prom[pa - PROM_PA:pa - PROM_PA + len(g)] = g
                self.prom_loaded.append((pa, pa + len(g)))
            elif pa + len(g) <= len(self.ram):
                self.ram[pa:pa + len(g)] = g
            else:
                raise ValueError('segment %x+%x is neither RAM nor PROM' % (pa, len(g)))
        self.out = out
        self.halted = False
        self.halt_code = 0
        self.stop = False                           # r4k_stop: the run ends at the next check
        self.log = 0                                # the log's sum
        self.cpu = None

    def in_prom(self, pa, n):
        return PROM_PA <= pa and pa + n <= PROM_PA + PROM_SIZE

    def prom_gap(self, pa, n):
        """reading PROM bytes no segment loaded (gap 12)"""
        if not any(s <= pa and pa + n <= e for s, e in self.prom_loaded):
            self.cpu.gap('prom-unloaded-read')

    def fetch_word(self, pa):
        """an instruction fetch outside RAM: the PROM window (r4k_rom), else a bus error"""
        if self.in_prom(pa, 4):
            self.prom_gap(pa, 4)
            return int.from_bytes(self.prom[pa - PROM_PA:pa - PROM_PA + 4], 'big')
        raise BusError()

    def bus_read(self, pa, nwords):
        """nwords (1 or 2) words at the word-aligned pa -> [words]; raises BusError.  Latency 0."""
        out = []
        for i in range(nwords):
            a = pa + 4 * i
            if self.in_prom(a, 4):
                self.prom_gap(a, 4)
                out.append(int.from_bytes(self.prom[a - PROM_PA:a - PROM_PA + 4], 'big'))
            else:
                if HALT_PA <= a < ENDRUN_PA + 4 or CHECK_PA <= a < EMPTY_PA + 4 or LOG_PA <= a < LOG_PA + LOG_SIZE:
                    self.cpu.gap('device-register-read')
                raise BusError()
        return out

    def bus_write(self, pa, data, bmask):
        """data: the guest word with its stored bytes in place (unselected bytes 0); bmask bit j
        selects guest byte j (0 = the most significant).  Writes outside the devices are ignored."""
        if pa == HALT_PA:
            if bmask != 0xF:
                self.cpu.gap('partial-halt-store')
            self.halted, self.halt_code, self.stop = True, data, True
        elif pa == PUTC_PA:
            if self.out is not None:
                self.out.write(chr(data & 0xFF))
        elif pa == PINS_PA:
            self.cpu.pins = data & 0x3F              # r4k_set_pins: seen at the next check
        elif pa == CLOCK_PA:
            self.cpu.clock += data                   # the clock's step; looked at when a run starts
        elif pa == ENDRUN_PA:
            self.cpu.run_starts = True               # r4k_stop: the next check is another run's first
        elif LOG_PA <= pa < LOG_PA + LOG_SIZE:       # the log: every store in order (posted: r4k.inc 12)
            be = sum(8 >> j for j in range(4) if bmask >> j & 1)
            self.log = self.log * 33 + data + (be << 16 | pa - LOG_PA) & M32
        elif pa == CHECK_PA:
            if data != self.log:
                self.halted, self.halt_code, self.stop = True, 0xBAD50000, True
            self.log = 0


# ════════════════════════════════════════════════════════════════════════════════════════════════
#  The CPU
# ════════════════════════════════════════════════════════════════════════════════════════════════
class R4000:
    decode = staticmethod(decode)               # (the R10000's model, test/r10k/refmodel10.py, has
    HANDLERS = None                             # its own; set below)
    NTLB = TLB_ENTRIES
    FCR31_WMASK = FCR31_WMASK

    def __init__(self, m, img):
        self.m = m
        m.cpu = self
        self.gaps = []                              # [(pc or None, what)] gap hits (docstring)
        self.cur_pc = None
        # ── reset (r4k.inc 5) ──
        self.now = 0
        self.gpr = [0] * 32
        self.hi = self.lo = 0
        self.pc = 0xFFFFFFFFBFC00000
        self.in_ds = False                          # the instruction at pc is in a delay slot
        self.slot_next = 0                          # ... and goes on here after it
        self.cp0 = [0] * 32
        self.cp0[C0_STATUS] = SR_ERL | SR_BEV
        self.cp0[C0_CONFIG] = img.config & M32      # all 32 bits the configuration's at reset
        self.cp0[C0_PRID] = img.prid & M32
        self.count_base = 0                         # Count = (t - count_base) mod 2^32
        self.random_epoch = 0                       # Random = 47 - ((t - e) mod (48 - Wired))
        self.timer_at = 1 << 32                     # Count = Compare = 0 at reset: first match 2^32 later
        self.ip7 = False                            # the timer interrupt's latch
        self.timer_on = bool(img.flags & FLAG_TIMER)
        # Count on the test machine's clock (r4k.inc 6, r4k_count_src), the guest's ideas of it as
        # unbounded numbers: what Count would be without its 32 bits
        self.on_clock = bool(img.flags & FLAG_CLOCK)
        self.clock = 0
        self.run_starts = True
        self.known = self.since = 0                 # the Count the guest knows; the match is looked for after
        self.pins = img.init_pins & 0x3F            # the interrupt register (r4k_set_pins)
        self.llbit = 0
        self.tlb = [(0, 0, 0, 0)] * self.NTLB       # (PageMask, EntryHi & ~mask, EntryLo0, EntryLo1)
        self.fpr = [0] * 32
        self.fcr31 = 0
        self.fcr0 = img.fcr0 & M32
        self.make_caches(img)
        # statistics
        self.instret = 0
        self.nexc = 0
        self.fetch_faults = 0                       # consecutive fetch exceptions (a guard)
        # ── the image's initial state (r4k.inc 13) ──
        self.pc = img.init_pc & M64
        self.cp0[C0_STATUS] = img.init_status & M32
        for i in range(1, 32):
            self.gpr[i] = img.init_regs[i] & M64
        self.hi, self.lo = img.init_hi & M64, img.init_lo & M64
        self.fpr = [v & M64 for v in img.init_fpr]
        self.fcr31 = img.init_fcr31 & self.FCR31_WMASK
        self.decoded = {}

    def make_caches(self, img):
        # caches as tag arrays (r4k.inc 7, 13): the primaries' sizes from Config.IC / DC (read
        # only), their lines from Config.IB / DB as they are when CACHE runs (16 << bit; the array
        # has an entry per 16 bytes, indexed by line number); the secondary 1 MiB, line 16 << SB
        cfg = img.config & M32
        self.cache = {}                             # CACHE's cache field -> (tags, size, line bit or None)
        ic, dc = 1 << (12 + ((cfg >> 9) & 7)), 1 << (12 + ((cfg >> 6) & 7))
        self.cache[0] = ([0] * (ic // 16), ic, 5)   # I: line from Config.IB (bit 5)
        self.cache[1] = ([0] * (dc // 16), dc, 4)   # D: line from Config.DB (bit 4)
        if not (cfg >> 17) & 1:                     # Config.SC = 0: a secondary cache
            sl = 16 << ((cfg >> 22) & 3)
            s = ([0] * ((1 << 20) // sl), 1 << 20, None)
            self.s_line = sl
            self.cache[2] = self.cache[3] = s       # SI and SD: one unified array (gap 21)

    # ── helpers ──────────────────────────────────────────────────────────────────────────────
    def gap(self, what):
        """an instruction depends on a choice r4k.inc doesn't make (module docstring)"""
        self.gaps.append((self.cur_pc, what))

    def w(self, r, v):
        if r:
            self.gpr[r] = v & M64

    def mode(self):
        """r4k.inc 4: kernel if EXL or ERL or KSU = 0, supervisor if KSU = 1, else user"""
        st = self.cp0[C0_STATUS]
        if st & (SR_EXL | SR_ERL):
            return KERNEL
        ksu = (st >> 3) & 3
        return KERNEL if ksu == 0 else SUPERVISOR if ksu == 1 else USER

    def xmode(self, mode=None):
        """the mode's address width is 64 bits (KX / SX / UX)"""
        mode = self.mode() if mode is None else mode
        return bool(self.cp0[C0_STATUS] & (SR_KX, SR_SX, SR_UX)[mode])

    def cause(self):
        """Cause as read: IP7:2 from the interrupt register, IP7 the timer while it is on"""
        ip = self.pins & 0x3F
        if self.timer_on:
            ip = (ip & 0x1F) | (0x20 if self.ip7 else 0)
        return (self.cp0[C0_CAUSE] & ~0xFC00) | (ip << 10)

    def int_req(self):
        """r4k.inc 6: IE && !EXL && !ERL && (Cause.IP & Status.IM) != 0"""
        st = self.cp0[C0_STATUS]
        if not st & SR_IE or st & (SR_EXL | SR_ERL):
            return False
        return bool(self.cause() & st & 0xFF00)

    def random(self):
        """Random at the current instruction (r4k.inc 6)"""
        wired = self.cp0[C0_WIRED] & 0x3F
        top = self.NTLB - 1
        if wired >= top:
            return top
        return top - ((self.now - self.random_epoch) % (self.NTLB - wired))

    def count(self):
        return ((self.clock if self.on_clock else self.now) - self.count_base) & M32

    def clock_count(self):
        """Count on the clock, without its 32 bits' end"""
        return self.clock - self.count_base

    def clock_next(self, after):
        """the next time after that Count equals Compare, likewise"""
        return after + 1 + ((self.cp0[C0_COMPARE] - after - 1) & M32)

    def clock_look(self):
        """a run starts: has Count been at Compare since what the guest could expect?  A match
        is also something the guest knows of Count; what it knew long ago isn't"""
        c = self.clock_count()
        at = self.clock_next(self.since)
        if self.timer_on:
            if self.since < at <= c:
                self.ip7 = True
                self.known = max(self.known, at)
            self.known = max(self.known, c - KNOWN)
            self.since = c

    def timer_rearm(self):
        """after a write to Count or Compare at t = now: IP7 is set at the check before the first
        instruction (from t + 1 on) whose Count equals Compare (r4k.inc 6)"""
        t1 = self.now + 1
        c1 = (t1 - self.count_base) & M32
        self.timer_at = t1 + ((self.cp0[C0_COMPARE] - c1) & M32)

    # ── exceptions (r4k.inc 5) ───────────────────────────────────────────────────────────────
    def take_exception(self, e):
        st = self.cp0[C0_STATUS]
        cause = self.cp0[C0_CAUSE]
        if not st & SR_EXL:
            if self.in_ds:
                self.cp0[C0_EPC] = (self.pc - 4) & M64
                cause |= 1 << 31
            else:
                self.cp0[C0_EPC] = self.pc
                cause &= ~(1 << 31)
            offset = (0x080 if self.xmode() else 0x000) if e.refill else 0x180
        else:
            offset = 0x180
        cause = (cause & ~0x7C) | (e.code << 2)
        if e.code == EXC_CPU:
            cause = (cause & ~(3 << 28)) | (e.ce << 28)
        self.cp0[C0_CAUSE] = cause & M32
        if e.badva is not None:
            va = e.badva
            if not self.xmode():                        # 32-bit mode: the address as used
                va = sext32(va & M32)                   # (r4k.inc 4)
            self.cp0[C0_BADVADDR] = va
            if e.tlb:
                self.cp0[C0_ENTRYHI] = (va & VPN2_R) | (self.cp0[C0_ENTRYHI] & 0xFF)
                self.cp0[C0_CONTEXT] = (self.cp0[C0_CONTEXT] & 0xFFFFFFFFFF800000) | (((va >> 13) & 0x7FFFF) << 4)
                self.cp0[C0_XCONTEXT] = ((self.cp0[C0_XCONTEXT] & 0xFFFFFFFE00000000)
                                         | ((va >> 62) << 31) | (((va >> 13) & 0x7FFFFFF) << 4))
        self.cp0[C0_STATUS] = st | SR_EXL
        self.pc = ((0xFFFFFFFFBFC00200 if st & SR_BEV else 0xFFFFFFFF80000000) + offset) & M64
        self.in_ds = False
        self.nexc += 1

    # ── address translation (r4k.inc 4) ──────────────────────────────────────────────────────
    def translate(self, va, acc):
        """va -> pa.  acc: 'f' fetch, 'l' load, 's' store, 'c' CACHE (as a load, never Mod).
        Raises Exc for an address error or a TLB exception."""
        st = self.cp0[C0_STATUS]
        mode = self.mode()
        ae = EXC_ADES if acc == 's' else EXC_ADEL
        if not self.xmode(mode):
            # 32-bit mode: the low 32 bits, sign-extended (r4k.inc 4: base + offset wraps at 32
            # bits as on the R3000; IRIX's o32 programs depend on it)
            va = sext32(va & M32)
            a = va & M32
            if a < 0x80000000:                          # kuseg / suseg / useg
                if st & SR_ERL:
                    return a
                return self.tlb_map(va, acc)
            if mode == KERNEL:
                if a < 0xA0000000:
                    return a - 0x80000000               # kseg0
                if a < 0xC0000000:
                    return a - 0xA0000000               # kseg1
                return self.tlb_map(va, acc)            # ksseg, kseg3
            if mode == SUPERVISOR and 0xC0000000 <= a < 0xE0000000:
                return self.tlb_map(va, acc)            # sseg
            raise Exc(ae, badva=va)
        region = va >> 62
        if region == 0:
            if va < 1 << 40:                            # xkuseg / xsuseg / xuseg
                if st & SR_ERL:
                    if va >= 1 << 31:
                        self.gap('erl-xkuseg-above-2g')
                    return va & PA_MASK
                return self.tlb_map(va, acc)
        elif region == 1:
            if mode != USER and (va & ((1 << 62) - 1)) < 1 << 40:
                return self.tlb_map(va, acc)            # xksseg / xsseg
        elif region == 2:
            if mode == KERNEL and (va >> 36) & ((1 << 23) - 1) == 0:
                return va & PA_MASK                     # xkphys
        else:
            if va >= 0xFFFFFFFF80000000:                # the compatibility segments
                a = va & M32
                if mode == KERNEL:
                    if a < 0xA0000000:
                        return a - 0x80000000           # ckseg0
                    if a < 0xC0000000:
                        return a - 0xA0000000           # ckseg1
                    return self.tlb_map(va, acc)        # cksseg, ckseg3
                if mode == SUPERVISOR and 0xC0000000 <= a < 0xE0000000:
                    return self.tlb_map(va, acc)        # cksseg
            elif mode == KERNEL and va <= 0xC00000FF7FFFFFFF:
                return self.tlb_map(va, acc)            # xkseg
        raise Exc(ae, badva=va)

    def tlb_lookup(self, va, asid):
        """the lowest numbered entry matching va's R and VPN2 (above the entry's mask) and (G or
        ASID); a multiple match of entries that differ sets Status.TS.  -> index or -1."""
        hits = []
        for i, (mask, hi, lo0, lo1) in enumerate(self.tlb):
            cmp = VPN2_R & ~mask
            if (va ^ hi) & cmp == 0 and (lo0 & 1 or (hi & 0xFF) == asid):
                hits.append(i)
        if not hits:
            return -1
        first = self.tlb[hits[0]]
        if any(self.tlb[j] != first for j in hits[1:]):
            self.cp0[C0_STATUS] |= SR_TS
        return hits[0]

    def tlb_map(self, va, acc):
        """a mapped address through the TLB: refill, invalid, modified (r4k.inc 4)"""
        i = self.tlb_lookup(va, self.cp0[C0_ENTRYHI] & 0xFF)
        store = acc == 's'
        code = EXC_TLBS if store else EXC_TLBL
        if i < 0:
            raise Exc(code, badva=va, tlb=True, refill=True)
        mask, hi, lo0, lo1 = self.tlb[i]
        odd = ((mask >> 1) | 0xFFF) + 1                 # the even/odd page bit
        lo = lo1 if va & odd else lo0
        if not lo & 2:
            raise Exc(code, badva=va, tlb=True)
        if store and not lo & 4:
            raise Exc(EXC_MOD, badva=va, tlb=True)
        off = odd - 1
        base = ((lo >> 6) & 0xFFFFFF) << 12
        if base & off:
            self.gap('pfn-bits-under-page-offset')
        return (base & ~off) | (va & off)

    # ── memory ───────────────────────────────────────────────────────────────────────────────
    def read_pa(self, pa, size, berr=EXC_DBE):
        """size (1, 2, 4, 8) bytes at the aligned pa -> big-endian value.  RAM in place; anything
        else through bus_read, whole words (r4k.inc 12); a bus error raises IBE / DBE."""
        ram = self.m.ram
        if pa + size <= len(ram):
            return int.from_bytes(ram[pa:pa + size], 'big')
        wpa = pa & ~3
        try:
            words = self.m.bus_read(wpa, 2 if size == 8 else 1)
        except BusError:
            raise Exc(berr)
        data = b''.join(x.to_bytes(4, 'big') for x in words)
        return int.from_bytes(data[pa - wpa:pa - wpa + size], 'big')

    def write_masked(self, base, size, value, bmask):
        """store the bytes of value (size 4 or 8 bytes at the aligned base, big-endian) that bmask
        selects (bit j = byte j from base).  RAM in place; anything else through bus_write, one
        call per word with a selected byte, the word at base first."""
        ram = self.m.ram
        if base + size <= len(ram):
            for j in range(size):
                if bmask >> j & 1:
                    ram[base + j] = (value >> (8 * (size - 1 - j))) & 0xFF
            return
        for k in range(size // 4):
            wm = (bmask >> (4 * k)) & 0xF
            if not wm:
                continue
            wv = (value >> (8 * (size - 4 - 4 * k))) & M32
            sel = sum(0xFF << (8 * (3 - j)) for j in range(4) if wm >> j & 1)
            self.m.bus_write(base + 4 * k, wv & sel, wm)

    def store(self, pa, size, value):
        """an aligned store of size (1, 2, 4, 8) bytes"""
        if size >= 4:
            self.write_masked(pa, size, value, (1 << size) - 1)
        else:
            base = pa & ~3
            k = pa & 3
            self.write_masked(base, 4, (value & ((1 << (8 * size)) - 1)) << (8 * (4 - size - k)),
                              ((1 << size) - 1) << k)

    def fetch(self, pc):
        """the instruction word at pc: AdEL, TLBL (refill / invalid), IBE (r4k.inc 5)"""
        if pc & 3:
            raise Exc(EXC_ADEL, badva=pc)
        pa = self.translate(pc, 'f')
        ram = self.m.ram
        if pa + 4 <= len(ram):
            return int.from_bytes(ram[pa:pa + 4], 'big')
        try:
            return self.m.fetch_word(pa)
        except BusError:
            raise Exc(EXC_IBE)

    def fetch_raises(self):
        """would the fetch of the next instruction raise an exception?"""
        try:
            self.fetch(self.pc if self.xmode() else sext32(self.pc & M32))
        except Exc:
            return True
        return False

    # ── CP0 (r4k.inc 6) ──────────────────────────────────────────────────────────────────────
    def cp0_read(self, r):
        """the 64-bit value DMFC0 reads (MFC0: its low 32 bits sign-extended)"""
        if r == C0_RANDOM:
            return self.random()
        if r == C0_COUNT:
            if self.on_clock:
                self.known = self.clock_count()
            return self.count()
        if r == C0_CAUSE:
            return self.cause()
        if r not in C0_EXISTS:
            return 0
        return self.cp0[r]

    def cp0_write(self, r, v):
        """MTC0 (v = the sign extension of the low 32 bits) or DMTC0 (v = all 64) to register r"""
        if r == C0_COUNT:
            if self.on_clock:
                self.count_base = self.clock - (v & M32)
                self.known = self.since = v & M32
                return
            self.count_base = self.now + 1 - (v & M32)  # the next instruction reads v
            self.timer_rearm()
            return
        if r == C0_COMPARE:
            self.cp0[C0_COMPARE] = v & M32
            self.ip7 = False                            # a write clears the timer interrupt
            if self.on_clock:                           # from what the guest knows, if the clock has
                c = self.clock_count()                  # stepped over the value since
                self.since = self.known if self.clock_next(self.known) <= c else c
                return
            self.timer_rearm()
            return
        mask = C0_WMASK.get(r)
        if mask is None:
            return                                      # read only, or no such register
        if r == C0_STATUS and (v ^ self.cp0[r]) & SR_TS:
            self.gap('status-ts-write')
        if r == C0_LLADDR and v >> 32:
            self.gap('lladdr-high-bits')
        if r == C0_CONFIG:
            for which, bit in ((0, 5), (1, 4)):
                if (v ^ self.cp0[r]) >> bit & 1 and any(self.cache[which][0]):
                    self.gap('line-size-change-with-tags')      # gap 20
        self.cp0[r] = (self.cp0[r] & ~mask & M64) | (v & mask)
        if r == C0_WIRED:
            self.random_epoch = self.now + 1            # the next instruction sees 47

    def cp0_usable(self):
        """CP0 instructions: always in kernel mode, else CU0 (CpU)"""
        if self.mode() != KERNEL and not self.cp0[C0_STATUS] & SR_CU0:
            raise Exc(EXC_CPU, ce=0)

    def tlb_write(self, i):
        """TLBWI / TLBWR (manual A-171): the entry's G is the AND of the two G bits"""
        mask = self.cp0[C0_PAGEMASK] & 0x01FFE000
        if mask not in LEGAL_MASKS:
            self.gap('illegal-pagemask')
        lo0, lo1 = self.cp0[C0_ENTRYLO0], self.cp0[C0_ENTRYLO1]
        g = lo0 & lo1 & 1
        hi = self.cp0[C0_ENTRYHI] & (VPN2_R | 0xFF) & ~mask
        self.tlb[i] = (mask, hi, (lo0 & ~1) | g, (lo1 & ~1) | g)

    # ── the run (r4k.inc 3) ──────────────────────────────────────────────────────────────────
    def check(self):
        """the check before an instruction: the timer, then a requested interrupt (cost 0)"""
        if self.on_clock:
            if self.run_starts:
                self.clock_look()
                self.run_starts = False
        elif self.timer_on and self.now >= self.timer_at:
            self.ip7 = True
            while self.timer_at <= self.now:
                self.timer_at += 1 << 32
        if self.int_req():
            if self.m.stop:
                self.gap('interrupt-at-halt')
            elif self.fetch_raises():                   # the fetch goes first (r4k.inc 3): step()
                return                                  # takes it, the interrupt waits
            self.cur_pc = None
            self.take_exception(Exc(EXC_INT))

    def step(self):
        """one instruction at t = now.  A fetch exception costs nothing; an instruction that
        executes costs one cycle, whether it completes or raises an exception (r4k.inc 3)."""
        pc = self.pc
        if not self.xmode():                            # 32-bit mode: the pc as an address
            pc = self.pc = sext32(pc & M32)             # (r4k.inc 4)
        self.cur_pc = pc
        try:
            word = self.fetch(pc)
        except Exc as e:
            self.fetch_faults += 1
            self.take_exception(e)
            return
        self.fetch_faults = 0
        d = self.decoded.get(word)
        if d is None:
            d = self.decoded[word] = self.decode(word)
        self.br = None                                  # (taken, target, likely) of a branch
        self.eret_target = None
        try:
            if d[0] in OPS64 and self.mode() != KERNEL and not self.xmode():
                self.gap('64-bit-op-in-32-bit-mode')
                raise Exc(EXC_RI)
            self.HANDLERS[d[0]](self, d)
        except Exc as e:
            self.now += 1
            self.take_exception(e)
            return
        self.now += 1
        self.instret += 1
        # where the next instruction is (r4k.inc 3, 9)
        if self.eret_target is not None:
            self.pc, self.in_ds = self.eret_target, False
        elif self.br is not None:
            taken, target, likely = self.br
            if taken:
                self.pc, self.in_ds, self.slot_next = (pc + 4) & M64, True, target
            elif likely:
                self.pc, self.in_ds = (pc + 8) & M64, False     # the slot is nullified
            else:
                self.pc, self.in_ds, self.slot_next = (pc + 4) & M64, True, (pc + 8) & M64
        elif self.in_ds:
            self.pc, self.in_ds = self.slot_next, False
        else:
            self.pc = (pc + 4) & M64

    def run(self, max_cycles, each=None):
        """until the check after the halting store, or max_cycles; each(cpu) instead of step()
        (the trace) when given"""
        while True:
            self.check()
            if self.m.stop or self.now >= max_cycles or self.fetch_faults > 10000:
                return
            if each is not None:
                each(self)
            else:
                self.step()

    # ════════════════════════════════════════════════════════════════════════════════════════
    #  Instructions
    # ════════════════════════════════════════════════════════════════════════════════════════
    # Each takes the decoded tuple (name, rs, rt, rd, sa, imm16, word) and raises Exc.

    # ── ALU ──
    def i_alu3(self, d):
        """three-register ALU operations; 32-bit ones use the low 32 bits and sign-extend
        (r4k.inc 9); ADD / SUB / DADD / DSUB trap on overflow, leaving rd alone"""
        n, rs, rt, rd = d[0], d[1], d[2], d[3]
        a, b = self.gpr[rs], self.gpr[rt]
        if n in ('ADD', 'SUB'):
            r = s32(a) + s32(b) if n == 'ADD' else s32(a) - s32(b)
            if not -(1 << 31) <= r < 1 << 31:
                raise Exc(EXC_OV)
            v = sext32(r)
        elif n in ('DADD', 'DSUB'):
            r = s64(a) + s64(b) if n == 'DADD' else s64(a) - s64(b)
            if not -(1 << 63) <= r < 1 << 63:
                raise Exc(EXC_OV)
            v = r
        elif n == 'ADDU':
            v = sext32(a + b)
        elif n == 'SUBU':
            v = sext32(a - b)
        elif n == 'DADDU':
            v = a + b
        elif n == 'DSUBU':
            v = a - b
        elif n == 'AND':
            v = a & b
        elif n == 'OR':
            v = a | b
        elif n == 'XOR':
            v = a ^ b
        elif n == 'NOR':
            v = ~(a | b)
        elif n == 'SLT':
            v = int(s64(a) < s64(b))
        else:  # SLTU
            v = int(a < b)
        self.w(rd, v)

    def i_alui(self, d):
        """immediate ALU operations: sign-extended immediates, ANDI / ORI / XORI zero-extended"""
        n, rs, rt, imm = d[0], d[1], d[2], d[5]
        a = self.gpr[rs]
        si = sext16(imm)
        if n == 'ADDI':
            r = s32(a) + s64(si)
            if not -(1 << 31) <= r < 1 << 31:
                raise Exc(EXC_OV)
            v = sext32(r)
        elif n == 'DADDI':
            r = s64(a) + s64(si)
            if not -(1 << 63) <= r < 1 << 63:
                raise Exc(EXC_OV)
            v = r
        elif n == 'ADDIU':
            v = sext32(a + si)
        elif n == 'DADDIU':
            v = a + si
        elif n == 'SLTI':
            v = int(s64(a) < s64(si))
        elif n == 'SLTIU':
            v = int(a < si)
        elif n == 'ANDI':
            v = a & imm
        elif n == 'ORI':
            v = a | imm
        elif n == 'XORI':
            v = a ^ imm
        else:  # LUI
            v = sext32(imm << 16)
        self.w(rt, v)

    def i_shift(self, d):
        """shifts: 32-bit ones on the low word, sign-extended; D*32 add 32 to sa; the variable
        forms take rs's low 5 (6) bits"""
        n, rs, rt, rd, sa = d[0], d[1], d[2], d[3], d[4]
        b = self.gpr[rt]
        if n.endswith('V'):
            sa = self.gpr[rs] & (63 if n[0] == 'D' else 31)
            n = n[:-1]
        if n.endswith('32'):
            sa += 32
            n = n[:-2]
        if n == 'SLL':
            v = sext32(b << sa)
        elif n == 'SRL':
            v = sext32((b & M32) >> sa)
        elif n == 'SRA':
            v = sext32(s32(b) >> sa)
        elif n == 'DSLL':
            v = b << sa
        elif n == 'DSRL':
            v = b >> sa
        else:  # DSRA
            v = s64(b) >> sa
        self.w(rd, v)

    def i_muldiv(self, d):
        """MULT/MULTU/DIV/DIVU (32-bit, results sign-extended) and the D forms; division by
        zero and the overflowing quotients as r4k.inc 9 decides"""
        n, a, b = d[0], self.gpr[d[1]], self.gpr[d[2]]
        if n in ('MULT', 'MULTU'):
            p = s32(a) * s32(b) if n == 'MULT' else (a & M32) * (b & M32)
            self.lo, self.hi = sext32(p), sext32(p >> 32)
        elif n in ('DMULT', 'DMULTU'):
            p = s64(a) * s64(b) if n == 'DMULT' else a * b
            self.lo, self.hi = p & M64, (p >> 64) & M64
        elif n in ('DIV', 'DIVU'):
            x, y = (s32(a), s32(b)) if n == 'DIV' else (a & M32, b & M32)
            if y == 0:
                self.lo = 1 if (n == 'DIV' and x < 0) else M64
                self.hi = sext32(x)
            else:
                q = abs(x) // abs(y)
                if (x < 0) != (y < 0):
                    q = -q
                self.lo, self.hi = sext32(q), sext32(x - q * y)   # 0x80000000 / -1: LO wraps
        else:  # DDIV, DDIVU
            x, y = (s64(a), s64(b)) if n == 'DDIV' else (a, b)
            if y == 0:
                self.lo = 1 if (n == 'DDIV' and x < 0) else M64
                self.hi = x & M64
            else:
                q = abs(x) // abs(y)
                if (x < 0) != (y < 0):
                    q = -q
                self.lo, self.hi = q & M64, (x - q * y) & M64

    def i_hilo(self, d):
        n = d[0]
        if n == 'MFHI':
            self.w(d[3], self.hi)
        elif n == 'MFLO':
            self.w(d[3], self.lo)
        elif n == 'MTHI':
            self.hi = self.gpr[d[1]]
        else:
            self.lo = self.gpr[d[1]]

    # ── branches and jumps (r4k.inc 3, 9) ──
    def i_branch(self, d):
        """the conditional branches: target = pc + 4 + offset << 2; the L forms nullify the slot
        when not taken; the AL forms link (pc + 8) whether taken or not"""
        n, rs, rt, imm = d[0], d[1], d[2], d[5]
        a, b = self.gpr[rs], self.gpr[rt]
        base = n[:-1] if n.endswith('L') and n not in ('BLTZAL', 'BGEZAL') else n
        likely = base != n
        if base in ('BLTZAL', 'BGEZAL'):
            if rs == 31:
                self.gap('link-branch-reads-r31')
            link = True
            base = base[:4]
        else:
            link = False
        sa = s64(a)
        taken = {'BEQ': a == b, 'BNE': a != b, 'BLEZ': sa <= 0, 'BGTZ': sa > 0,
                 'BLTZ': sa < 0, 'BGEZ': sa >= 0}[base]
        target = (self.pc + 4 + (sext16(imm) << 2)) & M64
        if link:
            self.w(31, self.pc + 8)
        self.br = (taken, target, likely)

    def i_jump(self, d):
        n = d[0]
        if n in ('J', 'JAL'):
            target = ((self.pc + 4) & ~0x0FFFFFFF & M64) | ((d[6] & 0x03FFFFFF) << 2)
            if n == 'JAL':
                self.w(31, self.pc + 8)
        else:
            target = self.gpr[d[1]]                     # read before the link (gap 14)
            if n == 'JALR':
                if d[3] == d[1] and d[3]:
                    self.gap('jalr-rd-equals-rs')
                self.w(d[3], self.pc + 8)
        self.br = (True, target, False)

    # ── traps, system calls ──
    def i_trap(self, d):
        n, a = d[0], self.gpr[d[1]]
        if n.endswith('I') or n.endswith('IU'):
            b = sext16(d[5])
            n = n.replace('I', '', 1) if n.endswith('IU') else n[:-1]
        else:
            b = self.gpr[d[2]]
        hit = {'TGE': s64(a) >= s64(b), 'TGEU': a >= b, 'TLT': s64(a) < s64(b), 'TLTU': a < b,
               'TEQ': a == b, 'TNE': a != b}[n]
        if hit:
            raise Exc(EXC_TR)

    def i_syscall(self, d):
        raise Exc(EXC_SYS)

    def i_break(self, d):
        raise Exc(EXC_BP)

    def i_ri(self, d):
        raise Exc(EXC_RI)

    def i_nop(self, d):
        pass                                            # SYNC (r4k.inc 9)

    # ── loads and stores ──
    def vaddr(self, d):
        return (self.gpr[d[1]] + sext16(d[5])) & M64

    LOAD = {'LB': (1, True), 'LBU': (1, False), 'LH': (2, True), 'LHU': (2, False),
            'LW': (4, True), 'LWU': (4, False), 'LL': (4, True), 'LD': (8, False), 'LLD': (8, False)}

    def i_load(self, d):
        n = d[0]
        size, signed = self.LOAD[n]
        va = self.vaddr(d)
        if va & (size - 1):
            raise Exc(EXC_ADEL, badva=va)
        pa = self.translate(va, 'l')
        v = self.read_pa(pa, size)
        if signed:
            v = sext(v, 8 * size)
        if n in ('LL', 'LLD'):
            self.llbit = 1
            self.cp0[C0_LLADDR] = (pa >> 4) & M32
        self.w(d[2], v)

    def i_load_lr(self, d):
        """LWL / LWR / LDL / LDR, big-endian (manual A-89..A-106); the merged word of LWL / LWR is
        sign-extended (r4k.inc 9)"""
        n, rt = d[0], d[2]
        va = self.vaddr(d)
        pa = self.translate(va, 'l')
        old = self.gpr[rt]
        if n in ('LWL', 'LWR'):
            k = va & 3
            word = self.read_pa(pa & ~3, 4)
            old &= M32
            if n == 'LWL':
                v = ((word << (8 * k)) & M32) | (old & ((1 << (8 * k)) - 1))
            else:
                sh = 8 * (3 - k)
                v = (word >> sh) | (old & ~(M32 >> sh) & M32)
            self.w(rt, sext32(v))
        else:
            k = va & 7
            dw = self.read_pa(pa & ~7, 8)
            if n == 'LDL':
                v = ((dw << (8 * k)) & M64) | (old & ((1 << (8 * k)) - 1))
            else:
                sh = 8 * (7 - k)
                v = (dw >> sh) | (old & ~(M64 >> sh) & M64)
            self.w(rt, v)

    STORE = {'SB': 1, 'SH': 2, 'SW': 4, 'SD': 8, 'SC': 4, 'SCD': 8}

    def i_store(self, d):
        n = d[0]
        size = self.STORE[n]
        va = self.vaddr(d)
        if va & (size - 1):
            raise Exc(EXC_ADES, badva=va)
        try:
            pa = self.translate(va, 's')
        except Exc as e:
            if n in ('SC', 'SCD') and not self.llbit and e.code == EXC_MOD:
                self.gap('failing-sc-takes-mod')
            raise
        if n in ('SC', 'SCD'):
            if self.llbit:
                self.store(pa, size, self.gpr[d[2]])
            self.w(d[2], self.llbit)
            return
        self.store(pa, size, self.gpr[d[2]])

    def i_store_lr(self, d):
        """SWL / SWR / SDL / SDR, big-endian: the register's high (SWL, SDL) or low (SWR, SDR)
        bytes to the memory bytes from va to the end (start) of the word / doubleword"""
        n = d[0]
        va = self.vaddr(d)
        pa = self.translate(va, 's')
        v = self.gpr[d[2]]
        if n in ('SWL', 'SWR'):
            k, size, v = va & 3, 4, v & M32
        else:
            k, size = va & 7, 8
        full = (1 << (8 * size)) - 1
        if n in ('SWL', 'SDL'):
            value, bmask = v >> (8 * k), ((1 << (size - k)) - 1) << k
        else:
            value, bmask = (v << (8 * (size - 1 - k))) & full, (1 << (k + 1)) - 1
        self.write_masked(pa & ~(size - 1), size, value, bmask)

    # ── COP0 ──
    def i_mfc0(self, d):
        self.cp0_usable()
        v = self.cp0_read(d[3])
        self.w(d[2], sext32(v) if d[0] == 'MFC0' else v)

    def i_mtc0(self, d):
        self.cp0_usable()
        v = self.gpr[d[2]]
        self.cp0_write(d[3], sext32(v) if d[0] == 'MTC0' else v)

    def i_c0nop(self, d):
        self.cp0_usable()
        if d[0] == 'C0NOP' and d[1] < 16:
            self.gap('cop0-unnamed-rs')

    def i_bc0(self, d):
        """BC0F / BC0T / BC0FL / BC0TL test 0 (r4k.inc 9)"""
        self.cp0_usable()
        rt = d[2]
        if rt >> 2:
            self.gap('bc-rt-high-bits')
        taken = not (rt & 1)                            # CpCond0 = 0: BC0F taken, BC0T not
        self.br = (taken, (self.pc + 4 + (sext16(d[5]) << 2)) & M64, bool(rt & 2))

    def i_tlbr(self, d):
        self.cp0_usable()
        i = self.cp0[C0_INDEX] & 0x3F
        if i >= TLB_ENTRIES:
            self.gap('tlb-index-above-47')
            return
        mask, hi, lo0, lo1 = self.tlb[i]
        self.cp0[C0_PAGEMASK], self.cp0[C0_ENTRYHI] = mask, hi
        self.cp0[C0_ENTRYLO0], self.cp0[C0_ENTRYLO1] = lo0, lo1

    def i_tlbwi(self, d):
        self.cp0_usable()
        i = self.cp0[C0_INDEX] & 0x3F
        if i >= TLB_ENTRIES:
            self.gap('tlb-index-above-47')
            return
        self.tlb_write(i)

    def i_tlbwr(self, d):
        self.cp0_usable()
        self.tlb_write(self.random())

    def i_tlbp(self, d):
        self.cp0_usable()
        hi = self.cp0[C0_ENTRYHI]
        i = self.tlb_lookup(hi & VPN2_R, hi & 0xFF)
        if i < 0:
            if self.cp0[C0_INDEX] & 0x3F:
                self.gap('tlbp-miss-index-bits')
            self.cp0[C0_INDEX] = (self.cp0[C0_INDEX] & 0x3F) | 0x80000000
        else:
            self.cp0[C0_INDEX] = i

    def i_eret(self, d):
        """r4k.inc 5: ErrorEPC and ERL if ERL is set, else EPC and EXL; the LL bit cleared; no
        delay slot"""
        self.cp0_usable()
        st = self.cp0[C0_STATUS]
        if st & SR_ERL:
            self.eret_target = self.cp0[C0_ERROREPC]
            self.cp0[C0_STATUS] = st & ~SR_ERL
        else:
            self.eret_target = self.cp0[C0_EPC]
            self.cp0[C0_STATUS] = st & ~SR_EXL
        self.llbit = 0

    def i_cache(self, d):
        """CACHE op, offset(base) (r4k.inc 7): Index Load Tag and Index Store Tag on the tag
        arrays; every operation translates its address (gap 6), nothing else happens"""
        self.cp0_usable()
        op = d[2]
        which, kind = op & 3, op >> 2
        va = self.vaddr(d)
        try:
            self.translate(va, 'c')
        except Exc as e:
            if e.code == EXC_ADEL:
                self.gap('cache-address-error')
            elif kind <= 2:
                self.gap('cache-index-op-tlb-exception')
            raise
        if kind not in (1, 2) or which not in self.cache:
            return
        if which == 2:
            self.gap('cache-si-on-unified-secondary')   # gap 21
        tags, size, lbit = self.cache[which]
        primary = lbit is not None
        line = (16 << ((self.cp0[C0_CONFIG] >> lbit) & 1)) if primary else self.s_line
        idx = (va % size) // line
        if kind == 1:                                   # Index Load Tag
            t = tags[idx]
            if primary:
                t |= bin(t >> 6).count('1') & 1         # P: even parity of bits 31:6 (GUESS)
            self.cp0[C0_TAGLO] = t
            self.cp0[C0_TAGHI] = 0
            self.cp0[C0_ECC] = 0
        else:                                           # Index Store Tag
            t = self.cp0[C0_TAGLO] & M32
            if primary:
                tags[idx] = t & 0xFFFFFFC0
            else:                                       # the secondary's ECC is computed
                d = ((t >> 13) & 0x7FFFF) | (((t >> 7) & 7) << 19) | (((t >> 10) & 7) << 22)
                e = 0
                for i, m in enumerate(STAG_ECC_MASK):
                    e |= (bin(d & m).count('1') & 1) << i
                tags[idx] = (t & 0xFFFFFF80) | e

    # ── COP2, COP3 (r4k.inc 9: absent coprocessors) ──
    def i_copz(self, d):
        """COP2, COP3, LWC2/3, SWC2/3, LDC2, SDC2: CpU when the CU bit is clear, else nothing"""
        n = OPCODE.get(d[6] >> 26)
        z = {'COP2': 2, 'COP3': 3}.get(n) or COPZ_LS[n]
        if not self.cp0[C0_STATUS] & (1 << (28 + z)):
            raise Exc(EXC_CPU, ce=z)
        if n in ('COP2', 'COP3') and d[1] == 8:
            self.gap('bc2-bc3-usable')                  # gap 8: a no-op, not a branch

    # ── COP1 (r4k.inc 8) ──
    FS_RULE = 1                                         # what FCR31.FS makes of a tiny result (fp_finish)

    def cop1_usable(self):
        if not self.cp0[C0_STATUS] & SR_CU1:
            raise Exc(EXC_CPU, ce=1)

    def fpr_get(self, n, width):
        """FGR / FPR n as 32 or 64 bits under Status.FR"""
        fr = self.cp0[C0_STATUS] & SR_FR
        if width == 32:
            if fr:
                return self.fpr[n] & M32
            return self.fpr[n - 1] >> 32 if n & 1 else self.fpr[n] & M32
        return self.fpr[n if fr else n & ~1]

    def fpr_set(self, n, width, v):
        fr = self.cp0[C0_STATUS] & SR_FR
        if width == 32:
            v &= M32
            if fr:
                self.fpr[n] = (self.fpr[n] & ~M32 & M64) | v      # bits 63:32 kept
            elif n & 1:
                self.fpr[n - 1] = (self.fpr[n - 1] & M32) | (v << 32)
            else:
                self.fpr[n] = (self.fpr[n] & ~M32 & M64) | v
        else:
            self.fpr[n if fr else n & ~1] = v & M64

    def fpe_check_ctc1(self):
        """r4k.inc 8: a CTC1 that leaves a Cause bit set whose Enable is set (or E) takes FPE"""
        f = self.fcr31
        if (f >> 12) & (FX_E | ((f >> 7) & 0x1F)):
            raise Exc(EXC_FPE)

    def i_cop1_move(self, d):
        self.cop1_usable()
        n, rt, fs = d[0], d[2], d[3]
        if n == 'MFC1':
            self.w(rt, sext32(self.fpr_get(fs, 32)))
        elif n == 'DMFC1':
            self.w(rt, self.fpr_get(fs, 64))
        elif n == 'MTC1':
            self.fpr_set(fs, 32, self.gpr[rt])
        elif n == 'DMTC1':
            self.fpr_set(fs, 64, self.gpr[rt])
        elif n == 'CFC1':
            if fs == 0:
                v = self.fcr0
            elif fs == 31:
                v = self.fcr31
            else:
                self.gap('cfc1-fcr1-30')
                v = 0
            self.w(rt, sext32(v))
        else:  # CTC1
            if fs != 31:
                self.gap('ctc1-fcr0-30')
                return
            self.fcr31 = self.gpr[rt] & self.FCR31_WMASK
            self.fpe_check_ctc1()

    def i_bc1(self, d):
        self.cop1_usable()
        rt = d[2]
        if rt >> 2:
            self.gap('bc-rt-high-bits')
        c = (self.fcr31 >> 23) & 1
        self.br = (c == (rt & 1), (self.pc + 4 + (sext16(d[5]) << 2)) & M64, bool(rt & 2))

    def i_cop1_ls(self, d):
        """LWC1 / SWC1 as MTC1 / MFC1, LDC1 / SDC1 as DMTC1 / DMFC1, addressed like LW, SW, LD, SD"""
        self.cop1_usable()
        n, ft = d[0], d[2]
        size = 8 if n in ('LDC1', 'SDC1') else 4
        va = self.vaddr(d)
        load = n[0] == 'L'
        if va & (size - 1):
            raise Exc(EXC_ADEL if load else EXC_ADES, badva=va)
        pa = self.translate(va, 'l' if load else 's')
        if load:
            self.fpr_set(ft, 8 * size, self.read_pa(pa, size))
        else:
            self.store(pa, size, self.fpr_get(ft, 8 * size))

    def i_cop1x(self, d):
        """a COP1 encoding with no operation: E (gap 8)"""
        self.cop1_usable()
        self.gap('cop1-unnamed-rs')
        self.fcr31 = (self.fcr31 & ~FCR31_CAUSE) | (FX_E << 12)
        raise Exc(EXC_FPE)

    def i_fpu(self, d):
        """an FPU operation (r4k.inc 8): Cause rewritten (MOV excepted); a trap (E, or an enabled
        Cause bit) leaves the destination and Flags; else Flags |= Cause and the result is written"""
        self.cop1_usable()
        w = d[6]
        fmt_code, ft, fs, fd, funct = (w >> 21) & 31, (w >> 16) & 31, (w >> 11) & 31, (w >> 6) & 31, w & 63
        dec = fp_decode(fmt_code, funct)
        if dec is None:
            self.fcr31 = (self.fcr31 & ~FCR31_CAUSE) | (FX_E << 12)
            raise Exc(EXC_FPE)
        name, sf, df, cond = dec
        binary = name in FP_BINARY
        if (not binary and ft) or (name == 'C' and fd):
            self.gap('fpu-unused-field')
        f = self.fcr31
        a = self.fpr_get(fs, FMT_WIDTH[sf])
        b = self.fpr_get(ft, FMT_WIDTH[sf]) if binary else 0
        result, cause = fp_operation(name, sf, df, cond, a, b, f & 3, self.FS_RULE * bool(f & FCR31_FS), (f >> 7) & 0x1F)
        if IEEE_GAPS and cause == FX_E and (name in IEEE_OPS and df in 'SD' or
                                            df in 'WL' and fp_unpack(a, sf)[0] == 'den'):
            self.gap('ieee-result')
        if cause is None:                               # MOV: no Cause, no trap
            self.fpr_set(fd, FMT_WIDTH[df], result)
            return
        f = (f & ~FCR31_CAUSE) | (cause << 12)
        self.fcr31 = f
        if cause & FX_E or cause & (f >> 7) & 0x1F:
            raise Exc(EXC_FPE)
        self.fcr31 = f | ((cause & 0x1F) << 2)
        if name == 'C':
            self.fcr31 = (self.fcr31 & ~FCR31_C) | (result << 23)
        else:
            self.fpr_set(fd, FMT_WIDTH[df], result)


LEGAL_MASKS = frozenset((0x0000000, 0x0006000, 0x001E000, 0x007E000, 0x01FE000, 0x07FE000, 0x1FFE000))

HANDLERS = {}
for _n in ('ADD ADDU SUB SUBU AND OR XOR NOR SLT SLTU DADD DADDU DSUB DSUBU').split():
    HANDLERS[_n] = R4000.i_alu3
for _n in ('ADDI ADDIU SLTI SLTIU ANDI ORI XORI LUI DADDI DADDIU').split():
    HANDLERS[_n] = R4000.i_alui
for _n in ('SLL SRL SRA SLLV SRLV SRAV DSLL DSRL DSRA DSLL32 DSRL32 DSRA32 DSLLV DSRLV DSRAV').split():
    HANDLERS[_n] = R4000.i_shift
for _n in ('MULT MULTU DIV DIVU DMULT DMULTU DDIV DDIVU').split():
    HANDLERS[_n] = R4000.i_muldiv
for _n in ('MFHI MFLO MTHI MTLO').split():
    HANDLERS[_n] = R4000.i_hilo
for _n in ('BEQ BNE BLEZ BGTZ BEQL BNEL BLEZL BGTZL BLTZ BGEZ BLTZL BGEZL BLTZAL BGEZAL '
           'BLTZALL BGEZALL').split():
    HANDLERS[_n] = R4000.i_branch
for _n in ('J JAL JR JALR').split():
    HANDLERS[_n] = R4000.i_jump
for _n in ('TGE TGEU TLT TLTU TEQ TNE TGEI TGEIU TLTI TLTIU TEQI TNEI').split():
    HANDLERS[_n] = R4000.i_trap
for _n in ('LB LBU LH LHU LW LWU LD LL LLD').split():
    HANDLERS[_n] = R4000.i_load
for _n in ('LWL LWR LDL LDR').split():
    HANDLERS[_n] = R4000.i_load_lr
for _n in ('SB SH SW SD SC SCD').split():
    HANDLERS[_n] = R4000.i_store
for _n in ('SWL SWR SDL SDR').split():
    HANDLERS[_n] = R4000.i_store_lr
for _n in ('MFC1 DMFC1 CFC1 MTC1 DMTC1 CTC1').split():
    HANDLERS[_n] = R4000.i_cop1_move
for _n in ('LWC1 SWC1 LDC1 SDC1').split():
    HANDLERS[_n] = R4000.i_cop1_ls
HANDLERS.update(SYSCALL=R4000.i_syscall, BREAK=R4000.i_break, SYNC=R4000.i_nop, RI=R4000.i_ri,
                MFC0=R4000.i_mfc0, DMFC0=R4000.i_mfc0, MTC0=R4000.i_mtc0, DMTC0=R4000.i_mtc0,
                BC0=R4000.i_bc0, TLBR=R4000.i_tlbr, TLBWI=R4000.i_tlbwi, TLBWR=R4000.i_tlbwr,
                TLBP=R4000.i_tlbp, ERET=R4000.i_eret, C0NOP=R4000.i_c0nop, CACHE=R4000.i_cache,
                COPZ=R4000.i_copz, BC1=R4000.i_bc1, FPU=R4000.i_fpu, COP1X=R4000.i_cop1x)
R4000.HANDLERS = HANDLERS


# ════════════════════════════════════════════════════════════════════════════════════════════════
#  Running images, checking them
# ════════════════════════════════════════════════════════════════════════════════════════════════
class Result:
    """The end of a run: the machine and the CPU as they are, and what the image checks."""

    def __init__(self, img, m, cpu):
        self.img, self.m, self.cpu = img, m, cpu
        self.halted, self.halt_code = m.halted, m.halt_code
        self.now, self.instret, self.gaps = cpu.now, cpu.instret, cpu.gaps

    def cp0_value(self, r):
        """CP0 register r as an image's exp_cp0 holds it: the 64-bit value DMFC0 would read"""
        return self.cpu.cp0_read(r)

    def ram_words(self, pa, nbytes):
        """guest words at pa, as the image stores them (host-native u32 values)"""
        g = self.m.ram[pa:pa + nbytes]
        return [int.from_bytes(g[i:i + 4], 'big') for i in range(0, len(g), 4)]


def load_image(path_or_bytes):
    if isinstance(path_or_bytes, (bytes, bytearray)):
        return Image(path_or_bytes)
    if isinstance(path_or_bytes, Image):
        return path_or_bytes
    with open(path_or_bytes, 'rb') as f:
        return Image(f.read())


def cpu_model(img):
    """the model of an image's CPU, by its PRId: 0x09xx is an R10000 (test/r10k/refmodel10.py)"""
    if img.prid >> 8 & 0xFF == 9:
        sys.path.append(os.path.join(os.path.dirname(os.path.abspath(__file__)), '..', 'r10k'))
        sys.modules.setdefault('refmodel4', sys.modules[__name__])      # (run as a script: this one)
        import refmodel10
        return refmodel10.R10000
    return R4000


def run_image(path_or_bytes, out=None):
    """Run an image (a path, its bytes or an Image) on the model -> Result"""
    img = load_image(path_or_bytes)
    m = Machine(img, out)
    cpu = cpu_model(img)(m, img)
    cpu.run(img.max_cycles)
    return Result(img, m, cpu)


def compare(img, res):
    """-> mismatch strings (empty: the image passes)"""
    errs = []
    cpu = res.cpu
    if not res.halted:
        errs.append('did not halt (now=%d pc=%016x)' % (res.now, cpu.pc))
    if res.halt_code != img.exp_halt:
        errs.append('halt code %08x expected %08x' % (res.halt_code, img.exp_halt))
    for i in range(1, 32):
        if img.exp_reg_mask >> i & 1 and cpu.gpr[i] != img.exp_regs[i]:
            errs.append('r%d %016x expected %016x' % (i, cpu.gpr[i], img.exp_regs[i]))
    if img.exp_reg_mask >> EXP_HI & 1 and cpu.hi != img.exp_hi:
        errs.append('hi %016x expected %016x' % (cpu.hi, img.exp_hi))
    if img.exp_reg_mask >> EXP_LO & 1 and cpu.lo != img.exp_lo:
        errs.append('lo %016x expected %016x' % (cpu.lo, img.exp_lo))
    if img.exp_reg_mask >> EXP_FCR31 & 1 and cpu.fcr31 != img.exp_fcr31:
        errs.append('fcr31 %08x expected %08x' % (cpu.fcr31, img.exp_fcr31))
    for i in range(32):
        if img.exp_fpr_mask >> i & 1 and cpu.fpr[i] != img.exp_fpr[i]:
            errs.append('fpr%d %016x expected %016x' % (i, cpu.fpr[i], img.exp_fpr[i]))
    for i in range(32):
        if img.exp_cp0_mask >> i & 1:
            v = res.cp0_value(i)
            if v != img.exp_cp0[i]:
                errs.append('cp0.%d (%s) %016x expected %016x' % (i, C0_NAMES.get(i, '?'), v, img.exp_cp0[i]))
    for pa, data in img.memchecks():
        want = struct.unpack('<%dI' % (len(data) // 4), data)
        got = res.ram_words(pa, len(data))
        for i, (g, x) in enumerate(zip(got, want)):
            if g != x:
                errs.append('mem %09x %08x expected %08x' % (pa + 4 * i, g, x))
                break
    if img.exp_instret and res.instret != img.exp_instret:
        errs.append('instret %d expected %d' % (res.instret, img.exp_instret))
    return errs


# ── the trace ────────────────────────────────────────────────────────────────────────────────
GPR_NAMES = ('zero at v0 v1 a0 a1 a2 a3 t0 t1 t2 t3 t4 t5 t6 t7 s0 s1 s2 s3 s4 s5 s6 s7 '
             't8 t9 k0 k1 gp sp s8 ra').split()


def mnemonic(w, dec=decode):
    """a word's decoded name and fields, for the trace (not a disassembler: the fields raw)"""
    n, rs, rt, rd, sa, imm, _ = dec(w)
    if n == 'FPU':
        dec = fp_decode(rs, w & 63)
        if dec is None:
            return 'FPU(reserved) fmt=%d funct=%d' % (rs, w & 63)
        name, sf, df, cond = dec
        nm = ('C.%d.%s' % (cond, sf)) if name == 'C' else ('%s.%s.%s' % (name, df, sf) if name in
                                                           ('CVT', 'ROUND', 'TRUNC', 'CEIL', 'FLOOR') else '%s.%s' % (name, sf))
        return '%s fd=f%d fs=f%d ft=f%d' % (nm, (w >> 6) & 31, rd, rt)
    return '%s rs=%s rt=%s rd=%s sa=%d imm=%04x' % (n, GPR_NAMES[rs], GPR_NAMES[rt], GPR_NAMES[rd], sa, imm)


def trace_main(path, limit):
    img = load_image(path)
    m = Machine(img, sys.stdout)
    cpu = cpu_model(img)(m, img)
    state = {'n': 0}

    def snap(c):
        return (list(c.gpr), c.hi, c.lo, list(c.fpr), c.fcr31, [c.cp0_read(r) for r in range(32)])

    def tr(c):
        if state['n'] >= limit:
            c.m.stop = True                             # (ends the run; not a halt)
            return
        state['n'] += 1
        before = snap(c)
        pc, now, ds = c.pc, c.now, c.in_ds
        saved = (list(c.gaps), c.cp0[C0_STATUS])
        try:                                            # a peek at the word for the listing
            pa = c.translate(pc, 'f') if not pc & 3 else None
            word = c.read_pa(pa, 4, EXC_IBE) if pa is not None else None
        except Exc:
            word = None
        c.gaps[:] = saved[0]
        c.cp0[C0_STATUS] = saved[1]                     # (the peek may have set TS: undone)
        c.step()
        after = snap(c)
        ch = []
        for i in range(1, 32):
            if before[0][i] != after[0][i]:
                ch.append('%s=%x' % (GPR_NAMES[i], after[0][i]))
        if before[1] != after[1]:
            ch.append('hi=%x' % after[1])
        if before[2] != after[2]:
            ch.append('lo=%x' % after[2])
        for i in range(32):
            if before[3][i] != after[3][i]:
                ch.append('f%d=%x' % (i, after[3][i]))
        if before[4] != after[4]:
            ch.append('fcr31=%x' % after[4])
        for r in range(32):
            if r not in (C0_RANDOM, C0_COUNT) and before[5][r] != after[5][r]:
                ch.append('%s=%x' % (C0_NAMES.get(r, 'c0.%d' % r), after[5][r]))
        ins = ('%08x %s' % (word, mnemonic(word, c.decode))) if word is not None else '(fetch exception)'
        print('%8d %016x%s %s   %s' % (now, pc, '*' if ds else ' ', ins, ' '.join(ch)))
        if c.nexc != state.get('nexc', 0):
            print('         -> %s exception' % EXC_NAMES.get((c.cp0[C0_CAUSE] >> 2) & 31, '?'))
        state['nexc'] = c.nexc

    check = cpu.check

    def traced_check():
        n = cpu.nexc
        check()
        if cpu.nexc != n:
            print('         -- interrupt taken before %016x (Cause %08x)' % (cpu.cp0[C0_EPC], cpu.cause()))
            state['nexc'] = cpu.nexc
    cpu.check = traced_check
    cpu.run(img.max_cycles, tr)
    res = Result(img, m, cpu)
    print('halted=%s code=%08x now=%d instret=%d exceptions=%d' % (res.halted, res.halt_code, res.now,
                                                                  res.instret, cpu.nexc))
    for g in res.gaps:
        print('    gap hit at %s: %s' % ('%016x' % g[0] if g[0] is not None else '-', g[1]))
    return 0


def main(argv):
    if len(argv) >= 2 and argv[0] == 'check':
        bad = 0
        for path in argv[1:]:
            try:
                img = load_image(path)
                res = run_image(img)
                errs = compare(img, res)
            except Exception as ex:                     # a broken image fails, the rest still run
                img, errs = None, ['model error: %r' % (ex,)]
                res = None
            name = img.name if img else path
            if errs:
                print('FAIL %s  (%s)' % (name, path))
                for e in errs[:8]:
                    print('    ' + e)
                bad += 1
            else:
                print('PASS %s  now=%d instret=%d' % (name, res.now, res.instret))
        print('%d of %d failed' % (bad, len(argv) - 1))
        return 1 if bad else 0
    if len(argv) >= 2 and argv[0] == 'trace':
        return trace_main(argv[1], int(argv[2]) if len(argv) > 2 else 200)
    print(__doc__.split('Spec gaps')[0])
    return 2


if __name__ == '__main__':
    sys.exit(main(sys.argv[1:]))
