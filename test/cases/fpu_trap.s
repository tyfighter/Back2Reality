;
; fpu_trap.s - FpInt with interrupts on: the precise R3010 trap, FpInt raised by CTC1, and the
; pin number as a configuration (here Int5 = Cause.IP7, bit 15).
;
; Status = CU1 | IM7 | IEc.  The handler (0x80000080) logs EPC, Cause and FCR31, clears
; FCR31.Cause (which releases FpInt), and resumes at EPC + 4 if EPC holds an R3010 operation
; (the trap was precise: skip the instruction, as a kernel's emulator would after doing its
; work) or at EPC itself otherwise.
;
;   0x80001000  MUL.S f2 = min normal * 0.5: tiny → Cause.E → FpInt → Int *on the MUL.S*:
;               EPC 0x80001000, Cause 0x00008000, FCR31 0x00020000.  f2 not written.  Skipped.
;   0x80001004  ORI s1, 1
;   0x80001008  ORI t0, 0x8400                    Cause.Z | Enables.Z
;   0x8000100C  CTC1 t0 → FpInt: the *next* instruction takes Int:
;   0x80001010  ORI s1, 2   EPC 0x80001010, Cause 0x00008000, FCR31 0x00008400.  Resumed at EPC.
;   0x80001014  DIV.S f3 = 1 / 0: Z, enabled → trap: EPC 0x80001014, FCR31 0x00008420 - the
;               trapped operation still writes +inf to f3 and sets Flags.Z (r3k.inc section 13).
;               Skipped.
;   0x80001018  ORI s1, 4                         s1 = 7: every ORI ran exactly once
;
; Status: each exception pushes IEc 1 → IEp (0x20008004), RFE pops it back: 0x20008001, plus
; CM (0x00080000): the handler's LW of the interrupted instruction misses in the D-cache, and a
; cached load miss sets CM (r3k.inc section 4).  Final Status 0x20088001.
;
%include "test.inc"
TEST "fpu_trap"
CONFIG init_status, 0x20008001                   ; CU1, IM7, IEc (BEV = 0)
CONFIG fpint, 5
INIT_PC 0x80001000
INIT_REG s7, 0x80100000                          ; the log
INIT_FGR 0, 0x00800000                           ; min normal single
INIT_FGR 1, 0x3F000000                           ; 0.5
INIT_FGR 4, 0x00000000
INIT_FGR 5, 0x3F800000                           ; 1.0

SEGMENT vec, 0x80000080
  MFC0  k0, C0_EPC
  NOP
  SW    k0, s7, 0
  MFC0  k0, C0_CAUSE
  NOP
  SW    k0, s7, 4
  CFC1  k0, 31
  NOP
  SW    k0, s7, 8
  LUI   k1, 0xFFFC
  ORI   k1, k1, 0x0FFF
  AND   k0, k0, k1
  CTC1  k0, 31                  ; Cause = 0: FpInt released
  ADDIU s7, s7, 12
  MFC0  k0, C0_EPC
  NOP
  LW    k1, k0, 0               ; the interrupted instruction
  NOP
  SRL   k1, k1, 25              ; opcode | rs[4]: 35 = an R3010 operation
  ADDIU k1, k1, -35
  BNE   k1, zero, .resume
  NOP
  ADDIU k0, k0, 4
.resume:
  JR    k0
  RFE
ENDSEGMENT

SEGMENT code, 0x80001000
  MUL.S f2, f0, f1
  ORI   s1, s1, 1
  ORI   t0, zero, 0x8400
  CTC1  t0, 31
  ORI   s1, s1, 2
  DIV.S f3, f5, f4
  ORI   s1, s1, 4
  HALT
ENDSEGMENT
SEGMENT logarea, 0x80100000
  times 9 dd 0
ENDSEGMENT
MEMCHECK log, 0x00100000
  dd 0x80001000, 0x00008000, 0x00020000
  dd 0x80001010, 0x00008000, 0x00008400
  dd 0x80001014, 0x00008000, 0x00008420
ENDMEMCHECK
EXPECT_REG   s1, 7
EXPECT_FGR   2, 0
EXPECT_FGR   3, 0x7F800000
EXPECT_FCR31 0x00000420
EXPECT_COP0  C0_STATUS, 0x20088001
EXPECT_COP0  C0_CAUSE, 0
TEST_END
