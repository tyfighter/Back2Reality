;
; tabs.asm - the main window and the windows of tabs that were pulled off: title bar, tabs, what is in front
;
; ══════════════════════════════════════════════════════════════════════════════════════════════
;  A tab is a number: TAB_LIB, or TAB_SCREEN or TAB_CON and a machine's number.  Each is in at most one
;  window.  The main one has the library's tab first, for ever; a window that loses its last tab goes.
;
;  A tab is pulled along its strip, and the others make room.  Off the strip it is a window of its own
;  at once, which hangs from the pointer; on another strip it is a tab there.  Esc puts it
;  back.  All of that is our own doing with the mouse captured: Windows' own moving of a window
;  begins only at a title bar's free part, or at the library's tab.
; ══════════════════════════════════════════════════════════════════════════════════════════════
;

%include "app.inc"

global main_frame, main_open, main_paint, main_closing, main_key, work_area
global tab_find, tab_put, tab_show, tab_leave, tab_out, tab_dock, tab_place, tab_gone, lib_front, tab_label, tab_main
global do_TAB, do_TABX, do_FOLD, do_OUT, do_DOCK

extern QueryPerformanceCounter, GetWindow, GetTopWindow, GetWindowLongW, GetDpiForSystem
extern DwmGetWindowAttribute
extern do_FULL                                    ; (view.asm)

BAR      equ 48                                   ; the title bar's height, units
LEAD     equ 272                                  ; the list's width, and what is above it
FOLDED   equ 90                                   ;   when it is folded away
SC_MOVE  equ 0xf012

section .bss
alignb 16
main_frame: resq 1
paint_at:   resq 1                                ; when the frame being painted was painted last, of all: QueryPerformanceCounter
paint_us:   resd 1                                ; and how long ago that was, us
strip_first: resd 1                               ; where a strip's first tab that can be moved begins, pixels
BOXES all, bar, lead, nav, strip, tab, part, x
alignb 8
; the tab that is held
d_home:   resq 1                                  ; the frame that it is in now
d_was:    resq 1                                  ; the one that it was in,
d_wasi:   resd 1                                  ;   its place there,
d_alone:  resd 1                                  ;   1: it was the only one of a window of its own,
d_wasbox: resd 4                                  ;   which was here,
d_wasmax: resd 1                                  ;   and maximized
d_tab:    resd 1                                  ; the tab, and 1; 0: none is held
d_on:     resd 1                                  ; 1: it has moved
d_float:  resd 1                                  ; 1: its window hangs from the pointer
d_x:      resd 1                                  ; where the button went down, on the screen
d_y:      resd 1
d_gx:     resd 1                                  ; where in the tab that was
d_dx:     resd 1                                  ;   and where in its window
d_dy:     resd 1
p_x:      resd 1                                  ; where the pointer is, on the screen
p_y:      resd 1

section .rdata
WSTR w_b2r,     "Back2Reality"
WSTR w_library, "Library"

section .text

; ── where tabs are ────────────────────────────────────────────────────────────────────────────
; tab_find(ecx = a tab) -> rax = the frame it is in, edx = its place there; rax = 0: it is in none
tab_find:
  mov rax, [frames_ptr]
  mov r8d, FRAMES
.frame:
  cmp qword [rax + frame_t.hwnd], 0
  je .next
  cmp dword [rax + frame_t.kind], F_OWN
  ja .next
  xor edx, edx
.tab:
  cmp edx, [rax + frame_t.tabs_n]
  jae .next
  cmp [rax + frame_t.tabs + rdx * 4], ecx
  je .out
  inc edx
  jmp .tab
.next:
  add rax, frame_t_size
  dec r8d
  jnz .frame
  xor eax, eax
.out:
  ret

; tab_place(ecx = a machine) -> eax = where its screen is: IN_*
tab_place:
  add ecx, TAB_SCREEN
  call tab_find
  test rax, rax
  jz .out
  cmp dword [rax + frame_t.kind], F_OWN
  mov eax, IN_MAIN
  mov ecx, IN_OWN
  cmove eax, ecx
.out:
  ret

; tab_main(ecx = a machine) -> eax = the tab that it has from the start: its screen; without a RealityEngine: its console
tab_main:
  MACH rax, ecx
  cmp dword [rax + set_t.bare], 0
  mov eax, TAB_SCREEN
  mov edx, TAB_CON
  cmovne eax, edx
  add eax, ecx
  ret

; tab_put(rcx = frame, edx = place, r8d = a tab): there, and in front
tab_put:
  mov eax, [rcx + frame_t.tabs_n]
  cmp eax, TABS
  jae .out
  cmp edx, eax
  cmova edx, eax
  inc dword [rcx + frame_t.tabs_n]
.room:
  cmp eax, edx
  jbe .here
  mov r9d, [rcx + frame_t.tabs + rax * 4 - 4]
  mov [rcx + frame_t.tabs + rax * 4], r9d
  mov r9d, [rcx + frame_t.tabx + rax * 4 - 4]
  mov [rcx + frame_t.tabx + rax * 4], r9d
  dec eax
  jmp .room
.here:
  mov [rcx + frame_t.tabs + rdx * 4], r8d
  mov dword [rcx + frame_t.tabx + rdx * 4], -1
  mov [rcx + frame_t.front], edx
.out:
  ret

; tab_leave(rcx = frame, edx = a tab's place): it is gone from there; the one before it is in front.  A window without tabs goes
FN tab_leave, 32
  mov eax, edx
.close:
  inc eax
  cmp eax, [rcx + frame_t.tabs_n]
  jae .closed
  mov r9d, [rcx + frame_t.tabs + rax * 4]
  mov [rcx + frame_t.tabs + rax * 4 - 4], r9d
  mov r9d, [rcx + frame_t.tabx + rax * 4]
  mov [rcx + frame_t.tabx + rax * 4 - 4], r9d
  jmp .close
.closed:
  dec dword [rcx + frame_t.tabs_n]
  jz .empty
  mov eax, [rcx + frame_t.front]
  cmp eax, edx
  jb .shown
  dec eax
  cmp eax, 0
  jge .front
  xor eax, eax
.front:
  mov [rcx + frame_t.front], eax
.shown:
  call fr_dirty
  OUT
.empty:
  call fr_close
FNEND

; tab_show(ecx = a tab): it comes to the front where it is; when it is nowhere, in the main window
FN tab_show, 32, rbx, rsi
  mov esi, ecx
  call tab_find
  mov rbx, rax
  test rax, rax
  jz .new
  mov [rbx + frame_t.front], edx
  jmp .front
.new:
  mov rbx, [main_frame]
  mov rcx, rbx
  mov edx, TABS
  mov r8d, esi
  call tab_put
.front:
  mov rcx, rbx
  call fr_dirty
  mov rcx, rbx
  call fr_front
FNEND

lib_front:                                        ; the library's tab comes to the front
  mov ecx, TAB_LIB
  jmp tab_show

; tab_gone(ecx = a machine): it has ended: its tabs go
FN tab_gone, 32, rbx, rsi
  mov ebx, ecx
  add ecx, TAB_SCREEN
  mov esi, 2
.tab:
  call tab_find
  test rax, rax
  jz .next
  mov ecx, [rax + frame_t.front]                  ; (was it in front?  Then its page is, now)
  cmp ecx, edx
  jne .leave
  mov [lib_sel], ebx
  mov dword [lib_view], LIB_MACH
.leave:
  mov rcx, rax
  call tab_leave
.next:
  lea ecx, [rbx + TAB_CON]
  dec esi
  jnz .tab
  call fr_all_dirty
FNEND

; tab_label(ecx = a tab) -> rax = its name
FN tab_label, 32, rbx
  mov ebx, ecx
  lea rax, [w_library]
  test ecx, ecx
  jz .out
  movzx ecx, cl
  MACH rax, ecx
  add rax, set_t.name
  test ebx, TAB_CON
  jz .out
  mov rbx, rax
  S_NEW
  S_ADD "Console: "
  S_ADD rbx
  S_END
.out:
FNEND

; ── their windows ─────────────────────────────────────────────────────────────────────────────
; main_open(): the main window, where it was last, or in the middle of the first monitor
FN main_open, 32 + 64, rbx
  mov dword [lib_view], LIB_MACH
  lea rcx, [lib_window]
  call on_screen
  test eax, eax
  jnz .there
  call GetDpiForSystem
  mov ebx, eax
  imul eax, ebx, 1280
  imul ecx, ebx, 828
  shr eax, 5                                      ; (/ 96, in two steps)
  shr ecx, 5
  xor edx, edx
  mov r8d, 3
  div r8d
  xchg eax, ecx
  xor edx, edx
  div r8d
  mov [rsp + 40], ecx                             ; how wide, how high
  mov [rsp + 44], eax
  xor eax, eax
  mov [lib_window + box_t.l], eax
  mov [lib_window + box_t.t], eax
  mov dword [lib_window + box_t.r], 1
  mov dword [lib_window + box_t.b], 1
  lea rcx, [lib_window]
  lea rdx, [rsp + 48]
  call work_area
  mov eax, [rsp + 48 + box_t.r]
  sub eax, [rsp + 48 + box_t.l]
  cmp [rsp + 40], eax
  cmovl eax, [rsp + 40]
  mov ecx, [rsp + 48 + box_t.l]
  add ecx, [rsp + 48 + box_t.r]
  sub ecx, eax
  sar ecx, 1
  mov [lib_window + box_t.l], ecx
  add ecx, eax
  mov [lib_window + box_t.r], ecx
  mov eax, [rsp + 48 + box_t.b]
  sub eax, [rsp + 48 + box_t.t]
  cmp [rsp + 44], eax
  cmovl eax, [rsp + 44]
  mov ecx, [rsp + 48 + box_t.t]
  add ecx, [rsp + 48 + box_t.b]
  sub ecx, eax
  sar ecx, 1
  mov [lib_window + box_t.t], ecx
  add ecx, eax
  mov [lib_window + box_t.b], ecx
.there:
  xor ecx, ecx                                    ; F_MAIN
  xor edx, edx
  lea r8, [lib_window]
  lea r9, [w_b2r]
  call fr_open
  mov [main_frame], rax
  mov rbx, rax
  test rax, rax
  jz .out
  mov rcx, rax
  xor edx, edx
  mov r8d, TAB_LIB
  call tab_put
  cmp dword [lib_window + 16], 0
  je .show
  or dword [rbx + frame_t.flags], FL_MAX
.show:
  mov rcx, rbx
  call fr_front
  mov rax, rbx
.out:
FNEND

; on_screen(rcx = box_t) -> eax = 1: it is a box, and its title bar can be reached on one of the monitors
FN on_screen, 32 + 24
  mov eax, [rcx + box_t.r]
  sub eax, [rcx + box_t.l]
  cmp eax, 300
  jl .no
  mov edx, [rcx + box_t.b]
  sub edx, [rcx + box_t.t]
  cmp edx, 200
  jl .no
  movups xmm0, [rcx]
  movups [rsp + 32], xmm0
  mov eax, [rsp + 32 + box_t.t]
  add eax, 40
  mov [rsp + 32 + box_t.b], eax
  add dword [rsp + 32 + box_t.l], 100
  sub dword [rsp + 32 + box_t.r], 100
  lea rcx, [rsp + 32]
  xor edx, edx                                    ; MONITOR_DEFAULTTONULL
  call MonitorFromRect
  test rax, rax
  setnz al
  movzx eax, al
  OUT
.no:
  xor eax, eax
FNEND

; work_area(rcx = a box, rdx = where to): the monitor's that it is on, without the task bar
FN work_area, 32 + 48, rbx
  mov rbx, rdx
  mov edx, 2                                      ; MONITOR_DEFAULTTONEAREST
  call MonitorFromRect
  mov dword [rsp + 32], 40
  mov rcx, rax
  lea rdx, [rsp + 32]
  call GetMonitorInfoW
  movups xmm0, [rsp + 32 + 20]                    ; rcWork
  movups [rbx], xmm0
FNEND

; own_open(ecx = a tab, edx, r8d = its window's upper left corner on the screen) -> rax = the frame, shown.  A machine's window is as
; large as IRIX's desktop needs, if the monitor has room for that
FN own_open, 32 + 64, rbx, rsi, rdi, r12, r13
  mov esi, ecx
  mov [rsp + 32], edx
  mov [rsp + 36], r8d
  lea eax, [rdx + 100]
  mov [rsp + 40], eax
  lea eax, [r8 + 100]
  mov [rsp + 44], eax
  lea rcx, [rsp + 32]
  lea rdx, [rsp + 48]
  call work_area
  mov rax, [main_frame]
  mov ebx, [rax + frame_t.view + view_t.scale]    ; (its monitor may have another scale: Windows tells then)
  mov eax, [rsp + 48 + box_t.r]
  sub eax, [rsp + 48 + box_t.l]
  mov r12d, eax
  mov eax, [rsp + 48 + box_t.b]
  sub eax, [rsp + 48 + box_t.t]
  mov r13d, eax                                   ; the monitor's room
  test esi, TAB_CON
  jz .screen
  imul ecx, ebx, 860
  sar ecx, 16
  imul edi, ebx, 560
  sar edi, 16
  jmp .size
.screen:
  movzx eax, sil
  MACH rdx, eax
  mov ecx, [rdx + set_t.w]
  mov edi, [rdx + set_t.h]
  imul edx, ebx, BAR + 44 + 30                    ; what is around the picture
  sar edx, 16
  mov eax, r13d
  sub eax, edx
  sub eax, 60
  cmp edi, eax
  jle .high
  imul ecx, eax                                   ; too high: smaller, in its shape
  xchg eax, ecx
  push rdx
  xor edx, edx
  div edi
  pop rdx
  mov edi, ecx
  mov ecx, eax
.high:
  add edi, edx
  imul eax, ebx, 480
  sar eax, 16
  cmp ecx, eax
  cmovl ecx, eax
.size:
  cmp ecx, r12d
  cmovg ecx, r12d
  cmp edi, r13d
  cmovg edi, r13d
  add ecx, [rsp + 32]
  mov [rsp + 40], ecx
  add edi, [rsp + 36]
  mov [rsp + 44], edi
  mov ecx, esi
  call tab_label
  mov r9, rax
  mov ecx, F_OWN
  xor edx, edx
  lea r8, [rsp + 32]
  call fr_open
  mov rbx, rax
  test rax, rax
  jz .out
  mov rcx, rax
  xor edx, edx
  mov r8d, esi
  call tab_put
  mov rcx, rbx
  call fr_front
  mov rax, rbx
.out:
FNEND

; tab_out(ecx = a tab): into a window of its own, beside the one that it was in
FN tab_out, 32 + 24, rbx, rsi, rdi
  mov esi, ecx
  call tab_find
  mov rbx, rax
  test rax, rax
  jz .out
  cmp dword [rax + frame_t.tabs_n], 1             ; (it has one already)
  je .out
  mov edi, edx
  mov rcx, [rbx + frame_t.hwnd]
  lea rdx, [rsp + 32]
  call GetWindowRect
  mov rcx, rbx
  mov edx, edi
  call tab_leave
  imul edx, [rbx + frame_t.view + view_t.scale], 330
  sar edx, 16
  add edx, [rsp + 32]
  imul r8d, [rbx + frame_t.view + view_t.scale], 44
  sar r8d, 16
  add r8d, [rsp + 36]
  mov ecx, esi
  call own_open
  mov rcx, rax
  call onto_screen
.out:
FNEND

; onto_screen(rcx = frame): its window as a whole onto its monitor, if it fits
FN onto_screen, 32 + 72, rbx
  mov rbx, rcx
  test rcx, rcx
  jz .out
  mov rcx, [rbx + frame_t.hwnd]
  lea rdx, [rsp + 56]
  call GetWindowRect
  lea rcx, [rsp + 56]
  lea rdx, [rsp + 72]
  call work_area
%macro INTO 2                                     ; its left or upper side, by the right or lower one
  mov eax, [rsp + 72 + box_t.%2]
  sub eax, [rsp + 56 + box_t.%2]
  mov ecx, 0
  cmovg eax, ecx                                  ; (it doesn't reach over the far side)
  add eax, [rsp + 56 + box_t.%1]
  cmp eax, [rsp + 72 + box_t.%1]
  cmovl eax, [rsp + 72 + box_t.%1]
%endmacro
  INTO l, r
  mov r8d, eax
  INTO t, b
  mov r9d, eax
  mov rcx, [rbx + frame_t.hwnd]
  xor edx, edx
  mov dword [rsp + 48], SWP_NOSIZE | SWP_NOZORDER | SWP_NOACTIVATE
  call SetWindowPos
.out:
FNEND

; tab_dock(ecx = a tab): back into the main window
FN tab_dock, 32, rbx
  mov ebx, ecx
  call tab_find
  test rax, rax
  jz .show
  cmp rax, [main_frame]
  je .show
  mov rcx, rax
  call tab_leave
.show:
  mov ecx, ebx
  call tab_show
FNEND

; ── painting ──────────────────────────────────────────────────────────────────────────────────
; main_paint(rcx = frame): a window with tabs
FN main_paint, 32 + 16, rbx, rsi, rdi
  mov rbx, rcx
  lea rcx, [rsp + 40]
  call QueryPerformanceCounter
  mov rax, [rsp + 40]
  mov rcx, rax
  sub rcx, [paint_at]
  mov [paint_at], rax
  mov eax, 1000000                                ; (10 MHz on every Windows 10 and 11)
  cmp rcx, rax
  cmova rcx, rax
  mov [paint_us], ecx
  and dword [rbx + frame_t.flags], ~FL_MOVES
  pxor xmm0, xmm0                                 ; (view_paint says where a machine's window lies)
  movups [rbx + frame_t.host], xmm0
  lea rcx, [all]
  call fr_client
  CUT t, bar, all, BAR
  FILL bar, C_STRIP
  ZONE bar, ID(NONE, 0), Z_CAPTION | Z_NOKEYS
  lea rcx, [bar]
  call fr_caption
  xor esi, esi                                    ; 1: the list is there
  cmp dword [rbx + frame_t.kind], F_MAIN
  jne .strip
  mov eax, LEAD
  mov esi, 1
  test dword [rbx + frame_t.flags], FL_FOLDED
  jz .lead
  mov eax, FOLDED
  xor esi, esi
.lead:
  CUT l, lead, bar, eax
  SKIP l, lead, 8
  CUT l, part, lead, 40
  MIDDLE part, part, 0, 36
  ZONE part, ID(FOLD, 0), Z_TIP
  test r11, r11
  jz .menu
  LEAW rcx, "Show the list"
  LEAW rdx, "Hide the list"
  test esi, esi
  cmovnz rcx, rdx
  mov [r11 + zone_t.data], rcx
.menu:
  OVER part, eax, 5
  ICON_IN part, IC_MENU, 18, C_TX
  SKIP l, lead, 10
  CUT l, part, lead, 20
  PICTURE_IN part, PIC_LOGO, 20
  test esi, esi
  jz .strip
  SKIP l, lead, 10
  TEXT lead, T_TAB, C_TX, "Back2Reality"
.strip:
  SKIP r, bar, 60                                 ; (at least so much to move the window by)
  BOXCOPY strip, bar
  mov rcx, rbx
  call strip_paint
  ; below: the list, and what is in front
  test esi, esi
  jz .content
  CUT l, nav, all, LEAD
  FILL nav, C_BASE
  lea rcx, [nav]
  call list_paint
  lea rcx, [all]                                  ; the corner between the list and the content: round
  mov edx, C_BASE
  xor r8d, r8d
  xor r9d, r9d
  call d_box
.content:
  mov r8d, 8 | SQUARE_TR | SQUARE_BL | SQUARE_BR
  xor eax, eax
  test esi, esi
  cmovz r8d, eax
  lea rcx, [all]
  mov edx, C_LAYER
  xor r9d, r9d
  call d_box
  mov eax, [rbx + frame_t.front]
  mov edi, [rbx + frame_t.tabs + rax * 4]
  mov ecx, edi
  call title
  test edi, edi
  jnz .machine
  lea rcx, [all]
  call page_paint
  jmp .out
.machine:
  lea rcx, [all]
  movzx edx, dil
  test edi, TAB_CON
  jnz .console
  call view_paint
  jmp .out
.console:
  call con_paint
.out:
  or ecx, -1
  call dr_hue
FNEND

; title(ecx = the tab in front; rbx = frame): the window's name in the task bar
title:
  lea eax, [rcx + 1]
  cmp dword [rbx + frame_t.kind], F_MAIN
  je .out
  cmp eax, [rbx + frame_t.titled]
  je .out
  mov [rbx + frame_t.titled], eax
  sub rsp, 40
  call tab_label
  mov rcx, [rbx + frame_t.hwnd]
  mov rdx, rax
  call SetWindowTextW
  mov rcx, rbx
  mov edx, [rbx + frame_t.titled]
  dec edx
  call own_icon
  add rsp, 40
.out:
  ret

; own_icon(rcx = a window of its own, edx = the tab in front): its picture in the task bar is the machine's
FN own_icon, 32, rbx, rsi, rdi
  mov rbx, rcx
  movzx eax, dl
  MACH rcx, eax
  call pic_of
  mov esi, eax
  mov edi, 1                                      ; ICON_BIG, then ICON_SMALL
.size:
  mov rcx, [rbx + frame_t.hwnd]
  call GetDpiForWindow
  mov edx, eax
  mov ecx, SM_CXICON
  mov eax, SM_CXSMICON
  test edi, edi
  cmovz ecx, eax
  call GetSystemMetricsForDpi
  mov ecx, esi
  mov edx, eax
  call icon_of
  mov rcx, [rbx + frame_t.hwnd]
  mov edx, WM_SETICON
  mov r8d, edi
  mov r9, rax
  call SendMessageW
  dec edi
  jns .size
FNEND

; strip_paint(rcx = frame): its tabs, in strip
FN strip_paint, 32 + 16, rbx, rsi, rdi, r12, r13
  mov rbx, rcx
  mov rcx, rbx
  call strip_layout
  xor r12d, r12d                                  ; the one that is held (it is painted last), or none
  dec r12d
  mov eax, [d_tab]
  test eax, eax
  jz .each
  cmp dword [d_on], 0
  je .each
  cmp [d_home], rbx
  jne .each
  lea ecx, [rax - 1]
  call tab_find
  cmp rax, rbx
  cmove r12d, edx
.each:
  xor esi, esi
.tab:
  cmp esi, [rbx + frame_t.tabs_n]
  jae .held
  cmp esi, r12d
  je .next
  mov eax, [rbx + frame_t.tabl + rsi * 4]         ; towards its place
  shl eax, 4
  mov ecx, [rbx + frame_t.tabx + rsi * 4]
  cmp ecx, -1
  je .there
  sub eax, ecx
  je .there0
  mov edx, [paint_us]                             ; a part of the way: all of it in about 150 ms
  cmp edx, 55000
  ja .jump
  movsxd rax, eax
  imul rax, rdx
  mov edi, 55000
  cqo
  idiv rdi
  mov edx, eax
  sar edx, 31
  or edx, 1                                       ; (at least a 16th of a pixel)
  test eax, eax
  cmovz eax, edx
  add ecx, eax
  mov [rbx + frame_t.tabx + rsi * 4], ecx
  or dword [rbx + frame_t.flags], FL_MOVES
  jmp .paint
.there0:
  mov eax, ecx
  jmp .there
.jump:
  add eax, ecx
.there:
  mov [rbx + frame_t.tabx + rsi * 4], eax
.paint:
  mov rcx, rbx
  mov edx, esi
  call tab_paint
.next:
  inc esi
  jmp .tab
.held:
  cmp r12d, -1
  je .out
  mov rcx, rbx
  mov edx, r12d
  call tab_paint
.out:
FNEND

; strip_layout(rcx = frame): how wide its tabs are, and where they belong
FN strip_layout, 32 + 16, rbx, rsi, rdi, r12
  mov rbx, rcx
  PX eax, 9
  add eax, [strip + box_t.l]
  mov [strip_first], eax
  mov r12d, eax
  xor esi, esi
  xor edi, edi                                    ; as wide as they would like to be, all
.tab:
  cmp esi, [rbx + frame_t.tabs_n]
  jae .sum
  mov ecx, [rbx + frame_t.tabs + rsi * 4]
  call tab_width
  mov [rbx + frame_t.tabw + rsi * 4], eax
  add edi, eax
  inc esi
  jmp .tab
.sum:
  mov eax, [strip + box_t.r]
  sub eax, r12d
  mov [rsp + 40], eax                             ; the room for them
  cmp edi, eax
  jle .place
  ; too many: none wider than an equal share (twice: narrow ones leave more to the others)
  mov ecx, [rbx + frame_t.tabs_n]
  cdq
  idiv ecx
  mov r8d, eax
  mov edx, 2
.share:
  xor esi, esi
  xor r9d, r9d                                    ; what those that are narrower leave
  xor r10d, r10d                                  ; how many are wider
.narrow:
  mov ecx, r8d
  sub ecx, [rbx + frame_t.tabw + rsi * 4]
  jle .wider
  add r9d, ecx
  jmp .nextn
.wider:
  inc r10d
.nextn:
  inc esi
  cmp esi, [rbx + frame_t.tabs_n]
  jb .narrow
  test r10d, r10d
  jz .place
  push rdx
  mov eax, r9d
  xor edx, edx
  div r10d
  pop rdx
  add r8d, eax
  dec edx
  jnz .share
  PX eax, 44
  cmp r8d, eax
  cmovl r8d, eax
  xor esi, esi
.cut:
  cmp [rbx + frame_t.tabw + rsi * 4], r8d
  jle .kept
  mov [rbx + frame_t.tabw + rsi * 4], r8d
.kept:
  inc esi
  cmp esi, [rbx + frame_t.tabs_n]
  jb .cut
.place:
  xor esi, esi
.left:
  mov [rbx + frame_t.tabl + rsi * 4], r12d
  add r12d, [rbx + frame_t.tabw + rsi * 4]
  inc esi
  cmp esi, [rbx + frame_t.tabs_n]
  jb .left
  mov eax, [rbx + frame_t.tabl]                   ; where the first that can be moved begins
  cmp dword [rbx + frame_t.tabs], TAB_LIB
  jne .first
  add eax, [rbx + frame_t.tabw]
.first:
  mov [strip_first], eax
FNEND

; tab_width(ecx = a tab) -> eax = as wide as it would like to be, pixels
FN tab_width, 32, rbx, rsi
  mov ebx, ecx
  call tab_label
  mov rcx, rax
  mov edx, T_TABF
  call tx_width
  mov esi, eax
  mov ecx, 12 + 17 + 9 + 15
  mov edx, 44
  test ebx, ebx
  jz .sum
  mov ecx, 12 + 22 + 9 + 9 + 24 + 7
  mov edx, 78
.sum:
  PX eax, ecx
  add esi, eax
  PX eax, edx
  cmp esi, eax
  cmovl esi, eax
  PX eax, 280
  cmp esi, eax
  cmovg esi, eax
  mov eax, esi
FNEND

; tab_paint(rcx = frame, edx = a tab's place)
FN tab_paint, 32 + 16, rbx, rsi, rdi, r12, r13
  mov rbx, rcx
  mov esi, edx
  mov edi, [rbx + frame_t.tabs + rsi * 4]
  mov eax, [strip + box_t.b]
  mov [tab + box_t.b], eax
  PX ecx, 38
  sub eax, ecx
  mov [tab + box_t.t], eax
  mov eax, [rbx + frame_t.tabx + rsi * 4]
  add eax, 8
  sar eax, 4
  mov [tab + box_t.l], eax
  add eax, [rbx + frame_t.tabw + rsi * 4]
  mov [tab + box_t.r], eax
  mov r12d, C_TX2                                 ; its text's colour and style
  mov r13d, T_TAB
  ZONE tab, ID(TAB, esi), Z_DRAG | Z_RIGHT
  mov [rsp + 40], eax
  cmp esi, [rbx + frame_t.front]
  je .front
  test eax, IS_HOT
  jz .line
  FILL tab, C_SUB, 8 | SQUARE_BL | SQUARE_BR
  jmp .inside
.line:                                            ; a hairline at its right, unless the next is in front, or it is the last
  lea eax, [rsi + 1]
  cmp eax, [rbx + frame_t.tabs_n]
  jae .inside
  cmp eax, [rbx + frame_t.front]
  je .inside
  BOXCOPY part, tab
  CUT r, part, part, 1
  MIDDLE part, part, 0, 16
  FILL part, C_LINE
  jmp .inside
.front:
  mov r12d, C_TX
  mov r13d, T_TABF
  FILL tab, C_LAYER, 8 | SQUARE_BL | SQUARE_BR
  ; its feet: the strip's ground, rounded away
  PX ecx, 8
  mov eax, [tab + box_t.b]
  mov [part + box_t.b], eax
  sub eax, ecx
  mov [part + box_t.t], eax
  mov eax, [tab + box_t.l]
  mov [part + box_t.r], eax
  sub eax, ecx
  mov [part + box_t.l], eax
  lea rcx, [part]
  mov edx, C_LAYER
  xor r8d, r8d
  call d_foot
  PX ecx, 8
  mov eax, [tab + box_t.r]
  mov [part + box_t.l], eax
  add eax, ecx
  mov [part + box_t.r], eax
  lea rcx, [part]
  mov edx, C_LAYER
  mov r8d, 1
  call d_foot
.inside:
  test dword [rsp + 40], IS_FOCUS
  jz .nofocus
  PAD part, tab, 3, 3
  RING part, C_TX, 6, 2
.nofocus:
  SKIP l, tab, 12
  test edi, edi
  jnz .machine
  CUT l, part, tab, 17
  ICON_IN part, IC_LIBRARY, 17, r12d
  SKIP l, tab, 9
  jmp .text
.machine:
  CUT r, x, tab, 31                               ; its cross: 24, and 7 beside it
  SKIP r, x, 7
  MIDDLE x, x, 0, 24
  SKIP r, tab, 4
  ZONE x, ID(TABX, esi), Z_NOKEYS
  OVER x, eax, 4
  ICON_IN x, IC_CLOSE, 13, r12d
  movzx eax, dil
  MACH rcx, eax
  call pic_of
  mov [rsp + 44], eax
  CUT l, part, tab, 22
  test edi, TAB_CON
  jnz .console
  PICTURE_IN part, [rsp + 44], 22
  jmp .gap
.console:
  mov ecx, [rsp + 44]
  call dr_hue
  ICON_IN part, IC_TERM, 18, C_HUE
  or ecx, -1
  call dr_hue
.gap:
  SKIP l, tab, 9
.text:
  mov ecx, edi
  call tab_label
  TEXT tab, r13d, r12d, rax
FNEND

; ── a tab under the pointer ───────────────────────────────────────────────────────────────────
; do_TAB(rcx = the frame that has the mouse, edx = a tab's place, r8d = A_*)
FN do_TAB, 32 + 32, rbx, rsi, rdi
  mov rbx, rcx
  mov esi, edx
  mov edi, r8d
  cmp r8d, A_RIGHT
  je .menu
  cmp r8d, A_CLICK                                ; (from the keyboard)
  je .select
  cmp r8d, A_DOWN
  je .down
  cmp r8d, A_CANCEL
  ja .out
  je .cancel
  cmp dword [d_tab], 0
  je .out
  call .pointer
  cmp edi, A_UP
  je .up
  ; moved
  cmp dword [d_on], 0
  jne .moves
  mov eax, [p_x]                                  ; at least 5 units away from where it began?
  sub eax, [d_x]
  cdq
  xor eax, edx
  sub eax, edx
  mov ecx, eax
  mov eax, [p_y]
  sub eax, [d_y]
  cdq
  xor eax, edx
  sub eax, edx
  cmp eax, ecx
  cmovl eax, ecx
  imul ecx, [rbx + frame_t.view + view_t.scale], 5
  sar ecx, 16
  cmp eax, ecx
  jl .out
  mov dword [d_on], 1
  cmp dword [d_tab], TAB_LIB + 1
  je .windows
  cmp dword [d_float], 0
  je .moves
  test dword [rbx + frame_t.flags], FL_MAX        ; a maximized window comes off the edges
  jz .moves
  call unmaximize
.moves:
  cmp dword [d_float], 0
  je .strip
  call float_move
  jmp .out
.strip:
  call strip_move
  jmp .out
.windows:                                         ; the library's tab: Windows moves the window
  mov dword [d_tab], 0
  mov dword [rbx + frame_t.down], 0
  call ReleaseCapture
  mov rcx, [rbx + frame_t.hwnd]
  mov edx, WM_SYSCOMMAND
  mov r8d, SC_MOVE
  xor r9d, r9d
  call PostMessageW
  jmp .out
.up:
  cmp dword [d_on], 0
  je .end
  cmp dword [d_float], 0
  je .end
  call float_drop
.end:
  and dword [d_tab], 0
  call fr_all_dirty
.out:
  OUT
.cancel:
  cmp dword [d_tab], 0
  je .out
  cmp dword [d_on], 0
  je .end
  call put_back
  jmp .end
.down:
  cmp esi, [rbx + frame_t.tabs_n]
  jae .out
  mov [rbx + frame_t.front], esi
  mov eax, [rbx + frame_t.tabs + rsi * 4]
  inc eax
  mov [d_tab], eax
  mov [d_home], rbx
  mov [d_was], rbx
  mov [d_wasi], esi
  xor eax, eax
  mov [d_on], eax
  cmp dword [rbx + frame_t.kind], F_OWN
  jne .notalone
  cmp dword [rbx + frame_t.tabs_n], 1
  sete al
.notalone:
  mov [d_float], eax
  mov [d_alone], eax
  mov eax, [rbx + frame_t.flags]
  and eax, FL_MAX
  mov [d_wasmax], eax
  mov rcx, [rbx + frame_t.hwnd]
  lea rdx, [d_wasbox]
  call GetWindowRect
  call .pointer
  mov eax, [p_x]
  mov [d_x], eax
  mov eax, [p_y]
  mov [d_y], eax
  mov eax, [rbx + frame_t.mx]
  mov [d_dx], eax
  sub eax, [rbx + frame_t.tabl + rsi * 4]
  mov [d_gx], eax
  mov eax, [rbx + frame_t.my]
  mov [d_dy], eax
  mov ecx, [d_tab]
  dec ecx
  call chosen
  jmp .out
.select:
  cmp esi, [rbx + frame_t.tabs_n]
  jae .out
  mov [rbx + frame_t.front], esi
  mov ecx, [rbx + frame_t.tabs + rsi * 4]
  call chosen
  jmp .out
.menu:
  cmp esi, [rbx + frame_t.tabs_n]
  jae .out
  mov edx, [rbx + frame_t.tabs + rsi * 4]
  test edx, edx
  jz .out
  movzx edx, dl
  mov rcx, rbx
  call tab_menu
  jmp .out
.pointer:                                         ; where it is on the screen -> p_x, p_y
  sub rsp, 40
  mov rax, [rbx + frame_t.mx]
  mov [p_x], rax
  mov rcx, [rbx + frame_t.hwnd]
  lea rdx, [p_x]
  call ClientToScreen
  add rsp, 40
  ret
FNEND

; chosen(ecx = the tab that came to the front): the library's page is about its machine from now on
chosen:
  test ecx, ecx
  jz .out
  movzx ecx, cl
  mov [lib_sel], ecx
  mov dword [lib_view], LIB_MACH
.out:
  ret

; unmaximize: d_home's window is as it was before it was maximized, with the pointer at the same part of its width
FN unmaximize, 32 + 32, rbx, rsi
  mov rbx, [d_home]
  mov esi, [rbx + frame_t.view + view_t.w]
  mov rcx, [rbx + frame_t.hwnd]
  mov edx, SW_RESTORE
  call ShowWindow
  mov eax, [d_dx]
  imul eax, [rbx + frame_t.view + view_t.w]
  cdq
  idiv esi
  mov [d_dx], eax
FNEND

; float_move: the window hangs from the pointer; over another one's strip it becomes a tab there
FN float_move, 32 + 32, rbx
  mov rbx, [d_home]
  mov rcx, [rbx + frame_t.hwnd]
  xor edx, edx
  mov r8d, [p_x]
  sub r8d, [d_dx]
  mov r9d, [p_y]
  sub r9d, [d_dy]
  mov dword [rsp + 48], SWP_NOSIZE | SWP_NOZORDER | SWP_NOACTIVATE
  call SetWindowPos
  mov rcx, rbx
  call strip_under
  test rax, rax
  jz .out
  mov rcx, rax
  call strip_join
.out:
FNEND

; strip_under(rcx = a frame that doesn't count) -> rax = the frame whose strip the pointer is on, with no other window over it
; there; or 0
FN strip_under, 32 + 48, rbx, rsi, rdi
  mov rsi, [rcx + frame_t.hwnd]
  xor ecx, ecx
  call GetTopWindow
  mov rdi, rax
.window:
  test rdi, rdi
  jz .none
  cmp rdi, rsi
  je .next
  mov rcx, rdi
  call IsWindowVisible
  test eax, eax
  jz .next
  mov rcx, rdi
  lea rdx, [rsp + 32]
  call GetWindowRect
  mov eax, [p_x]
  cmp eax, [rsp + 32 + box_t.l]
  jl .next
  cmp eax, [rsp + 32 + box_t.r]
  jge .next
  mov eax, [p_y]
  cmp eax, [rsp + 32 + box_t.t]
  jl .next
  cmp eax, [rsp + 32 + box_t.b]
  jge .next
  mov rcx, rdi
  mov edx, -20                                    ; GWL_EXSTYLE
  call GetWindowLongW
  test eax, 0x20                                  ; WS_EX_TRANSPARENT: the mouse goes through it
  jnz .next
  mov dword [rsp + 48], 0
  mov rcx, rdi
  mov edx, 14                                     ; DWMWA_CLOAKED: it is only said to be visible
  lea r8, [rsp + 48]
  mov r9d, 4
  call DwmGetWindowAttribute
  cmp dword [rsp + 48], 0
  je .this
.next:
  mov rcx, rdi
  mov edx, 2                                      ; GW_HWNDNEXT
  call GetWindow
  mov rdi, rax
  jmp .window
.this:                                            ; is it one of ours, and is the pointer on its strip?
  mov rbx, [frames_ptr]
  mov ecx, FRAMES
.frame:
  cmp [rbx + frame_t.hwnd], rdi
  je .ours
  add rbx, frame_t_size
  dec ecx
  jnz .frame
.none:
  xor eax, eax
  OUT
.ours:
  cmp dword [rbx + frame_t.kind], F_OWN
  ja .none
  mov r8d, [rbx + frame_t.view + view_t.scale]
  mov eax, [p_y]
  sub eax, [rsp + 32 + box_t.t]
  imul ecx, r8d, 2
  sar ecx, 16
  cmp eax, ecx
  jle .none
  imul ecx, r8d, BAR - 4
  sar ecx, 16
  cmp eax, ecx
  jge .none
  xor ecx, ecx
  cmp dword [rbx + frame_t.kind], F_MAIN
  jne .left
  mov ecx, LEAD - 20
  test dword [rbx + frame_t.flags], FL_FOLDED
  jz .left
  mov ecx, FOLDED - 20
.left:
  imul ecx, r8d
  sar ecx, 16
  mov eax, [p_x]
  sub eax, [rsp + 32 + box_t.l]
  cmp eax, ecx
  jle .none
  imul ecx, r8d, 140
  sar ecx, 16
  mov eax, [rsp + 32 + box_t.r]
  sub eax, ecx
  cmp [p_x], eax
  jge .none
  mov rax, rbx
FNEND

; strip_join(rcx = frame): the tab that hangs from the pointer becomes one of that frame's
FN strip_join, 32 + 16, rbx, rsi, rdi
  mov rbx, rcx
  mov rdi, [d_home]
  mov esi, [rdi + frame_t.down]                   ; (it may have the mouse: the other gets it, while the button is down)
  test esi, esi
  jz .mouse
  mov dword [rdi + frame_t.down], 0
  mov [rbx + frame_t.down], esi
  mov rcx, [rbx + frame_t.hwnd]
  call SetCapture
.mouse:
  mov [d_home], rbx
  and dword [d_float], 0
  mov rcx, rdi
  xor edx, edx
  call tab_leave                                  ; (its window goes with it)
  mov rcx, rbx
  mov edx, TABS
  mov r8d, [d_tab]
  dec r8d
  call tab_put
  mov rcx, rbx                                    ; (how wide it is there, before it is placed)
  call fr_paint
  mov rcx, rbx
  call fr_front
  call strip_move
FNEND

; strip_move: the tab follows the pointer along d_home's strip, and the others make room; too far off the strip, it comes off
FN strip_move, 32 + 32, rbx, rsi, rdi, r12, r13
  mov rbx, [d_home]
  mov rcx, [rbx + frame_t.hwnd]
  lea rdx, [rsp + 32]
  call GetWindowRect
  mov r8d, [rbx + frame_t.view + view_t.scale]
  imul ecx, r8d, 30
  sar ecx, 16
  mov eax, [p_x]
  mov edx, [rsp + 32 + box_t.l]
  sub edx, ecx
  cmp eax, edx
  jl .off
  mov edx, [rsp + 32 + box_t.r]
  add edx, ecx
  cmp eax, edx
  jg .off
  imul ecx, r8d, 22
  sar ecx, 16
  mov eax, [p_y]
  mov edx, [rsp + 32 + box_t.t]
  sub edx, ecx
  cmp eax, edx
  jl .off
  imul ecx, r8d, BAR + 22
  sar ecx, 16
  mov edx, [rsp + 32 + box_t.t]
  add edx, ecx
  cmp eax, edx
  jle .along
.off:
  call strip_tear
  OUT
.along:
  mov ecx, [d_tab]
  dec ecx
  call tab_find
  cmp rax, rbx
  jne .out
  mov esi, edx                                    ; its place
  xor r9d, r9d                                    ; the first place it can have
  cmp dword [rbx + frame_t.tabs], TAB_LIB
  sete r9b
  mov r13d, [rbx + frame_t.tabw + rsi * 4]
  mov eax, [d_gx]                                 ; (it may be narrower here)
  lea ecx, [r13 - 8]
  cmp eax, ecx
  cmovg eax, ecx
  mov r12d, [p_x]
  sub r12d, [rsp + 32 + box_t.l]
  sub r12d, eax                                   ; where its left edge would like to be
  mov ecx, [rbx + frame_t.tabs_n]
  mov eax, [rbx + frame_t.tabl + rcx * 4 - 4]
  add eax, [rbx + frame_t.tabw + rcx * 4 - 4]
  sub eax, r13d
  cmp r12d, eax
  cmovg r12d, eax
  mov eax, [rbx + frame_t.tabl + r9 * 4]
  cmp r12d, eax
  cmovl r12d, eax
  ; its place: after each of the others whose middle it is beyond
  mov edi, r9d
  mov edx, r9d
.other:
  cmp edx, [rbx + frame_t.tabs_n]
  jae .placed
  cmp edx, esi
  je .nextother
  mov ecx, [rbx + frame_t.tabw + rdx * 4]
  mov r8d, ecx
  sar r8d, 1
  add r8d, eax
  cmp r12d, r8d
  jle .before
  inc edi
.before:
  add eax, ecx
.nextother:
  inc edx
  jmp .other
.placed:
  cmp edi, esi
  je .stays
  ; out of its place, and into the new one
  mov eax, esi
.shift:
  mov ecx, eax
  cmp eax, edi
  je .shifted
  jb .up
  dec ecx
  jmp .one
.up:
  inc ecx
.one:
  mov edx, [rbx + frame_t.tabs + rcx * 4]
  mov [rbx + frame_t.tabs + rax * 4], edx
  mov edx, [rbx + frame_t.tabx + rcx * 4]
  mov [rbx + frame_t.tabx + rax * 4], edx
  mov eax, ecx
  jmp .shift
.shifted:
  mov edx, [d_tab]
  dec edx
  mov [rbx + frame_t.tabs + rdi * 4], edx
  mov [rbx + frame_t.front], edi
.stays:
  shl r12d, 4
  mov [rbx + frame_t.tabx + rdi * 4], r12d
  mov rcx, rbx
  call fr_dirty
.out:
FNEND

; strip_tear: the tab comes off: a window of its own, that hangs from the pointer
FN strip_tear, 32 + 32, rbx, rsi, rdi
  mov rbx, [d_home]
  mov ecx, [d_tab]
  dec ecx
  call tab_find
  mov rcx, rax
  call tab_leave
  mov rcx, rbx
  call fr_paint
  PX eax, 9
  add eax, [d_gx]
  mov [d_dx], eax
  PX ecx, 40                                      ; (as far down the title bar as it was held, inside of it)
  mov eax, [d_dy]
  cmp eax, ecx
  cmovg eax, ecx
  mov [d_dy], eax
  mov ecx, [d_tab]
  dec ecx
  mov edx, [p_x]
  sub edx, [d_dx]
  mov r8d, [p_y]
  sub r8d, [d_dy]
  call own_open
  test rax, rax
  jz .out
  mov [d_home], rax
  mov dword [d_float], 1
.out:
FNEND

; float_drop: let go where the pointer touches the monitor's edge: maximized at the upper one, half of it at the sides
FN float_drop, 32 + 64, rbx, rsi, rdi, r12
  mov rbx, [d_home]
  mov eax, [p_x]
  mov ecx, [p_y]
  mov [rsp + 64], eax
  mov [rsp + 68], ecx
  inc eax
  inc ecx
  mov [rsp + 72], eax
  mov [rsp + 76], ecx
  lea rcx, [rsp + 64]
  lea rdx, [rsp + 80]
  call work_area
  mov eax, [p_y]
  sub eax, [rsp + 80 + box_t.t]
  cmp eax, 2
  jge .sides
  mov rcx, [rbx + frame_t.hwnd]
  mov edx, SW_SHOWMAXIMIZED
  call ShowWindow
  OUT
.sides:
  mov edi, [rsp + 80 + box_t.r]
  sub edi, [rsp + 80 + box_t.l]
  sar edi, 1                                      ; half its width
  mov esi, [rsp + 80 + box_t.l]
  mov eax, [p_x]
  sub eax, esi
  cmp eax, 2
  jl .half
  mov eax, [rsp + 80 + box_t.r]
  sub eax, [p_x]
  cmp eax, 3
  jge .out
  add esi, edi
.half:
  ; (Windows' windows have an unseen border at three sides: the seen part is to be the half)
  mov rcx, [rbx + frame_t.hwnd]
  call GetDpiForWindow
  mov r12d, eax
  mov ecx, SM_CYSIZEFRAME
  mov edx, eax
  call GetSystemMetricsForDpi
  xchg eax, r12d
  mov ecx, SM_CXPADDEDBORDER
  mov edx, eax
  call GetSystemMetricsForDpi
  add r12d, eax
  dec r12d
  mov rcx, [rbx + frame_t.hwnd]
  xor edx, edx
  mov r8d, esi
  sub r8d, r12d
  mov r9d, [rsp + 80 + box_t.t]
  lea eax, [rdi + r12 * 2]
  mov [rsp + 32], eax
  mov eax, [rsp + 80 + box_t.b]
  sub eax, r9d
  add eax, r12d
  mov [rsp + 40], eax
  mov dword [rsp + 48], SWP_NOZORDER | SWP_NOACTIVATE
  call SetWindowPos
.out:
FNEND

; put_back: as if nothing had been moved
FN put_back, 32 + 32, rbx, rsi
  mov rbx, [d_home]
  mov esi, [d_tab]
  dec esi
  cmp dword [d_alone], 0
  je .strip
  cmp dword [d_float], 0                          ; it had a window of its own: that still hangs there?
  jne .window
  mov ecx, esi
  call tab_find
  mov rcx, rax
  call tab_leave
  mov ecx, esi
  mov edx, [d_wasbox + box_t.l]
  mov r8d, [d_wasbox + box_t.t]
  call own_open
  mov rbx, rax
  test rax, rax
  jz .out
.window:
  mov rcx, [rbx + frame_t.hwnd]
  xor edx, edx
  mov r8d, [d_wasbox + box_t.l]
  mov r9d, [d_wasbox + box_t.t]
  mov eax, [d_wasbox + box_t.r]
  sub eax, r8d
  mov [rsp + 32], eax
  mov eax, [d_wasbox + box_t.b]
  sub eax, r9d
  mov [rsp + 40], eax
  mov dword [rsp + 48], SWP_NOZORDER | SWP_NOACTIVATE
  call SetWindowPos
  cmp dword [d_wasmax], 0
  je .out
  mov rcx, [rbx + frame_t.hwnd]
  mov edx, SW_SHOWMAXIMIZED
  call ShowWindow
  OUT
.strip:
  mov ecx, esi
  call tab_find
  test rax, rax
  jz .put
  mov rcx, rax
  call tab_leave
.put:
  mov rcx, [d_was]
  cmp qword [rcx + frame_t.hwnd], 0
  jne .there
  mov rcx, [main_frame]
.there:
  mov edx, [d_wasi]
  mov r8d, esi
  call tab_put
.out:
FNEND

; ── what the clicks do ────────────────────────────────────────────────────────────────────────
do_TABX:                                          ; (edx = a tab's place)
  cmp edx, [rcx + frame_t.tabs_n]
  jae .out
  mov eax, [rcx + frame_t.tabs + rdx * 4]
  test eax, TAB_CON
  jnz tab_leave                                   ; a console: just the tab
  mov [rcx + frame_t.front], edx
  mov edx, eax
  jmp ask_close
.out:
  ret

do_FOLD:
  xor dword [rcx + frame_t.flags], FL_FOLDED
  ret
do_OUT:                                           ; (edx = a machine)
  lea ecx, [rdx + TAB_SCREEN]
  jmp tab_out
do_DOCK:
  lea ecx, [rdx + TAB_SCREEN]
  jmp tab_dock

; main_closing(rcx = frame): its cross was clicked.  The main window: machines that run are asked about; a window with a tab: as that
; tab's cross
main_closing:
  cmp dword [rcx + frame_t.kind], F_MAIN
  je app_quit
  mov edx, [rcx + frame_t.front]
  jmp do_TABX

; main_key(rcx = frame, edx = a key) -> eax = 1: taken
FN main_key, 32, rbx, rsi, rdi
  mov rbx, rcx
  mov esi, edx
  cmp edx, VK_TAB
  jne .other
  mov ecx, VK_CONTROL                             ; Ctrl+Tab: the next tab; with Shift the one before
  call GetKeyState
  test ax, ax
  jns .no
  mov ecx, VK_SHIFT
  call GetKeyState
  mov ecx, 1
  mov edx, [rbx + frame_t.tabs_n]
  lea r8d, [rdx - 1]
  test ax, ax
  cmovs ecx, r8d
  mov eax, [rbx + frame_t.front]
  add eax, ecx
  xor edx, edx
  div dword [rbx + frame_t.tabs_n]
  mov [rbx + frame_t.front], edx
  mov ecx, [rbx + frame_t.tabs + rdx * 4]
  call chosen
  mov eax, 1
  OUT
.other:
  mov eax, [rbx + frame_t.front]
  mov edi, [rbx + frame_t.tabs + rax * 4]
  test edi, edi
  jz .no
  cmp edx, VK_RETURN                              ; Ctrl+Alt+Enter: the full screen, as in the machine's own window
  jne .console
  mov ecx, VK_CONTROL
  call GetKeyState
  test ax, ax
  jns .console
  mov ecx, VK_MENU
  call GetKeyState
  test ax, ax
  jns .console
  movzx edx, dil
  call do_FULL
  mov eax, 1
  OUT
.console:
  mov ecx, edi
  test ecx, TAB_CON
  jz .no
  movzx ecx, cl
  mov edx, esi
  call con_key                                    ; -> eax
  OUT
.no:
  xor eax, eax
FNEND
STEPS_OVER                                        ; (steps.inc)
