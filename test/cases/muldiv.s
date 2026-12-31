;
; muldiv.s - multiply/divide results, including the edge cases
;
;   MULT  0x7FFFFFFF * 0x7FFFFFFF = 0x3FFFFFFF_00000001
;   MULT  -1 * 1                  = 0xFFFFFFFF_FFFFFFFF
;   MULTU 0xFFFFFFFF * 0xFFFFFFFF = 0xFFFFFFFE_00000001
;   MULT  0x80000000 * 0x80000000 = 0x40000000_00000000
;   DIV   7 / -2                  LO = -3 (0xFFFFFFFD)  HI = 1      (C99 truncation toward zero)
;   DIV   -7 / 2                  LO = -3               HI = -1
;   DIVU  0xFFFFFFFF / 16         LO = 0x0FFFFFFF       HI = 15
;   DIV   0x80000000 / -1         LO = 0x80000000       HI = 0      (overflow: no exception)
;   DIV   5 / 0                   LO = 0xFFFFFFFF       HI = 5      (the R3000's actual result)
;   DIV   -5 / 0                  LO = 1                HI = -5
;   DIVU  5 / 0                   LO = 0xFFFFFFFF       HI = 5
;   MTHI/MTLO then MFHI/MFLO round trip
;
%include "test.inc"
TEST "muldiv"
SEGMENT code, 0x80001000
  LI    a0, 0x7FFFFFFF
  MULT  a0, a0
  MFHI  t0
  MFLO  t1
  ADDIU a1, zero, -1
  ADDIU a2, zero, 1
  MULT  a1, a2
  MFHI  t2
  MFLO  t3
  MULTU a1, a1
  MFHI  t4
  MFLO  t5
  LUI   a3, 0x8000
  MULT  a3, a3
  MFHI  t6
  MFLO  t7

  ; divisions: results are stored to memory (more results than registers)
  LUI   s0, 0x8010
  ADDIU a0, zero, 7
  ADDIU a1, zero, -2
  DIV   a0, a1
  MFLO  v0
  MFHI  v1
  SW    v0, s0, 0
  SW    v1, s0, 4
  ADDIU a0, zero, -7
  ADDIU a1, zero, 2
  DIV   a0, a1
  MFLO  v0
  MFHI  v1
  SW    v0, s0, 8
  SW    v1, s0, 12
  ADDIU a0, zero, -1
  ADDIU a1, zero, 16
  DIVU  a0, a1
  MFLO  v0
  MFHI  v1
  SW    v0, s0, 16
  SW    v1, s0, 20
  LUI   a0, 0x8000
  ADDIU a1, zero, -1
  DIV   a0, a1
  MFLO  v0
  MFHI  v1
  SW    v0, s0, 24
  SW    v1, s0, 28
  ADDIU a0, zero, 5
  DIV   a0, zero
  MFLO  v0
  MFHI  v1
  SW    v0, s0, 32
  SW    v1, s0, 36
  ADDIU a0, zero, -5
  DIV   a0, zero
  MFLO  v0
  MFHI  v1
  SW    v0, s0, 40
  SW    v1, s0, 44
  ADDIU a0, zero, 5
  DIVU  a0, zero
  MFLO  v0
  MFHI  v1
  SW    v0, s0, 48
  SW    v1, s0, 52

  LI    a0, 0x13572468
  LI    a1, 0x2468ACE0
  MTHI  a0
  MTLO  a1
  MFHI  s1
  MFLO  s2
  HALT
ENDSEGMENT
MEMCHECK divs, 0x100000
  dd 0xFFFFFFFD, 1
  dd 0xFFFFFFFD, 0xFFFFFFFF
  dd 0x0FFFFFFF, 15
  dd 0x80000000, 0
  dd 0xFFFFFFFF, 5
  dd 1, 0xFFFFFFFB
  dd 0xFFFFFFFF, 5
ENDMEMCHECK
EXPECT_REG t0, 0x3FFFFFFF
EXPECT_REG t1, 0x00000001
EXPECT_REG t2, 0xFFFFFFFF
EXPECT_REG t3, 0xFFFFFFFF
EXPECT_REG t4, 0xFFFFFFFE
EXPECT_REG t5, 0x00000001
EXPECT_REG t6, 0x40000000
EXPECT_REG t7, 0x00000000
EXPECT_REG s1, 0x13572468
EXPECT_REG s2, 0x2468ACE0
EXPECT_HILO 0x13572468, 0x2468ACE0
TEST_END
