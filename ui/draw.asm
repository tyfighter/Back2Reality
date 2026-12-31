;
; draw.asm - the interface's drawing: boxes, letters, icons and images as a list for the card
;
; ══════════════════════════════════════════════════════════════════════════════════════════════
;  All that is drawn is boxes (ui.inc quad_t, 32 bytes): filled, or their border alone, with round
;  corners; a letter or an icon, whose shape lies in the atlas, a picture of all of them; an image,
;  such as a machine's last screen.  A paint lists them anew (d_*), and vulkan.asm shows the list.
;  Letters' shapes come from DirectWrite (text.asm), icons' from our own paths (icons.asm), each once.
;
;  One thread: the interface's.
; ══════════════════════════════════════════════════════════════════════════════════════════════
;

%define DRAW_HERE 1
%include "ui.inc"
%include "icons.inc"

global dr_theme, dr_hue, dr_full
global d_box, d_foot, d_glyphs, d_mask, d_image, d_clip, at_put, at_reset
global v_scale, v_fade, clip_now, th_now, quads_n, batches, batch_n, px_eax, px_ecx

extern quads, at_copy, dr_dev                     ; (vulkan.asm)

SHELVES   equ 96                                  ; heights of shelves in the atlas: 4, 8, 12 ... 384 pixels

section .rdata
align 8, db 0
; the colours: ui.inc's C_* in their order, dark's and light's.  BASE is the window, LAYER what lies
; on it, STRIP the bar of tabs.  The accent is Windows' own (dr_theme's caller gives it).
th_dark:     dd 0xff202020, 0xff282828, 0xff323232, 0xff2d2d2d, 0xff3d3d3d, 0x16ffffff, 0xffffffff, 0xffc8c8c8
             dd 0xffa0a0a0, 0xff373737, 0xff454545, 0x11ffffff, 0xff2c2c2c, 0xff2b2b2b, 0xff8d8d8d
             dd 0xff474747, 0xff191919, 0xff6ccb5f, 0xfff2c661, 0xffff99a4, 0xffdfdedc, 0xffa6a5a1, 0xff111111, 0
             times C_N - ($ - th_dark) / 4 db 0   ; (one for each name)
th_light:    dd 0xfff3f3f3, 0xfffafafa, 0xffffffff, 0xfff7f7f7, 0xffe3e3e3, 0x13000000, 0xff1b1b1b, 0xff565656
             dd 0xff686868, 0xfffdfdfd, 0xffd3d3d3, 0x0d000000, 0xfff9f9f9, 0xffffffff, 0xff868686
             dd 0xffc9c9c9, 0xffe6e6e6, 0xff0f7b0f, 0xff8a5300, 0xffc42b1c, 0xff413f3d, 0xff413f3d, 0xffffffff, 0
             times C_N - ($ - th_light) / 4 db 0
; a machine's page takes the machine's colour: what is filled with it, its lines in dark and in light
hues:        dd 0xff7d7266, 0xffd6cbbd, 0xff6d6257        ; the POWER Series,
             dd 0xffc02a47, 0xffff8398, 0xffa51f3b        ;   the Crimson,
             dd 0xff6f5cc0, 0xffa99af2, 0xff5b4a9e        ;   the Onyx

section .bss
alignb 16
v_scale:     resd 1                               ; pixels a unit, times 65536: of the view being drawn
v_fade:      resd 1                               ; how opaque what is drawn is, 256: fully
dr_full:     resd 1                               ; 1: the atlas ran full in this paint, so paint again
quads_n:     resd 1                               ; how many boxes the list has,
batch_n:     resd 1                               ;   and how many batches: from which box on (a qword) and with
batches:     resq 2 * BATCHES                     ;   which image (0: none yet)
clip_now:    resq 1                               ; the clip, as quad_t.clip
th_now:      resd C_N                             ; the colours in use
shelf_x:     resd SHELVES                         ; the atlas' shelves, one open for each height: where the next
shelf_y:     resd SHELVES                         ;   shape goes
shelf_end:   resd 1                               ; the first line below all shelves
th_accent:   resd 8                              ; Windows' accent, its lightest tone to its darkest
th_dark_on:  resd 1                               ; 1: dark

section .text

px_eax:                                           ; PX's (ui.inc): units -> pixels
  PX_AT eax, eax
  ret
px_ecx:
  PX_AT ecx, ecx
  ret

; ── the colours ───────────────────────────────────────────────────────────────────────────────
; dr_theme(ecx = 1: dark, 0: light, rdx = Windows' accent: 8 colours 0xAABBGGRR, its lightest tone first, or
; 0: as before)
dr_theme:
  mov [th_dark_on], ecx
  test rdx, rdx
  jz .table
  xor eax, eax
  lea r9, [th_accent]
.tone:                                            ; red and blue change places
  mov r8d, [rdx + rax * 4]
  bswap r8d
  shr r8d, 8
  or r8d, 0xff000000
  mov [r9 + rax * 4], r8d
  inc eax
  cmp eax, 8
  jb .tone
.table:
  lea r8, [th_light]
  lea rax, [th_dark]
  test ecx, ecx
  cmovnz r8, rax
  lea r9, [th_now]
  xor eax, eax
.copy:
  mov edx, [r8 + rax * 4]
  mov [r9 + rax * 4], edx
  inc eax
  cmp eax, C_N
  jb .copy
  or ecx, -1

; dr_hue(ecx = PIC_*: whose colour the accent is, -1: Windows')
dr_hue:
  cmp dword [th_dark_on], 0
  setne r8b
  movzx r8d, r8b
  test ecx, ecx
  js .windows
  mov eax, ecx
  sub eax, PIC_RACK
  cmovns ecx, eax
  lea ecx, [rcx + rcx * 2]
  lea r9, [hues]
  lea r9, [r9 + rcx * 4]
  mov eax, [r9]
  mov [th_now + C_ACC * 4], eax
  or dword [th_now + C_ACCTX * 4], -1
  xor r8d, 1
  mov eax, [r9 + r8 * 4 + 4]
  mov [th_now + C_HUE * 4], eax
  ret
.windows:                                         ; its lighter tones in dark, a darker one in light
  mov eax, [th_accent + 4 * 4]
  mov edx, eax
  or r9d, -1
  test r8d, r8d
  jz .set
  mov eax, [th_accent + 1 * 4]
  mov edx, [th_accent]
  mov r9d, 0xff111111
.set:
  mov [th_now + C_ACCTX * 4], r9d
  test eax, eax
  jz .none                                        ; (never told: the table's)
  mov [th_now + C_ACC * 4], eax
  mov [th_now + C_HUE * 4], edx
.none:
  ret

; ── drawing ───────────────────────────────────────────────────────────────────────────────────
; QUAD: r10 = the list's next quad with its clip, colour edx, .none if there is no more room (uses rax, r11)
%macro QUAD 0
  mov eax, [quads_n]
  cmp eax, QUADS
  jae .none
  mov r10d, eax
  shl r10, 5
  add r10, [quads]
  inc eax
  mov [quads_n], eax
  mov rax, [clip_now]
  mov [r10 + quad_t.clip], rax
  COLOUR eax, edx
  mov [r10 + quad_t.colour], eax
%endmacro
%macro COLOUR 2                                   ; COLOUR register, edx: the colour itself, faded (uses r11)
  mov %1, %2
  cmp %2, 256
  jae %%own
  lea r11, [th_now]
  mov %1, [r11 + rdx * 4]
%%own:
  mov r11d, [v_fade]
  cmp r11d, 256
  je %%full
  push rdx
  mov edx, %1
  shr edx, 24
  imul edx, r11d
  shr edx, 8
  shl edx, 24
  and %1, 0xffffff
  or %1, edx
  pop rdx
%%full:
%endmacro

; d_box(rcx = box_t, edx = its colour, r8d = its corners' radius, units, and SQUARE_* corners that stay square,
; r9d = its border's width, units, 0: filled)
d_box:
  QUAD
  movups xmm0, [rcx]
  packssdw xmm0, xmm0
  movq [r10 + quad_t.box], xmm0
  mov byte [r10 + quad_t.kind], Q_BOX
  mov eax, r8d
  shr eax, 8
  xor eax, 15
  mov [r10 + quad_t.corners], al
  movzx eax, r8b
  imul eax, [v_scale]
  add eax, 0x8000
  shr eax, 16
  mov [r10 + quad_t.radius], al
  imul r9d, [v_scale]                             ; a border is at least a pixel wide
  mov eax, r9d
  shr eax, 16
  jnz .width
  test r9d, r9d
  setnz al
.width:
  mov [r10 + quad_t.width], al
.none:
  ret

; d_foot(rcx = box_t, edx = colour, r8d = 0, 1): the box without the quarter of a circle around its upper left
; or upper right corner: the feet of the tab in front
d_foot:
  QUAD
  movups xmm0, [rcx]
  packssdw xmm0, xmm0
  movq [r10 + quad_t.box], xmm0
  mov byte [r10 + quad_t.kind], Q_FOOT
  mov [r10 + quad_t.corners], r8b
.none:
  ret

; d_mask(rcx = box_t, edx = colour, r8 = mask_t, r9d = Q_MASK, or Q_PICTURE and only how opaque the colour is counts): an
; icon or a picture in the middle of the box
d_mask:
  test r8, r8
  jz .none
  QUAD
  movsx eax, word [r8 + mask_t.w]
  mov r11d, [rcx + box_t.l]
  add r11d, [rcx + box_t.r]
  sub r11d, eax
  sar r11d, 1
  mov [r10 + quad_t.box], r11w
  add r11d, eax
  mov [r10 + quad_t.box + 4], r11w
  movsx eax, word [r8 + mask_t.h]
  mov r11d, [rcx + box_t.t]
  add r11d, [rcx + box_t.b]
  sub r11d, eax
  sar r11d, 1
  mov [r10 + quad_t.box + 2], r11w
  add r11d, eax
  mov [r10 + quad_t.box + 6], r11w
  mov eax, [r8 + mask_t.at]
  mov [r10 + quad_t.at], eax
  mov [r10 + quad_t.kind], r9b
.none:
  ret

; d_glyphs(rcx = run_t (ui.inc), edx = colour, r8d, r9d = where its upper left corner is): a text's letters
d_glyphs:
  push rbx
  push rsi
  COLOUR ebx, edx
  mov esi, [rcx + run_t.n]
  mov eax, [quads_n]
  mov r10d, QUADS
  sub r10d, eax
  cmp esi, r10d                                   ; (as many as there is room for)
  cmova esi, r10d
  test esi, esi
  jz .out
  mov r10d, eax
  shl r10, 5
  add r10, [quads]
  add eax, esi
  mov [quads_n], eax
  movzx r8d, r8w
  shl r9d, 16
  or r8d, r9d
  movd xmm4, r8d                                  ; x and y
  mov r11, [clip_now]
  add rcx, run_t_size
.glyph:
  movq xmm0, [rcx + glyph_t.x]                    ; x, y, w, h
  paddw xmm0, xmm4
  pshuflw xmm1, xmm0, 0x44                        ; x, y, x, y
  psrlq xmm0, 32
  psllq xmm0, 32                                  ; 0, 0, w, h
  paddw xmm0, xmm1
  movq [r10 + quad_t.box], xmm0
  mov [r10 + quad_t.clip], r11
  mov [r10 + quad_t.colour], ebx
  mov dword [r10 + quad_t.kind], Q_TEXT
  mov eax, [rcx + glyph_t.at]
  mov [r10 + quad_t.at], eax
  add rcx, glyph_t_size
  add r10, quad_t_size
  dec esi
  jnz .glyph
.out:
  pop rsi
  pop rbx
  ret

; d_image(rcx = box_t, rdx = dr_image's image, r8d = the corners' radius, units): the image, as large as the box
d_image:
  push rbx
  mov rbx, rdx
  mov rax, [dr_dev]                               ; (one of a lost device: nothing is left of it)
  cmp [rdx + 32], rax
  jne .none
  or edx, -1
  QUAD
  movups xmm0, [rcx]
  packssdw xmm0, xmm0
  movq [r10 + quad_t.box], xmm0
  mov byte [r10 + quad_t.kind], Q_IMAGE
  mov byte [r10 + quad_t.corners], 15
  mov byte [r10 + quad_t.width], 0
  imul r8d, [v_scale]
  shr r8d, 16
  mov [r10 + quad_t.radius], r8b
  mov eax, [batch_n]                              ; the card gets the images one by one
  lea r11, [batches]
  mov r9d, eax
  shl r9d, 4
  cmp qword [r11 + r9 - 8], 0
  je .set
  cmp [r11 + r9 - 8], rbx
  je .none
  cmp eax, BATCHES
  jae .none
  mov ecx, [quads_n]
  dec ecx
  mov [r11 + r9], rcx
  add r9d, 16
  inc eax
  mov [batch_n], eax
.set:
  mov [r11 + r9 - 8], rbx
.none:
  pop rbx
  ret

; d_clip(rcx = box_t) -> rax = the clip there was: from here on only what is in the box is drawn, and in the clip
; there was.  To go back: mov [clip_now], that
d_clip:
  movups xmm0, [rcx]
  packssdw xmm0, xmm0
  mov rax, [clip_now]
  movq xmm1, rax
  movaps xmm2, xmm0
  pmaxsw xmm0, xmm1                               ; left and top: the larger ones,
  pminsw xmm2, xmm1                               ;   right and bottom: the smaller ones
  psrlq xmm2, 32
  punpckldq xmm0, xmm2
  movq [clip_now], xmm0
  ret

; ── the atlas ─────────────────────────────────────────────────────────────────────────────────
; Shapes of about the same height stand on a shelf; a full shelf is left behind for a new one below all.
at_reset:
  lea rdx, [shelf_x]
  mov ecx, SHELVES
.shelf:
  mov dword [rdx], ATLAS                          ; (full)
  add rdx, 4
  dec ecx
  jnz .shelf
  mov dword [shelf_end], 0
  ret

; at_put(rcx = a shape, a byte a pixel, edx = how wide, r8d = how high, at most 384, r9d = bytes a row) -> eax = where it
; is in the atlas, x and y above; and in this paint nothing right if it didn't fit (dr_full = 1)
FN at_put, 32 + 16, rbx, rsi, rdi, r12
  mov rsi, rcx
  mov ebx, edx
  mov [rsp + 40], edx
  mov edi, r8d
  mov r12d, r9d
  lea eax, [r8 - 1]
  shr eax, 2                                      ; its shelf
  lea r10, [shelf_x]
  lea r11, [shelf_y]
  mov ecx, [r10 + rax * 4]
  add ecx, ebx
  cmp ecx, ATLAS
  jb .place
  lea r9d, [rax * 4 + 4]                          ; a new one
  mov ecx, [shelf_end]
  add r9d, ecx
  cmp r9d, ATLAS
  ja .full
  mov [shelf_end], r9d
  mov [r11 + rax * 4], ecx
  and dword [r10 + rax * 4], 0
.place:
  mov ecx, [r10 + rax * 4]                        ; x
  mov edx, [r11 + rax * 4]                        ; y
  add [r10 + rax * 4], ebx
  shl edx, 16
  lea ebx, [rdx + rcx]
  mov rcx, rsi
  mov edx, ebx
  mov r8d, edi
  shl r8d, 16
  or r8d, [rsp + 40]
  mov r9d, r12d
  call at_copy
  mov eax, ebx
  OUT
.full:
  mov dword [dr_full], 1
  xor eax, eax
FNEND
