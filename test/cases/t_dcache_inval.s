;
; t_dcache_inval.s - t_dcache.s on the default build, where a partial word store to a cached
; address invalidates the line with no stall (r3k.inc section 4, R3K_PSTORE_INVAL: Power Series)
;
; Machine: irefill 32, drefill 4, rd_lat 8, rd_word 1, wr_lat 1, D-cache 64 KB.
; A D-cache refill costs S = W + 8 + 3 * 1 = 11 + W.
;
;   c41  LUI s0
;   c42  LW t0, 0      MEM c43: miss, refill words 0..3: S = 11 → 54    (cycle 43 ends: now 55)
;   c43  LW t1, 12     MEM c55: hit (same block)
;   c55  LW t2, 16     MEM c56: miss (block 4..7): S = 11 → 67          (now 68)
;   c56  SB t3, 1      MEM c68: partial store: no stall, word 0's line invalidated although it
;                      held word 0 (a hit makes no difference); write buffer: start 68, done 69
;   c68  LW t4, 0      MEM c69: miss (invalidated): W = 69 - 69 = 0, S = 11 → 80   (now 81)
;                      the refill reads the merged byte from memory
;   c69  SH t3, 0x40   MEM c81: partial store: no stall, invalidates word 16's (empty) line;
;                      write buffer: start max(81, 69) = 81, done 82
;   c81  LW t5, 0x40   MEM c82: miss: W = 82 - 82 = 0, S = 11 → 93                 (now 94)
;   c82  LUI k1
;   c94  SW (halt)     MEM c95: start 95, done 96  ← the halt cycle
;   c95  B .           now = 96
;
;   instret = 96 - (39 + 11 + 11 + 11 + 11) - 2 = 11
;
;   Data as in t_dcache: word 0 = 0x11A53344 in memory, word 16 = 0xA5A5FF00; both loads after
;   the partial stores refill from memory and see them.
;
%include "test.inc"
TEST "t_dcache_inval"
CONFIG pstore, 1                                 ; invalidate build (the default)
CONFIG irefill, 32
CONFIG drefill, 4
CONFIG rd_lat, 8
CONFIG rd_word, 1
CONFIG wr_lat, 1
INIT_REG t3, 0xA5A5
SEGMENT code, 0x80001000
  LUI s0, 0x8010
  LW  t0, s0, 0
  LW  t1, s0, 12
  LW  t2, s0, 16
  SB  t3, s0, 1
  LW  t4, s0, 0
  SH  t3, s0, 0x40
  LW  t5, s0, 0x40
  HALT
ENDSEGMENT
SEGMENT data, 0x80100000
  dd 0x11223344, 0, 0, 0x55667788, 0x99AABBCC
  times 11 dd 0
  dd 0xDDEEFF00
ENDSEGMENT
MEMCHECK result, 0x100000
  dd 0x11A53344
ENDMEMCHECK
MEMCHECK result2, 0x100040
  dd 0xA5A5FF00
ENDMEMCHECK
EXPECT_REG t0, 0x11223344
EXPECT_REG t1, 0x55667788
EXPECT_REG t2, 0x99AABBCC
EXPECT_REG t4, 0x11A53344
EXPECT_REG t5, 0xA5A5FF00
EXPECT_CYCLES 96
EXPECT_INSTRET 11
TEST_END
