;
; screentest.asm - B2R's window with the mouse and the keyboard (gfx/screen.asm) without a window, as a
; DLL: what it needs of the other modules and of Windows, for test/screentest.py, which plays Windows,
; the person, the guest, and the host that takes dragged files out of the window (build.ps1 -Test)
;
;  Nearly all of that are functions of the test's own (theirs.inc).  A pipe's block is the test's, too, and
;  has only what the window looks at.  g_places says where the fields are that the test reads and writes.
;
%include "gfx.inc"
%include "screen.inc"
%include "page.inc"
%include "theirs.inc"

default rel
bits 64

global g_places, g_pipes, g_npipes, g_vk_nowin, g_vk_none, g_spoilt, call_it, sized, spot, vof_room
global owned
extern scr_sized, scr_spot, win_own
global vk_lut, g_vk_dirty, g_vk_shot, g_vk_cap, g_cur_seq, g_cur_cmd, g_vof_w, g_vof_h, g_pipe_no

PIPE_STATE vk                                     ; (all in one part of the block, wherever they are in
vk_lut:     resq 1                                ; B2R)
g_vk_dirty: resd 1
g_vk_shot:  resd 1
g_vk_cap:   resd 1
g_cur_seq:  resd 1
g_cur_cmd:  resd 1
g_vof_w:    resd 1
g_vof_h:    resd 1
g_pipe_no:  resd 1
PIPE_STATE_END
PIPE_EXTERN scr_win, scr_x, scr_y                 ; (gfx/screen.asm's: where its display is)

section .data
align 8, db 0
g_pipes:      times PIPES_MAX dq 0
g_npipes:     dd 0
g_vk_nowin:   dd 0
g_vk_none:    dd 0
g_spoilt:     dd 0                                ; registers that a function should have kept
g_places:     dd pipe_t_size, PIPE_OFS(vk_lut), PIPE_OFS(g_cur_seq), PIPE_OFS(g_cur_cmd), PIPE_OFS(g_vof_w)
              dd PIPE_OFS(g_vof_h), PIPE_OFS(g_pipe_no), DISPLAY_WORDS, CUR_RAM, CUR_COL
              dd win_t_size, win_t.hwnd, win_t.w, win_t.h, WM_SCR_ESC
              dd PIPE_OFS(scr_win), PIPE_OFS(scr_x), PIPE_OFS(scr_y), PIPES_MAX
              dd WM_SCR_SIZE, MENU_FULL, MENU_ACTUAL, win_t.stale, win_t.cw, win_t.ch, win_t.big, WM_SCR_AGAIN
              dd win_t.hidden, WM_SCR_HOST, WM_SCR_FULL, WM_SCR_FRONT, WM_SCR_UNDER, WM_HOSTED, STALE_LOST

section .text
THEIRS out_told, close_asked, vof_room_of
THEIRS os_thread, log_str, log_nl, vk_init, vk_pipe, vk_show, vt_none
THEIRS GetModuleHandleA, RegisterClassExA, DefWindowProcA, ShowWindow, GetMessageA, TranslateMessage
THEIRS DispatchMessageA, AdjustWindowRect, LoadCursorA, LoadIconA, CreateEventA, SetEvent, WaitForSingleObject
THEIRS RegisterRawInputDevices, SetWindowsHookExA, UnhookWindowsHookEx, CallNextHookEx, ClipCursor
THEIRS GetClientRect, MapWindowPoints, SetCursor, SetWindowTextA, GetWindowRect, IsIconic, GetKeyState
THEIRS GetAsyncKeyState, GetSystemMetrics, WindowFromPoint, GetForegroundWindow, SetForegroundWindow
THEIRS DwmGetWindowAttribute, SetProcessDpiAwarenessContext, SetTimer, KillTimer, SetCursorPos
THEIRS GetCursorPos, ScreenToClient, ClientToScreen, DestroyCursor, MonitorFromWindow, GetMonitorInfoW
THEIRS EnumDisplaySettingsW, QueryPerformanceCounter, QueryPerformanceFrequency, PostMessageA
THEIRS IsZoomed, GetWindowLongPtrA, SetWindowLongPtrA, GetWindowPlacement, SetWindowPlacement
THEIRS GetSystemMenu, AppendMenuA, GetTickCount
THEIRS SetParent, SetFocus, IsWindow, PostThreadMessageA, GetCurrentThreadId, GetCurrentProcessId
STACKED CreateWindowExA, SetWindowPos, GetRawInputData, CreateIconFromResourceEx
THEIRS_END

; eax = vof_room(ecx = w, edx = h) (gfx/vof.asm's): the test's vof_room_of is told the pipe as well
vof_room:
  mov r8d, [g_pipe_no]
  jmp vof_room_of

; sized(rcx = a pipe's block), owned(the same), and eax = spot(rcx = a window's handle, edx = x, r8d = y):
; scr_sized, win_own and scr_spot, which have their arguments elsewhere
sized:
  push rbp
  mov rbp, rcx
  call scr_sized
  pop rbp
  ret
owned:
  push rbp
  mov rbp, rcx
  call win_own
  pop rbp
  ret
spot:
  mov eax, edx
  mov edx, r8d
  jmp scr_spot

; rax = call_it(rcx = a function, rdx = its four arguments): what a function has to keep of its caller's
; registers has values of the test's own meanwhile, and g_spoilt counts those that it has changed
MARK          equ 0x7a7a7a7a00000000
%macro KEPT 2                                     ; a register, and which one
  mov rcx, MARK + %2
  cmp %1, rcx
  je %%same
  inc dword [g_spoilt]
%%same:
%endmacro
call_it:
  push rbx
  push rbp
  push rsi
  push rdi
  push r12
  push r13
  push r14
  push r15
  sub rsp, 40
  mov rax, rcx
  mov rcx, [rdx]
  mov r8, [rdx + 16]
  mov r9, [rdx + 24]
  mov rdx, [rdx + 8]
  mov rbx, MARK + 1
  mov rbp, MARK + 2
  mov rsi, MARK + 3
  mov rdi, MARK + 4
  mov r12, MARK + 5
  mov r13, MARK + 6
  mov r14, MARK + 7
  mov r15, MARK + 8
  call rax
  KEPT rbx, 1
  KEPT rbp, 2
  KEPT rsi, 3
  KEPT rdi, 4
  KEPT r12, 5
  KEPT r13, 6
  KEPT r14, 7
  KEPT r15, 8
  add rsp, 40
  pop r15
  pop r14
  pop r13
  pop r12
  pop rdi
  pop rsi
  pop rbp
  pop rbx
  ret
