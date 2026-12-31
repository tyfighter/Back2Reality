;
; osutil.asm - what the modules ask of Windows: memory, files, threads, a command line's words
;
; ════════════════════════════════════════════════════════════════════════════════════════════════
;  One copy each of what the modules and the check tools ask for: zeroed memory for a while
;  (os_valloc) or that grows (os_reserve, os_grow), both a block of sys/mem.asm's range, a file read
;  whole (os_read_file) or mapped (os_map_file), a file created and written (os_create, os_write,
;  os_write_file), a thread (os_thread), and the words of a command line (os_token, os_dec).
;  build.ps1 links it into gfxview, getest and every emulator.  Each is a Win64 function that
;  aligns its own calls; the successes are nonzero, as Windows' are.
; ════════════════════════════════════════════════════════════════════════════════════════════════
;

%include "osutil.inc"
%include "cold.inc"                               ; (sys/: shorter instructions)

default rel
bits 64

global os_valloc, os_vfree, os_reserve, os_grow, os_read_file, os_map_file
global os_create, os_create_seq, os_create_shared, os_write, os_write_file, os_thread
global os_token, os_dec

extern CreateFileA, GetFileSizeEx, ReadFile, WriteFile, CloseHandle
extern CreateFileMappingA, MapViewOfFile, CreateThread
extern mem_take, mem_give, mem_commit             ; (sys/mem.asm)

section .text

; ── memory ──────────────────────────────────────────────────────────────────────────────────────
; os_valloc(rcx = bytes) -> rax = zeroed read-write memory, or 0
os_valloc:
  mov rdx, rcx
  mov r8, [rsp]                                   ; (who asks)
  jmp mem_take

; os_vfree(rcx = memory from os_valloc or os_read_file, or an ar_t's .base)
os_vfree:
  jmp mem_give

; os_reserve(rcx = ar_t, rdx = bytes) -> rax = the addresses for that many, or 0; nothing given out
os_reserve:
  push rbx
  sub rsp, 32
  mov rbx, rcx
  mov [rbx + ar_t.max], rdx
  mov rcx, rdx
  xor edx, edx
  mov [rbx + ar_t.used], rdx
  mov [rbx + ar_t.ok], rdx
  mov r8, [rsp + 40]                              ; (who asks)
  call mem_take
  mov [rbx + ar_t.base], rax
  BACK 32, rbx

; os_grow(rcx = ar_t, rdx = bytes) -> rax = the next bytes of it (zeros, the first time they are given
; out), or 0: it is full, or there is no memory
os_grow:
  push rbx
  push rsi
  push rdi
  sub rsp, 32
  mov rbx, rcx
  mov rsi, [rbx + ar_t.used]
  lea rdi, [rsi + rdx]
  cmp rdi, [rbx + ar_t.max]
  ja .full
  mov rcx, [rbx + ar_t.ok]
  cmp rdi, rcx
  jbe .have
  lea rdx, [rdi + 0xfffff]                        ; memory for whole MiBs
  and rdx, -0x100000
  cmp rdx, [rbx + ar_t.max]
  cmova rdx, [rbx + ar_t.max]
  sub rdx, rcx
  add rcx, [rbx + ar_t.base]
  mov [rsp + 56 + 8], rdx                         ; (the caller's shadow space)
  call mem_commit
  test rax, rax
  jz .full
  mov rdx, [rsp + 56 + 8]
  add [rbx + ar_t.ok], rdx
.have:
  mov [rbx + ar_t.used], rdi
  mov rax, [rbx + ar_t.base]
  add rax, rsi
.out:
  BACK 32, rbx, rsi, rdi
.full:
  xor eax, eax
  jmp .out

; ── files ───────────────────────────────────────────────────────────────────────────────────────
; os_read_file(rcx = path) -> rax = its bytes (os_valloc's, at least 4 KiB of zeros after them: an
; empty file's are 4 KiB of zeros), rdx = how many; rax = 0: no such file (or it can't be opened);
; rax = -1: it opened but couldn't be read whole, or is over 1 GiB
os_read_file:
  push rbx
  push rsi
  push rdi
  sub rsp, 64
  mov edx, 0x80000000                             ; GENERIC_READ
  mov r8d, 1                                      ; FILE_SHARE_READ
  xor r9d, r9d
  mov qword [rsp + 32], 3                         ; OPEN_EXISTING
  mov qword [rsp + 40], 0x80                      ; FILE_ATTRIBUTE_NORMAL
  mov qword [rsp + 48], 0
  call CreateFileA
  cmp rax, -1
  je .missing
  mov rbx, rax
  mov rcx, rbx
  lea rdx, [rsp + 56]
  call GetFileSizeEx
  test eax, eax
  jz .bad_close
  mov rdi, [rsp + 56]
  cmp rdi, 1 << 30
  ja .bad_close
  lea rcx, [rdi + 4096]
  call os_valloc
  test rax, rax
  jz .bad_close
  mov rsi, rax
  mov rcx, rbx
  mov rdx, rsi
  mov r8d, edi
  lea r9, [rsp + 56]
  mov qword [rsp + 32], 0
  call ReadFile
  test eax, eax
  jz .bad_free
  cmp [rsp + 56], edi
  jne .bad_free
  mov rcx, rbx
  call CloseHandle
  mov rax, rsi
  mov rdx, rdi
  jmp .out
.bad_free:
  mov rcx, rsi
  call os_vfree
.bad_close:
  mov rcx, rbx
  call CloseHandle
  mov rax, -1
  xor edx, edx
  jmp .out
.missing:
  xor eax, eax
  xor edx, edx
.out:
  BACK 64, rbx, rsi, rdi

; os_map_file(rcx = path) -> rax = the file mapped read-only, rdx = its size; rax = 0 when it can't
; be (an empty file can't be mapped either).  Mapped, not read: a trace or a long session's stream
; can be over 4 GB and over the memory (ReadFile's length is 32 bits), and a view costs no commit.
; The handles are closed: the view keeps the mapping, and the mapping the file (UnmapViewOfFile
; gives them back).
FOR_TOOLS os_map_file
os_map_file:
  push rbx
  push rsi
  push rdi
  sub rsp, 64
  mov edx, 0x80000000                             ; GENERIC_READ
  mov r8d, 1                                      ; FILE_SHARE_READ
  xor r9d, r9d
  mov qword [rsp + 32], 3                         ; OPEN_EXISTING
  mov qword [rsp + 40], 0x08000080                ; FILE_FLAG_SEQUENTIAL_SCAN: it is read in order
  mov qword [rsp + 48], 0
  call CreateFileA
  cmp rax, -1
  je .fail
  mov rbx, rax
  mov rcx, rax
  lea rdx, [rsp + 56]
  call GetFileSizeEx
  mov rdi, [rsp + 56]                             ; rdi = the size
  mov rcx, rbx
  xor edx, edx
  mov r8d, 2                                      ; PAGE_READONLY
  xor r9d, r9d
  mov qword [rsp + 32], 0
  mov qword [rsp + 40], 0
  call CreateFileMappingA
  mov rsi, rax
  mov rcx, rbx
  call CloseHandle
  test rsi, rsi
  jz .fail
  mov rcx, rsi
  mov edx, 4                                      ; FILE_MAP_READ
  xor r8d, r8d
  xor r9d, r9d
  mov qword [rsp + 32], 0
  call MapViewOfFile
  mov rbx, rax
  mov rcx, rsi
  call CloseHandle
  mov rax, rbx
  mov rdx, rdi
  test rax, rax
  jnz .out
.fail:
  xor eax, eax
  xor edx, edx
.out:
  BACK 64, rbx, rsi, rdi
__SECT__

; os_create(rcx = path) -> rax = a new file's handle, for writing (CREATE_ALWAYS: any file of that
; name goes), or -1.  os_create_seq: the same, to be written in order (FILE_FLAG_SEQUENTIAL_SCAN:
; the streams and records); os_create_shared: readable by others while it is written
; (FILE_SHARE_READ: a capture)
FOR_TOOLS os_create_seq
os_create_seq:
  xor r8d, r8d
  mov eax, 0x08000080                             ; FILE_FLAG_SEQUENTIAL_SCAN | ATTRIBUTE_NORMAL
  jmp create
__SECT__
os_create_shared:
  mov r8d, 1                                      ; FILE_SHARE_READ
  mov eax, 0x80
  jmp create
os_create:
  xor r8d, r8d                                    ; (not shared)
  mov eax, 0x80                                   ; FILE_ATTRIBUTE_NORMAL
create:
  sub rsp, 56
  mov [rsp + 40], rax
  mov edx, 0x40000000                             ; GENERIC_WRITE
  xor r9d, r9d
  mov qword [rsp + 32], 2                         ; CREATE_ALWAYS
  mov qword [rsp + 48], 0
  call CreateFileA
  add rsp, 56
  ret

; os_write(rcx = handle, rdx = bytes, r8 = how many) -> eax = 1 when they were all written, else 0:
; in pieces of at most 1 GiB (WriteFile's length is 32 bits)
os_write:
  push rbx
  push rsi
  push rdi
  sub rsp, 64
  mov rbx, rcx
  mov rsi, rdx
  mov rdi, r8
.piece:
  test rdi, rdi
  jz .done
  mov r8, rdi
  mov eax, 1 << 30
  cmp r8, rax
  cmova r8, rax
  mov [rsp + 48], r8                              ; (this piece's bytes)
  mov rcx, rbx
  mov rdx, rsi
  lea r9, [rsp + 40]                              ; (how many were written)
  mov dword [r9], 0
  mov qword [rsp + 32], 0                         ; (no OVERLAPPED)
  call WriteFile
  test eax, eax
  jz .short
  mov eax, [rsp + 40]
  cmp rax, [rsp + 48]
  jne .short
  add rsi, rax
  sub rdi, rax
  jmp .piece
.done:
  mov eax, 1
  jmp .out
.short:
  xor eax, eax
.out:
  BACK 64, rbx, rsi, rdi

; os_write_file(rcx = path, rdx = bytes, r8 = how many) -> eax = 1 written, 0 not (the file couldn't
; be created, or the write failed or came short): os_create, os_write, closed
os_write_file:
  push rbx
  push rsi
  push rdi
  sub rsp, 32
  mov rsi, rdx
  mov rdi, r8
  call os_create
  cmp rax, -1
  je .fail
  mov rbx, rax
  mov rcx, rax
  mov rdx, rsi
  mov r8, rdi
  call os_write
  mov esi, eax
  mov rcx, rbx
  call CloseHandle
  mov eax, esi
  jmp .out
.fail:
  xor eax, eax
.out:
  BACK 32, rbx, rsi, rdi

; ── threads ─────────────────────────────────────────────────────────────────────────────────────
; os_thread(rcx = its start, rdx = the start's argument, r8 = its stack's reservation, 0: the
; executable's default) -> rax = the thread's handle, or 0.  It starts at once.
os_thread:
  sub rsp, 56
  mov rax, rcx
  mov r9, rdx                                     ; lpParameter
  mov rdx, r8                                     ; dwStackSize
  mov r8, rax                                     ; lpStartAddress
  xor ecx, ecx                                    ; (no security attributes)
  xor eax, eax                                    ; a size is a reservation, not a commit
  test rdx, rdx                                   ; (STACK_SIZE_PARAM_IS_A_RESERVATION)
  mov r10d, 0x10000
  cmovnz eax, r10d
  mov [rsp + 32], rax                             ; dwCreationFlags
  mov qword [rsp + 40], 0                         ; (no thread id)
  call CreateThread
  add rsp, 56
  ret

; ── a command line's words ──────────────────────────────────────────────────────────────────────
; os_token(rbx = the cursor) -> rax = the next word, NUL-terminated in place (a "quoted" one
; without its quotes), 0 at the end; rbx advanced past it.  Clobbers ecx.
FOR_TOOLS os_token
os_token:
.skip:
  movzx eax, byte [rbx]
  test eax, eax
  jz .none
  cmp eax, ' '
  jne .start
  inc rbx
  jmp .skip
.start:
  mov rax, rbx
  cmp byte [rbx], '"'
  jne .plain
  inc rbx
  mov rax, rbx
.q:
  movzx ecx, byte [rbx]
  test ecx, ecx
  jz .ret
  cmp ecx, '"'
  je .term
  inc rbx
  jmp .q
.plain:
  movzx ecx, byte [rbx]
  test ecx, ecx
  jz .ret
  cmp ecx, ' '
  je .term
  inc rbx
  jmp .plain
.term:
  mov byte [rbx], 0
  inc rbx
.ret:
  ret
.none:
  xor eax, eax
  ret
__SECT__

; os_dec(rcx = a string) -> rax = the decimal number it starts with (0 for none), rdx = the first
; character past its digits.  Clobbers ecx.
FOR_TOOLS os_dec
os_dec:
  mov rdx, rcx
  xor eax, eax
.d:
  movzx ecx, byte [rdx]
  sub ecx, '0'
  cmp ecx, 9
  ja .ret
  imul rax, rax, 10
  add rax, rcx
  inc rdx
  jmp .d
.ret:
  ret
__SECT__
