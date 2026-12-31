;
; control.asm - B2R's control thread: what a person chooses in the window's menu or drops on the
; window, and what other programs ask of a running B2R, done where it may take its time
;
; ════════════════════════════════════════════════════════════════════════════════════════════════
;  Neither the window's thread (gfx/screen.asm: the display) nor the main one (the devices) may wait
;  for a dialog to be answered or for a slow disk.  So that is this thread's work.  It has a
;  message-only window, class b2r_control, and everything comes to it as a message, one after
;  another:
;    - an item of the menu of the window's title bar: the CD-ROM drives' (host/media.asm), copying
;      files (host/copyui.asm), the shared folders (host/shareui.asm), and the desktop's size (host/
;      sizeui.asm).  One at a time: while a dialog is open, others do nothing;
;    - files dropped on the window (host/copyui.asm, host/drop.asm), also while a dialog is open.
;      Windows sends them as WM_DROPFILES, the old way, and that is the better one here: it is always
;      a copy, the files on Windows stay, and the window's thread has no part in the drag.  (OLE's way,
;      a drop target of our own, would tell us where the pointer is while it is still over the window)
;    - another program's request, WM_COPYDATA to the window of that class that is the emulator's
;      process's (MC_*, tools/drive.py), also while a dialog is open;
;    - from the main thread: a CD's file that is done with;
;    - from B2R's interface, if that runs the machine: that it is to end (host/page.asm).
;
;  What of this belongs to the machine (a disc in a drive, the display board's EEPROM) only the main
;  thread may touch, between the CPUs' turns, with the devices held.  So this thread asks it to
;  (ctl_ask), and it does that in ctl_tick, in its next turn of the host side.
;
;  Closing.  A window that closes ends the run, as the power switch does: so while IRIX is up, whoever
;  closes one is asked first (closing).  That question has a thread of its own, since a disk that
;  keeps this one waiting is a good reason to close the window.
; ════════════════════════════════════════════════════════════════════════════════════════════════
;

%include "control.inc"
%include "dialog.inc"
%include "page.inc"
%include "cold.inc"                               ; (sys/: shorter instructions)
%include "wtext.inc"                              ; (sys/: WSTR)

default rel
bits 64

global ctl_init, ctl_start, ctl_ask, ctl_tick, g_ctl_hwnd

extern g_scr_menu, g_scr_popup, g_scr_syscmd, g_scr_drop, g_scr_out, g_scr_close ; (gfx/screen.asm)
extern g_vk_closed, g_vk_quiet
extern media_menu, media_shown, media_chosen, media_request, media_closed ; (host/media.asm)
extern copyui_menu, copyui_chosen, copyui_dropped, copyui_request ; (host/copyui.asm)
extern shareui_menu, shareui_shown, shareui_chosen, shareui_request ; (host/shareui.asm)
extern sizeui_menu, sizeui_popup, sizeui_chosen, sizeui_request ; (host/sizeui.asm)
extern out_push, out_request                      ; (host/dragout.asm)
extern page_tick, page_menus, page_insert, page_stop ; (host/page.asm)
extern dlg_tell                                   ; (host/dialog.asm)
extern os_up                                      ; (host/b2r.asm)
extern os_thread                                  ; (sys/osutil.asm)
extern GetModuleHandleA, RegisterClassExW, CreateWindowExW, DefWindowProcW, GetMessageW
extern DispatchMessageW, PostMessageW, GetSystemMenu, AppendMenuW
extern CreateEventA, SetEvent, WaitForSingleObject, CloseHandle

WM_COPYDATA   equ 0x004a
HWND_MESSAGE  equ -3
MF_SEPARATOR  equ 0x0800

ASK_MAX       equ 5000                            ; ms: the longest a question waits to be taken up
RQ_NONE       equ 0                               ; rq_state: nothing is asked,
RQ_ASKED      equ 1                               ;   asked (the control thread's to take back),
RQ_TAKEN      equ 2                               ;   being done

section .rdata
WSTR w_class, "b2r_control"
WSTR w_close, `IRIX hasn't been shut down.\n\nClosing the window now is like `, \
              "switching the machine off while it runs: whatever isn't saved is ", \
              "lost. To shut IRIX down first, use the System menu of its ", \
              `Toolchest.\n\nClose the window anyway?`

section .bss
alignb 8
g_ctl_hwnd:   resq 1                              ; the control thread's window (0: not yet)
rq_event:     resq 1                              ; ctl_ask's: set when what was asked is done,
rq_what:      resq 1                              ;   the function,
rq_with:      resq 1                              ;   what it is given,
rq_answer:    resd 1                              ;   what it answered,
rq_state:     resd 1                              ;   and how far that is (written last)
busy:         resd 1                              ; 1: something chosen in the menu is being done
asking:       resd 1                              ; 1: whether a window may close is being asked
alignb 8
wc:           resb 80                             ; a WNDCLASSEXW
msg:          resb 48                             ; a MSG

section .text

; ctl_init(): before the window is made, if one is: its menu gets our items, and files can be dropped
; on it and dragged out of it (the main thread)
ctl_init:
  lea rax, [menu]
  mov [g_scr_menu], rax
  lea rax, [sizeui_popup]
  mov [g_scr_popup], rax
  lea rax, [syscmd]
  mov [g_scr_syscmd], rax
  lea rax, [drop]
  mov [g_scr_drop], rax
  lea rax, [out_push]
  mov [g_scr_out], rax
  lea rax, [closing]
  mov [g_scr_close], rax
  ret

; ctl_start(): the control thread (the main thread, once the machine is there)
ctl_start:
  sub rsp, 40
  xor ecx, ecx                                    ; (it resets itself)
  xor edx, edx
  xor r8d, r8d
  xor r9d, r9d
  call CreateEventA
  mov [rq_event], rax
  lea rcx, [ctl_thread]
  xor edx, edx
  xor r8d, r8d
  call os_thread
  add rsp, 40
  ret

; ctl_tick(): with every turn of the host side (host/b2r.asm; the main thread, with the devices
; held): what the control thread asks, done
ctl_tick:
  cmp dword [rq_state], RQ_ASKED
  jne page_tick                                   ; (what the interface sees of the machine)
  mov eax, RQ_ASKED
  mov ecx, RQ_TAKEN
  lock cmpxchg [rq_state], ecx
  jne page_tick                                   ; (taken back)
  sub rsp, 40
  mov rcx, [rq_with]
  call [rq_what]
  mov [rq_answer], eax
  mov rcx, [rq_event]
  call SetEvent
  add rsp, 40
  jmp page_tick

; eax = ctl_ask(rcx = a function, rdx = what it is given, in rcx): the main thread has called it, in
; ctl_tick, and this is what it answered; ASK_SILENT: it hasn't, since the machine stands still, and
; won't.  The control thread's alone: one question at a time
ctl_ask:
  sub rsp, 40
  mov [rq_what], rcx
  mov [rq_with], rdx
  mov dword [rq_state], RQ_ASKED                  ; (last: x86 keeps stores in order)
  mov rcx, [rq_event]
  mov edx, ASK_MAX
  call WaitForSingleObject
  test eax, eax
  jz .done
  mov eax, RQ_ASKED                               ; taken back, unless it is just being done
  xor ecx, ecx
  lock cmpxchg [rq_state], ecx
  mov eax, ASK_SILENT
  je .out
  mov rcx, [rq_event]
  mov edx, -1
  call WaitForSingleObject
.done:
  mov dword [rq_state], RQ_NONE
  mov eax, [rq_answer]
.out:
  add rsp, 40
  ret

; menu(rcx = a window just made, edx = its number): our items in its title bar's menu (the window's
; thread)
menu:
  push rbx
  push rsi
  push rdi
  sub rsp, 32
  mov rsi, rcx
  mov edi, edx
  xor edx, edx
  call GetSystemMenu
  mov rbx, rax
  mov rcx, rax
  mov edx, MF_SEPARATOR
  xor r8d, r8d
  xor r9d, r9d
  call AppendMenuW
  mov rcx, rbx
  mov edx, edi
  call media_menu
  mov rcx, rbx
  call copyui_menu
  mov rcx, rbx
  mov edx, edi
  call shareui_menu
  mov rcx, rbx
  mov edx, edi
  call sizeui_menu
  mov rcx, rsi
  call page_menus
  mov rcx, [g_ctl_hwnd]                           ; (made anew, once the control thread was there)
  test rcx, rcx
  jz .out
  mov edx, WM_MENUS
  xor r8d, r8d
  xor r9d, r9d
  call PostMessageW
.out:
  BACK 32, rbx, rsi, rdi

; eax = syscmd(rcx = a window, edx = WM_SYSCOMMAND's item): 1: one of ours, for the control thread
; to do (the window's thread)
syscmd:
  mov r8d, edx
  and r8d, 0xfff0
  lea eax, [r8 - MENU_DRIVES]
  cmp eax, 0xf000 - MENU_DRIVES
  jae .no
  sub rsp, 40
  mov r9, rcx
  mov rcx, [g_ctl_hwnd]
  test rcx, rcx
  jz .yes
  mov edx, WM_CHOSEN
  call PostMessageW
.yes:
  mov eax, 1
  add rsp, 40
  ret
.no:
  xor eax, eax
  ret

; drop(rcx = a window, rdx = an HDROP): files dropped on it, for the control thread to take (the
; window's thread)
drop:
  mov r8, rdx
  mov r9, rcx
  mov rcx, [g_ctl_hwnd]
  test rcx, rcx
  jz .ret                                         ; (not in B2R's first moment)
  mov edx, WM_DROPPED
  jmp PostMessageW
.ret:
  ret

; eax = closing(rcx = a window that somebody closes): 0: it can go; 1: IRIX is up, so they are asked
; (the window's thread).  A test's window (-N) goes at once
closing:
  xor eax, eax
  cmp [g_vk_quiet], eax
  jne .ret
  call os_up                                      ; (keeps rcx)
  test eax, eax
  jz .ret
  mov edx, eax
  xchg [asking], edx
  test edx, edx
  jnz .ret                                        ; (they are being asked: another pipe's window)
  sub rsp, 40
  mov rdx, rcx
  lea rcx, [close_ask]
  xor r8d, r8d
  call os_thread
  test rax, rax
  jz .no_thread
  mov rcx, rax
  call CloseHandle
  mov eax, 1
  add rsp, 40
.ret:
  ret
.no_thread:                                       ; (nobody can be asked: it closes)
  mov [asking], eax
  add rsp, 40
  ret

; DWORD close_ask(rcx = the window): the question, on a thread of its own.  Without an answer (Windows
; has no room for a message) the window closes, as it would without the question
close_ask:
  sub rsp, 40
  lea rdx, [w_close]
  mov r8d, MB_YESNO | MB_ICONWARNING | MB_DEFBUTTON2
  call dlg_tell
  and dword [asking], 0
  cmp eax, IDNO
  je .stays
  mov dword [g_vk_closed], 1
.stays:
  xor eax, eax
  add rsp, 40
  ret

; DWORD ctl_thread(): its window, then its messages for the rest of the run
ctl_thread:
  push rbx
  sub rsp, 96
  xor ecx, ecx
  call GetModuleHandleA
  mov rbx, rax
  lea rcx, [wc]
  mov dword [rcx], 80                             ; cbSize
  lea rax, [ctl_proc]
  mov [rcx + 8], rax                              ; lpfnWndProc
  mov [rcx + 24], rbx                             ; hInstance
  lea rax, [w_class]
  mov [rcx + 64], rax                             ; lpszClassName
  call RegisterClassExW
  xor ecx, ecx
  lea rdx, [w_class]
  mov r8, rdx
  xor r9d, r9d
  mov [rsp + 32], r9
  mov [rsp + 40], r9
  mov [rsp + 48], r9
  mov [rsp + 56], r9
  mov qword [rsp + 64], HWND_MESSAGE
  mov [rsp + 72], r9
  mov [rsp + 80], rbx
  mov [rsp + 88], r9
  call CreateWindowExW
  mov [g_ctl_hwnd], rax
  call media_shown
  call shareui_shown
.loop:
  lea rcx, [msg]
  xor edx, edx
  xor r8d, r8d
  xor r9d, r9d
  call GetMessageW
  test eax, eax
  jle .out
  lea rcx, [msg]
  call DispatchMessageW
  jmp .loop
.out:
  xor eax, eax
  BACK 96, rbx

; LRESULT ctl_proc(hwnd, msg, wparam, lparam).  (Also from inside a dialog's or a message's own loop)
ctl_proc:
  cmp edx, WM_COPYDATA
  je .ask
  cmp edx, WM_CLOSED
  je .closed
  cmp edx, WM_DROPPED
  je .dropped
  cmp edx, WM_STOPIT
  je .stop
  cmp edx, WM_MENUS
  je .menus
  cmp edx, WM_INSERT
  je .insert
  cmp edx, WM_CHOSEN
  jne DefWindowProcW
  xor eax, eax
  cmp [busy], eax
  jne .ret
  sub rsp, 40
  inc dword [busy]
  mov ecx, r8d
  mov rdx, r9
  lea rax, [media_chosen]
  lea r8, [copyui_chosen]
  cmp ecx, MENU_COPY
  cmovae rax, r8
  lea r8, [shareui_chosen]
  cmp ecx, MENU_SHARE
  cmovae rax, r8
  lea r8, [sizeui_chosen]
  cmp ecx, MENU_SIZE
  cmovae rax, r8
  call rax
  and dword [busy], 0
  xor eax, eax
  add rsp, 40
.ret:
  ret
.ask:
  mov rcx, r9
  cmp qword [rcx], MC_SIZE
  jae sizeui_request
  cmp qword [rcx], MC_OUT
  jae out_request
  cmp qword [rcx], MC_SHARE
  jae shareui_request
  cmp qword [rcx], MC_PUT
  jae copyui_request
  jmp media_request
.dropped:
  sub rsp, 40
  mov rcx, r9
  mov rdx, r8
  call copyui_dropped
  xor eax, eax
  add rsp, 40
  ret
.stop:
  sub rsp, 40
  mov ecx, r8d
  call page_stop
  xor eax, eax
  add rsp, 40
  ret
.insert:
  sub rsp, 40
  mov ecx, r8d
  call page_insert
  xor eax, eax
  add rsp, 40
  ret
.menus:
  sub rsp, 40
  call media_shown
  call shareui_shown
  xor eax, eax
  add rsp, 40
  ret
.closed:
  sub rsp, 40
  mov rcx, r9
  call media_closed
  xor eax, eax
  add rsp, 40
  ret
