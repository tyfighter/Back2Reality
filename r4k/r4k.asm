;
; r4k.asm - the R4000 core's run loop and handlers (r4k.inc is the specification)
;
; ════════════════════════════════════════════════════════════════════════════════════════════════
;  An architectural interpreter over decoded pages (r4kdec.asm), one cycle per instruction
;  (r4k.inc section 3).  The slow paths live in r4kmmu.asm (translation, TLB, CP0, CACHE) and
;  r4kfpu.asm (the FPU's operations).
;
;  Registers in the loop (Win64 non-volatile, so the bus callbacks keep them):
;      rbp   r4k_t *
;      r15   now
;      r14   the check limit: min(end, timer_at), or 0 to check before the next instruction (a
;            device access, MTC0, CTC1 or ERET may have changed the interrupt request or asked
;            the run to stop)
;      r13   pc of the instruction r12 points at (64 bits)
;      r12   its decoded record (in the fetch window's page, or the scratch record)
;      rbx   the delay state of the instruction at r13 (R4K_DS_*); a taken branch's target is in
;            r4k_t.ds_target
;      rdi   the dispatch table
;      rsp   16-byte aligned with 32 bytes of shadow space: handlers call helpers and the bus
;            callbacks directly
;  A handler is entered with rax = its record and may use rax, rcx, rdx, rsi, r8-r11.  It ends
;  with NEXT (the next instruction), by jumping to k_taken / k_untaken / k_likely_skip (a branch),
;  k_exc (an exception, eax = the request, r8 = the bad address) or k_fetch (a new pc in r13).
; ════════════════════════════════════════════════════════════════════════════════════════════════
;

%include "r4k.inc"
%include "hostcpu.inc"
%include "short.inc"                              ; (sys/: shorter instructions)

default rel
bits 64

global r4k_core, r4k_reset, r4k_run, r4k_stop, r4k_set_pins, r4k_poke_cop0, r4k_count_src
global k_core                                     ; (the CPU, for routines without rbp)
global k_exc, k_fetch, k_table                   ; (for a JIT, and profilers)
global kj_fetch, kj_exit, kj_interp, kj_late, kj_after, kj_bus_write, kj_bus_write2, kj_post, kj_dmiss, k_mark_stale ; (r4kjit.asm's helpers)
global k_cache_err                                ; (r4kcache.asm's Cache Errors)
; (2026-11-15) public only for profilers: tools/r4kprof.py and uProf name a sample by the
; nearest public symbol at or below it, so a routine that isn't one is counted as the one before
global k_exit, k_int, k_check, k_dispatch, k_check_blk, k_after_slot, k_next_check, h_ctc1
global k_next_lookup, k_fetch_in, k_cold, k_fetch_slow, h_pageend, h_stale, k_exc_nd
global k_exc_fetch, k_exc_set, k_exc_regs, k_pop_cpu0, k_pop_cpu1, k_pop_cpu, k_pop_ri, h_ri
global h_syscall, h_break, k_ov, k_trap, k_adel, k_ades, k_dslow, k_ld_dev, k_drain
global k_st_lanes, k_st_dev, k_x64f, k_x64, k_x4, k_cuz, k_cu0, k_cu1, k_rr, k_ri16, k_rt, k_rv
global h_add, h_sub, h_addi, h_dadd, h_dsub, h_daddi, h_addu, h_daddu, h_dsubu, h_and, h_xor
global h_nor, h_slt, h_slti, h_sltiu, h_lui, h_sltu, h_subu, h_ori, h_xori, h_daddiu, h_mfhi
global h_mflo, h_srl, h_sra, h_sllv, h_srlv, h_srav, h_dsll, h_dsrl, h_dsra, h_sll, h_dsllv
global h_dsrlv, h_dsrav, h_sync, h_tge, h_tgeu, h_tlt, h_tltu, h_teq, h_tne, h_tgei, h_or
global h_tgeiu, h_tlti, h_tltiu, h_teqi, h_tnei, h_multu, h_mult, h_dmult, h_dmultu, h_mthi
global h_mtlo, h_addiu, h_div, h_divu, h_ddiv, h_ddivu, k_div, k_divu, h_andi, k_link, h_bltzal
global h_bgezal, h_bltzall, h_bgezall, h_blez, h_bgtz, h_bltz, h_bgez, h_beq, h_bne, k_btake
global k_taken, k_untaken, k_likely_skip, h_jal, h_j, h_jr, h_jalr, h_beql, h_bnel, h_blezl
global h_bgtzl, h_bltzl, h_bgezl, k_bc1, h_bc1f, h_bc1t, h_bc1fl, h_bc1tl, h_bc0, k_xea, k_fea
global k_ea, k_dx, k_dxa, k_ldw, k_ldd, h_lw, h_lb, h_lh, h_ll, k_ll, h_lwl, h_lwr, h_ld, h_lld
global h_ldl, h_ldr, h_lbu, h_lhu, h_lwu, h_sw, h_sc, k_sc, h_swl, h_swr, k_inram, h_sb, h_sh
global h_sd, h_scd, h_sdl, h_sdr, k_sd_word, k_stale, h_cache, h_mfc0, h_dmfc0, h_dmtc0, h_mtc0
global h_tlbr, h_tlbwi, h_tlbwr, h_tlbp, h_eret, h_c0nop, h_copz, k_fs32, k_f32, k_fs64, k_f64
global h_mfc1, h_dmfc1, h_cfc1, k_put, k_next, h_lwxc1, h_lwc1, h_mtc1, h_ldxc1, h_ldc1, h_dmtc1
global h_swxc1, h_swc1, h_sdxc1, h_sdc1, h_fpux, h_fpu, h_movz, h_movn, h_movf, h_movt, h_prefx
global h_pref, h_fetch_exc, k_trace_insn, k_rom_insn

extern r4k_decode, k_dec_core, k_page, k_page_drop
extern k_xlate, k_xlate_entry, k_tlb_op, k_cp0_read, k_cp0_write, k_cache, k_status_changed, k_intreq
extern k_tlb_vm_all, k_kept_empty, k_dtlb_flush, k_timer_set, k_timer_set_reset, k_timer_fire, k_cause_ip
extern k_timer_src
extern k_fpu, k_fpux, k_fcr31_out, k_fcr31_in, k_ctc1
extern k_cache_ld, k_cache_st, k_cache_op, k_cm_word
extern k_isc_ld, k_isc_st                         ; (r3kcache.asm)
extern kj_compile, kj_kill_page
extern ko_compile, ko_hot, ko_all

%define C(x) rbp + r4k_t. %+ x

%define C0(n) rbp + r4k_t.cp0 + 8*(n)
%define STATUS C0(R4K_C0_STATUS)
%define CAUSE  C0(R4K_C0_CAUSE)
%define REG(r) rbp + r4k_t.regs + 8*(r)
%define K(x)   rbp + r4k_t.k + kc_t. %+ x

R4K_EXCF_CE_SHIFT equ 12          ; CpU's coprocessor number, in a request

section .text
k_text:

; ── dispatch ────────────────────────────────────────────────────────────────────────────────────

; DISPATCH: run the record at r12 (after the check, if one is due).
;   The commonest handlers have one each, and with it an indirect jump of their own for the host to
; foresee: an instruction costs the loop some seven host cycles, and where many shared a call and
; the last jump it took 15 to 20% longer (MEASURED 2026-12-29; "What the operations share", below,
; and docs/tuning.md "The interpreter's handlers").
%macro DISPATCH 0
  cmp r15, r14
  jae k_check
  mov rax, [r12]
  movzx ecx, al
  inc r15
  jmp [rdi + rcx*8]
%endmacro

; NEXT: the next instruction in sequence; after a delay slot, k_after_slot goes to the branch's
; target instead (or on in sequence, if it wasn't taken).
%macro NEXT 0
  add r12, 8
  add r13, 4
  test ebx, ebx
  jnz k_after_slot
  DISPATCH
%endmacro

; SLOT: a branch steps into its delay slot (rbx already says where it goes after it).
%macro SLOT 0
  add r12, 8
  add r13, 4
  DISPATCH
%endmacro

; Record fields (r4k.inc section 10)
%define F_RS  byte [r12 + 1]
%define F_RT  byte [r12 + 2]
%define F_DST byte [r12 + 3]
%define F_IMM dword [r12 + 4]
%define F_XR  byte [r12 + 4]                       ; the FPR of an indexed load or store

; X64: a 64-bit operation (RI in 32-bit user or supervisor mode)
%macro X64 0
  cmp byte [C(x64ok)], 0
  je h_ri
%endmacro
; EA: GPR[rs] + sx(imm): a load or store's virtual address, in r8 (BadVAddr if it faults)
%macro EA 0
  movzx ecx, F_RS
  movsxd r8, F_IMM
  add r8, [rbp + r4k_t.regs + rcx*8]
%endmacro
; ALIGNED n, exc: an address error unless r8 is n-aligned
%macro ALIGNED 2
  test r8b, %1 - 1
  jnz %2
%endmacro

; DX kind, slow: r8 = va -> rcx = pa; kind = 0 load, 1 store (or the register that says which).
; kseg0/kseg1 in kernel mode and the pages in the data translation cache inline; for the rest it
; jumps to slow, which has k_dslow do it (that takes the exception itself).  A store sets
; r4k_t.wrote first, whatever comes of it (every store handler starts here).  Clobbers rcx, rdx.
%macro DX 2
%ifidn %1, 1
  mov byte [C(wrote)], 1                          ; (2026-12-12) a store: r4k_t.wrote (r4k.inc 11)
%endif
  mov rcx, r8
  sar rcx, 29
  add rcx, 4                                      ; kseg0 → 0, kseg1 → 1 (sign-extended)
  cmp rcx, 1
  ja %%map
  cmp byte [C(dx_inline)], 0
  je %2
  mov ecx, r8d
  and ecx, 0x1fffffff
  cmp rcx, [C(kseg_lim)]                          ; (kseg0 and kseg1 differ above: r4k.inc 4)
  jb %%done
  jmp %2
%%map:
  rorx rdx, r8, 12 - R4K_DTLB_SHIFT
  and edx, (R4K_DTLB_N - 1) << R4K_DTLB_SHIFT
  mov rcx, r8
  and rcx, -4096
  or rcx, [C(dprobe)]
  cmp rcx, [C(dtlb) + rdx]
  jne %2
  mov rcx, [C(dtlb) + rdx + 8]
%ifnidn %1, 0
  test cl, %1                                     ; D clear: the slow path (Mod)
  jnz %2
%endif
%ifnidn %1, 1
  and rcx, -2                                     ; (a load doesn't care about D: bit 0 off, or
%endif                                            ; the pa is one byte on)
  xor rcx, r8
%%done:
%endmacro

; STALE: after a store to RAM at pa rcx (word aligned): to .mark (rax = the page's number, for
; k_mark_stale) if its page is decoded.  Clobbers rax, rdx.
%macro STALE 0
  mov rax, rcx
  shr rax, 12
  mov rdx, [C(pg_code)]
  cmp byte [rdx + rax], 0
  jne .mark
%endmacro

; ════════════════════════════════════════════════════════════════════════════════════════════════
;  r4k_run
; ════════════════════════════════════════════════════════════════════════════════════════════════

;
; u64 r4k_run(r4k_t *cpu, u64 cycles)
;
RUN_FRAME    equ 56 + 160
%macro RUN_XMM 2                                  ; xmm6-xmm15, the caller's (2026-12-25: the JIT's
  %assign %%n 6                                   ; regions use them): %2 = 1: saved, 0: back
  %rep 10
    %if %2
  %1 [rsp + 56 + 16*(%%n - 6)], xmm%[%%n]
    %else
  %1 xmm%[%%n], [rsp + 56 + 16*(%%n - 6)]
    %endif
    %assign %%n %%n + 1
  %endrep
%endmacro
r4k_run:
  push rbx
  push rbp
  push rsi
  push rdi
  push r12
  push r13
  push r14
  push r15
  sub rsp, RUN_FRAME                              ; 8 pushes + 56 + ret 8 = 128: aligned, shadow 32,
  mov rbp, rcx                                    ; then the run's start, and the same less the latency and
  mov r15, [C(now)]                               ; the instructions' exceptions so far (instret)
  RUN_XMM vmovups, 1
  lea rax, [r15 + rdx]
  mov [C(end)], rax
  mov [rsp + 32], r15
  mov rax, r15
  sub rax, [C(stat_lat)]
  sub rax, [C(stat_excins)]
  mov [rsp + 40], rax
  mov [C(rs_frame)], rsp                          ; (2026-11-25) the host return stack's levels go
  mov [C(rs_floor)], rsp                          ; below here (r4kjit.asm t_end_call_*), at most
  lea rax, [rsp - 16*R4K_RS_MAX]                  ; R4K_RS_MAX of them; k_exit drops them
  mov [C(rs_min)], rax
  mov byte [C(stopreq)], 0
  cmp qword [C(count_src)], 0                     ; Count on the system's clock: the timer's match
  je .nosrc                                       ; since the last run (r4k.inc section 6), taken
  call k_timer_src                                ; at the check before the first instruction
.nosrc:
  call k_fcr31_out                                ; MXCSR and fcc[] for the run
  mov rdi, [C(table)]                             ; (the fetch window's page's table)
  cmp qword [C(trace_left)], 0                    ; (debugging: the trace table)
  je .notrace
  lea rdi, [k_table_trace]
.notrace:
  mov r13, [C(pc)]
  mov ebx, [C(ds)]
  xor r14d, r14d                                  ; a check before the first instruction
  jmp k_fetch

; the run ends here (from k_check).  MXCSR is then as Windows starts a thread with it, which is how
; every thread that runs CPUs has it: whatever else changes it puts it back.  (2026-12-28: to read
; and write it only after runs that used it gained nothing, neither here nor at the start: the FP
; operations are waited for somewhere.)
[section .rdata]
k_mxcsr:     dd 0x1f80
__SECT__
k_exit:
  mov rsp, [C(rs_frame)]                          ; (2026-11-25: whatever calls' ends pushed)
  mov [C(pc)], r13
  mov [C(ds)], ebx
  mov [C(now)], r15
  ; instret += the cycles run - the latency - the instructions that raised exceptions
  mov rcx, r15
  sub r15, [rsp + 32]
  sub rcx, [C(stat_lat)]
  sub rcx, [C(stat_excins)]
  sub rcx, [rsp + 40]
  add [C(stat_instret)], rcx
  RUN_XMM vmovups, 0
  call k_fcr31_in                                 ; (the JIT's Inexact.  Last: it waits for the FP
                                                  ; operations, and
  ldmxcsr [k_mxcsr]                               ; what comes behind MXCSR's writing waits for that)
  mov rax, r15
  add rsp, RUN_FRAME
  pop r15
  pop r14
  pop r13
  pop r12
  pop rdi
  pop rsi
  pop rbp
  pop rbx
  ret

; CHECK_DUE: the timer, then an interrupt (k_exc_nd), a stop or the run's end (k_exit); else r14 =
; the next limit and on.
;   In line, and no routine: two of its ways out don't come back.  A routine that is left by a jump
; leaves the host's stack of return addresses one off, and every return behind it is foreseen wrong:
; 1 to 3% of a boot PROM's time (MEASURED 2026-12-29; docs/tuning.md "Returns that don't match").
%macro CHECK_DUE 0
  cmp r15, [C(timer_at)]
  jb %%t
  call k_timer_fire
%%t:
  cmp byte [C(int_req)], 0
  jne k_int
  cmp byte [C(stopreq)], 0
  jne k_exit
  mov r14, [C(end)]
  cmp r15, r14
  jae k_exit
  cmp r14, [C(timer_at)]
  cmovae r14, [C(timer_at)]
%endmacro
k_int:
  xor eax, eax                                    ; (R4K_EXC_INT)
  jmp k_exc_nd
%if R4K_EXC_INT
  %error "k_int"
%endif
;
; k_check - before the instruction at r13 (r12 its record): the timer, an interrupt, the end.
;
k_check:
  CHECK_DUE
k_dispatch:
  DISPATCH
;
; k_check_blk (2026-11-16) - the same check where a pc can't start a block (kj_interp, kj_late),
; then back through the page's table (k_fetch).  Until then the loop ran on from the block's first
; instruction itself (DISPATCH) to the next taken branch: after every ERET (r14 = 0), every refill
; the loop took and every timer check, the code that followed was interpreted - in 145.fpppp's long
; straight-line blocks a third of its time.
;
k_check_blk:
  CHECK_DUE
  jmp k_fetch

;
; k_after_slot - the instruction just done was in a delay slot: on at the branch's target or, untaken,
; behind the slot.  There a block may start if the slot was its page's first word (2026-12-22): a block
; leaves a branch in a page's last word to the loop, which then ran on to the next taken branch.  In
; 146.wave5's MIPS IV build such a branch is inside a loop of 100 instructions, and half the benchmark's
; time was the loop's.  (Behind every untaken branch it would be 24% more blocks for 147.vortex, many of
; them the same code again, and 3.5% more time.)
;
k_after_slot:
  cmp ebx, R4K_DS_TAKEN
  mov ebx, 0
  jne .untaken
  mov r13, [C(ds_target)]
  jmp k_fetch
.untaken:
  lea eax, [r13 - 4]
  test eax, 0xfff
  jz k_fetch
  DISPATCH

;
; k_next_check - as NEXT, but the next instruction is looked up again (k_fetch: what changes its
; page or the mode has shut the window) and there is a check first: after something that may change
; the mode, the translations or the interrupt request (MTC0, the TLB writes).  k_next_lookup: ...
; without the check.
;   CTC1 stands here because MIPS I programs change the rounding mode twice for every conversion to
; an integer, each time out of a block and back into one: no calls for what the others call for, and
; a check only when the R3010's pin has changed (k_fp_pin: r14 = 0), or the next block's entry would
; fail its own first (2026-12-29: 1% to 13% of the time of SPEC's floating point there).
;   The handler of an instruction that ends a block goes on here, never by NEXT or k_next: those
; interpret what follows until the next taken branch.  A CTC1 that ended so, though shorter itself,
; made the same programs 22% slower (ammp 1.40, apsi 1.23, vpr 1.19): docs/tuning.md "Out of a block
; and back".
;
k_next_check:
  xor r14d, r14d
  jmp k_next_lookup
h_ctc1:
  test dword [STATUS], R4K_SR_CU1
  jz .cpu1
  mov ecx, F_IMM
  cmp ecx, 31
  jne k_next_lookup
  movzx edx, F_RT
  mov edx, [rbp + r4k_t.regs + rdx*8]
  call k_ctc1                                     ; eax = 0 (and ZF), or FPE (an enabled Cause bit)
  jnz k_exc
k_next_lookup:
  add r13, 4
  test ebx, ebx
  jz k_fetch
  cmp ebx, R4K_DS_TAKEN
  mov ebx, 0
  jne k_fetch
  mov r13, [C(ds_target)]
  jmp k_fetch
h_ctc1.cpu1:
  call k_cu1                                      ; (which raises it)

; ════════════════════════════════════════════════════════════════════════════════════════════════
;  Fetching
; ════════════════════════════════════════════════════════════════════════════════════════════════

;
; k_fetch - go on at r13 (rbx its delay state): the fetch window, else k_fetch_slow.
; kj_fetch - the same from a block, whose rdi has the guest's registers (r4kjit.asm's header).
;   Every way out of a block and back comes by here, and where in a cache line that begins is worth
; up to 7% of a loop that waits for a device (2026-12-29, the Onyxes' boot PROMs, Zen 5): it is best
; from 12 bytes before a line's beginning to 8 behind it.  Without the align any change of the code
; in front decides it: a new h_ctc1 had moved it by 42 bytes, and the two PROMs took 1.4 and 2.4%
; longer (docs/tuning.md "The place in a cache line").
;
  align 64, int3
kj_fetch:
  lea rdi, [k_table]
k_fetch:
  mov rax, r13
  and rax, -4096
  cmp rax, [C(win_va)]
  jne k_fetch_slow
  mov eax, r13d
  and eax, 0xffc
  mov r12, [C(win_rec)]
  lea r12, [r12 + rax*2]
  test r13b, 3
  jnz k_fetch_slow                                ; (a misaligned pc: AdEL below)
;
; k_fetch_in - r12 = the record of the pc in r13, in the window's page.  The page JIT (r4kjit.asm,
; r4k.inc 14) is entered here, and only here: after a taken branch, an exception, ERET, a page's
; end, a block's end.  The page's block table entry for the pc is a count below R4K_JCMAX (k_cold
; counts it, and translates at jhot), or the code to jump to: a block, or kj_interp for a pc that
; can't start one.  It is jumped to only outside a delay slot (blocks start with rbx = 0); a block
; checks that it fits before r14 itself.
;
k_fetch_in:
  movzx eax, byte [C(step)]                       ; (single steps: r4k_t.step)
  or eax, ebx
  jnz .rec
  lea rax, [k_table]                              ; (the trace table, a ROM window's: the
  cmp rdi, rax                                    ; interpreter only)
  jne .rec
  mov rdx, [r12 + R4K_REC_BLK]
  cmp rdx, R4K_JCMAX
  jb k_cold
  lea rdi, [C(regs) + KJ_RB]                      ; (r4kjit.asm's header: r13 = the page; rax, for
  lea r11, [C(dtlb)]                              ; kj_interp, the word's offset in it)
  mov eax, r13d
  and eax, 0xffc
  and r13, -4096
  jmp rdx
.rec:
  DISPATCH

; k_cold: the entry is a count (0 with the JIT off).  On a decoded RAM page (the plain table: not
; the ROM window, not the trace), outside cache mode, it counts; at jhot the pc is
; translated (kj_compile writes the table entry) and fetched again.  If the JIT's memory was full,
; kj_compile dropped every page (the window is gone too).  (2026-12-17) Under threads the count
; goes in by a compare and exchange: a plain store could put a count over a block another CPU had
; just made, and a block out of its table escapes kj_kill_page while chained ends still reach it
; (2026-12-18: with one thread a plain store, as before).  Under threads a count at jhot stays
; there while another CPU holds the context's lock (the loop runs the pc, and a later fetch makes
; the block).
;   Its .rec is a DISPATCH of its own: with the JIT off every fetch comes here, and to share
; k_fetch_in's was 9% slower (MEASURED 2026-12-29, the R4400 Onyx).
k_cold:
  mov ecx, [C(jhot)]
  test ecx, ecx
  jz .rec
  cmp dword [C(cmode)], 0
  jne .rec
  cmp edx, ecx
  jae .hot                                        ; (threads: the lock was busy)
  lea r8, [rdx + 1]
  cmp byte [C(mt)], 0
  jne .count_mt
  mov [r12 + R4K_REC_BLK], r8
  jmp .counted
.count_mt:
  mov rax, rdx
  lock cmpxchg [r12 + R4K_REC_BLK], r8
  jne k_fetch_in                                  ; (another CPU wrote it: as it is now)
.counted:
  cmp r8d, ecx
  jae .hot
.rec:
  DISPATCH
.hot:
  cmp byte [C(mt)], 0
  je .make
  mov rax, [C(ctx)]
  cmp dword [rax + r4k_ctx_t.lock], 0
  jne k_fetch_in.rec
.make:
  call kj_compile                                 ; (keeps rbx, rbp, rdi, r12-r15)
  jc k_fetch
  cmp dword [ko_all], 0                           ; (tests: a region for every block)
  je k_fetch_in
  call ko_compile
  jmp k_fetch_in

;
; kj_interp: the table entry of a pc whose first instruction can't be translated: r12 = its record in
; the window's page, r13 = the page, rax = the word's offset in it (k_fetch_in, r4kjit.asm GO).
; kj_late: a block's check at its entry failed (t_late; r13 = the pc, r12 its record): the check is
; due, and then the pc is looked up again; or the block doesn't fit before it (exact ends), and its
; first instruction runs as kj_exit's does.  The window may be another page's (a direct call, a link).
; kj_exit: a block leaves the instruction at r13 (record r12) to the loop, with r15, r13 and rbx
; exact (the instruction not yet counted).  It is run from the scratch record with PAGEEND after it,
; so that the pc after it is looked up again (k_fetch: it may start a block) instead of being run
; here until the next taken branch.  A stale record is looked up again itself: h_stale finds its word
; from the window, which a direct call leaves on the caller's page (2026-12-19: until then it was run
; in place, and after such a call the wrong page's word could be decoded into it).  A branch in the
; scratch record steps into PAGEEND for its delay slot: k_fetch (rbx != 0) runs the slot from its page.
;
kj_interp:
  or r13, rax
  lea rdi, [k_table]
  inc qword [C(stat_kjint)]
  cmp r15, r14                                    ; the check is due: then the table again
  jae k_check_blk                                 ; (k_check_blk); else the instruction
  DISPATCH
kj_late:
  lea rdi, [k_table]
  inc qword [C(stat_kjint)]
  mov rax, [r12]
  cmp r15, r14
  jb kj_exit.run
  mov ecx, r13d                                   ; (2026-12-25) it is due: the pc counts as a place where
  and ecx, 0xffc                                  ; the time goes (R4K_PG_HOT), and at ko_hot gets a region
  lea rdx, [rcx*2]                                ; (r4kopt.asm)
  neg rdx
  add rdx, r12                                    ; (record 0)
  shr ecx, 2
  add rdx, rcx
  mov al, [rdx - R4K_PG_REC + R4K_PG_HOT]
  inc al
  jz .hot                                         ; (0xff: it has one, or can't)
  mov [rdx - R4K_PG_REC + R4K_PG_HOT], al
  cmp al, [ko_hot]
  jne .hot
  call ko_compile
.hot:
  jmp k_check_blk
kj_exit:
  lea rdi, [k_table]
  mov rax, [r12]
  movzx ecx, al                                   ; (the exits by operation: the CPU's exitop -
  mov rdx, [C(exitop)]                            ; r4k_ctx_t.jit_exitop unless the system gave
  inc qword [rdx + rcx*8]                         ; it its own, 2026-12-17)
.run:
  cmp al, R4K_OP_STALE
  je k_fetch
  mov [C(scratch)], rax
  mov qword [C(scratch) + 8], R4K_OP_PAGEEND
  lea r12, [C(scratch)]
  DISPATCH

;
; kj_after: a block's device store (r4kjit.asm's device stubs) went to the bus, and kj_bus_write
; found an interrupt requested or a stop.  r13 = its pc, r15 counts it, rbx its delay state: the loop
; goes on as after the interpreter's own device store (k_st_dev), at the next instruction (or the
; branch's target) with r14 = 0, so that the check runs first.  That instruction is looked up: the
; window may be another page's (kj_exit).
;
kj_after:
  lea rdi, [k_table]
  jmp k_next_check

;
; ST_CYCLE: a store outside RAM is made at cycle rax -> rax = the cycle at which it completes: the
; R3000's write buffer (r3kcore.inc 3); on the two others the same.  Clobbers r10.  (In line in both
; places: a `brk` in IRIX makes 22 such stores: UNLESS_OK, below.)
%macro ST_CYCLE 0
  UNLESS_R3K %%done
  mov r10, [C(wbuf_last)]
  cmp r10, rax
  cmova rax, r10
  mov r10d, [C(wr_lat)]
  add rax, r10
  mov [C(wbuf_last)], rax
%%done:
%endmacro
;
; kj_bus_write - a block's device store: rax = now (r15 + the block's instructions so far, the
; store included), rcx = pa (word aligned), edx = the data in its host lanes, r9d = the byte
; enables, r8 = the store's pc.  bus_write as k_st_dev calls it, then k_st_dev's check: CF = 1
; when an interrupt is requested or the run was asked to stop (the block stops after the store),
; CF = 0 to go on.  (A block fits before the check limit, so neither the timer nor the run's end
; can fall inside it.)
;   clobbers rax, rcx, rdx, r8-r10
;
kj_bus_write:
  sub rsp, 56
  vmovdqu [rsp + 40], xmm0                        ; (xmm0 for the block: r4kjit.asm kj_x0; the bus
  mov [C(now)], rax                               ; is Win64, xmm0-5 its own)
  mov [C(pc)], r8
  ST_CYCLE
  mov [rsp + 32], rax                             ; cycle
  mov r8d, edx
  mov rdx, rcx
  btr rdx, R4K_PA_BUS_BIT
  mov rcx, [C(bus_ctx)]
  call [C(bus_write)]
  vmovdqu xmm0, [rsp + 40]
  add rsp, 56
.check:
  lea r11, [C(dtlb)]                              ; (a block's: r4kjit.asm's header)
  cmp byte [C(int_req)], 0
  jne .stop
  cmp byte [C(stopreq)], 0
  jne .stop
  clc
  ret
.stop:
  stc
  ret
;
; kj_bus_write2 - a block's store of a doubleword to a device (SD, SDC1; 2026-12-19): as kj_bus_write,
; with rdx = the doubleword and no byte enables.  The bus gets it as from h_sd: the high word at pa,
; then the low word at pa + 4, both at the store's cycle; then one check.
;   clobbers rax, rcx, rdx, r8-r10
;
kj_bus_write2:
  sub rsp, 88
  vmovdqu [rsp + 40], xmm0
  btr rcx, R4K_PA_BUS_BIT
  mov [C(now)], rax
  mov [C(pc)], r8
  mov [rsp + 32], rax                             ; cycle
  mov [rsp + 56], rax                             ; (the callee's own, its argument)
  mov [rsp + 64], rcx
  mov [rsp + 72], rdx
  mov r8, rdx
  shr r8, 32
  mov rdx, rcx
  mov r9d, 15
  mov rcx, [C(bus_ctx)]
  call [C(bus_write)]
  mov rax, [rsp + 56]
  mov [rsp + 32], rax
  mov rdx, [rsp + 64]
  add rdx, 4
  mov r8d, [rsp + 72]
  mov r9d, 15
  mov rcx, [C(bus_ctx)]
  call [C(bus_write)]
  vmovdqu xmm0, [rsp + 40]
  add rsp, 88
  jmp kj_bus_write.check
;
; kj_post - a block's posted stores (2026-12-19, r4k.inc 12) go to the system: the last one says so, or
; the buffer is full.
;   clobbers rax, rcx, rdx, r8-r10
;
kj_post:
  sub rsp, 56
  vmovdqu [rsp + 40], xmm0
  mov rcx, [C(bus_ctx)]
  call [C(post_fn)]
  vmovdqu xmm0, [rsp + 40]
  add rsp, 56
  lea r11, [C(dtlb)]                              ; (a block's: r4kjit.asm's header)
  ret

; CODE_THERE lost [, late]: on if a fetch at r8 would translate, else to lost.  The page's slot in the data
; translation cache is the quick answer: it is gone when a TLB write has replaced the entry it came from
; (k_dtlb_drop), or marked kept.  Else k_xlate decides (and fills the slot); kseg0 / kseg1 always
; translate in kernel mode.  With late, a late slot will do (r4kmmu.asm "Late slots": kept, and with its
; decoded page).  Clobbers rax, rcx, rdx, r8-r11 (and k_xlate's vectors).
%macro CODE_THERE 1-2
  mov rax, r8
  sar rax, 29
  add rax, 4
  cmp rax, 1
  ja %%map
  cmp byte [C(dx_inline)], 0                      ; (kernel mode, not cache mode)
  jne %%there
  jmp %%xlate
%%map:
  mov rdx, r8
  shr rdx, 12
  and edx, R4K_DTLB_N - 1
  test byte [C(dtlb_own) + rdx], 0x80             ; (2026-11-25) a kept slot: the entry is gone
%if %0 == 2                                       ; from the TLB (r4kmmu.asm k_dtlb_drop)
  jz %%slot
  cmp qword [C(dtlb_rec) + rdx*8], 0
  je %%xlate
%%slot:
%else
  jnz %%xlate
%endif
  shl edx, R4K_DTLB_SHIFT
  mov rcx, r8
  and rcx, -4096
  or rcx, [C(dprobe)]
  cmp rcx, [C(dtlb) + rdx]
  je %%there
%%xlate:
  mov edx, 2                                      ; (a fetch)
  call k_xlate
  test eax, eax
  jz %%there
  test eax, R4K_EXCF_REFILL                       ; (k_fetch_slow's fetch counts this miss again)
  jz %1
  dec qword [C(stat_tlbmiss)]
  jmp %1
%%there:
%endmacro

;
; kj_dmiss - a block's load or store missed the data translation cache (r4kjit.asm's miss stubs,
; 2026-11-15).  Until then every such miss left the block: on the SPEC load 165 million of them,
; nearly all TLB refills, each then interpreted from the faulting instruction until a block began
; again.  Now:
;   - the TLB holds the page (k_xlate fills the cache): the block runs the instruction again;
;   - a refill the system does natively (r4k_t.refill_fn, which IRIX's handler is): the exception
;     taken at the instruction as k_exc takes it (k_exc_set), the hook (the handler and its ERET),
;     then the cache filled as above, and the block goes on at the instruction with r15 moved on
;     by what that took: the instruction's own cycle, the handler's, and the branch's again when
;     the instruction was a delay slot (ERET goes back to the branch, which does what it did: a
;     branch reads no register the handler writes but k0 / k1).  If the handler's TLBWR took the
;     code's own page out of the TLB (a fetch takes a refill of its own then), or the rest of the
;     block no longer fits before r14, the loop goes on at EPC instead with a check first, as
;     k_exc_nd does after the hook;
;   - anything else (TLB invalid, Mod, an address error, -E's hook, EXL or BEV set, no hook, a
;     second refill): the interpreter runs the instruction (CF = 1: the block's exit stub, kj_exit)
;     and raises it.  A refill the hook declines (a page-table load that would itself miss) has
;     its state set already: the vector runs, as from k_exc_nd.
; Nothing in the block has changed when it calls here: the instruction runs again from its start.
; Two more come here since 2026-12-19, both the interpreter's: a misaligned address, whose own bits make
; the block's probe miss (r4kjit.asm PROBE), and a load from a device's page, which has no key (r4k.inc
; 11).
; in:  r8 = va, edx = 0 load / 1 store | the bits that misalign its address << 8, r9d = the
;      instruction's byte offset in its page, r10d = the instructions before it, eax = the block's
;      instruction count; r13 = the page, r15 the block's start cycle, rbx = the instruction's delay
;      state
; out: CF = 0 run it again (r15 maybe moved on), CF = 1 the interpreter runs it
;   keeps rbx, rbp, rdi, r11, r12-r15 (r15 as above); clobbers rax, rcx, rdx, rsi, r8-r10
;
KD_VA        equ 0                                ; (kj_dmiss's frame)
KD_ACC       equ 8                                ; the access
KD_N         equ 12                               ; the block's count
KD_BEF       equ 16                               ; the instructions before it
KD_OFF       equ 20                               ; its byte offset
KD_VEC       equ 24                               ; the vector's offset
KD_DONE      equ 28                               ; 1: refilled once
KD_RDI       equ 32
KD_R13       equ 40                               ; the block's page
KD_ENT       equ 48                               ; the TLB entry the refill wrote (-1: unknown)
KD_WIN       equ 56                               ; the fetch window before the exception
KD_MODE      equ 64                               ; ... the mode bytes (kernel, xmode, mode, x64ok)
KD_REQ       equ 68                               ; the request (the light way's fallback)
KD_LITE      equ 72                               ; 1: the light way did it (the mode never changed)
KD_X0        equ 80                               ; xmm0, put back for the block (2026-11-16: an FP
                                                  ; result there may be the next operation's operand,
                                                  ; r4kjit.asm kj_x0; k_tlb_vsearch uses it)
KD_SIZE      equ 104                              ; (entered at rsp = 8 mod 16: calls from here at 0)
kj_dmiss:
  movzx ecx, dh                                   ; (misaligned)
  test ecx, r8d
  jnz .no
  movzx edx, dl
  rorx rcx, r8, 12 - R4K_DTLB_SHIFT               ; (a device's page)
  and ecx, (R4K_DTLB_N - 1) << R4K_DTLB_SHIFT
  mov rsi, r8
  and rsi, -4096
  or rsi, [C(dprobe)]
  or rsi, 1
  cmp rsi, [C(dtlb) + rcx + 16]
  je .no
  sub rsp, KD_SIZE
  vmovdqu [rsp + KD_X0], xmm0
  mov [rsp + KD_VA], r8
  mov [rsp + KD_ACC], edx
  mov [rsp + KD_N], eax
  mov [rsp + KD_BEF], r10d
  mov [rsp + KD_OFF], r9d
  mov dword [rsp + KD_DONE], 0
  mov dword [rsp + KD_LITE], 0
  mov [rsp + KD_RDI], rdi                         ; (the hook clobbers it)
.xlate:
  mov r8, [rsp + KD_VA]
  mov edx, [rsp + KD_ACC]
  call k_xlate                                    ; (eax = 0: rcx = pa, the cache filled if it
.xlated:                                          ; could)
  test eax, eax
  jnz .miss
  ; will the block's own probe hit now?  (k_xlate caches only what it may - not two matching
  ; entries, nor while ERL is set - and keys a 32-bit address sign-extended, which the block's
  ; r8 may not be: the interpreter then, or this would come back for ever)
  mov r8, [rsp + KD_VA]
  mov rdx, r8
  shr rdx, 12
  and edx, R4K_DTLB_N - 1
  shl edx, R4K_DTLB_SHIFT
  mov rcx, r8
  and rcx, -4096
  or rcx, [C(dprobe)]
  cmp rcx, [C(dtlb) + rdx]
  jne .interp
  mov rdi, [rsp + KD_RDI]
  lea r11, [C(dtlb)]
  vmovdqu xmm0, [rsp + KD_X0]
  add rsp, KD_SIZE
  clc
  ret
.miss:
  test eax, R4K_EXCF_REFILL
  jz .interp
  cmp dword [rsp + KD_DONE], 0
  jne .interp
  mov rcx, [C(refill_fn)]                         ; (the R3000 has the light hook alone)
  or rcx, [C(refill_lite)]
  jz .interp
  cmp qword [C(exc_hook)], 0                      ; (-E logs exceptions: the interpreter's way)
  jne .interp
  mov ecx, [K(heavy)]                             ; (EXL: the general vector; BEV: the PROM's)
  test [STATUS], ecx
  jnz .interp
  ; the exception at the instruction, as k_exc takes it: its pc, the cycle after it
  mov rcx, [C(win_va)]                            ; (the window, to keep it: below)
  mov [rsp + KD_WIN], rcx
  mov ecx, [C(kernel)]
  mov [rsp + KD_MODE], ecx
  mov [rsp + KD_R13], r13
  mov ecx, [rsp + KD_OFF]
  add r13, rcx
  mov ecx, [rsp + KD_BEF]
  lea r15, [r15 + rcx + 1]
  inc qword [C(stat_excins)]
  inc qword [C(stat_exc)]
  mov r8, [rsp + KD_VA]
  ; the light way first (r4k_t.refill_lite, 2026-11-16): the exception's registers without EXL, so
  ; the mode, dprobe and the window never change - two k_status_changed calls, the window put back
  ; and a k_xlate in kernel mode for the handler's page-table load saved on every refill (about a
  ; tenth of the SPEC load's time went to refills).  If the hook can't, it has changed nothing more
  ; and the exception is taken for real below (k_exc_set writes the same registers again).
  cmp qword [C(refill_lite)], 0
  je .heavy
  mov [rsp + KD_REQ], eax
  call k_exc_regs                                 ; (edx = the vector's offset, 0 or 0x080)
  mov [rsp + KD_VEC], edx
  call [C(refill_lite)]
  test eax, eax
  jnz .heavy_again
  mov dword [rsp + KD_LITE], 1
  jmp .refilled
.heavy_again:
  mov r8, [rsp + KD_VA]
  mov eax, [rsp + KD_REQ]
.heavy:
  call k_exc_set                                  ; (eax = the request) edx = the vector's offset,
  mov [rsp + KD_VEC], edx                         ; 0 or 0x080 (EXL was clear)
  mov rax, [C(refill_fn)]
  test rax, rax
  jz .vector
  call rax                                        ; (r15 = the vector's first cycle)
  test eax, eax
  jnz .vector
.refilled:
  mov [rsp + KD_ENT], edx                         ; (the entry it wrote, or -1)
  inc qword [C(stat_refill)]
  ; Does a fetch at EPC still translate?  The R4000's two-entry instruction TLB "is completely
  ; invisible to software" (the manual, p. 31): it never keeps a translation the joint TLB has
  ; lost, so when the handler's TLBWR replaced the entry that mapped the code's own page, the
  ; next fetch after the ERET takes a refill of its own (INFERRED from that sentence; the
  ; interpreter does the same after every TLB write, k_next_check).  Then the loop goes on at EPC,
  ; whose fetch takes it.  Running the rest of the block on instead broke IRIX: SPEC's 146.wave5
  ; died of SIGBUS with kernel values in its registers (2026-11-15; how IRIX sees the difference
  ; is not understood).
  mov r8, r13
  CODE_THERE .late, late
  ; r15 is the cycle after the ERET, r13 = EPC.  The block's start cycle such that the
  ; instruction runs where the ERET's return puts it (after the branch, for a delay slot):
  mov rax, r15
  test ebx, ebx
  jz .nobd
  inc rax
.nobd:
  mov ecx, [rsp + KD_BEF]
  sub rax, rcx
  mov rdx, [C(ctx)]                               ; soft block ends: on regardless (the check
  cmp qword [rdx + r4k_ctx_t.jit_soft], 0         ; comes after the block)
  jne .fits
  mov ecx, [rsp + KD_N]                           ; does the rest still fit?  (as t_enter)
  add rcx, rax
  cmp rcx, r14
  ja .late
.fits:
  mov r15, rax
  mov r13, [rsp + KD_R13]
  mov dword [rsp + KD_DONE], 1
  ; the fetch window as it was, if the refill didn't take its translation: the exception's mode
  ; changes (k_exc_set, the ERET) each emptied it, but the mode is back as it was, and the TLBWR
  ; empties it itself when it replaces the window's own entry (k_dtlb_drop: win_own).  The block's
  ; end would otherwise look its next pc up through k_fetch_slow after every refill.  (The light
  ; way never changed the mode: the window is as the TLBWR left it.)
  cmp dword [rsp + KD_LITE], 0
  jne .nowin
  mov ecx, [C(kernel)]
  cmp ecx, [rsp + KD_MODE]
  jne .nowin
  movzx ecx, byte [C(win_own)]
  cmp ecx, 0xff
  je .nowin
  mov edx, [rsp + KD_ENT]
  inc edx                                         ; (-1, unknown: 0, the unmapped window's own:
  jz .nowin                                       ; not kept)
  cmp ecx, edx
  je .nowin
  mov rcx, [rsp + KD_WIN]
  mov [C(win_va)], rcx
.nowin:
  mov eax, [rsp + KD_ENT]                         ; the new entry into the cache: from the entry
  test eax, eax                                   ; the hook wrote, without a search (the address
  js .xlate                                       ; matches it: it was written for this miss)
  mov r8, [rsp + KD_VA]
  mov edx, [rsp + KD_ACC]
  call k_xlate_entry
  jmp .xlated
.late:                                            ; the loop at EPC, a check first (k_exc_nd's way)
  lea rdi, [k_table]
  add rsp, KD_SIZE + 8                            ; (and the block's call to here)
  xor ebx, ebx
  xor r14d, r14d
  jmp k_fetch_slow
.vector:                                          ; declined after the state was set: the vector,
  mov r13d, [rsp + KD_VEC]                        ; the exception taken for real (r15 as the hook
  mov rax, R4K_VEC_BASE                           ; left it: the vector's first cycle; BEV is
  add r13, rax                                    ; clear)
  lea rdi, [k_table]
  add rsp, KD_SIZE + 8
  xor ebx, ebx
  jmp k_fetch_slow
.interp:
  mov rdi, [rsp + KD_RDI]
  add rsp, KD_SIZE
.no:
  stc
  ret

;
; k_fetch_slow - translate r13, find (decode) its page, set the window; a fetch outside RAM and
; the ROM window reads the word through bus_read into the scratch record.  A fetch exception is
; taken here, before the instruction.
;
k_fetch_slow:
  cmp byte [C(xmode)], 0                          ; 32-bit mode: the pc is its low 32 bits,
  jne .x64                                        ; sign-extended (r4k.inc 4, as k_xlate's addresses)
  movsxd r13, r13d
.x64:
  mov r8, r13
  test r13b, 3
  jnz .adel
  ; a mapped page through the data translation cache first (fetches fill it too, r4kmmu.asm
  ; k_xlate; 2026-11-15): a user program's calls and returns across pages searched all 48 TLB
  ; entries every time.  kseg0 / kseg1 and misses: k_xlate.
  mov rcx, r8
  sar rcx, 29
  add rcx, 4
  cmp rcx, 1
  jbe .xlate
  mov rdx, r8
  shr rdx, 12
  and edx, R4K_DTLB_N - 1
  shl edx, R4K_DTLB_SHIFT
  mov rcx, r8
  and rcx, -4096
  or rcx, [C(dprobe)]
  cmp rcx, [C(dtlb) + rdx]
  jne .xlate
  ; the slot remembers the page's decoded records (dtlb_rec, 2026-11-15): the window straight
  ; from there - a program's calls and returns across its pages came this way each time, through
  ; k_page and the window's setup (5% of the SPEC load's time); not while tracing (another table)
  mov eax, edx
  shr eax, R4K_DTLB_SHIFT
  mov rsi, [C(dtlb_rec) + rax*8]
  test rsi, rsi
  jz .norec
  cmp qword [C(trace_left)], 0
  jne .slot
  mov cl, [C(dtlb_own) + rax]
  mov [C(win_own)], cl
  mov rcx, r13
  and rcx, -4096
  mov [C(win_va)], rcx
  mov [C(win_rec)], rsi
  lea rdi, [k_table]                              ; (RAM through the TLB, not cache mode: the
  mov [C(table)], rdi                             ; probe would have no key then)
  mov eax, r13d
  and eax, 0xffc
  lea r12, [rsi + rax*2]
  jmp k_fetch_in
.norec:
  test byte [C(dtlb_own) + rax], 0x80             ; (2026-11-25) kept: not for a fetch - the TLB's
  jnz .xlate2                                     ; answer, a refill (r4kmmu.asm k_dtlb_drop; a late
.slot:                                            ; slot's page would be there)
  mov rcx, [C(dtlb) + rdx + 8]
  and rcx, -2
  xor rcx, r8
  jmp .pa
.xlate:
  ; kseg0 / kseg1 in kernel mode, outside cache mode: the decoded page straight from pages[] (the
  ; kernel's calls across its pages went through k_xlate and k_page)
  mov rcx, r8
  sar rcx, 29
  add rcx, 4
  cmp rcx, 1
  ja .xlate2
  cmp byte [C(dx_inline)], 0                      ; (kernel mode, not cache mode)
  je .xlate2
  cmp qword [C(trace_left)], 0
  jne .xlate2
  mov ecx, r8d
  and ecx, 0x1fffffff
  cmp rcx, [C(ram_kseg)]
  jae .xlate2                                     ; (the PROM, devices)
  shr ecx, 12
  mov rdx, [C(pg_pages)]
  mov rsi, [rdx + rcx*8]
  test rsi, rsi
  jz .xlate2                                      ; (not decoded yet: k_page)
  mov byte [C(win_own)], 0                        ; (unmapped: no TLB entry)
  mov rcx, r13
  and rcx, -4096
  mov [C(win_va)], rcx
  lea rcx, [rsi + R4K_PG_REC]
  mov [C(win_rec)], rcx
  lea rdi, [k_table]
  mov [C(table)], rdi
  mov eax, r13d
  and eax, 0xffc
  lea r12, [rcx + rax*2]
  jmp k_fetch_in
.xlate2:
  mov edx, 2
  call k_xlate
  test eax, eax
  jnz k_exc_fetch
.pa:
  mov rdx, rcx
  mov rsi, rcx                                    ; (the pa, for a device fetch)
  call k_page
  test rax, rax
  jz .device
  cmp rax, 1
  je .ramword
  mov rdx, r13
  and rdx, -4096
  mov [C(win_va)], rdx
  ; the window's owner (2026-11-15): the TLB entry its translation came from, as the data
  ; translation cache's slot for the page says (k_xlate has just filled it if it could), so that
  ; TLB writes to other entries - a refill's, nearly always - leave the window (k_dtlb_drop)
  mov byte [C(win_own)], 0
  mov r9, r13
  sar r9, 29
  add r9, 4
  cmp r9, 1
  jbe .owned                                      ; (kseg0 / kseg1: no entry)
  mov r9, r13
  shr r9, 12
  and r9d, R4K_DTLB_N - 1
  mov r11d, r9d
  shl r11d, R4K_DTLB_SHIFT
  mov r10, rdx
  or r10, [C(dprobe)]
  cmp r10, [C(dtlb) + r11]
  mov r10b, 0xff                                  ; (not cached: TS, ERL - not known)
  jne .own
  test byte [C(dtlb_own) + r9], 0x80              ; (2026-11-25: a kept slot k_xlate didn't fill
  jnz .own                                        ; over - not known, and no records in it)
  test byte [rax + R4K_PG_FLAGS], R4K_PGF_ROM     ; the next fetch through this slot: the window
  jnz .notrec                                     ; from here (above; not a ROM page, whose table
  lea r11, [rax + R4K_PG_REC]                     ; is k_table_rom)
  mov [C(dtlb_rec) + r9*8], r11
.notrec:
  mov r10b, [C(dtlb_own) + r9]
.own:
  mov [C(win_own)], r10b
.owned:
  lea rdi, [k_table]                              ; the ROM window's pages charge rom_lat, and so
  IF_R3K .isc                                     ; do uncached fetches from RAM in cache mode
  test byte [rax + R4K_PG_FLAGS], R4K_PGF_ROM     ; (r4k.inc 7: ide's ICACHE fetch test).  The R3000's
  jnz .rom                                        ; has no rom_lat, and blocks (CPUs wait in the PROM
  cmp dword [C(cmode)], 0                         ; till IRIX starts them); this table, from which none
  je .tab                                         ; is entered, is for isolated caches
  cmp dword [C(cattr)], 0                         ; (k_xlate's cache attribute for this fetch)
  jne .tab
  jmp .rom
.isc:
  test dword [STATUS], R3C_SR_ISC
  jz .tab
.rom:
  lea rdi, [k_table_rom]
.tab:
  mov [C(table)], rdi
  cmp qword [C(trace_left)], 0
  je .tab2
  lea rdi, [k_table_trace]
.tab2:
  lea rcx, [rax + R4K_PG_REC]
  mov [C(win_rec)], rcx
  mov eax, r13d
  and eax, 0xffc
  lea r12, [rcx + rax*2]
  jmp k_fetch_in
.adel:
  mov eax, R4K_EXC_ADEL | R4K_EXCF_BADVA
  jmp k_exc_fetch
.ramword:                                         ; (2026-12-17) threads: RAM, but k_page has no
  mov rdx, [C(ram)]                               ; decoded page for it yet (its arena full, or
  mov ecx, [rdx + rsi]                            ; the context's lock busy): the word from the
  jmp .word                                       ; scratch record, as a device's
.device:
  mov edi, 1
  UNLESS_R3K .fetch
  mov rdi, r13                                    ; rdi = 0: at kseg0, so from the R3000's I-cache: the
  sar rdi, 29                                     ; instruction's one cycle, as from RAM, and no wait for
  add rdi, 4                                      ; the write buffer (r3kcore.inc 3)
  jz .fetch
  call k_drain
.fetch:
  mov byte [C(bus_ifetch)], 1
  mov [C(now)], r15
  mov [C(pc)], r13
  mov rcx, [C(bus_ctx)]
  mov rdx, rsi
  btr rdx, R4K_PA_BUS_BIT
  mov r8d, 1
  lea r9, [C(fetch_buf)]
  call [C(bus_read)]
  mov byte [C(bus_ifetch)], 0
  xor r14d, r14d                                  ; a check before it runs
  test eax, eax
  js .ibe
  test rdi, rdi
  jz .charged
  add eax, [C(io_lat)]                            ; (as in k_ld_dev)
  add r15, rax
  add [C(stat_lat)], rax
.charged:
  mov ecx, [C(fetch_buf)]
.word:
  mov [C(scratch_raw)], ecx
  call r4k_decode
  mov [C(scratch)], rax
  mov qword [C(scratch) + 8], R4K_OP_PAGEEND
  lea r12, [C(scratch)]
  mov qword [C(win_va)], 1
  lea rdi, [k_table]                              ; (the bus charged this fetch's time)
  mov [C(table)], rdi
  cmp qword [C(trace_left)], 0
  je .t3
  lea rdi, [k_table_trace]
.t3:
  DISPATCH
.ibe:
  mov eax, R4K_EXC_IBE
  jmp k_exc_fetch

; PAGEEND: the record after a page's last (or after a scratch record): look the pc up again
h_pageend:
  dec r15
  jmp k_fetch

; STALE: the word was written since it was decoded: decode it again from RAM, then run it.
;   With threads under the context's lock, when no block made from the word lives any more (2026-12-19):
; the mark tells the maker of a block (kj_compile), which has the lock, that a word it has used has
; changed.  Taken away meanwhile, the block made from the old word stayed.  A store that has marked a
; covered word may still be waiting for the lock to kill the page's blocks: then it is done here.
h_stale:
  cmp byte [C(mt)], 0
  jne .lock
.decode:
  mov rax, r12
  sub rax, [C(win_rec)]                           ; (stale records are only in decoded RAM pages)
  shr rax, 1                                      ; the word's offset in the page
  mov rcx, [C(win_rec)]
  mov rcx, [rcx - R4K_PG_REC]                     ; the page's pa
  add rcx, rax
  cmp dword [C(cmode)], 0                         ; cache mode: the word as fetches see it (the
  jne .cm                                         ; secondary's data where it holds the line,
  mov rdx, [C(ram)]                               ; r4kcache.asm)
  mov ecx, [rdx + rcx]
  jmp .raw
.cm:
  call k_cm_word
.raw:
  mov rdx, [C(win_rec)]
  mov [rdx - R4K_PG_REC + R4K_PG_RAW + rax], ecx  ; the raw word
  push rax
  push rcx
  call r4k_decode
  mov [r12], rax
  pop rcx
  pop rax
  cmp byte [C(mt)], 0
  jne .mt
.done:
  inc qword [C(stat_stale)]
  dec r15
  jmp k_dispatch
.mt:                                              ; (2026-12-17) threads: written, fenced, read
  mfence                                          ; again - another CPU's store that marked it
  mov rdx, [C(win_rec)]                           ; before this record went in is in RAM by now:
  mov rdx, [rdx - R4K_PG_REC]                     ; changed, the record is stale again
  add rdx, rax
  add rdx, [C(ram)]
  cmp ecx, [rdx]
  je .unlock
  mov byte [r12], R4K_OP_STALE
.unlock:
  mov rdx, [C(ctx)]
  mov dword [rdx + r4k_ctx_t.lock], 0
  jmp .done
.lock:
  mov rcx, [C(ctx)]
.try:
  mov eax, 1
  xchg eax, [rcx + r4k_ctx_t.lock]
  test eax, eax
  jz .locked
.spin:
  pause
  cmp dword [rcx + r4k_ctx_t.lock], 0
  jne .spin
  jmp .try
.locked:
  cmp byte [r12], R4K_OP_STALE
  jne .unlock                                     ; (another CPU has decoded it meanwhile)
  mov rax, [C(win_rec)]
  mov rdx, r12
  sub rdx, rax
  shr edx, 3                                      ; the word's number
  sub rax, R4K_PG_REC                             ; its page
  bt [rax + R4K_PG_COVER], edx
  jnc .decode
  call kj_kill_page                               ; (keeps everything but rax)
  jmp .decode

;
; k_mark_stale - a store to RAM at pa (rax = pa >> 12, its page decoded): the word's record
; becomes STALE.  in: the pa in rcx (word aligned).  clobbers rax, rdx
;   With threads the mark is stored even where it stands already: the old one may be about to go under
; the record of what the word held before this store (h_stale, kj_compile's .rec: they read the word
; again after a fence, and this store's mark comes after its word).  And every store looks at the cover
; bit, after a fence: a block being made at once sees the mark, or this sees its bit.
;
k_mark_stale:
  mov rdx, [C(pg_code)]                           ; (a watched page: the system's function first,
  test byte [rdx + rax], R4K_CODE_WATCH           ; r4k_ctx_t.watch_fn)
  jz .marks
  push rax
  mov rdx, [C(ctx)]
  call [rdx + r4k_ctx_t.watch_fn]
  pop rax
.marks:
  mov rdx, [C(pg_pages)]
  mov rax, [rdx + rax*8]
  test rax, rax                                   ; (no longer decoded: a doubleword store's
  jz .gone                                        ; first word dropped it, k_page_drop)
  mov edx, ecx
  and edx, 0xffc
  cmp byte [C(mt)], 0
  jne .mt
  cmp byte [rax + R4K_PG_REC + rdx*2], R4K_OP_STALE
  je .again
  mov byte [rax + R4K_PG_REC + rdx*2], R4K_OP_STALE
  shr edx, 2                                      ; a word a block was made from: the page's
  bt [rax + R4K_PG_COVER], edx                    ; blocks die (r4kjit.asm; keeps rcx)
  jc kj_kill_page
  ret
.mt:                                              ; (2026-12-17) threads
  shr edx, 2
  cmp byte [rax + R4K_PG_REC + rdx*8], R4K_OP_STALE
  mov byte [rax + R4K_PG_REC + rdx*8], R4K_OP_STALE
  mfence
  bt [rax + R4K_PG_COVER], edx                    ; (keeps ZF)
  jc .kill
  je .again
  ret
.kill:                                            ; (under the context's lock)
  push rcx
  mov rcx, [C(ctx)]
.lock:
  mov edx, 1
  xchg edx, [rcx + r4k_ctx_t.lock]
  test edx, edx
  jz .locked
.spin:
  pause
  cmp dword [rcx + r4k_ctx_t.lock], 0
  jne .spin
  jmp .lock
.locked:
  mov edx, [rsp]                                  ; (the word's pa)
  and edx, 0xffc
  shr edx, 2
  bt [rax + R4K_PG_COVER], edx
  jnc .dead                                       ; (h_stale has killed them meanwhile)
  call kj_kill_page                               ; (keeps everything but rax)
.dead:
  mov dword [rcx + r4k_ctx_t.lock], 0
  pop rcx
  ret
.again:                                           ; stored to again without having run since: data
  inc dword [rax + R4K_PG_DATA]                   ; (2026-11-16: enough of them and the decoded
  cmp dword [rax + R4K_PG_DATA], R4K_PG_DROP_AT   ; copy goes, k_page_drop)
  jae k_page_drop
.gone:
  ret

; ════════════════════════════════════════════════════════════════════════════════════════════════
;  Exceptions (r4k.inc section 5)
; ════════════════════════════════════════════════════════════════════════════════════════════════

;
; k_exc - take an exception at the instruction at r13 (rbx its delay state).
;   in:  eax = the request: ExcCode | R4K_EXCF_* | CE << R4K_EXCF_CE_SHIFT; r8 = the bad address
;        when R4K_EXCF_BADVA is set
; k_exc is for an exception an executed instruction raised (it counts against instret);
; k_exc_nd for one taken before an instruction (an interrupt), k_exc_fetch for its fetch's own.
;
k_exc:
  inc qword [C(stat_excins)]
k_exc_nd:
  ; The fetch goes first (2026-12-23).  Whatever the exception, the instruction at EPC has just been
  ; fetched, so the TLB holds its page, and a delay slot's branch's too: the fetch's exceptions come
  ; before all others, interrupts last (the manual's table 5-13; r3k 5), and between a fetch and what
  ; its instruction raises nothing writes the TLB.  Handlers count on it: on an interrupt out of user
  ; mode IRIX 5.3 reads the instruction at EPC before it has saved k0 and k1 (intrnorm), which a
  ; refill there would take from it, and IRIX 6.5 reads a user's BREAK with EXL set (handle_brkpt).
  ; A block doesn't always look: a call's return goes on in the caller's next block (r4kjit.asm
  ; t_end_ret), whose page the callee's refills may have thrown out of the TLB (they do on the
  ; hardware too, and the return's fetch takes a refill of its own).  So the page is looked for here;
  ; if it is gone, the fetch is made now, and what it raises is taken first.  Then the instruction
  ; runs, or the interrupt is looked at, again.  test/cases/epc_fetch.s, test/r4k/cases/epc_fetch.s4.
  ;   (A miss of the instruction's own isn't looked at: the refill's handler reads nothing there, and
  ; the fetch comes after it.)
  test eax, R4K_EXCF_REFILL
  jnz k_exc_fetch
  test r13b, 3                                    ; (an interrupt before the fetch of a misaligned pc)
  jnz k_fetch_slow
  push rax
  push r8
  mov r8, r13
  CODE_THERE .lost
  test ebx, ebx
  jz .there
  test r13d, 0xfff                                ; a delay slot in another page than its branch
  jnz .there
  lea r8, [r13 - 4]
  CODE_THERE .lost_branch
.there:
  pop r8
  pop rax
  jmp k_exc_fetch
.lost_branch:                                     ; (back to the branch, as from a handler)
  sub r13, 4
  xor ebx, ebx
.lost:
  add rsp, 16
  mov eax, r13d                                   ; (2026-12-25: not from a late slot, but from the
  shr eax, 12                                     ; TLB: a refill)
  and eax, R4K_DTLB_N - 1
  mov qword [C(dtlb_rec) + rax*8], 0
  jmp k_fetch_slow
k_exc_fetch:
  inc qword [C(stat_exc)]
  cmp qword [C(exc_hook)], 0                      ; (a system's debugging hook: the request, the
  je .nohook                                      ; instruction's pc and the bad address)
  push rax
  push r8
  sub rsp, 32
  mov rcx, rbp
  mov edx, eax
  mov r9, r8
  mov r8, r13
  mov [C(now)], r15
  call [C(exc_hook)]
  add rsp, 32
  pop r8
  pop rax
  cmp byte [C(stopreq)], 0                        ; a hook that stopped the run (-X) ends it
  je .heavy                                       ; before the handler's first instruction, the
  xor r14d, r14d                                  ; GPRs as the exception found them
  jmp .heavy
.nohook:
  ; A refill the system's light hook can do (r4k_t.refill_lite, 2026-11-16: as kj_dmiss's - the
  ; exception's registers without EXL, so the mode, dprobe and the window never change): the
  ; interpreter's refills, nearly all instruction fetches into a code page the TLB lost.  If the
  ; hook can't, the exception is taken for real below (k_exc_set writes the same registers again).
  test eax, R4K_EXCF_REFILL
  jz .heavy
  mov ecx, [K(heavy)]
  test [STATUS], ecx
  jnz .heavy
  cmp qword [C(refill_lite)], 0
  je .heavy
  push rax                                        ; (the request and the address, for k_exc_set
  push r8                                         ; if the hook can't)
  call k_exc_regs                                 ; (edx = the vector's offset: 0 or 0x080)
  call [C(refill_lite)]                           ; (r13 = EPC and r15 moved on when it could)
  pop r8
  pop rcx
  test eax, eax
  jnz .lite_no
  inc qword [C(stat_refill)]
  xor ebx, ebx                                    ; (on at EPC: the branch, for a delay slot)
  cmp byte [C(int_req)], 0                        ; (as after the heavy way's ERET: the check
  je k_fetch_slow                                 ; first only if an interrupt is due)
  xor r14d, r14d
  jmp k_fetch_slow
.lite_no:
  mov eax, ecx
.heavy:
  call k_exc_set                                  ; (esi = the request, edx = the vector's offset)
  mov r13, R4K_VEC_BASE
  test dword [STATUS], R4K_SR_BEV
  jz .base
  mov r13, [K(bev)]
.base:
  add r13, rdx
  xor ebx, ebx
  test esi, R4K_EXCF_REFILL                       ; a refill with EXL clear (vector offset 0, or
  jz .vector                                      ; 0x080 for XTLB: IRIX 6.2's n32 programs run
  cmp edx, 0x080                                  ; with UX set) and BEV clear: the system's
  ja .vector                                      ; native refill, if any (r4k_t.refill_fn: what
  test dword [STATUS], R4K_SR_BEV        ; the handler and its ERET would do, or nothing;
  jnz .vector                                     ; edx = the vector's offset, its pa)
  cmp qword [C(refill_fn)], 0
  je .vector
  push r13
  sub rsp, 8
  call [C(refill_fn)]
  add rsp, 8
  pop rcx
  test eax, eax
  jnz .novec
  inc qword [C(stat_refill)]
  cmp byte [C(int_req)], 0                        ; (as after ERET: a check before the next if
  je k_fetch_slow                                 ; an interrupt is due - 2026-11-16: only then;
  xor r14d, r14d                                  ; the timer and the run's end are r14's own)
  jmp k_fetch_slow
.novec:
  mov r13, rcx                                    ; (not done: the vector runs)
  xor ebx, ebx
.vector:
  jmp k_fetch_slow

;
; k_exc_set - an exception's state (k_exc_nd's first half, a routine since 2026-11-15 for kj_dmiss):
; BadVAddr, EntryHi, Context and XContext for the address ones, EPC and Cause.BD (EXL clear), Cause,
; EXL, the mode.  in: eax = the request, r8 = the bad address, r13 = the instruction's pc, rbx its
; delay state.  out: esi = the request, edx = the vector's offset (0, 0x080 or 0x180).
;   clobbers rax, rcx, rdx, rsi, r8 (the address as it was used: 32-bit mode sign-extends it)
;
k_exc_set:
  call k_exc_regs
  ; EXL, the mode, the vector
  mov eax, [STATUS]
  UNLESS_R3K .exl
  mov ecx, eax                                    ; (the R3000's stack of KU and IE pushed)
  and eax, ~R3C_SR_STACK
  and ecx, R3C_SR_STACK >> 2
  lea eax, [rax + rcx*4]
  jmp .mode
.exl:
  or eax, R4K_SR_EXL
.mode:
  mov [STATUS], eax
  push rdx
  call k_status_changed
  pop rdx
  cmp dword [C(post_n)], 0                        ; what the program has posted goes before its kernel
  jne .post                                       ; runs (2026-12-19, r4k.inc 12)
  ret
.post:
  push rdx
  push r8
  push r9
  push r10
  push r11
  sub rsp, 48
  vmovdqu [rsp + 32], xmm0                        ; (a block's: kj_dmiss)
  mov rcx, [C(bus_ctx)]
  call [C(post_fn)]
  vmovdqu xmm0, [rsp + 32]
  add rsp, 48
  pop r11
  pop r10
  pop r9
  pop r8
  pop rdx
  ret
;
; k_exc_regs (2026-11-16) - k_exc_set without EXL and the mode: the registers alone, for kj_dmiss's
; light refill (r4k_t.refill_lite).  in, out and clobbers as k_exc_set.
;   What the R3000 needs of k here lies in k's first cache line (r4k.inc kc_t), or is a constant: a
; number read from a line that nothing else uses made this more than half as long again (2026-12-28,
; SPEC's programs: 44 ms for 27).
;
k_exc_regs:
  mov esi, eax                                    ; the request
  test esi, R4K_EXCF_BADVA
  jz .nova
  cmp byte [C(xmode)], 0                          ; 32-bit mode: the address as it was used, its
  jne .va64                                       ; low 32 bits sign-extended (r4k.inc 4; an
  movsxd r8, r8d                                  ; alignment check saw the computed value)
.va64:
  mov [C0(R4K_C0_BADVADDR)], r8
  test esi, R4K_EXCF_TLB
  jz .nova
  ; EntryHi: VPN2 and R from the address, the ASID kept
  mov rax, [K(vpn2)]
  and rax, r8
  mov ecx, [C0(R4K_C0_ENTRYHI)]
  and ecx, 4095
  or rax, rcx
  mov [C0(R4K_C0_ENTRYHI)], rax
  ; Context.BadVPN2 = va[31:13] -> bits 22:4 (the R3000's BadVPN: va[30:12] -> 20:2)
  mov rax, r8
  shr rax, 9
  UNLESS_R3K .vpn2
  shr eax, 1
.vpn2:
  mov rcx, [K(ctxva)]
  andn rdx, rcx, [C0(R4K_C0_CONTEXT)]
  and rcx, rax
  or rdx, rcx
  mov [C0(R4K_C0_CONTEXT)], rdx
  IF_R3K .nova                                    ; (it has no XContext)
  ; XContext.BadVPN2 = va[39:13] -> bits 30:4, R = va[63:62] -> 32:31 (the R10000: va[43:13] -> 34:4, R ->
  ; 36:35)
  mov ecx, [K(xcr)]
  bzhi rax, rax, rcx
  mov rdx, r8
  shr rdx, 62
  shlx rdx, rdx, rcx
  or rax, rdx
  mov rcx, [K(xcva)]
  and rax, rcx
  andn rcx, rcx, [C0(R4K_C0_XCONTEXT)]
  or rax, rcx
  mov [C0(R4K_C0_XCONTEXT)], rax
.nova:
  ; the vector's offset, EPC and BD (EXL = 0), or 0x180 and nothing (EXL = 1).  The R3000 has no EXL, and
  ; 0x080 (r3kcore.inc 5)
  mov eax, [CAUSE]
  mov edx, 0x080
  IF_R3K .first
  mov edx, 0x180
  test byte [STATUS], R4K_SR_EXL
  jnz .exl
.first:
  and eax, ~R4K_CAUSE_BD
  mov rcx, r13
  test ebx, ebx
  jz .epc
  sub rcx, 4                                      ; in a delay slot: the branch
  or eax, R4K_CAUSE_BD
.epc:
  mov [C0(R4K_C0_EPC)], rcx
  test esi, R4K_EXCF_REFILL
  jz .exl
  ; a TLB refill: 0x000, or 0x080 in 64-bit mode.  The R10000: when the space that the address is in is 64
  ; bits wide: UX, SX or KX, by va[63:62] = 0, 1 or 3.  The R3000: kuseg's 0x000, the others' 0x080
  mov edx, r8d
  shr edx, 31
  IF_R3K .refill
  movzx edx, byte [C(xmode)]
  UNLESS_R10K .refill
  mov rcx, r8
  shr rcx, 62
  popcnt ecx, ecx
  mov edx, [STATUS]
  shr edx, 5
  shr edx, cl
  and edx, 1
.refill:
  shl edx, 7
.exl:
  ; Cause: ExcCode; CE only for CpU (other exceptions leave it: a GUESS, r4k.inc 5)
  and eax, ~0x7c
  mov ecx, esi
  and ecx, 31
  lea eax, [rax + rcx * (1 << R4K_CAUSE_EXC_SHIFT)]
  cmp ecx, R4K_EXC_CPU
  jne .cause
  and eax, ~0x30000000
  mov ecx, esi
  shl ecx, R4K_CAUSE_CE_SHIFT - R4K_EXCF_CE_SHIFT
  and ecx, 0x30000000
  or eax, ecx
.cause:
  mov [CAUSE], rax
  ret

;
; k_cache_err - the Cache Error exception (r4k.inc 7; manual pages 146-150): eax = the CacheErr
; value.  ErrorEPC = the instruction's pc (its branch's in a delay slot), Status.ERL set; EXL, EPC
; and Cause are left alone.  The vector is 0xbfc00300 with BEV, else 0xa0000100 (uncached).
; Entered as k_exc is, from a handler's level (r4kcache.asm drops its own return address).
;
k_cache_err:
  inc qword [C(stat_excins)]
  inc qword [C(stat_exc)]
  mov eax, eax
  mov [C0(R4K_C0_CACHEERR)], rax
  mov rcx, r13
  test ebx, ebx
  jz .epc
  sub rcx, 4                                      ; in a delay slot: the branch
.epc:
  mov [C0(R4K_C0_ERROREPC)], rcx
  or dword [STATUS], R4K_SR_ERL
  call k_status_changed
  mov r13, 0xffffffffa0000100
  test dword [STATUS], R4K_SR_BEV
  jz .vec
  mov r13, 0xffffffffbfc00300
.vec:
  xor ebx, ebx
  jmp k_fetch_slow

; the exceptions that handlers raise by name, and (k_pop_*) the routines that they call: the return
; address dropped.  k_pop_cpu: ecx = the coprocessor's number
k_pop_cpu0:
  xor ecx, ecx
  jmp k_pop_cpu
k_pop_cpu1:
  mov ecx, 1
k_pop_cpu:
  pop rax
  shl ecx, R4K_EXCF_CE_SHIFT
  lea eax, [rcx + R4K_EXC_CPU]
  jmp k_exc
k_pop_ri:
  pop rax
h_ri:
  mov al, R4K_EXC_RI
  jmp k_trap.code
h_syscall:
  mov al, R4K_EXC_SYS
  jmp k_trap.code
h_break:
  mov al, R4K_EXC_BP
  jmp k_trap.code
k_ov:
  mov al, R4K_EXC_OV
  jmp k_trap.code
k_trap:
  mov al, R4K_EXC_TR
.code:
  movzx eax, al
  jmp k_exc
k_adel:
  mov eax, R4K_EXC_ADEL | R4K_EXCF_BADVA
  jmp k_exc
k_ades:
  mov eax, R4K_EXC_ADES | R4K_EXCF_BADVA
  jmp k_exc

;
; k_dslow - DX's slow path: r8 = va, edx = 0 load / 1 store → rcx = pa.  An exception is taken
; from here (the handler's return address dropped).
;   A device's page has no key (r4k.inc 11): it is known by its host field, without a search of the TLB
; (2026-12-19).  (To leave this look out for kseg0 and kseg1 gained nothing, 2026-12-29.)
;
k_dslow:
  rorx rax, r8, 12 - R4K_DTLB_SHIFT
  and eax, (R4K_DTLB_N - 1) << R4K_DTLB_SHIFT
  mov rcx, r8
  and rcx, -4096
  or rcx, [C(dprobe)]
  or rcx, 1
  cmp rcx, [C(dtlb) + rax + 16]
  jne .xlate
  mov rcx, [C(dtlb) + rax + 8]
  test ecx, edx                                   ; (a store, D clear: Mod)
  jnz .xlate
  and rcx, -2
  xor rcx, r8
  ret
.xlate:
  call k_xlate
  test eax, eax
  jnz .exc
  ret
.exc:
  add rsp, 8
  jmp k_exc

; ════════════════════════════════════════════════════════════════════════════════════════════════
;  The bus outside RAM
; ════════════════════════════════════════════════════════════════════════════════════════════════

;
; k_ld_dev - a load outside RAM: rcx = pa (word aligned), r9d = words (1 or 2).
;   out: eax = the word at pa, edx = the next (2 words); r15 += io_lat + the bus's latency.
;   A bus error takes DBE from here (the handler's return address dropped).
;   clobbers rax, rcx, rdx, r8-r11
;   (2026-12-29) The Onyxes' boot PROMs wait by reading a clock, and each read comes through here: a
; round of theirs is some 270 host instructions in 75 cycles.  Two things cost 5% of a PROM's time
; each, and neither shows in the count of instructions: a routine of three instructions called near
; the end (docs/tuning.md "Calls that return at once"), and where in a cache line this begins ("The
; place in a cache line").
;
  align 64, int3                                  ; (as kj_fetch)
k_ld_dev:
  IF_R3K .r3k
  cmp rcx, [C(ram_size)]                          ; cache mode: RAM comes here (ram_fast = 0)
  jae .bus
  cmp dword [C(cattr)], 0
  jne k_cache_ld                                  ; cached: through the D-cache (r4kcache.asm)
  mov rdx, [C(ram)]                               ; uncached RAM: in place
  mov eax, [rdx + rcx]
  mov edx, [rdx + rcx + 4]
  ret
.r3k:
  test dword [STATUS], R3C_SR_ISC        ; (isolated: ram_fast = 0)
  jnz k_isc_ld
  mov rax, [C(wbuf_last)]                         ; (k_drain's, in line)
  sub rax, r15
  jbe .bus
  call k_drain
.bus:
  mov [C(now)], r15                               ; (the devices read the CPU's clock and pc)
  mov [C(pc)], r13
  sub rsp, 40
  mov rdx, rcx
  btr rdx, R4K_PA_BUS_BIT
  mov r8d, r9d
  lea r9, [C(fetch_buf)]
  mov rcx, [C(bus_ctx)]
  call [C(bus_read)]
  add rsp, 40
  xor r14d, r14d                                  ; a check before the next instruction
  test eax, eax
  js .berr
  add eax, [C(io_lat)]                            ; (in line, as in k_fetch_slow: above)
  add r15, rax
  add [C(stat_lat)], rax
  mov eax, [C(fetch_buf)]
  mov edx, [C(fetch_buf) + 4]
  ret
.berr:
  add rsp, 8
  mov eax, R4K_EXC_DBE
  jmp k_exc

; The R3000's write buffer (r3kcore.inc 3).  k_drain - a read outside RAM waits for the stores
; before it. Clobbers rax.
k_drain:
  mov rax, [C(wbuf_last)]
  sub rax, r15
  jbe .ret
  add r15, rax
  add [C(stat_lat)], rax
.ret:
  ret

; k_st_lanes: the bytes r9d (a bit each) of eax into the word at rdx + rcx, and no others (r4k.inc
; section 15).  Clobbers xmm1 and k1 (xmm0 is the block's: r4kjit.asm kj_x0)
k_st_lanes:
  V4
  kmovd k1, r9d
  vmovd xmm1, eax
  vmovdqu8 [rdx + rcx]{k1}, xmm1
  V4_ELSE
  push rax
  V3_LANES rdx + rcx, r9d
  pop rax
  V4_END
  ret

;
; k_st_dev - a store outside RAM: rcx = pa (word aligned), eax = data (host lanes), r9d = be, r8 = va,
; r12 = its record.  A whole word for the posted window, but through kseg0 / kseg1, is noted in its page
; (R4K_PG_POST): a block made with the store looks for the window first (r4kjit.asm p_po).
;   clobbers rax, rcx, rdx, r8-r11
;
k_st_dev:
  IF_R3K .r3k
  cmp rcx, [C(ram_size)]                          ; cache mode: RAM comes here (ram_fast = 0)
  jae .bus
  cmp dword [C(cattr)], 0
  jne k_cache_st                                  ; cached: through the D-cache (r4kcache.asm)
  mov rdx, [C(ram)]                               ; uncached RAM: in place
  cmp r9d, 0xf
  jne .lanes
  mov [rdx + rcx], eax                            ; (a whole word, as most of a PROM's: unmasked)
  jmp k_stale
.lanes:
  call k_st_lanes
  jmp k_stale
.r3k:                                             ; (isolated, or a part of a word of RAM's that the
  mov rdx, rcx                                    ; system wants to see: r4k_t.partial)
  test dword [STATUS], R3C_SR_ISC
  jz .noted
  jmp k_isc_st
.bus:
  mov rdx, rcx
  btr rdx, R4K_PA_BUS_BIT
  mov r10, rdx
  sub r10, [C(post_pa)]
  cmp r10, R4K_POST_SPAN
  jb .post
.noted:
  mov [C(now)], r15
  mov [C(pc)], r13
  sub rsp, 40
  mov r8d, eax
  mov rax, r15
  ST_CYCLE
  mov [rsp + 32], rax                             ; cycle
  mov rcx, [C(bus_ctx)]
  call [C(bus_write)]
  add rsp, 40
  xor r14d, r14d
  ret
.post:
  cmp r9d, 15
  jne .noted
  sar r8, 29                                      ; (kseg0, kseg1: the translation cache has none of it)
  add r8, 4
  cmp r8, 1
  jbe .noted
  mov r11, [C(win_rec)]                           ; the record's number in the window's page, if it is there
  mov r10, r12
  sub r10, r11
  shr r10, 3
  cmp r10, 1024
  jae .noted
  bts [r11 - R4K_PG_REC + R4K_PG_POST], r10d      ; (threads: one lost is noted the next time)
  jmp .noted

; ════════════════════════════════════════════════════════════════════════════════════════════════
;  What the operations share
; ════════════════════════════════════════════════════════════════════════════════════════════════
; (2026-12-29) The operations that the loop runs most in a boot of IRIX and in the boot PROMs - SLL
; ADDU SUBU OR ADDIU ANDI SLTU DADDU DSLL LW LD LBU SW SD - have all they do in their own handler,
; up to a jump of their own to the next one.  The others are a few calls of the routines below and a
; jump to the end of the nearest of those: h_addu.put32 and the like (ENDS); where a PROM runs them
; often, their operands inline (RR, RI16, RSA).
;   Which are the commonest a boot PROM says: it runs uncached, so here and not in blocks.  The
; Crimson's by time: LW 25%, SW 13, SLL (the NOP) 10, ADDIU 7, ADDU BNE 4, BEQ 3, MTC0 2, LUI SLTU
; ANDI JR LBU JAL 1 to 1.5.  And its loads and stores go to devices and to uncached RAM: the slow
; ways of LW LD LBU SW SD are in line too.
;   MEASURED: a call, its return and a jump more cost a handler a third of its time.  With all
; endings shared the three PROMs took 5 to 18% longer, and without the JIT 8 to 33% on the two
; Onyxes.  Endings of their own for the branches or for SLL gained nothing on top (docs/tuning.md
; "The interpreter's handlers").
;   Each routine is called from a handler's own level: an exception it meets drops one return
; address (k_pop_*), and k_dslow, k_ld_dev and k_st_dev, which do so too, can be its last jump.

; ENDS: .put32: rd = sx32(eax); .put: rd = rax; .next: the next instruction.  With a parameter: from
; .put on
%macro ENDS 0-1
%if %0 == 0
.put32:
  cdqe
%endif
.put:
  movzx ecx, F_DST
  mov [rbp + r4k_t.regs + rcx*8], rax
.next:
  NEXT
%endmacro

; k_x64: a 64-bit operation (RI in 32-bit user or supervisor mode); k_x64f: ... where a move between
; a register and an FPR is one (the R10000)
k_x64f:
  UNLESS_R10K k_cu0.ok
k_x64:
  cmp byte [C(x64ok)], 0
  je k_pop_ri
  ret
; k_x4: a MIPS IV operation (the R10000's: RI in user mode without Status.XX)
k_x4:
  cmp byte [C(x4ok)], 0
  je k_pop_ri
  ret
; k_cu0, k_cu1: CP0 in kernel mode or with CU0; COP1 with CU1.  k_cuz: coprocessor ecx (kept)
; likewise.  UNLESS_OK flag, routine: the call only where the flag is 0: what a kernel does all the
; time has the check in line (2026-12-29: a call that returns after three instructions costs more than
; they do: with ST_CYCLE and k_ld_dev's k_drain, 2% of a system call on the 4D/480, though fewer
; instructions ran in all: docs/tuning.md "Calls that return at once")
%macro UNLESS_OK 2
  cmp byte [C(%1)], 0
  jne %%ok
  call %2
%%ok:
%endmacro
k_cuz:
  mov eax, [STATUS]
  lea edx, [rcx + R4K_SR_CU_BIT]
  test ecx, ecx
  jz k_cu0
  bt eax, edx
  jnc k_pop_cpu
  ret
k_cu0:
  cmp byte [C(kernel)], 0
  jne .ok
  test dword [STATUS], R4K_SR_CU0
  jz k_pop_cpu0
.ok:
  ret
k_cu1:
  test dword [STATUS], R4K_SR_CU1
  jz k_pop_cpu1
  ret

; RR operation, r1, r2: r1 = GPR[rs], then "operation r1, GPR[rt]"; RI16: r1 = GPR[rs], rdx = the
; immediate; RSA: r1 = GPR[rt], ecx = the immediate.  They clobber rcx, rdx
%macro RR 2
  movzx ecx, F_RS
  movzx edx, F_RT
  mov %2, [rbp + r4k_t.regs + rcx*8]
  %1 %2, [rbp + r4k_t.regs + rdx*8]
%endmacro
%macro RI16 1
  movzx ecx, F_RS
  movsxd rdx, F_IMM
  mov %1, [rbp + r4k_t.regs + rcx*8]
%endmacro
%macro RSA 1
  movzx edx, F_RT
  mov ecx, F_IMM
  mov %1, [rbp + r4k_t.regs + rdx*8]
%endmacro
; k_rr: rax = GPR[rs], rdx = GPR[rt]; k_ri16: rax = GPR[rs], rdx = the immediate.  They clobber rcx
k_rr:
  movzx ecx, F_RS
  movzx edx, F_RT
  mov rax, [rbp + r4k_t.regs + rcx*8]
  mov rdx, [rbp + r4k_t.regs + rdx*8]
  ret
k_ri16:
  movzx ecx, F_RS
  movsxd rdx, F_IMM
  mov rax, [rbp + r4k_t.regs + rcx*8]
  ret
; k_rt: rax = GPR[rt]; k_rv: ... rcx = GPR[rs].  They clobber rdx
k_rt:
  movzx edx, F_RT
  mov rax, [rbp + r4k_t.regs + rdx*8]
  ret
k_rv:
  movzx ecx, F_RS
  mov rcx, [rbp + r4k_t.regs + rcx*8]
  jmp k_rt

; ════════════════════════════════════════════════════════════════════════════════════════════════
;  Integer operations
; ════════════════════════════════════════════════════════════════════════════════════════════════

h_add:                                            ; with overflow (32-bit)
  call k_rr
  add eax, edx
  jno h_addu.put32
.ov:
  jmp k_ov
h_sub:
  call k_rr
  sub eax, edx
  jno h_addu.put32
  jmp h_add.ov
h_addi:
  call k_ri16
  add eax, edx
  jno h_addu.put32
  jmp h_add.ov
h_dadd:
  call k_x64
  call k_rr
  add rax, rdx
  jno h_addu.put
  jmp h_add.ov
h_dsub:
  call k_x64
  call k_rr
  sub rax, rdx
  jno h_addu.put
  jmp h_add.ov
h_daddi:
  call k_x64
  call k_ri16
  add rax, rdx
  jno h_addu.put
  jmp h_add.ov
h_addu:
  RR add, eax
  ENDS
h_daddu:
  X64
  RR add, rax
  ENDS 64
h_dsubu:
  X64
  RR sub, rax
  jmp h_addu.put
h_and:
  RR and, rax
  jmp h_addu.put
h_xor:
  call k_rr
  xor rax, rdx
  jmp h_addu.put
h_nor:
  call k_rr
  or rax, rdx
  not rax
  jmp h_addu.put

h_slt:
  xor eax, eax
  RR cmp, rcx
  setl al
  jmp h_sltu.put
h_slti:
  xor eax, eax
  RI16 rcx
  cmp rcx, rdx
  setl al
  jmp h_sltu.put
h_sltiu:                                          ; unsigned against the sign-extended immediate
  xor eax, eax
  RI16 rcx
  cmp rcx, rdx
  setb al
  jmp h_sltu.put
h_lui:
  movsxd rax, F_IMM
  jmp h_sltu.put
h_sltu:
  xor eax, eax
  RR cmp, rcx
  setb al
  ENDS 64
h_subu:
  RR sub, eax
  ENDS
h_ori:
  RI16 rax
  or rax, rdx
  jmp h_subu.put
h_xori:
  RI16 rax
  xor rax, rdx
  jmp h_subu.put
h_daddiu:
  X64
  RI16 rax
  add rax, rdx
  jmp h_subu.put
; HI / LO
h_mfhi:
  mov rax, [C(hi)]
  jmp h_subu.put
h_mflo:
  mov rax, [C(lo)]
  jmp h_subu.put

; shifts by sa (imm) and by rs (which use cl & 31, or & 63)
h_srl:
  RSA eax
  shr eax, cl
  jmp h_sll.put32
h_sra:
  RSA eax
  sar eax, cl
  jmp h_sll.put32
h_sllv:
  call k_rv
  shl eax, cl
  jmp h_sll.put32
h_srlv:
  call k_rv
  shr eax, cl
  jmp h_sll.put32
h_srav:
  call k_rv
  sar eax, cl
  jmp h_sll.put32
h_dsll:
  X64
  RSA rax
  shl rax, cl
  ENDS 64
h_dsrl:
  X64
  RSA rax
  shr rax, cl
  jmp h_dsll.put
h_dsra:
  X64
  RSA rax
  sar rax, cl
  jmp h_dsll.put
h_sll:
  RSA eax
  shl eax, cl
  ENDS
h_dsllv:
  call k_x64
  call k_rv
  shl rax, cl
  jmp h_sll.put
h_dsrlv:
  call k_x64
  call k_rv
  shr rax, cl
  jmp h_sll.put
h_dsrav:
  call k_x64
  call k_rv
  sar rax, cl
  jmp h_sll.put
h_sync:
  cmp byte [C(mt)], 0                             ; (2026-12-17) threads: a full fence (r4k.inc 9)
  je h_sll.next
  mfence
  jmp h_sll.next

; traps
%macro TRAP 2                                     ; k_rr or k_ri16, the condition
  call %1
  cmp rax, rdx
  j%2 h_tge.trap
  jmp h_or.next
%endmacro
h_tge:
  call k_rr
  cmp rax, rdx
  jl h_or.next
.trap:
  jmp k_trap
h_tgeu:  TRAP k_rr, ae
h_tlt:   TRAP k_rr, l
h_tltu:  TRAP k_rr, b
h_teq:   TRAP k_rr, e
h_tne:   TRAP k_rr, ne
h_tgei:  TRAP k_ri16, ge
h_or:
  RR or, rax
  ENDS 64
h_tgeiu: TRAP k_ri16, ae
h_tlti:  TRAP k_ri16, l
h_tltiu: TRAP k_ri16, b
h_teqi:  TRAP k_ri16, e
h_tnei:  TRAP k_ri16, ne

; multiply and divide (r4k.inc section 9 for division by zero and overflow)
h_multu:
  call k_rr
  mov eax, eax
  mov edx, edx
  jmp h_mult.mul
h_mult:
  call k_rr
  cdqe
  movsxd rdx, edx
.mul:
  imul rax, rdx
  mov rdx, rax
  sar rdx, 32
.put32:                                           ; LO = sx32(eax), HI = sx32(edx)
  cdqe
  movsxd rdx, edx
.put:
  mov [C(lo)], rax
  mov [C(hi)], rdx
  jmp h_addiu.next
h_dmult:
  call k_x64
  call k_rr
  imul rdx
  jmp h_mult.put
h_dmultu:
  call k_x64
  call k_rr
  mul rdx
  jmp h_mult.put
h_mthi:
  call k_rr
  mov [C(hi)], rax
  jmp h_addiu.next
h_mtlo:
  call k_rr
  mov [C(lo)], rax
  jmp h_addiu.next
h_addiu:
  movzx ecx, F_RS
  mov eax, [rbp + r4k_t.regs + rcx*8]
  add eax, F_IMM
  ENDS
h_div:                                            ; (as doublewords: the same quotient and rest)
  call k_rr
  cdqe
  movsxd rdx, edx
  call k_div
  jmp h_mult.put32
h_divu:
  call k_rr
  mov eax, eax
  mov edx, edx
  call k_divu
  jmp h_mult.put32
h_ddiv:
  call k_x64
  call k_rr
  call k_div
  jmp h_mult.put
h_ddivu:
  call k_x64
  call k_rr
  call k_divu
  jmp h_mult.put
; k_div, k_divu: rax / rdx -> rax = the quotient, rdx = the rest; by 0: -1 (1 for a negative
; dividend that is signed), and the dividend.  They clobber rcx
k_div:
  mov rcx, rdx
  test rdx, rdx
  jz .zero
  cmp rdx, -1                                     ; (the most negative number by -1 is itself)
  je .neg
  cqo
  idiv rcx
  ret
.zero:
  mov rdx, rax
  sar rax, 63
  or rax, 1
  neg rax
  ret
.neg:
  xor edx, edx
  neg rax
  ret
k_divu:
  mov rcx, rdx
  test rdx, rdx
  jz .zero
  xor edx, edx
  div rcx
  ret
.zero:
  mov rdx, rax
  or rax, -1
  ret

h_andi:
  movzx ecx, F_RS
  movsxd rax, F_IMM
  and rax, [rbp + r4k_t.regs + rcx*8]
  ENDS 64

; ════════════════════════════════════════════════════════════════════════════════════════════════
;  Branches and jumps
; ════════════════════════════════════════════════════════════════════════════════════════════════

%macro BR2 2                                      ; BEQ/BNE (L): %1 = the condition NOT to take it,
                                                  ; %2 = where to
  movzx ecx, F_RS
  movzx edx, F_RT
  mov r8, [rbp + r4k_t.regs + rcx*8]
  cmp r8, [rbp + r4k_t.regs + rdx*8]
  j%1 %2
  jmp k_btake
%endmacro
%macro BR1 2                                      ; against zero: %1 = the condition NOT to take it,
                                                  ; %2 = where to
  movzx ecx, F_RS
  cmp qword [rbp + r4k_t.regs + rcx*8], 0
  j%1 %2
  jmp k_btake
%endmacro
%macro BR1AL 2                                    ; BLTZAL/BGEZAL (L): ra = pc + 8 either way
  call k_link
  j%1 %2
  jmp k_btake
%endmacro
k_link:                                           ; rax = GPR[rs], compared with 0; ra = pc + 8.
                                                  ; Clobbers rcx, rdx
  call k_rr
  lea rdx, [r13 + 8]
  mov [REG(31)], rdx
  test rax, rax
  ret

h_bltzal:  BR1AL ge, k_untaken
h_bgezal:  BR1AL l, k_untaken
h_bltzall: BR1AL ge, k_likely_skip
h_bgezall: BR1AL l, k_likely_skip
h_blez:    BR1 g, k_untaken
h_bgtz:    BR1 le, k_untaken
h_bltz:    BR1 ge, k_untaken
h_bgez:    BR1 l, k_untaken
h_beq:     BR2 ne, k_untaken
h_bne:     BR2 e, k_untaken
; k_btake: a branch taken, to pc + 4 + imm; k_taken: to rax; into the delay slot
k_btake:
  movsxd rax, F_IMM
  lea rax, [r13 + rax + 4]
k_taken:
  mov [C(ds_target)], rax
  mov ebx, R4K_DS_TAKEN
  SLOT
k_untaken:
  mov ebx, R4K_DS_SLOT
  SLOT
; a branch-likely not taken: its delay slot is skipped (r4k.inc section 3)
k_likely_skip:
  xor ebx, ebx
  add r13, 8
  jmp k_fetch
h_jal:
  lea rax, [r13 + 8]
  mov [REG(31)], rax
h_j:
  lea rax, [r13 + 4]
  and rax, ~0x0fffffff
  movsxd rdx, F_IMM
  or rax, rdx
  jmp k_taken
h_jr:
  movzx ecx, F_RS
  mov rax, [rbp + r4k_t.regs + rcx*8]
  jmp k_taken
h_jalr:
  call k_rr                                       ; (read before the link is written)
  movzx ecx, F_DST
  lea rdx, [r13 + 8]
  mov [rbp + r4k_t.regs + rcx*8], rdx
  jmp k_taken
h_beql:    BR2 ne, k_likely_skip
h_bnel:    BR2 e, k_likely_skip
h_blezl:   BR1 g, k_likely_skip
h_bgtzl:   BR1 le, k_likely_skip
h_bltzl:   BR1 ge, k_likely_skip
h_bgezl:   BR1 l, k_likely_skip

; BC1F, BC1T and the likely ones
k_bc1:                                            ; ZF: the condition is 0
  test dword [STATUS], R4K_SR_CU1
  jz k_pop_cpu1
  movzx ecx, F_RS                                 ; (one of eight conditions: the record's rs.  Those
  cmp ecx, R4K_FCR31_C_BIT                        ; other than 0 are MIPS IV's: RI, um 356)
  je .cc
  cmp byte [C(x4ok)], 0
  je k_pop_ri
.cc:
  cmp byte [C(fcc) + rcx - R4K_FCR31_C_BIT], 0
  ret
h_bc1f:
  call k_bc1
  je k_btake
  jmp k_untaken
h_bc1t:
  call k_bc1
  jne k_btake
  jmp k_untaken
h_bc1fl:
  call k_bc1
  je k_btake
  jmp k_likely_skip
h_bc1tl:
  call k_bc1
  jne k_btake
  jmp k_likely_skip
h_bc0:
  IF_R10K h_ri                                    ; (r10k.inc 5)
  movzx ecx, F_RT
  UNLESS_R3K .r4k
  shr ecx, 1                                      ; BC0F ... BC3T: rt = the coprocessor << 1 | the condition
  call k_cuz
  bt dword [C(cpcond)], ecx
  setc al
  xor al, F_RT
  test al, 1
  jnz k_untaken
.taken:
  jmp k_btake
.r4k:                                             ; CpCond0 is 0: BC0F/BC0FL taken
  call k_cu0
  test cl, 1
  jz .taken
  test cl, 2                                      ; BC0T / BC0TL: not taken
  jnz k_likely_skip
  jmp k_untaken

; ════════════════════════════════════════════════════════════════════════════════════════════════
;  Loads and stores
; ════════════════════════════════════════════════════════════════════════════════════════════════

; k_ea: r8 = GPR[rs] + the immediate.  k_fea: ... for an FPR, whose number is in rt: esi.  k_xea:
; MIPS IV's indexed ones: GPR[rs] + GPR[rt], the number in the immediate.  They clobber rax, rcx,
; rdx
k_xea:
  cmp byte [C(x4ok)], 0
  je k_pop_ri
  call k_rr
  lea r8, [rax + rdx]
  movzx esi, F_XR
  jmp k_cu1
k_fea:
  test dword [STATUS], R4K_SR_CU1
  jz k_pop_cpu1
  movzx esi, F_RT
k_ea:
  movzx ecx, F_RS
  movsxd r8, F_IMM
  add r8, [rbp + r4k_t.regs + rcx*8]
  ret

; DXP kind, n: k_dx's parameter: a load (0) or a store (1) of n bytes, or of bytes from any place on
; (n = 1)
%define DXP(kind, n) (((n) - 1) << 1 | (kind))
;
; k_dx - the address of a load or a store: dl = DXP -> r8 = the virtual one (k_ea), rcx = the
; physical one, esi = r8's low half.  k_dxa - ... of the virtual address in r8 (esi is kept).  An
; address error and what the translation raises are taken from here.
;   clobber rax, rdx, r9-r11
;
k_dx:
  call k_ea
  mov esi, r8d
k_dxa:
  movzx r9d, dl
  and r9d, 1
  shr dl, 1
  test r8b, dl
  jnz .align
  or [C(wrote)], r9b                              ; (DX)
  DX r9b, .slow
  ret
.slow:
  mov edx, r9d
  jmp k_dslow
.align:
  lea eax, [r9 + (R4K_EXC_ADEL | R4K_EXCF_BADVA)] ; (R4K_EXC_ADES is the next)
  pop rcx
  jmp k_exc

; k_ldw: eax = the word at pa rcx & ~3; k_ldd: eax, edx = the two at rcx & ~7: RAM (a doubleword in
; one piece: threads) or a device.  They clobber rcx, r8-r11
k_ldw:
  and rcx, ~3
  mov r9d, 1
  cmp rcx, [C(ram_fast)]
  jae k_ld_dev
  mov rdx, [C(ram)]
  mov eax, [rdx + rcx]
  ret
k_ldd:
  and rcx, ~7
  mov r9d, 2
  cmp rcx, [C(ram_fast)]
  jae k_ld_dev
  mov rdx, [C(ram)]
  mov rdx, [rdx + rcx]                            ; (host qword = high word, low word)
  mov eax, edx
  shr rdx, 32
  ret

h_lw:
  EA
  ALIGNED 4, k_adel
  DX 0, .slow
  cmp rcx, [C(ram_fast)]
  jae .dev
.ram:
  mov rdx, [C(ram)]
  mov eax, [rdx + rcx]
  ENDS
.slow:                                            ; (cache mode's loads come this way: straight on)
  xor edx, edx
  call k_dslow
  cmp rcx, [C(ram_fast)]
  jb .ram
.dev:
  mov r9d, 1
  call k_ld_dev
  jmp .put32
h_lb:
  mov dl, DXP(0, 1)
  call k_dx
  call k_ldw
  mov ecx, esi
  shl ecx, 3
  shl eax, cl                                     ; guest byte k of the word at bits 31:24
  sar eax, 24
  jmp h_lw.put32
h_lh:
  mov dl, DXP(0, 2)
  call k_dx
  call k_ldw
  mov ecx, esi
  shl ecx, 3
  shl eax, cl
  sar eax, 16
  jmp h_lw.put32
; LL / LLD: the load, the LL bit, LLAddr = pa >> 4 (the R10000 leaves LLAddr alone)
h_ll:
  mov dl, DXP(0, 4)
  call k_dx
  call k_ll
  call k_ldw
  mov [C(ll_val)], rax                            ; (SC's compare under threads: its low word)
  jmp h_lw.put32
k_ll:
  mov dword [C(llbit)], 1
  IF_R10K .no
  mov rax, rcx
  shr rax, 4
  mov [C0(R4K_C0_LLADDR)], rax
.no:
  ret
; LWL / LWR: the aligned word, merged into rt, sign-extended (r4k.inc section 9)
h_lwl:
  mov dl, DXP(0, 1)
  call k_dx                                       ; (esi = the address: b, its low bits)
  call k_ldw
  mov ecx, esi
  shl ecx, 3                                      ; 8b
  or r8, -1
  shl eax, cl                                     ; the loaded bytes on top,
  shl r8d, cl                                     ; and where they are
  jmp h_lwr.merge
h_lwr:
  mov dl, DXP(0, 1)
  call k_dx
  call k_ldw
  mov ecx, esi
  not ecx
  shl ecx, 3                                      ; 8(3 - b)
  or r8, -1
  shr eax, cl                                     ; ... at the bottom
  shr r8d, cl
.merge:
  movzx edx, F_RT
  andn edx, r8d, [rbp + r4k_t.regs + rdx*8]       ; rt's bytes kept
  or eax, edx
  jmp h_lw.put32

h_ld:
  X64
  EA
  ALIGNED 8, k_adel
  DX 0, .slow
  cmp rcx, [C(ram_fast)]
  jae .dev
.ram:
  mov rdx, [C(ram)]
  rorx rax, [rdx + rcx], 32                       ; (host qword = high word, low word)
  ENDS 64
.slow:
  xor edx, edx
  call k_dslow
  cmp rcx, [C(ram_fast)]
  jb .ram
.dev:
  mov r9d, 2
  call k_ld_dev
.words:
  shl rax, 32
  or rax, rdx
  jmp .put
h_lld:
  call k_x64
  mov dl, DXP(0, 8)
  call k_dx
  call k_ll
  call k_ldd
  mov [C(ll_val)], eax                            ; (SCD's compare under threads: as RAM holds it)
  mov [C(ll_val) + 4], edx
  jmp h_ld.words
h_ldl:
  call k_x64
  mov dl, DXP(0, 1)
  call k_dx
  call k_ldd
  shl rax, 32
  or rax, rdx
  mov ecx, esi
  shl ecx, 3
  or r8, -1
  shl rax, cl
  shl r8, cl
  jmp h_ldr.merge
h_ldr:
  call k_x64
  mov dl, DXP(0, 1)
  call k_dx
  call k_ldd
  shl rax, 32
  or rax, rdx
  mov ecx, esi
  not ecx
  shl ecx, 3                                      ; 8(7 - b)
  or r8, -1
  shr rax, cl
  shr r8, cl
.merge:
  movzx edx, F_RT
  andn rdx, r8, [rbp + r4k_t.regs + rdx*8]
  or rax, rdx
  jmp h_ld.put

h_lbu:
  EA
  DX 0, .slow
  cmp rcx, [C(ram_fast)]
  jae .dev
.ram:
  xor rcx, 3
  mov rdx, [C(ram)]
  movzx eax, byte [rdx + rcx]
  ENDS 64
.slow:
  xor edx, edx
  call k_dslow
  cmp rcx, [C(ram_fast)]
  jb .ram
.dev:
  mov esi, ecx
  call k_ldw
  mov ecx, esi
  shl ecx, 3
  shl eax, cl
  shr eax, 24
  jmp .put
h_lhu:
  mov dl, DXP(0, 2)
  call k_dx
  call k_ldw
  mov ecx, esi
  shl ecx, 3
  shl eax, cl
  shr eax, 16
  jmp h_lbu.put
h_lwu:
  call k_x64
  mov dl, DXP(0, 4)
  call k_dx
  call k_ldw
  jmp h_lbu.put

; stores ─────────────────────────────────────────────────────────────────────────────────────────

h_sw:
  EA
  ALIGNED 4, k_ades
  movzx edx, F_RT
  mov esi, [rbp + r4k_t.regs + rdx*8]
  DX 1, .slow
.esi:                                             ; rcx = pa: esi goes there
  cmp rcx, [C(ram_fast)]
  jae .dev
.ram:
  mov rdx, [C(ram)]
  mov [rdx + rcx], esi
.stale:
  STALE
.next:
  NEXT
.mark:
  call k_mark_stale
  jmp .next
.slow:
  mov edx, 1
  call k_dslow
  cmp rcx, [C(ram_fast)]
  jb .ram
.dev:
  mov eax, esi
  mov r9d, 0xf
.part:                                            ; the bytes r9d of eax, to the bus
  call k_st_dev
  jmp .next
; SC / SCD: store and rt = 1 if the LL bit is set, else rt = 0 and no store
h_sc:
  mov dl, DXP(1, 4)
  call k_dx
  call k_sc
  cmp byte [C(mt)], 0
  je h_sw.esi
  cmp rcx, [C(ram_fast)]
  jae h_sw.dev
  mov eax, [C(ll_val)]                            ; (2026-12-17) threads: only while the word
  mov rdx, [C(ram)]                               ; holds what LL read (r4k.inc 9, 15)
  lock cmpxchg [rdx + rcx], esi
  je h_sw.stale
.fail:
  movzx edx, F_DST
  and qword [rbp + r4k_t.regs + rdx*8], 0
  jmp h_sw.next
k_sc:                                             ; rsi = the data (rt is also the result), rt = 1; or on
  cmp dword [C(llbit)], 0                         ; at .fail
  je .fail
  movzx edx, F_RT
  mov rsi, [rbp + r4k_t.regs + rdx*8]
  movzx edx, F_DST
  mov qword [rbp + r4k_t.regs + rdx*8], 1
  ret
.fail:
  pop rax
  jmp h_sc.fail
; SWL / SWR: the word's guest bytes b..3 (SWL) or 0..b (SWR) from rt
h_swl:
  mov dl, DXP(1, 1)
  call k_dx
  call k_rt
  mov edx, esi
  and edx, 3                                      ; b
  mov r9d, 0xf
  shrx r9d, r9d, edx                              ; lanes (3-b)..0
  shl edx, 3
  shrx eax, eax, edx                              ; rt >> 8b
  jmp h_swr.merge
h_swr:
  mov dl, DXP(1, 1)
  call k_dx
  call k_rt
  mov edx, esi
  not edx
  and edx, 3                                      ; 3 - b
  mov r9d, 0xf
  shlx r9d, r9d, edx
  and r9d, 0xf                                    ; lanes 3..(3-b)
  shl edx, 3
  shlx eax, eax, edx                              ; rt << 8(3-b)
.merge:                                           ; a part of a word at rcx: eax = the data in its
                                                  ; lanes, r9d = the
  and rcx, ~3                                     ; byte enables (host lanes)
  call k_inram
  jnc h_sw.part
  call k_st_lanes
  jmp h_sw.stale
; k_inram: may a store of a part of a word at pa rcx go to RAM (CF = 1: rdx = RAM), or does the bus
; get it? The R3000's does while r4k_t.partial says so (the Power Series' three-way transfers)
k_inram:
  cmp dword [C(partial)], 0
  jne .bus                                        ; (CF = 0)
  mov rdx, [C(ram)]
  cmp rcx, [C(ram_fast)]
.bus:
  ret

h_sb:
  mov dl, DXP(1, 1)
  call k_dx
  call k_rt
  xor rcx, 3                                      ; its place in the host's word
  call k_inram
  jnc .dev
  mov [rdx + rcx], al
.stale:
  and rcx, ~3
  jmp h_sw.stale
.dev:                                             ; (r8 stays the va: cache mode indexes by it)
  mov r9d, 1
  IF_R3K .lane                                    ; (the R3000's bus and its isolated caches get rt's
  movzx eax, al                                   ; other bytes too, as the accurate core's)
.lane:
  mov edx, ecx                                    ; the data and its byte enables into their lanes
  and edx, 3
  shlx r9d, r9d, edx
  shl edx, 3
  shlx eax, eax, edx
  and rcx, ~3
  jmp h_sw.part
h_sh:
  mov dl, DXP(1, 2)
  call k_dx
  call k_rt
  xor rcx, 2
  call k_inram
  jnc .dev
  mov [rdx + rcx], ax
  jmp h_sb.stale
.dev:
  mov r9d, 3
  IF_R3K h_sb.lane
  movzx eax, ax
  jmp h_sb.lane

h_sd:
  X64
  EA
  ALIGNED 8, k_ades
  movzx edx, F_RT
  mov rsi, [rbp + r4k_t.regs + rdx*8]
  DX 1, .slow
.rsi:                                             ; rcx = pa: rsi goes there
  cmp rcx, [C(ram_fast)]
  jae .dev
.ram:
  mov rdx, [C(ram)]
  rorx rax, rsi, 32
  mov [rdx + rcx], rax
.stale:                                           ; (both words are in one page)
  STALE
.next:
  NEXT
.mark:
  call k_mark_stale
  add rcx, 4
  jmp h_sw.stale
.slow:
  mov edx, 1
  call k_dslow
  cmp rcx, [C(ram_fast)]
  jb .ram
.dev:                                             ; two words, the high one at pa
  push rcx
  push rcx                                        ; (16 bytes: the bus callback needs them aligned)
  mov rax, rsi
  shr rax, 32
  mov r9d, 0xf
  call k_st_dev
  pop rcx
  pop rcx
  add rcx, 4
  jmp h_sw.dev
h_scd:
  call k_x64
  mov dl, DXP(1, 8)
  call k_dx
  call k_sc
  cmp byte [C(mt)], 0
  je h_sd.rsi
  cmp rcx, [C(ram_fast)]
  jae h_sd.dev
  rorx r8, rsi, 32                                ; (2026-12-17) threads: as SC's
  mov rax, [C(ll_val)]
  mov rdx, [C(ram)]
  lock cmpxchg [rdx + rcx], r8
  je h_sd.stale
  jmp h_sc.fail
; SDL / SDR: the doubleword's guest bytes b..7 (SDL) or 0..b (SDR), as two words
h_sdl:
  call k_x64
  mov dl, DXP(1, 1)
  call k_dx
  call k_rt
  mov edx, esi
  and edx, 7                                      ; b
  mov r9d, 0xff
  shrx r9d, r9d, edx                              ; guest bytes b..7 as bits (7-b)..0 of a mask whose
  shl edx, 3                                      ; bit 7 is guest byte 0
  shrx rax, rax, rdx                              ; rt >> 8b
  jmp h_sdr.merge
h_sdr:
  call k_x64
  mov dl, DXP(1, 1)
  call k_dx
  call k_rt
  mov edx, esi
  not edx
  and edx, 7                                      ; 7 - b
  mov r9d, 0xff
  shlx r9d, r9d, edx
  movzx r9d, r9b
  shl edx, 3
  shlx rax, rax, rdx
;   a partial doubleword at rcx & ~7: rax = the data positioned as a doubleword value, r9d = the
; bytes stored: bit 7 - j = guest byte j.  As two words: the first gets mask bits 7:4, the one
; behind it bits 3:0, which are that word's host lanes already (lane 3 = the word's guest byte 0)
.merge:
  and rcx, ~7
  mov rsi, rcx
  push rax
  push r9
  shr rax, 32
  shr r9d, 4
  call k_sd_word
  pop r9
  pop rax
  lea rcx, [rsi + 4]
  and r9d, 0xf
  call k_sd_word
  jmp h_sd.next
k_sd_word:                                        ; one word of it: rcx = pa, eax = data, r9d = be (ZF: none)
  jz k_inram.bus
  call k_inram
  jnc k_st_dev
  call k_st_lanes
; k_stale: after a store to RAM at pa rcx (word aligned): the word's record is stale if its page is
; decoded. Clobbers rax, rdx
k_stale:
  STALE
  ret
.mark:
  jmp k_mark_stale

; CACHE (r4k.inc section 7): a CP0 instruction
h_cache:
  call k_cu0
  call k_ea
  movzx edx, F_RT
  call k_cache                                    ; (translation, the tag operations; rcx = pa)
  test eax, eax
  jnz k_exc
  cmp dword [C(cmode)], 0
  je h_sd.next
  mov r10, rcx                                    ; cache mode: the data side too
  movzx edx, F_RT
  call k_cache_op
  jmp h_sd.next

; ════════════════════════════════════════════════════════════════════════════════════════════════
;  COP0
; ════════════════════════════════════════════════════════════════════════════════════════════════

h_mfc0:
  UNLESS_OK kernel, k_cu0
  mov ecx, F_IMM
  call k_cp0_read
  cdqe
  jmp k_put
h_dmfc0:                                          ; (RI in 32-bit user / supervisor mode first,
  call k_x64                                      ; then CpU: manual A-61, table 5-13)
  call k_cu0
  mov ecx, F_IMM
  call k_cp0_read                                 ; (a register of 32 bits: zero-extended, r10k.inc 6)
  jmp k_put
h_dmtc0:
  call k_x64
  call k_cu0
  call k_rr
  jmp h_mtc0.write
h_mtc0:
  UNLESS_OK kernel, k_cu0
  call k_rr                                       ; rdx = GPR[rt]
  IF_R10K .write                                  ; (all 64 bits, where the register has them: r10k.inc 6;
  movsxd rdx, edx                                 ; the others take the low 32 themselves)
.write:
  mov ecx, F_IMM
  call k_cp0_write
  UNLESS_R3K k_next_check
  lea rax, [r15 + 1]                              ; the R3000: the next instruction isn't interrupted by it,
  cmp r14, rax                                    ; the one after may be (r3kcore.inc 3)
  cmova r14, rax
  jmp k_next_lookup
h_tlbr:
h_tlbwi:
h_tlbwr:
h_tlbp:
  UNLESS_OK kernel, k_cu0
  movzx ecx, byte [r12]
  call k_tlb_op
  jmp k_next_check
h_eret:
  UNLESS_OK kernel, k_cu0
  mov eax, [STATUS]
  UNLESS_R3K .eret
  mov ecx, eax                                    ; RFE: the stack of KU and IE popped, often in a JR's delay
  and eax, ~(R3C_SR_STACK >> 2)                   ; slot
  shr ecx, 2
  and ecx, R3C_SR_STACK >> 2
  or eax, ecx
  mov [STATUS], eax
  call k_status_changed
  cmp byte [C(int_req)], 0
  je k_next_lookup
  jmp k_next_check
.eret:
  mov dword [C(llbit)], 0
  test eax, R4K_SR_ERL
  jz .exl
  mov r13, [C0(R4K_C0_ERROREPC)]
  and eax, ~R4K_SR_ERL
  jmp .go
.exl:
  mov r13, [C0(R4K_C0_EPC)]
  and eax, ~R4K_SR_EXL
.go:
  mov [STATUS], eax
  call k_status_changed
  xor ebx, ebx                                    ; (no delay slot)
  cmp byte [C(int_req)], 0                        ; (2026-11-16: the check first only if an
  je k_fetch_slow                                 ; interrupt is due)
  xor r14d, r14d
  jmp k_fetch_slow
h_c0nop:
  call k_cu0
  jmp k_next

; COP2 / COP3 and their loads and stores: CpU without the CU bit, else nothing (the R10000: COP2 only,
; and RI)
h_copz:
  movzx ecx, F_RT                                 ; (the R3000's CFC0 too: rt = 0)
  call k_cuz
  test ecx, ecx
  jz .zero
  IF_R10K h_ri
.zero:
  xor eax, eax                                    ; (what the R3000's move from it reads: 0)
  jmp k_put

; ════════════════════════════════════════════════════════════════════════════════════════════════
;  COP1 moves, loads and stores (operations: r4kfpu.asm)
; ════════════════════════════════════════════════════════════════════════════════════════════════

; k_f32: rdx = the place of FPR edx's 32 bits: with Status.FR 8n in fpr[], without it 8(n & ~1) +
; 4(n & 1) (r4k.inc section 8).  k_f64: ... of its 64 bits: 8n, 8(n & ~1).  k_fs32, k_fs64: of the
; FPR in the immediate.  They clobber r10
k_fs32:
  mov edx, F_IMM
k_f32:
  mov r10d, edx
  and r10d, 1
  add edx, edx
  test dword [STATUS], R4K_SR_FR
  jnz .k
  sub edx, r10d
.k:
  lea rdx, [rbp + r4k_t.fpr + rdx*4]
  ret
k_fs64:
  mov edx, F_IMM
k_f64:
  test dword [STATUS], R4K_SR_FR
  jnz .k
  and edx, ~1
.k:
  lea rdx, [rbp + r4k_t.fpr + rdx*8]
  ret

h_mfc1:
  call k_cu1
  call k_fs32
  movsxd rax, dword [rdx]
  jmp k_put
h_dmfc1:                                          ; (CpU only: no RI in 32-bit mode, manual B-32; the
  call k_cu1                                      ; R10000: RI too)
  call k_x64f
  call k_fs64
  mov rax, [rdx]
  jmp k_put
h_cfc1:                                           ; (in line as h_ctc1)
  test dword [STATUS], R4K_SR_CU1
  jz .cpu1
  mov ecx, F_IMM
  xor eax, eax
  test ecx, ecx
  jz .fcr0
  cmp ecx, 31
  jne k_put
  call k_fcr31_in                                 ; (the JIT's Inexact first)
  jmp .put32
.cpu1:
  call k_cu1                                      ; (which raises it)
.fcr0:
  mov eax, [C(fcr0)]
.put32:
  cdqe
k_put:
  movzx ecx, F_DST
  mov [rbp + r4k_t.regs + rcx*8], rax
k_next:
  NEXT
h_lwxc1:
  call k_xea
  jmp h_lwc1.ea
h_lwc1:
  call k_fea
.ea:
  mov dl, DXP(0, 4)
  call k_dxa
  call k_ldw
  mov edx, esi
  call k_f32
; a single into the FPR's 32 bits at rdx.  The R10000 clears the FPR's high half when FR = 1
; (r10k/r10k.inc 8)
.eax:
  UNLESS_R10K .half
  test dword [STATUS], R4K_SR_FR
  jz .half
  mov dword [rdx + 4], 0
.half:
  mov [rdx], eax
  jmp k_next
h_mtc1:
  call k_cu1
  call k_rt
  call k_fs32
  jmp h_lwc1.eax
h_ldxc1:
  call k_xea
  jmp h_ldc1.ea
h_ldc1:
  call k_fea
.ea:
  mov dl, DXP(0, 8)
  call k_dxa
  call k_ldd
  shl rax, 32
  or rax, rdx
  mov edx, esi
  call k_f64
.rax:
  mov [rdx], rax
  jmp k_next
h_dmtc1:
  call k_cu1
  call k_x64f
  call k_rt
  call k_fs64
  jmp h_ldc1.rax
h_swxc1:
  call k_xea
  jmp h_swc1.ea
h_swc1:
  call k_fea
.ea:
  mov dl, DXP(1, 4)
  call k_dxa
  mov edx, esi
  call k_f32
  mov esi, [rdx]
  jmp h_sw.esi
h_sdxc1:
  call k_xea
  jmp h_sdc1.ea
h_sdc1:
  call k_fea
.ea:
  mov dl, DXP(1, 8)
  call k_dxa
  mov edx, esi
  call k_f64
  mov rsi, [rdx]
  jmp h_sd.rsi
h_fpux:
  call k_x4
  call k_cu1
  mov eax, [r12]
  call k_fpux
  jmp h_fpu.done
h_fpu:
  call k_cu1
  mov eax, [r12]                                  ; (k_fpu reads the record at r12)
  call k_fpu                                      ; eax = 0, or FPE
.done:
  test eax, eax
  jz k_next
  jmp k_exc

; ════════════════════════════════════════════════════════════════════════════════════════════════
;  MIPS IV (the R10000's: r10k/r10k.inc 8-10; on the two others the decoder makes none of these)
; ════════════════════════════════════════════════════════════════════════════════════════════════

; rd = rs if the condition holds: MOVZ, MOVN by rt, MOVF, MOVT by a condition of FCR31's
h_movz:
  call k_x4
  call k_rr
  test rdx, rdx
  jz k_put
  jmp k_next
h_movn:
  call k_x4
  call k_rr
  test rdx, rdx
  jnz k_put
  jmp k_next
h_movf:
  call k_x4
  call k_cu1
  call k_rr
  movzx ecx, F_RT
  cmp byte [C(fcc) + rcx - R4K_FCR31_C_BIT], 0
  je k_put
  jmp k_next
h_movt:
  call k_x4
  call k_cu1
  call k_rr
  movzx ecx, F_RT
  cmp byte [C(fcc) + rcx - R4K_FCR31_C_BIT], 0
  jne k_put
  jmp k_next
h_prefx:
  call k_x4
  call k_cu1
  jmp k_next
h_pref:
  call k_x4
  jmp k_next

h_fetch_exc:                                      ; (never decoded: a scratch record the fetch path made)
  mov eax, F_IMM
  mov r8, r13
  jmp k_exc

; ════════════════════════════════════════════════════════════════════════════════════════════════
;  The dispatch tables, which r4k_core makes
; ════════════════════════════════════════════════════════════════════════════════════════════════
[section .rdata]
%macro OPS 1-*.nolist
  %rep %0
    dw %1 - k_text
    %rotate 1
  %endrep
%endmacro
k_ops:                                            ; r4k.inc's operation ids, in order
  OPS h_ri, h_sll, h_srl, h_sra, h_sllv, h_srlv, h_srav, h_jr
  OPS h_jalr, h_syscall, h_break, h_sync, h_mfhi, h_mthi, h_mflo, h_mtlo
  OPS h_dsllv, h_dsrlv, h_dsrav, h_mult, h_multu, h_div, h_divu, h_dmult
  OPS h_dmultu, h_ddiv, h_ddivu, h_add, h_addu, h_sub, h_subu, h_and
  OPS h_or, h_xor, h_nor, h_slt, h_sltu, h_dadd, h_daddu, h_dsub
  OPS h_dsubu, h_movz, h_movn, h_tge, h_tgeu, h_tlt, h_tltu, h_teq
  OPS h_tne, h_dsll, h_dsrl, h_dsra, h_bltz, h_bgez, h_bltzl, h_bgezl
  OPS h_tgei, h_tgeiu, h_tlti, h_tltiu, h_teqi, h_tnei, h_bltzal, h_bgezal
  OPS h_bltzall, h_bgezall, h_j, h_jal, h_beq, h_bne, h_blez, h_bgtz
  OPS h_beql, h_bnel, h_blezl, h_bgtzl, h_addi, h_addiu, h_slti, h_sltiu
  OPS h_andi, h_ori, h_xori, h_lui, h_daddi, h_daddiu, h_lb, h_lh
  OPS h_lwl, h_lw, h_lbu, h_lhu, h_lwr, h_lwu, h_ldl, h_ldr
  OPS h_ld, h_ll, h_lld, h_sb, h_sh, h_swl, h_sw, h_swr
  OPS h_sdl, h_sdr, h_sd, h_sc, h_scd, h_cache, h_pref, h_mfc0
  OPS h_dmfc0, h_mtc0, h_dmtc0, h_bc0, h_tlbr, h_tlbwi, h_tlbwr, h_tlbp
  OPS h_eret, h_c0nop, h_mfc1, h_dmfc1, h_cfc1, h_mtc1, h_dmtc1, h_ctc1
  OPS h_bc1f, h_bc1t, h_bc1fl, h_bc1tl, h_fpu, h_fpux, h_movf, h_movt
  OPS h_prefx, h_lwxc1, h_ldxc1, h_swxc1, h_sdxc1, h_lwc1, h_ldc1, h_swc1
  OPS h_sdc1, h_copz, h_fetch_exc, h_stale, h_pageend
%if ($ - k_ops) != R4K_OP_COUNT * 2
  %error "k_ops doesn't match the operation ids"
%endif

[section .bss]
alignb 64
k_table:       resq R4K_OP_COUNT
k_table_end:
; while the fetch window is a ROM page: every instruction pays rom_lat first (STALE never happens
; there; PAGEEND undoes its cycle and isn't an instruction)
k_table_rom:   resq R4K_OP_COUNT
; debugging: while trace_left is nonzero every instruction goes through k_trace_insn first
k_table_trace: resq R4K_OP_COUNT
k_core:        resb 1                             ; R4K_CORE_*
__SECT__

;
; k_trace_insn - the instruction trace (r4k_t.trace_fn, trace_left): the system's function sees the
; pc, the instruction word and now, then the instruction runs from the window's own table.  When
; trace_left reaches 0, the loop goes back to that table.
;
k_trace_insn:                                     ; rax = the record, ecx = its op
  push rax
  push rcx
  sub rsp, 32
  ; the word: the decoded page's raw copy, or the scratch record's
  lea rdx, [C(scratch)]
  cmp r12, rdx
  jne .page
  mov r8d, [C(scratch_raw)]
  jmp .call
.page:
  mov rax, r12
  sub rax, [C(win_rec)]
  shr rax, 1                                      ; the word's offset in the page
  mov rdx, [C(win_rec)]
  mov r8d, [rdx - R4K_PG_REC + R4K_PG_RAW + rax]
.call:
  mov rcx, rbp
  mov rdx, r13
  mov r9, r15
  call [C(trace_fn)]
  add rsp, 32
  pop rcx
  pop rax
  dec qword [C(trace_left)]
  jnz .go
  mov rdi, [C(table)]                             ; the trace is done
.go:
  mov rdx, [C(table)]
  jmp [rdx + rcx*8]

k_rom_insn:                                       ; rax = the record, ecx = its op
  mov rdx, [C(rom_lat)]
  add r15, rdx
  add [C(stat_lat)], rdx
  lea rdx, [k_table]
  jmp [rdx + rcx*8]

; ════════════════════════════════════════════════════════════════════════════════════════════════
;  API
; ════════════════════════════════════════════════════════════════════════════════════════════════

;
; void r4k_core(u32 core) - which CPU this is, R4K_CORE_*: once, before everything else here.  It
; makes the tables of the decoder and the ones above; the numbers are each CPU's own (kc_set).
;
r4k_core:
  push rsi
  push rdi
  mov [k_core], cl
  call k_dec_core
  lea rsi, [k_ops]
  lea rdi, [k_table]
  lea rdx, [k_text]
  mov ecx, R4K_OP_COUNT
.op:
  movzx eax, word [rsi]
  add rsi, 2
  add rax, rdx
  stosq
  loop .op
  lea rax, [k_rom_insn]
  call .all
  lea rax, [k_trace_insn]
  call .all
  pop rdi
  pop rsi
  ret
.all:                                             ; the table at rdi: rax for every operation but two
  mov ecx, R4K_OP_COUNT - 2
  rep stosq
  lea rsi, [k_table + 8*(R4K_OP_COUNT - 2)]
  movsq
  movsq
  ret
%if R4K_OP_STALE != R4K_OP_COUNT - 2 || R4K_OP_PAGEEND != R4K_OP_COUNT - 1
  %error "r4k_core"
%endif

;
; kc_set - this CPU's numbers (r4k.inc's r4k_t.c0w and .k), from the lists for its kind, which
; k_core says.
;   rbp = the CPU; clobbers rax, rcx, rsi, rdi
;
kc_set:
  mov al, [k_core]
  mov [C(core)], al
  lea rdi, [C(c0w)]
  mov ecx, (R4K_C0_REGS*8 + kc_t_size) / 4
  xor eax, eax
  rep stosd
  IF_R3K .r3k
  lea rsi, [kc_r4k]
  call .list
  IF_R10K .list                                   ; (its own come next: where it differs from the R4000)
  ret
.r3k:
  lea rsi, [kc_r3k]
.list:                                            ; an entry: how it is written << 6 | its slot
  lodsb
  movzx ecx, al
  shl ecx, 26                                     ; (the slot * 8 in bits 31:26, ...
  shr al, 6
  jz .byte
  dec al
  jz .sx
  dec al
  jz .zx
  lodsq
  jmp .put
.byte:
  xor eax, eax
  lodsb
  jmp .put
.sx:
  lodsd
  cdqe
  jmp .put
.zx:
  lodsd
.put:
  shr ecx, 23                                     ; ... now 8:3)
  mov [C(c0w) + rcx], rax
  cmp byte [rsi], 0xff
  jne .list
  inc rsi
  ret
%if r4k_t.k != r4k_t.c0w + 8*R4K_C0_REGS || R4K_C0_REGS + kc_t_size/8 > 63
  %error "kc_set"
%endif

[section .rdata]
; KC slot, value: the shortest way that says it
%macro KC 2.nolist
  %assign %%v %2
  %if %%v >= 0 && %%v < 0x100
    db %1, %%v
  %elif %%v >= -0x80000000 && %%v < 0x80000000
    db 0x40 | %1
    dd %%v
  %elif %%v >= 0 && %%v <= 0xffffffff
    db 0x80 | %1
    dd %%v
  %else
    db 0xc0 | %1
    dq %%v
  %endif
%endmacro
%define KK(x) (R4K_C0_REGS + kc_t. %+ x / 8)
KC_VPN2_R4K   equ (3 << 62) | ((1 << R4K_VA_BITS) - (1 << 13))
KC_VPN2_R10K  equ (3 << 62) | ((1 << R10K_VA_BITS) - (1 << 13))

kc_r4k:
  ; what software writes, by register (section 6)
  KC R4K_C0_INDEX, R4K_INDEX_WMASK
  KC R4K_C0_ENTRYLO0, R4K_ENTRYLO_WMASK
  KC R4K_C0_ENTRYLO1, R4K_ENTRYLO_WMASK
  KC R4K_C0_CONTEXT, R4K_CONTEXT_WMASK            ; (BadVPN2 stays, and XContext's and R)
  KC R4K_C0_PAGEMASK, R4K_PAGEMASK_WMASK
  KC R4K_C0_WIRED, R4K_WIRED_WMASK
  KC R4K_C0_COUNT, 0xffffffff
  KC R4K_C0_ENTRYHI, KC_VPN2_R4K | 0xff
  KC R4K_C0_COMPARE, 0xffffffff
  KC R4K_C0_STATUS, R4K_SR_WMASK                  ; (TS stays; on the R10000 it is software's to clear)
  KC R4K_C0_CAUSE, R4K_CAUSE_SW
  KC R4K_C0_EPC, -1
  KC R4K_C0_CONFIG, R4K_CONFIG_WMASK
  KC R4K_C0_LLADDR, 0xffffffff
  KC R4K_C0_WATCHLO, R4K_WATCHLO_WMASK
  KC R4K_C0_WATCHHI, R4K_WATCHHI_WMASK
  KC R4K_C0_XCONTEXT, R4K_XCONTEXT_WMASK
  KC R4K_C0_ECC, R4K_ECC_WMASK
  KC R4K_C0_TAGLO, 0xffffffff
  KC R4K_C0_TAGHI, 0xffffffff
  KC R4K_C0_ERROREPC, -1
  ; the numbers (kc_t)
  KC KK(vpn2), KC_VPN2_R4K
  KC KK(asid), 0xff
  KC KK(tlbn), R4K_TLB_ENTRIES
  KC KK(cached), 0xfbfbfbfb                       ; (all but 2)
  KC KK(xkend), 0xc00000ff80000000
  KC KK(paend), 1 << R4K_PA_BITS
  KC KK(ien), R4K_SR_IE | R4K_SR_EXL | R4K_SR_ERL | (R4K_SR_EXL | R4K_SR_BEV) << 32 ; (.heavy)
  KC KK(c0r), -1
  KC KK(ctxva), R4K_CONTEXT_BADVPN2
  KC KK(xcva), (1 << (R4K_VA_BITS - 7)) - 16
  KC KK(xcr), R4K_VA_BITS - 9
  KC KK(bev), 0xffffffffbfc00200
  KC KK(fcr31), R4K_FCR31_WMASK
  KC KK(fpops), 0xffff00330000ffff
  db 0xff
  ; the R10000's
  KC R4K_C0_ENTRYLO0, R10K_ENTRYLO_WMASK
  KC R4K_C0_ENTRYLO1, R10K_ENTRYLO_WMASK
  KC R4K_C0_ENTRYHI, KC_VPN2_R10K | 0xff
  KC R4K_C0_STATUS, R10K_SR_WMASK
  KC R4K_C0_CONFIG, R10K_CONFIG_WMASK
  KC R4K_C0_WATCHHI, R10K_WATCHHI_WMASK
  KC R4K_C0_XCONTEXT, R10K_XCONTEXT_WMASK
  KC R4K_C0_FRAMEMASK, R4K_FRAMEMASK_WMASK
  KC R4K_C0_DIAG, R4K_DIAG_WMASK                  ; (what software has written: no branch is predicted here)
  KC R4K_C0_ECC, R10K_ECC_WMASK
  KC R4K_C0_PERF, R4K_PERFCTL_WMASK
  KC R4K_C0_PERF + 1, 0xffffffff
  KC R4K_C0_PERF + 2, R4K_PERFCTL_WMASK
  KC R4K_C0_PERF + 3, 0xffffffff
  KC KK(vpn2), KC_VPN2_R10K
  KC KK(dead), R4K_TLB_DEAD
  KC KK(tlbn), R10K_TLB_ENTRIES
  KC KK(cached), 0x7b7b7b7b                       ; (all but 2 and 7)
  KC KK(xkend), 0xc0000fff00000000
  KC KK(paend), 1 << R10K_PA_BITS
  KC KK(xcva), (1 << (R10K_VA_BITS - 7)) - 16
  KC KK(xcr), R10K_VA_BITS - 9
  KC KK(fcr31), R10K_FCR31_WMASK
  KC KK(fpops), 0xffff0033006effff
  db 0xff
kc_r3k:
  KC R4K_C0_INDEX, R3C_INDEX_WMASK
  KC R4K_C0_ENTRYLO0, R3C_ENTRYLO_WMASK
  KC R4K_C0_CONTEXT, R3C_CONTEXT_WMASK
  KC R4K_C0_ENTRYHI, R3C_VPN2_MASK | R3C_TLB_ASID
  KC R4K_C0_STATUS, R3C_SR_WMASK & ~R3C_SR_PE     ; (PE: k_cp0_write)
  KC R4K_C0_CAUSE, R4K_CAUSE_SW
  KC KK(vpn2), R3C_VPN2_MASK
  KC KK(asid), R3C_TLB_ASID
  KC KK(tlbn), R3C_TLB_ENTRIES
  KC KK(ixsh), R3C_INDEX_SHIFT
  KC KK(cached), 0xfbfbfbfb
  KC KK(ien), R3C_SR_IEC | (R4K_SR_BEV | R3C_SR_ISC) << 32
  KC KK(c0r), 0xf517                              ; 0, 1, 2, 4, 8, 10, 12-15
  KC KK(ctxva), R3C_CONTEXT_BADVPN2
  KC KK(bev), 0xffffffffbfc00100
  KC KK(fcr31), R3C_FCR31_WMASK
  KC KK(fpops), 0xffff0013000000ef
  db 0xff
__SECT__

;
; void r4k_reset(r4k_t *cpu) - cold reset (r4k.inc section 5).
;
r4k_reset:
  push rbp
  push rsi
  push rdi
  mov rbp, rcx
  call kc_set
  ; the architectural state: registers, CP0, TLB, FPU, the data translation cache
  lea rdi, [C(regs)]
  mov ecx, 40 + 2
  xor eax, eax
  rep stosq
  lea rdi, [C(cp0)]
  mov ecx, R4K_C0_REGS
  rep stosq
  lea rdi, [C(tlb_vm)]                            ; (and lo0, lo1, mask, kept_gen, kept_idx)
  mov ecx, (r4k_t.kept_idx + 8 - r4k_t.tlb_vm) / 8
  rep stosq
  lea rdi, [C(tlb_hi)]                            ; (on the R10000 none matches anything: k_tlb_clash's rule
  mov ecx, R4K_TLB_MAX                            ; from here on)
  mov eax, [K(dead)]
  rep stosq
  xor eax, eax
  call k_tlb_vm_all                               ; (the zeroed entries' match masks)
  call k_kept_empty
  lea rdi, [C(fpr)]
  mov ecx, 32
  rep stosq
  mov dword [C(fcr31)], 0
  mov dword [C(llbit)], 0
  mov dword [C(timer_ip)], 0
  mov rax, [C(now)]
  mov [C(count_base)], rax
  mov [C(random_epoch)], rax
  mov qword [C(count_src)], 0                     ; (Count on now again: r4k_count_src)
  mov qword [C(count_seen)], 0
  UNLESS_R3K .caches
  dec qword [C(random_epoch)]                     ; (the caches are the board's; Random: k_random's 63 at the
  mov qword [C0(R4K_C0_WIRED)], R3C_RANDOM_LOW    ; first instruction, down to 8, "Wired")
  mov [C(wbuf_last)], rax
  jmp .cp0
.caches:
  ; the cache tags
  mov rdi, [C(tag_i)]
  mov ecx, [C(size_i)]
  call .tags
  mov rdi, [C(tag_d)]
  mov ecx, [C(size_d)]
  call .tags
  mov rdi, [C(tag_s)]
  mov ecx, [C(size_s)]
  call .tags
.cp0:
  ; CP0 reset values
  mov eax, [C(prid)]
  mov [C0(R4K_C0_PRID)], rax
  mov eax, [C(config)]
  mov [C0(R4K_C0_CONFIG)], rax
  mov eax, R4K_SR_BEV
  IF_R3K .status
  or eax, R4K_SR_ERL
.status:
  mov [C0(R4K_C0_STATUS)], rax
  mov rax, R4K_VEC_RESET
  mov [C(pc)], rax
  mov dword [C(ds)], 0
  mov qword [C(dprobe)], R4K_DTLB_NOPROBE
  mov dword [C(post_n)], 0
  cmp qword [C(post_fn)], 0                       ; (no posted stores)
  jne .posts
  mov rax, R4K_POST_NONE
  mov [C(post_pa)], rax
.posts:
  lea rax, [k_table]
  mov [C(table)], rax
  mov rax, [C(ram_size)]
  mov [C(ram_fast)], rax
  mov ecx, 1 << 29                                ; kseg0 / kseg1 inline below kseg_lim, RAM below
  cmp qword [C(io_len)], 0                        ; ram_kseg (r4k.inc 4)
  je .klim
  cmp rcx, [C(io_lo)]
  cmova rcx, [C(io_lo)]
.klim:
  mov [C(kseg_lim)], rcx
  cmp rax, rcx
  cmova rax, rcx
  mov [C(ram_kseg)], rax
  mov dword [C(cmode)], 0
  mov dword [C(kernel)], 0xffffffff               ; (anything: k_status_changed sets them)
  push r15
  mov r15, [C(now)]
  call k_status_changed
  call k_cause_ip
  call k_timer_set_reset
  call k_intreq
  call k_dtlb_flush
  pop r15
  pop rdi
  pop rsi
  pop rbp
  ret
.tags:                                            ; zero ecx bytes' worth of tags at rdi (if any)
  test rdi, rdi
  jz .t0
  shr ecx, 4                                      ; (at most one u32 per 16-byte line; the R10000's u64s
                                                  ; of 32 bytes and more are inside that, and so is some
                                                  ; of the data behind them)
  xor eax, eax
  rep stosd
.t0:
  ret

;
; void r4k_stop(r4k_t *cpu) - from a callback: the run ends at the next check.
;
r4k_stop:
  mov byte [rcx + r4k_t.stopreq], 1
  ret

;
; void r4k_set_pins(r4k_t *cpu, u32 pins) - the interrupt register (bits 5:0 = Cause.IP7:2).
;   preserves everything but rax, rcx, rdx and the flags
;
r4k_set_pins:
  push rbp
  mov rbp, rcx
  and edx, 0x3f
  mov [C(int_pins)], edx
  call k_cause_ip
  call k_intreq
  pop rbp
  ret

;
; void r4k_poke_cop0(r4k_t *cpu, u32 reg, u64 value) - a loader's or debugger's write, unmasked.
;
r4k_poke_cop0:
  push rbp
  push r15
  mov rbp, rcx
  mov r15, [C(now)]
  and edx, 31
  cmp edx, R4K_C0_COUNT
  jne .nc
  mov rax, r15                                    ; Count: base so that the next instruction
  mov rcx, [C(count_src)]                         ; (t = now) reads the value, on the clock it
  test rcx, rcx                                   ; is on
  jz .pc
  mov rax, [rcx]
.pc:
  sub rax, r8
  mov [C(count_base)], rax
.nc:
  mov [C(cp0) + rdx*8], r8
  call k_status_changed
  call k_cause_ip
  call k_timer_set_reset
  call k_intreq
  call k_dtlb_flush
  pop r15
  pop rbp
  ret

;
; void r4k_count_src(r4k_t *cpu, u64 *src) - between runs: Count on the system's clock *src from
; here (0: on now again), keeping the value it has; the timer's match placed again (r4k.inc
; section 6).
;
r4k_count_src:
  push rbp
  push r15
  mov rbp, rcx
  mov r15, [C(now)]
  mov rax, r15                                    ; Count now, on the clock it is on
  mov rcx, [C(count_src)]
  test rcx, rcx
  jz .old
  mov rax, [rcx]
.old:
  sub rax, [C(count_base)]
  mov eax, eax
  mov rcx, r15                                    ; the same value on the new one
  test rdx, rdx
  jz .new
  mov rcx, [rdx]
.new:
  sub rcx, rax
  mov [C(count_base)], rcx
  mov [C(count_src)], rdx
  call k_timer_set_reset
  pop r15
  pop rbp
  ret
