;
; isolate.s - cache isolation (IsC) and swapping (SwC), the way PROM and kernel cache code use them
;
; Data: memory word 0 = 0x11111111, word 1 = 0x22222222 at pa 0x100000.
;
; 1. IsC = 1: SW writes only the D-cache (valid tag, data), SB invalidates the line, loads read the
;    cache whatever the tag and set Status.CM when it doesn't match.  Memory is untouched.
;      t2 = 0xDEADBEEF (isolated load, hit: CM = 0 → t3 = 0x00010000)
;      t4 = 0          (isolated load of a never-filled line: data 0, CM = 1 → t5 = 0x00090000)
;    Back to normal:
;      t6 = 0xDEADBEEF (cached load hits the line the isolated store made valid)
;      t7 = 0x22222222 (the line the isolated SB invalidated misses and refills from memory)
; 2. IsC = SwC = 1: stores go to the I-cache (and the code between the MTC0s is fetched from the
;    D-cache RAM: it runs cached, unlike real cache code, which runs from kseg1).
;    Writing "ADDIU v0, zero, 2; JR ra; NOP" over the
;    lines of `func` (whose memory says ADDIU v0, zero, 1) and calling it runs the I-cache
;    contents - which requires the store to have kept the predecoded form in sync: s2 = 2.
; 3. A partial store with IsC = SwC = 1 invalidates func's first line: calling it again misses,
;    refills from memory: s1 = 1.
;
%include "test.inc"
TEST "isolate"
CONFIG irefill, 4
SEGMENT code, 0x80001000
  LUI   s0, 0x8010
  LI    t0, 0x00010000          ; IsC
  MTC0  t0, C0_STATUS
  NOP
  NOP
  LI    t1, 0xDEADBEEF
  SW    t1, s0, 0
  SB    t1, s0, 4
  LW    t2, s0, 0
  MFC0  t3, C0_STATUS
  LW    t4, s0, 8
  MFC0  t5, C0_STATUS
  MTC0  zero, C0_STATUS
  NOP
  NOP
  LW    t6, s0, 0
  LW    t7, s0, 4

  LI    t0, 0x00030000          ; IsC | SwC
  MTC0  t0, C0_STATUS
  NOP
  NOP
  LI    a0, 0x80002000          ; func
  LI    a1, 0x24020002          ; ADDIU v0, zero, 2
  SW    a1, a0, 0
  LI    a1, 0x03E00008          ; JR ra
  SW    a1, a0, 4
  SW    zero, a0, 8             ; NOP
  MTC0  zero, C0_STATUS
  NOP
  NOP
  JALR  a0
  NOP
  MOVE  s2, v0

  LI    t0, 0x00030000
  MTC0  t0, C0_STATUS
  NOP
  NOP
  SB    zero, a0, 0             ; invalidate func's first I-cache line
  MTC0  zero, C0_STATUS
  NOP
  NOP
  JALR  a0
  NOP
  MOVE  s1, v0
  HALT
ENDSEGMENT
SEGMENT func, 0x80002000
  ADDIU v0, zero, 1
  JR    ra
  NOP
  NOP
ENDSEGMENT
SEGMENT data, 0x80100000
  dd 0x11111111, 0x22222222
ENDSEGMENT
MEMCHECK result, 0x100000
  dd 0x11111111, 0x22222222
ENDMEMCHECK
EXPECT_REG t2, 0xDEADBEEF
EXPECT_REG t3, 0x00010000
EXPECT_REG t4, 0
EXPECT_REG t5, 0x00090000
EXPECT_REG t6, 0xDEADBEEF
EXPECT_REG t7, 0x22222222
EXPECT_REG s2, 2
EXPECT_REG s1, 1
TEST_END
