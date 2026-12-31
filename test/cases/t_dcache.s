;
; t_dcache.s - timing and data: D-cache misses with a 4 word refill block, hits in the block,
; partial word stores (hit: merge, miss: invalidate), each costing one stall cycle.
;
; For the read-modify-write build (r3k.inc R3K_PSTORE; r3ktest_rmw.exe).  t_dcache_inval.s is
; the same program on the default build.
;
; Machine: irefill 32, drefill 4, rd_lat 8, rd_word 1, wr_lat 1, D-cache 64 KB.
; A D-cache refill costs S = W + 8 + 3 * 1 = 11 + W.
;
;   c41  LUI s0
;   c42  LW t0, 0      MEM c43: miss, refill words 0..3: S = 11 → 54    (cycle 43 ends: now 55)
;   c43  LW t1, 12     MEM c55: hit (same block)
;   c55  LW t2, 16     MEM c56: miss (block 4..7): S = 11 → 67          (now 68)
;   c56  SB t3, 1      MEM c68: partial store: stall 1 → 69; tag hit → byte merged into the
;                      cached word; write buffer: start 69, done 70
;   c68  LW t4, 0      MEM c70: hit, sees the merged byte
;   c70  SH t3, 0x40   MEM c71: partial store: stall 1 → 72; tag miss → line invalidated;
;                      write buffer: start max(72, 70) = 72, done 73
;   c71  LW t5, 0x40   MEM c73: miss (invalidated): W = 73 - 73 = 0, S = 11 → 84   (now 85)
;   c73  LUI k1
;   c85  SW (halt)     MEM c86: start 86, done 87  ← the halt cycle
;   c86  B .           now = 87
;
;   instret = 87 - (39 + 11 + 11 + 1 + 1 + 11) - 2 = 11
;
;   Data: word 0 = 0x11223344, word 3 = 0x55667788, word 4 = 0x99AABBCC, word 16 = 0xDDEEFF00
;   SB 0xA5 at byte 1 → word 0 = 0x11A53344 (cache and memory)
;   SH 0xA5A5 at 0x40 → word 16 = 0xA5A5FF00 in memory; the LW after it refills from memory
;
%include "test.inc"
TEST "t_dcache"
CONFIG pstore, 2                                 ; read-modify-write build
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
EXPECT_CYCLES 87
EXPECT_INSTRET 11
TEST_END
