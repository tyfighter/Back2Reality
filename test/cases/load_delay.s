;
; load_delay.s - the load delay slot, the load/delay-slot write-after-write order, and the MFC0
; delay slot.
;
; Expected values are derived from the MIPS-I architecture, not from a model:
;   - the instruction immediately after a load sees the register's OLD value;
;   - the instruction after that sees the loaded value;
;   - if the delay slot instruction itself writes the load's target, it is younger and wins
;     (the load writes back in cycle c+1, the delay slot instruction in c+2);
;   - two back-to-back loads to the same register: the second wins;
;   - a store in a load delay slot stores the old value;
;   - MFC0 has the same one instruction delay.
;
%include "test.inc"
TEST "load_delay"
INIT_REG s0, 0x80100000
SEGMENT code, 0x80001000
  ADDIU t0, zero, 1
  LW    t0, s0, 0           ; t0 <- 0x11111111 at WB
  ADDU  t1, t0, zero        ; delay slot: old t0 = 1
  ADDU  t2, t0, zero        ; new t0 = 0x11111111

  LW    t3, s0, 4           ; would load 0x22222222 ...
  ADDIU t3, zero, 7         ; ... but the delay slot writes t3 too and is younger: 7
  NOP
  ADDU  t4, t3, zero        ; 7

  LW    t5, s0, 0
  LW    t5, s0, 4           ; second load wins: 0x22222222
  NOP

  ADDIU t6, zero, 5
  LW    t6, s0, 0           ; t6 <- 0x11111111
  SW    t6, s0, 8           ; delay slot store: stores the old 5
  NOP

  ADDIU t7, zero, 3
  MFC0  t7, C0_PRID         ; t7 <- 0x230 at WB
  ADDU  s1, t7, zero        ; delay slot: old 3
  ADDU  s2, t7, zero        ; 0x230

  LW    s3, s0, 0
  MFC0  s3, C0_PRID         ; MFC0 in a load delay slot, same target: both go through WB in
  NOP                       ; order, the MFC0 is younger: 0x230
  HALT
ENDSEGMENT
SEGMENT data, 0x80100000
  dd 0x11111111, 0x22222222, 0
ENDSEGMENT
MEMCHECK result, 0x100000
  dd 0x11111111, 0x22222222, 5
ENDMEMCHECK
EXPECT_REG t0, 0x11111111
EXPECT_REG t1, 1
EXPECT_REG t2, 0x11111111
EXPECT_REG t3, 7
EXPECT_REG t4, 7
EXPECT_REG t5, 0x22222222
EXPECT_REG t6, 0x11111111
EXPECT_REG t7, 0x230
EXPECT_REG s1, 3
EXPECT_REG s2, 0x230
EXPECT_REG s3, 0x230
TEST_END
