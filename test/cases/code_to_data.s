;
; code_to_data.s - a page of RAM that held code gets data, then code again
;
; What it is for: the fast core keeps a decoded copy of every page it has run from, and stores there
; have to mark the words they change.  A page that has become data loses the copy (r4kdec.asm
; k_page_drop: 256 stores to words already marked), and has to be decoded
; afresh when code runs there again.  The accurate core and the reference model see uncached stores and
; fetches.
;
; s0 = P = 0xA0010000 (kseg1: no I-cache in between).  After stores of code the last word is read back,
; so that they are in memory.  f = P + 0: JR ra with one instruction in its delay slot.
;
;   1  f adds 1 to s1; 20 calls (the page JIT makes a block of it)               s1 = 20
;   2  20 other pages, each with such a function of its own, called once          s4 = 20
;   3  600 stores to 32 words of P: the last i with i mod 32 = k in word k        (memory)
;   4  f is written again: adds 3 to s2; 20 calls                                 s2 = 60
;   5  f is written again: adds 7 to s3; 20 calls                                 s3 = 140
;   6  SB changes its 7 to 9; 20 calls                                            s3 = 320
;   7  g = P + 0x200 stores 600 times to P + 0x180 while it runs in P itself
;      (600 down to 1), and f again, 3 calls                                      s3 = 347
;   8  600 SBs and SHs to P + 0x300 (i mod 32, each a byte and a half away)       (memory)
;      and f again, 3 calls                                                       s3 = 374
;
%include "test.inc"
TEST "code_to_data"
%macro CALLS 2                                    ; register with the address, times
  ADDIU t1, zero, %2
%%c:
  JALR  %1
  NOP
  ADDIU t1, t1, -1
  BGTZ  t1, %%c
  NOP
%endmacro
SEGMENT code, 0x80001000
  LI    s0, 0xA0010000
  CALLS s0, 20                  ; 1
  LI    t0, 0xA0020000          ; 2
  LI    a0, 0x03E00008          ; JR ra
  LI    a1, 0x26940001          ; ADDIU s4, s4, 1
  ADDIU t1, zero, 20
fill:
  SW    a0, t0, 0
  SW    a1, t0, 4
  LW    v0, t0, 4
  NOP
  JALR  t0
  NOP
  ADDIU t1, t1, -1
  BGTZ  t1, fill
  ADDIU t0, t0, 0x1000
  MOVE  t1, zero                ; 3
  ADDIU t2, zero, 600
data:
  ANDI  t3, t1, 31
  SLL   t3, t3, 2
  ADDU  t3, t3, s0
  SW    t1, t3, 0x100
  ADDIU t1, t1, 1
  BNE   t1, t2, data
  NOP
  LI    a1, 0x26520003          ; 4: ADDIU s2, s2, 3
  SW    a1, s0, 4
  LW    v0, s0, 4
  NOP
  CALLS s0, 20
  LI    a1, 0x26730007          ; 5: ADDIU s3, s3, 7
  SW    a1, s0, 4
  LW    v0, s0, 4
  NOP
  CALLS s0, 20
  ADDIU a1, zero, 9             ; 6
  SB    a1, s0, 7
  LW    v0, s0, 4
  NOP
  CALLS s0, 20
  ADDIU t1, zero, 600           ; 7
  ADDIU t0, s0, 0x200
  JALR  t0
  NOP
  CALLS s0, 3
  MOVE  t1, zero                ; 8
bytes:
  ANDI  t3, t1, 31
  SLL   t3, t3, 2
  ADDU  t3, t3, s0
  SB    t1, t3, 0x301
  SH    t1, t3, 0x302
  ADDIU t1, t1, 1
  BNE   t1, t2, bytes
  NOP
  LW    v0, s0, 0x300
  NOP
  CALLS s0, 3
  HALT
ENDSEGMENT
SEGMENT page, 0x80010000
  JR    ra                      ; f
  ADDIU s1, s1, 1
  times 126 dd 0
g:
  SW    t1, s0, 0x180
  ADDIU t1, t1, -1
  BGTZ  t1, g
  NOP
  JR    ra
  NOP
ENDSEGMENT
MEMCHECK words, 0x10100
%assign i 0
%rep 32
  %if i < 24
  dd 576 + i
  %else
  dd 544 + i
  %endif
  %assign i i + 1
%endrep
  dd 1
ENDMEMCHECK
MEMCHECK bytes, 0x10300
%assign i 0
%rep 32
  %if i < 24
  dd (((576 + i) & 0xFF) << 16) | (576 + i)
  %else
  dd (((544 + i) & 0xFF) << 16) | (544 + i)
  %endif
  %assign i i + 1
%endrep
ENDMEMCHECK
EXPECT_REG s1, 20
EXPECT_REG s2, 60
EXPECT_REG s3, 374
EXPECT_REG s4, 20
TEST_END
