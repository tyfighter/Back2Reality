;
; isolate_uncached.s - uncached accesses while the cache is isolated (IsC)
;
; (r3k.inc section 4; Ty, 2026-10-25.)  IsC isolates every reference: nothing reaches memory.
; An uncached *store* goes nowhere - not to memory, and not to the cache, which only cacheable
; stores write - and, touching no cache entry, leaves Status.CM alone.  An uncached *load* reads
; the cache like a cached one.  The Power Series PROM's cache test (0xbfc14944) keeps its locals
; in an uncached stack while isolated and depends on exactly this.
;
; s0 = 0x80100000 (kseg0), s2 = 0xA0100000 (the same word, kseg1), s3 = 0xA0101000 (kseg1, same
; D-cache index as s0 with a 4 KB cache, another tag).  Memory word at pa 0x100000 = 0x11111111.
;
;   1  IsC.  SW 0xDEADBEEF to s0: cached, isolated - the cache only.
;   2  SW 0x22222222 to s2 and SB to s2: uncached, isolated - dropped.
;   3  LW t1 from s2: uncached, isolated - the cache:                     t1 = 0xDEADBEEF
;      MFC0 t2: the load hit (CM = 0)                                     t2 = 0x00010000
;   4  SW to s3: uncached, isolated, a different tag - dropped, CM stays: t3 = 0x00010000
;      LW t4 from s0: the cache still holds s0's word                     t4 = 0xDEADBEEF
;   5  Not isolated: LW t5 from s2 (uncached) reads memory, untouched:    t5 = 0x11111111
;      LW t6 from s0 (cached) hits the line step 1 wrote:                 t6 = 0xDEADBEEF
;   Memory at pa 0x100000 and 0x101000 is unchanged.
;
%include "test.inc"
TEST "isolate_uncached"
CONFIG dcache_size, 0x1000
CONFIG init_status, 0
SEGMENT code, 0x80001000
  LUI   s0, 0x8010
  LUI   s2, 0xA010
  LI    s3, 0xA0101000
  LI    t0, 0x00010000          ; IsC
  MTC0  t0, C0_STATUS
  NOP
  NOP
  LI    a0, 0xDEADBEEF
  SW    a0, s0, 0               ; 1
  LI    a1, 0x22222222
  SW    a1, s2, 0               ; 2
  SB    a1, s2, 1
  LW    t1, s2, 0               ; 3
  NOP
  MFC0  t2, C0_STATUS
  SW    a1, s3, 0               ; 4
  NOP
  MFC0  t3, C0_STATUS
  LW    t4, s0, 0
  MTC0  zero, C0_STATUS
  NOP
  NOP
  LW    t5, s2, 0               ; 5
  LW    t6, s0, 0
  NOP
  HALT
ENDSEGMENT
SEGMENT data, 0x80100000
  dd 0x11111111
ENDSEGMENT
SEGMENT data2, 0x80101000
  dd 0x33333333
ENDSEGMENT
MEMCHECK word0, 0x100000
  dd 0x11111111
ENDMEMCHECK
MEMCHECK word1, 0x101000
  dd 0x33333333
ENDMEMCHECK
EXPECT_REG t1, 0xDEADBEEF
EXPECT_REG t2, 0x00010000
EXPECT_REG t3, 0x00010000
EXPECT_REG t4, 0xDEADBEEF
EXPECT_REG t5, 0x11111111
EXPECT_REG t6, 0xDEADBEEF
TEST_END
