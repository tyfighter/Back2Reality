;
; interrupts.s - a hardware interrupt pending from the start, then a software interrupt raised by
; MTC0 Cause, which proves the MTC0 commit timing (r3k.inc section 6).
;
; Initial state: pin Int0 asserted (Cause.IP2, bit 10), Status = IM2 | IM0(sw) | IEc = 0x501,
; BEV = 0.
;
; A. The very first instruction to reach ALU (start, 0x80001000) takes Int instead of executing:
;      log: EPC = start, Cause = 0x400 (IP2, ExcCode 0), Status pushed = 0x504.
;    The handler masks IM2 (the pin stays asserted), clears the software bits and returns to EPC
;    with RFE: Status = 0x104 → RFE → 0x101.
;
; B. MTC0 Cause = 0x100 (Sw0) at ALU in cycle c is committed at the start of cycle c+2, so the
;    instruction two after the MTC0 (x2) is the one interrupted:
;      log: EPC = x2, Cause = 0x500 (IP2 still reflects the pin, Sw0), Status pushed = 0x104.
;    x1, x2, x3 each execute exactly once: s2 = 1 + 2 + 4 = 7.  s1 counts executions of
;    `start` (interrupted once, then executed once): 1.
;
; Final: Status = 0x101, Cause = 0x400 (ExcCode 0, Sw cleared, pin still up).
;
%include "test.inc"
TEST "interrupts"
CONFIG init_status, 0x00000501
CONFIG init_pins, 1
INIT_PC 0x80001000
INIT_REG s7, 0x80200000

SEGMENT vec, 0x80000080
  MFC0  k0, C0_EPC
  NOP
  SW    k0, s7, 0
  MFC0  k0, C0_CAUSE
  NOP
  SW    k0, s7, 4
  MFC0  k0, C0_STATUS
  NOP
  SW    k0, s7, 8
  ADDIU s7, s7, 12
  LI    k1, 0xFFFFFBFF
  AND   k0, k0, k1              ; mask IM2
  MTC0  k0, C0_STATUS           ; committed 2 cycles later
  MTC0  zero, C0_CAUSE          ; clear Sw1:0
  NOP
  NOP                           ; both committed before RFE re-enables interrupts
  MFC0  k0, C0_EPC
  NOP
  JR    k0                      ; resume the interrupted instruction
  RFE
ENDSEGMENT

SEGMENT code, 0x80001000
start:
  ADDIU s1, s1, 1
  ORI   t0, zero, 0x100
  MTC0  t0, C0_CAUSE
x1:
  ADDIU s2, s2, 1
x2:
  ADDIU s2, s2, 2
x3:
  ADDIU s2, s2, 4
  HALT
ENDSEGMENT

MEMCHECK log, 0x200000
  dd start, 0x400, 0x504
  dd x2,    0x500, 0x104
ENDMEMCHECK
EXPECT_REG s1, 1
EXPECT_REG s2, 7
EXPECT_COP0 C0_STATUS, 0x101
EXPECT_COP0 C0_CAUSE, 0x400
TEST_END
