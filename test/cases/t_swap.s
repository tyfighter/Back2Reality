;
; t_swap.s - timing and data: swapped caches (Status.SwC = 1, r3k.inc section 4).  With the caches
; swapped, cached instruction fetches use the D-cache RAM (irefill words per miss, no streaming)
; and cached data accesses use the I-cache RAM (drefill words per load miss, SW write-allocates).
;
; Machine: irefill 4, drefill 1, rd_lat 8, rd_word 1, wr_lat 1, caches 64 KB, no streaming.
; An instruction refill costs S = W + 8 + 3 = 11 + W, a data refill S = W + 8.  Data: word 0 at
; pa 0x100000 = 0x12345678.  Code at 0x80001000: w0..w16 below (word n at 0x1000 + 4n).
;
;   c0    IF w0
;   c1    RD w0: I-cache miss, block w0..w3: S = 11 → 12                            (end: 13)
;   c13   ALU w0  LUI t0, 2 (SwC)
;   c14   ALU w1  MTC0 Status
;   c15   ALU w2; IF w4 (0x1010) - before the swap: an I-cache fetch
;   c16   WB: Status = SwC, fetch window invalidated.  ALU w3.  RD w4: I-cache miss, block
;         w4..w7 into the I-cache RAM: S = 11 → 27.  IF w5: swapped                 (end: 28)
;   c28   ALU w4.  RD w5: swapped, D-cache RAM miss: block w4..w7 into the D-cache RAM:
;         S = 11 → 39                                                                (end: 40)
;   c40   ALU w5  LW t1, 0.  RD w6: swapped hit
;   c41   MEM w5: swapped load, I-cache RAM miss: 1 word: S = 8 → 49.  ALU w6 NOP    (end: 50)
;   c50   WB t1.  ALU w7  SW t1, 4.  RD w8 (0x1020): swapped miss, block w8..w11 into the D-cache
;         RAM: S = 11 → 61                                                           (end: 62)
;   c62   MEM w7: swapped SW: write-allocate in the I-cache RAM (tag, data, predecode); write
;         buffer: start 62, done 63.  ALU w8  LW t2, 4.  RD w9: swapped hit
;   c63   MEM w8: swapped load hits the line the SW allocated: no stall.  ALU w9  MTC0 Status, 0
;   c64   ALU w10.  RD w11: swapped hit.  IF w12 (0x1030): still swapped (MTC0 not committed)
;   c65   WB: Status = 0, window invalidated.  ALU w11.  RD w12: swapped miss (its tag was
;         chosen at c64), block w12..w15 into the D-cache RAM: W = 0, S = 11 → 76.  IF w13: an
;         I-cache fetch again                                                        (end: 77)
;   c77   ALU w12  LW t3, 4.  RD w13: I-cache miss, block w12..w15: S = 11 → 88     (end: 89)
;   c89   MEM w12: the real D-cache, which never held word 1 (the SW allocated in the I-cache
;         RAM): miss, S = 8 → 97; t3 comes from memory, which the SW wrote through.  The miss
;         sets Status.CM: final Status 0x00080000.
;         ALU w13  LUI k1                                                            (end: 98)
;   c98   ALU w14  SW (halt)
;   c99   MEM w14: start 99, done 100 ← the halt cycle.  ALU w15 (B).  RD w16 (0x1040): I-cache
;         miss: W = 100 - 99 = 1, S = 12 → 111                                       (end: 112)
;
;   stalls 11 + 11 + 11 + 8 + 11 + 11 + 11 + 8 + 12 = 94, bubbles 2: instret = 112 - 94 - 2 = 16
;   (w0..w15)
;
%include "test.inc"
TEST "t_swap"
CONFIG irefill, 4
CONFIG drefill, 1
CONFIG rd_lat, 8
CONFIG rd_word, 1
CONFIG wr_lat, 1
INIT_REG s0, 0x80100000
SEGMENT code, 0x80001000
  LUI   t0, 0x0002              ; w0   SwC
  MTC0  t0, C0_STATUS           ; w1
  NOP                           ; w2
  NOP                           ; w3
  NOP                           ; w4   fetched before the swap takes effect
  LW    t1, s0, 0               ; w5   the first swapped fetch
  NOP                           ; w6   (load delay slot)
  SW    t1, s0, 4               ; w7
  LW    t2, s0, 4               ; w8
  MTC0  zero, C0_STATUS         ; w9
  NOP                           ; w10
  NOP                           ; w11
  LW    t3, s0, 4               ; w12
  HALT                          ; w13 LUI, w14 SW, w15 B, w16 NOP
ENDSEGMENT
SEGMENT data, 0x80100000
  dd 0x12345678, 0
ENDSEGMENT
MEMCHECK result, 0x100004
  dd 0x12345678
ENDMEMCHECK
EXPECT_REG t1, 0x12345678
EXPECT_REG t2, 0x12345678
EXPECT_REG t3, 0x12345678
EXPECT_COP0 C0_STATUS, 0x00080000
EXPECT_CYCLES 100
EXPECT_INSTRET 16
TEST_END
