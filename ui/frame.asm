;
; frame.asm - the interface's windows: their messages, their painting, the mouse and the keyboard
;
; ══════════════════════════════════════════════════════════════════════════════════════════════
;  Every window of the interface is a frame_t (ui.inc): the main one, one with a tab that was pulled off,
;  a dialog, a menu, a question.  They differ in what paints them and in their Windows style (the table
;  "kinds"), and are alike in the rest: a paint lays the window out anew and says which command is
;  where (zones); a click carries out its zone's command.
;
;  Windows draws nothing of them.  Their title bar is ours, so that tabs can be in it; WM_NCHITTEST
;  tells Windows what is what, and Windows moves, sizes, snaps and shadows them as any other window.
; ══════════════════════════════════════════════════════════════════════════════════════════════
;

%define COMMANDS_TABLE 1
%include "ui.inc"
%include "ptrs.inc"                               ; (sys/: ADDRS, NUMS)
%assign CMD_N 0
%macro COMMAND 1
  CMD_%1 equ CMD_N
  %assign CMD_N CMD_N + 1
%endmacro
COMMANDS
%include "icons.inc"
%include "win.inc"

global fr_now, frames_ptr, fr_open, fr_close, fr_dirty, fr_all_dirty, fr_paint, fr_find, fr_caption, fr_client, fr_class
global fr_theme, fr_front, fr_down_zone, fr_focus, fr_command
global do_NONE, do_MIN, do_MAX, do_CLOSE, do_SCROLL
global g_dark, g_theme, fr_round, shots

extern dr_theme
extern s_start, sc_drag, ed_key, ed_char, ed_mouse
extern main_paint, main_closing, main_key, main_message, hosts_leave
extern dialog_paint, dialog_closing, dialog_key
extern menu_paint, menu_closing, menu_key
extern ask_paint, ask_closing, ask_key
extern menu_pressed
extern bar_paint, tip_paint, test_pointer
%unmacro COMMAND 1
%macro COMMAND 1                                  ; (NASM lets one that is made here be both)
  extern do_%1
%endmacro
COMMANDS

section .rdata
align 8, db 0
%unmacro COMMAND 1
%macro COMMAND 1
  ADDRS do_%1
%endmacro
commands:  ADDRS
COMMANDS
; what each kind of frame is: its paint(frame), key(rcx = frame, edx = key) -> eax = 1: taken, closing(frame): its window
; is to go; its style, extended style, and smallest size, units
%macro KIND 7
%%e: ADDRS
  ADDRS %1, %2, %3
  NUMS (%4) >> 16, %5, %6, %7
  FITS %%e, kind_t_size
%endmacro
struc kind_t
  .paint:   resq 1
  .key:     resq 1
  .closing: resq 1
  .style:   resq 1                                ; (its upper half; the lower is 0)
  .ex:      resq 1
  .minw:    resq 1
  .minh:    resq 1
endstruc
kinds:     ADDRS
  KIND main_paint, main_key, main_closing, WS_OVERLAPPEDWINDOW | WS_CLIPCHILDREN, WS_EX_APPWINDOW | WS_EX_ACCEPTFILES, 760, 480
  KIND main_paint, main_key, main_closing, WS_OVERLAPPEDWINDOW | WS_CLIPCHILDREN, WS_EX_APPWINDOW, 480, 360
  KIND dialog_paint, dialog_key, dialog_closing, WS_POPUP | WS_CAPTION | WS_SYSMENU, 0, 0, 0
  KIND menu_paint, menu_key, menu_closing, WS_POPUP, WS_EX_TOOLWINDOW, 0, 0
  KIND ask_paint, ask_key, ask_closing, WS_POPUP, 0, 0, 0
  KIND bar_paint, menu_key, menu_closing, WS_POPUP, WS_EX_TOOLWINDOW | WS_EX_NOACTIVATE | WS_EX_TOPMOST, 0, 0
  KIND tip_paint, menu_key, menu_closing, WS_POPUP, WS_EX_TOOLWINDOW | WS_EX_NOACTIVATE | WS_EX_TOPMOST | WS_EX_TRANSPARENT, 0, 0
WSTR w_class,   "b2r_frame"
WSTR w_themes,  "Software\Microsoft\Windows\CurrentVersion\Themes\Personalize"
WSTR w_light,   "AppsUseLightTheme"
WSTR w_accent,  "Software\Microsoft\Windows\CurrentVersion\Explorer\Accent"
WSTR w_palette, "AccentPalette"
s_shots:   db "B2R_SHOTS", 0

section .bss
BOXES cap                                         ; a button at the window's upper right
alignb 16
fr_now:    resq 1                                 ; the frame being painted, or answering a message
frames_ptr: array FRAMES * frame_t_size
zones_mem_ptr: array FRAMES * ZONES * zone_t_size
fr_down_zone: resb zone_t_size                    ; what is held down, as it was when that began
cur_arrow: resq 1
cur_beam:  resq 1
fr_round:  resd 1                                 ; 1: Windows rounds our windows' corners and draws their border (Windows 11)
g_dark:    resd 1                                 ; 1: the dark colours
g_theme:   resd 1                                 ; 0: as Windows is set, 1: dark, 2: light
test_dpi:  resd 1                                 ; how a test wants its monitor to be scaled, 96 for 100%, or 0
shots:     resb 260                               ; where tests want pictures (WM_APP + n), or nothing
accent:    resb 32

section .text

; ── the class, the colours ────────────────────────────────────────────────────────────────────
; fr_class() -> eax = 1: the window class is there
FN fr_class, 32 + 96
  xor ecx, ecx
  mov edx, 32512                                  ; IDC_ARROW
  call LoadCursorW
  mov [cur_arrow], rax
  xor ecx, ecx
  mov edx, 32513                                  ; IDC_IBEAM
  call LoadCursorW
  mov [cur_beam], rax
  lea rcx, [s_shots]
  lea rdx, [shots]
  mov r8d, 260 - 8
  call GetEnvironmentVariableA
  xor ecx, ecx
  call GetModuleHandleW
  mov dword [rsp + 32], 80                        ; WNDCLASSEXW
  mov dword [rsp + 36], CS_DBLCLKS
  lea rcx, [fr_proc]
  mov [rsp + 40], rcx
  mov qword [rsp + 48], 0
  mov [rsp + 56], rax
  mov rcx, rax
  mov edx, 1                                      ; the program's icon
  call LoadIconW
  mov [rsp + 64], rax
  mov [rsp + 104], rax
  mov rax, [cur_arrow]
  mov [rsp + 72], rax
  mov qword [rsp + 80], 0
  mov qword [rsp + 88], 0
  lea rax, [w_class]
  mov [rsp + 96], rax
  lea rcx, [rsp + 32]
  call RegisterClassExW
  movzx eax, ax
FNEND

; fr_theme: the colours as Windows is set (or as the preferences say), and the accent; all windows are painted anew
FN fr_theme, 32 + 48, rbx
  mov eax, [g_theme]
  dec eax
  jz .dark
  dec eax
  jz .light
  mov dword [rsp + 64], 1
  mov dword [rsp + 68], 4
  mov rcx, HKEY_CURRENT_USER
  lea rdx, [w_themes]
  lea r8, [w_light]
  mov r9d, 0x10                                   ; RRF_RT_REG_DWORD
  mov qword [rsp + 32], 0
  lea rax, [rsp + 64]
  mov [rsp + 40], rax
  lea rax, [rsp + 68]
  mov [rsp + 48], rax
  call RegGetValueW
  xor ebx, ebx
  cmp dword [rsp + 64], 0
  sete bl
  jmp .accent
.dark:
  mov ebx, 1
  jmp .accent
.light:
  xor ebx, ebx
.accent:
  mov dword [rsp + 68], 32
  mov rcx, HKEY_CURRENT_USER
  lea rdx, [w_accent]
  lea r8, [w_palette]
  mov r9d, 8                                      ; RRF_RT_REG_BINARY
  mov qword [rsp + 32], 0
  lea rax, [accent]
  mov [rsp + 40], rax
  lea rax, [rsp + 68]
  mov [rsp + 48], rax
  call RegGetValueW
  lea rdx, [accent]
  xor ecx, ecx
  test eax, eax
  cmovnz rdx, rcx
  mov [g_dark], ebx
  mov ecx, ebx
  call dr_theme
  mov rbx, [frames_ptr]
.frame:
  mov rcx, [rbx + frame_t.hwnd]
  test rcx, rcx
  jz .next
  mov edx, [rbx + frame_t.kind]
  call fr_dark
  mov rcx, rbx
  call fr_dirty
.next:
  add rbx, frame_t_size
  mov rax, [frames_ptr]
  lea rax, [rax + FRAMES * frame_t_size]
  cmp rbx, rax
  jb .frame
FNEND

; fr_dark(rcx = hwnd, edx = F_*): Windows' part of it, the border, in our colours; round corners
FN fr_dark, 32 + 16, rbx, rsi
  mov rbx, rcx
  mov esi, edx
  mov edx, 20                                     ; DWMWA_USE_IMMERSIVE_DARK_MODE
  lea r8, [g_dark]
  mov r9d, 4
  call DwmSetWindowAttribute
  mov rcx, rbx
  mov edx, 33                                     ; DWMWA_WINDOW_CORNER_PREFERENCE
  lea r8, [rsp + 40]
  mov dword [r8], 2                               ; round
  mov r9d, 4
  call DwmSetWindowAttribute
  xor ecx, ecx
  test eax, eax
  setz cl
  mov [fr_round], ecx
  cmp esi, F_MENU
  jb .out
  mov eax, [th_now + C_RIM * 4]                   ; what comes and goes over the others: a border that is seen on both
  bswap eax
  shr eax, 8                                      ; 0x00BBGGRR
  mov [rsp + 40], eax
  mov rcx, rbx
  mov edx, 34                                     ; DWMWA_BORDER_COLOR
  lea r8, [rsp + 40]
  mov r9d, 4
  call DwmSetWindowAttribute
.out:
FNEND

; ── making and unmaking them ──────────────────────────────────────────────────────────────────
; fr_open(ecx = F_*, rdx = the frame it belongs to, or 0, r8 = its box on the screen, pixels, r9 = its title) -> rax = the
; frame, whose window is still hidden, or 0
FN fr_open, 32 + 72, rbx, rsi, rdi, r12, r13, r14
  mov esi, ecx
  mov rdi, rdx
  mov r12, r8
  mov r13, r9
  mov rbx, [frames_ptr]
  xor r14d, r14d
.free:
  cmp qword [rbx + frame_t.hwnd], 0
  je .this
  add rbx, frame_t_size
  inc r14d
  cmp r14d, FRAMES
  jb .free
  xor eax, eax
  jmp .out
.this:
  mov rcx, rbx
  mov edx, frame_t_size / 8
.zero:
  and qword [rcx], 0
  add rcx, 8
  dec edx
  jnz .zero
  mov [rbx + frame_t.kind], esi
  mov [rbx + frame_t.owner], rdi
  or dword [rbx + frame_t.mx], -1
  imul eax, r14d, ZONES * zone_t_size
  mov rcx, [zones_mem_ptr]
  add rax, rcx
  mov [rbx + frame_t.zones], rax
  call kind_of
  mov ecx, [rax + kind_t.ex]
  lea rdx, [w_class]
  mov r8, r13
  mov r9d, [rax + kind_t.style]
  shl r9d, 16
  mov eax, [r12 + box_t.l]
  mov [rsp + 32], eax
  mov eax, [r12 + box_t.t]
  mov [rsp + 40], eax
  mov eax, [r12 + box_t.r]
  sub eax, [r12 + box_t.l]
  mov [rsp + 48], eax
  mov eax, [r12 + box_t.b]
  sub eax, [r12 + box_t.t]
  mov [rsp + 56], eax
  xor eax, eax
  test rdi, rdi
  jz .noowner
  mov rax, [rdi + frame_t.hwnd]
.noowner:
  mov [rsp + 64], rax
  mov qword [rsp + 72], 0
  mov qword [rsp + 80], 0
  mov [rsp + 88], rbx                             ; (WM_NCCREATE takes it)
  call CreateWindowExW
  test rax, rax
  jz .out
  mov rcx, rax                                    ; (Windows asks for the client area anew, now that it can be answered: .calc)
  xor edx, edx
  xor r8d, r8d
  xor r9d, r9d
  mov [rsp + 32], rdx
  mov [rsp + 40], rdx
  mov dword [rsp + 48], SWP_FRAMECHANGED | SWP_NOMOVE | SWP_NOSIZE | SWP_NOZORDER | SWP_NOACTIVATE
  call SetWindowPos
  mov rax, rbx
.out:
FNEND

kind_of:                                          ; rbx = frame -> rax = its kind_t
  mov eax, [rbx + frame_t.kind]
  imul eax, eax, kind_t_size
  push rcx
  lea rcx, [kinds]
  add rax, rcx
  pop rcx
  ret

; fr_close(rcx = frame): its window goes, and all that belong to it
FN fr_close, 32, rbx, rsi
  mov rbx, rcx
  cmp qword [rbx + frame_t.hwnd], 0
  je .out
  mov rsi, [frames_ptr]                           ; (the frames that are owned by it: menus, dialogs)
.owned:
  cmp [rsi + frame_t.owner], rbx
  jne .next
  cmp qword [rsi + frame_t.hwnd], 0
  je .next
  mov rcx, rsi
  call fr_close
.next:
  add rsi, frame_t_size
  mov rax, [frames_ptr]
  lea rax, [rax + FRAMES * frame_t_size]
  cmp rsi, rax
  jb .owned
  mov rcx, [rbx + frame_t.hwnd]
  call DestroyWindow
.out:
FNEND

; fr_front(rcx = frame): shows it, in front of the others, painted before it is seen
FN fr_front, 32 + 16, rbx
  mov rbx, rcx
  mov rcx, [rbx + frame_t.hwnd]
  call IsWindowVisible
  test eax, eax
  jnz .there
  mov dword [rsp + 40], 1
  mov rcx, [rbx + frame_t.hwnd]
  mov edx, 13                                     ; DWMWA_CLOAK: Windows has it, and nobody sees it yet
  lea r8, [rsp + 40]
  mov r9d, 4
  call DwmSetWindowAttribute
  mov rcx, [rbx + frame_t.hwnd]
  mov edx, SW_SHOWNOACTIVATE
  test dword [rbx + frame_t.flags], FL_MAX
  jz .show
  mov edx, SW_SHOWMAXIMIZED
.show:
  call ShowWindow
  mov rcx, rbx
  call fr_paint
  mov dword [rsp + 40], 0
  mov rcx, [rbx + frame_t.hwnd]
  mov edx, 13
  lea r8, [rsp + 40]
  mov r9d, 4
  call DwmSetWindowAttribute
  jmp .front
.there:
  mov rcx, [rbx + frame_t.hwnd]
  call IsIconic
  test eax, eax
  jz .front
  mov rcx, [rbx + frame_t.hwnd]
  mov edx, SW_RESTORE
  call ShowWindow
.front:
  cmp dword [rbx + frame_t.kind], F_BAR
  jae .out                                        ; (those never take the focus)
  mov rcx, [rbx + frame_t.hwnd]
  call SetForegroundWindow
  test eax, eax
  jnz .out
  cmp word [shots], 0                             ; (a test's desktop has no window in front: ours is at least the active one)
  je .out
  mov rcx, [rbx + frame_t.hwnd]
  call SetActiveWindow
.out:
FNEND

; fr_dirty(rcx = frame): paint it when there is time
fr_dirty:
  mov rcx, [rcx + frame_t.hwnd]
  xor edx, edx
  xor r8d, r8d
  test rcx, rcx
  jnz InvalidateRect
  ret
FN fr_all_dirty, 32, rbx
  mov rbx, [frames_ptr]
.frame:
  mov rcx, rbx
  call fr_dirty
  add rbx, frame_t_size
  mov rax, [frames_ptr]
  lea rax, [rax + FRAMES * frame_t_size]
  cmp rbx, rax
  jb .frame
FNEND

; ── painting ──────────────────────────────────────────────────────────────────────────────────
; fr_client(rcx = box_t): all of the frame being painted
fr_client:
  mov rax, [fr_now]
  mov qword [rcx], 0
  mov rdx, [rax + frame_t.view + view_t.w]
  mov [rcx + box_t.r], rdx
  ret

FN fr_paint, 32, rbx, rsi, rdi
  mov rbx, rcx
  mov esi, 4                                      ; (at most so often: the atlas full, a part that became shorter)
.again:
  lea rcx, [rbx + frame_t.view]
  call dr_begin
  test eax, eax
  jz .out
  mov [fr_now], rbx
  and dword [rbx + frame_t.zones_n], 0
  and dword [rbx + frame_t.flags], ~FL_AGAIN
  call s_start
  or ecx, -1
  call dr_hue
  call kind_of
  mov rcx, rbx
  call [rax + kind_t.paint]
  dec esi
  jz .show
  test dword [rbx + frame_t.flags], FL_AGAIN
  jnz .again
.show:
  lea rcx, [rbx + frame_t.view]
  call dr_end
  test eax, eax
  jnz .hover
  test esi, esi
  jg .again
.hover:                                           ; what the pointer is on may have moved away from under it
  mov edi, [rbx + frame_t.hot]
  mov rcx, rbx
  call fr_hover
  cmp edi, [rbx + frame_t.hot]
  je .out
  mov rcx, rbx
  call fr_dirty
.out:
FNEND

; fr_find(rcx = frame, edx = x, r8d = y, pixels) -> rax = the zone_t there, or 0
fr_find:
  mov eax, [rcx + frame_t.zones_n]
  imul r9d, eax, zone_t_size
  add r9, [rcx + frame_t.zones]
.zone:
  sub r9, zone_t_size
  dec eax
  js .none
  cmp edx, [r9 + zone_t.box + box_t.l]
  jl .zone
  cmp edx, [r9 + zone_t.box + box_t.r]
  jge .zone
  cmp r8d, [r9 + zone_t.box + box_t.t]
  jl .zone
  cmp r8d, [r9 + zone_t.box + box_t.b]
  jge .zone
  mov rax, r9
  ret
.none:
  xor eax, eax
  ret

; fr_hover(rcx = frame): .hot by where the pointer is
fr_hover:
  push rcx
  mov edx, [rcx + frame_t.mx]
  mov r8d, [rcx + frame_t.my]
  call fr_find
  pop rcx
  test rax, rax
  jz .none
  mov eax, [rax + zone_t.id]
.none:
  mov [rcx + frame_t.hot], eax
  ret

; fr_caption(rcx = a title bar's box): Windows' three buttons, cut from its right; for a dialog only the last
FN fr_caption, 32, rbx, rsi, rdi
  mov rbx, rcx
  mov rdi, [fr_now]
  CUT r, cap, rbx, 46
  ZONE cap, ID(CLOSE, 0), Z_NOKEYS
  mov esi, C_TX
  test eax, IS_HOT
  jz .cross
  FILL cap, 0xffc42b1c
  or esi, -1
.cross:
  ICON_IN cap, IC_CLOSE, 15, esi
  cmp dword [rdi + frame_t.kind], F_OWN
  ja .out
  CUT r, cap, rbx, 46
  ZONE cap, ID(MAX, 0), Z_NOKEYS | Z_MAXBOX
  call .under
  mov edx, IC_MAX
  mov eax, IC_RESTORE
  test dword [rdi + frame_t.flags], FL_MAX
  cmovnz edx, eax
  ICON_IN cap, edx, 15, C_TX
  CUT r, cap, rbx, 46
  ZONE cap, ID(MIN, 0), Z_NOKEYS
  call .under
  ICON_IN cap, IC_MIN, 15, C_TX
.out:
  OUT
.under:
  test eax, IS_HOT
  jz .plain
  sub rsp, 40
  FILL cap, C_SUB
  add rsp, 40
.plain:
  ret
FNEND

; ── commands every window has ─────────────────────────────────────────────────────────────────
do_NONE:
  ret
do_MIN:
  mov rcx, [rcx + frame_t.hwnd]
  mov edx, SW_MINIMIZE
  jmp ShowWindow
do_MAX:
  mov edx, SW_SHOWMAXIMIZED
  mov eax, SW_RESTORE
  test dword [rcx + frame_t.flags], FL_MAX
  cmovnz edx, eax
  mov rcx, [rcx + frame_t.hwnd]
  jmp ShowWindow
do_CLOSE:
  mov rcx, [rcx + frame_t.hwnd]
  mov edx, WM_CLOSE
  xor r8d, r8d
  xor r9d, r9d
  jmp PostMessageW
do_SCROLL:
  lea r9, [fr_down_zone]
  jmp sc_drag

; fr_command(rcx = frame, edx = id, r8d = A_*): carried out, and the window painted anew
FN fr_command, 32, rbx, rsi
  mov rbx, rcx
  mov [fr_now], rcx
  movzx eax, dx
  shr edx, 16
  cmp eax, CMD_N
  jae .out
  lea r10, [commands]
  call [r10 + rax * 8]
  mov rcx, rbx
  call fr_dirty                                   ; (nothing, if it is gone)
.out:
FNEND

; ── the messages ──────────────────────────────────────────────────────────────────────────────
%macro ON 2
  cmp edx, %1
  je %2
%endmacro
; rbx = the frame, rsi = hwnd, edi = message, r12 = wParam, r13 = lParam
FN fr_proc, 32 + 64, rbx, rsi, rdi, r12, r13, r14
  mov rsi, rcx
  mov edi, edx
  mov r12, r8
  mov r13, r9
  cmp edx, WM_NCCREATE
  je .create
  mov edx, GWLP_USERDATA
  call GetWindowLongPtrW
  mov rbx, rax
  test rax, rax
  jz .default
  mov edx, edi
  ON WM_PAINT, .paint
  ON WM_ERASEBKGND, .one
  ON WM_NCHITTEST, .hittest
  ON WM_MOUSEMOVE, .move
  ON WM_SETCURSOR, .cursor
  ON WM_LBUTTONDOWN, .down
  ON WM_LBUTTONDBLCLK, .down
  ON WM_LBUTTONUP, .up
  ON WM_RBUTTONUP, .right
  ON WM_CAPTURECHANGED, .capture
  ON WM_MOUSELEAVE, .leave
  ON WM_NCMOUSEMOVE, .ncmove
  ON WM_NCMOUSELEAVE, .leave
  ON WM_NCLBUTTONDOWN, .ncdown
  ON WM_NCLBUTTONDBLCLK, .ncdown
  ON WM_NCLBUTTONUP, .ncup
  ON WM_MOUSEWHEEL, .wheel
  ON WM_KEYDOWN, .key
  ON WM_SYSKEYDOWN, .syskey
  ON WM_CHAR, .char
  ON WM_SIZE, .size
  ON WM_NCCALCSIZE, .calc
  ON WM_GETMINMAXINFO, .minmax
  ON WM_DPICHANGED, .dpi
  ON WM_ACTIVATE, .activate
  ON WM_SETTINGCHANGE, .setting
  ON WM_DWMCOLORIZATIONCOLORCHANGED, .setting
  ON WM_CLOSE, .close
  ON WM_DESTROY, .leaves
  ON WM_NCDESTROY, .destroy
  cmp edx, WM_APP + 1000
  jae .pages
  cmp edx, WM_APP
  ja .shot
.pages:
  mov rcx, rbx                                    ; what only some know: machines' answers, moves, files dropped
  mov edx, edi
  mov r8, r12
  mov r9, r13
  mov [fr_now], rbx
  call main_message                               ; -> eax = 1: rdx is the answer
  test eax, eax
  jz .default
  mov rax, rdx
  OUT
.default:
  mov rcx, rsi
  mov edx, edi
  mov r8, r12
  mov r9, r13
  call DefWindowProcW
  OUT
.zero:
  xor eax, eax
  OUT
.one:
  mov eax, 1
  OUT

.create:
  mov rbx, [r13]                                  ; CREATESTRUCT.lpCreateParams
  mov [rbx + frame_t.hwnd], rsi
  mov [rbx + frame_t.view + view_t.hwnd], rsi
  mov edx, GWLP_USERDATA
  mov r8, rbx
  call SetWindowLongPtrW
  mov rcx, rsi
  call .dpiof
  call .scale
  mov rcx, rsi
  mov edx, [rbx + frame_t.kind]
  call fr_dark
  jmp .default
.scale:                                           ; eax = its monitor's DPI
  shl eax, 16
  xor edx, edx
  mov ecx, 96
  div ecx
  mov [rbx + frame_t.view + view_t.scale], eax
  ret

.paint:
  mov rcx, rsi
  xor edx, edx
  call ValidateRect
  mov rcx, rbx
  call fr_paint
  jmp .zero

.shot:                                            ; for tests (B2R_SHOTS): WM_APP + n: a picture of it; 900: where the pointer is;
                                                  ;   901: how the monitor is scaled; 902: a fault, of ours (0) or in Windows
  cmp byte [shots], 0
  je .zero
  cmp edi, WM_APP + 900
  jne .notpointer
  mov [test_pointer + 4], r12
  mov dword [test_pointer], 1
  jmp .zero
.notpointer:
  cmp edi, WM_APP + 902
  je .fault
  cmp edi, WM_APP + 901
  jne .picture
  mov [test_dpi], r12d
  mov rbx, [frames_ptr]
.rescale:
  mov eax, r12d
  call .scale
  add rbx, frame_t_size
  mov rax, [frames_ptr]
  lea rax, [rax + FRAMES * frame_t_size]
  cmp rbx, rax
  jb .rescale
  call fr_all_dirty
  jmp .zero
.fault:
  test r12, r12
  jz .ours
  mov ecx, 65001
  xor edx, edx
  mov r8d, 1                                      ; (no text's address)
  mov r9d, 4
  lea rax, [shots]
  mov [rsp + 32], rax
  mov qword [rsp + 40], 4
  call MultiByteToWideChar
.ours:
  mov eax, [abs 8]
.picture:
  mov rcx, rbx
  call fr_paint
  lea rcx, [shots]
.shotend:
  inc rcx
  cmp byte [rcx], 0
  jne .shotend
  mov r14, rcx
  lea eax, [rdi - WM_APP]                         ; NNN.bmp
  mov r8d, 2
  mov r9d, 10
.shotdigit:
  xor edx, edx
  div r9d
  add dl, '0'
  mov [rcx + r8], dl
  dec r8d
  jns .shotdigit
  mov dword [rcx + 3], '.bmp'
  mov byte [rcx + 7], 0
  lea rcx, [rbx + frame_t.view]
  lea rdx, [shots]
  call dr_shot
  mov byte [r14], 0
  OUT

.dpiof:                                           ; rcx = a window -> eax = how its monitor is scaled, 96 for 100%
  mov eax, [test_dpi]
  test eax, eax
  jz GetDpiForWindow
  ret

; what Windows is told of a place: its own borders, the upper one, the title bar, or that it is ours
.hittest:
  mov rcx, rsi
  mov r8, r12
  mov r9, r13
  mov edx, WM_NCHITTEST
  call DefWindowProcW
  cmp eax, HTCLIENT
  jne .hitout
  call .where                                     ; the place in the window -> [rsp + 40], 44
  test dword [rbx + frame_t.flags], FL_MAX
  jnz .hitzone
  cmp dword [rbx + frame_t.kind], F_OWN
  ja .hitzone
  imul eax, [rbx + frame_t.view + view_t.scale], 5
  shr eax, 16
  cmp [rsp + 44], eax
  jge .hitzone
  mov eax, HTTOP
  OUT
.hitzone:
  mov rcx, rbx
  mov edx, [rsp + 40]
  mov r8d, [rsp + 44]
  call fr_find
  test rax, rax
  jz .hitclient
  mov ecx, [rax + zone_t.flags]
  mov eax, HTCAPTION
  test ecx, Z_CAPTION
  jnz .hitout
  mov eax, HTMAXBUTTON
  test ecx, Z_MAXBOX
  jnz .hitout
.hitclient:
  mov eax, HTCLIENT
.hitout:
  OUT
.where:                                           ; (lParam: a place on the screen)
  movsx eax, r13w
  mov [rsp + 8 + 40], eax
  mov eax, r13d
  sar eax, 16
  mov [rsp + 8 + 44], eax
  mov rcx, rsi
  lea rdx, [rsp + 8 + 40]
  sub rsp, 40
  call ScreenToClient
  add rsp, 40
  ret

; ── the mouse ──
.move:
  movsx eax, r13w
  mov ecx, r13d
  sar ecx, 16
  mov [rbx + frame_t.mx], eax
  mov [rbx + frame_t.my], ecx
  test dword [rbx + frame_t.flags], FL_TRACK
  jnz .tracked
  or dword [rbx + frame_t.flags], FL_TRACK
  mov eax, TME_LEAVE
  call .track
.tracked:
  cmp dword [rbx + frame_t.down], 0
  je .hover
  test dword [fr_down_zone + zone_t.flags], Z_DRAG | Z_FIELD
  jz .hover
  mov r8d, A_MOVE
  call .drag
  jmp .zero
.hover:
  mov r14d, [rbx + frame_t.hot]
  mov rcx, rbx
  call fr_hover
  cmp r14d, [rbx + frame_t.hot]
  je .zero
  mov rcx, rbx
  call fr_dirty
  jmp .zero
.track:                                           ; eax = TME_*
  cmp byte [shots], 0                             ; (a test's pointer isn't where it says: Windows would tell at once that it
  jne .tracks                                     ;   has left)
  mov dword [rsp + 8 + 40], 24                    ; TRACKMOUSEEVENT
  mov [rsp + 8 + 44], eax
  mov [rsp + 8 + 48], rsi
  and qword [rsp + 8 + 56], 0
  lea rcx, [rsp + 8 + 40]
  sub rsp, 40
  call TrackMouseEvent
  add rsp, 40
.tracks:
  ret
.drag:                                            ; r8d = A_*: to the command, or the field, that is held
  sub rsp, 40
  mov rcx, rbx
  mov edx, [fr_down_zone + zone_t.id]
  test dword [fr_down_zone + zone_t.flags], Z_FIELD
  jnz .dragfield
  call fr_command
  add rsp, 40
  ret
.dragfield:
  lea rdx, [fr_down_zone]
  call ed_mouse
  mov rcx, rbx
  call fr_dirty
  add rsp, 40
  ret
.leave:
  and dword [rbx + frame_t.flags], ~FL_TRACK
  or dword [rbx + frame_t.mx], -1
  or dword [rbx + frame_t.my], -1
  jmp .hover
.down:
  mov rcx, rbx
  call menu_pressed
  cmp dword [rbx + frame_t.kind], F_OWN           ; (the keyboard may be a machine's window's that lies in ours)
  ja .downhere
  call GetFocus
  cmp rax, rsi
  je .downhere
  mov rcx, rsi
  call SetFocus
.downhere:
  movsx eax, r13w
  mov ecx, r13d
  sar ecx, 16
  mov [rbx + frame_t.mx], eax
  mov [rbx + frame_t.my], ecx
  mov rcx, rbx
  call fr_hover
  and dword [rbx + frame_t.flags], ~FL_KEYS
  mov rcx, rbx
  mov edx, [rbx + frame_t.mx]
  mov r8d, [rbx + frame_t.my]
  call fr_find
  test rax, rax
  jnz .downzone
  and dword [rbx + frame_t.focus], 0              ; (next to all: no field keeps the keyboard)
  mov rcx, rbx
  call fr_dirty
  jmp .zero
.downzone:
  movups xmm0, [rax]
  movups xmm1, [rax + 16]
  mov rcx, [rax + 32]
  movups [fr_down_zone], xmm0
  movups [fr_down_zone + 16], xmm1
  mov [fr_down_zone + 32], rcx
  mov ecx, [rax + zone_t.id]
  mov [rbx + frame_t.down], ecx
  test dword [rax + zone_t.flags], Z_NOKEYS
  jnz .downkeep
  mov [rbx + frame_t.focus], ecx
.downkeep:
  mov rcx, rsi
  call SetCapture
  test dword [fr_down_zone + zone_t.flags], Z_DRAG | Z_FIELD
  jz .downdirty
  mov r8d, A_DOWN
  cmp edi, WM_LBUTTONDBLCLK
  jne .downdrag
  test dword [fr_down_zone + zone_t.flags], Z_FIELD
  jz .downdrag
  mov r8d, A_DOUBLE
.downdrag:
  call .drag
  jmp .zero
.downdirty:
  mov rcx, rbx
  call fr_dirty
  jmp .zero
.up:
  mov r14d, [rbx + frame_t.down]
  test r14d, r14d
  jz .zero
  mov dword [rbx + frame_t.down], 0
  call ReleaseCapture
  test dword [fr_down_zone + zone_t.flags], Z_DRAG | Z_FIELD
  jnz .updrag
  movsx eax, r13w
  mov ecx, r13d
  sar ecx, 16
  mov [rbx + frame_t.mx], eax
  mov [rbx + frame_t.my], ecx
  mov rcx, rbx
  call fr_hover
  cmp [rbx + frame_t.hot], r14d                   ; let go where it was pressed?
  jne .downdirty
  mov rcx, rbx
  mov edx, r14d
  xor r8d, r8d                                    ; A_CLICK
  call fr_command
  jmp .zero
.updrag:
  mov r8d, A_UP
  call .drag
  jmp .zero
.right:
  movsx edx, r13w
  mov r8d, r13d
  sar r8d, 16
  mov [rbx + frame_t.mx], edx
  mov [rbx + frame_t.my], r8d
  mov rcx, rbx
  call fr_find
  test rax, rax
  jz .zero
  test dword [rax + zone_t.flags], Z_RIGHT
  jz .zero
  mov rcx, rbx
  mov edx, [rax + zone_t.id]
  mov r8d, A_RIGHT
  call fr_command
  jmp .zero
.capture:                                         ; the mouse was taken from us while something was held
  cmp dword [rbx + frame_t.down], 0
  je .zero
  and dword [rbx + frame_t.down], 0
  test dword [fr_down_zone + zone_t.flags], Z_DRAG
  jz .downdirty
  mov r8d, A_CANCEL
  call .drag
  jmp .zero
; the maximize button is Windows', so that it offers its layouts; its look and its click are ours
.ncmove:
  call .where
  mov eax, [rsp + 40]
  mov [rbx + frame_t.mx], eax
  mov eax, [rsp + 44]
  mov [rbx + frame_t.my], eax
  cmp r12d, HTMAXBUTTON
  je .ncmine
  or dword [rbx + frame_t.mx], -1
.ncmine:
  mov eax, TME_LEAVE | TME_NONCLIENT
  call .track
  mov r14d, [rbx + frame_t.hot]
  mov rcx, rbx
  call fr_hover
  cmp r14d, [rbx + frame_t.hot]
  je .default
  mov rcx, rbx
  call fr_dirty
  jmp .default
.ncdown:
  cmp r12d, HTMAXBUTTON
  jne .default
  jmp .zero
.ncup:
  cmp r12d, HTMAXBUTTON
  jne .default
  mov rcx, rbx
  call do_MAX
  jmp .zero
.cursor:                                          ; over a field: the beam.  Over a machine's window in ours: that one's own
  cmp r12, rsi
  jne .zero
  movzx eax, r13w
  cmp eax, HTCLIENT
  jne .default
  mov rcx, rbx
  mov edx, [rbx + frame_t.mx]
  mov r8d, [rbx + frame_t.my]
  call fr_find
  mov rcx, [cur_arrow]
  test rax, rax
  jz .cursorset
  test dword [rax + zone_t.flags], Z_FIELD
  jz .cursorset
  mov rcx, [cur_beam]
.cursorset:
  call SetCursor
  jmp .one
.wheel:
  call .where
  xor r14d, r14d
.wheelpart:
  mov eax, r14d
  shl eax, 4
  lea rdx, [rbx + rax + frame_t.seen]
  mov eax, [rsp + 40]
  mov ecx, [rsp + 44]
  cmp eax, [rdx + box_t.l]
  jl .wheelnext
  cmp eax, [rdx + box_t.r]
  jge .wheelnext
  cmp ecx, [rdx + box_t.t]
  jl .wheelnext
  cmp ecx, [rdx + box_t.b]
  jge .wheelnext
  mov eax, r12d
  sar eax, 16                                     ; 120 a notch, away from the hand
  imul ecx, [rbx + frame_t.view + view_t.scale], 72
  sar ecx, 16
  imul eax, ecx
  add eax, [rbx + frame_t.rest + r14 * 4]
  cdq
  mov ecx, 120
  idiv ecx
  mov [rbx + frame_t.rest + r14 * 4], edx
  mov ecx, [rbx + frame_t.scroll + r14 * 4]
  sub ecx, eax
  xor eax, eax
  test ecx, ecx
  cmovs ecx, eax
  cmp ecx, [rbx + frame_t.ends + r14 * 4]
  cmovg ecx, [rbx + frame_t.ends + r14 * 4]
  mov [rbx + frame_t.scroll + r14 * 4], ecx
  mov rcx, rbx
  call fr_dirty
  jmp .zero
.wheelnext:
  inc r14d
  cmp r14d, SCROLLS
  jb .wheelpart
  jmp .pages

; ── the keyboard ──
.syskey:                                          ; (with Alt: Windows', but for Ctrl+Alt+Enter)
  cmp r12d, VK_RETURN
  jne .default
.key:
  mov [fr_now], rbx
  cmp r12d, VK_ESCAPE
  jne .notesc
  cmp dword [rbx + frame_t.down], 0               ; while something is held: as it was
  je .notesc
  test dword [fr_down_zone + zone_t.flags], Z_DRAG
  jz .notesc
  mov dword [rbx + frame_t.down], 0
  call ReleaseCapture
  mov r8d, A_CANCEL
  call .drag
  jmp .zero
.notesc:
  mov rcx, rbx
  call fr_focus                                   ; the zone with the keyboard -> rax
  mov r14, rax
  test rax, rax
  jz .kindkey
  test dword [rax + zone_t.flags], Z_FIELD
  jz .kindkey
  mov rcx, rbx
  mov rdx, rax
  mov r8d, r12d
  call ed_key
  test eax, eax
  jnz .keydone
.kindkey:
  call kind_of
  mov rcx, rbx
  mov edx, r12d
  call [rax + kind_t.key]
  test eax, eax
  jnz .keydone
  cmp r12d, VK_TAB
  je .tab
  test r14, r14
  jz .zero
  test dword [rbx + frame_t.flags], FL_KEYS       ; (what was only clicked takes the arrows too)
  jz .arrows
  mov r8d, A_CLICK
  cmp r12d, VK_RETURN
  je .keyclick
  cmp r12d, VK_SPACE
  je .keyclick
.arrows:
  test dword [r14 + zone_t.flags], Z_DRAG
  jz .row
  mov r8d, A_LESS
  cmp r12d, VK_LEFT
  je .keyclick
  cmp r12d, VK_DOWN
  je .keyclick
  mov r8d, A_MORE
  cmp r12d, VK_RIGHT
  je .keyclick
  cmp r12d, VK_UP
  jne .zero
.keyclick:
  mov rcx, rbx
  mov edx, [r14 + zone_t.id]
  call fr_command
  jmp .zero
.keydone:
  mov rcx, rbx
  call fr_dirty
  jmp .zero
; an arrow in a row of choices (the machines, the settings' pages, the values of one setting, the tabs): the keyboard
; goes to the one beside it.  They have the same command, and the upper byte of its argument
.row:
  mov r8d, -zone_t_size
  cmp r12d, VK_UP
  je .beside
  cmp r12d, VK_LEFT
  je .beside
  neg r8d
  cmp r12d, VK_DOWN
  je .beside
  cmp r12d, VK_RIGHT
  jne .zero
.beside:
  movsxd r8, r8d
  mov r9, [rbx + frame_t.zones]
  imul r10d, [rbx + frame_t.zones_n], zone_t_size
  add r10, r9
  mov rax, r14
.nextbeside:
  add rax, r8
  cmp rax, r9
  jb .zero
  cmp rax, r10
  jae .zero
  mov ecx, [rax + zone_t.id]
  xor ecx, [r14 + zone_t.id]
  jz .nextbeside
  test ecx, 0xff00ffff
  jnz .nextbeside
  test dword [rax + zone_t.flags], Z_NOKEYS | Z_CAPTION
  jnz .nextbeside
  jmp .tabset
; Tab: the next zone that takes the keyboard, in the order they were painted; with Shift the one before
.tab:
  mov ecx, VK_SHIFT
  call GetKeyState
  mov r8d, zone_t_size
  test ax, ax
  jns .tabway
  neg r8
.tabway:
  movsxd r8, r8d
  mov r9, [rbx + frame_t.zones]
  imul r10d, [rbx + frame_t.zones_n], zone_t_size
  test r10d, r10d
  jz .zero
  add r10, r9                                     ; their end
  mov rax, r14
  test rax, rax
  jnz .tabon
  mov rax, r9                                     ; none has it: from the first, or the last, on
  sub rax, zone_t_size
  test r8, r8
  jns .tabon
  mov rax, r10
.tabon:
  mov ecx, ZONES
.tabnext:
  add rax, r8
  cmp rax, r10
  jb .tablow
  mov rax, r9
.tablow:
  cmp rax, r9
  jae .tabthis
  lea rax, [r10 - zone_t_size]
.tabthis:
  test dword [rax + zone_t.flags], Z_NOKEYS | Z_CAPTION
  jz .tabset
  dec ecx
  jnz .tabnext
  jmp .zero
.tabset:
  mov ecx, [rax + zone_t.id]
  mov [rbx + frame_t.focus], ecx
  or dword [rbx + frame_t.flags], FL_KEYS | FL_SEEK
  test dword [rax + zone_t.flags], Z_FIELD
  jz .keydone
  mov rcx, rbx                                    ; a field: all of it is chosen
  mov rdx, rax
  mov r8d, A_CLICK
  call ed_mouse
  jmp .keydone
.char:
  mov [fr_now], rbx
  mov rcx, rbx
  call fr_focus
  test rax, rax
  jz .pages                                       ; (a console's, main_message)
  test dword [rax + zone_t.flags], Z_FIELD
  jz .pages
  mov rcx, rbx
  mov rdx, rax
  mov r8d, r12d
  call ed_char
  jmp .keydone

; ── size, monitor, colours ──
.calc:                                            ; its title bar is part of our area
  test r12, r12
  jz .default
  cmp dword [rbx + frame_t.kind], F_OWN
  ja .zero                                        ; (all of the window)
  mov r14d, [r13 + box_t.t]
  mov rcx, rsi
  mov edx, edi
  mov r8, r12
  mov r9, r13
  call DefWindowProcW
  mov [r13 + box_t.t], r14d
  mov rcx, rsi
  call IsZoomed
  test eax, eax
  jz .zero
  mov rcx, rsi                                    ; maximized: Windows lets the borders lie outside of the monitor
  call .dpiof
  mov r14d, eax
  mov ecx, SM_CYSIZEFRAME
  mov edx, eax
  call GetSystemMetricsForDpi
  add [r13 + box_t.t], eax
  mov ecx, SM_CXPADDEDBORDER
  mov edx, r14d
  call GetSystemMetricsForDpi
  add [r13 + box_t.t], eax
  jmp .zero
.size:
  and dword [rbx + frame_t.flags], ~FL_MAX
  cmp r12d, SIZE_MAXIMIZED
  jne .sizeset
  or dword [rbx + frame_t.flags], FL_MAX
.sizeset:
  movzx eax, r13w
  mov [rbx + frame_t.view + view_t.w], eax
  mov eax, r13d
  shr eax, 16
  mov [rbx + frame_t.view + view_t.h], eax
  mov rcx, rsi
  call IsWindowVisible
  test eax, eax
  jz .zero
  mov rcx, rbx                                    ; (at once: nothing old is seen in the new size)
  call fr_paint
  jmp .zero
.minmax:
  call kind_of
  mov ecx, [rax + kind_t.minw]
  test ecx, ecx
  jz .default
  imul ecx, [rbx + frame_t.view + view_t.scale]
  shr ecx, 16
  mov [r13 + 24], ecx                             ; MINMAXINFO.ptMinTrackSize
  mov ecx, [rax + kind_t.minh]
  imul ecx, [rbx + frame_t.view + view_t.scale]
  shr ecx, 16
  mov [r13 + 28], ecx
  jmp .zero
.dpi:
  movzx eax, r12w
  call .scale
  and dword [rbx + frame_t.titled], 0             ; (its icon in another size)
  mov rcx, rsi
  xor edx, edx
  mov r8d, [r13 + box_t.l]
  mov r9d, [r13 + box_t.t]
  mov eax, [r13 + box_t.r]
  sub eax, r8d
  mov [rsp + 32], eax
  mov eax, [r13 + box_t.b]
  sub eax, r9d
  mov [rsp + 40], eax
  mov dword [rsp + 48], SWP_NOZORDER | SWP_NOACTIVATE
  call SetWindowPos
  mov rcx, rbx
  call fr_dirty
  jmp .zero
.activate:
  test r12w, r12w
  jnz .active
  test r13, r13                                   ; a menu of its own is in front now: it still looks like the active one
  jz .inactive
  mov rcx, [frames_ptr]
.menu:
  cmp [rcx + frame_t.hwnd], r13
  jne .nextmenu
  cmp dword [rcx + frame_t.kind], F_MENU
  jne .nextmenu
  cmp [rcx + frame_t.owner], rbx
  je .activated
.nextmenu:
  add rcx, frame_t_size
  mov rax, [frames_ptr]
  lea rax, [rax + FRAMES * frame_t_size]
  cmp rcx, rax
  jb .menu
.inactive:
  and dword [rbx + frame_t.flags], ~FL_ACTIVE
  jmp .activated
.active:
  or dword [rbx + frame_t.flags], FL_ACTIVE
.activated:
  mov rcx, rbx
  call fr_dirty
  jmp .pages
.setting:
  call fr_theme
  jmp .default

; ── the end ──
.close:
  call kind_of
  mov rcx, rbx
  mov [fr_now], rbx
  call [rax + kind_t.closing]
  jmp .zero
.leaves:                                          ; its window is still whole: the machines' come out of it, and the drawing ends
  mov rcx, rbx
  call hosts_leave
  lea rcx, [rbx + frame_t.view]
  call dr_close
  jmp .zero
.destroy:
  mov rcx, rsi
  mov edx, GWLP_USERDATA
  xor r8d, r8d
  call SetWindowLongPtrW
  mov qword [rbx + frame_t.hwnd], 0
  mov qword [rbx + frame_t.owner], 0
  jmp .default
FNEND

; fr_focus(rcx = frame) -> rax = the zone that has the keyboard, or 0
fr_focus:
  mov edx, [rcx + frame_t.focus]
  test edx, edx
  jz .none
  mov r8d, [rcx + frame_t.zones_n]
  mov rax, [rcx + frame_t.zones]
.zone:
  test r8d, r8d
  jz .none
  cmp [rax + zone_t.id], edx
  je .out
  add rax, zone_t_size
  dec r8d
  jmp .zone
.none:
  xor eax, eax
.out:
  ret
STEPS_OVER                                        ; (steps.inc)
