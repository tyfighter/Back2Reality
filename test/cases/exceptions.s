;
; exceptions.s - synchronous exceptions: Sys, Bp, RI, Ov (ADD, ADDI), AdEL/AdES (data), CpU (CE),
; AdEL (fetch), DBE, IBE, and exceptions in branch delay slots (BD, EPC = the branch).
;
; The handler (general vector 0x80000080, BEV = 0) logs EPC, Cause, BadVAddr and Status, four
; words per exception, at s7 (0x80200000), then resumes:
;     s6 != 0       at s6 (and clears s6)        - used for faulting fetches
;     Cause.BD      at EPC + 8 (after the delay slot)
;     otherwise     at EPC + 4
;
; Initial Status = 0x0000FF0C (IM = all, KUp = IEp = 1, kernel, interrupts off).  Every exception
; pushes the KU/IE stack: (0x0C << 2) & 0x3C = 0x30 → logged Status = 0xFF30; RFE pops it back to
; 0xFF30 | (0x30 >> 2) = 0xFF3C, and every later exception logs 0xFF30 again.  Final Status 0xFF3C.
;
; Cause.CE is only written by CpU: after e9 (COP1 unusable, CE = 1) every later Cause has
; bit 28 set.  BadVAddr only changes on address errors.
;
; s1 counts the instructions placed right after each faulting instruction.  They execute once,
; after the handler returns; if the pipeline failed to nullify them when the exception was
; taken they would execute twice.  12 of them.
;
; Destinations of faulting instructions are not written: t0 (Ov), t1 (AdEL), t2 (Ov), t3 (CpU),
; t5 (DBE) keep their initial values.
;
%include "test.inc"
TEST "exceptions"
CONFIG init_status, 0x0000FF0C
INIT_PC 0x80001000
INIT_REG s0, 0x80100000
INIT_REG s7, 0x80200000
INIT_REG t0, 0x55
INIT_REG t1, 0x56
INIT_REG t2, 0x57
INIT_REG t3, 0x58
INIT_REG t5, 0x59

SEGMENT vec, 0x80000080
  MFC0  k0, C0_EPC
  NOP
  SW    k0, s7, 0
  MFC0  k0, C0_CAUSE
  NOP
  SW    k0, s7, 4
  MFC0  k0, C0_BADVADDR
  NOP
  SW    k0, s7, 8
  MFC0  k0, C0_STATUS
  NOP
  SW    k0, s7, 12
  ADDIU s7, s7, 16
  BNE   s6, zero, .override
  MFC0  k0, C0_CAUSE
  NOP
  BLTZ  k0, .bd
  MFC0  k0, C0_EPC
  NOP
  ADDIU k0, k0, 4
  JR    k0
  RFE
.bd:
  NOP
  ADDIU k0, k0, 8
  JR    k0
  RFE
.override:
  MOVE  k0, s6                ; (younger than the MFC0 in the BNE delay slot: wins)
  MOVE  s6, zero
  JR    k0
  RFE
ENDSEGMENT

SEGMENT code, 0x80001000
  LI    a0, 0x7FFFFFFF
  ADDIU a1, zero, 1
e1:
  SYSCALL
  ADDIU s1, s1, 1
e2:
  BREAK
  ADDIU s1, s1, 1
e3:
  WORD  0x5C000000            ; primary opcode 23: reserved
  ADDIU s1, s1, 1
e4:
  ADD   t0, a0, a1            ; 0x7FFFFFFF + 1 overflows
  ADDIU s1, s1, 1
e5:
  LW    t1, s0, 1             ; misaligned load
  ADDIU s1, s1, 1
e6:
  SH    t1, s0, 3             ; misaligned store
  ADDIU s1, s1, 1
e7:
  ADDI  t2, a0, 1             ; overflows
  ADDIU s1, s1, 1
b8:
  BEQ   zero, zero, after8    ; taken, target = after the delay slot
  BREAK                       ; in the delay slot: BD, EPC = b8
after8:
  ADDIU s1, s1, 1
e9:
  MFC1  t3, 0                 ; CU1 = 0: CpU, CE = 1
  ADDIU s1, s1, 1
e10:
  SYSCALL                     ; CE stays 1
  ADDIU s1, s1, 1
  LA    s6, resume11
  LI    t4, 0x80001002
  JR    t4                    ; the fetch of 0x80001002 raises AdEL; EPC = BadVAddr = 0x80001002
  NOP
resume11:
  LI    t6, 0xB0000000        ; kseg1, pa 0x10000000: nothing there
e12:
  LW    t5, t6, 0             ; DBE
  ADDIU s1, s1, 1
  LA    s6, resume13
  JR    t6                    ; IBE on the fetch; EPC = 0xB0000000
  NOP
resume13:
b14:
  BNE   zero, zero, resume13  ; not taken, but its delay slot is still a delay slot
  BREAK
  ADDIU s1, s1, 1
  HALT
ENDSEGMENT

MEMCHECK log, 0x200000
  dd e1,         0x00000020, 0,          0xFF30
  dd e2,         0x00000024, 0,          0xFF30
  dd e3,         0x00000028, 0,          0xFF30
  dd e4,         0x00000030, 0,          0xFF30
  dd e5,         0x00000010, 0x80100001, 0xFF30
  dd e6,         0x00000014, 0x80100003, 0xFF30
  dd e7,         0x00000030, 0x80100003, 0xFF30
  dd b8,         0x80000024, 0x80100003, 0xFF30
  dd e9,         0x1000002C, 0x80100003, 0xFF30
  dd e10,        0x10000020, 0x80100003, 0xFF30
  dd 0x80001002, 0x10000010, 0x80001002, 0xFF30
  dd e12,        0x1000001C, 0x80001002, 0xFF30
  dd 0xB0000000, 0x10000018, 0x80001002, 0xFF30
  dd b14,        0x90000024, 0x80001002, 0xFF30
ENDMEMCHECK
EXPECT_REG s1, 12
EXPECT_REG s7, 0x80200000 + 14 * 16
EXPECT_REG t0, 0x55
EXPECT_REG t1, 0x56
EXPECT_REG t2, 0x57
EXPECT_REG t3, 0x58
EXPECT_REG t5, 0x59
EXPECT_COP0 C0_STATUS, 0xFF3C
TEST_END
