;
; short.inc - an instruction's shorter form, where another does the same in fewer bytes
;
; ═════════════════════════════════════════════════════════════════════════════════════════════════
;  The source says what is meant, `test eax, 4`, and this file picks the form.  Every module can
;  include it: a `test` with a constant below 128 looks at the operand's low byte alone, which gives
;  the same flags and is as fast:
;
;    test eax, 4                  5 bytes      test al, 4                 2
;    test r12d, 4                 7            test r12b, 4               4
;    test dword [rbx + 8], 4      7            test byte [rbx + 8], 4     4
;
;  In memory it is the byte that the constant is in, when it is in one and leaves that byte's sign:
;
;    test dword [rbx + 8], 0x400  7            test byte [rbx + 9], 4     4
;
;  A constant is a number, a character, the name of one defined before, or an expression of these.
;  What else is written in an operand's place stays as it is.  cold.inc has more, for code whose
;  speed doesn't matter.
;  (.nolist: see x86.inc FIELD.)
; ═════════════════════════════════════════════════════════════════════════════════════════════════
;

%ifndef SHORT_INC
%define SHORT_INC 1

; SHORT64_name = a register's 64 bits (one of 32 or 64), SHORT8_name its low byte; SHORT_name: a
; word that can't be a constant
%macro SHORT_REGS 1-*.nolist
  %rep %0 / 4
    %define SHORT64_%1 %1
    %define SHORT64_%2 %1
    %define SHORT8_%1  %4
    %define SHORT8_%2  %4
    %define SHORT_%1
    %define SHORT_%2
    %define SHORT_%3
    %define SHORT_%4
    %rotate 4
  %endrep
%endmacro
SHORT_REGS rax, eax, ax, al,  rcx, ecx, cx, cl,  rdx, edx, dx, dl,  rbx, ebx, bx, bl
SHORT_REGS rsi, esi, si, sil, rdi, edi, di, dil, rbp, ebp, bp, bpl, rsp, esp, sp, spl
SHORT_REGS r8, r8d, r8w, r8b, r9, r9d, r9w, r9b, r10, r10d, r10w, r10b, r11, r11d, r11w, r11b
SHORT_REGS r12, r12d, r12w, r12b, r13, r13d, r13w, r13b, r14, r14d, r14w, r14b, r15, r15d, r15w, r15b
%define SHORT_ah
%define SHORT_bh
%define SHORT_ch
%define SHORT_dh
%define SHORT_gs
%define SHORT_fs
%define SHORT_cr8

; SHORT_IS operand: SHORT_K = 1 when it is a constant (one that has an operator, FLAG_A | FLAG_B, is
; told from a place in memory by its first character)
%macro SHORT_IS 1.nolist
  %assign SHORT_K 0
  %iftoken %1
    %ifnum %1
      %assign SHORT_K 1
    %elifstr %1
      %assign SHORT_K 1
    %elifid %1
      %ifndef SHORT_%1
        %assign SHORT_K 1
      %endif
    %endif
  %else
    %defstr SHORT_S %1
    %substr SHORT_S SHORT_S 1, 1
    %ifnidn SHORT_S, "["
      %assign SHORT_K 1
    %endif
  %endif
%endmacro

; SHORT_ONE(v, n): is all of v in its byte n (1 to 3), and gives a test of that byte the sign that
; the whole one gives?
%define SHORT_ONE(v, n) ((v) > 0 && ((v) & ~(0xff << 8 * (n))) == 0 && ((n) == 3 || (v) >> 8 * (n) < 128))

%macro test 2.nolist
  SHORT_IS %2
  %if SHORT_K
    %iftoken %1
      %ifdef SHORT8_%1
        times ((%2) > 0 && (%2) < 128) test SHORT8_%1, %2
        times ((%2) <= 0 || (%2) >= 128) test %1, %2
      %else
        test %1, %2
      %endif
    %else
      %define dword byte
      %define qword byte
      times ((%2) > 0 && (%2) < 128) test %1, %2
      %undef dword
      %undef qword
      %defstr SHORT_S %1
      %strlen SHORT_L SHORT_S
      %substr SHORT_P SHORT_S 1, 7
      %substr SHORT_E SHORT_S SHORT_L, 1
      %assign SHORT_K 0
      %ifidn SHORT_E, "]"
        %ifidn SHORT_P, "dword ["
          %assign SHORT_K 1
        %elifidn SHORT_P, "qword ["
          %assign SHORT_K 1
        %endif
      %endif
      %if SHORT_K                                 ; "[rbx + 8", to which +1 to +3 and the ] come
        %substr SHORT_S SHORT_S 7, SHORT_L - 7
        %rep 3
          %strcat SHORT_P "byte ", SHORT_S, "+SHORT_K]"
          %deftok SHORT_P SHORT_P
          times SHORT_ONE(%2, SHORT_K) test SHORT_P, (%2) >> 8 * SHORT_K
          %assign SHORT_K SHORT_K + 1
        %endrep
        times ((%2) <= 0 || (%2) >= 128) && !SHORT_ONE(%2, 1) && !SHORT_ONE(%2, 2) && !SHORT_ONE(%2, 3) test %1, %2
      %else
        times ((%2) <= 0 || (%2) >= 128) test %1, %2
      %endif
    %endif
  %else
    test %1, %2
  %endif
%endmacro

; FOR_TOOLS name: up to the next `section` stands the routine `name`, which only the tests and the
; tools call (gfxview, getest): in a section of its own, which the linker leaves out of b2r.exe
; (/opt:ref: a COMDAT section that nothing refers to).  Not in the modules of a pipe (gfx/pipe.inc):
; NASM 3.02 with -g ends with a fault where a module has absolute labels too
%macro FOR_TOOLS 1.nolist
  [section .text$t%1 code align=16 comdat=2:%1]
%endmacro

%endif
