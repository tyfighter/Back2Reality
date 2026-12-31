;
; pipe.asm - the RealityEngine pipe behind the MPG: FIFO -> CP -> GE -> raster stream
;
; ════════════════════════════════════════════════════════════════════════════════════════════════
;  sys/mpg.asm hands every FIFO store here (pipe_fifo) and every RESET (pipe_reset).  The FIFO
;  address carries the command: offset = cmd * 8 (10-bit cmd; data words go to offset 0).
;
;  One privileged-hi command is carried out here, the way tools/re/repipe/pipe.c does it, because
;  what does it in the hardware - the CP loading its own RAM - is not modelled:
;    p.hi f7  CP ucode load: CP word address, word count, raw words
;  Everything else goes to the CP (gfx/cp.asm), once it has ucode; before that a command is
;  dropped, as by a dead pipe (the PROM's first ping fails and it loads the ucode).  That
;  includes the GE bootstrap, loads and GOTO (p.hi 03/05/04): the CP puts the GE8prom bootstrap
;  in the GE's packet buffer and the GE runs it (gfx/i860jit.asm).
;
;  venice HLE (B2R's default since 2026-11-29, --jit off; docs/re-hle.md), only for a cp.u /
;  ge.u pair gfx/hle.asm knows:
;    - each CP load's words are hashed (hle_cpnew at an image's first load, hle_cpword), and each
;      p.hi 03 / 04 / 05 store and p.hi 05 data word goes to hle_ucode (ucode_note);
;    - at the first command after the CP loads, hle_image looks the image up.  One it knows holds
;      the pipe (g_hle_on = 2): every entry is kept (hold), not run, through gfxinit's bootstrap
;      (p.hi 01, 02, 03 and the p.hi 05 loads of ge.u);
;    - at GE_GOTO hle_ucode looks the pair up and says where the kept entries go (hold_flush): to
;      gfx/hle.asm (hle_fifo) for a pair it knows, and from then on every entry but p.hi F7 goes
;      there instead of the CP, the CP and the GEs idle; else to the CP, as if never kept.  Any
;      other command while the pipe holds, a CP load, or HOLD_MAX entries end the hold the second
;      way (hold_abandon).
;
;  MPG RESET: each GE goes back to waiting at address 0 for a packet (its DRAM keeps its
;  contents), the CP starts over with its microcode RAM kept.
;
;  The GEs' output stores: raster side -> gfx/gef.asm -> gfx/raster.asm (with nothing logging,
;  i860jit.asm h_fstx calls gef_store64 / gef_store itself, through g_ge_out64 / g_ge_ras, set
;  here; all the others reach pipe_out through g_ge_out); MPG side -> g_pipe_mpg (sys/mpg.asm
;  sets it: the ODMA word count the textport ucode answers a ping with, ge.u's ODMA transfers and
;  GEF interrupts), except what goes back into the pipe (tools/re/repipe/pipe.c has the same):
;    MPG-side 0x11 (FeedCP) words, then 0x12 (FeedCPEnd): CP FIFO entries - the first word is
;    a command, the rest its data, FeedCPEnd's word the last (GUESS: ge.u's copies feed the CP
;    u.hi 83 so)
;    a raster read (passthrough 0x4194 = 0xC): gfx/raster.asm calls g_raster_readback, which
;    hands the rectangle to the CP's stream (cp_readback)
;  An MPG-side register nothing takes is logged once.
;
;  The output bus (2026-12-08, docs/re-gef.md "OUTCTL and the output bus").  The GEs take turns
;  on one output bus: a GE's store to MPG-side 0x74 (GEF_ENDPKT, a double 0.0) ends its packet and
;  hands the bus to the next GE, in GE order (INFERRED: SGI's gecmds.h marks each GE command with
;  the ENDPKTs it ends with, "EXTRA ENDPKT" the active GE's second; the diagnostics' Give Bus test
;  sees nothing from a GE after its give).  A GE's output while another GE has the bus - raster
;  words, after its own GEF's conversion, and MPG-side stores - waits in that GE's queue
;  (bus_hold) and goes out when the bus comes round (bus_give, bus_drain), in order.  Until the
;  first ENDPKT after a RESET no GE has the bus and everything goes out as it comes (the PROM's
;  textport).  The CP deals packets to one GE after another and each GE gives the bus once a
;  packet, so mostly the bus is where the output comes from and nothing waits.  Output waits where
;  a GE gives the bus before it has finished: ge.u's row and chunk loops (a read's rows, a texture
;  load's chunks) write a chunk and give the bus, then take the closing broadcast, whose output
;  waits for the other GEs' chunks (gfx/cp.asm's GE_END_ACTIVATE hold did that until the bus, and
;  made ge.u's texture-load loop end twice); and the EXTRA ENDPKT commands, the active GE giving
;  it a second time: IRIX 6.2's glGetHistogramEXT and glGetMinmaxEXT, where the active GE opens
;  the rdata page and gives the bus, each other GE writes its tables and gives it on, and the
;  active GE writes its own, then the flag, and gives it again (ge.u's 0x2D4 and 0x2DC; without
;  the bus the answers were wrong: live gt6's histogram 993 or -7007 a bin in ogl's R + 1000 G for
;  32032, hx1's replay the flag 0 and seven tables).  tools/re/repipe/pipe.c
;  has the same bus.  g_bus_on = 0 (getest GETEST_NOBUS) turns it off, and the CP's hold back on.
;
;  One CP and g_pipe_nge GEs (the board's, as sys/mpg.asm and sys/fcg.asm report them: 8 on a GE8,
;  12 on a GE10; getest sets it from a trace),
;  each with its own 2 MiB of DRAM.
;
;  The pipe thread (b2r -H, docs/re-threads.md): pipe_start puts the pipe on a host thread of
;  its own.  pipe_fifo then only queues the store in a ring, and pipe_publish passes what is
;  queued to the thread: every g_pipe_pub stores (1, each store, unless the host asks for more),
;  after each of the host's rounds of CPU runs, and before the CPU side waits for the pipe (see
;  "Batches" below).  The thread runs them, PIPE_BATCH at a time (venice HLE takes as many at once
;  as it can: gfx/hle.asm hle_run), under the pipe lock, which the CPU side takes too (pipe_lock /
;  pipe_trylock / pipe_unlock) for what it shares with the pipe: the VC bus state and the GE's
;  store queue in sys/mpg.asm.  pipe_sync waits for the ring to empty and returns with the lock held: the pipe
;  is idle.  Between batches, and every g_pipe_wait while the ring is empty (half the desktop's
;  refresh period, at most 4 ms: host/b2r.asm; on a high-resolution timer, idle_wait), the
;  thread calls g_pipe_frame (host/b2r.asm gfx_frame: presents, screenshots), under the lock: from
;  pipe_start on, every Vulkan call is the pipe thread's.  While the CPU side waits (a full ring,
;  pipe_sync) it calls g_pipe_svc (sys/mpg.asm mpg_service), which takes the GE's stores that a
;  waiting pipe may need gone.  After each batch, the lock let go, the thread calls g_pipe_msgs
;  (the CPUs on threads: sys/mt.asm mt_pipe_msgs), which gives the CPU side what the GEs
;  have stored for it.  Without pipe_start (getest, b2r without -H) nothing here
;  runs: pipe_fifo goes straight to the pipe and the lock calls do nothing.
;
;  Batches (2026-11-30, SGIQuake's frame hitches).  Until then each store (or 3-way line of up
;  to four: pipe_fifo_n) was published as it was made: r_tail with xchg, r_head and r_sleep read
;  - three cache lines the pipe thread writes - and SetEvent whenever the thread slept, which a
;  thread faster than the stores does after every few.  IRIX's texture downloads (venice_dmawrite
;  copying through 3-way transfers, about two million stores in a frame when SGIQuake's
;  textures don't fit) then cost 80-300 ms a frame: of the CPU thread's samples in the copy
;  loop, 45% were in ZwSetEvent and 37% on those lines, 3% the guest's own code (b2r -z,
;  build/quake/hz1).  Now the CPU side queues behind a tail of its own (c_tail; c_head is
;  r_head as last read, read again only when the ring looks full), and pipe_publish passes on
;  what it holds: one xchg, and SetEvent at most once, for g_pipe_pub stores.  A store held
;  isn't seen by the pipe, so everything that waits for the pipe publishes first: pipe_sync, a
;  full ring's wait (room), pipe_stop; and the host publishes after each round of its CPUs'
;  runs (host/b2r.asm), before it naps (dev_wait), so a store waits at most a quantum.  The
;  host asks for batches (g_pipe_pub = PIPE_PUB) for its own single-threaded loop, and for the
;  Onyx's CPUs on threads, which each give what is in their write gatherer together and publish it
;  (sys/fcg.asm fcg_store_n, sys/ip19.asm).  The Power Series' CPUs on threads each gather theirs
;  too and give them with pipe_fifo_n (sys/mt.asm "Gathered stores"); the few that aren't gathered
;  are published one by one.
; ════════════════════════════════════════════════════════════════════════════════════════════════
;

%include "gfx.inc"
%include "pstat.inc"
%include "short.inc"                              ; (sys/: shorter instructions)
%include "logf.inc"                               ; (sys/: LOG)

default rel
bits 64

extern os_thread                                  ; (sys/osutil.asm)
extern log_str, log_hex32, log_hex64, log_nl, log_flush, g_log_tid
%if PIPES_MAX > 3
  %error "sys/log.asm LOG_THREADS: a place in g_log_tid for each pipe's thread"
%endif
extern g_ps, g_ps_nge, pstat_queued               ; (gfx/pstat.asm)
PIPE_EXTERN g_pps, g_pipe_pos
PIPE_EXTERN g_pipe_no                             ; (gfx/pipes.asm)

; LAP field: the TSC ticks since pt_t go to g_pps's field, and pt_t becomes now (the pipe thread's
; stage times; clobbers rax, rdx)
%macro LAP 1
  PS_TSC
  mov rdx, rax
  sub rax, [pt_t]
  add [g_pps + %1], rax
  mov [pt_t], rdx
%endmacro
extern CreateEventA, SetEvent, WaitForSingleObject, CloseHandle, GetCurrentThreadId
extern AcquireSRWLockExclusive, ReleaseSRWLockExclusive, TryAcquireSRWLockExclusive, SwitchToThread
extern CreateWaitableTimerExW, SetWaitableTimer, WaitForMultipleObjects

global pipe_init, pipe_fifo, pipe_run, pipe_reset, g_pipe_mpg, ges_ptr, cp_ptr, g_pipe_nge, pipe_workers
global pipe_start, pipe_stop, pipe_sync, pipe_lock, pipe_trylock, pipe_unlock, pipe_busy, pipe_awake
global pipe_publish, g_pipe_pub, pipe_cut, pipe_take, pipe_give
global g_pipe_spare, g_pipe_threaded, g_pipe_frame, g_pipe_svc, g_pipe_msgs, g_pipe_wait, g_fcg
global g_bus_tok, g_bus_on, g_bus_held, bus_hold, bus_held, bus_unstick, g_bus_verbose, bus_check
extern g_raster_readback
PIPE_EXTERN g_gef_word, g_gef_held, g_gef_hold    ; (gfx/gef.asm)
PIPE_EXTERN g_ge_cur, g_ge_cmd                    ; (gfx/cp.asm)
PIPE_EXTERN g_ge_out, g_ge_out64, g_ge_ras        ; (gfx/i860jit.asm)
extern gw_start, gw_stop, gw_drain, gw_feedcp_check, gw_reattach ; (gfx/gework.asm)
PIPE_EXTERN g_cp_cpufifo
extern hle_init, hle_image, hle_fifo, hle_run, hle_reset   ; (gfx/hle.asm: venice HLE)
PIPE_EXTERN g_hle_on
extern hle_cpnew, hle_cpword, hle_ucode, hle_cut

TAG_CPLOAD      equ 0x3f7
TAG_GEBOOT      equ 0x303                         ; p.hi 03: GE_BOOTSTRAP
TAG_GEGOTO      equ 0x304                         ; p.hi 04: GE_GOTO (ge.u's start)
TAG_GELOAD      equ 0x305                         ; p.hi 05: a GE load (ge.u's words)
                                                  ; (the RealityEngine2's: load_tag)
HOLD_MAX        equ 1 << 19                       ; entries kept at most (gfxinit's bootstrap: about
                                                  ; 225,000 for ge.u's 12,525 loads of 18 words)
FEED_MAX        equ 64                            ; FeedCP words kept for one entry (the
                                                  ; diagnostics feed 20; repipe keeps 64)
PIPE_RING       equ 1 << 18                       ; queued FIFO stores, 8 bytes each (2 MiB)
PIPE_BATCH      equ 1024                          ; stores run per hold of the lock
PIPE_SPIN       equ 80000                         ; the thread's look at an empty ring before it
PIPE_LOOK       equ 2150000                       ; sleeps, TSC ticks: some 20 us at least, 500 at
PIPE_SOON       equ 8600000                       ; most; and a sleep as short as this, 2 ms, wasn't
                                                  ; worth it (pipe_thread)
PIPE_WAIT_MS    equ 4                             ; an empty ring's wait: g_pipe_frame at least
                                                  ; this often (g_pipe_wait's default, and the
                                                  ; wait without a high-resolution timer)
PIPE_STACK      equ 16 << 20                      ; the thread's stack, reserved
BUS_QMAX        equ 1 << 16                       ; a GE's output waiting for the bus, at most
                                                  ; (16 bytes each, 1 MiB a GE; a histogram's
                                                  ; table is 4 x 4096)
BUS_OUT         equ 1                             ; a queued MPG-side store (address, value)
BUS_WORD        equ 2                             ; a queued raster word (register, 48 bits)
BUS_LOG         equ 8                             ; holds logged at most

section .rdata

section .data
align 8
g_pipe_mpg:  dq 0
g_fcg:       dd 0                                 ; 1: the pipes are RealityEngine2s behind an FCG
                                                  ; (the Onyx's: sys/fcg.asm), whose CP microcode
                                                  ; numbers its commands otherwise (load_tag), and
                                                  ; whose GEs' registers have other numbers
                                                  ; (sys/mpg.asm fcg_regs)
g_pipe_nge:  dd 0                                 ; the GEs; 0: as many as the board has (pipe_init)
g_pipe_pub:  dd 1                                 ; the CPU side's stores queued before pipe_fifo
                                                  ; publishes them (1: each); a host that calls
                                                  ; pipe_publish after every round of its CPUs'
                                                  ; runs sets more (host/b2r.asm: PIPE_PUB)
g_pipe_wait: dd PIPE_WAIT_MS * 10000              ; an empty ring's wait, 100 ns units (the host
                                                  ; sets it from the desktop's refresh: gfx_frame
                                                  ; presents cursor moves and X's drawing from it)
g_pipe_spare: dd 1                                ; 0: every processor of the host has something to do
                                                  ; (sys/mt.asm mt_place_for): an empty ring gets the
                                                  ; short look
g_bus_on:    dd 1                                 ; 0: no bus (getest GETEST_NOBUS)
g_bus_verbose: dd 0                               ; 1: every give, drain and first hold logged (getest
                                                  ; GETEST_BUSLOG)
align 8
g_pipe_frame: dq 0                                ; void (*)(): run on the pipe thread, locked
g_pipe_svc:  dq 0                                 ; void (*)(): the CPU side's, while it waits
g_pipe_msgs: dq 0                                 ; void (*)(): run on the pipe thread after each
                                                  ; batch, not locked: the GEs may have stored
                                                  ; something for the CPU side in it

PIPE_STATE pipe                                   ; (both sides read these)
ges_ptr:    array GE_MAX * ge_t_size              ; the GEs (tests read GE 0's state)
cp_ptr:     array cp_t_size                       ; the CP
ring_ptr:   array PIPE_RING * 8                   ; the ring: {u32 offset, u32 data}
take_ptr:   array PIPE_TAKE * 8                   ; pipe_take's, where the ring itself can't be
drams_ptr:  array GE_MAX * DRAM_SIZE, 4096        ; the GEs' DRAM
bus_q_ptr:  array GE_MAX * BUS_QMAX * 16          ; the GEs' output waiting for the bus: 16-byte
                                                  ; records, {register or address, kind, value}
hold_ptr:   array HOLD_MAX * 8                    ; the entries kept while the pipe holds, hold_n of
                                                  ; them: each its tag, then its word
g_pipe_threaded: dd 0                             ; 1: pipe_start has run (and pipe_stop not)
alignb 64
r_tail:     resd 1                                ; the ring: stores published (pipe_publish)
alignb 64
c_tail:     resd 1                                ; the CPU side's own line: stores queued,
c_head:     resd 1                                ; r_head as last read (room), and r_tail as
c_pub:      resd 1                                ; published (so r_tail's line isn't read)
take_buf:   resd 1                                ; 1: what pipe_take gave last is take_ptr's
alignb 8
full_t0:    resq 1                                ; (pstat: the CPU side's waits, a full ring and
sync_t0:    resq 1                                ; pipe_sync, timed from here)
alignb 64
r_head:     resd 1                                ; the pipe thread's (stores run)
alignb 8
pt_t:       resq 1                                ; (pstat: the pipe thread's stage started, LAP)
look_len:   resq 1                                ; how long it looks at an empty ring before it
slept_at:   resq 1                                ; sleeps; and when it last went to sleep so
alignb 64
r_sleep:    resd 1                                ; 1: the pipe thread may be waiting on p_event
r_quit:     resd 1                                ; pipe_stop: the thread ends
p_want:     resd 1                                ; CPU-side pipe_lock / pipe_sync callers waiting
                                                  ; for the lock: the pipe thread lets them in
                                                  ; before its next batch (SRW locks let the
                                                  ; thread that let go take it straight back)
alignb 8
p_lock:     resq 1                                ; the pipe lock (an SRWLOCK: zero is unlocked)
p_event:    resq 1                                ; auto-reset: a store went into an empty ring
p_timer:    resq 1                                ; (after p_event: the two are the empty ring's
                                                  ; wait) a high-resolution timer, or 0
p_thread:   resq 1
alignb 64                                         ; the pipe thread's, all the rest
g_bus_tok:  dd -1                                 ; the GE with the output bus; -1: none (since RESET,
                                                  ; no ENDPKT yet: everything goes out)
bus_lastg:  dd -1                                 ; (the last hold logged: GE, command)
bus_lastc:  dd -1
alignb 8
geps:       resq GE_MAX                           ; the GEs, for cp_init
feed:       resd FEED_MAX                         ; FeedCP words so far
nfeed:      resd 1
dcmd:       resd 1                                ; the direct command in progress (0 none)
dpos:       resd 1                                ; data words it has taken
daddr:      resd 1
dcount:     resd 1
seen:       resd 4                                ; MPG-side registers logged once
alignb 8
bus_qn:     resd GE_MAX                           ; each GE's output waiting for the bus (bus_q):
bus_qh:     resd GE_MAX                           ; queued, and gone out
bus_drn:    resd 1                                ; 1: bus_drain is sending a queue
bus_nlog:   resd 1                                ; holds logged
bus_nchk:   resd 1                                ; (bus_check's lines)
bus_nfull:  resd 1                                ; (full queues logged)
alignb 8
g_bus_held: resq 1                                ; stores that waited for the bus (getest prints it)
dword_in:   resd 1
ctag:       resd 1                                ; the last command's tag (for its data words)
img_new:    resd 1                                ; a CP load since the last command: hle_image
                                                  ; looks at the image at the next one
hold_n:     resd 1                                ; entries kept while the pipe holds (gfx/hle.asm)
PIPE_STATE_END

; void pipe_init()
pipe_init:
  push rbx
  sub rsp, 32
  mov eax, [g_pipe_nge]
  test eax, eax
  jnz .n_said
  mov eax, GE_GE8                                 ; the board's: a GE8's, or a GE10's behind an FCG
  mov ecx, GE_GE10
  cmp dword [g_fcg], 0
  cmovne eax, ecx
.n_said:
  mov ecx, GE_MAX
  cmp eax, ecx
  cmova eax, ecx
  mov [g_pipe_nge], eax
  mov [g_ps_nge], eax                             ; (pstat_report: a column per GE)
  xor ebx, ebx
.ge:
  mov rax, [ges_ptr]
  imul ecx, ebx, ge_t_size
  add rax, rcx
  lea rcx, [geps]
  mov [rcx + rbx*8], rax
  inc ebx
  cmp ebx, [g_pipe_nge]
  jb .ge
  lea rax, [pipe_out]
  mov [g_ge_out], rax
  lea rax, [gef_store64]
  mov [g_ge_out64], rax
  lea rax, [gef_store]
  mov [g_ge_ras], rax
  lea rax, [bus_word]                             ; (a raster word from a GE without the bus)
  mov [g_gef_hold], rax
  lea rax, [pipe_readback]
  mov [g_raster_readback], rax
  mov rcx, [cp_ptr]                               ; power-up: no ucode
  lea rdx, [geps]
  mov r8d, [g_pipe_nge]
  call cp_init
  call hle_init                                   ; (venice HLE's tables: gfx/hle.asm)
  call pipe_reset
  add rsp, 32
  pop rbx
  ret

; pipe_readback(u32 x0 ecx, u32 x1 edx, i32 y0 r8d, i32 y1 r9d, u32 kind [rsp + 40], u32 seq
; [rsp + 48]): a raster read, for the CP (gfx.inc g_raster_readback)
pipe_readback:
  sub rsp, 72
  mov eax, [rsp + 72 + 48]
  mov [rsp + 48], eax                             ; seq
  mov eax, [rsp + 72 + 40]
  mov [rsp + 40], eax                             ; kind
  mov [rsp + 32], r9d
  mov r9d, r8d
  mov r8d, edx
  mov edx, ecx
  mov rcx, [cp_ptr]
  call cp_readback
  add rsp, 72
  ret

; void pipe_reset(): MPG RESET.  Each GE waits at address 0 (DRAM keeps its contents), its GEF
; output register cleared; the CP starts over with its ucode RAM kept.
pipe_reset:
  push rbx
  sub rsp, 32
  call gw_drain                                   ; (the GEs on threads of their own: every send
                                                  ; merged before they reset)
  xor ebx, ebx
.ge:
  lea rax, [geps]
  mov rcx, [rax + rbx*8]
  imul edx, ebx, DRAM_SIZE
  add rdx, [drams_ptr]
  call ge_init
  lea rax, [geps]
  mov rcx, [rax + rbx*8]
  xor edx, edx
  call ge_start                                   ; (blocks at once: no packet yet)
  mov ecx, ebx
  call gef_select
  call gef_reset
  inc ebx
  cmp ebx, [g_pipe_nge]
  jb .ge
  mov rcx, [cp_ptr]
  call cp_reset
  call gw_reattach                                ; (ge_init cleared each GE's worker)
  call hle_reset                                  ; (venice HLE: a command in progress dropped)
  mov dword [hold_n], 0                           ; (what a holding pipe kept: the bootstrap starts
                                                  ; over, and the hold goes on)
  mov dword [dcmd], 0
  mov dword [nfeed], 0
  xor ebx, ebx                                    ; the output bus: what waits for it goes out
.busq:                                            ; first (none seen), and no GE has it
  cmp ebx, [g_pipe_nge]
  jae .busfree
  lea rax, [bus_qn]
  cmp dword [rax + rbx*4], 0
  jne .busout
  inc ebx
  jmp .busq
.busout:
  LOG "pipe: RESET with output waiting for the bus; it goes out first", NL
  call bus_flush
.busfree:
  mov dword [g_bus_tok], -1
  call bus_held
  add rsp, 32
  pop rbx
  ret

; void pipe_out(u32 addr ecx, u32 value edx): a GE output store (g_ge_out; see the header for the
; ones that don't come this way).  An MPG-side store from a GE without the output bus waits for it
; (bus_hold).  The packer's data in a numeric or colour code (PK_CONV) goes through the GEF
; conversion and out as the 48 bits it leaves, two stores with code 0: ge.u's read stages convert a
; pixel's first channels with held stores to the raster side's addresses (0x2007100, 0x2007500 and
; 0x2007900: codes 0x1C-0x1E, no SEND) and send it with the last one's, to the packer (0x201FD00),
; so the two sides share the GEF's output register (CONFIRMED from 6.5.22's ge.u, 0xFFEB3AD8 on;
; until 2026-12-22 the last channel's float went out as it was)
pipe_out:
  test ecx, 0x10000
  jz gef_store                                    ; the raster stream: through the GEF conversion
  sub rsp, 56                                     ; a raster low word still waiting for a high
  mov [rsp + 32], ecx                             ; word (gef.asm) goes out first: the GE stored it
  mov [rsp + 36], edx                             ; first (its last texel word went past ENDPKT and
  call gef_flush                                  ; waited a round for the bus: GE_TEXELDATA's)
  mov ecx, [rsp + 32]
  mov edx, [rsp + 36]
  PK_CONV .conv
.plain:
  add rsp, 56
.send:
  mov eax, [g_bus_tok]
  cmp eax, [g_ge_cur]
  je mpg_out
  cmp eax, -1
  je mpg_out
  cmp dword [g_bus_on], 0
  je mpg_out
  mov edx, edx
  mov r8d, BUS_OUT
  jmp bus_hold
.conv:
  call gef_conv
  mov [rsp + 40], rax
  mov ecx, [rsp + 32]
  and ecx, ~(0x1f << 10)                          ; (code 0)
  mov [rsp + 32], ecx
  mov edx, eax
  call .send
  mov ecx, [rsp + 32]
  or ecx, 4
  mov edx, [rsp + 44]
  jmp .plain

; mpg_out(u32 addr ecx, u32 value edx): an MPG-side store from the GE with the bus (or with no bus):
; to sys/mpg.asm's g_pipe_mpg, FeedCP's two registers here; GEF_ENDPKT's high word, the end of its
; 64-bit store, hands the bus on (bus_give)
mpg_out:
  inc qword [g_pps + PS_MPGW]
  FIELD r8d, ecx, 2, 1                            ; the high word of a 64-bit store
  FIELD r9d, ecx, 10, 0x1f                        ; the conversion code (the packer's data)
  shr ecx, 3
  and ecx, 0x7f                                   ; the MPG-side register
  cmp ecx, 0x11
  je feedcp
  cmp ecx, 0x12
  je feedcp
  sub rsp, 40
  mov [rsp + 32], ecx
  mov [rsp + 36], r8d
  mov rax, [g_pipe_mpg]
  test rax, rax
  jz .other
  call rax                                        ; (reg ecx, value edx, high r8d, code r9d) -> eax = 1 taken
  test eax, eax
  jnz .taken
.other:
  cmp dword [rsp + 32], 0x74                      ; (GEF_ENDPKT: the bus's, below)
  je .taken
  inc qword [g_pps + PS_MPGX]
  mov eax, [rsp + 32]
  bts dword [seen], eax
  jc .taken
  LOG "pipe: GE wrote MPG-side register ", HEX32 dword [rsp + 32], NL
.taken:
  cmp dword [rsp + 32], 0x74
  jne .done
  cmp dword [rsp + 36], 0
  je .done                                        ; (an ENDPKT's low word: the store goes on)
  add rsp, 40
  jmp bus_give
.done:
  add rsp, 40
  ret

; ── the output bus (see the header) ─────────────────────────────────────────────────────────────

; bus_word(ecx = register, rdx = the 48 bits): gfx/gef.asm's raster word (gef_word, through
; g_gef_hold) while the running GE hasn't the bus (g_gef_held): it waits
bus_word:
  mov r8d, BUS_WORD
  jmp bus_hold

; bus_held(): g_gef_held for the running GE (g_ge_cur): 1 while another GE has the bus.  Kept by
; send_run (cp.asm) as it runs a GE, and here as the bus moves; the GEs on threads of their own
; don't use it (the merge looks at g_bus_tok itself).
bus_held:
  xor eax, eax
  cmp dword [g_bus_on], 0
  je .set
  mov ecx, [g_bus_tok]
  cmp ecx, -1
  je .set
  cmp ecx, [g_ge_cur]
  setne al
.set:
  mov [g_gef_held], eax
  ret

; bus_hold(ecx = register or address, rdx = the value, r8d = BUS_OUT / BUS_WORD): the running GE's
; output (g_ge_cur's) while another GE has the bus, into its queue.  A full queue sends every queue
; out first (bus_flush: never seen).  The first BUS_LOG are logged, with the GE command they came
; from.
bus_hold:
  push rbx
  push rsi
  push rdi
  sub rsp, 48
  mov esi, [g_ge_cur]
  mov [rsp + 32], ecx
  mov [rsp + 36], r8d
  mov [rsp + 40], rdx
  inc qword [g_bus_held]
  cmp dword [g_bus_verbose], 0
  je .nv
  cmp dword [g_bus_verbose], 2                    ; (2: every record held)
  jb .v1
  LOG "bus: record, GE ", HEX32 esi, " ", HEX32 dword [rsp + 32], " ", HEX32 dword [rsp + 36], \
      " ", HEX64 qword [rsp + 40], NL
.v1:
  mov eax, [g_ge_cmd]
  cmp esi, [bus_lastg]
  jne .vlog
  cmp eax, [bus_lastc]
  je .nv
.vlog:
  mov [bus_lastg], esi
  mov [bus_lastc], eax
  LOG "bus: hold, GE ", HEX32 esi, ", command ", HEX32 dword [g_ge_cmd], ", the bus GE ", \
      HEX32 dword [g_bus_tok], NL
.nv:
  cmp dword [bus_nlog], BUS_LOG
  jae .q
  inc dword [bus_nlog]
  LOG "pipe: output waits for the bus: GE ", HEX32 esi, ", the bus GE ", HEX32 dword [g_bus_tok], \
      ", command ", HEX32 dword [g_ge_cmd], NL
.q:
  lea rax, [bus_qn]
  mov ebx, [rax + rsi*4]
  cmp ebx, BUS_QMAX
  jb .put
  cmp dword [bus_nfull], BUS_LOG                  ; (BUS_LOG times at most: the RE ide's rmreset
  jae .full                                       ; parks GE 1 in a loop of ENDPKTs, which fill
  inc dword [bus_nfull]                           ; its queue for ever: docs/re-ge.md)
  LOG "pipe: a GE's output queue is full; every queue goes out now, out of turn", NL
.full:
  call bus_flush
  xor ebx, ebx
.put:
  imul eax, esi, BUS_QMAX                         ; (its queue, its record in it)
  add eax, ebx
  shl rax, 4
  add rax, [bus_q_ptr]
  mov ecx, [rsp + 32]
  mov [rax], ecx
  mov ecx, [rsp + 36]
  mov [rax + 4], ecx
  mov rdx, [rsp + 40]
  mov [rax + 8], rdx
  lea rax, [bus_qn]
  inc dword [rax + rsi*4]
  add rsp, 48
  pop rdi
  pop rsi
  pop rbx
  ret

; bus_give(): GEF_ENDPKT from the GE with the bus (with none, from the running GE): the next GE in
; turn has it, and what waits for it goes out (bus_drain).  An ENDPKT that bus_drain sends only
; moves the bus on: the drain goes on with the next GE's queue.
bus_give:
  cmp dword [g_bus_on], 0
  je .ret
  mov eax, [g_bus_tok]
  cmp eax, -1
  jne .have
  mov eax, [g_ge_cur]
.have:
  inc eax
  cmp eax, [g_pipe_nge]
  jb .set
  xor eax, eax
.set:
  mov [g_bus_tok], eax
  cmp dword [g_bus_verbose], 0
  je .quiet
  sub rsp, 40
  LOG "bus: give, GE ", HEX32 dword [g_ge_cur], ", command ", HEX32 dword [g_ge_cmd], " -> ", \
      HEX32 dword [g_bus_tok], NL
  mov dword [bus_lastg], -1
  add rsp, 40
.quiet:
  cmp dword [bus_drn], 0
  jne .ret
  call bus_held                                   ; (the running GE has just given it)
  jmp bus_drain
.ret:
  ret

; bus_drain(): while the GE with the bus has output waiting, it goes out, a record at a time, as its
; GE's (g_ge_cur for the while): a raster word to g_gef_word (with the GEs on threads of their own
; too, as the merge sends them), an MPG-side store through mpg_out, whose ENDPKT moves the bus on to
; the next GE's queue.
bus_drain:
  push rbx
  push rsi
  push rdi
  sub rsp, 32
  mov dword [bus_drn], 1
  mov ebx, [g_ge_cur]
.next:
  mov esi, [g_bus_tok]
  lea rax, [bus_qh]
  mov eax, [rax + rsi*4]
  lea rcx, [bus_qn]
  cmp eax, [rcx + rsi*4]
  jae .done
  lea rcx, [bus_qh]
  inc dword [rcx + rsi*4]
  imul edi, esi, BUS_QMAX
  add edi, eax
  shl rdi, 4
  add rdi, [bus_q_ptr]
  mov [g_ge_cur], esi
  mov ecx, [rdi]
  mov rdx, [rdi + 8]
  cmp dword [rdi + 4], BUS_WORD
  je .word
  call mpg_out
  jmp .sent
.word:
  call [g_gef_word]
.sent:
  lea rax, [bus_qh]                               ; a queue all gone out: empty again
  mov eax, [rax + rsi*4]
  lea rcx, [bus_qn]
  cmp eax, [rcx + rsi*4]
  jb .next
  lea rax, [bus_qh]
  mov dword [rax + rsi*4], 0
  mov dword [rcx + rsi*4], 0
  jmp .next
.done:
  mov [g_ge_cur], ebx
  mov dword [bus_drn], 0
  call bus_held
  add rsp, 32
  pop rdi
  pop rsi
  pop rbx
  ret

; bus_flush(): every queue out now, from the bus's GE's on round the GEs, each whole; then no GE has
; the bus (the next ENDPKT gives it to the GE after its own).  For a full queue, RESET and what the
; CP can't go on without (bus_unstick): the model's mistakes, none seen in the recorded traces.
bus_flush:
  push rbx
  push rsi
  push rdi
  push r12
  sub rsp, 40
  mov dword [bus_drn], 1
  mov r12d, [g_ge_cur]
  mov esi, [g_bus_tok]
  cmp esi, -1
  jne .start
  xor esi, esi
.start:
  xor ebx, ebx                                    ; GEs done
.ge:
  cmp ebx, [g_pipe_nge]
  jae .done
.rec:
  lea rax, [bus_qh]
  mov eax, [rax + rsi*4]
  lea rcx, [bus_qn]
  cmp eax, [rcx + rsi*4]
  jae .empty
  lea rcx, [bus_qh]
  inc dword [rcx + rsi*4]
  imul edi, esi, BUS_QMAX
  add edi, eax
  shl rdi, 4
  add rdi, [bus_q_ptr]
  mov [g_ge_cur], esi
  mov ecx, [rdi]
  mov rdx, [rdi + 8]
  cmp dword [rdi + 4], BUS_WORD
  je .word
  call mpg_out
  jmp .rec
.word:
  call [g_gef_word]
  jmp .rec
.empty:
  lea rax, [bus_qh]
  mov dword [rax + rsi*4], 0
  lea rax, [bus_qn]
  mov dword [rax + rsi*4], 0
  inc esi
  cmp esi, [g_pipe_nge]
  jb .nx
  xor esi, esi
.nx:
  inc ebx
  jmp .ge
.done:
  mov [g_ge_cur], r12d
  mov dword [g_bus_tok], -1
  mov dword [bus_drn], 0
  call bus_held
  add rsp, 40
  pop r12
  pop rdi
  pop rsi
  pop rbx
  ret

; bus_check(ecx = the CP's current GE, edx = the command, r8d = 1 for a broadcast, r9d = the GEs
; dealt to since the last): GETEST_BUSLOG's (g_bus_verbose; gfx/cp.asm h_end, as it sends): at a
; broadcast with none dealt to since the last and no output waiting, every GE has finished, and the
; bus should be at the GE the CP deals to next; the first 64 times it isn't are logged.
bus_check:
  cmp dword [g_bus_verbose], 2
  jae .every
  test r8d, r8d
  jz .ret
  test r9d, r9d
  jnz .ret
  mov eax, [g_bus_tok]
  cmp eax, -1
  je .ret
  cmp eax, ecx
  je .ret
  xor r9d, r9d
.q:
  cmp r9d, [g_pipe_nge]
  jae .log
  lea rax, [bus_qn]
  cmp dword [rax + r9*4], 0
  jne .ret
  inc r9d
  jmp .q
.log:
  cmp dword [bus_nchk], 64
  jae .ret
  inc dword [bus_nchk]
  push rbx
  push rsi
  push rdi
  sub rsp, 32
  mov ebx, ecx
  mov esi, edx
  mov edi, r8d
  LOG "bus: apart: the CP's GE ", HEX32 ebx, ", the bus GE ", HEX32 dword [g_bus_tok], \
      ", command ", HEX32 esi, ", all ", HEX32 edi, NL
  add rsp, 32
  pop rdi
  pop rsi
  pop rbx
.ret:
  ret
.every:                                           ; (GETEST_BUSLOG=2: every send)
  push rbx
  push rsi
  push rdi
  push r12
  push r13
  sub rsp, 32
  mov ebx, ecx
  mov esi, edx
  mov edi, r8d
  mov r12d, r9d
  xor r13d, r13d                                  ; (each GE's records waiting, 4 bits each,
  xor ecx, ecx                                    ; GE 0 the lowest; 15 for 15 or more)
.sum:
  cmp ecx, [g_pipe_nge]
  jae .sumd
  lea rax, [bus_qn]
  mov edx, [rax + rcx*4]
  lea rax, [bus_qh]
  sub edx, [rax + rcx*4]
  mov eax, 15
  cmp edx, eax
  cmova edx, eax
  lea eax, [rcx*4]
  shlx rdx, rdx, rax
  or r13, rdx
  inc ecx
  jmp .sum
.sumd:
  LOG "bus: send, the CP's GE ", HEX32 ebx, ", the bus GE ", HEX32 dword [g_bus_tok], \
      ", command ", HEX32 esi, ", all ", HEX32 edi, ", dealt ", HEX32 r12d, ", waiting ", \
      HEX64 r13, NL
  add rsp, 32
  pop r13
  pop r12
  pop rdi
  pop rsi
  pop rbx
  ret

; u32 bus_unstick() -> eax = 1: output was waiting for the bus and went out now (bus_flush), 0: none.
; The CP's, where it would wait for a raster read that isn't queued (rb_take, h_tcopy): on the
; hardware the GE that reads has the bus, so a read waiting for it here is the model's mistake, and
; the CP would wait for ever.  Logged (with the holds' BUS_LOG).
bus_unstick:
  xor ecx, ecx
.ge:
  cmp ecx, [g_pipe_nge]
  jae .none
  lea rdx, [bus_qn]
  cmp dword [rdx + rcx*4], 0
  jne .some
  inc ecx
  jmp .ge
.some:
  sub rsp, 40
  cmp dword [bus_nlog], BUS_LOG
  jae .flush
  inc dword [bus_nlog]
  LOG "pipe: the CP waits for output that waits for the bus; every queue goes out now", NL
.flush:
  call bus_flush
  add rsp, 40
  mov eax, 1
  ret
.none:
  xor eax, eax
  ret

; feedcp(ecx = 0x11 / 0x12, edx = the word, r8d = high word): FeedCP; at FeedCPEnd the words
; go into the CP FIFO (see the header; the CP is running a handler or between commands - its
; run loop takes them next)
feedcp:
  test r8d, r8d
  jnz .out                                        ; (a high word: not seen)
  mov eax, [nfeed]
  cmp eax, FEED_MAX
  jae .full
  lea r9, [feed]
  mov [r9 + rax*4], edx
  inc dword [nfeed]
.full:
  cmp ecx, 0x12
  jne .out
  push rbx
  push rsi
  sub rsp, 40
  lea rsi, [feed]
  mov edx, [rsi]                                  ; the command
  and edx, 0x3ff
  xor r8d, r8d
  cmp dword [nfeed], 1
  jbe .one
  mov r8d, [rsi + 4]                              ; its own data word
.one:
  mov rcx, [cp_ptr]
  call cp_fifo
  mov ebx, 2
.data:
  cmp ebx, [nfeed]
  jae .fed
  mov rcx, [cp_ptr]
  xor edx, edx
  mov r8d, [rsi + rbx*4]
  call cp_fifo
  inc ebx
  jmp .data
.fed:
  call gw_feedcp_check                            ; (the GEs on threads: still in order?)
  mov dword [nfeed], 0
  add rsp, 40
  pop rsi
  pop rbx
.out:
  ret

; void pipe_fifo(u32 offset ecx, u32 data edx): a FIFO store.  With the pipe thread, into the
; ring (waiting for room: room), published with every g_pipe_pub-th (see the header's
; "Batches"); else run now.  (pstat: counted; a wait for room is timed; every 1024th store's
; ring index goes to the timeline, gfx/pstat.asm, when it is queued.)
pipe_fifo:
  inc qword [g_ps + CS_FIFO]
  cmp dword [g_pipe_threaded], 0
  jne .queue
  mov eax, [g_ps + CS_FIFO]                       ; (the timeline's position without the thread)
  mov [g_pipe_pos], eax
  jmp pipe_fifo_now
.queue:
  push rbx
  push rsi
  push rdi
  sub rsp, 32
  mov esi, ecx
  mov edi, edx
  mov ebx, [c_tail]                               ; (only this side writes it)
  mov eax, ebx
  sub eax, [c_head]
  cmp eax, PIPE_RING
  jb .put
  mov edx, 1
  call room
.put:
  mov eax, ebx
  and eax, PIPE_RING - 1
  mov rcx, [ring_ptr]
  mov [rcx + rax*8], esi
  mov [rcx + rax*8 + 4], edi
  lea eax, [rbx + 1]
  mov [c_tail], eax
  test ebx, 1023
  jnz .no_cp
  mov ecx, ebx
  call pstat_queued                               ; (keeps every register)
.no_cp:
  lea eax, [rbx + 1]
  sub eax, [c_pub]
  cmp eax, [g_pipe_pub]
  jb .out
  call pipe_publish
.out:
  add rsp, 32
  pop rdi
  pop rsi
  pop rbx
  ret

; room (pipe_fifo, pipe_fifo_n: ebx = c_tail, edx = n, the stores about to be queued): r_head
; read again; while the ring hasn't room for n more, the CPU side waits for the pipe, after
; publishing what it holds (the pipe can't free room it can't see).  pstat: the wait counted
; and timed.  Keeps rbx, rsi, rdi, rbp, r12-r15; clobbers the volatile registers.
room:
  push r12
  sub rsp, 32
  mov r12d, edx
  mov eax, [r_head]
  mov [c_head], eax
  mov eax, ebx
  sub eax, [c_head]
  add eax, r12d
  cmp eax, PIPE_RING
  jbe .ok
  call pipe_publish
  inc qword [g_ps + CS_FULLN]                     ; full: the pipe is a ring behind
  PS_TSC
  mov [full_t0], rax
.full:
  call cpu_wait
  mov eax, [r_head]
  mov [c_head], eax
  mov eax, ebx
  sub eax, [c_head]
  add eax, r12d
  cmp eax, PIPE_RING
  ja .full
  PS_TSC
  sub rax, [full_t0]
  add [g_ps + CS_FULLT], rax
.ok:
  add rsp, 32
  pop r12
  ret

; void pipe_publish(): (the CPU side) the stores queued so far go to the pipe thread: r_tail
; stored with xchg, a full fence before r_sleep is read (the thread stores r_sleep, then an
; mfence, then reads r_tail: one of the two sees the other's store), and the thread woken if it
; may be waiting: r_sleep taken back to 0 with xchg, and the event set by the publish that got
; its 1 alone.  Until the woken thread ran, every publish made after the first set the event
; again (the thread clears r_sleep once it runs): with the pipe thread ahead of the stores and
; each store published as made (-M), that was a SetEvent a store.  The event is auto-reset, and
; one set while the thread found the ring busy anyway ends its next wait at once, which then
; looks again.  pipe_fifo and pipe_fifo_n call it every g_pipe_pub stores, the host after each
; round of its CPUs' runs (host/b2r.asm), and pipe_sync and room before they wait.  Nothing
; to do with nothing queued since (or without the thread: nothing is ever queued).
; Keeps rbx, rsi, rdi, rbp, r12-r15; clobbers the volatile registers.
pipe_publish:
  mov eax, [c_tail]
  cmp eax, [c_pub]
  je .ret
  mov [c_pub], eax
  xchg [r_tail], eax
  cmp dword [r_sleep], 0
  je .ret
  xor eax, eax
  xchg [r_sleep], eax
  test eax, eax
  jz .ret
  sub rsp, 40
  mov rcx, [p_event]
  call SetEvent
  add rsp, 40
.ret:
  ret

; void pipe_fifo_n(u32 *pairs rcx, u32 n edx): n FIFO stores at once, {u32 offset, u32 data} each
; in order (n at least 1, at most PIPE_RING): sys/mpg.asm mpg_3way's line of a 3-way transfer,
; up to four words.  With the pipe thread they go into the ring together, published as
; pipe_fifo's are (the CPU side's device path; docs/re-threads.md).
; Otherwise each goes through pipe_fifo.  pstat counts each store, and a ring index that is a
; multiple of 1024 among them goes to the timeline, as pipe_fifo's do.
global pipe_fifo_n
pipe_fifo_n:
  push rbx
  push rsi
  push rdi
  sub rsp, 32
  mov rsi, rcx
  mov edi, edx
  cmp dword [g_pipe_threaded], 0
  jne .queue
  xor ebx, ebx
.one:
  mov ecx, [rsi + rbx*8]
  mov edx, [rsi + rbx*8 + 4]
  call pipe_fifo
  inc ebx
  cmp ebx, edi
  jb .one
  jmp .out
.queue:
  add [g_ps + CS_FIFO], rdi
  mov ebx, [c_tail]                               ; (only this side writes it)
  mov eax, ebx
  sub eax, [c_head]
  add eax, edi
  cmp eax, PIPE_RING
  jbe .put
  mov edx, edi                                    ; no room for all n as last seen
  call room
.put:
  mov rcx, [ring_ptr]
  xor edx, edx
.w:
  lea eax, [rbx + rdx]
  and eax, PIPE_RING - 1
  mov r8d, [rsi + rdx*8]
  mov r9d, [rsi + rdx*8 + 4]
  mov [rcx + rax*8], r8d
  mov [rcx + rax*8 + 4], r9d
  inc edx
  cmp edx, edi
  jb .w
.queued:                                          ; (pipe_give: they are in the ring already)
  lea eax, [rbx + rdi]
  mov [c_tail], eax
  mov ecx, ebx
  neg ecx
  and ecx, 1023                                   ; from the first to the next multiple of 1024
  cmp ecx, edi
  jae .no_cp
  add ecx, ebx
  call pstat_queued                               ; (keeps every register)
.no_cp:
  lea eax, [rbx + rdi]
  sub eax, [c_pub]
  cmp eax, [g_pipe_pub]
  jb .out
  call pipe_publish
.out:
  add rsp, 32
  pop rdi
  pop rsi
  pop rbx
  ret

; u64 *pipe_take(u32 n ecx), void pipe_give(u32 n ecx): FIFO stores that their maker writes where they
; go (2026-12-19: sys/fcg.asm makes a write gatherer's eight at a time).  pipe_take: the place for n of
; them (1 to PIPE_TAKE), {u32 offset, u32 data} each in order, and up to the next multiple of 8: in
; the ring itself, waiting for room if it must (room); in take_ptr's buffer where they would pass the
; ring's end, or without the pipe's thread.  pipe_give: the first n of what was written there (0:
; nothing) are stores made, as pipe_fifo_n's.  No other store comes between the two.
pipe_take:
  add ecx, 7
  and ecx, -8
  cmp dword [g_pipe_threaded], 0
  je .buffer
  mov eax, [c_tail]
  mov edx, eax
  sub edx, [c_head]
  add edx, ecx
  cmp edx, PIPE_RING
  ja .full
.place:                                           ; (eax = c_tail)
  and eax, PIPE_RING - 1
  lea edx, [rax + rcx]
  cmp edx, PIPE_RING
  ja .buffer
  mov dword [take_buf], 0
  shl rax, 3
  add rax, [ring_ptr]
  ret
.full:
  push rbx
  push rsi
  sub rsp, 40
  mov ebx, eax
  mov esi, ecx
  mov edx, ecx
  call room
  mov eax, ebx
  mov ecx, esi
  add rsp, 40
  pop rsi
  pop rbx
  jmp .place
.buffer:
  mov dword [take_buf], 1
  mov rax, [take_ptr]
  ret
pipe_give:
  test ecx, ecx
  jz .ret
  cmp dword [take_buf], 0
  jne .buffer
  push rbx
  push rsi
  push rdi
  sub rsp, 32
  mov edi, ecx
  mov ebx, [c_tail]
  add [g_ps + CS_FIFO], rdi
  jmp pipe_fifo_n.queued
.buffer:
  mov edx, ecx
  mov rcx, [take_ptr]
  jmp pipe_fifo_n
.ret:
  ret

; cpu_wait(): one turn of the CPU side's wait for the pipe: g_pipe_svc, then the rest of this
; time slice to anyone who wants it (the pipe thread has a core of its own when the host has
; one).  Clobbers the volatile registers.
cpu_wait:
  sub rsp, 40
  mov rax, [g_pipe_svc]
  test rax, rax
  jz .yield
  call rax
.yield:
  pause
  call SwitchToThread
  add rsp, 40
  ret

; void pipe_sync(): (the CPU side) wait until the pipe has run every queued store, then take the
; pipe lock: the pipe is idle until pipe_unlock.  Nothing without the thread.
; u32 pipe_busy(): non-zero while the ring holds stores the pipe thread hasn't finished (r_head
; moves only after a batch).  Any thread; a racy read, which is all its user needs: the system
; thread with -M (host/b2r.asm), which mustn't race an all-idle guest's time ahead while the
; pipe, on host time, still has work (a kernel waiting for the pipe would time out first).
pipe_busy:
  mov eax, [c_tail]                               ; (queued, published or not)
  sub eax, [r_head]
  ret

; u32 pipe_awake(): 1 while the pipe's thread runs stores or looks for the next, and so has a processor
; of the host.  Any thread, as pipe_busy.
pipe_awake:
  xor eax, eax
  cmp [r_sleep], eax
  sete al
  and eax, [g_pipe_threaded]
  ret

pipe_sync:
  cmp dword [g_pipe_threaded], 0
  je .ret
  sub rsp, 40
  inc qword [g_ps + CS_SYNCN]                     ; (pstat: counted and timed)
  PS_TSC
  mov [sync_t0], rax
.wait:
  call pipe_publish                               ; (what the CPU side holds: the pipe runs it)
  mov eax, [r_head]
  cmp eax, [c_tail]
  je .idle
  call cpu_wait
  jmp .wait
.idle:
  lock inc dword [p_want]                         ; (the batch that emptied the ring stored
  lea rcx, [p_lock]                               ; r_head under the lock: it is over now)
  call AcquireSRWLockExclusive
  lock dec dword [p_want]
  PS_TSC
  sub rax, [sync_t0]
  add [g_ps + CS_SYNCT], rax
  add rsp, 40
.ret:
  ret

; void pipe_lock() / pipe_unlock(); u32 pipe_trylock() -> eax = 1 taken.  The pipe lock, either
; side; nothing without the thread (trylock: 1).  Clobber the volatile registers.  (p_want: the
; pipe thread's own pipe_lock, in oq_put, counts too, harmlessly: it isn't in its loop then.)
pipe_lock:
  cmp dword [g_pipe_threaded], 0
  je .ret
  sub rsp, 40
  lock inc dword [p_want]
  lea rcx, [p_lock]
  call AcquireSRWLockExclusive
  lock dec dword [p_want]
  add rsp, 40
.ret:
  ret

pipe_unlock:
  cmp dword [g_pipe_threaded], 0
  je .ret
  sub rsp, 40
  lea rcx, [p_lock]
  call ReleaseSRWLockExclusive
  add rsp, 40
.ret:
  ret

pipe_trylock:
  mov eax, 1
  cmp dword [g_pipe_threaded], 0
  je .ret
  sub rsp, 40
  lea rcx, [p_lock]
  call TryAcquireSRWLockExclusive
  movzx eax, al
  add rsp, 40
.ret:
  ret

; u32 pipe_start() -> eax = 1 started: the pipe thread (after pipe_init and the windows'
; screen_init; the caller has set g_pipe_frame and g_pipe_svc).  From here the pipe and Vulkan are
; the thread's, but under the lock.
pipe_start:
  push rbx
  sub rsp, 48
  xor ecx, ecx
  xor edx, edx                                    ; auto-reset
  xor r8d, r8d                                    ; not signalled
  xor r9d, r9d
  call CreateEventA
  test rax, rax
  jz .fail
  mov [p_event], rax
  xor ecx, ecx                                    ; the empty ring's timer (idle_wait; 0 if
  xor edx, edx                                    ; Windows has no high-resolution timers)
  mov r8d, 2                                      ; CREATE_WAITABLE_TIMER_HIGH_RESOLUTION
  mov r9d, 0x1f0003                               ; TIMER_ALL_ACCESS
  call CreateWaitableTimerExW
  mov [p_timer], rax
  mov dword [r_quit], 0
  mov dword [g_pipe_threaded], 1                  ; (before the first store can be queued)
  lea rcx, [pipe_thread]
  mov rdx, rbp                                    ; (its argument: the pipe)
  mov r8d, PIPE_STACK                             ; (its stack's reservation)
  call os_thread
  test rax, rax
  jz .nothread
  mov [p_thread], rax
  LOG "pipe: on its own host thread (-H)", NL
  mov eax, 1
  jmp .out
.nothread:
  mov dword [g_pipe_threaded], 0
.fail:
  xor eax, eax
.out:
  add rsp, 48
  pop rbx
  ret

; void pipe_stop(): (the CPU side, the end of the run) the queued stores run, the thread ends;
; everything is this thread's again
pipe_stop:
  cmp dword [g_pipe_threaded], 0
  je .ret
  sub rsp, 40
  call pipe_sync
  mov dword [r_quit], 1
  lea rcx, [p_lock]
  call ReleaseSRWLockExclusive
  mov rcx, [p_event]
  call SetEvent
  mov rcx, [p_thread]
  mov edx, -1                                     ; INFINITE
  call WaitForSingleObject
  mov rcx, [p_thread]
  call CloseHandle
  mov rcx, [p_timer]
  test rcx, rcx
  jz .notimer
  call CloseHandle
  mov qword [p_timer], 0
.notimer:
  mov dword [g_pipe_threaded], 0
  mov eax, [g_pipe_no]
  lea rcx, [g_log_tid]
  mov dword [rcx + rax*4], 0
  add rsp, 40
.ret:
  jmp gw_stop                                     ; (the GEs' threads, if they run: last)

; u32 pipe_workers() -> eax = 1: the GEs on threads of their own (gfx/gework.asm), before any
; FIFO store; after pipe_start when there is a pipe thread
pipe_workers:
  sub rsp, 40
  lea rcx, [geps]
  mov edx, [g_pipe_nge]
  call gw_start
  add rsp, 40
  ret

; DWORD pipe_thread(void *): run the ring's stores, PIPE_BATCH per hold of the lock; between
; batches and while the ring is empty, g_pipe_frame.  The empty ring's wait: r_sleep set, a fence,
; the ring looked at again, then the event (pipe_publish stores r_tail with xchg before it looks
; at r_sleep: one of the two sees the other's store).  Before that, if it has just run stores, the
; thread looks at the ring a while longer: while something draws, the next batch is mostly a few us
; away, and going to sleep and being woken costs both threads more than that (the maker's SetEvent
; some 5 us, 100 times in a game's frame).  How long goes by its last sleeps (2026-12-19; until then
; PIPE_SPIN always): after one that stores ended within PIPE_SOON it looks for twice as long, up to
; PIPE_LOOK, and after a longer one half as long, down to PIPE_SPIN.  So it stays awake through the
; gaps in a game's frame, and a cursor's or a clock's few words, far apart, bring no long look.
; PIPE_SPIN, too, when the host has no processor to spare (g_pipe_spare).
; pstat: the time of each stage goes to its counter (LAP): the lock's waits PS_LOCK, the batches
; PS_WORK, g_pipe_frame PS_FRAME, the empty ring PS_SLEEP, letting the CPU side lock first
; PS_YIELD; g_pipe_pos is the store being run (the timeline's swaps).
pipe_thread:
  push rbx
  push rsi
  push rdi
  push r12
  sub rsp, 40
  xor r12d, r12d                                  ; 1: it has run stores since it last waited
  mov rbp, rcx                                    ; the pipe
  call GetCurrentThreadId
  mov edx, [g_pipe_no]
  lea rcx, [g_log_tid]
  mov [rcx + rdx*4], eax                          ; (this thread's log lines: sys/log.asm)
.loop:
  cmp dword [r_quit], 0
  jne .quit
  mov esi, [r_head]
  cmp esi, [r_tail]
  jne .work
  PS_TSC                                          ; empty: the frame, then wait
  mov [pt_t], rax
  lea rcx, [p_lock]
  call AcquireSRWLockExclusive
  LAP PS_LOCK
  call frame
  LAP PS_FRAME
  lea rcx, [p_lock]
  call ReleaseSRWLockExclusive
  test r12d, r12d                                 ; (no store since it last looked: the timer has
  jz .sleep                                       ; ended the wait)
  xor r12d, r12d
  mov ecx, PIPE_SPIN
  cmp dword [g_pipe_spare], 0
  je .look
  mov rcx, [look_len]
.look:
  PS_TSC
  lea rdi, [rax + rcx]
.spin:
  pause
  cmp esi, [r_tail]
  jne .spun
  PS_TSC
  cmp rax, rdi
  jb .spin
  mov [slept_at], rax
.sleep:
  mov dword [r_sleep], 1
  mfence
  mov eax, [r_head]
  cmp eax, [r_tail]
  jne .awake
  cmp dword [r_quit], 0
  jne .awake
  call idle_wait
.awake:
  mov dword [r_sleep], 0
  cmp esi, [r_tail]
  je .spun
  PS_TSC                                          ; stores have ended it: how long was it?
  sub rax, [slept_at]
  mov rcx, [look_len]
  lea rdx, [rcx + rcx]
  shr rcx, 1
  cmp rax, PIPE_SOON
  cmovb rcx, rdx
  mov eax, PIPE_SPIN
  cmp rcx, rax
  cmovb rcx, rax
  mov eax, PIPE_LOOK
  cmp rcx, rax
  cmova rcx, rax
  mov [look_len], rcx
.spun:
  LAP PS_SLEEP
  jmp .loop
.work:
  cmp dword [p_want], 0                           ; the CPU side waits for the lock: it first
  je .take
  PS_TSC
  mov [pt_t], rax
.want:
  pause
  cmp dword [p_want], 0
  jne .want
  LAP PS_YIELD
.take:
  PS_TSC
  mov [pt_t], rax
  lea rcx, [p_lock]
  call AcquireSRWLockExclusive
  LAP PS_LOCK
  mov r12d, 1
  mov edi, PIPE_BATCH
  mov ebx, [r_tail]                               ; ebx: the stores queued as far as this thread
.entry:                                           ; knows; r_tail is read again once they are run
                                                  ; (the CPU side moves it with every store or
                                                  ; batch, which takes its cache line away: a miss
                                                  ; each time it is read)
  mov eax, esi                                    ; a run of them, up to the ring's end
  and eax, PIPE_RING - 1
  mov rcx, [ring_ptr]
  lea rcx, [rcx + rax*8]
  mov edx, PIPE_RING
  sub edx, eax
  mov eax, ebx
  sub eax, esi
  cmp edx, eax
  cmova edx, eax
  cmp edx, edi
  cmova edx, edi
  mov r8d, esi
  call pipe_run
  add esi, eax
  sub edi, eax
  jz .batch
  cmp esi, ebx
  jne .entry
  mov ebx, [r_tail]
  cmp esi, ebx
  jne .entry
.batch:
  cmp esi, [r_tail]                               ; (the GEs on threads of their own: with the
  jne .counted                                    ; ring empty, every send merged before r_head
  call gw_drain                                   ; says so - pipe_sync waits for that; with more
.counted:                                         ; queued the workers keep going)
  mov [r_head], esi
  LAP PS_WORK
  inc qword [g_pps + PS_BATCH]
  mov eax, PIPE_BATCH
  sub eax, edi
  add [g_pps + PS_STORES], rax
  call frame
  LAP PS_FRAME
  lea rcx, [p_lock]
  call ReleaseSRWLockExclusive
  mov rax, [g_pipe_msgs]
  test rax, rax
  jz .loop
  call rax
  jmp .loop
.quit:
  call log_flush                                  ; (this thread's last part line)
  xor eax, eax
  add rsp, 40
  pop r12
  pop rdi
  pop rsi
  pop rbx
  ret

; u32 pipe_run(const u64 *entries rcx, u32 n edx (1 or more), u32 position r8d) -> eax: the first of n
; FIFO stores carried out (an entry: the store's address, whose bits 12:3 are the command's number,
; and its word): as many as venice HLE takes at once when it has the pipe and no load is going on
; (gfx/hle.asm hle_run; pipe_fifo_now's rules), else one.  position: g_pipe_pos of the first.  For
; the pipe's thread, and for getest, whose replays on one thread then draw as that thread does
pipe_run:
  push rsi
  push rdi
  sub rsp, 40
  mov rsi, rcx
  mov edi, r8d
  mov eax, [dcmd]
  or eax, [img_new]
  jnz .one
  cmp dword [g_hle_on], 1
  jne .one
  cmp dword [ctag], TAG_GELOAD
  je .one
  call hle_run
  test eax, eax
  jnz .out
.one:
  mov [g_pipe_pos], edi
  mov ecx, [rsi]
  mov edx, [rsi + 4]
  call pipe_fifo_now
  mov eax, 1
.out:
  add rsp, 40
  pop rdi
  pop rsi
  ret

; frame(): g_pipe_frame, if set (the lock held)
frame:
  mov rax, [g_pipe_frame]
  test rax, rax
  jz .ret
  sub rsp, 40
  call rax
  add rsp, 40
.ret:
  ret

; idle_wait(): the empty ring's wait, until a store comes (p_event) or g_pipe_wait has passed: on
; p_timer, a high-resolution timer, since a WaitForSingleObject timeout is counted in the system
; timer's ticks (15.6 ms unless the process raises the resolution), too coarse for presents at the
; desktop's refresh.  Without the timer, the plain wait of PIPE_WAIT_MS.
idle_wait:
  sub rsp, 56
  mov rcx, [p_timer]
  test rcx, rcx
  jz .plain
  mov eax, [g_pipe_wait]
  neg rax                                         ; (relative)
  mov [rsp + 48], rax
  lea rdx, [rsp + 48]
  xor r8d, r8d                                    ; no period
  xor r9d, r9d                                    ; no completion routine
  mov qword [rsp + 32], 0
  mov qword [rsp + 40], 0                         ; (no resume)
  call SetWaitableTimer
  test eax, eax
  jz .plain
  mov ecx, 2
  lea rdx, [p_event]                              ; p_event, p_timer
  xor r8d, r8d                                    ; either
  mov r9d, -1                                     ; INFINITE
  call WaitForMultipleObjects
  jmp .out
.plain:
  mov rcx, [p_event]
  mov edx, PIPE_WAIT_MS
  call WaitForSingleObject
.out:
  add rsp, 56
  ret

; load_tag(ecx = a command's tag) -> eax: the tag, with the three commands that load the GEs' code
; under the Crimson's numbers, which everything here knows them by: the RealityEngine2's fcg_cp.u has
; GE_BOOTSTRAP as 0x327, GE_GOTO as 0x343 and GE_LOAD as 0x32B, and other commands as 0x303-0x305,
; which come out as 0 (SGI's cmds60.h names, CONFIRMED in the IO4 PROM, the 6.5.22 driver and
; gfxinit).  The CP load is 0x3F7 in both.  Keeps every other register.
load_tag:
  mov eax, ecx
  cmp dword [g_fcg], 0
  je .ret
  cmp ecx, 0x327
  je .boot
  cmp ecx, 0x343
  je .goto
  cmp ecx, 0x32b
  je .load
  sub eax, TAG_GEBOOT
  cmp eax, TAG_GELOAD - TAG_GEBOOT
  jbe .other
  mov eax, ecx
.ret:
  ret
.boot:
  mov eax, TAG_GEBOOT
  ret
.goto:
  mov eax, TAG_GEGOTO
  ret
.load:
  mov eax, TAG_GELOAD
  ret
.other:
  xor eax, eax
  ret

; ucode_note(ecx = tag, edx = the word): p.hi 03 / 04 / 05 to gfx/hle.asm's hle_ucode (which ge.u;
; at GE_GOTO where the kept entries go: hold_flush)
ucode_note:
  lea eax, [rcx - TAG_GEBOOT]
  cmp eax, TAG_GELOAD - TAG_GEBOOT
  ja .ret
  sub rsp, 40
  call hle_ucode
  test eax, eax
  jz .none
  mov ecx, eax
  call hold_flush                                 ; (1: to the HLE, 2: to the CP)
.none:
  add rsp, 40
.ret:
  ret

; hold_flush(ecx = 1 to the HLE, 2 to the CP): the entries the pipe kept while it held (see the
; header), in order, as pipe_fifo_now's .route sends them
hold_flush:
  push rbx
  push rsi
  push rdi
  push r12
  sub rsp, 40
  mov r12d, ecx
  xor edi, edi
.one:
  cmp edi, [hold_n]
  jae .done
  mov rax, [hold_ptr]
  mov ebx, [rax + rdi*8]
  mov esi, [rax + rdi*8 + 4]
  inc edi
  cmp r12d, 1
  jne .cp
  mov ecx, ebx
  mov edx, esi
  call hle_fifo
  jmp .one
.cp:
  mov rcx, [cp_ptr]
  cmp dword [rcx + cp_t.loaded], 0
  je .one
  inc dword [g_cp_cpufifo]
  mov edx, ebx
  mov r8d, esi
  call cp_fifo
  mov rcx, [cp_ptr]
  call cp_run
  jmp .one
.done:
  mov dword [hold_n], 0
  add rsp, 40
  pop r12
  pop rdi
  pop rsi
  pop rbx
  ret

; hold_abandon(): the hold ends without GE_GOTO (a command not of the bootstrap, a CP load, or
; HOLD_MAX entries): the CP gets what was kept and has the pipe, logged
hold_abandon:
  sub rsp, 40
  mov dword [g_hle_on], 0
  LOG "hle: gfxinit's bootstrap ended without GE_GOTO: venice JIT has the pipe", NL
  mov ecx, 2
  call hold_flush
  add rsp, 40
  ret

; pipe_fifo_now(u32 offset ecx, u32 data edx): the store, run (the CP, the GEs, the raster)
pipe_fifo_now:
  push rbx
  push rsi
  sub rsp, 40
  FIELD ebx, ecx, 3, 0x3ff                        ; tag
  mov esi, edx
  test ebx, ebx
  jz .data
  ; a command: a direct one in progress ends
  mov dword [dcmd], 0
  mov ecx, ebx
  call load_tag
  mov [ctag], eax
  mov ecx, eax
  mov edx, esi
  call ucode_note
  cmp ebx, TAG_CPLOAD
  je .direct
  jmp .to_cp
.direct:
  cmp dword [g_hle_on], 2                         ; (a CP load while the pipe holds: the CP gets
  jne .direct_run                                 ; what was kept first)
  call hold_abandon
.direct_run:
  mov rax, [cp_ptr]
  cmp dword [rax + cp_t.running], 0               ; (a handler waiting for data is dropped)
  je .direct_ok
  mov dword [rax + cp_t.running], 0
.direct_ok:
  cmp dword [img_new], 0                          ; an image's first load: its hash begins
  jne .direct_more                                ; (gfx/hle.asm)
  call hle_cpnew
.direct_more:
  mov [dcmd], ebx
  mov dword [dpos], 0
  mov dword [img_new], 1                          ; (the next command: hle_image)
  jmp .direct_word                                ; its own data word is the first
.data:
  cmp dword [dcmd], 0
  jne .direct_word
  cmp dword [ctag], TAG_GELOAD                    ; (ge.u's words: hle_ucode)
  jne .to_cp
  mov ecx, TAG_GELOAD
  mov edx, esi
  call ucode_note
.to_cp:
  cmp dword [img_new], 0                          ; the first command after a CP load (a data
  je .route                                       ; word can't be: the load takes them until a
  mov dword [img_new], 0                          ; tagged store ends it): venice HLE or JIT for
  mov rcx, [cp_ptr]                               ; the image now in the RAM (gfx/hle.asm)
  call hle_image
.route:
  mov eax, [g_hle_on]
  test eax, eax
  jz .to_cp_now
  cmp eax, 1
  je .to_hle
  test ebx, ebx                                   ; 2: the pipe holds (see the header): kept,
  jz .keep                                        ; while it is gfxinit's bootstrap (p.hi 01, 02,
  mov eax, [ctag]                                 ; 03 and 05: GE_GOTO comes through ucode_note,
  cmp eax, 0x301                                  ; and has ended the hold before it gets here)
  je .keep
  cmp eax, 0x302
  je .keep
  cmp eax, TAG_GEBOOT
  je .keep
  cmp eax, TAG_GELOAD
  je .keep
.abandon:
  call hold_abandon                               ; (this entry then goes to the CP too)
  jmp .to_cp_now
.keep:
  mov eax, [hold_n]
  cmp eax, HOLD_MAX
  jae .abandon
  mov rcx, [hold_ptr]
  mov [rcx + rax*8], ebx
  mov [rcx + rax*8 + 4], esi
  inc dword [hold_n]
  jmp .out
.to_cp_now:
  mov rcx, [cp_ptr]
  cmp dword [rcx + cp_t.loaded], 0
  je .out                                         ; no ucode yet: dropped
  inc dword [g_cp_cpufifo]
  mov edx, ebx
  mov r8d, esi
  call cp_fifo
  mov rcx, [cp_ptr]
  call cp_run
  jmp .out
.to_hle:                                          ; venice HLE has the pipe (gfx/hle.asm): the
  mov ecx, ebx                                    ; entry goes there, not to the CP
  mov edx, esi
  call hle_fifo
  jmp .out

.direct_word:                                     ; (the CP load: each word but the padding is
  mov eax, [dpos]                                 ; hashed, gfx/hle.asm hle_cpword)
  inc dword [dpos]
  test eax, eax
  jz .d_addr
  cmp eax, 1
  je .d_count
  dec eax
  dec eax                                         ; word index
  cmp eax, [dcount]
  jae .out                                        ; padding
  mov ecx, esi
  call hle_cpword
  mov eax, [dpos]
  sub eax, 3                                      ; (the word index again)
  mov [dword_in], esi
  mov rcx, [cp_ptr]
  mov edx, [daddr]
  add edx, eax
  lea r8, [dword_in]
  mov r9d, 1
  call cp_load
  jmp .out
.d_addr:
  mov [daddr], esi
  mov ecx, esi
  call hle_cpword
  jmp .out
.d_count:
  mov [dcount], esi
  mov ecx, esi
  call hle_cpword
  jmp .out

.out:
  add rsp, 40
  pop rsi
  pop rbx
  ret

; u32 pipe_cut(u32 offset ecx) -> eax: getest -c (gfx/test/getest.asm), a cut just before the tagged
; store at ecx goes to pipe_fifo: the pipe as a replay that stopped before that store leaves it
; (getest -r's end: hle_finish ends venice HLE's command in progress), without changing what the
; store and everything after it do.  When the store will go straight to hle_fifo (g_hle_on = 1, not
; the first command after a CP load, whose hle_image comes first, and not a CP load or a p.hi
; 03-05, whose ucode_note can change the HLE first) the command in progress ends here, as the
; store would end it before anything else (hle_cut): 0.  Otherwise it stays in progress, as the
; store leaves it: its tag (0: none), a frame that lacks what a replay stopped here would carry out
; (getest logs it).  The CP and the GEs need nothing: each GE run ends with gef_flush (gfx/cp.asm
; send_run), so no word waits in the GEF between stores.
pipe_cut:
  shr ecx, 3
  and ecx, 0x3ff                                  ; tag
  xor edx, edx                                    ; (the store goes to the HLE: 1)
  cmp ecx, TAG_CPLOAD
  je .go
  call load_tag
  sub eax, TAG_GEBOOT
  cmp eax, TAG_GELOAD - TAG_GEBOOT
  jbe .go
  cmp dword [img_new], 0
  jne .go
  cmp dword [g_hle_on], 1
  sete dl
.go:
  jmp hle_cut

PIPE_STATE_FITS PS_PIPE
