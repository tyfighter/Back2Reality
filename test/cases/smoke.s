;
; smoke.s - the smallest possible test: three ALU instructions and a halt.
;
%include "test.inc"
TEST "smoke"
SEGMENT code, 0x80001000
  ADDIU t0, zero, 5
  ADDIU t1, t0, 7
  ADDU  t2, t0, t1
  HALT
ENDSEGMENT
EXPECT_REG t0, 5
EXPECT_REG t1, 12
EXPECT_REG t2, 17
TEST_END
