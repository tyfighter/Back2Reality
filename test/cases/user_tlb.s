;
; user_tlb.s - the TLB (TLBWI, TLBP hit/miss, TLBR), user mode entered with RFE, mapped
; instruction fetch, mapped loads/stores, and the user-mode faults: AdEL on a kseg0 load, CpU on
; MFC0 (CE = 0), Mod on a store to a clean page, UTLB-vector TLB miss, AdEL on a kseg0 fetch.
;
; Kernel setup writes three global, valid TLB entries:
;     0: VPN 0x00400000 → PFN 0x3000          (the user code)
;     1: VPN 0x00800000 → PFN 0x4000, dirty   (user data)
;     2: VPN 0x00801000 → PFN 0x5000, clean   (stores raise Mod)
; then checks TLBP (entry 1 → Index 0x100; an unmapped VPN → P set: 0x80000100) and TLBR (entry
; 2 → EntryHi 0x00801000, EntryLo 0x5300), sets KUp and jumps to 0x00400000 with JR/RFE.
;
; The handler (UTLB vector 0x80000000 jumps to the general vector 0x80000080) logs EPC, Cause,
; BadVAddr, Status, Context, EntryHi, then halts on Sys or resumes (s6 override, else EPC + 4).
;
; In user mode Status = 0x02 (KUc); each exception pushes it to 0x08 (KUp), RFE pops it back.
; Every logged Status also has CM (0x00080000): the first user load (0xCAFEBABE through entry 1)
; misses in the D-cache, and a cached load miss sets CM (r3k.inc section 4).  Nothing after it
; hits, so CM stays set.
; TLB exceptions write Context.BadVPN = va[30:12] << 2 and EntryHi.VPN = va[31:12].
;
;   #  instruction (user va)               Cause  BadVAddr    Context  EntryHi
;   1  LW t2, 0(0x80000000)    0x00400018  0x10   0x80000000  0        0x00801000
;   2  MFC0 t3, Status         0x0040001C  0x2C   0x80000000  0        0x00801000
;   3  SW t1, 0x1000(0x800000) 0x00400024  0x04   0x00801000  0x2004   0x00801000
;   4  LW t5, 0(0x00900000)    0x00400030  0x08   0x00900000  0x2400   0x00900000   (UTLB)
;   5  fetch of 0x80000000     0x80000000  0x10   0x80000000  0x2400   0x00900000
;   6  SYSCALL                 0x00400048  0x20   0x80000000  0x2400   0x00900000   → halt
;
%include "test.inc"
TEST "user_tlb"
INIT_PC 0x80001000
INIT_REG s7, 0x80200000
INIT_REG t2, 0x22
INIT_REG t3, 0x33
INIT_REG t5, 0x55

SEGMENT vec, 0x80000000
  J     general                 ; UTLB miss vector
  NOP
  times 30 dd 0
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
  MFC0  k0, C0_STATUS
  NOP
  SW    k0, s7, 12
  MFC0  k0, C0_CONTEXT
  NOP
  SW    k0, s7, 16
  MFC0  k0, C0_ENTRYHI
  NOP
  SW    k0, s7, 20
  ADDIU s7, s7, 24
  MFC0  k0, C0_CAUSE
  NOP
  ANDI  k0, k0, 0x7C
  ADDIU k1, zero, 0x20
  BEQ   k0, k1, done            ; Sys: the user program is finished
  NOP
  BNE   s6, zero, override
  NOP
  MFC0  k0, C0_EPC
  NOP
  ADDIU k0, k0, 4
  JR    k0
  RFE
override:
  MOVE  k0, s6
  MOVE  s6, zero
  JR    k0
  RFE
done:
  HALT
ENDSEGMENT

SEGMENT code, 0x80001000
  LI    t0, 0x00400000          ; entry 0
  MTC0  t0, C0_ENTRYHI
  LI    t0, 0x00003300          ; PFN 0x3000 | V | G
  MTC0  t0, C0_ENTRYLO
  MTC0  zero, C0_INDEX
  NOP
  TLBWI
  LI    t0, 0x00800000          ; entry 1
  MTC0  t0, C0_ENTRYHI
  LI    t0, 0x00004700          ; PFN 0x4000 | D | V | G
  MTC0  t0, C0_ENTRYLO
  LI    t0, 0x100
  MTC0  t0, C0_INDEX
  NOP
  TLBWI
  LI    t0, 0x00801000          ; entry 2
  MTC0  t0, C0_ENTRYHI
  LI    t0, 0x00005300          ; PFN 0x5000 | V | G   (clean)
  MTC0  t0, C0_ENTRYLO
  LI    t0, 0x200
  MTC0  t0, C0_INDEX
  NOP
  TLBWI

  LI    t0, 0x00800000          ; TLBP: hit on entry 1
  MTC0  t0, C0_ENTRYHI
  NOP
  TLBP
  NOP
  MFC0  s0, C0_INDEX            ; 0x100
  LI    t0, 0x00A00000          ; TLBP: miss
  MTC0  t0, C0_ENTRYHI
  NOP
  TLBP
  NOP
  MFC0  s1, C0_INDEX            ; 0x80000100
  LI    t0, 0x200               ; TLBR entry 2
  MTC0  t0, C0_INDEX
  NOP
  TLBR
  NOP
  MFC0  s2, C0_ENTRYHI          ; 0x00801000
  MFC0  s3, C0_ENTRYLO          ; 0x00005300

  LI    t0, 0x00000008          ; KUp = 1: RFE enters user mode
  MTC0  t0, C0_STATUS
  LI    k0, 0x00400000
  NOP
  JR    k0
  RFE
ENDSEGMENT

SEGMENT user, 0x00400000, 0x3000
  LUI   a0, 0x0080
  LW    t0, a0, 0               ; 0xCAFEBABE through entry 1
  NOP
  ADDIU t1, t0, 1
  SW    t1, a0, 4               ; dirty page: fine
  LUI   a1, 0x8000
  LW    t2, a1, 0               ; user access to kseg0: AdEL
  MFC0  t3, C0_STATUS
  LUI   a2, 0x0080
  SW    t1, a2, 0x1000          ; clean page: Mod
  LW    t4, a2, 0x1000          ; reading it is fine: 0x11111111
  LUI   a3, 0x0090
  LW    t5, a3, 0               ; no entry: UTLB miss
  LA    s6, resume
  LUI   a3, 0x8000
  JR    a3                      ; user fetch from kseg0: AdEL
  NOP
resume:
  SYSCALL
ENDSEGMENT

SEGMENT udata, 0x80004000
  dd 0xCAFEBABE
ENDSEGMENT
SEGMENT udata2, 0x80005000
  dd 0x11111111
ENDSEGMENT

MEMCHECK log, 0x200000
  dd 0x00400018, 0x10, 0x80000000, 0x80008, 0,      0x00801000
  dd 0x0040001C, 0x2C, 0x80000000, 0x80008, 0,      0x00801000
  dd 0x00400024, 0x04, 0x00801000, 0x80008, 0x2004, 0x00801000
  dd 0x00400030, 0x08, 0x00900000, 0x80008, 0x2400, 0x00900000
  dd 0x80000000, 0x10, 0x80000000, 0x80008, 0x2400, 0x00900000
  dd 0x00400048, 0x20, 0x80000000, 0x80008, 0x2400, 0x00900000
ENDMEMCHECK
MEMCHECK udata_result, 0x4000
  dd 0xCAFEBABE, 0xCAFEBABF
ENDMEMCHECK
EXPECT_REG s0, 0x100
EXPECT_REG s1, 0x80000100
EXPECT_REG s2, 0x00801000
EXPECT_REG s3, 0x00005300
EXPECT_REG t0, 0xCAFEBABE
EXPECT_REG t1, 0xCAFEBABF
EXPECT_REG t2, 0x22
EXPECT_REG t3, 0x33
EXPECT_REG t4, 0x11111111
EXPECT_REG t5, 0x55
TEST_END
