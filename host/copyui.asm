;
; copyui.asm - copying files into IRIX and out of it as a person or another program asks for it: files
; dropped on the window, its menu, the dialog with IRIX's files, the CD that sets a disk up for it, and
; tools/drive.py's put and get.  host/copy.asm does the copying; docs/files.md "Copies" describes it
;
; ════════════════════════════════════════════════════════════════════════════════════════════════
;  All of it is the control thread's (host/control.asm), and none of it waits for a copy: that is
;  queued, and tells the person itself how it goes.
;
;  What is dropped on the window goes to the place in IRIX that is there, if something takes files
;  there (host/drop.asm).  Else, and by the menu, files land on the Desktop of the user who is logged in
;  on IRIX's screen.  What comes out is chosen in a dialog that lists one folder of IRIX's at a time:
;  IRIX's own ls, by the same way as the copies (CJ_LIST).
;
;  The set-up.  A disk has to be told of B2R once: two lines in files of /etc, and a start-up
;  script (tools/guest/setup, which is in b2r.exe too).  The menu puts it into the CD-ROM drive as
;  a CD; a person runs it in IRIX, as root.
; ════════════════════════════════════════════════════════════════════════════════════════════════
;

%include "control.inc"
%include "dialog.inc"
%include "copy.inc"
%include "osutil.inc"
%include "cold.inc"                               ; (sys/: shorter instructions)
%include "wtext.inc"                              ; (sys/: WSTR)

default rel
bits 64

global copyui_menu, copyui_chosen, copyui_dropped, copyui_request, copy_files

extern copy_new, copy_queue, copy_answer, copy_stop ; (host/copy.asm)
extern drop_files                                 ; (host/drop.asm)
extern scr_spot                                   ; (gfx/screen.asm)
extern media_setup                                ; (host/media.asm)
extern g_home                                     ; (host/page.asm)
extern dlg_tell, dlg_pick                         ; (host/dialog.asm)
extern os_vfree, os_reserve, os_grow              ; (sys/osutil.asm)
extern CreatePopupMenu, AppendMenuW, GetModuleHandleA, DialogBoxIndirectParamW, EndDialog
extern SetDlgItemTextW, GetDlgItemTextW, SendDlgItemMessageW, GetDlgItem, GetFocus
extern GetTempPathW, CreateDirectoryW, RemoveDirectoryW, CreateFileW, WriteFile, CloseHandle
extern DeleteFileW, InvalidateRect, LoadLibraryExA, GetProcAddress

; the menu's items: MENU_COPY + these * 16
CI_FILES      equ 0
CI_FOLDER     equ 1
CI_OUT        equ 2
CI_STOP       equ 3
CI_SETUP      equ 4

REQUEST_MAX   equ 16 << 20                        ; a request's bytes, at most
NAME_ROOM     equ 260                             ; a name in IRIX, and its 0

MF_POPUP      equ 0x0010
MF_SEPARATOR  equ 0x0800
MB_OKCANCEL   equ 0x0001
IDOK          equ 1
WM_SETREDRAW  equ 0x000b
WM_INITDIALOG equ 0x0110
WM_COMMAND    equ 0x0111
EM_LIMITTEXT  equ 0x00c5
LB_ADDSTRING  equ 0x0180
LB_RESET      equ 0x0184
LB_GETSEL     equ 0x0187
LB_GETCURSEL  equ 0x0188
LB_GETTEXT    equ 0x0189
LB_GETCOUNT   equ 0x018b
LB_GETSELCOUNT equ 0x0190
LBN_DBLCLK    equ 2

; the dialog's controls
D_PATH        equ 100
D_LIST        equ 101
D_NOTE        equ 102
D_COPY        equ 103

; a control of a dialog: its class, style, place and size (dialog units), id, text
%macro CONTROL 8
  align 4, db 0
  dd 0x50000000 | (%2), 0                         ; WS_CHILD, WS_VISIBLE
  dw %3, %4, %5, %6, %7
  dw 0xffff, %1
  dw __?utf16le?__(%8), 0
  dw 0
%endmacro
C_BUTTON      equ 0x80
C_EDIT        equ 0x81
C_TEXT        equ 0x82
C_LISTBOX     equ 0x83
WS_TABSTOP    equ 0x00010000
WS_BORDER     equ 0x00800000
WS_VSCROLL    equ 0x00200000

section .rdata
align 4, db 0
out_dlg:      dd 0x80c808c8, 0                    ; WS_POPUP, _CAPTION, _SYSMENU; DS_CENTER, _MODALFRAME,
              dw 7                                ;   _SHELLFONT; its controls,
              dw 0, 0, 260, 200                   ;   its size
              dw 0, 0
              dw __?utf16le?__("Copy files out of IRIX"), 0
              dw 8
              dw __?utf16le?__("MS Shell Dlg"), 0
  CONTROL C_TEXT, 0, 7, 9, 26, 8, -1, "&Folder:"
  CONTROL C_EDIT, WS_TABSTOP | WS_BORDER | 0x80, 35, 7, 172, 13, D_PATH, ""  ; ES_AUTOHSCROLL
  CONTROL C_BUTTON, WS_TABSTOP | 1, 211, 6, 42, 14, IDOK, "&Go"              ; BS_DEFPUSHBUTTON
  CONTROL C_LISTBOX, WS_TABSTOP | WS_BORDER | WS_VSCROLL | 0x941, 7, 26, 246, 140, D_LIST, ""
                                                  ; LBS_NOTIFY, _HASSTRINGS, _NOINTEGRALHEIGHT, _EXTENDEDSEL
  CONTROL C_TEXT, 0, 7, 170, 246, 8, D_NOTE, ""
  CONTROL C_BUTTON, WS_TABSTOP, 133, 181, 74, 14, D_COPY, "&Copy to Windows..."
  CONTROL C_BUTTON, WS_TABSTOP, 211, 181, 42, 14, IDCANCEL, "Close"

WSTR w_menu,    "Copy files"
WSTR w_mfiles,  "Files into IRIX..."
WSTR w_mfolder, "A folder into IRIX..."
WSTR w_mout,    "Out of IRIX..."
WSTR w_mstop,   "Stop copying"
WSTR w_msetup,  "Set IRIX up for this..."
WSTR w_tfiles,  "Files to copy to the Desktop in IRIX"
WSTR w_tfolder, "A folder to copy to the Desktop in IRIX"
WSTR w_twhere,  "Where in Windows to copy it to"
WSTR w_asking,  "Asking IRIX..."
WSTR w_hint,    "Double-click a folder to look into it. Ctrl and Shift choose several."
WSTR w_choose,  "Choose files or folders first."
WSTR w_up,      "../"                             ; (the list has the folder above first)
WSTR w_setup,   `Each IRIX disk has to be told of B2R once, before files can be copied or folders shared.\n\nOK puts a CD with a script for that into the CD-ROM drive. Then log in to IRIX as root and type:\n\n    sh /CDROM/setup\n\nIt turns on IRIX's Ethernet to B2R at every start, lets B2R copy as any user but root without a password, and puts the folders that you share with IRIX into /host.\n\nTo undo it: sh /CDROM/setup remove`
WSTR w_nodrive, "This machine has no CD-ROM drive to put the set-up script into. Start B2R with one: -R 0,4"
WSTR w_nodrive2, "This machine has no CD-ROM drive to put the set-up script into. Its settings have a page for that: Disks and CDs."
WSTR w_notemp,  "The set-up script can't be written to Windows' temporary folder."
WSTR w_temp,    "b2r-setup"
WSTR w_f1,      "\setup"
WSTR w_f2,      "\b2r.rc"

s_shell32:    db "shell32.dll", 0
s_dropped:    db "DragQueryFileW", 0
s_dropwhere:  db "DragQueryPoint", 0
s_dropfree:   db "DragFinish", 0
setup_sh:     incbin "tools/guest/setup"
setup_sh_n    equ $ - setup_sh
setup_rc:     incbin "tools/guest/b2r.rc"
setup_rc_n    equ $ - setup_rc

section .bss
alignb 8
d_hwnd:       resq 1                              ; the dialog, and the window it is over
d_owner:      resq 1
d_asking:     resd 1                              ; 1: a list has been asked for
alignb 8
cur:          resb CJ_DIR                         ; the folder it shows ('': none yet: the home)
want:         resb CJ_DIR + NAME_ROOM             ; the one asked for
wname:        resw CJ_DIR                         ; a name or a path, UTF-16
wtmp:         resw 600

section .text

; ── jobs ────────────────────────────────────────────────────────────────────────────────────────

; rax = narrow(rcx = UTF-16, NUL-terminated, rdx = room, r8d = its bytes): it in ISO 8859-1, with its
; 0: what isn't in it is "?", and what doesn't fit is cut.  rax = after the 0 in the UTF-16, rdx = after
; the 0 in the room
narrow:
.ch:
  movzx eax, word [rcx]
  add rcx, 2
  cmp eax, 0x100
  jb .put
  mov eax, '?'
.put:
  cmp r8d, 1
  jbe .full
  dec r8d
  mov [rdx], al
  inc rdx
  test eax, eax
  jnz .ch
  mov rax, rcx
  ret
.full:                                            ; (its end, all the same)
  mov byte [rdx], 0
  test eax, eax
  jnz .ch
  inc rdx
  mov rax, rcx
  ret

; rax = wskip(rcx = UTF-16, NUL-terminated): after its 0
wskip:
  add rcx, 2
  cmp word [rcx - 2], 0
  jne wskip
  mov rax, rcx
  ret

; rax = wlist(rcx = paths, UTF-16, each with its 0, and one 0 more): after the last 0
wlist:
  add rcx, 2
  cmp word [rcx - 2], 0
  jne wlist
  add rcx, 2
  cmp word [rcx - 2], 0
  jne wlist
  mov rax, rcx
  ret

; eax = copy_files(rcx = the window, rdx = Windows paths, UTF-16, each with its 0, and one 0 more): to
; the Desktop of whoever is logged in on IRIX's screen: the copy's number; 0: no memory.  (Any thread)
copy_files:
  push rbx
  push rsi
  push rdi
  sub rsp, 32
  mov rbx, rcx
  mov rsi, rdx
  mov rcx, rdx
  call wlist
  mov rdi, rax
  sub rdi, rsi
  mov rcx, rdi
  call copy_new
  test rax, rax
  jz .out
  mov [rax + cj_t.hwnd], rbx
  mov dword [rax + cj_t.kind], CJ_IN
  mov rcx, rdi
  mov rdi, [rax + cj_t.win]
  rep movsb
  mov rcx, rax
  call copy_queue
.out:
  BACK 32, rbx, rsi, rdi

; copyui_dropped(rcx = a window, rdx = the files dropped on it, an HDROP): into IRIX with them.
; (shell32.dll is loaded for the first: most runs need none of it)
copyui_dropped:
  push rbx
  push rsi
  push rdi
  push r12
  push r13
  push r14
  push r15
  sub rsp, 80                                     ; + 32: an ar_t; + 64: a path's length, or a POINT
  mov r12, rcx
  mov r13, rdx
  lea rcx, [s_shell32]
  xor edx, edx
  mov r8d, 0x800                                  ; LOAD_LIBRARY_SEARCH_SYSTEM32
  call LoadLibraryExA
  mov rbx, rax
  test rax, rax
  jz .out
  mov rcx, rax
  lea rdx, [s_dropwhere]                          ; where: r15d = the place on IRIX's display; -1: not
  call GetProcAddress                             ; on the window's client area
  mov rcx, r13
  lea rdx, [rsp + 64]
  call rax
  or r15d, -1
  test eax, eax
  jz .what
  mov rcx, r12
  mov eax, [rsp + 64]
  mov edx, [rsp + 68]
  call scr_spot
  mov r15d, eax
.what:
  mov rcx, rbx
  lea rdx, [s_dropped]
  call GetProcAddress
  mov r14, rax
  lea rcx, [rsp + 32]
  mov edx, 256 << 20
  call os_reserve
  test rax, rax
  jz .done
  mov rcx, r13                                    ; how many there are
  or edx, -1
  xor r8d, r8d
  xor r9d, r9d
  call r14
  mov esi, eax
  xor edi, edi
.file:
  cmp edi, esi
  jae .end
  mov rcx, r13                                    ; a path's length, without its 0
  mov edx, edi
  xor r8d, r8d
  xor r9d, r9d
  call r14
  test eax, eax
  jz .next
  inc eax
  mov [rsp + 64], eax
  lea rcx, [rsp + 32]
  lea edx, [rax + rax]
  call os_grow
  test rax, rax
  jz .end
  mov rcx, r13
  mov edx, edi
  mov r8, rax
  mov r9d, [rsp + 64]
  call r14
.next:
  inc edi
  jmp .file
.end:
  cmp qword [rsp + 32 + ar_t.used], 0
  je .free
  lea rcx, [rsp + 32]                             ; (the 0 more)
  mov edx, 2
  call os_grow
  test rax, rax
  jz .free
  mov rcx, r12
  mov rdx, [rsp + 32 + ar_t.base]
  mov r8, [rsp + 32 + ar_t.used]
  mov r9d, r15d
  call drop_files
.free:
  mov rcx, [rsp + 32 + ar_t.base]
  call os_vfree
.done:
  mov rcx, rbx
  lea rdx, [s_dropfree]
  call GetProcAddress
  mov rcx, r13
  call rax
.out:
  BACK 80, rbx, rsi, rdi, r12, r13, r14, r15

; rax = copyui_request(rcx = a COPYDATASTRUCT): another program's.  MC_PUT: strings, UTF-16, each with
; its 0: "over", "both" or "" (what has the name of something new: CJF_*), IRIX's user or "", the
; folder in IRIX or "", the Windows files and folders, and one 0 more.  MC_GET: the same three, the
; Windows folder, then the names in IRIX's folder, those with a *, ? or [ as patterns.  The copy's
; number; 0: it isn't a request.  MC_ANSWER, MC_STOP: a copy's number, 4 bytes: its CR_* (copy_answer)
copyui_request:
  push rbx
  push rsi
  push rdi
  push r12
  push r13
  push r14
  sub rsp, 40
  mov r12, [rcx]                                  ; dwData
  mov edi, [rcx + 8]                              ; cbData
  mov rsi, [rcx + 16]                             ; lpData
  cmp r12, MC_ANSWER
  je .number
  cmp r12, MC_STOP
  je .number
  cmp r12, MC_GET
  ja .bad
  cmp edi, 10                                     ; (five empty strings)
  jb .bad
  cmp edi, REQUEST_MAX
  ja .bad
  test edi, 1
  jnz .bad
  cmp dword [rsi + rdi - 4], 0
  jne .bad
  lea r14, [rsi + rdi]                            ; its end
  lea rcx, [rdi + rdi]
  call copy_new
  test rax, rax
  jz .out
  mov rbx, rax
  mov eax, CJF_OVER
  cmp word [rsi], 'o'
  je .flags
  mov eax, CJF_BOTH
  cmp word [rsi], 'b'
  je .flags
  xor eax, eax
.flags:
  mov [rbx + cj_t.flags], eax
  mov rcx, rsi
  call wskip
  mov rcx, rax
  cmp rcx, r14
  jae .drop
  lea rdx, [rbx + cj_t.user]
  mov r8d, CJ_USER
  call narrow
  mov rcx, rax
  cmp rcx, r14
  jae .drop
  lea rdx, [rbx + cj_t.dir]
  mov r8d, CJ_DIR
  call narrow
  mov rsi, rax
  cmp rsi, r14
  jae .drop
  mov dword [rbx + cj_t.kind], CJ_IN
  cmp word [rsi], 0
  je .drop
  mov rdi, [rbx + cj_t.win]
  cmp r12, MC_GET
  je .get
  mov rcx, r14                                    ; the paths, as they are
  sub rcx, rsi
  rep movsb
  jmp .go
.get:
  mov dword [rbx + cj_t.kind], CJ_OUT
.folder:
  lodsw
  stosw
  test ax, ax
  jnz .folder
  cmp rsi, r14
  jae .drop
  mov r12, rsi
  mov [rbx + cj_t.names], rdi
  xor r13d, r13d                                  ; the names, then the patterns
.names:
  mov rsi, r12
.name:
  cmp word [rsi], 0
  je .named
  mov rcx, rsi
  call is_pattern
  mov rcx, rsi
  cmp eax, r13d
  je .take
  call wskip
  mov rsi, rax
  jmp .name
.take:
  mov rdx, rdi
  mov r8d, 0x10000
  call narrow
  mov rsi, rax
  mov rdi, rdx
  jmp .name
.named:
  inc rdi                                         ; (one 0 more: it is all zeros)
  inc r13d
  cmp r13d, 2
  je .go
  mov [rbx + cj_t.globs], rdi
  jmp .names
.go:
  mov rcx, rbx
  call copy_queue
.out:
  mov eax, eax
  BACK 40, rbx, rsi, rdi, r12, r13, r14
.drop:
  mov rcx, rbx
  call os_vfree
.bad:
  xor eax, eax
  jmp .out
.number:
  cmp edi, 4
  jne .bad
  mov ecx, [rsi]
  cmp r12, MC_STOP
  je .stop
  call copy_answer
  jmp .out
.stop:
  call copy_stop
  mov eax, 1
  jmp .out

; eax = is_pattern(rcx = a name, UTF-16): 1: there is a *, ? or [ in it
is_pattern:
  movzx eax, word [rcx]
  add rcx, 2
  test eax, eax
  jz .out
  cmp eax, '*'
  je .yes
  cmp eax, '?'
  je .yes
  cmp eax, '['
  jne is_pattern
.yes:
  mov eax, 1
.out:
  ret

; ── the menu ────────────────────────────────────────────────────────────────────────────────────

; copyui_menu(rcx = the menu of a window just made): our items in it (the window's thread)
copyui_menu:
  push rbx
  push rsi
  sub rsp, 40
  mov rsi, rcx
  call CreatePopupMenu
  mov rbx, rax
%macro ITEM 2                                     ; CI_*, its text
  mov rcx, rbx
  xor edx, edx
  mov r8d, MENU_COPY + %1 * 16
  lea r9, [%2]
  call AppendMenuW
%endmacro
%macro LINE 0
  mov rcx, rbx
  mov edx, MF_SEPARATOR
  xor r8d, r8d
  xor r9d, r9d
  call AppendMenuW
%endmacro
  ITEM CI_FILES, w_mfiles
  ITEM CI_FOLDER, w_mfolder
  ITEM CI_OUT, w_mout
  ITEM CI_STOP, w_mstop
  LINE
  ITEM CI_SETUP, w_msetup
  mov rcx, rsi
  mov edx, MF_POPUP
  mov r8, rbx
  lea r9, [w_menu]
  call AppendMenuW
  BACK 40, rbx, rsi

; copyui_chosen(ecx = an item of the menu, rdx = the window)
copyui_chosen:
  push rbx
  push rsi
  sub rsp, 40
  mov rbx, rdx
  sub ecx, MENU_COPY
  shr ecx, 4
  mov edx, DP_FILES
  lea r8, [w_tfiles]
  test ecx, ecx
  jz .pick
  cmp ecx, CI_OUT
  je .dialog
  ja .other
  mov edx, DP_FOLDER
  lea r8, [w_tfolder]
.pick:
  mov rcx, rbx
  call dlg_pick
  test rax, rax
  jz .out
  mov rsi, rax
  mov rcx, rbx
  mov rdx, rax
  call copy_files
  mov rcx, rsi
  call os_vfree
  jmp .out
.dialog:
  xor ecx, ecx
  call GetModuleHandleA
  mov rcx, rax
  lea rdx, [out_dlg]
  mov r8, rbx
  lea r9, [out_proc]
  mov [rsp + 32], rbx
  call DialogBoxIndirectParamW
  jmp .out
.other:
  cmp ecx, CI_SETUP
  je .setup
  xor ecx, ecx                                    ; (the one being done)
  call copy_stop
  jmp .out
.setup:
  mov rcx, rbx
  call setup
.out:
  BACK 40, rbx, rsi

; ── the dialog: files out of IRIX ───────────────────────────────────────────────────────────────

; INT_PTR out_proc(hwnd, msg, wparam, lparam)
out_proc:
  push rbx
  push rsi
  push rdi
  sub rsp, 48
  mov rbx, rcx
  cmp edx, WM_COMMAND
  je .command
  cmp edx, WM_LISTED
  je .listed
  xor eax, eax
  cmp edx, WM_INITDIALOG
  jne .out
  mov [d_hwnd], rcx
  mov [d_owner], r9
  mov [d_asking], eax
  mov edx, D_PATH
  mov r8d, EM_LIMITTEXT
  mov r9d, CJ_DIR - 1
  mov [rsp + 32], rax
  call SendDlgItemMessageW
  lea rcx, [cur]                                  ; where it was the last time
  lea rdx, [want]
.want:
  mov al, [rcx]
  mov [rdx], al
  inc rcx
  inc rdx
  test al, al
  jnz .want
  call ask_list
  mov eax, 1                                      ; (the focus goes to the first control)
  jmp .out

.listed:                                          ; r8d = CR_*, r9 = the folder and its names
  and dword [d_asking], 0
  mov rsi, r9
  lea r8, [wname]
  mov word [r8], 0
  test rsi, rsi
  jz .note                                        ; (it isn't there: the person knows why)
  call show_list
  mov rcx, rsi
  call os_vfree
  lea r8, [w_hint]
.note:
  mov rcx, rbx
  mov edx, D_NOTE
  call SetDlgItemTextW
  jmp .yes

.command:
  movzx eax, r8w
  shr r8d, 16
  cmp eax, IDCANCEL
  je .close
  cmp eax, D_COPY
  je .copy
  cmp eax, D_LIST
  je .list
  cmp eax, IDOK
  jne .no
  call GetFocus                                   ; Return, or "Go": in the list, what is chosen;
  mov rsi, rax                                    ; else the path typed
  mov rcx, rbx
  mov edx, D_LIST
  call GetDlgItem
  cmp rax, rsi
  je .open
  mov rcx, rbx
  mov edx, D_PATH
  lea r8, [wname]
  mov r9d, CJ_DIR
  call GetDlgItemTextW
  lea rcx, [wname]
  lea rdx, [want]
  mov r8d, CJ_DIR
  call narrow
  call ask_list
  jmp .yes
.list:
  cmp r8d, LBN_DBLCLK
  jne .no
.open:
  mov rcx, rbx
  mov edx, D_LIST
  mov r8d, LB_GETCURSEL
  xor r9d, r9d
  mov [rsp + 32], r9
  call SendDlgItemMessageW
  test eax, eax
  js .yes
  mov ecx, eax
  call item                                       ; wname
  lea rcx, [want]                                 ; the folder it is in, a /, and its name
  lea rdx, [cur]
.cur:
  mov al, [rdx]
  mov [rcx], al
  inc rdx
  inc rcx
  test al, al
  jnz .cur
  mov byte [rcx - 1], '/'
  mov rdx, rcx
  lea rcx, [wname]
  mov r8d, NAME_ROOM
  call narrow
  cmp byte [rdx - 2], '/'
  jne .copy                                       ; (a file)
  call ask_list
  jmp .yes
.copy:
  call copy_chosen
  test eax, eax
  jz .yes
.close:
  mov rcx, rbx
  xor edx, edx
  call EndDialog
.yes:
  mov eax, 1
  jmp .out
.no:
  xor eax, eax
.out:
  BACK 48, rbx, rsi, rdi

; ask_list(): what is in the folder want: it comes as WM_LISTED
ask_list:
  push rbx
  sub rsp, 32
  cmp dword [d_asking], 0
  jne .out
  xor ecx, ecx
  call copy_new
  test rax, rax
  jz .out
  mov rbx, rax
  mov dword [d_asking], 1
  mov dword [rbx + cj_t.kind], CJ_LIST
  mov rax, [d_hwnd]
  mov [rbx + cj_t.hwnd], rax
  lea rcx, [want]
  lea rdx, [rbx + cj_t.dir]
  mov r8d, CJ_DIR - 1
.ch:
  mov al, [rcx]
  mov [rdx], al
  inc rcx
  inc rdx
  dec r8d
  jz .said                                        ; (cut: IRIX won't find it, and says so)
  test al, al
  jnz .ch
.said:
  mov rcx, [d_hwnd]
  mov edx, D_NOTE
  lea r8, [w_asking]
  call SetDlgItemTextW
  mov rcx, rbx
  call copy_queue
.out:
  BACK 32, rbx

; show_list(rsi = WM_LISTED's block): the folder's path and names in the dialog.  Clobbers rdi
show_list:
  push rbx
  push rsi
  sub rsp, 40
  mov rbx, [d_hwnd]
  lea rdx, [cur]
  lea rcx, [wname]
  mov r8d, CJ_DIR - 1
.path:
  movzx eax, byte [rsi]
  inc rsi
  mov [rdx], al
  mov [rcx], ax
  inc rdx
  add rcx, 2
  test eax, eax
  jz .shown
  dec r8d
  jnz .path
  mov byte [rdx], 0
  mov word [rcx], 0
.rest:
  inc rsi
  cmp byte [rsi - 1], 0
  jne .rest
.shown:
  mov rcx, rbx
  mov edx, D_PATH
  lea r8, [wname]
  call SetDlgItemTextW
%macro LIST 2-3                                   ; a message to the list (of the dialog rbx), its
  mov rcx, rbx                                    ; wParam, and its lParam's address (0)
  mov edx, D_LIST
  mov r8d, %1
  mov r9d, %2
%if %0 == 3
  lea rax, [%3]
%else
  xor eax, eax
%endif
  mov [rsp + 32], rax
  call SendDlgItemMessageW
%endmacro
  LIST WM_SETREDRAW, 0
  LIST LB_RESET, 0
  cmp word [cur], '/'                             ; (the top folder has none above it)
  je .name
  LIST LB_ADDSTRING, 0, w_up
.name:
  cmp byte [rsi], 0
  je .end
  lea rdi, [wname]
.ch:
  movzx eax, byte [rsi]
  inc rsi
  mov [rdi], ax
  add rdi, 2
  test eax, eax
  jnz .ch
  LIST LB_ADDSTRING, 0, wname
  jmp .name
.end:
  LIST WM_SETREDRAW, 1
  mov rcx, rbx
  mov edx, D_LIST
  call GetDlgItem
  mov rcx, rax
  xor edx, edx
  mov r8d, 1
  call InvalidateRect
  BACK 40, rbx, rsi

; item(ecx = a line of the list): its text in wname
item:
  sub rsp, 56
  mov r9d, ecx
  mov rcx, [d_hwnd]
  mov edx, D_LIST
  mov r8d, LB_GETTEXT
  lea rax, [wname]
  mov [rsp + 32], rax
  call SendDlgItemMessageW
  add rsp, 56
  ret

; eax = copy_chosen(): what is chosen in the list, to a Windows folder that the person chooses: 1: it
; is on its way
copy_chosen:
  push rbx
  push rsi
  push rdi
  push r12
  push r13
  push r14
  sub rsp, 56
  mov r12, [d_hwnd]
  mov rbx, r12
  LIST LB_GETSELCOUNT, 0
  mov r13d, eax
  test eax, eax
  jg .where
  mov rcx, r12
  mov edx, D_NOTE
  lea r8, [w_choose]
  call SetDlgItemTextW
  xor eax, eax
  jmp .out
.where:
  mov rcx, r12
  mov edx, DP_FOLDER
  lea r8, [w_twhere]
  call dlg_pick
  test rax, rax
  jz .out
  mov rsi, rax
  mov rcx, rax
  call wlist
  sub rax, rsi
  imul ecx, r13d, NAME_ROOM
  add rcx, rax
  add rcx, 2
  call copy_new
  test rax, rax
  jz .free
  mov r14, rax
  mov dword [r14 + cj_t.kind], CJ_OUT
  mov rax, [d_owner]
  mov [r14 + cj_t.hwnd], rax
  lea rcx, [cur]
  lea rdx, [r14 + cj_t.dir]
.dir:
  mov al, [rcx]
  mov [rdx], al
  inc rcx
  inc rdx
  test al, al
  jnz .dir
  mov rcx, rsi
  mov rdi, [r14 + cj_t.win]
.folder:
  mov ax, [rcx]
  mov [rdi], ax
  add rcx, 2
  add rdi, 2
  test ax, ax
  jnz .folder
  mov [r14 + cj_t.names], rdi
  LIST LB_GETCOUNT, 0
  mov r12d, eax                                   ; (rdi = where the next name goes, r13d = how many
  xor r8d, r8d                                    ; there are still)
  mov [rsp + 40], r8d
.line:
  mov r8d, [rsp + 40]
  cmp r8d, r12d
  jae .named
  mov rcx, rbx
  mov edx, D_LIST
  mov r9d, r8d
  mov r8d, LB_GETSEL
  mov qword [rsp + 32], 0
  call SendDlgItemMessageW
  test eax, eax
  jle .next
  mov ecx, [rsp + 40]
  call item
  cmp dword [wname], 0x002e002e                   ; "../" isn't one of them
  jne .take
  cmp dword [wname + 4], '/'
  je .next
.take:
  dec r13d
  js .named                                       ; (more than were counted: no)
  lea rcx, [wname]
  mov rdx, rdi
  mov r8d, NAME_ROOM
  call narrow
  mov rdi, rdx
  cmp byte [rdi - 2], '/'                         ; a folder, by its name
  jne .next
  dec rdi
  mov byte [rdi - 1], 0
.next:
  inc dword [rsp + 40]
  jmp .line
.named:
  cmp rdi, [r14 + cj_t.names]
  je .none
  mov rcx, r14
  call copy_queue
  mov edi, 1
  jmp .free2
.none:
  mov rcx, r14
  call os_vfree
.free:
  xor edi, edi
.free2:
  mov rcx, rsi
  call os_vfree
  mov eax, edi
.out:
  BACK 56, rbx, rsi, rdi, r12, r13, r14

; ── the set-up ──────────────────────────────────────────────────────────────────────────────────

; setup(rcx = the window): the script that sets a disk up for copying, as a CD in the drive, once the
; person has been told what to do with it
setup:
  push rbx
  push rsi
  push rdi
  sub rsp, 32
  mov rbx, rcx
  lea rdx, [w_setup]
  mov r8d, MB_OKCANCEL | MB_ICONINFO
  call dlg_tell
  cmp eax, IDOK
  jne .out
  mov ecx, 260
  lea rdx, [wtmp]
  call GetTempPathW
  lea rdi, [wtmp]
  mov ecx, eax
  lea rdi, [rdi + rcx*2]
  lea rcx, [w_temp]
  call .add
  mov rsi, rdi                                    ; (the folder's end)
  lea rcx, [wtmp]
  xor edx, edx
  call CreateDirectoryW                           ; (it may be there)
  lea rcx, [w_f1]
  lea rdx, [setup_sh]
  mov r8d, setup_sh_n
  call .file
  jz .notemp
  lea rcx, [w_f2]
  lea rdx, [setup_rc]
  mov r8d, setup_rc_n
  call .file
  jz .notemp
  mov word [rsi], 0
  mov rcx, rbx
  lea rdx, [wtmp]
  call media_setup
  mov edi, eax
  ; the CD is an image of its own: the folder goes again
  mov eax, edi
  mov [rsp + 64], eax                             ; (the caller's shadow space)
  mov rdi, rsi
  lea rcx, [w_f1]
  call .add
  lea rcx, [wtmp]
  call DeleteFileW
  mov rdi, rsi
  lea rcx, [w_f2]
  call .add
  lea rcx, [wtmp]
  call DeleteFileW
  mov word [rsi], 0
  lea rcx, [wtmp]
  call RemoveDirectoryW
  lea rdx, [w_nodrive]
  lea rax, [w_nodrive2]
  cmp qword [g_home], 0                           ; (B2R's interface runs the machine)
  cmovne rdx, rax
  cmp dword [rsp + 64], 0
  js .tell
.out:
  BACK 32, rbx, rsi, rdi
.notemp:
  lea rdx, [w_notemp]
.tell:
  mov rcx, rbx
  mov r8d, MB_ICONERROR
  call dlg_tell
  jmp .out

.add:                                             ; rcx = UTF-16, to rdi; rdi = its 0 there
  mov ax, [rcx]
  mov [rdi], ax
  add rcx, 2
  add rdi, 2
  test ax, ax
  jnz .add
  sub rdi, 2
  ret

.file:                                            ; rcx = a name, rdx = its bytes, r8d = how many: a
  push r12                                        ; file in the folder.  Zero: not so
  push r13
  sub rsp, 72
  mov r12, rdx
  mov r13d, r8d
  mov rdi, rsi
  call .add
  lea rcx, [wtmp]
  mov edx, 0x40000000                             ; GENERIC_WRITE
  xor r8d, r8d
  xor r9d, r9d
  mov qword [rsp + 32], 2                         ; CREATE_ALWAYS
  mov qword [rsp + 40], 0x80                      ; FILE_ATTRIBUTE_NORMAL
  mov [rsp + 48], r9
  call CreateFileW
  xor edi, edi
  cmp rax, -1
  je .written
  mov [rsp + 56], rax
  mov rcx, rax
  mov rdx, r12
  mov r8d, r13d
  lea r9, [rsp + 64]
  mov qword [rsp + 32], 0
  call WriteFile
  mov edi, eax
  mov rcx, [rsp + 56]
  call CloseHandle
.written:
  test edi, edi
  lea rsp, [rsp + 72]
  pop r13
  pop r12
  ret
