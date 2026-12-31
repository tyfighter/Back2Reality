;
; x86.inc - x86-64 idioms as macros, for every module (sys/sys.inc, gfx/gfx.inc and ui/ui.inc
; include it)
;

%ifndef X86_INC
%define X86_INC 1

; FIELD dst, src, shift, mask: dst = src >> shift & mask, a field taken out of a word, as the three
; instructions it stands for (mov, shr, and: the same bytes, one source line).  dst is a register,
; spelt the same for the three; src a register or memory; shift an immediate or cl.  (r4k/r4kjit.asm
; has a FIELD of its own, a template's patched field, and includes neither.)
;
; A code macro in an include file is .nolist, which gives its expansion the line that invokes it in
; the debug information.  NASM's CodeView line table keeps a block of lines a source file, so a
; line of the include file would also cover the code after the expansion, up to that file's next
; line, and a debugger or profiler would give that code the macro's line.
%macro FIELD 4.nolist
  mov %1, %2
  shr %1, %3
  and %1, %4
%endmacro

; RVA a[, b ...]: addresses in a table, four bytes each: how far they are from the program's start
; (__ImageBase).  As a qword each would take ten, its base relocation included.  AT_RVA r64,
; scratch: one of them, zero-extended in r64, made the address.  The program is far below 2 MiB, so
; a table may use the bits from 21 on for something else (gfx/hle.asm HND).
%macro RVA 1-*
  %rep %0
    dd %1 wrt ..imagebase
    %rotate 1
  %endrep
%endmacro
%macro AT_RVA 2.nolist
  lea %2, [__ImageBase]
  add %1, %2
%endmacro
extern __ImageBase                                ; (link.exe's)

; JUMP r64, scratch, table: to the r64th address of a jump table, which JUMPS a, b ... makes: 16-bit
; distances from the table's start, so it stands in .text, near the code it leads to
%macro JUMP 3.nolist
  lea %2, [%3]
  movsx %1, word [%2 + %1*2]
  add %1, %2
  jmp %1
  %xdefine jump_base %3
%endmacro
%macro JUMPS 1-*
  %rep %0
    dw %1 - jump_base
    %rotate 1
  %endrep
%endmacro

%endif
