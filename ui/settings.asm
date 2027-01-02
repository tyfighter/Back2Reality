;
; settings.asm - the window with a machine's settings, a page for each group of them; and what it has in common
; with the window for a new machine (newmach.asm)
;
; ══════════════════════════════════════════════════════════════════════════════
;  There is one of these windows at a time.  It belongs to the main window, which waits until it is
;  gone; the machines' own windows go on.
;
;  It works on a draft, a copy of the machine's settings.  "Save" puts what was changed there into the
;  machine and its file; whatever else closes the window drops it.  A setting that the machine changed
;  itself meanwhile (its desktop's size, a CD, a shared folder) stays unless it was changed here too.
;
;  Most settings are one number each.  Those are in a table (controls): where the number is, and what
;  its choices stand for.  A click is CMD_SET with the setting's number and the choice; a menu of choices
;  is CMD_COMBO, a slider CMD_SLIDE.  After each change the draft is made to fit its model again
;  (set_fit), so the pages never show a machine that can't be.
; ══════════════════════════════════════════════════════════════════════════════
;

%include "app.inc"
%include "ptrs.inc"                               ; (sys/: ADDRS, NUMS)

global dialog_paint, dialog_key, dialog_closing
global a_row, segs, toggle                        ; (steps.asm)
global dia_open, dia_shut, dia_there, draft_ptr, make_disk, small_text
global do_SETTINGS, do_PAGE, do_SET, do_COMBO, do_SLIDE, do_DISK, do_SHARE, do_BROWSE, do_SAVE

extern k_slid                                     ; (kit.asm)
extern ed_field, clip_put                         ; (edit.asm)
extern mach_line, cmd_line_ptr, prom_of           ; (process.asm)
extern work_area                                  ; (tabs.asm)
extern most_pipes, lib_cds_ptr, cd_used           ; (machine.asm)
extern new_paint, new_key, new_set, new_combo, new_browse                                                 ; (newmach.asm)
extern nvram_there                                ; (nvram.asm)
extern vof_rms                                    ; (gfx/vof.asm)
extern dlg_pick, dlg_error                        ; (host/dialog.asm)
extern os_valloc, os_vfree                        ; (sys/osutil.asm)
extern DeviceIoControl, SetFilePointerEx, SetEndOfFile, GetPhysicallyInstalledSystemMemory, GetSystemDirectoryW

DIA_SETTINGS equ 0                                ; frame_t.arg
DIA_NEW    equ 1

; units
WIDE       equ 1040
HIGH       equ 736
BAR        equ 44
SIDE       equ 268                                ; the list of pages
FOOT       equ 62
ROW_H      equ 60                                 ; a line of a card: a disk, a shared folder

; the pages (frame_t's .scroll 0 is theirs)
PG_CPUS    equ 0
PG_GFX     equ 1
PG_DISKS   equ 2
PG_NET     equ 3
PG_SOUND   equ 4
PG_SHARES  equ 5
PG_WINDOW  equ 6
PG_NAME    equ 7
PG_MORE    equ 8
PG_N       equ 9
PG_HARD    equ 5                                  ; so many of them are the machine's hardware

; the fields (CMD_FIELD's argument)
FLD_NAME   equ 1
FLD_NOTES  equ 2
FLD_MORE   equ 3
FLD_MAC    equ 4
FLD_PORT   equ 8                                  ; + 0 to 5

; CMD_DISK: a disk's number * 16 + one of these, or one of the three below
DO_CHANGE  equ 0                                  ; another image; a CD-ROM drive: a menu of what can be in it
DO_MORE    equ 1                                  ; the menu of the rest
DO_IMAGE   equ 2
DO_FOLDER  equ 3
DO_EMPTY   equ 4
DO_NUMBER  equ 5                                  ; the menu of SCSI numbers
DO_REMOVE  equ 6
DO_ADD     equ 7                                  ; the menu for one more disk
DO_THERE   equ 8                                  ; one more: an image that is there
DO_ADDCD   equ 9
DISK_NEW   equ 0x2000                             ; + GB: one more, empty
DISK_USED  equ 0x4000                             ; + the disk's number << 8 + which of the CDs that were used before
DISK_UNIT  equ 0x8000                             ; + the disk's number << 8 + its new controller * 16 + number
; CMD_SHARE: a folder's number * 16 + one of these
SH_ADD     equ 0
SH_WRITE   equ 1
SH_READ    equ 2
SH_REMOVE  equ 3
; CMD_BROWSE: which of the machine's own files (in the order of set_t), or newmach.asm's
BR_USUAL   equ 0x10                               ;   + this: as usual again
BR_NEW     equ 0x20

; ── the settings that are one number ──────────────────────────────────────────
struc ctl_t                                       ; (made by NUMS and ADDRS: eight bytes each)
  .at:     resq 1                                 ; where it is in set_t
  .kind:   resq 1                                 ; V_*
  .list:   resq 1                                 ; V_LIST, V_ALL: what the choices stand for
endstruc
V_NUMBER   equ 0                                  ; the choice itself
V_LIST     equ 1
V_ALL      equ 2                                  ; a list's, for all displays
V_FLIP     equ 3                                  ; on is 1, off is 0: a click turns it over
V_FLOP     equ 4                                  ; ... on is 0
V_OWN      equ 5                                  ; do_SET knows
S_NEW_ONES equ 64                                 ; from here on they are newmach.asm's

%macro CHOICE 1
  ADDRS %%t
  WSTR %%t, %1
%endmacro
%macro CHOICES 2-*                                ; CHOICES name, "text" ...: for k_segs
  %1: ADDRS
  %rep %0 - 1
    %rotate 1
    CHOICE %1
  %endrep
  ADDRS 0
%endmacro
%assign S_COUNT 0
%macro CONTROL 3-4 0                              ; its name, where, V_*, its list
  S_%1 equ S_COUNT
  %assign S_COUNT S_COUNT + 1
%%e: ADDRS
  NUMS set_t.%2, V_%3
  ADDRS %4
  FITS %%e, ctl_t_size
%endmacro

section .rdata$z rdata align=2                    ; the tables' texts
section .rdata
align 8, db 0
controls:  ADDRS
  CONTROL MODEL,   model,   NUMBER
  CONTROL CPUS,    cpus,    LIST, many_cpus
  CONTROL MHZ,     mhz,     LIST, many_mhz
  CONTROL MEM,     mem,     LIST, mem_onyx
  CONTROL THREADS, oneth,   FLOP
  CONTROL GRAPHICS, bare,   FLOP
  CONTROL PIPES,   pipes,   LIST, one_on
  CONTROL APART,   apart,   NUMBER
  CONTROL RMS,     rms,     ALL, one_two_four
  CONTROL RMTYPE,  rmtype,  ALL, four_five
  CONTROL SIZE,    w,       OWN
  CONTROL REFRESH, refresh, NUMBER
  CONTROL EXACT,   exact,   NUMBER
  CONTROL KEEP,    forget,  FLOP
  CONTROL ETHER,   ether,   OWN
  CONTROL SOUND,   sound,   NUMBER
  CONTROL RAW,     raw,     FLIP
many_cpus:     dd 1, 2, 4, 6, 8, 10, 12, 14, 16, 18, 20, 22, 24
MANY_CPUS      equ ($ - many_cpus) / 4
many_mhz:      dd 100, 150, 200, 250
mem_power:     dd 16, 32, 48, 64, 96, 128, 160, 192, 224, 256
MEM_POWER      equ ($ - mem_power) / 4
mem_crimson:   dd 64, 128, 192, 256
MEM_CRIMSON    equ ($ - mem_crimson) / 4
mem_onyx:      dd 64, 128, 192, 256, 384, 512, 768, 1024, 1536, 2048, 3072, 4096, 6144, 8192, 12288, 16384
MEM_ONYX       equ ($ - mem_onyx) / 4
one_on:        dd 1, 2, 3
one_two_four:  dd 1, 2, 4
four_five:     dd 4, 5
desktops:      dd 1024 | 768 << 16, 1280 | 1024 << 16, 1440 | 900 << 16, 1600 | 1200 << 16
               dd 1920 | 1080 << 16, 1920 | 1200 << 16, 2560 | 1440 << 16
DESKTOPS       equ ($ - desktops) / 4
SGIS           equ 1280 | 1024 << 16
units:         db 0x01, 0x02, 0x03, 0x04, 0x05, 0x06, 0x07, 0x11, 0x12, 0x13, 0x14, 0x15, 0x16, 0x17
cd_units:      db 0x04, 0x05, 0x06, 0x07, 0x03, 0x02, 0x01, 0x14, 0x15, 0x16, 0x17, 0x13, 0x12, 0x11
UNITS          equ $ - cd_units
new_gb:        db 2, 4, 9, 18, 0

CHOICES t_mhz2,    "100 MHz", "150 MHz"
CHOICES t_mhz4,    "100 MHz", "150 MHz", "200 MHz", "250 MHz"
CHOICES t_two,     "1", "2"
CHOICES t_three,   "1", "2", "3"
CHOICES t_apart,   "Side by side", "One above the other"
CHOICES t_rms,     "1", "2", "4"
CHOICES t_rmtype,  "4 MB (RM4)", "16 MB (RM5)"
CHOICES t_refresh, "60 Hz", "Your monitor's"
CHOICES t_exact,   "Fast", "SGI's microcode"
CHOICES t_sound,   "None", "Windows' default device", "The same, for IRIX alone"
CHOICES t_share,   "Read and write", "Read only"
CHOICES pages_n,   "Processors and memory", "Graphics", "Disks and CDs", "Network", "Sound and serial ports", \
                   "Shared folders", "Window and keys", "Name and notes", "Advanced"
pages:         ADDRS page_cpus, page_gfx, page_disks, page_net, page_sound, page_shares, page_window, page_name, page_more
pages_i:       dd IC_CHIP, IC_CUBE, IC_HDD, IC_NET, IC_SOUND, IC_SHARED, IC_MONITOR, IC_TAG, IC_COMMAND

; what is saved as a whole when anything in it was changed: where, how many bytes; the numbers from .model to
; .raw each for itself, and the two lists with how many are in them
blocks:
  dd set_t.name, 64 * 2, set_t.adapter, 128 * 2, set_t.mac, 24 * 2
%assign i 0
%rep 6
  dd set_t.ports + i * 64 * 2, 64 * 2
%assign i i + 1
%endrep
  dd set_t.nvram, PATHS * 2, set_t.prom, PATHS * 2, set_t.ioprom, PATHS * 2, set_t.geprom, PATHS * 2
  dd set_t.options, 256 * 2, set_t.notes, 1024 * 2
BLOCKS         equ ($ - blocks) / 8

s_iphlp:       db "iphlpapi.dll", 0
s_adapters:    db "GetAdaptersAddresses", 0
WSTR w_npcap,  "Npcap\wpcap.dll"

NETS       equ 16
section .bss
alignb 16
dia:       resq 1                                 ; the window's frame, or 0
dia_mach:  resd 1                                 ; whose settings they are
nets_n:    resd 1                                 ; the PC's Ethernet adapters; -1: not looked up yet
nets_live: resd 1                                 ; 1: one of them is connected
npcap:     resd 1                                 ; 1: Npcap is there
pc_mb:     resd 1                                 ; this PC's memory, 0: not looked up yet
draft_ptr: array mach_t_size                      ; the settings as they are now, and the machine's folder
before_ptr: array set_t_size                      ;   and as they were
nets:      resw NETS * 128
nets_up:   resb NETS                              ; 1: it is connected
title:     resw 96                                ; (even: CreateWindowExW refuses a name on an odd address)
path:      resw PATHS
path2:     resw PATHS
small_text: resw 512
BOXES all, bar, side, page, row, cell, part, card, foot, over, work, place

section .text

; ── the window ────────────────────────────────────────────────────────────────
; dia_there() -> rax = its frame, 0: there is none
dia_there:
  mov rax, [dia]
  test rax, rax
  jz .out
  cmp qword [rax + frame_t.hwnd], 0
  jne .out
  xor eax, eax
.out:
  ret

; dia_open(ecx = DIA_*, edx = how wide, r8d = how high, units, r9 = its title) -> rax = its frame, or 0: in the middle of the
; main window, which waits until it is gone
FN dia_open, 32, rbx, rsi, rdi, r12, r13
  mov r12d, ecx
  mov esi, edx
  mov edi, r8d
  mov r13, r9
  call app_back                                   ; (it may be hidden, or down in the task bar)
  mov rbx, [main_frame]
  mov eax, [rbx + frame_t.view + view_t.scale]
  mov [v_scale], eax
  PX esi, esi
  PX edi, edi
  mov rcx, [rbx + frame_t.hwnd]
  lea rdx, [over]
  call GetWindowRect
  lea rcx, [over]
  lea rdx, [work]
  call work_area
  mov eax, [work + box_t.r]                       ; (on a small screen: smaller)
  sub eax, [work + box_t.l]
  cmp esi, eax
  cmovg esi, eax
  mov eax, [work + box_t.b]
  sub eax, [work + box_t.t]
  cmp edi, eax
  cmovg edi, eax
%macro BETWEEN 3                                  ; its left and right, or top and bottom, and its size: in the middle, on the screen
  mov eax, [over + box_t.%1]
  add eax, [over + box_t.%2]
  sub eax, %3
  sar eax, 1
  mov ecx, [work + box_t.%2]
  sub ecx, %3
  cmp eax, ecx
  cmovg eax, ecx
  cmp eax, [work + box_t.%1]
  cmovl eax, [work + box_t.%1]
  mov [place + box_t.%1], eax
  add eax, %3
  mov [place + box_t.%2], eax
%endmacro
  BETWEEN l, r, esi
  BETWEEN t, b, edi
  mov ecx, F_DIALOG
  mov rdx, rbx
  lea r8, [place]
  mov r9, r13
  call fr_open
  mov [dia], rax
  test rax, rax
  jz .out
  mov [rax + frame_t.arg], r12d
  mov rcx, [rbx + frame_t.hwnd]
  xor edx, edx
  call EnableWindow
  mov rcx, [dia]
  call fr_front
  mov rax, [dia]
.out:
FNEND

; dia_shut(): it goes, with what isn't saved
FN dia_shut, 32, rbx
  xor ebx, ebx
  xchg rbx, [dia]
  test rbx, rbx
  jz .out
  mov rax, [main_frame]                           ; (first of all, so that Windows gives that one the keyboard)
  mov rcx, [rax + frame_t.hwnd]
  mov edx, 1
  call EnableWindow
  mov rcx, rbx
  call fr_close
.out:
FNEND

dialog_closing:                                   ; (its cross, "Cancel", Esc)
  jmp dia_shut
dialog_paint:
  cmp dword [rcx + frame_t.arg], DIA_NEW
  je new_paint
  jmp set_paint

; dialog_key(rcx = frame, edx = a key) -> eax = 1: taken.  Esc drops it all, Enter is its main button, unless the keyboard
; is on another one
FN dialog_key, 32, rbx
  mov rbx, rcx
  cmp edx, VK_ESCAPE
  je .shut
  cmp edx, VK_RETURN
  jne .no
  test dword [rbx + frame_t.flags], FL_KEYS
  jz .main
  call fr_focus
  test rax, rax
  jz .main
  test dword [rax + zone_t.flags], Z_FIELD
  jz .no
.main:
  mov rcx, rbx
  cmp dword [rbx + frame_t.arg], DIA_NEW
  je .new
  call do_SAVE
  jmp .yes
.new:
  call new_key
  jmp .yes
.shut:
  call dia_shut
.yes:
  mov eax, 1
  OUT
.no:
  xor eax, eax
FNEND

; do_SETTINGS(edx = a machine | which page << 8; bits 12 to 15 only tell apart what was clicked)
FN do_SETTINGS, 32, rbx, rsi, rdi
  call dia_there
  test rax, rax
  jnz .there
  movzx ebx, dl
  shr edx, 8
  and edx, 15
  cmp edx, PG_N
  jae .out
  mov [page_now], edx
  mov [dia_mach], ebx
  MACH rsi, ebx
  mov rbx, rsi
  mov rdi, [draft_ptr]                            ; (its folder is right behind its settings)
  mov ecx, (set_t_size + PATHS * 2) / 8
  rep movsq
  mov rsi, rbx
  mov rdi, [before_ptr]
  mov ecx, set_t_size / 8
  rep movsq
  mov dword [nets_n], -1
  lea rcx, [title]
  lea rdx, [rbx + set_t.name]
  mov r8d, 64
  call w_copy
  mov rcx, rax
  LEAW rdx, ": settings"
  mov r8d, 32
  call w_copy
  mov ecx, DIA_SETTINGS
  mov edx, WIDE
  mov r8d, HIGH
  lea r9, [title]
  call dia_open
  jmp .out
.there:
  mov rcx, rax
  call fr_front
.out:
FNEND
section .bss
page_now:  resd 1
section .text

do_PAGE:                                          ; (edx = which)
  mov [page_now], edx
  mov dword [rcx + frame_t.scroll], 0
  ret

; ── how it looks ──────────────────────────────────────────────────────────────
FN set_paint, 32, rbx, rsi, rdi
  mov rbx, rcx
  mov rcx, [draft_ptr]
  call pic_of
  mov edi, eax
  mov ecx, edi
  call dr_hue
  lea rcx, [all]
  call fr_client
  FILL all, C_BASE
  CUT t, bar, all, BAR
  ZONE bar, ID(NONE, 0), Z_CAPTION | Z_NOKEYS
  lea rcx, [bar]
  call fr_caption
  SKIP l, bar, 14
  CUT l, cell, bar, 24
  PICTURE_IN cell, edi, 24
  SKIP l, bar, 9
  lea rax, [title]
  TEXT bar, T_TAB, C_TX, rax
  ; the list of pages
  CUT l, side, all, SIDE
  PAD side, side, 8, 0
  LEAW rdx, "Hardware"
  xor ecx, ecx
  call .group
  xor esi, esi
.page:
  mov ecx, esi
  call page_line
  inc esi
  cmp esi, PG_HARD
  jne .more
  LEAW rdx, "On this PC"
  call .group
.more:
  cmp esi, PG_N
  jb .page
  ; the page: hairlines above and at its left, its upper left corner round
  FILL all, C_EDGE, 8 | SQUARE_TR | SQUARE_BL | SQUARE_BR
  SKIP t, all, 1
  SKIP l, all, 1
  FILL all, C_LAYER, 7 | SQUARE_TR | SQUARE_BL | SQUARE_BR
  CUT b, foot, all, FOOT
  CUT t, cell, foot, 1
  FILL cell, C_LINE
  PAD foot, foot, 28, 0
  MIDDLE foot, foot, 0, 34
  CUT r, cell, foot, 104
  BUTTON cell, "Cancel", 0, ID(CLOSE, 0)
  SKIP r, foot, 8
  CUT r, cell, foot, 104
  BUTTON cell, "Save", K_ACC, ID(SAVE, 0)
  SKIP r, foot, 16
  TEXT foot, T_SMALL, C_TX2, "Changes take effect when the machine next starts."
  BOXCOPY page, all
  lea rcx, [page]
  xor edx, edx
  call sc_begin
  PAD page, page, 28, 0
  SKIP t, page, 22
  CUT t, cell, page, 30
  mov esi, [page_now]
  lea rax, [pages_n]
  mov rax, [rax + rsi * 8]
  TEXT cell, T_H22, C_TX, rax
  SKIP t, page, 16
  lea rax, [pages]
  call [rax + rsi * 8]
  SKIP t, page, 18
  lea rcx, [page]
  call sc_end
  or ecx, -1
  call dr_hue
  OUT
.group:                                           ; rdx = a heading in the list
  push rsi
  sub rsp, 32
  mov rsi, rdx
  CUT t, cell, side, 30
  SKIP t, cell, 10
  SKIP l, cell, 12
  TEXT cell, T_SMALLB, C_TX2, rsi
  add rsp, 32
  pop rsi
  ret
FNEND

; page_line(ecx = PG_*): its line in the list
FN page_line, 32, rbx, rsi
  mov ebx, ecx
  CUT t, row, side, 50
  SKIP t, side, 2
  ZONE row, ID(PAGE, ebx), 0
  mov esi, eax
  cmp ebx, [page_now]
  jne .other
  FILL row, C_SUB, 6
  and esi, IS_FOCUS
  OVER row, esi, 6
  CUT l, cell, row, 3                             ; the mark in front of it
  MIDDLE part, cell, 0, 18
  FILL part, C_HUE, 1
  SKIP l, row, 9
  jmp .icon
.other:
  OVER row, esi, 6
  SKIP l, row, 12
.icon:
  CUT l, cell, row, 19
  lea rcx, [cell]
  lea rax, [pages_i]
  mov edx, [rax + rbx * 4]
  ICON_IN rcx, edx, 19, C_TX
  SKIP l, row, 13
  SKIP r, row, 8
  MIDDLE row, row, 0, 36
  CUT t, cell, row, 20
  lea rax, [pages_n]
  mov rax, [rax + rbx * 8]
  mov r8d, T_BODY
  mov ecx, T_BOLD
  cmp ebx, [page_now]
  cmove r8d, ecx
  mov rdx, rax
  lea rcx, [cell]
  mov r9d, C_TX
  call d_text
  mov ecx, ebx
  call page_word
  TEXT row, T_SMALL, C_TX2, rax
FNEND

; page_word(ecx = PG_*) -> rax = what is on that page, in short
FN page_word, 32, rbx, rsi, rdi
  mov rbx, [draft_ptr]
  lea rax, [.words]
  movsxd rcx, dword [rax + rcx * 4]
  add rax, rcx
  mov rcx, rbx
  jmp rax
.cpus:
  mov eax, [rbx + set_t.model]
  imul eax, eax, model_t_size
  lea rsi, [models]
  add rsi, rax
  S_NEW
  cmp dword [rbx + set_t.cpus], 1
  je .one
  S_NUM [rbx + set_t.cpus]
  S_ADD " × "
.one:
  S_ADD [rsi + model_t.cpu]
  S_ADD ", "
  mov ecx, [rbx + set_t.mem]
  call mem_text
  S_END
  OUT
.gfx:
  call tell_graphics
  OUT
.disks:
  xor esi, esi                                    ; how many disks,
  xor edi, edi                                    ;   how many CD-ROM drives
  xor ecx, ecx
.disk:
  cmp ecx, [rbx + set_t.disks_n]
  jae .counted
  imul eax, ecx, disk_t_size
  inc ecx
  cmp dword [rbx + rax + set_t.disks + disk_t.cd], 0
  jne .cd
  inc esi
  jmp .disk
.cd:
  inc edi
  jmp .disk
.counted:
  S_NEW
  LEAW rcx, "No disk"
  test esi, esi
  jz .sayit
  LEAW rcx, "One disk"
  cmp esi, 1
  je .sayit
  S_NUM esi
  LEAW rcx, " disks"
.sayit:
  call s_add
  test edi, edi
  jz .end
  S_ADD ", "
  LEAW rcx, "one CD-ROM drive"
  cmp edi, 1
  je .drives
  S_NUM edi
  LEAW rcx, " CD-ROM drives"
.drives:
  call s_add
.end:
  S_END
  OUT
.net:
  call tell_network
  OUT
.sound:
  cmp dword [rbx + set_t.model], MODEL_CRIMSON
  LEAW rax, "Not in a POWER Series"
  jb .out
  LEAW rax, "Not in a Crimson"
  je .out
  call tell_sound
  OUT
.shares:
  mov esi, [rbx + set_t.shares_n]
  LEAW rax, "None"
  test esi, esi
  jz .out
  LEAW rax, "One folder"
  cmp esi, 1
  je .out
  S_NEW
  S_NUM esi
  S_ADD " folders"
  S_END
  OUT
.window:
  LEAW rax, "Windows' pointer"
  LEAW rcx, "Raw mouse"
  cmp dword [rbx + set_t.raw], 0
  cmovne rax, rcx
  OUT
.name:
  lea rax, [rbx + set_t.name]
  OUT
.more:
  lea rax, [rbx + set_t.options]
  cmp word [rax], 0
  jne .out
  LEAW rax, "More options, its own files"
.out:
  OUT
align 4
.words:
  dd .cpus - .words, .gfx - .words, .disks - .words, .net - .words, .sound - .words, .shares - .words
  dd .window - .words, .name - .words, .more - .words
FNEND

; mem_text(ecx = MiB): that, behind the text that is being put together
FN mem_text, 32, rbx
  mov ebx, ecx
  test ebx, 1023
  jz .gb
  S_NUM ebx
  S_ADD " MB"
  OUT
.gb:
  shr ebx, 10
  S_NUM ebx
  S_ADD " GB"
FNEND

; ── a page's parts ────────────────────────────────────────────────────────────
; ROW "title", "what it means" or 0, IC_*: a row from the page's top, and room below it; k_ctl is where its control goes
%macro ROW 2-3.nolist 0
  %ifstr %1
    %ifstr %2
      STEP ROW
      ST_NUM %3
      ST_WSTR %1
      ST_WSTR %2
    %else
      STEP ROWAT
      ST_NUM %3
      ST_WORDS %1
      ST_WORDS %2
    %endif
  %else
    STEP ROWAT
    ST_NUM %3
    ST_WORDS %1
    ST_WORDS %2
  %endif
  STEPPED
%endmacro
a_row:
  sub rsp, 40
  lea rcx, [page]
  call k_row
  SKIP t, page, 4
  add rsp, 40
  ret

; the controls, at the right of the row
%macro SEGS 2.nolist                              ; SEGS S_*, its texts
  STEP SEGS
  ST_NUM %1
  ST_BOX %2
  STEPPED
%endmacro
%macro TOGGLE 1.nolist                            ; TOGGLE S_*
  STEP TOGGLE
  ST_NUM %1
  STEPPED
%endmacro
%macro COMBO_OF 2.nolist                          ; COMBO_OF S_*, what is chosen
  COMBO k_ctl, %2, ID(COMBO, %1), 230
%endmacro
; ctl(ecx = S_*) -> r10 = its ctl_t, r11 = its number's place in the draft; keeps the rest but rax
ctl:
  mov eax, ecx
  imul eax, eax, ctl_t_size
  lea r10, [controls]
  add r10, rax
  mov eax, [r10 + ctl_t.at]
  mov r11, [draft_ptr]
  add r11, rax
  ret
; chosen(ecx = S_*) -> eax = which of its choices it has now, -1: none of them
chosen:
  call ctl
  mov eax, [r11]
  cmp dword [r10 + ctl_t.kind], V_LIST
  je .list
  cmp dword [r10 + ctl_t.kind], V_ALL
  jne .out
.list:
  mov r10, [r10 + ctl_t.list]
  mov r8d, eax
  xor eax, eax
.value:
  cmp [r10 + rax * 4], r8d
  je .out
  inc eax
  cmp eax, 4                                      ; (none has more texts than that)
  jb .value
  mov eax, -1
.out:
  ret
FN segs, 32, rbx, rsi
  mov ebx, ecx
  mov rsi, rdx
  call chosen
  mov r8d, eax
  mov r9d, ebx
  shl r9d, 24
  or r9d, CMD_SET
  lea rcx, [k_ctl]
  mov rdx, rsi
  call k_segs
FNEND
toggle:
  sub rsp, 40
  call ctl
  mov edx, [r11]
  xor eax, eax
  cmp dword [r10 + ctl_t.kind], V_FLOP
  sete al
  xor edx, eax
  mov r8d, ecx
  shl r8d, 24
  or r8d, CMD_SET
  lea rcx, [k_ctl]
  call k_toggle
  add rsp, 40
  ret
word_at:                                          ; rax = a text: what the row has instead of a control
  sub rsp, 40
  TEXT k_ctl, T_BODY | T_RIGHT, C_TX, rax
  add rsp, 40
  ret

; field(rcx = a text, edx = how many letters it can have, r8d = FLD_*, r9d = how wide, units): a field at the right of the row
FN field, 32 + 16, rbx, rsi, rdi
  mov rbx, rcx
  mov esi, edx
  mov edi, r8d
  CUT r, cell, k_ctl, r9d
  lea rcx, [cell]
  mov rdx, rbx
  mov r8d, esi
  mov r9d, edi
  and dword [rsp + 32], 0
  call ed_field
FNEND
; hint(rcx = a field's text, rdx = another, r8d = FLD_*): what stands in the field in cell while nothing else does
FN hint, 32, rbx, rsi
  mov rsi, rdx
  cmp word [rcx], 0
  jne .out
  shl r8d, 16
  or r8d, CMD_FIELD
  mov rax, [fr_now]
  cmp [rax + frame_t.focus], r8d
  je .out
  PAD part, cell, 11, 0
  TEXT part, T_BODY, C_TX3, rsi
.out:
FNEND
; label(rdx = a text): a field's name above it, from the page's top
FN label, 32, rbx
  mov rbx, rdx
  CUT t, cell, page, 20
  TEXT cell, T_BODY, C_TX, rbx
  SKIP t, page, 6
FNEND
; say(rdx = a text, r8d = T_*, r9d = its colour): in as many lines as it needs, from the page's top
FN say, 32, rbx, rsi, rdi
  mov rbx, rdx
  mov esi, r8d
  or esi, T_WRAP
  mov edi, r9d
  lea rcx, [page]
  mov rdx, rbx
  mov r8d, esi
  mov r9d, edi
  call d_text
  add [page + box_t.t], edx
FNEND
%macro SAY 1-3 T_BODY, C_TX2
  LEAW rdx, %1
  mov r8d, %2
  mov r9d, %3
  call say
%endmacro

; values(ecx = S_CPUS or S_MEM) -> rax = what a slider's places stand for, edx = its last place
values:
  lea rax, [many_cpus]
  mov edx, MANY_CPUS - 1
  cmp ecx, S_CPUS
  je .out
  lea rax, [mem_power]
  mov edx, MEM_POWER - 1
  mov r10, [draft_ptr]
  cmp dword [r10 + set_t.model], MODEL_CRIMSON
  jb .out
  lea rax, [mem_crimson]
  mov edx, MEM_CRIMSON - 1
  je .out
  lea rax, [mem_onyx]
  mov edx, MEM_ONYX - 1
.out:
  ret
; place_now(ecx = S_*) -> r8d = where its slider is, or the next place below; rax and edx as values
place_now:
  call values
  push rax
  call ctl
  pop rax
  mov r9d, [r11]
  mov r8d, edx
.place:
  cmp [rax + r8 * 4], r9d
  jbe .out
  dec r8d
  jnz .place
.out:
  ret
FN slider, 32 + 16, rbx, rsi, rdi
  mov ebx, ecx
  call place_now
  mov esi, r8d
  mov edi, edx
  cmp ebx, S_CPUS
  jne .mem
  S_NEW
  mov rcx, [draft_ptr]
  S_NUM [rcx + set_t.cpus]
  S_END
  jmp .text
.mem:
  mov rcx, [draft_ptr]
  call tell_mem
.text:
  mov rdx, rax
  lea rcx, [k_ctl]
  mov r8d, esi
  mov r9d, edi
  shl ebx, 16
  or ebx, CMD_SLIDE
  mov [rsp + 32], ebx
  call k_slider
FNEND

; ── the pages ─────────────────────────────────────────────────────────────────
FN page_cpus, 32, rbx, rsi
  mov rbx, [draft_ptr]
  imul esi, [rbx + set_t.model], model_t_size
  lea rax, [models]
  add rsi, rax
  ROW "Machine", "The IRIX on its disk is made for these boards"
  COMBO_OF S_MODEL, [rsi + model_t.name]
  cmp dword [rsi + model_t.cpus], 0
  jne .fixed
  ROW "Processors", "1, or 2 to 24 in steps of 2"
  mov ecx, S_CPUS
  call slider
  jmp .speed
.fixed:
  ROW "Processors", "As many as these boards have"
  S_NEW
  S_NUM [rbx + set_t.cpus]
  S_END
  call word_at
.speed:
  cmp dword [rbx + set_t.model], MODEL_CRIMSON
  je .crimson
  cmp dword [rbx + set_t.model], MODEL_ONYX4
  je .onyx
  ROW "Speed", "These boards have one speed"
  S_NEW
  S_NUM [rbx + set_t.mhz]
  S_ADD " MHz"
  S_END
  call word_at
  jmp .memory
.crimson:
  ROW "Speed", "What IRIX is told: a program runs as fast as this PC can"
  SEGS S_MHZ, t_mhz2
  jmp .memory
.onyx:
  ROW "Speed", "What IRIX is told: a program runs as fast as this PC can"
  SEGS S_MHZ, t_mhz4
.memory:
  call pc_memory
  S_NEW
  LEAW rcx, "16 to 256 MB"
  cmp dword [rbx + set_t.model], MODEL_CRIMSON
  jb .most
  LEAW rcx, "64 to 256 MB"
  je .most
  LEAW rcx, "64 MB to 16 GB"
.most:
  call s_add
  cmp dword [pc_mb], 0
  je .told
  S_ADD ". This PC has "
  mov ecx, [pc_mb]
  call mem_text
.told:
  S_END
  mov r9, rax
  ROW "Memory", r9
  mov ecx, S_MEM
  call slider
  cmp dword [rbx + set_t.cpus], 1
  je .out
  ROW "A Windows thread for each processor", "Off: they take turns on one thread, which is slower"
  TOGGLE S_THREADS
.out:
  call other_boards
FNEND

; other_boards: below a page's rows, what the Onyx's PROM does after a change of its boards, if this is one and it knows
; them already (docs/ip19.md, "The PROM's record of the boards")
FN other_boards, 32, rbx, rsi
  mov rbx, [draft_ptr]
  mov rsi, [before_ptr]
  mov eax, [rbx + set_t.model]
  cmp eax, MODEL_ONYX4
  jb .out
  cmp eax, [rsi + set_t.model]
  jne .out
  mov eax, [rbx + set_t.cpus]
  xor eax, [rsi + set_t.cpus]
  mov ecx, [rbx + set_t.mem]
  xor ecx, [rsi + set_t.mem]
  or eax, ecx
  mov ecx, [rbx + set_t.pipes]
  xor ecx, [rsi + set_t.pipes]
  or eax, ecx
  jz .out
  mov rcx, rbx
  call nvram_there
  test eax, eax
  jz .out
  SKIP t, page, 10
  SAY "The Onyx's PROM keeps a list of its boards. After a change it says what is different and waits for Enter, at every start, until “update” is typed in its Command Monitor.", T_SMALL
.out:
FNEND

; pc_memory: this PC's memory, MiB, in pc_mb
FN pc_memory, 32 + 16
  cmp dword [pc_mb], 0
  jne .out
  mov qword [rsp + 40], 0
  lea rcx, [rsp + 40]                             ; (KiB)
  call GetPhysicallyInstalledSystemMemory
  mov rax, [rsp + 40]
  shr rax, 10
  mov [pc_mb], eax
.out:
FNEND

FN page_gfx, 32, rbx, rsi
  mov rbx, [draft_ptr]
  LEAW r8, "RealityEngine"
  LEAW rax, "RealityEngine²"
  cmp dword [rbx + set_t.model], MODEL_ONYX4
  cmovae r8, rax
  ROW r8, "Off: the machine has its serial console only"
  TOGGLE S_GRAPHICS
  cmp dword [rbx + set_t.bare], 0
  je .there
  SKIP t, page, 6
  SAY "Its PROM and IRIX are in the machine's console, a tab of its own."
  OUT
.there:
  mov rcx, rbx
  call most_pipes
  mov esi, eax
  cmp esi, 1
  jne .displays
  LEAW r9, "A Crimson has one"
  LEAW rax, "With more than 4 processors there is room for one"
  cmp dword [rbx + set_t.model], MODEL_CRIMSON
  cmovne r9, rax
  ROW "Displays", r9
  LEAW rax, "1"
  call word_at
  jmp .managers
.displays:
  ROW "Displays", "A graphics pipe drives each"
  lea rdx, [t_two]
  lea rax, [t_three]
  cmp esi, 3
  cmove rdx, rax
  mov ecx, S_PIPES
  call segs
  cmp dword [rbx + set_t.pipes], 1
  je .managers
  ROW "Where they are", "In the machine's window"
  SEGS S_APART, t_apart
.managers:
  ROW "Raster managers", "More of them: larger desktops, smoother edges"
  SEGS S_RMS, t_rms
  ROW "Texture memory", "The type of the raster managers"
  SEGS S_RMTYPE, t_rmtype
  ROW "Desktop size", "Also in the menu of the machine's window"
  mov ecx, [rbx + set_t.w]
  mov edx, [rbx + set_t.h]
  call size_text
  COMBO_OF S_SIZE, rax
  ROW "Refresh rate", "At your monitor's rate, programs that count frames run faster"
  SEGS S_REFRESH, t_refresh
  ROW "Drawing", "SGI's own microcode is closer to the hardware, and slower"
  SEGS S_EXACT, t_exact
  call other_boards
FNEND

; size_text(ecx = width, edx = height) -> rax
FN size_text, 32, rbx, rsi
  mov ebx, ecx
  mov esi, edx
  S_NEW
  S_NUM ebx
  S_ADD " × "
  S_NUM esi
  shl esi, 16
  or esi, ebx
  cmp esi, SGIS
  jne .end
  S_ADD ", SGI's own"
.end:
  S_END
FNEND

; ── disks and CDs ──
; a line of the card (from its top) in row, with what is in it: esi = its number, 0 on; r8d = its icon.  Then row is the
; rest, and part where its buttons go
FN card_line, 32, rbx
  mov ebx, r8d
  CUT t, row, card, ROW_H + 1
  test esi, esi
  jz .first
  CUT t, cell, row, 1
  FILL cell, C_LINE
.first:
  SKIP l, row, 16
  SKIP r, row, 14
  CUT l, cell, row, 20
  ICON_IN cell, ebx, 20, C_TX
  SKIP l, row, 14
  MIDDLE part, row, 0, 34
FNEND
; card_open(ecx = how many lines): a card with that many, from the page's top; card = its inside
FN card_open, 32, rbx
  mov ebx, ecx
  PX eax, ROW_H + 1
  imul eax, ebx
  PX ecx, 2
  add eax, ecx
  CUTP t, card, page, eax
  lea rcx, [card]
  call k_card
  PAD card, card, 1, 1
FNEND
; two_lines(rdx = a title, r8 = what is below it): in row, as far as the buttons in part
FN two_lines, 32, rbx, rsi
  mov rbx, rdx
  mov rsi, r8
  mov eax, [part + box_t.r]
  mov [row + box_t.r], eax
  MIDDLE row, row, 0, 37
  CUT t, cell, row, 20
  TEXT cell, T_BODY, C_TX, rbx
  SKIP t, row, 1
  TEXT row, T_SMALL, C_TX2, rsi
FNEND
%macro DISK_ID 2                                  ; DISK_ID register, DO_*: that, for the disk esi
  mov %1, esi
  shl %1, 20
  or %1, CMD_DISK | (%2) << 16
%endmacro

FN page_disks, 32, rbx, rsi, rdi
  mov rbx, [draft_ptr]
  mov ecx, [rbx + set_t.disks_n]
  test ecx, ecx
  jz .buttons
  call card_open
  xor esi, esi
.disk:
  imul edi, esi, disk_t_size
  lea rdi, [rbx + rdi + set_t.disks]
  mov r8d, IC_HDD
  mov eax, IC_DISC
  cmp dword [rdi + disk_t.cd], 0
  cmovne r8d, eax
  call card_line
  CUT l, cell, row, 34
  S_NEW
  mov ecx, [rdi + disk_t.unit]
  call unit_text
  S_END
  TEXT cell, T_MONO, C_TX2, rax
  SKIP l, row, 14
  DISK_ID r9d, DO_MORE
  CUTBUTTON r, part, 0, IC_MORE | K_BARE, r9d
  DISK_ID r9d, DO_CHANGE
  cmp dword [rdi + disk_t.cd], 0
  jne .cd
  CUTBUTTON r, part, "Change", 0, r9d
  mov rcx, rdi
  call disk_text
  mov r8, rax
  lea rcx, [rdi + disk_t.path]
  call w_file
  mov rdx, rax
  jmp .texts
.cd:
  CUTBUTTON r, part, "Insert", K_DROP, r9d
  LEAW r8, "Empty at the start"
  cmp word [rdi + disk_t.path], 0
  je .drive
  S_NEW
  S_ADD "In it at the start: "
  lea rcx, [rdi + disk_t.path]
  call w_file
  S_ADD rax
  S_END
  mov r8, rax
.drive:
  LEAW rdx, "CD-ROM drive"
.texts:
  call two_lines
  inc esi
  cmp esi, [rbx + set_t.disks_n]
  jb .disk
  SKIP t, page, 12
.buttons:
  CUT t, row, page, 34
  cmp dword [rbx + set_t.disks_n], DISKS
  jb .room
  call k_off_begin
.room:
  CUTBUTTON l, row, "Add a disk", IC_PLUS | K_DROP, ID(DISK, DO_ADD)
  CUTBUTTON l, row, "Add a CD-ROM drive", IC_PLUS, ID(DISK, DO_ADDCD)
  call k_off_end
  SKIP t, page, 20
  ROW "Keep changes to the disks", "Off: each run starts from the same disks, for trying things out"
  TOGGLE S_KEEP
FNEND

; disk_text(rcx = disk_t) -> rax = how large its file is, and what it is for
FN disk_text, 32, rbx, rsi
  mov rbx, rcx
  S_NEW
  cmp dword [rbx + disk_t.make], 0
  je .there
  S_ADD "New and empty, "
  S_NUM [rbx + disk_t.make]
  S_ADD " GB: its file grows as it fills"
  jmp .end
.there:
  lea rcx, [path]
  mov rdx, [draft_ptr]
  lea rdx, [rdx + mach_t.folder]
  lea r8, [rbx + disk_t.path]
  call path_whole
  lea rcx, [path]
  call file_bytes
  test rax, rax
  js .gone
  mov rcx, rax
  call s_gb
  cmp dword [rbx + disk_t.unit], 0x01
  jne .end
  S_ADD ". The machine starts from this disk"
.end:
  S_END
  OUT
.gone:
  S_ADD "Its file is gone"
  S_END
FNEND

; ── the network ──
FN page_net, 32, rbx, rsi
  mov rbx, [draft_ptr]
  cmp dword [nets_n], 0
  jge .looked
  call nets_look
.looked:
  LEAW rsi, "None"
  mov eax, [rbx + set_t.ether]
  test eax, eax
  jz .word
  LEAW rsi, "Automatic"
  cmp eax, ETHER_AUTO
  je .word
  lea rsi, [rbx + set_t.adapter]
.word:
  ROW "Network", "An adapter of this PC: the machine is on its network like any other"
  COMBO_OF S_ETHER, rsi
  cmp dword [rbx + set_t.ether], ETHER_NONE
  je .out
  cmp dword [npcap], 0
  jne .cable
  ROW "Npcap isn't installed on this PC", "The network needs it. It is on npcap.com, free for your own use", IC_WARN
.cable:
  cmp dword [rbx + set_t.ether], ETHER_AUTO
  jne .address
  cmp byte [nets_live], 0
  jne .address
  ROW "This PC isn't connected by a cable now", "The machine joins the network once it is. Wi-Fi can't carry a second computer", IC_WARN
.address:
  ROW "Station address", "One of its own, if several emulated machines are on the network"
  lea rcx, [rbx + set_t.mac]
  mov edx, 24
  mov r8d, FLD_MAC
  mov r9d, 230
  call field
  lea rcx, [rbx + set_t.mac]
  mov r8d, FLD_MAC
  LEAW rdx, "The board's own"
  call hint
  SKIP t, page, 6
  SAY "The machine's name and address on the network are set in IRIX, as on the real machine."
.out:
FNEND

; nets_look: this PC's Ethernet adapters, by the names that Windows shows, and whether Npcap is there (host/net.asm)
FN nets_look, 32 + 32, rbx, rsi, rdi
  mov dword [nets_n], 0
  mov byte [nets_live], 0
  lea rcx, [path2]
  mov edx, PATHS
  call GetSystemDirectoryW
  lea rcx, [path2]
  lea rdx, [path2]
  lea r8, [w_npcap]
  call path_join
  lea rcx, [path2]
  call file_there
  mov [npcap], eax
  lea rcx, [s_iphlp]
  call LoadLibraryA
  mov rcx, rax
  lea rdx, [s_adapters]
  call GetProcAddress
  mov rsi, rax
  test rax, rax
  jz .out
  mov ecx, 256 << 10
  call os_valloc
  mov rdi, rax
  test rax, rax
  jz .out
  mov dword [rsp + 40], 256 << 10
  xor ecx, ecx                                    ; AF_UNSPEC
  mov edx, 0xf                                    ; without the addresses
  xor r8d, r8d
  mov r9, rdi
  lea rax, [rsp + 40]
  mov [rsp + 32], rax
  call rsi
  test eax, eax
  jnz .free
  mov rbx, rdi                                    ; IP_ADAPTER_ADDRESSES
.adapter:
  mov esi, [nets_n]
  cmp esi, NETS
  jae .free
  cmp dword [rbx + 100], 6                        ; IfType: IF_TYPE_ETHERNET_CSMACD
  jne .next
  mov rdx, [rbx + 72]                             ; FriendlyName
  test rdx, rdx
  jz .next
  mov ecx, esi
  shl ecx, 8
  lea rax, [nets]
  add rcx, rax
  mov r8d, 124
  call w_copy
  cmp dword [rbx + 104], 1                        ; OperStatus: IfOperStatusUp
  sete al
  or [nets_live], al
  lea rcx, [nets_up]
  mov [rcx + rsi], al
  inc dword [nets_n]
.next:
  mov rbx, [rbx + 8]
  test rbx, rbx
  jnz .adapter
.free:
  mov rcx, rdi
  call os_vfree
.out:
FNEND

; ── sound, serial ports ──
FN page_sound, 32, rbx, rsi
  mov rbx, [draft_ptr]
  cmp dword [rbx + set_t.model], MODEL_ONYX4
  jae .onyx
  SAY "Sound and more serial ports are on a board that only the Onyx takes."
  SKIP t, page, 8
  SAY "The machine's first serial port is its console, a tab of its own."
  OUT
.onyx:
  ROW "Sound", "IRIX has it when the software of its Audio/Serial Option is installed"
  mov eax, [rbx + set_t.sound]
  cmp eax, SOUND_ONLY
  ja .ports
  lea rcx, [t_sound]
  mov rax, [rcx + rax * 8]
  COMBO_OF S_SOUND, rax
.ports:
  SKIP t, page, 10
  CUT t, cell, page, 20
  TEXT cell, T_BOLD, C_TX, "Serial ports"
  SKIP t, page, 2
  SAY "COM3 is a serial port of this PC, pipe:NAME is for a terminal program, and loop joins a port's lines to each other.", T_SMALL
  SKIP t, page, 10
  xor esi, esi
.port:
  S_NEW
  S_ADD "Port "
  lea ecx, [rsi + 72]
  call s_num
  S_END
  mov r8, rax
  ROW r8, 0
  imul ecx, esi, 64 * 2
  lea rax, [rbx + set_t.ports]
  add rcx, rax
  mov edx, 64
  lea r8d, [rsi + FLD_PORT]
  mov r9d, 230
  call field
  imul ecx, esi, 64 * 2
  lea rax, [rbx + set_t.ports]
  add rcx, rax
  lea r8d, [rsi + FLD_PORT]
  LEAW rdx, "Nothing"
  call hint
  inc esi
  cmp esi, 6
  jb .port
FNEND

; ── shared folders ──
FN page_shares, 32, rbx, rsi, rdi
  mov rbx, [draft_ptr]
  SAY "A shared folder of this PC is in IRIX's folder /host. IRIX is set up for that once, while it runs: in the menu “Files” of the machine's tab."
  SKIP t, page, 14
  mov ecx, [rbx + set_t.shares_n]
  test ecx, ecx
  jz .button
  call card_open
  xor esi, esi
.share:
  imul edi, esi, share_t_size
  lea rdi, [rbx + rdi + set_t.shares]
  mov r8d, IC_SHARED
  call card_line
  mov r9d, esi
  shl r9d, 20
  or r9d, CMD_SHARE | SH_REMOVE << 16
  CUTBUTTON r, part, 0, IC_TRASH | K_BARE, r9d
  mov r9d, esi
  shl r9d, 20
  or r9d, CMD_SHARE | SH_WRITE << 16
  lea rcx, [part]
  lea rdx, [t_share]
  xor r8d, r8d
  cmp dword [rdi + share_t.ro], 0
  setne r8b
  call k_segs
  PX eax, 230                                     ; (as wide as those two are, and some room)
  sub [part + box_t.r], eax
  lea rcx, [rdi + share_t.path]
  call w_file
  mov rdx, rax
  cmp word [rax], 0                               ; (a whole drive: "D:\")
  jne .name
  lea rdx, [rdi + share_t.path]
.name:
  lea r8, [rdi + share_t.path]
  call two_lines
  inc esi
  cmp esi, [rbx + set_t.shares_n]
  jb .share
  SKIP t, page, 12
.button:
  CUT t, row, page, 34
  cmp dword [rbx + set_t.shares_n], SHARES
  jae .out
  CUTBUTTON l, row, "Add a folder", IC_PLUS, ID(SHARE, SH_ADD)
.out:
FNEND

; ── the window, the keys ──
FN page_window, 32, rbx, rsi
  ROW "Raw mouse", "The mouse's own steps, without the speed that Windows gives its pointer"
  TOGGLE S_RAW
  SKIP t, page, 10
  CUT t, cell, page, 20
  TEXT cell, T_BOLD, C_TX, "Keys"
  SKIP t, page, 8
  push KEYS_N
  pop rcx
  PX eax, 41
  imul eax, ecx
  PX ecx, 2
  add eax, ecx
  CUTP t, card, page, eax
  lea rcx, [card]
  call k_card
  PAD card, card, 1, 1
  xor ebx, ebx
.key:
  CUT t, row, card, 41
  test ebx, ebx
  jz .first
  CUT t, cell, row, 1
  FILL cell, C_LINE
.first:
  PAD row, row, 16, 0
  CUT l, cell, row, 190
  lea rsi, [keys]
  mov eax, ebx
  shl eax, 4
  add rsi, rax
  TEXT cell, T_BOLD, C_TX, [rsi]
  TEXT row, T_BODY, C_TX2, [rsi + 8]
  inc ebx
  cmp ebx, KEYS_N
  jb .key
FNEND
%assign keys_n 0
%macro KEYS 2
  %assign keys_n keys_n + 1
  ADDRS %%a, %%b
  WSTR %%a, %1
  WSTR %%b, %2
%endmacro
keys: ADDRS
  KEYS "A click into its screen", "Mouse and keyboard belong to IRIX"
  KEYS "Ctrl+Alt", "They belong to Windows again"
  KEYS "Ctrl+Alt+Enter", "The machine fills the whole screen, or its tab again"
  KEYS "Ctrl+Shift+C, Ctrl+Shift+V", "In a console: copy, and paste"
KEYS_N equ keys_n
section .text

; ── its name, notes ──
FN page_name, 32 + 16, rbx
  mov rbx, [draft_ptr]
  LEAW rdx, "Name"
  call label
  CUT t, row, page, 34
  CUT l, cell, row, 360
  lea rcx, [cell]
  lea rdx, [rbx + set_t.name]
  mov r8d, 64
  mov r9d, FLD_NAME
  and dword [rsp + 32], 0
  call ed_field
  SKIP t, page, 18
  LEAW rdx, "Notes"
  call label
  CUT t, cell, page, 300
  lea rcx, [cell]
  lea rdx, [rbx + set_t.notes]
  mov r8d, 1024
  mov r9d, FLD_NOTES
  mov dword [rsp + 32], Z_LINES
  call ed_field
FNEND

; ── the rest ──
FN page_more, 32 + 16, rbx, rsi, rdi
  mov rbx, [draft_ptr]
  LEAW rdx, "More options"
  call label
  CUT t, cell, page, 34
  lea rcx, [cell]
  lea rdx, [rbx + set_t.options]
  mov r8d, 256
  mov r9d, FLD_MORE
  and dword [rsp + 32], 0
  call ed_field
  SKIP t, page, 6
  SAY "As on B2R's command line. They are put at the end of what starts this machine:", T_SMALL
  SKIP t, page, 8
  mov rcx, rbx
  call mach_line
  ; the command: a card as high as it needs
  BOXCOPY card, page
  PAD card, card, 14, 0
  mov r8d, [card + box_t.r]
  sub r8d, [card + box_t.l]
  mov rcx, [cmd_line_ptr]
  mov edx, T_MONO
  call tx_height
  PX ecx, 24
  add eax, ecx
  CUTP t, card, page, eax
  lea rcx, [card]
  call k_card
  PAD card, card, 14, 12
  mov rax, [cmd_line_ptr]
  TEXT card, T_MONO | T_WRAP, C_TX2, rax
  SKIP t, page, 8
  CUT t, row, page, 34
  CUTBUTTON l, row, "Copy", IC_COPY, ID(SAVE, 1)
  SKIP t, page, 20
  ; its own files instead of the usual ones
  CUT t, cell, page, 20
  TEXT cell, T_BOLD, C_TX, "Files of its own"
  SKIP t, page, 8
  xor esi, esi
.file:
  imul edi, esi, PATHS * 2
  lea rax, [rbx + set_t.nvram]
  add rdi, rax
  LEAW r9, "As usual: in the machine's folder"
  test esi, esi
  jz .where
  xor edx, edx                                    ; (PROM_BOOT; the other two have the numbers that they have here)
  cmp esi, 1
  cmovne edx, esi
  mov rcx, rbx
  call prom_of
  LEAW r9, "As usual: from the library"
  test rax, rax
  jnz .where
  LEAW r9, "Not in the library yet: add it under PROM files"
.where:
  mov rax, rdi
  cmp word [rdi], 0
  cmovne r9, rax
  lea rax, [files_n]
  mov r8, [rax + rsi * 8]
  ROW r8, r9
  MIDDLE part, k_ctl, 0, 34
  mov r9d, esi
  shl r9d, 16
  or r9d, CMD_BROWSE
  CUTBUTTON r, part, "Change", 0, r9d
  cmp word [rdi], 0
  je .next
  lea r9d, [rsi + BR_USUAL]
  shl r9d, 16
  or r9d, CMD_BROWSE
  CUTBUTTON r, part, "As usual", K_BARE, r9d
.next:
  inc esi
  cmp esi, 4
  jb .file
FNEND
section .rdata
CHOICES files_n, "NVRAM", "The processor board's PROM", "The I/O board's PROM", "The graphics' PROM"
section .text

; ── changes ───────────────────────────────────────────────────────────────────
; do_SET(rcx = frame, edx = S_* << 8 | which choice)
FN do_SET, 32, rbx, rsi
  mov rbx, rcx
  movzx esi, dl
  mov ecx, edx
  shr ecx, 8
  cmp ecx, S_NEW_ONES
  jb .ours
  mov rcx, rbx
  call new_set
  OUT
.ours:
  call ctl
  mov eax, [r10 + ctl_t.kind]
  cmp eax, V_FLIP
  jae .other
  cmp eax, V_NUMBER
  je .value
  mov r8, [r10 + ctl_t.list]
  mov esi, [r8 + rsi * 4]
  cmp eax, V_ALL
  jne .value
  mov [r11 + 4], esi                              ; (PIPES of them)
  mov [r11 + 8], esi
.value:
  mov [r11], esi
  jmp .fit
.other:
  cmp eax, V_OWN
  je .own
  xor dword [r11], 1
  jmp .fit
.own:
  cmp ecx, S_SIZE
  jne .net
  cmp esi, DESKTOPS                               ; (it stays as it is)
  jae .fit
  lea r8, [desktops]
  mov eax, [r8 + rsi * 4]
  movzx ecx, ax
  shr eax, 16
  mov [r11], ecx                                  ; (.w and .h)
  mov [r11 + 4], eax
  jmp .fit
.net:                                             ; 0: none, 1: automatic, 2 and on: that adapter
  mov eax, ETHER_NAME
  cmp esi, eax
  cmova esi, eax
  mov [r11], esi
  jb .fit
  movzx eax, dl
  sub eax, 2
  cmp eax, [nets_n]
  jae .fit                                        ; (the one it has)
  shl eax, 8
  lea rdx, [nets]
  add rdx, rax
  mov rcx, [draft_ptr]
  lea rcx, [rcx + set_t.adapter]
  mov r8d, 128
  call w_copy
.fit:
  mov rcx, [draft_ptr]
  call set_fit
FNEND

; do_SLIDE(rcx = frame, edx = S_*, r8d = A_*)
FN do_SLIDE, 32, rbx, rsi, rdi, r12
  mov rbx, rcx
  mov esi, edx
  mov edi, r8d
  mov ecx, edx
  call place_now                                  ; rax = the values, edx = the last place, r8d = where it is
  mov r12, rax
  cmp edi, A_LESS
  je .less
  cmp edi, A_MORE
  je .more
  cmp edi, A_MOVE
  ja .out
  test edi, edi
  jz .out
  mov rcx, rbx
  call k_slid
  mov r8d, eax
  jmp .value
.less:
  sub r8d, 1
  adc r8d, 0
  jmp .value
.more:
  cmp r8d, edx
  adc r8d, 0
.value:
  mov edi, [r12 + r8 * 4]
  mov ecx, esi
  call ctl
  mov [r11], edi
  mov rcx, [draft_ptr]
  call set_fit
.out:
FNEND

; ── menus of choices ──
IT_GREY    equ 0x40000                            ; (menu.asm)
; do_COMBO(rcx = frame, edx = S_*)
FN do_COMBO, 32, rbx, rsi, rdi, r12, r13
  mov rbx, rcx
  mov esi, edx
  cmp edx, S_NEW_ONES
  jae .new
  call menu_new
  xor edi, edi
  cmp esi, S_MODEL
  je .model
  cmp esi, S_SIZE
  je .size
  cmp esi, S_ETHER
  je .net
.sound:
  call .marked
  mov ecx, edi
  lea rax, [t_sound]
  mov rcx, [rax + rcx * 8]
  xor r9d, r9d
  call menu_add
  inc edi
  cmp edi, 3
  jb .sound
.open:
  mov rcx, rbx
  mov edx, esi
  shl edx, 16
  or edx, CMD_COMBO
  xor r8d, r8d
  call menu_open
  OUT
.new:
  call new_combo
  OUT
.marked:                                          ; edi = a choice -> edx = the mark before it, r8d = what it does
  mov ecx, esi
  call ctl
  mov eax, [r11]
.mark:                                            ; (... eax = the chosen one)
  xor edx, edx
  mov ecx, IC_CHECK
  cmp eax, edi
  cmove edx, ecx
  mov r8d, esi
  shl r8d, 8
  or r8d, edi
  shl r8d, 16
  or r8d, CMD_SET
  ret
.model:
  call .marked
  imul eax, edi, model_t_size
  lea rcx, [models]
  mov rcx, [rcx + rax + model_t.name]
  xor r9d, r9d
  call menu_add
  inc edi
  cmp edi, MODELS
  jb .model
  jmp .open

.size:                                            ; the sizes, with those greyed that take more raster managers
  mov rcx, [draft_ptr]
  mov r12d, [rcx + set_t.h]
  shl r12d, 16
  or r12d, [rcx + set_t.w]
  xor ecx, ecx
  lea rdx, [desktops]
.known:
  cmp [rdx + rcx * 4], r12d
  je .sizes
  inc ecx
  cmp ecx, DESKTOPS
  jb .known
  mov rcx, [draft_ptr]
  mov ecx, [rcx + set_t.w]                        ; another one, from a window's menu: that first
  mov rdx, [draft_ptr]
  mov edx, [rdx + set_t.h]
  call size_text
  mov rcx, rax
  mov edx, IC_CHECK
  mov r8d, ID(SET, S_SIZE << 8 | 255)
  xor r9d, r9d
  call menu_add
.sizes:
  lea rdx, [desktops]
  mov r13d, [rdx + rdi * 4]
  movzx ecx, r13w
  mov edx, r13d
  shr edx, 16
  call size_text
  mov [size_was], rax
  movzx ecx, r13w
  mov edx, r13d
  shr edx, 16
  call vof_rms
  mov [size_rms], eax
  or eax, -1
  cmp r12d, r13d
  cmove eax, edi
  call .mark
  xor r9d, r9d
  mov eax, [size_rms]
  mov rcx, [draft_ptr]
  cmp eax, [rcx + set_t.rms]
  jbe .fits
  mov edx, IT_GREY
  LEAW r9, "2 raster managers"
  cmp eax, 2
  je .fits
  LEAW r9, "4 raster managers"
.fits:
  mov rcx, [size_was]
  call menu_add
  inc edi
  cmp edi, DESKTOPS
  jb .sizes
  jmp .open

.net:                                             ; none, automatic, the PC's adapters
  mov rax, [draft_ptr]
  mov eax, [rax + set_t.ether]
  mov [net_now], eax
  call .netmark
  ENTRY "None", edx, r8d
  inc edi
  call .netmark
  ENTRY "Automatic: the first that is connected", edx, r8d
  call menu_line
.adapter:
  inc edi
  mov r12d, edi
  sub r12d, 2
  cmp r12d, [nets_n]
  jae .open
  shl r12d, 8
  lea rax, [nets]
  add r12, rax
  or eax, -1
  cmp dword [net_now], ETHER_NAME
  jne .unlike
  mov rcx, r12
  mov rdx, [draft_ptr]
  lea rdx, [rdx + set_t.adapter]
  call w_same
  mov eax, -1
  cmove eax, edi
.unlike:
  call .mark
  xor r9d, r9d
  lea ecx, [rdi - 2]
  lea rax, [nets_up]
  cmp byte [rax + rcx], 0
  jne .up
  LEAW r9, "not connected"
.up:
  mov rcx, r12
  call menu_add
  jmp .adapter
.netmark:
  mov eax, [net_now]
  jmp .mark
FNEND
section .bss
size_was:  resq 1
size_rms:  resd 1
net_now:   resd 1
section .text

; ── disks ──
; do_DISK(rcx = frame, edx = a disk's number * 16 + DO_*, or DISK_* + ...); then they are in the order of their numbers again
FN do_DISK, 32, rbx, rsi, rdi
  call disk_do
  xor ebx, ebx                                    ; so many are in order
.next:
  inc ebx
  mov rax, [draft_ptr]
  cmp ebx, [rax + set_t.disks_n]
  jge .out
  imul edi, ebx, disk_t_size
  mov rax, [draft_ptr]
  lea rax, [rax + set_t.disks]
  add rdi, rax
.before:                                          ; this one goes before those with a higher number
  mov eax, [rdi + disk_t.unit]
  cmp eax, [rdi - disk_t_size + disk_t.unit]
  jae .next
  lea rsi, [rdi - disk_t_size]
  mov ecx, disk_t_size / 8
.swap:
  mov rax, [rsi + rcx * 8 - 8]
  xchg rax, [rdi + rcx * 8 - 8]
  mov [rsi + rcx * 8 - 8], rax
  dec ecx
  jnz .swap
  mov rdi, rsi
  mov rax, [draft_ptr]
  lea rax, [rax + set_t.disks]
  cmp rdi, rax
  ja .before
  jmp .next
.out:
FNEND

FN disk_do, 32, rbx, rsi, rdi, r12, r13
  mov rbx, rcx
  mov esi, edx
  test edx, DISK_NEW
  jnz .empty_one
  test edx, DISK_USED | DISK_UNIT
  jnz .chosen
  mov r12d, edx
  shr r12d, 4                                     ; its number
  imul edi, r12d, disk_t_size
  mov rax, [draft_ptr]
  lea rax, [rax + set_t.disks]
  add rdi, rax                                    ; its disk_t
  and esi, 15
  lea rax, [.table]
  movsxd rcx, dword [rax + rsi * 4]
  add rax, rcx
  jmp rax
.chosen:
  movzx edi, dh
  and edi, 15
  imul edi, edi, disk_t_size
  mov rax, [draft_ptr]
  lea rax, [rax + set_t.disks]
  add rdi, rax
  movzx eax, dl
  test edx, DISK_UNIT
  jz .used
  mov [rdi + disk_t.unit], eax
  OUT
.used:                                            ; a CD that was used before
  imul eax, eax, PATHS * 2
  mov rdx, [lib_cds_ptr]
  add rdx, rax
  lea rcx, [rdi + disk_t.path]
  call keep_path
  OUT

.change:
  cmp dword [rdi + disk_t.cd], 0
  jne .insert
.image:
  LEAW r8, "A disk image"
  LEAW rax, "A CD image for the CD-ROM drive"
  cmp dword [rdi + disk_t.cd], 0
  cmovne r8, rax
  xor edx, edx                                    ; DP_IMAGE
  jmp .pick
.folder:
  LEAW r8, "A folder for the CD-ROM drive"
  mov edx, 1                                      ; DP_FOLDER
.pick:
  mov rcx, [rbx + frame_t.hwnd]
  call dlg_pick
  mov r13, rax
  test rax, rax
  jz .out
  lea rcx, [rdi + disk_t.path]
  mov rdx, rax
  call keep_path
  and dword [rdi + disk_t.make], 0
  cmp dword [rdi + disk_t.cd], 0
  je .picked
  mov rcx, r13
  call cd_used
.picked:
  mov rcx, r13
  call os_vfree
  OUT
.eject:
  mov word [rdi + disk_t.path], 0
  OUT

.insert:                                          ; what can be in a CD-ROM drive
  call menu_new
  mov ecx, DO_IMAGE
  call .own
  ENTRY "A CD image", IC_DISC, r8d
  mov ecx, DO_FOLDER
  call .own
  ENTRY "A folder as a CD", IC_FOLDER, r8d
  call menu_line
  xor esi, esi
.cd:
  imul eax, esi, PATHS * 2
  mov r13, [lib_cds_ptr]
  add r13, rax
  cmp word [r13], 0
  je .cds
  mov rcx, r13
  call w_file
  mov rcx, rax
  xor edx, edx
  mov r8d, r12d
  shl r8d, 8
  lea r8d, [r8 + rsi + DISK_USED]
  shl r8d, 16
  or r8d, CMD_DISK
  xor r9d, r9d
  call menu_add
  inc esi
  cmp esi, 5
  jb .cd
.cds:
  call menu_line
  cmp word [rdi + disk_t.path], 0
  je .hang
  mov ecx, DO_EMPTY
  call .own
  ENTRY "Nothing", IC_EJECT, r8d
.hang:                                            ; under the button it is about
  mov ecx, DO_CHANGE
.under:
  call .own
  mov rcx, rbx
  mov edx, r8d
  mov r8d, 200
  call menu_open
  OUT
.own:                                             ; ecx = DO_* -> r8d = that, for this disk
  mov r8d, r12d
  shl r8d, 4
  or r8d, ecx
  shl r8d, 16
  or r8d, CMD_DISK
  ret

.more:
  call menu_new
  mov ecx, DO_NUMBER
  call .own
  ENTRY "Another SCSI number", 0, r8d
  call menu_line
  mov ecx, DO_REMOVE
  call .own
  LEAW rcx, "Take it out"
  xor r9d, r9d
  mov edx, IC_TRASH
  call menu_add
  mov ecx, DO_MORE
  jmp .under

.number:                                          ; the numbers that are free, and its own
  call menu_new
  LEAW rcx, "Controller and number"
  call menu_head
  xor esi, esi
.unit:
  lea rax, [units]
  movzx r13d, byte [rax + rsi]
  cmp r13d, [rdi + disk_t.unit]
  je .free
  mov ecx, r13d
  call unit_used
  jnz .taken
.free:
  S_NEW
  mov ecx, r13d
  call unit_text
  S_END
  mov rcx, rax
  xor edx, edx
  mov eax, IC_CHECK
  cmp r13d, [rdi + disk_t.unit]
  cmove edx, eax
  mov r8d, r12d
  shl r8d, 8
  or r8d, r13d
  or r8d, DISK_UNIT
  shl r8d, 16
  or r8d, CMD_DISK
  xor r9d, r9d
  call menu_add
.taken:
  inc esi
  cmp esi, UNITS
  jb .unit
  mov ecx, DO_MORE
  jmp .under

.remove:                                          ; out of the machine; its file stays
  mov rdx, [draft_ptr]
  mov ecx, [rdx + set_t.disks_n]
  dec ecx
  js .out
  mov [rdx + set_t.disks_n], ecx
  sub ecx, r12d
  jbe .out
  imul ecx, ecx, disk_t_size / 4
  lea rsi, [rdi + disk_t_size]
  rep movsd
  OUT

.add:                                             ; one more disk: which
  call menu_new
  ENTRY "An image that exists", IC_FOLDER, ID(DISK, DO_THERE)
  LEAW rcx, "New and empty"
  call menu_head
  xor esi, esi
.gb:
  lea rax, [new_gb]
  movzx r13d, byte [rax + rsi]
  test r13d, r13d
  jz .gbs
  S_NEW
  S_NUM r13d
  S_ADD " GB"
  S_END
  mov rcx, rax
  mov edx, IC_HDD
  lea r8d, [r13 + DISK_NEW]
  shl r8d, 16
  or r8d, CMD_DISK
  xor r9d, r9d
  call menu_add
  inc esi
  jmp .gb
.gbs:
  mov rcx, rbx
  mov edx, ID(DISK, DO_ADD)
  mov r8d, 220
  call menu_open
  OUT
.empty_one:
  movzx r13d, dl
  xor ecx, ecx
  call another
  mov rdi, rax
  test rax, rax
  jz .out
  mov [rdi + disk_t.make], r13d
  lea rcx, [rdi + disk_t.path]
  call free_name
  OUT
.there:
  mov rcx, [rbx + frame_t.hwnd]
  xor edx, edx
  LEAW r8, "A disk image"
  call dlg_pick
  mov r13, rax
  test rax, rax
  jz .out
  xor ecx, ecx
  call another
  test rax, rax
  jz .picked
  lea rcx, [rax + disk_t.path]
  mov rdx, r13
  call keep_path
  jmp .picked
.addcd:
  mov ecx, 1
  call another
.out:
  OUT
align 4
.table:
  dd .change - .table, .more - .table, .image - .table, .folder - .table, .eject - .table, .number - .table
  dd .remove - .table, .add - .table, .there - .table, .addcd - .table
  times 6 dd .out - .table
FNEND

; unit_used(ecx = a SCSI number) -> ZF clear: a disk of the draft has it.  Keeps ecx
unit_used:
  mov rax, [draft_ptr]
  mov eax, [rax + set_t.disks_n]
  mov rdx, [draft_ptr]
  lea rdx, [rdx + set_t.disks]
.disk:
  dec eax
  js .free
  cmp [rdx + disk_t.unit], ecx
  je .used
  add rdx, disk_t_size
  jmp .disk
.free:
  xor eax, eax
  ret
.used:
  or eax, 1
  ret

; another(ecx = 1: a CD-ROM drive) -> rax = one more disk_t of the draft, with the first number that is free; 0: no room
FN another, 32, rbx, rsi, rdi
  mov ebx, ecx
  xor eax, eax
  mov rsi, [draft_ptr]
  mov esi, [rsi + set_t.disks_n]
  cmp esi, DISKS
  jae .out
  lea rdi, [units]
  lea rax, [cd_units]
  test ebx, ebx
  cmovnz rdi, rax
.unit:
  movzx ecx, byte [rdi]
  inc rdi
  call unit_used                                  ; (there are as many numbers as disks: one is free)
  jnz .unit
  mov rdx, [draft_ptr]
  inc dword [rdx + set_t.disks_n]
  imul eax, esi, disk_t_size
  add rdx, set_t.disks
  add rax, rdx
  mov [rax + disk_t.unit], ecx
  mov [rax + disk_t.cd], ebx
  and dword [rax + disk_t.make], 0
  mov word [rax + disk_t.path], 0
.out:
FNEND

; free_name(rcx = a new disk's .path): disk.img, or disk2.img ..., that is neither in the machine's folder nor in the draft
FN free_name, 32, rbx, rsi, rdi, r12
  mov rbx, rcx
  mov esi, 1
.name:
  S_NEW
  S_ADD "disk"
  cmp esi, 1
  je .first
  S_NUM esi
.first:
  S_ADD ".img"
  S_END
  mov rdi, rax
  mov r12, [draft_ptr]
  mov r12d, [r12 + set_t.disks_n]
.disk:
  dec r12d
  js .folder
  imul eax, r12d, disk_t_size
  mov rcx, [draft_ptr]
  lea rcx, [rcx + set_t.disks + disk_t.path]
  add rcx, rax
  mov rdx, rdi
  call w_same
  je .next
  jmp .disk
.folder:
  lea rcx, [path]
  mov rdx, [draft_ptr]
  lea rdx, [rdx + mach_t.folder]
  mov r8, rdi
  call path_join
  lea rcx, [path]
  call file_there
  test eax, eax
  jz .free
.next:
  inc esi
  jmp .name
.free:
  mov rcx, rbx
  mov rdx, rdi
  mov r8d, PATHS
  call w_copy
FNEND

; keep_path(rcx = where to, a path of the draft's, rdx = a whole path): from the machine's folder on, if it is in there
FN keep_path, 32, rbx, rsi
  mov rbx, rcx
  mov rsi, rdx
  mov rcx, rdx
  mov rdx, [draft_ptr]
  lea rdx, [rdx + mach_t.folder]
  cmp word [rdx], 0
  je .whole
  call w_begins
  test rax, rax
  jz .whole
  cmp word [rax], '\'
  jne .whole
  lea rsi, [rax + 2]
.whole:
  mov rcx, rbx
  mov rdx, rsi
  mov r8d, PATHS
  call w_copy
FNEND

; make_disk(rcx = a path, edx = GB, r8d = MODEL_*) -> eax = 0: a new disk is there, whose file takes room only as it fills;
; else Windows' error.  It is empty but for SGI's disk label (IRIX's sys/dvh.h, as tools/sgilabel.py writes it): IRIX's
; installer copies itself into the swap partition that this names, and refuses a disk without.  Partition 7 is there for a
; second disk: IRIX's Add_disk makes its file system in it
section .rdata
; a word of the label (each has its most significant byte first): where it is, the GB turned left by so much (32: not at
; all), and what is added to that.  A partition: its blocks, the first one, its kind
%macro LW 3
  db (%1) / 4, %2
  dd %3
%endmacro
LB_PART    equ 0x138
LB_KIND    equ LB_PART + 8 + 3                    ; (the last byte of partition 0's kind)
LB_HEADER  equ 4 << 11                            ; blocks: the volume header's,
LB_SWAP    equ 256 << 11                          ;   the swap partition's
label_words:
  LW 0, 32, 0x0be5a941                            ; the label's mark
  LW 4, 32, 1                                     ; the root is partition 0, the swap space 1
  LW 8, 32, 0x2f756e69                            ; "/unix"
  LW 12, 32, 0x78000000
  LW 0x1c, 28, 0                                  ; cylinders (of 512 blocks: 4096 a GB), the low half
  LW 0x20, 32, 8 << 16                            ; heads
  LW 0x24, 32, 64                                 ; sectors
  LW 0x28, 32, 512 << 16                          ; a sector's bytes
  LW LB_PART, 21, -LB_HEADER - LB_SWAP
  LW LB_PART + 4, 32, LB_HEADER + LB_SWAP
  LW LB_PART + 12, 32, LB_SWAP
  LW LB_PART + 16, 32, LB_HEADER
  LW LB_PART + 20, 32, 3
  LW LB_PART + 7 * 12, 21, -LB_HEADER
  LW LB_PART + 7 * 12 + 4, 32, LB_HEADER
  LW LB_PART + 8 * 12, 32, LB_HEADER
  LW LB_PART + 10 * 12, 21, 0
  LW LB_PART + 10 * 12 + 8, 32, 6
label_end:
section .text

%define LB rsp + 32 + 48                          ; the label
FN make_disk, 32 + 48 + 512, rbx, rsi, rdi
  mov rbx, rcx
  mov esi, edx
  lea rdi, [LB]
  xor eax, eax
  mov ecx, 512 / 4
  rep stosd
  mov r9d, esi                                    ; r9d = the GB it tells of: for IRIX 5.3 at most 8, where its EFS ends
  cmp r8d, MODEL_CRIMSON                          ;   (and it takes 18 for 2: its cylinders have 16 bits)
  sbb r8d, r8d                                    ; the kind of a partition with files: XFS, or EFS
  jz .xfs
  cmp esi, 8
  jb .xfs
  mov r9d, 8
.xfs:
  lea r8d, [r8 + r8*2 + 10]
  mov [LB + LB_KIND], r8b
  mov [LB + LB_KIND + 7 * 12], r8b
  mov eax, r9d                                    ; the cylinders' high part
  shr eax, 4
  mov [LB + 0x23], al
  lea r8d, [rax + r8*2]                           ; r8d = all words' sum
  lea rdx, [label_words]
.word:
  movzx edi, byte [rdx]
  mov cl, [rdx + 1]
  mov eax, r9d
  shl rax, cl
  add eax, [rdx + 2]
  add r8d, eax
  bswap eax
  or [LB + rdi*4], eax
  add rdx, 6
  lea rax, [label_end]
  cmp rdx, rax
  jb .word
  neg r8d                                         ; with this one it is 0
  bswap r8d
  mov [LB + 0x1f8], r8d
  mov rdi, rbx
  mov rcx, rbx
  mov edx, 0xc0000000                             ; GENERIC_READ | GENERIC_WRITE
  xor r8d, r8d
  xor r9d, r9d
  mov dword [rsp + 32], 1                         ; CREATE_NEW: nothing is written over
  mov dword [rsp + 40], 0x80
  mov qword [rsp + 48], 0
  call CreateFileW
  mov rbx, rax
  cmp rax, -1
  je .error
  mov rcx, rbx
  mov edx, 0x900c4                                ; FSCTL_SET_SPARSE (where there is no such thing it takes all its room)
  xor r8d, r8d
  xor r9d, r9d
  mov [rsp + 32], r8
  mov [rsp + 40], r8
  lea rax, [rsp + 72]
  mov [rsp + 48], rax
  mov [rsp + 56], r8
  call DeviceIoControl
  mov rcx, rbx
  lea rdx, [LB]
  mov r8d, 512
  lea r9, [rsp + 72]
  mov qword [rsp + 32], 0
  call WriteFile
  test eax, eax
  jz .no
  mov rcx, rbx
  mov edx, esi
  shl rdx, 30
  xor r8d, r8d
  xor r9d, r9d
  call SetFilePointerEx
  test eax, eax
  jz .no
  mov rcx, rbx
  call SetEndOfFile
  test eax, eax
  jz .no
  mov rcx, rbx
  call CloseHandle
  xor eax, eax
  OUT
.no:                                              ; (the file system can't have one that large, or is full)
  call GetLastError
  mov esi, eax
  mov rcx, rbx
  call CloseHandle
  mov rcx, rdi
  call DeleteFileW
  mov eax, esi
  OUT
.error:
  call GetLastError
FNEND

; ── shared folders ──
; do_SHARE(rcx = frame, edx = a folder's number * 16 + SH_*)
FN do_SHARE, 32, rbx, rsi, rdi, r12
  mov rbx, rcx
  mov esi, edx
  shr esi, 4
  and edx, 15
  jz .add
  imul edi, esi, share_t_size
  mov rax, [draft_ptr]
  lea rax, [rax + set_t.shares]
  add rdi, rax
  sub edx, SH_READ
  ja .remove
  sete dl                                         ; SH_READ: only that
  movzx edx, dl
  mov [rdi + share_t.ro], edx
  OUT
.remove:
  mov rdx, [draft_ptr]
  mov ecx, [rdx + set_t.shares_n]
  dec ecx
  js .out
  mov [rdx + set_t.shares_n], ecx
  sub ecx, esi
  jbe .out
  imul ecx, ecx, share_t_size / 4
  lea rsi, [rdi + share_t_size]
  rep movsd
  OUT
.add:
  mov rcx, [rbx + frame_t.hwnd]
  mov edx, 1                                      ; DP_FOLDER
  LEAW r8, "A folder for IRIX"
  call dlg_pick
  mov r12, rax
  mov rsi, rax
  test rax, rax
  jz .out
.folder:                                          ; (each that was chosen)
  cmp word [rsi], 0
  je .free
  mov rax, [draft_ptr]
  mov eax, [rax + set_t.shares_n]
  cmp eax, SHARES
  jae .free
  imul eax, eax, share_t_size
  mov rdi, [draft_ptr]
  lea rdi, [rdi + set_t.shares]
  lea rbx, [rdi + rax]
  and dword [rbx + share_t.ro], 0
  lea rcx, [rbx + share_t.path]
  mov rdx, rsi
  call keep_path
.twice:                                           ; (not if it is among them already)
  lea rcx, [rdi + share_t.path]
  lea rdx, [rbx + share_t.path]
  add rdi, share_t_size
  call w_same
  jne .twice
  sub rdi, share_t_size                           ; it was found: at its own place, or before
  cmp rdi, rbx
  jne .next
  mov rax, [draft_ptr]
  inc dword [rax + set_t.shares_n]
.next:
  mov rcx, rsi
  call w_len
  lea rsi, [rsi + rax * 2 + 2]
  jmp .folder
.free:
  mov rcx, r12
  call os_vfree
.out:
FNEND

; do_BROWSE(rcx = frame, edx = 0 to 3: the NVRAM and the three PROMs, + BR_USUAL: as usual; BR_NEW and on: newmach.asm's)
FN do_BROWSE, 32, rbx, rsi, rdi
  cmp edx, BR_NEW
  jae .new
  mov rbx, rcx
  mov eax, edx
  and eax, 3
  imul edi, eax, PATHS * 2
  mov rax, [draft_ptr]
  lea rax, [rax + set_t.nvram]
  add rdi, rax
  test edx, BR_USUAL
  jz .ask
  mov word [rdi], 0
  OUT
.new:
  call new_browse
  OUT
.ask:
  lea r8, [files_n]
  mov r8, [r8 + rdx * 8]
  mov rcx, [rbx + frame_t.hwnd]
  xor edx, edx
  call dlg_pick
  mov rsi, rax
  test rax, rax
  jz .out
  mov rcx, rdi
  mov rdx, rax
  call keep_path
  mov rcx, rsi
  call os_vfree
.out:
FNEND

; ── "Save" ────────────────────────────────────────────────────────────────────
; do_SAVE(edx = 1: only copies the command line)
FN do_SAVE, 32, rbx, rsi, rdi, r12, r13
  cmp edx, 1
  jne .save
  mov rcx, [draft_ptr]
  call mach_line
  mov rcx, [cmd_line_ptr]
  call clip_put
  OUT
.save:
  mov ebx, [dia_mach]
  MACH r13, ebx
  lea rcx, [r13 + mach_t.folder]                  ; (it may have been taken out of the library meanwhile)
  mov rdx, [draft_ptr]
  lea rdx, [rdx + mach_t.folder]
  call w_same
  jne .shut
  mov rcx, [draft_ptr]
  lea rcx, [rcx + set_t.name]
  call w_trim
  mov rcx, [draft_ptr]
  lea rcx, [rcx + set_t.name]
  mov rdx, rax
  cmp word [rax], 0
  jne .named
  mov rdx, [before_ptr]
  lea rdx, [rdx + set_t.name]
.named:
  mov r8d, 64
  call w_copy
  mov rcx, [draft_ptr]
  call set_fit
  ; the disks that are new
  xor r12d, r12d
.disk:
  mov rdi, [draft_ptr]
  cmp r12d, [rdi + set_t.disks_n]
  jae .numbers
  imul eax, r12d, disk_t_size
  add rdi, set_t.disks
  add rdi, rax
  inc r12d
  cmp dword [rdi + disk_t.make], 0
  je .disk
  lea rcx, [path]
  mov rdx, [draft_ptr]
  lea rdx, [rdx + mach_t.folder]
  lea r8, [rdi + disk_t.path]
  call path_whole
  lea rcx, [path]
  mov edx, [rdi + disk_t.make]
  mov r8, [draft_ptr]
  mov r8d, [r8 + set_t.model]
  call make_disk
  test eax, eax
  jnz .nodisk
  mov [rdi + disk_t.make], eax
  jmp .disk
.nodisk:
  mov ecx, eax
  lea rdx, [small_text]
  call dlg_error
  LEAW rcx, "The new disk can't be made"
  mov rdx, rax
  call ask_tell
  OUT
.numbers:                                         ; what was changed goes into the machine
  mov ecx, set_t.model
  mov rsi, [draft_ptr]
  mov rdi, [before_ptr]
.number:
  mov eax, [rsi + rcx]
  cmp eax, [rdi + rcx]
  je .same
  mov [r13 + rcx], eax
.same:
  add ecx, 4
  cmp ecx, set_t.raw
  jbe .number
  lea rbx, [blocks]
  mov r12d, BLOCKS
.block:
  mov ecx, [rbx]
  mov edx, [rbx + 4]
  xor r8d, r8d
  call .part
  add rbx, 8
  dec r12d
  jnz .block
  mov ecx, set_t.disks
  mov edx, DISKS * disk_t_size
  mov r8d, set_t.disks_n
  call .part
  mov ecx, set_t.shares
  mov edx, SHARES * share_t_size
  mov r8d, set_t.shares_n
  call .part
  mov ecx, [dia_mach]
  call mach_save
  test eax, eax
  jz .nosave
  mov ecx, [dia_mach]
  call mach_look
  mov rax, [frames_ptr]                           ; (its windows have its name)
  mov ecx, FRAMES
.frame:
  and dword [rax + frame_t.titled], 0
  add rax, frame_t_size
  dec ecx
  jnz .frame
.shut:
  call dia_shut
  call fr_all_dirty
  OUT
.nosave:
  LEAW rcx, "The settings can't be saved"
  LEAW rdx, "Windows doesn't let B2R write machine.txt in the machine's folder."
  call ask_tell
  OUT
; ecx = where a part of the settings is, edx = its bytes, r8d = where the number of what is in it is, or 0: if either was
; changed both go into the machine
.part:
  mov r9d, ecx
  mov r10d, edx
  mov rsi, [draft_ptr]
  mov rdi, [before_ptr]
  test r8d, r8d
  jz .compare
  mov eax, [rsi + r8]
  cmp eax, [rdi + r8]
  jne .copy
.compare:
  add rsi, r9
  add rdi, r9
  mov ecx, r10d
  repe cmpsb
  je .kept
.copy:
  mov rsi, [draft_ptr]
  mov eax, [rsi + r8]
  test r8d, r8d
  jz .bytes
  mov [r13 + r8], eax
.bytes:
  add rsi, r9
  lea rdi, [r13 + r9]
  mov ecx, r10d
  rep movsb
.kept:
  ret
FNEND
STEPS_OVER                                        ; (steps.inc)
