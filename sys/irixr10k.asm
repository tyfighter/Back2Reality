;
; irixr10k.asm - IRIX 6.5's R10000 TLB refills, done natively (r4k_t.refill_fn on the IP25)
;
; ════════════════════════════════════════════════════════════════════════════════════════════════
;  What sys/irixr4k.asm does for the R4000's kernels, and why, for the IP25's: a user TLB miss whose
;  refill vector holds IRIX's own handler is done here, with the registers, the TLB entry and the cycles
;  that the handler would have left.  Everything here was read in the 6.5.22 IP25 kernel (unix.IP25,
;  utlbmiss at 0xa80000000001e800; docs/ip25.md).  -x turns it off.
;
;  Both refill vectors hold the same 14 words, the MP prolog and utlbmiss:
;
;      b      1f                ; (patched: ld k1, -0x3b38(zero), the PDA's p_utlbmisshndlr)
;      dmfc0  k0, XContext      ; PTEBase | R << 35 | BadVPN2 << 4
;      jr     k1                ; (run only when patched)
;  1:  dsra   k0, k0, 6
;      dsll   k0, k0, 4         ; utlbmiss: the pair of 8-byte PTEs ...
;      li     k1, 3
;      dsll32 k1, k1, 30
;      or     k0, k0, k1        ; ... in xkseg (| 0xc000000000000000)
;      ld     k1, 0(k0)
;      ld     k0, 8(k0)
;      mtc0   k1, EntryLo0      ; a PTE is an EntryLo as it stands, all 64 bits: the bits above the
;      mtc0   k0, EntryLo1      ; frame are software's, and FrameMask keeps them out of the TLB
;      tlbwr
;      eret
;
;  13 instructions, the TLBWR the 12th.  There is no TLBP as on the R4000: a pair that is in the TLB takes
;  the general vector.  When a process needs another handler, IRIX patches the first word to the LD
;  (6.5.5's utlbmiss_resume), and from then on each refill jumps to the handler that its CPU's
;  PDA names, one instruction more.  Four of them are known here:
;
;    utlbmiss                  as above
;    utlbmiss2                 processes that share an address space and have private mappings over it: a
;                              PTE of 0x100 (SHRD_SENTINEL) sends the handler to the shared table; else
;                              five instructions more, k1 = XContext and k0 = the odd PTE ^ 0x100
;    lpg_utlbmiss              a process that has large pages: bits 60:57 of the even PTE are its page's
;                              size, 0 for an ordinary one, which goes on in utlbmiss (five more)
;    lpg_overlay_utlbmiss      both
;
;  A sentinel, a large page, the counting handlers and any other words are left to the vector.
;
;  Entry, exit and the light way are irixr4k.asm's: rbp = r4k_t *, r15 = the cycle the vector's first
;  instruction runs at, edx = the vector's offset; out eax = 0 done (r13 = EPC, edx = the TLB entry
;  written) or 1 nothing done.  Keeps rbx, rbp, r12, r14.  Clobbers rax, rcx, rdx, rsi, rdi, r8-r11.
; ════════════════════════════════════════════════════════════════════════════════════════════════
;

%include "r4k.inc"
%include "short.inc"                              ; (sys/: shorter instructions)

default rel
bits 64

global irix65_r10k_refill, irix65_r10k_refill_lite
global irix65_r10k_refill.kload                   ; (ip19.asm's loop_host: any load, of any CPU's)
extern g_refill_why, g_refill_other              ; (irixr4k.asm: the host reports them)
extern k_xlate, k_tlb_wr_missed, k_status_changed

%define C(x) rbp + r4k_t. %+ x
%define C0(n) rbp + r4k_t.cp0 + 8*(n)

PDA_HANDLER   equ 0xffffffffffffc4c8              ; the PDA's p_utlbmisshndlr (the patched LD's)
; [rsp + 24], what the handler tests: bit 0 the sentinels (utlbmiss2's), bit 1 large pages (lpg_'s)
F_SHARED      equ 1
F_LPG         equ 2
OVL_BACK      equ 0xbc                            ; lpg_overlay_utlbmiss: utlbmiss2's load is before it
LPG_BACK      equ 0x18                            ; lpg_utlbmiss: utlbmiss's

section .rdata
align 32
r10_prolog:                                       ; the prolog, as copied
  dd 0x10000002, 0x403aa000, 0x03600008, 0x001ad1bb
r10_prolog_p:                                     ; ... and patched
  dd 0xdc1bc4c8, 0x403aa000, 0x03600008, 0x001ad1bb
r10_utlbmiss:                                     ; 10 words
  dd 0x001ad138, 0x241b0003, 0x001bdfbc, 0x035bd025
r10_load:                                         ; (from here: utlbmiss_not_large_page, 6)
  dd 0xdf5b0000, 0xdf5a0008, 0x409b1000, 0x409a1800, 0x42000006, 0x42000018
r10_lpg:                                          ; ... which lpg_utlbmiss follows in the kernel: 9
  dd 0x001ad138, 0x241b0003, 0x001bdfbc, 0x035bd025, 0xdf5b0000, 0x001bde7e, 0x337b000f, 0x1360fff2
  dd 0x00000000
r10_utlbmiss2:                                    ; 15 words
  dd 0x001ad138, 0x241b0003, 0x001bdfbc, 0x035bd025
r10_load2:                                        ; (from here: utlbmiss2_not_large_page, 11)
  dd 0xdf5b0000, 0xdf5a0008, 0x409b1000, 0x409a1800, 0x3b7b0100, 0x13600005, 0x3b5a0100, 0x1340001c
  dd 0x403ba000, 0x42000006, 0x42000018
r10_lpg_overlay:                                  ; 9 words
  dd 0x001ad138, 0x241b0003, 0x001bdfbc, 0x035bd025, 0xdf5b0000, 0x001bde7e, 0x337b000f, 0x1360ffc9
  dd 0x00000000

section .text

irix65_r10k_refill_lite:
  push rbx
  push r12
  sub rsp, 40
  mov dword [rsp + 8], 1                          ; (the light way)
  jmp irix65_r10k_refill.go
irix65_r10k_refill:
  push rbx
  push r12
  sub rsp, 40
  mov dword [rsp + 8], 0
.go:
  ; [rsp] the entry written; [rsp + 8] the light way; [rsp + 24] F_SHARED, F_LPG; r12d = the
  ; instructions, ERET included (the TLBWR is always the last but one)
  cmp qword [C(ram_fast)], 0                      ; (cache mode: the PROM's time)
  je .nopa
  mov rsi, [C(ram)]                               ; the vector (pa = its offset): which prolog?
  add rsi, rdx
  vmovdqu xmm0, [rsi]
  vpcmpeqd xmm1, xmm0, [r10_prolog]
  vpmovmskb eax, xmm1
  mov r12d, 3                                     ; (b, its delay slot, DSRA)
  cmp eax, 0xffff
  je .plain
  vpcmpeqd xmm1, xmm0, [r10_prolog_p]
  vpmovmskb eax, xmm1
  cmp eax, 0xffff
  jne .nowords
  ; patched: LD k1 from the PDA, JR k1 - a known handler's words there?  The kernel's text is in xkphys,
  ; cached (cache algorithm 3 to 6), at a 40-bit pa
  mov r12d, 4                                     ; (LD, DMFC0, JR, DSRA)
  mov r8, PDA_HANDLER
  mov edi, [rsp + 8]
  call .kload
  jc .refused
  mov r8, [rax]                                   ; (the high word first: big-endian)
  rorx r8, r8, 32                                 ; r8 = k1, the handler's va
  mov rax, r8
  shr rax, 59
  sub eax, 0x10 + 3                               ; (va[63:62] = 2; va[61:59] the algorithm)
  cmp eax, 3
  ja .other
  mov rcx, r8
  shl rcx, 5                                      ; va[58:0]: the pa
  shr rcx, 5
  lea rax, [rcx - OVL_BACK]
  mov rdx, [C(ram_fast)]
  sub rdx, OVL_BACK + 15*4
  cmp rax, rdx                                    ; (from OVL_BACK before it to 15 words of it)
  ja .other
  mov rsi, [C(ram)]
  add rsi, rcx
  call .form
  je .known
  jmp .other
.plain:
  add rsi, 16                                     ; (utlbmiss's words follow the prolog)
  call .utlbmiss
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
  mov rcx, [rax]                                  ; the even PTE
  rorx rcx, rcx, 32
  mov rdx, [rax + 8]                              ; the odd one
  rorx rdx, rdx, 32
  mov eax, [rsp + 24]
  test eax, eax
  jnz .tests
  mov [C(regs) + 27*8], rcx                       ; k1 (r27), k0 (r26)
  mov [C(regs) + 26*8], rdx
.go_on:
  ; nothing can stop it now: EntryLo0 and EntryLo1 (their write mask, as r4kmmu.asm's w_entrylo), the
  ; TLBWR, the ERET
  mov r8, R10K_ENTRYLO_WMASK
  and rcx, r8
  and rdx, r8
  mov [C0(R4K_C0_ENTRYLO0)], rcx
  mov [C0(R4K_C0_ENTRYLO1)], rdx
  lea rbx, [r15 + r12]                            ; the cycle after the ERET's
  lea r15, [rbx - 1]                              ; TLBWR: Random at its cycle (k_random reads
  call k_tlb_wr_missed                            ; r15 - 1, as from a handler)
  mov [rsp], eax
  mov r15, rbx
  mov dword [C(llbit)], 0                         ; ERET: as irixr4k.asm's
  cmp dword [rsp + 8], 0
  jne .eret_lite
  and dword [C0(R4K_C0_STATUS)], ~R4K_SR_EXL
  call k_status_changed
.eret_lite:
  mov r13, [C0(R4K_C0_EPC)]
  mov edx, [rsp]
  xor eax, eax
  jmp .out
.tests:                                           ; eax = F_SHARED, F_LPG
  test al, F_LPG
  jz .shared
  mov r8, rcx                                     ; a large page: the vector
  shr r8, 57
  test r8b, 15
  jnz .other_path
.shared:
  test al, F_SHARED
  jz .k_plain
  cmp rcx, 0x100                                  ; a sentinel: the shared table's PTE, the vector
  je .other_path
  cmp rdx, 0x100
  je .other_path
  mov r8, [C0(R4K_C0_XCONTEXT)]
  mov [C(regs) + 27*8], r8                        ; k1, k0
  mov r8, rdx
  xor r8, 0x100
  mov [C(regs) + 26*8], r8
  jmp .go_on
.k_plain:
  mov [C(regs) + 27*8], rcx
  mov [C(regs) + 26*8], rdx
  jmp .go_on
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
  cmp dword [rsp + 8], 0                          ; (the light way: counted by the full one next)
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
; .form: the words at rsi are one of the four handlers'?  ZF; then [rsp + 24] (the caller's) is what it
; tests, and r12d the more by its instructions.  Clobbers rax, ymm0, ymm1.
%macro WORDS 3                                    ; %2 (8 to 16) words at rsi + %3 are those at %1
  vmovdqu ymm1, [rsi + %3]
  vpcmpeqd ymm1, ymm1, [%1]
  vpand ymm0, ymm0, ymm1
  vmovdqu ymm1, [rsi + %3 + 4*(%2) - 32]
  vpcmpeqd ymm1, ymm1, [%1 + 4*(%2) - 32]
  vpand ymm0, ymm0, ymm1
%endmacro
%macro FORM_END 0
  vpmovmskb eax, ymm0
  vzeroupper
  cmp eax, -1
  ret
%endmacro
.form:
  cmp dword [rsi + 5*4], 0x001bde7e
  je .lpg
  cmp dword [rsi + 8*4], 0x42000006
  jne .two
.utlbmiss:
  mov dword [rsp + 32], 0
  add r12d, 10
  vpcmpeqd ymm0, ymm0, ymm0
  WORDS r10_utlbmiss, 10, 0
  FORM_END
.two:
  mov dword [rsp + 32], F_SHARED
  add r12d, 15
  vpcmpeqd ymm0, ymm0, ymm0
  WORDS r10_utlbmiss2, 15, 0
  FORM_END
.lpg:
  vpcmpeqd ymm0, ymm0, ymm0
  cmp dword [rsi + 7*4], 0x1360fff2
  jne .overlay
  mov dword [rsp + 32], F_LPG
  add r12d, 9 + 6
  WORDS r10_load, 15, -LPG_BACK                   ; (utlbmiss's six and its nine)
  FORM_END
.overlay:
  mov dword [rsp + 32], F_LPG | F_SHARED
  add r12d, 9 + 11
  WORDS r10_lpg_overlay, 9, 0
  WORDS r10_load2, 11, -OVL_BACK
  FORM_END
