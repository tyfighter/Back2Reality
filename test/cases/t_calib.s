;
; t_calib.s - IRIX's CPU clock measurement, pinned to the cycle (docs/fast-core.md)
;
; IRIX 5.3 learns the CPU's MHz in _ticksper1024inst (0x8000ddd0 in the patched kernel): a store
; starts 8254 counter 2, an uncached read of the MPSR drains the write buffer, then
;
;       bgtz  t5, .          ; t5 = 512
;       addiu t5, t5, -1     ; (delay slot)
;
; runs 1026 instructions and a second store latches the counter.  It does this twice (the first
; pass fills the caches) and keeps the second.  findcpufreq_raw picks the nearest entry of a table
; of clocks, and the margin is tight (IP13: about 35 cycles either way), so Ty's condition for an
; R3000 translator - IRIX must keep naming the board's MHz - comes down to this window.  The test
; bus's clock (sys/testbus.asm) stands in for the 8254: a store to 0x1F000008 records its bus
; completion cycle, a store to 0x1F00000C records the latch, a read of 0x1F000008 gives the
; difference.  Every core - the interpreter, the reference model, the translator - must give the
; same number, exactly.
;
; Machine: irefill 32, rd_lat 8, rd_word 1, wr_lat 4.  The whole program is under 32 words, so the
; first pass's I-cache refills bring it all and the second pass runs from a warm I-cache.
;
; The second pass, with m = the cycle the start store does MEM:
;
;   m       MEM  SB (start)   the write buffer is empty: start m, done m + wr_lat = m + 4
;   m+1     MEM  LW (PROM, uncached): waits for the write buffer, W = (m + 4) - (m + 1) = 3,
;                S = W + rd_lat = 11 stall cycles
;   m+13    MEM  NOP          (the LW's cycle, then its 11 stalls)
;   m+14    MEM  the loop's first BGTZ; the loop runs 513 BGTZ + 513 ADDIU = 1026 instructions
;                (t5 = 512 .. 0 at the branches), none of them stalls
;   m+1040  MEM  SB (latch)   the write buffer is empty again: done m + 1040 + 4
;
;   window = (m + 1044) - (m + 4) = 1040
;
; The ADDIU before the start store and the 1026 loop instructions are the "1024 instructions" of
; the IRIX routine's name; 94 ticks of 3.6864 MHz at 40 MHz in the emulator includes this window.
;
%include "test.inc"
TEST "t_calib"
CONFIG irefill, 32
CONFIG rd_lat, 8
CONFIG rd_word, 1
CONFIG wr_lat, 4
INIT_REG t0, 2                    ; passes
INIT_REG t1, 0xBF000000           ; the test devices, uncached (clock at +8, latch at +12)
INIT_REG t2, 0x80                 ; what IRIX stores (any value will do)
INIT_REG t3, 0xBFC00000           ; the PROM, uncached: a read that drains the write buffer
SEGMENT code, 0x80001000
pass:
  ADDIU t5, zero, 0x200
  SB    t2, t1, 8                 ; start the clock
  LW    at, t3, 0                 ; drain the write buffer (IRIX: lw of the MPSR)
  NOP
loop:
  BGTZ  t5, loop
  ADDIU t5, t5, -1
  SB    t2, t1, 12                ; latch
  LW    at, t3, 0
  NOP
  ADDIU t0, t0, -1
  BNE   t0, zero, pass
  NOP
  LW    t4, t1, 8                 ; the window, latch - start
  NOP
  HALT
ENDSEGMENT
EXPECT_REG t0, 0
EXPECT_REG t4, 1040
EXPECT_REG t5, 0xFFFFFFFF
EXPECT_CYCLES 2173                ; measured (interpreter and reference model agree), 2026-11-07
EXPECT_INSTRET 2077               ; 2 x 1036 per pass, LW + NOP, HALT's LUI + SW + B
TEST_END
