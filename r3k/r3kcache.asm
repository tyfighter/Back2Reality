;
; r3kcache.asm - the R3000's caches as the program that isolates them sees them (r3kcore.inc
; section 7; the R4400's are in r4k/r4kcache.asm)
;
; ═══════════════════════════════════════════════════════════════════════════════════════════════
;  Memory is read and written in place: nothing is ever cached here, and nothing can be stale.  Only
;  Status.IsC reaches the caches: PROMs size and test them, and kernels flush lines, with partial stores
;  while it is set.  The arrays are the accurate core's own (r3k_t.dcache, icache; r3k.inc 4), in its
;  format, so that either core finds what the other left:
;
;      D   8 bytes an entry, at (pa & r3_dcmask) * 2: the tag, the word
;      I   16 bytes an entry, at (pa & r3_icmask) * 4: the tag, the word, its predecoded form
;      tag: the page's address | 1, or 0; R3K_TAG_PBAD (r3k.inc 10) added: a word with bad parity
;
;  Every access comes here then, a cached and an uncached one, after its alignment check and its
;  translation: ram_fast is 0 (r4kmmu.asm k_status_changed), so k_ld_dev and k_st_dev get it.
; ═══════════════════════════════════════════════════════════════════════════════════════════════
;

%include "r4k.inc"
%include "short.inc"                              ; (sys/: shorter instructions)

default rel
bits 64

global k_isc_ld, k_isc_st
extern r3k_predecode

%define C(f) rbp + r4k_t. %+ f
%define STATUS rbp + r4k_t.cp0 + 8*R4K_C0_STATUS

R3C_TAG_PBAD          equ 0x10                    ; R3K_TAG_PBAD

section .text

;
; k_isc_ld - an isolated load: the word of the address's entry, whatever its tag: the D-cache's, or
; the I-cache's while Status.SwC is set.  Status.CM = the tag isn't the address's; a word with bad
; parity sets Status.PE.
;   in: rcx = pa, word aligned    out: eax = the word    clobbers rcx, rdx, r8-r11
;
k_isc_ld:
  mov edx, [STATUS]
  mov eax, ecx
  test edx, R3C_SR_SWC
  jnz .i
  and eax, [C(r3_dcmask)]
  mov r9, [C(r3_dc)]
  lea r9, [r9 + rax*2]
  jmp .have
.i:
  and eax, [C(r3_icmask)]
  mov r9, [C(r3_ic)]
  lea r9, [r9 + rax*4]
.have:
  and ecx, -4096                                  ; the tag that would match
  or ecx, 1
  and edx, ~R3C_SR_CM
  mov r10d, [r9]
  test r10d, R3C_TAG_PBAD
  jz .parity
  or edx, R3C_SR_PE
  and r10d, ~R3C_TAG_PBAD
.parity:
  cmp ecx, r10d
  je .hit
  or edx, R3C_SR_CM
.hit:
  mov [STATUS], edx
  mov eax, [r9 + 4]
  ret

;
; k_isc_st - an isolated store.  An uncached one goes nowhere.  A cached one writes the address's
; entry alone: a word its tag and the word; a part of a word leaves it with no tag, which is how a
; line is flushed.
;   in: rcx = pa, word aligned; eax = the data, r9d = the byte enables (host lanes); cattr
;   clobbers rax, rcx, rdx, r8-r11
;
k_isc_st:
  cmp dword [C(cattr)], 0
  je .out
  mov edx, ecx
  and edx, -4096
  or edx, 1
  xor r8d, r8d
  cmp r9d, 15
  cmovne edx, r8d
  test dword [STATUS], R3C_SR_SWC
  jnz .i
  and ecx, [C(r3_dcmask)]
  mov r9, [C(r3_dc)]
  mov [r9 + rcx*2], edx
  mov [r9 + rcx*2 + 4], eax
.out:
  ret
.i:
  and ecx, [C(r3_icmask)]
  mov r9, [C(r3_ic)]
  lea r9, [r9 + rcx*4]
  mov [r9], edx
  mov [r9 + 4], eax
  push r9
  call r3k_predecode                               ; eax = the word -> rax; clobbers rcx, rdx, r8, r9
  pop r9
  mov [r9 + 8], rax
  ret
