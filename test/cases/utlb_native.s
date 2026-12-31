;
; utlb_native.s - IRIX 5.3's UTLB refill vector, word for word, and what its refills leave.  With
; r3ktest -F -R the fast core refills these misses itself (r3kfast.asm fx_refill, docs/irix-tlb.md);
; on the accurate core, and on the fast core without -R, the handler runs.  Every one of them must
; leave the same state, which this checks: k0 (the PTE) and k1 (EPC) after a refill, the KU/IE
; stack, the registers an exception taken after a refill finds (the log), the accesses through
; the entries the refills wrote, and the last of those entries (found by TLBP: which entry Random
; named differs between the cores).
;
; The linear page table is at kseg2 0xff800000 (Context.PTEBase).  Its page for VPNs 0x400-0x7ff,
; 0xff801000, is mapped by TLB entry 1 (TLBWR never picks 0-7) to pa 0x10000.  ASID 1.
;   VPN 0x400 -> pa 0x20000 V    user code          VPN 0x404 -> pa 0x24000 D V  data
;   VPN 0x401 -> pa 0x21000 D V  data               VPN 0x405 -> pa 0x25000 V    user code
;   VPN 0x402 -> pa 0x22000 V    data, clean        VPN 0x406 -> pa 0x26000 D V  data
;   VPN 0x403 -> pa 0x23000      invalid
;
; The refills, in order:
;   #0 kernel mode, LW 0x00404008 (pc 0x80001060), Status 0x24: the push and the RFE leave 0x14
;      (KUo/IEo take KUp/IEp's values)
;   #1 user LW 0x00401000 (pc 0x00400008)
;   #2 user SW 0x00402000 (pc 0x00400024): the retried store takes Mod (log 1)
;   #3 user LW 0x00403000 (pc 0x00400034): the retried load takes TLBL, invalid entry (log 2)
;   #4 user LW 0x00406000 in BEQ's delay slot (pc 0x00400044): EPC = the BEQ, which runs again
;   #5 user fetch of 0x00405000, JR's target: EPC 0x00405000
; then SYSCALL (log 3).  The log: EPC, Cause, BadVAddr, Context, EntryHi, EntryLo, Status & 0x3F
; (CM masked out: the fast core doesn't keep it).
;
%include "test.inc"
TEST "utlb_native"
INIT_PC 0x80001000
INIT_REG s7, 0x80200000
INIT_REG t3, 0x33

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
  NOP
  SW    k0, s7, 0
  MFC0  k0, C0_CAUSE
  NOP
  SW    k0, s7, 4
  MFC0  k0, C0_BADVADDR
  NOP
  SW    k0, s7, 8
  MFC0  k0, C0_CONTEXT
  NOP
  SW    k0, s7, 12
  MFC0  k0, C0_ENTRYHI
  NOP
  SW    k0, s7, 16
  MFC0  k0, C0_ENTRYLO
  NOP
  SW    k0, s7, 20
  MFC0  k0, C0_STATUS
  NOP
  ANDI  k0, k0, 0x3F
  SW    k0, s7, 24
  ADDIU s7, s7, 28
  MFC0  k0, C0_CAUSE
  NOP
  ANDI  k0, k0, 0x7C
  ADDIU k1, zero, 0x20
  BEQ   k0, k1, done            ; Sys: the user program is finished
  NOP
  MFC0  k0, C0_EPC
  NOP
  ADDIU k0, k0, 4
  JR    k0
  RFE
done:                           ; the last refill's entry, found by TLBP: Random chose which one,
  LI    a0, 0x00405040          ; and nothing wrote the TLB after it (earlier refills may share an
  MTC0  a0, C0_ENTRYHI          ; entry, at different ones on each core: the accesses through
  NOP                           ; them are checked instead)
  TLBP
  NOP
  MFC0  k0, C0_INDEX
  NOP
  SRL   k0, k0, 31              ; P: 0 = found
  SW    k0, s7, 0
  TLBR
  NOP
  MFC0  k0, C0_ENTRYHI
  NOP
  SW    k0, s7, 4
  MFC0  k0, C0_ENTRYLO
  NOP
  SW    k0, s7, 8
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
  LI    t0, 0x00000024          ; BEV clear; kernel mode, KUo and IEp set
  MTC0  t0, C0_STATUS
  NOP
  NOP
  LI    a0, 0x00404008
  LW    s0, a0, 0               ; 0x80001060: #0, then 0x44440008
  MOVE  s1, k0                  ; the PTE
  MOVE  s2, k1                  ; EPC
  MFC0  s3, C0_STATUS
  NOP
  ANDI  s3, s3, 0x3F            ; 0x14
  LI    t0, 0x00000008          ; KUp = 1: RFE enters user mode
  MTC0  t0, C0_STATUS
  LI    k0, 0x00400000
  NOP
  JR    k0
  RFE
ENDSEGMENT

SEGMENT user, 0x00400000, 0x20000
  LUI   a0, 0x0040              ; 00
  ORI   a0, a0, 0x1000          ; 04
  LW    t0, a0, 0               ; 08: #1, then 0x11110000
  MOVE  s4, k0                  ; 0c: 0x00021600
  MOVE  s5, k1                  ; 10: 0x00400008
  ADDIU t1, t0, 1               ; 14
  SW    t1, a0, 4               ; 18: a hit now: pa 0x21004 = 0x11110001
  LUI   a1, 0x0040              ; 1c
  ORI   a1, a1, 0x2000          ; 20
  SW    t1, a1, 0               ; 24: #2, then Mod (log 1)
  LW    t2, a1, 0               ; 28: 0x22220000
  LUI   a2, 0x0040              ; 2c
  ORI   a2, a2, 0x3000          ; 30
  LW    t3, a2, 0               ; 34: #3, then TLBL (log 2): t3 stays 0x33
  LUI   a3, 0x0040              ; 38
  ORI   a3, a3, 0x6000          ; 3c
  BEQ   zero, zero, after       ; 40
  LW    t4, a3, 0               ; 44: #4 in the delay slot, then 0x66660000
  ADDIU t4, zero, 0x99          ; 48: (branched over)
after:
  MOVE  s6, k1                  ; 4c: 0x00400040, the BEQ
  LUI   t5, 0x0040              ; 50
  ORI   t5, t5, 0x5000          ; 54
  JR    t5                      ; 58
  NOP                           ; 5c
ENDSEGMENT

SEGMENT user2, 0x00405000, 0x25000
  MOVE  t6, k0                  ; 00: #5 (the fetch): 0x00025200
  MOVE  t7, k1                  ; 04: 0x00405000
  SYSCALL                       ; 08 (log 3)
ENDSEGMENT

SEGMENT ptab, 0x80010000
  dd 0x00020200, 0x00021600, 0x00022200, 0x00023000, 0x00024600, 0x00025200, 0x00026600
ENDSEGMENT
SEGMENT d1, 0x80021000
  dd 0x11110000, 0x11110004
ENDSEGMENT
SEGMENT d2, 0x80022000
  dd 0x22220000
ENDSEGMENT
SEGMENT d3, 0x80023000
  dd 0x33330000
ENDSEGMENT
SEGMENT d4, 0x80024000
  dd 0x44440000, 0x44440004, 0x44440008
ENDSEGMENT
SEGMENT d6, 0x80026000
  dd 0x66660000
ENDSEGMENT

MEMCHECK log, 0x200000
  dd 0x00400024, 0x04, 0x00402000, 0xFF801008, 0x00402040, 0x00022200, 0x08
  dd 0x00400034, 0x08, 0x00403000, 0xFF80100C, 0x00403040, 0x00023000, 0x08
  dd 0x00405008, 0x20, 0x00405000, 0xFF801014, 0x00405040, 0x00025200, 0x08
  dd 0, 0x00405040, 0x00025200
ENDMEMCHECK
MEMCHECK d1_result, 0x21000
  dd 0x11110000, 0x11110001
ENDMEMCHECK
EXPECT_REG s0, 0x44440008
EXPECT_REG s1, 0x00024600
EXPECT_REG s2, 0x80001060
EXPECT_REG s3, 0x14
EXPECT_REG s4, 0x00021600
EXPECT_REG s5, 0x00400008
EXPECT_REG s6, 0x00400040
EXPECT_REG t0, 0x11110000
EXPECT_REG t1, 0x11110001
EXPECT_REG t2, 0x22220000
EXPECT_REG t3, 0x33
EXPECT_REG t4, 0x66660000
EXPECT_REG t5, 0x00405000
EXPECT_REG t6, 0x00025200
EXPECT_REG t7, 0x00405000
TEST_END
