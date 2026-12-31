;
; ptrs.inc - ADDRS: tables of the program's own addresses, which take four bytes each in the file
;
; `name: ADDRS item, ...`: a table of qwords, each the address of a label, or 0.  `NUMS n, ...`:
; numbers in such a table (-2^30 to 2^30 - 1).  What the file has is a dword each, in the read-only
; section .rdata$p2: how far the label is from the program's start, or the number (bit 31 set).  The
; qwords are in .bss$p2, where `name` is: the linker puts both in the same order together, and
; ptrs_start (sys/ptrs.asm), which a program calls before anything else, fills all of them in one
; loop.  (A `dq label` takes eight bytes and two more for its relocation, of which the program has
; none so far: test/memtest.py looks.)  Such a table is one piece
; as long as only ADDRS and NUMS lines follow each other; `name: ADDRS` alone is its beginning, or
; its end.  Behind a table the section is the one of the last `section NAME`: where the table stands
; behind `[section NAME]`, say that again before other data.
;
%ifndef PTRS_INC
%define PTRS_INC 1

%macro ADDRS 0-*
  [section .rdata$p2 rdata align=4]
  %rep %0
    %ifnum %1
      dd %1                                       ; (0)
    %else
      dd %1 wrt ..imagebase
    %endif
    %rotate 1
  %endrep
  [section .bss$p2 bss align=8]
  %ifnempty %00
    %00:
  %endif
  resq %0
  __?SECT?__
%endmacro
%macro NUMS 1-*
  [section .rdata$p2 rdata align=4]
  %rep %0
    dd (%1) & 0x7fffffff | 0x80000000
    %rotate 1
  %endrep
  [section .bss$p2 bss align=8]
  resq %0
  __?SECT?__
%endmacro
; FITS label, bytes: the last line of a macro that makes one entry (its first: `%%e: ADDRS`): the
; entry must be as large as the structure that the code reads it with
%macro FITS 2
%%end: ADDRS
  times -(((%%end - %1) != (%2)) & 1) db 0
%endmacro

%endif
