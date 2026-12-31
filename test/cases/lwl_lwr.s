;
; lwl_lwr.s - unaligned loads, every byte offset, and the LWL/LWR internal bypass
;
; Memory (big-endian bytes):  +0: 00 11 22 33   +4: 44 55 66 77
; W(+0) = 0x00112233.  With k = address & 3 and R the register's previous value:
;
;   LWL: R = (W << 8k) | (R & ((1 << 8k) - 1))
;        k=0 0x00112233   k=1 0x112233DD   k=2 0x2233CCDD   k=3 0x33BBCCDD      (R = 0xAABBCCDD)
;   LWR: R = (W >> 8(3-k)) | (R & ~(0xFFFFFFFF >> 8(3-k)))
;        k=0 0xAABBCC00   k=1 0xAABB0011   k=2 0xAA001122   k=3 0x00112233
;
; The classic unaligned pair LWL rt, 1(b) / LWR rt, 4(b) - with the LWR in the LWL's delay slot,
; no NOP - yields bytes 1..4 = 0x11223344: the R3000 forwards the first merge to the second.
; The same bypass applies after a plain LW: LW t2, 4(b) / LWL t2, 1(b) merges with 0x44556677
; (giving 0x11223377), not with t2's value before the LW (which would give 0x112233EE).
;
%include "test.inc"
TEST "lwl_lwr"
INIT_REG s0, 0x80100000
SEGMENT code, 0x80001000
  LWL t0, s0, 1
  LWR t0, s0, 4                ; 0x11223344

  LI  t1, 0xAABBCCDD
  LWL t1, s0, 0                ; 0x00112233
  LI  t2, 0xAABBCCDD
  LWL t2, s0, 1                ; 0x112233DD
  LI  t3, 0xAABBCCDD
  LWL t3, s0, 2                ; 0x2233CCDD
  LI  t4, 0xAABBCCDD
  LWL t4, s0, 3                ; 0x33BBCCDD

  LI  t5, 0xAABBCCDD
  LWR t5, s0, 0                ; 0xAABBCC00
  LI  t6, 0xAABBCCDD
  LWR t6, s0, 1                ; 0xAABB0011
  LI  t7, 0xAABBCCDD
  LWR t7, s0, 2                ; 0xAA001122
  LI  s1, 0xAABBCCDD
  LWR s1, s0, 3                ; 0x00112233

  LI  s2, 0xEEEEEEEE
  LW  s2, s0, 4                ; 0x44556677 ...
  LWL s2, s0, 1                ; ... bypassed into the merge: 0x11223377

  LI  s3, 0x12345678
  LWL s3, s0, 1                ; the delay slot instruction writes s3 too and is younger
  ADDIU s3, zero, 9            ; 9
  NOP
  HALT
ENDSEGMENT
SEGMENT data, 0x80100000
  dd 0x00112233, 0x44556677
ENDSEGMENT
EXPECT_REG t0, 0x11223344
EXPECT_REG t1, 0x00112233
EXPECT_REG t2, 0x112233DD
EXPECT_REG t3, 0x2233CCDD
EXPECT_REG t4, 0x33BBCCDD
EXPECT_REG t5, 0xAABBCC00
EXPECT_REG t6, 0xAABB0011
EXPECT_REG t7, 0xAA001122
EXPECT_REG s1, 0x00112233
EXPECT_REG s2, 0x11223377
EXPECT_REG s3, 9
TEST_END
