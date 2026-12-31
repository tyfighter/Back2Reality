;
; proms.asm - the files with the PROMs of SGI's boards: which one is which, what each machine needs, their page
;
; ════════════════════════════════════════════════════════════════════════════════════════════════
;  A machine starts from the PROMs on its boards.  They are SGI's, so they don't come with B2R: people
;  bring them, as files with any names.  B2R tells by their contents which they are (known), and
;  keeps copies under names of its own in the library's folder PROMs.  Files under those names in the
;  folder roms, beside b2r.exe or beside its folder, do as well.
; ════════════════════════════════════════════════════════════════════════════════════════════════
;

%include "app.inc"
%include "ptrs.inc"                               ; (sys/: ADDRS, NUMS)

global proms_need, proms_find, proms_place, proms_lack, proms_look, proms_take, proms_drop, proms_none, proms_paint, proms_said
global do_ADDPROMS

extern CopyFileW
extern dlg_pick, dlg_error                        ; (host/dialog.asm)
extern os_vfree                                   ; (sys/osutil.asm)
extern lib_make                                   ; (machine.asm)

HASHED     equ 64 << 10                           ; so many of a file's first bytes tell which one it is
LARGEST    equ 4 << 20                            ; no PROM file is as large as that
LOOK_MS    equ 500                                ; so long what was found where is believed
GE_MAGIC   equ 0x11ee                             ; the first word of a file for the GEs' EEPROMs,
GE8_PROTO  equ 12                                 ;   and its byte 15
GE10_PROTO equ 13
DP_FILES   equ 2                                  ; dlg_pick's

struc known_t
  .file:   resq 1                                 ; its name in our folder
  .part:   resq 1                                 ; SGI's number for it, or what else it is known by
  .size:   resq 1
  .proto:  resq 1                                 ; the GEs' files: these are known by it
endstruc

section .rdata$z rdata align=2
section .rdata
align 8, db 0
%assign P_N 0
%macro PROM 6                                     ; name, file, part, size, protocol, hash
  P_%1 equ P_N
  %assign P_N P_N + 1
%%e: ADDRS
  ADDRS %%file, %%part
  NUMS %4, %5
  FITS %%e, known_t_size
  dq %6
  WSTR %%file, %2
  WSTR %%part, %3
%endmacro
known:     ADDRS
hashes:                                           ; the others are known by these: FNV-1a, 64 bits, of the first HASHED bytes
  PROM IP15, "ip15prom.070-040x-008.bin",    "070-040x-008", 131072,  0, 0x52e662e709877d01
  PROM IP17, "ip17prom.070-081x-005.bin",    "070-081x-005", 1048576, 0, 0x61a680cfaf5dce45
  PROM E17,  "ip17e2prom.070-1200-001.bin",  "070-1200-001", 2048,    0, 0x19d1357a98120ec9
  PROM IP19, "ip19prom.070-1122-011.bin",    "070-1122-011", 131072,  0, 0x25c25fab6b40f8bf
  PROM E19,  "ip19e2prom.070-1121-002.bin",  "070-1121-002", 2048,    0, 0x58e7920bc67c555b
  PROM IP25, "ip25prom.070-1466-001.bin",    "070-1466-001", 262144,  0, 0x01377bf58a289504
  PROM IO3,  "io3bprom.070-035x-010.bin",    "070-035x-010", 262144,  0, 0x750cfeddba58c2ca
  PROM IO4,  "io4prom.bin",                  "io4prom.bin",  1035936, 0, 0x88d43775fcb0d61e
  PROM GE8,  "GE8prom.u",                    "GE8prom.u",    0, GE8_PROTO, 0
  PROM GE10, "GE10prom.u",                   "GE10prom.u",   0, GE10_PROTO, 0
NO equ 0xff
; what each kind of machine needs, by PROM_*
kinds:
  db P_IP15, NO,    P_IO3, P_GE8
  db P_IP17, P_E17, P_IO3, P_GE8
  db P_IP19, P_E19, P_IO4, P_GE10
  db P_IP25, NO,    P_IO4, P_GE10
KINDS equ ($ - kinds) / PROM_KINDS
align 8, db 0
kind_names: ADDRS w_power, w_crimson, w_onyx4, w_onyx10
kind_pics:  dd PIC_POWER, PIC_CRIMSON, PIC_ONYX, PIC_ONYX
uses:       ADDRS w_boot, w_conf, w_io, w_ge
lacks:      ADDRS w_one, w_two, w_three, w_allgone
WSTR w_power,   "POWER Series"
WSTR w_crimson, "Crimson"
WSTR w_onyx4,   "Onyx R4400"
WSTR w_onyx10,  "Onyx R10000"
WSTR w_boot,    "Processor board"
WSTR w_conf,    "Configuration"
WSTR w_io,      "I/O board"
WSTR w_ge,      "Graphics"
WSTR w_one,     "One missing"
WSTR w_two,     "Two missing"
WSTR w_three,   "Three missing"
WSTR w_allgone, "All missing"
WSTR w_folder,  "PROMs"
WSTR w_roms,    "roms"
WSTR w_uproms,  "..\roms"
WSTR w_all,     "*"
WSTR w_about,   "Each machine starts from the PROMs on its boards. They are SGI's, so they don't come with B2R. Drop yours here, in any order: B2R recognizes them by their contents."
s_shell32: db "shell32.dll", 0
s_query:   db "DragQueryFileW", 0
s_finish:  db "DragFinish", 0

section .bss
alignb 16
BOXES page, head, row, text, card, line, cell, part
alignb 8
looked:    resq 1                                 ; when that was (GetTickCount64)
found:     resb 16                                ; where each is: 1, 2, 3 (place_of), 0: nowhere
took:      resd 1                                 ; of the files that were just added: ours,
odd:       resd 1                                 ;   others,
refused:   resd 1                                 ;   Windows' error if one couldn't be copied,
odd_name:  resw PATHS                             ;   and one of those's name
said:      resw 512                               ; what the page says of them
place:     resw PATHS + 16                        ; place_of's
found_at:  resb 592                               ; a WIN32_FIND_DATAW

section .text

; ── which there are ───────────────────────────────────────────────────────────────────────────
; kind_of(ecx = MODEL_*) -> eax = its place in kinds
kind_of:
  xor eax, eax
  sub ecx, MODEL_CRIMSON - 1
  cmovg eax, ecx
  ret

; which(ecx = MODEL_*, edx = PROM_*) -> eax = P_*, or NO
which:
  call kind_of
  imul eax, eax, PROM_KINDS
  add eax, edx
  lea rcx, [kinds]
  movzx eax, byte [rcx + rax]
  ret

; proms_need(ecx = MODEL_*, edx = PROM_*) -> rax = what that is, rdx = SGI's number; rax = 0: the machine has none of the kind
proms_need:
  mov r8d, edx
  call which
  xor edx, edx
  cmp eax, NO
  je .none
  imul eax, eax, known_t_size
  lea rcx, [known]
  mov rdx, [rcx + rax + known_t.part]
  lea rcx, [uses]
  mov rax, [rcx + r8 * 8]
  ret
.none:
  xor eax, eax
  ret

; place_of(ecx = P_*, edx = 1: in the library, 2: beside b2r.exe, 3: beside its folder) -> rax = place, the path there
FN place_of, 32, rbx, rsi
  imul ecx, ecx, known_t_size
  lea rbx, [known]
  mov rbx, [rbx + rcx + known_t.file]
  mov esi, edx
  cmp edx, 1
  jne .exe
  lea rcx, [place]
  lea rdx, [lib_dir]
  lea r8, [w_folder]
  call path_join
  jmp .file
.exe:
  xor ecx, ecx
  lea rdx, [place]
  mov r8d, PATHS
  call GetModuleFileNameW
  lea rcx, [place]
  call w_file                                     ; its name is taken off
  mov word [rax], 0
  lea r8, [w_roms]
  lea rax, [w_uproms]
  cmp esi, 3
  cmove r8, rax
  lea rcx, [place]
  lea rdx, [place]
  call path_join
.file:
  lea rcx, [place]
  lea rdx, [place]
  mov r8, rbx
  call path_join
  lea rax, [place]
FNEND

; proms_look(): where each file is, unless that was looked up just now
FN proms_look, 32, rbx, rsi
  call GetTickCount64
  mov rcx, rax
  sub rcx, [looked]
  cmp rcx, LOOK_MS
  jb .out
  mov [looked], rax
  xor ebx, ebx
.prom:
  mov esi, 1
.place:
  mov ecx, ebx
  mov edx, esi
  call place_of
  mov rcx, rax
  call file_there
  cmp eax, 1
  je .found
  inc esi
  cmp esi, 3
  jbe .place
  xor esi, esi
.found:
  lea rcx, [found]
  mov [rcx + rbx], sil
  inc ebx
  cmp ebx, P_N
  jb .prom
.out:
FNEND

; proms_find(ecx = MODEL_*, edx = PROM_*) -> rax = that file's path, or 0: it is missing, or not needed
FN proms_find, 32, rbx
  call which
  mov ebx, eax
  cmp eax, NO
  je .none
  call proms_look
  lea rcx, [found]
  movzx edx, byte [rcx + rbx]
  test edx, edx
  jz .none
  mov ecx, ebx
  call place_of
  OUT
.none:
  xor eax, eax
FNEND

; proms_place(ecx = MODEL_*, edx = PROM_*) -> rax = the path in the library that the file has once it is added, or 0: the
; machine has none of the kind
FN proms_place, 32
  call which
  mov ecx, eax
  xor eax, eax
  cmp ecx, NO
  je .out
  mov edx, 1
  call place_of
.out:
FNEND

; proms_lack(ecx = MODEL_*) -> eax = how many of its files are missing
FN proms_lack, 32, rbx, rsi, rdi
  mov esi, ecx
  call proms_look
  xor ebx, ebx
  xor edi, edi
.kind:
  mov ecx, esi
  mov edx, ebx
  call which
  cmp eax, NO
  je .next
  lea rcx, [found]
  cmp byte [rcx + rax], 0
  jne .next
  inc edi
.next:
  inc ebx
  cmp ebx, PROM_KINDS
  jb .kind
  mov eax, edi
FNEND

; ── new ones ──────────────────────────────────────────────────────────────────────────────────
; tell(rcx = a file's bytes, edx = how many) -> eax = P_*, or NO
tell:
  mov eax, [rcx]
  bswap eax
  cmp eax, GE_MAGIC
  jne .hash
  movzx r8d, byte [rcx + 15]
  xor eax, eax
  lea r9, [known]
.ge:
  cmp dword [r9 + known_t.proto], r8d
  je .out
  add r9, known_t_size
  inc eax
  cmp eax, P_N
  jb .ge
  jmp .no
.hash:
  mov r8, 0xcbf29ce484222325
  mov r10, 0x100000001b3
  mov eax, HASHED
  cmp eax, edx
  cmova eax, edx
.byte:
  movzx r9d, byte [rcx]
  inc rcx
  xor r8, r9
  imul r8, r10
  dec eax
  jnz .byte
  lea r9, [known]
  lea r10, [hashes]
.one:                                             ; (eax = 0)
  cmp [r9 + known_t.size], edx
  jne .next
  cmp [r10 + rax * 8], r8
  je .out
.next:
  add r9, known_t_size
  inc eax
  cmp eax, P_N
  jb .one
.no:
  mov eax, NO
.out:
  ret

; proms_take(rcx = a file) -> eax = 1: it is one of them, and in the library now
FN proms_take, 32, rbx, rsi, rdi
  mov rbx, rcx
  call file_bytes
  cmp rax, 2048
  jl .no
  cmp rax, LARGEST
  jg .no
  mov rcx, rbx
  call file_read
  test rax, rax
  jz .no
  mov rsi, rax
  mov rcx, rax
  call tell
  mov edi, eax
  mov rcx, rsi
  call os_vfree
  cmp edi, NO
  je .no
  call lib_make
  lea rcx, [place]
  lea rdx, [lib_dir]
  lea r8, [w_folder]
  call path_join
  lea rcx, [place]
  xor edx, edx
  call CreateDirectoryW
  mov ecx, edi
  mov edx, 1
  call place_of
  mov rcx, rax
  call file_there
  test eax, eax
  jnz .have
  mov rcx, rbx
  lea rdx, [place]
  xor r8d, r8d
  call CopyFileW
  test eax, eax
  jnz .have
  call GetLastError
  mov [refused], eax
  jmp .no
.have:
  and qword [looked], 0
  mov eax, 1
  OUT
.no:
  xor eax, eax
FNEND

; take(rcx = a path that was dropped or chosen): a file, or a folder with files; counted in took and odd
FN take, 32 + 2 * PATHS + 16, rbx, rsi
%define INSIDE rsp + 32
  mov rbx, rcx
  call file_there
  cmp eax, 2
  je .folder
  mov rcx, rbx
  call proms_take
  test eax, eax
  jz .odd
  inc dword [took]
  OUT
.odd:
  inc dword [odd]
  mov rcx, rbx
  call w_file
  lea rcx, [odd_name]
  mov rdx, rax
  mov r8d, PATHS
  call w_copy
  OUT
.folder:
  lea rcx, [INSIDE]
  mov rdx, rbx
  lea r8, [w_all]
  call path_join
  lea rcx, [INSIDE]
  lea rdx, [found_at]
  call FindFirstFileW
  mov rsi, rax
  cmp rax, -1
  je .out
.file:
  test dword [found_at], 0x10                     ; (a folder in it: not looked into)
  jnz .next
  lea rcx, [INSIDE]
  mov rdx, rbx
  lea r8, [found_at + 44]                         ; cFileName
  call path_join
  lea rcx, [INSIDE]
  call proms_take
  add [took], eax
.next:
  mov rcx, rsi
  lea rdx, [found_at]
  call FindNextFileW
  test eax, eax
  jnz .file
  mov rcx, rsi
  call FindClose
.out:
FNEND

taken_start:
  and qword [took], 0                             ; (and odd)
  and dword [refused], 0
  ret

; taken(): the page is in front, and says what became of the files
FN taken, 32
  S_NEW
  cmp dword [refused], 0
  jne .refused
  mov eax, [took]
  test eax, eax
  jz .none
  cmp eax, 1
  je .one
  S_NUM [took]
  S_ADD " files added."
  jmp .others
.one:
  S_ADD "One file added."
  jmp .others
.none:
  cmp dword [odd], 0
  jne .others
  S_ADD "There is no PROM file in that folder that B2R knows."
.others:
  cmp dword [odd], 0
  je .said
  cmp dword [took], 0
  je .odd
  S_ADD " "
.odd:
  cmp dword [odd], 1
  jne .odds
  lea rax, [odd_name]
  S_ADD rax
  S_ADD " isn't a PROM file that B2R knows."
  jmp .said
.odds:
  S_NUM [odd]
  S_ADD " files aren't PROMs that B2R knows, such as "
  lea rax, [odd_name]
  S_ADD rax
  S_ADD "."
  jmp .said
.refused:                                         ; (the library's folder can't be made, or written into)
  S_ADD "The files can't be copied into the library: "
  mov ecx, [refused]
  lea rdx, [place]                                ; (nobody needs it any more)
  call dlg_error
  S_ADD rax
.said:
  S_END
  lea rcx, [said]
  mov rdx, rax
  mov r8d, 512
  call w_copy
  mov dword [lib_view], LIB_PROMS
  call lib_front
  call fr_all_dirty
FNEND

proms_said:                                       ; (the page is opened anew: nothing to say)
  mov word [said], 0
  ret

; proms_drop(rdx = an HDROP): files were dropped on one of our windows
FN proms_drop, 32 + 2 * PATHS + 16, rbx, rsi, rdi, r12
%define DROPPED rsp + 32
  mov rbx, rdx
  lea rcx, [s_shell32]
  call LoadLibraryA
  mov rdi, rax
  mov rcx, rax
  lea rdx, [s_query]
  call GetProcAddress
  mov rsi, rax
  test rax, rax
  jz .out
  call taken_start
  xor r12d, r12d
.file:
  mov rcx, rbx
  mov edx, r12d
  lea r8, [DROPPED]
  mov r9d, PATHS
  call rsi
  test eax, eax
  jz .all
  lea rcx, [DROPPED]
  call take
  inc r12d
  jmp .file
.all:
  mov rcx, rdi
  lea rdx, [s_finish]
  call GetProcAddress
  test rax, rax
  jz .said
  mov rcx, rbx
  call rax
.said:
  call taken
.out:
FNEND

; do_ADDPROMS(rcx = frame): they are asked for
FN do_ADDPROMS, 32, rbx, rsi
  mov rcx, [rcx + frame_t.hwnd]
  mov edx, DP_FILES
  LEAW r8, "Add PROM files"
  call dlg_pick
  mov rbx, rax
  test rax, rax
  jz .out
  mov rsi, rax
  call taken_start
.file:
  cmp word [rsi], 0
  je .all
  mov rcx, rsi
  call take
.end:                                             ; (the next one is behind this one's end)
  lodsw
  test ax, ax
  jnz .end
  jmp .file
.all:
  mov rcx, rbx
  call os_vfree
  call taken
.out:
FNEND

; ── in words, and the page ────────────────────────────────────────────────────────────────────
; proms_none() -> rax = what there is of them, for a library without machines
FN proms_none, 32, rbx, rsi, rdi
  xor ebx, ebx
  xor esi, esi                                    ; how many machines have all
  S_NEW
.kind:
  lea ecx, [rbx + MODEL_CRIMSON - 1]
  call proms_lack
  test eax, eax
  jnz .next
  test esi, esi
  jnz .more
  S_ADD "PROM files: ready for the "
  jmp .name
.more:
  S_ADD ", "
.name:
  lea rcx, [kind_names]
  mov rcx, [rcx + rbx * 8]
  call s_add
  inc esi
.next:
  inc ebx
  cmp ebx, KINDS
  jb .kind
  test esi, esi
  jnz .end
  xor ebx, ebx                                    ; none has: how many files are there?
.prom:
  lea rcx, [found]
  cmp byte [rcx + rbx], 0
  setne al
  movzx eax, al
  add esi, eax
  inc ebx
  cmp ebx, P_N
  jb .prom
  test esi, esi
  jz .nothing
  S_ADD "PROM files: "
  S_NUM esi
  S_ADD " so far, not enough for a machine yet"
  jmp .end
.nothing:
  S_ADD "No PROM files yet"
.end:
  S_END
FNEND

; proms_paint(rcx = box_t): the page
FN proms_paint, 32 + 16, rbx, rsi, rdi, r12, r13
  BOXCOPY page, rcx
  call proms_look
  lea rcx, [page]
  xor edx, edx
  call sc_begin
  PAD page, page, 32, 0
  SKIP t, page, 26
  CUT t, head, page, 34
  MIDDLE row, head, 0, 34
  CUTBUTTON r, row, "Add files", IC_PLUS | K_ACC, ID(ADDPROMS, 0)
  TEXT head, T_H26, C_TX, "PROM files"
  SKIP t, page, 4
  BOXCOPY text, page                              ; what this is about, at most 620 wide
  PX eax, 620
  add eax, [text + box_t.l]
  cmp eax, [text + box_t.r]
  cmovg eax, [text + box_t.r]
  mov [text + box_t.r], eax
  sub eax, [text + box_t.l]
  mov r8d, eax
  lea rcx, [w_about]
  mov edx, T_BODY
  call tx_height
  mov ebx, eax
  lea rax, [w_about]
  TEXT text, T_BODY | T_WRAP, C_TX2, rax
  CUTP t, line, page, ebx
  cmp word [said], 0                              ; what became of the files that were added
  je .card
  SKIP t, page, 12
  CUT t, line, page, 20
  CUT l, cell, line, 18
  ICON_IN cell, IC_INFO, 18, C_TX
  SKIP l, line, 8
  lea rax, [said]
  TEXT line, T_BODY, C_TX, rax
.card:
  SKIP t, page, 20
  xor ebx, ebx
  xor r12d, r12d                                  ; how high the card is
.high:
  mov ecx, ebx
  call .height
  add r12d, eax
  inc ebx
  cmp ebx, KINDS
  jb .high
  CUTP t, card, page, r12d
  lea rcx, [card]
  call k_card
  xor ebx, ebx
.kind:
  mov ecx, ebx
  call .height
  CUTP t, line, card, eax
  test ebx, ebx
  jz .first
  BOXCOPY part, line
  CUTP t, part, part, 1
  FILL part, C_LINE
.first:
  PAD line, line, 16, 14
  CUT l, cell, line, 36
  CUT t, cell, cell, 36
  lea rcx, [kind_pics]
  mov edx, [rcx + rbx * 4]
  PICTURE_IN cell, edx, 36
  SKIP l, line, 16
  SKIP t, line, 1
  CUT l, cell, line, 170
  CUT t, cell, cell, 20
  lea rcx, [kind_names]
  mov rax, [rcx + rbx * 8]
  TEXT cell, T_BOLD, C_TX, rax
  SKIP l, line, 16
  CUT r, cell, line, 124
  CUT t, cell, cell, 20
  lea ecx, [rbx + MODEL_CRIMSON - 1]
  call proms_lack
  mov edi, eax
  CUT l, part, cell, 18
  SKIP l, cell, 8
  test edi, edi
  jnz .lacks
  ICON_IN part, IC_CHECK, 18, C_OK
  TEXT cell, T_BODY, C_TX, "Ready"
  jmp .files
.lacks:
  ICON_IN part, IC_WARN, 18, C_WARN
  mov edx, PROM_KINDS                             ; it needs so many
  lea rcx, [kinds]
  cmp byte [rcx + rbx * PROM_KINDS + PROM_E2], NO
  jne .needs
  dec edx
.needs:
  lea rcx, [lacks]
  mov rax, [rcx + rdi * 8 - 8]
  lea rcx, [w_allgone]
  cmp edi, edx
  cmove rax, rcx
  TEXT cell, T_BODY, C_TX, rax
.files:
  SKIP r, line, 16
  xor esi, esi
.file:
  lea eax, [rbx * PROM_KINDS + rsi]
  lea rcx, [kinds]
  movzx r13d, byte [rcx + rax]
  cmp r13d, NO
  je .nextfile
  CUT t, cell, line, 20
  SKIP t, line, 3
  CUT l, part, cell, 190
  lea rcx, [uses]
  mov rax, [rcx + rsi * 8]
  TEXT part, T_BODY, C_TX, rax
  SKIP l, cell, 8
  mov edx, C_TX2
  lea rcx, [found]
  cmp byte [rcx + r13], 0
  jne .there
  TEXT cell, T_BODY, C_WARN, "missing"
  add [cell + box_t.l], eax
  SKIP l, cell, 8
  mov edx, C_TX3
.there:
  mov edi, edx
  imul eax, r13d, known_t_size
  lea rcx, [known]
  mov rax, [rcx + rax + known_t.part]
  TEXT cell, T_MONO, edi, rax
.nextfile:
  inc esi
  cmp esi, PROM_KINDS
  jb .file
  inc ebx
  cmp ebx, KINDS
  jb .kind
  SKIP t, page, 28
  lea rcx, [page]
  call sc_end
  OUT
.height:                                          ; ecx = a kind of machine -> eax = how high its line is, pixels
  imul ecx, ecx, PROM_KINDS
  lea rdx, [kinds]
  add rdx, rcx
  mov ecx, 28 + 1 - 3
  xor eax, eax
.each:
  lea r8d, [rcx + 23]
  cmp byte [rdx + rax], NO
  cmovne ecx, r8d
  inc eax
  cmp eax, PROM_KINDS
  jb .each
  PX eax, ecx
  ret
FNEND
STEPS_OVER                                        ; (steps.inc)
