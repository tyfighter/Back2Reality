;
; fetch_int.s - an interrupt that arrives just as an instruction with an exception of its own
; reaches ALU: Int is the lowest priority exception, so the instruction takes its own exception
; and the interrupt stays pending (r3k.inc section 5).  The IRIX 5.3 kernel relies on this for
; fetch faults: on an interrupt out of user mode it reads the instruction at EPC (intrnorm), so an
; Int whose EPC is an address that just failed to translate TLB-misses inside the handler.
;
; Initial state: Status = IM0(sw) | IEc = 0x101 (CU1 clear).  An MTC0 Cause of Sw0 at ALU in
; cycle c commits at the start of cycle c+2 and interrupts the instruction two after it
; (interrupts.s); each case puts its instruction there:
;
;   A. fetch TLBL: the sequential fetch off the end of a mapped page.  TLB entry 0 maps VPN
;      0xC0000000 → PFN 0x3000 (valid, global); phys 0x3FF0..0x3FFC (segment `tail`) holds NOP,
;      NOP, MTC0 Cause, NOP, and the fetch of 0xC0001000 has no entry.  The handler resumes at
;      s5 (`resume_a`) instead of the EPC.
;   B. SYSCALL.   C. ADD overflow.   D. data TLBL: LW from unmapped kseg2 0xC0002000.
;   E. CpU: MFC1 with CU1 clear (Cause.CE = 1, which later exceptions leave alone).
;   F. a LW that could fault but doesn't (kseg0, aligned): it is the one interrupted, then it
;      executes.
;
; The handler logs EPC, Cause, BadVAddr, Status.  On Int it clears Cause.Sw and returns to EPC;
; on anything else it returns to EPC + 4 (or s5) with Sw0 still pending, so the very next
; instruction takes the Int.  Every Status logged is 0x104 (pushed from 0x101).
;
;        own exception                                    then Int at
;   A    0xC0001000  Cause 0x108  BadVAddr 0xC0001000     resume_a
;   B    sys_b       Cause 0x120  (unchanged)             sys_b + 4
;   C    ov_c        Cause 0x130                          ov_c + 4
;   D    lw_d        Cause 0x108  BadVAddr 0xC0002000     lw_d + 4
;   E    cpu_e       Cause 0x1000012C                     cpu_e + 4
;   F    -                                                lw_f (Cause 0x10000100), then t5 = the word
;
; s2 collects one bit per case marker executed: 0x3F.  Final Cause 0x10000000 (CE = 1 from E).
; The final Status has CM (0x00080000): F's load misses in the D-cache (r3k.inc section 4).
;
%include "test.inc"
TEST "fetch_int"
CONFIG init_status, 0x00000101
INIT_PC 0x80001000
INIT_REG s7, 0x80200000
INIT_REG t6, 0x7FFFFFFF
INIT_REG t7, 0xC0002000
INIT_REG t8, 0x80200100

SEGMENT vec, 0x80000080
  MFC0  k0, C0_EPC
  NOP
  SW    k0, s7, 0
  MFC0  k1, C0_CAUSE
  NOP
  SW    k1, s7, 4
  MFC0  k0, C0_BADVADDR
  NOP
  SW    k0, s7, 8
  MFC0  k0, C0_STATUS
  NOP
  SW    k0, s7, 12
  ADDIU s7, s7, 16
  MFC0  k0, C0_EPC
  ANDI  k1, k1, 0x7C
  BNE   k1, zero, .own
  NOP
  MTC0  zero, C0_CAUSE          ; Int: clear Sw, back to EPC
  JR    k0
  RFE
.own:                           ; its own exception: on to the next instruction, Sw0 pending
  BEQ   s5, zero, .next
  ADDIU k0, k0, 4
  OR    k0, s5, zero            ; (A: resume at s5)
  OR    s5, zero, zero
.next:
  JR    k0
  RFE
ENDSEGMENT

SEGMENT code, 0x80001000
  LI    t1, 0x00000100          ; Sw0
  LI    t2, 0xC0000000          ; EntryHi: VPN 0xC0000000, ASID 0
  LI    t3, 0x00003300          ; EntryLo: PFN 0x3000, V, G
  MTC0  zero, C0_INDEX
  MTC0  t2, C0_ENTRYHI
  MTC0  t3, C0_ENTRYLO
  NOP
  TLBWI
  ; A
  LA    s5, resume_a
  LI    t0, 0xC0000FF0
  JR    t0
  NOP
  NOP
resume_a:
  ORI   s2, s2, 1
  NOP
  ; B
  MTC0  t1, C0_CAUSE
  NOP
sys_b:
  SYSCALL
  ORI   s2, s2, 2
  NOP
  ; C
  MTC0  t1, C0_CAUSE
  NOP
ov_c:
  ADD   t5, t6, t6
  ORI   s2, s2, 4
  NOP
  ; D
  MTC0  t1, C0_CAUSE
  NOP
lw_d:
  LW    t5, t7, 0
  ORI   s2, s2, 8
  NOP
  ; E
  MTC0  t1, C0_CAUSE
  NOP
cpu_e:
  MFC1  t5, 0
  ORI   s2, s2, 16
  NOP
  ; F
  MTC0  t1, C0_CAUSE
  NOP
lw_f:
  LW    t5, t8, 0
  ORI   s2, s2, 32
  NOP
  NOP
  HALT
ENDSEGMENT
SEGMENT tail, 0x80003FF0        ; seen as 0xC0000FF0
  NOP
  NOP
  MTC0  t1, C0_CAUSE            ; commits as the fetch of 0xC0001000 reaches ALU
  NOP
ENDSEGMENT
SEGMENT logarea, 0x80200000
  times 64 dd 0                 ; the log: 11 entries of 4 words
  dd 0x12345678                 ; 0x80200100: F's word
ENDSEGMENT
MEMCHECK log, 0x200000
  dd 0xC0001000, 0x00000108, 0xC0001000, 0x00000104      ; A: fetch TLBL
  dd 0x80001048, 0x00000100, 0xC0001000, 0x00000104      ;    Int at resume_a
  dd 0x80001058, 0x00000120, 0xC0001000, 0x00000104      ; B: Sys at sys_b
  dd 0x8000105C, 0x00000100, 0xC0001000, 0x00000104      ;    Int
  dd 0x8000106C, 0x00000130, 0xC0001000, 0x00000104      ; C: Ov at ov_c
  dd 0x80001070, 0x00000100, 0xC0001000, 0x00000104      ;    Int
  dd 0x80001080, 0x00000108, 0xC0002000, 0x00000104      ; D: TLBL at lw_d
  dd 0x80001084, 0x00000100, 0xC0002000, 0x00000104      ;    Int
  dd 0x80001094, 0x1000012C, 0xC0002000, 0x00000104      ; E: CpU (CE 1) at cpu_e
  dd 0x80001098, 0x10000100, 0xC0002000, 0x00000104      ;    Int
  dd 0x800010A8, 0x10000100, 0xC0002000, 0x00000104      ; F: Int at lw_f
ENDMEMCHECK
EXPECT_REG   s2, 0x3F
EXPECT_REG   t5, 0x12345678
EXPECT_COP0  C0_STATUS, 0x00080101
EXPECT_COP0  C0_CAUSE, 0x10000000
TEST_END
