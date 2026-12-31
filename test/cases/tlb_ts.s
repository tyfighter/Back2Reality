;
; tlb_ts.s - mapped loads after a multiple TLB match has set Status.TS.  Entries 0 and 1 both
; map VPN 0x00400000 under ASID 1: a load there matches both, sets TS and reads through entry 0
; (the lowest: the model doesn't shut the TLB down, r3k.inc section 1).  Entry 1 then maps VPN
; 0x00500000 to PFN 0x4000, and a loop loads from it four times (so the page JIT runs those loads
; from a block).  Entry 1 is then pointed at PFN 0x5000, and the next load must read pa 0x5000.
;
; For the fast core's data translation cache (r4kmmu.asm k_xlate): TS is sticky, and a lookup
; that matches one entry is cached whether TS is set or not (until 2026-11-10, once TS was set,
; none was: every mapped access of a block left translated code).  A cached translation must go
; when its TLB entry is written.
;
%include "test.inc"
TEST "tlb_ts"
INIT_PC 0x80001000

SEGMENT code, 0x80001000
  LI    t0, 0x00400040          ; entry 0: VPN 0x00400000, ASID 1 -> PFN 0x3000
  MTC0  t0, C0_ENTRYHI
  LI    t0, 0x00003200
  MTC0  t0, C0_ENTRYLO
  MTC0  zero, C0_INDEX
  NOP
  TLBWI
  LI    t0, 0x00004200          ; entry 1: the same VPN and ASID -> PFN 0x4000
  MTC0  t0, C0_ENTRYLO
  LI    t0, 0x100
  MTC0  t0, C0_INDEX
  NOP
  TLBWI
  NOP
  NOP
  LUI   a0, 0x0040
  LW    s0, a0, 0               ; both match: TS, and entry 0's pa 0x3000
  LI    t0, 0x00500040          ; entry 1: VPN 0x00500000, ASID 1 -> PFN 0x4000
  MTC0  t0, C0_ENTRYHI
  NOP
  TLBWI
  NOP
  NOP
  LUI   a1, 0x0050
  MOVE  s1, zero
  LI    t1, 4
.loop:
  LW    t2, a1, 0               ; pa 0x4000
  NOP                           ; (the load delay slot)
  ADDU  s1, s1, t2
  ADDIU t1, t1, -1
  BGTZ  t1, .loop
  NOP
  LI    t0, 0x00005200          ; entry 1 -> PFN 0x5000 (EntryHi and Index as they are)
  MTC0  t0, C0_ENTRYLO
  NOP
  TLBWI
  NOP
  NOP
  LW    s2, a1, 0               ; pa 0x5000, not the translation from before
  MFC0  s3, C0_STATUS
  NOP
  LI    t0, 0x00200000
  AND   s3, s3, t0              ; TS
  HALT
ENDSEGMENT

SEGMENT d1, 0x80003000
  dd 0x11111111
ENDSEGMENT

SEGMENT d2, 0x80004000
  dd 0x10000001
ENDSEGMENT

SEGMENT d3, 0x80005000
  dd 0x66666666
ENDSEGMENT

EXPECT_REG s0, 0x11111111
EXPECT_REG s1, 0x40000004       ; 4 x 0x10000001
EXPECT_REG s2, 0x66666666
EXPECT_REG s3, 0x00200000
TEST_END
