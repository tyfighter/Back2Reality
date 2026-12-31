;
; fpu_values.s - the R3010: ordinary arithmetic, conversions, moves, loads/stores, compares and
; BC1T/BC1F, the LWC1/MTC1 delay slot and the FGR write-back rule.
;
; Expected values were computed with the host's IEEE double arithmetic (Python floats, and
; struct's double → single rounding, which is exact for these single operations), *not* with
; the reference model:
;
;     1.5f + 2.25f = 3.75f    0x40700000          0.1 + 3.0 = 0x4008CCCC_CCCCCCCD (inexact)
;     1.5f * 2.25f = 3.375f   0x40580000          0.1 * 3.0 = 0x3FD33333_33333334 (inexact)
;     1.5f - 2.25f = -0.75f   0xBF400000          3.0 / 0.1 = 0x403E0000_00000000 (inexact!)
;     2.25f / 1.5f = 1.5f     0x3FC00000          0.1 - 3.0 = 0xC0073333_33333333 (inexact)
;     CVT.S.D 0.1  = 0x3DCCCCCD    CVT.D.S 1.5 = 0x3FF80000_00000000
;     CVT.D.W 7    = 0x401C0000_00000000         CVT.S.W 7 = 0x40E00000
;     CVT.W.S 3.75 = 4 (nearest), 3 (toward zero, inexact)
;
; FCR31: CTC1 writes 1 (RM = toward zero, everything else clear).  After it: CVT.W.S raises I
; (Flags |= I), the rest raise nothing; the last C.EQ.S sets C.  CFC1 t6 = 0x00800005, and C
; reads as 1 there because CFC1 waits until every operation is done.
;
; The compares: C.LT.D 0.1 < 3 → C = 1, BC1T taken (one instruction in between).  C.EQ.S
; 1.5 == 2.25 → C = 0, BC1F taken.  C.EQ.S f0, f0 → C = 1, but the BC1T right after it still
; sees the previous C (0): not taken, and the ORI after its delay slot runs.  s1 = 4.
;
; Delay slots (part 2): LWC1 f20 followed by MFC1 of f20: the MFC1 reads the old value.  An
; R3010 operation in the delay slot of an LWC1 to the same FGR (or to the other half of the
; double it writes) wins over the load, like a GPR early write over a load.  MTC1 likewise has
; a delay slot.
;
%include "test.inc"
TEST "fpu_values"
CONFIG init_status, 0x20400000                   ; CU1, BEV
INIT_REG s0, 0x80100000
INIT_FGR 19, 0x11111111
INIT_FGR 31, 0x33333333
SEGMENT code, 0x80001000
  LUI     t0, 0x3FC0
  MTC1    t0, f0                ; 1.5
  LUI     t1, 0x4010
  MTC1    t1, f1                ; 2.25
  LWC1    f6, s0, 0             ; 0.1 (low word first)
  LWC1    f7, s0, 4
  LWC1    f8, s0, 8             ; 3.0
  LWC1    f9, s0, 12
  ADD.S   f2, f0, f1
  MUL.S   f3, f0, f1
  SUB.S   f4, f0, f1
  DIV.S   f5, f1, f0
  ADD.D   f10, f6, f8
  MUL.D   f12, f6, f8
  DIV.D   f14, f8, f6
  SUB.D   f16, f6, f8
  CVT.S.D f18, f6
  CVT.D.S f20, f0
  CVT.W.S f22, f2               ; 3.75 → 4
  ORI     t2, zero, 7
  MTC1    t2, f23
  NOP                           ; (MTC1 delay slot)
  CVT.D.W f24, f23
  CVT.S.W f26, f23
  ORI     t3, zero, 1
  CTC1    t3, 31                ; RM = toward zero
  CVT.W.S f27, f2               ; 3.75 → 3, inexact
  NEG.D   f28, f8
  ABS.S   f30, f4
  MFC1    t4, f2
  CFC1    t5, 0                 ; FCR0
  SWC1    f10, s0, 16
  SWC1    f11, s0, 20
  ORI     s1, zero, 0
  C.LT.D  f6, f8                ; C = 1
  NOP
  BC1T    .lt
  NOP
  ORI     s1, s1, 1             ; (skipped)
.lt:
  C.EQ.S  f0, f1                ; C = 0
  NOP
  BC1F    .ne
  NOP
  ORI     s1, s1, 2             ; (skipped)
.ne:
  C.EQ.S  f0, f0                ; C = 1 ...
  BC1T    .eq                   ; ... not yet visible: not taken
  NOP
  ORI     s1, s1, 4             ; runs
.eq:
  CFC1    t6, 31
  ; part 2: delay slots
  LWC1    f19, s0, 24           ; 0x22222222
  MFC1    t7, f19               ; delay slot: the old 0x11111111
  NOP
  MFC1    t8, f19               ; 0x22222222
  LWC1    f29, s0, 24
  MOV.S   f29, f31              ; in the delay slot, writes the same FGR: 0x33333333 survives
  LWC1    f25, s0, 24
  MOV.D   f24, f10              ; writes f24 and f25: f25 = f11 survives
  ORI     t9, zero, 0x6666
  MTC1    t9, f21
  MFC1    s2, f21               ; delay slot: the old f21 (0x3FF80000)
  NOP
  MFC1    s3, f21               ; 0x6666
  HALT
ENDSEGMENT
SEGMENT data, 0x80100000
  dd 0x9999999A, 0x3FB99999     ; 0.1
  dd 0x00000000, 0x40080000     ; 3.0
  dd 0, 0                       ; SWC1 f10, f11
  dd 0x22222222
ENDSEGMENT
MEMCHECK result, 0x00100010
  dd 0xCCCCCCCD, 0x4008CCCC
ENDMEMCHECK
EXPECT_FGR   0, 0x3FC00000
EXPECT_FGR   1, 0x40100000
EXPECT_FGR   2, 0x40700000
EXPECT_FGR   3, 0x40580000
EXPECT_FGR   4, 0xBF400000
EXPECT_FGR   5, 0x3FC00000
EXPECT_FGR_D 6, 0x3FB999999999999A
EXPECT_FGR_D 8, 0x4008000000000000
EXPECT_FGR_D 10, 0x4008CCCCCCCCCCCD
EXPECT_FGR_D 12, 0x3FD3333333333334
EXPECT_FGR_D 14, 0x403E000000000000
EXPECT_FGR_D 16, 0xC007333333333333
EXPECT_FGR   18, 0x3DCCCCCD
EXPECT_FGR   19, 0x22222222
EXPECT_FGR   20, 0x00000000         ; CVT.D.S 1.5 low word
EXPECT_FGR   21, 0x00006666         ; (MTC1, part 2)
EXPECT_FGR   22, 4
EXPECT_FGR   23, 7
EXPECT_FGR_D 24, 0x4008CCCCCCCCCCCD ; MOV.D f24, f10 (over CVT.D.W 7 and over the LWC1)
EXPECT_FGR   26, 0x40E00000
EXPECT_FGR   27, 3
EXPECT_FGR_D 28, 0xC008000000000000 ; NEG.D 3.0 ...
EXPECT_FGR   29, 0x33333333         ; ... high word replaced by MOV.S over the LWC1
EXPECT_FGR   30, 0x3F400000
EXPECT_FGR   31, 0x33333333
EXPECT_FCR31 0x00800005
EXPECT_REG t4, 0x40700000
EXPECT_REG t5, 0x00000330
EXPECT_REG t6, 0x00800005
EXPECT_REG t7, 0x11111111
EXPECT_REG t8, 0x22222222
EXPECT_REG s1, 4
EXPECT_REG s2, 0x3FF80000
EXPECT_REG s3, 0x00006666
TEST_END
