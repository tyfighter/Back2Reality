;
; wtext.inc - WSTR: the texts that Windows wants in UTF-16, which the program's file has in UTF-8
;
; WSTR name, "text"[, number or "text" ...]: `name` is the text in UTF-16, NUL-terminated.  Its
; bytes are in the read-only section .rdata$w2 and room for its letters is in .bss$w2; the linker
; puts both in the same order together, and wtext_start (sys/wtext.asm), which a program calls first
; of all, has Windows make the letters of all of them at once.  (Nearly all are ASCII: in UTF-16 the
; file would have them twice as long.)  In a test library wtext_start is the entry point
; (build.ps1).
;
%ifndef WTEXT_INC
%define WTEXT_INC 1

%macro WSTR 2-*
  [section .wunits info]                          ; how many letters: stays in the object file
  %%from:
  %rep %0 - 1
    %rotate 1
    %ifstr %1
      dw __?utf16le?__(%1), 0
    %else
      dw %1, 0
    %endif
  %endrep
  %%upto:
  %rotate 1
  [section .rdata$w2 rdata align=1]
  %rep %0 - 1
    %rotate 1
    db %1
  %endrep
  db 0
  %rotate 1
  [section .bss$w2 bss align=2]
  %1: resw (%%upto - %%from) / 2 - (%0 - 1) + 1
  __?SECT?__
%endmacro

%endif
