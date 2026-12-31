;
; soundtest.asm - the way of the Audio/Serial Option's sound to Windows (host/sound.asm) without Windows,
; as a DLL, for test/soundtest.py, which plays Windows with its outputs, the time, and the board
; (build.ps1 -Test)
;
;  The module is a part of this file, so that the test can look at what is only its own.  Windows' functions
;  are the test's (theirs.inc), and so are the methods of Windows' objects: the test puts them in g_com, and
;  their addresses in g_thunks into its objects' tables; on the way each looks whether the stack is as
;  Windows wants it for a call.
;
%include "theirs.inc"

default rel
bits 64

global g_com, g_thunks, call_mx, gain
global runouts, slower, margin, target, level, r_put, r_get, d_rate, d_period, d_excl, d_form, started

COMS          equ 160

section .bss
alignb 8
g_com:        resq COMS
section .data                                     ; (not .rdata: the names stand there, theirs.inc)
align 8, db 0
g_thunks:
%assign i 0
%rep COMS
  dq com_%+i
  %assign i i+1
%endrep

section .text
%assign i 0
%rep COMS
com_%+i:
  STACK
  jmp [g_com + i*8]
  %assign i i+1
%endrep

; u32 call_mx(void *f rcx, a rdx, b r8, u32 MXCSR r9d): f(a, b) by a caller with that MXCSR: what it finds
; in it after the call
call_mx:
  sub rsp, 56
  stmxcsr [rsp + 32]
  mov [rsp + 36], r9d
  mov rax, rcx
  mov rcx, rdx
  mov rdx, r8
  ldmxcsr [rsp + 36]
  call rax
  stmxcsr [rsp + 36]
  mov eax, [rsp + 36]
  ldmxcsr [rsp + 32]
  add rsp, 56
  ret

; void gain(float *rcx): snd_gain's two
gain:
  movss xmm0, [rcx]
  movss xmm1, [rcx + 4]
  jmp snd_gain

THEIRS LoadLibraryExA, GetProcAddress, CreateThread, CreateEventA, SetEvent, WaitForSingleObject
THEIRS CloseHandle, WriteFile, SetFilePointer, QueryPerformanceCounter, QueryPerformanceFrequency
THEIRS log_str, log_dec, log_hex32, log_nl, log_flush
THEIRS CoInitializeEx, CoTaskMemFree, RtwqStartup, RtwqLockSharedWorkQueue, RtwqCreateAsyncResult
THEIRS RtwqPutWaitingWorkItem, RtwqUnlockWorkQueue, RtwqShutdown
STACKED CreateFileA, CoCreateInstance
THEIRS_END

%include "sound.asm"
