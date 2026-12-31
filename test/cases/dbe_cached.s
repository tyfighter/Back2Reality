;
; dbe_cached.s - DBE on a cached load: the D-cache refill's bus read fails (kseg0 pa 0x10000000:
; nothing there).  exceptions.s covers the uncached case; this one goes through the refill path
; (r3k.inc section 4: the miss sets Status.CM first, and the cache is left as it was), in the
; fused loop of r3k as well as in the general one.
;
; The handler logs EPC, Cause, BadVAddr and Status, four words per exception, at s7 (0x80200000),
; then resumes at EPC + 4, or at EPC + 8 with Cause.BD.  Initial Status = 0x0000FF0C (IM = all,
; KUp = IEp = 1, kernel, interrupts off): each exception logs 0xFF30 | CM (the miss set it) and
; RFE gives back 0xFF3C | CM.  BadVAddr stays 0 (a bus error doesn't write it).
;
;   e1  LW in sequence                               Cause 0x0000001C   EPC = e1
;   b2  LW in the delay slot of a taken branch       Cause 0x8000001C   EPC = b2
;   e3  LBU, the instruction after it reads rt       Cause 0x0000001C   EPC = e3
;
; s1 counts the instructions after each faulting one: nullified when the exception is taken,
; they execute once after the handler.  The loads' destinations keep their initial values.
;
%include "test.inc"
TEST "dbe_cached"
CONFIG init_status, 0x0000FF0C
INIT_PC 0x80001000
INIT_REG s7, 0x80200000
INIT_REG t6, 0x90000000
INIT_REG t5, 0x59
INIT_REG t7, 0x5A
INIT_REG t8, 0x5B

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
ENDSEGMENT

SEGMENT code, 0x80001000
e1:
  LW    t5, t6, 0             ; DBE
  ADDIU s1, s1, 1
b2:
  BEQ   zero, zero, after2    ; taken, target = after the delay slot
  LW    t7, t6, 4             ; DBE in the delay slot: BD, EPC = b2
after2:
  ADDIU s1, s1, 1
e3:
  LBU   t8, t6, 9             ; DBE
  ADDU  s1, s1, t8            ; (would add 0x5B if the load's rt were written)
  ADDIU s1, s1, 1
  HALT
ENDSEGMENT

MEMCHECK log, 0x200000
  dd e1,         0x0000001C, 0,          0x0008FF30
  dd b2,         0x8000001C, 0,          0x0008FF30
  dd e3,         0x0000001C, 0,          0x0008FF30
ENDMEMCHECK
EXPECT_REG s1, 0x5B + 3
EXPECT_REG s7, 0x80200000 + 3 * 16
EXPECT_REG t5, 0x59
EXPECT_REG t7, 0x5A
EXPECT_REG t8, 0x5B
EXPECT_COP0 C0_STATUS, 0x0008FF3C
TEST_END
