;
; t_stream_md.s - timing: the HI/LO interlock stops instruction streaming
;
; Machine: irefill 8, rd_lat 8, rd_word 2, wr_lat 4, MULT 12, streaming on.  Start at word 0.
; Miss in cycle 1: A[i] = 9 + 2i, E = 23.
;
;    c1   RD 0x1000 misses: → 9; IF 0x1004 sequential                            (→ c10)
;   c10   ALU MULT: md_ready = 10 + 12 = 22.   RD 0x1004 waits for A[1] = 11      (→ c12)
;   c12   ALU MFLO: 22 > 12, the interlock is a stop event: the rest of the block first, → 23.
;         Now 23 >= 22: no interlock stall left.   RD 0x1008 (valid)              (→ c24)
;         (without the stop the MFLO would have run at 22 and the stream gone on)
;   c24   ALU LUI k1   c25 ALU SW   c26 MEM SW: start 26, done 30 ← the halt cycle    (end: 27)
;
;   stalls 8 + 1 + 11 = 20, bubbles 2: instret = 27 - 20 - 2 = 5
;
%include "test.inc"
TEST "t_stream_md"
CONFIG irefill, 8
CONFIG rd_lat, 8
CONFIG rd_word, 2
CONFIG wr_lat, 4
CONFIG istream, 1
INIT_REG t0, 7
INIT_REG t1, 6
SEGMENT code, 0x80001000
  MULT  t0, t1
  MFLO  t2
  HALT                            ; 0x1008 LUI, 0x100C SW, 0x1010 B, 0x1014 NOP
ENDSEGMENT
EXPECT_REG t2, 42
EXPECT_CYCLES 30
EXPECT_INSTRET 5
TEST_END
