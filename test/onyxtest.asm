;
; onyxtest.asm - the Onyx's boards without the emulator, as a DLL: the CPU board and the Ebus
; (sys/ip19.asm), the IO4 with its EPC, SCSI and Ethernet (sys/io4.asm, s1scsi.asm, epcnet.asm), the
; Audio/Serial Option (sys/aso.asm, asoser.asm), the graphics adapter (sys/fcg.asm), the system
; controller (sys/sysctlr.asm), the clock (sys/ds1216.asm) and what is put right in IRIX 6.5's graphics
; driver (sys/irixfix.asm), for test/onyxtest.py, which plays the CPUs, the disks, the wire, what
; hears the sound, what the serial ports lead to and the graphics pipe (build.ps1 -Test)
;
;  g_calls is for the test to fill in (theirs.inc): its functions for the R4000 core's, the SCSI
;  targets', the link's and the wire's, the pipe's and the MPG's.  g_places says where the fields are
;  that it reads and writes.  The data the modules take from others is here, for the test to set.
;
%include "sys.inc"
%include "r4k.inc"
%include "pipe.inc"

default rel
bits 64

%include "theirs.inc"

THEIRS r4k_written, r4k_count_src, r4k_run, r4k_attach, r4k_stop
THEIRS sdev_type, sdev_exec, sdev_out_done, sdev_reset
THEIRS link_tx, link_tick, link_alien, link_rx_peek, link_rx_pop, link_rx_drop
THEIRS net_filter, net_tx, net_tx_room, net_tx_kick, net_rx_peek, net_rx_pop
THEIRS pipe_fifo, pipe_take, pipe_give, pipe_publish, pipe_reset, pipe_sync, pipe_lock, pipe_unlock, irixcur_reset
THEIRS mpg_regs_reset, mpg_odma_reset, mpg_count, mpg_gef_clear, mpg_service, mpg_vc_read, mpg_vc_write
THEIRS mpg_jt_tms, mpg_jt_data, mpg_ee_write, pk_insert_n
THEIRS snd_format, snd_words, snd_running
THEIRS ser_read, ser_room, ser_put, ser_kick, ser_set, ser_lines, ser_state
THEIRS kbd_tx, con_putc, dev_update, dev_now, cpu_hold, mt_place, mt_place_cores, mt_place_for, mt_give
THEIRS prof_threads, load_at
THEIRS_END

; what the modules take from others: names alone, on zeros
%macro NEEDS 2-*
  %rep %0 - 1
    %rotate 1
    global %1
%1:
  %endrep
%endmacro
%macro ROOM 2                                     ; name, bytes
  global %1
%1: times %2 db 0
%endmacro

; the pipe's state that fcg.asm shares with mpg.asm
global mpg_regs, mpg_eeprom_ptr, pk_so, pk_dir, pk_end, pk_ds
PIPE_STATE mpg
mpg_regs:    resb 0x1000
mpg_eeprom_ptr: array 0x40000
pk_so:       resd 1
pk_dir:      resd 1
pk_end:      resd 1
pk_ds:       resd 1
PIPE_STATE_END
; ... and gfx/pipes.asm's: which pipe it is (fcg.asm: its IO4's map RAM, io4_map)
global g_pipe_no
PIPE_STATE pipes
g_pipe_no:   resd 1
PIPE_STATE_END

; the arrays these two parts of the state have (gfx/pipe.inc's records), which the test makes
global g_arrays, g_arrays_end
section .parray$a rdata align=4
g_arrays:
section .parray$z rdata align=4
g_arrays_end:

section .data
align 64
ROOM g_node, 8 * MAX_CPUS
ROOM g_ram, 8
ROOM g_prom, 8
ROOM g_r4k_ctx, 8
ROOM g_dev_now, 8
ROOM g_mpg_trace, 8
ROOM g_pipes, 8 * PIPES_MAX
ROOM g_sx, 32
ROOM g_board, board_t_size
ROOM g_tick_mul, 8
ROOM g_pit_tick_mul, 8
ROOM g_io_lat, 8
ROOM lance_idprom, 32
ROOM g_npipes, 4
ROOM g_ncpus, 4
ROOM g_ram_size, 8
ROOM g_prom_mask, 4
ROOM g_cpu_hz, 4
ROOM g_dev_host, 4
ROOM g_fcg, 4
ROOM g_pipe_nge, 4
ROOM g_trace, 4
ROOM g_quit, 4
ROOM g_watch, 4
ROOM g_idle_active, 4
ROOM g_idle_off, 4
ROOM g_skip_hold, 4
ROOM g_family, 4
ROOM g_net_on, 4
ROOM g_net_taken, 4
ROOM g_net_unwanted, 4
ROOM g_net_off, 4
ROOM g_mt, 4
ROOM g_kfix_off, 4
ROOM g_bdl, 8
ROOM mt_kick, 8
ROOM mt_works, 4                                  ; mt_work's calls
ROOM g_snd_trim, 4
ROOM g_gain, 8                                    ; what snd_gain was last told: left, right
ROOM place_moves, 4
ROOM g_fl_wait, 4                                 ; the GE8's flash (sys.inc CPU_HOLD): nobody waits for it here
ROOM r3k_be_mask, 64

global g_places
align 4
g_places:    dd r4k_t_size, r4k_t.now, r4k_t.cp0, r4k_t.count_base
             dd node_t_size, node_t.cpu, node_t.pins
             dd pipe_t_size, pipe_t.mpg, pipe_t.irixcur, PIPE_OFS(mpg_eeprom_ptr)
             dd PIPE_OFS(pk_so), PIPE_OFS(pk_dir), PIPE_OFS(pk_end), PIPE_OFS(pk_ds)
             dd r4k_t.pc, r4k_t.regs, r4k_t.fpr, r4k_t.mode, r4k_t.int_req, r4k_t.stat_exc
             dd r4k_t.wrote, r4k_t.trace_left, r4k_t.trace_fn, r4k_t.timer_at, r4k_ctx_t.cpu
             dd r4k_t.xmode, r4k_t.int_pins, r4k_t.timer_on, r4k_t.count_src
             dd r4k_t.count_seen, r4k_ctx_t.ndecode, r4k_t.stat_exc
             dd PIPE_OFS(g_pipe_no), PIPES_MAX, node_t.tid, node_t.pins_dirty, r4k_t.post_n

section .text

; host/sound.asm's: its arguments are floats, which THEIRS don't hand on
global snd_gain
snd_gain:
  movss [g_gain], xmm0
  movss [g_gain + 4], xmm1
  TRASH
  ret

; sys/irixr10k.asm's: where a load from r8 goes, of the CPU whose r4k_t is in rbp: the test's load_at says it: the host's
; address, or 1 or 2: nowhere (CF set).  Changes what that one may: all of the volatile registers but r8
global irix65_r10k_refill.kload
irix65_r10k_refill.kload:
  push r8
  push rbp
  mov rcx, rbp
  mov rdx, r8
  mov rbp, rsp
  and rsp, -16
  call load_at
  mov rsp, rbp
  pop rbp
  pop r8
  cmp rax, 3
  ret

; sys/mt.asm's: a device has work for the system thread.  Counted
global mt_work
mt_work:
  inc dword [mt_works]
  ret

; An interrupt and the CPU's own EV_CEL at the same time (sys/ip19.asm ip19_int, mt19_bus_write), each
; on a thread of the host's, for t_posts:
; u64 posts_cpu(node_t *rcx, u64 rounds rdx, u64 *place r8): the CPU's thread.  A round: it says which
;   (place[0]), lets no level through, then every one again, each after a while, and waits for its
;   interrupt as the CPU's thread does between its quanta (mt_pins), takes it, and has no pin left.
;   0, or the round whose interrupt didn't come, or stayed.
; void posts_int(u32 vector ecx, u64 rounds rdx, u64 *place r8): one interrupt a round, a while after
;   the word; until the other says that it is done (place[1]).
extern mt19_bus_read, mt19_bus_write, ip19_mt_pins, ip19_int
global posts_cpu, posts_int
%macro A_WHILE 0                                  ; (0-255 times round, by the time-stamp counter)
  rdtsc
  and eax, 255
%%round:
  dec eax
  jns %%round
%endmacro
%macro TO_CC 2                                    ; a register's offset, the value's low word: a sd
  mov rcx, rbx
  mov edx, 0x18000000 + %1
  xor r8d, r8d
  mov r9d, 15
  call mt19_bus_write
  mov rcx, rbx
  mov edx, 0x18000004 + %1
  mov r8d, %2
  mov r9d, 15
  call mt19_bus_write
%endmacro
posts_cpu:
  push rbx
  push rsi
  push rdi
  push r12
  push r13
  sub rsp, 48
  mov rbx, rcx
  mov r12, rdx
  mov rdi, r8
  mov eax, [gs:0x48]
  mov [rbx + node_t.tid], eax
  xor esi, esi
.round:
  inc rsi
  mov [rdi], rsi
  A_WHILE
  TO_CC 0x828, 127
  A_WHILE
  TO_CC 0x828, 0
  rdtsc
  shl rdx, 32
  or rax, rdx
  mov r13, rax
.wait:
  mov rcx, rbx
  call ip19_mt_pins
  test dword [rbx + node_t.pins], 1
  jnz .came
  pause
  rdtsc
  shl rdx, 32
  or rax, rdx
  sub rax, r13
  shr rax, 31                                     ; (half a second)
  jz .wait
  jmp .bad
.came:
  mov rcx, rbx
  mov edx, 0x18000824
  mov r8d, 1
  lea r9, [rsp + 40]
  call mt19_bus_read
  TO_CC 0x830, [rsp + 40]
  test dword [rbx + node_t.pins], 1
  jnz .bad
  cmp rsi, r12
  jb .round
  xor esi, esi
.bad:
  mov rax, rsi
  mov qword [rdi + 8], 1
  add rsp, 48
  pop r13
  pop r12
  pop rdi
  pop rsi
  pop rbx
  ret
posts_int:
  push rbx
  push rsi
  push rdi
  push r12
  sub rsp, 40
  mov esi, ecx
  mov r12, rdx
  mov rdi, r8
  xor ebx, ebx
.next:
  inc rbx
.wait:
  cmp qword [rdi + 8], 0
  jne .out
  cmp [rdi], rbx
  jae .now
  pause
  jmp .wait
.now:
  A_WHILE
  mov ecx, esi
  call ip19_int
  cmp rbx, r12
  jb .next
.out:
  add rsp, 40
  pop r12
  pop rdi
  pop rsi
  pop rbx
  ret

; void r4k_set_pins(ctx, pins): (node_t.pins has them; r9-r11 as the module wants them)
NEEDS code, r4k_set_pins, mpg_trace
NEEDS code, log_str, log_hex64, log_hex32, log_hex16, log_hex8, log_dec, log_char, log_nl, log_at
NEEDS code, log_flush
; (-M's threads, sys/ip19.asm "Threads": never in the test, which calls their bus callbacks itself)
NEEDS code, r4k_threads, r4k_sync, r4k_flush, AcquireSRWLockExclusive, ReleaseSRWLockExclusive
NEEDS code, TryAcquireSRWLockExclusive, mpg_pending
NEEDS code, CreateThread, ResumeThread, CreateEventA, SetEvent, WaitForSingleObject
NEEDS code, WaitForMultipleObjects, CloseHandle, SwitchToThread, GetTickCount64
NEEDS code, GetCurrentThread, SetThreadPriority
  ret

; void GetSystemTime(SYSTEMTIME *rcx): Windows' clock, as the test wants it
global GetSystemTime, __imp_GetSystemTime, g_systime
GetSystemTime:
  movups xmm0, [g_systime]
  movups [rcx], xmm0
  ret
section .data
align 8
__imp_GetSystemTime: dq GetSystemTime
g_systime:   times 16 db 0
