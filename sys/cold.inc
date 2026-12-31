;
; cold.inc - shorter forms (short.inc) for code that runs too seldom for its speed to matter
;
; ═════════════════════════════════════════════════════════════════════════════════════════════════
;  From where a module includes this file, to its end or a HOT, a constant below 128 goes into its
;  register through the stack.  That takes a cycle or two more and leaves the flags alone, as mov
;  does:
;
;    mov ecx, 5                   5 bytes      push 5 / pop rcx           3
;    mov r8d, 5                   6            push 5 / pop r8            4
;    mov qword [rbx + 8], 5       8            push 5 / pop qword [..]    6
;
;  And BACK ends a routine: `BACK 40, rbx, rsi` for one that began `push rbx / push rsi / sub rsp,
;  40`. Where the registers are the first of rbx rsi rdi r12 r13 r14 r15 it is a jump of 5 bytes to
;  code that all of them share (ptrs.asm, which every program has), instead of up to 16.
;
;  Where code does run often it is another matter: HOT ends the push and pop.  The jump to a shared
;  end costs nothing that shows; but a routine of a few instructions that is called for what stood
;  in line costs some six host cycles a time beyond its instructions, and in the emulator's hot ways
;  that was 2 to 5% of a load, three times (docs/tuning.md "Calls that return at once").
; ═════════════════════════════════════════════════════════════════════════════════════════════════
;

%include "short.inc"

%macro mov 2.nolist
  SHORT_IS %2
  %if SHORT_K
    %iftoken %1
      %ifdef SHORT64_%1
        times ((%2) >= 0 && (%2) < 128) push %2
        times ((%2) >= 0 && (%2) < 128) pop SHORT64_%1
        times ((%2) < 0 || (%2) >= 128) mov %1, %2
      %else
        mov %1, %2
      %endif
    %else
      mov %1, %2
    %endif
  %else
    mov %1, %2
  %endif
%endmacro

%ifnmacro HOT 0
%macro HOT 0.nolist
  %unmacro mov 2
%endmacro
%endif

%ifnmacro BACK 1-*
%define BACK_1 rbx
%define BACK_2 rsi
%define BACK_3 rdi
%define BACK_4 r12
%define BACK_5 r13
%define BACK_6 r14
%define BACK_7 r15
%macro BACK 1-*.nolist
  %assign BACK_ROOM %1
  %assign BACK_N 0
  %assign BACK_OK BACK_ROOM >= 32 && BACK_ROOM <= 120 && (BACK_ROOM & 15) == 8 * (%0 & 1)
  %rep %0 - 1
    %rotate 1
    %assign BACK_N BACK_N + 1
    %ifnidni %1, BACK_%[BACK_N]
      %assign BACK_OK 0
    %endif
  %endrep
  %if BACK_N && BACK_OK
    extern back_%[BACK_N]_%[BACK_ROOM]
    jmp back_%[BACK_N]_%[BACK_ROOM]
  %else
    %if BACK_ROOM
      add rsp, BACK_ROOM
    %endif
    %rep BACK_N
      pop %1
      %rotate -1
    %endrep
    ret
  %endif
%endmacro
%endif
