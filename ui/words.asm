;
; words.asm - the interface's texts and files: UTF-16 texts, paths, files as a whole
;

%include "ui.inc"
%include "win.inc"
%include "machine.inc"
%include "osutil.inc"

global w_copy, w_len, w_same, w_begins, w_num, w_trim, w_file, w_find, path_join, path_whole, file_read, file_text, file_write
global file_there, file_bytes, file_takes

extern os_valloc, os_vfree

section .bss
bytes_tmp_ptr: array 256 << 10                    ; a text as UTF-8
section .text

; w_copy(rcx = where to, rdx = text, r8d = the room there, letters, its end's among them) -> rax = its end there
w_copy:
  mov rax, rcx
.letter:
  dec r8d
  jle .end
  movzx r9d, word [rdx]
  test r9d, r9d
  jz .end
  mov [rax], r9w
  add rax, 2
  add rdx, 2
  jmp .letter
.end:
  mov word [rax], 0
  ret

w_len:                                            ; rcx = text -> eax = its letters
  xor eax, eax
.letter:
  cmp word [rcx + rax * 2], 0
  je .out
  inc eax
  jmp .letter
.out:
  ret

; w_same(rcx, rdx = texts) -> ZF set: the same, but for capitals (A to Z)
w_same:
  movzx eax, word [rcx]
  movzx r8d, word [rdx]
  add rcx, 2
  add rdx, 2
  lea r9d, [rax - 'A']
  cmp r9d, 25
  ja .small1
  add eax, 32
.small1:
  lea r9d, [r8 - 'A']
  cmp r9d, 25
  ja .small2
  add r8d, 32
.small2:
  cmp eax, r8d
  jne .out
  test eax, eax
  jnz w_same
.out:
  ret

; w_begins(rcx = text, rdx = how it may begin) -> rax = the rest of it, or 0
w_begins:
  movzx eax, word [rdx]
  test eax, eax
  jz .yes
  cmp ax, [rcx]
  jne .no
  add rcx, 2
  add rdx, 2
  jmp w_begins
.yes:
  mov rax, rcx
  ret
.no:
  xor eax, eax
  ret

; w_find(rcx = text, dx = a letter) -> rax = where it is there last, or 0
w_find:
  xor eax, eax
.letter:
  movzx r8d, word [rcx]
  test r8d, r8d
  jz .out
  cmp r8w, dx
  cmove rax, rcx
  add rcx, 2
  jmp .letter
.out:
  ret

; w_num(rcx = text) -> eax = the number there, rcx = what follows it; CF set: there is none
w_num:
  xor eax, eax
  movzx edx, word [rcx]
  cmp edx, ' '
  jne .first
  add rcx, 2
  jmp w_num
.first:
  sub edx, '0'
  cmp edx, 9
  ja .none
.digit:
  imul eax, eax, 10
  add eax, edx
  add rcx, 2
  movzx edx, word [rcx]
  sub edx, '0'
  cmp edx, 9
  jbe .digit
  clc
  ret
.none:
  stc
  ret

; w_trim(rcx = text) -> rax = its first letter that isn't blank; the blanks at its end go
w_trim:
  movzx edx, word [rcx]
  cmp edx, ' '
  je .skip
  cmp edx, 9
  jne .begin
.skip:
  add rcx, 2
  jmp w_trim
.begin:
  mov rax, rcx
.end:
  cmp word [rcx], 0
  je .back
  add rcx, 2
  jmp .end
.back:
  cmp rcx, rax
  jbe .out
  sub rcx, 2
  movzx edx, word [rcx]
  cmp edx, ' '
  ja .out
  mov word [rcx], 0
  jmp .back
.out:
  ret

; w_file(rcx = path) -> rax = its last part
w_file:
  mov rax, rcx
.letter:
  movzx edx, word [rcx]
  add rcx, 2
  test edx, edx
  jz .out
  cmp edx, '\'
  cmove rax, rcx
  cmp edx, '/'
  cmove rax, rcx
  jmp .letter
.out:
  ret

; path_join(rcx = where to (PATHS), rdx = folder, r8 = what is in it) -> rax = its end
FN path_join, 32, rbx, rsi
  mov rbx, rcx
  mov rsi, r8
  mov r8d, PATHS - 2
  call w_copy
  cmp rax, rbx
  je .name
  cmp word [rax - 2], '\'
  je .name
  mov word [rax], '\'
  add rax, 2
.name:
  mov rcx, rax
  mov rdx, rsi
  mov r8, rax
  sub r8, rbx
  shr r8, 1
  neg r8d
  add r8d, PATHS
  call w_copy
FNEND

; path_whole(rcx = where to, rdx = folder, r8 = a path, from the folder on or whole): the whole path
FN path_whole, 32
  movzx eax, word [r8]
  cmp eax, '\'
  je .whole
  cmp eax, '/'
  je .whole
  cmp eax, 0
  je .whole
  cmp word [r8 + 2], ':'
  je .whole
  call path_join
  OUT
.whole:
  mov rdx, r8
  mov r8d, PATHS
  call w_copy
FNEND

; file_there(rcx = path) -> eax = 1: a file, 2: a folder, 0: there is nothing
FN file_there, 32
  call GetFileAttributesW
  cmp eax, -1
  je .no
  shr eax, 4                                      ; FILE_ATTRIBUTE_DIRECTORY
  and eax, 1
  inc eax
  OUT
.no:
  xor eax, eax
FNEND

; file_bytes(rcx = path) -> rax = how large it is, -1: it isn't there; rdx = when it was written (a FILETIME)
FN file_bytes, 32 + 48
  xor edx, edx
  lea r8, [rsp + 32]
  call GetFileAttributesExW
  test eax, eax
  jz .no
  mov eax, [rsp + 32 + 28]                        ; nFileSizeHigh
  shl rax, 32
  mov ecx, [rsp + 32 + 32]
  or rax, rcx
  mov rdx, [rsp + 32 + 20]                        ; ftLastWriteTime
  OUT
.no:
  mov rax, -1
  xor edx, edx
FNEND

; file_takes(rcx = path) -> rax = how much of this PC's disk it takes: a new machine's disk grows as IRIX fills it.  0: it
; isn't there
FN file_takes, 32 + 16
  mov dword [rsp + 32], 0
  lea rdx, [rsp + 32]                             ; the high half
  call GetCompressedFileSizeW
  mov ecx, eax
  xor eax, eax
  cmp ecx, -1                                     ; INVALID_FILE_SIZE
  je .out
  mov eax, [rsp + 32]
  shl rax, 32
  or rax, rcx
.out:
FNEND

; file_read(rcx = path) -> rax = all of it (os_vfree it), two zero bytes behind; edx = its size; or 0
FN file_read, 32 + 40, rbx, rsi, rdi
  mov edx, 0x80000000                             ; GENERIC_READ
  mov r8d, 7                                      ; (others may do with it what they like)
  xor r9d, r9d
  mov dword [rsp + 32], 3                         ; OPEN_EXISTING
  mov dword [rsp + 40], 0x80
  mov qword [rsp + 48], 0
  call CreateFileW
  xor esi, esi
  mov rbx, rax
  cmp rax, -1
  je .out
  mov rcx, rax
  lea rdx, [rsp + 56]
  call GetFileSizeEx
  mov rcx, [rsp + 56]
  cmp rcx, 1 << 30                                ; (none that we read is so large)
  ja .close
  mov edi, ecx
  add rcx, 8
  call os_valloc
  mov rsi, rax
  test rax, rax
  jz .close
  mov rcx, rbx
  mov rdx, rsi
  mov r8d, edi
  lea r9, [rsp + 56]
  mov qword [rsp + 32], 0
  call ReadFile
  mov edi, [rsp + 56]
.close:
  mov rcx, rbx
  call CloseHandle
.out:
  mov rax, rsi
  mov edx, edi
FNEND

; file_text(rcx = path) -> rax = a text file (UTF-8) as UTF-16 (os_vfree it), or 0
FN file_text, 32 + 16, rbx, rsi, rdi
  call file_read
  test rax, rax
  jz .out
  mov rbx, rax
  mov esi, edx
  mov rcx, rdx
  lea rcx, [rcx * 2 + 16]
  call os_valloc
  mov rdi, rax
  test rax, rax
  jz .free
  test esi, esi
  jz .free
  mov ecx, 65001
  xor edx, edx
  mov r8, rbx
  mov r9d, esi
  mov eax, [rbx]                                  ; (a mark at its beginning isn't text)
  and eax, 0xffffff
  cmp eax, 0xbfbbef
  jne .convert
  add r8, 3
  sub r9d, 3
.convert:
  mov [rsp + 32], rdi
  mov [rsp + 40], esi
  call MultiByteToWideChar
.free:
  mov rcx, rbx
  call os_vfree
  mov rax, rdi
.out:
FNEND

; file_write(rcx = path, rdx = a UTF-16 text) -> eax = 1: written as UTF-8.  First beside it, so that what was there
; is whole until the new one is
FN file_write, 32 + 48 + 2 * PATHS + 16, rbx, rsi, rdi
%define NEWNAME rsp + 88
  mov rbx, rcx
  mov ecx, 65001
  mov r8, rdx
  xor edx, edx
  mov r9d, -1
  mov rax, [bytes_tmp_ptr]
  mov [rsp + 32], rax
  mov dword [rsp + 40], 256 << 10
  mov qword [rsp + 48], 0
  mov qword [rsp + 56], 0
  call WideCharToMultiByte
  lea edi, [rax - 1]
  test eax, eax
  jz .no
  lea rcx, [NEWNAME]
  mov rdx, rbx
  mov r8d, PATHS - 5
  call w_copy
  mov dword [rax], '.' | 'n' << 16
  mov dword [rax + 4], 'e' | 'w' << 16
  mov word [rax + 8], 0
  lea rcx, [NEWNAME]
  mov edx, 0x40000000                             ; GENERIC_WRITE
  xor r8d, r8d
  xor r9d, r9d
  mov dword [rsp + 32], 2                         ; CREATE_ALWAYS
  mov dword [rsp + 40], 0x80
  mov qword [rsp + 48], 0
  call CreateFileW
  mov rsi, rax
  cmp rax, -1
  je .no
  mov rcx, rax
  mov rdx, [bytes_tmp_ptr]
  mov r8d, edi
  lea r9, [rsp + 64]
  mov qword [rsp + 32], 0
  mov dword [rsp + 64], 0
  call WriteFile
  mov rcx, rsi
  call CloseHandle
  cmp [rsp + 64], edi
  jne .no
  lea rcx, [NEWNAME]
  mov rdx, rbx
  mov r8d, 1 | 8                                  ; REPLACE_EXISTING, WRITE_THROUGH
  call MoveFileExW
  test eax, eax
  jz .no
  mov eax, 1
  OUT
.no:
  xor eax, eax
FNEND
