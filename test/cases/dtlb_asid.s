;
; dtlb_asid.s - mapped loads of one VPN under two ASIDs, with Status.IM all set.  Two non-global
; TLB entries for VPN 0x00400000: ASID 1 → PFN 0x3000, ASID 3 → PFN 0x4000.  A load under ASID
; 1 must read pa 0x3000, then, after EntryHi's ASID becomes 3, the same va must read pa 0x4000,
; and back under ASID 1 pa 0x3000 again.
;
; For r3k's data translation cache (r3k.inc section 11): its keys hold the ASID and KUc, and
; must keep them apart from the rest of Status (IM here) - a key built from Status bits beside
; KUc would make ASIDs 1 and 3 look alike, and the second load would read pa 0x3000.
;
%include "test.inc"
TEST "dtlb_asid"
CONFIG init_status, 0x0000FF00
INIT_PC 0x80001000

SEGMENT code, 0x80001000
  LI    t0, 0x00400040          ; entry 0: VPN 0x00400000, ASID 1
  MTC0  t0, C0_ENTRYHI
  LI    t0, 0x00003200          ; PFN 0x3000 | V
  MTC0  t0, C0_ENTRYLO
  MTC0  zero, C0_INDEX
  NOP
  TLBWI
  LI    t0, 0x004000C0          ; entry 1: VPN 0x00400000, ASID 3
  MTC0  t0, C0_ENTRYHI
  LI    t0, 0x00004200          ; PFN 0x4000 | V
  MTC0  t0, C0_ENTRYLO
  LI    t0, 0x100
  MTC0  t0, C0_INDEX
  NOP
  TLBWI
  LUI   a0, 0x0040
  LI    t0, 0x00000040          ; ASID 1
  MTC0  t0, C0_ENTRYHI
  NOP
  NOP
  LW    s0, a0, 0               ; pa 0x3000
  LW    s3, a0, 4
  LI    t0, 0x000000C0          ; ASID 3
  MTC0  t0, C0_ENTRYHI
  NOP
  NOP
  LW    s1, a0, 0               ; pa 0x4000
  LI    t0, 0x00000040          ; ASID 1 again
  MTC0  t0, C0_ENTRYHI
  NOP
  NOP
  LW    s2, a0, 0               ; pa 0x3000
  NOP
  HALT
ENDSEGMENT

SEGMENT d1, 0x80003000
  dd 0x11111111, 0x33333333
ENDSEGMENT

SEGMENT d2, 0x80004000
  dd 0x44444444, 0x55555555
ENDSEGMENT

EXPECT_REG s0, 0x11111111
EXPECT_REG s1, 0x44444444
EXPECT_REG s2, 0x11111111
EXPECT_REG s3, 0x33333333
TEST_END
