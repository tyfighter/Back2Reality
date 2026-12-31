;
; t_random.s - timing: the Random register (63 down to 8, one step per cycle including stalls) as
; seen by MFC0 and used by TLBWR
;
; Machine: irefill 32: the first fetch refills the whole program, S = 8 + 31 = 39.
; Random(c) = 63 - (c mod 56).
;
;   c41  MFC0 t0, Random        63 - 41 = 22 → 0x1600
;   c42  NOP
;   c43  MFC0 t1, Random        20 → 0x1400
;   c44  LUI t2
;   c45  MTC0 EntryHi           committed at c47
;   c46  MTC0 EntryLo           committed at c48
;   c47  NOP
;   c48  TLBWR                  writes entry Random(48) = 15
;   c49  NOP
;   c50  TLBP                   finds entry 15: Index = 0xF00
;   c51  NOP
;   c52  MFC0 t3, Index         0xF00
;   c53  NOP
;   c54  LUI k1  c55 SW (MEM c56, done 60)  c56 B → the run ends at 57
;
%include "test.inc"
TEST "t_random"
CONFIG irefill, 32
SEGMENT code, 0x80001000
  MFC0  t0, C0_RANDOM
  NOP
  MFC0  t1, C0_RANDOM
  LUI   t2, 0x0040
  MTC0  t2, C0_ENTRYHI
  MTC0  zero, C0_ENTRYLO
  NOP
  TLBWR
  NOP
  TLBP
  NOP
  MFC0  t3, C0_INDEX
  NOP
  HALT
ENDSEGMENT
EXPECT_REG t0, 0x1600
EXPECT_REG t1, 0x1400
EXPECT_REG t3, 0xF00
EXPECT_CYCLES 60
EXPECT_INSTRET 16
TEST_END
