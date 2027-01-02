;
; raster.asm - the GE's raster output stream -> the draw list
;
; ════════════════════════════════════════════════════════════════════════════════════════════════
;  Each primitive becomes one record in the draw list (g_draw_cur; gfx.inc: Fill, Snap, Edge, Tri,
;  Image), with no per-row or per-pixel raster work here: vk.asm vk_draw cuts the list into
;  batches, and the GPU finds the pixels (edgerun.comp, bin.comp, raster.comp).  Also here: a host
;  read's pixels (raster_snap_pixel) and the DG2's VC bus (gfx_vc: the tables present.comp shows
;  through).
;
;  The GE's output stores go through the GEF output conversion (gfx/gef.asm, after
;  tools/re/repipe/gefconv.c) and arrive here as Triangle Bus words: (register, 48-bit word), one per
;  store with SEND.  Everything below is inferred from what the GE code sends and what the PROM,
;  the X server and GL programs draw (tools/re/repipe/raster.c, whose semantics this follows exactly);
;  nothing is confirmed on hardware:
;
;  Passthrough, reg 0x7F: word = raster-board register address (47:32) | value (31:0):
;    0x4190 / 0x4192  x0 / x1, 0x4191 / 0x4193  y0 / y1 (inclusive); writing 0x4194 fills the
;                     rectangle.  x is in fragment-generator interleaved form,
;                     x' = (x / 10) << 4 | ((x / 2) % 5) << 1 | (x & 1)
;                     (5 fragment generators, each with 2 adjacent columns of a 10-pixel group).
;                     The value written to 0x4194 (GUESS, raster.c): 0 the rectangle, 4 a
;                     clear of rows from x0 (0x4190 bits 12:0) over whole 80-pixel blocks (x1
;                     is never written): the table at 0x8040 on, 16-bit entries (high half
;                     first) to the first with bit 15 clear, counts them in its entries' bits
;                     11:7, inverted (FITTED, raster.c), clipped to the scissor's right edge;
;                     blocks past x = 1279 wrap to x = 0 (GUESS: SGI's 'white' / 'black');
;                     a table with no entry of kind 0xC (bits 15:12) writes no colour planes
;                     (the X server's window-ID / overlay clears) and draws nothing, unless it
;                     writes only the stencil (a Fill of no colour) or has kind 0xD and no kind
;                     3 (a Fill clearing the popup planes); 0xC a read (with 0x4196
;                     = 1: the rectangle, whole 10-pixel leaps from 0x4190 / 0x4192 bits 12:0,
;                     goes back to the CP through g_raster_readback, and a Snap entry keeps the
;                     pixels as they are now for the references the copy then writes).
;    0x8008 / 0x8009 / 0x800A / 0x800C  the fill colour, a pixel packed by the GE for the
;                     frame buffer's mode (raster.c):
;                     0x8000 bit 24 clear (the PROM; fitted on its setup's 19 colours, low nibbles
;                     unseen): B[11:8] = 8008[15:12], B[7:4] = 800A[31:28], G[11:4] = 800A[19:12],
;                     R[11:8] = 800C[27:24], R[7:4] = 800C[19:16];
;                     bit 24 set (GL's RGB window; measured from ge.u's clear): R = 800A[27:24] <<
;                     8 | 800A[19:12], G = 8009[27:20] << 4 | 800A[31:28], B = 8008[15:12] << 8 |
;                     8008[7:0] (A in 8008[31:24] / [19:16], unused);
;                     bits 23:21 clear, not the popup planes (SGI's fast-clear streams 'white' /
;                     'black': "rgba 12 bits each"): R = 8008[31:20], G = 8008[19:8], B =
;                     8008[7:0] << 4 | 8009[31:28] (the order a GUESS: both colours are grey)
;    0x4140 + i       glyph bitmap row i (bottom row first), 32 pixels, MSB = left (GUESS: the
;                     whole word: the textport's 8-pixel glyphs leave bits 23:0 clear, X's text
;                     packs two 12-pixel glyphs a word)
;    0x4182           (-x) & 31 and 0x4183 (-y) & 31 of the glyph's bottom-left corner: the
;                     bitmap is a 32 x 32 pattern anchored to the screen, pixel (x, y) showing
;                     row (y + 0x4183) & 31, bit 31 - ((x + 0x4182) & 31) (FITTED: in the PROM's
;                     text 0x4183 names the row E1 starts at, ys or the row above for a
;                     comma or a parenthesis; 4Dwm's 32 x 32 stipples have any alignment)
;  XY_Point, reg 0x02: word = the glyph's bottom y (47:34, signed) | x1 (25:13) | x0 (12:0),
;                     x interleaved as above; the word draws the rows loaded since the last
;                     glyph, as the edge primitive below draws (the same edges and spans from
;                     ys and x0, every row they cover, the scissor) with the pattern as a mask.  (The PROM and X set
;                     the edges to each glyph's box; 4Dwm's frame rectangles are two-pass
;                     stipples with 32 rows loaded and edges a row or two high, and without the
;                     edges they cover its title text.)
;  Glyph colour: regs 0x17 / 0x1A / 0x1D, the 12-bit integer part of the field in 47:25 (10
;                     fraction bits: conversion 0x14), and the rest of a triangle's fragment
;                     stage, as an edge primitive's (glyph, frag_need).
;  XY_Image, reg 0x03: y | x1 | x0 as XY_Point starts an image span; each Load Data (reg 0x49)
;                     word is the next pixel, R/G/B = 12-bit fields 11:0 / 23:12 / 35:24 (A in
;                     47:36 unused), up to x1, which isn't drawn (INFERRED 2026-12-15: raster.c,
;                     .pixel).  The PROM's "RealityEngine" logo.  ge.u's image
;                     writes and copies store y + 4096 (dropped here: .image) and x + 5120, a
;                     whole wrap of each: a place left of the screen (raster_unx) or below it is
;                     negative.  Field 3 = 0xFFE: a reference to a pixel read back (fields 1/2 its
;                     y, x, 0 all ones; gfx/cp.asm's stream), the copy buffer's pixel (an Image
;                     record of references, a Copy in vk.asm's batches).  Its x is field 2's: the X
;                     server's popup copies come through a GE stage that clears field 0 (bounce's
;                     menu, 2026-11-03).
;  Colour index (GUESS, raster.c): while passthrough 0x4184 has bit 10, or 0x8000 has bit 14
;                     without bit 24 (the X server's drawing; GL's RGB window has both), what is
;                     drawn writes the low 12 bits of its red as a colour index (A = 1); its display ID's
;                     length says how many of them count (present.comp).
;  Edge primitive: XY_Point (0x02) or XY_Line (0x01) while passthrough 0x418E = 0 or 3 (glyphs
;                     set 2; unset counts as 2): start row ys and span x0..x1 from the
;                     word; edges E1 0x0C, E2 0x0F, E3 0x12 and E4 0x40 (an offset of E3) in bits
;                     33:0, signed; slopes in 0x0D / 0x10 / 0x13 (dE/dx in 24:0, dE/dy in 47:25,
;                     both signed, the same scale as the edges).  Pixel (x0 + fx dx, ys + fy dy),
;                     0 <= dx <= |x1 - x0|, fx = -1 when x1 < x0, fy = -1 when E3's slope is
;                     negative (lines scan in all directions), is drawn when
;                     exactly one of E1, E2 is >= 0 and exactly one of E3, E3 + E4 is (two bands
;                     between parallel edges; E = E0 + slopes * d), in the glyph colour.  One
;                     Edge record, the first run of rows from ys with pixels (edgerun.comp),
;                     clipped to the scissor (0x45 =
;                     ymin << 11 | ymax, 0x4D = xmax << 12 | xmin, x interleaved).  Fitted to the
;                     X server's rectangles, spans and lines (raster.c has the details).
;  Line stipple (XY_Line only; INFERRED from ge.u's IRIS GL setlinestyle / lsrepeat, raster.c
;                     has the details): on while LineStpCtl 0x4C has bit 1; LineStp1 0x42 15:0 =
;                     the pattern, LineStpCtl 10:3 = -repeat, StippleInit 0x51 = the segment's
;                     first pixel's state (index 11:8, count 7:0 = pixels used - repeat).  Pixel
;                     i = its steps along the segment's major axis (dx for an x-major one, dy for
;                     a y-major one: flag 64) takes bit (index + (count + repeat + i) / repeat)
;                     & 15, low bit first (GUESS); tested per pixel in raster.comp.
;  The glyph rows as a stipple (XY_Line in the glyph mode; INFERRED 2026-11-06 from one case,
;                     raster.c has the details): an edge primitive that also draws only where the
;                     glyph rows as last loaded have their bit, the glyphs' rule (neither a stipple
;                     nor a glyph uses the rows up: ge.u's patterned old-style polygons stipple
;                     several lines from one load).
;                     X's fill of a rectangle with a stipple: a menu's disabled entries.
;  A smooth line (XY_Line with 0x418E = 0 or 3 and COVGCtl 0x46 bits 3:2 = 1: linesmooth,
;                     OpenGL's LINE_SMOOTH; raster.c prim has the details): E1 / E2 bound a band 2 S
;                     pixels across, 2 units apart; each pixel's alpha (the A plane) is scaled by
;                     the coverage table's entry for |E1 + E2| / 2 (passthrough 0x4120-0x413D, the
;                     GEs' 64 entries), and by the distance to its nearer end (E3, E3 + E4) within
;                     a pixel of it, in the fragment stage, for the alpha test, the blending and
;                     the alpha planes (until 2026-12-06 under blending or the alpha test alone,
;                     before the models kept the alpha).  The record carries the table (ed_smooth).
;  An edge primitive's fragments (INFERRED 2026-12-04; raster.c prim has the details): the
;                     triangle's fragment stage (shading, the alpha, stencil and depth tests,
;                     texture, fog, blending, the colour mask), its planes stepping from the start
;                     pixel in the scan's directions: a fragment block after the record (edge).
;  XY_Poly, reg 0x00: a triangle, drawn from its edge functions (FITTED 2026-11-02;
;                     tools/re/repipe/raster.c poly / tri_setup, which this follows exactly).  In
;                     the scan's steps from the start pixel (x0, y0), nx = c (x - x0), ny = sg (y -
;                     y0), each edge is E = V + a nx + b ny: V = 0x0C / 0x0F / 0x12 (E1-E3 at the
;                     start pixel), a / b the slope's (0x0D / 0x10 / 0x13) bits 24:0 / 47:25.  c =
;                     +1 for an even x0, sg = the sign of E1's b; a pixel centre is inside when sg
;                     E1 > 0, sg E2 < 0, sg E3 < 0 (on an edge: the top-left rule, by the edge's
;                     inward gradient).  The triangle is one Tri record (gfx.inc), its pixels
;                     found and shaded / textured on the GPU (raster.comp).  (The vertex decode this replaced,
;                     raster.c poly_triangle, dropped the triangles it couldn't rebuild: flight's
;                     sky.)  With 0x418E = 3 the glyph rows are a 32 x 32 pattern, anchored as a
;                     glyph's, over it (raster.c poly: IRIS GL's setpattern, INFERRED); points
;                     and lines stay edge primitives under it, unpatterned (raster.c glyph_mode).
;                     In the glyph mode the rows pattern it too while some were loaded since the
;                     last glyph (ge.u's old-style polygons under setpattern: 0x418E = 2 before
;                     their triangles; INFERRED, raster.c poly): tri_pat.
;  Textures: a download (0x05, then Load Data, 0x48 taking back an early chunk) writes texture
;                     memory (g_texw) in 0x3010's bank at the 0x05 word's bits 31:12 in 2-word units;
;                     a texture binds and decodes on the GPU when a triangle needs it (tex_setup,
;                     tex_decode).  A download right after a read is a texture copy (shad's
;                     TX_FRAMEBUFFER_SRC; raster.c tex_copy): the CP and the GEs have only stand-ins
;                     for the read's pixels, so a depth copy's words are made on the GPU from the
;                     frame buffer and kept there (tc_word, tcopy.comp, tex_own); they never come back.
;  Everything else is ignored; with g_raster_verbose set it is logged once per register, so a
;  new raster operation shows itself the way the unknown-access log does.
; ════════════════════════════════════════════════════════════════════════════════════════════════
;

%include "gfx.inc"
%include "hostcpu.inc"
%include "pstat.inc"
%include "short.inc"                              ; (sys/: shorter instructions)
%include "logf.inc"                               ; (sys/: LOG)

default rel
bits 64

extern log_str, log_hex32, log_nl
extern pstat_swap                                 ; (gfx/pstat.asm)
PIPE_EXTERN g_pps
extern os_write_file                              ; (sys/osutil.asm: raster_tex_dump)
PIPE_EXTERN g_recfg                               ; (gfx/vof.asm: the configuration, gfx.inc recfg)
%ifdef RASTER_CHECK
extern chk_tex, chk_tcopy, chk_put, chk_find, chk_wgen   ; (gfx/test/texchk.c: the decodes, the copies into
%define vk_tex   tx_vk_tex                        ; texture memory and what each draw gets, looked at as
%define vk_tcopy tx_vk_tcopy                      ; they come; the two's own at this file's end)
%endif

; 0x8000 bits 29:24: the clip ID, a GL window's number from the kernel's validate (KNOWN, ge.u), and
; bit 0: its window is obscured, so a draw touches only pixels whose stored clip ID is this
; (INFERRED; raster.c clip_fail has the evidence).  Non-zero stands for a GL RGB window (GUESS).
P8000_CLIP  equ 0x3f000000
TC_RUNS     equ 4096                              ; a texture copy's runs held before tc_flush records them
TC_X0_UNSET equ 0x80000000
TCM_OLD     equ 0                                 ; tc_mode: not told (shad's depth copies: N x N, N the read's rows),
TCM_Z       equ 1                                 ; told: the depth, into I_16 (one component),
TCM_C       equ 2                                 ; told: a colour buffer, a kind and count ge.u packs (tc_counts),
TCM_NONE    equ 3                                 ; told, not modelled: the GEs' words stay
VC_SRAM     equ 0x8000                            ; SRAM words
VDRC_SRAM   equ 0x20000                           ; VDRC SRAM bytes (venice.h VDRC_SRAM_SIZE)
ENC_CLUT    equ 3 * 256                           ; encoder colormap bytes (DG_ENC_CLUT_SIZE)
VL_STEPS    equ 65536                             ; display-list words run per call, at most
VL_DEPTH    equ 8                                 ; nested calls
TEX_UPMAX   equ 2 + TEXM_WMAX + TEXM_WMAX / 32    ; texdec.comp's words: a level, at most all of
                                                  ; texture memory (a 3D texture's)
TEX_HBITS   equ 10                                ; tex_head's chains: 2^10
TEX_LV      equ 13                                ; the levels past 0 with an offset: 0x1011-0x101D
TCE_LOG     equ 8                                 ; tce's size: 2^8
%if TEX_TEXELS < 2 * TEXM_WMAX
%error "raster.asm: a texture of all texture memory doesn't fit at TEXR (tex_decode)"
%endif

; A decoded texture (tex_ctab: TEX_SLOTS of them, tex_cn made), in the chain of its level 0's place
; (tex_head, TEX_CHAIN).  Its levels' words in texture memory, .lo to .hi (a bicubic texture's two
; halves; 0 past the last), with .key and .fmt are what tex_find knows it by, and it stays good until
; one of those words is written (tex_mark)
struc tce
  .raw:       resd 16                             ; the last GL texture block that got it, its words
                                                  ; 0-12 and 23-25 ([0] -1: none; raster_gl_tex),
  .key:       resd 1                              ; tex_dims | last level << 16 | 3D << 20 | bicubic << 21
  .fmt:       resd 1                              ; tex_fmt
  .place:     resd 1                              ; its place at TEXR
  .room:      resd 1                              ; the texels there
  .ok:        resd 1                              ; 1: those words are still what was decoded
  .batch:     resd 1                              ; g_draw_batch when a draw last got it
  .next:      resd 1                              ; the next of its chain: its number + 1, 0 none
  .lf:        resd 1                              ; and .raw's filter word and size (words 18, 19)
  .dims:      resd 1
              resd 7
  .lo:        resd 16
  .hi:        resd 16
endstruc
%if tce_size != 1 << TCE_LOG
%error "raster.asm: tce_size"
%endif

; TEX_CHAIN r32: level 0's place as 0x3010 has it -> the number of its chain in tex_head
%macro TEX_CHAIN 1
  and %1, 0x1fffff                                ; (the offset and the bank)
  imul %1, %1, 0x9E3779B1
  shr %1, 32 - TEX_HBITS
%endmacro

; TC_SIDE r32, s32: a copy's W or H as RW_TC_KIND's 12 bits have it (0: 4096) -> as stored (a side of 1 as 2).
; Clobbers s32
%macro TC_SIDE 2
  mov %2, 4096
  test %1, %1
  cmovz %1, %2
  mov %2, 2
  cmp %1, %2
  cmovb %1, %2
%endmacro

; TEX_RAW: zmm16 = the GL texture block r12's words 0-12 and 23-25 (tce.raw).  Clobbers eax, k1.  Without AVX-512
; TEX_RAW3 goes through them instead: compared with the tce r8's (to %2 where they differ), or stored there.
; Clobbers rax
%macro TEX_RAW3 1-2
%assign %%i 0
%rep 9
  %if %%i < 6
    %define %%a rax
    %define %%o %%i * 8
    %define %%b %%o
  %elif %%i = 6
    %define %%a eax
    %define %%o 48
    %define %%b 48
  %elif %%i = 7
    %define %%a eax
    %define %%o 52
    %define %%b 23*4
  %else
    %define %%a rax
    %define %%o 56
    %define %%b 24*4
  %endif
  mov %%a, [r12 + %%b]
  %ifidn %1, cmp
  cmp %%a, [r8 + tce.raw + %%o]
  jne %2
  %else
  mov [r8 + tce.raw + %%o], %%a
  %endif
%assign %%i %%i + 1
%endrep
%endmacro
%macro TEX_RAW 0
  mov eax, 0x1fff
  kmovw k1, eax
  vmovdqu32 zmm16{k1}{z}, [r12]
  mov eax, 0xe000
  kmovw k1, eax
  vmovdqu32 zmm16{k1}, [r12 + (23 - 13)*4]
%endmacro

%if TEXM_WORDS != TEXM_WMAX
%error "raster.asm: the GPU's texture memory (layout.py TEXM_WORDS) isn't the CPU's (gfx.inc TEXM_WMAX)"
%endif

global g_draw_seq, g_snap_reads, g_snap_hits, g_swaps
global raster_word, raster_snap_pixel, raw_word, g_draw_n, g_raster_verbose, gfx_vc, gfx_mpg_vc, g_raster_readback
global raster_read_kind, raster_read_entry, g_rd_kind, raster_unx, raster_rdx, raster_screen
global g_draw_batch
global raster_tex_words, raster_gl_tex, raster_gl_tcopy, tex_texels
global g_draw_cur, raster_tex_dump
global g_dg_cur_x, g_dg_cur_y, gfx_cur_show, g_cur_seq, g_cur_cmd
PIPE_EXTERN vk_lut, g_vk_dirty, g_rb_gen          ; (gfx/vk.asm)
PIPE_EXTERN g_mss_w, g_mss_h                      ; (gfx/vof.asm: the multisample store's
                                                  ; size, 0 none)

section .rdata
%ifdef RASTER_CHECK
%endif
tc_counts:  db 0, 0x02, 0x06, 0x06, 0x08, 0x10, 0x04, 0x18, 0x08, 0x10   ; a kind's counts of components ge.u
                                                  ; packs (bit n: n; docs/re-raster.md "Texel kinds":
                                                  ; I_16 1, I_12A_4 and IA_8 1 or 2, RGB_5 3, RGBA_4 4,
                                                  ; IA_12 2, RGBA_8 3 or 4, RGB_12 3, RGBA_12 4); any
                                                  ; other reads the CP's stream out of step (tc_shape)

section .data                                     ; every pipe's (the rest is the pipe's: pipe.inc)
align 8
g_raster_readback: dq 0                           ; void (*)(x0, x1, y0, y1, kind, seq): a read, for the
                                                  ; CP (gfx.inc)
g_raster_verbose: dd 0

PIPE_STATE raster
g_draw_cur: array DRAW_MAX * draw_t_size          ; the draw list being filled: this one, until
                                                  ; vkthread.asm swaps it for one of its own
g_texw_ptr: array TEXM_WMAX * 4                   ; texture memory: bank 0, then bank 1, each
                                                  ; g_recfg's tbank words (raster.c; gfx.inc)
img_buf_ptr: array FB_XW * 8                      ; an XY_Image's Load Data words so far, by x
dg_sram_ptr: array VC_SRAM * 4                    ; the DG2's SRAM (gfx_vc)
tex_ctab_ptr: array TEX_SLOTS * tce_size          ; the decoded textures, tex_cn of them (tce)
tex_head_ptr: array (1 << TEX_HBITS) * 4          ; each chain's first, its number + 1 (0: none)
tex_own_ptr: array (TEXM_WMAX / 32 + 2) * 4       ; a bit a word of texture memory: the GPU's (a
                                                  ; copy's)
tc_buf_ptr: array (TC_HDR + 2 * TC_RUNS) * 4      ; tcopy.comp's header, then the runs, tc_nruns of
                                                  ; them: first word, count
tex_up_ptr: array TEX_UPMAX * 4                   ; tex_stage: what vk_tex gets for one level
rst_0:                                            ; (the state, from here to rst_1: g_raster_state)
g_draw_seq: dd 0                                  ; records made (a read's Snap not counted)
g_snap_reads: dd 0                                ; host reads (vk_finish logs them)
g_snap_hits: dd 0                                 ; ... served from an earlier read-back
g_swaps:     dd 0                                 ; IMP writes that flip a BUFFER bit: the guest's
                                                  ; swaps (gfx_tick presents on them; vk_finish's
                                                  ; pacing statistics)
fog_rec:    dd -1                                 ; this batch's fog record (its entry), -1 none (fog_ensure)
fog_bat:    dd 0                                  ; g_draw_batch when it was made
fog_cur:    dd 0                                  ; (poly_fill, edge: entries back to it, or -1)
texf_rec:   dd -1                                 ; this batch's DRAW_TEXF record (its entry), -1 none
texf_bat:   dd 0                                  ; (texf_ensure), g_draw_batch when it was made, the
texf_dpl:   dd 0                                  ; detail's place it carries, and the triangle's entries
texf_cur:   dd -1                                 ; back to it (-1: none; poly_fill, edge)
tlut_rec:   dd -1                                 ; this batch's DRAW_TLUT record (its entry), -1 none
tlut_bat:   dd 0                                  ; (tlut_ensure), g_draw_batch when it was made, and
tlut_cur:   dd -1                                 ; the triangle's entries back to it (-1: none)
msst_rec:   dd -1                                 ; this list's DRAW_MSST record (its entry), -1 none
msst_bat:   dd 0                                  ; (ms_ensure), g_draw_batch when it was made, what it
msst_key:   dd 0, 0, 0, 0, 0                      ; carries (MaskSel1-4, msn | ms8 << 8), and the
ms_cur:     dd -1                                 ; primitive's entries back to it (-1: none)
msn:        dd 0                                  ; the multisample layout (ms_layout): its samples
ms8:        dd 0                                  ; (4, 8 or 16; 0 none) and RGB 8/8/8 (read as one)
p2100:      resd 256                              ; passthroughs 0x2100-0x21FF: the texture lookup
                                                  ; table (raster.c tex_tlut; tlut_ensure)
g_draw_batch: dd 0                                ; draw lists sent (vk.asm vk_draw, vkthread.asm's post)
p418e:      dd 2                                  ; passthrough 0x418E (0 = edge primitives, 3 = a
                                                  ; triangle's pattern and edge primitives, else
                                                  ; glyphs: raster.c glyph_mode)
p4184:      dd 0                                  ; passthrough 0x4184 (bit 10: colour index; bits 7:2: the
                                                  ; texture environment, raster.c tex_env)
p4185:      dd 0, 0, 0                            ; passthrough 0x4185-0x4187: the environment colour
p7200:      dd 0                                  ; passthrough 0x7200 (0x600 / 0x700: no texture, raster.c tex_on)
p7200w:     dd 0                                  ; 0x7200 written (raster.c PTSET: 0 written is a selection's)
p4197:      dd 0x7000                             ; passthrough 0x4197: the alpha test, func 14:12 (AF_*: 7
                                                  ; always, the test off), ref 11:0 (atest_here)
p418f:      dd 0                                  ; passthrough 0x418F: bit 0, the texture has no alpha
                                                  ; (the texels' is 1: poly_fill's flag 0x800; raster.c
                                                  ; Tex); bit 1, alpha to one (ms_ensure)
p4160:      times 8 dd -1                         ; passthroughs 0x4160-0x4167: a multisample layout's
                                                  ; alpha-to-mask table, entry e in p4160 + (e >> 1)
                                                  ; bits 16 (e & 1) + 15 .. 16 (e & 1) (raster.c's ms
                                                  ; header), all ones until written
p4180:      dd -1, -1                             ; passthroughs 0x4180-0x4181: its four sample masks,
                                                  ; mask k in half k & 1 of p4180 + (k >> 1)
p8000:      dd 0                                  ; passthrough 0x8000 (bit 14: colour index)
cimode:     dd 0                                  ; 1: pixels written are colour indices
ci_a:       dd 1                                  ; 1, or 2 = a plane draw's state (pmode)
pl_a:       dd 1                                  ; a colour-index entry's a: 1, or a plane draw's
                                                  ; (gfx.inc [17]: 2 | the planes << 4 | 0x40 | the
                                                  ; mask << 8; pmode)
fill_a:     dd 0                                  ; (3: this fill writes the plane words alone)
p4196:      dd 0                                  ; passthrough 0x4196 (1: a read for the CP)
imp_wm:     dd 15                                 ; a fill entry's word mask, (16 << the pixel size) - 1,
imp_bsh:    dd 4                                  ; and its block's shift from bit 3, 4 + the size
                                                  ; (0x8001 bits 6:5: .pt_8001, imp_size)
pix_idx:    dd -1                                 ; the draw entry Load Data pixels are going into
alignb 8
rword:      times 0x45 dq 0                       ; the last word of each register; the scissor starts
                                                  ; as the whole screen (raster_screen)
            dq RM1_SC45                           ; 0x45: y 0..1023 (the one-RM screen: gfx.inc)
            times 0x4d - 0x46 dq 0
            dq RM1_SC4D                           ; 0x4D: x 0..1279
            times 128 - 0x4e dq 0
g_draw_n:   resd 1                                ; the draw list's entries so far
tex_wn:     resd 1                                ; the words of the download at 0x600000
tex_pos:    resd 1                                ; g_texw's index of a download's next word
tex_load:   resd 1                                ; the download's words so far (0x48 takes some back)
tex_gen:    resd 1                                ; counts the words of the bus's downloads (.ldata): the
tex_cgen:   resd 1                                ; decoded textures (tex_decode) go when it isn't tex_cgen
tex_cn:     resd 1                                ; how many there are,
tex_calloc: resd 1                                ; the texels used at TEXR (tex_ctab_ptr: each one)
tex_dims:   resd 1                                ; the texture's size: log2 W | log2 H << 4 | 0x100 (a Tri's [12])
tex_last:   resd 1                                ; its last mipmap level (0: no chain)
tex_lf:     resd 1                                ; Tri [16]: the filter | the last level << 8
tex_fmt:    resd 1                                ; its format (0x7200's: raster.c tex_fmt)
tex_base:   resd 1                                ; its place at TEXR
tx_label:   resd 1                                ; the triangle being filled is a label (raster.c texel_put)
tx_env:     resd 1                                ; its environment (raster.c tex_env; gfx.inc Tri [10])
tex_mode:   resd 1                                ; 1: Load Data feeds a texture download
xx_mode:    resd 1                                ; 1: Load Data feeds an XY_X span (xyx_group)
xx_y:       resd 1                                ; the XY_X's row
xx_x:       resd 1                                ; its next group's first pixel
xx_x1:      resd 1                                ; its x1: groups stop there
xx_x0:      resd 1                                ; its first pixel: the fragment planes' origin
tex_cur:    resd 1                                ; passthrough 0x3010 when that download began
tex_dl:     resd 1                                ; the last 0x3010 a download began under (.texstart)
tc_base:    resd 1                                ; g_texw's index of that download's start (tc_word)
tc_on:      resd 1                                ; 1: a read just ran, so a download is a texture copy (tc_word)
tc_zread:   resd 1                                ; not 0: that read was of the depth, by its bank
tc_sx0:     resd 1                                ; its rectangle, ordered (raster.c R.sx0 ...)
tc_sx1:     resd 1
tc_sy0:     resd 1
tc_sy1:     resd 1
tc_x0:      resd 1                                ; the copy's first column (TC_X0_UNSET: not yet)
tc_nruns:   resd 1                                ; the runs in tc_buf waiting for tc_flush
tc_bbase:   resd 1                                ; a skipped copy's chunks' 0x3010 (tc_pseudo, tc_bulk)
tc_pkind:   resd 1                                ; the next copy's RW_TC_KIND (0: none), RW_TC_ORG and
tc_porg:    resd 1                                ; RW_TC_END, as GE 0 told them (tc_pseudo): the read
tc_pfin:    resd 1                                ; takes them
tc_kind:    resd 1                                ; this copy's (0: not told): kind | components << 4 |
tc_org:     resd 1                                ; W << 8 | H << 20, s0 | t0 << 16 and s1 | t1 << 16
tc_fin:     resd 1
tc_mode:    resd 1                                ; TCM_*: how its words are made (tc_shape)
tc_rbuf:    resd 1                                ; what its read took (rd_place)
tc_nsl:     resd 1                                ; told: the kind's slices a texel, a strip's columns,
tc_cols:    resd 1                                ; a row pair's words in a strip and a strip's words
tc_rpw:     resd 1                                ; (docs/re-raster.md "Texel kinds": tc_shape)
tc_per:     resd 1
p3010:      resd 1
p1004:      resd 1                                ; how far a triangle's S, T and R are scaled down (tex_setup)
p1005:      resd 1                                ; the bound texture's log2 W: bits 3:0, log2 H: 7:4, its last level: 15:12 (0: none)
p300b:      resd 1                                ; its filter (raster.c tex_filter)
p1011:      resd TEX_LV                           ; its levels 1-13's offsets (raster.c tex_at: 0x1011-0x101D)
p1008:      resd 3                                ; 0x1008 / 0x1009 / 0x100A: s / t / r clamp when set (raster.c tex_setup)
p101e:      resd 1                                ; the detail texture's offset (raster.c tex_detail)
p2001:      resd 1                                ; bit 0: a shadow texture's LEQUAL (raster.c shadow_pass)
ptab:       resd 64                               ; 0x2080-0x20BF: sharpen's table, then detail's (raster.c tex_xmag)
tex_dplace: resd 1                                ; the detail texture's place at TEXR (tex_xfind)
tex_clamp:  resd 1                                ; those as a Tri's [12] bits 9 / 10 / 11 (tex_find; r a 3D texture's)
tex_t3:     resd 1                                ; the texture is 3D (0x7200 0x2xx: raster.c tex_3d, tex_level3)
tex_bc:     resd 1                                ; the texture is bicubic (0x7200 0x1xx: raster.c tex_bc, tex_bicubic)
tx_on:      resd 1                                ; the triangle being filled is textured
tx_tl:      resd 1                                ; its lookup table's mode (0x7200 bits 5:4, 0 none:
                                                  ; raster.c tex_tlmode)
tx_sel:     resd 1                                ; its TV_COMPONENT_SELECT code (raster.c tex_selc: 0 none)
tx_persp:   resd 1                                ; its W has steps: tx_pl for each pixel
tx_r0:      resd 1                                ; a shadow texture's r = 2 R / W, 24.8, at the start
tx_drx:     resd 1                                ; pixel, and its steps (raster.c tex_setup)
tx_dry:     resd 1
alignb 8
tx_pl:      resq 12                               ; S, T, W, R: each start, x step, row step
tx_sh:      resd 4                                ; the power of two each is scaled by (0x1004)
tx_scaled:  resd 1                                ; not 0: S, T or R is, or lies far off a clamped texture
tx_cl:      resd 1                                ; not 0: the texture clamps (tex_setup, .axis)
tx_u0:      resd 1                                ; its 16.16 texture coordinates at the start
tx_dux:     resd 1                                ; pixel and their steps (raster.c tex_setup)
tx_duy:     resd 1
tx_v0:      resd 1
tx_dvx:     resd 1
tx_dvy:     resd 1
pl_sg:      resd 1                                ; the triangle's arrangement sign and x direction
pl_cdir:    resd 1
alignb 8
sh_s:       resq 4                                ; its colour planes (shade_setup): start x 4,
sh_dx:      resq 4                                ; x and row steps in the scan's directions,
sh_dy:      resq 4                                ; 1/4096 units, per channel (R, G, B; A when
                                                  ; blending)
sh_on:      resd 1                                ; some colour step is non-zero: shaded
bmode:      resd 1                                ; its blending (tab_blend, gfx.inc [22]), 0 none
bk_rg:      resd 1                                ; the blend constant (gfx.inc [23..24])
bk_ba:      resd 1
cm_on:      resd 1                                ; its colour mask (tab_blend, gfx.inc [25..26])
cm_rg:      resd 1                                ; R | G << 16
cm_b:       resd 1                                ; B | A << 16
wbuf:       resd 1                                ; the colour buffers a draw writes, its records' buf
                                                  ; (gfx.inc [19]: tab_blend, raw_depth)
snap_x0:    resd 1                                ; the last read's rectangle (DRAW_SNAP),
snap_x1:    resd 1                                ; inclusive, clipped to the screen
snap_y0:    resd 1
snap_y1:    resd 1
snap_ok:    resd 1                                ; it is on the screen (not empty)
snap_new:   resd 1                                ; read since raster_snap_pixel fetched it
snap_src:   resd 1                                ; its first pixel word (0x8005 bits 17:12 when
                                                  ; bits 11:0 are clear), or -1: a colour read
alignb 8
snap_ptr:   resq 1                                ; its pixels on the host (vk_read_fb), or 0
rc_x0:      resd 1                                ; what snap_ptr holds (raster_snap_pixel: the
rc_y0:      resd 1                                ; read-back a read's pixels come from, more
rc_x1:      resd 1                                ; rows than its own), inclusive
rc_y1:      resd 1
rc_buf:     resd 1                                ; its colour buffer
rc_seq:     resd 1                                ; g_draw_seq its pixels are from: its read's Snap's
rc_gen:     resd 1                                ; g_rb_gen after it (a dump invalidates it)
rc_ok:      resd 1                                ; 1: rc_ptr has it
rc_pl:      resd 1                                ; 1: the plane words' rectangle after it
alignb 8
rc_ptr:     resq 1                                ; its pixels on the host (rb)
snap_buf:   resd 1                                ; the last read's colour buffer (its Snap's)
snap_seq:   resd 1                                ; g_draw_seq at its Snap
alignb 8
zs:         resq 1                                ; its depth plane (shade_setup): start, x and row
zdx:        resq 1                                ; steps in the scan's directions, 12 fraction bits
zdy:        resq 1
zmode:      resd 1                                ; its depth and stencil mode (gfx.inc Tri [11]),
                                                  ; 0: no test
p8004:      resd 1                                ; passthrough 0x8004: bits 5:3 the depth compare,
                                                  ; bit 2 the depth write
rd_raw:     resd 1                                ; 0x8005 written since 0x8004 / 0x4183: ReadDisplay's read (snap_note)
p8005:      resd 1                                ; passthrough 0x8005: bits 5:0 the depth's first
                                                  ; pixel word (GL's layout, raster.c header); in a
                                                  ; pixel buffer a window's (pb_layout),
p8005w:     resd 1                                ; and as written
pb_n:       resd 1                                ; the number of the pixel buffer drawn into, or 0
gl_win:     resd 1                                ; not 0: that, or a window with a clip ID (.cimode)
p8003:      resd 1                                ; passthrough 0x8003: the stencil test (raster.c)
zsref:      resd 1                                ; its stencil ref << 16 | mask << 24
psrc:       resd 8                                ; 0x8008 .. 0x800F: the fills' source registers
msf_wv:     resd 64                               ; ms_fill: each pixel word's value and mask, the
msf_wm:     resd 64                               ; largest block, the colour buffers written, and the
msf_mx:     resd 1                                ; DRAW_MSFILL record's two entries, made once for
msf_bufs:   resd 1                                ; both pieces of a wrapped fill
msf_t:      resd 2 * DRAW_WORDS
msf_gs:     resd 1                                ; (the depth's groups' stride, 3 to 5 words)
msf_ws:     resb 64                               ; (each word's source, -1 if not written whole)
snap_cb:    resd 1                                ; the read's Snap keeps plane words or a plane
                                                  ; value (snap_note): raster_snap_pixel reads it
fz10:       resd 1                                ; a fill's depth words' source registers' values,
fz11:       resd 1                                ; each kept from the last fill that wrote it
col:        resd 3                                ; glyph colour r, g, b (12-bit)
px0:        resd 1                                ; passthrough registers kept: 0x4190 .. 0x4193
py0:        resd 1
px1:        resd 1
py1:        resd 1
p8040:      resd 64                               ; 0x8040 .. 0x807F: the clear's table
p8040_raw:  resd 64                               ; the table as written, while a fill under medium
                                                  ; or large pixels has the words it can't hold
                                                  ; dropped (imp_size)
imp_d:      resd 1                                ; 0x8001 bits 6:5, the pixel size: 0 small, 1
                                                  ; medium, 2 large (imp_size)
palign:     resd 1                                ; 0x4182
palign_y:   resd 1                                ; 0x4183
fill_op:    resd 1                                ; the value written to 0x4194
tab_end:    resd 1                                ; a 4 clear's span: its last pixel - x0
dbuf:       resd 1                                ; the colour buffer draws write whose program names
                                                  ; none (pmode)
clipchk:    resd 1                                ; every entry's [18] test (pmode, gfx.inc), or 0
rbuf:       resd 1                                ; the colour buffer reads take (pmode),
rprog:      resd 1                                ; and the first word of their program
p807f_set:  resd 1                                ; 0x807F has been written (pmode)
tab_wrap:   resd 1                                ; a wrapped 4 clear's second piece: its last pixel
tab_from0:  resd 1                                ; 1: the piece being made starts at x = 0
rowmask:    resd 1                                ; the glyph rows ever loaded
rowfresh:   resd 1                                ; those loaded since the last glyph (tri_pat)
rows32:     resd 32                               ; the glyph rows, word i = row i
tri_pat:    resd 1                                ; poly_fill: the triangle is patterned
pfog:       resd 128                              ; passthrough 0x4000-0x407F: the fog table (raster.c
pfogc:      resd 3                                ; fog_px), then 0x4188-0x418A: the fog colour (after it)
pcov:       resd 64                               ; passthrough 0x4100-0x413F: linesmooth's coverage
                                                  ; table (the GEs fill 0x4120-0x413D: ed_smooth)
seen:       resd 4                                ; logged-once bits: register
img_x:      resd 1                                ; XY_Image: the next pixel's x, the last x, y
img_x1:     resd 1
img_y:      resd 1
img_rows:   resd 1                                ; the rows each pixel fills (reg 0x0F, .image)
img_cx0:    resd 1                                ; the scissor's columns at its XY_Image, inclusive
img_cx1:    resd 1
img_left:   resd 1                                ; 1 + x0 of a span going leftwards, else 0 (img_flush)
IMG_FS      equ 9                                 ; (img_state's words)
img_gen:    resd 1                                ; the fragment states made (img_state): an Image
                                                  ; record's [6], so a record holds one
img_fs:     resd IMG_FS                           ; ... the last: [11], [12], [18]'s logic op, [19],
img_fsn:    resd IMG_FS                           ; [22..26]; and the new one
ip_k:       resd 1                                ; inplace: the next word of 0x8040's table (ip_part)
ip_s:       resd 1                                ; and the part's source buffer, the one it writes
ip_w:       resd 1                                ; (a record's buf), its blending (bmode's form),
ip_bm:      resd 1                                ; logic op (lop_bits' form) and merge under the
ip_lop:     resd 1                                ; colour mask
ip_mg:      resd 1
; an edge primitive or a glyph (edge, glyph)
alignb 8
ed_e:       resq 4                                ; E1, E2, E3, E3 + E4 at (x0, ys)
ed_dx:      resq 4                                ; dE/dx of each (E3 + E4 has E3's)
ed_dy:      resq 4
ed_wid:     resq 3                                ; |dE/dx| + |dE/dy| of E1, E2, E3 (ed_widen)
ed_xs:      resd 1
ed_xe:      resd 1
ed_ys:      resd 1
ed_n:       resd 1                                ; |x1 - x0|
ed_fx:      resd 1                                ; the scan directions, +1 / -1
ed_fy:      resd 1
ed_cx0:     resd 1                                ; the scissor, inclusive
ed_cx1:     resd 1
ed_cy0:     resd 1
ed_cy1:     resd 1
ed_stip:    resd 1                                ; the record's flags: 1 line stipple (XY_Line,
                                                  ; LineStpCtl bit 1), 4 the glyph rows as a stipple,
                                                  ; 8 a smooth line, 16 a smooth point, 64 the
                                                  ; stipple's count along y (a y-major line), 128 a
                                                  ; multisample line or point (ed_widen)
ed_cov:     resd 1                                ; COVGCtl's field for it: a point's bits 1:0, a line's
                                                  ; 3:2
ed_spat:    resd 1                                ; LineStp1: the 16-bit pattern
ed_srep:    resd 1                                ; the repeat (>= 1)
ed_sidx:    resd 1                                ; StippleInit's index
ed_scnt:    resd 1                                ; StippleInit's count + the repeat (pixels used)
ed_frag:    resd 1                                ; the record's fragment block (flag 32): 1, 0 none,
                                                  ; -1 nothing drawn (frag_need)
ed_blk:     resd 1                                ; ... its first entry (after the record's own)
; a triangle (poly)
alignb 8
te_v:       resq 3                                ; E1-E3 at the start pixel (tri_setup)
te_a:       resq 3                                ; ... their x steps
te_b:       resq 3                                ; ... their row steps
te_rows:    resq 2                                ; tri_rows: the corners' lowest and highest row steps
pl_x0:      resd 1
pl_y0:      resd 1
pl_cx0:     resd 1                                ; the scissor, inclusive
pl_cx1:     resd 1
pl_cy0:     resd 1
pl_cy1:     resd 1
; an accumulation buffer's clear or operation (acc_op, raw_acc, acc24_op)
alignb 4
acc_e:      resw 128                              ; the program, inverted (acc_op)
acc_lv:     resd 3                                ; the clear's value, R G B (raw_acc)
a24_sl:     resb 8                                ; the slots seen, -1 unseen (acc24_op)
; the DG2 (gfx_vc)
alignb 8
cmap_addr:  resd 1
vdrc_cntrl: resd 1                                ; 0xB300: the VDRC's control (IE writes)
ie_addr:    resd 1                                ; an IE write's first byte: the address
ie_d0:      resd 1                                ;   and D0
vcpair_lo:  resd 1                                ; gfx_mpg_vc: the low word of the store so far
hl_addr:    resd 1                                ; HLIST: the current address
vl_addr:    resd 1                                ; a VLIST call: the current address
vl_busy:    resd 1                                ; (a list running: no nested VLIST calls)
vl_stack:   resd VL_DEPTH
cur_ptr:    resd 1                                ; the cursor chips' address pointer
g_cur_seq:  resd 1                                ; counts changes to the glyph, colours and command
g_cur_cmd:  resd 1                                ;   and the command (gfx/screen.asm's
                                                  ;   host cursor, sys/mouse.asm's pipe)
cur_regs:   resb 16                               ; their registers (both alike)
dac_addr:   resd 1                                ; the RGB DAC's address
g_dg_cur_x: resd 1
g_dg_cur_y: resd 1
alignb 8
pb_at:      resq 1                                ; the pixel buffers drawn into so far: bit n number n
rst_1:                                            ; (what follows isn't a capture's)
te_det:     resq 4                                ; tri_rows: the corners' determinants
to_n:       resd 1                                ; what the list's last DRAW_TO names (draw_to)
g_rd_kind:  resd 1                                ; the last read's kind (RK_*: raster_read_kind)
zr_ok:      resd 1                                ; raster_read_entry's fetch: made,
zr_gen:     resd 1                                ; g_rb_gen after it,
zr_key:     resd 5                                ; its read's x0, x1, y0, y1 and seq,
zr_x0:      resd 1                                ; the rectangle it holds (clipped, inclusive)
zr_x1:      resd 1
zr_y0:      resd 1
zr_y1:      resd 1
alignb 8
zr_ptr:     resq 1                                ; and its pixels on the host (rb), or 0
; The bound texture as tex_find has it, for tex_ctab
alignb 64
tex_klo:    resd 16                               ; its levels' words in texture memory: tce.lo, .hi
tex_khi:    resd 16
tex_cent:   resq 1                                ; its tce
tex_over:   resd 1                                ; g_draw_batch when the places at TEXR last started over
tex_nlo:    resd 1                                ; no texture in tex_ctab that is good (tce.ok) has a word
tex_nhi:    resd 1                                ; of texture memory from tex_nlo to tex_nhi (tex_mark)
tex_turn:   resd 1                                ; counts that, and the lists sent for a place (tex_decode)
; The plane table decoded (tab_dec, td_fill, td_list), which a restore makes again (raster_state_fix
; clears td_ok).  All 0 before each decode.
alignb 64
td_0:       resb 0
fwords:     resq 1                                ; the fill's pixel words (bit w word w, 0-63)
fm_v:       resq 2                                ; its masked colour words' values and masks by
fm_m:       resq 2                                ; buffer, 48 bits: A, B, G, R from bit 47 down
fpmv:       resd 4                                ; its plane words' M | V << 16 (gfx.inc Fill
                                                  ; [20..23])
a24_u:      resd 3                                ; ... and its value, R G B
td_wr:      resd 1                                ; an entry writes (op 2-7)
tab_c:      resd 1                                ; an entry is of kind 0xC
td_mx:      resd 1                                ; the largest block
td_n:       resd 1                                ; the entries, to the last
td_n3:      resd 1                                ; an entry isn't op 3 (no accumulation clear)
td_p5:      resd 1                                ; the plane words with an op-5 entry
td_z:       resd 1                                ; the depth's words written: bit 0 d, bit 2 d + 1
td_a24:     resd 1                                ; it is an accumulation buffer's clear (acc24_clear)
fsten:      resd 1                                ; the stencil: 0 none, 1 with other words, 2 alone
fsrc:       resd 1                                ; ... its first entry's source register
fpw:        resd 1                                ; the plane words 0-3 written (bit w word w)
fponly:     resd 1                                ; ... and they're all it writes
fcmask:     resd 1                                ; the colour words under a mask
td_fz10:    resd 1                                ; the depth words' source registers' values
td_fz11:    resd 1
tp_sa:      resd 1                                ; each plane word's op-2 sources a and b, a byte
tp_sb:      resd 1                                ; a word, 0xFF none
td_src:     resb 64                               ; each word's op-3 source, 0xFF none
td_w:       resw 6                                ; (td_fill: an accumulation clear's words)
td_e:       resw 128                              ; the entries, inverted (ms_fill)
lt_bm:      resd 1                                ; the 0x8044 list's blending (bmode),
lt_bkrg:    resd 1                                ; its constant (bk_rg, bk_ba),
lt_bkba:    resd 1
lt_cm:      resd 1                                ; colour mask (cm_on, cm_rg, cm_b),
lt_cmrg:    resd 1
lt_cmb:     resd 1
lt_wbuf:    resd 1                                ; the colour buffers it writes,
lt_lop:     resd 1                                ; logic op (lop_bits)
lt_texd:    resd 1                                ; and kind-0xD entry (frag_tex)
alignb 8
td_1:       resb 0
td_ok:      resd 1                                ; td_0 .. td_1 hold the table's decode
msst_now:   resd 5                                ; (ms_ensure: its key now)
%ifdef RASTER_CHECK
td_stale:   resd 1                                ; (td_check: the stale decodes found)
alignb 8
td_chk:     resb td_1 - td_0
%endif
; What gfx_vc_read gives: outside the capture's range (a capture doesn't carry it; nothing the
; display shows depends on it)
rb_xreg_ptr:  array 10 * 256 * 4                  ; XMAP i's register r at [i*256 + r]
rb_cptr:      resd 10                             ; XMAP i's colormap address
rb_curreg:    resw 16                             ; the cursor chips' registers, high chip high
rb_curram_ptr: array 512 * 2                      ;   and their RAM
rb_adac_addr: resd 1                              ; the alpha DAC's address (the RGB DAC's: dac_addr)
rb_vdrc_addr: resd 1                              ; the VDRC SRAM's address counter
rb_enc_cptr:  resd 1                              ; the encoder's colormap byte (< ENC_CLUT)
rb_enc_rptr:  resd 1                              ;   and control register addresses
rb_enc_reg:   resb 256                            ; its control registers
rb_enc_clut:  resb ENC_CLUT                       ;   and colormap
rb_dac_ptr:   array 4 * 0x400 * 4                 ; RGB register space, RGB primary RAM, alpha
                                                  ;   register space, alpha primary RAM
rb_clut_ptr:  array 10 * CMAP_SIZE * 4            ; XMAP i's colormap at [i*CMAP_SIZE + address]
rb_vdrc_ptr:  array VDRC_SRAM                     ; the VDRC SRAM
PIPE_STATE_END

section .text

; new_entry() -> rax = the next draw_t, zeroed but for its wid, the clip test (flushes through vk_draw
; when full).  Clobbers rcx, rdx, xmm0; a flush, every volatile register.
new_entry:
  mov eax, [g_draw_n]
  cmp eax, DRAW_MAX
  jb .room
  sub rsp, 40
  call vk_draw                                    ; resets g_draw_n
  add rsp, 40
  xor eax, eax
.room:
  lea ecx, [rax + 1]
  mov [g_draw_n], ecx
  inc dword [g_draw_seq]                          ; (raster_snap_pixel's read-backs)
  inc qword [g_pps + PS_RECS]                     ; (pstat)
  imul eax, eax, draw_t_size
  mov rdx, [g_draw_cur]                           ; (the list being filled: gfx/vkthread.asm)
  add rax, rdx
  vpxor xmm0, xmm0, xmm0
  vmovdqu [rax], xmm0
  vmovdqu [rax + 16], xmm0
  vmovdqu [rax + 32], xmm0
  vmovdqu [rax + 48], xmm0
  vmovdqu [rax + 64], xmm0
  vmovdqu [rax + 80], xmm0
  vmovdqu [rax + 96], xmm0
  mov ecx, [clipchk]
  mov [rax + draw_t.wid], ecx
  ret

; ENTRIES_TAKE: ecx = k -> rax = the first of the next k draw_ts, consecutive, as they are (vk_draw
; first when they don't all fit: a record's entries never straddle a flush), g_draw_n, g_draw_seq
; and pstat's count moved on: new_entries' and raster_put's.  Keeps rcx; clobbers rdx, r8; a flush,
; every other volatile register.
%macro ENTRIES_TAKE 0
  mov eax, [g_draw_n]
  add eax, ecx
  cmp eax, DRAW_MAX
  jbe %%room
  push rcx
  call vk_draw                                    ; resets g_draw_n (vk_draw aligns its stack)
  pop rcx
%%room:
  mov eax, [g_draw_n]
  lea edx, [rax + rcx]
  mov [g_draw_n], edx
  inc dword [g_draw_seq]
  mov r8d, ecx                                    ; (pstat: k of them)
  add [g_pps + PS_RECS], r8
  imul eax, eax, draw_t_size
  mov rdx, [g_draw_cur]                           ; (the list being filled: gfx/vkthread.asm)
  add rax, rdx
%endmacro

; void raster_put(draw_t *records rcx, u32 k edx): k draw records made elsewhere at the end of the
; draw list, every word as it is: venice HLE's (gfx/hle.asm hle_put; a GL record's k up to
; gfx/hlegl.asm's REC_ENT) and gfxview's 0x0C records.  The HLE makes the records the GEs' words
; would have made here, buf and wid too, so the entries are taken as new_entries takes them but
; not zeroed first; the words go 32 bytes at a time (a record's bytes are a multiple of 16), the
; last 16 alone when there are.  Win64: clobbers the volatile registers.
%if draw_t_size % 16
%error "raster_put copies a record 16 bytes at a time"
%endif
global raster_put
raster_put:
  push rsi
  push rdi
  sub rsp, 40
  mov rsi, rcx
  mov edi, edx
  cmp dword [g_draw_n], DRAW_SEND                 ; (the Vulkan thread starts on what there is, if it
  jb .take                                        ; waits: docs/re-threads.md)
  call vk_send
.take:
  mov ecx, edi
  ENTRIES_TAKE
  imul ecx, edi, draw_t_size
  xor edx, edx
.copy:
  vmovdqu ymm0, [rsi + rdx]
  vmovdqu [rax + rdx], ymm0
  add edx, 32
  lea r8d, [rdx + 32]
  cmp r8d, ecx
  jbe .copy
  cmp edx, ecx
  jae .copied
  vmovdqu xmm0, [rsi + rdx]
  vmovdqu [rax + rdx], xmm0
.copied:
  vzeroupper
  add rsp, 40
  pop rdi
  pop rsi
  ret

; new_entries(ecx = k, 1..8) -> rax = the first of the next k draw_ts, consecutive and zeroed but
; for the first's wid, as new_entry's (flushes through vk_draw first when they don't all fit: a
; record's entries never straddle a flush).  Clobbers rcx, rdx, r8, xmm0; a flush, every volatile
; register.
new_entries:
  ENTRIES_TAKE
  imul ecx, ecx, draw_t_size / 16
  vpxor xmm0, xmm0, xmm0
  mov r8, rax
.zero:
  vmovdqu [r8], xmm0
  add r8, 16
  dec ecx
  jnz .zero
  mov ecx, [clipchk]
  mov [rax + draw_t.wid], ecx
  ret

; ── Pixel buffers (docs/re-raster.md "Pixel buffers") ───────────────────────────────────────────
; A pixel buffer (GLX_SGIX_pbuffer) is pixels no window shows: of the words that every pixel of the
; screen has, some that no visual takes, at the screen's top left corner.  X gives it a number, 6 or
; more, for the first of them, counted from word 4, where a window's colours are, and ge.u adds the
; number to every place in its layout, 0x8005.  Here each has a picture of its own (vk.asm lay_to)
; and a window's layout, so nothing else in this file knows of them.

; pb_layout(eax = 0x8005, just written): what is drawn into from here on, pb_n, and p8005 as it
; would be in a window.  The first word drawn, bits 17:12, is a window's 4 with the number added, so
; 10 or more, and lies before the depth's, bits 5:0.  A window has 10 or more there too, for its
; depth or its accumulation buffer drawn raw: bits 11:0 are as they were then, and so is what is
; drawn into.  Clobbers the volatile registers.
pb_layout:
  mov r8d, eax
  xchg r8d, [p8005w]
  xor r8d, eax                                    ; (what differs from the last)
  mov edx, [pb_n]
  FIELD ecx, eax, 12, 63
  cmp ecx, 10
  jb .window
  test r8d, 0xfff
  jz .number
  mov r8d, eax
  and r8d, 63
  sub r8d, ecx                                    ; its colours' words
  jbe .window
  lea edx, [rcx - 4]
  or r9, -1                                       ; they are its own now: no other is found there
  bzhi r9, r9, r8                                 ; any more (rd_place)
  shlx r9, r9, rdx
  andn r9, r9, [pb_at]
  bts r9, rdx
  mov [pb_at], r9
  jmp .number
.window:
  xor edx, edx
.number:
  mov [pb_n], edx
  test edx, edx
  jz draw_own
  mov ecx, 5                                      ; the five places, the number taken from those
.place:                                           ; that have it
  mov r8d, eax
  and r8d, 63
  sub r8d, edx
  cmp r8d, 4
  jl .not_its
  sub eax, edx
.not_its:
  ror eax, 6
  dec ecx
  jnz .place
  ror eax, 32 - 5 * 6
  mov [p8005], eax
draw_own:                                         ; (pb_n's)
  mov ecx, [pb_n]

; draw_to(ecx = a pixel buffer's number, 0 the frame buffer): what the records after this draw into
; and read from, a DRAW_TO record when that isn't so already.  It counts as drawing (g_draw_seq): an
; earlier read's pixels are its Snap's then, not what is in the picture drawn into now.  Clobbers
; the volatile registers.
draw_to:
  cmp ecx, [to_n]
  je .out
  mov [to_n], ecx
  call new_entry
  mov dword [rax + draw_t.type], DRAW_TO
  mov ecx, [to_n]
  mov [rax + draw_t.x0], ecx
.out:
  ret

; rd_place(ecx = a bank) -> eax = what a read takes: a pixel buffer's number << 8 | the colour
; buffer in it.  Its program's bits 3:0 (rprog's; an in-place pair's, ip_part), inverted, name its
; bank (CONFIRMED from 6.5.22's ge.u, 0xFFE7EB48): 0 and 1 the colour buffers of what is drawn into
; (rbuf); 2 to 7 the words that many times 3 (RGB 8/8/8: 2) behind the first one drawn, a colour
; buffer, or the depth, which isn't looked for here (raster_read_kind); 8 the word that 0x8005's
; bits 11:6 name.  ge.u takes one of 0 to 7 if it can, and else 8.  Clobbers rcx, r8-r10.
rd_place:
  mov eax, [pb_n]
  shl eax, 8
  or eax, [rbuf]
  cmp ecx, 1
  jbe .out
  mov r8d, [p8005w]
  FIELD r9d, r8d, 6, 63
  cmp ecx, 8
  je .word
  ja .out
  mov r10d, 3
  sub r10d, [ms8]
  imul r10d, ecx
  FIELD r9d, r8d, 12, 63
  add r9d, r10d
  and r8d, 63
  cmp r9d, r8d
  je .out                                         ; (the depth)
.word:
  sub r9d, 3                                      ; the last one that begins at the word or before
  bzhi r8, [pb_at], r9                            ; it
  bsr r8, r8
  jnz .found
  cmp ecx, 8
  jne .out
  xor r8d, r8d                                    ; (none: a window's)
.found:
  xor eax, eax
  dec r9d
  cmp r9d, r8d                                    ; (past its first: its second colour buffer)
  setne al
  shl r8d, 8
  or eax, r8d
.out:
  ret

; pmode(): the plane mode, after 0x8000, 0x8005, 0x800E, 0x800F or the plane table's first word
; changes.  A draw writes planes instead of colour when 0x8000's pixel format has no 12-bit colour
; (bits 23:21 = 0, or 1 with a stencil), the table's first entry is kind 3 (op 4) and 0x8005's word
; field (bits 17:12), the first pixel word a draw takes, is a plane word, 0-3 (X's draws in its RGB
; 8/8/8 visual have the rest too, with word 4, buffer 0's colour: INFERRED 2026-12-24 from VisFly's
; windows).  They are the planes the colour mask names (raster.c plane_kind; INFERRED 2026-12-06 by
; injection, docs/re-raster.md "Overlay, underlay and popup planes"): 0x800F bits 27:20 the
; overlay's bank 0 (X's overlay visuals, IRIS GL's OVERDRAW: perfly's title, 0x8000 = 0x01204000),
; 0x800E bits 7:0 its bank 1, bits 19:12 the underlay when 0x8040 bit 0 is clear (X's underlay
; visuals, UNDERDRAW), else bits 19:18 the popup planes (X's popup visual, PUPDRAW, 4Dwm's menus),
; each under that mask (until 2026-12-06 all of them the popup planes, GUESS).  ci_a = 2 then, and
; pl_a the entries' a (gfx.inc [17]); else 1.  It also sets clipchk from 0x8000's clip ID and bit 0
; (raster.c clip_fail), rprog, the first word of a read's program, 0x8040's, in a multisample layout
; 0x807C's (CONFIRMED by injection: docs/re-raster.md "Multisampling"), and the colour buffers of a
; GL RGB window (gl_win) or of X's drawing (bit 14, a table loaded; else 0): rbuf, the one reads
; take, 1 (pixel words 7-9) when rprog's bit 0 is clear (inverted: set); dbuf, the one a draw writes
; whose own program names none (tab_blend), the same from 0x807F (0x8040 until 0x807F is written).
; IRIS GL's loadbanks sets 0x8040 from the read source and 0x807F from the draw bank (raster.c
; banks: GUESS fitted to buttonfly, which reads where it draws, and INFERRED from snoop, which
; doesn't).
pmode:
  mov edx, [p8040]
  mov eax, [p8000]
  xor ecx, ecx
  test eax, 1
  jz .noclip
  and eax, P8000_CLIP
  lea ecx, [rax + 0x400]
.noclip:
  cmp dword [msn], 0                              ; a multisample layout: [18] bit 16, put tags the
  je .nomss                                       ; pixel (its samples the buffer's: raster.c put)
  or ecx, 0x10000
  mov edx, [p8040 + 0x3c*4]
.nomss:
  mov [clipchk], ecx
  mov [rprog], edx
  xor eax, eax
  xor ecx, ecx
  cmp [gl_win], eax
  jne .sel
  test dword [p8000], 0x4000                      ; X's drawing with a table loaded follows them too:
  jz .buf                                         ; it copies a double-buffered window twice, once
  cmp dword [p8040], 0                            ; per buffer (raster.c)
  je .buf
.sel:
  test edx, 1
  sete al                                         ; (reads)
  mov edx, [p8040 + 0x3f*4]                       ; 0x807F
  cmp dword [p807f_set], 0
  cmove edx, [p8040]
  test edx, 1
  sete cl                                         ; (draws)
.buf:
  mov [rbuf], eax
  mov [dbuf], ecx
  mov dword [ci_a], 1
  mov dword [pl_a], 1
  mov eax, [p8000]                                ; (bits 23:21: 0, or bit 21 alone: OVERDRAW)
  and eax, 7 << 21
  cmp eax, 1 << 21
  ja .done
  test dword [p8005], 0x3c << 12                  ; (0x8005 bits 17:12 past 3: a colour word)
  jnz .done
  mov eax, [p8040]
  shr eax, 28
  cmp eax, 3
  jne .done
  mov dword [ci_a], 2
  FIELD eax, [psrc + 7*4], 20, 0xff               ; 0x800F bits 27:20: the overlay's bank 0
  mov ecx, 1 << 4
  jnz .pl
  mov eax, [psrc + 6*4]                           ; 0x800E bits 7:0: its bank 1
  and eax, 0xff
  mov ecx, 2 << 4
  jnz .pl
  FIELD eax, [psrc + 6*4], 12, 0xff               ; bits 19:12: the underlay (0x8040 bit 0 clear)
  mov ecx, 3 << 4
  test dword [p8040], 1
  jnz .pop
  test eax, eax
  jnz .pl
.pop:
  FIELD eax, [psrc + 6*4], 18, 3                  ; else bits 19:18: the popup planes
  xor ecx, ecx
.pl:
  shl eax, 8                                      ; 2 | the planes << 4 | 0x40 | the mask << 8
  lea eax, [rax + rcx + 0x42]
  mov [pl_a], eax
.done:
  ret

; ── The plane table, decoded ────────────────────────────────────────────────────────────────────
; 0x8040 .. 0x807F hold two programs, read as IMP microcode (GUESS, docs/re-raster.md): a fill's,
; from 0x8040's high half, and the fragment operations' list, from 0x8044's (in a multisample layout
; from 0x8040's too: td_list), each to the entry whose stored bit 15 is clear (128 and 120 halves at
; most), a word's high half first.  An entry is 16 bits, inverted: its op in bits 14:12, its pixel
; word in 11:3 (& imp_wm; its block 11:3 >> imp_bsh: medium and large pixels, imp_size) and its
; source register, 0x8008 + bits 2:0.  tab_dec reads both into td_0 .. td_1 once, everything their
; readers want of them (td_fill, td_list), and keeps that until an input changes: td_ok, cleared by
; a write to the table (.pt_tab0, imp_size, imp_unsize), to a source (0x8008 - 0x800F), to 0x8005
; (the depth's word) or to 0x8001 (the pixel size: imp_wm, imp_bsh), and by a restore
; (raster_state_fix).  Assembled with RASTER_CHECK (build.ps1 -Check: build\getest_chk.exe), each
; kept decode is made again and compared (td_check).

; tab_dec(): the plane table decoded (above), unless td_ok says it is.  Keeps every register.
tab_dec:
  cmp dword [td_ok], 0
%ifdef RASTER_CHECK
  jne td_check
%else
  jne .kept
%endif
  call td_all
  mov dword [td_ok], 1
.kept:
  ret

; td_all(): td_fill and td_list.  Keeps every register.
td_all:
  push rax
  push rbx
  push rcx
  push rdx
  push rsi
  push rdi
  push r8
  push r9
  push r10
  push r11
  push r12
  push r13
  push r14
  push r15
  call td_fill
  call td_list
  pop r15
  pop r14
  pop r13
  pop r12
  pop r11
  pop r10
  pop r9
  pop r8
  pop rdi
  pop rsi
  pop rdx
  pop rcx
  pop rbx
  pop rax
  ret

%ifdef RASTER_CHECK
; td_check (tab_dec's, td_ok set): the decode made again and compared with the one kept; a
; difference, an input written without clearing td_ok, is logged (the first 8: the offset in td_0
; of the first byte that differs) and the new decode kept.  Keeps every register.
td_check:
  push rsi
  push rdi
  push rcx
  lea rsi, [td_0]
  lea rdi, [td_chk]
  mov ecx, td_1 - td_0
  rep movsb
  call td_all
  lea rsi, [td_0]
  lea rdi, [td_chk]
  mov ecx, td_1 - td_0
  repe cmpsb
  je .same
  inc dword [td_stale]
  cmp dword [td_stale], 8
  ja .same
  push rax
  push rdx
  push r8
  push r9
  push r10
  push r11
  mov rax, rsp
  and rsp, -16                                    ; (log_str may write: aligned for the call, the
  sub rsp, 32 + 16                                ; stack's own at [rsp + 32])
  mov [rsp + 32], rax
  lea rax, [td_0 + 1]                             ; (rsi: one past the byte that differs)
  sub rsi, rax
  LOG "raster: tab_dec's kept decode is stale, td_0 + ", HEX32 esi, NL
  mov rsp, [rsp + 32]
  pop r11
  pop r10
  pop r9
  pop r8
  pop rdx
  pop rax
.same:
  pop rcx
  pop rdi
  pop rsi
  ret
%endif

; td_fill(): the fill program, as its readers take it (raster.c fill):
;   td_wr    1 when an entry writes, op 2 - 7: a program of op-0 and op-1 entries alone draws
;            nothing (INFERRED 2026-12-06: ge.u's copy onto itself under glDrawBuffer(NONE) is an
;            op-0 rectangle under 0x8040 = ~0x8000 alone, where GL draws nothing)
;   tab_c    1 when an entry is of kind 0xC (stored bits 15:12); td_mx the largest block (.fill's
;            op 4); td_n the entries, td_e each inverted (ms_fill)
;   fwords   the pixel words its op-3 entries write (bit w: word w, 0 - 63), the stencil's not
;            among them when fsten
;   fsten    the stencil, pixel word d + 2 (d = 0x8005 bits 5:0), whose entries are of op 2, 0, 5
;            (GL's masked clear) or 3: 0 none, 1 with other words, 2 alone; fsrc the first one's
;            source (its bits 31:24 the mask, 19:12 the value).  None when d < 4: X's 0x8005 = 0, no
;            depth or stencil, whose fills of word 2 are the underlay's and the overlay's clip IDs
;            (they had been taken for the stencil)
;   td_z     the depth words its op-3 entries write: bit 0 word d (the depth's bits 31:8), bit 2
;            word d + 1 (7:0) (GUESS; GL's pixel layout: d = 10 as GL asks, 0 in ideas once the GE
;            writes 0x8005 = 0); td_fz10 / td_fz11 their sources' values (the last entry's)
;   td_a24   1 when it is a 24-bit accumulation buffer's clear (raster.c acc24_clear: AC_CLEAR,
;            glClear's ACCUM_BUFFER_BIT, a multiply by 0): six op-3 entries and no others, words
;            a .. a + 5 (a = 7 or 10, the colour buffers' end, or past them d - 6, the six words below
;            the depth's first) from sources 0 - 5, a source pair 0x8008 + 2k, 0x8009 + 2k two words,
;            P[31:24]:P[19:12] then P[7:0]:Q[27:20], the first three the value's high 12 bits, the
;            last three its low, each three packed as a colour buffer's; a24_u the value for R, G, B.
;            In a multisample layout a 12-bit buffer's too, three words; either ends where the
;            samples' colours begin, 0x8005 bits 11:6 (and a colour buffer's writes the tags as well)
;   fcmask   the colour words (4 - 9) it writes under a mask, bit w: glClear under glColorMask
;            (INFERRED 2026-12-04 by injection: docs/re-raster.md "Masked writes").  A word's op-5
;            entry on source b, after an op-2 entry of the same word on source a, writes it as
;            (stored & ~M) | (V & M) with M = a[31:24]:a[7:0] and V = a[19:12]:b[27:20], 16 bits;
;            words 4 - 6 (7 - 9) hold buffer 0's (1's) A, B, G, R, 12 bits each, from word 4's
;            (7's) bit 15 down: fm_v / fm_m [buffer], 48 bits each
;   fpw      the plane words 0 - 3 it writes (bit w: word w; gfx.inc), each word's M | V << 16 in
;            fpmv, the word written (word & ~M) | (V & M) (raster.c fill, R.fpw; INFERRED 2026-12-06
;            by injection, docs/re-raster.md "Overlay, underlay and popup planes"): on each word its
;            op-2 entries load the sources a (the first) and b (the second), and an op-5 entry writes
;            M = a[31:24]:a[7:0], V = a[19:12]:b[27:20], the masked colour writes' lanes (with one
;            op-2 entry the high byte alone, GUESS: ge.u's overlay clear); op 3 writes a word whole,
;            V from its source's lanes; op 4 / op 6 on word 3 its high / low byte (the overlay's
;            banks 0 / 1) from the source's bits 27:20; fponly 1 when they're all it writes: no other
;            pixel word, masked colour write, stencil, depth or 24-bit accumulator (R.fponly)
; Clobbers rax, rbx, rcx, rdx, rsi, rdi, r8 - r15 (tab_dec keeps them).
td_fill:
  lea rdi, [td_0]                                 ; (all 0, then the plane words' and the op-3
  mov ecx, (td_1 - td_0) / 8                      ; words' sources unseen)
  xor eax, eax
  rep stosq
  dec rax
  mov [tp_sa], eax
  mov [tp_sb], eax
  lea rdi, [td_src]
  mov ecx, 8
  rep stosq
  lea rsi, [p8040]
  lea rdi, [psrc]
  mov r12d, [p8005]
  and r12d, 63                                    ; d, the depth's first word
  lea r13d, [r12 + 2]                             ; the stencil's word, none (-1) when d < 4
  cmp r12d, 4
  jae .sw
  mov r13d, -1
.sw:
  xor r14d, r14d                                  ; the op-3 words
  xor r15d, r15d                                  ; colour word w's nibble, 4 (w - 4) up: 8 | its
  xor ecx, ecx                                    ; first op-2 source; half k: word k / 2
.half:
  mov eax, ecx
  shr eax, 1
  mov ebx, [rsi + rax*4]
  test ecx, 1
  jnz .lo
  shr ebx, 16                                     ; (the high half first)
.lo:
  not ebx
  movzx ebx, bx                                   ; the entry, inverted
  mov edx, [pb_n]                                 ; (a pixel buffer's words: a window's)
  test edx, edx
  jz .own
  FIELD eax, ebx, 3, [imp_wm]
  sub eax, edx
  cmp eax, 4
  jl .own
  shl edx, 3
  sub ebx, edx
.own:
  lea rax, [td_e]
  mov [rax + rcx*2], bx
  mov eax, ebx                                    ; kind 0xC (stored bits 15:12)
  shr eax, 12
  cmp eax, 3
  jne .kc
  mov dword [tab_c], 1
.kc:
  FIELD eax, ebx, 3, 0x1ff                        ; its block: bits 11:3 >> imp_bsh
  mov edx, [imp_bsh]
  shrx eax, eax, edx
  cmp eax, [td_mx]
  jbe .mx
  mov [td_mx], eax
.mx:
  FIELD r8d, ebx, 12, 7                           ; the op
  FIELD r9d, ebx, 3, [imp_wm]                     ; the word
  mov r10d, ebx                                   ; the source
  and r10d, 7
  cmp r8d, 2
  jb .nw
  mov dword [td_wr], 1
.nw:
  cmp r8d, 3
  je .op3
  mov dword [td_n3], 1                            ; (not op 3: no 24-bit clear)
  jmp .sten
.op3:
  bts r14, r9
  lea rax, [td_src]
  mov [rax + r9], r10b
  cmp r9d, r12d                                   ; the depth's words, d and d + 1
  jne .z11
  or dword [td_z], 1
  mov eax, [rdi + r10*4]
  mov [td_fz10], eax
  jmp .sten
.z11:
  lea eax, [r12 + 1]
  cmp r9d, eax
  jne .sten
  or dword [td_z], 4
  mov eax, [rdi + r10*4]
  mov [td_fz11], eax
.sten:
  cmp r9d, r13d                                   ; the stencil's word, ops 0, 2, 3 and 5 (fsten
  jne .sten_o                                     ; bit 0, its first entry's source: fsrc), or
  mov eax, 0b101101                               ; another entry (bit 1)
  bt eax, r8d
  jnc .sten_o
  test dword [fsten], 1
  jnz .cw
  mov eax, [rdi + r10*4]
  mov [fsrc], eax
  or dword [fsten], 1
  jmp .cw
.sten_o:
  or dword [fsten], 2
.cw:
  lea edx, [r9 - 4]                               ; a colour word, 4 - 9
  cmp edx, 5
  jbe .cmask
  cmp r9d, 3                                      ; a plane word, 0 - 3
  jbe .planes
.next:
  test ebx, 0x8000                                ; (inverted bit 15 set: the last entry)
  jnz .last
  inc ecx
  cmp ecx, 128
  jb .half
  jmp .walked
.last:
  inc ecx
.walked:
  mov [td_n], ecx
  xor ebx, ebx                                    ; the plane words' op-5 writes, word by word
.p5w:
  bt dword [td_p5], ebx
  jnc .p5n
  lea rax, [tp_sa]
  movzx eax, byte [rax + rbx]
  cmp eax, 0xff
  je .p5n
  mov r10d, [rdi + rax*4]                         ; a
  mov edx, r10d
  shr edx, 24
  shl edx, 8                                      ; m = a[31:24] << 8
  FIELD eax, r10d, 12, 0xff
  shl eax, 8                                      ; v = a[19:12] << 8
  lea r11, [tp_sb]
  movzx r11d, byte [r11 + rbx]
  cmp r11d, 0xff
  je .p5m
  movzx r10d, r10b
  or edx, r10d                                    ; m |= a[7:0]
  FIELD r11d, [rdi + r11*4], 20, 0xff
  or eax, r11d                                    ; v |= b[27:20]
.p5m:
  lea r11, [fpmv]
  lea r11, [r11 + rbx*4]
  bts dword [fpw], ebx
  jc .p5h
  mov dword [r11], 0
.p5h:
  call pw_merge
.p5n:
  inc ebx
  cmp ebx, 4
  jb .p5w
  mov eax, [fsten]                                ; the stencil: 0 none, 1 with other words, 2
  xor edx, edx                                    ; alone
  test eax, 1
  jz .fs
  mov edx, 2
  cmp eax, 1
  je .fs
  mov edx, 1
.fs:
  mov [fsten], edx
  mov rax, r14                                    ; the words; the stencil's isn't a colour's
  test edx, edx                                   ; (fsten: d + 2 is a word, at most 63)
  jz .fw
  lea ecx, [r12 + 2]
  btr rax, rcx
.fw:
  mov [fwords], rax
  cmp dword [td_n3], 0                            ; an accumulation buffer's clear: six entries (or
  jne .a24_no                                     ; three), all op 3, words a .. from sources 0 on
  lea r8, [td_src]
  mov r9d, [td_n]
  FIELD ebx, [p8005], 6, 63                       ; a multisample layout's: to where its samples'
  sub ebx, r9d                                    ; colours begin
  cmp dword [msn], 0
  je .a24_ss
  cmp r9d, 3
  je .a24_a
  cmp r9d, 6
  je .a24_a
  jmp .a24_no
.a24_ss:
  cmp r9d, 6
  jne .a24_no
  lea ebx, [r9 + 1]                               ; a: 7
  cmp byte [r8 + 7], 0
  je .a24_a
  mov ebx, 10
  cmp byte [r8 + 10], 0
  je .a24_a
  lea ebx, [r12 - 6]                              ; (d - 6, past 10)
  cmp ebx, 10
  jle .a24_no
.a24_a:
  add rbx, r8
  xor edx, edx
.a24_chk:
  cmp [rbx + rdx], dl
  jne .a24_no
  inc edx
  cmp edx, r9d
  jb .a24_chk
  lea r8, [td_w]                                  ; the words: w[k], 16 bits each
  xor ecx, ecx
.a24_wd:
  mov edx, ecx
  and edx, ~1
  mov eax, [rdi + rdx*4]                          ; P
  test ecx, 1
  jnz .a24_w1
  FIELD edx, eax, 16, 0xff00                      ; P[31:24]:P[19:12]
  shr eax, 12
  movzx eax, al
  or eax, edx
  jmp .a24_ws
.a24_w1:
  movzx eax, al                                   ; P[7:0]:Q[27:20]
  shl eax, 8
  FIELD edx, [rdi + rcx*4], 20, 0xff              ; (Q: source k, odd)
  or eax, edx
.a24_ws:
  mov [r8 + rcx*2], ax
  inc ecx
  cmp ecx, r9d
  jb .a24_wd
  mov ebx, r9d
  lea r9, [a24_u]                                 ; each three (x, y, z): R = z[11:0], G = y[7:0]:
  xor ecx, ecx                                    ; z[15:12], B = x[3:0]:y[15:8] (a24_u 0 before)
.a24_grp:
  movzx eax, word [r8 + rcx*2 + 4]                ; z
  mov edx, eax
  and edx, 0xfff
  mov r11d, edx                                   ; R
  shr eax, 12
  movzx edx, word [r8 + rcx*2 + 2]                ; y
  mov r10d, edx
  movzx edx, dl
  shl edx, 4
  or eax, edx                                     ; G
  shr r10d, 8
  movzx edx, word [r8 + rcx*2]                    ; x
  and edx, 15
  shl edx, 8
  or edx, r10d                                    ; B
  shl dword [r9], 12
  or [r9], r11d
  shl dword [r9 + 4], 12
  or [r9 + 4], eax
  shl dword [r9 + 8], 12
  or [r9 + 8], edx
  add ecx, 3
  cmp ecx, ebx
  jb .a24_grp
  mov dword [td_a24], 1
.a24_no:
  xor eax, eax                                    ; fponly: the plane words are all it writes
  cmp dword [fpw], 0
  je .fpo
  test r14, ~0xf
  jnz .fpo
  cmp dword [fcmask], 0
  jne .fpo
  cmp dword [fsten], 0
  jne .fpo
  cmp dword [td_z], 0
  jne .fpo
  cmp dword [td_a24], 0
  jne .fpo
  inc eax
.fpo:
  mov [fponly], eax
  ret
.cmask:                                           ; (edx = the word - 4)
  lea r11d, [rdx*4]
  shrx eax, r15d, r11d                            ; the word's nibble
  cmp r8d, 2
  jne .cm5
  test eax, 8                                     ; op 2: the word's first gives a
  jnz .next
  mov eax, r10d
  or eax, 8
  shlx eax, eax, r11d
  or r15d, eax
  jmp .next
.cm5:
  cmp r8d, 5                                      ; op 5, b, after a: the word under a mask
  jne .next
  test eax, 8
  jz .next
  and eax, 7
  mov eax, [rdi + rax*4]                          ; a
  mov r11d, [rdi + r10*4]                         ; b
  FIELD r8d, eax, 16, 0xff00                      ; M = a[31:24] << 8 | a[7:0]
  movzx r10d, al
  or r8d, r10d
  FIELD r10d, eax, 4, 0xff00                      ; V = a[19:12] << 8 | b[27:20]
  shr r11d, 20
  movzx r11d, r11b
  or r10d, r11d
  bts dword [fcmask], r9d
  xor eax, eax                                    ; the buffer's qword: 0's (words 4 - 6), 1's
  cmp edx, 3                                      ; (7 - 9)
  jb .cmb
  sub edx, 3
  mov eax, 8
.cmb:
  neg edx                                         ; word j of three: bits 16 (2 - j) up
  add edx, 2
  shl edx, 4
  shlx r8, r8, rdx
  shlx r10, r10, rdx
  lea r11, [fm_m]
  or [r11 + rax], r8
  lea r11, [fm_v]
  or [r11 + rax], r10
  jmp .next
.planes:
  cmp r8d, 2
  je .p2
  cmp r8d, 5
  je .p5
  cmp r8d, 3
  je .p3
  cmp r9d, 3
  jne .next
  cmp r8d, 4
  je .p46
  cmp r8d, 6
  jne .next
.p46:                                             ; ops 4 / 6: word 3's high / low byte, from
  FIELD eax, [rdi + r10*4], 20, 0xff              ; src[27:20] (v: the byte in both halves)
  imul eax, eax, 0x101
  mov edx, 0xff00
  cmp r8d, 4
  je .p46m
  mov edx, 0xff
.p46m:
  lea r11, [fpmv + 12]
  bts dword [fpw], 3
  jc .p46h
  mov dword [r11], 0
.p46h:
  call pw_merge
  jmp .next
.p2:                                              ; op 2: the word's source a, then b
  lea rax, [tp_sa]
  cmp byte [rax + r9], 0xff
  je .p2s
  lea rax, [tp_sb]
  cmp byte [rax + r9], 0xff
  jne .next
.p2s:
  mov [rax + r9], r10b
  jmp .next
.p5:
  bts dword [td_p5], r9d
  jmp .next
.p3:                                              ; op 3: the word whole, M = 0xFFFF, V =
  mov eax, [rdi + r10*4]                          ; src[19:12] << 8 | src[27:20]
  FIELD edx, eax, 12, 0xff
  shl edx, 8
  shr eax, 20
  movzx eax, al
  or eax, edx
  shl eax, 16
  or eax, 0xffff
  lea rdx, [fpmv]
  mov [rdx + r9*4], eax
  bts dword [fpw], r9d
  jmp .next

; pw_merge(r11 = a plane word's M | V << 16, edx = m, eax = v): M |= m, V = (V & ~m) | (v & m)
; (raster.c fill).  Clobbers eax, edx.
pw_merge:
  and eax, edx                                    ; (v & m) << 16 | m
  shl eax, 16
  or eax, edx
  shl edx, 16                                     ; M, and V without m's bits
  not edx
  and edx, [r11]
  or eax, edx
  mov [r11], eax
  ret

; td_list(): the fragment operations' list, as its readers take it (raster.c blend_state, mask_state,
; draw_buf and logic_op, which say how ge.u builds the list; tex_fmt):
;   lt_bm    the blending (bmode, gfx.inc [22]; 0 none): more than two entries, one of them the
;            equation (bits 11:8 8 add, 9 subtract, 0xE min / max by bit 7; low 7 bits 0x21 or 0x11,
;            bit 0 the frame's buffer); the first entries with low byte 0x04 / 0x0C are sfactor /
;            dfactor, reverse subtract when 0x0C comes first, saturate when an entry is 0x0E00 or
;            0x0E01 (bit 0 the buffer: 0x0E01 alone drew buffer 0's saturate unblended); lt_bkrg /
;            lt_bkba the constant, R = 0x800D[27:16], G = 0x800C[7:0]:0x800D[31:28], B =
;            0x800C[19:8], A = 0x800C[31:20]
;   lt_cm    a colour mask: the last entry & 0x7FFE is 0x0FA0 (merge under the mask); lt_cmrg /
;            lt_cmb the masks, R = 0x800F[27:16], G = 0x800E[7:0]:0x800F[31:28], B = 0x800E[19:8],
;            A = 0x800E[31:20] (the alpha planes)
;   lt_wbuf  the colour buffers it writes (docs/re-raster.md "The draws' buffers", CONFIRMED by
;            injection): a pair of entries each, whose second has bits 6:5 = 01 or bits 6:2 = 11100 and
;            names the buffer in bits 1:0 (2 and 3 a stereo window's right ones, which aren't kept), the
;            last written the one whose stored pixel the operations take: 8 | the records' buf
;            (gfx.inc [19]).  3 none: no such pair, and the last is 0000 800s (backbuffer(FALSE),
;            glDrawBuffer(GL_NONE)); 0 when the list doesn't say (tab_blend)
;   lt_lop   the logic op, a record's [18] (0x800 | op << 12; 0 none): the function entry, the last
;            or, when the last is the merge under a colour mask (0x8FA1), the third from last, is a
;            logic op when its bit 11 is clear and its low 7 bits (bit 0 aside) are 0x21 (0x11
;            before the merge): bits 10:7, GL's code, LO_SRC (3) none.  INFERRED by injection (ge.u
;            builds it from logicop / glLogicOp whatever the blend function); newtoy's XOR CONFIRMED
;            by SGI's images
;   lt_texd  1 when an entry is of kind 0xD (stored bits 15:12): the font's format (frag_tex)
; In a multisample layout (msn) the list starts at 0x8040's high half, and a low half (each pair's
; second entry) with bits 3:0 = 0xC, inverted, is read with them clear: ge.u's single-sample list
; with 0xC where the frame's buffer was (raster.c imp_prog, which has the evidence; INFERRED
; 2026-12-11 by injection); the buffers are in a list of their own there, 0x8050's.  With no last
; entry, none but lt_wbuf.  Clobbers rax, rbx, rcx, rdx, rsi, rdi, r8 - r15 (tab_dec keeps them).
td_list:
  lea rsi, [p8040]
  xor ebx, ebx                                    ; the buffers, a bit each,
  xor edi, edi                                    ; and the last
  mov ecx, 4
  cmp dword [msn], 0
  je .pair
  mov ecx, 16
.pair:
  mov eax, [rsi + rcx*4]
  not eax
  test eax, eax                                   ; (the last entry a pair's first: no such list)
  js .pairs
  mov edx, eax
  and edx, 0x60
  cmp edx, 0x20
  je .names
  mov edx, eax
  and edx, 0x7c
  cmp edx, 0x70
  jne .named
.names:
  mov edi, eax
  and edi, 3
  bts ebx, edi
.named:
  test eax, 0x8000
  jnz .pairs
  inc ecx
  cmp ecx, 64
  jb .pair
.pairs:
  test ebx, ebx
  jnz .wbuf
  and eax, 0x8000f770
  cmp eax, 0x8000
  jne .nobuf
  mov dword [lt_wbuf], 3
  jmp .nobuf
.wbuf:
  dec ebx                                         ; (buffers 0 and 1: 0, 1, 2 both, or 3)
  and ebx, 3
  cmp ebx, 3
  je .wbuf1
  xor edi, ebx                                    ; (bit 2: the other one's pixel)
  and edi, 1
  lea ebx, [rbx + rdi*4]
.wbuf1:
  or ebx, 8
  mov [lt_wbuf], ebx
.nobuf:
  xor r9d, r9d                                    ; the entries
  mov ebx, -1                                     ; the sfactor's entry
  mov edi, -1                                     ; the dfactor's
  xor r12d, r12d                                  ; bit 0 reverse, 1 known, 2 saturate
  mov r13d, -1                                    ; the equation (BE_*), -1 none
  mov r14d, -1                                    ; the last three entries: r14d the third from
  mov r15d, -1                                    ; last, r15d the second, r11d the last
  mov r11d, -1
  xor ecx, ecx                                    ; (half 0: 0x8040's high half, a multisample
  cmp dword [msn], 0                              ; layout's list; else half 8, 0x8044's)
  jne .half
  mov ecx, 8
.half:
  mov r14d, r15d
  mov r15d, r11d
  mov eax, ecx
  shr eax, 1
  mov r10d, [rsi + rax*4]
  test ecx, 1
  jnz .lo
  shr r10d, 16                                    ; (the high half first)
.lo:
  movzx r10d, r10w                                ; the entry as stored,
  mov r11d, r10d
  xor r11d, 0xffff                                ; and inverted
  test ecx, 1                                     ; a multisample layout's low half: its 0xC in
  jz .ms                                          ; bits 3:0 read as 0 (above)
  cmp dword [msn], 0
  je .ms
  mov eax, r11d
  and eax, 15
  cmp eax, 0xc
  jne .ms
  and r11d, 0xfff0
.ms:
  mov eax, r10d                                   ; kind 0xD: the font's format
  shr eax, 12
  cmp eax, 0xd
  jne .kd
  mov dword [lt_texd], 1
.kd:
  inc r9d
  cmp r13d, -1                                    ; the equation, the first that is one
  jne .eqd
  mov eax, r11d
  and eax, 0x7e                                   ; (bit 0: the buffer)
  cmp eax, 0x20
  je .eq
  cmp eax, 0x10
  jne .eqd
.eq:
  FIELD eax, r11d, 8, 15
  cmp eax, 8
  jne .e9
  xor r13d, r13d                                  ; (BE_ADD)
  jmp .eqd
.e9:
  cmp eax, 9
  jne .ee
  mov r13d, 1                                     ; (BE_SUB; reverse below)
  jmp .eqd
.ee:
  cmp eax, 0xe
  jne .eqd
  mov r13d, 3                                     ; (BE_MIN, BE_MAX with bit 7)
  test r11d, 0x80
  jz .eqd
  mov r13d, 4
.eqd:
  test r10d, 0x8000                               ; the last: stored bit 15 clear
  jz .last
  mov eax, r11d
  and eax, 0xfffe                                 ; (bit 0: the buffer)
  cmp eax, 0x0e00
  jne .nsat
  or r12d, 4
.nsat:
  movzx eax, r11b
  cmp eax, 0x04
  je .f
  cmp eax, 0x0c
  jne .next
.f:
  test r12d, 2
  jnz .known
  or r12d, 2
  cmp eax, 0x0c
  jne .known
  or r12d, 1                                      ; (dfactor first: reverse)
.known:
  cmp eax, 0x04
  jne .d
  cmp ebx, -1
  jne .next
  mov ebx, r11d
  jmp .next
.d:
  cmp edi, -1
  jne .next
  mov edi, r11d
.next:
  inc ecx
  cmp ecx, 128
  jb .half
  ret
.last:
  xor eax, eax                                    ; the logic op (none with fewer than two
  cmp r15d, -1                                    ; entries)
  je .lop
  mov edx, r11d
  mov r8d, 0x20                                   ; (the low bits wanted)
  mov r10d, edx
  and r10d, 0x7ffe
  cmp r10d, 0x0fa0                                ; the merge: the function two before it
  jne .lf
  cmp r14d, -1
  je .lop
  mov edx, r14d
  mov r8d, 0x10
.lf:
  test edx, 0x800                                 ; (an arithmetic function: add, subtract, min..)
  jnz .lop
  mov r10d, edx
  and r10d, 0x7e
  cmp r10d, r8d
  jne .lop
  shr edx, 7
  and edx, 15
  cmp edx, 3                                      ; (LO_SRC: none)
  je .lop
  shl edx, 12
  lea eax, [rdx + 0x800]
.lop:
  mov [lt_lop], eax
  cmp r9d, 3
  jb .out
  mov eax, r11d                                   ; a colour mask: merge under it
  and eax, 0x7ffe
  cmp eax, 0x0fa0
  jne .nomask
  mov dword [lt_cm], 1
  mov eax, [psrc + 7*4]                           ; 0x800F
  FIELD edx, eax, 16, 0xfff                       ; R
  mov ecx, [psrc + 6*4]                           ; 0x800E
  movzx ecx, cl
  shl ecx, 4
  shr eax, 28
  or eax, ecx                                     ; G
  shl eax, 16
  or eax, edx
  mov [lt_cmrg], eax
  FIELD eax, [psrc + 6*4], 8, 0xfff               ; B
  mov ecx, [psrc + 6*4]
  shr ecx, 20
  shl ecx, 16
  or eax, ecx                                     ; | A << 16 (0x800E[31:20]: the alpha planes)
  mov [lt_cmb], eax
.nomask:
  mov r10d, r13d                                  ; the equation
  cmp r10d, -1
  je .out
  cmp r10d, 1
  jne .noswap
  test r12d, 1
  jz .noswap
  mov r10d, 2                                     ; (BE_RSUB)
.noswap:
  shl r10d, 8
  mov eax, 10                                     ; sfactor: BF_SAT, BF_ONE without an entry
  test r12d, 4
  jnz .sf
  mov eax, 1
  cmp ebx, -1
  je .sf
  mov ecx, ebx
  call blend_factor
.sf:
  or r10d, eax
  xor eax, eax                                    ; dfactor: BF_ZERO without an entry
  cmp edi, -1
  je .df
  mov ecx, edi
  call blend_factor
.df:
  shl eax, 4
  or r10d, eax
  or r10d, 0x80000000
  mov [lt_bm], r10d
  mov eax, [psrc + 5*4]                           ; the constant: R = 0x800D[27:16], G =
  FIELD edx, eax, 16, 0xfff                       ; 0x800C[7:0]:0x800D[31:28], B = 0x800C[19:8],
                                                  ; A = 0x800C[31:20]
  shr eax, 28
  mov ecx, [psrc + 4*4]
  movzx ecx, cl
  shl ecx, 4
  or eax, ecx
  shl eax, 16
  or eax, edx
  mov [lt_bkrg], eax
  mov eax, [psrc + 4*4]
  FIELD edx, eax, 8, 0xfff
  shr eax, 20
  shl eax, 16
  or eax, edx
  mov [lt_bkba], eax
.out:
  ret

; fz_alone() -> eax = 1 when the plane table's words (fwords) are the depth's and nothing else
; (raster.c fill: then no colour and no window IDs, a depth clear), else 0.
; Preserves everything else.
fz_alone:
  push rcx
  push rdx
  mov ecx, [p8005]
  and ecx, 63
  mov edx, 3
  shl rdx, cl                                     ; words d, d + 1
  xor eax, eax
  test [fwords], rdx
  jz .no
  not rdx
  test [fwords], rdx
  jnz .no
  inc eax
.no:
  pop rdx
  pop rcx
  ret

; flat_alpha() -> eax = a flat primitive's alpha << 4, its [17] (gfx.inc: the alpha planes'
; value, raster.comp put): the A plane's start (0x20), its 12-bit integer part clamped to 4095 (as
; shade_setup's flat A and raster.c frag_begin's fa).  Clobbers nothing else.
flat_alpha:
  mov rax, [rword + 0x20*8]
  shr rax, 35                                     ; (bits 47:25, >> 10: within 0..8191)
  and eax, 0x1fff
  cmp eax, 4095
  jbe .ok
  mov eax, 4095
.ok:
  shl eax, 4
  ret

; fill_alpha(r9 = the Fill record): its alpha, [17] = A << 4, A word 4's bits 15:4, which the op-3
; entry writes from 0x8008 as 8008[31:24]:8008[19:12]: A = 8008[31:24] << 4 | 8008[19:16]
; (CONFIRMED 2026-12-06 by injection, glClearColor's alpha: raster.c fill, docs/re-raster.md
; "Destination alpha").  A colour index's or a plane draw's [17] replaces it (fill's .fill_cin).
; Clobbers eax, ecx.
fill_alpha:
  mov eax, [psrc]
  mov ecx, eax
  shr eax, 20
  and eax, 0xff0
  shr ecx, 16
  and ecx, 15
  or eax, ecx
  shl eax, 4
  mov [r9 + draw_t.a], eax
  ret

; imp_size(): the plane table for a fill under medium or large pixels (raster.c imp_size; CONFIRMED
; 2026-12-07 from IRIX 6.2's ge.u: a fill program's entry names block b's word w as bits 11:3 =
; b x (16 << imp_d) + w, which the table's readers take by imp_wm and imp_bsh).  The model holds
; words 0-15 and, past them, those of GL's single-sample layout it models, to the stencil's, d + 2
; (d = 0x8005 bits 5:0): its accumulation, depth and stencil.  An entry of any other word past 15
; becomes one that writes nothing (op 1), its last bit and source kept: X's clears of every word
; (d = 0), a multisample layout's words (0x8005 bits 11:6 below d: raster.c layout_ms; not
; modelled).  The table as written goes to p8040_raw, which imp_unsize puts back (each a new table
; for tab_dec).  Clobbers ecx, edx, r8-r11.
imp_size:
  push rbx
  mov dword [td_ok], 0
  mov ecx, [p8005]                                ; r9d: the last word held
  mov edx, ecx
  and ecx, 63                                     ; d
  shr edx, 6
  and edx, 63
  mov r9d, PX_WORDS - 1
  cmp edx, ecx                                    ; (a multisample layout: 15)
  jb .top
  add ecx, 2
  cmp ecx, r9d
  cmova r9d, ecx                                  ; (else the larger of 15 and d + 2)
.top:
  add r9d, [pb_n]
  lea r10, [p8040]
  lea r11, [p8040_raw]
  xor r8d, r8d
.w:
  mov eax, [r10 + r8*4]
  mov [r11 + r8*4], eax
  shr eax, 16
  call imp_entry
  mov [r10 + r8*4 + 2], ax                        ; the high entry
  movzx eax, word [r11 + r8*4]
  call imp_entry
  mov [r10 + r8*4], ax                            ; the low entry
  inc r8d
  cmp r8d, 64
  jb .w
  pop rbx
  ret

; imp_entry(): eax = a raw entry (bits 15:0) -> eax the entry, or for a word past r9d (imp_size)
; one that writes nothing.  Clobbers ebx.
imp_entry:
  not eax
  movzx eax, ax                                   ; (inverted)
  FIELD ebx, eax, 3, [imp_wm]                     ; the word
  cmp ebx, r9d
  jbe .out
  and eax, 0x8007                                 ; (op 1, which writes nothing)
  or eax, 0x1000
.out:
  not eax
  and eax, 0xffff
  ret

; imp_unsize(): the plane table as written again, after a fill imp_size dropped words from.
; Clobbers ecx, r10, r11.
imp_unsize:
  mov dword [td_ok], 0
  lea r10, [p8040]
  lea r11, [p8040_raw]
  xor ecx, ecx
.w:
  mov eax, [r11 + rcx*4]
  mov [r10 + rcx*4], eax
  inc ecx
  cmp ecx, 64
  jb .w
  ret

; raster_unx(ecx = interleaved x, its bits 12:0, signed) -> eax = pixel x = (x' >> 4) g +
; ((x' >> 1) & 7) * 2 + (x' & 1), g g_recfg's group (10: 5 fragment generators of 2 columns): -2560
; .. 2559, less than 0 left of the screen (docs/re-raster.md "Coordinates"), and a scissor's 12 bits
; the half from 0 up (venice HLE's X and getest's reads take it too).  Clobbers ecx, edx; keeps the
; rest.
raster_unx:
  mov eax, ecx
  shl eax, 32 - 13
  sar eax, 32 - 13 + 4
  imul eax, [g_recfg + recfg.grp]
  FIELD edx, ecx, 1, 7
  lea eax, [rax + rdx*2]
  and ecx, 1
  add eax, ecx
  ret

; unx2(ecx, edx) -> eax, edx = raster_unx of each.  Clobbers ecx; keeps the rest.
unx2:
  push rdx
  call raster_unx
  pop rcx
  push rax
  call raster_unx
  mov edx, eax
  pop rax
  ret

; img_span(ecx = x0's bits, edx = x1's) -> eax = x0, edx = x1: an image span's columns.  13 bits
; hold 5,120 columns, so a span that comes out 2,560 or more wide has its negative end past column
; 2559, not left of the screen (GUESS: gt5 draws a 2560 x 2560 image at x 72, which ends at 2632,
; -2488 signed, and copies it leftwards from 2631).  Clobbers ecx, r8; keeps the rest.
img_span:
  call unx2
  imul ecx, [g_recfg + recfg.grp], 256
  mov r8d, edx
  sub r8d, eax                                    ; x1 - x0
  cmp r8d, ecx
  jge .x0
  neg ecx
  cmp r8d, ecx
  jg .out
  neg ecx
  lea edx, [rdx + rcx*2]
.out:
  ret
.x0:
  lea eax, [rax + rcx*2]
  ret

; raster_rdx(ecx = x0's bits, edx = x1's, r8d = the value written to 0x4194) -> eax = x0, edx = x1:
; a read's columns, the way the value says it goes: leftwards with bit 1 set (INFERRED: the corners
; agree with the bit in 12,000 recorded reads but for two, of gt5's copies 2,560 columns wide: their
; far ends are past column 2559, and come out 5,120 less).  getest's reads take it too.  Clobbers
; ecx; keeps the rest.
raster_rdx:
  call unx2
  imul ecx, [g_recfg + recfg.grp], 512
  test r8d, 2
  jnz .left
  cmp edx, eax
  jge .out
  add edx, ecx
.out:
  ret
.left:
  cmp eax, edx
  jge .out
  add eax, ecx
  ret

; raster_screen(): the scissor as it starts, the whole screen, for g_recfg's size (gfx/vof.asm
; recfg_fb): 0x45 y 0 .. ymax, 0x4D x 0 .. xmax, interleaved (raster_unx's inverse).  Clobbers
; eax, ecx, edx
raster_screen:
  mov eax, [g_recfg + recfg.ymax]
  mov [rword + 0x45*8], rax
  mov eax, [g_recfg + recfg.xmax]
  xor edx, edx
  div dword [g_recfg + recfg.grp]                 ; the group, and edx the column in it: the
  shl eax, 4                                      ; generator << 1 | the column of its two
  or eax, edx
  shl eax, 12
  mov [rword + 0x4d*8], rax
  ret

; blk_span(x0 eax, the last block ecx) -> eax = the first piece's last pixel, edx = the second's or
; -1: a fill's blocks (op 4: blocks 0 .. ecx from x0, g_recfg's blk wide, at most the screen's
; width), which wrap around the screen (GUESS: SGI's fast-clear streams 'white' and 'black' list all
; 16 blocks with x0 = 1279 and must clear the whole screen): past its right edge the fill is made
; twice, x0 .. xmax and then 0 .. the rest (.fill, ms_fill).  Clobbers ecx.
blk_span:
  inc ecx
  imul ecx, [g_recfg + recfg.blk]
  dec ecx                                         ; the span's last pixel, from x0
  cmp ecx, [g_recfg + recfg.xmax]                 ; (at most the screen's blocks)
  cmova ecx, [g_recfg + recfg.xmax]
  add ecx, eax
  mov edx, -1
  cmp ecx, [g_recfg + recfg.xmax]
  jle .one                                        ; (signed: x0 can be left of the screen)
  mov edx, ecx
  sub edx, [g_recfg + recfg.w]                    ; the second piece's last pixel
  mov ecx, [g_recfg + recfg.xmax]
.one:
  mov eax, ecx
  ret

; c12(rdx = a word) -> eax = the colour: the 12-bit integer part of the field in 47:25 (10
; fraction bits), clamped to 4095
c12:
  mov rax, rdx
  shr rax, 25 + 10
  and eax, 0x1fff
  cmp eax, 4095
  jbe .ok
  mov eax, 4095
.ok:
  ret

; void raster_word(u32 reg ecx, u64 word rdx): one Triangle Bus word (gfx/gef.asm)
; ── The passthrough registers ───────────────────────────────────────────────────────────────────
; A passthrough word (raster_word's .pt) writes one of the raster board's registers this stage
; keeps: pt_tab, sorted by register, has each range's first and last register, the variable the
; first one's value goes to (the next ones' to the words after it; 0: none, its hook stores it), and
; what follows the store (0: nothing), a label in raster_word that .pt_addr jumps to with eax = the
; value and ecx = the register's place in its range.  A register in none of them has no effect here.
struc pt_e
  .first:     resw 1
  .last:      resw 1
  .dest:      resd 1                              ; (in pipe_t)
  .hook:      resd 1                              ; (an RVA)
endstruc
%assign pt_n 0
%macro PT 4                                       ; first, last, the variable, the hook
  dw %1, %2
  %ifidn %3, 0
  dd 0
  %else
  dd PIPE_OFS(%3)
  %endif
  %ifidn %4, 0
  dd 0
  %else
  RVA %4
  %endif
  %assign pt_n pt_n + 1
%endmacro
section .rdata
align 8
pt_tab:
  PT 0x1004, 0x1004, p1004, 0
  PT 0x1005, 0x1005, p1005, 0
  PT 0x1008, 0x100a, p1008, 0                     ; the clamps
  PT 0x1011, 0x1010 + TEX_LV, p1011, 0            ; levels 1-13
  PT 0x101e, 0x101e, p101e, 0
  PT 0x2001, 0x2001, p2001, 0
  PT 0x2080, 0x20bf, ptab, raster_word.pt_texf    ; sharpen's and detail's tables (texf_ensure)
  PT 0x2100, 0x21ff, p2100, raster_word.pt_tlut   ; the lookup table (tlut_ensure)
  PT 0x300b, 0x300b, p300b, 0
  PT 0x3010, 0x3010, p3010, 0
  PT 0x4000, 0x407f, pfog, raster_word.pt_fog     ; the fog table (fog_ensure)
  PT 0x4100, 0x413f, pcov, 0                      ; the coverage table
  PT 0x4140, 0x415f, rows32, raster_word.pt_row   ; the glyph rows
  PT 0x4160, 0x4167, 0, raster_word.pt_msat       ; the alpha-to-mask table (ms_ensure)
  PT 0x4180, 0x4181, 0, raster_word.pt_msm        ; the sample masks (ms_ensure)
  PT 0x4182, 0x4182, palign, 0
  PT 0x4183, 0x4183, palign_y, raster_word.pt_rd0
  PT 0x4184, 0x4184, p4184, raster_word.cimode
  PT 0x4185, 0x4187, p4185, 0
  PT 0x4188, 0x418a, pfogc, raster_word.pt_fog    ; the fog colour (fog_ensure)
  PT 0x418e, 0x418e, p418e, 0
  PT 0x418f, 0x418f, 0, raster_word.pt_418f
  PT 0x4190, 0x4190, px0, 0
  PT 0x4191, 0x4191, py0, 0
  PT 0x4192, 0x4192, px1, 0
  PT 0x4193, 0x4193, py1, 0
  PT 0x4194, 0x4194, 0, raster_word.fill
  PT 0x4196, 0x4196, p4196, 0
  PT 0x4197, 0x4197, p4197, 0
  PT 0x7200, 0x7200, p7200, raster_word.pt_7200
  PT 0x8000, 0x8000, p8000, raster_word.pt_8000
  PT 0x8001, 0x8001, 0, raster_word.pt_8001       ; the pixel size
  PT 0x8003, 0x8003, p8003, 0
  PT 0x8004, 0x8004, p8004, raster_word.pt_rd0
  PT 0x8005, 0x8005, p8005, raster_word.pt_8005
  PT 0x8008, 0x800f, psrc, raster_word.pt_src     ; the fills' sources
  PT 0x8040, 0x807f, p8040, raster_word.pt_tab0   ; the plane table
PT_N equ pt_n
section .text

; raster_word (above: the drawing's words, one by one).  In a recording with many of them it takes a
; quarter of the renderer's own time, and where it begins in its cache line is worth 3% of the
; whole: gt5 through venice JIT took 1.027 of the time before with it at the line's byte 0, 1.004 at
; 17, 0.997 at 32, 1.025 at 46 (MEASURED 2026-12-29; docs/tuning.md "The place in a cache line").
; It has no align: which place is good moves with the other routines, and each program that has this
; module puts it elsewhere.  Compare programs only with the module at the same place in both.
raster_word:
  inc qword [g_pps + PS_GEFW]                     ; (pstat)
  cmp ecx, 0x7f
  je .pt
  ja tc_pseudo                                    ; (past the bus's registers: a skipped copy's)
  cmp ecx, 4                                      ; anything drawn (XY_Poly .. XY_X) ends a texture
  ja .word                                        ; copy (tc_end)
  cmp dword [tc_on], 0
  je .word
  push rcx
  push rdx
  sub rsp, 40
  call tc_end
  add rsp, 40
  pop rdx
  pop rcx
.word:
  lea rax, [rword]
  mov [rax + rcx*8], rdx
  cmp ecx, 0x49
  je .ldata
  cmp ecx, 0x05
  je .texstart
  cmp ecx, 0x03
  je .image
  cmp ecx, 0x04
  je .xyx
  cmp ecx, 0x02
  ja .notxy
  test ecx, ecx
  jz poly                                         ; XY_Poly: a triangle
  cmp dword [p418e], 0
  je edge                                         ; XY_Point / XY_Line: an edge primitive
  cmp dword [p418e], 3                            ; (so too under the polygon pattern, which
  je edge                                         ; patterns triangles alone: raster.c glyph_mode)
  cmp ecx, 0x02
  je .xy
  jmp edge                                        ; XY_Line: the glyph rows as a stipple
.notxy:
  cmp ecx, 0x48
  je .ldend
  cmp ecx, 0x17
  je .red
  cmp ecx, 0x1a
  je .green
  cmp ecx, 0x1d
  je .blue
  jmp .other
.red:
  call c12
  mov [col], eax
  ret
.green:
  call c12
  mov [col + 4], eax
  ret
.blue:
  call c12
  mov [col + 8], eax
  ret
.pt:                                              ; passthrough: {register, value}
  mov eax, edx
  shr rdx, 32
  movzx edx, dx
  jmp .pt_addr
.xy:                                              ; y (47:34) | x1 (25:13) | x0 (12:0)
  jmp glyph

.pt_addr:                                         ; (eax = value, edx = register)
  lea r8, [pt_tab]                                ; r9d: the last entry whose first register is
  xor r9d, r9d                                    ; at most edx (halving r10d entries from r9d)
  mov r10d, PT_N
.pt_find:
  mov r11d, r10d
  shr r11d, 1
  lea ecx, [r9 + r11]
  lea ecx, [rcx + rcx*2]                          ; (pt_e_size, 12)
  cmp dx, [r8 + rcx*4 + pt_e.first]
  lea ecx, [r9 + r11]
  cmovae r9d, ecx
  sub r10d, r11d
  cmp r10d, 1
  ja .pt_find
  lea r9d, [r9 + r9*2]
  lea r8, [r8 + r9*4]
  movzx ecx, word [r8 + pt_e.last]
  cmp edx, ecx                                    ; (past its last, or before the first's first:
  ja .pt_none                                     ; no effect here)
  movzx ecx, word [r8 + pt_e.first]
  sub edx, ecx
  jb .pt_none
  mov ecx, edx                                    ; (its place in the range)
  mov r9d, [r8 + pt_e.dest]
  test r9d, r9d
  jz .pt_hook
  add r9, rbp
  mov [r9 + rcx*4], eax
.pt_hook:
  mov r9d, [r8 + pt_e.hook]
  test r9d, r9d
  jz .pt_none
  AT_RVA r9, r8
  jmp r9
.pt_none:
  ret
.pt_8000:
  call ms_layout                                  ; (its samples)
.cimode:
  xor ecx, ecx
  test dword [p4184], 0x400
  setnz cl
  mov eax, [p8000]                                ; (bit 14 in anything but a GL RGB window, or a
  mov edx, eax                                    ; pixel buffer ...)
  and eax, P8000_CLIP
  or eax, [pb_n]
  mov [gl_win], eax
  and edx, 0x4000
  or eax, edx
  cmp eax, 0x4000
  sete al
  mov r8d, [psrc + 6*4]                           ; (... or one of X's: its colour mask, 0x800E,
  and r8d, 0xfff00300                             ; has B's low bits 9:8 and none of 31:20;
  cmp r8d, 0x300                                  ; raster.c ci_mode)
  setne r8b
  and al, r8b
  or cl, al
  mov [cimode], ecx
  jmp pmode
.pt_texf:
  mov dword [texf_rec], -1                        ; (the next such triangle sends them again)
  ret
.pt_tlut:
  mov dword [tlut_rec], -1                        ; (the next such triangle sends it again)
  ret
.pt_fog:
  mov dword [fog_rec], -1                         ; (the next fogged triangle sends it again)
  ret
.pt_row:
  bts dword [rowmask], ecx
  bts dword [rowfresh], ecx
  ret
.pt_msat:
  lea r8, [p4160]
.pt_ms:
  cmp [r8 + rcx*4], eax                           ; (a change: the next multisample primitive's
  je .pt_ms_same                                  ; DRAW_MSST record a new one, ms_ensure)
  mov [r8 + rcx*4], eax
  mov dword [msst_rec], -1
.pt_ms_same:
  ret
.pt_msm:
  lea r8, [p4180]
  jmp .pt_ms
.pt_rd0:
  mov dword [rd_raw], 0                           ; (snap_note)
  ret
.pt_418f:
  mov ecx, [p418f]                                ; (bit 1, alpha to one, is the DRAW_MSST record's:
  xor ecx, eax                                    ; ms_ensure makes a new one when it changes)
  test ecx, 2
  jz .p418f_ms
  mov dword [msst_rec], -1
.p418f_ms:
  mov [p418f], eax
  ret
.pt_7200:
  mov dword [p7200w], 1
  ret
.pt_tab0:
  mov dword [td_ok], 0                            ; (a new decode: tab_dec)
  test ecx, ecx
  jz pmode                                        ; (its first entry: the plane mode)
  cmp ecx, 0x3c                                   ; (0x807C: a multisample layout's reads)
  je pmode
  cmp ecx, 0x3f
  jne .tab0_out
  mov dword [p807f_set], 1                        ; (0x807F: pmode's dbuf)
  jmp pmode
.tab0_out:
  ret
.pt_8005:
  mov dword [td_ok], 0                            ; (a new decode: tab_dec)
  mov dword [rd_raw], 1                           ; (snap_note)
  call pb_layout                                  ; (a pixel buffer's: a window's)
  call ms_layout                                  ; (a multisample layout: its bank, the tags)
  jmp .cimode
.pt_8001:                                         ; the pixel size (imp_size; 0x60 isn't sent, and
  shr eax, 5                                      ; is taken as large: raster.c imp_sz)
  and eax, 3
  cmp eax, 2
  jbe .pt_sz
  mov eax, 2
.pt_sz:
  mov [imp_d], eax
  lea ecx, [rax + 4]
  mov [imp_bsh], ecx                              ; (4 + the size)
  mov edx, 1
  shl edx, cl
  dec edx
  mov [imp_wm], edx                               ; ((16 << the size) - 1)
  mov dword [td_ok], 0                            ; (a new decode: tab_dec)
  ret
.pt_src:
  mov dword [td_ok], 0                            ; (a new decode: tab_dec)
  cmp ecx, 6                                      ; (0x800E, the colour mask, tells X's RGB windows:
  je .cimode                                      ; .cimode)
  cmp ecx, 7                                      ; (0x800F, the overlay's mask: pmode's planes)
  je pmode
  ret
.texstart:                                        ; 0x05: a texture download starts (raster.c): it
  mov dword [xx_mode], 0                          ; goes to texture memory, in the bank of 0x3010
  mov dword [tex_mode], 1                         ; (0x600000 | bank << 20 | offset, in units of 2
  mov eax, [p3010]                                ; words), at the 0x05 word's bits 31:12 in 2-word
  mov ecx, eax                                    ; units from the bank's start (INFERRED 2026-11-27,
  and ecx, 0xe00000                               ; raster.c's header: the same as 0x3010's offset,
  cmp ecx, 0x600000                               ; or a copy's chunk's place; not added to it).
  jne .ts_late                                    ; With 0x3010 naming no download, a chunk sent
  mov [tex_dl], eax                               ; after its download's close: where the last
  cmp dword [tc_on], 0                            ; download went (raster.c's header, R.dl3010)
  je .ts_cur
  cmp dword [p4196], 1                            ; after a texture copy, whose read's mode is over (its
  je .ts_cur                                      ; last chunk was sent): a download of its own, so the
  sub rsp, 40                                     ; copy is done (raster.c)
  call tc_end
  add rsp, 40
  mov eax, [tex_dl]
  jmp .ts_cur
.ts_late:
  mov ecx, [tex_dl]
  test ecx, ecx
  cmovnz eax, ecx
.ts_cur:
  mov [tex_cur], eax
  inc dword [tex_gen]
  mov ecx, eax
  and ecx, 0xe00000
  mov edx, [g_recfg + recfg.twords]               ; (elsewhere: its words are dropped)
  cmp ecx, 0x600000
  jne .ts_pos
  mov edx, eax
  and edx, 0xfffff
  add edx, edx
  xor r8d, r8d
  test eax, 1 << 20
  jz .ts_bank
  mov r8d, [g_recfg + recfg.tbank]               ; r8d = the bank's first word
  add edx, r8d
.ts_bank:
  mov [tc_base], edx                              ; (0x3010's place: a copy's texels count from it)
  mov edx, [rword + 5*8]
  shr edx, 12                                     ; the word's bits 31:12,
  add edx, edx                                    ; in words,
  add edx, r8d                                    ; from the bank's start
  mov ecx, [g_recfg + recfg.twords]
  cmp edx, ecx
  cmova edx, ecx
.ts_pos:
  mov [tex_pos], edx
  mov dword [tex_load], 0
  cmp eax, 0x600000
  jne .ts_out
  mov dword [tex_wn], 0
.ts_out:
  ret
.ldend:                                           ; 0x48 in a download: its last chunk came early, this
  cmp dword [tex_mode], 0                         ; takes it back (raster.c's header): count % 32 words,
  je .other                                       ; 32 if none, no more than there are
  mov eax, [tex_load]
  mov ecx, eax
  and ecx, 31
  jnz .le_back
  mov ecx, 32
.le_back:
  cmp ecx, eax
  cmova ecx, eax
  sub [tex_load], ecx
  mov eax, [tex_pos]
  cmp eax, [g_recfg + recfg.twords]
  jae .ts_out
  sub [tex_pos], ecx
  ret
.ldata:                                           ; Load Data: a download's next word, or a pixel
  cmp dword [xx_mode], 0
  jne xyx_group                                   ; (an XY_X's next 10 pixels)
  cmp dword [tex_mode], 0
  je .pixel
  inc dword [tex_gen]
  inc dword [tex_load]
  cmp dword [tex_cur], 0x600000
  jne .ld_pos
  mov eax, [tex_load]                             ; (the most it reached: 0x48 takes back a copy)
  cmp eax, [tex_wn]
  jbe .ld_pos
  mov [tex_wn], eax
.ld_pos:
  mov eax, [tex_pos]
  cmp eax, [g_recfg + recfg.twords]
  jae .ts_out
  mov rcx, [g_texw_ptr]
  mov [rcx + rax*4], edx
  inc dword [tex_pos]
  cmp dword [tc_on], 0                            ; a texture copy's word: maybe the GPU's (tc_word;
  jne tc_word                                     ; eax = its place, edx = the word)
  mov ecx, eax                                    ; any other is the CPU's: tex_own's bit clear
  shr eax, 5
  and ecx, 31
  mov r8, [tex_own_ptr]
  btr [r8 + rax*4], ecx
  ret
.fill:                                            ; (eax = the value: 0 the rectangle, 4 whole
  cmp dword [tc_on], 0                            ; blocks, 0xC a readback - GUESS, raster.c; any of
  je .fill_tc                                     ; them ends a texture copy: tc_end)
  push rax
  sub rsp, 32
  call tc_end
  add rsp, 32
  pop rax
.fill_tc:
  test eax, 8
  jnz .read
  test eax, eax                                   ; op 0 under ge.u's in-place program, a
  jnz .fill_prog                                  ; copy onto itself (inplace), whose first pair
  mov edx, [p8040]                                ; reads a stored pixel with nothing to combine:
  not edx                                         ; B = 001b, A a factor's xx0C or a register
  mov ecx, edx                                    ; load's 8000 / 4000 (raster.c fill)
  and ecx, 0xfff0
  cmp ecx, 0x0010
  jne .fill_prog
  shr edx, 16
  cmp dl, 0x0c
  je inplace
  cmp edx, 0x8000
  je inplace
  cmp edx, 0x4000
  je inplace
.fill_prog:
  cmp dword [msn], 0                              ; a multisample layout's fill: its samples' words
  je .fill_1                                      ; too (raster.c ms_fill, before imp_size), but for
  call tab_dec                                    ; the accumulation buffer's clear
  cmp dword [td_a24], 0
  je ms_fill
  jmp .fill_prog0
.fill_1:
  cmp dword [imp_d], 0                            ; medium or large pixels: the fill on the table with
  jne .fill_sized                                 ; the words it can't hold dropped (imp_size)
.fill_prog0:
  call tab_dec                                    ; (the table decoded: td_fill)
  cmp dword [td_wr], 0                            ; a program none of whose entries writes: nothing
  je .fill_none                                   ; drawn (raster.c fill: glDrawBuffer(NONE)'s copy
  mov [fill_op], eax                              ; onto itself, 0x8040 = ~0x8000 alone)
  test eax, 4
  jz .fill_go
  mov ecx, [px0]                                  ; 4: the blocks from x0 to the table's largest
  and ecx, 0x1fff                                 ; (td_mx), wrapping round the screen (blk_span)
  call raster_unx                                 ; eax = x0
  mov r10d, eax
  mov ecx, [td_mx]
  call blk_span                                   ; eax = the first piece's last pixel, edx = the
  sub eax, r10d                                   ; second's, or -1
  mov [tab_end], eax
  test edx, edx
  js .tab_go
  mov [tab_wrap], edx                             ; the second piece's last pixel
  sub rsp, 8
  call .tab_go                                    ; the first piece
  add rsp, 8
  mov eax, [tab_wrap]
  mov [tab_end], eax
  mov dword [tab_from0], 1                        ; the second, from x = 0
.tab_go:
  cmp dword [fsten], 2                            ; (the stencil alone: a fill of no colour)
  je .fill_sten
  mov r9d, [tab_c]
  or r9d, [fcmask]
  test r9d, r9d
  jnz .fill_go
  cmp dword [fpw], 0                              ; no colour planes: the plane words alone, the
  je .fill_none                                   ; blocks whole (raster.c fill_planes: toolchest's
  mov dword [fill_a], 3                           ; menus, op 0 at their edges, op 4 between); none:
  jmp .fill_new                                   ; nothing
.fill_sten:                                       ; (the stencil alone, fsten 2)
  mov dword [fill_a], 0
  jmp .fill_new
.fill_go:
  mov dword [fill_a], 0
  test dword [fill_op], 4
  jnz .fill_new
  cmp dword [fponly], 0                           ; op 0 writing the plane words alone (fponly:
  je .fill_new                                    ; X's window-ID and clip-ID fills, 4Dwm's menu
  mov dword [fill_a], 3                           ; unmapped)
.fill_new:
  call new_entry
  mov r9, rax
  mov dword [r9 + draw_t.type], DRAW_FILL
  ; an accumulation buffer's clear (raster.c fill, acc24_clear): [8] = 32 | 2, the value in
  ; [11..13], nothing else written (no colour, depth, stencil or window IDs)
  cmp dword [td_a24], 0
  je .fa24_none
  mov dword [r9 + FILL_ZF*4], 32 | 2
  mov eax, [a24_u]
  mov [r9 + 11*4], eax
  mov eax, [a24_u + 4]
  mov [r9 + 12*4], eax
  mov eax, [a24_u + 8]
  mov [r9 + 13*4], eax
  jmp .fz_ns
.fa24_none:
  ; the stencil (raster.c fill): [8] bit 3, [10] = the value | the mask << 8; written alone, no
  ; colour, depth or window IDs
  mov eax, [fsten]
  test eax, eax
  jz .fs_none
  mov ecx, [fsrc]
  FIELD edx, ecx, 12, 0xff
  shr ecx, 16
  and ecx, 0xff00
  or ecx, edx
  mov [r9 + FILL_S*4], ecx
  cmp eax, 2
  jne .fs_none
  mov dword [r9 + FILL_ZF*4], 2 | 8
  jmp .fz_none
.fs_none:
  ; the plane words 0-3 (fpw, fpmv; raster.c plane_fill): [8] bit 6 and each word's M |
  ; V << 16 in [20..23]; alone (fill_a 3), bit 1 too: no colour.  They are X's window-ID fills (word
  ; 0, M 0xF8, the ID in 0x8009 bits 27:23), clip-ID fills (word 1, 0xFC), overlay display ID and
  ; underlay fills, ge.u's overlay and underlay clears, and the writes of every word (the PROM's and
  ; X's first clears, 0); until 2026-12-06 the first two were matched alone ([18] bits 8 and 9) and
  ; every fill of words 0-3 but the clip IDs' cleared the popup planes (GUESS)
  cmp dword [fpw], 0
  je .fpw_none
  or dword [r9 + FILL_ZF*4], 64
  mov eax, [fpmv]
  mov [r9 + 20*4], eax
  mov eax, [fpmv + 4]
  mov [r9 + 21*4], eax
  mov eax, [fpmv + 8]
  mov [r9 + 22*4], eax
  mov eax, [fpmv + 12]
  mov [r9 + 23*4], eax
  cmp dword [fill_a], 3
  jne .fpw_none
  or dword [r9 + FILL_ZF*4], 2
.fpw_none:
  ; the colour buffers the table writes (raster.c fill): a write of word 0 (every word: the PROM's
  ; and X's first clears) both buffers; words 7-9 buffer 1, with 4-6 too both (skyfly's first clear
  ; of its full-screen window, words 4-9: its margin is never drawn again, so in one buffer only the
  ; covered windows' old pixels showed every other swap); else buffer 0
  mov rax, [fwords]                               ; (the stencil's word not among them: raster.c)
  xor ecx, ecx                                    ; buf
  push rax
  call fz_alone                                   ; (the depth alone)
  test eax, eax
  pop rax
  jnz .fw_set
  test eax, 1
  jz .fw_part
  mov ecx, 2
  jmp .fw_set
.fw_part:
  mov r11d, eax                                   ; (words 7-9 are buffer 1's only below the
  mov r10d, [p8005]                               ; depth's first word, d = 0x8005 bits 5:0:
  and r10d, 63                                    ; ogl's colour-index window has d = 7, its
  cmp r10d, 4                                     ; clears' words 7 and 8 its depth, and no
  jb .fw_cw                                       ; buffer 1: raster.c fill)
  cmp r10d, 10
  jae .fw_cw
  mov ecx, r10d
  mov r11d, 1
  shl r11d, cl
  dec r11d
  and r11d, eax
  xor ecx, ecx
.fw_cw:
  test r11d, 0x380
  jz .fw_set
  mov ecx, 1
  test r11d, 0x70
  jz .fw_set
  mov ecx, 2                                      ; (both)
.fw_set:
  mov eax, [fcmask]                               ; (a masked colour write: its words' buffers,
  test eax, eax                                   ; 4-6 buffer 0, 7-9 buffer 1)
  jz .fw_buf
  xor ecx, ecx
  test eax, 0x380
  jz .fw_buf
  mov ecx, 1
  test eax, 0x70
  jz .fw_buf
  mov ecx, 2
.fw_buf:
  mov [r9 + draw_t.buf], ecx
  ; the accumulation buffer (raster.c fill: R.facc): a word between the colour buffers' end (10)
  ; and the depth's first (d = 0x8005 bits 5:0, past 10; past word 15 too with medium and large
  ; pixels, since 2026-12-07) -> [8] bit 4, set to the colour; and bit 1, no colour, when the
  ; table writes no colour word (4-9) or word 0 (GUESS: two colour buffers, as every program with
  ; an accumulation buffer so far); none in a multisample layout, whose words there are its
  ; samples' (0x8005 bits 11:6 below d: raster.c layout_ms)
  cmp dword [fill_a], 3
  je .fz_none
  mov ecx, [p8005]
  mov edx, ecx
  and ecx, 63
  cmp ecx, 10
  jbe .fa_none
  shr edx, 6
  and edx, 63
  cmp edx, ecx
  jb .fa_none
  mov eax, 1
  shl rax, cl
  dec rax
  and rax, ~0x3ff
  test [fwords], rax
  jz .fa_none
  or dword [r9 + FILL_ZF*4], 16
  test dword [fwords], 0x3f1
  jnz .fa_none
  cmp dword [fcmask], 0                           ; (or a masked colour write)
  jne .fa_none
  or dword [r9 + FILL_ZF*4], 2
.fa_none:
  ; the depth (raster.c fill): words d / d + 1 from their source registers, the depth's bits 31:24 =
  ; [31:24], 23:16 = [19:12], 15:8 = [7:0] of word 10's and 7:0 = [27:20] of word 11's (czclear,
  ; measured); a table with no colour word (4-9) or word 0 writes the depth only.  fz10 / fz11 take
  ; the decode's values of the words the table writes; one it doesn't write keeps an earlier fill's
  ; (as before the decode), in bytes of the record that raster.comp's zset ignores
  mov eax, [td_z]
  test eax, 1
  jz .fz10
  mov ecx, [td_fz10]
  mov [fz10], ecx
.fz10:
  test eax, 4
  jz .fz11
  mov ecx, [td_fz11]
  mov [fz11], ecx
.fz11:
  test eax, eax
  jz .fz_none
  mov r11d, eax
  cmp dword [fcmask], 0                           ; (a masked colour write: colour too)
  jne .fz_col
  call fz_alone
  test eax, eax
  jnz .fz_only
  test dword [fwords], 0x3f1
  jnz .fz_col
.fz_only:
  or r11d, 2
.fz_col:
  or [r9 + FILL_ZF*4], r11d
  mov eax, [fz10]
  mov ecx, eax
  and ecx, 0xff000000
  FIELD edx, eax, 12, 0xff
  shl edx, 16
  or ecx, edx
  movzx edx, al
  shl edx, 8
  or ecx, edx
  FIELD edx, [fz11], 20, 0xff
  or ecx, edx
  mov [r9 + FILL_Z*4], ecx
.fz_none:
  cmp dword [fsten], 1                            ; (the stencil with the other words)
  jne .fz_ns
  or dword [r9 + FILL_ZF*4], 8
.fz_ns:
  test dword [fill_op], 4
  jz .fill_rect
  mov ecx, [px0]                                  ; 4: from x0 (bits 12:0) over the table's
  and ecx, 0x1fff                                 ; blocks, to the scissor's right edge at most
  call raster_unx
  cmp dword [tab_from0], 0                        ; (or from 0: a wrapped fill's second piece)
  je .fill_x0
  xor eax, eax
  mov [tab_from0], eax
.fill_x0:
  mov [r9 + draw_t.x0], eax
  add eax, [tab_end]
  mov r10d, eax                                   ; (raster_unx keeps r10)
  cmp dword [fill_a], 3                           ; (the plane words alone: the blocks whole;
  jne .fill_clip                                  ; the scissor is often the last window drawn in)
  mov [r9 + draw_t.x1], eax
  jmp .fill_y
.fill_clip:
  FIELD ecx, [rword + 0x4d*8], 12, 0xfff
  call raster_unx
  cmp r10d, eax
  cmovl eax, r10d
  mov [r9 + draw_t.x1], eax
  jmp .fill_y
.fill_rect:
  mov ecx, [px0]
  call raster_unx
  mov [r9 + draw_t.x0], eax
  mov ecx, [px1]
  call raster_unx
  mov [r9 + draw_t.x1], eax
.fill_y:
  mov eax, [py0]
  mov [r9 + draw_t.y0], eax
  mov eax, [py1]
  mov [r9 + draw_t.y1], eax
  cmp dword [gl_win], 0
  jne .fill_rgb
  test dword [p8000], 7 << 21
  jnz .fill_prom
  cmp dword [ci_a], 2
  jne .fill_rgba
.fill_prom:
  mov ecx, [psrc + 4*4]                           ; R = 800C[27:24] << 8 | 800C[19:16] << 4
  FIELD eax, ecx, 24, 15
  shl eax, 8
  shr ecx, 16
  and ecx, 15
  shl ecx, 4
  or eax, ecx
  mov [r9 + draw_t.r], eax
  FIELD eax, [psrc + 2*4], 12, 0xff               ; G = 800A[19:12] << 4
  shl eax, 4
  mov [r9 + draw_t.g], eax
  FIELD eax, [psrc], 12, 15                       ; B = 8008[15:12] << 8 | 800A[31:28] << 4
  shl eax, 8
  mov ecx, [psrc + 2*4]
  shr ecx, 28
  shl ecx, 4
  or eax, ecx
  mov [r9 + draw_t.b], eax
  call fill_alpha
  jmp .fill_ci
.fill_rgba:                                       ; (SGI's fast-clear streams: RGBA, 12 bits each)
  mov eax, [psrc]
  mov ecx, eax
  shr ecx, 20
  mov [r9 + draw_t.r], ecx                        ; R = 8008[31:20]
  FIELD ecx, eax, 8, 0xfff
  mov [r9 + draw_t.g], ecx                        ; G = 8008[19:8]
  movzx eax, al
  shl eax, 4
  mov ecx, [psrc + 1*4]
  shr ecx, 28
  or eax, ecx
  mov [r9 + draw_t.b], eax                        ; B = 8008[7:0] << 4 | 8009[31:28]
  FIELD eax, [psrc + 1*4], 16, 0xfff              ; A = 8009[27:16] (the streams' "rgba 12 bits
                                                  ; each"), [17] bits 15:4 (raster.c fill)
  shl eax, 4
  mov [r9 + draw_t.a], eax
  jmp .fill_ci
.fill_rgb:                                        ; (GL's RGB window, ge.u's packing)
  mov ecx, [psrc + 2*4]                           ; R = 800A[27:24] << 8 | 800A[19:12]
  FIELD eax, ecx, 16, 0xf00
  shr ecx, 12
  movzx ecx, cl
  or eax, ecx
  mov [r9 + draw_t.r], eax
  FIELD eax, [psrc + 1*4], 16, 0xff0              ; G = 8009[27:20] << 4 | 800A[31:28]
  mov ecx, [psrc + 2*4]
  shr ecx, 28
  or eax, ecx
  mov [r9 + draw_t.g], eax
  mov eax, [psrc]                                 ; B = 8008[15:12] << 8 | 8008[7:0]
  mov ecx, eax
  shr eax, 4
  and eax, 0xf00
  movzx ecx, cl
  or eax, ecx
  mov [r9 + draw_t.b], eax
  call fill_alpha
.fill_ci:
  cmp dword [fcmask], 0                           ; a masked colour write (fcmask): its
  je .fill_cin                                    ; buffer's value and mask, buffer 0's first
  xor edx, edx
  test dword [fcmask], 0x70
  jnz .fm_buf
  mov edx, 8
.fm_buf:
  lea rcx, [fm_v]
  mov rax, [rcx + rdx]
  mov ecx, eax
  and ecx, 0xfff
  mov [r9 + draw_t.r], ecx                        ; R = bits 11:0
  mov rcx, rax
  shr rcx, 12
  and ecx, 0xfff
  mov [r9 + draw_t.g], ecx                        ; G = 23:12
  mov rcx, rax
  shr rcx, 36 - 4
  and ecx, 0xfff0
  mov [r9 + draw_t.a], ecx                        ; A = 47:36, [17] bits 15:4 (raster.c fill)
  shr rax, 24
  and eax, 0xfff
  mov [r9 + draw_t.b], eax                        ; B = 35:24
  lea rcx, [fm_m]
  mov rax, [rcx + rdx]
  mov ecx, eax
  and ecx, 0xfff
  mov r8, rax
  shr r8, 12
  and r8d, 0xfff
  shl r8d, 16
  or ecx, r8d
  or ecx, 0x80000000
  mov [r9 + draw_t.cmask_rg], ecx                 ; [25] = on | R | G << 16, [26] = B | A << 16:
  mov r8, rax                                     ; a Tri's
  shr r8, 36
  and r8d, 0xfff
  shl r8d, 16
  shr rax, 24
  and eax, 0xfff
  or eax, r8d
  mov [r9 + draw_t.cmask_b], eax
.fill_cin:
  cmp dword [fill_a], 3                           ; (the plane words alone: no colour)
  je .fill_none
  cmp dword [ci_a], 2                             ; (a plane draw's state: its planes, the colour's
  je .fill_pla                                    ; R or index, raster.c put)
  cmp dword [cimode], 0
  je .fill_none
.fill_pla:
  and dword [r9 + draw_t.r], 0xfff                ; a colour index (12 bits)
  push rcx
  mov ecx, [pl_a]
  mov [r9 + draw_t.a], ecx
  pop rcx
.fill_none:
  ret
.fill_sized:                                      ; (eax = the op; rsp as at raster_word's entry,
  push rax                                        ; so .fill_prog0 runs as it would from there)
  call imp_size
  pop rax
  sub rsp, 8
  call .fill_prog0
  add rsp, 8
  jmp imp_unsize
.read:                                            ; 0xC: a read; with 0x4196 = 1 for the CP
  cmp dword [p4196], 1
  jne .fill_none
  push rbx
  push rsi
  push rdi
  push r12
  sub rsp, 56
  mov ecx, [px0]
  mov edx, [px1]
  mov r8d, eax                                    ; (the value: which way)
  call raster_rdx
  mov esi, eax                                    ; x0
  mov edi, edx                                    ; x1
  mov ebx, [py0]                                  ; y0, y1: the 25-bit fields, signed (INFERRED,
  shl ebx, 7                                      ; raster.c fill: GL's reads set them with
  sar ebx, 7                                      ; conversion 0x15, and bits 31:25 keep what the
  mov r12d, [py1]                                 ; GEF register held, which isn't the model's:
  shl r12d, 7                                     ; gfx/pipe.asm pipe_out).  Rows below the screen
  sar r12d, 7                                     ; are negative: newtoy's reads start at -1,
                                                  ; 0x1FFFFFF, and bits 24:12 of every read's y in
                                                  ; its trace are bit 11's sign (docs/re-raster.md
                                                  ; "The readback path"; before 2026-12-01 bits
                                                  ; 11:0, unsigned: 0xFFF to 404 went downwards)
  mov ecx, [rprog]
  not ecx
  and ecx, 15
  call rd_place                                   ; whose pixels
  mov [tc_rbuf], eax
  mov ecx, [p8005]                                ; what it returns: references (the colour), or
  mov edx, [rprog]                                ; the depth's or the stencil's values
  call raster_read_kind                           ; (raster_read_entry)
  mov [g_rd_kind], eax
  movzx ecx, byte [tc_rbuf + 1]
  call draw_to
  call new_entry                                  ; the pixels as they are now
  dec dword [g_draw_seq]                          ; (a Snap draws nothing)
  mov dword [rax + draw_t.type], DRAW_SNAP
  movzx ecx, byte [tc_rbuf]
  mov [rax + draw_t.buf], ecx
  mov ecx, esi                                    ; (x0 > x1 or y0 > y1: read leftwards or
  mov edx, edi                                    ; downwards, the CP's business; the snap
  cmp ecx, edx                                    ; takes the same pixels; both signed)
  jle .read_xo
  xchg ecx, edx
.read_xo:
  mov [rax + draw_t.x0], ecx
  mov [rax + draw_t.x1], edx
  mov ecx, ebx
  mov edx, r12d
  cmp ecx, edx
  jle .read_yo
  xchg ecx, edx
.read_yo:
  mov [rax + draw_t.y0], ecx
  mov [rax + draw_t.y1], edx
  call snap_note                                   ; (for a host read's pixels)
  mov dword [tc_on], 1                            ; a download now is a texture copy of this
  xor ecx, ecx                                    ; read (tc_word), of the depth when that is one
  cmp dword [g_rd_kind], RK_DEPTH                 ; of its program's banks (raster.c tex_copy), as
  jne .read_z                                     ; in IRIS GL: OpenGL has no such copy, and the
  mov ecx, [rprog]                                ; words that follow its reads aren't one's
  not ecx
  and ecx, 3
.read_z:
  mov [tc_zread], ecx
  mov ecx, [rax + draw_t.x0]                      ; (the rectangle as ordered)
  mov [tc_sx0], ecx
  mov ecx, [rax + draw_t.x1]
  mov [tc_sx1], ecx
  mov ecx, [rax + draw_t.y0]
  mov [tc_sy0], ecx
  mov ecx, [rax + draw_t.y1]
  mov [tc_sy1], ecx
  mov dword [tc_x0], TC_X0_UNSET
  xor ecx, ecx                                    ; what GE 0 told of the copy that sent this read
  xchg ecx, [tc_pkind]                            ; (tc_pseudo; 0: none told)
  mov [tc_kind], ecx
  mov ecx, [tc_porg]
  mov [tc_org], ecx
  mov ecx, [tc_pfin]
  mov [tc_fin], ecx
  call tc_shape
  call draw_own
  mov rax, [g_raster_readback]
  test rax, rax
  jz .read_out
  mov ecx, [g_rd_kind]
  mov [rsp + 32], ecx                             ; (its kind, and g_draw_seq at its Snap, for
  mov ecx, [snap_seq]                             ; raster_read_entry)
  mov [rsp + 40], ecx
  mov ecx, esi
  mov edx, edi
  mov r8d, ebx
  mov r9d, r12d
  call rax
.read_out:
  add rsp, 56
  pop r12
  pop rdi
  pop rsi
  pop rbx
  ret

.xyx:                                             ; XY_X: y (43:34; 44:34 on a screen over 1024
                                                  ; rows high, GUESS) | x1 (25:13) | x0 (12:0)
  mov dword [tex_mode], 0                         ; (xyx_group has the semantics)
  mov dword [xx_mode], 1
  cmp dword [img_left], 0
  je .xyx_new
  push rdx
  call img_flush                                  ; (a leftward image span cut short, as .image)
  pop rdx
.xyx_new:
  mov rax, rdx
  shr rax, 34
  and eax, [g_recfg + recfg.rowm]
  mov [xx_y], eax
  mov ecx, edx
  shr edx, 13
  call img_span
  mov [xx_x], eax
  mov [xx_x0], eax
  mov [xx_x1], edx
  ret
.image:                                           ; XY_Image: y (47:34) | x1 (25:13) | x0 (12:0)
  mov dword [tex_mode], 0
  mov dword [xx_mode], 0
  cmp dword [img_left], 0
  je .img_new
  push rdx
  call img_flush                                  ; (the last span, cut short)
  pop rdx
.img_new:
  mov rax, rdx
  shl rax, 16
  sar rax, 16 + 34
  lea ecx, [rax - 4096]                           ; (ge.u's + 4096, a whole wrap: a row below the
  cmp eax, 2048                                   ; screen comes as 4095, 4094 ..., and its zoomed
  cmovge eax, ecx                                 ; rows can reach row 0: raster.c)
  mov [img_y], eax
  mov ecx, edx
  shr edx, 13
  call img_span
  mov [img_x], eax
  mov [img_x1], edx
  cmp eax, edx                                    ; x0 > x1: leftwards, down to x1 + 1 (a window
  jle .img_rows                                   ; moved right over itself: raster.c), else
  inc eax                                         ; rightwards up to x1 - 1 (.pixel); wholly left
  jle .img_rows                                   ; of the screen, x0 < 0, it draws nothing (taken
  mov [img_left], eax                             ; as a rightward span's, its words from x1 on)
.img_rows:
  mov rax, [rword + 0x0f*8]                       ; the vertical zoom (raster.c: reg 0x0F bits
  shl rax, 30                                     ; 33:19, signed: the rows each pixel fills from
  sar rax, 30 + 19                                ; y, downwards when negative; 0 = 1), clamped
  mov ecx, 1                                      ; to +-the screen's (as bin.comp and raster.comp
  test eax, eax                                   ; do)
  cmovz eax, ecx
  mov ecx, [g_recfg + recfg.h]
  cmp eax, ecx
  cmovg eax, ecx
  neg ecx
  cmp eax, ecx
  cmovl eax, ecx
  mov [img_rows], eax
  mov ecx, [rword + 0x4d*8]                       ; the scissor clips it too (raster.c: System
  and ecx, 0xfff                                  ; Manager's logo comes first under a fresh
  call raster_unx                                 ; 0..0 x 0..0): its columns in image_pixel, here
  mov [img_cx0], eax                              ; its rows, the record having only y and how many
  FIELD ecx, [rword + 0x4d*8], 12, 0xfff
  call raster_unx
  mov [img_cx1], eax
  mov eax, [rword + 0x45*8]
  FIELD ecx, eax, 11, 0x7ff                       ; ecx = the lowest row
  and eax, 0x7ff                                  ; eax = the highest
  mov r8d, [img_y]
  mov r9d, [img_rows]
  test r9d, r9d
  js .ic_down
  lea r10d, [r8 + r9 - 1]                         ; upwards: y .. y + rows - 1
  cmp r8d, ecx
  cmovl r8d, ecx
  cmp r10d, eax
  cmovg r10d, eax
  sub r10d, r8d
  js .ic_none
  inc r10d
  mov [img_y], r8d
  mov [img_rows], r10d
  jmp .ic_done
.ic_down:                                         ; downwards: y .. y + rows + 1 (rows < 0)
  lea r10d, [r8 + r9 + 1]
  cmp r8d, eax
  cmovg r8d, eax
  cmp r10d, ecx
  cmovl r10d, ecx
  mov r9d, r8d
  sub r9d, r10d
  js .ic_none
  inc r9d
  neg r9d
  mov [img_y], r8d
  mov [img_rows], r9d
  jmp .ic_done
.ic_none:
  mov dword [img_cx0], 1                          ; (no column will do)
  mov dword [img_cx1], 0
.ic_done:
  call img_state                                  ; (its fragment operations)
  mov dword [pix_idx], -1
  ret
.pixel:                                           ; Load Data: the span's next pixel
  mov eax, [img_x]
  cmp dword [img_left], 0
  jne .pix_left
  cmp eax, [img_x1]                               ; x1 isn't the span's: its word and any after
  jge .pix_done                                   ; it dropped (INFERRED 2026-12-15, raster.c)
  inc dword [img_x]
  jmp image_pixel
.pix_done:
  ret
.pix_left:                                        ; going leftwards: kept until the span is whole,
  cmp eax, [g_recfg + recfg.xmax]                 ; where it's on the screen
  ja .pl_off
  mov rcx, [img_buf_ptr]
  mov [rcx + rax*8], rdx
.pl_off:
  dec eax
  mov [img_x], eax
  cmp eax, [img_x1]
  jg .pix_done
  jmp img_flush

.other:                                           ; log once per register
  cmp dword [g_raster_verbose], 0
  je .done
  lea r10, [seen]
  bts [r10], ecx
  jc .done
  push rbx
  push rsi
  sub rsp, 40
  mov ebx, ecx
  mov rsi, rdx
  mov rcx, rsi
  shr rcx, 32
  LOG "raster: unknown Triangle Bus register ", HEX32 ebx, " word ", HEX32 rcx, HEX32 esi, NL
  add rsp, 40
  pop rsi
  pop rbx
.done:
  ret

; inplace(): op 0 under ge.u's in-place program, a copy onto itself (raster.c inplace, which gives
; the program; docs/re-raster.md "Copies onto themselves"): one Image record of kind IMAGE_SELF over
; the rectangle (gfx.inc) for each part of the program, a buffer written (ip_part), each pixel
; colour buffer s's own through the image engines' part of the fragment stage (img_state's stencil
; test; the part's own blending, logic op and merge) into w at the same place.  A source in another
; picture, a pixel buffer's or from one the window's, is kept by a Snap first.  The rectangle as the
; GEs send it, not cut to the scissor (an op-0 rectangle's rule, GUESS), its y signed as a read's
; (INFERRED for reads), cut to the screen.  Nothing in a plane draw's state (not seen).  Clobbers
; the volatile registers.
inplace:
  cmp dword [ci_a], 2
  je .out0
  push rbx
  push rsi
  push rdi
  push r12
  sub rsp, 40
  cmp dword [img_left], 0                         ; (a leftward image span still kept: drawn
  je .go                                          ; first, as .image does)
  call img_flush
.go:
  mov ecx, [px0]
  and ecx, 0x1fff
  call raster_unx
  mov esi, eax                                    ; x0
  mov ecx, [px1]
  and ecx, 0x1fff
  call raster_unx
  mov edi, eax                                    ; x1
  mov ebx, [py0]                                  ; y0, y1: signed 25-bit fields, as a read's
  shl ebx, 7
  sar ebx, 7
  mov r12d, [py1]
  shl r12d, 7
  sar r12d, 7
  cmp esi, edi                                    ; ordered (both signed)
  jle .xo
  xchg esi, edi
.xo:
  cmp ebx, r12d
  jle .yo
  xchg ebx, r12d
.yo:
  cmp edi, [g_recfg + recfg.xmax]                 ; cut to the screen
  jle .x1
  mov edi, [g_recfg + recfg.xmax]
.x1:
  test esi, esi
  jns .x0
  xor esi, esi
.x0:
  test ebx, ebx
  jns .y0
  xor ebx, ebx
.y0:
  cmp r12d, [g_recfg + recfg.ymax]
  jle .y1
  mov r12d, [g_recfg + recfg.ymax]
.y1:
  cmp esi, edi
  jg .out
  cmp ebx, r12d
  jg .out
  call img_state                                  ; (the stencil test: img_fs [0..1])
  mov dword [ip_k], 0
.part:
  call ip_part
  test eax, eax
  jz .out
  mov ecx, [ip_s]                                 ; s: a buffer of what is drawn into, or another
  cmp ecx, 1                                      ; bank
  jbe .own
  call rd_place
  movzx ecx, al
  mov [ip_s], ecx
  movzx ecx, ah
  cmp ecx, [pb_n]
  je .own
  call draw_to                                    ; (another picture's)
  call new_entry
  mov dword [rax + draw_t.type], DRAW_SNAP
  mov [rax + draw_t.x0], esi
  mov [rax + draw_t.y0], ebx
  mov [rax + draw_t.x1], edi
  mov [rax + draw_t.y1], r12d
  mov ecx, 2                                      ; the copy buffer's pixels
  xchg ecx, [ip_s]
  mov [rax + draw_t.buf], ecx
  call draw_own
.own:
  mov ecx, 1
  call new_entries                                ; the record alone, no data entries
  mov dword [rax + draw_t.type], DRAW_IMAGE
  mov [rax + 1*4], esi                            ; x0
  mov [rax + 2*4], ebx                            ; y0
  mov [rax + 3*4], edi                            ; x1
  mov dword [rax + 5*4], IMAGE_SELF
  mov ecx, [img_gen]
  mov [rax + 6*4], ecx
  lea ecx, [rdi + 1]
  sub ecx, esi
  mov [rax + 7*4], ecx                            ; n
  lea ecx, [r12 + 1]
  sub ecx, ebx
  mov [rax + 20*4], ecx                           ; the rows (at most the screen's, as rowsof)
  mov ecx, [ip_s]
  mov [rax + 21*4], ecx
  mov ecx, [ip_w]
  mov [rax + draw_t.buf], ecx
  lea rdx, [img_fs]                               ; the stencil test, as image_pixel's records
  mov ecx, [rdx + 0*4]
  mov [rax + 11*4], ecx
  mov ecx, [rdx + 1*4]
  mov [rax + 12*4], ecx
  mov ecx, [ip_lop]
  or [rax + 18*4], ecx                            ; (the logic op, beside the clip test)
  mov ecx, [ip_bm]
  test ecx, ecx
  jz .nobl
  mov [rax + 22*4], ecx
  mov ecx, [psrc + 5*4]                           ; the constant: R = 0x800D[27:16], G =
  FIELD edx, ecx, 16, 0xfff                       ; 0x800C[7:0]:0x800D[31:28], B = 0x800C[19:8],
                                                  ; A = 0x800C[31:20] (tab_blend)
  shr ecx, 28
  mov r8d, [psrc + 4*4]
  movzx r8d, r8b
  shl r8d, 4
  or ecx, r8d
  shl ecx, 16
  or ecx, edx
  mov [rax + 23*4], ecx
  mov ecx, [psrc + 4*4]
  FIELD edx, ecx, 8, 0xfff
  shr ecx, 20
  shl ecx, 16
  or ecx, edx
  mov [rax + 24*4], ecx
.nobl:
  cmp dword [ip_mg], 0
  je .part
  mov ecx, [psrc + 7*4]                           ; the colour mask (tab_blend): 0x800F's R,
  FIELD edx, ecx, 16, 0xfff                       ; G = 0x800E[7:0]:0x800F[31:28], 0x800E's B
                                                  ; and A
  mov r8d, [psrc + 6*4]
  movzx r8d, r8b
  shl r8d, 4
  shr ecx, 28
  or ecx, r8d
  shl ecx, 16
  or ecx, edx
  or ecx, 0x80000000
  mov [rax + 25*4], ecx
  FIELD ecx, [psrc + 6*4], 8, 0xfff
  mov edx, [psrc + 6*4]
  shr edx, 20
  shl edx, 16
  or ecx, edx
  mov [rax + 26*4], ecx
  jmp .part
.out:
  mov dword [pix_idx], -1                         ; (no pixel joins them)
  add rsp, 40
  pop r12
  pop rdi
  pop rsi
  pop rbx
.out0:
  ret

; ip_part() -> eax = 1 with the next part of the in-place program from word ip_k of 0x8040's table
; (raster.c ip_parts: a part ends at its write, B & 0x7e = 0x20), its source ip_s and its
; destination d (the banks of its operand pairs: a blend's sfactor pair reads s and its dfactor
; pair d, a logic op's first d and its second s, a plain copy's one pair s), the buffer written ip_w
; (with bit 2 where d isn't it, a FRONT_AND_BACK part's: a record's buf), its blending ip_bm
; (tab_blend's bmode form, 0 for none: RGB alone), its logic op ip_lop (lop_bits' form, 0 for none
; or COPY) and ip_mg (it merges under the colour mask); ip_k past it.  0 when there is none (past
; the last pair).  Clobbers rcx, rdx, r8-r11.
ip_part:
  push rbx
  push rsi
  push rdi
  push r12
  push r13
  sub rsp, 8
  mov r8d, -1                                     ; the first operand pair's buffer
  mov r9d, -1                                     ; and its A (the sfactor's)
  mov r10d, -1                                    ; the second's (the dfactor's) A
  xor r11d, r11d                                  ; and its B
  mov r12d, -1                                    ; the merge pair's B
  xor r13d, r13d                                  ; saturate
  mov ecx, [ip_k]
.next:
  cmp ecx, 64
  jae .none
  lea rax, [p8040]
  mov eax, [rax + rcx*4]
  not eax
  inc ecx
  mov ebx, eax
  shr ebx, 16                                     ; A
  movzx edx, ax                                   ; B
  mov esi, edx
  and esi, 0x7e
  cmp esi, 0x20
  je .write
  cmp ebx, 0x0f0c
  jne .nm
  mov r12d, edx                                   ; (the merge: its function)
  jmp .chk
.nm:
  mov esi, ebx
  movzx esi, sil
  cmp esi, 0x24
  jne .ns
  mov r13d, 1
  jmp .chk
.ns:
  cmp esi, 0x0c
  jne .chk
  mov esi, edx
  and esi, 0xfe0
  jnz .nsf
  cmp r9d, -1                                     ; B = 001b: the first operand, the sfactor's
  jne .chk
  mov r9d, ebx
  test edx, 0x10
  jz .chk
  mov r8d, edx
  and r8d, 15
  jmp .chk
.nsf:
  cmp esi, 0x180                                  ; 019b, 0F9b, 0E1b, 0E9b: the second, the
  je .df                                          ; dfactor's, the last of them
  cmp esi, 0xf80
  je .df
  mov esi, edx
  and esi, 0xf00
  cmp esi, 0xe00
  jne .chk
.df:
  mov r10d, ebx
  mov r11d, edx
.chk:
  test edx, 0x8000                                ; (the last pair)
  jz .next
.none:
  mov dword [ip_k], 64
  xor eax, eax
  jmp .ret
.write:
  mov [ip_k], ecx
  test edx, 0x8000
  jz .nl
  mov dword [ip_k], 64                            ; (the last: no part after it)
.nl:
  mov esi, edx
  and esi, 1
  mov [ip_w], esi                                 ; w
  FIELD esi, edx, 7, 31                           ; the function
  mov dword [ip_mg], 0
  cmp esi, 31
  jne .f
  mov dword [ip_mg], 1                            ; the merge: the function its pair names
  mov esi, 3
  cmp r12d, -1
  je .f
  FIELD esi, r12d, 7, 31
.f:
  mov eax, r8d                                    ; s: the first pair's (a plain copy's, a blend's)
  mov edx, -1                                     ; d: none
  cmp r10d, -1
  je .sd
  test r11d, 0x10
  jz .d2
  mov edx, r11d
  and edx, 15                                     ; d: the second pair's (a blend's)
.d2:
  cmp esi, 17
  je .sd
  cmp esi, 19
  je .sd
  xchg eax, edx                                   ; (a logic op's, min / max: the other way round)
.sd:
  cmp eax, -1
  jne .s1
  mov eax, [ip_w]                                 ; (no pair read: w)
.s1:
  mov [ip_s], eax
  cmp edx, -1
  je .d1
  cmp edx, [ip_w]
  je .d1
  or dword [ip_w], 4
.d1:
  mov dword [ip_bm], 0
  mov dword [ip_lop], 0
  cmp esi, 16
  jae .arith
  cmp esi, 3                                      ; (LO_SRC: none)
  je .done
  shl esi, 12
  add esi, 0x800
  mov [ip_lop], esi
  jmp .done
.arith:
  cmp dword [cimode], 0                           ; (RGB alone: img_state)
  jne .done
  mov edi, 3                                      ; BE_MIN
  cmp esi, 28
  je .eq
  mov edi, 4                                      ; BE_MAX
  cmp esi, 29
  je .eq
  mov edi, 1                                      ; BE_SUB
  cmp esi, 19
  je .eq
  xor edi, edi                                    ; BE_ADD
  cmp esi, 17
  jne .done                                       ; (another function: unblended)
  test r13d, r13d
  jnz .eq
  cmp r10d, -1
  je .eq
  mov eax, r11d                                   ; IRIS GL's BF_MIN / BF_MAX: the dfactor's B
  and eax, 0xf00
  cmp eax, 0xe00
  jne .eq
  mov edi, 3
  test r11d, 0x80
  jz .eq
  mov edi, 4
.eq:
  shl edi, 8
  mov eax, 10                                     ; sfactor: BF_SAT, BF_ONE without a pair
  test r13d, r13d
  jnz .sf
  mov eax, 1
  cmp r9d, -1
  je .sf
  mov ecx, r9d
  xor edx, edx
  call ip_factor
.sf:
  or edi, eax
  xor eax, eax                                    ; dfactor: BF_ZERO without a pair
  cmp r10d, -1
  je .dfo
  mov ecx, r10d
  mov edx, 1
  call ip_factor
.dfo:
  shl eax, 4
  or edi, eax
  or edi, 0x80000000
  mov [ip_bm], edi
.done:
  mov eax, 1
.ret:
  add rsp, 8
  pop r13
  pop r12
  pop rdi
  pop rsi
  pop rbx
  ret

; ip_factor(ecx = an in-place factor pair's A, edx = 1 on the destination's pair) -> eax = BF_*
; (raster.c ip_factor): use bits 13:12, operand 11:8 (6 none, 2 / 3 the pixel's own alpha / colour,
; 8 / 9 the source register's, 0xA / 0xB the destination register's, 0xC / 0xD the constant's).
; Clobbers ecx.
ip_factor:
  push rbx
  FIELD ebx, ecx, 12, 3                           ; the use
  xor eax, eax
  test ebx, ebx
  jz .out                                         ; (BF_ZERO)
  shr ecx, 8
  and ecx, 15                                     ; the operand
  cmp ecx, 6
  jne .op
  cmp ebx, 3                                      ; none: one minus it = BF_ONE, else BF_ZERO
  jne .out
  mov eax, 1
  jmp .out
.op:
  cmp ecx, 2
  jne .o3
  mov eax, 4                                      ; BF_SA on the source's pair
  test edx, edx
  jz .use
  mov eax, 6                                      ; BF_DA on the destination's
  jmp .use
.o3:
  cmp ecx, 3
  jne .o8
  mov eax, 2                                      ; BF_SC
  test edx, edx
  jz .use
  mov eax, 8                                      ; BF_DC
  jmp .use
.o8:
  mov eax, 4                                      ; 8 BF_SA
  cmp ecx, 8
  je .use
  mov eax, 2                                      ; 9 BF_SC
  cmp ecx, 9
  je .use
  mov eax, 6                                      ; 0xA BF_DA
  cmp ecx, 0xa
  je .use
  mov eax, 8                                      ; 0xB BF_DC
  cmp ecx, 0xb
  je .use
  mov eax, 13                                     ; 0xC BF_CA
  cmp ecx, 0xc
  je .use
  mov eax, 11                                     ; 0xD BF_CC
  cmp ecx, 0xd
  je .use
  mov eax, 1                                      ; (an operand never seen: BF_ONE)
  jmp .out
.use:
  cmp ebx, 3
  jne .out
  inc eax                                         ; (one minus it)
.out:
  pop rbx
  ret

; u32 raster_read_kind(u32 p8005 ecx, u32 prog edx) -> eax: what a read for the CP (0x4194 = 0xC,
; 0x4196 = 1) returns, by 0x8005 and the first word of the read's program (rprog; docs/re-raster.md
; "The readback path"): RK_DEPTH when the bank that the program names (rd_place) begins at the
; depth's first word (0x8005 bits 5:0).  IRIS GL's readsource(SRC_ZBUFFER), loadbanks' read source
; -1, and OpenGL on IRIX 5.3 name it so: bank 1 in a window of one buffer (0x4287, ...EE), 2 in one
; of two (0x434A, 0x428A, ...ED), 3 behind an accumulation buffer (0x440D, ...EC); OpenGL's reads from
; 6.2 on move the word that banks are counted from (bits 17:12) there, and read bank 0 (ge.u's
; sub_FFEAE640).  RK_STENCIL with that word there and bank 1 (sub_FFEAE7E8 and sub_FFEB12C8 clear the
; program's bit 0 for the stencil alone); else RK_REF, the colour, which the CP sends as references,
; and a raw read (0x8005 bits 11:0 clear: X's ReadDisplay).  CONFIRMED 2027-01-01 by injection into
; 5.3's and 6.2's ge.u, in each of those layouts, and by every read in the recorded traces; until
; then bank 1's was taken for colour buffer 1.  Clobbers rcx, rdx, r8.
raster_read_kind:
  xor eax, eax
  test ecx, 0xfff
  jz .out                                         ; (a raw read)
  FIELD r8d, ecx, 12, 63
  and ecx, 63
  sub ecx, r8d                                    ; the depth's words behind the first one
  not edx
  and edx, 3                                      ; (bank 8, the word that bits 11:6 name, is a
  lea r8d, [rdx + rdx*2]                          ; colour buffer's: as 0)
  cmp ecx, r8d
  je .depth
  test ecx, ecx
  jnz .out
  inc eax                                         ; (RK_STENCIL)
.depth:
  inc eax
.out:
  ret

; u64 raster_read_entry(u32 x ecx, i32 y edx, u32 *rd r8) -> rax: the 64-bit entry a depth or
; stencil read (raster_read_kind) gives the CP's stream for pixel (x, y) (gfx/cp.asm rb_take), rd
; the read as the CP queued it (cp_readback: x0, x1, y0, y1, kind, seq; y signed, either way round).
; RK_DEPTH: the depth D as D[31:20] << 52 | D[19:8] << 36 | D[7:0] << 24, the bits ge.u takes it
; from (CONFIRMED 2026-12-08 from IRIX 6.2's ge.u, the master's: OpenGL's depth stage, sub_FFEB6C68,
; makes D = (hi & 0xFFF00000) | (hi & 0xFFF0) << 4 | lo >> 24, and IRIS GL's read stage, 0xFFE60AD0,
; packs the same bits); RK_STENCIL: the stencil S << 40 (CONFIRMED by injection: the stencil read's
; stage takes bits 47:40); the entry's other bits 0 (GUESS: the GEs pass none of them on).  The
; pixels are the frame buffer's as the read found them: its depth band (vk_read_fb source 3) while
; nothing has been drawn since (g_draw_seq = seq), else the copy buffer, which the read's Snap (kind
; 6: snap_note) filled from the band then; the read's whole rectangle, clipped to the screen, at its
; first pixel, kept while rb holds it (g_rb_gen).  0 off the screen, and with no frame buffer
; (getest's vk_read_fb, but for GETEST_FAKEFB's made-up pixels).
raster_read_entry:
  push rbx
  push rsi
  push rdi
  sub rsp, 48
  mov ebx, ecx                                    ; x
  mov esi, edx                                    ; y
  mov rdi, r8                                     ; the read
  cmp dword [zr_ok], 0                            ; the last fetch serves it when it was this
  je .fetch                                       ; read's (the rectangle and seq: one with
  mov eax, [g_rb_gen]                             ; nothing drawn between takes the same pixels)
  cmp eax, [zr_gen]                               ; and rb still holds it
  jne .fetch
  mov eax, [rdi]
  cmp eax, [zr_key]
  jne .fetch
  mov eax, [rdi + 4]
  cmp eax, [zr_key + 4]
  jne .fetch
  mov eax, [rdi + 8]
  cmp eax, [zr_key + 8]
  jne .fetch
  mov eax, [rdi + 12]
  cmp eax, [zr_key + 12]
  jne .fetch
  mov eax, [rdi + 20]
  cmp eax, [zr_key + 16]
  je .have
.fetch:
  mov eax, [rdi]
  mov [zr_key], eax
  mov eax, [rdi + 4]
  mov [zr_key + 4], eax
  mov eax, [rdi + 8]
  mov [zr_key + 8], eax
  mov eax, [rdi + 12]
  mov [zr_key + 12], eax
  mov eax, [rdi + 20]
  mov [zr_key + 16], eax
  mov qword [zr_ptr], 0
  mov ecx, [rdi]                                  ; x0 <= x1 and y0 <= y1 (signed), clipped to the
  mov r8d, [rdi + 4]                              ; screen (snap_note's rule: vk_read_fb refuses
  cmp ecx, r8d                                    ; anything outside it)
  jle .xo
  xchg ecx, r8d
.xo:
  test r8d, r8d
  js .none                                        ; left of the screen
  cmp ecx, [g_recfg + recfg.xmax]
  jg .none                                        ; right of it
  xor eax, eax
  test ecx, ecx
  cmovs ecx, eax
  mov eax, [g_recfg + recfg.xmax]
  cmp r8d, eax
  cmovg r8d, eax
  mov edx, [rdi + 8]
  mov r9d, [rdi + 12]
  cmp edx, r9d
  jle .yo
  xchg edx, r9d
.yo:
  test r9d, r9d
  js .none                                        ; below it
  cmp edx, [g_recfg + recfg.ymax]
  jg .none                                        ; above it
  xor eax, eax
  test edx, edx
  cmovs edx, eax
  mov eax, [g_recfg + recfg.ymax]
  cmp r9d, eax
  cmovg r9d, eax
  mov [zr_x0], ecx
  mov [zr_x1], r8d
  mov [zr_y0], edx
  mov [zr_y1], r9d
  mov eax, 3                                      ; the depth band, or the Snap's copy of it
  mov r10d, 2
  mov r11d, [g_draw_seq]
  cmp r11d, [rdi + 20]
  cmovne eax, r10d
  mov [rsp + 32], eax
  call vk_read_fb
  mov [zr_ptr], rax
.none:
  mov eax, [g_rb_gen]
  mov [zr_gen], eax
  mov dword [zr_ok], 1
.have:
  xor eax, eax
  mov rdx, [zr_ptr]
  test rdx, rdx
  jz .out
  cmp ebx, [zr_x0]
  jb .out
  cmp ebx, [zr_x1]
  ja .out
  cmp esi, [zr_y0]
  jl .out
  cmp esi, [zr_y1]
  jg .out
  mov ecx, [zr_x1]
  sub ecx, [zr_x0]
  inc ecx                                         ; (a row's pixels)
  sub esi, [zr_y0]
  imul esi, ecx
  sub ebx, [zr_x0]
  add esi, ebx
  cmp dword [rdi + 16], RK_STENCIL
  je .stencil
  movzx eax, word [rdx + rsi*8]                   ; D: R bits 15:0, G 31:16
  movzx ecx, word [rdx + rsi*8 + 2]
  shl ecx, 16
  or eax, ecx
  mov ecx, eax                                    ; the high word D[31:20] << 20 | D[19:8] << 4,
  and ecx, 0xfff00000                             ; the low D[7:0] << 24
  FIELD edx, eax, 4, 0xfff0
  or ecx, edx
  shl eax, 24
  shl rcx, 32
  or rax, rcx
  jmp .out
.stencil:
  movzx eax, byte [rdx + rsi*8 + 4]               ; S: B's 8 bits
  shl rax, 40
.out:
  add rsp, 48
  pop rdi
  pop rsi
  pop rbx
  ret

; snap_note(rax = the read's DRAW_SNAP entry, x0 <= x1 and y0 <= y1 in it): its rectangle for
; raster_snap_pixel, clipped to the screen (the copy buffer's size: a copy of a region
; outside it is invalid in Vulkan, and an unclipped one hung the host, 2026-11-02).  x and y are
; signed: columns left of the screen and rows below it are dropped; snap_ok = 0 when nothing of it
; is on the screen, or when the read gives values (g_rd_kind: a depth or stencil read, whose Snap
; keeps the depth band for raster_read_entry).  Clobbers ecx, edx.
snap_note:
  mov dword [snap_ok], 0
  mov dword [snap_new], 1
  mov qword [snap_ptr], 0
  mov ecx, [rax + draw_t.buf]
  mov [snap_buf], ecx
  mov ecx, [g_draw_seq]
  mov [snap_seq], ecx
  cmp dword [g_rd_kind], RK_REF                   ; a depth or stencil read: its Snap keeps the
  je .ref                                         ; depth band's pixels (kind 6) for
  mov dword [rax + draw_t.a], 6                   ; raster_read_entry, and raster_snap_pixel has
  mov dword [snap_cb], 0                          ; none (snap_ok = 0: no reference names them)
  mov dword [snap_src], -1
  ret
.ref:
  mov ecx, [p8005]                                ; a raw read when 0x8005 bits 11:0 are clear
  FIELD edx, ecx, 12, 0x3f                        ; and it was written since 0x8004 / 0x4183:
                                                  ; ReadDisplay's (raster.c snap_fields: GetImage
                                                  ; writes one of them after it, and gets colours)
  test ecx, 0xfff
  mov ecx, -1
  cmovnz edx, ecx
  cmp dword [rd_raw], 0
  cmove edx, ecx
  mov [snap_src], edx
  xor ecx, ecx                                    ; the Snap's kind (gfx.inc Snap [17]): ReadDisplay's
  cmp edx, 0                                      ; word 0 or 2, the plane words (4); its other words,
  je .sk_pw                                       ; both buffers' pixels and the window ID (5); under
  cmp edx, 2                                      ; a plane draw's state, its planes' value (pl_a);
  je .sk_pw                                       ; else the pixel (0).  ReadDisplay's are read from
  test edx, edx                                   ; the frame buffer's bands while nothing has been
  js .sk_pl                                       ; drawn since (RD_SRC_RAW), else from the copy
  mov dword [rax + draw_t.a], 5                   ; buffer; a plane draw's from the copy buffer
  jmp .sk_cb                                      ; (snap_cb: raster_snap_pixel)
.sk_pw:
  mov dword [rax + draw_t.a], 4
  jmp .sk_cb
.sk_pl:
  cmp dword [ci_a], 2
  jne .sk_set
  mov ecx, [pl_a]
.sk_set:
  mov [rax + draw_t.a], ecx
.sk_cb:
  mov [snap_cb], ecx
  mov ecx, [rax + draw_t.x0]
  cmp ecx, [g_recfg + recfg.xmax]
  jg .out                                         ; starts right of the screen: nothing
  xor edx, edx
  test ecx, ecx
  cmovs ecx, edx                                  ; max(x0, 0): the columns left of it dropped
  mov [snap_x0], ecx
  mov ecx, [rax + draw_t.y0]
  cmp ecx, [g_recfg + recfg.ymax]
  jg .out                                         ; above it
  test ecx, ecx
  cmovs ecx, edx                                  ; max(y0, 0): the rows below the screen dropped
  mov [snap_y0], ecx
  mov ecx, [rax + draw_t.x1]
  test ecx, ecx
  js .out                                         ; wholly left of the screen
  mov edx, [g_recfg + recfg.xmax]
  cmp ecx, edx
  cmovg ecx, edx                                  ; min(x1, xmax)
  mov [snap_x1], ecx
  mov ecx, [rax + draw_t.y1]
  test ecx, ecx
  js .out                                         ; wholly below the screen
  mov edx, [g_recfg + recfg.ymax]
  cmp ecx, edx
  cmovg ecx, edx                                  ; min(y1, ymax)
  mov [snap_y1], ecx
  mov dword [snap_ok], 1                          ; (x0 <= x1, y0 <= y1 still: both within)
.out:
  ret

; u64 raster_snap_pixel(u32 x ecx, u32 y edx) -> rax: the pixel at (x, y) as the last read
; (0x4194 = 0xC) found it, as four 12-bit fields R | G << 12 | B << 24 | A << 36, for a host
; read's references (sys/mpg.asm pk_ref).  The first after a read fetches the read's rectangle
; from the GPU (vk_read_fb: the emulator waits for it), or not (below); copies never come here.
; A is the alpha planes' value (the band's A bits 15:4; 0xFFF until 2026-12-06, when the models
; kept none); a colour-index pixel gives its index as R, as stored, the whole index for X's 8-bit
; GetImage (Comp 1, 0, TruncPad 0).  A raw read (snap_note: the X server's ReadDisplay) gets
; made-up pixel words instead (.raw, raw_word: the four bands, RD_SRC_RAW, or the Snap's own
; pixels in the copy buffer when something has been drawn since).  Outside the rectangle: 0.
raster_snap_pixel:
  push rbx
  push rsi
  sub rsp, 40
  mov ebx, ecx
  mov esi, edx
  xor eax, eax
  cmp dword [snap_ok], 0
  je .out
  cmp dword [snap_new], 0
  je .have
  mov dword [snap_new], 0                         ; (once per read, even when it fails)
  inc dword [g_snap_reads]
  ; The last read-back serves this read when nothing has been drawn since its pixels were current
  ; (rc_seq; a read's Snap doesn't count) and rb still holds it (g_rb_gen), from the same colour
  ; buffer, and the read's rectangle is inside it: X's ReadDisplay reads each row five times, one
  ; pixel word at a time (raster.c snap_fields).  Else a new one, from the frame buffer: the read's
  ; columns and the rows 64 above and below it (clipped to the screen), for the reads of the rows
  ; around it.
  ; That is what the Snap saw only when nothing has been drawn since it: else the Snap's own
  ; pixels, the copy buffer's rectangle (vk_read_fb source 2).  So too a Snap of a plane draw's
  ; planes (snap_note: snap_cb), which only the copy buffer has, and which serves no later read.
  ; A raw read's read-back is the four bands (RD_SRC_RAW: rc_pl 2), buffer 0's first.
  cmp dword [snap_cb], 0
  jne .miss
  cmp dword [rc_ok], 0
  je .miss
  cmp dword [snap_src], 0                         ; (a raw read's words: a read-back of the four
  jl .hit_pl                                      ; bands, RD_SRC_RAW)
  cmp dword [rc_pl], 2
  jne .miss
.hit_pl:
  mov eax, [g_draw_seq]
  cmp eax, [rc_seq]
  jne .miss
  mov eax, [g_rb_gen]
  cmp eax, [rc_gen]
  jne .miss
  mov eax, [snap_buf]
  cmp eax, [rc_buf]
  jne .miss
  mov eax, [snap_x0]
  cmp eax, [rc_x0]
  jb .miss
  mov eax, [snap_x1]
  cmp eax, [rc_x1]
  ja .miss
  mov eax, [snap_y0]
  cmp eax, [rc_y0]
  jb .miss
  mov eax, [snap_y1]
  cmp eax, [rc_y1]
  ja .miss
  inc dword [g_snap_hits]
  mov rax, [rc_ptr]                               ; (snap_note cleared snap_ptr: a hit gives it
  mov [snap_ptr], rax                             ; back; run 27's zoom was black without this)
  jmp .have
.miss:
  mov dword [rc_ok], 0
  mov ecx, [snap_x0]
  mov [rc_x0], ecx
  mov r8d, [snap_x1]
  mov [rc_x1], r8d
  mov edx, [snap_y0]
  sub edx, 64
  xor eax, eax
  cmp edx, eax
  cmovl edx, eax
  mov [rc_y0], edx
  mov r9d, [snap_y1]
  add r9d, 64
  mov eax, [g_recfg + recfg.ymax]
  cmp r9d, eax
  cmovg r9d, eax
  mov [rc_y1], r9d
  mov eax, [snap_buf]
  mov [rc_buf], eax
  mov dword [rc_pl], 0
  mov edx, [g_draw_seq]
  cmp edx, [snap_seq]
  jne .cbsrc
  cmp dword [snap_cb], 0
  jne .cbsrc
  cmp dword [snap_src], 0                         ; (a raw read: the four bands, RD_SRC_RAW, both
  jl .src                                         ; colour buffers, the depth and the plane words,
  mov eax, RD_SRC_RAW                             ; which a Snap of kind 4 or 5 keeps in the copy
  mov dword [rc_buf], 0                           ; buffer; buffer 0's first, which a later read
  mov dword [rc_pl], 2                            ; of buffer 0 can take)
  jmp .src
.cbsrc:
  mov edx, [snap_y0]                              ; (drawn since the Snap: its rectangle, from
  mov [rc_y0], edx                                ; the copy buffer)
  mov r9d, [snap_y1]
  mov [rc_y1], r9d
  mov eax, 2
.src:
  mov [rsp + 32], eax                             ; (the source: band 0 / 1, or 2 the copy buffer)
  mov edx, [rc_y0]
  call vk_read_fb
  mov [snap_ptr], rax
  mov [rc_ptr], rax
  test rax, rax
  jz .have
  mov eax, [snap_seq]                             ; (older than g_draw_seq for the copy buffer's:
  mov [rc_seq], eax                               ; they serve no later read)
  mov eax, [g_rb_gen]
  mov [rc_gen], eax
  cmp dword [snap_cb], 0                          ; (a plane Snap's: no later read's)
  jne .have
  mov dword [rc_ok], 1
.have:
  xor eax, eax
  mov rdx, [snap_ptr]
  test rdx, rdx
  jz .out
  cmp ebx, [snap_x0]
  jl .out
  cmp ebx, [snap_x1]
  jg .out
  cmp esi, [snap_y0]
  jl .out
  cmp esi, [snap_y1]
  jg .out
  mov ecx, [rc_x1]
  sub ecx, [rc_x0]
  inc ecx                                         ; the read-back's rows' pixels
  sub esi, [rc_y0]
  imul esi, ecx
  sub ebx, [rc_x0]
  add esi, ebx
  cmp dword [snap_src], 0
  jge .raw
  movzx eax, word [rdx + rsi*8]                   ; R
  movzx ecx, word [rdx + rsi*8 + 2]               ; G
  shl rcx, 12
  or rax, rcx
  movzx ecx, word [rdx + rsi*8 + 4]               ; B
  shl rcx, 24
  or rax, rcx
  movzx ecx, word [rdx + rsi*8 + 6]               ; A: the alpha, bits 15:4
  shr ecx, 4
  shl rcx, 36
  or rax, rcx
.out:
  add rsp, 40
  pop rsi
  pop rbx
  ret

; A raw read (snap_src = its first pixel word, w): the word raster.c snap_fields makes up for the
; X server's ReadDisplay (raw_word, below), byte k into field k bits 11:4.  From the four bands'
; read-back (rc_pl 2: buffer 0's pixel at rdx + rsi * 8, each band the read-back's pixels after the
; one before), or from the Snap's own pixel in the copy buffer (raster.comp) once something has
; been drawn since the read: kind 4 (w 0, 2) the plane words 0-3 (word 1 the clip ID << 2), kind 5
; both buffers' 12-bit R, 8-bit G and B and the window ID (R | ID[3:0] << 12, R | ID[4] << 12, G | B
; << 8 for buffer 0, then buffer 1), set out as the bands' pixels for raw_word at [rsp] (the shadow
; space: raw_word calls nothing)
.raw:
  cmp dword [rc_pl], 2
  jne .raw_cb
  lea rdx, [rdx + rsi*8]
  mov r8d, [rc_x1]
  sub r8d, [rc_x0]
  inc r8d
  mov eax, [rc_y1]
  sub eax, [rc_y0]
  inc eax
  imul r8d, eax
  shl r8, 3                                       ; (a band's bytes in the read-back)
  mov ecx, [snap_src]
  call raw_word
  jmp .raw_fields
.raw_cb:
  lea rcx, [rdx + rsi*8]
  vpxor xmm0, xmm0, xmm0                          ; (the four pixels: buffers 0 and 1, the depth,
  vmovdqu [rsp], ymm0                             ; the plane words)
  vzeroupper
  movzx eax, word [rcx]
  movzx r8d, word [rcx + 2]
  movzx r9d, word [rcx + 4]
  movzx r10d, word [rcx + 6]
  mov edx, [snap_src]
  cmp edx, 2
  ja .rcb5
  test edx, 1
  jnz .rcb5
  mov [rsp + 28], ax                              ; kind 4: word 0 (the plane words' B), word 1
  shr r8d, 2                                      ; (the clip ID: the depth band's A), word 2 (G)
  mov [rsp + 22], r8w                             ; and word 3 (R)
  mov [rsp + 26], r9w
  mov [rsp + 24], r10w
  jmp .rcb_go
.rcb5:
  mov r11d, eax                                   ; kind 5: the window ID, into the plane words'
  shr r11d, 12                                    ; word 0 bits 7:3
  FIELD ecx, r8d, 12, 1
  shl ecx, 4
  or r11d, ecx
  shl r11d, 3
  mov [rsp + 28], r11w
  and eax, 0xfff                                  ; buffer 0's R, G and B
  mov [rsp], ax
  movzx ecx, r9b
  shl ecx, 4
  mov [rsp + 2], cx
  shr r9d, 8
  shl r9d, 4
  mov [rsp + 4], r9w
  and r8d, 0xfff                                  ; buffer 1's
  mov [rsp + 8], r8w
  movzx ecx, r10b
  shl ecx, 4
  mov [rsp + 10], cx
  shr r10d, 8
  shl r10d, 4
  mov [rsp + 12], r10w
.rcb_go:
  mov ecx, edx
  mov rdx, rsp
  mov r8d, 8
  call raw_word
.raw_fields:                                      ; eax = the word: byte k to field k bits 11:4
  mov edx, eax
  movzx ecx, dl
  shl ecx, 4
  mov r8, rcx
  movzx ecx, dh
  shl rcx, 16
  or r8, rcx
  FIELD ecx, edx, 16, 0xff
  shl rcx, 28
  or r8, rcx
  mov ecx, edx
  shr ecx, 24
  shl rcx, 40
  or r8, rcx
  mov rax, r8
  jmp .out

; u32 raw_word(u32 w ecx, u16 *px rdx, u64 band r8) -> eax: X's ReadDisplay's pixel word w (u.lo C7
; {6, w}, 0x8005 = w << 12) for the pixel whose colour buffer 0 is at rdx, buffer 1 at rdx + r8, its
; depth band at rdx + 2 r8 and its plane words at rdx + 3 r8 (four u16 each: vk_read_fb's
; RD_SRC_RAW), as raster.c snap_fields makes it up (GUESS / INFERRED from re.so's compositor,
; 2026-11-02: the model keeps no pixel words), the same for venice JIT's host reads
; (raster_snap_pixel) and venice HLE's (gfx/hlex.asm hx_read):
; - w 0, 2: the plane words w and w + 1, word w's low byte in bits 31:24, its high byte in 23:16,
;   word w + 1's low byte in 15:8, its high byte in 7:0; word 0 the plane words' B with bits 9:8
;   set where the overlay's banks 0 and 1 (word 3's low and high bytes) aren't 0 (raster.comp
;   pword0), word 1 the clip ID (the depth band's A) << 2, words 2 and 3 their G and R;
; - w 4, 6, 8: buffer A's colour (buffer 0) and buffer B's (buffer 1), the 12-bit index or each
;   channel's top 8 bits, in the layout of the IMP entry of the pixel's display ID (the plane words'
;   word 0 bits 7:3; none without the display tables, getest: neither), alpha 0xFF: CIMODE (1) A's
;   index in w 6 bits 31:16 and B's in w 8 bits 15:0, w 4 A's colour word; 8BIT (0x20) A's colour
;   word (a B G R from bit 31 down) in w 4 and B's in w 6; GAMMA (2) and neither as snap_fields
;   sets out; until 2026-12-07 buffer B's words carried the read buffer's colour too;
; - other w: 0.
; Clobbers rcx, rdx, r8 - r11.
raw_word:
  lea r10, [rdx + r8*2]
  add r10, r8                                     ; the plane words
  cmp ecx, 2
  ja .colour
  test ecx, 1
  jnz .zero
  test ecx, ecx
  jnz .w2
  movzx eax, word [r10 + 4]                       ; word 0
  movzx r9d, word [r10]
  test r9d, 0xff
  jz .f9
  or eax, 0x200
.f9:
  test r9d, 0xff00
  jz .f8
  or eax, 0x100
.f8:
  movzx r9d, word [rdx + r8*2 + 6]                ; word 1: the clip ID << 2
  and r9d, 63
  shl r9d, 2
  jmp .pack
.w2:
  movzx eax, word [r10 + 2]                       ; words 2 and 3
  movzx r9d, word [r10]
.pack:
  mov ecx, eax
  shl eax, 24
  shr ecx, 8
  shl ecx, 16
  or eax, ecx
  mov ecx, r9d
  movzx ecx, cl
  shl ecx, 8
  or eax, ecx
  shr r9d, 8
  or eax, r9d
  ret
.zero:
  xor eax, eax
  ret
.colour:
  mov r9, rdx                                     ; r9 buffer A's pixel, r8 buffer B's
  add r8, rdx
  movzx eax, word [r10 + 4]                       ; the display ID's IMP entry
  shr eax, 3
  and eax, 31
  xor r11d, r11d
  mov rdx, [vk_lut]
  test rdx, rdx
  jz .mode
  mov r11d, [rdx + IMP_DID*4 + rax*4]
.mode:
  cmp ecx, 4
  je .w4
  cmp ecx, 6
  je .w6
  cmp ecx, 8
  je .w8
  xor eax, eax
  ret
.w4:
  test r11d, 0x21                                 ; CIMODE, 8BIT: A's colour word
  jz .w4g
  mov r8, r9
.cword:                                           ; r8's colour word: 0xFF B G R from bit 31 down
  movzx eax, word [r8]
  and eax, 0xfff
  shr eax, 4
  movzx ecx, word [r8 + 2]
  and ecx, 0xff0
  shl ecx, 4
  or eax, ecx
  movzx ecx, word [r8 + 4]
  and ecx, 0xff0
  shl ecx, 12
  or eax, ecx
  or eax, 0xff000000
  ret
.w4g:
  movzx eax, word [r9 + 2]                        ; A's g and b
  and eax, 0xfff
  shr eax, 4
  movzx ecx, word [r9 + 4]
  and ecx, 0xfff
  shr ecx, 4
  test r11d, 2
  jz .w4n
  shr eax, 2                                      ; GAMMA: g >> 2 | b << 10 | a << 22
  shl ecx, 10
  or eax, ecx
  or eax, 0xff << 22
  ret
.w4n:
  shl ecx, 12                                     ; neither: g | b << 12 | a << 24
  or eax, ecx
  or eax, 0xff000000
  ret
.w6:
  test r11d, 1
  jz .w6c
  movzx eax, word [r9]                            ; CIMODE: A's index in 31:16
  and eax, 0xfff
  shl eax, 16
  ret
.w6c:
  test r11d, 0x20                                 ; 8BIT: B's colour word
  jnz .cword
  movzx eax, word [r9]                            ; A's r, B's b
  and eax, 0xfff
  shr eax, 4
  movzx ecx, word [r8 + 4]
  and ecx, 0xfff
  shr ecx, 4
  test r11d, 2
  jz .w6n
  shl eax, 18                                     ; GAMMA: r << 18 | (A's g & 3) << 30 | b >> 6
  shr ecx, 6                                      ; | a << 6
  or eax, ecx
  or eax, 0xff << 6
  movzx ecx, word [r9 + 2]
  shr ecx, 4
  and ecx, 3
  shl ecx, 30
  or eax, ecx
  ret
.w6n:
  shl eax, 20                                     ; neither: r << 20 | b >> 4 | a << 8
  shr ecx, 4
  or eax, ecx
  or eax, 0xff00
  ret
.w8:
  test r11d, 1
  jz .w8c
  movzx eax, word [r8]                            ; CIMODE: B's index in 15:0
  and eax, 0xfff
  ret
.w8c:
  xor eax, eax
  test r11d, 0x20                                 ; 8BIT: 0
  jnz .ret
  movzx eax, word [r8]                            ; B's r, g and b
  and eax, 0xfff
  shr eax, 4
  movzx ecx, word [r8 + 2]
  and ecx, 0xfff
  shr ecx, 4
  movzx edx, word [r8 + 4]
  and edx, 0xfff
  shr edx, 4
  test r11d, 2
  jz .w8n
  shl eax, 2                                      ; GAMMA: r << 2 | g << 14 | (b & 0x3f) << 22
  shl ecx, 14
  or eax, ecx
  and edx, 0x3f
  shl edx, 22
  or eax, edx
  ret
.w8n:
  shl eax, 4                                      ; neither: r << 4 | g << 16 | (b & 0xf) << 28
  shl ecx, 16
  or eax, ecx
  shl edx, 28
  or eax, edx
.ret:
  ret

; img_flush(): the leftward span's words so far as an ordinary run, left to right: Image records
; have no direction, and order within a row can't matter, the pixels of a copy all coming from its
; snapshot.  Only the pixels on the screen: img_buf has no others.  A word past the end is then
; dropped as for any span (img_x = img_x1 + 1, past .pixel's end).  Clobbers rax, rcx, rdx, r8 -
; r11.
img_flush:
  push rbx
  push rsi
  mov ebx, [img_x]
  inc ebx                                         ; the leftmost kept
  xor eax, eax
  test ebx, ebx
  cmovs ebx, eax
  mov esi, [img_left]                             ; x0 + 1
  mov eax, [g_recfg + recfg.w]
  cmp esi, eax
  cmovg esi, eax
  mov dword [img_left], 0
  mov eax, [img_x1]
  inc eax
  mov [img_x], eax
.loop:
  cmp ebx, esi
  jge .out
  mov rax, [img_buf_ptr]
  mov rdx, [rax + rbx*8]
  mov eax, ebx
  call image_pixel
  inc ebx
  jmp .loop
.out:
  pop rsi
  pop rbx
  ret

; image_pixel(rdx = the Load Data word, eax = its x; img_y, img_rows): the pixel into the span's
; Image record (gfx.inc DRAW_IMAGE), the word as it came, 2 u32s; a new record when the last
; one can't take it.  It can when it is still the list's last record and its last entry the
; list's last (so the order of draws holds), on the same row, rows and planes, of the same kind
; (a value, a colour index, a reference: field 3 = 0xFFE, the copy buffer's pixel at fields 2
; / 1, the GE's popup copies having cleared field 0, or a stencil index: 0x8005 bits 29:18), under the
; same fragment state (img_gen: [6]), and this pixel is just right of its last.
; A new data entry is taken every 13 pixels.  Clobbers rax, rcx, rdx, r8 - r11.
image_pixel:
  cmp eax, [img_cx0]                              ; (outside the scissor's columns: nothing)
  jl .out
  cmp eax, [img_cx1]
  jg .out
  mov r9d, eax                                    ; x
  mov r8, rdx
  xor r11d, r11d                                  ; the kind: 0 a value, 1 a colour index,
  mov rax, rdx                                    ; 2 a reference, 3 a stencil index
  shr rax, 36
  cmp eax, 0xffe
  jne .not_ref
  mov r11d, 2
  jmp .kind
.not_ref:
  test dword [p8005], 0x3ffc0000                  ; 0x8005's two top word fields (raster.c
  jz .not_stn                                     ; XY_Image): a stencil index
  mov r11d, IMAGE_STENCIL
  jmp .kind
.not_stn:
  cmp dword [cimode], 0
  je .kind
  mov r11d, 1
.kind:
  mov eax, [pix_idx]                              ; the last record, if it can take it
  test eax, eax
  js .new
  cmp eax, [g_draw_n]
  jae .new
  imul ecx, eax, draw_t_size
  mov r10, [g_draw_cur]
  add r10, rcx
  cmp dword [r10 + draw_t.type], DRAW_IMAGE
  jne .new
  cmp [r10 + 5*4], r11d                           ; (the kind)
  jne .new
  mov ecx, [img_gen]                              ; (the fragment state)
  cmp [r10 + 6*4], ecx
  jne .new
  mov ecx, [img_y]
  cmp [r10 + 2*4], ecx
  jne .new
  mov ecx, [img_rows]
  cmp [r10 + 20*4], ecx
  jne .new
  call image_a
  cmp [r10 + 4*4], ecx                            ; (the planes)
  jne .new
  mov ecx, [r10 + 3*4]
  inc ecx
  cmp ecx, r9d
  jne .new
  mov ecx, [r10 + 7*4]                            ; n: its entries end at pix_idx + 1 + its data
  lea edx, [rcx + IMG_PER - 1]                    ; entries, ceil(n / 13)
  push rax
  mov eax, edx
  xor edx, edx
  push rcx
  mov ecx, IMG_PER
  div ecx
  pop rcx
  mov edx, eax
  pop rax
  lea eax, [rax + rdx + 1]
  cmp eax, [g_draw_n]
  jne .new
  mov eax, ecx                                    ; a new data entry when n is a multiple of 13
  xor edx, edx
  push rcx
  mov ecx, IMG_PER
  div ecx
  pop rcx
  test edx, edx
  jnz .put
  cmp dword [g_draw_n], DRAW_MAX                  ; (the list full: a new record, after the flush)
  jae .new
  push r8
  push r9
  push r10
  push r11
  sub rsp, 8
  call new_entry                                  ; (type 0; its buf word is overwritten by data)
  add rsp, 8
  pop r11
  pop r10
  pop r9
  pop r8
  jmp .put
.new:
  cmp dword [img_rows], 0                         ; (0: no XY_Image before it, so no span:
  je .out                                         ; nothing; raster.c R.lmode 0)
  push r8
  push r9
  push r11
  mov ecx, 2
  call new_entries                                ; the header and its first data entry
  pop r11
  pop r9
  pop r8
  mov r10, rax
  mov dword [r10 + draw_t.type], DRAW_IMAGE
  mov [r10 + 1*4], r9d                            ; x0
  mov ecx, [img_y]
  mov [r10 + 2*4], ecx
  lea ecx, [r9 - 1]
  mov [r10 + 3*4], ecx                            ; x1 (the last pixel's: + 1 below)
  mov [r10 + 5*4], r11d
  call image_a
  mov [r10 + 4*4], ecx
  mov ecx, [img_rows]
  mov [r10 + 20*4], ecx
  mov ecx, [img_gen]                              ; the fragment state (img_state)
  mov [r10 + 6*4], ecx
  lea rdx, [img_fs]
  mov ecx, [rdx + 0*4]
  mov [r10 + 11*4], ecx
  mov ecx, [rdx + 1*4]
  mov [r10 + 12*4], ecx
  mov ecx, [rdx + 2*4]
  or [r10 + 18*4], ecx                            ; (the logic op, beside the clip test)
  mov ecx, [rdx + 3*4]
  mov [r10 + draw_t.buf], ecx
  mov ecx, [rdx + 4*4]
  mov [r10 + 22*4], ecx
  mov ecx, [rdx + 5*4]
  mov [r10 + 23*4], ecx
  mov ecx, [rdx + 6*4]
  mov [r10 + 24*4], ecx
  mov ecx, [rdx + 7*4]
  mov [r10 + 25*4], ecx
  mov ecx, [rdx + 8*4]
  mov [r10 + 26*4], ecx
  mov eax, [g_draw_n]
  sub eax, 2
  mov [pix_idx], eax
.put:
  mov ecx, [r10 + 7*4]                            ; pixel n: data entry n / 13, slot n % 13
  inc dword [r10 + 7*4]
  inc dword [r10 + 3*4]
  mov eax, ecx
  xor edx, edx
  push rcx
  mov ecx, IMG_PER
  div ecx
  pop rcx
  inc eax
  imul eax, eax, draw_t_size
  lea rax, [r10 + rax + 4]
  mov [rax + rdx*8], r8d                          ; the word: bits 31:0, then 47:32
  shr r8, 32
  mov [rax + rdx*8 + 4], r8d
.out:
  ret

; image_a(r11d = the kind) -> ecx = an Image record's [4]: a value's a (0, or 1 for a colour
; index), a reference's (1), and under a plane draw's state every one's pl_a (gfx.inc: the planes
; the value, the index or the reference's plane value goes into: raster.c put), a stencil index's
; write mask (0x800E bits 19:12: raster.c XY_Image)
image_a:
  cmp r11d, IMAGE_STENCIL
  je .stn
  mov ecx, [pl_a]
  cmp dword [ci_a], 2
  je .out
  xor ecx, ecx
  test r11d, r11d
  jz .out
  mov ecx, 1
.out:
  ret
.stn:
  FIELD ecx, [psrc + 6*4], 12, 0xff
  ret

; img_state(): at an XY_Image, the fragment operations its pixels go through (raster.c img_begin;
; docs/re-raster.md "Images' fragment operations": INFERRED from what ge.u sends), as its Image
; records' words (gfx.inc DRAW_IMAGE): [11] / [12] the stencil test as a Tri's (bit 5, 0x8003's func
; and ops in bits 19:8, 0x8004's write mask in 27:20, the ref and mask in [12] bits 23:16 / 31:24;
; never the depth test), [18]'s logic op (lop_bits), [19] the colour buffers, [22..24] blending
; (RGB, not the popup planes), [25..26] the colour mask (RGB's or a colour index's), from
; tab_blend's reading of the 0x8044 program as a triangle's.  When they differ from the last
; state's, img_gen counts a new one (image_pixel: a record holds one).  Clobbers rax, rcx, rdx, r8 -
; r10.
img_state:
  call tab_blend                                  ; (bmode, cm_on, wbuf)
  lea r8, [img_fsn]
  xor eax, eax                                    ; the stencil test (shade_setup's encoding)
  xor ecx, ecx
  test dword [p8000], 0x1000
  jz .st
  mov eax, [p8003]
  and eax, 0xfff
  shl eax, 8
  FIELD ecx, [p8004], 6, 0xff
  shl ecx, 20
  or eax, ecx
  or eax, 0x20
  mov ecx, [p8003]
  and ecx, 0xffff0000
.st:
  mov [r8 + 0*4], eax
  mov [r8 + 1*4], ecx
  call lop_bits                                   ; the logic op, the buffers
  mov [r8 + 2*4], eax
  mov eax, [wbuf]
  mov [r8 + 3*4], eax
  xor eax, eax                                    ; blending (raster.c img_begin: RGB alone)
  xor ecx, ecx
  xor edx, edx
  cmp dword [bmode], 0
  je .bl
  cmp dword [cimode], 0
  jne .bl
  cmp dword [ci_a], 2
  je .bl
  mov eax, [bmode]
  mov ecx, [bk_rg]
  mov edx, [bk_ba]
.bl:
  mov [r8 + 4*4], eax
  mov [r8 + 5*4], ecx
  mov [r8 + 6*4], edx
  xor eax, eax                                    ; the colour mask
  xor ecx, ecx
  call mask_here
  jz .cm
  mov eax, [cm_rg]
  or eax, 0x80000000
  mov ecx, [cm_b]
.cm:
  mov [r8 + 7*4], eax
  mov [r8 + 8*4], ecx
  lea r9, [img_fs]
  xor edx, edx
.cmp:
  mov eax, [r8 + rdx*4]
  cmp eax, [r9 + rdx*4]
  jne .new
  inc edx
  cmp edx, IMG_FS
  jb .cmp
  ret
.new:
  xor edx, edx
.copy:
  mov eax, [r8 + rdx*4]
  mov [r9 + rdx*4], eax
  inc edx
  cmp edx, IMG_FS
  jb .copy
  inc dword [img_gen]
  ret

; ── edge primitives ─────────────────────────────────────────────────────────────────────────────
; edge(u32 reg ecx, u64 word rdx): XY_Point / XY_Line with 0x418E = 0 or 3, or XY_Line in the glyph
; mode, the glyph rows then a stipple (see the header): one Edge record (gfx.inc DRAW_EDGE;
; docs/re-renderer.md "How a list is drawn").  edgerun.comp finds its rows (the first run from ys, in the scan
; direction, with an x interval where all four edge tests pass) and raster.comp its pixels, the
; stipples' too.
section .rdata
align 8
slope_regs: db 0x0d, 0x10, 0x13

section .text
; SX34 reg: sign-extend from bit 33
%macro SX34 1
  shl %1, 30
  sar %1, 30
%endmacro

; ed_load(u64 word rdx): an XY_Point / XY_Line word's edge state: ys, x0, x1, the edges and
; slopes, the scissor and the scan directions.  Clobbers rax, rcx, rdx, rsi, rdi, r8.
ed_load:
  push rbx
  mov rbx, rdx
  mov rax, rdx                                    ; ys: bits 47:34, signed
  shl rax, 16
  sar rax, 16 + 34
  mov [ed_ys], eax
  mov ecx, ebx
  and ecx, 0x1fff
  call raster_unx
  mov [ed_xs], eax
  mov rcx, rbx
  shr rcx, 13
  and ecx, 0x1fff
  call raster_unx
  mov [ed_xe], eax
  lea rsi, [rword]
  mov rax, [rsi + 0x0c*8]                         ; the edges
  SX34 rax
  mov [ed_e], rax
  mov rax, [rsi + 0x0f*8]
  SX34 rax
  mov [ed_e + 8], rax
  mov rax, [rsi + 0x12*8]
  SX34 rax
  mov [ed_e + 16], rax
  mov rcx, [rsi + 0x40*8]
  SX34 rcx
  add rax, rcx
  mov [ed_e + 24], rax
  xor ecx, ecx                                    ; the slopes: 0x0D, 0x10, 0x13
  lea rdi, [slope_regs]
.l_slopes:
  movzx eax, byte [rdi + rcx]
  mov rax, [rsi + rax*8]
  mov rdx, rax
  shl rdx, 39                                     ; dE/dx: 24:0
  sar rdx, 39
  lea r8, [ed_dx]
  mov [r8 + rcx*8], rdx
  shl rax, 16                                     ; dE/dy: 47:25
  sar rax, 16 + 25
  lea r8, [ed_dy]
  mov [r8 + rcx*8], rax
  inc ecx
  cmp ecx, 3
  jb .l_slopes
  mov rax, [ed_dx + 16]
  mov [ed_dx + 24], rax
  mov rax, [ed_dy + 16]
  mov [ed_dy + 24], rax
  mov eax, [rsi + 0x45*8]                         ; the scissor
  FIELD ecx, eax, 11, 0x7ff
  mov [ed_cy0], ecx
  and eax, 0x7ff
  mov [ed_cy1], eax
  mov ecx, [rsi + 0x4d*8]
  and ecx, 0xfff
  call raster_unx
  mov [ed_cx0], eax
  FIELD ecx, [rsi + 0x4d*8], 12, 0xfff
  call raster_unx
  mov [ed_cx1], eax
  ; the scan direction: x from x0 (ed_xs) towards x1, y up unless E3's slope (its non-zero
  ; part) is negative (the X server's lines come in all eight directions)
  mov eax, [ed_xe]
  sub eax, [ed_xs]
  mov ecx, 1
  test eax, eax
  jns .l_fx
  neg eax
  neg ecx
.l_fx:
  mov [ed_n], eax                                 ; dx runs 0 .. |x1 - x0|
  mov [ed_fx], ecx
  mov rax, [ed_dx + 16]
  test rax, rax
  jnz .l_fy
  mov rax, [ed_dy + 16]
.l_fy:
  mov ecx, 1
  test rax, rax
  jns .l_fy_ok
  neg ecx
.l_fy_ok:
  mov [ed_fy], ecx
  pop rbx
  ret

; ed_widen(): a multisample line's or point's bands widened (raster.c prim's msl; the record's flag
; 128): its pixels are those any of its samples may reach, so E1 and E2 move apart by |dE/dx| +
; |dE/dy| of each, more than a sample's 1/2 of it from the pixel's middle, and E3 and E3 + E4 by
; E3's; each pair keeps its order (E1 >= E2, E3 + E4 >= E3), by which raster.comp ms_edge narrows
; them back for the samples.  Clobbers rax, rcx, rdx, r8, r9.
ed_widen:
  xor ecx, ecx                                    ; r8 = |dE/dx| + |dE/dy| of E1, E2, E3 (ed_dx,
.w_abs:                                           ; ed_dy[3] are E3's)
  lea rdx, [ed_dx]
  mov rax, [rdx + rcx*8]
  mov r8, rax
  neg r8
  cmovs r8, rax
  lea rdx, [ed_dy]
  mov rax, [rdx + rcx*8]
  mov r9, rax
  neg r9
  cmovs r9, rax
  add r8, r9
  lea rdx, [ed_wid]
  mov [rdx + rcx*8], r8
  inc ecx
  cmp ecx, 3
  jb .w_abs
  mov rax, [ed_e]                                 ; E1 and E2
  mov rdx, [ed_e + 8]
  cmp rax, rdx
  jl .w_12r
  add rax, [ed_wid]
  sub rdx, [ed_wid + 8]
  jmp .w_12
.w_12r:
  sub rax, [ed_wid]
  add rdx, [ed_wid + 8]
.w_12:
  mov [ed_e], rax
  mov [ed_e + 8], rdx
  mov rax, [ed_e + 16]                            ; E3 and E3 + E4
  mov rdx, [ed_e + 24]
  mov r8, [ed_wid + 16]
  cmp rdx, rax
  jl .w_34r
  sub rax, r8
  add rdx, r8
  jmp .w_34
.w_34r:
  add rax, r8
  sub rdx, r8
.w_34:
  mov [ed_e + 16], rax
  mov [ed_e + 24], rdx
  ret

; frag_need(): whether an edge primitive or a glyph needs its fragment block (gfx.inc DRAW_EDGE flag
; 32; raster.c frag_begin / frag_px), after shade_setup and frag_tex: ed_frag = 1 when it does more
; than put its flat colour (through the logic op, the record's [18]): shaded, a depth or stencil
; test, textured, fogged, blended, under a colour mask or the alpha test, or a test with no colour
; buffer; 0 when its flat colour is all; -1 when it writes nothing at all (no colour buffer and no
; test: frag_begin's 0).  Clobbers rax.
frag_need:
  mov dword [ed_frag], 1
  cmp dword [wbuf], 3
  jne .need
  cmp dword [zmode], 0
  jne .yes
  mov dword [ed_frag], -1
  ret
.need:
  cmp dword [msn], 0                              ; a multisample layout's RGB fragments: each
  je .need1                                       ; sample's (raster.c frag_px, ms_px)
  cmp dword [cimode], 0
  jne .need1
  cmp dword [ci_a], 2
  jne .yes
.need1:
  cmp dword [sh_on], 0
  jne .yes
  cmp dword [zmode], 0
  jne .yes
  mov rax, [sh_s + 3*8 + 32]                      ; the A plane's steps (RGB: the alpha planes
  or rax, [sh_s + 3*8 + 64]                       ; take it per pixel, raster.c frag_px)
  jz .a_flat
  cmp dword [cimode], 0
  jne .a_flat
  cmp dword [ci_a], 2
  jne .yes
.a_flat:
  cmp dword [tx_on], 0
  jne .yes
  call blend_here
  jnz .yes
  call mask_here
  jnz .yes
  call atest_here
  test eax, eax
  jnz .yes
  mov eax, [p4184]                                ; fogged (fog_ensure's test)
  and eax, 0x303
  cmp eax, 0x301
  jne .plain
  cmp dword [cimode], 0
  jne .plain
  cmp dword [ci_a], 2
  jne .yes
.plain:
  mov dword [ed_frag], 0
.yes:
  ret

; frag_begin(ecx = the planes' start x, edx = y, r8d = the scan's x direction, r9d = its row
; direction): an edge primitive's, a glyph's or an XY_X group's fragment state (raster.c
; frag_begin): pl_x0, pl_y0, pl_cdir and pl_sg, then shade_setup, frag_tex and frag_need (ed_frag).  Clobbers rax, rcx, rdx,
; rsi, r8-r11 (frag_tex's tex_setup may send the list: every volatile register).
frag_begin:
  sub rsp, 40                                     ; (aligned for tex_setup's vk_draw)
  mov [pl_x0], ecx
  mov [pl_y0], edx
  mov [pl_cdir], r8d
  mov [pl_sg], r9d
  call shade_setup
  call frag_tex
  call frag_need
  add rsp, 40
  ret

; frag_alloc(ecx = a primitive's record's entries, its fragment block's included; edx = the block's
; first entry among them, or -1 without one) -> rax = the record's first entry (new_entries), the
; logic op in its [18] (lop_bits, gfx.inc), its buf wbuf.  With a block, the reference records its
; fragments read come first, in this list (ms_ensure, tlut_ensure, texf_ensure and fog_ensure, which
; check the room for all), and ms_cur, tlut_cur, texf_cur and fog_cur say how far back each is from
; the block's entry, g_draw_n + edx, which holds in whichever of vk_draw's batches the record lands
; (-1: none); without one they keep their values.  Clobbers what new_entries does (a flush: every
; volatile register).
%macro FRAG_BACK 1                                ; (%1: an entry, made how far back from esi's)
  mov eax, [%1]
  test eax, eax
  js %%none
  mov edx, esi
  sub edx, eax
  mov [%1], edx
%%none:
%endmacro
frag_alloc:
  push rbx
  push rsi
  sub rsp, 40
  mov ebx, ecx
  mov esi, edx
  test esi, esi
  js .alloc
  call ms_ensure                                  ; (a multisample layout's DRAW_MSST record: first,
  mov [ms_cur], eax                               ; with the room for the others)
  call tlut_ensure                                ; (the lookup table: its record, as DRAW_TEXF's
  mov [tlut_cur], eax                             ; and fog's, before them)
  call texf_ensure                                ; (sharpen and detail: their record, as fog's,
  mov [texf_cur], eax                             ; before it)
  call fog_ensure                                 ; (fog: its record in this list)
  mov [fog_cur], eax
  add esi, [g_draw_n]                             ; (the block's entry)
  FRAG_BACK ms_cur
  FRAG_BACK tlut_cur
  FRAG_BACK texf_cur
  FRAG_BACK fog_cur
.alloc:
  mov ecx, ebx
  call new_entries
  mov rbx, rax
  call lop_bits                                   ; the logic op, into [18] (gfx.inc)
  or [rbx + draw_t.wid], eax
  mov eax, [wbuf]
  mov [rbx + draw_t.buf], eax
  mov rax, rbx
  add rsp, 40
  pop rsi
  pop rbx
  ret

; frag_block(rbx = an Edge record, ecx = its entries before its fragment block): the block's words
; (frag_words; its perspective entry after its 3).  Keeps rbx; clobbers rax, rcx, rdx, rdi, r8, r10,
; r11.
frag_block:
  push rbx
  imul ecx, ecx, draw_t_size
  add rbx, rcx
  lea r10, [rbx + 3 * draw_t_size]                ; (its perspective entry)
  call frag_words
  pop rbx
  ret

edge:
  push rbx
  push rsi
  push rdi
  push r12
  push r13
  push r14
  push r15
  sub rsp, 32
  mov eax, [rword + 0x46*8]                       ; COVGCtl's field for the primitive (ed_cov)
  cmp ecx, 0x02
  je .cov_pt
  shr eax, 2
.cov_pt:
  and eax, 3
  mov [ed_cov], eax
  ; line stipple (the header): only for XY_Line with LineStpCtl's bit 1
  xor eax, eax
  cmp ecx, 0x02
  jne .st_line
  mov r9d, [rword + 0x46*8]                       ; a smooth point: COVGCtl bits 1:0 = 1 (rdx holds
  and r9d, 3                                      ; the word for ed_load)
  cmp r9d, 1
  jne .st_set
  or eax, 16
  jmp .st_set
.st_line:
  cmp ecx, 0x01
  jne .st_set
  test byte [rword + 0x4c*8], 2
  setnz al
  cmp dword [p418e], 0                            ; the glyph rows as its stipple in the glyph mode
  je .st_smooth                                   ; (0x418E neither 0 nor 3: raster.c glyph_mode)
  cmp dword [p418e], 3
  je .st_smooth
  or eax, 4
  jmp .st_set
.st_smooth:                                       ; a smooth line: COVGCtl bits 3:2 = 1 (rdx holds
  FIELD r9d, [rword + 0x46*8], 2, 3               ; the word for ed_load)
  cmp r9d, 1
  jne .st_set
  or eax, 8
.st_set:
  mov [ed_stip], eax
  movzx eax, word [rword + 0x42*8]
  mov [ed_spat], eax
  mov eax, [rword + 0x4c*8]                       ; LineStpCtl 10:3 = -repeat
  shr eax, 3
  movsx eax, al
  neg eax
  mov ecx, 1
  cmp eax, ecx
  cmovl eax, ecx
  mov [ed_srep], eax
  mov ecx, [rword + 0x51*8]                       ; StippleInit: index 11:8, count 7:0
  movsx r8d, cl                                   ; (rdx holds the word for ed_load)
  add r8d, eax
  mov [ed_scnt], r8d
  shr ecx, 8
  and ecx, 15
  mov [ed_sidx], ecx
  call ed_load
  ; a stippled line's count runs along its major axis (raster.c prim): flag 64 for a y-major one,
  ; E3 (along the line) changing more with y than with x, |dE3/dx| < |dE3/dy| (an aliased line's
  ; E3 is along x or y alone, a smooth line's along the line)
  test dword [ed_stip], 1
  jz .st_major
  mov rax, [ed_dx + 16]
  mov rcx, rax
  neg rcx
  cmovs rcx, rax                                  ; |dE3/dx|
  mov rax, [ed_dy + 16]
  mov r8, rax
  neg r8
  cmovs r8, rax                                   ; |dE3/dy|
  cmp rcx, r8
  jge .st_major
  or dword [ed_stip], 64
.st_major:
  ; The fragment stage (raster.c prim / frag_begin; docs/re-raster.md "Edge primitives'
  ; fragments"): the planes step as a triangle's from the start pixel (x0, ys), in the scan's
  ; directions fx and fy (pl_cdir and pl_sg for shade_setup and frag_tex).  The record carries a
  ; fragment block, a Tri's words after its own entries (gfx.inc DRAW_EDGE flag 32), when the
  ; primitive does more than put its flat colour (frag_need); with no colour buffer and no test it
  ; draws nothing at all (as poly_fill).
  mov ecx, [ed_xs]
  mov edx, [ed_ys]
  mov r8d, [ed_fx]
  mov r9d, [ed_fy]
  call frag_begin
  cmp dword [ed_frag], 0                          ; a smooth line's or point's coverage scales the
  jne .sm_frag                                    ; alpha it writes, RGB, blended or not, or is its
  test dword [ed_stip], 24                        ; index's low bits (raster.c prim, frag_px): its
  jz .sm_frag                                     ; fragments always, but for a plane draw's
  cmp dword [ci_a], 2
  je .sm_frag
  mov dword [ed_frag], 1
.sm_frag:
  cmp dword [ed_frag], 0                          ; (nothing drawn: nothing to record; a
  jl .done                                        ; stipple leaves the glyph rows, raster.c prim)
  cmp dword [ed_cov], 2                           ; a multisample line or point (ed_widen): COVGCtl's
  jb .ents_0                                      ; field 2 or 3, an RGB fragment of a multisample
  cmp dword [msn], 0                              ; layout (ms_ensure's), flag 128
  je .ents_0
  cmp dword [cimode], 0
  jne .ents_0
  cmp dword [ci_a], 2
  je .ents_0
  or dword [ed_stip], 128
  call ed_widen
.ents_0:
  mov ecx, 2                                      ; the Edge record (gfx.inc DRAW_EDGE): 2 entries,
  test dword [ed_stip], 12                        ; 3 with the rows or a smooth line's table, 4
  jz .ents                                        ; with a smooth point's; then the fragment
  inc ecx                                         ; block's 3, 4 textured in perspective
.ents:
  test dword [ed_stip], 16
  jz .ents2
  add ecx, 2
.ents2:
  mov [ed_blk], ecx
  mov edx, -1                                     ; (no fragment block: no records before it)
  cmp dword [ed_frag], 0
  je .alloc
  mov edx, ecx                                    ; (the block: after the record's own entries)
  add ecx, 3
  cmp dword [tx_on], 0
  je .alloc
  add ecx, [tx_persp]
.alloc:
  call frag_alloc
  mov rbx, rax
  mov eax, [ed_n]
  mov [rbx + 10*4], eax
  mov eax, [ed_fx]
  mov [rbx + 11*4], eax
  mov eax, [ed_fy]
  mov [rbx + 12*4], eax
  mov eax, [ed_stip]                              ; flags: 1 line stipple, 4 the rows, 8 a smooth
  cmp dword [ed_frag], 0                          ; line, 16 a smooth point, 32 the fragment block
  je .flags
  or eax, 32
.flags:
  mov [rbx + 13*4], eax
  mov eax, [ed_spat]
  mov [rbx + 14*4], eax
  mov eax, [ed_sidx]
  mov [rbx + 15*4], eax
  mov eax, [ed_scnt]
  mov [rbx + 16*4], eax
  mov eax, [ed_srep]
  mov [rbx + 20*4], eax
  test dword [ed_stip], 4
  jz .no_rows
  call ed_rows
.no_rows:
  call edge_record
  test dword [ed_stip], 24
  jz .smooth
  call ed_smooth
.smooth:
  cmp dword [ed_frag], 0
  je .done
  mov ecx, [ed_blk]                               ; the fragment block after the record's entries
  call frag_block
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

; ── XY_X: masked spans (IRIX 6.2's text, X's 1-bit images) ─────────────────────────────────────
; XY_X (0x04) is y (43:34) | x1 (25:13) | x0 (12:0), x interleaved; each Load Data word after it is
; the next 10 pixels from x0 rightwards: an enable mask in 25:16 and the pixels' bits in 9:0, bit i
; = pixel x + i, drawn in the flat colour where both are set (transparent), inside the scissor;
; groups stop at x1.  INFERRED 2026-11-14 (tools/re/repipe/raster.c has the evidence: the
; diagnostics' img_x_prm streams and IRIX 6.2's xdm greeter, which this draws exactly).  Under Misc
; (0x4A) bit 7, opaque: the mask's pixels whose bit is clear are drawn in StpBackground's colour
; (0x44), as ge.u draws an opaque X bitmap (raster.c xyx_group: INFERRED 2026-12-05, the rule a
; GUESS).
; xyx_group(u64 word rdx): one group as a one-row glyph: an Edge record with the glyph flag whose
; box is the group's pixels on the row (and the scissor), with edges every pixel of it passes
; (E1 1, E2 -1, E3 1, E3 + E4 -1, no slopes), and all 32 pattern rows the group's bits at 31 -
; (x & 31) (alignment 0): raster.comp's glyph test then draws exactly them.  Its fragments are a
; glyph's (glyph: frag_need, the logic op in [18], the fragment block after the record's entries),
; the planes from the XY_X's first pixel: ge.u draws X's bitmaps under the GC's logic op and plane
; mask (raster.c xyx_group).  One record per group with pixels (xyx_rec), and for an opaque group's
; background another.
xyx_group:
  push rbx
  push rsi
  push rdi
  push r12
  push r13
  sub rsp, 32
  mov r12, rdx
  shr r12, 16
  and r12d, 0x3ff                                 ; the enable mask
  mov r13d, edx
  not r13d
  and r13d, r12d                                  ; the background's pixels: enabled, bit clear
  and r12d, edx                                   ; the colour's: enabled, bit set
  test byte [rword + 0x4a*8], 0x80                ; (Misc bit 7: opaque)
  jnz .opaque
  xor r13d, r13d
.opaque:
  mov esi, [xx_x]                                 ; the group's first pixel
  add dword [xx_x], 10
  mov ecx, [xx_x1]
  sub ecx, esi
  jle .none                                       ; (past x1: nothing)
  cmp ecx, 10
  jae .whole
  mov edx, 1                                      ; (the last group, cut at x1)
  shl edx, cl
  dec edx
  and r12d, edx
  and r13d, edx
.whole:
  mov eax, r12d
  or eax, r13d
  jz .none
  mov r8d, [xx_y]                                 ; the row, inside the scissor
  mov eax, [rword + 0x45*8]
  FIELD ecx, eax, 11, 0x7ff
  cmp r8d, ecx
  jl .none
  and eax, 0x7ff
  cmp r8d, eax
  jg .none
  cmp r8d, [g_recfg + recfg.ymax]
  ja .none
  mov [ed_ys], r8d
  mov [ed_cy0], r8d
  mov [ed_cy1], r8d
  mov [ed_xs], esi
  mov ecx, [rword + 0x4d*8]                       ; the scissor's columns
  and ecx, 0xfff
  call raster_unx
  mov [ed_cx0], eax
  FIELD ecx, [rword + 0x4d*8], 12, 0xfff
  call raster_unx
  mov [ed_cx1], eax
  mov qword [ed_e], 1                             ; edges every pixel passes
  mov qword [ed_e + 8], -1
  mov qword [ed_e + 16], 1
  mov qword [ed_e + 24], -1
  xor eax, eax
  mov [ed_dx], rax
  mov [ed_dx + 8], rax
  mov [ed_dx + 16], rax
  mov [ed_dx + 24], rax
  mov [ed_dy], rax
  mov [ed_dy + 8], rax
  mov [ed_dy + 16], rax
  mov [ed_dy + 24], rax
  mov ecx, [xx_x0]                                ; the fragment stage: its planes from the XY_X's
  mov edx, [xx_y]                                 ; first pixel, the scan's directions 1 and 1
  mov r8d, 1                                      ; (raster.c xyx_group; glyph)
  mov r9d, 1
  call frag_begin
  cmp dword [ed_frag], 0
  jl .none                                        ; (it writes nothing at all)
  test r12d, r12d
  jz .bg
  mov edi, r12d
  xor edx, edx
  call xyx_rec
.bg:
  test r13d, r13d
  jz .none
  mov edi, r13d
  mov edx, 1
  call xyx_rec
.none:
  add rsp, 32
  pop r13
  pop r12
  pop rdi
  pop rsi
  pop rbx
  ret

; xyx_rec(edi = the pixels to draw, bit i = the group's first pixel + i; edx = 1 for StpBackground's
; colour, 0 for the flat colour): xyx_group's Edge record, 3 entries, and its fragment block after
; them when ed_frag (as glyph's).  The background's colour replaces the flat one in both, flat
; (raster.c xyx_group's B): 0x44's R | G << 12 | B << 24, or a colour index in 11:0.
xyx_rec:
  push rbx
  push rsi
  push rdi
  push r12
  push r13
  sub rsp, 32
  mov r13d, edx
  mov esi, [ed_xs]
  xor r9d, r9d                                    ; the pattern word: pixel x + i at 31 - (x & 31)
  xor ecx, ecx
.bit:
  bt edi, ecx
  jnc .nobit
  lea edx, [rsi + rcx]
  and edx, 31
  mov eax, 0x80000000
  push rcx
  mov ecx, edx
  shr eax, cl
  pop rcx
  or r9d, eax
.nobit:
  inc ecx
  cmp ecx, 10
  jb .bit
  mov edi, r9d
  mov ecx, 3                                      ; the Edge record with the rows: 3 entries; then
  mov edx, -1                                     ; the fragment block's 3, 4 textured in
  cmp dword [ed_frag], 0                          ; perspective (glyph)
  je .alloc
  mov edx, 3
  add ecx, 3
  cmp dword [tx_on], 0
  je .alloc
  add ecx, [tx_persp]
.alloc:
  call frag_alloc
  mov rbx, rax
  mov dword [rbx + 10*4], 9                       ; dx 0 .. 9 from x0
  mov dword [rbx + 11*4], 1
  mov dword [rbx + 12*4], 1
  mov eax, 2                                      ; flags: 2 a glyph, 32 the fragment block
  cmp dword [ed_frag], 0
  je .flags
  or eax, 32
.flags:
  mov [rbx + 13*4], eax
  mov dword [rbx + 21*4], 0                       ; the alignment: none
  mov dword [rbx + 22*4], 0
  mov dword [rbx + 23*4], -1                      ; every row loaded, each the group's bits
  xor edx, edx
.row:
  lea r8, [rbx + 24*4 + rdx*4]                    ; (rows 0-3 in the header, 4-6 in entry 1, 7-31
  cmp edx, 4                                      ; in entry 2: gfx.inc, as ed_rows)
  jb .put
  lea r8, [rbx + draw_t_size + 17*4 + rdx*4 - 4*4]
  cmp edx, 7
  jb .put
  lea r8, [rbx + 2 * draw_t_size + 1*4 + rdx*4 - 7*4]
.put:
  mov [r8], edi
  inc edx
  cmp edx, 32
  jb .row
  call edge_record
  test r13d, r13d
  jz .colour
  mov rcx, rbx
  call xyx_bgc                                    ; (the background's colour)
.colour:
  cmp dword [ed_frag], 0
  je .done
  mov ecx, 3                                      ; the fragment block after the record's entries
  call frag_block
  test r13d, r13d
  jz .done
  lea r12, [rbx + 3 * draw_t_size]                ; the background's: the block's colour, entry
  mov rcx, r12                                    ; 1's planes' starts (x 4096), no steps in
  call xyx_bgc                                    ; entry 2
  mov eax, [r12 + 5*4]
  shl eax, 12
  mov [r12 + draw_t_size + 21*4], eax
  mov eax, [r12 + 6*4]
  shl eax, 12
  mov [r12 + draw_t_size + 22*4], eax
  mov eax, [r12 + 7*4]
  shl eax, 12
  mov [r12 + draw_t_size + 23*4], eax
  xor eax, eax
  mov [r12 + 2 * draw_t_size + 1*4], eax
  mov [r12 + 2 * draw_t_size + 2*4], eax
  mov [r12 + 2 * draw_t_size + 3*4], eax
  mov [r12 + 2 * draw_t_size + 5*4], eax
  mov [r12 + 2 * draw_t_size + 6*4], eax
  mov [r12 + 2 * draw_t_size + 7*4], eax
.done:
  add rsp, 32
  pop r13
  pop r12
  pop rdi
  pop rsi
  pop rbx
  ret

; xyx_bgc(rcx = an entry): StpBackground's colour (register 0x44) into its [5..7], 12 bits each.
; Clobbers rax, rdx.
xyx_bgc:
  mov rax, [rword + 0x44*8]
  mov edx, eax
  and edx, 0xfff
  mov [rcx + 5*4], edx
  mov rdx, rax
  shr rdx, 12
  and edx, 0xfff
  mov [rcx + 6*4], edx
  shr rax, 24
  and eax, 0xfff
  mov [rcx + 7*4], eax
  ret

; ── glyphs ──────────────────────────────────────────────────────────────────────────────────────
; ed_rows(rbx = an Edge record of 3 entries): the pattern's alignment and the rows loaded, into the
; record (gfx.inc): every row loaded so far (rowmask), as last loaded, which neither a glyph nor a
; stipple uses up (raster.c glyph, prim).  Clobbers rax, rcx, rdx, r8.
ed_rows:
  mov eax, [palign]
  mov [rbx + 21*4], eax
  mov eax, [palign_y]
  mov [rbx + 22*4], eax
  mov eax, [rowmask]
  mov [rbx + 23*4], eax
  lea rcx, [rows32]                               ; the rows: 0-3 in the header, 4-6 in entry 1,
  xor edx, edx                                    ; 7-31 in entry 2 (gfx.inc)
.row:
  mov eax, [rcx + rdx*4]
  lea r8, [rbx + 24*4 + rdx*4]
  cmp edx, 4
  jb .put
  lea r8, [rbx + draw_t_size + 17*4 + rdx*4 - 4*4]
  cmp edx, 7
  jb .put
  lea r8, [rbx + 2 * draw_t_size + 1*4 + rdx*4 - 7*4]
.put:
  mov [r8], eax
  inc edx
  cmp edx, 32
  jb .row
  ret

; glyph(u64 word rdx): XY_Point in the glyph mode (raster.c glyph_mode; see the header): the rows
; as last loaded (a glyph leaves them), a 32 x 32 pattern anchored to the screen by 0x4182 /
; 0x4183 and repeating, drawn inside the edges' bands (as tall as they are: xterm's scrollbar is
; 208 rows) and the scissor.  One Edge record with the glyph flag and the rows, and after them its
; fragment block when it needs one (frag_need): its fragments an edge primitive's, from its start
; pixel with its rows up and x rightwards (raster.c glyph; docs/re-raster.md "Glyphs").
glyph:
  push rbx
  push rsi
  push rdi
  sub rsp, 32
  call ed_load
  mov ecx, [ed_xs]
  mov edx, [ed_ys]
  mov r8d, 1
  mov r9d, 1
  call frag_begin
  cmp dword [ed_frag], 0
  jge .rec
  mov dword [rowfresh], 0                         ; (nothing drawn: no longer fresh even so)
  jmp .none
.rec:
  mov ecx, 3                                      ; the Edge record with the pattern rows: 3
  mov edx, -1                                     ; entries; then the fragment block's 3, 4
  cmp dword [ed_frag], 0                          ; textured in perspective
  je .alloc
  mov edx, 3
  add ecx, 3
  cmp dword [tx_on], 0
  je .alloc
  add ecx, [tx_persp]
.alloc:
  call frag_alloc
  mov rbx, rax
  mov eax, [ed_xe]                                ; (raster.c glyph: x from x0 rightwards, n =
  sub eax, [ed_xs]                                ; x1 - x0, nothing when negative; rows up)
  mov [rbx + 10*4], eax
  mov dword [rbx + 11*4], 1
  mov dword [rbx + 12*4], 1
  mov eax, 2                                      ; flags: 2 a glyph, 32 the fragment block
  cmp dword [ed_frag], 0
  je .flags
  or eax, 32
.flags:
  mov [rbx + 13*4], eax
  call ed_rows
  mov dword [rowfresh], 0                         ; (a glyph keeps its rows: no longer fresh)
  call edge_record
  cmp dword [ed_frag], 0
  je .none
  mov ecx, 3                                      ; the fragment block after the record's entries
  call frag_block
.none:
  add rsp, 32
  pop rdi
  pop rsi
  pop rbx
  ret

; ed_smooth(rbx = a smooth line's Edge record, 3 entries, or a smooth point's, 4): the coverage
; table from entry 2 on.  A line's, entry 2's [1..16]: entry k in byte k & 3 of word 1 + (k >> 2),
; from passthrough 0x4120 + (k >> 3) 4 + ((k >> 2) & 1), where the GEs put it (raster.c prim).  A
; point's, the 48 words of its 16 x 16 table outside the line table's quarter, in order
; (0x4100-0x411F, then 0x4122-0x4123, 0x4126-0x4127 .. 0x413E-0x413F): entry 2's [1..27], entry 3's
; [1..21].  raster.comp scales the fragment's alpha by the entry for the distance across a line, or
; a point's (x, y), when its fragment block blends or tests the alpha.  Clobbers rax, rcx, rdx, r8.
ed_smooth:
  test dword [rbx + 13*4], 16
  jnz .ptable
  xor ecx, ecx                                    ; word j: 0x4120 + (j >> 1) 4 + (j & 1)
  lea r8, [pcov + 0x20*4]
.t:
  mov eax, ecx
  shr eax, 1
  shl eax, 2
  mov edx, ecx
  and edx, 1
  add eax, edx
  mov eax, [r8 + rax*4]
  mov [rbx + 2*draw_t_size + 4 + rcx*4], eax       ; (entry 2)
  inc ecx
  cmp ecx, 16
  jb .t
  ret
.ptable:                                          ; a point's: word d of the 48, from 0x4100 + d
  xor ecx, ecx                                    ; (d < 32), else 0x4122 + ((d - 32) >> 1) 4 +
  lea r8, [pcov]                                  ; (d & 1); into entry 2's [1 + d] (d < 27) or
.pt:                                              ; entry 3's [1 + d - 27]
  mov eax, ecx
  cmp ecx, 32
  jb .pt_w
  lea eax, [rcx - 32]
  shr eax, 1
  shl eax, 2
  add eax, 0x22
  mov edx, ecx
  and edx, 1
  add eax, edx
.pt_w:
  mov eax, [r8 + rax*4]
  lea edx, [rcx + 1]
  cmp ecx, 27
  jb .pt_d
  inc edx                                         ; (past entry 3's type word)
.pt_d:
  mov [rbx + 2*draw_t_size + rdx*4], eax
  inc ecx
  cmp ecx, 48
  jb .pt
  ret

; edge_record(rbx = an Edge record, its n / fx / fy / flags in): the rest from ed_load's state:
; the box (the scissor and the screen, and the x range dx = 0 .. n covers), the colour, ys / x0,
; the edges and slopes.  edgerun.comp finds the rows it draws (the first run of rows with pixels:
; raster.c prim / glyph) and raster.comp its pixels.  Clobbers rax, rcx, rdx, r8.
edge_record:
  mov dword [rbx + draw_t.type], DRAW_EDGE
  mov eax, [rbx + 10*4]                           ; x from x0 to x0 + fx n
  imul eax, [rbx + 11*4]
  add eax, [ed_xs]
  mov ecx, [ed_xs]
  cmp eax, ecx
  jle .x_ordered
  xchg eax, ecx
.x_ordered:
  cmp eax, [ed_cx0]                               ; inside the scissor and the screen
  cmovl eax, [ed_cx0]
  cmp ecx, [ed_cx1]
  cmovg ecx, [ed_cx1]
  xor edx, edx
  cmp eax, edx
  cmovl eax, edx
  mov edx, [g_recfg + recfg.xmax]
  cmp ecx, edx
  cmovg ecx, edx
  mov [rbx + 1*4], eax
  mov [rbx + 3*4], ecx
  mov eax, [ed_cy0]
  xor edx, edx
  cmp eax, edx
  cmovl eax, edx
  mov [rbx + 2*4], eax
  mov eax, [ed_cy1]
  mov edx, [g_recfg + recfg.ymax]
  cmp eax, edx
  cmovg eax, edx
  mov [rbx + 4*4], eax
  mov eax, [col]
  mov [rbx + 5*4], eax
  mov eax, [col + 4]
  mov [rbx + 6*4], eax
  mov eax, [col + 8]
  mov [rbx + 7*4], eax
  cmp dword [ci_a], 2                             ; (a plane draw's state: its planes, raster.c put)
  je .ci
  cmp dword [cimode], 0
  jne .ci
  call flat_alpha                                 ; RGB: [17] = the flat alpha << 4 (raster.comp
  mov [rbx + draw_t.a], eax                       ; put: the alpha planes)
  jmp .rgb
.ci:
  and dword [rbx + 5*4], 0xfff                    ; a colour index (12 bits)
  mov eax, [pl_a]
  mov [rbx + draw_t.a], eax
.rgb:
  mov eax, [ed_ys]
  mov [rbx + 8*4], eax
  mov eax, [ed_xs]
  mov [rbx + 9*4], eax
  xor ecx, ecx                                    ; entry 1: E1, E2, E3, E3 + E4 and their
.edges:                                           ; dE/dx, dE/dy
  lea r8, [ed_e]
  mov rax, [r8 + rcx*8]
  mov [rbx + draw_t_size + 1*4 + rcx*8], rax
  lea r8, [ed_dx]
  mov rax, [r8 + rcx*8]
  mov [rbx + draw_t_size + 9*4 + rcx*4], eax
  lea r8, [ed_dy]
  mov rax, [r8 + rcx*8]
  mov [rbx + draw_t_size + 13*4 + rcx*4], eax
  inc ecx
  cmp ecx, 4
  jb .edges
  ret

; ── XY_Poly: triangles ──────────────────────────────────────────────────────────────────────────
; poly(u32 reg ecx, u64 word rdx): the triangle from its edge functions (raster.c poly / tri_setup,
; whose header has the fit), then one Tri record (poly_fill).  No vertices: the decode that rebuilt them
; (raster.c poly_triangle) only feeds rerast --polys and the injection checks now.
section .rdata
align 8
te_lim:     dq 1.0e7                              ; (crossings past this: off any screen)
te_mlim:    dq -1.0e7
te_dtol:    dq 1.0e-12                            ; (tri_rows' comment says what these three are)
te_mg:      dq 0.5625
align 32
te_dmin:    times 4 dq 65536.0
te_m53:     times 4 dq 0x4338000000000000         ; 2^52 + 2^51: the double whose low bits an integer
                                                  ; added to them comes out of
te_lanes:   dq -1, -1, -1, 0                      ; (three edges)
te_ones:    times 4 dq 1.0
te_abs:     times 4 dq 0x7fffffffffffffff
te_tsg:     dq 0, 1 << 63, 1 << 63, 0             ; E2's and E3's sign is the other way round (t)

section .text
poly:
  push rbx
  push rsi
  push rdi
  sub rsp, 32
  mov rbx, rdx
  mov rax, rdx                                    ; y0: bits 47:34, signed
  shl rax, 16
  sar rax, 16 + 34
  mov [pl_y0], eax
  mov ecx, ebx
  and ecx, 0x1fff
  call raster_unx
  mov [pl_x0], eax
  lea rsi, [rword]                                ; the scissor
  mov eax, [rsi + 0x45*8]
  FIELD ecx, eax, 11, 0x7ff
  mov [pl_cy0], ecx
  and eax, 0x7ff
  mov [pl_cy1], eax
  mov ecx, [rsi + 0x4d*8]
  and ecx, 0xfff
  call raster_unx
  mov [pl_cx0], eax
  FIELD ecx, [rsi + 0x4d*8], 12, 0xfff
  call raster_unx
  mov [pl_cx1], eax
  call tri_setup
  test eax, eax
  jz .out
  test dword [p8000], 0x200000                    ; 0x8000 bit 21: ge.u's whole-window programs
  jz .draw
  call acc_op                                     ; the accumulation buffer's (raster.c acc_op)
  test eax, eax
  jz .not_acc
  call acc_fill
  jmp .out
.not_acc:
  call raw_acc                                    ; its clear on ge.u's many-rectangle path
  jz .not_clear                                   ; (raster.c raw_acc): the load, 6
  mov eax, 6
  xor edx, edx
  call acc_fill
  jmp .out
.not_clear:
  cmp qword [te_b], 0                             ; another with a constant first edge, not a raw
  jne .draw                                       ; write of the depth: not modelled, not drawn,
  cmp dword [ci_a], 2                             ; but in the plane state (pmode: OVERDRAW's
  je .draw                                        ; clear under a plane mask; raster.c poly), and
  FIELD eax, [p8005], 12, 63                      ; with the word field on the colours, in a window
  cmp eax, 4                                      ; with a stencil (IRIS GL's patterned clear)
  je .draw
  call raw_on
  jz .out
.draw:
  call shade_setup
  call poly_fill
.out:
  add rsp, 32
  pop rdi
  pop rsi
  pop rbx
  ret

; acc_op() -> eax = the accumulation buffer operation the 0x8044 program is (raster.c acc_op, whose
; comment has the decoding): 1 accumulate, 2 clear-accumulate, 3 IRIS GL's return, 4 multiply, 5
; add, 7 OpenGL's return (a pair shorter), or 0; edx = the colour buffer it reads, or those a return
; writes (a record's buf: 2 both, 3 none kept); or a 24-bit buffer's, 0x100 | its operation
; (acc24_op).  The program is the list's entries inverted, up to a low half whose stored bit 15 is
; clear (raster.c acc_prog: a 24-bit return's second entry has it clear in a high half; the 12-bit
; programs end on a low half and have it set before).  The table's 2s are the accumulation buffer's
; group of three words, counted from the colours' first: any from 1 on (4 behind two colour and two
; aux buffers).  A return's banks, `0000 02aB` each, the last one 82aB, are taken off its end
; before.  Clobbers rcx, r8-r11.
section .rdata
align 4
acc_tab:                                          ; each: the operation, its entries, the one whose
  db 1, 8, 3, 0                                   ; bit 0 is the buffer read, then 14 u16; 0 the end
  dw 0x360c, 0x0292, 0x080c, 0x0190, 0x084c, 0x0890, 0x0000, 0x8aa2, 0, 0, 0, 0, 0, 0
  db 2, 6, 1, 0
  dw 0x080c, 0x0010, 0x084c, 0x0890, 0x0000, 0x8aa2, 0, 0, 0, 0, 0, 0, 0, 0
  db 3, 14, 0, 0
  dw 0x080c, 0x0292, 0x0000, 0x0180, 0x0000, 0x0d80, 0x0000, 0x0d80, 0x084c, 0x0d92, 0x0000, 0x0880
  dw 0x0000, 0x0d80
  db 4, 14, 0, 0
  dw 0x080c, 0x0292, 0x0000, 0x0180, 0x0000, 0x0d80, 0x0000, 0x0d80, 0x084c, 0x0d92, 0x088c, 0x0892
  dw 0x0000, 0x8aa2
  db 5, 8, 0, 0
  dw 0x360c, 0x0292, 0x3620, 0x0180, 0x0ce0, 0x0880, 0x0000, 0x88a2, 0, 0, 0, 0, 0, 0
  db 7, 12, 0, 0
  dw 0x080c, 0x0292, 0x0000, 0x0180, 0x0000, 0x0d80, 0x0000, 0x0d80, 0x084c, 0x0d92, 0x0000, 0x0880
  dw 0, 0
  db 0
ACC_T                   equ 32                  ; (bytes an entry)

; A 24-bit buffer's programs (raster.c A24, A24_BIG, A24_RET, A24_RET8, A24_RET7, written out
; whole; a return's first bank IRIS GL's 0da0 (x 16) or 02a0).  Each: the operation (raster.c
; acc24_op's ctl), its pairs of entries, a byte each (the number of a24_pair's dword), 0.  A pair's
; first entry is the value exactly; so is the second when its last digit is 0, else the digit is
; the slot of the number in the value's low four bits, the same wherever the slot appears: 1 H, 2 L
; (H + 1), 3 C (the colour buffer read), 4-7 the banks a return writes (5-7 needn't be there).  A 0
; ends the table.
%assign a24n 0
%macro a24e 2-*
%rep %0 / 2
%assign a24v (%2) << 16 | (%1)
%ifndef a24i_%[a24v]
%assign a24n a24n + 1
%assign a24i_%[a24v] a24n
%assign a24v_%[a24n] a24v
%endif
  db a24i_%[a24v]
%rotate 2
%endrep
%endmacro
a24_tab:
  db 1                                            ; accumulate
  a24e 0x360c, 0x0011, 0x08cc, 0x0892, 0x080c, 0x0893, 0x084c, 0x0893, 0x0000, 0x0aa1
  a24e 0x0000, 0x8f22
  db 0
  db 17                                           ; accumulate, negative
  a24e 0x360c, 0x0011, 0x08cc, 0x0892, 0x080c, 0x0893, 0x084c, 0x0993, 0x0000, 0x0ba1
  a24e 0x0000, 0x8f22
  db 0
  db 2                                            ; load
  a24e 0x3622, 0x0000, 0x080c, 0x0893, 0x084c, 0x0893, 0x0000, 0x0aa1, 0x0000, 0x8f22
  db 0
  db 18                                           ; load, negative
  a24e 0x3622, 0x0000, 0x080c, 0x0893, 0x084c, 0x0993, 0x0000, 0x0ba1, 0x0000, 0x8f22
  db 0
  db 3                                            ; negate
  a24e 0x360c, 0x0292, 0x0000, 0x0180, 0x0000, 0x0522, 0x360c, 0x0291, 0x0000, 0x0180
  a24e 0x08cc, 0x0512, 0x08f0, 0x0880, 0x0000, 0x08a1, 0x0000, 0x8f22
  db 0
  db 4                                            ; multiply, |v| < 1
  a24e 0x3620, 0x0280, 0x08e1, 0x0180, 0x0328, 0x0891, 0x0328, 0x0892, 0x0329, 0x0a91
  a24e 0x0000, 0x0aa1, 0x0000, 0x8f22
  db 0
  db 20                                           ; multiply, |v| < 1, negative
  a24e 0x3620, 0x0280, 0x08e1, 0x0180, 0x0328, 0x0891, 0x0328, 0x0992, 0x0329, 0x0b91
  a24e 0x0000, 0x0ba1, 0x0000, 0x8f22
  db 0
  db 5                                            ; multiply, |v| > 1
  a24e 0x360c, 0x0291, 0x0ccc, 0x0192, 0x3620, 0x0880, 0x0ce1, 0x0980, 0x0000, 0x09a1
  a24e 0x0000, 0x0f22, 0x0a0c, 0x0291, 0x0000, 0x0180, 0x0000, 0x0d80, 0x0000, 0x0d80
  a24e 0x0a0c, 0x0d92, 0x0a4c, 0x0891, 0x0000, 0x0880, 0x0000, 0x0d80, 0x0000, 0x0d80
  a24e 0x0a4c, 0x0d92, 0x0a8c, 0x0891, 0x0a8c, 0x0892, 0x0acc, 0x0a91, 0x0ce3, 0x0a80
  a24e 0x3622, 0x0980, 0x0000, 0x09a1, 0x0000, 0x8f22
  db 0
  db 21                                           ; multiply, |v| > 1, negative
  a24e 0x3620, 0x0280, 0x0ce1, 0x0180, 0x360c, 0x0891, 0x0ccc, 0x0992, 0x0000, 0x09a1
  a24e 0x0000, 0x0f22, 0x0a0c, 0x0291, 0x0000, 0x0180, 0x0000, 0x0d80, 0x0000, 0x0d80
  a24e 0x0a0c, 0x0d92, 0x0a4c, 0x0891, 0x0000, 0x0880, 0x0000, 0x0d80, 0x0000, 0x0d80
  a24e 0x0a4c, 0x0d92, 0x0a8c, 0x0891, 0x0a8c, 0x0892, 0x0acc, 0x0a91, 0x0ce3, 0x0a80
  a24e 0x3622, 0x0880, 0x0000, 0x08a1, 0x0000, 0x8f22
  db 0
  db 6                                            ; add
  a24e 0x360c, 0x0291, 0x08cc, 0x0192, 0x3620, 0x0880, 0x08e1, 0x0880, 0x0000, 0x08a1
  a24e 0x0000, 0x8f22
  db 0
  db 22                                           ; add, negative
  a24e 0x360c, 0x0291, 0x08cc, 0x0192, 0x3620, 0x0880, 0x08e1, 0x0980, 0x0000, 0x09a1
  a24e 0x0000, 0x8f22
  db 0
  db 40                                           ; return, R = 2^24, IRIS GL's (x 16)
  a24e 0x760c, 0x0291, 0x8ccc, 0x0192, 0x3632, 0x0880, 0x0000, 0x09a1, 0x0000, 0x0f22
  a24e 0x360c, 0x0291, 0x0ccc, 0x0192, 0x0000, 0x0880, 0x0000, 0x0d80, 0x0000, 0x0d80
  a24e 0x0000, 0x0d80, 0x0000, 0x0da4, 0x0000, 0x02a5, 0x0000, 0x02a6, 0x0000, 0x02a7
  a24e 0x0000, 0x02c1, 0x0000, 0x82d2
  db 0
  db 8                                            ; return, R = 2^24
  a24e 0x760c, 0x0291, 0x8ccc, 0x0192, 0x3632, 0x0880, 0x0000, 0x09a1, 0x0000, 0x0f22
  a24e 0x360c, 0x0291, 0x0ccc, 0x0192, 0x0000, 0x0880, 0x0000, 0x0d80, 0x0000, 0x0d80
  a24e 0x0000, 0x0d80, 0x0000, 0x02a4, 0x0000, 0x02a5, 0x0000, 0x02a6, 0x0000, 0x02a7
  a24e 0x0000, 0x02c1, 0x0000, 0x82d2
  db 0
  db 39                                           ; return, IRIS GL's (x 16)
  a24e 0x760c, 0x0291, 0x8ccc, 0x0192, 0x3632, 0x0880, 0x0000, 0x09a1, 0x0000, 0x0f22
  a24e 0x0c0c, 0x0291, 0x0000, 0x0180, 0x0000, 0x0d80, 0x0000, 0x0d80, 0x0c4c, 0x0d91
  a24e 0x0c0c, 0x0892, 0x0c4c, 0x0892, 0x0000, 0x0a80, 0x0000, 0x0da4, 0x0000, 0x02a5
  a24e 0x0000, 0x02a6, 0x0000, 0x02a7, 0x0000, 0x02c1, 0x0000, 0x82d2
  db 0
  db 7                                            ; return
  a24e 0x760c, 0x0291, 0x8ccc, 0x0192, 0x3632, 0x0880, 0x0000, 0x09a1, 0x0000, 0x0f22
  a24e 0x0c0c, 0x0291, 0x0000, 0x0180, 0x0000, 0x0d80, 0x0000, 0x0d80, 0x0c4c, 0x0d91
  a24e 0x0c0c, 0x0892, 0x0c4c, 0x0892, 0x0000, 0x0a80, 0x0000, 0x02a4, 0x0000, 0x02a5
  a24e 0x0000, 0x02a6, 0x0000, 0x02a7, 0x0000, 0x02c1, 0x0000, 0x82d2
  db 0
  db 0
align 4
a24_pair:
%assign a24k 1
%rep a24n
  dd a24v_%[a24k]
%assign a24k a24k + 1
%endrep

section .text
acc_op:
  mov eax, [p8040 + 4*4]                          ; (quickly: every operation's program starts
  shr eax, 16                                     ; 360c, 080c, 3620, 3622 or 760c, inverted, bit
  not eax                                         ; 0 aside)
  and eax, 0xfffe
  cmp eax, 0x360c
  je .read
  cmp eax, 0x080c
  je .read
  cmp eax, 0x3620
  je .read
  cmp eax, 0x3622
  je .read
  cmp eax, 0x760c
  jne .none
.read:
  lea r8, [p8040 + 4*4]
  lea r9, [acc_e]
  xor ecx, ecx                                    ; entries read
.word:
  cmp ecx, 120                                    ; (0x8044 .. 0x807F at most)
  jae .none
  mov r10d, [r8]
  mov eax, r10d
  shr eax, 16
  not eax
  mov [r9 + rcx*2], ax                            ; (the high half first)
  mov eax, r10d
  not eax
  mov [r9 + rcx*2 + 2], ax
  add ecx, 2
  add r8, 4
  test r10d, 0x8000                               ; (the low half's stored bit 15 clear: the last)
  jnz .word
  xor r11d, r11d                                  ; a return's banks, 1 << each
.bank:
  mov eax, [r9 + rcx*2 - 4]
  rol eax, 16
  and eax, ~0x8000
  sub eax, 0x02a0
  cmp eax, 16
  jae .tabs
  bts r11d, eax
  sub ecx, 2
  jnz .bank
.tabs:
  lea r8, [acc_tab]
.tab:
  movzx eax, byte [r8 + 1]
  cmp eax, ecx
  jne .next
  xor edx, edx
.cmp:
  movzx eax, word [r9 + rdx*2]                    ; bit 0 may differ, and a 2 stands for any group past
  movzx r10d, word [r8 + 4 + rdx*2]               ; the first
  xor eax, r10d
  cmp eax, 1
  jbe .same
  test r10b, 2
  jz .next
  sub eax, 3                                      ; (a 1 is 3 here, 4..15 are other numbers from 4 to 15)
  cmp eax, 12
  ja .next
.same:
  inc edx
  cmp edx, ecx
  jb .cmp
  movzx eax, byte [r8 + 2]                        ; the buffer read
  movzx edx, word [r9 + rax*2]
  and edx, 1
  movzx eax, byte [r8]
  test r11d, r11d
  jz .out
  lea edx, [r11 - 1]                              ; those written: banks 0 and 1 (2 and 3, a stereo
  and edx, 3                                      ; window's right buffers, aren't kept)
.out:
  ret
.next:
  add r8, ACC_T
  cmp byte [r8], 0
  jne .tab
  jmp acc24_op                                    ; (none of the 12-bit buffer's: a 24-bit one's?)
.none:
  xor eax, eax
  xor edx, edx
  ret

; acc24_op(ecx = the entries in acc_e, r9 = acc_e) -> eax = 0x100 | the 24-bit buffer's operation
; the program is (raster.c acc24_op: bits 3:0, 16 the negative program, 32 IRIS GL's return), edx
; = the colour buffer it reads (C) or those a return writes, as acc_op's, or eax = edx = 0.
; Clobbers rcx, r8-r11.
acc24_op:
  push rbx
  push rsi
  push rdi
  lea r8, [a24_tab]
  lea rbx, [a24_sl]
  lea rdi, [a24_pair - 4]
.tab:
  movzx r11d, byte [r8]                           ; the operation (0: the table's end)
  inc r8
  test r11d, r11d
  jz .none
  mov qword [rbx], -256                           ; (every slot unseen; 0, an exact value's: 0)
  xor edx, edx                                    ; the entry
.pair:
  movzx eax, byte [r8]
  inc r8
  test eax, eax
  jz .end
  cmp edx, ecx
  jae .skip
  mov eax, [rdi + rax*4]                          ; the template's pair, its slot
  mov r10d, eax
  shr r10d, 16
  and r10d, 7
  and eax, ~(7 << 16)
  xor eax, [r9 + rdx*2]
  ror eax, 16                                     ; the slot's number, and nothing else
  cmp eax, 16
  jae .differs
  movsx esi, byte [rbx + r10]
  test esi, esi
  js .set
  cmp esi, eax
  jne .differs
.set:
  mov [rbx + r10], al
  add edx, 2
  jmp .pair
.differs:
  cmp r10d, 5                                     ; (a bank that needn't be there)
  jae .pair
.skip:
  inc r8                                          ; (to the next program)
  cmp byte [r8 - 1], 0
  jne .skip
  jmp .tab
.end:
  cmp edx, ecx
  jne .tab
  movsx eax, byte [rbx + 1]                       ; H seen, L = H + 1
  test eax, eax
  js .tab
  movsx esi, byte [rbx + 2]
  dec esi
  cmp esi, eax
  jne .tab
  mov eax, r11d
  mov esi, eax
  and esi, 15
  cmp esi, 7
  jb .col
  xor edx, edx                                    ; a return: 1 << each bank
  mov r11d, 4
.bank:
  movsx r10d, byte [rbx + r11]
  test r10d, r10d
  js .bnext
  bts edx, r10d
.bnext:
  inc r11d
  cmp r11d, 8
  jb .bank
  dec edx                                         ; (as acc_op's)
  and edx, 3
  jmp .ret
.col:
  movsx edx, byte [rbx + 3]                       ; C, 0 when there's none
  test edx, edx
  jns .ret
  xor edx, edx
.ret:
  or eax, 0x100
.out:
  pop rdi
  pop rsi
  pop rbx
  ret
.none:
  xor eax, eax
  xor edx, edx
  jmp .out

; acc_fill(eax = the operation, edx = the buffer): the operation over the polygon's pixels (raster.c
; acc_poly) as a Tri record of 2 entries (gfx.inc: flag 64): the box as poly_fill's, the edges in
; entry 1, [10] = 64 | op << 8, no tests, [19] the buffer, [20] the weight (0x8008); for 6, the
; clear (raw_acc), [5..7] its value (acc_lv); a 24-bit buffer's (eax = 0x100 | its operation:
; acc24_op), [10] = 64 (op 0), [21] the operation, [11..15] 0x8008-0x800C.  Clobbers rax, rcx,
; rdx, r8-r11, xmm0-xmm5; a flush (new_entries), every volatile register.
acc_fill:
  push rbx
  push rsi
  push rdi
  push r12
  push r13
  push r14
  push r15
  sub rsp, 32
  mov esi, eax
  mov edi, edx
  mov r12d, [pl_cy0]                              ; rows max(cy0, 0) .. min(cy1, H - 1)
  xor eax, eax
  cmp r12d, eax
  cmovl r12d, eax
  mov r13d, [pl_cy1]
  mov eax, [g_recfg + recfg.ymax]
  cmp r13d, eax
  cmovg r13d, eax
  mov r14d, [pl_cx0]                              ; columns the same way
  xor eax, eax
  cmp r14d, eax
  cmovl r14d, eax
  mov r15d, [pl_cx1]
  mov eax, [g_recfg + recfg.xmax]
  cmp r15d, eax
  cmovg r15d, eax
  call tri_rows
  cmp r12d, r13d                                  ; (no rows or no columns: nothing)
  jg .done
  cmp r14d, r15d
  jg .done
  mov ecx, 2
  call new_entries
  mov rbx, rax
  mov dword [rbx + draw_t.type], DRAW_TRI
  mov [rbx + 1*4], r14d
  mov [rbx + 2*4], r12d
  mov [rbx + 3*4], r15d
  mov [rbx + 4*4], r13d
  mov eax, [pl_x0]
  mov [rbx + 8*4], eax
  mov eax, [pl_y0]
  mov [rbx + 9*4], eax
  mov [rbx + draw_t.buf], edi
  cmp esi, 0x100                                  ; (a 24-bit buffer's: its registers)
  jb .a12
  movzx esi, sil
  mov [rbx + 21*4], esi
  mov dword [rbx + 10*4], 64
  lea r8, [psrc]
  xor ecx, ecx
.a24r:
  mov eax, [r8 + rcx*4]
  mov [rbx + 11*4 + rcx*4], eax
  inc ecx
  cmp ecx, 5
  jb .a24r
  jmp .edges
.a12:
  shl esi, 8
  or esi, 64
  mov [rbx + 10*4], esi
  mov eax, [psrc]
  mov [rbx + 20*4], eax
  cmp esi, 64 | 6 << 8                            ; (the clear: its value as the colour)
  jne .edges
  mov eax, [acc_lv]
  mov [rbx + 5*4], eax
  mov eax, [acc_lv + 4]
  mov [rbx + 6*4], eax
  mov eax, [acc_lv + 8]
  mov [rbx + 7*4], eax
.edges:
  lea rdi, [rbx + draw_t_size]                    ; entry 1: the edges
  mov eax, [pl_sg]
  mov [rdi + 1*4], eax
  mov eax, [pl_cdir]
  mov [rdi + 2*4], eax
  xor ecx, ecx
.edge:
  lea r8, [te_v]
  mov rax, [r8 + rcx*8]
  mov [rdi + 3*4 + rcx*8], rax                    ; V (64-bit)
  lea r8, [te_a]
  mov rax, [r8 + rcx*8]
  mov [rdi + 9*4 + rcx*4], eax                    ; a
  lea r8, [te_b]
  mov rax, [r8 + rcx*8]
  mov [rdi + 12*4 + rcx*4], eax                   ; b
  inc ecx
  cmp ecx, 3
  jb .edge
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

; raw_acc() -> ZF clear when the triangle is the accumulation buffer's clear on ge.u's
; many-rectangle path (raster.c raw_acc, whose comment has the decoding, INFERRED by injection):
; 0x8000 bit 21 with 0x8005's word field (17:12) on a word of the accumulation as fill's rule
; takes it, 10 up to the depth's first (5:0; it had to be 10, the depth's 11-16, until
; 2026-12-07), in a single-sample layout (bits 11:6 not below the depth's: raster.c layout_ms).
; acc_lv then = the value its R, G and B start planes carry (bits 47:25, 10 fraction bits: bits
; 47:35).  Keeps every register; the flags change.
raw_acc:
  test dword [p8000], 0x200000                    ; (clear: ZF set, no)
  jz .ret
  push rcx
  push rdx
  mov ecx, [p8005]
  FIELD edx, ecx, 12, 63                          ; the word field
  cmp edx, 10
  jb .no
  and ecx, 63                                     ; d
  cmp edx, ecx
  jae .no
  FIELD edx, [p8005], 6, 63                       ; (a multisample layout: no)
  cmp edx, ecx
  jb .no
  mov rcx, [rword + 0x17*8]                       ; R's start
  shr rcx, 25 + 10
  and ecx, 0x1fff
  mov [acc_lv], ecx
  mov rcx, [rword + 0x1a*8]                       ; G's
  shr rcx, 25 + 10
  and ecx, 0x1fff
  mov [acc_lv + 4], ecx
  mov rcx, [rword + 0x1d*8]                       ; B's
  shr rcx, 25 + 10
  and ecx, 0x1fff
  mov [acc_lv + 8], ecx
  or edx, 1                                       ; (ZF clear: yes)
  jmp .out
.no:
  xor edx, edx                                    ; (ZF set: no)
.out:
  pop rdx
  pop rcx
.ret:
  ret

; shade_setup(): the triangle's colour planes (raster.c poly / shade: Gouraud, INFERRED): per
; channel the start value (DRDLeap bits 47:25, modulo 8192, 10 fraction bits) x 4 and DRDX / DRDY
; (48-bit signed, 1/4096 units) times the scan's directions pl_cdir / pl_sg; sh_on when an R, G
; or B step is not zero.  Then the depth and stencil state (below); tab_blend first.  Clobbers rax,
; rcx, rdx, rsi, r8-r11.
shade_setup:
  call tab_blend
  lea rsi, [rword]
  lea r11, [sh_s]                                 ; (sh_dx at + 32, sh_dy at + 64)
  xor r10d, r10d                                  ; (the colour steps ORed)
  xor ecx, ecx
.ch:
  lea edx, [rcx + rcx*2 + 0x15]                   ; DRDX / DGDX / DBDX / DADX, then DY, Leap
  mov rax, [rsi + rdx*8 + 16]
  shr rax, 25
  and eax, 0x7fffff
  shl rax, 2
  mov [r11 + rcx*8], rax
  mov rax, [rsi + rdx*8]
  shl rax, 16
  sar rax, 16
  movsxd r8, dword [pl_cdir]
  imul rax, r8
  mov [r11 + rcx*8 + 32], rax
  cmp ecx, 3                                      ; (A's steps don't make the triangle shaded:
  je .ch_a                                        ; raster.c poly)
  or r10, rax
.ch_a:
  mov rax, [rsi + rdx*8 + 8]
  shl rax, 16
  sar rax, 16
  movsxd r8, dword [pl_sg]
  imul rax, r8
  mov [r11 + rcx*8 + 64], rax
  cmp ecx, 3
  je .ch_b
  or r10, rax
.ch_b:
  inc ecx
  cmp ecx, 4
  jb .ch
  xor eax, eax
  test r10, r10
  setnz al
  mov [sh_on], eax
  ; the depth (raster.c poly: INFERRED): 0x21 at the start pixel, 0x22 / 0x23 its steps (48-bit,
  ; 12 fraction bits) in the scan's directions; tested when 0x8000 bit 13 is set, with 0x8004's
  ; compare (bits 5:3) and write (bit 2).  With the test off nothing is stored, bit 2 or not
  ; (INFERRED from ideas' paper on its table: raster.c's header)
  mov rax, [rsi + 0x21*8]
  shl rax, 16
  sar rax, 16
  mov [zs], rax
  mov rax, [rsi + 0x22*8]
  shl rax, 16
  sar rax, 16
  movsxd r8, dword [pl_cdir]
  imul rax, r8
  mov [zdx], rax
  mov rax, [rsi + 0x23*8]
  shl rax, 16
  sar rax, 16
  movsxd r8, dword [pl_sg]
  imul rax, r8
  mov [zdy], rax
  xor eax, eax
  test dword [p8000], 0x2000
  jz .zm
  FIELD eax, [p8004], 2, 15                       ; compare << 1 | write
  mov ecx, eax
  and ecx, 1
  shl ecx, 4                                      ; (write: bit 4)
  shr eax, 1
  shl eax, 1                                      ; (compare: bits 3:1)
  or eax, ecx
  or eax, 1
.zm:
  test dword [p8000], 0x1000                      ; the stencil test (raster.c poly): [11] bit 5,
  jz .zs                                          ; bits 19:8 = 0x8003's func and ops, 27:20 the
  mov ecx, [p8003]                                ; write mask (0x8004 bits 13:6); ref and mask
  and ecx, 0xfff                                  ; in [12] bits 23:16 / 31:24
  shl ecx, 8
  or eax, ecx
  FIELD ecx, [p8004], 6, 0xff
  shl ecx, 20
  or eax, ecx
  or eax, 0x20
  mov ecx, [p8003]
  and ecx, 0xffff0000
  mov [zsref], ecx
.zs:
  call raw_depth                                  ; (a raw write of the depth: eax, zs, wbuf)
  mov [zmode], eax
  or eax, [bmode]                                 ; a flat triangle with a test or blending on has
  mov r8d, [p4197]                                ; (the alpha test's among them: atest_here)
  and r8d, 0x7000
  xor ecx, ecx
  cmp r8d, 0x7000
  setne cl
  or eax, ecx
  jz .zalpha                                      ; planes with no steps: the colour
  cmp dword [sh_on], 0                            ; << 12; and A (always: the alpha planes take
  jne .zalpha                                     ; it), when its own steps are 0, the
                                                  ; 0x20 field's 12-bit integer part (raster.c
  lea r10, [col]                                  ; poly: as flat_colour)
  xor ecx, ecx
.zflat:
  mov eax, [r10 + rcx*4]
  shl rax, 12
  mov [r11 + rcx*8], rax
  inc ecx
  cmp ecx, 3
  jb .zflat
.zalpha:
  mov rax, [r11 + 3*8 + 32]
  or rax, [r11 + 3*8 + 64]
  jnz .zdone
  mov rax, [rsi + 0x20*8]
  shr rax, 35                                     ; (bits 47:25, >> 10: always within 0..8191)
  and eax, 0x1fff
  mov ecx, 4095
  cmp eax, ecx
  cmova eax, ecx
  shl rax, 12
  mov [r11 + 3*8], rax
  mov qword [r11 + 3*8 + 32], 0
  mov qword [r11 + 3*8 + 64], 0
.zdone:
  ret

; tab_blend(): bmode, bk_rg and bk_ba, cm_on, cm_rg and cm_b from the 0x8044 list's decode (td_list,
; which has the rules), the constant and the masks kept from before when the list has no blending or
; no colour mask; and wbuf, the colour buffers drawn into: none when the list says so, those it
; names in a GL window (gl_win) for its colours, from word 4 on, and else what the registers say
; (dbuf: X's programs name others), a plane draw's always.  Clobbers rax, rcx.
tab_blend:
  call tab_dec
  mov eax, [lt_bm]
  mov [bmode], eax
  test eax, eax
  jz .nb
  mov eax, [lt_bkrg]
  mov [bk_rg], eax
  mov eax, [lt_bkba]
  mov [bk_ba], eax
.nb:
  mov eax, [lt_cm]
  mov [cm_on], eax
  test eax, eax
  jz .nm
  mov eax, [lt_cmrg]
  mov [cm_rg], eax
  mov eax, [lt_cmb]
  mov [cm_b], eax
.nm:
  mov eax, [dbuf]
  mov ecx, [lt_wbuf]
  cmp dword [ci_a], 2
  je .wbuf
  cmp ecx, 3
  je .named
  test ecx, ecx
  jz .wbuf
  cmp dword [gl_win], 0
  je .wbuf
  mov ecx, [p8005]
  and ecx, 63 << 12
  cmp ecx, 4 << 12
  jne .wbuf
  mov ecx, [lt_wbuf]
  and ecx, 7
.named:
  mov eax, ecx
.wbuf:
  mov [wbuf], eax
  ret

; ── The reference records (rec_keep) ────────────────────────────────────────────────────────────
; A primitive's fragments read four records in its list, each made once a list while what it carries
; is unchanged: DRAW_MSST (ms_ensure), DRAW_TLUT (tlut_ensure), DRAW_TEXF (texf_ensure) and DRAW_FOGT
; (fog_ensure), made in that order before the primitive's own entries (frag_alloc).  A record's
; descriptor (rec_d) names its entry in the list (rec: -1 when the list has none, or when what it
; carries changed, which the passthroughs' stores say), the list it is in (bat: g_draw_batch, which
; vk_draw counts), the words of its key, which it is made again for when they change (key, kept,
; and know, now), the words it carries (src and n: word j at word 1 + j % 27 of its entry j / 27,
; raster.comp's tab_word, its fog's too), its entries and type, and room, the
; entries it and the records after it take: the list is sent first (vk_draw) when they and the
; primitive wouldn't all fit, so a primitive's records are all in its list and the later ensures
; send nothing.
struc rec_d                                       ; (the first five: places in pipe_t)
  .rec:       resd 1                              ; its entry (dword), -1 none
  .bat:       resd 1                              ; g_draw_batch when it was made
  .key:       resd 1                              ; its key as kept (kn dwords)
  .know:      resd 1                              ; its key now
  .src:       resd 1                              ; its words, or 0: the caller writes them
  .kn:        resd 1
  .n:         resd 1                              ; its words
  .ents:      resd 1                              ; its entries
  .type:      resd 1                              ; DRAW_*
  .room:      resd 1                              ; the entries it and the records after it take
endstruc
section .rdata
align 8                                           ; (rec, bat, key, know, src; kn, n, ents, type, room)
msst_d:     dd PIPE_OFS(msst_rec), PIPE_OFS(msst_bat), PIPE_OFS(msst_key), PIPE_OFS(msst_now), 0
            dd 5, 0, 1, DRAW_MSST, 1 + DRAW_TLUT_ENTS + 3 + 5
tlut_d:     dd PIPE_OFS(tlut_rec), PIPE_OFS(tlut_bat), 0, 0, PIPE_OFS(p2100)
            dd 0, 256, DRAW_TLUT_ENTS, DRAW_TLUT, DRAW_TLUT_ENTS + 3 + 5
texf_d:     dd PIPE_OFS(texf_rec), PIPE_OFS(texf_bat), PIPE_OFS(texf_dpl), PIPE_OFS(tex_dplace)
            dd PIPE_OFS(ptab)                     ; (tex_dplace follows ptab: 65 words)
            dd 1, 65, 3, DRAW_TEXF, 3 + 5
fog_d:      dd PIPE_OFS(fog_rec), PIPE_OFS(fog_bat), 0, 0, PIPE_OFS(pfog)
            dd 0, 131, 5, DRAW_FOGT, 5            ; (pfogc follows pfog: 131 words)
section .text

; rec_keep(rsi = a record's rec_d, ecx = the primitive's entries) -> rax = the record's first entry
; when it is made now (its type in [0], its words written when it has a src), else 0: the list's is
; kept.  Keeps ecx, rsi; clobbers rax, rdx, r8-r10 (and a flush, every volatile register but ecx).
rec_keep:
  push rcx
  push rbx
  sub rsp, 40
  mov eax, [g_draw_n]                             ; (room for it and those after it in this list)
  add eax, ecx
  add eax, [rsi + rec_d.room]
  cmp eax, DRAW_MAX
  jbe .room
  call vk_draw                                    ; (resets g_draw_n, counts g_draw_batch)
.room:
  mov ebx, [rsi + rec_d.rec]
  add rbx, rbp
  cmp dword [rbx], -1
  je .make
  mov edx, [rsi + rec_d.bat]
  mov eax, [g_draw_batch]
  cmp eax, [rbp + rdx]
  jne .make
  mov ecx, [rsi + rec_d.kn]                       ; (its key: as kept)
  mov r8d, [rsi + rec_d.key]
  add r8, rbp
  mov r9d, [rsi + rec_d.know]
  add r9, rbp
  test ecx, ecx
  jz .kept
.key:
  mov eax, [r9 + rcx*4 - 4]
  cmp eax, [r8 + rcx*4 - 4]
  jne .make
  dec ecx
  jnz .key
.kept:
  xor eax, eax
  jmp .out
.make:
  mov ecx, [rsi + rec_d.kn]                       ; (the key kept as it is now)
  mov r8d, [rsi + rec_d.key]
  add r8, rbp
  mov r9d, [rsi + rec_d.know]
  add r9, rbp
  test ecx, ecx
  jz .made
.keep:
  mov eax, [r9 + rcx*4 - 4]
  mov [r8 + rcx*4 - 4], eax
  dec ecx
  jnz .keep
.made:
  mov eax, [g_draw_n]                             ; (its entry: new_entries puts it there, the room
  mov [rbx], eax                                  ; checked)
  mov edx, [rsi + rec_d.bat]
  mov eax, [g_draw_batch]
  mov [rbp + rdx], eax
  mov ecx, [rsi + rec_d.ents]
  call new_entries
  mov edx, [rsi + rec_d.type]
  mov [rax], edx
  mov r8d, [rsi + rec_d.src]
  test r8d, r8d
  jz .out
  add r8, rbp
  mov r9, rax                                     ; word j at word 1 + j % 27 of entry j / 27
  mov r10d, 1
  xor ecx, ecx
.cp:
  mov edx, [r8 + rcx*4]
  mov [r9 + r10*4], edx
  inc r10d
  cmp r10d, DRAW_WORDS
  jb .cpn
  add r9, draw_t_size
  mov r10d, 1
.cpn:
  inc ecx
  cmp ecx, [rsi + rec_d.n]
  jb .cp
.out:
  add rsp, 40
  pop rbx
  pop rcx
  ret

; tlut_ensure(ecx = the triangle's entries) -> eax = this list's DRAW_TLUT record's entry, or -1 when
; the triangle has no lookup table (tx_on, tx_tl; a shadow texture has none: raster.c Tex tl).  The
; record (DRAW_TLUT_ENTS entries: gfx.inc) carries 0x2100-0x21FF (rec_keep: made again when the
; table changed, tlut_rec -1).  Keeps ecx; clobbers rax, rdx, r8-r10 (and a flush, every volatile
; register but ecx).
tlut_ensure:
  cmp dword [tx_on], 0
  je .none
  cmp dword [tx_tl], 0
  je .none
  cmp dword [tex_fmt], 6
  je .none
  push rsi
  lea rsi, [tlut_d]
  call rec_keep
  mov eax, [tlut_rec]
  pop rsi
  ret
.none:
  mov eax, -1
  ret

; ── multisampling (raster.c ms_layout, ms_fill, ms_px; docs/re-raster.md "Multisampling") ───────
; A multisample layout (0x8005's bits 11:6, c, below its bits 5:0, d) keeps its samples in the
; pixel words from c; the models keep them in vk.asm's multisample store (raster.comp's binding
; 6), its pixels' resolved colour in the colour buffers as ever.  pmode marks every record made in
; one ([18] bit 16: put tags the pixel, its samples then the buffer's) and takes its draw bank from
; 0x807C; a fill is a DRAW_MSFILL record (ms_fill), a triangle's, an edge primitive's or a glyph's
; RGB fragments each sample's (frag_words' flag 0x4000, ms_ensure's DRAW_MSST record), a polygon
; under COVGCtl bits 5:4 = 2 or 3 covering the samples inside it (poly_fill's flag 0x8000).

; ms_layout(): the multisample layout into msn (its samples, 4, 8 or 16; 0 for any other layout) and
; ms8 (RGB 8/8/8), at each write of 0x8000 or 0x8005, as raster.c ms_layout: 0x8000's bits 17:16
; name the samples (1, 2 and 3 for 4, 8 and 16), and 0x8005's bits 5:0 less its bits 11:6 are their
; colour words, 3 a sample for 12-bit colour or 3 a two for RGB 8/8/8 (CONFIRMED from ge.u's code).
; The table's decode depends on msn (td_list): a change makes td_ok 0.  Clobbers rax, rcx, rdx, r8.
ms_layout:
  xor r8d, r8d                                    ; msn | ms8 << 32
  FIELD ecx, [p8000], 16, 3
  jz .set
  mov eax, 2
  shl eax, cl                                     ; N
  mov ecx, [p8005]
  FIELD edx, ecx, 6, 63
  and ecx, 63
  sub ecx, edx                                    ; d - c, the samples' colour words
  lea edx, [rax + rax*2]
  cmp ecx, edx
  je .ok                                          ; (3 N: 12-bit colour)
  add ecx, ecx
  cmp ecx, edx
  jne .set
  bts rax, 32                                     ; (3 N / 2: RGB 8/8/8)
.ok:
  mov r8, rax
.set:
  cmp [msn], r8                                   ; (msn, then ms8)
  je .out
  mov [msn], r8
  mov dword [td_ok], 0
.out:
  ret

; ms_fill(eax = the op): a multisample layout's fill (raster.c ms_fill; .fill_prog jumps here, rsp
; as at raster_word's entry, the table decoded).  The table's entries (0x8040 on, to the last, as
; written: before imp_size) by the source lanes (INFERRED 2026-12-07 by injection: raster.c ms_fill)
; into each pixel word's value and mask: op 3 the word whole, from an even source s
; Ps[31:24]:Ps[19:12], from an odd one P(s - 1)[7:0]:Ps[27:20]; op 4 its high byte and op 6 its low
; byte, from Ps[31:24] (even) or Ps[27:20] (odd).  Then the record (gfx.inc DRAW_MSFILL): the colour
; buffers whose words the table writes (buffer b's from 4 + b x 3, or b x 2 in RGB 8/8/8, while they
; end by c), each word's value and mask; the samples' depths when the words from d are N / 2 groups
; written whole from sources 2 to 5 (32 bits) or 2 to 4 (24), one after another or a word apart (an
; 8-bit stencil's), a pair's high bytes the first's and low bytes the second's; RGB 8/8/8's stencil
; bits, sample k's in word 4 + 2 (k >> 3)'s low byte, bit k & 7; the samples' tags, words 1 and 63.
; Its rectangle the fill's: 0x4190 .. 0x4192, or for op 4 the blocks from 0x4190 (the largest
; entry's, imp_bsh) to the scissor's right edge, made twice when they wrap (.tab_go's pieces).
; Nothing when it writes no colour buffer, depth, stencil bit or tag.
ms_fill:
  push rbx
  push rsi
  push rdi
  push r12
  push r13
  push r14
  push r15
  sub rsp, 32
  mov r15d, eax                                   ; the op (and the table decoded: td_e, td_n, td_mx)
  lea rsi, [msf_wv]
  lea rdi, [msf_wm]
  xor eax, eax
  mov ecx, 64
.zero:
  mov [rsi + rcx*4 - 4], eax
  mov [rdi + rcx*4 - 4], eax
  dec ecx
  jnz .zero
  lea rdx, [msf_ws]                               ; (each word's source: -1, not written whole)
  mov rax, -1
  mov ecx, 8
.wsz:
  mov [rdx + rcx*8 - 8], rax
  dec ecx
  jnz .wsz
  xor ecx, ecx                                    ; entry k
  lea r8, [td_e]
  lea r9, [psrc]
.ent:
  movzx r13d, word [r8 + rcx*2]                   ; the entry, inverted
  FIELD r10d, r13d, 3, [imp_wm]                   ; its word: bits 11:3 & imp_wm (imp_word)
  mov eax, r13d                                   ; its source s, bits 2:0
  and eax, 7
  mov edx, [r9 + rax*4]                           ; Ps
  mov r11d, eax
  and r11d, 6
  mov r11d, [r9 + r11*4]                          ; P(s & 6)
  test eax, 1
  jnz .odd
  mov eax, edx                                    ; even: the byte Ps[31:24], the word that and
  shr eax, 24                                     ; Ps[19:12]
  mov r14d, eax
  shl eax, 8
  shr edx, 12
  movzx edx, dl
  or eax, edx
  jmp .op
.odd:
  shr edx, 20                                     ; odd: the byte Ps[27:20], the word P(s - 1)[7:0]
  movzx edx, dl                                   ; and that
  mov r14d, edx
  movzx eax, r11b
  shl eax, 8
  or eax, edx
.op:
  FIELD edx, r13d, 12, 7                          ; the op, bits 14:12
  cmp edx, 3
  jne .op4
  mov [rsi + r10*4], eax                          ; 3: the word whole
  mov dword [rdi + r10*4], 0xffff
  mov edx, r13d                                   ; (and its source: the depth's groups)
  and edx, 7
  lea rax, [msf_ws]
  mov [rax + r10], dl
  jmp .next
.op4:
  cmp edx, 4
  jne .op6
  mov eax, [rsi + r10*4]                          ; 4: its high byte
  movzx eax, al
  shl r14d, 8
  or eax, r14d
  mov [rsi + r10*4], eax
  or dword [rdi + r10*4], 0xff00
  jmp .next
.op6:
  cmp edx, 6
  jne .next
  mov eax, [rsi + r10*4]                          ; 6: its low byte
  and eax, 0xff00
  or eax, r14d
  mov [rsi + r10*4], eax
  or dword [rdi + r10*4], 0xff
.next:
  inc ecx
  cmp ecx, [td_n]
  jb .ent
  mov eax, [td_mx]                                ; the largest block (imp_block)
  mov [msf_mx], eax
  ; the colour buffers written: buffer b's cw words from 4 + b cw, while they end by c; any of them
  ; (RGB 8/8/8: the first's high byte, B, or the second, G:R)
  FIELD r13d, [p8005], 6, 63                      ; c
  mov r11d, 3                                     ; cw
  cmp dword [ms8], 0
  je .cw
  mov r11d, 2
.cw:
  xor ebx, ebx                                    ; the buffers
  xor ecx, ecx
.buf:
  mov eax, ecx
  imul eax, r11d
  add eax, 4                                      ; w0
  lea edx, [rax + r11]
  cmp edx, r13d
  ja .bufs
  mov edx, [rdi + rax*4]
  cmp dword [ms8], 0
  je .b12
  and edx, 0xff00
  or edx, [rdi + rax*4 + 4]
  jmp .bw
.b12:
  or edx, [rdi + rax*4 + 4]
  or edx, [rdi + rax*4 + 8]
.bw:
  test edx, edx
  jz .bn
  bts ebx, ecx
.bn:
  inc ecx
  cmp ecx, 2
  jb .buf
.bufs:
  mov [msf_bufs], ebx
  ; the record's template: [5] N | ms8 << 8 | the buffers << 16 | 0x100000 the depth, [6 + 3 b + k]
  ; buffer b's word k, its value | mask << 16, [12] the stencil bits (sample k's value in bit k,
  ; written in 16 + k), [13] / [14] the store's size; entry 1's [1 + k] sample k's depth
  lea r10, [msf_t]
  xor eax, eax
  mov ecx, 2 * DRAW_WORDS
.tz:
  mov [r10 + rcx*4 - 4], eax
  dec ecx
  jnz .tz
  mov dword [r10], DRAW_MSFILL
  xor ecx, ecx                                    ; b
.tb:
  bt ebx, ecx
  jnc .tbn
  xor edx, edx                                    ; k
.tk:
  mov eax, ecx
  imul eax, r11d
  lea eax, [rax + rdx + 4]                        ; the word: 4 + b cw + k
  mov r8d, [rdi + rax*4]
  shl r8d, 16
  or r8d, [rsi + rax*4]
  lea eax, [rcx + rcx*2]
  lea eax, [rax + rdx + 6]
  mov [r10 + rax*4], r8d
  inc edx
  cmp edx, r11d
  jb .tk
.tbn:
  inc ecx
  cmp ecx, 2
  jb .tb
  ; the depth: from d, N / 2 groups of words written whole from sources 2 to 5 (32 bits) or 2, 3
  ; and 4 (24) in turn, a group two samples' depths, one after another, or a word apart with an
  ; 8-bit stencil (raster.c ms_fill): the widths 32 and 24, each with the strides gw and gw + 1
  mov r8d, [p8005]
  and r8d, 63                                     ; d
  lea r12, [msf_ws]
  mov r14d, 32                                    ; the depth's bits: 32, then 24
.zbits:
  mov r9d, r14d
  shr r9d, 3                                      ; a group's words, gw: 4 or 3
  mov r11d, r9d                                   ; the stride: gw, then gw + 1
.zst:
  xor ecx, ecx                                    ; the group g
.zgc:
  mov eax, [msn]
  shr eax, 1
  cmp ecx, eax
  jae .zfound                                     ; (every group's words as they should be)
  mov eax, ecx
  imul eax, r11d
  add eax, r8d                                    ; its first word
  xor r13d, r13d                                  ; k
.zkc:
  lea edx, [rax + r13]
  cmp edx, 64
  jae .znext
  cmp dword [rdi + rdx*4], 0xffff
  jne .znext
  movzx ebx, byte [r12 + rdx]
  lea edx, [r13 + 2]
  cmp ebx, edx                                    ; (word k from source 2 + k)
  jne .znext
  inc r13d
  cmp r13d, r9d
  jb .zkc
  inc ecx
  jmp .zgc
.znext:
  inc r11d                                        ; the next stride, or the next width
  lea eax, [r9 + 1]
  cmp r11d, eax
  jbe .zst
  sub r14d, 8
  cmp r14d, 24
  jae .zbits
  xor r14d, r14d                                  ; (no depth)
  jmp .zdone
.zfound:
  mov [msf_gs], r11d
  xor ecx, ecx                                    ; the pair g
.zg:
  mov eax, [msn]
  shr eax, 1
  cmp ecx, eax
  jae .zdone
  mov eax, ecx
  imul eax, [msf_gs]
  add eax, r8d                                    ; its first word, d + g x the stride
  xor r11d, r11d                                  ; sample 2 g's depth: the high bytes
  xor edx, edx                                    ; sample 2 g + 1's: the low bytes
  xor r13d, r13d
.zk:
  lea ebx, [rax + r13]
  mov r12d, [rsi + rbx*4]
  shl r11d, 8
  FIELD ebx, r12d, 8, 0xff
  or r11d, ebx
  shl edx, 8
  movzx r12d, r12b
  or edx, r12d
  inc r13d
  cmp r13d, r9d
  jb .zk
  cmp r14d, 24                                    ; (24 bits: the depth's top, as the 32-bit
  jne .z32                                        ; depth the model keeps)
  shl r11d, 8
  shl edx, 8
.z32:
  lea ebx, [rcx + rcx]
  mov [r10 + DRAW_WORDS*4 + 4 + rbx*4], r11d
  mov [r10 + DRAW_WORDS*4 + 8 + rbx*4], edx
  inc ecx
  jmp .zg
.zdone:
  ; the stencil bits (RGB 8/8/8): sample k's in word 4 + 2 (k >> 3)'s low byte, bit k & 7
  xor r11d, r11d
  cmp dword [ms8], 0
  je .sdone
  xor ecx, ecx
.sk:
  cmp ecx, [msn]
  jae .sdone
  mov eax, ecx
  shr eax, 3
  lea eax, [rax*2 + 4]
  test dword [rdi + rax*4], 0xff
  jz .skn
  mov edx, [rsi + rax*4]
  mov ebx, ecx
  and ebx, 7
  shrx edx, edx, ebx
  and edx, 1
  shl edx, cl
  or r11d, edx
  lea ebx, [rcx + 16]
  bts r11d, ebx
.skn:
  inc ecx
  jmp .sk
.sdone:
  mov [r10 + MSF_STEN*4], r11d
  ; the samples' tags (raster.c ms_fill): word 1's low byte samples 0-7's and word 63's 8-15's, a bit
  ; each, 0 set: a clear writes 0xFF, glTagSampleBufferSGIX 0
  movzx eax, byte [rsi + 1*4]
  movzx edx, byte [rsi + 63*4]
  shl edx, 8
  or eax, edx
  movzx ecx, byte [rdi + 1*4]                     ; (those written, of the layout's samples)
  movzx edx, byte [rdi + 63*4]
  shl edx, 8
  or ecx, edx
  mov edx, 1
  mov r8d, [msn]
  shlx edx, edx, r8d
  dec edx
  and ecx, edx
  andn eax, eax, ecx                              ; (and of those the ones set)
  shl ecx, 16
  or eax, ecx
  mov [r10 + MSF_TAGS*4], eax
  or r11d, eax
  mov eax, [msf_bufs]                             ; (nothing written: nothing drawn)
  or eax, r14d
  or eax, r11d
  jz .out
  mov eax, [ms8]
  shl eax, 8
  or eax, [msn]
  mov edx, [msf_bufs]
  shl edx, 16
  or eax, edx
  test r14d, r14d
  jz .f5
  or eax, 0x100000
.f5:
  mov [r10 + 5*4], eax
  mov eax, [g_mss_w]
  mov [r10 + 13*4], eax
  mov eax, [g_mss_h]
  mov [r10 + 14*4], eax
  ; the rectangle
  test r15d, 4
  jnz .blocks
  mov ecx, [px0]
  call raster_unx
  mov esi, eax
  mov ecx, [px1]
  call raster_unx
  mov edi, eax
  call .rec
  jmp .out
.blocks:
  FIELD ecx, [rword + 0x4d*8], 12, 0xfff          ; the scissor's right edge
  call raster_unx
  mov r13d, eax
  mov ecx, [px0]
  and ecx, 0x1fff
  call raster_unx
  mov esi, eax                                    ; x0
  mov eax, esi
  mov ecx, [msf_mx]                               ; the blocks from x0, wrapping round the
  call blk_span                                   ; screen: x0 .. xmax, then 0 .. the rest
  mov edi, eax
  test edx, edx
  js .one
  mov ebx, edx
  cmp edi, r13d
  cmovg edi, r13d
  call .rec
  xor esi, esi
  mov edi, ebx
.one:
  cmp edi, r13d
  cmovg edi, r13d
  call .rec
.out:
  add rsp, 32
  pop r15
  pop r14
  pop r13
  pop r12
  pop rdi
  pop rsi
  pop rbx
  ret
.rec:                                             ; (esi = x0, edi = x1: one record, the template's
  sub rsp, 40                                     ; words but [18], new_entries' clip test, and [19],
  mov ecx, 2                                      ; the buffer its samples' tags go by: a read's)
  call new_entries
  lea rdx, [msf_t]
  xor ecx, ecx
.rc:
  cmp ecx, 18
  je .rcs
  mov r8d, [rdx + rcx*4]
  mov [rax + rcx*4], r8d
.rcs:
  inc ecx
  cmp ecx, 2 * DRAW_WORDS
  jb .rc
  mov ecx, [rbuf]
  mov [rax + draw_t.buf], ecx
  mov [rax + 1*4], esi
  mov r8d, [py0]
  mov [rax + 2*4], r8d
  mov [rax + 3*4], edi
  mov r8d, [py1]
  mov [rax + 4*4], r8d
  add rsp, 40
  ret

; ms_ensure(ecx = the primitive's entries) -> eax = this list's DRAW_MSST record's entry (gfx.inc), or
; -1 when the primitive's fragments aren't a multisample layout's (msn 0, or a colour index or a
; plane draw: raster.c frag_px).  The record carries the layout's samples and RGB 8/8/8, MaskSel1-4
; (registers 0x47, 0x4E, 0x52, 0x53: the samples' places, raster.c ms_pos), the store's size
; (vof.asm g_mss_w, g_mss_h), the alpha-to-mask table, the sample masks and alpha to one
; (passthroughs 0x4160-0x4167, 0x4180-0x4181 and 0x418F bit 1: raster.c's ms header); it is made
; (rec_keep, first of the four) when the list has none or what it carries changed (those
; passthroughs: msst_rec -1; MaskSel1-4 and the layout, its key).  Keeps ecx; clobbers rax, rdx,
; r8-r10 (and a flush, every volatile register but ecx).
ms_ensure:
  cmp dword [msn], 0
  je .none
  cmp dword [cimode], 0
  jne .none
  cmp dword [ci_a], 2
  je .none
  push rsi
  mov eax, [rword + 0x47*8]                       ; its key now: MaskSel1-4, msn | ms8 << 8
  mov [msst_now], eax
  mov eax, [rword + 0x4e*8]
  mov [msst_now + 4], eax
  mov eax, [rword + 0x52*8]
  mov [msst_now + 8], eax
  mov eax, [rword + 0x53*8]
  mov [msst_now + 12], eax
  mov eax, [ms8]
  shl eax, 8
  or eax, [msn]
  mov [msst_now + 16], eax
  lea rsi, [msst_d]
  call rec_keep
  test rax, rax
  jz .out
  mov edx, [msst_key + 16]                        ; made now: [1] msn | ms8 << 8, [2..5]
  mov [rax + 1*4], edx                            ; MaskSel1-4, [6..7] the store's size
  mov edx, [msst_key]
  mov [rax + 2*4], edx
  mov edx, [msst_key + 4]
  mov [rax + 3*4], edx
  mov edx, [msst_key + 8]
  mov [rax + 4*4], edx
  mov edx, [msst_key + 12]
  mov [rax + 5*4], edx
  mov edx, [g_mss_w]
  mov [rax + 6*4], edx
  mov edx, [g_mss_h]
  mov [rax + 7*4], edx
  mov r8d, -1                                     ; [8..15] the alpha-to-mask table, [16..17] the
  xor r10d, r10d                                  ; sample masks; [1] bit 10 when any isn't all ones
.mk_tab:                                          ; (raster.c frag_begin's msmk; r10d: ecx is kept)
  lea r9, [p4160]
  mov edx, [r9 + r10*4]
  mov [rax + 8*4 + r10*4], edx
  and r8d, edx
  inc r10d
  cmp r10d, 8
  jb .mk_tab
  mov edx, [p4180]
  mov [rax + 16*4], edx
  and r8d, edx
  mov edx, [p4180 + 4]
  mov [rax + 17*4], edx
  and r8d, edx
  cmp r8d, -1
  je .mk_all
  or dword [rax + 1*4], 0x400
.mk_all:
  test dword [p418f], 2                           ; [1] bit 9: alpha to one (0x418F bit 1)
  jz .out
  or dword [rax + 1*4], 0x200
.out:
  mov eax, [msst_rec]
  pop rsi
  ret
.none:
  mov eax, -1
  ret

; texf_ensure(ecx = the triangle's entries) -> eax = this list's DRAW_TEXF record's entry, or -1 when
; the triangle has no sharpen or detail (tx_on, tex_lf bits 4:3).  The record (3 entries: gfx.inc)
; carries 0x2080-0x20BF, sharpen's table and then detail's, and the detail texture's place
; (tex_dplace); it is made (rec_keep) when the list has none, the tables changed since (texf_rec -1)
; or the detail's place did (its key).  Keeps ecx; clobbers rax, rdx, r8-r10 (and a flush, every
; volatile register but ecx).
texf_ensure:
  cmp dword [tx_on], 0
  je .none
  test dword [tex_lf], 0x18
  jz .none
  push rsi
  lea rsi, [texf_d]
  call rec_keep
  mov eax, [texf_rec]
  pop rsi
  ret
.none:
  mov eax, -1
  ret

; fog_ensure(ecx = the triangle's entries) -> eax = this list's fog record's entry, or -1 when the
; triangle isn't fogged (raster.c poly / fog_px: 0x4184 bits 9:8 = 3 with bits 1:0 = 1, RGB, not the
; popup planes).  The record (DRAW_FOGT, 5 entries: gfx.inc) carries the table (0x4000-0x407F) and
; the colour (0x4188-0x418A) (rec_keep: word 0 of each entry is its type, the passes skip type 0 and
; DRAW_FOGT; made again when they changed, fog_rec -1).  Keeps ecx; clobbers rax, rdx, r8-r10, xmm0
; (and a flush, every volatile register but ecx).
fog_ensure:
  mov eax, [p4184]
  and eax, 0x303
  cmp eax, 0x301
  jne .none
  cmp dword [cimode], 0
  jne .none
  cmp dword [ci_a], 2
  je .none
  push rsi
  lea rsi, [fog_d]
  call rec_keep
  mov eax, [fog_rec]
  pop rsi
  ret
.none:
  mov eax, -1
  ret

; lop_bits() -> eax = a triangle's or an edge's logic op for its record's [18] (gfx.inc): 0x800 |
; op << 12, or 0 for none, from the 0x8044 list's decode (td_list: lt_lop, which has the rule).  In
; the plane state (ci_a 2) too, on the planes' value (raster.comp plane_put; INFERRED 2026-12-06,
; probe xp1: X's GXxor in the overlay and popup visuals and IRIS GL's logicop in OVERDRAW have the
; op in the function entry; until then none there).  Keeps every other register.
lop_bits:
  call tab_dec
  mov eax, [lt_lop]
  ret

; blend_factor(ecx = a factor entry, inverted) -> eax = its BF_* (raster.c blend_factor, which has
; the rule): bits 13:12 the use (0 zero, 2 the operand, 3 one minus it), 11:8 the operand (0 / 2
; source / destination alpha, 1 / 3 source / destination colour, under every equation: until
; 2026-12-11 0 and 2 were exchanged under reverse subtract, as IRIX 5.3's ge.u sends them; 0xC /
; 0xD constant alpha / colour; 6 none).  Clobbers ecx, edx.
blend_factor:
  FIELD edx, ecx, 12, 3                           ; the use
  xor eax, eax
  test edx, edx
  jz .bf_out                                      ; (BF_ZERO)
  shr ecx, 8
  and ecx, 15                                     ; the operand
  cmp ecx, 6
  jne .bf_op
  cmp edx, 3                                      ; none: one minus it = BF_ONE, else BF_ZERO
  jne .bf_out
  mov eax, 1
  ret
.bf_op:
  mov eax, 4                                      ; 0 BF_SA
  test ecx, ecx
  jz .bf_use
  mov eax, 2                                      ; 1 BF_SC
  cmp ecx, 1
  je .bf_use
  mov eax, 6                                      ; 2 BF_DA
  cmp ecx, 2
  je .bf_use
  mov eax, 8                                      ; 3 BF_DC
  cmp ecx, 3
  je .bf_use
  mov eax, 13                                     ; 0xC BF_CA
  cmp ecx, 0xc
  je .bf_use
  mov eax, 11                                     ; 0xD BF_CC
  cmp ecx, 0xd
  je .bf_use
  mov eax, 1                                      ; (an operand never seen: BF_ONE)
  ret
.bf_use:
  cmp edx, 3
  jne .bf_out
  inc eax                                         ; one minus it
.bf_out:
  ret

; raw_on() -> ZF clear when the triangle is a raw write of the depth (raw_depth's test: 0x8000 bit
; 21 with 0x8005's word field, bits 17:12, not 0 and on the depth's first word, 5:0).  Keeps every
; register; the flags change.
raw_on:
  push rcx
  push rdx
  test dword [p8000], 0x200000                    ; (clear: ZF set, no)
  jz .out
  mov ecx, [p8005]
  FIELD edx, ecx, 12, 63                          ; (0: ZF set, no)
  jz .out
  and ecx, 63
  cmp ecx, edx
  sete cl
  test cl, cl                                     ; (ZF clear when they match)
.out:
  pop rdx
  pop rcx
  ret

; raw_depth(eax = the depth mode) -> eax: a raw write of the depth (raster.c raw_depth, whose
; comment has the decoding, INFERRED by injection): 0x8000 bit 21 with 0x8005's word field (17:12;
; 15:12 until 2026-12-07, which held every small pixel's words) on the depth's first word (5:0).
; The triangle then stores the value its A, B and G start planes carry at every pixel it covers,
; with no compare and no colour: zs = D << 12, no steps, the depth on with compare 7 and the write,
; wbuf 3.  Otherwise eax as it was.  Keeps every other register.
raw_depth:
  test dword [p8000], 0x200000
  jz .no
  push rcx
  push rdx
  push rsi
  mov ecx, [p8005]
  FIELD edx, ecx, 12, 63
  jz .out
  and ecx, 63
  cmp ecx, edx
  jne .out
  lea rsi, [rword]
  mov rcx, [rsi + 0x20*8]                         ; A's start bits 21:8 = D 31:18
  shr rcx, 25 + 8
  and ecx, 0x3fff
  shl ecx, 18
  mov rdx, [rsi + 0x1d*8]                         ; B's 19:10 = D 17:8
  shr rdx, 25 + 10
  and edx, 0x3ff
  shl edx, 8
  or ecx, edx
  mov rdx, [rsi + 0x1a*8]                         ; G's 21:14 = D 7:0
  shr rdx, 25 + 14
  movzx edx, dl
  or ecx, edx
  movsxd rcx, ecx                                 ; (signed, as the depth)
  shl rcx, 12
  mov [zs], rcx
  mov qword [zdx], 0
  mov qword [zdy], 0
  mov dword [wbuf], 3
  and eax, ~0x1f
  or eax, 0x1f                                    ; on, compare 7 (bits 3:1), write (bit 4)
.out:
  pop rsi
  pop rdx
  pop rcx
.no:
  ret

; tri_setup(): the triangle's edges (raster.c tri_setup, whose header has the fit): E1-E3 at the
; start pixel (0x0C / 0x0F / 0x12, 34-bit) and their slopes' integer fields a (24:0) and b
; (47:25); pl_sg = the sign of E1's b (of E1 itself when it has no steps at all), pl_cdir +1 for an
; even x0.  eax = 0 (nothing drawn) when E1's b is 0 and its a or value isn't.  Clobbers rax, rcx,
; rdx, rsi, rdi, r8.
tri_setup:
  lea rsi, [rword]
  mov rax, [rsi + 0x0c*8]
  SX34 rax
  mov [te_v], rax
  mov rax, [rsi + 0x0f*8]
  SX34 rax
  mov [te_v + 8], rax
  mov rax, [rsi + 0x12*8]
  SX34 rax
  mov [te_v + 16], rax
  xor ecx, ecx
  lea rdi, [slope_regs]
.sl:
  movzx eax, byte [rdi + rcx]
  mov rax, [rsi + rax*8]
  mov rdx, rax
  shl rdx, 39
  sar rdx, 39                                     ; a: 24:0
  lea r8, [te_a]
  mov [r8 + rcx*8], rdx
  shl rax, 16
  sar rax, 16 + 25                                ; b: 47:25
  lea r8, [te_b]
  mov [r8 + rcx*8], rax
  inc ecx
  cmp ecx, 3
  jb .sl
  mov rax, [te_b]
  test rax, rax
  jnz .sg                                         ; sg: E1's b
  cmp qword [te_a], 0                             ; no row step: only a first edge with no steps at
  jne .no                                         ; all, E1 itself then giving the direction (ge.u's
  mov rax, [te_v]                                 ; clears of a window cut into more than 12
  test rax, rax                                   ; rectangles: raster.c tri_setup)
  jz .no
.sg:
  mov ecx, 1
  mov edx, -1
  cmovl ecx, edx
  mov [pl_sg], ecx
  mov eax, [pl_x0]                                ; c: +1 for an even x0
  and eax, 1
  add eax, eax
  neg eax
  inc eax
  mov [pl_cdir], eax
  mov eax, 1
  ret
.no:
  xor eax, eax
  ret

; tri_rows(): narrows poly_fill's box, rows r12d .. r13d and columns r14d .. r15d, to the
; triangle's, by its corners: the edge lines' pairwise crossings (the vertices, whatever the x16
; scales), in doubles.  In screen steps edge i is Ai dx + Bi dy = -Vi, A = c a, B = sg b, and edges
; i and j (0 1, 1 2, 2 0) cross at
;     dy = (Vi Aj - Vj Ai) / det, dx = (Vj Bi - Vi Bj) / det, det = Ai Bj - Aj Bi.
; The rows are the corners' widened by a row (raster.c tri_rows); parallel edges leave the box as it
; is.  Then, when the corners are sure, the rows and the columns are the corners' widened by 9/16 of
; a pixel (2026-12-11, half a pixel until 2026-12-20): enough for the pixels, and for the samples of a
; smooth or a multisampled triangle, which lie within 1/2 of a pixel of its middle in x and y (a
; multisampled one's places reach the pixel's edge: raster.c ms_pos), with the corners' error over.
; The box says which tiles get the record and
; which pixels look at its edges (bin.comp, raster.comp), so a closer one draws the same, sooner.
; The corners are sure when
;   - they are the triangle's: what is inside the three edges is the piece of the plane between them,
;     not one that goes on past them.  So at each corner the third edge is inside: edge k's value
;     there is D / det k, D the sum of the three Vk det k (det k that of the two other edges), and its
;     sign must be t's (raster.c tri_span: sg for E1, -sg for E2 and E3).  D's sign is certain when
;     |D| is over 1e-12 of the sum of the three's sizes;
;   - no two edges are nearly parallel: |det| >= 65536.  The numerators, under 2^59, come out within
;     32 of what they are, so a corner is then within 1/2000 of a pixel of where it is.
; Clobbers rax, ymm0-ymm5.
tri_rows:
  vmovdqa ymm5, [te_lanes]
  vpand ymm0, ymm5, [te_a]
  vpand ymm1, ymm5, [te_b]
  vpand ymm2, ymm5, [te_v]
  vmovdqa ymm5, [te_m53]                          ; (64-bit integers, under 2^51 -> doubles)
  vpaddq ymm0, ymm0, ymm5
  vpaddq ymm1, ymm1, ymm5
  vpaddq ymm2, ymm2, ymm5
  vsubpd ymm0, ymm0, ymm5
  vsubpd ymm1, ymm1, ymm5
  vsubpd ymm2, ymm2, ymm5                         ; ymm2 = Vi
  vcvtsi2sd xmm3, xmm3, dword [pl_cdir]
  vbroadcastsd ymm3, xmm3
  vmulpd ymm0, ymm0, ymm3                         ; ymm0 = Ai
  vcvtsi2sd xmm3, xmm3, dword [pl_sg]
  vbroadcastsd ymm3, xmm3
  vmulpd ymm1, ymm1, ymm3                         ; ymm1 = Bi
  vpermpd ymm3, ymm0, 0xc9                        ; ymm3 = Aj, ymm4 = Bj (lanes 1, 2, 0)
  vpermpd ymm4, ymm1, 0xc9
  vmulpd ymm5, ymm3, ymm1
  vmovupd [te_det], ymm5
  vmulpd ymm5, ymm0, ymm4
  vsubpd ymm5, ymm5, [te_det]
  vmovupd [te_det], ymm5                          ; det
  vmulpd ymm3, ymm3, ymm2                         ; Vi Aj
  vmulpd ymm4, ymm4, ymm2                         ; Vi Bj
  vpermpd ymm5, ymm2, 0xc9                        ; Vj
  vmulpd ymm0, ymm0, ymm5
  vsubpd ymm3, ymm3, ymm0                         ; Vi Aj - Vj Ai
  vmulpd ymm1, ymm1, ymm5
  vsubpd ymm1, ymm1, ymm4                         ; Vj Bi - Vi Bj
  vmovupd ymm5, [te_det]
  vblendpd ymm5, ymm5, [te_ones], 8               ; (the fourth lane: 0 / 1)
  vxorpd xmm0, xmm0, xmm0
  vcmpeqpd ymm0, ymm0, ymm5
  vmovmskpd eax, ymm0
  test eax, eax
  jnz .ret                                        ; (parallel edges)
  vdivpd ymm3, ymm3, ymm5                         ; ymm3 = dy
  vdivpd ymm1, ymm1, ymm5                         ; ymm1 = dx
  vextractf128 xmm0, ymm3, 1
  vunpckhpd xmm4, xmm3, xmm3
  vminsd xmm5, xmm3, xmm4
  vmaxsd xmm3, xmm3, xmm4
  vminsd xmm5, xmm5, xmm0                         ; the lowest
  vmaxsd xmm3, xmm3, xmm0                         ; the highest
  vucomisd xmm5, [te_lim]                         ; (wholly off any screen: no rows)
  ja .none
  vucomisd xmm3, [te_mlim]
  jb .none
  vmaxsd xmm5, xmm5, [te_mlim]
  vminsd xmm3, xmm3, [te_lim]
  vunpcklpd xmm4, xmm5, xmm3
  vmovupd [te_rows], xmm4
  vroundsd xmm5, xmm5, xmm5, 9                    ; floor
  vroundsd xmm3, xmm3, xmm3, 10                   ; ceil
  vcvttsd2si eax, xmm5
  add eax, [pl_y0]
  dec eax
  cmp r12d, eax
  cmovl r12d, eax
  vcvttsd2si eax, xmm3
  add eax, [pl_y0]
  inc eax
  cmp r13d, eax
  cmovg r13d, eax
  ; are the corners sure?
  vmovupd ymm0, [te_det]
  vpermpd ymm4, ymm0, 0xc9                        ; ymm4 = det k: lane k's two other edges'
  vmulpd ymm2, ymm2, ymm4                         ; Vk det k
  vextractf128 xmm3, ymm2, 1
  vaddpd xmm5, xmm2, xmm3
  vhaddpd xmm5, xmm5, xmm5                        ; xmm5 = D
  vandpd ymm2, ymm2, [te_abs]
  vextractf128 xmm3, ymm2, 1
  vaddpd xmm2, xmm2, xmm3
  vhaddpd xmm2, xmm2, xmm2
  vmulsd xmm2, xmm2, [te_dtol]
  vandpd xmm3, xmm5, [te_abs]
  vucomisd xmm3, xmm2
  jbe .ret
  vbroadcastsd ymm5, xmm5                         ; each D det k t > 0 (as D / det k t is)
  vmulpd ymm4, ymm4, ymm5
  vcvtsi2sd xmm3, xmm3, dword [pl_sg]
  vbroadcastsd ymm3, xmm3
  vmulpd ymm4, ymm4, ymm3
  vxorpd ymm4, ymm4, [te_tsg]
  vxorpd xmm3, xmm3, xmm3
  vcmpgtpd ymm4, ymm4, ymm3
  vandpd ymm0, ymm0, [te_abs]                     ; and each |det| >= 65536
  vcmpgepd ymm0, ymm0, [te_dmin]
  vandpd ymm0, ymm0, ymm4
  vmovmskpd eax, ymm0
  and eax, 7
  cmp eax, 7
  jne .ret
  ; the columns: ceil(the lowest - 9/16) .. floor(the highest + 9/16)
  vextractf128 xmm0, ymm1, 1
  vunpckhpd xmm4, xmm1, xmm1
  vminsd xmm5, xmm1, xmm4
  vmaxsd xmm3, xmm1, xmm4
  vminsd xmm5, xmm5, xmm0
  vmaxsd xmm3, xmm3, xmm0
  vucomisd xmm5, [te_lim]
  ja .none
  vucomisd xmm3, [te_mlim]
  jb .none
  vmaxsd xmm5, xmm5, [te_mlim]
  vminsd xmm3, xmm3, [te_lim]
  vmovsd xmm0, [te_mg]
  vsubsd xmm5, xmm5, xmm0
  vaddsd xmm3, xmm3, xmm0
  vroundsd xmm5, xmm5, xmm5, 10                   ; ceil
  vroundsd xmm3, xmm3, xmm3, 9                    ; floor
  vcvttsd2si eax, xmm5
  add eax, [pl_x0]
  cmp r14d, eax
  cmovl r14d, eax
  vcvttsd2si eax, xmm3
  add eax, [pl_x0]
  cmp r15d, eax
  cmovg r15d, eax
  ; and the rows
  vmovupd xmm5, [te_rows]
  vunpckhpd xmm3, xmm5, xmm5
  vsubsd xmm5, xmm5, xmm0
  vaddsd xmm3, xmm3, xmm0
  vroundsd xmm5, xmm5, xmm5, 10
  vroundsd xmm3, xmm3, xmm3, 9
  vcvttsd2si eax, xmm5
  add eax, [pl_y0]
  cmp r12d, eax
  cmovl r12d, eax
  vcvttsd2si eax, xmm3
  add eax, [pl_y0]
  cmp r13d, eax
  cmovg r13d, eax
.ret:
  vzeroupper
  ret
.none:
  mov r12d, 1
  xor r13d, r13d
  vzeroupper
  ret

; frag_tex(): the texture a triangle or an edge primitive draws with (raster.c frag_begin: tex_on,
; tex_fmt, tex_env, tex_setup): tx_on, tx_label, tx_env and tex_fmt, and tex_setup's planes from the
; start pixel in the scan's directions (pl_cdir, pl_sg).  0x7200 is the texture's type, 3, 4, 5, 6,
; 8, 9, 0xC or 0xE; never written, the 0x8044 list says, with the font's format (a kind-0xD
; entry).  Clobbers rax, rcx, rdx, r8-r11; a new download (tex_decode: vk_draw, vk_tex), every
; volatile register.
frag_tex:
  sub rsp, 40                                     ; (aligned for tex_setup's vk_draw)
  mov dword [tx_persp], 0
  mov dword [tex_t3], 0
  mov dword [tex_bc], 0
  mov dword [tx_tl], 0
  mov dword [tx_sel], 0
  mov dword [tx_on], 0                            ; textured (raster.c tex_fmt, tex_on): 0x7200 is the
  mov dword [tx_label], 0                         ; texture's type, 3-6, 8, 9, 0xC or 0xE; never
  call tab_dec                                    ; written, the 0x8044 list says, with the font's
  mov edx, [lt_texd]                              ; format: edx = it holds a kind-0xD entry (td_list)
  mov ecx, [p7200]
  cmp dword [p7200w], 0                           ; (written, 0 too: raster.c PTSET)
  jne .txfmt
  test edx, edx
  jz .notex
  mov ecx, 3
  jmp .txgo
.txfmt:
  mov eax, ecx                                    ; 0x200 | the format: a 3D texture (raster.c tex_3d,
  and eax, 0xf00                                  ; tex_fmt), its format the low byte; 0x100 | the
  cmp eax, 0x500                                  ; format a bicubic one (tex_bc), 0x500 a bicubic
  jne .txfmtbc                                    ; shadow texture: format 6 in halves
  mov dword [tex_bc], 1
  mov ecx, 6
  jmp .txgo
.txfmtbc:
  cmp eax, 0x100
  jne .txfmt3d
  and ecx, 0xff
  jz .notex
  mov dword [tex_bc], 1
  jmp .txfmt2d
.txfmt3d:
  cmp eax, 0x200
  jne .txfmt2d
  and ecx, 0xff
  jz .notex
  mov dword [tex_t3], 1
.txfmt2d:
  FIELD eax, ecx, 4, 3                            ; bits 5:4: the lookup table's mode (raster.c
                                                  ; tex_tlmode; 0x400 and the like have none), the
                                                  ; type the rest
  cmp ecx, 0x100
  jb .txtl
  xor eax, eax
.txtl:
  mov [tx_tl], eax
  and ecx, ~0x30
  cmp ecx, 0x100                                  ; TV_COMPONENT_SELECT (raster.c tex_selt, tex_selc):
  jae .txnsel                                     ; a 2D type whose bits 3:0 are 0-2, the field's
  cmp dword [tex_bc], 0                           ; kind, its place bits 7:6 = s: kinds 0 and 1
  jne .txnsel                                     ; decoded as RGBA_4 (format 7), 2 as IA_8 (3);
  cmp dword [tex_t3], 0                           ; tx_sel = 8 | IA << 2 | c, I's channel c: kind 0 s,
  jne .txnsel                                     ; kind 1 s & 2 (with A from c + 1), kind 2 0 or 3
  mov eax, ecx
  and eax, 0xf
  cmp eax, 2
  ja .txnsel
  shr ecx, 6                                      ; (ecx = s)
  cmp eax, 1
  je .txsel1
  jb .txsel0
  xor eax, eax                                    ; kind 2: IA_8's I (channel 0) or A (3)
  test ecx, 2
  jz .txsel2
  mov eax, 3
.txsel2:
  or eax, 8
  mov [tx_sel], eax
  mov ecx, 3
  jmp .txgo
.txsel1:
  and ecx, 2                                      ; kind 1: I and the A above it
  or ecx, 4
.txsel0:
  or ecx, 8
  mov [tx_sel], ecx
  mov ecx, 7
  jmp .txgo
.txnsel:
  cmp ecx, 3
  je .txgo
  cmp ecx, 4
  je .txgo
  cmp ecx, 0x400                                  ; a shadow texture (raster.c tex_fmt): format 6
  jne .txfmt5
  mov ecx, 6
  jmp .txgo
.txfmt5:
  cmp ecx, 5                                      ; RGB_5 (format 5), RGBA_4 (0x7200 6: format 7,
  je .txgo                                        ; 6 being the shadow texture's)
  cmp ecx, 6
  jne .txfmt9
  mov ecx, 7
  jmp .txgo
.txfmt9:
  cmp ecx, 8                                      ; IA_12, RGBA_8; RGB_12, RGBA_12 (raster.c tex_n)
  je .txgo
  cmp ecx, 9
  je .txgo
  cmp ecx, 0xc
  je .txgo
  cmp ecx, 0xe
  jne .notex
.txgo:
  mov [tex_fmt], ecx
  mov eax, [p4184]                                ; the environment (raster.c tex_env): 0x68 blend, 0x1C
  and eax, 0xfc                                   ; a decal of RGB, 0x54 a decal, else modulate
  xor r8d, r8d
  mov r9d, 1
  cmp eax, 0x68
  cmove r8d, r9d
  mov r9d, 2
  cmp eax, 0x1c
  cmove r8d, r9d
  mov r9d, 3
  cmp eax, 0x54
  cmove r8d, r9d
  mov [tx_env], r8d
  cmp ecx, 3                                      ; the font with GL_SRC_ALPHA, modulated: a label
  mov eax, 0                                      ; (not a selection's IA_8)
  cmove eax, edx
  xor r9d, r9d
  test r8d, r8d
  cmovnz eax, r9d
  cmp dword [tx_sel], 0
  cmovne eax, r9d
  mov [tx_label], eax
  call tex_setup
.notex:
  add rsp, 40
  ret

; frag_words(rbx = a Tri record's header, or an Edge record's fragment block, r10 = its perspective
; entry): the fragment stage's words (gfx.inc DRAW_TRI; raster.c frag_begin), from shade_setup's,
; frag_tex's and fog_ensure's state (fog_cur): the header's [5..7] the flat colour, [8] / [9] the
; start pixel (pl_x0, pl_y0), [10] the texture's and fog's flags (the caller adds the pattern's and
; a smooth polygon's), [11] / [12] the depth and stencil mode, [13] / [14] 0x4182 / 0x4183, [15] /
; [16] the texture, [17] a colour index's a, [19] 3 with no colour buffer, [20] / [21] the
; environment colour, [22..24] blending, [25..26] the colour mask, [27] the alpha test; entry 1's
; [1] / [2] sg and c and [15..27] the depth's, colours' and shadow's planes; entry 2's [1..14] the
; colour steps and the texture's planes; the perspective entry, textured in perspective.  Not the
; type, the box, the edges or the pattern's rows.  Clobbers rax, rcx, rdx, rdi, r8, r11.
frag_words:
  mov eax, [col]
  mov [rbx + 5*4], eax
  mov eax, [col + 4]
  mov [rbx + 6*4], eax
  mov eax, [col + 8]
  mov [rbx + 7*4], eax
  mov eax, [pl_x0]
  mov [rbx + 8*4], eax
  mov eax, [pl_y0]
  mov [rbx + 9*4], eax
  xor edx, edx                                    ; flags: 1 a label, 2 textured, 4 in perspective,
  cmp dword [tx_on], 0                            ; 5:4 the environment, 128 a shadow texture, 0x800
  je .f_tex                                       ; no alpha, 0x2000 fogged
  mov eax, [tex_base]
  mov [rbx + 15*4], eax
  mov eax, [tex_lf]
  mov ecx, [texf_cur]                             ; (sharpen or detail: how many entries back its
  test ecx, ecx                                   ; DRAW_TEXF record is, in bits 31:16: raster.comp
  js .f_tf                                        ; tri_texel)
  shl ecx, 16
  or eax, ecx
.f_tf:
  mov [rbx + 16*4], eax
  mov eax, [p4185 + 4]                            ; [20] / [21] the environment colour, and in [20]
  shl eax, 16                                     ; bits 15:12 the selection's code (tx_sel:
  mov ecx, [p4185]                                ; raster.comp tri_texel, tex.glsl tex_sel)
  and ecx, 0xfff
  or eax, ecx
  mov ecx, [tx_sel]
  shl ecx, 12
  or eax, ecx
  mov [rbx + 20*4], eax
  mov eax, [p4185 + 8]                            ; [21]: B, and the lookup table (raster.comp
  and eax, 0xfff                                  ; tri_texel): bits 13:12 its mode, 15:14 the
  mov ecx, [tlut_cur]                             ; format's kind (0 intensity, 1 RGB_5 or RGB_12,
  test ecx, ecx                                   ; which have no alpha, 2 another: raster.c Tex
  js .f_tl                                        ; tlk), 31:16 how many entries back its
  shl ecx, 16                                     ; DRAW_TLUT record is (tlut_ensure)
  or eax, ecx
  mov ecx, [tx_tl]
  shl ecx, 12
  or eax, ecx
  mov ecx, [tex_fmt]
  xor edx, edx
  cmp dword [tx_sel], 0                           ; (a selection: an intensity texture)
  jne .f_tk
  cmp ecx, 3
  je .f_tk
  cmp ecx, 4
  je .f_tk
  cmp ecx, 8
  je .f_tk
  inc edx
  cmp ecx, 5
  je .f_tk
  cmp ecx, 0xc
  je .f_tk
  inc edx
.f_tk:
  shl edx, 14
  or eax, edx
.f_tl:
  mov [rbx + 21*4], eax
  mov edx, [tx_env]
  shl edx, 4
  or edx, 2
  cmp dword [tex_fmt], 6                          ; a shadow texture: 128 (raster.comp tex_shadow)
  jne .f_tshadow
  or edx, 128
.f_tshadow:
  test dword [p418f], 1                           ; no alpha (passthrough 0x418F bit 0, a bind's of an
  jz .f_talpha                                    ; RGB texture): its texels' alpha 1, 0x800 (raster.c
  or edx, 0x800                                   ; Tex noalpha, INFERRED from GLQuake's status bar)
.f_talpha:
  cmp dword [tx_label], 0
  je .f_tlab
  mov edx, 1
.f_tlab:
  cmp dword [tx_persp], 0
  je .f_tex
  or edx, 4
.f_tex:
  mov eax, [fog_cur]                              ; fog: 0x2000, how many entries back its record is
  test eax, eax                                   ; in bits 31:16 (raster.comp fogged)
  js .f_fog
  shl eax, 16
  or eax, 0x2000
  or edx, eax
.f_fog:
  cmp dword [ms_cur], 0                           ; a multisample layout's fragments (raster.c ms_px):
  jl .f_ms                                        ; 0x4000, how many entries back its DRAW_MSST
  or edx, 0x4000                                  ; record is in [13] bits 31:16 (raster.comp
.f_ms:                                            ; frag)
  mov [rbx + 10*4], edx
  mov eax, [zmode]
  mov [rbx + 11*4], eax
  mov eax, [zsref]                                ; (the stencil's ref and mask: high half)
  and eax, 0xffff0000
  or eax, [tex_dims]
  or eax, [tex_clamp]
  mov [rbx + 12*4], eax
  mov eax, [palign]
  movzx eax, ax                                   ; (the pattern takes bits 4:0)
  mov ecx, [ms_cur]
  test ecx, ecx
  js .f_al
  shl ecx, 16
  or eax, ecx
.f_al:
  mov [rbx + 13*4], eax
  mov eax, [palign_y]
  mov [rbx + 14*4], eax
  mov eax, [pl_a]                                 ; (a plane draw's state: its planes, the
  cmp dword [ci_a], 2                             ; colour's R or index: raster.c put)
  je .f_plane
  cmp dword [cimode], 0
  je .f_ci
.f_plane:
  mov [rbx + draw_t.a], eax
.f_ci:
  call blend_here
  jz .f_blend
  mov eax, [bmode]
  mov [rbx + draw_t.blend], eax
  mov eax, [bk_rg]
  mov [rbx + draw_t.bk_rg], eax
  mov eax, [bk_ba]
  mov [rbx + draw_t.bk_ba], eax
.f_blend:
  call mask_here
  jz .f_mask
  mov eax, [cm_rg]
  or eax, 0x80000000
  mov [rbx + draw_t.cmask_rg], eax
  mov eax, [cm_b]
  mov [rbx + draw_t.cmask_b], eax
.f_mask:
  call atest_here                                 ; [27] the alpha test
  mov [rbx + 27*4], eax
  ; entry 1: the scan's directions, the depth plane, the colour planes' starts
  lea rdi, [rbx + draw_t_size]
  mov eax, [pl_sg]
  mov [rdi + 1*4], eax
  mov eax, [pl_cdir]
  mov [rdi + 2*4], eax
  mov rax, [zs]
  mov [rdi + 15*4], rax
  mov rax, [zdx]
  mov [rdi + 17*4], rax
  mov rax, [zdy]
  mov [rdi + 19*4], rax
  lea r11, [sh_s]                                 ; (a flat primitive's colour, x 4096: as
  xor ecx, ecx                                    ; shade_setup's flat planes)
.f_sh:
  mov rax, [r11 + rcx*8]
  cmp dword [sh_on], 0
  jne .f_sh_put
  cmp ecx, 3
  je .f_sh_put
  lea r8, [col]
  mov eax, [r8 + rcx*4]
  shl eax, 12
.f_sh_put:
  mov [rdi + 21*4 + rcx*4], eax
  inc ecx
  cmp ecx, 4
  jb .f_sh
  mov eax, [tx_r0]                                ; [25..27] a shadow texture's r (raster.comp)
  mov [rdi + 25*4], eax
  mov eax, [tx_drx]
  mov [rdi + 26*4], eax
  mov eax, [tx_dry]
  mov [rdi + 27*4], eax
  ; entry 2: the colour planes' steps, the texture plane
  lea rdi, [rbx + 2 * draw_t_size]
  xor ecx, ecx
.f_st:
  mov rax, [r11 + rcx*8 + 32]                     ; sh_dx
  mov [rdi + 1*4 + rcx*4], eax
  mov rax, [r11 + rcx*8 + 64]                     ; sh_dy
  mov [rdi + 5*4 + rcx*4], eax
  inc ecx
  cmp ecx, 4
  jb .f_st
  mov eax, [tx_u0]
  mov [rdi + 9*4], eax
  mov eax, [tx_dux]
  mov [rdi + 10*4], eax
  mov eax, [tx_duy]
  mov [rdi + 11*4], eax
  mov eax, [tx_v0]
  mov [rdi + 12*4], eax
  mov eax, [tx_dvx]
  mov [rdi + 13*4], eax
  mov eax, [tx_dvy]
  mov [rdi + 14*4], eax
  cmp dword [tx_on], 0                            ; the perspective entry: the planes, 64-bit
  je .f_out
  cmp dword [tx_persp], 0
  je .f_out
  lea r8, [tx_pl]
  xor ecx, ecx
.f_pl:
  mov rax, [r8 + rcx*8]
  mov [r10 + 1*4 + rcx*8], rax
  inc ecx
  cmp ecx, 12                                     ; (S, T, W, then R: gfx.inc)
  jb .f_pl
.f_out:
  ret

; poly_fill(): the triangle as one Tri record (gfx.inc DRAW_TRI; docs/re-renderer.md "How a list is drawn"):
; its box (the scissor's rows and columns, clipped to the screen, narrowed to the triangle's by
; tri_rows), its edge functions, planes and modes (frag_words).  raster.comp finds its pixels
; (raster.c tri_span's bounds, per pixel) and shades them (frag).
poly_fill:
  push rbx
  push rsi
  push rdi
  push r12
  push r13
  push r14
  push r15
  sub rsp, 32
  call frag_tex
  mov r12d, [pl_cy0]                              ; rows max(cy0, 0) .. min(cy1, H - 1)
  xor eax, eax
  cmp r12d, eax
  cmovl r12d, eax
  mov r13d, [pl_cy1]
  mov eax, [g_recfg + recfg.ymax]
  cmp r13d, eax
  cmovg r13d, eax
  mov r14d, [pl_cx0]                              ; columns the same way
  xor eax, eax
  cmp r14d, eax
  cmovl r14d, eax
  mov r15d, [pl_cx1]
  mov eax, [g_recfg + recfg.xmax]
  cmp r15d, eax
  cmovg r15d, eax
  call tri_rows
  cmp r12d, r13d                                  ; (no rows or no columns: nothing)
  jg .done
  cmp r14d, r15d
  jg .done
  cmp dword [wbuf], 3                             ; no colour buffer and no test: nothing at all
  jne .rec
  cmp dword [zmode], 0
  je .done
.rec:
  xor eax, eax                                    ; the pattern (tri_pat, raster.c poly): 0x418E =
  cmp dword [p418e], 3                            ; 3, or the glyph mode (neither 0 nor 3) with
  sete al                                         ; rows loaded since the last glyph
  je .patq
  cmp dword [p418e], 0
  je .patq
  cmp dword [rowfresh], 0
  setne al
.patq:
  mov [tri_pat], eax
  mov ecx, 3                                      ; the record: 3 entries, 1 more with the pattern,
  test eax, eax                                   ; 1 more with perspective
  jz .alloc
  mov ecx, 4
.alloc:
  cmp dword [tx_on], 0
  je .alloc2
  add ecx, [tx_persp]
.alloc2:
  xor edx, edx                                    ; (its fragment stage: the record's own entries)
  call frag_alloc
  mov rbx, rax
  ; the header (gfx.inc DRAW_TRI): the box, then the fragment stage's words
  mov dword [rbx + draw_t.type], DRAW_TRI
  mov [rbx + 1*4], r14d
  mov [rbx + 2*4], r12d
  mov [rbx + 3*4], r15d
  mov [rbx + 4*4], r13d
  lea r10, [rbx + 3 * draw_t_size]                ; (the perspective entry: after the pattern's)
  cmp dword [tri_pat], 0
  je .f_words
  add r10, draw_t_size
.f_words:
  call frag_words
  xor edx, edx                                    ; flags: 8 the pattern, 0x1000 smooth
  cmp dword [tri_pat], 0
  je .f_pat
  or edx, 8
.f_pat:
  mov eax, [rword + 0x46*8]                       ; a smooth polygon (COVGCtl bits 5:4 = 1): 0x1000,
  and eax, 0x30                                   ; raster.comp's coverage (raster.c tri_cover); the
  cmp eax, 0x10                                   ; box reaches its samples' pixels (tri_rows)
  jne .f_psm
  or edx, 0x1000
.f_psm:
  cmp dword [ms_cur], 0                           ; a multisample polygon (COVGCtl bits 5:4 = 2 or 3,
  jl .f_msp                                       ; u.hi 44's point- and area-sampled masks): 0x8000,
  cmp eax, 0x20                                   ; its samples inside it (raster.comp ms_cover,
  jb .f_msp                                       ; raster.c poly), in the same box
  or edx, 0x8000
.f_msp:
  or [rbx + 10*4], edx
  ; entry 1: the edge functions
  lea rdi, [rbx + draw_t_size]
  xor ecx, ecx
.f_edge:
  lea r8, [te_v]
  mov rax, [r8 + rcx*8]
  mov [rdi + 3*4 + rcx*8], rax                    ; V (64-bit)
  lea r8, [te_a]
  mov rax, [r8 + rcx*8]
  mov [rdi + 9*4 + rcx*4], eax                    ; a (25 bits)
  lea r8, [te_b]
  mov rax, [r8 + rcx*8]
  mov [rdi + 12*4 + rcx*4], eax                   ; b (23 bits)
  inc ecx
  cmp ecx, 3
  jb .f_edge
  cmp dword [tri_pat], 0                          ; the pattern: rows 0-12 in entry 2, 13-31 in
  je .done                                        ; entry 3
  lea rdi, [rbx + 2 * draw_t_size]
  lea rsi, [rows32]
  xor ecx, ecx
.f_row:
  mov eax, [rsi + rcx*4]
  mov [rdi + 15*4 + rcx*4], eax
  inc ecx
  cmp ecx, 13
  jb .f_row
  lea rdi, [rbx + 3 * draw_t_size]
.f_row3:
  mov eax, [rsi + rcx*4]
  mov [rdi + 1*4 + rcx*4 - 13*4], eax
  inc ecx
  cmp ecx, 32
  jb .f_row3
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

; mask_here() -> ZF clear when the triangle being filled is drawn under a colour mask (raster.c
; put: cm_on, RGB or a colour index's (0x800F's R bits: raster.c mask_state), not the popup
; planes).  Only the flags change.
mask_here:
  cmp dword [cm_on], 0
  je .no
  cmp dword [ci_a], 2                             ; (not equal: ZF clear)
  je .no
  ret
.no:
  cmp eax, eax                                    ; (ZF set)
  ret

; atest_here() -> eax: the triangle being filled's alpha test, a Tri's [27] (raster.c poly, raster.comp):
; 0x80000000 | passthrough 0x4197 (the func, AF_*, in 14:12; the ref in 11:0) when it is on (func not 7,
; ALWAYS), the triangle RGB, not the popup planes and not a label; 0 otherwise.  Clobbers nothing else.
atest_here:
  mov eax, [p4197]
  and eax, 0x7fff
  push rcx
  mov ecx, eax
  and ecx, 0x7000
  cmp ecx, 0x7000
  pop rcx
  je .no
  cmp dword [cimode], 0
  jne .no
  cmp dword [ci_a], 2
  je .no
  cmp dword [tx_on], 0
  je .yes
  cmp dword [tx_label], 0
  jne .no
.yes:
  or eax, 0x80000000
  ret
.no:
  xor eax, eax
  ret

; blend_here() -> ZF clear when the triangle being filled is blended (raster.c poly): bmode on,
; not textured (texel_put: a textured Tri blends by the texel's alpha), not colour index, and not
; drawing the popup planes (ci_a 2).  Only the flags change.
blend_here:
  cmp dword [bmode], 0
  je .no
  cmp dword [tx_on], 0                            ; (a label's blend is its own, unless it has no
  je .noblab                                      ; texture after all)
  cmp dword [tx_label], 0
  jne .no
.noblab:
  cmp dword [cimode], 0
  jne .no
  cmp dword [ci_a], 2                             ; (not equal: ZF clear)
  je .no
  ret
.no:
  cmp eax, eax                                    ; (ZF set)
  ret

; tex_setup(): the bound texture (tex_find), and the triangle's texture coordinates (raster.c tex_setup):
; from S / W / 4 texels (0x29 /
; 0x25; T 0x2D; 48-bit words; the GE has scaled s by the texture's width and t by its height, so
; this holds for any size) to 16.16 texels,
; S 2^14 / W0 (toward zero), at
; the start pixel and per step in its x direction (c) and its rows (sg).  When W has steps,
; tx_persp = 1 and tx_pl holds the planes, signed as those, for S / W at each pixel (raster.comp).
; tx_on = 1 when there's a texture.  Clobbers rax, rcx, rdx,
; r8-r11; a new download (tex_decode: vk_draw, vk_tex), every volatile register.
%macro SX48 1
  shl %1, 16
  sar %1, 16
%endmacro
tex_setup:
  sub rsp, 8                                      ; (keeps the stack aligned for vk_draw)
  call tex_find
  test eax, eax
  jz .nofind
  call tex_xfind                                  ; (a detail texture: its place, tex_dplace)
%ifdef RASTER_CHECK
  call tx_found
%endif
.nofind:
  add rsp, 8
  test eax, eax
  jz .out
  mov eax, [p1004]                                ; the GEs scale S, T and R down by a power of two in a
  mov ecx, eax                                    ; triangle that reaches 2^13 texels from its base, and
  and ecx, 7                                      ; tell how far here: S in bits 2:0, T in 5:3, R in 8:6
  FIELD edx, eax, 3, 7                            ; (raster.c tex_setup): a 3D texture's, a shadow
  FIELD eax, eax, 6, 7                            ; texture's less 5, its r at 5 being 2 R / W
  xor r9d, r9d
  lea r8d, [rax - 5]
  cmp dword [tex_fmt], 6
  cmovne r8d, r9d
  cmp dword [tex_t3], 0
  cmove eax, r8d
  mov r8d, ecx                                    ; such a triangle divides at every pixel (.w0)
  or r8d, edx
  or r8d, eax
  mov [tx_scaled], r8d
  mov r8d, ecx                                    ; what is past 3 comes off W instead (64 bits hold the
  cmp r8d, edx                                    ; products then): r8d = that
  cmovl r8d, edx
  cmp r8d, eax
  cmovl r8d, eax
  sub r8d, 3
  cmovs r8d, r9d
  sub ecx, r8d
  sub edx, r8d
  sub eax, r8d
  mov [tx_sh], ecx
  mov [tx_sh + 4], edx
  mov [tx_sh + 12], eax
  neg r8d
  mov [tx_sh + 8], r8d
  mov ecx, r8d
  mov rax, [rword + 0x25*8]
  call .sh
  mov r8, rax                                     ; W0
  test r8, r8
  jg .w0
  mov rax, [rword + 0x26*8]                       ; 0 or less: right in perspective, where a triangle
  SX48 rax                                        ; that the scissor cuts can start outside itself and
  mov rcx, [rword + 0x27*8]                       ; beyond its plane's horizon (raster.c tex_setup).  W
  SX48 rcx                                        ; at each pixel decides then, and the coordinates at
  or rax, rcx                                     ; the start, from a W of 1, go unused
  jz .out
  mov r8d, 1
.w0:
  xor eax, eax                                    ; (a shadow texture clamps, whatever its registers say)
  cmp dword [tex_fmt], 6
  sete al
  or eax, [tex_clamp]
  mov [tx_cl], eax
  mov r9d, 1 << 14                                ; 2^16 / 4
  lea r10, [rword + 0x29*8]                       ; S
  lea r11, [tx_u0]
  mov ecx, [tx_sh]
  call .axis
  lea r10, [rword + 0x2d*8]                       ; T
  lea r11, [tx_v0]
  mov ecx, [tx_sh + 4]
  call .axis
  mov eax, 1 << 9                                 ; R: 2 R / W in 24.8 (a shadow texture's r), or a 3D
  xor edx, edx                                    ; texture's r, R / W / 4 in 16.16 as S's (raster.c
  cmp dword [tex_t3], 0                           ; tex_setup)
  cmove r9d, eax
  cmovne edx, [tx_cl]                             ; (a 2D texture's isn't looked at: tx_cl)
  mov [tx_cl], edx
  lea r10, [rword + 0x31*8]
  lea r11, [tx_r0]
  mov ecx, [tx_sh + 12]
  call .axis
  mov rax, [rword + 0x26*8]                       ; W's steps: none, and nothing scaled or far off a
  SX48 rax                                        ; clamped texture, the stepped coordinates do
  mov rcx, [rword + 0x27*8]
  SX48 rcx
  or rax, rcx
  mov ecx, [tx_scaled]
  or rax, rcx
  jz .on
  mov dword [tx_persp], 1
  lea r11, [tx_pl]
  lea r10, [rword + 0x29*8]                       ; S
  mov ecx, [tx_sh]
  call .plane
  lea r10, [rword + 0x2d*8]                       ; T
  mov ecx, [tx_sh + 4]
  call .plane
  lea r10, [rword + 0x25*8]                       ; W
  mov ecx, [tx_sh + 8]
  call .plane
  lea r10, [rword + 0x31*8]                       ; R
  mov ecx, [tx_sh + 12]
  call .plane
.on:
  mov dword [tx_on], 1
.out:
  ret
.plane:                                           ; a plane's start, x and row steps, the words at r10
  mov rax, [r10]                                  ; times 2^ecx, into r11 (raised past them)
  call .sh
  mov [r11], rax
  mov rax, [r10 + 8]
  call .sh
  movsxd rdx, dword [pl_cdir]
  imul rax, rdx
  mov [r11 + 8], rax
  mov rax, [r10 + 16]
  call .sh
  movsxd rdx, dword [pl_sg]
  imul rax, rdx
  mov [r11 + 16], rax
  add r11, 24
  ret
; TEX_FAR b: rax, a 16.16 coordinate or step, lies past 2^b (raster.c tex_far): on a texture that
; clamps the triangle divides at every pixel (tx_scaled), as the stepped coordinates wrap at 2^15
; texels.  Clobbers rax
%macro TEX_FAR 1
  sar rax, %1
  inc rax
  cmp rax, 1
  jbe %%in
  mov eax, [tx_cl]
  or [tx_scaled], eax
%%in:
%endmacro
.axis:                                            ; the same as three dwords, each r9 / W0
  mov rax, [r10]
  call .sh
  call .m
  mov [r11], eax
  TEX_FAR 30
  mov rax, [r10 + 8]
  call .sh
  movsxd rdx, dword [pl_cdir]
  imul rax, rdx
  call .m
  mov [r11 + 4], eax
  TEX_FAR 18
  mov rax, [r10 + 16]
  call .sh
  movsxd rdx, dword [pl_sg]
  imul rax, rdx
  call .m
  mov [r11 + 8], eax
  TEX_FAR 18
  ret
.sh:                                              ; rax: a plane's 48-bit word, signed, times 2^ecx
  SX48 rax                                        ; (below 0: down; raster.c tex_pw)
  test ecx, ecx
  js .shr
  shl rax, cl
  ret
.shr:
  neg ecx
  sar rax, cl
  neg ecx
  ret
.m:                                               ; rax = rax r9 / W0, toward zero
  imul rax, r9
  cqo
  idiv r8
  ret

; tex_find() -> eax: the bound texture (raster.c tex_chain: passthrough 0x1005, 0x3010, 0x300B, 0x1011-0x101D
; and tex_fmt, or with 0x1005 clear the download at 0x600000 by its words) found in tex_ctab or decoded
; (tex_decode): eax = 1 with tex_dims, tex_last, tex_lf, tex_base and tex_cent set; 0 when there's none (1 x 1,
; a side over TEX_N_MAX, or past memory's end).  W x H: 0x1005's bits 3:0 are log2 W, bits 7:4 log2 H (perfly's
; textures, 2026-11-28: 0x7067 binds a 128 x 64, 0x9096 a 64 x 512; a square's nibbles are equal).  Clobbers
; rax, rcx, rdx, r8-r11; a new decode (vk_draw, vk_tex), every volatile register.  tex_clamp too: 0x1008 /
; 0x1009 set (raster.c tex_setup: s / t clamp to the edge) as bits 9 / 10, for a Tri's [12] and a GL record's
; [19] (not what tex_ctab knows a decode by: a clamp doesn't change the texels).  A bicubic texture (tex_bc:
; raster.c tex_chain, tex_bicubic): level 0 alone, its even columns at 0x3010, its odd ones at 0x101E's place
; (tex_klo's second), each half W / 2 x H; tex_lf's bits 4:3 3, the DRAW_TEXF record's table its filter's.
tex_find:
  xor eax, eax
  cmp dword [p1008], 0
  setne al
  xor ecx, ecx
  cmp dword [p1008 + 4], 0
  setne cl
  lea eax, [rax + rcx*2]
  xor ecx, ecx
  cmp dword [p1008 + 8], 0                        ; (r: a 3D texture's)
  setne cl
  and ecx, [tex_t3]
  lea eax, [rax + rcx*4]
  shl eax, 9
  mov [tex_clamp], eax
  mov ecx, [p1005]                                ; the texture bound (raster.c tex_chain): ecx = log2
  test ecx, ecx                                   ; W | log2 H << 4 (| a 3D texture's log2 D << 12),
  jz .by_words                                    ; edx = its level 0's index in g_texw, r10d = the
  FIELD r10d, ecx, 12, 0xf                        ; last level
  movzx ecx, cl
  cmp dword [tex_bc], 0                           ; (a bicubic texture: level 0 alone)
  je .nbc
  xor r10d, r10d
.nbc:
  cmp dword [tex_t3], 0
  je .bind2d
  FIELD eax, [p1005], 8, 15                       ; a 3D texture: log2 D, 0x1005's bits 11:8, and level
                                                  ; 0 alone (raster.c tex_chain, tex_level3)
  shl eax, 12
  or ecx, eax
  xor r10d, r10d
.bind2d:
  mov eax, [p3010]
  mov edx, eax
  and edx, 0xfffff
  add edx, edx
  test eax, 1 << 20
  jz .found
  add edx, [g_recfg + recfg.tbank]
  jmp .found
.by_words:                                        ; none: the download at 0x600000, N x N, N the
  cmp dword [tex_wn], 0                           ; largest with 2 N^2 words, up to 256 (a 3D
  je .none                                        ; texture or a bicubic one: none)
  cmp dword [tex_t3], 0
  jne .none
  cmp dword [tex_bc], 0
  jne .none
  xor r10d, r10d
  mov ecx, 1
  xor edx, edx
.ng:
  cmp ecx, TEX_N_WORDS
  jae .ngd
  lea eax, [rcx + rcx]
  imul eax, eax
  shr eax, 1
  cmp eax, [tex_wn]
  ja .ngd
  add ecx, ecx
  jmp .ng
.ngd:
  bsf ecx, ecx                                    ; (log2 N, both sides)
  mov eax, ecx
  shl eax, 4
  or ecx, eax
.found:
  mov eax, ecx                                    ; each side at most TEX_N_MAX, and not 1 x 1 (a 3D
  and eax, 15                                     ; texture's D too: not 1 x 1 x 1)
  cmp eax, TEX_N_LOG
  ja .none
  FIELD r8d, ecx, 4, 15
  cmp r8d, TEX_N_LOG
  ja .none
  or eax, r8d
  mov r8d, ecx
  shr r8d, 12
  cmp r8d, TEX_N_LOG
  ja .none
  or eax, r8d
  jz .none
  or ecx, 0x100                                   ; (bit 8: a texture, for a GL record's [19])
  mov [tex_dims], ecx
  mov r8d, edx
%assign i 0                                       ; the words it has in texture memory (tex_klo,
%rep 8                                            ; tex_khi), level by level below
  mov qword [tex_klo + i], 0
  mov qword [tex_khi + i], 0
%assign i i + 8
%endrep
  cmp dword [tex_bc], 0
  je .nbcw
  test ecx, 15                                    ; a bicubic texture: W at least 2, each half W / 2 x
  jz .none                                        ; H in memory, the odd columns' at 0x101E's offset in
  dec ecx                                         ; the bank level 0 isn't in (raster.c tex_at101e)
  xor edx, edx
  call tex_words
  inc ecx
  mov r9d, eax
  add eax, r8d
  cmp eax, [g_recfg + recfg.twords]
  ja .none
  mov [tex_klo], r8d
  mov [tex_khi], eax
  xor eax, eax
  test dword [p3010], 1 << 20
  cmovz eax, [g_recfg + recfg.tbank]              ; (bank 1's first word, or bank 0's)
  mov edx, [p101e]
  and edx, 0xfffff
  lea edx, [rax + rdx*2]
  lea eax, [rdx + r9]
  cmp eax, [g_recfg + recfg.twords]
  ja .none
  mov [tex_klo + 4], edx
  mov [tex_khi + 4], eax
  jmp .chain_ok
.nbcw:
  xor edx, edx
  call tex_words                                  ; level 0's words, as stored
  add eax, r8d
  cmp eax, [g_recfg + recfg.twords]
  ja .none
  mov [tex_klo], r8d
  mov [tex_khi], eax
  mov r11d, 1                                     ; the levels there are: no further than 1 x 1 or
.chain:                                           ; memory's end (r11d = L)
  cmp r11d, r10d
  ja .chain_ok
  mov eax, ecx                                    ; (past 1 x 1: L over both sides' log2)
  and eax, 15
  FIELD r9d, ecx, 4, 15
  cmp eax, r9d
  cmovb eax, r9d
  cmp r11d, eax
  ja .chain_cut
  mov edx, r11d
  call tex_words
  mov r9d, eax
  call tex_at
  lea edx, [rax + r9]
  lea r9d, [rdx + 2]                              ; (+ 2: an RGBA word's partner, as raster.c)
  cmp r9d, [g_recfg + recfg.twords]
  ja .chain_cut
  mov [tex_klo + r11*4], eax
  mov [tex_khi + r11*4], edx
  inc r11d
  jmp .chain
.chain_cut:
  lea r10d, [r11 - 1]
.chain_ok:
  mov [tex_last], r10d
  mov r8d, 0x18                                   ; (bicubic: bits 4:3 3, whatever 0x300B says)
  cmp dword [tex_bc], 0
  jne .lf
  mov eax, [p300b]                                ; the filter (raster.c tex_filter): bits 1:0 the
  mov r8d, eax                                    ; minification, bit 2 magnify linearly (any of
  and r8d, 3                                      ; 0x300B's bits 4:2: linear, sharpen, detail)
  mov r9d, r8d
  or r9d, 4
  test eax, 0x1c
  cmovnz r8d, r9d
  mov r9d, eax                                    ; sharpen or detail (raster.c tex_setup, tex_xmag:
  and r9d, 0x18                                   ; gfx.inc's Tri [16]): bits 4:3 1 or 2, on a 2D
  jz .lf                                          ; colour texture, with 0x300B's bits 6:5 (the
  cmp r9d, 0x18                                   ; alpha, the colour left plain), its bit 2 as bit
  je .lf                                          ; 7 (detail's ADD) and its bits 11:9 as 14:12 (the
  cmp dword [tex_t3], 0                           ; detail's level + 4)
  jne .lf
  cmp dword [tex_fmt], 6
  je .lf
  mov r9d, eax
  and r9d, 0x78
  or r8d, r9d
  mov r9d, eax
  and r9d, 4
  shl r9d, 5
  or r8d, r9d
  mov r9d, eax
  and r9d, 0xe00
  shl r9d, 3
  or r8d, r9d
.lf:
  cmp dword [tex_fmt], 6                          ; a shadow texture's LEQUAL, 0x2001 bit 0, in bit 15
  jne .lfs                                        ; (raster.c shadow_pass; tex.glsl tex_shadow)
  test dword [p2001], 1
  jz .lfs
  or r8d, 0x8000
.lfs:
  mov eax, r10d
  shl eax, 8
  or eax, r8d
  mov [tex_lf], eax
  shl r10d, 16                                    ; r10d = its tce.key (bit 20: 3D, whose layout a
  or r10d, ecx                                    ; W x H x 1 doesn't share; bit 21 bicubic)
  mov eax, [tex_t3]
  shl eax, 20
  or r10d, eax
  mov eax, [tex_bc]
  shl eax, 21
  or r10d, eax
  mov eax, [tex_gen]                              ; decoded already?  (A word the bus's downloads put
  cmp eax, [tex_cgen]                             ; into texture memory forgets them all; the HLE's
  je .look                                        ; and a copy's, those they are in: tex_mark.)
  mov [tex_cgen], eax
  call tex_forget
.look:
  mov eax, [p3010]
  TEX_CHAIN eax
  mov r9, [tex_head_ptr]
  lea r9, [r9 + rax*4]                            ; r9 = its chain
  mov eax, [r9]
  V4
  vmovdqu32 zmm16, [tex_klo]
  V4_ELSE
  V4_END
.lk:
  test eax, eax
  jz .new
  shl eax, TCE_LOG
  mov r8, [tex_ctab_ptr]
  lea r8, [r8 + rax - tce_size]                   ; r8 = a tce
  cmp r10d, [r8 + tce.key]
  jne .lknext
  mov eax, [tex_fmt]
  cmp eax, [r8 + tce.fmt]
  jne .lknext
  V4
  vpcmpud k1, zmm16, [r8 + tce.lo], 4             ; (the same places, and so the same ends)
  kortestw k1, k1
  jnz .lknext
  V4_ELSE
  %assign i 0
  %rep 8
  mov rax, [tex_klo + i]
  cmp rax, [r8 + tce.lo + i]
  jne .lknext
  %assign i i + 8
  %endrep
  V4_END
  cmp dword [r8 + tce.ok], 0                      ; (written since: again, where it was)
  jne .ok
  jmp .decode
.lknext:
  mov eax, [r8 + tce.next]
  jmp .lk
.new:
  xor r8d, r8d
.decode:
  sub rsp, 8                                      ; (keeps the stack aligned for vk_draw)
  call tex_decode
  add rsp, 8
.ok:
  mov [tex_cent], r8
  mov eax, [g_draw_batch]                         ; (the list a draw gets it in: tex_decode)
  mov [r8 + tce.batch], eax
  mov eax, [r8 + tce.place]
  mov [tex_base], eax
  mov eax, 1
  ret
.none:
  xor eax, eax
  ret

; tex_xfind() -> eax = 1: after tex_find has found the bound texture, its detail texture when the filter
; has one (tex_lf bits 4:3 = 2): found or decoded as a 256 x 256 texture of level 0 alone, in the
; texture's format, at 0x101E's offset in the bank level 0 isn't in (raster.c tex_detail), its place in
; tex_dplace; then the bound texture found again (the detail's decode may have started the places over:
; tex_decode).  When it doesn't fit in texture memory, the filter's sharpen and detail bits are cleared
; (raster.c: plain linear).  Clobbers what tex_find does.
tex_xfind:
  mov eax, [tex_lf]
  and eax, 0x18
  cmp eax, 0x10
  jne .one
  push rbx
  push rsi
  sub rsp, 40
  mov ebx, [p1005]
  mov esi, [p3010]
  mov eax, esi                                    ; (its bank: level 0's xor 1, as level 1's)
  and eax, 1 << 20
  xor eax, 1 << 20
  mov ecx, [p101e]
  and ecx, 0xfffff
  or eax, ecx
  mov [p3010], eax
  mov dword [p1005], 0x88
  call tex_find
  mov ecx, [tex_base]
  mov [tex_dplace], ecx
  mov [p1005], ebx
  mov [p3010], esi
  mov ebx, eax
  call tex_find
  test ebx, ebx
  jnz .ok
  and dword [tex_lf], ~0x70f8
.ok:
  mov eax, 1
  add rsp, 40
  pop rsi
  pop rbx
  ret
.one:
  mov eax, 1
  ret

; ── venice HLE's textures (gfx/hlegl.asm; docs/re-hle.md) ───────────────────────────────────────
; The HLE keeps no texture memory of its own: its downloads (u.hi 5E) go into g_texw here, and a GL
; record's texture block (gfx.inc DRAW_GL) names the texture by the registers u.lo 6D gives the
; raster, so it is found or decoded as a textured triangle's is (tex_find: tex_ctab, tex_decode,
; texdec.comp) when the record enters the draw list: the HLE's hle_put live, gfxview's 0x0C groups
; offline (the downloads reach gfxview as 0x0B groups).  The passthrough registers it sets are the
; JIT's, which the GEs don't write while the HLE draws.

; raster_tex_words(u32 place ecx, const u32 *words rdx, u32 n r8d): n words into texture memory
; from g_texw's index place, as Load Data puts a download's (.ldata): past memory's end dropped,
; each the CPU's (tex_own's bit cleared); the textures decoded from the old words decode again
; (tex_mark).  Clobbers rax, rcx, rdx, r8-r11, k1, zmm16-zmm18.
raster_tex_words:
  mov eax, [g_recfg + recfg.twords]
  sub eax, ecx
  jbe .out
  cmp r8d, eax
  cmova r8d, eax
  test r8d, r8d
  jz .out
  push rsi
  push rdi
  mov r9d, ecx                                    ; r9d = the first word
  mov rsi, rdx
  mov rdi, [g_texw_ptr]
  lea rdi, [rdi + r9*4]
  lea edx, [r9 + r8]                              ; edx = past the last
  mov ecx, r8d
  rep movsd
  pop rdi
  pop rsi
  mov r10, [tex_own_ptr]                          ; their bits, 32 a u32: r9d / 32 to (edx - 1) / 32
  mov eax, r9d
  shr eax, 5
  or r11d, -1
  mov ecx, edx
  neg ecx
  shrx ecx, r11d, ecx                             ; ecx = the last's, up to its bit
  shlx r11d, r11d, r9d                            ; r11d = the first's, from its bit on
  lea r8d, [rdx - 1]
  shr r8d, 5
  cmp eax, r8d
  je .one
  andn r11d, r11d, [r10 + rax*4]
  mov [r10 + rax*4], r11d
.mid:
  inc eax
  cmp eax, r8d
  je .last
  mov dword [r10 + rax*4], 0
  jmp .mid
.one:
  and ecx, r11d
.last:
  andn ecx, ecx, [r10 + r8*4]
  mov [r10 + r8*4], ecx
  mov ecx, r9d
  jmp tex_mark
.out:
  ret

; tex_mark(ecx = the first word of texture memory written, edx = past the last): the textures decoded
; from any of them are no longer what it has (tce.ok).  A texture is loaded in pieces, one after
; another, so a look at them all notes how far on from the first word none has any, which is good
; until one is decoded (tex_nlo, tex_nhi).  Clobbers rax, r8, r9, k1, zmm16-zmm18 (and no other vector
; register without AVX-512 either)
tex_mark:
%ifdef RASTER_CHECK
  inc dword [chk_wgen]
%endif
  cmp ecx, [tex_nlo]
  jb .look
  cmp edx, [tex_nhi]
  jbe .out
.look:
  mov r8, [tex_ctab_ptr]
  V4
  vpbroadcastd zmm16, ecx
  vpbroadcastd zmm17, edx
  vpternlogd zmm18, zmm18, zmm18, 0xff
  xor eax, eax
  mov r9d, [tex_cn]
.tce:
  dec r9d
  js .last
  cmp dword [r8 + tce.ok], 0
  je .next
  vpcmpud k1, zmm17, [r8 + tce.lo], 6             ; a level of it that begins before the end and ends
  vpcmpud k1{k1}, zmm16, [r8 + tce.hi], 1         ; past the first (its unused ones: 0 to 0, never)?
  kortestw k1, k1
  jnz .gone
  vpcmpud k1, zmm17, [r8 + tce.lo], 2             ; (the lowest that begins at the end or past it)
  vpminud zmm18{k1}, zmm18, [r8 + tce.lo]
.next:
  add r8, tce_size
  jmp .tce
.gone:
  mov [r8 + tce.ok], eax
  jmp .next
.last:
  vextracti64x4 ymm16, zmm18, 1
  vpminud ymm16, ymm16, ymm18
  vextracti32x4 xmm17, ymm16, 1
  vpminud xmm16, xmm16, xmm17
  vpshufd xmm17, xmm16, 0x4e
  vpminud xmm16, xmm16, xmm17
  vpshufd xmm17, xmm16, 0xb1
  vpminud xmm16, xmm16, xmm17
  mov [tex_nlo], ecx
  vmovd [tex_nhi], xmm16
  V4_ELSE                                         ; (each half by itself: a >= b is max(a, b) = a)
  sub rsp, 6*32 + 8
  %assign i 0
  %rep 6
  vmovdqu [rsp + 32*i], ymm %+ i
  %assign i i + 1
  %endrep
  vmovd xmm0, edx
  vpbroadcastd ymm0, xmm0
  vmovd xmm1, ecx
  vpbroadcastd ymm1, xmm1
  vpcmpeqd ymm2, ymm2, ymm2
  mov r9d, [tex_cn]
.tce3:
  dec r9d
  js .last3
  cmp dword [r8 + tce.ok], 0
  je .next3
  vpmaxud ymm3, ymm0, [r8 + tce.lo]               ; -1: it begins at the end or past it
  vpcmpeqd ymm3, ymm3, [r8 + tce.lo]
  vpminud ymm5, ymm1, [r8 + tce.hi]               ; -1: it ends at the first or before it
  vpcmpeqd ymm5, ymm5, [r8 + tce.hi]
  vpor ymm5, ymm5, ymm3
  vpmovmskb eax, ymm5
  cmp eax, -1
  jne .gone3
  vpmaxud ymm4, ymm0, [r8 + tce.lo + 32]
  vpcmpeqd ymm4, ymm4, [r8 + tce.lo + 32]
  vpminud ymm5, ymm1, [r8 + tce.hi + 32]
  vpcmpeqd ymm5, ymm5, [r8 + tce.hi + 32]
  vpor ymm5, ymm5, ymm4
  vpmovmskb eax, ymm5
  cmp eax, -1
  jne .gone3
  vpcmpeqd ymm5, ymm5, ymm5                       ; the lowest of those that begin at the end or past it
  vpxor ymm3, ymm3, ymm5
  vpor ymm3, ymm3, [r8 + tce.lo]
  vpminud ymm2, ymm2, ymm3
  vpxor ymm4, ymm4, ymm5
  vpor ymm4, ymm4, [r8 + tce.lo + 32]
  vpminud ymm2, ymm2, ymm4
.next3:
  add r8, tce_size
  jmp .tce3
.gone3:
  mov dword [r8 + tce.ok], 0
  jmp .next3
.last3:
  vextracti128 xmm3, ymm2, 1
  vpminud xmm2, xmm2, xmm3
  vpshufd xmm3, xmm2, 0x4e
  vpminud xmm2, xmm2, xmm3
  vpshufd xmm3, xmm2, 0xb1
  vpminud xmm2, xmm2, xmm3
  mov [tex_nlo], ecx
  vmovd [tex_nhi], xmm2
  %assign i 0
  %rep 6
  vmovdqu ymm %+ i, [rsp + 32*i]
  %assign i i + 1
  %endrep
  add rsp, 6*32 + 8
  V4_END
.out:
  ret

; raster_gl_tex(draw_t *records rcx, u32 k edx): each GL record's texture among the k (its block's
; words 0-16 the registers, gfx.inc DRAW_GL), found or decoded (tex_find) and written into words
; 17-19: its place at TEXR, the filter word (a Tri's [16] but bits 31:16), its size (tex_dims); 0
; when there's none (gl.frag then leaves the record untextured); with the sharpen and detail block
; (GL_F_XMAG) 0x101E from its [64] and the detail texture's place into its [65] (tex_xfind), and
; without it the filter word's sharpen and detail bits cleared.  A GL record is stepped over by its [1], any other entry
; one at a time (their later entries are type 0).  A record whose entries or block run past the k
; is left alone: gl_run checks them again.  Before the records enter the list: a decode may draw
; what's pending first (tex_decode).  A block like one before it (nearly every one: a texture's
; polygons come one after another) gets what that one got, without tex_find, while that is good
; (tce.raw).  Every volatile register.
raster_gl_tex:
  push rbx
  push rsi
  push rdi
  push r12
  sub rsp, 56
  mov rsi, rcx
  mov edi, edx
  mov dword [rsp + 40], 0                         ; (once, or twice: .out)
.all:
  mov eax, [tex_turn]
  mov [rsp + 36], eax
  xor ebx, ebx                                    ; the record's entry
.rec:
  cmp ebx, edi
  jae .out
  imul eax, ebx, draw_t_size
  lea r12, [rsi + rax]
  cmp dword [r12], DRAW_GL
  jne .one
  mov ecx, [r12 + 4]                              ; its entries
  test ecx, ecx
  jz .out
  test dword [r12 + 7*4], GL_F_TEX
  jz .next
  lea eax, [rbx + rcx]
  cmp eax, edi
  ja .out
  imul ecx, ecx, DRAW_WORDS                       ; the block inside the record
  mov eax, [r12 + 27*4]
  cmp eax, ecx
  jae .next
  add eax, GL_TB_WORDS
  cmp eax, ecx
  ja .next
  xor edx, edx                                    ; and the sharpen and detail block right after
  test dword [r12 + 7*4], GL_F_XMAG               ; it, inside the record too (else drawn without:
  jz .noxb                                        ; vk.asm gl_run doesn't draw it)
  add eax, GL_XB_WORDS
  cmp eax, ecx
  ja .noxb
  inc edx
.noxb:
  mov [rsp + 32], edx
  mov eax, [r12 + 27*4]
  lea r12, [r12 + rax*4]                          ; the block
  mov dword [r12 + 19*4], 0
  test edx, edx                                   ; as one before it: the same words, in the chain of
  jnz .bind                                       ; its level 0's place
  mov eax, [tex_gen]
  cmp eax, [tex_cgen]
  jne .bind
  V4
  TEX_RAW
  V4_ELSE
  V4_END
  mov eax, [r12 + 3*4]
  TEX_CHAIN eax
  mov r8, [tex_head_ptr]
  mov eax, [r8 + rax*4]
  mov r9, [tex_ctab_ptr]
.same:
  test eax, eax
  jz .bind
  shl eax, TCE_LOG
  lea r8, [r9 + rax - tce_size]
  V4
  vpcmpud k1, zmm16, [r8 + tce.raw], 4
  kortestw k1, k1
  jz .found
  V4_ELSE
  TEX_RAW3 cmp, .other3
  jmp .found
.other3:
  V4_END
  mov eax, [r8 + tce.next]
  jmp .same
.found:
  cmp dword [r8 + tce.ok], 0
  je .bind
  mov eax, [g_draw_batch]
  mov [r8 + tce.batch], eax
  mov eax, [r8 + tce.place]
  mov [r12 + 17*4], eax
  mov eax, [r8 + tce.dims]
  mov [r12 + 19*4], eax
  mov r9d, [r8 + tce.lf]
  jmp .lf
.bind:
  mov dword [tex_t3], 0
  mov dword [tex_bc], 0
  mov eax, [r12]                                  ; the type, as a triangle's 0x7200 (above): 3-5,
  mov ecx, eax                                    ; 8, 9, 0xC, 0xE; 0x400 a shadow texture (6); 0x200 | the
  and ecx, 0xf00                                  ; format a 3D texture, 0x100 | the format a bicubic
  cmp ecx, 0x500                                  ; one, 0x500 a bicubic shadow texture (frag_tex)
  jne .tbc
  mov dword [tex_bc], 1
  mov eax, 6
  jmp .tok
.tbc:
  cmp ecx, 0x100
  jne .t3d
  and eax, 0xff
  jz .next
  mov dword [tex_bc], 1
  jmp .t2d
.t3d:
  cmp ecx, 0x200
  jne .t2d
  and eax, 0xff
  jz .next
  mov dword [tex_t3], 1
.t2d:
  and eax, ~0x30                                  ; (bits 5:4: the lookup table's mode, gl.frag's)
  cmp eax, 0x400
  jne .tsel
  mov eax, 6
  jmp .tok
.tsel:
  cmp eax, 0x100                                  ; TV_COMPONENT_SELECT (frag_tex; gl.frag takes
  jae .t9                                         ; the field by [20] bits 10:7): kinds 0 and 1 as
  cmp dword [tex_bc], 0                           ; RGBA_4 (format 7), kind 2 as IA_8 (3)
  jne .t9
  cmp dword [tex_t3], 0
  jne .t9
  mov ecx, eax
  and ecx, 0xf
  cmp ecx, 2
  ja .t9
  mov eax, 7
  jb .tok
  mov eax, 3
  jmp .tok
.t9:
  cmp eax, 3
  je .tok
  cmp eax, 4
  je .tok
  cmp eax, 5                                      ; RGB_5; RGBA_4 (0x7200 6) as format 7
  je .tok
  cmp eax, 6
  jne .t9b
  mov eax, 7
  jmp .tok
.t9b:
  cmp eax, 8                                      ; IA_12, RGBA_8, RGB_12, RGBA_12
  je .tok
  cmp eax, 9
  je .tok
  cmp eax, 0xc
  je .tok
  cmp eax, 0xe
  jne .next
.tok:
  mov [tex_fmt], eax
  mov eax, [r12 + 4]
  mov [p1005], eax
  mov eax, [r12 + 8]
  mov [p300b], eax
  mov eax, [r12 + 12]
  mov [p3010], eax
  xor ecx, ecx
  lea rdx, [p1011]
.lv:
  mov eax, [r12 + 16 + rcx*4]
  mov [rdx + rcx*4], eax
  inc ecx
  cmp ecx, TEX_LV                                 ; (0x1011-0x101D)
  jb .lv
  mov eax, [r12 + 23*4]                           ; 0x1008 / 0x1009 / 0x100A, the clamps
  mov [p1008], eax
  mov eax, [r12 + 24*4]
  mov [p1008 + 4], eax
  mov eax, [r12 + 25*4]
  mov [p1008 + 8], eax
  xor eax, eax                                    ; 0x101E: the sharpen and detail block's [64]
  cmp dword [rsp + 32], 0
  je .d
  mov eax, [r12 + (GL_TB_WORDS + GL_XB_101E)*4]
.d:
  mov [p101e], eax
  cmp dword [p1005], 0                            ; (0x1005 clear: tex_find would guess from a
  je .next                                        ; download's words; the HLE always has it)
  call tex_find
  test eax, eax
  jz .next
  call tex_xfind                                  ; (detail: its texture too, tex_dplace)
  mov eax, [tex_base]
  mov [r12 + 17*4], eax
  mov edx, [tex_dims]
  or edx, [tex_clamp]
  mov [r12 + 19*4], edx
  mov r9d, [tex_lf]                               ; the filter word, sharpen, detail or bicubic in
  cmp dword [rsp + 32], 0                         ; bits 4:3 (tex_find; gl.frag draws them from the
  jne .xb                                         ; block, the detail texture's place in its [65])
  and r9d, ~0x70f8
  FIELD eax, [r12 + 4], 12, 15                    ; (for the next block like it; a chain past level 9,
  cmp eax, 9                                      ; whose offsets tce.raw hasn't got, is found by
  ja .lf                                          ; tex_find every time)
  mov r8, [tex_cent]
  mov [r8 + tce.lf], r9d
  mov [r8 + tce.dims], edx
  V4
  TEX_RAW
  vmovdqu32 [r8 + tce.raw], zmm16
  V4_ELSE
  TEX_RAW3 store
  V4_END
  jmp .lf
.xb:
  mov edx, [tex_dplace]
  mov [r12 + (GL_TB_WORDS + GL_XB_DETAIL)*4], edx
.lf:
  and r9d, ~0x8000                                ; (a shadow texture's LEQUAL: the block's [20] bit
  test dword [r12 + 20*4], 0x800                  ; 11, hlegl.asm tex_block; not the raster's 0x2001)
  jz .lfle
  or r9d, 0x8000
.lfle:
  mov [r12 + 18*4], r9d
.next:
  imul eax, ebx, draw_t_size
  mov ecx, [rsi + rax + 4]
  add ebx, ecx
  jmp .rec
.one:
  inc ebx
  jmp .rec
.out:
  mov eax, [tex_turn]                             ; places given again, or a list sent, for one of
  cmp eax, [rsp + 36]                             ; them: an earlier one's may be gone, or noted under
  je .ret                                         ; the list before (tce.batch): all of them again,
  inc dword [rsp + 40]                            ; now that they are there
  cmp dword [rsp + 40], 2
  jb .all
.ret:
%ifdef RASTER_CHECK
  mov rcx, rsi
  mov edx, edi
  mov r8, [g_texw_ptr]
  mov r9, [tex_own_ptr]
  mov eax, [g_recfg + recfg.tbank]
  mov [rsp + 32], rax
  mov eax, [tex_gen]
  mov [rsp + 40], rax
  call chk_put
%endif
  add rsp, 56
  pop r12
  pop rdi
  pop rsi
  pop rbx
  ret

; tex_at(edx = L >= 1) -> eax: the bound texture's level L's index in g_texw (raster.c tex_at): banks alternate
; from level 0's, passthrough 0x1010 + L the offset.  Clobbers nothing else.
tex_at:
  push rcx
  lea rcx, [p1011]
  mov eax, [rcx + rdx*4 - 4]
  and eax, 0xfffff
  add eax, eax
  mov ecx, [p3010]
  shr ecx, 20
  xor ecx, edx
  test ecx, 1
  jz .bank0
  add eax, [g_recfg + recfg.tbank]
.bank0:
  pop rcx
  ret

; tex_words(ecx = tex_dims, edx = L) -> eax: level L's words in texture memory, as stored: each side max(its
; size >> L, 2) (a side of 1 is stored as 2: perfly's downloads, a 512 x 64's level 6, 8 x 1, takes 8 words),
; 16 bits a texel, 32 for IA_12 and RGBA_8 (tex_fmt 8, 9), 64 for RGB_12 and RGBA_12 (0xC, 0xE: raster.c
; tex_n); a 3D texture's level 0 D times a slice (log2 D in tex_dims bits 15:12).  Clobbers nothing else.
tex_words:
  push rcx
  push r9
  push r11
  mov r11d, 1
  mov r9d, ecx                                    ; log2 of the stored width: max(log2 W - L, 1)
  and r9d, 15
  sub r9d, edx
  cmp r9d, r11d
  cmovl r9d, r11d
  shr ecx, 4                                      ; the height's
  and ecx, 15
  sub ecx, edx
  cmp ecx, r11d
  cmovl ecx, r11d
  add ecx, r9d
  FIELD r9d, [rsp + 16], 12, 15                   ; a 3D texture's D slices (tex_dims bits 15:12: level
                                                  ; 0 alone; raster.c tex_words3)
  add ecx, r9d
  cmp dword [tex_fmt], 8                          ; 16 bits a texel: half a word; 8, 9 a word; 0xC,
  jb .w16                                         ; 0xE two
  cmp dword [tex_fmt], 9
  jbe .w
  inc ecx
  jmp .w
.w16:
  dec ecx
.w:
  mov eax, 1
  shl eax, cl
  pop r11
  pop r9
  pop rcx
  ret

; tex_texels(ecx = tex_dims, edx = L) -> eax: a decoded chain's texels from level 0 to L (L at most the longer
; side's log2, as tex.glsl takes it), level l max(W >> l, 1) x max(H >> l, 1); a 3D texture's W x H x D (L 0).  vk.asm's check of a GL record's
; texture uses it too.  Clobbers nothing else.
tex_texels:
  push rcx
  push rdx
  push r8
  push r9
  push r10
  push r11
  mov r8d, ecx
  and r8d, 15                                     ; log2 W
  FIELD r9d, ecx, 4, 15                           ; log2 H
  mov eax, r8d
  cmp eax, r9d
  cmovb eax, r9d
  cmp edx, eax
  cmova edx, eax
  xor eax, eax
  xor r10d, r10d                                  ; l
.l:
  xor r11d, r11d                                  ; 2^(max(log2 W - l, 0) + max(log2 H - l, 0))
  mov ecx, r8d
  sub ecx, r10d
  cmovl ecx, r11d
  mov r11d, r9d
  sub r11d, r10d
  jge .h
  xor r11d, r11d
.h:
  add ecx, r11d
  mov r11d, 1
  shl r11d, cl
  add eax, r11d
  inc r10d
  cmp r10d, edx
  jbe .l
  FIELD ecx, [rsp + 40], 12, 15                   ; a 3D texture's D slices (tex_dims bits 15:12; level
                                                  ; 0 alone)
  shl eax, cl
  pop r11
  pop r10
  pop r9
  pop r8
  pop rdx
  pop rcx
  ret

; tex_lbase(ecx = tex_dims, edx = L) -> eax: level L's first texel in its decoded chain (tex.glsl tex_lbase, raster.c
; of the name): the texels of the levels before it.  Clobbers nothing else.
tex_lbase:
  xor eax, eax
  test edx, edx
  jz .z
  dec edx
  call tex_texels
  inc edx
.z:
  ret

; tex_forget(): no texture is decoded, and the places at TEXR start over.  Clobbers rax, rcx
tex_forget:
  push rdi
  xor eax, eax
  mov [tex_cn], eax
  mov [tex_calloc], eax
  mov rdi, [tex_head_ptr]
  mov ecx, 1 << TEX_HBITS
  rep stosd
  mov eax, [g_draw_batch]
  mov [tex_over], eax
  inc dword [tex_turn]
  pop rdi
  ret

; tex_decode(r8 = the bound texture's tce, whose words have been written since, or 0: it has none; r9 = its
; chain, r10d = its key; tex_dims, tex_last, tex_fmt, tex_klo, tex_khi) -> r8 = its tce: the texture, level after
; level, into its place at TEXR, for texdec.comp to decode (vk_tex; the memory order is raster.c tex_level's, the
; levels' places its tex_lbase's).  The place: the one it had; or one with the room of a texture in its chain
; whose words are gone (the one it took the place of in texture memory); or the next at TEXR, where they go in
; turn and start over when it is full (tex_forget).  A place may be taken again only when the draws that have it
; are sent, and then they are drawn before the decode: the list goes first (vk_draw) when it or the one before
; it has one (tce.batch; a record gets its texture before it is put, and the list may go between the two).
tex_decode:
  push rbx
  push rdi
  push r12
  sub rsp, 48
  mov ebx, [tex_dims]                             ; W x H
  mov r12, r8
  test r8, r8
  jnz .place
  mov ecx, ebx                                    ; edi = the chain's texels
  mov edx, [tex_last]
  call tex_texels
  mov edi, eax
  mov eax, [r9]
.gone:
  test eax, eax
  jz .next
  shl eax, TCE_LOG
  mov r12, [tex_ctab_ptr]
  lea r12, [r12 + rax - tce_size]
  mov eax, [r12 + tce.next]
  cmp dword [r12 + tce.ok], 0
  jne .gone
  cmp edi, [r12 + tce.room]
  ja .gone
  jmp .fill
.next:
  mov eax, [tex_calloc]
  add eax, edi
  cmp eax, TEX_TEXELS
  ja .full
  cmp dword [tex_cn], TEX_SLOTS
  jb .room
.full:
  call tex_forget
.room:
  mov eax, [tex_cn]
  inc dword [tex_cn]
  mov ecx, eax
  shl ecx, TCE_LOG
  mov r12, [tex_ctab_ptr]
  add r12, rcx
  mov ecx, [r9]                                   ; the first in its chain
  mov [r12 + tce.next], ecx
  inc eax
  mov [r9], eax
  mov eax, [tex_calloc]
  mov [r12 + tce.place], eax
  mov [r12 + tce.room], edi
  add eax, edi
  mov [tex_calloc], eax
  mov eax, [tex_over]                             ; (no draw has had it since)
  mov [r12 + tce.batch], eax
.fill:
  mov [r12 + tce.key], r10d
  mov eax, [tex_fmt]
  mov [r12 + tce.fmt], eax
%assign i 0
%rep 8
  mov rax, [tex_klo + i]
  mov [r12 + tce.lo + i], rax
  mov rax, [tex_khi + i]
  mov [r12 + tce.hi + i], rax
%assign i i + 8
%endrep
  mov dword [r12 + tce.raw], -1
.place:
  mov dword [r12 + tce.ok], 1
  mov dword [tex_nhi], 0                          ; (tex_mark looks again)
  mov eax, [g_draw_batch]
  sub eax, [r12 + tce.batch]
  cmp eax, 1
  ja .sent
  cmp dword [g_draw_n], 0
  je .sent
  call vk_draw
  inc dword [tex_turn]
.sent:
  xor edi, edi                                    ; edi = L, or a bicubic texture's half
  cmp dword [tex_bc], 0
  jne .half
.level:
  mov ecx, ebx                                    ; n = log2 of the level's width | the format << 4 |
  mov edx, edi                                    ; its place << 8 (tex_lbase)
  call tex_lbase
  add eax, [r12 + tce.place]
  shl eax, 8
  mov ecx, [tex_fmt]
  shl ecx, 4
  or eax, ecx
  mov ecx, ebx                                    ; (the width's log2: max(log2 W - L, 0))
  and ecx, 15
  sub ecx, edi
  jge .lw
  xor ecx, ecx
.lw:
  or ecx, eax
  FIELD edx, ebx, 4, 15                           ; edx = the height's log2 (tex_stage)
  sub edx, edi
  jge .lh
  xor edx, edx
.lh:
  cmp dword [tex_t3], 0                           ; a 3D texture (level 0 alone): log2 D << 4 | 0x100
  je .lh2d
  FIELD eax, ebx, 8, 0xf0
  or eax, 0x100
  or edx, eax
.lh2d:
  call .words
  inc edi
  cmp edi, [tex_last]
  jbe .level
.done:
  mov r8, r12
  add rsp, 48
  pop r12
  pop rdi
  pop rbx
  ret
.half:                                            ; a bicubic texture (raster.c tex_chain, tex_lay): its
  mov ecx, [r12 + tce.place]                      ; halves into the one place, edi = h: n = log2 W - 1 |
  shl ecx, 8                                      ; the format << 4 | the place << 8, the even columns
  mov eax, [tex_fmt]                              ; from level 0's index, the odd from 0x101E's, each
  shl eax, 4                                      ; W / 2 x H as stored, texel (x, y) to the place's
  or ecx, eax                                     ; (2 x + h, y) (texdec.comp)
  mov eax, ebx
  and eax, 15
  dec eax
  or ecx, eax
  FIELD edx, ebx, 4, 15                           ; edx = log2 H | 0x200 (a half) | h << 10
  or edx, 0x200
  mov eax, edi
  shl eax, 10
  or edx, eax
  call .words
  inc edi
  cmp edi, 2
  jb .half
  jmp .done
.words:                                           ; ecx = n, edx (tex_stage): L's words, as stored, to
  sub rsp, 40                                     ; vk_tex
  mov eax, [tex_klo + rdi*4]
  mov r8d, [tex_khi + rdi*4]
  sub r8d, eax
  call tex_stage                                  ; (rdx = what texdec.comp takes: the words and
  call vk_tex                                     ; which are the GPU's)
  add rsp, 40
  ret

; tex_stage(eax = a level's index in g_texw, r8d = its words, edx = log2 of its height | a 3D texture's log2 D
; << 4 | 0x100, or a bicubic half's 0x200 | h << 10) -> rdx = tex_up, what vk_tex takes for it (texdec.comp):
; log2 D << 20 | the height's log2 << 24 | 3D << 28 | a bicubic half << 29 | h << 30, the index (22 bits: an
; RM5's texture memory; it shared the first word's bits 19:0 until 2026-12-12), the words as the CPU has them,
; then tex_own's bit for each (set: the word is the GPU's, a texture copy's, and the CPU's copy of it a GE's
; stand-in).  Keeps ecx and r8d; clobbers rax, r9-r11.
tex_stage:
  push rsi
  push rdi
  push rcx
  mov rdi, [tex_up_ptr]
  mov r9d, edx
  and r9d, 15
  shl r9d, 24
  mov r10d, edx
  and r10d, 0xf0
  shl r10d, 16
  or r9d, r10d
  mov r10d, edx
  and r10d, 0x700                                 ; (3D, a bicubic half, which)
  shl r10d, 20
  or r9d, r10d
  mov [rdi], r9d
  mov [rdi + 4], eax
  add rdi, 8
  mov rsi, [g_texw_ptr]
  lea rsi, [rsi + rax*4]
  mov ecx, r8d
  rep movsd                                       ; the words
  mov r9d, eax                                    ; the first word's bit
  lea r10d, [r8 + 31]
  shr r10d, 5                                     ; the bits' u32s
  mov r11, [tex_own_ptr]
.bits:
  test r10d, r10d
  jz .done
  mov ecx, r9d
  shr ecx, 5
  mov rax, [r11 + rcx*4]                          ; (64 bits: tex_own has spare u32s after its last)
  mov ecx, r9d
  and ecx, 31
  shr rax, cl
  mov [rdi], eax
  add rdi, 4
  add r9d, 32
  dec r10d
  jmp .bits
.done:
  mov rdx, [tex_up_ptr]
  pop rcx
  pop rdi
  pop rsi
  ret

; ── texture copies (the frame buffer into texture memory; raster.c tex_copy has the rules and the evidence) ──
; A download right after a read (tc_on: the read set it, anything drawn, a fill or another read ends it) is a
; texture copy: the GEs write the read's pixels as texels, in 32-word chunks (.texstart's offsets).  The CP and the
; GEs have only stand-ins for the pixels, so a copy's words are made on the GPU from the frame buffer (tcopy.comp),
; where the read found them, and stay there: tex_own marks them, and texdec.comp takes them from the GPU's texture
; memory (the bins buffer's TMEM).  Nothing on the host reads texture memory but the decodes (and gfxview -X), so
; the pixels never come back; were the guest ever to read texture memory, that would be where to fetch the marked
; words (vk_read_tm does it for -X).  What texels a copy makes GE 0 tells at its 0x220, before the read (tc_pseudo:
; the kind, its components, the texture's size and the texel the read's first pixel goes to); a copy not told is
; one of shad's depth copies as before (TCM_OLD).

; tc_shape(): tc_kind and tc_zread -> tc_mode, and for a told copy its kind's layout (docs/re-raster.md "Texel
; kinds": the slices a texel, strips of min(64, W) columns at 16 bits a texel and min(32, W) otherwise, each all its
; row pairs, a column pair's 2 x slices words in a row pair; a side of 1 stored as 2).  Clobbers rax, rcx, rdx,
; r8, r9.
tc_shape:
  mov eax, [tc_kind]
  test eax, eax
  jnz .told
  mov dword [tc_mode], TCM_OLD
  ret
.told:
  mov ecx, eax
  and ecx, 15                                     ; the kind
  FIELD edx, eax, 4, 15                           ; its components
  mov r8d, TCM_NONE
  cmp dword [tc_zread], 0
  je .colour
  cmp ecx, 1                                      ; the depth: I_16 of one component (shad's), the
  jne .mode                                       ; 16-bit field 3 (cp.asm h_rbword)
  cmp edx, 1
  jne .mode
  mov r8d, TCM_Z
  jmp .mode
.colour:
  cmp ecx, 9
  ja .mode
  cmp edx, 4
  ja .mode
  lea r9, [tc_counts]
  movzx r9d, byte [r9 + rcx]
  bt r9d, edx
  jnc .mode
  mov r8d, TCM_C
.mode:
  mov [tc_mode], r8d
  mov r8d, 1                                      ; slices: 1, 2 for IA_12 and RGBA_8 (6, 7), 4 for
  cmp ecx, 6                                      ; RGB_12 and RGBA_12 (8, 9)
  jb .nsl
  mov r8d, 2
  cmp ecx, 8
  jb .nsl
  mov r8d, 4
.nsl:
  mov [tc_nsl], r8d
  FIELD edx, eax, 8, 0xfff                        ; W (0: 4096)
  TC_SIDE edx, r9d
  mov r9d, 64
  cmp r8d, 1
  je .cols
  mov r9d, 32
.cols:
  cmp edx, r9d
  cmovb r9d, edx
  mov [tc_cols], r9d
  imul r9d, r8d
  mov [tc_rpw], r9d
  mov edx, eax
  shr edx, 20                                     ; H
  TC_SIDE edx, r8d
  shr edx, 1
  imul edx, r9d
  mov [tc_per], edx
  ret

; tc_word (jumped to from raster_word's Load Data, tc_on: eax = the word's place in g_texw, edx = the word): a
; copy's word from tc_base on is the GPU's (tex_own's bit set, its place in a run for tc_flush) when it is told
; (TCM_Z: the depth's two stand-ins, each 16-bit half 0xFFEx; TCM_C: any word), or not told and the depth's two
; stand-ins (TCM_OLD, shad's).  The first also places the copy, tc_x0 (a told copy's: the pixel of its column
; s0 & ~1): the read is whole 10-pixel leaps, and the
; stand-in's x[3:0] says which of ten pixels the word's high texel is (cp.asm h_rbword: the 16-bit field 3's low
; 4 bits, and fields 0 and 2 x[3:0] x 0x111 and 12-bit field 3 0xE00 + x[3:0] x 0x11, so every kind's every
; slice has it in its low 4 bits as ge.u packs it, but RGB_5's 5-bit R, round(31 v / 4095)).  Any other word stays
; the CPU's, as the GEs made it.  Clobbers rax, rcx, rdx, r8-r11.
tc_word:
  mov ecx, [tc_mode]
  test ecx, ecx
  jz .old
  cmp ecx, TCM_NONE
  je .cpu
  cmp eax, [tc_base]
  jb .cpu
  cmp ecx, TCM_Z
  jne .told
  mov ecx, edx                                    ; (the depth's: the stand-ins, as .old)
  shr ecx, 20
  cmp ecx, 0xffe
  jne .cpu
  FIELD ecx, edx, 4, 0xfff
  cmp ecx, 0xffe
  jne .cpu
.told:
  mov ecx, eax
  mov r8d, eax
  shr r8d, 5
  and ecx, 31
  mov r9, [tex_own_ptr]
  bts [r9 + r8*4], ecx
  cmp dword [tc_x0], TC_X0_UNSET
  jne .run
  mov r10d, eax                                   ; s, the high texel's column, by the kind's layout
  mov r11d, edx                                   ; (tc_shape)
  sub eax, [tc_base]
  xor edx, edx
  div dword [tc_per]                              ; eax = the strip, edx = the word in it
  imul eax, [tc_cols]
  mov ecx, eax                                    ; ecx = the strip's first column
  mov eax, edx
  xor edx, edx
  div dword [tc_rpw]                              ; edx = the word in its row pair
  mov eax, edx
  xor edx, edx
  mov r8d, [tc_nsl]
  add r8d, r8d
  div r8d                                         ; eax = the column pair
  lea ecx, [rcx + rax*2]                          ; ecx = s
  movzx eax, word [tc_org]
  and eax, ~1
  sub ecx, eax                                    ; ecx = i = s - (s0 & ~1): x0 + i is the high texel's
                                                  ; x (ge.u's placement: tc_flush)
  mov edx, r11d
  shr edx, 16                                     ; (the high texel)
  mov eax, [tc_kind]
  and eax, 15
  cmp eax, 4
  jne .x4
  and edx, 31                                     ; RGB_5's R, 5 bits: x[3:0] = (R 15 + 15) / 31
  imul eax, edx, 15
  add eax, 15
  xor edx, edx
  mov r8d, 31
  div r8d
  mov edx, eax
.x4:
  and edx, 15
  mov eax, [tc_sx0]
  add eax, ecx
  mov r9d, 16
.tx:
  mov r8d, eax
  and r8d, 15
  cmp r8d, edx
  je .tx_found
  inc eax
  dec r9d
  jnz .tx
.tx_found:
  sub eax, ecx
  mov [tc_x0], eax
  mov eax, r10d
  jmp .run
.old:
  cmp dword [tc_zread], 0
  je .cpu
  cmp eax, [tc_base]
  jb .cpu
  mov ecx, edx
  shr ecx, 20
  cmp ecx, 0xffe
  jne .cpu
  FIELD ecx, edx, 4, 0xfff
  cmp ecx, 0xffe
  jne .cpu
  mov ecx, eax
  mov r8d, eax
  shr r8d, 5
  and ecx, 31
  mov r9, [tex_own_ptr]
  bts [r9 + r8*4], ecx
  cmp dword [tc_x0], TC_X0_UNSET
  jne .run
  mov r10d, eax                                   ; s, the high texel's column, as tcopy.comp: N the
  mov r11d, edx                                   ; read's rows, strips of min(64, S) columns
  mov eax, [tc_sy1]
  sub eax, [tc_sy0]
  inc eax                                         ; N
  mov ecx, 2
  cmp eax, ecx
  cmovb eax, ecx                                  ; S
  mov r8d, 64
  cmp eax, r8d
  cmovb r8d, eax                                  ; cols
  shr eax, 1
  imul eax, r8d                                   ; per: a strip's words
  mov ecx, eax
  mov eax, r10d
  sub eax, [tc_base]
  xor edx, edx
  div ecx                                         ; eax = the strip, edx = the word in it
  imul eax, r8d
  mov ecx, eax                                    ; ecx = the strip's first column
  mov eax, edx
  xor edx, edx
  div r8d
  and edx, ~1
  add ecx, edx                                    ; ecx = s
  mov eax, [tc_sx0]                               ; x: from the read's x0 + s, the first with the
  add eax, ecx                                    ; stand-in's x[3:0]
  FIELD edx, r11d, 16, 15
  mov r9d, 16
.x:
  mov r8d, eax
  and r8d, 15
  cmp r8d, edx
  je .x_found
  inc eax
  dec r9d
  jnz .x
.x_found:
  sub eax, ecx
  mov [tc_x0], eax
  mov eax, r10d
.run:                                             ; the word's place: the last run's next, or a new run
  mov ecx, [tc_nruns]
  test ecx, ecx
  jz .new
  mov r8, [tc_buf_ptr]
  lea r8, [r8 + TC_HDR*4]
  lea r9, [r8 + rcx*8 - 8]
  mov r10d, [r9]
  add r10d, [r9 + 4]
  cmp r10d, eax
  jne .new
  cmp dword [r9 + 4], 64
  jae .new
  inc dword [r9 + 4]
  ret
.new:
  cmp ecx, TC_RUNS
  jb .room
  push rax
  sub rsp, 32
  call tc_flush                                   ; (full: those so far)
  add rsp, 32
  pop rax
  xor ecx, ecx
.room:
  mov r8, [tc_buf_ptr]
  lea r8, [r8 + TC_HDR*4]
  mov [r8 + rcx*8], eax
  mov dword [r8 + rcx*8 + 4], 1
  inc dword [tc_nruns]
  ret
.cpu:
  mov ecx, eax
  shr eax, 5
  and ecx, 31
  mov r8, [tex_own_ptr]
  btr [r8 + rax*4], ecx
  ret

; tc_flush(): record the runs waiting (tcopy.comp, vk_tcopy), after the draws pending: the copy's pixels are
; what they drew.  Clobbers the volatile registers.
tc_flush:
  cmp dword [tc_nruns], 0
  je .out
  sub rsp, 40
  movzx ecx, byte [tc_rbuf + 1]                   ; (out of the pixel buffer that was read)
  call draw_to
  call vk_draw
  mov rcx, [tc_buf_ptr]                           ; tcopy.comp's header
  mov eax, [tc_nruns]
  mov [rcx], eax                                  ; [0] the runs
  mov eax, [tc_sy1]
  sub eax, [tc_sy0]
  inc eax
  mov [rcx + 4], eax                              ; [1] N: the read's rows (GUESS: raster.c tex_copy)
  mov eax, [tc_base]
  mov [rcx + 8], eax                              ; [2] the texture's first word
  mov eax, [tc_x0]
  mov [rcx + 12], eax                             ; [3] x0
  mov eax, [tc_sy0]
  mov [rcx + 16], eax                             ; [4] y0
  mov eax, [tc_sx0]
  mov [rcx + 20], eax                             ; [5..7] the read's x0, x1, y1
  mov eax, [tc_sx1]
  mov [rcx + 24], eax
  mov eax, [tc_sy1]
  mov [rcx + 28], eax
  xor eax, eax                                    ; [8] told (tc_mode TCM_Z or TCM_C): 0x1000 | the
  xor edx, edx                                    ; source << 8 (0 / 1 a colour buffer, 2 the depth) |
  cmp dword [tc_mode], TCM_Z                      ; components << 4 | the kind; else 0.  [9] / [10]
  je .told                                        ; W and H (0: 4096), [11] / [12] S and T, the
                                                  ; column and row ge.u puts the read's first pixel
                                                  ; in (s0 & ~1, t0 rounded up to even), [13] w =
                                                  ; s1 - s0 + 1 (texel S + i, i >= w, is ge.u's
                                                  ; pad), [14..15] 0 (the rule: raster.c tex_copy)
  cmp dword [tc_mode], TCM_C
  jne .hdr
  mov edx, [tc_rbuf]
  and edx, 1
  jmp .src
.told:
  mov edx, 2
.src:
  shl edx, 8
  mov eax, [tc_kind]
  movzx eax, al
  or eax, edx
  or eax, 0x1000
.hdr:
  mov [rcx + 32], eax
  FIELD eax, [tc_kind], 8, 0xfff
  mov [rcx + 36], eax
  mov eax, [tc_kind]
  shr eax, 20
  mov [rcx + 40], eax
  movzx eax, word [tc_org]
  and eax, ~1
  mov [rcx + 44], eax                             ; [11] S
  movzx eax, word [tc_org + 2]
  inc eax
  and eax, ~1
  mov [rcx + 48], eax                             ; [12] T
  movzx eax, word [tc_fin]
  movzx edx, word [tc_org]
  sub eax, edx
  inc eax
  mov [rcx + 52], eax                             ; [13] w
  xor eax, eax
  mov [rcx + 56], eax
  mov [rcx + 60], eax
  mov eax, [tc_x0]                                ; (a told copy none of whose words came yet: its
  cmp eax, TC_X0_UNSET                            ; read's x0, GUESS; there are no runs then)
  jne .x0
  mov eax, [tc_sx0]
  mov [rcx + 12], eax
.x0:
  mov edx, [tc_nruns]
  call vk_tcopy
  mov r8, [tc_buf_ptr]                            ; the textures with words from the first run's first
  add r8, TC_HDR*4                                ; to past the last's: decoded again (tex_mark)
  mov r9d, [tc_nruns]
  or ecx, -1
  xor edx, edx
.written:
  mov eax, [r8]
  cmp eax, ecx
  cmovb ecx, eax
  add eax, [r8 + 4]
  cmp eax, edx
  cmova edx, eax
  add r8, 8
  dec r9d
  jnz .written
  call tex_mark
  mov dword [tc_nruns], 0
  call draw_own
  add rsp, 40
.out:
  ret

; tc_end(): the texture copy is over (something drawn, a fill or a read came): its runs recorded.  Clobbers the
; volatile registers.
tc_end:
  sub rsp, 40
  call tc_flush
  mov dword [tc_on], 0
  add rsp, 40
  ret

; tc_pseudo (raster_word, ecx = a register past the bus's 0x7F, rdx the word): what GE 0 sends of a texture copy
; itself (gfx/i860jit.asm).  RW_TC_KIND, RW_TC_ORG and RW_TC_END, at every copy's 0x220 before its read (tc_info):
; the next copy's kind, size and texels, which the read takes.  For a copy whose rows were skipped (IRIX 6.2's depth copies: cp.asm
; h_tcopy; tc_resume): RW_TC_BASE, the 0x3010 its chunks would have had, and RW_TC_COPY, x0 (its first texel's
; pixel) | its chunks << 16, the download made (tc_bulk).  Any other is ignored.
tc_pseudo:
  cmp ecx, RW_TC_BASE
  jne .copy
  mov [tc_bbase], edx
  ret
.copy:
  cmp ecx, RW_TC_COPY
  jne .kind
  movzx eax, dx
  mov ecx, edx
  shr ecx, 16
  jmp tc_bulk
.kind:
  cmp ecx, RW_TC_KIND
  jne .org
  mov [tc_pkind], edx
  ret
.org:
  cmp ecx, RW_TC_ORG
  jne .fin
  mov [tc_porg], edx
  ret
.fin:
  cmp ecx, RW_TC_END
  jne .none
  mov [tc_pfin], edx
.none:
  ret

; tc_bulk(eax = x0, ecx = chunks; tc_bbase = their 0x3010): a skipped texture copy's download, as its chunks would
; have made it, each a 0x3010, a 0x05 of its place, 32 Load Data words and a 0x48 (.texstart, .ldata, tc_word, .ldend).
; The chunks' places run on from the 0x3010's, 32 words each (the GEs' 0x05s, bits 31:12: the 0x3010's offset + 16 k
; for chunk k; shad's third copy, at offset 0x10000, sends 0x10000000 .. 0x1FFF0000), so the words are one run from
; tc_base: each the GEs' stand-ins for its two texels (0xFFE0 | x[3:0], x = x0 + s, the strips of tc_word /
; tcopy.comp), the GPU's when the read was of the depth (tex_own's bits; runs for tc_flush, 64 words each) and the
; CPU's otherwise.  Then the state the last chunk would have left.  Clobbers the volatile registers.
tc_bulk:
  push rbx
  push rsi
  push rdi
  push r12
  push r13
  push r14
  push r15
  sub rsp, 32
  mov r12d, eax                                   ; x0
  mov r13d, ecx                                   ; the chunks
  mov eax, [tc_bbase]
  mov dword [xx_mode], 0                          ; .texstart's, for every chunk alike
  mov dword [tex_mode], 1
  mov [tex_cur], eax
  mov [p3010], eax
  add [tex_gen], r13d
  mov ecx, eax
  and ecx, 0xe00000
  cmp ecx, 0x600000
  jne .out                                        ; (not texture memory: the words are dropped)
  mov edx, eax
  and edx, 0xfffff
  lea r14d, [rdx + rdx]                           ; tc_base: the 0x3010's place, in words
  test eax, 1 << 20
  jz .bank
  add r14d, [g_recfg + recfg.tbank]
.bank:
  mov [tc_base], r14d                             ; = the download's first word (.texstart: the first
  shr edx, 4                                      ; chunk's 0x05 has the 0x3010's offset)
  mov ebx, edx                                    ; ebx = its place in 32-word units (the state's 0x05)
  mov r15d, r13d
  shl r15d, 5                                     ; r15d = its words
  lea eax, [r14 + r15]                            ; (past texture memory: dropped there, as .ld_pos)
  cmp eax, [g_recfg + recfg.twords]
  jbe .fits
  mov r15d, [g_recfg + recfg.twords]
  sub r15d, r14d
  jbe .out
.fits:
  add [tex_gen], r15d
  mov eax, [tc_sy1]                               ; the strips: S = the read's rows (at least 2),
  sub eax, [tc_sy0]                               ; cols = min(64, S), per = cols * S / 2
  inc eax
  mov ecx, 2
  cmp eax, ecx
  cmovb eax, ecx
  mov r8d, 64
  cmp eax, r8d
  cmovb r8d, eax                                  ; r8d = cols
  shr eax, 1
  imul eax, r8d
  mov r9d, eax                                    ; r9d = per
  ; the words: a strip's columns are a multiple of 16, so a word depends on its column in the strip alone
  ; (16 of them: x[3:0]); then the first cols words, made once, again and again
  mov rdi, [g_texw_ptr]
  lea rdi, [rdi + r14*4]
  test r8d, 15
  jnz .slow
  xor ecx, ecx                                    ; the first cols words (word w: column w & ~1)
.pat:
  mov eax, ecx
  and eax, ~1
  add eax, r12d
  mov edx, eax
  inc edx
  and eax, 15
  and edx, 15
  or eax, 0xffe0
  or edx, 0xffe0
  shl eax, 16
  or eax, edx
  mov [rdi + rcx*4], eax
  inc ecx
  cmp ecx, r8d
  jb .pat
  cmp ecx, r15d
  jae .marks
  mov rsi, rdi                                    ; the rest: the pattern again (overlapping copy
  lea rdi, [rdi + rcx*4]                          ; forwards, a cols-word stride)
  mov ecx, r15d
  sub ecx, r8d
  rep movsd
  jmp .marks
.slow:                                            ; (cols not a multiple of 16: word by word)
  xor esi, esi                                    ; the word in the strip
  xor r10d, r10d                                  ; the strip's first column
  xor r11d, r11d                                  ; the word
.slow_w:
  mov eax, esi
  xor edx, edx
  div r8d                                         ; edx = the word's column pair in the row pair
  and edx, ~1
  lea eax, [r10 + rdx]
  add eax, r12d
  mov edx, eax
  inc edx
  and eax, 15
  and edx, 15
  or eax, 0xffe0
  or edx, 0xffe0
  shl eax, 16
  or eax, edx
  mov [rdi + r11*4], eax
  inc esi
  cmp esi, r9d
  jb .slow_n
  xor esi, esi
  add r10d, r8d
.slow_n:
  inc r11d
  cmp r11d, r15d
  jb .slow_w
.marks:
  ; tex_own: the GPU's words when the read was of the depth and not told (tc_word), or told and modelled from the
  ; texture's start (a sub-rectangle's chunks wouldn't run on from it: not modelled), else the CPU's
  cmp dword [tc_on], 0
  je .cpu
  mov eax, [tc_mode]
  cmp eax, TCM_OLD
  jne .told
  cmp dword [tc_zread], 0
  je .cpu
  jmp .gpu
.told:
  cmp eax, TCM_NONE
  je .cpu
  cmp dword [tc_org], 0
  jne .cpu
.gpu:
  mov eax, r14d
  mov ecx, r15d
  test eax, 31
  jnz .bits
  test ecx, 31
  jnz .bits
  shr eax, 5                                      ; (whole u32s of bits)
  shr ecx, 5
  mov rdi, [tex_own_ptr]
  lea rdi, [rdi + rax*4]
  mov eax, -1
  rep stosd
  jmp .x0
.bits:
  mov r8, [tex_own_ptr]
  lea ecx, [r14 + r15]
.bit:
  bts [r8], eax                                   ; (bit eax of the array)
  inc eax
  cmp eax, ecx
  jb .bit
.x0:
  cmp dword [tc_x0], TC_X0_UNSET                  ; the copy's first column, as tc_word finds it from
  jne .runs                                       ; the first word: x from the read's x0 to the one
  mov eax, [tc_sx0]                               ; whose x[3:0] the word's high texel has
  mov edx, r12d
  and edx, 15
  mov ecx, 16
.x:
  mov r8d, eax
  and r8d, 15
  cmp r8d, edx
  je .x_found
  inc eax
  dec ecx
  jnz .x
.x_found:
  mov [tc_x0], eax
.runs:                                            ; the runs, 64 words each (tcopy.comp makes every
  mov esi, r14d                                   ; word on its own: how they are cut doesn't matter)
  lea edi, [r14 + r15]
.run:
  mov ecx, [tc_nruns]
  cmp ecx, TC_RUNS
  jb .room
  call tc_flush
  xor ecx, ecx
.room:
  mov r8, [tc_buf_ptr]
  lea r8, [r8 + TC_HDR*4]
  mov [r8 + rcx*8], esi
  mov eax, edi
  sub eax, esi
  mov edx, 64
  cmp eax, edx
  cmova eax, edx
  mov [r8 + rcx*8 + 4], eax
  inc dword [tc_nruns]
  add esi, eax
  cmp esi, edi
  jb .run
  jmp .state
.cpu:
  mov r8, [tex_own_ptr]
  mov eax, r14d
  lea ecx, [r14 + r15]
.cbit:
  btr [r8], eax
  inc eax
  cmp eax, ecx
  jb .cbit
.state:
  ; as the last chunk leaves it: its 0x48 took its 32 words back (tex_pos at its start, tex_load 0), and the
  ; registers have its words
  lea eax, [r14 + r15 - 32]
  mov [tex_pos], eax
  mov dword [tex_load], 0
  cmp dword [tex_cur], 0x600000
  jne .wn
  mov dword [tex_wn], 32
.wn:
  lea eax, [rbx + r13 - 1]                        ; the last place
  shl eax, 16
  lea rcx, [rword]
  mov [rcx + 0x05*8], rax
  mov [rcx + 0x29*8], rax
  mov qword [rcx + 0x48*8], 0
  lea eax, [r14 + r15 - 1]
  mov rdx, [g_texw_ptr]
  mov eax, [rdx + rax*4]
  mov [rcx + 0x49*8], rax
.out:
  add rsp, 32
  pop r15
  pop r14
  pop r13
  pop r12
  pop rdi
  pop rsi
  pop rbx
  ret

; raster_gl_tcopy(tcb_t *rcx): venice HLE's copy into texture memory (gfx/hlegl.asm hgl_tcgo: u.hi 60 then u.hi FF,
; OpenGL's glCopyTexSubImage2DEXT and IRIS GL's fbsubtexload): texels s0..s1 x t0..t1 of the W x H texture at the
; 0x3010 place .place, as ge.u writes them (raster.c tex_copy): from column S = s0 & ~1 and row T, t0 rounded up to
; even, texel (S + i, T + j) the pixel (x0 + i, y0 + j) of the colour buffer or the depth .src names, for i < w =
; s1 - s0 + 1 (an odd w's last column pair padded) and j < h = t1 - t0 + 1 rounded down to even, packed as the kind
; with its components (tcopy.comp); made as the JIT's copies are, told as GE 0 tells them (tc_shape: tex_own's bits
; and tcopy.comp's runs, after the draws before it), then ended (tc_end).  The words, as ge.u writes them in the
; kind's layout from the place: in each of the h / 2 row pairs from T's, w x the kind's slices rounded up to a
; multiple of 4, from column S's first on (a part column pair: its first slices; past w, texels the pad), none past
; texture memory (INFERRED as raster.c tex_copy, for rows of one packet or whole packets; a longer row's last part
; packet, the GEs' chunks OPEN).  A kind and count ge.u doesn't pack, or the depth but into I_16 of one component,
; isn't made.  Clobbers the volatile registers.
raster_gl_tcopy:
  push rbx
  push rsi
  push rdi
  push r12
  push r13
  push r14
  push r15
  sub rsp, 48
  mov rbx, rcx
  call tc_end                                     ; (any copy before it: over)
  mov eax, [rbx + tcb_t.s0]
  cmp eax, [rbx + tcb_t.s1]
  ja .out                                         ; (unsigned: negative is past 4095 too)
  cmp dword [rbx + tcb_t.s1], 4095
  ja .out
  mov eax, [rbx + tcb_t.t0]
  cmp eax, [rbx + tcb_t.t1]
  ja .out
  cmp dword [rbx + tcb_t.t1], 4095
  ja .out
  mov eax, [rbx + tcb_t.place]
  and eax, 0xe00000
  cmp eax, 0x600000
  jne .out
  mov dword [tc_on], 1                            ; the state a JIT copy has from its read on
  mov eax, [rbx + tcb_t.src]
  xor ecx, ecx
  cmp eax, 2
  sete cl
  mov [tc_zread], ecx
  and eax, 1
  mov [tc_rbuf], eax
  mov eax, [rbx + tcb_t.x0]
  mov [tc_sx0], eax
  mov [tc_x0], eax
  add eax, [rbx + tcb_t.s1]
  sub eax, [rbx + tcb_t.s0]
  mov [tc_sx1], eax
  mov eax, [rbx + tcb_t.y0]
  mov [tc_sy0], eax
  add eax, [rbx + tcb_t.t1]
  sub eax, [rbx + tcb_t.t0]
  mov [tc_sy1], eax
  mov eax, [rbx + tcb_t.kind]                     ; tc_kind as RW_TC_KIND has it
  and eax, 15
  mov ecx, [rbx + tcb_t.n]
  and ecx, 15
  shl ecx, 4
  or eax, ecx
  mov ecx, [rbx + tcb_t.w]
  and ecx, 0xfff
  shl ecx, 8
  or eax, ecx
  mov ecx, [rbx + tcb_t.h]
  and ecx, 0xfff
  shl ecx, 20
  or eax, ecx
  mov [tc_kind], eax                              ; (0, kind 0: not made, below)
  mov eax, [rbx + tcb_t.t0]
  shl eax, 16
  or eax, [rbx + tcb_t.s0]
  mov [tc_org], eax
  mov eax, [rbx + tcb_t.t1]
  shl eax, 16
  or eax, [rbx + tcb_t.s1]
  mov [tc_fin], eax
  call tc_shape
  mov eax, [tc_mode]
  cmp eax, TCM_Z
  je .go
  cmp eax, TCM_C
  jne .none
.go:
  mov eax, [rbx + tcb_t.place]                    ; tc_base: the place, in words
  mov edx, eax
  and edx, 0xfffff
  add edx, edx
  test eax, 1 << 20
  jz .bank
  add edx, [g_recfg + recfg.tbank]
.bank:
  mov [tc_base], edx
  mov r12d, [rbx + tcb_t.t0]
  inc r12d
  shr r12d, 1                                     ; r12d = the row pair: T / 2
  mov r13d, [rbx + tcb_t.t1]
  sub r13d, [rbx + tcb_t.t0]
  inc r13d
  shr r13d, 1                                     ; h / 2 row pairs (none: nothing written)
  jz .none
  add r13d, r12d                                  ; r13d = past the last
  mov edi, [rbx + tcb_t.s1]
  sub edi, [rbx + tcb_t.s0]
  inc edi
  imul edi, [tc_nsl]
  add edi, 3
  and edi, ~3                                     ; edi = K, a row pair's words: w slices rounded up to 4
.rp:
  mov r14d, [rbx + tcb_t.s0]
  shr r14d, 1                                     ; r14d = the column pair, from S / 2
  mov esi, edi                                    ; esi = the row pair's words still to make
.piece:
  mov r8d, [tc_cols]                              ; a piece: from column pair r14d to its strip's end, or
  shr r8d, 1                                      ; the words left: one run on
  mov eax, r14d
  xor edx, edx
  div r8d                                         ; eax = the strip, edx = the column pair in it
  mov r15d, eax
  mov ecx, edx
  imul ecx, [tc_nsl]
  add ecx, ecx                                    ; the first: tc_base + strip per + row pair rpw +
  mov eax, r15d                                   ; 2 nsl (the column pair in the strip)
  imul eax, [tc_per]
  add ecx, eax
  mov eax, r12d
  imul eax, [tc_rpw]
  add ecx, eax
  add ecx, [tc_base]
  mov eax, r8d
  sub eax, edx                                    ; the strip's column pairs from it
  add r14d, eax                                   ; (the next piece's first)
  imul eax, [tc_nsl]
  add eax, eax
  cmp eax, esi
  cmova eax, esi                                  ; the piece's words
  sub esi, eax
  xchg eax, ecx                                   ; eax = the first, ecx = the words
  call tc_addrun
  test esi, esi
  jnz .piece
  inc r12d
  cmp r12d, r13d
  jb .rp
.none:
  call tc_end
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

; tc_addrun(eax = the first word, ecx = the words): a copy's words made here (raster_gl_tcopy) the GPU's: tex_own's
; bits, and runs of at most 64 for tc_flush (tcopy.comp makes each word on its own); none past texture memory.
; Clobbers the volatile registers.
tc_addrun:
  push rsi
  push rdi
  sub rsp, 40
  mov esi, eax
  lea edi, [rax + rcx]
  cmp edi, [g_recfg + recfg.twords]
  jbe .fits
  mov edi, [g_recfg + recfg.twords]
.fits:
  cmp esi, edi
  jae .out
  mov r8, [tex_own_ptr]
  mov eax, esi
.bit:
  bts [r8], eax                                   ; (bit eax of the array)
  inc eax
  cmp eax, edi
  jb .bit
.run:
  mov ecx, [tc_nruns]
  cmp ecx, TC_RUNS
  jb .room
  call tc_flush
  xor ecx, ecx
.room:
  mov r8, [tc_buf_ptr]
  lea r8, [r8 + TC_HDR*4]
  mov [r8 + rcx*8], esi
  mov eax, edi
  sub eax, esi
  mov edx, 64
  cmp eax, edx
  cmova eax, edx
  mov [r8 + rcx*8 + 4], eax
  inc dword [tc_nruns]
  add esi, eax
  cmp esi, edi
  jb .run
.out:
  add rsp, 40
  pop rdi
  pop rsi
  ret

; u32 raster_tex_dump(char *path rcx): texture memory as this stage has it, both banks (g_recfg's twords u32s:
; 2^20 an RM4's, 2^22 an RM5's), into a file:
; the CPU's words (g_texw) but where tex_own marks the GPU's (a texture copy's), which are read back for this
; (vk_read_tm; nothing else brings them to the host).  gfxview -X; rerast --tex writes the model's.  Runs waiting
; are recorded first.  0 = ok.
raster_tex_dump:
  push rbx
  push rsi
  push rdi
  push r12
  sub rsp, 56
  mov r12, rcx
  call tc_flush
  call vk_read_tm
  test rax, rax
  jz .fail
  mov rbx, rax                                    ; the GPU's words (rb: the host's buffer)
  mov rsi, [g_texw_ptr]
  mov rdi, [tex_own_ptr]
  xor ecx, ecx
.w:                                               ; the CPU's word where the bit is clear
  mov eax, ecx
  shr eax, 5
  mov edx, ecx
  and edx, 31
  bt [rdi + rax*4], edx
  jc .gpu
  mov eax, [rsi + rcx*4]
  mov [rbx + rcx*4], eax
.gpu:
  inc ecx
  cmp ecx, [g_recfg + recfg.twords]
  jb .w
  mov rcx, r12
  mov rdx, rbx
  mov r8d, [g_recfg + recfg.twords]
  shl r8d, 2
  call os_write_file
  xor eax, 1                                      ; (0: written)
  jmp .out
.fail:
  mov eax, 1
.out:
  add rsp, 56
  pop r12
  pop rdi
  pop rsi
  pop rbx
  ret

; ── the DG2's XMAPs: what scan-out needs of them ────────────────────────────────────────────────
; void gfx_vc(u32 VC address ecx, u32 value edx): a write on the DG2's VC bus (the CPU through
; the MPG's VCWRITE registers, the GE through gfx_mpg_vc, or a display list).  What the display
; needs is kept in present.comp's tables, the gamma table and those after it in vk_lut (the
; emulator's own copy, disp_master: each present copies it into its frame slot's part of the lut
; buffer, so nothing here reaches a present already recorded):
;   - The XMAPs: the display-ID table (register n < 0x20), the popup display ID (0x28) and the
;     colormap (address 0x38, data
;     0x3A auto-incrementing, 30 bits).  Every XMAP gets the same values (the software writes
;     them all, or the broadcast copy at 0xAA00), so one copy stands for all (venice.h
;     V_DG_XMAP_*; GUESS, as tools/re/repipe/raster.c).  (What reads back keeps one per XMAP:
;     gfx_vc_read, below, whose rb_ state every write here also fills.)
;   - The IMP's registers, VC 0xB303 under 0xB300's control (.ie_write): its display-ID entries'
;     BUFFER bit (0x08) picks the colour buffer shown, and a write that flips it counts as a
;     guest swap (g_swaps).
;   - The SRAM, VC 0x0000-0x7FFF: 32K words of display lists (venice.h STAGE_*).  A list is
;     tagged words: data (bits 31:30 = 0) written to the current address, 0x4000xxxx an address,
;     0x8000xxxx a call, 0xC0000000 a return, 0xE0000000 a wait (STAGE_TAG_*).
;   - HLIST, VC 0xB080: a list fed one word at a time (the GE's colormap and display-ID loads,
;     through MPG-side register 0x42), executed as it arrives.
;   - VLIST, VC 0xB0A0: a call queued for the retrace, here run at once to its return (GUESS
;     that the timing doesn't matter: the kernel patches a routine, then calls it).  The
;     permanent entry the VC runs every retrace (SRAM 0x100: frame swaps, gamma) isn't run.
;   - The cursor chips, VC 0xAC00-0xAC03 (venice.h V_DG_CURSOR_*: two 64x64 cursor generators,
;     Brooktree Bt431-like, side by side in the word's two low bytes): address pointer low /
;     high, cursor RAM data, register data; both data ports step the pointer.  RAM: 512 bytes
;     per chip, a 64-pixel row in 8 bytes, MSB first; the high-byte chip's bit is the pixel's
;     bit 1, the low-byte chip's bit 0 (X's cursors: the outline in bit 0, the shape in bit 1).
;     Registers: 0 command (bit 6 = cursor on: 0x48 on, 0x08 off, 0x28 crosshair), 1-4 x low /
;     high, y low / high (12 bits each).
;   - The RGB DAC (V_DG_RGBDAC_*: a Bt462 per channel, see gfx_vc_read): address 0xB800 /
;     0xB801 (the low byte, then ADDR8-9: the address is 10 bits), data 0xB802 (the register
;     space: the cursor's colours 1-3 at 0x101-0x103) or 0xB803 (the primary RAM, 1024
;     entries).  A word is 0x00BBGGRR (DAC_0, red, in the low byte; GUESS from what X loads into
;     the cursor's colours: white for the outline, red or black inside).  The address steps
;     after each data word, the primary RAM's from 0x3FF to 0, but not after a control
;     register's (0x200 on): Brooktree's Bt461/462 datasheet (the 1991 databook, 4-242 and
;     4-243).  The primary RAM is the guest's gamma table: entry i is what the display shows for
;     the 12-bit values 4 i .. 4 i + 3 (the DG2 gives the DAC a colour's top 10 bits: GUESS; the
;     IMP's DITHER bit isn't modelled), its word copied as it is into the display table's words
;     4 i .. 4 i + 3; present.comp takes each channel's byte.  Before the guest loads it the
;     table is IRIX's own (vk.asm fill_lut).  The alternate RAM (register space 0x000-0x0FF,
;     which a pixel's ALT input selects) isn't shown: docs/re-display.md "Gamma".
; The kernel loads a cursor glyph by calling its eight 70-word routines (STAGE_CURSOR_CHUNK),
; each 64 cursor RAM words that the GE wrote into the SRAM; it moves the cursor by patching
; STAGE_CURSOR_POS (0x224) and calling it.  The position is also kept as g_dg_cur_x /
; g_dg_cur_y for sys/mouse.asm's -U log and sys/irixcur.asm, which shows the cursor between
; those loads where the kernel has it now (gfx_cur_show).
section .text
gfx_vc:
  cmp ecx, VC_SRAM
  jb .sram
  cmp ecx, 0xb080
  je .hlist
  cmp ecx, 0xb0a0
  je .vlist
  lea eax, [rcx - 0xac00]
  cmp eax, 3
  jbe .cursor
  lea eax, [rcx - 0xb800]
  cmp eax, 3
  jbe .dac
  lea eax, [rcx - 0xbb00]
  cmp eax, 3
  jbe .adac
  lea eax, [rcx - 0xae00]
  cmp eax, 3
  jbe .enc
  cmp ecx, 0xb300
  je .vdrc
  cmp ecx, 0xb302
  je .vdrc_data
  cmp ecx, 0xb303
  je .ie_write
  lea eax, [rcx - 0xa000]
  cmp eax, 0xb00
  jae .out                                        ; not an XMAP
  mov r9d, eax                                    ; read-back (gfx_vc_read): XMAP r9 (10 = all of
  shr r9d, 8                                      ; them) to r11 - 1, register r10
  lea r11d, [r9 + 1]
  movzx r10d, cl
  cmp r9d, 10
  jb .xb_reg
  xor r9d, r9d
  mov r11d, 10
.xb_reg:
  mov r8, [rb_xreg_ptr]
  mov eax, r9d
  shl eax, 8
  add eax, r10d
  mov [r8 + rax*4], edx
  lea r8, [rb_cptr]
  cmp r10d, 0x38
  je .xb_addr
  cmp r10d, 0x3a
  jne .xb_next
  mov ecx, [r8 + r9*4]                            ; colormap data: this XMAP's own address,
  lea eax, [rcx + 1]                              ; stepped
  and eax, CMAP_SIZE - 1
  mov [r8 + r9*4], eax
  mov eax, r9d
  shl eax, 15
  add ecx, eax
  mov eax, edx
  and eax, 0x3fffffff
  mov r8, [rb_clut_ptr]
  mov [r8 + rcx*4], eax
  jmp .xb_next
.xb_addr:
  mov eax, edx
  and eax, CMAP_SIZE - 1
  mov [r8 + r9*4], eax
.xb_next:
  inc r9d
  cmp r9d, r11d
  jb .xb_reg
  mov ecx, r10d
  mov r8, [vk_lut]
  test r8, r8
  jz .out                                         ; (no window)
  movzx ecx, cl
  cmp ecx, 0x20
  jb .did
  cmp ecx, 0x28
  jb .odid                                        ; (0x20-0x27: the overlay display IDs, venice.h
  je .pdid                                        ; XMAP_ODID; 0x29 the underlay's, XMAP_UDID:
  cmp ecx, 0x29                                   ; present.comp)
  je .udid
  cmp ecx, 0x38
  je .addr
  cmp ecx, 0x3a
  jne .out
  mov eax, [cmap_addr]                            ; colormap data
  and edx, 0x3fffffff
  mov [r8 + (CMAP_BASE)*4 + rax*4], edx
  inc eax
  and eax, CMAP_SIZE - 1
  mov [cmap_addr], eax
  mov dword [g_vk_dirty], 1
  ret
.addr:
  and edx, CMAP_SIZE - 1
  mov [cmap_addr], edx
  ret
.did:
  mov [r8 + (DID_BASE)*4 + rcx*4], edx
  mov dword [g_vk_dirty], 1
.out:
  ret
.pdid:
  mov [r8 + (XMAP_PDID)*4], edx
  mov dword [g_vk_dirty], 1
  ret
.odid:
  mov [r8 + (XMAP_ODID - 0x20)*4 + rcx*4], edx
  mov dword [g_vk_dirty], 1
  ret
.udid:
  mov [r8 + (XMAP_UDID)*4], edx
  mov dword [g_vk_dirty], 1
  ret
.vdrc:                                            ; V_DG_VDRC_CNTRL
  test edx, 1
  jz .vdrc_set
  test dword [vdrc_cntrl], 1
  jnz .vdrc_set
  mov dword [rb_vdrc_addr], 0                     ; MEM_ACCESS set: the VDRC SRAM's address
.vdrc_set:                                        ; counter restarts (see gfx_vc_read)
  mov [vdrc_cntrl], edx
  ret
.vdrc_data:                                       ; V_DG_VDRC_DATA: a VDRC SRAM byte, read-back
  test dword [vdrc_cntrl], 1                      ; only (the IMP addresses the video requests
  jz .out                                         ; use; scan-out doesn't need them)
  mov eax, [rb_vdrc_addr]
  inc dword [rb_vdrc_addr]
  and eax, VDRC_SRAM - 1
  mov r8, [rb_vdrc_ptr]
  mov [r8 + rax], dl
  ret
.ie_write:                                        ; V_DG_VDRC_IE_WRITE (venice.h): an IMP register
  test dword [vdrc_cntrl], 1                      ; in two bytes, A5..A0 (6:1) and D0 (7), then
  jnz .out                                        ; D5..D1 (4:0); the IMP's DID entries say which
  test dword [vdrc_cntrl], 2                      ; colour buffer the display shows (BUFFER, 0x08)
  jnz .ie_second
  FIELD eax, edx, 1, 63
  mov [ie_addr], eax
  shr edx, 7
  and edx, 1
  mov [ie_d0], edx
  ret
.ie_second:
  mov r8, [vk_lut]
  test r8, r8
  jz .out
  and edx, 31
  add edx, edx
  or edx, [ie_d0]
  mov eax, [ie_addr]
  mov ecx, [r8 + (IMP_DID)*4 + rax*4]
  xor ecx, edx
  test ecx, 8                                     ; (BUFFER flipped: a swap)
  jz .ie_put
  inc dword [g_swaps]
  mov ecx, eax                                    ; (the timeline: the display ID; pstat_swap
  call pstat_swap                                 ; keeps every register)
.ie_put:
  mov [r8 + (IMP_DID)*4 + rax*4], edx
  mov dword [g_vk_dirty], 1
  ret
.sram:
  mov rax, [dg_sram_ptr]
  mov [rax + rcx*4], edx
  ret
.hlist:                                           ; an address tag, or data for the address
  mov eax, edx
  shr eax, 30
  cmp eax, 1
  ja .out                                         ; (calls, returns, waits: none seen)
  jb .hldata
  movzx edx, dx
  mov [hl_addr], edx
  ret
.hldata:
  mov ecx, [hl_addr]
  cmp ecx, 0xb080
  je .out                                         ; (never itself)
  jmp gfx_vc
.vlist:
  mov eax, edx
  shr eax, 30
  cmp eax, 2
  jne .out                                        ; (only calls are queued)
  cmp dword [vl_busy], 0
  jne .out
  and edx, VC_SRAM - 1
  jmp vl_run
.cursor:
  movzx edx, dx
  cmp eax, 1
  jb .plo
  je .phi
  mov r8d, [cur_ptr]
  inc dword [cur_ptr]
  cmp eax, 2
  je .ram
  and r8d, 15                                     ; a register
  lea rax, [rb_curreg]                            ; (read-back: both chips)
  mov [rax + r8*2], dx
  lea rax, [cur_regs]
  mov [rax + r8], dl
  test r8d, r8d
  jnz .pos
  movzx ecx, dl                                   ; the command: on, off, crosshair
  mov [g_cur_cmd], ecx
  inc dword [g_cur_seq]
.pos:
  movzx ecx, byte [rax + 2]                       ; the position
  and ecx, 15
  shl ecx, 8
  mov cl, [rax + 1]
  mov [g_dg_cur_x], ecx
  movzx ecx, byte [rax + 4]
  and ecx, 15
  shl ecx, 8
  mov cl, [rax + 3]
  mov [g_dg_cur_y], ecx
  mov r8, [vk_lut]
  test r8, r8
  jz .out
  movzx ecx, byte [rax]                           ; for present.comp: on, x, y
  shr ecx, 6
  and ecx, 1
  mov [r8 + (CUR_CTL)*4], ecx
  mov ecx, [g_dg_cur_x]
  mov [r8 + (CUR_CTL + 1)*4], ecx
  mov ecx, [g_dg_cur_y]
  mov [r8 + (CUR_CTL + 2)*4], ecx
  mov dword [g_vk_dirty], 1
  ret
.ram:
  and r8d, 511
  mov r9, [rb_curram_ptr]                         ; (read-back: both chips)
  mov [r9 + r8*2], dx
  mov r9, [vk_lut]
  test r9, r9
  jz .out
  mov [r9 + (CUR_RAM + 128)*4 + r8], dl           ; the low-byte chip: bit 0
  shr edx, 8
  mov [r9 + (CUR_RAM)*4 + r8], dl                 ; the high-byte chip: bit 1
  mov dword [g_vk_dirty], 1
  inc dword [g_cur_seq]
  ret
.plo:
  mov byte [cur_ptr], dl
  ret
.phi:
  mov byte [cur_ptr + 1], dl
  ret
.dac:
  cmp eax, 1
  jb .dlo
  je .dhi
  mov r8d, [dac_addr]                             ; data, either port: the address (10 bits)
  and r8d, 0x3ff
  and edx, 0xffffff
  mov r9, [rb_dac_ptr]                            ; read-back: register space or primary RAM
  sub eax, 2
  shl eax, 12
  add r9, rax
  mov [r9 + r8*4], edx
  test eax, eax
  jnz .prim
  cmp r8d, 0x200                                  ; register space: the address steps, but not
  jae .out                                        ; for a control register (0x200 on)
  lea r9d, [r8 + 1]
  mov [dac_addr], r9d
  lea eax, [r8 - 0x101]                           ; colours 1-3 at 0x101-0x103
  cmp eax, 2
  ja .out
  mov r8, [vk_lut]
  test r8, r8
  jz .out
  mov [r8 + (CUR_COL + 1)*4 + rax*4], edx
  mov dword [g_vk_dirty], 1
  inc dword [g_cur_seq]
  ret
.prim:                                            ; the primary RAM: the address steps, 0x3FF
  lea r9d, [r8 + 1]                               ; to 0; entry r8 is what the display shows for
  and r9d, 0x3ff                                  ; 12-bit values 4 r8 .. 4 r8 + 3, the word as
  mov [dac_addr], r9d                             ; it is (R in the low byte: the header)
  mov r9, [vk_lut]
  test r9, r9
  jz .out
  shl r8d, 4
  mov [r9 + r8], edx
  mov [r9 + r8 + 4], edx
  mov [r9 + r8 + 8], edx
  mov [r9 + r8 + 12], edx
  mov dword [g_vk_dirty], 1
  ret
.dlo:
  mov byte [dac_addr], dl
  ret
.dhi:
  and dl, 3                                       ; (ADDR8-9: the address is 10 bits)
  mov byte [dac_addr + 1], dl
  ret
.adac:                                            ; the alpha DAC: read-back only
  cmp eax, 1
  jb .alo
  je .ahi
  mov r8d, [rb_adac_addr]
  and r8d, 0x3ff
  and edx, 0xffffff
  mov r9, [rb_dac_ptr]
  lea r9, [r9 + 0x2000]
  sub eax, 2
  shl eax, 12
  add r9, rax
  mov [r9 + r8*4], edx
  test eax, eax                                   ; the address steps as the RGB DAC's
  jnz .astep
  cmp r8d, 0x200
  jae .out
.astep:
  inc r8d
  and r8d, 0x3ff
  mov [rb_adac_addr], r8d
  ret
.alo:
  mov byte [rb_adac_addr], dl
  ret
.ahi:
  and dl, 3
  mov byte [rb_adac_addr + 1], dl
  ret
.enc:                                             ; the encoder: read-back only
  cmp eax, 1
  jb .enc_caddr
  je .enc_cdata
  cmp eax, 2
  je .enc_raddr
  mov eax, [rb_enc_rptr]                          ; a control register
  inc dword [rb_enc_rptr]
  movzx eax, al
  lea r8, [rb_enc_reg]
  mov [r8 + rax], dl
  ret
.enc_raddr:
  mov [rb_enc_rptr], edx                          ; (8 bits used)
  ret
.enc_caddr:                                       ; a colormap entry: its first byte
  movzx edx, dl
  lea edx, [rdx + rdx*2]
  mov [rb_enc_cptr], edx
  ret
.enc_cdata:
  mov eax, [rb_enc_cptr]
  lea r8d, [rax + 1]
  cmp r8d, ENC_CLUT
  jb .enc_cput
  xor r8d, r8d
.enc_cput:
  mov [rb_enc_cptr], r8d
  lea r8, [rb_enc_clut]
  mov [r8 + rax], dl
  ret

; vl_run(edx = SRAM address): run a display list from there to its return (or a wait), its data
; words going to gfx_vc.  Bounded: VL_STEPS words, VL_DEPTH nested calls.
vl_run:
  push rbx
  push rsi
  push rdi
  mov dword [vl_busy], 1
  mov ebx, edx                                    ; pc
  xor esi, esi                                    ; call depth
  mov edi, VL_STEPS
.next:
  dec edi
  js .done
  and ebx, VC_SRAM - 1
  mov rax, [dg_sram_ptr]
  mov edx, [rax + rbx*4]
  inc ebx
  mov eax, edx
  shr eax, 29
  cmp eax, 2
  jb .data
  cmp eax, 4
  jb .address
  cmp eax, 6
  jb .call
  ja .done                                        ; a wait: until the next retrace (GUESS: done)
  test esi, esi                                   ; a return
  jz .done
  dec esi
  lea rax, [vl_stack]
  mov ebx, [rax + rsi*4]
  jmp .next
.data:
  mov ecx, [vl_addr]
  call gfx_vc
  jmp .next
.address:
  movzx edx, dx
  mov [vl_addr], edx
  jmp .next
.call:
  cmp esi, VL_DEPTH
  jae .done
  lea rax, [vl_stack]
  mov [rax + rsi*4], ebx
  inc esi
  mov ebx, edx
  jmp .next
.done:
  mov dword [vl_busy], 0
  pop rdi
  pop rsi
  pop rbx
  ret

; void gfx_cur_show(u32 x ecx, u32 y edx): the cursor shown at the chips' position (x, y), 12 bits
; each, from the next present, until the chips are loaded again or this comes again; the chips
; and g_dg_cur_x / y keep what the hardware has.  A change marks the screen for a present
; (g_vk_dirty) and returns eax = 1 (else 0).  sys/irixcur.asm: IRIX's cursor where the kernel has
; it now.  Clobbers rax, r8.
gfx_cur_show:
  mov r8, [vk_lut]
  xor eax, eax
  test r8, r8
  jz .out
  and ecx, 0xfff
  and edx, 0xfff
  cmp ecx, [r8 + (CUR_CTL + 1)*4]
  jne .show
  cmp edx, [r8 + (CUR_CTL + 2)*4]
  je .out
.show:
  mov [r8 + (CUR_CTL + 1)*4], ecx
  mov [r8 + (CUR_CTL + 2)*4], edx
  mov dword [g_vk_dirty], 1
  mov eax, 1
.out:
  ret

; void gfx_mpg_vc(u32 value ecx, u32 high edx): the GE's MPG-side registers 0x41 and 0x42 (the
; VC bus), a 64-bit store at a time: the value in the low word, the VC address in the high word.
; 0x42 goes to HLIST (0xB080: the colormap and display-ID loads, 0x4000xxxx selecting the
; register) or to the SRAM (display-list patches, e.g. 0x4C33); 0x41 writes the SRAM (the cursor
; glyphs).  (GUESS that the two differ only in a FIFO: both are taken at once.)
gfx_mpg_vc:
  test edx, edx
  jnz .high
  mov [vcpair_lo], ecx
  ret
.high:
  movzx ecx, cx
  mov edx, [vcpair_lo]
  jmp gfx_vc

; ── Reading the DG2's memories back ─────────────────────────────────────────────────────────────
; u32 gfx_vc_read(u32 VC address ecx) -> eax, edx = 1, or edx = 0 when the address isn't one of
; these (sys/mpg.asm's vc_read then answers with the last word written there).  Only the RE
; diagnostics read them (ide's dg_mem, dg_list, dg_cursor, through the MPG's VCREAD registers;
; 2026-11-07), so this is kept apart from what scan-out needs, in the rb_ state at the end of this
; file, which gfx_vc fills on every write:
;   - The SRAM, from dg_sram (so what the GE and the display lists wrote reads back too).
;   - Every XMAP's registers, its display-ID table among them, and its colormap.  Each XMAP has
;     its own colormap address, set by 0x38 and stepped by every 0x3A read or write; a write to
;     the broadcast copy (0xAA00) goes to all ten, each at its own address.  INFERRED from ide:
;     dg_xmap_mem_test_xmap_cluts (0x461F88) loads through the broadcast copy and reads each XMAP
;     back.  A read from the broadcast copy reads XMAP 0 (GUESS).  Register 0x30, the read-only
;     status, isn't kept: vc_read answers it.  Scan-out still keeps one colormap and one address
;     for all (gfx_vc above), so a read never moves what the display shows.
;   - The cursor chips' RAM (0xAC02) and registers (0xAC03), both chips' bytes (high chip high).
;     A read steps the address pointer, as a write does; it's the same pointer scan-out's writes
;     use (cur_ptr: one chip pair, one pointer).
;   - The RGB DAC (0xB800) and the alpha DAC (0xBB00): four Bt462KPF160 RAMDACs (Ty, 2026-11-07),
;     three single-channel chips side by side in the word's byte lanes for RGB (ide writes
;     0x030303 to set the address to 0x303), one for alpha; a word is 24 bits.  +0/+1 address low
;     / high (ADDR0-7, then ADDR8-9: 10 bits), +2 the register space (the alternate RAM
;     0x000-0x0FF, overlay colours 0x100-0x11F, control registers 0x200-0x20C), +3 the primary
;     RAM (0x400 entries): the Bt46x C1:C0 selects (Brooktree's Bt461/462 datasheet, the 1991
;     databook, Table 1 on 4-242).  In normal mode (command register 2 bits 5:4 clear, as IRIX
;     sets it: 0x88) a chip takes a whole entry a cycle, so there's no red-green-blue sub-cycle:
;     the one address steps after each read or write of either data port, the primary RAM's
;     from 0x3FF to 0, but not after a control register's (the datasheet, 4-242 and 4-243).
;     INFERRED from ide's DAC test (0x4665C0): address 0, 0x400 writes to +3, address 0, 0x400
;     reads.  Index = address & 0x3FF in both spaces (GUESS for the register space's gaps, which
;     the datasheet calls invalid: what is written there is ignored, reads are undefined).
;   - The VDRC SRAM (0xB302, V_DG_VDRC_DATA): 128K bytes (VDRC_SRAM_SIZE) behind an address
;     counter that restarts when V_DG_VDRC_CNTRL's MEM_ACCESS bit (0) is set and steps with each
;     byte (venice.h).  The restart on the bit's 0 -> 1 edge only: INFERRED from ide's
;     XmapCntrlSram test (0x464230), which writes the control 0 then 1 before each pass.  Writes
;     land only while the bit is set (venice.h); a read steps the counter as a write does (GUESS).
;   - The video encoder (0xAE00, venice.h V_DG_ENC_*): a colormap of 256 entries of three bytes
;     (address 0xAE00, data 0xAE01: the address picks an entry, each data byte steps through its
;     three and on to the next), and control registers (address 0xAE02, data 0xAE03, stepping).
;     INFERRED from ide's encoder tests (0x4685A8: address 0, values, address 0, read back; the
;     colormap test writes address 0 then 0x300 bytes).  A byte each.
; Not on repipe's replays (they take only VC writes), so a read's step of cur_ptr or dac_addr
; isn't replayed; the software sets the address before every burst it writes (GUESS that it
; always does).  Leaf: clobbers rax, rdx, r8-r10; keeps ecx.
global gfx_vc_read
gfx_vc_read:
  mov edx, 1
  cmp ecx, VC_SRAM
  jb .sram
  lea eax, [rcx - 0xa000]
  cmp eax, 0xb00
  jb .xmap
  lea eax, [rcx - 0xac02]
  cmp eax, 1
  jbe .cursor
  lea eax, [rcx - 0xb802]
  cmp eax, 1
  jbe .dac
  lea eax, [rcx - 0xbb02]
  cmp eax, 1
  jbe .adac
  cmp ecx, 0xb302
  je .vdrc
  lea eax, [rcx - 0xae01]
  cmp eax, 2
  jbe .enc
.no:
  xor edx, edx
  ret
.sram:
  mov rax, [dg_sram_ptr]
  mov eax, [rax + rcx*4]
  ret
.xmap:
  movzx r10d, cl                                  ; the register
  cmp r10d, 0x30
  je .no
  shr eax, 8                                      ; the XMAP
  cmp eax, 10
  jb .x_one
  xor eax, eax                                    ; (the broadcast copy: XMAP 0)
.x_one:
  cmp r10d, 0x3a
  je .x_cmap
  shl eax, 8
  add eax, r10d
  mov r8, [rb_xreg_ptr]
  mov eax, [r8 + rax*4]
  ret
.x_cmap:
  lea r8, [rb_cptr]
  mov r9d, [r8 + rax*4]
  lea r10d, [r9 + 1]
  and r10d, CMAP_SIZE - 1
  mov [r8 + rax*4], r10d
  shl eax, 15
  add eax, r9d
  mov r8, [rb_clut_ptr]
  mov eax, [r8 + rax*4]
  ret
.cursor:                                          ; eax 0 the RAM, 1 the registers
  mov r8d, [cur_ptr]
  inc dword [cur_ptr]
  test eax, eax
  jnz .c_reg
  and r8d, 511
  mov r9, [rb_curram_ptr]
  movzx eax, word [r9 + r8*2]
  ret
.c_reg:
  and r8d, 15
  lea r9, [rb_curreg]
  movzx eax, word [r9 + r8*2]
  ret
.dac:                                             ; eax 0 the register space, 1 the primary RAM
  lea r10, [dac_addr]
  mov r9, [rb_dac_ptr]
  jmp .d_get
.adac:
  lea r10, [rb_adac_addr]
  mov r9, [rb_dac_ptr]
  lea r9, [r9 + 0x2000]
.d_get:
  mov r8d, [r10]
  and r8d, 0x3ff
  shl eax, 12
  add r9, rax
  test eax, eax
  mov eax, [r9 + r8*4]
  jnz .d_step                                     ; the address steps (0x3FF to 0), but not for
  cmp r8d, 0x200                                  ; a control register (register space 0x200 on),
  jae .d_ret                                      ; as gfx_vc's writes
.d_step:
  inc r8d
  and r8d, 0x3ff
  mov [r10], r8d
.d_ret:
  ret
.vdrc:
  mov eax, [rb_vdrc_addr]
  inc dword [rb_vdrc_addr]
  and eax, VDRC_SRAM - 1
  mov r8, [rb_vdrc_ptr]
  movzx eax, byte [r8 + rax]
  ret
.enc:                                             ; eax 0 colormap data, 1 control address
  cmp eax, 1                                      ; (not kept: vc_read answers), 2 control data
  je .no
  jb .e_cmap
  mov eax, [rb_enc_rptr]
  inc dword [rb_enc_rptr]
  movzx eax, al
  lea r8, [rb_enc_reg]
  movzx eax, byte [r8 + rax]
  ret
.e_cmap:
  mov eax, [rb_enc_cptr]
  lea r8d, [rax + 1]
  cmp r8d, ENC_CLUT
  jb .e_cnext
  xor r8d, r8d
.e_cnext:
  mov [rb_enc_cptr], r8d
  lea r8, [rb_enc_clut]
  movzx eax, byte [r8 + rax]
  ret

; ── The state, for a capture (gfx/capture.asm, docs/re-renderer.md "Captures") ───────────────────────────────
; Everything this stage keeps between words is in one range of its state, rst_0 to rst_1, and in
; three of its arrays: texture memory, the open image's pixels and the DG2's SRAM.  (The draw list is
; empty when a capture starts, vk_draw's doing; the other arrays raster_state_fix makes stale.)  A
; capture copies these, and a restore copies them back, so nothing here needs listing variable by
; variable.  What does need care is in raster_state_fix.  g_raster_state describes them for
; capture.asm:
;   +0   the range's place in pipe_t, then the arrays' pointers' places, 32 bits each
;   +16  when this object was assembled (__?POSIX_TIME?__): logged when a capture's differs, since
;        raster.asm is assembled once and linked into every emulator and gfxview, so one build's
;        executables agree
;   +24  RS_LAYOUT bytes that must be equal for a capture to load: the range's size, the arrays', then
;        the offsets of labels spread through the range.  A changed layout (a variable added, moved or
;        resized) changes one of these, so a capture from another layout is refused rather than loaded
;        wrongly; a rebuild that leaves the layout alone keeps its captures good
global g_raster_state, raster_state_fix
section .rdata
align 8
g_raster_state:
  dd rst_0, PIPE_OFS(g_texw_ptr), PIPE_OFS(img_buf_ptr), PIPE_OFS(dg_sram_ptr)
  dq __?POSIX_TIME?__
  dd rst_1 - rst_0, TEXM_WMAX * 4, FB_XW * 8, VC_SRAM * 4   ; +24 the range's size, the arrays'
  dd PIPE_OFS(rword) - rst_0
  dd PIPE_OFS(tex_dims) - rst_0
  dd PIPE_OFS(ed_e) - rst_0
  dd PIPE_OFS(te_v) - rst_0
  dd PIPE_OFS(cmap_addr) - rst_0
  dd PIPE_OFS(vcpair_lo) - rst_0                  ; +60 (capture.asm: a VC pair half done)

section .text
; raster_state_fix(): after a restore, what a copy of the bytes can't carry.  The pointers into the
; read-back buffer (snap_ptr, rc_ptr) are the old process's: dropped, as a dump drops them (rc_ok =
; 0), so a host read fetches again.  The draw list is empty (vk_draw ran before the capture, and
; pix_idx then starts a new image record anyway).  The decoded textures live on the GPU (TEXR, and
; tex_ctab says where): forgotten, so the next textured triangle decodes from g_texw, which was
; copied (tex_find compares tex_gen with tex_cgen every time).  The words texture copies made live
; on the GPU too (TMEM) and aren't carried: tex_own is cleared, so those words decode as the GEs'
; stand-ins in g_texw until the next copy, and a copy under way is dropped.  Nor are the pixel
; buffers' pictures: only which of them is drawn into, which the list has to say again.  Clobbers
; the volatile registers.
raster_state_fix:
  xor eax, eax
  mov [snap_ptr], rax
  mov [rc_ptr], rax
  mov [rc_ok], eax
  mov [g_draw_n], eax
  mov dword [fog_rec], -1                         ; (no fog record in the list now, nor a
  mov dword [texf_rec], -1                        ; DRAW_TEXF, nor a DRAW_TLUT)
  mov dword [tlut_rec], -1
  mov [td_ok], eax                                ; (the plane table's decode: made again)
  mov [tex_cn], eax
  mov [tex_calloc], eax
  mov [tc_on], eax
  mov [tc_nruns], eax
  push rdi
  mov rdi, [tex_own_ptr]
  mov ecx, TEXM_WMAX / 32 + 2
  rep stosd
  pop rdi
  mov dword [pix_idx], -1
  mov eax, [tex_gen]
  not eax
  mov [tex_cgen], eax
  or dword [to_n], -1
  jmp draw_own

%ifdef RASTER_CHECK
%undef vk_tex
%undef vk_tcopy
; vk_tex and vk_tcopy as this file calls them when it is checked: gfx/test/texchk.c sees what they
; are given, and the list as it is then, first
tx_vk_tex:
  push rbx
  push rsi
  push rdi
  sub rsp, 48
  mov ebx, ecx
  mov rsi, rdx
  mov edi, r8d
  mov r9, [g_draw_cur]
  mov eax, [g_draw_n]
  mov [rsp + 32], rax
  call chk_tex
  mov ecx, ebx
  mov rdx, rsi
  mov r8d, edi
  add rsp, 48
  pop rdi
  pop rsi
  pop rbx
  jmp vk_tex

tx_vk_tcopy:
  push rbx
  push rsi
  sub rsp, 40
  mov rbx, rcx
  mov esi, edx
  mov r8d, [g_draw_n]
  call chk_tcopy
  mov rcx, rbx
  mov edx, esi
  add rsp, 40
  pop rsi
  pop rbx
  jmp vk_tcopy

; tx_found(): (tex_setup) what a triangle's texture is and what was found for it, to chk_find.
; Keeps eax
tx_found:
  push rax
  sub rsp, 128
  mov ecx, [tex_fmt]
  mov edx, [tex_t3]
  mov r8d, [tex_bc]
  mov r9d, [p1005]
  mov eax, [p3010]
  mov [rsp + 32], rax
  lea rax, [p1011]
  mov [rsp + 40], rax
  mov eax, [p101e]
  mov [rsp + 48], rax
  mov eax, [tex_base]
  mov [rsp + 56], rax
  mov eax, [tex_lf]
  mov [rsp + 64], rax
  mov eax, [tex_dims]
  mov [rsp + 72], rax
  mov eax, [tex_dplace]
  mov [rsp + 80], rax
  mov rax, [g_texw_ptr]
  mov [rsp + 88], rax
  mov rax, [tex_own_ptr]
  mov [rsp + 96], rax
  mov eax, [g_recfg + recfg.tbank]
  mov [rsp + 104], rax
  mov eax, [tex_gen]
  mov [rsp + 112], rax
  call chk_find
  add rsp, 128
  pop rax
  ret
%endif

PIPE_STATE_FITS PS_RASTER
