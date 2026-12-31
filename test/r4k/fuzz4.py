"""
fuzz4.py - random R4000 test programs (.r4kt, r4k/r4k.inc section 13) whose every expectation is
computed by refmodel4.py, as test/gen/fuzz.py does for the R3000.

    python fuzz4.py OUTDIR [--count N] [--seed S] [--profile P] [--len L] [--cpu r10000]

Writes OUTDIR/fuzz4_<profile>_<seed>_<i>.r4kt.  Every image checks all 31 GPRs, HI, LO, FCR31,
the 32 FPRs, every CP0 register but Random and Count, the data area, the exception log, the halt
code and the retired instruction count, so any divergence between the NASM core and the model -
a value, an exception, a cycle - fails it.

Profiles (--profile all cycles through them):
    alu     32- and 64-bit ALU operations, shifts, MULT/DIV and the D forms, HI/LO, with edge values
            (0, -1, 2^31, 2^63, values that aren't sign-extended 32-bit ones); overflow traps
    mem     every load and store width (LB..LD, LWL/LWR/LDL/LDR, SWL/SWR/SDL/SDR), LL/SC/LLD/SCD, in
            kseg0, kseg1 and (with KX) xkphys; loads from the PROM through the bus; misaligned
            addresses (AdEL/AdES)
    branch  every branch (likely forms, the AL forms, BC0), J/JAL/JR/JALR, delay slots, and now and
            then a branch in a delay slot (r4k.inc 9's rule)
    exc     Ov, Tr, Sys, Bp, RI, CpU (COP1 without CU1, COP2/COP3, LWC2...), AdEL/AdES (misaligned,
            a 32-bit-mode address that isn't sign-extended), DBE, fetch AdEL (jumps to addresses
            that aren't word aligned), TLB refill/invalid from mapped addresses
    tlb     code and data mapped through the TLB: a refill handler at 0x80000000 and an XTLB
            handler at 0x80000080 loading PTE pairs (TLBWR, or TLBWI at an index from the VPN2),
            wired entries with 16K/64K/1M/16M page masks, ASIDs (changed by the program in
            kernel mode) and global pages, read-only (Mod) and invalid pages; three variants:
            32-bit kernel, 32-bit user (UX = 0) and 64-bit user (UX = 1, xuseg data)
    fpu     every FPU operation and format (and reserved ones: E), S/D/W/L, all rounding modes,
            special values (zeros, denormals, infinities, quiet and signalling NaNs, overflow and
            underflow edges), FS on and off, enables on and off, FR = 0 and 1 (and switches),
            moves, loads, stores, CTC1 (raising FPE), C.cond with BC1T/BC1F and the likely forms
    cp0     Count/Compare with timer interrupts, software interrupts (Cause.IP1:0), the pins
            register, Status IE/IM switching, Wired/Random with TLBWR and TLBR/TLBP read back,
            EntryHi/Context/XContext/TagLo/... written and read (MTC0/DMTC0/MFC0/DMFC0), CACHE
            Index Load/Store Tag on the I, D and secondary caches, mapped loads (TLB exceptions)
    mix     a little of everything above (kernel mode, no interrupts, no branch in a delay slot)

Program shape (BEV = 0; kseg0 unless the profile maps code):
    0x80000000  TLB refill handler (tlb), else a branch to the general handler
    0x80000080  XTLB refill handler (tlb), else a branch to the general handler
    0x80000180  general handler: logs Cause, FCR31 (when CU1), EPC and BadVAddr in a 32-byte entry
                of a 4 KiB ring at gp (pa 0xff000), accumulates Cause into s5 and BadVAddr into s4;
                an interrupt clears its sources (cp0) and returns to EPC; anything else resumes at
                EPC + 8 when Cause.BD is set (past the branch and its slot), else at (EPC | 3) + 1
                (the next word: also right after a misaligned jump target); in user programs the
                final SYSCALL halts
    0x80001000  prologue (TLB setup, the switch to user mode), then the body at 0x80001400 (user:
                0x00400000, pa 0x10000): an outer loop of 1-3 passes over random items with
                forward branches only, then the halt (a store to 0x1f000000)
    pa 0x100000 8 KiB of data, seen through s7 (kseg0 or mapped), s6 (kseg1 or mapped) and sp
                (kseg0, xkphys with KX = 1, or mapped)
Reserved registers (the body never writes them): k0 k1 s3 (pass count) s4 s5 s6 s7 gp s8 (the
test machine's devices, 0xffffffffbf000000) sp.

--jit-safe (2026-11-15): the page JIT's FP operations write no FCR31 Cause and leave Inexact for
later (docs/r4k.md "COP1 in blocks"), so an FCR31 read by CFC1 differs from the model's in those
bits.  With --jit-safe the body's CFC1 reads FCR0 and the handler doesn't log FCR31: the images
for `r4ktest -J` (which compares the final FCR31 without Cause and Flags.I).  Everything else is
the same.

--ieee-safe (2026-12-22): for `r4ktest -F`, IRIX's r4k_t.fp_ieee.  Blocks then give the IEEE result where the
FPU raises E for a denormal operand or a tiny result (r4k.inc, fp_ieee), so those operations are left
out as the model's gaps are (below).  Implies --jit-safe and --chain.

--pairs (2026-12-22): each SC has its LL, for `r4ktest -M`: under threads an SC compares the word with what
the last LL read (r4k.inc 15), so one without its LL does something else there.

--no-arrays (2026-12-22): the R10000 without its caches' arrays (r4k_cache_mode), CACHE in blocks then.

--chain (2026-12-22): three operands of ten are the last FPU result, which the JIT takes from its register.

--loops (2026-12-25): bodies of nested loops, for the JIT's regions (r4k/r4kopt.asm; `r4ktest -K`): forward
branches in, out and over them, four pointers that step through the data area (the other profiles' bodies
have forward branches only, all of a program being one loop).  Combines with every profile.

--graph (2026-12-25): with --loops' pointers, bodies whose blocks have ways to any other, forwards or back
(loops with several ways in), many constants, and calls: up to four functions, by JAL or JALR of an address
from a table off $gp, some with loops of their own, some that call others and keep $ra in memory; padding
puts the pages' borders into the code.

--dying (2026-12-25): with --graph, branches (likely ones, most often) that read registers written just before
and written again where they go, most of them with a load or store in the slot: when that leaves a region,
the branch is decided again, by what is in memory for those registers.

--far (2026-12-25): with --graph, code that goes on in the next page now and then, up to eight of them: a
region of several pages that the TLB maps looks at each at its entry, and after a miss (r4kopt.asm, ko_pchk).

--cpu r10000: programs for the R10000 core (r10k/r10k.inc), computed by test/r10k/refmodel10.py.  The
profiles then have MIPS IV in them - in user programs with Status.XX at 0 and 1 - the eight conditions,
addresses of 44 and 40 bits, all of xkphys, 64 TLB entries, TLB writes that remove other entries (tlb,
kernel variant), FrameMask, the performance counters and the caches' arrays with all of CACHE's
operations.

Avoiding what r4k.inc doesn't decide: the model records a gap hit (refmodel4.py's gap list) at every
instruction whose result depends on a choice the specification doesn't make; this program replaces
those instructions with NOPs and runs the model again, so the images rely on r4k.inc's text only.
"""

import argparse
import os
import random
import sys

sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
import refmodel4 as rm
import asm4
from asm4 import encode as E

M32, M64 = rm.M32, rm.M64
R = {n: i for i, n in enumerate(rm.GPR_NAMES)}          # s8 is r30 (fp)
RESERVED = {R[n] for n in ('k0', 'k1', 's3', 's4', 's5', 's6', 's7', 'gp', 's8', 'sp')}
WRITABLE = [r for r in range(32) if r not in RESERVED]   # r0 included: its writes are dropped
AT = R['at']

KCODE_VA = 0xFFFFFFFF80001000          # prologue
KBODY_VA = 0xFFFFFFFF80001400          # body, kernel profiles (pa 0x1400)
UBODY_VA, UBODY_PA = 0x00400000, 0x10000
LOG_VA, LOG_PA = 0xFFFFFFFF800FF000, 0xFF000
DATA_PA, DATA_SIZE = 0x100000, 0x2000
PT_PA = 0x200000                       # PTE pairs, 16 bytes per (VPN2 & 0x7fff)
PROM_DATA_PA, PROM_DATA_SIZE = 0x1FC00000, 0x100
RAM_SIZE = 0x400000
DEV_VA = 0xFFFFFFFFBF000000            # halt 0, putc 4, pins 8
NOP = 0
PROFILES = ['alu', 'mem', 'branch', 'exc', 'tlb', 'fpu', 'cp0', 'mix']
JIT_SAFE = False                                        # --jit-safe (the docstring)
IEEE_SAFE = False                                       # --ieee-safe
CHAIN = False                                           # --chain
NO_ARRAYS = False                                       # --no-arrays
PAIRS = False                                           # --pairs
LOOPS = False                                           # --loops
DYING = False                                           # --dying
FAR = False                                             # --far
GRAPH = False                                           # --graph; its functions' counter, their addresses, $ra
FCOUNT, T9, RA = R['t8'], R['t9'], R['ra']
GOT_VA, GOTD_VA = 0xFFFFFFFF80103000, 0xFFFFFFFF80106000    # words and doublewords: function n & 3
STACK = DATA_SIZE + 0x10                                # (from sp: no other store goes there)
COUNTERS = [R['s0'], R['s1'], R['s2']]                  # its loops' (by depth) and its pointers: only its
POINTERS = [R['a0'], R['a1'], R['a2'], R['a3']]         # own code writes them
R10 = False                                             # --cpu r10000
PRID, FCR0, NTLB = 0x0422, 0x0500, 48
HI_MASK = 0xC00000FFFFFFE000                            # EntryHi's R and VPN2
C0_EXISTS = rm.C0_EXISTS


def use_r10000():
    global R10, PRID, FCR0, NTLB, HI_MASK, C0_EXISTS
    sys.path.append(os.path.join(os.path.dirname(os.path.abspath(__file__)), '..', 'r10k'))
    import refmodel10
    R10, PRID, FCR0, NTLB, HI_MASK = True, 0x0925, 0x0900, 64, refmodel10.VPN2_R
    C0_EXISTS = {r for r in refmodel10.C0_EXISTS if r < 32}
    C0_READ.extend([21, 22])
    C0_WRITE_ANY.extend([21, 22])
    RI_OPS.append(59)
    for fn in (1, 10, 11):                              # MOVCI, MOVZ, MOVN
        RI_FN.remove(fn)
    R3.extend(['movz', 'movn'])


LEGAL_MASKS = [0, 0x6000, 0x1E000, 0x7E000, 0x1FE000, 0x7FE000, 0x1FFE000]

# ── values ──────────────────────────────────────────────────────────────────────────────────────
INTERESTING = [0, 1, 2, 0x7FFFFFFF, 0x80000000, 0xFFFFFFFF, 0xFFFFFFFF80000000, 0x7FFFFFFFFFFFFFFF,
               0x8000000000000000, M64, M64 - 1, 0x100000000, 0xFFFF, 0xFFFFFFFFFFFF8000, 0x8000,
               31, 32, 33, 63, 64, 0x5555555555555555, 0xAAAAAAAAAAAAAAAA, 0xFFFFFFFE,
               0xFFFFFFFF7FFFFFFF, 0x0000000100000001, 0x123456789ABCDEF0]
S_VALS = [0x00000000, 0x80000000, 0x3F800000, 0xBF800000, 0x7F800000, 0xFF800000, 0x7F7FFFFF,
          0xFF7FFFFF, 0x00800000, 0x80800000, 0x00000001, 0x807FFFFF, 0x00400000, 0x7FBFFFFF,
          0x7FC00000, 0xFFFFFFFF, 0x7F800001, 0x3F000000, 0x4B000000, 0x4F000000, 0xCF000000,
          0x4EFFFFFF, 0x3FFFFFFF, 0x01000000, 0x1F800000, 0x20000000, 0x0C800000, 0x40490FDB,
          0x3EAAAAAB, 0x5EFFFFFF, 0xDF000000, 0x00FFFFFF, 0x1F000000]
D_VALS = [0x0000000000000000, 0x8000000000000000, 0x3FF0000000000000, 0xBFF0000000000000,
          0x7FF0000000000000, 0xFFF0000000000000, 0x7FEFFFFFFFFFFFFF, 0x0010000000000000,
          0x8010000000000000, 0x0000000000000001, 0x000FFFFFFFFFFFFF, 0x7FF7FFFFFFFFFFFF,
          0x7FF8000000000000, 0x7FF0000000000001, 0x3FE0000000000000, 0x41DFFFFFFFC00000,
          0xC1E0000000000000, 0x41E0000000000000, 0xC1E0000000200000, 0x47EFFFFFE0000000,
          0x47EFFFFFF0000000, 0x3810000000000000, 0x380FFFFFFFFFFFFF, 0x36A0000000000000,
          0x400921FB54442D18, 0x3FD5555555555555, 0x3FF0000000000001, 0x4330000000000000,
          0x43E0000000000000, 0xC3E0000000000000, 0x43DFFFFFFFFFFFFF, 0x2000000000000000,
          0x1FF0000000000000, 0x0020000000000000]


def rval(rng):
    """a GPR value worth computing with"""
    r = rng.random()
    if r < 0.35:
        return rng.choice(INTERESTING)
    if r < 0.5:
        return rng.randrange(-64, 64) & M64
    if r < 0.75:
        return rm.sext32(rng.getrandbits(32))
    return rng.getrandbits(64)


def fword(rng):
    """a 32-bit word worth putting in an FPU register half or memory"""
    r = rng.random()
    if r < 0.4:
        return rng.choice(S_VALS) ^ (rng.getrandbits(2) if rng.random() < 0.2 else 0)
    if r < 0.7:
        d = rng.choice(D_VALS)
        return (d >> 32) if rng.random() < 0.5 else d & M32
    if r < 0.85:
        return rng.randrange(-1000, 1000) & M32                 # integers for CVT from W
    e = rng.choice([1, 2, 30, 64, 100, 126, 127, 128, 150, 158, 190, 253, 254])
    return (rng.getrandbits(1) << 31) | (e << 23) | rng.getrandbits(23)


def fpr_value(rng):
    """a 64-bit FPR: a double, two singles, a long, or noise"""
    r = rng.random()
    if r < 0.45:
        d = rng.choice(D_VALS)
        return d ^ (rng.getrandbits(3) if rng.random() < 0.25 else 0)
    if r < 0.8:
        return (fword(rng) << 32) | fword(rng)
    if r < 0.9:
        return rng.choice([0x7FFFFFFFFFFFFFFF, 0x8000000000000000, rng.randrange(-5000, 5000) & M64,
                           1 << 53, (1 << 53) + 1, 0x0020000000000001])
    return rng.getrandbits(64)


# ════════════════════════════════════════════════════════════════════════════════════════════════
#  The body generator
# ════════════════════════════════════════════════════════════════════════════════════════════════
R3 = ['add', 'addu', 'sub', 'subu', 'and', 'or', 'xor', 'nor', 'slt', 'sltu']
R3D = ['dadd', 'daddu', 'dsub', 'dsubu']
IMMS = ['addi', 'addiu', 'slti', 'sltiu', 'andi', 'ori', 'xori']
IMMD = ['daddi', 'daddiu']
SH = ['sll', 'srl', 'sra']
SHD = ['dsll', 'dsrl', 'dsra', 'dsll32', 'dsrl32', 'dsra32']
SHV = ['sllv', 'srlv', 'srav']
SHVD = ['dsllv', 'dsrlv', 'dsrav']
MD = ['mult', 'multu', 'div', 'divu']
MDD = ['dmult', 'dmultu', 'ddiv', 'ddivu']
LOADS = {'lb': 1, 'lbu': 1, 'lh': 2, 'lhu': 2, 'lw': 4, 'lwl': 1, 'lwr': 1}
LOADSD = {'lwu': 4, 'ld': 8, 'ldl': 1, 'ldr': 1}
STORES = {'sb': 1, 'sh': 2, 'sw': 4, 'swl': 1, 'swr': 1}
STORESD = {'sd': 8, 'sdl': 1, 'sdr': 1}
TRAPS = ['tge', 'tgeu', 'tlt', 'tltu', 'teq', 'tne']
TRAPI = ['tgei', 'tgeiu', 'tlti', 'tltiu', 'teqi', 'tnei']
BR2 = ['beq', 'bne', 'beql', 'bnel']
BR1 = ['blez', 'bgtz', 'bltz', 'bgez', 'blezl', 'bgtzl', 'bltzl', 'bgezl']
BRAL = ['bltzal', 'bgezal', 'bltzall', 'bgezall']
BC0 = ['bc0f', 'bc0t', 'bc0fl', 'bc0tl']
BC1 = ['bc1f', 'bc1t', 'bc1fl', 'bc1tl']
# reserved encodings: opcodes 28-31, SPECIAL functs and REGIMM rts with no instruction
RI_OPS = [28, 29, 30, 31]
RI_FN = [1, 5, 10, 11, 14, 21, 40, 41, 53, 55, 57, 61]
RI_RT = [4, 5, 6, 7, 13, 15, 20, 21, 22, 23, 24, 31]
# CP0 registers for MFC0/DMFC0 (all real ones) and the ones the cp0 body writes with any value
C0_READ = [0, 1, 2, 3, 4, 5, 6, 8, 9, 10, 11, 12, 13, 14, 15, 16, 17, 18, 19, 20, 26, 27, 28, 29, 30,
           7, 21, 31]
C0_WRITE_ANY = [2, 3, 4, 10, 13, 14, 18, 19, 20, 26, 28, 29, 30, 7, 22, 8, 15, 27]


class Gen:
    """Random body items for one profile.  An item is ('w', word), a sequence ('seq', words: a
    li and its use, entered at its start only), a branch ('br', ...), a jump ('jmp', ...) or a
    jump to a misaligned target ('badjmp', ...); a branch in a delay slot is two 'br' items in a
    row.  layout() turns them into words with forward targets."""

    def __init__(self, rng, profile, cfg):
        self.rng = rng
        self.profile = profile
        self.cfg = cfg
        self.allow64 = cfg['allow64']           # 64-bit operations (not in 32-bit user mode)
        self.kernel = cfg['kernel']
        w = dict(alu=20, imm=15, shift=10, md=6, load=12, store=8, llsc=0, branch=8, jump=3,
                 exc=0, cop0=0, fpop=0, fmove=0, fcmp=0, badjmp=0, dbr=0, prom=0, mapped=0, asid=0)
        if profile == 'alu':
            w.update(alu=35, imm=25, shift=15, md=15, load=3, store=2, branch=4, jump=1)
        elif profile == 'mem':
            w.update(alu=8, imm=8, shift=2, md=1, load=40, store=30, llsc=6, prom=3, branch=5, jump=1)
        elif profile == 'branch':
            w.update(alu=12, imm=10, shift=3, md=2, load=4, store=3, branch=30, jump=12, dbr=3)
        elif profile == 'exc':
            w.update(exc=30, badjmp=2, mapped=4, cop0=0)
        elif profile == 'tlb':
            w.update(load=25, store=18, llsc=3, mapped=0, exc=3, asid=3 if self.kernel else 0,
                     cop0=3 if self.kernel else 0)
        elif profile == 'fpu':
            w.update(fpop=40, fmove=22, fcmp=8, alu=6, imm=5, load=3, store=3, md=1, branch=8, jump=1)
        elif profile == 'cp0':
            w.update(cop0=40, alu=10, imm=8, load=4, store=3, branch=6, jump=1, mapped=4)
        elif profile == 'mix':
            w.update(exc=6, cop0=6, fpop=6, fmove=4, fcmp=2, llsc=3, prom=1, mapped=2, badjmp=1)
        if not cfg['cu1'] or profile not in ('fpu', 'mix'):
            w.update(fpop=0, fmove=0, fcmp=0)
        if R10:
            w.update(mips4=2, tlbclash=4 if profile == 'tlb' and self.kernel else 0,
                     cachetag=5 if profile == 'cp0' else 0)
            if cfg['cu1'] and profile in ('fpu', 'mix'):
                w.update(fp4=20 if profile == 'fpu' else 4)
        if LOOPS:
            w.update(ptr=6, badjmp=0)
            w['load'] += 8
            w['store'] += 5
        if GRAPH:
            w.update(const=16)
        self.kinds = [k for k in w for _ in range(w[k])]
        self.nb = None
        self.last_fd, self.last_fmt = 0, 'd'

    # ── registers and small helpers ──
    def reg(self):
        return self.rng.choice(WRITABLE)

    def src(self):
        return self.rng.randrange(32)

    def base(self):
        if self.nb is not None:                 # (--loops: the pointer that off() took)
            r, self.nb = self.nb, None
            return r
        return self.rng.choice([R['s7'], R['s7'], R['s6'], R['sp']])

    def li(self, r, v):
        return asm4.li_words(r, v)

    def off(self, size, misalign=0.04):
        """an offset into the data area aligned to size (now and then not); --loops: a small one from a
        pointer, most often"""
        self.nb = None
        if LOOPS and self.rng.random() < 0.8:
            self.nb = self.rng.choice(POINTERS)
            o = self.rng.choice([self.rng.randrange(-4, 9), self.rng.randrange(-40, 80)]) * 8
            o += self.rng.randrange(0, 8) & ~(size - 1)
            if size > 1 and self.rng.random() < misalign / 2:
                o |= self.rng.randrange(1, size)
            return o & 0xFFFF
        o = self.rng.randrange(0, DATA_SIZE - 8)
        if size > 1:
            o &= ~(size - 1)
            if self.rng.random() < misalign:
                o |= self.rng.randrange(1, size)
        return o

    # ── one item that isn't a branch; slot: exactly one word (a delay slot) ──
    def simple(self, slot=False):
        rng = self.rng
        for _ in range(100):
            kind = rng.choice(self.kinds)
            if kind in ('branch', 'jump', 'badjmp', 'dbr'):
                continue
            words = getattr(self, 'k_' + kind)(slot)
            if words and (not slot or len(words) == 1):
                return words
        return [NOP]

    def k_alu(self, slot):
        rng = self.rng
        ops = R3 + (R3D if self.allow64 else [])
        if rng.random() < 0.3:
            ops = SHV + (SHVD if self.allow64 else [])
            n = rng.choice(ops)
            return [E(n, self.reg(), self.src(), self.src())]
        return [E(rng.choice(ops), self.reg(), self.src(), self.src())]

    def k_imm(self, slot):
        rng = self.rng
        n = rng.choice(IMMS + (IMMD if self.allow64 else []) + ['lui'])
        if n == 'lui':
            return [E('lui', self.reg(), rng.getrandbits(16))]
        imm = rng.choice([rng.getrandbits(16), rng.choice([0, 1, 0x7FFF, 0x8000, 0xFFFF, 0x7FFE])])
        return [E(n, self.reg(), self.src(), imm)]

    def k_shift(self, slot):
        rng = self.rng
        n = rng.choice(SH + (SHD if self.allow64 else []))
        return [E(n, self.reg(), self.src(), rng.choice([0, 1, 31, rng.randrange(32)]))]

    def k_md(self, slot):
        rng = self.rng
        r = rng.random()
        if r < 0.45:
            return [E(rng.choice(MD + (MDD if self.allow64 else [])), self.src(), self.src())]
        if r < 0.85:
            return [E(rng.choice(['mfhi', 'mflo']), self.reg())]
        return [E(rng.choice(['mthi', 'mtlo']), self.src())]

    def k_load(self, slot):
        ops = dict(LOADS, **(LOADSD if self.allow64 else {}))
        n = self.rng.choice(list(ops))
        return [E(n, self.reg(), self.off(ops[n]), self.base())]

    def k_store(self, slot):
        ops = dict(STORES, **(STORESD if self.allow64 else {}))
        n = self.rng.choice(list(ops))
        return [E(n, self.src(), self.off(ops[n]), self.base())]

    def k_llsc(self, slot):
        rng = self.rng
        ops = ['ll', 'sc'] + (['lld', 'scd'] if self.allow64 else [])
        n = rng.choice(ops)
        size = 8 if n in ('lld', 'scd') else 4
        if PAIRS:
            if slot:
                return None
            x, (o, b) = size == 8, (self.off(size, 0.02), self.base())
            mid = [w for _ in range(rng.randrange(3)) for w in self.k_alu(False)]
            return [E('lld' if x else 'll', self.reg(), o, b)] + mid + [E('scd' if x else 'sc', self.reg(), o, b)]
        r = self.reg() if n[0] == 'l' else rng.choice(WRITABLE)
        return [E(n, r, self.off(size, 0.02), self.base())]

    def k_prom(self, slot):
        """a load from the PROM: through bus_read (r4k.inc 12)"""
        if slot:
            return None
        n = self.rng.choice(['lw', 'lb', 'lhu', 'ld'] if self.allow64 else ['lw', 'lb', 'lhu'])
        size = {'lw': 4, 'lb': 1, 'lhu': 2, 'ld': 8}[n]
        o = self.rng.randrange(0, PROM_DATA_SIZE - 8) & ~(size - 1)
        return [E('lui', AT, 0xBFC0), E(n, self.reg(), o, AT)]

    def k_exc(self, slot):
        rng = self.rng
        r = rng.random()
        if r < 0.1:
            return [E('syscall', rng.getrandbits(20))]
        if r < 0.18:
            return [E('break', rng.getrandbits(20))]
        if r < 0.3:
            c = rng.random()
            if c < 0.4:
                return [(rng.choice(RI_OPS) << 26) | rng.getrandbits(26)]
            if c < 0.75:
                return [(rng.getrandbits(20) << 6) | rng.choice(RI_FN)]
            return [(1 << 26) | (rng.getrandbits(5) << 21) | (rng.choice(RI_RT) << 16) | rng.getrandbits(16)]
        if r < 0.42:
            return [E(rng.choice(TRAPS), self.src(), self.src(), rng.getrandbits(10))]
        if r < 0.5:
            return [E(rng.choice(TRAPI), self.src(), rng.choice([0, 1, 0xFFFF, 0x8000, rng.getrandbits(16)]))]
        if r < 0.62:
            ops = ['add', 'sub'] + (['dadd', 'dsub'] if self.allow64 else [])
            if rng.random() < 0.3:
                return [E(rng.choice(['addi'] + (['daddi'] if self.allow64 else [])), self.reg(),
                          self.src(), rng.choice([0x7FFF, 0x8000, 1, 0xFFFF]))]
            return [E(rng.choice(ops), self.reg(), self.src(), self.src())]
        if r < 0.7 and R10:                                 # COP2: CpU or RI; COP1X without a function
            if rng.random() < 0.4:
                fn = rng.choice([2, 3, 7, 10, 14, 16, 31, 34, 39, 42, 50, 58, 63])
                return [(19 << 26) | (rng.getrandbits(20) << 6) | fn]
            if rng.random() < 0.5:
                return [(18 << 26) | rng.getrandbits(26)]
            return [E(rng.choice(['lwc2', 'swc2', 'ldc2', 'sdc2']), rng.randrange(32), self.off(8), self.base())]
        if r < 0.7:
            z = rng.choice([2, 3])                          # an absent coprocessor: CpU
            c = rng.random()
            if c < 0.5:
                return [((16 + z) << 26) | rng.getrandbits(26)]
            ls = {2: ['lwc2', 'swc2', 'ldc2', 'sdc2'], 3: ['lwc3', 'swc3']}[z]
            return [E(rng.choice(ls), rng.randrange(32), self.off(8), self.base())]
        if r < 0.76 and not self.cfg['cu1']:
            return [rng.choice([E('mfc1', self.reg(), rng.randrange(32)),
                                E('add.d', rng.randrange(32), rng.randrange(32), rng.randrange(32)),
                                E('lwc1', rng.randrange(32), self.off(4), self.base())])]
        if r < 0.84:
            n = rng.choice(['lw', 'lh', 'sw', 'sh'] + (['ld', 'sd'] if self.allow64 else []))
            size = {'lw': 4, 'lh': 2, 'sw': 4, 'sh': 2, 'ld': 8, 'sd': 8}[n]
            o = (self.rng.randrange(0, DATA_SIZE - 8) & ~(size - 1)) | rng.randrange(1, size)
            return [E(n, self.reg() if n[0] == 'l' else self.src(), o, self.base())]
        if slot:
            return None
        if r < 0.92 and self.kernel:
            # a 32-bit-mode address that isn't a sign-extended 32-bit value: AdEL / AdES (in
            # 64-bit kernel mode it is xkuseg / xkphys / an address error by r4k.inc 4's table)
            n = rng.choice(['lw', 'lb', 'sw'])
            return [E('lui', AT, 0x8010), E('dsll32', AT, AT, 0), E('dsrl32', AT, AT, 0),
                    E(n, self.reg() if n[0] == 'l' else self.src(), self.off(4, 0), AT)]
        if self.kernel:
            # nothing at pa 0x1e000000: a bus error (DBE)
            n = rng.choice(['lw', 'lbu', 'ld'] if self.allow64 else ['lw', 'lbu'])
            return [E('lui', AT, 0xBE00), E(n, self.reg(), rng.randrange(0, 64) & ~7, AT)]
        return [E('syscall', 0)]

    def k_mapped(self, slot):
        """a load from a mapped address with no PTE behind it: TLB refill / invalid"""
        if slot:
            return None
        rng = self.rng
        hi = rng.choice([0xE000, 0xC000, 0x0040, 0x7FFF, 0x0000, 0x0123] if self.kernel else [0x7FFF, 0x0000, 0x0123])
        n = rng.choice(['lw', 'lbu'] if self.profile in ('cp0', 'mix') else ['lw', 'lbu', 'sw'])
        return [E('lui', AT, hi), E(n, self.reg() if n[0] == 'l' else self.src(), rng.randrange(0, 0x4000) & ~3, AT)]

    def k_asid(self, slot):
        """tlb kernel variant: switch EntryHi.ASID between the program's two"""
        if slot:
            return None
        return self.li(AT, self.rng.choice(self.cfg['asids'])) + [E('mtc0', AT, 10)]

    # ── COP0 (cp0 profile; a little in mix and tlb kernel) ──
    def k_cop0(self, slot):
        rng = self.rng
        cfg = self.cfg
        r = rng.random()
        if r < 0.2 or (cfg['profile'] == 'tlb' and r < 0.8):
            return [E(rng.choice(['mfc0', 'dmfc0']), self.reg(), rng.choice(C0_READ))]
        if slot:
            return None
        if cfg['profile'] == 'tlb':                             # TLBP only: EntryHi stays
            return [E('mtc0', 0, 0), E('tlbp'), E('mfc0', self.reg(), 0)]
        if r < 0.3:
            n = rng.choice(['mtc0', 'dmtc0'])
            reg = rng.choice(C0_WRITE_ANY)
            v = rval(rng)
            if reg == 13 and not cfg['intr']:
                v &= ~0x300                                     # no software interrupt pending
            return self.li(AT, v) + [E(n, AT, reg)]
        if r < 0.36:                                            # PageMask, Index, Wired, LLAddr
            reg = rng.choice([5, 0, 6, 17])
            v = {5: rng.choice(LEGAL_MASKS), 0: rng.randrange(NTLB),
                 6: rng.choice([0, 1, 8, 20, NTLB - 2, NTLB - 1, rng.randrange(NTLB)]),
                 17: rng.getrandbits(31)}[reg]
            return self.li(AT, v) + [E('mtc0', AT, reg)]
        if r < 0.44:                                            # a TLB entry, then TLBWR or TLBWI
            w = self.li(AT, rng.choice(LEGAL_MASKS)) + [E('mtc0', AT, 5)]
            hi = (rng.getrandbits(64) & (HI_MASK | 0xFF))
            w += asm4.dli_words(AT, hi) + [E('dmtc0', AT, 10)]
            for reg in (2, 3):
                w += self.li(AT, rng.getrandbits(64 if R10 else 30)) + [E('mtc0', AT, reg)]
            if rng.random() < 0.5:
                w += [E('tlbwr')]
            else:
                w += self.li(AT, rng.randrange(NTLB)) + [E('mtc0', AT, 0), E('tlbwi')]
            return w
        if r < 0.5:                                             # TLBR read back
            w = self.li(AT, rng.randrange(NTLB)) + [E('mtc0', AT, 0), E('tlbr')]
            return w + [E(rng.choice(['mfc0', 'dmfc0']), self.reg(), rng.choice([2, 3, 5, 10]))]
        if r < 0.54:                                            # TLBP
            return [E('mtc0', 0, 0), E('tlbp'), E('mfc0', self.reg(), 0)]
        if r < 0.64:                                            # cache tags
            c = rng.choice([0, 1, 3])                           # (SI: gap 21)
            o = rng.randrange(0, 0x7000) & ~3
            if rng.random() < 0.5:
                return self.li(AT, rng.getrandbits(32)) + [E('mtc0', AT, 28), E('cache', (2 << 2) | c, o, R['s7'])]
            return [E('cache', (1 << 2) | c, o, R['s7']), E('mfc0', self.reg(), rng.choice([28, 28, 29, 26]))]
        if r < 0.67:                                            # another CACHE operation
            return [E('cache', rng.choice([0, 1, 3, 0x11, 0x14, 0x15, 0x19, 0x1D, 0x10, 0x13]),
                      rng.randrange(0, 0x1000), R['s7'])]
        if r < 0.72:                                            # Config: K0, CU (now and then DB, IB)
            v = (cfg['config'] & ~0xF) | rng.getrandbits(4)
            if rng.random() < 0.2:
                v ^= rng.choice([0x10, 0x20])
            return self.li(AT, v) + [E('mtc0', AT, 16)]
        if r < 0.78:                                            # the timer
            return [E('mfc0', AT, 9), E('addiu', AT, AT, rng.choice([2, 5, 16, 40, 100, 300])), E('mtc0', AT, 11)]
        if r < 0.82:                                            # Count
            return self.li(AT, rng.choice([rng.getrandbits(32), 0, 0xFFFFFFF0])) + [E('mtc0', AT, 9)]
        if not cfg['intr']:
            return [E('mfc0', self.reg(), rng.choice([1, 9]))]
        if r < 0.88:                                            # software interrupts
            return [E('ori', AT, 0, rng.choice([0x100, 0x200, 0x300])), E('mtc0', AT, 13)]
        if r < 0.93:                                            # the pins
            return [E('ori', AT, 0, rng.getrandbits(6)), E('sw', AT, 8, R['s8'])]
        # Status: IE and IM switched
        st = (cfg['status'] & ~0xFF01) | (rng.getrandbits(8) << 8) | rng.getrandbits(1)
        if R10:                                             # and which spaces are wide, TS, CH
            st ^= rng.getrandbits(32) & (rm.SR_UX | rm.SR_SX | rm.SR_TS | 1 << 18)
        return self.li(AT, st) + [E('mtc0', AT, 12)]

    # ── the R10000's ──
    def k_mips4(self, slot):
        rng = self.rng
        r = rng.random()
        if r < 0.4:
            return [E(rng.choice(['movz', 'movn']), self.reg(), self.src(), self.src())]
        if r < 0.7:
            return [E(rng.choice(['movf', 'movt']), self.reg(), self.src(), rng.randrange(8))]
        if r < 0.9:                                         # any address at all
            return [E('pref', rng.randrange(32), rng.getrandbits(16), self.src())]
        return [E('prefx', rng.randrange(32), self.src(), self.src())]

    def k_tlbclash(self, slot):
        """tlb, kernel variant: a TLB write over the data views' pages, of any page size, that removes
        what was there; mostly not valid, so that the next access finds it so, or the views' own pages"""
        if slot:
            return None
        rng, cfg = self.rng, self.cfg
        va = rng.choice(cfg['clash_vas'])
        va ^= rng.choice([0, 0, 0, 0x2000, 0x4000, 0x10000])
        mask = rng.choice([0, 0, 0, 0x6000, 0x1E000, 0x1FE000])
        hi = va & HI_MASK | rng.choice(cfg['asids'] + [cfg['decoy_asid']])
        g = rng.choice([0, 0, 1])
        v = rng.choice([0, 0, 1])
        lo = pte((DATA_PA >> 12), v=v, d=rng.getrandbits(1), g=g)
        w = self.li(AT, mask) + [E('mtc0', AT, 5)] + self.li(AT, hi) + [E('dmtc0', AT, 10)]
        w += self.li(AT, lo) + [E('mtc0', AT, 2)]
        w += self.li(AT, lo | (0x40 if not mask else 0)) + [E('mtc0', AT, 3)]
        if rng.random() < 0.3:
            w += [E('tlbwr')]
        else:
            w += self.li(AT, rng.randrange(8, NTLB)) + [E('mtc0', AT, 0), E('tlbwi')]
        # what the program needs of these registers afterwards: the ASID it runs with, 4 KiB pages
        return w + [E('mtc0', 0, 5)] + self.li(AT, rng.choice(cfg['asids'])) + [E('mtc0', AT, 10)]

    def k_cachetag(self, slot):
        """CACHE on lines that hold the data area's own addresses: the Hit operations hit; the data
        operations; everything read back"""
        if slot:
            return None
        rng = self.rng
        c = rng.choice([0, 1, 3])
        o = rng.randrange(0, 0x1000) & ~3 | rng.getrandbits(1)
        r = rng.random()
        if r < 0.45:
            pa = DATA_PA + (o & 0xFFF)
            tag = (pa >> 18 << 14) | rng.getrandbits(14) if c == 3 else (pa >> 12 << 8) | rng.getrandbits(8)
            w = self.li(AT, tag) + [E('mtc0', AT, 28)]
            w += self.li(AT, rng.getrandbits(32) & 0xFFFFFFF0) + [E('mtc0', AT, 29)]
            w += [E('cache', 0x08 | c, o, R['s7'])]
            op = rng.choice([[0x00, 0x10, 0x14], [0x01, 0x11, 0x15], None, [0x03, 0x13, 0x17]][c])
            w += [E('cache', op, o ^ (rng.random() < 0.3), R['s7']), E('cache', 0x04 | c, o, R['s7'])]
            return w + [E('mfc0', self.reg(), rng.choice([28, 28, 29, 12]))]
        if r < 0.75:
            w = self.li(AT, rng.getrandbits(32)) + [E('mtc0', AT, 28)]
            w += self.li(AT, rng.getrandbits(32)) + [E('mtc0', AT, 29)]
            w += self.li(AT, rng.getrandbits(10)) + [E('mtc0', AT, 26)]
            return w + [E('cache', 0x1C | c, o, R['s7'])]
        return [E('cache', 0x18 | c, o ^ rng.choice([0, 0, 8, 1]), R['s7']),
                E('mfc0', self.reg(), rng.choice([28, 29, 26]))]

    def fregs(self, n):
        """an operation's fd and n FPRs to read (--chain: often the last one written)"""
        rng = self.rng
        r = [rng.randrange(32)]
        for _ in range(n):
            r.append(self.last_fd if CHAIN and rng.random() < 0.3 else rng.randrange(32))
        self.last_fd = r[0]
        return r

    def k_fp4(self, slot):
        rng = self.rng
        f = lambda: rng.randrange(32)
        fmt = rng.choice('sd') if not CHAIN else self.last_fmt
        r = rng.random()
        if r < 0.45:
            return [E('%s.%s' % (rng.choice(['madd', 'msub', 'nmadd', 'nmsub']), fmt), *self.fregs(3))]
        if r < 0.57:
            return [E('%s.%s' % (rng.choice(['recip', 'rsqrt']), fmt), *self.fregs(1))]
        if r < 0.68:
            return [E('%s.%s' % (rng.choice(['movf', 'movt']), fmt), f(), f(), rng.randrange(8))]
        if r < 0.76:
            return [E('%s.%s' % (rng.choice(['movz', 'movn']), fmt), f(), f(), self.src())]
        if r < 0.88:
            return [E('c.%s.%s' % (rng.choice(asm4.FP_COND), fmt), rng.randrange(8), f(), f())]
        if slot:
            return None
        n = rng.choice(['lwxc1', 'ldxc1', 'swxc1', 'sdxc1'])
        off, b = self.off(4 if n[1] == 'w' else 8), self.base()
        if rng.random() < 0.3:                              # the base and the index the other way round
            return self.li(AT, off) + [E(n, f(), b, AT)]
        return self.li(AT, off) + [E(n, f(), AT, b)]

    # ── COP1 ──
    def k_fpop(self, slot):
        rng = self.rng
        f = lambda: rng.randrange(32)
        if rng.random() < 0.03:
            # reserved: a format or a function that doesn't exist (E, r4k.inc 8)
            for _ in range(20):
                fmt = rng.choice([18, 19, 22, 23, rng.randrange(16, 32), 16, 17, 20, 21])
                fn = rng.choice([16, 17, 24, 34, 38, 40, 46, rng.randrange(64)])
                if rm.fp_decode(fmt, fn) is None:
                    return [(17 << 26) | (fmt << 21) | (f() << 16) | (f() << 11) | (f() << 6) | fn]
            return [NOP]
        if rng.random() < 0.15:
            fn = rng.randrange(48, 64)                          # C.cond
            fmt = rng.choice(['s', 'd'])
            return [E('c.%s.%s' % (asm4.FP_COND[fn - 48], fmt), f(), f())]
        name = rng.choice(['add', 'sub', 'mul', 'div', 'add', 'sub', 'mul', 'div', 'sqrt', 'abs', 'mov',
                           'neg', 'round.l', 'trunc.l', 'ceil.l', 'floor.l', 'round.w', 'trunc.w',
                           'ceil.w', 'floor.w', 'cvt.s', 'cvt.d', 'cvt.w', 'cvt.l', 'cvt.s', 'cvt.d'])
        fmts = {'cvt.s': 'dwl', 'cvt.d': 'swl'}.get(name, 'sd')
        fmt = rng.choice(fmts) if rng.random() < 0.95 else rng.choice('sdwl')
        if CHAIN and fmts == 'sd' and rng.random() < 0.8:   # (runs of one format)
            fmt = self.last_fmt
        elif fmt in 'sd':
            self.last_fmt = fmt
        mn = '%s.%s' % (name, fmt)
        return [E(mn, *self.fregs(2 if name in asm4.FP3 else 1))]

    def k_fmove(self, slot):
        rng = self.rng
        f = rng.randrange(32)
        r = rng.random()
        if r < 0.15:
            return [E('mtc1', self.src(), f)]
        if r < 0.28:
            return [E('mfc1', self.reg(), f)]
        if r < 0.36:
            return [E('dmtc1', self.src(), f)]
        if r < 0.44:
            return [E('dmfc1', self.reg(), f)]
        if r < 0.54:
            return [E('lwc1', f, self.off(4, 0.02), self.base())]
        if r < 0.62:
            return [E('ldc1', f, self.off(8, 0.02), self.base())]
        if r < 0.69:
            return [E('swc1', f, self.off(4, 0.02), self.base())]
        if r < 0.75:
            return [E('sdc1', f, self.off(8, 0.02), self.base())]
        if r < 0.85:
            return [E('cfc1', self.reg(), 0 if JIT_SAFE else rng.choice([31, 31, 31, 0]))]
        if slot:
            return [E('ctc1', self.src(), 31)]                  # whatever the register holds
        v = fcr31_value(rng, trap=rng.random() < 0.25)
        w = self.li(AT, v) + [E('ctc1', AT, 31)]
        if rng.random() < 0.08:                                 # switch FR
            w = self.li(AT, self.cfg['status'] ^ rm.SR_FR) + [E('mtc0', AT, 12)]
        return w

    def k_fcmp(self, slot):
        rng = self.rng
        fmt = rng.choice(['s', 'd'])
        return [E('c.%s.%s' % (rng.choice(asm4.FP_COND), fmt), rng.randrange(32), rng.randrange(32))]

    # ── the body ──
    def body(self, n):
        rng = self.rng
        items = []
        while len(items) < n:
            kind = rng.choice(self.kinds)
            if kind == 'branch' and len(items) < n - 8:
                items.append(('br', rng.randrange(0, 5), self.branch_kind()))
                items.append(('w', self.simple(slot=True)[0]))
            elif kind == 'dbr' and len(items) < n - 10:
                items.append(('br', rng.randrange(0, 5), self.branch_kind()))
                items.append(('br', rng.randrange(0, 5), self.branch_kind()))   # in the first's slot
                items.append(('w', self.simple(slot=True)[0]))
            elif kind == 'jump' and len(items) < n - 10:
                items.append(('jmp', rng.randrange(0, 5), rng.choice(['j', 'jal', 'jr', 'jalr', 'jalr'])))
                items.append(('w', self.simple(slot=True)[0]))
            elif kind == 'badjmp' and len(items) < n - 10:
                items.append(('badjmp', rng.randrange(1, 5), rng.randrange(1, 4)))
                items.append(('w', self.simple(slot=True)[0]))
            elif kind in ('branch', 'jump', 'badjmp', 'dbr'):
                continue
            else:
                words = self.simple()
                # a sequence (li + its use) is one item: branch targets land on its start only
                items.append(('w', words[0]) if len(words) == 1 else ('seq', words))
        return items

    def k_ptr(self, slot):
        """--loops: a pointer goes on, or starts again somewhere"""
        rng = self.rng
        p, n = rng.choice(POINTERS), 'daddiu' if self.allow64 else 'addiu'
        if rng.random() < 0.7:
            return [E(n, p, p, rng.choice([8, 8, 8, 16, 32, 0xFFF8, 0xFFF0, 4, 0x100]))]
        return [E(n, p, rng.choice([R['s7'], R['s7'], R['s6'], R['sp']]), rng.randrange(0x20, 0x300) * 8)]

    def k_const(self, slot):
        """--graph: a small number, or another register's"""
        rng = self.rng
        if rng.random() < 0.25:
            return [E('or', self.reg(), self.src(), 0)]
        return [E(rng.choice(['addiu', 'addiu', 'ori']), self.reg(), 0, rng.choice([0, 1, 2, 3, 4, 5, 6, 8, 56, 63, 0x7FFF, 0xFFFF, 0xFFF8]))]

    def graph(self, n):
        """--graph: functions, jumped over, then a body of n items or a few more"""
        rng = self.rng
        items = [None, ('w', NOP)]
        self.fn = []
        self.hops = rng.choice([0.1, 0.5]) if FAR else 0
        got = self.kernel and self.profile != 'tlb'

        def pad():                                      # (never run) a page's border into what follows, often
            if rng.random() < 0.6:
                here = (UBODY_VA if not self.kernel else KBODY_VA) // 4 + sum(self.size(it) for it in items if it) + 1
                k = -here % 1024 - rng.randrange(0, 200)
                if k > 0:
                    items.append(('seq', [NOP] * k))

        def hop():                                      # --far: on in the next page, somewhere
            here = (UBODY_VA if not self.kernel else KBODY_VA) // 4 + sum(self.size(it) for it in items if it) + 2
            k = -here % 1024 + rng.choice([0, 0, rng.randrange(0, 900)])
            if here % 8192 + k + 1024 < 8192:           # (8 pages: more would share TLB entries with the data's)
                items.append(('to', len(items) + 3, rng.choice(['b', 'b', 'beql0'])))
                items.append(('w', self.simple(slot=True)[0]))
                items.append(('seq', [NOP] * k))

        def kind(ral):
            while True:
                k = self.branch_kind()
                if ral or k not in BRAL:
                    return k

        def slot():
            items.append(('w', self.simple(slot=True)[0]))

        def call(below):
            f = rng.randrange(below)
            if got and rng.random() < 0.5:
                if self.allow64 and rng.random() < 0.5:
                    items.append(('w', E('ld', T9, GOTD_VA - LOG_VA + 8 * f, R['gp'])))
                else:
                    items.append(('w', E('lw', T9, GOT_VA - LOG_VA + 4 * f, R['gp'])))
                for _ in range(rng.choice([0, 0, 1, 2, 5])):
                    items.append(('w', self.simple(slot=True)[0]))
                items.append(('w', E('jalr', RA, T9)))
            else:
                items.append(('call', f))
            slot()

        def write(ds, taken):                           # words that write registers ds, from others than those taken
            x = lambda: rng.choice([r for r in range(32) if r not in taken])
            return [E(*rng.choice([('andi', d, x(), 1), ('andi', d, x(), 1), ('slt', d, x(), x()), ('sltiu', d, x(), 0x7000),
                                   ('addu', d, x(), x()), ('ori', d, 0, rng.randrange(3))])) for d in ds]

        def compare():
            return [E('c.%s.%s' % (rng.choice(asm4.FP_COND), rng.choice(['s', 'd'])), rng.randrange(32), rng.randrange(32))]

        def die(dying):                                 # where a branch of --dying goes: its registers are written
            i, again = dying.pop(rng.randrange(len(dying)))
            items[i] = (items[i][0], len(items)) + items[i][2:]
            items.append(('seq', again()))

        def blocks(n, c, below, ral):                   # n items with ways among themselves; c: what lets them go back
            first, later, dying = len(items), [], []
            while len(items) < first + n:
                if FAR and rng.random() < self.hops:
                    hop()
                if dying and rng.random() < 0.6:
                    die(dying)
                if DYING and rng.random() < 0.5:
                    if self.cfg['cu1'] and self.profile in ('fpu', 'mix') and rng.random() < 0.6:
                        words, ops, again = compare(), (rng.choice(['bc1tl', 'bc1fl', 'bc1tl', 'bc1fl', 'bc1t', 'bc1f']),), compare
                    else:
                        ds = rng.sample([r for r in WRITABLE if r not in (0, AT)], 2)
                        words = write(ds, ds)
                        ops = rng.choice([('beql', *ds), ('bnel', *ds), ('beql', *ds), ('bnel', *ds), ('beq', *ds), ('bne', *ds),
                                          ('blezl', ds[0]), ('bgtzl', ds[1]), ('beql', ds[0], 0), ('bnel', 0, ds[1])])
                        again = lambda ds=ds: write(ds, ds)
                    items.append(('seq', words))
                    dying.append((len(items), again))
                    items.append(('to', None) + ops)
                    items.append(('w', (rng.choice([self.k_load, self.k_store])(True) if rng.random() < 0.8 else self.simple(slot=True))[0]))
                    if rng.random() < 0.6:
                        items.append(('seq', again()))
                    continue
                for _ in range(rng.choice([0, 1, 1, 2, 3, 4, 6])):
                    words = self.simple()
                    items.append(('w', words[0]) if len(words) == 1 else ('seq', words))
                r = rng.random()
                if r < 0.45:
                    later.append(len(items))
                    items.append(('to', None, kind(ral)))
                    slot()
                elif r < 0.75:
                    if c is not None and len(items) > first:
                        items.append(('again', rng.randrange(first, len(items)), rng.choice(['b', 'b', 'bl', 'c', 'c', 'c']), c,
                                      kind(ral), self.simple(slot=True)[0], self.simple(slot=True)[0]))
                elif r < 0.9:
                    if below:
                        call(below)
                else:
                    later.append(len(items))
                    items.append(('jto', None, rng.choice(['j', 'j', 'jr'])))
                    slot()
            while dying:
                die(dying)
            for i in later:
                far = min(len(items), i + 2 + rng.choice([4, 12, 40]))
                items[i] = (items[i][0], rng.randrange(i + 2, far + 1)) + items[i][2:]

        for f in range(rng.choice([0, 1, 2, 3, 4])):
            pad()
            self.fn.append(len(items))
            below = f if f and self.profile != 'tlb' and rng.random() < 0.6 else 0
            ld, sd = ('ld', 'sd') if self.allow64 and rng.random() < 0.8 else ('lw', 'sw')
            if below:
                items.append(('w', E(sd, RA, STACK + 8 * f, R['sp'])))
            again = rng.random() < 0.5
            if again:
                items.append(('w', E('addiu', FCOUNT, 0, rng.randrange(1, 6))))
            blocks(rng.choice([1, 3, 6, 12, 25]), FCOUNT if again else None, below, False)
            if below:
                items.append(('w', E(ld, RA, STACK + 8 * f, R['sp'])))
            items.append(('w', E('jr', RA)))
            slot()
            items += [('w', E('jr', RA)), ('w', NOP)]   # (its slot failed)
        pad()
        items[0] = ('to', len(items), 'b')
        items.append(('w', E('addiu', COUNTERS[0], 0, rng.randrange(5, 40))))
        if self.fn and got:
            items.append(('w', E('lw', T9, GOT_VA - LOG_VA, R['gp'])))
        blocks(n, COUNTERS[0], len(self.fn), True)
        return items

    def again_words(self, how, c, k, slot, slot2, off):
        """a way back that is taken only while c, which it counts down, is above 0"""
        if how == 'b':
            return [E('addiu', c, c, 0xFFFF), E('bgtz', c, off(1)), slot]
        if how == 'bl':
            return [E('addiu', c, c, 0xFFFF), E('bgtzl', c, off(1)), slot]
        return [E('addiu', c, c, 0xFFFF), E('blez', c, 3), slot, self.branch(k, off(3)), slot2]

    def branch(self, n, off, ops=()):
        """branch n with operands ops, or any"""
        rng = self.rng
        if ops:
            return E(n, *ops, off)
        if n == 'b':
            return E('beq', 0, 0, off)
        if n == 'beql0':
            return E('beql', 0, 0, off)
        if n in BR2:
            return E(n, self.src(), rng.choice([0, self.src(), self.src()]), off)
        if n in BR1:
            return E(n, self.src(), off)
        if n in BRAL:
            return E(n, rng.randrange(31), off)         # rs != 31
        if R10 and n in BC1:
            return E(n, 0 if DYING else rng.choice([0, 0, rng.randrange(8)]), off)
        return E(n, off)

    def size(self, it):
        if it[0] == 'seq':
            return len(it[1])
        if it[0] == 'back':
            return len(self.back_words(*it[2:], lambda i: 0))
        if it[0] == 'again':
            return 5 if it[2] == 'c' else 3
        return 3 if it[0] in ('jmp', 'jto', 'badjmp') else 1

    def loops(self, n):
        """--loops: a body of n items or a few more"""
        items = []

        def straight(k):
            while k > 0:
                k -= 1
                kind = self.rng.choice(self.kinds)
                if kind == 'branch':
                    items.append(('br', self.rng.randrange(0, 6), self.branch_kind()))
                    items.append(('w', self.simple(slot=True)[0]))
                elif kind == 'jump':
                    items.append(('jmp', self.rng.randrange(0, 5), self.rng.choice(['j', 'j', 'jal', 'jr', 'jalr'])))
                    items.append(('w', self.simple(slot=True)[0]))
                elif kind not in ('dbr', 'badjmp'):
                    words = self.simple()
                    items.append(('w', words[0]) if len(words) == 1 else ('seq', words))

        def nest(size, depth):
            end = len(items) + size
            while len(items) < end:
                if depth < 3 and end - len(items) > 5 and self.rng.random() < 0.6:
                    c, how = COUNTERS[depth], self.rng.choice(['bgtz', 'bgtz', 'bgtz', 'late', 'bgtzl', 'slt', 'up', 'j'])
                    k = self.rng.randrange(1, 4 if depth == 0 else 7)
                    items.append(('w', E('addiu', c, 0, k if how != 'up' else -k & 0xFFFF)))
                    straight(self.rng.randrange(0, 4))
                    head = len(items)
                    nest(self.rng.randrange(2, max(3, min(40, end - len(items) + 3))), depth + 1)
                    items.append(('back', head, how, c, self.simple(slot=True)[0]))
                else:
                    straight(self.rng.randrange(1, 10))
        nest(n, 0)
        return items

    def back_words(self, how, c, slot, off):
        """the end of a loop with counter c; off(i): the offset to its head for a branch that is word i.  It
        ends however it was entered: no counter is above 6 (below -6, `up'), and each time counts."""
        if how == 'late':
            return [E('bgtz', c, off(0)), E('addiu', c, c, 0xFFFF)]
        if how == 'up':
            return [E('addiu', c, c, 1), E('bltz', c, off(1)), slot]
        if how == 'slt':
            return [E('addiu', c, c, 0xFFFF), E('slt', AT, 0, c), E('bne', AT, 0, off(2)), slot]
        if how == 'j':
            return [E('addiu', c, c, 0xFFFF), E('blez', c, 3), slot, E('beq', 0, 0, off(3)), NOP]
        return [E('addiu', c, c, 0xFFFF), E(how, c, off(1)), slot]

    def branch_kind(self):
        rng = self.rng
        choices = BR2 * 3 + BR1 * 2 + BRAL
        if self.kernel:
            choices += BC0
        if self.cfg['cu1'] and self.profile in ('fpu', 'mix'):
            choices += BC1 * 6
        return rng.choice(choices)

    def layout(self, items, base_va):
        """items -> words.  Targets: a branch or jump at item i skips `skip` items after its
        delay slot (item i + 1): forward only, so every program ends."""
        rng = self.rng
        sizes = [self.size(it) for it in items]
        addr = []
        a = base_va
        for s in sizes:
            addr.append(a)
            a += 4 * s
        end = a

        def at(t):
            return addr[t] if t < len(items) else end

        words = []
        for i, it in enumerate(items):
            if it[0] == 'w':
                words.append(it[1])
            elif it[0] == 'seq':
                words += it[1]
            elif it[0] == 'back':
                words += self.back_words(*it[2:], lambda k: rm.s64(addr[it[1]] - (addr[i] + 4 * k + 4)) >> 2)
            elif it[0] == 'again':
                words += self.again_words(*it[2:], lambda k: rm.s64(addr[it[1]] - (addr[i] + 4 * k + 4)) >> 2)
            elif it[0] == 'to':
                words.append(self.branch(it[2], rm.s64(at(it[1]) - (addr[i] + 4)) >> 2, it[3:]))
            elif it[0] == 'call':
                words.append(E('jal', addr[self.fn[it[1]]]))
            elif it[0] == 'jto':
                lw = asm4.li_words(AT, at(it[1]))
                words += lw + [NOP] * (2 - len(lw)) + [E('jr', AT) if it[2] == 'jr' else E('j', at(it[1]))]
            elif it[0] == 'br':
                target = at(min(i + 2 + it[1], len(items)))
                off = rm.s64(target - (addr[i] + 4)) >> 2
                n = it[2]
                if n in BR2:
                    words.append(E(n, self.src(), self.src(), off))
                elif n in BR1:
                    words.append(E(n, self.src(), off))
                elif n in BRAL:
                    words.append(E(n, rng.choice([r for r in range(31)]), off))   # rs != 31
                elif R10 and n in BC1:
                    words.append(E(n, rng.choice([0, 0, rng.randrange(8)]), off))
                else:
                    words.append(E(n, off))
            elif it[0] == 'jmp':
                target = at(min(i + 2 + it[1], len(items)))
                r = rng.choice([x for x in WRITABLE if x])
                lw = asm4.li_words(r, target)               # (lui + ori: a 32-bit address)
                assert len(lw) <= 2, hex(target)
                words += lw + [NOP] * (2 - len(lw))
                how = it[2]
                if how in ('j', 'jal'):
                    words.append(E(how, target))
                elif how == 'jr':
                    words.append(E('jr', r))
                else:
                    rd = rng.choice([x for x in WRITABLE if x != r])
                    words.append(E('jalr', rd, r))
            elif it[0] == 'badjmp':
                # a jump to target + 1..3 (not word aligned): AdEL on the fetch; the handler
                # resumes at the next word, the instruction after the target's
                t = min(i + 2 + it[1], len(items) - 1)
                while t < len(items) - 1 and sizes[t] != 1:
                    t += 1
                target = at(t) + it[2]
                lw = asm4.li_words(AT, target)
                assert len(lw) <= 2
                words += lw + [NOP] * (2 - len(lw)) + [E('jr', AT)]
        assert len(words) == (end - base_va) // 4
        if GRAPH and self.fn:
            self.cfg['got'] = [addr[i] for i in self.fn]
        return words


def fcr31_value(rng, trap=False):
    """an FCR31 for CTC1: RM, FS, Flags, Enables (mostly clear) and, when trap, a Cause bit that
    is enabled (or E): the CTC1 takes FPE"""
    v = rng.getrandbits(2)
    if rng.random() < 0.4:
        v |= rm.FCR31_FS
    if rng.random() < 0.4:
        v |= rng.getrandbits(5) << 2
    if rng.random() < 0.3:
        v |= rng.choice([0x80, 0x100, 0x200, 0x400, 0x800, rng.getrandbits(5) << 7])
    if rng.random() < 0.2:
        v |= rm.FCR31_C
    if trap:
        e = rng.choice([0x20, 0x10, 0x08, 0x04, 0x02, 0x01])
        v |= e << 12
        if e != 0x20:
            v |= e << 7
    return v


# ════════════════════════════════════════════════════════════════════════════════════════════════
#  The program around the body
# ════════════════════════════════════════════════════════════════════════════════════════════════
def handler_text(cfg):
    """The three vectors (r4k.inc 5) as assembler text."""
    t = ['.org 0x80000000']
    if cfg['refill']:
        t += refill_text('mfc0', 4, cfg['refill'])
    else:
        t += ['    b       gen', '    nop']
    t += ['.org 0x80000080']
    if cfg['refill']:
        t += refill_text('dmfc0', 20, cfg['refill'])
    else:
        t += ['    b       gen', '    nop']
    t += ['.org 0x80000180',
          'gen:',
          '    mfc0    $k0, $13',
          '    sw      $k0, 0($gp)',
          '    daddu   $s5, $s5, $k0',
          '    dmfc0   $k1, $14',
          '    sd      $k1, 8($gp)',
          '    dmfc0   $k1, $8',
          '    sd      $k1, 16($gp)',
          '    xor     $s4, $s4, $k1']
    if cfg['cu1'] and not JIT_SAFE:
        t += ['    cfc1    $k1, $31',
              '    sw      $k1, 4($gp)']
    t += ['    daddiu  $gp, $gp, 32',
          '    andi    $k1, $gp, 0xfff',
          '    bnez    $k1, 1f',
          '    nop',
          '    daddiu  $gp, $gp, -4096',
          '1:  andi    $k0, $k0, 0x7c',
          '    beqz    $k0, intr',
          '    nop']
    if cfg['end_va'] is not None:
        t += ['    dmfc0   $k1, $14',
              '    li      $k0, %#x' % cfg['end_va'],
              '    beq     $k0, $k1, halt',
              '    nop']
    t += ['    mfc0    $k1, $13',
          '    dmfc0   $k0, $14',
          '    bgez    $k1, 2f',
          '    ori     $k0, $k0, 3',
          '    daddiu  $k0, $k0, 4',
          '2:  daddiu  $k0, $k0, 1',
          '    dmtc0   $k0, $14',
          '    eret',
          'intr:']
    if cfg['intr']:
        t += ['    mfc0    $k0, $13',
              '    andi    $k1, $k0, 0x8000',
              '    beqz    $k1, 3f',
              '    nop',
              '    mfc0    $k1, $9',
              '    addiu   $k1, $k1, %d' % cfg['delta'],
              '    mtc0    $k1, $11',
              '3:  mtc0    $zero, $13',
              '    sw      $zero, 8($s8)']
    t += ['    eret',
          'halt:'] + halt_text(cfg)
    return t


def refill_text(mf, reg, how):
    """TLB / XTLB refill: the PTE pair at 0x80200000 + (VPN2 & 0x7fff) * 16, from Context /
    XContext's BadVPN2; TLBWR, or TLBWI at 8 + (VPN2 & 15)"""
    t = ['    %s   $k0, $%d' % (mf, reg),
         '    dsll32  $k0, $k0, 13',                     # keep bits 18:0: (VPN2 & 0x7fff) << 4
         '    dsrl32  $k0, $k0, 13',
         '    lui     $k1, 0x8020',
         '    daddu   $k0, $k0, $k1',
         '    ld      $k1, 0($k0)',
         '    dmtc0   $k1, $2',
         '    ld      $k1, 8($k0)',
         '    dmtc0   $k1, $3',
         '    mtc0    $zero, $5']
    if how == 'tlbwr':
        t += ['    tlbwr']
    else:
        t += ['    %s   $k1, $%d' % (mf, reg),
              '    andi    $k1, $k1, 0xf0',
              '    srl     $k1, $k1, 4',
              '    addiu   $k1, $k1, 8',
              '    mtc0    $k1, $0',
              '    tlbwi']
    return t + ['    eret']


def halt_text(cfg):
    """interrupts off, then the halting store (r4k.inc 13)"""
    st = cfg['status'] & ~rm.SR_IE
    return ['    li      $at, %#x' % st,
            '    mtc0    $at, $12',
            '    sw      $zero, 0($s8)']


def pte(pfn, v=1, d=1, g=0, c=3):
    return (pfn << 6) | (c << 3) | (d << 2) | (v << 1) | g


def pte_noise(rng, cfg, lo):
    """the R10000: anything in the bits that FrameMask takes away, and in the uncached attribute"""
    if not R10:
        return lo
    return lo | (rng.getrandbits(16) & cfg['framemask']) << 18 | rng.getrandbits(2) << 62


def make_tlb_setup(rng, cfg, body_bytes):
    """The tlb profile's page table, wired entries, data views and prologue."""
    variant = cfg['variant']                    # 'kernel', 'user32', 'user64'
    asid = cfg['asids'][0]
    pt = {}                                     # (VPN2 & 0x7fff) -> (lo0, lo1)

    def map_pair(va, lo0, lo1):
        pt[(va >> 13) & 0x7FFF] = (pte_noise(rng, cfg, lo0), pte_noise(rng, cfg, lo1))

    g = rng.choice([0, 1])
    # VPN2s whose low 4 bits differ from each other's and from the code's (0x200, 0x201): the
    # TLBWI refill puts VPN2 & 15 at index 8 + (VPN2 & 15), so they never evict each other
    if variant == 'kernel':
        views = {'s7': 0x00808000, 's6': None, 'sp': 0x00C0C000}
    elif variant == 'user32':
        views = {'s7': 0x00808000, 's6': 0x00A0A000, 'sp': 0x00C0C000}
    else:
        views = {'s7': 0x0000004000008000, 's6': 0x000000400020A000, 'sp': 0x000000FFFF00C000}
        if R10:
            views = {'s7': 0x00000A4000008000, 's6': 0x000000400020A000, 'sp': 0x00000FFFFF00C000}
    if R10 and variant == 'kernel':
        views['s7'] |= cfg['clash_vas'][0] & HI_MASK >> 41 << 41        # (xkseg)
        views['sp'] |= cfg['clash_vas'][1] & HI_MASK >> 41 << 41
    # code pages (user variants): valid, not writable
    if variant != 'kernel':
        npages = (body_bytes + 0xFFF) // 0x1000 + 1
        for p in range(0, npages + 1, 2):
            va = UBODY_VA + p * 0x1000
            map_pair(va, pte((UBODY_PA >> 12) + p, d=0, g=g), pte((UBODY_PA >> 12) + p + 1, d=0, g=g))
    # data views: the two data pages, flags chosen per view (read-only: Mod; invalid: TLBL/TLBS)
    wired = []
    big = rng.random() < 0.4
    for name, va in views.items():
        if va is None:
            continue
        if name == 's7' and big:
            # a wired entry with a big page holds the data area (r4k.inc 4, manual table 4-9)
            mask = rng.choice(LEGAL_MASKS[1:])
            pages = (mask >> 13) + 1                # 4 KiB pages per half
            if pages > 256:                         # 4 MiB, 16 MiB: the even page starts at pa 0
                base_va = 0x0000008000000000 if variant == 'user64' else (0x01000000 if pages == 1024 else 0x02000000)
                hi = (base_va & HI_MASK) | asid
                wired.append((mask, hi, pte(0, g=g), pte(pages, v=0, g=g)))
                views[name] = base_va + DATA_PA
            else:                                   # 16 KiB .. 1 MiB: pa 0x100000 is aligned
                base_va = 0x0000008000000000 if variant == 'user64' else 0x00800000
                hi = (base_va & HI_MASK) | asid
                wired.append((mask, hi, pte(DATA_PA >> 12, g=g), pte((DATA_PA >> 12) + pages, v=0, g=g)))
                views[name] = base_va
            continue
        d0 = 1 if rng.random() < 0.8 else 0
        d1 = 1 if rng.random() < 0.8 else 0
        v1 = 1 if rng.random() < 0.9 else 0
        gv = g if rng.random() < 0.8 else 1 - g
        map_pair(va, pte(DATA_PA >> 12, d=d0, g=gv), pte((DATA_PA >> 12) + 1, d=d1, v=v1, g=gv))
    # decoys: wired entries for s6's / sp's region under an ASID the program never uses
    for _ in range(rng.randrange(0, 3)):
        va = views['sp'] if views['sp'] is not None else 0x00C00000
        hi = (va & HI_MASK) | cfg['decoy_asid']
        wired.append((0, hi, pte(0x3F0), pte(0x3F1)))
    rng.shuffle(wired)
    if R10:                                             # entries that a later write removes, or that remove
        for _ in range(rng.randrange(0, 3)):            # an earlier one (its pages elsewhere in RAM)
            if wired:
                mask, hi, lo0, lo1 = rng.choice(wired)
                m2 = rng.choice([mask, mask, 0, 0x6000])
                wired.insert(rng.randrange(len(wired) + 1), (m2, hi, pte(0x300, g=lo0 & 1), pte(0x304, g=lo1 & 1)))
        wired[8:] = []
        wired = [(m, h, pte_noise(rng, cfg, a), pte_noise(rng, cfg, b)) for m, h, a, b in wired]
    cfg['views'] = views
    cfg['pt'] = pt
    cfg['wired'] = wired


def prologue_text(cfg):
    t = ['.org 0x80001000', 'prologue:']
    if cfg['profile'] == 'tlb':
        t += ['    li      $t0, 8',
              '    mtc0    $t0, $6']                       # Wired = 8
        if R10:
            t += ['    li      $t0, %#x' % cfg['framemask'], '    mtc0    $t0, $21']
        for i, (mask, hi, lo0, lo1) in enumerate(cfg['wired']):
            t += ['    li      $t0, %d' % i, '    mtc0    $t0, $0',
                  '    li      $t0, %#x' % mask, '    mtc0    $t0, $5',
                  '    dli     $t0, %#x' % hi, '    dmtc0   $t0, $10',
                  '    dli     $t0, %#x' % lo0, '    dmtc0   $t0, $2',
                  '    dli     $t0, %#x' % lo1, '    dmtc0   $t0, $3',
                  '    tlbwi']
        t += ['    mtc0    $zero, $5',
              '    li      $t0, %d' % cfg['asids'][0],
              '    mtc0    $t0, $10']
        if cfg['variant'] != 'kernel':
            ustat = cfg['ustatus']
            t += ['    li      $t0, %#x' % UBODY_VA, '    mtc0    $t0, $14',
                  '    li      $t0, %#x' % (ustat | rm.SR_EXL), '    mtc0    $t0, $12',
                  '    eret']
            return t
    t += ['    j       body', '    nop']
    return t


def program_text(cfg, body_words):
    """the whole program, the body as .word lines"""
    t = handler_text(cfg) + prologue_text(cfg)
    if cfg['profile'] == 'tlb' and cfg['variant'] != 'kernel':
        t += ['.org %#x, %#x' % (UBODY_VA, UBODY_PA)]
    else:
        t += ['.org %#x' % KBODY_VA]
    t += ['body:']
    t += ['    .word %#010x' % w for w in body_words]
    t += ['    addiu   $s3, $s3, -1',
          '    bgtz    $s3, body',
          '    nop']
    if cfg['end_va'] is not None:
        t += ['end:', '    syscall']
    else:
        t += halt_text(cfg)
    return t


def data_text(cfg, rng):
    t = ['.org %#x' % (0xFFFFFFFF80000000 | DATA_PA)]
    if cfg['profile'] in ('fpu', 'mix'):
        words = []
        while len(words) < DATA_SIZE // 4:
            if rng.random() < 0.5:
                d = fpr_value(rng)
                words += [d >> 32, d & M32]
            else:
                words.append(fword(rng))
        words = words[:DATA_SIZE // 4]
    else:
        words = [rval(rng) & M32 for _ in range(DATA_SIZE // 4)]
    for i in range(0, len(words), 8):
        t.append('    .word ' + ', '.join('%#x' % x for x in words[i:i + 8]))
    t += ['.org %#x' % LOG_VA, '    .space 4096']
    if cfg.get('pt'):
        for idx in sorted(cfg['pt']):
            lo0, lo1 = cfg['pt'][idx]
            t += ['.org %#x' % (0xFFFFFFFF80000000 | (PT_PA + idx * 16)), '    .dword %#x, %#x' % (lo0, lo1)]
    if cfg.get('got'):                                  # --graph: its functions
        g = cfg['got']
        t += ['.org %#x' % GOT_VA] + ['    .word ' + ', '.join('%#x' % (g[i % len(g)] & M32) for i in range(4))] * 512
        t += ['.org %#x' % GOTD_VA] + ['    .dword ' + ', '.join('%#x' % g[i % len(g)] for i in range(4))] * 256
    t += ['.org 0xbfc00000']
    for i in range(0, PROM_DATA_SIZE // 4, 8):
        t.append('    .word ' + ', '.join('%#x' % rng.getrandbits(32) for _ in range(8)))
    return t


# ════════════════════════════════════════════════════════════════════════════════════════════════
#  One image
# ════════════════════════════════════════════════════════════════════════════════════════════════
def make_config(rng, profile):
    cfg = dict(profile=profile, refill=None, end_va=None, intr=False, delta=0, kernel=True,
               allow64=True, asids=[0], decoy_asid=0, variant=None)
    st = 0
    if profile == 'fpu' or (profile == 'mix' and rng.random() < 0.8) or (profile != 'exc' and rng.random() < 0.5):
        st |= rm.SR_CU1
    if rng.random() < 0.5:
        st |= rm.SR_FR
    if rng.random() < 0.3:
        st |= rm.SR_CU0
    if rng.random() < 0.2:
        st |= rng.choice([1 << 16, 1 << 17, 1 << 18, 1 << 20, 1 << 25, 1 << 27])   # DE CE CH SR RE RP: kept
    if R10:
        st &= ~(1 << 17 | 1 << 27)                      # (neither exists)
        if rng.random() < 0.3:
            st |= rng.choice([1 << 19, 1 << 30])        # NMI; CU2: COP2 is RI then
        if rng.random() < 0.6:
            st |= 1 << 31                               # XX
    if profile in ('alu', 'mem', 'branch', 'mix', 'cp0', 'fpu') and rng.random() < 0.4:
        st |= rm.SR_KX
    if rng.random() < 0.3:
        st |= rng.choice([rm.SR_SX, rm.SR_UX])          # (kernel mode: no effect)
    cfg['cu1'] = bool(st & rm.SR_CU1)
    cfg['config'] = rng.choice([0x00408243, 0x00408253, 0x00408263, 0x00428243, 0x00C08A83, 0x00008243 | (2 << 22)])
    if R10:                                             # K0; the secondary's size and line
        cfg['config'] = 0x6C108880 | rng.choice([2, 3, 5]) | rng.randrange(4) << 16 | rng.getrandbits(1) << 13
        cfg['framemask'] = rng.choice([0, 0xF800, 0xFFFF, rng.getrandbits(16)])
        cfg['clash_vas'] = []
        if profile != 'tlb' and rng.random() < 0.6:
            st |= rm.SR_KX | rng.choice([0, rm.SR_UX, rm.SR_UX | rm.SR_SX])
    cfg['timer'] = False
    if profile == 'cp0':
        cfg['intr'] = True
        cfg['timer'] = rng.random() < 0.7
        cfg['delta'] = rng.choice([150, 200, 300, 400])
        st |= rm.SR_IE | (rng.getrandbits(8) << 8)
        if cfg['timer'] and rng.random() < 0.7:
            st |= 0x8000
    if profile == 'tlb':
        variant = rng.choice(['kernel', 'user32', 'user64'])
        cfg['variant'] = variant
        cfg['refill'] = rng.choice(['tlbwr', 'tlbwi'])
        a = rng.sample(range(1, 256), 3)
        cfg['asids'] = a[:2] if variant == 'kernel' else a[:1]
        cfg['decoy_asid'] = a[2]
        st &= ~(rm.SR_KX | rm.SR_SX | rm.SR_UX | rm.SR_CU0)
        if R10:
            st |= rng.choice([0, rm.SR_KX, rm.SR_KX | rm.SR_UX, rm.SR_KX | rm.SR_UX])
            if variant == 'user32':
                st &= ~rm.SR_UX
            wide = st & rm.SR_KX and rng.random() < 0.7
            cfg['clash_vas'] = [0x00808000 | (0xC000040000000000 if wide else 0),
                                0x00C0C000 | (0xC0000F0000000000 if wide and rng.random() < 0.5 else 0),
                                0x00800000]
        if variant != 'kernel':
            cfg['kernel'] = False
            cfg['end_va'] = None                        # set once the body's size is known
            u = (2 << 3) | (rm.SR_UX if variant == 'user64' else 0)
            cfg['ustatus'] = st | u
            cfg['allow64'] = variant == 'user64'
    cfg['status'] = st
    return cfg


def build(rng, cfg, body_words):
    """-> (image bytes without expectations, the assembler) for these body words"""
    text = '\n'.join(program_text(cfg, body_words) + data_text(cfg, random.Random(cfg['data_seed'])))
    a = asm4.Assembler(text, cfg['name']).assemble()
    regs = list(cfg['init_regs'])
    return asm4.write_image(name=cfg['name'], ram_size=RAM_SIZE, max_cycles=2000000,
                            init_pc=KCODE_VA, init_status=cfg['status'], prid=PRID,
                            config=cfg['config'], fcr0=FCR0, init_pins=0,
                            flags=(1 if cfg['timer'] else 0) | (4 if NO_ARRAYS else 0), segments=a.segments(),
                            init_regs=regs, init_hi=cfg['init_hi'], init_lo=cfg['init_lo'],
                            init_fpr=cfg['init_fpr'], init_fcr31=cfg['init_fcr31']), a


def make_test(seed, index, length, profile, name):
    rng = random.Random('%d/%d/%s' % (seed, index, profile))
    cfg = make_config(rng, profile)
    cfg['name'] = name
    cfg['data_seed'] = rng.getrandbits(32)
    # initial state
    regs = [rval(rng) for _ in range(32)]
    regs[0] = 0
    regs[R['s3']] = rng.randrange(8, 16) if FAR else rng.randrange(1, 4)   # passes (a region has what ran before)
    regs[R['s4']] = regs[R['s5']] = 0
    regs[R['k0']] = regs[R['k1']] = 0
    regs[R['gp']] = LOG_VA
    regs[R['s8']] = DEV_VA
    regs[R['s7']] = 0xFFFFFFFF80000000 | DATA_PA
    regs[R['s6']] = 0xFFFFFFFFA0000000 | DATA_PA
    regs[R['sp']] = (0x9000000000000000 | DATA_PA) if cfg['status'] & rm.SR_KX else (0xFFFFFFFF80000000 | DATA_PA)
    if R10 and (cfg['status'] & rm.SR_KX or rng.random() < 0.1):    # any of xkphys (without KX: AdE)
        regs[R['sp']] = rng.choice([0x90, 0x92, 0x96, 0x98, 0xA0, 0xA8, 0xB8, 0xBE]) << 56 | DATA_PA
    if profile == 'fpu':
        for r in WRITABLE:
            if r and rng.random() < 0.5:
                regs[r] = rng.choice([fpr_value(rng), rm.sext32(fword(rng))])
    cfg['init_regs'] = regs
    cfg['init_hi'], cfg['init_lo'] = rval(rng), rval(rng)
    cfg['init_fpr'] = [fpr_value(rng) if profile in ('fpu', 'mix') or rng.random() < 0.3 else rval(rng)
                       for _ in range(32)]
    cfg['init_fcr31'] = fcr31_value(rng) & ~(0x3F << 12) if cfg['cu1'] else 0
    gen = Gen(rng, profile, cfg)
    items = gen.graph(length) if GRAPH else gen.loops(length) if LOOPS else gen.body(length)
    base = UBODY_VA if (profile == 'tlb' and cfg['variant'] != 'kernel') else KBODY_VA
    body = gen.layout(items, base)
    if profile == 'tlb':
        make_tlb_setup(rng, cfg, 4 * len(body) + 64)
        v = cfg['views']
        regs[R['s7']] = v['s7']
        if v['s6'] is not None:
            regs[R['s6']] = v['s6']
        regs[R['sp']] = v['sp'] if v['sp'] is not None else regs[R['sp']]
        if cfg['variant'] != 'kernel':
            cfg['end_va'] = UBODY_VA + 4 * len(body) + 12
    if LOOPS:
        for r in COUNTERS:
            regs[r] = 0
        for r in POINTERS:
            regs[r] = regs[rng.choice([R['s7'], R['s6'], R['sp']])] + rng.randrange(0x20, 0x300) * 8
    # run, replacing every instruction that hits a gap (refmodel4.py) with a NOP, until none does
    for attempt in range(60 if IEEE_SAFE else 8):
        data, a = build(rng, cfg, body)
        res = rm.run_image(data)
        if not res.gaps:
            break
        fixed = False
        for pc, what in res.gaps:
            if pc is not None and base <= pc < base + 4 * len(body):
                i = (pc - base) // 4
                if body[i] != NOP:
                    body[i] = NOP
                    fixed = True
        if not fixed:
            return None, 'gap outside the body: %s' % (res.gaps[:3],)
    else:
        return None, 'gaps did not go away'
    if not res.halted:
        return None, 'did not halt'
    cpu = res.cpu
    exp_cp0_mask = sum(1 << r for r in C0_EXISTS if r not in (rm.C0_RANDOM, rm.C0_COUNT))
    memchecks = [(DATA_PA, bytes(res.m.ram[DATA_PA:DATA_PA + DATA_SIZE])),
                 (LOG_PA, bytes(res.m.ram[LOG_PA:LOG_PA + 4096]))]
    img = asm4.write_image(
        name=cfg['name'], ram_size=RAM_SIZE, max_cycles=2000000, init_pc=KCODE_VA,
        init_status=cfg['status'], prid=PRID, config=cfg['config'], fcr0=FCR0, init_pins=0,
        flags=(1 if cfg['timer'] else 0) | (4 if NO_ARRAYS else 0), segments=a.segments(), init_regs=cfg['init_regs'],
        init_hi=cfg['init_hi'], init_lo=cfg['init_lo'], init_fpr=cfg['init_fpr'],
        init_fcr31=cfg['init_fcr31'],
        exp_reg_mask=0xFFFFFFFE | (1 << rm.EXP_HI) | (1 << rm.EXP_LO) | (1 << rm.EXP_FCR31),
        exp_fpr_mask=M32, exp_regs=cpu.gpr, exp_hi=cpu.hi, exp_lo=cpu.lo, exp_fpr=cpu.fpr,
        exp_fcr31=cpu.fcr31, exp_halt=res.halt_code, exp_cp0_mask=exp_cp0_mask,
        exp_cp0=[res.cp0_value(r) if r in C0_EXISTS else 0 for r in range(32)],
        memchecks=memchecks, exp_instret=res.instret)
    return img, res


def main(argv):
    ap = argparse.ArgumentParser(description='random R4000 or R10000 test images, expectations from refmodel4.py')
    ap.add_argument('outdir')
    ap.add_argument('--count', type=int, default=100)
    ap.add_argument('--seed', type=int, default=1)
    ap.add_argument('--len', type=int, default=200)
    ap.add_argument('--profile', default='all', choices=PROFILES + ['all'])
    ap.add_argument('--jit-safe', action='store_true', help='no FCR31 reads (r4ktest -J)')
    ap.add_argument('--ieee-safe', action='store_true', help='no E that fp_ieee answers (r4ktest -F)')
    ap.add_argument('--pairs', action='store_true', help='each SC with its LL (r4ktest -M)')
    ap.add_argument('--no-arrays', action='store_true', help="the R10000 without its caches' arrays")
    ap.add_argument('--chain', action='store_true', help='FPU operations on the last result')
    ap.add_argument('--loops', action='store_true', help='nested loops (r4ktest -K)')
    ap.add_argument('--graph', action='store_true', help='ways among all blocks, and calls (r4ktest -K)')
    ap.add_argument('--dying', action='store_true', help='--graph, with branches whose operands die')
    ap.add_argument('--far', action='store_true', help='--graph, over up to eight pages')
    ap.add_argument('--cpu', default='r4000', choices=['r4000', 'r10000'])
    a = ap.parse_args(argv)
    global JIT_SAFE, IEEE_SAFE, CHAIN, NO_ARRAYS, PAIRS, LOOPS, GRAPH, DYING, FAR
    DYING, FAR = a.dying, a.far
    GRAPH = a.graph or DYING or FAR
    LOOPS = a.loops or GRAPH
    if LOOPS:
        WRITABLE[:] = [r for r in WRITABLE if r not in COUNTERS + POINTERS]
    if GRAPH:
        WRITABLE[:] = [r for r in WRITABLE if r not in (FCOUNT, T9, RA)]
    NO_ARRAYS, PAIRS = a.no_arrays, a.pairs
    JIT_SAFE = a.jit_safe or a.ieee_safe
    IEEE_SAFE = rm.IEEE_GAPS = a.ieee_safe
    CHAIN = a.chain or a.ieee_safe
    if a.cpu == 'r10000':
        use_r10000()
    os.makedirs(a.outdir, exist_ok=True)
    profiles = PROFILES if a.profile == 'all' else [a.profile]
    made = skipped = 0
    cycles = 0
    for i in range(a.count):
        prof = profiles[i % len(profiles)]
        name = 'fuzz%s_%s_%d_%d' % ('10' if R10 else '4', prof, a.seed, i)
        img, res = make_test(a.seed, i, a.len, prof, name)
        k = 0
        while img is None and k < 20:                   # another try with a variant of the seed
            k += 1
            img, res = make_test(a.seed, i + 1000003 * k, a.len, prof, name)
        if img is None:
            print('image %d (%s) skipped: %s' % (i, prof, res))
            skipped += 1
            continue
        with open(os.path.join(a.outdir, name + '.r4kt'), 'wb') as f:
            f.write(img)
        made += 1
        cycles += res.now
    print('wrote %d images (%d skipped), %d reference cycles' % (made, skipped, cycles))
    return 0 if made else 1


if __name__ == '__main__':
    sys.exit(main(sys.argv[1:]))
