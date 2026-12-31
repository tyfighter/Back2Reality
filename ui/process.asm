;
; process.asm - the machines' processes: how one is started, what it says of itself, where its window lies, its end
;
; ════════════════════════════════════════════════════════════════════════════════════════════════
;  A machine is a b2r process of its own: its settings are the options, and --home says that it is
;  ours (host/page.asm).  It shares a piece of memory with us (page_t), which we look at ten times a second
;  (mach_clock), and its window lies in one of ours: mach_hosts tells it where, whenever that has changed.
;
;  Everything a machine is asked for goes to it as a message that nobody waits for: a machine that
;  hangs doesn't hold up the others, nor the interface.
;
;  The interface can end and leave its machines running.  The next one for the same library finds them, and
;  has a tab for each (mach_find).
; ════════════════════════════════════════════════════════════════════════════════════════════════
;

%include "app.inc"
%include "ptrs.inc"                               ; (sys/: ADDRS, NUMS)

global mach_start, mach_ask, mach_stop, mach_clock, mach_hosts, mach_find, mach_tabs, mach_note, mach_full, mach_said, mach_active
global hosts_leave, mach_dirty, mach_paged, mach_shots, machs_on
global tell_since, tell_last, mach_size_text, mach_fps_text, mach_line, cmd_line_ptr, prom_of

extern lib_known, cd_used                         ; (machine.asm)
extern nvram_new                                  ; (nvram.asm)
extern OpenFileMappingA, MapViewOfFile, UnmapViewOfFile, OpenProcess, GetProcessTimes, GetSystemTimeAsFileTime
extern SendMessageTimeoutW, GetWindowThreadProcessId, GetCurrentProcessId, AllowSetForegroundWindow, FindWindowExW

SHOT_MS     equ 1000                              ; so often the library has a new picture of a machine that runs
STOP_MS     equ 5000                              ; a machine that was switched off and is still there after so long is ended
NOTE_MS     equ 5000                              ; so long its status line says something of the moment
CMD_ROOM    equ 32000                             ; the longest command line of Windows', nearly, letters
HWND_MESSAGE equ -3

section .rdata$z rdata align=2
section .rdata
s_page:     db "Local\b2r-", 0
s_screen:   db "-screen", 0
WSTR w_control, "b2r_control"                     ; (host/control.asm's window)
WSTR w_log,     "log.txt"
WSTR w_nul,     "NUL"
WSTR w_nvram,   "nvram.bin"
align 8, db 0
months: ADDRS
%macro MONTH 1
  ADDRS %%m
  WSTR %%m, %1
%endmacro
  MONTH "January"
  MONTH "February"
  MONTH "March"
  MONTH "April"
  MONTH "May"
  MONTH "June"
  MONTH "July"
  MONTH "August"
  MONTH "September"
  MONTH "October"
  MONTH "November"
  MONTH "December"

section .bss
BOXES                                             ; (its steps: steps.inc)
alignb 8
cl_at:      resq 1                                ; where the command line goes on
now:        resq 1                                ; GetTickCount64, at mach_clock's beginning
name_at:    resb 48
path_at:    resw PATHS + 16
exe_at:     resw PATHS + 16
cmd_line_ptr: array (CMD_ROOM + 768) * 2

section .text

; ── a machine's memory ────────────────────────────────────────────────────────────────────────
; share_open(ecx = a process's number, edx = 1: its pictures, 0: its page) -> rax = where that is, or 0
FN share_open, 32 + 32, rbx, rdi
  mov ebx, edx
  mov eax, ecx
  lea rdi, [name_at]
  lea rdx, [s_page]
.name:
  mov r8b, [rdx]
  inc rdx
  test r8b, r8b
  jz .number
  mov [rdi], r8b
  inc rdi
  jmp .name
.number:                                          ; (its digits, the last one first)
  xor ecx, ecx
  mov r8d, 10
.digit:
  xor edx, edx
  div r8d
  add dl, '0'
  mov [rsp + 40 + rcx], dl
  inc ecx
  test eax, eax
  jnz .digit
.put:
  mov al, [rsp + 40 + rcx - 1]
  mov [rdi], al
  inc rdi
  dec ecx
  jnz .put
  xor eax, eax
  test ebx, ebx
  cmovnz rax, [s_screen]
  mov [rdi], rax
  mov ecx, 6                                      ; FILE_MAP_READ | FILE_MAP_WRITE
  xor edx, edx
  lea r8, [name_at]
  call OpenFileMappingA
  test rax, rax
  jz .out
  mov rbx, rax
  mov rcx, rax
  mov edx, 6
  xor r8d, r8d
  xor r9d, r9d
  mov qword [rsp + 32], 0
  call MapViewOfFile
  mov rdi, rax
  mov rcx, rbx
  call CloseHandle
  mov rax, rdi
.out:
FNEND

; mach_paged(ecx = a machine) -> rax = its page_t, or 0: it doesn't run, or hasn't said anything yet
mach_paged:
  MACH rax, ecx
  mov rax, [rax + mach_t.page]
  ret

; machs_on() -> eax = how many machines run
machs_on:
  xor eax, eax
  xor edx, edx
.machine:
  cmp edx, [machs_n]
  jae .out
  MACH rcx, edx
  inc edx
  cmp dword [rcx + mach_t.state], M_OFF
  je .machine
  inc eax
  jmp .machine
.out:
  ret

; ── starting one ──────────────────────────────────────────────────────────────────────────────
; The command line, put together word by word
%macro CL 1                                       ; CL "--option"
  LEAW rcx, %1
  call cl_word
%endmacro

; cl_word(rcx = a text): one more word; in quotes, as blanks may be in it
cl_word:
  mov rdx, [cl_at]
  mov r8, [cmd_line_ptr]
  lea r8, [r8 + 2 * CMD_ROOM]
  cmp rdx, r8
  jae .out
  mov dword [rdx], ' ' | '"' << 16
  add rdx, 4
.letter:
  movzx eax, word [rcx]
  add rcx, 2
  test eax, eax
  jz .end
  mov [rdx], ax
  add rdx, 2
  cmp rdx, r8
  jb .letter
.end:
  mov dword [rdx], '"'
  add rdx, 2
  mov [cl_at], rdx
.out:
  ret

; cl_more(rcx = a text): it goes on in the last word
cl_more:
  mov rdx, [cl_at]
  sub rdx, 2
  mov r8, [cmd_line_ptr]
  lea r8, [r8 + 2 * CMD_ROOM]
  jmp cl_word.letter

; cl_num(ecx = a number): one more word
FN cl_num, 32, rbx
  mov ebx, ecx
  S_NEW
  S_NUM ebx
  S_END
  mov rcx, rax
  call cl_word
FNEND

; cl_nums(rcx = where numbers are, edx = how many): one word, with commas; all the same: the one
FN cl_nums, 32 + 16, rbx, rsi, rdi
  mov rbx, rcx
  mov esi, edx
  mov eax, [rbx]
  mov ecx, 1
.same:
  cmp ecx, esi
  jae .one
  cmp [rbx + rcx * 4], eax
  jne .each
  inc ecx
  jmp .same
.one:
  mov esi, 1
.each:
  S_NEW
  xor edi, edi
.number:
  test edi, edi
  jz .first
  S_ADD ","
.first:
  mov ecx, [rbx + rdi * 4]
  call s_num
  inc edi
  cmp edi, esi
  jb .number
  S_END
  mov rcx, rax
  call cl_word
FNEND

; prom_of(rcx = mach_t, edx = PROM_*) -> rax = where that file is: as the settings say, or among the
; library's; 0: it is missing
FN prom_of, 32, rbx, rsi
  mov rbx, rcx
  mov esi, edx
  lea r8, [rbx + set_t.prom]
  cmp edx, PROM_BOOT
  je .own
  lea r8, [rbx + set_t.ioprom]
  cmp edx, PROM_IO
  je .own
  lea r8, [rbx + set_t.geprom]
  cmp edx, PROM_GE
  je .own
  jmp .library
.own:
  cmp word [r8], 0
  je .library
  lea rcx, [path_at]
  lea rdx, [rbx + mach_t.folder]
  call path_whole
  lea rax, [path_at]
  OUT
.library:
  mov ecx, [rbx + set_t.model]
  mov edx, esi
  call proms_find
FNEND

; mach_start(ecx = a machine): it runs, and its tab comes to the front.  It does already: that alone
FN mach_start, 32 + 96, rbx, rsi, rdi, r12, r13
  mov esi, ecx
  MACH rbx, ecx
  cmp dword [rbx + mach_t.state], M_OFF
  jne .show
  xor edi, edi                                    ; are its PROMs there?
.prom:
  cmp edi, PROM_GE
  jne .needed
  cmp dword [rbx + set_t.bare], 0
  jne .proms
.needed:
  mov ecx, [rbx + set_t.model]
  mov edx, edi
  call proms_need
  test rax, rax
  jz .nextprom                                    ; (these boards have none of that kind)
  mov rcx, rbx
  mov edx, edi
  call prom_of
  test rax, rax
  jz .lacks
.nextprom:
  inc edi
  cmp edi, PROM_GE + 1
  jb .prom
.proms:
  mov rcx, rbx
  call nvram_new
  mov rcx, rbx
  mov edx, esi
  call mach_line
  ; what it says goes into the machine's folder; it reads nothing, and its console is in the page
  mov dword [rsp + 72], 24                        ; SECURITY_ATTRIBUTES: the machine has these handles too
  and qword [rsp + 80], 0
  mov dword [rsp + 88], 1
  lea rcx, [path_at]
  lea rdx, [rbx + mach_t.folder]
  lea r8, [w_log]
  call path_join
  lea rcx, [path_at]
  mov edx, 0x40000000                             ; GENERIC_WRITE
  mov r8d, 7                                      ; (others may read it meanwhile, or put it away)
  lea r9, [rsp + 72]
  mov dword [rsp + 32], 2                         ; CREATE_ALWAYS
  mov dword [rsp + 40], 0x80                      ; FILE_ATTRIBUTE_NORMAL
  mov qword [rsp + 48], 0
  call CreateFileW
  mov r12, rax
  lea rcx, [w_nul]
  mov edx, 0xc0000000                             ; GENERIC_READ | GENERIC_WRITE
  mov r8d, 3
  lea r9, [rsp + 72]
  mov dword [rsp + 32], 3                         ; OPEN_EXISTING
  mov dword [rsp + 40], 0x80
  mov qword [rsp + 48], 0
  call CreateFileW
  mov r13, rax
  lea rdi, [startup]
  mov dword [rdi], 104                            ; STARTUPINFOW
  mov dword [rdi + 60], 0x100                     ; STARTF_USESTDHANDLES
  mov [rdi + 80], r13
  mov [rdi + 88], r13
  mov [rdi + 96], r12
  xor ecx, ecx
  mov rdx, [cmd_line_ptr]
  xor r8d, r8d
  xor r9d, r9d
  mov dword [rsp + 32], 1                         ; it inherits what can be
  mov dword [rsp + 40], 0x08000000                ; CREATE_NO_WINDOW: no console of Windows'
  mov qword [rsp + 48], 0
  lea rax, [rbx + mach_t.folder]
  mov [rsp + 56], rax
  mov [rsp + 64], rdi
  lea rax, [process]
  mov [rsp + 72], rax
  call CreateProcessW
  mov edi, eax
  test eax, eax
  jnz .made
  call GetLastError
  mov [rsp + 96], eax
.made:
  mov rcx, r12
  call CloseHandle
  mov rcx, r13
  call CloseHandle
  test edi, edi
  jz .fails
  mov rcx, [process + 8]
  call CloseHandle                                ; (its thread's handle)
  mov rax, [process]
  mov [rbx + mach_t.proc], rax
  mov eax, [process + 16]
  mov [rbx + mach_t.pid], eax
  mov dword [rbx + mach_t.state], M_START
  mov dword [rbx + mach_t.code], 0
  mov dword [rbx + mach_t.up], 0
  mov qword [rbx + mach_t.page], 0
  mov qword [rbx + mach_t.told_w], 0
  mov qword [rbx + mach_t.told_at], 0
  mov qword [rbx + mach_t.kill_at], 0
  mov dword [rbx + mach_t.told_front], 0
  mov dword [rbx + mach_t.stop_was], 0
  call GetTickCount64
  mov [rbx + mach_t.since], rax
  lea rcx, [rbx + set_t.last]
  call date_now
  mov ecx, esi
  call mach_save
.show:
  mov ecx, esi
  call tab_main
  mov ecx, eax
  call tab_show
  call fr_all_dirty
  OUT
.lacks:                                           ; the page that says which, and takes them
  mov dword [lib_view], LIB_PROMS
  call lib_front
  S_NEW
  lea rax, [rbx + set_t.name]
  S_ADD rax
  S_ADD " starts from the PROMs on its boards, and one of them is missing: "
  mov ecx, [rbx + set_t.model]
  mov edx, edi
  call proms_need
  mov rdi, rdx
  S_ADD rax
  S_ADD ", "
  S_ADD rdi
  S_ADD ". Drop the file onto B2R's window, or add it here."
  S_END
  mov rdx, rax
  LEAW rcx, "A PROM file is missing"
  call ask_tell
  OUT
.fails:
  S_NEW
  lea rcx, [rbx + mach_t.folder]
  call file_there
  cmp eax, 2
  je .folder
  S_ADD "Its folder isn't there: "
  lea rax, [rbx + mach_t.folder]
  S_ADD rax
  jmp .why
.folder:
  S_ADD "Windows doesn't start B2R a second time (error "
  mov ecx, [rsp + 96]
  call s_num
  S_ADD ")."
.why:
  S_END
  mov rdx, rax
  LEAW rcx, "The machine can't be started"
  call ask_tell
FNEND
section .bss
alignb 8
startup:    resb 104
process:    resq 3                                ; PROCESS_INFORMATION
section .text

; date_now(rcx = room for 17 letters): YYYY-MM-DD hh:mm, by this PC's clock
FN date_now, 32 + 24, rbx
  mov rbx, rcx
  lea rcx, [rsp + 32]
  call GetLocalTime
  movzx eax, word [rsp + 32]                      ; SYSTEMTIME: year, month, day of the week, day, hour, minute
  mov ecx, 100
  xor edx, edx
  div ecx
  mov r8d, edx
  call .two
  mov eax, r8d
  call .two
  mov word [rbx], '-'
  add rbx, 2
  movzx eax, word [rsp + 34]
  call .two
  mov word [rbx], '-'
  add rbx, 2
  movzx eax, word [rsp + 38]
  call .two
  mov word [rbx], ' '
  add rbx, 2
  movzx eax, word [rsp + 40]
  call .two
  mov word [rbx], ':'
  add rbx, 2
  movzx eax, word [rsp + 42]
  call .two
  mov word [rbx], 0
  OUT
.two:                                             ; (eax below 100)
  xor edx, edx
  mov r9d, 10
  div r9d
  add eax, '0'
  add edx, '0'
  mov [rbx], ax
  mov [rbx + 2], dx
  add rbx, 4
  ret
FNEND

; mach_line(rcx = mach_t): its command line, in cmd_line
FN mach_line, 32 + 16, rbx, rsi, rdi, r12
  mov rbx, rcx
  mov rax, [cmd_line_ptr]
  sub rax, 2                                      ; (without the blank before the first word)
  mov [cl_at], rax
  xor ecx, ecx
  lea rdx, [exe_at]
  mov r8d, PATHS
  call GetModuleFileNameW
  lea rcx, [exe_at]
  call cl_word
  ; the machine
  CL "--system"
  imul r12d, [rbx + set_t.model], model_t_size
  lea rax, [models]
  add r12, rax
  mov rcx, [r12 + model_t.system]
  call cl_word
  mov eax, [rbx + set_t.model]
  cmp eax, MODEL_ONYX4
  jb .cpus
  CL "--num-cpus"
  mov ecx, [rbx + set_t.cpus]
  call cl_num
.cpus:
  mov eax, [rbx + set_t.model]
  cmp eax, MODEL_CRIMSON
  je .clock
  cmp eax, MODEL_ONYX4
  jne .mem
.clock:
  CL "--cpu-mhz"
  mov ecx, [rbx + set_t.mhz]
  call cl_num
.mem:
  CL "--mem"
  mov ecx, [rbx + set_t.mem]
  call cl_num
  CL "--home"
  lea rcx, [rbx + mach_t.folder]
  call cl_word
  CL "-q"                                         ; (its log is for a person: not each access to hardware we don't know)
  ; what is on its boards
  CL "-n"
  lea r8, [rbx + set_t.nvram]
  cmp word [r8], 0
  jne .nvram
  lea r8, [w_nvram]
.nvram:
  lea rcx, [path_at]
  lea rdx, [rbx + mach_t.folder]
  call path_whole
  lea rcx, [path_at]
  call cl_word
  CL "-p"
  mov edx, PROM_BOOT
  call .prom
  CL "-i"
  mov edx, PROM_IO
  call .prom
  mov ecx, [rbx + set_t.model]
  mov edx, PROM_E2
  call proms_need
  test rax, rax
  jz .disks
  CL "--e2prom"
  mov edx, PROM_E2
  call .prom
.disks:
  ; its disks and CD-ROM drives
  cmp dword [rbx + set_t.forget], 0
  je .each
  xor esi, esi                                    ; (-o wants a disk after it)
.any:
  cmp esi, [rbx + set_t.disks_n]
  jae .each
  imul eax, esi, disk_t_size
  inc esi
  cmp dword [rbx + rax + set_t.disks + disk_t.cd], 0
  jne .any
  CL "-o"
.each:
  xor esi, esi
.disk:
  cmp esi, [rbx + set_t.disks_n]
  jae .shares
  imul edi, esi, disk_t_size
  lea rdi, [rbx + rdi + set_t.disks]
  inc esi
  LEAW rcx, "-D"
  LEAW rdx, "-R"
  cmp dword [rdi + disk_t.cd], 0
  cmovne rcx, rdx
  call cl_word
  S_NEW
  mov ecx, [rdi + disk_t.unit]
  shr ecx, 4
  call s_num
  S_ADD ","
  mov ecx, [rdi + disk_t.unit]
  and ecx, 15
  call s_num
  S_END
  mov rcx, rax
  call cl_word
  cmp word [rdi + disk_t.path], 0
  je .disk                                        ; (a drive with nothing in it)
  LEAW rcx, ","
  call cl_more
  lea rcx, [path_at]
  lea rdx, [rbx + mach_t.folder]
  lea r8, [rdi + disk_t.path]
  call path_whole
  lea rcx, [path_at]
  call cl_more
  jmp .disk
.shares:
  xor esi, esi
.share:
  cmp esi, [rbx + set_t.shares_n]
  jae .screen
  imul edi, esi, share_t_size
  lea rdi, [rbx + rdi + set_t.shares]
  inc esi
  LEAW rcx, "--share"
  LEAW rdx, "--share-ro"
  cmp dword [rdi + share_t.ro], 0
  cmovne rcx, rdx
  call cl_word
  lea rcx, [path_at]
  lea rdx, [rbx + mach_t.folder]
  lea r8, [rdi + share_t.path]
  call path_whole
  lea rcx, [path_at]
  call cl_word
  jmp .share
.screen:
  ; its RealityEngine
  cmp dword [rbx + set_t.bare], 0
  jne .net
  CL "-G"
  mov edx, PROM_GE
  call .prom
  cmp dword [rbx + set_t.pipes], 1
  jbe .managers
  CL "--pipes"
  mov ecx, [rbx + set_t.pipes]
  call cl_num
  CL "--layout"
  LEAW rcx, "side"
  LEAW rdx, "stack"
  cmp dword [rbx + set_t.apart], 0
  cmovne rcx, rdx
  call cl_word
.managers:
  CL "--rms"
  lea rcx, [rbx + set_t.rms]
  mov edx, [rbx + set_t.pipes]
  call cl_nums
  CL "--rmtype"
  lea rcx, [rbx + set_t.rmtype]
  mov edx, [rbx + set_t.pipes]
  call cl_nums
  cmp dword [rbx + set_t.w], 1280                 ; (that is the usual one, SGI's own format)
  jne .size
  cmp dword [rbx + set_t.h], 1024
  je .sized
.size:
  CL "--size"
  S_NEW
  mov ecx, [rbx + set_t.w]
  call s_num
  S_ADD "x"
  mov ecx, [rbx + set_t.h]
  call s_num
  S_END
  mov rcx, rax
  call cl_word
.sized:
  cmp dword [rbx + set_t.exact], 0
  je .hle
  CL "--jit"
.hle:
  cmp dword [rbx + set_t.refresh], 0
  je .hertz
  CL "-b"
.hertz:
  cmp dword [rbx + set_t.raw], 0
  je .net
  CL "--raw-mouse"
.net:
  cmp dword [rbx + set_t.ether], ETHER_NONE
  je .sound
  CL "--ether"
  LEAW rcx, "auto"
  lea rdx, [rbx + set_t.adapter]
  cmp dword [rbx + set_t.ether], ETHER_NAME
  cmove rcx, rdx
  call cl_word
  cmp word [rbx + set_t.mac], 0
  je .sound
  CL "--mac"
  lea rcx, [rbx + set_t.mac]
  call cl_word
.sound:
  ; the Onyx's Audio/Serial Option: sound, serial ports, or both
  cmp dword [rbx + set_t.model], MODEL_ONYX4
  jb .threads
  cmp dword [rbx + set_t.sound], SOUND_NONE
  jne .aso
  xor esi, esi
.port:
  imul eax, esi, 64 * 2
  cmp word [rbx + rax + set_t.ports], 0
  jne .aso
  inc esi
  cmp esi, 6
  jb .port
  jmp .threads
.aso:
  CL "--aso"
  CL "--sound"
  LEAW rcx, "none"
  mov eax, [rbx + set_t.sound]
  LEAW rdx, "auto"
  cmp eax, SOUND_AUTO
  cmove rcx, rdx
  LEAW rdx, "exclusive"
  cmp eax, SOUND_ONLY
  cmove rcx, rdx
  call cl_word
  xor esi, esi
.portline:
  imul edi, esi, 64 * 2
  lea rdi, [rbx + rdi + set_t.ports]
  cmp word [rdi], 0
  je .noport
  CL "--aso-port"
  S_NEW
  lea ecx, [rsi + 72]
  call s_num
  S_ADD ","
  S_ADD rdi
  S_END
  mov rcx, rax
  call cl_word
.noport:
  inc esi
  cmp esi, 6
  jb .portline
.threads:
  cmp dword [rbx + set_t.oneth], 0
  je .options
  CL "--one-thread"
.options:                                         ; and what the person added, as it is
  cmp word [rbx + set_t.options], 0
  je .out
  mov rdx, [cl_at]
  mov dword [rdx], ' '
  add rdx, 2
  lea rcx, [rbx + set_t.options]
.letter:
  movzx eax, word [rcx]
  add rcx, 2
  mov [rdx], ax
  add rdx, 2
  test eax, eax
  jnz .letter
.out:                                             ; quotes are only for words with a blank, and for empty ones
  mov rsi, [cmd_line_ptr]
  mov rdi, rsi
.quote:
  movzx eax, word [rsi]
  cmp eax, '"'
  jne .plain
  xor ecx, ecx                                    ; what is between these two: how long, with a blank?
  xor edx, edx
.between:
  inc ecx
  movzx eax, word [rsi + rcx * 2]
  cmp eax, ' '
  sete r8b
  or dl, r8b
  test eax, eax
  jz .close
  cmp eax, '"'
  jne .between
.close:
  cmp ecx, 1
  sete r8b
  or dl, r8b
  jz .bare
  inc ecx                                         ; as it is, with both
  rep movsw
  jmp .quote
.bare:
  add rsi, 2
  dec ecx
  rep movsw
  add rsi, 2
  jmp .quote
.plain:
  mov [rdi], ax
  add rsi, 2
  add rdi, 2
  test eax, eax
  jnz .quote
  OUT
.prom:                                            ; edx = PROM_*: where that file is, one more word; or, if it is missing,
  sub rsp, 40                                     ; where it will be (only the settings show that: no machine starts then)
  mov [rsp + 32], edx
  mov rcx, rbx
  call prom_of
  test rax, rax
  jnz .promword
  mov ecx, [rbx + set_t.model]
  mov edx, [rsp + 32]
  call proms_place
.promword:
  mov rcx, rax
  call cl_word
  add rsp, 40
  ret
FNEND

; ── what they say ─────────────────────────────────────────────────────────────────────────────
; mach_dirty(ecx = a machine): the windows that show it are painted anew
FN mach_dirty, 32, rbx, rsi, rdi
  mov esi, ecx
  mov rbx, [frames_ptr]
  mov edi, FRAMES
.frame:
  cmp qword [rbx + frame_t.hwnd], 0
  je .next
  cmp dword [rbx + frame_t.kind], F_OWN
  ja .next
  mov eax, [rbx + frame_t.front]
  mov eax, [rbx + frame_t.tabs + rax * 4]
  test eax, eax
  jz .library
  movzx eax, al
  cmp eax, esi
  jne .next
.dirty:
  mov rcx, rbx
  call fr_dirty
.next:
  add rbx, frame_t_size
  dec edi
  jnz .frame
  OUT
.library:
  cmp dword [lib_view], LIB_MACH
  jne .next
  cmp [lib_sel], esi
  je .dirty
  jmp .next
FNEND

; mach_clock(): ten times a second: what has changed with the machines
FN mach_clock, 32, rbx, rsi
  call GetTickCount64
  mov [now], rax
  xor esi, esi
.machine:
  cmp esi, [machs_n]
  jae .out
  MACH rbx, esi
  cmp dword [rbx + mach_t.state], M_OFF
  je .next
  mov rcx, [rbx + mach_t.proc]
  xor edx, edx
  call WaitForSingleObject
  test eax, eax
  jz .ended
  mov rax, [rbx + mach_t.kill_at]                 ; (switched off, and doesn't go)
  test rax, rax
  jz .lives
  cmp [now], rax
  jb .lives
  mov qword [rbx + mach_t.kill_at], 0
  mov rcx, [rbx + mach_t.proc]
  mov edx, 1
  call TerminateProcess
  jmp .next
.lives:
  cmp qword [rbx + mach_t.page], 0
  jne .page
  mov ecx, esi
  call mach_meet
  cmp qword [rbx + mach_t.page], 0
  je .next
.page:
  mov ecx, esi
  call mach_heed
  mov ecx, esi
  call mach_view
  mov ecx, esi
  call view_pictures
  mov ecx, esi
  call con_more
.next:
  inc esi
  jmp .machine
.ended:
  mov ecx, esi
  call mach_ended
  jmp .next
.out:
FNEND

; mach_meet(ecx = a machine that has been started): its page, if that is there now; it knows us from then on
FN mach_meet, 32, rbx
  MACH rbx, ecx
  mov ecx, [rbx + mach_t.pid]
  xor edx, edx
  call share_open
  test rax, rax
  jz .out
  cmp dword [rax + page_t.magic], PAGE_MAGIC
  jne .early
  cmp dword [rax + page_t.version], PAGE_VERSION
  jne .early
  mov [rbx + mach_t.page], rax
  mov ecx, [rax + page_t.ask_n]                   ; (what an earlier interface was told isn't told again, but for what still waits)
  mov edx, ecx
  shl edx, 8
  xor edx, [rax + page_t.ask_said]
  shr edx, 8
  jz .asked
  dec ecx
.asked:
  mov [rbx + mach_t.asked], ecx
  mov dword [rbx + mach_t.state], M_RUN
  mov rbx, rax
  call GetCurrentProcessId
  mov [rbx + page_t.ui], eax
  call fr_all_dirty
  OUT
.early:
  mov rcx, rax
  call UnmapViewOfFile
.out:
FNEND

; mach_heed(ecx = a machine that runs): what its page has now that it hadn't before
FN mach_heed, 32 + 16, rbx, rsi, rdi, r12
  mov esi, ecx
  MACH rbx, ecx
  mov rdi, [rbx + mach_t.page]
  xor r12d, r12d                                  ; 1: something that is seen has changed
  mov eax, [rdi + page_t.up]
  cmp eax, [rbx + mach_t.up]
  je .up
  mov [rbx + mach_t.up], eax
  call fr_all_dirty
.up:
  mov eax, [rdi + page_t.stopping]
  cmp eax, [rbx + mach_t.stop_was]
  je .stop
  mov [rbx + mach_t.stop_was], eax
  mov [rsp + 40], eax
  call fr_all_dirty
  cmp dword [rsp + 40], PS_CANT
  jne .stop
  mov ecx, esi
  call ask_cant
.stop:
  mov eax, [rdi + page_t.ask_n]                   ; it has something to say
  mov ecx, esi
  cmp eax, [rbx + mach_t.asked]
  je .asked
  mov [rbx + mach_t.asked], eax
  call ask_theirs
.asked:
  mov ecx, esi
  call ask_lost
  mov rax, [rdi + page_t.w]                       ; (and .h)
  cmp rax, [rbx + mach_t.dw]
  je .size
  mov [rbx + mach_t.dw], rax
  mov r12d, 1
.size:
  mov eax, [rdi + page_t.disc_n]
  cmp eax, [rbx + mach_t.discs]
  je .disc
  mov [rbx + mach_t.discs], eax
  mov r12d, 1
%assign i PAGE_CDS - 1                            ; (so that the first drive's comes first in the list)
%rep PAGE_CDS
  lea rcx, [rdi + page_t.discs + i * 2 * PATHS]
  call cd_used
  %assign i i - 1
%endrep
.disc:
  mov eax, [rdi + page_t.fps]
  shl eax, 2
  mov ecx, [rdi + page_t.taken]
  lea eax, [rax + rcx * 2]
  or eax, [rdi + page_t.full]
  cmp eax, [rbx + mach_t.was]
  je .state
  mov [rbx + mach_t.was], eax
  mov r12d, 1
.state:
  mov eax, [rdi + page_t.beat]
  cmp eax, [rbx + mach_t.beat]
  je .beat
  mov [rbx + mach_t.beat], eax
  movups xmm0, [rdi + page_t.load]
  movups xmm1, [rdi + page_t.load + 16]
  movups [rbx + mach_t.load], xmm0
  movups [rbx + mach_t.load + 16], xmm1
  xor ecx, ecx                                    ; which devices did something since
  xor edx, edx
.act:
  mov eax, [rdi + page_t.acts + rcx * 4]
  cmp eax, [rbx + mach_t.acts_n + rcx * 4]
  je .idle
  mov [rbx + mach_t.acts_n + rcx * 4], eax
  bts edx, ecx
.idle:
  inc ecx
  cmp ecx, 8
  jb .act
  mov [rbx + mach_t.acts], edx
  mov r12d, 1
.beat:
  mov rax, [rbx + mach_t.noted]
  test rax, rax
  jz .note
  cmp [now], rax
  jb .note
  and qword [rbx + mach_t.noted], 0
  mov r12d, 1
.note:
  mov rax, [rdi + page_t.con_n]
  cmp rax, [rbx + mach_t.con_was]
  je .con
  mov [rbx + mach_t.con_was], rax
  mov r12d, 1
.con:
  test r12d, r12d
  jz .out
  mov ecx, esi
  call mach_dirty
.out:
FNEND

; mach_shots(ecx = a machine that runs) -> rax = the pixels of the last picture that it has made for us (host/page.inc PAGE_SCREEN), or 0
FN mach_shots, 32, rbx
  MACH rbx, ecx
  mov rax, [rbx + mach_t.shots]
  test rax, rax
  jnz .out
  mov ecx, [rbx + mach_t.pid]
  mov edx, 1
  call share_open
  mov [rbx + mach_t.shots], rax
.out:
FNEND

; mach_view(ecx = a machine that runs): while the library shows it, a picture of its screen each second
FN mach_view, 32, rbx, rsi, rdi
  mov esi, ecx
  MACH rbx, ecx
  mov rdi, [rbx + mach_t.page]
  cmp [lib_sel], esi
  jne .out
  cmp dword [lib_view], LIB_MACH
  jne .out
  cmp dword [lib_part], 0
  jne .out
  cmp qword [rdi + page_t.hwnd], 0
  je .out
  mov rax, [main_frame]
  test rax, rax
  jz .out
  mov ecx, [rax + frame_t.front]
  cmp dword [rax + frame_t.tabs + rcx * 4], TAB_LIB
  jne .out
  mov rcx, [rax + frame_t.hwnd]
  call IsIconic
  test eax, eax
  jnz .out
  mov eax, [rdi + page_t.shot]
  cmp eax, [rdi + page_t.shot_n]                  ; one has been asked for, and isn't there yet
  jne .out
  cmp eax, [rbx + mach_t.shot]
  je .next
  mov [rbx + mach_t.shot], eax                    ; this one is new
  mov ecx, esi
  call mach_shots
  test rax, rax
  jz .next
  mov rcx, rax
  mov edx, [rdi + page_t.shot_w]
  mov r8d, [rdi + page_t.shot_h]
  mov eax, edx
  imul eax, r8d
  test eax, eax
  jz .next
  cmp eax, PAGE_SCREEN / 4
  ja .next
  lea r9d, [rdx * 4]
  call dr_image
  test rax, rax
  jz .next
  mov rcx, [rbx + mach_t.image]
  mov [rbx + mach_t.image], rax
  call dr_drop
  mov eax, [rdi + page_t.shot_w]
  mov [rbx + mach_t.iw], eax
  mov eax, [rdi + page_t.shot_h]
  mov [rbx + mach_t.ih], eax
  mov ecx, esi
  call mach_dirty
.next:
  mov rax, [now]
  sub rax, [rbx + mach_t.shot_at]
  cmp rax, SHOT_MS
  jb .out
  mov rax, [now]
  mov [rbx + mach_t.shot_at], rax
  inc dword [rdi + page_t.shot]
.out:
FNEND

; mach_ended(ecx = a machine whose process has ended): it is off, and its tabs go
FN mach_ended, 32 + 16, rbx, rsi
  mov esi, ecx
  MACH rbx, ecx
  mov dword [rsp + 40], 0
  mov rcx, [rbx + mach_t.proc]
  lea rdx, [rsp + 40]
  call GetExitCodeProcess
  mov eax, [rsp + 40]
  cmp dword [rbx + mach_t.state], M_START         ; (it ended before it had said a word: that is an error)
  jne .code
  test eax, eax
  jnz .code
  mov eax, 1
.code:
  cmp dword [rbx + mach_t.cut], 0                 ; (switched off by hand)
  je .coded
  xor eax, eax
.coded:
  mov [rbx + mach_t.code], eax
  mov rcx, [rbx + mach_t.proc]
  call CloseHandle
  mov rcx, [rbx + mach_t.page]
  test rcx, rcx
  jz .paged
  call UnmapViewOfFile
.paged:
  mov rcx, [rbx + mach_t.shots]
  test rcx, rcx
  jz .shown
  call UnmapViewOfFile
.shown:
  xor eax, eax
  mov [rbx + mach_t.proc], rax
  mov [rbx + mach_t.page], rax
  mov [rbx + mach_t.shots], rax
  mov [rbx + mach_t.told_w], rax
  mov [rbx + mach_t.told_at], rax
  mov [rbx + mach_t.kill_at], rax
  mov [rbx + mach_t.noted], rax
  mov [rbx + mach_t.told_front], eax
  mov [rbx + mach_t.stop_was], eax
  mov [rbx + mach_t.state], eax                   ; M_OFF
  mov [rbx + mach_t.up], eax
  mov [rbx + mach_t.pid], eax
  mov [rbx + mach_t.cut], eax
  mov [rbx + mach_t.shot], eax
  mov [rbx + mach_t.dw], rax
  mov [rbx + mach_t.discs], eax
  mov [rbx + mach_t.asked], eax
  mov ecx, esi
  call ask_drop
  mov ecx, esi
  call mach_look
  mov ecx, esi
  call con_free
  xor eax, eax                                    ; reset: it is switched on again, and keeps its tabs
  xchg eax, [rbx + mach_t.anew]
  test eax, eax
  jz .off
  mov ecx, esi
  call mach_start
  OUT
.off:
  mov ecx, esi
  call tab_gone
  cmp dword [rbx + mach_t.code], 0                ; what it said last tells why
  je .said
  cmp [lib_sel], esi
  jne .said
  mov dword [lib_part], 2
.said:
  call fr_all_dirty
  call app_left
FNEND

; mach_find(): the machines that an earlier interface left running are ours again
FN mach_find, 32 + 48, rbx, rsi, rdi, r12
  call GetTickCount64
  mov [now], rax
  xor ebx, ebx
.window:
  mov rcx, HWND_MESSAGE
  mov rdx, rbx
  lea r8, [w_control]
  xor r9d, r9d
  call FindWindowExW
  mov rbx, rax
  test rax, rax
  jz .out
  mov dword [rsp + 40], 0
  mov rcx, rax
  lea rdx, [rsp + 40]
  call GetWindowThreadProcessId
  mov ecx, [rsp + 40]
  xor edx, edx
  call share_open                                 ; (one that no interface started has no page)
  mov rdi, rax
  test rax, rax
  jz .window
  cmp dword [rdi + page_t.magic], PAGE_MAGIC
  jne .not
  cmp dword [rdi + page_t.version], PAGE_VERSION
  jne .not
  mov r8d, [rdi + page_t.ui]                      ; another library's interface has it?
  test r8d, r8d
  jz .free
  mov ecx, 0x00100000                             ; SYNCHRONIZE
  xor edx, edx
  call OpenProcess
  test rax, rax
  jz .free
  mov r12, rax
  mov rcx, rax
  xor edx, edx
  call WaitForSingleObject
  mov [rsp + 44], eax
  mov rcx, r12
  call CloseHandle
  cmp dword [rsp + 44], 0                         ; (it has ended)
  jne .not
.free:
  lea rcx, [rdi + page_t.folder]
  call lib_known
  mov esi, eax
  test eax, eax
  js .not
  MACH r12, eax
  cmp dword [r12 + mach_t.state], M_OFF
  jne .not
  mov ecx, 0x00101001                             ; SYNCHRONIZE, QUERY_LIMITED_INFORMATION, TERMINATE
  xor edx, edx
  mov r8d, [rsp + 40]
  call OpenProcess
  test rax, rax
  jz .not
  mov [r12 + mach_t.proc], rax
  mov [r12 + mach_t.page], rdi
  mov eax, [rsp + 40]
  mov [r12 + mach_t.pid], eax
  mov dword [r12 + mach_t.state], M_RUN
  mov dword [r12 + mach_t.code], 0
  mov rcx, [r12 + mach_t.proc]                    ; since when it runs
  lea rdx, [rsp + 48]
  lea r8, [rsp + 56]
  lea r9, [rsp + 64]
  lea rax, [rsp + 72]
  mov [rsp + 32], rax
  call GetProcessTimes
  lea rcx, [rsp + 56]
  call GetSystemTimeAsFileTime
  mov rax, [rsp + 56]
  sub rax, [rsp + 48]
  xor edx, edx
  mov ecx, 10000
  div rcx
  mov rcx, [now]
  sub rcx, rax
  mov [r12 + mach_t.since], rcx
  call GetCurrentProcessId
  mov [rdi + page_t.ui], eax
  jmp .window
.not:
  mov rcx, rdi
  call UnmapViewOfFile
  jmp .window
.out:
FNEND

; mach_tabs(): a tab for each machine that runs (behind the library's: the interface has just been started)
FN mach_tabs, 32, rbx, rsi
  xor esi, esi
  xor ebx, ebx
.machine:
  cmp esi, [machs_n]
  jae .done
  MACH rax, esi
  mov ecx, esi
  inc esi
  cmp dword [rax + mach_t.state], M_OFF
  je .machine
  call tab_main
  mov ecx, eax
  call tab_show
  mov ebx, 1
  jmp .machine
.done:
  test ebx, ebx
  jz .out
  call lib_front
.out:
FNEND

; ── where their windows lie ───────────────────────────────────────────────────────────────────
; mach_hosts(): each machine's window is told where it is now, if that isn't where it was told before.  Its tab is in
; front: in the place that the paint has left for it; behind, or the window is minimized: out of sight, but in that window;
; no tab: in none
FN mach_hosts, 32 + 16, rbx, rsi, rdi, r12, r13, r14
  xor esi, esi
.machine:
  cmp esi, [machs_n]
  jae .out
  MACH rbx, esi
  mov rdi, [rbx + mach_t.page]
  test rdi, rdi
  jz .next
  cmp qword [rdi + page_t.hwnd], 0
  je .next
  xor r12d, r12d                                  ; r12: in which window, r13: where there, r14: 1: that is the active one
  xor r13d, r13d
  xor r14d, r14d
  lea ecx, [rsi + TAB_SCREEN]
  call tab_find
  test rax, rax
  jz .where
  mov r12, [rax + frame_t.hwnd]
  mov ecx, [rax + frame_t.flags]
  shr ecx, 1
  and ecx, 1
%if FL_ACTIVE != 2
  %error "mach_hosts: the flag's place"
%endif
  mov r14d, ecx
  cmp edx, [rax + frame_t.front]
  jne .where
  mov ecx, [rax + frame_t.host + box_t.r]
  sub ecx, [rax + frame_t.host + box_t.l]
  jle .where
  mov edx, [rax + frame_t.host + box_t.b]
  sub edx, [rax + frame_t.host + box_t.t]
  jle .where
  movzx r13d, dx
  shl r13, 16
  mov r13w, cx
  shl r13, 16
  mov r13w, [rax + frame_t.host + box_t.t]
  shl r13, 16
  mov r13w, [rax + frame_t.host + box_t.l]
  mov rcx, r12
  call IsIconic
  test eax, eax
  jz .where
  xor r13d, r13d
.where:
  cmp r12, [rbx + mach_t.told_w]
  jne .tell
  cmp r13, [rbx + mach_t.told_at]
  je .front
.tell:
  mov [rbx + mach_t.told_w], r12
  mov [rbx + mach_t.told_at], r13
  mov rcx, [rdi + page_t.hwnd]
  mov edx, WM_SCR_HOST
  mov r8, r12
  mov r9, r13
  call PostMessageW
.front:
  cmp r14d, [rbx + mach_t.told_front]
  je .next
  mov [rbx + mach_t.told_front], r14d
  mov rcx, [rdi + page_t.hwnd]
  mov edx, WM_SCR_FRONT
  mov r8d, r14d
  xor r9d, r9d
  call PostMessageW
.next:
  inc esi
  jmp .machine
.out:
FNEND

; hosts_leave(rcx = a frame whose window is about to go): the machines' windows come out of it first: Windows would take them along.
; This is waited for, but not for long: a machine whose window was taken makes another one (gfx/screen.asm win_own)
FN hosts_leave, 32 + 32, rbx, rsi, rdi
  mov rdi, [rcx + frame_t.hwnd]
  xor esi, esi
.machine:
  cmp esi, [machs_n]
  jae .out
  MACH rbx, esi
  inc esi
  cmp [rbx + mach_t.told_w], rdi
  jne .machine
  mov rax, [rbx + mach_t.page]
  test rax, rax
  jz .machine
  and qword [rbx + mach_t.told_w], 0
  and qword [rbx + mach_t.told_at], 0
  mov rcx, [rax + page_t.hwnd]
  mov edx, WM_SCR_HOST
  xor r8d, r8d
  xor r9d, r9d                                    ; HOST_HIDE
  mov dword [rsp + 32], 2                         ; SMTO_ABORTIFHUNG
  mov dword [rsp + 40], 500
  mov qword [rsp + 48], 0
  call SendMessageTimeoutW
  jmp .machine
.out:
FNEND

; ── what they are told ────────────────────────────────────────────────────────────────────────
; mach_ask(ecx = a machine): IRIX is to shut down, and the machine to end
mach_ask:
  xor edx, edx                                    ; STOP_DOWN

; mach_stop(ecx = a machine, edx = STOP_*, or STOP_RESET: off and on again)
FN mach_stop, 32 + 16, rbx, rsi
  mov esi, edx
  MACH rbx, ecx
  cmp dword [rbx + mach_t.state], M_OFF
  je .out
  cmp esi, STOP_RESET
  jne .stop
  mov dword [rbx + mach_t.anew], 1
  mov esi, STOP_NOW
.stop:
  mov rax, [rbx + mach_t.page]
  test rax, rax
  jz .kill                                        ; (it hasn't got that far yet)
  mov rcx, [rax + page_t.ctl]
  test rcx, rcx
  jz .kill
  mov edx, WM_STOPIT
  mov r8d, esi
  xor r9d, r9d
  call PostMessageW
  test eax, eax
  jz .kill
  cmp esi, STOP_NOW
  jne .dirty
  mov dword [rbx + mach_t.cut], 1
  call GetTickCount64
  add rax, STOP_MS
  mov [rbx + mach_t.kill_at], rax
.dirty:
  call fr_all_dirty
  OUT
.kill:
  mov dword [rbx + mach_t.cut], 1
  mov rcx, [rbx + mach_t.proc]
  mov edx, 1
  call TerminateProcess
.out:
FNEND

; mach_full(ecx = a machine, edx = 1: its screen is to fill the monitor, 0: no longer)
FN mach_full, 32, rbx, rsi
  mov esi, edx
  MACH rbx, ecx
  mov rax, [rbx + mach_t.page]
  test rax, rax
  jz .out
  mov rbx, rax
  cmp qword [rbx + page_t.hwnd], 0
  je .out
  mov ecx, [rbx + page_t.pid]                     ; (its window is to be the one in front)
  call AllowSetForegroundWindow
  mov rcx, [rbx + page_t.hwnd]
  mov edx, WM_SCR_FULL
  mov r8d, esi
  xor r9d, r9d
  call PostMessageW
.out:
FNEND

; mach_active(rcx = a frame, edx = WM_ACTIVATE's wParam): it is the window in front.  If the machine in it fills the monitor, that one's
; window is what is seen, and is to be the one with the keyboard
FN mach_active, 32
  test dx, dx
  jz .out
  cmp dword [rcx + frame_t.kind], F_OWN
  ja .out
  mov eax, [rcx + frame_t.front]
  mov eax, [rcx + frame_t.tabs + rax * 4]
  test eax, TAB_SCREEN
  jz .out
  movzx eax, al
  MACH rax, eax
  mov rax, [rax + mach_t.page]
  test rax, rax
  jz .out
  cmp dword [rax + page_t.full], 0
  je .out
  mov rcx, [rax + page_t.hwnd]
  mov edx, WM_ACTIVATE                            ; (once this one is through)
  call SetForegroundWindow
.out:
FNEND

; mach_said(rcx = a frame, edx = HOSTED_*, r8d = a machine's process): (WM_HOSTED) the mouse and the keyboard are Windows' again:
; so the keys are ours from now on
FN mach_said, 32, rbx
  mov rbx, rcx
  cmp edx, HOSTED_FREE
  jne .out
  test dword [rbx + frame_t.flags], FL_ACTIVE
  jz .out
  mov rcx, [rbx + frame_t.hwnd]
  call SetFocus
.out:
FNEND

; mach_note(ecx = a machine, rdx = a text): its status line says that for a while
FN mach_note, 32, rbx, rsi
  mov esi, ecx
  MACH rbx, ecx
  lea rcx, [rbx + mach_t.note]
  mov r8d, 128
  call w_copy
  call GetTickCount64
  add rax, NOTE_MS
  mov [rbx + mach_t.noted], rax
  mov ecx, esi
  call mach_dirty
FNEND

; ── in words ──────────────────────────────────────────────────────────────────────────────────
%macro COUNTED 2                                  ; COUNTED number, "hour": "1 hour", "2 hours"
  mov ecx, %1
  call s_num
  S_ADD %2
  cmp %1, 1
  je %%one
  S_ADD "s"
%%one:
  STEPS_END
%endmacro

; tell_since(rcx = mach_t) -> rax = how long it has been running
FN tell_since, 32, rbx, rsi, rdi
  mov rbx, rcx
  call GetTickCount64
  sub rax, [rbx + mach_t.since]
  xor edx, edx
  mov ecx, 60000
  div rcx
  mov ebx, eax                                    ; minutes
  S_NEW
  test ebx, ebx
  jnz .some
  S_ADD "Running for less than a minute"
  jmp .end
.some:
  S_ADD "Running for "
  mov eax, ebx
  xor edx, edx
  mov ecx, 60
  div ecx
  mov esi, eax                                    ; hours, minutes
  mov edi, edx
  cmp esi, 48
  jae .days
  test esi, esi
  jz .minutes
  COUNTED esi, " hour"
  test edi, edi
  jz .end
  S_ADD " and "
.minutes:
  COUNTED edi, " minute"
  jmp .end
.days:
  mov eax, esi
  xor edx, edx
  mov ecx, 24
  div ecx
  mov esi, eax
  mov edi, edx
  COUNTED esi, " day"
  test edi, edi
  jz .end
  S_ADD " and "
  COUNTED edi, " hour"
.end:
  S_END
FNEND

; tell_last(rcx = mach_t) -> rax = when it was last used
FN tell_last, 32 + 40, rbx, rsi, rdi
  lea rbx, [rcx + set_t.last]
  cmp word [rbx], 0
  je .never
  lea rcx, [rsp + 40]
  call GetLocalTime
  xor esi, esi                                    ; the date's three numbers: 4, 2 and 2 digits
  mov rcx, rbx
  mov edx, 4
  call .number
  mov esi, eax
  lea rcx, [rbx + 10]
  mov edx, 2
  call .number
  mov edi, eax
  lea rcx, [rbx + 16]
  mov edx, 2
  call .number
  mov ebx, eax                                    ; esi: year, edi: month, ebx: day
  lea ecx, [rdi - 1]
  cmp ecx, 11
  ja .never
  movzx eax, word [rsp + 40]
  cmp eax, esi
  jne .date
  movzx eax, word [rsp + 42]
  cmp eax, edi
  jne .date
  movzx eax, word [rsp + 46]
  sub eax, ebx
  jz .today
  dec eax
  jnz .date
  LEAW rax, "Off. Last used yesterday"
  OUT
.today:
  LEAW rax, "Off. Last used today"
  OUT
.never:
  LEAW rax, "Off. It hasn't been started yet"
  OUT
.date:
  S_NEW
  S_ADD "Off. Last used "
  S_NUM ebx
  S_ADD " "
  lea rcx, [months]
  mov rcx, [rcx + rdi * 8 - 8]
  call s_add
  movzx eax, word [rsp + 40]
  cmp eax, esi
  je .dated
  S_ADD " "
  S_NUM esi
.dated:
  S_END
  OUT
.number:                                          ; rcx = digits, edx = how many -> eax
  xor eax, eax
.digit:
  movzx r8d, word [rcx]
  sub r8d, '0'
  cmp r8d, 9
  ja .numbered
  imul eax, eax, 10
  add eax, r8d
  add rcx, 2
  dec edx
  jnz .digit
.numbered:
  ret
FNEND

; mach_size_text(ecx = a machine) -> rax = its desktop's size
FN mach_size_text, 32, rbx, rsi
  MACH rax, ecx
  mov rbx, [rax + set_t.w]                        ; (and .h)
  mov rcx, [rax + mach_t.page]
  test rcx, rcx
  jz .size
  mov rcx, [rcx + page_t.w]
  test ecx, ecx
  cmovnz rbx, rcx
.size:
  mov rsi, rbx
  shr rsi, 32
  S_NEW
  S_NUM ebx
  S_ADD " × "
  S_NUM esi
  S_END
FNEND

; mach_fps_text(ecx = a machine) -> rax = how many pictures a second its window shows
FN mach_fps_text, 32, rbx
  call mach_paged
  xor ebx, ebx
  test rax, rax
  jz .none
  mov ebx, [rax + page_t.fps]
.none:
  S_NEW
  S_NUM ebx
  S_ADD " fps"
  S_END
FNEND
STEPS_OVER                                        ; (steps.inc)
