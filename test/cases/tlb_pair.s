;
; tlb_pair.s - a pair of identical TLB entries leaves Status.TS alone.  Entries 0 and 1 both map
; VPN 0x00400000 under ASID 1 to PFN 0x3000, with the same EntryHi and EntryLo.  A load there
; matches both and reads pa 0x3000; TLBP finds entry 0, the lowest.  Status.TS stays clear:
; IRIX 5.3 makes such pairs in normal running, and a real machine runs IRIX, so it can't be
; shutting its TLB down for them (docs/irix-tlb.md).  Then entry 1 is pointed at PFN
; 0x4000: the pair differs now, and the next load (still entry 0's pa 0x3000) sets TS.
; tlb_ts.s is the pair that differs from the start.
;
%include "test.inc"
TEST "tlb_pair"
INIT_PC 0x80001000

SEGMENT code, 0x80001000
  LI    t0, 0x00400040          ; entries 0 and 1: VPN 0x00400000, ASID 1 -> PFN 0x3000
  MTC0  t0, C0_ENTRYHI
  LI    t0, 0x00003200
  MTC0  t0, C0_ENTRYLO
  MTC0  zero, C0_INDEX
  NOP
  TLBWI
  LI    t0, 0x100
  MTC0  t0, C0_INDEX
  NOP
  TLBWI
  NOP
  NOP
  LUI   a0, 0x0040
  LW    s0, a0, 0               ; both match, identical: pa 0x3000, no TS
  TLBP                          ; entry 0
  NOP
  MFC0  s1, C0_INDEX
  MFC0  s2, C0_STATUS
  NOP
  LI    t1, 0x00200000
  AND   s2, s2, t1              ; TS: clear
  LI    t0, 0x00004200          ; entry 1 -> PFN 0x4000: the two differ now
  MTC0  t0, C0_ENTRYLO
  LI    t0, 0x100
  MTC0  t0, C0_INDEX
  NOP
  TLBWI
  NOP
  NOP
  LW    s3, a0, 0               ; still entry 0, pa 0x3000; TS set
  MFC0  s4, C0_STATUS
  NOP
  AND   s4, s4, t1
  HALT
ENDSEGMENT

SEGMENT d1, 0x80003000
  dd 0x11111111
ENDSEGMENT

SEGMENT d2, 0x80004000
  dd 0x44444444
ENDSEGMENT

EXPECT_REG s0, 0x11111111
EXPECT_REG s1, 0x00000000
EXPECT_REG s2, 0x00000000
EXPECT_REG s3, 0x11111111
EXPECT_REG s4, 0x00200000
TEST_END
