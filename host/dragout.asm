;
; dragout.asm - files dragged out of B2R's window: IRIX's desktop begins the drag, and it goes on in
; Windows, to a folder there or to a program.  docs/files.md "Drags out"
;
; ════════════════════════════════════════════════════════════════════════════════════════════════
;  To the person it is one movement with one button held, but it is two drags.  The first is IRIX's:
;  its desktop drags icons, with Motif, as far as the edge of its screen.  The second is Windows'
;  (OLE's), of the same files, from there on.
;
;  When.  The window tells that the mouse pushes on past its edge with a button held (gfx/screen.asm,
;  g_scr_out).  Only IRIX knows whether files are dragged then, or somebody selects text, or draws.  So
;  B2R asks its X server, as a client of it (host/xclient.asm), on a thread of its own, since the
;  window's may not wait for IRIX.  The answer is there at one of the next pushes.
;
;  What is dragged (names).  As long as icons are dragged, their program has the selection
;  _SGI_ICON_DRAG.  Asked for it as _SAVE, which is how the desktop writes icons into a file, it says
;  for each "Category:File Name:/a/path ..." with a 0 after it (records).  It has the same as _SGI_ICON,
;  but that is for the program on which the icons were dropped: the desktop takes whoever asks for it
;  for that one, and ends its picture of the drag.  Only files and folders of this machine can go to
;  Windows: not a printer or a person, and not what another machine has (Host:).
;  6.5's desktop has no such selection, and doesn't know _SAVE.  It has the one that Motif gives to every
;  drag, which is in a table that Motif keeps for all programs on the display, with the time when the
;  drag began, or 0 if none is on (motif).  Asked for that as _SGI_ICON it says the same, and ends
;  nothing.  It says Host: for its own machine, too; but it has made an atom of that one's name (here).
;
;  Whether there is a drag (is_on).  That the selection has an owner isn't enough: if a drag is cancelled
;  where there is no window under the pointer at all, Motif forgets to end it, and the selection stays
;  for good.  But Motif also has the keyboard for as long as it drags.  B2R asks the server for the
;  keyboard, too, and for a window that isn't shown, so it never gets it: either another program has it,
;  or the window can't be seen.  Both together are a drag.
;  CONFIRMED: read out of IRIX 5.3's and 6.2's libXm, libdesktopIcon and desktopManager, with IDA,
;  2026-12-16; and for 6.5.22, seen in drags there, 2026-12-17.
;
;  Outside.  IRIX's drag goes on all the time that the files are outside, with the button down and the
;  pointer at the edge.  If the person comes back, still holding the button, it goes on there as if they
;  had never been away.  When they let go in Windows, or give up there, B2R ends it: it types Escape in
;  IRIX, which cancels a drag of Motif's, and lets the button go when X says that there is no drag any
;  more (ends).  The other way about, the icons would be dropped at the edge, and the desktop would put
;  them there.  If the drag doesn't end, the button stays down, until the person's next click in the
;  window: they see where the icons are, and drop them where they want them.
;
;  When the files are copied (take).  A program in Windows gets files as their paths (CF_HDROP), and may
;  open them at once.  So they have to be there when they are dropped.  Windows asks the source of a drag
;  again and again whether it goes on (QueryContinueDrag), and the answer may take its time: when the
;  button is up, B2R copies the files (host/copy.asm: IRIX's own tar, over B2R's link), and then it
;  says "dropped".  Until then no other program waits for anything.  Not earlier: what the files only pass
;  over isn't where they go, and copying all of them for nothing can take long.  The mouse isn't the
;  drag's any more from then on: as long as Windows follows it, every click in a window of B2R's would
;  go to the drag, and so none to the copy's progress window, or to a message.
;
;  Where to.  %TEMP%\b2r\out-PROCESS-NUMBER, a folder for each drag.  In it are folders 1, 2, ...: the
;  files that one copy can take: of one folder in IRIX, not too many, and no two whose names are the same
;  to Windows (Makefile, makefile).  So the names in Windows are known before anything is copied, and
;  programs can be told them while the files pass over.
;
;  And afterwards.  Windows' Explorer copies the files from there to where they were dropped.  It does that
;  on a thread of its own if the object that has the files allows it (IDataObjectAsyncCapability); if not,
;  the window's thread stands still until it is done.  Windows' own object for files
;  (SHCreateDataObject) doesn't allow it.  So Explorer gets one of ours, which does, and which hands
;  everything else on to Windows' (wo_t).  Its last user says when Explorer is done with the files, and
;  then they are deleted.  Another program has only their paths, and may open them at any time: they
;  stay, and a later drag deletes them when they are more than a day old (sweep).
;
;  Who runs what.  The window's thread has Windows' drag, from go to its end: Windows calls our functions
;  from a loop of its own, which serves the windows' messages meanwhile, and so do we while we wait for a
;  copy (until_done).  Another thread has the connection to IRIX, one for each press of the button that
;  comes out of the window (irix); it tells the window's thread what it has found, by messages to a window
;  that nobody sees (out_proc), and what it has to do is in its ot_t.  Neither ever waits for the other.
;  A script can have the files as well, without a drag of Windows' (out_request): for tests.
; ════════════════════════════════════════════════════════════════════════════════════════════════
;

%include "xclient.inc"
%include "irixfile.inc"
%include "copy.inc"
%include "control.inc"
%include "screen.inc"
%include "mem.inc"
%include "cold.inc"                               ; (sys/: shorter instructions)
%include "wtext.inc"                              ; (sys/: WSTR)
%include "ptrs.inc"                               ; (sys/: ADDRS, NUMS)

default rel
bits 64

global out_push, out_request

extern g_windows, g_scr_press, scr_leave, scr_return, scr_let_go, scr_keep, scr_over ; (gfx/screen.asm)
extern scr_pressed
extern xc_open, xc_close, xc_limit, xc_req, xc_reply, xc_event, xc_atoms, xc_prop ; (host/xclient.asm)
extern xc_known, xc_why
extern copy_new, copy_queue, copy_answer, copy_stop, copy_name ; (host/copy.asm)
extern if_path                                    ; (host/irixfile.asm)
extern ole_fn                                     ; (host/dialog.asm)
extern drop_say                                   ; (host/drop.asm)
extern os_valloc, os_vfree, os_thread             ; (sys/osutil.asm)
extern GetTickCount64, Sleep, CloseHandle, GetCurrentProcessId, GetSystemTimeAsFileTime
extern GetTempPathW, CreateDirectoryW, RemoveDirectoryW, DeleteFileW, GetFileAttributesW
extern SetFileAttributesW, FindFirstFileW, FindNextFileW, FindClose
extern GlobalAlloc, GlobalLock, GlobalUnlock, GlobalFree, LoadLibraryExA, GetProcAddress
extern GetModuleHandleA, RegisterClassExW, CreateWindowExW, DefWindowProcW, PostMessageW
extern PeekMessageW, DispatchMessageW, MsgWaitForMultipleObjects, ReleaseCapture

SERVE_MS      equ 3000                            ; ms that the X server has for an answer, or the
                                                  ;   desktop;
LOOK_MS       equ 50                              ;   between two looks whether there is a drag yet,
LOOKS         equ 10                              ;   and so many of them after a push;
IDLE_MS       equ 20                              ;   between two looks whether something is to be done;
ENDS_MS       equ 3000                            ;   that IRIX's drag has to end;
PIECE_MS      equ 5                               ;   between two looks for a piece of a long value;
COPY_MS       equ 20                              ;   ... whether a copy is done;
LOST_MS       equ 250                             ;   that Windows may take to tell of a button let go
VALUE         equ 16 << 20                        ; bytes that a program can say of its icons, at most
HOST_MAX      equ 255                             ; ... of a machine's name,
S_HOST        equ 15                              ;   and of s_host
PAIRS         equ 256                             ; words of Motif's table of drags, at most
WORDS         equ 0x12000                         ; words of a property at once: a piece of a long one
                                                  ;   has 0x10000 at most, as a request of X's does
%if WORDS * 4 + 32 > XPKT
%error "a piece has no room in xc_t.pkt"
%endif
GROUP         equ 8 << 10                         ; bytes of names in one copy: they are arguments of
                                                  ;   IRIX's tar, and IRIX allows 20 KB of those
TEXT_MAX      equ 400                             ; a line's characters
F_ROOM        equ 340                             ; ... of a drag's folder
DAY           equ 24 * 3600 * 10000000            ; a day, in a FILETIME's units

; requests of X's
XR_WINDOW     equ 1                               ; CreateWindow
XR_OWNED      equ 23                              ; GetSelectionOwner
XR_CONVERT    equ 24                              ; ConvertSelection
XR_KEYS       equ 31                              ; GrabKeyboard,
XR_NOKEYS     equ 32                              ;   and UngrabKeyboard
KEYS_TAKEN    equ 1                               ; GrabKeyboard's answer: another program has it

; the atoms: their places in ot_t.atoms, by names
A_DRAG        equ 0
A_SAVE        equ 1
A_INCR        equ 2
A_OURS        equ 3                               ; the property that gets the value
A_ICON        equ 4
A_WINDOW      equ 5
A_PAIRS       equ 6
ATOMS         equ 7
%define ATOM(n) [rbx + ot_t.atoms + (n)*4]

; a word of a request, at rdi: what is at an address.  Clobbers eax
%macro PUTM 1
  mov eax, %1
  PUT eax
%endmacro

; messages to our window, from the other thread (and OM_GO from the window's own): lParam = its ot_t
OM_NAMES      equ 0x8001                          ; wParam = what is dragged, an ls_t
OM_GO         equ 0x8002                          ; the mouse has pushed on again
OM_OVER       equ 0x8003                          ; wParam = 1: IRIX's drag has ended; 0: it hasn't
OM_END        equ 0x8004                          ; the thread is over: its ot_t is ours to free

; a press of the mouse's button that has come to the edge, and the thread that asks IRIX about it
struc ot_t
  .x:         resb xc_t_size                      ; (first: rbx is both)
  alignb 8
  .hwnd:      resq 1                              ; B2R's window
  .value:     resq 1                              ; what the desktop says of its icons, VALUE bytes of
                                                  ;   room
  .value_n:   resd 1
  .press:     resd 1                              ; which press (g_scr_press)
  .script:    resd 1                              ; 1: a script wants the files, and there is no press
  .pushes:    resd 1                              ; how often the mouse has pushed on since, and
  .order:     resd 1                              ;   1: IRIX's drag is to end (by the window's thread)
  .told:      resd 1                              ; 1: the log knows of icons that stay in IRIX
  .ours:      resd 1                              ; our window in X
  .sel:       resd 1                              ; the drag's selection (is_on),
  .as:        resd 1                              ;   and what it is asked for
  .atoms:     resd ATOMS
  .here:      resd 1                              ; 1: .host is IRIX's own name
  .host:      resb S_HOST + HOST_MAX + 1          ; the last machine that was asked for (here), and
                                                  ;   what is in front of it in its atom
  alignb 2
  .wide:      resw COPY_NAME                      ; a name in Windows
  .text:      resw TEXT_MAX                       ; a line for the log
  .folder:    resw F_ROOM                         ; a script's, in Windows
  alignb 8
endstruc                                          ; (then .x's packet)

; what is dragged: the files and folders that can go to Windows
struc ls_t
  .count:     resd 1
  .left:      resd 1                              ; so many icons can't
  .groups:    resd 1                              ; how many copies it takes
              resd 1
  .items:     resq 1                              ; an it_t for each,
  .dirs:      resq 1                              ;   and a gr_t for each copy
endstruc                                          ; (then those, and the text)
struc it_t
  .path:      resq 1                              ; in IRIX, NUL-terminated,
  .name:      resq 1                              ;   and its last part
  .hash:      resq 1                              ; of its name in Windows, in small letters
  .name_n:    resd 1
  .group:     resd 1                              ; which copy
endstruc
struc gr_t
  .dir:       resq 1                              ; the folder in IRIX: a path that begins with it,
  .dir_n:     resd 1                              ;   and how much of it that is ("/": 1)
  .bytes:     resd 1                              ; its names', each with its 0
endstruc

; the object that programs in Windows get the files from: an IDataObject and an
; IDataObjectAsyncCapability.  All calls come to the window's thread, also those of other programs
struc wo_t
  .vt:        resq 1                              ; the first one's functions (first: it is the object),
  .va:        resq 1                              ;   and the second one's
  .inner:     resq 1                              ; Windows' own object, which has them
  .refs:      resd 1
  .begun:     resd 1                              ; 1: a program copies them on a thread of its own
  .taken:     resd 1                              ; not 0: they were dropped, and somebody took them
  .made:      resd 1                              ; 1: the folder may be there
  .folder:    resw F_ROOM                         ; with \\?\ in front
endstruc
DO_SET        equ 7 * 8                           ; IDataObject's SetData, by its place in the vtable
COM_RELEASE   equ 2 * 8

S_DROP        equ 0x00040100                      ; DRAGDROP_S_DROP
S_CANCEL      equ 0x00040101                      ; DRAGDROP_S_CANCEL
S_CURSORS     equ 0x00040102                      ; DRAGDROP_S_USEDEFAULTCURSORS
E_NOINTERFACE equ 0x80004002
EFFECT_COPY   equ 1                               ; DROPEFFECT_COPY
CF_HDROP      equ 15

; how Windows' drag has gone (d_how)
HOW_BACK      equ 1                               ; the person is back in B2R's window
HOW_NOT       equ 2                               ; they have given up, or nobody there takes files
HOW_DROP      equ 3                               ; dropped

FD_ATTR       equ 0                               ; WIN32_FIND_DATAW
FD_WRITTEN    equ 20
FD_NAME       equ 44
FD_SIZE       equ 592
ATTR_READONLY equ 0x01
ATTR_DIR      equ 0x10
ATTR_NORMAL   equ 0x80
ATTR_REPARSE  equ 0x400

HWND_MESSAGE  equ -3
WM_KEYDOWN    equ 0x0100
VK_ESCAPE     equ 0x1b

section .rdata
names:        db "_SGI_ICON_DRAG", 0, "_SAVE", 0, "INCR", 0, "_B2R_OUT", 0, "_SGI_ICON", 0
              db "_MOTIF_DRAG_WINDOW", 0, "_MOTIF_DRAG_ATOMS", 0, 0
s_desk65:     db "_SGI_FILEICON", 0               ; an atom that only 6.5's desktop makes,
s_host:       db "_SGI_ICON_HOST_"                ;   and one of its machine's name
%if $ - s_host != S_HOST
%error "S_HOST isn't s_host's length"
%endif
s_oleinit:    db "OleInitialize", 0
s_shell32:    db "shell32.dll", 0
s_object:     db "SHCreateDataObject", 0
s_drag:       db "SHDoDragDrop", 0
WSTR w_class,   "b2r_dragout"
WSTR w_b2r,     "b2r"
WSTR w_out,     "\out-"
WSTR w_old,     "\out-*"
WSTR w_lost,    "b2r: files can't be dragged out of the window: "
WSTR w_left,    "b2r: stays in IRIX, as only files of this machine can be dragged out: "
WSTR w_icon,    " icon"
WSTR w_icons,   " icons"
WSTR w_stuck,   "b2r: the drag in IRIX didn't end: its icons drop where the next click in the window is"
WSTR w_nodrag,  "b2r: Windows' drag and drop doesn't work"

align 8, db 0
iid_data:     dd 0x0000010e                       ; IID_IDataObject
              dw 0, 0
              db 0xc0, 0, 0, 0, 0, 0, 0, 0x46
fmt_files:    dw CF_HDROP, 0, 0, 0                ; a FORMATETC: the files' paths,
              dq 0
              dd 1, -1, 1, 0                      ;   all of them, in a block of memory
source:       ADDRS source_fns                       ; our IDropSource: it has nothing but its functions
source_fns:   ADDRS so_query, so_ref, so_ref, so_continue, so_effect
object_fns:   ADDRS wo_query, wo_ref, wo_release, wo_f3, wo_f4, wo_f5, wo_f6, wo_f7, wo_f8, wo_f9, wo_f10, wo_f11
async_fns:    ADDRS wa_query, wa_ref, wa_release, wa_set, wa_get, wa_start, wa_is, wa_end

section .bss
alignb 8
hwnd:         resq 1                              ; our window, for messages (the window's thread has
                                                  ;   made it, and all of this is that thread's)
now:          resq 1                              ; the ot_t of the press that came to the edge last,
held:         resq 1                              ;   and what is dragged with it, as far as is known
ole_on:       resq 1                              ; SHDoDragDrop, once OLE is there for this thread
ole_object:   resq 1                              ; SHCreateDataObject
dragging:     resd 1                              ; 1: Windows' drag is on: d_* are its
d_btn:        resd 1                              ; the buttons it is made with (L 1, M 2, R 4)
d_how:        resd 1                              ; HOW_*; 0: it goes on
d_effect:     resd 1                              ; what a drop would do where it is now; 0: nothing
d_seen:       resd 1                              ; 1: Windows' messages tell of the button, too
d_busy:       resd 1                              ; 1: the files are being copied
d_ended:      resd 1                              ; 1: IRIX's drag has been told to end
d_no:         resd 1                              ; the folder's number
alignb 8
d_since:      resq 1                              ; ms: the button has been up since then, but for the
                                                  ;   messages (0: it isn't)
d_hwnd:       resq 1                              ; B2R's window
d_list:       resq 1                              ; what is dragged
d_wo:         resq 1                              ; the object
d_root:       resq 1                              ; the folder, in d_room: with \\?\ in front,
d_show:       resq 1                              ;   and without;
d_base:       resq 1                              ;   the end of %TEMP%\b2r in it,
d_end:        resq 1                              ;   and its own
told:         resd 1                              ; which of XE_* the log has had (any thread)
s_on:         resd 1                              ; 1: a script's files are on their way
s_state:      resd 1                              ; what has come of the last one's (MC_OUTED)
wc:           resb 80                             ; a WNDCLASSEXW
d_room_ptr:   array IF_PATH

section .text

; ── the window's thread ─────────────────────────────────────────────────────────────────────────

; out_push(rcx = a window of B2R's): the mouse has pushed on past an edge of it, with a button held
; (gfx/screen.asm).  Are there files that can go out?
out_push:
  push rbx
  push rsi
  sub rsp, 40
  mov rsi, rcx
  cmp dword [dragging], 0                         ; (the last ones are still being copied)
  jne .out
  call window
  test rax, rax
  jz .out
  mov rbx, [now]
  test rbx, rbx
  jz .new
  mov eax, [g_scr_press]
  cmp eax, [rbx + ot_t.press]
  jne .new
  inc dword [rbx + ot_t.pushes]
  cmp qword [held], 0
  je .out
  mov rcx, [hwnd]                                 ; (not from here: the window is in the middle of a
  mov edx, OM_GO                                  ; message of the mouse's)
  xor r8d, r8d
  mov r9, rbx
  call PostMessageW
  jmp .out
.new:                                             ; (the last press's thread sees itself that it is over)
  call forget
  and qword [now], 0
  mov ecx, ot_t_size + XPKT
  call os_valloc                                  ; (zeros)
  test rax, rax
  jz .out
  mov rbx, rax
  add rax, ot_t_size
  mov [rbx + xc_t.pkt], rax
  mov [rbx + ot_t.hwnd], rsi
  mov eax, [g_scr_press]
  mov [rbx + ot_t.press], eax
  mov [now], rbx
  lea rcx, [irix]
  mov rdx, rbx
  xor r8d, r8d
  call os_thread
  test rax, rax
  jz .nothread
  mov rcx, rax
  call CloseHandle
.out:
  BACK 40, rbx, rsi
.nothread:
  and qword [now], 0
  mov rcx, rbx
  call os_vfree
  jmp .out

; forget(): what was dragged with the last press
forget:
  mov rcx, [held]
  test rcx, rcx
  jz .ret
  and qword [held], 0
  jmp os_vfree
.ret:
  ret

; rax = window(): our window, which only gets messages
window:
  mov rax, [hwnd]
  test rax, rax
  jnz .ret
  push rbx
  sub rsp, 96
  xor ecx, ecx
  call GetModuleHandleA
  mov rbx, rax
  lea rcx, [wc]
  mov dword [rcx], 80                             ; cbSize
  lea rax, [out_proc]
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
  mov [hwnd], rax
  add rsp, 96
  pop rbx
.ret:
  ret

; LRESULT out_proc(hwnd, msg, wparam, lparam): what the other thread has to say.  (Also from inside
; Windows' own loop, and from until_done)
out_proc:
  lea eax, [rdx - OM_NAMES]
  cmp eax, OM_END - OM_NAMES
  ja DefWindowProcW
  push rbx
  push rsi
  sub rsp, 40
  mov rbx, r9
  mov rsi, r8
  cmp edx, OM_GO
  jb .names
  je .go
  cmp edx, OM_OVER
  je .over
  cmp [now], rbx                                  ; OM_END
  jne .old
  and qword [now], 0
  call forget
.old:
  mov rcx, rbx
  call os_vfree
.out:
  xor eax, eax
  BACK 40, rbx, rsi
.names:
  cmp [now], rbx
  jne .late
  call forget
  mov [held], rsi
.go:
  call go
  jmp .out
.late:                                            ; (there has been another press since)
  mov rcx, rsi
  call os_vfree
  jmp .out
.over:
  test esi, esi
  jz .stuck
  call scr_let_go
  jmp .out
.stuck:
  call scr_keep
  lea rcx, [w_stuck]
  call drop_say
  jmp .out

; go(): the files go out of the window, if the mouse is still at its edge with the same press: Windows'
; drag, from its beginning to its end
go:
  push rbx
  push rsi
  sub rsp, 40
  cmp dword [dragging], 0
  jne .out
  mov rsi, [held]
  mov rbx, [now]
  test rsi, rsi
  jz .out
  mov eax, [g_scr_press]
  cmp eax, [rbx + ot_t.press]
  jne .out
  call scr_leave
  test eax, eax
  jz .out
  mov dword [dragging], 1
  and qword [held], 0                             ; (ours, for as long as this takes)
  mov [d_list], rsi
  mov rax, [rbx + ot_t.hwnd]
  mov [d_hwnd], rax
  mov eax, [rbx + ot_t.press]
  and eax, 7
  mov [d_btn], eax
  xor eax, eax
  mov [d_how], eax
  mov [d_effect], eax
  mov [d_seen], eax
  mov [d_ended], eax
  mov [d_since], rax
  call windows
  cmp dword [d_how], HOW_BACK
  jne .over
  call scr_return
  test eax, eax
  jz .over
  cmp [now], rbx
  jne .free
  mov [held], rsi                                 ; (they may go out again)
  jmp .done
.over:
  call irix_ends
.free:
  mov rcx, rsi
  call os_vfree
.done:
  and dword [dragging], 0
.out:
  BACK 40, rbx, rsi

; irix_ends(): IRIX's drag is to end, if it hasn't been told yet; OM_OVER says when it has
irix_ends:
  cmp dword [d_ended], 0
  jne .ret
  mov dword [d_ended], 1
  mov rax, [now]
  test rax, rax
  jz scr_keep                                     ; (nobody is left who could)
  mov dword [rax + ot_t.order], 1
.ret:
  ret

; ── the other thread: IRIX's side ───────────────────────────────────────────────────────────────

; DWORD irix(rcx = its ot_t): what is dragged in IRIX, as long as this press lasts; and the end of that
; drag, if it is asked for
irix:
  push rbx
  push rsi
  push rdi
  sub rsp, 32
  mov rbx, rcx
  mov ecx, SERVE_MS
  call xc_limit
  call xc_open
  test eax, eax
  jnz .lost
  lea rcx, [names]
  lea rdx, [rbx + ot_t.atoms]
  call xc_atoms
  cmp dword [rbx + xc_t.err], 0
  jne .lost
  and dword [told], 0                             ; (it answers: if it doesn't the next time, that is new)
  mov eax, XR_WINDOW                              ; our window: never shown
  mov ecx, 8
  call xc_req
  mov eax, [rbx + xc_t.ids]
  mov [rbx + ot_t.ours], eax
  PUT eax
  PUTM [rbx + xc_t.roots]
  PUTN 0                                          ; its place, its size, its border
  PUTN 0x00010001
  PUTN 0x00000002                                 ; (it can get events, and nothing can be drawn in it)
  PUTN 0                                          ; (as the one behind it)
  PUTN 0                                          ; (nothing else to say)
  mov dword [rbx + xc_t.given], 1
.look:
  mov esi, [rbx + ot_t.pushes]
  mov edi, LOOKS                                  ; (a quick mouse is at the edge before IRIX's drag has
.again:                                           ; begun)
  call is_on
  test eax, eax
  jnz .on
  cmp dword [rbx + xc_t.err], 0
  jne .lost
  mov ecx, LOOK_MS
  call Sleep
  call lasts
  test eax, eax
  jz .end
  dec edi
  jnz .again
.nothing:
  mov edi, OUT_NOTHING
  cmp dword [rbx + ot_t.script], 0
  jne .outcome
.pushed:                                          ; nobody drags files: until the mouse pushes on again
  cmp esi, [rbx + ot_t.pushes]
  jne .look
  mov ecx, LOOK_MS
  call Sleep
  call lasts
  test eax, eax
  jnz .pushed
  jmp .end

.on:
  call what
  cmp dword [rbx + xc_t.err], 0
  jne .lost
  test rax, rax
  jz .nothing
  mov rdi, rax
  mov rcx, rax
  call left
  cmp dword [rdi + ls_t.count], 0
  je .none
  cmp dword [rbx + ot_t.script], 0
  jne .script
  mov edx, OM_NAMES
  mov r8, rdi
  call tell
.wait:                                            ; the window's thread has them
  mov ecx, IDLE_MS
  call Sleep
  cmp dword [rbx + ot_t.order], 0
  jne .ends
  call lasts
  test eax, eax
  jnz .wait
.end:
  call xc_close
.gone:
  mov edx, OM_END
  call tell
.out:
  xor eax, eax
  BACK 32, rbx, rsi, rdi
.none:
  mov rcx, rdi
  call os_vfree
  jmp .nothing

.ends:
  call ends
  mov edx, OM_OVER
  mov r8d, eax
  call tell
  call xc_close
  call sweep                                      ; (now that nobody waits for this thread)
  jmp .gone

.lost:
  call lost
  mov edi, OUT_NOX
  cmp dword [rbx + ot_t.script], 0
  jne .outcome
  call xc_close
.idle:                                            ; (we don't try again with this press)
  mov ecx, LOOK_MS
  call Sleep
  call lasts
  test eax, eax
  jnz .idle
  jmp .gone

.script:                                          ; a script's: without a drag of Windows'
  mov rsi, rdi
  call ends
  mov edi, OUT_STAYS
  test eax, eax
  jz .ended
  mov edi, OUT_DONE
.ended:
  mov rcx, rsi
  lea rdx, [rbx + ot_t.folder]
  xor r8d, r8d
  call copies
  shl eax, 8
  or edi, eax
  mov eax, [rsi + ls_t.count]
  mov ecx, 0xffff
  cmp eax, ecx
  cmova eax, ecx
  shl eax, 16
  or edi, eax
  mov rcx, rsi
  call os_vfree
.outcome:                                         ; edi = what came of it (control.inc)
  call xc_close
  mov [s_state], edi
  mov rcx, rbx
  call os_vfree
  and dword [s_on], 0
  jmp .out

; tell(edx = OM_*, r8 = its wParam): the window's thread is told
tell:
  mov rcx, [hwnd]
  mov r9, rbx

; post(rcx = a window, edx = a message, r8 = its wParam, r9 = its lParam): that window gets it, as soon
; as its thread's queue has room for it
post:
  push rsi
  push rdi
  push r12
  push r13
  sub rsp, 40
  mov rsi, rcx
  mov edi, edx
  mov r12, r8
  mov r13, r9
.again:
  mov rcx, rsi
  mov edx, edi
  mov r8, r12
  mov r9, r13
  call PostMessageW
  test eax, eax
  jnz .out
  mov ecx, IDLE_MS
  call Sleep
  jmp .again
.out:
  add rsp, 40
  pop r13
  pop r12
  pop rdi
  pop rsi
  ret

; eax = lasts(): 1: the button is still held with which all this began; 0: it isn't
lasts:
  mov eax, 1
  cmp dword [rbx + ot_t.script], 0
  jne .ret
  mov ecx, [g_scr_press]
  cmp ecx, [rbx + ot_t.press]
  sete al
.ret:
  ret

; eax = is_on(): 1: somebody drags icons in IRIX: .sel is its selection, and .as what that is asked for; 0:
; nobody does, or .err
is_on:
  push rsi
  push rdi
  sub rsp, 40
  mov ecx, SERVE_MS
  call xc_limit
  mov eax, XR_OWNED
  mov ecx, 2
  call xc_req
  PUTM ATOM(A_DRAG)
  mov esi, [rbx + xc_t.seq]
  mov eax, XR_KEYS
  mov ecx, 4
  call xc_req
  PUTM [rbx + ot_t.ours]
  PUTN 0                                          ; (now)
  mov dword [rdi], 0x0101                         ; (neither the mouse nor the keyboard is to stand still)
  mov eax, XR_NOKEYS                              ; (and if we have got it after all)
  mov ecx, 2
  call xc_req
  PUTN 0
  mov ecx, esi                                    ; all three at once, and the two answers
  call xc_reply
  test rax, rax
  jz .out
  mov edi, [rax + 8]
  lea ecx, [rsi + 1]
  call xc_reply
  test rax, rax
  jz .out
  cmp byte [rax + 1], KEYS_TAKEN
  mov eax, 0
  jne .out
  mov ecx, ATOM(A_DRAG)
  mov edx, ATOM(A_SAVE)
  test edi, edi
  jnz .on
  lea rcx, [s_desk65]                             ; (an older desktop isn't asked for _SGI_ICON)
  call xc_known
  test eax, eax
  jz .out
  call motif
  mov ecx, eax
  mov edx, ATOM(A_ICON)
  test eax, eax
  jz .out
.on:
  mov [rbx + ot_t.sel], ecx
  mov [rbx + ot_t.as], edx
  mov eax, 1
.out:
  add rsp, 40
  pop rdi
  pop rsi
  ret

; eax = motif(): the selection of the drag that Motif has begun last, and not ended; 0: there is none.
; Motif has a window for what its programs share, and the root of a screen says which one.  There is a
; table of selections in it, for one drag each: an atom, and when its drag began, or 0.  In front of
; them, as everywhere in Motif: which byte comes first, a version, how many (16 bits), and the bytes of
; all that
motif:
  push rsi
  push rdi
  sub rsp, 40
  xor esi, esi
.screen:                                          ; (the first one's as a rule)
  xor edi, edi
  cmp esi, [rbx + xc_t.screens]
  jae .out
  mov ecx, [rbx + rsi*4 + xc_t.roots]
  inc esi
  mov edx, ATOM(A_WINDOW)
  mov r8d, 1
  call xc_prop
  test rax, rax
  jz .screen
  cmp r8d, 32
  jne .screen
  cmp ecx, 4
  jb .screen
  movbe ecx, [rax]
  mov edx, ATOM(A_PAIRS)
  mov r8d, PAIRS
  call xc_prop
  test rax, rax
  jz .out
  cmp r8d, 8
  jne .out
  sub ecx, 8
  js .out
  shr ecx, 3                                      ; ecx = the pairs: so many have come, but not more
  movzx edx, word [rax + 2]                       ; than it says there are
  xor esi, esi
  cmp byte [rax], 'B'
  jne .many
  xchg dl, dh
  inc esi
.many:
  cmp ecx, edx
  cmova ecx, edx
  xor r8d, r8d                                    ; the latest one so far
.pair:
  dec ecx
  js .out
  add rax, 8
  mov r9d, [rax]
  mov edx, [rax + 4]
  test esi, esi
  jz .time
  bswap r9d
  bswap edx
.time:
  cmp edx, r8d
  jbe .pair
  mov r8d, edx
  mov edi, r9d
  jmp .pair
.out:
  mov eax, edi
  add rsp, 40
  pop rdi
  pop rsi
  ret

; eax = ends(): IRIX's drag is cancelled, as with the Escape key: 1: it is over; 0: it isn't, or nobody
; knows
ends:
  push rsi
  sub rsp, 32
  call is_on
  test eax, eax
  jz .known                                       ; (over already, or the server is gone)
  mov rcx, [rbx + ot_t.hwnd]
  mov edx, WM_SCR_ESC
  xor r8d, r8d
  xor r9d, r9d
  call post
  call GetTickCount64
  lea rsi, [rax + ENDS_MS]
.look:
  mov ecx, IDLE_MS
  call Sleep
  call is_on
  test eax, eax
  jz .known
  call GetTickCount64
  cmp rax, rsi
  jb .look
  xor eax, eax
  jmp .out
.known:
  xor eax, eax
  cmp [rbx + xc_t.err], eax
  sete al
.out:
  add rsp, 32
  pop rsi
  ret

; rax = what(): what is dragged, an ls_t for os_vfree; 0: it can't be had, or .err
what:
  push rsi
  push rdi
  push r12
  sub rsp, 32
  mov ecx, VALUE
  call os_valloc
  mov [rbx + ot_t.value], rax
  test rax, rax
  jz .out
  and dword [rbx + ot_t.value_n], 0
  xor r12d, r12d                                  ; 1: it comes in pieces
  mov ecx, SERVE_MS
  call xc_limit
  mov eax, XR_CONVERT
  mov ecx, 6
  call xc_req
  PUTM [rbx + ot_t.ours]
  PUTM [rbx + ot_t.sel]
  PUTM [rbx + ot_t.as]
  PUTM ATOM(A_OURS)
  PUTN 0                                          ; (now)
.event:
  mov ecx, SERVE_MS
  call xc_event
  test rax, rax
  jz .nothing
  mov cl, [rax]
  and cl, ~XV_SENT
  cmp cl, XV_GIVEN
  je .given
  call GetTickCount64
  cmp rax, [rbx + xc_t.end]
  jb .event
  jmp .nothing
.given:
  cmp dword [rax + 20], 0                         ; (its program doesn't know that, or nobody drags any
  je .nothing                                     ; more)
.piece:
  mov esi, SERVE_MS / PIECE_MS                    ; how often we look for the next one
.get:
  mov ecx, SERVE_MS
  call xc_limit
  mov ecx, [rbx + ot_t.ours]
  mov edx, ATOM(A_OURS)
  mov r8d, WORDS | 1 << 31                        ; (and take it: then the next one comes)
  call xc_prop
  test rax, rax
  jz .notyet
  cmp edx, ATOM(A_INCR)
  je .pieces
  cmp dword [rax - 32 + 12], 0                    ; (there is more of it: no program of X's does that)
  jne .nothing
  mov edx, [rbx + ot_t.value_n]
  lea r8, [rdx + rcx]
  cmp r8, VALUE - 2
  ja .nothing
  mov [rbx + ot_t.value_n], r8d
  test ecx, ecx
  jz .all
  xchg rsi, rax
  mov rdi, [rbx + ot_t.value]
  add rdi, rdx
  rep movsb
  test r12d, r12d
  jnz .piece
.all:
  call records
  mov rsi, rax
  test rax, rax
  jz .done
  cmp dword [rbx + xc_t.err], 0                   ; (it asks the server for machines' names, too)
  je .done
  mov rcx, rax
  call os_vfree
  jmp .nothing
.pieces:
  test r12d, r12d
  jnz .nothing
  inc r12d
  jmp .piece
.notyet:
  cmp dword [rbx + xc_t.err], 0
  jne .nothing
  test r12d, r12d
  jz .nothing
  mov ecx, PIECE_MS
  call Sleep
  dec esi
  jnz .get
.nothing:
  xor esi, esi
.done:
  mov rcx, [rbx + ot_t.value]
  call os_vfree
  mov rax, rsi
.out:
  add rsp, 32
  pop r12
  pop rdi
  pop rsi
  ret

; rax = records(): what .value says, as an ls_t; 0: there is no memory.  For each icon "Name:value"
; several times, with blanks between, and a 0.  A value that has a blank in it is in quotes, and every "
; that belongs to a value is there twice, in quotes or not: so a value is in quotes if the number of "
; before it is odd.  CONFIRMED with IDA, in both releases.  (None of it is to be trusted: any program
; can have the selection)
records:
  push rbp
  push rsi
  push rdi
  push r12
  push r13
  push r14
  push r15
  sub rsp, 32
  mov rsi, [rbx + ot_t.value]
  mov r12d, [rbx + ot_t.value_n]
  add r12, rsi                                    ; where it ends: there are zeros
  xor ecx, ecx
  mov rdx, rsi
.zeros:                                           ; no more icons than there are zeros
  cmp byte [rdx], 1
  adc ecx, 0
  inc rdx
  cmp rdx, r12
  jbe .zeros
  mov r14d, ecx
  imul rcx, rcx, it_t_size + gr_t_size
  mov eax, [rbx + ot_t.value_n]
  lea rcx, [rcx + rax + ls_t_size + 16]           ; (the paths are shorter than the value that they are
  call os_valloc                                  ; from)
  test rax, rax
  jz .out
  mov r13, rax                                    ; the list
  lea rdx, [rax + ls_t_size]
  mov [r13 + ls_t.items], rdx
  mov rcx, r14
  shl rcx, 5
  add rdx, rcx
  mov [r13 + ls_t.dirs], rdx
  shr rcx, 1
  lea rdi, [rdx + rcx]                            ; where the next path goes
%if it_t_size != 32 || gr_t_size != 16
%error "records: 32 and 16 bytes"
%endif

.record:
  cmp rsi, r12
  jae .done
  xor r14d, r14d                                  ; its path, when it has come,
  xor r15d, r15d                                  ;   1: it is a file, 2: on another machine,
  xor ebp, ebp                                    ;   4: it has anything at all
.field:
  mov al, [rsi]
  test al, al
  jz .end
  cmp al, ' '
  ja .word
  inc rsi
  jmp .field
.word:
  or r15d, 4
  mov r10, rsi                                    ; what the field is called
.char:
  mov al, [rsi]
  cmp al, ':'
  je .colon
  cmp al, ' '
  jbe .field                                      ; (nothing but a word)
  inc rsi
  jmp .char
.colon:
  mov ecx, esi
  sub ecx, r10d
  inc rsi
  mov r8, rdi
  call value
  cmp ecx, 8
  je .eight
  cmp ecx, 4
  jne .other
  mov eax, [r10]
  cmp eax, 'Name'
  je .path
  cmp eax, 'Host'
  jne .other
  cmp byte [r8], 0
  je .other
  call here
  test eax, eax
  jnz .other
  or r15d, 2
  jmp .other
.eight:
  mov rax, 'Category'
  cmp [r10], rax
  jne .other
  cmp dword [r8], 'File'
  jne .other
  cmp byte [r8 + 4], 0
  jne .other
  or r15d, 1
.other:                                           ; (not kept)
  mov rdi, r8
  jmp .field
.path:
  test r14, r14
  jnz .other
  mov r14, r8
  mov rbp, rdi                                    ; its end
  inc rdi
  jmp .field

.end:                                             ; the icon's: does it go to Windows?
  inc rsi
  test r15d, r15d
  jz .record
  cmp r15d, 4 | 1
  jne .left
  test r14, r14
  jz .left
  cmp byte [r14], '/'
  jne .left
.trim:                                            ; a folder can have a / at its end
  cmp byte [rbp - 1], '/'
  jne .trimmed
  dec rbp
  mov byte [rbp], 0
  cmp rbp, r14
  ja .trim
  jmp .left                                       ; ("/", all there is in IRIX)
.trimmed:
  mov rcx, r14
  xor edx, edx
.slash:                                           ; the last / before its name
  mov al, [rcx]
  cmp al, 10                                      ; (host/copy.asm gives IRIX a name a line)
  je .left
  cmp al, '/'
  cmove rdx, rcx
  inc rcx
  cmp rcx, rbp
  jb .slash
  lea rcx, [rdx + 1]
  sub rdx, r14
  cmp rdx, CJ_DIR
  jae .left
  mov rax, rbp
  sub rax, rcx
  cmp rax, 255
  ja .left
  cmp byte [rcx], '.'                             ; ("." and "..": nobody has those as icons)
  jne .name
  cmp rax, 1
  je .left
  cmp word [rcx], '..'
  jne .name
  cmp rax, 2
  je .left
.name:
  call item
  jmp .record
.left:
  inc dword [r13 + ls_t.left]
  jmp .record
.done:
  mov rax, r13
.out:
  add rsp, 32
  pop r15
  pop r14
  pop r13
  pop r12
  pop rdi
  pop rsi
  pop rbp
  ret

; eax = here(r8 = a machine's name, with its 0): 1: it is IRIX's own.  Up to 6.2 the desktop names only
; other machines, and 6.5's names its own too.  That one has made an atom of its machine's name, for
; drags that stay there.  Keeps r8
here:
  push rsi
  push rdi
  push r8
  sub rsp, 32
  lea rdi, [rbx + ot_t.host + S_HOST]
  xor ecx, ecx
.same:                                            ; (as a rule all icons have the same one)
  mov al, [r8 + rcx]
  cmp al, [rdi + rcx]
  jne .new
  inc ecx
  test al, al
  jnz .same
  jmp .known
.new:
  and dword [rbx + ot_t.here], 0
  lea rdi, [rbx + ot_t.host]
  lea rsi, [s_host]
  mov ecx, S_HOST
  rep movsb
  mov rsi, r8
  mov ecx, HOST_MAX
.letter:
  lodsb
  stosb
  test al, al
  jz .ask
  dec ecx
  jns .letter
  mov byte [rdi - 1], 0                           ; (no machine has such a name)
  jmp .known
.ask:
  lea rcx, [rbx + ot_t.host]
  call xc_known
  test eax, eax
  setnz byte [rbx + ot_t.here]
.known:
  mov eax, [rbx + ot_t.here]
  add rsp, 32
  pop r8
  pop rdi
  pop rsi
  ret

; value(rsi = a field's value): as it is without quotes, at rdi, with a 0, where rdi is then; rsi after
; it.  Clobbers eax, edx
value:
  xor edx, edx
.quote:
  cmp byte [rsi + rdx], '"'
  jne .quotes
  inc edx
  jmp .quote
.quotes:
  and edx, 1                                      ; 1: it is in quotes
  add rsi, rdx
.next:
  mov al, [rsi]
  test al, al
  jz .end
  cmp al, '"'
  je .q
  test edx, edx
  jnz .put
  cmp al, ' '                                     ; (what C's isspace knows: no other character has a
  je .end                                         ; value put in quotes)
  mov ah, al
  sub ah, 9
  cmp ah, 5
  jb .end
.put:
  stosb
  inc rsi
  jmp .next
.q:
  inc rsi
  cmp byte [rsi], '"'
  je .put                                         ; (two are one)
  test edx, edx
  jnz .end
  stosb
  jmp .next
.end:
  mov byte [rdi], 0
  ret

; item(r13 = the list, r14 = a path in IRIX, rcx = its name in it, eax = the name's bytes, edx = the
; folder's, without the / after it): it belongs to the list, and to one of its copies.  Keeps rsi, rdi,
; r12, r13
item:
  push rsi
  push rdi
  sub rsp, 40
  mov ebp, [r13 + ls_t.count]
  inc dword [r13 + ls_t.count]
  shl rbp, 5
  add rbp, [r13 + ls_t.items]
  mov [rbp + it_t.path], r14
  mov [rbp + it_t.name], rcx
  mov [rbp + it_t.name_n], eax
  mov r15d, edx
  cmp edx, 1                                      ; ("/": that one is the folder's name)
  adc r15d, 0
  mov edx, eax
  lea r8, [rbx + ot_t.wide]
  call copy_name
  lea rcx, [rbx + ot_t.wide]
  mov rax, 0xcbf29ce484222325                     ; FNV-1a
  mov r8, 0x100000001b3
.unit:
  movzx edx, word [rcx]
  add rcx, 2
  test edx, edx
  jz .hashed
  lea r9d, [rdx - 'A']                            ; small letters: what a name from IRIX can have
  cmp r9d, 26
  jb .small
  lea r9d, [rdx - 0xc0]
  cmp r9d, 31
  jae .same
  cmp edx, 0xd7
  je .same
.small:
  add edx, 32
.same:
  xor rax, rdx
  imul rax, r8
  jmp .unit
.hashed:
  mov [rbp + it_t.hash], rax

  xor r8d, r8d                                    ; a copy that can take it, or a new one
  mov r9, [r13 + ls_t.dirs]
.group:
  cmp r8d, [r13 + ls_t.groups]
  je .new
  mov eax, [r9 + gr_t.bytes]
  add eax, [rbp + it_t.name_n]
  cmp eax, GROUP
  jae .another
  cmp [r9 + gr_t.dir_n], r15d
  jne .another
  mov rsi, [r9 + gr_t.dir]
  mov rdi, r14
  mov ecx, r15d
  repe cmpsb
  jne .another
  mov rax, [rbp + it_t.hash]                      ; does it have one that is called the same in Windows?
  mov rdx, [r13 + ls_t.items]
.before:
  cmp rdx, rbp
  je .found
  add rdx, it_t_size
  cmp [rdx - it_t_size + it_t.hash], rax
  jne .before
  cmp [rdx - it_t_size + it_t.group], r8d
  jne .before
.another:
  inc r8d
  add r9, gr_t_size
  jmp .group
.new:
  inc dword [r13 + ls_t.groups]
  mov [r9 + gr_t.dir], r14
  mov [r9 + gr_t.dir_n], r15d
.found:
  mov [rbp + it_t.group], r8d
  mov eax, [rbp + it_t.name_n]
  inc eax
  add [r9 + gr_t.bytes], eax
  add rsp, 40
  pop rdi
  pop rsi
  ret

; ── the log ─────────────────────────────────────────────────────────────────────────────────────

; left(rcx = a list): the log says how many icons don't go to Windows, if there are any.  Once for a press
left:
  push rdi
  mov r9d, [rcx + ls_t.left]
  test r9d, r9d
  jz .out
  bts dword [rbx + ot_t.told], 0
  jc .out
  lea rdi, [rbx + ot_t.text]
  lea rcx, [w_left]
  call t_w
  mov ecx, r9d
  call t_n
  lea rcx, [w_icon]
  lea rax, [w_icons]
  cmp r9d, 1
  cmovne rcx, rax
  call t_w
  lea rcx, [rbx + ot_t.text]
  sub rsp, 32
  call drop_say
  add rsp, 32
.out:
  pop rdi
  ret

; lost(): IRIX's X server can't be asked: the log says why, but not again and again
lost:
  push rdi
  mov ecx, [rbx + xc_t.err]
  lock bts [told], ecx
  jc .out
  lea rdi, [rbx + ot_t.text]
  lea rcx, [w_lost]
  call t_w
  mov eax, [rbx + xc_t.err]
  lea rcx, [xc_why]
  mov rcx, [rcx + rax*8 - 8]
  call t_w
  lea rcx, [rbx + xc_t.said]
  call t_b
  lea rcx, [rbx + ot_t.text]
  sub rsp, 32
  call drop_say
  add rsp, 32
.out:
  pop rdi
  ret

; t_w(rcx = UTF-16, NUL-terminated): at rdi, with its 0, where rdi is then.  Clobbers rax, rcx
t_w:
  movzx eax, word [rcx]
  mov [rdi], ax
  test eax, eax
  jz .ret
  add rcx, 2
  add rdi, 2
  jmp t_w
.ret:
  ret

; t_b(rcx = ISO 8859-1, NUL-terminated): as t_w
t_b:
  movzx eax, byte [rcx]
  mov [rdi], ax
  test eax, eax
  jz .ret
  inc rcx
  add rdi, 2
  jmp t_b
.ret:
  ret

; t_n(ecx = a number): as t_w, in decimal.  Clobbers rax, rcx, rdx, r8
t_n:
  mov eax, ecx
  mov ecx, 10
  xor r8d, r8d
.digit:
  xor edx, edx
  div ecx
  add edx, '0'
  push rdx
  inc r8d
  test eax, eax
  jnz .digit
.put:
  pop rax
  stosw
  dec r8d
  jnz .put
  mov word [rdi], 0
  ret

; ── out of IRIX ─────────────────────────────────────────────────────────────────────────────────

; eax = copies(rcx = a list, rdx = the Windows folder where all of it goes, UTF-16; 0: each copy's goes to
; a folder of its own in d_root, r8 = the window of a person who is asked and told; 0: there is nobody):
; the files are copied out of IRIX, one copy after another: CR_*, the worst of them
copies:
  push rbx
  push rbp
  push rsi
  push rdi
  push r12
  push r13
  push r14
  push r15
  sub rsp, 56                                     ; + 40: the Windows folder
  mov rsi, rcx
  mov r12, rdx
  mov r13, r8
  xor r14d, r14d                                  ; which one
  mov r15d, CR_DONE
  mov rbp, [rsi + ls_t.dirs]
.copy:
  cmp r14d, [rsi + ls_t.groups]
  jae .out
  mov rdi, r12
  test r12, r12
  jnz .folder
  mov ecx, r14d
  call group_path
  mov rcx, [d_root]
  xor edx, edx
  call CreateDirectoryW                           ; (if it can't be made, the copy says so)
  mov rdi, [d_show]
.folder:
  mov [rsp + 40], rdi
  xor eax, eax                                    ; how long is its name?
.units:
  add eax, 2
  cmp word [rdi + rax - 2], 0
  jne .units
  mov ecx, [rbp + gr_t.bytes]
  lea ecx, [rcx + rax + 2]
  call copy_new                                   ; (zeros)
  test rax, rax
  jz .fault
  mov rbx, rax
  mov [rbx + cj_t.hwnd], r13
  mov dword [rbx + cj_t.kind], CJ_OUT
  mov dword [rbx + cj_t.flags], CJF_BOTH
  mov rcx, [rsp + 40]
  mov rdi, [rbx + cj_t.win]
  call t_w
  add rdi, 2
  mov [rbx + cj_t.names], rdi
  mov rdx, [rsi + ls_t.items]
  mov r8d, [rsi + ls_t.count]
.item:
  cmp [rdx + it_t.group], r14d
  jne .next
  mov rcx, [rdx + it_t.name]
.byte:
  mov al, [rcx]
  inc rcx
  stosb
  test al, al
  jnz .byte
.next:
  add rdx, it_t_size
  dec r8d
  jnz .item
  mov rdx, [rbp + gr_t.dir]
  mov ecx, [rbp + gr_t.dir_n]
.dir:
  mov al, [rdx + rcx - 1]
  mov [rbx + rcx - 1 + cj_t.dir], al
  dec ecx
  jnz .dir
  mov rcx, rbx
  call copy_queue
  mov ecx, eax
  test eax, eax
  jz .fault
  call until_done
  cmp eax, r15d
  cmova r15d, eax
  mov ecx, 1 << CR_DONE | 1 << CR_PART | 1 << CR_DIR | 1 << CR_NONE
  bt ecx, eax                                     ; (after anything else the next one would come to the
  jnc .out                                        ; same end)
  inc r14d
  add rbp, gr_t_size
  jmp .copy
.fault:
  mov r15d, CR_FAULT
.out:
  mov eax, r15d
  add rsp, 56
  pop r15
  pop r14
  pop r13
  pop r12
  pop rdi
  pop rsi
  pop rbp
  pop rbx
  ret

; eax = until_done(ecx = a copy's number): it is done, and what came of it, CR_*.  Until then this
; thread's windows get their messages; Escape stops the copy
until_done:
  push rsi
  sub rsp, 96                                     ; + 40: a MSG
  mov esi, ecx
.look:
  mov ecx, esi
  call copy_answer
  movzx eax, ax
  test eax, eax
  jnz .out
  xor ecx, ecx
  xor edx, edx
  xor r8d, r8d
  mov r9d, COPY_MS
  mov qword [rsp + 32], 0x04ff                    ; QS_ALLINPUT
  call MsgWaitForMultipleObjects
.message:
  lea rcx, [rsp + 40]
  xor edx, edx
  xor r8d, r8d
  xor r9d, r9d
  mov qword [rsp + 32], 1                         ; PM_REMOVE
  call PeekMessageW
  test eax, eax
  jz .look
  cmp dword [rsp + 40 + 8], WM_KEYDOWN
  jne .give
  cmp dword [rsp + 40 + 16], VK_ESCAPE
  jne .give
  mov ecx, esi
  call copy_stop
  jmp .message
.give:
  lea rcx, [rsp + 40]
  call DispatchMessageW
  jmp .message
.out:
  add rsp, 96
  pop rsi
  ret

; ── the folder in Windows ───────────────────────────────────────────────────────────────────────

; rax = base(rcx = room for IF_PATH bytes): %TEMP%\b2r in it, with \\?\ in front; rdx = the same
; without, r8 = its end.  0: there is none
base:
  push rsi
  push rdi
  sub rsp, 40 + 2 * 280                           ; + 40: a path
  mov rsi, rcx
  mov ecx, 261
  lea rdx, [rsp + 40]
  call GetTempPathW                               ; (with a \ at its end)
  lea ecx, [rax - 1]
  cmp ecx, 261
  mov ecx, eax
  mov eax, 0
  jae .out
  lea rdi, [rsp + 40 + rcx*2]
  lea rcx, [w_b2r]
  call t_w
  lea rcx, [rsp + 40]
  mov rdx, rsi
  call if_path
.out:
  add rsp, 40 + 2 * 280
  pop rdi
  pop rsi
  ret

; eax = place(): the folder for this drag: d_root, d_show, d_base, d_end.  It isn't made yet.  0: there
; can be none
place:
  push rdi
  sub rsp, 32
  mov rcx, [d_room_ptr]
  call base
  test rax, rax
  jz .out
  mov [d_root], rax
  mov [d_show], rdx
  mov [d_base], r8
  mov rdi, r8
  lea rcx, [w_out]
  call t_w
  call GetCurrentProcessId
  mov ecx, eax
  call t_n
  mov word [rdi], '-'
  add rdi, 2
  inc dword [d_no]
  mov ecx, [d_no]
  call t_n
  mov [d_end], rdi
  sub rdi, [d_root]
  xor eax, eax
  cmp rdi, F_ROOM * 2
  setb al
.out:
  add rsp, 32
  pop rdi
  ret

; group_path(ecx = a copy, from 0): d_root, and d_show, are the path of its folder.  rdi = its end.
; Clobbers rax, rcx, rdx, r8
group_path:
  mov rdi, [d_end]
  mov word [rdi], '\'
  add rdi, 2
  inc ecx
  jmp t_n

; eax = files(ecx = 1: only those that are there): the object has the paths of what is dragged: how many
files:
  push rbx
  push rsi
  push rdi
  push rbp
  push r12
  push r13
  sub rsp, 72                                     ; + 40: a STGMEDIUM
  mov r13d, ecx
  mov r12, [d_list]
  xor ebp, ebp
  mov eax, [r12 + ls_t.count]
  imul rcx, rax, (F_ROOM + 12 + COPY_NAME) * 2
  add rcx, 32
  call os_valloc
  test rax, rax
  jz .out
  mov rbx, rax                                    ; a DROPFILES, and the paths after it
  lea rsi, [rax + 20]
  mov [rbx], dword 20
  mov dword [rbx + 16], 1                         ; (UTF-16)
  mov ecx, [r12 + ls_t.count]
  mov [rsp + 64], ecx
  mov r12, [r12 + ls_t.items]
.item:
  mov ecx, [r12 + it_t.group]
  call group_path
  mov word [rdi], '\'
  lea r8, [rdi + 2]
  mov rcx, [r12 + it_t.name]
  mov edx, [r12 + it_t.name_n]
  call copy_name
  test r13d, r13d
  jz .take
  mov rcx, [d_root]
  call GetFileAttributesW
  cmp eax, -1
  je .next
.take:
  mov rcx, [d_show]
  mov rdi, rsi
  call t_w
  lea rsi, [rdi + 2]
  inc ebp
.next:
  add r12, it_t_size
  dec dword [rsp + 64]
  jnz .item
  mov rax, [d_end]
  mov word [rax], 0
  test ebp, ebp
  jz .free
  add rsi, 2                                      ; (one 0 more)
  sub rsi, rbx
  mov ecx, 0x42                                   ; GHND: it can be moved, and zeros
  mov rdx, rsi
  call GlobalAlloc
  test rax, rax
  jz .none
  mov r13, rax
  mov rcx, rax
  call GlobalLock
  mov rdi, rax
  mov rcx, rsi
  mov rsi, rbx
  rep movsb
  mov rcx, r13
  call GlobalUnlock
  mov qword [rsp + 40], 1                         ; TYMED_HGLOBAL
  mov [rsp + 48], r13
  and qword [rsp + 56], 0
  mov rcx, [d_wo]
  mov rcx, [rcx + wo_t.inner]
  lea rdx, [fmt_files]
  lea r8, [rsp + 40]
  mov r9d, 1                                      ; (the memory is the object's)
  mov rax, [rcx]
  call [rax + DO_SET]
  test eax, eax
  jns .free
  mov rcx, r13
  call GlobalFree
.none:
  xor ebp, ebp
.free:
  mov rcx, rbx
  call os_vfree
.out:
  mov eax, ebp
  add rsp, 72
  pop r13
  pop r12
  pop rbp
  pop rdi
  pop rsi
  pop rbx
  ret

; wipe(rcx = a folder's path, UTF-16, with \\?\ in front): it is deleted, with all that is in it.  Up to
; the first thing that can't be: somebody has it open.  What a link leads to stays
wipe:
  push rbx
  push rsi
  push rdi
  push r12
  push r13
  sub rsp, 32 + FD_SIZE                           ; + 32: a WIN32_FIND_DATAW
  mov rsi, rcx
  mov ecx, IF_PATH
  call os_valloc
  test rax, rax
  jz .out
  mov rbx, rax
  mov rdi, rax
  mov rcx, rsi
  call t_w
  mov r12, rdi                                    ; (its own path ends there)
.look:                                            ; the first thing in the folder at rbx, whose path ends
  mov dword [rdi], '\' | '*' << 16                ; at rdi
  mov dword [rdi + 4], 0
  mov rcx, rbx
  lea rdx, [rsp + 32]
  call FindFirstFileW
  cmp rax, -1
  je .stop
  mov rsi, rax
.name:
  cmp dword [rsp + 32 + FD_NAME], '.'             ; ("." and "..", UTF-16, with their 0)
  je .next
  cmp dword [rsp + 32 + FD_NAME], '.' | '.' << 16
  jne .found
  cmp word [rsp + 32 + FD_NAME + 4], 0
  je .next
.found:
  mov rcx, rsi
  call FindClose
  mov rax, rdi
  sub rax, rbx
  cmp rax, (IF_UNITS - 2) * 2
  jae .stop
  mov r13, rdi                                    ; (and back to here)
  mov word [rdi], '\'
  add rdi, 2
  lea rcx, [rsp + 32 + FD_NAME]
  call t_w
  mov esi, [rsp + 32 + FD_ATTR]
  test esi, ATTR_READONLY
  jz .writable
  mov rcx, rbx
  mov edx, ATTR_NORMAL
  call SetFileAttributesW
.writable:
  test esi, ATTR_DIR
  jz .file
  test esi, ATTR_REPARSE
  jz .look
  mov rcx, rbx                                    ; (a link to a folder: only itself)
  call RemoveDirectoryW
  jmp .deleted
.file:
  mov rcx, rbx
  call DeleteFileW
.deleted:
  test eax, eax
  jz .stop
  mov rdi, r13
  jmp .look
.next:
  mov rcx, rsi
  lea rdx, [rsp + 32]
  call FindNextFileW
  test eax, eax
  jnz .name
  mov rcx, rsi                                    ; it is empty
  call FindClose
  mov word [rdi], 0
  mov rcx, rbx
  call RemoveDirectoryW
  test eax, eax
  jz .stop
  cmp rdi, r12
  je .stop
.up:                                              ; the one that it was in
  sub rdi, 2
  cmp word [rdi], '\'
  jne .up
  jmp .look
.stop:
  mov rcx, rbx
  call os_vfree
.out:
  add rsp, 32 + FD_SIZE
  pop r13
  pop r12
  pop rdi
  pop rsi
  pop rbx
  ret

; sweep(): the folders of drags that are more than a day old are deleted (any B2R's)
sweep:
  push rbx
  push rsi
  push rdi
  sub rsp, 48 + FD_SIZE                           ; + 40: a FILETIME, + 48: a WIN32_FIND_DATAW
  mov ecx, IF_PATH
  call os_valloc
  test rax, rax
  jz .out
  mov rsi, rax
  mov rcx, rax
  call base
  test rax, rax
  jz .free
  mov rbx, rax
  mov rdi, r8
  lea rcx, [rsp + 40]
  call GetSystemTimeAsFileTime
  mov rax, DAY
  sub [rsp + 40], rax
  push rdi
  lea rcx, [w_old]
  call t_w
  pop rdi
  mov rcx, rbx
  lea rdx, [rsp + 48]
  call FindFirstFileW
  cmp rax, -1
  je .free
  xchg rsi, rax                                   ; rsi = the search,
  mov [rsp + 32], rax                             ;   and the memory
.name:
  mov eax, [rsp + 48 + FD_ATTR]
  and eax, ATTR_DIR | ATTR_REPARSE
  cmp eax, ATTR_DIR
  jne .next
  mov rax, [rsp + 48 + FD_WRITTEN]
  cmp rax, [rsp + 40]
  jae .next
  push rdi
  sub rsp, 40
  mov word [rdi], '\'
  add rdi, 2
  lea rcx, [rsp + 48 + 48 + FD_NAME]
  call t_w
  mov rcx, rbx
  call wipe
  add rsp, 40
  pop rdi
.next:
  mov rcx, rsi
  lea rdx, [rsp + 48]
  call FindNextFileW
  test eax, eax
  jnz .name
  mov rcx, rsi
  call FindClose
  mov rsi, [rsp + 32]
.free:
  mov rcx, rsi
  call os_vfree
.out:
  add rsp, 48 + FD_SIZE
  pop rdi
  pop rsi
  pop rbx
  ret

; ── Windows' drag ───────────────────────────────────────────────────────────────────────────────

; windows(): a drag of Windows' with what is in d_list, until it is over: d_how
windows:
  push rbx
  sub rsp, 64                                     ; + 48: the effect
  call ready
  test eax, eax
  jz .no
  call place
  test eax, eax
  jz .no
  mov ecx, wo_t_size
  call os_valloc                                  ; (zeros)
  test rax, rax
  jz .no
  mov rbx, rax
  lea rax, [object_fns]
  mov [rbx + wo_t.vt], rax
  lea rax, [async_fns]
  mov [rbx + wo_t.va], rax
  mov dword [rbx + wo_t.refs], 1
  mov [d_wo], rbx
  xor ecx, ecx
  xor edx, edx
  xor r8d, r8d
  xor r9d, r9d
  lea rax, [iid_data]
  mov [rsp + 32], rax
  lea rax, [rbx + wo_t.inner]
  mov [rsp + 40], rax
  call [ole_object]
  test eax, eax
  js .fails
  xor ecx, ecx                                    ; (none of them is there yet)
  call files
  test eax, eax
  jz .fails
  and dword [rsp + 48], 0
  xor ecx, ecx
  mov rdx, rbx
  lea r8, [source]
  mov r9d, EFFECT_COPY
  lea rax, [rsp + 48]
  mov [rsp + 32], rax
  call [ole_on]
  test eax, eax
  js .fails
  mov ecx, [rsp + 48]
  cmp eax, S_DROP
  jne .done
  mov [rbx + wo_t.taken], ecx
  jmp .done
.fails:
  lea rcx, [w_nodrag]
  call drop_say
.done:
  mov rcx, rbx
  call wo_release
.out:
  BACK 64, rbx
.no:
  lea rcx, [w_nodrag]
  call drop_say
  jmp .out

; eax = ready(): OLE, for this thread, and the shell's functions: 1; 0: there are none
ready:
  push rbx
  sub rsp, 32
  mov eax, 1
  cmp qword [ole_on], 0
  jne .out
  lea rcx, [s_oleinit]
  call ole_fn
  test rax, rax
  jz .no
  xor ecx, ecx
  call rax
  test eax, eax
  js .no
  lea rcx, [s_shell32]
  xor edx, edx
  mov r8d, 0x800                                  ; LOAD_LIBRARY_SEARCH_SYSTEM32
  call LoadLibraryExA
  mov rbx, rax
  test rax, rax
  jz .no
  mov rcx, rax
  lea rdx, [s_object]
  call GetProcAddress
  mov [ole_object], rax
  test rax, rax
  jz .no
  mov rcx, rbx
  lea rdx, [s_drag]
  call GetProcAddress
  mov [ole_on], rax
  test rax, rax
  setnz al
  movzx eax, al
.out:
  BACK 32, rbx
.no:
  xor eax, eax
  jmp .out

; our IDropSource.  HRESULT so_query(this, iid, void **)
so_query:
  mov rax, 0x46000000000000c0                     ; IID_IUnknown, IID_IDropSource
  cmp [rdx + 8], rax
  jne .no
  mov rax, [rdx]
  test rax, rax
  jz .yes
  cmp rax, 0x121
  jne .no
.yes:
  mov [r8], rcx
  xor eax, eax
  ret
.no:
  mov qword [r8], 0
  mov eax, E_NOINTERFACE
  ret

; ULONG so_ref(this): it is always there
so_ref:
  mov eax, 2
  ret

; HRESULT so_effect(this, DWORD effect): what a drop would do where the cursor is now
so_effect:
  cmp dword [d_busy], 0
  jne .ret
  and edx, 0x7fffffff                             ; (DROPEFFECT_SCROLL: its window moves on under it)
  mov [d_effect], edx
.ret:
  mov eax, S_CURSORS
  ret

; HRESULT so_continue(this, BOOL escape, DWORD keys): does the drag go on?  Windows asks at each message
; of the mouse or the keyboard, and many times a second besides.  The answer goes by what those messages
; say of the button, as does the place of a drop: the next ones may wait already.  But the button can have
; gone up before Windows listened to it: if it is up for a while and no message says so, it counts
so_continue:
  push rbx
  push rsi
  sub rsp, 40
  xor eax, eax
  cmp [d_busy], eax
  jne .out
  cmp [d_how], eax
  jne .known
  test edx, edx
  jnz .not
  mov ebx, r8d                                    ; MK_LBUTTON 1, MK_RBUTTON 2, MK_MBUTTON 16
  and ebx, 1
  mov eax, r8d
  and eax, 2
  lea ebx, [rbx + rax*2]
  shr r8d, 3
  and r8d, 2
  or ebx, r8d
  call scr_pressed
  cmp ebx, [d_btn]
  jne .told
  mov dword [d_seen], 1
  cmp eax, ebx
  je .held
  mov ebx, eax
  call GetTickCount64
  cmp qword [d_since], 0
  jne .since
  mov [d_since], rax
.since:
  sub rax, [d_since]
  cmp rax, LOST_MS
  jae .changed
  jmp .still
.told:
  cmp dword [d_seen], 0
  jne .changed
  mov ebx, eax                                    ; (no message has told of it: that is nothing to go by)
  cmp ebx, [d_btn]
  jne .changed
.held:
  and qword [d_since], 0
.still:
  call scr_over
  cmp eax, OVER_IN
  je .back
  xor eax, eax
  jmp .out
.changed:
  test ebx, ebx                                   ; (another button as well: that is no)
  jnz .not
  call scr_over
  cmp eax, OVER_RIM
  jae .back
  cmp eax, OVER_FRAME
  je .not
  cmp dword [d_effect], 0
  je .not
  call take
  test eax, eax
  jz .not
  mov ecx, HOW_DROP
  jmp .how
.back:
  mov ecx, HOW_BACK
  jmp .how
.not:
  mov ecx, HOW_NOT
.how:
  mov [d_how], ecx
.known:
  mov eax, S_CANCEL
  mov ecx, S_DROP
  cmp dword [d_how], HOW_DROP
  cmove eax, ecx
.out:
  BACK 40, rbx, rsi

; eax = take(): the files have been dropped: they are copied out of IRIX, and the object has those that
; are there then: how many
take:
  sub rsp, 40
  mov dword [d_busy], 1                           ; (Windows may ask again meanwhile)
  call ReleaseCapture                             ; (it has the mouse until it is told: no click would
  call irix_ends                                  ; reach the copier's windows)
  mov rcx, [d_wo]
  mov dword [rcx + wo_t.made], 1
  mov rax, [d_root]                               ; (its path, to delete it by)
  lea rdx, [rcx + wo_t.folder]
.path:
  mov cx, [rax]
  mov [rdx], cx
  add rax, 2
  add rdx, 2
  test cx, cx
  jnz .path
  mov rax, [d_base]
  mov word [rax], 0
  mov rcx, [d_root]
  xor edx, edx
  call CreateDirectoryW                           ; (it may be there)
  mov rax, [d_base]
  mov word [rax], '\'
  mov rcx, [d_root]
  xor edx, edx
  call CreateDirectoryW
  mov rcx, [d_list]
  xor edx, edx
  mov r8, [d_hwnd]
  call copies
  mov ecx, eax
  xor eax, eax
  cmp ecx, CR_STOPPED
  je .out
  mov ecx, 1
  call files
.out:
  and dword [d_busy], 0
  add rsp, 40
  ret

; ── the object with the files ───────────────────────────────────────────────────────────────────

; HRESULT wo_query(this, iid, void **)
wa_query:
  sub rcx, wo_t.va
wo_query:
  mov r9, [rdx]
  mov rdx, [rdx + 8]
  mov rax, 0x46000000000000c0
  cmp rdx, rax
  jne .async
  mov rax, rcx
  test r9, r9                                     ; IID_IUnknown
  jz .yes
  cmp r9, 0x10e                                   ; IID_IDataObject
  je .yes
.no:
  mov qword [r8], 0
  mov eax, E_NOINTERFACE
  ret
.async:
  mov rax, 0xd45bdf976000a98e                     ; IID_IDataObjectAsyncCapability
  cmp rdx, rax
  jne .no
  mov rax, 0x11d2f6913d8b0590
  cmp r9, rax
  jne .no
  lea rax, [rcx + wo_t.va]
.yes:
  mov [r8], rax
  inc dword [rcx + wo_t.refs]
  xor eax, eax
  ret

; ULONG wo_ref(this)
wa_ref:
  sub rcx, wo_t.va
wo_ref:
  mov eax, [rcx + wo_t.refs]
  inc eax
  mov [rcx + wo_t.refs], eax
  ret

; ULONG wo_release(this): with the last one who has it the folder goes, unless somebody has taken the
; paths, and may come for the files
wa_release:
  sub rcx, wo_t.va
wo_release:
  mov eax, [rcx + wo_t.refs]
  dec eax
  mov [rcx + wo_t.refs], eax
  jz .last
  ret
.last:
  push rbx
  sub rsp, 32
  mov rbx, rcx
  mov rcx, [rbx + wo_t.inner]
  test rcx, rcx
  jz .folder
  mov rax, [rcx]
  call [rax + COM_RELEASE]
.folder:
  cmp dword [rbx + wo_t.made], 0
  je .free
  cmp dword [rbx + wo_t.begun], 0
  jne .wipe
  cmp dword [rbx + wo_t.taken], 0
  jne .free
.wipe:
  lea rcx, [wiper]                                ; (it can take long)
  mov rdx, rbx
  xor r8d, r8d
  call os_thread
  mov rcx, rax
  test rax, rax
  jz .free
  call CloseHandle
  jmp .out
.free:
  mov rcx, rbx
  call os_vfree
.out:
  xor eax, eax
  BACK 32, rbx

; DWORD wiper(rcx = a wo_t that nobody has any more): its folder is deleted, and itself
wiper:
  push rbx
  sub rsp, 32
  mov rbx, rcx
  lea rcx, [rbx + wo_t.folder]
  call wipe
  mov rcx, rbx
  call os_vfree
  xor eax, eax
  BACK 32, rbx

; the rest of IDataObject is Windows' own object's
%assign N 3
%rep 9
wo_f%[N]:
  mov rcx, [rcx + wo_t.inner]
  mov rax, [rcx]
  jmp [rax + N * 8]
%assign N N + 1
%endrep

; IDataObjectAsyncCapability: yes, a program may copy the files on a thread of its own.  Explorer says
; when it begins (StartOperation), but not when it is done: then it has no use for the object any more
wa_set:                                           ; SetAsyncMode(this, BOOL)
wa_end:                                           ; EndOperation(this, HRESULT, IBindCtx *, DWORD)
  xor eax, eax
  ret
wa_get:                                           ; GetAsyncMode(this, BOOL *)
  mov dword [rdx], 1
  xor eax, eax
  ret
wa_start:                                         ; StartOperation(this, IBindCtx *)
  mov dword [rcx - wo_t.va + wo_t.begun], 1
  xor eax, eax
  ret
wa_is:                                            ; InOperation(this, BOOL *)
  mov eax, [rcx - wo_t.va + wo_t.begun]
  mov [rdx], eax
  xor eax, eax
  ret

; ── a script ────────────────────────────────────────────────────────────────────────────────────

; rax = out_request(rcx = a COPYDATASTRUCT): another program's.  MC_OUT: the path of a folder in Windows,
; UTF-16, with its 0: what is dragged in IRIX now is copied there, and the drag is cancelled: 1; 0: it
; can't be.  MC_OUTED: what has come of it: 0: not yet; else OUT_* (control.inc)
out_request:
  push rbx
  push rsi
  push rdi
  sub rsp, 32
  mov rax, [rcx]                                  ; dwData
  mov edx, [rcx + 8]                              ; cbData
  mov rsi, [rcx + 16]                             ; lpData
  cmp rax, MC_OUTED
  je .state
  ja .no
  cmp edx, 2 * 2
  jb .no
  cmp edx, F_ROOM * 2
  ja .no
  test edx, 1
  jnz .no
  cmp word [rsi + rdx - 2], 0
  jne .no
  cmp qword [g_windows + win_t.hwnd], 0           ; (Escape goes through its keyboard)
  je .no
  cmp dword [s_on], 0
  jne .no
  mov edi, edx
  mov ecx, ot_t_size + XPKT
  call os_valloc
  test rax, rax
  jz .no
  mov rbx, rax
  add rax, ot_t_size
  mov [rbx + xc_t.pkt], rax
  mov ecx, edi
  lea rdi, [rbx + ot_t.folder]
  rep movsb
  mov rax, [g_windows + win_t.hwnd]
  mov [rbx + ot_t.hwnd], rax
  mov dword [rbx + ot_t.script], 1
  and dword [s_state], 0
  mov dword [s_on], 1
  lea rcx, [irix]
  mov rdx, rbx
  xor r8d, r8d
  call os_thread
  test rax, rax
  jz .nothread
  mov rcx, rax
  call CloseHandle
  mov eax, 1
.out:
  BACK 32, rbx, rsi, rdi
.nothread:
  and dword [s_on], 0
  mov rcx, rbx
  call os_vfree
.no:
  xor eax, eax
  jmp .out
.state:
  mov eax, [s_state]
  cmp dword [s_on], 0
  je .out
  xor eax, eax
  jmp .out
