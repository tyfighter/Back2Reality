;
; r4kcache.asm - the R4000 core's cache mode: an R4400SC's primary and secondary caches with data
; (r4k.inc section 7, "Cache mode")
;
; ════════════════════════════════════════════════════════════════════════════════════════════════
;  Normally the caches are tag arrays only and memory is read and written in place.  While a boot
;  PROM and its standalone programs run, the system turns cache mode on, and the caches hold data
;  the way the IP17 PROM's cache tests and the IRIX 6.2 diagnostics (ide.IP17's cpu 4 and 5 and
;  path 1-41, read 2026-11-14) expect of an R4400SC.  Manual pages are the R4000 User's Manual's
;  (PDF pages); ide's addresses are where its tests check each rule.
;
;  The arrays (the system's, r4k_t): tag_i / tag_d / tag_s (TagLo format), data_i / data_d /
;  data_s (host-native words, as RAM), cm_w (a byte per D line: W), cm_par_i / cm_par_d (a byte per
;  doubleword: its parity syndrome, bit k for guest byte k), cm_ecc_s (a byte per secondary
;  doubleword: its check bits XOR the data's code).
;
;  Primary D (16 KiB, Config.DB lines): direct mapped, indexed by va mod size, PTag = pa[35:12]
;  in TagLo 31:8, PState 7:6 (0 I, 2 CE, 3 DE).  W ("written since filled") decides writebacks, not
;  the state (pages 280-281).  Primary I: tags and data for Fill and Hit Writeback; instruction
;  fetches don't go through it.  Secondary (1 MiB, line_s bytes): direct mapped by pa, STag =
;  pa[35:17] in 31:13, SState 12:10 (0 I, 4 CE, 5 DE), PIdx 9:7 = va[14:12] of the primary copy,
;  ECC 6:0 computed whenever a tag is written (k_stag_ecc).  A hit is a valid state and a matching
;  tag; invalidating changes only the state (ide's S_HitInval wants the tag kept, 0xa011898c).
;
;  The primary sub-blocks of a secondary line: for each primary line's worth c of it, the line at
;  index ((PIdx << 12) | c.pa[11:0]) mod size whose state is valid and whose PTag is c.pa's
;  (A-44/45).
;
;  Writebacks:
;    p_wb   a primary D line with W goes to the secondary's data (pages 511, A-43) and makes the
;           secondary line DE (GUESS for a CE one).  A secondary line not holding it: to memory
;           (GUESS; ide's paths 10 and 18 invalidate only the secondary's tags).
;    s_wb   a secondary line ("rule M"): its data with its W sub-blocks laid over it, to memory
;           only; its own data stays as it was (ide's S_HitWrite wants memory X+3 and the
;           secondary's data X, 0xa01192ec).
;  Cached accesses (k_cache_ld / k_cache_st):
;    primary hit: the data (a store to a CE line makes it and its secondary line DE, page 290).
;    primary miss: the victim's writeback (p_wb) if W; then the secondary: a hit fills the primary
;    from the secondary's data, PState = its state, W = 0 (page 287; ide's CEtoDE 0xa0117cd8); a
;    miss writes back a DE victim (s_wb), invalidates the victim's sub-blocks, fills from memory
;    (CE; DE for a store, page 293), PIdx = va[14:12].  A clean victim isn't written (ide's
;    WMM_I_CE, 0xa011bd20).  Every store sets W.
;  Uncached accesses: memory only, never snooped (r4k.asm's k_ld_dev / k_st_dev).
;  CACHE (k_cache_op; the tag operations are r4kmmu.asm's k_cache):
;    D  0 Index Writeback Invalidate (p_wb, then I), 3 Create Dirty Exclusive (a missed victim
;       written back; PTag = pa, DE, the data and W untouched: GUESS for W), 4 Hit Invalidate,
;       5 Hit Writeback Invalidate, 6 Hit Writeback (state and W kept, A-46).
;    I  0 Index Invalidate, 4 Hit Invalidate, 5 Fill (from the secondary's data at pa's index,
;       valid or not: A-46), 6 Hit Writeback (to the secondary's data, A-43; memory when the
;       secondary doesn't hold the line, GUESS).
;    SD 0 Index Writeback Invalidate (s_wb if DE; the line and its sub-blocks I), 3 Create Dirty
;       Exclusive (a hit drops the sub-blocks without writeback, a miss writes back a DE victim;
;       STag = pa, DE, PIdx = va[14:12]), 4 Hit Invalidate, 5 Hit Writeback Invalidate, 6 Hit
;       Writeback (s_wb; the state kept, A-46, not page 289), 7 Hit Set Virtual (PIdx).  Codes 3-7
;       set Status.CH on a hit and clear it on a miss (page 138); nothing else touches CH.  SI is
;       the same unified cache (GUESS).
;  Parity and ECC (cpu 4 and 5; manual pages 145, 279-280, 445, 456, A-44..46):
;    With Status.CE, a store puts the ECC register's bits in place of the computed parity of the
;    bytes it writes; Fill I does so for the addressed doubleword; a writeback into the secondary
;    (p_wb from D Index / Hit Writeback (Invalidate), I Hit Writeback) puts ECC & 0xff into the
;    addressed doubleword's check bits.  Index Load Tag SD returns that doubleword's check bits in
;    the ECC register (k_cache_ilt_s).  While Status.DE and ERL are clear, a load of a doubleword
;    with bad parity, a refill of the primary from a secondary doubleword with bad check bits, and
;    a Hit Writeback I of a line with bad parity take the Cache Error exception (r4k.asm
;    k_cache_err; CacheErr ER / EC / ED, SIdx = pa[21:3], PIdx = va[14:12]).  Stores don't (GUESS:
;    CacheErr.EI's store-miss refill isn't modelled).  A fill or an invalidation clears a line's
;    syndromes.
;  Instruction fetches read memory, except where the secondary holds the line: there its data
;  (k_cm_page_view and k_cm_word, for r4kdec.asm's k_page and r4k.asm's h_stale), so code that a
;  loader wrote with cached stores and wrote back only to the secondary runs as on the hardware,
;  whose I-cache refills from the secondary.  Every secondary tag write marks the decoded words
;  of the line it held and the line it now holds stale.
;  Turning cache mode off (r4k_cache_mode) writes the W lines back and then the DE secondary lines
;  (s_wb), so memory holds everything.
; ════════════════════════════════════════════════════════════════════════════════════════════════
;

%include "r4k.inc"
%include "short.inc"                              ; (sys/: shorter instructions)

default rel
bits 64

global r4k_cache_mode, k_cache_ld, k_cache_st, k_cache_op, k_cache_ilt_s, k_cm_page_view, k_cm_word
extern k_status_changed, k_stag_ecc, k_cache_err, k_core
extern k_cache_mode10                             ; (r10kcache.asm)

%define C(x) rbp + r4k_t. %+ x
%define C0(n) rbp + r4k_t.cp0 + 8*(n)

PS_MASK   equ 0xc0
PS_CE     equ 2 << 6
PS_DE     equ 3 << 6
SS_MASK   equ 7 << 10
SS_CE     equ 4 << 10
SS_DE     equ 5 << 10
PIDX_MASK equ 7 << 7
CE_ER     equ 1 << 31                             ; CacheErr: a data reference
CE_EC     equ 1 << 30                             ; the secondary
CE_ED     equ 1 << 29                             ; in the data field

section .bss
alignb 64
merge_buf: resb 512                               ; s_wb's merged line (line_s <= 512)
page_view: resb 4096                              ; k_cm_page_view's page

section .text

; dline: ecx = the D-cache line's bytes (16 << Config.DB); iline likewise with IB
%macro DLINE 0
  mov ecx, [C0(R4K_C0_CONFIG)]
  shr ecx, 4
  and ecx, 1
  push rax
  mov eax, 16
  shl eax, cl
  mov ecx, eax
  pop rax
%endmacro
%macro ILINE 0
  mov ecx, [C0(R4K_C0_CONFIG)]
  shr ecx, 5
  and ecx, 1
  push rax
  mov eax, 16
  shl eax, cl
  mov ecx, eax
  pop rax
%endmacro

; ── stale decoded words (instruction fetches see the secondary: above) ─────────────────────────

; stale_range(rax = pa, edi = bytes, a multiple of 4): every decoded word in the range is marked
; stale.  Keeps everything but the flags.
stale_range:
  push rax
  push rcx
  push rdx
  push rdi
  push r8
  push r9
  mov r9, rax
.page:
  test edi, edi
  jz .out
  cmp r9, [C(ram_size)]
  jae .out
  mov rax, r9
  shr rax, 12
  mov r8d, 4096                                   ; bytes to the page's end
  mov edx, r9d
  and edx, 0xfff
  sub r8d, edx
  cmp r8d, edi
  jbe .part
  mov r8d, edi
.part:
  sub edi, r8d
  mov rcx, [C(pg_code)]
  cmp byte [rcx + rax], 0
  je .next
  mov rcx, [C(pg_pages)]
  mov rax, [rcx + rax*8]
  mov ecx, r9d
  and ecx, 0xffc
  mov edx, r8d
.st:
  mov byte [rax + R4K_PG_REC + rcx*2], R4K_OP_STALE
  add ecx, 4
  sub edx, 4
  ja .st
.next:
  add r9, r8
  jmp .page
.out:
  pop r9
  pop r8
  pop rdi
  pop rdx
  pop rcx
  pop rax
  ret

; mem_put_line(rax = pa, rsi = data, edi = bytes): copy to RAM (if it is RAM) and mark the decoded
; words stale.  Keeps everything but rcx and the flags.
mem_put_line:
  cmp rax, [C(ram_size)]
  jae .done
  push rdi
  push rsi
  push rax
  mov rcx, [C(ram)]
  lea rdi, [rcx + rax]
  mov ecx, [rsp + 16]
  rep movsb
  pop rax
  pop rsi
  pop rdi
  call stale_range
.done:
  ret

; ── the primary D-cache ─────────────────────────────────────────────────────────────────────────

;
; d_line - the D-cache line for (va r8, pa r10): r11 = its index, rsi = its data, edi = line
; bytes; ZF set on a hit (valid, PTag equal).  Clobbers rax, rcx, rdx.
;
d_line:
  DLINE
  mov edi, ecx
  mov eax, r8d
  mov edx, [C(size_d)]
  dec edx
  and eax, edx                                    ; va's offset in the cache
  xor edx, edx
  div edi
  mov r11d, eax                                   ; the index
  imul eax, edi
  mov rsi, [C(data_d)]
  add rsi, rax                                    ; the line's data
  mov rcx, [C(tag_d)]
  mov eax, [rcx + r11*4]
  test eax, PS_MASK
  jz .miss
  mov rdx, r10
  shr rdx, 4
  and edx, 0xffffff00
  and eax, 0xffffff00
  cmp eax, edx                                    ; (ZF: the hit)
  ret
.miss:
  or eax, 1                                       ; (ZF clear)
  ret

; d_line_pa: rax = the pa of D line r11 (edi bytes), from its tag.  Clobbers rcx.
d_line_pa:
  mov rcx, [C(tag_d)]
  mov eax, [rcx + r11*4]
  shr eax, 8                                      ; pa[35:12]
  shl rax, 12
  mov ecx, r11d
  imul ecx, edi
  and ecx, 0xfff                                  ; the line's offset in its page
  or rax, rcx
  ret

; d_clear: D line r11 (edi bytes) has no W and no bad parity.  Keeps everything.
d_clear:
  push rax
  push rcx
  push rdx
  mov rax, [C(cm_w)]
  mov byte [rax + r11], 0
  mov eax, r11d
  imul eax, edi
  shr eax, 3                                      ; its first doubleword
  mov rcx, [C(cm_par_d)]
  add rcx, rax
  mov edx, edi
  shr edx, 3
.z:
  mov byte [rcx], 0
  inc rcx
  dec edx
  jnz .z
  pop rdx
  pop rcx
  pop rax
  ret

; d_inval: D line r11 (edi bytes) becomes invalid (its tag kept) with no W and no bad parity.
; Keeps everything.
d_inval:
  push rcx
  mov rcx, [C(tag_d)]
  and dword [rcx + r11*4], ~PS_MASK
  pop rcx
  jmp d_clear

;
; p_wb - the writeback of D line r11 (edi bytes, data rsi) if it is valid with W, into the
; secondary's data, or memory when the secondary doesn't hold it (above).  r9 = the addressed
; doubleword's pa, or -1: with Status.CE it gets ECC & 0xff in its check bits.  W isn't changed.
; Keeps everything.
;
p_wb:
  push rax
  push rcx
  push rdx
  push r10
  push r12
  push r13
  mov rcx, [C(tag_d)]
  test dword [rcx + r11*4], PS_MASK
  jz .out
  mov rcx, [C(cm_w)]
  cmp byte [rcx + r11], 0
  je .out
  call d_line_pa
  mov r10, rax                                    ; the line's pa
  call s_line                                     ; rax = its data, ecx = its index, edx = tag
  jnz .mem
  mov r12d, ecx
  mov r13d, edx
  mov ecx, [C(line_s)]
  dec ecx
  and ecx, r10d                                   ; the offset in the secondary line
  push rsi
  push rdi
  add rax, rcx
  mov ecx, edi
  mov rdi, rax
  rep movsb
  pop rdi
  pop rsi
  ; the doublewords' check bits: good, or ECC & 0xff for the addressed one with Status.CE
  mov ecx, [C(size_s)]
  dec ecx
  and ecx, r10d
  shr ecx, 3                                      ; the first doubleword's index
  mov rax, [C(cm_ecc_s)]
  add rax, rcx
  mov edx, edi
  shr edx, 3
.ecc:
  mov byte [rax], 0
  inc rax
  dec edx
  jnz .ecc
  test dword [C0(R4K_C0_STATUS)], R4K_SR_CE
  jz .noce
  cmp r9, -1
  je .noce
  mov rax, r9
  sub rax, r10
  cmp rax, rdi
  jae .noce                                       ; (not in this line)
  mov ecx, [C(size_s)]
  dec ecx
  and ecx, r9d
  shr ecx, 3
  mov rax, [C(cm_ecc_s)]
  mov edx, [C0(R4K_C0_ECC)]
  mov [rax + rcx], dl
.noce:
  mov edx, r13d                                   ; the secondary line is dirty now (s_settag:
  and edx, ~SS_MASK                               ; its data changed for the fetch view too)
  or edx, SS_DE
  mov ecx, r12d
  call s_settag
  jmp .out
.mem:
  mov rax, r10
  call mem_put_line
.out:
  pop r13
  pop r12
  pop r10
  pop rdx
  pop rcx
  pop rax
  ret

; ── the secondary ───────────────────────────────────────────────────────────────────────────────

;
; s_line - the secondary line for pa r10: ecx = its index, rax = its data, edx = its tag; ZF set
; on a hit (valid and the tag matches).  Keeps everything else.
;
s_line:
  push r9
  push r11
  mov ecx, r10d
  mov edx, [C(size_s)]
  dec edx
  and ecx, edx                                    ; pa mod size
  tzcnt r9d, [C(line_s)]
  shrx ecx, ecx, r9d                              ; the index
  shlx eax, ecx, r9d
  add rax, [C(data_s)]
  mov rdx, [C(tag_s)]
  mov edx, [rdx + rcx*4]
  test edx, SS_MASK
  jz .miss
  mov r11, r10
  shr r11, 4
  and r11d, 0xffffe000
  mov r9d, edx
  and r9d, 0xffffe000
  cmp r9d, r11d                                   ; (ZF: the hit)
  pop r11
  pop r9
  ret
.miss:
  or r9d, 1                                       ; (ZF clear)
  pop r11
  pop r9
  ret

; s_line_pa: rax = the pa of secondary line ecx, from its tag edx.  Keeps everything else.
s_line_pa:
  push rcx
  push r9
  tzcnt r9d, [C(line_s)]
  shlx ecx, ecx, r9d                              ; the line's offset in the cache
  and ecx, 0x1ffff                                ; (pa[16:0]: below the tag)
  mov eax, edx
  and eax, 0xffffe000
  shl rax, 4                                      ; pa[35:17]
  or rax, rcx
  pop r9
  pop rcx
  ret

;
; s_settag - secondary line ecx gets tag edx with its ECC computed (k_stag_ecc).  The decoded
; words of the line it held and of the line it now holds are marked stale (the fetch view).
; Keeps everything.
;
s_settag:
  push rax
  push rcx
  push rdx
  push rdi
  push r8
  push r9
  push r10
  push r11
  mov r9d, ecx                                    ; the index
  mov edi, [C(line_s)]
  mov rax, [C(tag_s)]
  mov eax, [rax + r9*4]
  test eax, SS_MASK
  jz .noold
  push rdx
  mov edx, eax
  call s_line_pa
  call stale_range                                ; the line it held
  pop rdx
.noold:
  mov ecx, edx
  call k_stag_ecc                                 ; ecx = the tag with its ECC (clobbers rdx,
  mov rax, [C(tag_s)]                             ; r8, r10, r11)
  mov [rax + r9*4], ecx
  test ecx, SS_MASK
  jz .out
  mov edx, ecx
  mov ecx, r9d
  call s_line_pa
  call stale_range                                ; the line it holds now
.out:
  pop r11
  pop r10
  pop r9
  pop r8
  pop rdi
  pop rdx
  pop rcx
  pop rax
  ret

; s_ecc_clear: secondary line ecx's doublewords all have good check bits.  Keeps everything.
s_ecc_clear:
  push rax
  push rcx
  push rdx
  mov edx, [C(line_s)]
  imul ecx, edx
  shr ecx, 3
  mov rax, [C(cm_ecc_s)]
  add rax, rcx
  shr edx, 3
.z:
  mov byte [rax], 0
  inc rax
  dec edx
  jnz .z
  pop rdx
  pop rcx
  pop rax
  ret

;
; sub_d - the primary D sub-block of secondary line (tag edx) holding the chunk at pa rax: r11 =
; its index, rsi = its data, edi = line bytes; ZF set when it holds that chunk (valid, PTag
; equal).  Clobbers rcx (keeps rax, rdx).
;
sub_d:
  push rax
  push rdx
  DLINE
  mov edi, ecx
  mov ecx, edx
  and ecx, PIDX_MASK
  shl ecx, 12 - 7                                 ; PIdx << 12
  mov edx, eax
  and edx, 0xfff
  or ecx, edx
  mov edx, [C(size_d)]
  dec edx
  and ecx, edx
  mov eax, ecx
  xor edx, edx
  div edi
  mov r11d, eax
  imul eax, edi
  mov rsi, [C(data_d)]
  add rsi, rax
  pop rdx
  pop rax
  mov rcx, [C(tag_d)]
  mov ecx, [rcx + r11*4]
  test ecx, PS_MASK
  jz .no
  push rax
  shr rax, 4
  and eax, 0xffffff00
  and ecx, 0xffffff00
  cmp ecx, eax
  pop rax
  ret
.no:
  or ecx, 1
  ret

;
; s_wb - rule M: secondary line ecx (tag edx) written to memory with its W sub-blocks' data laid
; over its own; its own data is left as it was.  Keeps everything.
;
s_wb:
  push rax
  push rcx
  push rdx
  push rsi
  push rdi
  push r8
  push r9
  push r11
  push r12
  mov r12d, ecx
  call s_line_pa
  mov r8, rax                                     ; the line's pa
  mov r9d, [C(line_s)]
  mov eax, r12d                                   ; its data into the buffer
  imul eax, r9d
  mov rsi, [C(data_s)]
  add rsi, rax
  lea rdi, [merge_buf]
  mov ecx, r9d
  rep movsb
  xor eax, eax                                    ; each primary line's worth: the sub-block's
.chunk:                                           ; data if it has W
  cmp eax, r9d
  jae .write
  push rax
  add rax, r8                                     ; the chunk's pa
  call sub_d                                      ; r11, rsi, edi
  jnz .next
  mov rcx, [C(cm_w)]
  cmp byte [rcx + r11], 0
  je .next
  mov rax, [rsp]
  lea rcx, [merge_buf]
  push rdi
  lea rdi, [rcx + rax]
  mov ecx, [rsp]
  rep movsb
  pop rdi
.next:
  pop rax
  DLINE
  add eax, ecx
  jmp .chunk
.write:
  mov rax, r8
  lea rsi, [merge_buf]
  mov edi, r9d
  call mem_put_line
  pop r12
  pop r11
  pop r9
  pop r8
  pop rdi
  pop rsi
  pop rdx
  pop rcx
  pop rax
  ret

; i_par_clear: I line r11 (edi bytes) has no bad parity.  Keeps everything.
i_par_clear:
  push rax
  push rcx
  push rdx
  mov eax, r11d
  imul eax, edi
  shr eax, 3
  mov rcx, [C(cm_par_i)]
  add rcx, rax
  mov edx, edi
  shr edx, 3
.z:
  mov byte [rcx], 0
  inc rcx
  dec edx
  jnz .z
  pop rdx
  pop rcx
  pop rax
  ret

;
; s_inval_subs - secondary line ecx (tag edx): its primary sub-blocks in both caches become
; invalid, without writeback.  Keeps everything.
;
s_inval_subs:
  push rax
  push rcx
  push rdx
  push rsi
  push rdi
  push r8
  push r9
  push r11
  push r12
  mov r12d, ecx
  call s_line_pa
  mov r8, rax                                     ; the line's pa
  mov r9d, [C(line_s)]
  xor eax, eax
.dchunk:                                          ; the D sub-blocks
  cmp eax, r9d
  jae .ichunks
  push rax
  add rax, r8
  call sub_d
  jnz .dnext
  call d_inval
.dnext:
  pop rax
  DLINE
  add eax, ecx
  jmp .dchunk
.ichunks:                                         ; the I sub-blocks
  xor eax, eax
.ichunk:
  cmp eax, r9d
  jae .out
  push rax
  add rax, r8                                     ; the chunk's pa
  ILINE
  mov edi, ecx
  mov ecx, edx
  and ecx, PIDX_MASK
  shl ecx, 12 - 7
  mov r11d, eax
  and r11d, 0xfff
  or ecx, r11d
  mov r11d, [C(size_i)]
  dec r11d
  and ecx, r11d
  push rax
  push rdx
  mov eax, ecx
  xor edx, edx
  div edi
  mov r11d, eax                                   ; the I line
  pop rdx
  pop rax
  mov rcx, [C(tag_i)]
  mov ecx, [rcx + r11*4]
  test ecx, PS_MASK
  jz .inext
  mov rsi, rax
  shr rsi, 4
  and esi, 0xffffff00
  and ecx, 0xffffff00
  cmp ecx, esi
  jne .inext
  mov rcx, [C(tag_i)]
  and dword [rcx + r11*4], ~PS_MASK
  call i_par_clear
.inext:
  pop rax
  ILINE
  add eax, ecx
  jmp .ichunk
.out:
  pop r12
  pop r11
  pop r9
  pop r8
  pop rdi
  pop rsi
  pop rdx
  pop rcx
  pop rax
  ret

;
; s_fill - secondary line ecx gets pa r10's line from memory for va r8, CE (edx = 0) or DE (1):
; a DE victim is written back (s_wb), the victim's sub-blocks invalidated.  Keeps everything.
;
s_fill:
  push rax
  push rcx
  push rdx
  push rsi
  push rdi
  push r9
  mov r9d, edx                                    ; dirty
  mov rax, [C(tag_s)]
  mov edx, [rax + rcx*4]
  test edx, SS_MASK
  jz .fill
  mov eax, edx
  and eax, SS_MASK
  cmp eax, SS_DE
  jne .clean
  call s_wb
.clean:
  call s_inval_subs
.fill:
  mov edi, [C(line_s)]
  mov eax, ecx
  imul eax, edi
  mov rsi, [C(data_s)]
  add rsi, rax                                    ; the line's data
  mov eax, edi
  dec eax
  not rax
  and rax, r10                                    ; the line's pa
  push rcx
  push rdi
  cmp rax, [C(ram_size)]
  jae .nomem
  add rax, [C(ram)]
  mov ecx, edi
  mov rdi, rsi
  mov rsi, rax
  rep movsb
  jmp .copied
.nomem:
  mov ecx, edi
  mov rdi, rsi
  xor eax, eax
  rep stosb
.copied:
  pop rdi
  pop rcx
  call s_ecc_clear
  mov rdx, r10                                    ; the tag: STag, CE or DE, PIdx = va[14:12]
  shr rdx, 4
  and edx, 0xffffe000
  or edx, SS_CE
  test r9d, r9d
  jz .ce
  xor edx, SS_CE ^ SS_DE
.ce:
  mov rax, r8
  shr rax, 12
  and eax, 7
  shl eax, 7
  or edx, eax
  call s_settag
  pop r9
  pop rdi
  pop rsi
  pop rdx
  pop rcx
  pop rax
  ret

;
; s_ecc_chunk - eax = 0 if the doublewords of pa r10's primary line (edi bytes) in the secondary
; have good check bits, or while Status.DE or ERL is set; else the CacheErr value of a refill error
; (ER EC ED, SIdx = pa[21:3], PIdx = va[14:12] from r8).  Keeps everything else.
;
s_ecc_chunk:
  push rcx
  push rdx
  push rsi
  test dword [C0(R4K_C0_STATUS)], R4K_SR_DE | R4K_SR_ERL
  jnz .good
  mov eax, edi
  dec eax
  not eax
  and eax, r10d
  mov edx, [C(size_s)]
  dec edx
  and eax, edx
  shr eax, 3                                      ; the first doubleword
  mov rsi, [C(cm_ecc_s)]
  add rsi, rax
  mov ecx, edi
  shr ecx, 3
.dw:
  cmp byte [rsi], 0
  jne .bad
  inc rsi
  dec ecx
  jnz .dw
.good:
  xor eax, eax
  pop rsi
  pop rdx
  pop rcx
  ret
.bad:
  mov eax, CE_ER | CE_EC | CE_ED
  mov edx, r10d
  and edx, 0x3ffff8                               ; SIdx = pa[21:3]
  or eax, edx
  mov edx, r8d
  shr edx, 12
  and edx, 7                                      ; PIdx = va[14:12]
  or eax, edx
  pop rsi
  pop rdx
  pop rcx
  ret

;
; p_fill - D line r11 (data rsi, edi bytes) gets pa r10's chunk from secondary line ecx (tag edx,
; a hit) for va r8: PState from the secondary's state, W = 0, good parity; PIdx = va[14:12].
; Keeps everything.
;
p_fill:
  push rax
  push rcx
  push rdx
  push rsi
  push rdi
  push r9
  mov r9d, edx                                    ; the secondary's tag
  mov eax, [C(line_s)]
  dec eax
  and eax, r10d
  mov edx, edi
  dec edx
  not edx
  and eax, edx                                    ; the chunk's offset in the secondary line
  mov edx, [C(line_s)]
  imul edx, ecx
  add rax, rdx
  add rax, [C(data_s)]
  push rcx
  push rdi
  mov ecx, edi
  mov rdi, rsi
  mov rsi, rax
  rep movsb
  pop rdi
  pop rcx
  mov rsi, [rsp + 16]                             ; (the line's data again)
  call d_clear
  mov rax, r10
  shr rax, 4
  and eax, 0xffffff00
  mov edx, r9d
  and edx, SS_MASK
  cmp edx, SS_DE
  mov edx, PS_CE
  jne .ce
  mov edx, PS_DE
.ce:
  or eax, edx
  mov rdx, [C(tag_d)]
  mov [rdx + r11*4], eax
  mov eax, r8d                                    ; PIdx = va[14:12]
  shr eax, 12
  and eax, 7
  shl eax, 7
  mov edx, r9d
  and edx, PIDX_MASK
  cmp eax, edx
  je .out
  mov edx, r9d
  and edx, ~PIDX_MASK
  or edx, eax
  call s_settag
.out:
  pop r9
  pop rdi
  pop rsi
  pop rdx
  pop rcx
  pop rax
  ret

;
; d_access - the D line for a cached access to pa r10 at va r8 (edx = 1: a store), filled if it
; misses.  Out: r11 = its index, rsi = its data, edi = line bytes; eax = 0, or a CacheErr value
; (a load's refill from bad check bits: the line not filled).  Clobbers rcx, rdx, r9.
;
d_access:
  push r12
  mov r12d, edx
  call d_line
  jz .hit
  mov r9, -1
  call p_wb                                       ; the victim, if W
  call d_inval
  call s_line
  jz .shit
  mov edx, r12d                                   ; a miss: CE, or DE for a store
  call s_fill
  call s_line
.shit:
  test r12d, r12d
  jz .load
  mov eax, edx                                    ; a store: the secondary line DE
  and eax, SS_MASK
  cmp eax, SS_DE
  je .fill
  and edx, ~SS_MASK
  or edx, SS_DE
  call s_settag
  jmp .fill                                       ; (stores: no refill error, GUESS)
.load:
  call s_ecc_chunk
  test eax, eax
  jnz .out
.fill:
  call p_fill
.hit:
  xor eax, eax
.out:
  pop r12
  ret

; ── the CPU's accesses ──────────────────────────────────────────────────────────────────────────

;
; k_cache_ld - a cached load from RAM in cache mode: rcx = pa (word aligned), r9d = words (1, 2),
; r8 = va.  out: eax = the word at pa, edx = the next.  A Cache Error is taken from here (the
; load handler's return address dropped, as k_ld_dev's bus errors).
;   clobbers rax, rcx, rdx, r9-r11 (saves the rest)
;
k_cache_ld:
  push rsi
  push rdi
  push r12
  mov r10, rcx
  mov r12d, r9d
  xor edx, edx
  call d_access
  test eax, eax
  jnz .err
  test dword [C0(R4K_C0_STATUS)], R4K_SR_DE | R4K_SR_ERL
  jnz .read
  mov eax, r11d                                   ; the doubleword's parity
  imul eax, edi
  mov ecx, r10d
  mov edx, edi
  dec edx
  and ecx, edx
  add eax, ecx
  shr eax, 3
  mov rcx, [C(cm_par_d)]
  cmp byte [rcx + rax], 0
  je .read
  mov eax, CE_ER | CE_ED                          ; the primary D-cache's data
  mov edx, r10d
  and edx, 0x3ffff8
  or eax, edx
  mov edx, r8d
  shr edx, 12
  and edx, 7
  or eax, edx
  jmp .err
.read:
  mov eax, r10d
  mov ecx, edi
  dec ecx
  and eax, ecx                                    ; the word's offset in the line
  mov ecx, [rsi + rax]
  xor edx, edx
  cmp r12d, 2
  jne .one
  mov edx, [rsi + rax + 4]
.one:
  mov eax, ecx
  pop r12
  pop rdi
  pop rsi
  ret
.err:
  pop r12
  pop rdi
  pop rsi
  add rsp, 8                                      ; (the load handler's return address)
  jmp k_cache_err

;
; k_cache_st - a cached store to RAM in cache mode: rcx = pa (word aligned), eax = data (host
; lanes), r9d = be, r8 = va.  Write-allocate; W set; with Status.CE the ECC register's bits replace
; the written bytes' parity.
;   clobbers rax, rcx, rdx, r9-r11 (saves the rest)
;
k_cache_st:
  push rsi
  push rdi
  push r12
  push r13
  mov r10, rcx
  mov r12d, eax
  mov r13d, r9d
  mov edx, 1
  call d_access                                   ; (no error for a store)
  mov rcx, [C(tag_d)]                             ; a hit on a CE line: it and its secondary
  mov eax, [rcx + r11*4]                          ; line become DE
  and eax, PS_MASK
  cmp eax, PS_CE
  jne .write
  or dword [rcx + r11*4], PS_DE
  call s_line
  jnz .write
  mov eax, edx
  and eax, SS_MASK
  cmp eax, SS_DE
  je .write
  and edx, ~SS_MASK
  or edx, SS_DE
  call s_settag
.write:
  mov eax, r10d
  mov ecx, edi
  dec ecx
  and eax, ecx                                    ; the word's offset in the line
  lea r9, [r4k_lane_mask]
  mov r9d, [r9 + r13*4]
  mov ecx, [rsi + rax]
  and r12d, r9d
  not r9d
  and ecx, r9d
  or ecx, r12d
  mov [rsi + rax], ecx
  mov rdx, [C(cm_w)]
  mov byte [rdx + r11], 1                         ; W
  mov edx, r11d                                   ; the doubleword's syndrome byte
  imul edx, edi
  add edx, eax
  shr edx, 3
  mov r9, [C(cm_par_d)]
  add r9, rdx
  mov eax, r10d
  and eax, 4                                      ; the word's first guest byte in it
  mov edx, r13d
  call st_parity
  pop r13
  pop r12
  pop rdi
  pop rsi
  ret

;
; st_parity - the syndrome bits of the bytes a store wrote: r9 = the doubleword's syndrome byte,
; ecx = the word after the store (host-native), edx = be (host lanes), eax = the word's first guest
; byte in the doubleword (0 or 4).  Host lane L is guest byte eax + 3 - L.  A written byte's bit is
; 0, or with Status.CE the ECC register's bit for that byte XOR the byte's (even) parity.
;   clobbers rax, rcx, rdx, r10, r11
;
st_parity:
  push rbx
  push r12
  push r13
  mov r12d, ecx                                   ; the word
  mov r13d, edx                                   ; be
  mov r10d, eax                                   ; the first guest byte
  xor r11d, r11d                                  ; the lane
.lane:
  bt r13d, r11d
  jnc .next
  mov ecx, r10d
  add ecx, 3
  sub ecx, r11d                                   ; the byte's index in the doubleword
  movzx eax, byte [r9]
  btr eax, ecx
  test dword [C0(R4K_C0_STATUS)], R4K_SR_CE
  jz .put
  push rcx
  mov ecx, r11d
  shl ecx, 3
  mov edx, r12d
  shr edx, cl
  movzx edx, dl
  popcnt edx, edx
  and edx, 1                                      ; the byte's parity
  pop rcx
  mov ebx, [C0(R4K_C0_ECC)]
  shr ebx, cl
  and ebx, 1                                      ; the bit the ECC register stores
  xor edx, ebx
  shl edx, cl
  or eax, edx
.put:
  mov [r9], al
.next:
  inc r11d
  cmp r11d, 4
  jb .lane
  pop r13
  pop r12
  pop rbx
  ret

[section .rdata]
r4k_lane_mask:
  dd 0x00000000, 0x000000ff, 0x0000ff00, 0x0000ffff, 0x00ff0000, 0x00ff00ff, 0x00ffff00, 0x00ffffff
  dd 0xff000000, 0xff0000ff, 0xff00ff00, 0xff00ffff, 0xffff0000, 0xffff00ff, 0xffffff00, 0xffffffff
; the secondary's data code (manual figure 16-1): check bit k = the parity of data & secded_mask[k]
secded_mask:
  dq 0x145011110ff014ff, 0x24ff2222f000249f, 0x4c9f444400ff44d0, 0x84d08888ff0f8c50
  dq 0x0931f0ff11110b21, 0x0b22ff002222fa32, 0xfa24000f4444ff24, 0xff280ff088880928
__SECT__

; ── CACHE ──────────────────────────────────────────────────────────────────────────────────────

;
; k_cache_op - a CACHE operation's effect on the caches in cache mode (the tag operations, Index
; Load Tag and Index Store Tag, are r4kmmu.asm's: they work in both modes).  A Cache Error is taken
; from here (h_cache's return address dropped).
;   in:  edx = the operation (bits 4:2 code, 1:0 cache), r8 = va, r10 = pa
;   clobbers rax, rcx, rdx, r9-r11 (saves the rest)
;
k_cache_op:
  push rsi
  push rdi
  push rbx
  push r12
  mov ebx, edx
  mov r12d, edx
  shr r12d, 2                                     ; the code
  mov eax, ebx
  and eax, 3
  jz .icache
  cmp eax, 1
  je .dcache
  ; ── the secondary (SI and SD: the one unified cache) ──
  test r12d, r12d
  jz .s_iwbinv
  cmp r12d, 3
  jb .done                                        ; (1, 2: the tag operations)
  call s_line                                     ; ecx = index, rax = data, edx = tag; ZF: hit
  jz .s_hit
  and dword [C0(R4K_C0_STATUS)], ~R4K_SR_CH
  cmp r12d, 3
  jne .done                                       ; a hit operation that missed: nothing more
  test edx, SS_MASK                               ; Create Dirty Exclusive on a miss: a DE
  jz .s_cde_new                                   ; victim written back, its sub-blocks dropped
  call .s_wb_if_de
  call s_inval_subs
.s_cde_new:
  call s_ecc_clear
  jmp .s_cde_tag
.s_hit:
  or dword [C0(R4K_C0_STATUS)], R4K_SR_CH
  cmp r12d, 3
  je .s_cde_hit
  cmp r12d, 4
  je .s_hinv
  cmp r12d, 5
  je .s_hwbinv
  cmp r12d, 6
  je .s_hwb
  and edx, ~PIDX_MASK                             ; 7, Hit Set Virtual: PIdx = va[14:12]
  mov eax, r8d
  shr eax, 12
  and eax, 7
  shl eax, 7
  or edx, eax
  call s_settag
  jmp .done
.s_cde_hit:
  call s_inval_subs                               ; the sub-blocks dropped, no writeback
.s_cde_tag:
  mov rdx, r10
  shr rdx, 4
  and edx, 0xffffe000
  or edx, SS_DE
  mov eax, r8d
  shr eax, 12
  and eax, 7
  shl eax, 7
  or edx, eax
  call s_settag
  jmp .done
.s_hinv:
  call s_inval_subs
  and edx, ~SS_MASK
  call s_settag
  jmp .done
.s_hwbinv:
  call .s_wb_if_de
  call s_inval_subs
  and edx, ~SS_MASK
  call s_settag
  jmp .done
.s_hwb:
  call .s_wb_if_de                                ; (the state kept: A-46)
  jmp .done
.s_iwbinv:                                        ; by index (pa's, as k_cache's tag operations)
  call s_line
  test edx, SS_MASK
  jz .done
  call .s_wb_if_de
  call s_inval_subs
  and edx, ~SS_MASK
  call s_settag
  jmp .done
.s_wb_if_de:
  push rax
  mov eax, edx
  and eax, SS_MASK
  cmp eax, SS_DE
  jne .s_nowb
  call s_wb
.s_nowb:
  pop rax
  ret
  ; ── the primary D-cache ──
.dcache:
  call d_line                                     ; r11, rsi, edi; ZF: hit
  setz bl
  test r12d, r12d
  jz .d_iwbinv
  cmp r12d, 3
  je .d_cde
  test bl, bl
  jz .done                                        ; a hit operation that missed
  mov r9, r10
  and r9, -8                                      ; (the addressed doubleword)
  cmp r12d, 4
  je .d_hinv
  cmp r12d, 5
  je .d_hwbinv
  cmp r12d, 6
  je .d_hwb
  jmp .done
.d_iwbinv:                                        ; the addressed doubleword: the tag's line +
  call d_line_pa                                  ; va's offset in it
  mov ecx, edi
  dec ecx
  and ecx, r8d
  and ecx, ~7
  add rax, rcx
  mov r9, rax
  call p_wb
  call d_inval
  jmp .done
.d_cde:
  test bl, bl
  jnz .d_cde_tag
  mov r9, -1
  call p_wb                                       ; the victim, if W
.d_cde_tag:
  mov rax, r10
  shr rax, 4
  and eax, 0xffffff00
  or eax, PS_DE
  mov rcx, [C(tag_d)]
  mov [rcx + r11*4], eax
  jmp .done
.d_hinv:
  call d_inval
  jmp .done
.d_hwbinv:
  call p_wb
  call d_inval
  jmp .done
.d_hwb:
  call p_wb                                       ; (state and W kept: A-46)
  jmp .done
  ; ── the primary I-cache ──
.icache:
  ILINE
  mov edi, ecx
  mov eax, r8d
  mov edx, [C(size_i)]
  dec edx
  and eax, edx
  xor edx, edx
  div edi
  mov r11d, eax                                   ; the line
  imul eax, edi
  mov rsi, [C(data_i)]
  add rsi, rax                                    ; its data
  test r12d, r12d
  jz .i_inv
  cmp r12d, 5
  je .i_fill
  mov rcx, [C(tag_i)]                             ; the hit operations: does it hold pa?
  mov ecx, [rcx + r11*4]
  test ecx, PS_MASK
  jz .done
  mov rdx, r10
  shr rdx, 4
  and edx, 0xffffff00
  and ecx, 0xffffff00
  cmp ecx, edx
  jne .done
  cmp r12d, 4
  je .i_inv
  cmp r12d, 6
  jne .done
  ; Hit Writeback: a line with bad parity takes a Cache Error (ER = 0, GUESS; not written back);
  ; else it goes to the secondary's data
  test dword [C0(R4K_C0_STATUS)], R4K_SR_DE | R4K_SR_ERL
  jnz .i_hwb
  mov eax, r11d
  imul eax, edi
  shr eax, 3
  mov rcx, [C(cm_par_i)]
  add rcx, rax
  mov edx, edi
  shr edx, 3
.i_chk:
  cmp byte [rcx], 0
  jne .i_bad
  inc rcx
  dec edx
  jnz .i_chk
.i_hwb:
  mov rax, r10
  mov ecx, edi
  dec ecx
  not rcx
  and rax, rcx                                    ; the line's pa
  mov r10, rax
  call s_line
  jnz .i_mem
  push rdx
  push rcx
  mov ecx, [C(line_s)]
  dec ecx
  and ecx, r10d
  add rax, rcx
  push rsi
  push rdi
  mov ecx, edi
  mov rdi, rax
  rep movsb
  pop rdi
  pop rsi
  pop rcx
  mov edx, [C(size_s)]                            ; its check bits: good (ECC & 0xff for the
  dec edx                                         ; addressed doubleword with Status.CE)
  and edx, r10d
  shr edx, 3
  mov rax, [C(cm_ecc_s)]
  add rax, rdx
  mov edx, edi
  shr edx, 3
.i_ecc:
  mov byte [rax], 0
  inc rax
  dec edx
  jnz .i_ecc
  test dword [C0(R4K_C0_STATUS)], R4K_SR_CE
  jz .i_noce
  mov eax, edi                                    ; the addressed doubleword: the line's pa +
  dec eax                                         ; va's offset in the line (the page offset:
  and eax, r8d                                    ; the same in va and pa)
  and eax, ~7
  add eax, r10d
  mov edx, [C(size_s)]
  dec edx
  and edx, eax
  shr edx, 3
  mov rax, [C(cm_ecc_s)]
  push rcx
  mov ecx, [C0(R4K_C0_ECC)]
  mov [rax + rdx], cl
  pop rcx
.i_noce:
  pop rdx
  and edx, ~SS_MASK
  or edx, SS_DE
  call s_settag
  jmp .done
.i_mem:
  mov rax, r10
  call mem_put_line
  jmp .done
.i_bad:
  mov eax, CE_ED
  mov edx, r10d
  and edx, 0x3ffff8
  or eax, edx
  mov edx, r8d
  shr edx, 12
  and edx, 7
  or eax, edx
  pop r12
  pop rbx
  pop rdi
  pop rsi
  add rsp, 8                                      ; (h_cache's return address)
  jmp k_cache_err
.i_inv:
  mov rcx, [C(tag_i)]
  and dword [rcx + r11*4], ~PS_MASK
  call i_par_clear
  jmp .done
.i_fill:                                          ; from the secondary's data at pa's index,
  call s_line                                     ; valid or not (A-46)
  mov ecx, [C(line_s)]
  dec ecx
  and ecx, r10d
  mov edx, edi
  dec edx
  not edx
  and ecx, edx                                    ; the line's offset in the secondary line
  add rax, rcx
  push rsi
  push rdi
  mov ecx, edi
  mov rdi, rsi
  mov rsi, rax
  rep movsb
  pop rdi
  pop rsi
  mov rax, r10
  shr rax, 4
  and eax, 0xffffff00
  or eax, PS_CE
  mov rcx, [C(tag_i)]
  mov [rcx + r11*4], eax
  call i_par_clear
  test dword [C0(R4K_C0_STATUS)], R4K_SR_CE       ; with Status.CE the addressed doubleword
  jz .done                                        ; stores the ECC register's parity bits
  mov eax, r10d
  mov ecx, edi
  dec ecx
  and eax, ecx
  and eax, ~7                                     ; the doubleword's offset in the line
  mov ecx, [rsi + rax]                            ; guest bytes 0-3 (host-native)
  mov edx, [rsi + rax + 4]                        ; guest bytes 4-7
  shl rcx, 32
  or rcx, rdx                                     ; byte k at bits 63-8k:56-8k
  xor edx, edx                                    ; the data's parity bits, bit k for byte k
  xor r9d, r9d
.i_par:
  mov rbx, rcx
  push rcx
  mov ecx, r9d
  shl ecx, 3
  rol rbx, cl
  pop rcx
  shr rbx, 56
  popcnt ebx, ebx
  and ebx, 1
  push rcx
  mov ecx, r9d
  shl ebx, cl
  pop rcx
  or edx, ebx
  inc r9d
  cmp r9d, 8
  jb .i_par
  xor edx, [C0(R4K_C0_ECC)]
  shr eax, 3
  mov ecx, r11d
  imul ecx, edi
  shr ecx, 3
  add eax, ecx
  mov rcx, [C(cm_par_i)]
  mov [rcx + rax], dl
.done:
  pop r12
  pop rbx
  pop rdi
  pop rsi
  ret

;
; k_cache_ilt_s - Index Load Tag on the secondary in cache mode: the ECC register gets the
; addressed doubleword's check bits (manual A-44: "also load the data ECC ... bits into the ECC
; register"): the code of its data (figure 16-1) XOR its syndrome.
;   in:  eax = the secondary line, r8 = va.  Keeps everything.
;
k_cache_ilt_s:
  push rax
  push rcx
  push rdx
  push rsi
  push r9
  push r10
  mov ecx, [C(line_s)]
  imul eax, ecx
  dec ecx
  and ecx, r8d
  and ecx, ~7
  add eax, ecx                                    ; the doubleword's offset in the array
  mov rsi, [C(data_s)]
  mov ecx, [rsi + rax]
  mov edx, [rsi + rax + 4]
  shl rcx, 32
  or rcx, rdx                                     ; the doubleword, guest byte 0 at bits 63:56
  lea rsi, [secded_mask]
  xor r9d, r9d                                    ; the code
  xor r10d, r10d
.bit:
  mov rdx, rcx
  and rdx, [rsi + r10*8]
  popcnt rdx, rdx
  and edx, 1
  push rcx
  mov ecx, r10d
  shl edx, cl
  pop rcx
  or r9d, edx
  inc r10d
  cmp r10d, 8
  jb .bit
  shr eax, 3
  mov rsi, [C(cm_ecc_s)]
  movzx edx, byte [rsi + rax]
  xor r9d, edx
  mov [C0(R4K_C0_ECC)], r9
  pop r10
  pop r9
  pop rsi
  pop rdx
  pop rcx
  pop rax
  ret

; ── what instruction fetches see ────────────────────────────────────────────────────────────────

;
; k_cm_word - rcx = the pa of a word in RAM -> ecx = the word as instruction fetches see it in
; cache mode: the secondary's data if it holds the line, else memory.  Keeps everything else.
;
k_cm_word:
  push rax
  push rdx
  push r10
  mov r10, rcx
  call s_line
  jnz .mem
  mov edx, [C(line_s)]
  dec edx
  and edx, r10d
  mov ecx, [rax + rdx]
  jmp .out
.mem:
  mov rax, [C(ram)]
  mov ecx, [rax + r10]
.out:
  pop r10
  pop rdx
  pop rax
  ret

;
; k_cm_page_view - rdx = a RAM page's pa -> rcx = its 4096 bytes as instruction fetches see them
; in cache mode (memory, with the secondary's lines laid over it where it holds them).  The
; buffer is reused by the next call.  Keeps everything else.
;
k_cm_page_view:
  push rax
  push rdx
  push rsi
  push rdi
  push r9
  push r10
  mov r10, rdx
  and r10, ~0xfff
  mov rsi, [C(ram)]
  add rsi, r10
  lea rdi, [page_view]
  mov ecx, 4096
  rep movsb
  mov r9d, [C(line_s)]
  xor edi, edi                                    ; the offset in the page
.line:
  cmp edi, 4096
  jae .out
  push r10
  add r10, rdi
  call s_line
  pop r10
  jnz .next
  push rdi
  mov rsi, rax
  lea rax, [page_view]
  add rdi, rax
  mov ecx, r9d
  rep movsb
  pop rdi
.next:
  add edi, r9d
  jmp .line
.out:
  lea rcx, [page_view]
  pop r10
  pop r9
  pop rdi
  pop rsi
  pop rdx
  pop rax
  ret

;
; void r4k_cache_mode(r4k_t *cpu, u32 on) - cache mode on or off.  Off writes every W line of the
; D-cache back (into the secondary, or memory) and then every DE secondary line (rule M), so memory
; holds everything; the tags stay.  Between runs.  (The R10000's: r10kcache.asm)
;
r4k_cache_mode:
  test byte [k_core], R4K_CORE_R10000
  jnz k_cache_mode10
  push rbp
  push rsi
  push rdi
  push rbx
  push r9
  push r10
  push r11
  push r12
  sub rsp, 8
  mov rbp, rcx
  mov ebx, edx                                    ; (on)
  test edx, edx
  jnz .set
  cmp dword [C(cmode)], 0
  je .set
  DLINE                                           ; the D-cache's W lines
  mov edi, ecx
  mov eax, [C(size_d)]
  xor edx, edx
  div edi
  mov r12d, eax                                   ; lines
  xor r11d, r11d
  mov rsi, [C(data_d)]
.dl:
  cmp r11d, r12d
  jae .sl
  mov r9, -1
  call p_wb
  add rsi, rdi
  inc r11d
  jmp .dl
.sl:                                              ; the secondary's DE lines
  mov eax, [C(size_s)]
  xor edx, edx
  div dword [C(line_s)]
  mov r12d, eax
  xor ecx, ecx
.sline:
  cmp ecx, r12d
  jae .set
  mov rax, [C(tag_s)]
  mov edx, [rax + rcx*4]
  mov eax, edx
  and eax, SS_MASK
  cmp eax, SS_DE
  jne .snext
  call s_wb
.snext:
  inc ecx
  jmp .sline
.set:
  mov [C(cmode)], ebx
  push r15
  mov r15, [C(now)]
  call k_status_changed                           ; (the inline paths and the probe bits)
  pop r15
  add rsp, 8
  pop r12
  pop r11
  pop r10
  pop r9
  pop rbx
  pop rdi
  pop rsi
  pop rbp
  ret
