;
; sharetest.asm - the shared folders (host/share.asm) and their file server (host/nfs.asm) without the
; emulator, as a DLL: what they need of the other modules, for test/sharetest.py, which plays IRIX's
; client (build.ps1 -Test)
;
;  A question is put into a ud_t of the test's own and nfs_call answers it there, so there is no link
;  and no thread.  What goes to the log is in g_text.
;
%include "link.inc"
%include "share.inc"

default rel
bits 64

global link_udp, link_answer, log_str, log_dec, log_nl, log_wide, drop_new, drop_add, drop_used
global drop_taken
global g_text, g_text_n, g_places, g_volume, g_real, GetVolumeInformationByHandleW
global g_other, g_set, SetFileInformationByHandle

extern stage_new, stage_add, stage_seen           ; (host/share.asm)
extern SetLastError

section .data
align 8
g_text_n:     dq 0
g_places:     dd ud_t.len, ud_t.data, ud_t.alen, ud_t.adata, ud_t_size, UD_ROOM
              dd sh_t.node, sh_t.name, sh_t.bytes, sh_t_size, SHARES, IF_PATH

section .bss
align 8
g_real:       resq 1                              ; Windows' own GetVolumeInformationByHandleW
g_volume:     resd 1                              ; the number of the drive instead; -1: it has none
g_set:        resq 1                              ; Windows' own SetFileInformationByHandle
g_other:      resd 1                              ; 1: the drive has a file system that isn't NTFS
g_text:       resb 65536

section .text

; what the server's thread would ask; nobody starts it here
link_udp:
  xor eax, eax
link_answer:
  ret

; Windows' function of that name, or the drive's number that the test wants: all its folders are on one
GetVolumeInformationByHandleW:
  mov eax, [g_volume]
  test eax, eax
  jz .real
  inc eax
  jz .ret
  dec eax
  mov [r9], eax
  mov eax, 1
.ret:
  ret
.real:
  jmp [g_real]

; Windows' function of that name.  Another file system than NTFS (a USB stick's exFAT, a network's)
; doesn't know the newer ways to remove a file (21) and to rename one (22)
SetFileInformationByHandle:
  cmp dword [g_other], 0
  je .real
  lea eax, [rdx - 21]
  cmp eax, 1
  ja .real
  sub rsp, 40
  mov ecx, 87                                     ; ERROR_INVALID_PARAMETER
  call SetLastError
  add rsp, 40
  xor eax, eax
  ret
.real:
  jmp [g_set]

; eax = drop_new(rcx = room for IF_ROOM bytes), eax = drop_add(ecx = a drop's number, rdx = a path, r8 =
; the same room): stage_new and stage_add, and the name that they give, with its 0, in there
drop_new:
  push rsi
  push rdi
  sub rsp, 40
  mov rdi, rcx
  call stage_new
  mov rsi, rdx
  test eax, eax
  jz name_out
name_copy:
  mov ecx, IF_ROOM
  rep movsb
name_out:
  add rsp, 40
  pop rdi
  pop rsi
  ret
drop_add:
  push rsi
  push rdi
  sub rsp, 40
  mov rdi, r8
  call stage_add
  lea rsi, [rdx + sh_t.name]
  test eax, eax
  jz name_copy
  jmp name_out

; eax = drop_used(ecx = a drop's number), drop_taken(ecx = the same): the other things that stage_seen says
drop_used:
  sub rsp, 40
  call stage_seen
  mov eax, edx
  add rsp, 40
  ret
drop_taken:
  sub rsp, 40
  call stage_seen
  mov eax, r8d
  add rsp, 40
  ret

; log_str(rcx = text), log_nl(), log_wide(rcx = UTF-16): to the end of g_text.  (log_dec: a "#", so
; that the test needn't count)
log_str:
  mov r8, [g_text_n]
  lea r9, [g_text]
.char:
  mov al, [rcx]
  test al, al
  jz .out
  cmp r8, 65535
  jae .out
  mov [r9 + r8], al
  inc r8
  inc rcx
  jmp .char
.out:
  mov [g_text_n], r8
  ret

log_wide:
  mov r8, [g_text_n]
  lea r9, [g_text]
.char:
  mov ax, [rcx]
  test ax, ax
  jz log_str.out
  cmp r8, 65535
  jae log_str.out
  cmp ax, 0x80
  jb .put
  mov al, '?'
.put:
  mov [r9 + r8], al
  inc r8
  add rcx, 2
  jmp .char

log_dec:
  lea rcx, [s_number]
  jmp log_str
log_nl:
  lea rcx, [s_nl]
  jmp log_str

section .rdata
s_number:     db "#", 0
s_nl:         db 10, 0
