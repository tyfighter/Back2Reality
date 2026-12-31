;
; iso9660.asm - a Windows folder as a CD: an ISO 9660 image with Rock Ridge (host/media.asm puts it
; in an emulated CD-ROM drive; docs/files.md "CDs")
;
; ════════════════════════════════════════════════════════════════════════════════════════════════
;  iso_build reads a folder and everything under it, once, and writes a CD image of it to a
;  temporary file, which it then maps read-only.  A snapshot, as a CD is: what changes in the
;  folder later doesn't show until the folder is put in again.  The file goes when its handle is
;  closed (FILE_FLAG_DELETE_ON_CLOSE), so also when the process ends in any way.
;
;  The reader it is written for is IRIX's mount_iso9660, an NFS server in user space.  What that
;  asks of an image (IRIX 6.5.5; the same fields in 5.3's
;  and 6.2's, seen in IDA):
;    - Rock Ridge counts only if the first field of the top folder's "." record is SP, and an ER
;      there names "RRIP_1991A".  It knows SUSP's CE, PD and ST, and Rock Ridge's PX, PN, SL, NM,
;      CL, PL, RE and TF.
;    - Its file handles and its seeks are byte offsets on the disc, in an int: nothing may be at
;      2 GiB or past it.
;    - To read one directory record it reads that block and the next (read_dir_entry, cd_read), so
;      the last directory needs a block after it: END_PAD.
;    - From 6.2 on it mounts through the disk driver, and writes itself a volume header with a
;      partition of 64 blocks (set_up_volume_header; 6.2's at 0x4050d0).  The driver refuses a
;      header that reaches past the disc's end (6.5.5's dk_chkptsize), and then
;      nothing is mounted: an image has MIN_BLOCKS at least.  (5.3's uses no volume header.)
;    - It says "end of the directory" one entry early when the last record ends where the directory
;      does (iso_readdir's eof): a directory here always ends in a few zeros.
;    - A name is at most 253 bytes (ext_parse_name).
;    - TF must give all three of creation, modification and access: it makes a missing one 1970
;      (iso_getattr).
;    - Every lookup reads its folder from the start, so a folder of thousands of files is slow in
;      IRIX, whatever wrote the disc.
;
;  The disc, in blocks of 2048 bytes:
;      0-15     the system area: zeros
;      16, 17   the primary volume descriptor, and the end of the descriptors
;      18-      the files, each from a block of its own, in the order they are found
;      then     the path tables (little-endian, big-endian), the directories (breadth first), the
;               names too long for a directory record (continuation areas), END_PAD blocks of zeros
;               (more on a disc of few blocks: MIN_BLOCKS)
;  With the files in front, one pass over the folder does it all: a file's bytes are copied as it
;  is found, and the directories are written when every place is known.
;
;  Names.  Rock Ridge's are the IRIX names of host/irixfile.asm, the Windows ones in ISO 8859-1; its
;  "~1" tells apart those of one folder that come out the same (clashes).  The ISO 9660 names under
;  them are only for a reader without Rock Ridge: capitals, digits and "_", 30 characters with the
;  extension, 31 for a folder, and one that repeats another has a number at its end.
;
;  Modes.  Owner and group 0; folders 0755; files 0644, or 0444 when Windows has them read-only,
;  and 0755 / 0555 when they look like programs (host/irixfile.asm).  The disc is read-only whatever
;  they say: they are what a copy made in IRIX starts with.
;
;  Dates.  The last write's, as host/irixfile.asm has it for a guest whose clock is in 1999, for all
;  three of TF's.
;
;  Left out, and counted (iso_t.nleft, with the first one's path and Windows' error): what can't be
;  opened or read, and links to folders (junctions, symbolic links), which can lead in circles.  A
;  link to a file is the file it leads to.
;
;  One build at a time: its state is in this module's memory.  It logs nothing (its thread may not:
;  sys/log.asm); the caller says what came of it.
; ════════════════════════════════════════════════════════════════════════════════════════════════
;

%include "x86.inc"
%include "iso9660.inc"
%include "irixfile.inc"
%include "osutil.inc"
%include "mem.inc"
%include "cold.inc"                               ; (sys/: shorter instructions)

default rel
bits 64

global iso_build, iso_free

extern GetLastError, CreateFileW, ReadFile, WriteFile, CloseHandle, SetFilePointerEx, SetEndOfFile
extern DeleteFileW
extern CreateFileMappingA, MapViewOfFile, UnmapViewOfFile
extern GetTempPathW, GetTempFileNameW, GetFileAttributesExW
extern FindFirstFileExW, FindNextFileW, FindClose
extern if_name, if_apart, if_date, if_exec, if_path ; (host/irixfile.asm)
extern os_grow, os_vfree                          ; (sys/osutil.asm)
extern mem_take                                   ; (sys/mem.asm)

BLK           equ 2048
FIRST_FILE    equ 18                              ; the first file's block
ISO_TOP       equ 0x7ff00000                      ; bytes: nothing past it (2 GiB less 1 MiB)
END_PAD       equ 16                              ; blocks of zeros at the end, or more: to have
MIN_BLOCKS    equ 64                              ; this many blocks in all
NM_IN         equ 120                             ; the longest name in its directory record: with the
                                                  ; longest ISO name, PX and TF that is 254 bytes
NM_PART       equ 248                             ; the longest part of a longer one, an NM field's
DEPTH_MAX     equ 4096                            ; folders inside one another
OUT_SIZE      equ 4 << 20                         ; the output buffer
NODES_MAX     equ 1 << 20                         ; files and folders
DIRS_MAX      equ 65535                           ; folders (a path table's numbers are 16 bits)

ATTR_READONLY equ 0x01                            ; Windows' file attributes
ATTR_DIR      equ 0x10
ATTR_REPARSE  equ 0x400
TAG_SURROGATE equ 0x20000000                      ; a reparse tag's: it leads elsewhere (a link)

; a file or a folder
struc nd_t
  .iso:     resb 32                               ; its ISO 9660 name without the version, then zeros
  .date:    resq 1                                ; its date, as a directory record's 7 bytes
  .name:    resd 1                                ; its IRIX name: the place in a_names
  .extent:  resd 1                                ; its first block (a folder's directory's)
  .size:    resd 1                                ; its bytes (a folder's directory's)
  .dir:     resd 1                                ; a folder's number (until it has one, its Windows
                                                  ;   name's place in a_wide)
  .hash:    resd 1                                ; CRC-32C of its IRIX name
  .nlen:    resb 1                                ; its IRIX name's bytes
  .ilen:    resb 1                                ; its ISO 9660 name's
  .flags:   resb 1                                ; ND_*
            resb 1
endstruc
%if nd_t_size != 64
  %error "nd_t: sort moves 64 bytes"
%endif
ND_DIR        equ 1                               ; a folder
ND_EXEC       equ 2                               ; looks like a program
ND_READONLY   equ 4                               ; read-only to Windows
ND_CHANGED    equ 8                               ; its IRIX name isn't quite the Windows one

; a folder, by its number (0: the top one)
struc dn_t
  .node:    resd 1                                ; its nd_t's number
  .parent:  resd 1                                ; the folder it is in (the top one's: itself)
  .first:   resd 1                                ; what is in it: nd_ts from this number on, by ISO
  .count:   resd 1                                ;   name, and how many
  .subs:    resd 1                                ; how many of them are folders
  .wide:    resd 1                                ; its Windows name: the place in a_wide
endstruc

section .rdata
align 8
ar_sizes:                                         ; a_nodes', a_dirs', a_names', a_wide's bytes
  dq NODES_MAX * nd_t_size
  dq ((DIRS_MAX + 1) * dn_t_size + 0xfffff) & ~0xfffff
  dq 256 << 20
  dq 64 << 20
AR_N          equ 4
AR_ALL        equ NODES_MAX * nd_t_size + (((DIRS_MAX + 1) * dn_t_size + 0xfffff) & ~0xfffff) + (320 << 20)
w_tmp:        dw "i","c","d",0                    ; (the temporary file's name starts with it)
s_er:         db "RRIP_1991A"                     ; ER: the extension's name and description
              db "THE ROCK RIDGE INTERCHANGE PROTOCOL PROVIDES SUPPORT FOR POSIX FILE SYSTEM SEMANTICS"
ER_ID         equ 10
ER_LEN        equ 8 + $ - s_er
s_app:        db "B2R"
s_app_end:

section .bss
alignb 64
mem:          resq 1                              ; the build's memory, one block: the output buffer
a_nodes:      resb ar_t_size                      ;   and the four ar_ts'
a_dirs:       resb ar_t_size
a_names:      resb ar_t_size
a_wide:       resb ar_t_size
out_buf:      resq 1                              ; the output buffer,
out_at:       resq 1                              ;   where in the file it goes (whole blocks),
out_n:        resq 1                              ;   and the bytes in it
file:         resq 1                              ; the temporary file (0: none)
job:          resq 1                              ; the caller's iso_t
path_root:    resq 1                              ; the folder's path, \\?\ in front of it,
path_show:    resq 1                              ;   the same as people write it,
path_base:    resq 1                              ;   and its end
path_end:     resq 1                              ; the end of the current folder's, a \ after it
nnodes:       resd 1
ndirs:        resd 1
f_extent:     resd 1                              ; file_in's answers: the file's first block,
f_size:       resd 1                              ;   its bytes,
f_exec:       resd 1                              ;   ND_EXEC or 0
clash_n:      resd 1                              ; the next number to tell names apart with
ce_at:        resd 1                              ; the continuation areas: the next one's place,
ce_base:      resd 1                              ;   and their first block
pt_size:      resd 1                              ; the path tables: bytes of one,
pt_l:         resd 1                              ;   the blocks they start at
pt_m:         resd 1
total:        resd 1                              ; the disc's blocks
end_pad:      resd 1                              ; its blocks of zeros at the end
alignb 16
wfd:          resb 592                            ; a WIN32_FIND_DATAW: its fields' places
WFD_ATTR      equ 0
WFD_WRITE     equ 20
WFD_SIZEHI    equ 28
WFD_SIZELO    equ 32
WFD_TAG       equ 36
WFD_NAME      equ 44
rec:          resb 256                            ; a directory record
block:        resb BLK                            ; a volume descriptor
chain_ptr:    array DEPTH_MAX * 4                 ; (dir_path's)
tmp:          resw 600                            ; the temporary file's folder, and its path
path_ptr:     array IF_PATH                       ; a file's or a folder's path (if_path's room)

section .text

; ── the build ───────────────────────────────────────────────────────────────────────────────────

; eax = iso_build(rcx = a folder's path (UTF-16), rdx = iso_t: .now and .years set): its CD image.
; 0: .base, .size and .file are it; else ISOE_*, and there is none
iso_build:
  push rbx
  push rbp
  push rsi
  push rdi
  push r12
  push r13
  push r14
  push r15
  sub rsp, 40
  mov [job], rdx
  xor eax, eax
  mov [rdx + iso_t.base], rax
  mov [rdx + iso_t.size], rax
  mov [rdx + iso_t.file], rax
  mov [rdx + iso_t.err], eax
  mov [rdx + iso_t.nfiles], eax
  mov [rdx + iso_t.ndirs], eax
  mov [rdx + iso_t.nleft], eax
  mov [rdx + iso_t.left], ax
  mov [file], rax
  mov [mem], rax
  mov [nnodes], eax
  mov [ndirs], eax
  mov [out_n], rax
  mov qword [out_at], FIRST_FILE * BLK
  call begin
  test eax, eax
  jnz .fail
  call walk
  test eax, eax
  jnz .fail
  call place
  test eax, eax
  jnz .fail
  call put_tables
  test eax, eax
  jnz .fail
  call put_dirs
  test eax, eax
  jnz .fail
  call put_long
  test eax, eax
  jnz .fail
  call finish
  test eax, eax
  jz .free
.fail:
  mov ebx, eax
  mov rcx, [file]
  test rcx, rcx
  jz .nofile
  call CloseHandle
.nofile:
  mov eax, ebx
.free:
  mov ebx, eax
  mov rcx, [mem]
  test rcx, rcx
  jz .out
  call os_vfree
.out:
  mov eax, ebx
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

; iso_free(rcx = .base, rdx = .file): the image is done with
iso_free:
  push rbx
  sub rsp, 32
  mov rbx, rdx
  call UnmapViewOfFile
  mov rcx, rbx
  call CloseHandle
  BACK 32, rbx

; eax = begin(rcx = the folder's path): the memory, the folder's full path and its date, the
; temporary file.  0, or ISOE_*
begin:
  push rbx
  push rsi
  push rdi
  sub rsp, 64
  mov rbx, rcx
  mov ecx, OUT_SIZE + AR_ALL
  mov edx, OUT_SIZE
  lea r8, [begin]
  call mem_take
  test rax, rax
  jz .many
  mov [mem], rax
  mov [out_buf], rax
  add rax, OUT_SIZE
  lea rdx, [a_nodes]
  lea r8, [ar_sizes]
  mov ecx, AR_N
.ar:
  mov r9, [r8]
  mov [rdx + ar_t.base], rax
  and qword [rdx + ar_t.used], 0
  and qword [rdx + ar_t.ok], 0
  mov [rdx + ar_t.max], r9
  add rax, r9
  add rdx, ar_t_size
  add r8, 8
  dec ecx
  jnz .ar

  mov rcx, rbx                                    ; the full path, so that it may be a long one
  mov rdx, [path_ptr]
  call if_path
  test rax, rax
  jz .open
  mov [path_root], rax
  mov [path_show], rdx
  mov [path_base], r8

  ; the folder itself: node 0, folder 0
  mov word [r8], '\'                              ; (C: alone would be the volume, not its folder)
  mov word [r8 + 2], 0
  mov rcx, rax
  xor edx, edx                                    ; GetFileExInfoStandard
  lea r8, [wfd]                                   ; (attributes and times, as WIN32_FIND_DATAW has)
  call GetFileAttributesExW
  test eax, eax
  jz .open
  test dword [wfd + WFD_ATTR], ATTR_DIR
  jz .open
  call new_node
  test rax, rax
  jz .many
  mov rbx, rax
  mov byte [rbx + nd_t.flags], ND_DIR
  call date_of
  mov [rbx + nd_t.date], rax
  lea rcx, [a_dirs]
  mov edx, dn_t_size
  call os_grow
  test rax, rax
  jz .many
  mov dword [ndirs], 1                            ; (all zeros: node 0, its own parent)

  ; the temporary file
  mov ecx, 280
  lea rdx, [tmp]
  call GetTempPathW
  test eax, eax
  jz .write
  cmp eax, 280
  jae .write
  lea rcx, [tmp]
  lea rdx, [w_tmp]
  xor r8d, r8d                                    ; (a name nobody has: it makes the file)
  lea r9, [tmp + 600]
  call GetTempFileNameW
  test eax, eax
  jz .write
  lea rcx, [tmp + 600]
  mov edx, 0xc0010000                             ; GENERIC_READ | GENERIC_WRITE | DELETE
  mov r8d, 1                                      ; FILE_SHARE_READ
  xor r9d, r9d
  mov qword [rsp + 32], 2                         ; CREATE_ALWAYS
  mov qword [rsp + 40], 0x04000100                ; DELETE_ON_CLOSE, and TEMPORARY: kept in memory
  mov qword [rsp + 48], 0                         ;   while there is room
  call CreateFileW
  cmp rax, -1
  je .write_del
  mov [file], rax
  xor eax, eax
.out:
  BACK 64, rbx, rsi, rdi
.many:
  mov eax, ISOE_MANY
  jmp .out
.open:
  call GetLastError
  mov rcx, [job]
  mov [rcx + iso_t.err], eax
  mov eax, ISOE_OPEN
  jmp .out
.write_del:
  call GetLastError
  mov rcx, [job]
  mov [rcx + iso_t.err], eax
  lea rcx, [tmp + 600]
  call DeleteFileW
  mov eax, ISOE_WRITE
  jmp .out
.write:
  call GetLastError
  mov rcx, [job]
  mov [rcx + iso_t.err], eax
  mov eax, ISOE_WRITE
  jmp .out

; rax = new_node(): the next nd_t, zeros, or 0
new_node:
  sub rsp, 40
  lea rcx, [a_nodes]
  mov edx, nd_t_size
  call os_grow
  test rax, rax
  jz .out
  inc dword [nnodes]
.out:
  add rsp, 40
  ret

; ── the output ──────────────────────────────────────────────────────────────────────────────────

; eax = out_flush(): the buffer to the file.  0, or ISOE_WRITE
out_flush:
  push rbx
  sub rsp, 80
  mov rbx, [out_n]
  test rbx, rbx
  jz .ok
  xor eax, eax
  mov [rsp + 40], rax                             ; an OVERLAPPED: where in the file
  mov [rsp + 48], rax
  mov [rsp + 64], rax
  mov rax, [out_at]
  mov [rsp + 56], rax
  mov rcx, [file]
  mov rdx, [out_buf]
  mov r8d, ebx
  lea r9, [rsp + 72]
  lea rax, [rsp + 40]
  mov [rsp + 32], rax
  call WriteFile
  test eax, eax
  jz .bad
  cmp [rsp + 72], ebx
  jne .bad
  add [out_at], rbx
  and qword [out_n], 0
.ok:
  xor eax, eax
  jmp .out
.bad:
  call GetLastError
  mov rcx, [job]
  mov [rcx + iso_t.err], eax
  mov eax, ISOE_WRITE
.out:
  BACK 80, rbx

; eax = out_put(rcx = bytes, edx = how many): to the end.  0, or ISOE_WRITE.  The buffer is written
; when it is full and not before, so it starts at a block's start
out_put:
  push rbx
  push rsi
  push rdi
  sub rsp, 32
  mov rsi, rcx
  mov ebx, edx
.piece:
  mov rdi, [out_buf]
  mov rax, [out_n]
  add rdi, rax
  mov ecx, OUT_SIZE
  sub ecx, eax
  cmp ecx, ebx
  cmova ecx, ebx
  add [out_n], rcx
  sub ebx, ecx
  rep movsb
  cmp qword [out_n], OUT_SIZE
  jb .ok
  call out_flush
  test eax, eax
  jnz .out
  test ebx, ebx
  jnz .piece
.ok:
  xor eax, eax
.out:
  BACK 32, rbx, rsi, rdi

; eax = out_zero(ecx = how many): zeros to the end.  0, or ISOE_WRITE
out_zero:
  push rbx
  push rdi
  sub rsp, 40
  mov ebx, ecx
.piece:
  mov rdi, [out_buf]
  mov rax, [out_n]
  add rdi, rax
  mov ecx, OUT_SIZE
  sub ecx, eax
  cmp ecx, ebx
  cmova ecx, ebx
  add [out_n], rcx
  sub ebx, ecx
  xor eax, eax
  rep stosb
  cmp qword [out_n], OUT_SIZE
  jb .ok
  call out_flush
  test eax, eax
  jnz .out
  test ebx, ebx
  jnz .piece
.ok:
  xor eax, eax
.out:
  add rsp, 40
  pop rdi
  pop rbx
  ret

; eax = out_pad(): zeros to the end of the block
out_pad:
  mov rcx, [out_n]
  neg ecx
  and ecx, BLK - 1
  jmp out_zero

; ── the folder ──────────────────────────────────────────────────────────────────────────────────

; eax = walk(): every folder, breadth first (a path table's order): a folder found goes to the end
; of the folders.  0, or ISOE_*
walk:
  push r12
  sub rsp, 32
  xor r12d, r12d
.dir:
  cmp r12d, [ndirs]
  jae .done
  mov ecx, r12d
  call dir_path
  test eax, eax
  jnz .out
  call scan
  test eax, eax
  jnz .out
  inc r12d
  jmp .dir
.done:
  xor eax, eax
.out:
  add rsp, 32
  pop r12
  ret

; eax = dir_path(ecx = a folder's number): path = its path and a "\", path_end = the end.  0, or
; ISOE_MANY: too deep
dir_path:
  push rsi
  push rdi
  mov r8, [chain_ptr]
  xor r9d, r9d
  mov r10, [a_dirs + ar_t.base]
.up:                                              ; the folders it is in, up to the top one
  test ecx, ecx
  jz .top
  cmp r9d, DEPTH_MAX
  jae .deep
  mov [r8 + r9*4], ecx
  inc r9d
  imul eax, ecx, dn_t_size
  mov ecx, [r10 + rax + dn_t.parent]
  jmp .up
.top:
  mov rdi, [path_base]
  mov r11, [path_ptr]
  lea r11, [r11 + (IF_UNITS - 2) * 2]
.down:
  cmp rdi, r11
  jae .deep
  mov word [rdi], '\'
  add rdi, 2
  test r9d, r9d
  jz .done
  dec r9d
  mov ecx, [r8 + r9*4]
  imul eax, ecx, dn_t_size
  mov esi, [r10 + rax + dn_t.wide]
  add rsi, [a_wide + ar_t.base]
.copy:
  movzx eax, word [rsi]
  test eax, eax
  jz .down
  cmp rdi, r11
  jae .deep
  mov [rdi], ax
  add rsi, 2
  add rdi, 2
  jmp .copy
.done:
  mov word [rdi], 0
  mov [path_end], rdi
  xor eax, eax
.out:
  pop rdi
  pop rsi
  ret
.deep:
  mov eax, ISOE_MANY
  jmp .out

; eax = scan(r12d = a folder, its path in path): what is in it, the files copied to the disc, and
; its folders at the end of the folders.  0, or ISOE_*
scan:
  push rbx
  push rsi
  push rdi
  push r13
  push r14
  sub rsp, 64
  mov eax, r12d
  imul eax, eax, dn_t_size
  mov r13, [a_dirs + ar_t.base]
  add r13, rax                                    ; r13 = the folder
  mov eax, [nnodes]
  mov [r13 + dn_t.first], eax
  mov rdi, [path_end]
  mov dword [rdi], '*'                            ; (and a 0)
  mov rcx, [path_root]
  mov edx, 1                                      ; FindExInfoBasic
  lea r8, [wfd]
  xor r9d, r9d                                    ; FindExSearchNameMatch
  mov qword [rsp + 32], 0
  mov qword [rsp + 40], 2                         ; FIND_FIRST_EX_LARGE_FETCH
  call FindFirstFileExW
  mov r14, rax                                    ; r14 = the search
  cmp rax, -1
  jne .entry
  call GetLastError
  cmp eax, 2                                      ; ERROR_FILE_NOT_FOUND: nothing in it (a drive's
  je .ordered                                     ; top folder has no "." to find)
  mov rdi, [path_end]
  mov word [rdi], 0
  test r12d, r12d
  jz .open
  call left_out                                   ; (it stays, empty)
  jmp .ordered
.open:
  mov rcx, [job]
  mov [rcx + iso_t.err], eax
  mov eax, ISOE_OPEN
  jmp .out

.entry:
  lea rsi, [wfd + WFD_NAME]
  cmp dword [rsi], '.'                            ; "." and ".."
  je .next
  cmp dword [rsi], 0x002e002e
  jne .named
  cmp word [rsi + 4], 0
  je .next
.named:
  mov rdi, [path_end]                             ; its path
.name:
  mov ax, [rsi]
  mov [rdi], ax
  add rsi, 2
  add rdi, 2
  test ax, ax
  jnz .name
  mov eax, [wfd + WFD_ATTR]
  test eax, ATTR_DIR
  jnz .folder

  mov eax, [wfd + WFD_SIZEHI]                     ; a file: room for it?
  shl rax, 32
  mov ecx, [wfd + WFD_SIZELO]
  or rax, rcx
  add rax, [out_at]
  add rax, [out_n]
  cmp rax, ISO_TOP
  ja .big
  call file_in
  cmp eax, -1
  je .next                                        ; (left out)
  test eax, eax
  jnz .close
  call entry_node
  test rax, rax
  jz .many
  mov rbx, rax
  mov eax, [f_extent]
  mov [rbx + nd_t.extent], eax
  mov eax, [f_size]
  mov [rbx + nd_t.size], eax
  mov eax, [f_exec]
  test dword [wfd + WFD_ATTR], ATTR_READONLY
  jz .rw
  or eax, ND_READONLY
.rw:
  or [rbx + nd_t.flags], al
  call iso_name
  mov rax, [job]
  inc dword [rax + iso_t.nfiles]
  jmp .next

.folder:
  test eax, ATTR_REPARSE
  jz .real
  test dword [wfd + WFD_TAG], TAG_SURROGATE
  jz .real
  xor eax, eax                                    ; a link to a folder
  call left_out
  jmp .next
.real:
  call entry_node
  test rax, rax
  jz .many
  mov rbx, rax
  or byte [rbx + nd_t.flags], ND_DIR
  call iso_name
  lea rsi, [wfd + WFD_NAME]                       ; its Windows name, for the paths under it
  mov rdi, rsi
  xor eax, eax
  mov ecx, 261
  repne scasw
  sub rdi, rsi
  mov rdx, rdi                                    ; (bytes, the 0 too)
  lea rcx, [a_wide]
  call os_grow
  test rax, rax
  jz .many
  mov rcx, rdi
  mov rdi, rax
  sub rax, [a_wide + ar_t.base]
  mov [rbx + nd_t.dir], eax
  rep movsb
  mov rax, [job]
  inc dword [rax + iso_t.ndirs]
.next:
  mov rcx, r14
  lea rdx, [wfd]
  call FindNextFileW
  test eax, eax
  jnz .entry
  mov rcx, r14
  call FindClose

.ordered:
  mov eax, [nnodes]
  sub eax, [r13 + dn_t.first]
  mov [r13 + dn_t.count], eax
  jz .ok
  mov ebx, [r13 + dn_t.first]
  shl rbx, 6
  add rbx, [a_nodes + ar_t.base]
  mov r14d, eax                                   ; rbx, r14d = its entries
  call clashes
  test eax, eax
  jnz .out
  call order
.sub:                                             ; its folders, in order, to the end of the folders
  test byte [rbx + nd_t.flags], ND_DIR
  jz .nosub
  mov esi, [ndirs]
  cmp esi, DIRS_MAX
  jae .full
  lea rcx, [a_dirs]
  mov edx, dn_t_size
  call os_grow
  test rax, rax
  jz .full
  inc dword [ndirs]
  inc dword [r13 + dn_t.subs]
  mov [rax + dn_t.parent], r12d
  mov ecx, [rbx + nd_t.dir]
  mov [rax + dn_t.wide], ecx
  mov [rbx + nd_t.dir], esi
  mov rcx, rbx
  sub rcx, [a_nodes + ar_t.base]
  shr rcx, 6
  mov [rax + dn_t.node], ecx
.nosub:
  add rbx, nd_t_size
  dec r14d
  jnz .sub
.ok:
  xor eax, eax
.out:
  add rsp, 64
  pop r14
  pop r13
  pop rdi
  pop rsi
  pop rbx
  ret
.big:
  mov eax, ISOE_BIG
  jmp .close
.many:
  mov eax, ISOE_MANY
.close:
  mov ebx, eax
  mov rcx, r14
  call FindClose
  mov eax, ebx
  jmp .out
.full:
  mov eax, ISOE_MANY
  jmp .out

; left_out(eax = Windows' error, or 0 for a link): what path names isn't on the disc
left_out:
  push rsi
  push rdi
  mov rdi, [job]
  inc dword [rdi + iso_t.nleft]
  cmp dword [rdi + iso_t.nleft], 1
  jne .out
  mov [rdi + iso_t.err], eax
  lea rdi, [rdi + iso_t.left]                     ; the first: its path
  mov rsi, [path_show]
  mov ecx, 1023
.copy:
  mov ax, [rsi]
  mov [rdi], ax
  test ax, ax
  jz .out
  add rsi, 2
  add rdi, 2
  dec ecx
  jnz .copy
  mov word [rdi], 0
.out:
  pop rdi
  pop rsi
  ret

; eax = file_in(): the file path names, its bytes to the disc from the next block on.  0: f_extent,
; f_size and f_exec are its first block, its bytes, and ND_EXEC if it looks like a program; -1: it
; can't be read (left_out has it); else ISOE_*
file_in:
  push rbx
  push rsi
  push rdi
  push r12
  sub rsp, 72
  mov rcx, [path_root]
  mov edx, 0x80000000                             ; GENERIC_READ
  mov r8d, 7                                      ; whatever others do with it meanwhile
  xor r9d, r9d
  mov qword [rsp + 32], 3                         ; OPEN_EXISTING
  mov qword [rsp + 40], 0x08000000                ; FILE_FLAG_SEQUENTIAL_SCAN
  mov qword [rsp + 48], 0
  call CreateFileW
  cmp rax, -1
  je .cant
  mov rbx, rax
  mov r12, [out_at]
  add r12, [out_n]                                ; r12 = its place, rsi = its bytes so far
  xor esi, esi
  mov [f_exec], esi
.read:                                            ; straight into the output buffer
  mov edi, OUT_SIZE
  sub rdi, [out_n]
  jnz .room
  call out_flush
  test eax, eax
  jnz .fatal
  mov edi, OUT_SIZE
.room:
  mov rcx, rbx
  mov rdx, [out_buf]
  add rdx, [out_n]
  mov r8d, edi
  lea r9, [rsp + 56]
  mov qword [rsp + 32], 0
  call ReadFile
  test eax, eax
  jz .bad
  mov edi, [rsp + 56]
  test edi, edi
  jz .end
  test rsi, rsi
  jnz .more
  mov rcx, [out_buf]                              ; (its first bytes: at least a block's, if it has
  add rcx, [out_n]                                ; them)
  mov edx, edi
  call if_exec
  shl eax, 1                                      ; ND_EXEC
  mov [f_exec], eax
.more:
  add rsi, rdi
  add [out_n], rdi
  lea rax, [r12 + rsi]
  cmp rax, ISO_TOP
  jbe .read
  mov eax, ISOE_BIG
  jmp .fatal
.end:
  call out_pad
  test eax, eax
  jnz .fatal
  shr r12, 11
  mov [f_extent], r12d
  mov [f_size], esi
  xor edi, edi
  jmp .close
.fatal:
  mov edi, eax
.close:
  mov rcx, rbx
  call CloseHandle
  mov eax, edi
.out:
  BACK 72, rbx, rsi, rdi, r12
.bad:                                             ; a read failed: as if it had never been begun
  call GetLastError
  mov edi, eax
  mov rcx, rbx
  call CloseHandle
  mov rax, r12
  sub rax, [out_at]
  jae .inbuf
  mov [out_at], r12                               ; (some of it is in the file: written over)
  xor eax, eax
.inbuf:
  mov [out_n], rax
  mov eax, edi
  jmp .left
.cant:
  call GetLastError
.left:
  call left_out
  or eax, -1
  jmp .out

; rax = date_of(): the last write's date in wfd, as a directory record's 7 bytes (years since 1900,
; month, day, hour, minute, second, 0: UTC)
date_of:
  sub rsp, 40
  mov rax, [job]
  lea rcx, [wfd + WFD_WRITE]
  mov rdx, [rax + iso_t.now]
  mov r8d, [rax + iso_t.years]
  call if_date
  call rec_date
  add rsp, 40
  ret

; rax = rec_date(rax = a date, rtc_date's form): as a directory record's 7 bytes.  Clobbers rcx
rec_date:
  mov rcx, 1900 << 40
  sub rax, rcx
  bswap rax
  shr rax, 16
  ret

; ── names ───────────────────────────────────────────────────────────────────────────────────────

; rax = entry_node(): an nd_t for what wfd has: its date and IRIX name (UTF-16 to ISO 8859-1).  0:
; no more room
entry_node:
  push rbx
  sub rsp, 32
  call new_node
  test rax, rax
  jz .out
  mov rbx, rax
  call date_of
  mov [rbx + nd_t.date], rax
  lea rcx, [a_names]
  mov edx, IF_ROOM
  call os_grow
  test rax, rax
  jz .out
  mov rdx, rax
  sub rax, [a_names + ar_t.base]
  mov [rbx + nd_t.name], eax
  lea rcx, [wfd + WFD_NAME]
  call if_name
  mov [rbx + nd_t.nlen], al
  shl edx, 3                                      ; ND_CHANGED
  or [rbx + nd_t.flags], dl
  sub rax, IF_ROOM
  add [a_names + ar_t.used], rax                  ; (what it didn't need)
  call name_hash
  mov rax, rbx
.out:
  BACK 32, rbx

; name_hash(rbx = nd_t): .hash of its IRIX name.  Clobbers rax, rcx, rdx
name_hash:
  mov edx, [rbx + nd_t.name]
  add rdx, [a_names + ar_t.base]
  movzx ecx, byte [rbx + nd_t.nlen]
  mov eax, -1
.byte:
  crc32 eax, byte [rdx]
  inc rdx
  dec ecx
  jnz .byte
  mov [rbx + nd_t.hash], eax
  ret

; eax = clashes(rbx = the first of a folder's nd_ts, r14d = how many): no two IRIX names the same.
; Windows has no two names the same in a folder, so only a changed one can be another's.  0, or
; ISOE_MANY
clashes:
  push rbx
  push rsi
  push rdi
  push r12
  push r13
  push r15
  sub rsp, 40
  mov r12, rbx                                    ; r12 = the first, r13 = this one's number
  xor r13d, r13d
  mov dword [clash_n], 1
.node:
  test byte [rbx + nd_t.flags], ND_CHANGED
  jz .next
  mov r15d, [rbx + nd_t.name]                     ; (its name as it came, and its length)
  movzx eax, byte [rbx + nd_t.nlen]
  mov [rsp + 32], eax
.again:
  mov eax, [rbx + nd_t.hash]
  movzx edx, byte [rbx + nd_t.nlen]
  mov r8, r12
  mov r9d, r14d
.other:
  cmp [r8 + nd_t.hash], eax
  jne .differ
  cmp r8, rbx
  je .differ
  cmp [r8 + nd_t.nlen], dl
  jne .differ
  mov esi, [rbx + nd_t.name]
  mov edi, [r8 + nd_t.name]
  mov rcx, [a_names + ar_t.base]
  add rsi, rcx
  add rdi, rcx
  mov ecx, edx
  repe cmpsb
  je .same
.differ:
  add r8, nd_t_size
  dec r9d
  jnz .other
.next:
  add rbx, nd_t_size
  inc r13d
  cmp r13d, r14d
  jb .node
  xor eax, eax
.out:
  add rsp, 40
  pop r15
  pop r13
  pop r12
  pop rdi
  pop rsi
  pop rbx
  ret
.same:                                            ; another's: the name it came with, "~N" put in
  mov ecx, r15d
  mov edx, [rsp + 32]
  call tell_apart
  test eax, eax
  jz .again
  jmp .out

; eax = tell_apart(rbx = nd_t, ecx = its first IRIX name's place, edx = that name's length): a new
; name, "~N" before the last dot (one that isn't its first character) or at the end, N the folder's
; next number.  0, or ISOE_MANY
tell_apart:
  push rsi
  push rdi
  sub rsp, 40
  mov esi, ecx
  mov edi, edx
  lea rcx, [a_names]
  mov edx, IF_ROOM
  call os_grow
  test rax, rax
  jz .many
  mov r9, rax
  mov rcx, [a_names + ar_t.base]
  sub rax, rcx
  mov [rbx + nd_t.name], eax
  add rcx, rsi
  mov edx, edi
  mov r8d, [clash_n]
  inc dword [clash_n]
  call if_apart
  mov [rbx + nd_t.nlen], al
  sub rax, IF_ROOM
  add [a_names + ar_t.used], rax
  call name_hash
  xor eax, eax
.out:
  add rsp, 40
  pop rdi
  pop rsi
  ret
.many:
  mov eax, ISOE_MANY
  jmp .out

; D_CHAR: al = the character ISO 9660 has for al: a capital, a digit or "_"
%macro D_CHAR 0.nolist
  cmp al, 'a'
  jb %%notlow
  cmp al, 'z'
  ja %%sub
  sub al, 32
  jmp %%ok
%%notlow:
  cmp al, 'A'
  jb %%notcap
  cmp al, 'Z'
  jbe %%ok
%%sub:
  mov al, '_'
  jmp %%ok
%%notcap:
  cmp al, '0'
  jb %%sub
  cmp al, '9'
  ja %%sub
%%ok:
%endmacro

; iso_name(rbx = nd_t, its IRIX name and ND_DIR set): its ISO 9660 name: a folder's 31 characters,
; a file's name, dot and extension (after the last dot that isn't its first character, 10 of it),
; 30 and the dot.  The dot is always there
iso_name:
  push rsi
  push rdi
  mov esi, [rbx + nd_t.name]
  add rsi, [a_names + ar_t.base]
  lea rdi, [rbx + nd_t.iso]
  movzx ecx, byte [rbx + nd_t.nlen]
  test byte [rbx + nd_t.flags], ND_DIR
  jz .file
  cmp ecx, 31
  jbe .dir
  mov ecx, 31
.dir:
  mov [rbx + nd_t.ilen], cl
  call .map
  jmp .out
.file:
  mov edx, ecx                                    ; edx = the last dot, or the end
.dot:
  dec edx
  jle .nodot
  cmp byte [rsi + rdx], '.'
  jne .dot
  jmp .ext
.nodot:
  mov edx, ecx
.ext:
  mov r8d, ecx
  sub r8d, edx
  dec r8d                                         ; r8d = the extension's characters (-1: no dot)
  jns .has
  xor r8d, r8d
.has:
  cmp r8d, 10
  jbe .short
  mov r8d, 10
.short:
  mov ecx, 30
  sub ecx, r8d                                    ; ecx = the name's
  cmp ecx, edx
  cmova ecx, edx
  lea eax, [rcx + r8 + 1]
  mov [rbx + nd_t.ilen], al
  lea r9, [rsi + rdx + 1]
  call .map
  mov byte [rdi], '.'
  inc rdi
  mov rsi, r9
  mov ecx, r8d
  call .map
.out:
  pop rdi
  pop rsi
  ret
.map:                                             ; ecx characters from rsi to rdi
  test ecx, ecx
  jz .mapped
.ch:
  lodsb
  D_CHAR
  stosb
  dec ecx
  jnz .ch
.mapped:
  ret

; order(rbx = the first of a folder's nd_ts, r14d = how many): by ISO 9660 name, no two the same:
; of several the same all but one get a number, and it is all sorted again, until there are none.
; The order is ECMA-119's 9.3: by name, then extension, which is the bytes' order here (the dot
; comes before every character a name has, and the zeros after the end before that)
order:
  push rbx
  push r12
  push r13
  push r15
  sub rsp, 40
  mov r12, rbx
  mov dword [clash_n], 1
.sort:
  mov rcx, r12
  mov edx, r14d
  call sort
  mov rbx, r12
  xor r15d, r15d                                  ; numbers given this time
  mov r13d, r14d
  jmp .next
.node:
  vmovdqu ymm0, [rbx + nd_t.iso]
  vpxor ymm0, ymm0, [rbx - nd_t_size + nd_t.iso]
  vptest ymm0, ymm0
  jnz .next
  inc r15d                                        ; two the same: a mark for the one in front (so the
  mov byte [rbx - nd_t_size + nd_t.flags + 1], 1  ; last of several keeps the name)
.next:
  add rbx, nd_t_size
  dec r13d
  jnz .node
  test r15d, r15d
  jz .done
  mov rbx, r12                                    ; numbers for those with the mark
  mov r13d, r14d
.mark:
  cmp byte [rbx + nd_t.flags + 1], 0
  je .unmarked
  mov byte [rbx + nd_t.flags + 1], 0
  call number
.unmarked:
  add rbx, nd_t_size
  dec r13d
  jnz .mark
  jmp .sort
.done:
  vzeroupper
  add rsp, 40
  pop r15
  pop r13
  pop r12
  pop rbx
  ret

; number(rbx = nd_t): its ISO 9660 name ends in "_" and the folder's next number (7 digits), before
; the dot if it has one
number:
  push rsi
  push rdi
  sub rsp, 40
  vmovdqu ymm0, [rbx + nd_t.iso]                  ; (the name as it is)
  vmovdqu [rsp], ymm0
  movzx ecx, byte [rbx + nd_t.ilen]
  xor edx, edx                                    ; edx = the dot, or the end
.dot:
  cmp edx, ecx
  jae .found
  cmp byte [rsp + rdx], '.'
  je .found
  inc edx
  jmp .dot
.found:
  sub ecx, edx                                    ; ecx = the bytes from the dot on
  mov r8d, 31 - 8
  sub r8d, ecx                                    ; r8d = the characters kept in front
  cmp r8d, edx
  cmova r8d, edx
  vpxor ymm0, ymm0, ymm0
  vmovdqu [rbx + nd_t.iso], ymm0
  lea eax, [r8 + rcx + 8]
  mov [rbx + nd_t.ilen], al
  lea r9, [rsp + rdx]
  mov r10d, ecx
  lea rdi, [rbx + nd_t.iso]
  mov rsi, rsp
  mov ecx, r8d
  rep movsb
  mov byte [rdi], '_'
  mov eax, [clash_n]
  inc dword [clash_n]
  mov r8d, 7
  mov ecx, 10
.digit:
  xor edx, edx
  div ecx
  add dl, '0'
  mov [rdi + r8], dl
  dec r8d
  jnz .digit
  add rdi, 8
  mov rsi, r9
  mov ecx, r10d
  rep movsb
  add rsp, 40
  pop rdi
  pop rsi
  ret

; sort(rcx = nd_ts, edx = how many): by .iso (a Shell sort, Knuth's steps: 1, 4, 13, 40, ...)
sort:
  push rbx
  push rsi
  push rdi
  push r12
  push r13
  push r14
  push r15
  mov rbx, rcx
  mov r12d, edx
  mov r13d, 1                                     ; r13d = the step
.grow:
  lea eax, [r13 + r13*2 + 1]
  cmp eax, r12d
  jae .step
  mov r13d, eax
  jmp .grow
.step:
  mov r14d, r13d                                  ; r14d = the one to place
.one:
  cmp r14d, r12d
  jae .smaller
  mov esi, r14d
  shl rsi, 6
  add rsi, rbx                                    ; rsi = where it is, then where it goes
  vmovdqu ymm4, [rsi]                             ; ymm4, ymm5 = it; r8-r11 = its name, to compare
  vmovdqu ymm5, [rsi + 32]
  mov r8, [rsi]
  mov r9, [rsi + 8]
  mov r10, [rsi + 16]
  mov r11, [rsi + 24]
  bswap r8
  bswap r9
  bswap r10
  bswap r11
  mov edi, r14d
  mov r15d, r13d
  shl r15, 6
.shift:
  sub edi, r13d
  jb .place
  mov rdx, rsi
  sub rdx, r15                                    ; rdx = the one a step before
  mov rax, [rdx]
  bswap rax
  cmp rax, r8
  jne .differ
  mov rax, [rdx + 8]
  bswap rax
  cmp rax, r9
  jne .differ
  mov rax, [rdx + 16]
  bswap rax
  cmp rax, r10
  jne .differ
  mov rax, [rdx + 24]
  bswap rax
  cmp rax, r11
.differ:
  jbe .place
  vmovdqu ymm0, [rdx]
  vmovdqu ymm1, [rdx + 32]
  vmovdqu [rsi], ymm0
  vmovdqu [rsi + 32], ymm1
  mov rsi, rdx
  jmp .shift
.place:
  vmovdqu [rsi], ymm4
  vmovdqu [rsi + 32], ymm5
  inc r14d
  jmp .one
.smaller:
  cmp r13d, 1
  je .done
  mov eax, r13d
  xor edx, edx
  mov ecx, 3
  div ecx
  mov r13d, eax
  jmp .step
.done:
  vzeroupper
  pop r15
  pop r14
  pop r13
  pop r12
  pop rdi
  pop rsi
  pop rbx
  ret

; ── the directories ─────────────────────────────────────────────────────────────────────────────

REC_ROCK      equ 36 + 26                         ; PX and TF
REC_DOT       equ 34 + REC_ROCK                   ; a "." or ".." record
REC_TOP       equ (34 + 7 + REC_ROCK + ER_LEN + 1) & ~1   ; the top folder's "."

; eax = rec_size(rbx = nd_t): its directory record's bytes.  Clobbers ecx
rec_size:
  movzx eax, byte [rbx + nd_t.ilen]
  test byte [rbx + nd_t.flags], ND_DIR
  jnz .name
  add eax, 2                                      ; (";1")
.name:
  add eax, 34
  and eax, ~1                                     ; (33, the name, a 0 to make it even)
  movzx ecx, byte [rbx + nd_t.nlen]
  cmp ecx, NM_IN
  ja .long
  lea eax, [rax + rcx + REC_ROCK + 5 + 1]         ; NM with the name
  and eax, ~1
  ret
.long:
  add eax, REC_ROCK + 28                          ; CE: NM is elsewhere
  ret

; eax = long_size(rbx = nd_t, a long name): its continuation area's bytes: NM fields of NM_PART
; characters at most.  Clobbers ecx
long_size:
  movzx eax, byte [rbx + nd_t.nlen]
  mov ecx, eax
  add eax, 5
  cmp ecx, NM_PART
  jbe .ret
  add eax, 5
.ret:
  ret

; long_place(eax = long_size): ce_at past the area, edx = its place: the next one, all in one block
%macro LONG_PLACE 0.nolist
  mov edx, [ce_at]
  mov ecx, edx
  and ecx, BLK - 1
  add ecx, eax
  cmp ecx, BLK
  jbe %%fits
  add edx, BLK - 1
  and edx, -BLK
%%fits:
  lea ecx, [rdx + rax]
  mov [ce_at], ecx
%endmacro

; eax = place(): the blocks of all that comes after the files, and the disc's size.  0, or ISOE_BIG
place:
  push rbx
  push rsi
  push rdi
  push r12
  push r13
  push r14
  sub rsp, 40
  call out_pad                                    ; (every file ends at a block's end already)
  mov r12, [out_at]
  add r12, [out_n]
  shr r12, 11                                     ; r12d = the next block
  ; the path tables: 8 bytes and the name, even, for each folder
  mov rsi, [a_dirs + ar_t.base]
  mov edi, [ndirs]
  mov r13d, 10                                    ; (the top folder's name is one 0)
  jmp .pt_next
.pt:
  mov ebx, [rsi + dn_t.node]
  shl rbx, 6
  add rbx, [a_nodes + ar_t.base]
  movzx eax, byte [rbx + nd_t.ilen]
  lea r13d, [r13 + rax + 9]
  and r13d, ~1
.pt_next:
  add rsi, dn_t_size
  dec edi
  jnz .pt
  mov [pt_size], r13d
  add r13d, BLK - 1
  shr r13d, 11
  mov [pt_l], r12d
  add r12d, r13d
  mov [pt_m], r12d
  add r12d, r13d
  ; the directories
  and dword [ce_at], 0
  mov rsi, [a_dirs + ar_t.base]
  mov edi, [ndirs]
.dir:
  mov r13d, REC_DOT * 2                           ; r13d = the bytes so far
  cmp rsi, [a_dirs + ar_t.base]
  jne .entries
  mov r13d, REC_TOP + REC_DOT
.entries:
  mov ebx, [rsi + dn_t.first]
  shl rbx, 6
  add rbx, [a_nodes + ar_t.base]
  mov r14d, [rsi + dn_t.count]
  jmp .next
.entry:
  cmp byte [rbx + nd_t.nlen], NM_IN
  jbe .inline
  call long_size
  LONG_PLACE
.inline:
  call rec_size
  mov ecx, r13d                                   ; a record doesn't cross into the next block
  and ecx, BLK - 1
  add ecx, eax
  cmp ecx, BLK
  jbe .fits
  add r13d, BLK - 1
  and r13d, -BLK
.fits:
  add r13d, eax
  add rbx, nd_t_size
.next:
  dec r14d
  jns .entry
  add r13d, BLK + 1                               ; whole blocks, with 2 zeros at least at the end
  and r13d, -BLK
  mov ebx, [rsi + dn_t.node]
  shl rbx, 6
  add rbx, [a_nodes + ar_t.base]
  mov [rbx + nd_t.extent], r12d
  mov [rbx + nd_t.size], r13d
  shr r13d, 11
  add r12d, r13d
  cmp r12d, ISO_TOP >> 11
  ja .big
  add rsi, dn_t_size
  dec edi
  jnz .dir
  mov [ce_base], r12d
  mov eax, [ce_at]
  add eax, BLK - 1
  shr eax, 11
  add r12d, eax
  mov eax, MIN_BLOCKS
  sub eax, r12d
  mov ecx, END_PAD
  cmp eax, ecx                                    ; (signed: the zeros a small disc needs)
  cmovl eax, ecx
  mov [end_pad], eax
  add r12d, eax
  mov [total], r12d
  cmp r12d, 0x7fffffff >> 11
  ja .big
  xor eax, eax
.out:
  BACK 40, rbx, rsi, rdi, r12, r13, r14
.big:
  mov eax, ISOE_BIG
  jmp .out

; eax = put_tables(): the two path tables.  0, or ISOE_WRITE
put_tables:
  push rbx
  push rsi
  push rdi
  push r12
  sub rsp, 40
  xor r12d, r12d                                  ; r12d: 0 little-endian, 1 big-endian
.table:
  mov rsi, [a_dirs + ar_t.base]
  mov edi, [ndirs]
.dir:
  mov ebx, [rsi + dn_t.node]
  shl rbx, 6
  add rbx, [a_nodes + ar_t.base]
  vpxor ymm0, ymm0, ymm0
  vmovdqu [rec], ymm0
  vmovdqu [rec + 32], ymm0
  movzx eax, byte [rbx + nd_t.ilen]
  test eax, eax
  jnz .len
  inc eax                                         ; (the top folder's name: one 0)
.len:
  mov [rec], al
  mov ecx, [rbx + nd_t.extent]
  mov edx, [rsi + dn_t.parent]
  inc edx                                         ; (they count from 1)
  test r12d, r12d
  jz .order
  bswap ecx
  xchg dl, dh
.order:
  mov [rec + 2], ecx
  mov [rec + 6], dx
  vmovdqu ymm0, [rbx + nd_t.iso]
  vmovdqu [rec + 8], ymm0
  vzeroupper
  lea edx, [rax + 9]
  and edx, ~1
  lea rcx, [rec]
  call out_put
  test eax, eax
  jnz .out
  add rsi, dn_t_size
  dec edi
  jnz .dir
  call out_pad
  test eax, eax
  jnz .out
  inc r12d
  cmp r12d, 2
  jb .table
.out:
  BACK 40, rbx, rsi, rdi, r12

; eax = put_dirs(): the directories.  0, or ISOE_*
put_dirs:
  push rbx
  push rsi
  push rdi
  push r12
  push r13
  push r14
  sub rsp, 40
  and dword [ce_at], 0
  mov rsi, [a_dirs + ar_t.base]
  mov r12d, [ndirs]
.dir:
  mov r13, [out_at]                               ; r13 = where it starts: where it was placed?
  add r13, [out_n]
  mov ebx, [rsi + dn_t.node]
  shl rbx, 6
  add rbx, [a_nodes + ar_t.base]
  mov eax, [rbx + nd_t.extent]
  shl rax, 11
  cmp rax, r13
  jne .bug
  and dword [rsp + 32], 0                         ; "."
  call .dot
  jnz .out
  mov ebx, [rsi + dn_t.parent]                    ; ".."
  imul ebx, ebx, dn_t_size
  add rbx, [a_dirs + ar_t.base]
  mov ebx, [rbx + dn_t.node]
  shl rbx, 6
  add rbx, [a_nodes + ar_t.base]
  mov dword [rsp + 32], 1
  call .dot
  jnz .out
  mov ebx, [rsi + dn_t.first]
  shl rbx, 6
  add rbx, [a_nodes + ar_t.base]
  mov r14d, [rsi + dn_t.count]
  jmp .next
.entry:
  call put_entry
  test eax, eax
  jnz .out
  add rbx, nd_t_size
.next:
  dec r14d
  jns .entry
  mov ebx, [rsi + dn_t.node]                      ; zeros up to its size
  shl rbx, 6
  add rbx, [a_nodes + ar_t.base]
  mov ecx, [rbx + nd_t.size]
  add rcx, r13
  sub rcx, [out_at]
  sub rcx, [out_n]
  jle .bug
  cmp rcx, BLK + 1
  ja .bug
  call out_zero
  test eax, eax
  jnz .out
  add rsi, dn_t_size
  dec r12d
  jnz .dir
  xor eax, eax
.out:
  BACK 40, rbx, rsi, rdi, r12, r13, r14
.bug:
  mov eax, ISOE_BUG
  jmp .out

; (put_dirs': the record of the folder rbx named by one byte, [rsp + 32] of its frame: 0 is "this
; folder", 1 the one it is in.  rsi = the folder being written.  eax and the flags: out_put's)
.dot:
  sub rsp, 40
  lea rdi, [rec]
  lea rcx, [rsp + 40 + 8 + 32]
  mov edx, 1
  call rec_iso
  cmp dword [rsp + 40 + 8 + 32], 0
  jne .rock
  cmp rsi, [a_dirs + ar_t.base]
  jne .rock
  mov dword [rdi], 'SP' | (7 << 16) | (1 << 24)   ; the top folder's own: SUSP is in use, and
  mov dword [rdi + 4], 0xefbe                     ; (0 bytes to skip)
  add rdi, 7
  call rec_rock
  mov dword [rdi], 'ER' | (ER_LEN << 16) | (1 << 24)  ; what it is used for
  mov dword [rdi + 4], ER_ID | ((ER_LEN - 8 - ER_ID) << 8) | (1 << 24)
  push rsi
  lea rsi, [s_er]
  add rdi, 8
  mov ecx, ER_LEN - 8
  rep movsb
  pop rsi
  jmp .put
.rock:
  call rec_rock
.put:
  call rec_put
  add rsp, 40
  test eax, eax
  ret

; eax = put_entry(rbx = nd_t): its directory record.  0, or ISOE_WRITE
put_entry:
  push rsi
  push rdi
  push r12
  sub rsp, 64
  vmovdqu ymm0, [rbx + nd_t.iso]                  ; its ISO 9660 name, with the version
  vmovdqu [rsp + 24], ymm0
  vzeroupper
  movzx edx, byte [rbx + nd_t.ilen]
  test byte [rbx + nd_t.flags], ND_DIR
  jnz .name
  mov word [rsp + 24 + rdx], ';1'
  add edx, 2
.name:
  lea rcx, [rsp + 24]
  lea rdi, [rec]
  call rec_iso
  call rec_rock
  movzx r12d, byte [rbx + nd_t.nlen]
  cmp r12d, NM_IN
  ja .long
  lea eax, [r12 + 5]
  mov word [rdi], 'NM'
  mov [rdi + 2], al
  mov word [rdi + 3], 1                           ; version 1, no flags
  add rdi, 5
  mov esi, [rbx + nd_t.name]
  add rsi, [a_names + ar_t.base]
  mov ecx, r12d
  rep movsb
  jmp .put
.long:
  call long_size
  mov r12d, eax
  LONG_PLACE
  mov dword [rdi], 'CE' | (28 << 16) | (1 << 24)  ; the rest of its fields: block, place in it,
  mov eax, edx                                    ; length, each in both byte orders
  shr eax, 11
  add eax, [ce_base]
  mov [rdi + 4], eax
  bswap eax
  mov [rdi + 8], eax
  and edx, BLK - 1
  mov [rdi + 12], edx
  bswap edx
  mov [rdi + 16], edx
  mov [rdi + 20], r12d
  bswap r12d
  mov [rdi + 24], r12d
  add rdi, 28
.put:
  call rec_put
  add rsp, 64
  pop r12
  pop rdi
  pop rsi
  ret

; rec_iso(rdi = a directory record, rbx = nd_t, rcx = its name there, edx = the name's length):
; ISO 9660's part of it.  rdi = where its fields go.  Clobbers rax, rcx, rdx
rec_iso:
  push rsi
  mov rsi, rcx
  mov eax, [rbx + nd_t.extent]
  mov byte [rdi + 1], 0                           ; (no extended attributes)
  mov [rdi + 2], eax
  bswap eax
  mov [rdi + 6], eax
  mov eax, [rbx + nd_t.size]
  mov [rdi + 10], eax
  bswap eax
  mov [rdi + 14], eax
  mov rax, [rbx + nd_t.date]
  mov [rdi + 18], rax                             ; (7 bytes, and the flags:)
  movzx eax, byte [rbx + nd_t.flags]
  and eax, ND_DIR
  add eax, eax                                    ; 2: a directory
  mov [rdi + 25], al
  mov word [rdi + 26], 0                          ; (not interleaved)
  mov dword [rdi + 28], 0x01000001                ; volume 1, in both byte orders
  mov [rdi + 32], dl
  lea ecx, [rdx + 34]
  and ecx, ~1                                     ; 33, the name, a 0 to make it even
  lea rax, [rdi + rcx]
  mov byte [rax - 1], 0
  add rdi, 33
  mov ecx, edx
  rep movsb
  mov rdi, rax
  pop rsi
  ret

; BOTH offset, value: a 32-bit number at rdi + offset in both byte orders
%macro BOTH 2.nolist
  mov eax, %2
  mov [rdi + %1], eax
  bswap eax
  mov [rdi + %1 + 4], eax
%endmacro

; rec_rock(rdi = where its fields go, rbx = nd_t): PX, the mode, links and owner, and TF, the dates.
; rdi = past them.  Clobbers rax, rcx
rec_rock:
  mov ecx, 0x81a4                                 ; a file: 0100644
  movzx eax, byte [rbx + nd_t.flags]
  test eax, ND_DIR
  jnz .dir
  test eax, ND_READONLY
  jz .rw
  mov ecx, 0x8124                                 ; 0100444
.rw:
  test eax, ND_EXEC
  jz .file
  or ecx, 0x49                                    ; 0111
.file:
  mov eax, 1
  jmp .px
.dir:
  mov eax, [rbx + nd_t.dir]                       ; a folder: its folders name it as "..", and it is
  imul eax, eax, dn_t_size                        ; "." to itself (find counts on the links)
  add rax, [a_dirs + ar_t.base]
  mov eax, [rax + dn_t.subs]
  add eax, 2
  mov ecx, 0x41ed                                 ; 040755
.px:
  mov dword [rdi], 'PX' | (36 << 16) | (1 << 24)
  BOTH 12, eax
  BOTH 4, ecx
  xor eax, eax
  mov [rdi + 20], rax                             ; user 0
  mov [rdi + 28], rax                             ; group 0
  add rdi, 36
  mov dword [rdi], 'TF' | (26 << 16) | (1 << 24)
  mov byte [rdi + 4], 7                           ; creation, modification, access
  mov rax, [rbx + nd_t.date]
  mov [rdi + 5], rax
  mov [rdi + 12], rax
  mov ecx, eax
  mov [rdi + 19], ecx
  shr rax, 32
  mov [rdi + 23], ax
  mov byte [rdi + 25], 0
  add rdi, 26
  ret

; eax = rec_put(rec, rdi = its end): the record, in the next block if it doesn't fit in this one.  0,
; or ISOE_WRITE
rec_put:
  push rbx
  sub rsp, 32
  mov byte [rdi], 0
  lea rbx, [rec]
  sub rdi, rbx
  lea ebx, [rdi + 1]
  and ebx, ~1
  mov [rec], bl
  mov rax, [out_n]
  and eax, BLK - 1
  add eax, ebx
  cmp eax, BLK
  jbe .fits
  call out_pad
  test eax, eax
  jnz .out
.fits:
  lea rcx, [rec]
  mov edx, ebx
  call out_put
.out:
  BACK 32, rbx

; eax = put_long(): the continuation areas, the long names' NM fields, as put_entry placed them.
; 0, or ISOE_WRITE
put_long:
  push rbx
  push rsi
  push rdi
  push r12
  push r13
  sub rsp, 32
  mov rbx, [a_nodes + ar_t.base]
  mov r12d, [nnodes]
.node:
  cmp byte [rbx + nd_t.nlen], NM_IN
  jbe .next
  call long_size
  mov ecx, eax
  mov rdx, [out_n]
  and edx, BLK - 1
  add ecx, edx
  cmp ecx, BLK
  jbe .fits
  call out_pad
  test eax, eax
  jnz .out
.fits:
  movzx r13d, byte [rbx + nd_t.nlen]
  mov esi, [rbx + nd_t.name]
  add rsi, [a_names + ar_t.base]
.part:
  mov ecx, r13d
  xor edx, edx
  cmp ecx, NM_PART
  jbe .last
  mov ecx, NM_PART
  inc edx                                         ; (CONTINUE: the name goes on)
.last:
  sub r13d, ecx
  lea rdi, [rec]
  mov word [rdi], 'NM'
  lea eax, [rcx + 5]
  mov [rdi + 2], al
  mov byte [rdi + 3], 1
  mov [rdi + 4], dl
  add rdi, 5
  rep movsb
  lea rcx, [rec]
  mov edx, eax
  call out_put
  test eax, eax
  jnz .out
  test r13d, r13d
  jnz .part
.next:
  add rbx, nd_t_size
  dec r12d
  jnz .node
  call out_pad
  test eax, eax
  jnz .out
  mov ecx, [end_pad]
  shl ecx, 11
  call out_zero
.out:
  BACK 32, rbx, rsi, rdi, r12, r13

; ── the volume descriptors, and the image ───────────────────────────────────────────────────────

; DATE17: rdi = the guest's date (r8) as 16 digits and a 0 (UTC), rdi past it.  Clobbers rax, rcx, rdx
%macro DATE17 0.nolist
  mov rax, r8
  shr rax, 40                                     ; the year: 4 digits
  mov ecx, 100
  xor edx, edx
  div ecx
  mov [rsp + 32], edx
  call two_digits
  mov eax, [rsp + 32]
  call two_digits
%assign at_ 32                                    ; month, day, hour, minute, second
%rep 5
  mov rax, r8
  shr rax, at_
  movzx eax, al
  call two_digits
%assign at_ at_ - 8
%endrep
  mov dword [rdi], '00'                           ; hundredths, and the offset from UTC (0)
  add rdi, 3
%endmacro

; two_digits(eax = 0..99): at rdi, which moves past them.  Clobbers rax, rcx, rdx
two_digits:
  xor edx, edx
  mov ecx, 10
  div ecx
  add al, '0'
  add dl, '0'
  mov [rdi], al
  mov [rdi + 1], dl
  add rdi, 2
  ret

; eax = finish(): the volume descriptors, the file's size, and its view in the caller's iso_t.  0, or
; ISOE_*
finish:
  push rbx
  push rsi
  push rdi
  sub rsp, 64
  mov rax, [out_at]                               ; all there?
  add rax, [out_n]
  mov ecx, [total]
  shl rcx, 11
  cmp rax, rcx
  jne .bug
  call out_flush
  test eax, eax
  jnz .out
  mov qword [out_at], 16 * BLK

  ; the primary volume descriptor (ECMA-119 8.4)
  lea rdi, [block]
  mov ecx, BLK / 8
  xor eax, eax
  rep stosq
  lea rbx, [block]
  mov dword [rbx], 1 | ('CD0' << 8)
  mov dword [rbx + 4], '01' | (1 << 16)
  mov al, ' '
  lea rdi, [rbx + 8]                              ; the system's name (none), the volume's
  mov ecx, 64
  rep stosb
  lea rdi, [rbx + 190]                            ; the volume set, publisher, preparer,
  mov ecx, 813 - 190                              ; application, three files: none
  rep stosb
  lea rsi, [s_app]
  lea rdi, [rbx + 574]
  mov ecx, s_app_end - s_app
  rep movsb
  mov rsi, [path_base]                            ; the volume is called what the folder is
.back:
  sub rsi, 2
  cmp rsi, [path_root]
  jbe .label
  cmp word [rsi - 2], '\'
  jne .back
.label:
  lea rdi, [rbx + 40]
  mov ecx, 32
.ch:
  cmp rsi, [path_base]
  jae .labelled
  movzx eax, word [rsi]
  add rsi, 2
  test ah, ah
  jz .narrow
  mov al, '_'
.narrow:
  D_CHAR
  stosb
  dec ecx
  jnz .ch
.labelled:
  mov rdi, rbx
  BOTH 80, [total]
  mov dword [rbx + 120], 0x01000001               ; one volume in the set,
  mov dword [rbx + 124], 0x01000001               ;   this is the first
  mov dword [rbx + 128], 0x00080800               ; 2048 bytes a block, in both byte orders
  BOTH 132, [pt_size]
  mov eax, [pt_l]
  mov [rbx + 140], eax
  mov eax, [pt_m]
  bswap eax
  mov [rbx + 148], eax
  mov rsi, rbx
  mov rbx, [a_nodes + ar_t.base]                  ; the top folder's record: 34 bytes
  lea rdi, [rsi + 156]
  mov byte [rdi], 34
  mov byte [rsp + 40], 0
  lea rcx, [rsp + 40]
  mov edx, 1
  call rec_iso
  mov rbx, rsi
  mov rax, [job]
  mov r8, [rax + iso_t.now]
  lea rdi, [rbx + 813]                            ; made, changed,
  DATE17
  DATE17
  mov al, '0'                                     ; no end to its use,
  mov ecx, 16
  rep stosb
  inc rdi
  mov al, '0'                                     ; no start either
  mov ecx, 16
  rep stosb
  mov byte [rbx + 881], 1
  mov rcx, rbx
  mov edx, BLK
  call out_put
  test eax, eax
  jnz .out

  lea rdi, [block]                                ; the end of the descriptors
  mov ecx, BLK / 8
  xor eax, eax
  rep stosq
  mov dword [block], 255 | ('CD0' << 8)
  mov dword [block + 4], '01' | (1 << 16)
  lea rcx, [block]
  mov edx, BLK
  call out_put
  test eax, eax
  jnz .out
  call out_flush
  test eax, eax
  jnz .out

  ; the file, exactly its size (a file that couldn't be read whole may have left more), mapped
  mov rbx, [job]
  mov edx, [total]
  shl rdx, 11
  mov [rbx + iso_t.size], rdx
  mov rcx, [file]
  xor r8d, r8d
  xor r9d, r9d                                    ; FILE_BEGIN
  call SetFilePointerEx
  test eax, eax
  jz .write
  mov rcx, [file]
  call SetEndOfFile
  test eax, eax
  jz .write
  mov rcx, [file]
  xor edx, edx
  mov r8d, 2                                      ; PAGE_READONLY
  xor r9d, r9d
  mov qword [rsp + 32], 0
  mov qword [rsp + 40], 0
  call CreateFileMappingA
  test rax, rax
  jz .write
  mov rsi, rax
  mov rcx, rax
  mov edx, 4                                      ; FILE_MAP_READ
  xor r8d, r8d
  xor r9d, r9d
  mov qword [rsp + 32], 0
  call MapViewOfFile
  mov rdi, rax
  test rax, rax
  jnz .mapped
  call GetLastError
  mov [rbx + iso_t.err], eax
.mapped:
  mov rcx, rsi                                    ; (the view keeps it)
  call CloseHandle
  mov eax, ISOE_WRITE
  test rdi, rdi
  jz .out
  mov [rbx + iso_t.base], rdi
  mov rax, [file]
  mov [rbx + iso_t.file], rax
  xor eax, eax
.out:
  BACK 64, rbx, rsi, rdi
.write:
  call GetLastError
  mov [rbx + iso_t.err], eax
  mov eax, ISOE_WRITE
  jmp .out
.bug:
  mov eax, ISOE_BUG
  jmp .out
