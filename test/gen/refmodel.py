"""
refmodel.py - the Python reference model of the R3000 timing model specified in r3k/r3k.inc.

This is a second, independent implementation of the same specification as the NASM model
(r3k/r3k.asm), written for obviousness rather than speed.  It is the oracle for the random tests
(fuzz.py computes every expectation with it) and a cross-check for the hand-computed
expectations of the directed tests:

    python refmodel.py check [--pstore inval|rmw] build/tests/*.r3kt
                                                    run every image, compare with its expectations
                                                    (as the given partial store build: images
                                                    for the other one are skipped)
    python refmodel.py trace image.r3kt [N]         print a per-cycle pipeline trace (first N cycles)

Where the NASM model takes shortcuts that are *equivalent* to the specification (the fetch
window instead of a micro-TLB lookup on every fetch, the fake I-cache entries for bubbles,
timestamps), this model does the literal thing.  If the two disagree, one of them is wrong.
"""

import struct
import sys
from fractions import Fraction

M32 = 0xFFFFFFFF
PAGE = 0xFFFFF000

# ── image format (test/image.inc) ──────────────────────────────────────────────────────────────
HDR = 1024
IMG_FIELDS = dict(ram_size=64, icache_size=68, dcache_size=72, irefill=76, drefill=80, rd_lat=84,
                  rd_word=88, wr_lat=92, mult_cycles=96, div_cycles=100, max_cycles=104, init_pc=108,
                  init_status=112, init_pins=116, nseg=120, seg_off=124, exp_flags=264,
                  exp_reg_mask=268, exp_hi=400, exp_lo=404, exp_cycles=408, exp_instret=412,
                  exp_cop0_mask=416, exp_halt=484, nmem=488, mem_off=492, prid=496, flags=500, fcr0=504, fpint=508,
                  init_fcr31=640, exp_fgr_mask=644, exp_fcr31=776)
EXP_REGS, EXP_HILO, EXP_CYCLES, EXP_INSTRET, EXP_COP0, EXP_HALT, EXP_FGR, EXP_FCR31 = 1, 2, 4, 8, 16, 32, 64, 128
HALT_PA, PUTC_PA, PROM_PA, PROM_SIZE = 0x1F000000, 0x1F000004, 0x1FC00000, 0x80000
CLOCK_PA, LATCH_PA = 0x1F000008, 0x1F00000C     # the test clock (sys/testbus.asm, t_calib)


def u32(x):
    return x & M32


def s32(x):
    x &= M32
    return x - (1 << 32) if x & 0x80000000 else x


class Image:
    def __init__(self, data):
        self.data = bytearray(data)
        if self.data[0:4] != b'R3KT':
            raise ValueError('not an R3KT image')

    def __getattr__(self, name):
        if name in IMG_FIELDS:
            return struct.unpack_from('<I', self.data, IMG_FIELDS[name])[0]
        raise AttributeError(name)

    def set(self, name, value):
        struct.pack_into('<I', self.data, IMG_FIELDS[name], value & M32)

    @property
    def name(self):
        return self.data[8:64].split(b'\0')[0].decode()

    def init_regs(self):
        return list(struct.unpack_from('<32I', self.data, 128))

    def init_hilo(self):
        return struct.unpack_from('<2I', self.data, 256)

    def exp_regs(self):
        return list(struct.unpack_from('<32I', self.data, 272))

    def exp_cop0(self):
        return list(struct.unpack_from('<16I', self.data, 420))

    def init_fgr(self):
        return list(struct.unpack_from('<32I', self.data, 512))

    def exp_fgr(self):
        return list(struct.unpack_from('<32I', self.data, 648))

    def segments(self):
        out = []
        for i in range(self.nseg):
            pa, size, off = struct.unpack_from('<3I', self.data, self.seg_off + 12 * i)
            out.append((pa, bytes(self.data[off:off + size])))
        return out

    def memchecks(self):
        out = []
        for i in range(self.nmem):
            pa, size, off = struct.unpack_from('<3I', self.data, self.mem_off + 12 * i)
            out.append((pa, bytes(self.data[off:off + size])))
        return out


# ── decoder (r3k.inc sections 7, 9) ────────────────────────────────────────────────────────────
OPS = """BUBBLE EXC_FETCH RI SLL SRL SRA SLLV SRLV SRAV JR JALR SYSCALL BREAK MFHI MTHI MFLO MTLO
MULT MULTU DIV DIVU ADD ADDU SUB SUBU AND OR XOR NOR SLT SLTU BLTZ BGEZ BLTZAL BGEZAL J JAL BEQ BNE
BLEZ BGTZ ADDI ADDIU SLTI SLTIU ANDI ORI XORI LUI LB LH LWL LW LBU LHU LWR SB SH SWL SW SWR MFC0
MTC0 CFC0 CTC0 BC0F BC0T TLBR TLBWI TLBWR TLBP RFE COP0 MFC1 MTC1 BC1F BC1T FPU MFC2 MTC2 BC2F
BC2T COP2 MFC3 MTC3 BC3F BC3T COP3 LWC1 LWC2 LWC3 SWC1 SWC2 SWC3 CFC1 CTC1""".split()
OP = {name: i for i, name in enumerate(OPS)}
SINK = 32


def sext16(x):
    x &= 0xFFFF
    return u32(x - 0x10000 if x & 0x8000 else x)


def decode(w):
    """word -> (op, rs, rt, dst, imm), following r3k_decode.asm's tables."""
    opc, rs, rt, rd, sa, fn = w >> 26, (w >> 21) & 31, (w >> 16) & 31, (w >> 11) & 31, (w >> 6) & 31, w & 63
    imm = w & 0xFFFF
    D = lambda r: r if r else SINK
    if opc == 0:
        spec = {0: 'SLL', 2: 'SRL', 3: 'SRA', 4: 'SLLV', 6: 'SRLV', 7: 'SRAV', 8: 'JR', 9: 'JALR',
                12: 'SYSCALL', 13: 'BREAK', 16: 'MFHI', 17: 'MTHI', 18: 'MFLO', 19: 'MTLO',
                24: 'MULT', 25: 'MULTU', 26: 'DIV', 27: 'DIVU', 32: 'ADD', 33: 'ADDU', 34: 'SUB',
                35: 'SUBU', 36: 'AND', 37: 'OR', 38: 'XOR', 39: 'NOR', 42: 'SLT', 43: 'SLTU'}
        n = spec.get(fn, 'RI')
        if n in ('SLL', 'SRL', 'SRA'):
            return OP[n], 0, rt, D(rd), sa
        if n in ('SLLV', 'SRLV', 'SRAV', 'ADD', 'ADDU', 'SUB', 'SUBU', 'AND', 'OR', 'XOR', 'NOR', 'SLT', 'SLTU'):
            return OP[n], rs, rt, D(rd), 0
        if n in ('JR', 'MTHI', 'MTLO'):
            return OP[n], rs, 0, SINK, 0
        if n == 'JALR':
            return OP[n], rs, 0, D(rd), 0
        if n in ('MFHI', 'MFLO'):
            return OP[n], 0, 0, D(rd), 0
        if n in ('MULT', 'MULTU', 'DIV', 'DIVU'):
            return OP[n], rs, rt, SINK, 0
        return OP[n], 0, 0, SINK, 0
    if opc == 1:
        n = ['BLTZ', 'BGEZ', 'BLTZAL', 'BGEZAL'][(rt & 1) | ((rt >> 3) & 2)]
        return OP[n], rs, 0, (31 if n.endswith('AL') else SINK), u32(sext16(imm) << 2)
    if opc in (2, 3):
        return OP['J' if opc == 2 else 'JAL'], 0, 0, (31 if opc == 3 else SINK), (w & 0x03FFFFFF) << 2
    if opc in (4, 5):
        return OP['BEQ' if opc == 4 else 'BNE'], rs, rt, SINK, u32(sext16(imm) << 2)
    if opc in (6, 7):
        return OP['BLEZ' if opc == 6 else 'BGTZ'], rs, 0, SINK, u32(sext16(imm) << 2)
    if 8 <= opc <= 15:
        n = ['ADDI', 'ADDIU', 'SLTI', 'SLTIU', 'ANDI', 'ORI', 'XORI', 'LUI'][opc - 8]
        if n == 'LUI':
            return OP[n], 0, 0, D(rt), imm << 16
        if n in ('ANDI', 'ORI', 'XORI'):
            return OP[n], rs, 0, D(rt), imm
        return OP[n], rs, 0, D(rt), sext16(imm)
    if opc == 17:                                       # COP1: the R3010
        if rs == 0: return OP['MFC1'], 0, 0, D(rt), rd
        if rs == 2: return OP['CFC1'], 0, 0, D(rt), rd
        if rs == 4: return OP['MTC1'], 0, rt, SINK, rd
        if rs == 6: return OP['CTC1'], 0, rt, SINK, rd
        if rs == 8: return OP['BC1T' if rt & 1 else 'BC1F'], 0, 0, SINK, u32(sext16(imm) << 2)
        return OP['FPU'], 0, 0, SINK, decode_fpu(w)
    if 16 <= opc <= 19:
        z = opc - 16
        if rs & 16:
            if z == 0:
                n = {1: 'TLBR', 2: 'TLBWI', 6: 'TLBWR', 8: 'TLBP', 16: 'RFE'}.get(fn, 'COP0')
            else:
                n = 'COP%d' % z
            return OP[n], 0, 0, SINK, 0
        if z == 0:
            if rs == 0: return OP['MFC0'], 0, 0, D(rt), rd
            if rs == 2: return OP['CFC0'], 0, 0, D(rt), rd
            if rs == 4: return OP['MTC0'], 0, rt, SINK, rd
            if rs == 6: return OP['CTC0'], 0, 0, SINK, 0
            if rs == 8: return OP['BC0T' if rt & 1 else 'BC0F'], 0, 0, SINK, u32(sext16(imm) << 2)
            return OP['COP0'], 0, 0, SINK, 0
        if rs in (0, 2): return OP['MFC%d' % z], 0, 0, D(rt), rd
        if rs in (4, 6): return OP['MTC%d' % z], 0, rt, SINK, rd
        if rs == 8: return OP[('BC%dT' if rt & 1 else 'BC%dF') % z], 0, 0, SINK, u32(sext16(imm) << 2)
        return OP['COP%d' % z], 0, 0, SINK, 0
    loads = {32: 'LB', 33: 'LH', 34: 'LWL', 35: 'LW', 36: 'LBU', 37: 'LHU', 38: 'LWR'}
    if opc in loads:
        return OP[loads[opc]], rs, 0, D(rt), sext16(imm)
    stores = {40: 'SB', 41: 'SH', 42: 'SWL', 43: 'SW', 46: 'SWR', 49: 'LWC1', 50: 'LWC2', 51: 'LWC3',
              57: 'SWC1', 58: 'SWC2', 59: 'SWC3'}
    if opc in stores:
        return OP[stores[opc]], rs, rt, SINK, sext16(imm)
    return OP['RI'], 0, 0, SINK, 0


# ── the R3010 (r3k.inc section 13) ─────────────────────────────────────────────────────────────
#
# Arithmetic on exact rationals, rounded here: an implementation independent of the host FPU
# the NASM model uses.  Exceptions as a 6-bit set, the FCR31 Cause order.
FX_E, FX_V, FX_Z, FX_O, FX_U, FX_I = 0x20, 0x10, 0x08, 0x04, 0x02, 0x01
FCR31_CAUSE, FCR31_C, FCR31_WMASK = 0x3F000, 0x800000, 0x0083FFFF
FPF = {'S': (8, 23), 'D': (11, 52)}                    # exponent bits, fraction bits
QNAN = {'S': 0x7FBFFFFF, 'D': 0x7FF7FFFFFFFFFFFF}      # the R3010's default quiet NaNs
FP_LAT = {('ADD', 'S'): 2, ('ADD', 'D'): 2, ('SUB', 'S'): 2, ('SUB', 'D'): 2,
          ('MUL', 'S'): 4, ('MUL', 'D'): 5, ('DIV', 'S'): 12, ('DIV', 'D'): 19,
          ('ABS', 'S'): 1, ('ABS', 'D'): 1, ('MOV', 'S'): 1, ('MOV', 'D'): 1,
          ('NEG', 'S'): 1, ('NEG', 'D'): 1, ('C', 'S'): 2, ('C', 'D'): 2,
          ('CVT', 'S', 'D'): 2, ('CVT', 'S', 'W'): 3, ('CVT', 'D', 'S'): 1, ('CVT', 'D', 'W'): 3,
          ('CVT', 'W', 'S'): 3, ('CVT', 'W', 'D'): 3}
FP_UNIT = {'MUL': 1, 'DIV': 2}                          # everything else: the add unit (0)


def fp_class(bits, f):
    """-> ('nan', signalling) | (kind, sign, value) with kind inf / zero / den / num"""
    E, F = FPF[f]
    sign = (bits >> (E + F)) & 1
    exp = (bits >> F) & ((1 << E) - 1)
    frac = bits & ((1 << F) - 1)
    bias = (1 << (E - 1)) - 1
    if exp == (1 << E) - 1:
        if frac:
            return ('nan', bool(frac >> (F - 1)))      # MIPS-I: fraction MSB set = signalling
        return ('inf', sign, None)
    if exp == 0:
        if frac == 0:
            return ('zero', sign, Fraction(0))
        v = Fraction(frac) * Fraction(2) ** (1 - bias - F)
        return ('den', sign, -v if sign else v)
    v = Fraction((1 << F) | frac) * Fraction(2) ** (exp - bias - F)
    return ('num', sign, -v if sign else v)


def fp_inf(neg, f):
    E, F = FPF[f]
    return (int(neg) << (E + F)) | (((1 << E) - 1) << F)


def fp_zero(neg, f):
    E, F = FPF[f]
    return int(neg) << (E + F)


def round_mag(q, rm, neg):
    """positive rational -> integer, rounded by FCR31.RM (0 nearest even, 1 zero, 2 +inf, 3 -inf)"""
    n = q.numerator // q.denominator
    rem = q - n
    if rem:
        if rm == 0:
            if rem > Fraction(1, 2) or (rem == Fraction(1, 2) and n & 1):
                n += 1
        elif (rm == 2 and not neg) or (rm == 3 and neg):
            n += 1
    return n


def fp_round(v, f, rm):
    """non-zero rational -> (bits, exceptions).  Tininess is judged after rounding to the
    format's precision with an unbounded exponent; a tiny result is E (software's job)."""
    E, F = FPF[f]
    bias = (1 << (E - 1)) - 1
    neg = v < 0
    a = -v if neg else v
    e = a.numerator.bit_length() - a.denominator.bit_length()
    if Fraction(2) ** e > a:
        e -= 1                                          # e = floor(log2 a)
    q = a / Fraction(2) ** (e - F)                      # in [2^F, 2^(F+1))
    n = round_mag(q, rm, neg)
    inexact = n != q
    if n == 1 << (F + 1):
        n >>= 1
        e += 1
    if e < 1 - bias:
        return 0, FX_E
    if e > bias:
        if rm == 0 or (rm == 2 and not neg) or (rm == 3 and neg):
            return fp_inf(neg, f), FX_O | FX_I
        return (int(neg) << (E + F)) | (((1 << E) - 2) << F) | ((1 << F) - 1), FX_O | FX_I
    return (int(neg) << (E + F)) | ((e + bias) << F) | (n - (1 << F)), FX_I if inexact else 0


def fp_operate(name, sf, df, cond, a, b, rm):
    """one R3010 operation on raw operand bits -> (result bits, exceptions)"""
    if name in ('ABS', 'MOV', 'NEG'):                    # sign bit operations
        E, F = FPF[sf]
        sb = 1 << (E + F)
        return {'ABS': a & ~sb, 'MOV': a, 'NEG': a ^ sb}[name], 0
    if name == 'CVT' and sf == 'W':
        i = s32(a)
        if i == 0:
            return 0, 0
        return fp_round(Fraction(i), df, rm)
    ca = fp_class(a, sf)
    cb = fp_class(b, sf) if name in ('ADD', 'SUB', 'MUL', 'DIV', 'C') else None
    ops = [c for c in (ca, cb) if c is not None]
    if name == 'C':
        unordered = any(c[0] == 'nan' for c in ops)
        v = any(c[0] == 'nan' and c[1] for c in ops) or (unordered and cond & 8)
        if unordered:
            r = cond & 1
        else:
            def val(c):
                return c[2] if c[0] != 'inf' else (Fraction(-1) if c[1] else Fraction(1)) * 10 ** 400
            x, y = val(ca), val(cb)
            r = int(bool((cond & 2 and x == y) or (cond & 4 and x < y)))
        return r, FX_V if v else 0
    if name == 'CVT' and df == 'W':
        if any(c[0] in ('nan', 'den', 'inf') for c in ops):
            return 0, FX_E
        if ca[0] == 'zero':
            return 0, 0
        v = ca[2]
        n = round_mag(abs(v), rm, v < 0)
        if v < 0:
            n = -n
        if not -(1 << 31) <= n < (1 << 31):
            return 0, FX_E
        return u32(n), FX_I if n != v else 0
    rf = df if name == 'CVT' else sf                     # the result's format
    if any(c[0] == 'nan' for c in ops):
        return QNAN[rf], FX_V if any(c[0] == 'nan' and c[1] for c in ops) else 0
    if any(c[0] == 'den' for c in ops):
        return 0, FX_E
    if name == 'CVT':
        if ca[0] == 'inf':
            return fp_inf(ca[1], rf), 0
        if ca[0] == 'zero':
            return fp_zero(ca[1], rf), 0
        return fp_round(ca[2], rf, rm)
    ka, sa, va = ca
    kb, sb, vb = cb
    if name == 'SUB':
        sb ^= 1
        vb = -vb if vb is not None else None
        name = 'ADD'
    if name == 'ADD':
        if ka == 'inf' or kb == 'inf':
            if ka == 'inf' and kb == 'inf' and sa != sb:
                return QNAN[rf], FX_V
            return fp_inf(sa if ka == 'inf' else sb, rf), 0
        v = va + vb
        if v == 0:
            if ka == 'zero' and kb == 'zero' and sa == sb:
                return fp_zero(sa, rf), 0
            return fp_zero(rm == 3, rf), 0
        return fp_round(v, rf, rm)
    s = sa ^ sb
    if name == 'MUL':
        if (ka == 'inf' and kb == 'zero') or (ka == 'zero' and kb == 'inf'):
            return QNAN[rf], FX_V
        if ka == 'inf' or kb == 'inf':
            return fp_inf(s, rf), 0
        if ka == 'zero' or kb == 'zero':
            return fp_zero(s, rf), 0
        return fp_round(va * vb, rf, rm)
    # DIV
    if (ka == 'zero' and kb == 'zero') or (ka == 'inf' and kb == 'inf'):
        return QNAN[rf], FX_V
    if ka == 'inf':
        return fp_inf(s, rf), 0
    if kb == 'inf':
        return fp_zero(s, rf), 0
    if kb == 'zero':
        return fp_inf(s, rf), FX_Z
    if ka == 'zero':
        return fp_zero(s, rf), 0
    return fp_round(va / vb, rf, rm)


def decode_fpu(w):
    """an R3010 operation word -> (name, source fmt, result fmt, cond, fd, fs, ft); name None =
    unimplemented.  Registers raw (the even-register rule is applied at execution)."""
    fmt = {16: 'S', 17: 'D', 20: 'W'}.get((w >> 21) & 31)
    fn = w & 63
    fd, fs, ft = (w >> 6) & 31, (w >> 11) & 31, (w >> 16) & 31
    name = df = None
    if fmt in ('S', 'D'):
        if fn < 4:
            name, df = ('ADD', 'SUB', 'MUL', 'DIV')[fn], fmt
        elif 5 <= fn <= 7:
            name, df = ('ABS', 'MOV', 'NEG')[fn - 5], fmt
        elif fn >= 48:
            name, df = 'C', None
    if fn in (32, 33, 36) and fmt is not None:
        to = {32: 'S', 33: 'D', 36: 'W'}[fn]
        if to != fmt and not (to == 'W' and fmt == 'W'):
            name, df = 'CVT', to
    if name is None:
        fmt = None
    return (name, fmt, df, fn & 15, fd, fs, ft)


# ── COP0 constants (r3k.inc section 8) ─────────────────────────────────────────────────────────
INDEX, RANDOM, ENTRYLO, CONTEXT, BADVADDR, ENTRYHI, STATUS, CAUSE, EPC, PRID = 0, 1, 2, 4, 8, 10, 12, 13, 14, 15
ST_IEC, ST_KUC, ST_ISC, ST_SWC, ST_CM, ST_TS, ST_BEV = 1, 2, 1 << 16, 1 << 17, 1 << 19, 1 << 21, 1 << 22
ST_PZ, ST_PE = 1 << 18, 1 << 20
TAG_PBAD = 0x10       # added to the tag of an entry whose word was written with bad parity
STATUS_WMASK = 0xF27FFF3F
EXC = dict(INT=0, MOD=1, TLBL=2, TLBS=3, ADEL=4, ADES=5, IBE=6, DBE=7, SYS=8, BP=9, RI=10, CPU=11, OV=12)
LOADS = ('LB', 'LBU', 'LH', 'LHU', 'LW', 'LWL', 'LWR')
STORES = ('SB', 'SH', 'SW', 'SWL', 'SWR')
# The coprocessor each COPz operation needs usable (Status.CU; CP0 is also usable in kernel mode).
COPZ = {n: 0 for n in ('MFC0', 'MTC0', 'CFC0', 'CTC0', 'BC0F', 'BC0T', 'TLBR', 'TLBWI', 'TLBWR',
                       'TLBP', 'RFE', 'COP0')}
COPZ.update({n: 1 for n in ('MFC1', 'MTC1', 'CFC1', 'CTC1', 'BC1F', 'BC1T', 'FPU', 'LWC1', 'SWC1')})
for _z in (2, 3):
    COPZ.update({n % _z: _z for n in ('MFC%d', 'MTC%d', 'BC%dF', 'BC%dT', 'COP%d', 'LWC%d', 'SWC%d')})


class BusError(Exception):
    pass


class Machine:
    """The test machine (sys/testbus.asm) plus one R3000."""

    def __init__(self, img, out=None):
        self.img = img
        self.out = out
        self.ram = [0] * (img.ram_size // 4)
        self.prom = [0] * (PROM_SIZE // 4)
        for pa, data in img.segments():
            words = struct.unpack('<%dI' % (len(data) // 4), data)
            if pa >= PROM_PA:
                self.prom[(pa - PROM_PA) // 4:(pa - PROM_PA) // 4 + len(words)] = words
            else:
                self.ram[pa // 4:pa // 4 + len(words)] = words
        self.halted = False
        self.halt_code = 0
        self.halt_cycle = 0
        self.clk_start = self.clk_latch = 0     # the test clock (t_calib)
        self.stop = False

    # bus callbacks; RAM is accessed directly by the CPU like the NASM model does
    def bus_read(self, pa, n):
        out = []
        for i in range(n):
            a = pa + 4 * i
            if a < len(self.ram) * 4:
                out.append(self.ram[a // 4])
            elif PROM_PA <= a < PROM_PA + PROM_SIZE:
                out.append(self.prom[(a - PROM_PA) // 4])
            elif a == CLOCK_PA:
                out.append((self.clk_latch - self.clk_start) & 0xFFFFFFFF)
            else:
                raise BusError()
        return out

    def bus_write(self, pa, data, be, cycle):
        if pa == HALT_PA:
            self.halted, self.halt_code, self.halt_cycle, self.stop = True, data, cycle, True
        elif pa == CLOCK_PA:
            self.clk_start = cycle
        elif pa == LATCH_PA:
            self.clk_latch = cycle
        elif pa == PUTC_PA and self.out:
            self.out.write(chr(data & 0xFF))


class R3000:
    def __init__(self, m):
        img = m.img
        self.m = m
        self.icache_words = img.icache_size // 4
        self.dcache_words = img.dcache_size // 4
        self.itag = [0] * self.icache_words
        self.idata = [0] * self.icache_words
        self.ipre = [None] * self.icache_words
        self.dtag = [0] * self.dcache_words
        self.ddata = [0] * self.dcache_words
        self.irefill, self.drefill = img.irefill, img.drefill
        self.rd_lat, self.rd_word, self.wr_lat = img.rd_lat, img.rd_word, img.wr_lat
        self.mult_cycles, self.div_cycles = img.mult_cycles, img.div_cycles
        # reset
        self.now = 0
        self.random_epoch = 0
        self.regs = [0] * 33
        self.hi = self.lo = 0
        self.md_ready = 0
        self.cop0 = [0] * 16
        self.cop0[STATUS] = 0x00400000
        self.cop0[PRID] = img.prid
        self.pins = 0
        self.cpcond = 0
        # TLB as r3k_clear_tlb leaves it
        self.tlb_hi = [0x80000000 | (i << 12) for i in range(64)]
        self.tlb_lo = [0x100] * 64
        self.utlb = [None, None]          # (hi, lo) copies of TLB entries
        self.utlb_mru = 0
        self.wbuf_done = [0, 0, 0, 0]
        self.wbuf_head = 0
        self.wbuf_last = 0
        # pipeline
        self.L_rd = None                  # None | ('fexc', pc, code) | ('fetch', pc, pa, cached, swapped)
        self.rd_bd = False
        self.L_alu = None                 # None | (pre, pc, bd)
        self.L_mem = None                 # None | dict
        self.mem_early = SINK             # register early-written by the instruction in L_mem
        self.L_wb = None                  # None | ('gpr'|'cop0'|'fgr', reg, data)
        self.fetch_pc = 0xBFC00000
        self.if_blocked = False
        self.stall = self.bubbles = self.exc_alu = self.exc = 0
        # initial state from the image
        self.fetch_pc = img.init_pc
        self.cop0[STATUS] = img.init_status
        r = img.init_regs()
        for i in range(1, 32):
            self.regs[i] = r[i]
        self.hi, self.lo = img.init_hilo()
        self.pins = img.init_pins & 63
        self.cpcond = (img.init_pins >> 8) & 15
        self.cop0[CAUSE] = (self.cop0[CAUSE] & ~0xFC00) | (self.pins << 10)
        # the R3010
        self.fgr = img.init_fgr()
        self.fgr_ready = [0] * 32
        self.fp_unit = [0, 0, 0]
        self.fp_done = 0
        self.fp_cready = 0
        self.fp_cold = 0
        self.fcr31 = img.init_fcr31 & FCR31_WMASK & ~FCR31_CAUSE
        self.fcr0 = img.fcr0
        self.fpint = img.fpint
        self.fp_irq = 0
        self.mem_fearly = None            # (fd, double) written by the R3010 operation in L_mem
        # instruction streaming (r3k.inc section 4): pend[I-cache index] = arrival cycle of a
        # word of the current stream block that the core hasn't consumed yet
        self.istream = bool(img.flags & 1)
        # partial word stores (r3k.inc section 4): 'inval' (the default build) or 'rmw'; the
        # image says which build its expectations are for, or 0 = either
        self.pstore = {1: 'inval', 2: 'rmw'}.get((img.flags >> 1) & 3, 'inval')
        self.pstores = 0                  # cached, non-isolated partial stores executed
        self.strm_end = 0
        self.strm_next = 0
        self.pend = {}
        self.trace = None

    # ── helpers ──────────────────────────────────────────────────────────────────────────────
    def stream_stop(self):
        """A stop event: if a stream is active, refill the rest of the block first."""
        if self.now < self.strm_end:
            self.add_stall(self.strm_end - self.now)
            self.pend.clear()

    def data_cache(self, st):
        """the RAM data accesses use: the D-cache, or the I-cache when SwC = 1 (swapped)
        -> (tags, data, predecoded or None, words)"""
        if st & ST_SWC:
            return self.itag, self.idata, self.ipre, self.icache_words
        return self.dtag, self.ddata, None, self.dcache_words

    def add_stall(self, s):
        self.now += s
        self.stall += s

    def random(self):
        return 63 - ((self.now - self.random_epoch) % 56)

    def int_req(self):
        st = self.cop0[STATUS]
        return bool(st & ST_IEC) and bool(self.cop0[CAUSE] & st & 0xFF00)

    def wbuf_wait(self):
        return max(0, self.wbuf_last - self.now)

    def read_words(self, pa, n):
        """-> (words, extra latency); raises BusError"""
        if pa + 4 * n <= len(self.m.ram) * 4:
            return self.m.ram[pa // 4:pa // 4 + n], 0
        return self.m.bus_read(pa, n), 0

    def tlb_find(self, probe):
        hits = []
        for i in range(64):
            mask = PAGE if self.tlb_lo[i] & 0x100 else 0xFFFFFFC0
            if ((probe ^ self.tlb_hi[i]) & mask) == 0:
                hits.append(i)
        if any((self.tlb_hi[j], self.tlb_lo[j]) != (self.tlb_hi[hits[0]], self.tlb_lo[hits[0]])
               for j in hits[1:]):
            self.cop0[STATUS] |= ST_TS      # entries that differ; identical ones leave it (r3k.asm)
        return hits[0] if hits else -1

    def asid(self):
        return self.cop0[ENTRYHI] & 0xFC0

    # ── exceptions ───────────────────────────────────────────────────────────────────────────
    def take_exception(self, code, pc, bd, badva=None, tlb=False, utlb=False, ce=0):
        self.exc += 1
        cause = self.cop0[CAUSE] & ~(0x80000000 | 0x7C)
        if code == EXC['CPU']:
            cause = (cause & ~0x30000000) | (ce << 28)
        cause |= code << 2
        epc = pc
        if bd:
            epc = u32(pc - 4)
            cause |= 0x80000000
        self.cop0[CAUSE] = cause
        self.cop0[EPC] = epc
        if badva is not None:
            self.cop0[BADVADDR] = badva
        if tlb:
            self.cop0[CONTEXT] = (self.cop0[CONTEXT] & 0xFFE00000) | ((badva >> 10) & 0x1FFFFC)
            self.cop0[ENTRYHI] = (self.cop0[ENTRYHI] & 0xFC0) | (badva & PAGE)
        st = self.cop0[STATUS]
        self.cop0[STATUS] = (st & ~0x3F) | ((st << 2) & 0x3C)
        vec = 0xBFC00100 if st & ST_BEV else 0x80000000
        if not utlb:
            vec += 0x80
        self.fetch_pc = vec
        self.L_rd = None
        self.rd_bd = False
        self.if_blocked = False

    # ── COP0 ─────────────────────────────────────────────────────────────────────────────────
    def cop0_read(self, r):
        r &= 31
        if r == RANDOM:
            return self.random() << 8
        return self.cop0[r] if r < 16 else 0

    def cop0_write(self, r, v):
        r &= 31
        c = self.cop0
        if r == INDEX:
            c[INDEX] = (c[INDEX] & ~0x3F00) | (v & 0x3F00)
        elif r == ENTRYLO:
            c[ENTRYLO] = v & 0xFFFFFF00
        elif r == CONTEXT:
            c[CONTEXT] = (c[CONTEXT] & ~0xFFE00000) | (v & 0xFFE00000)
        elif r == ENTRYHI:
            c[ENTRYHI] = v & 0xFFFFFFC0
        elif r == STATUS:
            # PE is write-1-to-clear: a 1 clears it, a 0 leaves it
            c[STATUS] = (v & STATUS_WMASK & ~ST_PE) | (c[STATUS] & ST_PE & ~v)
        elif r == CAUSE:
            c[CAUSE] = (c[CAUSE] & ~0x300) | (v & 0x300)

    def pz_tag(self, tag, word):
        """The tag a store writes with its word: with Status.PZ every parity bit is written as
        0, and parity is odd, so a byte with an even number of 1 bits reads back bad."""
        if self.cop0[STATUS] & ST_PZ:
            if any(bin((word >> (8 * i)) & 0xFF).count('1') % 2 == 0 for i in range(4)):
                return tag | TAG_PBAD
        return tag

    def cu_ok(self, z):
        st = self.cop0[STATUS]
        if z == 0 and not (st & ST_KUC):
            return True
        return bool(st & (1 << (28 + z)))

    # ── data translation ─────────────────────────────────────────────────────────────────────
    def dxlate(self, va, store):
        """-> (pa, uncached) or raises _Exc"""
        seg = va >> 29
        user = self.cop0[STATUS] & ST_KUC
        if user and seg >= 4:
            raise _Exc(EXC['ADES' if store else 'ADEL'], badva=va)
        if seg == 4:
            return va & 0x1FFFFFFF, False
        if seg == 5:
            return va & 0x1FFFFFFF, True
        i = self.tlb_find((va & PAGE) | self.asid())
        code = EXC['TLBS' if store else 'TLBL']
        if i < 0:
            raise _Exc(code, badva=va, tlb=True, utlb=(va < 0x80000000))
        lo = self.tlb_lo[i]
        if not lo & 0x200:
            raise _Exc(code, badva=va, tlb=True)
        if store and not lo & 0x400:
            raise _Exc(EXC['MOD'], badva=va, tlb=True)
        return (lo & PAGE) | (va & 0xFFF), bool(lo & 0x800)

    # ── one cycle ────────────────────────────────────────────────────────────────────────────
    def cycle(self):
        # 1. WB
        if self.L_wb:
            kind, reg, data = self.L_wb
            self.L_wb = None
            if kind == 'gpr':
                if reg != self.mem_early:
                    self.regs[reg] = data
            elif kind == 'fgr':
                e = self.mem_fearly
                if not (e and (reg == e[0] or (e[1] and reg | 1 == e[0] | 1))):
                    self.fgr[reg] = data
            else:
                self.cop0_write(reg, data)
        # 2. MEM
        self.stage_mem()
        # 3. ALU
        self.stage_alu()
        # 4. RD
        self.stage_rd()
        # 5. IF
        self.stage_if()
        self.now += 1

    def stage_mem(self):
        m = self.L_mem
        if not m:
            return
        op = m['op']
        if op == 'MTC0':
            self.L_wb = ('cop0', m['dst'], m['data'])
            return
        if op == 'MFC':
            self.L_wb = ('gpr', m['dst'], m['data'])
            return
        if op == 'MTC1':
            self.L_wb = ('fgr', m['dst'], m['data'])
            return
        pa = m['pa']
        st = self.cop0[STATUS]
        if op in LOADS or op == 'LWC1':
            try:
                if st & ST_ISC:
                    if st & ST_SWC:
                        idx = (pa % (self.icache_words * 4)) >> 2
                        tag, w = self.itag[idx], self.idata[idx]
                    else:
                        idx = (pa % (self.dcache_words * 4)) >> 2
                        tag, w = self.dtag[idx], self.ddata[idx]
                    st = self.cop0[STATUS] & ~ST_CM
                    if tag & TAG_PBAD:
                        st |= ST_PE           # the word it returns has bad parity
                    if tag & ~TAG_PBAD != ((pa & PAGE) | 1):
                        st |= ST_CM
                    self.cop0[STATUS] = st
                elif m['uncached']:
                    self.stream_stop()
                    words, extra = self.read_words(pa & ~3, 1)
                    self.add_stall(self.wbuf_wait() + self.rd_lat + extra)
                    w = words[0]
                else:
                    if st & ST_SWC:
                        self.stream_stop()        # the I-cache RAM: a stream completes first
                    tags, data, pre, nw = self.data_cache(st)
                    idx = (pa % (nw * 4)) >> 2
                    # Status.CM = the tag compare of every D-cache load, isolated or not
                    hit = tags[idx] == ((pa & PAGE) | 1)
                    self.cop0[STATUS] = (self.cop0[STATUS] & ~ST_CM) | (0 if hit else ST_CM)
                    if not hit:
                        if tags[idx] == ((pa & PAGE) | 1 | TAG_PBAD):
                            self.cop0[STATUS] |= ST_PE    # bad parity: refilled like a miss
                        self.stream_stop()
                        n = self.drefill
                        base = pa & ~(4 * n - 1)
                        words, extra = self.read_words(base, n)
                        s = self.wbuf_wait() + self.rd_lat + (n - 1) * self.rd_word + extra
                        for i, word in enumerate(words):
                            a = base + 4 * i
                            j = (a % (nw * 4)) >> 2
                            tags[j] = (a & PAGE) | 1
                            data[j] = word
                            if pre is not None:
                                pre[j] = decode(word)
                        self.add_stall(s)
                    w = data[idx]
            except BusError:
                self.take_exception(EXC['DBE'], m['pc'], m['bd'])
                self.L_alu = None
                return
            if op == 'LWC1':
                self.L_wb = ('fgr', m['dst'], w)
                return
            k = pa & 3
            cur = self.regs[m['dst']]
            if op == 'LB':
                v = (w >> (8 * (3 - k))) & 0xFF
                v = u32(v - 0x100 if v & 0x80 else v)
            elif op == 'LBU':
                v = (w >> (8 * (3 - k))) & 0xFF
            elif op == 'LH':
                v = (w >> (8 * (2 - (k & 2)))) & 0xFFFF
                v = u32(v - 0x10000 if v & 0x8000 else v)
            elif op == 'LHU':
                v = (w >> (8 * (2 - (k & 2)))) & 0xFFFF
            elif op == 'LW':
                v = w
            elif op == 'LWL':
                sh = 8 * k
                v = u32(w << sh) | (cur & ((1 << sh) - 1))
            else:  # LWR
                sh = 8 * (3 - k)
                v = (w >> sh) | (cur & ~(M32 >> sh) & M32)
            self.L_wb = ('gpr', m['dst'], u32(v))
            return
        # stores
        data, be = m['data'], m['be']
        mask = sum(0xFF << (8 * i) for i in range(4) if be & (1 << i))
        if st & ST_ISC:
            if m['uncached']:
                return                    # an uncached store under IsC goes nowhere
            tag = self.pz_tag((pa & PAGE) | 1, data) if op == 'SW' else 0
            if st & ST_SWC:
                idx = (pa % (self.icache_words * 4)) >> 2
                self.itag[idx] = tag
                self.idata[idx] = data
                self.ipre[idx] = decode(data)
            else:
                idx = (pa % (self.dcache_words * 4)) >> 2
                self.dtag[idx] = tag
                self.ddata[idx] = data
            return
        if not m['uncached']:
            if st & ST_SWC:
                self.stream_stop()                # the I-cache RAM: a stream completes first
            tags, cdata, pre, nw = self.data_cache(st)
            idx = (pa % (nw * 4)) >> 2
            tag = (pa & PAGE) | 1
            if op == 'SW':
                tags[idx] = self.pz_tag(tag, data)
                cdata[idx] = data
                if pre is not None:
                    pre[idx] = decode(data)
            elif self.pstore == 'inval':
                self.pstores += 1
                tags[idx] = 0                     # invalidate the line, no stall
            else:
                self.pstores += 1
                self.stream_stop()                # read-modify-write: one stall cycle
                self.add_stall(1)
                if tags[idx] == tag:
                    cdata[idx] = (cdata[idx] & ~mask & M32) | (data & mask)
                    tags[idx] = self.pz_tag(tag, cdata[idx])
                    if pre is not None:
                        pre[idx] = decode(cdata[idx])
                else:
                    tags[idx] = 0
        # write buffer
        oldest = self.wbuf_done[self.wbuf_head]
        if oldest > self.now:
            self.stream_stop()
        if oldest > self.now:
            self.add_stall(oldest - self.now)
        start = max(self.now, self.wbuf_last)
        done = start + self.wr_lat
        self.wbuf_done[self.wbuf_head] = done
        self.wbuf_last = done
        self.wbuf_head = (self.wbuf_head + 1) & 3
        a = pa & ~3
        if a < len(self.m.ram) * 4:
            self.m.ram[a // 4] = (self.m.ram[a // 4] & ~mask & M32) | (data & mask)
        else:
            self.m.bus_write(a, data, be, done)

    def stage_alu(self):
        self.L_mem = None
        self.mem_early = SINK
        self.mem_fearly = None
        if not self.L_alu:
            self.bubbles += 1
            return
        pre, pc, bd = self.L_alu
        if self.int_req() and not self.own_exc(pre):   # Int is the lowest priority exception
            self.wb_cop0_now()                 # the MTC0 just ahead commits first ...
            if self.int_req():                 # ... and may have masked the interrupt
                self.exc_alu += 1
                self.take_exception(EXC['INT'], pc, bd)
                return
        try:
            self.execute(pre, pc, bd)
        except _Exc as e:
            self.wb_cop0_now()
            if e.code == EXC['INT'] and not self.int_req():
                return                         # an R3010 trap whose Int the MTC0 masked
            self.exc_alu += 1
            self.mem_early = SINK              # the instruction doesn't complete
            self.mem_fearly = None
            self.take_exception(e.code, pc, bd, e.badva, e.tlb, e.utlb, e.ce)

    def own_exc(self, pre):
        """Would the instruction in ALU raise an exception of its own?  It then takes that one
        and a pending interrupt stays pending (r3k.inc section 5).  No side effects (beyond the
        Status.TS a multiple TLB match sets, as the access would)."""
        op, rs, rt, dst, imm = pre
        name = OPS[op]
        a, b = self.regs[rs], self.regs[rt]
        if name in ('EXC_FETCH', 'RI', 'SYSCALL', 'BREAK'):
            return True
        if name in ('ADD', 'ADDI', 'SUB'):
            r = s32(a) - s32(b) if name == 'SUB' else s32(a) + s32(b if name == 'ADD' else imm)
            return r != s32(r)
        z = COPZ.get(name)
        if z is not None and not self.cu_ok(z):
            return True
        if name in LOADS or name in STORES or name in ('LWC1', 'SWC1'):
            va = u32(a + imm)
            store = name in STORES or name == 'SWC1'
            align = {'LH': 1, 'LHU': 1, 'SH': 1, 'LW': 3, 'SW': 3, 'LWC1': 3, 'SWC1': 3}.get(name, 0)
            if va & align:
                return True
            try:
                self.dxlate(va, store)
            except _Exc:
                return True
        return False

    def wb_cop0_now(self):
        """An exception is being taken at ALU: the MTC0 of the instruction just ahead, still in
        L_wb, commits now, before the exception's KU/IE push (r3k.inc section 6)."""
        if self.L_wb and self.L_wb[0] == 'cop0':
            _, reg, data = self.L_wb
            self.L_wb = None
            self.cop0_write(reg, data)

    def write(self, dst, v):
        self.regs[dst] = u32(v)
        self.mem_early = dst

    def execute(self, pre, pc, bd):
        op, rs, rt, dst, imm = pre
        name = OPS[op]
        a, b = self.regs[rs], self.regs[rt]
        R = self.regs
        if name == 'BUBBLE':                          # (never: bubbles are None)
            return
        if name == 'EXC_FETCH':
            code = imm & 0x1F
            raise _Exc(code, badva=pc if imm & 0x100 else None, tlb=bool(imm & 0x200), utlb=bool(imm & 0x400))
        if name == 'RI': raise _Exc(EXC['RI'])
        if name == 'SYSCALL': raise _Exc(EXC['SYS'])
        if name == 'BREAK': raise _Exc(EXC['BP'])
        if name == 'SLL': return self.write(dst, b << imm)
        if name == 'SRL': return self.write(dst, b >> imm)
        if name == 'SRA': return self.write(dst, s32(b) >> imm)
        if name == 'SLLV': return self.write(dst, b << (a & 31))
        if name == 'SRLV': return self.write(dst, b >> (a & 31))
        if name == 'SRAV': return self.write(dst, s32(b) >> (a & 31))
        if name in ('ADD', 'ADDI'):
            y = b if name == 'ADD' else imm
            r = s32(a) + s32(y)
            if r != s32(r):
                raise _Exc(EXC['OV'])
            return self.write(dst, r)
        if name == 'ADDU': return self.write(dst, a + b)
        if name == 'ADDIU': return self.write(dst, a + imm)
        if name == 'SUB':
            r = s32(a) - s32(b)
            if r != s32(r):
                raise _Exc(EXC['OV'])
            return self.write(dst, r)
        if name == 'SUBU': return self.write(dst, a - b)
        if name == 'AND': return self.write(dst, a & b)
        if name == 'OR': return self.write(dst, a | b)
        if name == 'XOR': return self.write(dst, a ^ b)
        if name == 'NOR': return self.write(dst, ~(a | b))
        if name == 'SLT': return self.write(dst, int(s32(a) < s32(b)))
        if name == 'SLTU': return self.write(dst, int(a < b))
        if name == 'SLTI': return self.write(dst, int(s32(a) < s32(imm)))
        if name == 'SLTIU': return self.write(dst, int(a < imm))
        if name == 'ANDI': return self.write(dst, a & imm)
        if name == 'ORI': return self.write(dst, a | imm)
        if name == 'XORI': return self.write(dst, a ^ imm)
        if name == 'LUI': return self.write(dst, imm)
        if name in ('MULT', 'MULTU'):
            p = (s32(a) * s32(b)) if name == 'MULT' else (a * b)
            self.lo, self.hi = u32(p), u32(p >> 32)
            self.md_ready = self.now + self.mult_cycles
            return
        if name in ('DIV', 'DIVU'):
            if b == 0:
                if name == 'DIV':
                    q = 1 if s32(a) < 0 else M32
                else:
                    q = M32
                r = a
            elif name == 'DIV':
                x, y = s32(a), s32(b)
                q = abs(x) // abs(y)
                if (x < 0) != (y < 0):
                    q = -q
                r = x - q * y
            else:
                q, r = a // b, a % b
            self.lo, self.hi = u32(q), u32(r)
            self.md_ready = self.now + self.div_cycles
            return
        if name in ('MFHI', 'MFLO'):
            if self.md_ready > self.now:
                self.stream_stop()
            if self.md_ready > self.now:
                self.add_stall(self.md_ready - self.now)
            return self.write(dst, self.hi if name == 'MFHI' else self.lo)
        if name == 'MTHI':
            self.hi = a
            return
        if name == 'MTLO':
            self.lo = a
            return
        if name in ('MFC1', 'CFC1', 'MTC1', 'CTC1', 'BC1F', 'BC1T', 'LWC1', 'SWC1', 'FPU'):
            return self.cop1(name, pre, pc, bd)
        # branches and jumps
        target = u32(pc + 4 + imm)
        taken = None
        if name == 'BEQ': taken = a == b
        elif name == 'BNE': taken = a != b
        elif name == 'BLEZ': taken = s32(a) <= 0
        elif name == 'BGTZ': taken = s32(a) > 0
        elif name in ('BLTZ', 'BLTZAL'): taken = s32(a) < 0
        elif name in ('BGEZ', 'BGEZAL'): taken = s32(a) >= 0
        elif name in ('J', 'JAL'):
            taken, target = True, ((pc + 4) & 0xF0000000) | imm
        elif name in ('JR', 'JALR'):
            taken, target = True, a
        elif name[:2] == 'BC':
            z = int(name[2])
            if not self.cu_ok(z):
                raise _Exc(EXC['CPU'], ce=z)
            c = bool(self.cpcond & (1 << z))
            taken = c if name[3] == 'T' else not c
        if taken is not None:
            self.rd_bd = True
            if taken:
                self.fetch_pc = target
            if name in ('BLTZAL', 'BGEZAL', 'JAL', 'JALR'):
                self.write(dst, pc + 8)
            return
        # loads and stores
        if name in LOADS or name in STORES:
            va = u32(a + imm)
            store = name in STORES
            align = {'LH': 1, 'LHU': 1, 'SH': 1, 'LW': 3, 'SW': 3}.get(name, 0)
            if va & align:
                raise _Exc(EXC['ADES' if store else 'ADEL'], badva=va)
            pa, unc = self.dxlate(va, store)
            m = dict(op=name, pa=pa, uncached=unc, pc=pc, bd=bd, dst=dst)
            if store:
                k = va & 3
                if name == 'SB':
                    m['data'], m['be'] = u32(b << (8 * (3 - k))), 1 << (3 - k)
                elif name == 'SH':
                    k2 = 2 - (k & 2)
                    m['data'], m['be'] = u32(b << (8 * k2)), 3 << k2
                elif name == 'SW':
                    m['data'], m['be'] = b, 0xF
                elif name == 'SWL':
                    m['data'], m['be'] = b >> (8 * k), 0xF >> k
                else:
                    m['data'], m['be'] = u32(b << (8 * (3 - k))), (0xF << (3 - k)) & 0xF
            self.L_mem = m
            return
        # coprocessors
        z = {'0': 0, '1': 1, '2': 2, '3': 3}.get(name[-1], 0)
        if name in ('LWC1', 'LWC2', 'LWC3', 'SWC1', 'SWC2', 'SWC3'):
            z = int(name[3])
        if not self.cu_ok(z):
            raise _Exc(EXC['CPU'], ce=z)
        if name in ('MFC0', 'CFC0', 'MFC1', 'MFC2', 'MFC3'):      # delayed like a load
            self.L_mem = dict(op='MFC', dst=dst, data=self.cop0_read(imm) if name == 'MFC0' else 0)
            return
        if name == 'MTC0':
            self.L_mem = dict(op='MTC0', dst=imm, data=b)
            return
        if name == 'TLBR':
            i = (self.cop0[INDEX] >> 8) & 63
            self.cop0[ENTRYHI], self.cop0[ENTRYLO] = self.tlb_hi[i], self.tlb_lo[i]
            return
        if name in ('TLBWI', 'TLBWR'):
            i = (self.cop0[INDEX] >> 8) & 63 if name == 'TLBWI' else self.random()
            self.tlb_hi[i], self.tlb_lo[i] = self.cop0[ENTRYHI], self.cop0[ENTRYLO]
            self.utlb = [None, None]
            return
        if name == 'TLBP':
            i = self.tlb_find(self.cop0[ENTRYHI] & 0xFFFFFFC0)
            if i < 0:
                self.cop0[INDEX] |= 0x80000000
            else:
                self.cop0[INDEX] = i << 8
            return
        if name == 'RFE':
            st = self.cop0[STATUS]
            self.cop0[STATUS] = (st & ~0xF) | ((st >> 2) & 0xF)
            return
        return  # CTC0, COP0..3, MTC2/3, LWC2/3, SWC2/3: no effect

    # ── the R3010 ────────────────────────────────────────────────────────────────────────────
    def fp_wait(self, t):
        """the R3010 interlock: stall until cycle t (a stop event for a stream)"""
        if t > self.now:
            self.stream_stop()
        if t > self.now:
            self.add_stall(t - self.now)

    def fp_c(self):
        """C as a branch sees it now"""
        return (self.fcr31 >> 23) & 1 if self.now >= self.fp_cready else self.fp_cold

    def fp_pin(self):
        f = self.fcr31
        asserted = (f >> 12) & (FX_E | ((f >> 7) & 0x1F))
        bit = (1 << (10 + self.fpint)) if asserted and self.fpint <= 5 else 0
        if bit != self.fp_irq:
            self.fp_irq = bit
            self.cop0[CAUSE] = (self.cop0[CAUSE] & ~0xFC00) | (self.pins << 10) | bit

    def cop1(self, name, pre, pc, bd):
        op, rs, rt, dst, imm = pre
        if not self.cu_ok(1):
            raise _Exc(EXC['CPU'], ce=1)
        if name == 'MFC1':
            self.fp_wait(self.fgr_ready[imm])
            self.L_mem = dict(op='MFC', dst=dst, data=self.fgr[imm])
        elif name == 'CFC1':
            self.fp_wait(self.fp_done)
            self.L_mem = dict(op='MFC', dst=dst, data={0: self.fcr0, 31: self.fcr31}.get(imm, 0))
        elif name == 'MTC1':
            self.fp_wait(self.fgr_ready[imm])
            self.L_mem = dict(op='MTC1', dst=imm, data=self.regs[rt])
        elif name == 'CTC1':
            b = self.regs[rt]
            self.fp_wait(self.fp_done)
            if imm == 31:
                self.fcr31 = b & FCR31_WMASK
                self.fp_pin()
        elif name in ('BC1F', 'BC1T'):
            self.rd_bd = True
            if self.fp_c() == (name == 'BC1T'):
                self.fetch_pc = u32(pc + 4 + imm)
        elif name in ('LWC1', 'SWC1'):
            a = self.regs[rs]
            self.fp_wait(self.fgr_ready[rt])
            va = u32(a + imm)
            store = name == 'SWC1'
            if va & 3:
                raise _Exc(EXC['ADES' if store else 'ADEL'], badva=va)
            pa, unc = self.dxlate(va, store)
            if store:
                self.L_mem = dict(op='SW', pa=pa, uncached=unc, pc=pc, bd=bd, dst=SINK,
                                  data=self.fgr[rt], be=0xF)
            else:
                self.L_mem = dict(op='LWC1', pa=pa, uncached=unc, pc=pc, bd=bd, dst=rt)
        elif self.fpu_op(imm):
            raise _Exc(EXC['INT'])

    def fpu_op(self, d):
        """an R3010 operation; -> True if it trapped while the CPU takes interrupts"""
        name, sf, df, cond, fd, fs, ft = d
        if name is None:
            cause = FX_E
        else:
            even = lambda r, f: r & ~1 if f == 'D' else r
            two = lambda r, f: [r, r + 1] if f == 'D' else [r]
            fs, ft = even(fs, sf), even(ft, sf)
            if df not in (None,):
                fd = even(fd, df)
            srcs = two(fs, sf) + (two(ft, sf) if name in ('ADD', 'SUB', 'MUL', 'DIV', 'C') else [])
            dsts = two(fd, df) if name != 'C' else []
            lat = FP_LAT[('CVT', df, sf) if name == 'CVT' else (name, sf)]       # (CVT, to, from)
            unit = FP_UNIT.get(name, 0)
            self.fp_wait(max([self.fgr_ready[r] for r in srcs + dsts] + [self.fp_unit[unit]]))
            done = self.now + lat
            self.fp_done = max(self.fp_done, done)
            self.fp_unit[unit] = self.now + 1 if unit == 0 else done
            for r in dsts:
                self.fgr_ready[r] = done
            get = lambda r, f: self.fgr[r] | (self.fgr[r + 1] << 32) if f == 'D' else self.fgr[r]
            result, cause = fp_operate(name, sf, df, cond, get(fs, sf),
                                       get(ft, sf) if len(srcs) > len(two(fs, sf)) else 0,
                                       self.fcr31 & 3)
        f = (self.fcr31 & ~FCR31_CAUSE) | (cause << 12)
        trap = bool(cause & FX_E or cause & (f >> 7) & 0x1F)
        if cause & FX_E and not (name == 'CVT' and df == 'W'):
            self.fcr31 = f                     # E: nothing written but Cause
            self.fp_pin()
            return self.int_req()
        if not cause & FX_E:
            f |= (cause & 0x1F) << 2           # IEEE exceptions set Flags, trapped or not
        if name == 'C':
            self.fp_cold = self.fp_c()
            self.fcr31 = (f & ~FCR31_C) | (result << 23)
            self.fp_cready = self.now + lat
        else:
            self.fcr31 = f
            self.fgr[fd] = result & M32
            if df == 'D':
                self.fgr[fd + 1] = result >> 32
            self.mem_fearly = (fd, df == 'D')
        self.fp_pin()
        return trap and self.int_req()

    def stage_rd(self):
        r = self.L_rd
        bd = self.rd_bd
        if r is None:
            self.L_alu = None
            return
        if r[0] == 'fexc':
            self.L_alu = ((OP['EXC_FETCH'], 0, 0, SINK, r[2]), r[1], bd)
            return
        _, pc, pa, cached, swapped = r
        try:
            if swapped:
                # SwC = 1: the D-cache RAM is the instruction cache (no streaming)
                self.stream_stop()
                idx = (pa % (self.dcache_words * 4)) >> 2
                if self.dtag[idx] != ((pa & PAGE) | 1):
                    if self.dtag[idx] == ((pa & PAGE) | 1 | TAG_PBAD):
                        self.cop0[STATUS] |= ST_PE    # bad parity: refetched
                    n = self.irefill
                    base = pa & ~(4 * n - 1)
                    words, extra = self.read_words(base, n)
                    for i, word in enumerate(words):
                        a = base + 4 * i
                        j = (a % (self.dcache_words * 4)) >> 2
                        self.dtag[j] = (a & PAGE) | 1
                        self.ddata[j] = word
                    self.add_stall(self.wbuf_wait() + self.rd_lat + (n - 1) * self.rd_word + extra)
                pre = decode(self.ddata[idx])
            elif not cached:
                words, extra = self.read_words(pa, 1)
                self.add_stall(self.wbuf_wait() + self.rd_lat + extra)
                pre = decode(words[0])
            else:
                idx = (pa % (self.icache_words * 4)) >> 2
                if self.itag[idx] == ((pa & PAGE) | 1) and idx in self.pend:
                    # a word of the stream: it executes when it arrives
                    arrive = self.pend.pop(idx)
                    if arrive > self.now:
                        self.add_stall(arrive - self.now)
                elif self.itag[idx] != ((pa & PAGE) | 1):
                    if self.itag[idx] == ((pa & PAGE) | 1 | TAG_PBAD):
                        self.cop0[STATUS] |= ST_PE    # bad parity: refetched
                    self.pend.clear()
                    n = self.irefill
                    base = pa & ~(4 * n - 1)
                    words, extra = self.read_words(base, n)
                    for i, word in enumerate(words):
                        a = base + 4 * i
                        j = (a % (self.icache_words * 4)) >> 2
                        self.itag[j] = (a & PAGE) | 1
                        self.idata[j] = word
                        self.ipre[j] = decode(word)
                    if not self.istream:
                        self.add_stall(self.wbuf_wait() + self.rd_lat + (n - 1) * self.rd_word + extra)
                    else:
                        a0 = self.now + self.wbuf_wait() + self.rd_lat + extra
                        m = (pa - base) >> 2
                        for i in range(m + 1, n):
                            self.pend[((base + 4 * i) % (self.icache_words * 4)) >> 2] = a0 + i * self.rd_word
                        if m < n - 1:
                            self.strm_end = a0 + (n - 1) * self.rd_word
                            self.strm_next = u32(pc + 4)
                        self.add_stall(a0 + m * self.rd_word - self.now)
                pre = self.ipre[idx]
        except BusError:
            self.if_blocked = True
            pre = (OP['EXC_FETCH'], 0, 0, SINK, EXC['IBE'])
        self.L_alu = (pre, pc, bd)

    def stage_if(self):
        self.rd_bd = False
        if self.now < self.strm_end:
            if self.fetch_pc == self.strm_next:
                self.strm_next = u32(self.strm_next + 4)
            else:
                self.stream_stop()
        if self.if_blocked:
            self.L_rd = None
            return
        va = self.fetch_pc
        st = self.cop0[STATUS]
        fault = None
        if va & 3 or (st & ST_KUC and va & 0x80000000):
            fault = EXC['ADEL'] | 0x100
        else:
            seg = va >> 29
            if seg == 4:
                pa, cached = va & 0x1FFFFFFF, True
            elif seg == 5:
                pa, cached = va & 0x1FFFFFFF, False
            else:
                probe = (va & PAGE) | self.asid()
                hit = None
                for j in (self.utlb_mru, self.utlb_mru ^ 1):
                    e = self.utlb[j]
                    if e is not None:
                        mask = PAGE if e[1] & 0x100 else 0xFFFFFFC0
                        if ((probe ^ e[0]) & mask) == 0:
                            hit = j
                            break
                if hit is None:
                    self.stream_stop()
                    self.add_stall(1)
                    i = self.tlb_find(probe)
                    if i < 0:
                        fault = EXC['TLBL'] | 0x300 | (0x400 if va < 0x80000000 else 0)
                    elif not self.tlb_lo[i] & 0x200:
                        fault = EXC['TLBL'] | 0x300
                    else:
                        hit = self.utlb_mru ^ 1
                        self.utlb[hit] = (self.tlb_hi[i], self.tlb_lo[i])
                if fault is None:
                    self.utlb_mru = hit
                    lo = self.utlb[hit][1]
                    pa, cached = (lo & PAGE) | (va & 0xFFF), not lo & 0x800
            # (SwC: a cached fetch uses the D-cache RAM; RD does that)
        if fault is not None:
            self.L_rd = ('fexc', va, fault)
            self.if_blocked = True
            return
        self.L_rd = ('fetch', va, pa, cached, bool(cached and st & ST_SWC))
        self.fetch_pc = u32(va + 4)

    @property
    def instret(self):
        return self.now - self.stall - self.bubbles - self.exc_alu

    def run(self, max_cycles):
        while not self.m.stop and self.now < max_cycles:
            if self.trace is not None:
                self.trace(self)
            self.cycle()


class _Exc(Exception):
    def __init__(self, code, badva=None, tlb=False, utlb=False, ce=0):
        self.code, self.badva, self.tlb, self.utlb, self.ce = code, badva, tlb, utlb, ce


def run_image(img, out=None, trace=None, pstore=None):
    """pstore: 'inval' / 'rmw' overrides the build an image marked 'either' runs as"""
    m = Machine(img, out)
    cpu = R3000(m)
    if pstore and not (img.flags >> 1) & 3:
        cpu.pstore = pstore
    cpu.trace = trace
    cpu.run(img.max_cycles)
    return m, cpu


def compare(img, m, cpu):
    """-> list of mismatch strings (empty = pass)"""
    errs = []
    if not m.halted:
        errs.append('did not halt (now=%d)' % cpu.now)
    f = img.exp_flags
    if f & EXP_HALT and m.halt_code != img.exp_halt:
        errs.append('halt code %08x expected %08x' % (m.halt_code, img.exp_halt))
    if f & EXP_REGS:
        exp = img.exp_regs()
        for i in range(1, 32):
            if img.exp_reg_mask & (1 << i) and cpu.regs[i] != exp[i]:
                errs.append('r%d %08x expected %08x' % (i, cpu.regs[i], exp[i]))
    if f & EXP_HILO:
        if cpu.hi != img.exp_hi: errs.append('hi %08x expected %08x' % (cpu.hi, img.exp_hi))
        if cpu.lo != img.exp_lo: errs.append('lo %08x expected %08x' % (cpu.lo, img.exp_lo))
    if f & EXP_CYCLES and m.halt_cycle != img.exp_cycles:
        errs.append('cycles %d expected %d' % (m.halt_cycle, img.exp_cycles))
    if f & EXP_INSTRET and cpu.instret != img.exp_instret:
        errs.append('instret %d expected %d' % (cpu.instret, img.exp_instret))
    if f & EXP_COP0:
        exp = img.exp_cop0()
        for i in range(16):
            if img.exp_cop0_mask & (1 << i) and cpu.cop0[i] != exp[i]:
                errs.append('cop0[%d] %08x expected %08x' % (i, cpu.cop0[i], exp[i]))
    if f & EXP_FGR:
        exp = img.exp_fgr()
        for i in range(32):
            if img.exp_fgr_mask & (1 << i) and cpu.fgr[i] != exp[i]:
                errs.append('fgr[%d] %08x expected %08x' % (i, cpu.fgr[i], exp[i]))
    if f & EXP_FCR31 and cpu.fcr31 != img.exp_fcr31:
        errs.append('fcr31 %08x expected %08x' % (cpu.fcr31, img.exp_fcr31))
    for pa, data in img.memchecks():
        words = struct.unpack('<%dI' % (len(data) // 4), data)
        for i, w in enumerate(words):
            if m.ram[pa // 4 + i] != w:
                errs.append('mem %08x: %08x expected %08x' % (pa + 4 * i, m.ram[pa // 4 + i], w))
                break
    return errs


def trace_line(cpu):
    def pre_s(p):
        return OPS[p[0]] if p else '-'
    alu = cpu.L_alu
    print('%6d  fetch=%08x  rd=%-28s alu=%-10s %08x  mem=%s' % (
        cpu.now, cpu.fetch_pc, cpu.L_rd, pre_s(alu[0]) if alu else '-', alu[1] if alu else 0,
        cpu.L_mem['op'] if cpu.L_mem else '-'))


def check(paths, build=None, out=sys.stdout):
    """The test images in paths run and compared with what each expects -> (how many failed, the
    report's lines).  build: the core's partial stores, 'inval' or 'rmw' (None: either).  out: what
    the images print."""
    bad, lines = 0, []
    for path in paths:
        img = Image(open(path, 'rb').read())
        need = (img.flags >> 1) & 3
        if build and need and need != {'inval': 1, 'rmw': 2}[build]:
            lines.append('SKIP %s  (for the other partial store build)' % img.name)
            continue
        m, cpu = run_image(img, out, pstore=build)
        errs = compare(img, m, cpu)
        lines.append('%s %s  cycles=%d instret=%d' % ('FAIL' if errs else 'PASS', img.name, m.halt_cycle, cpu.instret))
        lines += ['    ' + e for e in errs]
        bad += bool(errs)
    return bad, lines + ['%d failed' % bad]


def main(argv):
    if len(argv) >= 2 and argv[0] == 'check':
        build = None
        if argv[1] == '--pstore':
            build, argv = argv[2], argv[2:]
            assert build in ('inval', 'rmw'), build
        bad, lines = check(argv[1:], build)
        print('\n'.join(lines))
        return 1 if bad else 0
    if len(argv) >= 2 and argv[0] == 'trace':
        img = Image(open(argv[1], 'rb').read())
        limit = int(argv[2]) if len(argv) > 2 else 200
        state = {'n': 0}

        def tr(cpu):
            if state['n'] < limit:
                trace_line(cpu)
            state['n'] += 1
        m, cpu = run_image(img, sys.stdout, tr)
        print('halted=%s code=%08x cycle=%d instret=%d' % (m.halted, m.halt_code, m.halt_cycle, cpu.instret))
        for e in compare(img, m, cpu):
            print('    ' + e)
        return 0
    print(__doc__)
    return 2


if __name__ == '__main__':
    sys.exit(main(sys.argv[1:]))
