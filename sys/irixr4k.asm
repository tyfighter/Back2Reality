;
; irixr4k.asm - IRIX's R4000 TLB refills, done natively (r4k_t.refill_fn): 6.2's on the IP17,
; 6.5's on the IP19
;
; ════════════════════════════════════════════════════════════════════════════════════════════════
;  Why.  Every user TLB miss runs the refill exception, IRIX's 13-instruction handler and its
;  ERET: an exception entry, a fetch of the vector page, a TLBWR (until 2026-11-15 one that
;  emptied the whole data translation cache) and an ERET, each through the interpreter.  Floating
;  point SPEC programs with large arrays take a great many.  The R3000 build does the same for
;  IRIX 5.3's handler (sys/irixfix.asm, r3k fx_refill); Ty accepted IRIX-specific emulation for
;  speed (2026-11-11).  -x turns it off.
;
;  IRIX 6.2's handler.  Its uniprocessor utlbmiss, which _hook_exceptions copies to the refill
;  vector 0x80000000 and again to the XTLB refill vector 0x80000080 (IRIX 6.2's n32 and 64-bit
;  programs run with UX set, so their misses go there: on the SPEC load nearly all of them).  Two
;  forms are known (A: read from the master disk's running kernel, /dev/kmem, 2026-11-15, with the
;  kernel rollup patch; B: the 6.2 CD's kernel, unix 0x80010fd0, build/ip17/ida62/unix62.dis):
;
;      A (15)                       B (13)
;      dmfc0 k0, Context            mfc0  k0, Context      ; PTEBase (kept doubled) | BadVPN2 << 4
;      nop                          nop
;      sra   k0, k0, 1              sra   k0, k0, 1        ; the pair of 4-byte PTEs for the VPN2
;      lw    k1, 0(k0)              lw    k1, 0(k0)        ; the even page's PTE
;      lw    k0, 4(k0)              lw    k0, 4(k0)        ; the odd page's
;      srl   k1, k1, 6              srl   k1, k1, 6        ; a PTE is EntryLo << 6 (6 software
;      mtc0  k1, EntryLo0           mtc0  k1, EntryLo0     ;   bits below)
;      srl   k0, k0, 6              srl   k0, k0, 6
;      mtc0  k0, EntryLo1           mtc0  k0, EntryLo1
;      nop                          b     1f
;      tlbwr                        tlbwr                  ; (B: the branch's delay slot)
;      nop                      1:  nop
;      nop                          eret
;      nop
;      eret
;
;  SRA takes the low 32 bits either way, so DMFC0 and MFC0 give the same k0.  irix_refill checks
;  that the vector holds one of these (its pa; each time: IRIX can install others - the shared-
;  segment and counting variants, utlbmiss2 / 1 / 3 - and those go to the vector as before), then
;  does what it would: k0, k1, EntryLo0/1, the TLBWR (the 11th instruction in both: Random at its
;  cycle), the ERET (EXL clear, the LL bit clear, on at EPC).  r15 moves on by the form's count,
;  so the guest's time is what it would have been.  A PTE load that would itself miss or fault (the
;  page table is in kseg2: a nested miss, which IRIX handles at the general vector) changes
;  nothing: the vector runs.  (The first version knew only form B and did nothing on this disk:
;  g_refill_why counts why a refill was left to the vector.)
;
;  Entered from r4k.asm k_exc_nd or kj_dmiss with the exception state set (EPC, Cause, BadVAddr,
;  EntryHi, Context, EXL = 1, kernel mode); rbp = r4k_t *, r15 = now (the cycle the vector's first
;  instruction runs at), edx = the vector's offset (0 or 0x080: its pa).  Out: eax = 0 done
;  (r13 = EPC, edx = the TLB entry written: kj_dmiss fills the translation cache from it); eax =
;  1 nothing done.  Keeps rbx, rbp, r12, r14.  Clobbers rax, rcx, rdx, rsi, rdi, r8-r11.
;  The page-table load's translation comes from the data translation cache when it holds the
;  page (kernel mode's key: k_exc_set made the mode), else k_xlate (2026-11-15: each refill
;  searched the TLB for it).
;
;  irix_refill_lite (r4k_t.refill_lite, 2026-11-16): the same for a block's miss (kj_dmiss) with
;  the exception's registers set but not EXL - the mode never changes, as after the handler's
;  ERET it wouldn't have.  The page-table load uses kernel mode's key itself (EntryHi's ASID << 4
;  | Status.KX << 3); a load whose page the cache doesn't hold is left to irix_refill (eax = 1,
;  nothing changed), and the ERET is the LL bit alone.
;
;  IRIX 6.5's handler (2026-12-17).  The Onyx's 64-bit kernel (6.5.22, IP19): 16 KiB pages,
;  8-byte PTEs, the page table in xkseg.  It copies its MP prolog and utlbmiss to both refill
;  vectors; read from a running Onyx's RAM, with one CPU and with two, both held these 23 words:
;
;      b      1f                ; (patched: ld k1, -0x3b38(zero), the PDA's p_utlbmisshndlr)
;      dmfc0  k0, XContext      ; PTEBase | R << 31 | BadVPN2 << 4
;      jr     k1                ; (run only when patched)
;  1:  dsra   k0, k0, 6
;      dsll   k0, k0, 4         ; utlbmiss, 19 instructions: the VPN2's two 8-byte PTEs ...
;      li     k1, 3
;      dsll32 k1, k1, 30
;      or     k0, k0, k1        ; ... in xkseg (| 0xc000000000000000)
;      ld     k1, 0(k0)         ; the even page's PTE
;      ld     k0, 8(k0)         ; the odd page's
;      tlbp                     ; (not found: Index.P)
;      srl    k1, k1, 3         ; a PTE's low word is EntryLo << 3
;      mtc0   k1, EntryLo0
;      srl    k0, k0, 3
;      mfc0   k1, Index
;      mtc0   k0, EntryLo1
;      bgez   k1, 2f            ; (found: no TLBWR)
;      nop
;      tlbwr
;      nop
;      nop
;      nop
;  2:  eret
;
;  22 instructions, the TLBWR the 18th; 18 when the probe finds the VPN2.  When a process needs
;  another handler (large pages, shared segments, TLB miss counting) IRIX patches the first word
;  to the LD and leaves it so (6.5.5's utlbmiss_resume): from then on every refill jumps
;  to the handler its CPU's PDA names, utlbmiss itself for the other processes - one instruction
;  more either way.  The handler for shared segments (UTLBMISS_DEFER: a share group whose private
;  and shared mappings meet in a segment, 6.5.5), utlbmiss2, is utlbmiss with two
;  tests: an EntryLo of 0x100 (SHRD_SENTINEL) takes the PTE from the shared segment's table
;  (utlbmiss_sharedseg1 / 2), else five instructions more than utlbmiss, and k0 = 0x20000000 (a LUI
;  in a delay slot):
;
;      ...                      ; (as utlbmiss up to its second SRL)
;      xori   k1, k1, 0x100
;      beqz   k1, sharedseg1    ; (j utlbmiss_sharedseg1)
;      mtc0   k0, EntryLo1
;      mfc0   k1, Index
;      xori   k0, k0, 0x100
;      beqz   k0, sharedseg2
;      lui    k0, 0x2000
;      bgez   k1, 2f            ; (then as utlbmiss)
;
;  In a two-CPU run (PROM, console, init 0) 61% of the refills went through it (2026-12-17).
;  On CPUs at 250 MHz IRIX uses utlbmiss_250mhz and utlbmiss2_250mhz instead: the same, with an
;  MTC0 of zero before each of the two MTC0s of an EntryLo, so two instructions more (known since
;  2026-12-18; until then an Onyx at 250 MHz had every refill at the vector).
;  irix65_refill does both forms of the prolog when the handler is utlbmiss (its 19 or 21 words,
;  checked at the vector or at the handler's pa each time) or utlbmiss2 (its 24 or 26 words) without
;  a sentinel; the rest (sentinels, the large-page and counting handlers) run as before.
;  The probe is the core's own TLBP, so Index is what the instruction makes it (not found: P, the
;  index bits kept).  The loads (the PTEs, the PDA's handler) translate as 6.2's page-table load
;  does; a TLB entry of 16 KiB pages takes k_dtlb_drop's overlap test, unlike 6.2's 4 KiB ones.
;  irix65_refill_lite is its light way, as irix_refill_lite is 6.2's.  RAM is read only below
;  ram_fast (0 in cache mode, where RAM's words may be older than the caches'): else the vector.
; ════════════════════════════════════════════════════════════════════════════════════════════════
;

%include "r4k.inc"
%include "short.inc"                              ; (sys/: shorter instructions)

default rel
bits 64

global irix_refill, irix_refill_lite, irix65_refill, irix65_refill_lite, g_refill_why
global g_refill_other
extern k_xlate, k_tlb_wr_missed, k_status_changed, k_tlb_op

%define C(x) rbp + r4k_t. %+ x
%define C0(n) rbp + r4k_t.cp0 + 8*(n)

REFILL_TLBWR equ 10                               ; (TLBWR's place in both forms)
R65_PDA_HANDLER equ 0xffffffffffffc4c8            ; the PDA's p_utlbmisshndlr (the patched LD's)
R65_TLBWR equ 14                                  ; utlbmiss: the TLBWR's place, after the prolog
R65_COUNT equ 19                                  ; (its instructions with the TLBWR; the prolog runs
R65_FOUND equ 15                                  ; 3 or 4 before; utlbmiss2: 5 more in each; at 250
R65_WORDS equ 26                                  ; MHz 2 more).  The longest one's words

section .rdata
align 4
irix_refill_a:                                    ; form A, 15 instructions
  dd 0x403a2000, 0x00000000, 0x001ad043, 0x8f5b0000, 0x8f5a0004, 0x001bd982, 0x409b1000
  dd 0x001ad182, 0x409a1800, 0x00000000, 0x42000006, 0x00000000, 0x00000000, 0x00000000
  dd 0x42000018
irix_refill_b:                                    ; form B, 13 instructions
  dd 0x401a2000, 0x00000000, 0x001ad043, 0x8f5b0000, 0x8f5a0004, 0x001bd982, 0x409b1000
  dd 0x001ad182, 0x409a1800, 0x10000001, 0x42000006, 0x00000000, 0x42000018
align 16
r65_prolog:                                       ; IRIX 6.5's prolog, as copied
  dd 0x10000002, 0x403aa000, 0x03600008, 0x001ad1bb
r65_prolog_p:                                     ; ... and patched
  dd 0xdc1bc4c8, 0x403aa000, 0x03600008, 0x001ad1bb
r65_body:                                         ; utlbmiss, 19 instructions
  dd 0x001ad138, 0x241b0003, 0x001bdfbc, 0x035bd025, 0xdf5b0000, 0xdf5a0008, 0x42000008
  dd 0x001bd8c2, 0x409b1000, 0x001ad0c2, 0x401b0000, 0x409a1800, 0x07610005, 0x00000000
  dd 0x42000006, 0x00000000, 0x00000000, 0x00000000, 0x42000018
r65_body2:                                        ; utlbmiss2, 24 (to its ERET)
  dd 0x001ad138, 0x241b0003, 0x001bdfbc, 0x035bd025, 0xdf5b0000, 0xdf5a0008, 0x42000008
  dd 0x001bd8c2, 0x409b1000, 0x001ad0c2, 0x3b7b0100, 0x1360000c, 0x409a1800, 0x401b0000
  dd 0x3b5a0100, 0x1340000a, 0x3c1a2000, 0x07610005, 0x00000000, 0x42000006, 0x00000000
  dd 0x00000000, 0x00000000, 0x42000018
r65_body_250:                                     ; utlbmiss_250mhz, 21 instructions
  dd 0x001ad138, 0x241b0003, 0x001bdfbc, 0x035bd025, 0xdf5b0000, 0xdf5a0008, 0x42000008
  dd 0x001bd8c2, 0x40801000, 0x409b1000, 0x001ad0c2, 0x401b0000, 0x40801800, 0x409a1800
  dd 0x07610005, 0x00000000, 0x42000006, 0x00000000, 0x00000000, 0x00000000, 0x42000018
r65_body2_250:                                    ; utlbmiss2_250mhz, 26 (to its ERET)
  dd 0x001ad138, 0x241b0003, 0x001bdfbc, 0x035bd025, 0xdf5b0000, 0xdf5a0008, 0x42000008
  dd 0x001bd8c2, 0x40801000, 0x409b1000, 0x001ad0c2, 0x3b7b0100, 0x40801800, 0x1360000c
  dd 0x409a1800, 0x401b0000, 0x3b5a0100, 0x1340000a, 0x3c1a2000, 0x07610005, 0x00000000
  dd 0x42000006, 0x00000000, 0x00000000, 0x00000000, 0x42000018

section .bss
alignb 8
g_refill_why:  resq 4                             ; why a refill was left to the vector: the words,
                                                  ; a load's translation, its pa, and (6.5) another
                                                  ; handler or utlbmiss2's sentinel (the host's
                                                  ; report prints them; all CPUs': with threads, a
                                                  ; count may be lost)
g_refill_other: resq 1                            ; (6.5) the va of the last handler not known
section .text

irix_refill_lite:
  push rbx
  push r12
  sub rsp, 24
  mov dword [rsp + 8], 1                          ; (the light way)
  jmp irix_refill.go
irix_refill:
  push rbx
  push r12
  sub rsp, 24
  mov dword [rsp + 8], 0
.go:
  mov rsi, [C(ram)]                               ; the vector (pa = its offset): which form?
  add rsi, rdx
  lea rdi, [irix_refill_a]
  mov r12d, 15
  call .match
  je .known
  lea rdi, [irix_refill_b]
  mov r12d, 13
  call .match
  jne .no
.known:                                           ; r12 = the form's instruction count
  ; k0 = Context >> 1 (MFC0: the low 32 bits sign-extended; SRA keeps the sign)
  movsxd r8, dword [C0(R4K_C0_CONTEXT)]
  sar r8, 1
  test r8b, 7                                     ; (always 8-aligned: Context's low 4 bits are 0)
  jnz .no
  mov rax, r8                                     ; kseg0 / kseg1: k_xlate (rare: IRIX's tables
  sar rax, 29                                     ; are in kseg2)
  add rax, 4
  cmp rax, 1
  jbe .xl
  mov rdx, r8                                     ; the cache: key, then pa = va ^ xor
  shr rdx, 12
  and edx, R4K_DTLB_N - 1
  shl edx, R4K_DTLB_SHIFT
  mov rcx, [C(dprobe)]
  cmp dword [rsp + 8], 0
  je .key
  movzx ecx, byte [C0(R4K_C0_ENTRYHI)]            ; the light way: kernel mode's key (the mode
  shl ecx, 4                                      ; is still the program's)
.key:
  mov rax, r8
  and rax, -4096
  or rcx, rax
  cmp rcx, [C(dtlb) + rdx]
  jne .xl
  mov rcx, [C(dtlb) + rdx + 8]
  and rcx, -2
  xor rcx, r8
  jmp .pa
.xl:
  cmp dword [rsp + 8], 0                          ; (the light way: irix_refill does it)
  jne .lite_no
  xor edx, edx                                    ; LW: a load, in kernel mode (EXL is set)
  call k_xlate
  test eax, eax
  jnz .nomap                                      ; a nested miss or worse: the vector does it
.pa:
  cmp rcx, [C(ram_size)]
  jae .nopa                                       ; (not RAM: the vector)
  mov rsi, [C(ram)]
  mov eax, [rsi + rcx]                            ; the even PTE (host-native words)
  mov edx, [rsi + rcx + 4]                        ; the odd
  shr eax, 6                                      ; SRL: k1, k0
  shr edx, 6
  mov ebx, edx                                    ; (k0's value, kept)
  mov [C(regs) + 27*8], rax                       ; k1 (r27): sign-extended 32 bits (bit 31 clear)
  mov [C(regs) + 26*8], rdx                       ; k0 (r26)
  mov ecx, R4K_ENTRYLO_WMASK                      ; MTC0 EntryLo0, EntryLo1 (their write mask,
  and eax, ecx                                    ; as r4kmmu.asm w_entrylo: zero-extended)
  mov [C0(R4K_C0_ENTRYLO0)], rax
  mov eax, ebx
  and eax, ecx
  mov [C0(R4K_C0_ENTRYLO1)], rax
  mov rbx, r15                                    ; the vector's first instruction's cycle
  lea r15, [rbx + REFILL_TLBWR + 1]               ; TLBWR: Random at its cycle (k_random reads
  call k_tlb_wr_missed                            ; r15 - 1, as from a handler; the VPN2 missed)
  mov [rsp], eax                                  ; (the entry written)
  add rbx, r12
  mov r15, rbx                                    ; ... and the rest, ERET included
  ; ERET: EXL clear (ERL is clear: a refill vectors only then), the LL bit, on at EPC
  mov dword [C(llbit)], 0
  cmp dword [rsp + 8], 0
  jne .eret_lite                                  ; (the light way: EXL never set)
  and dword [C0(R4K_C0_STATUS)], ~R4K_SR_EXL
  call k_status_changed
.eret_lite:
  mov r13, [C0(R4K_C0_EPC)]
  mov edx, [rsp]
  xor eax, eax
  jmp .out
.no:
  cmp dword [rsp + 8], 0                          ; (the light way: counted by irix_refill next)
  jne .lite_no
  inc qword [g_refill_why]
  mov eax, 1
  jmp .out
.nomap:
  inc qword [g_refill_why + 8]
  mov eax, 1
  jmp .out
.nopa:
  cmp dword [rsp + 8], 0
  jne .lite_no
  inc qword [g_refill_why + 16]
  mov eax, 1
  jmp .out
.lite_no:                                         ; (not counted: irix_refill decides next)
  mov eax, 1
.out:
  add rsp, 24
  pop r12
  pop rbx
  ret
; .match: the r12d words (8 to 16) at rsi equal those at rdi?  ZF.  Two 32-byte compares, the
; first eight words and the last eight (2026-11-16: a word at a time was a tenth of a refill).
; Clobbers rax, ymm0, ymm1.
.match:
  vmovdqu ymm0, [rsi]
  vpcmpeqd ymm0, ymm0, [rdi]
  vmovdqu ymm1, [rsi + r12*4 - 32]
  vpcmpeqd ymm1, ymm1, [rdi + r12*4 - 32]
  vpand ymm0, ymm0, ymm1
  vpmovmskb eax, ymm0
  vzeroupper
  cmp eax, -1
  ret

;
; irix65_refill - IRIX 6.5's (r4k_t.refill_fn on the IP19; irix_refill's entry and exit).
; irix65_refill_lite - its light way (r4k_t.refill_lite; as irix_refill_lite).
;
irix65_refill_lite:
  push rbx
  push r12
  sub rsp, 40
  mov dword [rsp + 8], 1                          ; (the light way)
  jmp irix65_refill.go
irix65_refill:
  push rbx
  push r12
  sub rsp, 40
  mov dword [rsp + 8], 0
.go:
  ; [rsp] the entry written; [rsp + 8] the light way; [rsp + 16], [rsp + 20] the PTEs' low words;
  ; [rsp + 24] 1 utlbmiss2, 0 utlbmiss; r12 = the instructions more than utlbmiss's own (the
  ; prolog's 3 or 4, and the form's: .form)
  cmp qword [C(ram_fast)], 0                      ; (cache mode: RAM's words aren't the guest's)
  je .nopa
  mov rsi, [C(ram)]                               ; the vector (pa = its offset): which prolog?
  add rsi, rdx
  vmovdqu xmm0, [rsi]
  vpcmpeqd xmm1, xmm0, [r65_prolog]
  vpmovmskb eax, xmm1
  mov r12d, 3                                     ; (b, its delay slot, DSRA)
  cmp eax, 0xffff
  je .plain
  vpcmpeqd xmm1, xmm0, [r65_prolog_p]
  vpmovmskb eax, xmm1
  cmp eax, 0xffff
  jne .nowords
  ; patched: LD k1 from the PDA, JR k1 - a known form's words there?  The kernel's text
  ; is in xkphys, cached (cache algorithm 3 to 6), at a 36-bit pa (va[58:36] = 0); else the vector
  mov r12d, 4                                     ; (LD, DMFC0, JR, DSRA)
  mov r8, R65_PDA_HANDLER
  mov edi, [rsp + 8]
  call .kload
  jc .refused
  mov r8d, [rax]                                  ; (the high word first: big-endian)
  shl r8, 32
  mov eax, [rax + 4]
  or r8, rax                                      ; r8 = k1, the handler's va
  mov rax, r8
  shr rax, 59
  sub eax, 0x10 + 3                               ; (va[63:62] = 2; va[61:59] the algorithm)
  cmp eax, 3
  ja .other
  mov rax, r8
  shr rax, 36
  and eax, (1 << 23) - 1
  jnz .other
  mov rcx, 0xfffffffff
  and rcx, r8
  lea rax, [rcx + R65_WORDS*4]
  cmp rax, [C(ram_fast)]
  ja .other
  mov rsi, [C(ram)]
  add rsi, rcx
  call .form
  je .known
  jmp .other
.plain:
  add rsi, 16                                     ; (the handler's words follow the prolog)
  call .form
  jne .nowords
.known:
  ; k0 = the PTEs' va: XContext >> 6 (DSRA) << 4 | 0xc000000000000000
  mov r8, [C0(R4K_C0_XCONTEXT)]
  sar r8, 6
  shl r8, 4
  mov rax, 0xc000000000000000
  or r8, rax
  mov edi, [rsp + 8]
  call .kload                                     ; (both PTEs: 16-aligned, in one page)
  jc .refused
  mov ecx, [rax + 4]                              ; their low words, which SRL takes
  mov [rsp + 16], ecx
  mov edx, [rax + 12]
  mov [rsp + 20], edx
  cmp dword [rsp + 24], 0
  je .go_on
  shr ecx, 3                                      ; utlbmiss2: a sentinel takes the shared
  cmp ecx, 0x100                                  ; segment's path (the vector)
  je .other_path
  shr edx, 3
  cmp edx, 0x100
  je .other_path
.go_on:
  ; nothing can stop it now: TLBP (the core's: Index), k1 = Index, k0, EntryLo0 / 1 (their write
  ; mask, as r4kmmu.asm w_entrylo), the TLBWR unless the probe found the VPN2, the ERET
  mov ecx, R4K_OP_TLBP
  call k_tlb_op
  movsxd rax, dword [C0(R4K_C0_INDEX)]            ; MFC0: sign-extended
  mov [C(regs) + 27*8], rax                       ; k1 (r27)
  mov ecx, R4K_ENTRYLO_WMASK
  mov eax, [rsp + 16]
  shr eax, 3                                      ; SRL (bit 31 clear: no sign to extend)
  and eax, ecx
  mov [C0(R4K_C0_ENTRYLO0)], rax
  mov eax, [rsp + 20]
  shr eax, 3
  mov edx, 0x20000000                             ; k0 (r26): utlbmiss2's LUI, or the SRL
  cmp dword [rsp + 24], 0
  cmove edx, eax
  mov [C(regs) + 26*8], rdx
  and eax, ecx
  mov [C0(R4K_C0_ENTRYLO1)], rax
  mov rbx, r15                                    ; the vector's first instruction's cycle
  mov dword [rsp], -1                             ; (no entry written)
  cmp dword [C0(R4K_C0_INDEX)], 0
  jge .found                                      ; (BGEZ k1)
  lea r15, [rbx + r12 + R65_TLBWR + 1]            ; TLBWR: Random at its cycle (k_random reads
  call k_tlb_wr_missed                            ; r15 - 1, as from a handler)
  mov [rsp], eax
  lea r15, [rbx + r12 + R65_COUNT]                ; ... and the rest, ERET included
  jmp .eret
.found:
  lea r15, [rbx + r12 + R65_FOUND]
.eret:
  mov dword [C(llbit)], 0                         ; ERET: as irix_refill's
  cmp dword [rsp + 8], 0
  jne .eret_lite
  and dword [C0(R4K_C0_STATUS)], ~R4K_SR_EXL
  call k_status_changed
.eret_lite:
  mov r13, [C0(R4K_C0_EPC)]
  mov edx, [rsp]
  xor eax, eax
  jmp .out
.nopa:
  mov eax, 2
  jmp .count
.nowords:
  xor eax, eax
  jmp .count
.other:                                           ; (r8 = the handler's va)
  mov [g_refill_other], r8
.other_path:
  mov eax, 3
  jmp .count
.refused:                                         ; (eax = .kload's reason; 0: the light way's)
  test eax, eax
  jz .lite_no
.count:
  cmp dword [rsp + 8], 0                          ; (the light way: counted by irix65_refill next)
  jne .lite_no
  lea rcx, [g_refill_why]
  inc qword [rcx + rax*8]
.lite_no:
  mov eax, 1
.out:
  add rsp, 40
  pop r12
  pop rbx
  ret
; .kload: the host address of the doubleword at r8 (8-aligned), loaded in kernel mode as by the
; handler's LD: from the data translation cache when it holds the page (kernel mode's key: in the
; full way dprobe, as k_exc_set made the mode; edi = 1 the light way: built from EntryHi),
; else k_xlate (the full way only).  Out: CF clear and rax = the host address (the high word;
; RAM's words host-native), or CF set and eax = why not: 1 no translation (a nested miss: the
; vector takes it), 2 not RAM, 0 the light way can't.  Clobbers rax, rcx, rdx, r9-r11.
.kload:
  mov rdx, r8
  shr rdx, 12
  and edx, R4K_DTLB_N - 1
  shl edx, R4K_DTLB_SHIFT
  mov rcx, [C(dprobe)]
  test edi, edi
  jz .kkey
  movzx ecx, byte [C0(R4K_C0_ENTRYHI)]
  shl ecx, 4
.kkey:
  mov rax, r8
  and rax, -4096
  or rcx, rax
  cmp rcx, [C(dtlb) + rdx]
  jne .kxl
  mov rax, [C(dtlb) + rdx + 16]                   ; (a key: RAM) host - va
  add rax, r8
  clc
  ret
.kxl:
  test edi, edi
  jnz .klite
  xor edx, edx                                    ; a load, in kernel mode (EXL is set)
  call k_xlate
  test eax, eax
  jnz .knomap
  lea rax, [rcx + 8]
  cmp rax, [C(ram_fast)]
  ja .knopa
  mov rax, [C(ram)]
  add rax, rcx
  clc
  ret
.knomap:
  mov eax, 1
  stc
  ret
.knopa:
  mov eax, 2
  stc
  ret
.klite:
  xor eax, eax
  stc
  ret
; .form: the words at rsi are one of the four handlers'?  ZF; then [rsp + 24] (the caller's) is 1
; for a utlbmiss2, 0 for a utlbmiss, and r12d the more by its instructions more than utlbmiss's.
; Two words tell which it could be (the MTC0 of zero; the first XORI), and all of that one's are
; compared, 32 bytes at a time.  Clobbers rax, ymm0, ymm1.
%macro R65_FORM 4                                 ; words, how many, 1 utlbmiss2, instructions more
  mov dword [rsp + 32], %3
  add r12d, %4
  vmovdqu ymm0, [rsi]
  vpcmpeqd ymm0, ymm0, [%1]
  vmovdqu ymm1, [rsi + 32]
  vpcmpeqd ymm1, ymm1, [%1 + 32]
  vpand ymm0, ymm0, ymm1
%if %2 > 24
  vmovdqu ymm1, [rsi + 64]
  vpcmpeqd ymm1, ymm1, [%1 + 64]
  vpand ymm0, ymm0, ymm1
%endif
  vmovdqu ymm1, [rsi + 4*(%2) - 32]
  vpcmpeqd ymm1, ymm1, [%1 + 4*(%2) - 32]
  vpand ymm0, ymm0, ymm1
  vpmovmskb eax, ymm0
  vzeroupper
  cmp eax, -1
  ret
%endmacro
.form:
  cmp dword [rsi + 8*4], 0x40801000
  je .form250
  cmp dword [rsi + 10*4], 0x401b0000
  jne .form2
  R65_FORM r65_body, 19, 0, 0
.form2:
  R65_FORM r65_body2, 24, 1, 5
.form250:
  cmp dword [rsi + 11*4], 0x401b0000
  jne .form2_250
  R65_FORM r65_body_250, 21, 0, 2
.form2_250:
  R65_FORM r65_body2_250, 26, 1, 7
