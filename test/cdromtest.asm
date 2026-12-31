;
; cdromtest.asm - a CD-ROM drive whose disc comes and goes (sys/scsidev.asm), and a folder made a CD
; image (host/iso9660.asm), each without the emulator
;
;   cdromtest                         the drive: SCSI commands in turn, each answer checked (below,
;                                     steps).  Prints each, exits with the number that failed
;   cdromtest FOLDER OUT DATE YEARS   FOLDER's image written to OUT, with DATE (YYYYMMDDhhmmss) as
;                                     the guest's clock, YEARS behind the host's.  Prints what
;                                     iso_build said; exits with its code
;
;  test/cdromtest.py runs both (build.ps1 -Test), and reads the image with a reader of its own.
;
%include "sys.inc"
%include "iso9660.inc"

default rel
bits 64

extern GetStdHandle, WriteFile, ExitProcess, GetCommandLineA, MultiByteToWideChar
extern WideCharToMultiByte
extern os_token, os_dec, os_write_file
extern sdev_attach, sdev_exec, sdev_out_done, sdev_medium, sdev_insert, sdev_eject, sdev_reset, g_sx
global main, irixfix_sniff

DISC_A     equ 4096 * 1024                        ; the discs' bytes
DISC_B     equ 6144 * 1024

; a step: a SCSI command, or something the host does
struc step_t
  .name:    resq 1
  .op:      resd 1                                ; OP_*
  .cdb:     resb 12
  .status:  resb 1                                ; the answer: its status, its sense (then asked for),
  .key:     resb 1                                ;   its length and first byte of data (-1: not
  .asc:     resb 1                                ;   looked at)
  .ascq:    resb 1
  .len:     resd 1
  .first:   resd 1
  .flags:   resd 1                                ; the drive's SDM_* after it
endstruc
OP_CDB     equ 0
OP_IN_A    equ 1                                  ; a disc goes in
OP_IN_B    equ 2
OP_EJECT   equ 3                                  ; the host ejects it: done
OP_REFUSED equ 4                                  ; ... : refused
OP_FORCE   equ 5                                  ; ... whatever the guest says
OP_RESET   equ 6                                  ; the SCSI bus is reset
OP_BLOCKS  equ 7                                  ; MODE SELECT: blocks of 2048 bytes

; STEP op, "name", {cdb}, {status, key, asc, ascq}, length, the drive's flags, first byte
%macro STEP 7
  [section .data]
%%name: db %2, 0
  __?SECT?__
%%at:
  dq %%name
  dd %1
  db %3
  times 12 - ($ - %%at - 12) db 0
  db %4
  dd %5, %7, %6
%endmacro

section .rdata
GOOD_      equ 0
%define OK_ {0, 0, 0, 0}
%define NOTREADY {2, 2, 0x3a, 0}
%define ATTENTION {2, 6, 0x28, 0}
%define PREVENTED {2, 5, 0x53, 2}
%define BADOP {2, 5, 0x20, 0}
%define RANGE {2, 5, 0x21, 0}

align 8
steps:
  ; an empty drive
  STEP OP_CDB, "empty: INQUIRY", {0x12, 0, 0, 0, 36}, OK_, 36, SDM_OUT, 5
  STEP OP_CDB, "empty: READ CAPACITY", {0x25}, NOTREADY, 0, SDM_OUT, -1
  STEP OP_CDB, "empty: TEST UNIT READY", {0x00}, NOTREADY, 0, SDM_OUT | SDM_SEEN, -1
  STEP OP_CDB, "empty: READ(6)", {0x08, 0, 0, 0, 1}, NOTREADY, 0, SDM_OUT | SDM_SEEN, -1
  STEP OP_CDB, "empty: READ(10)", {0x28, 0, 0, 0, 0, 0, 0, 0, 1}, NOTREADY, 0, SDM_OUT | SDM_SEEN, -1
  STEP OP_CDB, "empty: READ TOC", {0x43, 2, 0, 0, 0, 0, 0, 0, 12}, NOTREADY, 0, SDM_OUT | SDM_SEEN, -1
  STEP OP_CDB, "empty: READ HEADER", {0x44, 0, 0, 0, 0, 0, 0, 0, 8}, NOTREADY, 0, SDM_OUT | SDM_SEEN, -1
  STEP OP_CDB, "empty: MODE SENSE", {0x1a, 0, 1, 0, 24}, OK_, 24, SDM_OUT | SDM_SEEN, 23
  STEP OP_CDB, "empty: start", {0x1b, 0, 0, 0, 1}, NOTREADY, 0, SDM_OUT | SDM_SEEN, -1
  STEP OP_CDB, "empty: stop", {0x1b, 0, 0, 0, 0}, OK_, 0, SDM_OUT | SDM_SEEN, -1
  STEP OP_CDB, "empty: eject", {0x1b, 1, 0, 0, 2}, OK_, 0, SDM_OUT | SDM_SEEN, -1
  STEP OP_CDB, "empty: C9h", {0xc9}, OK_, 0, SDM_OUT | SDM_SEEN, -1
  STEP OP_CDB, "empty: C7h", {0xc7}, BADOP, 0, SDM_OUT | SDM_SEEN, -1
  STEP OP_EJECT, "empty: the host ejects", {0}, OK_, 0, SDM_OUT | SDM_SEEN, -1
  ; a disc goes in: one unit attention, for the first command but INQUIRY and REQUEST SENSE
  STEP OP_IN_A, "a disc goes in", {0}, OK_, 0, SDM_NEW, -1
  STEP OP_CDB, "new: INQUIRY", {0x12, 0, 0, 0, 36}, OK_, 36, SDM_NEW, 5
  STEP OP_CDB, "new: REQUEST SENSE", {0x03, 0, 0, 0, 18}, OK_, 18, SDM_NEW, 0x70
  STEP OP_CDB, "new: TEST UNIT READY", {0x00}, ATTENTION, 0, 0, -1
  STEP OP_CDB, "in: TEST UNIT READY", {0x00}, OK_, 0, 0, -1
  STEP OP_CDB, "in: READ CAPACITY", {0x25}, OK_, 8, 0, 0
  STEP OP_CDB, "in: READ(6), block 5", {0x08, 0, 0, 5, 1}, OK_, 512, 0, 0xa5
  STEP OP_CDB, "in: READ(10), the last block", {0x28, 0, 0, 0, 0x1f, 0xff, 0, 0, 1}, OK_, 512, 0, 0xa5
  STEP OP_CDB, "in: READ(10), past it", {0x28, 0, 0, 0, 0x20, 0, 0, 0, 1}, RANGE, 0, 0, -1
  STEP OP_CDB, "in: READ TOC", {0x43, 2, 0, 0, 0, 0, 0, 0, 12}, OK_, 12, 0, 0
  STEP OP_CDB, "in: READ HEADER", {0x44, 0, 0, 0, 0, 16, 0, 0, 8}, OK_, 8, 0, 1
  STEP OP_CDB, "in: READ HEADER, past it", {0x44, 0, 0, 0, 0x20, 0, 0, 0, 8}, RANGE, 0, 0, -1
  ; the guest keeps it in
  STEP OP_CDB, "in: PREVENT", {0x1e, 0, 0, 0, 1}, OK_, 0, SDM_LOCK, -1
  STEP OP_CDB, "locked: eject", {0x1b, 1, 0, 0, 2}, PREVENTED, 0, SDM_LOCK, -1
  STEP OP_CDB, "locked: C4h", {0xc4, 1}, PREVENTED, 0, SDM_LOCK, -1
  STEP OP_REFUSED, "locked: the host ejects", {0}, OK_, 0, SDM_LOCK, -1
  STEP OP_CDB, "locked: TEST UNIT READY", {0x00}, OK_, 0, SDM_LOCK, -1
  STEP OP_CDB, "locked: ALLOW", {0x1e, 0, 0, 0, 0}, OK_, 0, 0, -1
  ; a reset of the bus ends that, and blocks of 2048 bytes
  STEP OP_CDB, "in: PREVENT", {0x1e, 0, 0, 0, 1}, OK_, 0, SDM_LOCK, -1
  STEP OP_BLOCKS, "in: MODE SELECT, blocks of 2048 bytes", {0}, OK_, 0, SDM_LOCK, -1
  STEP OP_CDB, "in: READ(6), one of them", {0x08, 0, 0, 5, 1}, OK_, 2048, SDM_LOCK, 0xa5
  STEP OP_RESET, "locked: the bus is reset", {0}, OK_, 0, 0, -1
  STEP OP_CDB, "in: READ(6), a block of 512", {0x08, 0, 0, 5, 1}, OK_, 512, 0, 0xa5
  ; it goes out, and another one in
  STEP OP_CDB, "in: eject", {0x1b, 1, 0, 0, 2}, OK_, 0, SDM_OUT, -1
  STEP OP_CDB, "ejected: TEST UNIT READY", {0x00}, NOTREADY, 0, SDM_OUT | SDM_SEEN, -1
  STEP OP_IN_B, "another disc goes in", {0}, OK_, 0, SDM_NEW, -1
  STEP OP_CDB, "new: C9h", {0xc9}, ATTENTION, 0, 0, -1
  STEP OP_CDB, "in: TEST UNIT READY", {0x00}, OK_, 0, 0, -1
  STEP OP_CDB, "in: READ(10), past the first disc's end", {0x28, 0, 0, 0, 0x2f, 0xff, 0, 0, 1}, OK_, 512, 0, 0x5a
  STEP OP_CDB, "in: C4h", {0xc4, 1}, OK_, 0, SDM_OUT, -1
  STEP OP_IN_A, "a disc goes in", {0}, OK_, 0, SDM_NEW, -1
  STEP OP_EJECT, "new: the host ejects", {0}, OK_, 0, SDM_OUT, -1
  STEP OP_CDB, "empty: TEST UNIT READY", {0x00}, NOTREADY, 0, SDM_OUT | SDM_SEEN, -1
  STEP OP_IN_A, "a disc goes in", {0}, OK_, 0, SDM_NEW, -1
  STEP OP_CDB, "new: PREVENT", {0x1e, 0, 0, 0, 1}, ATTENTION, 0, 0, -1
  STEP OP_CDB, "in: PREVENT", {0x1e, 0, 0, 0, 1}, OK_, 0, SDM_LOCK, -1
  STEP OP_FORCE, "locked: the host ejects it anyway", {0}, OK_, 0, SDM_OUT, -1
  STEP OP_CDB, "empty: READ(6)", {0x08, 0, 0, 0, 1}, NOTREADY, 0, SDM_OUT, -1
steps_end:

s_ok:      db "ok      ", 0
s_bad:     db "FAILED  ", 0
s_got:     db ": status/sense/length/first/drive ", 0
s_want:    db ", wanted ", 0
s_all:     db "cdromtest: the drive: ", 0
s_failed:  db " steps failed", 13, 10, 0
s_nl:      db 13, 10, 0
s_iso:     db "iso ", 0
s_err:     db " err ", 0
s_size:    db " size ", 0
s_files:   db " files ", 0
s_dirs:    db " dirs ", 0
s_left:    db " left ", 0
s_first:   db " first ", 0
s_nowrite: db "cdromtest: can't write the image", 13, 10, 0

section .bss
alignb 64
iso:       resb iso_t_size
wide:      resw 4096
narrow:    resb 4096
written:   resq 1
got:       resd 5                                 ; a step's answer, and what it should be (do_step)
want:      resd 5
outh:      resq 1
discs:     resb DISC_B * 2                        ; A from 0, B from DISC_B

section .text

; void irixfix_sniff(u8 *, u32): (sys/irixfix.asm's: not here)
irixfix_sniff:
  ret

; say(rcx = a string)
say:
  push rbx
  push rsi
  sub rsp, 56
  mov rsi, rcx
  xor ebx, ebx
.len:
  cmp byte [rsi + rbx], 0
  je .have
  inc ebx
  jmp .len
.have:
  mov rcx, [outh]
  test rcx, rcx
  jnz .h
  mov ecx, -11
  call GetStdHandle
  mov [outh], rax
  mov rcx, rax
.h:
  mov rdx, rsi
  mov r8d, ebx
  lea r9, [written]
  mov qword [rsp + 32], 0
  call WriteFile
  add rsp, 56
  pop rsi
  pop rbx
  ret

; say_num(rcx = u64, edx = base 10 or 16)
say_num:
  push rbx
  sub rsp, 64
  mov rax, rcx
  mov ecx, edx
  lea rbx, [rsp + 63]
  mov byte [rbx], 0
.d:
  xor edx, edx
  div rcx
  add dl, '0'
  cmp dl, '9'
  jbe .dig
  add dl, 'a' - '9' - 1
.dig:
  dec rbx
  mov [rbx], dl
  test rax, rax
  jnz .d
  mov rcx, rbx
  call say
  add rsp, 64
  pop rbx
  ret

; say_five(rsi = 5 u32): as hex
say_five:
  push rbx
  sub rsp, 32
  xor ebx, ebx
.n:
  mov ecx, [rsi + rbx*4]
  mov edx, 16
  call say_num
  lea rcx, [.slash]
  call say
  inc ebx
  cmp ebx, 5
  jb .n
  add rsp, 32
  pop rbx
  ret
.slash: db "/", 0

main:
  sub rsp, 72
  call GetCommandLineA
  mov rbx, rax
  call os_token                                   ; (the program)
  call os_token
  test rax, rax
  jnz .image

  ; ── the drive ──
  lea rdi, [discs]
  mov eax, 0xa5
  mov ecx, DISC_B
  rep stosb
  mov eax, 0x5a
  mov ecx, DISC_B
  rep stosb
  xor ecx, ecx                                    ; controller 0, target 4: a CD-ROM drive, empty
  mov edx, 4
  mov r8d, 2
  xor r9d, r9d
  mov qword [rsp + 32], 0
  call sdev_attach
  lea r12, [steps]
  xor r13d, r13d
.step:
  call do_step
  add r13d, eax
  add r12, step_t_size
  lea rax, [steps_end]
  cmp r12, rax
  jb .step
  lea rcx, [s_all]
  call say
  mov ecx, r13d
  mov edx, 10
  call say_num
  lea rcx, [s_failed]
  call say
  mov ecx, r13d
  call ExitProcess

  ; ── an image: FOLDER OUT DATE YEARS ──
.image:
  xor ecx, ecx                                    ; CP_ACP
  xor edx, edx
  mov r8, rax
  mov r9d, -1
  lea rax, [wide]
  mov [rsp + 32], rax
  mov qword [rsp + 40], 4096
  call MultiByteToWideChar
  call os_token
  mov r12, rax                                    ; OUT
  call os_token
  mov rsi, rax                                    ; DATE: rtc_date's form
  xor edi, edi
  mov ecx, 4
  call .digits
  mov r13d, 5
.part:
  mov ecx, 2
  call .digits
  dec r13d
  jnz .part
  mov [iso + iso_t.now], rdi
  call os_token
  mov rcx, rax
  call os_dec
  mov [iso + iso_t.years], eax
  lea rcx, [wide]
  lea rdx, [iso]
  call iso_build
  mov ebx, eax
  lea rcx, [s_iso]
  call say
  mov ecx, ebx
  mov edx, 10
  call say_num
%macro FIELD_ 2
  lea rcx, [%1]
  call say
  mov ecx, [iso + iso_t.%2]
  mov edx, 10
  call say_num
%endmacro
  FIELD_ s_err, err
  FIELD_ s_size, size
  FIELD_ s_files, nfiles
  FIELD_ s_dirs, ndirs
  FIELD_ s_left, nleft
  cmp word [iso + iso_t.left], 0
  je .nofirst
  lea rcx, [s_first]
  call say
  mov ecx, 65001                                  ; CP_UTF8
  xor edx, edx
  lea r8, [iso + iso_t.left]
  mov r9d, -1
  lea rax, [narrow]
  mov [rsp + 32], rax
  mov qword [rsp + 40], 4096
  mov qword [rsp + 48], 0
  mov qword [rsp + 56], 0
  call WideCharToMultiByte
  lea rcx, [narrow]
  call say
.nofirst:
  lea rcx, [s_nl]
  call say
  test ebx, ebx
  jnz .end
  mov rcx, r12
  mov rdx, [iso + iso_t.base]
  mov r8, [iso + iso_t.size]
  call os_write_file
  test eax, eax
  jnz .written
  lea rcx, [s_nowrite]
  call say
  mov ebx, 100
.written:
  mov rcx, [iso + iso_t.base]
  mov rdx, [iso + iso_t.file]
  call iso_free
.end:
  mov ecx, ebx
  call ExitProcess

.digits:                                          ; rdi << 8 (16) | ecx digits from rsi
  xor eax, eax
.dg:
  movzx edx, byte [rsi]
  inc rsi
  imul eax, eax, 10
  lea eax, [rax + rdx - '0']
  dec ecx
  jnz .dg
  shl rdi, 8
  or rdi, rax
  ret

; eax = do_step(r12 = step_t): 0, or 1: not as it should be.  got: status, sense (key << 16 | asc <<
; 8 | ascq), length, first byte (-1: not looked at), the drive's flags
do_step:
  push rbx
  push rsi
  push rdi
  sub rsp, 64
  xor eax, eax
  mov [got + 0], eax
  mov [got + 4], eax
  mov [got + 8], eax
  mov dword [got + 12], -1
  mov eax, [r12 + step_t.op]
  cmp eax, OP_CDB
  je .cdb
  xor ecx, ecx
  mov edx, 4
  cmp eax, OP_IN_A
  je .in_a
  cmp eax, OP_IN_B
  je .in_b
  cmp eax, OP_RESET
  je .reset
  cmp eax, OP_BLOCKS
  je .blocks
  xor r8d, r8d                                    ; eject: refused or not
  cmp eax, OP_FORCE
  sete r8b
  call sdev_eject
  xor ecx, ecx
  cmp dword [r12 + step_t.op], OP_REFUSED
  sete cl
  xor eax, ecx
  mov [got + 0], eax                              ; (0: as it should be)
  jmp .flags
.in_a:
  lea r8, [discs]
  mov r9d, DISC_A
  call sdev_insert
  jmp .flags
.in_b:
  lea r8, [discs + DISC_B]
  mov r9d, DISC_B
  call sdev_insert
  jmp .flags
.reset:
  call sdev_reset
  jmp .flags
.blocks:
  mov dword [rsp + 40], 0x00000015                ; MODE SELECT, 12 bytes
  mov dword [rsp + 44], 12
  xor r8d, r8d
  lea r9, [rsp + 40]
  call sdev_exec
  mov eax, [g_sx + 0]
  mov [got + 0], eax
  mov rdx, [g_sx + 16]                            ; a header, and a block descriptor
  mov dword [rdx], 0x08000000
  mov dword [rdx + 4], 0
  mov dword [rdx + 8], 0x00080000                 ; (2048)
  xor ecx, ecx
  mov edx, 4
  mov r8d, 12
  call sdev_out_done
  jmp .flags
.cdb:
  xor ecx, ecx
  mov edx, 4
  xor r8d, r8d
  lea r9, [r12 + step_t.cdb]
  call sdev_exec
  mov eax, [g_sx + 0]
  mov [got + 0], eax
  cmp dword [g_sx + 4], 0
  je .nodata
  mov eax, [g_sx + 8]
  mov [got + 8], eax
  cmp dword [r12 + step_t.first], -1
  je .nodata
  mov rax, [g_sx + 16]
  movzx eax, byte [rax]
  mov [got + 12], eax
.nodata:
  cmp dword [got + 0], 0
  je .flags
  mov dword [rsp + 40], 0x00000003                ; REQUEST SENSE
  mov dword [rsp + 44], 18
  xor ecx, ecx
  mov edx, 4
  xor r8d, r8d
  lea r9, [rsp + 40]
  call sdev_exec
  mov rdx, [g_sx + 16]
  movzx eax, byte [rdx + 2]
  shl eax, 8
  mov al, [rdx + 12]
  shl eax, 8
  mov al, [rdx + 13]
  mov [got + 4], eax
.flags:
  xor ecx, ecx
  mov edx, 4
  call sdev_medium
  mov [got + 16], eax
  ; what it should be, in the same form
  movzx eax, byte [r12 + step_t.status]
  mov [want + 0], eax
  movzx eax, byte [r12 + step_t.key]
  shl eax, 8
  mov al, [r12 + step_t.asc]
  shl eax, 8
  mov al, [r12 + step_t.ascq]
  mov [want + 4], eax
  mov eax, [r12 + step_t.len]
  mov [want + 8], eax
  mov eax, [r12 + step_t.first]
  mov [want + 12], eax
  mov eax, [r12 + step_t.flags]
  mov [want + 16], eax
  xor ebx, ebx
  xor ecx, ecx
  lea rdx, [got]
  lea r8, [want]
.cmp:
  mov eax, [rdx + rcx*4]
  cmp eax, [r8 + rcx*4]
  je .same
  mov ebx, 1
.same:
  inc ecx
  cmp ecx, 5
  jb .cmp
  lea rcx, [s_ok]
  test ebx, ebx
  jz .say
  lea rcx, [s_bad]
.say:
  call say
  mov rcx, [r12 + step_t.name]
  call say
  test ebx, ebx
  jz .line
  lea rcx, [s_got]
  call say
  lea rsi, [got]
  call say_five
  lea rcx, [s_want]
  call say
  lea rsi, [want]
  call say_five
.line:
  lea rcx, [s_nl]
  call say
  mov eax, ebx
  add rsp, 64
  pop rdi
  pop rsi
  pop rbx
  ret
