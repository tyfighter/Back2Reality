;
; idle.asm - not emulating CPUs that are only waiting
;
; ════════════════════════════════════════════════════════════════════════════════════════════════
;  An SMP IRIX keeps its idle CPUs spinning in the kernel's idle loop (idle() polling the run
;  queues through checkRunq), and the emulator would spend a full share of the host on each of
;  them.  The loop changes nothing: from one pass to the next the CPU's state repeats exactly,
;  and nothing it does can change until memory it reads changes or an interrupt arrives.  Such a
;  CPU can be left alone: its clock moves on, it isn't run.  Nothing here knows IRIX; it spots any
;  pure polling loop.
;
;  Finding one.  After a quantum in which the CPU made no write that changed anything and took no
;  exception, it is probed: stepped one cycle at a time (up to PROBE_CYCLES) from the fetch pc it
;  stopped at.  Every pc of a loop recurs once per pass, so a snapshot of everything the CPU's
;  future depends on - fetch pc, the pipeline latches, GPRs, HI/LO, COP0, the R3010 registers -
;  is taken whenever the fetch pc is back at that first pc.  When a snapshot repeats an earlier
;  one exactly, with no bus access at all and no exception in between, the CPU is in a cycle
;  that only reads its caches: it is idle.  (Nothing timing-only is compared: cache contents, the
;  write buffer and stream state, the micro-TLB.  The TLB isn't in the snapshot either: a loop
;  that wrote it with TLBWR/TLBWI would be taken for idle - a polling loop doesn't.)  A probe
;  that finds no repeat backs off: the next one waits twice as many quanta (up to BACKOFF_MAX),
;  so loops that merely happen to make no stores cost next to nothing.
;
;  Waking.  Every word the loop reads hits the CPU's D-cache (the probe saw no bus read), and
;  the D-cache is included in the L2 (l2.asm).  Another CPU's write, or an IO write, to such a
;  word takes its line away from this L2, and l1_inval (l2.asm) clears the D-cache entry: when it
;  clears a valid one it sets node_t.snooped.  Writes to lines the D-cache doesn't hold can't
;  matter, and don't wake the CPU.  So the CPU runs again as soon as, at a round boundary:
;    - its D-cache lost a word to someone else (snooped; the CPU's own replacements can't
;      happen, it isn't running),
;    - an interrupt is requested (int_req), or its interrupt pins changed at all.
;
;  Loops that refill a line (2026-11-07, with the graphics up).  IRIX's idle path also polls words
;  that other CPUs keep writing, and a D-cache conflict inside the loop then refills a line or two
;  from memory every pass: never a repeat with no bus access, so such a CPU was never skipped.  A
;  repeat is also accepted with up to 4 bus reads since the earlier snapshot, if none of them was
;  uncached (node_t.rd_bad unchanged) and each data line read (node_t.rd_ring, the last 4) is held
;  in this CPU's L2 (l2_holds).  Those lines become node_t.iw[0..3], and l1_inval wakes the CPU
;  when one is taken away, just as for a D-cache word: the loop rereads them from its L2 each pass,
;  and nothing can change them without taking them from it.
;
;  It then resumes where it stopped, as if it had kept looping: a waiting CPU wakes up to one
;  quantum later than it would have - timing, not behaviour, since it wrote nothing meanwhile.
;  (The wake-up usually finds the loop again with different values in its registers - those it
;  loaded from the data that changed - so it is probed afresh, cheaply.)
;
;  Counters (node_t): q_wr counts the bus writes that change something - device writes, and RAM
;  writes of a value the word doesn't already hold (IRIX's console CPU calls conbuf_flush from
;  the idle loop, which saves the same registers on its stack each time); q_rd counts bus reads
;  (refills, uncached and device reads).  Both from the core's callbacks (node.asm); snooped is
;  set by l1_inval.  (A silent store still goes through the L2 as usual, snoops and all.)  The
;  CPU's stores into lines its L2 granted it (node.asm wg_offer) make no callback: the core sets
;  r3k_t.wg_changed instead when one changes memory, and it counts with q_wr.
; ════════════════════════════════════════════════════════════════════════════════════════════════
;

%include "sys.inc"
%include "mem.inc"
%include "short.inc"                              ; (sys/: shorter instructions)
%include "logf.inc"                               ; (sys/: LOG)

default rel
bits 64

global idle_skip, idle_after, idle_report, g_idle_off, g_idle_active, g_skip_hold
extern r3k_run
extern l2_holds

PROBE_CYCLES equ 1024                             ; cycles a probe may step
MAX_SNAPS    equ 32                               ; returns to the first pc it may compare
SNAP         equ 512                              ; bytes per snapshot
BACKOFF_MAX  equ 4096                             ; quanta between probes, at most

section .bss
alignb 64
snaps_ptr:   array MAX_SNAPS * SNAP               ; one probe at a time
hashes:      resq MAX_SNAPS
reads:       resd MAX_SNAPS                       ; q_rd at each snapshot
bads:        resd MAX_SNAPS                       ; rd_bad at each snapshot
idle:        resb PS_CPUS                         ; 1: the CPU is idle (not being run)
             alignb 8
wait_q:      resd PS_CPUS                         ; quanta to wait before the next probe
backoff:     resd PS_CPUS                         ; the wait after a failed probe
last_exc:    resq PS_CPUS                         ; stat_exc after the CPU's last quantum
pins:        resd PS_CPUS                         ; int_pins when it went idle
g_idle_off:  resd 1                               ; -I: never skip
g_idle_active: resd 1                             ; a CPU has worked: here, a quantum that wrote something
                                                  ; or took an exception (host/b2r.asm's dev_wait clears
                                                  ; it, and says what else sets it)
g_skip_hold: resd 1                               ; this round, an idle CPU runs anyway (host/b2r.asm
                                                  ; skip_hold: the pipe's work in flight on cycle time)
; statistics since the last idle_report: quanta skipped, wake-ups by snoop / by interrupt,
; probes that found a loop / didn't
st_skip:     resd PS_CPUS
st_wsnoop:   resd PS_CPUS
st_wint:     resd PS_CPUS
st_pok:      resd PS_CPUS
st_pfail:    resd PS_CPUS
st_why:      resd PS_CPUS * 5                     ; probe failures by cause ("why=" in -P): an exception,
                                                  ; a write, out of cycles, out of snapshots, and a
                                                  ; repeat that can't be watched (too many or uncached
                                                  ; reads, counted per repeat; or a line not in the L2)

section .rdata
s_skip:      db " skip=", 0
s_wake:      db " wake=", 0
s_slash:     db "/", 0
s_probe:     db " probe=", 0
s_why:       db " why=", 0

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
  mov [rdi], eax
  mov ax, [rbx + r3k_t.int_req]                   ; int_req, if_blocked
  mov [rdi + 4], ax
  lea rsi, [rbx + r3k_t.rd_entry]                 ; the latches, L_rd to L_wb
  lea rdi, [rdi + 8]
  mov ecx, r3k_t.regs - r3k_t.rd_entry
  rep movsb
  lea rsi, [rbx + r3k_t.regs]                     ; GPRs, HI, LO
  mov ecx, r3k_t.md_ready - r3k_t.regs
  rep movsb
  lea rsi, [rbx + r3k_t.cop0]
  mov ecx, 16 * 4
  rep movsb
  mov eax, [rbx + r3k_t.cpcond]
  stosd
  mov eax, [rbx + r3k_t.int_pins]
  stosd
  mov eax, [rbx + r3k_t.fp_irq]
  stosd
  lea rsi, [rbx + r3k_t.fgr]
  mov ecx, 32 * 4
  rep movsb
  mov eax, [rbx + r3k_t.fcr31]
  stosd
  pop rdi
  ; hash: four interleaved CRC32C chains over the qwords (independent, so they overlap)
  xor eax, eax
  xor edx, edx
  xor r8d, r8d
  xor esi, esi
  xor ecx, ecx
.hash:
  crc32 rax, qword [rdi + rcx*8]
  crc32 rdx, qword [rdi + rcx*8 + 8]
  crc32 r8, qword [rdi + rcx*8 + 16]
  crc32 rsi, qword [rdi + rcx*8 + 24]
  add ecx, 4
  cmp ecx, SNAP / 8
  jb .hash
  shl rdx, 32
  or rax, rdx
  shl rsi, 32
  or r8, rsi
  xor rax, r8
  ret

%if (8 + (r3k_t.regs - r3k_t.rd_entry) + (r3k_t.md_ready - r3k_t.regs) + 64 + 12 + 128 + 4) > SNAP
  %error "idle.asm: the snapshot outgrew SNAP"
%endif

; u32 idle_skip(u32 cpu ecx): CPU ecx is next in the round.  1 = it is idle and stays so: don't
; run it (the caller moves its clock on); 0 = run it.  While g_skip_hold is set an idle CPU wakes,
; counted as an interrupt's wake, and runs (host/b2r.asm skip_hold).
idle_skip:
  mov eax, ecx
  lea rdx, [idle]
  cmp byte [rdx + rax], 0
  je .run
  lea r8, [g_node]
  mov r8, [r8 + rax*8]
  mov r9, [r8 + node_t.cpu]
  cmp dword [r8 + node_t.snooped], 0
  jne .wake_snoop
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
.wake_snoop:
  lea r10, [st_wsnoop]
  inc dword [r10 + rax*4]
  mov byte [rdx + rax], 0
  xor eax, eax
  ret
.wake:
  lea r10, [st_wint]
  inc dword [r10 + rax*4]
  mov byte [rdx + rax], 0
.run:
  xor eax, eax
  ret

; void idle_after(u32 cpu ecx): CPU ecx just ran a quantum.  Probe it if it may be polling.
idle_after:
  push rbx
  push rsi
  push rdi
  push r12
  push r13
  push r14
  push r15
  sub rsp, 48
  mov r12d, ecx
  lea rax, [g_node]
  mov r13, [rax + r12*8]                          ; node
  mov rbx, [r13 + node_t.cpu]                     ; r3k_t
  lea r14, [last_exc]
  cmp dword [g_idle_off], 0
  jne .active
  ; a candidate: no write, no exception this quantum
  mov rax, [rbx + r3k_t.stat_exc]
  cmp rax, [r14 + r12*8]
  jne .active
  cmp dword [r13 + node_t.q_wr], 0
  jne .active
  cmp dword [rbx + r3k_t.wg_changed], 0           ; (the stores into granted lines)
  jne .active
  lea rax, [wait_q]
  cmp dword [rax + r12*4], 0
  je .probe
  dec dword [rax + r12*4]
  jmp .reset
.probe:
  mov dword [r13 + node_t.q_rd], 0
  mov eax, [rbx + r3k_t.fetch_pc]
  mov [rsp + 32], eax                             ; the pc the snapshots are taken at
  mov dword [rsp + 36], PROBE_CYCLES              ; cycles left
  xor r15d, r15d                                  ; r15 = snapshots taken
.snap:
  mov eax, r15d
  imul rdi, rax, SNAP
  mov rax, [snaps_ptr]
  add rdi, rax
  call snapshot                                   ; rax = hash of the state now
  lea rcx, [hashes]
  mov [rcx + r15*8], rax
  lea rcx, [reads]
  mov edx, [r13 + node_t.q_rd]
  mov [rcx + r15*4], edx
  lea rcx, [bads]
  mov edx, [r13 + node_t.rd_bad]
  mov [rcx + r15*4], edx
  ; any earlier snapshot equal to this one, with no bus read since?
  xor esi, esi
.scan:
  cmp esi, r15d
  jae .scanned
  lea rcx, [hashes]
  cmp rax, [rcx + rsi*8]
  jne .scan_next
  lea rcx, [reads]
  mov edx, [r13 + node_t.q_rd]
  sub edx, [rcx + rsi*4]
  mov [rsp + 40], edx                             ; bus reads since that snapshot
  jz .same_reads
  cmp edx, 4                                      ; a few whole-line memory refills each pass (a
  ja .scan_rd                                     ; D-cache conflict inside the loop) and no other
  lea rcx, [bads]                                 ; read: still a pure polling loop, if the lines
  mov edx, [r13 + node_t.rd_bad]                  ; can be watched (below, .watch)
  cmp edx, [rcx + rsi*4]
  jne .scan_rd
.same_reads:
  push rax
  push rsi
  push rdi
  imul rsi, rsi, SNAP                             ; compare the bytes too
  mov rcx, [snaps_ptr]
  add rsi, rcx
  mov ecx, SNAP
  repe cmpsb
  pop rdi
  pop rsi
  pop rax
  je .found
.scan_next:
  inc esi
  jmp .scan
.scan_rd:                                         ; the state repeated, but its reads can't be watched
  lea rcx, [st_why]
  inc dword [rcx + r12*4 + 4*PS_CPUS*4]
  jmp .scan_next
.scanned:
  inc r15d
  cmp r15d, MAX_SNAPS
  mov eax, 3
  jae .fail_why
.step:                                            ; one more cycle ...
  dec dword [rsp + 36]
  mov eax, 2
  js .fail_why
  mov rcx, rbx
  mov edx, 1
  call r3k_run
  mov rax, [rbx + r3k_t.stat_exc]
  cmp rax, [r14 + r12*8]
  mov eax, 0
  jne .fail_why
  cmp dword [r13 + node_t.q_wr], 0
  mov eax, 1
  jne .fail_why
  cmp dword [rbx + r3k_t.wg_changed], 0
  jne .fail_why
  mov eax, [rbx + r3k_t.fetch_pc]                 ; ... until IF is back at the first pc
  cmp eax, [rsp + 32]
  jne .step
  jmp .snap
.found:                                           ; a pure polling loop: idle
  ; The lines its pass refilled (rd_ring, the last [rsp + 40] reads) become node_t.iw: l1_inval
  ; wakes the CPU when one is taken from its L2, as when a D-cache word is.  So each must be in
  ; its L2 now - a line it doesn't hold could be written with no snoop of this L2 - or the
  ; probe fails.  Fetches aren't watched (the L2 holds data only; nothing writes the code of an
  ; idle loop without an IPI to flush caches).
  mov dword [r13 + node_t.iw], -1
  mov dword [r13 + node_t.iw + 4], -1
  mov dword [r13 + node_t.iw + 8], -1
  mov dword [r13 + node_t.iw + 12], -1
  mov esi, [rsp + 40]                             ; reads to watch
.watch:
  test esi, esi
  jz .watched
  mov eax, [r13 + node_t.q_rd]                    ; (node_bus_read counts q_rd first, then
  sub eax, esi                                    ; files the line at the new count & 3)
  inc eax
  and eax, 3
  mov edx, [r13 + node_t.rd_ring + rax*4]
  test edx, 1
  jnz .watch_next                                 ; a fetch
  mov rcx, r13
  push rax
  push rdx
  sub rsp, 32
  call l2_holds
  add rsp, 32
  pop rdx
  pop rcx
  test eax, eax
  jz .fail_why4
  mov [r13 + node_t.iw + rcx*4], edx
.watch_next:
  dec esi
  jmp .watch
.watched:
  lea rax, [st_pok]
  inc dword [rax + r12*4]
  lea rax, [idle]
  mov byte [rax + r12], 1
  mov dword [r13 + node_t.snooped], 0
  mov eax, [rbx + r3k_t.int_pins]
  lea rcx, [pins]
  mov [rcx + r12*4], eax
  lea rax, [backoff]
  mov dword [rax + r12*4], 0
  jmp .reset
.fail_why4:                                       ; a watched line not in the L2
  mov eax, 4
.fail_why:                                        ; count the cause (eax, st_why's index)
  cmp eax, 1                                      ; a step took an exception (0) or wrote (1): the
  ja .why                                         ; CPU is busy, as a quantum that did would be
  mov dword [g_idle_active], 1                    ; (.active: dev_wait doesn't nap; until 2026-12-13
.why:                                             ; only the quantum's own counted)
  imul eax, eax, PS_CPUS * 4
  lea rcx, [st_why]
  add rcx, rax
  inc dword [rcx + r12*4]
.fail:                                            ; not a loop (yet): wait longer next time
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
  jmp .reset
.active:
  mov dword [g_idle_active], 1
.reset:
  mov rax, [rbx + r3k_t.stat_exc]
  mov [r14 + r12*8], rax
  mov dword [r13 + node_t.q_wr], 0
  mov dword [rbx + r3k_t.wg_changed], 0
  mov dword [r13 + node_t.q_rd], 0
  add rsp, 48
  pop r15
  pop r14
  pop r13
  pop r12
  pop rdi
  pop rsi
  pop rbx
  ret

; void idle_report(): -P.  Logs "idle: cpuN skip=Q wake=S/I probe=O/F ..." since the last report
; (quanta skipped; wake-ups by snoop / interrupt; probes that found a loop / didn't), then
; clears the counts.
idle_report:
  push rbx
  push rsi
  sub rsp, 40
  LOG "idle:"
  xor ebx, ebx
.cpu:
  LOG "  cpu", DEC ebx
  lea rsi, [st_skip]
  lea rcx, [s_skip]
  call .field
  lea rsi, [st_wsnoop]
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
  lea rsi, [st_why]                               ; why probes failed
  lea rcx, [s_why]
  call .field
  lea rsi, [st_why + PS_CPUS*4]
  lea rcx, [s_slash]
  call .field
  lea rsi, [st_why + 2*PS_CPUS*4]
  lea rcx, [s_slash]
  call .field
  lea rsi, [st_why + 3*PS_CPUS*4]
  lea rcx, [s_slash]
  call .field
  lea rsi, [st_why + 4*PS_CPUS*4]
  lea rcx, [s_slash]
  call .field
  lea rax, [g_node]
  mov rax, [rax + rbx*8]
  LOG " last snoop pa ", HEX32 dword [rax + node_t.snoop_pa]
  inc ebx
  cmp ebx, [g_ncpus]
  jb .cpu
  call log_nl
  add rsp, 40
  pop rsi
  pop rbx
  ret
.field:                                           ; rcx = label, rsi = counts: log, clear
  sub rsp, 40
  call log_str
  mov ecx, [rsi + rbx*4]
  mov dword [rsi + rbx*4], 0
  call log_dec
  add rsp, 40
  ret
