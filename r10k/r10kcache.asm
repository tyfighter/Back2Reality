;
; r10kcache.asm - the R10000 core's caches: the arrays the CACHE instruction reads and writes
; (r10k.inc section 7; the R4400's are in r4k/r4kcache.asm)
;
; ════════════════════════════════════════════════════════════════════════════════════════════════
;  Memory is read and written in place, by every load, store and fetch: nothing is ever cached here,
;  and nothing can be stale.  (The Everest boards keep the caches coherent in hardware, DMA too, so
;  a program sees no difference.)  What is modelled is the arrays themselves, as the CACHE
;  instruction's Index operations see them: the IP25's PROM writes patterns into every tag and every
;  word of the three caches and wants them back to the bit, ECC and parity included.
;
;  Geometry (um 47-52, 64-67), two ways each, the way = bit 0 of the address:
;    I   32 KiB, lines of 64 bytes, set va[13:6]
;    D   32 KiB, lines of 32 bytes, set va[13:5]
;    S   512 KiB << Config.SS, lines of 64 or 128 bytes (Config.SB), set by the pa
;
;  The operations (instruction bits 20:16; um 187-202):
;    00 01 03   Index Invalidate I, Index Writeback Invalidate D and S: the line's state 0
;    04 05 07   Index Load Tag: TagLo and TagHi, the fields that exist; every other bit 0
;    08 09 0b   Index Store Tag: every field as TagLo and TagHi have it, parity and ECC as well ("directly
;               written", um 195: nothing is computed)
;    10 11 13   Hit Invalidate
;    15 17      Hit Writeback Invalidate D and S.  Those on S set Status.CH on a hit and clear it on a
;               miss
;    14         Cache Barrier: nothing
;    18 19 1b   Index Load Data: I: TagHi 3:0 and TagLo = the 36 bits of an instruction as the cache holds
;               it, ECC 0 its parity; D: TagLo = a word, ECC 3:0 its bytes' parities; S: TagHi, TagLo
;               = a doubleword, ECC 9:0 = the check bits of its quadword
;    1c 1d 1f   Index Store Data: the reverse; on S the quadword's other doubleword becomes 0
;    others     nothing (um: undefined)
;  Each translates its address as a load does and takes its exceptions; none is checked for alignment
;  (um 189 says both).  The states here are only what Index Store Tag left, so a Hit operation hits
;  only such lines.
;
;  Tag formats (um 279-283).  LRU (I, D) is one bit for a set, MRU (S) one for an entry of a table of
;  8192 that large caches share (um 64):
;    I   TagLo 31:8 pa[35:12], 6 state, 3 LRU, 2 the state's parity, 0 the tag's; TagHi 3:0 pa[39:36]
;    D   TagLo 31:8 pa[35:12], 7:6 state (0 I, 1 S, 2 CE, 3 DE), 3 LRU, 2 parity, 1 the secondary's way,
;        0 the tag's parity; TagHi 31:29 StateMod, 3:0 pa[39:36]
;    S   TagLo 31:14 pa[35:18], 11:10 state, 8:7 va[13:12] of the primary copy, 6:0 ECC; TagHi 31 MRU,
;        3:0 pa[39:36]
;
;  The arrays are one block that the system gives (r4k_cache_mem), or none: then the tag and data
;  operations do nothing but take their exceptions, and a load gives 0.  r4k_cache_mode(cpu, 0) takes
;  them away - nothing but a PROM's tests looks at them, and without them the page JIT keeps CACHE in
;  its blocks (r4kjit.asm .rec_cache) - and r4k_cache_mode(cpu, 1) gives the same ones back.
; ════════════════════════════════════════════════════════════════════════════════════════════════
;

%include "r4k.inc"

default rel
bits 64

global r4k_cache_mem, k_cache10, k_cache_mode10
extern k_xlate

%define C(x) rbp + r4k_t. %+ x
%define C0(n) rbp + r4k_t.cp0 + 8*(n)

; The block's parts, in bytes.  Tags: 8 bytes a line (TagHi : TagLo), way 0's lines first.  Data: 8 bytes
; an instruction (ECC << 36 | the 36 bits) or a word (ECC << 32 | the word), 8 a doubleword.
CB_TAG_I  equ 0
CB_TAG_D  equ CB_TAG_I + 512 * 8
CB_LRU    equ CB_TAG_D + 1024 * 8                 ; a byte a set: I's, D's, then S's table of MRU bits
LRU_D     equ 256
LRU_S     equ LRU_D + 512
CB_DATA_I equ CB_LRU + LRU_S + 8192 + 256         ; (+ 256: 16-byte aligned, and more)
CB_DATA_D equ CB_DATA_I + 8192 * 8
CB_SEC    equ CB_DATA_D + 8192 * 8                ; the secondary's: tags, data, check bits (2 bytes a
                                                  ; quadword)

; the tags' fields but for LRU and MRU, TagHi : TagLo
TAGF_I    equ 0x0000000fffffff45
TAGF_D    equ 0xe000000fffffffc7
TAGF_S    equ 0x0000000fffffcdff

section .text

;
; u64 r4k_cache_mem(r4k_t *cpu, void *block) - gives the caches their arrays: zeroed memory of the size
; that a call with block = 0 returns (by the CPU's size_s and line_s, set before).
;
r4k_cache_mem:
  mov r10, rdx
  mov eax, [rcx + r4k_t.size_s]
  mov r9d, eax
  xor edx, edx
  div dword [rcx + r4k_t.line_s]
  lea r8d, [rax*8]                                ; the secondary's tags
  lea rax, [r8 + r9 + CB_SEC]                     ; where its check bits start
  shr r9d, 3
  lea r11, [rax + r9]                             ; the size
  test r10, r10
  jz .size
  lea rdx, [r10 + CB_TAG_I]
  mov [rcx + r4k_t.tag_i], rdx
  lea rdx, [r10 + CB_TAG_D]
  mov [rcx + r4k_t.tag_d], rdx
  lea rdx, [r10 + CB_LRU]
  mov [rcx + r4k_t.cm_w], rdx
  lea rdx, [r10 + CB_DATA_I]
  mov [rcx + r4k_t.data_i], rdx
  lea rdx, [r10 + CB_DATA_D]
  mov [rcx + r4k_t.data_d], rdx
  lea rdx, [r10 + CB_SEC]
  mov [rcx + r4k_t.tag_s], rdx
  add rdx, r8
  mov [rcx + r4k_t.data_s], rdx
  add rax, r10
  mov [rcx + r4k_t.cm_ecc_s], rax
.size:
  mov rax, r11
  ret

;
; k_cache10 - one CACHE operation (r4kmmu.asm k_cache).
;   in:  r8 = va, edx = the operation (bits 4:2 the code, 1:0 the cache: 0 I, 1 D, 3 S)
;   out: eax = 0, or an exception request (TLB refill or invalid, address error); rcx = pa
;   clobbers rax, rdx, r9, r10, r11
;
k_cache10:
  push rbx
  push rsi
  push rdi
  mov ebx, edx
  xor edx, edx                                    ; translated as a load: never Mod
  call k_xlate
  test eax, eax
  jnz .out
  push rcx
  mov eax, ebx
  and eax, 3
  jz .i
  cmp eax, 2
  ja .s
  je .done
  ; ── D: rsi = the line's tag, rdi = the set's LRU, r9 = the fields ──
  mov eax, r8d
  shr eax, 5
  and eax, 511
  mov rdi, [C(cm_w)]
  lea rdi, [rdi + rax + LRU_D]
  mov r10d, 512                                   ; the lines of a way
  mov r9, TAGF_D
  mov rsi, [C(tag_d)]
  jmp .way
.i:
  mov eax, r8d
  shr eax, 6
  movzx eax, al
  mov rdi, [C(cm_w)]
  add rdi, rax
  mov r10d, 256
  mov r9, TAGF_I
  mov rsi, [C(tag_i)]
.way:
  test rsi, rsi
  jz .nomem
  lea rsi, [rsi + rax*8]                          ; way 0's
  mov edx, ebx
  shr edx, 2
  cmp edx, 4                                      ; Hit Invalidate, Hit Writeback Invalidate (D's;
  je .hit                                         ; I's code 5 is the Cache Barrier)
  cmp ebx, 0x15
  je .hit
  mov eax, r8d
  and eax, 1
  neg eax
  and eax, r10d
  lea rsi, [rsi + rax*8]                          ; the way's
  test edx, edx
  jz .inv
  cmp edx, 1
  je .ilt
  cmp edx, 2
  je .ist
  cmp edx, 6
  jb .done
  ; ── Index Load / Store Data, I and D: 4096 words a way ──
  mov eax, r8d
  shr eax, 2
  and eax, 4095
  mov ecx, r8d
  and ecx, 1
  shl ecx, 12
  or eax, ecx
  mov rsi, [C(data_i)]
  mov ecx, 36                                     ; how many bits TagHi : TagLo has
  mov r11d, 1                                     ; ... and which of ECC are there
  test ebx, 3
  jz .data
  mov rsi, [C(data_d)]
  mov ecx, 32
  mov r11d, 15
.data:
  lea rsi, [rsi + rax*8]
  cmp edx, 7
  je .isd
  mov rdx, [rsi]
  shrx rax, rdx, rcx                              ; ECC
  mov [C0(R4K_C0_ECC)], rax
  bzhi rdx, rdx, rcx
  mov eax, edx
  mov [C0(R4K_C0_TAGLO)], rax
  test ebx, 3
  jnz .done                                       ; (D: TagHi isn't written)
  shr rdx, 32
  mov [C0(R4K_C0_TAGHI)], rdx
  jmp .done
.isd:
  mov edx, [C0(R4K_C0_TAGHI)]
  shl rdx, 32
  mov eax, [C0(R4K_C0_TAGLO)]
  or rdx, rax
  bzhi rdx, rdx, rcx
  and r11d, [C0(R4K_C0_ECC)]
  shlx r11, r11, rcx
  or rdx, r11
  mov [rsi], rdx
  jmp .done
.inv:                                             ; Index (Writeback) Invalidate, I and D
  call pr_inval
  jmp .done
.hit:                                             ; the two ways in turn
  call pr_hit
  jne .hit1
  call pr_inval
.hit1:
  lea rsi, [rsi + r10*8]
  call pr_hit
  jne .done
  call pr_inval
  jmp .done
.ilt:                                             ; Index Load Tag
  mov rax, [rsi]
  movzx edx, byte [rdi]
  mov ecx, 3                                      ; LRU: TagLo 3; MRU: TagHi 31
  mov r11d, 63
  test ebx, 2
  cmovnz ecx, r11d
  shlx rdx, rdx, rcx
  or rax, rdx
  mov edx, eax
  mov [C0(R4K_C0_TAGLO)], rdx
  shr rax, 32
  mov [C0(R4K_C0_TAGHI)], rax
  jmp .done
.ist:                                             ; Index Store Tag
  mov edx, [C0(R4K_C0_TAGHI)]
  shl rdx, 32
  mov eax, [C0(R4K_C0_TAGLO)]
  or rdx, rax
  mov ecx, 3
  mov r11d, 63
  test ebx, 2
  cmovnz ecx, r11d
  bt rdx, rcx
  setc byte [rdi]
  and rdx, r9
  mov [rsi], rdx
  jmp .done
.nomem:                                           ; no arrays: the loads give 0
  xor ecx, ecx
  mov eax, ebx
  shr eax, 2
  cmp eax, 1
  je .zero                                        ; (Index Load Tag leaves ECC)
  cmp eax, 6
  jne .done
  mov [C0(R4K_C0_ECC)], rcx
.zero:
  mov [C0(R4K_C0_TAGLO)], rcx
  mov [C0(R4K_C0_TAGHI)], rcx
.done:
  xor eax, eax
  pop rcx
.out:
  pop rdi
  pop rsi
  pop rbx
  ret
  ; ── S: the set by the pa ──
.s:
  mov rsi, [C(tag_s)]
  test rsi, rsi
  jz .nomem
  mov r11, rcx                                    ; the pa
  mov eax, [C(size_s)]
  shr eax, 1
  mov r10d, eax                                   ; a way's bytes
  dec eax
  and eax, r11d                                   ; the offset in it
  mov edx, ebx
  shr edx, 2
  cmp edx, 6
  jae .sdata
  tzcnt ecx, dword [C(line_s)]
  shr eax, cl                                     ; the set
  shr r10d, cl                                    ; the lines of a way
  mov ecx, eax
  and ecx, 8191
  mov rdi, [C(cm_w)]
  lea rdi, [rdi + rcx + LRU_S]
  lea rsi, [rsi + rax*8]
  cmp edx, 4
  je .shit
  cmp edx, 5
  je .shit
  mov eax, r8d
  and eax, 1
  neg eax
  and eax, r10d
  lea rsi, [rsi + rax*8]
  mov r9, TAGF_S
  cmp edx, 1
  je .ilt
  cmp edx, 2
  je .ist
  test edx, edx
  jnz .done
  mov ecx, r8d                                    ; Index Writeback Invalidate
  and ecx, 1
  test dword [rsi], 3 << 10
  jz .done
  call sec_inval
  jmp .done
.shit:                                            ; Hit (Writeback) Invalidate: either way
  and dword [C0(R4K_C0_STATUS)], ~R4K_SR_CH
  xor ecx, ecx
  call sec_hit
  je .shit1
  inc ecx
  lea rsi, [rsi + r10*8]
  call sec_hit
  jne .done
.shit1:
  or dword [C0(R4K_C0_STATUS)], R4K_SR_CH
  call sec_inval
  jmp .done
.sdata:                                           ; Index Load / Store Data: a doubleword
  mov ecx, r8d
  and ecx, 1
  neg ecx
  and ecx, r10d
  or eax, ecx
  and eax, ~7
  mov rsi, [C(data_s)]
  add rsi, rax
  shr eax, 4                                      ; the quadword
  mov rdi, [C(cm_ecc_s)]
  lea rdi, [rdi + rax*2]
  cmp edx, 7
  je .sisd
  mov rax, [rsi]
  mov edx, eax
  mov [C0(R4K_C0_TAGLO)], rdx
  shr rax, 32
  mov [C0(R4K_C0_TAGHI)], rax
  movzx eax, word [rdi]
  mov [C0(R4K_C0_ECC)], rax
  jmp .done
.sisd:
  mov edx, [C0(R4K_C0_TAGHI)]
  shl rdx, 32
  mov eax, [C0(R4K_C0_TAGLO)]
  or rdx, rax
  mov [rsi], rdx
  xor rsi, 8
  mov qword [rsi], 0
  mov eax, [C0(R4K_C0_ECC)]
  mov [rdi], ax
  jmp .done

; pr_hit - does the primary line at rsi hold the pa, valid?  ZF set when it does.  (The tag is all of
; pa[39:12].)  Called from k_cache10 alone, whose pushed pa it reads.  Clobbers rax, rdx.
pr_hit:
  mov rdx, [rsi]
  test dl, 0x40                                   ; I's state
  jnz .valid
  test ebx, 3
  jz .no
  test dl, 0xc0                                   ; D's
  jz .no
.valid:
  mov rax, 0x0000000fffffff00
  and rdx, rax
  mov rax, [rsp + 8]                              ; the pa
  shr rax, 12
  shl rax, 8
  cmp rax, rdx
  ret
.no:
  or eax, 1                                       ; (ZF clear)
  ret

; pr_inval - the primary line at rsi: state 0 with its parity; D: no way of the secondary's, StateMod 1
; (um 193).  The tag stays.  Clobbers rax.
pr_inval:
  test ebx, 3
  jnz .d
  and dword [rsi], ~0x44
  ret
.d:
  and dword [rsi], ~0xc6
  mov eax, [rsi + 4]
  and eax, 0x0f
  or eax, 0x20000000
  mov [rsi + 4], eax
  ret

; sec_hit - does the secondary line at rsi hold pa r11, valid?  ZF set when it does.  Clobbers rax, rdx.
sec_hit:
  mov rdx, [rsi]
  test edx, 3 << 10
  jz .no
  mov rax, 0x0000000fffffc000
  and rdx, rax
  mov rax, r11
  shr rax, 18
  shl rax, 14
  cmp rax, rdx
  ret
.no:
  or eax, 1
  ret

; sec_inval - the secondary line at rsi, way ecx, set's MRU rdi: state 0, the tag = pa r11 and va[13:12] of
; the address r8, their ECC computed; MRU = the other way (um 193).  Clobbers rax, rcx, rdx, r9, r10.
sec_inval:
  xor ecx, 1
  mov [rdi], cl
  mov rax, r11
  shr rax, 18
  shl rax, 2                                      ; the 26 bits of the code: pa[39:18], va[13:12], the
  mov edx, r8d                                    ; state (0)
  shr edx, 12
  and edx, 3
  or eax, edx
  shl eax, 2
  lea r9, [stag_ecc]
  xor r10d, r10d
  xor edx, edx
.bit:
  mov ecx, [r9 + r10*4]
  and ecx, eax
  popcnt ecx, ecx
  and ecx, 1
  shlx ecx, ecx, r10d
  or edx, ecx
  inc r10d
  cmp r10d, 7
  jb .bit
  mov ecx, eax                                    ; as a tag: ECC 6:0, va 8:7, the state 11:10, pa 31:14
  shr ecx, 2
  and ecx, 3
  shl ecx, 7
  or edx, ecx
  shr eax, 4                                      ; pa[39:18]
  shl rax, 14
  or rax, rdx
  mov [rsi], rax
  ret

[section .rdata]
align 4
; the secondary tag's code (um 178): check bit i = the parity of the 26 bits & [i]
stag_ecc: dd 0x1ff1111, 0x245222f, 0x10a40ff, 0x29184f0, 0x2620f42, 0x114ff04, 0x0a8f888
__SECT__

;
; r4k_cache_mode on the R10000 (cpu, on) - the arrays that r4k_cache_mem gave this CPU: there (on),
; or out of the way.  They keep what they hold.  A block made without them does what CACHE needs
; then: the caller sees to it that none is left when it turns them on (no JIT, r4k_written,
; r4k_flush).
;
k_cache_mode10:
  mov rax, [rcx + r4k_t.cm_w]
  test rax, rax
  jz .none                                        ; (it never had any)
  test edx, edx
  jz .off
  lea rdx, [rax - CB_LRU]
  jmp r4k_cache_mem
.off:
  xor eax, eax
  mov [rcx + r4k_t.tag_i], rax
  mov [rcx + r4k_t.tag_d], rax
  mov [rcx + r4k_t.tag_s], rax
.none:
  ret
