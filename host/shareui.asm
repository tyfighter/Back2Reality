;
; shareui.asm - which folders are shared with IRIX, as a person or another program says it: B2R's
; options --share and --share-ro, the window's menu "Shared folders", and tools/drive.py's share and
; unshare.  What a shared folder is in IRIX is host/share.asm's; docs/files.md "Shared folders" describes the whole
;
; ════════════════════════════════════════════════════════════════════════════════════════════════
;  The options are the main thread's, before there are others.  All the rest is the control thread's
;  (host/control.asm), so from then on it is the only one that shares a folder or stops that.
;
;  The menu has a line for each folder that is shared, which stops it.  What was shared there is not
;  when B2R starts again: a folder that is to be there every time belongs on its command line.
; ════════════════════════════════════════════════════════════════════════════════════════════════
;

%include "control.inc"
%include "dialog.inc"
%include "share.inc"
%include "mem.inc"
%include "cold.inc"                               ; (sys/: shorter instructions)
%include "wtext.inc"                              ; (sys/: WSTR)

default rel
bits 64

global share_opt, shareui_menu, shareui_shown, shareui_chosen, shareui_request

extern share_init, share_add, share_drop, g_shares_ptr, g_mounted ; (host/share.asm)
extern dlg_tell, dlg_error, dlg_pick, dlg_short   ; (host/dialog.asm)
extern log_wide                                   ; (host/media.asm)
extern log_str, log_nl, log_flush                 ; (sys/log.asm)
extern os_vfree                                   ; (sys/osutil.asm)
extern MultiByteToWideChar, GetLastError, ExitProcess, wsprintfW
extern CreatePopupMenu, AppendMenuW, DeleteMenu

; the menu's items: MENU_SHARE + these * 16
SI_RW         equ 0                               ; share a folder
SI_RO         equ 1                               ; ... that IRIX may only read
SI_STOP       equ 2                               ; + a place in g_shares: not any more
FIXED         equ 2                               ; the lines that are always there

; what came of another program's request (MC_SHARE, MC_UNSHARE)
SR_DONE       equ 1
SR_ERROR      equ 2                               ; Windows' error, above the low 16 bits
SR_FULL       equ 3                               ; SE_FULL, SE_TWICE and SE_NOMEM
SR_TWICE      equ 4
SR_NOMEM      equ 5
SR_NONE       equ 6                               ; no folder of that name is shared

REQUEST_MAX   equ 1 << 17                         ; a request's bytes, at most
OPT_ROOM      equ 4096                            ; a path on the command line, and its 0
LOG_MAX       equ 1024                            ; ... for log_wide

MF_POPUP      equ 0x0010
MF_BYPOSITION equ 0x0400
MF_SEPARATOR  equ 0x0800

section .rdata
WSTR w_menu,    "Shared folders"
WSTR w_mrw,     "Share a folder..."
WSTR w_mro,     "Share a folder, read only..."
WSTR w_mstop,   "Stop sharing %s  (/host/%s%s)"
WSTR w_mstopro, ", read only"
WSTR w_trw,     "A folder for IRIX to use"
WSTR w_tro,     "A folder for IRIX to read"
WSTR w_is,      "In IRIX this folder is /host/%s%s"
WSTR w_unset,   `\n\nIRIX hasn't asked for B2R's folders yet. It does that when it starts, once its disk has been set up for it: see Copy files, Set IRIX up for this...`
w_nothing:      dw 0
; (the folder, and why)
WSTR w_cant,    `This folder can't be shared:\n\n%.600s\n\n%s`
WSTR w_full,    "%u folders are shared already, and there can't be more. Stop sharing one of them first."
WSTR w_twice,   "It is shared already, as /host/%.200s"
WSTR w_nomem,   "There is no memory for it."

s_cant:       db "b2r: this folder can't be shared: ", 0
s_colon:      db ": ", 0

section .bss
alignb 8
menus:        resq WINS_MAX                       ; "Shared folders" in each window
nwins:        resd 1
wpath_ptr:    array OPT_ROOM * 2                  ; (share_opt's)
wname:        resw IF_ROOM                        ; (name_wide's)
werr:         resw DLG_WORDS                      ; (why's)
wline:        resw DLG_LINE                       ; (a menu's line: the folder,
wline2:       resw DLG_LINE                       ;   and its name in IRIX)
wmsg:         resw 1100                           ; a message, a line (wsprintfW writes 1024 at most)

section .text

; rax = name_wide(rcx = an sh_t): its name in IRIX, UTF-16, in wname
name_wide:
  push rbx
  sub rsp, 48
  mov rbx, rcx
  mov ecx, 65001                                  ; CP_UTF8, if it is that (MB_ERR_INVALID_CHARS)
  mov edx, 8
  call .as
  jnz .out
  mov ecx, 28591                                  ; or ISO 8859-1, which any bytes are
  xor edx, edx
  call .as
.out:
  lea rax, [wname]
  BACK 48, rbx
.as:
  sub rsp, 56
  lea r8, [rbx + sh_t.name]
  mov r9d, -1
  lea rax, [wname]
  mov [rsp + 32], rax
  mov qword [rsp + 40], IF_ROOM
  call MultiByteToWideChar
  add rsp, 56
  test eax, eax
  ret

; rax = why(ecx = share_add's answer, rdx = its sh_t): that in words, UTF-16
why:
  push rbx
  sub rsp, 32
  mov rbx, rdx
  lea rax, [w_nomem]
  cmp ecx, SE_NOMEM
  je .out
  cmp ecx, SE_FULL
  je .full
  cmp ecx, SE_TWICE
  je .twice
  lea rdx, [werr]
  call dlg_error
  jmp .out
.full:
  lea rdx, [w_full]
  mov r8d, SHARES
  jmp .words
.twice:
  mov rcx, rbx
  call name_wide
  lea rdx, [w_twice]
  mov r8, rax
.words:
  lea rcx, [werr]
  call wsprintfW
  lea rax, [werr]
.out:
  BACK 32, rbx

; share_opt(rcx = an option's folder, as the command line has it, edx = 1: IRIX may only read it): it
; is shared.  If it can't be, the run ends here, and the log says why
share_opt:
  push rbx
  push rsi
  sub rsp, 56
  mov ebx, edx
  mov r8, rcx
  xor ecx, ecx                                    ; CP_ACP
  xor edx, edx
  mov r9d, -1
  mov rsi, [wpath_ptr]
  mov [rsp + 32], rsi
  mov qword [rsp + 40], OPT_ROOM
  call MultiByteToWideChar
  test eax, eax
  jz .windows
  call share_init
  mov ecx, SE_NOMEM
  test eax, eax
  jz .cant
  mov rcx, rsi
  mov edx, ebx
  call share_add
  mov ecx, eax
  test eax, eax
  jnz .cant
  BACK 56, rbx, rsi
.windows:
  call GetLastError
  mov ecx, eax
.cant:
  call why
  mov rbx, rax
  lea rcx, [s_cant]
  call log_str
  mov word [rsi + (LOG_MAX - 1) * 2], 0
  mov rcx, rsi
  call log_wide
  lea rcx, [s_colon]
  call log_str
  mov rcx, rbx
  call log_wide
  call log_nl
  call log_flush
  mov ecx, 2
  call ExitProcess

; ── the menu ────────────────────────────────────────────────────────────────────────────────────

; shareui_menu(rcx = the menu of a window just made, edx = its number): ours in it (the window's thread)
shareui_menu:
  push rbx
  push rsi
  push rdi
  sub rsp, 32
  mov rsi, rcx
  mov edi, edx
  call CreatePopupMenu
  mov rbx, rax
  lea rcx, [menus]
  mov [rcx + rdi*8], rax
  mov rcx, rax
  xor edx, edx
  mov r8d, MENU_SHARE + SI_RW * 16
  lea r9, [w_mrw]
  call AppendMenuW
  mov rcx, rbx
  xor edx, edx
  mov r8d, MENU_SHARE + SI_RO * 16
  lea r9, [w_mro]
  call AppendMenuW
  mov rcx, rsi
  mov edx, MF_POPUP
  mov r8, rbx
  lea r9, [w_menu]
  call AppendMenuW
  inc edi
  cmp edi, [nwins]
  jbe .out
  mov [nwins], edi
.out:
  BACK 32, rbx, rsi, rdi

; shareui_shown(): the windows' menus have a line for each folder that is shared now (the control
; thread)
shareui_shown:
  push rbx
  push rsi
  push rdi
  push r12
  push r13
  sub rsp, 48
  xor edi, edi
.window:
  cmp edi, [nwins]
  jae .out
  lea rax, [menus]
  mov rsi, [rax + rdi*8]
.clear:
  mov rcx, rsi
  mov edx, FIXED
  mov r8d, MF_BYPOSITION
  call DeleteMenu
  test eax, eax
  jnz .clear
  xor r13d, r13d                                  ; 1: the line above them is there
  mov r12d, MENU_SHARE + SI_STOP * 16
  mov rbx, [g_shares_ptr]
.share:
  cmp dword [rbx + sh_t.node], 0
  je .next
  test r13d, r13d
  jnz .line
  inc r13d
  mov rcx, rsi
  mov edx, MF_SEPARATOR
  xor r8d, r8d
  xor r9d, r9d
  call AppendMenuW
.line:
  mov rcx, rbx
  call name_wide
  mov rcx, rax
  lea rdx, [wline2]
  call dlg_short
  mov rcx, [rbx + sh_t.shown]
  lea rdx, [wline]
  call dlg_short
  lea rcx, [wmsg]
  lea rdx, [w_mstop]
  mov r8, rax
  lea r9, [wline2]
  lea rax, [w_nothing]
  cmp dword [rbx + sh_t.ro], 0
  je .rw
  lea rax, [w_mstopro]
.rw:
  mov [rsp + 32], rax
  call wsprintfW
  mov rcx, rsi
  xor edx, edx
  mov r8d, r12d
  lea r9, [wmsg]
  call AppendMenuW
.next:
  add rbx, sh_t_size
  add r12d, 16
  cmp r12d, MENU_SHARE + (SI_STOP + SHARES) * 16
  jb .share
  inc edi
  jmp .window
.out:
  BACK 48, rbx, rsi, rdi, r12, r13

; shareui_chosen(ecx = an item of the menu, rdx = the window): done, and the person is told what they
; can't see: the folder's name in IRIX, or why it isn't shared
shareui_chosen:
  push rbx
  push rsi
  push rdi
  push r12
  sub rsp, 40
  mov rbx, rdx
  mov esi, ecx
  sub esi, MENU_SHARE
  shr esi, 4
  cmp esi, SI_STOP
  jae .stop
  mov rcx, rdx
  mov edx, DP_FOLDER
  lea r8, [w_trw]
  lea rax, [w_tro]
  cmp esi, SI_RO
  cmove r8, rax
  call dlg_pick
  mov rdi, rax
  test rax, rax
  jz .out
  mov rcx, rax
  mov edx, esi                                    ; (SI_RO is 1)
  call share_add
  mov r12, rdx
  test eax, eax
  jnz .cant
  call shareui_shown
  mov rcx, r12
  call name_wide
  lea rcx, [wmsg]
  lea rdx, [w_is]
  mov r8, rax
  lea r9, [w_unset]
  lea rax, [w_nothing]
  cmp dword [g_mounted], 0
  cmovne r9, rax
  call wsprintfW
  mov r8d, MB_ICONINFO
  jmp .tell
.cant:
  mov ecx, eax
  mov rdx, r12
  call why
  lea rcx, [wmsg]
  lea rdx, [w_cant]
  mov r8, rdi
  mov r9, rax
  call wsprintfW
  mov r8d, MB_ICONERROR
.tell:
  mov rcx, rbx
  lea rdx, [wmsg]
  call dlg_tell
  mov rcx, rdi
  call os_vfree
  jmp .out
.stop:
  lea ecx, [rsi - SI_STOP]
  cmp ecx, SHARES
  jae .out
  call share_drop
  call shareui_shown
.out:
  BACK 40, rbx, rsi, rdi, r12

; ── another program's requests ──────────────────────────────────────────────────────────────────

; rax = shareui_request(rcx = a COPYDATASTRUCT): strings, UTF-16, each with its 0.  MC_SHARE: "ro" or
; "", and the folder's path; MC_UNSHARE: the folder's name in IRIX.  SR_*; 0: it isn't a request
shareui_request:
  push rbx
  push rsi
  push rdi
  sub rsp, 32
  mov r8, [rcx]                                   ; dwData
  mov edi, [rcx + 8]                              ; cbData
  mov rsi, [rcx + 16]                             ; lpData
  xor eax, eax
  lea edx, [rdi - 4]                              ; (one letter, or two empty strings, at least)
  cmp edx, REQUEST_MAX - 4
  ja .out
  test edi, 1
  jnz .out
  add rdi, rsi                                    ; its end
  cmp word [rdi - 2], 0
  jne .out
  cmp r8, MC_UNSHARE
  je .unshare
  ja .out
  xor edx, edx
  cmp word [rsi], 'r'
  sete dl
.flag:
  lodsw
  test ax, ax
  jnz .flag
  xor eax, eax
  cmp rsi, rdi
  jae .out
  mov rcx, rsi
  call share_add
  mov ebx, eax
  test eax, eax
  jz .shown
  lea eax, [rbx + SR_FULL - SE_FULL]
  cmp ebx, SE_FULL
  jae .out
  mov eax, ebx
  shl eax, 16
  or eax, SR_ERROR
  jmp .out

.unshare:
  mov rdi, [g_shares_ptr]
  xor ebx, ebx
.share:
  cmp dword [rdi + sh_t.node], 0
  je .next
  mov rcx, rdi
  call name_wide
  xor ecx, ecx
.letter:
  movzx edx, word [rax + rcx*2]
  cmp dx, [rsi + rcx*2]
  jne .next
  inc ecx
  test edx, edx
  jnz .letter
  mov ecx, ebx
  call share_drop
.shown:
  call shareui_shown
  mov eax, SR_DONE
  jmp .out
.next:
  add rdi, sh_t_size
  inc ebx
  cmp ebx, SHARES
  jb .share
  mov eax, SR_NONE
.out:
  BACK 32, rbx, rsi, rdi
