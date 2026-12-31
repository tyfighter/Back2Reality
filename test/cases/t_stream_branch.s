;
; t_stream_branch.s - timing: a taken branch stops instruction streaming
;
; Machine: irefill 8, rd_lat 8, rd_word 2, wr_lat 4, streaming on.  Start at word 1 of
; 0x80002000..0x8000201F.  A[i] = 9 + 2i (miss in cycle 1), E = 23.
;
;    c1   RD 0x2004 misses: S = A[1] - 1 = 10 → 11; IF 0x2008 sequential          (→ c12)
;   c12   ALU ADDIU t0   RD 0x2008 waits for A[2] = 13                           (→ c14)
;   c14   ALU BEQ (taken, target 0x2018)   RD 0x200C (delay slot) waits for A[3] = 15
;         IF fetches 0x2018: not the next sequential word → stop: the rest of the block
;         is refilled first, stall E - 15 = 8 → 23                                (→ c24)
;   c24   ALU ADDIU t1 (delay slot)   RD 0x2018 (valid now)
;   c25   ALU ADDIU t3   RD 0x201C    IF 0x2020
;   c26   ALU LUI k1     RD 0x2020 misses the next block: W = 0, A'[0] = 34, m = 0: S = 8
;         → 34, E' = 48; IF 0x2024 sequential                                    (→ c35)
;   c35   ALU SW         RD 0x2024 waits for A'[1] = 36                          (→ c37)
;   c37   MEM SW: start 37, done 41  ← the halt cycle.   ALU B . (taken, to 0x2024)
;         RD 0x2028 waits for A'[2] = 38; IF 0x2024 is not sequential: stop, → 48  (end: 49)
;
;   stalls 10 + 1 + 1 + 8 + 8 + 1 + 1 + 10 = 40, bubbles 2: instret = 49 - 40 - 2 = 7
;   t2 is never written (the branch skips it)
;
%include "test.inc"
TEST "t_stream_branch"
CONFIG irefill, 8
CONFIG rd_lat, 8
CONFIG rd_word, 2
CONFIG wr_lat, 4
CONFIG istream, 1
INIT_PC 0x80002004
SEGMENT code, 0x80002000
  NOP
  ADDIU t0, zero, 1               ; 0x2004: the first fetch
  BEQ   zero, zero, target        ; 0x2008
  ADDIU t1, zero, 2               ; 0x200C delay slot
  ADDIU t2, zero, 99              ; 0x2010 skipped
  ADDIU t2, zero, 99              ; 0x2014 skipped
target:
  ADDIU t3, zero, 4               ; 0x2018
  HALT                            ; 0x201C LUI, 0x2020 SW, 0x2024 B, 0x2028 NOP
ENDSEGMENT
EXPECT_REG t0, 1
EXPECT_REG t1, 2
EXPECT_REG t2, 0
EXPECT_REG t3, 4
EXPECT_CYCLES 41
EXPECT_INSTRET 7
TEST_END
