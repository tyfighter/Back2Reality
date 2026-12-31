;
; copytest.asm - host/copy.asm without the emulator, as a DLL: what it needs of the other modules, for
; test/copytest.py, which plays IRIX and the person (build.ps1 -Test)
;
;  g_calls is for the test to fill in: its own functions for the link's (host/link.asm, which has its
;  own test, linktest), for a message (host/dialog.asm's dlg_tell) and for a line of the log.
;  g_places says where the fields are that it reads and writes.
;
%include "link.inc"
%include "copy.inc"

default rel
bits 64

global link_open, link_put, link_get, link_shut, link_close, link_wait, dlg_tell, log_str
global dlg_error, log_nl, ole_start, g_ole_create, rtc_behind
global g_calls, g_places, g_rtc_date, g_rtc_years

section .data
align 8
g_calls:      times 8 dq 0
g_rtc_date:   dq 0
g_ole_create: dq 0
g_rtc_years:  dd 0
g_places:     dd tc_t.state, tc_t.err, tc_t.eof, tc_t.news, tc_t_size
              dd cj_t.hwnd, cj_t.win, cj_t.names, cj_t.globs, cj_t.kind, cj_t.flags, cj_t.user, cj_t.dir

section .text

link_open:  jmp [g_calls + 0*8]
link_put:   jmp [g_calls + 1*8]
link_get:   jmp [g_calls + 2*8]
link_shut:  jmp [g_calls + 3*8]
link_close: jmp [g_calls + 4*8]
link_wait:  jmp [g_calls + 5*8]
dlg_tell:   jmp [g_calls + 6*8]
log_str:    jmp [g_calls + 7*8]

log_nl:
  ret

; rax = rtc_behind(): the guest's date, and edx = the years it is behind (sys/ds1216.asm)
rtc_behind:
  mov rax, [g_rtc_date]
  mov edx, [g_rtc_years]
  ret

; eax = ole_start(): no progress window here
ole_start:
  xor eax, eax
  ret

; rax = dlg_error(ecx = an error, rdx = room): "error N"
dlg_error:
  mov r8, rdx
  mov rax, __?utf16le?__("erro")
  mov [r8], rax
  mov dword [r8 + 8], __?utf16le?__("r ")
  lea r9, [r8 + 12 + 10*2]                        ; (ten digits at most, then to the front)
  mov word [r9], 0
  mov eax, ecx
  mov r10d, 10
.digit:
  xor edx, edx
  div r10d
  add edx, '0'
  sub r9, 2
  mov [r9], dx
  test eax, eax
  jnz .digit
  lea rcx, [r8 + 12]
.front:
  mov ax, [r9]
  mov [rcx], ax
  add r9, 2
  add rcx, 2
  test ax, ax
  jnz .front
  mov rax, r8
  ret
