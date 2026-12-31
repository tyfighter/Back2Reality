;
; theirs.inc - functions that a test in Python plays for a module of B2R's: Windows', and other
; modules' (test/dragouttest.asm, test/screentest.asm, test/soundtest.asm, test/serialtest.asm)
;
;  THEIRS name, ...      calls the test's own function of that name, out of g_calls, which the test fills
;                        in by g_names: the names in that order, each with its 0, and one 0 more
;                        (THEIRS_END)
;  STACKED name, ...     the same for one with arguments on the stack
;
;  What a function may change, THEIRS do (TRASH).  And each looks whether the stack is as Windows wants it
;  for a call (STACK): g_crooked counts those that had it otherwise.
;
%ifndef THEIRS_INC
%define THEIRS_INC 1

global g_calls, g_names, g_crooked

THEIRS_MAX    equ 80

section .data
align 4, db 0
g_crooked:    dd 0                                ; calls with a stack that isn't on 16 bytes
section .bss
alignb 8
g_calls:      resq THEIRS_MAX
section .rdata
g_names:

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
  lock inc dword [g_crooked]
%%good:
%endmacro

%assign THEIRS_AT 0
%macro THEIRS_NAME 1
%defstr %%name %1
global %1
section .rdata
  db %%name, 0
section .text
%endmacro
%macro THEIRS 1-*
%rep %0
THEIRS_NAME %1
%1:
  STACK
  sub rsp, 40
  call [g_calls + THEIRS_AT*8]
  add rsp, 40
  TRASH
  ret
%assign THEIRS_AT THEIRS_AT + 1
%rotate 1
%endrep
%endmacro
%macro STACKED 1-*
%rep %0
THEIRS_NAME %1
%1:
  STACK
  jmp [g_calls + THEIRS_AT*8]
%assign THEIRS_AT THEIRS_AT + 1
%rotate 1
%endrep
%endmacro

%macro THEIRS_END 0
%if THEIRS_AT > THEIRS_MAX
%error "g_calls is too short"
%endif
section .rdata
  db 0
section .text
%endmacro

%endif
