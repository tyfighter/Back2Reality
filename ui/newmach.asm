;
; newmach.asm - the window that makes a new machine, in three steps: which, how large, its disk
;
; ══════════════════════════════════════════════════════════════════════════════
;  Nothing is made before the last step's button.  That puts the machine's settings together (in
;  settings.asm's draft), makes its folder in the library, its disk's file if it is to be a new one, and
;  machine.txt; then the machine is in the library like any other, and starts.
;
;  How large a machine this PC can have is judged by its processors and memory: at most a quarter of
;  its logical processors, since each processor of the machine is a thread that may be busy all the time
;  and the RealityEngine has threads of its own.
; ══════════════════════════════════════════════════════════════════════════════
;

%include "app.inc"
%include "ptrs.inc"                               ; (sys/: ADDRS, NUMS)

global new_paint, new_key, new_set, new_combo, new_browse, do_NEW, do_STEP

extern dia_open, dia_shut, dia_there, draft_ptr, make_disk, small_text                                     ; (settings.asm)
extern ed_field, ed_focus                         ; (edit.asm)
extern short_path                                 ; (library.asm)
extern lib_make, lib_cds_ptr, cd_used             ; (machine.asm)
extern dlg_pick, dlg_error                        ; (host/dialog.asm)
extern os_vfree                                   ; (sys/osutil.asm)
extern GetActiveProcessorCount, GetPhysicallyInstalledSystemMemory, RemoveDirectoryW

DIA_NEW    equ 1                                  ; (settings.asm)

; units
WIDE       equ 880
HIGH       equ 620
BAR        equ 44
FOOT       equ 71
CARD_H     equ 122                                ; a kind of machine
PICK_H     equ 68                                 ; a choice with a round mark

; what CMD_SET sets here (settings.asm's S_NEW_ONES and on), and CMD_COMBO
SN_KIND    equ 64
SN_SIZE    equ 65
SN_DISK    equ 66
SN_GB      equ 67
; the fields
FLD_NAME   equ 32
FLD_CD     equ 33
FLD_IMAGE  equ 34
; CMD_BROWSE
BR_CD      equ 0x20                               ; the installation CD: a menu of the next two
BR_IMAGE   equ 0x21
BR_FOLDER  equ 0x22
BR_DISK    equ 0x23
BR_USED    equ 0x30                               ; + which of the CDs that were used before

; how large
SZ_BEST    equ 0
SZ_MOST    equ 1
SZ_LEAST   equ 2

struc kind_t
  .name:   resq 1
  .has:    resq 1
  .draws:  resq 1
  .runs:   resq 1
  .model:  resq 1                                 ; the one whose PROMs it needs
  .gb:     resq 1                                 ; the usual size of its disk
endstruc
%macro KIND 6
%%e: ADDRS
  ADDRS %%a, %%b, %%c, %%d
  NUMS %5, %6
  FITS %%e, kind_t_size
  WSTR %%a, %1
  WSTR %%b, %2
  WSTR %%c, %3
  WSTR %%d, %4
%endmacro
section .rdata$z rdata align=2                    ; the tables' texts
section .rdata
align 8, db 0
kinds: ADDRS
  KIND "POWER Series", "R3000, up to 8 processors", "RealityEngine, IRIX 5.3", "The POWER Series runs IRIX 5.3.", 8, 4
  KIND "Crimson", "R4400, one processor", "RealityEngine, IRIX 6.2", "The Crimson runs IRIX 6.2.", MODEL_CRIMSON, 9
  KIND "Onyx", "R4400, up to 24 processors", "RealityEngine², IRIX 6.5.22", "The Onyx runs IRIX 6.5.22.", MODEL_ONYX4, 9
  KIND "Onyx R10000", "R10000, up to 24 processors", "RealityEngine², IRIX 6.5.22", "The Onyx runs IRIX 6.5.22.", MODEL_ONYX10, 9
KINDS      equ 4
steps:     ADDRS w_step1, w_step2, w_step3
heads:     ADDRS w_which, w_large, w_disk
sizes_n:   ADDRS w_best, w_most, w_least
WSTR w_step1, "Machine"
WSTR w_step2, "Size"
WSTR w_step3, "Disk and IRIX"
WSTR w_which, "Which machine?"
WSTR w_large, "How large?"
WSTR w_disk,  "Disk and IRIX"
WSTR w_best,  "Recommended for this PC"
WSTR w_most,  "Largest"
WSTR w_least, "Small"
WSTR w_notxt, "machine.txt"
WSTR w_isdisk, "disk.img"
new_gb:    db 2, 4, 9, 18, 0

section .bss
alignb 16
step:      resd 1                                 ; 0 to 2
kind:      resd 1
size:      resd 1                                 ; SZ_*
from_image: resd 1                                ; 0: IRIX is to be installed on a new disk, 1: there is one that has it
gb:        resd 1                                 ; the new disk's size
pc_cpus:   resd 1
pc_mb:     resd 1
cd_path:   resw PATHS                             ; the installation CD
image:     resw PATHS                             ; the disk's image that is there
path:      resw PATHS
usual:     resw 64                                ; the name that was put into the field
trial_ptr: array set_t_size                       ; how large each of the sizes would be
BOXES all, bar, page, row, cell, part, card, foot, line

section .text

do_NEW:
FN new_open, 32 + 16, rbx, rdi
  call dia_there
  test rax, rax
  jnz .there
  mov rdi, [draft_ptr]
  xor eax, eax
  mov ecx, mach_t_size / 8
  rep stosq
  mov dword [step], 0
  mov dword [kind], 2
  mov dword [size], SZ_BEST
  mov dword [from_image], 0
  mov word [cd_path], 0
  mov word [image], 0
  mov ecx, 0xffff                                 ; ALL_PROCESSOR_GROUPS
  call GetActiveProcessorCount
  mov [pc_cpus], eax
  mov qword [rsp + 40], 0
  lea rcx, [rsp + 40]                             ; (KiB)
  call GetPhysicallyInstalledSystemMemory
  mov rax, [rsp + 40]
  shr rax, 10
  mov ecx, 8192                                   ; (it doesn't say: as if it had 8 GB)
  test eax, eax
  cmovz eax, ecx
  mov [pc_mb], eax
  ; the first kind whose PROM files are there, the Onyx first
  mov ebx, 2
.kind:
  mov ecx, ebx
  call kind_of
  mov ecx, [rax + kind_t.model]
  call proms_lack
  test eax, eax
  jz .has
  inc ebx
  and ebx, KINDS - 1
  cmp ebx, 2
  jne .kind
.has:
  mov [kind], ebx
  call kind_usual
  mov ecx, DIA_NEW
  mov edx, WIDE
  mov r8d, HIGH
  LEAW r9, "New machine"
  call dia_open
  OUT
.there:
  mov rcx, rax
  call fr_front
FNEND

kind_of:                                          ; ecx = a kind -> rax = its kind_t
  imul eax, ecx, kind_t_size
  lea rcx, [kinds]
  add rax, rcx
  ret

; kind_usual: another kind was chosen: its usual disk, and its name if the person hasn't given one
FN kind_usual, 32, rbx, rsi
  mov ecx, [kind]
  call kind_of
  mov rbx, rax
  mov eax, [rbx + kind_t.gb]
  mov [gb], eax
  mov rcx, [draft_ptr]
  lea rcx, [rcx + set_t.name]
  lea rdx, [usual]
  cmp word [rcx], 0
  je .name
  call w_same
  jne .out
.name:                                            ; that name, or with a number if there is a machine of that name
  mov esi, 1
.try:
  S_NEW
  S_ADD [rbx + kind_t.name]
  cmp esi, 1
  je .first
  S_ADD " "
  S_NUM esi
.first:
  S_END
  lea rcx, [usual]
  mov rdx, rax
  mov r8d, 64
  call w_copy
  inc esi
  lea rcx, [path]
  lea rdx, [lib_dir]
  lea r8, [usual]
  call path_join
  lea rcx, [path]
  call file_there
  test eax, eax
  jnz .try
  mov rcx, [draft_ptr]
  lea rcx, [rcx + set_t.name]
  lea rdx, [usual]
  mov r8d, 64
  call w_copy
.out:
FNEND

; preset(rcx = set_t, edx = a kind, r8d = SZ_*): the numbers of a machine of that size
FN preset, 32, rbx, rsi, rdi
  mov rbx, rcx
  mov esi, edx
  mov edi, r8d
  mov ecx, edx
  call kind_of
  mov eax, [rax + kind_t.model]
  mov [rbx + set_t.model], eax
  and dword [rbx + set_t.mhz], 0                  ; (set_fit: the usual one)
  mov dword [rbx + set_t.pipes], 1
  mov dword [rbx + set_t.w], 1280
  mov dword [rbx + set_t.h], 1024
  mov r8d, 4                                      ; raster managers,
  mov r9d, 4                                      ;   and their type
  mov eax, 1
  cmp edi, SZ_LEAST
  cmove r8d, eax
  cmp esi, 1
  je .crimson
  ja .onyx
  ; the POWER Series: its model says how many processors
  mov dword [rbx + set_t.mem], 256
  mov eax, 9                                      ; 4D/480
  cmp edi, SZ_MOST
  je .model
  mov eax, 3                                      ; 4D/310, which has one
  mov ecx, 128
  cmp edi, SZ_LEAST
  jne .best
  mov [rbx + set_t.mem], ecx
  jmp .model
.best:
  mov eax, 8                                      ; 4D/440
  cmp dword [pc_cpus], 16
  jae .model
  mov eax, 7                                      ; 4D/420
  cmp dword [pc_cpus], 8
  jae .model
  mov eax, 3
.model:
  mov [rbx + set_t.model], eax
  jmp .managers
.crimson:
  mov dword [rbx + set_t.cpus], 1
  mov dword [rbx + set_t.mem], 256
  cmp edi, SZ_LEAST
  jne .managers
  mov dword [rbx + set_t.mem], 128
  jmp .managers
.onyx:
  mov r9d, 5
  mov dword [rbx + set_t.cpus], 1
  mov dword [rbx + set_t.mem], 256
  cmp edi, SZ_LEAST
  je .managers
  cmp edi, SZ_MOST
  je .most
  mov eax, [pc_cpus]                              ; a quarter of the PC's, at most 8
  shr eax, 2
  mov ecx, 8
  cmp eax, ecx
  cmova eax, ecx
  and eax, ~1
  mov ecx, 1
  cmp eax, ecx
  cmovb eax, ecx
  mov [rbx + set_t.cpus], eax
  mov eax, 1024
  cmp dword [pc_mb], 15 << 10
  jae .mem
  mov eax, 512
  cmp dword [pc_mb], 7 << 10
  jae .mem
  mov eax, 256
  jmp .mem
.most:                                            ; all processors, and at most half of the PC's memory
  mov dword [rbx + set_t.cpus], 24
  mov ecx, [pc_mb]
  shr ecx, 1
  mov eax, 16384
.half:
  cmp eax, ecx
  jbe .mem
  shr eax, 1
  cmp eax, 256
  ja .half
.mem:
  mov [rbx + set_t.mem], eax
.managers:
%assign i 0
%rep PIPES
  mov [rbx + set_t.rms + i * 4], r8d
  mov [rbx + set_t.rmtype + i * 4], r9d
%assign i i + 1
%endrep
  mov rcx, rbx
  call set_fit
FNEND

; size_text(edx = SZ_*) -> rax = that size, in words
FN size_text, 32, rbx, rsi
  mov rbx, [trial_ptr]
  mov r8d, edx
  mov rcx, rbx
  mov edx, [kind]
  call preset
  S_NEW
  cmp dword [kind], 0
  jne .cpus
  S_ADD "A "
  imul eax, [rbx + set_t.model], model_t_size
  lea rcx, [models]
  add rcx, rax
  S_ADD [rcx + model_t.word]
  S_ADD ": "
  cmp dword [rbx + set_t.cpus], 1
  jne .cpus
  S_ADD "one processor"
  jmp .mem
.cpus:
  cmp dword [rbx + set_t.cpus], 1
  jne .many
  S_ADD "One processor"
  jmp .mem
.many:
  S_NUM [rbx + set_t.cpus]
  S_ADD " processors"
.mem:
  S_ADD ", "
  mov esi, [rbx + set_t.mem]
  LEAW rbx, " MB of memory, one display with "
  test esi, 1023
  jnz .mb
  shr esi, 10
  LEAW rbx, " GB of memory, one display with "
.mb:
  S_NUM esi
  S_ADD rbx
  mov rax, [trial_ptr]
  cmp dword [rax + set_t.rms], 1
  je .one
  S_NUM [rax + set_t.rms]
  S_ADD " raster managers"
  S_END
  OUT
.one:
  S_ADD "one raster manager"
  S_END
FNEND

; ── how it looks ──────────────────────────────────────────────────────────────
FN new_paint, 32, rbx, rsi, rdi
  mov rbx, rcx
  lea rcx, [all]
  call fr_client
  FILL all, C_LAYER
  CUT t, bar, all, BAR
  FILL bar, C_BASE
  ZONE bar, ID(NONE, 0), Z_CAPTION | Z_NOKEYS
  lea rcx, [bar]
  call fr_caption
  SKIP l, bar, 14
  CUT l, cell, bar, 20
  PICTURE_IN cell, PIC_LOGO, 20
  SKIP l, bar, 9
  TEXT bar, T_TAB, C_TX, "New machine"
  CUT b, foot, all, FOOT
  FILL foot, C_BASE
  CUT t, cell, foot, 1
  FILL cell, C_EDGE
  CUT t, cell, all, 1
  FILL cell, C_EDGE
  call foot_paint
  BOXCOPY page, all
  lea rcx, [page]
  xor edx, edx
  call sc_begin
  PAD page, page, 32, 0
  SKIP t, page, 22
  call steps_paint
  SKIP t, page, 20
  CUT t, cell, page, 32
  mov esi, [step]
  lea rax, [heads]
  mov rax, [rax + rsi * 8]
  TEXT cell, T_H24, C_TX, rax
  SKIP t, page, 2
  CUT t, cell, page, 20
  LEAW rdi, "Each has its own processor, graphics and release of IRIX."
  test esi, esi
  jz .second
  LEAW rdi, "More processors only help programs that use them, on a PC with enough cores."
  LEAW rax, "A Crimson has one processor."
  cmp dword [kind], 1
  cmove rdi, rax
  cmp esi, 1
  je .second
  mov ecx, [kind]
  call kind_of
  mov rdi, [rax + kind_t.runs]
.second:
  TEXT cell, T_BODY, C_TX2, rdi
  SKIP t, page, 18
  test esi, esi
  jnz .notfirst
  call which_paint
  jmp .end
.notfirst:
  cmp esi, 1
  jne .last
  call large_paint
  jmp .end
.last:
  call disk_paint
.end:
  SKIP t, page, 18
  lea rcx, [page]
  call sc_end
FNEND

; ready() -> eax = 1: this step has all it needs
ready:
  mov eax, 1
  cmp dword [step], 1
  jb .out
  ja .disk
  mov rcx, [draft_ptr]
  cmp word [rcx + set_t.name], 0
  je .no
  ret
.disk:
  cmp dword [from_image], 0
  je .out
  cmp word [image], 0
  jne .out
.no:
  xor eax, eax
.out:
  ret

; the buttons at the foot: Back, on, Cancel
FN foot_paint, 32, rbx, rsi
  PAD foot, foot, 32, 0
  MIDDLE foot, foot, 0, 34
  CUT r, cell, foot, 104
  BUTTON cell, "Cancel", 0, ID(CLOSE, 0)
  SKIP r, foot, 8
  LEAW rsi, "Next"
  mov ebx, 104
  cmp dword [step], 2
  jne .wide
  LEAW rsi, "Create and start"
  mov ebx, 146
  call lacks
  test eax, eax
  jz .wide
  LEAW rsi, "Create"                              ; (it can't start yet)
  mov ebx, 104
.wide:
  CUT r, cell, foot, ebx
  call ready
  test eax, eax
  jnz .on
  call k_off_begin
.on:
  BUTTON cell, rsi, K_ACC, ID(STEP, 1)
  call k_off_end
  SKIP r, foot, 8
  cmp dword [step], 0
  je .out
  CUT r, cell, foot, 104
  BUTTON cell, "Back", 0, ID(STEP, 0)
.out:
FNEND
lacks:                                            ; -> eax = how many PROM files the chosen kind lacks
  mov ecx, [kind]
  call kind_of
  mov ecx, [rax + kind_t.model]
  jmp proms_lack

; the three steps, in a line: those that are done have a check, the present one is bold
FN steps_paint, 32, rbx, rsi
  CUT t, row, page, 22
  xor ebx, ebx
.step:
  CUT l, cell, row, 22
  cmp ebx, [step]
  ja .later
  FILL cell, C_ACC, 11
  cmp ebx, [step]
  je .number
  ICON_IN cell, IC_CHECK, 13, C_ACCTX
  jmp .name
.number:
  mov esi, C_ACCTX
  jmp .digit
.later:
  RING cell, C_TRACK, 11
  mov esi, C_TX2
.digit:
  S_NEW
  lea ecx, [rbx + 1]
  call s_num
  S_END
  TEXT cell, T_SMALLB | T_CENTRE, esi, rax
.name:
  SKIP l, row, 9
  lea rax, [steps]
  mov rdx, [rax + rbx * 8]
  lea rcx, [row]
  mov r8d, T_TAB
  mov eax, T_TABF
  mov r9d, C_TX
  cmp ebx, [step]
  cmove r8d, eax
  mov eax, C_TX3
  cmova r9d, eax
  call d_text
  add [row + box_t.l], eax
  inc ebx
  cmp ebx, 3
  jae .out
  SKIP l, row, 12
  CUT l, line, row, 34
  MIDDLE line, line, 0, 1
  FILL line, C_TRACK
  SKIP l, row, 12
  jmp .step
.out:
FNEND

; ── step 1: which ──
FN which_paint, 32, rbx, rsi, rdi, r12
  xor ebx, ebx
.kind:
  test ebx, 1
  jnz .right
  CUT t, row, page, CARD_H
  SKIP t, page, 12
  mov eax, [row + box_t.r]                        ; two in a row
  sub eax, [row + box_t.l]
  PX ecx, 12
  sub eax, ecx
  sar eax, 1
  CUTP l, card, row, eax
  jmp .card
.right:
  SKIP l, row, 12
  BOXCOPY card, row
.card:
  mov edx, ebx
  or edx, SN_KIND << 8
  shl edx, 16
  or edx, CMD_SET
  ZONE card, edx, 0
  mov edi, eax
  xor esi, esi
  cmp ebx, [kind]
  sete sil
  mov ecx, esi
  call choice_ground
  mov ecx, ebx
  call kind_of
  mov r12, rax
  SKIP l, card, 18
  CUT l, cell, card, 84
  MIDDLE cell, cell, 0, 84
  mov rcx, [trial_ptr]                            ; (as large as the next step suggests)
  mov edx, ebx
  mov r8d, SZ_BEST
  call preset
  mov rcx, [trial_ptr]
  call pic_of
  PICTURE_IN cell, eax, 84
  SKIP l, card, 18
  MIDDLE card, card, 0, 24 + 20 + 20 + 6 + 16 + 4
  CUT t, cell, card, 24
  TEXT cell, T_H18, C_TX, [r12 + kind_t.name]
  SKIP t, card, 2
  CUT t, cell, card, 20
  TEXT cell, T_BODY, C_TX2, [r12 + kind_t.has]
  SKIP t, card, 1
  CUT t, cell, card, 20
  TEXT cell, T_BODY, C_TX2, [r12 + kind_t.draws]
  SKIP t, card, 6
  CUT t, line, card, 16
  mov ecx, [r12 + kind_t.model]
  call proms_lack
  mov esi, eax
  CUT l, cell, line, 16
  SKIP l, line, 6
  test esi, esi
  jnz .lacks
  ICON_IN cell, IC_CHECK, 16, C_OK
  TEXT line, T_SMALL, C_TX2, "PROM files ready"
  jmp .next
.lacks:
  ICON_IN cell, IC_WARN, 16, C_WARN
  S_NEW
  S_ADD "Needs "
  cmp esi, 1
  jne .files
  S_ADD "a PROM file"
  jmp .said
.files:
  S_NUM esi
  S_ADD " PROM files"
.said:
  S_END
  TEXT line, T_SMALL, C_TX2, rax
.next:
  inc ebx
  cmp ebx, KINDS
  jb .kind
FNEND

; choice_ground(ecx = 1: it is the chosen one, edi = its zone's IS_*): the ground and the border of the choice in card
FN choice_ground, 32, rbx
  mov ebx, ecx
  mov edx, C_CARD2
  mov eax, C_CARD
  test ebx, ebx
  cmovnz edx, eax
  lea rcx, [card]
  mov r8d, 8
  xor r9d, r9d
  call d_box
  OVER card, edi, 8
  test ebx, ebx
  jz .plain
  RING card, C_ACC, 8, 2
  OUT
.plain:
  RING card, C_EDGE, 8
FNEND

; pick(ecx = its id's argument, edx = 1: chosen, r8 = its title, r9 = what it means, argument 5 = how high, units): a choice with
; a round mark, from the page's top; card = the rest of it, below those two lines, as wide as they are
FN pick, 32, rbx, rsi, rdi, r12, r13
  mov ebx, ecx
  mov esi, edx
  mov r12, r8
  mov r13, r9
  CUT t, card, page, [rsp + %$args + 5 * 8]
  SKIP t, page, 10
  ZONE card, ID(SET, ebx), 0
  mov edi, eax
  mov ecx, esi
  call choice_ground
  PAD card, card, 16, 15
  CUT l, cell, card, 20
  SKIP l, card, 14
  SKIP t, cell, 9
  CUT t, cell, cell, 20
  test esi, esi
  jz .free
  FILL cell, C_ACC, 10
  PAD cell, cell, 6, 6
  FILL cell, C_ACCTX, 4
  jmp .words
.free:
  RING cell, C_TRACK, 10
.words:
  CUT t, cell, card, 20
  TEXT cell, T_BOLD, C_TX, r12
  SKIP t, card, 1
  CUT t, cell, card, 17
  TEXT cell, T_SMALL, C_TX2, r13
FNEND

; ── step 2: how large ──
FN large_paint, 32 + 16, rbx
  CUT t, cell, page, 20
  TEXT cell, T_BODY, C_TX, "Name"
  SKIP t, page, 6
  CUT t, row, page, 34
  CUT l, cell, row, 400
  lea rcx, [cell]
  mov rdx, [draft_ptr]
  lea rdx, [rdx + set_t.name]
  mov r8d, 64
  mov r9d, FLD_NAME
  and dword [rsp + 32], 0
  call ed_field
  SKIP t, page, 18
  xor ebx, ebx
.size:
  cmp ebx, SZ_MOST                                ; (the Crimson has nothing larger than what is recommended)
  jne .there
  cmp dword [kind], 1
  je .next
.there:
  mov edx, ebx
  call size_text
  mov r9, rax
  lea rax, [sizes_n]
  mov r8, [rax + rbx * 8]
  xor edx, edx
  cmp ebx, [size]
  sete dl
  lea ecx, [rbx + (SN_SIZE << 8)]
  mov dword [rsp + 32], PICK_H
  call pick
.next:
  inc ebx
  cmp ebx, 3
  jb .size
  SKIP t, page, 4
  CUT t, cell, page, 16
  TEXT cell, T_SMALL, C_TX2, "Everything can be changed later in the machine's settings."
FNEND

; ── step 3: its disk ──
FN disk_paint, 32 + 16, rbx, rsi
  mov ebx, [from_image]
  ; a new disk
  mov ecx, SN_DISK << 8
  mov edx, ebx
  xor edx, 1
  LEAW r8, "Install IRIX on a new disk"
  LEAW r9, "The disk's file starts small and grows as it fills"
  mov eax, PICK_H + 72
  mov esi, PICK_H
  test ebx, ebx
  cmovnz eax, esi
  mov [rsp + 32], eax
  call pick
  test ebx, ebx
  jnz .image
  SKIP t, card, 12
  CUT l, part, card, 110
  CUT t, cell, part, 20
  TEXT cell, T_BODY, C_TX, "Size"
  SKIP t, part, 6
  CUT t, cell, part, 34
  S_NEW
  S_NUM [gb]
  S_ADD " GB"
  S_END
  COMBO cell, rax, ID(COMBO, SN_GB), 110
  SKIP l, card, 10
  CUT t, cell, card, 20
  TEXT cell, T_BODY, C_TX, "IRIX's installation CD: an image, or a folder"
  SKIP t, card, 6
  CUT t, row, card, 34
  CUTBUTTON r, row, "Browse", K_DROP, ID(BROWSE, BR_CD)
  lea rcx, [row]
  lea rdx, [cd_path]
  mov r8d, PATHS
  mov r9d, FLD_CD
  and dword [rsp + 32], 0
  call ed_field
.image:
  mov ecx, SN_DISK << 8 | 1
  mov edx, ebx
  LEAW r8, "Use a disk image that has IRIX"
  LEAW r9, "It is used where it is, not copied"
  mov eax, PICK_H + 46
  mov esi, PICK_H
  test ebx, ebx
  cmovz eax, esi
  mov [rsp + 32], eax
  call pick
  test ebx, ebx
  jz .where
  SKIP t, card, 12
  CUT t, row, card, 34
  CUTBUTTON r, row, "Browse", 0, ID(BROWSE, BR_DISK)
  lea rcx, [row]
  lea rdx, [image]
  mov r8d, PATHS
  mov r9d, FLD_IMAGE
  and dword [rsp + 32], 0
  call ed_field
.where:
  SKIP t, page, 6
  S_NEW
  S_ADD "The machine is kept in "
  mov rcx, [draft_ptr]
  lea rcx, [rcx + mach_t.folder]
  call short_path
  S_ADD rax
  S_ADD ": a text file with its settings"
  LEAW rcx, ", and its NVRAM."
  LEAW rax, ", its NVRAM and its disk."
  test ebx, ebx
  cmovz rcx, rax
  call s_add
  S_END
  call .line
  test ebx, ebx
  jnz .out
  SKIP t, page, 4
  LEAW rax, "When it has started, choose “Install System Software” in the menu of its PROM."
  call .line
.out:
  OUT
.line:                                            ; rax = a text, in as many lines as it needs
  sub rsp, 40
  TEXTDOWN page, T_BODY | T_WRAP, C_TX2, rax
  add rsp, 40
  ret
FNEND

; ── what the clicks do ────────────────────────────────────────────────────────
new_key:                                          ; (Enter)
  mov edx, 1
; do_STEP(rcx = frame, edx = 0: back, 1: on)
FN do_STEP, 32, rbx, rsi
  mov rbx, rcx
  and dword [rbx + frame_t.scroll], 0
  test edx, edx
  jnz .on
  cmp dword [step], 0
  je .out
  dec dword [step]
  jmp .focus
.on:
  call ready
  test eax, eax
  jz .out
  cmp dword [step], 2
  je .make
  inc dword [step]
  cmp dword [step], 2
  jne .focus
  call folder_of                                  ; (its name is settled)
.focus:                                           ; the keyboard: on the step's first field
  and dword [rbx + frame_t.focus], 0
  cmp dword [step], 1
  jne .out
  mov rcx, rbx
  mov edx, FLD_NAME
  call ed_focus
.out:
  OUT
.make:
  call create
FNEND

; new_set(rcx = frame, edx = SN_* << 8 | which)
FN new_set, 32
  movzx eax, dl
  shr edx, 8
  cmp edx, SN_KIND
  je .kind
  cmp edx, SN_SIZE
  je .size
  cmp edx, SN_DISK
  je .disk
  mov [gb], eax
  OUT
.size:
  mov [size], eax
  OUT
.disk:
  mov [from_image], eax
  OUT
.kind:
  cmp eax, [kind]
  je .out
  mov [kind], eax
  mov dword [size], SZ_BEST
  call kind_usual
.out:
FNEND

; new_combo(rcx = frame, edx = SN_GB): how large the new disk is
FN new_combo, 32, rbx, rsi, rdi
  mov rbx, rcx
  call menu_new
  xor esi, esi
.gb:
  lea rax, [new_gb]
  movzx edi, byte [rax + rsi]
  test edi, edi
  jz .open
  S_NEW
  S_NUM edi
  S_ADD " GB"
  S_END
  mov rcx, rax
  xor edx, edx
  mov eax, IC_CHECK
  cmp edi, [gb]
  cmove edx, eax
  lea r8d, [rdi + (SN_GB << 8)]
  shl r8d, 16
  or r8d, CMD_SET
  xor r9d, r9d
  call menu_add
  inc esi
  jmp .gb
.open:
  mov rcx, rbx
  mov edx, ID(COMBO, SN_GB)
  xor r8d, r8d
  call menu_open
FNEND

; new_browse(rcx = frame, edx = BR_*)
FN new_browse, 32, rbx, rsi, rdi
  mov rbx, rcx
  mov esi, edx
  cmp edx, BR_USED
  jae .used
  cmp edx, BR_CD
  je .menu
  lea rdi, [cd_path]
  xor edx, edx                                    ; DP_IMAGE
  LEAW r8, "IRIX's installation CD"
  cmp esi, BR_IMAGE
  je .pick
  mov edx, 1                                      ; DP_FOLDER
  cmp esi, BR_FOLDER
  je .pick
  lea rdi, [image]
  xor edx, edx
  LEAW r8, "A disk image that has IRIX"
.pick:
  mov rcx, [rbx + frame_t.hwnd]
  call dlg_pick
  mov rsi, rax
  test rax, rax
  jz .out
  mov rcx, rdi
  mov rdx, rax
  mov r8d, PATHS
  call w_copy
  mov rcx, rsi
  call os_vfree
.out:
  OUT
.used:
  sub esi, BR_USED
  imul edx, esi, PATHS * 2
  mov rax, [lib_cds_ptr]
  add rdx, rax
  lea rcx, [cd_path]
  mov r8d, PATHS
  call w_copy
  OUT
.menu:
  call menu_new
  ENTRY "A CD image", IC_DISC, ID(BROWSE, BR_IMAGE)
  ENTRY "A folder as a CD", IC_FOLDER, ID(BROWSE, BR_FOLDER)
  call menu_line
  xor esi, esi
.cd:
  imul edi, esi, PATHS * 2
  mov rcx, [lib_cds_ptr]
  add rcx, rdi
  cmp word [rcx], 0
  je .open
  call w_file
  mov rcx, rax
  xor edx, edx
  lea r8d, [rsi + BR_USED]
  shl r8d, 16
  or r8d, CMD_BROWSE
  xor r9d, r9d
  call menu_add
  inc esi
  cmp esi, 5
  jb .cd
.open:
  mov rcx, rbx
  mov edx, ID(BROWSE, BR_CD)
  mov r8d, 200
  call menu_open
FNEND

; ── making it ─────────────────────────────────────────────────────────────────
; folder_of: the new machine's folder, in the draft: its name in the library's folder, without what a file's name can't
; have, and with a number if there is something of that name
FN folder_of, 32, rbx, rsi
  lea rcx, [small_text]
  mov rdx, [draft_ptr]
  lea rdx, [rdx + set_t.name]
  mov r8d, 64
  call w_copy
  lea rbx, [small_text]
.letter:
  movzx eax, word [rbx]
  test eax, eax
  jz .end
  cmp eax, ' '
  jb .cant
  lea rcx, [.never]
.never_next:
  movzx edx, byte [rcx]
  inc rcx
  test edx, edx
  jz .good
  cmp edx, eax
  jne .never_next
.cant:
  mov word [rbx], '-'
.good:
  add rbx, 2
  jmp .letter
.end:                                             ; (nor a blank or a dot at its end)
  lea rcx, [small_text]
.last:
  cmp rbx, rcx
  jbe .empty
  cmp word [rbx - 2], ' '
  je .cut
  cmp word [rbx - 2], '.'
  jne .there
.cut:
  sub rbx, 2
  mov word [rbx], 0
  jmp .last
.empty:
  LEAW rdx, "Machine"
  mov r8d, 64
  call w_copy
.there:
  mov esi, 1
.try:
  S_NEW
  lea rcx, [small_text]
  call s_add
  cmp esi, 1
  je .first
  S_ADD " "
  S_NUM esi
.first:
  S_END
  mov r8, rax
  mov rcx, [draft_ptr]
  lea rcx, [rcx + mach_t.folder]
  lea rdx, [lib_dir]
  call path_join
  inc esi
  mov rcx, [draft_ptr]
  lea rcx, [rcx + mach_t.folder]
  call file_there
  test eax, eax
  jnz .try
  OUT
.never: db '\/:*?"<>|', 0
FNEND

; create: the machine, and it starts
FN create, 32 + 16, rbx, rsi, rdi
  call folder_of
  mov rbx, [draft_ptr]
  mov rcx, rbx
  mov edx, [kind]
  mov r8d, [size]
  call preset
  ; its disk, and a CD-ROM drive
  mov dword [rbx + set_t.disks_n], 2
  mov dword [rbx + set_t.disks + disk_t.unit], 0x01
  mov dword [rbx + set_t.disks + disk_t_size + disk_t.unit], 0x04
  mov dword [rbx + set_t.disks + disk_t_size + disk_t.cd], 1
  mov word [rbx + set_t.disks + disk_t_size + disk_t.path], 0
  lea rcx, [rbx + set_t.disks + disk_t.path]
  lea rdx, [image]
  mov r8d, PATHS
  cmp dword [from_image], 0
  jne .disk
  lea rdx, [w_isdisk]
.disk:
  call w_copy
  cmp dword [from_image], 0
  jne .station
  lea rcx, [rbx + set_t.disks + disk_t_size + disk_t.path]
  lea rdx, [cd_path]
  mov r8d, PATHS
  call w_copy
.station:                                         ; a station address of its own: SGI's first half, and what is as good as random
  rdtsc
  mov ecx, 0x9e3779b1
  imul eax, ecx
  mov esi, eax
  shr esi, 8
  S_NEW
  S_ADD "08:00:69"
  mov edi, 3
.byte:
  mov ecx, esi
  shr ecx, 4
  call .digit
  mov [small_text + 2], cx
  mov ecx, esi
  call .digit
  mov [small_text + 4], cx
  mov word [small_text], ':'
  mov word [small_text + 6], 0
  lea rcx, [small_text]
  call s_add
  shr esi, 8
  dec edi
  jnz .byte
  S_END
  lea rcx, [rbx + set_t.mac]
  mov rdx, rax
  mov r8d, 24
  call w_copy
  ; its folder
  call lib_make
  lea rcx, [rbx + mach_t.folder]
  xor edx, edx
  call CreateDirectoryW
  test eax, eax
  jz .nofolder
  cmp dword [from_image], 0
  jne .text
  lea rcx, [path]
  lea rdx, [rbx + mach_t.folder]
  lea r8, [w_isdisk]
  call path_join
  lea rcx, [path]
  mov edx, [gb]
  mov r8d, [rbx + set_t.model]
  call make_disk
  test eax, eax
  jnz .nodisk
.text:
  mov rcx, rbx
  call set_write
  mov rsi, rax
  lea rcx, [path]
  lea rdx, [rbx + mach_t.folder]
  lea r8, [w_notxt]
  call path_join
  lea rcx, [path]
  mov rdx, rsi
  call file_write
  test eax, eax
  jz .nofile
  cmp dword [from_image], 0
  jne .added
  lea rcx, [cd_path]
  call cd_used
.added:
  lea rcx, [rbx + mach_t.folder]
  call lib_add
  mov esi, eax
  test eax, eax
  js .nofile
  mov [lib_sel], eax
  mov dword [lib_view], LIB_MACH
  call dia_shut
  call lib_front
  call lacks
  test eax, eax
  jnz .out
  mov ecx, esi
  call mach_start
.out:
  OUT
.digit:                                           ; ecx: its lowest four bits, as a letter
  and ecx, 15
  add ecx, '0'
  cmp ecx, '9'
  jbe .isone
  add ecx, 'A' - '9' - 1
.isone:
  ret
.nofolder:
  LEAW rsi, "The machine's folder can't be made"
  jmp .error
.nofile:
  LEAW rcx, "The machine's settings can't be written"
  LEAW rdx, "Windows doesn't let B2R write machine.txt in the machine's folder."
  call ask_tell
  OUT
.nodisk:                                          ; (the folder is empty again)
  mov edi, eax
  lea rcx, [rbx + mach_t.folder]
  call RemoveDirectoryW
  mov ecx, edi
  LEAW rsi, "The new disk can't be made"
  jmp .words
.error:
  call GetLastError
  mov ecx, eax
.words:
  lea rdx, [small_text]
  call dlg_error
  mov rcx, rsi
  mov rdx, rax
  call ask_tell
FNEND
STEPS_OVER                                        ; (steps.inc)
