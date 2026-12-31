;
; mips.inc - a MIPS-I assembler written in NASM macros
;
; ════════════════════════════════════════════════════════════════════════════════════════════════
;  Test programs are written as NASM `-f bin` files.  Every MIPS instruction is a macro that emits
;  one `dd` - the instruction word as a *host-native* dword, which is exactly the representation
;  guest memory uses (r3k.inc section 2), so a program section can be copied into guest RAM
;  verbatim.
;
;  Syntax.  Mnemonics are UPPER CASE (NASM macro names are case sensitive and the upper case
;  forms can't collide with x86 instructions).  Operands follow the MIPS order, except that the
;  `offset(base)` form of loads and stores is written `base, offset` - the same order as the
;  I-type instructions:
;
;      MIPS                        here
;      addiu  t0, sp, -16          ADDIU t0, sp, -16
;      lw     t1, 8(sp)            LW    t1, sp, 8
;      beq    t0, t1, label        BEQ   t0, t1, label
;      mfc0   k0, $12              MFC0  k0, C0_STATUS
;
;  Branch offsets are computed from the label against the address of the delay slot, so the
;  section the code lives in must have the right virtual start address (vstart=).
;
;  There are no pseudo-instructions except NOP, MOVE, B, LI (always 2 instructions: LUI + ORI) and LA.
;  Nothing is reordered; delay slots are whatever comes next.
; ════════════════════════════════════════════════════════════════════════════════════════════════

%ifndef MIPS_INC
%define MIPS_INC 1

; ── register names ──────────────────────────────────────────────────────────────────────────────
%assign __i 0
%rep 32
  %xdefine r%[__i] __i
  %assign __i __i + 1
%endrep
%define zero 0
%define at   1
%define v0   2
%define v1   3
%define a0   4
%define a1   5
%define a2   6
%define a3   7
%define t0   8
%define t1   9
%define t2   10
%define t3   11
%define t4   12
%define t5   13
%define t6   14
%define t7   15
%define s0   16
%define s1   17
%define s2   18
%define s3   19
%define s4   20
%define s5   21
%define s6   22
%define s7   23
%define t8   24
%define t9   25
%define k0   26
%define k1   27
%define gp   28
%define sp   29
%define fp   30
%define ra   31

; R3010 registers
%define f0 0
%define f1 1
%define f2 2
%define f3 3
%define f4 4
%define f5 5
%define f6 6
%define f7 7
%define f8 8
%define f9 9
%define f10 10
%define f11 11
%define f12 12
%define f13 13
%define f14 14
%define f15 15
%define f16 16
%define f17 17
%define f18 18
%define f19 19
%define f20 20
%define f21 21
%define f22 22
%define f23 23
%define f24 24
%define f25 25
%define f26 26
%define f27 27
%define f28 28
%define f29 29
%define f30 30
%define f31 31

; COP0 register numbers
%define C0_INDEX    0
%define C0_RANDOM   1
%define C0_ENTRYLO  2
%define C0_CONTEXT  4
%define C0_BADVADDR 8
%define C0_ENTRYHI  10
%define C0_STATUS   12
%define C0_CAUSE    13
%define C0_EPC      14
%define C0_PRID     15

; ── encoders ────────────────────────────────────────────────────────────────────────────────────
%define __R(rs, rt, rd, sa, fn)  dd (((rs) & 31) << 21) | (((rt) & 31) << 16) | (((rd) & 31) << 11) | (((sa) & 31) << 6) | ((fn) & 63)
%define __I(op, rs, rt, imm)     dd (((op) & 63) << 26) | (((rs) & 31) << 21) | (((rt) & 31) << 16) | ((imm) & 0xFFFF)
%define __J(op, target)          dd (((op) & 63) << 26) | (((target) >> 2) & 0x03FFFFFF)
%define __BOFF(label)            ((((label) - ($ + 4)) >> 2) & 0xFFFF)
; Absolute address of a label in the current section.  In NASM -f bin, labels of a section with a
; vstart are section-relative and can't be shifted or masked; (label - $$) is a plain number and
; the section's vstart is recorded by SEGMENT (test/image.inc) in __cur_vstart.
%assign __cur_vstart 0
%define __ABS(x)                 ((x) - $$ + __cur_vstart)
%define __COP(z, rs, rt, rd, fn) dd ((16 + (z)) << 26) | (((rs) & 31) << 21) | (((rt) & 31) << 16) | (((rd) & 31) << 11) | ((fn) & 63)

; ── SPECIAL ─────────────────────────────────────────────────────────────────────────────────────
%macro NOP 0
  dd 0
%endmacro
%macro SLL 3            ; rd, rt, sa
  __R(0, %2, %1, %3, 0)
%endmacro
%macro SRL 3
  __R(0, %2, %1, %3, 2)
%endmacro
%macro SRA 3
  __R(0, %2, %1, %3, 3)
%endmacro
%macro SLLV 3           ; rd, rt, rs
  __R(%3, %2, %1, 0, 4)
%endmacro
%macro SRLV 3
  __R(%3, %2, %1, 0, 6)
%endmacro
%macro SRAV 3
  __R(%3, %2, %1, 0, 7)
%endmacro
%macro JR 1
  __R(%1, 0, 0, 0, 8)
%endmacro
%macro JALR 1-2         ; JALR rs  (rd = ra)  |  JALR rd, rs
%if %0 == 1
  __R(%1, 0, 31, 0, 9)
%else
  __R(%2, 0, %1, 0, 9)
%endif
%endmacro
%macro SYSCALL 0-1 0
  dd (((%1) & 0xFFFFF) << 6) | 12
%endmacro
%macro BREAK 0-1 0
  dd (((%1) & 0xFFFFF) << 6) | 13
%endmacro
%macro MFHI 1
  __R(0, 0, %1, 0, 16)
%endmacro
%macro MTHI 1
  __R(%1, 0, 0, 0, 17)
%endmacro
%macro MFLO 1
  __R(0, 0, %1, 0, 18)
%endmacro
%macro MTLO 1
  __R(%1, 0, 0, 0, 19)
%endmacro
%macro MULT 2
  __R(%1, %2, 0, 0, 24)
%endmacro
%macro MULTU 2
  __R(%1, %2, 0, 0, 25)
%endmacro
%macro DIV 2
  __R(%1, %2, 0, 0, 26)
%endmacro
%macro DIVU 2
  __R(%1, %2, 0, 0, 27)
%endmacro
%macro ADD 3            ; rd, rs, rt
  __R(%2, %3, %1, 0, 32)
%endmacro
%macro ADDU 3
  __R(%2, %3, %1, 0, 33)
%endmacro
%macro SUB 3
  __R(%2, %3, %1, 0, 34)
%endmacro
%macro SUBU 3
  __R(%2, %3, %1, 0, 35)
%endmacro
%macro AND 3
  __R(%2, %3, %1, 0, 36)
%endmacro
%macro OR 3
  __R(%2, %3, %1, 0, 37)
%endmacro
%macro XOR 3
  __R(%2, %3, %1, 0, 38)
%endmacro
%macro NOR 3
  __R(%2, %3, %1, 0, 39)
%endmacro
%macro SLT 3
  __R(%2, %3, %1, 0, 42)
%endmacro
%macro SLTU 3
  __R(%2, %3, %1, 0, 43)
%endmacro
%macro MOVE 2           ; rd, rs  (ADDU rd, rs, zero)
  __R(%2, 0, %1, 0, 33)
%endmacro

; ── REGIMM ──────────────────────────────────────────────────────────────────────────────────────
%macro BLTZ 2
  __I(1, %1, 0, __BOFF(%2))
%endmacro
%macro BGEZ 2
  __I(1, %1, 1, __BOFF(%2))
%endmacro
%macro BLTZAL 2
  __I(1, %1, 16, __BOFF(%2))
%endmacro
%macro BGEZAL 2
  __I(1, %1, 17, __BOFF(%2))
%endmacro

; ── jumps, branches ─────────────────────────────────────────────────────────────────────────────
%macro J 1
  __J(2, __ABS(%1))
%endmacro
%macro JAL 1
  __J(3, __ABS(%1))
%endmacro
%macro BEQ 3
  __I(4, %1, %2, __BOFF(%3))
%endmacro
%macro BNE 3
  __I(5, %1, %2, __BOFF(%3))
%endmacro
%macro BLEZ 2
  __I(6, %1, 0, __BOFF(%2))
%endmacro
%macro BGTZ 2
  __I(7, %1, 0, __BOFF(%2))
%endmacro
%macro B 1              ; BEQ zero, zero, label
  __I(4, 0, 0, __BOFF(%1))
%endmacro

; ── immediates ──────────────────────────────────────────────────────────────────────────────────
%macro ADDI 3           ; rt, rs, imm
  __I(8, %2, %1, %3)
%endmacro
%macro ADDIU 3
  __I(9, %2, %1, %3)
%endmacro
%macro SLTI 3
  __I(10, %2, %1, %3)
%endmacro
%macro SLTIU 3
  __I(11, %2, %1, %3)
%endmacro
%macro ANDI 3
  __I(12, %2, %1, %3)
%endmacro
%macro ORI 3
  __I(13, %2, %1, %3)
%endmacro
%macro XORI 3
  __I(14, %2, %1, %3)
%endmacro
%macro LUI 2            ; rt, imm16
  __I(15, 0, %1, %2)
%endmacro
%macro LI 2             ; rt, imm32  (always LUI + ORI, so code size doesn't depend on the value)
  __I(15, 0, %1, ((%2) >> 16))
  __I(13, %1, %1, (%2))
%endmacro
%macro LA 2               ; rt, label (in the current section)
  LI %1, __ABS(%2)
%endmacro

; ── loads / stores: rt, base, offset ────────────────────────────────────────────────────────────
%macro LB 3
  __I(32, %2, %1, %3)
%endmacro
%macro LH 3
  __I(33, %2, %1, %3)
%endmacro
%macro LWL 3
  __I(34, %2, %1, %3)
%endmacro
%macro LW 3
  __I(35, %2, %1, %3)
%endmacro
%macro LBU 3
  __I(36, %2, %1, %3)
%endmacro
%macro LHU 3
  __I(37, %2, %1, %3)
%endmacro
%macro LWR 3
  __I(38, %2, %1, %3)
%endmacro
%macro SB 3
  __I(40, %2, %1, %3)
%endmacro
%macro SH 3
  __I(41, %2, %1, %3)
%endmacro
%macro SWL 3
  __I(42, %2, %1, %3)
%endmacro
%macro SW 3
  __I(43, %2, %1, %3)
%endmacro
%macro SWR 3
  __I(46, %2, %1, %3)
%endmacro
%macro LWC1 3
  __I(49, %2, %1, %3)
%endmacro
%macro SWC1 3
  __I(57, %2, %1, %3)
%endmacro

; ── coprocessors ────────────────────────────────────────────────────────────────────────────────
%macro MFC0 2           ; rt, rd
  __COP(0, 0, %1, %2, 0)
%endmacro
%macro MTC0 2           ; rt, rd
  __COP(0, 4, %1, %2, 0)
%endmacro
%macro CFC0 2
  __COP(0, 2, %1, %2, 0)
%endmacro
%macro CTC0 2
  __COP(0, 6, %1, %2, 0)
%endmacro
%macro BC0F 1
  __I(16, 8, 0, __BOFF(%1))
%endmacro
%macro BC0T 1
  __I(16, 8, 1, __BOFF(%1))
%endmacro
%macro TLBR 0
  __COP(0, 16, 0, 0, 1)
%endmacro
%macro TLBWI 0
  __COP(0, 16, 0, 0, 2)
%endmacro
%macro TLBWR 0
  __COP(0, 16, 0, 0, 6)
%endmacro
%macro TLBP 0
  __COP(0, 16, 0, 0, 8)
%endmacro
%macro RFE 0
  __COP(0, 16, 0, 0, 16)
%endmacro
%macro MFC1 2
  __COP(1, 0, %1, %2, 0)
%endmacro
%macro MTC1 2
  __COP(1, 4, %1, %2, 0)
%endmacro
%macro BC1F 1
  __I(17, 8, 0, __BOFF(%1))
%endmacro
%macro BC1T 1
  __I(17, 8, 1, __BOFF(%1))
%endmacro
%macro CFC1 2           ; rt, fs (0 = FCR0, 31 = FCR31)
  __COP(1, 2, %1, %2, 0)
%endmacro
%macro CTC1 2
  __COP(1, 6, %1, %2, 0)
%endmacro

; ── R3010 operations ────────────────────────────────────────────────────────────────────────────
;  Names keep the MIPS dots: ADD.D f4, f2, f0.  FPU fmt, funct, fd, fs, ft is the raw form (any
;  format and function, including the ones the R3010 doesn't implement).
%define __FMT_S 16
%define __FMT_D 17
%define __FMT_W 20
%macro FPU 5            ; fmt, funct, fd, fs, ft
  dd (17 << 26) | (((%1) & 31) << 21) | (((%5) & 31) << 16) | (((%4) & 31) << 11) | (((%3) & 31) << 6) | ((%2) & 63)
%endmacro
%macro ADD.S 3
  FPU __FMT_S, 0, %1, %2, %3
%endmacro
%macro SUB.S 3
  FPU __FMT_S, 1, %1, %2, %3
%endmacro
%macro MUL.S 3
  FPU __FMT_S, 2, %1, %2, %3
%endmacro
%macro DIV.S 3
  FPU __FMT_S, 3, %1, %2, %3
%endmacro
%macro ABS.S 2
  FPU __FMT_S, 5, %1, %2, 0
%endmacro
%macro MOV.S 2
  FPU __FMT_S, 6, %1, %2, 0
%endmacro
%macro NEG.S 2
  FPU __FMT_S, 7, %1, %2, 0
%endmacro
%macro C.F.S 2
  FPU __FMT_S, 48, 0, %1, %2
%endmacro
%macro C.UN.S 2
  FPU __FMT_S, 49, 0, %1, %2
%endmacro
%macro C.EQ.S 2
  FPU __FMT_S, 50, 0, %1, %2
%endmacro
%macro C.UEQ.S 2
  FPU __FMT_S, 51, 0, %1, %2
%endmacro
%macro C.OLT.S 2
  FPU __FMT_S, 52, 0, %1, %2
%endmacro
%macro C.ULT.S 2
  FPU __FMT_S, 53, 0, %1, %2
%endmacro
%macro C.OLE.S 2
  FPU __FMT_S, 54, 0, %1, %2
%endmacro
%macro C.ULE.S 2
  FPU __FMT_S, 55, 0, %1, %2
%endmacro
%macro C.SF.S 2
  FPU __FMT_S, 56, 0, %1, %2
%endmacro
%macro C.NGLE.S 2
  FPU __FMT_S, 57, 0, %1, %2
%endmacro
%macro C.SEQ.S 2
  FPU __FMT_S, 58, 0, %1, %2
%endmacro
%macro C.NGL.S 2
  FPU __FMT_S, 59, 0, %1, %2
%endmacro
%macro C.LT.S 2
  FPU __FMT_S, 60, 0, %1, %2
%endmacro
%macro C.NGE.S 2
  FPU __FMT_S, 61, 0, %1, %2
%endmacro
%macro C.LE.S 2
  FPU __FMT_S, 62, 0, %1, %2
%endmacro
%macro C.NGT.S 2
  FPU __FMT_S, 63, 0, %1, %2
%endmacro
%macro ADD.D 3
  FPU __FMT_D, 0, %1, %2, %3
%endmacro
%macro SUB.D 3
  FPU __FMT_D, 1, %1, %2, %3
%endmacro
%macro MUL.D 3
  FPU __FMT_D, 2, %1, %2, %3
%endmacro
%macro DIV.D 3
  FPU __FMT_D, 3, %1, %2, %3
%endmacro
%macro ABS.D 2
  FPU __FMT_D, 5, %1, %2, 0
%endmacro
%macro MOV.D 2
  FPU __FMT_D, 6, %1, %2, 0
%endmacro
%macro NEG.D 2
  FPU __FMT_D, 7, %1, %2, 0
%endmacro
%macro C.F.D 2
  FPU __FMT_D, 48, 0, %1, %2
%endmacro
%macro C.UN.D 2
  FPU __FMT_D, 49, 0, %1, %2
%endmacro
%macro C.EQ.D 2
  FPU __FMT_D, 50, 0, %1, %2
%endmacro
%macro C.UEQ.D 2
  FPU __FMT_D, 51, 0, %1, %2
%endmacro
%macro C.OLT.D 2
  FPU __FMT_D, 52, 0, %1, %2
%endmacro
%macro C.ULT.D 2
  FPU __FMT_D, 53, 0, %1, %2
%endmacro
%macro C.OLE.D 2
  FPU __FMT_D, 54, 0, %1, %2
%endmacro
%macro C.ULE.D 2
  FPU __FMT_D, 55, 0, %1, %2
%endmacro
%macro C.SF.D 2
  FPU __FMT_D, 56, 0, %1, %2
%endmacro
%macro C.NGLE.D 2
  FPU __FMT_D, 57, 0, %1, %2
%endmacro
%macro C.SEQ.D 2
  FPU __FMT_D, 58, 0, %1, %2
%endmacro
%macro C.NGL.D 2
  FPU __FMT_D, 59, 0, %1, %2
%endmacro
%macro C.LT.D 2
  FPU __FMT_D, 60, 0, %1, %2
%endmacro
%macro C.NGE.D 2
  FPU __FMT_D, 61, 0, %1, %2
%endmacro
%macro C.LE.D 2
  FPU __FMT_D, 62, 0, %1, %2
%endmacro
%macro C.NGT.D 2
  FPU __FMT_D, 63, 0, %1, %2
%endmacro
%macro CVT.S.D 2
  FPU __FMT_D, 32, %1, %2, 0
%endmacro
%macro CVT.S.W 2
  FPU __FMT_W, 32, %1, %2, 0
%endmacro
%macro CVT.D.S 2
  FPU __FMT_S, 33, %1, %2, 0
%endmacro
%macro CVT.D.W 2
  FPU __FMT_W, 33, %1, %2, 0
%endmacro
%macro CVT.W.S 2
  FPU __FMT_S, 36, %1, %2, 0
%endmacro
%macro CVT.W.D 2
  FPU __FMT_D, 36, %1, %2, 0
%endmacro
%macro WORD 1           ; a raw instruction word (reserved encodings, data in code)
  dd (%1)
%endmacro

%endif
