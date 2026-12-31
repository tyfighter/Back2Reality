;
; epc_fetch.s - an exception's handler can read the instruction at EPC: its page is in the TLB, for
; the instruction has just been fetched.  IRIX 5.3 does it on an interrupt out of user mode, before it
; has saved k0 and k1 (intrnorm: mfc0 k0, EPC; lw k1, 0(k0); in a delay slot 4(k0) too), and a miss
; there would put its refill's PTE and EPC into them.
;   The case: a call into another page, whose loads take more UTLB refills than TLBWR has entries, so
; that the caller's page is gone from the TLB when it returns.  Then in the caller, twelve times each:
;   1. SYSCALL, the first instruction after the return
;   2. ADD that overflows, further on in the same block
;   3. SW to a page that the TLB holds and that isn't dirty: Mod
;   4. SYSCALL in the delay slot of a branch in the page's last word, which the call returned to; the
;      slot's page, the next one, is the last that the callee has loaded from
; First in user mode, then all again in kernel mode, still at kuseg addresses.  The refill vector is
; IRIX 5.3's, so r3ktest -F -R does the refills itself (utlb_native.s): with -J a return then goes on
; in the caller's next block without a look at its page (r4kjit.asm t_end_ret), and until 2026-12-23
; the exceptions here were taken with that page missing.  IRIX 5.3 died of it within seconds of
; Performer's perfly on eight CPUs, at the lw k1, 0(k0).
;   An interrupt after the return is the R4000's test (test/r4k/cases/epc_fetch.s4): the way there is
; the same source.
;
; The handler adds up what it reads: s0 the words at EPC, s1 those at EPC + 4 (delay slots only), s2
; the EPCs, s3 the exceptions.  Anything but those four halts with 0xbad.
;
; The page table is at kseg2 0xff800000; TLB entry 1 maps its page for VPNs 0x400-0x7ff.  ASID 1.
;   0x00400000 -> pa 0x20000 V   the caller             0x00402000 -> pa 0x22000 V  the callee
;   0x00401000 -> pa 0x21000 V   the page after it      0x00403000 -> pa 0x23000 V  data, clean
;   0x00410000-0x00487fff -> pa 0x24000 V               the pages that empty the TLB (120)
;
%include "test.inc"
TEST "epc_fetch"
INIT_PC 0x80001000
INIT_REG t7, 0x7FFFFFFF
INIT_REG a3, 0x00403000

SEGMENT vec, 0x80000000
  dd 0x10000002                 ; b     0x8000000c        IRIX 5.3's MP UTLB vector
  dd 0x401a2000                 ; mfc0  $k0, Context
  dd 0x03600008                 ; jr    $k1
  dd 0x401b7000                 ; mfc0  $k1, EPC
  dd 0x8f5a0000                 ; lw    $k0, 0($k0)
  dd 0x00000000                 ; nop
  dd 0x409a1000                 ; mtc0  $k0, EntryLo
  dd 0x00000000                 ; nop
  dd 0x42000006                 ; tlbwr
  dd 0x03600008                 ; jr    $k1
  dd 0x42000010                 ; rfe
  times 21 dd 0
general:                        ; 0x80000080
  MFC0  k0, C0_EPC
  MFC0  v0, C0_CAUSE
  LW    k1, k0, 0               ; the instruction at EPC
  BGEZ  v0, .one
  ADDU  s0, s0, k1
  LW    k1, k0, 4               ; ... and the one in the delay slot
  NOP
  ADDU  s1, s1, k1
.one:
  ADDU  s2, s2, k0
  ADDIU s3, s3, 1
  ANDI  v1, v0, 0x7C
  ADDIU gp, zero, 0x20
  BEQ   v1, gp, .sys
  ADDIU gp, zero, 0x30          ; Ov
  BEQ   v1, gp, .next
  ADDIU gp, zero, 0x04          ; Mod
  BEQ   v1, gp, .next
  NOP
  ADDIU v0, zero, 0x0BAD
  HALT  v0
.sys:
  BNE   fp, zero, .done         ; the round's last
  NOP
.next:
  BLTZ  v0, .slot
  ADDIU k0, k0, 4
  JR    k0
  RFE
.slot:                          ; (in a delay slot: on at t9)
  JR    t9
  RFE
.done:
  BNE   s5, zero, .halt
  ADDIU s5, s5, 1
  LUI   k0, 0x0040              ; again, in kernel mode
  ADDIU fp, zero, 0
  JR    k0
  NOP
.halt:
  HALT
ENDSEGMENT

SEGMENT code, 0x80001000
  LI    t0, 0xFF801040          ; entry 1: the page table's page, VPN 0xff801, ASID 1
  MTC0  t0, C0_ENTRYHI
  LI    t0, 0x00010200          ; PFN 0x10000 | V
  MTC0  t0, C0_ENTRYLO
  LI    t0, 0x100
  MTC0  t0, C0_INDEX
  NOP
  TLBWI
  LI    t0, 0xFF800000          ; Context.PTEBase
  MTC0  t0, C0_CONTEXT
  LI    t0, 0x00000040          ; ASID 1
  MTC0  t0, C0_ENTRYHI
  LI    t0, 0x00000008          ; KUp = 1: RFE enters user mode (IEc and BEV clear)
  MTC0  t0, C0_STATUS
  LUI   k0, 0x0040
  NOP
  JR    k0
  RFE
ENDSEGMENT

SEGMENT caller, 0x00400000, 0x20000
  ADDIU s6, zero, 12
round:
  LUI   s7, 0x0040              ; the callee
  ORI   s7, s7, 0x2000
  JALR  s7                      ; 1.
  NOP
  SYSCALL
  JALR  s7                      ; 2.
  NOP
  ADDIU t5, t5, 1
  ADD   t6, t7, t7
  JALR  s7                      ; 3.
  NOP
  ADDIU t5, t5, 1
  SW    t5, a3, 0
  LA    t9, resume              ; 4.
  J     last
  NOP
resume:
  ADDIU s6, s6, -1
  BNE   s6, zero, round
  NOP
  ADDIU fp, zero, 1
  SYSCALL
  times (0xFF4 - ($ - $$)) / 4 dd 0
last:                           ; 0x00400ff4
  JALR  s7
  NOP
  BEQ   zero, zero, last        ; 0x00400ffc: the slot is the next page's first word (and the
ENDSEGMENT                      ; branch isn't gone back to: the handler goes on at t9)

SEGMENT after, 0x00401000, 0x21000
  SYSCALL
  dd 0x12340000
ENDSEGMENT

SEGMENT callee, 0x00402000, 0x22000
  LUI   a0, 0x0041
  ADDIU a1, zero, 120
.page:                          ; 15 cycles a round on the fast core, a refill included: Random
  LW    t0, a0, 0               ; names each of its 56 entries in 56 rounds
  ADDIU a1, a1, -1
  BNE   a1, zero, .page
  ADDIU a0, a0, 0x1000
  LW    t1, a3, 4               ; the clean page
  LUI   a2, 0x0040
  LW    t2, a2, 0x1004          ; the page after the caller
  ADDU  t3, t3, t0
  JR    ra
  ADDU  t4, t4, t2
ENDSEGMENT

SEGMENT ptab, 0x80010000
  dd 0x00020200, 0x00021200, 0x00022200, 0x00023200
  times 12 dd 0
  times 120 dd 0x00024200
ENDSEGMENT
SEGMENT clean, 0x80023000
  dd 0x55550000, 0x55550004
ENDSEGMENT
SEGMENT data, 0x80024000
  dd 0x00000101
ENDSEGMENT

EXPECT_REG s3, 2*(12*4 + 1)
EXPECT_REG s0, (2*(12*(0x0000000C + 0x01EF7020 + 0xACED0000 + 0x1000FFFD) + 0x0000000C)) & 0xFFFFFFFF
EXPECT_REG s1, (2*12*0x0000000C) & 0xFFFFFFFF
EXPECT_REG s2, (2*(12*(0x00400014 + 0x00400024 + 0x00400034 + 0x00400FFC) + 0x00400058)) & 0xFFFFFFFF
EXPECT_REG t3, (2*12*4*0x101) & 0xFFFFFFFF
EXPECT_REG t4, (2*12*4*0x12340000) & 0xFFFFFFFF
EXPECT_REG t1, 0x55550004
EXPECT_REG s5, 2
EXPECT_REG s6, 0
EXPECT_HALT 0
TEST_END
