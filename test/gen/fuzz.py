"""
fuzz.py - random R3000 test programs, with expectations computed by the reference model

    python fuzz.py OUTDIR [--count N] [--seed S] [--len L] [--profile P] [--fast [--jit-safe] [--irix]]

--fast writes fast_<profile>_<seed>_<i>.r3kt for r3ktest -F (the fast core, docs/fast-core.md):
the same programs without what the fast core leaves out - no loaded register read by the next
instruction (a NOP follows every load, MFC0 and R3010 move, and none sits in a delay slot), two
NOPs before a branch in the fpu profile (BC1T/F), no MFC0 Random, no swapped caches and only the
cached view of the data (no stale lines).  The expectations still come from refmodel.py.

--jit-safe, with --fast, is for r3ktest -F -J, whose translated R3010 operations write no FCR31.Cause and
may leave Flags.I set by an attempt (r4k/r4kjit.asm "COP1").  The body's CFC1 reads FCR0, the handler
clears Flags.I as well, and with those options r3ktest compares neither.  The images are
fastj_<profile>_<seed>_<i>.

--irix, with --fast and the tlb profile: IRIX 5.3's own refill handler (word for word, one of its two
forms), for r3ktest -F -R, which does its refills natively.  Its TLBWR picks a random entry, so the
two cores may evict differently, and what shows that isn't looked at: the body reads no k0 or k1 and no
CP0 register that a miss changes, the handler doesn't note BadVAddr, and of those registers Cause alone is
compared at the end, after an exception.  For more misses the body changes the ASID now and then; the page
table is in kseg2, mapped by entries 1 and 2, which every exception but a miss of the refill handler's
own (that puts one back) throws out: the next miss is a double one.  The images are named ...irix_....

Writes OUTDIR/fuzz_<profile>_<seed>_<i>.r3kt (fuzz_tlb_<seed>_<i> for the tlb profile).  Every image
checks all 31 registers, HI/LO, the halt cycle, the retired instruction count, COP0 (all but
Random and PRId), every FGR, FCR31 and the whole data area, so any divergence between a NASM
model (the core) and refmodel.py - in a value, in a stall, in an exception - fails the test.

Profiles (the mix of instructions and machine configurations; --profile all makes the images
cycle through every one of them):
    mixed     everything below, the default
    alu       ALU, shifts, branches only (no memory but the code itself)
    mem       loads/stores heavy, small caches, slow memory
    md        multiply/divide/HI/LO interlocks heavy
    exc       exception heavy (overflow, syscall, break, RI, address errors, CpU)
    tlb       code and data in kuseg, mapped through a TLB set up by a prologue; TLB misses
              handled by a refill handler (UTLB vector) that also exercises TLBP/TLBR/TLBWR
    fpu       R3010 heavy: every operation and format (and unimplemented ones), IEEE special
              values (zeros, denormals, infinities, both kinds of NaN, values at the overflow
              and underflow edges), random rounding modes and trap enables, LWC1/SWC1, MFC1/
              MTC1, CFC1/CTC1, BC1T/BC1F, the interlocks.  Half of the images run with FpInt
              enabled, so trapping operations take a precise Int; the handler then clears
              FCR31.Cause and skips the instruction, like a kernel's FP emulator would.

The mixed and exc profiles also contain a few R3010 instructions, with CU1 set or not (CpU).

Program shape (kseg0, kernel mode, BEV = 0):
    0x80000000  UTLB refill handler (tlb profile)
    0x80000080  general exception handler: accumulates Cause into s5 and BadVAddr into s4 and
                resumes at EPC + 4 (exception generating instructions never sit in delay slots)
    0x80001000  the program: an outer loop (s3 iterations) around a random body, then HALT
                (tlb profile: a prologue that jumps to the same program mapped at 0x00400000)
    pa 0x100000 8 KB of random data, reached through s7 (kseg0, cached) and s6 (kseg1); in the
                tlb profile s7 is a mapped view and s6 is kseg0

Reserved registers (never written by the random body): k0 k1 s3 s4 s5 s6 s7 gp sp.

Swapped caches: in half of the images (every profile, but not the images that run with
interrupts enabled) gp holds the initial Status | SwC and sp
the initial Status, and the body contains MTC0 gp/sp, Status at random points, so the program
switches the caches between swapped and normal while it runs (fetches through the D-cache RAM,
data through the I-cache RAM, in exception and refill handlers too).
"""

import argparse
import os
import random
import struct
import sys

sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
import refmodel as rm

M32 = 0xFFFFFFFF
R = {n: i for i, n in enumerate('zero at v0 v1 a0 a1 a2 a3 t0 t1 t2 t3 t4 t5 t6 t7 s0 s1 s2 s3 s4 s5 s6 s7 t8 t9 k0 k1 gp sp fp ra'.split())}
RESERVED = {R['k0'], R['k1'], R['s3'], R['s4'], R['s5'], R['s6'], R['s7'], R['gp'], R['sp']}
ST_SWC = 0x00020000
WRITABLE = [r for r in range(32) if r not in RESERVED]   # includes r0 (writes are discarded)
DATA_PA = 0x100000
DATA_SIZE = 0x2000
CODE_VA = 0x80001000
MAX_CYCLES = 100000                       # (a program that doesn't halt by then is skipped; most take 1,000 to
                                          # 5,000 cycles)
JIT_SAFE = False                          # --jit-safe
IRIX = False                              # --irix


# ── encoder (mirrors test/mips.inc) ─────────────────────────────────────────────────────────────
def r_type(rs, rt, rd, sa, fn):
    return ((rs & 31) << 21) | ((rt & 31) << 16) | ((rd & 31) << 11) | ((sa & 31) << 6) | (fn & 63)


def i_type(op, rs, rt, imm):
    return ((op & 63) << 26) | ((rs & 31) << 21) | ((rt & 31) << 16) | (imm & 0xFFFF)


R3 = dict(ADD=32, ADDU=33, SUB=34, SUBU=35, AND=36, OR=37, XOR=38, NOR=39, SLT=42, SLTU=43)
RV = dict(SLLV=4, SRLV=6, SRAV=7)
SH = dict(SLL=0, SRL=2, SRA=3)
IMM = dict(ADDI=8, ADDIU=9, SLTI=10, SLTIU=11, ANDI=12, ORI=13, XORI=14)
LD = dict(LB=32, LH=33, LWL=34, LW=35, LBU=36, LHU=37, LWR=38)
ST = dict(SB=40, SH=41, SWL=42, SW=43, SWR=46)
ALIGN = dict(LH=1, LHU=1, LW=3, SH=1, SW=3)


def NOP(): return 0
def LUI(rt, imm): return i_type(15, 0, rt, imm)
def ORI(rt, rs, imm): return i_type(13, rs, rt, imm)
def ADDIU(rt, rs, imm): return i_type(9, rs, rt, imm)
def ADDU(rd, rs, rt): return r_type(rs, rt, rd, 0, 33)
def XOR(rd, rs, rt): return r_type(rs, rt, rd, 0, 38)
def SW(rt, base, off): return i_type(43, base, rt, off)
def LW(rt, base, off): return i_type(35, base, rt, off)
def JR(rs): return r_type(rs, 0, 0, 0, 8)
def MFC0(rt, rd): return (16 << 26) | (0 << 21) | (rt << 16) | (rd << 11)
def MTC0(rt, rd): return (16 << 26) | (4 << 21) | (rt << 16) | (rd << 11)
def RFE(): return (16 << 26) | (16 << 21) | 16
def TLBWR(): return (16 << 26) | (16 << 21) | 6
def TLBWI(): return (16 << 26) | (16 << 21) | 2
def TLBP(): return (16 << 26) | (16 << 21) | 8
def TLBR(): return (16 << 26) | (16 << 21) | 1
def BGTZ(rs, off): return i_type(7, rs, 0, off)
def BEQ(rs, rt, off): return i_type(4, rs, rt, off)
def LI(rt, v): return [LUI(rt, (v >> 16) & 0xFFFF), ORI(rt, rt, v & 0xFFFF)]
def AND(rd, rs, rt): return r_type(rs, rt, rd, 0, 36)
def CFC1(rt, fs): return (17 << 26) | (2 << 21) | (rt << 16) | (fs << 11)
def CTC1(rt, fs): return (17 << 26) | (6 << 21) | (rt << 16) | (fs << 11)
def MFC1(rt, fs): return (17 << 26) | (0 << 21) | (rt << 16) | (fs << 11)
def MTC1(rt, fs): return (17 << 26) | (4 << 21) | (rt << 16) | (fs << 11)
def FPOP(fmt, fn, fd, fs, ft): return (17 << 26) | (fmt << 21) | (ft << 16) | (fs << 11) | (fd << 6) | fn
CU1 = 0x20000000


# R3010 operations as (fmt, funct): every implemented one, weighted by how interesting it is
FP_OPS = [(f, fn) for f in (16, 17) for fn in (0, 1, 2, 3, 0, 1, 2, 3, 5, 6, 7)] + \
         [(17, 32), (20, 32), (16, 33), (20, 33), (16, 36), (17, 36)] * 2 + \
         [(f, 48 + c) for f in (16, 17) for c in range(16)]
# single and double special values
S_VALS = [0x00000000, 0x80000000, 0x3F800000, 0xBF800000, 0x7F800000, 0xFF800000, 0x7F7FFFFF,
          0xFF7FFFFF, 0x00800000, 0x80800000, 0x00000001, 0x807FFFFF, 0x00400000, 0x7FBFFFFF,
          0x7FC00000, 0xFFFFFFFF, 0x7F800001, 0x3F000000, 0x4B000000, 0x4F000000, 0xCF000000,
          0x4EFFFFFF, 0x3FFFFFFF, 0x00FFFFFF, 0x01000000, 0x7F000000, 0x40490FDB, 0x3EAAAAAB]
D_VALS = [0x0000000000000000, 0x8000000000000000, 0x3FF0000000000000, 0xBFF0000000000000,
          0x7FF0000000000000, 0xFFF0000000000000, 0x7FEFFFFFFFFFFFFF, 0x0010000000000000,
          0x8010000000000000, 0x0000000000000001, 0x000FFFFFFFFFFFFF, 0x7FF7FFFFFFFFFFFF,
          0x7FF8000000000000, 0x7FF0000000000001, 0x3FE0000000000000, 0x41DFFFFFFFC00000,
          0xC1E0000000000000, 0x41E0000000000000, 0xC1E0000000200000, 0x47EFFFFFE0000000,
          0x47EFFFFFF0000000, 0x3810000000000000, 0x380FFFFFF0000000, 0x36A0000000000000,
          0x400921FB54442D18, 0x3FD5555555555555, 0x3FF0000000000001, 0x4330000000000000]


def fval(rng):
    """a 32-bit word worth putting in an FGR: a single, half of a double, or noise"""
    r = rng.random()
    if r < 0.35:
        return rng.choice(S_VALS)
    if r < 0.7:
        d = rng.choice(D_VALS)
        if rng.random() < 0.3:
            d ^= rng.getrandbits(3)                      # near the special value
        return (d >> 32) if rng.random() < 0.5 else d & M32
    if r < 0.8:
        return rng.randrange(-1000, 1000) & M32          # integers for CVT.x.W
    e = rng.choice([1, 2, 100, 126, 127, 128, 150, 253, 254])
    return (rng.getrandbits(1) << 31) | (e << 23) | rng.getrandbits(23)


def fgr_init(rng):
    """32 FGRs: even/odd pairs mostly hold real doubles, so D operations see sensible values"""
    f = [fval(rng) for _ in range(32)]
    for i in range(0, 32, 2):
        if rng.random() < 0.5:
            d = rng.choice(D_VALS)
            if rng.random() < 0.3:
                d ^= rng.getrandbits(2)
            f[i], f[i + 1] = d & M32, d >> 32
    return f


# ── images ──────────────────────────────────────────────────────────────────────────────────────
def build_image(name, cfg, segments, init_regs, init_status, memchecks=(), init_pc=CODE_VA):
    """segments: list of (pa, [words]).  Returns an rm.Image with no expectations yet."""
    hdr = bytearray(rm.HDR)
    hdr[0:4] = b'R3KT'
    struct.pack_into('<I', hdr, 4, 2)
    nm = name.encode()[:55]
    hdr[8:8 + len(nm)] = nm
    for k, v in dict(dict(fcr0=0x330, fpint=3), **cfg).items():
        struct.pack_into('<I', hdr, rm.IMG_FIELDS[k], v & M32)
    struct.pack_into('<I', hdr, rm.IMG_FIELDS['init_pc'], init_pc)
    struct.pack_into('<I', hdr, rm.IMG_FIELDS['init_status'], init_status)
    struct.pack_into('<32I', hdr, 128, *[v & M32 for v in init_regs])
    body = bytearray()
    seg_table = []
    off = rm.HDR
    for pa, words in segments:
        data = struct.pack('<%dI' % len(words), *[w & M32 for w in words])
        seg_table.append((pa, len(data), off + len(body)))
        body += data
    mem_table = []
    for pa, words in memchecks:
        data = struct.pack('<%dI' % len(words), *[w & M32 for w in words])
        mem_table.append((pa, len(data), off + len(body)))
        body += data
    tables_off = off + len(body)
    tables = bytearray()
    for e in seg_table:
        tables += struct.pack('<3I', *e)
    mem_off = tables_off + len(tables)
    for e in mem_table:
        tables += struct.pack('<3I', *e)
    struct.pack_into('<I', hdr, rm.IMG_FIELDS['nseg'], len(seg_table))
    struct.pack_into('<I', hdr, rm.IMG_FIELDS['seg_off'], tables_off)
    struct.pack_into('<I', hdr, rm.IMG_FIELDS['nmem'], len(mem_table))
    struct.pack_into('<I', hdr, rm.IMG_FIELDS['mem_off'], mem_off)
    return rm.Image(bytes(hdr + body + tables))


def fill_expectations(img, data_pa, data_words):
    """Run the reference model and store everything it ended with as the expectation."""
    m, cpu = rm.run_image(img)
    if not m.halted:
        return None
    d = img.data
    if cpu.pstores == 0:
        # no cached partial store ran: the expectations hold for either build
        struct.pack_into('<I', d, rm.IMG_FIELDS['flags'], img.flags & ~6)
    struct.pack_into('<I', d, rm.IMG_FIELDS['exp_flags'],
                     rm.EXP_REGS | rm.EXP_HILO | rm.EXP_CYCLES | rm.EXP_INSTRET | rm.EXP_HALT | rm.EXP_COP0 |
                     rm.EXP_FGR | rm.EXP_FCR31)
    struct.pack_into('<I', d, rm.IMG_FIELDS['exp_fgr_mask'], 0xFFFFFFFF)
    struct.pack_into('<32I', d, 648, *cpu.fgr)
    struct.pack_into('<I', d, rm.IMG_FIELDS['exp_fcr31'], cpu.fcr31)
    struct.pack_into('<I', d, rm.IMG_FIELDS['exp_reg_mask'], 0xFFFFFFFE)
    struct.pack_into('<32I', d, 272, *cpu.regs[:32])
    struct.pack_into('<I', d, rm.IMG_FIELDS['exp_hi'], cpu.hi)
    struct.pack_into('<I', d, rm.IMG_FIELDS['exp_lo'], cpu.lo)
    struct.pack_into('<I', d, rm.IMG_FIELDS['exp_cycles'], m.halt_cycle)
    struct.pack_into('<I', d, rm.IMG_FIELDS['exp_instret'], cpu.instret)
    struct.pack_into('<I', d, rm.IMG_FIELDS['exp_halt'], m.halt_code)
    # COP0: everything but Random (not stored by the models) and PRId
    mask = (1 << rm.INDEX) | (1 << rm.ENTRYLO) | (1 << rm.CONTEXT) | (1 << rm.BADVADDR) | \
           (1 << rm.ENTRYHI) | (1 << rm.STATUS) | (1 << rm.CAUSE) | (1 << rm.EPC)
    if IRIX:
        mask = (1 << rm.INDEX) | (1 << rm.STATUS) | (1 << rm.CAUSE)
    struct.pack_into('<I', d, rm.IMG_FIELDS['exp_cop0_mask'], mask)
    struct.pack_into('<16I', d, 420, *cpu.cop0)
    # the data area: patch the memcheck data with the final RAM
    for i in range(img.nmem):
        pa, size, off = struct.unpack_from('<3I', d, img.mem_off + 12 * i)
        words = m.ram[pa // 4:pa // 4 + size // 4]
        struct.pack_into('<%dI' % len(words), d, off, *words)
    return m, cpu


# ── program generator ───────────────────────────────────────────────────────────────────────────
INTERESTING = [0, 1, 2, 0x7FFFFFFF, 0x80000000, 0xFFFFFFFF, 0xFFFFFFFE, 0x0000FFFF, 0xFFFF0000,
               0x00008000, 0xFFFF8000, 0x55555555, 0xAAAAAAAA, 31, 32, 33]


def rval(rng):
    r = rng.random()
    if r < 0.3:
        return rng.choice(INTERESTING)
    if r < 0.5:
        return rng.randrange(-64, 64) & M32
    return rng.getrandbits(32)


class Gen:
    def __init__(self, rng, profile, tlb, fp_irq=False, swap=False, fast=False):
        self.rng = rng
        self.profile = profile
        self.tlb = tlb
        self.fp_irq = fp_irq              # trapping R3010 operations take Int: not in delay slots
        self.fast = fast                  # --fast: no pipeline or cache hazards (see FAST below)
        w = dict(alu=25, imm=20, shift=8, load=15, store=10, md=6, branch=8, jump=3, exc=2, cop0=2,
                 fpu=0, fmove=0, swap=1 if swap else 0)
        if profile in ('mixed', 'exc'):
            w.update(fpu=2, fmove=1)
        if profile == 'alu':
            w.update(load=0, store=0, md=2, exc=0, cop0=0)
        elif profile == 'mem':
            w.update(load=40, store=30, alu=10, imm=10)
        elif profile == 'md':
            w.update(md=30)
        elif profile == 'exc':
            w.update(exc=15, cop0=5)
        elif profile == 'fpu':
            w.update(fpu=40, fmove=20, alu=10, imm=8, load=5, store=5, md=2, exc=1)
        if IRIX:
            w.update(asid=3)
        self.kinds = [k for k in w for _ in range(w[k])]

    def reg(self):
        return self.rng.choice(WRITABLE)

    def src(self):
        r = self.rng.randrange(32)
        return 0 if IRIX and r in (R['k0'], R['k1']) else r       # (k1: the last refill's EPC)

    def mem_base(self):
        # cached or uncached view of the data area (in the tlb profile: a mapped view too)
        if self.fast:
            return R['s7']                # FAST: one view only (no stale lines)
        bases = [R['s7'], R['s7'], R['s7'], R['s6']]
        return self.rng.choice(bases)

    def simple(self, allow_exc=True, slot=False):
        """One instruction that is not a branch (it may sit in a delay slot); a list of words.
        FAST: an instruction whose result has a delay (loads, MFC0, the R3010's moves) is
        followed by a NOP and never sits in a delay slot, and neither does an R3010 operation
        (a branch's target must not be the instruction after a compare's: see body)."""
        rng = self.rng
        while True:
            kind = rng.choice(self.kinds)
            if kind in ('branch', 'jump'):
                continue
            if kind == 'exc' and not allow_exc:
                continue
            if self.fast and slot and kind in ('load', 'fmove', 'cop0', 'fpu', 'asid'):
                continue
            break
        w = self.simple_kind(kind, allow_exc)
        if self.fast and kind in ('load', 'fmove', 'cop0'):
            w = w + [NOP()]
        return w

    def simple_kind(self, kind, allow_exc):
        rng = self.rng
        if kind == 'alu':
            if rng.random() < 0.8:
                n = rng.choice(list(R3))
                if not allow_exc and n in ('ADD', 'SUB'):
                    n = n + 'U'
                return [r_type(self.src(), self.src(), self.reg(), 0, R3[n])]
            n = rng.choice(list(RV))
            return [r_type(self.src(), self.src(), self.reg(), 0, RV[n])]
        if kind == 'imm':
            n = rng.choice(list(IMM) + ['LUI'])
            if n == 'LUI':
                return [LUI(self.reg(), rng.getrandbits(16))]
            if not allow_exc and n == 'ADDI':
                n = 'ADDIU'
            return [i_type(IMM[n], self.src(), self.reg(), rng.getrandbits(16))]
        if kind == 'shift':
            n = rng.choice(list(SH))
            return [r_type(0, self.src(), self.reg(), rng.randrange(32), SH[n])]
        if kind == 'load':
            n = rng.choice(list(LD))
            off = rng.randrange(0, DATA_SIZE)
            if not (allow_exc and rng.random() < 0.05):
                off &= ~ALIGN.get(n, 0)
            return [i_type(LD[n], self.mem_base(), self.reg(), off)]
        if kind == 'store':
            n = rng.choice(list(ST))
            off = rng.randrange(0, DATA_SIZE)
            if not (allow_exc and rng.random() < 0.05):
                off &= ~ALIGN.get(n, 0)
            return [i_type(ST[n], self.mem_base(), self.src(), off)]
        if kind == 'md':
            r = rng.random()
            if r < 0.4:
                fn = rng.choice([24, 25, 26, 27])           # MULT MULTU DIV DIVU
                return [r_type(self.src(), self.src(), 0, 0, fn)]
            if r < 0.85:
                fn = rng.choice([16, 18])                   # MFHI MFLO
                return [r_type(0, 0, self.reg(), 0, fn)]
            fn = rng.choice([17, 19])                       # MTHI MTLO
            return [r_type(self.src(), 0, 0, 0, fn)]
        if kind == 'exc':
            r = rng.random()
            if r < 0.3:
                return [r_type(0, 0, 0, 0, 12) | (rng.getrandbits(20) << 6)]    # SYSCALL
            if r < 0.5:
                return [r_type(0, 0, 0, 0, 13) | (rng.getrandbits(20) << 6)]    # BREAK
            if r < 0.7:
                return [rng.choice([0x5C000000, 0x7C000000, 0xE0000000, 0xC0000000]) | rng.getrandbits(21)]  # RI
            if r < 0.85:
                return [(19 << 26) | (rng.getrandbits(26))]  # COP3: CpU (CU3 clear)
            return [r_type(self.src(), self.src(), self.reg(), 0, rng.choice([32, 34]))]  # ADD/SUB
        if kind == 'fpu':
            fr = lambda: rng.randrange(32)
            if rng.random() < 0.03 and (allow_exc or not self.fp_irq):
                # unimplemented: other formats / functions (always Cause.E)
                return [FPOP(rng.choice([16, 17, 20, 21, 18, rng.randrange(16, 32)]),
                             rng.choice([4, 8, 15, 32, 34, 37, 40, rng.randrange(64)]), fr(), fr(), fr())]
            fmt, fn = rng.choice(FP_OPS)
            if not allow_exc and self.fp_irq and fn not in (5, 6, 7):
                fn = rng.choice([5, 6, 7])                  # never traps
                fmt = rng.choice([16, 17])
            return [FPOP(fmt, fn, fr(), fr(), fr())]
        if kind == 'fmove':
            r = rng.random()
            f = rng.randrange(32)
            if r < 0.25:
                return [MTC1(self.src(), f)]
            if r < 0.45:
                return [MFC1(self.reg(), f)]
            if r < 0.6:
                off = rng.randrange(0, DATA_SIZE) & ~3
                if allow_exc and rng.random() < 0.05:
                    off |= rng.randrange(1, 4)
                return [i_type(49, self.mem_base(), f, off)]          # LWC1
            if r < 0.72:
                off = rng.randrange(0, DATA_SIZE) & ~3
                if allow_exc and rng.random() < 0.05:
                    off |= rng.randrange(1, 4)
                return [i_type(57, self.mem_base(), f, off)]          # SWC1
            if r < 0.88:
                fs = rng.choice([31, 31, 31, 0, rng.randrange(32)])
                return [CFC1(self.reg(), 0 if JIT_SAFE else fs)]
            # CTC1 from a register that may hold anything: RM, enables, Cause (FpInt!) change
            return [CTC1(self.src(), rng.choice([31, 31, 31, rng.randrange(32)]))]
        if kind == 'swap':
            # MTC0 Status from gp (Status | SwC) or sp (Status): caches swapped or not
            return [MTC0(rng.choice([R['gp'], R['sp']]), rm.STATUS)]
        if kind == 'asid':
            # another address space with the same pages: everything misses again.  gp and sp hold two
            # ASIDs' EntryHi, r0 a third.  The page the code is in misses at some instruction after
            # the MTC0 on the R3000, on the fast cores at the next fetch that isn't in a row: SYSCALL
            return [MTC0(rng.choice([R['gp'], R['sp'], 0]), rm.ENTRYHI), NOP(), NOP(), NOP(), 0x0000000C, NOP()]
        if kind == 'cop0':
            r = rng.random()
            if r < 0.6:
                regs = [rm.STATUS, rm.CAUSE, rm.EPC, rm.PRID, rm.RANDOM, rm.BADVADDR, rm.CONTEXT, rm.ENTRYHI]
                if self.fast:
                    regs.remove(rm.RANDOM)  # FAST: Random counts cycles
                    regs.remove(rm.STATUS)  # FAST: Status.CM isn't modelled
                if IRIX:
                    regs = [rm.PRID]
                return [MFC0(self.reg(), rng.choice(regs))]
            # write the software interrupt bits: harmless, IEc is 0
            return [MTC0(self.src(), rm.CAUSE)]
        raise AssertionError(kind)

    def body(self, n):
        """A list of 'items': ('w', word) or ('br', kind, ...) resolved by layout()."""
        rng = self.rng
        items = []
        while len(items) < n:
            kind = rng.choice(self.kinds)
            if kind == 'branch' and len(items) < n - 8:
                skip = rng.randrange(0, 5)
                if self.fast and self.profile == 'fpu':
                    # FAST: C reaches BC1T/F 2 cycles after a compare on the R3000; the fast
                    # core has it at once
                    items += [('w', NOP()), ('w', NOP())]
                items.append(('br', skip, rng.random()))
                for w in self.simple(allow_exc=False, slot=True):     # delay slot
                    items.append(('w', w))
            elif kind == 'jump' and len(items) < n - 10:
                skip = rng.randrange(0, 5)
                items.append(('jmp', skip, rng.random(), self.reg()))
            else:
                for w in self.simple():
                    items.append(('w', w))
        return items

    def layout(self, items, base_va):
        """Expand branch/jump items into words.  Targets are relative item indices."""
        rng = self.rng
        # first pass: sizes
        sizes = []
        for it in items:
            if it[0] == 'jmp':
                sizes.append(4)                               # LI (2) + JR/JALR + delay slot
            else:
                sizes.append(1)
        addr = []
        a = base_va
        for s in sizes:
            addr.append(a)
            a += 4 * s
        end = a
        words = []
        for i, it in enumerate(items):
            if it[0] == 'w':
                words.append(it[1])
            elif it[0] == 'br':
                # target: skip `skip` items after the delay slot
                t = min(i + 2 + it[1], len(items))
                target = addr[t] if t < len(items) else end
                off = (target - (addr[i] + 4)) >> 2
                x = it[2]
                rs, rt = self.src(), self.src()
                if x < 0.25:
                    w = i_type(4, rs, rt, off)                # BEQ
                elif x < 0.45:
                    w = i_type(5, rs, rt, off)                # BNE
                elif x < 0.55:
                    w = i_type(6, rs, 0, off)                 # BLEZ
                elif x < 0.65:
                    w = i_type(7, rs, 0, off)                 # BGTZ
                elif x < 0.75:
                    w = i_type(1, rs, 0, off)                 # BLTZ
                elif x < 0.85:
                    w = i_type(1, rs, 1, off)                 # BGEZ
                elif x < 0.92:
                    w = i_type(1, rs, 16, off)                # BLTZAL
                else:
                    w = i_type(1, rs, 17, off)                # BGEZAL
                if self.profile == 'fpu' and self.rng.random() < 0.4:
                    w = i_type(17, 8, self.rng.getrandbits(1), off)   # BC1F / BC1T
                words.append(w)
            else:  # jmp: LI r, target ; JR r / JALR rd, r / J / JAL ; delay
                t = min(i + 1 + it[1], len(items))
                target = addr[t] if t < len(items) else end
                r = it[3]
                if r == 0:
                    r = R['t9']
                x = it[2]
                words += LI(r, target)
                if x < 0.35:
                    words.append(JR(r))
                elif x < 0.6:
                    words.append(r_type(r, 0, self.reg(), 0, 9))   # JALR rd, r
                elif x < 0.8:
                    words.append((2 << 26) | ((target >> 2) & 0x03FFFFFF))   # J
                else:
                    words.append((3 << 26) | ((target >> 2) & 0x03FFFFFF))   # JAL
                words += self.simple(allow_exc=False, slot=True)[:1]
        assert len(words) == (end - base_va) // 4
        return words


def handler_words(fp=False):
    """general exception vector at 0x80000080: accumulate Cause into s5 and BadVAddr into s4,
    resume at EPC + 4 (exception generating instructions never sit in delay slots).

    fp: also clear FCR31.Cause, which releases FpInt (else an R3010 trap with interrupts on
    would interrupt every instruction after it), and resume an *interrupt* at EPC + 4 only if
    EPC holds an R3010 operation (a precise FP trap: skip it, like a kernel emulating it);
    any other interrupted instruction (FpInt raised by a CTC1) is resumed at EPC itself."""
    clear = []
    if fp:
        clear = [CFC1(R['k0'], 31), LUI(R['k1'], 0xFFFC), ORI(R['k1'], R['k1'], 0x0FFB if JIT_SAFE else 0x0FFF),
                 AND(R['k0'], R['k0'], R['k1']), CTC1(R['k0'], 31)]
    w = clear + [
        MFC0(R['k0'], rm.CAUSE),
        NOP(),                                  # MFC0 delay slot
        ADDU(R['s5'], R['s5'], R['k0']),
        MFC0(R['k0'], rm.BADVADDR),
        NOP(),
        XOR(R['s4'], R['s4'], R['s5'] if IRIX else R['k0']),
    ]
    if IRIX:
        w = IRIX_DOUBLE + w + IRIX_DROP
    w += [
        MFC0(R['k0'], rm.EPC),
        NOP(),
    ]
    if fp:
        w += [
            MFC0(R['k1'], rm.CAUSE),
            NOP(),
            i_type(12, R['k1'], R['k1'], 0x7C),         # ANDI k1, ExcCode
            i_type(5, R['k1'], 0, 7),                   # BNE k1, zero, plus4  (not Int)
            NOP(),
            LW(R['k1'], R['k0'], 0),                    # the interrupted instruction
            NOP(),
            r_type(0, R['k1'], R['k1'], 25, 2),         # SRL k1, k1, 25: opcode | rs[4]
            ADDIU(R['k1'], R['k1'], (-35) & 0xFFFF),    # 35 = COP1 operation
            i_type(5, R['k1'], 0, 2),                   # BNE k1, zero, resume
            NOP(),
        ]
    w += [
        ADDIU(R['k0'], R['k0'], 4),                     # plus4
        JR(R['k0']),                                    # resume
        RFE(),
    ]
    return w


# IRIX 5.3's UTLB vectors, of its MP and its UP kernels (sys/irixfix.asm irix_refill)
IRIX_MP = [0x10000002, 0x401a2000, 0x03600008, 0x401b7000, 0x8f5a0000, 0, 0x409a1000, 0, 0x42000006,
           0x03600008, 0x42000010]
IRIX_UP = [0x401a2000, 0x401b7000, 0x8f5a0000, 0, 0x409a1000, 0, 0x42000006, 0x03600008, 0x42000010]


# --irix: the general vector's start.  A miss of the refill handler's own load (EPC in the UTLB vector; k1 =
# the program's EPC, as IRIX's handler leaves it) maps the page table's page, in entry 1 or 2, and returns
# to the program, which misses again.  Anything else goes on at IRIX_DOUBLE's end.
IRIX_DOUBLE = [
    MFC0(R['k0'], rm.EPC),
    NOP(),
    r_type(0, R['k0'], R['k0'], 1, 0),              # SLL k0, k0, 1
    r_type(0, R['k0'], R['k0'], 8, 2),              # SRL k0, k0, 8
    i_type(5, R['k0'], 0, 19),                      # BNE k0, zero, the end
    NOP(),
    MFC0(R['k0'], rm.BADVADDR),
    NOP(),
    r_type(0, R['k0'], R['k0'], 12, 2),             # SRL k0, k0, 12
    i_type(12, R['k0'], R['k0'], 0x3F),             # ANDI: the page table's page n (1 or 2)
    ORI(R['k0'], R['k0'], 0x200),
    r_type(0, R['k0'], R['k0'], 12, 0),             # SLL k0, k0, 12: pa 0x200000 + n pages
    ORI(R['k0'], R['k0'], 0x700),
    MTC0(R['k0'], rm.ENTRYLO),
    r_type(0, R['k0'], R['k0'], 4, 2),              # SRL k0, k0, 4: n in bits 13:8
    i_type(12, R['k0'], R['k0'], 0x3F00),           # ANDI
    MTC0(R['k0'], rm.INDEX),
    NOP(),
    TLBWI(),
    NOP(),
    RFE(),
    NOP(),
    JR(R['k1']),
    RFE(),
]
# ... and every other exception throws the page table's entries out (VPNs of kseg0 match nothing)
IRIX_DROP = [
    MFC0(R['k1'], rm.ENTRYHI),
    NOP(),
    i_type(12, R['k1'], R['k1'], 0xFC0),            # ANDI: the ASID stays
    LUI(R['k0'], 0x8000),
    r_type(R['k1'], R['k0'], R['k1'], 0, 37),       # OR
    MTC0(R['k1'], rm.ENTRYHI),
    ORI(R['k0'], 0, 1 << 8),
    MTC0(R['k0'], rm.INDEX),
    NOP(),
    TLBWI(),
    NOP(),
    ADDIU(R['k1'], R['k1'], 0x1000),
    MTC0(R['k1'], rm.ENTRYHI),
    ORI(R['k0'], 0, 2 << 8),
    MTC0(R['k0'], rm.INDEX),
    NOP(),
    TLBWI(),
    NOP(),
]


def refill_words(fast=False):
    # UTLB refill handler at 0x80000000, the classic R3000 one: the PTE is at Context
    if fast:
        # FAST: TLBWR's slot is Random, which counts cycles, so the two cores would evict
        # different entries.  Every page has a slot of its own instead: (VPN + VPN >> 7) mod 64,
        # 8 and up for the code (VPN 0x400 ...), 16 and up for the data (0x800 ...).  (Until
        # 2026-12-23 it was 8 + VPN mod 16, one slot for both: they evicted each other for ever,
        # and every such program was skipped.)  Context holds BadVPN << 2; Index is bits 13:8.
        return [
            MFC0(R['k0'], rm.CONTEXT),
            NOP(),
            r_type(0, R['k0'], R['k1'], 2, 2),          # SRL k1, k0, 2
            r_type(0, R['k0'], R['k0'], 9, 2),          # SRL k0, k0, 9
            ADDU(R['k1'], R['k1'], R['k0']),
            i_type(12, R['k1'], R['k1'], 63),           # ANDI k1, k1, 63
            r_type(0, R['k1'], R['k1'], 8, 0),          # SLL k1, k1, 8
            MTC0(R['k1'], rm.INDEX),
            MFC0(R['k0'], rm.CONTEXT),
            NOP(),
            LW(R['k0'], R['k0'], 0),
            NOP(),
            MTC0(R['k0'], rm.ENTRYLO),
            MFC0(R['k1'], rm.EPC),
            NOP(),
            TLBWI(),
            JR(R['k1']),
            RFE(),
        ]
    return [
        MFC0(R['k0'], rm.CONTEXT),
        MFC0(R['k1'], rm.EPC),
        LW(R['k0'], R['k0'], 0),
        NOP(),
        MTC0(R['k0'], rm.ENTRYLO),
        NOP(),
        TLBWR(),
        JR(R['k1']),
        RFE(),
    ]


TLB_CODE_VA = 0x00400000
TLB_DATA_VA = 0x00800000
IRIX_PTE_BASE = 0xC0000000     # --irix: in kseg2, mapped by entry 0 (and 1: the data's PTEs, a page on)
PTE_BASE = 0x80200000          # Context.PTEBase: the page table lives in kseg0 at pa 0x200000
ASID = 5


def make_tlb_test(seed, index, length, fast=False):
    """Code and data in kuseg, mapped by non-global entries of ASID 5, every TLB miss handled
    by the refill handler (TLBWR at Random).  Data is also reachable through kseg0 (s6), so both
    mapped and unmapped accesses hit the same physical lines."""
    rng = random.Random((seed << 20) ^ index ^ 0x5A5A5)
    cfg = dict(ram_size=0x400000,
               icache_size=rng.choice([0x1000, 0x4000, 0x10000]),
               dcache_size=rng.choice([0x1000, 0x10000]),
               irefill=rng.choice([1, 4, 8, 32]), drefill=rng.choice([1, 4]),
               rd_lat=rng.randrange(1, 13), rd_word=1, wr_lat=rng.randrange(1, 9),
               mult_cycles=12, div_cycles=35, max_cycles=MAX_CYCLES, init_pins=0, prid=0x230,
               flags=rng.choice([0, 1]) | (rng.choice([1, 2]) << 1))   # streaming; partial store build
    swap = rng.random() < 0.5 and not fast
    g = Gen(rng, 'mixed', True, swap=swap, fast=fast)
    items = g.body(length)
    code_pa = 0x10000
    body = g.layout(items, TLB_CODE_VA + 4 * 3)
    loop = rng.randrange(1, 4)
    code = [ORI(R['s3'], 0, loop), NOP(), NOP()] + body
    back = (TLB_CODE_VA + 12) - (TLB_CODE_VA + 4 * (len(code) + 1) + 4)
    code += [ADDIU(R['s3'], R['s3'], 0xFFFF), BGTZ(R['s3'], (back >> 2) & 0xFFFF), NOP()]
    if IRIX:                      # an ASID of its own, the code's miss, the data's, an exception (SYSCALL)
        code += [ORI(R['k0'], 0, 9 << 6), MTC0(R['k0'], rm.ENTRYHI), NOP(), NOP(), NOP(), 0x0000000C, NOP(),
                 LW(R['t0'], R['s7'], 4), NOP(), 0x0000000C, NOP()]
    code += [LUI(R['k1'], 0xBF00), SW(0, R['k1'], 0), BEQ(0, 0, 0xFFFF), NOP()]
    # page table: code pages and the two data pages, valid + dirty, non-global; one data page
    # uncached (N) at random
    ptes = {}
    npages = (len(code) * 4 + 0xFFF) // 0x1000
    for i in range(npages):
        ptes[(TLB_CODE_VA >> 12) + i] = (code_pa + 0x1000 * i) | 0x600
    unc = rng.choice([None, 0, 1])
    if fast:
        unc = None                    # FAST: s6 (kseg0) and s7 both cached: no stale lines
    for i in range(2):
        ptes[(TLB_DATA_VA >> 12) + i] = (DATA_PA + 0x1000 * i) | 0x600 | (0x800 if unc == i else 0)
    vpns = sorted(ptes)
    lo, hi = vpns[0], vpns[-1]
    table = [0] * (hi - lo + 1)
    for v, pte in ptes.items():
        table[v - lo] = pte
    table_pa = (PTE_BASE & 0x1FFFFFFF) + 4 * lo
    # prologue in kseg0: ASID, Context.PTEBase, then jump to the mapped code
    pro = [LUI(R['k0'], 0), ORI(R['k0'], R['k0'], ASID << 6), MTC0(R['k0'], rm.ENTRYHI),
           LUI(R['k0'], PTE_BASE >> 16), MTC0(R['k0'], rm.CONTEXT), NOP(), NOP()]
    pro += LI(R['k0'], TLB_CODE_VA) + [JR(R['k0']), NOP()]
    refill = refill_words(fast)
    if IRIX:
        refill = rng.choice([IRIX_MP, IRIX_UP])
        # the page table's own page, global, at kseg2: VPNs 0 to 0x3ff are its first page's, 0x400 (the code)
        # the second's, 0x800 (the data) the third's: entries 1 and 2
        table_pa = 0x200000 + 4 * lo
        pro = []
        for i in (1, 2):
            pro += LI(R['k0'], IRIX_PTE_BASE + 0x1000 * i) + [MTC0(R['k0'], rm.ENTRYHI)]
            pro += LI(R['k0'], (0x200000 + 0x1000 * i) | 0x700) + [MTC0(R['k0'], rm.ENTRYLO)]
            pro += [ORI(R['k0'], 0, i << 8), MTC0(R['k0'], rm.INDEX), NOP(), TLBWI(), NOP()]
        pro += [ORI(R['k0'], 0, ASID << 6), MTC0(R['k0'], rm.ENTRYHI),
                LUI(R['k0'], IRIX_PTE_BASE >> 16), MTC0(R['k0'], rm.CONTEXT), NOP(), NOP()]
        pro += LI(R['k0'], TLB_CODE_VA) + [JR(R['k0']), NOP()]
    data = [rval(rng) for _ in range(DATA_SIZE // 4)]
    regs = [0] * 32
    for r in range(1, 32):
        regs[r] = rval(rng)
    for r in ('s3', 's4', 's5', 'k0', 'k1'):
        regs[R[r]] = 0
    regs[R['gp']], regs[R['sp']] = (ST_SWC, 0) if swap else (0, 0)
    if IRIX:
        regs[R['gp']], regs[R['sp']] = 6 << 6, 7 << 6
    regs[R['s7']] = TLB_DATA_VA
    regs[R['s6']] = 0x80000000 | DATA_PA
    segments = [(0x0, refill), (0x80, handler_words()), (0x1000, pro), (code_pa, code),
                (DATA_PA, data), (table_pa, table)]
    name = '%s_tlb_%d_%d' % (prefix(fast), seed, index)
    img = build_image(name, cfg, segments, regs, 0, memchecks=[(DATA_PA, data)], init_pc=0x80001000)
    r = fill_expectations(img, DATA_PA, data)
    if r is None:
        return None
    return img, r


def prefix(fast):
    return ('fastj' if JIT_SAFE else 'fast') + ('_irix' if IRIX else '') if fast else 'fuzz'


def make_test(seed, index, length, profile, fast=False):
    if profile == 'tlb':
        return make_tlb_test(seed, index, length, fast)
    rng = random.Random((seed << 20) ^ index)
    cfg = dict(ram_size=0x400000,
               icache_size=rng.choice([0x1000, 0x2000, 0x4000, 0x10000]),
               dcache_size=rng.choice([0x1000, 0x2000, 0x10000]),
               irefill=rng.choice([1, 2, 4, 8, 16, 32]),
               drefill=rng.choice([1, 1, 2, 4, 8]),
               rd_lat=rng.randrange(1, 13), rd_word=rng.choice([1, 1, 2]),
               wr_lat=rng.randrange(1, 9),
               mult_cycles=rng.choice([12, 12, rng.randrange(1, 13)]),
               div_cycles=rng.choice([35, 35, rng.randrange(1, 36)]),
               max_cycles=MAX_CYCLES, init_pins=0, prid=0x230,
               flags=rng.choice([0, 1]) | (rng.choice([1, 2]) << 1))   # streaming; partial store build
    if profile == 'mem':
        cfg.update(icache_size=0x1000, dcache_size=0x1000, rd_lat=rng.randrange(6, 16), wr_lat=rng.randrange(4, 12))
    # the R3010: usable always in the fpu profile, sometimes elsewhere (else CpU); FpInt on or not
    status = 0
    fp_irq = False
    if profile == 'fpu' or rng.random() < 0.5:
        status |= CU1
    if profile == 'fpu' and rng.random() < 0.5:
        status |= 0xFC01                                    # IM for every pin, IEc
        fp_irq = True
    cfg['fpint'] = rng.choice([3, 3, 3, 0, 5, 7])           # (7: not connected)
    fcr31 = rng.randrange(4)                                # RM
    if rng.random() < 0.5:
        fcr31 |= rng.choice([0x80, 0x100, 0x200, 0x400, 0x800, rng.getrandbits(5) << 7])
    if rng.random() < 0.3:
        fcr31 |= rng.getrandbits(5) << 2                    # Flags
    if rng.random() < 0.3:
        fcr31 |= 0x800000                                   # C
    # (not with interrupts on: an MTC0 Status commits at WB, after an interrupt taken by the
    # next instruction has pushed the KU/IE stack, and would re-enable interrupts in the handler)
    swap = rng.random() < 0.5 and not fp_irq and not fast
    g = Gen(rng, profile, False, fp_irq, swap, fast)
    items = g.body(length)
    body = g.layout(items, CODE_VA + 4 * 3)
    loop = rng.randrange(1, 4)
    code = LI(R['s3'], loop)[1:]  # (s3 starts at 0: ORI is enough)
    code = [ORI(R['s3'], 0, loop), NOP(), NOP()]
    code += body
    # loop back: s3 -= 1; if s3 > 0 goto body
    back = (CODE_VA + 12) - (CODE_VA + 4 * (len(code) + 1) + 4)
    code += [ADDIU(R['s3'], R['s3'], 0xFFFF), BGTZ(R['s3'], (back >> 2) & 0xFFFF), NOP()]
    # HALT: lui k1, 0xbf00 ; sw zero, 0(k1) ; b . ; nop
    code += [LUI(R['k1'], 0xBF00), SW(0, R['k1'], 0), BEQ(0, 0, 0xFFFF), NOP()]
    data = [rval(rng) for _ in range(DATA_SIZE // 4)]
    regs = [0] * 32
    for r in range(1, 32):
        regs[r] = rval(rng)
    regs[R['s3']] = 0
    regs[R['gp']], regs[R['sp']] = (status | ST_SWC, status) if swap else (status, status)
    regs[R['s4']] = 0
    regs[R['s5']] = 0
    regs[R['s6']] = 0xA0000000 | DATA_PA
    regs[R['s7']] = 0x80000000 | DATA_PA
    regs[R['k0']] = 0
    regs[R['k1']] = 0
    if profile == 'fpu':
        data = [fval(rng) for _ in range(DATA_SIZE // 4)]
        for r in range(1, 32):
            if r not in RESERVED and rng.random() < 0.6:
                regs[r] = fval(rng)
    segments = [(0x80, handler_words(bool(status & CU1))), (CODE_VA & 0x1FFFFFFF, code), (DATA_PA, data)]
    name = '%s_%s_%d_%d' % (prefix(fast), profile, seed, index)
    img = build_image(name, cfg, segments, regs, status, memchecks=[(DATA_PA, data)])
    struct.pack_into('<32I', img.data, 512, *fgr_init(rng))
    img.set('init_fcr31', fcr31)
    r = fill_expectations(img, DATA_PA, data)
    if r is None:
        return None
    return img, r


def main(argv):
    ap = argparse.ArgumentParser()
    ap.add_argument('outdir')
    ap.add_argument('--count', type=int, default=200)
    ap.add_argument('--seed', type=int, default=1)
    ap.add_argument('--len', type=int, default=200)
    ap.add_argument('--profile', default='mixed')
    ap.add_argument('--fast', action='store_true',
                    help='programs for r3ktest -F (the fast core): see FAST in Gen.simple')
    ap.add_argument('--jit-safe', action='store_true',
                    help='with --fast: programs for r3ktest -F -J')
    ap.add_argument('--irix', action='store_true',
                    help="with --fast --profile tlb: IRIX 5.3's refill handler, for r3ktest -F -R")
    a = ap.parse_args(argv)
    global JIT_SAFE, IRIX
    JIT_SAFE = a.jit_safe
    IRIX = a.irix
    if IRIX and not (a.fast and a.profile == 'tlb'):
        ap.error('--irix goes with --fast --profile tlb')
    os.makedirs(a.outdir, exist_ok=True)
    profiles = ['alu', 'mem', 'md', 'exc', 'mixed', 'tlb', 'fpu'] if a.profile == 'all' else [a.profile]
    made = 0
    cycles = 0
    for i in range(a.count):
        prof = profiles[i % len(profiles)]
        r = make_test(a.seed, i, a.len, prof, a.fast)
        if r is None:
            print('test %d did not halt in the reference model, skipped' % i)
            continue
        img, (m, cpu) = r
        cycles += m.halt_cycle
        with open(os.path.join(a.outdir, img.name + '.r3kt'), 'wb') as f:
            f.write(img.data)
        made += 1
    print('wrote %d images, %d reference cycles' % (made, cycles))


if __name__ == '__main__':
    main(sys.argv[1:])
