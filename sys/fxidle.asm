;
; fxidle.asm - not running waiting CPUs, for the fast core (b2r -O, docs/fast-core.md)
;
; ════════════════════════════════════════════════════════════════════════════════════════════════
;  The same job as idle.asm, for CPUs on the fast core: IRIX keeps its idle CPUs spinning in the
;  kernel's idle loop, and without this the 4D/480's idle CPUs would each take a full share of the
;  host.  idle.asm can't be used: it compares the accurate core's pipeline latches and wakes CPUs
;  through the D-cache / L2 models, which fast mode doesn't have.  Nothing here knows IRIX either.
;
;  Finding one.  After a quantum, a CPU not waiting out a backoff is probed: stepped one
;  instruction at a time (r3k_fx_run with 1 cycle, up to PROBE_STEPS) from where it stopped,
;  with a snapshot of its architectural state (pc and delay state, GPRs, HI/LO, COP0, the
;  R3010's registers, the interrupt inputs) every time the pc is back at the first one.  Before
;  each step the instruction is looked at:
;    - a load: its line is recorded (at most PROBE_LINES of them);
;    - a store: allowed only if it is silent, writing what the memory already holds (IRIX's
;      console CPU saves the same registers on its stack every pass: idle.asm);
;    - anything outside RAM (a device read or write, code or data outside kseg0/kseg1), SWL/SWR,
;      COP2/3 memory operations, or an exception: not idle.
;  When a snapshot repeats an earlier one exactly, the CPU is in a loop whose only inputs are the
;  lines it read: it is idle.  Those lines are listed in the fast core's context (fx_ctx_t.wlines,
;  their pages marked FXC_WATCH: r3k.inc section 14).  A probe that fails backs off (twice as many
;  quanta before the next, up to BACKOFF_MAX), so busy CPUs cost next to nothing.  User-mode code
;  (kuseg) fails at the first instruction.
;
;  Waking.  Every listed line carries the CPUs watching it (fx_ctx_t.wmask).  When a CPU stores
;  into a listed line, or an IO write (l2_written → r3k_fx_written), the fast core ORs that mask
;  into fx_ctx_t.wake; at the next fxi_skip those CPUs wake, and only those.  A CPU also wakes alone
;  when an interrupt is requested (int_req) or its interrupt pins change, as in idle.asm.  Whatever
;  woke it, a woken CPU leaves the list (unwatch): it re-probes (cheaply: a woken loop is found
;  again at once) and lists its lines again.  That matters for IRIX: idle() stores 1 into the CPU's
;  own per-CPU flag on entry, a line its previous idle loop watched; while woken CPUs stayed listed
;  (and every wake woke everyone), each return to idle woke all the CPUs (2026-11-08, -P: about 8%
;  of quanta).  A skipped CPU's clock moves on by the quantum (the run loop), so it wakes up to a
;  quantum late: timing, not behaviour - it wrote nothing meanwhile.
;
;  CPUs on threads of their own (b2r -M, docs/cpu-threads.md).  Everything here also works with
;  every CPU probing and skipping at once, on its own thread:
;    - a probe's scratch (snapshots, hashes, the lines and their values) is per CPU (fxi_t);
;    - the watch list changes under a spin lock (wlock); the stores that read it don't take it;
;    - a CPU takes only its own bit of `wake` (a locked BTR), at its own fxi_skip;
;    - code[] bits are set and cleared with locked OR / AND (the fast core's FXC_CODE shares them), and
;      FXC_WATCH isn't cleared, not even for a moment, while a line of its page is listed;
;    - a CPU may be storing to a page in a way that doesn't look at code[] when the page gets its
;      FXC_WATCH (its translation cache's store keys).  r3k_fx_watched waits until none does any more; the
;      lines are compared with RAM (below) after that;
;    - a probe keeps each line's 16 bytes as it first reads it, and once the lines are listed
;      compares them with RAM: a line written after the probe read it but before FXC_WATCH was
;      set (that store didn't look at the list) means not idle.  fxi_look does the same for the
;      system thread's passes, so a missed wake costs one pass, not forever, and fxi_recheck for an
;      idle CPU's thread when its wait ends.
;  One thread running every CPU is just the case where nothing happens at once.
; ════════════════════════════════════════════════════════════════════════════════════════════════
;

%include "sys.inc"
%include "mem.inc"
%include "short.inc"                              ; (sys/: shorter instructions)
%include "logf.inc"                               ; (sys/: LOG)

default rel
bits 64

global fxi_skip, fxi_after, fxi_report, fxi_recheck, fxi_look, fxi_idle
extern r3k_tlb_find, g_fx_ctx, g_idle_off, g_idle_active, g_skip_hold

PROBE_STEPS  equ 2048                             ; instructions a probe may step
PROBE_LINES  equ 32                               ; lines a loop may read (IRIX's checkRunq walks
                                                  ; the run queues: more than 8)
MAX_SNAPS    equ 32                               ; returns to the first pc it may compare
SNAP         equ 384                              ; bytes per snapshot
BACKOFF_MAX  equ 4096                             ; quanta between probes, at most

; a CPU's probe scratch (rbp points at it in probe and look)
struc fxi_t
  .snaps:    resb MAX_SNAPS * SNAP
  .hashes:   resq MAX_SNAPS
  .lines:    resd PROBE_LINES                     ; the lines its last probe's loop read ...
  .lvals:    resb PROBE_LINES * 16                ; ... and what they held when first read
  .nlines:   resd 1
             alignb 64
endstruc

; WLOCK / WUNLOCK: the watch list's spin lock.  Clobbers the flags.
%macro WLOCK 0
%%try:
  lock bts dword [wlock], 0
  jnc %%got
%%spin:
  pause
  test dword [wlock], 1
  jnz %%spin
  jmp %%try
%%got:
%endmacro
%macro WUNLOCK 0
  mov dword [wlock], 0
%endmacro

section .bss
alignb 64
fxi_ptr:     array PS_CPUS * fxi_t_size
             alignb 64
wlock:       resd 1                               ; the watch list's lock (wlines, wmask, wn)
             alignb 64
fxi_idle:    resb PS_CPUS                         ; 1: the CPU is idle (not being run)
             alignb 8
wait_q:      resd PS_CPUS                         ; quanta to wait before the next probe
backoff:     resd PS_CPUS                         ; the wait after a failed probe
pins:        resd PS_CPUS                         ; int_pins when it went idle
; statistics since the last fxi_report: quanta skipped, wake-ups by a watched line / interrupt,
; probes that found a loop / didn't, and why not: outside RAM or kseg0/1, a store that changes
; memory, an exception, out of steps or snapshots, too many lines to watch
st_skip:     resd PS_CPUS
st_wline:    resd PS_CPUS
st_wint:     resd PS_CPUS
st_pok:      resd PS_CPUS
st_pfail:    resd PS_CPUS
st_why:      resd PS_CPUS * 6                     ; (6: out of snapshots, as against steps)
st_fpc:      resd PS_CPUS                         ; the first pc of the last probe out of steps
st_fsteps:   resd PS_CPUS                         ; steps the last successful probe took

section .rdata
s_skip:      db " skip=", 0
s_wake:      db " wake=", 0
s_slash:     db "/", 0
s_probe:     db " probe=", 0
s_why:       db " why=", 0
s_steps:     db " steps=", 0

section .text

; snapshot(rbx = r3k_t, rdi = destination): the state the CPU's future depends on, SNAP bytes
; (unused bytes zero); returns its hash in rax.  Clobbers rcx, rdx, rsi, r8.
snapshot:
  push rdi
  mov ecx, SNAP / 8
  xor eax, eax
  rep stosq
  mov rdi, [rsp]
  mov eax, [rbx + r3k_t.fetch_pc]
  stosd
  mov eax, [rbx + r3k_t.fx_ds]
  stosd
  mov eax, [rbx + r3k_t.fx_target]
  stosd
  movzx eax, byte [rbx + r3k_t.int_req]
  stosd
  lea rsi, [rbx + r3k_t.regs]                     ; GPRs
  mov ecx, 32
  rep movsd
  mov eax, [rbx + r3k_t.hi]
  stosd
  mov eax, [rbx + r3k_t.lo]
  stosd
  lea rsi, [rbx + r3k_t.cop0]
  mov ecx, 16
  rep movsd
  mov eax, [rbx + r3k_t.cpcond]
  stosd
  mov eax, [rbx + r3k_t.int_pins]
  stosd
  mov eax, [rbx + r3k_t.fp_irq]
  stosd
  lea rsi, [rbx + r3k_t.fgr]
  mov ecx, 32
  rep movsd
  mov eax, [rbx + r3k_t.fcr31]
  stosd
  pop rdi
  xor eax, eax                                    ; hash: two CRC32C chains over the qwords
  xor edx, edx
  xor ecx, ecx
.hash:
  crc32 rax, qword [rdi + rcx*8]
  crc32 rdx, qword [rdi + rcx*8 + 8]
  add ecx, 2
  cmp ecx, SNAP / 8
  jb .hash
  shl rdx, 32
  xor rax, rdx
  ret

%if (16 + 32*4 + 8 + 16*4 + 12 + 32*4 + 4) > SNAP
  %error "fxidle.asm: the snapshot outgrew SNAP"
%endif

; u32 fxi_skip(u32 cpu ecx): CPU ecx is next in the round.  1 = it is idle and stays so: don't
; run it (the caller moves its clock on); 0 = run it.  While g_skip_hold is set an idle CPU wakes,
; counted as an interrupt's wake, and runs (host/b2r.asm skip_hold).
fxi_skip:
  mov r8, [g_fx_ctx]
  mov eax, ecx
  lea rdx, [fxi_idle]
  lock btr dword [r8 + fx_ctx_t.wake], eax
  jnc .look
  cmp byte [rdx + rax], 0                         ; its watched lines were written: it wakes
  je .unwatch
  mov byte [rdx + rax], 0
  lea r10, [st_wline]
  inc dword [r10 + rax*4]
  jmp .unwatch
.look:
  cmp byte [rdx + rax], 0
  je .run
  lea r8, [g_node]
  mov r8, [r8 + rax*8]
  mov r9, [r8 + node_t.cpu]
  cmp byte [r9 + r3k_t.int_req], 0
  jne .wake
  lea r10, [pins]
  mov r11d, [r9 + r3k_t.int_pins]
  cmp r11d, [r10 + rax*4]
  jne .wake
  cmp dword [g_skip_hold], 0
  jne .wake
  lea r10, [st_skip]
  inc dword [r10 + rax*4]
  mov eax, 1
  ret
.wake:
  lea r10, [st_wint]
  inc dword [r10 + rax*4]
  mov byte [rdx + rax], 0
.unwatch:
  mov ecx, eax                                    ; it leaves the watch list
  mov eax, 1
  shl eax, cl
  mov ecx, eax
  call unwatch
.run:
  xor eax, eax
  ret

; u32 fxi_recheck(u32 cpu ecx): for an idle CPU's thread that woke on its own (-M): if a line its
; loop reads no longer holds what the probe saw, a wake was missed (a store between the probe and
; the listing, or one that read the list while it changed): it wakes now and leaves the list.
; 1 = woken, 0 = still idle (or not idle).  Clobbers rax, rcx, rdx, r8-r11.
fxi_recheck:
  mov eax, ecx
  lea rdx, [fxi_idle]
  cmp byte [rdx + rax], 0
  je .no
  push rbp
  imul rbp, rax, fxi_t_size
  mov r8, [fxi_ptr]
  add rbp, r8
  mov r8, [g_node]                                ; (every CPU shares the RAM)
  mov r8, [r8 + node_t.cpu]
  mov r8, [r8 + r3k_t.ram]
  call lines_same
  pop rbp
  test eax, eax
  jnz .no
  mov eax, ecx
  lea rdx, [fxi_idle]
  mov byte [rdx + rax], 0
  lea r10, [st_wline]
  inc dword [r10 + rax*4]
  push rax
  mov ecx, eax
  mov eax, 1
  shl eax, cl
  mov ecx, eax
  sub rsp, 40
  call unwatch
  add rsp, 40
  pop rax
  mov eax, 1
  ret
.no:
  xor eax, eax
  ret

; u32 fxi_look(u32 cpu ecx): for the system thread (-M, sys/mt.asm mt_looks): 1 if CPU ecx is idle and
; a line its loop reads no longer holds what its probe saw.  It only looks: the CPU's thread may be
; waking and probing again meanwhile, its lines changing, and a wrong 1 only wakes it once more.
; Clobbers rax, rdx, r8-r11.
fxi_look:
  mov eax, ecx
  lea rdx, [fxi_idle]
  cmp byte [rdx + rax], 0
  je .no
  push rbp
  imul rbp, rax, fxi_t_size
  mov r8, [fxi_ptr]
  add rbp, r8
  mov r8, [g_node]
  mov r8, [r8 + node_t.cpu]
  mov r8, [r8 + r3k_t.ram]
  call lines_same
  pop rbp
  xor eax, 1
  ret
.no:
  xor eax, eax
  ret

; lines_same(rbp = fxi_t, r8 = RAM): eax = 1 if every line the probe listed holds what it held
; when the probe first read it, else 0.  Keeps rcx.  Clobbers rax, rdx, r9-r11.
lines_same:
  mov r9d, [rbp + fxi_t.nlines]
  xor r10d, r10d
.line:
  cmp r10d, r9d
  jae .same
  mov eax, [rbp + fxi_t.lines + r10*4]
  mov r11d, r10d
  shl r11d, 4
  mov rdx, [r8 + rax]
  cmp rdx, [rbp + fxi_t.lvals + r11]
  jne .changed
  mov rdx, [r8 + rax + 8]
  cmp rdx, [rbp + fxi_t.lvals + r11 + 8]
  jne .changed
  inc r10d
  jmp .line
.same:
  mov eax, 1
  ret
.changed:
  xor eax, eax
  ret

; unwatch(ecx = a mask of CPUs): they stop watching every line; lines nobody watches leave the
; list, and FXC_WATCH stays only on pages that still have one (it never goes from those, not for a
; moment: a store meanwhile would miss it).  Under the watch list's lock.  The stores that read the
; list take no lock and read it from its end: a line that moves down is at its new place, its mask first,
; before its old one is written over.  Clobbers rax, rcx, rdx, r8-r11.
unwatch:
  push rbx
  WLOCK
  mov r8, [g_fx_ctx]
  mov r9, [r8 + fx_ctx_t.code]
  not ecx                                         ; ecx = the watchers that stay
  xor eax, eax                                    ; eax = the entry read, edx = the lines that stay: in front,
  xor edx, edx                                    ; those that go behind them
.line:
  cmp eax, [r8 + fx_ctx_t.wn]
  jae .packed
  mov r11d, [r8 + fx_ctx_t.wmask + rax*4]
  and r11d, ecx
  jz .drop
  mov r10d, [r8 + fx_ctx_t.wlines + rax*4]
  mov ebx, [r8 + fx_ctx_t.wlines + rdx*4]
  mov [r8 + fx_ctx_t.wmask + rdx*4], r11d
  mov [r8 + fx_ctx_t.wlines + rdx*4], r10d
  mov [r8 + fx_ctx_t.wlines + rax*4], ebx
  inc edx
.drop:
  inc eax
  jmp .line
.packed:
  mov [r8 + fx_ctx_t.wn], edx
.gone:                                            ; eax = the lines there were: each that went
  cmp eax, edx
  je .ret
  dec eax
  mov r10d, [r8 + fx_ctx_t.wlines + rax*4]
  xor ecx, ecx
.same:                                            ; does another line have its page?
  cmp ecx, edx
  jae .clear
  mov r11d, [r8 + fx_ctx_t.wlines + rcx*4]
  xor r11d, r10d
  inc ecx
  cmp r11d, 4096
  jae .same
  jmp .gone
.clear:
  shr r10d, 12
  lock and byte [r9 + r10], ~FXC_WATCH
  jmp .gone
.ret:
  WUNLOCK
  pop rbx
  ret

; void fxi_after(u32 cpu ecx): CPU ecx just ran a quantum.  Probe it unless it is backing off.
fxi_after:
  mov dword [g_idle_active], 1                    ; (it ran: host/b2r.asm dev_wait)
  cmp dword [g_idle_off], 0
  jne .ret
  mov eax, ecx
  lea rdx, [wait_q]
  cmp dword [rdx + rax*4], 0
  je .probe
  dec dword [rdx + rax*4]
.ret:
  ret
.probe:
  push rbx
  push rbp
  push rsi
  push rdi
  push r12
  push r13
  push r14
  push r15
  sub rsp, 40
  mov r12d, ecx
  lea rax, [g_node]
  mov rax, [rax + r12*8]
  mov rbx, [rax + node_t.cpu]                     ; r3k_t
  imul rbp, r12, fxi_t_size                       ; rbp = its scratch
  mov rax, [fxi_ptr]
  add rbp, rax
  call probe                                      ; eax = 0 idle, else the failure's cause + 1
  test eax, eax
  jnz .fail
  lea rax, [fxi_idle]
  mov byte [rax + r12], 1
  mov eax, [rbx + r3k_t.int_pins]
  lea rcx, [pins]
  mov [rcx + r12*4], eax
  lea rcx, [backoff]
  and dword [rcx + r12*4], 0
  lea rcx, [st_pok]
  inc dword [rcx + r12*4]
  jmp .out
.fail:
  dec eax
  imul eax, eax, PS_CPUS * 4
  lea rcx, [st_why]
  add rcx, rax
  inc dword [rcx + r12*4]
  lea rax, [st_pfail]
  inc dword [rax + r12*4]
  lea rax, [backoff]
  mov ecx, [rax + r12*4]
  lea ecx, [rcx*2 + 1]
  cmp ecx, BACKOFF_MAX
  jbe .bk
  mov ecx, BACKOFF_MAX
.bk:
  mov [rax + r12*4], ecx
  lea rax, [wait_q]
  mov [rax + r12*4], ecx
.out:
  add rsp, 40
  pop r15
  pop r14
  pop r13
  pop r12
  pop rdi
  pop rsi
  pop rbp
  pop rbx
  ret

; probe(rbx = r3k_t, rbp = its fxi_t, r12 = its number): eax = 0 when the CPU is in a pure
; polling loop (and its lines are now watched), else 1 + the cause: 0 outside RAM / kseg0-1 or an
; unsupported access, 1 a store that changes memory (or a listed line written before it was
; listed), 2 an exception, 3 out of steps or snapshots, 4 too many lines to watch.
; Clobbers everything but rbx, rbp, r12 (and steps the CPU).
probe:
  sub rsp, 40
  mov rcx, rbx                                    ; (kpa looks at the r3k_t's TLB)
  call r3k_fx_tlb
  and dword [rbp + fxi_t.nlines], 0
  mov r13, [rbx + r3k_t.stat_exc]                 ; r13 = exceptions before
  cmp dword [rbx + r3k_t.fx_ds], 0                ; in a delay slot (a short loop is full of
  je .start                                       ; them): one step out of it first, so the
  call look                                       ; first pc is a boundary snapshots can repeat
  test eax, eax
  jnz .out
  mov rcx, rbx
  mov edx, 1
  call r3k_fx_run
  cmp [rbx + r3k_t.stat_exc], r13
  jne .f_exc
  cmp dword [rbx + r3k_t.fx_ds], 0
  jne .f_ds
.start:
  mov r14d, [rbx + r3k_t.fetch_pc]                ; r14d = the first pc
  xor r15d, r15d                                  ; r15 = snapshots taken
  mov dword [rsp + 32], PROBE_STEPS
.snap:
  cmp r15d, MAX_SNAPS
  jae .f_snaps
  mov eax, r15d
  imul rdi, rax, SNAP
  lea rdi, [rbp + fxi_t.snaps + rdi]
  call snapshot
  mov [rbp + fxi_t.hashes + r15*8], rax
  xor esi, esi                                    ; an earlier snapshot equal to this one?
.scan:
  cmp esi, r15d
  jae .scanned
  cmp rax, [rbp + fxi_t.hashes + rsi*8]
  jne .scan_next
  push rax
  push rsi
  push rdi
  imul rsi, rsi, SNAP
  lea rsi, [rbp + fxi_t.snaps + rsi]
  mov ecx, SNAP
  repe cmpsb
  pop rdi
  pop rsi
  pop rax
  je .found
.scan_next:
  inc esi
  jmp .scan
.scanned:
  inc r15d
.step:
  dec dword [rsp + 32]
  js .f_steps
  call look                                       ; the next instruction's memory access
  test eax, eax
  jnz .out
  mov rcx, rbx
  mov edx, 1
  call r3k_fx_run
  cmp [rbx + r3k_t.stat_exc], r13
  jne .f_exc
  mov eax, [rbx + r3k_t.fetch_pc]
  cmp eax, r14d
  jne .step
  cmp dword [rbx + r3k_t.fx_ds], 0
  jne .step
  jmp .snap
.found:                                           ; watch its lines (r3k.inc section 14)
  and dword [rsp + 36], 0                         ; (1: a page gets its FXC_WATCH)
  WLOCK
  mov r8, [g_fx_ctx]
  mov r9, [r8 + fx_ctx_t.code]
  mov ecx, r12d
  mov r10d, 1
  shl r10d, cl                                    ; r10d = this CPU's bit
  xor esi, esi
.watch:
  cmp esi, [rbp + fxi_t.nlines]
  jae .watched
  mov eax, [rbp + fxi_t.lines + rsi*4]
  mov ecx, [r8 + fx_ctx_t.wn]                     ; listed already? then it watches it too
.dup:
  test ecx, ecx
  jz .add
  dec ecx
  cmp [r8 + fx_ctx_t.wlines + rcx*4], eax
  jne .dup
  or [r8 + fx_ctx_t.wmask + rcx*4], r10d
  jmp .next_line
.add:
  mov ecx, [r8 + fx_ctx_t.wn]
  cmp ecx, FX_WLINES
  jae .f_lines
  mov [r8 + fx_ctx_t.wlines + rcx*4], eax
  mov [r8 + fx_ctx_t.wmask + rcx*4], r10d
  inc dword [r8 + fx_ctx_t.wn]
  shr eax, 12
  test byte [r9 + rax], FXC_WATCH
  jnz .next_line
  lock or byte [r9 + rax], FXC_WATCH
  mov dword [rsp + 36], 1
.next_line:
  inc esi
  jmp .watch
.watched:
  WUNLOCK
  mfence                                          ; (the list is out before lines_same reads)
  cmp dword [rsp + 36], 0
  je .seen
  mov rcx, r8                                     ; (the stores that don't look at code[] yet)
  call r3k_fx_watched
.seen:
  mov r8, [rbx + r3k_t.ram]                       ; a line written since the probe read it, by a
  call lines_same                                 ; store that came before FXC_WATCH: not idle
  test eax, eax
  jz .f_late
  mov eax, PROBE_STEPS
  sub eax, [rsp + 32]
  lea rcx, [st_fsteps]
  mov [rcx + r12*4], eax
  xor eax, eax
  jmp .out
.f_lines:                                         ; the lines it listed so far go again
  WUNLOCK
  mov ecx, r10d
  call unwatch
  mov eax, 5
  jmp .out
.f_late:
  mov ecx, r12d
  mov eax, 1
  shl eax, cl
  mov ecx, eax
  call unwatch
  mov eax, 2
  jmp .out
.f_exc:
  mov eax, 3
  jmp .out
.f_snaps:
  lea rcx, [st_fpc]
  mov [rcx + r12*4], r14d
  mov eax, 6
  jmp .out
.f_ds:                                            ; (counted with "out of steps", which never
  mov eax, 4                                      ; happens with a short loop)
  jmp .out
.f_steps:
  mov eax, 4
.out:
  add rsp, 40
  ret

; look(rbx = r3k_t, rbp = its fxi_t): the instruction at fetch_pc, before it runs.  eax = 0 to go
; on (a load's line recorded, with what it holds), else probe's cause + 1 (1 outside RAM / unsupported, 2 a changing store, 5 too
; many lines).  Clobbers rax, rcx, rdx, rsi, r8-r11.
look:
  mov eax, [rbx + r3k_t.fetch_pc]
  call kpa                                        ; ecx = pa, or CF
  jc .f_out
  mov rsi, [rbx + r3k_t.ram]
  mov r8d, [rsi + rcx]                            ; the instruction (host-native words)
  mov eax, r8d
  shr eax, 26                                     ; opcode
  cmp eax, 0x20
  jb .ok                                          ; not a memory operation
  mov ecx, r8d                                    ; va = rs + simm16
  shr ecx, 21
  and ecx, 31
  mov r9d, [rbx + r3k_t.regs + rcx*4]
  movsx edx, r8w
  add r9d, edx
  mov r10d, r8d                                   ; r10d = rt
  shr r10d, 16
  and r10d, 31
  cmp eax, 0x26
  jbe .load                                       ; LB LH LWL LW LBU LHU LWR
  cmp eax, 0x31
  je .load                                        ; LWC1
  cmp eax, 0x28
  je .sb
  cmp eax, 0x29
  je .sh
  cmp eax, 0x2B
  je .sw
  cmp eax, 0x39
  je .swc1
.f_out:                                           ; SWL, SWR, LWCz / SWCz but 1, reserved
  mov eax, 1
  ret
.load:
  mov eax, r9d
  call kpa
  jc .f_out
  and ecx, ~15
  mov eax, [rbp + fxi_t.nlines]
  xor edx, edx
.seen:
  cmp edx, eax
  jae .new
  cmp [rbp + fxi_t.lines + rdx*4], ecx
  je .ok
  inc edx
  jmp .seen
.new:
  cmp eax, PROBE_LINES
  jae .f_lines
  mov [rbp + fxi_t.lines + rax*4], ecx
  shl eax, 4                                      ; and what it holds now (lines_same)
  mov rdx, [rsi + rcx]
  mov [rbp + fxi_t.lvals + rax], rdx
  mov rdx, [rsi + rcx + 8]
  mov [rbp + fxi_t.lvals + rax + 8], rdx
  inc dword [rbp + fxi_t.nlines]
.ok:
  xor eax, eax
  ret
.f_lines:
  mov eax, 5
  ret
.sw:
  mov edx, [rbx + r3k_t.regs + r10*4]
  jmp .word
.swc1:
  mov edx, [rbx + r3k_t.fgr + r10*4]
.word:
  test r9d, 3
  jnz .f_out                                      ; (it would fault: not a polling loop)
  mov eax, r9d
  call kpa
  jc .f_out
  cmp [rsi + rcx], edx
  jne .f_store
  jmp .ok
.sb:
  mov eax, r9d
  call kpa
  jc .f_out
  xor ecx, 3                                      ; guest byte → host byte (r3k.inc section 2)
  mov dl, [rbx + r3k_t.regs + r10*4]
  cmp [rsi + rcx], dl
  jne .f_store
  jmp .ok
.sh:
  test r9d, 1
  jnz .f_out
  mov eax, r9d
  call kpa
  jc .f_out
  xor ecx, 2                                      ; guest halfword → host halfword
  mov dx, [rbx + r3k_t.regs + r10*4]
  cmp [rsi + rcx], dx
  jne .f_store
  jmp .ok
.f_store:
  mov eax, 2
  ret

; kpa(eax = va, rbx = r3k_t): ecx = the RAM pa of va, through the TLB for kuseg / kseg2 (IRIX's
; idle loop reads its per-CPU data through a wired kseg2 entry); CF if it doesn't translate (as a
; load: no match, or not valid) or is outside RAM.  Status is kept as it was (r3k_tlb_find sets
; TS on a multiple match).  Clobbers rax, r9, zmm0, zmm1, k1-k4.
kpa:
  mov ecx, eax
  sub eax, 0x80000000
  cmp eax, 0x40000000
  jae .mapped
  and ecx, 0x1FFFFFFF
.ram:
  cmp ecx, [rbx + r3k_t.fx_ram_size]
  jae .no
  clc
  ret
.mapped:
  push rbp
  push rdx
  push rcx                                        ; (the va)
  lea rbp, [rbx + R3K_MID]                        ; (r3k_tlb_find addresses the CPU by it)
  mov edx, [rbx + r3k_t.cop0 + R3K_C0_STATUS*4]
  mov eax, ecx
  and eax, R3K_PAGE_MASK
  mov r9d, [rbx + r3k_t.cop0 + R3K_C0_ENTRYHI*4]
  and r9d, R3K_ENTRYHI_ASID
  or eax, r9d                                     ; probe = VPN | ASID
  call r3k_tlb_find                               ; ecx = index or -1 (preserves rax, rdx)
  mov [rbx + r3k_t.cop0 + R3K_C0_STATUS*4], edx
  pop rax                                         ; the va
  pop rdx
  pop rbp
  test ecx, ecx
  js .no
  mov r9d, [rbx + r3k_t.tlb_lo + rcx*4]
  test r9d, R3K_ENTRYLO_V
  jz .no
  mov ecx, r9d
  and ecx, R3K_PAGE_MASK
  and eax, ~R3K_PAGE_MASK
  or ecx, eax
  jmp .ram
.no:
  stc
  ret

; void fxi_report(): -P.  Logs "fxidle: cpuN skip=Q wake=L/I probe=O/F why=a/b/c/d/e" since the
; last report (quanta skipped; wake-ups by a watched line / an interrupt; probes that found a
; loop / didn't, and why not: outside RAM, a changing store, an exception, out of steps, too many
; lines), then clears the counts.
fxi_report:
  push rbx
  push rsi
  sub rsp, 40
  LOG "fxidle:"
  xor ebx, ebx
.cpu:
  LOG "  cpu", DEC ebx
  lea rsi, [st_skip]
  lea rcx, [s_skip]
  call .field
  lea rsi, [st_wline]
  lea rcx, [s_wake]
  call .field
  lea rsi, [st_wint]
  lea rcx, [s_slash]
  call .field
  lea rsi, [st_pok]
  lea rcx, [s_probe]
  call .field
  lea rsi, [st_pfail]
  lea rcx, [s_slash]
  call .field
  lea rsi, [st_why]
  lea rcx, [s_why]
  call .field
%assign k 1
%rep 5
  lea rsi, [st_why + k*PS_CPUS*4]
  lea rcx, [s_slash]
  call .field
%assign k k + 1
%endrep
  lea rax, [st_fpc]
  mov ecx, [rax + rbx*4]
  LOG " stuck@", HEX32 ecx
  lea rsi, [st_fsteps]
  lea rcx, [s_steps]
  call .field
  inc ebx
  cmp ebx, [g_ncpus]
  jb .cpu
  mov rax, [g_fx_ctx]
  ; the last watched word written, and the pc that stored it
  LOG "  woken by pa ", HEX32 dword [rax + fx_ctx_t.wake_pa], " from pc ", \
      HEX32 dword [rax + fx_ctx_t.wake_pc], NL
  add rsp, 40
  pop rsi
  pop rbx
  ret
.field:                                           ; rcx = label, rsi = counts: log, clear
  sub rsp, 40
  call log_str
  mov ecx, [rsi + rbx*4]
  and dword [rsi + rbx*4], 0
  call log_dec
  add rsp, 40
  ret
