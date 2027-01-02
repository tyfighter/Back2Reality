;
; dialog.asm - Windows' own dialogs and words, for what in B2R talks to a person: a message over
; the window, Windows' words for an error, the file dialog, a path in a menu (host/media.asm,
; host/copy.asm, host/copyui.asm, host/shareui.asm)
;
; ════════════════════════════════════════════════════════════════════════════════════════════════
;  Each of them waits for the person, and runs a message loop while it does: so never on the
;  window's own thread (gfx/screen.asm), where the display would wait too.
;
;  A machine that B2R's interface runs has no message boxes: the interface shows what there is to say
;  or to ask, in its own look (host/page.asm page_ask).
;
;  COM comes from ole32.dll, which is loaded when it is first needed: most runs never do.
; ════════════════════════════════════════════════════════════════════════════════════════════════
;

%include "dialog.inc"
%include "osutil.inc"
%include "cold.inc"                               ; (sys/: shorter instructions)
%include "wtext.inc"                              ; (sys/: WSTR)
%include "ptrs.inc"                               ; (sys/: ADDRS, NUMS)

default rel
bits 64

global dlg_tell, dlg_error, dlg_pick, dlg_short, dlg_gone, ole_start, ole_fn, g_ole_create

extern os_reserve, os_grow, os_vfree              ; (sys/osutil.asm)
extern page_ask                                   ; (host/page.asm)
extern LoadLibraryExA, GetProcAddress, FormatMessageW, MessageBoxW, wsprintfW

; IFileOpenDialog's, IShellItemArray's and IShellItem's methods, by their places in the vtables
; (ShObjIdl_core.h)
COM_RELEASE   equ 2 * 8
DLG_SHOW      equ 3 * 8
DLG_SETTYPES  equ 4 * 8
DLG_SETOPT    equ 9 * 8
DLG_GETOPT    equ 10 * 8
DLG_SETTITLE  equ 17 * 8
DLG_RESULTS   equ 27 * 8
ITEMS_COUNT   equ 7 * 8
ITEMS_AT      equ 8 * 8
ITEM_NAME     equ 5 * 8                           ; GetDisplayName
SIGDN_PATH    equ 0x80058000                      ; SIGDN_FILESYSPATH
FOS_FOLDERS   equ 0x20                            ; FOS_PICKFOLDERS
FOS_SEVERAL   equ 0x200                           ; FOS_ALLOWMULTISELECT
FOS_FILES     equ 0x40 | 0x800 | 0x1000           ; FORCEFILESYSTEM, PATHMUSTEXIST, FILEMUSTEXIST

section .rdata
align 8, db 0
clsid_dlg:    dd 0xdc1c5a9c                       ; CLSID_FileOpenDialog
              dw 0xe88a, 0x4dde
              db 0xa5, 0xa1, 0x60, 0xf8, 0x2a, 0x20, 0xae, 0xf7
iid_dlg:      dd 0xd57c7288                       ; IID_IFileOpenDialog
              dw 0xd4ad, 0x4768
              db 0xbe, 0x02, 0x9d, 0x96, 0x95, 0x32, 0xd9, 0x60
filters:      ADDRS w_fimage, w_fimage2, w_fall, w_fall2
s_ole32:      db "ole32.dll", 0
s_coinit:     db "CoInitializeEx", 0
s_cocreate:   db "CoCreateInstance", 0
s_cofree:     db "CoTaskMemFree", 0
WSTR w_title,   "Back2Reality"
WSTR w_fimage,  "CD images"
WSTR w_fimage2, "*.iso;*.img;*.efs;*.cdr;*.raw"
WSTR w_fall,    "All files"
WSTR w_fall2,   "*.*"
WSTR w_nodlg,   "Windows' file dialog doesn't open."
WSTR w_gone,    "The graphics driver was reset or replaced, or has no memory left. The picture stands ", \
                "still from here on, but the machine is still running. To see it again, switch it off and on."
WSTR w_error,   "error %u"
WSTR w_empty,   "The file is empty."
WSTR w_dots,    "..."

section .bss
alignb 8
ole32:        resq 1                              ; ole32.dll (0: not loaded yet),
g_ole_create: resq 1                              ;   its CoCreateInstance
ole_free:     resq 1                              ;   and CoTaskMemFree

section .text

; rax = ole_fn(rcx = the name of one of ole32.dll's functions): it, or 0
ole_fn:
  push rbx
  sub rsp, 32
  mov rbx, rcx
  mov rcx, [ole32]
  test rcx, rcx
  jnz .loaded
  lea rcx, [s_ole32]
  xor edx, edx
  mov r8d, 0x800                                  ; LOAD_LIBRARY_SEARCH_SYSTEM32
  call LoadLibraryExA
  mov [ole32], rax
  mov rcx, rax
  test rax, rax
  jz .out
.loaded:
  mov rdx, rbx
  call GetProcAddress
.out:
  BACK 32, rbx

; eax = ole_start(): COM for this thread, and g_ole_create with it: 1; 0: there is none
ole_start:
  sub rsp, 40
  lea rcx, [s_cofree]
  call ole_fn
  mov [ole_free], rax
  lea rcx, [s_cocreate]
  call ole_fn
  mov [g_ole_create], rax
  lea rcx, [s_coinit]
  call ole_fn
  test rax, rax
  jz .out
  xor ecx, ecx
  mov edx, 2 | 4                                  ; COINIT_APARTMENTTHREADED, _DISABLE_OLE1DDE
  call rax                                        ; (again for the same thread: nothing happens)
  mov eax, 1
.out:
  add rsp, 40
  ret

; eax = dlg_tell(rcx = the window, rdx = text, r8d = MB_*): a message over the window, until it is
; answered
dlg_tell:
  push rbx
  push rsi
  push rdi
  sub rsp, 32
  mov rbx, rcx
  mov rsi, rdx
  mov edi, r8d
  mov rcx, rdx
  mov edx, r8d
  call page_ask
  test eax, eax
  jnz .out
  mov rcx, rbx
  mov rdx, rsi
  lea r8, [w_title]
  mov r9d, edi
  call MessageBoxW
.out:
  BACK 32, rbx, rsi, rdi

; DWORD dlg_gone(rcx = the window): the displays have ended, a thread of its own (gfx/vk.asm vk_gone)
dlg_gone:
  sub rsp, 40
  lea rdx, [w_gone]
  mov r8d, 0x30                                   ; MB_ICONWARNING
  call dlg_tell
  xor eax, eax
  add rsp, 40
  ret

; rax = dlg_error(ecx = an error of Windows', rdx = room for DLG_WORDS units): its words for it,
; there.  Of an empty file that is to be mapped it says that the volume has been altered
; (ERROR_FILE_INVALID): ours
dlg_error:
  push rbx
  push rsi
  sub rsp, 72
  mov ebx, ecx
  mov rsi, rdx
  lea rdx, [w_empty]
  cmp ecx, 1006
  je .ours
  mov ecx, 0x1200                                 ; FORMAT_MESSAGE_FROM_SYSTEM, _IGNORE_INSERTS
  xor edx, edx
  mov r8d, ebx
  xor r9d, r9d
  mov [rsp + 32], rsi
  mov qword [rsp + 40], DLG_WORDS - 2
  mov [rsp + 48], r9
  call FormatMessageW
  test eax, eax
  jz .number
.trim:                                            ; without the end of the line
  dec eax
  js .number
  cmp word [rsi + rax*2], ' '
  jbe .trim
  mov word [rsi + rax*2 + 2], 0
  jmp .out
.number:
  lea rdx, [w_error]
.ours:
  mov rcx, rsi
  mov r8d, ebx
  call wsprintfW
.out:
  mov rax, rsi
  BACK 72, rbx, rsi

; rax = dlg_short(rcx = a path or a name, UTF-16, rdx = room for DLG_LINE units): how a line of a menu
; shows it, there: its end if it is long, and an & twice, or it would underline what follows
dlg_short:
  push rsi
  push rdi
  mov rsi, rcx
  mov rdi, rdx
  mov rax, rcx
.len:
  add rax, 2
  cmp word [rax - 2], 0
  jne .len
  sub rax, rcx
  shr eax, 1
  sub eax, DLG_SHORT + 1                          ; (with its 0)
  jbe .ch
  lea rsi, [rsi + rax*2]
  mov rax, [w_dots]                               ; ("..." and the 0)
  mov [rdi], rax
  add rdi, 6
.ch:
  lodsw
  stosw
  cmp ax, '&'
  jne .ch2
  stosw
.ch2:
  test ax, ax
  jnz .ch
  mov rax, rdx
  pop rdi
  pop rsi
  ret

; rax = dlg_pick(rcx = the window, edx = DP_*, r8 = the title): Windows' file dialog over the window.
; What was chosen: the paths, UTF-16, each with its 0, and one 0 more, for os_vfree.  0: nothing
dlg_pick:
  push rbx
  push rsi
  push rdi
  push r12
  push r13
  sub rsp, 96                                     ; + 32: the fifth argument; + 40, + 48: results;
  mov r12, rcx                                    ; + 56: the title; + 64: an ar_t
  mov esi, edx
  mov [rsp + 56], r8
  xor edi, edi
  mov [rsp + 64 + ar_t.base], rdi
  call ole_start
  test eax, eax
  jz .nodialog
  lea rcx, [clsid_dlg]
  xor edx, edx
  mov r8d, 1                                      ; CLSCTX_INPROC_SERVER
  lea r9, [iid_dlg]
  lea rax, [rsp + 40]
  mov [rsp + 32], rax
  call [g_ole_create]
  test eax, eax
  js .nodialog
  mov rbx, [rsp + 40]                             ; the IFileOpenDialog
  mov rcx, rbx
  lea rdx, [rsp + 48]
  mov rax, [rbx]
  call [rax + DLG_GETOPT]
  mov edx, [rsp + 48]
  or edx, FOS_FILES
  cmp esi, DP_FOLDER
  jne .several
  or edx, FOS_FOLDERS
.several:
  cmp esi, DP_FILES
  jne .options
  or edx, FOS_SEVERAL
.options:
  mov rcx, rbx
  mov rax, [rbx]
  call [rax + DLG_SETOPT]
  mov rcx, rbx
  mov rdx, [rsp + 56]
  mov rax, [rbx]
  call [rax + DLG_SETTITLE]
  cmp esi, DP_IMAGE
  jne .show
  mov rcx, rbx
  mov edx, 2
  lea r8, [filters]
  mov rax, [rbx]
  call [rax + DLG_SETTYPES]
.show:
  mov rcx, rbx
  mov rdx, r12
  mov rax, [rbx]
  call [rax + DLG_SHOW]
  test eax, eax
  jnz .release                                    ; (cancelled)
  mov rcx, rbx
  lea rdx, [rsp + 40]
  mov rax, [rbx]
  call [rax + DLG_RESULTS]
  test eax, eax
  js .release
  mov rsi, [rsp + 40]                             ; its IShellItemArray
  lea rcx, [rsp + 64]
  mov edx, 256 << 20
  call os_reserve
  test rax, rax
  jz .items
  mov rcx, rsi
  lea rdx, [rsp + 48]
  mov rax, [rsi]
  call [rax + ITEMS_COUNT]
  mov r13d, [rsp + 48]
  xor edi, edi
.item:
  cmp edi, r13d
  jae .end
  mov rcx, rsi
  mov edx, edi
  lea r8, [rsp + 40]
  mov rax, [rsi]
  call [rax + ITEMS_AT]
  test eax, eax
  js .next
  mov rcx, [rsp + 40]
  mov edx, SIGDN_PATH
  lea r8, [rsp + 48]
  mov rax, [rcx]
  call [rax + ITEM_NAME]
  mov r12d, eax
  mov rcx, [rsp + 40]
  mov rax, [rcx]
  call [rax + COM_RELEASE]
  test r12d, r12d
  js .next
  mov r12, [rsp + 48]                             ; its path
  mov rdx, r12
.len:
  add rdx, 2
  cmp word [rdx - 2], 0
  jne .len
  sub rdx, r12
  mov [rsp + 40], rdx
  lea rcx, [rsp + 64]
  call os_grow
  test rax, rax
  jz .free
  mov rdx, r12
  mov rcx, [rsp + 40]
.copy:
  mov r8w, [rdx + rcx - 2]
  mov [rax + rcx - 2], r8w
  sub rcx, 2
  jnz .copy
.free:
  mov rcx, r12
  call [ole_free]
.next:
  inc edi
  jmp .item
.end:
  xor edi, edi
  cmp qword [rsp + 64 + ar_t.used], 0
  je .none
  lea rcx, [rsp + 64]                             ; (the 0 more)
  mov edx, 2
  call os_grow
  test rax, rax
  jz .none
  mov rdi, [rsp + 64 + ar_t.base]
  jmp .items
.none:
  mov rcx, [rsp + 64 + ar_t.base]
  call os_vfree
.items:
  mov rcx, rsi
  mov rax, [rsi]
  call [rax + COM_RELEASE]
.release:
  mov rcx, rbx
  mov rax, [rbx]
  call [rax + COM_RELEASE]
  jmp .out
.nodialog:
  mov rcx, r12
  lea rdx, [w_nodlg]
  mov r8d, 0x10                                   ; MB_ICONERROR
  call dlg_tell
.out:
  mov rax, rdi
  BACK 96, rbx, rsi, rdi, r12, r13
