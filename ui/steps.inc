;
; steps.inc - steps: what CUT, TEXT, FILL, S_ADD ... (ui.inc) are in the program
;
; A page is painted by many small routines, one after the other, and most of what they are given is
; known beforehand: cut a row off this box, write that text into it.  Each such macro is a step: a
; byte that says which one (STEP_LIST) and a few more for its arguments.  Steps on lines that follow
; each other directly are one row of steps, and stand in the code right behind a call of steps_run
; (steps.asm), which takes them one by one and goes on behind the last.  A line between two steps,
; whether an instruction, a label or a comment, begins a new row; so does a step inside of a macro.
; (So no label may stand on a step's own line: test/uitest.py looks.)
;   A step's argument can be a register, as it was when the row began (rax: what the last step
; returned), a number in memory, or ID(COMMAND, register).  rax and r11 after a row are the last
; step's; the other registers keep their values.
;
%ifndef STEPS_INC
%define STEPS_INC 1
%include "logf.inc"                               ; (sys/: LF_IS_*, the registers' numbers, and LF_MEMORY)

; ── which there are ───────────────────────────────────────────────────────────────────────────
; ST name, what rcx, rdx, r8d and r9d are, routine.  B: a box, or an address; N: a number; T: a text
; of the program's own (WSTR); _: nothing (rcx: k_away, the others 0)
%macro STEP_LIST 0.nolist
  ST CUT_l,     B, B, N, _, cut_l
  ST CUT_t,     B, B, N, _, cut_t
  ST CUT_r,     B, B, N, _, cut_r
  ST CUT_b,     B, B, N, _, cut_b
  ST CUTP_l,    B, B, N, _, cut_lp
  ST CUTP_t,    B, B, N, _, cut_tp
  ST CUTP_r,    B, B, N, _, cut_rp
  ST CUTP_b,    B, B, N, _, cut_bp
  ST SKIP_l,    _, B, N, _, cut_l
  ST SKIP_t,    _, B, N, _, cut_t
  ST SKIP_r,    _, B, N, _, cut_r
  ST SKIP_b,    _, B, N, _, cut_b
  ST PAD,       B, B, N, N, box_pad
  ST MIDDLE,    B, B, N, N, box_middle
  ST BOXCOPY,   B, B, _, _, box_copy
  ST FILL,      B, N, N, _, d_box
  ST RING,      B, N, N, N, d_box
  ST TEXT,      B, T, N, N, d_text
  ST TEXTAT,    B, B, N, N, d_text
  ST TEXTDOWN,  B, B, N, N, text_down
  ST ICON_IN,   B, N, N, N, d_icon
  ST S_NEW,     _, _, _, _, s_new
  ST S_ADD,     B, _, _, _, s_add
  ST S_NUM,     N, _, _, _, s_num
  ST S_END,     _, _, _, _, s_end
  ST BUTTON,    B, T, N, N, k_button
  ST BUTTONAT,  B, B, N, N, k_button
  ST CUTB_l,    B, T, N, N, k_button_l
  ST CUTB_lAT,  B, B, N, N, k_button_l
  ST CUTB_r,    B, T, N, N, k_button_r
  ST CUTB_rAT,  B, B, N, N, k_button_r
  ST ZONE,      B, N, N, _, zone
  ST OVER,      B, N, N, _, k_over
  ST PICTURE_IN, B, N, N, _, d_picture
  ST ENTRY,     T, N, N, _, menu_add
  ST ENTRYAT,   B, N, N, _, menu_add
  ST ENTRYR,    T, N, N, T, menu_add
  ST ROW,       _, N, T, T, a_row
  ST ROWAT,     _, N, B, B, a_row
  ST SEGS,      N, B, _, _, segs
  ST TOGGLE,    N, _, _, _, toggle
  ST COMBO,     B, B, N, N, k_combo
%endmacro
STEP_LETTERS equ 0                                ; S_ADD "text": the text itself follows, in UTF-8, and a 0
%assign ST_N 1
%macro ST 6.nolist
  STEP_%1 equ ST_N
  %assign ST_N ST_N + 1
%endmacro
STEP_LIST

; an argument: a byte below 0xc0 is the number, or which of this module's boxes it is; else
STA_REG    equ 0xc0                               ; a register's number is in bits 3:0: what it holds;
STA_NEAR   equ 0xe0                               ;   B: that and the word behind this, an address,
STA_ID     equ 0xe0                               ;   N: an id: the command, a byte, and it above that,
STA_AT     equ 0xf0                               ;   what is in memory at it and a word;
STA_WORD   equ 0xd0                               ; a word, signed,
STA_DWORD  equ 0xd1                               ; a dword;
STA_HELD   equ 0xd2                               ; what is in memory at a place in the program (a dword),
STA_PLACE  equ 0xd3                               ;   that place itself

; ── how a step is written ─────────────────────────────────────────────────────────────────────
%assign st_line -9                                ; the last step's line,
%assign st_one 0
%assign st_rows 0                                 ; how many rows there are; 1: the last one's end
                                                  ; isn't said yet
%assign st_n 0
; STEP name: where it begins a row, the call and how many bytes the row has (its end is said by the
; next row's beginning, or STEPS_OVER); and its first byte.  Its arguments' macros follow, then
; STEPPED
%macro STEP 1.nolist
  %if __?LINE?__ != st_line + 1 && (st_one == 0 || __?LINE?__ != st_line)
    STEPS_OVER
    %assign st_rows st_rows + 1
    call ..@steps
    db ..@row%[st_rows] - $ - 1
  %else
    times -(($ - st_here) != 0) db 0              ; (an error here: instructions between two steps,
                                                  ; in a macro)
  %endif
  %assign st_line __?LINE?__
  %assign st_n 1
  db STEP_%1
%endmacro
%macro STEPPED 0.nolist
  %%end:
  %xdefine st_here %%end
%endmacro
%macro STEPS_OVER 0.nolist                        ; the last row has ended (needed at a module's end only)
  %if st_n
    ..@row%[st_rows] equ st_here
  %endif
  %assign st_n 0
%endmacro
%macro STEPS_END 0.nolist                         ; the next step begins a row: behind a label at a
                                                  ; macro's end
  %assign st_line -9
%endmacro
%macro STEPS_ONE 1.nolist                         ; STEPS_ONE 1 in a macro: its steps are one row,
                                                  ; from here to STEPS_ONE 0
  %assign st_one %1
%endmacro

; ── its arguments ─────────────────────────────────────────────────────────────────────────────
%macro ST_BOX 1.nolist                            ; a box' name, a register with its address, "register + n"
  %iftoken %1
    %ifdef LF_IS_%1
      db STA_REG | (LF_IS_%1 & 15)
    %elifdef BOX_%1
      db (%1 - ..@boxes) / box_t_size
    %else
      db STA_PLACE                                ; (another module's)
      dd %1 wrt ..imagebase
    %endif
  %else
    %define LF_HOOK ST_ADDRESS
    LF_MEMORY 0, [%1]
    %define LF_HOOK LF_PLACE
  %endif
%endmacro
%macro ST_ADDRESS 3.nolist
  db STA_NEAR | (LF_IS_%2 & 15)
  %define %2 0
  dw %3
  times -((%3) < -32768 || (%3) > 32767) db 0
  %undef %2
%endmacro
%macro ST_TEXTAT 1.nolist                         ; a text's address: in a register, or in memory; 0: none
  %ifidn %1, 0
    db STA_WORD
    dw 0
  %else
    %defstr ST_S %1
    %substr ST_C ST_S 1
    %if ST_C == '['
      ST_HELD %1
    %else
      ST_BOX %1
    %endif
  %endif
%endmacro
%macro ST_WORDS 1.nolist                          ; "text", or its address, for a B
  %ifstr %1
    db STA_PLACE
    ST_WSTR %1
  %else
    ST_TEXTAT %1
  %endif
%endmacro
%macro ST_HELD 1.nolist
  %define LF_HOOK ST_PLACE
  LF_MEMORY 0, %1
  %define LF_HOOK LF_PLACE
%endmacro
%macro ST_PLACE 3.nolist
  %ifdef LF_IS_%2
    db STA_AT | (LF_IS_%2 & 15)
    %define %2 0
    dw %3
    times -((%3) < -32768 || (%3) > 32767) db 0   ; (an error here: it is too far away)
    %undef %2
  %else
    db STA_HELD
    dd %3 wrt ..imagebase
  %endif
%endmacro
%macro ST_NUM 1.nolist                            ; a number: a constant, a register, [memory],
                                                  ; ID(COMMAND, register)
  %iftoken %1
    %ifdef LF_IS_%1
      db STA_REG | (LF_IS_%1 & 15)
    %else
      ST_CONST %1
    %endif
  %else
    %defstr ST_S %1
    %substr ST_C ST_S 1
    %if ST_C == '['
      ST_HELD %1
    %else
      %strlen ST_L ST_S                           ; "(CMD_X | ((register) << 16))"?
      %assign ST_I 0
      %rep ST_L
        %assign ST_I ST_I + 1
        %substr ST_C ST_S ST_I, 2
        %if ST_C == '(('
          %exitrep
        %endif
      %endrep
      %substr ST_R ST_S ST_I + 2, -1
      %assign ST_J 0
      %strlen ST_L ST_R
      %rep ST_L
        %assign ST_J ST_J + 1
        %substr ST_C ST_R ST_J
        %if ST_C == ')'
          %exitrep
        %endif
      %endrep
      %if ST_L > 1 && ST_J > 1
        %substr ST_R ST_R 1, ST_J - 1
        %substr ST_S ST_S 2, ST_I - 5
        %deftok ST_R ST_R
        %deftok ST_S ST_S
        ST_IDOF ST_R, ST_S, %1
      %else
        ST_CONST %1
      %endif
    %endif
  %endif
%endmacro
%macro ST_IDOF 3+.nolist
  %ifdef LF_IS_%1
    db STA_ID | (LF_IS_%1 & 15), %2
  %else
    ST_CONST %3
  %endif
%endmacro
%macro ST_CONST 1+.nolist
  times ((%1) >= 0 && (%1) < STA_REG) db (%1) & 255
  times ((%1) < 0 || (%1) >= STA_REG) && (%1) >= -32768 && (%1) < 32768 db STA_WORD
  times ((%1) < 0 || (%1) >= STA_REG) && (%1) >= -32768 && (%1) < 32768 dw (%1) & 0xffff
  times ((%1) < -32768 || (%1) >= 32768) db STA_DWORD
  times ((%1) < -32768 || (%1) >= 32768) dd (%1) & 0xffffffff
%endmacro
%macro ST_WSTR 1.nolist                           ; "text": in .rdata as UTF-8, in UTF-16 where this
                                                  ; says (wtext.inc)
  WSTR %%s, %1
  __?SECT?__
  dd %%s wrt ..imagebase
%endmacro

%endif
