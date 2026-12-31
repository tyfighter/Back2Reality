;
; t_reset.s - timing: execution from the PROM after reset (kseg1, uncached, BEV = 1)
;
; Every uncached fetch stalls RD for W + rd_lat (8), W = cycles until the write buffer drains.
;
;   c0   IF 0xBFC00000                       ALU bubble
;   c1   RD fetch word 0: stall 8 → 9         ALU bubble          (cycle ends: 10)
;  c10   ALU ADDIU t0    RD word 1: 8 → 18                         (19)
;  c19   ALU ADDIU t1    RD word 2 (LUI): → 27                     (28)
;  c28   ALU LUI k1      RD word 3 (SW): → 36                      (37)
;  c37   ALU SW          RD word 4 (B): → 45                       (46)
;  c46   MEM SW: uncached store, start 46, done 46 + 4 = 50 ← the halt cycle
;        ALU B           RD word 5 (NOP): the write buffer is busy until 50: W = 4,
;                        S = 4 + 8 = 12 → 58                       (59: the run ends)
;
;  instret = 59 - (5 * 8 + 12) - 2 = 5
;
%include "test.inc"
TEST "t_reset"
SEGMENT prom, 0xBFC00000
  ADDIU t0, zero, 1
  ADDIU t1, zero, 2
  HALT
ENDSEGMENT
EXPECT_REG t0, 1
EXPECT_REG t1, 2
EXPECT_CYCLES 50
EXPECT_INSTRET 5
EXPECT_COP0 C0_STATUS, 0x00400000
TEST_END
