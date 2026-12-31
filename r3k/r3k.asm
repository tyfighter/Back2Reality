;
; r3k.asm - cycle accurate R3000 model (one CPU per call)
;
; ════════════════════════════════════════════════════════════════════════════════════════════════
;  READ r3k.inc FIRST.  It specifies the model this file implements; the comments here explain
;  how the implementation maps onto it, not what the model is.
; ════════════════════════════════════════════════════════════════════════════════════════════════
;
;  Structure
;  ─────────
;
;  The five pipeline stages are written as the macros STAGE_WB, STAGE_MEM, STAGE_ALU, STAGE_RD
;  and STAGE_IF, expanded inline, in processing order, as the body of the run loop r3k_run.
;
;  Each stage macro lays out its fast path inline and falls through at the end; its slow paths
;  live out of line in the `.text$s` section (merged after .text by the linker, away from the hot
;  loop) and jump back to the stage's `done` label.  Labels are context-local (%$name: NASM's
;  %push/%pop), so every expansion has its own.
;
;      cycle:  WB    L_wb pending?  GPR commit inline; COP0 → slow
;              MEM   L_mem access?  jmp mem_table[op]: loads, stores, MTC0/MFC pass-through
;              ALU   interrupt?     → slow;  jmp alu_table[op]
;              RD    tag mismatch?  → slow (refill / uncached)
;              IF    outside the fetch window?  → slow (translate)
;              now += 1, loop while now < end
;
;  Stall cycles never iterate the loop: a slow path that stalls adds the stall length to the
;  cycle counter (r3k.inc section 4).
;
;  r3k_run also has a second loop, the fused loop (after the general one): the same stages
;  with the same effects for the common cases, with L_rd and L_alu in host registers and the
;  sequential fetch reduced to stepping an I-cache entry pointer.  It hands a cycle it can't
;  finish to the general loop at a stage boundary, and is re-entered at the end of any cycle
;  where its preconditions hold.  See "The fused loop" below.
;
;  Register assignment while a stage runs (all loop-carried state is in Win64 non-volatile
;  registers so the bus callbacks preserve it for free):
;
;      rbp   r3k_t * + R3K_MID    the CPU (C(field))
;      r15   now                  current cycle
;      r14   end                  stop when now reaches it (reloaded after every callback, which
;                                 may have called r3k_stop)
;      r13d  fetch_pc             what IF fetches this cycle
;      rsp   16-byte aligned
;
;  ALU dispatch contract: every handler is entered with
;      ecx = op, esi = regs[rs], edi = regs[rt], edx = dst index, ebx = imm
;  and leaves by jumping to the stage's done label (directly or through the wr/nowr tails) after
;  writing L_mem - at least the mem_op/mem_dst/mem_early/mem_bd dword ("mem_ctl").  rax, rcx,
;  rdx, rbx, rsi, rdi, r8-r11 are free.
;
;  Volatile vs. callbacks: slow paths that call into the system (bus_read / bus_write) lose
;  rax, rcx, rdx, r8-r11 and must reload what they need afterwards.
;

%include "r3k.inc"
%include "hostcpu.inc"
%include "short.inc"                              ; (sys/: shorter instructions)
%include "ptrs.inc"                               ; (sys/: ADDRS, NUMS)

default rel
bits 64

extern r3k_predecode

global r3k_run
global r3k_reset
global r3k_stop
global r3k_set_pins
global r3k_flush_caches
global r3k_clear_tlb
global r3k_poke_cop0
global r3k_wgrant, r3k_wrevoke, r3k_wrevoke_all
global r3k_be_mask
global r3k_fused, r3k_fpu_op                     ; (only so that profilers see them as functions)
global r3k_tlb_find                              ; (sys/fxidle.asm: rbp as here)

; Short names for state fields.  `C(x)` is the address of field x of the CPU: rbp is R3K_MID bytes
; into its r3k_t (r3k.inc).
%define C(x) rbp + r3k_t. %+ x - R3K_MID

; COP0 register cells.
%define C0(n) rbp + r3k_t.cop0 + 4*(n) - R3K_MID
%define STATUS   C0(R3K_C0_STATUS)
%define CAUSE    C0(R3K_C0_CAUSE)

; A bubble in predecoded form: op 0, dst = sink.
R3K_PRE_BUBBLE    equ (R3K_REG_SINK << 24) | R3K_OP_BUBBLE
; mem_ctl dword for an instruction that neither accesses memory nor writes a register.
MEMCTL_NONE       equ (R3K_REG_SINK << 16)

; Data segment tables (r3k_t.dseg_kind), byte i = kind of va[31:29] = i.
DSEG_KERNEL       equ 0x0202010002020202     ; kuseg mapped, kseg0 cached, kseg1 uncached, kseg2 mapped
DSEG_USER         equ 0x0303030302020202     ; kuseg mapped, everything else is an address error

; ── stall accounting ────────────────────────────────────────────────────────────────────────────
; STALL reg64: the run cycle in progress completes `reg` cycles later.
%macro STALL 1
  add r15, %1
  add [C(stat_stall)], %1
%endmacro

; ── instruction streaming ─────────────────────────────────────────────────────────────────────
; STREAM_STOP: a stop event (r3k.inc section 4).  If a stream is active, the core first refills
; the rest of the block: stall until its end.  Preserves every register but the flags.
%macro STREAM_STOP 0
  cmp r15, [C(strm_end)]
  jae %%none
  call r3k_stream_stop
%%none:
%endmacro

; ── callbacks ───────────────────────────────────────────────────────────────────────────────────
; Callbacks see a consistent `now`, may call r3k_stop (which zeroes `end`), and preserve the
; non-volatile registers.  The caller is somewhere inside a `call`ed slow-path routine, so the
; stack is 8 mod 16; allocate shadow space + the 5th argument slot + realignment.
%macro CALLBACK_ENTER 0
  mov [C(now)], r15
  mov [C(end)], r14
  sub rsp, 40
%endmacro
%macro CALLBACK_LEAVE 0
  add rsp, 40
  mov r14, [C(end)]
%endmacro

; ── write grants (r3k.inc section 12) ───────────────────────────────────────────────────────────
; WG_STORE miss [, word]: the store of mem_data/mem_be to the word aligned pa ecx, if the system
; granted its line: merged into the line's host memory (wg_changed collects the bits it changed)
; and falls through.  Otherwise jumps to `miss` with rcx and rdx intact.  `word`: a whole-word
; store (SW, be = 15), nothing to merge.  Clobbers rax, r9-r11.
%macro WG_STORE 1-2
  mov eax, ecx
  and eax, R3K_WG_INDEX
  mov r9d, ecx
  or r9d, 15
  cmp r9d, [C(wg) + rax]
  jne %1
  mov r9, [C(wg) + rax + 8]                       ; the line
  mov eax, ecx
  and eax, 12
  add r9, rax                                     ; the word
%if %0 == 2
  mov eax, [C(mem_data)]                          ; new
  mov r11d, [r9]                                  ; old
%else
  movzx eax, byte [C(mem_be)]
  lea r10, [r3k_be_mask]
  mov eax, [r10 + rax*4]
  mov r10d, [C(mem_data)]
  and r10d, eax
  mov r11d, [r9]                                  ; old
  andn eax, eax, r11d
  or eax, r10d                                    ; new
%endif
  mov [r9], eax
  xor eax, r11d
  or [C(wg_changed)], eax
%endmacro

; UTLB_FLUSH: empty the micro-TLB and the data translation cache (both cache TLB entries).  An
; empty micro-TLB entry must never match: it holds a kseg0 VPN with a full page compare mask, and
; mapped fetches only ever probe kuseg/kseg2 VPNs; an empty data translation cache entry holds
; R3K_DTLB_EMPTY, which no key equals.  Reset and r3k_clear_tlb only.  Clobbers rax.
%macro UTLB_FLUSH 0
  mov rax, (R3K_KSEG0 << 32) | R3K_KSEG0
  mov [C(utlb_hi)], rax
  mov rax, (R3K_PAGE_MASK << 32) | R3K_PAGE_MASK
  mov [C(utlb_mask)], rax
  xor eax, eax
%%dtlb:
  mov dword [C(dtlb) + rax + R3K_DTLB_KEY], R3K_DTLB_EMPTY
  add eax, R3K_DTLB_ESIZE
  cmp eax, R3K_DTLB_N * R3K_DTLB_ESIZE
  jb %%dtlb
%endmacro

; DTLB_SLOT dst, va, tmp: the byte offset of va's data translation cache entry (r3k.inc section
; 11).  Keeps va.
%macro DTLB_SLOT 3
  rorx %1, %2, 12 - 4
  rorx %3, %2, 12 + R3K_DTLB_BITS - 4
  xor %1, %3
  and %1, R3K_DTLB_IMASK
%endmacro

; DTLB_DROP reg64, scratch64: empty the data translation cache entry that a TLB entry with
; EntryHi = reg (zero-extended) is cached in, if anywhere: DTLB_SLOT's entry for its VPN.  A
; lookup is only ever answered by the entry of its own VPN, so after a TLB write, emptying the
; entries of the VPN replaced and of the VPN written keeps the cache exact - the rest still
; copies TLB entries that are unchanged and that the new one can't also match.  Clobbers both.
%macro DTLB_DROP 2
  DTLB_SLOT %2, %1, %1
  mov dword [C(dtlb) + %2 + R3K_DTLB_KEY], R3K_DTLB_EMPTY
%endmacro

; DPROBE: recompute dprobe = (EntryHi & ASID) | KUc after a change of either.  Clobbers eax.
%macro DPROBE 0
  mov eax, [C0(R3K_C0_ENTRYHI)]
  and eax, R3K_ENTRYHI_ASID
  bt dword [STATUS], 1                            ; CF = KUc
  adc eax, 0
  mov [C(dprobe)], eax
%endmacro

section .rdata
align 64
tlb_zero:   times 32 db 0                         ; (r3k_tlb_find without AVX-512)
mxcsr_rn:   dd 0x1F80                             ; round to nearest, all exceptions masked (IN_RN)
align 64
;
; Byte enable → 32-bit mask.  be bit i selects host byte i.
;
r3k_be_mask:
%assign i 0
%rep 16
  dd ((i & 1) * 0xFF) | ((i & 2) * 0x7F80) | ((i & 4) * 0x3FC000) | ((i & 8) * 0x1FE00000)
%assign i i + 1
%endrep

section .text


; ════════════════════════════════════════════════════════════════════════════════════════════════
;  STAGE 1: WB - commit L_wb
; ════════════════════════════════════════════════════════════════════════════════════════════════
;
;  GPR: regs[wb_reg] = wb_data, unless the instruction now in L_mem (the one that was in the load
;  delay slot) early-wrote the same register: then it is younger and its value must survive.
;  COP0: the MTC0 write, through r3k_cop0_write (out of line).
;
%macro STAGE_WB 0
%push wb
  movzx eax, byte [C(wb_kind)]
  test eax, eax
  jz %$done
  mov byte [C(wb_kind)], R3K_WB_NONE
  cmp eax, R3K_WB_GPR
  jne %$cop0
  movzx ecx, byte [C(wb_reg)]
  cmp cl, [C(mem_early)]
  je %$done
  mov edx, [C(wb_data)]
  mov [C(regs) + rcx*4], edx
%$done:
[section .text$s]
%$cop0:
  cmp eax, R3K_WB_FPR
  je %$fpr
  movzx ecx, byte [C(wb_reg)]
  mov edx, [C(wb_data)]
  call r3k_cop0_write
  jmp %$done
%$fpr:                                            ; LWC1 / MTC1: FGR wb_reg = wb_data, unless
  movzx ecx, byte [C(wb_reg)]                     ; the R3010 operation now in L_mem (the one in
  movzx eax, byte [C(mem_early)]                  ; the delay slot) wrote that FGR: it is younger
  test eax, R3K_EARLY_FGR
  jz %$fpr_write
  mov edx, eax
  xor edx, ecx
  and edx, 31                                     ; same FGR ...
  test eax, R3K_EARLY_FGR_D
  jz %$fpr_cmp
  and edx, 30                                     ; ... or the other half of the double it wrote
%$fpr_cmp:
  test edx, edx
  jz %$done
%$fpr_write:
  mov edx, [C(wb_data)]
  mov [C(fgr) + rcx*4], edx
  jmp %$done
__SECT__
%pop
%endmacro


; ════════════════════════════════════════════════════════════════════════════════════════════════
;  STAGE 2: MEM
; ════════════════════════════════════════════════════════════════════════════════════════════════
;
;  mem_op indexes the stage's dispatch table.  Loads end at `wb` (which fills L_wb), stores and
;  the rest at `done`.
;
;  "The D-cache" below is the I-cache RAM when Status.SwC = 1 (swapped caches, r3k.inc section
;  4): a swapped access goes to the slow path, which also keeps the I-cache's predecoded form in
;  sync with what it writes.
;
;  Loads - where the word comes from:
;    Status.IsC = 1          the D-cache, whatever the tag says.  No bus access, no stall.
;    uncached                the bus, single word, after the write buffer drains.
;    cached, tag hit         the D-cache.
;    cached, tag miss        refill drefill words from the bus, then the D-cache.
;  Every load that looks at a D-cache tag (isolated, or cached) sets Status.CM to the compare:
;  1 = the tag didn't match.  Uncached loads without IsC don't look, and leave CM alone.
;
;  Stores:
;    Status.IsC = 1     only the cache is written:
;                         SW        tag = valid for pa, data = rt   (I-cache: predecoded too)
;                         partial   tag = 0 (invalidate) - the R3000 cache flush idiom
;                       Stores never change CM.  An *uncached* store with IsC set writes nothing
;                       at all (neither the cache nor memory).  Uncached loads with IsC set read
;                       the cache like cached ones.
;    otherwise          the D-cache is updated if the address is cached:
;                         SW        write-allocate: tag = valid for pa, data = rt
;                         partial   R3K_PSTORE_INVAL: tag = 0 (invalidate), no stall
;                                   R3K_PSTORE_RMW: 1 stall cycle (read-modify-write);
;                                   merge on a tag hit, invalidate on a miss
;                       then the write goes through the write buffer to memory.
;                       (Which partial store behaviour is assembled in: r3k.inc, R3K_PSTORE.)
;
;  Load extraction: k = pa & 3 is the big-endian byte offset within the word.
;
%macro STAGE_MEM 0
%push mem
  movzx eax, byte [C(mem_op)]
  test eax, eax
  jz %$done
  lea rcx, [%$table]
  jmp [rcx + rax*8]

; ── loads ───────────────────────────────────────────────────────────────────────────────────────
%$load:
  mov r8d, eax                                    ; r8d = op (survives until extraction)
  mov ecx, [C(mem_pa)]
  mov edx, [STATUS]
  test edx, R3K_STATUS_ISC | R3K_STATUS_SWC
  jnz %$load_special
  test byte [C(mem_flags)], R3K_MEMF_UNCACHED
  jnz %$load_uncached
  mov eax, ecx
  and eax, [C(dcache_mask)]
  mov r9, [C(dcache)]
  lea r9, [r9 + rax*2]                            ; D-cache entry
  mov eax, ecx
  and eax, R3K_PAGE_MASK
  or eax, 1                                       ; expected tag
  cmp eax, [r9]
  jne %$load_miss
  test edx, R3K_STATUS_CM
  jnz %$load_hit_cm                               ; (rare: the last load missed)
  mov eax, [r9 + 4]
%$have:                                           ; eax = W, ecx = pa, r8d = op
  lea rdx, [%$ltable]
  jmp [rdx + r8*8]

%$lb:                                             ; byte k is bits [31-8k : 24-8k]
  mov edx, ecx
  not edx
  and edx, 3
  shl edx, 3                                      ; 8 * (3 - k)
  shrx eax, eax, edx
  movsx eax, al
  jmp %$wb
%$lbu:
  mov edx, ecx
  not edx
  and edx, 3
  shl edx, 3
  shrx eax, eax, edx
  movzx eax, al
  jmp %$wb
%$lh:                                             ; halfword k (0 or 2) is bits [31-8k : 16-8k]
  mov edx, ecx
  and edx, 2
  xor edx, 2
  shl edx, 3                                      ; 8 * (2 - k)
  shrx eax, eax, edx
  movsx eax, ax
  jmp %$wb
%$lhu:
  mov edx, ecx
  and edx, 2
  xor edx, 2
  shl edx, 3
  shrx eax, eax, edx
  movzx eax, ax
  jmp %$wb
%$lwl:                                            ; rt = (W << 8k) | (rt & ((1 << 8k) - 1))
  movzx r9d, byte [C(mem_dst)]
  mov r9d, [C(regs) + r9*4]                       ; current rt (sees the previous load: bypass)
  mov edx, ecx
  and edx, 3
  shl edx, 3                                      ; 8k
  shlx eax, eax, edx
  bzhi r9d, r9d, edx
  or eax, r9d
  jmp %$wb
%$lwr:                                            ; rt = (W >> 8(3-k)) | (rt & ~(~0 >> 8(3-k)))
  movzx r9d, byte [C(mem_dst)]
  mov r9d, [C(regs) + r9*4]
  mov edx, ecx
  not edx
  and edx, 3
  shl edx, 3                                      ; 8 (3 - k)
  shrx eax, eax, edx
  mov r10d, -1
  shrx r10d, r10d, edx
  andn r9d, r10d, r9d
  or eax, r9d
  jmp %$wb
%$mfc:                                            ; MFCz/CFCz: value read at ALU, written at WB
  mov eax, [C(mem_data)]
%$lw:
%$wb:
  mov [C(wb_data)], eax
  movzx eax, byte [C(mem_dst)]
  shl eax, 8
  or eax, R3K_WB_GPR
  mov [C(wb_kind)], ax                            ; wb_kind + wb_reg
  jmp %$done

; ── stores ──────────────────────────────────────────────────────────────────────────────────────
%$store:
  mov r8d, eax                                    ; op
  mov ecx, [C(mem_pa)]
  mov edx, [STATUS]
  test edx, R3K_STATUS_ISC | R3K_STATUS_SWC | R3K_STATUS_PZ
  jnz %$store_special
  test byte [C(mem_flags)], R3K_MEMF_UNCACHED
  jnz %$store_bus
  mov eax, ecx
  and eax, [C(dcache_mask)]
  mov r9, [C(dcache)]
  lea r9, [r9 + rax*2]
  mov eax, ecx
  and eax, R3K_PAGE_MASK
  or eax, 1                                       ; tag for pa
  cmp r8d, R3K_MEM_SW
  jne %$partial
  mov [r9], eax
  mov edx, [C(mem_data)]
  mov [r9 + 4], edx
  jmp %$store_bus
%$partial:
%if R3K_PSTORE == R3K_PSTORE_RMW_MODE
  STREAM_STOP                                     ; read-modify-write: a 1 cycle stall
  mov edx, 1
  STALL rdx
  cmp eax, [r9]
  jne %$invalidate
  movzx edx, byte [C(mem_be)]
  lea r10, [r3k_be_mask]
  mov edx, [r10 + rdx*4]                          ; byte mask
  mov r10d, [C(mem_data)]
  and r10d, edx
  andn edx, edx, [r9 + 4]
  or edx, r10d
  mov [r9 + 4], edx
  jmp %$store_bus
%endif
%$invalidate:                                     ; (the default: every partial store, no stall)
  mov dword [r9], 0
%$store_bus:
  ; Write buffer: wait for a free slot, then occupy the bus from max(now, last) for wr_lat.
  mov eax, [C(wbuf_head)]
  mov rdx, [C(wbuf_done) + rax*8]                 ; completion of the write 4 pushes ago
  sub rdx, r15
  jbe %$slot
  STREAM_STOP                                     ; write buffer full: a stall, so a stop event
  mov rdx, [C(wbuf_done) + rax*8]
  sub rdx, r15
  jbe %$slot
  STALL rdx
%$slot:
  mov rdx, [C(wbuf_last)]
  cmp rdx, r15
  cmovb rdx, r15                                  ; start = max(now, last)
  mov ecx, [C(wr_lat)]
  add rdx, rcx                                    ; done
  mov [C(wbuf_done) + rax*8], rdx
  mov [C(wbuf_last)], rdx
  inc eax
  and eax, 3
  mov [C(wbuf_head)], eax
  ; The write itself.
  mov ecx, [C(mem_pa)]
  and ecx, ~3
  cmp ecx, [C(ram_size)]
  jae %$store_dev
  movzx eax, byte [C(mem_be)]
  lea r10, [r3k_be_mask]
  mov eax, [r10 + rax*4]
  mov r9, [C(ram)]
  mov r10d, [C(mem_data)]
  and r10d, eax
  andn eax, eax, [r9 + rcx]
  or eax, r10d
  mov [r9 + rcx], eax
  jmp %$done

; ── MTC0: carried to WB ─────────────────────────────────────────────────────────────────────────
%$mtc0:
  mov eax, [C(mem_data)]
  mov [C(wb_data)], eax
  movzx eax, byte [C(mem_dst)]
  shl eax, 8
  or eax, R3K_WB_COP0
  mov [C(wb_kind)], ax
%$done:

[section .rdata]
%$table: ADDRS
  ADDRS 0,         %$load,   %$load,   %$load,   %$load,   %$load,   %$load,   %$load    ; 0-7
  ADDRS %$store,   %$store,  %$store,  %$store,  %$store,  %$mtc0,   %$mfc,    %$load    ; 8-15
  ADDRS %$mtc1                                                                           ; 16
%$ltable: ADDRS
  times -(((%$ltable - %$table) != R3K_MEM_OPS * 8) & 1) db 0   ; (assert: one entry per mem op)
  ADDRS 0, %$lb, %$lbu, %$lh, %$lhu, %$lw, %$lwl, %$lwr                                  ; 0-7
  ADDRS 0, 0, 0, 0, 0, 0, 0, %$lwc1                                                      ; 8-15

[section .text$s]
%$load_special:                                   ; IsC or SwC.  edx = Status, ecx = pa, r8d = op
  test edx, R3K_STATUS_ISC
  jnz %$load_isolated
  test byte [C(mem_flags)], R3K_MEMF_UNCACHED
  jnz %$load_uncached
  ; SwC = 1, cached: the I-cache RAM is the data cache
  STREAM_STOP                                     ; (its pending stream words live there)
  mov eax, ecx
  and eax, [C(icache_mask)]
  mov r9, [C(icache)]
  lea r9, [r9 + rax*4]
  mov eax, ecx
  and eax, R3K_PAGE_MASK
  or eax, 1
  cmp eax, [r9]
  jne %$load_swapped_miss
  and dword [STATUS], ~R3K_STATUS_CM              ; a hit clears Status.CM
  mov eax, [r9 + 4]
  jmp %$have
%$load_swapped_miss:                              ; refill drefill words into the I-cache RAM
  or dword [STATUS], R3K_STATUS_CM                ; a miss sets it
  or eax, R3K_TAG_PBAD
  cmp eax, [r9]
  jne %$lsm_refill
  or dword [STATUS], R3K_STATUS_PE                ; bad parity: refilled like a miss
%$lsm_refill:
  inc qword [C(stat_dmiss)]
  push r8
  push rcx
  mov edx, [C(drefill)]
  mov r10, [C(icache)]
  mov r11d, [C(icache_mask)]
  xor ebx, ebx                                    ; ebx = 0: I-cache layout (predecodes too)
  call r3k_cache_refill
  pop rcx
  pop r8
  test rax, rax
  js %$dbe
  STALL rax
  mov eax, ecx
  and eax, [C(icache_mask)]
  mov r9, [C(icache)]
  mov eax, [r9 + rax*4 + 4]
  jmp %$have

%$store_special:                                  ; IsC, SwC or PZ.  edx = Status, ecx = pa, r8d = op
  test edx, R3K_STATUS_ISC
  jnz %$store_isolated
  test byte [C(mem_flags)], R3K_MEMF_UNCACHED
  jnz %$store_bus
  test edx, R3K_STATUS_SWC
  jz %$store_pz
  ; SwC = 1, cached: the I-cache RAM is the data cache (with its predecoded form)
  STREAM_STOP
  mov eax, ecx
  and eax, [C(icache_mask)]
  mov r9, [C(icache)]
  lea r9, [r9 + rax*4]
  mov eax, ecx
  and eax, R3K_PAGE_MASK
  or eax, 1                                       ; tag for pa
  cmp r8d, R3K_MEM_SW
  jne %$swp_partial
  mov edx, [C(mem_data)]
  call r3k_pz_flag
  mov [r9], eax                                   ; write-allocate
  mov eax, [C(mem_data)]
  mov [r9 + 4], eax
%$swp_decode:                                     ; eax = the word now in the entry
  push r9
  push r9
  call r3k_predecode
  pop r9
  pop r9
  mov [r9 + 8], rax
  jmp %$store_bus
%$swp_partial:
%if R3K_PSTORE == R3K_PSTORE_RMW_MODE
  mov edx, 1                                      ; read-modify-write: a 1 cycle stall
  STALL rdx
  cmp eax, [r9]
  jne %$swp_invalidate
  movzx edx, byte [C(mem_be)]                     ; hit: merge
  lea r10, [r3k_be_mask]
  mov edx, [r10 + rdx*4]
  mov r10d, [C(mem_data)]
  and r10d, edx
  andn eax, edx, [r9 + 4]
  or eax, r10d
  mov [r9 + 4], eax
  mov edx, eax                                    ; the merged word, written with PZ's parity
  mov eax, [r9]
  call r3k_pz_flag
  mov [r9], eax
  mov eax, [r9 + 4]
  jmp %$swp_decode
%endif
%$swp_invalidate:
  mov dword [r9], 0
  jmp %$store_bus
%$store_pz:                                       ; PZ (not isolated, not swapped): the D-cache,
  mov eax, ecx                                    ; as the fast path, with the parity flag
  and eax, [C(dcache_mask)]
  mov r9, [C(dcache)]
  lea r9, [r9 + rax*2]
  mov eax, ecx
  and eax, R3K_PAGE_MASK
  or eax, 1                                       ; tag for pa
  cmp r8d, R3K_MEM_SW
  jne %$pz_partial
  mov edx, [C(mem_data)]
  mov [r9 + 4], edx
  call r3k_pz_flag
  mov [r9], eax                                   ; write-allocate
  jmp %$store_bus
%$pz_partial:
%if R3K_PSTORE == R3K_PSTORE_RMW_MODE
  STREAM_STOP                                     ; read-modify-write: a 1 cycle stall
  mov edx, 1
  STALL rdx
  cmp eax, [r9]
  jne %$pz_invalidate
  movzx edx, byte [C(mem_be)]
  lea r10, [r3k_be_mask]
  mov edx, [r10 + rdx*4]
  mov r10d, [C(mem_data)]
  and r10d, edx
  andn edx, edx, [r9 + 4]
  or edx, r10d
  mov [r9 + 4], edx
  call r3k_pz_flag                                ; eax = tag, edx = the merged word
  mov [r9], eax
  jmp %$store_bus
%endif
%$pz_invalidate:
  mov dword [r9], 0
  jmp %$store_bus

%$load_isolated:                                  ; edx = Status, ecx = pa, r8d = op
  test edx, R3K_STATUS_SWC
  jnz %$li_icache
  mov eax, ecx
  and eax, [C(dcache_mask)]
  mov r9, [C(dcache)]
  lea r9, [r9 + rax*2]
  jmp %$li_have
%$li_icache:
  mov eax, ecx
  and eax, [C(icache_mask)]
  mov r9, [C(icache)]
  lea r9, [r9 + rax*4]
%$li_have:
  mov eax, ecx
  and eax, R3K_PAGE_MASK
  or eax, 1
  and edx, ~R3K_STATUS_CM
  mov r11d, [r9]
  test r11d, R3K_TAG_PBAD
  jz %$li_parity_ok
  or edx, R3K_STATUS_PE                           ; the word it returns has bad parity
  and r11d, ~R3K_TAG_PBAD
%$li_parity_ok:
  mov r10d, edx
  or r10d, R3K_STATUS_CM
  cmp eax, r11d
  cmovne edx, r10d                                ; CM = tag mismatch (the parity flag aside)
  mov [STATUS], edx
  mov eax, [r9 + 4]
  jmp %$have

%$load_uncached:                                  ; ecx = pa, r8d = op
  STREAM_STOP
  push r8
  push rcx
  and ecx, ~3
  mov edx, 1
  call r3k_bus_read_words                         ; rsi = data, eax = extra / error
  pop rcx
  pop r8
  test eax, eax
  js %$dbe
  mov edx, [C(rd_lat)]
  add eax, edx
  call r3k_wbuf_wait                              ; rdx = cycles until the write buffer is empty
  add rax, rdx                                    ; S = W + rd_lat + extra
  STALL rax
  mov eax, [rsi]
  jmp %$have

%$load_hit_cm:                                    ; a hit clears Status.CM
  and dword [STATUS], ~R3K_STATUS_CM
  mov eax, [r9 + 4]
  jmp %$have

%$load_miss:                                      ; ecx = pa, r8d = op, r9 = entry, eax = tag
  or dword [STATUS], R3K_STATUS_CM                ; a miss sets Status.CM
  or eax, R3K_TAG_PBAD
  cmp eax, [r9]
  jne %$load_refill
  or dword [STATUS], R3K_STATUS_PE                ; the line, with bad parity: refilled like a miss
%$load_refill:
  STREAM_STOP
  inc qword [C(stat_dmiss)]
  push r8
  push rcx
  mov edx, [C(drefill)]
  mov r10, [C(dcache)]
  mov r11d, [C(dcache_mask)]
  mov ebx, 1                                      ; ebx = 1: D-cache layout (8 byte entries)
  call r3k_cache_refill                           ; rax = S, or negative on bus error
  pop rcx
  pop r8
  test rax, rax
  js %$dbe
  STALL rax
  mov eax, ecx
  and eax, [C(dcache_mask)]
  mov r9, [C(dcache)]
  mov eax, [r9 + rax*2 + 4]
  jmp %$have

; DBE: bus error on a data read.  The load in MEM takes the exception; the instruction in ALU
; (which hasn't executed yet in this cycle) is nullified; the older L_wb is already committed.
%$dbe:
  mov ebx, R3K_EXC_DBE
  mov esi, [C(mem_pc)]
  movzx edi, byte [C(mem_bd)]
  call r3k_exc_take
  mov qword [C(alu_pre)], R3K_PRE_BUBBLE
  jmp %$done

%$store_isolated:                                 ; ecx = pa, edx = Status, r8d = op
  ; An uncached store with IsC set goes nowhere: isolation keeps it from memory, and the cache
  ; is only ever written by cacheable stores (Ty, 2026-10-25).
  test byte [C(mem_flags)], R3K_MEMF_UNCACHED
  jnz %$done
  ; The entry: the D-cache, or the I-cache RAM when the caches are swapped (r9, r11d = 0 / 1).
  xor r11d, r11d
  test edx, R3K_STATUS_SWC
  jnz %$si_ientry
  mov eax, ecx
  and eax, [C(dcache_mask)]
  mov r9, [C(dcache)]
  lea r9, [r9 + rax*2]
  jmp %$si_entry
%$si_ientry:
  mov r11d, 1
  mov eax, ecx
  and eax, [C(icache_mask)]
  mov r9, [C(icache)]
  lea r9, [r9 + rax*4]
%$si_entry:
  mov eax, ecx
  and eax, R3K_PAGE_MASK
  or eax, 1                                       ; tag for pa
  cmp r8d, R3K_MEM_SW
  je %$si_sw
  xor eax, eax                                    ; partial store: invalidate
  jmp %$si_put
%$si_sw:
  mov edx, [C(mem_data)]
  call r3k_pz_flag
%$si_put:
  mov [r9], eax
  mov eax, [C(mem_data)]
  mov [r9 + 4], eax
  test r11d, r11d
  jz %$done
  push r9                                         ; I-cache RAM:
  push r9
  call r3k_predecode                              ; keep the predecoded form in sync
  pop r9
  pop r9
  mov [r9 + 8], rax
  jmp %$done

%$store_dev:                                      ; not RAM: the bus, completing at rdx
  call r3k_bus_write_word
  jmp %$done

; LWC1 (the loaded word) and MTC1 (the GPR value read at ALU) go to an FGR at WB
%$mtc1:
  mov eax, [C(mem_data)]
%$lwc1:
  mov [C(wb_data)], eax
  movzx eax, byte [C(mem_dst)]
  shl eax, 8
  or eax, R3K_WB_FPR
  mov [C(wb_kind)], ax
  jmp %$done
__SECT__
%pop
%endmacro


; ════════════════════════════════════════════════════════════════════════════════════════════════
;  STAGE 3: ALU
; ════════════════════════════════════════════════════════════════════════════════════════════════
;
;  Helper macros used by the ALU handlers.  They refer to labels of the enclosing STAGE_ALU
;  expansion through its context (%$).
;

; ── jumps and branches ──────────────────────────────────────────────────────────────────────────
;
;  Every branch/jump marks the instruction in L_rd as being in its delay slot, then (if taken)
;  replaces the fetch pc so IF fetches the target in this same cycle.  Targets: branches
;  pc + 4 + offset; J/JAL ((pc + 4) & 0xF0000000) | target; JR/JALR rs.  The linking forms write
;  pc + 8 whether taken or not.
;
%macro BRANCH_TARGET 0                            ; eax = alu_pc + 4 + imm
  mov eax, [C(alu_pc)]
  lea eax, [rax + rbx + 4]
%endmacro

; ── loads and stores ────────────────────────────────────────────────────────────────────────────
;
;  ALU computes va = rs + imm, checks alignment, translates (DXLATE), and fills L_mem.  Stores
;  also position their data in its host byte lanes and compute the byte enables, so MEM never
;  needs to know which store it is beyond "full word or not".
;
;  DXLATE in: eax = va.  out: ecx = pa, r8d = flags (R3K_MEMF_*).  Preserves eax, edx, ebx, esi,
;  edi.  kseg0/kseg1 in kernel mode are handled inline; everything else (mapped, address error)
;  goes through dxlate_slow, which either returns to the label after the macro or raises the
;  exception itself.
;
%macro DXLATE 1                                   ; %1: 0 = load, 1 = store
  mov ecx, eax
  shr ecx, 29
  movzx r8d, byte [C(dseg_kind) + rcx]
  cmp r8d, 1
  ja %%slow
  mov ecx, eax
  and ecx, R3K_UNMAPPED_PA_MASK
  jmp %%done
%%slow:
  lea r10, [%%done]
  mov r11d, %1
  jmp %$dxlate_slow
%%done:
%endmacro

%macro LOAD 2                                     ; %1 = R3K_MEM_*, %2 = alignment mask
  lea eax, [rsi + rbx]
%if %2
  test eax, %2
  jnz %$ade_load
%endif
  DXLATE 0
  mov [C(mem_pa)], ecx
  mov [C(mem_flags)], r8b
  mov byte [C(mem_op)], %1
  mov [C(mem_dst)], dl
  mov byte [C(mem_early)], R3K_REG_SINK
  movzx eax, byte [C(alu_bd)]
  mov [C(mem_bd)], al
  mov eax, [C(alu_pc)]
  mov [C(mem_pc)], eax
  jmp %$done
%endmacro

%macro STORE_TAIL 1                               ; edi = positioned data, r9d = be
  mov [C(mem_pa)], ecx
  mov [C(mem_flags)], r8b
  mov [C(mem_data)], edi
  mov [C(mem_be)], r9b
  mov dword [C(mem_op)], (R3K_REG_SINK << 16) | %1
  jmp %$done
%endmacro

; ── coprocessor usability ───────────────────────────────────────────────────────────────────────
;  CP0 is usable in kernel mode or when CU0 is set; COPz (z = 1..3) only when CUz is set.
%macro CHECK_CU0 0
  test byte [STATUS], R3K_STATUS_KUC
  jz %%ok
  test dword [STATUS], R3K_STATUS_CU0
  jz %$cpu0_exc
%%ok:
%endmacro
%macro CHECK_CUZ 1
  test dword [STATUS], 1 << (R3K_STATUS_CU_BIT + %1)
  jz %$cpu%1_exc
%endmacro

; ── COP1: the R3010 (r3k.inc section 13) ───────────────────────────────────────────────────────
;
;  FP_WAIT src: the R3010 interlock - stall until the cycle in src (a qword).  The interlock is
;  a stop event for an instruction stream.  Clobbers rax.
;
;  FP_COND reg32: C as a branch sees it this cycle (a compare's C shows 2 cycles after it).
;
%macro FP_WAIT 1
  mov rax, %1
  call r3k_fp_wait
%endmacro
%macro FP_COND 1
  mov %1, [C(fcr31)]
  shr %1, 23
  and %1, 1
  cmp r15, [C(fp_cready)]
  jae %%now
  mov %1, [C(fp_cold)]
%%now:
%endmacro

%macro COP1_OPS 0
%$op_mfc1:                                        ; rt = FGR[fs] at WB, after fs is ready
  CHECK_CUZ 1
  FP_WAIT [C(fgr_ready) + rbx*8]
  mov eax, [C(fgr) + rbx*4]
  jmp %$mfc_tail
%$op_cfc1:                                        ; rt = FCR[fs] at WB, after every operation
  CHECK_CUZ 1
  FP_WAIT [C(fp_done)]
  xor eax, eax
  cmp ebx, 31
  cmove eax, [C(fcr31)]
  test ebx, ebx
  cmovz eax, [C(fcr0)]
  jmp %$mfc_tail
%$op_mtc1:                                        ; FGR[fs] = rt at WB (L_mem carries it)
  CHECK_CUZ 1
  FP_WAIT [C(fgr_ready) + rbx*8]                  ; must not overtake a pending result
  mov [C(mem_data)], edi
  shl ebx, 8
  or ebx, (R3K_REG_SINK << 16) | R3K_MEM_MTC1
  mov [C(mem_op)], ebx
  jmp %$done
%$op_ctc1:                                        ; FCR31 = rt now, after every operation
  CHECK_CUZ 1
  FP_WAIT [C(fp_done)]
  cmp ebx, 31
  jne %$nowr
  and edi, R3K_FCR31_WMASK
  mov [C(fcr31)], edi
  call r3k_fp_rm_load                             ; RM may have changed
  call r3k_fp_pin                                 ; Cause/Enables may have changed FpInt
  jmp %$nowr
%$op_bc1f:
  CHECK_CUZ 1
  mov byte [C(rd_bd)], 1
  FP_COND ecx
  BRANCH_TARGET
  test ecx, ecx
  cmovz r13d, eax
  jmp %$nowr
%$op_bc1t:
  CHECK_CUZ 1
  mov byte [C(rd_bd)], 1
  FP_COND ecx
  BRANCH_TARGET
  test ecx, ecx
  cmovnz r13d, eax
  jmp %$nowr
%$op_lwc1:                                        ; LW into FGR ft (at WB)
  CHECK_CUZ 1
  movzx edx, byte [C(alu_pre) + 2]                ; ft
  FP_WAIT [C(fgr_ready) + rdx*8]
  LOAD R3K_MEM_LWC1, 3
%$op_swc1:                                        ; SW of FGR ft, once it is ready
  CHECK_CUZ 1
  movzx edx, byte [C(alu_pre) + 2]
  FP_WAIT [C(fgr_ready) + rdx*8]
  mov edi, [C(fgr) + rdx*4]
  jmp %$op_sw
%$op_fpu:                                         ; an operation: out of line
  CHECK_CUZ 1
  call r3k_fpu_op
  test eax, eax
  jz %$done
  call r3k_wb_cop0_now                            ; an older MTC0 first (section 6) ...
  cmp byte [C(int_req)], 0
  je %$done                                       ; ... which may have masked the Int
  mov ebx, R3K_EXC_INT                            ; trapped with FpInt enabled: precise Int
  jmp %$exc
%endmacro

; ── COP2, COP3 (absent coprocessors) ────────────────────────────────────────────────────────────
%macro COPZ_OPS 1
%$op_mfc%1:
  CHECK_CUZ %1
  xor eax, eax
  jmp %$mfc_tail
%$op_mtc%1:
%$op_cop%1:
  CHECK_CUZ %1
  jmp %$nowr
%$op_bc%1f:
  CHECK_CUZ %1
  mov byte [C(rd_bd)], 1
  BRANCH_TARGET
  test byte [C(cpcond)], 1 << %1
  cmovz r13d, eax
  jmp %$nowr
%$op_bc%1t:
  CHECK_CUZ %1
  mov byte [C(rd_bd)], 1
  BRANCH_TARGET
  test byte [C(cpcond)], 1 << %1
  cmovnz r13d, eax
  jmp %$nowr
%endmacro

%macro STAGE_ALU 0
%push alu
  cmp byte [C(int_req)], 0
  jne %$int
%$go:
  movzx ecx, byte [C(alu_pre) + 0]                ; op
  movzx esi, byte [C(alu_pre) + 1]                ; rs
  movzx edi, byte [C(alu_pre) + 2]                ; rt
  movzx edx, byte [C(alu_pre) + 3]                ; dst
  mov ebx, [C(alu_pre) + 4]                       ; imm
  mov esi, [C(regs) + rsi*4]
  mov edi, [C(regs) + rdi*4]
  lea rax, [%$table]
  jmp [rax + rcx*8]

; ── result tails ────────────────────────────────────────────────────────────────────────────────
; wr: eax = result, edx = dst.  Early write + L_mem says "no access, I wrote dst".
%$wr:
  mov [C(regs) + rdx*4], eax
  shl edx, 16
  mov [C(mem_op)], edx
  jmp %$done
%$nowr:
  mov dword [C(mem_op)], MEMCTL_NONE
  jmp %$done

; ── specials ────────────────────────────────────────────────────────────────────────────────────
%$op_bubble:
  inc qword [C(stat_bubble)]
  mov dword [C(mem_op)], MEMCTL_NONE
  jmp %$done

; ── shifts ──────────────────────────────────────────────────────────────────────────────────────
%$op_sll:  shlx eax, edi, ebx
           jmp %$wr
%$op_srl:  shrx eax, edi, ebx
           jmp %$wr
%$op_sra:  sarx eax, edi, ebx
           jmp %$wr
%$op_sllv: shlx eax, edi, esi                     ; the count is taken mod 32, like rs[4:0]
           jmp %$wr
%$op_srlv: shrx eax, edi, esi
           jmp %$wr
%$op_srav: sarx eax, edi, esi
           jmp %$wr

; ── three register ALU ──────────────────────────────────────────────────────────────────────────
%$op_add:
  mov eax, esi
  add eax, edi
  jo %$ov_exc
  jmp %$wr
%$op_addu:
  lea eax, [rsi + rdi]
  jmp %$wr
%$op_sub:
  mov eax, esi
  sub eax, edi
  jo %$ov_exc
  jmp %$wr
%$op_subu:
  mov eax, esi
  sub eax, edi
  jmp %$wr
%$op_and:
  mov eax, esi
  and eax, edi
  jmp %$wr
%$op_or:
  mov eax, esi
  or eax, edi
  jmp %$wr
%$op_xor:
  mov eax, esi
  xor eax, edi
  jmp %$wr
%$op_nor:
  mov eax, esi
  or eax, edi
  not eax
  jmp %$wr
%$op_slt:
  xor eax, eax
  cmp esi, edi
  setl al
  jmp %$wr
%$op_sltu:
  xor eax, eax
  cmp esi, edi
  setb al
  jmp %$wr

; ── immediate ALU ───────────────────────────────────────────────────────────────────────────────
%$op_addi:
  mov eax, esi
  add eax, ebx
  jo %$ov_exc
  jmp %$wr
%$op_addiu:
  lea eax, [rsi + rbx]
  jmp %$wr
%$op_slti:
  xor eax, eax
  cmp esi, ebx
  setl al
  jmp %$wr
%$op_sltiu:
  xor eax, eax
  cmp esi, ebx
  setb al
  jmp %$wr
%$op_andi:
  mov eax, esi
  and eax, ebx
  jmp %$wr
%$op_ori:
  mov eax, esi
  or eax, ebx
  jmp %$wr
%$op_xori:
  mov eax, esi
  xor eax, ebx
  jmp %$wr
%$op_lui:
  mov eax, ebx
  jmp %$wr

; ── multiply / divide ───────────────────────────────────────────────────────────────────────────
;
;  The result is computed at issue and written to HI/LO immediately; md_ready says when it may
;  be read.  An MFHI/MFLO before md_ready stalls (r3k.inc section 4).  Division by zero gives the
;  R3000's actual results (HI = rs, LO = -1 for rs >= 0 or for DIVU, +1 for negative rs with
;  DIV); 0x80000000 / -1 gives LO = 0x80000000, HI = 0 (computed in 64 bits, no host fault).
;
%$op_mult:
  movsxd rax, esi
  movsxd rcx, edi
  imul rax, rcx
  mov ecx, [C(mult_cycles)]
  jmp %$md_done
%$op_multu:
  mov eax, esi
  mov ecx, edi
  imul rax, rcx
  mov ecx, [C(mult_cycles)]
%$md_done:                                        ; rax = HI:LO, ecx = latency
  mov [C(lo)], eax
  shr rax, 32
  mov [C(hi)], eax
  add rcx, r15
  mov [C(md_ready)], rcx
  jmp %$nowr
%$op_div:
  test edi, edi
  jz %$div_zero
  movsxd rax, esi
  cqo
  movsxd rcx, edi
  idiv rcx
  jmp %$div_done
%$div_zero:
  mov eax, 1
  mov edx, -1
  test esi, esi
  cmovns eax, edx
  mov edx, esi
  jmp %$div_done
%$op_divu:
  test edi, edi
  jz %$divu_zero
  mov eax, esi
  xor edx, edx
  div edi
  jmp %$div_done
%$divu_zero:
  mov eax, -1
  mov edx, esi
%$div_done:                                       ; eax = quotient, edx = remainder
  mov [C(lo)], eax
  mov [C(hi)], edx
  mov ecx, [C(div_cycles)]
  add rcx, r15
  mov [C(md_ready)], rcx
  jmp %$nowr
%$op_mfhi:
  mov rax, [C(md_ready)]
  sub rax, r15
  jbe %$mfhi_go
  STREAM_STOP                                     ; HI/LO interlock: a stop event, then ...
  mov rax, [C(md_ready)]
  sub rax, r15
  jbe %$mfhi_go
  STALL rax                                       ; ... the interlock
%$mfhi_go:
  mov eax, [C(hi)]
  jmp %$wr
%$op_mflo:
  mov rax, [C(md_ready)]
  sub rax, r15
  jbe %$mflo_go
  STREAM_STOP
  mov rax, [C(md_ready)]
  sub rax, r15
  jbe %$mflo_go
  STALL rax
%$mflo_go:
  mov eax, [C(lo)]
  jmp %$wr
%$op_mthi:
  mov [C(hi)], esi
  jmp %$nowr
%$op_mtlo:
  mov [C(lo)], esi
  jmp %$nowr

; ── branches and jumps ──────────────────────────────────────────────────────────────────────────
%$op_beq:
  mov byte [C(rd_bd)], 1
  BRANCH_TARGET
  cmp esi, edi
  cmove r13d, eax
  jmp %$nowr
%$op_bne:
  mov byte [C(rd_bd)], 1
  BRANCH_TARGET
  cmp esi, edi
  cmovne r13d, eax
  jmp %$nowr
%$op_blez:
  mov byte [C(rd_bd)], 1
  BRANCH_TARGET
  test esi, esi
  cmovle r13d, eax
  jmp %$nowr
%$op_bgtz:
  mov byte [C(rd_bd)], 1
  BRANCH_TARGET
  test esi, esi
  cmovg r13d, eax
  jmp %$nowr
%$op_bltz:
  mov byte [C(rd_bd)], 1
  BRANCH_TARGET
  test esi, esi
  cmovs r13d, eax
  jmp %$nowr
%$op_bgez:
  mov byte [C(rd_bd)], 1
  BRANCH_TARGET
  test esi, esi
  cmovns r13d, eax
  jmp %$nowr
%$op_bltzal:
  mov byte [C(rd_bd)], 1
  BRANCH_TARGET
  test esi, esi
  cmovs r13d, eax
  mov eax, [C(alu_pc)]
  add eax, 8
  jmp %$wr
%$op_bgezal:
  mov byte [C(rd_bd)], 1
  BRANCH_TARGET
  test esi, esi
  cmovns r13d, eax
  mov eax, [C(alu_pc)]
  add eax, 8
  jmp %$wr
%$op_j:
  mov byte [C(rd_bd)], 1
  mov eax, [C(alu_pc)]
  add eax, 4
  and eax, 0xF0000000
  or eax, ebx
  mov r13d, eax
  jmp %$nowr
%$op_jal:
  mov byte [C(rd_bd)], 1
  mov eax, [C(alu_pc)]
  add eax, 4
  mov ecx, eax
  and ecx, 0xF0000000
  or ecx, ebx
  mov r13d, ecx
  add eax, 4
  jmp %$wr
%$op_jr:
  mov byte [C(rd_bd)], 1
  mov r13d, esi
  test esi, 3
  jz %$nowr
  mov dword [C(if_page_va)], 1                    ; misaligned: IF's slow path raises AdEL
  jmp %$nowr
%$op_jalr:
  mov byte [C(rd_bd)], 1
  mov r13d, esi
  test esi, 3
  jz %$jalr_ok
  mov dword [C(if_page_va)], 1
%$jalr_ok:
  mov eax, [C(alu_pc)]
  add eax, 8
  jmp %$wr

; ── loads and stores ────────────────────────────────────────────────────────────────────────────
%$op_lb:  LOAD R3K_MEM_LB,  0
%$op_lbu: LOAD R3K_MEM_LBU, 0
%$op_lh:  LOAD R3K_MEM_LH,  1
%$op_lhu: LOAD R3K_MEM_LHU, 1
%$op_lw:  LOAD R3K_MEM_LW,  3
%$op_lwl: LOAD R3K_MEM_LWL, 0
%$op_lwr: LOAD R3K_MEM_LWR, 0

%$op_sb:                                          ; byte k → host lane 3-k
  lea eax, [rsi + rbx]
  DXLATE 1
  mov edx, eax
  not edx
  and edx, 3                                      ; 3 - k
  mov r9d, 1
  shlx r9d, r9d, edx
  shl edx, 3
  shlx edi, edi, edx
  STORE_TAIL R3K_MEM_SB
%$op_sh:                                          ; halfword k → host lanes 2-k, 3-k
  lea eax, [rsi + rbx]
  test eax, 1
  jnz %$ade_store
  DXLATE 1
  mov edx, eax
  and edx, 2
  xor edx, 2                                      ; 2 - k
  mov r9d, 3
  shlx r9d, r9d, edx
  shl edx, 3
  shlx edi, edi, edx
  STORE_TAIL R3K_MEM_SH
%$op_sw:
  lea eax, [rsi + rbx]
  test eax, 3
  jnz %$ade_store
  DXLATE 1
  mov r9d, 0xF
  STORE_TAIL R3K_MEM_SW
%$op_swl:                                         ; memory bytes k..3 = rt >> 8k
  lea eax, [rsi + rbx]
  DXLATE 1
  mov edx, eax
  and edx, 3
  mov r9d, 0xF
  shrx r9d, r9d, edx
  shl edx, 3
  shrx edi, edi, edx
  STORE_TAIL R3K_MEM_SWL
%$op_swr:                                         ; memory bytes 0..k = rt << 8(3-k)
  lea eax, [rsi + rbx]
  DXLATE 1
  mov edx, eax
  not edx
  and edx, 3                                      ; 3 - k
  mov r9d, 0xF
  shlx r9d, r9d, edx
  and r9d, 0xF
  shl edx, 3
  shlx edi, edi, edx
  STORE_TAIL R3K_MEM_SWR

; ── COP0 ────────────────────────────────────────────────────────────────────────────────────────
; MFCz/CFCz: the value is read now and travels to WB like load data (r3k.inc section 6).
%$op_mfc0:
  CHECK_CU0
  push rdx
  push rdx
  mov ecx, ebx
  call r3k_cop0_read                              ; eax = value
  pop rdx
  pop rdx
%$mfc_tail:                                       ; eax = value, edx = dst
  mov [C(mem_data)], eax
  shl edx, 8
  or edx, (R3K_REG_SINK << 16) | R3K_MEM_MFC
  mov [C(mem_op)], edx
  jmp %$done
%$op_mtc0:                                        ; carried to WB like a load (r3k.inc sec 6)
  CHECK_CU0
  mov [C(mem_data)], edi
  shl ebx, 8
  or ebx, (R3K_REG_SINK << 16) | R3K_MEM_MTC0
  mov [C(mem_op)], ebx
  jmp %$done
%$op_cfc0:
  CHECK_CU0
  xor eax, eax
  jmp %$mfc_tail
%$op_ctc0:
%$op_cop0:
  CHECK_CU0
  jmp %$nowr
%$op_bc0f:
  CHECK_CU0
  mov byte [C(rd_bd)], 1
  BRANCH_TARGET
  test byte [C(cpcond)], 1
  cmovz r13d, eax
  jmp %$nowr
%$op_bc0t:
  CHECK_CU0
  mov byte [C(rd_bd)], 1
  BRANCH_TARGET
  test byte [C(cpcond)], 1
  cmovnz r13d, eax
  jmp %$nowr
%$op_tlbr:
  CHECK_CU0
  mov ecx, [C0(R3K_C0_INDEX)]
  shr ecx, 8
  and ecx, 63
  mov eax, [C(tlb_hi) + rcx*4]
  mov [C0(R3K_C0_ENTRYHI)], eax
  DPROBE
  mov eax, [C(tlb_lo) + rcx*4]
  mov [C0(R3K_C0_ENTRYLO)], eax
  mov dword [C(if_page_va)], 1                    ; the ASID may have changed
  jmp %$nowr
%$op_tlbwi:
  CHECK_CU0
  mov ecx, [C0(R3K_C0_INDEX)]
  shr ecx, 8
  and ecx, 63
  jmp %$tlb_write
%$op_tlbwr:
  CHECK_CU0
  call r3k_random_value                           ; ecx = Random (8..63)
%$tlb_write:                                      ; ecx = index
  mov edx, [C(tlb_hi) + rcx*4]                    ; the data translation cache's copy of the
  DTLB_DROP rdx, r8                               ; entry being replaced ... (r8: set below)
  mov eax, [C0(R3K_C0_ENTRYHI)]
  mov [C(tlb_hi) + rcx*4], eax
  mov edx, eax                                    ; ... and of any entry the new one could
  DTLB_DROP rdx, r8                               ; match a lookup together with
  mov eax, [C0(R3K_C0_ENTRYLO)]
  mov [C(tlb_lo) + rcx*4], eax
  mov edx, 0xFFFFFFC0                             ; compare VPN and ASID ...
  mov r8d, R3K_PAGE_MASK                          ; ... or only the VPN for a global entry
  test eax, R3K_ENTRYLO_G
  cmovnz edx, r8d
  mov [C(tlb_mask) + rcx*4], edx
  mov rax, (R3K_KSEG0 << 32) | R3K_KSEG0          ; the micro-TLB caches TLB entries: empty it
  mov [C(utlb_hi)], rax
  mov rax, (R3K_PAGE_MASK << 32) | R3K_PAGE_MASK
  mov [C(utlb_mask)], rax
  mov dword [C(if_page_va)], 1
  jmp %$nowr
%$op_tlbp:
  CHECK_CU0
  mov eax, [C0(R3K_C0_ENTRYHI)]
  and eax, R3K_ENTRYHI_WMASK
  call r3k_tlb_find
  test ecx, ecx
  js %$tlbp_fail
  shl ecx, 8
  mov [C0(R3K_C0_INDEX)], ecx
  jmp %$nowr
%$tlbp_fail:
  or dword [C0(R3K_C0_INDEX)], R3K_INDEX_P
  jmp %$nowr
%$op_rfe:                                         ; pop the KU/IE stack: [3:0] = [5:2]
  CHECK_CU0
  mov eax, [STATUS]
  mov ecx, eax
  shr ecx, 2
  and ecx, 0xF
  and eax, ~0xF
  or eax, ecx
  mov [STATUS], eax
  call r3k_mode_changed
  jmp %$nowr

  COP1_OPS
  COPZ_OPS 2
  COPZ_OPS 3
%$done:

[section .rdata]
%$table: ADDRS
  ADDRS %$op_bubble, %$op_exc_fetch, %$op_ri, %$op_sll, %$op_srl, %$op_sra, %$op_sllv, %$op_srlv      ; 0-7
  ADDRS %$op_srav, %$op_jr, %$op_jalr, %$op_syscall, %$op_break, %$op_mfhi, %$op_mthi, %$op_mflo     ; 8-15
  ADDRS %$op_mtlo, %$op_mult, %$op_multu, %$op_div, %$op_divu, %$op_add, %$op_addu, %$op_sub          ; 16-23
  ADDRS %$op_subu, %$op_and, %$op_or, %$op_xor, %$op_nor, %$op_slt, %$op_sltu, %$op_bltz              ; 24-31
  ADDRS %$op_bgez, %$op_bltzal, %$op_bgezal, %$op_j, %$op_jal, %$op_beq, %$op_bne, %$op_blez          ; 32-39
  ADDRS %$op_bgtz, %$op_addi, %$op_addiu, %$op_slti, %$op_sltiu, %$op_andi, %$op_ori, %$op_xori       ; 40-47
  ADDRS %$op_lui, %$op_lb, %$op_lh, %$op_lwl, %$op_lw, %$op_lbu, %$op_lhu, %$op_lwr                   ; 48-55
  ADDRS %$op_sb, %$op_sh, %$op_swl, %$op_sw, %$op_swr, %$op_mfc0, %$op_mtc0, %$op_cfc0                ; 56-63
  ADDRS %$op_ctc0, %$op_bc0f, %$op_bc0t, %$op_tlbr, %$op_tlbwi, %$op_tlbwr, %$op_tlbp, %$op_rfe       ; 64-71
  ADDRS %$op_cop0, %$op_mfc1, %$op_mtc1, %$op_bc1f, %$op_bc1t, %$op_fpu                               ; 72-77
  ADDRS %$op_mfc2, %$op_mtc2, %$op_bc2f, %$op_bc2t, %$op_cop2                                         ; 78-82
  ADDRS %$op_mfc3, %$op_mtc3, %$op_bc3f, %$op_bc3t, %$op_cop3                                         ; 83-87
  ADDRS %$op_lwc1, %$op_cop2, %$op_cop3                                                               ; 88-90 LWCz
  ADDRS %$op_swc1, %$op_cop2, %$op_cop3                                                               ; 91-93 SWCz
  ADDRS %$op_cfc1, %$op_ctc1                                                                          ; 94-95
%$table_end: ADDRS
  times -(((%$table_end - %$table) != R3K_OP_COUNT * 8) & 1) db 0   ; (assert: one entry per operation id)

; The interrupt priority check (%$int): per operation id, which exceptions of its own the
; instruction can raise at ALU.
IC_INT  equ 0       ; none: an interrupt is taken
IC_GO   equ 1       ; always (EXC_FETCH, RI, Sys, Bp), or no instruction at all (a bubble)
IC_ADD  equ 2       ; Ov: rs + rt
IC_SUB  equ 3       ; Ov: rs - rt
IC_ADDI equ 4       ; Ov: rs + imm
IC_LD0  equ 5       ; loads, alignment mask 0 / 1 / 3: AdEL, TLBL (UTLB)
IC_LD1  equ 6
IC_LD3  equ 7
IC_ST0  equ 8       ; stores: AdES, TLBS (UTLB), Mod
IC_ST1  equ 9
IC_ST3  equ 10
IC_CU0  equ 11      ; COPz usability: CpU
IC_CU1  equ 12
IC_CU2  equ 13
IC_CU3  equ 14
IC_LWC1 equ 15      ; CpU, then as a word load / store
IC_SWC1 equ 16
[section .rdata]
%$own_class:
  db IC_GO,   IC_GO,   IC_GO,   IC_INT,  IC_INT,  IC_INT,  IC_INT,  IC_INT    ; 0-7    bubble EXC_FETCH RI sll srl sra sllv srlv
  db IC_INT,  IC_INT,  IC_INT,  IC_GO,   IC_GO,   IC_INT,  IC_INT,  IC_INT    ; 8-15   srav jr jalr syscall break mfhi mthi mflo
  db IC_INT,  IC_INT,  IC_INT,  IC_INT,  IC_INT,  IC_ADD,  IC_INT,  IC_SUB    ; 16-23  mtlo mult multu div divu add addu sub
  db IC_INT,  IC_INT,  IC_INT,  IC_INT,  IC_INT,  IC_INT,  IC_INT,  IC_INT    ; 24-31  subu and or xor nor slt sltu bltz
  db IC_INT,  IC_INT,  IC_INT,  IC_INT,  IC_INT,  IC_INT,  IC_INT,  IC_INT    ; 32-39  bgez bltzal bgezal j jal beq bne blez
  db IC_INT,  IC_ADDI, IC_INT,  IC_INT,  IC_INT,  IC_INT,  IC_INT,  IC_INT    ; 40-47  bgtz addi addiu slti sltiu andi ori xori
  db IC_INT,  IC_LD0,  IC_LD1,  IC_LD0,  IC_LD3,  IC_LD0,  IC_LD1,  IC_LD0    ; 48-55  lui lb lh lwl lw lbu lhu lwr
  db IC_ST0,  IC_ST1,  IC_ST0,  IC_ST3,  IC_ST0,  IC_CU0,  IC_CU0,  IC_CU0    ; 56-63  sb sh swl sw swr mfc0 mtc0 cfc0
  db IC_CU0,  IC_CU0,  IC_CU0,  IC_CU0,  IC_CU0,  IC_CU0,  IC_CU0,  IC_CU0    ; 64-71  ctc0 bc0f bc0t tlbr tlbwi tlbwr tlbp rfe
  db IC_CU0,  IC_CU1,  IC_CU1,  IC_CU1,  IC_CU1,  IC_CU1,  IC_CU2,  IC_CU2    ; 72-79  cop0 mfc1 mtc1 bc1f bc1t fpu mfc2 mtc2
  db IC_CU2,  IC_CU2,  IC_CU2,  IC_CU3,  IC_CU3,  IC_CU3,  IC_CU3,  IC_CU3    ; 80-87  bc2f bc2t cop2 mfc3 mtc3 bc3f bc3t cop3
  db IC_LWC1, IC_CU2,  IC_CU3,  IC_SWC1, IC_CU2,  IC_CU3,  IC_CU1,  IC_CU1    ; 88-95  lwc1 lwc2 lwc3 swc1 swc2 swc3 cfc1 ctc1
  times -((($ - %$own_class) != R3K_OP_COUNT) & 1) db 0   ; (assert: one entry per operation id)
%$own_table: ADDRS
  ADDRS %$int_take, %$go, %$own_add, %$own_sub, %$own_addi, %$own_ld0, %$own_ld1, %$own_ld3
  ADDRS %$own_st0, %$own_st1, %$own_st3, %$own_cu0, %$own_cu1, %$own_cu2, %$own_cu3, %$own_lwc1
  ADDRS %$own_swc1

[section .text$s]
; Interrupt requested.  Int is the lowest priority exception (section 5): an instruction in ALU
; that raises an exception of its own takes that one, and the interrupt stays pending.  So ask
; first, without side effects, whether the instruction would fault; if it would, it simply
; executes (and faults).  Otherwise it takes Int instead of executing.  A bubble is never
; interrupted: there is no instruction to be the EPC.
%$int:
  movzx ecx, byte [C(alu_pre) + 0]                ; op
  lea rax, [%$own_class]
  movzx eax, byte [rax + rcx]
  lea rcx, [%$own_table]
  jmp [rcx + rax*8]
%$own_add:
  movzx eax, byte [C(alu_pre) + 1]
  movzx ecx, byte [C(alu_pre) + 2]
  mov eax, [C(regs) + rax*4]
  add eax, [C(regs) + rcx*4]
  jo %$go                                         ; Ov
  jmp %$int_take
%$own_sub:
  movzx eax, byte [C(alu_pre) + 1]
  movzx ecx, byte [C(alu_pre) + 2]
  mov eax, [C(regs) + rax*4]
  sub eax, [C(regs) + rcx*4]
  jo %$go
  jmp %$int_take
%$own_addi:
  movzx eax, byte [C(alu_pre) + 1]
  mov eax, [C(regs) + rax*4]
  add eax, [C(alu_pre) + 4]
  jo %$go
  jmp %$int_take
%$own_cu0:                                        ; as CHECK_CU0
  test byte [STATUS], R3K_STATUS_KUC
  jz %$int_take
  test dword [STATUS], R3K_STATUS_CU0
  jz %$go
  jmp %$int_take
%$own_cu1:
  test dword [STATUS], 1 << (R3K_STATUS_CU_BIT + 1)
  jz %$go
  jmp %$int_take
%$own_cu2:
  test dword [STATUS], 1 << (R3K_STATUS_CU_BIT + 2)
  jz %$go
  jmp %$int_take
%$own_cu3:
  test dword [STATUS], 1 << (R3K_STATUS_CU_BIT + 3)
  jz %$go
  jmp %$int_take
%$own_lwc1:
  test dword [STATUS], 1 << (R3K_STATUS_CU_BIT + 1)
  jz %$go
%$own_ld3:
  mov edx, 3
  jmp %$own_load
%$own_ld1:
  mov edx, 1
  jmp %$own_load
%$own_ld0:
  xor edx, edx
%$own_load:
  xor r11d, r11d
  jmp %$own_mem
%$own_swc1:
  test dword [STATUS], 1 << (R3K_STATUS_CU_BIT + 1)
  jz %$go
%$own_st3:
  mov edx, 3
  jmp %$own_store
%$own_st1:
  mov edx, 1
  jmp %$own_store
%$own_st0:
  xor edx, edx
%$own_store:
  mov r11d, 1
%$own_mem:                                        ; edx = alignment mask, r11d = 0 load / 1 store
  movzx eax, byte [C(alu_pre) + 1]
  mov eax, [C(regs) + rax*4]
  add eax, [C(alu_pre) + 4]                       ; va = rs + imm
  test eax, edx
  jnz %$go                                        ; AdEL / AdES
  call r3k_dx_fault
  jc %$go                                         ; address error, TLB miss / invalid, Mod
%$int_take:
  call r3k_wb_cop0_now                            ; the MTC0 just ahead commits first (section
  cmp byte [C(int_req)], 0                        ; 6): if it masked the interrupt, the
  je %$go                                         ; instruction simply executes
  mov ebx, R3K_EXC_INT
; Exception at ALU: ebx = descriptor (ExcCode | R3K_XK_*), r8d = BadVAddr (if used).
%$exc:
  call r3k_wb_cop0_now                            ; (an older MTC0 commits before the push)
  mov esi, [C(alu_pc)]
  movzx edi, byte [C(alu_bd)]
  call r3k_exc_take
  inc qword [C(stat_exc_alu)]
  mov dword [C(mem_op)], MEMCTL_NONE
  jmp %$done
%$op_exc_fetch:                                   ; imm = fetch exception descriptor
  mov r8d, [C(alu_pc)]                            ; BadVAddr = the fetch address
  jmp %$exc
%$op_ri:
  mov ebx, R3K_EXC_RI
  jmp %$exc
%$op_syscall:
  mov ebx, R3K_EXC_SYS
  jmp %$exc
%$op_break:
  mov ebx, R3K_EXC_BP
  jmp %$exc
%$ov_exc:
  mov ebx, R3K_EXC_OV
  jmp %$exc
%$ade_load:
  mov r8d, eax
  mov ebx, R3K_EXC_ADEL | R3K_XK_BADVA
  jmp %$exc
%$ade_store:
  mov r8d, eax
  mov ebx, R3K_EXC_ADES | R3K_XK_BADVA
  jmp %$exc
%$cpu0_exc:
  mov ebx, R3K_EXC_CPU | (0 << R3K_XK_CE_SHIFT)
  jmp %$exc
%$cpu1_exc:
  mov ebx, R3K_EXC_CPU | (1 << R3K_XK_CE_SHIFT)
  jmp %$exc
%$cpu2_exc:
  mov ebx, R3K_EXC_CPU | (2 << R3K_XK_CE_SHIFT)
  jmp %$exc
%$cpu3_exc:
  mov ebx, R3K_EXC_CPU | (3 << R3K_XK_CE_SHIFT)
  jmp %$exc

;
; dxlate_slow: mapped translation or address error.
;   in:  eax = va, r10 = return address, r11d = 0 load / 1 store
;   out: ecx = pa, r8d = flags, at r10.  Or an exception through exc.
;   Preserves eax, edx, ebx, esi, edi.
;
%$dxlate_slow:
  cmp r8d, 3
  je %$dx_adde
  mov r9d, eax
  and r9d, R3K_PAGE_MASK
  mov ecx, [C0(R3K_C0_ENTRYHI)]
  and ecx, R3K_ENTRYHI_ASID
  or r9d, ecx                                     ; probe = VPN | ASID
  DTLB_SLOT ecx, eax, r8d
  mov r8d, eax
  and r8d, R3K_PAGE_MASK
  or r8d, [C(dprobe)]                             ; the key
  cmp r8d, [C(dtlb) + rcx + R3K_DTLB_KEY]
  jne %$dx_search
  mov r8d, [C(dtlb) + rcx + R3K_DTLB_LO]          ; cached: valid, as the TLB would find it
  jmp %$dx_valid
%$dx_search:
  push rdx
  push rax
  mov eax, r9d
  call r3k_tlb_find                               ; ecx = index or -1
  pop rax
  pop rdx
  test ecx, ecx
  js %$dx_miss
  mov r8d, [C(tlb_lo) + rcx*4]
  test r8d, R3K_ENTRYLO_V
  jz %$dx_invalid
  test dword [STATUS], R3K_STATUS_TS
  jnz %$dx_valid                                  ; (a multiple match: not cached)
  push rax                                        ; fill the data translation cache
  DTLB_SLOT ecx, eax, r9d
  and eax, R3K_PAGE_MASK
  or eax, [C(dprobe)]
  mov [C(dtlb) + rcx + R3K_DTLB_KEY], eax
  mov [C(dtlb) + rcx + R3K_DTLB_LO], r8d
  mov r9d, r8d
  xor r9d, [rsp]                                  ; (va)
  and r9d, R3K_PAGE_MASK
  mov [C(dtlb) + rcx + R3K_DTLB_XOR], r9d         ; VPN ^ PFN
  mov r9d, r8d
  shr r9d, 11
  and r9d, 1
  mov [C(dtlb) + rcx + R3K_DTLB_UNC], r9b         ; N → R3K_MEMF_UNCACHED
  pop rax
%$dx_valid:
  test r11d, r11d
  jz %$dx_ok
  test r8d, R3K_ENTRYLO_D
  jz %$dx_mod
%$dx_ok:
  mov ecx, r8d
  and ecx, R3K_PAGE_MASK
  mov r9d, eax
  and r9d, ~R3K_PAGE_MASK
  or ecx, r9d                                     ; pa
  shr r8d, 11
  and r8d, 1                                      ; N → R3K_MEMF_UNCACHED
  jmp r10
%$dx_adde:
  mov ebx, R3K_EXC_ADEL | R3K_XK_BADVA
  add ebx, r11d                                   ; ADES = ADEL + 1
  mov r8d, eax
  jmp %$exc
%$dx_miss:
  mov ebx, R3K_EXC_TLBL | R3K_XK_BADVA | R3K_XK_TLB
  add ebx, r11d                                   ; TLBS = TLBL + 1
  mov ecx, ebx
  or ecx, R3K_XK_UTLB
  test eax, eax
  cmovns ebx, ecx                                 ; kuseg miss: UTLB vector
  mov r8d, eax
  jmp %$exc
%$dx_invalid:
  mov ebx, R3K_EXC_TLBL | R3K_XK_BADVA | R3K_XK_TLB
  add ebx, r11d
  mov r8d, eax
  jmp %$exc
%$dx_mod:
  mov ebx, R3K_EXC_MOD | R3K_XK_BADVA | R3K_XK_TLB
  mov r8d, eax
  jmp %$exc
__SECT__
%pop
%endmacro


; ════════════════════════════════════════════════════════════════════════════════════════════════
;  STAGE 4: RD
; ════════════════════════════════════════════════════════════════════════════════════════════════
;
;  The fast path compares the tag in the I-cache entry IF chose with the tag IF expects and takes
;  the predecoded instruction.  Bubbles and fetch exceptions go through the same path: IF points
;  them at the CPU's fake entries, which always match.
;
;  Slow path: rd_tag bit 1 set = uncached fetch ((pa & PAGE) | 2): read one word, decode it on
;  the fly.  rd_tag bit 3 set = a cached fetch with the caches swapped ((pa & PAGE) | 8): the
;  D-cache RAM is the instruction cache - look the word up there (refilling irefill words on a
;  miss) and decode it on the fly.  Otherwise the tag mismatched.  A pending tag (the entry is a
;  word of an instruction stream that hasn't arrived) waits for the word and validates it.  Any
;  other mismatch is a miss: refill irefill words into the I-cache (predecoding each; with
;  istream on, the words after the missed one get pending tags and start a stream), then take
;  the predecoded form from the entry.  A bus error turns the instruction into an EXC_FETCH
;  carrying IBE and blocks IF.
;
%macro STAGE_RD 0
%push rd
  mov rdx, [C(rd_entry)]
  mov eax, [rdx]                                  ; tag stored in the I-cache entry
  cmp eax, [C(rd_tag)]
  jne %$slow
  mov rax, [rdx + 8]                              ; predecoded instruction
%$have:
  mov [C(alu_pre)], rax
  mov eax, [C(rd_pc)]                             ; (not as one qword: a branch at ALU has just
  mov [C(alu_pc)], eax                            ; byte-stored rd_bd, and a load spanning that
  movzx eax, byte [C(rd_bd)]                      ; store couldn't be forwarded from it - a
  mov [C(alu_bd)], al                             ; store-forwarding stall on every branch)

[section .text$s]
%$slow:
  test byte [C(rd_tag)], 2
  jnz %$uncached
  test byte [C(rd_tag)], R3K_TAG_SWAPPED
  jnz %$swapped
  mov ecx, [C(rd_tag)]
  or ecx, 4
  cmp eax, ecx
  je %$pending                                    ; a word of a stream, not arrived yet
  xor ecx, R3K_TAG_PBAD | 4
  cmp eax, ecx
  jne %$imiss
  or dword [STATUS], R3K_STATUS_PE                ; the instruction has bad parity: refetched
%$imiss:
  inc qword [C(stat_imiss)]
  cmp dword [C(istream)], 0
  jne %$stream
  mov ecx, [C(rd_pa)]
  mov edx, [C(irefill)]
  mov r10, [C(icache)]
  mov r11d, [C(icache_mask)]
  xor ebx, ebx                                    ; ebx = 0: I-cache layout (16 byte entries)
  mov byte [C(bus_ifetch)], 1
  call r3k_cache_refill
  mov byte [C(bus_ifetch)], 0
  test rax, rax
  js %$ibe
  STALL rax
  mov rdx, [C(rd_entry)]
  mov rax, [rdx + 8]
  jmp %$have
%$stream:                                         ; miss with instruction streaming
  call r3k_icache_refill_stream
  test rax, rax
  js %$ibe
  STALL rax
  mov rdx, [C(rd_entry)]
  mov rax, [rdx + 8]
  jmp %$have
%$pending:                                        ; rdx = entry: word j of the stream
  mov eax, [C(rd_pa)]
  sub eax, [C(strm_base)]
  shr eax, 2
  imul eax, [C(rd_word)]
  add rax, [C(strm_a0)]                           ; A[j]
  sub rax, r15
  jbe %$arrived
  STALL rax                                       ; a stream cycle
%$arrived:
  mov eax, [C(rd_tag)]
  mov [rdx], eax                                  ; the word is in the cache now
  cmp r15, [C(strm_end)]
  jae %$pending_done
  mov dword [C(if_page_va)], 1                    ; still streaming: IF must check every fetch
%$pending_done:
  mov rax, [rdx + 8]
  jmp %$have
%$uncached:
  mov ecx, [C(rd_pa)]
  mov edx, 1
  mov byte [C(bus_ifetch)], 1
  call r3k_bus_read_words
  mov byte [C(bus_ifetch)], 0
  test eax, eax
  js %$ibe
  mov edx, [C(rd_lat)]
  add eax, edx
  call r3k_wbuf_wait
  add rax, rdx
  STALL rax
  mov eax, [rsi]
  call r3k_predecode
  jmp %$have
%$swapped:                                        ; SwC = 1: the D-cache RAM holds instructions
  STREAM_STOP
  mov ecx, [C(rd_pa)]
  mov eax, ecx
  and eax, [C(dcache_mask)]
  mov r9, [C(dcache)]
  lea r9, [r9 + rax*2]
  mov eax, ecx
  and eax, R3K_PAGE_MASK
  or eax, 1
  cmp eax, [r9]
  je %$swapped_hit
  or eax, R3K_TAG_PBAD
  cmp eax, [r9]
  jne %$swapped_miss
  or dword [STATUS], R3K_STATUS_PE                ; bad parity: refetched
%$swapped_miss:
  inc qword [C(stat_imiss)]
  mov edx, [C(irefill)]                           ; an instruction miss: the I refill size
  mov r10, [C(dcache)]
  mov r11d, [C(dcache_mask)]
  mov ebx, 1                                      ; ebx = 1: D-cache layout
  mov byte [C(bus_ifetch)], 1
  call r3k_cache_refill
  mov byte [C(bus_ifetch)], 0
  test rax, rax
  js %$ibe
  STALL rax
  mov ecx, [C(rd_pa)]
  mov eax, ecx
  and eax, [C(dcache_mask)]
  mov r9, [C(dcache)]
  lea r9, [r9 + rax*2]
%$swapped_hit:
  mov eax, [r9 + 4]
  call r3k_predecode                              ; (the D-cache keeps no predecoded form)
  jmp %$have
%$ibe:
  mov byte [C(if_blocked)], 1
  mov dword [C(if_page_va)], 1
  mov rax, (R3K_FEXC_IBE << 32) | R3K_PRE_BUBBLE | R3K_OP_EXC_FETCH
  jmp %$have
__SECT__
%pop
%endmacro


; ════════════════════════════════════════════════════════════════════════════════════════════════
;  STAGE 5: IF
; ════════════════════════════════════════════════════════════════════════════════════════════════
;
;  Fast path: the fetch pc is inside the fetch window (r3k.inc, r3k_t.if_page_*): no translation.
;
;  Slow path:
;    blocked                 deliver a bubble (a fetch faulted and its exception isn't taken yet)
;    pc & 3                  AdEL                                    (only JR/JALR can do this)
;    user mode, pc >= 2GB    AdEL
;    kseg0 / kseg1           window = the whole segment
;    kuseg / kseg2           micro-TLB lookup (2 entries, current ASID).  On a miss: 1 stall
;                            cycle, then the TLB: a valid match is copied into the LRU micro-TLB
;                            entry; an invalid match is TLBL; no match is UTLB-TLBL for kuseg,
;                            TLBL for kseg2.  window = the page.
;  Cached fetches made while SwC = 1 get the expected tag form R3K_TAG_SWAPPED, which never
;  matches: RD's slow path fetches them from the D-cache RAM (r3k.inc section 4).
;
%if r3k_t.rd_bd != r3k_t.rd_pc + 4
  %error "IF writes rd_pc and rd_bd as one qword: keep rd_bd right after rd_pc"
%endif
%macro STAGE_IF 0
%push if
  mov eax, r13d
  mov ecx, eax
  and ecx, [C(if_page_mask)]
  cmp ecx, [C(if_page_va)]
  jne %$slow
%$fast:
  mov ecx, eax
  xor ecx, [C(if_page_xor)]                       ; pa
  mov edx, ecx
  and edx, [C(icache_mask)]
  shl edx, 2                                      ; 16 byte entries, 4 bytes of data each
  add rdx, [C(icache)]
  mov [C(rd_entry)], rdx
  mov edx, ecx
  and edx, R3K_PAGE_MASK
  or edx, [C(if_page_tagor)]
  mov [C(rd_tag)], edx
  mov [C(rd_pc)], rax                             ; and rd_bd = 0 (rax = pc, zero-extended)
  mov [C(rd_pa)], ecx
  add r13d, 4
%$done:

[section .text$s]
%$slow:
  ; During a stream every fetch comes here: the next sequential word continues it, anything
  ; else (taken branch, jump, exception vector) is a stop event.
  cmp r15, [C(strm_end)]
  jae %$no_stream
  cmp eax, [C(strm_next)]
  jne %$stream_stop
  add dword [C(strm_next)], 4
  jmp %$no_stream
%$stream_stop:
  call r3k_stream_stop
%$no_stream:
  cmp byte [C(if_blocked)], 0
  jne %$bubble
  test eax, 3
  jnz %$adel
  mov ecx, [STATUS]
  test ecx, R3K_STATUS_KUC
  jz %$kernel
  test eax, eax
  js %$adel
%$kernel:
  mov edx, eax
  shr edx, 29
  cmp edx, 4
  je %$kseg0
  cmp edx, 5
  je %$kseg1
  ; mapped: micro-TLB
  mov edx, eax
  and edx, R3K_PAGE_MASK
  mov r8d, [C0(R3K_C0_ENTRYHI)]
  and r8d, R3K_ENTRYHI_ASID
  or edx, r8d                                     ; probe = VPN | ASID
  mov r9d, [C(utlb_mru)]
  mov r8d, edx
  xor r8d, [C(utlb_hi) + r9*4]
  test r8d, [C(utlb_mask) + r9*4]
  jz %$utlb_hit
  xor r9d, 1
  mov r8d, edx
  xor r8d, [C(utlb_hi) + r9*4]
  test r8d, [C(utlb_mask) + r9*4]
  jz %$utlb_hit_other
  ; micro-TLB miss: one stall cycle to refill from the TLB (a stop event for a stream)
  STREAM_STOP
  mov r8d, 1
  STALL r8
  push rax
  mov eax, edx
  call r3k_tlb_find                               ; ecx = index or -1
  pop rax
  test ecx, ecx
  js %$tlb_miss
  mov r8d, [C(tlb_lo) + rcx*4]
  test r8d, R3K_ENTRYLO_V
  jz %$tlb_invalid
  mov r9d, [C(utlb_mru)]
  xor r9d, 1                                      ; replace the LRU entry
  mov r10d, [C(tlb_hi) + rcx*4]
  mov [C(utlb_hi) + r9*4], r10d
  mov r10d, [C(tlb_mask) + rcx*4]
  mov [C(utlb_mask) + r9*4], r10d
  mov [C(utlb_lo) + r9*4], r8d
%$utlb_hit_other:
  mov [C(utlb_mru)], r9d
%$utlb_hit:
  mov r8d, [C(utlb_lo) + r9*4]                    ; EntryLo
  mov edx, eax
  and edx, R3K_PAGE_MASK
  mov [C(if_page_va)], edx
  mov dword [C(if_page_mask)], R3K_PAGE_MASK
  mov r9d, r8d
  and r9d, R3K_PAGE_MASK
  xor edx, r9d
  mov [C(if_page_xor)], edx
  mov edx, 1
  mov r9d, 2
  test r8d, R3K_ENTRYLO_N
  cmovnz edx, r9d
  jmp %$tagor
%$kseg0:
  mov dword [C(if_page_va)], R3K_KSEG0
  mov dword [C(if_page_mask)], 0xE0000000
  mov dword [C(if_page_xor)], R3K_KSEG0
  mov edx, 1
  jmp %$tagor
%$kseg1:
  mov dword [C(if_page_va)], R3K_KSEG1
  mov dword [C(if_page_mask)], 0xE0000000
  mov dword [C(if_page_xor)], R3K_KSEG1
  mov edx, 2
%$tagor:                                          ; edx = 1 cached, 2 uncached
  mov r9d, R3K_TAG_SWAPPED
  cmp edx, 1
  jne %$tagor_set
  test dword [STATUS], R3K_STATUS_SWC
  cmovnz edx, r9d                                 ; cached, caches swapped
%$tagor_set:
  mov [C(if_page_tagor)], edx
  jmp %$fast
%$tlb_miss:
  mov ecx, R3K_FEXC_TLBL
  mov edx, R3K_FEXC_UTLBL
  test eax, eax
  cmovns ecx, edx                                 ; kuseg: the UTLB vector
  jmp %$fault
%$tlb_invalid:
  mov ecx, R3K_FEXC_TLBL
  jmp %$fault
%$adel:
  mov ecx, R3K_FEXC_ADEL
%$fault:
  ; The faulting fetch becomes an EXC_FETCH op (imm = descriptor); its pc is the BadVAddr.
  mov dword [C(fake_fexc) + 8], (R3K_REG_SINK << 24) | R3K_OP_EXC_FETCH
  mov [C(fake_fexc) + 12], ecx
  lea rdx, [C(fake_fexc)]
  mov [C(rd_entry)], rdx
  mov dword [C(rd_tag)], R3K_TAG_FAKE
  mov [C(rd_pc)], eax
  mov byte [C(rd_bd)], 0
  mov byte [C(if_blocked)], 1
  mov dword [C(if_page_va)], 1
  jmp %$done
%$bubble:
  lea rdx, [C(fake_bubble)]
  mov [C(rd_entry)], rdx
  mov dword [C(rd_tag)], R3K_TAG_FAKE
  mov byte [C(rd_bd)], 0
  jmp %$done
__SECT__
%pop
%endmacro


; ════════════════════════════════════════════════════════════════════════════════════════════════
;  u64 r3k_run(r3k_t *cpu, u64 cycles)
; ════════════════════════════════════════════════════════════════════════════════════════════════
r3k_run:
  push rbx
  push rbp
  push rdi
  push rsi
  push r12
  push r13
  push r14
  push r15
  sub rsp, 8                                      ; 8 pushes + return address = 72: realign to 16
  lea rbp, [rcx + R3K_MID]
  mov r15, [C(now)]
  lea r14, [r15 + rdx]
  mov r13d, [C(fetch_pc)]
  push r15                                        ; [rsp] = cycle at entry (for the return value)
  sub rsp, 8
  vstmxcsr [C(host_mxcsr)]                        ; (r3k_fpu_op keeps the guest's loaded)
  call r3k_fp_rm_load                             ; the guest's rounding mode, for the run
  jmp .gate

; ── the general loop ────────────────────────────────────────────────────────────────────────────
;  (.x_*: where the fused loop hands over a cycle it can't finish - see below)
align 64
.cycle:
  STAGE_WB
.x_mem:
  STAGE_MEM
.x_alu:
  STAGE_ALU
.x_rd:
  STAGE_RD
.x_if:
  STAGE_IF
  inc r15
  cmp r15, r14
  jae .done
.gate:                                            ; can the next cycle run in the fused loop?
  cmp byte [C(int_req)], 0
  jne .cycle
  test dword [STATUS], R3K_STATUS_ISC | R3K_STATUS_SWC | R3K_STATUS_PZ
  jnz .cycle
  cmp r15, [C(strm_end)]
  jb .cycle
  cmp byte [C(if_blocked)], 0
  jne .cycle
  test byte [C(rd_tag)], R3K_TAG_UNCACHED | R3K_TAG_SWAPPED   ; (and R3K_TAG_FAKE)
  jnz .cycle
  jmp r3k_fused.f_enter

.done:
  vldmxcsr [C(host_mxcsr)]                        ; (whatever flags the R3010 operations left)
  mov dword [C(fp_mxcsr)], 0
  mov [C(now)], r15
  mov [C(fetch_pc)], r13d
  mov rax, r15
  sub rax, [C(stat_stall)]
  sub rax, [C(stat_bubble)]
  sub rax, [C(stat_exc_alu)]
  mov [C(stat_instret)], rax
  add rsp, 8
  pop rax
  neg rax
  add rax, r15                                    ; cycles elapsed
  add rsp, 8
  pop r15
  pop r14
  pop r13
  pop r12
  pop rsi
  pop rdi
  pop rbp
  pop rbx
  ret


; ════════════════════════════════════════════════════════════════════════════════════════════════
;  The fused loop
; ════════════════════════════════════════════════════════════════════════════════════════════════
;
;  The general loop runs each stage as a separate step that reads its latch from r3k_t and
;  writes the next one - a long path (docs/r3k.md has its length), most of it generality
;  few cycles need.  The fused loop runs the same five stages, in the same order and with the
;  same effects, for the common cases only, with L_rd and L_alu in host registers:
;
;      r12   rd_entry         the I-cache entry IF chose for the instruction in RD
;      edi   rd_pc
;      rbx   → alu_pre        the predecoded form of the instruction in ALU: its I-cache entry
;                             + 8, not a copy (nothing the fused loop runs writes the I-cache),
;                             or r3k_t.alu_pre itself
;      esi   alu_pc
;      (rbp, r15, r14, r13d as in the general loop)
;
;  Everything else - rd_tag, alu_bd, L_mem, L_wb - stays in r3k_t.  rd_bd is 0 at every cycle
;  boundary (IF clears it), and the fused loop never sets it: a branch's handler passes "the
;  next instruction is in a delay slot" straight to RD, which writes alu_bd.  rd_pa is only
;  needed by RD's slow paths, and is rd_pc ^ if_page_xor.
;
;  What it relies on, checked when it is entered (.gate), and which nothing it runs changes:
;      int_req = 0                    ALU needn't look for interrupts.  A bus callback (a write,
;                                     a D-cache refill) or an R3010 operation can raise one: the
;                                     loop looks again after each.
;      Status.IsC = SwC = PZ = 0      loads and stores are plain D-cache accesses
;      no instruction stream          IF and RD have no stream cases (strm_end <= now)
;      IF not blocked, L_rd a cached fetch
;
;  Sequential fetch.  IF fetches pc + 4 after pc unless ALU redirected it in the same cycle.
;  Inside one page, that fetch is in the same fetch window, has the same expected tag, and its
;  I-cache entry is the next one: IF only steps r12, up to f_limit (the entry after the page's,
;  or the I-cache's, last).  A redirect (a taken branch or jump; their handlers know) or reaching
;  f_limit runs IF's whole fast path (.f_if_full).
;
;  Everything else leaves the fused loop for the general one at the stage boundary where it was
;  met: the registers are written back to r3k_t (F_SPILL), which then holds exactly what the
;  general loop would have had there, and execution goes on at that stage of the general loop
;  (.x_mem, .x_alu, .x_rd, .x_if).  The stage that can't be finished has done nothing the
;  general stage would then do differently - a handler gives up before its first side effect
;  (LWC1/SWC1: after an interlock stall, which the general stage then finds already over) - and
;  the general stage does it from the start.  A few cases finish their stage here and hand over
;  at the next boundary: a DBE on a D-cache refill, an R3010 trap taken as Int, a CTC1, R3010
;  operation or RFE that raised int_req.  WB never leaves.  Exceptions at ALU are taken here
;  (.f_exc) and the fused loop goes on, fetching the vector.  The general loop comes back at the
;  end of a cycle where .gate passes.
;
;      left at   for
;      MEM       an uncached load; after an MTC0 commit that raised int_req or set IsC/SwC/PZ
;      ALU       an interrupt (raised by a bus access); COP2, COP3; JR/JALR to a misaligned
;                address; a fetch exception reaching ALU (IF is blocked then: never entered)
;      RD        an I-cache miss (they start instruction streams)
;      IF        a fetch exception, a fetch from an uncached address
;
;  ALU handlers (.fa_*) are entered with ecx = op, r8d = regs[rs], r9d = regs[rt], edx = dst,
;  r10d = imm, and rax, rcx, rdx, r8-r11 free.  They end at a tail that writes L_mem's control
;  dword (and the early register write) and moves L_rd up:
;      .f_wr   / .f_nowr      the next instruction isn't in a delay slot; sequential fetch
;      .f_wr_b / .f_nowr_b    it is (a branch not taken); sequential fetch
;      .f_wr_j / .f_nowr_j    it is, and IF fetches from r13d (taken branch, jump)
;

; ── the R3010's fast-mode exactness tests (also used inline by the fused loop: FFA) ─────────
; FX_I_IF_NZ reg: ecx = R3K_FX_I if reg != ±0, else 0.  Clobbers reg, r11.
%macro FX_I_IF_NZ 1
  xor ecx, ecx
  mov r11d, R3K_FX_I
  add %1, %1                                      ; (the sign out)
  cmovnz ecx, r11d
%endmacro
; FX_I_IF_NE xa, xb: ecx = R3K_FX_I if the doubles differ (neither is a NaN).  Clobbers r11.
%macro FX_I_IF_NE 2
  xor ecx, ecx
  mov r11d, R3K_FX_I
  vucomisd %1, %2
  cmovne ecx, r11d
%endmacro

; The exactness tests (fast mode): xmm0, xmm1 = a, b; xmm2 = the result.  Out: ecx.
; They round to nearest, whatever the guest's mode is: IN_RN MACRO ARGUMENTS has the macro's instructions do that
; by AVX-512's embedded rounding (RN_SAE), or without it by another MXCSR meanwhile.
%macro IN_RN 1+
  V4
  %define RN_SAE , {rn-sae}
  %1
  V4_ELSE
  %define RN_SAE
  sub rsp, 8
  vstmxcsr [rsp]
  vldmxcsr [mxcsr_rn]
  %1
  vldmxcsr [rsp]
  add rsp, 8
  V4_END
%endmacro
%macro EXACT_add 1                                ; %1 = s / d.  TwoSum
  vadds%1 xmm3, xmm0, xmm1 RN_SAE                 ; s
  vsubs%1 xmm4, xmm3, xmm0 RN_SAE                 ; b' = s - a
  vsubs%1 xmm5, xmm3, xmm4 RN_SAE                 ; a' = s - b'
  vsubs%1 xmm4, xmm1, xmm4 RN_SAE                 ; b - b'
  vsubs%1 xmm5, xmm0, xmm5 RN_SAE                 ; a - a'
  vadds%1 xmm4, xmm4, xmm5 RN_SAE                 ; e
%endmacro
%macro EXACT_sub 1                                ; TwoSum of a and -b
  vsubs%1 xmm3, xmm0, xmm1 RN_SAE                 ; s = a - b
  vsubs%1 xmm4, xmm0, xmm3 RN_SAE                 ; b' = a - s
  vadds%1 xmm5, xmm3, xmm4 RN_SAE                 ; a' = s + b'
  vsubs%1 xmm4, xmm4, xmm1 RN_SAE                 ; b' - b
  vsubs%1 xmm5, xmm0, xmm5 RN_SAE                 ; a - a'
  vadds%1 xmm4, xmm4, xmm5 RN_SAE                 ; e
%endmacro
%macro EXACT_mul_d 0
  vmulsd xmm3, xmm0, xmm1 RN_SAE                  ; p
  vmovapd xmm4, xmm0
  vfmsub213sd xmm4, xmm1, xmm3 RN_SAE             ; a * b - p, exactly
%endmacro
%macro EXACT_div_d 0
  vdivsd xmm3, xmm0, xmm1 RN_SAE                  ; q
  vmovapd xmm4, xmm3
  vfnmadd213sd xmm4, xmm1, xmm0 RN_SAE            ; a - q * b, exactly
%endmacro
%macro EXACT_S 1                                  ; ADD/SUB/MUL/DIV.S
%ifidn %1, add
  IN_RN EXACT_add s
  vmovd r10d, xmm4
  FX_I_IF_NZ r10d
%elifidn %1, sub
  IN_RN EXACT_sub s
  vmovd r10d, xmm4
  FX_I_IF_NZ r10d
%elifidn %1, mul
  vcvtss2sd xmm3, xmm3, xmm0
  vcvtss2sd xmm4, xmm4, xmm1
  vmulsd xmm3, xmm3, xmm4                         ; a * b, exactly
  vcvtss2sd xmm4, xmm4, xmm2
  FX_I_IF_NE xmm3, xmm4
%else
  vcvtss2sd xmm3, xmm3, xmm2
  vcvtss2sd xmm4, xmm4, xmm1
  vmulsd xmm3, xmm3, xmm4                         ; r * b, exactly
  vcvtss2sd xmm4, xmm4, xmm0
  FX_I_IF_NE xmm3, xmm4                           ; a / b exact iff r * b = a
%endif
%endmacro
%macro EXACT_D 1                                  ; ADD/SUB/MUL/DIV.D
%ifidn %1, add
  IN_RN EXACT_add d
%elifidn %1, sub
  IN_RN EXACT_sub d
%elifidn %1, mul
  IN_RN EXACT_mul_d
%else
  IN_RN EXACT_div_d
%endif
  vmovq r10, xmm4
  FX_I_IF_NZ r10
%endmacro

; F_SPILL: write the fused loop's registers back into r3k_t.  Clobbers rax.
%macro F_SPILL 0
  mov [C(rd_entry)], r12
  mov rax, [rbx]
  mov [C(alu_pre)], rax
  mov [C(alu_pc)], esi
  mov [C(rd_pc)], edi
  mov eax, edi
  xor eax, [C(if_page_xor)]
  mov [C(rd_pa)], eax
%endmacro

; F_DXLATE (ALU, loads and stores): DXLATE for the fused loop.  in: eax = va.  out: ecx = pa,
; r11d = R3K_MEMF_*.  The data translation cache first: a key match is a cached mapped address
; (pa and N from the entry's xor and N), the common case.  Otherwise the segment: unmapped, an
; address error, or mapped and the TLB (.f_dtlb, which fills the cache as dxlate_slow does).  An
; address error, no valid match or a store to a clean page is the instruction's exception
; (.f_exc).  Preserves eax, edx, r8d, r9d; clobbers r10.
%macro F_DXLATE 1                                 ; %1: 0 = load, 1 = store
  DTLB_SLOT ecx, eax, r11d
  mov r11d, eax
  and r11d, R3K_PAGE_MASK
  or r11d, [C(dprobe)]                            ; the key
  cmp r11d, [C(dtlb) + rcx + R3K_DTLB_KEY]
  jne %%other                                     ; (a match: a mapped address, cached)
%if %1
  test byte [C(dtlb) + rcx + R3K_DTLB_LO + 1], R3K_ENTRYLO_D >> 8
  jz %%mod                                        ; a clean page
%endif
  movzx r11d, byte [C(dtlb) + rcx + R3K_DTLB_UNC] ; R3K_MEMF_UNCACHED
  mov ecx, [C(dtlb) + rcx + R3K_DTLB_XOR]
  xor ecx, eax                                    ; pa (worked out when the entry was filled)
%%done:
[section .text$s]
%%other:                                          ; the segment decides
  mov ecx, eax
  shr ecx, 29
  movzx r11d, byte [C(dseg_kind) + rcx]
  cmp r11d, 1
  ja %%mapped
  mov ecx, eax
  and ecx, R3K_UNMAPPED_PA_MASK
  jmp %%done
%%mapped:
  cmp r11d, 3
  je %%ade                                        ; address error
  call .f_dtlb                                    ; not cached: the TLB
  jc %%exc
%%valid:                                          ; r11d = EntryLo
%if %1
  test r11d, R3K_ENTRYLO_D
  jz %%mod
%endif
  mov ecx, r11d
  and ecx, R3K_PAGE_MASK
  mov r10d, eax
  and r10d, ~R3K_PAGE_MASK
  or ecx, r10d                                    ; pa
  shr r11d, 11
  and r11d, 1                                     ; N → R3K_MEMF_UNCACHED
  jmp %%done
%%exc:
%if %1
  inc r11d                                        ; TLBS = TLBL + 1
%endif
  mov ebx, r11d
  mov r8d, eax
  jmp .f_exc
%%ade:
  mov ebx, (R3K_EXC_ADEL + %1) | R3K_XK_BADVA     ; ADES = ADEL + 1
  mov r8d, eax
  jmp .f_exc
%if %1
%%mod:
  mov ebx, R3K_EXC_MOD | R3K_XK_BADVA | R3K_XK_TLB
  mov r8d, eax
  jmp .f_exc
%endif
__SECT__
%endmacro

; F_WBUF (MEM, stores): STAGE_MEM's write buffer - stall until a slot is free, take it.  out:
; rdx = the cycle the write completes on the bus.  Clobbers rax, rcx.
%macro F_WBUF 0
  mov eax, [C(wbuf_head)]
  mov rdx, [C(wbuf_done) + rax*8]
  sub rdx, r15
  jbe %%slot
  STALL rdx                                       ; write buffer full
%%slot:
  mov rdx, [C(wbuf_last)]
  cmp rdx, r15
  cmovb rdx, r15                                  ; start = max(now, last)
  mov ecx, [C(wr_lat)]
  add rdx, rcx                                    ; done
  mov [C(wbuf_done) + rax*8], rdx
  mov [C(wbuf_last)], rdx
  inc eax
  and eax, 3
  mov [C(wbuf_head)], eax
%endmacro

; F_DISPATCH: ALU - decode the instruction rbx points at and jump to its handler.  Expanded at the
; end of every path that leads to the next ALU (threaded: a jump fewer each time, which is what
; the front end gains from - pass 9).
%macro F_DISPATCH 0
  movzx ecx, byte [rbx]
  movzx r8d, byte [rbx + 1]
  movzx r9d, byte [rbx + 2]
  movzx edx, byte [rbx + 3]
  mov r10d, [rbx + 4]
  mov r8d, [C(regs) + r8*4]
  mov r9d, [C(regs) + r9*4]
  jmp [C(f_disp) + rcx*8]                         ; (r3k_t's copy of .f_table)
%endmacro

; F_WBSET kind: L_wb = (kind, mem_dst, eax) after a load (or MFCz/MTC1) at MEM, then ALU.
%macro F_WBSET 1
  mov [C(wb_data)], eax
  movzx eax, byte [C(mem_dst)]
  shl eax, 8
  or eax, %1
  mov [C(wb_kind)], ax                            ; wb_kind + wb_reg
  cmp byte [C(int_req)], 0                        ; (a refill's bus read may have raised one)
  jne .f_x_alu
  F_DISPATCH
%endmacro

; F_NEXT kind: the end of an ALU handler, threaded: its tail (kind: wr = eax to dst edx and
; the early write, nowr = no register, nowr_b = no register and the next instruction is in a
; delay slot, rd0 = L_mem already written, rdn = written, without an access - an R3010
; operation's early write: no MEM check), RD, the sequential IF, the cycle's end, the next
; cycle's WB and MEM checks, its decode and its dispatch - a copy at the end of every handler,
; the same as .f_wr ... .f_alu, so that each handler has its own indirect jump and the branch
; predictor learns what follows what.  Only the commonest instructions have one: it is 140 bytes.
; The others, a taken branch, a page crossing and everything rarer jump into the shared code.
%macro F_NEXT 1
%ifidn %1, wr
  mov [C(regs) + rdx*4], eax
  shl edx, 16
  mov [C(mem_op)], edx
%elifidn %1, rd0
%elifidn %1, rdn
%else
  mov dword [C(mem_op)], MEMCTL_NONE
%endif
%ifidn %1, nowr_b
  mov byte [C(alu_bd)], 1
%else
  mov byte [C(alu_bd)], 0
%endif
  mov eax, [C(rd_tag)]                            ; RD
  cmp eax, [r12]
  jne .f_x_rd
  lea rbx, [r12 + 8]
  mov esi, edi
  add r12, 16                                     ; IF, sequential
  cmp r12, [C(f_limit)]
  jae .f_if_full
  mov edi, r13d
  add r13d, 4
  inc r15
  cmp r15, r14
  jae .f_x_end
  cmp byte [C(wb_kind)], R3K_WB_NONE              ; WB
  jne .f_wb
%ifnidn %1, rdn
  cmp byte [C(mem_op)], R3K_MEM_NONE              ; MEM
  jne .f_mem
%endif
  F_DISPATCH                                      ; ALU
%endmacro

; F_BR cc: the end of a conditional branch's handler, cc = the condition for not taken (then the
; next instruction is the delay slot, sequential: F_NEXT nowr_b); taken: the redirect.
%macro F_BR 1
  j%-1 .f_taken
  F_NEXT nowr_b
%endmacro
%macro F_BR_SHARED 1                              ; (the rarer ones)
  j%-1 .f_taken
  jmp .f_nowr_b
%endmacro

; F_LOAD op, alignment mask: a load's address and its translation, and L_mem.  op: R3K_MEM_*, or r8d
; with its mem_op (the shared one, .f_load: F_LOAD_SHARED jumps there)
;   A shared end stands behind the commonest of those that share it, which so has it without a jump:
; the load's behind LBU, 4.4% of the time that IRIX's kernel takes here, the store's behind SB.
; While LBU jumped as well the core was 0.8% slower (MEASURED 2026-12-29; docs/tuning.md "The
; interpreter's handlers").
%define F_MEM_OP(op) ((R3K_REG_SINK << 16) | (op))
%macro F_LOAD_VA 1
  lea eax, [r8 + r10]
%if %1
  test eax, %1
  jnz .f_adel
%endif
%endmacro
%macro F_LOAD_TAIL 1
  F_DXLATE 0
  mov [C(mem_pa)], ecx
  mov [C(mem_flags)], r11b
  movzx eax, byte [C(alu_bd)]
  shl eax, 24
  shl edx, 8
  or eax, edx
  or eax, %1
  mov [C(mem_op)], eax                            ; mem_ctl: op, dst, no early write, bd
  mov [C(mem_pc)], esi
  F_NEXT rd0
%endmacro
%macro F_LOAD 2
  F_LOAD_VA %2
  F_LOAD_TAIL F_MEM_OP(%1)
%endmacro
%macro F_LOAD_SHARED 2
  F_LOAD_VA %2
  mov r8d, F_MEM_OP(%1)
  jmp .f_load
%endmacro

; F_STORE op: r9d = positioned data, r8d = byte enables, eax = va; op = mem_op's value
%macro F_STORE 1
  F_DXLATE 1
  mov [C(mem_pa)], ecx
  mov [C(mem_flags)], r11b
  mov [C(mem_data)], r9d
  mov [C(mem_be)], r8b
  mov dword [C(mem_op)], %1
  F_NEXT rd0
%endmacro

; F_DCACHE_HIT (MEM, loads): eax = the word at mem_pa from the D-cache, ecx = mem_pa.  A hit clears
; Status.CM; a miss refills (.f_dmiss).  Uncached: leave for the general MEM.  Clobbers r8-r11.
; With an argument: .f_dhit, the same as a routine, whose ways out drop its return address.
%macro F_DCACHE_HIT 0-1
  mov ecx, [C(mem_pa)]
  test byte [C(mem_flags)], R3K_MEMF_UNCACHED
%if %0
  jnz .f_dhit_x_mem
%else
  jnz .f_x_mem
%endif
  mov eax, ecx
  and eax, [C(dcache_mask)]
  mov r9, [C(dcache)]
  lea r9, [r9 + rax*2]
  mov eax, ecx
  and eax, R3K_PAGE_MASK
  or eax, 1
  cmp eax, [r9]
  jne %%miss
  test dword [STATUS], R3K_STATUS_CM
  jz %%cm
  and dword [STATUS], ~R3K_STATUS_CM
%%cm:
  mov eax, [r9 + 4]
%%have:
[section .text$s]
%%miss:
%if %0
  push rax                                        ; (aligned as .f_dmiss wants it)
  call .f_dmiss
  pop r8
  jc .f_dhit_dbe
%else
  call .f_dmiss
  jc .f_dbe
%endif
  jmp %%have
__SECT__
%endmacro

; F_FP_WAIT src: stall until cycle src - FP_WAIT, and the HI/LO interlock, for the fused loop (no
; stream to stop).  Clobbers rax.
%macro F_FP_WAIT 1
  mov rax, %1
  sub rax, r15
  jbe %%ready
  STALL rax
%%ready:
%endmacro

%macro F_FP_COND 0                                ; FP_COND ecx
  mov ecx, [C(fcr31)]
  shr ecx, 23
  and ecx, 1
  cmp r15, [C(fp_cready)]
  jae %%now
  mov ecx, [C(fp_cold)]
%%now:
%endmacro

%macro F_CU0 0                                    ; CHECK_CU0
  test byte [STATUS], R3K_STATUS_KUC
  jz %%ok
  test dword [STATUS], R3K_STATUS_CU0
  jz .f_cpu0
%%ok:
%endmacro

%macro F_CU1 0                                    ; CHECK_CUZ 1
  test dword [STATUS], 1 << (R3K_STATUS_CU_BIT + 1)
  jz .f_cpu1
%endmacro

r3k_fused:                                        ; (a symbol of its own only for profilers)
; ── entry (from .gate, at a cycle boundary) ─────────────────────────────────────────────────────
.f_enter:
  mov r12, [C(rd_entry)]
  lea rbx, [C(alu_pre)]
  mov esi, [C(alu_pc)]
  mov edi, [C(rd_pc)]
  mov qword [C(f_limit)], 0                       ; IF's first fetch: the whole fast path, ...
  mov eax, edi
  and eax, [C(if_page_mask)]
  cmp eax, [C(if_page_va)]
  jne .f_cycle
  mov eax, [C(rd_pa)]                             ; ... unless L_rd's page is still the window
  or eax, ~R3K_PAGE_MASK & ~3
  and eax, [C(icache_mask)]
  mov rcx, [C(icache)]
  lea rax, [rcx + rax*4 + 16]
  mov [C(f_limit)], rax
  jmp .f_cycle

; ── the cycle ───────────────────────────────────────────────────────────────────────────────────
align 64
.f_nowr:                                          ; L_mem: no access, no early write
  mov dword [C(mem_op)], MEMCTL_NONE
  jmp .f_rd0
.f_wr:                                            ; eax = result, edx = dst: the early write
  mov [C(regs) + rdx*4], eax
  shl edx, 16
  mov [C(mem_op)], edx
.f_rd0:
  mov byte [C(alu_bd)], 0
.f_rd:                                            ; RD
  mov eax, [C(rd_tag)]
  cmp eax, [r12]
  jne .f_x_rd
  lea rbx, [r12 + 8]
  mov esi, edi
.f_if:                                            ; IF, sequential
  add r12, 16
  cmp r12, [C(f_limit)]
  jae .f_if_full
  mov edi, r13d
  add r13d, 4
.f_end:
  inc r15
  cmp r15, r14
  jae .f_x_end
.f_cycle:
  cmp byte [C(wb_kind)], R3K_WB_NONE              ; WB
  jne .f_wb
.f_mem_chk:
  cmp byte [C(mem_op)], R3K_MEM_NONE              ; MEM
  jne .f_mem
.f_alu:                                           ; ALU
  F_DISPATCH

.f_wr_b:                                          ; delay slot, sequential fetch
  mov [C(regs) + rdx*4], eax
  shl edx, 16
  mov [C(mem_op)], edx
  mov byte [C(alu_bd)], 1
  jmp .f_rd
.f_nowr_b:
  mov dword [C(mem_op)], MEMCTL_NONE
  mov byte [C(alu_bd)], 1
  jmp .f_rd
.f_taken:                                         ; a branch
  lea r13d, [rsi + r10 + 4]                       ; alu_pc + 4 + offset
  jmp .f_nowr_j
.f_wr_j:                                          ; delay slot, IF redirected
  mov [C(regs) + rdx*4], eax
  shl edx, 16
  mov [C(mem_op)], edx
  jmp .f_rdj
.f_nowr_j:
  mov dword [C(mem_op)], MEMCTL_NONE
.f_rdj:
  mov byte [C(alu_bd)], 1
  mov eax, [C(rd_tag)]                            ; RD
  cmp eax, [r12]
  jne .f_x_rd
  lea rbx, [r12 + 8]
  mov esi, edi
.f_if_full:                                       ; IF: the fast path of STAGE_IF
  mov eax, r13d
  mov ecx, eax
  and ecx, [C(if_page_mask)]
  cmp ecx, [C(if_page_va)]
  jne .f_if_slow
  cmp dword [C(if_page_tagor)], 1
  jne .f_x_if                                     ; uncached
.f_if_window:
  xor eax, [C(if_page_xor)]                       ; pa
  mov ecx, eax
  and ecx, [C(icache_mask)]
  mov r12, [C(icache)]
  lea r12, [r12 + rcx*4]                          ; its entry
  mov ecx, eax
  and ecx, R3K_PAGE_MASK
  or ecx, 1
  mov [C(rd_tag)], ecx
  or eax, ~R3K_PAGE_MASK & ~3
  and eax, [C(icache_mask)]
  mov rcx, [C(icache)]
  lea rax, [rcx + rax*4 + 16]
  mov [C(f_limit)], rax
.f_if_window_end:
  mov edi, r13d
  add r13d, 4
  jmp .f_end

.f_if_slow:                                       ; eax = pc, outside the window: STAGE_IF's
  test eax, 3                                     ; slow path, for what needs no stall
  jnz .f_x_if                                     ; AdEL
  mov edx, eax
  shr edx, 29
  test eax, eax
  jns .f_if_mapped                                ; kuseg
  test byte [STATUS], R3K_STATUS_KUC
  jnz .f_x_if                                     ; user mode, pc >= 2GB: AdEL
  cmp edx, 5
  je .f_x_if                                      ; kseg1: uncached
  ja .f_if_mapped                                 ; kseg2
  mov dword [C(if_page_va)], R3K_KSEG0            ; kseg0: the window is the segment
  mov dword [C(if_page_mask)], 0xE0000000
  mov dword [C(if_page_xor)], R3K_KSEG0
  mov dword [C(if_page_tagor)], 1
  jmp .f_if_window
.f_if_mapped:                                     ; the micro-TLB
  mov edx, eax
  and edx, R3K_PAGE_MASK
  mov r8d, [C0(R3K_C0_ENTRYHI)]
  and r8d, R3K_ENTRYHI_ASID
  or edx, r8d                                     ; probe = VPN | ASID
  mov r9d, [C(utlb_mru)]
  mov r8d, edx
  xor r8d, [C(utlb_hi) + r9*4]
  test r8d, [C(utlb_mask) + r9*4]
  jz .f_if_utlb
  xor r9d, 1
  mov r8d, edx
  xor r8d, [C(utlb_hi) + r9*4]
  test r8d, [C(utlb_mask) + r9*4]
  jnz .f_if_utlb_miss
.f_if_utlb:                                       ; r9d = the entry that matched
  mov r8d, [C(utlb_lo) + r9*4]                    ; EntryLo
  test r8d, R3K_ENTRYLO_N
  jnz .f_x_if                                     ; uncached
  mov [C(utlb_mru)], r9d
  mov edx, eax
  and edx, R3K_PAGE_MASK
  mov [C(if_page_va)], edx                        ; the window is the page
  mov dword [C(if_page_mask)], R3K_PAGE_MASK
  and r8d, R3K_PAGE_MASK
  xor edx, r8d
  mov [C(if_page_xor)], edx
  mov dword [C(if_page_tagor)], 1
  jmp .f_if_window
.f_if_utlb_miss:                                  ; r9d = the LRU entry, edx = the probe
  ; STAGE_IF's refill: one stall cycle, then the TLB's valid match replaces the LRU entry.  The
  ; TLB is searched first, so that what this can't do - no valid match (a fetch exception),
  ; an uncached page - hands over before anything has happened (the search's only side
  ; effect, Status.TS on a multiple match, is the same done twice).
  mov r10d, r9d
  mov r11d, eax                                   ; (the pc)
  mov eax, edx
  call r3k_tlb_find                               ; ecx = index or -1
  mov eax, r11d
  test ecx, ecx
  js .f_x_if
  mov r8d, [C(tlb_lo) + rcx*4]
  test r8d, R3K_ENTRYLO_V
  jz .f_x_if
  test r8d, R3K_ENTRYLO_N
  jnz .f_x_if
  mov edx, 1
  STALL rdx                                       ; (no stream to stop in the fused loop)
  mov r9d, r10d
  mov edx, [C(tlb_hi) + rcx*4]
  mov [C(utlb_hi) + r9*4], edx
  mov edx, [C(tlb_mask) + rcx*4]
  mov [C(utlb_mask) + r9*4], edx
  mov [C(utlb_lo) + r9*4], r8d
  jmp .f_if_utlb

; ── WB ──────────────────────────────────────────────────────────────────────────────────────────
.f_wb:
  movzx eax, byte [C(wb_kind)]
  cmp eax, R3K_WB_GPR
  jne .f_wb_fpr
  mov byte [C(wb_kind)], R3K_WB_NONE
  movzx ecx, byte [C(wb_reg)]
  cmp cl, [C(mem_early)]
  je .f_mem_chk                                   ; the load delay slot wrote it: it's younger
  mov eax, [C(wb_data)]
  mov [C(regs) + rcx*4], eax
  cmp byte [C(mem_op)], R3K_MEM_NONE              ; MEM
  jne .f_mem
  F_DISPATCH
.f_wb_fpr:                                        ; LWC1 / MTC1: FGR wb_reg = wb_data, unless
  cmp eax, R3K_WB_FPR                             ; the R3010 operation now in L_mem wrote that
  jne .f_wb_cop0                                  ; FGR (or the double holding it)
  mov byte [C(wb_kind)], R3K_WB_NONE
  movzx ecx, byte [C(wb_reg)]
  movzx eax, byte [C(mem_early)]
  test eax, R3K_EARLY_FGR
  jz .f_wb_fpr_write
  mov edx, eax
  xor edx, ecx
  and edx, 31
  test eax, R3K_EARLY_FGR_D
  jz .f_wb_fpr_cmp
  and edx, 30
.f_wb_fpr_cmp:
  test edx, edx
  jz .f_mem_chk
.f_wb_fpr_write:
  mov edx, [C(wb_data)]
  mov [C(fgr) + rcx*4], edx
  jmp .f_mem_chk
.f_wb_cop0:                                       ; MTC0: the write, then whatever it changed.
  mov byte [C(wb_kind)], R3K_WB_NONE              ; Status, Cause and EntryHi writes invalidate
  movzx ecx, byte [C(wb_reg)]                     ; the fetch window: IF does its whole fast
  mov edx, [C(wb_data)]                           ; path next.  A write that raises int_req or
  call r3k_cop0_write                             ; sets IsC, SwC or PZ ends the fused loop
  mov qword [C(f_limit)], 0                       ; here, after WB.
  cmp byte [C(int_req)], 0
  jne .f_x_mem
  test dword [STATUS], R3K_STATUS_ISC | R3K_STATUS_SWC | R3K_STATUS_PZ
  jnz .f_x_mem
  jmp .f_mem_chk

; ── MEM ─────────────────────────────────────────────────────────────────────────────────────────
.f_mem:
  movzx eax, byte [C(mem_op)]
  lea rcx, [.f_mtable]
  jmp [rcx + rax*8]

.fm_lw:
  F_DCACHE_HIT
  F_WBSET R3K_WB_GPR
.fm_lbu:
  F_DCACHE_HIT
  not ecx
  and ecx, 3
  shl ecx, 3
  shrx eax, eax, ecx
  movzx eax, al
.f_wb_gpr:
  F_WBSET R3K_WB_GPR
.f_dhit:                                          ; as F_DCACHE_HIT; keeps nothing it does not
  F_DCACHE_HIT 1
  ret
.f_dhit_x_mem:
  pop rax
  jmp .f_x_mem
.f_dhit_dbe:
  pop rax
  jmp .f_dbe
.fm_lb:
  call .f_dhit
  not ecx
  and ecx, 3
  shl ecx, 3                                      ; 8 * (3 - k)
  shrx eax, eax, ecx
  movsx eax, al
  jmp .f_wb_gpr
.fm_lh:
  call .f_dhit
  and ecx, 2
  xor ecx, 2
  shl ecx, 3                                      ; 8 * (2 - k)
  shrx eax, eax, ecx
  movsx eax, ax
  jmp .f_wb_gpr
.fm_lhu:
  call .f_dhit
  and ecx, 2
  xor ecx, 2
  shl ecx, 3
  shrx eax, eax, ecx
  movzx eax, ax
  jmp .f_wb_gpr
.fm_lwl:                                          ; rt = (W << 8k) | (rt & ((1 << 8k) - 1))
  call .f_dhit
  movzx r9d, byte [C(mem_dst)]
  mov r9d, [C(regs) + r9*4]
  and ecx, 3
  shl ecx, 3                                      ; 8k
  shlx eax, eax, ecx
  bzhi r9d, r9d, ecx
  or eax, r9d
  jmp .f_wb_gpr
.fm_lwr:                                          ; rt = (W >> 8(3-k)) | (rt & ~(~0 >> 8(3-k)))
  call .f_dhit
  movzx r9d, byte [C(mem_dst)]
  mov r9d, [C(regs) + r9*4]
  not ecx
  and ecx, 3
  shl ecx, 3                                      ; 8 (3 - k)
  shrx eax, eax, ecx
  mov r10d, -1
  shrx r10d, r10d, ecx
  andn r9d, r10d, r9d
  or eax, r9d
  jmp .f_wb_gpr
.fm_mtc0:                                         ; carried to WB
  mov eax, [C(mem_data)]
  mov [C(wb_data)], eax
  movzx eax, byte [C(mem_dst)]
  shl eax, 8
  or eax, R3K_WB_COP0
  mov [C(wb_kind)], ax
  jmp .f_alu
.fm_mfc:
  mov eax, [C(mem_data)]
  jmp .f_wb_gpr
.fm_lwc1:
  call .f_dhit
.f_wb_fgr:
  F_WBSET R3K_WB_FPR
.fm_mtc1:
  mov eax, [C(mem_data)]
  jmp .f_wb_fgr

; .f_dmiss (F_DCACHE_HIT): STAGE_MEM's load_miss.  in: ecx = pa, r9 = the entry, eax = its
; expected tag.  out: eax = the word, CF = 0; or CF = 1: a bus error (.f_dbe).  Preserves ecx,
; rbx, rsi, rdi; clobbers rdx, r8-r11.
.f_dmiss:
  or dword [STATUS], R3K_STATUS_CM                ; a miss sets Status.CM
  or eax, R3K_TAG_PBAD
  cmp eax, [r9]
  jne .f_dmiss_refill
  or dword [STATUS], R3K_STATUS_PE                ; the line, with bad parity: refilled like a miss
.f_dmiss_refill:
  inc qword [C(stat_dmiss)]
  push rbx
  push rsi
  push rdi
  push rcx
  sub rsp, 8                                      ; (aligned for r3k_cache_refill)
  mov edx, [C(drefill)]
  mov r10, [C(dcache)]
  mov r11d, [C(dcache_mask)]
  mov ebx, 1                                      ; D-cache layout
  call r3k_cache_refill                           ; rax = S, or negative on a bus error
  add rsp, 8
  pop rcx
  pop rdi
  pop rsi
  pop rbx
  test rax, rax
  js .f_dmiss_fail
  STALL rax
  mov eax, ecx
  and eax, [C(dcache_mask)]
  mov r9, [C(dcache)]
  mov eax, [r9 + rax*2 + 4]
  clc
  ret
.f_dmiss_fail:
  stc
  ret

; DBE on a refill: STAGE_MEM's dbe.  The load takes the exception, the instruction in ALU is
; nullified; the general loop goes on from ALU.
.f_dbe:
  F_SPILL
  mov ebx, R3K_EXC_DBE
  mov esi, [C(mem_pc)]
  movzx edi, byte [C(mem_bd)]
  call r3k_exc_take
  mov qword [C(alu_pre)], R3K_PRE_BUBBLE
  jmp r3k_run.x_alu

; .f_dtlb (F_DXLATE): the data translation cache missed: dxlate_slow's search.  in: eax = va.
; out: r11d = EntryLo of the valid match, CF = 0 (cached, unless Status.TS: a multiple match);
; or CF = 1 and r11d = the load's exception (TLBL, UTLB for kuseg; a store adds 1).  Preserves
; eax, edx, r8, r9.
.f_dtlb:
  push r9
  push rax
  and eax, R3K_PAGE_MASK
  mov ecx, [C0(R3K_C0_ENTRYHI)]
  and ecx, R3K_ENTRYHI_ASID
  or eax, ecx                                     ; probe = VPN | ASID
  call r3k_tlb_find                               ; ecx = index or -1
  pop rax
  pop r9
  test ecx, ecx
  js .f_dtlb_miss
  mov r11d, [C(tlb_lo) + rcx*4]
  test r11d, R3K_ENTRYLO_V
  jz .f_dtlb_invalid
  test dword [STATUS], R3K_STATUS_TS
  jnz .f_dtlb_ok                                  ; (a multiple match: not cached)
  push rdx
  DTLB_SLOT edx, eax, r10d
  mov r10d, eax
  and r10d, R3K_PAGE_MASK
  or r10d, [C(dprobe)]
  mov [C(dtlb) + rdx + R3K_DTLB_KEY], r10d
  mov [C(dtlb) + rdx + R3K_DTLB_LO], r11d
  mov r10d, r11d
  xor r10d, eax
  and r10d, R3K_PAGE_MASK
  mov [C(dtlb) + rdx + R3K_DTLB_XOR], r10d        ; VPN ^ PFN
  mov r10d, r11d
  shr r10d, 11
  and r10d, 1
  mov [C(dtlb) + rdx + R3K_DTLB_UNC], r10b        ; N → R3K_MEMF_UNCACHED
  pop rdx
.f_dtlb_ok:
  clc
  ret
.f_dtlb_miss:
  mov r11d, R3K_EXC_TLBL | R3K_XK_BADVA | R3K_XK_TLB | R3K_XK_UTLB
  test eax, eax
  jns .f_dtlb_fail                                ; kuseg: the UTLB vector
.f_dtlb_invalid:
  mov r11d, R3K_EXC_TLBL | R3K_XK_BADVA | R3K_XK_TLB
.f_dtlb_fail:
  stc
  ret

; .f_exc: the instruction in ALU takes an exception - STAGE_ALU's exc.  in: ebx = ExcCode |
; R3K_XK_*, r8d = BadVAddr (if used).  The fused loop goes on: L_rd is now the fake bubble, IF
; fetches the vector (and r3k_exc_take has invalidated the window).  Only if the MTC0 just
; ahead, committed first, set IsC, SwC or PZ does the cycle finish in the general loop.
.f_exc:
  mov r10d, edi                                   ; rd_pc (edi is the BD flag below)
  call r3k_wb_cop0_now                            ; (an older MTC0 commits before the push)
  movzx edi, byte [C(alu_bd)]
  call r3k_exc_take                               ; esi = alu_pc; r13d = the vector
  inc qword [C(stat_exc_alu)]
  mov edi, r10d
  lea rbx, [C(alu_pre)]                           ; (rbx held the descriptor: RD resets it)
  mov r12, [C(rd_entry)]                          ; the fake bubble
  mov qword [C(f_limit)], 0
  mov dword [C(mem_op)], MEMCTL_NONE
  test dword [STATUS], R3K_STATUS_ISC | R3K_STATUS_SWC | R3K_STATUS_PZ
  jnz .f_exc_out
  cmp byte [C(int_req)], 0
  je .f_rd0
.f_exc_out:
  F_SPILL
  jmp r3k_run.x_rd
.f_adel:                                          ; eax = va
  mov r8d, eax
  mov ebx, R3K_EXC_ADEL | R3K_XK_BADVA
  jmp .f_exc
.f_ades:
  mov r8d, eax
  mov ebx, R3K_EXC_ADES | R3K_XK_BADVA
  jmp .f_exc
.f_ov:
  mov ebx, R3K_EXC_OV
  jmp .f_exc
.f_cpu0:
  mov ebx, R3K_EXC_CPU | (0 << R3K_XK_CE_SHIFT)
  jmp .f_exc
.f_cpu1:
  mov ebx, R3K_EXC_CPU | (1 << R3K_XK_CE_SHIFT)
  jmp .f_exc
.fa_syscall:
  mov ebx, R3K_EXC_SYS
  jmp .f_exc
.fa_break:
  mov ebx, R3K_EXC_BP
  jmp .f_exc
.fa_ri:
  mov ebx, R3K_EXC_RI
  jmp .f_exc

.fm_partial:                                      ; SB, SH, SWL, SWR
  mov ecx, [C(mem_pa)]
  test byte [C(mem_flags)], R3K_MEMF_UNCACHED
  jnz .f_store_bus
  mov eax, ecx
  and eax, [C(dcache_mask)]
  mov r9, [C(dcache)]
  lea r9, [r9 + rax*2]
%if R3K_PSTORE == R3K_PSTORE_RMW_MODE
  mov edx, 1                                      ; read-modify-write: a 1 cycle stall
  STALL rdx
  mov eax, ecx
  and eax, R3K_PAGE_MASK
  or eax, 1
  cmp eax, [r9]
  jne .fm_invalidate
  movzx edx, byte [C(mem_be)]
  lea r10, [r3k_be_mask]
  mov edx, [r10 + rdx*4]
  mov r10d, [C(mem_data)]
  and r10d, edx
  andn edx, edx, [r9 + 4]
  or edx, r10d
  mov [r9 + 4], edx
  jmp .f_store_bus
.fm_invalidate:
%endif
  mov dword [r9], 0
  jmp .f_store_bus
.fm_sw:
  mov ecx, [C(mem_pa)]
  test byte [C(mem_flags)], R3K_MEMF_UNCACHED
  jnz .f_store_bus
  mov eax, ecx
  and eax, [C(dcache_mask)]
  mov r9, [C(dcache)]
  lea r9, [r9 + rax*2]
  mov eax, ecx
  and eax, R3K_PAGE_MASK
  or eax, 1
  mov [r9], eax                                   ; write-allocate
  mov edx, [C(mem_data)]
  mov [r9 + 4], edx
  F_WBUF                                          ; (.f_store_bus, for a whole word: no merge)
  mov ecx, [C(mem_pa)]
  WG_STORE .f_store_ungranted, word
  F_DISPATCH
.f_store_bus:                                     ; as STAGE_MEM's store_bus (no stream to stop)
  F_WBUF
  mov ecx, [C(mem_pa)]
  and ecx, ~3
  WG_STORE .f_store_ungranted                     ; a granted line first: with an L2 model
  F_DISPATCH                                      ; ram_size is 0, and this is most stores
.f_store_ungranted:
  cmp ecx, [C(ram_size)]
  jae .f_store_dev
  movzx eax, byte [C(mem_be)]
  lea r10, [r3k_be_mask]
  mov eax, [r10 + rax*4]
  mov r9, [C(ram)]
  mov r10d, [C(mem_data)]
  and r10d, eax
  andn eax, eax, [r9 + rcx]
  or eax, r10d
  mov [r9 + rcx], eax
  jmp .f_alu
.f_store_dev:                                     ; the bus, completing at rdx
  call r3k_bus_write_word.call
  cmp byte [C(int_req)], 0                        ; the write may have raised an interrupt
  jne .f_x_alu
  jmp .f_alu

; ── ALU ─────────────────────────────────────────────────────────────────────────────────────────
.fa_bubble:
  inc qword [C(stat_bubble)]
  jmp .f_nowr
.fa_sll:  shlx eax, r9d, r10d
  F_NEXT wr
.fa_srl:  shrx eax, r9d, r10d
  F_NEXT wr
.fa_sra:  sarx eax, r9d, r10d
  jmp .f_wr
.fa_sllv: shlx eax, r9d, r8d
  jmp .f_wr
.fa_srlv: shrx eax, r9d, r8d
  jmp .f_wr
.fa_srav: sarx eax, r9d, r8d
  jmp .f_wr
.fa_add:
  mov eax, r8d
  add eax, r9d
  jo .f_ov
  jmp .f_wr
.fa_addu:
  lea eax, [r8 + r9]
  F_NEXT wr
.fa_sub:
  mov eax, r8d
  sub eax, r9d
  jo .f_ov
  jmp .f_wr
.fa_subu:
  mov eax, r8d
  sub eax, r9d
  F_NEXT wr
.fa_and:
  mov eax, r8d
  and eax, r9d
  F_NEXT wr
.fa_or:
  mov eax, r8d
  or eax, r9d
  F_NEXT wr
.fa_xor:
  mov eax, r8d
  xor eax, r9d
  jmp .f_wr
.fa_nor:
  mov eax, r8d
  or eax, r9d
  not eax
  jmp .f_wr
.fa_slt:
  xor eax, eax
  cmp r8d, r9d
  setl al
  F_NEXT wr
.fa_sltu:
  xor eax, eax
  cmp r8d, r9d
  setb al
  F_NEXT wr
.fa_addi:
  mov eax, r8d
  add eax, r10d
  jo .f_ov
  jmp .f_wr
.fa_addiu:
  lea eax, [r8 + r10]
  F_NEXT wr
.fa_slti:
  xor eax, eax
  cmp r8d, r10d
  setl al
  F_NEXT wr
.fa_sltiu:
  xor eax, eax
  cmp r8d, r10d
  setb al
  F_NEXT wr
.fa_andi:
  mov eax, r8d
  and eax, r10d
  F_NEXT wr
.fa_ori:
  mov eax, r8d
  or eax, r10d
  F_NEXT wr
.fa_xori:
  mov eax, r8d
  xor eax, r10d
  jmp .f_wr
.fa_lui:
  mov eax, r10d
  F_NEXT wr
.fa_mult:
  movsxd rax, r8d
  movsxd rcx, r9d
  imul rax, rcx
  mov ecx, [C(mult_cycles)]
  jmp .fa_md_done
.fa_multu:
  mov eax, r8d
  mov ecx, r9d
  imul rax, rcx
  mov ecx, [C(mult_cycles)]
.fa_md_done:                                      ; rax = HI:LO, ecx = latency
  mov [C(lo)], eax
  shr rax, 32
  mov [C(hi)], eax
  add rcx, r15
  mov [C(md_ready)], rcx
  jmp .f_nowr
.fa_div:
  test r9d, r9d
  jz .fa_div_zero
  movsxd rax, r8d
  cqo
  movsxd rcx, r9d
  idiv rcx
  jmp .fa_div_done
.fa_div_zero:
  mov eax, 1
  mov edx, -1
  test r8d, r8d
  cmovns eax, edx
  mov edx, r8d
  jmp .fa_div_done
.fa_divu:
  test r9d, r9d
  jz .fa_divu_zero
  mov eax, r8d
  xor edx, edx
  div r9d
  jmp .fa_div_done
.fa_divu_zero:
  mov eax, -1
  mov edx, r8d
.fa_div_done:                                     ; eax = quotient, edx = remainder
  mov [C(lo)], eax
  mov [C(hi)], edx
  mov ecx, [C(div_cycles)]
  add rcx, r15
  mov [C(md_ready)], rcx
  jmp .f_nowr
.fa_mfhi:
  F_FP_WAIT [C(md_ready)]                         ; the HI/LO interlock
  mov eax, [C(hi)]
  jmp .f_wr
.fa_mflo:
  F_FP_WAIT [C(md_ready)]
  mov eax, [C(lo)]
  jmp .f_wr
.fa_mthi:
  mov [C(hi)], r8d
  jmp .f_nowr
.fa_mtlo:
  mov [C(lo)], r8d
  jmp .f_nowr
.fa_beq:
  cmp r8d, r9d
  F_BR ne
.fa_bne:
  cmp r8d, r9d
  F_BR e
.fa_blez:
  test r8d, r8d
  F_BR_SHARED g
.fa_bgtz:
  test r8d, r8d
  F_BR_SHARED le
.fa_bltz:
  test r8d, r8d
  F_BR_SHARED ns
.fa_bgez:
  test r8d, r8d
  F_BR_SHARED s
.fa_bltzal:
  lea eax, [rsi + 8]                              ; the link, taken or not
  test r8d, r8d
  jns .f_wr_b
  lea r13d, [rsi + r10 + 4]
  jmp .f_wr_j
.fa_bgezal:
  lea eax, [rsi + 8]
  test r8d, r8d
  js .f_wr_b
  lea r13d, [rsi + r10 + 4]
  jmp .f_wr_j
.fa_j:
  lea eax, [rsi + 4]
  and eax, 0xF0000000
  or eax, r10d
  mov r13d, eax
  jmp .f_nowr_j
.fa_jal:
  lea eax, [rsi + 4]
  mov r13d, eax
  and r13d, 0xF0000000
  or r13d, r10d
  add eax, 4
  jmp .f_wr_j
.fa_jr:
  test r8d, 3
  jnz .f_x_alu                                    ; (the general ALU arranges IF's AdEL)
  mov r13d, r8d
  jmp .f_nowr_j
.fa_jalr:
  test r8d, 3
  jnz .f_x_alu
  mov r13d, r8d
  lea eax, [rsi + 8]
  jmp .f_wr_j

.fa_lw:
  F_LOAD R3K_MEM_LW, 3
.fa_lb:
  F_LOAD_SHARED R3K_MEM_LB, 0
.fa_lh:
  F_LOAD_SHARED R3K_MEM_LH, 1
.fa_lhu:
  F_LOAD_SHARED R3K_MEM_LHU, 1
.fa_lwl:
  F_LOAD_SHARED R3K_MEM_LWL, 0
.fa_lwr:
  F_LOAD_SHARED R3K_MEM_LWR, 0
.fa_lbu:
  F_LOAD_VA 0
  mov r8d, F_MEM_OP(R3K_MEM_LBU)
.f_load:
  F_LOAD_TAIL r8d

.fa_sw:
  lea eax, [r8 + r10]
  test eax, 3
  jnz .f_ades
  mov r8d, 0xF
  F_STORE F_MEM_OP(R3K_MEM_SW)
.fa_sh:                                           ; halfword k → host lanes 2-k, 3-k
  lea eax, [r8 + r10]
  test eax, 1
  jnz .f_ades
  mov ecx, eax
  and ecx, 2
  xor ecx, 2                                      ; 2 - k
  mov r8d, 3
  mov edx, F_MEM_OP(R3K_MEM_SH)
  jmp .f_store_left
.fa_swl:                                          ; memory bytes k..3 = rt >> 8k
  lea eax, [r8 + r10]
  mov ecx, eax
  and ecx, 3
  mov r8d, 0xF
  shrx r8d, r8d, ecx
  shl ecx, 3
  shrx r9d, r9d, ecx
  mov edx, F_MEM_OP(R3K_MEM_SWL)
  jmp .f_store
.fa_swr:                                          ; memory bytes 0..k = rt << 8(3-k)
  lea eax, [r8 + r10]
  mov ecx, eax
  not ecx
  and ecx, 3                                      ; 3 - k
  mov r8d, 0xF
  mov edx, F_MEM_OP(R3K_MEM_SWR)
  jmp .f_store_left
.fa_sb:                                           ; byte k → host lane 3-k
  lea eax, [r8 + r10]
  mov ecx, eax
  not ecx
  and ecx, 3                                      ; 3 - k
  mov r8d, 1
  mov edx, F_MEM_OP(R3K_MEM_SB)
.f_store_left:                                    ; r8d = the bytes' enables at lane 0, ecx = their lane
  shlx r8d, r8d, ecx
  and r8d, 0xF
  shl ecx, 3
  shlx r9d, r9d, ecx
.f_store:                                         ; edx = mem_op
  F_STORE edx

.fa_mfc0:                                         ; rt = COP0 register rd at WB (r3k.inc sec 6)
  F_CU0
  mov r11d, edx
  mov ecx, r10d
  call r3k_cop0_read                              ; eax = the value
  mov edx, r11d
  jmp .fa_mfc_tail
.fa_cfc0:
  F_CU0
  xor eax, eax
  jmp .fa_mfc_tail
.fa_mtc0:                                         ; carried to WB like a load
  F_CU0
  mov [C(mem_data)], r9d
  shl r10d, 8
  or r10d, (R3K_REG_SINK << 16) | R3K_MEM_MTC0
  mov [C(mem_op)], r10d
  jmp .f_rd0
.fa_cop0:                                         ; CTC0, undefined functions: no effect
  F_CU0
  jmp .f_nowr
.fa_bc0f:
  F_CU0
  test byte [C(cpcond)], 1
  F_BR_SHARED nz
.fa_bc0t:
  F_CU0
  test byte [C(cpcond)], 1
  F_BR_SHARED z

.fa_tlbr:
  F_CU0
  mov ecx, [C0(R3K_C0_INDEX)]
  shr ecx, 8
  and ecx, 63
  mov eax, [C(tlb_hi) + rcx*4]
  mov [C0(R3K_C0_ENTRYHI)], eax
  DPROBE
  mov eax, [C(tlb_lo) + rcx*4]
  mov [C0(R3K_C0_ENTRYLO)], eax
  mov dword [C(if_page_va)], 1                    ; the ASID may have changed
  mov qword [C(f_limit)], 0                       ; (IF: the whole fast path, which sees that)
  jmp .f_nowr
.fa_tlbwi:
  F_CU0
  mov ecx, [C0(R3K_C0_INDEX)]
  shr ecx, 8
  and ecx, 63
  jmp .fa_tlb_write
.fa_tlbwr:
  F_CU0
  call r3k_random_value                           ; ecx = Random (8..63)
.fa_tlb_write:                                    ; ecx = index: STAGE_ALU's tlb_write
  mov edx, [C(tlb_hi) + rcx*4]
  DTLB_DROP rdx, r8                               ; (the entry replaced ... (r8: set below)
  mov eax, [C0(R3K_C0_ENTRYHI)]
  mov [C(tlb_hi) + rcx*4], eax
  mov edx, eax
  DTLB_DROP rdx, r8                               ; ... and the one written)
  mov eax, [C0(R3K_C0_ENTRYLO)]
  mov [C(tlb_lo) + rcx*4], eax
  mov edx, 0xFFFFFFC0                             ; compare VPN and ASID ...
  mov r8d, R3K_PAGE_MASK                          ; ... or only the VPN for a global entry
  test eax, R3K_ENTRYLO_G
  cmovnz edx, r8d
  mov [C(tlb_mask) + rcx*4], edx
  mov rax, (R3K_KSEG0 << 32) | R3K_KSEG0          ; the micro-TLB: empty
  mov [C(utlb_hi)], rax
  mov rax, (R3K_PAGE_MASK << 32) | R3K_PAGE_MASK
  mov [C(utlb_mask)], rax
  mov dword [C(if_page_va)], 1
  mov qword [C(f_limit)], 0
  jmp .f_nowr
.fa_tlbp:
  F_CU0
  mov eax, [C0(R3K_C0_ENTRYHI)]
  and eax, R3K_ENTRYHI_WMASK
  call r3k_tlb_find
  test ecx, ecx
  js .fa_tlbp_fail
  shl ecx, 8
  mov [C0(R3K_C0_INDEX)], ecx
  jmp .f_nowr
.fa_tlbp_fail:
  or dword [C0(R3K_C0_INDEX)], R3K_INDEX_P
  jmp .f_nowr
.fa_rfe:                                          ; pop the KU/IE stack: [3:0] = [5:2]
  F_CU0
  mov eax, [STATUS]
  mov ecx, eax
  shr ecx, 2
  and ecx, 0xF
  and eax, ~0xF
  or eax, ecx
  mov [STATUS], eax
  call r3k_mode_changed                           ; (KUc, int_req, the window)
  mov qword [C(f_limit)], 0
  cmp byte [C(int_req)], 0
  je .f_nowr
  mov dword [C(mem_op)], MEMCTL_NONE              ; interrupts back on, one pending: the next
  F_SPILL                                         ; ALU takes it, so finish this cycle in the
  jmp r3k_run.x_rd                                ; general loop

.fa_mfc1:                                         ; rt = FGR[fs] at WB, after fs is ready
  F_CU1
  F_FP_WAIT [C(fgr_ready) + r10*8]
  mov eax, [C(fgr) + r10*4]
.fa_mfc_tail:                                     ; eax = value, edx = dst
  mov [C(mem_data)], eax
  shl edx, 8
  or edx, (R3K_REG_SINK << 16) | R3K_MEM_MFC
  mov [C(mem_op)], edx
  jmp .f_rd0
.fa_cfc1:                                         ; rt = FCR[fs] at WB, after every operation
  F_CU1
  F_FP_WAIT [C(fp_done)]
  xor eax, eax
  cmp r10d, 31
  cmove eax, [C(fcr31)]
  test r10d, r10d
  cmovz eax, [C(fcr0)]
  jmp .fa_mfc_tail
.fa_mtc1:                                         ; FGR[fs] = rt at WB (L_mem carries it)
  F_CU1
  F_FP_WAIT [C(fgr_ready) + r10*8]
  mov [C(mem_data)], r9d
  shl r10d, 8
  or r10d, (R3K_REG_SINK << 16) | R3K_MEM_MTC1
  mov [C(mem_op)], r10d
  jmp .f_rd0
.fa_ctc1:                                         ; FCR31 = rt now, after every operation
  F_CU1
  F_FP_WAIT [C(fp_done)]
  cmp r10d, 31
  jne .f_nowr
  and r9d, R3K_FCR31_WMASK
  mov [C(fcr31)], r9d
  call r3k_fp_rm_load                             ; RM may have changed
  call r3k_fp_pin                                 ; Cause/Enables may have changed FpInt
  cmp byte [C(int_req)], 0
  je .f_nowr
  mov dword [C(mem_op)], MEMCTL_NONE              ; FpInt raised: the next ALU takes it, so
  F_SPILL                                         ; finish this cycle in the general loop
  jmp r3k_run.x_rd
.fa_bc1f:
  F_CU1
  F_FP_COND
  test ecx, ecx
  F_BR_SHARED nz
.fa_bc1t:
  F_CU1
  F_FP_COND
  test ecx, ecx
  F_BR_SHARED z
.fa_lwc1:                                         ; LW into FGR ft (at WB)
  F_CU1
  movzx r11d, byte [rbx + 2]                      ; ft
  F_FP_WAIT [C(fgr_ready) + r11*8]
  mov edx, r11d
  F_LOAD_SHARED R3K_MEM_LWC1, 3
.fa_swc1:                                         ; SW of FGR ft, once it is ready
  F_CU1
  movzx r11d, byte [rbx + 2]
  F_FP_WAIT [C(fgr_ready) + r11*8]
  mov r9d, [C(fgr) + r11*4]
  jmp .fa_sw
.fa_fpu:                                          ; an operation: by fop (.ff_*), or ...
  F_CU1
  movzx eax, r10b
  lea rcx, [.ff_table]
  jmp [rcx + rax*8]
.fa_fpu_generic:                                  ; ... r3k_fpu_op, as STAGE_ALU calls it
  push rbx
  push rsi
  push rdi
  sub rsp, 8                                      ; (it is called with rsp 8 mod 16)
  movzx esi, byte [rbx + 1]                       ; fs
  movzx edi, byte [rbx + 2]                       ; ft
  mov ebx, r10d
  call r3k_fpu_op_regs                            ; L_mem written; eax = 1: a trap to take as Int
  add rsp, 8
  pop rdi
  pop rsi
  pop rbx
  test eax, eax
  jnz .fa_fpu_trap
  cmp byte [C(int_req)], 0                        ; (FpInt may have changed it)
  je .f_rd0
  F_SPILL                                         ; the next ALU takes an interrupt: finish this
  jmp r3k_run.x_rd                                          ; cycle in the general loop
.fa_fpu_trap:                                     ; trapped with FpInt enabled: precise Int
  F_SPILL
  call r3k_wb_cop0_now
  cmp byte [C(int_req)], 0
  je r3k_run.x_rd
  mov ebx, R3K_EXC_INT
  call r3k_wb_cop0_now
  mov esi, [C(alu_pc)]
  movzx edi, byte [C(alu_bd)]
  call r3k_exc_take
  inc qword [C(stat_exc_alu)]
  mov dword [C(mem_op)], MEMCTL_NONE
  jmp r3k_run.x_rd

; ── leaving for the general loop ────────────────────────────────────────────────────────────────
.f_x_mem:
  F_SPILL
  jmp r3k_run.x_mem
.f_x_alu:
  F_SPILL
  jmp r3k_run.x_alu
.f_x_rd:                                          ; (after ALU: alu_bd says whether the next
  movzx eax, byte [C(alu_bd)]                     ; instruction is in a delay slot, which the
  mov [C(rd_bd)], al                              ; general RD reads from rd_bd)
  F_SPILL
  jmp r3k_run.x_rd
.f_x_if:
  F_SPILL
  jmp r3k_run.x_if
.f_x_end:
  F_SPILL
  jmp r3k_run.done


; ── R3010 operations in the fused loop (.fa_fpu, by fop) ─────────────────────────────────────────
; FF handler, latency, unit, ft, sd, dd, c (FPI_FT, FPI_SD, FPI_DD, FPI_C as 0/1: fpu_info's
; descriptor, which %if can't read): r3k_fpu_op for one operation, with its descriptor known
; here, for the common case - no interlock stall, and the fast-mode handler finds an exception
; set of nothing or an untrapped I with FpInt down.  The checks come before anything changes:
; anything else goes to r3k_fpu_op from the start (.fa_fpu_generic), which then does it all
; again, the ordinary way.  During a run MXCSR holds the guest's rounding mode (r3k_fp_rm_load),
; so the handler can run at once.  The handler keeps r8, r9, rdi: the ALU pointer (rbx) and
; alu_pc (esi), which it needs as imm and the fast-mode flag, wait there.
; FF_CHECK ft, sd, dd, c, unit: the interlock without a stall, for an operation with ecx = fs,
; edx = ft, eax = fd: every source, the destination (unless C) and the unit free by now, else
; r3k_fpu_op from the start.  Every ready time is at most fp_done (both R3010 paths write them
; with it), so fp_done passed means nothing to look at.
%macro FF_CHECK 5
  cmp [C(fp_done)], r15
  jbe %%free
  cmp [C(fgr_ready) + rcx*8], r15
  ja .fa_fpu_generic
%if %2
  cmp [C(fgr_ready) + rcx*8 + 8], r15
  ja .fa_fpu_generic
%endif
%if %1
  cmp [C(fgr_ready) + rdx*8], r15
  ja .fa_fpu_generic
 %if %2
  cmp [C(fgr_ready) + rdx*8 + 8], r15
  ja .fa_fpu_generic
 %endif
%endif
%if %4 == 0
  cmp [C(fgr_ready) + rax*8], r15
  ja .fa_fpu_generic
 %if %3
  cmp [C(fgr_ready) + rax*8 + 8], r15
  ja .fa_fpu_generic
 %endif
%endif
  cmp [C(fp_unit) + (%5) * 8], r15
  ja .fa_fpu_generic
%%free:
%endmacro

; FF_COMMIT kind (s, d: a single, a double; c: a condition), after the handler: .ffc_s ... below.
; in: rax = the result, ecx = 0 or I, r11 = the cycle it is ready, s and d: r8 = the unit, r9 = the
; cycle it is free again.  With I enabled (a trap if ecx = I: it is left to r3k_fpu_op either way)
; or FpInt to release, .ffa_generic; else r3k_fpu_op's .issue, .have, .ieee, .write - Cause = ecx,
; Flags |= ecx, the timing, the result (or C), L_mem's early write.
%macro FF_COMMIT 1
  mov edx, [C(fcr31)]
  test dl, 0x80
  jnz .ffa_generic                                ; I enabled (Enables bit 7)
  cmp dword [C(fp_irq)], 0
  jne .ffa_generic                                ; FpInt to release
  and edx, ~R3K_FCR31_CAUSE
  imul ecx, ecx, (1 << 12) | (1 << 2)             ; I: Cause and Flags (ecx is 0 or 1)
  or edx, ecx
  cmp r11, [C(fp_done)]
  jbe %%done_ok
  mov [C(fp_done)], r11
%%done_ok:
  mov [C(fp_unit) + r8*8], r9
%ifidn %1, c
  FP_COND ecx                                     ; C: the old one shows until 2 cycles on
  mov [C(fp_cold)], ecx
  and edx, ~R3K_FCR31_C
  shl eax, 23
  or edx, eax
  mov [C(fcr31)], edx
  mov [C(fp_cready)], r11
  mov dword [C(mem_op)], MEMCTL_NONE
%else
  mov [C(fcr31)], edx
  movzx ecx, byte [rbx + 6]                       ; fd
  mov [C(fgr_ready) + rcx*8], r11
 %ifidn %1, d
  mov [C(fgr_ready) + rcx*8 + 8], r11
  mov [C(fgr) + rcx*4], rax
  or ecx, R3K_EARLY_FGR | R3K_EARLY_FGR_D
 %else
  mov [C(fgr) + rcx*4], eax
  or ecx, R3K_EARLY_FGR
 %endif
  shl ecx, 16
  mov [C(mem_op)], ecx                            ; L_mem: no access, early-wrote FGR fd
%endif
%endmacro

; FF_END latency, unit, dd, c: to FF_COMMIT for that result
%macro FF_END 4
  lea r11, [r15 + (%1)]                           ; result ready
%if (%2)
  mov r8d, %2                                     ; multiply, divide: busy until the result
 %if %3
  jmp .ffc_d_unit
 %else
  jmp .ffc_s_unit
 %endif
%elif %4
  jmp .ffc_c
%elif %3
  jmp .ffc_d
%else
  jmp .ffc_s
%endif
%endmacro

; FF handler, latency, unit, ft, sd, dd, c (fpu_info's FPI_FT, FPI_SD, FPI_DD, FPI_C as 0/1,
; which %if can't read): an operation through its fast-mode handler.  The handler keeps r8, r9
; and rdi: the ALU pointer (rbx) and alu_pc (esi), which it needs as imm and the fast-mode flag,
; wait there.  (MXCSR's flags are left as the handler leaves them: nothing reads them during a
; run - r3k_fpu_op starts from clear flags when it wants them - and the run's end restores the
; host's MXCSR.)
%macro FF 7
  movzx ecx, byte [rbx + 1]                       ; fs
  movzx edx, byte [rbx + 2]                       ; ft
  movzx eax, byte [rbx + 6]                       ; fd (imm bits 20:16)
  FF_CHECK %4, %5, %6, %7, %3
%if %5
  vmovq xmm0, [C(fgr) + rcx*4]
  vmovq xmm1, [C(fgr) + rdx*4]
%else
  vmovd xmm0, [C(fgr) + rcx*4]
  vmovd xmm1, [C(fgr) + rdx*4]
%endif
  mov r8, rbx
  mov r9d, esi
  mov ebx, r10d                                   ; imm (C.cond's condition)
  mov esi, 1                                      ; fast mode
  call %1                                         ; rax = result, ecx = exceptions (< 0: no)
  mov rbx, r8
  mov esi, r9d
  test ecx, ~R3K_FX_I
  jnz .ffa_generic                                ; not just I (or no answer)
  FF_END %2, %3, %6, %7
%endmacro

; FFA op, add/sub/mul/div, sd, latency, unit: ADD SUB MUL DIV, with FBIN_S/FBIN_D's fast mode
; inline - no call, and rbx and esi stay where they are.  Anything it can't decide (operands
; that aren't ordinary, a result near either end of the exponent range) goes to r3k_fpu_op
; from the start, before anything has changed (.ffa_generic: r10d = imm again).
%macro FFA 5
  movzx ecx, byte [rbx + 1]                       ; fs
  movzx edx, byte [rbx + 2]                       ; ft
  movzx eax, byte [rbx + 6]                       ; fd
  FF_CHECK 1, %3, %3, 0, %5
%if %3
  vmovq xmm0, [C(fgr) + rcx*4]
  vmovq xmm1, [C(fgr) + rdx*4]
  mov r10, [C(fgr) + rcx*4]                       ; both exponents in 1..0x7FE: ordinary
  shr r10, 52
  and r10d, 0x7FF
  dec r10d
  cmp r10d, 0x7FD
  ja .ffa_generic
 %ifidn %2, div
  cmp r10d, 0x80 - 1
  jb .ffa_generic                                 ; a tiny dividend: the host's flags
 %endif
  mov r11, [C(fgr) + rdx*4]
  shr r11, 52
  and r11d, 0x7FF
  dec r11d
  cmp r11d, 0x7FD
  ja .ffa_generic
 %ifidn %2, add
  %xdefine FFA_LO 2
 %elifidn %2, sub
  %xdefine FFA_LO 2
 %else
  %xdefine FFA_LO 0x80
 %endif
  %1 xmm2, xmm0, xmm1                             ; the result, in the guest's rounding mode
  vmovq rax, xmm2
  mov r10, rax
  shr r10, 52
  and r10d, 0x7FF
  sub r10d, FFA_LO
  cmp r10d, 0x7FD - FFA_LO
  ja .ffa_generic                                 ; exponent outside LO..0x7FD
  EXACT_D %2
%else
  vmovd xmm0, [C(fgr) + rcx*4]
  vmovd xmm1, [C(fgr) + rdx*4]
  mov r10d, [C(fgr) + rcx*4]                      ; both exponents in 1..0xFE: ordinary
  shr r10d, 23
  movzx r10d, r10b
  dec r10d
  cmp r10d, 0xFD
  ja .ffa_generic
  mov r11d, [C(fgr) + rdx*4]
  shr r11d, 23
  movzx r11d, r11b
  dec r11d
  cmp r11d, 0xFD
  ja .ffa_generic
  %1 xmm2, xmm0, xmm1                             ; the result, in the guest's rounding mode
  vmovd eax, xmm2
  mov r10d, eax
  shr r10d, 23
  movzx r10d, r10b
  sub r10d, 2
  cmp r10d, 0xFD - 2
  ja .ffa_generic                                 ; exponent outside 2..0xFD
  EXACT_S %2
%endif
  FF_END %4, %5, %3, 0
%endmacro

; the handlers .ff_table names, with their fallback
.ffa_generic:
  mov r10d, [rbx + 4]
  jmp .fa_fpu_generic
.ffc_d_unit:
  mov r9, r11
  jmp .ffc_d_busy
.ffc_d:
  xor r8d, r8d                                    ; the add unit: pipelined, busy 1 cycle
  lea r9, [r15 + 1]
.ffc_d_busy:
  FF_COMMIT d
  jmp .ffc_next
.ffc_c:
  xor r8d, r8d
  lea r9, [r15 + 1]
  FF_COMMIT c
  jmp .ffc_next
.ffc_s_unit:
  mov r9, r11
  jmp .ffc_s_busy
.ffc_s:
  xor r8d, r8d
  lea r9, [r15 + 1]
.ffc_s_busy:
  FF_COMMIT s
.ffc_next:
  F_NEXT rdn

.ff_add_s:  FFA vaddss, add, 0, 2, 0
.ff_add_d:  FFA vaddsd, add, 1, 2, 0
.ff_sub_s:  FFA vsubss, sub, 0, 2, 0
.ff_sub_d:  FFA vsubsd, sub, 1, 2, 0
.ff_mul_s:  FFA vmulss, mul, 0, 4, 1
.ff_mul_d:  FFA vmulsd, mul, 1, 5, 1
.ff_div_s:  FFA vdivss, div, 0, 12, 2
.ff_div_d:  FFA vdivsd, div, 1, 19, 2
.ff_abs_s:   FF fop_abs_s,    1, 0, 0, 0, 0, 0
.ff_abs_d:   FF fop_abs_d,    1, 0, 0, 1, 1, 0
.ff_mov_s:   FF fop_mov_s,    1, 0, 0, 0, 0, 0
.ff_mov_d:   FF fop_mov_d,    1, 0, 0, 1, 1, 0
.ff_neg_s:   FF fop_neg_s,    1, 0, 0, 0, 0, 0
.ff_neg_d:   FF fop_neg_d,    1, 0, 0, 1, 1, 0
.ff_cvt_s_d:                                      ; CVT.S.D of an ordinary double, inline (as
  movzx ecx, byte [rbx + 1]                       ; fop_cvt_s_d's fast mode)
  movzx edx, byte [rbx + 2]
  movzx eax, byte [rbx + 6]                       ; fd
  FF_CHECK 0, 1, 0, 0, 0
  mov r10, [C(fgr) + rcx*4]
  shr r10, 52
  and r10d, 0x7FF
  dec r10d
  cmp r10d, 0x7FD
  ja .ff_cvt_s_d_call                             ; zero, infinite, denormal, NaN: the handler
  vmovq xmm0, [C(fgr) + rcx*4]
  vcvtsd2ss xmm2, xmm2, xmm0                      ; in the guest's rounding mode
  vmovd eax, xmm2
  mov r10d, eax
  shr r10d, 23
  movzx r10d, r10b
  sub r10d, 2
  cmp r10d, 0xFD - 2
  ja .ffa_generic                                 ; exponent outside 2..0xFD: the host's flags
  vcvtss2sd xmm3, xmm3, xmm2
  FX_I_IF_NE xmm3, xmm0                           ; inexact iff it doesn't convert back
  FF_END 2, 0, 0, 0
.ff_cvt_s_d_call: FF fop_cvt_s_d,  2, 0, 0, 1, 0, 0
.ff_cvt_s_w: FF fop_cvt_s_w,  3, 0, 0, 0, 0, 0
.ff_cvt_d_s:                                      ; CVT.D.S of an ordinary single: exact, inline
  movzx ecx, byte [rbx + 1]                       ; fs
  movzx edx, byte [rbx + 2]
  movzx eax, byte [rbx + 6]                       ; fd
  FF_CHECK 0, 0, 1, 0, 0
  mov r10d, [C(fgr) + rcx*4]
  shr r10d, 23
  movzx r10d, r10b
  dec r10d
  cmp r10d, 0xFD
  ja .ff_cvt_d_s_call                             ; exponent 0 or 0xFF: the handler
  vcvtss2sd xmm0, xmm0, [C(fgr) + rcx*4]
  vmovq rax, xmm0
  xor ecx, ecx
  FF_END 1, 0, 1, 0
.ff_cvt_d_s_call: FF fop_cvt_d_s,  1, 0, 0, 0, 1, 0
.ff_cvt_d_w: FF fop_cvt_d_w,  3, 0, 0, 0, 1, 0
.ff_cvt_w_s: FF fop_cvt_w_s,  3, 0, 0, 0, 0, 0
.ff_cvt_w_d: FF fop_cvt_w_d,  3, 0, 0, 1, 0, 0
.ff_c_s:     FF fop_c_s,      2, 0, 1, 0, 0, 1
.ff_c_d:     FF fop_c_d,      2, 0, 1, 1, 0, 1

section .rdata
.f_table: ADDRS
  ADDRS .fa_bubble, .f_x_alu,   .fa_ri,     .fa_sll,    .fa_srl,    .fa_sra,    .fa_sllv,   .fa_srlv     ; 0-7
  ADDRS .fa_srav,   .fa_jr,     .fa_jalr,   .fa_syscall, .fa_break, .fa_mfhi,   .fa_mthi,   .fa_mflo     ; 8-15
  ADDRS .fa_mtlo,   .fa_mult,   .fa_multu,  .fa_div,    .fa_divu,   .fa_add,    .fa_addu,   .fa_sub      ; 16-23
  ADDRS .fa_subu,   .fa_and,    .fa_or,     .fa_xor,    .fa_nor,    .fa_slt,    .fa_sltu,   .fa_bltz     ; 24-31
  ADDRS .fa_bgez,   .fa_bltzal, .fa_bgezal, .fa_j,      .fa_jal,    .fa_beq,    .fa_bne,    .fa_blez     ; 32-39
  ADDRS .fa_bgtz,   .fa_addi,   .fa_addiu,  .fa_slti,   .fa_sltiu,  .fa_andi,   .fa_ori,    .fa_xori     ; 40-47
  ADDRS .fa_lui,    .fa_lb,     .fa_lh,     .fa_lwl,    .fa_lw,     .fa_lbu,    .fa_lhu,    .fa_lwr      ; 48-55
  ADDRS .fa_sb,     .fa_sh,     .fa_swl,    .fa_sw,     .fa_swr,    .fa_mfc0,   .fa_mtc0,   .fa_cfc0     ; 56-63
  ADDRS .fa_cop0,   .fa_bc0f,   .fa_bc0t,   .fa_tlbr,   .fa_tlbwi,  .fa_tlbwr,  .fa_tlbp,   .fa_rfe      ; 64-71
  ADDRS .fa_cop0,   .fa_mfc1,   .fa_mtc1,   .fa_bc1f,   .fa_bc1t,   .fa_fpu,    .f_x_alu,   .f_x_alu     ; 72-79
%rep 8
  ADDRS .f_x_alu                                                                                ; 80-87  COP2, COP3
%endrep
  ADDRS .fa_lwc1,   .f_x_alu,   .f_x_alu,   .fa_swc1,   .f_x_alu,   .f_x_alu,   .fa_cfc1,   .fa_ctc1     ; 88-95
.ff_table: ADDRS                                  ; by fop (R3K_FOP_*, the order of fpu_info)
  ADDRS .fa_fpu_generic, .ff_add_s, .ff_add_d, .ff_sub_s, .ff_sub_d, .ff_mul_s, .ff_mul_d
  ADDRS .ff_div_s, .ff_div_d, .ff_abs_s, .ff_abs_d, .ff_mov_s, .ff_mov_d, .ff_neg_s
  ADDRS .ff_neg_d, .ff_cvt_s_d, .ff_cvt_s_w, .ff_cvt_d_s, .ff_cvt_d_w, .ff_cvt_w_s, .ff_cvt_w_d
  ADDRS .ff_c_s, .ff_c_d
.f_mtable: ADDRS
  ADDRS .f_alu,     .fm_lb,     .fm_lbu,    .fm_lh,     .fm_lhu,    .fm_lw,     .fm_lwl,    .fm_lwr      ; 0-7
  ADDRS .fm_partial, .fm_partial, .fm_sw,   .fm_partial, .fm_partial, .fm_mtc0, .fm_mfc,    .fm_lwc1     ; 8-15
  ADDRS .fm_mtc1                                                                                         ; 16
.f_tables_end: ADDRS                              ; (assert: one entry per operation id, FPU
                                                  ; operation, mem op)
  times -(((.ff_table - .f_table) != R3K_OP_COUNT * 8) & 1) db 0
  times -(((.f_mtable - .ff_table) != R3K_FOP_COUNT * 8) & 1) db 0
  times -(((.f_tables_end - .f_mtable) != R3K_MEM_OPS * 8) & 1) db 0
section .text


; ════════════════════════════════════════════════════════════════════════════════════════════════
;  Shared slow-path routines (called from inside the stages)
; ════════════════════════════════════════════════════════════════════════════════════════════════

;
; r3k_exc_take - take an exception (r3k.inc section 5)
;   in:  ebx = ExcCode | R3K_XK_*, esi = pc of the faulting instruction, edi = its BD flag,
;        r8d = BadVAddr (used if R3K_XK_BADVA)
;   out: r13d = vector, L_rd nullified, fetch window invalidated, IF unblocked
;   clobbers rax, rcx, rdx
;
r3k_exc_take:
  inc qword [C(stat_exc)]
  mov eax, [CAUSE]
  and eax, ~(R3K_CAUSE_BD | R3K_CAUSE_EXCCODE)
  mov ecx, ebx
  and ecx, 0x1F
  cmp ecx, R3K_EXC_CPU
  jne .ce_done
  and eax, ~R3K_CAUSE_CE
  mov edx, ebx
  shr edx, R3K_XK_CE_SHIFT
  and edx, 3
  shl edx, R3K_CAUSE_CE_BIT
  or eax, edx
.ce_done:
  shl ecx, 2
  or eax, ecx                                     ; ExcCode
  mov ecx, esi                                    ; EPC
  test edi, edi
  jz .bd_done
  sub ecx, 4
  or eax, R3K_CAUSE_BD
.bd_done:
  mov [CAUSE], eax
  mov [C0(R3K_C0_EPC)], ecx
  test ebx, R3K_XK_BADVA
  jz .badva_done
  mov [C0(R3K_C0_BADVADDR)], r8d
.badva_done:
  test ebx, R3K_XK_TLB
  jz .tlb_done
  mov eax, r8d
  shr eax, 10
  and eax, R3K_CONTEXT_BADVPN                     ; va[30:12] → BadVPN[20:2]
  mov ecx, [C0(R3K_C0_CONTEXT)]
  and ecx, R3K_CONTEXT_WMASK
  or eax, ecx
  mov [C0(R3K_C0_CONTEXT)], eax
  mov eax, r8d
  and eax, R3K_PAGE_MASK
  mov ecx, [C0(R3K_C0_ENTRYHI)]
  and ecx, R3K_ENTRYHI_ASID
  or eax, ecx
  mov [C0(R3K_C0_ENTRYHI)], eax
.tlb_done:
  mov eax, [STATUS]                               ; push the KU/IE stack
  mov ecx, eax
  and eax, ~R3K_STATUS_KUIE
  shl ecx, 2
  and ecx, 0x3C
  or eax, ecx
  mov [STATUS], eax
  mov ecx, R3K_VEC_UTLB                           ; vector
  mov edx, R3K_VEC_BEV_UTLB
  test eax, R3K_STATUS_BEV
  cmovnz ecx, edx
  lea edx, [rcx + 0x80]
  test ebx, R3K_XK_UTLB
  cmovz ecx, edx
  mov r13d, ecx
  lea rax, [C(fake_bubble)]                       ; nullify L_rd
  mov [C(rd_entry)], rax
  mov dword [C(rd_tag)], R3K_TAG_FAKE
  mov byte [C(rd_bd)], 0
  mov byte [C(if_blocked)], 0
  jmp r3k_mode_changed                            ; (tail call)

;
; r3k_mode_changed - recompute what depends on Status/Cause/EntryHi: dseg_kind (KUc), dprobe
; (KUc, ASID), int_req, and invalidate the fetch window (KUc, SwC).
;   clobbers rax, rcx, rdx
;
r3k_mode_changed:
  mov eax, [STATUS]
  mov rcx, DSEG_KERNEL
  mov rdx, DSEG_USER
  test eax, R3K_STATUS_KUC
  cmovnz rcx, rdx
  mov [C(dseg_kind)], rcx
  mov ecx, eax
  shr ecx, 1
  and ecx, 1                                      ; KUc
  mov edx, [C0(R3K_C0_ENTRYHI)]
  and edx, R3K_ENTRYHI_ASID
  or ecx, edx
  mov [C(dprobe)], ecx                            ; (the data translation cache's keys)
  mov ecx, [CAUSE]
  and ecx, eax
  and ecx, R3K_CAUSE_IP                           ; Cause.IP & Status.IM
  setnz cl
  and cl, al                                      ; && IEc (bit 0)
  and cl, 1
  mov [C(int_req)], cl
  mov dword [C(if_page_va)], 1
  ret

;
; r3k_random_value - ecx = current Random index (63 down to 8, one step per cycle)
;   clobbers rax, rdx
;
r3k_random_value:
  mov rax, r15
  sub rax, [C(random_epoch)]
  xor edx, edx
  mov ecx, 56
  div rcx
  mov ecx, 63
  sub ecx, edx
  ret

;
; ════════════════════════════════════════════════════════════════════════════════════════════════
;  The R3010 (r3k.inc section 13)
; ════════════════════════════════════════════════════════════════════════════════════════════════
;
;  The arithmetic is the host's SSE arithmetic, which is IEEE 754 like the R3010's: same
;  formats, same four rounding modes, correctly rounded add/sub/mul/div/convert.  What differs is
;  around the edges, and is handled before and after the host operation:
;
;    before   NaN operands         MIPS-I NaNs are signalling when the fraction MSB is *set* -
;                                  the opposite of x86.  The R3010 result is its default quiet
;                                  NaN whatever the operands; V if any was signalling.  So NaN
;                                  operands never reach the host.
;             denormal operands    the R3010 doesn't handle them: Cause.E (software emulates)
;    after    host flags           IE → V (and the result is the R3010's default quiet NaN, not
;                                  x86's 0xFFC00000...), ZE → Z, OE → O, PE → I
;             tiny result          UE (x86 detects tininess after rounding and, with UE masked,
;                                  only reports it when the result is also inexact) or an exact
;                                  denormal result: Cause.E alone
;
;  The guest rounding mode goes into MXCSR.RC for the operation, with every exception masked and
;  the flags clear, and the host MXCSR is restored after.
;
;  The handlers (fpu_ops, indexed by fop) are called with
;      xmm0 = FGR fs, xmm1 = FGR ft (32 or 64 bits, by the operation's source format),
;      ebx[11:8] = the C.cond condition, MXCSR = guest rounding, flags clear
;  and return
;      rax = result (S / W in eax, D in rax, C as 0/1)
;      ecx = its exception set (R3K_FX_*), or -1: "take it from the host flags, float result",
;            or -2: "from the host flags, integer result" (CVT.W: IE → E, PE → I)
;  clobbering rax, rcx, rdx, r10, r11, xmm0-xmm3 only.
;

; fpu_info[fop]: latency (7:0) | unit (9:8: 0 add, 1 multiply, 2 divide) | FPI_* flags
FPI_FT  equ 1 << 16           ; ft is a source
FPI_SD  equ 1 << 17           ; the sources are doubles
FPI_DD  equ 1 << 18           ; the result is a double
FPI_C   equ 1 << 19           ; the result is C, not FGR fd
FPI_W   equ 1 << 20           ; the result is a word (CVT.W): Cause.E still writes it, as 0
%define FPI(lat, unit, flags) dd (lat) | ((unit) << 8) | (flags)

[section .rdata]
align 64
fpu_info:
  FPI( 0, 0, 0)                                   ;  0 unimplemented (never looked up)
  FPI( 2, 0, FPI_FT)                              ;  1 ADD.S
  FPI( 2, 0, FPI_FT | FPI_SD | FPI_DD)            ;  2 ADD.D
  FPI( 2, 0, FPI_FT)                              ;  3 SUB.S
  FPI( 2, 0, FPI_FT | FPI_SD | FPI_DD)            ;  4 SUB.D
  FPI( 4, 1, FPI_FT)                              ;  5 MUL.S
  FPI( 5, 1, FPI_FT | FPI_SD | FPI_DD)            ;  6 MUL.D
  FPI(12, 2, FPI_FT)                              ;  7 DIV.S
  FPI(19, 2, FPI_FT | FPI_SD | FPI_DD)            ;  8 DIV.D
  FPI( 1, 0, 0)                                   ;  9 ABS.S
  FPI( 1, 0, FPI_SD | FPI_DD)                     ; 10 ABS.D
  FPI( 1, 0, 0)                                   ; 11 MOV.S
  FPI( 1, 0, FPI_SD | FPI_DD)                     ; 12 MOV.D
  FPI( 1, 0, 0)                                   ; 13 NEG.S
  FPI( 1, 0, FPI_SD | FPI_DD)                     ; 14 NEG.D
  FPI( 2, 0, FPI_SD)                              ; 15 CVT.S.D
  FPI( 3, 0, 0)                                   ; 16 CVT.S.W
  FPI( 1, 0, FPI_DD)                              ; 17 CVT.D.S
  FPI( 3, 0, FPI_DD)                              ; 18 CVT.D.W
  FPI( 3, 0, FPI_W)                               ; 19 CVT.W.S
  FPI( 3, 0, FPI_SD | FPI_W)                      ; 20 CVT.W.D
  FPI( 2, 0, FPI_FT | FPI_C)                      ; 21 C.cond.S
  FPI( 2, 0, FPI_FT | FPI_SD | FPI_C)             ; 22 C.cond.D
  times -((($ - fpu_info) != R3K_FOP_COUNT * 4) & 1) db 0

fpu_ops: ADDRS
  ADDRS 0,           fop_add_s,   fop_add_d,   fop_sub_s,   fop_sub_d,   fop_mul_s,   fop_mul_d
  ADDRS fop_div_s,   fop_div_d,   fop_abs_s,   fop_abs_d,   fop_mov_s,   fop_mov_d,   fop_neg_s
  ADDRS fop_neg_d,   fop_cvt_s_d, fop_cvt_s_w, fop_cvt_d_s, fop_cvt_d_w, fop_cvt_w_s, fop_cvt_w_d
  ADDRS fop_c_s,     fop_c_d
fpu_ops_end: ADDRS
  times -(((fpu_ops_end - fpu_ops) != R3K_FOP_COUNT * 8) & 1) db 0

; FCR31.RM → MXCSR: every exception masked, flags clear, RC = nearest / zero / +inf / -inf
[section .rdata]
fpu_mxcsr:
  dd 0x1F80 | (0 << 13), 0x1F80 | (3 << 13), 0x1F80 | (2 << 13), 0x1F80 | (1 << 13)
__SECT__

;
; r3k_fp_rm_load - inside r3k_run: load MXCSR with the guest's rounding mode (FCR31.RM),
; every exception masked and the flags clear, and note it in fp_mxcsr.  Called when a run
; starts and whenever CTC1 writes FCR31, so that during a run MXCSR.RC is always the guest's
; (the fused loop's R3010 operations rely on it, r3k_fpu_op checks).  Preserves every register
; but the flags.
;
r3k_fp_rm_load:
  push rax
  push rcx
  mov eax, [C(fcr31)]
  and eax, R3K_FCR31_RM
  lea rcx, [fpu_mxcsr]
  mov eax, [rcx + rax*4]
  mov [C(fp_mxcsr)], eax
  vldmxcsr [C(fp_mxcsr)]
  pop rcx
  pop rax
  ret

;
; r3k_fp_wait - the R3010 interlock: stall until cycle rax (nothing if it has passed).  A stall
; is a stop event for an instruction stream.
;   clobbers rax
;
r3k_fp_wait:
  cmp rax, r15
  jbe .done
  STREAM_STOP
  sub rax, r15
  jbe .done
  STALL rax
.done:
  ret

;
; r3k_fp_pin - re-evaluate FpInt from FCR31 (asserted while Cause has E or an enabled
; exception) and, if it changed, Cause.IP and int_req.  fpint > 5: not connected.
;   clobbers rax, rcx, rdx
;
r3k_fp_pin:
  mov eax, [C(fcr31)]
  mov ecx, eax
  shr ecx, 7
  and ecx, 0x1F                                   ; Enables
  or ecx, R3K_FX_E                                ; E is always "enabled"
  shr eax, 12
  and eax, ecx                                    ; Cause & that: asserted if non-zero
  mov ecx, [C(fpint)]
  xor edx, edx
  cmp ecx, 5
  ja .have
  add ecx, 10                                     ; Cause.IP bit of the pin
  bts edx, ecx
  test eax, eax
  cmovz edx, eax
.have:
  cmp edx, [C(fp_irq)]
  je .same
  mov [C(fp_irq)], edx
  mov eax, [CAUSE]
  and eax, ~R3K_CAUSE_IP_PINS
  or eax, [C(int_pins)]
  or eax, edx
  mov [CAUSE], eax
  jmp r3k_mode_changed                            ; int_req (tail call)
.same:
  ret

;
; r3k_fpu_op - an R3010 operation in ALU.  CU1 has been checked.
;   in:  ebx = imm (fop | cond << 8 | fd << 16), alu_pre rs/rt bytes = fs/ft
;        (r3k_fpu_op_regs: esi = fs, edi = ft instead)
;   out: eax = 1 if the operation trapped while the CPU takes interrupts (the caller raises Int
;        on it, precisely), else 0.  L_mem written (no access; mem_early = the FGR written).
;        r15 advanced by the interlock stall, if any.
;   clobbers rax, rcx, rdx, rsi, rdi, r8-r11, xmm0-xmm5.  Called with rsp 8 mod 16.
;
r3k_fpu_op:
  movzx esi, byte [C(alu_pre) + 1]                ; fs
  movzx edi, byte [C(alu_pre) + 2]                ; ft
r3k_fpu_op_regs:
  push rbx
  sub rsp, 16                                     ; [rsp] host MXCSR, [rsp+4] guest, [rsp+8] after
  movzx ecx, bl                                   ; fop
  test ecx, ecx
  jz .unimpl
  lea r8, [fpu_info]
  mov r8d, [r8 + rcx*4]                           ; r8d = descriptor
  mov r9d, ebx
  shr r9d, 16
  and r9d, 31                                     ; r9d = fd
  ;
  ; Interlock: issue when the sources and the destination (no write may overtake a pending
  ; one) are ready and the unit is free.  A double is two FGRs: both halves count.
  ;
  mov rax, [C(fgr_ready) + rsi*8]
  test r8d, FPI_SD
  jz .i1
  cmp rax, [C(fgr_ready) + rsi*8 + 8]
  cmovb rax, [C(fgr_ready) + rsi*8 + 8]
.i1:
  test r8d, FPI_FT
  jz .i2
  cmp rax, [C(fgr_ready) + rdi*8]
  cmovb rax, [C(fgr_ready) + rdi*8]
  test r8d, FPI_SD
  jz .i2
  cmp rax, [C(fgr_ready) + rdi*8 + 8]
  cmovb rax, [C(fgr_ready) + rdi*8 + 8]
.i2:
  test r8d, FPI_C
  jnz .i3
  cmp rax, [C(fgr_ready) + r9*8]
  cmovb rax, [C(fgr_ready) + r9*8]
  test r8d, FPI_DD
  jz .i3
  cmp rax, [C(fgr_ready) + r9*8 + 8]
  cmovb rax, [C(fgr_ready) + r9*8 + 8]
.i3:
  mov r10d, r8d
  shr r10d, 8
  and r10d, 3                                     ; unit
  cmp rax, [C(fp_unit) + r10*8]
  cmovb rax, [C(fp_unit) + r10*8]
  cmp rax, r15
  jbe .issue
  call r3k_fp_wait                                ; (a stall)
.issue:
  ;
  ; Issue at r15: the timing (whatever the operation turns out to raise).
  ;
  movzx eax, r8b
  add rax, r15                                    ; result ready
  cmp rax, [C(fp_done)]
  jbe .t1
  mov [C(fp_done)], rax
.t1:
  lea r11, [r15 + 1]                              ; add unit: pipelined, busy 1 cycle
  test r10d, r10d
  cmovnz r11, rax                                 ; multiply, divide: busy until the result
  mov [C(fp_unit) + r10*8], r11
  test r8d, FPI_C
  jnz .t2
  mov [C(fgr_ready) + r9*8], rax
  test r8d, FPI_DD
  jz .t2
  mov [C(fgr_ready) + r9*8 + 8], rax
.t2:
  ;
  ; The operation.
  ;
  test r8d, FPI_SD
  jz .single
  vmovq xmm0, [C(fgr) + rsi*4]
  vmovq xmm1, [C(fgr) + rdi*4]
  jmp .operands
.single:
  vmovd xmm0, [C(fgr) + rsi*4]
  vmovd xmm1, [C(fgr) + rdi*4]
.operands:
  ;
  ; The host's MXCSR: the guest's rounding mode for the operation, and - where the host's
  ; exception flags decide the R3010's - clear flags before it and its flags after.
  ;
  ; Inside r3k_run (fp_mxcsr != 0) the guest's rounding mode stays loaded from one operation
  ; to the next, and the handler is first called in fast mode (esi = 1): it works the exceptions
  ; out itself, without the flags (reading MXCSR costs about as much as the rest of the
  ; operation), for the ordinary operands and results that can only raise I.  For anything
  ; else it returns ecx < 0, and is called again in the ordinary way, from clear flags.  Its
  ; flags are therefore never trusted in between (fp_mxcsr | 0x3F after a fast operation).
  ;
  mov eax, [C(fcr31)]
  and eax, R3K_FCR31_RM
  lea rdx, [fpu_mxcsr]
  mov eax, [rdx + rax*4]
  mov [rsp + 4], eax                              ; the guest's, flags clear
  mov edx, [C(fp_mxcsr)]
  and edx, ~0x3F                                  ; (flags aside)
  cmp edx, eax
  je .loaded
  vldmxcsr [rsp + 4]                              ; another rounding mode
  mov [C(fp_mxcsr)], eax
.loaded:
  mov esi, 1                                      ; fast mode
  lea rdx, [fpu_ops]
  call [rdx + rcx*8]                              ; rax = result, ecx = exceptions, or < 0
  test ecx, ecx
  js .host_flags
  or dword [C(fp_mxcsr)], 0x3F                    ; (whatever flags it left: not trusted)
  jmp .have
.host_flags:                                      ; again, the ordinary way, from clear flags
  vldmxcsr [rsp + 4]
  xor esi, esi
  movzx ecx, bl
  lea rdx, [fpu_ops]
  call [rdx + rcx*8]                              ; rax = result, ecx = exceptions / -1 / -2
  vstmxcsr [rsp + 8]
  mov edx, [rsp + 8]
  mov [C(fp_mxcsr)], edx
  test ecx, ecx
  jns .have
  ;
  ; Exceptions from the host flags (MXCSR: IE 0x01, ZE 0x04, OE 0x08, UE 0x10, PE 0x20).
  ;
  mov edx, [rsp + 8]
  cmp ecx, -2
  je .int_flags
  test edx, 0x10
  jnz .tiny                                       ; tiny and inexact
  test r8d, FPI_DD
  jnz .dd
  mov r10d, eax                                   ; tiny and exact: a denormal result
  and r10d, 0x7FFFFFFF
  dec r10d
  cmp r10d, 0x007FFFFF
  jb .tiny
  jmp .flags
.dd:
  mov r10, rax
  btr r10, 63
  dec r10
  mov r11, 0x000FFFFFFFFFFFFF
  cmp r10, r11
  jb .tiny
.flags:
  xor ecx, ecx
  mov r10d, R3K_FX_I
  test edx, 0x20
  cmovnz ecx, r10d
  mov r10d, ecx
  or r10d, R3K_FX_O
  test edx, 0x08
  cmovnz ecx, r10d
  mov r10d, ecx
  or r10d, R3K_FX_Z
  test edx, 0x04
  cmovnz ecx, r10d
  test edx, 0x01
  jz .have
  or ecx, R3K_FX_V                                ; invalid: the R3010's default quiet NaN
  mov eax, 0x7FBFFFFF
  test r8d, FPI_DD
  jz .have
  mov rax, 0x7FF7FFFFFFFFFFFF
  jmp .have
.tiny:
  mov ecx, R3K_FX_E
  jmp .have
.int_flags:                                       ; CVT.W: invalid (NaN, inf, out of range) → E
  xor ecx, ecx
  mov r10d, R3K_FX_I
  test edx, 0x20
  cmovnz ecx, r10d
  mov r10d, R3K_FX_E
  test edx, 0x01
  cmovnz ecx, r10d
  ;
  ; Commit.  ecx = the exception set.  Cause = ecx; trap (FpInt) if E or an enabled exception.
  ; An IEEE exception (V Z O U I), trapped or not, sets its Flags and writes the result (the
  ; default one); only E writes nothing, except CVT.W's 0 (r3k.inc section 13).
  ;
.have:
  mov edx, [C(fcr31)]
  and edx, ~R3K_FCR31_CAUSE
  mov r10d, ecx
  shl r10d, 12
  or edx, r10d                                    ; Cause
  mov r10d, edx
  shr r10d, 7
  and r10d, ecx
  and r10d, 0x1F                                  ; enabled exceptions raised: a trap
  mov r11d, r10d                                  ; r11d != 0: a trap (kept until .pin)
  test ecx, R3K_FX_E
  jz .ieee
  mov r11d, 1                                     ; E: always a trap, no Flags
  test r8d, FPI_W
  jz .trap                                        ; nothing written but Cause
  xor eax, eax                                    ; CVT.W: the word written is 0
  jmp .write
.ieee:
  mov r10d, ecx                                   ; Flags |= Cause, write the result
  shl r10d, 2
  or edx, r10d
.write:
  test r8d, FPI_C
  jnz .cond
  mov [C(fcr31)], edx
  test r8d, FPI_DD
  jz .ws
  mov [C(fgr) + r9*4], rax
  jmp .wrote
.ws:
  mov [C(fgr) + r9*4], eax
.wrote:
  mov ecx, R3K_EARLY_FGR                          ; L_mem: no access, early-wrote FGR fd
  mov r10d, R3K_EARLY_FGR | R3K_EARLY_FGR_D
  test r8d, FPI_DD
  cmovnz ecx, r10d
  or ecx, r9d
  shl ecx, 16
  mov [C(mem_op)], ecx
  jmp .pin
.cond:                                            ; C: the old one shows until 2 cycles on
  FP_COND r10d
  mov [C(fp_cold)], r10d
  and edx, ~R3K_FCR31_C
  shl eax, 23
  or edx, eax
  mov [C(fcr31)], edx
  movzx eax, r8b
  add rax, r15
  mov [C(fp_cready)], rax
  mov dword [C(mem_op)], MEMCTL_NONE
.pin:
  ; FpInt follows Cause & (Enables | E), which for this Cause is exactly "a trap": with no
  ; trap it is deasserted, which only changes anything if it was asserted.
  test r11d, r11d
  jnz .pin_trap
  xor eax, eax
  cmp dword [C(fp_irq)], 0
  je .ret
  call r3k_fp_pin                                 ; (released)
  xor eax, eax
.ret:
  add rsp, 16
  pop rbx
  ret
.pin_trap:
  call r3k_fp_pin
  movzx eax, byte [C(int_req)]                    ; a trap: Int now if the CPU takes it
  add rsp, 16
  pop rbx
  ret
.trap:                                            ; E: nothing written but Cause
  mov [C(fcr31)], edx
  mov dword [C(mem_op)], MEMCTL_NONE
  call r3k_fp_pin
  movzx eax, byte [C(int_req)]
  add rsp, 16
  pop rbx
  ret
.unimpl:                                          ; no timing: E at once
  xor r8d, r8d                                    ; (no descriptor: not a CVT.W)
  mov ecx, R3K_FX_E
  jmp .have

;
; ── handlers ────────────────────────────────────────────────────────────────────────────────────
;
;  in:  xmm0, xmm1 = fs, ft (low single or double), ebx = imm, esi = 1 for fast mode
;  out: rax/eax = the result; ecx = the exception set (R3K_FX_*), or -1: from the host's flags,
;       or -2: CVT.W, from the host's flags (IE → E)
;
;  Fast mode (r3k_fpu_op, .operands): MXCSR has the right rounding mode but its flags are left
;  over, so ecx must not be -1 or -2: either the exception set, worked out without the flags, or
;  any negative value to be called again the ordinary way (and then xmm0 and xmm1 must still
;  hold the operands: fast mode works in xmm2-xmm5).  An ordinary operation - no NaN, no
;  denormal, and a result that is finite, nonzero and not at either end of the exponent range,
;  so not tiny (before or after rounding) and not an overflow in any rounding mode - can only
;  raise I, and I is an exactness test:
;      add, sub      TwoSum (6 operations in round to nearest): a + b = s + e exactly; exact
;                    iff e = 0
;      mul, div D    a * b - RN(a * b), a - RN(a / b) * b by FMA, both exact while they don't
;                    underflow: the result and the dividend at least 2^-895 (exponent 0x80)
;      mul, div S    in double, where the product of two singles is exact: r = a * b, r * b = a
;      CVT           the round trip back is exact
;  The tests run with embedded rounding (round to nearest, exceptions suppressed), whatever the
;  guest's mode.
;
; fpu_pre2_s / fpu_pre1_s / fpu_pre2_d / fpu_pre1_d: the operands' special cases.
;   in:  eax/edx (S) or rax/rdx (D) = operand(s)
;   out: ecx = -1: ordinary operands, go on.  Else ecx = the exception set and rax = the result:
;        a NaN operand → default quiet NaN, V if any NaN is signalling; a denormal → E.
;        (A NaN takes precedence over a denormal.)
;   clobbers r10, r11
;
fpu_pre1_s:
  mov edx, eax
fpu_pre2_s:
  mov r10d, eax                                   ; both exponents in 1..0xFE: ordinary
  shr r10d, 23
  movzx r10d, r10b
  dec r10d
  mov r11d, edx
  shr r11d, 23
  movzx r11d, r11b
  dec r11d
  cmp r10d, 0xFD
  ja .look
  cmp r11d, 0xFD
  ja .look
  mov ecx, -1
  ret
.look:                                            ; zero, infinite, denormal or NaN
  mov r10d, eax
  and r10d, 0x7FFFFFFF
  mov r11d, edx
  and r11d, 0x7FFFFFFF
  xor ecx, ecx
  cmp r10d, 0x7F800000
  ja .nan
  cmp r11d, 0x7F800000
  ja .nan
  dec r10d
  dec r11d
  cmp r10d, 0x007FFFFF
  jb .denormal
  cmp r11d, 0x007FFFFF
  jb .denormal
  mov ecx, -1
  ret
.denormal:
  mov ecx, R3K_FX_E
  xor eax, eax
  ret
.nan:
  cmp r10d, 0x7FC00000                            ; NaN with the fraction MSB set: signalling
  jb .n1
  mov ecx, R3K_FX_V
.n1:
  cmp r11d, 0x7FC00000
  jb .n2
  mov ecx, R3K_FX_V
.n2:
  mov eax, 0x7FBFFFFF
  ret

fpu_pre1_d:
  mov rdx, rax
fpu_pre2_d:
  mov r10, rax                                    ; both exponents in 1..0x7FE: ordinary
  shr r10, 52
  and r10d, 0x7FF
  dec r10d
  mov r11, rdx
  shr r11, 52
  and r11d, 0x7FF
  dec r11d
  cmp r10d, 0x7FD
  ja .look
  cmp r11d, 0x7FD
  ja .look
  mov ecx, -1
  ret
.look:                                            ; zero, infinite, denormal or NaN
  mov r10, rax
  btr r10, 63
  mov r11, rdx
  btr r11, 63
  xor ecx, ecx
  push rbx
  mov rbx, 0x7FF0000000000000
  cmp r10, rbx
  ja .nan
  cmp r11, rbx
  ja .nan
  mov rbx, 0x000FFFFFFFFFFFFF
  dec r10
  dec r11
  cmp r10, rbx
  jb .denormal
  cmp r11, rbx
  jb .denormal
  pop rbx
  mov ecx, -1
  ret
.denormal:
  pop rbx
  mov ecx, R3K_FX_E
  xor eax, eax
  ret
.nan:
  mov rbx, 0x7FF8000000000000
  cmp r10, rbx
  jb .n1
  mov ecx, R3K_FX_V
.n1:
  cmp r11, rbx
  jb .n2
  mov ecx, R3K_FX_V
.n2:
  pop rbx
  mov rax, 0x7FF7FFFFFFFFFFFF
  ret

%macro FBIN_S 2                                   ; ADD/SUB/MUL/DIV.S: op, add/sub/mul/div
  vmovd eax, xmm0
  vmovd edx, xmm1
  call fpu_pre2_s
  test ecx, ecx
  jns %%ret
  test esi, esi
  jnz %%fast
  %1 xmm0, xmm0, xmm1
  vmovd eax, xmm0
%%ret:
  ret
%%fast:
  %1 xmm2, xmm0, xmm1                             ; the result, in the guest's rounding mode
  vmovd eax, xmm2
  mov r10d, eax
  shr r10d, 23
  movzx r10d, r10b
  sub r10d, 2
  cmp r10d, 0xFD - 2
  ja %%ret                                        ; exponent outside 2..0xFD: the host's flags
  EXACT_S %2
  ret
%endmacro
%macro FBIN_D 2                                   ; ADD/SUB/MUL/DIV.D: op, add/sub/mul/div
  vmovq rax, xmm0
  vmovq rdx, xmm1
  call fpu_pre2_d
  test ecx, ecx
  jns %%ret
  test esi, esi
  jnz %%fast
  %1 xmm0, xmm0, xmm1
  vmovq rax, xmm0
%%ret:
  ret
%%fast:
%ifidn %2, div
  shr rax, 52
  and eax, 0x7FF
  cmp eax, 0x80
  jb %%ret                                        ; a tiny dividend: the host's flags
  %xdefine FBIN_LO 0x80
%elifidn %2, mul
  %xdefine FBIN_LO 0x80
%else
  %xdefine FBIN_LO 2
%endif
  %1 xmm2, xmm0, xmm1                             ; the result, in the guest's rounding mode
  vmovq rax, xmm2
  mov r10, rax
  shr r10, 52
  and r10d, 0x7FF
  sub r10d, FBIN_LO
  cmp r10d, 0x7FD - FBIN_LO
  ja %%ret                                        ; exponent outside LO..0x7FD: the host's flags
  EXACT_D %2
  ret
%endmacro

fop_add_s: FBIN_S vaddss, add
fop_sub_s: FBIN_S vsubss, sub
fop_mul_s: FBIN_S vmulss, mul
fop_div_s: FBIN_S vdivss, div
fop_add_d: FBIN_D vaddsd, add
fop_sub_d: FBIN_D vsubsd, sub
fop_mul_d: FBIN_D vmulsd, mul
fop_div_d: FBIN_D vdivsd, div

fop_abs_s:                                        ; sign bit operations: never an exception
  vmovd eax, xmm0
  and eax, 0x7FFFFFFF
  xor ecx, ecx
  ret
fop_neg_s:
  vmovd eax, xmm0
  xor eax, 0x80000000
  xor ecx, ecx
  ret
fop_mov_s:
  vmovd eax, xmm0
  xor ecx, ecx
  ret
fop_abs_d:
  vmovq rax, xmm0
  btr rax, 63
  xor ecx, ecx
  ret
fop_neg_d:
  vmovq rax, xmm0
  btc rax, 63
  xor ecx, ecx
  ret
fop_mov_d:
  vmovq rax, xmm0
  xor ecx, ecx
  ret

fop_cvt_s_d:
  vmovq rax, xmm0
  call fpu_pre1_d
  test ecx, ecx
  js .go
  cmp ecx, R3K_FX_E
  je .ret
  mov eax, 0x7FBFFFFF                             ; NaN: the single default quiet NaN
.ret:
  ret
.go:
  test esi, esi
  jnz .fast
  vcvtsd2ss xmm0, xmm0, xmm0
  vmovd eax, xmm0
  ret
.fast:                                            ; rax = the operand: normal, zero or infinite
  vcvtsd2ss xmm2, xmm2, xmm0
  mov r10, rax
  vmovd eax, xmm2
  shr r10, 52
  and r10d, 0x7FF
  jz .exact                                       ; zero
  cmp r10d, 0x7FF
  je .exact                                       ; infinite
  mov r10d, eax
  shr r10d, 23
  movzx r10d, r10b
  sub r10d, 2
  cmp r10d, 0xFD - 2
  ja .ret                                         ; (ecx = -1: the host's flags)
  vcvtss2sd xmm3, xmm3, xmm2
  FX_I_IF_NE xmm3, xmm0
  ret
.exact:
  xor ecx, ecx
  ret
fop_cvt_d_s:
  vmovd eax, xmm0
  call fpu_pre1_s
  test ecx, ecx
  js .go
  cmp ecx, R3K_FX_E
  je .ret
  mov rax, 0x7FF7FFFFFFFFFFFF                     ; NaN: the double default quiet NaN
.ret:
  ret
.go:
  vcvtss2sd xmm0, xmm0, xmm0                      ; (exact: nothing to raise, in any mode)
  vmovq rax, xmm0
  test esi, esi
  jz .ret
  xor ecx, ecx
  ret
fop_cvt_s_w:
  vmovd eax, xmm0
  test esi, esi
  jnz .fast
  vcvtsi2ss xmm0, xmm0, eax
  vmovd eax, xmm0
  mov ecx, -1
  ret
.fast:
  vcvtsi2sd xmm3, xmm3, eax                       ; w, exactly
  vcvtsi2ss xmm2, xmm2, eax
  vmovd eax, xmm2
  vcvtss2sd xmm4, xmm4, xmm2
  FX_I_IF_NE xmm3, xmm4
  ret
fop_cvt_d_w:                                      ; (exact: nothing to raise)
  vmovd eax, xmm0
  vcvtsi2sd xmm0, xmm0, eax
  vmovq rax, xmm0
  mov ecx, -1
  test esi, esi
  jz .ret
  xor ecx, ecx
.ret:
  ret
fop_cvt_w_s:                                      ; a NaN or a denormal: E; the rest by RM,
  vmovd eax, xmm0                                 ; infinities and out of range → IE → E
  call fpu_pre1_s
  test ecx, ecx
  js .go
  mov ecx, R3K_FX_E
  ret
.go:
  test esi, esi
  jnz .fast
  vcvtss2si eax, xmm0
  mov ecx, -2
  ret
.fast:                                            ; |x| < 2^30: in range whatever the rounding
  shr eax, 23
  movzx eax, al
  cmp eax, 127 + 30
  jae .go_host                                    ; (ecx = -1: the host's flags)
  vcvtss2si eax, xmm0
  vcvtsi2sd xmm3, xmm3, eax
  vcvtss2sd xmm4, xmm4, xmm0
  FX_I_IF_NE xmm3, xmm4
.go_host:
  ret
fop_cvt_w_d:
  vmovq rax, xmm0
  call fpu_pre1_d
  test ecx, ecx
  js .go
  mov ecx, R3K_FX_E
  ret
.go:
  test esi, esi
  jnz .fast
  vcvtsd2si eax, xmm0
  mov ecx, -2
  ret
.fast:                                            ; |x| < 2^30: in range whatever the rounding
  shr rax, 52
  and eax, 0x7FF
  cmp eax, 1023 + 30
  jae .go_host                                    ; (ecx = -1: the host's flags)
  vcvtsd2si eax, xmm0
  vcvtsi2sd xmm3, xmm3, eax
  FX_I_IF_NE xmm3, xmm0
.go_host:
  ret

;
; C.cond: C = (cond.0 & unordered) | (cond.1 & equal) | (cond.2 & less).  V for a signalling
; NaN operand, or for any NaN when cond.3 (the signalling compares) is set.  Denormals compare
; normally (the host compare, DAZ off).
;
fop_c_s:
  vmovd r10d, xmm0
  vmovd r11d, xmm1
  and r10d, 0x7FFFFFFF
  and r11d, 0x7FFFFFFF
  xor ecx, ecx
  xor eax, eax                                    ; eax = unordered
  cmp r10d, 0x7F800000
  jbe .a
  mov eax, 1
  cmp r10d, 0x7FC00000
  jb .a
  mov ecx, R3K_FX_V
.a:
  cmp r11d, 0x7F800000
  jbe .b
  mov eax, 1
  cmp r11d, 0x7FC00000
  jb .b
  mov ecx, R3K_FX_V
.b:
  test eax, eax
  jnz fpu_c_unordered
  vucomiss xmm0, xmm1
  jmp fpu_c_ordered
fop_c_d:
  vmovq r10, xmm0
  vmovq r11, xmm1
  btr r10, 63
  btr r11, 63
  mov rdx, 0x7FF0000000000000
  xor ecx, ecx
  xor eax, eax
  cmp r10, rdx
  jbe .a
  mov eax, 1
  bt r10, 51
  jnc .a
  mov ecx, R3K_FX_V
.a:
  cmp r11, rdx
  jbe .b
  mov eax, 1
  bt r11, 51
  jnc .b
  mov ecx, R3K_FX_V
.b:
  test eax, eax
  jnz fpu_c_unordered
  vucomisd xmm0, xmm1
fpu_c_ordered:                                    ; flags of the compare: ZF equal, CF less
  sete al
  setb dl
  movzx eax, al
  movzx edx, dl
  lea eax, [rax + rdx*2]
  add eax, eax                                    ; equal → 2, less → 4
  mov edx, ebx
  shr edx, 8
  and eax, edx
  and eax, 6
  setnz al
  movzx eax, al
  ret
fpu_c_unordered:
  mov edx, ebx
  shr edx, 8
  mov eax, edx
  and eax, 1                                      ; C = cond.0
  test edx, 8
  jz .ret
  mov ecx, R3K_FX_V                               ; signalling compare
.ret:
  ret

;
; r3k_cop0_read - eax = COP0 register ecx (MFC0 view)
;   clobbers rax, rcx, rdx
;
r3k_cop0_read:
  and ecx, 31
  cmp ecx, R3K_C0_RANDOM
  je .random
  xor eax, eax
  cmp ecx, 16
  jae .done
  mov eax, [C(cop0) + rcx*4]
.done:
  ret
.random:
  call r3k_random_value
  mov eax, ecx
  shl eax, 8
  ret

;
; r3k_cop0_write - MTC0 commit: COP0 register ecx = edx, through the write masks
;   clobbers rax, rcx, rdx
;
r3k_cop0_write:
  and ecx, 31
  cmp ecx, R3K_C0_INDEX
  je .index
  cmp ecx, R3K_C0_ENTRYLO
  je .entrylo
  cmp ecx, R3K_C0_CONTEXT
  je .context
  cmp ecx, R3K_C0_ENTRYHI
  je .entryhi
  cmp ecx, R3K_C0_STATUS
  je .status
  cmp ecx, R3K_C0_CAUSE
  je .cause
  ret                                             ; Random, BadVAddr, EPC, PRId: read only
.index:
  mov eax, [C0(R3K_C0_INDEX)]
  and eax, ~R3K_INDEX_WMASK
  and edx, R3K_INDEX_WMASK
  or eax, edx
  mov [C0(R3K_C0_INDEX)], eax
  ret
.entrylo:
  and edx, R3K_ENTRYLO_WMASK
  mov [C0(R3K_C0_ENTRYLO)], edx
  ret
.context:
  mov eax, [C0(R3K_C0_CONTEXT)]
  and eax, ~R3K_CONTEXT_WMASK
  and edx, R3K_CONTEXT_WMASK
  or eax, edx
  mov [C0(R3K_C0_CONTEXT)], eax
  ret
.entryhi:
  and edx, R3K_ENTRYHI_WMASK
  mov [C0(R3K_C0_ENTRYHI)], edx
  mov dword [C(if_page_va)], 1                    ; the ASID matters to the micro-TLB match
  DPROBE                                          ; and to the data translation cache's keys
  ret
.status:                                          ; PE: writing 1 clears it, 0 leaves it
  mov eax, [STATUS]
  and eax, R3K_STATUS_PE
  andn eax, edx, eax                              ; old PE, unless written as 1
  and edx, R3K_STATUS_WMASK & ~R3K_STATUS_PE
  or edx, eax
  mov [STATUS], edx
  jmp r3k_mode_changed
.cause:
  mov eax, [CAUSE]
  and eax, ~R3K_CAUSE_WMASK
  and edx, R3K_CAUSE_WMASK
  or eax, edx
  mov [CAUSE], eax
  jmp r3k_mode_changed

;
; r3k_tlb_find - fully associative TLB lookup with AVX-512
;   in:  eax = probe (VPN | ASID)
;   out: ecx = lowest matching index, or -1.  r9 = the matching entries above it, a bit each
;        (0 when at most one matched).  Sets Status.TS on a multiple match of entries that
;        differ: the R3000's TLB shutdown, which the model doesn't do otherwise (r3k.inc section
;        1).  Entries that all have the same EntryHi and EntryLo leave it: IRIX 5.3 makes such
;        pairs in normal running, and a real machine runs IRIX, so it can't be shutting its TLB
;        down for them (docs/irix-tlb.md "Two identical entries for one page").
;   clobbers rcx, r9, zmm0, zmm1, k1-k4.  Preserves rax, rdx and the other registers.
;
;   Entry i matches when ((probe ^ tlb_hi[i]) & tlb_mask[i]) == 0, where tlb_mask[i] ignores
;   the ASID of global entries.  Four 16-lane compares cover the 64 entries.
;
r3k_tlb_find:
  V4
  vpbroadcastd zmm0, eax
  vpxord zmm1, zmm0, [C(tlb_hi) + 0]
  vptestnmd k1, zmm1, [C(tlb_mask) + 0]
  vpxord zmm1, zmm0, [C(tlb_hi) + 64]
  vptestnmd k2, zmm1, [C(tlb_mask) + 64]
  vpxord zmm1, zmm0, [C(tlb_hi) + 128]
  vptestnmd k3, zmm1, [C(tlb_mask) + 128]
  vpxord zmm1, zmm0, [C(tlb_hi) + 192]
  vptestnmd k4, zmm1, [C(tlb_mask) + 192]
  kunpckwd k1, k2, k1                             ; entries 31..0
  kunpckwd k3, k4, k3                             ; entries 63..32
  kunpckdq k1, k3, k1                             ; entries 63..0
  kmovq r9, k1
  V4_ELSE                                         ; (eight at a time)
  vmovd xmm0, eax
  vpbroadcastd ymm0, xmm0
  xor r9d, r9d
  %assign i 7
  %rep 8
    vpxor ymm1, ymm0, [C(tlb_hi) + 32*i]
    vpand ymm1, ymm1, [C(tlb_mask) + 32*i]
    vpcmpeqd ymm1, ymm1, [tlb_zero]
    vmovmskps ecx, ymm1
    shl r9, 8
    or r9, rcx
    %assign i i - 1
  %endrep
  V4_END
  mov ecx, -1
  test r9, r9
  jz .done
  tzcnt rcx, r9
  blsr r9, r9
  jz .done
  push rax                                        ; more than one matched (rare): do they
  push r8                                         ; differ?
  push r10
  push r11
  mov r10, r9
  mov r8d, [C(tlb_hi) + rcx*4]
  mov r11d, [C(tlb_lo) + rcx*4]
.other:
  tzcnt rax, r10
  cmp r8d, [C(tlb_hi) + rax*4]
  jne .differ
  cmp r11d, [C(tlb_lo) + rax*4]
  jne .differ
  blsr r10, r10
  jnz .other
  jmp .same                                       ; all the same entry: TS left as it is
.differ:
  or dword [STATUS], R3K_STATUS_TS
.same:
  pop r11
  pop r10
  pop r8
  pop rax
.done:
  ret

;
; r3k_pz_flag - the tag a store writes into a cache entry, with Status.PZ applied
;   in:  eax = the tag (pa & 0xFFFFF000) | 1, edx = the data word written into the entry
;   out: eax |= R3K_TAG_PBAD if PZ is set and some byte's parity bit should be 1.  The R3000's
;        cache parity is taken to be odd (a byte with an even number of 1 bits has parity bit 1),
;        so with PZ forcing every parity bit to 0, those bytes read back bad (r3k.inc section 4).
;   clobbers rdx
r3k_pz_flag:
  test dword [STATUS], R3K_STATUS_PZ
  jz .done
  push rcx
  mov ecx, edx
  shr ecx, 4
  xor edx, ecx
  mov ecx, edx
  shr ecx, 2
  xor edx, ecx
  mov ecx, edx
  shr ecx, 1
  xor edx, ecx                                    ; bit 8k = the parity of byte k
  pop rcx
  not edx
  test edx, 0x01010101                            ; a byte with even parity?
  jz .done
  or eax, R3K_TAG_PBAD
.done:
  ret

;
; r3k_dx_fault - would a data access to va fault?  The side-effect-free twin of DXLATE /
; dxlate_slow (keep the two in step), for the interrupt priority check in STAGE_ALU (r3k.inc
; section 5): an instruction with an exception of its own is not interrupted.
;   in:  eax = va (aligned), r11d = 0 load / 1 store
;   out: CF = 1 if the access would raise AdEL/AdES, TLBL/TLBS (UTLB or not) or Mod.
;   clobbers rax, rcx, r8, r9, zmm0, zmm1, k1-k4.  (A multiple TLB match sets Status.TS, as the
;   access itself would have.)
;
r3k_dx_fault:
  mov ecx, eax
  shr ecx, 29
  movzx r8d, byte [C(dseg_kind) + rcx]
  cmp r8d, 2
  jb .ok                                          ; kseg0 / kseg1 in kernel mode
  ja .fault                                       ; address error
  and eax, R3K_PAGE_MASK
  mov ecx, [C0(R3K_C0_ENTRYHI)]
  and ecx, R3K_ENTRYHI_ASID
  or eax, ecx                                     ; probe = VPN | ASID
  call r3k_tlb_find
  test ecx, ecx
  js .fault
  mov r8d, [C(tlb_lo) + rcx*4]
  test r8d, R3K_ENTRYLO_V
  jz .fault
  test r11d, r11d
  jz .ok
  test r8d, R3K_ENTRYLO_D
  jz .fault
.ok:
  clc
  ret
.fault:
  stc
  ret

; r3k_wb_cop0_now - an exception is being taken at ALU: if L_wb still holds the MTC0 of the
; instruction just ahead (it would commit at WB in the next cycle), commit it now, so the
; exception's KU/IE push and its Cause/EPC writes come after it, as they must (r3k.inc section
; 6).  Recomputes int_req when it writes Status or Cause.
;   clobbers rax, rcx, rdx
r3k_wb_cop0_now:
  cmp byte [C(wb_kind)], R3K_WB_COP0
  jne .done
  mov byte [C(wb_kind)], R3K_WB_NONE
  movzx ecx, byte [C(wb_reg)]
  mov edx, [C(wb_data)]
  jmp r3k_cop0_write                              ; (tail call)
.done:
  ret

;
; r3k_wbuf_wait - rdx = cycles until the write buffer is empty (0 if it already is)
;   preserves everything else
;
r3k_wbuf_wait:
  mov rdx, [C(wbuf_last)]
  sub rdx, r15
  jae .done
  xor edx, edx
.done:
  ret

;
; r3k_bus_read_words - read edx words starting at the aligned pa ecx
;   out: rsi = host pointer to the words, eax = extra latency (>= 0) or < 0 on a bus error
;   clobbers rax, rcx, rdx, r8-r11, rsi
;
r3k_bus_read_words:
  mov eax, ecx
  lea r8d, [rdx*4]
  add rax, r8
  mov r9d, [C(ram_size)]
  cmp rax, r9
  ja .bus
  mov rsi, [C(ram)]
  add rsi, rcx
  xor eax, eax
  ret
.bus:
  CALLBACK_ENTER
  mov r8d, edx
  mov edx, ecx
  lea r9, [C(fetch_buf)]
  mov rcx, [C(bus_ctx)]
  call [C(bus_read)]
  CALLBACK_LEAVE
  lea rsi, [C(fetch_buf)]
  ret

;
; r3k_bus_write_word - mem_data/mem_be to the aligned pa ecx, completing at cycle rdx: into a
; granted line, else through bus_write (.call: straight to the bus)
;   clobbers rax, rcx, rdx, r8-r11
;
r3k_bus_write_word:
  WG_STORE .call
  ret
.call:
  CALLBACK_ENTER
  mov [rsp + 32], rdx                             ; 5th argument: cycle
  mov edx, ecx
  mov r8d, [C(mem_data)]
  movzx r9d, byte [C(mem_be)]
  mov rcx, [C(bus_ctx)]
  call [C(bus_write)]
  CALLBACK_LEAVE
  ret

;
; r3k_stream_stop - a stop event while a stream is active (r15 < strm_end): stall until the end
; of the block, which validates every word still pending.
;   preserves every register but the flags
;
r3k_stream_stop:
  push rax
  mov rax, [C(strm_end)]
  sub rax, r15
  STALL rax
  pop rax
  jmp r3k_stream_finalize                         ; (tail call)

;
; r3k_stream_finalize - turn the pending tags of the last streamed block into valid ones (all
; its words have arrived, or will have by the time anyone looks)
;   preserves every register but the flags
;
r3k_stream_finalize:
  cmp dword [C(strm_pend)], 0
  je .done
  push rax
  push rcx
  push rdx
  push r8
  mov dword [C(strm_pend)], 0
  xor ecx, ecx
.word:
  mov eax, [C(strm_base)]
  lea eax, [rax + rcx*4]                          ; pa of word i
  mov edx, eax
  and edx, [C(icache_mask)]
  shl edx, 2
  add rdx, [C(icache)]
  and eax, R3K_PAGE_MASK
  lea r8d, [rax + 5]                              ; pending tag
  cmp [rdx], r8d
  jne .next
  or eax, 1
  mov [rdx], eax                                  ; valid
.next:
  inc ecx
  cmp ecx, [C(irefill)]
  jb .word
  pop r8
  pop rdx
  pop rcx
  pop rax
.done:
  ret

;
; r3k_icache_refill_stream - I-cache miss for the instruction in RD with streaming on
;   Reads the aligned irefill-word block, writes it to the I-cache (words after the missed one
;   with pending tags), starts the stream if the missed word isn't the last one.
;   out: rax = stall S = A[m] - now, or < 0 on a bus error (nothing modified)
;   clobbers rax, rcx, rdx, rsi, rdi, r8-r11 (rbx preserved)
;
r3k_icache_refill_stream:
  call r3k_stream_finalize                        ; the previous stream's block, if any
  push rbx
  sub rsp, 48                                     ; 8 + 8 + 48 = 64: aligned for the callee
  mov edx, [C(irefill)]
  lea eax, [rdx*4 - 1]
  not eax
  mov ecx, [C(rd_pa)]
  and ecx, eax
  mov [rsp + 0], rcx                              ; block base
  mov eax, [C(rd_pa)]
  shr eax, 2
  lea r8d, [rdx - 1]
  and eax, r8d
  mov [rsp + 8], rax                              ; m
  mov byte [C(bus_ifetch)], 1
  call r3k_bus_read_words                         ; rsi = data, eax = extra
  mov byte [C(bus_ifetch)], 0
  test eax, eax
  js .fail
  mov ebx, eax
  call r3k_wbuf_wait                              ; rdx = W
  mov eax, [C(rd_lat)]
  add rax, rbx
  add rax, rdx
  add rax, r15
  mov [rsp + 16], rax                             ; A[0]
  xor r10d, r10d                                  ; i
.fill:
  mov eax, [rsp + 0]
  lea eax, [rax + r10*4]                          ; pa of word i
  mov edx, eax
  and edx, [C(icache_mask)]
  shl edx, 2
  add rdx, [C(icache)]
  mov r11, rdx                                    ; entry (r10, r11 survive r3k_predecode)
  and eax, R3K_PAGE_MASK
  lea ecx, [rax + 5]
  or eax, 1
  cmp r10, [rsp + 8]
  cmova eax, ecx                                  ; words after the missed one: pending
  mov [r11], eax
  mov eax, [rsi + r10*4]
  mov [r11 + 4], eax
  call r3k_predecode
  mov [r11 + 8], rax
  inc r10d
  cmp r10d, [C(irefill)]
  jb .fill
  ; S = A[m] - now
  mov eax, [rsp + 8]
  imul eax, [C(rd_word)]
  add rax, [rsp + 16]
  sub rax, r15
  mov [rsp + 24], rax
  ; the stream, unless the missed word is the last one
  mov eax, [C(irefill)]
  dec eax
  cmp rax, [rsp + 8]
  je .no_stream
  imul eax, [C(rd_word)]
  add rax, [rsp + 16]
  mov [C(strm_end)], rax                          ; E = A[n - 1]
  mov rax, [rsp + 16]
  mov [C(strm_a0)], rax
  mov eax, [rsp + 0]
  mov [C(strm_base)], eax
  mov eax, [C(rd_pc)]
  add eax, 4
  mov [C(strm_next)], eax
  mov dword [C(strm_pend)], 1
  mov dword [C(if_page_va)], 1                    ; IF must check the next fetch
.no_stream:
  mov rax, [rsp + 24]
  add rsp, 48
  pop rbx
  ret
.fail:
  mov rax, -1
  add rsp, 48
  pop rbx
  ret

;
; r3k_cache_refill - refill the aligned block containing pa from the bus
;   in:  ecx = pa, edx = block size in words, r10 = cache base, r11d = cache mask,
;        ebx = 0 for the I-cache (16 byte entries, predecode) / 1 for the D-cache (8 bytes)
;   out: rax = stall length S = W + rd_lat + (n - 1) * rd_word + extra, or < 0 on a bus error
;        (the cache is not modified on a bus error)
;   clobbers rax, rcx, rdx, rsi, rdi, r8-r11 (rbx preserved)
;
;   Locals live on the stack: the loop-carried registers (r13-r15) must stay intact for the
;   bus callback inside r3k_bus_read_words.
;
r3k_cache_refill:
  sub rsp, 40                                     ; 8 (return) + 40 = 48: aligned for the callee
  mov [rsp + 0], r10                              ; cache base
  mov [rsp + 8], r11                              ; cache mask
  mov [rsp + 16], rdx                             ; n
  lea eax, [rdx*4 - 1]
  not eax
  and ecx, eax                                    ; block base
  mov [rsp + 24], rcx
  call r3k_bus_read_words                         ; rsi = data, eax = extra
  test eax, eax
  js .fail
  mov edi, eax                                    ; extra
  xor r10d, r10d                                  ; i  (r10, r11 survive r3k_predecode)
.fill:
  mov eax, [rsp + 24]
  lea eax, [rax + r10*4]                          ; pa of word i
  mov edx, eax
  and edx, [rsp + 8]                              ; byte offset in the data array
  and eax, R3K_PAGE_MASK
  or eax, 1                                       ; tag
  test ebx, ebx
  jnz .dcache
  shl edx, 2
  add rdx, [rsp + 0]                              ; I-cache entry
  mov r11, rdx
  mov [r11], eax
  mov eax, [rsi + r10*4]
  mov [r11 + 4], eax
  call r3k_predecode
  mov [r11 + 8], rax
  jmp .next
.dcache:
  add edx, edx
  add rdx, [rsp + 0]                              ; D-cache entry
  mov [rdx], eax
  mov eax, [rsi + r10*4]
  mov [rdx + 4], eax
.next:
  inc r10d
  cmp r10d, [rsp + 16]
  jb .fill
  mov eax, [rsp + 16]
  dec eax
  imul eax, [C(rd_word)]                          ; (n - 1) * rd_word
  add eax, [C(rd_lat)]
  add rax, rdi                                    ; + extra
  call r3k_wbuf_wait
  add rax, rdx                                    ; + W
  add rsp, 40
  ret
.fail:
  mov rax, -1
  add rsp, 40
  ret


; ════════════════════════════════════════════════════════════════════════════════════════════════
;  API
; ════════════════════════════════════════════════════════════════════════════════════════════════

;
; void r3k_stop(r3k_t *cpu)
;
r3k_stop:
  mov qword [rcx + r3k_t.end], 0
  ret

;
; void r3k_poke_cop0(r3k_t *cpu, u32 reg, u32 value)
;   Debugger/loader access: store value into COP0 register reg *without* write masks, then
;   recompute everything derived from Status/Cause.  Not an R3000 operation.
;
r3k_poke_cop0:
  push rbp
  lea rbp, [rcx + R3K_MID]
  and edx, 15
  mov [C(cop0) + rdx*4], r8d
  call r3k_mode_changed
  pop rbp
  ret

;
; void r3k_set_pins(r3k_t *cpu, u32 int_pins, u32 cpcond)
;
r3k_set_pins:
  push rbp
  lea rbp, [rcx + R3K_MID]
  and edx, 63
  shl edx, 10
  mov [C(int_pins)], edx
  and r8d, 15
  mov [C(cpcond)], r8d
  mov eax, [CAUSE]
  and eax, ~R3K_CAUSE_IP_PINS
  or eax, edx
  or eax, [C(fp_irq)]                             ; the R3010's FpInt is a pin too
  mov [CAUSE], eax
  mov eax, [STATUS]
  mov ecx, [CAUSE]
  and ecx, eax
  and ecx, R3K_CAUSE_IP
  setnz cl
  and cl, al
  and cl, 1
  mov [C(int_req)], cl
  pop rbp
  ret

;
; void r3k_reset(r3k_t *cpu)
;
r3k_reset:
  push rbp
  push rdi
  lea rbp, [rcx + R3K_MID]
  xor eax, eax
  mov [C(now)], rax
  mov [C(fp_mxcsr)], eax                          ; (not inside r3k_run)
  mov [C(random_epoch)], rax
  mov [C(md_ready)], rax
  mov [C(hi)], eax
  mov [C(lo)], eax
  lea rdi, [C(regs)]                              ; registers: zero (undefined on hardware)
  mov ecx, 40
  rep stosd
  lea rdi, [C(cop0)]
  mov ecx, 16
  rep stosd
  lea rdi, [C(wbuf_done)]
  mov ecx, 6
  rep stosq                                       ; wbuf_done[4], wbuf_last, wbuf_head
  lea rdi, [C(stat_instret)]
  mov ecx, 7
  rep stosq
  mov [C(utlb_mru)], eax
  mov [C(fp_irq)], eax
  lea rdi, [C(fgr)]                               ; R3010: fgr, fgr_ready, fp_unit, fp_done,
  mov ecx, (r3k_t.fcr0 - r3k_t.fgr) / 8           ; fp_cready, fp_cold, fcr31 = 0
  rep stosq
  mov [C(strm_end)], rax                          ; no stream
  mov [C(strm_pend)], eax
  UTLB_FLUSH
  ; fake I-cache entries
  mov dword [C(fake_bubble) + 0], R3K_TAG_FAKE
  mov dword [C(fake_bubble) + 4], 0
  mov qword [C(fake_bubble) + 8], R3K_PRE_BUBBLE
  mov dword [C(fake_fexc) + 0], R3K_TAG_FAKE
  ; empty pipeline
  lea rax, [C(fake_bubble)]
  mov [C(rd_entry)], rax
  mov dword [C(rd_tag)], R3K_TAG_FAKE
  mov dword [C(rd_bd)], 0
  mov qword [C(alu_pre)], R3K_PRE_BUBBLE
  mov dword [C(alu_bd)], 0
  mov dword [C(mem_op)], MEMCTL_NONE
  mov dword [C(wb_kind)], 0
  mov dword [C(fetch_pc)], R3K_VEC_RESET
  mov byte [C(if_blocked)], 0
  ; COP0
  mov dword [STATUS], R3K_RESET_STATUS
  mov eax, [C(int_pins)]
  mov [CAUSE], eax
  mov eax, [C(prid)]
  mov [C0(R3K_C0_PRID)], eax
  call r3k_mode_changed
  lea rcx, [rbp - R3K_MID]
  call r3k_wrevoke_all
  mov dword [C(wg_changed)], 0
  lea rdx, [r3k_fused.f_table]                    ; the fused loop's dispatch table
  xor ecx, ecx
.disp:
  mov rax, [rdx + rcx*8]
  mov [C(f_disp) + rcx*8], rax
  inc ecx
  cmp ecx, R3K_OP_COUNT
  jb .disp
  pop rdi
  pop rbp
  ret

;
; void r3k_wgrant(r3k_t *cpu, u32 pa, u32 *line) - the line holding pa is at host address
; line (r3k.inc section 12).  Changes only rax and the flags.
;
r3k_wgrant:
  mov eax, edx
  and eax, R3K_WG_INDEX
  mov [rcx + r3k_t.wg + rax + 8], r8
  add rax, rcx
  mov [rax + r3k_t.wg], edx
  or dword [rax + r3k_t.wg], 15
  ret

;
; void r3k_wrevoke(r3k_t *cpu, u32 pa) - no grant for the line holding pa.  Changes only rax
; and the flags.
;
r3k_wrevoke:
  mov eax, edx
  and eax, R3K_WG_INDEX
  add rax, rcx
  push rdx
  or edx, 15
  cmp [rax + r3k_t.wg], edx
  pop rdx
  jne .other
  mov dword [rax + r3k_t.wg], 0
.other:                                           ; (another line's grant, or none: kept)
  ret

;
; void r3k_wrevoke_all(r3k_t *cpu) - no grants.  Changes only rax and the flags.
;
r3k_wrevoke_all:
  xor eax, eax
.entry:
  mov dword [rcx + r3k_t.wg + rax], 0
  add eax, R3K_WG_BYTES
  cmp eax, R3K_WG_N * R3K_WG_BYTES
  jb .entry
  ret

;
; void r3k_flush_caches(r3k_t *cpu) - invalidate every cache entry (zero the arrays)
;
r3k_flush_caches:
  push rdi
  mov rdx, rcx
  xor eax, eax
  mov rdi, [rdx + r3k_t.icache]
  mov ecx, [rdx + r3k_t.icache_mask]
  add ecx, 4
  shl ecx, 2                                      ; bytes of I-cache entries
  shr ecx, 3
  rep stosq
  mov rdi, [rdx + r3k_t.dcache]
  mov ecx, [rdx + r3k_t.dcache_mask]
  add ecx, 4
  add ecx, ecx
  shr ecx, 3
  rep stosq
  mov dword [rdx + r3k_t.if_page_va], 1
  pop rdi
  ret

;
; void r3k_clear_tlb(r3k_t *cpu) - fill the TLB with 64 distinct entries that can never match
; a mapped address (global entries for kseg0 pages), as an operating system would, and empty
; the micro-TLB and the data translation cache.
;
r3k_clear_tlb:
  xor eax, eax
.loop:
  mov edx, eax
  shl edx, 12
  or edx, R3K_KSEG0
  mov [rcx + r3k_t.tlb_hi + rax*4], edx
  mov dword [rcx + r3k_t.tlb_mask + rax*4], R3K_PAGE_MASK
  mov dword [rcx + r3k_t.tlb_lo + rax*4], R3K_ENTRYLO_G
  inc eax
  cmp eax, 64
  jb .loop
  push rbp
  lea rbp, [rcx + R3K_MID]
  UTLB_FLUSH
  pop rbp
  mov dword [rcx + r3k_t.if_page_va], 1
  ret
