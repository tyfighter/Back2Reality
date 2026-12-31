;
; cache_miss_bit.s - Status.CM is the tag compare of the last D-cache *load*, isolated or not
;
; (r3k.inc section 4; Ty, 2026-10-26.)  Every load that looks at a D-cache tag - isolated, or
; cached - sets CM to the compare (1 = mismatch); uncached loads without IsC and every store leave
; it alone.  The manuals only describe the isolated load; the Power Series PROM's cache test
; (0xbfc14764) and ide's D-cache function test (0xb0057628) both expect CM from a normal cached
; load: set after a miss (step 6, the ide sequence: a plain SW retags the line, then a cached LW
; misses), clear after a hit.  A NOP separates every access from the MFC0 that looks at Status.
;
; D-cache 4 KB, so s1 = s0 + 4 KB has the same index and another tag.  The runner starts with
; every cache entry invalid.  Data: 0x11111111 at pa 0x100000 (s0), 0 at pa 0x101000 (s1).
;
;   t1  isolated SW to s0 (entry invalid): stores don't compare     0x00010000
;   t2  isolated LW of s0 (hits what the SW wrote)                  0x00010000  t3 = 0xDEADBEEF
;   t4  isolated LW of s1 (the entry holds s0: mismatch)            0x00090000
;   t5  IsC cleared, CM kept; a cached LW of s0 hits the entry the  0x00000000  t6 = 0xDEADBEEF
;       isolated SW made: CM cleared
;   t7  a plain SW to s1 retags the entry: CM unchanged             0x00000000
;   s3  a cached LW of s0 misses and refills from memory: CM set    0x00080000  t8 = 0x11111111
;   s4  a cached LW of s0 that hits: CM cleared                     0x00000000
;   s5  a cached LW of s1 misses (CM set), then an uncached LW of   0x00080000
;       s0 (kseg1): CM unchanged
;   s6  Status = IsC | CM; isolated SB to s0 and SW to s1: stores   0x00090000
;       leave CM alone
;   s7  isolated LW of s1 (hits what the isolated SW wrote)         0x00010000
;
%include "test.inc"
TEST "cache_miss_bit"
CONFIG dcache_size, 0x1000
CONFIG init_status, 0
SEGMENT code, 0x80001000
  LUI   s0, 0x8010              ; 0x80100000
  LI    s1, 0x80101000          ; same D-cache index, other tag
  LI    s2, 0xA0100000          ; s0 through kseg1
  LI    t0, 0x00010000          ; IsC
  MTC0  t0, C0_STATUS
  NOP
  NOP
  LI    a0, 0xDEADBEEF
  SW    a0, s0, 0               ; 1: isolated store, entry invalid
  NOP
  MFC0  t1, C0_STATUS
  LW    t3, s0, 0               ; 2: isolated hit
  NOP
  MFC0  t2, C0_STATUS
  LW    t0, s1, 0               ; 3: isolated, other tag
  NOP
  MFC0  t4, C0_STATUS
  LI    a1, 0xFFFEFFFF
  AND   a1, t4, a1              ; 4: clear IsC, keep CM
  MTC0  a1, C0_STATUS
  NOP
  NOP
  LW    t6, s0, 0               ; 5: cached hit (the isolated SW's entry)
  NOP
  MFC0  t5, C0_STATUS
  SW    zero, s1, 0             ; 6: plain store, retags the entry
  NOP
  MFC0  t7, C0_STATUS
  LW    t8, s0, 0               ;    cached miss, refill
  NOP
  MFC0  s3, C0_STATUS
  LW    t0, s0, 0               ; 7: cached hit
  NOP
  MFC0  s4, C0_STATUS
  LW    t0, s1, 0               ; 8: cached miss ...
  LW    t0, s2, 0               ;    ... then an uncached load
  NOP
  MFC0  s5, C0_STATUS
  LI    a2, 0x00090000          ; 9: IsC | CM
  MTC0  a2, C0_STATUS
  NOP
  NOP
  SB    zero, s0, 0             ;    isolated stores: a partial store (invalidates) ...
  SW    a0, s1, 0               ;    ... and a SW to another tag (retags the entry)
  NOP
  MFC0  s6, C0_STATUS
  LW    t0, s1, 0               ; 10: isolated hit
  NOP
  MFC0  s7, C0_STATUS
  MTC0  zero, C0_STATUS
  NOP
  NOP
  HALT
ENDSEGMENT
SEGMENT data, 0x80100000
  dd 0x11111111
ENDSEGMENT
EXPECT_REG t1, 0x00010000
EXPECT_REG t2, 0x00010000
EXPECT_REG t3, 0xDEADBEEF
EXPECT_REG t4, 0x00090000
EXPECT_REG t5, 0x00000000
EXPECT_REG t6, 0xDEADBEEF
EXPECT_REG t7, 0x00000000
EXPECT_REG s3, 0x00080000
EXPECT_REG t8, 0x11111111
EXPECT_REG s4, 0x00000000
EXPECT_REG s5, 0x00080000
EXPECT_REG s6, 0x00090000
EXPECT_REG s7, 0x00010000
TEST_END
