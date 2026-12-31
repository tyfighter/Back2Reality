;
; r4kmmu.asm - the core's address translation, TLB, CP0 registers, CACHE operation, and the
; state derived from Status and Cause (r4k.inc sections 4, 6 and 7; r10k.inc's and r3kcore.inc's)
;
; ════════════════════════════════════════════════════════════════════════════════════════════════
;  Everything here is the slow path: the run loop (r4k.asm) translates kseg0/kseg1 and the pages in
;  its data translation cache itself, and comes here for the rest.  Internal calling conventions
;  (not Win64): rbp = r4k_t *, r15 = now; each routine lists what it takes, returns and clobbers.
;  An exception is returned as a request in eax (r4k.inc R4K_EXC_* | R4K_EXCF_*), for the caller to
;  take (r4k.asm k_exc).
;    (2026-12-28) One copy for the three CPUs: what differs is a number in r4k_t.k (K(x) below) or a
;  test of the CPU (IF_R10K and the like, r4k.inc).
;    "Slow" is said of the loop, not of the time spent here: IRIX's system calls and a program's TLB
;  refills are made of these routines.  What a shorter form of them has cost stands beside each, and
;  together in docs/tuning.md.
; ════════════════════════════════════════════════════════════════════════════════════════════════
;

%include "r4k.inc"
%include "hostcpu.inc"
%include "short.inc"                              ; (sys/: shorter instructions)

default rel
bits 64

global k_xlate, k_xlate_entry, k_tlb_op, k_tlb_wr_missed, k_cp0_read, k_cp0_write
global k_cache, k_stag_ecc
extern k_cache_ilt_s, k_cache10
global k_status_changed, k_intreq
; (2026-11-15) public only for profilers: tools/r4kprof.py and uProf name a sample by the
; nearest public symbol at or below it, so a routine that isn't one is counted as the one before
global k_tlb_lookup, k_tlb_vsearch, k_tlb_vm, k_dtlb_drop, k_random
global k_timer_store
global k_tlb_vm_all, k_kept_empty, k_dtlb_flush, k_dtlb_keys, k_timer_set, k_timer_set_reset, k_timer_fire, k_cause_ip
global k_timer_src, k_ko_gen

%define C(x) rbp + r4k_t. %+ x
%define K(x) rbp + r4k_t.k + kc_t. %+ x
%define C0(n) rbp + r4k_t.cp0 + 8*(n)
%define STATUS C0(R4K_C0_STATUS)
%define CAUSE  C0(R4K_C0_CAUSE)

; k_dtlb_drop's flags in r11d, by bit (bits 10:0: a slot)
KD_BIG    equ 16                                  ; the old contents' pages were larger: every owner byte is
                                                  ; looked at
KD_16K    equ 17                                  ; ... were 16 KiB: the eight slots from s & ~7
KD_USER   equ 18                                  ; they were a user pair (R = 0) that wasn't global
KD_RANDOM equ 19                                  ; a TLBWR
KD_MISSED equ 20                                  ; a refill's, for an address that just missed
KD_LATE   equ 21                                  ; (2026-12-25) the slots may live on as late ones

section .text

; ════════════════════════════════════════════════════════════════════════════════════════════════
;  Translation (section 4)
; ════════════════════════════════════════════════════════════════════════════════════════════════

;
; KEPT_AT - r8 = a user address (or an EntryHi), eax = its ASID -> r10 = where the kept pairs
; (r4k_t.kept) have it, rcx = its key.  Clobbers no more.
;
%macro KEPT_AT 0
  movzx ecx, byte [C(tlb_keep)]                   ; (1: pairs of 4 KiB pages, 2: of 16 KiB)
  lea ecx, [rcx + rcx + 11]
  shrx rcx, r8, rcx
  mov r10d, eax
  shl r10d, 4                                     ; (every process has the same addresses: the
  xor r10d, ecx                                   ; ASID spreads them)
  and r10d, R4K_KEPT_N - 1
  shl r10d, R4K_KEPT_SHIFT
  add r10, [C(kept)]
  shl rcx, 8
  or rcx, rax
%endmacro
R4K_USER_BITS equ 44                              ; (the widest user addresses: the R10000's)

;
; k_xlate - translate a virtual address.
;   in:  r8 = va, edx = the access: 0 load, 1 store, 2 fetch
;   out: eax = 0 and rcx = pa; or eax = the exception request (r8 still the va)
;   clobbers rax, rcx, rdx, r9, r10, r11
;
k_xlate:
  push rbx
  push rsi
  mov esi, edx                                    ; the access
  movzx ebx, byte [C(mode)]                       ; 0 kernel, 1 supervisor, 2 user
  cmp byte [C(xmode)], 0
  jne .x64
  ; ── 32-bit mode: the address is va[31:0], sign-extended (r4k.inc 4: base + offset wraps at 32
  ; bits as on the R3000; IRIX's o32 programs depend on it).  r8 becomes that form, so BadVAddr
  ; and the data translation cache's key see it.
  movsxd r8, r8d
  mov eax, r8d
  test eax, eax
  js .compat
.useg:                                            ; 0x00000000-0x7fffffff
  test byte [STATUS], R4K_SR_ERL
  jz .mapped
  IF_R3K .mapped                                  ; (r3kcore.inc 4: kuseg is always mapped)
  mov ecx, r8d                                    ; ERL: unmapped, uncached, pa = va
.unc:
  mov eax, 2                                      ; (the algorithm: uncached)
  jmp .direct
.compat:                                          ; 0x80000000 on
  cmp eax, 0xc0000000
  jae .high32
  test ebx, ebx                                   ; kseg0 / kseg1: kernel only
  jnz .adr
  mov ecx, eax
  and ecx, 0x1fffffff
  cmp eax, 0xa0000000
  jae .unc
  mov eax, [C0(R4K_C0_CONFIG)]                    ; kseg0: K0's algorithm
  jmp .direct
.high32:                                          ; ksseg (kernel, supervisor) / kseg3 (kernel)
  test ebx, ebx
  jz .mapped
  cmp ebx, 1
  jne .adr
  cmp eax, 0xe0000000
  jae .adr
  jmp .mapped
  ; ── 64-bit mode ──────────────────────────────────────────────────────────────────────────────
.x64:
  mov rax, r8
  shr rax, 62                                     ; the region
  jz .xuseg
  cmp eax, 2
  jb .xsseg
  je .xkphys
  ; region 3: the 32-bit compatibility segments at the top, else xkseg
  mov eax, r8d                                    ; (ckseg0, ckseg1, cksseg, ckseg3: as 32-bit)
  cmp r8, -0x80000000                             ; 0xffffffff80000000
  jae .compat
  test ebx, ebx                                   ; kernel only, below the hole at its end: the R4000's
  jnz .adr                                        ; 0xc00000ff7fffffff (va[39:31] all ones is the hole
  cmp r8, [K(xkend)]                              ; below ckseg0: the TLB's R = 3, VPN2[39:31] = 0x1ff
  jae .adr                                        ; entries are cksseg's and ckseg3's, manual table 4-4),
  mov cl, R4K_SR_KX                               ; the R10000's 0xc0000ffeffffffff (r10k.inc 4)
  jmp .open
.xkphys:                                          ; kernel only; the algorithm is va[61:59], pa what is
  test ebx, ebx                                   ; below: the R4000's 36 bits, the R10000's 40, and none
  jnz .adr                                        ; above them
  mov rax, r8
  shr rax, 59
  mov cl, 59
  UNLESS_R10K .xpa
  test byte [STATUS], R4K_SR_KX
  jz .adr
  shrx edx, dword [K(cached)], eax                ; (where it is uncached va[58:57] are the uncached
  test dl, 1                                      ; attribute, which goes nowhere here)
  jnz .xpa
  mov cl, 57
.xpa:
  bzhi rcx, r8, rcx
  cmp rcx, [K(paend)]
  jb .direct
  jmp .adr
.xsseg:                                           ; from kernel mode too
  cmp ebx, 2
  je .adr
  mov cl, R4K_SR_SX
  jmp .width
.xuseg:                                           ; from any mode.  With ERL the first 2^31 bytes are
  mov rax, r8                                     ; unmapped, and on the R10000 there are no more
  shr rax, 31
  jz .useg
  mov cl, R4K_SR_UX
  UNLESS_R10K .width
  test byte [STATUS], R4K_SR_ERL
  jnz .adr
.width:                                           ; 2^40 bytes, the R10000's 2^44: none of the bits between
  mov rax, [K(vpn2)]                              ; R and the rest
  andn rax, rax, r8
  shr rax, 13
  jnz .adr
.open:                                            ; the R10000 has the space only with its bit (cl) in
  UNLESS_R10K .mapped                             ; Status
  test [STATUS], cl
  jnz .mapped

  ; ── address error ─────────────────────────────────────────────────────────────────────────────
.adr:
  mov eax, R4K_EXC_ADEL | R4K_EXCF_BADVA
  jmp .st
.miss:
  inc qword [C(stat_tlbmiss)]
  mov eax, R4K_EXC_TLBL | R4K_EXCF_BADVA | R4K_EXCF_TLB | R4K_EXCF_REFILL
  jmp .st
.invalid:
  mov eax, R4K_EXC_TLBL | R4K_EXCF_BADVA | R4K_EXCF_TLB
.st:
  cmp esi, 1                                      ; (a store's: the next code)
  jne .out
  inc eax
  jmp .out
.mod:
  mov eax, R4K_EXC_MOD | R4K_EXCF_BADVA | R4K_EXCF_TLB
  jmp .out
%if R4K_EXC_ADES != R4K_EXC_ADEL + 1 || R4K_EXC_TLBS != R4K_EXC_TLBL + 1
  %error "the stores' codes"
%endif

  ; ── the TLB ───────────────────────────────────────────────────────────────────────────────────
.mapped:
  ; (2026-12-19) A load or store of a user address whose entry a TLBWR has replaced: from the kept
  ; pairs, as if it were still in the TLB (k_kept_write).  The pair isn't in the TLB then: a write
  ; of the same addresses drops it.
  cmp esi, 2
  je .tlb
  cmp qword [C(kept)], 0
  je .tlb
  mov rax, r8
  shr rax, R4K_USER_BITS
  jnz .tlb
  movzx eax, byte [C0(R4K_C0_ENTRYHI)]
  KEPT_AT
  cmp [r10 + r4k_kept_t.key], rcx
  jne .tlb
  mov eax, [r10 + r4k_kept_t.ent]
  mov ecx, [C(kept_gen) + rax*4]
  cmp ecx, [r10 + r4k_kept_t.gen]
  jne .tlb
  movzx ecx, byte [C(tlb_keep)]
  lea ecx, [rcx + rcx + 10]                       ; which of the two pages
  mov r11d, [r10 + r4k_kept_t.lo0]
  bt r8, rcx
  cmovc r11d, [r10 + r4k_kept_t.lo1]
  test r11b, 2                                    ; not V, or a store and not D: the TLB's answer,
  jz .tlb                                         ; a refill
  cmp esi, 1
  jne .kept
  test r11b, 4
  jz .tlb
.kept:
  inc qword [C(stat_keptuse)]
  lea r9d, [rax + 0x80]                           ; (the slot's owner, less 1: kept from that index)
  mov r10, [C(kept_idx)]
  bts r10, rax
  mov [C(kept_idx)], r10
  or r10, -1
  shlx r10, r10, rcx
  not r10                                         ; the offset mask within the page
  mov eax, r11d
  mov edx, 1
  jmp .vok
.tlb:
  call k_tlb_lookup                               ; r8 = va → eax = entry or -1, edx = count
  test eax, eax
  js .miss
.have:                                            ; (k_xlate_entry: the entry known)
  mov r9d, eax                                    ; the entry
  mov rax, [C(tlb_lo0) + r9*8]
  mov r10d, 0xfff                                 ; the offset's bits in a page
  IF_R3K .lo                                      ; (one page an entry)
  mov rcx, [C(tlb_mask) + r9*8]
  shr rcx, 1
  or r10, rcx
  lea r11, [r10 + 1]                              ; the even or the odd page: any address's, so no branch
                                                  ; (a branch here and a loop in the search: a fifth
                                                  ; more ticks a translation, 2026-12-28)
  test r8, r11
  cmovnz rax, [C(tlb_lo1) + r9*8]
.lo:
  test al, 2                                      ; V
  jz .invalid
  cmp esi, 1
  jne .vok
  test al, 4                                      ; D, for a store
  jz .mod
.vok:
  mov r11, rax                                    ; the EntryLo
  shr rax, 6
  and eax, 0x0fffffff                             ; PFN = pa[35:12], the R10000's pa[39:12]
  shl rax, 12
  andn rax, r10, rax                              ; the page's frame
  mov rcx, r8
  and rcx, r10
  or rcx, rax                                     ; pa
  mov eax, r11d                                   ; the cache algorithm: EntryLo.C
  shr eax, 3
  jmp .pa
.direct:                                          ; an unmapped address: rcx = its pa, eax = the algorithm
  ; (2026-12-17) Into the data translation cache, as a TLB page.  A 64-bit kernel
  ; runs and keeps its data in xkphys (IRIX 6.5 on the IP19: K0BASE 0xa800000000000000), and until then
  ; each of its loads and stores left its block for this routine: 70% of the CPU thread's time on
  ; the desktop.  No TLB entry owns the slot (dtlb_own 0), so no TLB write empties it: what an
  ; xkphys address names never changes.  The key has the mode in it, so a user program's access
  ; still comes here for its address error.
  ; (2026-12-20) kseg0 and kseg1 too: blocks translated those by masking, after a test for them in
  ; front of every load and store a kernel block makes (r4kjit.asm, "An address's translation").  Only
  ; Config.K0 says what they name (k_cp0_write empties the cache).
  or r9d, -1                                      ; (no entry, ...
  mov r11d, 4                                     ; ... D, ...
  mov edx, 1                                      ; ... and one match)
.pa:
  shrx eax, dword [K(cached)], eax                ; (by the count's low five bits)
  and eax, 1
  mov [C(cattr)], eax
  jnz .cac
  call k_unc_pa
.cac:
  ; a data access or a fetch (2026-11-15: k_fetch_slow probes it too) fills the data translation
  ; cache (4 KiB granules), unless ERL or several entries matched (k_tlb_lookup's count in edx)
  cmp edx, 1
  jne .ok
  mov rax, [C(dprobe)]
  test al, 1                                      ; (ERL, cache mode)
  jnz .ok
  ; slot = (va >> 12) mod R4K_DTLB_N (2026-11-16: the va >> 22 term is gone - nine bytes in every
  ; block's probe, and with 2048 slots a program's pages 8 MiB apart are what share one)
  mov edx, r8d
  shr edx, 12
  and edx, R4K_DTLB_N - 1
  inc r9d
  mov [C(dtlb_own) + rdx], r9b                    ; (TLB entry + 1: k_dtlb_drop forgets it; 0:
                                                  ; unmapped)
  mov qword [C(dtlb_rec) + rdx*8], 0              ; (its decoded page: k_fetch_slow's to fill in)
  movsxd r9, r8d                                  ; (2026-12-19) an address of more than 32 bits:
  cmp r9, r8                                      ; noted for its mode (r4k_t.dtlb_wide), and kernel (or
  je .narrow                                      ; supervisor) mode's of the user's space, or the
  movzx r9d, byte [C(mode)]                       ; supervisor's, in bits 4 and 5: the R10000's UX's or SX's
  movzx ebx, byte [C(dtlb_wide)]                  ; leave too.  (rbx, rsi: k_xlate's, restored at .out)
  bts ebx, r9d
  cmp r9d, 2
  je .wnoted
  mov r9, r8
  shr r9, 62
  cmp r9d, 2
  jae .wnoted
  add r9d, 4
  bts ebx, r9d
.wnoted:
  mov [C(dtlb_wide)], bl
.narrow:
  mov rbx, r8
  and rbx, -4096                                  ; the va page
  or rax, rbx                                     ; the key
  mov r9, rcx
  and r9, -4096                                   ; the pa page
  mov r10, r9
  xor r10, rbx                                    ; va page ^ pa page
  shr r11d, 3                                     ; D clear: bit 0 says stores may not use it
  cmc
  adc r10, 0
  mov r11, r10
  shl edx, R4K_DTLB_SHIFT
  R4K_DTLB_NONE r10, rdx
  lea rdx, [C(dtlb) + rdx]
  mov [rdx + 8], r11
  ; host: RAM's host address of the pa page minus the va page; wkey: the key when stores may write
  ; host directly (RAM, D set, the page not decoded), else none.  A device's page has neither key, and
  ; its key | 1 in host; one of the posted window's has the next page's key in wkey, when D is set
  ; (r4k.inc 11)
  cmp r9, [C(ram_size)]
  jae .fill_dev
  mov [rdx], rax
  test r11b, 1
  jnz .fill_ro                                    ; D clear
  mov r11, r9
  shr r11, 12
  add r11, [C(pg_code)]
  cmp byte [r11], 0
  cmove r10, rax                                  ; (decoded: stores mark words stale, the slow path)
.fill_ro:
  add r9, [C(ram)]
  sub r9, rbx
  jmp .fill
.fill_dev:
  mov [rdx], r10
  test r11b, 1
  jnz .dro
  btr r9, R4K_PA_BUS_BIT
  sub r9, [C(post_pa)]
  cmp r9, R4K_POST_SPAN
  lea r9, [rax + 4096]
  cmovb r10, r9
.dro:
  lea r9, [rax + 1]
.fill:
  mov [rdx + 16], r9
  mov [rdx + 24], r10
.ok:
  xor eax, eax
.out:
  pop rsi
  pop rbx
  ret

;
; k_unc_pa - rcx = the pa of an uncached access: where the board has devices in front of RAM
; (r4k.inc 4), the bus's: with R4K_PA_BUS; at io_alias, the RAM behind them.
;   clobbers rax
;
k_unc_pa:
  mov rax, rcx
  sub rax, [C(io_lo)]
  cmp rax, [C(io_len)]
  jb .bus
  mov rax, rcx
  sub rax, [C(io_alias)]
  cmp rax, [C(io_len)]
  jae .ret
  add rax, [C(io_lo)]
  cmp rax, [C(ram_size)]
  cmovb rcx, rax                                  ; (not so much RAM: nobody's address)
.ret:
  ret
.bus:
  bts rcx, R4K_PA_BUS_BIT
  ret

;
; k_xlate_entry - k_xlate for an address that TLB entry eax is known to match, without the search
; (2026-11-15: kj_dmiss, after a refill has written the entry for the address that missed: the
; refill hook says which).  in: r8 = va (mapped), edx = the access, eax = the entry.  out and
; clobbers as k_xlate; the cache is filled as k_xlate fills it.
;
k_xlate_entry:
  push rbx
  push rsi
  mov esi, edx                                    ; the access
  mov edx, 1                                      ; (one match)
  cmp byte [C(xmode)], 0                          ; 32-bit mode: keyed sign-extended, as k_xlate
  jne k_xlate.have
  movsxd r8, r8d
  jmp k_xlate.have

;
; k_tlb_lookup - the TLB entry matching va with the current ASID.
;   in:  r8 = va
;   out: eax = the lowest matching entry or -1; edx = how many matched (Status.TS is set when the
;        matching entries differ)
;   clobbers rax, rcx, rdx, r9, r10, r11
;
k_tlb_lookup:
  mov r9, r8
  mov ecx, [C0(R4K_C0_ENTRYHI)]                   ; (below bit 12 it has the ASID alone)
  and r9, -4096
  and ecx, 4095
  or r9, rcx
  call k_tlb_vsearch                              ; rdx = the matches (a bit per entry)
  tzcnt rax, rdx
  jc .none
  blsr rcx, rdx
  jnz .more
  mov edx, 1
  ret
.none:
  or eax, -1
  ret
.more:                                            ; two or more: TS if another differs from the first
  popcnt rdx, rdx
.e:
  tzcnt r9, rcx
  sub r9, rax
  lea r10d, [rax + 4*R4K_TLB_MAX]                 ; (tlb_mask, lo1, lo0, vm and hi, which follow one another)
.f:
  lea r11, [r9 + r10]
  mov r11, [C(tlb_hi) + r11*8]
  cmp r11, [C(tlb_hi) + r10*8]
  jne .ts
  sub r10d, R4K_TLB_MAX
  jns .f
  jmp .next
.ts:
  or byte [STATUS + 2], R4K_SR_TS >> 16
.next:
  blsr rcx, rcx
  jnz .e
  ret
%if r4k_t.tlb_vm != r4k_t.tlb_hi + 8*R4K_TLB_MAX || r4k_t.tlb_lo0 != r4k_t.tlb_vm + 8*R4K_TLB_MAX
  %error "the TLB's arrays"
%endif
%if r4k_t.tlb_lo1 != r4k_t.tlb_lo0 + 8*R4K_TLB_MAX || r4k_t.tlb_mask != r4k_t.tlb_lo1 + 8*R4K_TLB_MAX
  %error "the TLB's arrays"
%endif

;
; k_tlb_vsearch - r9 = a probe (an address's page | an ASID) -> rdx = a bit per TLB entry it
; matches: the probe XOR the entry's EntryHi has no bit in its mask, tlb_vm.
;   clobbers rax, rcx, r10, r11, xmm0-xmm3's registers, k1-k4
; k_tlb_msearch - the same for the bits in r10 alone: which entries could match an address together
; with one whose EntryHi is r9 and whose match mask r10.
;   clobbers rcx, xmm0-xmm3's registers, k1-k4
; (2026-11-15) Several entries at a time.  Each refill searched all 48 one by one, twice.
; (2026-12-29) By halves that lie together: the low ones of the EntryHis and masks (tlb_lhi,
; tlb_lvm), and of the high ones what isn't always 0 (tlb_hhi; no mask leaves any of that out): ten
; cache lines instead of sixteen.  Without AVX-512 the high halves are compared where the low ones
; match, one by one.
;   Shorter forms that were slower (MEASURED 2026-12-28/29, Zen 5; docs/tuning.md "Searches"):
;     - a loop in place of unrolled steps: with AVX-512 10.1 ticks a search for 7.9 (of the whole
;       EntryHis, then, in sixteen lines);
;     - a first look at tags of 16 bits made of the address: they left 5 to 7 entries on the average
;       and up to 22, and the search took 357 ns of a `brk`, not 116.  The ASIDs have to be in what
;       is compared first: IRIX has the same few addresses in the TLB for dozens of processes, the
;       stack and the shared libraries;
;     - with AVX-512 a loop over what is left: whether that is one entry or none no branch can
;       foresee.
;
%macro TLB_HHI 1                                  ; rcx = an EntryHi -> cx = its high half: R | VA 43:32
  rorx %1, rcx, 48                                ; (the R3000's, 32 bits sign-extended: the low one tells)
  shr rcx, 32
  or rcx, %1
%endmacro
k_tlb_msearch:
  push rax
  push r11
  call k_tlb_vsearch.bits
  pop r11
  pop rax
  ret
k_tlb_vsearch:
  or r10, -1
.bits:
  V4
  vpbroadcastd zmm0, r9d
  vpbroadcastd zmm3, r10d
%assign i 0
%rep R4K_TLB_MAX / 16
%assign n i + 1
  vpxord zmm1, zmm0, [C(tlb_lhi) + 64*i]
  vpandd zmm1, zmm1, zmm3
  vptestnmd k %+ n, zmm1, [C(tlb_lvm) + 64*i]
%assign i i + 1
%endrep
  kunpckwd k1, k2, k1
  kunpckwd k3, k4, k3
  kunpckdq k1, k3, k1
  mov rcx, [K(vpn2)]
  and rcx, r9
  TLB_HHI rdx
  vpbroadcastw zmm0, ecx
  vpcmpeqw k2, zmm0, [C(tlb_hhi)]
  vpcmpeqw k3, zmm0, [C(tlb_hhi) + 64]
  kunpckdq k2, k3, k2
  kandq k1, k1, k2
  kmovq rdx, k1
  V4_ELSE
  vmovd xmm0, r9d
  vpbroadcastd ymm0, xmm0
  vmovd xmm3, r10d
  vpbroadcastd ymm3, xmm3
  vpxor xmm2, xmm2, xmm2
  mov ecx, 4*R4K_TLB_MAX - 32
.eight:                                           ; (the last eight first: each shifts them up)
  vpxor ymm1, ymm0, [C(tlb_lhi) + rcx]
  vpand ymm1, ymm1, ymm3
  vpand ymm1, ymm1, [C(tlb_lvm) + rcx]
  vpcmpeqd ymm1, ymm1, ymm2
  vmovmskps eax, ymm1
  shl rdx, 8
  or rdx, rax
  sub ecx, 32
  jns .eight
  mov rax, rdx
.c:
  tzcnt rcx, rax
  jc .done
  blsr rax, rax
  mov r11, [C(tlb_hi) + rcx*8]
  xor r11, r9
  and r11, r10
  test r11, [C(tlb_vm) + rcx*8]
  jz .c
  btr rdx, rcx
  jmp .c
.done:
  V4_END
  vzeroupper
  ret

;
; k_tlb_vm - entry eax's tlb_vm from its PageMask and G, and the halves.  k_tlb_vm_all: every entry
; (reset); those the R4000 hasn't match nothing (the supervisor's space, with a bit that no probe
; has).
;   (2026-12-29) The halves are a second copy: whoever writes tlb_hi or tlb_vm writes them too.
; k_tlb_clash did not at first: the entries it had made invalid went on matching, wrong for the
; guest and slow as well, as every write found them again (to map and unmap four pages took 971 ns
; in k_dtlb_drop, not 384).
;   clobbers rcx, rdx
;
%macro TLB_VM 0                                   ; rcx = a PageMask, edx = an EntryLo (G) -> rcx
  andn rcx, rcx, [K(vpn2)]
  or rcx, [K(dead)]                               ; (the R10000's entry without contents matches nothing)
  test dl, 1
  jnz %%g
  or rcx, [K(asid)]
%%g:
%endmacro
k_tlb_vm:
  mov rcx, [C(tlb_mask) + rax*8]
  mov edx, [C(tlb_lo0) + rax*8]
  TLB_VM
.put:
  mov [C(tlb_vm) + rax*8], rcx
  mov [C(tlb_lvm) + rax*4], ecx
  mov rcx, [C(tlb_hi) + rax*8]
  mov [C(tlb_lhi) + rax*4], ecx
  TLB_HHI rdx
  mov [C(tlb_hhi) + rax*2], cx
  ret
k_tlb_vm_all:
  push rax
  mov eax, R4K_TLB_MAX - 1
.a:
  cmp eax, [K(tlbn)]
  jb .there
  mov rcx, 0x400000005a5a5100
  mov [C(tlb_hi) + rax*8], rcx
  or rcx, -1
  call k_tlb_vm.put
  jmp .next
.there:
  call k_tlb_vm
.next:
  dec eax
  jns .a
  pop rax
  ret

;
; k_dtlb_drop - TLB entry eax has just been written: forget what its old contents gave.  The slots
; of the data translation cache it filled (dtlb_own = eax + 1) are emptied, and the fetch window
; if its page came from that entry (win_own; 2026-11-15: until then every TLB write emptied it).  If the new contents overlap another entry for some
; address - the same VPN2 above both page masks, and either entry global or both of one ASID -
; that address matches two entries now, and the cached answer for it (from the other one) may be
; wrong (the lowest entry wins, and TS): then everything is emptied (k_dtlb_flush).  IRIX's
; refills write an entry for an address that matched none, so that is rare.  (2026-11-15: until
; then every TLB write emptied all 1024 slots.)
; in: r11d from k_tlb_op .write: the old contents' even page's slot (4 KiB pages: that one
;     and its neighbour s ^ 1 are all they can have filled), and the flags KD_x.  KD_MISSED:
;     no overlap test when the entry is 4 KiB and not global - its match mask then
;     holds every bit any other entry's does, so an entry that overlapped it would have matched
;     the address
;   clobbers rax, rcx, rdx, r8-r11
;
%macro KEPT_KEY 0                                 ; slot edx's key (any ASID, any mode; a device's
                                                  ; page has it in
  mov ecx, edx                                    ; host) XOR r8 -> rcx; clobbers r10
  shl ecx, R4K_DTLB_SHIFT
  mov r10, [C(dtlb) + rcx + 16]
  mov rcx, [C(dtlb) + rcx]
  test r10b, 1
  cmovnz rcx, r10
  xor rcx, r8
%endmacro
k_dtlb_drop:
  mov rcx, [C(ko_tmask)]                          ; (2026-12-25) a region counts on what it was
  btr rcx, rax
  jnc .noko
  bt r11d, KD_LATE
  jnc .kogen
  mov [C(ko_tmask)], rcx                          ; ... and may until the kernel is entered
  mov byte [C(late_ko)], 1
  mov byte [C(late_any)], 1
  jmp .noko
.kogen:
  call k_ko_gen
.noko:
  movzx ecx, byte [C(win_own)]                    ; the fetch window, if its page came from
  cmp ecx, 0xff                                   ; this entry (or from one not known)
  je .winoff
  dec ecx
  cmp ecx, eax
  jne .winkeep
.winoff:
  mov qword [C(win_va)], 1
.winkeep:
  IF_R10K .noov                                   ; (the R10000: no two match one address, k_tlb_clash)
  bt r11d, KD_MISSED
  jnc .ovtest
  test byte [C(tlb_lo0) + rax*8], 1               ; (G)
  jnz .ovtest
  cmp qword [C(tlb_mask) + rax*8], 0
  je .noov
.ovtest:
  ; An entry no address can match overlaps nothing (2026-11-16): ckseg0 / ckseg1 (R = 3, va[39:30]
  ; = 0x3fe: in 32-bit terms kseg0 / kseg1) and xkphys (R = 2) are never translated.  IRIX
  ; invalidates an entry by writing EntryHi = K0BASE and EntryLo = 0 to it (flush_tlb, unmaptlb,
  ; invaltlb), so its invalidated entries all match one another, and each such
  ; write emptied the whole cache here - 48 times over in a flush_tlb, the whole working set
  ; refilled after each.  (An entry that can match an address can't overlap one of these: their
  ; VPN2s differ above any page mask.)
  mov r9, [C(tlb_hi) + rax*8]
  mov rcx, r9
  shr rcx, 62
  cmp ecx, 2
  je .noov
  jb .ovtest2
  mov rcx, r9
  shr rcx, 30
  and ecx, 0x3ff
  cmp ecx, 0x3fe
  je .noov
.ovtest2:
  ; entries i and j overlap when (hi_i ^ hi_j) & vm_i & vm_j has no bit set - vm_i & vm_j is R and the
  ; VPN2 bits above both page masks, and the ASID only when neither entry is global (tlb_vm, r4k.inc)
  mov r10, [C(tlb_vm) + rax*8]
  call k_tlb_msearch
  btr rdx, rax                                    ; (not itself)
  test rdx, rdx
  jnz k_dtlb_flush
.noov:
  lea ecx, [rax + 1]                              ; the slots it filled
  bt r11d, KD_BIG
  jc .scan
  mov edx, r11d                                   ; 4 KiB pages: its two
  and edx, R4K_DTLB_N - 1
  bt r11d, KD_16K
  jc .eight
  cmp [C(dtlb_own) + rdx], cl                     ; (in line: nearly always neither is its.  As
                                                  ; calls: 44 a `brk`, r4k.asm UNLESS_OK)
  jne .odd
  call .gone
.odd:
  xor edx, 1
  cmp [C(dtlb_own) + rdx], cl
  jne .out
  call .gone
.out:
  cmp byte [C(tlb_keep)], 0
  jne .keep
  ret
.eight:                                           ; 16 KiB pages: its eight
  and edx, -8
  vmovd xmm1, ecx
  vpbroadcastb xmm1, xmm1
  vpcmpeqb xmm0, xmm1, [C(dtlb_own) + rdx]        ; (edx + 16 may pass the last owner byte: the
  vpmovmskb r8d, xmm0                             ; records' first bytes, masked out)
  and r8d, 0xff
  jz .out
  mov r9d, edx
.e8:
  tzcnt edx, r8d
  add edx, r9d
  call .gone
  blsr r8d, r8d
  jnz .e8
  jmp .out
.scan:                                            ; every owner byte
  call k_dtlb_owned
  jmp .out
.gone:                                            ; the old contents' slot edx: emptied, or kept
  bt r11d, KD_USER                                ; (or late), a user entry's
  jnc .clear
  bt r11d, KD_LATE
  jc .late
  bt r11d, KD_RANDOM                              ; (a TLBWR's of 4 KiB pages, not global)
  jnc .clear
  cmp byte [C(tlb_keep)], 0
  je .clear
  or byte [C(dtlb_own) + rdx], 0x80               ; kept: loads and stores go on using it, fetches
  mov qword [C(dtlb_rec) + rdx*8], 0              ; don't (k_fetch_slow; GO finds no records)
.kept:
  mov r10, [C(kept_idx)]
  bts r10, rax
  mov [C(kept_idx)], r10
  inc qword [C(stat_kept)]
  ret
  ;
  ; Late slots (2026-12-25, r4k_t.tlb_late).  A program that runs in user mode can't change a mapping, and
  ; neither can a refill: only the kernel does, on this CPU, which it enters by an exception, or on another,
  ; and then it has this one drop its translation by an interrupt, as this one's TLB may hold it.  So what a
  ; native refill throws out of the TLB there is right until the next exception, and stays: for loads, stores
  ; and fetches (the slot keeps its decoded page, dtlb_rec), as if the TLB had been larger.  The one thing
  ; that a handler could tell by, it finds as it must be: the interrupted instruction's page is in the TLB
  ; (r4k.asm k_exc_nd: "the fetch goes first").  As the kernel is entered (k_status_changed), k_late_end
  ; empties these slots; where tlb_keep's rules let a kept translation live on, it does, for loads and
  ; stores.
.late:
  or byte [C(dtlb_own) + rdx], 0x80
  push rcx
  mov r10d, edx                                   ; (bts with the map itself as its operand is slow)
  shr r10d, 6
  mov rcx, [C(late_map) + r10*8]
  bts rcx, rdx
  mov [C(late_map) + r10*8], rcx
  pop rcx
  mov byte [C(late_any)], 1
  cmp byte [C(tlb_keep)], 0
  jne .kept
  ret
.unkeep:                                          ; slot edx: emptied if it is kept and of the
  test byte [C(dtlb_own) + rdx], 0x80             ; addresses r8 is in (2026-12-19: another's, 8 MiB
  jz .uk                                          ; away, stays until a fill takes the slot)
  KEPT_KEY
  shr rcx, 13
  jnz .uk
.unkept:
  inc qword [C(stat_keptdrop)]
.clear:                                           ; slot edx emptied (clobbers r10)
  push rcx
  mov ecx, edx
  mov byte [C(dtlb_own) + rcx], 0
  shl ecx, R4K_DTLB_SHIFT
  R4K_DTLB_NONE r10, rcx
  lea rcx, [C(dtlb) + rcx]
  mov [rcx], r10
  mov [rcx + 16], r10
  mov [rcx + 24], r10
  pop rcx
.uk:
  ret
.unkeep8:                                         ; (2026-12-19) the same for the eight slots around
  and edx, R4K_DTLB_N - 8                         ; edx, of 16 KiB pages' pair (keeps rax, r8, r11)
  mov r9, 0x8080808080808080
  and r9, [C(dtlb_own) + rdx]
  jz .uk
.u8:
  push rdx
  tzcnt rcx, r9
  shr ecx, 3
  add edx, ecx
  KEPT_KEY
  shr rcx, 15
  jnz .u8n
  call .unkept
.u8n:
  pop rdx
  blsr r9, r9
  jnz .u8
  ret
  ;
  ; Kept translations (2026-11-25, r4k_t.tlb_keep).  The R4000's TLB holds 48 entries; IRIX's working
  ; sets need hundreds of pages, so most of its refills (one every 350 instructions in SPEC CPU95's
  ; test runs: vortex, turb3d, wave5) load a translation a TLBWR threw out a moment before.  So a
  ; TLBWR that replaces a user entry of 4 KiB pages that isn't global (above: .gone) keeps what that
  ; entry gave the cache, marked kept (dtlb_own bit 7 | its index + 1): the page's loads and stores
  ; go on through it without a refill.  It is right for as long as the PTE it came from is, and
  ; IRIX changes a PTE only with its entry out of the TLB as far as the hardware could know:
  ;   - it probes first (unmaptlb, tlbdropin, unmodtlb: TLBP), so a probe drops what is kept for
  ;     the probed VPN2 (k_tlb_op .tlbp);
  ;   - or it takes the whole address space another ASID (new_tlbpid) and reuses the old ASID only
  ;     after invaltlb has written every random index since its last use (tlbpid_use:
  ;     one index every sixth tlbpid_use, round the 40, within the 255 ASIDs' LRU cycle), which on
  ;     the hardware leaves no entry of that ASID - so a TLBWI drops every translation kept from
  ;     its index, as if it had stayed there (below), and flush_tlb's drop all of them;
  ;   - and the new contents of any TLB write supersede what is kept in their own two slots.
  ; A kept translation is never used for a fetch (k_fetch_slow takes the TLB's answer: an
  ; instruction fetch's refill is the guest's, as the open question in docs/r4k.md about blocks
  ; whose code page lost its entry asks), and a store that needs D (clear in it) goes to k_xlate,
  ; which searches the TLB itself: a refill, as the hardware would take.  Off (0): the tests,
  ; b2r -d and -x.
  ; IRIX 6.5 on the Onyx (2026-12-19; 6.5.5) follows the same rules on
  ; each CPU, with 16 KiB pages: unmaptlb, tlbdropin and tlbdrop2in probe first, another CPU's
  ; tlbclean has every CPU probe (cpuaction), tlbcleansa and tlbsync write every random index or
  ; take the ASID away, and tlbpid_use is 6.2's.  tlb_tick_actions, which writes one more index
  ; every 90 ms so that the kernel may use its own old addresses again, only drops more.
.keep:
  mov r8, [C(tlb_hi) + rax*8]                     ; the new contents' own two slots
  mov edx, r8d
  shr edx, 12
  mov r9, [C(tlb_mask) + rax*8]
  test r9, r9
  jnz .k16
  call .unkeep2
.kidx:
  bt r11d, KD_RANDOM
  jc .uk
  mov rcx, [C(kept_idx)]                          ; a TLBWI: what was kept from its index, if anything
  btr rcx, rax                                    ; was (2026-12-20: IRIX 6.2 writes a wired entry twice
  jnc .uk                                         ; in each system call, and the search of all the owner
  mov [C(kept_idx)], rcx                          ; bytes was a tenth of getppid())
  lea ecx, [rax + 1 + 0x80]
  jmp k_dtlb_owned
.unkeep2:
  and edx, R4K_DTLB_N - 2
  call .unkeep
  inc edx
  jmp .unkeep
.k16:                                             ; 16 KiB pages: the eight; larger ones (a
  cmp r9, R4K_PAGEMASK_16K                        ; program that asked for them): all that is kept
  jne .kall
  call .unkeep8
  jmp .kidx
.kall:
  mov edx, R4K_DTLB_N - 1
.ka:
  test byte [C(dtlb_own) + rdx], 0x80
  jz .kan
  inc qword [C(stat_keptdrop)]
  call .clear
.kan:
  dec edx
  jns .ka
  ret

;
; k_dtlb_owned - the slots whose owner byte is cl are emptied, and counted if they were kept.
;   clobbers rcx, rdx, r8-r10, ymm0, ymm1
;
k_dtlb_owned:
  vmovd xmm0, ecx
  vpbroadcastb ymm0, xmm0
  movzx r9d, cl
  shr r9d, 7
  mov ecx, R4K_DTLB_N
.s:
  vpcmpeqb ymm1, ymm0, [C(dtlb_own) + rcx - 32]
  vpmovmskb r8d, ymm1
  test r8d, r8d
  jnz .hit
.n:
  sub ecx, 32
  jnz .s
  vzeroupper
  ret
.hit:
  tzcnt edx, r8d
  lea edx, [rcx + rdx - 32]
  call k_dtlb_drop.clear
  add [C(stat_keptdrop)], r9
  blsr r8d, r8d
  jnz .hit
  jmp .n

;
; k_dtlb_keys (2026-12-17) - pages have been decoded since this was last called, here (r4kdec.asm
; k_page) or by other CPUs (r4k_sync): a store to one must mark its words stale, so each slot whose
; store key lets stores straight to such a page loses it (r4kjit.asm: the store's slow path marks).
;   clobbers rax, rcx, rdx, r8, r9
;
k_dtlb_keys:
  mov r8, [C(pg_code)]
  mov r9, [C(ctx)]
  mov r9, [r9 + r4k_ctx_t.npages]
  xor ecx, ecx
.k:
  mov rax, [C(dtlb) + rcx + 24]
  test al, 1                                      ; (none)
  jnz .n
  xor rax, [C(dtlb) + rcx + 8]                    ; (the key ^ xor: the pa page, the probe's bits
  shr rax, 12                                     ; below 12)
  cmp rax, r9
  jae .n
  cmp byte [r8 + rax], 0
  je .n
  R4K_DTLB_NONE rax, rcx
  mov [C(dtlb) + rcx + 24], rax
.n:
  add ecx, R4K_DTLB_ESIZE
  cmp ecx, R4K_DTLB_N * R4K_DTLB_ESIZE
  jb .k
  ret

;
; k_late_end (2026-12-25) - user mode is left: what was right until then ("Late slots") goes: from fetches
; what tlb_keep lets loads and stores have, else from all.
;   keeps every register
;
k_late_end:
  push rax
  push rcx
  push rdx
  push r8
  push r10
  mov byte [C(late_any)], 0
  cmp byte [C(late_ko)], 0
  je .slots
  mov byte [C(late_ko)], 0
  call k_ko_gen
.slots:
  xor r8d, r8d                                    ; (a word's first slot)
.w:
  mov ecx, r8d
  shr ecx, 3
  mov rax, [C(late_map) + rcx]
  test rax, rax
  jz .n
  mov qword [C(late_map) + rcx], 0
.b:
  tzcnt rdx, rax
  jc .n
  blsr rax, rax
  add edx, r8d
  test byte [C(dtlb_own) + rdx], 0x80             ; (else it has been filled again since)
  jz .b
  mov qword [C(dtlb_rec) + rdx*8], 0
  cmp byte [C(tlb_keep)], 0
  jne .b
  call k_dtlb_drop.clear
  jmp .b
.n:
  add r8d, 64
  cmp r8d, R4K_DTLB_N
  jb .w
  pop r10
  pop r8
  pop rdx
  pop rcx
  pop rax
  ret

;
; k_ko_gen (2026-12-25) - another generation (r4k_t.ko_gen): what the JIT's regions have found out about their
; pages counts no more, and they look again.
;   keeps every register
;
k_ko_gen:
  mov qword [C(ko_tmask)], 0
  add dword [C(ko_gen)], 0x10000
  jz .wrap
  ret
.wrap:                                            ; (the old numbers come again)
  push rax
  push rcx
  push rdi
  lea rdi, [C(ko_stamps)]
  mov ecx, R4K_KO_NST
  xor eax, eax
  rep stosd
  mov byte [C(ko_gen) + 2], 1
  pop rdi
  pop rcx
  pop rax
  ret

;
; k_dtlb_flush - empty the data translation cache and the fetch window (reset, cache mode, a TLB
; write that overlaps another entry).
;   clobbers rax, rcx
;
k_dtlb_flush:
  call k_ko_gen
  xor ecx, ecx
  or rax, -1                                      ; (slot 0's R4K_DTLB_NONE)
.f:
  mov [C(dtlb) + rcx], rax
  mov [C(dtlb) + rcx + 16], rax
  mov [C(dtlb) + rcx + 24], rax
  sub rax, 4096
  add ecx, R4K_DTLB_ESIZE
  cmp ecx, R4K_DTLB_N * R4K_DTLB_ESIZE
  jb .f
  mov byte [C(dtlb_wide)], 0
  mov qword [C(win_va)], 1
  ret

; ════════════════════════════════════════════════════════════════════════════════════════════════
;  TLBR, TLBWI, TLBWR, TLBP
; ════════════════════════════════════════════════════════════════════════════════════════════════

;
; k_tlb_op - ecx = the operation id (R4K_OP_TLBR / TLBWI / TLBWR / TLBP).
;   clobbers rax, rcx, rdx, r8-r11
; (The R3000 has one page an entry, whose EntryLo lo1 keeps as it was written, for TLBR; its
; PageMask, tlb_keep and kept are 0.)
;
k_tlb_op:
  xor r11d, r11d
  cmp ecx, R4K_OP_TLBP
  je .tlbp
  cmp ecx, R4K_OP_TLBWR
  je .wr
  mov edx, [K(ixsh)]
  shrx eax, dword [C0(R4K_C0_INDEX)], edx
  and eax, 63
  cmp ecx, R4K_OP_TLBR
  jne .write
  ; ── TLBR ──────────────────────────────────────────────────────────────────────────────────────
  cmp eax, [K(tlbn)]
  jae .done
  mov rdx, [C(tlb_mask) + rax*8]
  mov [C0(R4K_C0_PAGEMASK)], rdx
  mov rdx, [C(tlb_lo1) + rax*8]
  IF_R3K .r3lo
  mov [C0(R4K_C0_ENTRYLO1)], rdx
  mov rdx, [C(tlb_lo0) + rax*8]
.r3lo:
  mov [C0(R4K_C0_ENTRYLO0)], rdx
  mov rdx, [C(tlb_hi) + rax*8]                    ; EntryHi, as MTC0 would: another ASID changes more, and
  mov ecx, R4K_C0_ENTRYHI                         ; the R10000's R4K_TLB_DEAD isn't one of its bits
  jmp k_cp0_write
  ; ── TLBWI / TLBWR ─────────────────────────────────────────────────────────────────────────────
.wr:
  call k_random                                   ; eax = Random
  bts r11d, KD_RANDOM
.write:                                           ; (r11d: k_tlb_wr_missed's flags)
  cmp eax, [K(tlbn)]
  jae .done                                       ; (an index above the R4000's 47: nothing)
  UNLESS_R10K .old
  call k_tlb_clash                                ; (what matches the new contents too goes first)
.old:
  call k_tlb_old
  cmp qword [C(kept)], 0
  je .wset
  call k_kept_write
.wset:
  mov rcx, [C0(R4K_C0_PAGEMASK)]
  mov [C(tlb_mask) + rax*8], rcx
  andn rdx, rcx, [C0(R4K_C0_ENTRYHI)]             ; VPN2 bits under the mask aren't kept
  mov [C(tlb_hi) + rax*8], rdx
  mov r10, [C0(R4K_C0_ENTRYLO0)]
  mov r9, r10
  IF_R3K .wr3lo
  mov r9, [C0(R4K_C0_ENTRYLO1)]
  mov r8, r9                                      ; G = G0 & G1, in both
  or r8, ~1
  and r8, r10
  or r10, ~1
  and r9, r10
  mov r10, r8
  UNLESS_R10K .wlo
  shr ecx, 7                                      ; the frame's bits below the page's size, and those
  and ecx, 0x3ffc0                                ; that FrameMask says, are written as 0 (r10k.inc 4)
  mov r8, [C0(R4K_C0_FRAMEMASK)]
  shl r8, 18
  or rcx, r8
  andn r10, rcx, r10
  andn r9, rcx, r9
  jmp .wlo
.wr3lo:
  R3K_LO_IN r10d, r8d
.wlo:
  mov [C(tlb_lo0) + rax*8], r10
  mov [C(tlb_lo1) + rax*8], r9
  call k_tlb_vm                                   ; (its match mask; keeps r11)
  jmp k_dtlb_drop                                 ; (what the entry's old contents gave)
.done:
  ret
  ; ── TLBP ──────────────────────────────────────────────────────────────────────────────────────
.tlbp:                                            ; EntryHi is the probe
  mov r8, [C0(R4K_C0_ENTRYHI)]
  cmp byte [C(tlb_keep)], 0
  je .pkeep
  ; (2026-11-25) a probe drops the translations kept for its VPN2's two pages (k_dtlb_drop): IRIX
  ; probes before it invalidates or replaces a page's entry (unmaptlb, tlbdropin, unmodtlb: an
  ; entry a TLBWR has replaced isn't found, but a kept translation of it must go with the PTE)
  ; - the kept pair (2026-12-19) and the kept slots of its addresses
  cmp qword [C(kept)], 0
  je .pslots
  mov rcx, r8
  shr rcx, R4K_USER_BITS
  jnz .pslots                                     ; (not a user address)
  movzx eax, r8b
  call k_kept_drop
.pslots:
  mov edx, r8d
  shr edx, 12
  cmp byte [C(tlb_keep)], 2                       ; (2026-12-19: 16 KiB pages)
  je .pkeep8
  call k_dtlb_drop.unkeep2
  jmp .pkeep
.pkeep8:
  call k_dtlb_drop.unkeep8
.pkeep:
  mov r9, r8
  call k_tlb_vsearch
  mov ecx, [K(ixsh)]
  tzcnt rdx, rdx
  jc .pmiss
  shl edx, cl
  mov [C0(R4K_C0_INDEX)], rdx
  ret
.pmiss:
  or byte [C0(R4K_C0_INDEX) + 3], 0x80            ; P; the index bits stay (r4k.inc 9)
  ret

;
; k_tlb_old - TLB entry eax is about to be written: the slots of the data translation cache that its
; old contents can have filled, for k_dtlb_drop: 4 KiB pages: their two, s and s ^ 1 (the slot
; hash's bit 0 is va bit 12, which alone differs), 16 KiB pages: the eight from s & ~7 (2026-12-19:
; every refill of IRIX 6.5's looked through all the owner bytes); larger ones: any.
;   in, out: r11d = KD_* flags, and s.  clobbers rcx, rdx
;
k_tlb_old:
  mov rdx, [C(tlb_mask) + rax*8]
  mov rcx, [C(tlb_hi) + rax*8]
  test rdx, rdx
  jz .small
  cmp rdx, R4K_PAGEMASK_16K
  jne .big
  bts r11d, KD_16K
.small:
  mov rdx, rcx                                    ; (2026-11-25) a user entry (R = 0) that isn't
  shr rdx, 62                                     ; global: what it gave may be kept
  jnz .slot
  test byte [C(tlb_lo0) + rax*8], 1
  jnz .slot
  bts r11d, KD_USER
.slot:
  shr rcx, 12
  and ecx, R4K_DTLB_N - 1
  or r11d, ecx
  ret
.big:
  bts r11d, KD_BIG
  ret

;
; k_tlb_clash (the R10000) - TLB entry eax is about to be written from CP0 (.write): every other entry
; that could match an address together with the new contents is made invalid first, a wired one too, and
; Status.TS says so (r10k.inc 4).  Such an entry matches nothing from then on (R4K_TLB_DEAD), and
; neither of its pages is valid.
;   keeps rax, r11; clobbers rcx, rdx, r8-r10, k_tlb_msearch's
;
k_tlb_clash:
  mov r9, [C0(R4K_C0_ENTRYHI)]
  mov rcx, [C0(R4K_C0_PAGEMASK)]
  mov edx, [C0(R4K_C0_ENTRYLO0)]
  and edx, [C0(R4K_C0_ENTRYLO1)]
  TLB_VM                                          ; the new contents' match mask
  mov r10, rcx
  call k_tlb_msearch                              ; (as k_dtlb_drop's: the bits both compare)
  btr rdx, rax                                    ; (not itself)
  test rdx, rdx
  jnz .clash
  ret
.clash:
  or byte [STATUS + 2], R4K_SR_TS >> 16
  push rax
  push r11
.e:
  tzcnt rax, rdx
  blsr rdx, rdx
  push rdx
  xor r11d, r11d                                  ; (as a TLBWI: nothing of it is kept)
  call k_tlb_old
  or byte [C(tlb_hi) + rax*8 + 1], R4K_TLB_DEAD >> 8
  or byte [C(tlb_lhi) + rax*4 + 1], R4K_TLB_DEAD >> 8
  and byte [C(tlb_lo0) + rax*8], ~2               ; (V)
  and byte [C(tlb_lo1) + rax*8], ~2
  call k_dtlb_drop
  pop rdx
  test rdx, rdx
  jnz .e
  pop r11
  pop rax
  ret

;
; The kept pairs (2026-12-19, r4k_t.kept).  A slot kept in the data translation cache (k_dtlb_drop:
; what keeps it right is said there) lives until another page 8 MiB away takes the slot, and a
; program that goes through tens of megabytes - a game's map - took a refill for each such page
; again.  So the entry itself is kept too: a TLBWR's old contents, when they are a user pair of the
; kernel's page size and not global, go into a table by VPN2 and ASID, and a load or store that
; misses the cache looks there before the TLB (k_xlate .mapped).  In a game's heavy scene that took
; 165,000 refills a second away, some 0.35 ms of a frame's 13.8 (docs/perf-ledger.md 30).  The same
; things drop it that drop a kept slot: a TLBP of its VPN2 (.tlbp), a TLBWI at the index it was
; replaced at (kept_gen), and new contents for its addresses.
;
; k_kept_write - TLB entry eax is about to be written from CP0 (k_tlb_op .write: r11d its flags; the
; old contents are still there).
;   keeps rax, r11; clobbers rcx, rdx, r8-r10
;
k_kept_write:
  push rax
  bt r11d, KD_RANDOM
  jc .random
  inc dword [C(kept_gen) + rax*4]                 ; a TLBWI: what was kept from its index goes
  jnz .new
  call k_kept_empty                               ; (after 2^32 the old numbers come again)
  jmp .new
.random:
  bt r11d, KD_USER                                ; a TLBWR: the old contents a user pair, not
  jnc .new                                        ; global, of the kernel's page size, and valid?
  call .size
  cmp rdx, [C(tlb_mask) + rax*8]
  jne .new
  mov rdx, [C(tlb_lo0) + rax*8]
  mov r9, [C(tlb_lo1) + rax*8]
  mov rcx, rdx                                    ; (a pair has room for 32 bits of each: not one with
  or rcx, r9                                      ; an uncached attribute, or above 256 GiB: the
  test cl, 2                                      ; R10000's)
  jz .new
  shr rcx, 32
  jnz .new
  mov r8, [C(tlb_hi) + rax*8]
  movzx eax, r8b
  KEPT_AT
  mov rax, [rsp]
  mov [r10 + r4k_kept_t.key], rcx
  mov [r10 + r4k_kept_t.lo0], edx
  mov [r10 + r4k_kept_t.lo1], r9d
  mov [r10 + r4k_kept_t.ent], eax
  mov ecx, [C(kept_gen) + rax*4]
  mov [r10 + r4k_kept_t.gen], ecx
.new:                                             ; the new contents: what is kept of their own
  mov r8, [C0(R4K_C0_ENTRYHI)]                    ; addresses goes; all of it for larger pages (a
  mov rcx, r8                                     ; program that asked for them) and global ones
  shr rcx, R4K_USER_BITS
  jnz .done                                       ; (not a user address)
  call .size
  cmp [C0(R4K_C0_PAGEMASK)], rdx
  ja .all
  mov ecx, [C0(R4K_C0_ENTRYLO0)]
  and ecx, [C0(R4K_C0_ENTRYLO1)]
  test cl, 1
  jnz .all
  movzx eax, r8b
  call k_kept_drop
.done:
  pop rax
  ret
.all:
  mov ecx, [K(tlbn)]
  xor eax, eax
.a:
  inc dword [C(kept_gen) + rcx*4 - 4]
  setz dl
  or al, dl
  dec ecx
  jnz .a
  test al, al
  jz .done
  call k_kept_empty
  jmp .done
.size:                                            ; rdx = the kernel's pages' PageMask
  movzx edx, byte [C(tlb_keep)]
  dec edx
  imul edx, edx, R4K_PAGEMASK_16K
  ret

;
; k_kept_drop - the kept pair that holds user address r8 under ASID eax goes.
;   clobbers rax, rcx, r10
;
k_kept_drop:
  KEPT_AT
  cmp [r10 + r4k_kept_t.key], rcx
  jne .ret
  mov qword [r10 + r4k_kept_t.lo0], 0             ; (and lo1: neither page valid)
.ret:
  ret

;
; k_kept_empty - every kept pair goes (a reset).
;   clobbers rcx
;
k_kept_empty:
  push rax
  push rdi
  mov rdi, [C(kept)]
  test rdi, rdi
  jz .ret
  mov ecx, R4K_KEPT_BYTES / 8
  xor eax, eax
  rep stosq
.ret:
  pop rdi
  pop rax
  ret

;
; k_tlb_wr_missed - TLBWR for a refill (sys/irixr4k.asm, 2026-11-15): EntryHi's VPN2 and ASID have
; just missed in the TLB, so a new entry of 4 KiB pages that isn't global overlaps none
; (k_dtlb_drop skips its test).  out: eax = the entry written.
;   clobbers rax, rcx, rdx, r8-r11
;
k_tlb_wr_missed:
  call k_random                                   ; (as from a handler: r15 the next cycle)
  push rax
  mov r11d, 1 << KD_MISSED | 1 << KD_RANDOM
  cmp byte [C(kernel)], 0
  jne .w
  movzx ecx, byte [C(tlb_late)]                   ; (2026-12-25) late slots
  shl ecx, KD_LATE
  or r11d, ecx
.w:
  call k_tlb_op.write
  pop rax
  ret

;
; k_random - Random's value now: the TLB's last entry down to Wired, one step a cycle (section 4);
; Wired at or above the last: that.
;   out: eax.  clobbers rax, rcx, rdx
;
k_random:
  mov ecx, [K(tlbn)]
  push rcx
  xor edx, edx
  sub ecx, [C0(R4K_C0_WIRED)]                     ; the period
  jle .top
  lea rax, [r15 - 1]                              ; the instruction's t (handlers only)
  sub rax, [C(random_epoch)]
  div rcx
.top:
  pop rax
  not edx                                         ; (entries - 1 - the step)
  add eax, edx
  ret

; ════════════════════════════════════════════════════════════════════════════════════════════════
;  CP0 registers (section 6)
; ════════════════════════════════════════════════════════════════════════════════════════════════

;
; k_cp0_read - ecx = the register; out rax = its 64-bit value (0: this CPU can't read it).
;   clobbers rax, rcx, rdx
;
k_cp0_read:
  xor eax, eax
  mov rdx, [K(c0r)]
  bt rdx, rcx
  jnc .ret
  cmp ecx, R4K_C0_COUNT
  je .count
  cmp ecx, R4K_C0_RANDOM
  je .random
  mov rax, [C(cp0) + rcx*8]
.ret:
  ret
.random:
  call k_random
  mov ecx, [K(ixsh)]
  shl eax, cl
  ret
.count:                                           ; at the instruction's t = r15 - 1, or on the
  mov rcx, [C(count_src)]                         ; system's clock (r4k.inc section 6)
  lea rax, [r15 - 1]
  test rcx, rcx
  jz .cnow
  mov rax, [rcx]
.cnow:
  sub rax, [C(count_base)]
  mov eax, eax
  jrcxz .ret
  mov [C(count_known)], eax                       ; (the guest knows it: Compare's write)
  ret

;
; k_cp0_write - ecx = the register, rdx = the value (MTC0: already sign-extended from 32 bits, but
; on the R10000): the bits that the CPU lets software write (r4k_t.c0w), and what follows from them.
;   clobbers rax, rcx, rdx, r8-r11
;
k_cp0_write:
  mov r8, [C(c0w) + rcx*8]
  test r8, r8
  jz .ret
  mov r9, rdx                                     ; (the value)
  mov rax, [C(cp0) + rcx*8]                       ; ... the old one
  and rdx, r8
  andn r8, r8, rax
  or rdx, r8
  mov [C(cp0) + rcx*8], rdx
  sub ecx, R4K_C0_WIRED
  jz .wired
  sub ecx, R4K_C0_COUNT - R4K_C0_WIRED
  jz .count
  dec ecx
  jz .entryhi
  dec ecx
  jz .compare
  dec ecx
  jz .status
  dec ecx
  jz k_intreq                                     ; (Cause)
  sub ecx, R4K_C0_CONFIG - R4K_C0_CAUSE
  jz k_dtlb_flush                                 ; (Config: K0: kseg0's pages, cached or not: k_xlate)
.ret:
  ret
.wired:
  mov [C(random_epoch)], r15                      ; Random = the last entry
  ret
.entryhi:                                         ; the ASID changed: probe bits, fetch window
  xor eax, edx
  test eax, [K(asid)]
  jnz k_status_changed
  ret
.status:
  UNLESS_R3K k_status_changed
  and r9d, R3C_SR_PE                              ; its PE: a 1 written clears it, a 0 leaves it
  andn edx, r9d, edx
  mov [STATUS], edx
  jmp k_status_changed
.count:                                           ; (cp0's own Count: nobody reads it)
  mov eax, r9d
  mov rcx, [C(count_src)]
  test rcx, rcx
  jnz .csrc
  mov rdx, r15
  sub rdx, rax
  mov [C(count_base)], rdx
  jmp k_timer_set
.csrc:                                            ; on the system's clock: base on its value, and the
  mov rdx, [rcx]                                  ; match looked for from the value written
  sub rdx, rax
  mov [C(count_base)], rdx
  jmp k_timer_from
.compare:
  mov dword [C(timer_ip)], 0                      ; the write clears the timer interrupt
  call k_cause_ip
  mov rcx, [C(count_src)]
  test rcx, rcx
  jnz .cmpsrc
  call k_timer_set
  jmp k_intreq
.cmpsrc:                                          ; on the system's clock: looked for from Count now, but
  mov rcx, [rcx]                                  ; a value that Count has passed since the guest last
  sub rcx, [C(count_base)]                        ; knew it, from there: the next look finds it (r4k.inc
  mov edx, [C(count_known)]                       ; section 6)
  mov eax, [C0(R4K_C0_COMPARE)]
  mov r8d, ecx
  sub eax, edx                                    ; how far the value is ahead of what the guest knows,
  sub r8d, edx                                    ; and how far Count is
  dec eax                                         ; (0, at it: not until Count comes round)
  cmp eax, r8d
  cmovb ecx, edx
  mov [C(count_seen)], ecx
  jmp k_intreq
%if R4K_C0_ENTRYHI != R4K_C0_COUNT + 1 || R4K_C0_COMPARE != R4K_C0_COUNT + 2 || R4K_C0_STATUS != R4K_C0_COUNT + 3 || R4K_C0_CAUSE != R4K_C0_COUNT + 4
  %error "k_cp0_write's order"
%endif

; ════════════════════════════════════════════════════════════════════════════════════════════════
;  State derived from Status and Cause
; ════════════════════════════════════════════════════════════════════════════════════════════════

;
; k_status_changed - Status (or the ASID) changed: the mode, its address width, whether 64-bit
; operations are allowed, the D-TLB cache's probe bits, the fetch window, the interrupt request.
;   clobbers rax, rcx, rdx
;   (2026-12-29) Each CPU's kernel mode has a straight way, some 33 instructions: the shortest
; system call of IRIX comes by five times, a `brk` 26 times.  One way for all, with a choice at
; every step, was 58 and seven bytes shorter, and 2% of the R4400 Onyx's system calls
; (docs/tuning.md "Choices between the CPUs").
;
k_status_changed:
  push rbx
  mov eax, [STATUS]
  UNLESS_R3K .r4
  ; the R3000: KUc, and 64-bit operations are the decoder's to refuse; its caches isolated: every access
  ; takes the slow way, to their entries (r3kcache.asm), out of the interpreter's own table, which no
  ; block is entered from
  mov ebx, 1 << 24 | 1                            ; (kernel)
  mov ecx, [C0(R4K_C0_ENTRYHI)]
  and ecx, R3C_TLB_ASID
  mov edx, R3C_SR_ISC
  and edx, eax
  test al, R3C_SR_KUC
  jz .mode
  mov ebx, 1 << 24 | 2 << 16                      ; (user)
  or ecx, R4K_DPROBE_USER
  jmp .mode
  ; the two others: what is seldom, and user mode
.notk:                                            ; supervisor (1) or user (2, and 3 as user)
  mov ecx, eax
  shr ecx, R4K_SR_KSU_SHIFT + 1
  and ecx, 1
  inc ecx
  mov edx, eax                                    ; xmode: SX (bit 6) for supervisor, UX (5) user; and
  shl edx, cl                                     ; x64ok
  shr edx, 7
  and edx, 1
  imul ebx, edx, 1 << 24 | 1 << 8
  xor edx, 1
  shl edx, cl
  shl ecx, 16
  or ebx, ecx
  movzx ecx, byte [C0(R4K_C0_ENTRYHI)]
  shl ecx, 4
  or ecx, R4K_DPROBE_USER
  bt ebx, 16
  jc .super
  UNLESS_R10K .wtest
  shr eax, 31                                     ; the R10000: in user mode MIPS IV only with XX
  mov [C(x4ok)], al
  jmp .wtest
.super:
  push R4K_DTLB_NOPROBE
  pop rcx
  IF_R10K .s10
  jmp .wtest
.erl:
  push R4K_DTLB_NOPROBE
  pop rcx
  jmp .k10
.flush:
  push rcx
  call k_dtlb_flush
  pop rcx
  jmp .wide
.slow:
  push R4K_DTLB_NOPROBE
  pop rcx
  xor eax, eax
  xor ebx, ebx
  jmp .im
  ; ... and kernel mode
.r4:
  movzx ecx, byte [C0(R4K_C0_ENTRYHI)]
  shl ecx, 4
  test al, R4K_SR_EXL | R4K_SR_ERL                ; EXL or ERL: kernel
  jnz .krn
  test al, R4K_SR_KSU
  jnz .notk
.krn:
  movzx edx, al
  shr edx, 7
  xor edx, 1                                      ; edx = the bits of dtlb_wide that would be wrong now: no KX
  mov ebx, 1 << 24 | 1 << 8 | 1
  sub bh, dl
  test al, R4K_SR_ERL
  jnz .erl
.k10:
  UNLESS_R10K .wtest
  add bh, dl                                      ; the R10000's kernel addresses are 64 bits wide without
  add bh, dl                                      ; KX too, and it opens spaces (r10k.inc 4): 1 with it, 2
.s10:                                             ; without, another mode
  mov byte [C(x4ok)], 1
  not eax                                         ; its kernel and supervisor modes: the user's space is
  shr eax, 1                                      ; 2^31 bytes without UX, and there is no supervisor's
  and eax, 0x30                                   ; without SX (dtlb_wide's bits 4 and 5: k_xlate)
  or edx, eax
.wtest:
  ; (2026-12-19) the mode's addresses are 32 bits wide, and the data translation cache has wider ones
  ; of this mode: everything goes (r4k_t.dtlb_wide)
  test [C(dtlb_wide)], dl
  jnz .flush
.wide:
  mov edx, [C(cmode)]
  ; ebx = the mode bytes, as stored: kernel | xmode << 8 | mode << 16 | x64ok << 24; ecx = dprobe: the
  ; ASID where the keys have it | 8 in user mode, or NOPROBE while ERL is set or in supervisor mode
  ; (which no system here uses: the key has no bit for it); edx: not 0: every access takes the slow way
.mode:
  mov eax, [C(kernel)]
  mov [C(kernel)], ebx
  cmp eax, ebx
  je .same
  mov qword [C(win_va)], 1                        ; the mode changed: the window is checked again
  cmp byte [C(late_any)], 0
  je .same
  call k_late_end
.same:
  ; kseg0/kseg1 inline in kernel mode, and RAM in place, unless every access goes the slow way
  mov rax, [C(ram_size)]
  test edx, edx
  jnz .slow
.im:
  mov [C(dx_inline)], bl
  mov [C(ram_fast)], rax
  mov rdx, [C(dprobe)]
  cmp rcx, rdx
  je .pd
  mov [C(dprobe)], rcx
  xor edx, ecx                                    ; (2026-12-25) more than user or kernel mode?  Then the
  test edx, ~R4K_DPROBE_USER                      ; regions look at their pages again
  jz .asid
  call k_ko_gen
.asid:
  mov qword [C(win_va)], 1                        ; (an ASID change: the window's page may differ)
  lea rcx, [rsp + 16]                             ; (2026-11-25) and no RET to a call made before
  mov [C(rs_floor)], rcx                          ; it (r4kjit.asm t_end_ret): another address space
                                                  ; or mode may have the same return pc in another
                                                  ; page (the caller's rsp: the return address, rbx)
.pd:
  pop rbx
  ; fall through
;
; k_intreq - int_req = IE && !EXL && !ERL (the R3000: IEc) && (Cause.IP & Status.IM).
;   clobbers rax, rcx
;
k_intreq:
  mov eax, [STATUS]
  mov ecx, [CAUSE]
  and ecx, eax
  test ch, ch                                     ; (IP, IM: bits 15:8)
  jnz .some
  mov [C(int_req)], ch
  ret
.some:
  and eax, [K(ien)]
  dec eax
  setz [C(int_req)]
  ret
%if R4K_SR_IM != 0xff00 || R4K_SR_IE != 1
  %error "k_intreq"
%endif

;
; k_cause_ip - Cause.IP7:2 from the interrupt pins, and the timer's or the R3010's (r4k.inc section
; 6; fp_irq is timer_ip).
;   clobbers rax, rcx
;
k_cause_ip:
  mov ecx, [C(int_pins)]
  and ecx, 0x3f
  shl ecx, 10                                     ; pins 5:0 → IP7:2 (bits 15:10)
  cmp dword [C(timer_on)], 0
  je .pins
  and ecx, ~R4K_CAUSE_IP7                         ; IP7 is the timer's
.pins:
  or ecx, [C(timer_ip)]
  mov eax, [CAUSE]
  and eax, ~0xfc00
  or eax, ecx
  mov [CAUSE], rax
  ret

;
; k_timer_set - timer_at = the check at which Count next equals Compare (never, if the timer is
; off), r4k.inc section 6.  From a handler (a write to Count or Compare, Count on now): r15 already
; counts the instruction, so r15 is the next instruction's t, and Count equal to Compare there
; fires there.  k_timer_set_reset: at a run boundary (reset, a poke, a switch to or from the
; system's clock), where equal now is not a match.
;   clobbers rax, rcx
;
k_timer_set:
  or rax, -1
  cmp dword [C(timer_on)], 0
  je k_timer_store
  mov rcx, r15
  sub rcx, [C(count_base)]                        ; Count at t = r15 (low 32 bits)
  mov eax, [C0(R4K_C0_COMPARE)]
  sub eax, ecx                                    ; cycles until they are equal, mod 2^32
  add rax, r15
k_timer_store:
  mov [C(timer_at)], rax
  ret
k_timer_set_reset:
  or rax, -1
  cmp dword [C(timer_on)], 0
  je k_timer_store
  mov rcx, [C(count_src)]
  test rcx, rcx
  jnz k_timer_seen
  call k_timer_set
  cmp rax, r15
  jne .ret
  inc dword [C(timer_at) + 4]                     ; equal now: the next time round, 2^32 cycles later
.ret:
  ret
k_timer_seen:                                     ; Count on the system's clock: the match looked
  mov rax, [rcx]                                  ; for from Count now (count_seen) at the next
  sub rax, [C(count_base)]                        ; runs' starts (k_timer_src); timer_at never
k_timer_from:                                     ; (from eax, which the guest knows)
  mov [C(count_seen)], eax
  mov [C(count_known)], eax
  or rax, -1
  jmp k_timer_store

;
; k_timer_src - at a run's start, while Count is on the system's clock (count_src): Count having
; reached Compare since the last look (count_seen) latches the timer interrupt, as k_timer_fire
; does (r4k.inc section 6); equal at the last look isn't a match until Count comes round again.
; count_known, the Count that the guest knows, gets to a match's, and stays near (R4K_KNOWN).
;   clobbers rax, rcx, rdx, r8
;
k_timer_src:
  cmp dword [C(timer_on)], 0
  je .out
  mov rcx, [C(count_src)]
  mov rax, [rcx]
  sub rax, [C(count_base)]                        ; Count now (eax)
  mov ecx, [C(count_seen)]
  mov [C(count_seen)], eax
  mov r8d, eax
  sub r8d, [C(count_known)]
  cmp r8d, R4K_KNOWN
  jbe .known
  lea edx, [rax - R4K_KNOWN]
  mov [C(count_known)], edx
.known:
  mov edx, [C0(R4K_C0_COMPARE)]
  mov r8d, edx
  sub eax, ecx                                    ; how far it has moved since the last look
  sub edx, ecx                                    ; how far Compare was ahead of it then
  jz .out
  cmp edx, eax
  ja .out
  mov ecx, r8d                                    ; a match: the guest knows that Count was there,
  sub ecx, [C(count_known)]                       ; unless it knows a later one already
  cmp ecx, R4K_KNOWN
  ja k_timer_fire.ip
  mov [C(count_known)], r8d
  jmp k_timer_fire.ip
.out:
  ret

;
; k_timer_fire - Count has reached Compare (now >= timer_at): latch the timer interrupt, and the
; next match is 2^32 cycles later.
;   clobbers rax, rcx
;
k_timer_fire:
  inc dword [C(timer_at) + 4]
.ip:
  mov dword [C(timer_ip)], R4K_CAUSE_IP7
  call k_cause_ip
  jmp k_intreq

; ════════════════════════════════════════════════════════════════════════════════════════════════
;  CACHE (section 7): the R4000's; the R10000's is in r10k/r10kcache.asm, and the R3000 has none
; ════════════════════════════════════════════════════════════════════════════════════════════════

;
; k_cache - one CACHE operation.
;   in:  r8 = va, edx = the operation (bits 4:2 the code, 1:0 the cache: 0 I, 1 D, 2 SI, 3 SD)
;   out: eax = 0, or an exception request (TLB refill or invalid, address error); rcx = pa
;   clobbers rax, rdx, r9, r10, r11
;
k_cache:
  IF_R10K k_cache10
  push rbx
  mov ebx, edx
  xor edx, edx                                    ; translated as a load: never Mod
  call k_xlate
  test eax, eax
  jnz .out
  push rcx
  mov edx, ebx                                    ; Index Load Tag (1), Index Store Tag (2); every other
  shr edx, 2                                      ; code: nothing more
  dec edx
  cmp edx, 1
  ja .done
  ; the line: primaries by the va's low bits, the secondary by the pa's
  test bl, 2
  jnz .sec
  mov r9, [C(tag_i)]
  mov r10d, [C(size_i)]
  mov ecx, 5                                      ; (the primaries' line sizes are software's: Config.IB,
  test bl, 1                                      ; bit 5, and DB, bit 4: 16 << bit)
  jz .i
  mov r9, [C(tag_d)]
  mov r10d, [C(size_d)]
  dec ecx
.i:
  xor r11d, r11d
  bt [C0(R4K_C0_CONFIG)], ecx
  adc r11d, 1
  shl r11d, 4
  mov eax, r8d
  jmp .line
.sec:
  mov r9, [C(tag_s)]
  mov r10d, [C(size_s)]
  mov r11d, [C(line_s)]
  mov eax, ecx
.line:
  test r9, r9
  jz .done
  dec r10d
  js .done                                        ; (no such cache)
  and eax, r10d                                   ; offset in the cache
  xor edx, edx
  div r11d                                        ; eax = the line
  lea r9, [r9 + rax*4]                            ; its tag
  test bl, 8
  jnz .store
  ; Index Load Tag: TagLo = the tag (primary: P = the even parity of bits 31:6), TagHi = 0,
  ; ECC = 0
  mov ecx, [r9]
  xor edx, edx
  mov [C0(R4K_C0_TAGHI)], rdx
  mov [C0(R4K_C0_ECC)], rdx
  test bl, 2
  jnz .lsec
  mov edx, ecx
  shr edx, 6
  popcnt edx, edx
  and edx, 1
  or ecx, edx
  mov [C0(R4K_C0_TAGLO)], rcx
  jmp .done
.lsec:
  mov [C0(R4K_C0_TAGLO)], rcx
  cmp dword [C(cmode)], 0                         ; cache mode, the secondary: ECC = the addressed
  je .done                                        ; doubleword's check bits (r4kcache.asm)
  call k_cache_ilt_s
  jmp .done
.store:                                           ; Index Store Tag: TagLo, masked
  mov ecx, [C0(R4K_C0_TAGLO)]
  test bl, 2
  jnz .ssec
  and ecx, ~0x3f
  jmp .sput
.ssec:                                            ; the secondary: its tag ECC is computed
  call k_stag_ecc
.sput:
  mov [r9], ecx
.done:
  xor eax, eax
  pop rcx
.out:
  pop rbx
  ret

;
; k_stag_ecc - a secondary tag as Index Store Tag writes it: ecx = TagLo -> ecx with bits 6:0 its
; 7-bit ECC (r4k.inc 7).  The manual (page 123: "Parity and ECC are computed by the store
; operation"; page 443) has the hardware generate it, and the IP17 ide's sc_tag_ecc_calc wants
; exactly that (path 1, 0xa010d7b0).  The code is figure 16-4's: over d[18:0] = STag (TagLo
; 31:13), d[21:19] = PIdx (TagLo 9:7), d[24:22] = the state (TagLo 12:10), ECC bit i = the parity
; of d & stag_ecc_mask[i].  (ide's own software code, sub_A010A91C / sub_A010A96C, is the same.)
;   clobbers rdx, r8, r10, r11
;
k_stag_ecc:
  mov edx, ecx
  shr edx, 13
  mov r8d, ecx
  shr r8d, 7
  and r8d, 7
  shl r8d, 19
  or edx, r8d
  mov r8d, ecx
  shr r8d, 10
  and r8d, 7
  shl r8d, 22
  or edx, r8d                                     ; d
  and ecx, ~0x7f
  lea r10, [stag_ecc_mask]
  xor r11d, r11d
.bit:
  mov r8d, [r10 + r11*4]
  and r8d, edx
  popcnt r8d, r8d
  and r8d, 1
  shlx r8d, r8d, r11d
  or ecx, r8d
  inc r11d
  cmp r11d, 7
  jb .bit
  ret

[section .rdata]
align 4
stag_ecc_mask:
  dd 0x1ff1111, 0x045222f, 0x10a40ff, 0x09184f0, 0x0620f42, 0x114ff04, 0x0a8f888
__SECT__
