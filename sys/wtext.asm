;
; wtext.asm - the texts of wtext.inc's WSTR: UTF-16 out of UTF-8, once, at the start
;

default rel
bits 64

global wtext_start

extern MultiByteToWideChar, ptrs_start                                        ; (kernel32; ptrs.asm)

section .rdata$w1 rdata align=1                   ; (the linker puts the .rdata$w sections together in
bytes_from:                                       ; the order of their names,
section .rdata$w3 rdata align=1
bytes_upto:
section .bss$w1 bss align=2                       ; and the .bss$w ones)
letters:

section .text

; wtext_start() - a program's start, and a test library's entry point: the texts, and the tables of
; addresses too (ptrs.inc) -> eax isn't 0
wtext_start:
  sub rsp, 56
  call ptrs_start
  lea r8, [bytes_from]
  lea r9, [bytes_upto]
  sub r9d, r8d
  mov [rsp + 40], r9d                             ; (no text has more letters than bytes)
  lea rax, [letters]
  mov [rsp + 32], rax
  xor edx, edx
  mov ecx, 65001                                  ; CP_UTF8
  call MultiByteToWideChar
  add rsp, 56
  ret
