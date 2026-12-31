;
; t_wbuf.s - timing: the 4 deep write buffer, write buffer full stalls, and reads waiting for the
; write buffer to drain
;
; Machine: irefill 32 (one refill of 39 cycles brings the whole program), rd_lat 8, wr_lat 10.
;
;   c41  LUI s0
;   c42  SW #1 ALU      MEM c43: start 43, done 53
;   c43  SW #2          MEM c44: start 53 (bus busy), done 63
;   c44  SW #3          MEM c45: 63 → 73
;   c45  SW #4          MEM c46: 73 → 83          ring = {53, 63, 73, 83}
;   c46  SW #5          MEM c47: the write 4 pushes ago completes at 53 > 47: full, stall 6
;                                → now 53, start = max(53, 83) = 83, done 93
;        (cycle 47 completes at 53)
;   c54  LW (uncached)  ALU                                 [the ALU of cycle 47 was SW #5's
;                                                            successor: see below]
;
; Careful with "which instruction is in ALU when": in cycle 47 the MEM stage holds SW #5 and ALU
; holds the LW.  So:
;   c47  MEM SW #5 (stall 6 → 53), ALU LW: kseg1 → uncached          (cycle ends, now = 54)
;   c54  MEM LW: uncached read, must wait for the write buffer: W = 93 - 54 = 39,
;               S = 39 + rd_lat 8 = 47 → now 101.   ALU: LUI k1          (now = 102)
;  c102  ALU SW (halt)
;  c103  MEM SW (halt): write buffer slot ok (ring[1] = 63 <= 103), start = max(103, 93) = 103,
;        done 113  ← the halt cycle.  ALU: B.  The run ends: now = 104.
;
;  instret = 104 - (39 + 6 + 47) - 2 = 10 = words 0..9 (LUI, 5 SW, LW, LUI, SW, B)
;  t0 = the value SW #1 wrote, read back uncached: 0x1234
;
%include "test.inc"
TEST "t_wbuf"
CONFIG irefill, 32
CONFIG rd_lat, 8
CONFIG wr_lat, 10
INIT_REG t1, 0x1234
INIT_REG s6, 0xA0100000
SEGMENT code, 0x80001000
  LUI s0, 0x8010
  SW  t1, s0, 0
  SW  zero, s0, 4
  SW  zero, s0, 8
  SW  zero, s0, 12
  SW  zero, s0, 16
  LW  t0, s6, 0
  HALT
ENDSEGMENT
EXPECT_REG t0, 0x1234
EXPECT_CYCLES 113
EXPECT_INSTRET 10
TEST_END
