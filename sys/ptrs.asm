;
; ptrs.asm - what every program of ours has: the tables of ptrs.inc's ADDRS, addresses made of
; distances from the program's start, once; and the ends that routines share (cold.inc's BACK)
;

default rel
bits 64

global ptrs_start

extern __ImageBase                                ; (the linker's)

section .rdata$p1 rdata align=4                   ; (the linker puts the .rdata$p sections together
                                                  ; in the order
from:                                             ; of their names,
section .rdata$p3 rdata align=4
upto:
section .bss$p1 bss align=8                       ; and the .bss$p ones)
table:

section .text

; ptrs_start() - first of all in a program, and a test library's entry point (after another one its
; tables are the same) -> eax isn't 0
ptrs_start:
  push rsi
  push rdi
  lea rsi, [from]
  lea rdi, [table]
  lea rcx, [upto]
  lea rdx, [__ImageBase]
  jmp .more
.next:
  lodsd
  add eax, eax                                    ; a number?  (bit 31)
  jc .number
  jz .put                                         ; 0
  shr eax, 1
  add rax, rdx
  jmp .put
.number:
  sar eax, 1
  cdqe
.put:
  stosq
.more:
  cmp rsi, rcx
  jb .next
  mov eax, 1
  pop rdi
  pop rsi
  ret

; ── routines' ends ──
; back_N_ROOM: here goes a routine that began by pushing the first N of rbx rsi rdi r12 r13 r14 r15
; and making ROOM bytes of room on the stack.  A ladder for each N, a step for 16 bytes more; the
; room of a routine that calls others is 32 to 112 or, with an even N, 40 to 120
%macro LADDER 1.nolist
  %assign room 32 + 8 * (~(%1) & 1)
  %assign step 80
  %rep 5
    %assign at room + step
    global back_%1_%[at]
back_%1_%[at]:
    add rsp, 16
    %assign step step - 16
  %endrep
  global back_%1_%[room]
back_%1_%[room]:
  add rsp, room
%endmacro

  LADDER 4
  jmp back_4
  LADDER 5
  jmp back_5
  LADDER 6
  jmp back_6
  LADDER 7
  pop r15
back_6:
  pop r14
back_5:
  pop r13
back_4:
  pop r12
back_3:
  pop rdi
back_2:
  pop rsi
  pop rbx
  ret
  LADDER 3
  jmp back_3
  LADDER 2
  jmp back_2
  LADDER 1
  pop rbx
  ret
