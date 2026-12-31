;
; gework.asm - the GEs on threads of their own (docs/re-threads.md)
;
; ════════════════════════════════════════════════════════════════════════════════════════════════
;  Without this file the pipe thread runs everything behind the FIFO in one line: the CP deals a
;  packet (cp.asm send_run), the GE it went to runs until it waits again, the GEF converts what
;  it stored and the raster turns that into records, and only then does the CP go on.  The
;  GE runs were measured at 78% of that thread on the 3D load (docs/perf-ledger.md).  The hardware
;  has 8 independent i860s (a RealityEngine2 12); here each GE gets a host thread (a worker) and the
;  pipe thread keeps what has an order: the CP, and everything after the GEs.
;
;  The sends.  In worker mode send_run hands its packet to gw_send_run, which puts it in the send
;  ring (gws_t: the GE, the command, the slots) and on that GE's queue, and returns: the CP deals
;  on without waiting.  A worker takes its GE's sends one at a time, in order, and for each does
;  exactly what send_run did: ge_send, then ge_run until the GE waits again.  So every GE sees the
;  same packets, one at a time, as on one thread; the sends of different GEs overlap.
;  A broadcast whose packets are all the same (cp.asm h_end, a command on the safe list) is one
;  entry, gw_send_all, on every worker's queue: gws_t.n GEs from gws_t.ge on, the order the CP's
;  separate sends had.  IRIX 6.2's frame-buffer-to-texture copy is such: shad sends 8,192 a
;  512 x 512 copy, and most of them only to be skipped (ge.u's 0xFFE7C600 pops a packet in 3
;  units), so dealing them one GE at a time was what its frames waited for (2026-11-26,
;  docs/ip17.md).  The copy's are all the same packet, so a run of them is one entry of up to
;  GW_REP runs, published as it ends (gw_send_all: repeated broadcasts).
;
;  Done.  A worker ends each send with its records' end and the run's units in its completion
;  ring (gw_t.comp, a 16-byte entry per send, in the order it took them), the send's tag last:
;  its sends so far + 1.  The merge counts each worker's sends merged (m_cnt) and looks only at
;  the next entry's tag, so a worker's ring is read four sends to a line, and nothing goes back
;  the other way (the send ring's entry is the CP's again once every GE named in it is merged).
;
;  The output.  Each GE has its own GEF output register, so the GEF conversion runs on the
;  worker: its raster-side stores go through gef.asm assembled for this (gefw.obj: the register
;  at [rbp], the worker's gw_t.gef), and the words that conversion sends, and the GE's stores to
;  the MPG side, go into the worker's record ring, 16 bytes each (a register or address, a kind,
;  the value).  The worker ends each run with gefw_flush, as send_run ended it with gef_flush.  The
;  merge (gw_merge, on the pipe thread) takes the sends in the order the CP made them and puts
;  each one's records through: a word to g_gef_word (the raster), an MPG-side store to pipe_out.
;  The raster, the MPG side (GEF messages, ODMA, VC writes), FeedCP and the raster's readbacks
;  therefore all happen in the serial order, on the pipe thread, and the pipe's output is the same
;  word for word (getest GETEST_GW against plain -t, with GETEST_WORDS and GETEST_MPGW).
;
;  What can't be dealt ahead.  Two of a GE's outputs come back into the CP:
;    FeedCP (MPG-side 0x11 / 0x12: gfx/pipe.asm feedcp) puts entries into the CP's FIFO.  On one
;      thread they land before the next store from the CPU side; here the CP may already have
;      taken more.
;    A raster read (0x4194 = 0xC: raster.asm -> g_raster_readback -> cp.asm cp_readback) queues
;      the rectangle the CP's stream then reads.
;  The CP waits for the merge (gw_drain) where it would read either: h_stream finds no readback
;  rectangle queued, and after a send whose command isn't on the safe list (gw_safe, below: the
;  commands that never fed back in any recorded trace - all but one of 218, over 1 G sends).  If
;  a FeedCP still comes from a send the CP has run past (a command wrongly on the list), the
;  merge says so in the log, once.  (The one time it did, 2026-11-12, it named 0x294, and the
;  list was right: the merge had replayed the next send's records as that one's.  Fixed in
;  gw_merge, whose comment has it.)
;  And the pipe thread drains when a batch leaves the ring empty, before it stores r_head
;  (gfx/pipe.asm pipe_thread), and at RESET (pipe_reset): pipe_sync, which waits for the ring to
;  empty, and RESET see every send merged.  With more queued after a batch the workers keep going,
;  and a present between batches (g_pipe_frame) shows what has been merged so far.
;
;  The translations.  A pipe's GEs share one table and arena (i860jit.asm).  Lookups take no lock:
;  a hash entry is written code first, then pc and mode in one store (HASH_PUT), and never changed
;  until a flush.  An exit is linked to the next block by one store into its jmp, which other GEs
;  may be running: EMIT_EXIT has the rule.  Making one is serialised by gw_tr_lock, a spin
;  lock: translations are rare once the ucode runs (ideas1: 5,300 for 3.3 M sends).  (An SRWLOCK
;  there, on 2026-11-10, left seven workers waiting in AcquireSRWLockExclusive on a lock taken
;  and released twice and held by nobody, every time, from the PROM's first GE bootstrap: not
;  understood.)  A flush (code DRAM written, the arena full) drops what other GEs may be running,
;  so it waits until no other worker is inside ge_run (gw_flush_begin): the busy flags, each
;  worker's own.  A worker waiting for room in its record ring is inside ge_run, and the merge it
;  waits for may be waiting for the flushing GE's send, so the merge then moves the ring's
;  records out of the way (gw_spill).  Without that, until 2026-12-11, the three waited for each
;  other for ever, in a boot now and then: GEs not far into a microcode load, whose stores flush,
;  and one already in the textport program, whose first run stores more than its ring holds (a
;  run of bt2.mpgtrace's stores 655,888).
;
;  Waiting.  A worker with nothing queued spins for GW_SPIN pauses, giving way to any other
;  thread on its processor every GW_YIELD + 1, then sleeps on its event; the CP sets the event
;  only when the worker said it sleeps (the pipe thread's own scheme, pipe.asm).  The merge
;  spins: a send takes about half a microsecond.  The 3D load (2026-11-10, perf-ledger.md):
;  4000 pauses, no giving way: 140 swaps a second for 5.6 host cores (gw2a); 2048 giving way:
;  162-165 for 3.4 (gwC, gwE); 512: 168.5 for 3.1 (gwF); 128: 153 for 3.5, the pipe thread
;  waking sleeping workers at most sends (gwG).
;
;  Records.  A worker's ring holds GW_RECS records.  When it fills (a run storing that much while
;  the merge is behind), the worker publishes what it wrote and waits for the merge, which takes
;  the head send's records as they come, or moves them out (gw_spill).
;
;  Sharing.  Every worker reads g_gw_on's line in its runs: nothing on it may be written while
;  they run.  With g_cp_cpufifo and the send counters on that line the merge's
;  ideas1.mpgtrace took 2.2 s, the same as one thread; on lines of their own, 1.1 s.
;
;  Measured (getest -t, GETEST_NOLOG, 2026-11-10, the Ryzen 9 9950X3D): ideas1.mpgtrace 2.0 s on
;  one thread, 1.1 s with the 8 GEs on workers; the 3D load's trace (build/perf/load3d.mpgtrace,
;  51.9 M sends) 33.2 s and 15.7 s.  The pipe thread was then the limit: of its 15.7 s, 6.8 s was
;  the merge's replay of 787 M records (the GEF conversion and the raster), 5.6 s the CP and
;  feeding it, 2.3 s dealing, 1.0 s waiting for the oldest send.  With the GEF conversion moved
;  onto the workers: ideas1 0.93 s, the 3D load's trace 12.7 s (34.3 s on one thread: 2.7x).
; ════════════════════════════════════════════════════════════════════════════════════════════════
;

%include "gfx.inc"
%include "pstat.inc"
%include "short.inc"                              ; (sys/: shorter instructions)
%include "logf.inc"                               ; (sys/: LOG)

default rel
bits 64

extern CreateEventA, SetEvent, WaitForSingleObject, CloseHandle
extern os_thread, os_valloc, os_vfree             ; (sys/osutil.asm)
extern SwitchToThread
extern log_str, log_hex32, log_dec, log_nl
PIPE_EXTERN g_pps                                 ; (gfx/pstat.asm)
extern gefw_store, gefw_store64, gefw_flush       ; (gef.asm -dGEF_W)
extern gefw_conv, gefw_reset
PIPE_EXTERN g_gef_word                            ; (gef.asm)
extern g_bus_on, bus_hold                         ; (gfx/pipe.asm: the output bus)
PIPE_EXTERN g_bus_tok
PIPE_EXTERN g_ge_cur, g_ge_cmd                    ; (gfx/cp.asm)
PIPE_EXTERN g_ge_out, g_ge_out64, g_ge_ras        ; (gfx/i860jit.asm)

global g_gw_on, gw_start, gw_stop, gw_send_run, gw_send_all, gw_safe, gw_drain, gw_busy
global gw_tr_lock, gw_tr_unlock, gw_flush_begin, gw_flush_end, g_cp_cpufifo

GW_SENDS     equ 4096                             ; sends dealt and not merged, at most
GW_REP       equ 8                                ; runs of one repeated broadcast entry, at most
GW_COMP      equ GW_SENDS * GW_REP                ; a worker's completion ring: room for every run
GW_RECS      equ 1 << 17                          ; records per worker (2 MiB)
GW_SPILLS    equ 64                               ; rings' worth of records moved out, at most
GW_SPIN      equ 512                              ; pauses before a worker sleeps ...
GW_YIELD     equ 127                              ; ... giving way every 128 (SwitchToThread)
GW_STACK     equ 1 << 20

REC_OUT      equ 1                                ; an MPG-side store, for pipe_out
REC_WORD     equ 2                                ; a raster word (register, 48 bits), for g_gef_word

struc gws_t                                       ; a send (the ring: gw_sends; only the CP writes it)
  .ge:     resd 1                                 ; the GE; a broadcast's first, in the merge's order
  .n:      resd 1                                 ; 1, or a broadcast's GEs: every one, from .ge on
  .cmd:    resd 1
  .mask:   resd 1
  .fifo:   resd 1                                 ; g_cp_cpufifo when it was dealt (FeedCP check)
  .rep:    resd 1                                 ; its runs: 1, or a repeated broadcast's (gw_send_all)
  .strm:   resd 1                                 ; the packet's stream entries and the CP's default
  .defc:   resd 1                                 ; command (ge_send)
           resd 8
  .words:  resd 32                                ; the packet's slots
endstruc                                          ; 192 bytes

struc gwc_t                                       ; a worker's completion (gw_t.comp: GW_COMP)
  .rend:   resq 1                                 ; its record count after the send's run
  .units:  resd 1                                 ; the run's units (the low 32 bits: pstat's)
  .tag:    resd 1                                 ; the worker's sends taken, this one too: last
endstruc                                          ; 16 bytes

struc gwp_t                                       ; a ring's records, moved out of it (gw_spill)
  .next:   resq 1                                 ; the worker's next, or 0
  .first:  resq 1                                 ; the first one's number, ...
  .end:    resq 1                                 ; ... and the one past the last
           resq 1
  .recs:                                          ; GW_RECS records
endstruc

struc gw_t                                        ; a worker
  .qtail:  resd 1                                 ; (the CP) sends on this GE's queue so far
           resd 15
  .sleep:  resd 1                                 ; (the worker) 1 while it waits on .event
           resd 15
  .busy:   resd 1                                 ; (the worker) 1 inside ge_run
  .qhead:  resd 1                                 ; queue entries it has taken
  .done:   resd 1                                 ; sends it has run (a repeated entry's each): its
           resd 1                                 ; completions, and the next one's tag - 1
  .wcur:   resq 1                                 ; records written
  .wlim:   resq 1                                 ; wcur runs up to this before it looks at rpos
  .wpos:   resq 1                                 ; records published (after each run; full ring)
  .gef:    resb GEFW_SIZE                         ; its GE's GEF output state (gefw.obj, at rbp)
  .rpos:   resq 1                                 ; (the merge) records gone from the ring
  .mpos:   resq 1                                 ; records replayed: .rpos, but for those in ...
  .spill:  resq 1                                 ; ... what gw_spill moved out, the oldest first,
  .spillt: resq 1                                 ; and the newest
           resq 4
  .ge:     resq 1                                 ; (set once)
  .event:  resq 1
  .thread: resq 1
  .index:  resd 1
           resd 1
  .pipe:   resq 1                                 ; the pipe's state: rbp in its code
  .comp:   resq 1                                 ; its completions, GW_COMP: it writes, the merge reads
  .q:      resd GW_SENDS                          ; the send ring's indices of this GE's sends
           alignb 4096
  .recs:   resb GW_RECS * 16                      ; its records: as the completions, which are after them
           resb GW_COMP * gwc_t_size
endstruc

; WORKER reg, n: reg = the worker of GE n (registers of 64 bits)
%macro WORKER 2
  imul %1, %2, gw_t_size
  add %1, [gw_ws_ptr]
%endmacro

PIPE_STATE gework
             alignb 64
gw_flushing: resd 1                               ; 1 while a worker flushes the translations
             alignb 64
tr_lock:     resq 1                               ; the translation lock (a spin lock)
             alignb 64                            ; read by every thread, written once (gw_start):
g_gw_on:     resd 1                               ; 1: send_run deals to the workers
gw_n:        resd 1                               ; workers (the pipe's GEs)
gw_quit:     resd 1
             resd 1
m_out:       resq 1                               ; where the records go: pipe_out (the hooks
m_ras:       resq 1                               ; swapped at gw_start, put back at gw_stop; a
m_out64:     resq 1                               ; raster word goes to g_gef_word as it is then)
gw_ws_ptr:   array GE_MAX * gw_t_size, 4096       ; the workers
gw_sends_ptr: array GW_SENDS * gws_t_size         ; the sends dealt and not merged: a ring
             alignb 64                            ; the pipe thread's (a line of its own: the
g_cp_cpufifo: resd 1                              ; workers read the line above at every store)
m_fifo:      resd 1                               ; the send being merged: its .fifo
m_merging:   resd 1                               ; 1 while records are replayed
fb_seen:     resd 1                               ; the FeedCP warning has been logged
gw_stail:    resq 1                               ; sends dealt (the CP): send ring entries
gw_shead:    resq 1                               ; sends merged (the merge, same thread)
m_sel:       resq 1                               ; the send and GE g_ge_cur was last set for
m_k:         resd 1                               ; the head entry's GEs merged (a broadcast's)
             resd 1
m_cnt:       resd GE_MAX                          ; each worker's sends merged (its next gwc_t)
m_r:         resd 1                               ; the head entry's runs merged (a repeated one's)
gw_open:     resd 1                               ; 1: the last entry is a broadcast not yet on the
                                                  ; workers' queues, which the same can join
gw_qn:       resd GE_MAX                          ; each worker's queue entries written (gw_t.qtail
                                                  ; once published)
gw_spills:   resd 1                               ; gw_spill's blocks not yet replayed
PIPE_STATE_END

section .rdata

section .text

; ── the hooks a GE's output goes to on a worker (Win64: ecx addr, edx / rdx value) ─────────────

; REC: one record (ecx = register or address, rdx = the value, kind %1) into the ring of the worker
; at r10.  Callee-saved registers untouched; nothing called but in a full ring's wait.
%macro REC 1
  mov rax, [r10 + gw_t.wcur]
  cmp rax, [r10 + gw_t.wlim]
  jae %%room
%%put:
  mov r11d, eax
  and r11d, GW_RECS - 1
  shl r11, 4
  mov [r10 + r11 + gw_t.recs], ecx
  mov dword [r10 + r11 + gw_t.recs + 4], %1
  mov [r10 + r11 + gw_t.recs + 8], rdx
  inc rax
  mov [r10 + gw_t.wcur], rax
  ret
%%room:                                           ; past the cached limit: look at the merge's
  mov r11, [r10 + gw_t.rpos]                      ; place; full: publish, wait for it
  add r11, GW_RECS
  cmp rax, r11
  jb %%lim
  mov [r10 + gw_t.wpos], rax
  pause
  jmp %%room
%%lim:
  mov [r10 + gw_t.wlim], r11
  jmp %%put
%endmacro

; gw_hook_out (g_ge_out: ecx addr, edx value), gw_hook_ras (g_ge_ras), gw_hook_out64 (g_ge_out64:
; rdx 64 bits): a GE's output on its worker.  rbx is the GE (every caller in i860jit.asm, h_st and
; h_fstx, has it), so ge_t.gw is the worker.  (Not a TLS slot: in B2R, after Vulkan and its
; layers, TlsAlloc gives one above 63, outside the TEB's own 64.)  The raster side goes through
; the GEF conversion here, with the worker's state at rbp; the MPG side is a record, or two: the
; packer's data in a numeric or colour code, converted here (pipe.asm pipe_out).
gw_hook_out:
  test ecx, 0x10000
  jz gw_hook_ras
  mov r10, [rbx + ge_t.gw]
  cmp dword [r10 + gw_t.gef + GEFW_POK], 0        ; a raster low word still waiting for its high
  jne .flush                                      ; word goes first (pipe.asm pipe_out)
.go:
  PK_CONV .conv
.rec:
  mov edx, edx                                    ; (32 bits: rdx's top half isn't the value's)
  REC REC_OUT
.conv:
  push rbp
  sub rsp, 48
  mov [rsp + 32], ecx
  lea rbp, [r10 + gw_t.gef]
  call gefw_conv
  mov [rsp + 40], rax
  mov ecx, [rsp + 32]
  and ecx, ~(0x1f << 10)                          ; (code 0: the 48 bits as they are)
  mov [rsp + 32], ecx
  mov edx, eax
  mov r10, [rbx + ge_t.gw]
  call .rec
  mov ecx, [rsp + 32]
  or ecx, 4
  mov edx, [rsp + 44]
  add rsp, 48
  pop rbp
  mov r10, [rbx + ge_t.gw]
  jmp .rec
.flush:
  push rbp
  sub rsp, 48
  mov [rsp + 32], ecx
  mov [rsp + 36], edx
  lea rbp, [r10 + gw_t.gef]
  call gefw_flush
  mov ecx, [rsp + 32]
  mov edx, [rsp + 36]
  add rsp, 48
  pop rbp
  mov r10, [rbx + ge_t.gw]
  jmp .go
gw_hook_ras:
  push rbp
  mov rbp, [rbx + ge_t.gw]
  add rbp, gw_t.gef
  call gefw_store
  pop rbp
  ret
gw_hook_out64:
  push rbp
  mov rbp, [rbx + ge_t.gw]
  add rbp, gw_t.gef
  call gefw_store64
  pop rbp
  ret

; gw_gef_reset(rbx = the GE): its worker's GEF output register to 0, nothing pending (gefw_reset), as
; a texture copy's rows leave it when they are skipped (i860jit.asm tc_resume)
global gw_gef_reset
gw_gef_reset:
  push rbp
  mov rbp, [rbx + ge_t.gw]
  add rbp, gw_t.gef
  call gefw_reset
  pop rbp
  ret

; gw_ge_word(rbx = the GE, ecx = register, rdx = the 48 bits): a raster word the GE sends itself, not
; through the GEF conversion (a skipped texture copy's: i860jit.asm tc_resume), into its worker's records
global gw_ge_word
gw_ge_word:
  push rbp
  mov rbp, [rbx + ge_t.gw]
  add rbp, gw_t.gef
  call gw_hook_word
  pop rbp
  ret

; gw_hook_word(ecx = register, rdx = the 48 bits): gefw.obj's g_gef_word, a word the conversion
; sends (rbp = the worker's gw_t.gef: gef.asm's own code may have used rbx by then)
global gw_hook_word
gw_hook_word:
  lea r10, [rbp - gw_t.gef]
  REC REC_WORD

; ── the translation lock and the flush gate (gfx/i860jit.asm calls these in worker mode) ────────

; gw_tr_lock() / gw_tr_unlock(): making a translation.  Clobber the volatile registers.
gw_tr_lock:
.try:
  mov eax, 1
  xchg [tr_lock], eax
  test eax, eax
  jz .got
.spin:
  pause
  cmp dword [tr_lock], 0
  jne .spin
  jmp .try
.got:
  ret
gw_tr_unlock:
  mov dword [tr_lock], 0
  ret

; u32 gw_flush_begin() -> eax = 1: the caller (a GE on its worker, between blocks) may drop every
; translation now - no other worker is inside ge_run - and must call gw_flush_end after; 0: another
; worker flushed while this one waited, which serves this one's reason too (a flush drops all).
; Either way the caller's own run goes on afterwards, as busy.
gw_flush_begin:
  push rbx
  push rsi
  sub rsp, 40
  mov rbx, [rbx + ge_t.gw]                        ; this worker (flush_world: rbx = the GE)
  mov dword [rbx + gw_t.busy], 0                  ; (not running translations while it waits)
  xor eax, eax
  mov ecx, 1
  lock cmpxchg [gw_flushing], ecx
  jnz .other
  xor esi, esi                                    ; every other worker out of ge_run
.each:
  cmp esi, [gw_n]
  jae .clear
  WORKER rcx, rsi
  cmp rcx, rbx
  je .next
.wait:
  cmp dword [rcx + gw_t.busy], 0
  je .next
  pause
  jmp .wait
.next:
  inc esi
  jmp .each
.clear:
  mov eax, 1                                      ; (busy again at gw_flush_end)
  jmp .out
.other:                                           ; someone else is flushing: wait it out
  pause
  cmp dword [gw_flushing], 0
  jne .other
  call enter_busy
  xor eax, eax
.out:
  add rsp, 40
  pop rsi
  pop rbx
  ret

gw_flush_end:
  push rbx
  sub rsp, 32
  mov rbx, [rbx + ge_t.gw]
  mov dword [gw_flushing], 0
  call enter_busy
  add rsp, 32
  pop rbx
  ret

; enter_busy(rbx = this worker): busy = 1 with a full fence, then no flush may be on; if one is,
; out again until it is over
enter_busy:
  mov eax, 1
  xchg [rbx + gw_t.busy], eax
  cmp dword [gw_flushing], 0
  je .ok
  mov dword [rbx + gw_t.busy], 0
.wait:
  pause
  cmp dword [gw_flushing], 0
  jne .wait
  jmp enter_busy
.ok:
  ret

; ── dealing (the pipe thread) ───────────────────────────────────────────────────────────────────

; gw_send_run(rbx = cp_t, esi = GE, r13 = its packet, r12d = command): send_run's work on the
; worker (cp.asm send_run jumps here in worker mode).  Keeps what send_run keeps.
gw_send_run:
  push rdi
  push r14
  push r15
  sub rsp, 32
  inc qword [g_pps + PS_SENDS]
  lea rax, [g_pps + PS_GEN]
  inc qword [rax + rsi*8]
  cmp dword [gw_open], 0                          ; (a repeated broadcast still open goes first)
  je .room
  call gw_publish
.room:
  mov rax, [gw_stail]
  sub rax, [gw_shead]
  cmp rax, GW_SENDS
  jb .put
  mov ecx, 1                                      ; full: merge the oldest first
  call gw_merge
  jmp .room
.put:
  mov r14, [gw_stail]
  mov eax, r14d
  and eax, GW_SENDS - 1
  imul rdi, rax, gws_t_size
  add rdi, [gw_sends_ptr]
  mov [rdi + gws_t.ge], esi
  mov dword [rdi + gws_t.n], 1
  mov dword [rdi + gws_t.rep], 1
  mov [rdi + gws_t.cmd], r12d
  mov eax, [r13 + 128]
  mov [rdi + gws_t.mask], eax
  mov eax, [r13 + 132]
  mov [rdi + gws_t.strm], eax
  mov eax, [rbx + cp_t.scmd]
  mov [rdi + gws_t.defc], eax
  mov eax, [g_cp_cpufifo]
  mov [rdi + gws_t.fifo], eax
  xor ecx, ecx
.copy:
  mov rax, [r13 + rcx*8]
  mov [rdi + gws_t.words + rcx*8], rax
  inc ecx
  cmp ecx, 16
  jb .copy
  WORKER r15, rsi
  lea rdx, [gw_qn]
  mov eax, [rdx + rsi*4]
  mov ecx, eax
  and ecx, GW_SENDS - 1
  mov [r15 + gw_t.q + rcx*4], r14d
  inc eax
  mov [rdx + rsi*4], eax
  xchg [r15 + gw_t.qtail], eax                    ; published, and a full fence before .sleep
  inc r14
  mov [gw_stail], r14
  cmp dword [r15 + gw_t.sleep], 0
  je .awake
  mov rcx, [r15 + gw_t.event]
  call SetEvent
.awake:
  mov ecx, r12d                                   ; a command that may feed back: wait for it
  mov rdx, r13
  call gw_safe
  test eax, eax
  jnz .safe
  call gw_drain
  jmp .out
.safe:
  xor ecx, ecx                                    ; else merge what is done already
  call gw_merge
.out:
  add rsp, 32
  pop r15
  pop r14
  pop rdi
  ret

; gw_send_all(rbx = cp_t, esi = the first GE, r13 = the packet, r12d = command): a broadcast whose
; packets are all the same, dealt once (cp.asm h_end; only for a command on the safe list, which
; it asks gw_safe first).  One entry, gws_t.n = every GE, on every worker's queue with plain
; stores and one fence before the .sleep flags, where gw_send_run pays a locked xchg a GE.  The
; merge takes the GEs' records from esi on, the order the separate sends had.  Keeps rbx, rsi,
; r12, r13 (h_end's).
;
; Repeated broadcasts.  A broadcast is dealt as an open entry (gw_open): not on the workers' queues
; yet.  The same broadcast again (GE, command, slots, mask, FIFO count) is one more run of it,
; gws_t.rep, up to GW_REP; anything else, the merge's waiting, and cp_run's return publish it
; (gw_publish).  Every worker runs the entry's packet rep times, and the merge takes every GE's
; first run, then every GE's second, as it took the separate entries: the pipe's output is the
; same.  IRIX 6.2's frame-buffer copy sends one packet 8,192 times a 512 x 512 copy (cp.u's
; u.hi 83: the readback's stand-ins are the same in every row, docs/re-cp.md); dealt one entry
; each, with 8 queue tails, a fence and 8 .sleep flags, they were half of what the copy cost the
; pipe thread (2026-11-26).  GW_REP: 8 measured best of 8, 16 and 64 - with more, the workers ran
; out of work while an entry grew, slept, and each publish woke them (SetEvent, about 350 ns of
; the pipe thread a worker).  Published at once, a lone broadcast measured no better: what that
; took was the look back at the last entry.
gw_send_all:
  push rdi
  push r14
  push r15
  sub rsp, 32
  mov ecx, [gw_n]
  add [g_pps + PS_SENDS], rcx
  lea rax, [g_pps + PS_GEN]
  xor edx, edx
.count:
  inc qword [rax + rdx*8]
  inc edx
  cmp edx, ecx
  jb .count
  cmp dword [gw_open], 0                          ; the open entry (the last, not yet published):
  je .room                                        ; the same broadcast again?
  mov rax, [gw_stail]
  dec eax
  and eax, GW_SENDS - 1
  imul rdi, rax, gws_t_size
  add rdi, [gw_sends_ptr]
  cmp dword [rdi + gws_t.rep], GW_REP
  jae .close
  cmp [rdi + gws_t.ge], esi
  jne .close
  cmp [rdi + gws_t.cmd], r12d
  jne .close
  mov eax, [r13 + 128]
  cmp [rdi + gws_t.mask], eax
  jne .close
  mov eax, [g_cp_cpufifo]
  cmp [rdi + gws_t.fifo], eax
  jne .close
  xor ecx, ecx
.same:
  mov rax, [r13 + rcx*8]
  cmp [rdi + gws_t.words + rcx*8], rax
  jne .close
  inc ecx
  cmp ecx, 16
  jb .same
  inc dword [rdi + gws_t.rep]                     ; it is: one more run of it on every worker
  jmp .ret                                        ; (the completion rings have room: GW_COMP)
.close:
  call gw_publish                                 ; no: that one goes out, this is a new one
.room:
  mov rax, [gw_stail]
  sub rax, [gw_shead]
  cmp rax, GW_SENDS
  jb .put
  mov ecx, 1                                      ; full: merge the oldest entry first
  call gw_merge
  jmp .room
.put:
  mov r14, [gw_stail]
  mov eax, r14d
  and eax, GW_SENDS - 1
  imul rdi, rax, gws_t_size
  add rdi, [gw_sends_ptr]
  mov [rdi + gws_t.ge], esi
  mov eax, [gw_n]
  mov [rdi + gws_t.n], eax
  mov dword [rdi + gws_t.rep], 1
  mov [rdi + gws_t.cmd], r12d
  mov eax, [r13 + 128]
  mov [rdi + gws_t.mask], eax
  mov eax, [r13 + 132]
  mov [rdi + gws_t.strm], eax
  mov eax, [rbx + cp_t.scmd]
  mov [rdi + gws_t.defc], eax
  mov eax, [g_cp_cpufifo]
  mov [rdi + gws_t.fifo], eax
  xor ecx, ecx
.copy:
  mov rax, [r13 + rcx*8]
  mov [rdi + gws_t.words + rcx*8], rax
  inc ecx
  cmp ecx, 16
  jb .copy
  xor ecx, ecx                                    ; its index on every worker's queue, which
.queue:                                           ; gw_publish shows them (the tails)
  WORKER r15, rcx
  lea rax, [gw_qn]
  mov edx, [rax + rcx*4]
  and edx, GW_SENDS - 1
  mov [r15 + gw_t.q + rdx*4], r14d
  inc dword [rax + rcx*4]
  inc ecx
  cmp ecx, [gw_n]
  jb .queue
  inc r14
  mov [gw_stail], r14
  mov dword [gw_open], 1
  xor ecx, ecx                                    ; (merge what is done: the entries before it)
  call gw_merge
.ret:
  add rsp, 32
  pop r15
  pop r14
  pop rdi
  ret

; gw_publish(): (the pipe thread) the open repeated broadcast (gw_open), if any, onto every
; worker's queue: their tails, one fence, then the .sleep flags.  Its count of runs is final then.
; Called before any other send is dealt, before the merge waits, and as cp_run returns.
global gw_publish
gw_publish:
  cmp dword [gw_open], 0
  jne .go
  ret
.go:
  push rdi
  sub rsp, 32
  mov dword [gw_open], 0
  xor ecx, ecx
.tail:
  WORKER rdx, rcx
  lea rax, [gw_qn]
  mov eax, [rax + rcx*4]
  mov [rdx + gw_t.qtail], eax
  inc ecx
  cmp ecx, [gw_n]
  jb .tail
  mfence                                          ; published: then the .sleep flags
  xor edi, edi
.wake:
  WORKER rdx, rdi
  cmp dword [rdx + gw_t.sleep], 0
  je .awake
  mov rcx, [rdx + gw_t.event]
  call SetEvent
.awake:
  inc edi
  cmp edi, [gw_n]
  jb .wake
  add rsp, 32
  pop rdi
  ret

; u32 gw_busy() -> eax != 0 while sends are dealt and not merged (the pipe thread's)
gw_busy:
  mov rax, [gw_stail]
  sub rax, [gw_shead]
  ret

; gw_drain(): (the pipe thread) merge every send dealt so far.  Nothing outside worker mode.
gw_drain:
  cmp dword [g_gw_on], 0
  je .ret
  sub rsp, 40
.more:
  mov rax, [gw_shead]
  cmp rax, [gw_stail]
  je .done
  mov ecx, 1
  call gw_merge
  jmp .more
.done:
  add rsp, 40
.ret:
  ret

; gw_merge(ecx = 1: wait for the oldest entry to be merged; 0: only what is done): the sends in
; the order dealt, each as send_run finished it after its run (see the top of the file); a
; broadcast entry's GEs in its order, from gws_t.ge on.  The pipe thread's.
;
; A send is done when the worker's next completion (m_cnt) carries its tag; then its records end
; at that completion's rend.  A send still running: its records so far, up to the worker's wpos,
; which is read BETWEEN two looks at the tag (.selected).  The worker ends a send storing wpos,
; then the completion, tag last, and goes straight on to its GE's next send, which moves wpos on
; again (at that run's end, or when its ring fills).  A merge that found the send running and was
; then held up before it read wpos (an interrupt, or preempted: live, 11 threads or more on 8
; processors) could find wpos past the worker's next send as well, and replay that send's records
; as this one's: ahead of the other GEs' sends dealt between the two, under this send's command
; and FIFO count.  A session of 2026-11-12 logged gw_feedcp_check's
; line for 0x294, glReadPixels' setup, which never feeds back: the FeedCP was the 0x58 dealt
; behind it to the same GE (docs/re-threads.md); a test build that stalled the merge between its
; two loads gave that line in getest (GETEST_GW), and a reordered output.  Hence the second look:
; x86 keeps loads in order and the worker's stores in order, so a tag still not there when looked
; at after wpos was read means wpos was read before the worker published the send done, and it
; can't be past this send's end.  (The first look is the common case, a send long done: wpos,
; a line the worker writes at every send, isn't read at all then.)
gw_merge:
  push rbx
  push rsi
  push rdi
  push r12
  push r13
  push r14
  push r15
  sub rsp, 48                                     ; ([rsp + 32]: a send's units, past replay)
  mov r14d, ecx
  test r14d, r14d                                 ; to wait: an open repeated broadcast goes out
  jz .next                                        ; first (it may be the one waited for)
  call gw_publish
.next:
  mov rax, [gw_shead]
  cmp rax, [gw_stail]
  je .out
  mov r13, rax
  and eax, GW_SENDS - 1
  imul rdi, rax, gws_t_size
  add rdi, [gw_sends_ptr]                         ; the entry
.ge:
  mov esi, [rdi + gws_t.ge]                       ; its GE: .ge, or a broadcast's m_k-th from it
  add esi, [m_k]
  cmp esi, [gw_n]
  jb .g
  sub esi, [gw_n]
.g:
  WORKER rbx, rsi                                 ; its worker
  lea rax, [r13 + 1]
  shl rax, 8
  mov ecx, [m_k]
  or rax, rcx
  cmp rax, [m_sel]
  je .selected
  mov [m_sel], rax                                ; (once per send and GE, before its first record)
  mov [g_ge_cur], esi
  mov eax, [rdi + gws_t.cmd]
  mov [g_ge_cmd], eax
  mov eax, [rdi + gws_t.fifo]
  mov [m_fifo], eax
.selected:
  lea rax, [m_cnt]
  mov r15d, [rax + rsi*4]                         ; the worker's sends merged: its next completion
  mov r8d, r15d
  and r8d, GW_COMP - 1
  shl r8d, 4
  add r8, [rbx + gw_t.comp]
  lea ecx, [r15 + 1]
  cmp [r8 + gwc_t.tag], ecx
  je .done
  mov r12, [rbx + gw_t.wpos]                      ; running: wpos, then the tag again (see above)
  cmp [r8 + gwc_t.tag], ecx
  je .done
  call replay                                     ; its records so far (a full ring)
  test r14d, r14d
  jz .out
  pause
  cmp dword [gw_flushing], 0                      ; a GE waiting to drop the translations: none may
  je .selected                                    ; wait for this one meanwhile
  call gw_spill
  jmp .selected
.done:
  mov r12, [r8 + gwc_t.rend]
  mov eax, [r8 + gwc_t.units]
  mov [rsp + 32], rax
  call replay
  mov rax, [rsp + 32]
  add [g_pps + PS_UNITS], rax
  lea rdx, [g_pps + PS_UNITN]
  add [rdx + rsi*8], rax
  lea rax, [m_cnt]
  inc dword [rax + rsi*4]
  mov eax, [m_k]                                  ; the entry's next GE, ...
  inc eax
  cmp eax, [rdi + gws_t.n]
  jae .again
  mov [m_k], eax
  jmp .ge
.again:                                           ; ... or its next run (a repeated broadcast's:
  mov dword [m_k], 0                              ; every GE's first run, then every GE's second,
  cmp dword [rdi + gws_t.rep], 1                  ; as separate sends were merged), ...
  je .entry                                       ; (one run: most entries)
  mov eax, [m_r]
  inc eax
  cmp eax, [rdi + gws_t.rep]
  jae .last
  mov [m_r], eax
  jmp .ge
.last:
  mov dword [m_r], 0
.entry:                                           ; ... or the next entry
  inc r13
  mov [gw_shead], r13
  xor r14d, r14d                                  ; (waited for one entry; the rest only if done)
  jmp .next
.out:
  add rsp, 48
  pop r15
  pop r14
  pop r13
  pop r12
  pop rdi
  pop rsi
  pop rbx
  ret

; REPLAY: the record at rax, through the hook it was stored to
%macro REPLAY 0
  mov ecx, [rax]
  mov rdx, [rax + 8]
  mov eax, [rax + 4]
  cmp eax, REC_WORD
  je %%word
  call [m_out]
  jmp %%on
%%word:
  mov eax, [g_bus_tok]                            ; (the output bus: a word from a GE without it
  cmp eax, [g_ge_cur]                             ; waits, gfx/pipe.asm bus_hold; an MPG-side
  je %%wout                                       ; store's pipe_out looks for itself)
  cmp eax, -1
  je %%wout
  cmp dword [g_bus_on], 0
  je %%wout
  mov r8d, 2                                      ; (pipe.asm BUS_WORD)
  call bus_hold
  jmp %%on
%%wout:
  call [g_gef_word]                               ; (read each time: a capture repoints it)
%%on:
%endmacro

; replay(rbx = the worker, r12 = up to this record): its records from mpos, in order: those
; gw_spill moved out, then the ring's; mpos and rpos move on.  Clobbers the volatile registers.
replay:
  push r13
  push r15
  sub rsp, 40
  mov r15, [rbx + gw_t.mpos]
  cmp r15, r12
  jae .out
  mov dword [m_merging], 1
  cmp qword [rbx + gw_t.spill], 0
  jne .moved
.rec:
  mov eax, r15d
  and eax, GW_RECS - 1
  shl rax, 4
  lea rax, [rbx + rax + gw_t.recs]
  REPLAY
  inc r15
  cmp r15, r12
  jb .rec
  mov [rbx + gw_t.rpos], r15
.merged:
  mov [rbx + gw_t.mpos], r15
  mov dword [m_merging], 0
.out:
  add rsp, 40
  pop r15
  pop r13
  ret
.moved:
  mov r13, [rbx + gw_t.spill]
.mrec:
  cmp r15, r12
  jae .merged                                     ; (the rest of it at the next replay)
  mov rax, r15
  sub rax, [r13 + gwp_t.first]
  shl rax, 4
  lea rax, [r13 + rax + gwp_t.recs]
  REPLAY
  inc r15
  cmp r15, [r13 + gwp_t.end]
  jb .mrec
  mov rax, [r13 + gwp_t.next]                     ; that one is done: the next, or the ring
  mov [rbx + gw_t.spill], rax
  mov rcx, r13
  call os_vfree
  dec dword [gw_spills]
  cmp qword [rbx + gw_t.spill], 0
  jne .moved
  cmp r15, r12
  jb .rec
  jmp .merged

; gw_spill(): (the pipe thread, waiting in gw_merge while a worker waits to drop the translations)
; each full ring's records moved out of it, to be replayed in their turn (replay), so that its
; worker goes on and leaves ge_run, which the flush waits for.  Rare (one boot in hundreds), so
; each has a block of its own from Windows.  At most GW_SPILLS at once, 128 MiB: a GE whose run
; never ends stops there.  Keeps the registers gw_merge needs (rbx, rsi, rdi, r12-r15).
gw_spill:
  push rbx
  push rsi
  push rdi
  push r12
  push r13
  push r14
  sub rsp, 40
  xor r14d, r14d
.each:
  cmp r14d, [gw_n]
  jae .out
  WORKER rbx, r14
  mov r12, [rbx + gw_t.wpos]                      ; full: GW_RECS published and not gone
  mov r13, [rbx + gw_t.rpos]
  mov rax, r12
  sub rax, r13
  cmp rax, GW_RECS
  jne .next
  cmp dword [gw_spills], GW_SPILLS
  jae .out
  mov ecx, gwp_t.recs + GW_RECS * 16
  call os_valloc
  test rax, rax
  jz .out
  inc dword [gw_spills]
  mov [rax + gwp_t.first], r13                    ; (.next: 0, as it comes)
  mov [rax + gwp_t.end], r12
  lea rdi, [rax + gwp_t.recs]                     ; the ring's records from rpos to its end, ...
  mov edx, r13d
  and edx, GW_RECS - 1
  mov ecx, GW_RECS
  sub ecx, edx
  shl edx, 4
  lea rsi, [rbx + rdx + gw_t.recs]
  add ecx, ecx                                    ; (16 bytes each)
  rep movsq
  lea rsi, [rbx + gw_t.recs]                      ; ... then from its start
  mov ecx, edx
  shr ecx, 3
  rep movsq
  cmp qword [rbx + gw_t.spill], 0                 ; after the worker's others
  jne .after
  mov [rbx + gw_t.spill], rax
  jmp .last
.after:
  mov rcx, [rbx + gw_t.spillt]
  mov [rcx + gwp_t.next], rax
.last:
  mov [rbx + gw_t.spillt], rax
  mov [rbx + gw_t.rpos], r12                      ; and the ring has room
.next:
  inc r14d
  jmp .each
.out:
  add rsp, 40
  pop r14
  pop r13
  pop r12
  pop rdi
  pop rsi
  pop rbx
  ret

; gw_feedcp_check(): gfx/pipe.asm feedcp, as it puts FeedCP entries into the CP's FIFO: from a send
; being merged that the CP had dealt past (the CPU side has given the CP more since), the order
; differs from one thread's.  Logged once.
global gw_feedcp_check
gw_feedcp_check:
  cmp dword [m_merging], 0
  je .ret
  mov eax, [g_cp_cpufifo]
  cmp eax, [m_fifo]
  je .ret
  cmp dword [fb_seen], 0
  jne .ret
  mov dword [fb_seen], 1
  sub rsp, 40
  mov rax, [gw_shead]
  and eax, GW_SENDS - 1
  imul rax, rax, gws_t_size
  add rax, [gw_sends_ptr]
  LOG "gework: FeedCP from a send the CP had dealt past (its command is on the safe list but ", \
      "fed back): ", HEX32 dword [rax + gws_t.cmd], NL
  add rsp, 40
.ret:
  ret

; ── which sends may be dealt past ───────────────────────────────────────────────────────────────

; u32 gw_safe(ecx = command, rdx = the packet) -> eax = 1: the CP may deal past it.  The commands
; whose runs never fed back into the CP (no FeedCP, no raster read) in 78 recorded traces, 1.006 G
; sends, the 3D load's included (2026-11-10): 217 of the 218 seen.  The one that did, 0x58, fed
; back every time but twice in its 5.1 M sends.  It sends what the command before it queued
; (INFERRED from both ge.u listings: 0918's sub_FFEAB680 calls the routine left at GEF RAM 0x384C,
; then FeedCPs the [0x382C] words queued at 0xFFFA37B0; the base ge.u's FFEAA2F0 uses 0x380C,
; 0x37EC and 0xFFFA4BC0), after an X copy's 0x2A0 or a host read's 0x294.  0x294 (u.hi 87:
; glReadPixels, lrectread) only queues.  Rechecked on 2026-11-12 in every trace that sends it (34,
; 7 of them on 0918's ge.u): 40.9 M sends, none fed back.  A command not seen then isn't on the
; list: the CP waits for it.  The list is gw_safe_bits (a bit per command below 0x1000) and the
; three commands above it.  Added 2026-11-15: 0x2C4, IRIX 6.2's frame-buffer-to-texture copy's
; packet (u.hi 83's texture loops, docs/re-cp.md: 32 pixels to every GE, 8,192 a 512 x 512 copy),
; whose runs take the pixels into the texel loop and write texture memory only (the copy's read
; and its FeedCP come from 0x220 and 0x58, still waited for).  Off the list, every one drained
; every worker: shad's frames, three copies each, took 195 ms of the pipe thread against 36 ms
; with the GEs on the pipe thread.
; Added 2026-12-23: 0x508, GE_PAGELOAD, the data of a GE page load (p.hi 0F, on an FCG 92): 4,352
; packets of 32 words to every GE, 557 KB, whenever IRIX 6.5.22 gives the GEs to a context whose heap
; pages (a histogram's tables) another one's have taken.  ge.u's routine (6.5.22: 0xFFE8BDE0, in the
; trap) pops them into DRAM and stores nothing outside (CONFIRMED by reading it).  Off the list each
; one was waited for: four programs with a histogram each got through 416 loads in a minute, where
; the GEs on the pipe thread do 3,650 in 24 s, and looked as if they had stopped.
gw_safe:
  cmp ecx, 0x1000
  jae .big
  lea rax, [gw_safe_bits]
  bt [rax], ecx
  setc al
  movzx eax, al
  ret
.big:
  mov eax, 1
  cmp ecx, 0x40000000
  je .yes
  cmp ecx, 0x6800001f
  je .yes
  cmp ecx, 0x68000027
  je .yes
  xor eax, eax
.yes:
  ret

section .rdata
align 8
gw_safe_bits:
  dq 0x1111001110111111, 0x1111010110110011, 0x1111111111111011, 0x0111100011111101
  dq 0x1101001111111111, 0x0111111011001011, 0x0011000011101100, 0x1001111111111101
  dq 0x1100000011111011, 0x1111101100011111, 0x0010111100101100, 0x1110110000000010
  dq 0x0110110110111101, 0x0011110000010010, 0x1111111111111110, 0x1110111001111111
  dq 0x1111000000000010, 0x0001000100000001, 0x0000000000110110, 0x0011101010111000
  dq 0x1000000000010100, 0x1111100100110011, 0x0000010000001101, 0x0000000000010000
  dq 0x0000000000000100, 0x0000000000000000, 0x0001001100000000, 0x0000000000000000
  dq 0x0000000000000000, 0x0000000000000000, 0x0000000000000000, 0x0000000000000000
  dq 0x0000000000000000, 0x0000000000000000, 0x0000000000000000, 0x0000000000000000
  dq 0x0000000000000000, 0x0000000000000000, 0x0000000000000000, 0x0000000000000000
  dq 0x0000000000000000, 0x0000000000000000, 0x0000000000000000, 0x0000000000000000
  dq 0x0000000000000000, 0x0000000000000000, 0x0000000000000000, 0x0000000000000000
  dq 0x0000000000000000, 0x0000000000000000, 0x0000000000000000, 0x0000000000000000
  dq 0x0000000000000000, 0x0000000000000000, 0x0000000000000000, 0x0000000000000000
  dq 0x0000000000000000, 0x0000000000000000, 0x0000000000000000, 0x0000000000000000
  dq 0x0000000000000000, 0x0000000000000000, 0x0000000000000000, 0x0000000000000000
section .text

; ── the workers ─────────────────────────────────────────────────────────────────────────────────

; DWORD worker(gw_t *rcx): the GE's sends, one at a time, as send_run ran them
worker:
  push rbx
  push rsi
  push rdi
  push r12
  push rbp
  sub rsp, 48                                     ; (5 pushes and 48: rsp 16-aligned at each call)
  mov rbx, rcx
  mov rbp, [rbx + gw_t.pipe]
.loop:
  mov eax, [rbx + gw_t.qhead]
  cmp eax, [rbx + gw_t.qtail]
  jne .take
  mov esi, GW_SPIN                                ; nothing: spin, then sleep
.spin:
  cmp dword [gw_quit], 0
  jne .quit
  pause
  mov eax, [rbx + gw_t.qhead]
  cmp eax, [rbx + gw_t.qtail]
  jne .take
  dec esi
  jz .sleep
  test esi, GW_YIELD
  jnz .spin
  call SwitchToThread                             ; (a busy thread on this processor goes first)
  jmp .spin
.sleep:
  mov dword [rbx + gw_t.sleep], 1
  mfence
  mov eax, [rbx + gw_t.qhead]
  cmp eax, [rbx + gw_t.qtail]
  jne .awake
  cmp dword [gw_quit], 0
  jne .awake
  mov rcx, [rbx + gw_t.event]
  mov edx, 100
  call WaitForSingleObject
.awake:
  mov dword [rbx + gw_t.sleep], 0
  jmp .loop
.take:
  and eax, GW_SENDS - 1
  mov eax, [rbx + gw_t.q + rax*4]
  and eax, GW_SENDS - 1
  imul rdi, rax, gws_t_size
  add rdi, [gw_sends_ptr]                         ; the send
  mov esi, [rdi + gws_t.rep]                      ; its runs: 1, or a repeated broadcast's
.again:
  call enter_busy
  mov rcx, [rbx + gw_t.ge]
  mov edx, [rdi + gws_t.cmd]
  lea r8, [rdi + gws_t.words]
  mov r9d, [rdi + gws_t.mask]
  mov r10d, [rdi + gws_t.strm]
  mov r11d, [rdi + gws_t.defc]
  call ge_send                                     ; (the entry is the CP's again once every run
  mov rcx, [rbx + gw_t.ge]                        ; of every GE in it is merged)
  mov r12, [rcx + ge_t.icount]
  call ge_run
  mov rcx, [rbx + gw_t.ge]
  mov rax, [rcx + ge_t.icount]
  sub rax, r12
  mov r12, rax                                    ; the run's units
  lea rbp, [rbx + gw_t.gef]                       ; (the end of the GE's run: a low word still
  call gefw_flush                                 ; waiting goes through, as send_run's gef_flush)
  mov rbp, [rbx + gw_t.pipe]
  mov dword [rbx + gw_t.busy], 0
  mov rax, [rbx + gw_t.wcur]
  mov [rbx + gw_t.wpos], rax                      ; published, then the completion, tag last
  mov ecx, [rbx + gw_t.done]                      ; (stores in order: see gw_merge)
  mov edx, ecx
  and edx, GW_COMP - 1
  shl edx, 4
  add rdx, [rbx + gw_t.comp]
  mov [rdx + gwc_t.rend], rax
  mov [rdx + gwc_t.units], r12d
  inc ecx
  mov [rdx + gwc_t.tag], ecx
  mov [rbx + gw_t.done], ecx
  dec esi
  jnz .again
  inc dword [rbx + gw_t.qhead]                    ; (the queue entry: every run of it done)
  jmp .loop
.quit:
  xor eax, eax
  add rsp, 48
  pop rbp
  pop r12
  pop rdi
  pop rsi
  pop rbx
  ret

; u32 gw_start(ge_t **rcx, u32 n edx) -> eax = 1: the workers run and send_run deals to them.
; The pipe thread's (or the caller's, without one), with no send in flight: the GEs' output hooks
; are swapped for the recording ones here.  Once a pipe: the workers start from zeroed memory.
gw_start:
  push rbx
  push rsi
  push rdi
  push r12
  sub rsp, 56
  mov r12, rcx
  mov [gw_n], edx
  cmp qword [g_ge_log], 0
  jne .logged
  mov dword [gw_quit], 0
  mov dword [m_k], 0                              ; (each worker starts at its first send)
  mov dword [m_r], 0
  mov dword [gw_open], 0
  xor eax, eax
.zero:
  lea rcx, [m_cnt]
  mov dword [rcx + rax*4], 0
  lea rcx, [gw_qn]                                ; (and its queue: a worker's tail is 0)
  mov dword [rcx + rax*4], 0
  inc eax
  cmp eax, GE_MAX
  jb .zero
  xor esi, esi
.each:
  cmp esi, [gw_n]
  jae .started
  WORKER rbx, rsi                                 ; (zeroed: no completion has a tag yet)
  mov [rbx + gw_t.index], esi
  mov rax, [r12 + rsi*8]
  mov [rbx + gw_t.ge], rax
  mov [rbx + gw_t.pipe], rbp
  mov [rax + ge_t.gw], rbx                        ; (the hooks find it there; pipe_reset again)
  lea rax, [rbx + gw_t.recs]
  add rax, GW_RECS * 16
  mov [rbx + gw_t.comp], rax
  mov qword [rbx + gw_t.wlim], GW_RECS
  xor ecx, ecx
  xor edx, edx                                    ; auto-reset
  xor r8d, r8d
  xor r9d, r9d
  call CreateEventA
  mov [rbx + gw_t.event], rax
  lea rcx, [worker]
  mov rdx, rbx
  mov r8d, GW_STACK                               ; (its stack's reservation)
  call os_thread
  test rax, rax
  jz .nothread
  mov [rbx + gw_t.thread], rax
  inc esi
  jmp .each
.started:
  mov rax, [g_ge_out]                             ; the records go back through these
  mov [m_out], rax
  mov rax, [g_ge_ras]
  mov [m_ras], rax
  mov rax, [g_ge_out64]
  mov [m_out64], rax
  lea rax, [gw_hook_out]
  mov [g_ge_out], rax
  cmp qword [m_ras], 0                            ; (h_fstx goes past g_ge_out only when both are set)
  je .noras
  lea rax, [gw_hook_ras]
  mov [g_ge_ras], rax
  lea rax, [gw_hook_out64]
  mov [g_ge_out64], rax
.noras:
  mov dword [g_gw_on], 1
  LOG "gework: the GEs on threads of their own: ", DEC dword [gw_n], NL
  mov eax, 1
  jmp .out
.nothread:
  mov dword [gw_quit], 1                          ; (the ones made end at once)
  mov [gw_n], esi
  LOG "gework: a GE thread couldn't be made; the GEs stay on the pipe thread", NL
  xor eax, eax
  jmp .out
.logged:
  LOG "gework: not with the GEs' log (g_ge_log: its order is theirs); the GEs stay on the ", \
      "pipe thread", NL
  xor eax, eax
.out:
  add rsp, 56
  pop r12
  pop rdi
  pop rsi
  pop rbx
  ret

; gw_reattach(): each GE's gw again (pipe_reset's ge_init clears the whole ge_t)
global gw_reattach
gw_reattach:
  cmp dword [g_gw_on], 0
  je .ret
  xor eax, eax
.each:
  cmp eax, [gw_n]
  jae .ret
  WORKER rcx, rax
  mov rdx, [rcx + gw_t.ge]
  mov [rdx + ge_t.gw], rcx
  mov qword [rcx + gw_t.gef + GEFW_REG], 0        ; (RESET: the GEF output register too, as
  mov dword [rcx + gw_t.gef + GEFW_POK], 0        ; pipe_reset's gef_reset)
  inc eax
  jmp .each
.ret:
  ret

; gw_stop(): every send merged, the workers ended, the GEs' hooks back (the pipe thread's, at the
; end of the run)
gw_stop:
  cmp dword [g_gw_on], 0
  je .ret
  push rbx
  push rsi
  sub rsp, 40
  call gw_drain
  mov dword [g_gw_on], 0
  mov dword [gw_quit], 1
  xor esi, esi
.each:
  cmp esi, [gw_n]
  jae .hooks
  WORKER rbx, rsi
  mov rcx, [rbx + gw_t.event]
  call SetEvent
  mov rcx, [rbx + gw_t.thread]
  mov edx, -1
  call WaitForSingleObject
  mov rcx, [rbx + gw_t.thread]
  call CloseHandle
  inc esi
  jmp .each
.hooks:
  mov rax, [m_out]
  mov [g_ge_out], rax
  mov rax, [m_ras]
  mov [g_ge_ras], rax
  mov rax, [m_out64]
  mov [g_ge_out64], rax
  add rsp, 40
  pop rsi
  pop rbx
.ret:
  ret

PIPE_STATE_FITS PS_GEWORK
