;
; dtlb_slot.s - two pages that share one entry of r3k's data translation cache, and TLB writes
; that must reach it.  The cache (r3k.inc section 11) gives VPN v the entry (v ^ (v >> 10)) mod
; 1024, so VPN 0x00001 (va 0x00001000) and VPN 0x00400 (va 0x00400000) share entry 1.  Kernel
; mode, ASID 0, non-global TLB entries:
;   entry 0: va 0x00001000 -> pa 0x3000, then pa 0x6000
;   entry 1: va 0x00400000 -> pa 0x4000, then pa 0x5000
;   entry 2: va 0x7fffd000 -> pa 0x7000 (a user stack page)
;   entry 3: va 0xffffd000 -> pa 0x8000 (IRIX's u-area page: VPN[17:12] as the stack's)
; Each rewrite comes right after a load through the entry it changes, while that translation is
; cached: a TLB write that emptied the wrong cache entry would leave the old page answering.
;
%include "test.inc"
TEST "dtlb_slot"
INIT_PC 0x80001000

SEGMENT code, 0x80001000
  LI    t0, 0x00001000          ; entry 0: VPN 0x00001 -> PFN 0x3000
  MTC0  t0, C0_ENTRYHI
  LI    t0, 0x00003200          ; PFN | V
  MTC0  t0, C0_ENTRYLO
  MTC0  zero, C0_INDEX
  NOP
  TLBWI
  LI    t0, 0x00400000          ; entry 1: VPN 0x00400 -> PFN 0x4000
  MTC0  t0, C0_ENTRYHI
  LI    t0, 0x00004200
  MTC0  t0, C0_ENTRYLO
  LI    t0, 0x100
  MTC0  t0, C0_INDEX
  NOP
  TLBWI
  LI    t0, 0x7FFFD000          ; entry 2: VPN 0x7fffd -> PFN 0x7000
  MTC0  t0, C0_ENTRYHI
  LI    t0, 0x00007200
  MTC0  t0, C0_ENTRYLO
  LI    t0, 0x200
  MTC0  t0, C0_INDEX
  NOP
  TLBWI
  LI    t0, 0xFFFFD000          ; entry 3: VPN 0xffffd -> PFN 0x8000
  MTC0  t0, C0_ENTRYHI
  LI    t0, 0x00008200
  MTC0  t0, C0_ENTRYLO
  LI    t0, 0x300
  MTC0  t0, C0_INDEX
  NOP
  TLBWI
  MTC0  zero, C0_ENTRYHI        ; ASID 0
  NOP
  NOP
  LI    a0, 0x00001000
  LUI   a1, 0x0040
  LW    s0, a0, 0               ; pa 0x3000
  LW    s1, a1, 0               ; pa 0x4000, cached in entry 1 (0x00001000 leaves it)
  LI    t0, 0x00400000          ; entry 1 now -> PFN 0x5000
  MTC0  t0, C0_ENTRYHI
  LI    t0, 0x00005200
  MTC0  t0, C0_ENTRYLO
  LI    t0, 0x100
  MTC0  t0, C0_INDEX
  NOP
  TLBWI
  NOP
  LW    s2, a1, 0               ; pa 0x5000
  LW    s3, a0, 0               ; pa 0x3000, cached in entry 1 again
  LI    t0, 0x00001000          ; entry 0 now -> PFN 0x6000
  MTC0  t0, C0_ENTRYHI
  LI    t0, 0x00006200
  MTC0  t0, C0_ENTRYLO
  MTC0  zero, C0_INDEX
  NOP
  TLBWI
  NOP
  LW    s4, a0, 4               ; pa 0x6004
  LW    s5, a1, 4               ; pa 0x5004
  LI    a2, 0x7FFFD000
  LI    a3, 0xFFFFD000
  LW    s6, a2, 0               ; pa 0x7000
  LW    s7, a3, 0               ; pa 0x8000
  LW    t1, a2, 4               ; pa 0x7004
  LW    t2, a3, 4               ; pa 0x8004
  NOP
  HALT
ENDSEGMENT

SEGMENT d3, 0x80003000
  dd 0x33330000, 0x33330004
ENDSEGMENT
SEGMENT d4, 0x80004000
  dd 0x44440000, 0x44440004
ENDSEGMENT
SEGMENT d5, 0x80005000
  dd 0x55550000, 0x55550004
ENDSEGMENT
SEGMENT d6, 0x80006000
  dd 0x66660000, 0x66660004
ENDSEGMENT
SEGMENT d7, 0x80007000
  dd 0x77770000, 0x77770004
ENDSEGMENT
SEGMENT d8, 0x80008000
  dd 0x88880000, 0x88880004
ENDSEGMENT

EXPECT_REG s0, 0x33330000
EXPECT_REG s1, 0x44440000
EXPECT_REG s2, 0x55550000
EXPECT_REG s3, 0x33330000
EXPECT_REG s4, 0x66660004
EXPECT_REG s5, 0x55550004
EXPECT_REG s6, 0x77770000
EXPECT_REG s7, 0x88880000
EXPECT_REG t1, 0x77770004
EXPECT_REG t2, 0x88880004
TEST_END
