;
; logf.asm - log_f, which prints what a LOG says (logf.inc), through log.asm's routines
;

default rel
bits 64
%include "logf.inc"
%include "x86.inc"

global log_f

extern log_dec, log_hex8, log_hex32, log_hex64, log_str, log_char, log_nl, log_flush

section .text

; log_f(on the stack: the RVA of what to print): no general register changes, and the argument is
; gone after it
log_f:
  push r15                                        ; all of them, the lowest number first in memory
  push r14
  push r13
  push r12
  push r11
  push r10
  push r9
  push r8
  push rdi
  push rsi
  push rbp
  push rsp
  push rbx
  push rdx
  push rcx
  push rax
  add qword [rsp + 4 * 8], 13 * 8                 ; (rsp as the caller has it)
  mov rbx, rsp
  mov esi, [rsp + 17 * 8]
  lea rdi, [__ImageBase]
  add rsi, rdi
  sub rsp, 32
.next:
  movzx ebp, byte [rsi]
  inc rsi
  test ebp, ebp
  jz .out
  mov ecx, ebp
  cmp ebp, LF_TEXT
  ja .letter
  je .text
  cmp ebp, LF_NL
  jae .print
  movzx ecx, byte [rsi]                           ; a value: where it is -> rdx
  inc rsi
  mov eax, ecx
  and eax, 15
  lea rdx, [rbx + rax * 8]                        ; (a register: here)
  test cl, LF_RVA | LF_AT
  jz .there
  mov r8, [rdx]                                   ; from that register, or the program's start on:
  test cl, LF_AT
  cmovz r8, rdi
  movzx edx, word [rsi]                           ;   a word, or a dword
  add rsi, 2
  test cl, LF_RVA
  jz .near
  mov edx, [rsi - 2]
  add rsi, 2
.near:
  add rdx, r8
.there:
  shr ecx, 4
  and ecx, 3
  cmp ecx, 2
  ja .eight
  je .four
  test ecx, ecx
  movzx ecx, word [rdx]
  jnz .print
  movzx ecx, cl
  jmp .print
.four:
  mov ecx, [rdx]
  jmp .print
.eight:
  mov rcx, [rdx]
.print:
  lea rax, [how]
  mov eax, [rax + rbp * 4 - 4]
  add rax, rdi
  call rax
  jmp .next
.letter:
  call log_char
  jmp .next
.text:
  mov ecx, [rsi]
  add rsi, 4
  add rcx, rdi
  call log_str
  jmp .next
.out:
  add rsp, 32
  pop rax
  pop rcx
  pop rdx
  pop rbx
  pop rbp                                         ; (rsp's)
  pop rbp
  pop rsi
  pop rdi
  pop r8
  pop r9
  pop r10
  pop r11
  pop r12
  pop r13
  pop r14
  pop r15
  ret 8

section .rdata
align 4, db 0
how:                                              ; by LF_*
  RVA log_dec, log_hex8, log_hex32, log_hex64, log_str, log_char, log_nl, log_flush
