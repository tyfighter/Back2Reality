;
; ui.inc - what the interface's modules share: how a routine begins and ends, boxes and how they are cut
; up, the colours, the text styles, what can be drawn
;
%ifndef UI_INC
%define UI_INC 1
bits 64
default rel

%include "mem.inc"
%include "x86.inc"                                ; (sys/: RVA, JUMP)
%include "cold.inc"                               ; (sys/: shorter instructions)
%define ARRAYS ui                                 ; (its arrays': ui_main makes them)

; ── routines ──────────────────────────────────────────────────────────────────────────────────
; FN name, room, registers ...: a routine that calls others.  It keeps the registers and makes the room (its
; callees' 32 bytes and what it passes on the stack are the lowest part of it; the rest is its own); the
; stack is aligned for calls.  OUT leaves it, FNEND leaves it and ends its text.
%macro PUSHES 1-*.nolist
  %rep %0
    push %1
    %rotate 1
  %endrep
%endmacro
%macro FN 2-*.nolist
  %push fn
  %assign %$kept %0 - 2
  %if %$kept & 1
    %assign %$room (%2 + 15) & ~15
  %else
    %assign %$room ((%2 + 7) & ~15) + 8
  %endif
  %assign %$args %$room + %$kept * 8              ; (argument number n, from 5 on: [rsp + %$args + n * 8])
%1:
  %if %$kept
    %define %$regs %{3:-1}
    PUSHES %$regs
  %endif
  sub rsp, %$room
%endmacro
%macro OUT 0.nolist
  jmp %$end
%endmacro
%macro FNEND 0.nolist
%$end:
  %if %$kept
    BACK %$room, %$regs
  %else
    BACK %$room
  %endif
  %pop fn
%endmacro

%macro COM 1.nolist                               ; calls number %1 of the object rcx
  mov rax, [rcx]
  call [rax + %1 * 8]
%endmacro
%macro LETGO 1.nolist
  mov rcx, [%1]
  test rcx, rcx
  jz %%none
  mov qword [%1], 0
  COM 2
%%none:
%endmacro
%macro FREE 1-*.nolist                            ; lets go of the objects in these variables
  %rep %0
    LETGO %1
    %rotate 1
  %endrep
%endmacro
%macro F32 2.nolist                               ; F32 xmm, number
  mov eax, __?float32?__(%2)
  movd %1, eax
%endmacro

; ── texts ─────────────────────────────────────────────────────────────────────────────────────
%include "wtext.inc"                              ; (sys/: WSTR)
%macro LEAW 2.nolist                              ; LEAW register, "text": where that text is, in UTF-16;
  %ifstr %2                                       ;   or register, address
    WSTR %%s, %2
    lea %1, [%%s]
  %else
    %ifnidni %1, %2
      mov %1, %2
    %endif
  %endif
%endmacro

%include "steps.inc"                              ; steps: what CUT, TEXT, S_ADD ... are

; ── boxes ─────────────────────────────────────────────────────────────────────────────────────
; A box is Windows' RECT, in pixels.  Lengths in the code are units: 1/96 inch, whatever the monitor; the
; routines that take them scale them (v_scale).
struc box_t
  .l: resd 1
  .t: resd 1
  .r: resd 1
  .b: resd 1
endstruc

%macro BOXES 0-*.nolist                           ; room for boxes of these names (in .bss).  One line a
  [section .text]                                 ; module, before its first step (without names where
  ..@steps:                                       ; it has none): steps_run, with where the boxes are
    push strict dword ..@boxes wrt ..imagebase
    jmp steps_run
  [section .bss$x bss align=16]
  ..@boxes:
  %rep %0
    %define BOX_%1 1
    %1: resb box_t_size
    %rotate 1
  %endrep
  __?SECT?__
%endmacro
%define PX_eax                                    ; (these have a routine: draw.asm's px_eax, px_ecx)
%define PX_ecx
extern px_eax, px_ecx
%macro PX 2.nolist                                ; PX register, units (a number or a register): as pixels
  %ifdef PX_%1
    %ifnidni %1, %2
      mov %1, %2
    %endif
    call px_%1
    %exitmacro
  %endif
  PX_AT %1, %2
%endmacro
%macro PX_AT 2.nolist
  %ifnum %2
    imul %1, [v_scale], %2
  %else
    %ifnidni %1, %2
      mov %1, %2
    %endif
    imul %1, [v_scale]
  %endif
  add %1, 0x8000
  sar %1, 16
%endmacro

; ── a view: what is drawn into ────────────────────────────────────────────────────────────────
VIEW_IMAGES equ 16
struc view_t
  .hwnd:    resq 1                                ; its window; 0: a picture only (dr_shot)
  .w:       resd 1                                ; its size, pixels
  .h:       resd 1
  .scale:   resd 1                                ; pixels a unit, times 65536
  .images:  resd 1                                ; vulkan.asm's: how many images its swapchain has,
  .cw:      resd 1                                ;   for which size (0: it is out of date),
  .ch:      resd 1
  .dev:     resq 1                                ;   whose: the VkDevice, 0: none yet
  .surface: resq 1                                ; VkSurfaceKHR,
  .chain:   resq 1                                ;   VkSwapchainKHR,
  .image:   resq VIEW_IMAGES                      ;   its images,
  .target:  resq VIEW_IMAGES                      ;   how each is drawn into: a VkImageView,
  .done:    resq VIEW_IMAGES                      ;   and a semaphore each: it is drawn
endstruc

; ── colours ───────────────────────────────────────────────────────────────────────────────────
; A colour is one of these numbers, or 0xAARRGGBB.  Each is dark's and light's (draw.asm's tables).
%assign C_N 0
%macro COLOUR_NAMES 1-*.nolist
  %rep %0
    C_%1 equ C_N
    %assign C_N C_N + 1
    %rotate 1
  %endrep
%endmacro
COLOUR_NAMES BASE, LAYER, CARD, CARD2, EDGE, LINE, TX, TX2, TX3, CTL, CTLEDGE, SUB, FLY, FIELD, TRACK
COLOUR_NAMES RIM, STRIP, OK, WARN, BAD, HUE, ACC, ACCTX, NONE

; ── text styles ───────────────────────────────────────────────────────────────────────────────
; STYLE name, family, weight, size, height of a line (units): text.asm makes the table
%assign T_N 0
%macro STYLE 5.nolist
  T_%1 equ T_N
  %assign T_N T_N + 1
  %ifdef STYLES_HERE
    db FF_%2, %4, %5, 0
    dd %3
  %endif
%endmacro
FF_TEXT    equ 0                                  ; Windows 11's Segoe UI Variable has a cut for each size
FF_DISPLAY equ 1
FF_SMALL   equ 2
FF_MONO    equ 3
%macro STYLES 0.nolist
  STYLE BODY,   TEXT,    400, 14, 20
  STYLE BOLD,   TEXT,    600, 14, 20
  STYLE PARA,   TEXT,    400, 14, 21
  STYLE TAB,    TEXT,    400, 13, 18
  STYLE TABF,   TEXT,    600, 13, 18
  STYLE SMALL,  SMALL,   400, 12, 16
  STYLE SMALLB, SMALL,   600, 12, 16
  STYLE MONO,   MONO,    400, 13, 20
  STYLE CON,    MONO,    400, 14, 19
  STYLE H18,    DISPLAY, 600, 18, 24
  STYLE H20,    DISPLAY, 600, 20, 28
  STYLE H22,    DISPLAY, 600, 22, 30
  STYLE H24,    DISPLAY, 600, 24, 32
  STYLE H26,    DISPLAY, 600, 26, 34
  STYLE H28,    DISPLAY, 600, 28, 36
%endmacro
%ifndef STYLES_HERE
  STYLES
%endif
T_STYLE    equ 0x0f                               ; (its bits)
T_RIGHT    equ 0x10                               ; with a style: at the right of its box,
T_CENTRE   equ 0x20                               ;   in its middle,
T_WRAP     equ 0x40                               ;   in lines, from its top

; ── what is drawn ─────────────────────────────────────────────────────────────────────────────
QUADS       equ 16384                             ; the most boxes a paint can have,
BATCHES     equ 64                                ;   and the most changes of the image
ATLAS       equ 2048                              ; the atlas' size, both ways
struc quad_t                                      ; (ui.vert's inputs; vulkan.asm's quad_attr says the same)
  .box:     resw 4
  .clip:    resw 4
  .colour:  resd 1
  .kind:    resb 1                                ; Q_*
  .corners: resb 1                                ; which corners are round: 1 | 2 the upper, 4 | 8 the lower
  .radius:  resb 1                                ; pixels
  .width:   resb 1                                ; its border's; 0: filled
  .at:      resw 2                                ; where in the atlas
  .spare:   resd 1
endstruc
struc run_t                                       ; a text laid out (text.asm tx_run): glyph_t follow
  .w:       resd 1                                ; its size, pixels
  .h:       resd 1
  .lines:   resd 1
  .n:       resd 1                                ; its letters
endstruc
struc glyph_t
  .x:       resw 1                                ; from the text's upper left
  .y:       resw 1
  .w:       resw 1
  .h:       resw 1
  .at:      resw 2                                ; where in the atlas
endstruc
SQUARE_TL  equ 0x100                              ; with a box' radius: corners that aren't round
SQUARE_TR  equ 0x200
SQUARE_BL  equ 0x400
SQUARE_BR  equ 0x800
Q_BOX      equ 0
Q_TEXT     equ 1                                  ; a letter
Q_MASK     equ 2                                  ; an icon
Q_IMAGE    equ 3
Q_FOOT     equ 4                                  ; a box without a round bite at its upper left (.corners 0) or right (1)
Q_PICTURE  equ 5                                  ; a shape in its own colours: four bytes a pixel in the atlas

struc mask_t                                      ; a letter's, an icon's or a picture's shape in the atlas (text.asm mask_find)
  .key0:    resq 1
  .key1:    resq 1
  .at:      resw 2                                ; where
  .w:       resw 1                                ; its size
  .h:       resw 1
  .x:       resw 1                                ; from the letter's place on the line to its upper left
  .y:       resw 1
  .pad:     resd 1
endstruc

%macro FILL 2-3.nolist 0                          ; FILL box, colour, corners' radius: filled
  STEP FILL
  ST_BOX %1
  ST_NUM %2
  ST_NUM %3
  STEPPED
%endmacro
%macro RING 2-4.nolist 0, 1                       ; RING box, colour, radius, width: its border, inside of it
  STEP RING
  ST_BOX %1
  ST_NUM %2
  ST_NUM %3
  ST_NUM %4
  STEPPED
%endmacro
%macro TEXT 4.nolist                              ; TEXT box, style, colour, "text" or its address
  %ifstr %4
    STEP TEXT
    ST_BOX %1
    ST_WSTR %4
  %else
    STEP TEXTAT
    ST_BOX %1
    ST_TEXTAT %4
  %endif
  ST_NUM %2
  ST_NUM %3
  STEPPED
%endmacro
%macro TEXTDOWN 4.nolist                          ; TEXTDOWN box, style, colour, address: a text,
                                                  ; and what is below it is left of the box
  STEP TEXTDOWN
  ST_BOX %1
  ST_TEXTAT %4
  ST_NUM %2
  ST_NUM %3
  STEPPED
%endmacro
%macro ICON_IN 4.nolist                           ; ICON_IN box, IC_*, size, colour: in the middle of the box
  STEP ICON_IN
  ST_BOX %1
  ST_NUM %2
  ST_NUM %3
  ST_NUM %4
  STEPPED
%endmacro

%macro PICTURE_IN 3.nolist                        ; PICTURE_IN box, PIC_*, size: in the middle of the box
  STEP PICTURE_IN
  ST_BOX %1
  ST_NUM %2
  ST_NUM %3
  STEPPED
%endmacro

; ── cutting boxes ─────────────────────────────────────────────────────────────────────────────
; A page is laid out by cutting it up: CUT l, name, from, 40 takes the leftmost 40 units of the box "from"
; and makes "name" of them; t, r, b: from its top, right, bottom.  CUTP: that many pixels.
%macro CUT 4.nolist
  STEP CUT_%1
  ST_BOX %2
  ST_BOX %3
  ST_NUM %4
  STEPPED
%endmacro
%macro CUTP 4.nolist
  STEP CUTP_%1
  ST_BOX %2
  ST_BOX %3
  ST_NUM %4
  STEPPED
%endmacro
%macro SKIP 3.nolist                              ; ... and leaves that much away
  STEP SKIP_%1
  ST_BOX %2
  ST_NUM %3
  STEPPED
%endmacro
%macro PAD 4.nolist                               ; PAD name, from, across, down: smaller by that on each side
  STEP PAD
  ST_BOX %1
  ST_BOX %2
  ST_NUM %3
  ST_NUM %4
  STEPPED
%endmacro
%macro MIDDLE 4.nolist                            ; MIDDLE name, from, width, height: a box of that
                                                  ; size in its middle
  STEP MIDDLE
  ST_BOX %1
  ST_BOX %2
  ST_NUM %3
  ST_NUM %4
  STEPPED
%endmacro
%macro BOXCOPY 2.nolist                           ; BOXCOPY name, from
  STEP BOXCOPY
  ST_BOX %1
  ST_BOX %2
  STEPPED
%endmacro

; ── texts put together while painting ─────────────────────────────────────────────────────────
; S_NEW, then S_ADD "text" or its address, S_NUM number ..., then S_END: rax = the text, good until the
; next paint
%macro S_NEW 0.nolist
  STEP S_NEW
  STEPPED
%endmacro
%macro S_ADD 1.nolist
  %ifstr %1
    STEP LETTERS
    db %1, 0
  %else
    STEP S_ADD
    ST_TEXTAT %1
  %endif
  STEPPED
%endmacro
%macro S_LINE 0.nolist                            ; a line's end
  STEP LETTERS
  db 13, 10, 0
  STEPPED
%endmacro
%macro S_NUM 1.nolist
  STEP S_NUM
  ST_NUM %1
  STEPPED
%endmacro
%macro S_END 0.nolist
  STEP S_END
  STEPPED
%endmacro

; ── commands: what a click does ───────────────────────────────────────────────────────────────
; A control has an id: a command (commands.inc) and an argument above it.  do_NAME(rcx = its frame, edx = the argument, r8d =
; A_*) carries it out.
%include "commands.inc"
%define ID(c, a) (CMD_ %+ c | ((a) << 16))
A_CLICK    equ 0
A_DOWN     equ 1                                  ; Z_DRAG's: the button goes down on it,
A_MOVE     equ 2                                  ;   the mouse moves,
A_UP       equ 3                                  ;   it is let go,
A_CANCEL   equ 4                                  ;   or Esc is pressed meanwhile
A_DOUBLE   equ 5
A_RIGHT    equ 6                                  ; Z_RIGHT's: the right button
A_LESS     equ 7                                  ; Z_DRAG's, with the keyboard on it: an arrow key left or down,
A_MORE     equ 8                                  ;   right or up

; ── zones: what can be clicked ────────────────────────────────────────────────────────────────
; Each paint says anew where they are.  A later one lies over an earlier one.
struc zone_t
  .box:     resd 4
  .id:      resd 1
  .flags:   resd 1                                ; Z_*
  .data:    resq 1                                ; a field's text,
  .max:     resd 1                                ;   and how many letters it can have
  .pad:     resd 1
endstruc
Z_DRAG     equ 1                                  ; its command wants A_DOWN, A_MOVE and A_UP
Z_NOKEYS   equ 2                                  ; the Tab key doesn't stop there
Z_FIELD    equ 4                                  ; a text to edit (edit.asm)
Z_RIGHT    equ 8
Z_LINES    equ 16                                 ; a field of several lines
Z_CAPTION  equ 32                                 ; the window can be moved by it
Z_MAXBOX   equ 64                                 ; Windows' maximize button: it offers its layouts there
Z_TIP      equ 128                                ; .data: what a small window says when the pointer rests on it
ZONES      equ 320                                ; the most a frame can have
; what a control is told of itself (zone's answer)
IS_HOT     equ 1                                  ; the pointer is on it
IS_DOWN    equ 2                                  ; it is held down
IS_FOCUS   equ 4                                  ; the keyboard is on it

; ── frames: our windows ───────────────────────────────────────────────────────────────────────
TABS       equ 24                                 ; the most tabs a frame can have
FRAMES     equ 40
SCROLLS    equ 3
struc frame_t
  .hwnd:    resq 1                                ; 0: this one is free
  .zones:   resq 1                                ; its zone_t
  .owner:   resq 1                                ; the frame a menu or a dialog belongs to
  .kind:    resd 1                                ; F_*
  .flags:   resd 1                                ; FL_*
  .zones_n: resd 1
  .hot:     resd 1                                ; the id under the pointer, held down, with the keyboard's focus
  .down:    resd 1
  .focus:   resd 1
  .mx:      resd 1                                ; where the pointer is, pixels
  .my:      resd 1
  .tabs_n:  resd 1
  .front:   resd 1                                ; the number of the tab in front
  .titled:  resd 1                                ; whose name the window has, a tab and 1
  .machine: resd 1                                ; the machine it is about
  .arg:     resd 1                                ; its kind's own
  .scroll:  resd SCROLLS                          ; how far its parts are scrolled, pixels
  .host:    resd 4                                ; where a machine's window lies in it
  .view:    resb view_t_size                      ; (its lists are large: what is used most lies in front of it)
  .ends:    resd SCROLLS                          ; how far the parts can be scrolled,
  .seen:    resd 4 * SCROLLS                      ;   where they are,
  .rest:    resd SCROLLS                          ;   and what of a wheel's turn is still to be scrolled
  .tabs:    resd TABS                             ; TAB_* and the machine's number,
  .tabx:    resd TABS                             ;   where each is drawn now, pixels * 16, or -1: where it belongs,
  .tabl:    resd TABS                             ;   where it belongs,
  .tabw:    resd TABS                             ;   and how wide it is
endstruc
; kinds of frames
F_MAIN     equ 0                                  ; the main window: the list, the tabs
F_OWN      equ 1                                  ; a tab, or several, in a window of its own
F_DIALOG   equ 2                                  ; settings, a new machine: a page in a window with a title bar
F_MENU     equ 3
F_ASK      equ 4                                  ; a question
F_BAR      equ 5                                  ; the bar over a full screen (these two never have the keyboard),
F_TIP      equ 6                                  ;   what an icon is
FL_MAX     equ 1                                  ; maximized
FL_ACTIVE  equ 2                                  ; it is the window in front
FL_KEYS    equ 4                                  ; show where the keyboard's focus is
FL_FOLDED  equ 8                                  ; the list of machines is folded away
FL_TRACK   equ 16                                 ; Windows tells when the pointer leaves
FL_AGAIN   equ 32                                 ; paint once more
FL_MOVES   equ 64                                 ; something in it moves: a paint at each refresh
FL_SEEK    equ 128                                ; the keyboard's focus has moved: it is to be scrolled into sight
; a tab: one of these and a machine's number
TAB_LIB    equ 0
TAB_SCREEN equ 0x100
TAB_CON    equ 0x200

; ── the controls (kit.asm) ────────────────────────────────────────────────────────────────────
K_ACC      equ 0x10000                            ; with a button's icon: filled with the accent,
K_BARE     equ 0x20000                            ;   without a border until the pointer is on it,
K_DROP     equ 0x40000                            ;   an arrow behind its text: it opens a menu,
K_SMALL    equ 0x80000                            ;   the small one,
K_LEFT     equ 0x100000                           ;   its text at its left,
K_TAB13    equ 0x200000                           ;   its text a little smaller (a row of tools),
K_ICON     equ 0x400000                           ;   the icon alone: its text only as a tip
%macro ZONE 3.nolist                              ; ZONE box, id, Z_*: zone(), eax = its state
  STEP ZONE
  ST_BOX %1
  ST_NUM %2
  ST_NUM %3
  STEPPED
%endmacro
%macro OVER 3.nolist                              ; OVER box, IS_*, corners' radius: k_over()
  STEP OVER
  ST_BOX %1
  ST_NUM %2
  ST_NUM %3
  STEPPED
%endmacro
%macro ENTRY 3-4.nolist                           ; ENTRY "text" or its address, IC_* | IT_*, id,
                                                  ; "at the right":
  %if %0 = 4                                      ; menu_add()
    STEP ENTRYR
    ST_WSTR %1
  %elifstr %1
    STEP ENTRY
    ST_WSTR %1
  %else
    STEP ENTRYAT
    ST_BOX %1
  %endif
  ST_NUM %2
  ST_NUM %3
  %if %0 = 4
    ST_WSTR %4
  %endif
  STEPPED
%endmacro
%macro COMBO 4.nolist                             ; COMBO box, what is chosen, id, how wide: k_combo()
  STEP COMBO
  ST_BOX %1
  ST_TEXTAT %2
  ST_NUM %3
  ST_NUM %4
  STEPPED
%endmacro
%macro BUTTON 4.nolist                            ; BUTTON box, "text" or 0, icon | K_*, id
  %ifstr %2
    STEP BUTTON
    ST_BOX %1
    ST_WSTR %2
  %else
    STEP BUTTONAT
    ST_BOX %1
    ST_TEXTAT %2
  %endif
  ST_NUM %3
  ST_NUM %4
  STEPPED
%endmacro
; CUTBUTTON l | r, from, "text" or 0, icon | K_*, id: a button as wide as its text needs, at the left or right of a row,
; and 8 units of room after it
%macro CUTBUTTON 5.nolist
  %ifstr %3
    STEP CUTB_%1
    ST_BOX %2
    ST_WSTR %3
  %else
    STEP CUTB_%1AT
    ST_BOX %2
    ST_TEXTAT %3
  %endif
  ST_NUM %4
  ST_NUM %5
  STEPPED
%endmacro

extern steps_run                                  ; (steps.asm)
%ifndef KIT_HERE
extern cut_l, cut_t, cut_r, cut_b, cut_lp, cut_tp, cut_rp, cut_bp, box_pad, box_middle, k_away
extern s_new, s_add, s_num, s_end, s_gb
extern zone, k_button, k_button_l, k_button_r, k_button_w, k_card, k_toggle, k_slider, k_segs, k_combo, k_bars, k_dot
extern k_row, k_ctl, k_over, k_off_begin, k_off_end, sc_begin, sc_end
%endif
%ifndef DRAW_HERE
extern dr_start, dr_why, dr_begin, dr_end, dr_close, dr_shot, dr_image, dr_drop        ; (vulkan.asm)
extern d_box, d_foot, d_glyphs, d_mask, d_image, d_clip, clip_now, v_scale, v_fade, th_now
extern dr_hue
%endif
%ifndef TEXT_HERE
extern d_text, tx_run, tx_width, tx_height, tx_caret, tx_hit, tx_boxes, tx_64
%endif
%ifndef ICONS_HERE
extern d_icon, d_picture, icon_of
%endif

%endif
