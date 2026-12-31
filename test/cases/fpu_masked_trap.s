;
; fpu_masked_trap.s - enabled R3010 exceptions while FpInt is masked: a trap is only the
; interrupt, so the operation still writes its default result and sets its Flag (r3k.inc
; section 13).  This replays IRIX 5.3 ide's "fpu invalid test" (0xb0072960) as it runs on the
; Power Series: Status = CU1 | IM7 | IEc, so FpInt (Int3 = IP5) can't interrupt; every trap is
; enabled; f8/f9 hold the signalling NaN ide's register test leaves there.
;
;   CTC1 0xF80               every Enable
;   DIV.D  f8 = 0 / 0        V, enabled: Cause V, Flags V, f8 = the default QNaN anyway
;   CVT.S.D f10 = f8         a quiet NaN: no exception, Cause cleared, f10 = 0x7FBFFFFF
;   CFC1 t0                  t0 = 0x00000FC0 (Enables | Flags.V)
;   MFC0 t2, Cause           t2 = 0 (FpInt released by the CVT.S.D)
;   CTC1 0xFC1               RM toward zero
;   CVT.W.S f18 = f10        a NaN: E, which for CVT.W writes 0        s0 = 0
;   CFC1 t1                  t1 = 0x00020FC1 (Cause E; no Flag for E)
;   MFC0 t3, Cause           t3 = 0x00002000 (FpInt on IP5, masked)
;   CTC1 t0                  FCR31 = 0x00000FC0 again: FpInt released, Cause 0
;
%include "test.inc"
TEST "fpu_masked_trap"
CONFIG init_status, 0x20008001                   ; CU1, IM7 only, IEc (BEV = 0)
INIT_PC 0x80001000
INIT_FGR 8, 0xFFFFFFF7                           ; f8/f9: a signalling NaN (fraction MSB set)
INIT_FGR 9, 0xFFFFFFF6
INIT_FGR 10, 0xFFFFFFF5
INIT_FGR 18, 0xFFFFFFED
SEGMENT code, 0x80001000
  ORI   a0, zero, 0x0F80
  CTC1  a0, 31
  MTC1  zero, f4
  NOP
  CVT.D.S f6, f4
  DIV.D f8, f6, f6
  CVT.S.D f10, f8
  CFC1  t0, 31
  NOP
  MFC0  t2, C0_CAUSE
  ORI   a1, t0, 3
  XORI  a1, a1, 2
  CTC1  a1, 31
  CVT.W.S f18, f10
  MFC1  s0, f18
  CFC1  t1, 31
  NOP
  MFC0  t3, C0_CAUSE
  CTC1  t0, 31
  NOP
  NOP
  HALT
ENDSEGMENT
EXPECT_REG   t0, 0x00000FC0
EXPECT_REG   t1, 0x00020FC1
EXPECT_REG   t2, 0
EXPECT_REG   t3, 0x00002000
EXPECT_REG   s0, 0
EXPECT_FGR   8, 0xFFFFFFFF
EXPECT_FGR   9, 0x7FF7FFFF
EXPECT_FGR   10, 0x7FBFFFFF
EXPECT_FGR   18, 0
EXPECT_FCR31 0x00000FC0
EXPECT_COP0  C0_CAUSE, 0
TEST_END
