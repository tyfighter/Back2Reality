;
; frag.inc - fragments: the pieces of machine code that the translators of the CP's and the GEs'
; microcode put their translations together from (gfx/cp.asm, gfx/i860jit.asm)
;
;  A fragment is the code from FRAG name to FEND name, in a section of its module's own: it is
;  copied, never run where it is.  EMIT name copies it to the end of the pipe's translated code, and
;  the values that PATCH put down for its placeholders, dwords 0x717171nn, go into the copy
;  (frag_put, gfx/i860jit.asm).  The fragments stand one behind the other in the order of their
;  numbers, name_n, and FRAGS_END's table behind the last has where each begins.  So a table that
;  picks a fragment needs none of their addresses, and fragments of one kind that stand in a row
;  need no table.
;
;  Each module has an `emit` of its own: rsi = its table, rdx = its arena_ptr and patch[], frag_put.
;

%assign frag_count 0
%macro FRAG 1
  %define FRAG_%[frag_count] %1
  %assign %1_n frag_count
  %assign frag_count frag_count + 1
%1:
%endmacro
%macro FEND 1
%endmacro

; FRAGS_END name: the table, each fragment's distance to it, and the last one's end
%macro FRAGS_END 1
%%end:
  align 2, db 0xcc
%1:
  %assign %%i 0
  %rep frag_count
    dw %1 - FRAG_%[%%i]
    %assign %%i %%i + 1
  %endrep
  dw %1 - %%end
%endmacro

%macro EMIT 1
  %if %1_n < 128
  push %1_n
  pop rax
  %else
  mov eax, %1_n
  %endif
  call emit
%endmacro
%macro PATCH 2                                    ; placeholder, value (register or immediate)
  mov dword [patch + ((%1) - 0x71717101) * 4], %2
%endmacro
