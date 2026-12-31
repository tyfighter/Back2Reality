;
; branches.s - every branch and jump, taken and not taken, delay slots, links
;
; s1 accumulates one bit per instruction that executes, so the final value proves exactly which
; paths ran.  Bits marked (x) must NOT be set.  Link registers are checked as differences from
; the expected return address (computed in the program with LA), so the expectation is 0.
;
;   BEQ  5 == 5       taken      delay 0x1, skipped 0x2(x)
;   BNE  5 != 5       not taken  delay 0x4, fall through 0x8
;   BLEZ -3           taken      delay 0x10, skipped 0x20(x)
;   BGTZ -3           not taken  delay 0x40, fall through 0x80
;   BLTZ -3           taken      delay 0x100, skipped 0x200(x)
;   BGEZ -3           not taken  delay 0x400, fall through 0x800
;   BLTZAL 5          not taken  delay 0x1000, fall through 0x2000; ra = BLTZAL + 8 anyway
;   BGEZAL 5          taken      delay 0x4000, skipped 0x8000(x); ra = BGEZAL + 8
;   BLEZ 0 taken, BGTZ 0 not taken, BLTZ 0 not taken, BGEZ 0 taken          → s2 bits
;   J                 delay 1, skipped 2(x)                                  → s3 bits
;   JAL               delay 4, skipped 8(x), ra = JAL + 8
;   JR                delay 0x10, skipped 0x20(x)
;   JALR rd           delay 0x40, skipped 0x80(x), rd = JALR + 8
;   backward branch loop: 3 iterations of the body
;
;   s1 = 0x1|0x4|0x8|0x10|0x40|0x80|0x100|0x400|0x800|0x1000|0x2000|0x4000 = 0x7DDD
;   s2: BLEZ 0 taken (delay 1, skip 2x), BGTZ 0 not (delay 4, fall 8), BLTZ 0 not (delay 0x10,
;       fall 0x20), BGEZ 0 taken (delay 0x40, skip 0x80x) = 0x7D
;   s3 = 1 | 4 | 0x10 | 0x40 = 0x55
;   s4 = loop counter result: 3 iterations adding 0x10 each = 0x30
;
%include "test.inc"
TEST "branches"
SEGMENT code, 0x80001000
  ADDIU t0, zero, 5
  ADDIU t1, zero, 5
  ADDIU t2, zero, -3

  BEQ   t0, t1, .l1
  ORI   s1, s1, 0x1
  ORI   s1, s1, 0x2
.l1:
  BNE   t0, t1, .l2
  ORI   s1, s1, 0x4
  ORI   s1, s1, 0x8
.l2:
  BLEZ  t2, .l3
  ORI   s1, s1, 0x10
  ORI   s1, s1, 0x20
.l3:
  BGTZ  t2, .l4
  ORI   s1, s1, 0x40
  ORI   s1, s1, 0x80
.l4:
  BLTZ  t2, .l5
  ORI   s1, s1, 0x100
  ORI   s1, s1, 0x200
.l5:
  BGEZ  t2, .l6
  ORI   s1, s1, 0x400
  ORI   s1, s1, 0x800
.l6:
.bltzal:
  BLTZAL t0, .l7
  ORI   s1, s1, 0x1000
  ORI   s1, s1, 0x2000
.l7:
  LA    a0, .bltzal + 8
  SUBU  a1, ra, a0                  ; 0
.bgezal:
  BGEZAL t0, .l8
  ORI   s1, s1, 0x4000
  ORI   s1, s1, 0x8000
.l8:
  LA    a0, .bgezal + 8
  SUBU  a2, ra, a0                  ; 0

  BLEZ  zero, .z1
  ORI   s2, s2, 0x1
  ORI   s2, s2, 0x2
.z1:
  BGTZ  zero, .z2
  ORI   s2, s2, 0x4
  ORI   s2, s2, 0x8
.z2:
  BLTZ  zero, .z3
  ORI   s2, s2, 0x10
  ORI   s2, s2, 0x20
.z3:
  BGEZ  zero, .z4
  ORI   s2, s2, 0x40
  ORI   s2, s2, 0x80
.z4:
  J     .j1
  ORI   s3, s3, 0x1
  ORI   s3, s3, 0x2
.j1:
.jal:
  JAL   .j2
  ORI   s3, s3, 0x4
  ORI   s3, s3, 0x8
.j2:
  LA    a0, .jal + 8
  SUBU  a3, ra, a0                  ; 0
  LA    t3, .j3
  JR    t3
  ORI   s3, s3, 0x10
  ORI   s3, s3, 0x20
.j3:
  LA    t3, .j4
.jalr:
  JALR  t4, t3
  ORI   s3, s3, 0x40
  ORI   s3, s3, 0x80
.j4:
  LA    a0, .jalr + 8
  SUBU  t5, t4, a0                  ; 0

  ADDIU t6, zero, 3                 ; backward loop
.loop:
  ADDIU s4, s4, 0x10
  ADDIU t6, t6, -1
  BGTZ  t6, .loop
  NOP
  HALT
ENDSEGMENT
EXPECT_REG s1, 0x7DDD
EXPECT_REG s2, 0x7D
EXPECT_REG s3, 0x55
EXPECT_REG s4, 0x30
EXPECT_REG a1, 0
EXPECT_REG a2, 0
EXPECT_REG a3, 0
EXPECT_REG t5, 0
EXPECT_REG t6, 0
TEST_END
