;
; t_stream.s - timing: instruction streaming (r3k.inc section 4), no stop events
;
; Machine: irefill 8, rd_lat 8, rd_word 2, wr_lat 4, streaming on.  Execution starts at word 2
; of the block 0x80001000..0x8000101F.
;
; The miss in cycle 1: A[i] = 1 + 0 + 8 + 2i = 9 + 2i, so A[2] = 13 and E = A[7] = 23.
; The missed word executes when it arrives (S = 12), then each following word of the block
; executes as it arrives - every other cycle, since rd_word = 2:
;
;    c0   IF 0x1008                                 ALU bubble
;    c1   RD 0x1008 misses: refill + fixup, S = 12 → 13; IF 0x100C (sequential)   (→ c14)
;   c14   ALU ADDIU t0   RD 0x100C waits for A[3] = 15                           (→ c16)
;   c16   ALU ADDIU t1   RD 0x1010 waits for A[4] = 17                           (→ c18)
;   c18   ALU ADDIU t2   RD 0x1014 waits for A[5] = 19                           (→ c20)
;   c20   ALU LUI k1     RD 0x1018 waits for A[6] = 21                           (→ c22)
;   c22   ALU SW         RD 0x101C waits for A[7] = 23 = E: the stream is over    (→ c24)
;   c24   MEM SW: start 24, done 28  ← the halt cycle.   ALU B
;         (RD 0x1020 misses the next block, W = 28 - 24 = 4: S = 12; the run ends at 37)
;
;   stalls 12 + 5 + 12 = 29, bubbles 2: instret = 37 - 29 - 2 = 6
;   (without streaming the first instruction alone would have waited until cycle 23)
;
%include "test.inc"
TEST "t_stream"
CONFIG irefill, 8
CONFIG rd_lat, 8
CONFIG rd_word, 2
CONFIG wr_lat, 4
CONFIG istream, 1
INIT_PC 0x80001008
SEGMENT code, 0x80001000
  NOP
  NOP
  ADDIU t0, zero, 1               ; 0x1008: the first fetch
  ADDIU t1, zero, 2
  ADDIU t2, zero, 3
  HALT                            ; 0x1014 LUI, 0x1018 SW, 0x101C B, 0x1020 NOP
ENDSEGMENT
EXPECT_REG t0, 1
EXPECT_REG t1, 2
EXPECT_REG t2, 3
EXPECT_CYCLES 28
EXPECT_INSTRET 6
TEST_END
