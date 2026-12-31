;
; mt.asm - a host thread per guest CPU, the Power Series' (docs/cpu-threads.md; the Onyx's: ip19.asm)
;
; ════════════════════════════════════════════════════════════════════════════════════════════════
;  Step 5 of the fast-core plan; with several CPUs the default on the host's time since 2026-12-18
;  (host/b2r.asm MT_DEFAULT).  With the CPUs on the fast core (fast_switch) mt_start gives every
;  one a host thread of its own (cpu_thread), and the main thread becomes the system thread
;  (b2r.asm's system loop).  What the threads share, and what guards it, is in
;  docs/cpu-threads.md; in short:
;
;    threads     on the host's time they begin when the operating system has every CPU, that is, when
;                each has been idle once since one of them was last in the boot PROM (mt_ready).  Until
;                then the main thread runs them all in turn, as with --one-thread, and it does so again
;                when the machine starts again, a CPU in the PROM (mt_time sets mt_over; mt_back).  The
;                PROM and the system's start count on CPUs whose clocks go together ("skew"), and one
;                thread keeps them so at no cost.  Until 2026-12-27 the threads began with the fast core
;                and kept the skew bound that long: the machine only got on while every running CPU's
;                thread had a processor of the host at the same time, and beside eight programs that
;                computed on the same processors it made 0.2 million cycles a second instead of 42.
;                On cycle time they begin at once.
;    g_bdl       the device lock (an SRWLOCK).  The cores' bus callbacks become mt_bus_read /
;                mt_bus_write, which hold it around node.asm's; the system thread holds it for its
;                ticks and host side (mt_lock / mt_unlock); the flush below holds it.  What a CPU does
;                most goes without it: the SBCC's locks, which are atomic by themselves, the PROM's
;                window and the IO3's counter (mt_bus_read); and its stores for the graphics are
;                gathered and given to the pipe together, under one hold ("Gathered stores").
;    pins        node_update_pins posts a node's pins from any thread but the CPU's own
;                (node.asm); cpu_thread gives them to the core (mt_pins) before each quantum.
;    flushes     the fast core asks (fx_ctx_t.flush_req) instead of flushing; the CPU threads meet
;                at a barrier between quanta, and the last to arrive flushes.  The others sleep.
;    idle        fxidle (sys/fxidle.asm) per CPU; an idle CPU's thread waits on its event (node_t
;                .event: posted pins, a watched line's store through mt_wake, a flush, the stop).
;                The system thread's passes look at its lines as well (mt_looks: a store that came
;                before they were listed).  While every CPU is idle the passes come SYS_NAP apart
;                (mt_nap, host/b2r.asm).
;    time        a running CPU's clock is its own thread's; an idle CPU's is the system thread's
;                (own[]).  mt_time keeps g_time (the latest running clock) and moves idle clocks
;                up to the slowest running one; with every CPU idle it moves them all on an
;                IDLE_STEP slice at a time, back to back.  g_limit is a cycle no CPU passes
;                (pace, with -f and recent window input).  The first version had idle threads
;                follow g_time themselves, IDLE_STEP per wait: an idle guest crawled (disk waits
;                in SPEC's integer half: 21.6 s, against 15.5 on one thread, 2026-11-08).
;    skew        on cycle time a running CPU doesn't start a quantum MT_SKEW or more past the slowest
;                running CPU (floor).  On the host's time the threads have no such bound (mt_free, since
;                2026-12-18): no device reads a CPU's clock once the operating system is up, and
;                waiting for the slowest held the whole machine to its pace.
;                Without it nothing holds the CPUs' clocks together: the first -M
;                boot (2026-11-08) brought up 1 or 2 of 8 CPUs.  The slaves came up in IRIX's
;                cboot one at a time under a spin lock (splock: an SBCC lock, read through the
;                device lock), and the one holding it waits for a flag from CPU 0.  The others,
;                spinning on that lock through the device lock, ran ~25 times slower than CPU 0
;                in guest cycles, and CPU 0 went on to user mode without them (INFERRED: its wait
;                for each slave is counted in its own cycles, not read from a clock).  Real CPUs
;                share one clock; the one-thread loop keeps them within a quantum.
;
;  Nothing here knows IRIX.
; ════════════════════════════════════════════════════════════════════════════════════════════════
;

%include "sys.inc"
%include "pstat.inc"
%include "mem.inc"
%include "short.inc"                              ; (sys/: shorter instructions)
%include "logf.inc"                               ; (sys/: LOG)

default rel
bits 64

global mt_start, mt_stop, mt_lock, mt_unlock, mt_time, mt_wake, g_bdl, g_time, g_limit
global mt_place, mt_place_cores, mt_place_for, mt_places, place_moves, mt_tight
global mt_pipe_msgs, mt_kick, mt_looks, mt_nap, mt_work, mt_waits
global mt_ready, mt_over, mt_back, mt_give
extern node_bus_read, node_bus_read_t, node_bus_write_t, node_tick, mt_pins, g_mt, g_fx_ctx
extern fxi_skip, fxi_after, fxi_recheck, fxi_look, fxi_idle
extern AcquireSRWLockExclusive, ReleaseSRWLockExclusive, CreateThread, ResumeThread
extern CreateEventA, SetEvent, CreateWaitableTimerExW, SetWaitableTimer
extern WaitForMultipleObjects, WaitForSingleObject, CloseHandle, SwitchToThread
extern GetCurrentProcess, GetProcessAffinityMask, SetProcessAffinityMask, SetThreadAffinityMask
extern GetLogicalProcessorInformationEx, log_str, log_dec, log_hex64, log_nl
extern g_ps                                       ; (gfx/pstat.asm: MT_* per CPU thread)
extern g_trace, g_pipes, g_mpg_open, mpg_gather_3way, mpg_3way_t, pipe_fifo_n, g_pipe_spare
extern mpg_pending, mpg_service, TryAcquireSRWLockExclusive, g_dev_host
extern sbcc_take, sbcc_free, host_iotimer, qpc_freq, cpu_hold, g_fl_wait
extern GetCurrentThread, SetThreadPriority, QueryPerformanceCounter

; IDLE_STEP (idle_step, g_cpu_hz / 200: mt_start): an idle CPU's clock moves at most this per wait
; (5 ms: half IRIX's tick, so no 8254 period of 10 ms is ever two in one step)
HELD_WAIT    equ 5000                             ; a CPU held at g_limit: its wait, 100 ns units
IDLE_MS      equ 100                              ; an idle CPU's longest wait (its event ends it)
; MT_SKEW (mt_skew, g_cpu_hz / 10000): a running CPU's clock leads the slowest running CPU's by at
; most this (100 us, a quantum's worth, as on one thread) - "Skew" below
THREAD_STACK equ 4 << 20                          ; (a reservation)
GIVE_WAY     equ 4000000                          ; TSC ticks, about 1 ms: cpu_thread, "Busy hosts"
BAR_SPIN     equ 1000                             ; pauses (some 15 us) in the barrier before the sleep
OWN_SYS      equ 0                                ; own[]: see "time" at the top of the file
OWN_CPU      equ 1
OWN_BUSY     equ 2

section .bss
alignb 64
g_bdl:       resq 1                               ; SRWLOCK (zero = unlocked)
             alignb 64
g_time:      resq 1                               ; the frontier (top of file)
g_limit:     resq 1                               ; no CPU runs past this cycle
             alignb 64
bar_word:    resq 1                               ; the flush barrier: round << 32 | CPUs arrived
bar_done:    resd 1                               ; round + 1 once the round's flush is done
             alignb 64
g_mt_stop:   resd 1                               ; 1: the CPU threads end
quantum:     resd 1
idle_step:   resq 1                               ; IDLE_STEP, MT_SKEW (above): cycles
mt_skew:     resq 1
threads:     resq PS_CPUS
one_read:    resq 1                               ; the CPUs' bus callbacks on one thread (mt_start,
one_write:   resq 1                               ; mt_back)
mt_kick:     resq 1                               ; an event that ends the system thread's wait
mt_free:     resd 1                               ; 1: no "skew": the clocks go as they may (mt_ready)
mt_over:     resd 1                               ; 1: the machine starts again: no more threads (mt_time)
             alignb 64
own:         resb PS_CPUS                         ; who has each CPU's clock: OWN_SYS (it is idle),
                                                  ; OWN_CPU (its thread), OWN_BUSY (mt_time writing)
been_idle:   resb PS_CPUS                         ; 1: the CPU has been idle once: it is up (mt_ready)
timers:      resq PS_CPUS                         ; each thread's high-resolution timer (its waits)
             alignb 64
gats_ptr:    array PS_CPUS * gat_t_size           ; "Gathered stores"
alignb 64
mt_napping:  resd 1                               ; 1: the system thread naps (mt_nap)
mt_waits:    resd 1                               ; 1: it waits for its next pass (mt_work)

section .text

; GAT_OF reg, node: the node's gat_t.  Clobbers eax.
%macro GAT_OF 2
  mov eax, [%2 + node_t.id]
  imul eax, eax, gat_t_size
  mov %1, [gats_ptr]
  add %1, rax
%endmacro

; ── the device lock ─────────────────────────────────────────────────────────────────────────────

; void mt_lock() / mt_unlock(): the system thread's hold on the devices.  Keep every register but
; the volatile ones.
mt_lock:
  sub rsp, 40
  lea rcx, [g_bdl]
  call AcquireSRWLockExclusive
  add rsp, 40
  ret
mt_unlock:
  sub rsp, 40
  lea rcx, [g_bdl]
  call ReleaseSRWLockExclusive
  add rsp, 40
  ret

; int mt_bus_read(node_t *, u32 pa, u32 nwords, u32 *dst): node_bus_read under the device lock
; (the cores' bus_read with -M).  The boot PROM's window without it: it is read-only (node.asm
; lr_prom).  On 2026-11-08 the fast core still fetched PROM code a word at a time through here,
; and with the lock 8 CPUs in the PROM (after IRIX's shutdown: one sizing memory, seven spinning)
; ran 3-4 MIPS each, the skew bound holding the whole machine to that.  The fast core now runs
; the window decoded, as RAM (r3k.inc r3k_fx_rom); its loads from the PROM still come here.
;   The SBCC's locks without it too: they are atomic by themselves (sbcc.asm), and nearly every bus
; access of IRIX's own.  A system call takes some five, and until 2026-12-18 each take and each
; release held the device lock: with 8 processes making system calls a call took 12 times as long as
; with one (docs/cpu-threads.md "The hardware's locks").  With graphics stores gathered, the long way:
; those go first.
;   And the IO3's counter on host time, which IRIX 5.3 reads as it enters the kernel and as it leaves
; it (ioboard.asm IOTIMER): it is the host's clock, the same for every CPU.
mt_bus_read:
  lea eax, [rdx - PA_PROM]
  cmp eax, PA_PROM_WINDOW
  jb node_bus_read                                ; (the counters it bumps are the CPU's node's)
  cmp edx, PA_IOTIMER
  je .timer
  lea eax, [rdx - PA_SBCC_LOCKS]
  cmp eax, SBCC_LOCKS_SIZE
  jae .bus
  cmp r8d, 1
  jne .bus
  test dword [g_trace], TRACE_DEV
  jnz .bus
  GAT_OF r10, rcx
  cmp dword [r10 + gat_t.n], 0
  jne .bus
  push r9
  call sbcc_take
  pop r9
  mov [r9], eax
  mov eax, [g_io_lat + 4]                         ; (the word's extra latency, as node_bus_read's)
  ret
.timer:
  cmp r8d, 1
  jne .bus
  test dword [g_trace], TRACE_DEV
  jnz .bus
  cmp dword [g_dev_host], 0
  je .bus
  push r9
  sub rsp, 32
  call host_iotimer
  add rsp, 32
  pop r9
  mov [r9], eax
  mov eax, [g_io_lat + 4]
  ret
.bus:
  push rbx
  push rsi
  push rdi
  push r12
  push r13
  sub rsp, 32
  mov rbx, rcx
  mov esi, edx
  mov edi, r8d
  mov r12, r9
  call lock_counted                               ; (the device lock; pstat counts and samples)
  call gat_out                                    ; (what it has stored for the graphics is first)
  mov rcx, rbx
  mov edx, esi
  mov r8d, edi
  mov r9, r12
  call node_bus_read_t                            ; (counted and sampled: pstat)
  mov r13, rax
  lea rcx, [g_bdl]
  call ReleaseSRWLockExclusive
  mov rax, r13
  add rsp, 32
  pop r13
  pop r12
  pop rdi
  pop rsi
  pop rbx
  ret

; ── gathered stores ─────────────────────────────────────────────────────────────────────────────
; Gathered stores.  What a program draws comes to the pipe as stores: words into the MPG's FIFO, and
; 3-way transfers, three stores for a line of memory (sys/node.asm).  Each took the device lock and
; was handed to the pipe's thread by itself until 2026-12-18: 107 ns of a CPU's time for each word
; that came out, against 49 on one thread, where they go out in batches, and every other CPU's
; devices waited behind them (docs/cpu-threads.md "The graphics' stores").  So the CPU's own thread
; keeps them (gat_t), without the lock, and gives them to the pipe together (gat_out):
;   - when there is no room for the next, or the next is for the other pipe;
;   - before every other bus access of the CPU's, under the same hold of the lock: so what it asks
;     the MPG, a lock it frees (the SBCC's) and an interrupt it sends come after them, as on the bus;
;   - when its thread comes out of the core: none waits longer than a quantum (the one thread's
;     batches wait for the round's end, as long or longer).
; Between two CPUs that order their stores by memory alone the gathered ones would be late.  IRIX and
; its libraries use the hardware's locks for that, which are bus accesses (INFERRED: no such pair is
; known; a process has its pipe to itself).
; A 3-way line's words are read from memory as its special store is made.  Not gathered: partial
; stores to the FIFO; the CP's commands 0x3fd - 0x3ff, and what follows one while an IDMA waits for
; its config (g_mpg_open): the MPG acts on those itself; anything with the device trace on.
GAT_PLAIN    equ 0x3fd * 8                        ; the FIFO's offsets below the MPG's own commands

; gat_out(rbx = the node), holding the device lock: the CPU's gathered stores go to their pipe,
; published together.  Clobbers the volatile registers.
gat_out:
  mov eax, [rbx + node_t.id]
  imul eax, eax, gat_t_size
  mov rcx, [gats_ptr]
  add rcx, rax
  mov edx, [rcx + gat_t.n]
  test edx, edx
  jz .ret
  push rbp
  sub rsp, 32
  mov dword [rcx + gat_t.n], 0
  mov eax, [rcx + gat_t.direct]                   ; (pstat: the MPG's accesses, as mpg_write and
  mov r8d, [rcx + gat_t.lines]                    ; mpg_3way_t count them)
  mov dword [rcx + gat_t.direct], 0
  mov dword [rcx + gat_t.lines], 0
  add [g_ps + CS_DIRECT], rax
  add [g_ps + CS_3WAY], r8
  add rax, r8
  add [g_ps + CS_DEVN], rax
  add [g_ps + CS_BUSN], rax
  mov eax, [rcx + gat_t.pipe]
  lea rbp, [g_pipes]
  mov rbp, [rbp + rax*8]
  lea rcx, [rcx + gat_t.w]
  call pipe_fifo_n                                ; (n in edx)
  add rsp, 32
  pop rbp
.ret:
  ret

; gat_give(rbx = the node), not holding the lock: gat_out under it, if the CPU has any.  Clobbers the
; volatile registers.
gat_give:
  mov eax, [rbx + node_t.id]
  imul eax, eax, gat_t_size
  mov rcx, [gats_ptr]
  cmp dword [rcx + rax + gat_t.n], 0
  je .ret
  sub rsp, 40
  lea rcx, [g_bdl]
  call AcquireSRWLockExclusive
  call gat_out
  lea rcx, [g_bdl]
  call ReleaseSRWLockExclusive
  add rsp, 40
.ret:
  ret

; int mt_bus_write(node_t *, u32 pa, u32 data, u32 be, u64 cycle): the cores' bus_write with -M: a
; store for the graphics is gathered, the 3-way trigger is the CPU's own, and everything else is
; node_bus_write's under the device lock, what was gathered first.
mt_bus_write:
  lea r11d, [rdx - (PA_MPG + MPG_FIFO)]
  mov r10d, r11d
  and r10d, ~PA_MPDEV_SIZE                        ; (pipe 1's FIFO is one slot on)
  cmp r10d, GAT_PLAIN
  jb .fifo
.not_fifo:
  test dword [rcx + node_t.tw2], 6
  jnz .armed
.not_special:
  lea eax, [rdx - PA_SBCC_LOCKS]
  cmp eax, SBCC_LOCKS_SIZE
  jb .lock
  cmp edx, PA_3WAY_TRIG
  je .trigger
.bus:
  push rbx
  push rsi
  push rdi
  push r12
  push r13
  push r14
  sub rsp, 40
  mov r14, [rsp + 40 + 48 + 40]                   ; the 5th argument (our 40, 6 pushes, then the
  mov rbx, rcx                                    ; return address and the caller's 32 bytes)
  mov esi, edx
  mov edi, r8d
  mov r12d, r9d
  call lock_counted                               ; (the device lock; pstat counts and samples)
  call gat_out
  mov rcx, rbx
  mov edx, esi
  mov r8d, edi
  mov r9d, r12d
  mov [rsp + 32], r14
  call node_bus_write_t                           ; (counted and sampled: pstat)
  mov r13, rax
  lea rcx, [g_bdl]
  call ReleaseSRWLockExclusive
  mov rax, r13
  add rsp, 40
  pop r14
  pop r13
  pop r12
  pop rdi
  pop rsi
  pop rbx
  ret

.fifo:                                            ; a word into a pipe's FIFO: r10d its offset
  cmp r9d, 15
  jne .not_fifo
  shr r11d, 22                                    ; the pipe
  lea rax, [g_mpg_open]
  cmp dword [rax + r11*4], 0
  je .bus
  test dword [g_trace], TRACE_DEV
  jnz .bus
  GAT_OF r9, rcx
  mov eax, [r9 + gat_t.n]
  cmp r11d, [r9 + gat_t.pipe]
  jne .fifo_room
  cmp eax, GAT_MAX
  jae .fifo_room
.fifo_put:
  mov [r9 + gat_t.w + rax*8], r10d
  mov [r9 + gat_t.w + rax*8 + 4], r8d
  inc eax
  mov [r9 + gat_t.n], eax
  inc dword [r9 + gat_t.direct]
.done:
  xor eax, eax
  ret
.fifo_room:
  call .room
  mov r9, r10                                     ; (its gat_t; r10d the offset again)
  mov r10d, edx
  sub r10d, PA_MPG + MPG_FIFO
  and r10d, ~PA_MPDEV_SIZE
  xor eax, eax
  jmp .fifo_put

.lock:                                            ; one of the SBCC's locks released (as
  test r8d, r8d                                   ; mt_bus_read takes them)
  jnz .bus
  cmp r9d, 15
  jne .bus
  test dword [g_trace], TRACE_DEV
  jnz .bus
  GAT_OF r10, rcx
  cmp dword [r10 + gat_t.n], 0
  jne .bus
  call sbcc_free
  jmp .done

.trigger:                                         ; sys/node.asm lw_3wtrig, but for the log and
  test dword [g_trace], TRACE_UNKNOWN             ; the L2's write grants, which the fast core
  jnz .bus                                        ; hasn't
  test dword [rcx + node_t.led], 0x80
  jz .done                                        ; (3-way disabled)
  mov eax, [rcx + node_t.tw2]
  and eax, 1
  or eax, 4
  mov [rcx + node_t.tw2], eax
  mov r10, [rcx + node_t.cpu]                     ; partial stores come here from now on (TW_FX)
  mov dword [r10 + r3k_t.fx_partial], 1
  jmp .done

.armed:                                           ; a 3-way transfer is armed: a partial store,
  cmp r9d, 15                                     ; wherever it goes, is one of its special ones:
  je .not_special                                 ; node_bus_write's .threeway
  mov eax, r8d                                    ; the halfword
  shr eax, 16
  test r9d, 3
  cmovnz eax, r8d
  movzx r8d, ax
  mov eax, [rcx + node_t.tw2]
  test eax, 4
  jz .end
  mov eax, edx                                    ; the start write: the end armed, A4 saved
  shr eax, 4
  and eax, 1
  or eax, 2
  mov [rcx + node_t.tw2], eax
  xor r9d, r9d
  jmp .line
.end:
  and eax, ~2                                     ; the end write: over
  mov [rcx + node_t.tw2], eax
  mov r10, [rcx + node_t.cpu]
  mov dword [r10 + r3k_t.fx_partial], 0
  mov r10d, edx
  shr r10d, 4
  xor r10d, eax
  test r10d, 1
  jz .done                                        ; the start's line: nothing more
  mov r9d, 1
.line:
  GAT_OF r10, rcx
  mov r11d, r8d
  shr r11d, 6
  and r11d, 1                                     ; the pipe
  cmp r11d, [r10 + gat_t.pipe]
  jne .line_room
  cmp dword [r10 + gat_t.n], GAT_MAX - 4
  jbe .line_go
.line_room:
  call .room
.line_go:
  push rcx
  mov rcx, r10
  call mpg_gather_3way                            ; (keeps edx, r8, r9)
  pop rcx
  test eax, eax
  jz .done
  push rbx                                        ; the first of its command: the long way, which
  push rsi                                        ; logs it
  push rdi
  push r12
  sub rsp, 40
  mov rbx, rcx
  mov esi, edx
  mov edi, r8d
  mov r12d, r9d
  call lock_counted
  call gat_out
  mov rcx, rbx
  mov edx, esi
  mov r8d, edi
  mov r9d, r12d
  call mpg_3way_t
  lea rcx, [g_bdl]
  call ReleaseSRWLockExclusive
  add rsp, 40
  pop r12
  pop rdi
  pop rsi
  pop rbx
  jmp .done

; (rcx the node, r11d a pipe) what the CPU has gathered goes out, and its gat_t is that pipe's: r10.
; Keeps rcx, edx, r8, r9, r11.
.room:
  push rbx
  push rcx
  push rdx
  push r8
  push r9
  push r11
  sub rsp, 32
  mov rbx, rcx
  call gat_give
  add rsp, 32
  pop r11
  pop r9
  pop r8
  pop rdx
  pop rcx
  pop rbx
  GAT_OF r10, rcx
  mov [r10 + gat_t.pipe], r11d
  ret

; lock_counted(rbx = the node): take the device lock for a CPU's bus access.  pstat: the access is
; counted (its CPU's MT_DEVN) and every 16th has the lock's wait timed (MT_LOCKT); the counters are
; that CPU thread's own.  Clobbers the volatile registers.
lock_counted:
  sub rsp, 56
  mov eax, [rbx + node_t.id]
  imul eax, eax, MT_SIZE
  lea rcx, [g_ps + MT_BASE]
  add rax, rcx
  mov [rsp + 32], rax                             ; [rsp + 32] its counters, [rsp + 40] the start
  inc qword [rax + MT_DEVN]
  test byte [rax + MT_DEVN], 15
  jnz .plain
  PS_TSC
  mov [rsp + 40], rax
  lea rcx, [g_bdl]
  call AcquireSRWLockExclusive
  PS_TSC
  sub rax, [rsp + 40]
  mov rcx, [rsp + 32]
  add [rcx + MT_LOCKT], rax
  add rsp, 56
  ret
.plain:
  lea rcx, [g_bdl]
  call AcquireSRWLockExclusive
  add rsp, 56
  ret

; ── waking ──────────────────────────────────────────────────────────────────────────────────────

; void mt_wake(u32 mask ecx): the fast core's wake_fn (r3k.inc section 14): watched lines were
; written, so the watching CPUs' threads look again now rather than at their next timeout.
mt_wake:
  push rbx
  push rsi
  sub rsp, 40
  mov esi, ecx
  xor ebx, ebx
.cpu:
  bt esi, ebx
  jnc .next
  lea rax, [g_node]
  mov rax, [rax + rbx*8]
  mov rcx, [rax + node_t.event]
  test rcx, rcx
  jz .next
  call SetEvent
.next:
  inc ebx
  cmp ebx, [g_ncpus]
  jb .cpu
  add rsp, 40
  pop rsi
  pop rbx
  ret

; void mt_looks(): the system thread, each pass, not holding the device lock: an idle CPU whose lines
; no longer hold what its probe saw (fxi_look) is woken.  A store into them wakes it at once (mt_wake),
; but for one that came as they were being listed.  Until 2026-12-18 each idle CPU's thread looked for
; itself, every 0.5 ms on a timer of its own, and those wake-ups were most of what an idle Power Series
; cost the host.
mt_looks:
  push rbx
  push rsi
  sub rsp, 40
  mov dword [mt_napping], 0
  xor ebx, ebx
  xor esi, esi                                    ; esi = the CPUs to wake
.cpu:
  mov ecx, ebx
  call fxi_look
  mov ecx, ebx
  shl eax, cl
  or esi, eax
  inc ebx
  cmp ebx, [g_ncpus]
  jb .cpu
  test esi, esi
  jz .out
  mov rax, [g_fx_ctx]
  lock or [rax + fx_ctx_t.wake], esi              ; (as a store into a watched line: fxi_skip)
  mov ecx, esi
  call mt_wake
.out:
  add rsp, 40
  pop rsi
  pop rbx
  ret

; u32 mt_nap(): the system thread, before it waits: 1 if every CPU is idle and none is waking, on the
; host's time: its next pass may be SYS_NAP away (host/b2r.asm).  mt_napping is set then, and a CPU
; that wakes from now on sets mt_kick (cpu_thread): the pass comes at once, the device clock with it.
; The word is set before the CPUs are looked at, as a CPU is no longer idle before it reads the word
; (both fenced): either this sees it run, or it sees the nap.  Clobbers rax, rcx, rdx, r8.
mt_nap:
  cmp dword [mt_free], 0
  je .no
  mov eax, 1
  xchg [mt_napping], eax
  mov rax, [g_fx_ctx]
  cmp dword [rax + fx_ctx_t.wake], 0
  jne .no
  xor ecx, ecx
  lea rdx, [fxi_idle]
  lea r8, [g_node]
.cpu:
  cmp byte [rdx + rcx], 0
  je .no
  mov rax, [r8 + rcx*8]
  cmp dword [rax + node_t.pins_dirty], 0
  jne .no
  inc ecx
  cmp ecx, [g_ncpus]
  jb .cpu
  mov eax, 1
  ret
.no:
  mov dword [mt_napping], 0
  xor eax, eax
  ret

; void mt_work(): a CPU has just given a device something to do that the system thread's passes carry
; on with (a disk's command: sys/wd33c93.asm, sys/s1scsi.asm; a question to the shared folders'
; server: sys/lance.asm, sys/epcnet.asm): if that thread waits, its next pass comes now, on either
; board's threads.
; Called where the device starts, under the device lock, on any thread; on one thread it does nothing.
; The system thread says that it waits (mt_waits, fenced) before it looks once more whether a device
; has work (host/b2r.asm): either it sees the work, or this sees it wait.  Until 2026-12-18 a disk's
; command waited for the next pass, and Windows' timers end a wait of 0.25 ms after 0.5: a block read
; took 0.57 ms, and takes 0.03.  Keeps every register but rax.
mt_work:
  cmp dword [g_mt], 0
  je .ret
  xor eax, eax
  xchg eax, [mt_waits]                            ; (a fence: after the work)
  test eax, eax
  jz .ret
  push rcx
  push rdx
  push r8
  push r9
  push r10
  push r11
  push rbp
  mov rbp, rsp
  and rsp, -16
  sub rsp, 32
  mov rcx, [mt_kick]
  call SetEvent
  mov rsp, rbp
  pop rbp
  pop r11
  pop r10
  pop r9
  pop r8
  pop rdx
  pop rcx
.ret:
  ret

; ── the pipes' messages ─────────────────────────────────────────────────────────────────────────

; void mt_pipe_msgs(): from a pipe's thread (rbp: its pipe), after each batch of stores, not holding
; the pipe lock (gfx/pipe.asm g_pipe_msgs), with the CPUs on threads (the Power Series' and the
; Onyx's): what its GEs have stored for the CPU side - output DMA's words, interrupts - is carried
; out here and now (sys/mpg.asm mpg_service), if the device lock comes free within some us; if not,
; the system thread is woken to do it (mt_kick).  Until 2026-12-18 only the system thread's passes
; did, 0.25-0.5 ms apart: a message and the end of its hold took a pass each, and IRIX's texture
; loads, a message or two each, waited a ms apiece.  (The order of the locks: the device lock, then
; the pipe's, as everywhere.)
MSGS_TRIES      equ 128                           ; looks at the device lock, a PAUSE apart
mt_pipe_msgs:
  call mpg_pending
  test eax, eax
  jz .ret
  cmp dword [g_mt], 0
  je .ret
  push rbx
  sub rsp, 32
  mov ebx, MSGS_TRIES
.try:
  lea rcx, [g_bdl]
  call TryAcquireSRWLockExclusive
  test al, al
  jnz .have
  pause
  dec ebx
  jnz .try
  mov rcx, [mt_kick]
  call SetEvent
  jmp .out
.have:
  cmp dword [g_mt], 0                             ; (the threads have ended meanwhile: ip19_mt_stop)
  je .free
  call mpg_service
.free:
  lea rcx, [g_bdl]
  call ReleaseSRWLockExclusive
.out:
  add rsp, 32
  pop rbx
.ret:
  ret

; ── time ────────────────────────────────────────────────────────────────────────────────────────

; u32 mt_time(): the system thread's, under the device lock, after the ticks: g_time, and the idle
; CPUs' clocks (docs/cpu-threads.md "Time").
;   Some CPU running: g_time = the latest running clock (never backwards); each idle CPU's clock
;     moves up to the slowest running one's, as the one-thread loop kept them together.
;   Every CPU idle, and none waking (no wake bit, no posted pins): g_time and every clock move on
;     IDLE_STEP (not past g_limit), and eax = 1: the system loop goes round again at once, so an
;     idle guest's time goes as fast as the ticks can be run, a slice at a time (no 8254 period
;     is two in a slice).  Otherwise eax = 0.
; An idle CPU's clock is written only while its own[] byte is OWN_SYS, taken as OWN_BUSY for the
; write; its thread takes it as OWN_CPU before it runs (take_clock).
;   Once the skew bound is off, a CPU in the boot PROM ends the threads (mt_over; "threads" at the top
; of the file).
; Clobbers rax, rcx, rdx, r8-r11.
mt_time:
  cmp dword [mt_free], 0
  je .clocks
  call in_prom
  jnc .clocks
  mov dword [mt_over], 1
.clocks:
  xor r8, r8                                      ; r8 = the latest running clock
  mov r9, -1                                      ; r9 = the slowest running clock (-1: none)
  xor ecx, ecx
  lea r10, [g_node]
  lea r11, [fxi_idle]
.cpu:
  cmp byte [r11 + rcx], 0
  jne .next
  mov rax, [r10 + rcx*8]
  mov rax, [rax + node_t.cpu]
  mov rax, [rax + r3k_t.now]
  cmp rax, r9
  cmovb r9, rax
  cmp rax, r8
  cmova r8, rax
.next:
  inc ecx
  cmp ecx, [g_ncpus]
  jb .cpu
  cmp r9, -1
  je .all_idle
  cmp r8, [g_time]
  jbe .follow
  mov [g_time], r8
.follow:
  sub rsp, 8                                      ; (follow calls out: rsp 16-aligned)
  call follow                                     ; idle clocks up to r9
  add rsp, 8
  xor eax, eax
  ret
.all_idle:
  mov rax, [g_fx_ctx]
  cmp dword [rax + fx_ctx_t.wake], 0
  jne .no                                         ; a CPU is waking: let it run first
  xor ecx, ecx
.dirty:
  mov rax, [r10 + rcx*8]
  cmp dword [rax + node_t.pins_dirty], 0
  jne .no
  inc ecx
  cmp ecx, [g_ncpus]
  jb .dirty
  mov r9, [g_time]
  add r9, [idle_step]
  cmp r9, [g_limit]
  cmova r9, [g_limit]
  cmp r9, [g_time]
  jbe .no
  mov [g_time], r9
  sub rsp, 8
  call follow
  add rsp, 8
  mov eax, 1
  ret
.no:
  xor eax, eax
  ret

; follow(r9 = a clock): every CPU whose clock is the system's (idle) and behind r9 moves up to it,
; IDLE_STEP at a time, its node ticked between steps (node_tick: its 8254 latches one interrupt
; per catch-up, so a longer step would merge two of IRIX's 10 ms ticks).  A CPU stops at the
; step where its node posts it pins (pins_dirty): it wakes there.  The cycles skipped count as
; bubbles, as the one-thread loop's idle quanta did.  A busy CPU on the page JIT can run 1 G
; instructions a second (SPEC's alvinn, 2026-11-08): one system pass is then 10 ms and more of
; its clock, and moving CPU 0 there in one step lost the guest's time of day (espresso's 74 s
; read 17.6).  Clobbers rax, rcx, rdx, r8-r11.
SR_CLOCKS               equ 1 | 1 << 12 | 1 << 14  ; Status: IEc, and IM for PIN2 and PIN4
%macro TICK_DUE 3                                 ; (node, r3k_t, label): to the label when a timer's
  test dword [%1 + node_t.isrc], ISRC_TIM0 | ISRC_TIM1  ; interrupt waits to be taken: moved past
  jz %%no                                         ; the next one, the CPU would count one for both.
  mov eax, [%2 + r3k_t.cop0 + R3K_C0_STATUS * 4]  ; (By Status, not int_req: pins that another
  not eax                                         ; thread has posted may not have reached the core.)
  test eax, SR_CLOCKS                             ; Clobbers eax
  jz %3
%%no:
%endmacro

follow:
  push rbx
  push rsi
  push rdi
  push r12
  sub rsp, 40
  mov r12, r9                                     ; r12 = the clock
  xor ebx, ebx
.cpu:
  lea rcx, [own]
  mov edx, OWN_BUSY
  mov eax, OWN_SYS
  lock cmpxchg [rcx + rbx], dl
  jne .next                                       ; (its thread's)
  lea rax, [g_node]
  mov rsi, [rax + rbx*8]                          ; rsi = its node
  mov rdi, [rsi + node_t.cpu]                     ; rdi = its r3k_t
  mov r8d, [rsi + node_t.pins]
  mov [rsp + 32], r8d                             ; its pins as the follow starts
.step:
  cmp dword [rsi + node_t.pins_dirty], 0
  jne .give                                       ; (waking: it runs from here)
  mov eax, [rsi + node_t.pins]                    ; its pins changed (posted, maybe already taken
  cmp eax, [rsp + 32]                             ; by its thread: pins_dirty alone missed those,
  jne .give                                       ; found 2026-11-08), or it is no longer idle
  lea rax, [fxi_idle]
  cmp byte [rax + rbx], 0
  je .give
  TICK_DUE rsi, rdi, .give
  mov rdx, r12
  sub rdx, [rdi + r3k_t.now]
  jbe .give
  mov eax, [idle_step]
  cmp rdx, rax
  cmova rdx, rax
  add [rdi + r3k_t.now], rdx
  add [rdi + r3k_t.stat_bubble], rdx
  cmp r12, [rdi + r3k_t.now]
  jbe .give                                       ; (the last step's tick is the next pass's)
  mov rcx, rsi
  call node_tick
  jmp .step
.give:
  lea rcx, [own]
  mov byte [rcx + rbx], OWN_SYS
.next:
  inc ebx
  cmp ebx, [g_ncpus]
  jb .cpu
  add rsp, 40
  pop r12
  pop rdi
  pop rsi
  pop rbx
  ret

; take_clock (cpu_thread's, r12 = the CPU): own[r12] from OWN_SYS to OWN_CPU, waiting out a write
; by mt_time (a few instructions, under OWN_BUSY).  Clobbers rax, rcx, rdx.
take_clock:
  lea rdx, [own]
  mov ecx, OWN_CPU
.try:
  mov eax, OWN_SYS
  lock cmpxchg [rdx + r12], cl
  je .ret
  pause
  jmp .try
.ret:
  ret

; wake_clock (cpu_thread's, after take_clock: rbx = its node, r12 = the CPU, rsi = its r3k_t): a CPU
; waking from idle starts no further behind the others than a running CPU can be.  While it was
; idle its clock was the system thread's, moved up to the slowest running clock once a system pass
; (follow), so it wakes as far behind as the last pass was long: often more than 5 ms of guest time
; under SPECrate and three demos, the busy CPUs running at 3-4 times real time (measured 2026-11-08).
; Behind everyone, it is the floor, and every other CPU waits at Skew until it catches up -
; wherever those CPUs are.  Real CPUs don't stop for a CPU leaving its idle loop.  In IRIX's
; RealityEngine driver (venice.o, base 5.3 and patch 918 alike) the DEACT interrupt wakes the
; context's waiter (vsema) a few instructions before it cancels the deactivation's watchdog
; (untimeout of state + 0x174, then zeroes it).  The waiter's CPU woke 60 000 to 140 000 cycles
; behind the handler's, the handler's CPU waited at Skew between those instructions, and the
; waiter's process re-activated and deactivated its context meanwhile: the handler cancelled the
; new watchdog, the old one fired 60 s later and killed X (or, its context gone, faulted in
; interrupt context: every -M hang of 2026-11-08; sys/irixfix.asm fixes the driver too, in memory).
; So the clock moves up to the floor of the others now, as follow moves it: IDLE_STEP at a time,
; its node ticked between steps (under the device lock; the pins go straight to its core, this
; being its thread), stopping where its pins change - there its interrupt is due, and with one
; pending a longer move could pass the next of IRIX's 10 ms ticks and merge them.  So with a tick
; due already, which is what it mostly wakes for, it doesn't move at all (until 2026-12-19 it did:
; with one CPU computing on cycle time, some 25 times as fast as the host's time goes, IRIX's clock
; counted one tick of three or four).  Once the tick is taken it comes here again: from the loop if
; it goes on running (.behind), or before it gives its clock up, so that it takes all that it missed
; one after another and not one a system pass.  The first version moved at most one IDLE_STEP,
; unticked: CPUs woke 5 ms and more behind, still the floor.
; The last step's tick is cpu_thread's (its r13).  The cycles count as bubbles, as follow's do.
; Clobbers rax, rcx, rdx, r8-r11.
wake_clock:
  push rdi
  sub rsp, 48                                     ; [rsp + 32] its pins as the catch-up starts
  call floor
  cmp rax, -1
  je .ret                                         ; (no other CPU runs: follow keeps it)
  mov rdi, rax                                    ; rdi = where it goes
  cmp rdi, [rsi + r3k_t.now]
  jbe .ret
  call mt_lock
  mov eax, [rsi + r3k_t.int_pins]
  mov [rsp + 32], eax
.step:
  TICK_DUE rbx, rsi, .done
  mov rdx, rdi
  sub rdx, [rsi + r3k_t.now]
  jbe .done
  mov eax, [idle_step]
  cmp rdx, rax
  cmova rdx, rax
  add [rsi + r3k_t.now], rdx
  add [rsi + r3k_t.stat_bubble], rdx
  cmp rdi, [rsi + r3k_t.now]
  jbe .done                                       ; (the last step's tick is cpu_thread's)
  mov rcx, rbx
  call node_tick
  mov eax, [rsi + r3k_t.int_pins]
  cmp eax, [rsp + 32]
  je .step                                        ; (its interrupt is due here: it runs from here)
.done:
  call mt_unlock
.ret:
  add rsp, 48
  pop rdi
  ret

; u64 floor() (cpu_thread's, r12 = its CPU): rax = the slowest clock among the other CPUs that are
; running (not idle); -1 if none is.  (Leaving its own out changes nothing for Skew - its own clock
; is never past itself - and gives wake_clock the others'.)  The other threads' clocks are read as
; they are: a stale one is older, so the floor is only ever lower than the truth.  Clobbers rcx,
; rdx, r8, r9.
floor:
  mov rax, -1
  xor ecx, ecx
  lea r8, [g_node]
  lea r9, [fxi_idle]
.cpu:
  cmp ecx, r12d
  je .next
  cmp byte [r9 + rcx], 0
  jne .next
  mov rdx, [r8 + rcx*8]
  mov rdx, [rdx + node_t.cpu]
  mov rdx, [rdx + r3k_t.now]
  cmp rdx, rax
  cmovb rax, rdx
.next:
  inc ecx
  cmp ecx, [g_ncpus]
  jb .cpu
  ret

; ── the CPU threads ─────────────────────────────────────────────────────────────────────────────

; u64 mt_give(u64 from rcx): a CPU's thread, on either board, gives way to whoever waits for its processor
; ("Busy hosts" below), but not before `from`, a time of the host's counter; rax = `from` for the next time.
; It is 0, but when the thread has its processor back only after GIVE_LONG, longer than B2R's own threads
; keep one, another program computes there, and Windows lets that have the processor for 15 to 30 ms each
; time it is offered: then the thread keeps it GIVE_SHARE times as long as it was away.  Until 2026-12-27 a
; CPU had 1 ms in 16 to 31 so, and beside a program on each of the host's processors IRIX 6.5.22 hadn't
; started on an Onyx with two R10000s after 110 s, which takes 28 alone.  (Windows shares the processor out
; without being asked: half and half.)  Clobbers the volatile registers.
GIVE_LONG_SHIFT equ 7                             ; the host counter's ticks a second >> this: 8 ms
GIVE_SHARE      equ 8
mt_give:
  push rbx
  sub rsp, 48
  mov rbx, rcx
  lea rcx, [rsp + 32]
  call QueryPerformanceCounter
  mov rax, rbx
  cmp [rsp + 32], rax
  jb .ret
  call SwitchToThread
  lea rcx, [rsp + 40]
  call QueryPerformanceCounter
  mov rax, [rsp + 40]
  mov rcx, rax
  sub rcx, [rsp + 32]                             ; how long it was away
  mov rdx, [qpc_freq]
  shr rdx, GIVE_LONG_SHIFT
  imul r8, rcx, GIVE_SHARE
  add r8, rax
  xor eax, eax
  cmp rcx, rdx
  cmova rax, r8
.ret:
  add rsp, 48
  pop rbx
  ret

; DWORD cpu_thread(u64 cpu rcx): runs CPU rcx until g_mt_stop.  Per pass:
;   the stop; a flush asked for (the barrier); posted pins to the core; then
;   idle (fxi_skip): wait for its event, look at its lines again (fxi_recheck); mt_time moves its
;   clock;
;   running: take its clock back (take_clock), give it up again when fxi_after finds it idle;
;   held (g_limit): wait;
;   ahead (MT_SKEW past floor): let other threads run, look again;
;   else a quantum (r3k_fx_run); its own node's tick if IDLE_STEP of its clock has passed since
;   the last (the system thread's pass can be 10 ms and more of a busy CPU's clock, and its 8254
;   latches one interrupt per catch-up: a busy CPU 0 lost the guest's time of day, espresso's
;   74 s read 38, 2026-11-08); then fxi_after (which may probe it).
;
; Busy hosts.  Windows lets a thread that computes have its processor for some 15 to 30 ms when
; others wait for one.  With 8 CPUs computing on the 8 processors of mt_place the system thread got
; one every 10 ms: the clock's CPU lost 6 of 10 of its ticks, so IRIX's time of day went at 0.4 of
; the host's, and a disk read took 5 ms instead of 0.1 (2026-12-18).  So the system thread, which has
; the devices, goes before the CPUs' threads (its priority: mt_start), and a CPU's thread gives way
; every GIVE_WAY to whoever waits for this processor: some 0.2 us when nobody does; less often while
; that is another program (mt_give).  (The Onyx's threads the same: sys/ip19.asm ct_thread.)
cpu_thread:
  push rbx
  push rsi
  push rdi
  push r12
  push r13
  sub rsp, 80
  mov r12d, ecx                                   ; r12 = the CPU's number
  lea rax, [g_node]
  mov rbx, [rax + r12*8]                          ; rbx = its node
  mov rsi, [rbx + node_t.cpu]                     ; rsi = its r3k_t
  xor r13d, r13d                                  ; r13 = its clock at its next own tick
  imul edi, r12d, MT_SIZE                         ; rdi = its pstat counters (MT_*); [rsp + 72]
  lea rax, [g_ps + MT_BASE]                       ; a stage's start, [rsp + 64] when it last gave
  add rdi, rax                                    ; way, [rsp + 56] from when it may (mt_give)
  mov qword [rsp + 64], 0
  mov qword [rsp + 56], 0
.loop:
  cmp dword [g_mt_stop], 0
  jne .exit
  mov rax, [g_fx_ctx]
  cmp dword [rax + fx_ctx_t.flush_req], 0
  je .noflush
  PS_TSC
  mov [rsp + 72], rax
  call barrier
  PS_TSC
  sub rax, [rsp + 72]
  add [rdi + MT_BAR], rax
  jmp .loop
.noflush:
  mov rcx, rbx
  call mt_pins
  mov ecx, r12d
  call fxi_skip
  test eax, eax
  jnz .idle
  lea rax, [own]                                  ; it runs: its clock is its thread's
  cmp byte [rax + r12], OWN_CPU
  je .owned
  call take_clock                                 ; (a locked instruction: the fence mt_nap asks for)
  cmp dword [mt_napping], 0                       ; the system thread naps: it goes round at once, the
  je .awake                                       ; device clock with it; one kick a nap
  xor eax, eax
  xchg eax, [mt_napping]
  test eax, eax
  jz .awake
  mov rcx, [mt_kick]
  call SetEvent
.awake:
  cmp dword [mt_free], 0
  jne .owned
  call wake_clock                                 ; (up to the others: see there)
.owned:
  mov rax, [rsi + r3k_t.now]
  cmp rax, [g_limit]
  jae .held
  cmp dword [mt_free], 0
  jne .run
  call floor                                      ; MT_SKEW past the slowest running CPU: wait
  cmp rax, -1
  je .run                                         ; (the only one running)
  mov rdx, rax                                    ; a running CPU is behind the others by MT_SKEW and
  sub rdx, [rsi + r3k_t.now]                      ; a quantum at most, unless it woke with a tick due
  mov rcx, [mt_skew]                              ; (wake_clock): that taken, it comes up to them
  shl rcx, 2
  cmp rdx, rcx
  jg .behind
  add rax, [mt_skew]
  cmp [rsi + r3k_t.now], rax
  jae .ahead
.run:
  PS_TSC
  mov [rsp + 72], rax
  mov rcx, rsi
  mov edx, [quantum]
  call r3k_fx_run
  call gat_give                                   ; (what it stored for the graphics)
  PS_TSC
  mov rcx, rax
  sub rax, [rsp + 72]
  add [rdi + MT_RUN], rax
  inc qword [rdi + MT_RUNS]
  sub rcx, [rsp + 64]
  cmp rcx, GIVE_WAY
  jb .stay
  add [rsp + 64], rcx
  mov rcx, [rsp + 56]
  call mt_give
  mov [rsp + 56], rax
.stay:
  mov rax, [rsi + r3k_t.now]                      ; its own node's tick, every IDLE_STEP of its
  cmp rax, r13                                    ; clock (as follow ticks an idle one's)
  jb .ticked
  add rax, [idle_step]
  mov r13, rax
  PS_TSC
  mov [rsp + 72], rax
  call mt_lock
  mov rcx, rbx
  call node_tick                                  ; (pins: straight to the core, its own thread)
  call mt_unlock
  PS_TSC
  sub rax, [rsp + 72]
  add [rdi + MT_TICK], rax
.ticked:
  CPU_HOLD
  mov ecx, r12d
  call fxi_after
  lea rax, [fxi_idle]
  cmp byte [rax + r12], 0
  je .loop
  cmp dword [mt_free], 0
  jne .give
  call wake_clock                                 ; (still behind the others: to its next tick)
.give:
  lea rax, [own]                                  ; it went idle: its clock is the system's now
  mov byte [rax + r12], OWN_SYS                   ; (after every write of it: x86 keeps the order)
  jmp .loop
.held:
  PS_TSC
  mov [rsp + 72], rax
  call held_wait
  PS_TSC
  sub rax, [rsp + 72]
  add [rdi + MT_IDLE], rax
  jmp .loop
.behind:                                          ; (not while it has the clocks' interrupts masked, in
  mov eax, [rsi + r3k_t.cop0 + R3K_C0_STATUS * 4] ; the tick's own handler: the next one would wait there
  not eax                                         ; and be moved past)
  test eax, SR_CLOCKS
  jnz .run
  call wake_clock
  jmp .run
.ahead:                                           ; (the slowest is running: it catches up soon)
  PS_TSC
  mov [rsp + 72], rax
  call SwitchToThread
  PS_TSC
  sub rax, [rsp + 72]
  add [rdi + MT_AHEAD], rax
  jmp .loop
.idle:                                            ; (mt_time moves its clock)
  PS_TSC
  mov [rsp + 72], rax
  mov rcx, [rbx + node_t.event]
  mov edx, IDLE_MS
  call WaitForSingleObject
  PS_TSC
  sub rax, [rsp + 72]
  add [rdi + MT_IDLE], rax
  mov ecx, r12d
  call fxi_recheck
  jmp .loop
.exit:
  xor eax, eax
  add rsp, 80
  pop r13
  pop r12
  pop rdi
  pop rsi
  pop rbx
  ret

; held_wait (cpu_thread's: r12 = the CPU, rbx = its node), at g_limit: until the thread's event or
; HELD_WAIT.  Clobbers the volatile registers.
held_wait:
  sub rsp, 72                                     ; [rsp + 48] the due time, [rsp + 56] the handles
  lea rax, [timers]
  mov rcx, [rax + r12*8]
  mov qword [rsp + 48], -HELD_WAIT
  lea rdx, [rsp + 48]
  xor r8d, r8d
  xor r9d, r9d
  mov qword [rsp + 32], 0
  mov dword [rsp + 40], 0
  call SetWaitableTimer
  mov rax, [rbx + node_t.event]
  mov [rsp + 56], rax
  lea rax, [timers]
  mov rax, [rax + r12*8]
  mov [rsp + 64], rax
  mov ecx, 2
  lea rdx, [rsp + 56]
  xor r8d, r8d                                    ; any one
  mov r9d, 100                                    ; (ms: never for long, whatever happens)
  call WaitForMultipleObjects
  add rsp, 72
  ret

; barrier (cpu_thread's, between quanta, flush_req set; r12 = the CPU, rbx = its node): every CPU
; thread arrives, and the first calls the others (their events: the idle ones wait for those).  The
; last takes the device lock (r3k_fx_written reads the pages too), flushes (r3k_fx_flush), lets the next
; round begin and calls the others again; each goes on once its round is done.  flush_req is cleared
; before the flush: what is asked for from then on is the next round's, and that can't be done until
; every thread has left this one and come again.  Rounds and counts share one qword (bar_word), so
; that an arrival can't land in a finished round.  Every thread runs CPUID on its way out: the JIT's
; memory is written again after a flush (cross-modifying code).  The stop ends every wait.
;   They sleep while they wait, after BAR_SPIN.  Until 2026-12-19 they spun, giving way only to
; threads waiting for the same core of the host: with eight CPUs on an L3's eight cores and the
; system thread going round for a disk there was no core left for the last one to arrive, and the
; machine stood still for 10 ms and more; CPU 0 missed clock ticks by it.
; Clobbers the volatile registers.
barrier:
  push rbx
  push r13
  push r14
  sub rsp, 32
.arrive:
  mov rax, [bar_word]
  lea r8, [rax + 1]
  lock cmpxchg [bar_word], r8
  jne .arrive
  mov r13, rax
  shr r13, 32                                     ; r13d = this round
  inc eax                                         ; (the CPUs arrived)
  cmp eax, [g_ncpus]
  je .flush
  cmp eax, 1
  jne .wait
  call call_cpus
.wait:
  mov r14d, BAR_SPIN
.spin:
  lea eax, [r13 + 1]
  cmp [bar_done], eax
  je .leave
  pause
  dec r14d
  jnz .spin
.sleep:
  cmp dword [g_mt_stop], 0
  jne .leave
  mov rcx, [rbx + node_t.event]                   ; (set by what came before too: then it looks and
  mov edx, IDLE_MS                                ; sleeps again)
  call WaitForSingleObject
  lea eax, [r13 + 1]
  cmp [bar_done], eax
  jne .sleep
.leave:
  xor eax, eax
  cpuid                                           ; (serialising; clobbers rbx, saved above)
  add rsp, 32
  pop r14
  pop r13
  pop rbx
  ret
.flush:
  call mt_lock
  mov rcx, [g_fx_ctx]
  mov dword [rcx + fx_ctx_t.flush_req], 0
  call r3k_fx_flush
  call mt_unlock
  lea eax, [r13 + 1]
  mov edx, eax
  shl rdx, 32
  mov [bar_word], rdx                             ; the next round, nobody there yet
  mov [bar_done], eax
  call call_cpus
  jmp .leave

; call_cpus (barrier's, r12 = the CPU): every other CPU thread's event.  Clobbers the volatile
; registers.
call_cpus:
  push rsi
  sub rsp, 32
  xor esi, esi
.cpu:
  cmp esi, r12d
  je .next
  lea rax, [g_node]
  mov rax, [rax + rsi*8]
  mov rcx, [rax + node_t.event]
  call SetEvent
.next:
  inc esi
  cmp esi, [g_ncpus]
  jb .cpu
  add rsp, 32
  pop rsi
  ret

; ── placement ───────────────────────────────────────────────────────────────────────────────────
;
; Which of the host's logical processors the process may run on: the CPUs' threads, the system
; thread, the pipe threads, the driver's.  Left alone, Windows often puts two busy threads on the
; two logical processors of one core while other cores stand idle, and each gets some two thirds of
; a core then.  Measured on Ty's Ryzen 9 9950X3D, 16 cores with an L3 for each 8
; (docs/perf-ledger.md):
;   - One logical processor per core.  The 3D load with -H ran 130 swaps a second held to one
;     logical processor of each core of one L3 (mask 0x5555, or 0x55550000 on the other), against
;     101 unheld and 99 held to both of each core's (0xffff); -M ran 110 against 100 (2026-11-09).
;     On the Onyx 4, 8, 12 and 16 CPUs that only compute did 2.7, 5.3, 7.7 and 10.2 times what one
;     does, and held to one logical processor of each of the 16 cores 3.9, 7.6, 11.4 and 14.5
;     times; unheld, a look at the host's processors found both of four cores' busy and ten cores
;     idle.  From 17 on they are better off with all 32: 23 did 13.2 times against 7 to 10, and
;     14.6 with the threads held apart as below (2026-12-19).
;   - One L3.  The Power Series' CPUs share lines with each other and with the system thread at
;     every quantum (g_time, own[], the device lock, the fast core's context, guest RAM), and a line
;     that moves between two of the host's L3s costs several times one that stays in an L3.
;     Windows put the threads across both CCDs or kept them on one as it saw fit: SPECrate x4 took
;     84.5 host s one day and 60.7 the day before.  On either CCD alone (96 MB L3 or 32 MB) it took
;     57.2-57.8 s, so the cache's size doesn't matter; sharing one does (2026-11-09).  A game on the
;     Onyx, with one busy CPU and with four, ran the same on one L3's cores and on all.
; So there are levels: one logical processor of each core of the largest L3, and then all of those
; cores' (mt_place: for -H, and for the Power Series' threads, 8 CPUs at most); or one of each core of
; the largest L3, one of every core's, and all (mt_place_cores: the Onyx's).  The threads are on the
; first level that has as many logical processors as threads are busy, or else on the last
; (mt_place_for).  Busy are the CPUs that run, a pipe's thread with work, and the system thread while it
; goes round for a device without a wait.  It comes before the CPUs' threads, so one that it has pushed
; off its core gets none until it waits again, or another CPU stops.  With 8 CPUs computing on 8 cores
; and a disk read in a loop, CPU 0 stood still for 10 ms and more at a time and lost clock ticks
; (2026-12-19).
;   The Onyx began with every core until 2026-12-19, as a game with one busy CPU or four ran the same on
; one L3's cores as on all.  Since its drawing commands come in runs it doesn't: the busy CPU and the
; pipe's thread hand each other megabytes a frame.  Its frames' work took 13.2 ms on the 96 MB L3's
; cores, 13.7 on the other L3's and 13.7 on all 16 (five rounds each, in turn).
;   On the last level each CPU's thread is held to one core's, so that two share a core only
; when every core has one (place_apart): 17 CPUs with a piece of work each took 5.9 to 6.1 ms for one
; of 5.0 ms with fixed cores, and 7.8 where Windows put them.  If there are more busy threads than
; logical processors even so, the system thread waits between its rounds whatever a device does
; (mt_tight, host/b2r.asm).
;   Nothing is done if the process's mask isn't the system's at first (the user's own affinity:
; start /affinity, tools/perf's PERF_AFFINITY), and no more once somebody else has changed it (the
; Task Manager, tools/perf/affinity.ps1).  Processor group 0 only.
PLACE_BUF   equ 16384
REL_CORE    equ 0                                 ; RelationProcessorCore
REL_CACHE   equ 2                                 ; RelationCache
REL_ALL     equ 0xffff
PLACE_L3    equ 0                                 ; place_mask's: one a core of the largest L3's,
PLACE_L3ALL equ 1                                 ; all of them (if they are too few: PLACE_WIDE);
PLACE_CORES equ 2                                 ; one a core,
PLACE_WIDE  equ 3                                 ; all
PLACE_END   equ 0xff                              ; (place_levels)
PLACE_LEAST equ PS_CPUS + 2                       ; (PLACE_L3ALL's too few)
; TSC ticks, of some 4 a ns:
PLACE_UP    equ 4000000                           ; more busy threads than the level has room for, so
                                                  ; long (1 ms): a wider one
PLACE_DOWN  equ 80000000                          ; room for them on a narrower one, so long (20 ms)
PLACE_APART equ 8                                 ; passes: two that share a core although one is free
section .bss
alignb 64
place_buf_ptr: array PLACE_BUF                    ; SYSTEM_LOGICAL_PROCESSOR_INFORMATION_EX records
place_mask: resq 4                                ; logical processors: PLACE_*
place_set:  resq 1                                ; the process's mask, as it was set last
place_from: resq 1                                ; since when the threads ask for a wider level, or
                                                  ; for a narrower one; 0: they don't
place_lev:  resq 4                                ; the levels, the narrowest first: {u32 PLACE_*, u32
                                                  ; its logical processors: so many busy threads fit}
place_n:    resd 1                                ; how many
place_at:   resd 1                                ; the one that the threads are on
place_ask:  resd 1                                ; the widest that they have asked for since place_from
place_core: resq 64                               ; each core's logical processors, PLACE_L3ALL's first
place_cores: resd 1                               ; the cores
place_span: resd 1                                ; the last level's: the first of place_core
place_lps:  resd 1                                ; the logical processors that they can have at most
mt_tight:   resd 1                                ; 1: more threads are busy than that (mt_place_for)
place_state: resd 1                               ; 0: not looked yet; 1: the masks are known; 2: no
                                                  ; choice, or not ours
place_moves: resd 1                               ; how often the mask or a thread's has changed
place_size: resd 1                                ; the largest L3, bytes
place_busy: resb 64                               ; by core: the CPUs that run on it (place_apart)
place_on:   resb 32                               ; by CPU: the core its thread is held to
place_with: resb 32                               ; by CPU: passes that it has shared it for nothing
section .rdata
s_place5:   db " are busy, all", 0
section .text
; place_look(): the masks, once (place_state).  The largest L3 is one with two or more of the
; process's logical processors.
place_look:
  push rbx
  push rsi
  push rdi
  push r12
  push r13
  sub rsp, 64                                     ; [32] process mask [40] system mask [48] length
  cmp dword [place_state], 0
  jne .out
  mov dword [place_state], 2
  mov dword [place_lps], 64                       ; (not known: enough)
  call GetCurrentProcess
  mov rcx, rax
  lea rdx, [rsp + 32]
  lea r8, [rsp + 40]
  call GetProcessAffinityMask
  test eax, eax
  jz .out
  mov rax, [rsp + 32]
  popcnt rcx, rax
  mov [place_lps], ecx
  cmp rax, [rsp + 40]
  jne .out                                        ; the user's own affinity: theirs
  mov dword [rsp + 48], PLACE_BUF
  mov ecx, REL_ALL
  mov rdx, [place_buf_ptr]
  lea r8, [rsp + 48]
  call GetLogicalProcessorInformationEx
  test eax, eax
  jz .out
  mov rsi, [place_buf_ptr]
  mov edi, [rsp + 48]
  add rdi, rsi                                    ; rdi = the records' end
  xor r12d, r12d                                  ; r12 = the largest L3's logical processors,
  xor r13d, r13d                                  ; r13 = the lowest of each core's
  lea rbx, [place_core]
.record:
  cmp rsi, rdi
  jae .masks
  mov eax, [rsi]                                  ; .Relationship
  cmp eax, REL_CORE
  je .core
  cmp eax, REL_CACHE
  jne .next
  cmp byte [rsi + 8], 3                           ; CACHE_RELATIONSHIP.Level
  jne .next
  cmp word [rsi + 48], 0                          ; .GroupMask.Group
  jne .next
  mov rax, [rsi + 40]                             ; .GroupMask.Mask
  and rax, [rsp + 32]
  popcnt rcx, rax
  cmp ecx, 2
  jb .next
  mov edx, [rsi + 12]                             ; .CacheSize
  cmp edx, [place_size]
  jbe .next
  mov [place_size], edx
  mov r12, rax
  jmp .next
.core:
  cmp word [rsi + 40], 0                          ; PROCESSOR_RELATIONSHIP.GroupMask[0].Group
  jne .next
  mov rax, [rsi + 32]                             ; .GroupMask[0].Mask
  and rax, [rsp + 32]
  jz .next
  mov [rbx], rax                                  ; (64 at most: each has a bit of the mask's)
  add rbx, 8
  blsi rax, rax
  or r13, rax
.next:
  mov eax, [rsi + 4]                              ; .Size
  add rsi, rax
  jmp .record
.masks:
  mov rax, [rsp + 32]
  mov [place_mask + 8*PLACE_WIDE], rax
  mov [place_set], rax
  mov [place_mask + 8*PLACE_CORES], r13
  popcnt rcx, r13
  mov [place_cores], ecx
  mov rcx, r12
  popcnt rdx, r12
  cmp edx, PLACE_LEAST
  cmovb rcx, rax
  mov [place_mask + 8*PLACE_L3ALL], rcx
  lea rdi, [place_core]                           ; its cores to the front
  mov rsi, rdi
.sort:
  cmp rsi, rbx
  jae .sorted
  mov rdx, [rsi]
  test rdx, rcx
  jz .sort_next
  mov r8, [rdi]
  mov [rdi], rdx
  mov [rsi], r8
  add rdi, 8
.sort_next:
  add rsi, 8
  jmp .sort
.sorted:
  and r12, r13
  cmovz r12, r13                                  ; (no L3 that it can tell)
  mov [place_mask + 8*PLACE_L3], r12
  test r13, r13
  jz .out
  cmp r12, rax
  je .out                                         ; (a logical processor a core, one L3: no choice)
  mov dword [place_state], 1
.out:
  add rsp, 64
  pop r13
  pop r12
  pop rdi
  pop rsi
  pop rbx
  ret

; u32 place_to(u32 which ecx): the process onto the logical processors of PLACE_* (all its threads).
; 1: it is there now; 0: it isn't ours to place, or it was there.
place_to:
  push rbx
  push rsi
  sub rsp, 56                                     ; [32] process mask [40] system mask [48] the new one
  mov ebx, ecx
  mov qword [place_from], 0
  cmp dword [place_state], 1
  jne .no
  lea rdx, [place_mask]
  mov rdx, [rdx + rcx*8]
  cmp rdx, [place_set]
  je .no
  mov [rsp + 48], rdx
  call GetCurrentProcess
  mov rsi, rax
  mov rcx, rax
  lea rdx, [rsp + 32]
  lea r8, [rsp + 40]
  call GetProcessAffinityMask
  test eax, eax
  jz .theirs
  mov rax, [rsp + 32]
  cmp rax, [place_set]
  jne .theirs
  mov rcx, rsi
  mov rdx, [rsp + 48]
  call SetProcessAffinityMask
  test eax, eax
  jz .theirs
  mov rax, [rsp + 48]
  mov [place_set], rax
  inc dword [place_moves]
  mov eax, 1
  jmp .out
.theirs:
  mov dword [place_state], 2
.no:
  xor eax, eax
.out:
  add rsp, 56
  pop rsi
  pop rbx
  ret

; place_levels(u32 levels ecx): mt_place_for's from now on, the narrowest first: PLACE_*, a byte each, then
; PLACE_END.  (One that has the same logical processors as the one before it is left out.)  The process
; goes onto the first.  As place_to.
place_levels:
  lea r8, [place_mask]
  lea r9, [place_lev]
  xor eax, eax
  xor r10d, r10d                                  ; r10 = the last one's mask
.level:
  movzx edx, cl
  cmp edx, PLACE_END
  je .have
  shr ecx, 8
  mov r11, [r8 + rdx*8]
  cmp r11, r10
  je .level
  mov r10, r11
  popcnt r11, r11
  mov [r9 + rax*8], edx
  mov [r9 + rax*8 + 4], r11d
  inc eax
  jmp .level
.have:
  mov [place_n], eax
  mov dword [place_at], 0
  popcnt rdx, r10
  and r10, [r8 + 8*PLACE_CORES]
  popcnt r10, r10
  mov [place_span], r10d
  mov ecx, [r9]
  cmp dword [place_state], 1
  jne place_to
  mov [place_lps], edx
  jmp place_to

; mt_place(): one logical processor of each core of the largest L3: before the pipe's thread starts
; (host/b2r.asm), before the Power Series' CPU threads do, and when the Onyx's have ended.
mt_place:
  sub rsp, 40
  call place_look
  mov ecx, PLACE_L3 | PLACE_L3ALL << 8 | PLACE_END << 16
  call place_levels
  test eax, eax
  jz .out
  call place_log
  call log_nl
.out:
  add rsp, 40
  ret
place_log:                                        ; (the first level: its L3 and its mask)
  sub rsp, 40
  mov ecx, [place_size]
  shr ecx, 20
  mov r8, [place_mask + 8*PLACE_L3]
  LOG "b2r: threads on one L3 (", DEC ecx, " MB), one logical processor per core: mask ", HEX64 r8
  add rsp, 40
  ret

; mt_place_cores(): the same, then one logical processor of every core, then all: before the Onyx's CPU
; threads start
mt_place_cores:
  sub rsp, 40
  call place_look
  mov ecx, PLACE_L3 | PLACE_CORES << 8 | PLACE_WIDE << 16 | PLACE_END << 24
  call place_levels
  mov dword [place_moves], 0
  cmp dword [place_state], 1
  jne .out
  call place_log
  mov dword [rsp + 32], 0                         ; the next level
.level:
  mov eax, [rsp + 32]
  inc eax
  mov [rsp + 32], eax
  cmp eax, [place_n]
  jae .logged
  mov eax, [rsp + 32]
  lea rdx, [place_lev]
  mov ecx, [rdx + rax*8 - 8 + 4]
  LOG "; while more than ", DEC ecx
  mov eax, [rsp + 32]
  lea rdx, [place_lev]
  cmp dword [rdx + rax*8], PLACE_CORES
  lea rcx, [s_place5]
  jne .all
  mov rcx, [place_mask + 8*PLACE_CORES]
  LOG " are busy, one of every core's: mask ", HEX64 rcx
  jmp .level
.all:
  call log_str
  jmp .level
.logged:
  call log_nl
.out:
  add rsp, 40
  ret

; void mt_places(u32 others ecx): the Power Series' mt_place_for, each pass
mt_places:
  mov r8d, ecx
  vmovq xmm0, [fxi_idle]
  vpxor xmm1, xmm1, xmm1
  vpcmpeqb xmm0, xmm0, xmm1                       ; (0: it runs)
  vpmovmskb ecx, xmm0
  mov eax, [g_ncpus]
  bzhi ecx, ecx, eax
  lea rdx, [threads]

; void mt_place_for(u32 running ecx, u64 *threads rdx, u32 others r8d): from the system thread, each
; pass: the CPUs that run on their threads, a bit each; every CPU's thread; and how many threads are
; busy besides (host/b2r.asm busy_others)
mt_place_for:
  popcnt eax, ecx
  add eax, r8d
  xor r9d, r9d
  cmp [place_lps], eax
  setb r9b
  mov [mt_tight], r9d
  xor r9d, 1
  mov [g_pipe_spare], r9d                         ; (the pipes' threads: gfx/pipe.asm pipe_thread)
  cmp dword [place_state], 1
  jne .ret
  mov r10d, [place_n]
  dec r10d                                        ; r10 = the last level
  jle .ret                                        ; (there is one)
  lea r11, [place_lev]
  xor r9d, r9d                                    ; r9 = the first that has room for them, or the last
.fit:
  cmp eax, [r11 + r9*8 + 4]
  jbe .asks
  inc r9d
  cmp r9d, r10d
  jb .fit
.asks:
  mov r8d, [place_at]
  cmp r9d, r8d
  je .fits
  mov r11, rdx
  rdtsc
  shl rdx, 32
  or rax, rdx
  mov rdx, r11                                    ; rax = the time
  mov r11, [place_from]
  test r11, r11
  jz .begin
  sub rax, r11
  mov r11d, [place_ask]
  cmp r9d, r8d
  jb .down
  cmp r11d, r8d
  jb .turned                                      ; (it was for a narrower one)
  cmp r11d, r9d
  cmovb r11d, r9d
  mov [place_ask], r11d
  cmp rax, PLACE_UP
  jae .go
  jmp .stays
.down:
  cmp r11d, r8d
  ja .turned
  cmp r11d, r9d
  cmovb r11d, r9d
  mov [place_ask], r11d
  cmp rax, PLACE_DOWN
  jb .stays
.go:                                              ; to level r11
  mov [place_at], r11d
  cmp r11d, r10d
  je place_wide
  lea rdx, [place_lev]
  mov ecx, [rdx + r11*8]
  jmp place_to
.turned:
  add rax, [place_from]
.begin:
  mov [place_from], rax
  mov [place_ask], r9d
.stays:
  cmp r8d, r10d
  je place_apart
  ret
.fits:
  mov qword [place_from], 0
  jmp .stays
.ret:
  ret

; place_wide(u32 running ecx, u64 *threads rdx, u32 level r11d): onto the last level, and a core for
; every CPU's thread: those that run first, in turn (not if it has a logical processor a core only:
; there is no more room to give, and the host places the threads)
place_wide:
  push rbx
  push rsi
  push rdi
  push r12
  push r13
  sub rsp, 32
  mov ebx, ecx
  mov rdi, rdx
  lea rcx, [place_lev]
  mov ecx, [rcx + r11*8]
  call place_to
  test eax, eax
  jz .out
  mov eax, [place_span]
  cmp eax, [place_lps]
  jae .out
  xor r12d, r12d                                  ; r12 = the next core
  mov r13d, 2                                     ; (twice: those that run, the others)
.kind:
  xor esi, esi
.cpu:
  bt ebx, esi
  jnc .next
  cmp qword [rdi + rsi*8], 0
  je .next
  mov ecx, esi
  mov edx, r12d
  call place_thread
  inc r12d
  cmp r12d, [place_span]
  jb .next
  xor r12d, r12d
.next:
  inc esi
  cmp esi, [g_ncpus]
  jb .cpu
  not ebx
  dec r13d
  jnz .kind
.out:
  add rsp, 32
  pop r13
  pop r12
  pop rdi
  pop rsi
  pop rbx
  ret

; place_thread(u32 cpu ecx, u32 core edx), rdi = the threads: one onto a core's logical processors
place_thread:
  lea rax, [place_on]
  mov [rax + rcx], dl
  mov byte [rax + rcx + place_with - place_on], 0
  mov rcx, [rdi + rcx*8]
  lea rax, [place_core]
  mov rdx, [rax + rdx*8]
  jmp SetThreadAffinityMask

; place_apart(u32 running ecx, u64 *threads rdx): on the last level: a CPU that has shared its core for
; PLACE_APART passes while another core has none goes to that one; one at a time
place_apart:
  mov eax, [place_span]
  cmp eax, [place_lps]
  jae .theirs0
  push rbx
  push rsi
  push rdi
  sub rsp, 48                                     ; [32] process mask [40] system mask
  mov ebx, ecx
  mov rdi, rdx
  lea r8, [place_busy]
  lea r9, [place_on]
  vpxor xmm0, xmm0, xmm0
  vmovdqu [r8], ymm0
  vmovdqu [r8 + 32], ymm0
  mov edx, ebx
.count:
  tzcnt ecx, edx
  jc .counted
  blsr edx, edx
  movzx eax, byte [r9 + rcx]
  inc byte [r8 + rax]
  jmp .count
.counted:
  vzeroupper
  xor edx, edx                                    ; edx = a core that has none
.core:
  cmp byte [r8 + rdx], 0
  je .free
  inc edx
  cmp edx, [place_span]
  jb .core
  jmp .out
.free:
  tzcnt ecx, ebx
  jc .out
  blsr ebx, ebx
  movzx eax, byte [r9 + rcx]
  cmp byte [r8 + rax], 2
  jae .shares
  mov byte [r9 + rcx + place_with - place_on], 0
  jmp .free
.shares:
  inc byte [r9 + rcx + place_with - place_on]
  cmp byte [r9 + rcx + place_with - place_on], PLACE_APART
  jb .free
  mov ebx, ecx
  mov esi, edx
  call GetCurrentProcess                          ; (still ours?)
  mov rcx, rax
  lea rdx, [rsp + 32]
  lea r8, [rsp + 40]
  call GetProcessAffinityMask
  test eax, eax
  jz .theirs
  mov rax, [rsp + 32]
  cmp rax, [place_set]
  jne .theirs
  mov ecx, ebx
  mov edx, esi
  call place_thread
  inc dword [place_moves]
  jmp .out
.theirs:
  mov dword [place_state], 2
.out:
  add rsp, 48
  pop rdi
  pop rsi
  pop rbx
.theirs0:
  ret

; ── start and stop ──────────────────────────────────────────────────────────────────────────────

; u32 mt_ready(): from the main thread, between the one thread's rounds, once the fast core runs: 1: the
; CPUs' threads may begin (mt_start; "threads" at the top of the file).  On the host's time that is once
; every CPU has been idle once since one was last in the boot PROM; then the skew bound is off (mt_free).
; On cycle time, and with -I, which finds no CPU idle, at once, with the bound.
; Clobbers rax, rcx, rdx, r10.
mt_ready:
  mov dword [mt_free], 0
  cmp dword [g_dev_host], 0
  je .now
  cmp dword [g_idle_off], 0
  jne .now
  call in_prom
  jc .prom
  mov rax, [fxi_idle]                             ; (a byte each, 0 or 1)
  or rax, [been_idle]
  mov [been_idle], rax
  popcnt rax, rax
  cmp eax, [g_ncpus]
  jb .no
  mov dword [mt_free], 1
.now:
  mov eax, 1
  ret
.prom:
  mov qword [been_idle], 0
.no:
  xor eax, eax
  ret
%if PS_CPUS > 8
  %error "mt.asm: been_idle and fxi_idle are read as one qword"
%endif

; in_prom(): CF set if a CPU is in the boot PROM.  Clobbers rax, rcx, rdx, r10.
in_prom:
  xor ecx, ecx
  lea r10, [g_node]
.cpu:
  mov rax, [r10 + rcx*8]
  mov rax, [rax + node_t.cpu]
  mov eax, [rax + r3k_t.fetch_pc]
  mov edx, eax
  shr edx, 30                                     ; (kseg0 or kseg1)
  cmp edx, 2
  jne .next
  and eax, 0x1fffffff
  sub eax, PA_PROM
  cmp eax, PA_PROM_WINDOW
  jb .ret
.next:
  inc ecx
  cmp ecx, [g_ncpus]
  jb .cpu
  clc
.ret:
  ret

; void mt_start(u32 quantum ecx): from the main thread, between rounds, once mt_ready says so; that
; thread is the system thread from here on (host/b2r.asm .mt_go).  Each CPU gets
; an event and a timer, the device-locking bus callbacks, and a thread (created suspended, so its
; id is in its node before it can raise anything); the fast core's context goes multi-threaded.
; Returns eax = 0, or -1 if a thread couldn't be made (then nothing has started).  First the
; process goes onto one L3 (mt_place).  The events and timers stay for the next time (mt_back).
mt_start:
  push rbx
  push rsi
  push rdi
  sub rsp, 64
  mov [rsp + 32], ecx
  call mt_place
  mov dword [place_moves], 0
  mov ecx, [rsp + 32]
  mov [quantum], ecx
  mov eax, [g_cpu_hz]                             ; IDLE_STEP and MT_SKEW, of the run's clock
  xor edx, edx
  mov ecx, 200
  div ecx
  mov [idle_step], rax
  mov eax, [g_cpu_hz]
  xor edx, edx
  mov ecx, 10000
  div ecx
  mov [mt_skew], rax
  mov qword [g_limit], -1
  mov dword [g_mt_stop], 0
  mov dword [mt_over], 0
  mov qword [bar_word], 0                         ; (a round that the last stop broke off)
  mov dword [bar_done], 0
  mov dword [mt_napping], 0
  mov rcx, [g_fx_ctx]
  mov edx, 1
  call r3k_fx_threads
  mov rax, [g_fx_ctx]
  lea rcx, [mt_wake]
  mov [rax + fx_ctx_t.wake_fn], rcx
  xor ebx, ebx
.prep:
  lea rax, [g_node]
  mov rsi, [rax + rbx*8]
  cmp qword [rsi + node_t.event], 0
  jne .made
  xor ecx, ecx
  xor edx, edx                                    ; auto-reset
  xor r8d, r8d
  xor r9d, r9d
  call CreateEventA
  mov [rsi + node_t.event], rax
  xor ecx, ecx
  xor edx, edx
  mov r8d, 2                                      ; CREATE_WAITABLE_TIMER_HIGH_RESOLUTION
  mov r9d, 0x1f0003                               ; TIMER_ALL_ACCESS
  call CreateWaitableTimerExW
  lea rcx, [timers]
  mov [rcx + rbx*8], rax
.made:
  mov rdi, [rsi + node_t.cpu]
  lea rax, [mt_bus_read]
  xchg [rdi + r3k_t.bus_read], rax
  mov [one_read], rax
  lea rax, [mt_bus_write]
  xchg [rdi + r3k_t.bus_write], rax
  mov [one_write], rax
  mov rax, [rdi + r3k_t.now]
  cmp rax, [g_time]
  jbe .later
  mov [g_time], rax
.later:
  lea rax, [fxi_idle]                             ; an idle CPU's clock is the system's (own)
  movzx eax, byte [rax + rbx]
  xor eax, 1
  lea rcx, [own]
  mov [rcx + rbx], al
  inc ebx
  cmp ebx, [g_ncpus]
  jb .prep
  cmp qword [mt_kick], 0
  jne .kick
  xor ecx, ecx
  xor edx, edx
  xor r8d, r8d
  xor r9d, r9d
  call CreateEventA
  mov [mt_kick], rax
.kick:
  mov dword [g_mt], 1                             ; node_update_pins posts from now on
  call GetCurrentThread                           ; "Busy hosts" (cpu_thread)
  mov rcx, rax
  mov edx, 2                                      ; THREAD_PRIORITY_HIGHEST
  call SetThreadPriority
  xor ebx, ebx
.make:
  lea rax, [g_node]
  mov rsi, [rax + rbx*8]
  xor ecx, ecx
  mov edx, THREAD_STACK
  lea r8, [cpu_thread]
  mov r9, rbx
  mov dword [rsp + 32], 0x10004                   ; CREATE_SUSPENDED | STACK_SIZE_PARAM_IS_A_RESERVATION
  lea rax, [rsi + node_t.tid]
  mov [rsp + 40], rax
  call CreateThread
  test rax, rax
  jz .fail
  lea rcx, [threads]
  mov [rcx + rbx*8], rax
  inc ebx
  cmp ebx, [g_ncpus]
  jb .make
  xor ebx, ebx
.go:
  lea rax, [threads]
  mov rcx, [rax + rbx*8]
  call ResumeThread
  inc ebx
  cmp ebx, [g_ncpus]
  jb .go
  xor eax, eax
.out:
  add rsp, 64
  pop rdi
  pop rsi
  pop rbx
  ret
.fail:                                            ; (threads made so far never ran: suspended)
  mov eax, -1
  jmp .out

; void mt_back(): from the system thread, not holding the device lock: the CPUs run on one thread again
; (mt_over; host/b2r.asm .sys_one): their threads end (mt_stop), and what mt_start gave the CPUs and the
; core is taken back; the events and timers stay (a pipe's thread may be at mt_kick: mt_pipe_msgs).
;   The clocks, which have gone apart, start level from the latest: the one thread runs each CPU a quantum
; a round, whatever its clock says.  (No device reads them on the host's time, the only time that this is
; called.)  The cycles skipped count as bubbles.
mt_back:
  push rbx
  push rsi
  push rdi
  sub rsp, 32
  call mt_stop
  call mt_place
  mov dword [mt_tight], 0
  mov dword [g_pipe_spare], 1
  mov rcx, [g_fx_ctx]
  mov qword [rcx + fx_ctx_t.wake_fn], 0
  xor edx, edx
  call r3k_fx_threads
  xor edi, edi                                    ; rdi = the latest clock
  xor ebx, ebx
.latest:
  lea rax, [g_node]
  mov rax, [rax + rbx*8]
  mov rax, [rax + node_t.cpu]
  mov rax, [rax + r3k_t.now]
  cmp rax, rdi
  cmova rdi, rax
  inc ebx
  cmp ebx, [g_ncpus]
  jb .latest
  xor ebx, ebx
.cpu:
  lea rax, [threads]
  mov rcx, [rax + rbx*8]
  mov qword [rax + rbx*8], 0
  call CloseHandle
  lea rax, [g_node]
  mov rsi, [rax + rbx*8]
  mov dword [rsi + node_t.tid], 0
  mov rax, [rsi + node_t.cpu]
  mov rcx, [one_read]
  mov [rax + r3k_t.bus_read], rcx
  mov rcx, [one_write]
  mov [rax + r3k_t.bus_write], rcx
  mov rcx, rdi
  sub rcx, [rax + r3k_t.now]
  mov [rax + r3k_t.now], rdi
  add [rax + r3k_t.stat_bubble], rcx
  inc ebx
  cmp ebx, [g_ncpus]
  jb .cpu
  add rsp, 32
  pop rdi
  pop rsi
  pop rbx
  ret

; void mt_stop(): from the system thread, not holding the device lock: the CPU threads end (each
; at its next pass), and are waited for.  Afterwards the system owns every CPU again: node.asm
; gives pins straight to the cores.  (At the run's end alone, or from mt_back.)
mt_stop:
  push rbx
  sub rsp, 32
  cmp dword [g_mt], 0
  je .out
  mov dword [g_mt_stop], 1
  xor ebx, ebx
.kick:
  lea rax, [g_node]
  mov rax, [rax + rbx*8]
  mov rcx, [rax + node_t.event]
  call SetEvent
  inc ebx
  cmp ebx, [g_ncpus]
  jb .kick
  mov ecx, [g_ncpus]
  lea rdx, [threads]
  mov r8d, 1                                      ; all of them
  mov r9d, 30000                                  ; (ms)
  call WaitForMultipleObjects
  call GetCurrentThread
  mov rcx, rax
  xor edx, edx
  call SetThreadPriority
  call mt_lock                                    ; (no pipe's thread is at the devices then:
  mov dword [g_mt], 0                             ; mt_pipe_msgs)
  call mt_unlock
  xor ebx, ebx
.pins:                                            ; pins posted at the end, to their cores
  lea rax, [g_node]
  mov rcx, [rax + rbx*8]
  call mt_pins
  inc ebx
  cmp ebx, [g_ncpus]
  jb .pins
  cmp dword [place_moves], 0
  je .out
  LOG "b2r: the threads' place on the host changed ", DEC dword [place_moves], " times", NL
.out:
  add rsp, 32
  pop rbx
  ret
