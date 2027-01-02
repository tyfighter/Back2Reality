;
; hlex.asm - venice HLE: the X server's drawing, as the JIT renderer's draw records
;
; ════════════════════════════════════════════════════════════════════════════════════════════════
;  The X server's commands are docs/re/hle-x.md's, word by word (re.so's code, the traces, and
;  commands injected into the reference model).  The HLE carries them out as draw records
;  (gfx.inc draw_t) in the JIT renderer's draw list (gfx/hle.asm hle_put -> raster.asm
;  raster_put): raster.comp draws them with the RE's per-pixel rules, and the frame buffer is
;  the JIT's, plane for plane (docs/re-hle.md "X's 2D drawing").  The check is the frame buffer:
;  getest -r with GETEST_HLE writes the records into a .rast, gfxview draws it (-F the planes), and
;  tools/re/fbcmp.py compares it with the JIT's frame of the same trace.
;
;  The state (hle-x.md "The state the commands share"):
;    - GC slots 0-256: u.lo C0 stores a slot's 26 words; u.lo C3 makes a slot the current GC; u.lo
;      C7 overrides one thing in it until the next C3;
;    - a temporary scissor (u.lo C6) that replaces the GC's until its restore form;
;    - stipple slots (u.lo C1) and the current pattern (u.lo C4);
;    - the pixel transfer mode (u.hi 7C, u.hi C4) and a copy waiting for its u.hi FF.
;  Coordinates: X's, y down from the top; the frame buffer's raster rows are H - 1 - y.
;
;  The records:
;    - a solid box: a Fill;
;    - a patterned box (fill styles 2 and 3, a tile): an Edge record with the pattern rows as a
;      stipple (flag 4), its 1 bits in one colour, and for an opaque pattern a second record with
;      the rows inverted in the other;
;    - a glyph (text, 1-bit images): an Edge record with its rows (flag 2), its 1 bits drawn;
;    - PutImage: an Image record a row, the pixels' values or colour indexes;
;    - a copy: a Snap of the source (the copy buffer gets its pixels as they are), then an Image
;      record a destination row whose pixels name the copy buffer's (references).
;  An Edge record's rows and columns are set by its edge functions (gfx/shaders/edgerun.comp
;  edge_row): here E1 = 1/2 and E2 = 1/2 - h pixels rising a pixel a row, so rows 0 .. h - 1 from
;  ys; E3 + E4 = 1/2 and E3 = 1/2 - w rising a pixel a column, so columns 0 .. w - 1 from x0 (the
;  JIT's records, from the GEs, put x0 a pixel to the left: the same pixels).
;
;  Phase 2 (2026-11-27): everything the desktop traces send, and GetImage's pixels (hx_read, from
;  the GPU); since 2026-12-07 ReadDisplay's raw pixel words (hx_read, raw_word) and small
;  circles (u.lo 53 / 54, hx_arc; in no trace).  IRIS GL and OpenGL send u.hi 7C / 87 / 89 / 8B /
;  FF too (rectcopy, lrectwrite, glReadPixels, glCopyPixels, glDrawPixels).  gfx/hle.asm sends
;  u.hi 7C and 8B here only in X's context's bank (h_pixmode, h_image; a GL context's go to
;  gfx/hlegl.asm); reads (u.hi 87, then FF) are answered here for both (hx_read): X's with X's
;  state, a GL context's with the read gfx/hlegl.asm hgl_rdmode describes (its window, read
;  buffer, pixel mode; since 2026-12-01, when newtoy's lrectreads of bank 1 got X's bank 0).
;  Copies (u.hi 89, then FF) are drawn here for both with the current GC's planes (hx_go).  GL's
;  own pixel paths are open (docs/re-hle.md "What it doesn't carry out yet").
; ════════════════════════════════════════════════════════════════════════════════════════════════
;

%include "gfx.inc"
%include "short.inc"                              ; (sys/: shorter instructions)

default rel
bits 64

extern hle_put, vk_read_fb, raw_word, raster_unx
PIPE_EXTERN g_rb_gen                              ; (gfx/vk.asm)
PIPE_EXTERN g_draw_seq                            ; (gfx/raster.asm: the draws recorded so far)
PIPE_EXTERN g_recfg                               ; (gfx/vof.asm: the configuration, gfx.inc recfg)

global hx_screen, hx_gcload, hx_gcsel, hx_gcover, hx_scissor, hx_box1, hx_box4, hx_rect1, hx_rect4
global hx_wplanes, hx_stload, hx_stsel, hx_span1, hx_span4, hx_point1, hx_point8, hx_pointrel
global hx_pointabs, hx_line, hx_text, hx_textbg, hx_glyph, hx_bitmap, hx_arc, hx_pixmode
global hx_rgbmode, hx_copy, hx_image, hx_go, hx_rdrect, hx_read, hx_glyphend, pl_kind, hx_init, hx_sized
global img_hdr, snap_put                          ; (the image records' header and Snap: hlegl.asm's
global scr_w, scr_h, scr_px                       ; too, and X's screen: its getscrbox, its pixels'
                                                  ; words: hgl_sphmode)

GC_SLOTS        equ 257                           ; ids 0 (re.so's nfb GC) to 0x100
GC_WORDS        equ 26                            ; u.lo C0's words 1-26
ST_SLOTS        equ 0x99                          ; stipple ids 1 to 0x98
ST_ROWS         equ 32

; the visual codes the planes follow (u.lo C0 word 6, & 0xFFFFF; hle-x.md's table)
VIS_POPUP       equ 0x18

; an Edge record's edge functions: 2^19 a pixel (gfx/shaders/edgerun.comp)
E_ONE           equ 0x80000
E_HALF          equ 0x40000

IREC_MAX        equ 1 + (FB_XW + IMG_PER - 1) / IMG_PER  ; its entries for a whole row

section .rdata
align 8
d_rd_half:  dq 0.5                                ; (RDK_FLOAT: MAP_COLOR's entry, as af_row's)
f_rd_dscl:  dd 0x2F804028                         ; (RDK_DEPTHF: ge.u's 1 / (D1 - D0) and -D0 / (D1 -
f_rd_dbias: dd 0x3F004018                         ; D0), its context's words 0x14F0 and 0x14F4)
f_rd_2m24:  dd 0x33800000                         ; (RDK_FLOAT: 2^-24, 4096.0, 0.0 and 1.0)
f_rd_4096:  dd 4096.0
f_rd_zero:  dd 0.0
f_rd_one:   dd 1.0
f_rd_sgn:   dd 0x3EFFFFFF                         ; (hx_fint: ge.u's scale of the signed types)
align 4
E6_WORDS    equ 6                                 ; u.lo E6's modes (hx_wplanes): {mode, word, M,
e6_tab:     dd 0x01, 0, 0x00f8, 0, 31, 3          ; constant, the id's mask, its shift}: the
            dd 0x02, 0, 0x0007, 0, 7, 0           ; window ID, the overlay display ID, the clip
            dd 0x11, 1, 0x00fc, 0, 63, 2          ; IDs (main planes, overlay, underlay), X's
            dd 0x12, 2, 0x00f0, 0, 15, 4          ; opaque-normal bits set (C1) and cleared (D1),
            dd 0x14, 2, 0x000e, 0, 7, 1           ; the overlay's flags (D2), the overlay (F2),
            dd 0xc1, 0, 0x3c00, 0x3c00, 0, 0      ; the underlay enable off (F4) and on (E4),
            dd 0xd1, 0, 0x3c00, 0, 0, 0           ; the popup planes (F8)
            dd 0xd2, 0, 0x0300, 0, 0, 0
            dd 0xf2, 3, 0xffff, 0, 0, 0
            dd 0xf4, 2, 0x0001, 0, 0, 0
            dd 0xe4, 2, 0x0001, 1, 0, 0
            dd 0xf8, 0, 0xc000, 0, 0, 0
            dd -1

PIPE_STATE hlex
pm_ttob:    dd 1                                  ; u.hi 7C PM_TTOB: an image's first row is its top
pm_size:    dd 8                                  ; u.hi 7C PM_SIZE: a read's bits a pixel
scr_w:      resd 1                                ; X's screen: u.hi C0's width and height (the
scr_h:      resd 1                                ; frame buffer's until then: hx_init) and its
scr_px:     resd 1                                ; pixel's words (word 2: 16, 32, 64; 0 none yet)
scr_said:   resd 1                                ; 1: there has been a u.hi C0
gc_slots_ptr: array GC_SLOTS * GC_WORDS * 4       ; X's GCs (u.lo C0), by slot,
st_slots_ptr: array ST_SLOTS * ST_ROWS * 4        ; and its stipples (u.lo C1)
pattern:    resd ST_ROWS                          ; the current pattern (u.lo C4), row 0 the top
; the current GC (u.lo C3, then u.lo C7's overrides)
cg_fg:      resd 1
cg_bg:      resd 1
cg_alu:     resd 1
cg_vis:     resd 1                                ; the visual code & 0xFFFFF
cg_ox:      resd 1                                ; the origin for relative commands (win_x / win_y,
cg_oy:      resd 1                                ; or u.lo C7 {5})
cg_fill:    resd 1                                ; fill style: 0 solid, 1 tiled, 2 stippled, 3 opaque
cg_tfg:     resd 1
cg_tbg:     resd 1
cg_cim:     resd 1                                ; cimask
cg_buf:     resd 1                                ; the colour buffer: 0 or 1
cg_color:   resd 1                                ; what a solid fill fills with
cg_wpx:     resd 1                                ; words 25 / 26: the pattern's alignment (0x4182 /
cg_wpy:     resd 1                                ; 0x4183)
cg_sx0:     resd 1                                ; the GC's scissor: columns and raster rows,
cg_sx1:     resd 1                                ; inclusive (words 23-24)
cg_sy0:     resd 1
cg_sy1:     resd 1
cg_pm:      resd 1                                ; the plane mask (word 1)
cg_pm0:     resd 1                                ; pmask0 / pmask1 (words 14 / 15)
cg_pm1:     resd 1
cg_cpm:     resd 1                                ; ge.u's current plane mask and merge flag
cg_mflag:   resd 1                                ; (5.3's [0x3334] / [0x3330]: hx_gcsel)
cg_lop:     resd 1                                ; the GC's logic op as a record's [18] (gc_ops)
cg_mon:     resd 1                                ; its program merges under the plane mask (gc_ops)
cg_mrg:     resd 1                                ; the mask as a record's [25] (R | G << 16) and
cg_mb:      resd 1                                ; [26] (B), without bit 31 (set_mask)
cg_e:       resd 1                                ; 0x800E / 0x800F as the GEs send them now
cg_f:       resd 1                                ; (set_mask: plane_a's planes)
x_copy:     resd 1                                ; ImageText's GXcopy in force (hx_text, hx_textbg)
t_on:       resd 1                                ; u.lo C6's scissor (1: in force), the same form
t_x0:       resd 1
t_x1:       resd 1
t_y0:       resd 1
t_y1:       resd 1
pat_on:     resd 1                                ; draws go through the pattern ...
pat_opq:    resd 1                                ; ... its 0 bits drawn too ...
pat_fg:     resd 1                                ; ... in these (taken when the pattern goes on)
pat_bg:     resd 1
rgb_mode:   resd 1                                ; u.hi C4: 1 = RGB transfers
cp_on:      resd 1                                ; a u.hi 89 copy waits for its u.hi FF
cp_w:       resd 1
cp_h:       resd 1
cp_sx:      resd 1
cp_sy:      resd 1
cp_dx:      resd 1
cp_dy:      resd 1
rd_w:       resd 1                                ; u.hi 87: the rectangle a read answers
rd_h:       resd 1
rd_x:       resd 1
rd_y:       resd 1
rd_raw:     resd 1                                ; u.lo C7 {6}: ReadDisplay's raw reads ...
rd_word:    resd 1                                ; ... of pixel word w (0xFFFF before the first)
; ReadDisplay's four bands (hx_read): the rectangle they hold, as g_draw_seq and g_rb_gen were
rdc_ok:     resd 1
rdc_x0:     resd 1
rdc_x1:     resd 1
rdc_y0:     resd 1
rdc_y1:     resd 1
rdc_seq:    resd 1
rdc_gen:    resd 1
alignb 8
rdc_ptr:    resq 1
circ_rows:  resd 32                               ; the last u.lo 53's circle, top row first, bit
circ_n:     resd 1                                ; 31 the left pixel: rows (= columns), 0 none
; the box being drawn: columns and raster rows, inclusive
bx0:        resd 1
bx1:        resd 1
by0:        resd 1
by1:        resd 1
; the Edge record being made (edge_put)
e_x0:       resd 1                                ; its first column ...
e_ys:       resd 1                                ; ... and row (the bottom)
e_w:        resd 1
e_h:        resd 1
e_flags:    resd 1                                ; 2 a glyph, 4 a pattern
e_ax:       resd 1                                ; [21] / [22]: pixel (x, y) takes bit 31 -
e_ay:       resd 1                                ; ((x + e_ax) & 31) of slot (y + e_ay) & 31
e_mask:     resd 1                                ; the slots loaded
e_pix:      resd 1                                ; the pixel value it draws
slots:      resd 32
grows:      resd 32                               ; a glyph's rows, top first (glyph)
alignb 16
rec:        resd DRAW_WORDS * 6                   ; the record being made
irec_ptr:   array DRAW_WORDS * IREC_MAX * 4       ; an Image record being made
PIPE_STATE_END

; zrec(): rec cleared (6 entries)
zrec:
  lea rax, [rec]
  vpxor xmm0, xmm0, xmm0
  mov ecx, DRAW_WORDS * 6 * 4 / 16
.z:
  vmovdqu [rax], xmm0
  add rax, 16
  dec ecx
  jnz .z
  ret

; put1() / put3(): rec (one entry / three) into the draw list
put1:
  lea rcx, [rec]
  mov edx, 1
  jmp hle_put
put3:
  lea rcx, [rec]
  mov edx, 3
  jmp hle_put

; hx_init(): X's screen until its u.hi C0, the frame buffer's size (hle_init)
hx_init:
  mov eax, [g_recfg + recfg.w]
  mov [scr_w], eax
  mov eax, [g_recfg + recfg.h]
  mov [scr_h], eax
  mov dword [scr_px], 0
  mov dword [scr_said], 0
  ret

; hx_sized(): the frame buffer is another size (sys/mpg.asm vof_loaded): X's screen too until its u.hi
; C0; after one it stays what X said, as far as the frame buffer goes, till the next X server says it
hx_sized:
  cmp dword [scr_said], 0
  je hx_init
  mov eax, [g_recfg + recfg.w]
  cmp [scr_w], eax
  jbe .h
  mov [scr_w], eax
.h:
  mov eax, [g_recfg + recfg.h]
  cmp [scr_h], eax
  jbe .ret
  mov [scr_h], eax
.ret:
  ret

; ── u.hi C0 (5 words): screen init ───────────────────────────────────────────────────────────────
; {width, height, pixel size, tiles_per_line, baseTileAddr}: ge.u clears the whole frame buffer
; for X.  The JIT's records, exactly: a Fill of the screen that clears both colour buffers to
; colour index 0, the depth, the stencil and the plane words 0-3 (the GEs' fill writes each word
; whole: the window and clip IDs, the popup, overlay and underlay planes), then buffer 1 again.
hx_screen:
  push rbx
  sub rsp, 32
  cmp edx, 2
  jb .out
  mov rbx, rcx
  mov dword [cg_cpm], 0                           ; (ge.u's XINIT: no current plane mask, the
  mov dword [cg_mflag], 1                         ; merge flag set: hx_gcsel)
  mov eax, [rbx]                                  ; (at most the frame buffer's, g_recfg's,
  mov ecx, [g_recfg + recfg.w]                    ; never past an Image record's row of FB_XW)
  cmp eax, ecx
  cmova eax, ecx
  mov [scr_w], eax
  mov eax, [rbx + 4]
  mov ecx, [g_recfg + recfg.h]
  cmp eax, ecx
  cmova eax, ecx
  mov [scr_h], eax
  mov dword [scr_said], 1
  cmp edx, 3                                      ; (the pixel's words: ge.u's [0xFFF8E138] in
  jb .px                                          ; 6.5.22's fcg_ge.u, which its fast spheres test)
  mov eax, [rbx + 8]
  mov [scr_px], eax
.px:
  call zrec
  mov dword [rec + 0*4], DRAW_FILL
  mov eax, [scr_w]
  dec eax
  mov [rec + 3*4], eax
  mov eax, [scr_h]
  dec eax
  mov [rec + 4*4], eax
  mov dword [rec + 8*4], 0xd | 64                 ; the depth (both halves), the stencil and the
  mov eax, 0xffff                                 ; plane words 0-3, all 0 (the window and clip
  mov [rec + 20*4], eax                           ; IDs, the popup, overlay and underlay planes)
  mov [rec + 21*4], eax
  mov [rec + 22*4], eax
  mov [rec + 23*4], eax
  mov dword [rec + draw_t.a], 1
  mov dword [rec + draw_t.buf], 2
  call put1
  call zrec
  mov dword [rec + 0*4], DRAW_FILL
  mov eax, [scr_w]
  dec eax
  mov [rec + 3*4], eax
  mov eax, [scr_h]
  dec eax
  mov [rec + 4*4], eax
  mov dword [rec + draw_t.a], 1
  mov dword [rec + draw_t.buf], 1
  call put1
.out:
  add rsp, 32
  pop rbx
  ret

; ── the GC ───────────────────────────────────────────────────────────────────────────────────────

; u.lo C0 (27 words): {slot, then re.so's 26 words}: stored, nothing else (CONFIRMED)
hx_gcload:
  cmp edx, GC_WORDS + 1
  jb .out
  mov eax, [rcx]
  cmp eax, GC_SLOTS
  jae .out
  imul eax, eax, GC_WORDS * 4
  mov rdx, [gc_slots_ptr]
  add rdx, rax
  xor eax, eax
.w:
  mov r8d, [rcx + 4 + rax*4]
  mov [rdx + rax*4], r8d
  inc eax
  cmp eax, GC_WORDS
  jb .w
.out:
  ret

; u.lo C3 (1 word): {slot}: the slot becomes the current GC, every u.lo C7 override dropped.  A
; slot's words (C0's word i at index i - 1): 1 planemask, 2 fg, 3 bg, 4 alu, 6 visual, 7-8 the
; origin, 11 fill style, 12-13 tileFg / tileBg, 14-15 pmask0 / pmask1 (0x800E / 0x800F), 16
; cimask, 17 buffer << 16 | drawmode, 18 patternctl (2: the pattern on, fill styles 2 and 3), 23-24
; the scissor, 25-26 the pattern's alignment.  The logic op and the plane mask: gc_ops.
;
; Whether the GC's program merges under its plane mask is ge.u's merge flag (5.3's [0x3330], 6.2's
; [0x3370]), which GE_X_SELECT_GC (5.3's sub_FFEFC4B0, 6.2's sub_FFEF9878) takes from the slot
; (where GE_X_LOAD_GC put (pm & planes) != planes: gc_mflag) only when the GC's planemask isn't the
; current plane mask (5.3's [0x3334], 6.2's [0x3374]), then making it current; else the flag stays
; as the last GC or override left it (CONFIRMED from both releases' code and by injection into wm1:
; after u.lo C7 {2, 0xF0} on a GC of every plane, a GC of planemask 0xF0 drew without its mask,
; also after a C3 of another slot).  The current plane mask: 0 after u.hi C0 (the flag set), the
; GC's planemask, u.lo C7 {2}'s value, and C7 {7}'s and drawmode 0x40's buffer 1 a byte up (both
; also send pmask1 >> 20 and 0 as 0x800E / 0x800F there: hx_gcover).  GL's own writemask code
; writes the same words, which venice HLE's X state doesn't follow (GUESS: no difference seen).
hx_gcsel:
  push rbx
  sub rsp, 32
  test edx, edx
  jz .out
  mov eax, [rcx]
  cmp eax, GC_SLOTS
  jae .out
  imul eax, eax, GC_WORDS * 4
  mov rbx, [gc_slots_ptr]
  add rbx, rax
  mov dword [rd_raw], 0
  mov eax, [rbx + 1*4]
  mov [cg_fg], eax
  mov [pat_fg], eax
  mov eax, [rbx + 2*4]
  mov [cg_bg], eax
  mov [pat_bg], eax
  mov eax, [rbx + 3*4]
  mov [cg_alu], eax
  mov eax, [rbx + 5*4]
  and eax, 0xfffff                                ; (the double-buffer / stereo flags off)
  mov [cg_vis], eax
  mov eax, [rbx + 6*4]
  mov [cg_ox], eax
  mov eax, [rbx + 7*4]
  mov [cg_oy], eax
  mov eax, [rbx + 10*4]
  mov [cg_fill], eax
  xor ecx, ecx                                    ; an opaque stipple draws its 0 bits in bg
  cmp eax, 3
  sete cl
  mov [pat_opq], ecx
  mov eax, [rbx + 11*4]
  mov [cg_tfg], eax
  mov eax, [rbx + 12*4]
  mov [cg_tbg], eax
  mov eax, [rbx + 15*4]
  mov [cg_cim], eax
  FIELD eax, [rbx + 16*4], 28, 1                  ; buffer: 1 when bit 28 is set (bits 31:16
                                                  ; 0x1000; the C7 {7} rule, hx_gcover)
  mov [cg_buf], eax
  mov eax, [cg_fg]                                ; a FillTiled GC fills in tileFg
  cmp dword [cg_fill], 1
  jne .col
  mov eax, [cg_tfg]
.col:
  mov [cg_color], eax
  xor eax, eax
  cmp dword [rbx + 17*4], 2
  sete al
  mov [pat_on], eax
  mov eax, [rbx + 24*4]
  and eax, 31
  mov [cg_wpx], eax
  mov eax, [rbx + 25*4]
  and eax, 31
  mov [cg_wpy], eax
  mov eax, [rbx + 22*4]                           ; scissor1: ymax | ymin << 11, raster rows
  mov ecx, eax
  and ecx, 0x7ff
  mov [cg_sy1], ecx
  shr eax, 11
  and eax, 0x7ff
  mov [cg_sy0], eax
  mov ecx, [rbx + 23*4]                           ; scissor2: il(x1) | il(x2 - 1) << 12
  and ecx, 0xfff
  call raster_unx
  mov [cg_sx0], eax
  FIELD ecx, [rbx + 23*4], 12, 0xfff
  call raster_unx
  mov [cg_sx1], eax
  mov eax, [rbx]                                  ; the plane mask, and 0x800E / 0x800F as the
  mov [cg_pm], eax                                ; GEs pass them on (words 14 / 15)
  mov ecx, [rbx + 13*4]
  mov [cg_pm0], ecx
  mov edx, [rbx + 14*4]
  mov [cg_pm1], edx
  call set_mask
  mov eax, [cg_pm]                                ; the merge flag, when the plane mask isn't
  cmp eax, [cg_cpm]                               ; the current one (above)
  je .kept
  mov [cg_cpm], eax
  call gc_mflag
.kept:
  mov eax, [rbx + 16*4]                           ; drawmode 0x40 in buffer 1: the current
  cmp ax, 0x40                                    ; plane mask a byte up, 0x800E = pmask1 >>
  jne .ops                                        ; 20, 0x800F = 0 (above)
  test eax, 0x10000000
  jz .ops
  mov eax, [cg_pm]
  shl eax, 8
  mov [cg_cpm], eax
  mov ecx, [cg_pm1]
  shr ecx, 20
  xor edx, edx
  call set_mask
.ops:
  mov dword [x_copy], 0                           ; (the GC's program back: hx_textbg)
  call gc_ops
.out:
  add rsp, 32
  pop rbx
  ret

; gc_ops(): cg_lop and cg_mon, the current GC's IMP program as ge.u loads it at u.lo C3 (INFERRED
; 2026-12-05 by injection into wm1, IRIX 5.3's ge.u: docs/re/hle-x.md "alu and planemask").  The
; main planes' visuals (colour index 0x10011 / 0x10021 / 0x10041, RGB 0x81 / 0x20401 / 0x40101,
; CopyWindow's 0x201) draw through GL's logic op, alu (X's GXclear .. GXset are GL's codes), unless
; GXcopy, and merge under the plane mask when ge.u's merge flag is set (hx_gcsel, gc_mflag).  The
; popup, overlay and underlay visuals' programs have the logic op too, on the planes' value
; (INFERRED 2026-12-06 by injection, probe xp1: their GXxor programs' function entry, as raster.c
; logic_op reads it; until then taken to be the same whatever the alu), and no merge: their mask
; is the raster's plane state's (plane_a).  Clobbers rax, rcx, rdx.
gc_ops:
  sub rsp, 40
  xor eax, eax
  mov [cg_lop], eax
  mov [cg_mon], eax
  call planes
  cmp eax, -1                                     ; (a visual not known: nothing)
  je .out
  cmp eax, 1
  ja .lop                                         ; (a plane visual: the logic op alone)
  mov eax, [cg_mflag]
  mov [cg_mon], eax
.lop:
  mov eax, [cg_alu]
  and eax, 15
  cmp eax, 3                                      ; (GXcopy: none)
  je .out
  shl eax, 12
  or eax, 0x800
  mov [cg_lop], eax
.out:
  add rsp, 40
  ret

; gc_mflag(): cg_mflag, the merge flag GE_X_LOAD_GC computes for the current GC (5.3's
; sub_FFEFBD38, the slot's word at 0x70): (pm & planes) != planes, the planes 0xFF, 0xFFF or 0x7FFF
; for the colour-index visuals 0x10011, 0x10021 and 0x10041, 0xFFFFFF for RGB's and 0x201
; (CONFIRMED by injection: 0x201 merges under 0xFFFFFE and not under 0xFFFFFF), else 1 (its
; default: the popup, overlay and underlay visuals, whose programs don't merge).  Clobbers rax, rcx,
; rdx.
gc_mflag:
  mov ecx, [cg_vis]
  mov edx, 0xffffff
  cmp ecx, 0x81
  je .m
  cmp ecx, 0x20401
  je .m
  cmp ecx, 0x40101
  je .m
  cmp ecx, 0x201
  je .m
  mov edx, 0xff
  cmp ecx, 0x10011
  je .m
  mov edx, 0xfff
  cmp ecx, 0x10021
  je .m
  mov edx, 0x7fff
  cmp ecx, 0x10041
  je .m
  mov dword [cg_mflag], 1
  ret
.m:
  mov eax, [cg_pm]
  and eax, edx
  cmp eax, edx
  setne al
  movzx eax, al
  mov [cg_mflag], eax
  ret

; set_mask(pmask0 ecx, pmask1 edx): cg_e / cg_f, 0x800E / 0x800F as they are, and cg_mrg / cg_mb,
; the plane mask as a record's [25] / [26] (gfx.inc; [25]'s bit 31, the mask on, left to the
; record): raster.c mask_state's fields of 0x800E / 0x800F, R = pmask1 bits 27:16, G = pmask0 bits
; 7:0 then pmask1 bits 31:28, B = pmask0 bits 19:8 (GL's colour mask's layout).  Clobbers rax, rcx,
; rdx.
set_mask:
  mov [cg_e], ecx
  mov [cg_f], edx
  FIELD eax, edx, 16, 0xfff                       ; R
  mov [cg_mrg], eax
  mov eax, ecx
  movzx eax, al
  shl eax, 4
  shr edx, 28
  or eax, edx                                     ; G
  shl eax, 16
  or [cg_mrg], eax
  shr ecx, 8
  and ecx, 0xfff                                  ; B
  mov [cg_mb], ecx
  ret

; lop_now() -> eax: the logic op for a record's [18] now: the GC's (gc_ops), none under ImageText's
; GXcopy (x_copy)
lop_now:
  xor eax, eax
  cmp dword [x_copy], 0
  jne .out
  mov eax, [cg_lop]
.out:
  ret

; u.lo C7 (2 words): {selector, value}: one override until the next C3 (hle-x.md's table):
;   1 the pattern mode: on, a FillTiled GC draws tileFg (or a C7 {3} colour) on the pattern's 1
;     bits and tileBg on its 0 bits, an opaque stipple keeps fg / bg, any other GC draws its colour
;     on the 1 bits only; the colours are taken now (CONFIRMED, JIT);
;   2 the plane mask: ge.u computes 0x800E / 0x800F from the value as re.so computes a GC's
;     pmask0 / pmask1 for its visual (sub_FFEFB528; INFERRED 2026-12-05 by injection, every
;     visual) and rebuilds the program without changing its merge flag (hx_gcsel): over a GC
;     with every plane the new mask changes nothing.  The value becomes the current plane mask
;     (5.3's [0x3334]; 0x201's 0x800E / 0x800F not modelled: X never sends it so);
;   3 the colour (a FillTiled GC's pattern-off fills stay tileFg);
;   5 the origin (x << 16 | y);
;   6 ReadDisplay's raw reads, from {6, 0xFFFF} to {6, 0xFFFE} (hx_read);
;   7 colour buffer 1 when bit 12 (0x1000) is set, else 0.  IRIX 5.3's X server sends 0x1000;
;     6.2's sends 0x5000, and the JIT draws that in buffer 1 too (INFERRED: recc3, a window move:
;     CopyWindow's first copy goes to buffer 1, the second to buffer 0).  Taken as 0x1000 exactly
;     until 2026-11-29, 0x5000 put both copies in buffer 0, and a moved double-buffered window was
;     moved twice there.  What 0x4000 means isn't known.  Buffer 1 puts the current plane mask
;     and the masks a byte up (hx_gcsel);
;   8 (underlay) changes nothing the JIT draws.
hx_gcover:
  cmp edx, 2
  jb .out
  mov eax, [rcx]
  mov edx, [rcx + 4]
  cmp eax, 1
  je .pat
  cmp eax, 2
  je .mask
  cmp eax, 3
  je .color
  cmp eax, 5
  je .origin
  cmp eax, 7
  je .buffer
  cmp eax, 6
  je .rawrd
.out:
  ret
.rawrd:                                           ; ReadDisplay: {6, 0xFFFF}, {6, w} before each
  xor eax, eax                                    ; read (w = 0, 2, 4, 6, 8 for each row), then
  cmp edx, 0xfffe                                 ; {6, 0xFFFE}
  setne al
  mov [rd_raw], eax
  mov [rd_word], edx
  ret
.pat:
  xor eax, eax
  test edx, edx
  setnz al
  mov [pat_on], eax
  jz .out
  mov ecx, [cg_fill]
  cmp ecx, 3
  je .out
  mov eax, [cg_color]
  mov [pat_fg], eax
  xor eax, eax
  cmp ecx, 1
  jne .opq
  mov eax, [cg_tbg]
  mov [pat_bg], eax
  mov eax, 1
.opq:
  mov [pat_opq], eax
  ret
.color:
  cmp dword [cg_fill], 1
  je .out
  mov [cg_color], edx
  ret
.origin:
  movsx eax, dx
  mov [cg_oy], eax
  sar edx, 16
  mov [cg_ox], edx
  ret
.buffer:                                          ; (bit 12: 5.3's 0x1000, 6.2's 0x5000)
  FIELD eax, edx, 12, 1
  mov [cg_buf], eax
  mov ecx, [cg_pm]                                ; the current plane mask and the masks: buffer
  test eax, eax                                   ; 1's a byte up, pmask1 >> 20 and 0 (5.3's
  jz .b0                                          ; value 0x1000, 6.2's & 0x3000 = 0x1000), else
  shl ecx, 8                                      ; the GC's (hx_gcsel)
  mov [cg_cpm], ecx
  mov ecx, [cg_pm1]
  shr ecx, 20
  xor edx, edx
  jmp set_mask
.b0:
  mov [cg_cpm], ecx
  mov ecx, [cg_pm0]
  mov edx, [cg_pm1]
  jmp set_mask
.mask:                                            ; the value m's pmask0 / pmask1 (hle-x.md's table)
  mov [cg_cpm], edx                               ; (the current plane mask: hx_gcsel)
  mov eax, [cg_vis]
  cmp eax, 0x81
  je .mrgb
  cmp eax, 0x20401
  je .mrgb
  cmp eax, 0x40101
  je .mdir
  and eax, 0xfff0f
  cmp eax, 0x10001
  jne .mpl
  mov ecx, [cg_cim]                               ; colour index: 0, (~cimask & 0x7FFF | m &
  mov eax, ecx                                    ; cimask) << 16
  not eax
  and eax, 0x7fff
  and edx, ecx
  or edx, eax
  shl edx, 16
  xor ecx, ecx
  jmp set_mask
.mrgb:                                            ; TrueColor: B << 12 | 0xF00 | G, R << 20 |
  FIELD ecx, edx, 16, 0xff                        ; 0xF00F0000 (R = m bits 7:0, G 15:8, B 23:16)
  shl ecx, 12
  FIELD eax, edx, 8, 0xff
  or ecx, eax
  or ecx, 0xf00
  movzx edx, dl
  shl edx, 20
  or edx, 0xf00f0000
  jmp set_mask
.mdir:                                            ; DirectColor: (m & 0xFC00) >> 10 | (m &
  mov ecx, edx                                    ; 0xFF0000) >> 6 | 0xC03C0, (m & 0xFF) << 18 |
  and ecx, 0xfc00                                 ; (m & 0x300) << 22 | 0x3C030000
  shr ecx, 10
  mov eax, edx
  and eax, 0xff0000
  shr eax, 6
  or ecx, eax
  or ecx, 0xc03c0
  mov eax, edx
  movzx eax, al
  shl eax, 18
  and edx, 0x300
  shl edx, 22
  or edx, eax
  or edx, 0x3c030000
  jmp set_mask
; The popup, overlay and underlay visuals: 0x800E = 0 and 0x800F = re.so's value for the visual,
; the popup's (m & 3) << 18, the overlay's (m & cimask) << 20, the underlay's (m & cimask) << 12
; (CONFIRMED by injection into wm1, 2026-12-06, probe xp1).  re.so's C0 has the popup's and the
; underlay's in 0x800E (pmask0), where they name those planes; in 0x800F they name none in the
; raster's plane state (raster.asm pmode), so the GC draws nothing until the next C3 (what the
; hardware makes of 0x800F's bits 19:12 is OPEN; X sends C7 {2} only in venTiledCFillRects, a
; general tile, which no trace has).
.mpl:
  call plane_vis
  cmp eax, 8
  je .mpop
  and edx, [cg_cim]
  cmp eax, 2
  je .movl
  cmp eax, 4
  jne .out
  shl edx, 12                                     ; (the underlay)
  xor ecx, ecx
  jmp set_mask
.movl:
  shl edx, 20                                     ; (the overlay)
  xor ecx, ecx
  jmp set_mask
.mpop:
  and edx, 3                                      ; (the popup planes)
  shl edx, 18
  xor ecx, ecx
  jmp set_mask

; u.lo C6 (4 words): {x1, y1, x2, y2}, screen-absolute and exclusive: the scissor until the
; restore form {0x00FFFFFF, 0, 0, 0} (it replaces the GC's, CONFIRMED)
hx_scissor:
  cmp edx, 4
  jb .out
  cmp dword [rcx], 0x00ffffff
  je .off
  mov eax, [rcx]
  mov [t_x0], eax
  mov eax, [rcx + 8]
  dec eax
  mov [t_x1], eax
  mov eax, [scr_h]
  sub eax, [rcx + 12]
  mov [t_y0], eax
  mov eax, [scr_h]
  dec eax
  sub eax, [rcx + 4]
  mov [t_y1], eax
  mov dword [t_on], 1
.out:
  ret
.off:
  mov dword [t_on], 0
  ret

; u.lo C1 (33 words): {stipple id, rows 0-31}: stored only (CONFIRMED)
hx_stload:
  cmp edx, ST_ROWS + 1
  jb .out
  mov eax, [rcx]
  cmp eax, ST_SLOTS
  jae .out
  imul eax, eax, ST_ROWS * 4
  mov rdx, [st_slots_ptr]
  add rdx, rax
  xor eax, eax
.w:
  mov r8d, [rcx + 4 + rax*4]
  mov [rdx + rax*4], r8d
  inc eax
  cmp eax, ST_ROWS
  jb .w
.out:
  ret

; u.lo C4 (1 word): {stipple id}: its rows become the current pattern
hx_stsel:
  test edx, edx
  jz .out
  mov eax, [rcx]
  cmp eax, ST_SLOTS
  jae .out
  imul eax, eax, ST_ROWS * 4
  mov rdx, [st_slots_ptr]
  add rdx, rax
  lea r8, [pattern]
  xor eax, eax
.w:
  mov r9d, [rdx + rax*4]
  mov [r8 + rax*4], r9d
  inc eax
  cmp eax, ST_ROWS
  jb .w
.out:
  ret

; ── drawing a box ────────────────────────────────────────────────────────────────────────────────

; clip() -> eax = 1 when pixels are left: the box [bx0, bx1] x [by0, by1] cut to the scissor
; (u.lo C6's, else the GC's) and the screen
clip:
  lea r10, [cg_sx0]
  lea rax, [t_x0]
  cmp dword [t_on], 0
  cmovne r10, rax
  mov eax, [bx0]
  mov ecx, [r10]
  cmp eax, ecx
  cmovl eax, ecx
  xor ecx, ecx
  cmp eax, ecx
  cmovl eax, ecx
  mov [bx0], eax
  mov eax, [bx1]
  mov ecx, [r10 + 4]
  cmp eax, ecx
  cmovg eax, ecx
  mov ecx, [scr_w]
  dec ecx
  cmp eax, ecx
  cmovg eax, ecx
  mov [bx1], eax
  mov eax, [by0]
  mov ecx, [r10 + 8]
  cmp eax, ecx
  cmovl eax, ecx
  xor ecx, ecx
  cmp eax, ecx
  cmovl eax, ecx
  mov [by0], eax
  mov eax, [by1]
  mov ecx, [r10 + 12]
  cmp eax, ecx
  cmovg eax, ecx
  mov ecx, [scr_h]
  dec ecx
  cmp eax, ecx
  cmovg eax, ecx
  mov [by1], eax
  xor eax, eax
  mov ecx, [bx0]
  cmp ecx, [bx1]
  jg .out
  mov ecx, [by0]
  cmp ecx, [by1]
  jg .out
  mov eax, 1
.out:
  ret

; plane_vis() -> eax: what the current GC's visual is among the plane visuals (hle-x.md's table): 2
; an overlay visual (0x12, 0x22, 0x42), 4 an underlay visual (0x14, 0x24, 0x44), 8 the popup visual
; (0x18), 0 none of them.  Clobbers rax.
plane_vis:
  mov eax, [cg_vis]
  cmp eax, VIS_POPUP
  je .pop
  test eax, 0x70
  jz .none
  and eax, 0xfff8f
  cmp eax, 2
  je .out
  cmp eax, 4
  je .out
.none:
  xor eax, eax
.out:
  ret
.pop:
  mov eax, 8
  ret

; plane_a() -> eax: what a plane visual's draws write, as a record's a (gfx.inc [17]: 2 | k << 4 |
; 0x40 | the mask << 8): pl_kind on 0x800E / 0x800F as the GEs send them (cg_e / cg_f: the GC's
; pmask0 / pmask1, C7 {2}'s, or buffer 1's pmask1 >> 20 and 0), the popup visual's 0x8040 with bit
; 0 set (0x3FF3FFEF, the others' 0x3FF3FFEE); 0 for any other visual.  Clobbers rax, rcx, rdx.
plane_a:
  call plane_vis
  test eax, eax
  jz .out
  push r8
  xor r8d, r8d
  cmp eax, 8
  sete r8b
  mov ecx, [cg_e]
  mov edx, [cg_f]
  call pl_kind
  pop r8
.out:
  ret

; pl_kind(ecx = 0x800E, edx = 0x800F, r8d = 0x8040's bit 0) -> eax: the planes a draw in the
; raster's plane state writes (raster.asm pmode, raster.c plane_kind; INFERRED 2026-12-06 by
; injection), as a record's a (gfx.inc [17]: 2 | k << 4 | 0x40 | the mask << 8): 0x800F bits
; 27:20 the overlay's bank 0 (k = 1), 0x800E bits 7:0 its bank 1 (2), bits 19:12 the underlay (3)
; unless 0x8040 bit 0 is set, else bits 19:18 the popup planes (0), each its mask.  X's plane
; visuals' (plane_a) and venice HLE's GL plane draw modes' (gfx/hlegl.asm gl_plane).  Clobbers ecx,
; edx.
pl_kind:
  FIELD eax, edx, 20, 0xff
  mov edx, 1 << 4
  jnz .pl
  mov eax, ecx
  and eax, 0xff
  mov edx, 2 << 4
  jnz .pl
  FIELD eax, ecx, 12, 0xff
  mov edx, 3 << 4
  test r8d, r8d
  jnz .pop
  test eax, eax
  jnz .pl
.pop:
  FIELD eax, ecx, 18, 3
  xor edx, edx
.pl:
  shl eax, 8
  lea eax, [rax + rdx + 0x42]
  ret

; planes() -> eax: what the current GC's visual draws into, as an Image record's [4] (gfx.inc):
; 1 colour index, 0 RGB, a plane visual's plane_a (bits 3:0 = 2: the popup, overlay or underlay
; planes); -1 none (a visual not known)
planes:
  call plane_a
  test eax, eax
  jnz .out
  mov ecx, [cg_vis]
  cmp ecx, 0x81
  je .out
  cmp ecx, 0x20401
  je .out
  cmp ecx, 0x40101
  je .out
  mov eax, 1
  cmp ecx, 0x201                                  ; (CopyWindow's "every plane")
  je .out
  and ecx, 0xfff0f
  cmp ecx, 0x10001                                ; 0x10011, 0x10021, 0x10041: main planes, CI
  je .out
  mov eax, -1
.out:
  ret

; set_color(pixel eax) -> eax = 1 if drawn: rec's colour and A for that pixel in the current GC's
; planes (hle-x.md "How the current GC draws"): colour index (a = 1, r = the index), RGB (a = 0, 8
; bits a channel << 4), the popup, overlay and underlay planes (a = plane_a, r = the pixel's low 8
; bits, which the raster puts under the planes' mask); anything else: 0, not drawn
set_color:
  push rax
  call plane_a
  test eax, eax
  jnz .plane
  pop rax
  mov ecx, [cg_vis]
  cmp ecx, 0x81
  je .rgb
  cmp ecx, 0x20401
  je .rgb
  cmp ecx, 0x40101
  je .rgb
  and ecx, 0xfff0f
  cmp ecx, 0x10001                                ; 0x10011, 0x10021, 0x10041: main planes, CI
  jne .none
  mov ecx, [cg_cim]
  test ecx, ecx
  jnz .ci
  mov ecx, 0xfff
.ci:
  and eax, ecx
  and eax, 0xfff
  mov [rec + 5*4], eax
  mov dword [rec + draw_t.a], 1
  mov eax, 1
  ret
.plane:
  mov [rec + draw_t.a], eax
  pop rax
  and eax, 0xff
  mov [rec + 5*4], eax
  mov eax, 1
  ret
.rgb:
  mov ecx, eax
  movzx ecx, cl
  shl ecx, 4
  mov [rec + 5*4], ecx
  FIELD ecx, eax, 8, 0xff
  shl ecx, 4
  mov [rec + 6*4], ecx
  shr eax, 16
  movzx eax, al
  shl eax, 4
  mov [rec + 7*4], eax
  mov dword [rec + draw_t.a], 0
  mov eax, 1
  ret
.none:
  xor eax, eax
  ret

; fill_rec(pixel eax): a Fill of the box (clipped already) in that pixel, through the GC's logic op
; ([18]); under its plane mask's merge an Edge record of the box instead, every pixel of it, whose
; fragment block carries the mask (edge_put: a Fill didn't merge a colour index in raster.comp's
; draw before 2026-12-05, and the JIT's X boxes are edge primitives anyway)
fill_rec:
  push rbx
  sub rsp, 32
  mov ebx, eax
  cmp dword [cg_mon], 0
  jne .edge
  call zrec
  mov eax, ebx
  call set_color
  test eax, eax
  jz .out
  mov dword [rec + 0*4], DRAW_FILL
  mov eax, [bx0]
  mov [rec + 1*4], eax
  mov eax, [by0]
  mov [rec + 2*4], eax
  mov eax, [bx1]
  mov [rec + 3*4], eax
  mov eax, [by1]
  mov [rec + 4*4], eax
  mov eax, [cg_buf]
  mov [rec + draw_t.buf], eax
  call lop_now
  mov [rec + draw_t.wid], eax
  call put1
  jmp .out
.edge:
  mov [e_pix], ebx
  lea rdx, [slots]                                ; (every slot all ones)
  xor eax, eax
.k:
  mov dword [rdx + rax*4], -1
  inc eax
  cmp eax, 32
  jb .k
  mov eax, [bx0]
  mov [e_x0], eax
  mov ecx, [bx1]
  sub ecx, eax
  inc ecx
  mov [e_w], ecx
  mov eax, [by0]
  mov [e_ys], eax
  mov ecx, [by1]
  sub ecx, eax
  inc ecx
  mov [e_h], ecx
  mov dword [e_flags], 4
  mov dword [e_ax], 0
  mov dword [e_ay], 0
  mov dword [e_mask], -1
  call edge_put
.out:
  add rsp, 32
  pop rbx
  ret

; edge_put(): an Edge record (gfx.inc DRAW_EDGE, 3 entries with the rows) of e_x0 .. e_x0 + e_w -
; 1 x e_ys .. e_ys + e_h - 1, drawn where slots (e_mask, e_ax, e_ay) have a 1 bit, in e_pix, inside
; the box [bx0, bx1] x [by0, by1] (clipped already); e_flags 2 scans it as a glyph, 4 as a
; primitive.  Through the GC's logic op ([18]: lop_now); under its plane mask's merge (cg_mon) with
; the fragment block after the 3 entries (flag 32, 3 more: raster.comp draw, as raster.asm's glyph
; makes it): the flat colour's planes (entry 1 [21..23], x 4096, no steps), no test, blending or
; texture, and the mask in its [25..26]
edge_put:
  sub rsp, 40
  call zrec
  mov eax, [e_pix]
  call set_color
  test eax, eax
  jz .out
  lea r9, [rec]
  mov dword [r9 + 0*4], DRAW_EDGE
  mov eax, [bx0]
  mov [r9 + 1*4], eax
  mov eax, [by0]
  mov [r9 + 2*4], eax
  mov eax, [bx1]
  mov [r9 + 3*4], eax
  mov eax, [by1]
  mov [r9 + 4*4], eax
  mov eax, [e_ys]
  mov [r9 + 8*4], eax
  mov eax, [e_x0]
  mov [r9 + 9*4], eax
  mov eax, [e_w]
  dec eax
  mov [r9 + 10*4], eax                            ; n
  mov dword [r9 + 11*4], 1                        ; fx, fy: rightwards, upwards
  mov dword [r9 + 12*4], 1
  mov eax, [e_flags]
  mov [r9 + 13*4], eax
  mov eax, [cg_buf]
  mov [r9 + draw_t.buf], eax
  call lop_now
  mov [r9 + draw_t.wid], eax
  mov eax, [e_ax]
  mov [r9 + 21*4], eax
  mov eax, [e_ay]
  mov [r9 + 22*4], eax
  mov eax, [e_mask]
  mov [r9 + 23*4], eax
  lea r10, [r9 + DRAW_WORDS*4]                    ; entry 1: E1, E2, E3, E3 + E4 (64-bit), their
  mov dword [r10 + 1*4], E_HALF                   ; x steps, their row steps
  mov eax, [e_h]
  imul rax, rax, -E_ONE
  add rax, E_HALF
  mov [r10 + 3*4], eax
  shr rax, 32
  mov [r10 + 4*4], eax
  mov eax, [e_w]
  imul rax, rax, -E_ONE
  add rax, E_HALF
  mov [r10 + 5*4], eax
  shr rax, 32
  mov [r10 + 6*4], eax
  mov dword [r10 + 7*4], E_HALF
  mov dword [r10 + 11*4], E_ONE
  mov dword [r10 + 12*4], E_ONE
  mov dword [r10 + 13*4], E_ONE
  mov dword [r10 + 14*4], E_ONE
  lea rdx, [slots]                                ; slots 0-3: the header's [24..27]; 4-6: entry 1's
  xor ecx, ecx                                    ; [17..19]; 7-31: entry 2's [1..25]
.s0:
  mov eax, [rdx + rcx*4]
  mov [r9 + 24*4 + rcx*4], eax
  inc ecx
  cmp ecx, 4
  jb .s0
.s1:
  mov eax, [rdx + rcx*4]
  mov [r10 + (17 - 4)*4 + rcx*4], eax
  inc ecx
  cmp ecx, 7
  jb .s1
  lea r11, [r9 + 2*DRAW_WORDS*4]
.s2:
  mov eax, [rdx + rcx*4]
  mov [r11 + (1 - 7)*4 + rcx*4], eax
  inc ecx
  cmp ecx, 32
  jb .s2
  cmp dword [cg_mon], 0
  jne .block
  call put3
  jmp .out
.block:
  or dword [r9 + 13*4], 32                        ; the fragment block
  lea r11, [r9 + 3*DRAW_WORDS*4]
  mov eax, [cg_mrg]
  or eax, 0x80000000
  mov [r11 + draw_t.cmask_rg], eax
  mov eax, [cg_mb]
  mov [r11 + draw_t.cmask_b], eax
  add r11, DRAW_WORDS*4                           ; (its entry 1)
  mov eax, [r9 + 5*4]
  shl eax, 12
  mov [r11 + 21*4], eax
  mov eax, [r9 + 6*4]
  shl eax, 12
  mov [r11 + 22*4], eax
  mov eax, [r9 + 7*4]
  shl eax, 12
  mov [r11 + 23*4], eax
  lea rcx, [rec]
  mov edx, 6
  call hle_put
.out:
  add rsp, 40
  ret

; pat_rec(pixel eax, invert ecx): the box (clipped already) where the current pattern has a 1 bit
; (a 0 bit with ecx = 1), in that pixel.  The pattern is screen-anchored by the GC's words 25-26:
; pixel (x, y) takes bit 31 - ((x + wpatx) & 31) of the slot (y + wpaty) & 31, and u.lo C4 put
; the stipple's row 0 in slot 31 (0x415F) and row 31 in slot 0 (CONFIRMED on wm1's tiled spans:
; the GEs send words 25-26 as 0x4182 / 0x4183)
pat_rec:
  sub rsp, 40
  mov [e_pix], eax
  neg ecx
  lea rdx, [pattern]
  lea r8, [slots]
  xor eax, eax
.k:
  mov r9d, 31
  sub r9d, eax
  mov r9d, [rdx + r9*4]
  xor r9d, ecx
  mov [r8 + rax*4], r9d
  inc eax
  cmp eax, 32
  jb .k
  mov eax, [bx0]
  mov [e_x0], eax
  mov ecx, [bx1]
  sub ecx, eax
  inc ecx
  mov [e_w], ecx
  mov eax, [by0]
  mov [e_ys], eax
  mov ecx, [by1]
  sub ecx, eax
  inc ecx
  mov [e_h], ecx
  mov dword [e_flags], 4
  mov eax, [cg_wpx]
  mov [e_ax], eax
  mov eax, [cg_wpy]
  mov [e_ay], eax
  mov dword [e_mask], -1
  call edge_put
  add rsp, 40
  ret

; draw(): the box [bx0, bx1] x [by0, by1] (raster, inclusive) in the current GC: clipped, then a
; Fill of the colour, or through the pattern: its 1 bits in pat_fg and, opaque, its 0 bits in pat_bg
draw:
  sub rsp, 40
  call clip
  test eax, eax
  jz .out
  cmp dword [pat_on], 0
  jne .pat
  mov eax, [cg_color]
  call fill_rec
  jmp .out
.pat:
  cmp dword [pat_opq], 0
  je .fg
  mov eax, [pat_bg]
  mov ecx, 1
  call pat_rec
.fg:
  mov eax, [pat_fg]
  xor ecx, ecx
  call pat_rec
.out:
  add rsp, 40
  ret

; fill_box(x1 ecx, y1 edx, x2 r8d, y2 r9d): X's box [x1, x2) x [y1, y2) in the current GC (draw).
; The JIT draws X's boxes as edge primitives: the same pixels.
fill_box:
  sub rsp, 40
  mov [bx0], ecx
  dec r8d
  mov [bx1], r8d
  mov eax, [scr_h]
  sub eax, r9d
  mov [by0], eax                                  ; raster y0 = H - y2
  mov eax, [scr_h]
  dec eax
  sub eax, edx
  mov [by1], eax                                  ; raster y1 = H - 1 - y1
  call draw
  add rsp, 40
  ret

; solid_box(x1 ecx, y1 edx, x2 r8d, y2 r9d, pixel [rsp + 40]): the same box, solid in that pixel
; (text backgrounds)
solid_box:
  push rbx
  sub rsp, 32
  mov ebx, [rsp + 40 + 40]
  mov [bx0], ecx
  dec r8d
  mov [bx1], r8d
  mov eax, [scr_h]
  sub eax, r9d
  mov [by0], eax
  mov eax, [scr_h]
  dec eax
  sub eax, edx
  mov [by1], eax
  call clip
  test eax, eax
  jz .out
  mov eax, ebx
  call fill_rec
.out:
  add rsp, 32
  pop rbx
  ret

; ── boxes, spans, points, lines ──────────────────────────────────────────────────────────────────

; u.lo DD (4 words): {x1, y1, x2, y2}: one box, screen-absolute, exclusive
hx_box1:
  cmp edx, 4
  jb .out
  mov r8d, [rcx + 8]
  mov r9d, [rcx + 12]
  mov edx, [rcx + 4]
  mov ecx, [rcx]
  jmp fill_box
.out:
  ret

; u.lo DE (16 words): four boxes
hx_box4:
  push rbx
  push rsi
  sub rsp, 40
  mov rbx, rcx
  xor esi, esi
  cmp edx, 16
  jb .out
.b:
  mov ecx, [rbx + rsi*4]
  mov edx, [rbx + rsi*4 + 4]
  mov r8d, [rbx + rsi*4 + 8]
  mov r9d, [rbx + rsi*4 + 12]
  call fill_box
  add esi, 4
  cmp esi, 16
  jb .b
.out:
  add rsp, 40
  pop rsi
  pop rbx
  ret

; rect_box(x << 16 | y ecx, w << 16 | h edx): an xRectangle relative to the origin, as a box
rect_box:
  movsx eax, cx
  add eax, [cg_oy]
  sar ecx, 16
  add ecx, [cg_ox]
  mov r8d, edx
  shr r8d, 16
  add r8d, ecx
  movzx r9d, dx
  add r9d, eax
  mov edx, eax
  jmp fill_box

; u.lo DB (2 words): one rectangle, relative; u.lo DC (8 words): four
hx_rect1:
  cmp edx, 2
  jb .out
  mov edx, [rcx + 4]
  mov ecx, [rcx]
  jmp rect_box
.out:
  ret

hx_rect4:
  push rbx
  push rsi
  sub rsp, 40
  mov rbx, rcx
  xor esi, esi
  cmp edx, 8
  jb .out
.r:
  mov ecx, [rbx + rsi*4]
  mov edx, [rbx + rsi*4 + 4]
  call rect_box
  add esi, 2
  cmp esi, 8
  jb .r
.out:
  add rsp, 40
  pop rsi
  pop rbx
  ret

; span(x << 16 | y ecx, width edx): pixels x .. x + width - 1 of X row y, screen-absolute
span:
  movsx eax, cx                                   ; y
  sar ecx, 16                                     ; x
  lea r8d, [rcx + rdx]
  lea r9d, [rax + 1]
  mov edx, eax
  jmp fill_box

; u.lo C9 (2 words): {x << 16 | y, width}: one span; u.lo CA (8 words): four points, four widths
hx_span1:
  cmp edx, 2
  jb .out
  mov edx, [rcx + 4]
  mov ecx, [rcx]
  jmp span
.out:
  ret

hx_span4:
  push rbx
  push rsi
  sub rsp, 40
  mov rbx, rcx
  xor esi, esi
  cmp edx, 8
  jb .out
.s:
  mov ecx, [rbx + rsi*4]
  mov edx, [rbx + rsi*4 + 16]
  call span
  inc esi
  cmp esi, 4
  jb .s
.out:
  add rsp, 40
  pop rsi
  pop rbx
  ret

; point(x ecx, y edx): one pixel, X's screen coordinates, through the scissor
point:
  lea r8d, [rcx + 1]
  lea r9d, [rdx + 1]
  jmp fill_box

; point_rel(x << 16 | y ecx): a point relative to the origin
point_rel:
  movsx edx, cx
  add edx, [cg_oy]
  sar ecx, 16
  add ecx, [cg_ox]
  jmp point

; u.lo CD (1 word): one point, relative; u.lo CE (8 words): eight
hx_point1:
  test edx, edx
  jz .out
  mov ecx, [rcx]
  jmp point_rel
.out:
  ret

hx_point8:
  push rbx
  push rsi
  push rdi
  sub rsp, 32
  mov rbx, rcx
  mov edi, edx
  xor esi, esi
.p:
  cmp esi, edi
  jae .out
  mov ecx, [rbx + rsi*4]
  call point_rel
  inc esi
  cmp esi, 8
  jb .p
.out:
  add rsp, 32
  pop rdi
  pop rsi
  pop rbx
  ret

; u.lo CF (9 words): a base point (not drawn), then eight steps dx << 16 | dy: each point the last
; plus its step, relative to the origin
hx_pointrel:
  push rbx
  push rsi
  push rdi
  push r12
  push r13
  sub rsp, 32
  mov rbx, rcx
  mov edi, edx
  test edi, edi
  jz .out
  movsx r13d, word [rbx]                          ; y
  movsx r12d, word [rbx + 2]                      ; x
  mov esi, 1
.p:
  cmp esi, edi
  jae .out
  movsx eax, word [rbx + rsi*4]
  add r13d, eax
  movsx eax, word [rbx + rsi*4 + 2]
  add r12d, eax
  mov ecx, r12d
  add ecx, [cg_ox]
  mov edx, r13d
  add edx, [cg_oy]
  call point
  inc esi
  cmp esi, 9
  jb .p
.out:
  add rsp, 32
  pop r13
  pop r12
  pop rdi
  pop rsi
  pop rbx
  ret

; u.lo D0 (2 words): {x, y}: one point, screen-absolute, signed
hx_pointabs:
  cmp edx, 2
  jb .out
  mov edx, [rcx + 4]
  mov ecx, [rcx]
  jmp point
.out:
  ret

; u.lo D2 (2 words): {x1 << 16 | y1, x2 << 16 | y2}, relative: a line of |dmajor| + 1 pixels, both
; ends drawn; the pixel at major step k is floor(k |dminor| / |dmajor| + 1/2) along the minor axis
; (ties away from the start: hle-x.md, from lines injected into the JIT).  A zero-length line draws
; nothing.  Drawn as runs: the pixels of one minor coordinate make one box.
hx_line:
  push rbx
  push rsi
  push rdi
  push r12
  push r13
  push r14
  push r15
  sub rsp, 48                                     ; [32] 1: y is the major axis; [36] the run's
                                                  ; end, [40] k, its first step
  cmp edx, 2
  jb .out
  mov eax, [rcx]
  movsx r12d, ax                                  ; y1
  sar eax, 16
  add eax, [cg_ox]
  mov ebx, eax                                    ; x1
  add r12d, [cg_oy]
  mov eax, [rcx + 4]
  movsx r13d, ax                                  ; y2
  sar eax, 16
  add eax, [cg_ox]
  mov esi, eax                                    ; x2
  add r13d, [cg_oy]
  mov eax, esi                                    ; |dx|, sx
  sub eax, ebx
  mov r14d, 1
  jge .dxp
  neg eax
  neg r14d
.dxp:
  mov ecx, r13d                                   ; |dy|, sy
  sub ecx, r12d
  mov r15d, 1
  jge .dyp
  neg ecx
  neg r15d
.dyp:
  mov edx, eax
  or edx, ecx
  jz .out
  ; x-major (|dx| >= |dy|): major = x.  Keep: ebx/r12d the start, eax major length, ecx minor
  ; length
  xor edx, edx
  cmp eax, ecx
  jge .xmaj
  xchg eax, ecx
  mov edx, 1
.xmaj:
  mov [rsp + 32], edx
  mov esi, eax                                    ; dmajor
  mov edi, ecx                                    ; dminor
  mov dword [rsp + 40], 0
.run:
  cmp [rsp + 40], esi
  jg .out
  ; the run: steps k .. k2 - 1 with the minor offset of step k
  mov eax, [rsp + 40]
  call .minor
  mov r8d, eax                                    ; its offset
  mov r9d, [rsp + 40]
  inc r9d
.ext:
  cmp r9d, esi
  jg .emit
  mov eax, r9d
  call .minor
  cmp eax, r8d
  jne .emit
  inc r9d
  jmp .ext
.emit:
  ; the run along the major axis from step k to r9d - 1, at minor offset r8d
  mov [rsp + 36], r9d
  cmp dword [rsp + 32], 0
  jne .ymaj_box
  mov eax, [rsp + 40]                             ; x from x1 + sx k to x1 + sx (k2 - 1)
  imul eax, r14d
  add eax, ebx
  lea ecx, [r9 - 1]
  imul ecx, r14d
  add ecx, ebx
  mov edx, r8d
  imul edx, r15d
  add edx, r12d                                   ; y
  cmp eax, ecx
  jle .xo
  xchg eax, ecx
.xo:
  lea r8d, [rcx + 1]
  mov ecx, eax
  lea r9d, [rdx + 1]
  call fill_box
  jmp .next
.ymaj_box:
  mov eax, [rsp + 40]                             ; y from y1 + sy k to y1 + sy (k2 - 1)
  imul eax, r15d
  add eax, r12d
  lea edx, [r9 - 1]
  imul edx, r15d
  add edx, r12d
  mov ecx, r8d
  imul ecx, r14d
  add ecx, ebx                                    ; x
  cmp eax, edx
  jle .yo
  xchg eax, edx
.yo:
  lea r9d, [rdx + 1]
  mov edx, eax
  lea r8d, [rcx + 1]
  call fill_box
.next:
  mov eax, [rsp + 36]
  mov [rsp + 40], eax
  jmp .run
.out:
  add rsp, 48
  pop r15
  pop r14
  pop r13
  pop r12
  pop rdi
  pop rsi
  pop rbx
  ret
; .minor(k eax) -> eax = floor(k dminor / dmajor + 1/2) = (2 k dminor + dmajor) / (2 dmajor)
; (esi dmajor > 0, edi dminor); clobbers edx, ecx
.minor:
  imul eax, edi
  add eax, eax
  add eax, esi
  xor edx, edx
  lea ecx, [rsi + rsi]
  div ecx
  ret

; u.lo 53 (2 words) {d, filled} / u.lo 54 (2 words) {x, y}: X's small circles (re.so's
; venPolyFillArc: full circles, width = height = d <= 32, one clip rectangle; venZeroPolyArc:
; outlines, d < 32).  ge.u's GE_X_CIRCLEPAT (5.3's 0xFFEF8F10) loads circle d's bitmap into the
; pattern rows from a table in ge.u (sub_FFEF8E00: the pointers at 0xFFF0A944, entry d + 32 for a
; filled circle, d rows, d for an outline, d + 1 rows; CONFIRMED from the code), and GE_X_CIRCLE
; (0xFFEF9000) draws those rows as a rows x rows glyph at (x, y) + the GC's origin in fg through
; the scissor.  The bitmaps follow X's own rules for a full circle (INFERRED 2026-12-07: every
; table, 32 filled and 31 outlines, equals them in every ge.u from IRIX 5.0 to 6.5; 4.0.5's has
; none): circ_fill and circ_line below.  re.so sends 53 at a request's first circle and again only
; when d changes (venPolyFillArc, 0x5F8479B8), so every 54 draws the last 53's circle (INFERRED:
; ge.u's context restore, sub_FFEFA320, reloads the circle rows too); the raster models draw only
; the first 54 after a 53, as their glyph rule uses the rows up (docs/re-raster.md "Glyphs").
hx_arc:
  sub rsp, 40
  cmp edx, 2
  jb .out
  cmp r8d, 0x054
  je .draw
  mov dword [circ_n], 0                           ; 53: circle d's bitmap into circ_rows
  mov eax, [rcx]
  cmp dword [rcx + 4], 0
  je .line
  dec eax                                         ; filled: d = 1 .. 32
  cmp eax, 32
  jae .out
  lea ecx, [rax + 1]
  call circ_fill
  jmp .out
.line:
  dec eax                                         ; outline: d = 1 .. 31 (X sends d < 32)
  cmp eax, 31
  jae .out
  lea ecx, [rax + 1]
  call circ_line
  jmp .out
.draw:
  mov r9d, [circ_n]                               ; 54: those rows at (x, y), top left
  test r9d, r9d
  jz .out
  lea r10, [circ_rows]
  lea r11, [grows]
  xor eax, eax
.r:
  mov r8d, [r10 + rax*4]
  mov [r11 + rax*4], r8d
  inc eax
  cmp eax, r9d
  jb .r
  mov edx, [rcx + 4]
  add edx, [cg_oy]
  mov ecx, [rcx]
  add ecx, [cg_ox]
  mov r8d, r9d
  mov eax, [cg_color]
  mov [rsp + 32], eax
  call glyph
.out:
  add rsp, 40
  ret

; circ_fill(d ecx, 1 .. 32): circ_rows = X's filled circle of diameter d (X11's PolyFillArc for a
; full circle at (0, 0), width = height = d): X's coordinates are pixel centres, so the circle's
; centre is (d/2, d/2) and its radius d/2; pixel (x, y) is drawn when its centre lies inside,
; (2x - d)^2 + (2y - d)^2 < d^2, or on the circle with the inside to its right (2x < d) or, at the
; top, below it (2x = d, 2y < d): the protocol's rule for a pixel on a boundary.  d rows of d.
circ_fill:
  push rbx
  push rsi
  push rdi
  mov r8d, ecx                                    ; d
  mov r9d, ecx
  imul r9d, r9d                                   ; d^2
  xor r10d, r10d                                  ; y
.y:
  lea r11d, [r10 + r10]
  sub r11d, r8d                                   ; 2y - d
  mov ebx, r11d
  imul ebx, ebx                                   ; (2y - d)^2
  xor edx, edx                                    ; the row
  xor ecx, ecx                                    ; x
.x:
  lea esi, [rcx + rcx]
  sub esi, r8d                                    ; 2x - d
  mov edi, esi
  imul edi, edi
  add edi, ebx
  cmp edi, r9d
  jl .in
  jg .next
  test esi, esi                                   ; on the circle: the inside to its right, ...
  js .in
  jnz .next
  test r11d, r11d                                 ; ... or below it at the top
  jns .next
.in:
  mov eax, 0x80000000
  shr eax, cl
  or edx, eax
.next:
  inc ecx
  cmp ecx, r8d
  jb .x
  lea rax, [circ_rows]
  mov [rax + r10*4], edx
  inc r10d
  cmp r10d, r8d
  jb .y
  mov [circ_n], r8d
  pop rdi
  pop rsi
  pop rbx
  ret

; circ_line(d ecx, 1 .. 31): circ_rows = X's zero-width circle of diameter d (X11's PolyArc of
; line width 0 for a full circle at (0, 0), width = height = d, as the sample server's mi draws it:
; miZeroArcSetup and miZeroArcPts, mi/mizerarc.c, Bob Scheifler 1989, after Pitteway's algorithm),
; its points on d + 1 rows of d + 1.  An even d steps through the octants with the circle's own
; loop (MIARCCIRCLESTEP), an odd one with the general loop (MIARCOCTANTSHIFT, MIARCSTEP); both from
; (1, 0), with mi's k1 = -8, k3 = -16, b = 12, a = 4d - 12 and d' = 17 - 2d (an odd d: b 8,
; a 4d - 8, d' 10 - 2d), every shift arithmetic as mi's C has it.  The order mi plots in and its
; repeats don't matter to a bitmap.
%define CL_D    0                                 ; (the stack: d, h = d >> 1, w = (d + 1) >> 1,
%define CL_H    4                                 ; xorg = d >> 1 and xorgo = xorg + (d & 1))
%define CL_W    8
%define CL_XO   12
%define CL_XOO  16
circ_line:
  push rbx
  push rsi
  push rdi
  push r12
  push r13
  push r14
  push r15
  sub rsp, 32
  mov [rsp + CL_D], ecx
  mov eax, ecx
  shr eax, 1
  mov [rsp + CL_H], eax
  mov [rsp + CL_XO], eax
  lea eax, [rcx + 1]
  shr eax, 1
  mov [rsp + CL_W], eax
  mov eax, ecx
  and eax, 1
  add eax, [rsp + CL_XO]
  mov [rsp + CL_XOO], eax
  lea rdx, [circ_rows]                            ; no points yet
  xor eax, eax
.z:
  mov dword [rdx + rax*4], 0
  inc eax
  cmp eax, 32
  jb .z
  lea eax, [rcx + 1]
  mov [circ_n], eax
  mov r12d, -8                                    ; k1
  mov r13d, -16                                   ; k3
  mov r10d, 12                                    ; b
  lea r9d, [rcx*4 - 12]                           ; a
  mov r11d, 17                                    ; d'
  sub r11d, ecx
  sub r11d, ecx
  mov esi, 1                                      ; x
  xor edi, edi                                    ; y
  test ecx, 1
  jnz .odd
  mov ecx, [rsp + CL_XO]                          ; even: (xorg, 0) and (xorg, d) first
  xor edx, edx
  call .pt
  mov ecx, [rsp + CL_XO]
  mov edx, [rsp + CL_D]
  call .pt
.even:
  mov ecx, [rsp + CL_XO]                          ; (xorg + x, y), (xorg - x, y), (xorg - x,
  add ecx, esi                                    ; d - y), (xorg + x, d - y)
  mov edx, edi
  call .pt
  mov ecx, [rsp + CL_XO]
  sub ecx, esi
  mov edx, edi
  call .pt
  mov ecx, [rsp + CL_XO]
  sub ecx, esi
  mov edx, [rsp + CL_D]
  sub edx, edi
  call .pt
  mov ecx, [rsp + CL_XO]
  add ecx, esi
  mov edx, [rsp + CL_D]
  sub edx, edi
  call .pt
  test r9d, r9d
  js .even_end
  mov ecx, [rsp + CL_D]                           ; (d - y, h - x), (y, h - x), (y, h + x),
  sub ecx, edi                                    ; (d - y, h + x): the other octants
  mov edx, [rsp + CL_H]
  sub edx, esi
  call .pt
  mov ecx, edi
  mov edx, [rsp + CL_H]
  sub edx, esi
  call .pt
  mov ecx, edi
  mov edx, [rsp + CL_H]
  add edx, esi
  call .pt
  mov ecx, [rsp + CL_D]
  sub ecx, edi
  mov edx, [rsp + CL_H]
  add edx, esi
  call .pt
  sub r10d, r12d                                  ; MIARCCIRCLESTEP: b -= k1, x++, then
  inc esi                                         ; d' < 0: a += k1, d' += b; else y++,
  test r11d, r11d                                 ; a += k3, d' -= a
  js .ce_lt
  inc edi
  add r9d, r13d
  sub r11d, r9d
  jmp .even
.ce_lt:
  add r9d, r12d
  add r11d, r10d
  jmp .even
.even_end:
  mov esi, [rsp + CL_W]                           ; x = w, y = h
  mov edi, [rsp + CL_H]
  jmp .last
.odd:
  mov r10d, 8                                     ; an odd d: b 8, a 4d - 8, d' 10 - 2d
  add r9d, 4
  sub r11d, 7
  mov r14d, 1                                     ; dx
  xor r15d, r15d                                  ; dy
.loop:
  cmp edi, [rsp + CL_H]                           ; while (y < h || x < w)
  jl .step
  cmp esi, [rsp + CL_W]
  jge .last
.step:
  test r9d, r9d                                   ; MIARCOCTANTSHIFT: a < 0
  jns .plot
  cmp edi, [rsp + CL_H]
  jne .shift
  mov r11d, -1                                    ; y = h: d' = -1, a = b = k1 = 0
  xor r9d, r9d
  xor r10d, r10d
  xor r12d, r12d
  jmp .plot
.shift:
  lea r14d, [r12 + r12]                           ; dx = (k1 << 1) - k3
  sub r14d, r13d
  mov eax, r14d                                   ; k1 = dx - k1
  sub eax, r12d
  mov r12d, eax
  neg r13d                                        ; k3 = -k3
  sar eax, 1                                      ; b = b + a - (k1 >> 1)
  add r10d, r9d
  sub r10d, eax
  mov eax, r9d                                    ; d' = b + ((-a) >> 1) - d' + (k3 >> 3)
  neg eax
  sar eax, 1
  add eax, r10d
  sub eax, r11d
  mov edx, r13d
  sar edx, 3
  add eax, edx
  mov r11d, eax
  mov eax, r14d                                   ; a = (dx >> 1) - a, or for dx < 0
  test eax, eax                                   ; -((-dx) >> 1) - a
  jns .dx_pos
  neg eax
  sar eax, 1
  neg eax
  jmp .dx_a
.dx_pos:
  sar eax, 1
.dx_a:
  sub eax, r9d
  mov r9d, eax
  xor r14d, r14d                                  ; dx = 0, dy = 1
  mov r15d, 1
.plot:
  mov ecx, [rsp + CL_XO]                          ; (xorg + x, y), (xorgo - x, y), (xorgo - x,
  add ecx, esi                                    ; d - y), (xorg + x, d - y)
  mov edx, edi
  call .pt
  mov ecx, [rsp + CL_XOO]
  sub ecx, esi
  mov edx, edi
  call .pt
  mov ecx, [rsp + CL_XOO]
  sub ecx, esi
  mov edx, [rsp + CL_D]
  sub edx, edi
  call .pt
  mov ecx, [rsp + CL_XO]
  add ecx, esi
  mov edx, [rsp + CL_D]
  sub edx, edi
  call .pt
  sub r10d, r12d                                  ; MIARCSTEP: b -= k1, then d' < 0: x += dx,
  test r11d, r11d                                 ; y += dy, a += k1, d' += b; else x++,
  jns .st_ge                                      ; y++, a += k3, d' -= a
  add esi, r14d
  add edi, r15d
  add r9d, r12d
  add r11d, r10d
  jmp .loop
.st_ge:
  inc esi
  inc edi
  add r9d, r13d
  sub r11d, r9d
  jmp .loop
.last:
  mov ecx, [rsp + CL_XO]                          ; the end: (xorg + x, y), (xorgo - x, d - y),
  add ecx, esi                                    ; and for an odd d (xorgo - x, y),
  mov edx, edi                                    ; (xorg + x, d - y)
  call .pt
  mov ecx, [rsp + CL_XOO]
  sub ecx, esi
  mov edx, [rsp + CL_D]
  sub edx, edi
  call .pt
  test dword [rsp + CL_D], 1
  jz .done
  mov ecx, [rsp + CL_XOO]
  sub ecx, esi
  mov edx, edi
  call .pt
  mov ecx, [rsp + CL_XO]
  add ecx, esi
  mov edx, [rsp + CL_D]
  sub edx, edi
  call .pt
.done:
  add rsp, 32
  pop r15
  pop r14
  pop r13
  pop r12
  pop rdi
  pop rsi
  pop rbx
  ret
.pt:                                              ; point (ecx, edx): bit 31 - x of row y
  cmp ecx, 31
  ja .pt_out
  cmp edx, 31
  ja .pt_out
  mov eax, 0x80000000
  shr eax, cl
  lea r8, [circ_rows]
  or [r8 + rdx*4], eax
.pt_out:
  ret

; ── text and 1-bit images ────────────────────────────────────────────────────────────────────────

; glyph(x ecx, X top row edx, w r8d, h r9d, pixel [rsp + 40]; grows: the rows, top first, bit 31
; the left pixel): its 1 bits in that pixel, through the scissor: an Edge record (flag 2, the rows
; in it), its box the glyph's cut to the scissor and the screen.  w and h are 1 .. 32.
glyph:
  sub rsp, 40
  mov eax, [rsp + 40 + 40]
  mov [e_pix], eax
  test r8d, r8d
  jle .out
  test r9d, r9d
  jle .out
  mov eax, 32
  cmp r8d, eax
  cmovg r8d, eax
  cmp r9d, eax
  cmovg r9d, eax
  mov [e_x0], ecx
  mov [bx0], ecx
  lea eax, [rcx + r8 - 1]
  mov [bx1], eax
  mov [e_w], r8d
  mov [e_h], r9d
  mov eax, [scr_h]                                ; raster rows: the bottom (ys) H - Y - h, the
  sub eax, edx                                    ; top H - 1 - Y
  sub eax, r9d
  mov [e_ys], eax
  mov [by0], eax
  lea eax, [rax + r9 - 1]
  mov [by1], eax
  mov eax, ecx                                    ; bit 31 at x
  neg eax
  and eax, 31
  mov [e_ax], eax
  mov eax, [e_ys]                                 ; slot dy at ys + dy
  neg eax
  and eax, 31
  mov [e_ay], eax
  mov ecx, r9d                                    ; the rows loaded: (1 << h) - 1
  mov eax, 1
  shl rax, cl
  dec rax
  mov [e_mask], eax
  lea rdx, [grows]                                ; slot dy = the row at ys + dy: row h - 1 - dy
  lea r10, [slots]
  xor eax, eax
.k:
  mov r11d, r9d
  sub r11d, eax
  dec r11d
  mov r11d, [rdx + r11*4]
  mov [r10 + rax*4], r11d
  inc eax
  cmp eax, r9d
  jb .k
  mov dword [e_flags], 2
  call clip
  test eax, eax
  jz .out
  call edge_put
.out:
  add rsp, 40
  ret

; u.lo E1 / E2 (9 + n words): terminal-font text, {x, y - ascent (relative), cell w, h, ngroups,
; nglyph, n, ngroups - 1, h - 1}, then each group's h rows, top first: k glyphs a word (5 for w
; <= 6, 4 for 7-8, 3 for 9-10, 2 for 11-16, else 1), glyph j's pixel i at bit 31 - j w - i, group
; g at x + g k w.  E1 (ImageText) first fills the cells in bg; both draw the glyphs' 1 bits in the
; colour.  (A group with fewer than k glyphs draws only theirs.)
hx_text:
  push rbx
  push rsi
  push rdi
  push r12
  push r13
  push r14
  push r15
  sub rsp, 64
  mov [rsp + 48], r8d                             ; (E1 or E2)
  cmp edx, 9
  jb .out
  mov rbx, rcx
  mov [rsp + 52], edx                             ; the words there are
  mov esi, [rbx]                                  ; x
  add esi, [cg_ox]
  mov edi, [rbx + 4]                              ; Y
  add edi, [cg_oy]
  mov r12d, [rbx + 8]                             ; w
  mov r13d, [rbx + 12]                            ; h
  test r12d, r12d
  jle .out
  test r13d, r13d
  jle .out
  cmp r13d, 32
  jg .out
  cmp r8d, 0x0e1
  jne .glyphs
  mov dword [x_copy], 1                           ; (ImageText draws in GXcopy: hx_textbg)
  mov eax, [rbx + 20]                             ; ImageText: the cells in bg
  imul eax, r12d
  mov ecx, esi
  lea r8d, [rsi + rax]
  mov edx, edi
  lea r9d, [rdi + r13]
  mov eax, [cg_bg]
  mov [rsp + 32], eax
  call solid_box
.glyphs:
  mov ecx, 5                                      ; k
  cmp r12d, 6
  jle .k
  mov ecx, 4
  cmp r12d, 8
  jle .k
  mov ecx, 3
  cmp r12d, 10
  jle .k
  mov ecx, 2
  cmp r12d, 16
  jle .k
  mov ecx, 1
.k:
  mov r14d, ecx                                   ; k
  mov r15d, [rbx + 20]                            ; the glyphs left
  lea rbx, [rbx + 9*4]                            ; the first group's rows
  sub dword [rsp + 52], 9
.group:
  test r15d, r15d
  jle .out
  cmp [rsp + 52], r13d
  jb .out
  xor eax, eax                                    ; its rows
.r:
  mov ecx, [rbx + rax*4]
  lea rdx, [grows]
  mov [rdx + rax*4], ecx
  inc eax
  cmp eax, r13d
  jb .r
  mov r8d, r14d                                   ; its width: min(k, left) w
  cmp r8d, r15d
  cmovg r8d, r15d
  imul r8d, r12d
  mov ecx, esi
  mov edx, edi
  mov r9d, r13d
  mov eax, [cg_color]
  mov [rsp + 32], eax
  call glyph
  mov eax, r14d                                   ; the next group: k w further
  imul eax, r12d
  add esi, eax
  sub r15d, r14d
  lea rbx, [rbx + r13*4]
  sub [rsp + 52], r13d
  jmp .group
.out:
  cmp dword [rsp + 48], 0x0e1                     ; (then ge.u loads the GC's program again)
  jne .ret
  mov dword [x_copy], 0
.ret:
  add rsp, 64
  pop r15
  pop r14
  pop r13
  pop r12
  pop rdi
  pop rsi
  pop rbx
  ret

; u.lo E3 (4 words): {x1, y1, x2, y2}, screen-absolute, exclusive: ImageText's background in bg.
; ImageText draws in GXcopy whatever the GC's alu, through its plane mask, as X11 has it: ge.u loads
; the copy program (merging when the GC's does) for E1's background and glyphs, then the GC's
; again; and from E3 for the E4 glyphs after it until u.hi C6 (hx_glyphend) or the next u.lo C3
; (INFERRED 2026-12-05 by injection into wm1: hle-x.md "alu and planemask").  E2 (PolyText) and E4
; without E3 take the GC's alu.
hx_textbg:
  sub rsp, 56
  cmp edx, 4
  jb .out
  mov dword [x_copy], 1
  mov eax, [cg_bg]
  mov [rsp + 32], eax
  mov r8d, [rcx + 8]
  mov r9d, [rcx + 12]
  mov edx, [rcx + 4]
  mov ecx, [rcx]
  call solid_box
.out:
  add rsp, 56
  ret

; u.hi C6 (1 word): GE_X_GLYPH_END, after E3's glyphs: ge.u loads the GC's program again (and
; 0x418E = 0, 0x4182 / 0x4183), so ImageText's GXcopy ends
hx_glyphend:
  mov dword [x_copy], 0
  ret

; u.lo E4 (7 + n words): one glyph, {x + lsb, y - ascent (relative), w, h, packed, n, n - 1}, then
; its rows, top first: packed (w <= 16), two a word (bits 31:16, then 15:0; bit 15 of each half
; the left pixel; an odd h's last half is junk), else one a word (bit 31 the left pixel).  Its 1
; bits in the colour.
hx_glyph:
  push rbx
  push rsi
  sub rsp, 40
  cmp edx, 7
  jb .out
  mov rbx, rcx
  mov esi, edx
  sub esi, 7                                      ; the row words there are
  mov r9d, [rbx + 12]                             ; h
  test r9d, r9d
  jle .out
  cmp r9d, 32
  jg .out
  lea rdx, [grows]
  xor eax, eax                                    ; row i
  cmp dword [rbx + 16], 0
  je .plain
.packed:
  mov ecx, eax
  shr ecx, 1
  cmp ecx, esi
  jae .out
  mov ecx, [rbx + 28 + rcx*4]
  test eax, 1
  jnz .lo
  and ecx, 0xffff0000
  jmp .put
.lo:
  shl ecx, 16
.put:
  mov [rdx + rax*4], ecx
  inc eax
  cmp eax, r9d
  jb .packed
  jmp .draw
.plain:
  cmp eax, esi
  jae .out
  mov ecx, [rbx + 28 + rax*4]
  mov [rdx + rax*4], ecx
  inc eax
  cmp eax, r9d
  jb .plain
.draw:
  mov ecx, [rbx]
  add ecx, [cg_ox]
  mov edx, [rbx + 4]
  add edx, [cg_oy]
  mov r8d, [rbx + 8]
  mov eax, [cg_color]
  mov [rsp + 32], eax
  call glyph
.out:
  add rsp, 40
  pop rsi
  pop rbx
  ret

; u.lo E0 (9 + n words): a 1-bit image, {x, y (screen-absolute, the top left), width, height, bit
; offset, wpr, n, height - 1, wpr - 1}, then the rows, top first: pixel i at bit 31 - ((offset + i)
; & 31) of word (offset + i) >> 5.  The colours are slot 0's, which X loads first: its fg on 1s,
; and with fill style 3 (opaque) its bg on 0s (INFERRED).  Drawn as glyphs of 32 x 32 at most.
hx_bitmap:
  push rbx
  push rsi
  push rdi
  push r12
  push r13
  push r14
  push r15
  sub rsp, 64
  cmp edx, 9
  jb .out
  mov rbx, rcx
  mov eax, [rbx + 20]                             ; wpr
  test eax, eax
  jz .out
  imul eax, [rbx + 12]
  add eax, 9
  cmp edx, eax
  jb .out
  xor r12d, r12d                                  ; the band's first row
.band:
  cmp r12d, [rbx + 12]
  jge .out
  xor r13d, r13d                                  ; the strip's first column
.strip:
  cmp r13d, [rbx + 8]
  jge .next_band
  mov r14d, [rbx + 12]                            ; rows: min(32, height - row)
  sub r14d, r12d
  mov eax, 32
  cmp r14d, eax
  cmovg r14d, eax
  mov r15d, [rbx + 8]                             ; columns: min(32, width - column)
  sub r15d, r13d
  cmp r15d, eax
  cmovg r15d, eax
  ; each row's 32 bits from bit offset + column
  xor r10d, r10d
.row:
  mov eax, r12d
  add eax, r10d
  imul eax, [rbx + 20]
  lea rsi, [rbx + 36 + rax*4]                     ; the row's words
  mov eax, [rbx + 16]
  add eax, r13d                                   ; its bit
  mov ecx, eax
  shr eax, 5                                      ; word
  and ecx, 31                                     ; shift
  mov edi, [rsi + rax*4]
  shl rdi, 32
  inc eax
  cmp eax, [rbx + 20]
  jae .one
  mov edx, [rsi + rax*4]
  or rdi, rdx
.one:
  shl rdi, cl
  shr rdi, 32
  lea rdx, [grows]
  mov [rdx + r10*4], edi
  inc r10d
  cmp r10d, r14d
  jb .row
  mov ecx, [rbx]
  add ecx, r13d
  mov edx, [rbx + 4]
  add edx, r12d
  mov r8d, r15d
  mov r9d, r14d
  mov eax, [cg_fg]
  mov [rsp + 32], eax
  call glyph
  cmp dword [cg_fill], 3
  jne .next_strip
  xor eax, eax                                    ; opaque: the 0 bits in bg
.inv:
  lea rdx, [grows]
  not dword [rdx + rax*4]
  inc eax
  cmp eax, r14d
  jb .inv
  mov ecx, [rbx]
  add ecx, r13d
  mov edx, [rbx + 4]
  add edx, r12d
  mov r8d, r15d
  mov r9d, r14d
  mov eax, [cg_bg]
  mov [rsp + 32], eax
  call glyph
.next_strip:
  add r13d, 32
  jmp .strip
.next_band:
  add r12d, 32
  jmp .band
.out:
  add rsp, 64
  pop r15
  pop r14
  pop r13
  pop r12
  pop rdi
  pop rsi
  pop rbx
  ret

; ── copies and images ────────────────────────────────────────────────────────────────────────────

; u.hi 7C (2 words): {IRIS GL PM_* name, value}: PM_SIZE (5) and PM_TTOB (8) kept, the rest as X
; sets it
hx_pixmode:
  cmp edx, 2
  jb .out
  mov eax, [rcx + 4]
  cmp dword [rcx], 5
  je .size
  cmp dword [rcx], 8
  jne .out
  mov [pm_ttob], eax
.out:
  ret
.size:
  mov [pm_size], eax
  ret

; u.hi C4 (1 word): 1 RGB transfers (32-bit ABGR), 0 colour indexes
hx_rgbmode:
  test edx, edx
  jz .out
  mov eax, [rcx]
  mov [rgb_mode], eax
.out:
  ret

; u.hi 89 (8 words): {w, h, sx, sy, dx, dy, h - 1, w - 1}, y the rectangles' raster bottom rows:
; the copy waits for u.hi FF (hx_go)
hx_copy:
  cmp edx, 6
  jb .out
  mov eax, [rcx]
  mov [cp_w], eax
  mov eax, [rcx + 4]
  mov [cp_h], eax
  mov eax, [rcx + 8]
  mov [cp_sx], eax
  mov eax, [rcx + 12]
  mov [cp_sy], eax
  mov eax, [rcx + 16]
  mov [cp_dx], eax
  mov eax, [rcx + 20]
  mov [cp_dy], eax
  mov dword [cp_on], 1
.out:
  ret

; img_hdr(u32 *rec rcx, x0 edx, y r8d, n r9d) -> eax = its entries: an Image record (gfx.inc
; DRAW_IMAGE) for a row of n pixels (1 .. FB_XW) from (x0, y), its 1 + ceil(n / IMG_PER) entries at
; rec cleared and the words every image's has written: the type, the row (DR_X0, DR_Y0, DR_X1),
; IMG_N and IMG_ROWS 1.  The caller writes the rest (IMG_A, IMG_KIND, the buffer, DR_WID, ...)
; and the pixels (GL's img_row, X's img_head).  Clobbers r10, r11, xmm0
img_hdr:
  push rdx
  lea eax, [r9 + IMG_PER - 1]                     ; 1 + ceil(n / 13) entries, cleared
  xor edx, edx
  mov r10d, IMG_PER
  div r10d
  pop rdx
  inc eax
  mov r11d, eax
  imul eax, eax, DRAW_WORDS * 4 / 16
  mov r10, rcx
  vpxor xmm0, xmm0, xmm0
.z:
  vmovdqu [r10], xmm0
  add r10, 16
  dec eax
  jnz .z
  mov dword [rcx + DR_TYPE*4], DRAW_IMAGE
  mov [rcx + DR_X0*4], edx
  mov [rcx + DR_Y0*4], r8d
  lea eax, [rdx + r9 - 1]
  mov [rcx + DR_X1*4], eax
  mov [rcx + IMG_N*4], r9d
  mov dword [rcx + IMG_ROWS*4], 1                 ; (one row a pixel)
  mov eax, r11d
  ret

; img_head(x0 ecx, y edx, n r8d, planes r9d, kind [rsp + 40]) -> rax = pixel 0's place: irec
; cleared for a row of n pixels (1 .. FB_XW) and its header made (img_hdr), drawn into the current
; GC's buffer; the caller puts pixel i's 48-bit word at its place (13 a data entry: words 1 + 2 j,
; 2 + 2 j) and calls img_put(n)
img_head:
  push rbx
  push rsi
  sub rsp, 40
  mov ebx, r9d                                    ; planes
  mov esi, [rsp + 40 + 16 + 40]                   ; kind
  mov r9d, r8d
  mov r8d, edx
  mov edx, ecx
  mov rcx, [irec_ptr]
  call img_hdr
  mov rax, [irec_ptr]
  mov [rax + IMG_A*4], ebx
  mov [rax + IMG_KIND*4], esi
  mov r10d, [cg_buf]
  mov [rax + draw_t.buf], r10d
  xor r10d, r10d                                  ; the GC's logic op ([18]: lop_now) and plane
  cmp dword [x_copy], 0                           ; mask ([25..26]): an Image record carries both
  jne .lop                                        ; (gfx.inc), an index's mask too
  mov r10d, [cg_lop]
.lop:
  mov [rax + draw_t.wid], r10d
  cmp dword [cg_mon], 0
  je .nomask
  mov r10d, [cg_mrg]
  or r10d, 0x80000000
  mov [rax + draw_t.cmask_rg], r10d
  mov r10d, [cg_mb]
  mov [rax + draw_t.cmask_b], r10d
.nomask:
  add rax, DRAW_WORDS * 4 + 4
  add rsp, 40
  pop rsi
  pop rbx
  ret

; img_put(n ecx): irec, a row of n pixels, into the draw list
img_put:
  lea eax, [rcx + IMG_PER - 1]
  xor edx, edx
  mov ecx, IMG_PER
  div ecx
  lea edx, [rax + 1]
  mov rcx, [irec_ptr]
  jmp hle_put

; snap_put(u32 *rec rcx, box *rdx, buf r8d, planes r9d): a Snap (gfx.inc DRAW_SNAP) of colour
; buffer buf's pixels in the box (x0, y0, x1, y1: four dwords, inclusive) into the draw list, made
; in rec's first entry: a copy's source, which its references (IMG_REFW) name (hx_go, hlegl.asm
; cp_snap).  In a plane draw mode or visual (planes' bits 3:0 2) the planes' values (its kind the
; planes: as raster.asm snap_note takes a Snap under the plane state).  Clobbers the volatile
; registers
snap_put:
  xor eax, eax
  mov r10d, DRAW_WORDS
.z:
  mov [rcx + r10*4 - 4], eax
  dec r10d
  jnz .z
  mov dword [rcx + DR_TYPE*4], DRAW_SNAP
  vmovdqu xmm0, [rdx]
  vmovdqu [rcx + DR_X0*4], xmm0
  mov [rcx + draw_t.buf], r8d
  mov eax, r9d
  and eax, 15
  cmp eax, 2
  jne .put
  mov [rcx + draw_t.a], r9d
.put:
  mov edx, 1
  jmp hle_put

; hx_go(): u.hi FF: the copy u.hi 89 asked for, if one waits (gfx/hle.asm h_pixgo; a read is its
; own).  The destination is cut to the scissor, the screen and where the source is on the screen;
; then a Snap of the source (the copy buffer takes its pixels as they are, so an overlapping copy
; comes out right) and an Image record a destination row whose pixel i names the copy buffer's
; pixel at (source x, source y): fields 2 and 1, field 3 = 0xFFE, field 0 the x (0 for the popup
; planes, as the GEs send them, and the overlay's and underlay's, GUESS: the raster doesn't read
; it).  Which planes move: the current GC's (CI8 the index, 0x201 everything: hle-x.md; a plane
; visual's planes, plane_a: the Snap takes their value, as raster.asm snap_note under the plane
; state, and the references write it into them).
hx_go:
  cmp dword [cp_on], 0
  jne .copy
  ret
.copy:
  mov dword [cp_on], 0
  push rbx
  push rsi
  push rdi
  push r12
  push r13
  push r14
  push r15
  sub rsp, 48
  call planes
  test eax, eax
  js .done
  mov r15d, eax                                   ; the planes ([4])
  mov eax, [cp_dx]
  mov [bx0], eax
  add eax, [cp_w]
  dec eax
  mov [bx1], eax
  mov eax, [cp_dy]
  mov [by0], eax
  add eax, [cp_h]
  dec eax
  mov [by1], eax
  call clip
  test eax, eax
  jz .done
  mov eax, [cp_dx]                                ; the destination of source column 0 ...
  sub eax, [cp_sx]
  mov ecx, [bx0]
  cmp ecx, eax
  cmovl ecx, eax
  mov [bx0], ecx
  add eax, [scr_w]                                ; ... and of the last
  dec eax
  mov ecx, [bx1]
  cmp ecx, eax
  cmovg ecx, eax
  mov [bx1], ecx
  mov eax, [cp_dy]
  sub eax, [cp_sy]
  mov ecx, [by0]
  cmp ecx, eax
  cmovl ecx, eax
  mov [by0], ecx
  add eax, [scr_h]
  dec eax
  mov ecx, [by1]
  cmp ecx, eax
  cmovg ecx, eax
  mov [by1], ecx
  mov eax, [bx0]
  cmp eax, [bx1]
  jg .done
  mov eax, [by0]
  cmp eax, [by1]
  jg .done
  mov eax, [cp_sx]                                ; the Snap of the source (snap_put)
  sub eax, [cp_dx]
  mov r12d, eax                                   ; source x - destination x
  mov ecx, [bx0]
  add ecx, eax
  mov [rsp + 32], ecx
  mov ecx, [bx1]
  add ecx, eax
  mov [rsp + 40], ecx
  mov eax, [cp_sy]
  sub eax, [cp_dy]
  mov r13d, eax                                   ; source y - destination y
  mov ecx, [by0]
  add ecx, eax
  mov [rsp + 36], ecx
  mov ecx, [by1]
  add ecx, eax
  mov [rsp + 44], ecx
  lea rcx, [rec]
  lea rdx, [rsp + 32]
  mov r8d, [cg_buf]
  mov r9d, r15d
  call snap_put
  mov r14d, [by0]                                 ; y
.row:
  mov ecx, [bx0]
  mov edx, r14d
  mov r8d, [bx1]
  sub r8d, ecx
  inc r8d
  mov esi, r8d                                    ; n
  mov r9d, r15d
  mov dword [rsp + 32], IMAGE_REF
  call img_head
  mov rdi, rax
  mov ecx, [bx0]                                  ; the source x
  add ecx, r12d
  mov edx, r14d                                   ; the source y << 12
  add edx, r13d
  and edx, 0xfff
  shl edx, 12
  xor ebx, ebx                                    ; i
  xor r8d, r8d                                    ; j: the pixel in its entry
.pix:
  mov r10d, ecx                                   ; (field 0 the x but 0 for a plane visual's)
  and r10d, 0xfff
  IMG_REFW eax, r9d, r10d, edx, r15d
  mov [rdi], eax
  mov [rdi + 4], r9d
  add rdi, 8
  inc ecx
  inc r8d
  cmp r8d, IMG_PER
  jb .same
  xor r8d, r8d
  add rdi, DRAW_WORDS * 4 - IMG_PER * 8
.same:
  inc ebx
  cmp ebx, esi
  jb .pix
  mov ecx, esi
  call img_put
  inc r14d
  cmp r14d, [by1]
  jle .row
.done:
  add rsp, 48
  pop r15
  pop r14
  pop r13
  pop r12
  pop rdi
  pop rsi
  pop rbx
  ret

; u.hi 8B (16 + n words): PutImage, {w, h, x, y (the raster bottom row), 4, 0, 0, 0x0F000000 |
; skip << 16, bpp, bpp, (unpacker), 0, n, h - 1, w - 1, skip + pad}, then h rows of n / h words
; (the first the top one with PM_TTOB), pixels MSB-first from bit 31 - skip.  An Image record a
; row: colour indexes (8 or 16 bits; the index in every field, as the GEs send them), or with
; u.hi C4 {1} 32-bit ABGR values (R in bits 7:0), each channel << 4 (CONFIRMED: shad62's 98 x 98
; RGB image, channels up to 255, draws the JIT's pixels), A to the alpha planes (CONFIRMED by
; injection: xl2's images with A bytes set, venice JIT's alpha planes A << 4; until 2026-12-08
; venice HLE wrote 0, which X's GetImage, RDK_ABGR, gives back).  Through the scissor.
hx_image:
  push rbx
  push rsi
  push rdi
  push r12
  push r13
  push r14
  push r15
  sub rsp, 64
  cmp edx, 16
  jb .out
  mov rbx, rcx
  mov eax, [rbx + 4]                              ; h
  test eax, eax
  jle .out
  mov ecx, [rbx + 48]                             ; n
  mov eax, edx
  sub eax, 16
  cmp ecx, eax
  ja .out
  mov eax, ecx                                    ; wpr = n / h
  xor edx, edx
  div dword [rbx + 4]
  mov [rsp + 40], eax
  test eax, eax
  jz .out
  call planes
  test eax, eax
  js .out
  mov r15d, eax                                   ; the planes
  cmp dword [rgb_mode], 0
  je .ci
  xor r15d, r15d                                  ; (RGB: values)
.ci:
  mov eax, [rbx + 8]                              ; the box
  mov [bx0], eax
  add eax, [rbx]
  dec eax
  mov [bx1], eax
  mov eax, [rbx + 12]
  mov [by0], eax
  add eax, [rbx + 4]
  dec eax
  mov [by1], eax
  call clip
  test eax, eax
  jz .out
  mov r14d, [by0]                                 ; y
.row:
  mov eax, r14d                                   ; its data row: from the top with PM_TTOB
  sub eax, [rbx + 12]
  cmp dword [pm_ttob], 0
  je .bu
  mov ecx, [rbx + 4]
  dec ecx
  sub ecx, eax
  mov eax, ecx
.bu:
  imul eax, [rsp + 40]
  lea rsi, [rbx + 64 + rax*4]                     ; its words
  mov ecx, [bx0]
  mov edx, r14d
  mov r8d, [bx1]
  sub r8d, ecx
  inc r8d
  mov [rsp + 44], r8d                             ; n
  mov r9d, r15d
  xor eax, eax                                    ; kind: 0 values, 1 colour indexes
  cmp dword [rgb_mode], 0
  jne .kind
  mov eax, 1
.kind:
  mov [rsp + 32], eax
  call img_head
  mov rdi, rax
  mov r12d, [bx0]                                 ; i: the image's column
  sub r12d, [rbx + 8]
  xor r13d, r13d                                  ; pixels made
  xor r10d, r10d                                  ; j
.pix:
  mov eax, r12d                                   ; the bit: skip + i bpp
  imul eax, [rbx + 32]
  FIELD ecx, [rbx + 28], 16, 0xff
  add eax, ecx
  mov ecx, eax
  shr eax, 5
  and ecx, 31
  mov edx, [rsi + rax*4]                          ; a 64-bit window from that word
  shl rdx, 32
  lea r8d, [rcx]
  add r8d, [rbx + 32]
  cmp r8d, 32
  jbe .win
  mov r8d, [rsi + rax*4 + 4]
  or rdx, r8
.win:
  shl rdx, cl
  mov ecx, 64
  sub ecx, [rbx + 32]
  shr rdx, cl                                     ; the pixel
  cmp dword [rgb_mode], 0
  jne .rgb
  IMG_IDX eax, r8d, edx                           ; an index, in every field
  jmp .put
.rgb:
  IMG_ABGR eax, r8d, edx, r9d                     ; R, G, B, A << 4 into fields 0, 1, 2, 3 (A,
.put:                                             ; which the GEs write to the alpha planes, as
  mov [rdi], eax                                  ; GL's ABGR images do)
  mov [rdi + 4], r8d
.next:
  add rdi, 8
  inc r10d
  cmp r10d, IMG_PER
  jb .same
  xor r10d, r10d
  add rdi, DRAW_WORDS * 4 - IMG_PER * 8
.same:
  inc r12d
  inc r13d
  cmp r13d, [rsp + 44]
  jb .pix
  mov ecx, [rsp + 44]
  call img_put
  inc r14d
  cmp r14d, [by1]
  jle .row
.out:
  add rsp, 64
  pop r15
  pop r14
  pop r13
  pop r12
  pop rdi
  pop rsi
  pop rbx
  ret

; u.hi 87 (6 words): {w, h, x, y (the raster bottom row), h - 1, w - 1}: the rectangle the read
; (u.hi FF: gfx/hle.asm h_pixgo, hx_read) answers (and readpixels' and readRGB's row: h_rdpixels)
hx_rdrect:
  cmp edx, 4
  jb .out
  mov eax, [rcx]
  mov [rd_w], eax
  mov eax, [rcx + 4]
  mov [rd_h], eax
  mov eax, [rcx + 8]
  mov [rd_x], eax
  mov eax, [rcx + 12]
  mov [rd_y], eax
.out:
  ret

; hx_read(u32 *out rcx, u32 max edx, rdm_t *mode r8) -> eax = its words: the answer to u.hi 87's
; read, or a GL context's u.hi 86 (RDK_FLOAT: the GEs' float path), at u.hi FF (gfx/hle.asm
; h_pixgo), what the program copies from the rdata page after the flag: h rows of ceil(w bpp / 32)
; words (rdm_t.shr's 0x100: one row's bits right behind the other's), each pixel's bits from bit 31
; down (as PutImage's), at most max words.  mode = 0: X's context, with X's own state (GetImage,
; venReadImage): u.hi 87's rectangle as it is (X's coordinates are the screen's), the top row first
; (X sends PM_TTOB 1 before its reads), bpp = PM_SIZE, the current GC's colour buffer, the colour
; index (the popup planes' value for the popup visual), or with u.hi C4 {1} an ABGR word, 32 bits.
; Else a GL context's read as gfx/hlegl.asm hgl_rdmode describes it: the window's origin added, its
; bits, what a pixel holds, the buffer (the depth too: as stored, or as GL's float) and the order of
; the rows.  An RGB channel is its 12-bit value's top 8 bits (RDK_GL's fields: hx_c12; RDK_FLOAT's
; floats c x 4097 / 2^24, or hx_fint of one), alpha the alpha planes' 12 bits alike (the colour's A
; bits 15:4, as raster_snap_pixel gives them the MPG; all ones until 2026-12-06, when neither model
; kept alpha).  The pixels are the GPU's, the frame buffer drawn up to date first and waited for
; (vk.asm vk_read_fb, as the JIT's host reads get theirs: raster.asm raster_snap_pixel).  A row off
; the screen is row y mod 1024: the RE's for row 1024, which reads row 0 (CONFIRMED by SGI's newtoy
; images: its window sat at y 0 there, and its SaveImage's 1,025 rows end with row 0's pixels
; again); below the screen by the same rule (INFERRED: our sessions' newtoy, a row lower, reads row
; -1 first; below since 2026-12-01, above since 2026-12-02); on a screen over 1024 rows high, mod
; 2048 (GUESS: a video format's past 1280 x 1024).  Zeros where there are none: left or right of the
; screen, its rows past the top there, getest (no GPU).  X's ReadDisplay (u.lo C7 {6, w} before each
; read: RDK_RAW) gets pixel word w of each pixel as venice JIT's host reads get it (raster.asm
; raw_word: the plane words, or both colour buffers' colours in the layout of the pixel's display
; ID's IMP entry), from the four bands (vk_read_fb's RD_SRC_RAW), which serve the reads of the 64
; rows either side while nothing is drawn (X reads each row five times, w = 0, 2, 4, 6, 8; zeros
; until 2026-12-07).
hx_read:
  push rbx
  push rsi
  push rdi
  push r12
  push r13
  push r14
  push r15
  sub rsp, 160                                    ; [32] vk_read_fb's 5th argument; [40..52] the
  mov rdi, rcx                                    ; rectangle on the screen, clipped; [56] a row's
                                                  ; bits; [60] RDK_*; [64] the band; [68] 1: the top row
                                                  ; first; [72] x, [76] y (the bottom row), [80] w,
                                                  ; [84] h: the rectangle on the screen; [88] raw;
                                                  ; [92] gn, [96] gbits, [100] gsrc (RDK_GL,
                                                  ; RDK_FLOAT); [104..120] RDK_FLOAT's R, G, B, A,
                                                  ; L; [124] RDK_RAW: a band's bytes in the
                                                  ; read-back; [128] the mode; [136] the bits a
                                                  ; pixel of the answer; [140] rdm_t.shr; [144] gty
  mov dword [rsp + 140], 0
  test r8, r8
  jnz .gl
  mov eax, [pm_size]                              ; X's: bits a pixel
  mov [rsp + 136], eax
  mov dword [rsp + 60], RDK_ABGR                  ; what a pixel holds
  mov eax, [cg_buf]                               ; the GC's colour buffer
  mov [rsp + 64], eax
  cmp dword [rgb_mode], 0
  je .xci
  mov dword [rsp + 136], 32
  jmp .xmode
.xci:
  mov r8d, edx
  call planes                                     ; (eax, ecx, edx)
  mov edx, r8d
  mov dword [rsp + 60], RDK_INDEX
  mov ecx, eax
  and ecx, 15
  cmp ecx, 2
  jne .xmode
  shr eax, 4                                      ; a plane visual: its planes' value, as an
  and eax, 3                                      ; index (raster.asm raster_snap_pixel under the
  mov dword [rsp + 60], RDK_POPUP                 ; plane state), from the plane words
  mov dword [rsp + 64], 4                         ; (vk_read_fb's source 4): the popup planes, the
  jz .xmode                                       ; overlay's banks or the underlay
  add eax, RDK_OVERLAY0 - 1
  mov [rsp + 60], eax
.xmode:
  mov dword [rsp + 68], 1
  mov eax, [rd_x]
  mov [rsp + 72], eax
  mov eax, [rd_y]
  mov [rsp + 76], eax
  mov eax, [rd_raw]
  mov [rsp + 88], eax
  test eax, eax
  jz .bpp
  cmp dword [rd_word], 63                         ; ReadDisplay's (u.lo C7 {6, w}): pixel word w,
  ja .bpp                                         ; 32 bits, from the four bands (zeros before the
  mov dword [rsp + 60], RDK_RAW                   ; first {6, w})
  mov dword [rsp + 64], RD_SRC_RAW
  mov dword [rsp + 88], 0
  mov dword [rsp + 136], 32
  jmp .bpp
.gl:
  mov [rsp + 128], r8
  mov eax, [r8 + rdm_t.bpp]                       ; a GL context's (hgl_rdmode)
  mov [rsp + 136], eax
  mov eax, [r8 + rdm_t.shr]
  mov [rsp + 140], eax
  mov eax, [r8 + rdm_t.kind]
  mov [rsp + 60], eax
  xor ecx, ecx
  cmp eax, RDK_NONE
  sete cl
  mov [rsp + 88], ecx                             ; (1: zeros)
  mov eax, [r8 + rdm_t.band]
  mov [rsp + 64], eax
  mov eax, [r8 + rdm_t.ttob]
  mov [rsp + 68], eax
  mov eax, [rd_x]
  add eax, [r8 + rdm_t.dx]
  mov [rsp + 72], eax
  mov eax, [rd_y]
  add eax, [r8 + rdm_t.dy]
  mov [rsp + 76], eax
  mov eax, [r8 + rdm_t.gn]
  mov [rsp + 92], eax
  mov eax, [r8 + rdm_t.gbits]
  mov [rsp + 96], eax
  mov eax, [r8 + rdm_t.gsrc]
  mov [rsp + 100], eax
  mov eax, [r8 + rdm_t.gty]
  mov [rsp + 144], eax
  cmp dword [rsp + 60], RDK_GL                    ; (packed components: gn gbits a pixel, 8 to
  je .gbpp                                        ; 128)
  cmp dword [rsp + 60], RDK_FLOAT
  jne .bpp
.gbpp:
  mov eax, [rsp + 92]
  imul eax, [rsp + 96]
  mov [rsp + 136], eax
  jmp .bpp_ok
.bpp:
  cmp dword [rsp + 136], 8                        ; bits a pixel: 8, 16 or 32
  je .bpp_ok
  cmp dword [rsp + 136], 16
  je .bpp_ok
  mov dword [rsp + 136], 32
.bpp_ok:
  mov eax, [rd_w]                                 ; w and h (0 over 4096)
  xor ecx, ecx
  cmp eax, 4096
  cmova eax, ecx
  mov [rsp + 80], eax
  mov eax, [rd_h]
  cmp eax, 4096
  cmova eax, ecx
  mov [rsp + 84], eax
  mov eax, [rsp + 80]                             ; a row's bits, whole words but rectread's
  imul eax, [rsp + 136]
  test byte [rsp + 141], 1
  jnz .packed
  add eax, 31
  and eax, -32
.packed:
  mov [rsp + 56], eax
  imul eax, [rsp + 84]                            ; then the words, at most max
  add eax, 31
  shr eax, 5
  cmp eax, edx
  cmova eax, edx
  mov r15d, eax                                   ; the words
  xor ecx, ecx
.z:
  cmp ecx, r15d
  jae .zd
  mov dword [rdi + rcx*4], 0
  inc ecx
  jmp .z
.zd:
  cmp dword [rsp + 88], 0
  jne .done
  mov eax, [rsp + 72]                             ; the rectangle on the screen
  xor ecx, ecx
  cmp eax, ecx
  cmovl eax, ecx
  mov [rsp + 40], eax                             ; x0
  mov eax, [rsp + 72]
  add eax, [rsp + 80]
  dec eax
  mov ecx, [g_recfg + recfg.xmax]
  cmp eax, ecx
  cmovg eax, ecx
  mov [rsp + 44], eax                             ; x1
  mov eax, [rsp + 76]
  xor ecx, ecx
  cmp eax, ecx
  cmovl eax, ecx
  mov [rsp + 48], eax                             ; y0
  mov eax, [rsp + 76]
  add eax, [rsp + 84]
  dec eax
  mov ecx, [g_recfg + recfg.ymax]
  cmp eax, ecx
  cmovg eax, ecx
  mov [rsp + 52], eax                             ; y1
  cmp dword [rsp + 76], 0                         ; (a read reaching off the screen, below or
  jl .wrapall                                     ; above: its rows wrap, .rrow, so the whole
  mov eax, [rsp + 76]                             ; height is read)
  add eax, [rsp + 84]
  cmp eax, [g_recfg + recfg.h]
  jle .noneg
.wrapall:
  mov dword [rsp + 48], 0
  mov eax, [g_recfg + recfg.ymax]
  mov [rsp + 52], eax
.noneg:
  mov eax, [rsp + 40]
  cmp eax, [rsp + 44]
  jg .done
  mov eax, [rsp + 48]
  cmp eax, [rsp + 52]
  jg .done
  cmp dword [rsp + 60], RDK_RAW
  jne .fetch
  ; ReadDisplay: the four bands of the read's columns and the 64 rows either side, read back once,
  ; serve the reads of those rows while nothing has been drawn and rb still holds them (g_draw_seq,
  ; g_rb_gen: as raster.asm raster_snap_pixel's), the rows' five words and the rows below
  cmp dword [rdc_ok], 0
  je .rdc_new
  mov eax, [g_draw_seq]
  cmp eax, [rdc_seq]
  jne .rdc_new
  mov eax, [g_rb_gen]
  cmp eax, [rdc_gen]
  jne .rdc_new
  mov eax, [rsp + 40]
  cmp eax, [rdc_x0]
  jl .rdc_new
  mov eax, [rsp + 44]
  cmp eax, [rdc_x1]
  jg .rdc_new
  mov eax, [rsp + 48]
  cmp eax, [rdc_y0]
  jl .rdc_new
  mov eax, [rsp + 52]
  cmp eax, [rdc_y1]
  jle .rdc_use
.rdc_new:
  mov dword [rdc_ok], 0
  mov ecx, [rsp + 40]
  mov [rdc_x0], ecx
  mov r8d, [rsp + 44]
  mov [rdc_x1], r8d
  mov edx, [rsp + 48]
  sub edx, 64
  xor eax, eax
  cmp edx, eax
  cmovl edx, eax
  mov [rdc_y0], edx
  mov r9d, [rsp + 52]
  add r9d, 64
  mov eax, [g_recfg + recfg.ymax]
  cmp r9d, eax
  cmovg r9d, eax
  mov [rdc_y1], r9d
  mov dword [rsp + 32], RD_SRC_RAW
  call vk_read_fb
  test rax, rax
  jz .done
  mov [rdc_ptr], rax
  mov eax, [g_draw_seq]
  mov [rdc_seq], eax
  mov eax, [g_rb_gen]
  mov [rdc_gen], eax
  mov dword [rdc_ok], 1
.rdc_use:
  mov eax, [rdc_x0]                               ; (the read's pixels found by the kept
  mov [rsp + 40], eax                             ; rectangle)
  mov ecx, [rdc_x1]
  mov [rsp + 44], ecx
  sub ecx, eax
  inc ecx
  mov eax, [rdc_y0]
  mov [rsp + 48], eax
  mov edx, [rdc_y1]
  mov [rsp + 52], edx
  sub edx, eax
  inc edx
  imul ecx, edx
  shl ecx, 3
  mov [rsp + 124], ecx                            ; (a band's bytes)
  mov rax, [rdc_ptr]
  jmp .have_px
.fetch:
  mov eax, [rsp + 64]                             ; the pixels, from the band
  mov [rsp + 32], eax
  mov ecx, [rsp + 40]
  mov edx, [rsp + 48]
  mov r8d, [rsp + 44]
  mov r9d, [rsp + 52]
  call vk_read_fb
  test rax, rax
  jz .done
.have_px:
  mov rsi, rax                                    ; rows y0 up, x1 - x0 + 1 pixels of 4 u16
  xor r13d, r13d                                  ; the answer's row r
.row:
  cmp r13d, [rsp + 84]
  jge .done
  mov eax, [rsp + 76]                             ; its raster row: y + r from the bottom, or
  add eax, r13d                                   ; y + h - 1 - r from the top
  cmp dword [rsp + 68], 0
  je .rrow
  mov eax, [rsp + 76]
  add eax, [rsp + 84]
  dec eax
  sub eax, r13d
.rrow:
  and eax, [g_recfg + recfg.rowm]                 ; a row off the screen is row y mod 1024 on the
                                                  ; RE (row 1024 row 0: SGI's newtoy images,
                                                  ; docs/re-raster.md "The readback path"; when it
                                                  ; was read too), mod 2048 on a higher screen
                                                  ; (GUESS)
  cmp eax, [rsp + 48]
  jl .next_row
  cmp eax, [rsp + 52]
  jg .next_row
  sub eax, [rsp + 48]
  mov ecx, [rsp + 44]
  sub ecx, [rsp + 40]
  inc ecx
  imul eax, ecx
  mov r14d, eax                                   ; its first pixel in the read-back
  mov r12d, r13d                                  ; its first bit in the answer
  imul r12d, [rsp + 56]
  xor ebx, ebx                                    ; the column i
.col:
  cmp ebx, [rsp + 80]
  jge .next_row
  mov eax, [rsp + 72]
  add eax, ebx
  cmp eax, [rsp + 40]
  jl .next_col
  cmp eax, [rsp + 44]
  jg .next_col
  sub eax, [rsp + 40]
  add eax, r14d
  lea rdx, [rsi + rax*8]                          ; the pixel: R, G, B, A
  mov ecx, [rsp + 60]
  cmp ecx, RDK_RAW
  je .rawpx
  cmp ecx, RDK_ABGR
  je .abgr
  cmp ecx, RDK_RGBA
  je .rgba
  cmp ecx, RDK_DEPTH
  je .depth
  cmp ecx, RDK_DEPTHF8
  je .depth
  cmp ecx, RDK_DEPTHF
  je .depthf
  cmp ecx, RDK_GL
  je .glpix
  cmp ecx, RDK_FLOAT
  je .fpix
  movzx eax, word [rdx]                           ; the index
  cmp ecx, RDK_RED
  je .red
  cmp ecx, RDK_OVERLAY0
  jae .plane
  cmp ecx, RDK_POPUP
  jne .val
  movzx eax, word [rdx + 4]                       ; (the popup planes: the plane words' B, word
  shr eax, 14                                     ; 0's bits 15:14)
  jmp .val
.red:
  and eax, 0xfff
  jmp .val
.plane:                                           ; (the plane words: R = word 3, the overlay's
  cmp ecx, RDK_UNDERLAY                           ; bank 0 in bits 15:8 and bank 1 in 7:0; G =
  jne .pl3                                        ; word 2, the underlay in 15:8)
  movzx eax, word [rdx + 2]
.pl3:
  cmp ecx, RDK_OVERLAY1
  je .plo
  shr eax, 8
.plo:
  movzx eax, al
  jmp .val
.depth:
  movzx eax, word [rdx]                           ; the depth: bits 15:0 in R, 31:16 in G
  movzx ecx, word [rdx + 2]
  shl ecx, 16
  or eax, ecx
  cmp dword [rsp + 60], RDK_DEPTH
  je .val
  movzx ecx, al                                   ; (readRGB's: D 31:24, 19:12 and 7:0 in bytes 3,
  shl ecx, 8                                      ; 2 and 1)
  mov r8d, eax
  shl r8d, 4
  and r8d, 0xff0000
  and eax, 0xff000000
  or eax, ecx
  or eax, r8d
  jmp .val
.depthf:
  movzx eax, word [rdx]                           ; the depth D, signed, as ge.u makes GL's float
  movzx ecx, word [rdx + 2]                       ; of it: f32(b + f32(s x f32(D))), each step
  shl ecx, 16                                     ; rounded to nearest (the 6.2 master's ge.u,
  or eax, ecx                                     ; sub_FFEB6C68: CONFIRMED bit for bit on vl5's
  vcvtsi2ss xmm0, xmm0, eax                       ; reads), s and b its context's 0x2F804028 and
  vmulss xmm0, xmm0, [f_rd_dscl]                  ; 0x3F004018; nothing clamped: D0 = 0x80001000
  vaddss xmm0, xmm0, [f_rd_dbias]                 ; gives 0 and D1 = 0x7F800000 1.0 (until
  vmovd eax, xmm0                                 ; 2026-12-08 (D - D0) / (D1 - D0) in doubles,
  mov edx, [rsp + 144]                            ; one ulp above ge.u's on a few pixels in 100)
  cmp edx, RDT_FLOAT
  je .val
  mov ecx, [rsp + 136]                            ; an integer type: 12 bits of it
  call hx_fint
  jmp .val
.glpix:
  xor r11d, r11d                                  ; RDK_GL: each component j, from its source
.gcomp:                                           ; (gsrc's byte j)
  cmp r11d, [rsp + 92]
  jae .next_col
  mov ecx, r11d
  shl ecx, 3
  FIELD eax, [rsp + 100], cl, 0xff
  cmp eax, 3
  ja .gint
  movzx eax, word [rdx + rax*2]                   ; R, G or B, 12 bits, or A (3: the alpha
  jb .g12                                         ; planes, the colour's A bits 15:4)
  shr eax, 4
.g12:
  and eax, 0xfff
  mov ecx, [rsp + 96]
  call hx_c12
  jmp .gput
.gint:                                            ; an integer: the stencil (the depth band's B,
  mov ecx, eax                                    ; 8 bits) or the colour index
  movzx eax, byte [rdx + 4]
  cmp ecx, 4
  je .gi
  movzx eax, word [rdx]
.gi:
  cmp dword [rsp + 144], RDT_FLOAT
  jne .gi7
  vcvtsi2ss xmm0, xmm0, eax
  vmovd eax, xmm0
  jmp .gput
.gi7:
  cmp dword [rsp + 144], RDT_INT                  ; (GL_BYTE: GL's mask 2^7 - 1; the wider signed
  jne .gput                                       ; types' keep every bit)
  cmp dword [rsp + 96], 8
  jne .gput
  and eax, 0x7f
.gput:
  mov r9d, [rsp + 96]
  mov r10d, [rsp + 92]
  call hx_comp
  inc r11d
  jmp .gcomp
.fpix:
  mov r9, [rsp + 128]                             ; RDK_FLOAT, the GEs' float path (u.hi 86): R,
  xor ecx, ecx                                    ; G, B and A (the alpha planes, the colour's A
.fch:                                             ; bits 15:4) each c 4097 / 2^24, exactly
  movzx eax, word [rdx + rcx*2]                   ; (INFERRED: ge.u's own floats under venice JIT,
  cmp ecx, 3                                      ; 24,320 of them in gt3's float-path reads;
  jne .f12                                        ; neither c / 4095 nor c (1 / 4095) in single
  shr eax, 4                                      ; precision), then the channel's scale and bias
.f12:                                             ; (glPixelTransfer's, single precision: GUESS at
  and eax, 0xfff                                  ; the GEs' order, exact at 1 and 0) and
  imul eax, eax, 4097                             ; MAP_COLOR's map as the draw path's
  vcvtsi2ss xmm0, xmm0, eax                       ; (gfx/hlegl.asm af_row, ge.u's rule there:
  vmulss xmm0, xmm0, [f_rd_2m24]                  ; GUESS that its reads map alike)
  vmulss xmm0, xmm0, [r9 + rdm_t.fs + rcx*4]
  vaddss xmm0, xmm0, [r9 + rdm_t.fb + rcx*4]
  cmp dword [r9 + rdm_t.fmap], 0
  je .fput
  vmovd eax, xmm0                                 ; (v clamped by its bits: the sign 0, above 1.0
  test eax, eax                                   ; 1.0, a NaN too; the entry trunc((double)
  jns .fmpos                                      ; ((entries - 1) v, single) + 1/2), the map's
  xor eax, eax                                    ; word, past the table 0)
.fmpos:
  cmp eax, 0x3f800000
  jbe .fmv
  mov eax, 0x3f800000
.fmv:
  vmovd xmm0, eax
  vmulss xmm0, xmm0, [r9 + rdm_t.fmsz + rcx*4]
  vcvtss2sd xmm0, xmm0, xmm0
  vaddsd xmm0, xmm0, [d_rd_half]
  vcvttsd2si eax, xmm0
  add eax, [r9 + rdm_t.fmoff + rcx*4]
  xor r10d, r10d
  cmp eax, [r9 + rdm_t.fmn]
  jae .fmput
  mov r10, [r9 + rdm_t.fmtab]
  mov r10d, [r10 + rax*4]
.fmput:
  vmovd xmm0, r10d
.fput:
  vmovss [rsp + 104 + rcx*4], xmm0
  inc ecx
  cmp ecx, 4
  jb .fch
  vmovss xmm0, [rsp + 104]                        ; L = R + G + B (GL's; GUESS at the GEs' order)
  vaddss xmm0, xmm0, [rsp + 108]
  vaddss xmm0, xmm0, [rsp + 112]
  vmovss [rsp + 120], xmm0
  xor r11d, r11d                                  ; each component j, from its source (gsrc's
.fcomp:                                           ; byte j: 0-3 R, G, B, A, 4 L), clamped to [0,
  cmp r11d, [rsp + 92]                            ; 1] (GL's final conversion; a NaN 0); a float
  jae .next_col                                   ; as it is, else hx_fint's bits of it
  mov ecx, r11d
  shl ecx, 3
  FIELD eax, [rsp + 100], cl, 7
  vmovss xmm0, [rsp + 104 + rax*4]
  vmaxss xmm0, xmm0, [f_rd_zero]
  vminss xmm0, xmm0, [f_rd_one]
  vmovd eax, xmm0
  mov edx, [rsp + 144]
  cmp edx, RDT_FLOAT
  je .fput2
  mov ecx, [rsp + 96]
  call hx_fint
.fput2:
  mov r9d, [rsp + 96]
  mov r10d, [rsp + 92]
  call hx_comp
  inc r11d
  jmp .fcomp
.rawpx:
  mov ecx, [rd_word]                              ; ReadDisplay's pixel word w (raster.asm
  mov r8d, [rsp + 124]                            ; raw_word: buffer 1, the depth and the plane
  call raw_word                                   ; words a band, two and three on)
  jmp .val
.rgba:
  movzx eax, word [rdx + 4]                       ; R << 24 | G << 16 | B << 8 | A, each 8 bits
  shr eax, 4
  movzx eax, al
  shl eax, 8
  movzx ecx, word [rdx + 2]
  shr ecx, 4
  movzx ecx, cl
  shl ecx, 16
  or eax, ecx
  movzx ecx, word [rdx]
  shr ecx, 4
  movzx ecx, cl
  shl ecx, 24
  or eax, ecx
  movzx ecx, byte [rdx + 7]                       ; (A: the alpha planes' top 8 bits, the
  or eax, ecx                                     ; colour's A bits 15:8)
  jmp .val
.abgr:
  movzx eax, word [rdx]
  shr eax, 4
  movzx eax, al
  movzx ecx, word [rdx + 2]
  shr ecx, 4
  movzx ecx, cl
  shl ecx, 8
  or eax, ecx
  movzx ecx, word [rdx + 4]
  shr ecx, 4
  movzx ecx, cl
  shl ecx, 16
  or eax, ecx
  movzx ecx, byte [rdx + 7]                       ; (A: the alpha planes' top 8 bits, the
  shl ecx, 24                                     ; colour's A bits 15:8)
  or eax, ecx
.val:
  mov ecx, [rsp + 140]
  shr eax, cl
  mov ecx, ebx                                    ; its bits: i PM_SIZE from bit 31 down
  imul ecx, [rsp + 136]
  add ecx, r12d
  mov r8d, ecx
  shr r8d, 5                                      ; the word
  cmp r8d, r15d
  jae .next_col
  mov r9d, [rsp + 136]
  cmp r9d, 32
  je .whole                                       ; (8 / 16 bits: masked, shifted to 32 -
  mov r10d, 1                                     ; PM_SIZE - (bit & 31))
  shlx r10d, r10d, r9d
  dec r10d
  and eax, r10d
  and ecx, 31
  add ecx, r9d
  neg ecx
  add ecx, 32
  shl eax, cl
.whole:
  or [rdi + r8*4], eax
.next_col:
  inc ebx
  jmp .col
.next_row:
  inc r13d
  jmp .row
.done:
  mov eax, r15d
  add rsp, 160
  pop r15
  pop r14
  pop r13
  pop r12
  pop rdi
  pop rsi
  pop rbx
  ret

; hx_fint(xmm0 = a float, ecx = bits 8, 16 or 32, edx = RDT_UINT or RDT_INT) -> eax: a read's float as
; an integer: the GEF's F0p12 field (clamped to [0, 4095 / 4096], x 4096, truncated), then hx_c12.  A
; signed type's float is scaled by 0x3EFFFFFF first, a half less one unit in its last place, so that
; 1.0 gives 0x7FF: GL_BYTE's 127, GL_SHORT's 0x7FF7 and GL_INT's 0x7FF7FF7F (CONFIRMED 2026-12-22 from
; 6.5.22's ge.u: its stages' stores into the packer for every format and type, on made-up pixels).
; Clobbers r8, xmm0
hx_fint:
  cmp edx, RDT_INT
  jne .u
  vmulss xmm0, xmm0, [f_rd_sgn]
.u:
  vmaxss xmm0, xmm0, [f_rd_zero]
  vmulss xmm0, xmm0, [f_rd_4096]
  vcvttss2si eax, xmm0                            ; (v >= 0: truncation is the floor)
  mov r8d, 4095
  cmp eax, r8d
  cmova eax, r8d
; hx_c12(eax = 12 bits c, ecx = bits 8, 16 or 32) -> eax: c in that many bits: its top 8, c << 4 | c >>
; 8 or c << 20 | c << 8 | c >> 4 (the packers', as ge.u sets them: hgl_rdmode).  Clobbers r8
hx_c12:
  mov r8d, eax
  cmp ecx, 16
  ja .b32
  je .b16
  shr eax, 4
  ret
.b16:
  shl eax, 4
  shr r8d, 8
  or eax, r8d
  ret
.b32:
  imul eax, eax, 0x100100                         ; (c << 20 | c << 8)
  shr r8d, 4
  or eax, r8d
  ret

; hx_comp(eax = a component's bits, ebx = the column, r11d = the component, r9d = its bits, 8, 16 or
; 32, r10d = the components a pixel, r12d = the row's first bit, r15d = the answer's words, rdi = the
; answer): into its place, (column x components + component) x bits behind the row's first, a word's
; from bit 31 down.  Clobbers eax, ecx, r8, r10
hx_comp:
  imul r10d, ebx
  add r10d, r11d
  imul r10d, r9d
  add r10d, r12d
  mov r8d, r10d
  shr r8d, 5
  cmp r8d, r15d
  jae .out
  and r10d, 31
  mov ecx, 32
  sub ecx, r10d
  sub ecx, r9d
  bzhi eax, eax, r9d                              ; (its low bits; 32: all)
  shl eax, cl
  or [rdi + r8*4], eax
.out:
  ret

; ── u.lo E6 (6 words): window planes ────────────────────────────────────────────────────────────
; {mode, id, x1, y1, x2, y2}, the corners inclusive and screen-absolute; the scissor doesn't clip
; it.  Each mode is a plane program of ge.u's that writes one field of one plane word over the box
; (an op-0 rectangle, no clip-ID test), as the GEs' fills do in the raster models: a Fill with [8]
; bits 6 and 1, word w's [20 + w] = M | V << 16, nothing else written (gfx.inc).  e6_tab: {mode,
; word, M, the id's mask, its shift, a constant}, V = (id & mask) << shift | constant, each mode
; read off ge.u's output, injected into wm1 (2026-12-06, docs/re/hle-x.md's table: the window ID,
; the overlay display ID, the clip IDs of the main planes, the overlay and the underlay, X's
; opaque-normal bits, the overlay's flags (which the models make from word 3: nothing), the
; overlay's banks, the underlay enable and the popup planes); another mode draws nothing.
hx_wplanes:
  push rbx
  sub rsp, 32
  cmp edx, 6
  jb .out
  mov rbx, rcx
  lea r8, [e6_tab]
  mov eax, [rbx]
.find:
  cmp dword [r8], -1
  je .out
  cmp [r8], eax
  je .found
  add r8, E6_WORDS*4
  jmp .find
.found:
  call zrec
  mov dword [rec + 0*4], DRAW_FILL
  mov dword [rec + FILL_ZF*4], 64 | 2
  mov eax, [rbx + 4]                              ; V = (id & mask) << shift | constant
  and eax, [r8 + 4*4]
  mov ecx, [r8 + 5*4]
  shl eax, cl
  or eax, [r8 + 3*4]
  shl eax, 16
  or eax, [r8 + 2*4]                              ; | M
  mov ecx, [r8 + 1*4]
  lea rdx, [rec]
  mov [rdx + 20*4 + rcx*4], eax
  mov eax, [rbx + 8]
  xor ecx, ecx
  cmp eax, ecx
  cmovl eax, ecx
  mov [rec + 1*4], eax
  mov eax, [rbx + 16]
  mov ecx, [scr_w]
  dec ecx
  cmp eax, ecx
  cmovg eax, ecx
  mov [rec + 3*4], eax
  mov eax, [scr_h]
  dec eax
  sub eax, [rbx + 20]
  xor ecx, ecx
  cmp eax, ecx
  cmovl eax, ecx
  mov [rec + 2*4], eax
  mov eax, [scr_h]
  dec eax
  sub eax, [rbx + 12]
  mov ecx, [scr_h]
  dec ecx
  cmp eax, ecx
  cmovg eax, ecx
  mov [rec + 4*4], eax
  mov eax, [rec + 1*4]
  cmp eax, [rec + 3*4]
  jg .out
  mov eax, [rec + 2*4]
  cmp eax, [rec + 4*4]
  jg .out
  call put1
.out:
  add rsp, 32
  pop rbx
  ret

PIPE_STATE_FITS PS_HLEX
