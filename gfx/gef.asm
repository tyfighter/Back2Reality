;
; gef.asm - the GEF's output conversion: GE output stores -> 48-bit Triangle Bus words
;
; ════════════════════════════════════════════════════════════════════════════════════════════════
;  tools/re/repipe/gefconv.c is the specification (fitted to SGI's own vectors, the RE diagnostics'
;  conv.in / conv.out, all 626 words); this follows it exactly.
;
;  A GE output store's address is 0x2000000 | 0x10000 (MPG side) | SEND (bit 15) | CONVERT code
;  (bits 14:10) | reg << 3 | word (bit 2).  The GEF keeps a 48-bit output register: each store
;  converts its value by CONVERT and replaces that code's field, leaving the other bits alone; a
;  store with SEND sends the register.  Raster-side words go to raster_word (g_gef_word); the MPG
;  side is gfx/pipe.asm's, which comes here only for the packer's data in a numeric or colour code
;  (gef_conv).
;
;  Stores arrive as 32-bit words at gef_store (gfx/pipe.asm pipe_out, or with nothing logging
;  i860jit.asm h_fstx through g_ge_ras).  A low word followed at once by the
;  high word of the same address is one 64-bit store (the textport's fst.d {value, register}
;  passthroughs); a low word on its own goes through as a 32-bit store when anything else
;  follows, or at gef_flush (the end of the GE's run).  With nothing logging, h_fstx hands a
;  64-bit store over whole, through g_ge_out64: gef_store64.  The value of a 32-bit store is the
;  single in its word, of a 64-bit store the double.
;
;  Each GE has its own output register (gef_select swaps the state below in when the running GE
;  changes; tools/re/repipe/pipe.c keeps a GEFOut per GE).
;
;  The conversions (gefconv.c has the table):
;    numeric (0x0d-0x15, 0x18-0x1a)  value * 2^frac rounded half away from zero, as a wrapping
;                 two's complement field; the double's mantissa is truncated to 49 significant
;                 bits first.  Infinities, NaNs and denormals give 0.
;    0x16 / 0x17  raster x0 / x1 (12:0 / 25:13): n = value * 10 rounded half away, encoded
;                 ((n / 10, floored) mod 512) << 4 | n mod 10
;    0x1b-0x1f    a colour: value clamped to [0, 4095 / 4096], * 4096 truncated, as 12-bit fields:
;                 0x1b (SGI's F0p12MONO) fields 0-2 (35:0), 0x1c-0x1f (F0p12R, G, B, A) field 0,
;                 1, 2, 3 alone (until 2026-12-04 replicated 1-4 times from bit 0, which gave
;                 every float-path pixel its alpha: re-gef.md "The conversion codes")
;    0x00         the store's bytes into bytes 0-5 (only the bytes it covers)
;    0x01         each 16-bit half i the store covers: (half >> 4) & 0xfff into bits 12i+11:12i
;    0x02 / 0x03  bits 15:4 of the store (0x03: its low word as a signed integer >> 4, clamped to
;                 0..0xfff), replicated 3 times
;    0x04-0x0c    not modelled: the register doesn't change
;
;  Assembled twice.  gef.obj is the above, for the pipe thread.  gefw.obj (-dGEF_W) is the same
;  code for the GEs on threads of their own (gfx/gework.asm): gefw_store, gefw_store64,
;  gefw_flush and gefw_reset keep the output register and the waiting word at [rbp] (each
;  worker's own: no gef_select), and a word goes to gw_hook_word, which records it for the merge.
;  Nothing here uses rbp otherwise.
; ════════════════════════════════════════════════════════════════════════════════════════════════
;

%include "gfx.inc"
%include "short.inc"                              ; (sys/: shorter instructions)

default rel
bits 64

%ifdef GEF_W
%define gef_store gefw_store
%define gef_store64 gefw_store64
%define gef_flush gefw_flush
%define gef_conv gefw_conv
%define gef_reset gefw_reset
%define gef_reg rbp + GEFW_REG
%define pend_a rbp + GEFW_PA
%define pend_v rbp + GEFW_PV
%define pend_ok rbp + GEFW_POK
extern gw_hook_word
global gef_store, gef_store64, gef_flush, gef_conv, gef_reset
%else
global gef_store, gef_store64, gef_flush, gef_conv, gef_reset, gef_select, g_gef_word
global gef_word, g_gef_held, g_gef_hold

PIPE_STATE gef
g_gef_word: dq 0                                  ; where a raster-side word goes: raster_word, which the
                                                  ; program says (getest -g and GETEST_WORDS replace it)
g_gef_hold: dq 0                                  ; and where it goes while the running GE hasn't
g_gef_held: dd 0                                  ; the output bus (g_gef_held 1: gfx/pipe.asm's
                                                  ; bus_word; 0 always in gfxview)
alignb 8
gef_reg:    resq 1                                ; the 48-bit output register
pend_a:     resd 1                                ; a low word waiting for its high word
pend_v:     resd 1
pend_ok:    resd 1
sel:        resd 1                                ; the GE whose state that is
alignb 8
saved:      resq 3 * GE_MAX                       ; each GE's: register, pend_a : pend_v, pend_ok
PIPE_STATE_END
%endif

; WORD_OUT: where a word the conversion sends goes: past the output bus (gef_word), or on a worker
; into its records (the merge looks at the bus).  The worker's is the routine itself: until
; 2026-12-09 it was a pointer to it, in .data, whose cache line could hold what the pipe thread
; writes for each record (raster.asm's g_draw_seq), taking the line from every worker each time.
%ifdef GEF_W
%define WORD_OUT gw_hook_word
%else
%define WORD_OUT gef_word
%endif

section .rdata
align 8
d_ten:      dq 10.0
d_4096:     dq 4096.0
d_4095:     dq 4095.0
; numeric fields: code -> pos, width, frac (width 0 = not a numeric code)
fields:
  times 0x0d db 0, 0, 0, 0
  db 25, 23, 0, 0                                 ; 0x0d
  db 0, 25, 0, 0                                  ; 0x0e
  db 0, 34, 0, 0                                  ; 0x0f
  db 34, 14, 0, 0                                 ; 0x10
  db 0, 34, 19, 0                                 ; 0x11
  db 0, 25, 19, 0                                 ; 0x12
  db 25, 23, 19, 0                                ; 0x13
  db 25, 23, 10, 0                                ; 0x14
  db 0, 25, 12, 0                                 ; 0x15
  db 0, 0, 0, 0                                   ; 0x16
  db 0, 0, 0, 0                                   ; 0x17
  db 0, 48, 12, 0                                 ; 0x18
  db 0, 48, 0, 0                                  ; 0x19
  db 0, 48, 32, 0                                 ; 0x1a
  times 5 db 0, 0, 0, 0                           ; 0x1b-0x1f
c_count:    db 3, 1, 1, 1, 1                      ; colours 0x1b-0x1f: the fields each writes
c_first:    db 0, 0, 12, 24, 36                   ; (MONO R, G and B; then R, G, B, A alone)

section .text
%ifndef GEF_W

; void gef_select(u32 ge ecx): that GE's output register (and pending word) from now on
gef_select:
  mov eax, [sel]
  cmp eax, ecx
  je .same
  lea r8, [saved]
  imul eax, eax, 24
  mov rdx, [gef_reg]
  mov [r8 + rax], rdx
  mov rdx, [pend_a]                               ; (pend_a, pend_v)
  mov [r8 + rax + 8], rdx
  mov edx, [pend_ok]
  mov [r8 + rax + 16], rdx
  mov [sel], ecx
  imul eax, ecx, 24
  mov rdx, [r8 + rax]
  mov [gef_reg], rdx
  mov rdx, [r8 + rax + 8]
  mov [pend_a], rdx
  mov edx, [r8 + rax + 16]
  mov [pend_ok], edx
.same:
  ret

; gef_word(ecx = register, rdx = the 48 bits): a raster word out to g_gef_word, or, while the running
; GE hasn't the output bus, to g_gef_hold, where it waits (gfx/pipe.asm "The output bus").  Also
; i860jit.asm's for the words a GE sends itself (tc_resume).
gef_word:
  cmp dword [g_gef_held], 0
  jne .held
  jmp [g_gef_word]
.held:
  jmp [g_gef_hold]

%endif

; void gef_reset(): the register to 0, nothing pending
gef_reset:
  mov qword [gef_reg], 0
  mov dword [pend_ok], 0
  ret

; void gef_store(u32 addr ecx, u32 value edx): one 32-bit GE output store (raster side)
gef_store:
  test ecx, 4
  jz .low
  sub rsp, 40
  and ecx, ~4                                     ; a high word
  cmp dword [pend_ok], 0
  je .high_alone
  cmp ecx, [pend_a]
  jne .high_alone
  mov dword [pend_ok], 0                          ; with its low word: one 64-bit store
  shl rdx, 32
  mov eax, [pend_v]
  or rdx, rax
  mov r8d, 8
  mov r9d, 0xff
  call store
  jmp .out
.high_alone:
  mov [rsp + 32], ecx
  mov [rsp + 36], edx
  call gef_flush
  mov ecx, [rsp + 32]
  mov edx, [rsp + 36]
  shl rdx, 32
  mov r8d, 4
  mov r9d, 0xf0
  call store
.out:
  add rsp, 40
  ret
.low:                                             ; this one waits for its high word; the one that
  mov eax, [pend_ok]                              ; was waiting goes through as a 32-bit store
  mov r8d, [pend_a]
  mov r9d, [pend_v]
  mov [pend_a], ecx
  mov [pend_v], edx
  mov dword [pend_ok], 1
  test eax, eax
  jz .none
  mov ecx, r8d
  mov edx, r9d
  mov r8d, 4
  mov r9d, 0x0f
  jmp store
.none:
  ret

; void gef_store64(u32 addr ecx, u64 bits rdx): a low word and its high word (addr's bit 2 clear),
; as gef_store takes them one after the other
gef_store64:
  cmp dword [pend_ok], 0
  jne .waiting
.go:
  mov r8d, 8
  mov r9d, 0xff
  jmp store
.waiting:
  sub rsp, 56
  mov [rsp + 32], ecx
  mov [rsp + 40], rdx
  call gef_flush
  mov ecx, [rsp + 32]
  mov rdx, [rsp + 40]
  add rsp, 56
  jmp .go

; void gef_flush(): a waiting low word goes through as a 32-bit store
gef_flush:
  cmp dword [pend_ok], 0
  je .none
  mov dword [pend_ok], 0
  mov ecx, [pend_a]
  mov edx, [pend_v]
  mov r8d, 4
  mov r9d, 0x0f
  jmp store
.none:
  ret

; u64 gef_conv(u32 addr ecx, u32 value edx): an MPG-side 32-bit store (address bit 2 clear, nothing
; waiting) into the register, as the raster side's go; nothing is sent: rax = the register
gef_conv:
  sub rsp, 40
  mov edx, edx
  mov r8d, 4
  mov r9d, 0x0f
  call store
  mov rax, [gef_reg]
  add rsp, 40
  ret

; insert(rax = register, rdx = value, cl = pos, ch = width) -> rax with the field replaced
; (clobbers rdx, r10, r11)
insert:
  mov r10d, ecx
  shr r10d, 8                                     ; width
  mov r11, 1
  shlx r11, r11, r10
  dec r11                                         ; width bits
  and rdx, r11
  movzx r10d, cl
  shlx r11, r11, r10                              ; the field's mask
  shlx rdx, rdx, r10
  andn rax, r11, rax
  or rax, rdx
  mov r10, (1 << 48) - 1
  and rax, r10
  ret

; conv_num(xmm0 = x, ecx = frac, edx = 1: truncate the mantissa to 49 bits) -> rax = x * 2^frac
; rounded half away from zero, two's complement (low 64 bits); 0 for infinities, NaNs and
; denormals (clobbers rcx, r8-r11).  The X codes' (store_any); store has the numeric codes' inline.
conv_num:
  vmovq r8, xmm0
  mov r9, r8
  shr r9, 52
  and r9d, 0x7ff                                  ; biased exponent
  jz .zero
  cmp r9d, 0x7ff
  je .zero
  mov r10, (1 << 52) - 1
  and r10, r8
  bts r10, 52                                     ; m (53 bits)
  test edx, edx
  jz .full
  and r10, ~0xf                                   ; 49 significant bits
.full:
  lea r11d, [r9 + rcx - 1023 - 52]                ; value = m * 2^r11
  test r11d, r11d
  js .right
  cmp r11d, 64
  jae .zero
  mov ecx, r11d
  shl r10, cl
  mov rax, r10
  jmp .sign
.right:
  neg r11d                                        ; s = bits shifted out
  cmp r11d, 54
  ja .zero                                        ; (below 1/2)
  mov ecx, r11d
  dec ecx
  shr r10, cl                                     ; the round bit is now bit 0
  mov rax, r10
  shr rax, 1
  and r10d, 1
  add rax, r10                                    ; half away (on the magnitude)
.sign:
  test r8, r8
  jns .ret
  neg rax
.ret:
  ret
.zero:
  xor eax, eax
  ret

; store(u32 addr ecx, u64 bits rdx, u32 bytes r8d, u32 byte mask r9d): convert into the register;
; with SEND, a raster-side word goes out (WORD_OUT).  bits holds a 32-bit store in its word: the
; low one (mask 0x0f) or the high (0xf0).
; The numeric fields and raw codes 0 and 1, nearly all the GE stores, are a leaf with no stack:
; conv_num and insert in one piece, with BMI2 (pext for code 1), and a tail jump to WORD_OUT; it
; clobbers only volatile registers.  Everything else: store_any.  gef_flush, gef_store's low word
; and gef_store64 tail-call it.
store:
  FIELD eax, ecx, 10, 0x1f
  lea r10, [fields]
  mov r10d, [r10 + rax*4]                         ; pos | width << 8 | frac << 16
  test r10d, 0xff00
  jz .raw
  cmp r8d, 8
  je .bits
  mov rax, rdx                                    ; the single in its word, made a double
  cmp r9d, 0xf0
  jne .lo_word
  shr rax, 32
.lo_word:
  vmovd xmm0, eax
  vcvtss2sd xmm0, xmm0, xmm0
  vmovq rdx, xmm0
.bits:
  mov r9, rdx
  shr r9, 52
  and r9d, 0x7ff                                  ; biased exponent (0, 0x7ff: the value is 0)
  jz .zero
  cmp r9d, 0x7ff
  je .zero
  mov rax, (1 << 52) - 1
  and rax, rdx
  bts rax, 52
  and rax, ~0xf                                   ; 49 significant bits
  mov r11d, r10d
  shr r11d, 16                                    ; frac
  lea r9d, [r9 + r11 - 1023 - 52]                 ; value = m * 2^r9
  test r9d, r9d
  js .right
  cmp r9d, 64
  jae .zero
  shlx rax, rax, r9
  jmp .sign
.right:
  neg r9d                                         ; bits shifted out
  cmp r9d, 54
  ja .zero                                        ; (below 1/2)
  dec r9d
  shrx rax, rax, r9                               ; the round bit is now bit 0
  mov r11, rax
  shr rax, 1
  and r11d, 1
  add rax, r11                                    ; half away (on the magnitude)
.sign:
  test rdx, rdx
  jns .insert
  neg rax
  jmp .insert
.zero:
  xor eax, eax
.insert:
  movzx r9d, r10b                                 ; pos
  shr r10d, 8
  movzx r10d, r10b                                ; width
  bzhi rax, rax, r10
  mov r11, -1
  bzhi r11, r11, r10
  shlx rax, rax, r9
  shlx r11, r11, r9
  mov r9, [gef_reg]
  andn r9, r11, r9
  or rax, r9
  mov r9, (1 << 48) - 1
  and rax, r9
.send:
  mov [gef_reg], rax
  test ecx, 0x8000                                ; SEND
  jz .out
  test ecx, 0x10000
  jnz .out                                        ; (the MPG side isn't the raster's)
  shr ecx, 3
  and ecx, 0x7f                                   ; reg
  mov rdx, rax
  jmp WORD_OUT
.out:
  ret
.raw:                                             ; code 0: the bytes the store covers, into bytes
  cmp eax, 1                                      ; 0-5; code 1: each 16-bit half it covers >> 4,
  ja store_any                                    ; into 12 bits.  r11 = what it covers
  je .raw12
  mov r11, 0xffffffffffff
  cmp r9d, 0xff
  je .raw_in
  mov r11d, 0xffffffff
  cmp r9d, 0x0f
  je .raw_in
  mov r11, 0xffff00000000
  jmp .raw_in
.raw12:
  mov rax, 0xfff0fff0fff0fff0
  pext rdx, rdx, rax
  mov r11, 0xffffffffffff
  cmp r9d, 0xff
  je .raw_in
  mov r11d, 0xffffff
  cmp r9d, 0x0f
  je .raw_in
  mov r11, 0xffffff000000
.raw_in:
  and rdx, r11
  mov rax, [gef_reg]
  andn rax, r11, rax
  or rax, rdx
  jmp .send

; the rest of the codes (X, colours, 2 and 3; 0x04-0x0c change nothing), store's arguments
store_any:
  push rbx
  push rsi
  push rdi
  push r12
  push r13
  sub rsp, 32
  mov ebx, ecx                                    ; addr
  mov rsi, rdx                                    ; bits
  mov r12d, r9d                                   ; byte mask
  ; the value: the double of a 64-bit store, else the single in its word
  cmp r8d, 8
  jne .single
  vmovq xmm0, rsi
  jmp .have_x
.single:
  mov rax, rsi
  cmp r12d, 0xf0
  jne .lo_word
  shr rax, 32
.lo_word:
  vmovd xmm0, eax
  vcvtss2sd xmm0, xmm0, xmm0
.have_x:
  vmovsd [rsp + 24], xmm0
  FIELD edi, ebx, 10, 0x1f                        ; code
  mov rax, [gef_reg]
  cmp edi, 0x16
  je .xcode
  cmp edi, 0x17
  je .xcode
  cmp edi, 0x1b
  jae .colour
  cmp edi, 0x02
  je .raw2
  cmp edi, 0x03
  je .raw3
  jmp .done                                       ; 0x04-0x0c: no change

.xcode:                                           ; n = x * 10 rounded half away
  vmulsd xmm0, xmm0, [d_ten]
  xor ecx, ecx
  xor edx, edx                                    ; (no mantissa truncation)
  call conv_num
  movsxd rax, eax                                 ; (a pixel coordinate: 32 bits is plenty)
  cqo
  mov ecx, 10
  idiv rcx                                        ; rax = n / 10, rdx = n % 10 (toward zero)
  test rdx, rdx
  jns .x_floor
  add rdx, 10                                     ; floored
  dec rax
.x_floor:
  and eax, 0x1ff
  shl eax, 4
  or rdx, rax                                     ; the encoding
  mov ecx, 13 << 8                                ; x0: 12:0
  cmp edi, 0x17
  jne .x_ins
  mov ecx, 13 << 8 | 13                           ; x1: 25:13
.x_ins:
  mov rax, [gef_reg]
  call insert
  jmp .done

.colour:
  vmulsd xmm0, xmm0, [d_4096]
  vxorpd xmm1, xmm1, xmm1
  xor r13d, r13d
  vucomisd xmm0, xmm1
  jbe .c_have                                     ; <= 0 or NaN: 0
  mov r13d, 4095
  vucomisd xmm0, [d_4095]
  jae .c_have
  vcvttsd2si r13d, xmm0                           ; (truncated)
.c_have:
  lea rcx, [c_count]
  movzx esi, byte [rcx + rdi - 0x1b]              ; the fields (the bits aren't needed any more)
  lea rcx, [c_first]
  movzx r8d, byte [rcx + rdi - 0x1b]              ; the first one's bit, field i * 12
  mov rax, [gef_reg]
.c_loop:
  mov rdx, r13
  mov ecx, 12 << 8
  or ecx, r8d
  call insert
  add r8d, 12
  dec esi
  jnz .c_loop
  jmp .done

.raw2:
  mov r13, rsi
  shr r13, 4
  and r13d, 0xfff
  jmp .rep3
.raw3:
  movsxd r13, esi                                 ; the low word, signed
  sar r13, 4
  test r13, r13
  jns .r3_pos
  xor r13d, r13d
.r3_pos:
  cmp r13, 0xfff
  jle .rep3
  mov r13d, 0xfff
.rep3:
  mov rax, [gef_reg]
  xor r8d, r8d
.rep_loop:
  mov rdx, r13
  mov ecx, 12 << 8
  or ecx, r8d
  call insert
  add r8d, 12
  cmp r8d, 36
  jb .rep_loop

.done:
  mov [gef_reg], rax
  test ebx, 0x8000                                ; SEND
  jz .out
  test ebx, 0x10000
  jnz .out                                        ; (the MPG side isn't the raster's)
  FIELD ecx, ebx, 3, 0x7f                         ; reg
  mov rdx, rax
  call WORD_OUT
.out:
  add rsp, 32
  pop r13
  pop r12
  pop rdi
  pop rsi
  pop rbx
  ret

%ifndef GEF_W
PIPE_STATE_FITS PS_GEF
%endif
