;
; nvram.asm - a new machine's NVRAM, as it would come from the factory
;
; ════════════════════════════════════════════════════════════════════════════════════════════════
;  An empty NVRAM does: each PROM fills it in at its first start.  But the Onyx's PROM then chooses the
;  serial line for its console, so the machine's screen would stay black, and it and the Crimson's stop
;  in their menu at every start.  So a Crimson or an Onyx that has no NVRAM yet is given one here, right
;  before it starts: with the PROM's own values, but that IRIX starts by itself, and on the Onyx with
;  the screen for the console.  The POWER Series' PROM does both by itself.
;
;  An NVRAM that is there is never touched.
;
;  The places are SGI's (CONFIRMED: the Onyx's in EVEREST/nvram.h, the Crimson's in clover2.h).  The
;  values are what the PROMs write into an empty NVRAM (CONFIRMED: `printenv` of both, and their files
;  compared, 2026-12-28).  The Onyx's record of its boards stays invalid: its PROM writes it at the first
;  start without a word (docs/ip19.md, "The PROM's record of the boards").
; ════════════════════════════════════════════════════════════════════════════════════════════════
;

%include "app.inc"

global nvram_new, nvram_there

ONYX_BYTES    equ 4096
ONYX_CONSOLE  equ 2                               ; 'g': the screen, 'd': the serial line
ONYX_RESTART  equ 0x31b                           ; IRIX's word to the PROM: changes without the checksum
ONYX_SUM      equ 0x368
ONYX_SUMMED   equ 0xfda                           ; (the bytes from there on aren't in the checksum)
CRIM_BYTES    equ 2048
CRIM_CONSOLE  equ 77
CRIM_SUM      equ 2046                            ; (of all bytes before it)

section .rdata

; NV place, bytes: what is there
%macro NV 2+
  dw %1
  db %%end - %%bytes
%%bytes:
  db %2
%%end:
%endmacro

onyx:
  NV 1, 10                                        ; the layout's revision
  NV ONYX_CONSOLE, "g"
  NV 4, "dksc(0,1,8)"                             ; SystemPartition
  NV 52, "sash"                                   ; OSLoader
  NV 70, "unix"                                   ; OSLoadFilename
  NV 116, "9600"                                  ; dbaud
  NV 121, "multi(0)serial(0)"                     ; dbgtty
  NV 141, "0"                                     ; diskless
  NV 142, "PST8PDT"                               ; TimeZone (IRIX goes by its own file)
  NV 150, "dksc(0,1,0)"                           ; OSLoadPartition
  NV 198, "Y"                                     ; AutoLoad (the PROM's own: "N")
  NV 199, "dks0d1s0"                              ; root
  NV 221, 192, 0, 2, 1                            ; netaddr
  NV 273, "y"                                     ; sgilogo
  NV 275, "0"                                     ; nonstop
  NV 790, "19200"                                 ; rbaud
  dw -1

crimson:
  NV 0, "192.0.2.1"                               ; netaddr
  NV 16, "9600"                                   ; dbaud
  NV 21, "9600"                                   ; rbaud
  NV 26, "dksc(0,1,8)sash"                        ; bootfile
  NV 76, "c"                                      ; bootmode (the PROM's own: "m", its menu)
  NV CRIM_CONSOLE, "g"
  NV 80, "dks0d1s0"                               ; root
  NV 100, "df"                                    ; keybd
  NV 110, "60"                                    ; monitor
  NV 114, "y0"                                    ; sync on green, diskless
  NV 2045, "V"                                    ; the state: valid
  dw -1

WSTR w_nvram, "nvram.bin"

section .bss

align 8
bytes:  resb ONYX_BYTES
path:   resw PATHS

section .text

; where(rcx = mach_t): its NVRAM's file, in path
FN where, 32
  mov rdx, rcx
  lea r8, [rcx + set_t.nvram]
  cmp word [r8], 0
  jne .named
  lea r8, [w_nvram]
.named:
  lea rcx, [path]
  add rdx, mach_t.folder
  call path_whole
FNEND

; nvram_there(rcx = mach_t) -> eax = 1: it has one, so its PROM knows its boards
FN nvram_there, 32
  call where
  lea rcx, [path]
  call file_there
FNEND

; nvram_new(rcx = mach_t): its NVRAM's file, if there is none
FN nvram_new, 32 + 48, rbx, rsi, rdi
  mov rbx, rcx
  cmp dword [rbx + set_t.model], MODEL_CRIMSON
  jb .out
  lea rdi, [bytes]
  xor eax, eax
  mov ecx, ONYX_BYTES / 8
  rep stosq
  lea r8, [bytes]
  lea rsi, [crimson]
  cmp dword [rbx + set_t.model], MODEL_CRIMSON
  je .fill
  lea rsi, [onyx]
.fill:
  movzx eax, word [rsi]
  cmp eax, 0xffff
  je .filled
  movzx ecx, byte [rsi + 2]
  add rsi, 3
  lea rdi, [r8 + rax]
  rep movsb
  jmp .fill
.filled:
  ; without a screen: the serial line.  And its checksum: from 0xa5 on, each byte's XOR, then a turn left
  mov r9d, ONYX_SUMMED
  mov r10d, ONYX_SUM
  mov r11d, ONYX_RESTART
  mov ecx, ONYX_CONSOLE
  mov esi, ONYX_BYTES
  cmp dword [rbx + set_t.model], MODEL_CRIMSON
  jne .console
  mov r9d, CRIM_SUM
  mov r10d, r9d
  mov r11d, r9d
  mov ecx, CRIM_CONSOLE
  mov esi, CRIM_BYTES
.console:
  cmp dword [rbx + set_t.bare], 0
  je .sums
  mov byte [r8 + rcx], 'd'
.sums:
  mov al, 0xa5
  xor ecx, ecx
.sum:
  cmp ecx, r10d
  je .turn
  cmp ecx, r11d
  je .turn
  xor al, [r8 + rcx]
.turn:
  rol al, 1
  inc ecx
  cmp ecx, r9d
  jb .sum
  mov [r8 + r10], al
  ; its file, only if there is none
  mov rcx, rbx
  call where
  lea rcx, [path]
  mov edx, 0x40000000                             ; GENERIC_WRITE
  xor r8d, r8d
  xor r9d, r9d
  mov dword [rsp + 32], 1                         ; CREATE_NEW
  mov dword [rsp + 40], 0x80                      ; FILE_ATTRIBUTE_NORMAL
  mov qword [rsp + 48], 0
  call CreateFileW
  cmp rax, -1
  je .out
  mov rbx, rax
  mov rcx, rax
  lea rdx, [bytes]
  mov r8d, esi
  lea r9, [rsp + 56]
  mov qword [rsp + 32], 0
  call WriteFile
  mov rcx, rbx
  call CloseHandle
.out:
FNEND
