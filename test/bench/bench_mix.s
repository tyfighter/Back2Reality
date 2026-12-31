;
; bench_mix.s - a long running integer workload for measuring emulation speed (not a test: it
; only has to halt).  build.ps1 builds it as build/bench/bench_mix.r3kt; by hand:
; nasm -f bin -Itest/ -Ir3k/ -o build/bench/bench_mix.r3kt test/bench/bench_mix.s
;
; 2,000,000 iterations of a loop of 30 instructions: ALU, shifts, loads and stores to a 4 KB
; buffer (cached, hitting), a multiply whose result is consumed late enough not to stall, and a
; data dependent branch.  ~60M instructions, a little over that in cycles.
;
%include "test.inc"
TEST "bench_mix"
CONFIG max_cycles, 0xF0000000
INIT_REG s0, 0x80100000
SEGMENT code, 0x80001000
  LI    s1, 2000000             ; iterations
  LI    s2, 0x12345678
  MOVE  s3, zero
  MOVE  s4, zero
.loop:
  ANDI  t0, s3, 0xFFC           ; buffer offset
  ADDU  t1, s0, t0
  LW    t2, t1, 0
  XOR   t3, t2, s2
  SLL   t4, t3, 3
  SRL   t5, t3, 7
  ADDU  t6, t4, t5
  MULTU t6, s2
  SW    t6, t1, 0
  ADDIU s3, s3, 4
  SLT   t7, t6, s2
  BEQ   t7, zero, .skip
  ADDU  s4, s4, t6              ; delay slot
  XORI  s4, s4, 0x5A5A
.skip:
  LW    a0, t1, 4
  ADDIU a1, a0, 1
  OR    a2, a1, s4
  SRA   a3, a2, 2
  SUBU  v0, a3, a1
  NOR   v1, v0, a2
  SH    v1, t1, 8
  LBU   t8, t1, 9
  ADDU  s4, s4, t8
  SLTU  t9, s4, s2
  ADDU  s2, s2, t9
  MFLO  t0                      ; 16 instructions after the MULTU: no stall
  ADDU  s4, s4, t0
  ADDIU s1, s1, -1
  BGTZ  s1, .loop
  NOP
  HALT
ENDSEGMENT
TEST_END
