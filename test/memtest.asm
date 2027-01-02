;
; memtest.asm - the emulator's memory (sys/mem.asm) without the emulator, as a DLL: what it needs of
; the log and of Windows, and arrays (sys/mem.inc) to lay out, for test/memtest.py (build.ps1 -Test)
;
;  g_real holds Windows' VirtualAlloc and VirtualFree, from the test; g_fail makes one of the first
;  fail.  What goes to the log goes to the standard output: the test looks at a run that ends in
;  mem.asm.  g_arrays says what arrays there are.
;
%include "mem.inc"

default rel
bits 64

global VirtualAlloc, VirtualFree, log_str, log_dec, log_nl, log_flush, more_arrays, no_arrays
global log_char, log_hex8, log_hex32, log_hex64   ; (the last three only since sys/logf.asm knows them)
global g_real, g_fail, g_arrays, g_arrays_n

extern GetStdHandle, WriteFile

section .data
align 8, db 0
g_real:     dq 0, 0                               ; Windows' VirtualAlloc and VirtualFree
g_fail:     dd 0                                  ; n: the nth VirtualAlloc from now fails; -1: all
line_n:     dd 0

SIX         equ 0x20000 - ((70000 + 63) & ~63)    ; (the two end where 128 KiB do)

section .bss
line:       resb 256                              ; the log's line
odd:        resb 3
one_ptr:    array 100000
two_ptr:    array 4096, 4096
three_ptr:  array 1
four_ptr:   array 300001, 8
%define ARRAYS more                               ; (from here on: another group's)
five_ptr:   array 70000, 1 << 16
six_ptr:    array SIX

section .rdata
align 8, db 0
; the arrays: the pointer, its bytes, the alignment, the group (0: all, 1: more)
g_arrays:   dq one_ptr, 100000, 64, 0,  two_ptr, 4096, 4096, 0,  three_ptr, 1, 64, 0
            dq four_ptr, 300001, 8, 0,  five_ptr, 70000, 1 << 16, 1,  six_ptr, SIX, 64, 1
g_arrays_n: dd 6

section .text

; more_arrays(): the second group's
more_arrays:
  sub rsp, 40
  MEM_ARRAYS more, 0, "more arrays"
  add rsp, 40
  ret

; no_arrays(): a group that no module has an array of
no_arrays:
  sub rsp, 40
  MEM_ARRAYS nobodys, 0, "no arrays"
  add rsp, 40
  ret

VirtualAlloc:
  cmp dword [g_fail], 0
  je .go
  jl .none
  dec dword [g_fail]
  jnz .go
.none:
  xor eax, eax
  ret
.go:
  jmp [g_real]
VirtualFree:
  jmp [g_real + 8]

; ── the log: a line, to the standard output when it is flushed ──────────────────────────────────

; log_str(rcx = a string)
log_str:
  lea rdx, [line]
  mov eax, [line_n]
.char:
  mov r8b, [rcx]
  test r8b, r8b
  jz .out
  mov [rdx + rax], r8b
  inc rcx
  inc eax
  jmp .char
.out:
  mov [line_n], eax
  ret

; log_dec(rcx = a number)
log_dec:
  push rbx
  sub rsp, 32
  lea rbx, [rsp + 31]
  mov byte [rbx], 0
  mov rax, rcx
  mov ecx, 10
.digit:
  xor edx, edx
  div rcx
  add dl, '0'
  dec rbx
  mov [rbx], dl
  test rax, rax
  jnz .digit
  mov rcx, rbx
  call log_str
  add rsp, 32
  pop rbx
  ret

log_hex8:
log_hex32:
log_hex64:
  int3
log_nl:
  mov ecx, 10
log_char:
  lea rdx, [line]
  mov eax, [line_n]
  mov [rdx + rax], cl
  inc dword [line_n]
  ret

log_flush:
  sub rsp, 56
  mov ecx, -11                                    ; STD_OUTPUT_HANDLE
  call GetStdHandle
  mov rcx, rax
  lea rdx, [line]
  mov r8d, [line_n]
  lea r9, [rsp + 48]
  mov qword [rsp + 32], 0
  call WriteFile
  mov dword [line_n], 0
  add rsp, 56
  ret
