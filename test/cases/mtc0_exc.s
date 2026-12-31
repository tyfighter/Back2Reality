;
; mtc0_exc.s - an exception taken by the instruction right after an MTC0 (r3k.inc section 6).
; The MTC0 commits at WB one cycle after the next instruction's ALU stage; an exception there
; must still come after it: the MTC0 commits first, then the KU/IE push, and an interrupt the
; new Status masks isn't taken at all.  (Ty, 2026-10-26.  The IRIX 5.3 kernel's splockspl raises
; the priority with MTC0 Status in a JR's delay slot; an interrupt at the next instruction must
; not undo it.)
;
; Initial state: Status = IM0(sw) | IEc = 0x101, no pins.  An MTC0 Cause of Sw0 at ALU in cycle
; c commits at the start of cycle c+2, so it interrupts the instruction two after it (as in
; interrupts.s); the MTC0 Status in between is that instruction's predecessor.
;
; A. MTC0 Cause = Sw0; MTC0 Status = IM7 | IM0 | IEc (0x8101); x2 takes the Int.  The handler
;    sees Status pushed from 0x8101: 0x8104 (without the fix: pushed 0x104, then overwritten by
;    0x8101 - the handler would run with IEc = 1).  Logged: EPC = int_a, Cause 0x100, Status 0x8104.
;    The handler clears Cause.Sw and returns to EPC: RFE → 0x8101.
; B. MTC0 Cause = Sw0; MTC0 Status = IM7 | IEc (0x8001, IM0 off); x2 would be interrupted under
;    the old Status, but the MTC0 commits first and masks it: no exception.  Sw0 stays pending:
;    s3 = Cause = 0x100.
; C. MTC0 Status = IEc (0x0001); SYSCALL right after it: logged EPC = sys_c, Cause 0x120 (Sw0
;    still pending, ExcCode 8), Status 0x0004 (pushed from 0x0001).  Resumed at EPC + 4.
;
; s2 collects one bit per instruction executed: 0x1F.  Final Status 0x0001, Cause 0x20.
;
%include "test.inc"
TEST "mtc0_exc"
CONFIG init_status, 0x00000101
INIT_PC 0x80001000
INIT_REG s7, 0x80200000

SEGMENT vec, 0x80000080
  MFC0  k0, C0_EPC
  NOP
  SW    k0, s7, 0
  MFC0  k1, C0_CAUSE
  NOP
  SW    k1, s7, 4
  MFC0  k0, C0_STATUS
  NOP
  SW    k0, s7, 8
  ADDIU s7, s7, 12
  MTC0  zero, C0_CAUSE          ; clear Sw
  MFC0  k0, C0_EPC
  ANDI  k1, k1, 0x7C
  ADDIU k1, k1, -0x20           ; ExcCode 8 (SYSCALL): resume after it
  BNE   k1, zero, .ret
  NOP
  ADDIU k0, k0, 4
.ret:
  JR    k0
  RFE
ENDSEGMENT

SEGMENT code, 0x80001000
  LI    t1, 0x00000100          ; Sw0
  LI    t2, 0x00008101          ; IM7 | IM0 | IEc
  LI    t3, 0x00008001          ; IM7 | IEc
  LI    t4, 0x00000001          ; IEc
  NOP
  NOP
  ; A
  MTC0  t1, C0_CAUSE
  MTC0  t2, C0_STATUS
int_a:
  ORI   s2, s2, 1               ; interrupted here, then executed
  ORI   s2, s2, 2
  NOP
  NOP
  ; B
  MTC0  t1, C0_CAUSE
  MTC0  t3, C0_STATUS
  ORI   s2, s2, 4               ; the Int the MTC0 masked: not taken
  ORI   s2, s2, 8
  MFC0  s3, C0_CAUSE
  NOP
  ; C
  MTC0  t4, C0_STATUS
sys_c:
  SYSCALL
  ORI   s2, s2, 0x10
  NOP
  NOP
  HALT
ENDSEGMENT
SEGMENT logarea, 0x80200000
  times 6 dd 0
ENDSEGMENT
MEMCHECK log, 0x200000
  dd 0x80001030, 0x00000100, 0x00008104
  dd 0x8000105C, 0x00000120, 0x00000004
ENDMEMCHECK
EXPECT_REG   s2, 0x1F
EXPECT_REG   s3, 0x00000100
EXPECT_COP0  C0_STATUS, 0x00000001
EXPECT_COP0  C0_CAUSE, 0x00000020
TEST_END
