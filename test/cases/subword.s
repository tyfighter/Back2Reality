;
; subword.s - byte and halfword loads (sign/zero extension at every offset), byte/halfword
; stores, and SWL/SWR at every offset.  Stores are checked in memory.
;
; Memory: +0 = 80 FF 7F 01, +4 = 80 01 FF FE (big-endian bytes)
;
;   LB  +0 0xFFFFFF80   LBU +0 0x80   LB +1 0xFFFFFFFF   LBU +1 0xFF   LB +2 0x7F   LB +3 0x01
;   LH  +0 0xFFFF80FF   LHU +0 0x80FF  LH +2 0x7F01   LH +4 0xFFFF8001   LHU +6 0xFFFE   LH +6 0xFFFFFFFE
;
; Stores, R = 0x11223344, every target word initialised to 0xAABBCCDD:
;   SWL k=1 (+0x11)   (W & 0xFF000000) | (R >> 8)          = 0xAA112233
;   SWR k=1 (+0x15)   (W & 0x0000FFFF) | (R << 16)         = 0x3344CCDD
;   SWL k=0 (+0x18)   R                                     = 0x11223344
;   SWL k=3 (+0x1F)   (W & 0xFFFFFF00) | (R >> 24)         = 0xAABBCC11
;   SWR k=3 (+0x23)   R                                     = 0x11223344
;   SWR k=0 (+0x24)   (W & 0x00FFFFFF) | (R << 24)         = 0x44BBCCDD
;   SWL +0x29 / SWR +0x2C   the unaligned word store pair: bytes 0x29..0x2C = 11 22 33 44
;                       word +0x28 = 0xAA112233, word +0x2C = 0x44BBCCDD
;   SB 12 34 56 78 to +8..+0xB   = 0x12345678
;   SH BEEF to +0xC, CAFE to +0xE = 0xBEEFCAFE
;
%include "test.inc"
TEST "subword"
INIT_REG s0, 0x80100000
SEGMENT code, 0x80001000
  LB  t0, s0, 0
  LBU t1, s0, 0
  LB  t2, s0, 1
  LBU t3, s0, 1
  LB  t4, s0, 2
  LB  t5, s0, 3
  LH  t6, s0, 0
  LHU t7, s0, 0
  LH  s1, s0, 2
  LH  s2, s0, 4
  LHU s3, s0, 6
  LH  s4, s0, 6

  LI  a0, 0x11223344
  SWL a0, s0, 0x11
  SWR a0, s0, 0x15
  SWL a0, s0, 0x18
  SWL a0, s0, 0x1F
  SWR a0, s0, 0x23
  SWR a0, s0, 0x24
  SWL a0, s0, 0x29
  SWR a0, s0, 0x2C

  ADDIU a1, zero, 0x12
  SB  a1, s0, 8
  ADDIU a1, zero, 0x34
  SB  a1, s0, 9
  ADDIU a1, zero, 0x56
  SB  a1, s0, 10
  ADDIU a1, zero, 0x78
  SB  a1, s0, 11
  LI  a2, 0x1234BEEF               ; only the low halfword is stored
  SH  a2, s0, 12
  LI  a2, 0xCAFE
  SH  a2, s0, 14
  LW  s5, s0, 8                    ; read back through the (write-allocated) D-cache
  LW  s6, s0, 12
  NOP
  HALT
ENDSEGMENT
SEGMENT data, 0x80100000
  dd 0x80FF7F01, 0x8001FFFE, 0, 0
  dd 0xAABBCCDD, 0xAABBCCDD, 0xAABBCCDD, 0xAABBCCDD
  dd 0xAABBCCDD, 0xAABBCCDD, 0xAABBCCDD, 0xAABBCCDD
ENDSEGMENT
MEMCHECK result, 0x100000
  dd 0x80FF7F01, 0x8001FFFE, 0x12345678, 0xBEEFCAFE
  dd 0xAA112233, 0x3344CCDD, 0x11223344, 0xAABBCC11
  dd 0x11223344, 0x44BBCCDD, 0xAA112233, 0x44BBCCDD
ENDMEMCHECK
EXPECT_REG t0, 0xFFFFFF80
EXPECT_REG t1, 0x80
EXPECT_REG t2, 0xFFFFFFFF
EXPECT_REG t3, 0xFF
EXPECT_REG t4, 0x7F
EXPECT_REG t5, 0x01
EXPECT_REG t6, 0xFFFF80FF
EXPECT_REG t7, 0x80FF
EXPECT_REG s1, 0x7F01
EXPECT_REG s2, 0xFFFF8001
EXPECT_REG s3, 0xFFFE
EXPECT_REG s4, 0xFFFFFFFE
EXPECT_REG s5, 0x12345678
EXPECT_REG s6, 0xBEEFCAFE
TEST_END
