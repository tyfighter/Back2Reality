"""
asm4.py - a MIPS III assembler for the R4000 directed tests, and the .r4kt image writer
(r4k/r4k.inc section 13).

    python asm4.py IN.s4 OUT.r4kt           assemble one test
    python asm4.py --all CASEDIR OUTDIR [CPU]    every CASEDIR/*.s4 to OUTDIR/<name>.r4kt (CPU: as if
                                             each began with .cpu CPU)

A test is one file.  Syntax: one statement per line, `#` or `;` starts a comment, `label:` (or a
numeric `1:`, referenced as `1b` / `1f`) may precede a statement.  Registers $zero..$ra, $0..$31,
r0..r31; FPU registers $f0..$f31.  Expressions: integers (0x, 0b, decimal), labels, constants,
+ - * // % << >> & | ^ ~ ( ), %hi(x) and %lo(x) (as GNU as: %hi rounds for a signed %lo).

Instructions: every R4000 CPU and FPU instruction (MIPS I, II, III; COP0 with CACHE, ERET and the
TLB operations; COP1 in S, D, W, L; the traps and branch-likely forms), written as the manual
writes them: `daddu $t0, $t1, $t2`, `ld $t0, 8($sp)`, `cache 0x09, 0($t0)`, `c.ult.d $f2, $f4`,
`cvt.s.l $f0, $f2`, `mtc0 $t0, $12` (or a name: `mtc0 $t0, C0_STATUS`), `bc1tl label`.
COP2 and COP3 (absent on the R4000: CpU or nothing, r4k.inc 9): mfc2/cfc2/mtc2/ctc2 rt, $rd (and
3), cop2/cop3 IMM, bc2f..bc3tl, lwc2/swc2/ldc2/sdc2/lwc3/swc3.
MIPS IV (the R10000's): movz/movn rd, rs, rt; movf/movt rd, rs, CC; pref HINT, off(base); prefx HINT,
index(base); lwxc1/ldxc1/swxc1/sdxc1 fd, index(base); madd.d fd, fr, fs, ft (msub, nmadd, nmsub);
recip.d, rsqrt.d; movf.d/movt.d fd, fs, CC; movz.d/movn.d fd, fs, rt; c.eq.d CC, fs, ft and bc1t CC,
label (CC may be left out: 0).  mfc0/mtc0 take a third operand, the instruction's bits 2:0 (the
performance counters: mfc0 $t0, $25, 1).
Pseudo-instructions: nop, move, li (any 64-bit value, 1 to 6 instructions), la (2: a sign-extended
32-bit address), dla and dli (always 6), b, bal, beqz, bnez, neg, negu, dneg, dnegu, not.

Directives (the image's fields, r4k.inc 13):
    .name NAME                the test's name (default: the file's)
    .org VA [, PA]            where the next words go: kseg0/kseg1 (32-bit or sign-extended) and
                              xkphys addresses map to their physical address; any other VA needs
                              the PA (code linked for a mapped address)
    .word / .dword / .half / .byte E, ...      data;  .space N;  .align N (2^N bytes)
    .equ NAME, E   (or NAME = E)               a constant
    .init REG=E, ...          initial GPRs (t0= / $t0= / r8=), hi=, lo=, fN= (64-bit FPRs), fcr31=
    .status E    .pc E    .ram E    .config E    .prid E    .fcr0 E    .pins E    .maxcycles E
    .cpu r4000|r10000         PRId, Config and FCR0 of that CPU (the R10000's: 0x0925, 0x6c12a885:
                              a 2 MiB secondary with 128-byte lines, K0 = 5, and 0x0900)
    .timer on|off             flags bit 0 (Cause.IP7 is the timer)
    .clock on|off             flags bit 1 (Count on the test machine's clock: r4k.inc 6, r4k_count_src)
    .arrays on|off            flags bit 2 when off: the R10000 without its caches' arrays (r4k_cache_mode)
    .expect ITEM, ...         REG=E, hi=E, lo=E, fcr31=E, fN=E, cp0.N=E or cp0.NAME=E, halt=E,
                              instret=E
    .expect mem ADDR = E E ...    words at ADDR (virtual kseg0/kseg1 or physical) in RAM

Defaults: 1 MiB of RAM, 100000 cycles, pc = 0xffffffffbfc00000, Status = ERL | BEV (as after
reset), PRId 0x0400, Config 0x00408243 (BE, 8 KiB primaries with 16-byte lines, a secondary with
32-byte lines, K0 = 3), FCR0 0x0500, timer off.  The halt code is always checked (default 0).

The encoder is also the fuzzer's (fuzz4.py): encode(mnemonic, *operands) with numeric operands in
the assembler's order (branch offsets in instructions, jump targets as addresses).
"""

import ast
import os
import re
import struct
import sys

sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
import refmodel4 as rm

M32, M64 = rm.M32, rm.M64


class AsmError(Exception):
    pass


# ════════════════════════════════════════════════════════════════════════════════════════════════
#  Encoding (manual appendix A figure A-2, appendix B figure B-3)
# ════════════════════════════════════════════════════════════════════════════════════════════════
def r_type(rs, rt, rd, sa, fn, op=0):
    return ((op & 63) << 26) | ((rs & 31) << 21) | ((rt & 31) << 16) | ((rd & 31) << 11) | ((sa & 31) << 6) | (fn & 63)


def i_type(op, rs, rt, imm):
    return ((op & 63) << 26) | ((rs & 31) << 21) | ((rt & 31) << 16) | (imm & 0xFFFF)


SPECIAL3 = dict(add=32, addu=33, sub=34, subu=35, and_=36, or_=37, xor=38, nor=39, slt=42, sltu=43,
                dadd=44, daddu=45, dsub=46, dsubu=47)                       # rd, rs, rt
SHIFTV = dict(sllv=4, srlv=6, srav=7, dsllv=20, dsrlv=22, dsrav=23)          # rd, rt, rs
SHIFT = dict(sll=0, srl=2, sra=3, dsll=56, dsrl=58, dsra=59, dsll32=60, dsrl32=62, dsra32=63)  # rd, rt, sa
MULDIV = dict(mult=24, multu=25, div=26, divu=27, dmult=28, dmultu=29, ddiv=30, ddivu=31)  # rs, rt
TRAP = dict(tge=48, tgeu=49, tlt=50, tltu=51, teq=52, tne=54)                # rs, rt [, code]
IMM = dict(addi=8, addiu=9, slti=10, sltiu=11, andi=12, ori=13, xori=14, daddi=24, daddiu=25)  # rt, rs, imm
UNSIGNED_IMM = ('andi', 'ori', 'xori')
MEM = dict(lb=32, lh=33, lwl=34, lw=35, lbu=36, lhu=37, lwr=38, lwu=39, sb=40, sh=41, swl=42, sw=43,
           sdl=44, sdr=45, swr=46, cache=47, ll=48, lwc1=49, lwc2=50, lwc3=51, lld=52, ldc1=53,
           ldc2=54, ld=55, sc=56, swc1=57, swc2=58, swc3=59, scd=60, sdc1=61, sdc2=62, sd=63,
           ldl=26, ldr=27)                                                   # rt, off(base)
FP_MEM = ('lwc1', 'ldc1', 'swc1', 'sdc1')
BR2 = dict(beq=4, bne=5, beql=20, bnel=21)                                   # rs, rt, off
BR1 = dict(blez=(6, 0), bgtz=(7, 0), blezl=(22, 0), bgtzl=(23, 0), bltz=(1, 0), bgez=(1, 1),
           bltzl=(1, 2), bgezl=(1, 3), bltzal=(1, 16), bgezal=(1, 17), bltzall=(1, 18),
           bgezall=(1, 19))                                                  # rs, off
TRAPI = dict(tgei=8, tgeiu=9, tlti=10, tltiu=11, teqi=12, tnei=14)           # rs, imm
COP0M = dict(mfc0=0, dmfc0=1, mtc0=4, dmtc0=5)                               # rt, rd
COP1M = dict(mfc1=0, dmfc1=1, cfc1=2, mtc1=4, dmtc1=5, ctc1=6)               # rt, fs
COPZM = {'%s%d' % (n, z): (z, rs) for z in (2, 3) for n, rs in (('mfc', 0), ('cfc', 2), ('mtc', 4), ('ctc', 6))}
COPZOP = dict(cop2=2, cop3=3)                                               # a 25-bit operation
COP0F = dict(tlbr=1, tlbwi=2, tlbwr=6, tlbp=8, eret=24)
BCZ = {'bc%d%s' % (z, s): (z, i) for z in range(4) for i, s in enumerate(('f', 't', 'fl', 'tl'))}
COP1XI = dict(lwxc1=0, ldxc1=1, swxc1=8, sdxc1=9, prefx=15)                  # reg or hint, index(base)
FMA = dict(madd=32, msub=40, nmadd=48, nmsub=56)                             # fd, fr, fs, ft
FP3 = dict(add=0, sub=1, mul=2, div=3)                                       # fd, fs, ft
FP2 = {'sqrt': 4, 'abs': 5, 'mov': 6, 'neg': 7, 'round.l': 8, 'trunc.l': 9, 'ceil.l': 10,
       'floor.l': 11, 'round.w': 12, 'trunc.w': 13, 'ceil.w': 14, 'floor.w': 15, 'cvt.s': 32,
       'cvt.d': 33, 'cvt.w': 36, 'cvt.l': 37, 'recip': 21, 'rsqrt': 22}      # fd, fs
FP_COND = ['f', 'un', 'eq', 'ueq', 'olt', 'ult', 'ole', 'ule', 'sf', 'ngle', 'seq', 'ngl', 'lt',
           'nge', 'le', 'ngt']
FP_FMT = dict(s=16, d=17, w=20, l=21)


def fp_split(mn):
    """'add.d' -> ('add', 17); 'cvt.s.w' -> ('cvt.s', 20); 'c.ult.d' -> ('c.ult', 17); else None"""
    parts = mn.split('.')
    if len(parts) < 2 or parts[-1] not in FP_FMT:
        return None
    return '.'.join(parts[:-1]), FP_FMT[parts[-1]]


def encode(mn, *a):
    """One machine instruction: mn (lower case), operands as numbers in the assembler's order;
    branch offsets in instructions (signed 16-bit), jump targets as addresses."""
    k = mn + '_' if mn in ('and', 'or') else mn
    if k in SPECIAL3:
        rd, rs, rt = a
        return r_type(rs, rt, rd, 0, SPECIAL3[k])
    if mn in SHIFTV:
        rd, rt, rs = a
        return r_type(rs, rt, rd, 0, SHIFTV[mn])
    if mn in SHIFT:
        rd, rt, sa = a
        if not 0 <= sa < 32:
            raise AsmError('shift amount %d out of range' % sa)
        return r_type(0, rt, rd, sa, SHIFT[mn])
    if mn in MULDIV:
        rs, rt = a
        return r_type(rs, rt, 0, 0, MULDIV[mn])
    if mn in TRAP:
        rs, rt = a[0], a[1]
        code = a[2] if len(a) > 2 else 0
        return r_type(rs, rt, 0, 0, TRAP[mn]) | ((code & 0x3FF) << 6)
    if mn in ('mfhi', 'mflo'):
        return r_type(0, 0, a[0], 0, 16 if mn == 'mfhi' else 18)
    if mn in ('mthi', 'mtlo'):
        return r_type(a[0], 0, 0, 0, 17 if mn == 'mthi' else 19)
    if mn == 'jr':
        return r_type(a[0], 0, 0, 0, 8)
    if mn == 'jalr':
        rd, rs = (31, a[0]) if len(a) == 1 else a
        return r_type(rs, 0, rd, 0, 9)
    if mn in ('syscall', 'break'):
        code = a[0] if a else 0
        return ((code & 0xFFFFF) << 6) | (12 if mn == 'syscall' else 13)
    if mn == 'sync':
        return 15
    if mn in IMM:
        rt, rs, imm = a
        check_imm(imm, unsigned=mn in UNSIGNED_IMM)
        return i_type(IMM[mn], rs, rt, imm)
    if mn == 'lui':
        rt, imm = a
        check_imm(imm, unsigned=True)
        return i_type(15, 0, rt, imm)
    if mn in MEM:
        rt, off, base = a
        check_imm(off)
        return i_type(MEM[mn], base, rt, off)
    if mn in BR2:
        rs, rt, off = a
        check_branch(off)
        return i_type(BR2[mn], rs, rt, off)
    if mn in BR1:
        rs, off = a
        check_branch(off)
        op, rt = BR1[mn]
        return i_type(op, rs, rt, off)
    if mn in TRAPI:
        rs, imm = a
        check_imm(imm)
        return i_type(1, rs, TRAPI[mn], imm)
    if mn in ('j', 'jal'):
        return ((2 if mn == 'j' else 3) << 26) | ((a[0] >> 2) & 0x03FFFFFF)
    if mn in COP0M:
        rt, rd = a[0], a[1]
        return r_type(COP0M[mn], rt, rd, 0, 0, op=16) | (a[2] & 7 if len(a) > 2 else 0)
    if mn in ('movz', 'movn'):
        rd, rs, rt = a
        return r_type(rs, rt, rd, 0, 10 if mn == 'movz' else 11)
    if mn in ('movf', 'movt'):
        rd, rs, cc = a
        return r_type(rs, cc << 2 | (mn == 'movt'), rd, 0, 1)
    if mn == 'pref':
        hint, off, base = a
        check_imm(off)
        return i_type(51, base, hint, off)
    if mn in COP1XI:                                        # the register is fd, a store's fs, a hint
        r, index, base = a
        load = mn in ('lwxc1', 'ldxc1')
        return r_type(base, index, 0 if load else r, r if load else 0, COP1XI[mn], op=19)
    if mn in COP1M:
        rt, fs = a
        return r_type(COP1M[mn], rt, fs, 0, 0, op=17)
    if mn in COP0F:
        return (16 << 26) | (1 << 25) | COP0F[mn]
    if mn in COPZM:
        z, rs = COPZM[mn]
        rt, rd = a
        return r_type(rs, rt, rd, 0, 0, op=16 + z)
    if mn in COPZOP:
        return ((16 + COPZOP[mn]) << 26) | (1 << 25) | (a[0] & 0x1FFFFFF)
    if mn in BCZ:
        z, cond = BCZ[mn]
        cc, off = a if len(a) > 1 else (0, a[0])
        check_branch(off)
        return i_type(16 + z, 8, cc << 2 | cond, off)
    if mn == 'nop':
        return 0
    fp = fp_split(mn)
    if fp:
        base, fmt = fp
        if base in FP3:
            fd, fs, ft = a
            return r_type(fmt, ft, fs, fd, FP3[base], op=17)
        if base in FP2:
            fd, fs = a
            return r_type(fmt, 0, fs, fd, FP2[base], op=17)
        if base.startswith('c.') and base[2:] in FP_COND:
            cc, fs, ft = a if len(a) > 2 else (0,) + tuple(a)
            return r_type(fmt, ft, fs, cc << 2, 48 + FP_COND.index(base[2:]), op=17)
        if base in FMA and fmt < 18:
            fd, fr, fs, ft = a
            return r_type(fr, ft, fs, fd, FMA[base] | fmt - 16, op=19)
        if base in ('movf', 'movt'):
            fd, fs, cc = a
            return r_type(fmt, cc << 2 | (base == 'movt'), fs, fd, 17, op=17)
        if base in ('movz', 'movn'):
            fd, fs, rt = a
            return r_type(fmt, rt, fs, fd, 18 if base == 'movz' else 19, op=17)
    raise AsmError('unknown instruction %r' % mn)


def check_imm(v, unsigned=False):
    lo = 0 if unsigned else -0x8000
    if not lo <= v <= 0xFFFF:
        raise AsmError('immediate %#x out of range' % v)


def check_branch(off):
    if not -0x8000 <= off <= 0x7FFF:
        raise AsmError('branch offset %d out of range' % off)


def li_words(rt, v):
    """the shortest load of the 64-bit value v into rt (1, 2, 3 or 6 instructions)"""
    v &= M64
    if rm.sext16(v) == v:
        return [encode('addiu', rt, 0, v & 0xFFFF)]
    if v < 0x10000:
        return [encode('ori', rt, 0, v)]
    if rm.sext32(v) == v:
        w = [encode('lui', rt, (v >> 16) & 0xFFFF)]
        if v & 0xFFFF:
            w.append(encode('ori', rt, rt, v & 0xFFFF))
        return w
    if v < 1 << 32:
        return [encode('ori', rt, 0, v >> 16), encode('dsll', rt, rt, 16), encode('ori', rt, rt, v & 0xFFFF)]
    return dli_words(rt, v)


def dli_words(rt, v):
    """six instructions for any 64-bit value (lui sign-extends; the dsll's shift that out)"""
    v &= M64
    h = [(v >> s) & 0xFFFF for s in (48, 32, 16, 0)]
    return [encode('lui', rt, h[0]), encode('ori', rt, rt, h[1]), encode('dsll', rt, rt, 16),
            encode('ori', rt, rt, h[2]), encode('dsll', rt, rt, 16), encode('ori', rt, rt, h[3])]


# ════════════════════════════════════════════════════════════════════════════════════════════════
#  Symbols, registers, expressions
# ════════════════════════════════════════════════════════════════════════════════════════════════
GPR = {n: i for i, n in enumerate(rm.GPR_NAMES)}
GPR['fp'] = 30
for _i in range(32):
    GPR[str(_i)] = _i
    GPR['r%d' % _i] = _i

CONSTANTS = {'C0_' + v.upper(): k for k, v in rm.C0_NAMES.items()}
CONSTANTS.update(C0_FRAMEMASK=21, C0_DIAG=22, C0_PERF=25, SR_XX=1 << 31, SR_NMI=1 << 19)      # the R10000's
CONSTANTS.update(SR_IE=0x1, SR_EXL=0x2, SR_ERL=0x4, SR_KSU_SUPER=0x8, SR_KSU_USER=0x10, SR_UX=0x20,
                 SR_SX=0x40, SR_KX=0x80, SR_DE=1 << 16, SR_CE=1 << 17, SR_CH=1 << 18, SR_SR=1 << 20,
                 SR_TS=1 << 21, SR_BEV=1 << 22, SR_RE=1 << 25, SR_FR=1 << 26, SR_RP=1 << 27,
                 SR_CU0=1 << 28, SR_CU1=1 << 29, SR_CU2=1 << 30, SR_CU3=1 << 31)
# CACHE operations (manual A-43..A-47): code << 2 | cache (0 I, 1 D, 2 SI, 3 SD)
for _c, _cn in enumerate(('I', 'D', 'SI', 'SD')):
    CONSTANTS['INDEX_LOAD_TAG_' + _cn] = (1 << 2) | _c
    CONSTANTS['INDEX_STORE_TAG_' + _cn] = (2 << 2) | _c
    CONSTANTS['HIT_INVALIDATE_' + _cn] = (4 << 2) | _c
CONSTANTS.update(INDEX_INVALIDATE_I=0, INDEX_WB_INVALIDATE_D=1, INDEX_INVALIDATE_SI=2,
                 INDEX_WB_INVALIDATE_SD=3, CREATE_DIRTY_EXCL_D=(3 << 2) | 1, FILL_I=(5 << 2),
                 HIT_WB_INVALIDATE_D=(5 << 2) | 1, HIT_WB_D=(6 << 2) | 1)


def reg(s):
    t = s.strip().lstrip('$').lower()
    if t in GPR:
        return GPR[t]
    raise AsmError('not a register: %r' % s)


def freg(s):
    t = s.strip().lstrip('$').lower()
    if t.startswith('f') and t[1:].isdigit() and int(t[1:]) < 32:
        return int(t[1:])
    raise AsmError('not an FPU register: %r' % s)


class Expr:
    """expression evaluation over the current symbols (labels, constants); unknown names in a
    non-final pass evaluate to 0 and mark the pass as unsettled"""

    def __init__(self, asm):
        self.asm = asm

    def __call__(self, s, pos):
        s = s.strip()
        s = re.sub(r'%(hi|lo)\(', r'_\1(', s)
        s = re.sub(r'\b(\d+)([bf])\b', lambda mo: self.asm.local_ref(mo.group(1), mo.group(2), pos), s)
        s = s.replace('$', '_D_')
        try:
            tree = ast.parse(s, mode='eval')
        except SyntaxError:
            raise AsmError('bad expression %r' % s)
        return self.ev(tree.body)

    def ev(self, n):
        if isinstance(n, ast.Constant) and isinstance(n.value, int):
            return n.value
        if isinstance(n, ast.Name):
            return self.asm.symbol(n.id)
        if isinstance(n, ast.UnaryOp):
            v = self.ev(n.operand)
            if isinstance(n.op, ast.USub):
                return -v
            if isinstance(n.op, ast.UAdd):
                return v
            if isinstance(n.op, ast.Invert):
                return ~v
        if isinstance(n, ast.BinOp):
            a, b = self.ev(n.left), self.ev(n.right)
            ops = {ast.Add: lambda: a + b, ast.Sub: lambda: a - b, ast.Mult: lambda: a * b,
                   ast.FloorDiv: lambda: a // b, ast.Mod: lambda: a % b, ast.LShift: lambda: a << b,
                   ast.RShift: lambda: a >> b, ast.BitAnd: lambda: a & b, ast.BitOr: lambda: a | b,
                   ast.BitXor: lambda: a ^ b}
            f = ops.get(type(n.op))
            if f:
                return f()
        if isinstance(n, ast.Call) and isinstance(n.func, ast.Name) and len(n.args) == 1:
            v = self.ev(n.args[0])
            if n.func.id == '_hi':
                return ((v + 0x8000) >> 16) & 0xFFFF
            if n.func.id == '_lo':
                return rm.s64(rm.sext16(v))
        raise AsmError('unsupported expression')


def split_operands(s):
    """split on commas outside parentheses"""
    out, depth, cur = [], 0, ''
    for ch in s:
        if ch == '(':
            depth += 1
        elif ch == ')':
            depth -= 1
        if ch == ',' and depth == 0:
            out.append(cur.strip())
            cur = ''
        else:
            cur += ch
    if cur.strip():
        out.append(cur.strip())
    return out


def va_to_pa(va):
    """the physical address an unmapped virtual address names (kseg0, kseg1, xkphys) or None"""
    va &= M64
    if rm.sext32(va) == va and 0x80000000 <= (va & M32) < 0xC0000000:
        return va & 0x1FFFFFFF
    if 0x80000000 <= (va & M32) < 0xC0000000 and va < 1 << 32:
        return va & 0x1FFFFFFF                                  # a 32-bit form, not sign-extended
    if va >> 62 == 2:
        return va & rm.PA_MASK
    return None


# ════════════════════════════════════════════════════════════════════════════════════════════════
#  The assembler
# ════════════════════════════════════════════════════════════════════════════════════════════════
R10000 = dict(prid=0x0925, config=0x6C12A885, fcr0=0x0900)
DEFAULTS = dict(ram_size=0x100000, max_cycles=100000, init_pc=0xFFFFFFFFBFC00000,
                init_status=0x00400004, prid=0x0400, config=0x00408243, fcr0=0x0500, init_pins=0,
                flags=0)


class Assembler:
    def __init__(self, text, fname='<input>'):
        self.fname = fname
        self.stmts = []                 # (lineno, labels, mnemonic or directive, operand text)
        self.labels = {}
        self.locals = {}                # number -> [(stmt index, unique name)]
        self.consts = dict(CONSTANTS)
        self.parse(text)

    def err(self, lineno, msg):
        return AsmError('%s:%d: %s' % (self.fname, lineno, msg))

    def parse(self, text):
        for lineno, line in enumerate(text.splitlines(), 1):
            line = re.split(r'[#;]', line, maxsplit=1)[0].strip()
            labels = []
            while True:
                mo = re.match(r'^([A-Za-z_.$][\w.$]*|\d+)\s*:(?!=)\s*', line)
                if not mo:
                    break
                labels.append(mo.group(1))
                line = line[mo.end():]
            mo = re.match(r'^([A-Za-z_][\w]*)\s*=\s*(.+)$', line)
            if mo:                                          # NAME = E
                self.stmts.append((lineno, labels, '.equ', mo.group(1) + ',' + mo.group(2)))
                continue
            parts = line.split(None, 1)
            mn = parts[0].lower() if parts else None
            ops = parts[1] if len(parts) > 1 else ''
            idx = len(self.stmts)
            names = []
            for lb in labels:
                if lb.isdigit():                            # a numeric local label: a unique name
                    lst = self.locals.setdefault(lb, [])
                    name = '__L%s_%d' % (lb, len(lst))
                    lst.append((idx, name))
                    names.append(name)
                else:
                    names.append(lb)
            self.stmts.append((lineno, names, mn, ops))

    def local_ref(self, num, direction, pos):
        defs = self.locals.get(num, [])
        if direction == 'b':
            c = [n for i, n in defs if i <= pos]
            if c:
                return c[-1]
        else:
            c = [n for i, n in defs if i > pos]
            if c:
                return c[0]
        raise AsmError('no local label %s%s' % (num, direction))

    def symbol(self, name):
        name = name.replace('_D_', '$')
        if name in self.labels:
            return self.labels[name]
        if name in self.consts:
            return self.consts[name]
        if not self.final:
            self.unsettled = True
            return 0
        raise AsmError('undefined symbol %r' % name)

    # ── passes ───────────────────────────────────────────────────────────────────────────────
    def assemble(self):
        """iterate passes until the labels stop moving, then the final pass"""
        self.final = False
        for _ in range(12):
            self.unsettled = False
            old = dict(self.labels)
            self.one_pass()
            if self.labels == old and not self.unsettled:
                break
        self.final = True
        self.one_pass()
        return self

    def one_pass(self):
        self.mem = {}                   # pa -> byte
        self.va = None
        self.pa = None
        self.cfg = dict(DEFAULTS)
        self.cfg['name'] = os.path.splitext(os.path.basename(self.fname))[0]
        self.init_regs = [0] * 32
        self.init_hi = self.init_lo = 0
        self.init_fpr = [0] * 32
        self.init_fcr31 = 0
        self.exp = dict(reg_mask=0, fpr_mask=0, regs=[0] * 32, hi=0, lo=0, fpr=[0] * 32, fcr31=0,
                        halt=0, cp0_mask=0, cp0=[0] * 32, instret=0)
        self.memchecks = []
        self.ev = Expr(self)
        for i, (lineno, labels, mn, ops) in enumerate(self.stmts):
            try:
                for lb in labels:
                    if self.va is None:
                        raise AsmError('label %s before any .org' % lb)
                    self.labels[lb] = self.va
                if mn is not None:
                    self.statement(i, mn, ops)
            except AsmError as e:
                if str(e).startswith(self.fname):
                    raise
                raise self.err(lineno, str(e))

    def e(self, s, pos):
        return self.ev(s, pos)

    def emit_bytes(self, data):
        if self.va is None:
            raise AsmError('code or data before any .org')
        for b in data:
            self.mem[self.pa] = b
            self.pa += 1
            self.va = (self.va + 1) & M64

    def emit(self, words):
        for w in words:
            if self.va & 3:
                raise AsmError('instruction not word aligned')
            self.emit_bytes((w & M32).to_bytes(4, 'big'))

    def statement(self, i, mn, ops):
        if mn.startswith('.'):
            return self.directive(i, mn, ops)
        a = split_operands(ops)
        e = lambda s: self.e(s, i)
        pc = self.va if self.va is not None else 0

        def boff(target):
            off = (target - (pc + 4)) & M64
            off = rm.s64(off)
            if off & 3:
                raise AsmError('branch target not word aligned')
            return off >> 2 if self.final else max(-0x8000, min(0x7FFF, off >> 2))

        def index_op(s):                                    # index(base)
            mo = re.match(r'^(.*)\((\s*\$?\w+\s*)\)$', s.strip())
            if not mo:
                raise AsmError('expected index(base): %r' % s)
            return reg(mo.group(1)), reg(mo.group(2))

        def mem_op(s):
            mo = re.match(r'^(.*)\((\s*\$?\w+\s*)\)$', s.strip())
            if not mo:
                raise AsmError('expected offset(base): %r' % s)
            off = e(mo.group(1)) if mo.group(1).strip() else 0
            return off, reg(mo.group(2))

        # pseudo-instructions
        if mn == 'nop':
            return self.emit([0])
        if mn == 'move':
            return self.emit([encode('or', reg(a[0]), reg(a[1]), 0)])
        if mn == 'li':
            return self.emit(li_words(reg(a[0]), e(a[1])))
        if mn == 'la':
            v = e(a[1]) & M64
            if self.final and rm.sext32(v) != v:
                raise AsmError('la of a value that is not a sign-extended 32-bit one: use dla')
            r = reg(a[0])
            return self.emit([encode('lui', r, ((v + 0x8000) >> 16) & 0xFFFF), encode('addiu', r, r, v & 0xFFFF)])
        if mn in ('dla', 'dli'):
            return self.emit(dli_words(reg(a[0]), e(a[1])))
        if mn == 'b':
            return self.emit([encode('beq', 0, 0, boff(e(a[0])))])
        if mn == 'bal':
            return self.emit([encode('bgezal', 0, boff(e(a[0])))])
        if mn in ('beqz', 'bnez', 'beqzl', 'bnezl'):
            return self.emit([encode(mn.replace('z', ''), reg(a[0]), 0, boff(e(a[1])))])
        if mn in ('neg', 'negu', 'dneg', 'dnegu'):
            real = {'neg': 'sub', 'negu': 'subu', 'dneg': 'dsub', 'dnegu': 'dsubu'}[mn]
            return self.emit([encode(real, reg(a[0]), 0, reg(a[1]))])
        if mn == 'not':
            return self.emit([encode('nor', reg(a[0]), reg(a[1]), 0)])
        # machine instructions: operands parsed by form
        k = mn + '_' if mn in ('and', 'or') else mn
        if k in SPECIAL3:
            return self.emit([encode(mn, reg(a[0]), reg(a[1]), reg(a[2]))])
        if mn in SHIFTV:
            return self.emit([encode(mn, reg(a[0]), reg(a[1]), reg(a[2]))])
        if mn in SHIFT:
            return self.emit([encode(mn, reg(a[0]), reg(a[1]), e(a[2]))])
        if mn in MULDIV:
            return self.emit([encode(mn, reg(a[0]), reg(a[1]))])
        if mn in TRAP:
            return self.emit([encode(mn, reg(a[0]), reg(a[1]), *([e(a[2])] if len(a) > 2 else []))])
        if mn in ('mfhi', 'mflo', 'mthi', 'mtlo', 'jr'):
            return self.emit([encode(mn, reg(a[0]))])
        if mn == 'jalr':
            return self.emit([encode(mn, *[reg(x) for x in a])])
        if mn in ('syscall', 'break'):
            return self.emit([encode(mn, *([e(a[0])] if a else []))])
        if mn == 'sync':
            return self.emit([encode(mn)])
        if mn in IMM:
            return self.emit([encode(mn, reg(a[0]), reg(a[1]), e(a[2]))])
        if mn == 'lui':
            return self.emit([encode(mn, reg(a[0]), e(a[1]))])
        if mn == 'cache':
            off, base = mem_op(a[1])
            return self.emit([encode(mn, e(a[0]), off, base)])
        if mn in MEM:
            off, base = mem_op(a[1])
            rt = freg(a[0]) if mn in FP_MEM else reg(a[0])
            return self.emit([encode(mn, rt, off, base)])
        if mn in BR2:
            return self.emit([encode(mn, reg(a[0]), reg(a[1]), boff(e(a[2])))])
        if mn in BR1:
            return self.emit([encode(mn, reg(a[0]), boff(e(a[1])))])
        if mn in TRAPI:
            return self.emit([encode(mn, reg(a[0]), e(a[1]))])
        if mn in ('j', 'jal'):
            t = e(a[0])
            if self.final and (t ^ (pc + 4)) & ~0x0FFFFFFF & M64:
                raise AsmError('jump target outside the 256 MiB region')
            return self.emit([encode(mn, t)])
        if mn in COP0M:
            c = a[1].strip()
            rd = int(c[1:]) if c.startswith('$') and c[1:].isdigit() else e(c)
            return self.emit([encode(mn, reg(a[0]), rd, *([e(a[2])] if len(a) > 2 else []))])
        if mn in ('movz', 'movn'):
            return self.emit([encode(mn, reg(a[0]), reg(a[1]), reg(a[2]))])
        if mn in ('movf', 'movt'):
            return self.emit([encode(mn, reg(a[0]), reg(a[1]), e(a[2]))])
        if mn == 'pref':
            off, base = mem_op(a[1])
            return self.emit([encode(mn, e(a[0]), off, base)])
        if mn in COP1XI:
            index, base = index_op(a[1])
            return self.emit([encode(mn, e(a[0]) if mn == 'prefx' else freg(a[0]), index, base)])
        if mn in COP1M:
            c = a[1].strip()
            if mn in ('cfc1', 'ctc1'):
                fs = int(c[1:]) if c.startswith('$') and c[1:].isdigit() else e(c)
            else:
                fs = freg(c)
            return self.emit([encode(mn, reg(a[0]), fs)])
        if mn in COP0F:
            return self.emit([encode(mn)])
        if mn in COPZM:
            c = a[1].strip()
            rd = int(c[1:]) if c.startswith('$') and c[1:].isdigit() else e(c)
            return self.emit([encode(mn, reg(a[0]), rd)])
        if mn in COPZOP:
            return self.emit([encode(mn, e(a[0]))])
        if mn in BCZ:
            return self.emit([encode(mn, *([e(a[0])] if len(a) > 1 else []), boff(e(a[-1])))])
        fp = fp_split(mn)
        if fp:
            base = fp[0]
            if base in FP3:
                return self.emit([encode(mn, freg(a[0]), freg(a[1]), freg(a[2]))])
            if base in FP2:
                return self.emit([encode(mn, freg(a[0]), freg(a[1]))])
            if base.startswith('c.'):
                cc = [e(a[0])] if len(a) > 2 else []
                return self.emit([encode(mn, *cc, freg(a[-2]), freg(a[-1]))])
            if base in FMA:
                return self.emit([encode(mn, *[freg(x) for x in a])])
            if base in ('movf', 'movt'):
                return self.emit([encode(mn, freg(a[0]), freg(a[1]), e(a[2]))])
            if base in ('movz', 'movn'):
                return self.emit([encode(mn, freg(a[0]), freg(a[1]), reg(a[2]))])
        raise AsmError('unknown instruction %r' % mn)

    def directive(self, i, d, ops):
        e = lambda s: self.e(s, i)
        a = split_operands(ops)
        if d == '.name':
            self.cfg['name'] = ops.strip()
        elif d == '.org':
            va = e(a[0]) & M64
            if 0x80000000 <= va <= M32:
                va = rm.sext32(va)                      # 32-bit kernel addresses: the 64-bit form
            pa = e(a[1]) if len(a) > 1 else va_to_pa(va)
            if pa is None:
                raise AsmError('.org %#x needs its physical address' % va)
            self.va, self.pa = va, pa
        elif d in ('.word', '.dword', '.half', '.byte'):
            n = {'.word': 4, '.dword': 8, '.half': 2, '.byte': 1}[d]
            for x in a:
                self.emit_bytes((e(x) & ((1 << (8 * n)) - 1)).to_bytes(n, 'big'))
        elif d == '.space':
            self.emit_bytes(bytes(e(a[0])))
        elif d == '.align':
            n = 1 << e(a[0])
            pad = (-self.va) % n
            self.emit_bytes(bytes(pad))
        elif d == '.equ':
            self.consts[a[0].strip()] = e(a[1])
        elif d == '.init':
            for item in a:
                name, val = item.split('=', 1)
                self.init_item(name.strip().lower(), e(val))
        elif d in ('.status', '.pc', '.ram', '.config', '.prid', '.fcr0', '.pins', '.maxcycles'):
            key = {'.status': 'init_status', '.pc': 'init_pc', '.ram': 'ram_size', '.config': 'config',
                   '.prid': 'prid', '.fcr0': 'fcr0', '.pins': 'init_pins', '.maxcycles': 'max_cycles'}[d]
            v = e(a[0]) & M64
            if key == 'init_pc' and 0x80000000 <= v <= M32:
                v = rm.sext32(v)                        # a 32-bit kernel address: the 64-bit form
            self.cfg[key] = v
        elif d == '.cpu':
            self.cfg.update({'r4000': dict(prid=0x0400, config=0x00408243, fcr0=0x0500),
                             'r10000': R10000}[ops.strip().lower()])
        elif d == '.timer':
            self.cfg['flags'] = (self.cfg['flags'] & ~1) | (1 if ops.strip().lower() == 'on' else 0)
        elif d == '.clock':
            self.cfg['flags'] = (self.cfg['flags'] & ~2) | (2 if ops.strip().lower() == 'on' else 0)
        elif d == '.arrays':
            self.cfg['flags'] = (self.cfg['flags'] & ~4) | (4 if ops.strip().lower() == 'off' else 0)
        elif d == '.expect':
            if ops.strip().lower().startswith('mem'):
                mo = re.match(r'^mem\s+(.+?)\s*=\s*(.+)$', ops.strip(), re.I)
                if not mo:
                    raise AsmError('expected: .expect mem ADDR = WORD ...')
                addr = e(mo.group(1)) & M64
                pa = va_to_pa(addr)
                pa = addr if pa is None else pa
                words = [e(x) & M32 for x in mo.group(2).split()]
                self.memchecks.append((pa, words))
            else:
                for item in a:
                    name, val = item.split('=', 1)
                    self.expect_item(name.strip().lower(), e(val))
        else:
            raise AsmError('unknown directive %s' % d)

    def init_item(self, name, v):
        name = name.lstrip('$')
        if name == 'hi':
            self.init_hi = v & M64
        elif name == 'lo':
            self.init_lo = v & M64
        elif name == 'fcr31':
            self.init_fcr31 = v & M32
        elif re.match(r'^f\d+$', name) and int(name[1:]) < 32:
            self.init_fpr[int(name[1:])] = v & M64
        else:
            self.init_regs[reg(name)] = v & M64

    def expect_item(self, name, v):
        x = self.exp
        name = name.lstrip('$')
        if name == 'hi':
            x['reg_mask'] |= 1 << rm.EXP_HI
            x['hi'] = v & M64
        elif name == 'lo':
            x['reg_mask'] |= 1 << rm.EXP_LO
            x['lo'] = v & M64
        elif name == 'fcr31':
            x['reg_mask'] |= 1 << rm.EXP_FCR31
            x['fcr31'] = v & M32
        elif name == 'halt':
            x['halt'] = v & M32
        elif name == 'instret':
            x['instret'] = v
        elif name.startswith('cp0.'):
            r = name[4:]
            n = int(r) if r.isdigit() else {v2.lower(): k for k, v2 in rm.C0_NAMES.items()}.get(r)
            if n is None:
                raise AsmError('no CP0 register %r' % r)
            x['cp0_mask'] |= 1 << n
            x['cp0'][n] = v & M64
        elif re.match(r'^f\d+$', name) and int(name[1:]) < 32:
            x['fpr_mask'] |= 1 << int(name[1:])
            x['fpr'][int(name[1:])] = v & M64
        else:
            r = reg(name)
            x['reg_mask'] |= 1 << r
            x['regs'][r] = v & M64

    # ── output ───────────────────────────────────────────────────────────────────────────────
    def segments(self):
        """the assembled bytes as word-aligned runs: [(pa, guest bytes)]"""
        if not self.mem:
            return []
        words = sorted({pa & ~3 for pa in self.mem})
        runs = []
        for w in words:
            if runs and runs[-1][1] == w:
                runs[-1][1] = w + 4
            else:
                runs.append([w, w + 4])
        out = []
        for s, t in runs:
            out.append((s, bytes(self.mem.get(p, 0) for p in range(s, t))))
        return out

    def image(self):
        segs = self.segments()
        x = self.exp
        return write_image(
            name=self.cfg['name'], ram_size=self.cfg['ram_size'], max_cycles=self.cfg['max_cycles'],
            init_pc=self.cfg['init_pc'], init_status=self.cfg['init_status'], prid=self.cfg['prid'],
            config=self.cfg['config'], fcr0=self.cfg['fcr0'], init_pins=self.cfg['init_pins'],
            flags=self.cfg['flags'], segments=segs, init_regs=self.init_regs, init_hi=self.init_hi,
            init_lo=self.init_lo, init_fpr=self.init_fpr, init_fcr31=self.init_fcr31,
            exp_reg_mask=x['reg_mask'], exp_fpr_mask=x['fpr_mask'], exp_regs=x['regs'],
            exp_hi=x['hi'], exp_lo=x['lo'], exp_fpr=x['fpr'], exp_fcr31=x['fcr31'],
            exp_halt=x['halt'], exp_cp0_mask=x['cp0_mask'], exp_cp0=x['cp0'],
            memchecks=[(pa, b''.join(w.to_bytes(4, 'big') for w in ws)) for pa, ws in self.memchecks],
            exp_instret=x['instret'])


# ════════════════════════════════════════════════════════════════════════════════════════════════
#  The image writer (r4k.inc section 13)
# ════════════════════════════════════════════════════════════════════════════════════════════════
def guest_to_host_words(g):
    """guest bytes (big-endian words) -> host-native u32 words, as the image stores them"""
    if len(g) % 4:
        g = g + bytes(4 - len(g) % 4)
    return b''.join(struct.pack('<I', int.from_bytes(g[i:i + 4], 'big')) for i in range(0, len(g), 4))


def write_image(name='test', ram_size=0x100000, max_cycles=100000, init_pc=0xFFFFFFFFBFC00000,
                init_status=0x00400004, prid=0x0400, config=0x00408243, fcr0=0x0500, init_pins=0,
                flags=0, segments=(), init_regs=None, init_hi=0, init_lo=0, init_fpr=None,
                init_fcr31=0, exp_reg_mask=0, exp_fpr_mask=0, exp_regs=None, exp_hi=0, exp_lo=0,
                exp_fpr=None, exp_fcr31=0, exp_halt=0, exp_cp0_mask=0, exp_cp0=None, memchecks=(),
                exp_instret=0):
    """-> the .r4kt bytes.  segments / memchecks: [(pa, guest bytes)], word multiples."""
    hdr = bytearray(rm.R4KT_HDR)
    z32 = [0] * 32
    vals = dict(magic=b'R4KT', version=1, name=name.encode('latin-1')[:55], ram_size=ram_size,
                max_cycles=max_cycles, init_pc=init_pc & M64, init_status=init_status & M64,
                prid=prid & M32, config=config & M32, fcr0=fcr0 & M32, init_pins=init_pins & M32,
                flags=flags & M32, init_regs=[v & M64 for v in (init_regs or z32)],
                init_hi=init_hi & M64, init_lo=init_lo & M64,
                init_fpr=[v & M64 for v in (init_fpr or z32)], init_fcr31=init_fcr31 & M32,
                exp_reg_mask=exp_reg_mask, exp_fpr_mask=exp_fpr_mask,
                exp_regs=[v & M64 for v in (exp_regs or z32)], exp_hi=exp_hi & M64,
                exp_lo=exp_lo & M64, exp_fpr=[v & M64 for v in (exp_fpr or z32)],
                exp_fcr31=exp_fcr31 & M32, exp_halt=exp_halt & M32, exp_cp0_mask=exp_cp0_mask,
                exp_cp0=[v & M64 for v in (exp_cp0 or z32)], exp_instret=exp_instret)
    body = bytearray()
    seg_table, mem_table = [], []
    for table, items in ((seg_table, segments), (mem_table, memchecks)):
        for pa, g in items:
            data = guest_to_host_words(g)
            table.append((pa, len(data), rm.R4KT_HDR + len(body)))
            body += data
    seg_off = rm.R4KT_HDR + len(body)
    for t in seg_table:
        body += struct.pack('<QII', *t)
    mem_off = rm.R4KT_HDR + len(body)
    for t in mem_table:
        body += struct.pack('<QII', *t)
    vals.update(nseg=len(seg_table), seg_off=seg_off, nmem=len(mem_table), mem_off=mem_off)
    for fname, off, fmt in rm.R4KT_FIELDS:
        v = vals.get(fname, 0)
        if isinstance(v, list):
            struct.pack_into(fmt, hdr, off, *v)
        else:
            struct.pack_into(fmt, hdr, off, v)
    return bytes(hdr + body)


def assemble_file(src, dst, first=''):
    with open(src, encoding='utf-8') as f:
        a = Assembler(first + f.read(), src).assemble()
    data = a.image()
    with open(dst, 'wb') as f:
        f.write(data)
    return a


def main(argv):
    if len(argv) in (3, 4) and argv[0] == '--all':
        src_dir, out_dir = argv[1], argv[2]
        first = '.cpu %s\n' % argv[3] if len(argv) == 4 else ''
        os.makedirs(out_dir, exist_ok=True)
        n = bad = 0
        for fn in sorted(os.listdir(src_dir)):
            if not fn.endswith('.s4'):
                continue
            try:
                assemble_file(os.path.join(src_dir, fn), os.path.join(out_dir, fn[:-3] + '.r4kt'), first)
                n += 1
            except AsmError as e:
                print('error: %s' % e)
                bad += 1
        print('assembled %d tests%s' % (n, ', %d failed' % bad if bad else ''))
        return 1 if bad else 0
    if len(argv) == 2:
        try:
            assemble_file(argv[0], argv[1])
        except AsmError as e:
            print('error: %s' % e)
            return 1
        return 0
    print(__doc__)
    return 2


if __name__ == '__main__':
    sys.exit(main(sys.argv[1:]))
