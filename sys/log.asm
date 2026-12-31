;
; log.asm - the diagnostic log (stderr) and the host side of the guest console (stdout)
;
; ════════════════════════════════════════════════════════════════════════════════════════════════
;  Two independent buffered byte streams:
;
;    log_*   human-readable diagnostics: unknown accesses, traces, the final report.  stderr, so
;            it can be redirected separately from what the guest prints.
;    con_*   the bytes the guest transmits on the console line (DUART1 channel A).  stdout.
;
;  Both buffers are flushed when they fill, and by the host loop every IO_CYCLES (256,000) of CPU 0 (host/b2r.asm), so
;  the two streams interleave sensibly on a terminal without a system call per character.
;  Handles are fetched lazily on first use.  All routines preserve every register the Win64 ABI
;  says is callee-saved; log_* preserve rcx's argument only as documented (they don't).
;
;  Other threads may log too: each RealityEngine pipe's (b2r -H, gfx/pipe.asm,
;  docs/re-threads.md), which puts its id in its place in g_log_tid.  Its characters go to a buffer
;  of their own, written out whole at each newline (or when it fills, or at its log_flush), so its
;  lines never mix with the main thread's.  The thread is told apart by the TEB's
;  ClientId.UniqueThread (gs:0x48).  Only the log: the console is the CPUs' alone.
; ════════════════════════════════════════════════════════════════════════════════════════════════
;

%include "cold.inc"                               ; (sys/: shorter instructions)
default rel
bits 64

extern GetStdHandle
extern WriteFile

global log_char, log_str, log_hex32, log_hex8, log_hex64, log_dec, log_nl, log_flush
global con_putc, con_flush, g_con_tap, g_log_tid, g_log_to

BUF_SIZE equ 65536
TLOG_SIZE equ 4096                                ; another thread's buffer: a line at a time
LOG_THREADS equ 3                                 ; the other threads: a pipe's each (gfx/pipe.inc
                                                  ; PIPES_MAX; gfx/pipe.asm checks it)

section .bss
alignb 64
log_buf:    resb BUF_SIZE
con_buf:    resb BUF_SIZE
tlog_buf:   resb TLOG_SIZE * LOG_THREADS
tlog_len:   resq LOG_THREADS
g_log_tid:  resd LOG_THREADS                      ; the other threads' ids (0: none)
log_len:    resq 1
con_len:    resq 1
g_log_to:   resq 1                                ; the standard error, once it has been used: where the log goes
con_handle: resq 1
g_con_tap:  resq 1                                ; who else is given what the console says, a function
                                                  ; (rcx = the bytes, rdx = how many), or 0

section .text

; flush(rcx = &handle, edx = std handle id, r8 = buffer, r9 = &len)
flush:
  push rbx
  push rsi
  push rdi
  push r12
  sub rsp, 56
  mov rbx, rcx
  mov r12, r9
  mov rsi, r8
  mov rdi, [r9]
  test rdi, rdi
  jz .done
  mov rax, [rbx]
  test rax, rax
  jnz .have
  mov ecx, edx
  call GetStdHandle
  mov [rbx], rax
.have:
  mov rcx, rax
  mov rdx, rsi
  mov r8d, edi
  lea r9, [rsp + 40]
  mov qword [rsp + 32], 0
  call WriteFile
  and qword [r12], 0
.done:
  BACK 56, rbx, rsi, rdi, r12

; OTHER_THREAD label: to the label when this thread is one of g_log_tid's, r10 = which.  Clobbers
; rax
%macro OTHER_THREAD 1
  mov eax, [gs:0x48]
%assign i 0
%rep LOG_THREADS
  mov r10d, i
  cmp eax, [g_log_tid + i * 4]
  je %1
%assign i i + 1
%endrep
%endmacro

; log_flush(): this thread's buffer
log_flush:
  sub rsp, 40
  OTHER_THREAD .other
  lea rcx, [g_log_to]
  mov edx, -12                                    ; STD_ERROR_HANDLE
  lea r8, [log_buf]
  lea r9, [log_len]
  call flush
  add rsp, 40
  ret
.other:
  lea rcx, [g_log_to]
  mov edx, -12
  lea r8, [tlog_buf]
  imul eax, r10d, TLOG_SIZE
  add r8, rax
  lea r9, [tlog_len]
  lea r9, [r9 + r10*8]
  call flush
  add rsp, 40
  ret

; con_flush()
con_flush:
  sub rsp, 40
  mov rax, [g_con_tap]
  test rax, rax
  jz .out
  lea rcx, [con_buf]
  mov rdx, [con_len]
  call rax
.out:
  lea rcx, [con_handle]
  mov edx, -11                                    ; STD_OUTPUT_HANDLE
  lea r8, [con_buf]
  lea r9, [con_len]
  call flush
  add rsp, 40
  ret

; log_char(cl)
log_char:
  OTHER_THREAD .other
  mov rax, [log_len]
  lea rdx, [log_buf]
  mov [rdx + rax], cl
  inc rax
  mov [log_len], rax
  cmp rax, BUF_SIZE - 256
  jae log_flush
  ret
.other:                                           ; another thread's: out at each newline
  lea r9, [tlog_len]
  imul eax, r10d, TLOG_SIZE
  lea rdx, [tlog_buf]
  add rdx, rax
  mov rax, [r9 + r10*8]
  mov [rdx + rax], cl
  inc rax
  mov [r9 + r10*8], rax
  cmp cl, 10
  je log_flush
  cmp rax, TLOG_SIZE - 16
  jae log_flush
  ret

; con_putc(cl)
con_putc:
  mov rax, [con_len]
  lea rdx, [con_buf]
  mov [rdx + rax], cl
  inc rax
  mov [con_len], rax
  cmp rax, BUF_SIZE - 256
  jae con_flush
  ret

; log_nl(): "\r\n"
log_nl:
  sub rsp, 40
  mov ecx, 13
  call log_char
  mov ecx, 10
  call log_char
  add rsp, 40
  ret

; log_str(rcx = zero terminated string)
log_str:
  push rbx
  sub rsp, 32
  mov rbx, rcx
.loop:
  movzx ecx, byte [rbx]
  test ecx, ecx
  jz .done
  call log_char
  inc rbx
  jmp .loop
.done:
  BACK 32, rbx

; log_hexn(rcx = value, edx = digits): the low `digits` hex digits of rcx
log_hexn:
  push rbx
  push rsi
  sub rsp, 40
  mov rbx, rcx
  mov esi, edx
  lea ecx, [rsi*4]
  neg ecx
  add ecx, 64
  shl rbx, cl                                     ; the wanted digits to the top
.loop:
  rol rbx, 4
  mov ecx, ebx
  and ecx, 15
  add ecx, '0'
  cmp ecx, '9'
  jbe .digit
  add ecx, 'a' - '9' - 1
.digit:
  call log_char
  dec esi
  jnz .loop
  BACK 40, rbx, rsi

; log_hex32(ecx)
log_hex32:
  mov ecx, ecx
  mov edx, 8
  jmp log_hexn

; log_hex8(cl)
log_hex8:
  movzx ecx, cl
  mov edx, 2
  jmp log_hexn

; log_hex64(rcx)
log_hex64:
  mov edx, 16
  jmp log_hexn

; log_dec(rcx = u64)
log_dec:
  push rbx
  sub rsp, 64
  mov rax, rcx
  lea rbx, [rsp + 63]
  mov byte [rbx], 0
  mov ecx, 10
.loop:
  xor edx, edx
  div rcx
  add dl, '0'
  dec rbx
  mov [rbx], dl
  test rax, rax
  jnz .loop
  mov rcx, rbx
  call log_str
  BACK 64, rbx
