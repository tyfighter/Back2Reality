;
; fpu_special.s - the R3010's exceptional operands and results, with interrupts off: what each
; operation writes, Cause, the sticky Flags, the FpInt pin (Int3 = Cause.IP5, bit 13), the trap
; rule (an enabled IEEE exception still writes its default result and sets its Flag; E writes
; nothing, except CVT.W's 0), and the rounding modes at the edges.
;
; After every operation, CFC1 + SW log FCR31 (CFC1 waits until the operation is done).
; FCR31 = C (bit 23) | Cause << 12 | Enables << 7 | Flags << 2 | RM, with the exception bits
; I 1, U 2, O 4, Z 8, V 0x10 (and Cause E 0x20).  MIPS-I NaNs: fraction MSB set = signalling.
;
;  #  operation                      result                      FCR31 logged
;  1  DIV.S  1 / +0                  +inf          0x7F800000    0x00008020  Z, Flags Z
;  2  DIV.S  +0 / +0                 default QNaN  0x7FBFFFFF    0x00010060  V, Flags Z V
;  3  ADD.S  SNaN + 1                default QNaN  0x7FBFFFFF    0x00010060  V
;  4  ADD.S  QNaN + 1                default QNaN  0x7FBFFFFF    0x00000060  (quiet: nothing)
;  5  MUL.D  inf * 0                 default QNaN  0x7FF7FFFF_FFFFFFFF   0x00010060  V
;  6  ADD.S  max + max               +inf (nearest)              0x00005074  O I
;  7  MUL.S  min normal * 0.5        tiny: E, not written        0x00020074  FpInt asserted
;     (MFC0 Cause: 0x00002000, IP5)
;  8  ADD.S  denormal + 1            E, not written              0x00020074
;  9  CVT.W.S 3.2e9                  E (out of range): writes 0  0x00020074
; 10  ADD.S  -0 + -0                 -0            0x80000000    0x00000074  FpInt released
; 11  SUB.S  1 - 1                   +0 (nearest)                0x00000074
; 12  C.UN.S SNaN, 1                 C = 1 (unordered), V        0x00810074
; 13  C.SF.S QNaN, 1                 C = 0, V (signalling compare)  0x00010074
;     CTC1 0x800 (enable V; clears the rest)
; 14  ADD.S  SNaN + 1                V enabled: trap; still the default QNaN, and Flags V
;                                                                0x00010840
;     (MFC0 Cause: 0x00002000)
;     CTC1 3 (RM toward -inf)
; 15  SUB.S  1 - 1                   -0                          0x00000003
;     CTC1 1 (RM toward zero)
; 16  ADD.S  max + max               max 0x7F7FFFFF              0x00005015  O I
; 17  CVT.S.D inf                    +inf single                 0x00000015
;     (MFC0 Cause: 0, FpInt released since #15's CTC1)
;
%include "test.inc"
TEST "fpu_special"
CONFIG init_status, 0x20400000                   ; CU1, BEV, interrupts off
INIT_REG s1, 0x80100000                          ; the log
INIT_FGR 0, 0x3F800000                           ; 1.0
INIT_FGR 1, 0x00000000                           ; +0
INIT_FGR 2, 0x7FC00000                           ; SNaN (MIPS-I)
INIT_FGR 3, 0x7FBFFFFF                           ; QNaN (MIPS-I)
INIT_FGR 4, 0x7F7FFFFF                           ; max single
INIT_FGR 5, 0x00800000                           ; min normal single
INIT_FGR 6, 0x00000001                           ; a denormal
INIT_FGR 7, 0x4F400000                           ; 3221225472.0
INIT_FGR 8, 0x3F000000                           ; 0.5
INIT_FGR 9, 0x80000000                           ; -0
INIT_FGR_D 10, 0x7FF0000000000000                ; +inf double
INIT_FGR_D 12, 0x0000000000000000                ; +0 double

%macro LOG 0                     ; FCR31 → the log
  CFC1  t0, 31
  NOP
  SW    t0, s1, 0
  ADDIU s1, s1, 4
%endmacro
%macro LOG_CAUSE 0               ; COP0 Cause → the log
  MFC0  t0, C0_CAUSE
  NOP
  SW    t0, s1, 0
  ADDIU s1, s1, 4
%endmacro

SEGMENT code, 0x80001000
  DIV.S   f16, f0, f1
  LOG
  DIV.S   f17, f1, f1
  LOG
  ADD.S   f18, f2, f0
  LOG
  ADD.S   f19, f3, f0
  LOG
  MUL.D   f20, f10, f12
  LOG
  ADD.S   f22, f4, f4
  LOG
  MUL.S   f23, f5, f8
  LOG
  LOG_CAUSE
  ADD.S   f24, f6, f0
  LOG
  CVT.W.S f25, f7
  LOG
  ADD.S   f26, f9, f9
  LOG
  SUB.S   f27, f0, f0
  LOG
  C.UN.S  f2, f0
  LOG
  C.SF.S  f3, f0
  LOG
  ORI     t1, zero, 0x800
  CTC1    t1, 31
  ADD.S   f28, f2, f0
  LOG
  LOG_CAUSE
  ORI     t1, zero, 3
  CTC1    t1, 31
  SUB.S   f29, f0, f0
  LOG
  ORI     t1, zero, 1
  CTC1    t1, 31
  ADD.S   f30, f4, f4
  LOG
  CVT.S.D f31, f10
  LOG
  LOG_CAUSE
  HALT
ENDSEGMENT
SEGMENT logarea, 0x80100000
  times 20 dd 0
ENDSEGMENT
MEMCHECK log, 0x00100000
  dd 0x00008020, 0x00010060, 0x00010060, 0x00000060, 0x00010060, 0x00005074
  dd 0x00020074, 0x00002000, 0x00020074, 0x00020074, 0x00000074, 0x00000074
  dd 0x00810074, 0x00010074, 0x00010840, 0x00002000, 0x00000003, 0x00005015
  dd 0x00000015, 0x00000000
ENDMEMCHECK
EXPECT_FGR   16, 0x7F800000
EXPECT_FGR   17, 0x7FBFFFFF
EXPECT_FGR   18, 0x7FBFFFFF
EXPECT_FGR   19, 0x7FBFFFFF
EXPECT_FGR_D 20, 0x7FF7FFFFFFFFFFFF
EXPECT_FGR   22, 0x7F800000
EXPECT_FGR   23, 0                               ; not written (E)
EXPECT_FGR   24, 0                               ; not written (E)
EXPECT_FGR   25, 0                               ; CVT.W's E writes 0
EXPECT_FGR   26, 0x80000000
EXPECT_FGR   27, 0x00000000
EXPECT_FGR   28, 0x7FBFFFFF                      ; trapped, still written
EXPECT_FGR   29, 0x80000000
EXPECT_FGR   30, 0x7F7FFFFF
EXPECT_FGR   31, 0x7F800000
EXPECT_FCR31 0x00000015
EXPECT_COP0  C0_CAUSE, 0
TEST_END
