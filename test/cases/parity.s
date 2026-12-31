;
; parity.s - cache parity: Status.PZ, Status.PE and the bad-parity flag (r3k.inc section 4)
;
; With PZ set every parity bit a store writes into a cache is 0.  Parity is odd, so a byte with
; an even number of 1 bits (0xFF, 0x03, 0x00) reads back bad; 0x01 is fine.  Reading a bad word:
;   a cached load        PE = 1, and the line is refilled from memory as if it had missed
;   an isolated load     PE = 1, the cache's word is returned, CM is the tag compare
; PE is sticky: MTC0 clears it by writing 1 and leaves it with 0.  (Inferred from IRIX 5.3 ide's
; cache function tests, 0xb00577f4 and 0xb005a66c.)
;
; D-cache 4 KB.  Memory word at pa 0x100000 (s0) = 0x11111111.  Every step reads Status (or a
; register) after a NOP.
;
;   1  IsC | PZ: isolated SW 0xFFFFFFFF to s0 - into the cache only, with bad parity
;      PZ: a cached LW of s0 finds the bad word: refilled   a3 = 0x11111111, t1 = 0x001C0000
;      (PZ | PE | CM)
;   2  LW s0 again: a clean hit; PE stays, CM clears         t2 = 0x11111111, t3 = 0x00140000
;   3  MTC0 PZ (PE written 0): PE stays                     t4 = 0x00140000
;      MTC0 PZ | PE (PE written 1): PE cleared              t5 = 0x00040000
;   4  SW 0x01010101 (odd bytes: good) then LW: a hit, no PE                    t6 = 0x00040000
;      SW 0x03010101 (0x03 is even: bad) then LW: PE, refilled from memory, which the store
;      wrote through                                         t7 = 0x03010101, t8 = 0x001C0000
;   5  IsC | PZ | PE (clears PE): isolated SW 0xFFFFFFFF, isolated LW: the cache's word, PE,
;      CM clear (the tag matches)                            t9 = 0xFFFFFFFF, s3 = 0x00150000
;   6  IsC | PE (PZ off, clears PE): isolated SW 0xFFFFFFFF and LW: good parity  s4 = 0x00010000
;   7  IsC | SwC | PZ: isolated SW 0xFFFFFFFF into the I-cache RAM, bad parity;
;      SwC | PZ | PE (clears PE): a swapped LW finds it: PE, refilled from memory
;                                                            s5 = 0x03010101, s6 = 0x001E0000
;   8  IsC | SwC | PZ | PE (clears PE): isolated SW 0xFFFFFFFF to 0x80002000 - into the I-cache
;      RAM, bad parity, for an address not fetched yet.  Status 0, then jump there: the fetch
;      finds the bad word, sets PE and refetches the real instruction from memory
;                                                            s7 = 0x77, s2 = 0x00100000
;
%include "test.inc"
TEST "parity"
CONFIG dcache_size, 0x1000
CONFIG init_status, 0
SEGMENT code, 0x80001000
  LUI   s0, 0x8010              ; 0x80100000
  LI    a0, 0xFFFFFFFF
  LI    a1, 0x00050000          ; 1: IsC | PZ
  MTC0  a1, C0_STATUS
  NOP
  NOP
  SW    a0, s0, 0
  LI    a1, 0x00040000          ;    PZ
  MTC0  a1, C0_STATUS
  NOP
  NOP
  LW    a3, s0, 0
  NOP
  MFC0  t1, C0_STATUS
  LW    t2, s0, 0               ; 2
  NOP
  MFC0  t3, C0_STATUS
  LI    a1, 0x00040000          ; 3: PE written 0
  MTC0  a1, C0_STATUS
  NOP
  NOP
  MFC0  t4, C0_STATUS
  LI    a1, 0x00140000          ;    PE written 1
  MTC0  a1, C0_STATUS
  NOP
  NOP
  MFC0  t5, C0_STATUS
  LI    a2, 0x01010101          ; 4
  SW    a2, s0, 0
  LW    t0, s0, 0
  NOP
  MFC0  t6, C0_STATUS
  LI    a2, 0x03010101
  SW    a2, s0, 0
  LW    t7, s0, 0
  NOP
  MFC0  t8, C0_STATUS
  LI    a1, 0x00150000          ; 5: IsC | PZ | PE
  MTC0  a1, C0_STATUS
  NOP
  NOP
  SW    a0, s0, 0
  LW    t9, s0, 0
  NOP
  MFC0  s3, C0_STATUS
  LI    a1, 0x00110000          ; 6: IsC | PE
  MTC0  a1, C0_STATUS
  NOP
  NOP
  SW    a0, s0, 0
  LW    t0, s0, 0
  NOP
  MFC0  s4, C0_STATUS
  LI    a1, 0x00070000          ; 7: IsC | SwC | PZ
  MTC0  a1, C0_STATUS
  NOP
  NOP
  SW    a0, s0, 0
  LI    a1, 0x00160000          ;    SwC | PZ | PE
  MTC0  a1, C0_STATUS
  NOP
  NOP
  LW    s5, s0, 0
  NOP
  MFC0  s6, C0_STATUS
  LI    a1, 0x00170000          ; 8: IsC | SwC | PZ | PE
  MTC0  a1, C0_STATUS
  NOP
  NOP
  LI    a2, 0x80002000          ;    target
  SW    a0, a2, 0               ;    the I-cache RAM entry for target, bad parity
  MTC0  zero, C0_STATUS
  NOP
  NOP
  JR    a2
  NOP
ENDSEGMENT
SEGMENT target_code, 0x80002000
target:
  ORI   s7, zero, 0x77          ; fetched with a parity error, then from memory
  NOP
  MFC0  s2, C0_STATUS
  HALT
ENDSEGMENT
SEGMENT data, 0x80100000
  dd 0x11111111
ENDSEGMENT
EXPECT_REG a3, 0x11111111
EXPECT_REG t0, 0xFFFFFFFF
EXPECT_REG t1, 0x001C0000
EXPECT_REG t2, 0x11111111
EXPECT_REG t3, 0x00140000
EXPECT_REG t4, 0x00140000
EXPECT_REG t5, 0x00040000
EXPECT_REG t6, 0x00040000
EXPECT_REG t7, 0x03010101
EXPECT_REG t8, 0x001C0000
EXPECT_REG t9, 0xFFFFFFFF
EXPECT_REG s3, 0x00150000
EXPECT_REG s4, 0x00010000
EXPECT_REG s5, 0x03010101
EXPECT_REG s6, 0x001E0000
EXPECT_REG s7, 0x00000077
EXPECT_REG s2, 0x00100000
TEST_END
