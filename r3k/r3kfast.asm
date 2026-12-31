;
; r3kfast.asm - the fast core of the R3000 boards, as the system sees it (r3k.inc section 14)
;
; ═══════════════════════════════════════════════════════════════════════════════════════════════
;  The core proper (r4k/*.asm; r3kcore.inc says what is the R3000's there) runs an r4k_t.  The
;  system knows its CPUs as r3k_t's, whichever core runs them: it reads and writes their fields
;  between runs and in its bus callbacks, and gives them their pins with r3k_set_pins.  This module
;  stands between the two, with the entry points r3k_fx_*.  r3k.inc 14 says what each does.
;
;  The memory that r3k_fx_ctx gets starts with an fx_ctx_t, the part of it that a system uses.  Behind it are
;  the CPUs' r4k_t's, their exit counts, and the core's own context (r4k_ctx_t: r3k_fx_core) with its decoded
;  pages.
;
;  Several CPUs on one thread.  What the core changes in its context it changes for the CPU that runs: a
;  full arena empties that CPU's translation cache, a page decoded takes that CPU's store keys for it.
;  The others hear of it as they do with threads: r3k_fx_run moves the context's gen or pgen when a run
;  has decoded or dropped pages, and every CPU has its r4k_sync before each run.
;
;  The bus callbacks of the core are fx_bus_read and fx_bus_write.  They give the r3k_t what a callback may
;  look at (now, mem_pc, Status, bus_ifetch), call the system's, and take what it did: pins, r3k_stop (which
;  zeroes r3k_t.end), fx_partial.
; ═══════════════════════════════════════════════════════════════════════════════════════════════
;

%include "r3k.inc"
%include "r4k.inc"
%include "hostcpu.inc"
%include "short.inc"                              ; (sys/: shorter instructions)

default rel
bits 64

global r3k_fx_ctx, r3k_fx_jit, r3k_fx_soft, r3k_fx_rom, r3k_fx_init, r3k_fx_run, r3k_fx_in, r3k_fx_tlb
global r3k_fx_settle
global r3k_fx_written, r3k_fx_watched, r3k_fx_threads, r3k_fx_flush, r3k_fx_stats, r3k_fx_core

extern r3k_run                                    ; (the accurate core: r3k_fx_settle)
extern r4k_ctx_init, r4k_attach, r4k_rom, r4k_written, r4k_threads, r4k_sync, r4k_flush, r4k_jit
extern r4k_core, r4k_reset, r4k_run, r4k_set_pins, r4k_poke_cop0
extern k_xlate, k_tlb_wr_missed, k_tlb_vm_all

; the context's parts
FX_CPU_BYTES  equ (r4k_t_size + 63) & ~63
FX_CPUS       equ (fx_ctx_t_size + 63) & ~63                       ; the r4k_t's
FX_EXITS      equ FX_CPUS + FX_MAXCPU * FX_CPU_BYTES               ; 256 qwords each (r4k_t.exitop)
FX_CORE       equ FX_EXITS + FX_MAXCPU * 256 * 8                   ; the r4k_ctx_t
FX_GRACE      equ 1000                            ; r3k_fx_watched's wait for a CPU, in PAUSEs (some 15 us; a
                                                  ; run of 4000 cycles takes 2 to 10)

%if FX_CORE + r4k_ctx_t_size + 4 * R4K_PG_BYTES > R3K_FX_MIN_BYTES
  %error "R3K_FX_MIN_BYTES is too small"
%endif
%if R4K_CODE_DECODED != FXC_CODE || R4K_CODE_WATCH != FXC_WATCH
  %error "code[]'s bits aren't the fast core's"
%endif
%if R4K_DS_SLOT != 1 || R4K_DS_TAKEN != 3
  %error "r4k_t.ds isn't r3k_t.fx_ds"
%endif

%define C(x) rbp + r4k_t. %+ x
%define C0(n) rbp + r4k_t.cp0 + 8*(n)

R4K_MODE_KERNEL equ 0x01000001                                     ; kernel, xmode, mode, x64ok

section .text

; ═══════════════════════════════════════════════════════════════════════════════════════════════
;  Set-up
; ═══════════════════════════════════════════════════════════════════════════════════════════════

r3k_fx_ctx:
  push rbx
  push rsi
  sub rsp, 40
  mov rbx, rcx
  mov rsi, rdx
  mov [rbx + fx_ctx_t.ram_size], r8d
  mov rax, r8
  shr rax, 12
  mov [rbx + fx_ctx_t.npages], rax
  mov ecx, R4K_CORE_R3000
  call r4k_core
  lea rcx, [rbx + FX_CORE]
  lea rdx, [rsi - FX_CORE]
  mov r8d, [rbx + fx_ctx_t.ram_size]
  call r4k_ctx_init
  lea rdx, [rbx + FX_CORE]
  mov rax, [rdx + r4k_ctx_t.code]
  mov [rbx + fx_ctx_t.code], rax
  mov rax, [rdx + r4k_ctx_t.pages]
  mov [rbx + fx_ctx_t.pages], rax
  lea rax, [fx_store_watched]
  mov [rdx + r4k_ctx_t.watch_fn], rax
  lea rax, [fx_page]
  mov [rdx + r4k_ctx_t.page_fn], rax
  add rsp, 40
  pop rsi
  pop rbx
  ret

r3k_fx_jit:
  push rbx
  push rsi
  sub rsp, 40
  mov rbx, rcx
  mov esi, r9d
  mov [rbx + fx_ctx_t.jit], rdx
  mov [rbx + fx_ctx_t.jit_hot], r9d
  add rcx, FX_CORE
  call r4k_jit
  lea rdx, [rbx + FX_CPUS]                        ; the CPUs attached so far
  mov ecx, [rbx + fx_ctx_t.ncpu]
.cpu:
  dec ecx
  js .done
  mov [rdx + r4k_t.jhot], esi
  add rdx, FX_CPU_BYTES
  jmp .cpu
.done:
  add rsp, 40
  pop rsi
  pop rbx
  ret

r3k_fx_soft:
  mov edx, edx
  mov [rcx + FX_CORE + r4k_ctx_t.jit_soft], rdx
  ret

r3k_fx_rom:
  mov r8d, r8d
  mov r9d, r9d
  add rcx, FX_CORE
  jmp r4k_rom

r3k_fx_threads:
  push rbx
  push rsi
  sub rsp, 40
  mov rbx, rcx
  mov esi, edx
  call r3k_fx_flush                               ; (blocks made with one thread don't know of others)
  mov [rbx + fx_ctx_t.mt], esi
  lea rcx, [rbx + FX_CORE]
  mov edx, esi
  call r4k_threads
  add rsp, 40
  pop rsi
  pop rbx
  ret

r3k_fx_flush:
  mov dword [rcx + fx_ctx_t.flush_req], 0
  add rcx, FX_CORE
  jmp r4k_flush

r3k_fx_core:
  lea rax, [rcx + FX_CORE]
  ret

; (r4k_ctx_t.page_fn: rcx = the core's context, rdx = the page, r8d = the pc)
fx_page:
  sub rcx, FX_CORE
  mov rax, [rcx + fx_ctx_t.page_fn]
  test rax, rax
  jz .none
  jmp rax
.none:
  ret

;
; void r3k_fx_watched(void *ctx) - every CPU's r4k_sync takes its store keys for the page away (r4k.inc 11,
; wkey), once gen has moved.  With threads a CPU may be in a run that began before: the wait for it is
; FX_GRACE at most.
;
r3k_fx_watched:
  cmp dword [rcx + fx_ctx_t.ncpu], 1              ; (one CPU: its own stores don't wake it, and it stops
  je .done                                        ; watching when it wakes)
.lock:
  mov eax, 1                                      ; gen moves under the context's lock (r4kdec.asm k_page)
  xchg eax, [rcx + FX_CORE + r4k_ctx_t.lock]
  test eax, eax
  jz .locked
.spin:
  pause
  cmp dword [rcx + FX_CORE + r4k_ctx_t.lock], 0
  jne .spin
  jmp .lock
.locked:
  mov rax, [rcx + FX_CORE + r4k_ctx_t.gen]
  inc rax
  mov [rcx + FX_CORE + r4k_ctx_t.gen], rax
  mov dword [rcx + FX_CORE + r4k_ctx_t.lock], 0
  cmp dword [rcx + FX_CORE + r4k_ctx_t.mt], 0
  je .done
  mfence                                          ; (gen is out before running is read: r3k_fx_run has it the
  mov r8d, [rcx + fx_ctx_t.ncpu]                  ; other way about)
  lea rdx, [rcx + FX_CPUS]
.cpu:
  dec r8d
  js .done
  mov r9d, FX_GRACE
.wait:
  cmp dword [rdx + r4k_t.running], 0
  je .next
  cmp [rdx + r4k_t.ctx_gen], rax                  ; (it has begun one since: r4k_sync)
  jae .next
  pause
  dec r9d
  jnz .wait
.next:
  add rdx, FX_CPU_BYTES
  jmp .cpu
.done:
  ret

r3k_fx_stats:
  lea rdx, [rcx + FX_CORE]
  mov rax, [rdx + r4k_ctx_t.nflush]
  mov [rcx + fx_ctx_t.jit_nflush], rax            ; (the blocks go with the pages)
  mov rax, [rdx + r4k_ctx_t.jit_nblock]
  mov [rcx + fx_ctx_t.jit_nblock], rax
  mov rax, [rdx + r4k_ctx_t.jit_nnone]
  mov [rcx + fx_ctx_t.jit_nnone], rax
  xor eax, eax                                    ; every CPU's: the pages whose blocks were killed, the
  xor r9d, r9d                                    ; pages dropped as data
  lea rdx, [rcx + FX_CPUS]
  mov r8d, [rcx + fx_ctx_t.ncpu]
.cpu:
  dec r8d
  js .done
  add rax, [rdx + r4k_t.stat_kjkill]
  add r9d, [rdx + r4k_t.stat_pgdrop]
  mov r10, [rdx + r4k_t.stat_stale]
  mov r11, [rdx + r4k_t.owner]
  mov [r11 + r3k_t.fx_nstale], r10
  add rdx, FX_CPU_BYTES
  jmp .cpu
.done:
  mov [rcx + fx_ctx_t.ndrop], r9d
  mov r11, rax
  lea rdx, [rcx + FX_EXITS]                       ; the exits to the loop by operation (r4k_t.exitop):
  xor r9d, r9d                                    ; the CPUs' counts, added up in the context's (-z)
.op:
  xor eax, eax
  mov r10, rdx
  mov r8d, [rcx + fx_ctx_t.ncpu]
.sum:
  dec r8d
  js .put
  add rax, [r10 + r9*8]
  add r10, 256 * 8
  jmp .sum
.put:
  mov [rcx + FX_CORE + r4k_ctx_t.jit_exitop + r9*8], rax
  inc r9d
  cmp r9d, 256
  jb .op
  mov rax, r11
  ret

;
; int r3k_fx_settle(r3k_t *cpu) - step the accurate core until fetch_pc can be the fast core's next
; instruction: L_mem and L_wb empty (every older instruction is done), L_alu an instruction (not a bubble
; or a faulted fetch) that is not in a delay slot.  L_alu's instruction hasn't run.
; Returns the steps taken, or -1.
;
r3k_fx_settle:
  push rbx
  push rbp
  sub rsp, 40
  mov rbp, rcx
  xor ebx, ebx
.look:
  cmp byte [rbp + r3k_t.mem_op], R3K_MEM_NONE
  jne .step
  cmp byte [rbp + r3k_t.wb_kind], R3K_WB_NONE
  jne .step
  cmp byte [rbp + r3k_t.alu_pre], R3K_OP_EXC_FETCH
  jbe .step                                       ; a bubble or a faulted fetch
  cmp byte [rbp + r3k_t.alu_bd], 0
  jne .step
  mov eax, [rbp + r3k_t.alu_pc]
  mov [rbp + r3k_t.fetch_pc], eax
  mov dword [rbp + r3k_t.fx_ds], 0
  mov dword [rbp + r3k_t.fx_target], 0
  mov dword [rbp + r3k_t.if_page_va], 1
  mov rax, rbx
  jmp .out
.step:
  cmp rbx, FX_SETTLE_MAX
  jae .fail
  inc rbx
  mov rcx, rbp
  mov edx, 1
  call r3k_run
  jmp .look
.fail:
  mov rax, -1
.out:
  add rsp, 40
  pop rbp
  pop rbx
  ret

;
; void r3k_fx_init(r3k_t *cpu, void *ctx) - the CPU runs here from now on, from where its r3k_t stands:
; fetch_pc's instruction not in a delay slot.
;
r3k_fx_init:
  push rbx
  push rsi
  push rdi
  sub rsp, 48
  mov rbx, rcx
  mov rdi, rdx
  mov eax, [rdi + fx_ctx_t.ncpu]
  cmp eax, FX_MAXCPU
  jae .out
  inc dword [rdi + fx_ctx_t.ncpu]
  imul esi, eax, FX_CPU_BYTES
  lea rsi, [rdi + rsi + FX_CPUS]
  shl eax, 11
  lea r8, [rdi + rax + FX_EXITS]                  ; (its exit counts: below)
  push rdi
  mov rdi, rsi
  mov ecx, r4k_t_size / 8
  xor eax, eax
  rep stosq
  pop rdi
  mov [rbx + r3k_t.fx_ctx], rdi
  mov [rbx + r3k_t.fx_cpu], rsi
  mov eax, [rdi + fx_ctx_t.ram_size]
  mov [rbx + r3k_t.fx_ram_size], eax
  mov dword [rbx + r3k_t.fx_ds], 0
  mov dword [rbx + r3k_t.fx_target], 0
  mov dword [rbx + r3k_t.if_page_va], 1
  ; what the core is told before its reset
  mov [rsi + r4k_t.owner], rbx
  mov [rsi + r4k_t.ram_size], rax
  mov rax, [rbx + r3k_t.ram]
  mov [rsi + r4k_t.ram], rax
  mov eax, [rbx + r3k_t.prid]
  mov [rsi + r4k_t.prid], eax
  mov dword [rsi + r4k_t.config], 3               ; (kseg0 is cached: k_xlate looks there)
  mov eax, [rbx + r3k_t.fcr0]
  mov [rsi + r4k_t.fcr0], eax
  mov eax, [rbx + r3k_t.rd_lat]
  mov [rsi + r4k_t.io_lat], eax
  mov eax, [rbx + r3k_t.wr_lat]
  mov [rsi + r4k_t.wr_lat], eax
  mov rax, [rbx + r3k_t.icache]
  mov [rsi + r4k_t.r3_ic], rax
  mov eax, [rbx + r3k_t.icache_mask]
  mov [rsi + r4k_t.r3_icmask], eax
  mov rax, [rbx + r3k_t.dcache]
  mov [rsi + r4k_t.r3_dc], rax
  mov eax, [rbx + r3k_t.dcache_mask]
  mov [rsi + r4k_t.r3_dcmask], eax
  mov ecx, [rbx + r3k_t.fpint]                    ; FpInt's pin as a bit of Cause.IP
  xor eax, eax
  cmp ecx, 5
  ja .pin
  add ecx, 10
  bts eax, ecx
.pin:
  mov [rsi + r4k_t.fp_pin], eax
  mov [rsi + r4k_t.bus_ctx], rsi
  lea rax, [fx_bus_read]
  mov [rsi + r4k_t.bus_read], rax
  lea rax, [fx_bus_write]
  mov [rsi + r4k_t.bus_write], rax
  mov rax, [rbx + r3k_t.now]
  mov [rsi + r4k_t.now], rax
  mov [rsp + 32], r8
  mov rcx, rsi
  call r4k_reset
  mov rcx, rsi
  lea rdx, [rdi + FX_CORE]
  call r4k_attach
  mov rax, [rsp + 32]
  mov [rsi + r4k_t.exitop], rax
  mov eax, [rdi + fx_ctx_t.jit_hot]
  mov [rsi + r4k_t.jhot], eax
  mov rcx, rbx
  call r3k_fx_in
.out:
  add rsp, 48
  pop rdi
  pop rsi
  pop rbx
  ret

; ═══════════════════════════════════════════════════════════════════════════════════════════════
;  The state, there and back
; ═══════════════════════════════════════════════════════════════════════════════════════════════

;
; void r3k_fx_in(r3k_t *cpu) - registers, CP0, TLB, R3010, the clock, the write buffer.
;
r3k_fx_in:
  push rbx
  push rsi
  push rbp
  sub rsp, 32
  mov rbx, rcx
  mov rsi, [rbx + r3k_t.fx_cpu]
  %assign i 0
  %rep 8
    vpmovsxdq ymm0, [rbx + r3k_t.regs + 16*i]     ; (a register is kept sign-extended: r3kcore.inc 2)
    vmovdqu [rsi + r4k_t.regs + 32*i], ymm0
    %assign i i + 1
  %endrep
  vzeroupper
  movsxd rax, dword [rbx + r3k_t.hi]
  mov [rsi + r4k_t.hi], rax
  movsxd rax, dword [rbx + r3k_t.lo]
  mov [rsi + r4k_t.lo], rax
  ; the clock, where it stands
  mov rax, [rbx + r3k_t.now]
  mov [rsi + r4k_t.now], rax
  mov rax, [rbx + r3k_t.random_epoch]
  dec rax                                         ; (r3kcore.inc 4: Random counts its own cycle)
  mov [rsi + r4k_t.random_epoch], rax
  mov rax, [rbx + r3k_t.wbuf_last]
  mov [rsi + r4k_t.wbuf_last], rax
  movsxd rax, dword [rbx + r3k_t.fetch_pc]
  mov [rsi + r4k_t.pc], rax
  mov eax, [rbx + r3k_t.fx_ds]
  mov [rsi + r4k_t.ds], eax
  movsxd rax, dword [rbx + r3k_t.fx_target]
  mov [rsi + r4k_t.ds_target], rax
  ; CP0: the addresses sign-extended, the rest not (what MFC0 gives is, either way)
  %macro FX_CP0 2                                 ; register, the move
    %2, dword [rbx + r3k_t.cop0 + 4*%1]
    mov [rsi + r4k_t.cp0 + 8*%1], rax
  %endmacro
  FX_CP0 R3K_C0_INDEX, mov eax
  FX_CP0 R3K_C0_ENTRYLO, mov eax
  FX_CP0 R3K_C0_CONTEXT, movsxd rax
  FX_CP0 R3K_C0_BADVADDR, movsxd rax
  FX_CP0 R3K_C0_ENTRYHI, movsxd rax
  FX_CP0 R3K_C0_CAUSE, mov eax
  FX_CP0 R3K_C0_EPC, movsxd rax
  ; the TLB
  lea rbp, [rsi]
  xor ecx, ecx
.tlb:
  mov eax, [rbx + r3k_t.tlb_hi + rcx*4]
  and eax, ~0x3f
  movsxd rax, eax
  mov [C(tlb_hi) + rcx*8], rax
  mov qword [C(tlb_mask) + rcx*8], 0
  mov eax, [rbx + r3k_t.tlb_lo + rcx*4]
  mov [C(tlb_lo1) + rcx*8], rax                   ; (as the guest wrote it)
  R3K_LO_IN eax, edx
  mov [C(tlb_lo0) + rcx*8], rax
  inc ecx
  cmp ecx, R3C_TLB_ENTRIES
  jb .tlb
  call k_tlb_vm_all                               ; (clobbers rcx, rdx)
  ; the R3010: FGR n and n + 1 are fpr[n]'s halves
  xor ecx, ecx
.fgr:
  mov rax, [rbx + r3k_t.fgr + rcx*4]
  mov [rsi + r4k_t.fpr + rcx*8], rax
  mov qword [rsi + r4k_t.fpr + rcx*8 + 8], 0
  add ecx, 2
  cmp ecx, 32
  jb .fgr
  mov eax, [rbx + r3k_t.fcr31]
  mov [rsi + r4k_t.fcr31], eax
  mov eax, [rbx + r3k_t.fp_irq]
  mov [rsi + r4k_t.fp_irq], eax
  ; the books
  mov rax, [rbx + r3k_t.stat_instret]
  mov [rsi + r4k_t.stat_instret], rax
  mov rax, [rbx + r3k_t.stat_exc]
  mov [rsi + r4k_t.stat_exc], rax
  mov rax, [rbx + r3k_t.stat_stall]
  mov [rsi + r4k_t.stat_lat], rax
  ; the pins, then Status and everything that follows from it, the translation cache empty
  mov eax, [rbx + r3k_t.int_pins]
  shr eax, 10
  mov [rsi + r4k_t.int_pins], eax
  mov eax, [rbx + r3k_t.cpcond]
  mov [rsi + r4k_t.cpcond], eax
  mov rcx, rsi
  mov edx, R4K_C0_STATUS
  mov r8d, [rbx + r3k_t.cop0 + 4*R3K_C0_STATUS]
  call r4k_poke_cop0
  add rsp, 32
  pop rbp
  pop rsi
  pop rbx
  ret

;
; fx_out - the r4k_t's state to its r3k_t, but the TLB.
;   in: rbx = r3k_t *, rsi = r4k_t *     clobbers rax, ymm0
;
%macro FX_LOW8 2                                  ; the low halves of the eight quadwords at %2 to %1
    vmovups ymm0, [%2]
    vshufps ymm0, ymm0, [%2 + 32], 0x88
    vpermpd ymm0, ymm0, 0xD8
    vmovups [%1], ymm0
%endmacro
fx_out:
  %assign i 0
  %rep 4
    FX_LOW8 rbx + r3k_t.regs + 32*i, rsi + r4k_t.regs + 64*i
    %assign i i + 1
  %endrep
  %assign i 0
  %rep 2
    FX_LOW8 rbx + r3k_t.cop0 + 32*i, rsi + r4k_t.cp0 + 64*i
    %assign i i + 1
  %endrep
  %assign i 0
  %rep 4                                          ; (fpr[0], [2], [4] ...: two FGRs each)
    vmovupd ymm0, [rsi + r4k_t.fpr + 64*i]
    vunpcklpd ymm0, ymm0, [rsi + r4k_t.fpr + 64*i + 32]
    vpermpd ymm0, ymm0, 0xD8
    vmovupd [rbx + r3k_t.fgr + 32*i], ymm0
    %assign i i + 1
  %endrep
  vzeroupper
  mov dword [rbx + r3k_t.cop0 + 4*R4K_C0_WIRED], 0  ; (Random's lower end: the R3000 has no such register)
  mov eax, [rsi + r4k_t.hi]
  mov [rbx + r3k_t.hi], eax
  mov eax, [rsi + r4k_t.lo]
  mov [rbx + r3k_t.lo], eax
  mov eax, [rsi + r4k_t.fcr31]
  mov [rbx + r3k_t.fcr31], eax
  mov eax, [rsi + r4k_t.fp_irq]
  mov [rbx + r3k_t.fp_irq], eax
  mov rax, [rsi + r4k_t.now]
  mov [rbx + r3k_t.now], rax
  mov rax, [rsi + r4k_t.pc]
  mov [rbx + r3k_t.fetch_pc], eax
  mov eax, [rsi + r4k_t.ds]
  mov [rbx + r3k_t.fx_ds], eax
  mov rax, [rsi + r4k_t.ds_target]
  mov [rbx + r3k_t.fx_target], eax
  mov al, [rsi + r4k_t.int_req]
  mov [rbx + r3k_t.int_req], al
  mov rax, [rsi + r4k_t.wbuf_last]
  mov [rbx + r3k_t.wbuf_last], rax
  mov rax, [rsi + r4k_t.stat_instret]
  mov [rbx + r3k_t.stat_instret], rax
  mov rax, [rsi + r4k_t.stat_exc]
  mov [rbx + r3k_t.stat_exc], rax
  mov rax, [rsi + r4k_t.stat_lat]
  mov [rbx + r3k_t.stat_stall], rax
  ret

r3k_fx_tlb:
  mov rdx, [rcx + r3k_t.fx_cpu]
  xor r8d, r8d
.e:
  mov eax, [rdx + r4k_t.tlb_hi + r8*8]
  mov [rcx + r3k_t.tlb_hi + r8*4], eax
  mov eax, [rdx + r4k_t.tlb_lo1 + r8*8]
  mov [rcx + r3k_t.tlb_lo + r8*4], eax
  test eax, R3K_ENTRYLO_G
  mov eax, 0xffffffc0                             ; (the match mask: r3k.inc 11)
  mov r9d, R3K_PAGE_MASK
  cmovnz eax, r9d
  mov [rcx + r3k_t.tlb_mask + r8*4], eax
  inc r8d
  cmp r8d, R3C_TLB_ENTRIES
  jb .e
  ret

; ═══════════════════════════════════════════════════════════════════════════════════════════════
;  Running
; ═══════════════════════════════════════════════════════════════════════════════════════════════

r3k_fx_run:
  push rbx
  push rsi
  push rdi
  push r12
  push r13
  push r14
  push r15
  sub rsp, 32
  mov rbx, rcx                                    ; rbx = r3k_t, rsi = r4k_t, rdi = the context, r13 = the
  mov rsi, [rbx + r3k_t.fx_cpu]                   ; core's
  mov rdi, [rbx + r3k_t.fx_ctx]
  lea r13, [rdi + FX_CORE]
  mov r12, rdx
  ; what the system may have changed
  mov rax, [rbx + r3k_t.now]
  mov [rsi + r4k_t.now], rax
  mov qword [rbx + r3k_t.end], 1                  ; (r3k_stop zeroes it: fx_board)
  call fx_board
  cmp r12, 1
  sete [rsi + r4k_t.step]
  xor eax, eax                                    ; its refill handlers, done natively
  lea rcx, [fx_refill]
  cmp qword [rdi + fx_ctx_t.refill], 0
  cmovne rax, rcx
  mov [rsi + r4k_t.refill_lite], rax
  mov eax, [rdi + fx_ctx_t.late]
  mov [rsi + r4k_t.tlb_late], al
  mov eax, [rdi + fx_ctx_t.ieee]
  mov [rsi + r4k_t.fp_ieee], al
  mov eax, 1                                      ; (locked: running is out before r4k_sync reads gen)
  xchg eax, [rsi + r4k_t.running]
  ; what the other CPUs have done to the shared pages
  cmp dword [r13 + r4k_ctx_t.mt], 0
  jne .sync
  mov [r13 + r4k_ctx_t.cpu], rsi                  ; (one thread: the CPU that runs)
.sync:
  mov rcx, rsi
  call r4k_sync
  mov r14, [r13 + r4k_ctx_t.ndecode]
  mov r15, [r13 + r4k_ctx_t.nflush]
  add r15, [rsi + r4k_t.stat_pgdrop]
  mov rcx, rsi
  mov rdx, r12
  call r4k_run
  mov r12, rax
  mov dword [rsi + r4k_t.running], 0              ; (after all that it stored: x86 keeps the order)
  cmp dword [r13 + r4k_ctx_t.mt], 0
  jne .threads
  ; ... and what this one has: the others' r4k_sync.  Its own part the core has seen to
  mov rax, [r13 + r4k_ctx_t.nflush]
  add rax, [rsi + r4k_t.stat_pgdrop]
  cmp rax, r15
  je .pages
  mov rax, [r13 + r4k_ctx_t.pgen]
  inc rax
  mov [r13 + r4k_ctx_t.pgen], rax
  mov [rsi + r4k_t.ctx_pgen], rax
.pages:
  cmp r14, [r13 + r4k_ctx_t.ndecode]
  je .out
  mov rax, [r13 + r4k_ctx_t.gen]
  inc rax
  mov [r13 + r4k_ctx_t.gen], rax
  mov [rsi + r4k_t.ctx_gen], rax
  jmp .out
.threads:
  cmp dword [r13 + r4k_ctx_t.flush_req], 0
  je .out
  mov dword [rdi + fx_ctx_t.flush_req], 1         ; (the system's to do, with every CPU out: r3k_fx_flush)
.out:
  call fx_out
  mov rax, r12
  add rsp, 32
  pop r15
  pop r14
  pop r13
  pop r12
  pop rdi
  pop rsi
  pop rbx
  ret

;
; fx_board - what the system has done to the r3k_t since the CPU last looked: fx_partial, the pins, a stop.
;   in: rbx = r3k_t *, rsi = r4k_t *     keeps rax; clobbers rcx, rdx
;
fx_board:
  mov ecx, [rbx + r3k_t.fx_partial]
  mov [rsi + r4k_t.partial], ecx
  mov ecx, [rbx + r3k_t.cpcond]
  mov [rsi + r4k_t.cpcond], ecx
  cmp qword [rbx + r3k_t.end], 0
  je .stop
.pins:
  mov edx, [rbx + r3k_t.int_pins]
  shr edx, 10
  cmp edx, [rsi + r4k_t.int_pins]
  je .same
  push rax
  mov rcx, rsi
  call r4k_set_pins                               ; (clobbers rax, rcx, rdx)
  pop rax
.same:
  ret
.stop:
  mov byte [rsi + r4k_t.stopreq], 1
  jmp .pins

;
; int fx_bus_read(r4k_t *cpu, u64 pa, u32 nwords, u32 *dst), int fx_bus_write(r4k_t *cpu, u64 pa, u32 data,
; u32 be, u64 cycle) - the core's bus callbacks (r4k.inc 12): the system's, around them its view of the CPU.
;
%macro FX_VIEW 0
  push rbx
  push rsi
  mov rsi, rcx
  mov rbx, [rcx + r4k_t.owner]
  mov rax, [rsi + r4k_t.now]
  mov [rbx + r3k_t.now], rax
  mov rax, [rsi + r4k_t.pc]
  mov [rbx + r3k_t.mem_pc], eax
  mov eax, [rsi + r4k_t.cp0 + 8*R4K_C0_STATUS]
  mov [rbx + r3k_t.cop0 + 4*R3K_C0_STATUS], eax
%endmacro
fx_bus_read:
  FX_VIEW
  mov al, [rsi + r4k_t.bus_ifetch]
  mov [rbx + r3k_t.bus_ifetch], al
  sub rsp, 40
  mov rcx, [rbx + r3k_t.bus_ctx]
  call [rbx + r3k_t.bus_read]
  add rsp, 40
  call fx_board
  pop rsi
  pop rbx
  ret
fx_bus_write:
  FX_VIEW
  mov rax, [rsp + 16 + 40]                        ; the cycle: the fifth argument, passed on
  sub rsp, 40
  mov [rsp + 32], rax
  mov rcx, [rbx + r3k_t.bus_ctx]
  call [rbx + r3k_t.bus_write]
  add rsp, 40
  call fx_board
  pop rsi
  pop rbx
  ret

; ═══════════════════════════════════════════════════════════════════════════════════════════════
;  Memory written: watched lines (r3k.inc 14)
; ═══════════════════════════════════════════════════════════════════════════════════════════════

;
; fx_store_watched - r4k_ctx_t.watch_fn: a CPU has stored to the word at pa rcx, in a page with FXC_WATCH.
; If its line is listed its watchers join wake, and the system hears of it (wake_fn).
;   in: rcx = the pa, rdx = the core's context, r13 = the storing pc (or, from a block, its page)
;   keeps every register but rax and rdx (xmm0-xmm5 too); any stack alignment
;
fx_store_watched:
  sub rdx, FX_CORE
  push r9
  push r10
  mov r9d, ecx
  and r9d, ~15
  mov r10d, [rdx + fx_ctx_t.wn]
.line:
  test r10d, r10d
  jz .ret
  dec r10d
  cmp [rdx + fx_ctx_t.wlines + r10*4], r9d
  jne .line
  mov r9d, [rdx + fx_ctx_t.wmask + r10*4]         ; the CPUs watching it
  lock or [rdx + fx_ctx_t.wake], r9d              ; (other CPUs' threads take their bits)
  mov [rdx + fx_ctx_t.wake_pa], ecx
  mov [rdx + fx_ctx_t.wake_pc], r13d
  mov rax, [rdx + fx_ctx_t.wake_fn]
  test rax, rax
  jz .ret
  push rcx
  push r8
  push r11
  push rbp
  mov rbp, rsp
  and rsp, -16
  sub rsp, 32 + 96
  vmovdqu [rsp + 32], xmm0
  vmovdqu [rsp + 48], xmm1
  vmovdqu [rsp + 64], xmm2
  vmovdqu [rsp + 80], xmm3
  vmovdqu [rsp + 96], xmm4
  vmovdqu [rsp + 112], xmm5
  mov ecx, r9d
  call rax
  vmovdqu xmm0, [rsp + 32]
  vmovdqu xmm1, [rsp + 48]
  vmovdqu xmm2, [rsp + 64]
  vmovdqu xmm3, [rsp + 80]
  vmovdqu xmm4, [rsp + 96]
  vmovdqu xmm5, [rsp + 112]
  mov rsp, rbp
  pop rbp
  pop r11
  pop r8
  pop rcx
.ret:
  pop r10
  pop r9
  ret

;
; void r3k_fx_written(void *ctx, u64 pa, u64 bytes) - memory changed behind the CPUs: the watchers of a line
; in it wake, and its decoded words are decoded again.  Any stack alignment.
;   clobbers the Win64 volatile registers (wake_fn)
;
r3k_fx_written:
  test r8, r8
  jz .none
  push rbx
  push rsi
  mov rbx, rcx
  xor esi, esi                                    ; esi = the CPUs woken
  mov r10d, [rbx + fx_ctx_t.wn]
  test r10d, r10d
  jz .marks
  mfence                                          ; (the data in RAM before the list is read)
  lea r9, [rdx + r8]                              ; the end
  mov rax, rdx                                    ; a range in one page that isn't watched: no line of it is
  shr rax, 12
  lea rcx, [r9 - 1]
  shr rcx, 12
  cmp rax, rcx
  jne .line
  cmp rax, [rbx + fx_ctx_t.npages]
  jae .marks
  mov rcx, [rbx + fx_ctx_t.code]
  test byte [rcx + rax], FXC_WATCH
  jz .marks
.line:
  dec r10d
  js .marks
  mov eax, [rbx + fx_ctx_t.wlines + r10*4]
  cmp rax, r9
  jae .line
  lea rcx, [rax + 16]
  cmp rcx, rdx
  jbe .line
  mov ecx, [rbx + fx_ctx_t.wmask + r10*4]
  lock or [rbx + fx_ctx_t.wake], ecx
  or esi, ecx
  mov [rbx + fx_ctx_t.wake_pa], eax
  mov dword [rbx + fx_ctx_t.wake_pc], 0
  jmp .line
.marks:
  lea rcx, [rbx + FX_CORE]
  call r4k_written
  test esi, esi
  jz .done
  mov rax, [rbx + fx_ctx_t.wake_fn]
  test rax, rax
  jz .done
  mov ecx, esi
  push rbp
  mov rbp, rsp
  and rsp, -16
  sub rsp, 32
  call rax
  mov rsp, rbp
  pop rbp
.done:
  pop rsi
  pop rbx
.none:
  ret

; ═══════════════════════════════════════════════════════════════════════════════════════════════
;  UTLB refills the system knows, done natively
; ═══════════════════════════════════════════════════════════════════════════════════════════════

;
; fx_refill - r4k_t.refill_lite: a miss in kuseg refilled as the guest's own handler would refill it, when
; the vector holds one that the system lists (fx_ctx_t.refill; r3k.inc 14 says what such a handler does;
; IRIX's: sys/irixfix.asm, docs/irix-tlb.md).
;   Its load of the PTE at Context is the only thing in it that can fault: when that address doesn't
; translate (IRIX's double miss), or not to RAM, nothing is done here and the guest runs its handler.
; Otherwise: k0 = the PTE, EntryLo too, k1 = EPC, the entry that Random names at the TLBWR's cycle, Status
; pushed and popped (KUo, IEo = KUp, IEp), and r15 moved on by the handler's instructions.
;   SPEC's crafty comes here 14 million times in 4.3 seconds.  So all of a handler's words are
; compared at once, and each handler is one cache line (fx_refill_t; irix_refill is aligned to one).
; Across two lines the list cost crafty 64 ms and ammp 103 (MEASURED 2026-12-29; docs/tuning.md
; "Numbers and tables in the cache").
;   in:  rbp = r4k_t *; the exception's registers set (r4k.asm k_exc_regs: EPC, Cause, BadVAddr, EntryHi,
;        Context), Status not; edx = the vector's offset (not 0: not a miss in kuseg); r15 = the
;        cycle that the vector's first instruction would run in
;   out: eax = 0: done, r13 = EPC, edx = the entry written; eax not 0: nothing done
;   keeps rbx, rbp, rdi, r12, r14; clobbers rax, rcx, rdx, rsi, r8-r11, ymm0-ymm3
;
fx_refill:
  test edx, edx
  jnz .no
  mov rax, [C(ctx)]
  mov rdx, [C(ram)]                               ; (the vector is RAM at pa 0)
  mov rsi, [rax - FX_CORE + fx_ctx_t.refill]      ; the handlers
  vmovdqu ymm0, [rdx]
  vmovdqu xmm1, [rdx + 32]
.handler:
  mov ecx, [rsi + fx_refill_t.nwords]
  jrcxz .no                                       ; (no more)
%if FX_REFILL_WORDS != 12
  %error "as many words as are compared here"
%endif
  vpcmpeqd ymm2, ymm0, [rsi + fx_refill_t.words]
  vpcmpeqd xmm3, xmm1, [rsi + fx_refill_t.words + 32]
  vmovmskps eax, ymm2
  vmovmskps edx, xmm3
  shl edx, 8
  or eax, edx
  not eax
  bzhi eax, eax, ecx                              ; those among the first nwords that differ
  jz .found
  add rsi, fx_refill_t_size
  jmp .handler
.look:                                            ; the PTE: as a load in kernel mode finds it
  push qword [C(dprobe)]
  push qword [C(kernel)]
  mov dword [C(kernel)], R4K_MODE_KERNEL
  and qword [C(dprobe)], ~R4K_DPROBE_USER
  xor edx, edx
  call k_xlate                                    ; (keeps rsi, r8)
  pop rdx
  mov [C(kernel)], edx
  pop qword [C(dprobe)]
  test eax, eax
  jnz .nomap
  mov rdx, [C(ram)]
  cmp rcx, [C(ram_size)]
  jae .no
  mov eax, [rdx + rcx]
  jmp .pte
.nomap:                                           ; (the handler's own miss counts it, not this one)
  test eax, R4K_EXCF_REFILL
  jz .no
  dec qword [C(stat_tlbmiss)]
.no:
  vzeroupper
  or eax, -1
  ret
.found:                                           ; rsi = the handler
  vzeroupper
  mov r8, [C0(R4K_C0_CONTEXT)]                    ; the PTE's address (word aligned)
  rorx rcx, r8, 12 - R4K_DTLB_SHIFT               ; the translation cache, with kernel mode's key
  and ecx, (R4K_DTLB_N - 1) << R4K_DTLB_SHIFT
  mov edx, [C0(R4K_C0_ENTRYHI)]                   ; (below bit 12 it has the ASID alone)
  xor edx, r8d
  and edx, 4095
  xor rdx, r8
  cmp rdx, [C(dtlb) + rcx]
  jne .look
  mov rdx, [C(dtlb) + rcx + 16]                   ; (a key: RAM) host - va
  mov eax, [rdx + r8]
.pte:
  ; from here, what the exception, the handler and the RFE leave
  movsxd rcx, eax
  mov [C(regs) + 26*8], rcx                       ; k0
  and eax, R3C_ENTRYLO_WMASK
  mov [C0(R4K_C0_ENTRYLO0)], rax
  mov r13, [C0(R4K_C0_EPC)]
  mov [C(regs) + 27*8], r13                       ; k1
  mov eax, [C0(R4K_C0_STATUS)]
  mov edx, eax
  and eax, ~0x30
  and edx, 0x0c
  shl edx, 2
  or eax, edx
  mov [C0(R4K_C0_STATUS)], eax
  mov eax, [rsi + fx_refill_t.tlbwr]              ; (k_random reads r15 as from the TLBWR's own handler)
  add r15, rax
  call k_tlb_wr_missed                            ; eax = the entry (keeps rsi)
  mov edx, eax
  mov eax, [rsi + fx_refill_t.after]
  add r15, rax
  xor eax, eax
  ret
