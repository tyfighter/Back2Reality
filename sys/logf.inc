;
; logf.inc - LOG: a piece of the log in one call
;
;   LOG "cpu ", DEC ebx, ": pc ", HEX32 dword [rdi + r4k_t.pc], NL
;
; Texts (or numbers: a character's code) and, between them, values: DEC, HEX8, HEX32, HEX64, CHAR
; and STR (a NUL-terminated text's address), each of a register or of memory, whose size stands in
; front of it; TEXT is a text of the program's own, by its name.  NL ends a line, FLUSH has the log
; written.  A row of bytes in .rdata says what to print, and of a value where it is; log_f
; (sys/logf.asm) goes through it.  All registers stay as they are, the flags don't.
;
%ifndef LOGF_INC
%define LOGF_INC 1

extern log_f                                      ; (sys/logf.asm)

LF_DEC   equ 1                                    ; a value: what it is, then a byte of where it is,
LF_HEX8  equ 2                                    ;   behind that for memory how far from its register it
LF_HEX32 equ 3                                    ;   is (a word), or its place in the program (a dword)
LF_HEX64 equ 4
LF_STR   equ 5
LF_CHAR  equ 6
LF_NL    equ 7
LF_FLUSH equ 8
LF_TEXT  equ 9                                    ; a text of the program's: its place (a dword)
LF_AT    equ 0x40                                 ; where: in memory, from the register in bits 3:0 on
LF_RVA   equ 0x80                                 ;   (with LF_RVA too: a dword says how far); in the
                                                  ;   program's own memory; else in the register.
                                                  ;   Bits 5:4: 1, 2, 4 or 8 bytes of it
%macro LF_REGS 1-*
  %assign LF_N 0
  %rep %0 / 2
    %assign LF_IS_%1 LF_N | 0x30
    %assign LF_IS_%2 LF_N | 0x20
    %assign LF_N LF_N + 1
    %rotate 2
  %endrep
%endmacro
LF_REGS rax, eax, rcx, ecx, rdx, edx, rbx, ebx, rsp, esp, rbp, ebp, rsi, esi, rdi, edi, \
        r8, r8d, r9, r9d, r10, r10d, r11, r11d, r12, r12d, r13, r13d, r14, r14d, r15, r15d

%macro LOG 1-*
  [section .rdata$l rdata align=1]
  %%what:
  %rep %0
    %ifstr %1
      db %1
    %elifnum %1
      db %1
    %else
      LF_%1
    %endif
    %rotate 1
  %endrep
  db 0
  __?SECT?__
  push strict dword %%what wrt ..imagebase
  call log_f
%endmacro
%macro LF_NL 0
  db LF_NL
%endmacro
%macro LF_FLUSH 0
  db LF_FLUSH
%endmacro
%macro LF_DEC 1
  db LF_DEC
  LF_VALUE %1
%endmacro
%macro LF_HEX8 1
  db LF_HEX8
  LF_VALUE %1
%endmacro
%macro LF_HEX32 1
  db LF_HEX32
  LF_VALUE %1
%endmacro
%macro LF_HEX64 1
  db LF_HEX64
  LF_VALUE %1
%endmacro
%macro LF_STR 1
  db LF_STR
  LF_VALUE %1
%endmacro
%macro LF_CHAR 1
  db LF_CHAR
  LF_VALUE %1
%endmacro

%macro LF_VALUE 1
  %iftoken %1
    db LF_IS_%1                                   ; a register,
  %else
    LF_IN_%1                                      ; or byte, word, dword, qword [...]
  %endif
%endmacro
%macro LF_IN_byte 1
  LF_MEMORY 0, %1
%endmacro
%macro LF_IN_word 1
  LF_MEMORY 0x10, %1
%endmacro
%macro LF_IN_dword 1
  LF_MEMORY 0x20, %1
%endmacro
%macro LF_IN_qword 1
  LF_MEMORY 0x30, %1
%endmacro
%macro LF_TEXT 1
  db LF_TEXT
  dd %1 wrt ..imagebase
%endmacro
%macro LF_MEMORY 2                                ; its size, the brackets and what is in them
  %defstr LF_S %2
  %substr LF_S LF_S 2, -2
  %substr LF_C LF_S 1
  %assign LF_FAR 0
  %if LF_C == '('                                 ; (gfx/pipe.inc's names: (rbp + ...), how far is
    %assign LF_FAR LF_RVA                         ;   the linker's to say)
    %strlen LF_N LF_S
    %assign LF_I 0
    %rep LF_N                                     ;   without these brackets
      %assign LF_I LF_I + 1
      %substr LF_C LF_S LF_I
      %if LF_C == ')'
        %exitrep
      %endif
    %endrep
    %substr LF_C LF_S LF_I + 1, -1
    %substr LF_S LF_S 2, LF_I - 2
    %strcat LF_S LF_S, LF_C
  %endif
  %strlen LF_N LF_S
  %assign LF_I 0                                  ; does a register's name begin it?
  %rep LF_N
    %assign LF_I LF_I + 1
    %substr LF_C LF_S LF_I
    %if (LF_C < 'a' || LF_C > 'z') && (LF_C < '0' || LF_C > '9')
      %assign LF_I LF_I - 1
      %exitrep
    %endif
  %endrep
  %substr LF_R LF_S 1, LF_I
  %deftok LF_R LF_R
  %deftok LF_T LF_S
  LF_HOOK %1, LF_R, LF_T
%endmacro
%define LF_HOOK LF_PLACE                          ; (ui/steps.inc puts its own there)
%macro LF_PLACE 3
  %ifdef LF_IS_%2
    db (%1) | LF_AT | LF_FAR | (LF_IS_%2 & 15)
    %define %2 0
    %if LF_FAR
      dd %3
    %else
      dw %3
      times -((%3) < 0 || (%3) > 0xffff) db 0     ; (an error here: it is too far away)
    %endif
    %undef %2
  %else
    db (%1) | LF_RVA
    dd %3 wrt ..imagebase
  %endif
%endmacro

%endif
