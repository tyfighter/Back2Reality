;
; t_calib_prom.s - the same clock measurement as t_calib.s, run from outside RAM at a cached address
;
; The Power Series' IO3 monitor times 1026 instructions with the 8254 at 0x90661430, a kseg0 address of
; an alias of RAM that only the bus knows (docs/cpu-board.md, DIRECT_MEM), and leaves a CPU out of its
; list if they take too long.  An R3000 has the loop in its I-cache from the first pass on, whatever is
; behind the address, so the window is the one of t_calib.s to the cycle.  The fast core has no caches
; and reads each such instruction from the bus: until 2026-12-27 it charged rd_lat for each, and the
; window was 9 times as long.  Here the PROM stands for the alias: at 0x9FC00000 it is cached.
;
; Machine and program: t_calib.s, which explains the window.
;
%include "test.inc"
TEST "t_calib_prom"
CONFIG irefill, 32
CONFIG rd_lat, 8
CONFIG rd_word, 1
CONFIG wr_lat, 4
INIT_REG t0, 2                    ; passes
INIT_REG t1, 0xBF000000           ; the test devices, uncached (clock at +8, latch at +12)
INIT_REG t2, 0x80
INIT_REG t3, 0xBFC00000           ; the PROM, uncached: a read that drains the write buffer
SEGMENT code, 0x9FC01000
pass:
  ADDIU t5, zero, 0x200
  SB    t2, t1, 8                 ; start the clock
  LW    at, t3, 0                 ; drain the write buffer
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
EXPECT_CYCLES 2173                ; (as t_calib.s: a refill reads the PROM as it reads RAM)
EXPECT_INSTRET 2077
TEST_END
