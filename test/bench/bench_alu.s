;
; bench_alu.s - a long running workload of ALU operations, shifts, cached loads and branches (no
; stores, no multiply/divide), for the core's speed on the simplest code.
;
%include "test.inc"
TEST "bench_alu"
CONFIG max_cycles, 0xF0000000
INIT_REG s0, 0x80100000
SEGMENT code, 0x80001000
  LI    s1, 2000000
  LI    s2, 0x12345678
  MOVE  s3, zero
  MOVE  s4, zero
.loop:
  ANDI  t0, s3, 0xFFC
  ADDU  t1, s0, t0
  LW    t2, t1, 0
  XOR   t3, t2, s2
  SLL   t4, t3, 3
  SRL   t5, t3, 7
  ADDU  t6, t4, t5
  ADDIU s3, s3, 4
  SLT   t7, t6, s2
  BEQ   t7, zero, .skip
  ADDU  s4, s4, t6
  XORI  s4, s4, 0x5A5A
.skip:
  LW    a0, t1, 4
  ADDIU a1, a0, 1
  OR    a2, a1, s4
  SRA   a3, a2, 2
  SUBU  v0, a3, a1
  NOR   v1, v0, a2
  LBU   t8, t1, 9
  ADDU  s4, s4, t8
  SLTU  t9, s4, s2
  ADDU  s2, s2, t9
  ADDIU s1, s1, -1
  BGTZ  s1, .loop
  NOP
  HALT
ENDSEGMENT
TEST_END
