;
; machine.asm - the machines of the library: their settings' files, their folders
;
; ══════════════════════════════════════════════════════════════════════════════════════════════
;  A machine is a folder with machine.txt in it: a line for each setting, "name = value", UTF-8, for people
;  to read and change as well.  Lines that we don't know stay in it.  The library is the folder
;  that they are in; its library.txt says which others there are elsewhere, and the
;  preferences.  machs has them all; a machine is known by its number there.
;
;  ui/process.asm starts them and looks after them.
; ══════════════════════════════════════════════════════════════════════════════════════════════
;

%include "ui.inc"
%include "ptrs.inc"                               ; (sys/: ADDRS, NUMS)
%include "icons.inc"
%include "win.inc"
%include "machine.inc"

global machs_ptr, machs_n, models, lib_dir, lib_load, lib_save, lib_theme, lib_window, lib_add, lib_known, lib_make
global lib_drop, lib_cds_ptr, cd_used
global set_defaults, set_read, set_write, set_fit, most_pipes, pic_of, mach_load, mach_save, mach_look, mach_image
global tell_cpus, tell_mem, tell_graphics, tell_desktop, tell_disk, tell_network, tell_sound, tell_shares, unit_text

extern w_copy, w_same, w_begins, w_num, w_trim, w_file, path_join, path_whole
extern file_read, file_text, file_write, file_there, file_bytes, file_takes
extern os_vfree, os_valloc
extern vof_rms                                    ; (gfx/vof.asm)
extern main_frame                                 ; (tabs.asm)

section .rdata$z rdata align=2                    ; the tables' texts
section .rdata
align 8, db 0
%macro MODEL 8                                    ; name, the file's word, --system, CPU, picture, CPUs, MHz, MiB
%%e: ADDRS
  ADDRS %%a, %%b, %%c, %%d
  NUMS %5, %6, %7, %8
  FITS %%e, model_t_size
  WSTR %%a, %1
  WSTR %%b, %2
  WSTR %%c, %3
  WSTR %%d, %4
%endmacro
models: ADDRS
  MODEL "POWER Series 4D/220", "4D/220", "4D/220", "R3000", PIC_POWER, 2, 25, 128
  MODEL "POWER Series 4D/240", "4D/240", "4D/240", "R3000", PIC_POWER, 4, 25, 128
  MODEL "POWER Series 4D/280", "4D/280", "4D/280", "R3000", PIC_POWER, 8, 25, 128
  MODEL "POWER Series 4D/310", "4D/310", "4D/310", "R3000", PIC_POWER, 1, 33, 128
  MODEL "POWER Series 4D/320", "4D/320", "4D/320", "R3000", PIC_POWER, 2, 33, 128
  MODEL "POWER Series 4D/340", "4D/340", "4D/340", "R3000", PIC_POWER, 4, 33, 128
  MODEL "POWER Series 4D/380", "4D/380", "4D/380", "R3000", PIC_POWER, 8, 33, 128
  MODEL "POWER Series 4D/420", "4D/420", "4D/420", "R3000", PIC_POWER, 2, 40, 256
  MODEL "POWER Series 4D/440", "4D/440", "4D/440", "R3000", PIC_POWER, 4, 40, 256
  MODEL "POWER Series 4D/480", "4D/480", "4D/480", "R3000", PIC_POWER, 8, 40, 256
  MODEL "Crimson", "Crimson", "Crimson", "R4400", PIC_CRIMSON, 1, 150, 256
  MODEL "Onyx R4400", "Onyx R4400", "IP19", "R4400", PIC_ONYX, 0, 250, 1024
  MODEL "Onyx R10000", "Onyx R10000", "IP25", "R10000", PIC_ONYX, 0, 195, 1024

; the settings' names in the file, their kinds and places
KT_TEXT    equ 0                                  ; a text; its own number: the room, letters
KT_NUM     equ 1
KT_NUMS    equ 2                                  ; a number for each display, with commas
KT_SIZE    equ 3                                  ; two numbers: 1280 x 1024
KT_WORD    equ 4                                  ; one of these words, by its place
KT_MODEL   equ 5
KT_NET     equ 6                                  ; one of these words, or an adapter's name
struc setting_t
  .name:    resq 1
  .words:   resq 1                                ; KT_WORD, KT_NET: the words; KT_TEXT: the room
  .kind:    resq 1                                ; KT_*
  .at:      resq 1                                ; its place in set_t
endstruc
%assign SETTINGS_N 0
%macro SETTING 4
%%e: ADDRS
  ADDRS %%s
  %ifidn %2, KT_TEXT
    NUMS %4
  %else
    ADDRS %4
  %endif
  NUMS %2, %3
  FITS %%e, setting_t_size
  WSTR %%s, %1
  %assign SETTINGS_N SETTINGS_N + 1
%endmacro
settings: ADDRS
  SETTING "name",                 KT_TEXT,  set_t.name, 64
  SETTING "machine",              KT_MODEL, set_t.model, 0
  SETTING "processors",           KT_NUM,   set_t.cpus, 0
  SETTING "clock",                KT_NUM,   set_t.mhz, 0
  SETTING "memory",               KT_NUM,   set_t.mem, 0
  SETTING "displays",             KT_NUM,   set_t.pipes, 0
  SETTING "displays lie",         KT_WORD,  set_t.apart, words_lie
  SETTING "raster managers",      KT_NUMS,  set_t.rms, 0
  SETTING "raster manager type",  KT_NUMS,  set_t.rmtype, 0
  SETTING "desktop",              KT_SIZE,  set_t.w, 0
  SETTING "refresh rate",         KT_WORD,  set_t.refresh, words_refresh
  SETTING "drawing",              KT_WORD,  set_t.exact, words_drawing
  SETTING "network",              KT_NET,   set_t.ether, words_net
  SETTING "station address",      KT_TEXT,  set_t.mac, 24
  SETTING "sound",                KT_WORD,  set_t.sound, words_sound
  SETTING "graphics",             KT_WORD,  set_t.bare, words_bare
  SETTING "processors' threads",  KT_WORD,  set_t.oneth, words_threads
  SETTING "changes to the disks", KT_WORD,  set_t.forget, words_forget
  SETTING "mouse",                KT_WORD,  set_t.raw, words_mouse
  SETTING "nvram",                KT_TEXT,  set_t.nvram, PATHS
  SETTING "boot prom",            KT_TEXT,  set_t.prom, PATHS
  SETTING "i/o prom",             KT_TEXT,  set_t.ioprom, PATHS
  SETTING "graphics prom",        KT_TEXT,  set_t.geprom, PATHS
  SETTING "more options",         KT_TEXT,  set_t.options, 256
  SETTING "last used",            KT_TEXT,  set_t.last, 32
words_lie:     ADDRS w_side, w_above, 0
words_refresh: ADDRS w_sgi, w_monitor, 0
words_drawing: ADDRS w_fast, w_exact, 0
words_net:     ADDRS w_none, w_auto, 0
words_sound:   ADDRS w_none, w_default, w_only, 0
words_bare:    ADDRS w_re, w_none, 0
words_threads: ADDRS w_each, w_oneth, 0
words_forget:  ADDRS w_kept, w_forgot, 0
words_mouse:   ADDRS w_aswin, w_steps, 0
WSTR w_side,    "side by side"
WSTR w_above,   "one above the other"
WSTR w_sgi,     "60 Hz"
WSTR w_monitor, "as the monitor"
WSTR w_fast,    "fast"
WSTR w_exact,   "exact"
WSTR w_none,    "none"
WSTR w_auto,    "automatic"
WSTR w_default, "default device"
WSTR w_only,    "default device, no other program's"
WSTR w_re,      "RealityEngine"
WSTR w_each,    "one each"
WSTR w_oneth,   "one for all"
WSTR w_kept,    "kept"
WSTR w_forgot,  "forgotten"
WSTR w_steps,   "its own steps"
WSTR w_disk,    "disk "
WSTR w_cd,      "cd-rom "
WSTR w_share,   "shared folder"
WSTR w_sharero, "shared folder (read only)"
WSTR w_port,    "serial port "
WSTR w_notes,   "notes"
WSTR w_machine_txt, "machine.txt"
WSTR w_library_txt, "library.txt"
WSTR w_screen,  "screen.bmp"
WSTR w_all,     "*"
w_line:        dw 13, 10, 0
WSTR w_header,  "# A Back2Reality machine: its settings, a line each. B2R keeps lines it doesn't know."
WSTR w_lmach,   "machine"
WSTR w_lcd,     "cd-rom used before"
WSTR w_lcolour, "colors"
WSTR w_lwindow, "window"
words_colour:  ADDRS w_aswin, w_dark, w_light, 0
WSTR w_aswin,   "as Windows"
WSTR w_dark,    "dark"
WSTR w_light,   "light"

section .bss
BOXES                                             ; (its steps: steps.inc)
machs_ptr:  array MACHINES * mach_t_size
machs_n:    resd 1                                ; the places in use are below this
lib_theme:  resd 1                                ; 0: colours as Windows is set, 1: dark, 2: light
lib_window: resd 5                                ; where the main window was: its box, and 1: maximized
lib_dir:    resw PATHS
lib_cds_ptr: array CDS * PATHS * 2                ; what was in CD-ROM drives before, the latest first
path1:      resw PATHS
drop_at:    resw PATHS + 1                        ; what Windows is to delete: it paints our windows meanwhile, so nobody else has this
path2:      resw PATHS
found:      resb 600                              ; WIN32_FIND_DATAW

section .text

%macro MACH_OF 1                                  ; MACH's (machine.inc)
global mach_%1
mach_%1:
  MACH_AT %1, MACH_%1
  ret
%endmacro
  MACH_OF rax
  MACH_OF rbx
  MACH_OF rcx

; ── a machine's settings ──────────────────────────────────────────────────────────────────────
; set_defaults(rcx = set_t, edx = MODEL_*): a new machine of that model
FN set_defaults, 32, rbx, rsi, rdi
  mov rbx, rcx
  mov esi, edx
  mov rdi, rcx
  xor eax, eax
  mov ecx, set_t_size / 8
  rep stosq
  mov [rbx + set_t.model], esi
  mov eax, 1
  mov [rbx + set_t.pipes], eax
  mov dword [rbx + set_t.w], 1280
  mov dword [rbx + set_t.h], 1024
%assign i 0
%rep PIPES
  mov [rbx + set_t.rms + i * 4], eax
  mov dword [rbx + set_t.rmtype + i * 4], 4
%assign i i + 1
%endrep
  mov rcx, rbx
  call set_fit
FNEND

; set_fit(rcx = set_t): what its model can't be becomes what is usual for it
FN set_fit, 32, rbx, rsi
  mov rbx, rcx
  cmp dword [rbx + set_t.model], MODELS
  jb .known
  mov dword [rbx + set_t.model], MODEL_ONYX10
.known:
  mov esi, [rbx + set_t.model]
  imul esi, esi, model_t_size
  lea rax, [models]
  add rsi, rax
  ; processors: the model's, or 1, or 2 to 24 in steps of 2
  mov eax, [rsi + model_t.cpus]
  test eax, eax
  jnz .cpus
  mov eax, [rbx + set_t.cpus]
  cmp eax, 1
  je .cpus
  inc eax
  and eax, ~1
  mov ecx, 2
  cmp eax, ecx
  cmovb eax, ecx
  mov ecx, 24
  cmp eax, ecx
  cmova eax, ecx
.cpus:
  mov [rbx + set_t.cpus], eax
  ; the clock: only the Crimson and the R4400 Onyx have a choice
  mov eax, [rbx + set_t.mhz]
  cmp dword [rbx + set_t.model], MODEL_CRIMSON
  jb .usual
  je .crimson
  cmp dword [rbx + set_t.model], MODEL_ONYX4
  jne .usual
  cmp eax, 200
  je .clock
  cmp eax, 250
  je .clock
.crimson:
  cmp eax, 100
  je .clock
  cmp eax, 150
  je .clock
.usual:
  mov eax, [rsi + model_t.mhz]
.clock:
  mov [rbx + set_t.mhz], eax
  ; memory: the Power Series in steps of 16 to 256, the Crimson of 64, the Onyx of 64 to 512 and of 256 to 16384
  mov eax, [rbx + set_t.mem]
  test eax, eax
  cmovz eax, [rsi + model_t.mem]
  mov ecx, 16
  mov edx, 256
  cmp dword [rbx + set_t.model], MODEL_CRIMSON
  jb .step
  mov ecx, 64
  je .step
  mov edx, 16384
  cmp eax, 512
  jbe .step
  mov ecx, 256
.step:
  add eax, ecx
  dec eax
  neg ecx
  and eax, ecx
  neg ecx
  cmp eax, ecx
  cmovb eax, ecx
  cmp eax, edx
  cmova eax, edx
  mov [rbx + set_t.mem], eax
  ; displays
  mov rcx, rbx
  call most_pipes
  mov ecx, eax
  mov eax, [rbx + set_t.pipes]
  cmp eax, ecx
  cmova eax, ecx
  cmp eax, 1
  adc eax, 0
  mov [rbx + set_t.pipes], eax
%macro FIT_PIPE 1                                 ; 1, 2 or 4 raster managers, of type 4 or 5
  mov eax, [rbx + set_t.rms + %1 * 4]
  cmp eax, 3
  jb %%few
  mov eax, 4
%%few:
  cmp eax, 1
  adc eax, 0
  mov [rbx + set_t.rms + %1 * 4], eax
  cmp dword [rbx + set_t.rmtype + %1 * 4], 5
  je %%type
  mov dword [rbx + set_t.rmtype + %1 * 4], 4
%%type:
%endmacro
%assign i 0
%rep PIPES
  FIT_PIPE i
%assign i i + 1
%endrep
  ; its desktop: 640 x 480 at least, and no larger than the raster managers show
  mov ecx, [rbx + set_t.w]
  mov edx, [rbx + set_t.h]
  cmp ecx, 640
  jb .size
  cmp edx, 480
  jb .size
  call vof_rms                                    ; -> eax = how many it takes, 0: none can
  test eax, eax
  jz .size
  mov ecx, [rbx + set_t.pipes]
.pipe:
  dec ecx
  js .out
  cmp eax, [rbx + set_t.rms + rcx * 4]
  jbe .pipe
.size:
  mov dword [rbx + set_t.w], 1280
  mov dword [rbx + set_t.h], 1024
.out:
FNEND

; most_pipes(rcx = set_t) -> eax = how many displays the machine can have: the Onyx 3, the Crimson one, a POWER Series two unless
; it has more than 4 processors (docs/re-pipes.md)
most_pipes:
  mov eax, 3
  cmp dword [rcx + set_t.model], MODEL_CRIMSON
  ja .out
  mov eax, 1
  je .out
  cmp dword [rcx + set_t.cpus], 4
  ja .out
  inc eax
.out:
  ret

; pic_of(rcx = set_t) -> eax = PIC_*: its picture, the smaller chassis if SGI's had room for all of it, or the rack.  A tower with
; a RealityEngine took two CPU boards, which are four processors of a POWER Series', and the deskside Onyx one,
; with four, and one memory board, 2 GiB here (Hardware Developer Handbook 2.0, tables 4-80 and 4-82)
pic_of:
  imul eax, [rcx + set_t.model], model_t_size
  lea rdx, [models]
  mov eax, [rdx + rax + model_t.pic]
  cmp dword [rcx + set_t.pipes], 1
  ja .rack
  cmp dword [rcx + set_t.cpus], 4
  ja .rack
  cmp eax, PIC_ONYX
  jne .out
  cmp dword [rcx + set_t.mem], 2048
  jbe .out
.rack:
  add eax, PIC_RACK
.out:
  ret

; set_read(rcx = set_t with the usual settings, rdx = the file's text, which is cut up)
FN set_read, 32 + 32, rbx, rsi, rdi, r12, r13, r14, r15
  mov rbx, rcx
  mov rsi, rdx
.line:
  cmp word [rsi], 0
  je .done
  mov r12, rsi                                    ; this line's beginning; rsi = the next one's
.end:
  movzx eax, word [rsi]
  test eax, eax
  jz .have
  add rsi, 2
  cmp eax, 13
  je .cut
  cmp eax, 10
  jne .end
.cut:
  mov word [rsi - 2], 0
.have:
  mov rcx, r12
  call w_trim
  mov r12, rax
  cmp word [rax], 0
  je .line
  lea rcx, [w_header]
  mov rdx, rax
  call w_same
  je .line
  ; name = value
  mov r13, r12
.equals:
  movzx eax, word [r13]
  test eax, eax
  jz .other
  add r13, 2
  cmp eax, '='
  jne .equals
  cmp word [r12], '#'
  je .other
  sub r13, 2
  mov [rsp + 40], r13                             ; (where its "=" is)
  mov word [r13], 0
  add r13, 2
  mov rcx, r13
  call w_trim
  mov r13, rax                                    ; its value
  mov rcx, r12
  call w_trim
  lea r14, [settings]
  mov r15d, SETTINGS_N
.setting:
  mov rcx, r12
  mov rdx, [r14]
  call w_same
  je .this
  add r14, setting_t_size
  dec r15d
  jnz .setting
  jmp .special
.this:
  mov edi, [r14 + setting_t.at]
  add rdi, rbx                                    ; its place
  mov eax, [r14 + setting_t.kind]
  cmp eax, KT_TEXT
  je .text
  cmp eax, KT_NUM
  je .number
  cmp eax, KT_NUMS
  je .numbers
  cmp eax, KT_SIZE
  je .two
  cmp eax, KT_MODEL
  je .model
  ; a word: its place among them
  mov r12, [r14 + setting_t.words]
  xor r15d, r15d
.word:
  mov rcx, [r12 + r15 * 8]
  test rcx, rcx
  jz .noword
  mov rdx, r13
  call w_same
  je .wordset
  inc r15d
  jmp .word
.noword:
  cmp dword [r14 + setting_t.kind], KT_NET        ; an adapter's name
  jne .line
  lea rcx, [rbx + set_t.adapter]
  mov rdx, r13
  mov r8d, 128
  call w_copy
.wordset:
  mov [rdi], r15d
  jmp .line
.text:
  mov rcx, rdi
  mov rdx, r13
  mov r8d, [r14 + setting_t.words]
  call w_copy
  jmp .line
.number:
  mov rcx, r13
  call w_num
  jc .line
  mov [rdi], eax
  jmp .line
.numbers:                                         ; as many as there are; the last is also the ones' after it
  mov rcx, r13
  xor r15d, r15d
.each:
  call w_num
  jc .line
.fill:
  mov edx, r15d
.rest:
  mov [rdi + rdx * 4], eax
  inc edx
  cmp edx, PIPES
  jb .rest
  inc r15d
  cmp r15d, PIPES
  jae .line
  call past_comma
  jmp .each
.two:
  mov rcx, r13
  call w_num
  jc .line
  mov r15d, eax
  call past_comma
  call w_num
  jc .line
  mov [rdi], r15d
  mov [rdi + 4], eax
  jmp .line
.model:
  xor r15d, r15d
  lea r14, [models]
.eachmodel:
  mov rcx, [r14 + model_t.word]
  mov rdx, r13
  call w_same
  je .modelset
  add r14, model_t_size
  inc r15d
  cmp r15d, MODELS
  jb .eachmodel
  jmp .line
.modelset:
  mov [rdi], r15d
  jmp .line
; the lines there can be several of
.special:
  mov rcx, r12
  lea rdx, [w_disk]
  call w_begins
  xor r15d, r15d
  test rax, rax
  jnz .disk
  mov rcx, r12
  lea rdx, [w_cd]
  call w_begins
  mov r15d, 1
  test rax, rax
  jnz .disk
  mov rcx, r12
  lea rdx, [w_port]
  call w_begins
  test rax, rax
  jnz .port
  mov rcx, r12
  lea rdx, [w_notes]
  call w_same
  je .notes
  xor r15d, r15d
  mov rcx, r12
  lea rdx, [w_share]
  call w_same
  je .share
  inc r15d
  mov rcx, r12
  lea rdx, [w_sharero]
  call w_same
  je .share
  mov rax, [rsp + 40]                             ; not ours: put together again
  mov rcx, r12
.mend:
  cmp word [rcx], 0
  jne .whole
  mov word [rcx], ' '
.whole:
  add rcx, 2
  cmp rcx, rax
  jb .mend
  mov word [rax], '='
  jmp .other
.disk:                                            ; rax = "0,1"
  mov ecx, [rbx + set_t.disks_n]
  cmp ecx, DISKS
  jae .line
  imul edi, ecx, disk_t_size
  lea rdi, [rbx + rdi + set_t.disks]
  mov rcx, rax
  call w_num
  jc .line
  mov r14d, eax
  shl r14d, 4
  call past_comma
  call w_num
  jc .line
  and eax, 15
  or eax, r14d
  mov [rdi + disk_t.unit], eax
  mov [rdi + disk_t.cd], r15d
  lea rcx, [rdi + disk_t.path]
  mov rdx, r13
  mov r8d, PATHS
  call w_copy
  inc dword [rbx + set_t.disks_n]
  jmp .line
.port:
  mov rcx, rax
  call w_num
  jc .line
  sub eax, 72
  cmp eax, 5
  ja .line
  shl eax, 7                                      ; 64 letters each
  lea rcx, [rbx + rax + set_t.ports]
  mov rdx, r13
  mov r8d, 64
  call w_copy
  jmp .line
.share:
  mov ecx, [rbx + set_t.shares_n]
  cmp ecx, SHARES
  jae .line
  imul edi, ecx, share_t_size
  lea rdi, [rbx + rdi + set_t.shares]
  mov [rdi + share_t.ro], r15d
  lea rcx, [rdi + share_t.path]
  mov rdx, r13
  mov r8d, PATHS
  call w_copy
  inc dword [rbx + set_t.shares_n]
  jmp .line
.notes:                                           ; a line of them each
  lea rcx, [rbx + set_t.notes]
  mov rdx, r13
  mov r8d, 1024
  call add_line
  jmp .line
.other:
  lea rcx, [rbx + set_t.others]
  mov rdx, r12
  mov r8d, 1024
  call add_line
  jmp .line
.done:
  mov rcx, rbx
  call set_fit
FNEND

past_comma:                                       ; rcx = text -> rcx = after its next "," or "x"
  movzx edx, word [rcx]
  cmp edx, ' '
  je .on
  cmp edx, ','
  je .on
  cmp edx, 'x'
  jne .out
.on:
  add rcx, 2
  jmp past_comma
.out:
  ret

; add_line(rcx = a text, rdx = a line, r8d = the room there): behind what is there, on a line of its own
add_line:
  cmp word [rcx], 0
  je .copy
.end:
  dec r8d
  jle .none
  add rcx, 2
  cmp word [rcx], 0
  jne .end
  cmp r8d, 2
  jle .none
  mov word [rcx], 10
  add rcx, 2
  dec r8d
.copy:
  jmp w_copy
.none:
  ret

; set_write(rcx = set_t) -> rax = its file's text (kit.asm's scratch: until the next paint)
FN set_write, 32 + 16, rbx, rsi, rdi, r12, r13
  mov rbx, rcx
  S_NEW
  S_ADD w_header
  S_LINE
  lea rsi, [settings]
  mov r12d, SETTINGS_N
.setting:
  mov edi, [rsi + setting_t.at]
  add rdi, rbx
  cmp dword [rsi + setting_t.kind], KT_TEXT
  jne .say
  cmp word [rdi], 0                               ; (nothing: no line)
  je .next
.say:
  S_ADD [rsi]
  S_ADD " = "
  mov eax, [rsi + setting_t.kind]
  cmp eax, KT_TEXT
  je .text
  cmp eax, KT_NUM
  je .number
  cmp eax, KT_NUMS
  je .numbers
  cmp eax, KT_SIZE
  je .size
  cmp eax, KT_MODEL
  je .model
  cmp eax, KT_NET
  jne .word
  cmp dword [rdi], ETHER_NAME
  jne .word
  lea rdi, [rbx + set_t.adapter]
.text:
  S_ADD rdi
  jmp .end
.word:
  mov eax, [rdi]
  mov rcx, [rsi + setting_t.words]
  mov rcx, [rcx + rax * 8]
  S_ADD rcx
  jmp .end
.number:
  S_NUM [rdi]
  jmp .end
.numbers:
  xor r13d, r13d
.each:
  mov ecx, [rdi + r13 * 4]
  S_NUM ecx
  inc r13d
  cmp r13d, [rbx + set_t.pipes]
  jae .end
  S_ADD ", "
  jmp .each
.size:
  S_NUM [rdi]
  S_ADD " x "
  S_NUM [rdi + 4]
  jmp .end
.model:
  imul eax, [rdi], model_t_size
  lea rcx, [models]
  add rcx, rax
  S_ADD [rcx + model_t.word]
.end:
  S_LINE
.next:
  add rsi, setting_t_size
  dec r12d
  jnz .setting
  ; the disks, shared folders and ports
  xor r12d, r12d
.disk:
  cmp r12d, [rbx + set_t.disks_n]
  jae .shares
  imul esi, r12d, disk_t_size
  lea rsi, [rbx + rsi + set_t.disks]
  lea rcx, [w_disk]
  lea rax, [w_cd]
  cmp dword [rsi + disk_t.cd], 0
  cmovne rcx, rax
  call s_add
  mov ecx, [rsi + disk_t.unit]
  call unit_text
  S_ADD " = "
  lea rcx, [rsi + disk_t.path]
  call s_add
  S_LINE
  inc r12d
  jmp .disk
.shares:
  xor r12d, r12d
.share:
  cmp r12d, [rbx + set_t.shares_n]
  jae .ports
  imul esi, r12d, share_t_size
  lea rsi, [rbx + rsi + set_t.shares]
  lea rcx, [w_share]
  lea rax, [w_sharero]
  cmp dword [rsi + share_t.ro], 0
  cmovne rcx, rax
  call s_add
  S_ADD " = "
  lea rcx, [rsi + share_t.path]
  call s_add
  S_LINE
  inc r12d
  jmp .share
.ports:
  xor r12d, r12d
  lea rsi, [rbx + set_t.ports]
.port:
  cmp word [rsi], 0
  je .noport
  S_ADD w_port
  lea ecx, [r12 + 72]
  call s_num
  S_ADD " = "
  S_ADD rsi
  S_LINE
.noport:
  sub rsi, -128
  inc r12d
  cmp r12d, 6
  jb .port
  lea rsi, [rbx + set_t.notes]
  lea rdi, [w_notes]
  call .lines
  lea rsi, [rbx + set_t.others]
  xor edi, edi
  call .lines
  S_END
  OUT
.lines:                                           ; rsi = lines, rdi = what each is called, or 0
  sub rsp, 40
.oneline:
  cmp word [rsi], 0
  je .nolines
  test rdi, rdi
  jz .bare
  S_ADD rdi
  S_ADD " = "
.bare:
  mov r13, rsi                                    ; up to its end
.toend:
  movzx eax, word [rsi]
  test eax, eax
  jz .whole
  cmp eax, 10
  je .cut
  add rsi, 2
  jmp .toend
.cut:
  mov word [rsi], 0
  S_ADD r13
  mov word [rsi], 10
  add rsi, 2
  jmp .nextline
.whole:
  S_ADD r13
.nextline:
  S_LINE
  jmp .oneline
.nolines:
  add rsp, 40
  ret
FNEND

unit_text:                                        ; ecx = disk_t.unit: "0,1" to the text being put together
  push rbx
  sub rsp, 32
  mov ebx, ecx
  shr ecx, 4
  call s_num
  S_ADD ","
  mov ecx, ebx
  and ecx, 15
  call s_num
  add rsp, 32
  pop rbx
  ret

; ── a machine ─────────────────────────────────────────────────────────────────────────────────
; mach_load(rcx = a folder) -> eax = the number of the machine in it, -1: there is none (or no room for more)
FN mach_load, 32, rbx, rsi, rdi, r12
  mov rsi, rcx
  lea rcx, [path1]
  mov rdx, rsi
  lea r8, [w_machine_txt]
  call path_join
  lea rcx, [path1]
  call file_text
  mov rdi, rax
  test rax, rax
  jz .no
  mov rbx, [machs_ptr]
  xor r12d, r12d
.free:
  cmp word [rbx + mach_t.folder], 0
  je .this
  add rbx, mach_t_size
  inc r12d
  cmp r12d, MACHINES
  jb .free
  mov rcx, rdi
  call os_vfree
.no:
  or eax, -1
  OUT
.this:
  push rdi
  mov rdi, rbx
  xor eax, eax
  mov ecx, mach_t_size / 8
  rep stosq
  pop rdi
  mov rcx, rbx
  mov edx, MODEL_ONYX10
  call set_defaults
  and dword [rbx + set_t.cpus], 0
  and dword [rbx + set_t.mhz], 0
  and dword [rbx + set_t.mem], 0
  mov rcx, rbx
  mov rdx, rdi
  call set_read
  mov rcx, rdi
  call os_vfree
  lea rcx, [rbx + mach_t.folder]
  mov rdx, rsi
  mov r8d, PATHS
  call w_copy
  cmp word [rbx + set_t.name], 0                  ; no name: its folder's
  jne .named
  mov rcx, rsi
  call w_file
  lea rcx, [rbx + set_t.name]
  mov rdx, rax
  mov r8d, 64
  call w_copy
.named:
  lea eax, [r12 + 1]
  cmp eax, [machs_n]
  jbe .counted
  mov [machs_n], eax
.counted:
  mov ecx, r12d
  call mach_look
  mov eax, r12d
FNEND

; mach_save(ecx = a machine) -> eax = 1: its settings are in its file
FN mach_save, 32, rbx, rsi
  MACH rbx, ecx
  mov rcx, rbx
  call set_write
  mov rsi, rax
  lea rcx, [path1]
  lea rdx, [rbx + mach_t.folder]
  lea r8, [w_machine_txt]
  call path_join
  lea rcx, [path1]
  mov rdx, rsi
  call file_write
FNEND

; mach_look(ecx = a machine): how much of this PC's disk its disks take
FN mach_look, 32, rbx, rsi, rdi
  MACH rbx, ecx
  xor esi, esi
  and qword [rbx + mach_t.bytes], 0
.disk:
  cmp esi, [rbx + set_t.disks_n]
  jae .out
  imul edi, esi, disk_t_size
  lea rdi, [rbx + rdi + set_t.disks]
  inc esi
  cmp dword [rdi + disk_t.cd], 0
  jne .disk
  lea rcx, [path1]
  lea rdx, [rbx + mach_t.folder]
  lea r8, [rdi + disk_t.path]
  call path_whole
  lea rcx, [path1]
  call file_takes
  add [rbx + mach_t.bytes], rax
  jmp .disk
.out:
FNEND

; mach_image(ecx = a machine) -> rax = its last screen, for d_image, or 0: read again when its file is newer
FN mach_image, 32 + 16, rbx, rsi, rdi, r12, r13, r14
  MACH rbx, ecx
  lea rcx, [path1]
  lea rdx, [rbx + mach_t.folder]
  lea r8, [w_screen]
  call path_join
  lea rcx, [path1]
  call file_bytes
  test rax, rax
  js .old
  cmp rdx, [rbx + mach_t.stamp]
  je .old
  mov [rbx + mach_t.stamp], rdx
  lea rcx, [path1]
  call file_read
  mov rsi, rax
  test rax, rax
  jz .old
  mov r14d, edx                                   ; its bytes
  cmp r14d, 54
  jb .free
  cmp word [rsi], 'BM'
  jne .free
  mov r12d, [rsi + 18]                            ; how wide, how high (below 0: from the top)
  mov r13d, [rsi + 22]
  movzx eax, word [rsi + 28]
  cmp eax, 24
  jne .free
  mov eax, r13d
  neg eax
  cmovs eax, r13d
  mov [rsp + 40], eax
  lea ecx, [r12 - 1]
  cmp ecx, 8191
  ja .free
  lea ecx, [rax - 1]
  cmp ecx, 8191
  ja .free
  lea edx, [r12 + r12 * 2 + 3]
  and edx, ~3                                     ; a row's bytes in the file
  mov [rsp + 44], edx
  imul edx, eax
  mov ecx, [rsi + 10]
  add edx, ecx
  cmp edx, r14d
  ja .free                                        ; (it isn't whole: being written)
  imul eax, r12d
  lea ecx, [rax * 4 + 16]
  call os_valloc
  mov rdi, rax
  test rax, rax
  jz .free
  mov r9, rax                                     ; three bytes a pixel to four
  xor r8d, r8d
.row:
  mov eax, r8d
  test r13d, r13d
  js .top
  mov eax, [rsp + 40]
  dec eax
  sub eax, r8d
.top:
  imul eax, [rsp + 44]
  mov ecx, [rsi + 10]
  add rax, rcx
  add rax, rsi
  mov ecx, r12d
.pixel:
  mov edx, [rax]
  add rax, 3
  mov [r9], edx
  add r9, 4
  dec ecx
  jnz .pixel
  inc r8d
  cmp r8d, [rsp + 40]
  jb .row
  mov rcx, rdi
  mov edx, r12d
  mov r8d, [rsp + 40]
  lea r9d, [r12 * 4]
  call dr_image
  mov r13, rax
  mov rcx, rdi
  call os_vfree
  test r13, r13
  jz .free
  mov rcx, [rbx + mach_t.image]
  call dr_drop
  mov [rbx + mach_t.image], r13
  mov [rbx + mach_t.iw], r12d
  mov eax, [rsp + 40]
  mov [rbx + mach_t.ih], eax
.free:
  mov rcx, rsi
  call os_vfree
.old:
  mov rax, [rbx + mach_t.image]
FNEND

; ── the library ───────────────────────────────────────────────────────────────────────────────
; lib_load: all machines in lib_dir's folders, and those that library.txt names; its preferences
FN lib_load, 32 + 16, rbx, rsi, rdi, r12, r13
  lea rcx, [path2]
  lea rdx, [lib_dir]
  lea r8, [w_library_txt]
  call path_join
  lea rcx, [path2]
  call file_text
  mov rbx, rax
  mov rsi, rax
  test rax, rax
  jz .folders
.line:
  cmp word [rsi], 0
  je .read
  mov r12, rsi
.end:
  movzx eax, word [rsi]
  test eax, eax
  jz .have
  add rsi, 2
  cmp eax, 13
  je .cut
  cmp eax, 10
  jne .end
.cut:
  mov word [rsi - 2], 0
.have:
  cmp word [r12], '#'
  je .line
  mov r13, r12
.equals:
  movzx eax, word [r13]
  test eax, eax
  jz .line
  add r13, 2
  cmp eax, '='
  jne .equals
  mov word [r13 - 2], 0
  mov rcx, r12
  call w_trim
  mov r12, rax
  mov rcx, r13
  call w_trim
  mov r13, rax
  mov rcx, r12
  lea rdx, [w_lmach]
  call w_same
  jne .notmachine
  mov rcx, r13
  call mach_load
  jmp .line
.notmachine:
  mov rcx, r12
  lea rdx, [w_lcd]
  call w_same
  jne .notcd
  mov rcx, [lib_cds_ptr]
  mov edx, CDS
.cd:
  cmp word [rcx], 0
  je .cdfree
  add rcx, 2 * PATHS
  dec edx
  jnz .cd
  jmp .line
.cdfree:
  mov rdx, r13
  mov r8d, PATHS
  call w_copy
  jmp .line
.notcd:
  mov rcx, r12
  lea rdx, [w_lcolour]
  call w_same
  jne .notcolour
  xor edi, edi
.colour:
  lea rax, [words_colour]
  mov rcx, [rax + rdi * 8]
  test rcx, rcx
  jz .line
  mov rdx, r13
  call w_same
  je .colourset
  inc edi
  jmp .colour
.colourset:
  mov [lib_theme], edi
  jmp .line
.notcolour:
  mov rcx, r12
  lea rdx, [w_lwindow]
  call w_same
  jne .line
  mov rcx, r13                                    ; left, top, right, bottom, 1: maximized
  xor edi, edi
.number:
  xor r8d, r8d
  cmp word [rcx], '-'
  jne .plus
  inc r8d
  add rcx, 2
.plus:
  call w_num
  jc .line
  test r8d, r8d
  jz .positive
  neg eax
.positive:
  lea rdx, [lib_window]
  mov [rdx + rdi * 4], eax
  call past_comma
  inc edi
  cmp edi, 5
  jb .number
  jmp .line
.read:
  mov rcx, rbx
  call os_vfree
.folders:
  lea rcx, [path2]
  lea rdx, [lib_dir]
  lea r8, [w_all]
  call path_join
  lea rcx, [path2]
  lea rdx, [found]
  call FindFirstFileW
  mov rbx, rax
  cmp rax, -1
  je .out
.each:
  test dword [found], 0x10                        ; a folder
  jz .next
  cmp word [found + 44], '.'                      ; cFileName
  je .next
  lea rcx, [path2]
  lea rdx, [lib_dir]
  lea r8, [found + 44]
  call path_join
  lea rcx, [path2]
  call lib_known
  test eax, eax
  jns .next
  lea rcx, [path2]
  call mach_load
.next:
  mov rcx, rbx
  lea rdx, [found]
  call FindNextFileW
  test eax, eax
  jnz .each
  mov rcx, rbx
  call FindClose
.out:
FNEND

; lib_known(rcx = a folder) -> eax = the machine that is in it, or -1
FN lib_known, 32, rbx, rsi, rdi
  mov rsi, rcx
  mov rbx, [machs_ptr]
  xor edi, edi
.mach:
  cmp edi, [machs_n]
  jae .no
  lea rcx, [rbx + mach_t.folder]
  mov rdx, rsi
  call w_same
  je .yes
  add rbx, mach_t_size
  inc edi
  jmp .mach
.yes:
  mov eax, edi
  OUT
.no:
  or eax, -1
FNEND

; lib_add(rcx = a folder) -> eax = the machine that is in it, now in the library; -1: there is none
FN lib_add, 32, rbx, rsi
  mov rsi, rcx
  call lib_known
  test eax, eax
  jns .out
  mov rcx, rsi
  call mach_load
  mov ebx, eax
  test eax, eax
  js .out
  call lib_save
  mov eax, ebx
.out:
FNEND

; lib_make(): the library's folder is there: nothing has been kept in it until now
lib_make:
  lea rcx, [lib_dir]
  xor edx, edx
  jmp CreateDirectoryW

; lib_save: library.txt
FN lib_save, 32, rbx, rsi
  call lib_make
  S_NEW
  S_ADD "# Back2Reality's library: the preferences, and the machines that lie in other folders."
  S_LINE
  S_ADD w_lcolour
  S_ADD " = "
  mov eax, [lib_theme]
  lea rcx, [words_colour]
  mov rcx, [rcx + rax * 8]
  S_ADD rcx
  S_LINE
  S_ADD w_lwindow
  S_ADD " = "
  xor ebx, ebx
.number:
  lea rcx, [lib_window]
  mov ecx, [rcx + rbx * 4]
  test ecx, ecx
  jns .plus
  neg ecx
  mov esi, ecx
  S_ADD "-"
  mov ecx, esi
.plus:
  call s_num
  inc ebx
  cmp ebx, 5
  jae .machines
  S_ADD ", "
  jmp .number
.machines:
  S_LINE
  mov rbx, [machs_ptr]
  xor esi, esi
.mach:
  cmp esi, [machs_n]
  jae .write
  cmp word [rbx + mach_t.folder], 0
  je .next
  lea rcx, [rbx + mach_t.folder]                  ; in the library's own folder: found there
  lea rdx, [lib_dir]
  call w_begins
  test rax, rax
  jnz .next
  S_ADD w_lmach
  S_ADD " = "
  lea rcx, [rbx + mach_t.folder]
  call s_add
  S_LINE
.next:
  add rbx, mach_t_size
  inc esi
  jmp .mach
.write:
  mov rbx, [lib_cds_ptr]
  mov esi, CDS
.cd:
  cmp word [rbx], 0
  je .written
  S_ADD w_lcd
  S_ADD " = "
  mov rcx, rbx
  call s_add
  S_LINE
  add rbx, 2 * PATHS
  dec esi
  jnz .cd
.written:
  S_END
  mov rbx, rax
  lea rcx, [path1]
  lea rdx, [lib_dir]
  lea r8, [w_library_txt]
  call path_join
  lea rcx, [path1]
  mov rdx, rbx
  call file_write
FNEND
section .rdata
align 8, db 0
s_shell32:  db "shell32.dll", 0
s_fileop:   db "SHFileOperationW", 0
section .text

; cd_used(rcx = a CD's image, or a folder that was made into one): the first in the list from now on
FN cd_used, 32, rbx, rsi, rdi
  mov rsi, rcx
  cmp word [rcx], 0
  je .out
  mov rbx, [lib_cds_ptr]
  xor edi, edi
.look:                                            ; its place until now, or the last
  mov rcx, rbx
  mov rdx, rsi
  call w_same
  je .place
  inc edi
  add rbx, 2 * PATHS
  cmp edi, CDS - 1
  jb .look
.place:
  test edi, edi
  jz .out
  mov rax, [lib_cds_ptr]
.down:                                            ; those before it: one down
  sub rbx, 8
  mov rcx, [rbx]
  mov [rbx + 2 * PATHS], rcx
  cmp rbx, rax
  ja .down
  mov rcx, rax
  mov rdx, rsi
  mov r8d, PATHS
  call w_copy
  call lib_save
.out:
%if (2 * PATHS) & 7
  %error "cd_used: whole quadwords are moved"
%endif
FNEND

; lib_drop(ecx = a machine that is off, edx = 1: its folder goes to the Recycle Bin) -> eax = 1: it is out of the library
FN lib_drop, 32 + 64, rbx, rsi
  MACH rbx, ecx
  test edx, edx
  jz .known
  lea rcx, [drop_at]
  lea rdx, [rbx + mach_t.folder]
  mov r8d, PATHS
  call w_copy
  mov dword [rax], 0                              ; (a list of names: it ends with two zeros)
  lea rcx, [s_shell32]
  call LoadLibraryA
  mov rcx, rax
  lea rdx, [s_fileop]
  call GetProcAddress
  test rax, rax
  jz .no
  mov rsi, rax
  mov rcx, [main_frame]                           ; (nothing is begun with the machine meanwhile)
  mov rcx, [rcx + frame_t.hwnd]
  xor edx, edx
  call EnableWindow
  pxor xmm0, xmm0                                 ; SHFILEOPSTRUCTW
  movups [rsp + 32], xmm0
  movups [rsp + 48], xmm0
  movups [rsp + 64], xmm0
  and qword [rsp + 80], 0
  mov rcx, [main_frame]
  mov rcx, [rcx + frame_t.hwnd]
  mov [rsp + 32], rcx
  mov dword [rsp + 40], 3                         ; FO_DELETE
  lea rax, [drop_at]
  mov [rsp + 48], rax
  mov word [rsp + 64], 0x40 | 0x10 | 0x4000       ; FOF_ALLOWUNDO | FOF_NOCONFIRMATION | FOF_WANTNUKEWARNING (Windows asks if
  lea rcx, [rsp + 32]                             ;   something is too large for the Recycle Bin)
  call rsi
  mov esi, eax
  mov rcx, [main_frame]
  mov rcx, [rcx + frame_t.hwnd]
  mov edx, 1
  call EnableWindow
  lea rcx, [path1]                                ; whatever it says: without its settings it isn't a machine any more
  lea rdx, [rbx + mach_t.folder]
  lea r8, [w_machine_txt]
  call path_join
  lea rcx, [path1]
  call file_there
  mov edx, esi
  test eax, eax
  jnz .no
.known:
  mov rcx, [rbx + mach_t.image]
  call dr_drop
  and qword [rbx + mach_t.image], 0
  mov word [rbx + mach_t.folder], 0
  mov ecx, [machs_n]                              ; the places in use may be fewer now
.last:
  test ecx, ecx
  jz .counted
  dec ecx
  MACH rax, ecx
  cmp word [rax + mach_t.folder], 0
  je .last
  inc ecx
.counted:
  mov [machs_n], ecx
  call lib_save
  mov eax, 1
  OUT
.no:
  xor eax, eax
FNEND

; ── what a machine has, in words (rcx = set_t -> rax = the text) ──────────────────────────────
FN tell_cpus, 32, rbx, rsi
  mov rbx, rcx
  S_NEW
  mov ecx, [rbx + set_t.cpus]
  cmp ecx, 1
  je .one
  call s_num
  S_ADD " × "
.one:
  imul eax, [rbx + set_t.model], model_t_size
  lea rsi, [models]
  add rsi, rax
  cmp dword [rbx + set_t.mhz], 100                ; (the Crimson with an R4000)
  jne .name
  cmp dword [rbx + set_t.model], MODEL_CRIMSON
  jne .name
  S_ADD "R4000"
  jmp .clock
.name:
  S_ADD [rsi + model_t.cpu]
.clock:
  S_ADD ", "
  S_NUM [rbx + set_t.mhz]
  S_ADD " MHz"
  S_END
FNEND

FN tell_mem, 32, rbx
  mov ebx, [rcx + set_t.mem]
  S_NEW
  test ebx, 1023
  jz .gb
  S_NUM ebx
  S_ADD " MB"
  S_END
  OUT
.gb:
  shr ebx, 10
  S_NUM ebx
  S_ADD " GB"
  S_END
FNEND

FN tell_graphics, 32, rbx
  mov rbx, rcx
  LEAW rax, "None: a serial console"
  cmp dword [rbx + set_t.bare], 0
  jne .out
  S_NEW
  cmp dword [rbx + set_t.pipes], 1
  je .one
  S_NUM [rbx + set_t.pipes]
  S_ADD " × "
.one:
  S_ADD "RealityEngine"
  cmp dword [rbx + set_t.model], MODEL_ONYX4      ; the Onyx has the second generation's
  jb .first
  S_ADD "²"
.first:
  S_ADD ", "
  S_NUM [rbx + set_t.rms]
  S_ADD " × RM"
  S_NUM [rbx + set_t.rmtype]
  S_END
.out:
FNEND

FN tell_desktop, 32, rbx
  mov rbx, rcx
  LEAW rax, "None"
  cmp dword [rbx + set_t.bare], 0
  jne .out
  S_NEW
  S_NUM [rbx + set_t.w]
  S_ADD " × "
  S_NUM [rbx + set_t.h]
  S_END
.out:
FNEND

; tell_disk(rcx = disk_t, rdx = the machine's folder): its file and how large that is
FN tell_disk, 32, rbx, rsi
  mov rbx, rcx
  lea r8, [rcx + disk_t.path]
  cmp word [r8], 0
  je .empty
  lea rcx, [path1]
  call path_whole
  lea rcx, [path1]
  call file_bytes
  mov rsi, rax
  S_NEW
  lea rcx, [rbx + disk_t.path]
  call w_file
  S_ADD rax
  cmp dword [rbx + disk_t.cd], 0
  jne .end
  test rsi, rsi
  js .gone
  S_ADD ", "
  mov rcx, rsi
  call s_gb
.end:
  S_END
  OUT
.gone:
  S_ADD ": the file is gone"
  S_END
  OUT
.empty:
  LEAW rax, "Empty"
FNEND

FN tell_network, 32, rbx
  mov rbx, rcx
  LEAW rax, "None"
  cmp dword [rbx + set_t.ether], ETHER_NONE
  je .out
  LEAW rax, "Bridged to Ethernet"
  cmp dword [rbx + set_t.ether], ETHER_AUTO
  je .out
  S_NEW
  S_ADD "Bridged to "
  lea rcx, [rbx + set_t.adapter]
  call s_add
  S_END
.out:
FNEND

FN tell_sound, 32
  mov ecx, [rcx + set_t.sound]
  LEAW rax, "None"
  jecxz .out
  LEAW rax, "Default device"
  cmp ecx, SOUND_AUTO
  je .out
  LEAW rax, "Default device, alone"
.out:
FNEND

FN tell_shares, 32
  mov ecx, [rcx + set_t.shares_n]
  LEAW rax, "None"
  jecxz .out
  mov [rsp + 32], ecx
  S_NEW
  S_NUM [rsp + 32]
  S_END
.out:
FNEND
STEPS_OVER                                        ; (steps.inc)
