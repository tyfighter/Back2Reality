;
; t_fpu.s - timing: the R3010 interlocks and the compare → branch delay
;
; Machine: irefill 32, rd_lat 8, rd_word 1 → the first fetch misses and refills the whole
; program (20 words) in S = 8 + 31 = 39 cycles (as in t_muldiv).  f0 = 1.0, f1 = 3.0.
;
; Latencies (r3k.inc section 13): ADD 2, MUL.S 4, MUL.D 5, DIV.S 12; MUL and DIV occupy their
; unit for the whole latency, the add unit is pipelined.  The cycle in which each instruction is
; in ALU:
;
;    c0, c1  bubbles (c1: the refill stall, 39 → c41)
;   c41   ADD.S f2         f2 ready at 43
;   c42   MFC1 t0, f2      stall 1, executes at 43
;   c44   MUL.D f4         f4/f5 ready at 49, multiply unit busy until 49
;   c45   ADD.D f10, f4    stall 4 (f4), issues at 49: ready 51
;   c50   DIV.S f12        ready 62, divide unit busy until 62
;   c51   DIV.S f13        the divide unit: stall 11, issues at 62: ready 74
;   c63   C.EQ.S f0, f0    C = 1, visible from 65
;   c64   BC1T             sees the old C (0): not taken
;   c65   NOP              (delay slot)
;   c66   ORI s1, 1
;   c67   BC1T             sees C = 1: taken
;   c68   NOP              (delay slot; the ORI s1, 2 after it is skipped)
;   c69   CFC1 t1, 31      waits for every operation (74): stall 5, executes at 74
;   c75   MUL.S f14        ready 79
;   c76   MFC1 t2, f14     stall 3, executes at 79
;   c80   LUI k1   c81 SW   c82 MEM: start 82, done 82 + wr_lat (4) = 86 ← the halt cycle
;   c82   B .              the run ends at the end of c82: now = 83
;
;  stalls 39 + 1 + 4 + 11 + 5 + 3 = 63, bubbles 2: instret = 83 - 63 - 2 = 18
;
;  FCR31 at the CFC1 and at the end: C | Flags.I (1/3 is inexact) = 0x00800004.
;
%include "test.inc"
TEST "t_fpu"
CONFIG irefill, 32
CONFIG rd_lat, 8
CONFIG rd_word, 1
CONFIG wr_lat, 4
CONFIG init_status, 0x20400000                   ; CU1, BEV
INIT_FGR 0, 0x3F800000
INIT_FGR 1, 0x40400000
SEGMENT code, 0x80001000
  ADD.S  f2, f0, f1
  MFC1   t0, f2
  MUL.D  f4, f6, f8
  ADD.D  f10, f4, f6
  DIV.S  f12, f0, f1
  DIV.S  f13, f0, f1
  C.EQ.S f0, f0
  BC1T   .skip1
  NOP
  ORI    s1, s1, 1
.skip1:
  BC1T   .skip2
  NOP
  ORI    s1, s1, 2
.skip2:
  CFC1   t1, 31
  MUL.S  f14, f0, f1
  MFC1   t2, f14
  HALT
ENDSEGMENT
EXPECT_REG   t0, 0x40800000
EXPECT_REG   t1, 0x00800004
EXPECT_REG   t2, 0x40400000
EXPECT_REG   s1, 1
EXPECT_FCR31 0x00800004
EXPECT_CYCLES 86
EXPECT_INSTRET 18
TEST_END
