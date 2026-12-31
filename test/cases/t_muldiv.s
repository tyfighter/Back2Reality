;
; t_muldiv.s - timing: the HI/LO interlock
;
; Machine: irefill 32, rd_lat 8, rd_word 1 → the first fetch misses and refills the whole
; program (24 words < 32) in S = 8 + 31 * 1 = 39 cycles.  MULT latency 12, DIV latency 35.
;
; Cycle by cycle (the cycle in which each instruction is in ALU):
;
;    c0   IF fetches word 0 (no window yet: slow path, kseg0)            ALU: bubble
;    c1   RD misses: stall 39 → the cycle completes at 40               ALU: bubble
;   c41   MULT          md_ready = 41 + 12 = 53
;   c42   NOP
;   c43   NOP
;   c44   MFLO          44 < 53: stall 9, executes at 53
;   c54   DIV           md_ready = 54 + 35 = 89
;   c55   MFHI          stall 34, executes at 89
;   c90   MULTU         md_ready = 102
;   c91..c102  12 NOPs
;  c103   MFLO          103 >= 102: no stall
;  c104   LUI k1        (HALT)
;  c105   SW            → MEM in c106: uncached store, write buffer empty:
;                         start 106, done 106 + wr_lat (4) = 110   ← the halt cycle
;  c106   B .           the run ends at the end of c106: now = 107
;
;  instret = 107 - stalls (39 + 9 + 34) - bubbles (2) = 23 = words 0..22
;
%include "test.inc"
TEST "t_muldiv"
CONFIG irefill, 32
CONFIG rd_lat, 8
CONFIG rd_word, 1
CONFIG wr_lat, 4
INIT_REG t0, 7
INIT_REG t1, 6
SEGMENT code, 0x80001000
  MULT  t0, t1
  NOP
  NOP
  MFLO  t2
  DIV   t0, t1
  MFHI  t3
  MULTU t0, t1
  %rep 12
  NOP
  %endrep
  MFLO  t4
  HALT
ENDSEGMENT
EXPECT_REG t2, 42
EXPECT_REG t3, 1
EXPECT_REG t4, 42
EXPECT_CYCLES 110
EXPECT_INSTRET 23
TEST_END
