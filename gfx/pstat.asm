;
; pstat.asm - performance counters, stage times and a timeline of the pipe
; (docs/tuning.md "What to measure")
;
; ════════════════════════════════════════════════════════════════════════════════════════════════
;  Where a frame's time goes, kept always and printed with -P and at exit (pstat_report), and with
;  -L FILE a timeline of the pipe's progress, written at exit (pstat_finish).  Nothing here changes
;  what the emulator does: the code it measures only adds to counters.
;
;  The counters are one block of qwords, g_ps, but for the pipe's side, whose counters each pipe has
;  in its own block, g_pps (the same layout: a field is in one of the two).  sys/pstat.inc names
;  them and says who writes each group.  Each group has one writer at a time, so plain adds do; a
;  report on another thread reads them as they are (aligned qwords are never torn; at worst a value
;  is one store behind).
;
;  Times are TSC ticks (rdtsc).  This host's TSC runs at one rate on every core whatever the clocks
;  do (an invariant TSC; GUESS that every host the emulator meets has one, as x86-64 CPUs of the
;  last decade do).  pstat_init reads it with QueryPerformanceCounter, and each report converts
;  with the rate measured between the two.  rdtsc costs a few dozen cycles (INFERRED), so the
;  timers sit where a frame passes thousands of times, not millions: the pipe thread's batches (up
;  to a thousand stores), vk_draw, vk_present, the run loop's rounds.  What a frame passes
;  millions of times is sampled: a GE's run (a packet, about half a microsecond) times one in
;  PS_SAMPLE (17), a bus or an MPG access one in PS_CALLS (257), and the reports multiply; timing
;  every packet cost 3% of the pipe offline.  -M's device lock times one access in 16 of each CPU's.
;
;  What the times include, for reading the reports:
;    pipe work     the pipe thread running stores: the CP, its packets' GE runs and everything a
;                  GE's output reaches.  The CP's own time is about work - GE runs.
;    GE runs       gfx/cp.asm send_run: ge_run and gef_flush, so the GEF conversion, the raster
;                  records and any vk_draw a full draw buffer calls are inside it.
;    vk_draw       wherever it runs: inside GE runs (a full buffer) or inside frame (a present).
;    frame         g_pipe_frame (host/b2r.asm gfx_frame): presents and screenshots.
;    vk_present    inside frame with -H; on the CPU side's thread without it.
;    Without -H the pipe runs on the CPU side's thread, inside the core's run (a FIFO store is a
;    device store): pipe work, frame, asleep, lock and yield stay 0, and GE runs, vk_draw and
;    vk_present are part of the run loop's "core".
;
;  The timeline (-L FILE): two event lists, written to FILE at exit.  With two pipes, pipe 0's
;  alone.
;    The CPU side's: every 1024th FIFO store queued for the pipe thread (its ring index), and the
;    RealityEngine's vertical retraces (sys/mpg.asm mpg_vsync).
;    The pipe's: each guest swap (gfx/raster.asm: an IMP write that flips a display ID's BUFFER
;    bit) with the display ID and the ring index of the store the pipe was running, each present
;    asked for (vk_present; with the Vulkan thread the poster's, gfx/vkthread.asm) with the guest
;    swaps so far, and each present made (gfx/vk.asm win_show: vkQueuePresentKHR took it) with
;    the guest swaps its display shows.  A present asked for is not made when no swapchain image
;    is free.  With the Vulkan thread the list has two writers (pipe_ev below).
;  A swap's store can then be placed on both sides: when the CPU side queued it (between the
;  checkpoints around its index) and when the pipe ran it; the next present made is when the
;  host showed it.  tools/perf/timeline.py reads the file.  A full list takes no more events (the
;  header counts the ones dropped).
;  The file, little-endian: a 64-byte header, "PSTL", u32 version 2, u32 CPU-side events, u32 pipe
;  events, u32 CPU-side dropped, u32 pipe dropped, u64 TSC ticks per second, u64 the TSC at
;  pstat_init, 24 bytes of 0; then the events, the CPU side's first, 16 bytes each: u64 TSC, u32
;  value, u16 aux, u8 kind, u8 0.
;    kind 1  a FIFO store queued: value = its ring index (every 1024th)
;    kind 2  a vertical retrace: value = the retraces so far
;    kind 3  a guest swap: value = the ring index of the store the pipe was running (without -H,
;            the FIFO stores so far), aux = the display ID
;    kind 4  a present asked for: value = the guest swaps so far
;    kind 5  a present made: value = the guest swaps its display shows
;  Version 1, until 2026-12-13, had no kind 5, and without the Vulkan thread (--vk-inline; before
;  2026-11-29, no -2) its kind 4 was a present made.
; ════════════════════════════════════════════════════════════════════════════════════════════════
;

%include "gfx.inc"
%include "pstat.inc"
%include "cold.inc"                               ; (sys/: shorter instructions)
%include "logf.inc"                               ; (sys/: LOG)

default rel
bits 64

extern log_str, log_dec, log_char, log_nl, log_hex32, log_hex8
extern QueryPerformanceCounter, QueryPerformanceFrequency, CloseHandle
extern os_valloc, os_create, os_write             ; (sys/osutil.asm)
PIPE_EXTERN g_swaps                               ; (gfx/raster.asm: the guest's swaps)
PIPE_EXTERN g_pipe_no                             ; (gfx/pipes.asm)

global g_ps, g_ps_rd_ptr, g_ps_wr_ptr, g_ps_msg, g_ps_nge, g_pps, g_pipe_pos
global pstat_init, pstat_report, pstat_finish, pstat_tl_open
global pstat_queued, pstat_retrace, pstat_swap, pstat_present, pstat_made

TL_CPU_MAX      equ 1 << 20                       ; CPU-side events kept (16 MiB)
TL_PIPE_MAX     equ 1 << 19                       ; pipe events kept (8 MiB: 12 minutes of
                                                  ; swaps, presents asked for and made at 240 Hz)
TOP_N           equ 12                            ; registers listed at exit
MSG_N           equ 256                           ; GEF message codes counted (the low byte)
DV_WALL         equ PS_QWORDS * 8                 ; dv's own two: the report's wall time (TSC
DV_SWAPS        equ PS_QWORDS * 8 + 8             ; ticks) and the guest's swaps (g_swaps)

section .rdata
s_pipe:     db "pstat pipe", 0                    ; (and the pipe's number, but pipe 0's)
s_pipe_ms:  db " ms:", 0
s_colon:    db ":", 0
s_ges:      db "pstat ge", 0
s_ges_p:    db " packets:", 0
s_sp:       db " ", 0
s_cpu:      db "pstat cpu side:", 0
s_devs:     db "pstat devices:", 0            ; the cores' bus accesses by class (PS_DEV)
s_loop:     db "pstat loop ms:", 0
s_regs_rd:  db "pstat reg reads:", 0
s_regs_wr:  db "pstat reg writes:", 0

; A report line's items, printed by p_items: {the counter's offset in the block (dv, or a CPU's part
; of it for -M), its scale, a word each; the label, NUL-terminated}; scale 0: a count, else TSC
; ticks, times the scale, as milliseconds (PS_SAMPLE, PS_CALLS: one in so many was timed; 16: -M's
; lock, one in 16). An offset of 0xffff ends the list.
%macro ITEM 3
  dw %2, %3
  db %1, 0
%endmacro
pipe_ms_items:                                    ; pstat pipe ms
  ITEM " wall ", DV_WALL, 1
  ITEM " work ", PS_WORK, 1
  ITEM " frame ", PS_FRAME, 1
  ITEM " asleep ", PS_SLEEP, 1
  ITEM " lock ", PS_LOCK, 1
  ITEM " yield ", PS_YIELD, 1
  ITEM " ge ", PS_GE, PS_SAMPLE
  ITEM " vk_draw ", PS_VKDRAW, 1
  ITEM " vk_present ", PS_PRES, 1
  dw -1
pipe_n_items:                                     ; pstat pipe
  ITEM " stores ", PS_STORES, 0
  ITEM " batches ", PS_BATCH, 0
  ITEM " packets ", PS_SENDS, 0
  ITEM " units ", PS_UNITS, 0                       ; (counted per packet: gfx/cp.asm)
  ITEM " gef_words ", PS_GEFW, 0
  ITEM " records ", PS_RECS, 0
  ITEM " vk_draws ", PS_VKDRAWN, 0
  ITEM " dispatches ", PS_DISP, 0
  ITEM " presents ", PS_PRESN, 0                    ; (asked for: vk_present)
  ITEM " made ", PS_MADE, 0                         ; (made: vkQueuePresentKHR took them)
  ITEM " swaps ", DV_SWAPS, 0
  ITEM " mpg_stores ", PS_MPGW, 0
  ITEM " untaken ", PS_MPGX, 0
  ITEM " gef_interrupts ", PS_GEFINT, 0
  dw -1
cpu_items:                                        ; pstat cpu side
  ITEM " fifo ", CS_FIFO, 0
  ITEM " direct ", CS_DIRECT, 0
  ITEM " 3way ", CS_3WAY, 0
  ITEM " full ", CS_FULLN, 0
  ITEM " full_ms ", CS_FULLT, 1
  ITEM " sync ", CS_SYNCN, 0
  ITEM " sync_ms ", CS_SYNCT, 1
  ITEM " reg_reads ", CS_RD, 0
  ITEM " reg_writes ", CS_WR, 0
  ITEM " mpg ", CS_DEVN, 0
  ITEM " mpg_ms ", CS_DEVT, PS_CALLS
  ITEM " bus ", CS_BUSN, 0                          ; (the cores' bus callbacks, every device)
  ITEM " bus_ms ", CS_BUST, PS_CALLS
  dw -1
dev_items:                                        ; pstat devices: by class, reads then writes
  ITEM " ram_r ", PS_DEV + 0, 0
  ITEM " ram_w ", PS_DEV + 8, 0
  ITEM " mpg_r ", PS_DEV + 16, 0
  ITEM " mpg_w ", PS_DEV + 24, 0
  ITEM " io_r ", PS_DEV + 32, 0
  ITEM " io_w ", PS_DEV + 40, 0
  ITEM " sbcc_r ", PS_DEV + 48, 0
  ITEM " sbcc_w ", PS_DEV + 56, 0
  ITEM " board_r ", PS_DEV + 64, 0
  ITEM " board_w ", PS_DEV + 72, 0
  ITEM " pit_r ", PS_DEV + 80, 0
  ITEM " pit_w ", PS_DEV + 88, 0
  ITEM " duart_r ", PS_DEV + 96, 0
  ITEM " duart_w ", PS_DEV + 104, 0
  ITEM " other_r ", PS_DEV + 112, 0
  ITEM " other_w ", PS_DEV + 120, 0
  dw -1
loop_items:                                       ; pstat loop ms
  ITEM " core ", ML_CORE, 1
  ITEM " ticks ", ML_TICKS, 1
  ITEM " host ", ML_HOST, 1
  ITEM " dev_wait ", ML_DEVWAIT, 1
  ITEM " sys_wait ", ML_SYSWAIT, 1
  ITEM " rounds ", ML_ROUNDS, 0
  ITEM " runs ", ML_RUNS, 0
  ITEM " skips ", ML_SKIPS, 0
  dw -1
mt_items:                                         ; pstat cpuN ms: in a CPU's part
  ITEM " run ", MT_RUN, 1
  ITEM " idle ", MT_IDLE, 1
  ITEM " ahead ", MT_AHEAD, 1
  ITEM " barrier ", MT_BAR, 1
  ITEM " tick ", MT_TICK, 1
  ITEM " lock ", MT_LOCKT, 16
  ITEM " runs ", MT_RUNS, 0
  ITEM " device ", MT_DEVN, 0
  dw -1

section .bss
alignb 64
g_ps:       resq PS_QWORDS
alignb 64
g_ps_rd_ptr: array PS_REGS * 4                    ; MPG register reads by byte offset / 4
g_ps_wr_ptr: array PS_REGS * 4                    ; ... writes
g_ps_msg:   resd MSG_N                            ; GEF messages by code (sys/mpg.asm)
g_ps_nge:   resd 1                                ; GEs (gfx/pipe.asm pipe_init): the reports' columns
alignb 8
last:       resq PS_QWORDS                        ; g_ps at the last report (-P)
dv:         resq PS_QWORDS + 2                    ; this report's values (DV_WALL, DV_SWAPS)
tsc0:       resq 1                                ; pstat_init's TSC and QPC
qpc0:       resq 1
qpcf:       resq 1                                ; QPC ticks per second
last_tsc:   resq 1
hz:         resq 1                                ; TSC ticks per second, as last measured
tl_path:    resq 1                                ; -L FILE
tl_cpu:     resq 1                                ; the event lists (pstat_tl_open)
tl_pipe:    resq 1
tl_cpu_n:   resd 1
tl_pipe_n:  resd 1
tl_cpu_drop: resd 1
tl_pipe_drop: resd 1
alignb 8
hdr:        resb 64                               ; the timeline file's header
top_ptr:    array PS_REGS * 4                     ; a copy to pick the most used registers from

PIPE_STATE pstat
g_pps:      resq PS_QWORDS                        ; the pipe's side's counters (the PS_ group)
alignb 64
g_pipe_pos: resd 1                                ; the ring index of the store the pipe is running
alignb 8
pp_last:    resq PS_QWORDS                        ; g_pps at the last report (-P)
last_swaps: resd 1                                ; g_swaps at the last report
PIPE_STATE_END

; void pstat_init(): the TSC and the QPC together, the reports' start
pstat_init:
  sub rsp, 40
  lea rcx, [qpcf]
  call QueryPerformanceFrequency
  lea rcx, [qpc0]
  call QueryPerformanceCounter
  PS_TSC
  mov [tsc0], rax
  mov [last_tsc], rax
  add rsp, 40
  ret

; measure_hz() -> rax = the TSC now: hz = TSC ticks per second since pstat_init (by the QPC)
measure_hz:
  sub rsp, 40
  lea rcx, [rsp + 32]
  call QueryPerformanceCounter
  PS_TSC
  mov r8, rax
  mov rcx, [rsp + 32]
  sub rcx, [qpc0]
  jbe .keep                                       ; (no QPC time yet: the last rate stands)
  mov rax, r8
  sub rax, [tsc0]
  mul qword [qpcf]                                ; TSC ticks * QPC ticks per second
  div rcx                                         ; / QPC ticks
  mov [hz], rax
.keep:
  mov rax, r8
  add rsp, 40
  ret

; u32 pstat_tl_open(char *path rcx) -> eax = 1: the timeline's lists, for pstat_finish to write to
; path at exit (host/b2r.asm -L).  Before the run starts.
pstat_tl_open:
  push rbx
  push rsi
  sub rsp, 40
  mov rsi, rcx
  mov ecx, TL_CPU_MAX * 16
  call os_valloc
  mov rbx, rax
  mov ecx, TL_PIPE_MAX * 16
  call os_valloc
  test rax, rax
  jz .no
  test rbx, rbx
  jz .no
  mov [tl_pipe], rax
  mov [tl_cpu], rbx
  mov [tl_path], rsi
  mov eax, 1
  jmp .out
.no:
  xor eax, eax
.out:
  BACK 40, rbx, rsi

; The timeline's events.  Each keeps every register but the flags (their callers are in the
; middle of things).
;   pstat_queued(ecx = ring index)       the CPU side (gfx/pipe.asm pipe_fifo, every 1024th)
;   pstat_retrace(ecx = retraces so far) the CPU side (sys/mpg.asm mpg_vsync)
;   pstat_swap(ecx = display ID)         the pipe's side (gfx/raster.asm), with g_pipe_pos
;   pstat_present(ecx = swaps so far)    the pipe's side: a present asked for (gfx/vk.asm
;                                        vk_present; with the Vulkan thread gfx/vkthread.asm's
;                                        poster)
;   pstat_made(ecx = the swaps shown)    the pipe's side: a present made (gfx/vk.asm win_show,
;                                        on the Vulkan thread if there is one)
; The pipe's side's list is pipe 0's: another pipe's events are left out.  With the Vulkan thread
; (the default; --vk-inline: none) it has two writers, the pipe thread and Vulkan's, so a slot is
; taken with lock xadd; each kind has one writer, so a kind's events stay in the order of their
; times.
pstat_queued:
  push r8
  mov r8d, 1
  jmp cpu_ev
pstat_retrace:
  push r8
  mov r8d, 2
cpu_ev:                                           ; (r8d = kind, ecx = value; r8 pushed)
  cmp qword [tl_cpu], 0
  je .out
  push rax
  push rdx
  push r9
  mov r9d, [tl_cpu_n]
  cmp r9d, TL_CPU_MAX
  jae .drop
  inc dword [tl_cpu_n]
  shl r9, 4
  add r9, [tl_cpu]
  PS_TSC
  mov [r9], rax
  mov [r9 + 8], ecx
  mov word [r9 + 12], 0
  mov [r9 + 14], r8b
  mov byte [r9 + 15], 0
  jmp .done
.drop:
  inc dword [tl_cpu_drop]
.done:
  pop r9
  pop rdx
  pop rax
.out:
  pop r8
  ret

pstat_swap:
  push r8
  push r10
  push r11
  mov r8d, 3
  mov r10d, ecx                                   ; aux: the display ID
  mov r11d, [g_pipe_pos]                          ; value: where the pipe is
  jmp pipe_ev
pstat_present:
  push r8
  push r10
  push r11
  mov r8d, 4
  xor r10d, r10d
  mov r11d, ecx
  jmp pipe_ev
pstat_made:
  push r8
  push r10
  push r11
  mov r8d, 5
  xor r10d, r10d
  mov r11d, ecx
pipe_ev:                                          ; (r8d = kind, r10w = aux, r11d = value; pushed)
  cmp qword [tl_pipe], 0
  je .out
  cmp dword [g_pipe_no], 0
  jne .out
  push rax
  push rdx
  push r9
  mov r9d, 1                                      ; (the slot: two writers, with Vulkan's thread)
  lock xadd [tl_pipe_n], r9d
  cmp r9d, TL_PIPE_MAX
  jae .full
  shl r9, 4
  add r9, [tl_pipe]
  PS_TSC
  mov [r9], rax
  mov [r9 + 8], r11d
  mov [r9 + 12], r10w
  mov [r9 + 14], r8b
  mov byte [r9 + 15], 0
  jmp .done
.full:                                            ; (the slot given back: the count stays
  lock dec dword [tl_pipe_n]                      ; TL_PIPE_MAX)
  lock inc dword [tl_pipe_drop]
.done:
  pop r9
  pop rdx
  pop rax
.out:
  pop r11
  pop r10
  pop r8
  ret

; void pstat_finish(): -L's file (the end of the run, every other thread stopped)
pstat_finish:
  cmp qword [tl_path], 0
  je .ret
  push rbx
  sub rsp, 64
  call measure_hz
  lea rax, [hdr]
  mov dword [rax], 'PSTL'
  mov dword [rax + 4], 2                          ; (the version: kind 5 since 2)
  mov ecx, [tl_cpu_n]
  mov [rax + 8], ecx
  mov ecx, [tl_pipe_n]
  mov [rax + 12], ecx
  mov ecx, [tl_cpu_drop]
  mov [rax + 16], ecx
  mov ecx, [tl_pipe_drop]
  mov [rax + 20], ecx
  mov rcx, [hz]
  mov [rax + 24], rcx
  mov rcx, [tsc0]
  mov [rax + 32], rcx
  mov rcx, [tl_path]
  call os_create
  cmp rax, -1
  je .fail
  mov rbx, rax                                    ; (a write that fails leaves the file short,
  mov rcx, rax                                    ; which timeline.py sees from the header's
  lea rdx, [hdr]                                  ; counts)
  mov r8d, 64
  call os_write
  mov rcx, rbx
  mov rdx, [tl_cpu]
  mov r8d, [tl_cpu_n]
  shl r8d, 4
  call os_write
  mov rcx, rbx
  mov rdx, [tl_pipe]
  mov r8d, [tl_pipe_n]
  shl r8d, 4
  call os_write
  mov rcx, rbx
  call CloseHandle
  mov ecx, [tl_cpu_drop]
  add ecx, [tl_pipe_drop]
  LOG "pstat: timeline written to ", STR qword [tl_path], ": events ", DEC dword [tl_cpu_n], \
      " + ", DEC dword [tl_pipe_n], ", dropped ", DEC ecx, NL
  jmp .out
.fail:
  LOG "pstat: couldn't write the timeline ", STR qword [tl_path], NL
.out:
  add rsp, 64
  pop rbx
.ret:
  ret

; ── the reports ─────────────────────────────────────────────────────────────────────────────────

; void pstat_report(u32 totals ecx): with ecx = 0, what happened since the last such report (-P;
; the first one: since pstat_init); with ecx = 1, everything since pstat_init (the exit), and
; then the most used MPG registers and the GEF messages.  Lines of "pstat <group>:" and then
; "name value" pairs (tools/perf/report.py reads them); times in ms with one decimal.  The pipe's
; lines come for each pipe, "pstat pipe1" and "pstat ge1" naming the second's.
pstat_report:
  push rbx
  push rsi
  push rdi
  push r12
  push r13
  sub rsp, 32
  mov r12d, ecx
  call measure_hz
  mov rsi, rax                                    ; rsi = the TSC now
  xor ebx, ebx
.copy:                                            ; dv = g_ps - last (or g_ps); last = g_ps
  lea rax, [g_ps]
  mov rcx, [rax + rbx*8]
  mov rdx, rcx
  test r12d, r12d
  jnz .put
  lea rax, [last]
  sub rdx, [rax + rbx*8]
  mov [rax + rbx*8], rcx
.put:
  lea rax, [dv]
  mov [rax + rbx*8], rdx
  inc ebx
  cmp ebx, PS_QWORDS
  jb .copy
  mov rax, rsi                                    ; the wall time
  test r12d, r12d
  jnz .wall_all
  sub rax, [last_tsc]
  mov [last_tsc], rsi
  jmp .wall
.wall_all:
  sub rax, [tsc0]
.wall:
  mov [dv + DV_WALL], rax
  EACH_PIPE p_pipe                                ; (r12d: its argument)

  lea rcx, [s_cpu]
  lea rdx, [cpu_items]
  call p_line
  lea rcx, [s_devs]
  lea rdx, [dev_items]
  call p_line
  lea rcx, [s_loop]
  lea rdx, [loop_items]
  call p_line

  ; pstat cpuN ms (-M: the CPUs whose threads ran)
  xor ebx, ebx
.mt:
  imul r13d, ebx, MT_SIZE
  lea rdi, [dv + MT_BASE]
  add rdi, r13
  mov rax, [rdi + MT_RUNS]
  or rax, [rdi + MT_IDLE]
  jz .mt_next
  LOG "pstat cpu", DEC ebx, " ms:"
  lea rcx, [mt_items]
  mov rdx, rdi
  call p_items
  call log_nl
.mt_next:
  inc ebx
  cmp ebx, 8
  jb .mt

  test r12d, r12d
  jz .out
  lea rcx, [s_regs_rd]                            ; the totals: the registers, the messages
  mov rdx, [g_ps_rd_ptr]
  call p_top
  lea rcx, [s_regs_wr]
  mov rdx, [g_ps_wr_ptr]
  call p_top
  LOG "pstat gef messages:"
  xor ebx, ebx
.msg:                                             ; " code count" for each code seen
  lea rax, [g_ps_msg]
  mov r13d, [rax + rbx*4]
  test r13d, r13d
  jz .msg_next
  LOG " ", HEX8 ebx
  lea rcx, [s_sp]
  mov edx, r13d
  call p_n
.msg_next:
  inc ebx
  cmp ebx, MSG_N
  jb .msg
  call log_nl
.out:
  BACK 32, rbx, rsi, rdi, r12, r13

; p_pipe(r12d = pstat_report's ecx): the pipe's lines (EACH_PIPE): its counters into dv, over the
; last pipe's, and then printed
p_pipe:
  push rbx
  sub rsp, 32
  xor ebx, ebx
.copy:                                            ; the fields of the pipe's side: 0-31, and the
  lea rax, [g_pps]                                ; units and packets per GE
  mov rcx, [rax + rbx*8]
  mov rdx, rcx
  test r12d, r12d
  jnz .put
  lea rax, [pp_last]
  sub rdx, [rax + rbx*8]
  mov [rax + rbx*8], rcx
.put:
  lea rax, [dv]
  mov [rax + rbx*8], rdx
  inc ebx
  cmp ebx, CS_FIFO / 8
  jb .copy
  jne .on
  mov ebx, PS_UNITN / 8
.on:
%if PS_GEN != PS_UNITN + GE_MAX * 8 || PS_DEV != PS_GEN + GE_MAX * 8
  %error "sys/pstat.inc: each GE's counters aren't GE_MAX qwords"
%endif
  cmp ebx, PS_GEN / 8 + GE_MAX
  jb .copy
  mov eax, [g_swaps]                              ; the guest's swaps
  mov edx, eax
  test r12d, r12d
  jnz .sw_all
  sub edx, [last_swaps]
  mov [last_swaps], eax
.sw_all:
  mov [dv + DV_SWAPS], rdx

  lea rcx, [s_pipe]
  lea rdx, [s_pipe_ms]
  call p_title
  lea rcx, [pipe_ms_items]
  lea rdx, [dv]
  call p_items
  call log_nl
  lea rcx, [s_pipe]
  lea rdx, [s_colon]
  call p_title
  lea rcx, [pipe_n_items]
  lea rdx, [dv]
  call p_items
  call log_nl

  ; pstat ge packets: per GE, then units: per GE
  cmp dword [g_ps_nge], 0
  je .no_ges
  lea rcx, [s_ges]
  lea rdx, [s_ges_p]
  call p_title
  xor ebx, ebx
.ge_p:
  lea rcx, [s_sp]
  lea rax, [dv + PS_GEN]
  mov rdx, [rax + rbx*8]
  call p_n
  inc ebx
  cmp ebx, [g_ps_nge]
  jb .ge_p
  LOG " units:"
  xor ebx, ebx
.ge_u:
  lea rcx, [s_sp]
  lea rax, [dv + PS_UNITN]
  mov rdx, [rax + rbx*8]
  call p_n
  inc ebx
  cmp ebx, [g_ps_nge]
  jb .ge_u
  call log_nl
.no_ges:
  BACK 32, rbx

; p_title(rcx = the start of a line's title, rdx = its end): them, with the pipe's number between
; but for pipe 0
p_title:
  push rbx
  sub rsp, 32
  mov rbx, rdx
  call log_str
  mov ecx, [g_pipe_no]
  test ecx, ecx
  jz .end
  call log_dec
.end:
  mov rcx, rbx
  call log_str
  BACK 32, rbx

; p_line(rcx = the line's title, rdx = its items, in dv): "pstat <group>:", the items, the
; line's end
p_line:
  push rbx
  sub rsp, 32
  mov rbx, rdx
  call log_str
  mov rcx, rbx
  lea rdx, [dv]
  call p_items
  call log_nl
  BACK 32, rbx

; p_items(rcx = items, rdx = the block their offsets are in): each item's label and value (p_n, or
; p_ms with the ticks times the item's scale)
p_items:
  push rbx
  push rsi
  sub rsp, 40
  mov rbx, rcx
  mov rsi, rdx
.item:
  movzx eax, word [rbx]
  cmp eax, 0xffff
  je .done
  mov rdx, [rsi + rax]
  movzx eax, word [rbx + 2]
  lea rcx, [rbx + 4]
  test eax, eax
  jz .n
  imul rdx, rax
  call p_ms
  jmp .next
.n:
  call p_n
.next:
  add rbx, 4                                      ; behind its label
.label:
  inc rbx
  cmp byte [rbx - 1], 0
  jne .label
  jmp .item
.done:
  BACK 40, rbx, rsi

; p_ms(rcx = label, rdx = TSC ticks): the label, then the ticks as milliseconds with one decimal
p_ms:
  push rbx
  sub rsp, 32
  mov rbx, rdx
  call log_str
  mov rax, rbx
  mov ecx, 10000
  mul rcx                                         ; ticks * 10000
  mov rcx, [hz]
  test rcx, rcx
  jnz .hz
  mov ecx, 1                                      ; (no rate yet: nonsense, but no fault)
.hz:
  cmp rdx, rcx                                    ; (a quotient past 64 bits would fault)
  jae .big
  div rcx                                         ; tenths of a millisecond
  xor edx, edx
  mov ecx, 10
  div rcx
  mov rbx, rdx                                    ; the tenth
  lea ecx, [rbx + '0']
  LOG DEC rax, ".", CHAR ecx
  jmp .out
.big:
  mov ecx, '?'
  call log_char
.out:
  BACK 32, rbx

; p_n(rcx = label, rdx = value): the label, then the value in decimal
p_n:
  push rbx
  sub rsp, 32
  mov rbx, rdx
  call log_str
  mov rcx, rbx
  call log_dec
  BACK 32, rbx

; p_top(rcx = label, rdx = PS_REGS dword counts by register offset / 4): the label, then the
; TOP_N largest as " offset count" (the register's byte offset in hex), most first
p_top:
  push rbx
  push rsi
  push rdi
  push r12
  sub rsp, 40
  mov rsi, rdx
  call log_str
  mov rdi, [top_ptr]                              ; a copy to take them out of
  mov ecx, PS_REGS
  rep movsd
  mov r12d, TOP_N
.pick:
  xor ebx, ebx                                    ; ebx = the largest's index, eax its count
  xor eax, eax
  xor ecx, ecx
  mov rdi, [top_ptr]
.scan:
  mov edx, [rdi + rcx*4]
  cmp edx, eax
  jbe .next
  mov eax, edx
  mov ebx, ecx
.next:
  inc ecx
  cmp ecx, PS_REGS
  jb .scan
  test eax, eax
  jz .done
  and dword [rdi + rbx*4], 0
  mov esi, eax
  lea ecx, [rbx*4]
  LOG " ", HEX32 ecx
  lea rcx, [s_sp]
  mov edx, esi
  call p_n
  dec r12d
  jnz .pick
.done:
  call log_nl
  BACK 40, rbx, rsi, rdi, r12

PIPE_STATE_FITS PS_PSTAT
