; pstat.inc - the performance counters' layout (gfx/pstat.asm; docs/tuning.md)
;
; g_ps is one block of PS_QWORDS qwords; each name below is a byte offset into it.  Times are TSC
; ticks (PS_TSC); pstat_report prints them as milliseconds.  The groups sit on cache lines of their
; own, and each group has one writer at a time:
;   PS_*  the side that runs the pipe: the pipe thread with -H, else the CPU side's thread
;   CS_*  the CPU side's device path (with -M every access is under the device lock, sys/mt.asm)
;   ML_*  the run loop's thread (host/b2r.asm; with -M, the system thread)
;   MT_*  with -M, CPU n's thread: MT_BASE + n * MT_SIZE + the field

%macro PS_TSC 0.nolist                            ; rax = the TSC (clobbers rdx; .nolist: x86.inc)
  rdtsc
  shl rdx, 32
  or rax, rdx
%endmacro

; PS_TIMED FUNCTION, COUNTER: a function's way in that counts the call (COUNTER) and times one in
; PS_CALLS whole (ps_timed, sys/mpg.asm; COUNTER + 8 the time, + 16 the calls to the next timed
; one). Clobbers rax and r10.
%macro PS_TIMED 2
  inc qword [g_ps + %2]
  dec dword [g_ps + %2 + 16]
  jns %1
  lea rax, [%1]
  lea r10, [g_ps + %2 + 8]
  jmp ps_timed
%endmacro

; ── the pipe's side ──
PS_WORK         equ 0 * 8                         ; pipe thread: running stores (its batches)
PS_FRAME        equ 1 * 8                         ; ... in g_pipe_frame (gfx_frame: presents)
PS_SLEEP        equ 2 * 8                         ; ... waiting for stores (an empty ring)
PS_LOCK         equ 3 * 8                         ; ... waiting for the pipe lock
PS_YIELD        equ 4 * 8                         ; ... letting a waiting CPU side lock first
PS_BATCH        equ 5 * 8                         ; batches run
PS_STORES       equ 6 * 8                         ; FIFO stores the pipe thread ran
PS_GE           equ 7 * 8                         ; GE runs (gfx/cp.asm send_run: a packet to the
                                                  ; GE's next wait, with what its output reaches),
                                                  ; one in PS_SAMPLE timed
PS_SENDS        equ 8 * 8                         ; packets sent to a GE
                                                  ; 9-16 spare (each GE's: PS_GEN, below)
PS_VKDRAW       equ 17 * 8                        ; vk_draw: raster records to dispatches
PS_VKDRAWN      equ 18 * 8
PS_DISP         equ 19 * 8                        ; dispatches recorded
PS_PRES         equ 20 * 8                        ; vk_present
PS_PRESN        equ 21 * 8
PS_GEFW         equ 22 * 8                        ; raster-side words out of the GEF (raster_word)
PS_RECS         equ 23 * 8                        ; raster records (draw entries)
PS_MPGW         equ 24 * 8                        ; GE stores to MPG-side registers
PS_MPGX         equ 25 * 8                        ; ... that nothing took
PS_GEFINT       equ 26 * 8                        ; GEF interrupts (MPG-side 0x50 with its enable)
PS_GESAMP       equ 27 * 8                        ; (send_run's count to its next timed run)
PS_UNITS        equ 28 * 8                        ; GE units run (i860 instructions, pairs as 2;
                                                  ; ge_t.icount, which a RESET clears, so counted
                                                  ; per packet in send_run)
PS_MADE         equ 29 * 8                        ; presents made: vkQueuePresentKHR took them
                                                  ; (gfx/vk.asm win_show, on the thread that
                                                  ; runs vk_present: Vulkan's own, but with
                                                  ; --vk-inline)
                                                  ; 30-31 spare
; ── the CPU side's device path ──
CS_FIFO         equ 32 * 8                        ; FIFO stores handed to the pipe (pipe_fifo)
CS_DIRECT       equ 33 * 8                        ; ... stored to the FIFO's addresses (mpg_write)
CS_3WAY         equ 34 * 8                        ; 3-way transfer accesses (mpg_3way)
CS_FULLN        equ 35 * 8                        ; stores that found the ring full
CS_FULLT        equ 36 * 8                        ; ... their waits
CS_SYNCN        equ 37 * 8                        ; pipe_sync calls with the thread
CS_SYNCT        equ 38 * 8                        ; ... their waits
CS_RD           equ 39 * 8                        ; MPG register reads
CS_WR           equ 40 * 8                        ; MPG register writes
CS_DEVN         equ 41 * 8                        ; MPG accesses (reads, writes, 3-way: PS_TIMED)
CS_DEVT         equ 42 * 8                        ; ... the time in one in PS_CALLS
                                                  ; 43: the calls to the next timed one
CS_BUSN         equ 44 * 8                        ; the cores' bus callbacks (sys/node.asm
                                                  ; node_bus_read_t / node_bus_write_t): every
                                                  ; device access and uncached word, the MPG's too
CS_BUST         equ 45 * 8                        ; ... the time in one in PS_CALLS
                                                  ; 46: the calls to the next timed one
                                                  ; 47 spare
; ── the run loop ──
ML_CORE         equ 48 * 8                        ; the cores' runs, the device path inside
ML_RUNS         equ 49 * 8                        ; (the Onyx: the CPUs' turns of a round are one)
ML_SKIPS        equ 50 * 8                        ; quanta skipped by an idle CPU
ML_DEVWAIT      equ 51 * 8                        ; dev_wait: waiting for the devices' host time
ML_TICKS        equ 52 * 8                        ; the device step (dev_update, dev_due), node
                                                  ; ticks, io_tick, mpg_service (each round)
ML_HOST         equ 53 * 8                        ; the host side (every IO_CYCLES): the console,
                                                  ; logs, gfx_tick, irixfix_tick, pace
ML_ROUNDS       equ 54 * 8
ML_SYSWAIT      equ 55 * 8                        ; -M, the system thread: its timer's waits
                                                  ; 56-63 spare
; ── -M: each CPU's thread ──
MT_BASE         equ 64 * 8
MT_SIZE         equ 8 * 8
MT_RUN          equ 0 * 8                         ; its core's runs, the device path inside
MT_RUNS         equ 1 * 8
MT_IDLE         equ 2 * 8                         ; idle_wait: idle, or held at g_limit
MT_AHEAD        equ 3 * 8                         ; ahead of the slowest running CPU: yielding
MT_BAR          equ 4 * 8                         ; the flush barrier
MT_TICK         equ 5 * 8                         ; its node's tick, the device lock's wait included
MT_DEVN         equ 6 * 8                         ; device accesses (mt_bus_read / mt_bus_write)
MT_LOCKT        equ 7 * 8                         ; ... the device lock's wait in every 16th

PS_UNITN        equ 128 * 8                       ; the pipe's side again: units per GE, and the
PS_GEN          equ 140 * 8                       ; packets sent to each, GE_MAX (12) qwords each
; ── the cores' bus accesses by class (sys/node.asm DEV_COUNT; with -M under the device lock, but
; the PROM's reads, which skip it.  Not counted with -M: what sys/mt.asm does without node.asm, the
; SBCC's locks, the IO3's counter and the gathered graphics stores) ──
PS_DEV          equ 152 * 8                       ; class n's reads at PS_DEV + n * 16, its writes
                                                  ; 8 bytes on: 0 RAM (uncached, or a line), 1 the
                                                  ; MPG, 2 the IO board, 3 the SBCC, 4 the CPU
                                                  ; board's registers (MPSR, timer acks, LED), 5
                                                  ; the 8254, 6 the DUARTs, 7 the rest (PROM, 3-way,
                                                  ; L2 windows, DIRECT_MEM)
PS_QWORDS       equ 168
PS_SAMPLE       equ 17                            ; PS_GE times one event in this many; the
                                                  ; reports multiply.  A prime: the CP deals
                                                  ; packets to the 8 or 12 GEs in turn, and 16 or
                                                  ; 24 would time one GE's alone
PS_CALLS        equ 257                           ; ... CS_DEVT and CS_BUST one in this many: a boot
                                                  ; PROM makes 80 million bus accesses a second,
                                                  ; and at one in 17 the two rdtsc took 7% of its
                                                  ; time (MEASURED 2026-12-29)
PS_REGS         equ 2048                          ; g_ps_rd / g_ps_wr: MPG registers by offset / 4
