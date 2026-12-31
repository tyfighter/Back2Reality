;
; t_stream_stops.s - timing: a D-cache miss stops instruction streaming
;
; Machine: irefill 8, drefill 1, rd_lat 8, rd_word 2, wr_lat 4, streaming on.  Start at word 0
; of 0x80001000.  Miss in cycle 1: A[i] = 9 + 2i, E = 23, S = A[0] - 1 = 8.
;
;    c1   RD 0x1000 misses: → 9; IF 0x1004 sequential                            (→ c10)
;   c10   ALU LUI s0     RD 0x1004 waits for A[1] = 11                           (→ c12)
;   c12   ALU LW t0      RD 0x1008 waits for A[2] = 13                           (→ c14)
;   c14   MEM LW misses the D-cache: a stop event, the rest of the block first (→ 23), then
;         the D refill S = 8 → 31.  ALU ADDIU t1.  RD 0x100C (valid: the stop validated it)
;         IF 0x1010: no stream any more                                          (→ c32)
;   c32   ALU LUI k1   c33 ALU SW   c34 MEM SW: start 34, done 38 ← the halt cycle   (end: 35)
;
;   stalls 8 + 1 + 1 + 9 + 8 = 27, bubbles 2: instret = 35 - 27 - 2 = 6
;
%include "test.inc"
TEST "t_stream_dmiss"
CONFIG irefill, 8
CONFIG drefill, 1
CONFIG rd_lat, 8
CONFIG rd_word, 2
CONFIG wr_lat, 4
CONFIG istream, 1
SEGMENT code, 0x80001000
  LUI   s0, 0x8010
  LW    t0, s0, 0
  ADDIU t1, zero, 5
  HALT                            ; 0x100C LUI, 0x1010 SW, 0x1014 B, 0x1018 NOP
ENDSEGMENT
SEGMENT data, 0x80100000
  dd 0x12345678
ENDSEGMENT
EXPECT_REG t0, 0x12345678
EXPECT_REG t1, 5
EXPECT_CYCLES 38
EXPECT_INSTRET 6
TEST_END
