;
; ask.asm - questions, and the end: a machine's tab or the main window closed while IRIX runs, the icon at the clock
;
; ══════════════════════════════════════════════════════════════════════════════════════════════
;  A question is a frame of its own, F_ASK, in the middle of the window it is about, which is darkened
;  and can't be used meanwhile.  Each answer has a routine (ecx = the machine it is about, rdx = the frame).  More
;  questions than one wait for each other.
;
;  What a machine itself has to say or to ask, about a CD, a copy or a new size of its desktop, comes from
;  its process (host/page.asm page_ask), which waits for the answer.
;
;  The interface ends when its main window is closed and no machine runs.  Machines can go on
;  without the main window: then B2R's icon at the clock brings it back.
; ══════════════════════════════════════════════════════════════════════════════════════════════
;

%include "app.inc"
%include "ptrs.inc"                               ; (sys/: ADDRS, NUMS)

global ask_open, ask_tell, ask_cant, ask_close, ask_look, ask_paint, ask_key, ask_closing, ask_theirs, ask_lost, ask_drop
global do_ANSWER, do_POWER, do_SHUT, do_REMOVE
global app_quit, app_left, app_back, tray_message, tray_again, tray_new

extern last_used                                  ; (main.asm)
extern lib_drop                                   ; (machine.asm)
extern work_area                                  ; (tabs.asm)
extern fr_round                                   ; (frame.asm)
extern dia_there                                  ; (settings.asm)
extern GetWindowPlacement, RegisterWindowMessageW, MessageBeep

ASKS       equ 8                                  ; the most that wait
BUTTONS    equ 3
ID_OK      equ 1                                  ; Windows' answers
ID_CANCEL  equ 2
ID_YES     equ 6
ID_NO      equ 7
MB_TYPE    equ 7                                  ; ... and which there are; above them << 8: which is the usual one
struc ask_t
  .owner:  resq 1                                 ; the frame it is about, 0: the main window
  .table:  resq 1                                 ; its answers: a text and a routine (or 0) each, and a 0
  .arg:    resd 1                                 ; the machine it is about, -1: none
  .n:      resd 1                                 ; how many answers,
  .best:   resd 1                                 ;   and which is Enter's
  .pad:    resd 1
  .title:  resw 128
  .text:   resw PAGE_ASK
endstruc

; units
ASK_W      equ 500
PADDING    equ 24
FOOT_H     equ 1 + 20 + 34 + 20

section .rdata
align 8, db 0
only_ok:   ADDRS w_ok, 0, 0
running:   ADDRS w_down, q_down, w_keep, q_keep, w_cancel, 0, 0
runningall: ADDRS w_downall, q_downall, w_keepall, q_keepall, w_cancel, 0, 0
runningone: ADDRS w_downone, q_downall, w_keep, q_keepall, w_cancel, 0, 0
plug:      ADDRS w_down, q_down, w_off, q_off, w_cancel, 0, 0
button:    ADDRS w_restart, q_restart, w_reset, q_reset, w_cancel, 0, 0
cant:      ADDRS w_ok, 0, w_off, q_off, 0
delete:    ADDRS w_delete, q_delete, w_cancel, 0, 0
remove:    ADDRS w_remove, q_remove, w_cancel, 0, 0
; a machine's own questions, by the type in Windows' MB_*: their answers, and the one for a question that is lost
theirs:    ADDRS
ok:        ADDRS w_ok, said_ok, 0
okno:      ADDRS w_ok, said_ok, w_cancel, said_cancel, 0
three:     ADDRS w_yes, said_yes, w_no, said_no, w_cancel, said_cancel, 0
yesno:     ADDRS w_yes, said_yes, w_no, said_no, 0
theirs_end: ADDRS
kinds:     ADDRS ok, okno, ok, three, yesno, okno, ok, ok
careful:   db ID_OK, ID_CANCEL, ID_OK, ID_CANCEL, ID_NO, ID_CANCEL, ID_OK, ID_OK
WSTR w_yes,     "Yes"
WSTR w_no,      "No"
WSTR w_ok,      "OK"
WSTR w_cancel,  "Cancel"
WSTR w_down,    "Shut IRIX down"
WSTR w_downone, "Shut it down"
WSTR w_downall, "Shut them down"
WSTR w_keep,    "Keep it running"
WSTR w_keepall, "Keep them running"
WSTR w_off,     "Switch off"
WSTR w_restart, "Restart IRIX"
WSTR w_reset,   "Reset"
WSTR w_delete,  "Delete"
WSTR w_remove,  "Remove"
WSTR w_shade,   "b2r_shade"
WSTR w_taskbar, "TaskbarCreated"
WSTR w_tip,     "Back2Reality"
s_shell32: db "shell32.dll", 0
s_notify:  db "Shell_NotifyIconW", 0
s_gdi32:   db "gdi32.dll", 0
s_brush:   db "GetStockObject", 0

section .bss
asks_ptr:  array ASKS * ask_t_size                ; the first one is shown
asks_n:    resd 1
best:      resd 1                                 ; the next ask_open's .best
square:    resd 1                                 ; 1: what is darkened is a whole monitor
leaving:   resd 1                                 ; 1: the interface ends as soon as no machine runs
hidden:    resd 1                                 ; 1: the main window is closed, and the icon at the clock is there
tray_new:  resd 1                                 ; Windows' message that its task bar is a new one
ask_fr:    resq 1                                 ; the question's frame,
ask_over:  resq 1                                 ;   the one it lies over,
shade:     resq 1                                 ;   and the window that darkens it
notify:    resq 1                                 ; Shell_NotifyIconW
icon_data: resb 976                               ; NOTIFYICONDATAW
BOXES all, body, foot, row, cell, over, place, work

section .text

%macro NAMED 3                                    ; NAMED "before", machine, "behind": rax = that
  LEAW r8, %3
  mov ecx, %2
  LEAW rdx, %1
  call the_name
%endmacro

; ── questions ─────────────────────────────────────────────────────────────────────────────────
; ask_open(rcx = the frame it is about, or 0, rdx = its title, r8 = its text, r9 = its answers, argument 5 = the machine it is about, or -1)
FN ask_open, 32, rbx, rsi, rdi, r12
  mov eax, [asks_n]
  cmp eax, ASKS
  jae .out
  imul eax, eax, ask_t_size
  mov rbx, [asks_ptr]
  add rbx, rax
  mov [rbx + ask_t.owner], rcx
  mov [rbx + ask_t.table], r9
  mov eax, [rsp + %$args + 5 * 8]
  mov [rbx + ask_t.arg], eax
  xor eax, eax
  xchg eax, [best]
  mov [rbx + ask_t.best], eax
  mov rsi, r8
  xor ecx, ecx
.count:
  cmp qword [r9], 0
  je .counted
  add r9, 16
  inc ecx
  jmp .count
.counted:
  mov [rbx + ask_t.n], ecx
  lea rcx, [rbx + ask_t.title]
  mov r8d, 128
  call w_copy
  lea rcx, [rbx + ask_t.text]
  mov rdx, rsi
  mov r8d, PAGE_ASK
  call w_copy
  inc dword [asks_n]
  cmp dword [asks_n], 1
  jne .out
  call show
.out:
FNEND

; ask_tell(rcx = title, rdx = text): something to know, with "OK"
FN ask_tell, 32 + 16
  mov r8, rdx
  mov rdx, rcx
  or dword [rsp + 32], -1
  xor ecx, ecx
  lea r9, [only_ok]
  call ask_open
FNEND

; show: the first of asks, over its window
FN show, 32 + 64, rbx, rsi, rdi, r12
  cmp dword [asks_n], 0
  je .out
  mov rbx, [asks_ptr]
  mov rbx, [rbx + ask_t.owner]
  test rbx, rbx
  jz .main
  cmp qword [rbx + frame_t.hwnd], 0
  je .main
  cmp dword [rbx + frame_t.kind], F_DIALOG
  jbe .owner
.main:
  mov rbx, [main_frame]
.owner:
  cmp rbx, [main_frame]                           ; (that one waits for a dialog: over the dialog, then)
  jne .over
  call dia_there
  test rax, rax
  cmovnz rbx, rax
.over:
  mov [ask_over], rbx
  cmp rbx, [main_frame]
  jne .there
  cmp dword [hidden], 0                           ; (the main window was closed: it is needed now)
  je .there
  call app_back
.there:
  mov rcx, [rbx + frame_t.hwnd]
  call IsIconic
  test eax, eax
  jz .seen
  mov rcx, rbx
  call fr_front
.seen:
  ; its client area, on the screen
  mov rcx, [rbx + frame_t.hwnd]
  lea rdx, [over]
  call GetClientRect
  mov rcx, [rbx + frame_t.hwnd]
  lea rdx, [over]
  call ClientToScreen
  mov rcx, [rbx + frame_t.hwnd]
  lea rdx, [over + box_t.r]
  call ClientToScreen
  and dword [square], 0                           ; (or all of the monitor that its machine fills)
  mov rcx, [asks_ptr]
  mov ecx, [rcx + ask_t.arg]
  test ecx, ecx
  js .where
  MACH rax, ecx
  mov rax, [rax + mach_t.page]
  test rax, rax
  jz .where
  cmp dword [rax + page_t.full], 0
  je .where
  mov dword [square], 1
  mov rcx, [rax + page_t.hwnd]
  lea rdx, [over]
  call GetWindowRect
.where:
  call darken
  ; how high it is
  mov eax, [rbx + frame_t.view + view_t.scale]
  mov [v_scale], eax
  PX esi, ASK_W - 2 * PADDING
  mov rcx, [asks_ptr]
  lea rcx, [rcx + ask_t.title]
  mov edx, T_H20
  mov r8d, esi
  call tx_height
  mov edi, eax
  mov rcx, [asks_ptr]
  lea rcx, [rcx + ask_t.text]
  mov edx, T_BODY
  mov r8d, esi
  call tx_height
  add edi, eax
  PX eax, PADDING + 10 + 22 + FOOT_H
  add edi, eax
  PX esi, ASK_W
  ; in the middle of the window, and on the monitor
  lea rcx, [over]
  lea rdx, [work]
  call work_area
  mov eax, [work + box_t.b]                       ; (a very long text is cut)
  sub eax, [work + box_t.t]
  cmp edi, eax
  cmovg edi, eax
  mov eax, [over + box_t.l]
  add eax, [over + box_t.r]
  sub eax, esi
  sar eax, 1
  mov ecx, [work + box_t.r]
  sub ecx, esi
  cmp eax, ecx
  cmovg eax, ecx
  cmp eax, [work + box_t.l]
  cmovl eax, [work + box_t.l]
  mov [place + box_t.l], eax
  add eax, esi
  mov [place + box_t.r], eax
  mov eax, [over + box_t.t]
  add eax, [over + box_t.b]
  sub eax, edi
  sar eax, 1
  mov ecx, [work + box_t.b]
  sub ecx, edi
  cmp eax, ecx
  cmovg eax, ecx
  cmp eax, [work + box_t.t]
  cmovl eax, [work + box_t.t]
  mov [place + box_t.t], eax
  add eax, edi
  mov [place + box_t.b], eax
  mov ecx, F_ASK
  mov rdx, rbx
  lea r8, [place]
  mov r9, [asks_ptr]
  lea r9, [r9 + ask_t.title]
  call fr_open
  mov [ask_fr], rax
  test rax, rax
  jz .none
  mov rcx, [asks_ptr]
  mov ecx, [rcx + ask_t.best]
  shl ecx, 16
  or ecx, CMD_ANSWER
  mov [rax + frame_t.focus], ecx
  mov rcx, [rbx + frame_t.hwnd]
  xor edx, edx
  call EnableWindow
  mov rcx, [ask_fr]
  call fr_front
  xor esi, esi                                    ; on top, and what is darkened right below it (a machine's window that fills the
  mov rcx, [ask_fr]                               ;   monitor would lie over both: another program's was in front)
  mov rcx, [rcx + frame_t.hwnd]
  call .raise
  mov rsi, [ask_fr]
  mov rsi, [rsi + frame_t.hwnd]
  mov rcx, [shade]
  call .raise
  cmp dword [square], 0                           ; (Windows needn't let ours over the one in front: so that one goes under ours itself)
  je .raised
  mov rcx, [asks_ptr]
  mov ecx, [rcx + ask_t.arg]
  MACH rax, ecx
  mov rax, [rax + mach_t.page]
  mov rcx, [rax + page_t.hwnd]
  mov edx, WM_SCR_UNDER
  mov r8, [shade]
  xor r9d, r9d
  call PostMessageW
.raised:
  xor ecx, ecx
  call MessageBeep
  OUT
.none:
  and dword [asks_n], 0
  call lighten
.out:
  OUT
.raise:                                           ; (rcx = a window, rsi = the one it is to be behind, 0: none)
  test rcx, rcx
  jz .no
  sub rsp, 72
  mov rdx, rsi
  xor r8d, r8d
  xor r9d, r9d
  mov [rsp + 32], r8
  mov [rsp + 40], r8
  mov dword [rsp + 48], 0x13                      ; SWP_NOSIZE | SWP_NOMOVE | SWP_NOACTIVATE
  call SetWindowPos
  add rsp, 72
.no:
  ret
FNEND

; darken: a black window that lets 60% through, over the box "over" of the frame rbx.  It is Windows' own, without a picture of ours
FN darken, 32 + 80, rdi
  cmp qword [shade], 0
  jne .out
  xor ecx, ecx
  call GetModuleHandleW
  mov rdi, rax
  lea rcx, [s_gdi32]
  call LoadLibraryA
  mov rcx, rax
  lea rdx, [s_brush]
  call GetProcAddress
  mov ecx, 4                                      ; BLACK_BRUSH
  call rax
  mov dword [rsp + 32], 80                        ; WNDCLASSEXW
  mov dword [rsp + 36], 0
  lea rcx, [DefWindowProcW]
  mov [rsp + 40], rcx
  mov qword [rsp + 48], 0
  mov [rsp + 56], rdi
  mov qword [rsp + 64], 0
  mov qword [rsp + 72], 0
  mov [rsp + 80], rax
  mov qword [rsp + 88], 0
  lea rax, [w_shade]
  mov [rsp + 96], rax
  mov qword [rsp + 104], 0
  lea rcx, [rsp + 32]
  call RegisterClassExW                           ; (once; again: an error that says so)
  mov ecx, WS_EX_LAYERED | WS_EX_TOOLWINDOW | WS_EX_NOACTIVATE
  lea rdx, [w_shade]
  xor r8d, r8d
  mov r9d, WS_POPUP
  mov eax, [over + box_t.l]
  mov [rsp + 32], eax
  mov eax, [over + box_t.t]
  mov [rsp + 40], eax
  mov eax, [over + box_t.r]
  sub eax, [over + box_t.l]
  mov [rsp + 48], eax
  mov eax, [over + box_t.b]
  sub eax, [over + box_t.t]
  mov [rsp + 56], eax
  mov rax, [rbx + frame_t.hwnd]
  mov [rsp + 64], rax
  mov qword [rsp + 72], 0
  mov [rsp + 80], rdi
  mov qword [rsp + 88], 0
  call CreateWindowExW
  mov [shade], rax
  test rax, rax
  jz .out
  mov rcx, rax
  xor edx, edx
  mov r8d, 102
  mov r9d, 2                                      ; LWA_ALPHA
  call SetLayeredWindowAttributes
  cmp dword [square], 0                           ; round corners, as the window under it has
  jne .square
  test dword [rbx + frame_t.flags], FL_MAX
  jnz .square
  mov dword [rsp + 40], 2
  mov rcx, [shade]
  mov edx, 33                                     ; DWMWA_WINDOW_CORNER_PREFERENCE
  lea r8, [rsp + 40]
  mov r9d, 4
  call DwmSetWindowAttribute
.square:
  mov rcx, [shade]
  mov edx, SW_SHOWNOACTIVATE
  call ShowWindow
.out:
FNEND
lighten:
  xor ecx, ecx
  xchg rcx, [shade]
  test rcx, rcx
  jnz DestroyWindow
  ret

; answered(ecx = which, or the last one if there aren't so many): the question goes, what the answer does is done, and the next is asked
FN answered, 32 + 32, rbx, rsi, rdi
  cmp dword [asks_n], 0
  je .out
  mov rax, [asks_ptr]
  mov eax, [rax + ask_t.n]
  dec eax
  cmp ecx, eax
  cmova ecx, eax
  shl ecx, 4
  mov rax, [asks_ptr]
  mov rax, [rax + ask_t.table]
  mov rsi, [rax + rcx + 8]
  mov rdi, [asks_ptr]
  mov edi, [rdi + ask_t.arg]
  mov rbx, [ask_over]
  test rbx, rbx
  jz .gone
  mov rcx, [rbx + frame_t.hwnd]                   ; (first of all, so that Windows gives it the keyboard back)
  test rcx, rcx
  jz .gone
  mov edx, 1
  call EnableWindow
.gone:
  xor ecx, ecx
  xchg rcx, [ask_fr]
  test rcx, rcx
  jz .closed
  call fr_close
.closed:
  call lighten
  call next
  test rsi, rsi
  jz .more
  mov ecx, edi
  mov rdx, rbx
  call rsi
.more:
  cmp qword [ask_fr], 0
  jne .out
  call show
.out:
  OUT
FNEND
next:                                             ; (the others move up)
  xor ecx, ecx
without:                                          ; (ecx = which goes: those behind it move up)
  mov eax, [asks_n]
  dec eax
  mov [asks_n], eax
  sub eax, ecx
  imul r8d, ecx, ask_t_size
  imul ecx, eax, ask_t_size / 8
  mov rax, [asks_ptr]
  add r8, rax
.move:
  test ecx, ecx
  jz .out
  mov rax, [r8 + ask_t_size]
  mov [r8], rax
  add r8, 8
  dec ecx
  jmp .move
.out:
  ret

; ask_look: (the clock's) a question whose window is gone, with the one it was about, is answered: with nothing
FN ask_look, 32
  mov rax, [ask_fr]
  test rax, rax
  jz .out
  cmp qword [rax + frame_t.hwnd], 0
  jne .out
  and qword [ask_fr], 0
  and qword [shade], 0                            ; (Windows took that one, too)
  call next
  call show
.out:
FNEND

FN ask_paint, 32 + 16, rbx, rsi, rdi
  mov rcx, [asks_ptr]
  mov ecx, [rcx + ask_t.arg]
  test ecx, ecx
  js .plain
  MACH rax, ecx                                   ; about a machine: in its colour
  imul eax, [rax + set_t.model], model_t_size
  lea rcx, [models]
  mov ecx, [rcx + rax + model_t.pic]
  call dr_hue
.plain:
  lea rcx, [all]
  call fr_client
  FILL all, C_FLY
  BOXCOPY body, all
  CUT b, foot, body, FOOT_H
  FILL foot, C_BASE
  CUT t, cell, foot, 1
  FILL cell, C_LINE
  cmp dword [fr_round], 0
  jne .inside
  RING all, C_RIM
.inside:
  PAD body, body, PADDING, PADDING
  mov rax, [asks_ptr]
  lea rax, [rax + ask_t.title]
  TEXTDOWN body, T_H20 | T_WRAP, C_TX, rax
  SKIP t, body, 10
  mov eax, [foot + box_t.t]                       ; (the padding below is part of the room for the text)
  mov [body + box_t.b], eax
  lea rcx, [body]
  call d_clip
  mov [rsp + 40], rax
  mov rax, [asks_ptr]
  lea rax, [rax + ask_t.text]
  TEXT body, T_BODY | T_WRAP, C_TX2, rax
  mov rax, [rsp + 40]
  mov [clip_now], rax
  ; the answers, all of the same width
  PAD row, foot, PADDING, 20
  mov rbx, [asks_ptr]
  mov ebx, [rbx + ask_t.n]
  cmp ebx, 1
  jne .several
  CUT r, cell, row, 140                           ; (one alone: at the right)
  BOXCOPY row, cell
.several:
  PX eax, 8
  lea ecx, [rbx - 1]
  imul eax, ecx
  mov edi, [row + box_t.r]
  sub edi, [row + box_t.l]
  sub edi, eax
  mov eax, edi
  xor edx, edx
  div ebx
  mov edi, eax
  xor esi, esi
.button:
  mov eax, edi
  lea ecx, [rsi + 1]
  cmp ecx, ebx
  jne .cut
  mov eax, 1 << 20                                ; (the last has the rest)
.cut:
  CUTP l, cell, row, eax
  SKIP l, row, 8
  mov rax, [asks_ptr]
  mov rax, [rax + ask_t.table]
  mov ecx, esi
  shl ecx, 4
  mov rdx, [rax + rcx]
  xor r8d, r8d
  mov eax, K_ACC
  mov rcx, [asks_ptr]
  cmp esi, [rcx + ask_t.best]
  cmove r8d, eax
  mov r9d, esi
  shl r9d, 16
  or r9d, CMD_ANSWER
  lea rcx, [cell]
  call k_button
  inc esi
  cmp esi, ebx
  jb .button
FNEND

; ask_key(rcx = frame, edx = a key) -> eax = 1: taken
FN ask_key, 32
  cmp edx, VK_ESCAPE
  je .last
  cmp edx, VK_RETURN
  jne .no
  test dword [rcx + frame_t.flags], FL_KEYS       ; (then the one that has the keyboard)
  jnz .no
  mov rcx, [asks_ptr]
  mov ecx, [rcx + ask_t.best]
  jmp .answer
.last:
  or ecx, -1
.answer:
  call answered
  mov eax, 1
  OUT
.no:
  xor eax, eax
FNEND
ask_closing:
  or ecx, -1
  jmp answered
do_ANSWER:
  mov ecx, edx
  jmp answered

; ── a machine's own ───────────────────────────────────────────────────────────
; ask_theirs(ecx = a machine that runs): what it has to say or to ask (page_t.ask), over the window its screen is in
FN ask_theirs, 32 + 16, rbx, rsi, rdi
  mov esi, ecx
  MACH rbx, ecx
  mov rdi, [rbx + mach_t.page]
  lea ecx, [rsi + TAB_SCREEN]
  call tab_find
  mov rcx, rax                                    ; (none: the main window's)
  mov eax, [rdi + page_t.ask_kind]
  mov edx, eax
  shr edx, 8
  and edx, 3
  mov [best], edx
  and eax, MB_TYPE
  lea r9, [kinds]
  mov r9, [r9 + rax * 8]
  lea rdx, [rbx + set_t.name]
  lea r8, [rdi + page_t.ask]
  mov [rsp + 32], esi
  call ask_open
FNEND
said_ok:
  mov edx, ID_OK
  jmp said
said_cancel:
  mov edx, ID_CANCEL
  jmp said
said_yes:
  mov edx, ID_YES
  jmp said
said_no:
  mov edx, ID_NO
said:                                             ; (ecx = the machine)
  MACH rax, ecx
  mov rax, [rax + mach_t.page]
  test rax, rax
  jz .out
  mov r8d, [rax + page_t.ask_n]
  shl r8d, 8
  or r8d, edx
  mov [rax + page_t.ask_said], r8d
.out:
  ret

; ask_lost(ecx = a machine that runs): if it waits for an answer and its question isn't here (its window was closed, or too many
; waited), it has the careful one
ask_lost:
  MACH rax, ecx
  mov rdx, [rax + mach_t.page]
  mov r8d, [rdx + page_t.ask_n]
  cmp r8d, [rax + mach_t.asked]                   ; (a new one, just now: the next look's)
  jne .out
  shl r8d, 8
  xor r8d, [rdx + page_t.ask_said]
  shr r8d, 8
  jz .out
  mov r8d, [asks_n]
  mov r9, [asks_ptr]
  lea r10, [theirs]
.ask:
  dec r8d
  js .lost
  mov rax, [r9 + ask_t.table]
  sub rax, r10
  add r9, ask_t_size
  cmp rax, theirs_end - theirs
  jae .ask
  cmp [r9 - ask_t_size + ask_t.arg], ecx
  jne .ask
.out:
  ret
.lost:
  mov eax, [rdx + page_t.ask_kind]
  and eax, MB_TYPE
  lea r8, [careful]
  movzx edx, byte [r8 + rax]
  jmp said

; ask_drop(ecx = a machine that has ended): the questions about it go
FN ask_drop, 32, rbx, rsi
  mov esi, ecx
  mov ebx, [asks_n]
.ask:
  dec ebx
  js .out
  imul eax, ebx, ask_t_size
  mov rcx, [asks_ptr]
  add rcx, rax
  cmp [rcx + ask_t.arg], esi
  jne .ask
  test ebx, ebx
  jz .shown
  mov ecx, ebx
  call without
  jmp .ask
.shown:
  lea rax, [only_ok]                              ; (its answer does nothing)
  mov rcx, [asks_ptr]
  mov [rcx + ask_t.table], rax
  xor ecx, ecx
  call answered
.out:
FNEND

; ── what the answers do ───────────────────────────────────────────────────────────────────────
q_down:
  mov edx, STOP_DOWN
  jmp mach_stop
q_restart:
  mov edx, STOP_AGAIN
  jmp mach_stop
q_off:
  mov edx, STOP_NOW
  jmp mach_stop
q_reset:
  mov edx, STOP_RESET
  jmp mach_stop
q_keep:                                           ; its tabs go, and it runs on
  jmp tab_gone
q_delete:
  mov edx, 1
  jmp drop
q_remove:
  xor edx, edx
FN drop, 32, rbx, rsi                             ; (ecx = a machine, edx = 1: its folder, too)
  mov esi, ecx
  call lib_drop
  test eax, eax
  jz .not
  call last_used
  mov [lib_sel], eax
  call fr_all_dirty
  OUT
.not:
  mov ebx, edx
  S_NEW
  S_ADD "Windows couldn't put its folder into the Recycle Bin (error "
  S_NUM ebx
  S_ADD "). Perhaps another program uses a file in it."
  S_END
  mov rbx, rax
  NAMED "", esi, " couldn't be deleted"
  mov rcx, rax
  mov rdx, rbx
  call ask_tell
FNEND
FN q_downall, 32, rsi
  mov dword [leaving], 1
  xor esi, esi
.machine:
  cmp esi, [machs_n]
  jae .out
  MACH rax, esi
  cmp dword [rax + mach_t.state], M_OFF
  je .next
  mov edx, STOP_NOW
  cmp dword [rax + mach_t.up], 0
  je .stop
  mov edx, STOP_DOWN
.stop:
  mov ecx, esi
  call mach_stop
.next:
  inc esi
  jmp .machine
.out:
FNEND
q_keepall:

; app_hide: the main window goes; B2R's icon at the clock brings it back
FN app_hide, 32
  mov dword [hidden], 1
  xor ecx, ecx                                    ; NIM_ADD
  call tray
  mov edx, SW_HIDE
  test eax, eax
  jnz .hide
  mov dword [hidden], 0                           ; (there is no place for an icon: the task bar keeps the window)
  mov edx, SW_MINIMIZE
.hide:
  mov rcx, [main_frame]
  mov rcx, [rcx + frame_t.hwnd]
  call ShowWindow
FNEND
; app_back: and here it is again
FN app_back, 32
  and dword [leaving], 0
  cmp dword [hidden], 0
  je .front
  and dword [hidden], 0
  mov ecx, 2                                      ; NIM_DELETE
  call tray
.front:
  mov rcx, [main_frame]
  call fr_front
FNEND

; ── what asks ─────────────────────────────────────────────────────────────────────────────────
; the_name(rdx = a text before it, ecx = a machine, r8 = a text behind it) -> rax
FN the_name, 32, rbx, rsi, rdi
  MACH rbx, ecx
  mov rsi, rdx
  mov rdi, r8
  S_NEW
  S_ADD rsi
  lea rax, [rbx + set_t.name]
  S_ADD rax
  S_ADD rdi
  S_END
FNEND

; ask_close(rcx = a frame, edx = a machine's tab in it): its cross.  With IRIX up: shut it down, or let it run without a window?
; Without: it is switched off
FN ask_close, 32 + 32, rbx, rsi
  mov rbx, rcx
  movzx esi, dl
  MACH rax, esi
  cmp dword [rax + mach_t.state], M_OFF
  je .leave
  cmp dword [rax + mach_t.up], 0
  jne .ask
  mov ecx, esi
  mov edx, STOP_NOW
  call mach_stop
  OUT
.leave:
  mov ecx, esi
  call tab_gone
  OUT
.ask:
  NAMED "", esi, " can go on without a window. To switch it off, shut IRIX down first, so that its disk stays clean."
  mov r8, rax
  mov rcx, rbx
  LEAW rdx, "IRIX is still running"
  lea r9, [running]
  mov [rsp + 32], esi
  call ask_open
FNEND
do_SHUT:                                          ; (edx = a machine)
  or edx, TAB_SCREEN
  jmp ask_close

; do_POWER(rcx = frame, edx = a machine, STOP_* above its number): asked first, if that is like the plug or the button and IRIX is up
FN do_POWER, 32 + 32, rbx, rsi, rdi
  mov rbx, rcx
  movzx esi, dl
  mov edi, edx
  shr edi, 8
  MACH rax, esi
  cmp edi, STOP_NOW
  jb .do
  cmp dword [rax + mach_t.up], 0
  je .do
  LEAW rdx, "Switch "
  LEAW r8, " off?"
  cmp edi, STOP_NOW
  je .title
  LEAW rdx, "Reset "
  LEAW r8, "?"
.title:
  mov ecx, esi
  call the_name
  mov rdx, rax
  LEAW r8, "IRIX is running. As with the plug pulled, what programs haven't written yet is lost, and IRIX has to check its disk when it next starts."
  mov rcx, rbx
  lea r9, [plug]
  lea rax, [button]
  cmp edi, STOP_NOW
  cmovne r9, rax
  mov [rsp + 32], esi
  call ask_open
  OUT
.do:
  mov ecx, esi
  mov edx, edi
  call mach_stop
FNEND

; ask_cant(ecx = a machine): it couldn't tell IRIX to shut down
FN ask_cant, 32 + 32, rsi
  mov esi, ecx
  and dword [leaving], 0
  NAMED "B2R asks for it the way it copies files, and the disk of ", esi, " isn't set up for that, or nothing answers. Shut IRIX down from its Toolchest's System menu; or choose Files, then Set up copying on this disk, and it works from here next time."
  mov r8, rax
  xor ecx, ecx
  LEAW rdx, "IRIX can't be shut down from here"
  lea r9, [cant]
  mov [rsp + 32], esi
  call ask_open
FNEND

; do_REMOVE(rcx = frame, edx = a machine that is off): it goes from the library: one in the library's own folder is deleted, others stay
; where they are
FN do_REMOVE, 32 + 32, rbx, rsi, rdi
  mov rbx, rcx
  mov esi, edx
  MACH rdi, esi
  cmp dword [rdi + mach_t.state], M_OFF
  jne .out
  lea rcx, [rdi + mach_t.folder]
  lea rdx, [lib_dir]
  call w_begins
  test rax, rax
  jz .elsewhere
  cmp word [rax], '\'
  jne .elsewhere                                  ; (a folder beside it, whose name only begins the same)
  S_NEW
  S_ADD "Its folder goes to the Recycle Bin, with its settings, its NVRAM and the disks that are in it: "
  lea rax, [rdi + mach_t.folder]
  S_ADD rax
  S_END
  mov rdi, rax
  NAMED "Delete ", esi, "?"
  mov rdx, rax
  lea r9, [delete]
  jmp .ask
.elsewhere:
  S_NEW
  S_ADD "Its folder stays as it is: "
  lea rax, [rdi + mach_t.folder]
  S_ADD rax
  S_END
  mov rdi, rax
  NAMED "Take ", esi, " out of the library?"
  mov rdx, rax
  lea r9, [remove]
.ask:
  mov rcx, rbx
  mov r8, rdi
  mov [rsp + 32], esi
  call ask_open
.out:
FNEND

; ── the end ───────────────────────────────────────────────────────────────────────────────────
; app_quit(rcx = the main frame): its cross
FN app_quit, 32 + 32, rbx, rsi, rdi, r12
  mov rbx, rcx
  xor esi, esi
  xor edi, edi                                    ; how many run without a window of their own,
  xor r12d, r12d                                  ;   how many with IRIX up
  call machs_on
  test eax, eax
  jz .end
.machine:
  cmp esi, [machs_n]
  jae .counted
  MACH rax, esi
  cmp dword [rax + mach_t.state], M_OFF
  je .next
  add r12d, [rax + mach_t.up]
  mov ecx, esi
  call tab_place
  cmp eax, IN_OWN
  je .next
  inc edi
.next:
  inc esi
  jmp .machine
.counted:
  test edi, edi                                   ; all have windows of their own: those stay
  jz .hide
  test r12d, r12d                                 ; no IRIX runs: nothing is lost
  jz .off
  call machs_on
  lea r9, [runningall]
  LEAW rdx, "Machines are still running"
  LEAW r8, "They can go on without the main window. B2R's icon at the clock brings it back."
  cmp eax, 1
  jne .ask
  lea r9, [runningone]
  LEAW rdx, "A machine is still running"
  LEAW r8, "It can go on without the main window. B2R's icon at the clock brings it back."
.ask:
  mov rcx, rbx
  or dword [rsp + 32], -1
  call ask_open
  OUT
.hide:
  call app_hide
  OUT
.off:
  call q_downall
  OUT
.end:
  call app_end
FNEND

; app_left: a machine has ended: the interface does, too, if it only waited for that
FN app_left, 32
  mov eax, [leaving]
  or eax, [hidden]
  jz .out
  call machs_on
  test eax, eax
  jnz .out
  cmp dword [asks_n], 0                           ; (something was wrong with it: that has to be read)
  jne .out
  call app_end
.out:
FNEND

FN app_end, 32 + 48, rbx
  mov rbx, [main_frame]
  test rbx, rbx
  jz .quit
  mov dword [rsp + 32], 44                        ; WINDOWPLACEMENT: where it was, or was before it was maximized
  mov rcx, [rbx + frame_t.hwnd]
  lea rdx, [rsp + 32]
  call GetWindowPlacement
  movups xmm0, [rsp + 32 + 28]
  test dword [rbx + frame_t.flags], FL_MAX
  jnz .place
  mov rcx, [rbx + frame_t.hwnd]
  lea rdx, [rsp + 32]
  movups [place], xmm0
  call IsIconic
  movups xmm0, [place]
  test eax, eax
  jnz .place
  mov rcx, [rbx + frame_t.hwnd]
  lea rdx, [place]
  call GetWindowRect
  movups xmm0, [place]
.place:
  movups [lib_window], xmm0
  mov eax, [rbx + frame_t.flags]
  and eax, FL_MAX
  mov [lib_window + 16], eax
  call lib_save
.quit:
  cmp dword [hidden], 0
  je .frames
  mov ecx, 2                                      ; NIM_DELETE
  call tray
.frames:
  mov rbx, [frames_ptr]
.frame:
  mov rcx, rbx
  call fr_close
  add rbx, frame_t_size
  mov rax, [frames_ptr]
  lea rax, [rax + FRAMES * frame_t_size]
  cmp rbx, rax
  jb .frame
  xor ecx, ecx
  call PostQuitMessage
FNEND

; ── the icon at the clock ─────────────────────────────────────────────────────────────────────
; tray(ecx = NIM_ADD 0, NIM_DELETE 2) -> eax = 1: done
FN tray, 32, rbx
  mov ebx, ecx
  cmp dword [tray_new], 0
  jne .named
  lea rcx, [w_taskbar]
  call RegisterWindowMessageW
  mov [tray_new], eax
.named:
  mov rax, [notify]
  test rax, rax
  jnz .have
  lea rcx, [s_shell32]
  call LoadLibraryA
  mov rcx, rax
  lea rdx, [s_notify]
  call GetProcAddress
  mov [notify], rax
  test rax, rax
  jz .out
.have:
  mov dword [icon_data], 976                      ; NOTIFYICONDATAW
  mov rcx, [main_frame]
  mov rcx, [rcx + frame_t.hwnd]
  mov [icon_data + 8], rcx
  mov dword [icon_data + 16], 1
  mov dword [icon_data + 20], 1 | 2 | 4 | 0x80    ; NIF_MESSAGE | NIF_ICON | NIF_TIP | NIF_SHOWTIP
  mov dword [icon_data + 24], WM_TRAY
  xor ecx, ecx
  call GetModuleHandleW
  mov rcx, rax
  mov edx, 1                                      ; the program's icon
  call LoadIconW
  mov [icon_data + 32], rax
  lea rcx, [icon_data + 40]
  lea rdx, [w_tip]
  mov r8d, 128
  call w_copy
  mov ecx, ebx
  lea rdx, [icon_data]
  call [notify]
  cmp byte [shots], 0                             ; (a test's desktop has no task bar: as if)
  je .out
  mov eax, 1
.out:
FNEND
; tray_message(ecx = what happened on it): a click brings the main window back
tray_message:
  cmp ecx, WM_LBUTTONUP
  je app_back
  cmp ecx, WM_RBUTTONUP
  je app_back
  ret
tray_again:                                       ; (Windows' task bar is a new one: the icon has to go there again)
  cmp dword [hidden], 0
  je .out
  xor ecx, ecx
  jmp tray
.out:
  ret
STEPS_OVER                                        ; (steps.inc)
