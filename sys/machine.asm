;
; machine.asm - the machine a run is: its board, CPUs, clock and memory, chosen when it starts
;
; ════════════════════════════════════════════════════════════════════════════════════════════════
;  One executable holds every board (Decision (Ty, 2026-12-14)).  Four options say which machine a
;  run is; sys_select reads them before anything else is made (guest RAM is the first region of
;  sys/mem.asm's range):
;
;    --system NAME   required.  A board: IP7, IP13, IP15 (the Power Series' R3000 boards), IP17
;                    (the IRIS Crimson's R4000 board), IP19 (the Onyx's and the Challenge's R4400
;                    board) or IP25 (their R10000 board); or a model, which also says how many CPUs,
;                    but for the Onyx:
;                      4D/220, 4D/240, 4D/280   one, two, four IP7s: 2, 4, 8 CPUs
;                      4D/310                   one IP13 with one CPU
;                      4D/320, 4D/340, 4D/380   one, two, four IP13s: 2, 4, 8 CPUs
;                      4D/420, 4D/440, 4D/480   one, two, four IP15s: 2, 4, 8 CPUs
;                      Crimson                  the IP17
;                      Onyx                     the IP19 (--num-cpus says how many)
;                    (Ty, project memory "SGI CPU boards".)  The 4D/120's IP5 and the 4D/210's IP9
;                    aren't emulated; the names are known, to say so.
;    --num-cpus N    the IP7, IP13 and IP15: 1, 2, 4 or 8 (Decision (Ty, 2026-12-14): the counts
;                    sold, and one on any board for testing).  Default: the model's, or a board's
;                    two.  A model's count can't be changed (another count is another model).  The
;                    IP17: 1.  The IP19 and the IP25: 1 (the default, and for testing), or the counts
;                    sold, 2 to 24 in steps of 2: boards of two or four, up to six of them (Ty; SGI's
;                    Onyx rack: docs/ip19.md).
;    --cpu-mhz N     the board's clock: 25 (IP7), 33 (IP13: 33.333 MHz; a fraction is ignored),
;                    40 (IP15), 150 (the IP17's R4400SC, the default) or 100 (its R4000SC: another
;                    PRId and 8 KiB primaries), 100 (the IP19, the default), 150, 200 or 250, 195
;                    (the IP25); the board files' BOARD_CLOCKS (sys.inc clk_t) are the ones that
;                    aren't the default.
;    --mem N         memory in MiB (a suffix M, MB, MiB, or G, GB, GiB for GiB), default 128.
;                    The Power Series' memory boards (Ty): 32 SIMM slots, 8 to a bank, a bank all
;                    2 MiB SIMMs (16 MiB) or all 8 MiB SIMMs (64 MiB), 4 banks a board, 2 boards,
;                    256 MiB at most - so any multiple of 16 from 16 to 256 (one board of 64 MiB
;                    banks and one of 16 MiB banks make every one).  The IP17's memory is on the
;                    CPU board (Ty): 4 banks, 64 MiB banks only (Decision (Ty, 2026-12-14)), so
;                    64, 128, 192 or 256.  The default is what the Crimson and the Power Series'
;                    multiprocessors had when each was a program of its own.  An Onyx's memory is on
;                    MC3 boards, up to eight of 2 GiB (CONFIRMED: SGI's owner's guide, docs/ip19.md):
;                    64 to 512 MiB in steps of 64 (one board, banks of 64 MiB), then up to 16 GiB
;                    in steps of 256 (banks of 256 MiB, eight a board: sys/ip19.asm).
;  Each option takes its value after a space or an "=" (--system=IP15); parse_args (host) skips
;  them (sys_opt).
;
;  What a board's own modules have (sys.inc): sys_select copies the board's board_desc to g_board,
;  with --cpu-mhz applied, and sets g_family, g_ncpus, g_cpu_hz, g_ram_size and the ratios derived
;  from the clock.  The shared modules' calls into the board come here, to the thunks below: one
;  jmp through g_board.ops, which the branch predictor learns at once (the target never changes
;  in a run).  The board's own modules call each other directly.
;
;  This module also holds the state the board modules and the shared ones both use, as node.asm
;  and ip17.asm each held it when they were separate executables.
; ════════════════════════════════════════════════════════════════════════════════════════════════
;

%include "sys.inc"
%include "hostcpu.inc"
%include "mem.inc"
%include "cold.inc"                               ; (sys/: shorter instructions)
%include "logf.inc"                               ; (sys/: LOG)
%include "version.inc"                            ; (host/)

default rel
bits 64

global g_node, g_ram, g_ram_size, g_prom, g_prom_mask, g_trace, g_quit, g_watch
global g_dev_host, g_dev_now, g_fx_ctx, g_mt
global g_family, g_ncpus, g_cpu_hz, g_tick_mul, g_pit_tick_mul, g_io_lat, g_board
global sys_select, sys_opt, sys_banner
global node_bus_read, node_bus_write, node_bus_read_t, node_bus_write_t
global node_init, node_update_pins, node_tick, node_log_access, node_now, node_log_finish
global node_bus_error, mt_pins, l2_dma, l2_written, l2_flush, l2_holds

extern cpu_init                                   ; (sys/hostcpu.asm)
extern GetCommandLineA, ExitProcess                ; (log_*: sys.inc)
extern scsi_clock                                 ; (sys/wd33c93.asm: its delays in the run's cycles)
extern ip7_board_desc, ip13_board_desc, ip15_board_desc, ip17_board_desc, ip19_board_desc
extern ip25_board_desc
extern r4k_core                                   ; (r4k/r4k.asm: which CPU the core is)

DEFAULT_MEM_MB  equ 128
PS_MEM_MAX      equ 256                           ; the Power Series' MiB at most (Ty)
PS_MEM_STEP     equ 16                            ; its smallest bank
IP17_MEM_STEP   equ 64                            ; the IP17's only bank (Ty); the IP19's small
IP17_MEM_MAX    equ 256                           ; one
IP19_MEM_SMALL  equ 512                           ; the IP19: 64 MiB banks up to here (one MC3) ...
IP19_MEM_STEP   equ 256                           ; ... then 256 MiB banks ...
IP19_MEM_MAX    equ 16384                         ; ... eight a board, eight boards (SGI's guide)
TOKEN_MAX       equ 64                            ; an option's value: the bytes looked at

; a --system name
struc sysent_t
  .name:   resq 1       ; char *: as the banner shows it (matched in any case)
  .board:  resq 1       ; board_t * (a board's board_desc), 0: a board not emulated
  .cpus:   resq 1       ; the model's CPUs; 0: a board's name (--num-cpus, default the board's)
  .note:   resq 1       ; board 0: what it is (the message)
endstruc

%macro SYSENT 3-4 0
%%e: ADDRS
  ADDRS %1, %2
  NUMS %3
  ADDRS %4
  FITS %%e, sysent_t_size
%endmacro

section .data
align 8
g_trace:     dd TRACE_UNKNOWN
g_quit:      dd 0
g_watch:     dd 0xffffffff                       ; -w: log every bus write to this word

section .bss
alignb 64
g_node:      resq MAX_CPUS                        ; node_t *: the first g_ncpus are the CPUs'
g_fx_ctx:    resq 1                               ; the R3000 fast core's decoded pages once it runs
                                                  ; (host/b2r.asm -O; r3k.inc section 14): 0 before,
                                                  ; and always on the IP17
g_ram:       resq 1
g_prom:      resq 1
g_ram_size:  resq 1                               ; bytes (the Onyx's may pass 4 GiB; the other
                                                  ; boards' code reads the low half: theirs is
                                                  ; 256 MiB at most)
g_prom_mask: resd 1
g_mt:        resd 1                               ; -M: the CPUs run on threads of their own
g_dev_host:  resd 1                               ; the device clock (sys.inc): 1 = host time
             alignb 8
g_dev_now:   resq 1
; the machine (sys_select)
alignb 64
g_board:     resb board_t_size
g_tick_mul:  resq 1
g_pit_tick_mul: resq 1
g_io_lat:    resq 1
g_family:    resd 1
g_ncpus:     resd 1
g_cpu_hz:    resd 1
sys_mhz:     resd 1                               ; --cpu-mhz as the run has it
sys_name:    resq 1                               ; --system as given (the messages)
sys_ent:     resq 1                               ; its sysent_t
tok_buf:     resb TOKEN_MAX + 8                   ; a value, lower case (sys_value)
cmd_buf_ptr: array 4096 + 16                      ; the command line split (sys_select)

section .rdata
align 8
systems: ADDRS
  SYSENT n_ip7,     ip7_board_desc,  0
  SYSENT n_ip13,    ip13_board_desc, 0
  SYSENT n_ip15,    ip15_board_desc, 0
  SYSENT n_ip17,    ip17_board_desc, 0
  SYSENT n_ip19,    ip19_board_desc, 0
  SYSENT n_ip25,    ip25_board_desc, 0
  SYSENT n_4d220,   ip7_board_desc,  2
  SYSENT n_4d240,   ip7_board_desc,  4
  SYSENT n_4d280,   ip7_board_desc,  8
  SYSENT n_4d310,   ip13_board_desc, 1
  SYSENT n_4d320,   ip13_board_desc, 2
  SYSENT n_4d340,   ip13_board_desc, 4
  SYSENT n_4d380,   ip13_board_desc, 8
  SYSENT n_4d420,   ip15_board_desc, 2
  SYSENT n_4d440,   ip15_board_desc, 4
  SYSENT n_4d480,   ip15_board_desc, 8
  SYSENT n_crimson, ip17_board_desc, 1
  SYSENT n_onyx,    ip19_board_desc, 0
  SYSENT n_4d120,   0, 0, s_ip5
  SYSENT n_4d210,   0, 0, s_ip9
  SYSENT n_ip5,     0, 0, s_ip5
  SYSENT n_ip9,     0, 0, s_ip9
  ADDRS 0
n_ip7:       db "IP7", 0
n_ip13:      db "IP13", 0
n_ip15:      db "IP15", 0
n_ip17:      db "IP17", 0
n_ip19:      db "IP19", 0
n_ip25:      db "IP25", 0
n_4d220:     db "4D/220", 0
n_4d240:     db "4D/240", 0
n_4d280:     db "4D/280", 0
n_4d310:     db "4D/310", 0
n_4d320:     db "4D/320", 0
n_4d340:     db "4D/340", 0
n_4d380:     db "4D/380", 0
n_4d420:     db "4D/420", 0
n_4d440:     db "4D/440", 0
n_4d480:     db "4D/480", 0
n_crimson:   db "Crimson", 0
n_onyx:      db "Onyx", 0
n_4d120:     db "4D/120", 0
n_4d210:     db "4D/210", 0
n_ip5:       db "IP5", 0
n_ip9:       db "IP9", 0
; the five options (sys_opt's order: o_system is 0)
o_system:    db "system", 0
o_cpus:      db "num-cpus", 0
o_mhz:       db "cpu-mhz", 0
o_mem:       db "mem", 0
o_host:      db "host-cpu", 0
v_host:      db "v3", 0
s_host:      db "b2r: --host-cpu: v3 (this computer's CPU taken for one without AVX-512) is all it takes", 0
s_list:      db " (IP7, IP13, IP15, IP17, IP19, IP25; 4D/220, 4D/240, 4D/280, 4D/310, 4D/320, 4D/340, "
             db "4D/380, 4D/420, 4D/440, 4D/480, Crimson, Onyx)", 0
s_ip5:       db ": the IP5 board (two R2000s, 16.7 MHz) isn't emulated", 0
s_ip9:       db ": the IP9 board (one R3000, 25 MHz) isn't emulated", 0
s_cpus_ps:   db "b2r: --num-cpus: the IP7, IP13 and IP15 run 1, 2, 4 or 8", 0
s_cpus_17:   db "b2r: --num-cpus: the IP17 has 1 CPU", 0
s_cpus_19:   db "b2r: --num-cpus: the IP19 and the IP25 run 1, or 2 to 24 in steps of 2 (up to six "
             db "boards)", 0
s_cpus_m3:   db " (--system IP7, IP13 or IP15 takes a count)", 0
s_mhz3:      db " or ", 0
s_mhz3b:     db ", ", 0
s_mhz4:      db " MHz", 0
s_mem_ps:    db "b2r: --mem: the Power Series takes 16 to 256 MiB in steps of 16 (banks of 16 or "
             db "64 MiB, two memory boards)", 0
s_mem_17:    db "b2r: --mem: the IP17 takes 64, 128, 192 or 256 MiB (four banks of 64 MiB)", 0
s_mem_19:    db "b2r: --mem: an Onyx takes 64 to 512 MiB in steps of 64, then up to 16 GiB in "
             db "steps of 256 (MC3 boards: banks of 64 or 256 MiB)", 0

section .text

; ════════════════════════════════════════════════════════════════════════════════════════════════
;  The thunks: the shared modules' way into the board (sys.inc bops_t).  A jmp, so every register
;  a board function keeps (node_update_pins keeps r9-r11) is kept.
; ════════════════════════════════════════════════════════════════════════════════════════════════
%macro THUNK 2
%1:
  jmp [rel g_board + board_t.ops + bops_t.%2]
%endmacro
align 16
THUNK node_bus_read, bus_read
THUNK node_bus_write, bus_write
THUNK node_bus_read_t, bus_read_t
THUNK node_bus_write_t, bus_write_t
THUNK node_init, init
THUNK node_update_pins, update_pins
THUNK node_tick, tick
THUNK node_log_access, log_access
THUNK node_now, now
THUNK node_log_finish, log_finish
THUNK node_bus_error, bus_error
THUNK mt_pins, mt_pins
THUNK l2_dma, l2_dma
THUNK l2_written, l2_written
THUNK l2_flush, l2_flush
THUNK l2_holds, l2_holds

; ════════════════════════════════════════════════════════════════════════════════════════════════
;  The options
; ════════════════════════════════════════════════════════════════════════════════════════════════

; u32 sys_opt(char *rcx): is the token one of the five options?  eax = 0 no; 1 yes, its value is
; the next token; 2 yes, its value is in it, after the "=" (rdx = the value).  r8d = which (0
; --system, 1 --num-cpus, 2 --cpu-mhz, 3 --mem, 4 --host-cpu).  Clobbers r9-r11.
sys_opt:
  xor eax, eax
  cmp byte [rcx], '-'
  jne .ret
  cmp byte [rcx + 1], '-'
  jne .ret
  push rsi
  push rdi
  lea rsi, [rcx + 2]
  xor r8d, r8d
  lea r9, [o_system]
  call .match
  jnz .found
  inc r8d
  lea r9, [o_cpus]
  call .match
  jnz .found
  inc r8d
  lea r9, [o_mhz]
  call .match
  jnz .found
  inc r8d
  lea r9, [o_mem]
  call .match
  jnz .found
  inc r8d
  lea r9, [o_host]
  call .match
  jnz .found
  xor eax, eax
.found:                                           ; (eax 1 or 2)
  pop rdi
  pop rsi
.ret:
  ret
; ZF clear (eax 1 or 2, rdx the value for 2) if the name at rsi is r9's, alone or with "=..."
.match:
  mov rdi, rsi
.m1:
  movzx r10d, byte [r9]
  test r10d, r10d
  jz .m_end
  cmp [rdi], r10b
  jne .m_no
  inc rdi
  inc r9
  jmp .m1
.m_end:
  mov eax, 1
  cmp byte [rdi], 0
  je .m_yes
  cmp byte [rdi], '='
  jne .m_no
  lea rdx, [rdi + 1]
  mov eax, 2
.m_yes:
  test eax, eax                                   ; (ZF clear)
  ret
.m_no:
  xor eax, eax                                    ; (ZF set)
  ret

; sys_select(): the five options from the command line, checked; the machine set up from them
; (g_board and the rest, g_ram_size).  A wrong one ends the process (exit code 2) with a message.
; Called first of all (host/b2r.asm main).
sys_select:
  push rbx
  push rsi
  push rdi
  push r12
  push r13
  push r14
  push r15
  sub rsp, 48
  ; the command line, split at spaces and tabs, quotes dropped (as parse_args splits it)
  call GetCommandLineA
  mov rsi, rax
  mov rdi, [cmd_buf_ptr]
  xor ecx, ecx                                    ; in quotes?
.copy:
  mov al, [rsi]
  inc rsi
  test al, al
  jz .copied
  cmp al, '"'
  jne .nq
  xor ecx, 1
  jmp .copy
.nq:
  test ecx, ecx
  jnz .store
  cmp al, ' '
  je .sep
  cmp al, 9
  jne .store
.sep:
  xor eax, eax
.store:
  mov [rdi], al
  inc rdi
  mov rax, [cmd_buf_ptr]
  lea rax, [rax + 4096]
  cmp rdi, rax
  jb .copy
.copied:
  mov byte [rdi], 0
  mov byte [rdi + 1], 0
  mov r15, rdi                                    ; the end
  ; the options' values: r12 --system, r13 --num-cpus, r14 --cpu-mhz, [rsp + 40] --mem (0: not
  ; given); the program's name is the first token, never an option
  xor r12d, r12d
  xor r13d, r13d
  xor r14d, r14d
  and qword [rsp + 40], 0
  mov rbx, [cmd_buf_ptr]
.tok:
  cmp rbx, r15
  jae .scanned
  cmp byte [rbx], 0
  jne .word
  inc rbx
  jmp .tok
.word:
  mov rcx, rbx
  call sys_opt
  mov rsi, rbx                                    ; past this token
.skip:
  cmp byte [rsi], 0
  je .skipped
  inc rsi
  jmp .skip
.skipped:
  test eax, eax
  jz .next
  cmp eax, 2
  je .have                                        ; rdx = the value
  lea rdx, [rsi + 1]                              ; the next token (a value never starts with a
.nexttok:                                         ; separator: they are NULs here)
  cmp rdx, r15
  jae .scanned                                    ; no value: as not given
  cmp byte [rdx], 0
  jne .nextgot
  inc rdx
  jmp .nexttok
.nextgot:
  mov rsi, rdx                                    ; and skip it
.skip2:
  cmp byte [rsi], 0
  je .have
  inc rsi
  jmp .skip2
.have:
  cmp r8d, 1
  jb .v_sys
  je .v_cpus
  cmp r8d, 3
  jb .v_mhz
  ja .v_host
  mov [rsp + 40], rdx
  jmp .next
.v_host:                                          ; (sys/hostcpu.asm; main has called cpu_start)
  mov rcx, rdx
  lea rdx, [v_host]
  call str_same
  lea rcx, [s_host]
  jne .fail
  mov ecx, CPU_V3
  call cpu_init
  jmp .next
.v_sys:
  mov r12, rdx
  jmp .next
.v_cpus:
  mov r13, rdx
  jmp .next
.v_mhz:
  mov r14, rdx
.next:
  mov rbx, rsi
  jmp .tok
.scanned:
  ; --system
  test r12, r12
  jz .need
  mov [sys_name], r12
  mov rcx, r12
  call sys_value                                  ; lower case, in tok_buf
  lea rbx, [systems]
.find:
  mov rcx, [rbx + sysent_t.name]
  test rcx, rcx
  jz .unknown
  lea rdx, [tok_buf]
  call str_same
  je .found
  add rbx, sysent_t_size
  jmp .find
.found:
  mov [sys_ent], rbx
  mov rsi, [rbx + sysent_t.board]
  test rsi, rsi
  jz .not_emulated
  lea rdi, [g_board]                              ; the board's constants: a copy, which
  mov ecx, board_t_size / 8                       ; --cpu-mhz may change
.cp:
  mov rax, [rsi]
  mov [rdi], rax
  add rsi, 8
  add rdi, 8
  dec ecx
  jnz .cp
  shl qword [g_board + board_t.io_lat], 32
  shl qword [g_board + board_t.prom_lat], 32
  mov eax, [g_board + board_t.family]
  mov [g_family], eax
  mov ecx, [g_board + board_t.core]               ; its CPUs' core (the R3000 boards': r3k_fx_ctx,
  cmp eax, FAMILY_PS                              ; when it is wanted)
  je .no_core
  call r4k_core
.no_core:
  ; --num-cpus
  mov esi, [rbx + sysent_t.cpus]                  ; a model's (0: a board's name)
  test esi, esi
  jnz .model_cpus
  mov esi, [g_board + board_t.cpus]               ; the board's default
  test r13, r13
  jz .cpus_ok
  call .cpus_num
  mov esi, eax
  jmp .cpus_check
.model_cpus:
  test r13, r13
  jz .cpus_check
  call .cpus_num
  cmp eax, esi
  jne .model_wrong
.cpus_check:
  cmp dword [g_family], FAMILY_IP19
  jae .cpus_19
  lea rcx, [s_cpus_ps]
  cmp dword [g_family], FAMILY_IP17
  je .cpus_17
  cmp esi, 1                                      ; 1, 2, 4 or 8
  je .cpus_ok
  cmp esi, 2
  je .cpus_ok
  cmp esi, 4
  je .cpus_ok
  cmp esi, 8
  je .cpus_ok
  jmp .fail
.cpus_19:                                         ; 1, or 2 to 24 in steps of 2
  cmp esi, 1
  je .cpus_ok
  lea rcx, [s_cpus_19]
  test esi, 1
  jnz .fail
  lea eax, [rsi - 1]                              ; (0: no)
  cmp eax, MAX_CPUS
  jae .fail
  jmp .cpus_ok
.cpus_17:
  cmp esi, 1
  je .cpus_ok
.cpus_17_fail:
  lea rcx, [s_cpus_17]
  jmp .fail
.cpus_ok:
  mov [g_ncpus], esi
  ; --cpu-mhz: the board's clock, or one of its others
  mov eax, [g_board + board_t.mhz]
  test r14, r14
  jz .mhz_ok
  mov rcx, r14
  lea rdx, [o_mhz]
  call sys_num                                    ; (a fraction is skipped: sys_num stops there)
  cmp eax, [g_board + board_t.mhz]
  je .mhz_ok
  mov rdx, [g_board + board_t.clocks]
  test rdx, rdx
  jz .mhz_wrong
.clk:
  cmp dword [rdx + clk_t.mhz], 0
  je .mhz_wrong
  cmp eax, [rdx + clk_t.mhz]
  je .clk_found
  add rdx, clk_t_size
  jmp .clk
.clk_found:
  mov ecx, [rdx + clk_t.cpu_hz]
  mov [g_board + board_t.cpu_hz], ecx
  mov ecx, [rdx + clk_t.prid]
  mov [g_board + board_t.prid], ecx
  mov ecx, [rdx + clk_t.pcache_log]
  mov [g_board + board_t.pcache_log], ecx
.mhz_ok:
  mov [sys_mhz], eax
  mov ecx, [g_board + board_t.cpu_hz]
  mov [g_cpu_hz], ecx
  mov rax, DEV_XTAL_HZ << 32                      ; the devices' ratios to the core's cycle
  xor edx, edx
  div rcx
  mov [g_tick_mul], rax
  mov eax, [g_board + board_t.pit_hz]
  shl rax, 32
  xor edx, edx
  div rcx
  mov [g_pit_tick_mul], rax
  mov rax, [g_board + board_t.io_lat]
  mov [g_io_lat], rax
  call scsi_clock
  ; --mem
  mov eax, DEFAULT_MEM_MB
  mov rcx, [rsp + 40]
  test rcx, rcx
  jz .mem_check
  lea rdx, [o_mem]
  call sys_mem
.mem_check:
  lea rcx, [s_mem_19]
  cmp dword [g_family], FAMILY_IP19
  jae .mem_19
  lea rcx, [s_mem_17]
  cmp dword [g_family], FAMILY_IP17
  je .mem_4k
  lea rcx, [s_mem_ps]
  test eax, PS_MEM_STEP - 1
  jnz .fail
  test eax, eax
  jz .fail
  cmp eax, PS_MEM_MAX
  ja .fail
  jmp .mem_ok
.mem_19:
  test eax, eax
  jz .fail
  cmp eax, IP19_MEM_SMALL
  ja .mem_19big
  test eax, IP17_MEM_STEP - 1
  jnz .fail
  jmp .mem_ok
.mem_19big:
  test eax, IP19_MEM_STEP - 1
  jnz .fail
  cmp eax, IP19_MEM_MAX
  ja .fail
  jmp .mem_ok
.mem_4k:
  test eax, IP17_MEM_STEP - 1
  jnz .fail
  test eax, eax
  jz .fail
  cmp eax, IP17_MEM_MAX
  ja .fail
.mem_ok:
  mov eax, eax
  shl rax, 20
  mov [g_ram_size], rax
  BACK 48, rbx, rsi, rdi, r12, r13, r14, r15

.need:
  LOG "b2r ", B2R_VERSION, ": --system is required: the machine"
  lea rcx, [s_list]
  jmp .fail
.unknown:
  LOG "b2r: no such --system: ", STR qword [sys_name]
  lea rcx, [s_list]
  jmp .fail
.not_emulated:                                    ; "b2r: --system NAME: the IPn board ..."
  mov rcx, [sys_name]
  call sys_say_name
  mov rcx, [rbx + sysent_t.note]
  jmp .fail
.model_wrong:                                     ; "a 4D/480 has 8 CPUs (...)"
  cmp dword [g_family], FAMILY_IP17
  je .cpus_17_fail
  LOG "b2r: --num-cpus: a ", STR qword [sys_name], " has ", DEC esi, " CPU"
  cmp esi, 1
  je .mw1
  LOG "s"
.mw1:
  lea rcx, [s_cpus_m3]
  jmp .fail
.mhz_wrong:                                       ; "the IP19 runs at 100, 150, 200 or 250 MHz"
  LOG "b2r: --cpu-mhz: the ", STR qword [g_board + board_t.name], " runs at ", \
      DEC dword [g_board + board_t.mhz]
  mov rbx, [g_board + board_t.clocks]
  test rbx, rbx
  jz .mw2
.mw_clk:
  cmp dword [rbx + clk_t.mhz], 0
  je .mw2
  lea rcx, [s_mhz3]
  lea rax, [s_mhz3b]
  cmp dword [rbx + clk_t_size + clk_t.mhz], 0
  cmovne rcx, rax
  LOG STR rcx, DEC dword [rbx + clk_t.mhz]        ; (" or " before the last one, else ", ")
  add rbx, clk_t_size
  jmp .mw_clk
.mw2:
  lea rcx, [s_mhz4]
  ; (falls into .fail)
.fail:                                            ; rcx: the message's (last) part
  call log_str
  call log_nl
  call log_flush
  mov ecx, 2
  call ExitProcess
; eax = .cpus_num(): --num-cpus' value (r13), digits alone.  (A call from the body: aligned.)
.cpus_num:
  sub rsp, 40
  mov rcx, r13
  lea rdx, [o_cpus]
  call sys_num
  cmp byte [r9], 0
  je .cn_ok
  mov rcx, r13
  lea rdx, [o_cpus]
  call sys_badnum
.cn_ok:
  add rsp, 40
  ret

; sys_say_name(rcx = the name as given): "b2r: --system NAME"
sys_say_name:
  push rbx
  sub rsp, 32
  mov rbx, rcx
  LOG "b2r: --system ", STR rbx
  BACK 32, rbx
section .rdata
section .text

; sys_value(rcx = a value): up to TOKEN_MAX bytes of it, lower case, in tok_buf (NUL ended)
sys_value:
  lea rdx, [tok_buf]
  xor r8d, r8d
.c:
  movzx eax, byte [rcx + r8]
  test eax, eax
  jz .end
  lea r9d, [rax - 'A']
  cmp r9d, 'Z' - 'A'
  ja .put
  add eax, 'a' - 'A'
.put:
  mov [rdx + r8], al
  inc r8d
  cmp r8d, TOKEN_MAX
  jb .c
.end:
  mov byte [rdx + r8], 0
  ret

; str_same(rcx = a table's name, rdx = lower case): ZF set if they are the same but for the
; table's case.  Clobbers eax, r8, r9.
str_same:
  xor r8d, r8d
.c:
  movzx eax, byte [rcx + r8]
  lea r9d, [rax - 'A']
  cmp r9d, 'Z' - 'A'
  ja .lower
  add eax, 'a' - 'A'
.lower:
  movzx r9d, byte [rdx + r8]
  cmp eax, r9d
  jne .ret
  inc r8d
  test eax, eax
  jnz .c
.ret:
  ret

; u32 sys_num(char *rcx = a value, char *rdx = the option's name): its decimal digits, up to the
; first other character ("33.333" is 33).  None, or too many: the run ends ("not a number").
sys_num:
  xor eax, eax
  xor r8d, r8d                                    ; digits
.d:
  movzx r9d, byte [rcx + r8]
  sub r9d, '0'
  cmp r9d, 9
  ja .end
  imul eax, eax, 10
  add eax, r9d
  inc r8d
  cmp r8d, 6
  jbe .d
  jmp .bad
.end:
  test r8d, r8d
  jz sys_badnum
  mov r9, rcx                                     ; (the rest: a fraction, or a suffix the
  add r9, r8                                      ; caller looks at: r9 = there)
  ret
.bad:
  jmp sys_badnum

; sys_badnum(rcx = the value, rdx = the option's name): "b2r: not a number: --mem 12x", and the
; run ends
sys_badnum:
  sub rsp, 56
  mov [rsp + 32], rcx
  mov [rsp + 40], rdx
  LOG "b2r: not a number: --", STR qword [rsp + 40], " ", STR qword [rsp + 32], NL, FLUSH
  mov ecx, 2
  call ExitProcess

; u32 sys_mem(char *rcx = --mem's value, char *rdx = "mem"): MiB.  A number, then nothing, M, MB
; or MiB (MiB), or G, GB or GiB (GiB), in either case; anything else is "not a number".
sys_mem:
  push rbx
  push rsi
  sub rsp, 40
  mov rbx, rcx
  mov rsi, rdx
  call sys_num                                    ; r9 = past the digits
  movzx ecx, byte [r9]
  or ecx, 0x20                                    ; (lower case; NUL becomes ' ')
  cmp ecx, ' '
  je .ok
  cmp ecx, 'm'
  je .unit
  cmp ecx, 'g'
  jne .bad
  shl eax, 10
.unit:
  movzx ecx, byte [r9 + 1]
  test ecx, ecx
  jz .ok
  or ecx, 0x20
  cmp ecx, 'b'
  je .b
  cmp ecx, 'i'
  jne .bad
  movzx ecx, byte [r9 + 2]
  or ecx, 0x20
  cmp ecx, 'b'
  jne .bad
  cmp byte [r9 + 3], 0
  jne .bad
  jmp .ok
.b:
  cmp byte [r9 + 2], 0
  jne .bad
.ok:
  BACK 40, rbx, rsi
.bad:
  mov rcx, rbx
  mov rdx, rsi
  call sys_badnum                                 ; (a call: the stack as sys_badnum expects)

; sys_banner(): "b2r 0.1.0: 4D/480 (IP15), 8 CPUs at 40 MHz, 256 MiB RAM"; for a board's name
; "b2r 0.1.0: IP15, 2 CPUs at 40 MHz, 128 MiB RAM"
sys_banner:
  push rbx
  sub rsp, 32
  mov rbx, [sys_ent]
  LOG "b2r ", B2R_VERSION, ": ", STR qword [rbx + sysent_t.name]
  cmp dword [rbx + sysent_t.cpus], 0
  je .board
  LOG " (", STR qword [g_board + board_t.name], ")"
.board:
  LOG ", ", DEC dword [g_ncpus], " CPU"
  cmp dword [g_ncpus], 1
  je .one
  LOG "s"
.one:
  mov rcx, [g_ram_size]
  shr rcx, 20
  LOG " at ", DEC dword [sys_mhz], " MHz, ", DEC rcx, " MiB RAM", NL
  BACK 32, rbx
