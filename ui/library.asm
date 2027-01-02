;
; library.asm - the list of machines, and what the Library tab shows: a machine's page, the first start, the preferences
;
; ══════════════════════════════════════════════════════════════════════════════════════════════
;  The list is at the left of the main window whatever tab is in front.  A machine that is off has its
;  page in the Library tab; one that runs has a tab of its own, and its page shows how it is.
; ══════════════════════════════════════════════════════════════════════════════════════════════
;

%include "app.inc"
%include "ptrs.inc"                               ; (sys/: ADDRS, NUMS)
%include "version.inc"                            ; (host/)

global lib_sel, lib_view, lib_part, list_paint, page_paint
global do_PICK, do_START, do_SHOW, do_STOP, do_PART, do_PROMS, do_PREFS, do_COLOURS, do_OPENDIR, do_LIBDIR, do_COPYLOG
global do_OPEN, mach_word, short_path

section .bss
alignb 16
lib_sel:  resd 1                                  ; the machine that is chosen in the list, -1: none
lib_view: resd 1                                  ; LIB_*
lib_part: resd 1                                  ; its page: 0 Overview, 1 Files, 2 Log
BOXES nav, foot, entry, line, part, page, head, row, left, right, shot, low, cell, mark

section .text

; ── the list ──────────────────────────────────────────────────────────────────────────────────
; list_paint(rcx = box_t)
FN list_paint, 32, rbx, rsi, rdi
  BOXCOPY nav, rcx
  SKIP t, nav, 4
  SKIP b, nav, 10
  PAD nav, nav, 8, 0
  CUT b, foot, nav, 40
  LEAW rdx, "Preferences"
  mov ecx, IC_GEAR
  mov r8d, ID(PREFS, 0)
  mov r9d, LIB_PREFS
  call .below
  SKIP b, nav, 3
  CUT b, foot, nav, 40
  LEAW rdx, "PROM files"
  mov ecx, IC_PROM
  mov r8d, ID(PROMS, 0)
  mov r9d, LIB_PROMS
  call .below
  SKIP b, nav, 3
  CUT b, foot, nav, 40
  LEAW rdx, "New machine"
  mov ecx, IC_PLUS
  mov r8d, ID(NEW, 0)
  or r9d, -1
  call .below
  SKIP b, nav, 8
  cmp dword [machs_n], 0
  je .out
  CUT t, line, nav, 36
  PAD line, line, 14, 0
  TEXT line, T_TABF, C_TX2, "Machines"
  SKIP t, nav, 3
  lea rcx, [nav]
  mov edx, 1
  call sc_begin
  xor esi, esi
.machine:
  cmp esi, [machs_n]
  jae .end
  MACH rbx, esi
  cmp word [rbx + mach_t.folder], 0
  je .next
  CUT t, entry, nav, 56
  SKIP t, nav, 3
  mov ecx, esi
  call list_entry
.next:
  inc esi
  jmp .machine
.end:
  lea rcx, [nav]
  call sc_end
.out:
  OUT
; a line at the foot: ecx = icon, rdx = text, r8d = id, r9d = the LIB_* it stands for
.below:
  push rbx
  push rsi
  push rdi
  sub rsp, 32
  mov ebx, ecx
  mov rsi, rdx
  mov edi, r9d
  lea rcx, [foot]
  mov edx, r8d
  ZONE rcx, edx, 0
  OVER foot, eax, 6
  cmp edi, [lib_view]
  jne .plain
  mov rax, [fr_now]
  mov ecx, [rax + frame_t.front]
  cmp dword [rax + frame_t.tabs + rcx * 4], TAB_LIB
  jne .plain
  FILL foot, C_SUB, 6
  mov r8d, 11
  mov r9d, C_HUE
  lea rcx, [foot]
  call at_left
.plain:
  PAD line, foot, 14, 0
  CUT l, cell, line, 19
  ICON_IN cell, ebx, 19, C_TX
  SKIP l, line, 14
  TEXT line, T_BODY, C_TX, rsi
  add rsp, 32
  pop rdi
  pop rsi
  pop rbx
  ret
FNEND

; at_left(rcx = a line's box, r8d = how far below its top, units, r9d = colour): the mark of the chosen one, at its left edge
FN at_left, 32, rbx
  mov ebx, r9d
  BOXCOPY mark, rcx
  lea rcx, [k_away]
  lea rdx, [mark]
  call cut_t
  CUT t, mark, mark, 18
  CUT l, mark, mark, 3
  FILL mark, ebx, 2
FNEND

; list_entry(ecx = a machine): its line, in entry
FN list_entry, 32, rbx, rsi, rdi, r12
  mov esi, ecx
  MACH rbx, ecx
  mov rcx, rbx
  call pic_of
  mov edi, eax
  ZONE entry, ID(PICK, esi), Z_RIGHT
  OVER entry, eax, 6
  mov ecx, esi
  call list_chosen
  mov r12d, eax
  test eax, eax
  jz .plain
  FILL entry, C_SUB, 6
  mov ecx, edi
  call dr_hue
  lea rcx, [entry]
  mov r8d, 19
  mov r9d, C_HUE
  call at_left
  or ecx, -1
  call dr_hue
.plain:
  PAD line, entry, 12, 0
  CUT l, cell, line, 34
  PICTURE_IN cell, edi, 34
  SKIP l, line, 12
  MIDDLE line, line, 0, 36
  CUT t, cell, line, 20
  mov edi, T_BODY
  mov eax, T_BOLD
  test r12d, r12d
  cmovnz edi, eax
  lea rax, [rbx + set_t.name]
  TEXT cell, edi, C_TX, rax
  mov ecx, esi
  call mach_word                                  ; -> rax = how it is, edx = its dot's colour, C_NONE: none
  mov rdi, rax
  cmp edx, C_NONE
  je .nodot
  lea rcx, [line]
  call k_dot
.nodot:
  TEXT line, T_SMALL, C_TX2, rdi
FNEND

; list_chosen(ecx = a machine) -> eax = 1: it is the one that the window in front is about
list_chosen:
  mov rax, [fr_now]
  mov edx, [rax + frame_t.front]
  mov edx, [rax + frame_t.tabs + rdx * 4]
  xor eax, eax
  test edx, edx                                   ; TAB_LIB: what is chosen in the list
  jnz .tab
  cmp [lib_view], edx
  jne .out
  cmp ecx, [lib_sel]
  sete al
.out:
  ret
.tab:
  movzx edx, dl
  cmp ecx, edx
  sete al
  ret

; mach_word(ecx = a machine) -> rax = how it is, in two words, edx = the colour of its dot, or C_NONE
FN mach_word, 32, rbx, rsi
  mov esi, ecx
  MACH rbx, ecx
  LEAW rax, "Off"
  mov edx, C_NONE
  cmp dword [rbx + mach_t.state], M_OFF
  je .off
  LEAW rax, "Starting"
  mov edx, C_WARN
  cmp dword [rbx + mach_t.up], 0
  jne .up
  cmp dword [rbx + mach_t.state], M_START
  je .out
  call GetTickCount64
  sub rax, [rbx + mach_t.since]
  cmp rax, 90000
  mov edx, C_WARN
  LEAW rax, "Starting"
  jb .out
  LEAW rax, "In the PROM's menu"
  jmp .out
.off:
  cmp dword [rbx + mach_t.code], 0
  je .out
  LEAW rax, "Stopped by an error"
  mov edx, C_BAD
  jmp .out
.up:
  LEAW rax, "Shutting down"
  mov edx, C_WARN
  cmp dword [rbx + mach_t.stop_was], PS_ASKED
  je .out
  mov ecx, esi
  call tab_place
  mov edx, C_OK
  mov ecx, eax
  LEAW rax, "IRIX is running"
  cmp ecx, IN_MAIN
  je .out
  LEAW rax, "In its own window"
  ja .out
  LEAW rax, "Running, no window"
.out:
FNEND

; ── the Library tab ───────────────────────────────────────────────────────────────────────────
; page_paint(rcx = box_t)
FN page_paint, 32, rbx, rsi
  BOXCOPY page, rcx
  mov rsi, [fr_now]
  mov eax, [lib_view]
  cmp eax, LIB_PROMS
  je .proms
  ja .prefs
  mov ecx, [lib_sel]
  test ecx, ecx
  js .first
  call mach_page
  OUT
.first:
  call first_page
  OUT
.proms:
  lea rcx, [page]
  call proms_paint
  OUT
.prefs:
  call prefs_page
FNEND

; ── a machine's page ──────────────────────────────────────────────────────────────────────────
; mach_page(ecx = a machine): in page
FN mach_page, 32 + 16, rbx, rsi, rdi, r12, r13, r14
  mov esi, ecx
  MACH rbx, ecx
  mov rcx, rbx
  call pic_of
  mov edi, eax
  mov ecx, edi
  call dr_hue
  BOXCOPY part, page
  lea rcx, [page]
  xor edx, edx
  call sc_begin
  PAD page, page, 32, 0
  SKIP t, page, 26
  ; its name, how it is, and what can be done with it
  CUT t, head, page, 56
  MIDDLE row, head, 0, 34
  mov eax, esi
  shl eax, 16
  or eax, CMD_MORE
  CUTBUTTON r, row, "More", IC_MORE | K_ICON, eax
  cmp dword [rbx + mach_t.state], M_OFF
  jne .runs
  mov eax, esi
  shl eax, 16
  or eax, CMD_SETTINGS
  CUTBUTTON r, row, "Settings", IC_GEAR, eax
  mov eax, esi
  shl eax, 16
  or eax, CMD_START
  CUTBUTTON r, row, "Start", IC_PLAY | K_ACC, eax
  jmp .name
.runs:
  mov eax, esi
  shl eax, 16
  or eax, CMD_SETTINGS
  CUTBUTTON r, row, "Settings", IC_GEAR | K_ICON, eax
  mov eax, esi
  shl eax, 16
  or eax, CMD_STOP
  CUTBUTTON r, row, "Shut down", IC_POWER, eax
  mov ecx, esi
  call tab_place
  cmp eax, IN_OWN
  jne .showscreen
  mov eax, esi
  shl eax, 16
  or eax, CMD_DOCK
  CUTBUTTON r, row, "Bring back", IC_IN, eax
  mov eax, esi
  shl eax, 16
  or eax, CMD_SHOW
  CUTBUTTON r, row, "Show window", IC_MONITOR | K_ACC, eax
  jmp .name
.showscreen:
  mov eax, esi
  shl eax, 16
  or eax, CMD_SHOW
  CUTBUTTON r, row, "Show screen", IC_MONITOR | K_ACC, eax
.name:
  mov eax, [row + box_t.r]
  mov [head + box_t.r], eax
  CUT l, cell, head, 52
  PICTURE_IN cell, edi, 52
  SKIP l, head, 16
  CUT t, cell, head, 34
  lea rax, [rbx + set_t.name]
  TEXT cell, T_H26, C_TX, rax
  SKIP t, head, 2
  mov ecx, esi
  call mach_word
  mov r12, rax
  cmp edx, C_NONE
  je .state
  lea rcx, [head]
  call k_dot
  SKIP l, head, 2
.state:
  mov ecx, esi
  mov rdx, r12
  call mach_tell
  TEXT head, T_BODY, C_TX2, rax
  ; its page's parts
  SKIP t, page, 14
  CUT t, head, page, 39
  CUT b, cell, head, 1
  FILL cell, C_LINE
  xor r12d, r12d
.tab:
  lea rax, [parts]
  mov r13, [rax + r12 * 8]
  mov r14d, T_BODY
  mov eax, T_BOLD
  cmp r12d, [lib_part]
  cmove r14d, eax
  mov rcx, r13
  mov edx, T_BOLD
  call tx_width
  CUTP l, cell, head, eax
  ZONE cell, ID(PART, r12d), 0
  mov ecx, C_TX2
  mov edx, C_TX
  test eax, IS_HOT
  cmovnz ecx, edx
  cmp r12d, [lib_part]
  cmove ecx, edx
  mov [rsp + 40], ecx
  mov edx, eax
  and edx, IS_FOCUS
  OVER cell, edx, 4
  TEXT cell, r14d, [rsp + 40], r13
  cmp r12d, [lib_part]
  jne .tabnext
  SKIP b, cell, 2
  CUT b, cell, cell, 3
  MIDDLE cell, cell, 18, 0
  FILL cell, C_HUE, 2
.tabnext:
  SKIP l, head, 26
  inc r12d
  cmp r12d, 3
  jb .tab
  SKIP t, page, 16
  ; what is left of the window for the part: at least as high as it needs
  mov eax, [part + box_t.b]
  PX ecx, 28
  sub eax, ecx
  mov [part + box_t.b], eax
  mov ecx, esi
  mov eax, [lib_part]
  cmp eax, 1
  jb .overview
  je .files
  call mach_log
  jmp .end
.files:
  call mach_files
  jmp .end
.overview:
  call mach_overview
.end:
  SKIP t, page, 28
  lea rcx, [page]
  call sc_end
FNEND
section .rdata
align 8, db 0
parts:    ADDRS w_overview, w_files, w_log
WSTR w_overview, "Overview"
WSTR w_files,    "Files"
WSTR w_log,      "Log"
section .text

; mach_tell(ecx = a machine, rdx = mach_word's text) -> rax = how it is, in a sentence
FN mach_tell, 32, rbx, rsi
  mov rsi, rdx
  mov ebx, ecx
  MACH rcx, ebx
  cmp dword [rcx + mach_t.state], M_OFF
  je .off
  cmp dword [rcx + mach_t.up], 0
  je .word
  cmp dword [rcx + mach_t.stop_was], PS_ASKED
  je .word
  mov ecx, ebx
  call tab_place
  mov ecx, eax
  LEAW rax, "Running without a window"
  jecxz .out
  LEAW rax, "Running in a window of its own"
  cmp ecx, IN_OWN
  je .out
  MACH rcx, ebx
  call tell_since
  jmp .out
.word:
  mov rax, rsi
  OUT
.off:
  cmp dword [rcx + mach_t.code], 0
  jne .word
  call tell_last
.out:
FNEND

; mach_overview(ecx = a machine): its screen, its processors, what it has, its notes: page's part
FN mach_overview, 32 + 16, rbx, rsi, rdi, r12, r13, r14
  mov esi, ecx
  MACH rbx, ecx
  mov eax, [page + box_t.r]
  sub eax, [page + box_t.l]
  mov r12d, eax                                   ; the width there is
  mov r13d, [part + box_t.b]
  sub r13d, [page + box_t.t]                      ; the height
  PX ecx, 890
  cmp eax, ecx
  jge .two
  ; one column: all below each other
  BOXCOPY left, page
  mov r14d, r12d
  PX ecx, 640
  cmp r14d, ecx
  cmovg r14d, ecx
  mov eax, [left + box_t.l]
  add eax, r14d
  mov [left + box_t.r], eax
  mov ecx, esi
  mov edx, r14d
  call mach_screen
  SKIP t, left, 12
  CUT t, low, left, 118
  mov ecx, esi
  call mach_low
  SKIP t, left, 12
  mov ecx, esi
  call mach_hardware
  SKIP t, left, 12
  CUT t, low, left, 118
  mov ecx, esi
  call mach_notes
  BOXCOPY page, left
  OUT
.two:                                             ; the screen's column: as wide as the height allows, from 540 to 60 in 100
  mov eax, r13d
  PX ecx, 40 + 2 + 12 + 92
  sub eax, ecx
  imul eax, eax, 5
  sar eax, 2                                      ; (5 : 4)
  imul ecx, r12d, 57
  push rax
  mov eax, ecx
  xor edx, edx
  mov ecx, 100
  div ecx
  mov ecx, eax
  pop rax
  cmp eax, ecx
  cmovg eax, ecx
  PX ecx, 540
  cmp eax, ecx
  cmovl eax, ecx
  mov r14d, eax
  BOXCOPY right, page
  CUTP l, left, right, r14d
  SKIP l, right, 20
  mov ecx, esi
  mov edx, r14d
  call mach_screen
  SKIP t, left, 12
  ; the lower card fills the rest, and is at least 92 high
  mov eax, [part + box_t.b]
  sub eax, [left + box_t.t]
  PX ecx, 92
  cmp eax, ecx
  cmovl eax, ecx
  CUTP t, low, left, eax
  mov ecx, esi
  call mach_low
  mov r14d, [left + box_t.t]                      ; how far down the columns go
  BOXCOPY left, right
  mov ecx, esi
  call mach_hardware
  SKIP t, left, 12
  mov eax, r14d
  sub eax, [left + box_t.t]
  PX ecx, 92
  cmp eax, ecx
  cmovl eax, ecx
  CUTP t, low, left, eax
  mov ecx, esi
  call mach_notes
  mov eax, [left + box_t.t]
  cmp eax, r14d
  cmovl eax, r14d
  mov [page + box_t.t], eax
FNEND

; mach_screen(ecx = a machine, edx = how wide, pixels): the card with its screen, from left's top
FN mach_screen, 32, rbx, rsi, rdi, r12
  mov esi, ecx
  MACH rbx, ecx
  sub edx, 2
  lea eax, [rdx * 4]                              ; (5 : 4, as SGI's monitors)
  xor edx, edx
  mov ecx, 5
  div ecx
  PX ecx, 42
  add eax, ecx
  CUTP t, shot, left, eax
  lea rcx, [shot]
  call k_card
  PAD shot, shot, 1, 1
  CUT b, line, shot, 40
  lea rcx, [shot]
  mov edx, 0xff000000
  mov r8d, 6 | SQUARE_BL | SQUARE_BR
  xor r9d, r9d
  call d_box
  ; its last picture, in its own shape
  mov ecx, esi
  call mach_image
  mov rdi, rax
  test rax, rax
  jz .noimage
  BOXCOPY cell, shot
  lea rcx, [cell]
  mov edx, [rbx + mach_t.iw]
  mov r8d, [rbx + mach_t.ih]
  call box_shape
  cmp dword [rbx + mach_t.state], M_OFF
  jne .bright
  mov dword [v_fade], 102
.bright:
  lea rcx, [cell]
  mov rdx, rdi
  xor r8d, r8d
  call d_image
  mov dword [v_fade], 256
.noimage:
  PAD line, line, 14, 0
  cmp dword [rbx + mach_t.state], M_OFF
  jne .running
  MIDDLE cell, shot, 76, 76
  ZONE cell, ID(START, esi), Z_NOKEYS
  mov r12d, eax
  FILL cell, C_ACC, 38
  OVER cell, r12d, 38
  ICON_IN cell, IC_PLAY, 36, C_ACCTX
  LEAW rax, "Its screen when it was last used"
  test rdi, rdi
  jnz .say
  LEAW rax, "It has no display: its console is a tab of its own"
  cmp dword [rbx + set_t.bare], 0
  jne .say
  LEAW rax, "There is no picture of its last use"
  cmp word [rbx + set_t.last], 0
  jne .say
  LEAW rax, "It hasn't been started yet"
.say:
  TEXT line, T_SMALL, C_TX2, rax
  OUT
.running:
  MIDDLE row, line, 0, 34
  add dword [row + box_t.r], 8
  mov eax, esi
  shl eax, 16
  or eax, CMD_FULL
  CUTBUTTON r, row, "Full screen", IC_FULL | K_BARE | K_ICON, eax
  mov eax, esi
  shl eax, 16
  or eax, CMD_PICTURE
  CUTBUTTON r, row, "Take a picture", IC_CAMERA | K_BARE | K_ICON, eax
  mov ecx, esi
  call mach_size_text
  TEXT line, T_SMALL, C_TX2, rax
  add eax, [line + box_t.l]
  mov [line + box_t.l], eax
  SKIP l, line, 18
  mov ecx, esi
  call mach_fps_text
  TEXT line, T_SMALL, C_TX2, rax
FNEND

; box_shape(rcx = box_t, edx, r8d = a picture's width and height): the largest box of that shape in its middle
box_shape:
  mov r9d, [rcx + box_t.r]
  sub r9d, [rcx + box_t.l]                        ; its width
  mov r10d, [rcx + box_t.b]
  sub r10d, [rcx + box_t.t]                       ; and height
  mov r11d, edx
  test r8d, r8d
  jz .out
  test r11d, r11d
  jz .out
  mov eax, r9d
  imul eax, r8d
  xor edx, edx
  div r11d                                        ; as wide as the box: so high
  cmp eax, r10d
  jle .wide
  mov eax, r10d
  imul eax, r11d
  xor edx, edx
  div r8d
  sub r9d, eax
  sar r9d, 1
  add [rcx + box_t.l], r9d
  add eax, [rcx + box_t.l]
  mov [rcx + box_t.r], eax
  ret
.wide:
  sub r10d, eax
  sar r10d, 1
  add [rcx + box_t.t], r10d
  add eax, [rcx + box_t.t]
  mov [rcx + box_t.b], eax
.out:
  ret

; mach_low(ecx = a machine): the card below its screen, in low: its folder, or how busy its processors are
FN mach_low, 32, rbx, rsi, rdi
  mov esi, ecx
  MACH rbx, ecx
  lea rcx, [low]
  call k_card
  PAD low, low, 14, 12
  cmp dword [rbx + mach_t.state], M_OFF
  jne .busy
  MIDDLE row, low, 0, 34
  mov eax, esi
  shl eax, 16
  or eax, CMD_OPENDIR
  CUTBUTTON r, row, "Open folder", IC_FOLDER, eax
  mov eax, [row + box_t.r]
  mov [low + box_t.r], eax
  MIDDLE low, low, 0, 64
  CUT t, cell, low, 20
  TEXT cell, T_BOLD, C_TX, "Files"
  SKIP t, low, 4
  CUT t, cell, low, 20
  lea rcx, [rbx + mach_t.folder]
  call short_path
  TEXT cell, T_BODY, C_TX2, rax
  cmp qword [rbx + mach_t.bytes], 0               ; (it has no disk)
  jle .nobytes
  SKIP t, low, 4
  S_NEW
  mov rcx, [rbx + mach_t.bytes]
  call s_gb
  S_ADD " on this PC"
  S_END
  TEXT low, T_SMALL, C_TX2, rax
.nobytes:
  OUT
.busy:
  CUT t, cell, low, 20
  LEAW rax, "Processor"
  LEAW rcx, "Processors"
  cmp dword [rbx + set_t.cpus], 1
  cmovne rax, rcx
  TEXT cell, T_BOLD, C_TX, rax
  xor eax, eax                                    ; their mean
  xor ecx, ecx
.sum:
  movzx edx, byte [rbx + mach_t.load + rcx]
  add eax, edx
  inc ecx
  cmp ecx, [rbx + set_t.cpus]
  jb .sum
  xor edx, edx
  div ecx
  mov edi, eax
  S_NEW
  S_NUM edi
  S_ADD "% busy"
  S_END
  TEXT cell, T_SMALL | T_RIGHT, C_TX2, rax
  SKIP t, low, 10
  mov eax, [low + box_t.b]                        ; the bars: 58 high at the most, at its foot
  sub eax, [low + box_t.t]
  PX ecx, 58
  cmp eax, ecx
  cmovg eax, ecx
  CUTP b, low, low, eax
  mov eax, [rbx + set_t.cpus]                     ; up to 8: 44 wide each
  cmp eax, 8
  ja .bars
  imul eax, eax, 49
  sub eax, 5
  CUT l, low, low, eax
.bars:
  lea rcx, [low]
  lea rdx, [rbx + mach_t.load]
  mov r8d, [rbx + set_t.cpus]
  mov r9d, 5
  call k_bars
FNEND

; short_path(rcx = a path) -> rax = it, from "Documents" on when it is there
FN short_path, 32 + 16, rbx
  mov rbx, rcx
.letter:
  cmp word [rcx], 0
  je .whole
  cmp word [rcx], '\'
  jne .next
  mov [rsp + 32], rcx
  add rcx, 2
  LEAW rdx, "Documents\"
  call w_begins
  mov rcx, [rsp + 32]
  test rax, rax
  jz .next
  lea rax, [rcx + 2]
  OUT
.next:
  add rcx, 2
  jmp .letter
.whole:
  mov rax, rbx
FNEND

; mach_hardware(ecx = a machine): what it has, a line each, from left's top; a click opens its settings there
FN mach_hardware, 32, rbx, rsi, rdi, r12, r13
  mov esi, ecx
  MACH rbx, ecx
  ; how many lines
  mov edi, 6                                      ; processors, memory, graphics, desktop, network, shared folders
  add edi, [rbx + set_t.disks_n]
  cmp dword [rbx + set_t.model], MODEL_ONYX4
  jb .nosound
  inc edi
.nosound:
  PX eax, 41                                      ; (whole pixels a line)
  imul eax, edi
  PX ecx, 1
  lea eax, [rax + rcx * 2]
  CUTP t, low, left, eax
  lea rcx, [low]
  call k_card
  PAD low, low, 1, 1
  and dword [hw_line], 0
  mov rcx, rbx
  call tell_cpus
  LEAW r8, "Processor"
  LEAW rcx, "Processors"
  cmp dword [rbx + set_t.cpus], 1
  cmovne r8, rcx
  mov ecx, IC_CHIP
  xor edx, edx
  call .line
  mov rcx, rbx
  call tell_mem
  LEAW r8, "Memory"
  mov ecx, IC_MEMORY
  xor edx, edx
  call .line
  mov rcx, rbx
  call tell_graphics
  LEAW r8, "Graphics"
  mov ecx, IC_CUBE
  mov edx, 1
  call .line
  mov rcx, rbx
  call tell_desktop
  LEAW r8, "Desktop"
  mov ecx, IC_SIZE
  mov edx, 1
  call .line
  xor r12d, r12d
.disk:
  cmp r12d, [rbx + set_t.disks_n]
  jae .disks
  imul r13d, r12d, disk_t_size
  lea r13, [rbx + r13 + set_t.disks]
  mov rcx, r13
  lea rdx, [rbx + mach_t.folder]
  call tell_disk
  mov rdi, rax
  S_NEW
  cmp dword [r13 + disk_t.cd], 0
  je .hdd
  S_ADD "CD-ROM "
  jmp .unit
.hdd:
  S_ADD "Disk "
.unit:
  mov ecx, [r13 + disk_t.unit]
  call unit_text
  S_END
  mov r8, rax
  mov rax, rdi
  mov ecx, IC_HDD
  mov edx, IC_DISC
  cmp dword [r13 + disk_t.cd], 0
  cmovne ecx, edx
  mov edx, 2
  call .line
  inc r12d
  jmp .disk
.disks:
  mov rcx, rbx
  call tell_network
  LEAW r8, "Network"
  mov ecx, IC_NET
  mov edx, 3
  call .line
  cmp dword [rbx + set_t.model], MODEL_ONYX4
  jb .sounded
  mov rcx, rbx
  call tell_sound
  LEAW r8, "Sound"
  mov ecx, IC_SOUND
  mov edx, 4
  call .line
.sounded:
  mov rcx, rbx
  call tell_shares
  LEAW r8, "Shared folders"
  mov ecx, IC_SHARED
  mov edx, 5
  call .line
  OUT
; one: ecx = icon, r8 = what, rax = which, edx = the settings' page about it
.line:
  push r12
  push r13
  push r14
  sub rsp, 48
  mov r12d, ecx
  mov r13, r8
  mov r14, rax
  mov [rsp + 32], edx
  PX eax, 41
  CUTP t, row, low, eax
  inc dword [hw_line]
  cmp dword [hw_line], 1
  je .noline
  CUT t, cell, row, 1
  FILL cell, C_LINE
.noline:
  mov edx, [hw_line]                              ; (each line has an id of its own: only one lights up)
  shl edx, 4
  or edx, [rsp + 32]
  shl edx, 8
  or edx, esi
  shl edx, 16
  or edx, CMD_SETTINGS
  ZONE row, edx, 0
  OVER row, eax, 4
  PAD row, row, 14, 0
  CUT l, cell, row, 19
  ICON_IN cell, r12d, 19, C_TX2
  SKIP l, row, 12
  CUT l, cell, row, 108
  TEXT cell, T_BODY, C_TX, r13
  SKIP l, row, 12
  CUT r, cell, row, 14
  ICON_IN cell, IC_RIGHT, 14, C_TX3
  SKIP r, row, 8
  TEXT row, T_BODY, C_TX2, r14
  add rsp, 48
  pop r14
  pop r13
  pop r12
  ret
FNEND
section .bss
hw_line: resd 1                                   ; how many lines of a card are drawn already
section .text

; mach_notes(ecx = a machine): its notes, in low
FN mach_notes, 32 + 16, rbx, rsi
  mov esi, ecx
  MACH rbx, ecx
  lea rcx, [low]
  call k_card
  lea rcx, [low]
  mov edx, esi
  or edx, 7 << 8                                  ; (the settings' page "Name and notes")
  shl edx, 16
  or edx, CMD_SETTINGS
  ZONE rcx, edx, Z_NOKEYS
  PAD low, low, 14, 12
  CUT t, cell, low, 20
  TEXT cell, T_BOLD, C_TX, "Notes"
  SKIP t, low, 6
  lea rax, [rbx + set_t.notes]
  mov esi, C_TX2
  cmp word [rax], 0
  jne .text
  LEAW rax, "None"
  mov esi, C_TX3
.text:
  mov [rsp + 40], rax
  lea rcx, [low]
  call d_clip
  xchg rax, [rsp + 40]
  TEXT low, T_BODY | T_WRAP, esi, rax
  mov rax, [rsp + 40]
  mov [clip_now], rax
FNEND

; mach_files(ecx = a machine): its files, a line each: page's part
FN mach_files, 32 + 16, rbx, rsi, rdi, r12
  mov esi, ecx
  MACH rbx, ecx
  CUT t, head, page, 34
  mov eax, esi
  shl eax, 16
  or eax, CMD_OPENDIR
  CUTBUTTON r, head, "Open folder", IC_FOLDER, eax
  S_NEW
  lea rcx, [rbx + mach_t.folder]
  call short_path
  S_ADD rax
  cmp qword [rbx + mach_t.bytes], 0
  jle .nobytes
  S_ADD ", "
  mov rcx, [rbx + mach_t.bytes]
  call s_gb
  S_ADD " on this PC"
.nobytes:
  S_END
  TEXT head, T_BODY, C_TX2, rax
  SKIP t, page, 12
  ; the lines: a card around them all
  mov edi, 2                                      ; its settings, its NVRAM
  add edi, [rbx + set_t.disks_n]
  add edi, [rbx + set_t.shares_n]
  PX eax, 57
  imul eax, edi
  PX ecx, 1
  lea eax, [rax + rcx * 2]
  CUTP t, low, page, eax
  lea rcx, [low]
  call k_card
  PAD low, low, 1, 1
  and dword [hw_line], 0
  xor r12d, r12d
.disk:
  cmp r12d, [rbx + set_t.disks_n]
  jae .own
  imul edi, r12d, disk_t_size
  lea rdi, [rbx + rdi + set_t.disks]
  S_NEW
  mov ecx, IC_HDD
  mov eax, IC_DISC
  cmp dword [rdi + disk_t.cd], 0
  cmovne ecx, eax
  mov [rsp + 40], ecx
  jne .cd
  S_ADD "Disk "
  jmp .unit
.cd:
  S_ADD "CD-ROM drive "
.unit:
  mov ecx, [rdi + disk_t.unit]
  call unit_text
  S_END
  mov rdx, rax
  lea r8, [rdi + disk_t.path]
  mov ecx, [rsp + 40]
  call .file
  inc r12d
  jmp .disk
.own:
  LEAW rdx, "Its NVRAM: the PROM's settings, and its Ethernet address"
  lea r8, [rbx + set_t.nvram]
  cmp word [r8], 0
  jne .nvram
  LEAW r8, "nvram.bin"
.nvram:
  mov ecx, IC_CHIP
  call .file
  LEAW rdx, "Its settings, a text file"
  LEAW r8, "machine.txt"
  mov ecx, IC_NOTE
  call .file
  xor r12d, r12d
.share:
  cmp r12d, [rbx + set_t.shares_n]
  jae .out
  imul edi, r12d, share_t_size
  lea rdi, [rbx + rdi + set_t.shares]
  LEAW rdx, "Shared with IRIX, which can change what is in it"
  LEAW rax, "Shared with IRIX, which can only read it"
  cmp dword [rdi + share_t.ro], 0
  cmovne rdx, rax
  lea r8, [rdi + share_t.path]
  mov ecx, IC_SHARED
  call .file
  inc r12d
  jmp .share
.out:
  OUT
; one: ecx = icon, rdx = what it is, r8 = its path, as the settings have it
.file:
  push r12
  push r13
  push r14
  sub rsp, 32
  mov r12d, ecx
  mov r13, rdx
  mov r14, r8
  PX eax, 57
  CUTP t, row, low, eax
  inc dword [hw_line]
  cmp dword [hw_line], 1
  je .noline
  CUT t, cell, row, 1
  FILL cell, C_LINE
.noline:
  PAD row, row, 16, 0
  CUT l, cell, row, 20
  ICON_IN cell, r12d, 20, C_TX
  SKIP l, row, 16
  CUT r, line, row, 130
  MIDDLE row, row, 0, 37
  CUT t, cell, row, 20
  cmp word [r14], 0
  jne .path
  TEXT cell, T_BODY, C_TX2, "Empty"
  jmp .what
.path:
  TEXT cell, T_BODY, C_TX, r14
  lea rcx, [path_tmp]
  lea rdx, [rbx + mach_t.folder]
  mov r8, r14
  call path_whole
  lea rcx, [path_tmp]
  call file_there
  mov ecx, eax
  LEAW rax, "Not there"
  mov r9d, C_BAD
  jecxz .size
  cmp ecx, 2
  je .what                                        ; (a folder has no size)
  lea rcx, [path_tmp]
  call file_bytes
  mov r14, rax
  S_NEW
  mov rcx, r14
  call s_gb
  S_END
  mov r9d, C_TX2
.size:
  mov rdx, rax
  lea rcx, [line]
  mov r8d, T_BODY | T_RIGHT
  call d_text
.what:
  SKIP t, row, 1
  TEXT row, T_SMALL, C_TX2, r13
  add rsp, 32
  pop r14
  pop r13
  pop r12
  ret
FNEND
section .bss
alignb 8
path_tmp:  resw PATHS
log_text:  resq 1                                 ; a machine's log, as text,
log_from:  resq 1                                 ;   its last lines,
log_time:  resq 1                                 ;   its file's time,
log_mach:  resd 1                                 ;   whose it is, and 1
log_lines: resd 1
section .text

LOG_LINES equ 400                                 ; the most that are shown

; log_row(rdi = where a row of the log begins, eax = 1: in the middle of a line, r13d = how many
; letters a row takes, two fewer there) -> rsi = its text, rdx = its end (the letter there isn't in
; it), rdi and eax = the same of the next one.  A line that is too long goes on behind its last
; blank that fits
log_row:
  lea ecx, [rax * 2]
  sub ecx, r13d
  mov rsi, rdi
  xor r8d, r8d
.letter:
  mov rdx, rdi
  movzx eax, word [rdi]
  test eax, eax
  jz .ret
  add rdi, 2
  cmp eax, 10
  je .line
  cmp eax, ' '
  cmove r8, rdx
  inc ecx
  jle .letter
  mov eax, 1
  mov rdi, rdx
  test r8, r8
  jz .ret                                         ; (one long word)
  mov rdx, r8
  lea rdi, [r8 + 2]
  ret
.line:
  xor eax, eax
.ret:
  ret

; mach_log(ecx = a machine): what B2R said when it ran last: page's part
FN mach_log, 32 + 16, rbx, rsi, rdi, r12, r13, r14
  mov esi, ecx
  MACH rbx, ecx
  CUT t, head, page, 34
  mov eax, esi
  shl eax, 16
  or eax, CMD_COPYLOG
  CUTBUTTON r, head, "Copy all", IC_COPY, eax
  LEAW rax, "What B2R said about this machine when it ran last"
  LEAW rcx, "What B2R has said since this machine was started"
  cmp dword [rbx + mach_t.state], M_OFF
  cmovne rax, rcx
  TEXT head, T_BODY, C_TX2, rax
  SKIP t, page, 12
  mov ecx, esi
  call log_read
  mov edx, T_MONO                                 ; how many letters a row takes: the page's width without the card's edges
  call tx_64
  lea ecx, [rax + 1]                              ; (never 0)
  shr eax, 5
  mov r14d, eax                                   ; two letters
  PX eax, 32
  neg eax
  add eax, [page + box_t.r]
  sub eax, [page + box_t.l]
  shl eax, 6
  xor edx, edx
  div ecx
  mov ecx, 8                                      ; (some at least, or a row would take none)
  cmp eax, ecx
  cmovb eax, ecx
  mov r13d, eax
  xor r12d, r12d                                  ; how many rows there are
  xor eax, eax
  mov rdi, [log_from]
  cmp [log_lines], eax
  je .counted
.count:
  call log_row
  inc r12d
  cmp word [rdi], 0
  jne .count
.counted:
  mov eax, 3
  cmp eax, r12d
  cmovb eax, r12d
  imul eax, eax, 20
  add eax, 24
  CUT t, low, page, eax
  lea rcx, [low]
  call k_card
  PAD low, low, 16, 12
  xor ebx, ebx
  mov rdi, [log_from]
  test r12d, r12d
  jnz .row
  TEXT low, T_BODY | T_CENTRE, C_TX3, "Nothing yet"
  OUT
.row:
  CUT t, row, low, 20
  mov eax, ebx                                    ; (1: in the middle of a line, and a little to the right)
  imul ebx, r14d
  add [row + box_t.l], ebx
  call log_row
  mov ebx, eax
  mov eax, [row + box_t.b]                        ; (only what is seen)
  movsx ecx, word [clip_now + 2]
  cmp eax, ecx
  jle .next
  mov eax, [row + box_t.t]
  movsx ecx, word [clip_now + 6]
  cmp eax, ecx
  jge .next
  mov r12, rdx                                    ; (cut out for as long as it is drawn)
  mov ax, [rdx]
  mov [rsp + 32], ax
  mov word [rdx], 0
  TEXT row, T_MONO, C_TX2, rsi
  mov ax, [rsp + 32]
  mov [r12], ax
.next:
  cmp word [rdi], 0
  jne .row
FNEND

; log_read(ecx = a machine): its log.txt, when it isn't that one that is there already
FN log_read, 32, rbx, rsi, rdi
  mov esi, ecx
  MACH rbx, ecx
  lea rcx, [path_tmp]
  lea rdx, [rbx + mach_t.folder]
  LEAW r8, "log.txt"
  call path_join
  lea rcx, [path_tmp]
  call file_bytes
  mov rdi, rdx
  lea eax, [rsi + 1]
  cmp eax, [log_mach]
  jne .read
  cmp rdi, [log_time]
  je .out
.read:
  mov [log_mach], eax
  mov [log_time], rdi
  mov rcx, [log_text]
  test rcx, rcx
  jz .none
  call os_vfree
.none:
  and dword [log_lines], 0
  lea rcx, [path_tmp]
  call file_text
  mov [log_text], rax
  test rax, rax
  jz .out
  mov rdi, rax                                    ; its end, without the last line's
.toend:
  cmp word [rdi], 0
  je .back
  cmp word [rdi], 13                              ; (Windows' line ends: a blank)
  jne .on
  mov word [rdi], ' '
.on:
  add rdi, 2
  jmp .toend
.back:
  cmp rdi, rax
  je .out
  cmp word [rdi - 2], 10
  jne .count
  sub rdi, 2
  mov word [rdi], 0
.count:
  mov ecx, 1
.up:
  cmp rdi, rax
  je .top
  cmp word [rdi - 2], 10
  jne .notyet
  cmp ecx, LOG_LINES
  je .top
  inc ecx
.notyet:
  sub rdi, 2
  jmp .up
.top:
  mov [log_from], rdi
  mov [log_lines], ecx
.out:
FNEND
extern os_vfree

; ── no machines yet ───────────────────────────────────────────────────────────────────────────
FN first_page, 32, rbx, rsi
  PAD page, page, 32, 28
  CUT b, low, page, 64
  ; the PROM files' card
  lea rcx, [low]
  call k_card
  PAD low, low, 16, 0
  CUT l, cell, low, 20
  ICON_IN cell, IC_PROM, 20, C_TX
  SKIP l, low, 14
  MIDDLE row, low, 0, 34
  CUTBUTTON r, row, "Add files", IC_PLUS, ID(ADDPROMS, 0)
  mov eax, [row + box_t.r]
  mov [low + box_t.r], eax
  MIDDLE low, low, 0, 36
  CUT t, cell, low, 20
  call proms_none                                 ; -> rax = how many there are, in words
  TEXT cell, T_BODY, C_TX, rax
  TEXT low, T_SMALL, C_TX2, "Drop them on this window, in any order: B2R recognizes them by their contents."
  ; the three kinds, what this is, and how to begin: in the middle of the rest
  MIDDLE page, page, 0, 116 + 26 + 36 + 8 + 63 + 26 + 34
  CUT t, head, page, 116
  MIDDLE head, head, 92 + 14 + 116 + 14 + 92, 0
  CUT l, cell, head, 92
  SKIP t, cell, 24
  PICTURE_IN cell, PIC_POWER, 92
  SKIP l, head, 14
  CUT l, cell, head, 116
  PICTURE_IN cell, PIC_ONYX + PIC_RACK, 116
  SKIP l, head, 14
  SKIP t, head, 24
  PICTURE_IN head, PIC_CRIMSON, 92
  SKIP t, page, 26
  CUT t, cell, page, 36
  TEXT cell, T_H28 | T_CENTRE, C_TX, "No machines yet"
  SKIP t, page, 8
  CUT t, row, page, 63
  mov ebx, 3                                      ; (its lines, each in the middle)
  lea rsi, [about]
.line:
  CUT t, cell, row, 21
  mov rax, [rsi]
  TEXT cell, T_PARA | T_CENTRE, C_TX2, rax
  add rsi, 8
  dec ebx
  jnz .line
  SKIP t, page, 26
  LEAW rdx, "New machine"
  mov r8d, IC_PLUS | K_ACC
  call k_button_w
  mov ebx, eax
  LEAW rdx, "Open a machine"
  mov r8d, IC_FOLDER
  call k_button_w
  add ebx, eax
  PX eax, 8
  add ebx, eax
  mov eax, [page + box_t.l]
  add eax, [page + box_t.r]
  sub eax, ebx
  sar eax, 1
  mov [page + box_t.l], eax
  CUTBUTTON l, page, "New machine", IC_PLUS | K_ACC, ID(NEW, 0)
  CUTBUTTON l, page, "Open a machine", IC_FOLDER, ID(OPEN, 0)
FNEND
section .rdata
align 8, db 0
about: ADDRS w_about1, w_about2, w_about3
WSTR w_about1, "Back2Reality runs Silicon Graphics' POWER Series, Crimson and Onyx"
WSTR w_about2, "with RealityEngine graphics. A new machine needs its PROM files,"
WSTR w_about3, "and IRIX on CD or on a disk image."
section .text

; ── preferences ───────────────────────────────────────────────────────────────────────────────
FN prefs_page, 32
  lea rcx, [page]
  xor edx, edx
  call sc_begin
  PAD page, page, 32, 0
  SKIP t, page, 26
  CUT t, head, page, 34
  TEXT head, T_H26, C_TX, "Preferences"
  SKIP t, page, 18
  lea rcx, [page]
  mov edx, IC_SIZE
  LEAW r8, "Colors"
  LEAW r9, "Of B2R's windows; IRIX has its own"
  call k_row
  lea rcx, [k_ctl]
  lea rdx, [colours]
  mov r8d, [lib_theme]
  mov r9d, ID(COLOURS, 0)
  call k_segs
  lea rcx, [page]
  mov edx, IC_LIBRARY
  LEAW r8, "Library"
  lea r9, [lib_dir]
  call k_row
  MIDDLE row, k_ctl, 0, 34
  CUTBUTTON r, row, "Open folder", IC_FOLDER, ID(LIBDIR, 0)
  lea rcx, [page]
  mov edx, IC_MONITOR
  LEAW r8, "Machines on other PCs' disks and in other folders"
  LEAW r9, "A machine stays where it is; the library remembers its folder"
  call k_row
  MIDDLE row, k_ctl, 0, 34
  CUTBUTTON r, row, "Open a machine", IC_FOLDER, ID(OPEN, 0)
  SKIP t, page, 16
  CUT t, cell, page, 20
  %strcat VERSION_TEXT "Back2Reality ", B2R_VERSION, ". ", B2R_COPYRIGHT, ", BSD 3-Clause License"
  TEXT cell, T_SMALL, C_TX2, VERSION_TEXT
  SKIP t, page, 28
  lea rcx, [page]
  call sc_end
FNEND
section .rdata
align 8, db 0
colours: ADDRS w_cwin, w_cdark, w_clight, 0
WSTR w_cwin,   "As Windows"
WSTR w_cdark,  "Dark"
WSTR w_clight, "Light"
section .text

; ── what the clicks do ────────────────────────────────────────────────────────────────────────
do_COLOURS:                                       ; (rcx = frame, edx = which)
  mov [lib_theme], edx
  mov [g_theme], edx
  sub rsp, 40
  call fr_theme
  call lib_save
  add rsp, 40
  ret

FN do_PICK, 32, rbx, rsi
  mov rbx, rcx
  mov esi, edx
  cmp r8d, A_RIGHT
  je .menu
  mov [lib_sel], edx
  mov dword [lib_view], LIB_MACH
  MACH rax, edx
  cmp dword [rax + mach_t.state], M_OFF
  je .page
  mov ecx, edx                                    ; it runs: its screen, wherever that is
  call tab_main
  mov ecx, eax
  call tab_show
  OUT
.page:
  call lib_front
  OUT
.menu:
  mov rcx, rbx
  mov edx, esi
  call tab_menu
FNEND

do_PART:
  mov [lib_part], edx
  mov dword [rcx + frame_t.scroll], 0
  ret
do_PROMS:
  mov dword [lib_view], LIB_PROMS
  call proms_said                                 ; (nor does this)
  and dword [rcx + frame_t.scroll], 0
  jmp lib_front
do_PREFS:
  mov dword [lib_view], LIB_PREFS
  and dword [rcx + frame_t.scroll], 0
  jmp lib_front

do_START:
  mov ecx, edx
  jmp mach_start
do_SHOW:
  mov ecx, edx
  call tab_main                                   ; (it needs no stack)
  mov ecx, eax
  jmp tab_show
do_STOP:
  mov ecx, edx
  jmp mach_ask

do_OPENDIR:                                       ; (edx = a machine) its folder, in Windows' Explorer
  MACH rcx, edx
  add rcx, mach_t.folder
  jmp explore
do_LIBDIR:
  lea rcx, [lib_dir]
  jmp explore

; explore(rcx = a folder): Windows' Explorer with it
FN explore, 32 + 32, rbx
  mov rbx, rcx
  lea rcx, [s_shell32]
  call LoadLibraryA
  mov rcx, rax
  lea rdx, [s_execute]
  call GetProcAddress
  test rax, rax
  jz .out
  xor ecx, ecx
  xor edx, edx
  mov r8, rbx
  xor r9d, r9d
  mov [rsp + 32], rcx
  mov qword [rsp + 40], 1                         ; SW_SHOWNORMAL
  call rax
.out:
FNEND
section .rdata
s_shell32: db "shell32.dll", 0
s_execute: db "ShellExecuteW", 0
section .text

do_COPYLOG:                                       ; (edx = a machine)
  mov rcx, [log_text]
  test rcx, rcx
  jnz clip_put
  ret
extern clip_put                                   ; (edit.asm)

do_OPEN:                                          ; a machine that lies in another folder: asked for
FN open_mach, 32, rbx
  mov rcx, [rcx + frame_t.hwnd]
  mov edx, 1                                      ; DP_FOLDER
  LEAW r8, "Open a machine: its folder"
  call dlg_pick
  mov rbx, rax
  test rax, rax
  jz .out
  mov rcx, rax
  call lib_add
  test eax, eax
  js .none
  mov [lib_sel], eax
  mov dword [lib_view], LIB_MACH
  jmp .free
.none:
  LEAW rcx, "There is no machine in that folder"
  LEAW rdx, "A machine's folder has a file named machine.txt."
  call ask_tell
.free:
  mov rcx, rbx
  call os_vfree
.out:
FNEND
extern dlg_pick                                   ; (host/dialog.asm)
STEPS_OVER                                        ; (steps.inc)
