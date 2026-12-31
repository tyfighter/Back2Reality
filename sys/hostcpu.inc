;
; hostcpu.inc - code for more than one kind of host CPU (docs/host-cpu.md)
;
; The emulator needs an x86-64-v3 CPU: AVX2, BMI1 and BMI2, FMA, F16C, LZCNT and MOVBE (Intel since Haswell,
; 2013, AMD since Zen, 2017).  Where the 512-bit AVX-512 (x86-64-v4: F, CD, BW, DQ and VL) is worth having,
; the code for it stands beside code that does the same without:
;
;     V4                            ; from here on AVX-512
;       vmovdqu64 zmm0, [rsi]
;       vmovdqu64 [rdi], zmm0
;     V4_ELSE                       ; the same for a CPU without it
;       vmovdqu ymm0, [rsi]
;       vmovdqu ymm1, [rsi + 32]
;       vmovdqu [rdi], ymm0
;       vmovdqu [rdi + 32], ymm1
;     V4_END                        ; both go on here
;
; The first runs unless cpu_init (hostcpu.asm), which each program calls first thing, says otherwise: at V4
; stands a five-byte no-operation, which cpu_init makes a jump to the second one.  So there is nothing to
; test at run time, and nothing to pay on a CPU with AVX-512.  Registers and flags that count behind
; V4_END are the same for both; a jump out of either is allowed, one into it isn't (cpu_init overwrites what
; it switches off with breakpoints, so that no way into it stays unseen).
;   In code that is copied (the JITs' templates) V4 can't be: there are two templates, the one for AVX-512
; between V4_ONLY and V4_ONLY_END, and the choice between them has the V4.
;   The assembler sees to it that nothing else needs AVX-512: every module is assembled with
; --before "cpu noevex" (build.ps1), which makes an instruction with an EVEX encoding an error outside V4.
; (The mask registers' own instructions, kmovd and the like, have a VEX encoding and are not caught.)
;   The second one's section isn't one of code for the assembler: NASM 3.02 stops with an access violation, with -g, when a
; source file has lines in one section of code and none in another.  cpu_init makes it executable.
;
%ifndef HOSTCPU_INC
%define HOSTCPU_INC

cpu noevex

CPU_V3       equ 3              ; cpu_tier: AVX2, ...
CPU_V4       equ 4              ; ... and AVX-512

%macro V4 0.nolist
  %push v4
%$site:
  db 0x0f, 0x1f, 0x44, 0x00, 0x00                 ; (cpu_init: jmp near %$v3)
  cpu evex
%endmacro

%macro V4_ELSE 0.nolist
%$end:
  cpu noevex
  [section .v3text$m rdata align=16]              ; (out of the way)
%$v3:
%endmacro

%macro V4_END 0.nolist
  jmp near %$end
  [section .cpufx$m rdata align=4]                ; (hostcpu.asm has the first and the last of them)
  dd %$site wrt ..imagebase, %$v3 wrt ..imagebase, %$end wrt ..imagebase
  __?SECT?__
  %pop
%endmacro

%macro V4_ONLY 0
  cpu evex
%endmacro
%macro V4_ONLY_END 0
  cpu noevex
%endmacro

; V3_LANES address, mask: AVX-512's masked store of a word's bytes, without it: those bytes of eax that the
; low bits of mask, a register, name go to [address] (an expression) and the three behind it, and no others are
; written, as another CPU's thread may store to them at the same time.  Clobbers eax.
%macro V3_LANES 2.nolist
  test %2, 1
  jz %%1
  mov [%1], al
%%1:
  test %2, 2
  jz %%2
  mov [%1 + 1], ah
%%2:
  shr eax, 16
  test %2, 4
  jz %%3
  mov [%1 + 2], al
%%3:
  test %2, 8
  jz %%4
  mov [%1 + 3], ah
%%4:
%endmacro

%endif ; HOSTCPU_INC
