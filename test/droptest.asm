;
; droptest.asm - files dropped on a place in IRIX (host/drop.asm, host/xclient.asm) without the
; emulator, as a DLL: what they need of the other modules and of Windows, for test/droptest.py, which
; plays IRIX's X server, its desktop and the person (build.ps1 -Test)
;
;  g_calls is for the test to fill in: its own functions for the link's (host/link.asm), for the
;  drops' folder (host/share.asm's stage_*), for a copy to the Desktop (host/copyui.asm), for a message
;  and for a line of the log.  g_places says where the fields are that it reads and writes.
;
;  The clock is the test's, too (g_now): it stands still but for link_wait and Sleep.  And a thread is
;  a call: drop_files returns when the drop is over.  So nothing here depends on how fast it runs.  The
;  test knows who has the mutex, and gives it.
;  What a function may change, these do (TRASH), and each looks whether the stack is as Windows wants it
;  for a call (STACK: g_crooked).
;
%include "link.inc"
%include "share.inc"

default rel
bits 64

global link_open, link_put, link_get, link_shut, link_close, link_wait, stage_new, stage_add, stage_seen
global copy_files, dlg_tell, dlg_error, log_str, log_nl, g_mounted
global GetTickCount64, Sleep, CreateThread, CloseHandle, VirtualAlloc, VirtualFree
global CreateMutexA, WaitForSingleObject, ReleaseMutex
global g_calls, g_places, g_real, g_now, g_fail, g_blocks, g_nothread, g_nomutex, g_mutexes, g_handles, g_crooked

THINGS        equ 32768                           ; how many sh_t's there are, used in turn
HANDLE        equ 0x7654                          ; a thread's
MUTEX         equ 0x7658

section .data
align 8
g_calls:      times 15 dq 0
g_real:       dq 0, 0                             ; Windows' VirtualAlloc and VirtualFree
g_now:        dq 1000000                          ; ms
g_fail:       dd 0                                ; n: the nth VirtualAlloc from now on fails
g_blocks:     dd 0                                ; blocks of memory that nobody has freed
g_nothread:   dd 0                                ; 1: there is no thread to be had
g_nomutex:    dd 0                                ; 1: there is no mutex to be had
g_mutexes:    dd 0                                ; how many have been made
g_handles:    dd 0                                ; threads whose handle nobody has closed
g_crooked:    dd 0                                ; calls with a stack that isn't on 16 bytes
g_mounted:    dd 1
g_places:     dd tc_t.state, tc_t.err, tc_t.eof, tc_t.news, tc_t_size

section .bss
name:         resb 32
things_n:     resd 1
alignb 8
things:       resb THINGS * sh_t_size

%macro TRASH 0
  mov rcx, 0x5a5a5a5a5a5a5a5a
  mov rdx, rcx
  mov r8, rcx
  mov r9, rcx
  mov r10, rcx
  mov r11, rcx
  movq xmm0, rcx
  movq xmm1, rcx
%endmacro

%macro STACK 0
  test spl, 8                                     ; (the return address is on it)
  jnz %%good
  inc dword [g_crooked]
%%good:
%endmacro
%macro THEIRS 2                                   ; a function of the test's: its name, its place
%1:
  STACK
  jmp [g_calls + (%2)*8]
%endmacro

section .text

THEIRS link_open, 0
THEIRS link_put, 1
THEIRS link_get, 2
THEIRS link_shut, 3
THEIRS link_close, 4
THEIRS link_wait, 5
THEIRS copy_files, 9
THEIRS dlg_tell, 10
THEIRS log_str, 11
log_nl:                                           ; (the end of a line: no text)
  xor ecx, ecx
  jmp log_str

; stage_new: the test gives the number, and writes the name
stage_new:
  STACK
  sub rsp, 40
  lea rcx, [name]
  call [g_calls + 6*8]
  lea rdx, [name]
  add rsp, 40
  ret

; stage_add: the test gives the error, and writes the name into an sh_t
stage_add:
  STACK
  push rbx
  sub rsp, 32
  mov ebx, [things_n]
  inc dword [things_n]
  and ebx, THINGS - 1
  imul ebx, ebx, sh_t_size
  lea rax, [things]
  add rbx, rax
  lea r8, [rbx + sh_t.name]
  call [g_calls + 7*8]
  mov rdx, rbx
  add rsp, 32
  pop rbx
  ret

; stage_seen: the test gives the three numbers in one, 20 bits each
stage_seen:
  STACK
  sub rsp, 40
  call [g_calls + 8*8]
  mov rdx, rax
  mov r8, rax
  shr rdx, 20
  shr r8, 40
  and eax, 0xfffff
  and edx, 0xfffff
  add rsp, 40
  ret

; rax = dlg_error(ecx = an error, rdx = room): "error" and the error as a character
dlg_error:
  STACK
  mov rax, __?utf16le?__("erro")
  mov [rdx], rax
  mov word [rdx + 8], 'r'
  add ecx, 'A'
  mov [rdx + 10], cx
  mov word [rdx + 12], 0
  mov rax, rdx
  ret

; ── Windows ─────────────────────────────────────────────────────────────────────────────────────

GetTickCount64:
  STACK
  TRASH
  mov rax, [g_now]
  ret

Sleep:                                            ; (the test lets the time go by)
  STACK
  jmp [g_calls + 14*8]

CreateThread:                                     ; (it runs, and is over)
  STACK
  xor eax, eax
  cmp dword [g_nothread], 0
  jne .ret
  push rbx
  push rbp
  push rsi
  push rdi
  push r12
  push r13
  push r14
  push r15
  sub rsp, 40
  mov rcx, r9
  mov rbx, 0x5a5a5a5a5a5a5a5a                     ; (a thread has nothing of its maker's)
  mov rbp, rbx
  mov rsi, rbx
  mov rdi, rbx
  mov r12, rbx
  mov r13, rbx
  mov r14, rbx
  mov r15, rbx
  call r8
  inc dword [g_handles]
  add rsp, 40
  pop r15
  pop r14
  pop r13
  pop r12
  pop rdi
  pop rsi
  pop rbp
  pop rbx
  mov eax, HANDLE
.ret:
  ret

CloseHandle:
  STACK
  cmp rcx, HANDLE
  jne .ret
  dec dword [g_handles]
.ret:
  TRASH
  mov eax, 1
  ret

CreateMutexA:                                     ; (nobody's, and without a name)
  STACK
  or rcx, r8
  or ecx, edx
  jnz .ret
  cmp dword [g_nomutex], 0
  jne .ret
  inc dword [g_mutexes]
  mov ecx, MUTEX
.ret:
  mov eax, ecx
  TRASH
  ret

; the test is told what is waited for, and until when: the mutex, or nothing (0), as with no mutex
WaitForSingleObject:
  STACK
  jmp [g_calls + 12*8]

ReleaseMutex:
  STACK
  jmp [g_calls + 13*8]

VirtualAlloc:
  STACK
  cmp dword [g_fail], 0
  je .go
  dec dword [g_fail]
  jnz .go
  xor eax, eax
  ret
.go:
  test rcx, rcx                                   ; (not those that put memory behind addresses)
  jnz .real
  inc dword [g_blocks]
.real:
  jmp [g_real]

VirtualFree:
  STACK
  sub rsp, 40
  call [g_real + 8]
  test eax, eax
  jz .ret
  dec dword [g_blocks]
.ret:
  add rsp, 40
  ret
