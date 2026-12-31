;
; dragouttest.asm - files dragged out of B2R's window (host/dragout.asm, host/xclient.asm) without the
; emulator, as a DLL: what they need of the other modules and of Windows, for test/dragouttest.py, which
; plays IRIX's X server, its desktop, the copier, Windows and the person (build.ps1 -Test)
;
;  Nearly all of that are functions of the test's own (theirs.inc).  g_places says where the fields are
;  that it reads and writes.  Memory, files and folders are Windows' own.
;
%include "link.inc"
%include "copy.inc"
%include "control.inc"
%include "screen.inc"
%include "theirs.inc"

default rel
bits 64

global g_places, g_real, g_fail, g_blocks, g_windows, g_scr_press
global VirtualAlloc, VirtualFree

section .data
align 8
g_real:       dq 0, 0                             ; Windows' VirtualAlloc and VirtualFree
g_fail:       dd 0                                ; n: the nth VirtualAlloc from now on fails
g_blocks:     dd 0                                ; blocks of memory that nobody has freed
g_scr_press:  dd 0
g_places:     dd tc_t.state, tc_t.err, tc_t.eof, tc_t.news, tc_t_size
              dd cj_t.hwnd, cj_t.win, cj_t.names, cj_t.globs, cj_t.kind, cj_t.flags, cj_t.user, cj_t.dir
              dd cj_t_size
              dd win_t.hwnd, WM_SCR_ESC, MC_OUT, MC_OUTED

section .bss
alignb 8
g_windows:    resb 2 * win_t_size

section .text
THEIRS link_open, link_put, link_get, link_shut, link_close, link_wait
THEIRS scr_leave, scr_return, scr_let_go, scr_keep, scr_over, scr_pressed
THEIRS copy_new, copy_queue, copy_answer, copy_stop, copy_name
THEIRS ole_fn, drop_say
THEIRS GetTickCount64, Sleep, CloseHandle, GetTempPathW, LoadLibraryExA, GetProcAddress
THEIRS RegisterClassExW, DefWindowProcW, PostMessageW, DispatchMessageW
THEIRS ReleaseCapture
STACKED CreateThread, CreateWindowExW, PeekMessageW, MsgWaitForMultipleObjects
THEIRS_END

VirtualAlloc:
  STACK
  cmp dword [g_fail], 0
  je .go
  dec dword [g_fail]
  jnz .go
  xor eax, eax
  ret
.go:
  lock inc dword [g_blocks]
  jmp [g_real]

VirtualFree:
  STACK
  lock dec dword [g_blocks]
  jmp [g_real + 8]
