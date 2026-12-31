;
; text.asm - the interface's letters, by DirectWrite
;
; ══════════════════════════════════════════════════════════════════════════════════════════════
;  DirectWrite lays a text out (which letters, how far apart, where a line ends), and gives each letter's
;  shape as a small gray picture.  We keep both: a shape lies in the atlas from its first use on, at four
;  places between two pixels, and a text that was laid out once is found again by its words, so
;  that a paint of a page whose texts were there before asks DirectWrite nothing.  When a table or
;  the atlas is full all of it is forgotten (tx_reset), and the page painted once more.
; ══════════════════════════════════════════════════════════════════════════════════════════════
;

%define STYLES_HERE 1
%define TEXT_HERE 1
%include "ui.inc"
%include "ptrs.inc"                               ; (sys/: ADDRS, NUMS)

global tx_start, tx_reset, tx_run, tx_width, tx_height, tx_caret, tx_hit, tx_boxes, d_text, mask_find

extern LoadLibraryA, GetProcAddress
extern at_put, at_reset, dr_full

MASKS     equ 8192                                ; how many shapes (a power of two; 6000 are used),
RUNS      equ 4096                                ;   texts,
RUN_BYTES equ 2 << 20                             ;   and what those take
FACES     equ 64
LETTER    equ 256                                 ; the largest letter, pixels both ways

struc style_t
  .family: resb 1
  .size:   resb 1
  .line:   resb 1
  .pad:    resb 1
  .weight: resd 1
endstruc

section .rdata
align 8, db 0
iid_factory2: dd 0x0439fc60                       ; IDWriteFactory2
              dw 0xca44, 0x4994
              db 0x8d, 0xee, 0x3a, 0x9a, 0xf7, 0xb7, 0x32, 0xec
; the families: Windows 11's, and Windows 10's in its place
families:     ADDRS w_text, w_ui, w_display, w_ui, w_small, w_ui, w_mono, w_consolas
; how far below a line's middle its letters stand, by family, as a part of their size: (ascent - descent) / 2
stand:        dd 0.414, 0.414, 0.414, 0.347
renderer:     ADDRS renderer_vt                      ; our IDWriteTextRenderer: DirectWrite draws a
                                                     ; layout through it
renderer_vt:  ADDRS rn_query, rn_count, rn_count, rn_snap, rn_transform, rn_scale, rn_letters, rn_nothing, rn_nothing, rn_object
trimming:     dd 1, 0, 0                          ; a text that is too long is cut at a letter
one:          dd 1.0
four:         dd 4.0
quarter:      dd 0.25
half:         dd 0.5
endless:      dd 100000.0
sixteenth:    dd 0.0000152587890625               ; 1 / 65536
prime:        dq 0x100000001b3                    ; FNV-1a's
basis:        dq 0xcbf29ce484222325
styles:       STYLES
s_dwrite:     db "dwrite.dll", 0
s_create:     db "DWriteCreateFactory", 0
WSTR w_text,     "Segoe UI Variable Text"
WSTR w_display,  "Segoe UI Variable Display"
WSTR w_small,    "Segoe UI Variable Small"
WSTR w_ui,       "Segoe UI"
WSTR w_mono,     "Cascadia Mono"
WSTR w_consolas, "Consolas"
WSTR w_en,       "en-us"

BOXES_N       equ 64                              ; so many lines of a text can be chosen

section .bss
alignb 16
range:        resb BOXES_N * 36                   ; DWRITE_HIT_TEST_METRICS
alignb 16
dw_factory:   resq 1
dw_fonts:     resq 1
formats:      resq T_N                            ; an IDWriteTextFormat for each style
family_name:  resq 4
faces:        resq FACES                          ; the font faces in use: a shape is known by its face's address
faces_n:      resd 1
tx_scale:     resd 1                              ; pixels a unit
run_now:      resq 1                              ; the text being laid out: its run_t,
run_glyph:    resq 1                              ;   and where its next letter goes
runs_used:    resq 1                              ; how much of runs_mem
runs_n:       resd 1
masks_n:      resd 1
masks_ptr:    array MASKS * mask_t_size
runs_ptr:     array RUNS * 2 * 8                  ; a text's key, and its run_t (0: free)
runs_mem_ptr: array RUN_BYTES
shape_ptr:    array LETTER * LETTER

section .text

; ── the start ─────────────────────────────────────────────────────────────────────────────────
; tx_start() -> eax = 1; 0: there is no DirectWrite, or too old a one (before Windows 8.1)
FN tx_start, 32 + 64, rbx, rsi, rdi
  mov eax, 1
  cmp qword [dw_factory], 0
  jne .out
  lea rcx, [s_dwrite]
  call LoadLibraryA
  mov rcx, rax
  lea rdx, [s_create]
  call GetProcAddress
  test rax, rax
  jz .no
  xor ecx, ecx                                    ; (one factory for the process)
  lea rdx, [iid_factory2]
  lea r8, [dw_factory]
  call rax
  test eax, eax
  js .no
  mov rcx, [dw_factory]
  lea rdx, [dw_fonts]
  xor r8d, r8d
  COM 3                                           ; GetSystemFontCollection
  xor ebx, ebx
.family:
  lea rax, [families]
  mov ecx, ebx
  shl ecx, 4
  add rax, rcx
  mov rsi, [rax]
  mov rdi, [rax + 8]
  mov rcx, [dw_fonts]
  mov rdx, rsi
  lea r8, [rsp + 72]
  lea r9, [rsp + 76]
  and dword [r9], 0
  COM 5                                           ; FindFamilyName
  cmp dword [rsp + 76], 0
  cmove rsi, rdi
  lea rax, [family_name]
  mov [rax + rbx * 8], rsi
  inc ebx
  cmp ebx, 4
  jb .family
  xor ebx, ebx
.style:
  lea rsi, [styles]
  lea rsi, [rsi + rbx * 8]
  movzx eax, byte [rsi + style_t.family]
  lea rdx, [family_name]
  mov rdx, [rdx + rax * 8]
  mov rcx, [dw_factory]
  xor r8d, r8d
  mov r9d, [rsi + style_t.weight]
  and dword [rsp + 32], 0                         ; upright,
  mov dword [rsp + 40], 5                         ;   of its usual width
  movzx eax, byte [rsi + style_t.size]
  cvtsi2ss xmm0, eax
  movss [rsp + 48], xmm0
  lea rax, [w_en]
  mov [rsp + 56], rax
  lea rdi, [formats]
  lea rdi, [rdi + rbx * 8]
  mov [rsp + 64], rdi
  COM 15                                          ; CreateTextFormat
  test eax, eax
  js .no
  mov rcx, [rdi]
  mov edx, 1                                      ; one line
  COM 5                                           ; SetWordWrapping
  mov rcx, [rdi]
  mov edx, 1                                      ; all lines of one height
  movzx eax, byte [rsi + style_t.line]
  cvtsi2ss xmm2, eax
  movzx eax, byte [rsi + style_t.size]
  cvtsi2ss xmm3, eax
  movzx eax, byte [rsi + style_t.family]
  lea r8, [stand]
  mulss xmm3, [r8 + rax * 4]
  movss xmm0, xmm2
  mulss xmm0, [half]
  addss xmm3, xmm0
  COM 10                                          ; SetLineSpacing
  mov rcx, [dw_factory]
  mov rdx, [rdi]
  lea r8, [rsp + 80]
  and qword [r8], 0
  COM 20                                          ; CreateEllipsisTrimmingSign
  mov rcx, [rdi]
  lea rdx, [trimming]
  mov r8, [rsp + 80]
  COM 9                                           ; SetTrimming
  mov rcx, [rsp + 80]
  test rcx, rcx
  jz .next
  COM 2                                           ; (the format keeps it)
.next:
  inc ebx
  cmp ebx, T_N
  jb .style
  mov eax, 1
.out:
  OUT
.no:
  xor eax, eax
FNEND

; tx_reset: forgets all letters and texts, the atlas with them
FN tx_reset, 32, rbx, rdi
  call at_reset
  mov rdi, [masks_ptr]
  mov ecx, MASKS * mask_t_size / 8
  xor eax, eax
  rep stosq
  mov rdi, [runs_ptr]
  mov ecx, RUNS * 2
  rep stosq
  mov [masks_n], eax
  mov [runs_n], eax
  mov [runs_used], rax
  xor ebx, ebx
.face:
  cmp ebx, [faces_n]
  jae .done
  lea rax, [faces]
  mov rcx, [rax + rbx * 8]
  COM 2
  inc ebx
  jmp .face
.done:
  and dword [faces_n], 0
FNEND

; mask_find(rcx, rdx = a shape's key) -> rax = its mask_t; ZF set: it is new, and still to be made.  When there is
; no room for more this paint is lost (dr_full = 1)
mask_find:
  mov rax, rcx
  mov r10, 0x9e3779b97f4a7c15
  imul rax, r10
  xor rax, rdx
  imul rax, r10
  shr rax, 64 - 13
%if MASKS != 1 << 13
  %error the shift above is for 8192 shapes
%endif
  mov r11, [masks_ptr]
.probe:
  mov r10d, eax
  shl r10d, 5
  add r10, r11
  cmp [r10 + mask_t.key0], rcx
  jne .other
  cmp [r10 + mask_t.key1], rdx
  je .found
.other:
  cmp qword [r10 + mask_t.key0], 0
  je .new
  inc eax
  and eax, MASKS - 1
  jmp .probe
.found:
  mov rax, r10
  or r10d, 1                                      ; (ZF clear)
  ret
.new:
  mov rax, r10
  cmp dword [masks_n], MASKS * 3 / 4
  jae .full
  inc dword [masks_n]
  mov [rax + mask_t.key0], rcx
  mov [rax + mask_t.key1], rdx
  xor r10d, r10d
  ret
.full:
  mov dword [dr_full], 1
  or r10d, 1                                      ; (an empty one)
  ret

; ── laying out ────────────────────────────────────────────────────────────────────────────────
; layout(rcx = text, edx = T_*, r8d = the width there is, pixels, 0: no end) -> rax = its IDWriteTextLayout, or 0
FN layout, 32 + 48, rbx, rsi
  mov rsi, rcx
  mov ebx, edx
  mov eax, [v_scale]
  cvtsi2ss xmm1, eax
  mulss xmm1, [sixteenth]
  movss [tx_scale], xmm1
  movss xmm0, [endless]
  movss [rsp + 40], xmm0
  test r8d, r8d
  jz .width
  cvtsi2ss xmm0, r8d
  divss xmm0, xmm1
.width:
  movss [rsp + 32], xmm0
  xor r8d, r8d
.length:
  cmp word [rcx + r8 * 2], 0
  je .have
  inc r8d
  jmp .length
.have:
  mov rcx, [dw_factory]
  mov rdx, rsi
  mov eax, ebx
  and eax, T_STYLE
  lea r9, [formats]
  mov r9, [r9 + rax * 8]
  lea rax, [rsp + 64]
  and qword [rax], 0
  mov [rsp + 48], rax
  COM 18                                          ; CreateTextLayout
  test ebx, T_WRAP
  jz .out
  mov rcx, [rsp + 64]
  test rcx, rcx
  jz .out
  xor edx, edx
  COM 5                                           ; SetWordWrapping: at words
.out:
  mov rax, [rsp + 64]
FNEND

; tx_run(rcx = text, edx = T_*, r8d = the width there is, pixels, 0: no end) -> rax = its run_t: cut short with an
; ellipsis, or with T_WRAP in lines; 0: it can't be
FN tx_run, 32 + 64, rbx, rsi, rdi, r12, r13
  mov rsi, rcx
  mov edi, edx
  and edi, T_WRAP | T_STYLE
  mov r12d, r8d
  mov rax, [basis]
  mov r9, [prime]
.hash:
  movzx r10d, word [rcx]
  add rcx, 2
  xor rax, r10
  imul rax, r9
  test r10d, r10d
  jnz .hash
  mov r10d, [v_scale]
  xor rax, r10
  imul rax, r9
  xor rax, r12
  imul rax, r9
  xor rax, rdi
  imul rax, r9
  mov r13, rax                                    ; its key
  shr rax, 64 - 12
%if RUNS != 1 << 12
  %error the shift above is for 4096 texts
%endif
  mov rbx, [runs_ptr]
.probe:
  mov edx, eax
  shl edx, 4
  cmp qword [rbx + rdx + 8], 0
  je .new
  cmp [rbx + rdx], r13
  je .found
  inc eax
  and eax, RUNS - 1
  jmp .probe
.found:
  mov rax, [rbx + rdx + 8]
  OUT
.new:
  add rbx, rdx
  cmp dword [runs_n], RUNS * 3 / 4
  jae .full
  mov rcx, rsi
  mov edx, edi
  mov r8d, r12d
  call layout
  test rax, rax
  jz .out
  mov rsi, rax
  mov rcx, rax
  lea rdx, [rsp + 40]
  COM 60                                          ; GetMetrics
  mov rax, [runs_used]
  cmp rax, RUN_BYTES - 65536
  ja .nomem
  mov rdi, [runs_mem_ptr]
  add rdi, rax
  mov [rbx], r13
  mov [rbx + 8], rdi
  inc dword [runs_n]
  movss xmm0, [rsp + 40 + 8]                      ; its width, upwards to whole pixels
  mulss xmm0, [tx_scale]
  addss xmm0, [almost]
  cvttss2si eax, xmm0
  mov [rdi + run_t.w], eax
  movss xmm0, [rsp + 40 + 16]
  mulss xmm0, [tx_scale]
  cvtss2si eax, xmm0
  mov [rdi + run_t.h], eax
  mov eax, [rsp + 40 + 32]
  mov [rdi + run_t.lines], eax
  and dword [rdi + run_t.n], 0
  mov [run_now], rdi
  lea rax, [rdi + run_t_size]
  mov [run_glyph], rax
  mov rcx, rsi
  xor edx, edx
  lea r8, [renderer]
  xorps xmm3, xmm3
  and dword [rsp + 32], 0
  COM 58                                          ; Draw: rn_letters below
  mov rax, [run_glyph]
  mov rcx, [runs_mem_ptr]
  sub rax, rcx
  add rax, 15
  and rax, ~15
  mov [runs_used], rax
  mov rcx, rsi
  COM 2
  mov rax, rdi
.out:
  OUT
.nomem:
  mov rcx, rsi
  COM 2
.full:
  mov dword [dr_full], 1
  xor eax, eax
FNEND
section .rdata
almost:       dd 0.99
section .text

; ── our IDWriteTextRenderer ───────────────────────────────────────────────────────────────────
rn_query:                                         ; (this, interface, where): DirectWrite asks for newer ones
  mov qword [r8], 0
  mov eax, 0x80004002                             ; E_NOINTERFACE
  ret
rn_count:                                         ; AddRef, Release
  mov eax, 1
  ret
rn_snap:                                          ; IsPixelSnappingDisabled(this, context, answer)
  and dword [r8], 0
  xor eax, eax
  ret
rn_transform:                                     ; GetCurrentTransform(this, context, matrix)
  mov dword [r8], __?float32?__(1.0)
  and dword [r8 + 4], 0
  and dword [r8 + 8], 0
  mov dword [r8 + 12], __?float32?__(1.0)
  and qword [r8 + 16], 0
  xor eax, eax
  ret
rn_scale:                                         ; GetPixelsPerDip(this, context, scale)
  mov eax, [tx_scale]
  mov [r8], eax
  xor eax, eax
  ret
rn_nothing:                                       ; DrawUnderline, DrawStrikethrough
  xor eax, eax
  ret

; DrawInlineObject(this, context, x, y, object, sideways, right to left, effect): the ellipsis, which draws itself
FN rn_object, 32 + 32
  mov r8, rcx
  movss [rsp + 32], xmm3                          ; y
  mov eax, [rsp + %$args + 6 * 8]
  mov [rsp + 40], eax
  mov eax, [rsp + %$args + 7 * 8]
  mov [rsp + 48], eax
  mov rax, [rsp + %$args + 8 * 8]
  mov [rsp + 56], rax
  mov rcx, [rsp + %$args + 5 * 8]
  movss xmm3, xmm2                                ; x
  COM 3                                           ; Draw(object, context, renderer, x, y, ...)
  xor eax, eax
FNEND

; DrawGlyphRun(this, context, x, y, mode, DWRITE_GLYPH_RUN, description, effect): letters, which are put at the
; end of the run
struc dgr_t                                       ; DWRITE_GLYPH_RUN
  .face:     resq 1
  .size:     resd 1
  .n:        resd 1
  .index:    resq 1
  .advance:  resq 1
  .offset:   resq 1
  .sideways: resd 1
  .level:    resd 1
endstruc
FN rn_letters, 32 + 48, rbx, rsi, rdi, r12, r13, r14, r15
  mov rsi, [rsp + %$args + 6 * 8]
  movss xmm4, [tx_scale]
  mulss xmm2, xmm4
  movss [rsp + 32], xmm2                          ; the pen, pixels
  mulss xmm3, xmm4
  cvtss2si r13d, xmm3                             ; its line: a whole one
  mulss xmm4, [rsi + dgr_t.size]
  movss [rsp + 36], xmm4                          ; the letters' size, pixels
  ; the face, kept from its first use on, so that its address stays its own
  mov rbx, [rsi + dgr_t.face]
  lea rdx, [faces]
  xor eax, eax
.face:
  cmp eax, [faces_n]
  jae .newface
  cmp [rdx + rax * 8], rbx
  je .letters
  inc eax
  jmp .face
.newface:
  cmp eax, FACES
  jae .toomany
  mov [rdx + rax * 8], rbx
  inc dword [faces_n]
  mov rcx, rbx
  COM 1                                           ; AddRef
.letters:
  mov r15, [run_glyph]
  xor edi, edi
.letter:
  cmp edi, [rsi + dgr_t.n]
  jae .out
  mov rax, [runs_mem_ptr]
  lea rax, [rax + RUN_BYTES - glyph_t_size]
  cmp r15, rax
  ja .toomany
  movss xmm0, [rsp + 32]
  mov rax, [rsi + dgr_t.offset]
  test rax, rax
  jz .place
  movss xmm1, [rax + rdi * 8]
  mulss xmm1, [tx_scale]
  addss xmm0, xmm1
.place:
  mulss xmm0, [four]
  cvtss2si r12d, xmm0                             ; where, in quarters of a pixel
  mov rax, [rsi + dgr_t.index]
  movzx edx, word [rax + rdi * 2]
  mov eax, r12d
  and eax, 3
  shl eax, 16
  or edx, eax
  mov eax, [rsp + 36]
  shl rax, 32
  or rdx, rax                                     ; its key: its number, that quarter, its size
  mov rcx, rbx
  call mask_find
  mov r14, rax
  jnz .have
  mov rcx, rbx
  mov rdx, rax
  call letter_make
.have:
  mov eax, [r14 + mask_t.w]                       ; (and .h)
  test ax, ax
  jz .step                                        ; a space
  mov [r15 + glyph_t.w], eax
  sar r12d, 2
  add r12w, [r14 + mask_t.x]
  mov [r15 + glyph_t.x], r12w
  mov eax, r13d
  add ax, [r14 + mask_t.y]
  mov [r15 + glyph_t.y], ax
  mov eax, [r14 + mask_t.at]
  mov [r15 + glyph_t.at], eax
  add r15, glyph_t_size
  mov rax, [run_now]
  inc dword [rax + run_t.n]
.step:
  mov rax, [rsi + dgr_t.advance]
  movss xmm0, [rax + rdi * 4]
  mulss xmm0, [tx_scale]
  addss xmm0, [rsp + 32]
  movss [rsp + 32], xmm0
  inc edi
  jmp .letter
.toomany:
  mov dword [dr_full], 1
.out:
  mov [run_glyph], r15
  xor eax, eax
FNEND

; letter_make(rcx = font face, rdx = its mask_t, with its key): the letter's shape, into the atlas
FN letter_make, 32 + 48 + dgr_t_size + 48, rbx, rsi, rdi
%define RUN_ rsp + 80
%define BOX_ rsp + 80 + dgr_t_size
  mov rbx, rdx
  mov [RUN_ + dgr_t.face], rcx
  mov eax, [rbx + mask_t.key1 + 4]
  mov [RUN_ + dgr_t.size], eax
  mov dword [RUN_ + dgr_t.n], 1
  lea rax, [rbx + mask_t.key1]
  mov [RUN_ + dgr_t.index], rax
  xor eax, eax
  mov [RUN_ + dgr_t.advance], rax
  mov [RUN_ + dgr_t.offset], rax
  mov [RUN_ + dgr_t.sideways], rax
  mov rcx, [dw_factory]
  lea rdx, [RUN_]
  xor r8d, r8d
  mov r9d, 5                                      ; NATURAL_SYMMETRIC: smooth both ways
  mov [rsp + 32], eax                             ; its natural widths,
  mov [rsp + 40], eax                             ;   fitted to the pixels' rows if the font says so,
  mov dword [rsp + 48], 1                         ;   in shades of gray
  movzx eax, byte [rbx + mask_t.key1 + 2]
  cvtsi2ss xmm0, eax
  mulss xmm0, [quarter]
  movss [rsp + 56], xmm0
  and dword [rsp + 64], 0
  lea rax, [BOX_ + 16]
  and qword [rax], 0
  mov [rsp + 72], rax
  COM 30                                          ; IDWriteFactory2's CreateGlyphRunAnalysis
  test eax, eax
  js .out
  mov rcx, [BOX_ + 16]
  xor edx, edx
  lea r8, [BOX_]
  COM 3                                           ; GetAlphaTextureBounds
  test eax, eax
  js .free
  mov esi, [BOX_ + box_t.r]
  sub esi, [BOX_ + box_t.l]
  jle .free
  mov edi, [BOX_ + box_t.b]
  sub edi, [BOX_ + box_t.t]
  jle .free
  cmp esi, LETTER
  ja .free
  cmp edi, LETTER
  ja .free
  mov rcx, [BOX_ + 16]
  xor edx, edx
  lea r8, [BOX_]
  mov r9, [shape_ptr]
  mov eax, esi
  imul eax, edi
  mov [rsp + 32], eax
  COM 4                                           ; CreateAlphaTexture
  test eax, eax
  js .free
  mov rcx, [shape_ptr]
  mov edx, esi
  mov r8d, edi
  mov r9d, esi
  call at_put
  mov [rbx + mask_t.at], eax
  mov [rbx + mask_t.w], si
  mov [rbx + mask_t.h], di
  mov eax, [BOX_ + box_t.l]
  mov [rbx + mask_t.x], ax
  mov eax, [BOX_ + box_t.t]
  mov [rbx + mask_t.y], ax
.free:
  mov rcx, [BOX_ + 16]
  COM 2
.out:
FNEND

; ── drawing, measuring ────────────────────────────────────────────────────────────────────────
; d_text(rcx = box_t, rdx = text, r8d = T_*, r9d = colour) -> eax = how wide it is, edx = how high, pixels: one
; line, halfway down the box, cut short where the box ends; with T_WRAP in lines from its top
FN d_text, 32, rbx, rsi, rdi, r12, r13
  mov rbx, rcx
  mov rsi, rdx
  mov edi, r8d
  mov r12d, r9d
  mov r13d, [rbx + box_t.r]
  sub r13d, [rbx + box_t.l]
  jle .none
  test edi, T_WRAP
  jnz .limited
  mov rcx, rdx
  mov edx, edi
  xor r8d, r8d                                    ; (kept once for all widths that it fits in)
  call tx_run
  test rax, rax
  jz .none
  cmp [rax + run_t.w], r13d
  jbe .draw
.limited:
  mov rcx, rsi
  mov edx, edi
  mov r8d, r13d
  call tx_run
  test rax, rax
  jz .none
.draw:
  mov rsi, rax
  mov r8d, [rbx + box_t.l]
  sub r13d, [rsi + run_t.w]
  test edi, T_RIGHT
  jz .notright
  add r8d, r13d
.notright:
  test edi, T_CENTRE
  jz .notcentre
  sar r13d, 1
  add r8d, r13d
.notcentre:
  mov r9d, [rbx + box_t.t]
  test edi, T_WRAP
  jnz .top
  mov eax, [rbx + box_t.b]
  sub eax, r9d
  sub eax, [rsi + run_t.h]
  sar eax, 1
  add r9d, eax
.top:
  mov rcx, rsi
  mov edx, r12d
  call d_glyphs
  mov eax, [rsi + run_t.w]
  mov edx, [rsi + run_t.h]
  OUT
.none:
  xor eax, eax
  xor edx, edx
FNEND

; tx_width(rcx = text, edx = T_*) -> eax = how wide one line of it is, pixels
FN tx_width, 32
  xor r8d, r8d
  call tx_run
  test rax, rax
  jz .out
  mov eax, [rax + run_t.w]
.out:
FNEND

; tx_height(rcx = text, edx = T_*, r8d = the width there is, pixels) -> eax = how high it is in lines, pixels
FN tx_height, 32
  or edx, T_WRAP
  call tx_run
  test rax, rax
  jz .out
  mov eax, [rax + run_t.h]
.out:
FNEND

; tx_caret(rcx = text, edx = T_*, r8d = a letter's number, r9d = how wide its lines are, with T_WRAP) -> eax = where it begins, edx =
; its line's top: pixels from the text's upper left corner
FN tx_caret, 32 + 64, rbx, rsi
  mov esi, r8d
  xor r8d, r8d
  test edx, T_WRAP
  cmovnz r8d, r9d
  call layout
  mov rbx, rax
  xor edx, edx
  test rax, rax
  jz .out
  mov rcx, rax
  mov edx, esi
  xor r8d, r8d                                    ; (its near side)
  lea r9, [rsp + 48]
  lea rax, [rsp + 52]
  mov [rsp + 32], rax
  lea rax, [rsp + 56]
  mov [rsp + 40], rax
  COM 65                                          ; HitTestTextPosition
  movss xmm0, [rsp + 48]
  mulss xmm0, [tx_scale]
  cvtss2si esi, xmm0
  mov rcx, rbx
  movss xmm0, [rsp + 52]
  mulss xmm0, [tx_scale]
  cvtss2si ebx, xmm0
  COM 2
  mov eax, esi
  mov edx, ebx
.out:
FNEND

; tx_hit(rcx = text, edx = T_*, r8d, r9d = pixels from its upper left corner, argument 5 = how wide its lines are, with T_WRAP) -> eax =
; the number of the letter before which a click there puts the caret
FN tx_hit, 32 + 64, rbx, rsi, rdi, r12
  mov esi, r8d
  mov edi, r9d
  mov r12, rcx
  xor r8d, r8d
  test edx, T_WRAP
  cmovnz r8d, [rsp + %$args + 5 * 8]
  call layout
  mov rbx, rax
  test rax, rax
  jz .out
  mov rcx, rax
  cvtsi2ss xmm1, esi
  divss xmm1, [tx_scale]
  cvtsi2ss xmm2, edi
  divss xmm2, [tx_scale]
  lea r9, [rsp + 48]
  lea rax, [rsp + 52]
  mov [rsp + 32], rax
  lea rax, [rsp + 56]
  mov [rsp + 40], rax
  COM 64                                          ; HitTestPoint
  mov esi, [rsp + 56]
  cmp dword [rsp + 48], 0
  je .near
  cmp word [r12 + rsi * 2], 10                    ; (behind a line's end is still that line)
  je .near
  add esi, [rsp + 60]                             ; its far half: after it
.near:
  mov rcx, rbx
  COM 2
  mov eax, esi
.out:
FNEND

; tx_boxes(rcx = text, edx = T_*, r8d = from this letter on, r9d = so many, argument 5 = how wide its lines are, with T_WRAP, argument 6 =
; box_t for as many as BOXES_N) -> eax = how many: what is chosen, a box for each line, from the text's upper left corner
FN tx_boxes, 32 + 48, rbx, rsi, rdi, r12
  mov esi, r8d
  mov edi, r9d
  mov r12, [rsp + %$args + 6 * 8]
  xor r8d, r8d
  test edx, T_WRAP
  cmovnz r8d, [rsp + %$args + 5 * 8]
  call layout
  mov rbx, rax
  test rax, rax
  jz .out
  mov rcx, rax
  mov edx, esi
  mov r8d, edi
  xorps xmm3, xmm3
  xor eax, eax
  mov [rsp + 32], eax
  mov [rsp + 72], eax
  lea rax, [range]
  mov [rsp + 40], rax
  mov dword [rsp + 48], BOXES_N
  lea rax, [rsp + 72]
  mov [rsp + 56], rax
  COM 66                                          ; HitTestTextRange
  mov rcx, rbx
  mov ebx, [rsp + 72]
  mov edi, BOXES_N
  cmp ebx, edi
  cmova ebx, edi
  test eax, eax
  jns .there
  xor ebx, ebx
.there:
  COM 2
  xor ecx, ecx
  lea rdx, [range]
.box:
  cmp ecx, ebx
  jae .all
  movups xmm0, [rdx + 8]                          ; DWRITE_HIT_TEST_METRICS: from the third on: left, top, width, height
  movaps xmm1, xmm0
  movlhps xmm1, xmm1
  xorps xmm2, xmm2
  movlhps xmm2, xmm1                              ; 0, 0, left, top
  addps xmm0, xmm2
  movss xmm1, [tx_scale]
  shufps xmm1, xmm1, 0
  mulps xmm0, xmm1
  cvtps2dq xmm0, xmm0
  movups [r12], xmm0
  add r12, box_t_size
  add rdx, 36
  inc ecx
  jmp .box
.all:
  mov eax, ebx
.out:
FNEND
