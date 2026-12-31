;
; hlegl.asm - venice HLE: IRIS GL's commands (phase 3), as DRAW_GL records
;
; ════════════════════════════════════════════════════════════════════════════════════════════════
;  The commands are docs/re/hle-irisgl.md's, word by word (libgl's code, the traces, and commands
;  injected into the reference model); SGI's names are build/re/ucode_versions/REPORT.md's Appendix
;  A.  The GL state is kept here, one copy a GE state bank (gfx/hle.asm p.hi 14: the GEs keep each
;  context's state in its bank; a new context's p.hi 16 resets it): the matrices (the viewing or
;  single stack, the projection stack, the texture matrix), the current colour and index, the
;  window (p.hi 1D), viewport and depth range, screen mask, draw buffers and draw mode, shading,
;  culling, the depth test, blending, line width and point size.
;
;  A primitive's vertices are assembled as they come: polygons into fans from their first vertex,
;  but 4 vertices into two triangles split as their normals say (qsplit), and a polygon under
;  concave(1) kept whole for ge.u's decomposition at END (cc_end: a fan or ear clipping); tmeshes
;  with SWAPTMESH, quad strips a quad at a time, lines and closed lines into segments, points.  Flat
;  shading colours each triangle or segment as its last vertex (a polygon: its last vertex for every
;  triangle, put on them at END; a closed line's last segment: its first vertex's).  A GL record
;  (gfx.inc DRAW_GL) carries them: its matrix (projection x viewing, or the single matrix), its
;  vertices in object coordinates with their colours, and the state; the GPU transforms them
;  (gl.vert: the RE's viewport and vertex grid) and does the RE's per-pixel work on fb (gl.frag;
;  vk.asm gl_run).  A record goes out at the primitive's END, or when it is full (the primitive goes
;  on in the next).  Clears are Fills (the compute path, in order with the records).
;
;  Coordinates: raster (x right, y up from the screen's bottom row); the window's origin is
;  where its coordinates start.  Textures: the downloads go into the JIT's texture memory and a
;  record names its texture by the registers u.lo 6D gives the raster (raster.asm raster_gl_tex
;  finds or decodes it as the record enters the draw list; gl.frag filters as raster.comp does).
;  Text: each character an Edge record with the glyph flag, as X's glyphs are; writeRGB /
;  writepixels, rectwrite (u.hi 7E) and lrectwrite (u.hi 8B) an Image record.  move / draw: line
;  records in clip coordinates.  Not yet (docs/re-hle.md "What it doesn't carry out yet"): the
;  GEs' exact line ends (gl.vert's bands), glyphs taller than 28 rows, the third vertex of three
;  past u.hi 50's clamp (ge.u's [0x351C]: hgl_cimax).
; ════════════════════════════════════════════════════════════════════════════════════════════════
;

%include "gfx.inc"
%include "hostcpu.inc"
%include "short.inc"                              ; (sys/: shorter instructions)
%include "logf.inc"                               ; (sys/: LOG)

default rel
bits 64

extern g_hle_apart                                ; (gfx/hle.asm)
extern hle_put, g_hle_texw, raster_tex_words, g_hle_tcopy, raster_gl_tcopy
extern mpgw                                       ; (gfx/hle.asm: a GE's MPG-side store)
PIPE_EXTERN g_hle_vf                              ; (gfx/hle.asm: the release in use, VF_*)
extern log_str, log_nl, log_hex32
extern pl_kind                                    ; (gfx/hlex.asm: the raster's plane rule)
extern img_hdr, snap_put                          ; (gfx/hlex.asm: an Image record's header, a Snap)
PIPE_EXTERN scr_w, scr_h, scr_px                  ; (gfx/hlex.asm: X's screen, u.hi C0's)
PIPE_EXTERN g_recfg                               ; (gfx/vof.asm: the configuration, gfx.inc recfg)
PIPE_EXTERN g_mss_w, g_mss_h, g_mss_n             ; (gfx/vof.asm: the multisample store)

global hgl_init, hgl_bank, hgl_initctx, hgl_newctx, hgl_window
global hgl_xtab, hgl_xsend, hgl_tlwords, hgl_tlsend
global hgl_bgn, hgl_end, hgl_pclos, hgl_swaptmesh, hgl_v2f, hgl_v3f, hgl_v4f, hgl_v2i, hgl_v3i
global hgl_c3f, hgl_c4f, hgl_cpack, hgl_color, hgl_colorf, hgl_c3i
global hgl_loadmatrix, hgl_multmatrix, hgl_mmode, hgl_translate, hgl_scale, hgl_push, hgl_pop
global hgl_rotx, hgl_roty, hgl_rotz, hgl_viewport, hgl_scrmask, hgl_colormode, hgl_loadbanks
global hgl_linewidth, hgl_pntsize, hgl_clear, hgl_blendfunction, hgl_blendcolor, hgl_logicop, hgl_gllogicop
global hgl_lstyle, hgl_lsrepeat, hgl_gllstip, hgl_glpmode
global hgl_shademodel, hgl_face, hgl_subpixel, hgl_concave, hgl_zbuffer, hgl_zfunction, hgl_zwritemask
global hgl_n3f, hgl_t2f, hgl_t3f, hgl_t1f, hgl_t2i, hgl_t1i, hgl_lighting, hgl_nmode, hgl_lmcolor, hgl_material, hgl_backmaterial
global hgl_unbindback, hgl_lmodel, hgl_light, hgl_unbindlight
global hgl_texload, hgl_texmore, hgl_texbind, hgl_notex, hgl_texflush, hgl_glcullface, hgl_glfrontface, hgl_acbuf, hgl_acsize, hgl_cv
global hgl_gltexenv, hgl_gltexparam, hgl_glteximg0
global hgl_selmode, hgl_initnames, hgl_loadname, hgl_pushname, hgl_popname
global hgl_glrmode, hgl_glfbtype, hgl_gldrawother, hgl_glpass, hgl_feedback, hgl_passthru, hgl_flush
global hgl_run, hgl_settle                        ; (gfx/hle.asm hle_run)
global hgl_cmov, hgl_strbgn, hgl_char, hgl_strend, hgl_nv
global hgl_rp2f, hgl_rp2i, hgl_rp3f, hgl_rp3i, hgl_rp4f, hgl_rp4i, hgl_bitmap, hgl_bmend, hgl_bitmapaf
global hgl_glstipple, hgl_wmpack, hgl_clipdef, hgl_clipon
global hgl_evdef, hgl_evpt2, hgl_evpt3, hgl_evpt4, hgl_evbgn, hgl_evend, hgl_evc2
global hgl_evdef1, hgl_evdis, hgl_evpt1, hgl_evc1
global hgl_pattern, hgl_patton, hgl_afunction, hgl_polymode, hgl_texreg, hgl_curmat, hgl_vmat, hgl_getcolor
global hgl_pmat, hgl_tmat, hgl_gpos, hgl_cpos, hgl_scrbox, hgl_rdspan
global hgl_movef, hgl_movei, hgl_drawf, hgl_drawi, hgl_rmvf, hgl_rmvi, hgl_rdrf, hgl_rdri
global hgl_v2s, hgl_v2sl, hgl_v3s, hgl_v3sl, hgl_v4s, hgl_v4sl, hgl_v2d, hgl_v3d, hgl_v4d
global hgl_c4i, hgl_c3s, hgl_c3sl, hgl_c4s, hgl_c4sl
global hgl_t3i, hgl_t2s, hgl_t2sl, hgl_t3s, hgl_t3sl, hgl_t4s, hgl_t4sl, hgl_t2d, hgl_t3d, hgl_t4d
global hgl_pmvf, hgl_pmvi, hgl_rpmvf, hgl_rpmvi, hgl_pdrf, hgl_pdri, hgl_rpdrf, hgl_rpdri, hgl_curveit
global hgl_tgon, hgl_tgdef, hgl_wpix, hgl_rectw, hgl_lrect, hgl_pixmode, hgl_rdmode, hgl_stencil, hgl_swmask
global hgl_glcfg, hgl_glbgn, hgl_glc3f, hgl_glc4f, hgl_glrot, hgl_glvp, hgl_glsc, hgl_glena
global hgl_gldis, hgl_glmat, hgl_gllight, hgl_gllm, hgl_glcm, hgl_glsfunc, hgl_glsop, hgl_glsclr
global hgl_glcmask, hgl_glbf, hgl_glbeq, hgl_glaf, hgl_glclear, hgl_tcdef, hgl_tcgo, hgl_dispoly
global hgl_poffset, hgl_hist, hgl_minmax, hgl_gethist, hgl_getmm, hgl_convpar
global hgl_copy, hgl_cpgo, hgl_cpzoom
global hgl_glbank, hgl_gldb, hgl_gldr, hgl_glcval, hgl_glcdep, hgl_gllmf, hgl_glcolx, hgl_glrectf, hgl_glrecti
global hgl_glindexi, hgl_glindexf, hgl_glpusha, hgl_glpopa, hgl_imask, hgl_cimax, hgl_auxplanes
global hgl_rectzoom, hgl_lrectf, hgl_pixxfer, hgl_unpack, hgl_pmset, hgl_pmdata, hgl_pminit
global hgl_fogon, hgl_fogdef, hgl_glfogf, hgl_glfogi, hgl_depthcue, hgl_rgbrange
global hgl_glerrrec, hgl_glerr, hgl_glstip, hgl_glclip, hgl_glcur, hgl_gllget, hgl_glmget
global hgl_gltgget, hgl_glget
global hgl_gltexgen, hgl_glrb, hgl_t4f, hgl_t4i, hgl_v4i, hgl_n3i, hgl_n3s, hgl_n3b
global hgl_glmati, hgl_gllighti
global hgl_linesmooth, hgl_pntsmooth, hgl_polysmooth, hgl_glhint, hgl_eflag, hgl_mspnt
global hgl_ms, hgl_mspat, hgl_mslay, hgl_glsmask, hgl_sphmode, hgl_sphcolor, hgl_sphdraw

NBANK           equ 16                            ; (gfx/hle.asm BANKS)
MSTACK          equ 32                            ; matrix stack depth (hle-irisgl.md: 32)
VWORDS          equ 16                            ; a record's vertex: x y z w, R G B A, the normal
                                                  ; and word 11 (1.0 unlit; plus 2 x a polymode edge
                                                  ; triangle's hidden edges on its first vertex:
                                                  ; emask), u v r q (the texture's): 64 bytes, one
                                                  ; move (COPYV, put_vertex)
%if VWORDS * 4 != 64
%error "COPYV and put_vertex move a vertex's 64 bytes at once"
%endif
PB_MAX          equ 12                            ; an IRIS GL polygon's batch of vertices (pb_add:
                                                  ; the GEs' table)
OL_MAX          equ 512                           ; a pmv / pdr polygon's outline list (ol_v: libgl's
                                                  ; circf sends 80 vertices; more: the batch's)
CCV_MAX         equ 143                           ; a concave polygon's vertices at most (ge.u's
                                                  ; table: 0x80 bytes each from 0x38C0; cc_end)
REC_ENT         equ 1024                          ; entries a record holds at most
NAME_MAX        equ 0x200                         ; the name stack's names (ge.u: push stops there)
GLNAME_MAX      equ 0x100                         ; OpenGL's (32 bits: ge.u's sub_FFEB3BE8)
SEL_IRIS        equ 1                             ; gls.sel: IRIS GL's select mode (u.hi 49),
SEL_GL          equ 2                             ; OpenGL's (u.lo E5 SELECT)
FB_IRIS         equ 1                             ; gls.fb: IRIS GL's feedback mode (u.hi 48),
FB_GL           equ 2                             ; OpenGL's (u.lo E5 FEEDBACK)
AT_DEPTH        equ 16                            ; glPushAttrib's frames (libGLcore's stack: past
                                                  ; it no u.lo 9F, GL_STACK_OVERFLOW)
HG_LEV          equ 4097                          ; EXT_histogram: a table's levels, a channel's
HG_WORDS        equ 4 * HG_LEV                    ; rne(v 4096) (hm_px), four tables a bank
REC_V0          equ DRAW_WORDS + 16               ; its blocks' word, or its vertices' without any
                                                  ; (the matrix at 28)
LT_WORDS        equ GL_LB_LIGHT                   ; a light's words (gl.vert)
LS_SEGMAX       equ 256                           ; a stippled line record's segments at most (ls_seg)
BLK_MAX         equ GL_LB_BASE + LT_WORDS * 8 + GL_BLK_WORDS + GL_RB_T5   ; its blocks' words at
                                                  ; most: the lighting block's (gl.vert) and every
                                                  ; other's (layout.inc) with a round point table,
                                                  ; a stippled line record's counts aside: it ends
                                                  ; at LS_SEGMAX segments (below)
RP_CACHE        equ 8                             ; rp_block's tables kept (a power of 2)
RP_KEY          equ 8                             ; an entry's key words: the four places, n | D << 8
                                                  ; | the table's index << 16, unused
RP_ENT          equ RP_KEY + GL_RB_T5             ; an entry's words: its key, then its table
REC_VMAX        equ (REC_ENT * DRAW_WORDS - REC_V0 - BLK_MAX) / VWORDS / 6 * 6   ; its vertices
                                                  ; (whole triangles and segments)
REC_VMAXL       equ (REC_ENT * DRAW_WORDS - REC_V0 - BLK_MAX) / (VWORDS + 4) / 6 * 6
                                                  ; and with their lighting places (rec_lpos)
%if REC_V0 + BLK_MAX + LS_SEGMAX + 2 * LS_SEGMAX * (VWORDS + 4) > REC_ENT * DRAW_WORDS
%error "a stippled line record's LS_SEGMAX segments don't fit a record"
%endif
REC_VW          equ (DRAW_WORDS + REC_V0 + BLK_MAX + LS_SEGMAX + 15) / 16 * 16   ; grec's word where the
                                                  ; open record's vertices are put, a cache line's
                                                  ; first, and where they stay: rec_flush works the
                                                  ; header out at grec's start, then moves it to where
                                                  ; it, the matrix and the blocks end at the vertices

; the primitives (u.lo 01-06)
VX_GEN          equ 1                             ; vx_way: vertex's own way; the texture coordinate
VX_TC           equ 2                             ; scaled (or as it is); the same through the
VX_MAT          equ 3                             ; texture matrix

PR_POINT        equ 1
PR_LINE         equ 2
PR_CLOSEDLINE   equ 3
PR_POLYGON      equ 4
PR_TMESH        equ 5
PR_QSTRIP       equ 6
PR_LINES        equ 7                             ; OpenGL's (u.lo 57-60): GL_LINES, TRIANGLES,
PR_TRIS         equ 8                             ; QUADS, TRIANGLE_FAN and POLYGON (their flat
PR_QUADS        equ 9                             ; shading GL's), POINTS (no graphics position)
PR_FAN          equ 10
PR_GLPOLY       equ 11
PR_GLPOINT      equ 12

; polymode (u.hi 3C; GL/glconsts.h PYM_*), and the records a surface goes into under it (gfx.inc DRAW_GL [3])
PYM_FILL        equ 1
PYM_POINT       equ 2
PYM_HOLLOW      equ 4
PYM_LINE_FAST   equ 5
RK_SMOOTH       equ 5                             ; lines drawn smooth (rec_flush: linesmooth on);
                                                  ; 6 points (pntsmooth)
RK_PSMOOTH      equ 7                             ; triangles drawn smooth (polysmooth, POLYGON_SMOOTH)
RK_EDGES        equ 3                             ; triangles drawn as their edges (vk.asm: polygon mode LINE)
RK_VERTS        equ 4                             ; triangles drawn as their vertices (polygon mode POINT)
RK_SEDGES       equ 8                             ; RK_EDGES stippled: each triangle's edges as a line
                                                  ; list (gl.vert stip_edge)
RK_WLINES       equ 9                             ; lines wider than a pixel: the RE's band, triangles
RK_WEDGES       equ 10                            ; (gl.vert band); RK_EDGES so, stippled or not
RK_MSLINES      equ 11                            ; multisampled lines and points (F_MS): the true
RK_MSPTS        equ 12                            ; rectangle, the square (gl.vert ms_seg, ms_point)
PRIM_SPH        equ 5                             ; rec_prim's fast spheres (hgl_sphdraw: kind 0 in
                                                  ; their record, sph_flush)

; the record's [7] flags (gfx.inc DRAW_GL; layout.inc's GL_F_*; gl.vert, gl.frag)
F_RGB           equ GL_F_RGB
F_SNAP          equ GL_F_SNAP
F_POPUP         equ GL_F_PLANE
F_CULLBACK      equ GL_F_CULLB
F_CULLFRONT     equ GL_F_CULLF
F_LIT           equ GL_F_LIT
F_TWOSIDE       equ GL_F_TWOSIDE
F_TEX           equ GL_F_TEX
F_PAT           equ GL_F_PAT
F_FRAG          equ GL_F_FRAG
F_FOG           equ GL_F_FOG
F_CLIP          equ GL_F_CLIP
F_SMOOTH        equ GL_F_SMOOTH
F_STIP          equ GL_F_STIP
F_CENTRE        equ GL_F_CENTRE
F_LPOS          equ GL_F_LPOS
F_XMAG          equ GL_F_XMAG
F_TLUT          equ GL_F_TLUT
F_MS            equ GL_F_MS
F_RPT           equ GL_F_RPT
F_SPH           equ GL_F_SPH
EV_MAXP         equ 64                            ; an evaluator patch's points at most (8 x 8)
F_GLSNAP        equ GL_F_GLSNAP
E_ONE           equ 0x80000                       ; an Edge record's units: 2^19 a pixel (gfx.inc;
E_HALF          equ 0x40000                       ; hlex.asm's)
RP_LIM          equ 1 << 20                       ; the raster position kept within +-RP_LIM
TL_WORDS        equ 516                           ; a bank's lookup table state (tl_tab: tl_table)
PMI_WORDS       equ 4 * 4096                      ; IRIS GL's pixel maps (pm_tab: R, G, B and A)
PM_WORDS        equ 10 * 4096                     ; a bank's pixel map words (pm_tab: ten maps of
                                                  ; 4096, GUESS at libGLcore's MAX_PIXEL_MAP_TABLE)
GDB_BACK        equ 1                             ; gls.gldb, an OpenGL window's buffers (hgl_glcfg):
GDB_RIGHT       equ 2                             ; double buffered; stereo; and how many auxiliary
GDB_AUX         equ 4                             ; buffers, times GDB_AUX
ZM_ON           equ 1                             ; gls.zcls (zoom_set): zoomed; 0 unzoomed
ZM_NONE         equ 2                             ; x or y 0 or NaN

struc gls
  .mmode:    resd 1                               ; 0: single (the viewing stack alone), else viewing
  .mcur:     resd 1                               ; which matrix the commands change: 0 viewing /
                                                  ; single, 1 projection, 2 texture, 3 colour
  .vsp:      resd 1                               ; the stacks' tops
  .psp:      resd 1
  .rgb:      resd 1                               ; colour mode: 1 RGB
  .col:      resd 4                               ; the current colour: R G B A in 0..1
  .cidx:     resd 1                               ; the current index (a float)
  .wx:       resd 1                               ; the window: its raster origin and size (p.hi 1D)
  .wy:       resd 1
  .ww:       resd 1
  .wh:       resd 1
  .vp:       resd 4                               ; the viewport: x, y, w, h (floats, the window's
                                                  ; coordinates: placed at each record)
  .zw5:      resd 1                               ; u.hi 2E words 5, 6: depth = floor(z_ndc w5 + w6)
  .zw6:      resd 1
  .sc:       resd 4                               ; the screen mask: x0, y0, x1, y1 (the window's)
  .nbuf:     resd 1                               ; gl_loadbanks: colour buffers drawn (0, 1, 2), the
  .bank:     resd 1                               ; first one's bank, the draw mode
  .dmode:    resd 1
  .lw:       resd 1                               ; line width, point size (floats)
  .psz:      resd 1
  .blend:    resd 1                               ; blending, as a record's [22] (0 none) ...
  .bcol:     resd 2                               ; ... its constant, as [23..24]
  .shade:    resd 1                               ; 0 flat, 1 Gouraud
  .cull:     resd 1                               ; F_CULLBACK / F_CULLFRONT
  .snap:     resd 1                               ; subpixel(1): F_SNAP
  .zon:      resd 1                               ; the depth test, its compare, its write mask
  .zfunc:    resd 1
  .zwr:      resd 1
  .prim:     resd 1                               ; the open primitive (PR_*), 0 none
  .n:        resd 1                               ; its vertices so far
  .swap:     resd 1                               ; tmesh: SWAPTMESH's, each one toggling it
  .tpar:     resd 1                               ; tmesh: 1 when its next triangle is turned
  .pstart:   resd 1                               ; a polygon's first vertex in the record
  .pline:    resd 1                               ; 1: the closed line is IRIS GL polymode LINE's
                                                  ; polygon (bgn; END: flat in its colour)
  .ccv:      resd 1                               ; concave (u.hi 39) on; 1: the open polygon is
  .pccv:     resd 1                               ; kept whole for END (bgn: cc_end)
  .nrm:      resd 4                               ; the current normal, texture coordinate
  .tc:       resd 4
  .lit:      resd 1                               ; lighting on (u.hi 32)
  .cbit:     resd 1                               ; an RGB colour command since the last normal
  .nmode:    resd 1                               ; nmode: 1 renormalise every normal
  .lmc:      resd 1                               ; lmcolor's mode
  .bmon:     resd 1                               ; a back material is bound
  .lmask:    resd 1                               ; the lights bound (a bit each)
  .lmodel:   resd 8                               ; the lighting model (u.hi 36)
  .mat:      resd 18                              ; the front and back materials (u.lo 4B / 4C)
  .bmat:     resd 18
  .lights:   resd LT_WORDS * 8                    ; the lights, as gl.vert reads them (hgl_light)
  .spn:      resd 1                               ; IRIS GL: the front material's exponent (mat_sn)
                                                  ; at the last u.hi 34 / 35 / 36 or RGB material,
                                                  ; the GEs' one-light specular scale's; and the
  .tsn:      resd 1                               ; last one of 1-128, their table's (gl.vert lit_ci)
  .gtab:     resd 1                               ; OpenGL: bit 0 / 1 the front / back material's
                                                  ; specular table built (u.hi 37 in RGB mode,
                                                  ; GL_SHININESS: hgl_colormode, hgl_glmat); none
                                                  ; in a new context (p.hi 13), when the GEs read
                                                  ; their DRAM's slot (0x03400000 + 4 KB a
                                                  ; context) unbuilt: as 0 (GUESS for a board's)
  .ns:       resd 12 * MSTACK                     ; the normal matrix stack (3 columns of 4)
  .ton:      resd 1                               ; texturing on (u.lo 6D; u.hi 5D off)
  .gtex:     resd 1                               ; the GEs' own TEXTURE_1D / 2D flags (u.lo 98 / 99
                                                  ; 0x0DE0 / 0x0DE1: bit 0 / 1, ge.u's 5E8 / 5EC),
                                                  ; which only send an OpenGL image as points
                                                  ; (ir_pchk); IRIX's libGLcore never sends them
  .tenv:     resd 1                               ; its environment, | 4 no alpha (a texture block's [20])
  .tsc:      resd 2                               ; u.lo 6D's s and t scale factors
  .treg:     resd 17                              ; the raster's registers u.lo 6D gives (a texture
                                                  ; block's [0..16])
  .tcol:     resd 2                               ; the environment colour (u.hi 9D 0x2D-0x2F): R | G
                                                  ; << 16, B, 12 bits each (a texture block's [21..22])
  .tclamp:   resd 3                               ; u.lo 6D's words 8 / 9 / 10, the raster's 0x1008 / 0x1009
                                                  ; / 0x100A: s / t / r clamp when set (a texture block's
                                                  ; [23..25]; r a 3D texture's)
  .tgsz:     resd 1                               ; the GEs' own 0x1005 (u.lo 6D's word 5, u.lo DA's 4):
                                                  ; the size they scale s and t by (tex_wh); u.lo D7's
                                                  ; and u.hi 9D's 0x1005 reach only the raster's (treg)
  .t101e:    resd 1                               ; 0x101E, the detail texture's place (u.lo 6D's
                                                  ; word 26, u.hi 9D's 0x26; a sharpen and detail
                                                  ; block's [32])
  .t2001:    resd 1                               ; 0x2001 (u.lo 6D's word 27, u.hi 9D's 0x27): bit 0
                                                  ; a shadow texture's LEQUAL (a texture block's [20]
                                                  ; bit 11: tex_block)
  .xtab:     resd 64                              ; the GEs' sharpen and detail tables (u.hi 64 /
                                                  ; 65: hgl_xtab), which u.hi 66 / 67 send to the
                                                  ; raster
  .rpx:      resd 1                               ; the raster position (cmov): its pixel in the
  .rpy:      resd 1                               ; window's coordinates, and whether it is valid
  .rpv:      resd 1
  .rpz:      resd 1                               ; (its z / w: a character's fragments' depth, glyph_frag)
  .rpq:      resd 3                               ; (for getcpos: what its x's and y's floor left, and
                                                  ; its window depth, an integer)
  .rpc:      resd 2                               ; the viewport's centre in the window, x and y, as
                                                  ; the GEs have it (ge_even; 0 before the bank's
                                                  ; first context)
  .gpos:     resd 4                               ; the graphics position: clip x y z w (getgpos)
  .gcol:     resd 4                               ; its colour, and the object point it came from
  .gobj:     resd 4
  .tgon:     resd 1                               ; texgen: the coordinates on (bit 0 S .. 3 Q),
  .tgmode:   resd 4                               ; each one's mode (TG_*: 0 none), eye plane (in
  .tgplane:  resd 16                              ; eye space: CONTOUR's, EYE_LINEAR's) and object
  .tgobj:    resd 16                              ; plane (LINEAR's, OBJECT_LINEAR's): the GEs keep
                                                  ; both, as GL does (hgl_gltexgen)
  .clip:     resd 1                               ; the window's clip test, every record's [18]
  .pat:      resd 1                               ; setpattern: on (u.hi 7A), its rows (u.hi 7B)
  .prow:     resd 32
  .afunc:    resd 1                               ; afunction: the compare (AF_*: 7 always), ref
  .aref:     resd 1
  .pmode:    resd 1                               ; polymode (u.hi 3C): PYM_FILL 1 .. LINE_FAST 5
  .lsm:      resd 1                               ; line smoothing (sm_block): 0 off, 1 SML_ON's box,
                                                  ; else the smoother (IRIS GL's linesmooth word, or
  .glls:     resd 1                               ; lsm_gl's), OpenGL's LINE_SMOOTH on, and its hint
  .gllsh:    resd 1                               ; (glHint's mode - 0x1100: 2 NICEST)
  .psm:      resd 1                               ; point smoothing, the same way: pntsmooth's word
  .glps:     resd 1                               ; or lsm_gl's; OpenGL's POINT_SMOOTH and its hint
  .glpsh:    resd 1
  .rpts:     resd 1                               ; msshape (u.hi 07) on: multisampled points round
                                                  ; (rec_flush, rp_block)
  .sph:      resd 1                               ; the fast spheres (u.hi CC: hgl_sphmode) on;
  .sphc:     resd 2                               ; sphcolor's R | G << 12 and B (u.hi D4, 12 bits);
  .zbits:    resd 1                               ; u.hi 3E's word 0 (0x20) and u.hi A2's (1), which
  .lb0:      resd 1                               ; the GEs' sphere mode tests for 0
  .pysm:     resd 1                               ; polygon smoothing: polysmooth's word, or OpenGL's
  .glpysh:   resd 1                               ; POLYGON_SMOOTH; its hint (kept, changes nothing)
  .ttob:     resd 1                               ; pixmode(PM_TTOB): lrectwrite's first row the top
  .psize:    resd 1                               ; pixmode(PM_SIZE): lrectread's bits a pixel (32);
  .rfmt:     resd 1                               ; u.hi 7C 0xD and 0xE: a read's format and type
  .rtype:    resd 1                               ; (libGLcore's codes, hgl_rdmode); u.hi A2 word 7:
  .rbank:    resd 1                               ; the read bank, 0 / 1, -1 the depth (hgl_rdmode)
  .dfmt:     resd 1                               ; u.hi 7C 0xB: a draw's format (libGLcore's code,
                                                  ; 8 GL_STENCIL_INDEX: hgl_lrect)
  .dcue:     resd 1                               ; depthcue (u.hi 51) and u.hi 52's words: zmin,
  .dcp:      resd 8                               ; zmax, the slopes R, G, B, the offsets R, G, B
  .pmexp:    resd 1                               ; pixmode(PM_EXPAND) and its PM_C0 and PM_C1:
  .pmc0:     resd 1                               ; lrectwrite's 1-bit pixels as these values (0,
  .pmc1:     resd 1                               ; 0, 0 at first: GUESS)
  .ishift:   resd 1                               ; u.hi 7C 0 (PM_SHIFT, OpenGL's INDEX_SHIFT) and,
  .ioff:     resd 1                               ; in an OpenGL context, 6 (INDEX_OFFSET) << 4: ge.u's
                                                  ; ctx + 0x57B0 and 0x57E4 (0 at first: it_index)
  .zoomx:    resd 1                               ; rectzoom / glPixelZoom (u.hi 84: hgl_rectzoom,
  .zoomy:    resd 1                               ; the two words in this order): lrectwrite's
                                                  ; factors, floats (1.0 at first)
  .zcls:     resd 1                               ; and from them (zoom_set): the class, 0 (x and
  .zd:       resq 2                               ; y 1.0), ZM_ON or ZM_NONE, and x, y in double
  .ptsb:     resd 8                               ; glPixelTransfer's scales and biases, u.hi 8F's
                                                  ; keys 1-8 (R scale, R bias, G .., A bias: floats,
                                                  ; the scales 1.0 at first), and key 0's MAP_COLOR
  .ptmap:    resd 1                               ; (1 on, IRIS GL's PT_MAP_ENABLE 2): hgl_pixxfer,
                                                  ; for u.hi 8A (hgl_lrectf)
  .uswap:    resd 1                               ; u.hi F6: GL_UNPACK_SWAP_BYTES (0x201), else 0
  .pmoff:    resd 10                              ; glPixelMap's maps (u.lo B5 and u.hi 95:
  .pmsz:     resd 10                              ; hgl_pmset, hgl_pmdata), 0-9 GL's I_TO_I ..
  .pmpos:    resd 1                               ; A_TO_A: each one's first word in the bank's
  .pmz:      resd 1                               ; pm_tab and its entries; u.hi 95's next word;
                                                  ; 1 while they read ge.u's static table (0s)
  .pmrep:    resd 1                               ; IRIS GL's maps (u.hi 94: hgl_pminit): how many of
                                                  ; a map's 4096 entries each value goes into
  .son:      resd 1                               ; the stencil test on, its word as the raster's
  .sword:    resd 1                               ; 0x8003 (func 2:0, fail 5:3, zfail 8:6, zpass
  .swm:      resd 1                               ; 11:9, ref 23:16, mask 31:24), its write mask,
  .sclr:     resd 1                               ; the clear value
  .cmask:    resd 2                               ; the colour mask as a Tri's [25..26] (0: none)
  .imaskn:   resd 1                               ; colour-index mode: the index's bits not written
                                                  ; (~M & 0xFFF, M ge.u's [0x3374]: hgl_imask)
  .cimax:    resd 1                               ; u.hi 50's largest index (a float; 0: none sent)
  .pe:       resd 1                               ; the raster's 0x800E and 0x800F as the GEs last
  .pf:       resd 1                               ; set them for this context's commands (plane_rt,
                                                  ; hgl_colormode): PUPDRAW's, OVERDRAW's and
                                                  ; UNDERDRAW's planes and mask (gl_plane)
  .auxo:     resd 1                               ; u.hi 4B: the window's overlay, underlay and popup
  .auxu:     resd 1                               ; planes (ge.u's ctx + 0x6D20, 0x6D24, 0x6D28; 0
  .auxp:     resd 1                               ; in a new context: hgl_auxplanes, the three words
                                                  ; in this order)
  .glpmf:    resd 1                               ; OpenGL: glPolygonMode's front and back modes (GL's
  .glpmb:    resd 1                               ; enums, for glGet; ogl sets FILL; hgl_glpmode)
  .lson:     resd 1                               ; line stipple (docs/re-raster.md "Line stipple"):
  .lspat:    resd 1                               ; on, the 16-bit pattern, the repeat (1 .. 256),
  .lsrep:    resd 1                               ; and the count at the next segment's first pixel
  .lsn:      resd 1                               ; (ls_seg: 0 at each line, draw and glBegin; the
                                                  ; first pixel drawn takes it)
  .lop:      resd 1                               ; the logic op as the record's [18] bits (gfx.inc:
                                                  ; 0x800 | op << 12, GL's 4-bit code; 0 none):
                                                  ; logicop's (u.hi 43), or OpenGL's (frag_lop)
  .gllop:    resd 1                               ; OpenGL: glLogicOp's op (0 .. 15: GL_CLEAR 0x1500
  .glleq:    resd 1                               ; .. GL_SET; ogl sets COPY), the blend equation is
  .glcilop:  resd 1                               ; LOGIC_OP (EXT_blend_logic_op), LOGIC_OP's enable
  .ogl:      resd 1                               ; OpenGL's (ogl): 1 once its defaults are set;
  .glbon:    resd 1                               ; GL_BLEND and glBlendFunc's word (sfactor,
  .glbf:     resd 1                               ; dfactor << 4, equation << 8), ALPHA_TEST and
  .glaon:    resd 1                               ; glAlphaFunc's compare and ref (8 bits), the
  .glaf:     resd 1                               ; scissor box (x0, y0, x1, y1) and its test,
  .glaref:   resd 1                               ; COLOR_MATERIAL's mode (lmcolor's) and its
  .glsc:     resd 4                               ; enable, glCullFace's flag, the clear colour
  .glscon:   resd 1                               ; (RGBA, or the index in R) and depth
  .glcmf:    resd 1
  .glcmon:   resd 1
  .glcf:     resd 1
  .glcon:    resd 1                               ; CULL_FACE on, glFrontFace(CW) (cull_set)
  .glff:     resd 1
  .ccol:     resd 4
  .cdepth:   resd 1
  .tcp:      resd 1                               ; a copy into texture memory waits for u.hi FF
  .tcw:      resd 26                              ; (hgl_tcdef): u.hi 60's words
  .zoff:     resd 1                               ; displacepolygon's factor (a float)
  .gldisp:   resd 1                               ; OpenGL: the bank on display (p.hi 37), u.lo BD's
  .gldb:     resd 1                               ; buffers (GDB_*, hgl_glcfg), glDrawBuffer's mode,
  .gldraw:   resd 1                               ; glColorMaterial's face, glReadBuffer's mode (0:
  .glcmface: resd 1                               ; none given, GL's default: BACK when double
  .glrd:     resd 1                               ; buffered, else FRONT; hgl_glrb)
  .glerr:    resd 1                               ; the GL error kept (u.lo AD) for glGetError
  .gldr:     resd 2                               ; for glGet: glDepthRange's near and far
  .glarf:    resd 1                               ; (clamped), glAlphaFunc's ref (a float),
  .glwm:     resd 1                               ; glColorMask's flags (bit 0 R .. bit 3 A)
  .fogon:    resd 1                               ; fog (fogvertex(FG_ON), glEnable(FOG)): on;
  .fogm:     resd 1                               ; the mode (1 linear, 2 exp, 3 exp2) and GL's
  .fogge:    resd 1                               ; enum of it (glGet), the density, start and
  .fogp:     resd 3                               ; end, the colour (R, G, B, A)
  .fogc:     resd 4
  .fogi:     resd 1                               ; OpenGL's FOG_INDEX (fog_block's word 7)
  .acsize:   resd 1                               ; the accumulation buffer's size (u.hi 4E: 0 none,
  .cacc:     resd 4                               ; 12, 24), glClearAccum's R, G, B, A (u.lo 88)
  .clopon:   resd 1                               ; OpenGL 1.1's COLOR_LOGIC_OP on (gc_clop)
  .poffk:    resd 1                               ; the polygon offset's constant in steps of depth
  .poln:     resd 1                               ; (hgl_poffset; pofac its factor),
  .popt:     resd 1                               ; POLYGON_OFFSET_LINE and _POINT on, and as the
  .pmpo:     resd 1                               ; polygon mode in use has them (bits 0, 1: pm_off)
  .glzb:     resd 1                               ; the depth buffer's bits (u.lo BD: hgl_glcfg)
  .dith:     resd 1                               ; kept for glGet alone: DITHER on; glHint's modes
  .hpersp:   resd 1                               ; for PERSPECTIVE_CORRECTION and FOG (GL's enums),
  .hfog:     resd 1                               ; glClearIndex's index (a float), glIndexMask's
  .ciclr:    resd 1                               ; word and whether one came, glBlendColorEXT's
  .cimask:   resd 1                               ; colour (floats), glPixelTransfer's scales and
  .cimset:   resd 1                               ; biases (R, G, B, A each) past a convolution and
  .bcolf:    resd 4                               ; past the colour matrix, CONVOLUTION_2D_EXT,
  .pcsb:     resd 8                               ; SEPARABLE_2D_EXT and INTERLACE_SGIX on
  .pmsb:     resd 8
  .conv2:    resd 1
  .sep2:     resd 1
  .ilace:    resd 1
  alignb 64                                       ; (each a cache line: COPYV)
  .v0:       resd VWORDS                          ; the assembly's vertices: the first, and the
  .va:       resd VWORDS                          ; three before this one (va the newest)
  .vb:       resd VWORDS
  .vc:       resd VWORDS
  .pbn:      resd 1                               ; an IRIS GL polygon's batch (pb_add): its
  .pb:       resd VWORDS * PB_MAX                 ; vertices so far, v0 first (hgl_pclos's outline)
  .rprim:    resd 1                               ; rec_prim, rec_hol and rec_pmb as the context
  .rhol:     resd 1                               ; left them (hgl_bank), so a primitive the kernel
  .rpmb:     resd 1                               ; switched away from goes on as its own kind
  alignb 16
  .tm:       resd 16                              ; the texture matrix (not drawn with yet)
  .vs:       resd 16 * MSTACK                     ; the viewing / single stack
  .ps:       resd 16 * MSTACK                     ; the projection stack
  .cm:       resd 16 * 2                          ; IRIX 6.2's colour matrix (SGI_color_matrix,
  .cmsp:     resd 1                               ; mode 4): its stack of two (hgl_push), the top
  .sel:      resd 1                               ; select mode (SEL_IRIS: u.hi 49, IRIS GL's
  .ndepth:   resd 1                               ; gselect / pick; SEL_GL: u.lo E5), the name
  .nchg:     resd 1                               ; stack's depth, a change since the last hit
  .asp:      resd 1                               ; (docs/re-pick.md: ge.u's [0x3860] + 0x6B9C),
  .names:    resw NAME_MAX                        ; (glPushAttrib's frames in use: hgl_glpusha), the
                                                  ; names (IRIS GL's 16 bits; OpenGL's 32 bits,
                                                  ; GLNAME_MAX of them in the same bytes)
  .fb:       resd 1                               ; feedback: FB_IRIS (u.hi 48), FB_GL (u.lo E5)
  .fbtype:   resd 1                               ; OpenGL's vertex words as flags (hgl_glfbtype)
  .glctx:    resd 1                               ; 1: p.hi 13 made an OpenGL context (hgl_initctx)
  .selhit:   resd 1                               ; OpenGL's select mode: a hit since the last hit
  .zmin:     resd 1                               ; record (ge.u's + 0x7524), its window depths'
  .zmax:     resd 1                               ; least and greatest (fb_ztrack)
  .rpfx:     resd 1                               ; OpenGL's raster position (glRasterPos): the
  .rpfy:     resd 1                               ; window's coordinates as floats (.rpv: valid),
  .rpidx:    resd 1                               ; and its colour, the index and RGBA (the raster
  .rpcol:    resd 4                               ; colour); its window z (no depth range), clip w
  .rpfz:     resd 1                               ; and texture coordinate: u.lo BC's vertex in
  .rpfw:     resd 1                               ; feedback mode (hgl_gldrawother)
  .rptc:     resd 4
  .cpon:     resd 1                               ; the clip planes on (bits 5:0), and each one's
  alignb 16                                       ; plane in eye space (hgl_clipdef)
  .cpl:      resd 4 * 6
  .pofac:    resd 1                               ; OpenGL's glPolygonOffsetEXT (IRIX 6.2's u.hi
  .pobias:   resd 1                               ; 2B: hgl_poffset): the factor and the bias
  .pofon:    resd 1                               ; (floats), POLYGON_OFFSET_EXT on
  .gofac:    resd 1                               ; glGet's POLYGON_OFFSET_FACTOR_EXT: the last factor
  .hgon:     resd 1                               ; EXT_histogram: HISTOGRAM_EXT and MINMAX_EXT on
  .mmon:     resd 1                               ; (u.lo 98 0x8024, 0x802E), each one's sink
  .hgsink:   resd 1                               ; (u.hi 22, 23: hgl_hist, hgl_minmax),
  .mmsink:   resd 1                               ; glHistogramEXT's width (0: no table) and
  .hgw:      resd 1                               ; internal format, glMinmaxEXT's (16 bits), and
  .hgfmt:    resd 1                               ; the minmax: R's least and greatest, G's, B's,
  .mmfmt:    resd 1                               ; A's, floats (hm_px; the tables are hg_tab's,
  .mm:       resd 8                               ; zeroed with the context as the GEs' are)
  .evdim:    resd 8                               ; the evaluators' maps, a target each (0-3 the
  .evuo:     resd 8                               ; surfaces', u.hi 0E: hgl_evdef; 4-7 OpenGL's
  .evvo:     resd 8                               ; curves', u.hi B9, v order 1: hgl_evdef1): a
  .evn:      resd 8                               ; point's coordinates (0: off), the orders, the
  .evcur:    resd 1                               ; points so far, the domain (u0, u1, v0, v1),
  .evauto:   resd 1                               ; the target being defined; OpenGL's
  alignb 16                                       ; AUTO_NORMAL on (hgl_evc2)
  .evdom:    resd 8 * 4
  .evpts:    resd 8 * EV_MAXP * 4                 ; (x, y, z, w) a point
  .sbits:    resd 1                               ; u.hi 3E word 1: the window's stencil bits (0:
                                                  ; sclear writes nothing: hgl_clear)
  .enof:     resd 1                               ; 1 after glEdgeFlag(FALSE) (u.lo BE: hgl_eflag;
  .efh:      resd 1                               ; 0, TRUE, at a new context), and the flags of
                                                  ; GL_TRIANGLES' last three vertices (bit 0 the
                                                  ; last: vertex's .tris)
  .msn:      resd 1                               ; multisampling (ms_on, ms_block): the samples
  .mson:     resd 1                               ; (u.hi 44's word 4, u.lo BD's word 5) and on
  .msmode:   resd 1                               ; (word 0; N > 0); u.hi 44's coverage (2: the
  .msalpha:  resd 1                               ; centre point, the places 0), msalpha (0
  .msmask:   resd 1                               ; MSA_MASK, 1 MSA_MASK_ONE, 2 none) and msmask (a
  .mslay:    resd 1                               ; float, negative: inverse); u.hi 4F's layout;
  .mspl:     resd 4                               ; the places as MaskSel1-4 (u.hi 45); 1 when u.lo
  .msgl:     resd 1                               ; BD set it up (OpenGL's, IRIX 6.2), with its
  .ms8:      resd 1                               ; RGB 8/8/8 (word 1 = 0) and the enables
  .msen:     resd 1                               ; 0x809D-0x80A0 (MULTISAMPLE_SGIS bit 0 ..
  .msval:    resd 1                               ; SAMPLE_MASK_SGIS bit 3), glSampleMaskSGIS's
  .msinv:    resd 1                               ; value (a float) and invert (u.lo 97)
  alignb 64                                       ; (glst's banks one after another: .v0 aligned)
endstruc

; ── the handlers' building blocks ────────────────────────────────────────────────────────────────
; A handler (gfx/hle.asm cmd_fn) gets the command's words at rcx and their count in edx: the words
; the CP took, fewer only where a tagged store cut the command short, so each one checks that it has
; the words it reads and changes nothing otherwise.

; COPYD dst, src, n[, xmm]: n dwords from memory at src to memory at dst (each a register or a
; label, with an offset, as "r8 + gls.lmodel"; the two apart), 32 and 16 bytes at a time through
; ymm0 (or another, its number given), then 8 and 4 through rax and eax; past 32 dwords the 32-byte
; moves are a loop counting in rax (src and dst registers then).  Clobbers the ymm register, and
; rax for n past 32 or not a multiple of 4
%macro COPYD 3-4 0
%if (%3) > 32
  xor eax, eax
%%l:
  vmovups ymm%4, [%2 + rax]
  vmovups [%1 + rax], ymm%4
  add eax, 32
  cmp eax, ((%3) / 8) * 32
  jb %%l
%assign %%i ((%3) / 8) * 32
%else
%assign %%i 0
%rep (%3) / 8
  vmovups ymm%4, [%2 + %%i]
  vmovups [%1 + %%i], ymm%4
%assign %%i %%i + 32
%endrep
%endif
%if (%3) & 4
  vmovups xmm%4, [%2 + %%i]
  vmovups [%1 + %%i], xmm%4
%assign %%i %%i + 16
%endif
%if (%3) & 2
  mov rax, [%2 + %%i]
  mov [%1 + %%i], rax
%assign %%i %%i + 8
%endif
%if (%3) & 1
  mov eax, [%2 + %%i]
  mov [%1 + %%i], eax
%endif
%endmacro

; COPYV dst, src [, n]: a vertex's 64 bytes (VWORDS) from memory at src to memory at dst, through zmm16, in
; one move: it forwards from cv, which `vertex` stores whole.  Without AVX-512 in two, through ymm0 (ymm n), and
; cv is stored in two.  COPYV_R: that through rax, no vector register
%macro COPYV 2-3 0
  V4
  vmovdqu64 zmm16, [%2]
  vmovdqu64 [%1], zmm16
  V4_ELSE
  vmovdqu ymm%3, [%2]
  vmovdqu [%1], ymm%3
  vmovdqu ymm%3, [%2 + 32]
  vmovdqu [%1 + 32], ymm%3
  V4_END
%endmacro
%macro COPYV_R 2
  V4
  vmovdqu64 zmm16, [%2]
  vmovdqu64 [%1], zmm16
  V4_ELSE
  %assign %%i 0
  %rep 8
  mov rax, [%2 + %%i]
  mov [%1 + %%i], rax
  %assign %%i %%i + 8
  %endrep
  V4_END
%endmacro
; STCV: cv = ymm%1's and ymm%2's 64 bytes, as COPYV wants them
%macro STCV 2
  V4
  vinsertf64x4 zmm16, zmm%1, ymm%2, 1
  vmovdqa64 [cv], zmm16
  V4_ELSE
  vmovdqa [cv], ymm%1
  vmovdqa [cv + 32], ymm%2
  V4_END
%endmacro

; MV n, dst, tmp, v, m: dst = M v over n columns: ((v0 M0 + v1 M1) + v2 M2) + v3 M3, the sums in
; that order, M a 4 x 4 matrix at m (column-major: column j at m + 16 j), v n floats at v (memory;
; each broadcast).  n 3: M's 3 x 3 for a direction, or with M3 added after it a point (w = 1).
; Clobbers tmp.  (xform: the same products and sums from a register's lanes)
%macro MV 5
  vbroadcastss %2, [%4]
  vmulps %2, %2, [%5]
%assign %%j 1
%rep (%1) - 1
  vbroadcastss %3, [%4 + 4 * %%j]
  vmulps %3, %3, [%5 + 16 * %%j]
  vaddps %2, %2, %3
%assign %%j %%j + 1
%endrep
%endmacro

; LDV n, kind[, fill[, scale]]: xmm0 = an attribute's four values from the n a command has at rcx,
; F floats as they are or I integers converted (vcvtdq2ps: vcvtsi2ss's values), times the scale
; register's lanes if one is given, the lanes past n from fill (f4_0001 unless given: GL's (0, 0,
; 0, 1) for what a command leaves out).  It reads the words one at a time (vmovss and vinsertps,
; vmovd and vpinsrd): the decoder has just stored them so (gfx/hle.asm cmd_word), and a 16-byte
; load across those stores waits until they are in the cache, where a word's own load takes its
; store's value at once.  IRIS GL's other forms, as the CP reads them (CONFIRMED 2026-12-17: the GEs'
; raster words for each are the float form's: docs/re/hle-irisgl.md "The short, integer and double
; forms"), clobber xmm2:
;   S  shorts, two a word, the first in a word's high half; T the same from a low half on (libgl
;      stores the words that hold them, whichever way they lie)
;   D  doubles, the high word first, cut off to a float's 24 bits (ldv_d2 .. ldv_d4)
; LDW n, kind sets ldw to how many words those are
%macro LDW 2
%ifidn %2, S
%assign ldw ((%1) + 1) / 2
%elifidn %2, T
%assign ldw (%1) / 2 + 1
%elifidn %2, D
%assign ldw 2 * (%1)
%else
%assign ldw %1
%endif
%endmacro
%macro LDV 2-4 f4_0001, none
%ifidn %2, F
  vmovss xmm0, [rcx]
%assign %%k 1
%rep (%1) - 1
  vinsertps xmm0, xmm0, [rcx + 4 * %%k], %%k << 4
%assign %%k %%k + 1
%endrep
%elifidn %2, I
  vmovd xmm0, [rcx]
%assign %%k 1
%rep (%1) - 1
  vpinsrd xmm0, xmm0, [rcx + 4 * %%k], %%k
%assign %%k %%k + 1
%endrep
  vcvtdq2ps xmm0, xmm0
%elifidn %2, D
  call ldv_d%1
%else                                             ; (S, T)
  LDW %1, %2
  vmovd xmm0, [rcx]
%assign %%k 1
%rep ldw - 1
  vpinsrd xmm0, xmm0, [rcx + 4 * %%k], %%k
%assign %%k %%k + 1
%endrep
%ifidn %2, S
  vpshuflw xmm0, xmm0, 10110001b
%elifidn %2, T
  vpshufb xmm0, xmm0, [b_half]
%else
  %error "LDV: the kind is F, I, S, T or D"
%endif
  vpmovsxwd xmm0, xmm0
  vcvtdq2ps xmm0, xmm0
%endif
%ifnidn %4, none
  vmulps xmm0, xmm0, %4
%endif
%if (%1) < 4
  vblendps xmm0, xmm0, [%3], (0xf << (%1)) & 0xf
%endif
%endmacro

%macro LDV_D 1                                    ; lane %1 from the double %1
  vmovd xmm2, [rcx + 8 * %1 + 4]
  vpinsrd xmm2, xmm2, [rcx + 8 * %1], 1
  vandpd xmm2, xmm2, [q_f24]
  vcvtsd2ss xmm2, xmm2, xmm2
  vinsertps xmm0, xmm0, xmm2, %1 << 4
%endmacro
section .text
ldv_d4:
  LDV_D 3
ldv_d3:
  LDV_D 2
ldv_d2:
  LDV_D 1
  LDV_D 0
  ret

; VTX handler, n, kind: a vertex command's handler (v3f, glVertex2i ...): its n values (LDV) into
; cv, the vertex being made, which `vertex` assembles.  handler_r is hle_run's (hgl_run): its words
; are in xmm5 too, where the floats are taken from, the lanes past n filled as LDV fills them
%macro VTX 3
%1:
  LDW %2, %3
  cmp edx, ldw
  jb vx_out
  LDV %2, %3
  vmovups [cv], xmm0
  jmp vertex
%1_r:
%ifnidn %3, F
  LDV %2, %3
  vmovaps xmm5, xmm0
%elif %2 = 2
  vinsertps xmm5, xmm5, [f_one], 0x34
%elif %2 = 3
  vinsertps xmm5, xmm5, [f_one], 0x30
%endif
  jmp vertex_r
%endmacro

; TCH handler, n, kind: a texture coordinate command's handler (t2f, glTexCoord1i ...): its n values
; (LDV) into the current texture coordinate
%macro TCH 3
%1:
  LDW %2, %3
  cmp edx, ldw
  jb %%out
  mov r8, [gcur]
  LDV %2, %3
  vmovups [r8 + gls.tc], xmm0
%%out:
  ret
%endmacro

; COLH handler, n, kind[, scale]: an IRIS GL colour command's handler (c3f, c4f, RGBcolor): its n
; values (LDV; integers times the float at scale) into the current colour, an RGB colour command
; since the last normal (gls.cbit), then lmcolor's material (lmc_put)
%macro COLH 3-4
%1:
  LDW %2, %3
  cmp edx, ldw
  jb %%out
  mov r8, [gcur]
%if %0 > 3
  vbroadcastss xmm1, [%4]
  LDV %2, %3, f4_0001, xmm1
%else
  LDV %2, %3
%endif
  vmovups [r8 + gls.col], xmm0
  mov dword [r8 + gls.cbit], 1
  jmp lmc_put
%%out:
  ret
%endmacro

; SETF handler, field, rule[, mask]: a state setter, the handler of a command whose word 0 sets one
; of the GL state's fields (gls): IS as it is, NZ 1 when it isn't 0 (else 0), FNZ 1 when it is a
; float other than +0 or -0, AND its bits in mask
%macro SETF 3-4
%1:
  test edx, edx
  jz %%out
  mov r8, [gcur]
%ifidn %3, IS
  mov eax, [rcx]
%elifidn %3, NZ
  xor eax, eax
  cmp dword [rcx], 0
  setne al
%elifidn %3, FNZ
  xor eax, eax
  test dword [rcx], 0x7fffffff
  setnz al
%elifidn %3, AND
  mov eax, [rcx]
  and eax, %4
%else
  %error "SETF: the rule is IS, NZ, FNZ or AND"
%endif
  mov [r8 + %2], eax
%%out:
  ret
%endmacro

; ROWCLIP first, last, none: rows first .. last (registers) inside the screen mask's rows (pl_tmp,
; from ir_common) and the screen, to none when no row is.  COLCLIP first, last, tmp: columns first
; .. last inside its columns and the screen.  Clobber eax / tmp
%macro ROWCLIP 3
  mov eax, [pl_tmp + 9*4]
  cmp %1, eax
  cmovl %1, eax
  xor eax, eax
  cmp %1, eax
  cmovl %1, eax
  mov eax, [pl_tmp + 11*4]
  cmp %2, eax
  cmovg %2, eax
  mov eax, [g_recfg + recfg.ymax]
  cmp %2, eax
  cmovg %2, eax
  cmp %2, %1
  jl %3
%endmacro
%macro COLCLIP 3
  mov %3, [pl_tmp + 8*4]
  cmp %1, %3
  cmovl %1, %3
  xor %3, %3
  cmp %1, %3
  cmovl %1, %3
  mov %3, [pl_tmp + 10*4]
  cmp %2, %3
  cmovg %2, %3
  mov %3, [g_recfg + recfg.xmax]
  cmp %2, %3
  cmovg %2, %3
%endmacro

; SETFN handler, field, n[, first]: a state setter whose command's words first .. first + n - 1
; (first 0 unless given) go into the field's n dwords as they are
%macro SETFN 3-4 0
%1:
  cmp edx, (%3) + (%4)
  jb %%out
  mov r8, [gcur]
  COPYD r8 + %2, rcx + 4 * (%4), %3
%%out:
  ret
%endmacro

section .rdata
; a primitive's own commands, which hle_run carries out at once (gfx/hle.asm): begin, end, vertices,
; colours, normals, texture coordinates, the edge flag.  For each one's routine, the one that hle_run
; calls: the same, or one that takes the words from ymm5 and makes use of what only these commands
; leave as it is (hgl_settle).  Addresses as RVAs (x86.inc); one with RUN_PAIR_BIT set is followed
; by its hle_run form's, the others are their own
align 4
hgl_run:
%define RUN RVA
%macro RUN_R 1-*
%rep %0
  dd %1 + (1 << RUN_PAIR_BIT) wrt ..imagebase, %1 %+ _r wrt ..imagebase
%rotate 1
%endrep
%endmacro
  RUN_R hgl_v2f, hgl_v3f, hgl_v4f, hgl_v2i, hgl_v3i, hgl_v4i, hgl_v2s, hgl_v2sl, hgl_v3s, hgl_v3sl
  RUN_R hgl_v4s, hgl_v4sl, hgl_v2d, hgl_v3d, hgl_v4d, hgl_nv, hgl_cv, hgl_t2f, hgl_glcolx
  RUN_R hgl_end
  RUN hgl_bgn, hgl_glbgn, hgl_swaptmesh, hgl_eflag
  RUN hgl_t1f, hgl_t3f, hgl_t4f, hgl_t1i, hgl_t2i, hgl_t3i, hgl_t4i, hgl_t2s, hgl_t2sl, hgl_t3s
  RUN hgl_t3sl, hgl_t4s, hgl_t4sl, hgl_t2d, hgl_t3d, hgl_t4d
  RUN hgl_c3f, hgl_c4f, hgl_c3i, hgl_c4i, hgl_c3s, hgl_c3sl, hgl_c4s, hgl_c4sl, hgl_cpack
  RUN hgl_color, hgl_colorf, hgl_glc3f, hgl_glc4f, hgl_glindexi, hgl_glindexf
  RUN hgl_n3f, hgl_n3i, hgl_n3s, hgl_n3b
  RUN hgl_sphdraw                                 ; (a fast sphere: hgl_sphdraw)
  dd 0
align 16
ident:      dd 1.0, 0, 0, 0, 0, 1.0, 0, 0, 0, 0, 1.0, 0, 0, 0, 0, 1.0
f4_0001:    dd 0, 0, 0, 1.0                       ; (LDV: an attribute's defaults)
d4_ff:      times 4 dd 0xff
q_f24:      dq 0xffffffffe0000000, 0              ; (LDV: a double's bits that a float has)
b_half:     db 0, 1, 6, 7, 4, 5, 10, 11, 8 dup (0x80)   ; (LDV: shorts from a word's low half on)
tg_alt:     dd 0, 0x80000000, 0, 0x80000000      ; tg_eye's alternate signs
f_one:      dd 1.0
f_4095:     dd 4095.0
f_4096:     dd 4096.0
f_half:     dd 0.5
f_inv255:   dd 0x3b808081                         ; 1 / 255
f_zrange:   dd 4286578688.0                       ; 0xFF800000: the depth's range (hgl_poffset)
f_255:      dd 255.0
f_m1:       dd -1.0
align 8
d_sm:       dq 0.5, 1.0, 1.5, 0.25, 256.0, 0.015625, -0.5   ; sm_block's (ge.u's own: 0xFFF14480 ..)
f_sm_t0:    dd 0.0078125                          ; t's first: 1/128 (ge.u's 0xFFF144E0)
f_sm_1p5:   dd 1.5                                ; S under width 1, the smoother (0xFFF144A0)
f_sm_32:    dd 0.03125                            ; a point grid's 1/32 (ge.u's 0xFFF144F0)
; glget_tab (hgl_glget): per pname its answer, 12 bytes: dw the pname; db how (GG_*), the words n;
; dw the gls field; db a shift, a mask; dd k.  OpenGL's state is read back from it in GL's terms,
; every pname 6.5.22's ge.u answers (its tables at 0xFFEFFE50 and 0xFFF001C0, 139 of them) but the
; few hgl_glget takes itself.  CONFIRMED 2026-12-23 by a program that sets each in two ways, pushes and
; pops it, in IRIX 6.5.22 and 6.2, through SGI's microcode and through this
GG_K        equ 0                                 ; k, n times
GG_COPY     equ 1                                 ; n words from the field, then k when not 0
GG_FLAG     equ 2                                 ; 1 when the field isn't 0
GG_BITS     equ 3                                 ; word i: ((field >> (shift + i)) & mask) + k
GG_TAB      equ 4                                 ; gg_enums[k + ((field >> shift) & mask)]
GG_DBL      equ 5                                 ; n floats from the field, as doubles
GG_SIZE     equ 12
GE_CULL     equ 0                                 ; (gg_enums' lists)
GE_CMAT     equ 4
GE_SOP      equ 12
GE_BF       equ 20
GE_BEQ      equ 36
GE_FF       equ 44
GE_MM       equ 46
%macro GG 7
  dw %1
  db %2, %3
  dw %4
  db %5, %6
  dd %7
%endmacro
glget_tab:
  GG 0x0B10, GG_FLAG, 1, gls.glps, 0, 0, 0                  ; POINT_SMOOTH
  GG 0x0B11, GG_COPY, 1, gls.psz, 0, 0, 0                   ; POINT_SIZE
  GG 0x0B20, GG_FLAG, 1, gls.glls, 0, 0, 0                  ; LINE_SMOOTH
  GG 0x0B21, GG_COPY, 1, gls.lw, 0, 0, 0                    ; LINE_WIDTH
  GG 0x0B24, GG_FLAG, 1, gls.lson, 0, 0, 0                  ; LINE_STIPPLE
  GG 0x0B25, GG_COPY, 1, gls.lspat, 0, 0, 0                 ; LINE_STIPPLE_PATTERN
  GG 0x0B26, GG_COPY, 1, gls.lsrep, 0, 0, 0                 ; LINE_STIPPLE_REPEAT
  GG 0x0B40, GG_COPY, 2, gls.glpmf, 0, 0, 0                 ; POLYGON_MODE: front, back
  GG 0x0B41, GG_FLAG, 1, gls.pysm, 0, 0, 0                  ; POLYGON_SMOOTH
  GG 0x0B42, GG_FLAG, 1, gls.pat, 0, 0, 0                   ; POLYGON_STIPPLE
  GG 0x0B44, GG_FLAG, 1, gls.cull, 0, 0, 0                  ; CULL_FACE
  GG 0x0B45, GG_TAB, 1, gls.glcf, 3, 3, GE_CULL             ; CULL_FACE_MODE
  GG 0x0B46, GG_TAB, 1, gls.glff, 0, 1, GE_FF               ; FRONT_FACE
  GG 0x0B50, GG_FLAG, 1, gls.lit, 0, 0, 0                   ; LIGHTING
  GG 0x0B51, GG_FLAG, 1, gls.lmodel + 12, 0, 0, 0           ; LIGHT_MODEL_LOCAL_VIEWER
  GG 0x0B52, GG_FLAG, 1, gls.lmodel + 16, 0, 0, 0           ; LIGHT_MODEL_TWO_SIDE
  GG 0x0B53, GG_COPY, 3, gls.lmodel, 0, 0, 0x3f800000       ; LIGHT_MODEL_AMBIENT, alpha 1
  GG 0x0B54, GG_BITS, 1, gls.shade, 0, 1, 0x1D00            ; SHADE_MODEL: FLAT, SMOOTH
  GG 0x0B55, GG_COPY, 1, gls.glcmface, 0, 0, 0              ; COLOR_MATERIAL_FACE
  GG 0x0B56, GG_TAB, 1, gls.glcmf, 0, 7, GE_CMAT            ; COLOR_MATERIAL_PARAMETER
  GG 0x0B57, GG_FLAG, 1, gls.glcmon, 0, 0, 0                ; COLOR_MATERIAL
  GG 0x0B60, GG_FLAG, 1, gls.fogon, 0, 0, 0                 ; FOG
  GG 0x0B61, GG_COPY, 1, gls.fogi, 0, 0, 0                  ; FOG_INDEX
  GG 0x0B62, GG_COPY, 1, gls.fogp, 0, 0, 0                  ; FOG_DENSITY
  GG 0x0B63, GG_COPY, 1, gls.fogp + 4, 0, 0, 0              ; FOG_START
  GG 0x0B64, GG_COPY, 1, gls.fogp + 8, 0, 0, 0              ; FOG_END
  GG 0x0B65, GG_COPY, 1, gls.fogge, 0, 0, 0                 ; FOG_MODE
  GG 0x0B66, GG_COPY, 4, gls.fogc, 0, 0, 0                  ; FOG_COLOR
  GG 0x0B70, GG_DBL, 2, gls.gldr, 0, 0, 0                   ; DEPTH_RANGE
  GG 0x0B71, GG_FLAG, 1, gls.zon, 0, 0, 0                   ; DEPTH_TEST
  GG 0x0B72, GG_FLAG, 1, gls.zwr, 0, 0, 0                   ; DEPTH_WRITEMASK
  GG 0x0B73, GG_DBL, 1, gls.cdepth, 0, 0, 0                 ; DEPTH_CLEAR_VALUE
  GG 0x0B74, GG_BITS, 1, gls.zfunc, 0, 7, 0x200             ; DEPTH_FUNC: NEVER .. ALWAYS
  GG 0x0B80, GG_COPY, 4, gls.cacc, 0, 0, 0                  ; ACCUM_CLEAR_VALUE
  GG 0x0B90, GG_FLAG, 1, gls.son, 0, 0, 0                   ; STENCIL_TEST
  GG 0x0B91, GG_COPY, 1, gls.sclr, 0, 0, 0                  ; STENCIL_CLEAR_VALUE
  GG 0x0B92, GG_BITS, 1, gls.sword, 0, 7, 0x200             ; STENCIL_FUNC
  GG 0x0B93, GG_BITS, 1, gls.sword, 24, 0xFF, 0             ; STENCIL_VALUE_MASK (8 bits kept)
  GG 0x0B94, GG_TAB, 1, gls.sword, 3, 7, GE_SOP             ; STENCIL_FAIL
  GG 0x0B95, GG_TAB, 1, gls.sword, 6, 7, GE_SOP             ; STENCIL_PASS_DEPTH_FAIL
  GG 0x0B96, GG_TAB, 1, gls.sword, 9, 7, GE_SOP             ; STENCIL_PASS_DEPTH_PASS
  GG 0x0B97, GG_BITS, 1, gls.sword, 16, 0xFF, 0             ; STENCIL_REF
  GG 0x0B98, GG_COPY, 1, gls.swm, 0, 0, 0                   ; STENCIL_WRITEMASK
  GG 0x0BA0, GG_TAB, 1, gls.mcur, 0, 3, GE_MM               ; MATRIX_MODE: MODELVIEW .. COLOR
  GG 0x0BA1, GG_FLAG, 1, gls.nmode, 0, 0, 0                 ; NORMALIZE
  GG 0x0BA2, GG_COPY, 4, gls.vp, 0, 0, 0                    ; VIEWPORT (floats)
  GG 0x0BA3, GG_BITS, 1, gls.vsp, 0, 0xFF, 1                ; MODELVIEW_STACK_DEPTH
  GG 0x0BA4, GG_BITS, 1, gls.psp, 0, 0xFF, 1                ; PROJECTION_STACK_DEPTH
  GG 0x0BA5, GG_K, 1, 0, 0, 0, 1                            ; TEXTURE_STACK_DEPTH (one matrix)
  GG 0x0BA8, GG_COPY, 16, gls.tm, 0, 0, 0                   ; TEXTURE_MATRIX
  GG 0x0BB0, GG_COPY, 1, gls.asp, 0, 0, 0                   ; ATTRIB_STACK_DEPTH
  GG 0x0BC0, GG_FLAG, 1, gls.glaon, 0, 0, 0                 ; ALPHA_TEST
  GG 0x0BC1, GG_BITS, 1, gls.glaf, 0, 7, 0x200              ; ALPHA_TEST_FUNC
  GG 0x0BC2, GG_COPY, 1, gls.glarf, 0, 0, 0                 ; ALPHA_TEST_REF
  GG 0x0BD0, GG_FLAG, 1, gls.dith, 0, 0, 0                  ; DITHER
  GG 0x0BE0, GG_TAB, 1, gls.glbf, 4, 15, GE_BF              ; BLEND_DST
  GG 0x0BE1, GG_TAB, 1, gls.glbf, 0, 15, GE_BF              ; BLEND_SRC
  GG 0x0BE2, GG_FLAG, 1, gls.glbon, 0, 0, 0                 ; BLEND
  GG 0x0BF0, GG_BITS, 1, gls.gllop, 0, 15, 0x1500           ; LOGIC_OP_MODE
  GG 0x0BF1, GG_FLAG, 1, gls.glcilop, 0, 0, 0               ; LOGIC_OP
  GG 0x0BF2, GG_FLAG, 1, gls.clopon, 0, 0, 0                ; COLOR_LOGIC_OP
  GG 0x0C01, GG_COPY, 1, gls.gldraw, 0, 0, 0                ; DRAW_BUFFER
  GG 0x0C11, GG_FLAG, 1, gls.glscon, 0, 0, 0                ; SCISSOR_TEST
  GG 0x0C20, GG_COPY, 1, gls.ciclr, 0, 0, 0                 ; INDEX_CLEAR_VALUE (0x0C21: hgl_glget)
  GG 0x0C22, GG_COPY, 4, gls.ccol, 0, 0, 0                  ; COLOR_CLEAR_VALUE
  GG 0x0C23, GG_BITS, 4, gls.glwm, 0, 1, 0                  ; COLOR_WRITEMASK
  GG 0x0C50, GG_COPY, 1, gls.hpersp, 0, 0, 0                ; PERSPECTIVE_CORRECTION_HINT
  GG 0x0C51, GG_BITS, 1, gls.glpsh, 0, 3, 0x1100            ; POINT_SMOOTH_HINT (kept)
  GG 0x0C52, GG_BITS, 1, gls.gllsh, 0, 3, 0x1100            ; LINE_SMOOTH_HINT (kept)
  GG 0x0C53, GG_BITS, 1, gls.glpysh, 0, 3, 0x1100           ; POLYGON_SMOOTH_HINT (kept)
  GG 0x0C54, GG_COPY, 1, gls.hfog, 0, 0, 0                  ; FOG_HINT
  GG 0x0C60, GG_BITS, 1, gls.tgon, 0, 1, 0                  ; TEXTURE_GEN_S .. Q (the GEs': the
  GG 0x0C61, GG_BITS, 1, gls.tgon, 1, 1, 0                  ; enables as they are, CONFIRMED by
  GG 0x0C62, GG_BITS, 1, gls.tgon, 2, 1, 0                  ; injection, 2026-12-03)
  GG 0x0C63, GG_BITS, 1, gls.tgon, 3, 1, 0
  GG 0x0D70, GG_COPY, 1, gls.ndepth, 0, 0, 0                ; NAME_STACK_DEPTH
  GG 0x0D80, GG_FLAG, 1, gls.evauto, 0, 0, 0                ; AUTO_NORMAL
  GG 0x2A00, GG_COPY, 1, gls.pobias, 0, 0, 0                ; POLYGON_OFFSET_UNITS (BIAS_EXT's word:
  GG 0x2A01, GG_FLAG, 1, gls.popt, 0, 0, 0                  ; hgl_poffset), _POINT, _LINE
  GG 0x2A02, GG_FLAG, 1, gls.poln, 0, 0, 0
  GG 0x3000, GG_BITS, 1, gls.cpon, 0, 1, 0                  ; CLIP_PLANE0 .. CLIP_PLANE5
  GG 0x3001, GG_BITS, 1, gls.cpon, 1, 1, 0
  GG 0x3002, GG_BITS, 1, gls.cpon, 2, 1, 0
  GG 0x3003, GG_BITS, 1, gls.cpon, 3, 1, 0
  GG 0x3004, GG_BITS, 1, gls.cpon, 4, 1, 0
  GG 0x3005, GG_BITS, 1, gls.cpon, 5, 1, 0
  GG 0x4000, GG_BITS, 1, gls.lmask, 0, 1, 0                 ; LIGHT0 .. LIGHT7
  GG 0x4001, GG_BITS, 1, gls.lmask, 1, 1, 0
  GG 0x4002, GG_BITS, 1, gls.lmask, 2, 1, 0
  GG 0x4003, GG_BITS, 1, gls.lmask, 3, 1, 0
  GG 0x4004, GG_BITS, 1, gls.lmask, 4, 1, 0
  GG 0x4005, GG_BITS, 1, gls.lmask, 5, 1, 0
  GG 0x4006, GG_BITS, 1, gls.lmask, 6, 1, 0
  GG 0x4007, GG_BITS, 1, gls.lmask, 7, 1, 0
  GG 0x8005, GG_COPY, 4, gls.bcolf, 0, 0, 0                 ; BLEND_COLOR_EXT
  GG 0x8009, GG_TAB, 1, gls.glbf, 8, 7, GE_BEQ              ; BLEND_EQUATION_EXT (LOGIC_OP: hgl_glget)
  GG 0x8011, GG_FLAG, 1, gls.conv2, 0, 0, 0                 ; CONVOLUTION_2D_EXT, SEPARABLE_2D_EXT
  GG 0x8012, GG_FLAG, 1, gls.sep2, 0, 0, 0
%assign gg_i 0
%rep 8                                                      ; POST_CONVOLUTION_RED .. ALPHA_SCALE,
  GG 0x801C + gg_i, GG_COPY, 1, gls.pcsb + 4*gg_i, 0, 0, 0    ; _BIAS
%assign gg_i gg_i + 1
%endrep
  GG 0x8024, GG_FLAG, 1, gls.hgon, 0, 0, 0                  ; HISTOGRAM_EXT, MINMAX_EXT
  GG 0x802E, GG_FLAG, 1, gls.mmon, 0, 0, 0
  GG 0x8037, GG_FLAG, 1, gls.pofon, 0, 0, 0                 ; POLYGON_OFFSET_EXT, its FACTOR_EXT
  GG 0x8038, GG_COPY, 1, gls.gofac, 0, 0, 0                 ; (the last factor: 5.3's u.hi 4A, 6.2's
  GG 0x8039, GG_COPY, 1, gls.pobias, 0, 0, 0                ; u.hi 2B) and BIAS_EXT (u.hi 2B's)
  GG 0x8094, GG_FLAG, 1, gls.ilace, 0, 0, 0                 ; INTERLACE_SGIX
  GG 0x809D, GG_BITS, 1, gls.msen, 0, 1, 0                 ; MULTISAMPLE_SGIS, SAMPLE_ALPHA_TO_MASK_SGIS,
  GG 0x809E, GG_BITS, 1, gls.msen, 1, 1, 0                 ; SAMPLE_ALPHA_TO_ONE_SGIS, SAMPLE_MASK_SGIS
  GG 0x809F, GG_BITS, 1, gls.msen, 2, 1, 0                 ; (glcap; OpenGL's defaults: ogl)
  GG 0x80A0, GG_BITS, 1, gls.msen, 3, 1, 0
  GG 0x80AA, GG_COPY, 1, gls.msval, 0, 0, 0                 ; SAMPLE_MASK_VALUE_SGIS, _INVERT_SGIS
  GG 0x80AB, GG_FLAG, 1, gls.msinv, 0, 0, 0                 ; (u.lo 97: hgl_glsmask)
  GG 0x80B2, GG_BITS, 1, gls.cmsp, 0, 0xFF, 1               ; COLOR_MATRIX_STACK_DEPTH_SGI
%assign gg_i 0
%rep 8                                                      ; POST_COLOR_MATRIX_RED .. ALPHA_SCALE_SGI,
  GG 0x80B4 + gg_i, GG_COPY, 1, gls.pmsb + 4*gg_i, 0, 0, 0    ; _BIAS_SGI
%assign gg_i gg_i + 1
%endrep
  dw 0
%if gls.msinv > 0xFFFF
  %error "glget_tab's fields are 16 bits"
%endif
  align 4, db 0
gg_enums:
  dd 0x405, 0x405, 0x404, 0x408                   ; GE_CULL: glcf >> 3 (BACK, FRONT, both)
  dd 0x1602, 0x1600, 0x1200, 0x1201               ; GE_CMAT: lmcolor's modes 1-5 (EMISSION,
  dd 0x1202, 0x1602, 0x1602, 0x1602               ;   AMBIENT, DIFFUSE, SPECULAR, AMBIENT_AND_DIFFUSE)
  dd 0x1E00, 0, 0x1E01, 0x1E02                    ; GE_SOP: ST_* (KEEP, ZERO, REPLACE, INCR, DECR,
  dd 0x1E03, 0x150A, 0x1E00, 0x1E00               ;   INVERT)
  dd 0, 1, 0x300, 0x301, 0x302, 0x303, 0x304, 0x305 ; GE_BF: BF_* (gl_bfac's numbers back)
  dd 0x306, 0x307, 0x308, 0x8001, 0x8002, 0x8003, 0x8004, 1
  dd 0x8006, 0x800A, 0x800B, 0x8007               ; GE_BEQ: BE_* (FUNC_ADD, SUBTRACT,
  dd 0x8008, 0x8006, 0x8006, 0x8006               ;   REVERSE_SUBTRACT, MIN, MAX)
  dd 0x0901, 0x0900                               ; GE_FF: glff (CCW, CW)
  dd 0x1700, 0x1701, 0x1702, 0x1800               ; GE_MM: mcur (6.2's ge.u's 0xFFF12534)

; gc_tab (glcap): per cap or run of caps, 12 bytes: dw the first; db how many, how (GC_SET: the
; field 1 on, 0 off; GC_BIT: its bit (cap - first) set or cleared; GC_RUN: the routine alone); dw
; the gls field, the releases that know the cap (VF_*, 0 all); dd a routine run after (its RVA; 0:
; none; gc_blend ...).  Ends at a run of 0.  Every cap of ge.u's own switch is here (5.3's as hle-opengl.md
; "glEnable / glDisable" has it, 6.5.22's 0xFFED9DA8: CONFIRMED; 6.2's by the answers of the program
; glget_tab names), so any other is an error
GC_SET      equ 0
GC_BIT      equ 1
GC_RUN      equ 2
GC_SIZE     equ 12
%macro GC 5-6 0
  dw %1
  db %2, %3
  dw %4, %6
  %ifidn %5, 0
  dd 0
  %else
  RVA %5
  %endif
%endmacro
gc_tab:
  GC 0x4000, 8, GC_BIT, gls.lmask, 0              ; LIGHT0-7: a light on or off
  GC 0x0B71, 1, GC_SET, gls.zon, 0                ; DEPTH_TEST
  GC 0x809D, 4, GC_BIT, gls.msen, 0               ; MULTISAMPLE_SGIS, SAMPLE_ALPHA_TO_MASK_SGIS,
                                                  ; SAMPLE_ALPHA_TO_ONE_SGIS, SAMPLE_MASK_SGIS: bits
                                                  ; 0-3 (ms_block)
  GC 0x0B90, 1, GC_SET, gls.son, 0                ; STENCIL_TEST
  GC 0x8037, 1, GC_SET, gls.pofon, 0              ; POLYGON_OFFSET_EXT, GL 1.1's _FILL (hgl_poffset)
  GC 0x2A01, 1, GC_SET, gls.popt, 0, VF_GL11      ; POLYGON_OFFSET_POINT and _LINE (pm_off)
  GC 0x2A02, 1, GC_SET, gls.poln, 0, VF_GL11
  GC 0x0BE2, 1, GC_RUN, 0, gc_blend               ; BLEND
  GC 0x0BF1, 1, GC_RUN, 0, gc_lop                 ; LOGIC_OP (colour index)
  GC 0x0BF2, 1, GC_RUN, 0, gc_clop, VF_GL11       ; COLOR_LOGIC_OP
  GC 0x0B24, 1, GC_SET, gls.lson, gc_lstip        ; LINE_STIPPLE
  GC 0x0B50, 1, GC_SET, gls.lit, 0                ; LIGHTING
  GC 0x0B57, 1, GC_SET, gls.glcmon, gc_cmat       ; COLOR_MATERIAL
  GC 0x0B44, 1, GC_SET, gls.glcon, cull_set       ; CULL_FACE
  GC 0x0BA1, 1, GC_SET, gls.nmode, 0              ; NORMALIZE
  GC 0x0B60, 1, GC_SET, gls.fogon, 0              ; FOG
  GC 0x0BC0, 1, GC_SET, gls.glaon, alpha_apply    ; ALPHA_TEST
  GC 0x0C11, 1, GC_SET, gls.glscon, glsc_apply    ; SCISSOR_TEST
  GC 0x0B42, 1, GC_SET, gls.pat, 0                ; POLYGON_STIPPLE: IRIS GL's pattern on or off
  GC 0x0B20, 1, GC_SET, gls.glls, lsm_gl          ; LINE_SMOOTH, POINT_SMOOTH
  GC 0x0B10, 1, GC_SET, gls.glps, lsm_gl
  GC 0x0B41, 1, GC_SET, gls.pysm, 0               ; POLYGON_SMOOTH (rec_flush: kind 7)
  GC 0x0D80, 1, GC_SET, gls.evauto, 0             ; AUTO_NORMAL (hgl_evc2)
  GC 0x8024, 1, GC_SET, gls.hgon, 0               ; HISTOGRAM_EXT, MINMAX_EXT (hgl_hist)
  GC 0x802E, 1, GC_SET, gls.mmon, 0, VF_HGRAM
  GC 0x0BD0, 1, GC_SET, gls.dith, 0               ; DITHER (the GEs write nothing for it), and what
  GC 0x8011, 1, GC_SET, gls.conv2, 0              ; the HLE keeps and doesn't draw with yet:
  GC 0x8012, 1, GC_SET, gls.sep2, 0               ; CONVOLUTION_2D_EXT, SEPARABLE_2D_EXT and
  GC 0x8094, 1, GC_SET, gls.ilace, 0, VF_HGRAM    ; INTERLACE_SGIX
  GC 0x0DE0, 2, GC_BIT, gls.gtex, 0               ; TEXTURE_1D, TEXTURE_2D: the GEs' own flags, bit
                                                  ; 0 / 1 (ir_pchk)
  GC 0x0C60, 4, GC_BIT, gls.tgon, 0               ; TEXTURE_GEN_S .. Q: a coordinate's texgen on or
                                                  ; off (IRIS GL's u.hi 69's bit: hgl_tgon;
                                                  ; GE_OPENGL_ENABLE turns the same routine on)
  GC 0x3000, 6, GC_RUN, 0, gc_clip                ; CLIP_PLANE0-5
  GC 0, 0, 0, 0, 0

; mt_tab and lt_tab (glMaterial and glLight, and their glGets: hgl_glmat, hgl_gllight, hgl_glmget,
; hgl_gllget): per pname, 8 bytes: dw the pname; db the material's or light's word, the words kept
; from the command's four values, the words answered (past the kept ones 1.0, the alpha GL
; answers), a rule of its own (MLR_*); dw 0.  A pname may have more entries, each kept
; (AMBIENT_AND_DIFFUSE); one not listed changes nothing and answers no words
MLR_SHINE   equ 1                                 ; SHININESS: the specular table (gls.gtab)
MLR_POS     equ 2                                 ; POSITION: M p (a direction M's 3 x 3 d, w 0)
MLR_DIR     equ 3                                 ; SPOT_DIRECTION: M's 3 x 3 d
MLR_CUT     equ 4                                 ; SPOT_CUTOFF: its cosine (-2 for 180), and its
                                                  ; degrees answered
ML_SIZE     equ 8
%macro ML 5
  dw %1
  db %2, %3, %4, %5
  dw 0
%endmacro
mt_tab:                                           ; (gls.mat, gls.bmat: lmdef's order, gl.vert)
  ML 0x1200, 3, 3, 4, 0                           ; AMBIENT
  ML 0x1201, 6, 4, 4, 0                           ; DIFFUSE (and the alpha)
  ML 0x1202, 10, 3, 4, 0                          ; SPECULAR
  ML 0x1600, 0, 3, 4, 0                           ; EMISSION
  ML 0x1601, 14, 1, 1, MLR_SHINE                  ; SHININESS
  ML 0x1602, 3, 3, 0, 0                           ; AMBIENT_AND_DIFFUSE: both (glGetMaterial
  ML 0x1602, 6, 4, 0, 0                           ; answers neither)
  ML 0x1603, 15, 3, 3, 0                          ; COLOR_INDEXES
  dw 0
lt_tab:                                           ; (gls.lights: LT_WORDS a light, gl.vert)
  ML 0x1200, 0, 3, 4, 0                           ; AMBIENT
  ML 0x1201, 3, 3, 4, 0                           ; DIFFUSE
  ML 0x1202, 16, 3, 4, 0                          ; SPECULAR
  ML 0x1203, 6, 4, 4, MLR_POS                     ; POSITION
  ML 0x1204, 12, 3, 3, MLR_DIR                    ; SPOT_DIRECTION
  ML 0x1205, 10, 1, 1, 0                          ; SPOT_EXPONENT
  ML 0x1206, 11, 1, 1, MLR_CUT                    ; SPOT_CUTOFF
  ML 0x1207, 19, 1, 1, 0                          ; CONSTANT_, LINEAR_ and QUADRATIC_ATTENUATION
  ML 0x1208, 20, 1, 1, 0
  ML 0x1209, 21, 1, 1, 0
  dw 0
align 8
d_dr_base:  dq -2147479552.0                     ; (glDepthRange: 0 and 1 onto 0x80001000 ..
d_dr_span:  dq 4286574592.0                      ; 0x7F800000)
d_half:     dq 0.5
d_tzf:      dq 0.8                                ; (lr_zoom: PM_TTOB's rows under a negative zoom,
d_negz:     dq 0.65                               ; and the rows' places without it: INFERRED)
d_one:      dq 1.0
d_16:       dq 16.0
d_16th:     dq 0.0625
d_snapup:   dq 0.0234375                           ; (3/128: gl.vert GL_SNAP_UP)
glcx_k:     dd 0.007874015748031496, 0.007874015748031496   ; (the integer colours' scales:
            dd 4.656612875245797e-10, 4.656612875245797e-10 ; b, i, ui, s, us, then ub)
            dd 2.3283064370807974e-10, 2.3283064370807974e-10
            dd 3.051850947599719e-05, 3.051850947599719e-05
            dd 1.5259021896696422e-05, 1.5259021896696422e-05
            dd 0.00392156862745098
glcx_u:     db 0, 0, 0, 0, 1, 1, 0, 0, 1, 1, 1         ; (unsigned: ui, us, ub)
f_256:      dd 256.0
rk_verts:   db 3, 2, 1, 3, 3, 6                   ; a record's kind -> a primitive's vertices (RK_EDGES,
                                                  ; RK_VERTS: triangles; PRIM_SPH a sphere's two)
prkind:     db 0, 2, 1, 1, 0, 0, 0, 1, 0, 0, 0, 0, 2   ; a PR_*'s record primitive (0 triangles, 1
                                                  ; lines, 2 points)
glmode_pr:  db PR_GLPOINT, PR_LINES, PR_CLOSEDLINE, PR_LINE, PR_TRIS, PR_TMESH, PR_FAN, PR_QUADS
            db PR_QSTRIP, PR_GLPOLY                ; (GL's modes 0-9 as PR_*)
rect_ix:    db 0, 1, 2, 1, 2, 3, 0, 3               ; glRect's corners: (x1, y1), (x2, y1), (x2, y2),
                                                  ; (x1, y2) as indexes into its words
gl_beq:     db 0, 3, 4, 0xff, 1, 2                  ; (glBlendEquationEXT 0x8006-0x800B as BE_*)
cc_pa:      db 0, 0, 0, 1, 1, 2, 0                  ; cc_end's planes (x, y), (x, z), (x, w), (y, z),
cc_pb:      db 1, 2, 3, 2, 3, 3, 3                  ; (y, w), (z, w) and none's (x, w): a, b
f_tiny:     dd 1.0e-20
f_eps:      dd 1.0e-3
f_180:      dd 180.0
f_ms4:      dd 4.0                                ; (ms_block: four masks)
align 16
abs_mask:   dd 0x7fffffff, 0x7fffffff, 0x7fffffff, 0x7fffffff
fc_pl1:     dd 0, 0, 1.0, 1.0,  0, 0, -1.0, 1.0   ; fb_clip's planes (a, b, c, d) in ge.u's order
            dd 1.0, 0, 0, 1.0,  -1.0, 0, 0, 1.0   ; (sub_FFE8C858): near, far, x, y; feedback's
            dd 0, 1.0, 0, 1.0,  0, -1.0, 0, 1.0
fc_pl2:     dd 0, 0, 1.0, 1.0,  0, 0, -1.0, 1.0   ; select's, x and y to 1.000375 w ([0x32B8],
            dd 1.0, 0, 0, 1.000375,  -1.0, 0, 0, 1.000375   ; ge.u's 0xFFF13BC4)
            dd 0, 1.0, 0, 1.000375,  0, -1.0, 0, 1.000375
f4_fbiris:  times 4 dd 0.46875                    ; (IRIS GL's feedback x, y: ge.u's 0xFFF13BD8)
fb_gltok:   dd 1793.0, 1794.0, 1795.0             ; OpenGL's POINT, LINE, POLYGON_TOKEN
fb_irtok:   dd 95.0, 11.0, 113.0, 22.0, 72.0, 33.0   ; IRIS GL's point, line, polygon words
fbt_tab:    dd 0, 0x40, 0x140, 0x540, 0x5C0       ; (glFeedbackBuffer's 2D .. 4D_COLOR_TEXTURE)
d_z32:      dq 4294967295.0                       ; (z32: ge.u's 0xFFF13BC8)
d_pick:     dq 0x3ff0018940000000                 ; (pk_clip: 1.000375 as a single)
fb_dotok:   dd 1796.0, 1797.0, 1798.0             ; (BITMAP, DRAW_PIXEL, COPY_PIXEL_TOKEN)
f_two:      dd 2.0                                ; (rcp_nr)
hol_pass:   dd RK_EDGES, 0x01019487, 1            ; hol_draw's passes: the record's primitive, the
            dd 0, 0x0101924A, 0                   ; stencil word (the raster's 0x8003), 1: the
            dd RK_EDGES, 0x0101924A, 1            ; edges' (NEVER, write mask bit 0, width 2)
rp_min:     times 4 dd -1048576.0                 ; (-RP_LIM, RP_LIM)
rp_max:     times 4 dd 1048576.0
f4_rpeps:   times 4 dd 0.00146484375              ; (3/2048: hgl_bitmap's rounding)
f4_bmtc:    dd 0.25, 0.25, 0.25, 1.0              ; (a bitmap's texels: glyph_frag)
f4_4095:    times 4 dd 4095.0                     ; (an image's points' colours: ir_points)
f4_rphalf:  times 4 dd 0.50146484375              ; (1/2 + 3/2048: hgl_lrect's OpenGL images)
s_af_fmt:   db "hle: u.hi 8A: an image not modelled, not drawn (u.hi 7C 0x0B's format, "
            db "word 5's type): ", 0
; hgl_lrectf's types, by libGLcore's codes (0 BITMAP, 1 BYTE, 2 UBYTE, 3 / 4 the 12-bit ones, 5
; SHORT, 6 USHORT, 7 INT, 8 UINT, 9 FLOAT): af_tk 2^24 / D, the CP's quotient's 24 fraction bits
; (at most 2^24 - 1, d_af_qmax: tools/re/repipe/cp.c; d_af_q 2^-24); af_tsc / af_tof the GEs'
; scale and offset (GE_PIXMODE: ge.u's 0xFFF16E00 ..); af_tsz the bits (0: not modelled);
; af_tkind 0 unsigned, 1 signed, 2 a float.  The formats, by libGLcore's codes (0 ABGR_EXT, 1 BGR,
; 2 RGBA, 3 RGB, 4 LUMINANCE, 5 LUMINANCE_ALPHA, 6 ALPHA, 7-9 the indexes and depth (none), 10
; RED, 11 GREEN, 12 BLUE): af_fmtn the components, af_fmtmap each channel's component (byte 0 R
; .. 3 A; 0xFF none)
align 8
af_tk:      dq 0.0, 132104.06299212598, 65793.00392156863, 0.0, 0.0
            dq 512.0156254768517, 256.00390630960555, 0.007812500003637979
            dq 0.003906250000909495, 0.0
d_af_qmax:  dq 16777215.0
d_af_q:     dq 5.9604644775390625e-08
d_pm_half:  dq 0.5                                ; (af_row's map index: ge.u sub_FFEBA630)
d_af_lo:    dq -16777216.0                        ; (af_at: the places' bounds)
d_af_hi:    dq 16777216.0
af_tsc:     dd 1.0, 0x3f7efeff, 1.0, 1.0, 1.0, 0x3f7fff00, 1.0, 1.0, 1.0, 1.0
af_tof:     dd 0, 0x3b808081, 0, 0, 0, 0x37800080, 0, 0x2f800000, 0, 0
af_tsz:     db 0, 8, 8, 0, 0, 16, 16, 32, 32, 32
af_tkind:   db 0, 1, 0, 0, 0, 1, 0, 1, 0, 2
af_fmtn:    db 4, 3, 4, 3, 1, 2, 1, 0, 0, 0, 1, 1, 1
align 4
af_fmtmap:  dd 0x00010203, 0xff000102, 0x03020100, 0xff020100
            dd 0xff000000, 0x01000000, 0x00ffffff, -1, -1, -1
            dd 0xffffff00, 0xffff00ff, 0xff00ffff
; EXT_histogram's and EXT_minmax's internal formats (hm_fmask): the format, the channels it counts
; (bit c: channel c of R, G, B, A, a histogram's tables in that order) and the ones u.hi 23's mode 2
; puts back (IRIX 6.2 ge.u's switches, sub_FFEC7160 and sub_FFEEB4A8, CONFIRMED from their code:
; LUMINANCE counts R; a sized format, as GL_RGBA8_EXT, has none, probe hg6)
hm_fmts:    dd 0x1903, 1, 0, 0x1904, 2, 0, 0x1905, 4, 0, 0x1906, 8, 8, 0x1907, 7, 7
            dd 0x1908, 15, 15, 0x1909, 1, 1, 0x190A, 9, 9, 0x8000, 15, 0
HM_NFMT     equ ($ - hm_fmts) / 12
align 16
f4_af4096:  times 4 dd 4096.0
f4_af4095:  times 4 dd 4095.0
f_pmi23:    dd 8388608.0                          ; (2^23 and 2^-12: af_row's and hgl_pmdata's, IRIS
f_pmi12:    dd 0.000244140625                     ; GL's maps)
f4_acm1:    times 4 dd -1.0                       ; (glClearAccum's clamp: hgl_glcval)
f4_acp1:    times 4 dd 1.0
f4_sphc:    times 4 dd 0x457ffe66                 ; (4095.9: hgl_sphcolor's scale, ge.u's)
i4_acfff:   times 4 dd 0xfff                      ; (glClear's accumulation values: 12 bits;
f4_dpcar:   times 4 dd 0.99951171875              ; dpt_colour's largest, its carry, 1 - 2^-11,
i4_8191:    times 4 dd 8191                       ; and the 13 bits)
d_acc:      dq 0.5, 16.0, 1048576.0, 4096.0, 1.0, 16777216.0   ; (hgl_acbuf, acc_rnd: ge.u's)
d_a24:      dq 16777216.0, -16777216.0, 65536.0, 256.0, 8388608.0, 0.00048828125, 0.9999995
            dq 1.0000005, 4194303.0, 2.0          ; (a 24-bit buffer's: hgl_acbuf .a24, ge.u's)
q_a24frac:  dq 0xfffffffff0000000, -1             ; (a24_conv: the low word's bits 27:0 cleared)
q_a24abs:   dq 0x7fffffffffffffff, -1
q_a24sgn:   dq 0x8000000000000000, 0
f4_a24m:    times 4 dd 8388607.0                  ; (glClear's 24-bit accumulation values)
f4_a24a:    times 4 dd 8388608.0
f4_a24x:    times 4 dd 16777215.0
d_c4095:    dq 4095.0                             ; (hgl_glclear's colour: ge.u's)
d_c255:     dq 255.0                              ; (getcolor's bytes)
d_cpos:     dq 0.46875                            ; (getcpos: ge.u's)
align 16
gpos_0:     dq 0, 0                               ; (getgpos before any position)
rd_ty:      db 0, 0, 8, RDT_INT, 8, RDT_UINT, 0, 0, 0, 0   ; (hgl_rdmode: u.hi 7C 0x0E's types 0-9, a
            db 16, RDT_INT, 16, RDT_UINT, 32, RDT_INT      ; component's bits, 0 none, and RDT_*)
            db 32, RDT_UINT, 32, RDT_FLOAT
rd_gln:     db 4, 0, 4, 3, 0, 0, 1, 1, 1, 0, 1, 1, 1   ; (0x0D's formats 0-12, their components packed,
align 4                                               ; 0 none; rdm_t.gsrc's sources)
rd_gsrc:    dd 0x00010203, 0, 0x03020100, 0x00020100, 0, 0, 0x03, 0x05, 0x04, 0, 0x00, 0x01, 0x02
rd_fn:      db 4, 0, 4, 3, 1, 2, 1, 0, 0, 0, 1, 1, 1   ; (hgl_rdmode's u.hi 86: the same, L 4)
align 4
rd_fsrc:    dd 0x00010203, 0, 0x03020100, 0x00020100, 0x04, 0x0304, 0x03, 0, 0, 0, 0x00, 0x01, 0x02
align 4
f4_16:      times 4 dd 16.0                       ; (the 1/16-pixel snap)
f4_half:    times 4 dd 0.5
vp_max:     dd 0x7fffffff, 0x7fffffff, 2048, 2048  ; glViewport's largest x, y (none), w and h (hgl_glvp)
            dd 0x7fffffff, 0x7fffffff, 2560, 2048  ; ... with VF_VP2560
f_ls_max:   dd 65536.0                            ; (ls_seg: a segment's length at most)
f4_inv16:   times 4 dd 0.0625
f4_gebias:  times 4 dd 12032.0                    ; (the GEs' raster coordinates: hgl_cmov)
f4_2m10:    times 4 dd 0.0009765625               ; (1/1024, their last bit)
i4_snap16:  times 4 dd ~0x3F                      ; (and a sixteenth, 1/32, a pixel, 511/1024 in it)
i4_snap32:  times 4 dd 0x20
i4_snap1:   times 4 dd ~0x3FF
i4_snap2:   times 4 dd 0x1FF
f4_snapup:  times 4 dd 0.0234375                  ; 3/128: OpenGL's grid margin (gl.vert GL_SNAP_UP)
f4_inv2p31: times 4 dd 4.656612875245797e-10     ; 1 / (2^31 - 1): glFogiv's colour
fg_modes:   db 2, 1, 2, 1, 3, 3                   ; fogvertex's modes 2-7 as the fog block's
align 4
fg_kexp:    dd 5.5, 2.3452078799117149            ; IRIS GL's density scale: EXP's 5.5, EXP2's sqrt 5.5
align 16
d_rad:      dq 0.017453292519943295               ; pi / 180
; blendfunction's factors (IRIS GL's BF_*: ZERO 0, ONE 1, DC / SC 2, MDC / MSC 3, SA 4, MSA 5, DA 6,
; MDA 7, MIN_SA_MDA 8, CA 9, MCA 10, CC 11, MCC 12) as the raster's (raster.c bfac: 0 zero, 1 one,
; 2 / 3 the source colour and one minus it, 4 / 5 the source alpha, 6 / 7 the destination alpha,
; 8 / 9 the destination colour, 10 saturate, 11 / 12 the constant colour, 13 / 14 its alpha); a
; source factor 2 / 3 is the destination colour, a destination factor 2 / 3 the source colour.
; MIN 13 and MAX 14 are the equations min and max (hle-irisgl.md "u.hi 41")
bf_src:     db 0, 1, 8, 9, 4, 5, 6, 7, 10, 13, 14, 11, 12
bf_dst:     db 0, 1, 2, 3, 4, 5, 6, 7, 10, 13, 14, 11, 12

; First in pipe_t (pipe.inc), and these are its most used names: an instruction that uses one of the
; first 128 bytes is three bytes shorter
PIPE_STATE hlegl
gcur:       resq 1                                ; the selected bank's state (glst_ptr's)
gccv:       resq 1                                ; and its concave polygon's vertices (ccv_vb_ptr's)
grec_ptr:   array (REC_VW + REC_ENT * DRAW_WORDS) * 4   ; the record being made: the open one's,
rec_n:      resd 1                                ; its vertices
rec_held:   resd 1                                ; how many of those are of primitives that have
                                                  ; ended, which may go out together: hgl_end_r
rec_prim:   resd 1                                ; and its primitive: 0 triangles, 1 lines, 2 points
rec_clip:   resd 1                                ; 1: its vertices are in clip coordinates (a
                                                  ; draw's: an identity matrix)
rec_glyph:  resd 1                                ; 1: it is a character's fragments (glyph_frag), 2 a
                                                  ; depth image's (af_dpts): clip coordinates too
                                                  ; (rec_flush)
rec_lpos:   resd 1                                ; 1: a lighting place (lpos_ptr) differs from its
                                                  ; vertex (rec_flush then puts them after the
                                                  ; vertices: F_LPOS)
rec_hol:    resd 1                                ; 1: its RK_EDGES triangles are polymode HOLLOW's
                                                  ; (bgn), drawn in the GEs' passes (hol_draw)
rec_pmb:    resd 1                                ; OpenGL: its triangles' back faces' record kind
                                                  ; + 1 where glPolygonMode's two modes differ
                                                  ; (bgn: pm_back), drawn once a face (pm_draw)
rec_pat:    resd 1                                ; 1: lines patterned too (hgl_pclos's outline)
vx_way:     resd 1                                ; how vertex_r makes a vertex (VX_*), 0 until
                                                  ; vx_look has looked
alignb 64
cv:         resd VWORDS                           ; the vertex being made
vx_scale:   resd 4                                ; vertex_r's: a texture coordinate's scales to
vx_unlit:   resd 1                                ; level 0's texels, and word 11 of a vertex whose
                                                  ; colour came last
glst_ptr:   array gls_size * NBANK                ; the banks' states
pm_tab_ptr: array PM_WORDS * NBANK * 4            ; glPixelMap's tables or pixelmap's, a bank's each
                                                  ; (hgl_pmdata)
tl_tab_ptr: array TL_WORDS * NBANK * 4            ; the texture lookup tables, a bank's each (tl_table)
hg_tab_ptr: array HG_WORDS * NBANK * 4            ; EXT_histogram's tables, a bank's each (hg_table)
at_state_ptr: array gls_size * NBANK * AT_DEPTH   ; glPushAttrib's frames: a copy of the bank's
at_mask_ptr: array NBANK * AT_DEPTH * 4           ; state, and the mask (hgl_glpusha)
hle_rtab:   resd 64                               ; the raster's 0x2080-0x20BF: sharpen's and
                                                  ; detail's tables as u.hi 66 / 67 last sent
                                                  ; them (one set for every bank: hgl_xsend)
td_pos:     resd 1                                ; a download (u.hi 5E): g_texw's index of its next
td_left:    resd 1                                ; word, the texture words it has still to take,
td_data:    resd 1                                ; the data words still to come (padding too)
alignb 8
ol_ctx:     resq 1                                ; a pmv / pdr polygon's outline list (gp_pmove,
ol_n:       resd 1                                ; pb_add, hgl_pclos): the context whose pmv began
                                                  ; it (0: none), its vertices so far (OL_MAX + 1:
ol_v_ptr:   array VWORDS * OL_MAX * 4             ; too many), the vertices as the batch's
alignb 16
mvp:        resd 16
nseq:       resd 1                                ; picking's sequence number (ge.u's 0xFFF13C34: one
                                                  ; for the GEs, not a context's; 1 at hgl_init)
alignb 16
fb_mat:     resd 16                               ; fb_rec: the record's matrix (column-major), the
fc_t:       resd 16 * 3                           ; primitive's vertices in clip coordinates (16
fc_a:       resd 16 * 16                          ; words: x y z w, R G B A, S T R Q, 0), fb_clip's
fc_b:       resd 16 * 16                          ; two polygons, a feedback vertex in the window's
fc_w:       resd 16                               ; coordinates (fb_glwin), the clip planes (fc_pl1
fc_pl:      resq 1                                ; or fc_pl2), a segment's two vertices
                                                  ; (fb_clipseg)
fc_e:       resd 32
bm_glyph:   resd 33                               ; (hgl_bitmap: a tile as u.hi 75's layout 1)
bm_logged:  resd 1                                ; (bit 1: hgl_lrect's format, logged once)
bm_rows:    resd 28                               ; (hgl_bitmapaf: the tile's rows as the CPs take them)
rd_logged:  resd 1                                ; (hgl_rdmode: logged once)
alignb 16
ev_p:       resd 4                                ; (ev_eval: the point and its partials)
ev_ps:      resd 4
ev_pt:      resd 4
ev_bu:      resd 8                                ; (the bases and their derivatives)
ev_dbu:     resd 8
ev_bv:      resd 8
ev_dbv:     resd 8
ev_cur:     resd 14                               ; (ev_save: colour, normal, texture coordinate,
                                                  ; index, cbit)
cc_clip_ptr: array CCV_MAX * 16                   ; cc_end: the polygon's vertices in clip
cc_ab_ptr:  array CCV_MAX * 8                     ; coordinates; the kept ones' two coordinates in
cc_idx_ptr: array CCV_MAX * 4                     ; the plane it's projected on, their indices, the
cc_nxt_ptr: array CCV_MAX * 4                     ; ring the ear clipping walks, how many are kept,
cc_m:       resd 1                                ; 1 while an old-style polygon's outline follows
cc_ol:      resd 1                                ; each triangle (hgl_pclos: cc_lines), the
cc_col:     resq 1                                ; triangles' colour and normal (cc_flat)
alignb 16
cc_area:    resd 8                                ; (its six planes' areas)
cc_e:       resd 4 * 4                            ; (cc_empty: the edges' A, B, C, the box's least)
ccv_vb_ptr: array NBANK * CCV_MAX * VWORDS * 4    ; each bank's open concave polygon's vertices
alignb 32
pk_m:       resq 16                               ; pick_rec: the matrix in doubles (column-major),
pk_a:       resq 16 * 4                           ; and Sutherland-Hodgman's two polygons, x y z w
pk_b:       resq 16 * 4                           ; doubles a vertex
it_a:       resd 4                                ; (invt3, light_block)
it_b:       resd 4
it_c:       resd 4
it3:        resd 12
mtmp:       resd 16                               ; (mulc: the matrix it rewrites)
lpos_ptr:   array REC_VMAX * 16                   ; the open record's vertices' lighting places
                                                  ; (put_vertex)
irec_ptr:   array (1 + (FB_XW + 12) / 13) * DRAW_WORDS * 4   ; a row's Image record while grec holds
                                                  ; its points' record (img_row, ir_points)
ls_n:       resd LS_SEGMAX                        ; a stippled line record's segments' counts (ls_seg)
ls_blk:     resd 1                                ; rec_flush: the stipple block's words (0 none)
rb_blk:     resd 1                                ; and the round point block's (0 none)
rp_next:    resd 1                                ; rp_block: the table cache's next entry to fill
rp_cache_ptr: array RP_CACHE * RP_ENT * 4         ; rp_block's tables (rp_build), RP_CACHE of them
msrec:      resd DRAW_WORDS * 2                   ; ms_clear's DRAW_MSFILL
rec_v_ptr:  array REC_VMAX * VWORDS * 4           ; rec_split: the open primitive's vertices, while
                                                  ; those before it go out
hol_v_ptr:  array REC_VMAX * VWORDS * 4           ; hol_draw: the record's vertices and their
hol_lp_ptr: array REC_VMAX * 16                   ; lighting places, kept while each triangle goes
pl_tmp:     resd DRAW_WORDS                       ; (placed's place for the pixel rows: ir_common)
gr_buf:     resd 40                               ; an OpenGL readback's answer (from its word 1)
rot_m:      resd 16                               ; (hgl_glrot: the rotation, its sine, cosine,
rot_c:      resd 1                                ; 1 - cosine and unit axis)
rot_s:      resd 1
rot_t:      resd 1
rot_x:      resd 1
rot_y:      resd 1
rot_z:      resd 1
alignb 8
ir_src:     resq 1                               ; a pixel row (img_row): its words, how many,
ir_nw:      resd 1                                ; pixel 0's first bit and the bits a pixel,
ir_bit:     resd 1                                ; their format (0 ABGR, 1 an index), the
ir_bpp:     resd 1                                ; record's kind and planes, pixel 0's screen
ir_fmt:     resd 1                                ; column, the row, the columns drawn, the
ir_kind:    resd 1                                ; draw buffers and the clip test
ir_planes:  resd 1
ir_x0:      resd 1
ir_y:       resd 1
ir_xa:      resd 1
ir_xb:      resd 1
ir_buf:     resd 1
ir_wid:     resd 1
ir_swap:    resd 1                                ; GL_UNPACK_SWAP_BYTES (u.hi F6): each word's bytes
ir_ord:     resd 1                                ; reversed; format 2's order word, format 8's R
                                                  ; last (hgl_lrect)
ir_c0:      resd 1                                ; formats 5 and 6: PM_EXPAND's values for a 0
ir_c1:      resd 1                                ; bit and a 1 bit (hgl_lrect)
ir_xw:      resd 2                                ; the record words of ir_map's -1 (oz_zoom: the
                                                  ; GEs' word past a row)
ir_pts:     resd 1                                ; 1: the rows go as points (ir_pchk, ir_points)
ir_rows:    resd 1                                ; the rows each pixel fills (0: 1), and the
alignb 8                                          ; source pixel of each column drawn (0: none,
ir_map:     resq 1                                ; else the column xa + j's in [j]): lr_zoom's
lz_map_ptr: array FB_XW * 4
lz_x0:      resd 1                                ; lr_zoom: the image's lower left on the screen
lz_y0:      resd 1                                ; and its pixels a row
lz_w:       resd 1
lz_cp:      resd 1                                ; 1: hgl_cpgo's IRIS GL copy (each row the
cp_zero:    resd 1                                ; source's references: cp_zrow); a 0 word
lz_rb:      resd 1                                ; hgl_rectw: a row's bits (w x 16; 0: rows of
lz_sk:      resd 1                                ; whole words, from word 16) and the bits
                                                  ; skipped before the first row's
oz_words:   resq 1                                ; oz_rows' image (oz_zoom): its words, how many,
oz_n:       resd 1                                ; a row's bits, and 0 for an image's rows, 1 for
oz_rbits:   resd 1                                ; a copy's (hgl_cpgo)
oz_kind:    resd 1
alignb 16
af_s0:      resq 2                                ; af_at: the start (x, y) on the screen, in double
af_c:       resd 4                                ; hgl_lrectf / af_row: a pixel's components
af_perm:    resd 4                                ; (floats), each channel's component (for
af_pmask:   resd 4                                ; vpermilps) and whether it has one (-1, else
af_s:       resd 4                                ; 0), each channel's scale and bias (the type's
af_b:       resd 4                                ; and glPixelTransfer's)
af_k:       resq 1                                ; the type's 2^24 / D, a row's bits, the bits
af_rbits:   resq 1                                ; before the first pixel, the data and its
af_skip:    resq 1                                ; words, the pixels a row, the components a
af_data:    resq 1                                ; pixel, the bits a component, the type's kind
af_nw:      resd 1                                ; (af_tkind) and GL_UNPACK_SWAP_BYTES
af_w:       resd 1
af_nc:      resd 1
af_sz:      resd 1
af_kind:    resd 1
af_swap:    resd 1
af_logged:  resd 1                                ; (logged once: hgl_lrectf)
af_map:     resd 1                                ; MAP_COLOR (af_row): 1 OpenGL's, 2 IRIS GL's with
af_mn:      resd 1                                ; PT_MAP_CLAMP, 3 with PT_MAP_ENABLE, for that
                                                  ; many channels (af_moff ..: their maps)
af_dep:     resd 1                                ; 1: a depth image (af_row: each pixel's d;
                                                  ; af_dpts)
af_hmode:   resd 1                                ; af_hm's pass: af_row counts its pixels (hm_px:
hm_hmask:   resd 1                                ; bit 0 the histogram, bit 1 the minmax; 0
hm_mmask:   resd 1                                ; outside it), the channels each counts and the
hm_tab:     resq 1                                ; bank's tables
alignb 16
hm_v:       resd 4                                ; hm_px's pixel
hm_ans_ptr: array 0x800 * 4                       ; u.hi 91's and 93's answers (hgl_gethist, hgl_getmm)
alignb 16                                         ; each channel's map: its first word in the bank's
af_moff:    resd 4                                ; table, (float) (entries - 1), and the table
af_msz:     resd 4                                ; (hgl_lrectf)
af_mtab:    resq 1
pm_logged:  resd 1                                ; (logged once: hgl_pmset, hgl_pmdata)
cpg_on:     resd 1                                ; hgl_copy: a copy waits for u.hi FF, its size
cpg_w:      resd 1                                ; and source (the window's), then hgl_cpgo's
cpg_h:      resd 1                                ; source on the screen and the box of it the
cpg_sx:     resd 1                                ; Snap kept (x0, y0, x1, y1)
cpg_sy:     resd 1
cpg_dx:     resd 1                                ; IRIS GL's rectcopy: its destination (the
cpg_dy:     resd 1                                ; window's), and 1 for it (0 OpenGL's copy)
cpg_igl:    resd 1
cpg_x:      resd 1
cpg_y:      resd 1
cpg_box:    resd 4
af_px_ptr:  array ((1 << 16) + 1) * 8             ; a row's pixels as Image record words (af_row)
alignb 16
cpos_w:     resd 3                                ; getcpos's answer
sbox_w:     resd 4                                ; getscrbox's
alignb 16
gp_v0:      resd VWORDS                           ; a draw's two vertices (gp_line)
gp_v1:      resd VWORDS
gf_v:       resd VWORDS                           ; a character's point (glyph_frag), a depth
                                                  ; image's (af_dpts)
crv_m:      resd 16                               ; a curve's matrix, stepped (hgl_curveit)
rect_v:     resd 4                               ; glRect's x1, y1, x2, y2 (glrect)
tg_c:       resd 4                                ; a vertex's (s, t, r, q) before the texture
tg_e:       resd 4                                ; matrix; its eye vertex (tgen); the sphere
tg_sph:     resd 4                                ; map's s, t (tgen)
tg_nr:      resd 1                                ; (tgen's sphere map: n_uni's answer, N's
tg_ns:      resd 1                                ; uniform scale)
PIPE_STATE_END

; hgl_init(): every bank's state reset, bank 0 selected; picking's sequence number 1 (ge.u's data
; at 0xFFF13C34 starts so: rec10's hits are 29, 111 and 149, 1 + the name commands before each)
hgl_init:
  push rbx
  sub rsp, 32
  mov dword [nseq], 1
  xor ebx, ebx
.b:
  imul eax, ebx, gls_size
  mov rcx, [glst_ptr]
  add rcx, rax
  mov [gcur], rcx
  call reset
  inc ebx
  cmp ebx, NBANK
  jb .b
  mov rax, [glst_ptr]
  mov [gcur], rax
  mov rax, [ccv_vb_ptr]
  mov [gccv], rax
  mov dword [rec_n], 0
  mov dword [rec_held], 0
  mov dword [rec_lpos], 0
  add rsp, 32
  pop rbx
  ret

; hgl_bank(bank ecx): its state becomes the current (p.hi 14).  The open record goes out first,
; with the state it was made in: the kernel switches contexts between any two commands, mid-
; primitive too, and another context's vertices mustn't join it (the primitive's assembly is in
; its bank's state, so it goes on in a new record when its context comes back, of the kind the
; context left: rec_prim, rec_hol and rec_pmb go with it, gls.rprim, rhol and rpmb)
hgl_bank:
  push rbx
  sub rsp, 32
  mov ebx, ecx
  call rec_flush
  mov rcx, [gcur]
  mov eax, [rec_prim]
  mov [rcx + gls.rprim], eax
  mov eax, [rec_hol]
  mov [rcx + gls.rhol], eax
  mov eax, [rec_pmb]
  mov [rcx + gls.rpmb], eax
  and ebx, NBANK - 1
  imul eax, ebx, gls_size
  mov rcx, [glst_ptr]
  add rcx, rax
  mov [gcur], rcx
  mov eax, [rcx + gls.rprim]
  mov [rec_prim], eax
  mov eax, [rcx + gls.rhol]
  mov [rec_hol], eax
  mov eax, [rcx + gls.rpmb]
  mov [rec_pmb], eax
  imul eax, ebx, CCV_MAX * VWORDS * 4
  mov rcx, [ccv_vb_ptr]
  add rcx, rax
  mov [gccv], rcx
  add rsp, 32
  pop rbx
  ret

; hgl_initctx(): p.hi 13 (SGI's cp_init_context): the selected bank's GL state a new context's.
; The CP sends GE command 4 (GE_INIT_CONTEXT; 0918 ge.u sub_FFE8D4F8 -> sub_FFE9EFE0), which
; clears the whole context block (bzero of [0x3860], 0x7548 bytes), keeping four words (+0x6B98,
; +0x6CC8 .. +0x6CD0: GUESS, the window the kernel validated), and then sets its defaults; the
; CP's flags go back to POLYSMOOTH alone (every new context's first light context in recc1 has
; FLAGSRC 8, after contexts with 0x18 and 0x98).  The kernel sends it right before a new
; context's activation (p.hi 16 0x12345678, 136 bytes on, in recc1, ov2 and dm1), and not before
; the "new contexts" ov2's popups are drawn in, which keep their bank's state.  CONFIRMED by
; injection into click6's state (the JIT): shademodel(FLAT), p.hi 13 and a new context, then a
; triangle of three colours: Gouraud; without the p.hi 13, flat.  dm1's bongo sends no shademodel
; and its bank's last was newton's FLAT: Gouraud in the JIT.  Its word is 1 for IRIS GL, 0 for
; OpenGL (ideas_ogl's; ge.u keeps word == 0 at +0x6D60 and then runs sub_FFEE7760); the HLE gives
; a context OpenGL's defaults at its first OpenGL command (ogl).  The defaults are reset's (hle-
; irisgl.md "Defaults": the GEs' own were never needed, libgl sends its state at winopen), the
; state after the matrices cleared too (select mode, the clip planes, evaluators), the window
; (p.hi 1D's) kept, but for one the GEs set by the word: the subpixel mode.  sub_FFE9F4E0 (from
; sub_FFE8D4F8) sets the GEs' flags word [0x3310] to 0x02082001 for IRIS GL and 0x80001 for
; OpenGL; its 0x2000 is the bit GE_SUBPIXEL (sub_FFEAF5C8) sets for subpixel(0), so an IRIS GL
; program that never calls subpixel draws on pixel centres (IRIS GL's default, FALSE), and libgl
; doesn't send it at winopen (dm1's bongo: its lines' steps as the JIT's only so).
; IRIS GL's character position is valid from the start, in the window's lower left pixel in a bank's
; first context and some 12032 pixels left of it and below it in every later one (CONFIRMED, every
; release: hle-irisgl.md "The character position")
hgl_initctx:
  push rbx
  push rdi
  sub rsp, 72
  mov eax, 1                                      ; (the word: 1 IRIS GL, 0 OpenGL)
  test edx, edx
  jz .w
  mov eax, [rcx]
.w:
  mov [rsp + 52], eax
  call rec_flush
  mov rbx, [gcur]
  mov eax, [rbx + gls.wx]                         ; (the window: kept)
  mov [rsp + 32], eax
  mov eax, [rbx + gls.wy]
  mov [rsp + 36], eax
  mov eax, [rbx + gls.ww]
  mov [rsp + 40], eax
  mov eax, [rbx + gls.wh]
  mov [rsp + 44], eax
  mov eax, [rbx + gls.clip]
  mov [rsp + 48], eax
  mov r8, rbx                                     ; (where the character position counts from: 12032
  vmovq xmm0, [rbx + gls.rpc]                     ; and how far the last viewport's centre is past
  call ge_even                                    ; its even pixel, 0 in a bank's first context)
  vsubps xmm0, xmm0, xmm1
  vaddps xmm0, xmm0, [f4_gebias]
  cmp dword [rbx + gls.rpc], 0
  jne .later
  vxorps xmm0, xmm0, xmm0
.later:
  vmovq [rsp + 56], xmm0
  call reset
  mov eax, 0x3eff8000                             ; the viewport's one pixel: its centre, and the
  cmp dword [rsp + 52], 0                         ; position in the window (1/2 - 1/1024, OpenGL's
  jne .centre                                     ; 1/2 + 1/1024)
  mov eax, 0x3f004000
.centre:
  vmovd xmm1, eax
  vbroadcastss xmm1, xmm1
  vmovq [rbx + gls.rpc], xmm1
  vmovq xmm0, [rsp + 56]
  vsubps xmm1, xmm1, xmm0
  vroundps xmm0, xmm1, 1
  vsubps xmm1, xmm1, xmm0
  vmovq [rbx + gls.rpq], xmm1
  vcvttps2dq xmm0, xmm0
  vmovq [rbx + gls.rpx], xmm0
  lea rdi, [rbx + gls.sel]                        ; (the rest of the block: select mode, the
  xor eax, eax                                    ; OpenGL raster position, clip planes,
  mov ecx, (gls_size - gls.sel) / 4               ; evaluators)
.z:
  mov [rdi], eax
  add rdi, 4
  dec ecx
  jnz .z
  mov eax, [rsp + 32]
  mov [rbx + gls.wx], eax
  mov eax, [rsp + 36]
  mov [rbx + gls.wy], eax
  mov eax, [rsp + 40]
  mov [rbx + gls.ww], eax
  mov eax, [rsp + 44]
  mov [rbx + gls.wh], eax
  mov eax, [rsp + 48]
  mov [rbx + gls.clip], eax
  xor eax, eax                                    ; subpixel: IRIS GL's FALSE (pixel centres),
  cmp dword [rsp + 52], 0                         ; OpenGL's the 1/16-pixel grid
  jne .snap
  mov eax, F_SNAP
.snap:
  mov [rbx + gls.snap], eax
  xor eax, eax                                    ; OpenGL's name commands (ge.u's sub_FFEE41E0 puts
  cmp dword [rsp + 52], 0                         ; them in its dispatch table by the word, at the
  sete al                                         ; context's start and activations)
  mov [rbx + gls.glctx], eax
  add rsp, 72
  pop rdi
  pop rbx
  ret

; hgl_newctx(): a new context in the selected bank (p.hi 16 0x12345678): nothing.  The GEs'
; activation (GE command 0x20, GE_ACT_CONTEXT) tests its word only for zero, so a new context
; keeps the bank's state (ov2: every getcolor after one of its popups' new contexts answers the
; bank's last color(), 26 times, and the popup is drawn with the matrix the bank's last context
; loaded); what a new program finds reset is p.hi 13's (hgl_initctx), which the kernel sends
; before its context: texgen and the texture matrix (perfly after shad, recc1), the matrix mode
; MSINGLE (mandel after powerflip, recc2), the shade model (bongo after newton, dm1), OpenGL's
; defaults left (ideas_ogl after ep, recc1: ogl gives them at its first OpenGL command)
hgl_newctx:
  ret

; mat_reset(): the current bank's matrices the identity, the stacks empty
mat_reset:
  push rdi
  mov rdi, [gcur]
  mov dword [rdi + gls.vsp], 0
  mov dword [rdi + gls.psp], 0
  vmovaps xmm0, [ident]
  vmovaps xmm1, [ident + 16]
  vmovaps xmm2, [ident + 32]
  vmovaps xmm3, [ident + 48]
  vmovaps [rdi + gls.vs], xmm0
  vmovaps [rdi + gls.vs + 16], xmm1
  vmovaps [rdi + gls.vs + 32], xmm2
  vmovaps [rdi + gls.vs + 48], xmm3
  vmovaps [rdi + gls.ps], xmm0
  vmovaps [rdi + gls.ps + 16], xmm1
  vmovaps [rdi + gls.ps + 32], xmm2
  vmovaps [rdi + gls.ps + 48], xmm3
  vmovaps [rdi + gls.tm], xmm0
  vmovaps [rdi + gls.tm + 16], xmm1
  vmovaps [rdi + gls.tm + 32], xmm2
  vmovaps [rdi + gls.tm + 48], xmm3
  vmovups [rdi + gls.ns], xmm0
  vmovups [rdi + gls.ns + 16], xmm1
  vmovups [rdi + gls.ns + 32], xmm2
  pop rdi
  ret

; reset(): the current bank's state as a new context's (every program sends its own at winopen
; and gconfig: hle-irisgl.md "Defaults"): identity matrices, colour index 0, the whole screen as
; window, viewport and screen mask, the winopen depth range, one buffer (bank 0) in the normal
; planes, widths 1, Gouraud, the vertex grid, LEQUAL with writes, no primitive
reset:
  push rdi
  sub rsp, 32
  mov rdi, [gcur]
  xor eax, eax
  mov ecx, gls.tm / 4
.z:
  mov [rdi + rcx*4 - 4], eax
  dec ecx
  jnz .z
  call mat_reset
  call cm_reset
  mov rdi, [gcur]
  mov eax, [g_recfg + recfg.w]                    ; the window and the viewport: the screen
  mov [rdi + gls.ww], eax                         ; (g_recfg)
  mov [rdi + gls.vp + 8], eax                     ; (as integers first)
  mov eax, [g_recfg + recfg.h]
  mov [rdi + gls.wh], eax
  mov [rdi + gls.vp + 12], eax
  vcvtdq2ps xmm0, [rdi + gls.vp]
  vmovups [rdi + gls.vp], xmm0
  mov dword [rdi + gls.zw5], 0x4eff7ff0           ; winopen's range: 0x80001000 .. 0x7F800000
  mov dword [rdi + gls.zw6], 0xca7fdffe
  mov eax, [g_recfg + recfg.xmax]                 ; the screen mask: the screen
  mov [rdi + gls.sc + 8], eax
  mov eax, [g_recfg + recfg.ymax]
  mov [rdi + gls.sc + 12], eax
  mov dword [rdi + gls.nbuf], 1
  mov dword [rdi + gls.dmode], 0x10
  mov eax, [f_one]
  mov [rdi + gls.lw], eax
  mov [rdi + gls.psz], eax
  mov [rdi + gls.col + 12], eax
  mov [rdi + gls.tc + 12], eax                    ; (the texture coordinate's q: 1)
  mov dword [rdi + gls.shade], 1
  mov dword [rdi + gls.afunc], 7                  ; (afunction's default: AF_ALWAYS)
  mov dword [rdi + gls.pmode], PYM_FILL           ; (polymode's: filled)
  mov dword [rdi + gls.gpos + 12], 0x3f800000     ; (the graphics position's w: 1)
  mov dword [rdi + gls.rpv], 1                    ; (the character position: valid, hgl_initctx)
  mov dword [rdi + gls.snap], F_SNAP
  mov dword [rdi + gls.zfunc], 3
  mov dword [rdi + gls.zwr], 1
  mov dword [rdi + gls.sword], 0xff000007         ; (the stencil: ALWAYS, mask 0xFF, keep; all
  mov dword [rdi + gls.swm], 0xff                 ; written)
  mov dword [rdi + gls.zbits], 0x20               ; (GE_INIT_CONTEXT's ctx + 0x6D0C and + 0x6CFC:
  mov dword [rdi + gls.lb0], 1                    ; hgl_sphmode; the sphere colour white: GUESS,
  mov dword [rdi + gls.sphc], 0xffffff            ; the raster's constant colour holds what was
  mov dword [rdi + gls.sphc + 4], 0xfff           ; last put there)
  mov eax, [f_one]                                ; (the model's k0: no division by 0 before one
  mov [rdi + gls.lmodel + 5*4], eax               ; is sent)
  mov dword [rdi + gls.psize], 32                 ; (reads: libgl's setup's PM_SIZE, unsigned
  mov dword [rdi + gls.rtype], 2                  ; bytes, bank 0)
  mov eax, [f_one]                                ; (rectzoom's: 1, 1, and its class and doubles:
  mov [rdi + gls.zoomx], eax                      ; zoom_set's)
  mov [rdi + gls.zoomy], eax
  mov r8, rdi
  call zoom_set
  mov eax, [f_one]
  mov [rdi + gls.ptsb], eax                       ; (glPixelTransfer's scales: 1)
  mov [rdi + gls.ptsb + 2*4], eax
  mov [rdi + gls.ptsb + 4*4], eax
  mov [rdi + gls.ptsb + 6*4], eax
  call pm_reset                                   ; (the pixel maps: ge.u's defaults)
  add rsp, 32
  pop rdi
  ret

; pm_reset(gls rdi): the pixel maps as ge.u's sub_FFEAA000 leaves them, at a new context (p.hi 13:
; GE_INIT_CONTEXT's defaults, sub_FFEAA0D8) and at u.lo B5 {0, x, 0}: every map one entry, maps 0
; and 1 at byte 0x10 of ge.u's static table at 0xFFEFCFD4, the rest at 0, the table's words all 0
; (gls.pmz).  Clobbers rax, rcx
pm_reset:
  mov dword [rdi + gls.pmz], 1
  mov dword [rdi + gls.pmpos], 0
  mov dword [rdi + gls.pmrep], 0
  xor ecx, ecx
.m:
  xor eax, eax
  cmp ecx, 2
  jae .o
  mov eax, 4
.o:
  mov [rdi + gls.pmoff + rcx*4], eax
  mov dword [rdi + gls.pmsz + rcx*4], 1
  inc ecx
  cmp ecx, 10
  jb .m
  ret

; pm_table() -> rax: the selected bank's pixel map table (pm_tab: PM_WORDS words a bank, as the
; GEs' own is a context's, in its heap).  Clobbers rcx, rdx
pm_table:
  mov rax, [gcur]
  mov rcx, [glst_ptr]
  sub rax, rcx
  xor edx, edx
  mov ecx, gls_size
  div rcx
  imul rax, rax, PM_WORDS * 4
  mov rcx, [pm_tab_ptr]
  add rax, rcx
  ret

; tl_table() -> rax: the selected bank's texture lookup table state (tl_tab: TL_WORDS words a bank,
; as the GEs keep it a context's: ge.u's at +0x2A40 and +0x2E40): [0..255] the words u.hi 62 sent,
; [256] where the next go, [260..515] the raster's 0x2100-0x21FF as u.hi 63 last sent them (or the
; context's activation: ge.u's GE_ACT_CONTEXT writes all 256 from its copy, which a bank's own
; table here stands for).  Clobbers rcx, rdx
TL_POS          equ 256
TL_RAST         equ 260
tl_table:
  mov rax, [gcur]
  mov rcx, [glst_ptr]
  sub rax, rcx
  xor edx, edx
  mov ecx, gls_size
  div rcx
  imul rax, rax, TL_WORDS * 4
  mov rcx, [tl_tab_ptr]
  add rax, rcx
  ret

; hgl_window(u32 *words rcx, n edx): p.hi 1D: word 1 = x << 16 | y, the window's raster origin
; (its lower left pixel, signed: ep4's (8, -3) at first), word 2 = width << 16 | height
; (hle-irisgl.md "Conventions"; re-raster.md "Clip IDs").  Word 0's low half is the window's clip
; ID and word 3's high half says it is obscured (the kernel's VenValidateClip; ge.u puts them in
; the raster's 0x8000, bits 29:24 and 1:0): obscured (bit 0), every record it draws touches only
; the pixels X gave that clip ID (raster.asm pmode's clipchk: [18] = 0x400 | ID << 24), so a GL
; window under another doesn't draw over it
hgl_window:
  cmp edx, 3
  jb .out
  mov r8, [gcur]
  movsx eax, word [rcx + 4 + 2]
  mov [r8 + gls.wx], eax
  movsx eax, word [rcx + 4]
  mov [r8 + gls.wy], eax
  movzx eax, word [rcx + 8 + 2]
  mov [r8 + gls.ww], eax
  movzx eax, word [rcx + 8]
  mov [r8 + gls.wh], eax
  xor eax, eax
  cmp edx, 4
  jb .clip
  test dword [rcx + 12], 1 << 16
  jz .clip
  mov eax, [rcx]
  and eax, 63
  shl eax, 24
  or eax, 0x400
.clip:
  mov [r8 + gls.clip], eax
.out:
  ret

; ── matrices ─────────────────────────────────────────────────────────────────────────────────────
; Column-major float[16], clip = M v (IRIS GL's row-major matrices with row vectors are the same
; 16 words).  The commands change the stack the matrix mode names (u.lo 8B): a new matrix goes
; on the right, C = C x M, as IRIS GL's (and OpenGL's) multmatrix.

; top() -> rax: the matrix the commands change (the current stack's top)
top:
  mov rax, [gcur]
  mov ecx, [rax + gls.mcur]
  cmp ecx, 2
  je .tex
  cmp ecx, 3
  je .col
  test ecx, ecx
  jnz .proj
  mov ecx, [rax + gls.vsp]
  shl ecx, 6
  lea rax, [rax + gls.vs + rcx]
  ret
.proj:
  mov ecx, [rax + gls.psp]
  shl ecx, 6
  lea rax, [rax + gls.ps + rcx]
  ret
.tex:
  lea rax, [rax + gls.tm]
  ret
.col:
  mov ecx, [rax + gls.cmsp]
  shl ecx, 6
  lea rax, [rax + gls.cm + rcx]
  ret

; The readbacks of GL state (gfx/hle.asm; hle-irisgl.md's exp_getmat, CONFIRMED): hgl_curmat() ->
; rax: getmatrix's (u.hi 6E): the single matrix in MSINGLE, else the product P x V; hgl_vmat() ->
; rax: getvmatrix's (u.hi 6F): the modelview in any mode, the identity after mmode 0; 16 floats
; each, IRIS GL's row-major order.  Clobber rax, rcx, rdx, r8, r9, xmm0, xmm1
hgl_curmat:
  mov rax, [gcur]
  cmp dword [rax + gls.mmode], 0
  je vtop                                         ; (MSINGLE: the single matrix)
  sub rsp, 40
  call cur_mvp                                    ; (else the product, P x V)
  add rsp, 40
  lea rax, [mvp]
  ret
hgl_vmat:
  mov rax, [gcur]
  cmp dword [rax + gls.mmode], 0
  jne vtop
  lea rax, [ident]                                ; (MSINGLE: the identity)
  ret

; hgl_pmat() -> rax: getpmatrix's projection stack top; hgl_tmat() -> rax: gettmatrix's texture
; matrix (u.hi 70, 71).  Clobber rcx
hgl_pmat:
  mov rax, [gcur]
  mov ecx, [rax + gls.psp]
  shl ecx, 6
  lea rax, [rax + gls.ps + rcx]
  ret
hgl_tmat:
  mov rax, [gcur]
  lea rax, [rax + gls.tm]
  ret

; The three answers below are ge.u's own (CONFIRMED: the code of IRIX 6.5's GE_GETGPOS, GE_GETCPOS
; and GE_GETCOLOR, and what venice JIT answers with the microcode of IRIX 5.3, 6.2 and 6.5, 2026-12-17:
; docs/re-hle.md "Readbacks").
; hgl_gpos() -> rax: getgpos's 4 floats (u.hi 6C): the graphics position in clip coordinates, zeros
; until something sets one (gls.gpos's w is 1 then, gls.gobj's 0)
hgl_gpos:
  mov rcx, [gcur]
  lea rax, [rcx + gls.gpos]
  mov edx, [rax]
  or edx, [rax + 4]
  or edx, [rax + 8]
  or edx, [rcx + gls.gobj + 12]
  jnz .out
  lea rax, [gpos_0]
.out:
  ret

; hgl_cpos() -> rax: getcpos's 3 words (u.hi 6D): the raster position on the screen (the window's
; place and all), x and y less 15/32 and truncated, and its depth.  libgl's getcpos reads the first two
hgl_cpos:
  mov r8, [gcur]
  lea rdx, [cpos_w]
  xor ecx, ecx
.xy:
  mov eax, [r8 + gls.wx + rcx*4]
  add eax, [r8 + gls.rpx + rcx*4]
  vcvtsi2sd xmm0, xmm0, eax
  vcvtss2sd xmm1, xmm1, [r8 + gls.rpq + rcx*4]
  vaddsd xmm0, xmm0, xmm1
  vsubsd xmm0, xmm0, [d_cpos]
  vcvttsd2si eax, xmm0
  mov [rdx + rcx*4], eax
  inc ecx
  cmp ecx, 2
  jb .xy
  mov eax, [r8 + gls.rpq + 8]
  mov [rdx + 8], eax
  mov rax, rdx
  ret

; hgl_scrbox() -> rax: getscrbox's 4 floats (u.hi A1): left, right, bottom, top of the box the GEs
; clip to, in the window's pixels, inclusive: the screen mask (u.hi 2F) within the window and the
; screen.  Not the box of what was drawn: libgl's scrbox sends the RE nothing.  An inverted mask, an
; empty window or a box off the screen leaves nothing: the box is then the pixel past the screen's
; last to the one before it (W to W - 1, less the window's origin and 1 more for the last).
; (CONFIRMED: GE_GETSCRBOX and the routine that makes the box, IRIX 5.3's sub_FFEA8290 and 6.5.22's
; sub_FFEA1278.)  Keeps r8
hgl_scrbox:
  mov r8, [gcur]
  lea r9, [sbox_w]
  xor r10d, r10d                                  ; x, then y
.axis:
  movsxd rax, dword [r8 + gls.sc + r10*4]         ; the mask's first pixel and last
  movsxd rcx, dword [r8 + gls.sc + 8 + r10*4]
  cmp rax, rcx
  jg .none
  movsxd rdx, dword [r8 + gls.wx + r10*4]         ; on the screen: the first, and one past the last
  add rax, rdx
  lea rcx, [rcx + rdx + 1]
  cmp rax, rdx                                    ; within the window
  cmovl rax, rdx
  movsxd r11, dword [r8 + gls.ww + r10*4]
  test r11, r11
  jz .none
  add r11, rdx
  cmp rcx, r11
  cmovg rcx, r11
  mov r11d, [scr_w + r10*4]                       ; and within the screen
  test rax, rax
  jns .right
  test rcx, rcx
  jle .none
  xor eax, eax
.right:
  cmp rcx, r11
  jle .in
  cmp rax, r11
  jge .none
  mov rcx, r11
.in:
  sub rax, rdx
  sub rcx, rdx
  dec rcx
  vcvtsi2ss xmm0, xmm0, rax
  vmovss [r9 + r10*8], xmm0
  vcvtsi2ss xmm0, xmm0, rcx
  vmovss [r9 + r10*8 + 4], xmm0
  inc r10d
  cmp r10d, 2
  jb .axis
  mov rax, r9
  ret
.none:
  xor r10d, r10d
.n:
  mov eax, [scr_w + r10*4]
  sub eax, [r8 + gls.wx + r10*4]
  vcvtsi2ss xmm0, xmm0, eax
  vmovss [r9 + r10*8], xmm0
  sub eax, 2
  vcvtsi2ss xmm0, xmm0, eax
  vmovss [r9 + r10*8 + 4], xmm0
  inc r10d
  cmp r10d, 2
  jb .n
  mov rax, r9
  ret

; hgl_rdspan(u32 *words rcx, u32 *row rdx) -> eax the count that goes before the pixels: the row
; readpixels and readRGB read (u.hi 81, 82 {n, n - 1}; gfx/hle.asm h_rdpixels), row = {n, 1, x, y}:
; n pixels from the raster position to the right, its x and y truncated to the window's pixel; from
; the window's lower left pixel when the position is invalid, and the count is then 0, not n.  The
; position moves n right, valid or not, and is invalid once it is past the window's width, what its
; floor left counted: after a cmov2i and a read up to the right edge the next one's count is 0.
; (CONFIRMED: GE_READPIXELS and GE_READRGB, IRIX 5.3's sub_FFEB7CB0 and sub_FFEB7FC8, 6.2's and
; 6.5.22's alike)
hgl_rdspan:
  mov r8, [gcur]
  mov ecx, [rcx]
  mov [rdx], ecx                                  ; n pixels, 1 row
  mov dword [rdx + 4], 1
  vpxor xmm2, xmm2, xmm2
  xor eax, eax
  cmp dword [r8 + gls.rpv], 0
  je .at
  mov eax, ecx
  vmovq xmm2, [r8 + gls.rpx]                      ; x and y, and what their floor left
  vcvtdq2ps xmm2, xmm2
  vmovq xmm1, [r8 + gls.rpq]
  vaddps xmm2, xmm2, xmm1
  vcvttps2dq xmm2, xmm2
.at:
  vmovq [rdx + 8], xmm2
  movsxd r9, dword [r8 + gls.rpx]                 ; (it moves n, kept within +-RP_LIM)
  movsxd rcx, ecx
  add rcx, r9
  mov r9, RP_LIM
  cmp rcx, r9
  cmovg rcx, r9
  neg r9
  cmp rcx, r9
  cmovl rcx, r9
  mov [r8 + gls.rpx], ecx
  vcvtsi2ss xmm0, xmm0, ecx
  vaddss xmm0, xmm0, [r8 + gls.rpq]
  vcvtsi2ss xmm1, xmm1, dword [r8 + gls.ww]
  vucomiss xmm0, xmm1
  jbe .out
  mov dword [r8 + gls.rpv], 0
.out:
  ret

; hgl_getcolor() -> eax: getcolor's and gRGBcolor's answer (u.hi 6B).  Colour index: the index + 1/2,
; u.hi 50's largest at most, truncated.  RGB: 0xAABBGGRR, each min(c, 1) x 255 + 1/2 truncated (a
; colour below 0 isn't clamped: its sign goes into the bytes above)
hgl_getcolor:
  mov r8, [gcur]
  cmp dword [r8 + gls.rgb], 0
  jne .rgb
  mov eax, [r8 + gls.cimax]
  test eax, eax
  jnz .max
  mov eax, 0x457ff000                             ; (4095.0 before any u.hi 50)
.max:
  vmovd xmm1, eax
  vmovss xmm0, [r8 + gls.cidx]
  vaddss xmm0, xmm0, [f_half]
  vminss xmm0, xmm0, xmm1
  vcvttss2si eax, xmm0
  ret
.rgb:
  xor eax, eax
  mov ecx, 3
.c:
  vcvtss2sd xmm0, xmm0, [r8 + gls.col + rcx*4]
  vminsd xmm0, xmm0, [d_one]
  vmulsd xmm0, xmm0, [d_c255]
  vaddsd xmm0, xmm0, [d_half]
  vcvttsd2si edx, xmm0
  shl eax, 8                                      ; (a byte's carry into the ones above: or)
  or eax, edx
  dec ecx
  jns .c
  ret

; mulc(rax = C, rdx = M): C = C x M (xmm0, xmm1: xmm6-xmm15 are the caller's, Win64)
mulc:
  COPYD mtmp, rax, 16                             ; C kept while it is rewritten
  xor ecx, ecx
.col:
  MV 4, xmm0, xmm1, rdx + rcx, mtmp
  vmovups [rax + rcx], xmm0
  add ecx, 16
  cmp ecx, 64
  jb .col
  ret

; u.lo 6B (16 words): loadmatrix; the viewing matrix's normal matrix becomes its inverse transpose
hgl_loadmatrix:
  push rbx
  sub rsp, 32
  cmp edx, 16
  jb .out
  mov rbx, rcx
  call top
  COPYD rax, rbx, 16
  mov rax, [gcur]
  cmp dword [rax + gls.mcur], 0
  jne .out
  mov rdx, rbx
  call invt3
  call ntop
  COPYD rax, it3, 12
.out:
  add rsp, 32
  pop rbx
  ret

; u.lo 6C (16 words): multmatrix; the viewing matrix's normal matrix the inverse transpose of the
; product's upper 3 x 3 (not N times the new matrix's: a projective matrix mixes the translation
; before it into the 3 x 3; buttonfly's flattening matrix, below)
hgl_multmatrix:
  push rbx
  sub rsp, 32
  cmp edx, 16
  jb .out
  mov rbx, rcx
  call top
  mov rdx, rbx
  call mulc
  mov rax, [gcur]
  cmp dword [rax + gls.mcur], 0
  jne .out
  call vtop
  mov rdx, rax
  call invt3
  call ntop
  COPYD rax, it3, 12
.out:
  add rsp, 32
  pop rbx
  ret

; u.lo 8B (1 word): mmode: MSINGLE 0, MPROJECTION 1, MVIEWING 2, MTEXTURE 3 (glconsts.h); OpenGL's
; MODELVIEW 0x1700, PROJECTION 0x1701, TEXTURE 0x1702 (GUESS: the same command, the enum as the
; API's).  IRIX 6.2's libGLcore sends glMatrixMode's as IRIS GL's numbers, and GL_COLOR
; (SGI_color_matrix) as 4: the colour matrix (mcur 3), which ge.u's GE_MATRIXMODE (6.2's
; sub_FFEA8928; the 6.2 addresses here and at hgl_push, cm_reset and hgl_gltgget are the 6.2 CD's
; ge.u's, build/ip17/ida62/ge62.lst) keeps apart, its GL_MATRIX_MODE from a table at 0xFFF12534 {-,
; PROJECTION, MODELVIEW, TEXTURE, COLOR}, and its load (sub_FFEA8430) puts in a matrix of its own
; (0x3170: CONFIRMED from their code and by injection, probe cmat1).  Switching into or out of
; MSINGLE makes every matrix the identity, the colour matrix kept (6.2's sub_FFEA87D0); between the
; others they are kept (hle-irisgl.md "u.lo 8B", CONFIRMED)
hgl_mmode:
  sub rsp, 40
  test edx, edx
  jz .out
  mov eax, [rcx]
  mov r8, [gcur]
  xor edx, edx                                    ; the matrix: projection for 1 and 0x1701,
  cmp eax, 1                                      ; the texture matrix for 3 and 0x1702, the
  je .proj                                        ; colour matrix for 4
  cmp eax, 0x1701
  je .proj
  cmp eax, 3
  je .tex
  cmp eax, 0x1702
  je .tex
  cmp eax, 4
  je .col
  jmp .set
.proj:
  mov edx, 1
  jmp .set
.col:
  mov edx, 3
  jmp .set
.tex:
  mov edx, 2
.set:
  mov [r8 + gls.mcur], edx
  xor edx, edx                                    ; single (0): no projection
  test eax, eax
  setnz dl
  cmp edx, [r8 + gls.mmode]
  je .out
  mov [r8 + gls.mmode], edx
  call mat_reset
.out:
  add rsp, 40
  ret

; u.lo 8C (3 floats): translate: column 3 += x col0 + y col1 + z col2
hgl_translate:
  cmp edx, 3
  jb .out
  mov r8, rcx
  call top
  MV 3, xmm0, xmm1, r8, rax
  vaddps xmm0, xmm0, [rax + 48]
  vmovups [rax + 48], xmm0
.out:
  ret

; u.lo 8D (3 floats): scale: the first three columns scaled.  The viewing matrix's normal matrix N
; too, its columns over the factors (the inverse transpose): OpenGL's always (GL's rule, kept by the
; HLE: hle-opengl.md "Normals"); IRIS GL's as ge.u's GE_SCALE (0xFFE7005C) does it, which leaves N
; when the scale is uniform and positive (ctx + 0x6BC0 is 0 in IRIS GL's contexts) or when the
; factors' bit patterns share no bit below the sign ((sx & sy & sz) << 1 == 0: meant for a zero
; factor, but scale(2, 1, 1) too).  igl's nmode test (gt5, 6.2): scale(0.5, 1.6, 1.0) changes N,
; and its dome is lit as a stripe (light_block renormalises N's non-uniform scale)
hgl_scale:
  cmp edx, 3
  jb .out
  mov r8, rcx
  call top
  vbroadcastss xmm0, [r8]
  vmulps xmm0, xmm0, [rax]
  vmovups [rax], xmm0
  vbroadcastss xmm0, [r8 + 4]
  vmulps xmm0, xmm0, [rax + 16]
  vmovups [rax + 16], xmm0
  vbroadcastss xmm0, [r8 + 8]
  vmulps xmm0, xmm0, [rax + 32]
  vmovups [rax + 32], xmm0
  mov r9, [gcur]
  cmp dword [r9 + gls.mcur], 0                    ; (N goes with the viewing matrix)
  jne .out
  cmp dword [r9 + gls.ogl], 0
  jne .nz
  mov eax, [r8]                                   ; IRIS GL: the factors' common bits
  and eax, [r8 + 4]
  and eax, [r8 + 8]
  add eax, eax
  jz .out
  vmovss xmm0, [r8]                               ; a uniform, positive scale
  vucomiss xmm0, [r8 + 4]
  jne .nz
  vucomiss xmm0, [r8 + 8]
  jne .nz
  vxorps xmm1, xmm1, xmm1
  vucomiss xmm0, xmm1
  ja .out
.nz:
  vxorps xmm1, xmm1, xmm1
  vucomiss xmm1, [r8]                             ; (a zero factor: left as it is)
  je .out
  vucomiss xmm1, [r8 + 4]
  je .out
  vucomiss xmm1, [r8 + 8]
  je .out
  call ntop
  vmovss xmm0, [f_one]
  vdivss xmm0, xmm0, [r8]
  vbroadcastss xmm0, xmm0
  vmulps xmm0, xmm0, [rax]
  vmovups [rax], xmm0
  vmovss xmm0, [f_one]
  vdivss xmm0, xmm0, [r8 + 4]
  vbroadcastss xmm0, xmm0
  vmulps xmm0, xmm0, [rax + 16]
  vmovups [rax + 16], xmm0
  vmovss xmm0, [f_one]
  vdivss xmm0, xmm0, [r8 + 8]
  vbroadcastss xmm0, xmm0
  vmulps xmm0, xmm0, [rax + 32]
  vmovups [rax + 32], xmm0
.out:
  ret

; u.lo 8E / 8F (1 word): push / pop the current stack (a full stack, or the bottom one: nothing).
; IRIX 6.2's colour matrix (mcur 3) has two levels, as ge.u's (GE_PUSHMATRIX sub_FFEA7888 keeps
; its depth at ctx + 0x22F0, the one below from ctx + 0x2300), and a push onto both or a pop of the
; last is an error as well: GL_STACK_OVERFLOW (0x503) / GL_STACK_UNDERFLOW (0x504), kept as u.lo
; AD's (CONFIRMED by injection, probe cmat1, through 6.2's GE_PUSHMATRIX and GE_POPMATRIX,
; sub_FFEA7B70).  The texture matrix: none here (6.2's ge.u keeps two levels: not modelled)
hgl_push:
  mov r8, [gcur]
  cmp dword [r8 + gls.mcur], 2
  je .out
  cmp dword [r8 + gls.mcur], 3
  je .cm
  lea r9, [r8 + gls.vsp]
  cmp dword [r8 + gls.mcur], 0
  je .s
  lea r9, [r8 + gls.psp]
.s:
  cmp dword [r9], MSTACK - 1
  jae .out
  call top
  COPYD rax + 64, rax, 16
  cmp dword [r8 + gls.mcur], 0                    ; (the viewing stack: its normal matrix too)
  jne .np
  mov ecx, [r8 + gls.vsp]
  imul ecx, ecx, 48
  lea rax, [r8 + gls.ns + rcx]
  COPYD rax + 48, rax, 12
.np:
  inc dword [r9]
.out:
  ret
.cm:                                              ; the colour matrix's
  mov edx, 0x503
  cmp dword [r8 + gls.cmsp], 0
  jne cm_err
  COPYD r8 + gls.cm + 64, r8 + gls.cm, 16
  mov dword [r8 + gls.cmsp], 1
  ret

hgl_pop:
  mov r8, [gcur]
  cmp dword [r8 + gls.mcur], 2
  je .out
  cmp dword [r8 + gls.mcur], 3
  je .cm
  lea r9, [r8 + gls.vsp]
  cmp dword [r8 + gls.mcur], 0
  je .s
  lea r9, [r8 + gls.psp]
.s:
  cmp dword [r9], 0
  je .out
  dec dword [r9]
.out:
  ret
.cm:
  mov edx, 0x504
  cmp dword [r8 + gls.cmsp], 0
  je cm_err
  mov dword [r8 + gls.cmsp], 0
  ret

; cm_err(r8 = the state, edx = the error): the colour matrix stack's error, kept as u.lo AD's
; (hgl_glerrrec: the first since glGetError asked)
cm_err:
  cmp dword [r8 + gls.glerr], 0
  jne .out
  mov [r8 + gls.glerr], edx
.out:
  ret

; cm_reset(): the current bank's colour matrix the identity, its stack empty (6.2's ge.u at a
; context's set-up, sub_FFEA89F0: 0x3170 loaded with the identity, ctx + 0x22F0 = 0)
cm_reset:
  mov rax, [gcur]
  COPYD rax + gls.cm, ident, 16
  mov dword [rax + gls.cmsp], 0
  ret

; rot(float degrees in [rcx], axis edx: 0 x, 1 y, 2 z): C = C x R, R about the axis
; (right-handed, counter-clockwise looking down the axis: hle-irisgl.md, CONFIRMED); the viewing
; matrix's normal matrix the same (a rotation is its own inverse transpose)
rot:
  push rbx
  sub rsp, 32
  mov r8, rcx
  mov ebx, edx
  fld dword [r8]                                  ; sin and cos of the angle
  fmul qword [d_rad]
  fsincos
  fstp dword [rsp + 24]                           ; cos
  fstp dword [rsp + 28]                           ; sin
  call top
  call .mix
  mov rax, [gcur]
  cmp dword [rax + gls.mcur], 0
  jne .out
  call ntop
  call .mix
.out:
  add rsp, 32
  pop rbx
  ret
; .mix(rax = the columns): the two the axis mixes (x: 1, 2; y: 2, 0; z: 0, 1): a' = a c + b s,
; b' = b c - a s
.mix:
  lea rcx, [rax + 16]                             ; (x)
  lea rdx, [rax + 32]
  cmp ebx, 1
  jne .ny
  lea rcx, [rax + 32]                             ; y
  mov rdx, rax
  jmp .go
.ny:
  cmp ebx, 2
  jne .go
  mov rcx, rax                                    ; z
  lea rdx, [rax + 16]
.go:
  vbroadcastss xmm2, [rsp + 8 + 24]               ; c, s (the caller's frame: past this call's
  vbroadcastss xmm3, [rsp + 8 + 28]               ; return address)
  vmovups xmm0, [rcx]                             ; a
  vmovups xmm1, [rdx]                             ; b
  vmulps xmm4, xmm0, xmm2
  vmulps xmm5, xmm1, xmm3
  vaddps xmm4, xmm4, xmm5                         ; a c + b s
  vmulps xmm5, xmm1, xmm2
  vmulps xmm0, xmm0, xmm3
  vsubps xmm5, xmm5, xmm0                         ; b c - a s
  vmovups [rcx], xmm4
  vmovups [rdx], xmm5
  ret

; u.hi 27 / 28 / 29 (1 float, degrees): rotate about x / y / z
hgl_rotx:
  test edx, edx
  jz .out
  xor edx, edx
  jmp rot
.out:
  ret
hgl_roty:
  test edx, edx
  jz .out
  mov edx, 1
  jmp rot
.out:
  ret
hgl_rotz:
  test edx, edx
  jz .out
  mov edx, 2
  jmp rot
.out:
  ret

; ── normals and lighting (hle-irisgl.md "Normals", "Lighting") ─────────────────────────────────
; The normal matrix N (3 columns of 4 floats) goes with the viewing / single stack: loadmatrix and
; multmatrix make it the inverse transpose of the modelview's upper 3 x 3, the rotations multiply
; it by their own, scale and translate leave it alone (CONFIRMED by injection: ideas1 lights tubes
; drawn under scale(0.1) with unit normals).  That multmatrix takes the product's 3 x 3 is
; INFERRED from click6: buttonfly draws its buttons under a projective multmatrix (55236: w' = -z,
; between translates) that flattens them onto z = 0.125, whose product has the 3 x 3 diag(1.125,
; 1.125, -0.125); the GEs' lit bevels match that matrix's inverse transpose to three places, and
; not N times the new matrix's (a uniform scale).  (These routines use xmm0-xmm5 only:
; xmm6-xmm15 are the caller's, Win64.)

; ntop() -> rax: the normal matrix at the viewing stack's top
ntop:
  mov rax, [gcur]
  mov ecx, [rax + gls.vsp]
  imul ecx, ecx, 48
  lea rax, [rax + gls.ns + rcx]
  ret

; vtop() -> rax: the viewing / single stack's top
vtop:
  mov rax, [gcur]
  mov ecx, [rax + gls.vsp]
  shl ecx, 6
  lea rax, [rax + gls.vs + rcx]
  ret

; cross(xmm0 = a, xmm1 = b) -> xmm2 = a x b (lane 3: 0); xmm3, xmm4 clobbered
cross:
  vshufps xmm2, xmm0, xmm0, 11001001b             ; a.yzx
  vshufps xmm3, xmm1, xmm1, 11010010b             ; b.zxy
  vmulps xmm2, xmm2, xmm3
  vshufps xmm3, xmm0, xmm0, 11010010b             ; a.zxy
  vshufps xmm4, xmm1, xmm1, 11001001b             ; b.yzx
  vmulps xmm3, xmm3, xmm4
  vsubps xmm2, xmm2, xmm3
  ret

; invt3(rdx = a column-major 4 x 4): it3 = the columns of its upper 3 x 3's inverse transpose:
; (b x c, c x a, a x b) / det for columns a, b, c; a singular one gives the identity
invt3:
  vxorps xmm5, xmm5, xmm5
  vblendps xmm0, xmm5, [rdx], 0111b               ; a, b, c with lane 3 = 0
  vmovaps [it_a], xmm0
  vblendps xmm0, xmm5, [rdx + 16], 0111b
  vmovaps [it_b], xmm0
  vblendps xmm0, xmm5, [rdx + 32], 0111b
  vmovaps [it_c], xmm0
  vmovaps xmm0, [it_b]
  vmovaps xmm1, [it_c]
  call cross
  vmovaps [it3], xmm2                             ; b x c
  vmovaps xmm0, [it_c]
  vmovaps xmm1, [it_a]
  call cross
  vmovaps [it3 + 16], xmm2                        ; c x a
  vmovaps xmm0, [it_a]
  vmovaps xmm1, [it_b]
  call cross
  vmovaps [it3 + 32], xmm2                        ; a x b
  vmovaps xmm0, [it_a]
  vdpps xmm0, xmm0, [it3], 01110001b              ; det = a . (b x c)
  vandps xmm1, xmm0, [abs_mask]
  vucomiss xmm1, [f_tiny]
  jb .singular
  vbroadcastss xmm0, xmm0
  vmovaps xmm1, [it3]
  vdivps xmm1, xmm1, xmm0
  vmovaps [it3], xmm1
  vmovaps xmm1, [it3 + 16]
  vdivps xmm1, xmm1, xmm0
  vmovaps [it3 + 16], xmm1
  vmovaps xmm1, [it3 + 32]
  vdivps xmm1, xmm1, xmm0
  vmovaps [it3 + 32], xmm1
  ret
.singular:
  COPYD it3, ident, 12
  ret

; u.lo 19 (3 floats): n3f: the current normal
hgl_n3f:
  cmp edx, 3
  jb .out
  mov r8, [gcur]
  LDV 3, F, r8 + gls.nrm                          ; (word 3 as it was)
  vmovups [r8 + gls.nrm], xmm0
  mov dword [r8 + gls.cbit], 0
.out:
  ret

; u.lo 6F / 7A / 7B (3 words): glNormal3i / 3s / 3b, libGLcore's integers sign-extended: c / (2^31
; - 1), c / 32767, c / 127, the conversions the CP's own handlers make (hle-opengl.md "Normals";
; GL's (2c + 1) / (2^b - 1) is within 1 / 255 of them), into the current normal as n3f's
hgl_n3i:
  vbroadcastss xmm1, [glcx_k + 8]
  jmp n3cv
hgl_n3s:
  vbroadcastss xmm1, [glcx_k + 24]
  jmp n3cv
hgl_n3b:
  vbroadcastss xmm1, [glcx_k]
n3cv:
  cmp edx, 3
  jb .out
  mov r8, [gcur]
  LDV 3, I, r8 + gls.nrm, xmm1                    ; (word 3 as it was)
  vmovups [r8 + gls.nrm], xmm0
  mov dword [r8 + gls.cbit], 0
.out:
  ret

; u.lo 31 (2 floats): t2f: the current texture coordinate (kept for the textures to come), r 0,
; q 1 (GL's glTexCoord2f; IRIS GL has no q)
TCH hgl_t2f, 2, F
hgl_t2f_r:                                        ; (hle_run's: hgl_run)
  mov r8, [gcur]
  vmovq xmm0, xmm5
  vorps xmm0, xmm0, [f4_0001]
  vmovups [r8 + gls.tc], xmm0
  ret

; u.lo 2C (3 floats): t3f (IRIS GL), glTexCoord3f: s, t and r, which the texture matrix takes like
; the others (the vertex: q 1).  recc2's projtex sends 5,180 of them (the sweep of 2026-11-29;
; SGI's cp_t3f); until then they weren't carried out, and its vertices kept older coordinates
TCH hgl_t3f, 3, F

; u.lo 27 (4 floats) / 29 (4 ints): glTexCoord4f / 4i: s, t, r and q (the integers as they are), q
; through the texture matrix like the others and divided out a pixel at a time (vertex)
TCH hgl_t4f, 4, F
TCH hgl_t4i, 4, I

; u.lo 36 (1 float): glTexCoord1f: s; t and r 0, q 1
TCH hgl_t1f, 1, F

; u.lo 33 (2 ints) and 38 (1 int): glTexCoord2i, glTexCoord1i: as t2f and t1f, the integers taken
; as they are (GL converts texture coordinates directly, not normalised)
TCH hgl_t2i, 2, I
TCH hgl_t1i, 1, I

; IRIS GL's other forms, as they are too: t3i (u.lo 2E); shorts t2s, t3s, t4s (34, 2F, 2A; 35, 30, 2B
; from a low half); doubles t2d, t3d, t4d (32, 2D, 28)
TCH hgl_t3i, 3, I
TCH hgl_t2s, 2, S
TCH hgl_t2sl, 2, T
TCH hgl_t3s, 3, S
TCH hgl_t3sl, 3, T
TCH hgl_t4s, 4, S
TCH hgl_t4sl, 4, T
TCH hgl_t2d, 2, D
TCH hgl_t3d, 3, D
TCH hgl_t4d, 4, D

; u.lo 26 (7 words): SGI's cp_nv6f: a normal (words 0-2) and a vertex (words 4-6) in one command,
; word 3 a constant (0x0F16BE68 in every one of td_sf's 529,232: a libgl address, GUESS).  Which
; triple is which: INFERRED from td_sf, where the first is always unit length and the second not
; (an ellipsoid's normals and points)
hgl_nv:
  push rbx
  sub rsp, 32
  cmp edx, 7
  jb .out
  mov rbx, rcx
  mov edx, 3
  call hgl_n3f
  lea rcx, [rbx + 16]
  mov edx, 3
  call hgl_v3f
.out:
  add rsp, 32
  pop rbx
  ret
hgl_nv_r:                                         ; (hle_run's: hgl_run)
  mov r8, [gcur]
  vblendps xmm0, xmm5, [r8 + gls.nrm], 1000b      ; (word 3 as it was)
  vmovups [r8 + gls.nrm], xmm0
  mov dword [r8 + gls.cbit], 0
  vextractf128 xmm5, ymm5, 1
  jmp hgl_v3f_r

; u.lo 25 (7 words): libgl's display-list player's other merge (gl_n_c3f; hle-irisgl.md "u.lo 25 /
; 26"): a colour (words 0-2, as c3f) and a vertex (words 4-6, as v3f) in one command, word 3 the v3f
; record's header (junk).  powerflip's backgrounds draw their gradient quads with it (rec8: the SGI
; Logo's purple, black at the top)
hgl_cv:
  push rbx
  sub rsp, 32
  cmp edx, 7
  jb .out
  mov rbx, rcx
  mov edx, 3
  call hgl_c3f
  lea rcx, [rbx + 16]
  mov edx, 3
  call hgl_v3f
.out:
  add rsp, 32
  pop rbx
  ret
hgl_cv_r:                                         ; (hle_run's: hgl_run)
  mov r8, [gcur]
  vblendps xmm0, xmm5, [f4_0001], 1000b
  vmovups [r8 + gls.col], xmm0
  mov dword [r8 + gls.cbit], 1
  sub rsp, 40
  call lmc_put                                    ; (keeps xmm5)
  add rsp, 40
  vextractf128 xmm5, ymm5, 1
  jmp hgl_v3f_r

; u.hi 32 (1 float): lighting 1.0 on, 0.0 off
SETF hgl_lighting, gls.lit, FNZ

; u.hi 24 (1 word): nmode: 1 renormalises every normal
SETF hgl_nmode, gls.nmode, NZ

; u.lo 4D (1 word): lmcolor: COLOR 0, EMISSION 1, AMBIENT 2, DIFFUSE 3, SPECULAR 4, AD 5, NULL 6
hgl_lmcolor:
  test edx, edx
  jz .out
  mov r8, [gcur]
  mov eax, [rcx]
  mov [r8 + gls.lmc], eax
  jmp lmc_put
.out:
  ret

; lmc_put(): lmcolor's (IRIS GL) or COLOR_MATERIAL's (OpenGL) colour into the material: under
; EMISSION 1, AMBIENT 2, DIFFUSE 3, SPECULAR 4 or AD 5 the current colour replaces that material
; colour (AD ambient and diffuse; DIFFUSE and AD the alpha too), and stays there when the mode goes
; back to COLOR: at each colour command, at lmcolor and after a material is sent (hle-irisgl.md
; "The equation", CONFIRMED; shad sets its knot's specular and diffuse colours so).  IRIS GL's front
; material; OpenGL's front and back (GL keeps COLOR_MATERIAL's colour too; both faces: GUESS).
; Clobbers rax, r8, r9, xmm0
lmc_put:
  mov r8, [gcur]
  mov eax, [r8 + gls.lmc]
  cmp eax, 1
  jb .out
  cmp eax, 5
  ja .out
  vmovups xmm0, [r8 + gls.col]
  lea r9, [r8 + gls.mat]
  cmp dword [r8 + gls.ogl], 0                     ; (IRIS GL: the front material; OpenGL: the faces
  je .front                                       ; glColorMaterial names)
  cmp dword [r8 + gls.glcmface], 0x405
  je .back
.front:
  call .one
  cmp dword [r8 + gls.ogl], 0
  je .out
  cmp dword [r8 + gls.glcmface], 0x408
  jne .out
.back:
  lea r9, [r8 + gls.bmat]
  call .one
.out:
  ret
.one:                                             ; (r9: a material, eax: the mode)
  cmp eax, 1
  jne .n1
  vmovss [r9 + 0*4], xmm0                         ; emission
  vextractps [r9 + 1*4], xmm0, 1
  vextractps [r9 + 2*4], xmm0, 2
  ret
.n1:
  cmp eax, 4
  jne .n4
  vmovss [r9 + 10*4], xmm0                        ; specular
  vextractps [r9 + 11*4], xmm0, 1
  vextractps [r9 + 12*4], xmm0, 2
  ret
.n4:
  cmp eax, 3
  je .dif
  vmovss [r9 + 3*4], xmm0                         ; ambient (AMBIENT, AD)
  vextractps [r9 + 4*4], xmm0, 1
  vextractps [r9 + 5*4], xmm0, 2
  cmp eax, 5
  jne .r
.dif:
  vmovss [r9 + 6*4], xmm0                         ; diffuse and its alpha (DIFFUSE, AD)
  vextractps [r9 + 7*4], xmm0, 1
  vextractps [r9 + 8*4], xmm0, 2
  vextractps [r9 + 9*4], xmm0, 3
.r:
  ret

; u.lo 4B / 4C (18 words): the front / back material (emission 3, ambient 3, diffuse 3, alpha,
; specular 3, -, shininess, colour indexes 3); u.hi 33: the back material unbound.  The front
; one's exponent builds the GEs' specular table (1-128), and an RGB one (GE_RGB_MATERIAL) makes
; their one-light path's scale again, a colour-index one (GE_CI_MATERIAL) not (gl.vert lit_ci)
hgl_material:
  cmp edx, 18
  jb .out
  mov r9d, gls.mat
  call material
  mov r8, [gcur]
  call mat_sn
  test eax, eax
  jz .t
  mov [r8 + gls.tsn], eax
.t:
  cmp dword [r8 + gls.rgb], 0
  je .out
  mov [r8 + gls.spn], eax
.out:
  ret

; mat_sn(r8 = the state) -> eax: the front material's exponent as the GEs take it: its word 14
; truncated, 0-128 (sub_FFE9AAE0's ftrunc, sub_FFE9A370's clamps)
mat_sn:
  vcvttss2si eax, [r8 + gls.mat + 14*4]
  test eax, eax
  jns .p
  xor eax, eax
.p:
  cmp eax, 128
  jbe .out
  mov eax, 128
.out:
  ret

; sn_note(): the GEs' one-light specular scale made again from the front material, as GE_LIGHT,
; GE_UNBIND_LIGHT and GE_LMODEL make it (sub_FFE9C380's sub_FFE9B828).  Clobbers rax, r8
sn_note:
  mov r8, [gcur]
  call mat_sn
  mov [r8 + gls.spn], eax
  ret
hgl_backmaterial:
  mov r8, [gcur]
  mov dword [r8 + gls.bmon], 1
  mov r9d, gls.bmat
material:
  cmp edx, 18
  jb .out
  add r9, [gcur]
  COPYD r9, rcx, 18
  jmp lmc_put                                     ; (lmcolor's colour kept over it)
.out:
  ret
hgl_unbindback:
  mov r8, [gcur]
  mov dword [r8 + gls.bmon], 0
  ret

; u.hi 36 (8 words): the lighting model: ambient 3, local viewer, two-sided, k0, k1, k2
hgl_lmodel:
  cmp edx, 8
  jb .out
  mov r8, [gcur]
  COPYD r8 + gls.lmodel, rcx, 8
  jmp sn_note
.out:
  ret

; u.hi 35 (1 word): light n unbound
hgl_unbindlight:
  test edx, edx
  jz .out
  mov r8, [gcur]
  mov ecx, [rcx]
  and ecx, 7
  mov eax, 1
  shl eax, cl
  not eax
  and [r8 + gls.lmask], eax
  jmp sn_note
.out:
  ret

; u.hi 34 (17 words): bind or redefine light n (word 0): ambient 1-3 and colour 4-6 (word 16 bit
; 0), position 7-10 (bit 1), spot exponent and spread in degrees 11-12 (bit 3), spot direction
; 13-15 (bit 2).  The position and direction are taken into eye space by the modelview current now
; (CONFIRMED by injection).  Kept as the shader reads it: ambient 3, colour 3, position 4,
; exponent, cos(spread) (-2 for a spread of 180 or more: no spot unless the exponent is 1 or more,
; gl.vert), direction 3, one unused.  Each one makes the GEs' one-light specular scale again
; (sn_note), as u.hi 35 and 36 do
hgl_light:
  push rbx
  push rsi
  sub rsp, 40
  cmp edx, 17
  jb .short
  mov rsi, rcx
  mov r8, [gcur]
  mov ecx, [rsi]
  and ecx, 7
  mov eax, 1
  shl eax, cl
  or [r8 + gls.lmask], eax
  imul ecx, ecx, LT_WORDS * 4
  lea rbx, [r8 + gls.lights + rcx]                ; the light's words
  mov eax, [rsi + 64]                             ; the fields
  mov [rsp + 32], eax
  test eax, 1
  jz .np
  COPYD rbx, rsi + 4, 6                           ; ambient, colour
.np:
  call vtop                                       ; rax: the modelview
  test dword [rsp + 32], 2
  jz .nd
  MV 3, xmm0, xmm1, rsi + 28, rax                 ; the position: M p; a direction (w = 0) by
                                                  ; M's 3 x 3 and still a direction: buttonfly
                                                  ; binds its light (-1.5, 2, 0.4, 0) under a
                                                  ; projective matrix (click6 55238, w' = -z),
                                                  ; and the GEs light its bevels from the
                                                  ; direction (-1.6875, 2.25, -0.05), not from
                                                  ; the point M p would make (INFERRED from
                                                  ; their colours; a positional light under a
  test dword [rsi + 40], 0x7fffffff               ; projective matrix: GUESS, M p)
  jz .dir
  vbroadcastss xmm1, [rsi + 40]
  vmulps xmm1, xmm1, [rax + 48]
  vaddps xmm0, xmm0, xmm1
  jmp .pos
.dir:
  vxorps xmm1, xmm1, xmm1
  vblendps xmm0, xmm0, xmm1, 1000b                ; (w = 0)
.pos:
  vmovups [rbx + 24], xmm0
.nd:
  test dword [rsp + 32], 4
  jz .ns
  MV 3, xmm0, xmm1, rsi + 52, rax                 ; the direction: M's 3 x 3 d (words 12-14;
                                                  ; lane 3 lands in the unused word 15)
  vmovups [rbx + 48], xmm0
.ns:
  test dword [rsp + 32], 8
  jz .out
  mov eax, [rsi + 44]                             ; the exponent
  mov [rbx + 40], eax
  vmovss xmm0, [rsi + 48]                         ; the spread: its cosine, or -2 for 180 and over
  vucomiss xmm0, [f_180]
  jae .nospot
  vcvtss2sd xmm0, xmm0, xmm0
  vmulsd xmm0, xmm0, [d_rad]
  vmovsd [rsp + 24], xmm0
  fld qword [rsp + 24]
  fcos
  fstp dword [rbx + 44]
  jmp .out
.nospot:
  mov dword [rbx + 44], 0xc0000000                ; (-2.0)
.out:
  call sn_note                                    ; (sub_FFE9D0B0's sub_FFE9C380)
.short:
  add rsp, 40
  pop rsi
  pop rbx
  ret

; light_block(rsi = the record, edi = the word it starts at) -> eax = its words: the modelview,
; the normal matrix (its uniform scale taken out, or 1 to renormalise), lmcolor, the model, the
; front and back materials (the front for the back when none is bound), the bound lights; and the
; record's [25] / [26]
light_block:
  push rbx
  push r12
  push r13
  sub rsp, 32
  mov rbx, [gcur]
  lea r12, [rsi + rdi*4]                          ; the block
  call vtop
  COPYD r12, rax, 16                              ; the modelview
  call ntop                                       ; the normal matrix: a uniform scale of a
  vmovups xmm0, [rax]                             ; rotation has its scale taken out; anything
  vmovaps [it_a], xmm0                            ; else (or nmode 1) renormalises
  vmovups xmm0, [rax + 16]
  vmovaps [it_b], xmm0
  vmovups xmm0, [rax + 32]
  vmovaps [it_c], xmm0
  mov r13d, 1                                     ; (1: renormalise)
  cmp dword [rbx + gls.ogl], 0                    ; OpenGL: N as it is (GL's inverse transpose),
  je .igl                                         ; renormalised only under GL_NORMALIZE
  xor r13d, r13d                                  ; (hle-opengl.md "Normals")
  jmp .norm
.igl:
  vmovaps xmm0, [it_a]
  vdpps xmm5, xmm0, xmm0, 01110001b               ; |a|^2
  vmulss xmm4, xmm5, [f_eps]                      ; the tolerance: 1e-3 |a|^2
  vmovaps xmm1, [it_b]
  vdpps xmm2, xmm1, xmm1, 01110001b               ; |b|^2 - |a|^2
  vsubss xmm2, xmm2, xmm5
  vandps xmm2, xmm2, [abs_mask]
  vucomiss xmm2, xmm4
  ja .norm
  vmovaps xmm1, [it_c]
  vdpps xmm2, xmm1, xmm1, 01110001b               ; |c|^2 - |a|^2
  vsubss xmm2, xmm2, xmm5
  vandps xmm2, xmm2, [abs_mask]
  vucomiss xmm2, xmm4
  ja .norm
  vdpps xmm2, xmm0, [it_b], 01110001b             ; a.b, a.c, b.c
  vandps xmm2, xmm2, [abs_mask]
  vucomiss xmm2, xmm4
  ja .norm
  vdpps xmm2, xmm0, [it_c], 01110001b
  vandps xmm2, xmm2, [abs_mask]
  vucomiss xmm2, xmm4
  ja .norm
  vmovaps xmm1, [it_b]
  vdpps xmm2, xmm1, [it_c], 01110001b
  vandps xmm2, xmm2, [abs_mask]
  vucomiss xmm2, xmm4
  ja .norm
  vucomiss xmm5, [f_tiny]
  jbe .norm
  xor r13d, r13d                                  ; uniform: divided by its scale
  vsqrtss xmm5, xmm5, xmm5
  vbroadcastss xmm5, xmm5
  vmovaps xmm0, [it_a]
  vdivps xmm0, xmm0, xmm5
  vmovaps [it_a], xmm0
  vmovaps xmm0, [it_b]
  vdivps xmm0, xmm0, xmm5
  vmovaps [it_b], xmm0
  vmovaps xmm0, [it_c]
  vdivps xmm0, xmm0, xmm5
  vmovaps [it_c], xmm0
.norm:
  cmp dword [rbx + gls.nmode], 0
  je .nm
  mov r13d, 1
.nm:
  vmovaps xmm0, [it_a]
  vmovups [r12 + 64], xmm0
  vmovaps xmm0, [it_b]
  vmovups [r12 + 80], xmm0
  vmovaps xmm0, [it_c]
  vmovups [r12 + 96], xmm0
  vcvtsi2ss xmm0, xmm0, r13d
  vmovss [r12 + 28*4], xmm0                       ; renormalise (1.0) or not
  movzx eax, byte [rbx + gls.lmc]                 ; lmcolor's mode; bit 8 OpenGL's rules, bits 9 /
  cmp dword [rbx + gls.ogl], 0                    ; 10 the faces it applies to (gl.vert): IRIS GL
  jne .lmo                                        ; both, OpenGL glColorMaterial's; IRIS GL's
  or eax, 0x600                                   ; specular exponents, the GEs' table's in bits
  mov ecx, [rbx + gls.tsn]                        ; 19:12 and their one-light scale's in 27:20
  shl ecx, 12                                     ; (gl.vert lit_ci)
  or eax, ecx
  mov ecx, [rbx + gls.spn]
  shl ecx, 20
  or eax, ecx
  jmp .lmc
.lmo:
  or eax, 0x100
  mov ecx, [rbx + gls.gtab]                       ; OpenGL's specular tables built, the front's
  shl ecx, 12                                     ; in bit 12, the back's in 13 (gl.vert lit,
  or eax, ecx                                     ; lit_ci)
  mov ecx, [rbx + gls.glcmface]
  cmp ecx, 0x404
  je .lmf
  cmp ecx, 0x405
  je .lmb
  or eax, 0x600
  jmp .lmc
.lmf:
  or eax, 0x200
  jmp .lmc
.lmb:
  or eax, 0x400
.lmc:
  mov [r12 + 29*4], eax
  COPYD r12 + 30*4, rbx + gls.lmodel, 8           ; the model: words 30-37
  lea r8, [rbx + gls.bmat]                        ; the back material: its own, or the front's
  cmp dword [rbx + gls.bmon], 0
  jne .bm
  lea r8, [rbx + gls.mat]
.bm:
  COPYD r12 + 38*4, rbx + gls.mat, 18             ; words 38-55, 56-73
  COPYD r12 + 56*4, r8, 18
  xor ecx, ecx                                    ; the bound lights from word 74
  xor edx, edx                                    ; (their count)
.lt:
  mov eax, [rbx + gls.lmask]
  bt eax, ecx
  jnc .lt_next
  imul r8d, ecx, LT_WORDS * 4
  lea r8, [rbx + gls.lights + r8]
  imul r9d, edx, LT_WORDS * 4
  lea r9, [r12 + 74*4 + r9]
  COPYD r9, r8, 24
  cmp dword [rbx + gls.ogl], 0                    ; IRIS GL's light: its colour the specular too,
  jne .own                                        ; the model's attenuation
  mov eax, [r8 + 3*4]
  mov [r9 + 16*4], eax
  mov eax, [r8 + 4*4]
  mov [r9 + 17*4], eax
  mov eax, [r8 + 5*4]
  mov [r9 + 18*4], eax
  mov eax, [rbx + gls.lmodel + 5*4]
  mov [r9 + 19*4], eax
  mov eax, [rbx + gls.lmodel + 6*4]
  mov [r9 + 20*4], eax
  mov eax, [rbx + gls.lmodel + 7*4]
  mov [r9 + 21*4], eax
.own:
  inc edx
.lt_next:
  inc ecx
  cmp ecx, 8
  jb .lt
  mov [rsi + 25*4], edi
  mov [rsi + 26*4], edx
  imul eax, edx, LT_WORDS                         ; 74 + 24 n words
  add eax, GL_LB_BASE
  add rsp, 32
  pop r13
  pop r12
  pop rbx
  ret

; ── the window's state ───────────────────────────────────────────────────────────────────────────

; u.hi 2E (7 words): the viewport and depth range: words 1-4 left, right, bottom, top (floats,
; window pixels, inclusive), 5 and 6 the depth's scale and offset (depth = floor(z_ndc w5 + w6));
; word 0 has no effect on drawing (hle-irisgl.md).  Kept as x = left, w = right - left + 1 and so
; for y: raster x = window x + left + (x_ndc + 1) w / 2 (gl.vert).  The character position moves
; with the viewport: the GEs keep its distance from the last even pixel not past the viewport's
; centre, and only cmov makes it anew (CONFIRMED: GE_VIEWPORT, and getcpos after it, every release:
; hle-irisgl.md "The character position")
hgl_viewport:
  cmp edx, 7
  jb .out
  mov r8, [gcur]
  vmovss xmm0, [rcx + 4]                          ; left
  vmovss xmm1, [rcx + 8]                          ; right
  vsubss xmm1, xmm1, xmm0
  vaddss xmm1, xmm1, [f_one]
  vmovss [r8 + gls.vp], xmm0
  vmovss [r8 + gls.vp + 8], xmm1
  vmovss xmm0, [rcx + 12]                         ; bottom
  vmovss xmm1, [rcx + 16]                         ; top
  vsubss xmm1, xmm1, xmm0
  vaddss xmm1, xmm1, [f_one]
  vmovss [r8 + gls.vp + 4], xmm0
  vmovss [r8 + gls.vp + 12], xmm1
  mov eax, [rcx + 20]
  mov [r8 + gls.zw5], eax
  mov eax, [rcx + 24]
  mov [r8 + gls.zw6], eax
  vmovq xmm0, [r8 + gls.vp + 8]                   ; the viewport's centre, and the old one's
  vmulps xmm0, xmm0, [f4_half]
  vmovq xmm1, [r8 + gls.vp]
  vaddps xmm0, xmm0, xmm1
  vsubps xmm0, xmm0, [f4_2m10]
  vmovq xmm3, [r8 + gls.rpc]
  vmovq [r8 + gls.rpc], xmm0
  call ge_even
  vmovaps xmm2, xmm1
  vmovaps xmm0, xmm3
  call ge_even
  vsubps xmm0, xmm2, xmm1                         ; (from the one's even pixel to the other's)
  vmovq xmm1, [r8 + gls.rpx]                      ; (within +-RP_LIM)
  vcvtdq2ps xmm1, xmm1
  vaddps xmm0, xmm0, xmm1
  vmaxps xmm0, xmm0, [rp_min]
  vminps xmm0, xmm0, [rp_max]
  vcvttps2dq xmm0, xmm0
  vmovq [r8 + gls.rpx], xmm0
.out:
  ret

; ge_even(gls r8, xmm0 = a viewport's centre in the window, x and y) -> xmm0 = the centre on the
; screen, xmm1 = the last even pixel not past it, from 12032 before which the GEs count a vertex's
; place (so that a float has ten bits of fraction left).  Keeps xmm2-xmm15
ge_even:
  vmovq xmm1, [r8 + gls.wx]
  vcvtdq2ps xmm1, xmm1
  vaddps xmm0, xmm0, xmm1
  vmulps xmm1, xmm0, [f4_half]
  vroundps xmm1, xmm1, 1
  vaddps xmm1, xmm1, xmm1
  ret

; u.hi 2F (4 words): the screen mask: left, bottom, right, top (window pixels, inclusive); the GE
; clamps it to the window (placed)
SETFN hgl_scrmask, gls.sc, 4

; u.hi 37 (1 word): colour mode: 1 RGB, 0 colour index.  In an OpenGL context (p.hi 13's word 0,
; ge.u's +0x6D60) the GEs then load the materials again (GE_COLORMODE: 6.2's ge.u sub_FFEA4BA8 ->
; sub_FFEDB220, 5.3's sub_FFEAE9A8 -> sub_FFEF1138): in RGB mode each one's colours and its specular
; table, which sub_FFE9A370 builds for the exponent when that differs from the last one built, -1
; in a new context, so the first always builds; in colour-index mode its indexes alone, no table
; (CONFIRMED from the code of both releases and in the reference model: bt2's RGB context builds
; at its u.hi 37 (5.3), gt5's ogl contexts at theirs in RGB, ci_light's u.hi 37 0 builds nothing
; (6.2)); the tables' state: gls.gtab.  The GEs also reset the RGB write mask (ge.u's sub_FFEAC630,
; IRIX 6.2's GE_COLORMODE sub_FFEAEA50; CONFIRMED from its code): to R alone in colour-index mode,
; 0x800E = 0 and 0x800F = 0x0FFF0000, and to every channel on going from colour-index mode to RGB,
; 0x800E = 0xFFFFFFFF and 0x800F = 0xFFFF0000 (gls.pe / gls.pf, which a plane draw mode's draws take
; until u.lo 82 or u.hi A2 sets them again: plane_rt; in ov2's OVERDRAW, 0x800F = 0x0FFF0000 from
; u.hi 37 {0} until u.lo 82 {3}, ov2's raster stream)
hgl_colormode:
  test edx, edx
  jz .out
  mov r8, [gcur]
  xor eax, eax
  cmp dword [rcx], 0
  setne al
  xchg eax, [r8 + gls.rgb]
  test eax, eax                                   ; (to RGB from colour index: every channel)
  jnz .pm
  cmp dword [r8 + gls.rgb], 0
  je .pm
  mov dword [r8 + gls.pe], 0xffffffff
  mov dword [r8 + gls.pf], 0xffff0000
.pm:
  mov eax, [r8 + gls.rgb]
  test eax, eax
  jnz .rgbm
  mov dword [r8 + gls.pe], 0                      ; (colour index: R alone)
  mov dword [r8 + gls.pf], 0x0fff0000
  mov [r8 + gls.cimax], eax                       ; (colour index: ge.u's clamp 4095.0 until u.hi 50
  ret                                             ; says, sub_FFEA4AE8)
.rgbm:
  mov eax, [r8 + gls.glctx]                       ; (an OpenGL context: p.hi 13's, or one this
  or eax, [r8 + gls.ogl]                          ; HLE met OpenGL's commands in)
  jz .out
  mov dword [r8 + gls.gtab], 3
.out:
  ret

; u.hi A2 (8 words): gl_loadbanks: word 1 the draw mode (NORMALDRAW 0x10, PUPDRAW 0x20, OVERDRAW
; 0x40, UNDERDRAW 0x80: buffers; any other, the cursor's, draws nothing), word 2 how many colour
; buffers are drawn (0, 1, 2), word 3 the first one's physical bank (0 / 1: not front and back;
; swapbuffers sends the other bank; in OVERDRAW the overlay's bank), under OVERDRAW the plane masks
; again (GE_LOADBANKS, IRIX 6.2's sub_FFE81B08, calls the writemask routine for 0x40 alone:
; plane_rt; CONFIRMED from its code and by injection, 2026-12-06: a PUPDRAW or UNDERDRAW draw
; straight after u.hi A2 went where OVERDRAW's last masks named), word 7 the bank lrectread reads
; (readsource, as a physical bank: libgl's gl_loadbanks turns SRC_AUTO / FRONT / BACK into one from
; its own front and back, and sends SRC_ZBUFFER as -1: hgl_rdmode).  ge.u puts it in the raster's
; 0x8040, whose low bits read 0x3FF3FFEF for 0, 0x...EE for 1 and 0x...ED for -1, a third read
; source, the depth (INFERRED: the JIT on reads spliced into nt1, 2026-12-01, as 6.2's ge.u for
; shad's depth copies, docs/re-raster.md; the JIT's host reads take bit 0 alone, so they read colour
; buffer 0 for -1).  Word 0 (libgl's wstate + 0x68, 1 in the corpus: ge.u's ctx + 0x6CFC) the fast
; spheres need nonzero (hgl_sphmode)
hgl_loadbanks:
  cmp edx, 4
  jb .out
  mov r8, [gcur]
  mov eax, [rcx]
  mov [r8 + gls.lb0], eax
  mov eax, [rcx + 4]
  mov [r8 + gls.dmode], eax
  mov eax, [rcx + 8]
  mov [r8 + gls.nbuf], eax
  mov eax, [rcx + 12]
  and eax, 1
  mov [r8 + gls.bank], eax
  cmp edx, 8
  jb .pm
  mov eax, [rcx + 28]
  mov [r8 + gls.rbank], eax
.pm:
  cmp dword [r8 + gls.dmode], 0x40                ; (OVERDRAW: the plane masks again)
  je plane_rt
.out:
  ret

; u.hi 4B (3 words): cp_auxplanes, libgl's gl_auxresolve as a window's context starts: its overlay,
; underlay and popup planes (the 4D/480's IRIS GL windows {2, 0, 2}: ov2, click6, ep4, ideas1; gt5's
; too).  ge.u keeps them (GE_AUXPLANES, IRIX 6.2's sub_FFE821A0: ctx + 0x6D20, 0x6D24, 0x6D28;
; CONFIRMED from its code), for UNDERDRAW's mask (plane_rt) and the plane modes' clears (hgl_clear)
SETFN hgl_auxplanes, gls.auxo, 3
%if gls.auxu != gls.auxo + 4 || gls.auxp != gls.auxo + 8
  %error "hgl_auxplanes: gls.auxo, auxu and auxp apart"
%endif

; plane_rt(r8 = the GL state): the plane masks the GEs' writemask routine makes for the draw mode
; (IRIX 6.2's sub_FFEB2060, the Crimson's master build's sub_FFEA7548; CONFIRMED from their code),
; into gls.pe / gls.pf (0x800E / 0x800F): from the current plane mask M (ge.u's [0x3374], the
; colour-index write mask: ~imaskn), NORMALDRAW 0x800E = 0 and 0x800F = M << 16; else a value v,
; PUPDRAW M << 22, OVERDRAW 0 with no colour buffer, M for bank 0, M << 8 for bank 1 and M << 8 | M
; for both (more: M), UNDERDRAW ((M & P) | (~P & 0xFF)) << 16 with P = (1 << the underlay planes) - 1
; (u.hi 4B), any other mode M; 0x800E = v[31:24] << 24 | v[23:16] << 12 | v[15:8], 0x800F = v[7:0]
; << 20 (the raster's planes from them: gl_plane).  Clobbers eax, ecx, edx
plane_rt:
  mov edx, [r8 + gls.imaskn]
  not edx
  and edx, 0xfff                                  ; M
  mov eax, [r8 + gls.dmode]
  cmp eax, 0x10
  je .normal
  cmp eax, 0x20
  je .pup
  cmp eax, 0x40
  je .over
  cmp eax, 0x80
  jne .v
  mov ecx, [r8 + gls.auxu]                        ; UNDERDRAW
  mov eax, 1
  shl eax, cl
  dec eax                                         ; P
  and edx, eax
  not eax
  movzx eax, al
  or edx, eax
  shl edx, 16
  jmp .v
.pup:
  shl edx, 22
  jmp .v
.over:
  mov eax, [r8 + gls.nbuf]
  test eax, eax
  jz .zero
  cmp eax, 2
  je .both
  ja .v
  cmp dword [r8 + gls.bank], 0
  je .v
  shl edx, 8
  jmp .v
.both:
  mov eax, edx
  shl eax, 8
  or edx, eax
  jmp .v
.zero:
  xor edx, edx
.v:
  mov eax, edx
  and eax, 0xff000000
  FIELD ecx, edx, 4, 0xff000
  or eax, ecx
  FIELD ecx, edx, 8, 0xff
  or eax, ecx
  mov [r8 + gls.pe], eax
  movzx eax, dl
  shl eax, 20
  mov [r8 + gls.pf], eax
  ret
.normal:
  mov dword [r8 + gls.pe], 0
  shl edx, 16
  mov [r8 + gls.pf], edx
  ret

; gl_plane(r8 = the GL state) -> eax: what a draw in PUPDRAW, OVERDRAW or UNDERDRAW writes, as a
; record's a (gfx.inc [17]: 2 | the planes k << 4 | 0x40 | the mask << 8): gfx/hlex.asm pl_kind,
; the raster's rule (raster.asm pmode), on the GEs' 0x800E / 0x800F (gls.pe / gls.pf), with 0x8040's
; bit 0 set in PUPDRAW alone (its programs' 0x3FF3FFEF, OVERDRAW's and UNDERDRAW's 0x3FF3FFEE:
; INFERRED by injection into gt5's igl state, 2026-12-06).  Clobbers ecx, edx
gl_plane:
  push r8
  mov ecx, [r8 + gls.pe]
  mov edx, [r8 + gls.pf]
  cmp dword [r8 + gls.dmode], 0x20
  sete al
  movzx r8d, al
  call pl_kind
  pop r8
  ret

; u.lo A9 / AA (1 float): line width / point size
SETF hgl_linewidth, gls.lw, IS

SETF hgl_pntsize, gls.psz, IS

; u.lo 94 (1 word): shademodel: FLAT 0, GOURAUD 1
SETF hgl_shademodel, gls.shade, NZ

; u.hi 38 (2 words): backface on, frontface on: culls clockwise (raster y up) / counter-clockwise
; polygons
hgl_face:
  cmp edx, 2
  jb .out
  mov r8, [gcur]
  xor eax, eax
  cmp dword [rcx], 0
  je .f
  or eax, F_CULLBACK
.f:
  cmp dword [rcx + 4], 0
  je .set
  or eax, F_CULLFRONT
.set:
  mov [r8 + gls.cull], eax
.out:
  ret

; u.lo 9B (1 word): glCullFace {0x404 FRONT, 0x405 BACK, 0x408 FRONT_AND_BACK}; u.lo 9C (1 word):
; glFrontFace {0x900 CW, 0x901 CCW} (hle-opengl.md "Facing": the GEs do as GL says, CONFIRMED;
; tex_cube draws its box's insides with CW and CULL_FACE).  Another enum: ignored, as GL does
hgl_glcullface:
  test edx, edx
  jz .out
  mov r8, [gcur]
  mov eax, [rcx]
  mov edx, F_CULLFRONT
  cmp eax, 0x404
  je .set
  mov edx, F_CULLBACK
  cmp eax, 0x405
  je .set
  mov edx, F_CULLBACK | F_CULLFRONT
  cmp eax, 0x408
  jne .out
.set:
  mov [r8 + gls.glcf], edx
  jmp cull_set
.out:
  ret
hgl_glfrontface:
  test edx, edx
  jz .out
  mov r8, [gcur]
  mov eax, [rcx]
  sub eax, 0x900                                  ; CW 0 -> 1, CCW 1 -> 0
  cmp eax, 1
  ja .out
  xor eax, 1
  mov [r8 + gls.glff], eax
  jmp cull_set
.out:
  ret

; cull_set(gls r8): the raster's culling (gls.cull: F_CULLBACK culls clockwise, raster y up) from
; GL's: none without CULL_FACE, else glCullFace's flags, swapped by glFrontFace(CW).  Clobbers
; eax, edx
cull_set:
  xor eax, eax
  cmp dword [r8 + gls.glcon], 0
  je .set
  mov eax, [r8 + gls.glcf]
  cmp dword [r8 + gls.glff], 0
  je .set
  mov edx, eax
  xor eax, eax
  test edx, F_CULLBACK
  jz .nb
  or eax, F_CULLFRONT
.nb:
  test edx, F_CULLFRONT
  jz .set
  or eax, F_CULLBACK
.set:
  mov [r8 + gls.cull], eax
  ret

; u.hi 3A (1 word): subpixel: 1 the 1/16-pixel vertex grid (every target; F_SNAP, gl.vert), 0
; pixel centres on the RE (rec_flush: F_CENTRE, gl.vert snap; docs/re-raster.md "Line stipple")
hgl_subpixel:
  test edx, edx
  jz .out
  mov r8, [gcur]
  xor eax, eax
  cmp dword [rcx], 0
  je .set
  mov eax, F_SNAP
.set:
  mov [r8 + gls.snap], eax
.out:
  ret

; u.hi 39 (1 word): concave: nonzero, IRIS GL's polygons from the next one on decomposed as ge.u
; decomposes a concave one (GE_CONCAVE, 6.2 ge.u sub_FFEC2E08, keeps the word at + 0x6BD0 and
; swaps the polygon's END for 0xFFE691A0: cc_end)
SETF hgl_concave, gls.ccv, NZ

; u.hi 3E (5 words): zbuffer: word 2 the depth test on / off; word 1 the window's stencil bits
; (libgl's wstate + 0x13C: igl's window on the Crimson 8, the 5.3 corpus 0), which sclear needs;
; word 0 (0x20 in the corpus: ge.u's ctx + 0x6D0C), which the fast spheres need nonzero
; (hgl_sphmode)
hgl_zbuffer:
  cmp edx, 3
  jb .out
  mov r8, [gcur]
  xor eax, eax
  cmp dword [rcx + 8], 0
  setne al
  mov [r8 + gls.zon], eax
  mov eax, [rcx + 4]
  mov [r8 + gls.sbits], eax
  mov eax, [rcx]
  mov [r8 + gls.zbits], eax
.out:
  ret

; u.lo 95 (1 word): zfunction: ZF_NEVER 0 .. ZF_ALWAYS 7, as the raster's compare
SETF hgl_zfunction, gls.zfunc, AND, 7

; u.lo 83 (1 word): zwritemask: 0 / 1
SETF hgl_zwritemask, gls.zwr, NZ

; u.hi 41 (2 words): blendfunction(sfactor, dfactor): (BF_ONE, BF_ZERO) is none; BF_MIN / BF_MAX
; (13 / 14) the equations min and max
hgl_blendfunction:
  cmp edx, 2
  jb .out
  mov r8, [gcur]
  mov eax, [rcx]
  mov edx, [rcx + 4]
  cmp eax, 14
  ja .none
  cmp edx, 14
  ja .none
  mov r9d, 3 << 8                                 ; min
  cmp eax, 13
  je .eq
  cmp edx, 13
  je .eq
  mov r9d, 4 << 8                                 ; max
  cmp eax, 14
  je .eq
  cmp edx, 14
  je .eq
  cmp eax, 1
  jne .on
  test edx, edx
  jz .none
.on:
  lea r9, [bf_src]
  movzx eax, byte [r9 + rax]
  lea r9, [bf_dst]
  movzx edx, byte [r9 + rdx]
  shl edx, 4
  or eax, edx
  or eax, 0x80000000
  mov [r8 + gls.blend], eax
  ret
.eq:
  or r9d, 0x80000011                              ; (the factors one, as they don't count)
  mov [r8 + gls.blend], r9d
  ret
.none:
  mov dword [r8 + gls.blend], 0
.out:
  ret

; u.lo 96 (4 floats): blendcolor: the constant, as a record's [23] = R | G << 16, [24] = B | A <<
; 16, 12 bits each
hgl_blendcolor:
  cmp edx, 4
  jb .out
  mov r8, [gcur]
  vmovups xmm0, [rcx]
  vxorps xmm1, xmm1, xmm1
  vmaxps xmm0, xmm0, xmm1
  vbroadcastss xmm1, [f_one]
  vminps xmm0, xmm0, xmm1
  vmovups [r8 + gls.bcolf], xmm0                  ; (clamped, as glGet answers it)
  vbroadcastss xmm1, [f_4095]
  vmulps xmm0, xmm0, xmm1
  vcvtps2dq xmm0, xmm0
  vpextrd eax, xmm0, 1
  shl eax, 16
  vpextrd ecx, xmm0, 0
  or eax, ecx
  mov [r8 + gls.bcol], eax
  vpextrd eax, xmm0, 3
  shl eax, 16
  vpextrd ecx, xmm0, 2
  or eax, ecx
  mov [r8 + gls.bcol + 4], eax
.out:
  ret

; ── colours (hle-irisgl.md "The colour commands") ─────────────────────────────────────────────────
; The current RGBA colour (floats; gl.vert clamps to [0, 1] and makes the GEs' 12 bits) and the
; current index are kept apart: in RGB mode the index commands change nothing a vertex takes, in
; colour-index mode the RGB ones

; u.lo 1E (4 floats) / 1A (3 floats): R, G, B (, A; 1)
COLH hgl_c4f, 4, F
COLH hgl_c3f, 3, F

; u.lo 1B (3 words): c3i, RGBcolor: integers 0..255 (A 1)
COLH hgl_c3i, 3, I, f_inv255

; c4i (u.lo 1F); shorts c3s, c4s (1C, 20; 1D, 21 from a low half): 0..255 too
COLH hgl_c4i, 4, I, f_inv255
COLH hgl_c3s, 3, S, f_inv255
COLH hgl_c3sl, 3, T, f_inv255
COLH hgl_c4s, 4, S, f_inv255
COLH hgl_c4sl, 4, T, f_inv255

; u.lo 22 (1 word): cpack: 0xAABBGGRR, each byte / 255
hgl_cpack:
  test edx, edx
  jz .out
  mov r8, [gcur]
  vpmovzxbd xmm0, [rcx]
  vcvtdq2ps xmm0, xmm0
  vbroadcastss xmm1, [f_inv255]
  vmulps xmm0, xmm0, xmm1
  vmovups [r8 + gls.col], xmm0
  mov dword [r8 + gls.cbit], 1
  jmp lmc_put
.out:
  ret

; u.lo 23 (1 word): color: the index & 0xFFFF
hgl_color:
  test edx, edx
  jz .out
  mov r8, [gcur]
  movzx eax, word [rcx]
  vcvtsi2ss xmm0, xmm0, eax
  vmovss [r8 + gls.cidx], xmm0
.out:
  ret

; u.lo 24 (1 float): colorf: the index f, stored rounded (gl.frag adds 1/2)
SETF hgl_colorf, gls.cidx, IS

; ── primitives (hle-irisgl.md "Primitives", "Flat shading") ──────────────────────────────────────

; hgl_bgn(words rcx, n edx, tag r8d): u.lo 01-06: a primitive begins (its word is junk)
hgl_bgn:
  mov eax, r8d
  movzx eax, al
  cmp eax, PR_QSTRIP
  jbe bgn
  ret

; bgn(eax = PR_*): a primitive begins: its assembly's state, and the open record out first when
; it holds another kind (triangles, lines, points)
bgn:
  sub rsp, 56
  mov r9, [gcur]
  mov [r9 + gls.prim], eax
  mov dword [r9 + gls.n], 0
  mov dword [r9 + gls.pbn], 0                     ; (a polygon's batch: pb_add)
  mov qword [ol_ctx], 0                           ; (and a pmv polygon's outline: gp_pmove)
  mov dword [r9 + gls.lsn], 0                     ; (a line's stipple from 0: ls_seg)
  mov dword [r9 + gls.swap], 0
  mov dword [r9 + gls.pline], 0
  mov dword [r9 + gls.tpar], 0
  mov ecx, [r9 + gls.pmode]                       ; IRIS GL's polymode on its surfaces (polygons,
  cmp ecx, PYM_FILL                               ; tmeshes, quad strips: hle-irisgl.md "Primitives";
  je .kind                                        ; LINE_FAST is the mode before it: hgl_polymode)
  cmp eax, PR_POLYGON
  jb .kind
  cmp eax, PR_QSTRIP
  jbe .surf
  cmp eax, PR_TRIS                                ; (OpenGL's surfaces under glPolygonMode too:
  jb .kind                                        ; GL_TRIANGLES, QUADS, TRIANGLE_FAN, POLYGON;
  cmp eax, PR_GLPOLY                              ; their strips are PR_TMESH and PR_QSTRIP)
  ja .kind
.surf:
  cmp ecx, PYM_POINT                              ; POINT: their vertices as points, the triangles
  jne .edges                                      ; as assembled culled as they are (RK_VERTS)
  mov eax, RK_VERTS
  jmp .set
.edges:
  cmp ecx, PYM_HOLLOW                             ; HOLLOW: every surface's triangles, a polygon's
  je .hol                                         ; fan too, their edges hidden as LINE's are
  cmp eax, PR_POLYGON                             ; (emask), drawn in the GEs' stencil passes
  jne .tedges                                     ; (rec_hol: hol_draw).  LINE: a tmesh or quad
  mov eax, PR_CLOSEDLINE                          ; strip as every triangle's edges (RK_EDGES), a
  mov [r9 + gls.prim], eax                        ; polygon as its boundary alone, a closed line
  mov dword [r9 + gls.pline], 1                   ; (GUESS: not culled; the GEs' one polyline, the
  jmp .kind                                       ; stipple counted on around it: probe hol4),
.hol:                                             ; flat in the polygon's colour (hgl_end)
  mov eax, RK_EDGES
  mov edx, 1
  jmp .set2
.tedges:
  mov eax, RK_EDGES
  jmp .set
.kind:
  lea rcx, [prkind]                               ; the record's primitive
  movzx eax, byte [rcx + rax]
.set:
  xor edx, edx
.set2:
  mov [rsp + 32], eax
  mov [rsp + 36], edx
  call pm_back                                    ; (OpenGL's back faces' own mode: pm_draw)
  mov [rsp + 40], eax
  mov eax, [rsp + 32]
  mov edx, [rsp + 36]
  cmp eax, [rec_prim]                             ; (another kind in the open record, HOLLOW's
  jne .new                                        ; edges against LINE's, or other back faces:
  cmp edx, [rec_hol]                              ; it goes out)
  jne .new
  mov ecx, [rsp + 40]
  cmp ecx, [rec_pmb]
  je .same
.new:
  call rec_flush
  mov eax, [rsp + 32]
  mov edx, [rsp + 36]
  mov ecx, [rsp + 40]
  mov [rec_prim], eax
  mov [rec_hol], edx
  mov [rec_pmb], ecx
.same:
  mov r9, [gcur]
  mov eax, [rec_n]
  mov [r9 + gls.pstart], eax
  xor eax, eax                                    ; under concave an IRIS GL polygon's vertices
  cmp dword [r9 + gls.prim], PR_POLYGON           ; wait for END (cc_end); polymode LINE's closed
  jne .cc                                         ; line stays one (GUESS), and so does feedback
  cmp dword [r9 + gls.fb], 0                      ; mode's fan (GUESS: neither injected)
  jne .cc
  mov eax, [r9 + gls.ccv]
.cc:
  mov [r9 + gls.pccv], eax
  add rsp, 56
  ret

; pm_back(r9 = the GL state) -> eax: the open primitive's back faces' record kind + 1 where
; OpenGL's glPolygonMode gives the two faces different modes (its surfaces: GL_TRIANGLES, QUADS,
; TRIANGLE_FAN, POLYGON and the strips, PR_TMESH and PR_QSTRIP), else 0: POINT RK_VERTS, LINE
; RK_EDGES, FILL triangles (bgn's kinds for the front face's mode).  Clobbers ecx
pm_back:
  xor eax, eax
  cmp dword [r9 + gls.ogl], 0
  je .out
  mov ecx, [r9 + gls.glpmb]
  cmp ecx, [r9 + gls.glpmf]
  je .out
  mov eax, [r9 + gls.prim]
  cmp eax, PR_TMESH
  jb .none
  cmp eax, PR_QSTRIP
  jbe .surf
  cmp eax, PR_TRIS
  jb .none
  cmp eax, PR_GLPOLY
  ja .none
.surf:
  mov eax, RK_VERTS + 1
  cmp ecx, 0x1B00
  je .out
  mov eax, RK_EDGES + 1
  cmp ecx, 0x1B01
  je .out
  mov eax, 1                                      ; (FILL: triangles, 0)
  ret
.none:
  xor eax, eax
.out:
  ret

; u.lo 08: END: a closed line's last segment (flat: its first vertex's colour), a polygon of 3 or
; 4 vertices (its triangles wait for END: vertex's .pfan), a flat IRIS GL polygon's colour (its
; last vertex's, on every triangle it made), then the record goes out.  hgl_end_r is hle_run's
; (hgl_run): what the next command is comes first: a game's walls, models and text are thousands of
; primitives of 3 to 10 vertices, most of them followed by another in the same state, and a record
; each costs the pipe's thread as much as all its vertices, and the graphics card a draw.  So filled
; triangles, lines without a stipple and points stay in the record (rec_held): the next primitive's
; join them when it is of the same kind (bgn), and they go out before any other command
; (hgl_settle), or when the record is full (put_vertex).  Nothing that they are drawn with can
; change in between
hgl_end_r:
  push rbx
  push rsi
  sub rsp, 40
  mov dword [rsp + 32], 1
  jmp hgl_end.go
hgl_end:
  push rbx
  push rsi
  sub rsp, 40
  mov dword [rsp + 32], 0
.go:
  mov rbx, [gcur]
  mov eax, [rbx + gls.prim]
  cmp eax, PR_CLOSEDLINE
  jne .poly
  cmp dword [rbx + gls.n], 2
  jb .flush
  lea rcx, [rbx + gls.va]
  xor edx, edx
  cmp dword [rbx + gls.shade], 0
  jne .cl1
  cmp dword [rbx + gls.fb], 0                     ; (feedback mode: the vertices' own)
  jne .cl1
  lea rdx, [rbx + gls.v0 + 16]
.cl1:
  call put_vertex
  lea rcx, [rbx + gls.v0]
  xor edx, edx
  cmp dword [rbx + gls.shade], 0
  jne .cl2
  cmp dword [rbx + gls.fb], 0
  jne .cl2
  lea rdx, [rbx + gls.v0 + 16]
.cl2:
  call put_vertex
  lea rcx, [rbx + gls.va]                         ; (its stipple count: ls_seg)
  lea rdx, [rbx + gls.v0]
  call ls_seg
  cmp dword [rbx + gls.pline], 0                  ; a polygon's outline under polymode LINE: every
  jne .pfl                                        ; segment flat in the polygon's colour, its last
  jmp .flush                                      ; vertex's, as its triangles (venice JIT's frame,
                                                  ; 5.3 and 6.2: probes hol3, hol4)
.poly:
  xor esi, esi                                    ; rsi: the triangles' flat colour (GL_POLYGON's
  cmp eax, PR_POLYGON                             ; first vertex's; IRIS GL's is put on below)
  jne .glp
  cmp dword [rbx + gls.pccv], 0                   ; (concave: ge.u's decomposition, its flat
  je .pd                                          ; colour put on as it goes: cc_end)
  call cc_end
  jmp .flush
.glp:
  cmp eax, PR_GLPOLY
  jne .flush
  cmp dword [rbx + gls.shade], 0
  jne .pd
  cmp dword [rbx + gls.fb], 0
  jne .pd
  lea rsi, [rbx + gls.v0 + 16]
.pd:
  mov ecx, [rbx + gls.n]                          ; (v0; v1 v2 v3 in vc vb va)
  cmp ecx, 3
  je .p3
  cmp ecx, 4
  je .p4
  jb .pflat
  cmp ecx, PB_MAX - 1                             ; 5 to 11 under polygon mode LINE: the last
  ja .pflat                                       ; triangle's closing edge shown (vertex .pfan)
  mov ecx, 1
  call emask
  jmp .pflat
.p4:
  lea rcx, [rbx + gls.v0]                         ; 4: a quad split by its normals (qsplit: along
  lea rdx, [rbx + gls.vc]                         ; v1-v3 when they're equal, the CONFIRMED (v0,
  lea r8, [rbx + gls.vb]                          ; v1, v3) and (v1, v2, v3), in feedback mode the
  lea r9, [rbx + gls.va]                          ; first (v3, v0, v1): fb2, rec8), both APIs;
  call qsplit                                     ; under polygon mode LINE the boundary alone
  jmp .pflat
.p3:                                              ; 3: (v0, v1, v2)
  lea rcx, [rbx + gls.v0]
  mov rdx, rsi
  call put_vertex
  lea rcx, [rbx + gls.vb]
  mov rdx, rsi
  call put_vertex
  lea rcx, [rbx + gls.va]
  mov rdx, rsi
  call put_vertex
.pflat:
  cmp dword [rbx + gls.prim], PR_POLYGON
  jne .flush
.pfl:
  cmp dword [rbx + gls.shade], 0
  jne .flush
  cmp dword [rbx + gls.fb], 0
  jne .flush
  cmp dword [rec_n], REC_VMAXL                    ; (the places' room is the polygon's alone)
  jbe .fits
  cmp dword [rec_held], 0
  je .fits
  call rec_split
.fits:
  mov ecx, [rbx + gls.pstart]                     ; the polygon's vertices in the record
  mov rdx, [grec_ptr]
  lea rdx, [rdx + REC_VW * 4 + 16]
  vmovups xmm0, [rbx + gls.va + 16]               ; its last vertex's colour and normal, and lit
  vmovups xmm1, [rbx + gls.va + 32]               ; (RGB), when the places fit (REC_VMAXL), its
  xor r8d, r8d                                    ; lighting place (put_vertex)
  cmp dword [rbx + gls.lit], 0
  je .fc
  cmp dword [rbx + gls.rgb], 0
  je .fc
  cmp dword [rec_n], REC_VMAXL
  ja .fc
  inc r8d
  mov dword [rec_lpos], 1
  vmovups xmm2, [rbx + gls.va]
.fc:
  cmp ecx, [rec_n]
  jae .flush
  imul eax, ecx, VWORDS * 4
  vmovups [rdx + rax], xmm0
  vmovups [rdx + rax + 16], xmm1
  test r8d, r8d
  jz .fn
  mov eax, ecx
  shl eax, 4
  mov r9, [lpos_ptr]
  vmovaps [r9 + rax], xmm2
.fn:
  inc ecx
  jmp .fc
.flush:
  cmp dword [rsp + 32], 0
  je .out
  cmp dword [g_hle_apart], 0
  jne .out
  mov eax, [rec_prim]
  cmp eax, 2
  ja .out
  je .plain
  mov ecx, [rec_n]                                ; (whole triangles and segments: a draw inside
  test eax, eax                                   ; bgnpoint leaves its points in a line's record)
  jnz .lines
  imul ecx, ecx, 0xAAAAAAAB                       ; (a multiple of 3: up to a third of 2^32)
  cmp ecx, 0x55555555
  ja .out
  jmp .plain
.lines:
  test cl, 1
  jnz .out
  cmp dword [rbx + gls.lson], 0                   ; (a stippled line's counts are its record's)
  jne .out
.plain:
  mov eax, [rec_hol]                              ; (HOLLOW's and glPolygonMode's faces, characters,
  or eax, [rec_pmb]                               ; clip coordinates, outlines, feedback and
  or eax, [rec_glyph]                             ; selection: each has its own way out)
  or eax, [rec_clip]
  or eax, [rec_pat]
  or eax, [rbx + gls.fb]
  or eax, [rbx + gls.sel]
  jnz .out
  mov eax, [rec_n]
  mov [rec_held], eax
  jmp .ended
.out:
  call rec_flush
.ended:
  mov dword [rbx + gls.prim], 0
  add rsp, 40
  pop rsi
  pop rbx
  ret

; u.lo 52: an old-style polygon's end: libgl's rectf, polf, pclos (pmv, pdr) ... while glcompat's
; GLC_OLDPOLYGON is on, its default (libgl's wstate + 0x88).  IRIS GL's old scan conversion fills
; the pixels on the boundary too: rectf(7, y0, 250, y1) fills columns 7 to 250, as SGI's images of
; newtoy's panel show, where a point-sampled polygon stops at 249.  5.3 ge.u (by injection
; 2026-12-02, docs/re/hle-irisgl.md "Old-style polygons") draws the triangles as END does, then the
; last batch's edges (pb_add) as lines: one pixel wide and unstippled whatever linewidth and
; setlinestyle say, smooth only under linesmooth at width 1.0 exactly, masked by setpattern's
; pattern as the triangles are (INFERRED: ge.u sets 0x418E to 2 for them, the glyph rows, which hold
; the pattern), under flat shading in the polygon's colour (its last vertex's), else in their
; vertices'.  ge.u puts each triangle's boundary edges after it; here the triangles go out first,
; then the lines: the same pixels, each drawn as many times (a concave polygon's go out as ge.u's,
; each triangle's edges after it: cc_end, cc_lines, since a later triangle can cover an earlier
; one's outline, as a figure of eight's does).  Not modelled: a last batch of 4
; vertices after a full one (polygons of 14, 24 ... vertices) is split as a quad, (0, 1, 3) and
; (1, 2, 3), where END's fan has (0, 1, 2) and (0, 2, 3): the same pixels, shaded otherwise
hgl_pclos:
  mov rax, [gcur]
  cmp dword [rax + gls.prim], PR_POLYGON          ; (polymode LINE, HOLLOW: a closed line, bgn;
  jne hgl_end                                     ; POINT: the vertices: both as END, a GUESS, not
  cmp dword [rax + gls.pmode], PYM_POINT          ; injected; feedback mode the triangles alone,
  je hgl_end                                      ; a GUESS too)
  cmp dword [rax + gls.fb], 0
  jne hgl_end
  push rbx
  push rsi
  push rdi
  push r12
  push r13
  sub rsp, 48
  mov rbx, rax
  cmp dword [rbx + gls.pccv], 0                   ; concave: each triangle's own edges right
  je .batch                                       ; after it, as ge.u sends them (cc_end, cc_lines)
  mov dword [cc_ol], 1
  call hgl_end
  mov dword [cc_ol], 0
  jmp .out
.batch:
  call hgl_end                                    ; the triangles (the record goes out)
  cmp [ol_ctx], rbx                               ; a pmv / pdr polygon (polf, splf, circf, arcf,
  jne .bat                                        ; pclos): every edge, (0, 1) ... (m - 1, 0), as
  mov qword [ol_ctx], 0                           ; the GEs' pdr routine draws them (gt5's igl
  mov r12d, [ol_n]                                ; circles: arcf's polygons of 24 and 41 vertices
  cmp r12d, OL_MAX                                ; drew 65 lines; ge.u's GE_PMVDR calls the
  ja .bat                                         ; context's + 0x3448 for each pdr, not the vertex
  cmp r12d, 3                                     ; list's batches; a polygon of 2 vertices drew no
  jb .out                                         ; line here, GUESS)
  call ol_begin
  mov [rsp + 32], rax
  mov [rsp + 40], edx
  xor esi, esi
  cmp dword [rbx + gls.shade], 0
  jne .ogour
  lea eax, [r12 - 1]
  imul eax, eax, VWORDS * 4
  mov rsi, [ol_v_ptr]
  lea rsi, [rsi + 16]
  add rsi, rax
.ogour:
  xor r13d, r13d
.oe:
  lea edx, [r13 + 1]
  cmp edx, r12d
  jb .oseg
  xor edx, edx
.oseg:
  mov ecx, r13d
  call ol_seg
  inc r13d
  cmp r13d, r12d
  jb .oe
  mov rax, [rsp + 32]
  mov edx, [rsp + 40]
  call ol_end
  jmp .out
.bat:
  mov r12d, [rbx + gls.pbn]                       ; m: the last batch's vertices
  cmp r12d, 3
  jb .out
  call ol_begin                                   ; one pixel wide, unstippled, smooth only under
  mov [rsp + 32], rax                             ; linesmooth at width 1.0: a line record (hgl_end's
  mov [rsp + 40], edx                             ; went out: none open), patterned as the triangles
  xor esi, esi                                    ; rsi: the colour and normal under flat shading,
  cmp dword [rbx + gls.shade], 0                  ; the polygon's last vertex's
  jne .gour
  lea eax, [r12 - 1]
  imul eax, eax, VWORDS * 4
  lea rsi, [rbx + gls.pb + rax + 16]
.gour:
  mov edi, r12d                                   ; the edges in ge.u's order: m = 4: (3, 0),
  cmp r12d, 4                                     ; (0, 1), (1, 2), (2, 3); else (0, 1), (1, 2)
  jne .e0                                         ; ... (m - 1, 0)
  mov ecx, 3
  xor edx, edx
  call pb_seg
  mov edi, 3
.e0:
  xor r13d, r13d
.e:
  lea edx, [r13 + 1]
  cmp edx, r12d
  jb .seg
  xor edx, edx
.seg:
  mov ecx, r13d
  call pb_seg
  inc r13d
  cmp r13d, edi
  jb .e
  mov rax, [rsp + 32]
  mov edx, [rsp + 40]
  call ol_end
.out:
  add rsp, 48
  pop r13
  pop r12
  pop rdi
  pop rsi
  pop rbx
  ret

; pb_seg(ecx, edx = two of the batch's vertices; rbx = the context, rsi = put_vertex's colour and
; normal, or 0): a segment into the open record.  Clobbers the volatile registers.
pb_seg:
  push rdi
  sub rsp, 32
  imul edi, edx, VWORDS * 4
  imul ecx, ecx, VWORDS * 4
  lea rcx, [rbx + gls.pb + rcx]
  mov rdx, rsi
  call put_vertex
  lea rcx, [rbx + gls.pb + rdi]
  mov rdx, rsi
  call put_vertex
  add rsp, 32
  pop rdi
  ret

; ol_seg(ecx, edx = two of a pmv polygon's outline list's vertices; rsi as pb_seg's): a segment
; into the open record.  Clobbers the volatile registers.
ol_seg:
  push rdi
  sub rsp, 32
  imul edi, edx, VWORDS * 4
  imul ecx, ecx, VWORDS * 4
  mov rax, [ol_v_ptr]
  add rdi, rax
  add rcx, rax
  mov rdx, rsi
  call put_vertex
  mov rcx, rdi
  mov rdx, rsi
  call put_vertex
  add rsp, 32
  pop rdi
  ret

; ol_begin(rbx = the context) -> rax, edx: an old-style polygon's outline's line state, kept for
; ol_end: one pixel wide, unstippled, smooth only under linesmooth at width 1.0, a line record (none
; may be open) patterned as the triangles.  Clobbers rax, rdx
ol_begin:
  mov eax, [rbx + gls.lson]                       ; (rax: lw | lson << 32, edx: lsm)
  shl rax, 32
  mov edx, [rbx + gls.lw]
  or rax, rdx
  mov edx, [rbx + gls.lsm]
  cmp dword [rbx + gls.lw], 0x3f800000
  je .w1
  mov dword [rbx + gls.lsm], 0
.w1:
  mov dword [rbx + gls.lw], 0x3f800000
  mov dword [rbx + gls.lson], 0
  mov dword [rec_prim], 1
  mov dword [rec_pat], 1
  ret

; ol_end(rbx = the context, rax, edx = ol_begin's): the outline's record out, the line state back.
; Clobbers the volatile registers
ol_end:
  push rsi
  push rdi
  sub rsp, 40
  mov rsi, rax
  mov edi, edx
  call rec_flush
  mov dword [rec_pat], 0
  mov [rbx + gls.lw], esi
  shr rsi, 32
  mov [rbx + gls.lson], esi
  mov [rbx + gls.lsm], edi
  add rsp, 40
  pop rdi
  pop rsi
  ret

; pb_add(rbx = the context; cv = an IRIS GL polygon's vertex): into the polygon's batch.  5.3 ge.u
; keeps a polygon's vertices in batches of 12 (by injection 2026-12-02, docs/re/hle-irisgl.md
; "Old-style polygons"): the twelfth fills one, and the next starts from v0 and that vertex, so
; u.lo 52 outlines the last batch alone, its edge from v0 to its first vertex too (a 13-gon's last
; batch is v0, v11, v12: three lines).  Clobbers rax, rdx, xmm0, xmm1.
pb_add:
  cmp [ol_ctx], rbx                               ; a pmv polygon's: into its outline list too
  jne .batch
  mov eax, [ol_n]
  cmp eax, OL_MAX
  ja .batch
  je .full
  imul eax, eax, VWORDS * 4
  mov rdx, [ol_v_ptr]
  add rdx, rax
  COPYV rdx, cv
.full:
  inc dword [ol_n]
.batch:
  mov eax, [rbx + gls.pbn]
  imul eax, eax, VWORDS * 4
  lea rdx, [rbx + gls.pb + rax]
  COPYV rdx, cv
  mov eax, [rbx + gls.pbn]
  inc eax
  cmp eax, PB_MAX
  jb .keep
  COPYV rbx + gls.pb + VWORDS * 4, cv              ; full: the next batch is v0 and this vertex
  mov eax, 2
.keep:
  mov [rbx + gls.pbn], eax
  ret

; u.lo 09: SWAPTMESH: the next vertex replaces the newer kept vertex instead of the older.  Each
; one toggles: two in a row are none, three are one (CONFIRMED by injection through the model,
; hle-irisgl.md "Primitives").  The GEs keep two vertex registers and a pointer to the one the
; next vertex replaces, flipped by every vertex and by every SWAPTMESH, and draw each triangle in
; register order; libgl's surface tessellator sends SWAPTMESH in pairs (recc2's trimmed NURBS),
; and taking a pair as one turned the rest of the mesh round: the wrong triangles, back faces
hgl_swaptmesh:
  mov r9, [gcur]
  xor dword [r9 + gls.swap], 1
  ret

; the vertices: x, y (, z (, w)) into cv, then assembled
VTX hgl_v2f, 2, F
VTX hgl_v3f, 3, F
VTX hgl_v4f, 4, F
VTX hgl_v4i, 4, I                                 ; (u.lo 16: glVertex4i / 4s, as they are)
VTX hgl_v2i, 2, I
VTX hgl_v3i, 3, I
VTX hgl_v2s, 2, S                                 ; (IRIS GL's shorts, u.lo 0D, 12, 17; from a low
VTX hgl_v2sl, 2, T                                ; half 0E, 13, 18)
VTX hgl_v3s, 3, S
VTX hgl_v3sl, 3, T
VTX hgl_v4s, 4, S
VTX hgl_v4sl, 4, T
VTX hgl_v2d, 2, D                                 ; (its doubles, u.lo 0B, 10, 15)
VTX hgl_v3d, 3, D
VTX hgl_v4d, 4, D
vx_out:
  ret

; tex_wh(rbx = the context) -> xmm1 = (W, H, D, 0): the bound texture's size from the GEs' copy of
; its 0x1005 (gls.tgsz; log2 W in bits 3:0, log2 H in 7:4, a 3D texture's log2 D in 11:8, 0 for 1 in
; any other: raster.asm tex_find), the scales of s, t and r to level 0's texels.  The raster wraps and clamps them at its own 0x1005's size, which u.lo D7
; and u.hi 9D can make another (a 128 x 128 bind under u.hi 9D 0x10 = 0x66 repeats twice: the JIT's
; pixels, hle-opengl.md "glTexEnv, glTexParameter and glTexImage2D").  Clobbers eax, ecx, xmm2.
tex_wh:
  mov ecx, [rbx + gls.tgsz]
  and ecx, 15
  mov eax, 1
  shl eax, cl
  vcvtsi2ss xmm1, xmm1, eax
  FIELD ecx, [rbx + gls.tgsz], 4, 15
  mov eax, 1
  shl eax, cl
  vcvtsi2ss xmm2, xmm2, eax
  vinsertps xmm1, xmm1, xmm2, 0x1c                ; (lane 1 H, lanes 2, 3 zeroed)
  FIELD ecx, [rbx + gls.tgsz], 8, 15
  mov eax, 1
  shl eax, cl
  vcvtsi2ss xmm2, xmm2, eax
  vinsertps xmm1, xmm1, xmm2, 0x20                ; (lane 2 D)
  ret

; tc_words(rbx = the context, tg_c = a vertex's (s, t, r, q), texgen's coordinates in place): its
; texture words into cv + 48 (vertex's, below): through the texture matrix; in feedback mode as they
; are, a shadow texture's homogeneous, else (u, v, 0, q) in level 0's texels, a 3D texture's (u, v,
; w, q) (w = r D: the GEs' R / W / 4 is r D, the bind having no scale for r; tex3d's planes,
; INFERRED).  Clobbers eax, ecx, xmm0-xmm3
tc_words:
  MV 4, xmm0, xmm1, tg_c, rbx + gls.tm
  cmp dword [rbx + gls.fb], 0                     ; (feedback mode: s, t, r, q as they are, for
  je .tsc                                         ; fb_xform)
  vmovups [cv + 48], xmm0
  ret
.tsc:
  mov eax, [rbx + gls.treg]                       ; a shadow texture (0x7200 = 0x400: shad's maps;
  and eax, ~0x100                                 ; 0x500 a bicubic one): its coordinates kept
  cmp eax, 0x400                                  ; homogeneous (.shadow)
  je .shadow
  vmovsd xmm1, [rbx + gls.tsc]                    ; (u, v, 0, q): s and t by the bind's scales and
  mov eax, [rbx + gls.treg]                       ; (a 3D texture, 0x7200 = 0x200 | the format: r
  and eax, 0xf00                                  ; scaled by 1, then D)
  cmp eax, 0x200
  jne .t2d
  vinsertps xmm1, xmm1, [f_one], 0x20
.t2d:
  vmulps xmm3, xmm0, xmm1                         ; the size (tex_wh: W, H, D, 0), q kept for gl.frag
  call tex_wh                                     ; to divide a pixel at a time (q 0: none): a
  vmulps xmm3, xmm3, xmm1                         ; projected texture's q varies across a
  vblendps xmm3, xmm3, xmm0, 1000b                ; primitive (recc2's projtex: divided at the
  vmovups [cv + 48], xmm3                         ; vertices, its discs came out stretched)
  ret
.shadow:                                          ; (u, v, r, q) for gl.frag to divide a pixel at a
  vmovups [cv + 48], xmm0                         ; time (tex_shadow): u = s (the bind's s scale) W,
  call tex_wh                                     ; v = t (its t scale) H, r = r 256: r over q is
  vmovsd xmm2, [rbx + gls.tsc]                    ; already the map's depth units (shad's texture
  vmulps xmm1, xmm1, xmm2                         ; matrix takes the light's z there: its knot's r / q
  vmulps xmm1, xmm1, [cv + 48]                    ; ~62,500 against texels of 61,800-65,535), and the
  vmovsd [cv + 48], xmm1                          ; compare is in 24.8 (INFERRED), q as it is
  vmovss xmm2, [cv + 56]
  vmulss xmm2, xmm2, [f_256]
  vmovss [cv + 56], xmm2
  ret

; vertex(): cv, with the current colour (RGBA, or the index in R), into the open primitive.  What
; it completes goes into the record: a point; a segment from the last vertex; a polygon's fan
; triangle (v0, the last, this); a tmesh's triangle (the two kept, this: then this replaces the
; older kept one, or after SWAPTMESH the newer); a quad strip's quad (the vertices 2k - 2, 2k - 1,
; 2k + 1, 2k: two triangles, split by their normals, qsplit) at each odd vertex.  Flat shading
; gives what it completes this vertex's colour (a polygon's at END)
vertex:
  push rbx
  push rsi
  sub rsp, 40
  mov rbx, [gcur]
.framed:
  cmp dword [rbx + gls.rgb], 0
  je .ci
  vmovups xmm0, [rbx + gls.col]
  jmp .c
.ci:
  vmovss xmm0, [rbx + gls.cidx]                   ; (the index, 0, 0, 0)
.c:
  vmovups [cv + 16], xmm0
  vmovups xmm0, [rbx + gls.nrm]                   ; the normal
  xor eax, eax                                    ; word 11: 1.0 when the vertex goes unlit under
  cmp dword [rbx + gls.cbit], 0                   ; lighting: lmcolor COLOR and an RGB colour
  je .lit                                         ; command since the last normal (the GEs':
  cmp dword [rbx + gls.lmc], 0                    ; hle-irisgl.md "Which vertices are lit",
  jne .lit                                        ; CONFIRMED; SolidView's X-ray polygons)
  mov eax, 0x3f800000
.lit:
  vpinsrd xmm0, xmm0, eax, 3
  vmovups [cv + 32], xmm0
  vmovups xmm0, [rbx + gls.tc]                    ; the texture coordinate
  vmovups [cv + 48], xmm0
  cmp dword [rbx + gls.ton], 0                    ; textured: level 0's texels (hle-irisgl.md
  je .notex                                       ; "u.lo 31", "u.hi 69, 6A"): (s, t, r, q) from
  vmovups xmm0, [rbx + gls.tc]                    ; the texture coordinate's commands (q 1 but
  vmovups [tg_c], xmm0                            ; glTexCoord4's), texgen's coordinates in their
                                                  ; place, through the texture matrix, s and t over
                                                  ; q (a constant q CONFIRMED), u = s (the bind's s
  cmp dword [rbx + gls.tgon], 0                   ; scale) N, v = t (its t scale) N
  je .nogen
  call tgen
.nogen:
  call tc_words
.notex:
  vmovups xmm0, [cv]                              ; (the four parts as one store, for COPYV and
  vinsertf128 ymm0, ymm0, [cv + 16], 1            ; put_vertex to take from)
  vmovups xmm1, [cv + 32]
  vinsertf128 ymm1, ymm1, [cv + 48], 1
  STCV 0, 1
.whole:
  mov eax, [rbx + gls.prim]
  test eax, eax
  jz .out                                         ; (outside a primitive: nothing)
  xor esi, esi                                    ; rsi: the colour of what it completes when flat
  cmp dword [rbx + gls.shade], 0                  ; (in feedback mode every vertex its own: fb2's
  jne .shaded                                     ; flat triangle of three colours fed back three)
  cmp dword [rbx + gls.fb], 0
  jne .shaded
  lea rsi, [cv + 16]
.shaded:
  mov ecx, [rbx + gls.n]
  cmp eax, PR_POINT
  je .point
  cmp eax, PR_POLYGON
  je .fan
  cmp eax, PR_TMESH
  je .tmesh
  cmp eax, PR_QSTRIP
  je .qstrip
  cmp eax, PR_LINES
  je .lines
  cmp eax, PR_TRIS
  je .tris
  cmp eax, PR_QUADS
  je .quads
  cmp eax, PR_FAN
  je .glfan
  cmp eax, PR_GLPOLY
  je .glpoly
  cmp eax, PR_GLPOINT
  je .glpoint
  test ecx, ecx                                   ; lines and closed lines: a segment
  jz .keep
  lea rcx, [rbx + gls.va]
  mov rdx, rsi
  call put_vertex
  lea rcx, [cv]
  mov rdx, rsi
  call put_vertex
  lea rcx, [rbx + gls.va]                         ; (its stipple count: ls_seg)
  lea rdx, [cv]
  call ls_seg
  jmp .keep
.point:
  lea rcx, [cv]
  xor edx, edx
  call put_vertex
  vmovups xmm0, [cv]                              ; (a point moves the graphics position)
  call gp_move
  jmp .keep
.glpoint:                                         ; GL_POINTS: a point
  lea rcx, [cv]
  xor edx, edx
  call put_vertex
  jmp .keep
.lines:                                           ; GL_LINES: a segment at every second vertex
  test ecx, 1
  jz .keep
  lea rcx, [rbx + gls.va]
  mov rdx, rsi
  call put_vertex
  lea rcx, [cv]
  mov rdx, rsi
  call put_vertex
  mov dword [rbx + gls.lsn], 0                    ; (GL: each segment's stipple from its start)
  lea rcx, [rbx + gls.va]
  lea rdx, [cv]
  call ls_seg
  jmp .keep
.tris:                                            ; GL_TRIANGLES: (vb, va, this) at every third
  mov eax, [rbx + gls.efh]                        ; (this vertex's edge flag into the last three's)
  add eax, eax
  cmp dword [rbx + gls.enof], 0
  sete dl
  or al, dl
  and eax, 7
  mov [rbx + gls.efh], eax
  mov eax, ecx
  xor edx, edx
  mov r8d, 3
  div r8d
  cmp edx, 2
  jne .shift
  lea rcx, [rbx + gls.vb]
  mov rdx, rsi
  call put_vertex
  lea rcx, [rbx + gls.va]
  mov rdx, rsi
  call put_vertex
  lea rcx, [cv]
  mov rdx, rsi
  call put_vertex
  ; under polygon mode LINE the GEs draw a triangle's edge from vertex e to e + 1 only where vertex
  ; e's edge flag is TRUE, and only GL_TRIANGLES': GL_QUADS, GL_POLYGON, the strips and the fans
  ; keep every edge, and POINT every vertex, whatever the flags (CONFIRMED by injection, both
  ; releases' ge.u: probes ef1-ef3; GL hides a quad's and a polygon's edges too).  So the edges
  ; whose first vertex's flag is FALSE are hidden (emask: bit e), (vb, va, this) bits 2, 1, 0 of efh
  mov eax, [rbx + gls.efh]
  xor eax, 7
  jz .shift
  mov ecx, eax                                    ; (edge 0 from vb: bit 2; edge 1 from va: bit 1;
  shr ecx, 2                                      ; edge 2 from this vertex: bit 0)
  mov edx, eax
  and edx, 2
  or ecx, edx
  and eax, 1
  lea ecx, [rcx + rax*4]
  call emask
  jmp .shift
.quads:                                           ; GL_QUADS: the quad (vc vb va this) at every
  mov eax, ecx                                    ; fourth, split by its vertices' normals as the
  and eax, 3                                      ; GEs split it (qsplit; hle-opengl.md "How the
  cmp eax, 3                                      ; GEs assemble each mode"); under polygon mode
  jne .shift3                                     ; LINE the quad's boundary alone
  lea rcx, [rbx + gls.vc]
  lea rdx, [rbx + gls.vb]
  lea r8, [rbx + gls.va]
  lea r9, [cv]
  call qsplit
  jmp .shift3
.glpoly:                                          ; GL_POLYGON: flat in the first vertex's colour
  test rsi, rsi                                   ; (GL 1.0 table 2.9)
  jz .pfan
  lea rsi, [rbx + gls.v0 + 16]
  jmp .pfan
.fan:                                             ; IRIS GL's polygon: its vertices' colours (a
  cmp dword [rbx + gls.pccv], 0                   ; flat one's is put on at END), and its batch
  jne .ccv                                        ; for an old-style outline (hgl_pclos)
  xor esi, esi
  call pb_add
  mov ecx, [rbx + gls.n]
.pfan:
  ; a polygon, both APIs: a fan from v0, (v0, va, this), but one of 4 vertices is a quad, split
  ; as the GEs split a GL_QUADS quad, by its normals (qsplit: equal ones along v1-v3, (0, 1, 3)
  ; and (1, 2, 3), CONFIRMED by injection, IRIS GL's u.lo 04 in ep4's state and GL_POLYGON in
  ; bt2's: docs/re/hle-irisgl.md "Primitives"; unequal: probes qd2, qdi1; 5 or more are the
  ; fan).  So the first two triangles wait for a fifth vertex, or END makes them (hgl_end)
  ; Under OpenGL's polygon mode LINE (RK_EDGES; IRIS GL's polygons are a closed line there) the
  ; GEs draw a polygon of up to 11 vertices by its boundary, and from 12, their batch (PB_MAX),
  ; each fan triangle's first two edges: v0 -> vi and vi -> vi+1, so the diagonals and all the
  ; boundary but the closing edge (CONFIRMED by injection into bt2 for 3 to 12 vertices, 2026-12-02;
  ; past the twelfth ge.u hides a few more, which ones changing with what it drew before: OPEN,
  ; docs/re/hle-opengl.md "glPolygonMode").  So each triangle hides e2 and, past the first, e0
  ; (emask) until END shows the last one's e2 (hgl_end), or the twelfth vertex shows every e0
  cmp ecx, 4
  jb .shift3                                      ; (vertices 0-3 kept: v0, vc, vb, va)
  jne .pf5
  lea rcx, [rbx + gls.v0]                         ; the fifth: (v0, v1, v2) and (v0, v2, v3) first
  mov rdx, rsi
  call put_vertex
  lea rcx, [rbx + gls.vc]
  mov rdx, rsi
  call put_vertex
  lea rcx, [rbx + gls.vb]
  mov rdx, rsi
  call put_vertex
  mov ecx, 4
  call emask
  lea rcx, [rbx + gls.v0]
  mov rdx, rsi
  call put_vertex
  lea rcx, [rbx + gls.vb]
  mov rdx, rsi
  call put_vertex
  lea rcx, [rbx + gls.va]
  mov rdx, rsi
  call put_vertex
  mov ecx, 5
  call emask
.pf5:
  lea rcx, [rbx + gls.v0]
  mov rdx, rsi
  call put_vertex
  lea rcx, [rbx + gls.va]
  mov rdx, rsi
  call put_vertex
  lea rcx, [cv]
  mov rdx, rsi
  call put_vertex
  mov ecx, 5                                      ; (the vertices so far, this one too: gls.n + 1)
  mov eax, [rbx + gls.n]
  cmp eax, PB_MAX - 1
  jb .pfm
  mov ecx, 4
  jne .pfm
  call emask_all                                  ; (the twelfth: every triangle before it too)
  mov ecx, 4
.pfm:
  call emask
  jmp .shift3
.ccv:                                             ; under concave the polygon waits whole for END
  cmp ecx, CCV_MAX                                ; (cc_end); past ge.u's table its vertices are
  jae .keep                                       ; counted, not kept: END draws nothing
  imul eax, ecx, VWORDS * 4
  add rax, [gccv]
  COPYV rax, cv
  jmp .keep
.glfan:                                           ; GL_TRIANGLE_FAN: (v0, va, this), flat in this
  cmp ecx, 2                                      ; one's
  jb .keep
  lea rcx, [rbx + gls.v0]
  mov rdx, rsi
  call put_vertex
  lea rcx, [rbx + gls.va]
  mov rdx, rsi
  call put_vertex
  lea rcx, [cv]
  mov rdx, rsi
  call put_vertex
  jmp .keep
.tmesh:
  cmp ecx, 2
  jb .shift
  lea rax, [rbx + gls.vb]                         ; (older, newer, new), every other triangle
  lea rcx, [rbx + gls.va]                         ; (newer, older, new): a strip's triangles
  cmp dword [rbx + gls.tpar], 0                   ; alternate their winding as written, and the
  je .tm0                                         ; GEs cull the strip's back faces as one
  xchg rax, rcx                                   ; surface (skyfly's terrain: every other
.tm0:                                             ; triangle went missing).  A step that replaces
  mov [rsp + 32], rcx                             ; the older kept vertex turns the next one; a
  mov rcx, rax                                    ; SWAPTMESH step (a fan) doesn't
  mov rdx, rsi
  call put_vertex
  mov rcx, [rsp + 32]
  mov rdx, rsi
  call put_vertex
  lea rcx, [cv]
  mov rdx, rsi
  call put_vertex
  cmp dword [rbx + gls.swap], 0                   ; SWAPTMESH: the older kept vertex stays
  je .tmn
  mov dword [rbx + gls.swap], 0
  jmp .keep
.tmn:
  xor dword [rbx + gls.tpar], 1
  jmp .shift
.qstrip:
  cmp ecx, 3
  jb .shift3
  test ecx, 1
  jz .shift3
  lea rcx, [rbx + gls.vc]                         ; the quad (vc vb cv va), (2i, 2i+1, 2i+3, 2i+2),
  lea rdx, [rbx + gls.vb]                         ; split by its normals as a GL_QUADS quad, both
  lea r8, [cv]                                    ; APIs (qsplit: with equal normals along vb-va,
  lea r9, [rbx + gls.va]                          ; (2i+1, 2i+2): hle-irisgl.md "Primitives",
  call qsplit                                     ; CONFIRMED; qd2, qdi1), both wound as the
                                                  ; quad; under polymode / polygon mode LINE each
                                                  ; quad's boundary alone, in both APIs (the split
                                                  ; hidden; CONFIRMED by injection into bt2 and
                                                  ; ep4, 2026-12-02)
.shift3:
                                                  ; vc = vb (whole vertices: 16 words)
  COPYV rbx + gls.vc, rbx + gls.vb
.shift:
                                                  ; vb = va
  COPYV rbx + gls.vb, rbx + gls.va
.keep:
  cmp dword [rbx + gls.n], 0                      ; the first, kept
  jne .last
  COPYV rbx + gls.v0, cv
.last:                                            ; va = this one
  COPYV rbx + gls.va, cv
  inc dword [rbx + gls.n]
.out:
  add rsp, 40
  pop rsi
  pop rbx
  ret

; vertex_r(xmm5 = the position): `vertex` for a command that hle_run carries out (hgl_run), the same
; vertex made from what vx_look found in the state: a primitive's own commands change none of that,
; and any other has it looked at again (hgl_settle).  Most are made here in one go (VX_TC, VX_MAT): RGB,
; with the texture coordinate as it is, or through the texture matrix (none when it is the identity)
; and into level 0's texels, as tc_words makes a 2D or 3D texture's.  Colour indices, texgen's
; coordinates, shadow maps and feedback go vertex's own way
vertex_r:
  push rbx
  push rsi
  sub rsp, 40
  mov rbx, [gcur]
.way:
  mov ecx, [vx_way]
  cmp ecx, VX_TC
  jb .other
  vmovups xmm1, [rbx + gls.nrm]                   ; the normal, word 11 as vertex has it
  mov eax, [rbx + gls.cbit]
  neg eax
  and eax, [vx_unlit]
  vpinsrd xmm1, xmm1, eax, 3
  vmovups xmm2, [rbx + gls.tc]
  cmp ecx, VX_TC
  jne .matrix
.scale:
  vmulps xmm2, xmm2, [vx_scale]
  vinsertf128 ymm5, ymm5, [rbx + gls.col], 1
  vinsertf128 ymm1, ymm1, xmm2, 1
  STCV 5, 1
  jmp vertex.whole
.matrix:                                          ; (MV's products and sums)
  vbroadcastss xmm3, xmm2
  vmulps xmm3, xmm3, [rbx + gls.tm]
  vpermilps xmm4, xmm2, 0x55
  vmulps xmm4, xmm4, [rbx + gls.tm + 16]
  vaddps xmm3, xmm3, xmm4
  vpermilps xmm4, xmm2, 0xaa
  vmulps xmm4, xmm4, [rbx + gls.tm + 32]
  vaddps xmm3, xmm3, xmm4
  vpermilps xmm4, xmm2, 0xff
  vmulps xmm4, xmm4, [rbx + gls.tm + 48]
  vaddps xmm2, xmm3, xmm4
  jmp .scale
.other:
  vmovups [cv], xmm5
  test ecx, ecx
  jnz vertex.framed
  call vx_look
  vmovups xmm5, [cv]
  jmp .way

; vx_look(rbx = the context): vx_way, with vx_unlit and vx_scale when it is VX_TC or VX_MAT.  A coordinate
; kept as it is is scaled by 1.  Each scale is the bind's times the size, a power of two: the same
; float as tc_words' two products.  Under the identity the coordinate isn't multiplied out, whose
; sums make +0.0 of most -0.0s: nothing drawn depends on that.  Clobbers eax, ecx, xmm0-xmm2
vx_look:
  mov dword [vx_way], VX_GEN
  cmp dword [rbx + gls.rgb], 0
  je .out
  mov eax, 0x3f800000
  xor ecx, ecx
  cmp dword [rbx + gls.lmc], 0
  cmovne eax, ecx
  mov [vx_unlit], eax
  cmp dword [rbx + gls.ton], 0
  jne .textured
  vbroadcastss xmm0, [f_one]
  vmovaps [vx_scale], xmm0
  mov dword [vx_way], VX_TC
.out:
  ret
.textured:
  mov eax, [rbx + gls.fb]
  or eax, [rbx + gls.tgon]
  jnz .out
  mov eax, [rbx + gls.treg]                       ; (a shadow map: tc_words)
  and eax, ~0x100
  cmp eax, 0x400
  je .out
  call tex_wh
  vmovsd xmm0, [rbx + gls.tsc]                    ; (s, t, 0, or 1 for a 3D texture's r)
  mov eax, [rbx + gls.treg]
  and eax, 0xf00
  cmp eax, 0x200
  jne .t2d
  vinsertps xmm0, xmm0, [f_one], 0x20
.t2d:
  vmulps xmm0, xmm0, xmm1
  vinsertps xmm0, xmm0, [f_one], 0x30             ; (q kept)
  vmovaps [vx_scale], xmm0
  mov dword [vx_way], VX_MAT
  vmovdqu ymm0, [rbx + gls.tm]
  vmovdqu ymm1, [rbx + gls.tm + 32]
  vpcmpeqd ymm0, ymm0, [ident]
  vpcmpeqd ymm1, ymm1, [ident + 32]
  vpand ymm0, ymm0, ymm1
  vpmovmskb eax, ymm0
  cmp eax, -1
  jne .out
  mov dword [vx_way], VX_TC
  ret

; hgl_settle(): before any command but a primitive's own (gfx/hle.asm cmd_done), and when hle_run ends:
; the primitives that have ended go out, drawn as the state is now, and vertex_r looks at it again.
; Clobbers the volatile registers
hgl_settle:
  mov dword [vx_way], 0
  cmp dword [rec_held], 0
  jne .held
  ret
.held:
  sub rsp, 40
  call rec_split
  add rsp, 40
  ret

; rec_split(): the open record's primitives that have ended go out (rec_held), and the vertices that
; the open one has in it so far stay, the record's first: as if it had begun with an empty
; record.  Clobbers the volatile registers
rec_split:
  push rsi
  push rdi
  push rbx
  sub rsp, 48
  mov ebx, [rec_n]
  sub ebx, [rec_held]                             ; ebx = the open one's
  jnz .some
  call rec_flush
  jmp .out
.some:
  mov esi, [rec_held]
  shl esi, 6
  add rsi, [grec_ptr]
  add rsi, REC_VW * 4
  mov rdi, [rec_v_ptr]                            ; (rec_flush writes after the record's vertices)
  imul ecx, ebx, VWORDS
  rep movsd
  mov edi, [rec_held]
  mov esi, [rec_lpos]
  mov rax, [gcur]
  mov eax, [rax + gls.pstart]
  mov [rsp + 32], eax
  mov [rec_n], edi
  call rec_flush
  mov [rec_lpos], esi
  mov [rec_n], ebx
  xor ecx, ecx                                    ; (the open one's start moves down with it: 0, but
  mov eax, [rsp + 32]                             ; after one that never ended)
  sub eax, edi
  cmovb eax, ecx
  mov rcx, [gcur]
  mov [rcx + gls.pstart], eax
  mov esi, edi                                    ; its lighting places down, its vertices back
  shl esi, 4
  mov rdi, [lpos_ptr]
  add rsi, rdi
  lea ecx, [rbx*4]
  rep movsd
  mov rsi, [rec_v_ptr]
  mov rdi, [grec_ptr]
  add rdi, REC_VW * 4
  imul ecx, ebx, VWORDS
  rep movsd
.out:
  add rsp, 48
  pop rbx
  pop rdi
  pop rsi
  ret

; emask(ecx = mask): the triangle just put (the record's last three vertices) drawn under polygon
; mode LINE without the edges whose bits are set (bit e: its edge from its vertex e to e + 1), in
; its first vertex's word 11 as 2 x mask over the unlit flag, 0.0 or 1.0 (gl.vert wide_edge,
; vtx); only in polymode's edge records (RK_EDGES: kind 10).  Clobbers eax, ecx, edx, xmm0
emask:
  cmp dword [rec_prim], RK_EDGES
  je .go
  cmp dword [rec_pmb], RK_EDGES + 1               ; (or the back faces' edges: pm_draw)
  jne .out
.go:
  mov eax, [rec_n]
  sub eax, 3                                      ; (gone out already: another context's commands
  jae emask_at                                    ; came between the last vertex and END)
.out:
  ret
; emask_all(ecx = mask): every triangle of the open polygon (gls.pstart on) so
emask_all:
  cmp dword [rec_prim], RK_EDGES
  je .go
  cmp dword [rec_pmb], RK_EDGES + 1
  jne .out
.go:
  push rbx
  push rsi
  sub rsp, 40
  mov esi, ecx
  mov rax, [gcur]
  mov ebx, [rax + gls.pstart]
.t:
  lea eax, [rbx + 3]
  cmp eax, [rec_n]
  ja .done
  mov eax, ebx
  mov ecx, esi
  call emask_at
  add ebx, 3
  jmp .t
.done:
  add rsp, 40
  pop rsi
  pop rbx
.out:
  ret
; emask_at(eax = the triangle's first vertex in the record, ecx = mask)
emask_at:
  imul eax, eax, VWORDS * 4
  mov rdx, [grec_ptr]
  lea rdx, [rdx + REC_VW * 4 + 11 * 4]
  add rdx, rax
  vcvttss2si eax, [rdx]
  and eax, 1
  lea eax, [rax + rcx*2]
  vcvtsi2ss xmm0, xmm0, eax
  vmovss [rdx], xmm0
  ret

; qsplit(rcx, rdx, r8, r9 = a quad's vertices q0-q3 in order, rsi = put_vertex's colour (flat) or 0,
; rbx = the GL state): the quad's two triangles into the record as the GEs make them.  ge.u splits
; it by its vertices' normals (ge_master.u's sub_FFEC08B8 for GL_QUADS, a quad strip's quad (2i,
; 2i+1, 2i+3, 2i+2) coming out the same (fbq1); sub_FFEC0A70 for a polygon of 4, both APIs; 5.3's
; sub_FFECEE78 the same):
; n0.n2 and n1.n3, each (x x' + y y') + z z' in single precision, and along q0-q2 when n0.n2 >
; n1.n3 (pfle.sd: not <=, so unordered too), (q0, q1, q2) and (q2, q3, q0), else along q1-q3, (q3,
; q0, q1) and (q1, q2, q3) (its two tables at 0xFFEFD574 / 0xFFEFD58C).  The normals compared are
; the ones each vertex was sent with (gls.nrm, not normalised, not transformed: probe qd1), lit or
; not, so equal normals (no normal command in the primitive) split along q1-q3 as the GEs always
; seemed to (CONFIRMED: probes qd1, qd2, qdi1 and fbq1's feedback, venice JIT's triangles as ge.u's
; tables give them; ev2's AUTO_NORMAL saddle).  Drawing, the q1-q3 split's first is put as (q0, q1,
; q3), the same triangle (the vertex order matters to feedback alone); under polygon mode LINE the
; split's edge is hidden (emask)
qsplit:
  push rdi
  push r12
  push r13
  push r14
  sub rsp, 40
  mov rdi, rcx
  mov r12, rdx
  mov r13, r8
  mov r14, r9
  call qpref
  test eax, eax
  jnz .d02
  cmp dword [rbx + gls.fb], 0
  jne .fb
  mov rcx, rdi                                    ; (q0, q1, q3)
  mov rdx, rsi
  call put_vertex
  mov rcx, r12
  mov rdx, rsi
  call put_vertex
  mov rcx, r14
  mov rdx, rsi
  call put_vertex
  mov ecx, 2
  call emask
  jmp .t2
.fb:                                              ; (feedback mode: (q3, q0, q1) as the GEs write
  mov rcx, r14                                    ; it, fbq1, fb2, rec8)
  mov rdx, rsi
  call put_vertex
  mov rcx, rdi
  mov rdx, rsi
  call put_vertex
  mov rcx, r12
  mov rdx, rsi
  call put_vertex
  mov ecx, 4
  call emask
.t2:                                              ; (q1, q2, q3)
  mov rcx, r12
  mov rdx, rsi
  call put_vertex
  mov rcx, r13
  mov rdx, rsi
  call put_vertex
  mov rcx, r14
  mov rdx, rsi
  call put_vertex
  mov ecx, 4
  call emask
  jmp .out
.d02:                                             ; (q0, q1, q2), (q2, q3, q0)
  mov rcx, rdi
  mov rdx, rsi
  call put_vertex
  mov rcx, r12
  mov rdx, rsi
  call put_vertex
  mov rcx, r13
  mov rdx, rsi
  call put_vertex
  mov ecx, 4
  call emask
  mov rcx, r13
  mov rdx, rsi
  call put_vertex
  mov rcx, r14
  mov rdx, rsi
  call put_vertex
  mov rcx, rdi
  mov rdx, rsi
  call put_vertex
  mov ecx, 4
  call emask
.out:
  add rsp, 40
  pop r14
  pop r13
  pop r12
  pop rdi
  ret

; qpref(rcx, rdx, r8, r9 = a quad's vertices q0-q3) -> eax: 1 when ge.u splits it along q0-q2,
; n1.n3 < n0.n2 (or unordered), 0 along q1-q3 (qsplit).  Clobbers xmm0-xmm2
qpref:
  vmovss xmm0, [rcx + 32]                         ; n0.n2
  vmulss xmm0, xmm0, [r8 + 32]
  vmovss xmm1, [rcx + 36]
  vmulss xmm1, xmm1, [r8 + 36]
  vaddss xmm0, xmm0, xmm1
  vmovss xmm1, [rcx + 40]
  vmulss xmm1, xmm1, [r8 + 40]
  vaddss xmm0, xmm0, xmm1
  vmovss xmm2, [rdx + 32]                         ; n1.n3
  vmulss xmm2, xmm2, [r9 + 32]
  vmovss xmm1, [rdx + 36]
  vmulss xmm1, xmm1, [r9 + 36]
  vaddss xmm2, xmm2, xmm1
  vmovss xmm1, [rdx + 40]
  vmulss xmm1, xmm1, [r9 + 40]
  vaddss xmm2, xmm2, xmm1
  xor eax, eax
  vucomiss xmm2, xmm0
  setb al
  ret

; ── concave polygons (hle-irisgl.md "Concave polygons") ───────────────────────────────────────────

; cc_end(rbx = the context): END of an IRIS GL polygon under concave(1) (u.hi 39): its triangles
; into the open record as ge.u makes them.  6.2 ge.u's END is then 0xFFE691A0 (5.3's the same),
; read 2026-12-04 and CONFIRMED by injection, into gt5's state (6.2: 16 polygons, the triangles of
; 15 as this makes them, the sixteenth's slivers not comparable) and ep4's (5.3: all 15):
; - 3 vertices: the triangle.  4: split as qsplit splits a quad, by the normals, but along the
;   other diagonal when that split's two triangles turn opposite ways and the other's don't
;   (CONFIRMED by injection on 5.3, consistent with 6.2's; concave(0) never checks.  The turns
;   here from the clip x, y and w: GUESS)
; - 5 to 143: a vertex the same as the one before it (clip x, y, z, w bit for bit) is dropped, and
;   the last when it's the first; fewer than 3 kept draw nothing.  The polygon is projected on the
;   plane of (x, y), (x, z), (x, w), (y, z), (y, w), (z, w) where its area, the sum of a_i b_i+1 -
;   b_i a_i+1, is largest (strictly, from 0; none: (x, w)), and r19 = 1 when that area is
;   positive.  A vertex turns by (a1 - a0)(b2 - b1) >= (b1 - b0)(a2 - a1).  When every vertex
;   turns the same way the polygon is a fan from v0.  Else ge.u clips ears, walking a ring from
;   (v0, v1, v2): a triple whose middle turns as r19 says, with no other vertex of the ring in it
;   (in its box, then its three edges' functions all >= 0 under r19 = 1, all <= 0 else: the
;   boundary is in), is a triangle, its middle leaves the ring and the walk goes on from its first
;   vertex; else the walk moves on one.  Three left are the last triangle; a walk once round the
;   ring without an ear gives up, the rest not drawn
; - past 143 nothing (ge.u's table ends there: 144 to 180 drew nothing, 200 and more garbage)
; Each triangle hides the edges that aren't the polygon's own, from a kept vertex to the next
; (sub_FFE69958's flags), under polymode HOLLOW (emask); an old-style polygon's (hgl_pclos) are
; drawn right after it (cc_lines).  gls.va becomes the last vertex kept, whose colour a flat
; polygon takes (ge.u's [0xFFF8C898]; the fan IRIS GL's last vertex's too), put on as the
; triangles go (cc_flat).  Single precision throughout, as the GEs compute; the clip coordinates
; are xform's (the GEs' own rounding of the transform not modelled)
cc_end:
  push rsi
  push rdi
  push r12
  push r13
  push r14
  push r15
  sub rsp, 56
  vmovaps [rsp + 32], xmm6
  mov r12d, [rbx + gls.n]
  cmp r12d, CCV_MAX
  ja .out
  cmp r12d, 3
  jb .out
  call cur_mvp                                    ; the clip coordinates
  mov r13, [gccv]
  mov rsi, [cc_clip_ptr]
  xor edi, edi
.clip:
  imul eax, edi, VWORDS * 4
  vmovups xmm0, [r13 + rax]
  call xform
  mov eax, edi
  shl eax, 4
  vmovaps [rsi + rax], xmm0
  inc edi
  cmp edi, r12d
  jb .clip
  mov rdi, [cc_idx_ptr]
  cmp r12d, 4
  ja .many
  xor eax, eax                                    ; 3 or 4: as sent
.id:
  mov [rdi + rax*4], eax
  inc eax
  cmp eax, r12d
  jb .id
  mov [cc_m], r12d
  call cc_flat
  cmp r12d, 4
  je .quad
  xor ecx, ecx                                    ; (v0, v1, v2)
  mov edx, 1
  mov r8d, 2
  call cc_put
  jmp .last
.quad:
  mov rcx, r13                                    ; by the normals, unless that split's two
  lea rdx, [r13 + VWORDS * 4]                     ; triangles turn opposite ways and the other's
  lea r8, [r13 + VWORDS * 8]                      ; don't
  lea r9, [r13 + VWORDS * 12]
  call qpref
  mov r14d, eax
  mov ecx, eax
  call cc_qok
  test eax, eax
  jnz .qput
  mov ecx, r14d
  xor ecx, 1
  call cc_qok
  test eax, eax
  jz .qput
  xor r14d, 1
.qput:
  test r14d, r14d
  jz .q13
  xor ecx, ecx                                    ; (q0, q1, q2), (q2, q3, q0)
  mov edx, 1
  mov r8d, 2
  call cc_put
  mov ecx, 2
  mov edx, 3
  xor r8d, r8d
  call cc_put
  jmp .last
.q13:
  xor ecx, ecx                                    ; (q0, q1, q3), (q1, q2, q3)
  mov edx, 1
  mov r8d, 3
  call cc_put
  mov ecx, 1
  mov edx, 2
  mov r8d, 3
  call cc_put
  jmp .last
.many:
  mov dword [rdi], 0                              ; the repeats dropped: cc_idx the vertices kept
  mov r14d, 1
  mov r15d, 1
.dd:
  mov eax, [rdi + r14*4 - 4]
  shl eax, 4
  vmovaps xmm0, [rsi + rax]
  mov ecx, r15d
  shl ecx, 4
  vpcmpeqd xmm0, xmm0, [rsi + rcx]
  vpmovmskb eax, xmm0
  cmp eax, 0xffff
  je .ddn
  mov [rdi + r14*4], r15d
  inc r14d
.ddn:
  inc r15d
  cmp r15d, r12d
  jb .dd
  mov eax, [rdi + r14*4 - 4]                      ; (the last, when it's the first)
  shl eax, 4
  vmovaps xmm0, [rsi + rax]
  vpcmpeqd xmm0, xmm0, [rsi]
  vpmovmskb eax, xmm0
  cmp eax, 0xffff
  jne .dd2
  dec r14d
.dd2:
  cmp r14d, 3
  jb .out
  mov r12d, r14d                                  ; r12d: m, the vertices kept
  mov [cc_m], r12d
  call cc_flat
  vxorps xmm4, xmm4, xmm4                         ; the six planes' areas, each a_i b_i+1 - b_i
  vxorps xmm5, xmm5, xmm5                         ; a_i+1 added on in turn: (x, y), (x, z), (x, w),
  xor r15d, r15d                                  ; (y, z) in xmm4, (y, w), (z, w) in xmm5
.ar:
  mov eax, [rdi + r15*4]
  shl eax, 4
  vmovaps xmm0, [rsi + rax]                       ; v_i
  lea ecx, [r15 + 1]
  cmp ecx, r12d
  jb .ar1
  xor ecx, ecx
.ar1:
  mov ecx, [rdi + rcx*4]
  shl ecx, 4
  vmovaps xmm1, [rsi + rcx]                       ; v_i+1
  vpermilps xmm2, xmm0, 0x40                      ; a = (x, x, x, y), b = (y, z, w, z)
  vpermilps xmm3, xmm1, 0xb9
  vmulps xmm2, xmm2, xmm3
  vpermilps xmm3, xmm0, 0xb9
  vpermilps xmm6, xmm1, 0x40
  vmulps xmm3, xmm3, xmm6
  vsubps xmm2, xmm2, xmm3
  vaddps xmm4, xmm4, xmm2
  vpermilps xmm2, xmm0, 0x99                      ; a = (y, z, ..), b = (w, w, ..)
  vpermilps xmm3, xmm1, 0xff
  vmulps xmm2, xmm2, xmm3
  vpermilps xmm3, xmm0, 0xff
  vpermilps xmm6, xmm1, 0x99
  vmulps xmm3, xmm3, xmm6
  vsubps xmm2, xmm2, xmm3
  vaddps xmm5, xmm5, xmm2
  inc r15d
  cmp r15d, r12d
  jb .ar
  lea rax, [cc_area]
  vmovaps [rax], xmm4
  vmovaps [rax + 16], xmm5
  vxorps xmm0, xmm0, xmm0                         ; the largest |area|, strictly from 0: r14d its
  mov r14d, 6                                     ; plane (6: none, (x, w)), r15d r19
  xor r15d, r15d
  xor ecx, ecx
.best:
  vmovss xmm1, [rax + rcx*4]
  vandps xmm2, xmm1, [abs_mask]
  vucomiss xmm2, xmm0
  jbe .bn
  vmovaps xmm0, xmm2
  mov r14d, ecx
  xor r15d, r15d
  vxorps xmm3, xmm3, xmm3
  vucomiss xmm1, xmm3
  jbe .bn
  mov r15d, 1
.bn:
  inc ecx
  cmp ecx, 6
  jb .best
  lea rax, [cc_pa]                                ; each kept vertex's (a, b) in that plane
  movzx r8d, byte [rax + r14]
  lea rax, [cc_pb]
  movzx r9d, byte [rax + r14]
  mov r10, [cc_ab_ptr]
  xor ecx, ecx
.ab:
  mov eax, [rdi + rcx*4]
  shl eax, 4
  add rax, rsi
  mov edx, [rax + r8*4]
  mov [r10 + rcx*8], edx
  mov edx, [rax + r9*4]
  mov [r10 + rcx*8 + 4], edx
  inc ecx
  cmp ecx, r12d
  jb .ab
  xor r14d, r14d                                  ; every vertex turning as v0 does: a fan
.cv:
  lea ecx, [r14 - 1]
  test r14d, r14d
  jnz .cv1
  lea ecx, [r12 - 1]
.cv1:
  lea r8d, [r14 + 1]
  cmp r8d, r12d
  jb .cv2
  xor r8d, r8d
.cv2:
  mov edx, r14d
  call cc_turn
  test r14d, r14d
  jnz .cv3
  mov esi, eax
  jmp .cvn
.cv3:
  cmp eax, esi
  jne .ears
.cvn:
  inc r14d
  cmp r14d, r12d
  jb .cv
  mov r14d, 1                                     ; (v0, vi, vi+1)
.fan:
  xor ecx, ecx
  mov edx, r14d
  lea r8d, [r14 + 1]
  call cc_put
  inc r14d
  lea eax, [r14 + 1]
  cmp eax, r12d
  jb .fan
  jmp .last
.ears:
  mov rdi, [cc_nxt_ptr]                           ; the ring: each kept vertex's next
  xor eax, eax
.rg:
  lea ecx, [rax + 1]
  cmp ecx, r12d
  jb .rg1
  xor ecx, ecx
.rg1:
  mov [rdi + rax*4], ecx
  inc eax
  cmp eax, r12d
  jb .rg
  xor r14d, r14d                                  ; r14d, esi, r13d: the triple (prev, cur, next)
  mov esi, [rdi]                                  ; from (v0, v1, v2); r12d the walk's start (its
  mov r13d, [rdi + rsi*4]                         ; cur), [rsp + 48] 1 once it has moved on
  mov r12d, esi
  mov dword [rsp + 48], 0
.walk:
  cmp [rdi + r13*4], r14d                         ; three left: the last triangle
  je .final
  cmp dword [rsp + 48], 0
  je .w1
  cmp esi, r12d                                   ; once round without an ear: given up
  je .last
.w1:
  mov dword [rsp + 48], 1
  mov ecx, r14d
  mov edx, esi
  mov r8d, r13d
  call cc_turn
  cmp eax, r15d                                   ; cur turning against the polygon: on
  jne .adv
  mov ecx, r14d
  mov edx, esi
  mov r8d, r13d
  mov r9d, r15d
  call cc_empty
  test eax, eax                                   ; another vertex in the triangle: on
  jz .adv
  mov ecx, r14d                                   ; an ear: cur leaves the ring
  mov edx, esi
  mov r8d, r13d
  call cc_put
  mov [rdi + r14*4], r13d
  mov esi, r13d
  mov r13d, [rdi + r13*4]
  mov r12d, esi
  mov dword [rsp + 48], 0
  jmp .walk
.adv:
  mov r14d, esi
  mov esi, r13d
  mov r13d, [rdi + r13*4]
  jmp .walk
.final:
  mov ecx, r14d
  mov edx, esi
  mov r8d, r13d
  call cc_put
.last:
.out:
  vmovaps xmm6, [rsp + 32]
  add rsp, 56
  pop r15
  pop r14
  pop r13
  pop r12
  pop rdi
  pop rsi
  ret

; cc_flat(rbx = the context; cc_idx, cc_m): gls.va becomes the last vertex kept, whose colour a
; flat polygon takes, and cc_col what cc_put gives put_vertex: gls.va's colour and normal under flat
; shading (its lighting place too: put_vertex), else 0, each vertex's own.  Clobbers rax, rcx, xmm0,
; xmm1
cc_flat:
  mov eax, [cc_m]
  mov rcx, [cc_idx_ptr]
  mov eax, [rcx + rax*4 - 4]
  imul eax, eax, VWORDS * 4
  add rax, [gccv]
  COPYV rbx + gls.va, rax
  xor eax, eax
  cmp dword [rbx + gls.shade], 0
  jne .c
  cmp dword [rbx + gls.fb], 0
  jne .c
  lea rax, [rbx + gls.va + 16]
.c:
  mov [cc_col], rax
  ret

; cc_put(ecx, edx, r8d = a triangle's vertices: their places among the kept ones, cc_idx, cc_m of
; them; rbx = the context): into the open record (put_vertex, cc_col's colour), its edges that
; aren't the polygon's own (from a kept vertex to the next) hidden (emask), and for an old-style
; polygon (cc_ol) its outline right after it (cc_lines).  Clobbers the volatile registers
cc_put:
  push rsi
  push rdi
  push r12
  push r13
  sub rsp, 40
  mov esi, ecx
  mov edi, edx
  mov r12d, r8d
  mov r9d, [cc_m]
  xor r13d, r13d                                  ; the mask: bit e its edge e -> e + 1
  lea eax, [rsi + 1]
  cmp eax, r9d
  jb .m0
  xor eax, eax
.m0:
  cmp eax, edi
  je .m1
  or r13d, 1
.m1:
  lea eax, [rdi + 1]
  cmp eax, r9d
  jb .m2
  xor eax, eax
.m2:
  cmp eax, r12d
  je .m3
  or r13d, 2
.m3:
  lea eax, [r12 + 1]
  cmp eax, r9d
  jb .m4
  xor eax, eax
.m4:
  cmp eax, esi
  je .m5
  or r13d, 4
.m5:
  mov rax, [cc_idx_ptr]                           ; (the vertices' own indices)
  mov esi, [rax + rsi*4]
  mov edi, [rax + rdi*4]
  mov r12d, [rax + r12*4]
  imul ecx, esi, VWORDS * 4
  add rcx, [gccv]
  mov rdx, [cc_col]
  call put_vertex
  imul ecx, edi, VWORDS * 4
  add rcx, [gccv]
  mov rdx, [cc_col]
  call put_vertex
  imul ecx, r12d, VWORDS * 4
  add rcx, [gccv]
  mov rdx, [cc_col]
  call put_vertex
  mov ecx, r13d
  call emask
  cmp dword [cc_ol], 0
  je .done
  mov ecx, esi
  mov edx, edi
  mov r8d, r12d
  mov r9d, r13d
  call cc_lines
.done:
  add rsp, 40
  pop r13
  pop r12
  pop rdi
  pop rsi
  ret

; cc_lines(ecx, edx, r8d = an old-style concave polygon's triangle just put: its vertices in
; ccv_vb, r9d = its hidden edges; rbx = the context): its edges that are the polygon's own as lines
; right after it, as ge.u sends them (sub_FFE69958: the XY_Poly, then an XY_Line for each of 0 -> 1,
; 1 -> 2, 2 -> 0 flagged; igl's star of 8 triangles drew 10 lines), in a record of their own between
; the triangles' (hgl_pclos's line state: ol_begin), so that a later triangle covers an earlier
; one's outline where they overlap, as in venice JIT (probe cc2's figure of eight, 2026-12-04).
; Clobbers the volatile registers
cc_lines:
  cmp r9d, 7
  je .ret
  push rsi
  push rdi
  push r12
  push r13
  sub rsp, 72
  mov [rsp + 32], ecx                             ; (the vertices, the triangles' record kind)
  mov [rsp + 36], edx
  mov [rsp + 40], r8d
  mov r12d, r9d
  mov eax, [rec_prim]
  mov [rsp + 44], eax
  mov eax, [rec_hol]
  mov [rsp + 48], eax
  call rec_flush                                  ; the triangle out first
  call ol_begin
  mov [rsp + 56], rax
  mov [rsp + 64], edx
  xor r13d, r13d
.e:
  bt r12d, r13d
  jc .n                                           ; (hidden: a diagonal)
  lea eax, [r13 + 1]
  cmp eax, 3
  jb .e1
  xor eax, eax
.e1:
  mov edi, [rsp + 32 + rax*4]
  imul ecx, [rsp + 32 + r13*4], VWORDS * 4
  add rcx, [gccv]
  mov rdx, [cc_col]
  call put_vertex
  imul ecx, edi, VWORDS * 4
  add rcx, [gccv]
  mov rdx, [cc_col]
  call put_vertex
.n:
  inc r13d
  cmp r13d, 3
  jb .e
  mov rax, [rsp + 56]
  mov edx, [rsp + 64]
  call ol_end
  mov eax, [rsp + 44]
  mov [rec_prim], eax
  mov eax, [rsp + 48]
  mov [rec_hol], eax
  add rsp, 72
  pop r13
  pop r12
  pop rdi
  pop rsi
.ret:
  ret

; cc_turn(ecx, edx, r8d = three kept vertices p, c, n: their places, cc_ab) -> eax: 1 when c turns
; with (a_c - a_p)(b_n - b_c) >= (b_c - b_p)(a_n - a_c), single precision (ge.u's pfle).  Clobbers
; xmm0-xmm3
cc_turn:
  mov rax, [cc_ab_ptr]
  vmovsd xmm0, [rax + rcx*8]
  vmovsd xmm1, [rax + rdx*8]
  vmovsd xmm2, [rax + r8*8]
  vsubps xmm2, xmm2, xmm1                         ; (a2, b2) = n - c
  vsubps xmm1, xmm1, xmm0                         ; (a1, b1) = c - p
  vmovshdup xmm0, xmm2
  vmulss xmm0, xmm1, xmm0                         ; a1 b2
  vmovshdup xmm3, xmm1
  vmulss xmm3, xmm3, xmm2                         ; b1 a2
  xor eax, eax
  vucomiss xmm0, xmm3
  setae al
  ret

; cc_empty(ecx, edx, r8d = a triple of the ring (P, C, N), r9d = r19) -> eax: 1 when no other vertex
; of the ring (cc_nxt from N's next to P) is in the triangle: in its box (the boundary in) with its
; three edges' functions all >= 0 (r19 = 1) or all <= 0 (r19 = 0).  An edge (u, w) of (P, C), (C,
; N), (N, P) as ge.u computes it: A = u.b - w.b, B = w.a - u.a, C = u.a w.b - w.a u.b, and at q,
; (A q.a + B q.b) + C (single precision; ge.u adds C last).  Clobbers rax, rdx, r8, r10, r11,
; xmm0-xmm5
cc_empty:
  mov r10, [cc_ab_ptr]
  vmovsd xmm0, [r10 + rcx*8]                      ; P = (a, b)
  vmovsd xmm1, [r10 + rdx*8]                      ; C
  vmovsd xmm2, [r10 + r8*8]                       ; N
  lea r11, [cc_e]
  vminps xmm4, xmm0, xmm1                         ; the box
  vminps xmm4, xmm4, xmm2
  vmaxps xmm5, xmm0, xmm1
  vmaxps xmm5, xmm5, xmm2
  vunpcklps xmm3, xmm0, xmm1                      ; (Pa, Ca, Pb, Cb)
  vunpcklps xmm2, xmm2, xmm0                      ; (Na, Pa, Nb, Pb)
  vmovlhps xmm0, xmm3, xmm2                       ; ua = (Pa, Ca, Na, ..)
  vmovhlps xmm1, xmm2, xmm3                       ; ub = (Pb, Cb, Nb, ..)
  vpermilps xmm2, xmm0, 0x09                      ; wa = (Ca, Na, Pa, ..)
  vpermilps xmm3, xmm1, 0x09                      ; wb = (Cb, Nb, Pb, ..)
  vmovaps [r11 + 48], xmm4
  vsubps xmm4, xmm1, xmm3                         ; A = ub - wb
  vmovaps [r11], xmm4
  vsubps xmm4, xmm2, xmm0                         ; B = wa - ua
  vmovaps [r11 + 16], xmm4
  vmulps xmm4, xmm0, xmm3                         ; C = ua wb - wa ub
  vmulps xmm1, xmm2, xmm1
  vsubps xmm4, xmm4, xmm1
  vmovaps [r11 + 32], xmm4
  vmovaps xmm4, [r11 + 48]
  mov rdx, [cc_nxt_ptr]
  mov eax, [rdx + r8*4]                           ; q from N's next
.q:
  cmp eax, ecx
  je .yes
  vmovsd xmm0, [r10 + rax*8]
  vcmpleps xmm1, xmm4, xmm0                       ; in the box
  vcmpleps xmm2, xmm0, xmm5
  vandps xmm1, xmm1, xmm2
  vmovmskps r8d, xmm1
  and r8d, 3
  cmp r8d, 3
  jne .qn
  vbroadcastss xmm1, [r10 + rax*8]                ; the three edges' functions
  vmulps xmm1, xmm1, [r11]
  vbroadcastss xmm2, [r10 + rax*8 + 4]
  vmulps xmm2, xmm2, [r11 + 16]
  vaddps xmm1, xmm1, xmm2
  vaddps xmm1, xmm1, [r11 + 32]
  vxorps xmm2, xmm2, xmm2
  test r9d, r9d
  jz .le
  vcmpleps xmm1, xmm2, xmm1                       ; 0 <= e
  jmp .t
.le:
  vcmpleps xmm1, xmm1, xmm2                       ; e <= 0
.t:
  vmovmskps r8d, xmm1
  and r8d, 7
  cmp r8d, 7
  je .no
.qn:
  mov eax, [rdx + rax*4]
  jmp .q
.yes:
  mov eax, 1
  ret
.no:
  xor eax, eax
  ret

; cc_orient(ecx, edx, r8d = three of the polygon's vertices, cc_clip) -> xmm0: the determinant of
; their clip (x, y, w), negative when they turn clockwise on the screen (w > 0).  Clobbers rax,
; xmm0-xmm5
cc_orient:
  mov rax, [cc_clip_ptr]
  shl ecx, 4
  shl edx, 4
  shl r8d, 4
  vmovaps xmm0, [rax + rcx]                       ; p, q, r: (x, y, z, w)
  vmovaps xmm1, [rax + rdx]
  vmovaps xmm2, [rax + r8]
  vpermilps xmm3, xmm1, 0x0d                      ; q x r over (x, y, w): (qy rw - qw ry,
  vpermilps xmm4, xmm2, 0x13                      ; qw rx - qx rw, qx ry - qy rx)
  vmulps xmm3, xmm3, xmm4
  vpermilps xmm4, xmm1, 0x13
  vpermilps xmm5, xmm2, 0x0d
  vmulps xmm4, xmm4, xmm5
  vsubps xmm3, xmm3, xmm4
  vpermilps xmm4, xmm0, 0x34                      ; p . (q x r)
  vmulps xmm3, xmm3, xmm4
  vmovshdup xmm4, xmm3
  vaddss xmm4, xmm3, xmm4
  vmovhlps xmm5, xmm5, xmm3
  vaddss xmm0, xmm4, xmm5
  ret

; cc_qok(ecx = a quad's split: 1 along q0-q2, 0 along q1-q3) -> eax: 1 when its two triangles turn
; the same way (cc_orient: both negative, or neither).  Clobbers the volatile registers
cc_qok:
  push rsi
  push rdi
  sub rsp, 40
  mov esi, ecx
  test esi, esi
  jz .d13
  xor ecx, ecx                                    ; (q0, q1, q2), (q2, q3, q0)
  mov edx, 1
  mov r8d, 2
  call cc_orient
  call .neg
  mov edi, eax
  mov ecx, 2
  mov edx, 3
  xor r8d, r8d
  call cc_orient
  jmp .cmp
.d13:
  mov ecx, 3                                      ; (q3, q0, q1), (q1, q2, q3)
  xor edx, edx
  mov r8d, 1
  call cc_orient
  call .neg
  mov edi, eax
  mov ecx, 1
  mov edx, 2
  mov r8d, 3
  call cc_orient
.cmp:
  call .neg
  xor eax, edi
  xor eax, 1
  add rsp, 40
  pop rdi
  pop rsi
  ret
.neg:                                             ; (eax = 1 when xmm0 < 0)
  vxorps xmm1, xmm1, xmm1
  xor eax, eax
  vucomiss xmm1, xmm0
  seta al
  ret

; put_vertex(rcx = a vertex's 16 words, rdx = 8 words of colour and normal instead of its own (the
; flat-shaded vertex's: its words 4-11, rdx - 16 its place), or 0): into the open record (a full
; one goes out first: a record holds whole triangles and segments, REC_VMAX and REC_VMAXL multiples
; of 6).  Its lighting place into lpos: its own, but lit and flat-shaded its provoking vertex's (the
; GEs light a flat primitive once, at that vertex: docs/re/hle-opengl.md "Flat shading under
; lighting"); the first that differs from its vertex makes the record keep them (rec_lpos), from
; then on REC_VMAXL vertices at most
put_vertex:
  V4
  mov eax, [rec_n]
  mov r8d, REC_VMAX
  cmp dword [rec_lpos], 0
  jne .lcap
.cap:
  cmp eax, r8d
  jae .full
.room:
  vmovdqu64 zmm16, [rcx]
  vmovdqa64 xmm17, xmm16                          ; (its own place)
  test rdx, rdx
  jnz .flat
.put:                                             ; (eax = rec_n, xmm17 the lighting place)
  mov r8d, eax
  shl r8d, 6
  mov r9, [grec_ptr]
  vmovdqa64 [r9 + r8 + REC_VW * 4], zmm16
  shr r8d, 2
  mov r9, [lpos_ptr]
  vmovdqa64 [r9 + r8], xmm17
  inc eax
  mov [rec_n], eax
  ret
.lcap:
  mov r8d, REC_VMAXL
  jmp .cap
.flat:
  mov r8d, 0x0ff0                                 ; the colour and the normal: words 4-11
  kmovw k1, r8d
  vmovdqu32 zmm16{k1}, [rdx - 16]
  mov r8, [gcur]
  cmp dword [r8 + gls.lit], 0
  je .put
  cmp dword [r8 + gls.rgb], 0
  je .put
  vpcmpeqd k1, xmm17, [rdx - 16]                  ; the provoking vertex's place
  kmovb r8d, k1
  cmp r8d, 15
  je .put
  vmovups xmm17, [rdx - 16]
  cmp dword [rec_lpos], 0
  jne .put
.places:
  cmp eax, REC_VMAXL                              ; (no room for the places: the record out first)
  jb .placed
  call .out
  jmp .places
.placed:
  mov dword [rec_lpos], 1
  vmovdqu64 zmm16, [rcx]
  mov r8d, 0x0ff0
  kmovw k1, r8d
  vmovdqu32 zmm16{k1}, [rdx - 16]
  vmovups xmm17, [rdx - 16]
  jmp .put
.full:
  call .out
  jmp put_vertex
  V4_ELSE                                         ; (the same in halves; every vector register as it was)
  sub rsp, 72
  vmovdqu [rsp], ymm4
  vmovdqu [rsp + 32], ymm5
.again3:
  mov eax, [rec_n]
  mov r8d, REC_VMAX
  mov r9d, REC_VMAXL
  cmp dword [rec_lpos], 0
  cmovne r8d, r9d
  cmp eax, r8d
  jae .full3
  vmovdqu ymm4, [rcx]
  vmovdqu ymm5, [rcx + 32]
  test rdx, rdx
  jz .own3
  vpblendd ymm4, ymm4, [rdx - 16], 0xf0           ; words 4-7, 8-11
  vpblendd ymm5, ymm5, [rdx + 16], 0x0f
.own3:
  mov r8d, eax
  shl r8d, 6
  mov r9, [grec_ptr]
  vmovdqu [r9 + r8 + REC_VW * 4], ymm4
  vmovdqu [r9 + r8 + REC_VW * 4 + 32], ymm5
  vmovdqu xmm4, [rcx]                             ; its own place, or the provoking vertex's
  test rdx, rdx
  jz .place3
  mov r9, [gcur]
  cmp dword [r9 + gls.lit], 0
  je .place3
  cmp dword [r9 + gls.rgb], 0
  je .place3
  vpcmpeqd xmm5, xmm4, [rdx - 16]
  vpmovmskb r9d, xmm5
  cmp r9d, 0xffff
  je .place3
  cmp dword [rec_lpos], 0
  jne .theirs3
  cmp eax, REC_VMAXL                              ; (no room for the places: the record out first)
  jae .full3
  mov dword [rec_lpos], 1
.theirs3:
  vmovdqu xmm4, [rdx - 16]
.place3:
  shr r8d, 2
  mov r9, [lpos_ptr]
  vmovdqu [r9 + r8], xmm4
  inc eax
  mov [rec_n], eax
  vmovdqu ymm4, [rsp]
  vmovdqu ymm5, [rsp + 32]
  add rsp, 72
  ret
.full3:
  call .out
  jmp .again3
  V4_END
.out:                                             ; the record out, or what of it has ended, if any
  push rcx                                        ; has -> eax = rec_n; keeps rcx, rdx
  push rdx
  sub rsp, 32
  cmp dword [rec_held], 0
  jne .ended
  mov eax, [rec_prim]                             ; (its whole triangles or segments: lighting that
  lea rcx, [rk_verts]                             ; comes on inside a long primitive can want the
  movzx ecx, byte [rcx + rax]                     ; first place in the middle of one)
  mov eax, [rec_n]
  xor edx, edx
  div ecx
  imul eax, ecx
  mov [rec_held], eax
.ended:
  call rec_split
  add rsp, 32
  pop rdx
  pop rcx
  mov eax, [rec_n]
  ret

; ls_seg(rcx = a segment's first vertex, rdx = its second, as put_vertex took them; after both were
; put): line stipple (gls.lson, a line record).  The count at the segment's first DRAWN pixel goes
; into ls_n for the record's segment (rec_n - 2) / 2 (gl.vert ls_first finds that pixel), then the
; count goes on by the pixels the segment draws along its major axis: the centres from its start
; (on it) to its end (not), both ends on the RE's 1/16 grid as gl.vert snaps them.  That is the
; GEs' rule (probes 2026-12-02, docs/re-raster.md "Line stipple": StippleInit is this count, less 1
; where the pixel at the segment's start isn't drawn; from 0 at each line and each draw).  Both
; vertices through the record's matrix and the viewport (hgl_cmov's transform; a draw's record: the
; identity); a vertex at or behind the eye (w <= 0) makes the count 0.  The record goes out when
; ls_n is full.  Clobbers the volatile registers.
ls_seg:
  mov r8, [gcur]
  cmp dword [r8 + gls.lson], 0
  je .ret
  cmp dword [rec_prim], 1
  jne .ret
  push rbx
  push rsi
  push rdi
  sub rsp, 32
  mov rbx, r8
  mov rsi, rcx
  mov rdi, rdx
  call cur_mvp
  lea rax, [mvp]
  cmp dword [rec_clip], 0
  je .m
  lea rax, [ident]
.m:
  mov rcx, rsi
  call ls_win
  seta r10b
  vmovaps xmm4, xmm0
  mov rcx, rdi
  call ls_win
  seta r11b
  cmp dword [rbx + gls.snap], 0                   ; both ends on the RE's grid, as gl.vert snap:
  jne .grid                                       ; IRIS GL's (ceil(16 v) - 1/2) / 16, OpenGL's
  cmp dword [rbx + gls.ogl], 0                    ; (floor(16 v + 3/128) + 1/2) / 16 (the margin
                                                  ; since 2026-12-06: docs/re/hle-opengl.md
                                                  ; "Pixels: the vertex grid, lines, points")
  jne .ns
  vroundps xmm4, xmm4, 2                          ; subpixel(FALSE): the ends at their pixels'
  vroundps xmm0, xmm0, 2                          ; centres (ceil(v) - 1/2: gl.vert snap), both end
                                                  ; pixels drawn; the count goes
  vsubps xmm1, xmm0, xmm4                         ; on by their distance along the major axis
  vandps xmm1, xmm1, [abs_mask]                   ; (the pixels drawn less the shared end: the
  vshufps xmm2, xmm1, xmm1, 0x55                  ; GEs', probes 2026-12-02)
  vmaxss xmm0, xmm1, xmm2
  jmp .cnt
.grid:
  vmulps xmm4, xmm4, [f4_16]
  vmulps xmm0, xmm0, [f4_16]
  cmp dword [rbx + gls.ogl], 0
  jne .gsn
  vroundps xmm4, xmm4, 2
  vroundps xmm0, xmm0, 2
  vsubps xmm4, xmm4, [f4_half]
  vsubps xmm0, xmm0, [f4_half]
  jmp .sn
.gsn:
  vaddps xmm4, xmm4, [f4_snapup]                  ; (a value within 3/2048 pixel below a 1/16
  vaddps xmm0, xmm0, [f4_snapup]                  ; line goes to the cell above)
  vroundps xmm4, xmm4, 1
  vroundps xmm0, xmm0, 1
  vaddps xmm4, xmm4, [f4_half]
  vaddps xmm0, xmm0, [f4_half]
.sn:
  vmulps xmm4, xmm4, [f4_inv16]
  vmulps xmm0, xmm0, [f4_inv16]
.ns:
  vsubps xmm1, xmm0, xmm4                         ; the major axis (|dx| >= |dy|: x) into lane 0
  vandps xmm2, xmm1, [abs_mask]
  vshufps xmm3, xmm2, xmm2, 0x55
  vcomiss xmm2, xmm3
  jae .xm
  vshufps xmm4, xmm4, xmm4, 0x55
  vshufps xmm0, xmm0, xmm0, 0x55
  vshufps xmm1, xmm1, xmm1, 0x55
.xm:
  vsubss xmm4, xmm4, [f_half]                     ; the pixels drawn along it, the centres from the
  vsubss xmm0, xmm0, [f_half]                     ; start (on it) to the end (not): gl.vert ls_len
  vxorps xmm2, xmm2, xmm2
  vcomiss xmm1, xmm2
  jb .neg
  vroundss xmm0, xmm0, xmm0, 2                    ; ceil(e - 1/2) - ceil(s - 1/2)
  vroundss xmm4, xmm4, xmm4, 2
  vsubss xmm0, xmm0, xmm4
  jmp .gcnt
.neg:
  vroundss xmm0, xmm0, xmm0, 1                    ; floor(s - 1/2) - floor(e - 1/2)
  vroundss xmm4, xmm4, xmm4, 1
  vsubss xmm0, xmm4, xmm0
.gcnt:
  cmp dword [rbx + gls.rgb], 0                    ; a smooth line (kind 5: rec_flush): a pixel less
  je .cnt                                         ; (its band takes both end pixels; the GEs'
  cmp dword [rbx + gls.lsm], 0                    ; StippleInits of random smooth polylines, width
  je .cnt                                         ; 3, probes 2026-12-02)
  vsubss xmm0, xmm0, [f_one]
  vxorps xmm1, xmm1, xmm1
  vmaxss xmm0, xmm0, xmm1
.cnt:
  vminss xmm0, xmm0, [f_ls_max]
  vcvtss2si edx, xmm0
  and r10b, r11b
  jnz .len
  xor edx, edx
.len:
  mov eax, [rec_n]
  shr eax, 1
  dec eax                                         ; (the segment)
  js .out
  cmp eax, LS_SEGMAX
  jae .out
  mov ecx, [rbx + gls.lsn]
  lea r8, [ls_n]
  mov [r8 + rax*4], ecx
  add ecx, edx
  mov [rbx + gls.lsn], ecx
  inc eax
  cmp eax, LS_SEGMAX
  jb .out
  call rec_flush
.out:
  add rsp, 32
  pop rdi
  pop rsi
  pop rbx
.ret:
  ret

; ls_win(rcx = a position (x, y, z, w), rax = a matrix (column-major), rbx = gls) -> xmm0 = its
; window (x, y) (the viewport's: vx + (x / w + 1) vw / 2), flags "above" when w > 0.  Keeps rax;
; clobbers xmm1-xmm3.
ls_win:
  MV 4, xmm0, xmm1, rcx, rax
  vshufps xmm1, xmm0, xmm0, 0xff                  ; w
  vdivps xmm0, xmm0, xmm1
  vbroadcastss xmm2, [f_one]
  vaddps xmm0, xmm0, xmm2
  vmovsd xmm2, [rbx + gls.vp + 8]                 ; (w, h)
  vmulps xmm0, xmm0, xmm2
  vmulps xmm0, xmm0, [f4_half]
  vmovsd xmm3, [rbx + gls.vp]                     ; (x, y)
  vaddps xmm0, xmm0, xmm3
  vxorps xmm2, xmm2, xmm2
  vucomiss xmm1, xmm2
  ret

; placed(rsi = a record's header) -> eax = 1 if the scissor holds pixels: its [8..11] scissor (the
; screen mask at the window's origin, clamped to the window) and [12..15] viewport (at the window's
; origin)
placed:
  mov r8, [gcur]
  mov eax, [r8 + gls.sc]                          ; x0, x1
  mov ecx, [r8 + gls.sc + 8]
  xor edx, edx
  cmp eax, edx
  cmovl eax, edx
  mov edx, [r8 + gls.ww]
  dec edx
  cmp ecx, edx
  cmovg ecx, edx
  add eax, [r8 + gls.wx]
  add ecx, [r8 + gls.wx]
  mov [rsi + 8*4], eax
  mov [rsi + 10*4], ecx
  mov eax, [r8 + gls.sc + 4]                      ; y0, y1
  mov ecx, [r8 + gls.sc + 12]
  xor edx, edx
  cmp eax, edx
  cmovl eax, edx
  mov edx, [r8 + gls.wh]
  dec edx
  cmp ecx, edx
  cmovg ecx, edx
  add eax, [r8 + gls.wy]
  add ecx, [r8 + gls.wy]
  mov [rsi + 9*4], eax
  mov [rsi + 11*4], ecx
  vcvtsi2ss xmm1, xmm1, dword [r8 + gls.wx]
  vaddss xmm0, xmm1, [r8 + gls.vp]
  vmovss [rsi + 12*4], xmm0
  vcvtsi2ss xmm1, xmm1, dword [r8 + gls.wy]
  vaddss xmm0, xmm1, [r8 + gls.vp + 4]
  vmovss [rsi + 13*4], xmm0
  mov eax, [r8 + gls.vp + 8]
  mov [rsi + 14*4], eax
  mov eax, [r8 + gls.vp + 12]
  mov [rsi + 15*4], eax
  xor eax, eax
  mov ecx, [rsi + 8*4]
  cmp ecx, [rsi + 10*4]
  jg .out
  mov ecx, [rsi + 9*4]
  cmp ecx, [rsi + 11*4]
  jg .out
  mov eax, 1
.out:
  ret

; buffers() -> eax: what the draw buffers are, as a record's [19] (0 / 1 one bank, 2 both, 3 none),
; ecx: the flags they add to a GL record's [7], and edx: a Fill's, Edge's or Image's a for them (0:
; the colour's own); or eax = -1: a draw mode not kept (the cursor's: nothing drawn).  NORMALDRAW: the
; banks u.hi A2 names.  PUPDRAW, OVERDRAW and UNDERDRAW: the planes gl_plane names (the raster's
; plane state, since 2026-12-06: OVERDRAW had drawn into the popup planes, GUESS), ecx F_POPUP | the
; planes k << 17 | the mask << 19 (gl.frag), edx their a, eax 0 (a plane draw writes no colour
; buffer: raster.comp plane_put).  Clobbers r8
buffers:
  mov r8, [gcur]
  xor ecx, ecx
  xor edx, edx
  mov eax, [r8 + gls.dmode]
  cmp eax, 0x10
  je .normal
  cmp eax, 0x20
  je .plane
  cmp eax, 0x40
  je .plane
  cmp eax, 0x80
  jne .none
.plane:
  call gl_plane
  mov edx, eax
  mov ecx, eax                                    ; the planes k, [7] bits 18:17
  and ecx, 0x30
  shl ecx, 13
  mov r8d, eax                                    ; the mask, [7] bits 26:19
  and r8d, 0xff00
  shl r8d, 11
  or ecx, r8d
  or ecx, F_POPUP
  xor eax, eax
  ret
.normal:
  mov eax, [r8 + gls.nbuf]
  test eax, eax
  jz .nobuf
  cmp eax, 1
  ja .both
  mov eax, [r8 + gls.bank]
  ret
.both:
  mov eax, 2
  ret
.nobuf:
  mov eax, 3
  ret
.none:
  mov eax, -1
  ret

; clipt() -> eax: a record's clip test, [18] (gls.clip: the window's clip ID, hgl_window), or none
; in PUPDRAW, OVERDRAW and UNDERDRAW, whose 0x8000 the GEs send with bit 0 clear (OVERDRAW's
; 0x01204000, UNDERDRAW's and PUPDRAW's 0x0120407C in gt5's igl state, ov2's OVERDRAW 0x01004000:
; INFERRED by injection, 2026-12-06; the overlay's and underlay's own clip IDs, plane word 2's bits
; 7:4 and 3:1, aren't modelled).  Clobbers rax alone
clipt:
  mov rax, [gcur]
  cmp dword [rax + gls.dmode], 0x10
  je .n
  xor eax, eax
  ret
.n:
  push r8                                         ; (multisampled: bit 16, a colour put tags the
  push r9                                         ; pixel: its samples the buffer's colour at the
  call ms_on                                      ; next multisample fragment; raster.comp put,
  shl eax, 16                                     ; gl.frag; docs/re-raster.md "Multisampling")
  mov r8, [gcur]
  or eax, [r8 + gls.clip]
  pop r9
  pop r8
  ret

; ── fog (docs/re/hle-irisgl.md "fogvertex", hle-opengl.md "glFog") ────────────────────────────────
; Neither the JIT nor the reference model draws fog (re-raster.md: not modelled), so the HLE takes
; the APIs' definitions: the colour toward the fog's by f of the eye distance |eye z| (GL's
; LINEAR (end - z) / (end - start), EXP e^(-density z), EXP2 e^(-(density z)^2)), per pixel
; (gl.frag), RGB only.  IRIS GL's vertex fog (FG_VTX_*) is drawn as its pixel fog.

; ── the GEs' evaluators: IRIS GL's NURBS surfaces, OpenGL's glMap1 / glMap2 (hle-irisgl.md ───────
; "Evaluated surfaces", hle-opengl.md "Evaluators")
; libgl's NURBS tessellator (gl_x_surfpts, gl_x_bgntmesh / bgnqstrip / surfmesh, s2ftmesh /
; s2fqstrip / s2foutline, swaptmesh, endsurf) cuts a trimmed surface into Bezier patches and sends
; each as u.hi 0E and its points, then meshes of (s, t) for the GEs to evaluate (recc2: powerflip's
; textured, trimmed NURBS, a bicubic vertex patch and a bilinear texture patch).  OpenGL's maps
; are the GEs' too (gt3's eval1 and eval2): libGLcore's __glvenim_EnableMap sends an enabled map
; (and glMap1 / glMap2 one already enabled) as SGI's cp_setup_evaluator1 / 2 (u.hi B9 / 0E) and its
; points, and glDisable cp_disable_evaluator (u.hi F2); glEvalCoord1 / 2 are u.lo 76 / 39 (the
; meshes and points libGLcore's own u.lo 76 / 39 between a begin and an end).  The targets
; (CONFIRMED, libGLcore's sub_DB308D4 / DB30DA8): 0 the vertex (VERTEX_3, VERTEX_4: the points'
; coordinates tell), 1 the texture coordinate (the highest TEXTURE_COORD_n on), 2 the colour
; (COLOR_4 in RGB mode, INDEX in colour-index mode), 3 the normal

; u.hi 0E (8 words): a surface's map: {target, a point's coordinates (1-4), u order, v order, u0,
; u1, v0, v1}; its points follow, u.hi BF / 0F / 10 / 11 (hgl_evpt).  Orders past 8 x 8 points
; (EV_MAXP) aren't kept
hgl_evdef:
  cmp edx, 8
  jb .out
  mov r8, [gcur]
  mov eax, [rcx]
  cmp eax, 4
  jae .out
  mov [r8 + gls.evcur], eax
  mov dword [r8 + gls.evn + rax*4], 0
  mov dword [r8 + gls.evdim + rax*4], 0
  mov r9d, [rcx + 8]                              ; u order, v order: 1-8 each
  mov r10d, [rcx + 12]
  lea edx, [r9 - 1]
  cmp edx, 7
  ja .out
  lea edx, [r10 - 1]
  cmp edx, 7
  ja .out
  mov [r8 + gls.evuo + rax*4], r9d
  mov [r8 + gls.evvo + rax*4], r10d
  mov edx, [rcx + 4]                              ; (its coordinates: 1-4)
  lea r9d, [rdx - 1]
  cmp r9d, 3
  ja .out
  mov [r8 + gls.evdim + rax*4], edx
  shl eax, 4                                      ; the domain
  vmovups xmm0, [rcx + 16]
  vmovups [r8 + gls.evdom + rax], xmm0
.out:
  ret

; u.hi B9 (5 words): cp_setup_evaluator1, a curve's map: {target, a point's coordinates (1-4),
; order, u0, u1}, kept as target + 4, a surface's map of v order 1 over v 0 .. 1 (ev_eval at v = 0
; is the curve's); its points follow (hgl_evpt).  Orders past 8 aren't kept (GL's limit on the RE
; not read)
hgl_evdef1:
  cmp edx, 5
  jb .out
  mov r8, [gcur]
  mov eax, [rcx]
  cmp eax, 4
  jae .out
  add eax, 4
  mov [r8 + gls.evcur], eax
  mov dword [r8 + gls.evn + rax*4], 0
  mov dword [r8 + gls.evdim + rax*4], 0
  mov r9d, [rcx + 8]                              ; the order: 1-8
  lea edx, [r9 - 1]
  cmp edx, 7
  ja .out
  mov [r8 + gls.evuo + rax*4], r9d
  mov dword [r8 + gls.evvo + rax*4], 1
  mov edx, [rcx + 4]                              ; (its coordinates: 1-4)
  lea r9d, [rdx - 1]
  cmp r9d, 3
  ja .out
  mov [r8 + gls.evdim + rax*4], edx
  shl eax, 4                                      ; the domain: (u0, u1, 0, 1)
  mov r9d, [rcx + 12]
  mov [r8 + gls.evdom + rax], r9d
  mov r9d, [rcx + 16]
  mov [r8 + gls.evdom + rax + 4], r9d
  mov dword [r8 + gls.evdom + rax + 8], 0
  mov dword [r8 + gls.evdom + rax + 12], 0x3f800000
.out:
  ret

; u.hi F2 (2 words): cp_disable_evaluator {1 a curve's or 2 a surface's, target}: that map off
; (libGLcore sends it when a map's glDisable leaves its target none on)
hgl_evdis:
  cmp edx, 2
  jb .out
  mov r8, [gcur]
  mov eax, [rcx + 4]
  cmp eax, 4
  jae .out
  cmp dword [rcx], 1
  jne .off
  add eax, 4
.off:
  mov dword [r8 + gls.evdim + rax*4], 0
.out:
  ret

; u.hi BF / 0F / 10 / 11 (1 / 2 / 3 / 4 floats): cp_eval_data1f .. 4f, the map being defined's next
; point (coordinates not given 0, w 1), in the order they come (t fastest: ev_eval)
hgl_evpt1:
  mov eax, 1
  jmp evpt
hgl_evpt2:
  mov eax, 2
  jmp evpt
hgl_evpt3:
  mov eax, 3
  jmp evpt
hgl_evpt4:
  mov eax, 4
evpt:
  cmp edx, eax
  jb .out
  mov r8, [gcur]
  mov r9d, [r8 + gls.evcur]
  cmp r9d, 8
  jae .out
  mov r10d, [r8 + gls.evn + r9*4]
  cmp r10d, EV_MAXP
  jae .out
  inc dword [r8 + gls.evn + r9*4]
  imul r11d, r9d, EV_MAXP
  add r11d, r10d
  shl r11d, 4
  lea r11, [r8 + gls.evpts + r11]
  mov dword [r11], 0                              ; (0, 0, 0, 1), then the coordinates given
  mov dword [r11 + 4], 0
  mov dword [r11 + 8], 0
  mov dword [r11 + 12], 0x3f800000
  xor edx, edx
.c:
  mov r9d, [rcx + rdx*4]
  mov [r11 + rdx*4], r9d
  inc edx
  cmp edx, eax
  jb .c
.out:
  ret

; u.lo 07 (1 word, 0xDEADBEEF): an evaluated mesh begins (gl_x_bgntmesh, bgnqstrip and surfmesh all
; send it: a quad strip's vertices make a tmesh's triangles), its vertices u.lo 39, swaps u.lo 09,
; its end u.lo 08: a tmesh
hgl_evbgn:
  mov eax, PR_TMESH
  jmp bgn

; u.hi 05 (1 word): the surface ends (gl_x_endsurf): nothing kept to drop
hgl_evend:
  ret

; bern(ecx = an order n, 1-8; xmm0 = a; rdx = B[8]; r8 = dB[8]): the degree n - 1 Bernstein basis at
; a, B[i] = C(n - 1, i) a^i (1 - a)^(n - 1 - i), and its derivative, dB[i] = (n - 1) (B'[i - 1] -
; B'[i]) from the degree n - 2 basis B' (0 past its ends).  Clobbers eax, r9d, xmm1-xmm4
bern:
  vmovss xmm1, [f_one]
  vsubss xmm1, xmm1, xmm0                         ; 1 - a
  xor eax, eax
.z:
  mov dword [rdx + rax*4], 0
  mov dword [r8 + rax*4], 0
  inc eax
  cmp eax, 8
  jb .z
  mov dword [rdx], 0x3f800000                     ; degree 0: B = (1)
  mov r9d, 1                                      ; (its functions now)
.deg:
  cmp r9d, ecx
  jae .done
  lea eax, [r9 + 1]                               ; the degree n - 2 basis: the derivative from it
  cmp eax, ecx
  jne .raise
  vcvtsi2ss xmm3, xmm3, r9d
  xor eax, eax
.dl:
  vxorps xmm2, xmm2, xmm2
  test eax, eax
  jz .d0
  vmovss xmm2, [rdx + rax*4 - 4]
.d0:
  vsubss xmm2, xmm2, [rdx + rax*4]
  vmulss xmm2, xmm2, xmm3
  vmovss [r8 + rax*4], xmm2
  inc eax
  cmp eax, ecx
  jb .dl
.raise:                                           ; one degree up: B[i] = (1 - a) B[i] + a B[i - 1]
  mov eax, r9d
.rl:
  vmulss xmm2, xmm1, [rdx + rax*4]
  vmulss xmm4, xmm0, [rdx + rax*4 - 4]
  vaddss xmm2, xmm2, xmm4
  vmovss [rdx + rax*4], xmm2
  dec eax
  jnz .rl
  vmulss xmm2, xmm1, [rdx]
  vmovss [rdx], xmm2
  inc r9d
  jmp .deg
.done:
  ret

; ev_eval(ecx = the target, xmm0 = s, xmm1 = t) -> ev_p, ev_ps, ev_pt: the target's patch at (s, t)
; mapped onto its domain ((s - u0) / (u1 - u0), (t - v0) / (v1 - v0)), and its partials in those
; (the domain's scale left out: a normal's direction doesn't need it).  s takes the u order and
; range, t the v, and point (i, j) (i along s, j along t) is the (j + v order x i)th sent: t
; fastest (CONFIRMED by injection through the model: a 2 x 3 patch over [0, 1] x [-1, 1] landed
; on that order's points and on none of the other three's).  Clobbers rax, rcx, rdx, r8-r11,
; xmm0-xmm5
ev_eval:
  push rbx
  push r12
  sub rsp, 40
  mov rbx, [gcur]
  mov r12d, ecx
  mov eax, ecx
  shl eax, 4
  vmovss xmm2, [rbx + gls.evdom + rax]            ; a
  vmovss xmm3, [rbx + gls.evdom + rax + 4]
  vsubss xmm3, xmm3, xmm2
  vsubss xmm0, xmm0, xmm2
  vxorps xmm4, xmm4, xmm4
  vucomiss xmm3, xmm4
  je .a0
  vdivss xmm0, xmm0, xmm3
  jmp .a1
.a0:
  vxorps xmm0, xmm0, xmm0
.a1:
  vmovss [rsp + 32], xmm0
  vmovss xmm2, [rbx + gls.evdom + rax + 8]        ; b
  vmovss xmm3, [rbx + gls.evdom + rax + 12]
  vsubss xmm3, xmm3, xmm2
  vsubss xmm1, xmm1, xmm2
  vucomiss xmm3, xmm4
  je .b0
  vdivss xmm1, xmm1, xmm3
  jmp .b1
.b0:
  vxorps xmm1, xmm1, xmm1
.b1:
  vmovss [rsp + 36], xmm1
  mov ecx, [rbx + gls.evuo + r12*4]
  vmovss xmm0, [rsp + 32]
  lea rdx, [ev_bu]
  lea r8, [ev_dbu]
  call bern
  mov ecx, [rbx + gls.evvo + r12*4]
  vmovss xmm0, [rsp + 36]
  lea rdx, [ev_bv]
  lea r8, [ev_dbv]
  call bern
  vxorps xmm3, xmm3, xmm3                         ; P, Ps, Pt
  vxorps xmm4, xmm4, xmm4
  vxorps xmm5, xmm5, xmm5
  imul r10d, r12d, EV_MAXP                        ; (the target's first point)
  lea r11, [ev_bu]                                ; (the bases: bu, dbu, bv, dbv, 32 bytes each)
  xor r8d, r8d                                    ; j
.j:
  cmp r8d, [rbx + gls.evvo + r12*4]
  jae .sum
  xor r9d, r9d                                    ; i
.i:
  cmp r9d, [rbx + gls.evuo + r12*4]
  jae .jn
  mov eax, [rbx + gls.evvo + r12*4]               ; k = j + v order x i
  imul eax, r9d
  add eax, r8d
  add eax, r10d
  shl eax, 4
  vmovups xmm0, [rbx + gls.evpts + rax]
  vmovss xmm1, [r11 + r9*4]                       ; B(i) B(j)
  vmulss xmm1, xmm1, [r11 + 64 + r8*4]
  vbroadcastss xmm1, xmm1
  vmulps xmm1, xmm1, xmm0
  vaddps xmm3, xmm3, xmm1
  vmovss xmm1, [r11 + 32 + r9*4]                  ; B'(i) B(j)
  vmulss xmm1, xmm1, [r11 + 64 + r8*4]
  vbroadcastss xmm1, xmm1
  vmulps xmm1, xmm1, xmm0
  vaddps xmm4, xmm4, xmm1
  vmovss xmm1, [r11 + r9*4]                       ; B(i) B'(j)
  vmulss xmm1, xmm1, [r11 + 96 + r8*4]
  vbroadcastss xmm1, xmm1
  vmulps xmm1, xmm1, xmm0
  vaddps xmm5, xmm5, xmm1
  inc r9d
  jmp .i
.jn:
  inc r8d
  jmp .j
.sum:
  vmovups [ev_p], xmm3
  vmovups [ev_ps], xmm4
  vmovups [ev_pt], xmm5
  add rsp, 40
  pop r12
  pop rbx
  ret

; ev_save() / ev_restore(): the current colour, index, normal and texture coordinate (and cbit) to
; ev_cur and back: an evaluated vertex's own (ev_attrs) don't stay current, as GL says (CONFIRMED,
; probe ev1: venice JIT's quad after a curve's colour map took the colour before it).  ev_restore
; puts the colour back into the material too when ev_attrs gave one (lmc_put).  Clobbers rax, rcx,
; r8, r9, xmm0
ev_save:
  mov r8, [gcur]
  lea r9, [ev_cur]
  vmovups xmm0, [r8 + gls.col]
  vmovups [r9], xmm0
  vmovups xmm0, [r8 + gls.nrm]
  vmovups [r9 + 16], xmm0
  vmovups xmm0, [r8 + gls.tc]
  vmovups [r9 + 32], xmm0
  mov eax, [r8 + gls.cidx]
  mov [r9 + 48], eax
  mov eax, [r8 + gls.cbit]
  mov [r9 + 52], eax
  ret
ev_restore:                                       ; (ecx: ev_attrs' flags)
  mov r8, [gcur]
  lea r9, [ev_cur]
  vmovups xmm0, [r9]
  vmovups [r8 + gls.col], xmm0
  vmovups xmm0, [r9 + 16]
  vmovups [r8 + gls.nrm], xmm0
  vmovups xmm0, [r9 + 32]
  vmovups [r8 + gls.tc], xmm0
  mov eax, [r9 + 48]
  mov [r8 + gls.cidx], eax
  mov eax, [r9 + 52]
  mov [r8 + gls.cbit], eax
  test ecx, 2
  jnz lmc_put
  ret

; ev_attrs(ecx = the first target: 0 a surface's, 4 a curve's; xmm0 = s, xmm1 = t) -> eax: bit 0
; its normal map on, bit 1 its colour map: the texture coordinate, colour and normal maps on, at
; (s, t) (ev_eval), as the current texture coordinate (its four: coordinates not given 0, q 1),
; colour (RGBA: hgl_c4f; an index, the 1-coordinate map of colour-index mode: hgl_glindexf) and
; normal (hgl_n3f), for the vertex after them (the caller's ev_save / ev_restore keep the current)
ev_attrs:
  push rbx
  push rsi
  push rdi
  sub rsp, 48
  mov rbx, [gcur]
  mov esi, ecx
  xor edi, edi
  vmovss [rsp + 32], xmm0
  vmovss [rsp + 36], xmm1
  cmp dword [rbx + gls.evdim + rsi*4 + 4], 0      ; the texture coordinate
  je .col
  lea ecx, [rsi + 1]
  vmovss xmm0, [rsp + 32]
  vmovss xmm1, [rsp + 36]
  call ev_eval
  vmovups xmm0, [ev_p]
  vmovups [rbx + gls.tc], xmm0
.col:
  cmp dword [rbx + gls.evdim + rsi*4 + 8], 0      ; the colour (or the index)
  je .nrm
  lea ecx, [rsi + 2]
  vmovss xmm0, [rsp + 32]
  vmovss xmm1, [rsp + 36]
  call ev_eval
  or edi, 2
  lea rcx, [ev_p]
  mov edx, 1
  cmp dword [rbx + gls.evdim + rsi*4 + 8], edx
  je .idx
  mov edx, 4
  call hgl_c4f
  jmp .nrm
.idx:
  call hgl_glindexf
.nrm:
  cmp dword [rbx + gls.evdim + rsi*4 + 12], 0     ; the normal
  je .out
  lea ecx, [rsi + 3]
  vmovss xmm0, [rsp + 32]
  vmovss xmm1, [rsp + 36]
  call ev_eval
  lea rcx, [ev_p]
  mov edx, 3
  call hgl_n3f
  or edi, 1
.out:
  mov eax, edi
  add rsp, 48
  pop rdi
  pop rsi
  pop rbx
  ret

; u.lo 76 (1 float): glEvalCoord1f's u (and glEvalMesh1's and glEvalPoint1's: libGLcore's own
; u.lo 76s): the curve's maps on at u (ev_attrs), then its vertex map's point as v4f's (VERTEX_4's
; w kept); the current values as they were after it (ev_restore).  Nothing without a vertex map,
; as GL says.  gt3's eval1 venice JIT's pixel for pixel
hgl_evc1:
  push rbx
  push rsi
  sub rsp, 72
  test edx, edx
  jz .out
  mov rbx, [gcur]
  cmp dword [rbx + gls.evdim + 4*4], 0
  je .out
  mov eax, [rcx]
  mov [rsp + 48], eax
  call ev_save
  mov ecx, 4
  vmovss xmm0, [rsp + 48]
  vxorps xmm1, xmm1, xmm1
  call ev_attrs
  mov esi, eax
  mov ecx, 4                                      ; the vertex
  vmovss xmm0, [rsp + 48]
  vxorps xmm1, xmm1, xmm1
  call ev_eval
  vmovups xmm0, [ev_p]
  vmovups [rsp + 32], xmm0
  lea rcx, [rsp + 32]
  mov edx, 4
  call hgl_v4f
  mov ecx, esi
  call ev_restore
.out:
  add rsp, 72
  pop rsi
  pop rbx
  ret

; u.lo 39 (2 floats): (s, t), a vertex for the GEs to evaluate (gl_x_s2ftmesh, s2fqstrip,
; s2foutline; OpenGL's glEvalCoord2f, glEvalMesh2's and glEvalPoint2's): the surface's texture
; coordinate, colour and normal maps on (ev_attrs); the vertex map's point (a rational one's w
; kept); its normal, as GL says, the partials' cross product (a rational map's of the projected
; point's partials), normalised, under AUTO_NORMAL (always in IRIS GL: its NURBS, recc2), else the
; normal map's, else the current normal (CONFIRMED, probe ev2: venice JIT's saddles lit by each);
; then the vertex as v4f's, and the current values as they were (ev_restore).  Nothing without a
; vertex map.  gt3's eval2 venice JIT's within 1 / 4095
hgl_evc2:
  push rbx
  push rsi
  sub rsp, 72
  cmp edx, 2
  jb .out
  mov rbx, [gcur]
  cmp dword [rbx + gls.evdim], 0
  je .out
  mov eax, [rcx]
  mov [rsp + 48], eax
  mov eax, [rcx + 4]
  mov [rsp + 52], eax
  call ev_save
  xor ecx, ecx                                    ; the texture coordinate, colour and normal
  vmovss xmm0, [rsp + 48]
  vmovss xmm1, [rsp + 52]
  call ev_attrs
  mov esi, eax                                    ; (its flags: ev_restore)
  xor ecx, ecx                                    ; the vertex
  vmovss xmm0, [rsp + 48]
  vmovss xmm1, [rsp + 52]
  call ev_eval
  vmovups xmm0, [ev_p]
  vmovaps [rsp + 32], xmm0
  cmp dword [rbx + gls.ogl], 0                    ; the partials' normal: IRIS GL's, or AUTO_NORMAL
  je .auto
  cmp dword [rbx + gls.evauto], 0
  je .nn
.auto:
  vmovups xmm1, [ev_ps]
  vmovups xmm2, [ev_pt]
  cmp dword [rbx + gls.evdim], 4                  ; rational: (X' w - X w') for each partial
  jne .nr
  vshufps xmm3, xmm0, xmm0, 0xff                  ; w
  vshufps xmm4, xmm1, xmm1, 0xff
  vmulps xmm1, xmm1, xmm3
  vmulps xmm4, xmm4, xmm0
  vsubps xmm1, xmm1, xmm4
  vshufps xmm4, xmm2, xmm2, 0xff
  vmulps xmm2, xmm2, xmm3
  vmulps xmm4, xmm4, xmm0
  vsubps xmm2, xmm2, xmm4
.nr:
  vxorps xmm5, xmm5, xmm5                         ; (lane 3 out of the cross product)
  vblendps xmm1, xmm1, xmm5, 1000b
  vblendps xmm2, xmm2, xmm5, 1000b
  vmovaps xmm0, xmm1                              ; Ps x Pt: toward the viewer on a face that's
  vmovaps xmm1, xmm2                              ; counter-clockwise in (s, t) and on the screen
  call cross                                      ; (INFERRED: recc2's lit faces match the JIT's)
  vdpps xmm3, xmm2, xmm2, 0x71
  vxorps xmm4, xmm4, xmm4
  vucomiss xmm3, xmm4
  jbe .nn
  vsqrtss xmm3, xmm3, xmm3
  vbroadcastss xmm3, xmm3
  vdivps xmm2, xmm2, xmm3
  vmovss [rbx + gls.nrm], xmm2
  vextractps [rbx + gls.nrm + 4], xmm2, 1
  vextractps [rbx + gls.nrm + 8], xmm2, 2
  mov dword [rbx + gls.cbit], 0
.nn:
  lea rcx, [rsp + 32]                             ; (the point)
  mov edx, 4
  call hgl_v4f
  mov ecx, esi
  call ev_restore
.out:
  add rsp, 72
  pop rsi
  pop rbx
  ret

; clip_block(rsi = the record, edi = the block's word, rbx = the GL state): the clip-plane block
; (gfx.inc): the planes on, and each in the record's object space, its eye-space plane times the
; modelview now (p . v_eye = (p V) . v_obj), for gl.vert's distances.  Clobbers rax, rcx, rdx, r10,
; xmm0-xmm4
clip_block:
  lea r10, [rsi + rdi*4]
  mov eax, [rbx + gls.cpon]
  mov [r10], eax
  call vtop                                       ; rax: the modelview
  xor ecx, ecx
.pl:
  mov edx, ecx
  shl edx, 4
  vmovups xmm0, [rbx + gls.cpl + rdx]
  vdpps xmm1, xmm0, [rax], 0xf1                   ; (p . its columns: the plane's a, b, c, d)
  vdpps xmm2, xmm0, [rax + 16], 0xf2
  vaddps xmm1, xmm1, xmm2
  vdpps xmm2, xmm0, [rax + 32], 0xf4
  vaddps xmm1, xmm1, xmm2
  vdpps xmm2, xmm0, [rax + 48], 0xf8
  vaddps xmm1, xmm1, xmm2
  vmovups [r10 + 4 + rdx], xmm1
  inc ecx
  cmp ecx, 6
  jb .pl
  ret

; u.lo 93 (5 words): IRIS GL's clipplane(i, CP_DEFINE, params) and OpenGL's glClipPlane(CLIP_PLANE0 +
; i, eqn): plane i (0-5, or GL's 0x3000-0x3005) as (a, b, c, d), taken into eye space by the
; modelview now, as GL says (p_eye = p V^-1; the GEs do so for IRIS GL, CONFIRMED by injection:
; hle-irisgl.md "User clip planes"): (a, b, c) by its 3 x 3's inverse transpose (invt3), d less the
; result . its translation, the modelview taken as affine (GUESS for a projective one).  recc2's
; projtex defines two (its projector's near and far: the projected texture only between)
hgl_clipdef:
  push rbx
  push rsi
  sub rsp, 40
  cmp edx, 5
  jb .out
  mov rsi, rcx
  mov ebx, [rsi]
  cmp ebx, 0x3000
  jb .i
  sub ebx, 0x3000
.i:
  cmp ebx, 6
  jae .out
  call vtop
  mov [rsp + 32], rax
  mov rdx, rax
  call invt3                                      ; (it3: the inverse transpose's columns)
  MV 3, xmm0, xmm1, rsi + 4, it3                  ; (a, b, c, 0) in eye space
  mov rax, [rsp + 32]
  vdpps xmm1, xmm0, [rax + 48], 0x71              ; d - that . the translation
  vmovss xmm2, [rsi + 16]
  vsubss xmm2, xmm2, xmm1
  vinsertps xmm0, xmm0, xmm2, 0x30
  mov r8, [gcur]
  shl ebx, 4
  vmovups [r8 + gls.cpl + rbx], xmm0
.out:
  add rsp, 40
  pop rsi
  pop rbx
  ret

; u.hi 30 (2 words): IRIS GL's clipplane(i, CP_ON / CP_OFF): {on (1.0 or 0), i}; OpenGL's enable is
; glEnable(CLIP_PLANE0 + i) (glcap)
hgl_clipon:
  cmp edx, 2
  jb .out
  mov edx, [rcx]                                  ; (on, then the plane: rcx last)
  mov ecx, [rcx + 4]
  jmp clip_set
.out:
  ret

; clip_set(plane ecx, on edx): plane ecx's bit in gls.cpon set (edx != 0, its sign ignored) or
; cleared
clip_set:
  cmp ecx, 6
  jae .out
  mov r8, [gcur]
  mov eax, 1
  shl eax, cl
  and edx, 0x7fffffff
  jz .off
  or [r8 + gls.cpon], eax
  ret
.off:
  not eax
  and [r8 + gls.cpon], eax
.out:
  ret

; fog_block(rsi = the record, edi = the block's word, rbx = the GL state): the fog block (gfx.inc):
; the mode, density, start, end, colour, OpenGL's fog index, the modelview's z row for gl.vert's
; eye z, and the projection's z and w rows' z and w terms for gl.frag's table (0 in the single
; matrix mode)
fog_block:
  sub rsp, 40
  lea rdx, [rsi + rdi*4]
  mov eax, [rbx + gls.fogm]
  mov [rdx], eax
  mov eax, [rbx + gls.fogp]
  mov [rdx + 4], eax
  mov eax, [rbx + gls.fogp + 4]
  mov [rdx + 8], eax
  mov eax, [rbx + gls.fogp + 8]
  mov [rdx + 12], eax
  mov eax, [rbx + gls.fogc]
  mov [rdx + 16], eax
  mov eax, [rbx + gls.fogc + 4]
  mov [rdx + 20], eax
  mov eax, [rbx + gls.fogc + 8]
  mov [rdx + 24], eax
  mov eax, [rbx + gls.fogi]
  mov [rdx + 28], eax
  mov [rsp + 32], rdx
  call vtop                                       ; the modelview (column-major): z's row is
  mov rdx, [rsp + 32]                             ; words 2, 6, 10, 14
  mov ecx, [rax + 2*4]
  mov [rdx + 32], ecx
  mov ecx, [rax + 6*4]
  mov [rdx + 36], ecx
  mov ecx, [rax + 10*4]
  mov [rdx + 40], ecx
  mov ecx, [rax + 14*4]
  mov [rdx + 44], ecx
  xor eax, eax                                    ; the projection: P's words 10, 11, 14, 15
  mov [rdx + 48], eax
  mov [rdx + 52], eax
  mov [rdx + 56], eax
  mov [rdx + 60], eax
  cmp dword [rbx + gls.mmode], 0                  ; (single: none, the continuous factor)
  je .np
  mov ecx, [rbx + gls.psp]
  shl ecx, 6
  lea r8, [rbx + gls.ps + rcx]
  mov eax, [r8 + 10*4]
  mov [rdx + 48], eax
  mov eax, [r8 + 11*4]
  mov [rdx + 52], eax
  mov eax, [r8 + 14*4]
  mov [rdx + 56], eax
  mov eax, [r8 + 15*4]
  mov [rdx + 60], eax
.np:
  add rsp, 40
  ret

; ── depth cueing (hle-irisgl.md "u.hi 51, 52") ───────────────────────────────────────────────────

; u.hi 51 (1 word): depthcue on (1) or off (0); ge.u's GE_DEPTHCUE (6.2's 0xFFEA5C50) keeps it at
; ctx+0x57AC and puts its colour stage into the vertex chain (ctx+0x3EF0)
SETF hgl_depthcue, gls.dcue, IS

; u.hi 52 (8 words): the range lRGBrange (RGB) and lshaderange (colour index) set up, as libgl
; works it out: zmin and zmax (floats in the depth's units: igl's winopen range is -2147479552 ..
; 2139095040), then a slope and an offset per channel, R, G, B, the colour's units the GEs' (0 ..
; 4095; colour index: the index's in R, the others 0): ge.u's GE_RGBRANGE keeps them at ctx+0x57A4,
; 0x57A8, 0x5784-0x578C and 0x5794-0x579C (CONFIRMED from its code); dc_colours uses them
SETFN hgl_rgbrange, gls.dcp, 8

; dc_colours(rbx = the context): depth cueing on the open record's vertices (rec_flush), as ge.u's
; colour stage (6.2's 0xFFE8C060 in RGB mode, 0xFFE8C1B8 in colour-index mode; CONFIRMED from its
; code) does on each vertex: its window depth z (the double the GEs keep at +0x70, here the clip
; z / w x the depth's scale + its offset in double, as hgl_cmov, then a float), clamped to [zmin,
; zmax], and each channel z x slope + offset (float32, the product rounded before the add), into
; R, G and B (the colour-index mode: the index alone); alpha kept.  The GEs' colour units over 4095
; here, as gl.vert takes RGB.  A vertex at w = 0 keeps its colour.  Clipped vertices: their
; colours come from the record's interpolation, where the GEs' stage may run after the clip
; (GUESS: where the stage sits in ge.u's chain wasn't read)
dc_colours:
  push rsi
  push rdi
  sub rsp, 40
  mov edi, [rec_n]
  test edi, edi
  jz .out
  call cur_mvp
  mov rsi, [grec_ptr]
  lea rsi, [rsi + REC_VW * 4]
.v:
  vmovups xmm0, [rsi]
  cmp dword [rec_clip], 0                         ; (a draw's record: clip coordinates already)
  jne .c
  call xform
.c:
  vshufps xmm1, xmm0, xmm0, 0xff                  ; w
  vxorps xmm2, xmm2, xmm2
  vucomiss xmm1, xmm2
  je .next
  jp .next
  vshufps xmm0, xmm0, xmm0, 0xaa
  vdivss xmm0, xmm0, xmm1                         ; z_ndc
  vcvtss2sd xmm0, xmm0, xmm0
  vcvtss2sd xmm1, xmm1, [rbx + gls.zw5]
  vmulsd xmm0, xmm0, xmm1
  vcvtss2sd xmm1, xmm1, [rbx + gls.zw6]
  vaddsd xmm0, xmm0, xmm1
  vcvtsd2ss xmm0, xmm0, xmm0                      ; z (the stage's fmov.ds)
  vmaxss xmm0, xmm0, [rbx + gls.dcp]              ; clamped: z < zmin -> zmin, z > zmax -> zmax
  vminss xmm0, xmm0, [rbx + gls.dcp + 4]
  vshufps xmm0, xmm0, xmm0, 0
  vmovups xmm1, [rbx + gls.dcp + 8]               ; (slopes R, G, B, offset R)
  vmovups xmm2, [rbx + gls.dcp + 20]              ; (offsets R, G, B, -)
  vmulps xmm0, xmm0, xmm1
  vaddps xmm0, xmm0, xmm2
  cmp dword [rbx + gls.rgb], 0
  je .ci
  vdivps xmm0, xmm0, [f4_af4095]
  vblendps xmm0, xmm0, [rsi + 16], 1000b          ; (alpha kept)
  vmovups [rsi + 16], xmm0
  jmp .next
.ci:
  vsubss xmm0, xmm0, [f_half]                     ; the index, 1/2 less: the raster stores its
  vmovss [rsi + 16], xmm0                         ; integer part and the stage adds no 1/2 (colorf
                                                  ; does: hle-irisgl.md "The colour commands"), and
                                                  ; gl.frag rounds (CONFIRMED by venice JIT's frame
                                                  ; of gt5's igl ci_depthcue)
.next:
  add rsi, VWORDS * 4
  dec edi
  jnz .v
.out:
  add rsp, 40
  pop rdi
  pop rsi
  ret

; u.hi 53 (1 word, a float): fogvertex(FG_ON) 1.0, FG_OFF 0.0 (td_sf's skyfly: {1.0})
SETF hgl_fogon, gls.fogon, FNZ

; u.hi 54 (6 words): fogvertex's definition: the mode (FG_VTX_EXP 2, VTX_LIN 3, PIX_EXP 4, PIX_LIN
; 5, VTX_EXP2 6, PIX_EXP2 7: IRIX 5.3's GL/glconsts.h), then the density (the EXPs) or the start
; and end (the LINs), then R, G, B.  td_sf's skyfly: {7, 0.025, 0.025, 0.779, 0.783, 0.992}, the
; density twice.  FITTED 2026-12-01 to the GEs' fog tables (docs/re-raster.md "Fog": newtoy's three
; fog tests and injections, every entry within 1 of 255 f rounded): the density is the first word
; (the second is unused for an EXP), and IRIS GL's fog is 5.5 times GL's exponent: EXP e^(-5.5 d z),
; EXP2 e^(-5.5 (d z)^2), so the density goes into the fog block x 5.5 or x sqrt 5.5; the LINs are
; GL's (end - z) / (end - start), start first (CONFIRMED the same way).  OpenGL's glFog is GL's own
; (K 1: hgl_glfogf).  The vertex modes are drawn as the pixel ones (the GEs build the same table).
hgl_fogdef:
  cmp edx, 6
  jb .out
  mov r8, [gcur]
  mov eax, [rcx]
  sub eax, 2
  cmp eax, 5
  ja .out
  lea r9, [fg_modes]
  movzx eax, byte [r9 + rax]
  mov [r8 + gls.fogm], eax
  mov r9d, eax                                    ; (the block's mode: 2 EXP, 3 EXP2, 1 LINEAR)
  vmovss xmm0, [rcx + 4]
  cmp r9d, 1
  je .lin
  lea r10, [fg_kexp]
  vmulss xmm0, xmm0, [r10 + r9*4 - 8]             ; (x 5.5 for EXP, x sqrt 5.5 for EXP2)
.lin:
  vmovss [r8 + gls.fogp], xmm0                    ; the density (scaled)
  mov eax, [rcx + 4]
  mov [r8 + gls.fogp + 4], eax                    ; the start
  mov eax, [rcx + 8]
  mov [r8 + gls.fogp + 8], eax                    ; the end
  mov eax, [rcx + 12]
  mov [r8 + gls.fogc], eax
  mov eax, [rcx + 16]
  mov [r8 + gls.fogc + 4], eax
  mov eax, [rcx + 20]
  mov [r8 + gls.fogc + 8], eax
.out:
  ret

; u.lo A7 (5 words: pname, 4 floats) / u.lo A8 (5 words: pname, 4 ints): glFog.  MODE 0x0B65
; (LINEAR 0x2601, EXP 0x0800, EXP2 0x0801), DENSITY 0x0B62, START 0x0B63, END 0x0B64, COLOR 0x0B66
; (the ints of glFogiv's colour as GL maps them: c / (2^31 - 1)), INDEX 0x0B61 (colour-index fog:
; fog_block, gl.vert)
hgl_glfogf:
  cmp edx, 5
  jb gfog_out
  vmovups xmm0, [rcx + 4]                         ; the values as floats
  mov eax, [rcx]
  cmp eax, 0x0B65
  jne gfog_set
  vcvttss2si r9d, xmm0                            ; (glFogf(MODE, GL_LINEAR): the enum a float)
  jmp gfog_mode
hgl_glfogi:
  cmp edx, 5
  jb gfog_out
  mov eax, [rcx]
  mov r9d, [rcx + 4]                              ; (MODE: the enum)
  cmp eax, 0x0B65
  je gfog_mode
  vcvtdq2ps xmm0, [rcx + 4]                       ; the ints as floats; the colour's normalised
  cmp eax, 0x0B66
  jne gfog_set
  vmulps xmm0, xmm0, [f4_inv2p31]
gfog_set:
  mov r8, [gcur]
  cmp eax, 0x0B61
  jne .de
  vmovss [r8 + gls.fogi], xmm0
  ret
.de:
  cmp eax, 0x0B62
  jne .st
  vmovss [r8 + gls.fogp], xmm0
  ret
.st:
  cmp eax, 0x0B63
  jne .en
  vmovss [r8 + gls.fogp + 4], xmm0
  ret
.en:
  cmp eax, 0x0B64
  jne .co
  vmovss [r8 + gls.fogp + 8], xmm0
  ret
.co:
  cmp eax, 0x0B66
  jne gfog_out
  vmovups [r8 + gls.fogc], xmm0
gfog_out:
  ret
gfog_mode:
  mov r8, [gcur]
  mov eax, 1
  cmp r9d, 0x2601
  je .m
  mov eax, 2
  cmp r9d, 0x0800
  je .m
  mov eax, 3
  cmp r9d, 0x0801
  jne gfog_out                                    ; (another enum: GL_INVALID_ENUM, kept as it was)
.m:
  mov [r8 + gls.fogm], eax
  mov [r8 + gls.fogge], r9d
  ret

; frag_block(rsi = the record, edi = the block's word, rbx = the GL state): the fragment block
; (gfx.inc): the stencil test in a Tri's encoding from the raster's 0x8003 word and the write mask
; (raster.asm's for a Tri), the colour mask, displacepolygon's factor and OpenGL's polygon offset
frag_block:
  lea rdx, [rsi + rdi*4]
  xor eax, eax
  cmp dword [rbx + gls.son], 0
  je .nos
  mov r8d, [rbx + gls.sword]
  mov eax, r8d                                    ; func 2:0 -> 10:8
  and eax, 7
  shl eax, 8
  FIELD ecx, r8d, 3, 0x1ff                        ; fail 5:3 -> 13:11, zfail 8:6 -> 16:14,
                                                  ; zpass 11:9 -> 19:17
  shl ecx, 11
  or eax, ecx
  mov ecx, [rbx + gls.swm]
  movzx ecx, cl
  shl ecx, 20
  or eax, ecx
  or eax, 32
.nos:
  mov [rdx], eax
  mov eax, [rbx + gls.sword]                      ; the ref and mask
  and eax, 0xffff0000
  mov [rdx + 4], eax
  mov eax, [rbx + gls.cmask]                      ; the colour mask (RGB)
  mov ecx, [rbx + gls.cmask + 4]
  cmp dword [rbx + gls.rgb], 0
  jne .nocm
  xor eax, eax                                    ; a colour index: [2] = on | M, the index's
  mov ecx, [rbx + gls.imaskn]                     ; mask (0: none), [3] = u.hi 50's largest index,
  test ecx, ecx                                   ; to which gl.vert clamps (4095.0 before one)
  jz .cimx
  xor ecx, 0xfff
  or ecx, 0x80000000
  mov eax, ecx
.cimx:
  mov ecx, [rbx + gls.cimax]
  test ecx, ecx
  jnz .nocm
  mov ecx, 0x457ff000
.nocm:
  mov [rdx + 8], eax
  mov [rdx + 12], ecx
  xor eax, eax                                    ; displacepolygon's factor (triangles)
  cmp dword [rec_prim], 0
  jne .zo
  mov eax, [rbx + gls.zoff]
.zo:
  mov [rdx + 16], eax
  call pof_on                                     ; OpenGL's polygon offset: the factor, the
  xor ecx, ecx                                    ; constant in steps of depth (hgl_poffset)
  test eax, eax
  jz .po
  mov eax, [rbx + gls.pofac]
  mov ecx, [rbx + gls.poffk]
.po:
  mov [rdx + 20], eax
  mov [rdx + 24], ecx
  ret

; pof_on(rbx = the GL state) -> eax, not 0: the open record's polygons take OpenGL's polygon offset.
; Filled ones by POLYGON_OFFSET_FILL's enable (POLYGON_OFFSET_EXT, the same enum); polygon mode
; LINE's and POINT's by _LINE's and _POINT's as the mode has them (pm_off)
pof_on:
  mov eax, [rec_prim]
  test eax, eax
  jz .fill
  cmp eax, RK_EDGES
  je .line
  cmp eax, RK_VERTS
  jne .none
  mov eax, [rbx + gls.pmpo]
  shr eax, 1
  ret
.line:
  mov eax, [rbx + gls.pmpo]
  and eax, 1
  ret
.fill:
  mov eax, [rbx + gls.pofon]
  ret
.none:
  xor eax, eax
  ret

; pm_off(r8 = the GL state): the polygon mode in use takes POLYGON_OFFSET_LINE's and _POINT's enables
; as they are now.  ge.u reads them only where it picks the routine that draws the mode (6.5.22's
; sub_FFEC5418): when glPolygonMode changes a face's, a pop's too, and at glRenderMode(RENDER or
; FEEDBACK).  A glEnable after that waits for the next of these (CONFIRMED from its code and by drawing,
; 2026-12-23: glPolygonMode(LINE) with all three on, then each combination of them: every triangle's
; lines moved).  Clobbers eax
pm_off:
  mov eax, [r8 + gls.popt]
  add eax, eax
  or eax, [r8 + gls.poln]
  mov [r8 + gls.pmpo], eax
  ret

; u.hi 4C (2 words): stencil(enable, ref, func, mask, fail, pass, zpass): word 0 the raster's 0x8003
; as it is (mask << 24 | ref << 16 | zpass << 9 | pass << 6 | fail << 3 | func, IRIS GL's SF_* and
; ST_*: re-raster.md "Stencil and the clear commands"), word 1 the enable (libgl sends 1 only with
; stencil planes)
hgl_stencil:
  cmp edx, 2
  jb .out
  push rcx
  sub rsp, 32
  call rec_flush
  add rsp, 32
  pop rcx
  mov r8, [gcur]
  mov eax, [rcx]
  mov [r8 + gls.sword], eax
  xor eax, eax
  cmp dword [rcx + 4], 0
  setne al
  mov [r8 + gls.son], eax
.out:
  ret

; u.hi 4A (1 float): displacepolygon(s) (IRIS GL; glPolygonOffsetEXT's tag too): a polygon's depth
; moved by s (its largest depth slope a pixel + 1), INFERRED from shad's maps, which it draws with 1.0
; and the JIT's are its depths + that, to the unit (gl.frag; the fragment block's [4]).  5.3's
; glPolygonOffsetEXT sends its factor this way and drops the bias: the factor is what glGet's
; POLYGON_OFFSET_FACTOR_EXT answers then (gofac; probe gpo2), the bias stays 0
hgl_dispoly:
  test edx, edx
  jz .out
  push rcx
  sub rsp, 32
  call rec_flush
  add rsp, 32
  pop rcx
  mov r8, [gcur]
  mov eax, [rcx]
  mov [r8 + gls.zoff], eax
  mov [r8 + gls.gofac], eax
.out:
  ret

; u.hi 2B (3 words): IRIX 6.2's glPolygonOffsetEXT(factor, bias): {factor, bias, 0} (floats; 5.3's
; libGLcore sends u.hi 4A instead), and IRIX 6.5's glPolygonOffset(factor, units): {factor, units,
; 1}.  With POLYGON_OFFSET_EXT on (u.lo 98 0x8037, GL 1.1's POLYGON_OFFSET_FILL) a polygon's depth
; is moved by factor x its largest depth slope a pixel + bias x 0xFF800000, the depth's range, as
; the GEs move it (INFERRED by injection, probe po1: four slopes and offsets, venice JIT's depths
; minus the planes' to within the two models' own differences; neither the slope's sum nor its
; length; gl.frag, the fragment block's [5] and [6]), or + units x one step of the window's depth
; buffer, 2^(32 - its bits) of the depth's 2^32 (glzb; CONFIRMED from 6.5.22's sub_FFEA7420 and by
; drawing: units 100 in a 32-bit buffer moved every depth by 100).  Polygon mode LINE's and POINT's
; polygons take it too, by enables of their own (pof_on).  glGet answers both (0x8038 from gofac,
; 0x8039 and 0x2A00 the second word as either call sent it) and the enables, and a pop puts back the
; factor and the constant with POLYGON, the enables with POLYGON or ENABLE (attr_tab), as the GEs'
; stack does (CONFIRMED by injection, probes gpo1, gpo3, and in IRIX 6.5.22)
hgl_poffset:
  cmp edx, 2
  jb .out
  push rcx
  push rdx
  sub rsp, 40
  call rec_flush
  add rsp, 40
  pop rdx
  pop rcx
  mov r8, [gcur]
  mov eax, [rcx]
  mov [r8 + gls.pofac], eax
  mov [r8 + gls.gofac], eax
  vmovss xmm0, [rcx + 4]
  vmovss [r8 + gls.pobias], xmm0
  vmulss xmm1, xmm0, [f_zrange]                   ; a bias
  cmp edx, 3
  jb .put
  cmp dword [rcx + 8], 0
  je .put
  mov ecx, 32                                     ; units
  sub ecx, [r8 + gls.glzb]
  mov eax, 1
  shl eax, cl
  vcvtsi2ss xmm1, xmm1, rax
  vmulss xmm1, xmm1, xmm0
.put:
  vmovss [r8 + gls.poffk], xmm1
.out:
  ret

; u.hi 21 (5 words, IRIX 6.2 on): EXT_convolution's parameters, {CONVOLUTION_BORDER_MODE_EXT 0x8013,
; target, mode, 0, 0} and glPixelTransfer's scales and biases past a convolution, {0x801C .. 0x8023,
; the value, 0, 0, 0}; 5.3's u.hi 8E {the pname, 0, 0, 0, 0, the value} (a kernel's words too: tag
; r8d tells).  The scales and biases are kept for glGet; the HLE has no convolution
hgl_convpar:
  test edx, edx
  jz .out
  mov eax, [rcx]
  sub eax, 0x801C
  cmp eax, 8
  jae .out
  mov r9d, 1
  cmp r8b, 0x21
  je .v
  mov r9d, 5
.v:
  cmp edx, r9d
  jbe .out
  mov edx, [rcx + r9*4]
  mov r8, [gcur]
  mov [r8 + gls.pcsb + rax*4], edx
.out:
  ret

; ── EXT_histogram and EXT_minmax (IRIX 6.2) ──
; u.hi 22 (4 words): glHistogramEXT(GL_HISTOGRAM_EXT, width, internalformat, sink) {width,
; internalformat, sink, 0}, and the same with word 3 1 to empty the tables (glResetHistogramEXT);
; u.hi 23 (3 words): glMinmaxEXT(GL_MINMAX_EXT, internalformat, sink) {0, internalformat, sink}, and
; {2, internalformat, ..} to put the format's values back (gt6's GLperf pix 68-71; a context's
; first command is u.hi 23 {0, GL_RGBA, 0}: ideas_ogl, recc1); the proxies send nothing (libGLcore).
; The GEs (IRIX 6.2 ge.u, CONFIRMED from its code and by probes hg1-hg6 through venice JIT):
; - u.hi 22 with word 3 0 keeps the width, the format and the sink and empties the tables, one of
;   4097 levels for each channel the format counts (hm_fmts); with word 3 set it empties them alone;
; - u.hi 23's mode 0 keeps the format (16 bits) and the sink and puts all eight values back, mode 1
;   all eight, mode 2 those of word 1's format (hm_fmts' third column; sub_FFEEB4A8): a least value
;   2139095040.0 and a greatest -8388608.0 (0x7F800000 and 0xFF800000 converted as integers);
; - an image through the float path (u.hi 8A) is counted after glPixelTransfer's scale and bias and
;   MAP_COLOR (af_hm, hm_px), and u.hi 91 and 93 read the counts (hgl_gethist, hgl_getmm).
;   libGLcore sends an image as u.hi 8A while either is enabled (gc + 0x76DC & 0x180 in
;   __glvenim_DrawPixels' choice: CONFIRMED from its code), as ogl's histogram test's bytes go,
;   unless the image's own flags (gc + 0xD74C & 0x180, not traced) send it as u.hi 8B, as gt6's
;   GLperf pix 68 and 70 send RGBA bytes; the GEs take their float path for every image while the
;   histogram has a table (0x5810 bit 3: sub_FFEEB120, sub_FFEEB330) or the minmax is on (bit 4:
;   sub_FFEEB9E0), so u.hi 8B's packed words are read as floats (INFERRED from ge.u's code; venice
;   JIT's frames of pix 68 and 70); venice HLE draws such an image's own colours, as texturing
;   alone's (Ty, 2026-12-05), and counts nothing of it (OPEN, Ty's call).
; With HISTOGRAM_EXT on and its sink an image goes no further and the minmax isn't counted, with
; MINMAX_EXT on and its sink no further (GL's rule; ge.u's sub_FFEC7160 stops it wherever the
; histogram is on, with a table or not): pix_sink; venice JIT draws none of gt6's pix 69 and 71
hgl_hist:
  cmp edx, 4
  jb .out
  push rdi
  mov r8, [gcur]
  cmp dword [rcx + 3*4], 0
  jne .empty
  mov eax, [rcx]
  mov [r8 + gls.hgw], eax
  mov eax, [rcx + 4]
  mov [r8 + gls.hgfmt], eax
  xor eax, eax
  cmp dword [rcx + 2*4], 0
  setne al
  mov [r8 + gls.hgsink], eax
.empty:
  call hg_table
  mov rdi, rax
  xor eax, eax
  mov ecx, HG_WORDS
  rep stosd
  pop rdi
.out:
  ret
hgl_minmax:
  cmp edx, 3
  jb .out
  mov r8, [gcur]
  mov eax, [rcx]                                  ; the mode
  mov edx, 15                                     ; (0 and 1: all four channels)
  cmp eax, 1
  je .put
  ja .two
  movzx eax, word [rcx + 4]                       ; mode 0: the format and the sink
  mov [r8 + gls.mmfmt], eax
  xor eax, eax
  cmp dword [rcx + 2*4], 0
  setne al
  mov [r8 + gls.mmsink], eax
  jmp .put
.two:
  cmp eax, 2
  jne .out
  mov ecx, [rcx + 4]
  call hm_fmask                                   ; (edx: the channels mode 2 puts back)
.put:
  xor ecx, ecx
.c:
  bt edx, ecx
  jnc .n
  mov dword [r8 + gls.mm + rcx*8], 0x4eff0000     ; 2139095040.0
  mov dword [r8 + gls.mm + rcx*8 + 4], 0xcb000000 ; -8388608.0
.n:
  inc ecx
  cmp ecx, 4
  jb .c
.out:
  ret

; hm_fmask(internalformat ecx) -> eax = the channels it counts, edx = those u.hi 23's mode 2 puts
; back (bit c: channel c of R, G, B, A; hm_fmts), both 0 for a format the GEs don't take.  Clobbers
; r9, r10
hm_fmask:
  lea r9, [hm_fmts]
  lea r10, [hm_fmts + HM_NFMT * 12]
.f:
  cmp [r9], ecx
  je .hit
  add r9, 12
  cmp r9, r10
  jb .f
  xor eax, eax
  xor edx, edx
  ret
.hit:
  mov eax, [r9 + 4]
  mov edx, [r9 + 8]
  ret

; hg_table() -> rax: the selected bank's EXT_histogram tables (hg_tab: HG_WORDS words a bank, as the
; GEs keep them a context's): a table of HG_LEV levels for each channel the format counts, in
; order.  Clobbers rcx, rdx
hg_table:
  mov rax, [gcur]
  mov rcx, [glst_ptr]
  sub rax, rcx
  xor edx, edx
  mov ecx, gls_size
  div rcx
  imul rax, rax, HG_WORDS * 4
  mov rcx, [hg_tab_ptr]
  add rax, rcx
  ret

; pix_sink() -> eax = 1 when an RGBA image goes no further (HISTOGRAM_EXT or MINMAX_EXT on with its
; sink: hgl_hist), else 0.  Clobbers rax, rcx, rdx
pix_sink:
  mov rcx, [gcur]
  mov eax, [rcx + gls.hgon]
  and eax, [rcx + gls.hgsink]
  mov edx, [rcx + gls.mmon]
  and edx, [rcx + gls.mmsink]
  or eax, edx
  ret

; hgl_gethist() -> rax = u.hi 91's values {2 words: glGetHistogramEXT}, edx = their count (-1: none,
; h_glzero's zeros: IRIS GL's, and a release but IRIX 6.2's, VF_HGRAM).  The GEs' answer
; (sub_FFEBBEA8, CONFIRMED from its code; the order is the output bus's, docs/re-gef.md): the active
; GE opens the rdata page and gives the bus, each other GE writes its tables and gives it on, then
; the active GE its own and the flag; a GE's tables are the format's channels' in order, width bins
; each, so GEs x tables x width words from word 1 (8 GEs, or a RealityEngine2's 12), which libGLcore
; sums (5.3's sub_DB3E2E0).  A bin takes the levels q (k = 4096 / width) q / k below 2048, else
; max(width / 2, (q - 1) / k) (sub_FFEBBD28).  venice HLE's one set of tables is the first block, the
; others 0.  A format
; the GEs don't take (a sized one: probe hg6) has no table and answers the flag alone, as venice HLE
; does for a width of 0 (not known: libGLcore isn't known to send one, and venice JIT's GEs left
; such a read unfinished).  Over 0x7FF words libGLcore has the kernel's DMA read them (ioctl
; 10000): not made (the zeros, as before); nor IRIS GL's gl_g_gethgram
hgl_gethist:
  push rbx
  push rsi
  push rdi
  push r12
  push r13
  sub rsp, 32
  mov rbx, [gcur]
  mov esi, -1
  cmp dword [rbx + gls.ogl], 0
  je .done
  test dword [g_hle_vf], VF_HGRAM
  jz .done
  xor esi, esi
  mov r12d, [rbx + gls.hgw]                       ; the width: a power of 2 up to 4096, else none
  lea eax, [r12 - 1]
  cmp eax, 4096
  jae .done
  test eax, r12d
  jnz .done
  mov ecx, [rbx + gls.hgfmt]
  call hm_fmask
  popcnt r13d, eax                                ; the tables
  mov eax, r13d
  imul eax, r12d
  imul eax, [g_pipe_nge]
  mov esi, -1
  cmp eax, 0x7ff
  ja .done
  mov esi, eax
  mov rdi, [hm_ans_ptr]
  mov ecx, esi
  xor eax, eax
  rep stosd
  test r13d, r13d
  jz .done
  call hg_table
  mov r8, rax
  mov eax, 4096
  xor edx, edx
  div r12d
  mov r9d, eax                                    ; k
  mov rdi, [hm_ans_ptr]
  xor r10d, r10d                                  ; the table
.t:
  xor r11d, r11d                                  ; q
.q:
  mov eax, r11d
  cmp eax, 2048
  jb .lo
  dec eax
  xor edx, edx
  div r9d
  mov ecx, r12d
  shr ecx, 1
  cmp eax, ecx
  cmovb eax, ecx
  jmp .add
.lo:
  xor edx, edx
  div r9d
.add:
  mov ecx, [r8 + r11*4]
  add [rdi + rax*4], ecx
  inc r11d
  cmp r11d, HG_LEV
  jb .q
  add r8, HG_LEV * 4
  lea rdi, [rdi + r12*4]
  inc r10d
  cmp r10d, r13d
  jb .t
.done:
  mov edx, esi
  mov rax, [hm_ans_ptr]
  add rsp, 32
  pop r13
  pop r12
  pop rdi
  pop rsi
  pop rbx
  ret

; hgl_getmm() -> rax = u.hi 93's values {2 words: glGetMinmaxEXT}, edx = their count (-1: none,
; h_glzero's zeros, as hgl_gethist's).  The GEs' answer in an OpenGL context (sub_FFEBC4D8, CONFIRMED from its code;
; with the bus, probe hx1): each GE's eight floats, R's least and greatest, G's, B's and A's, from
; word 1, 8 words a GE (16 in an IRIS GL context, ctx + 0x6D60 clear), of which libGLcore takes the
; least and the greatest.  venice HLE's one set goes as many times as there are GEs
hgl_getmm:
  mov r8, [gcur]
  mov edx, -1
  cmp dword [r8 + gls.ogl], 0
  je .done
  test dword [g_hle_vf], VF_HGRAM
  jz .done
  mov rax, [hm_ans_ptr]
  mov r9d, [g_pipe_nge]
  shl r9d, 3
  xor ecx, ecx
.g:
  mov edx, ecx
  and edx, 7
  mov edx, [r8 + gls.mm + rdx*4]
  mov [rax + rcx*4], edx
  inc ecx
  cmp ecx, r9d
  jb .g
  mov edx, r9d
.done:
  mov rax, [hm_ans_ptr]
  ret

; u.lo 84 (1 word): swritemask / glStencilMask: the stencil's write mask (8 bits)
hgl_swmask:
  test edx, edx
  jz .out
  push rcx
  sub rsp, 32
  call rec_flush
  add rsp, 32
  pop rcx
  mov r8, [gcur]
  mov eax, [rcx]
  and eax, 0xff
  mov [r8 + gls.swm], eax
.out:
  ret

; rec_flush(): the open record out (hle_put), if it has vertices: its header from the current
; state, its matrix (the projection x the viewing matrix; the single matrix alone), then empty
rec_flush:
  push rbx
  push rsi
  push rdi
  sub rsp, 48
  mov ecx, [rec_n]
  test ecx, ecx
  jz .out
  mov rbx, [gcur]
  cmp dword [rec_prim], PRIM_SPH                  ; the fast spheres: their own record (sph_flush;
  jne .nsph                                       ; drawn in feedback and select mode too)
  call sph_flush
  jmp .empty
.nsph:
  mov eax, [rbx + gls.fb]                         ; feedback or select mode: not drawn, but fed
  or eax, [rbx + gls.sel]                         ; back or tested for a hit (fb_rec; IRIS GL's
  jz .draw                                        ; select mode pick_rec)
  cmp dword [rbx + gls.sel], SEL_IRIS
  je .pick
  call fb_rec
  jmp .empty
.pick:
  call pick_rec
  jmp .empty
.draw:
  cmp dword [rec_hol], 0                          ; polymode HOLLOW's triangles: each in the GEs'
  je .nhol                                        ; three passes (hol_draw)
  cmp dword [rec_prim], RK_EDGES
  jne .nhol
  call hol_draw
  jmp .empty
.nhol:
  cmp dword [rec_pmb], 0                          ; glPolygonMode's faces apart: the triangles
  je .npm                                         ; drawn once a face (pm_draw; a kind another
  mov eax, [rec_prim]                             ; record put since, lines or points, keeps no
  test eax, eax                                   ; rec_pmb of a surface's before it)
  je .pm
  cmp eax, RK_EDGES
  je .pm
  cmp eax, RK_VERTS
  jne .npm
.pm:
  call pm_draw
  jmp .empty
.npm:
  mov dword [ls_blk], 0                           ; (no stipple block yet, nor round point block)
  mov dword [rb_blk], 0
  cmp dword [rbx + gls.dcue], 0                   ; depthcue: the vertices' colours from their
  je .ndc                                         ; depth (not a character's fragments: GUESS)
  cmp dword [rec_glyph], 0
  jne .ndc
  call dc_colours
.ndc:
  mov ecx, [rec_n]
  mov rsi, [grec_ptr]
  call buffers
  test eax, eax
  js .empty                                       ; (a draw mode not kept)
  mov [rsi + 19*4], eax
  cmp dword [rbx + gls.rgb], 0                    ; an RGB colour mask with every channel off:
  je .cmk                                         ; no colour buffer (raster.asm's for a Tri: the
  cmp dword [rbx + gls.cmask], 0x80000000         ; tests still write)
  jne .cmk
  cmp dword [rbx + gls.cmask + 4], 0
  jne .cmk
  mov dword [rsi + 19*4], 3
.cmk:
  mov eax, [rbx + gls.rgb]
  or eax, ecx
  or eax, [rbx + gls.snap]
  or eax, [rbx + gls.cull]
  cmp dword [rbx + gls.ogl], 0                    ; (OpenGL's vertex grid: hle-opengl.md)
  je .igs
  or eax, F_GLSNAP
  jmp .gsd
.igs:
  cmp dword [rbx + gls.snap], 0                   ; (IRIS GL's subpixel(FALSE): pixel centres)
  jne .gsd
  or eax, F_CENTRE
.gsd:
  mov [rsi + 7*4], eax
  call placed
  test eax, eax
  jz .empty                                       ; (no pixel in the scissor)
  xor eax, eax                                    ; the blocks at REC_V0, the vertices right past
  mov [rsi + 25*4], eax                           ; them: lit (RGB) the lighting block, textured
  mov [rsi + 26*4], eax                           ; (RGB) then the texture block
  mov [rsi + 27*4], eax
  mov dword [rsi + 5*4], REC_V0
  xor ecx, ecx                                    ; (the blocks' words)
  cmp dword [rec_glyph], 0                        ; (a character's fragments: lit, textured,
  jne .gly                                        ; fogged, as a point's: glyph_frag; a depth
  cmp dword [rec_clip], 0                         ; image's the same but unlit: af_dpts; a draw's
  jne .clipr                                      ; record, in clip coordinates: the fragment, fog
.gly:                                             ; and smooth blocks, 2026-12-02)
  cmp dword [rec_glyph], 2                        ; (lighting: in colour-index mode too, gl.vert's
  je .unlit                                       ; lit_ci, 2026-12-05)
  cmp dword [rbx + gls.lit], 0
  je .unlit
  cmp dword [rbx + gls.dcue], 0                   ; (depthcue's colours instead: GUESS, its stage
  jne .unlit                                      ; taken to follow the lighting's in ge.u's chain)
  or dword [rsi + 7*4], F_LIT
  cmp dword [rbx + gls.lmodel + 4*4], 0           ; (two-sided)
  je .one
  or dword [rsi + 7*4], F_TWOSIDE
.one:
  popcnt ecx, [rbx + gls.lmask]                   ; the lighting block's words: 74 + 24 n
  imul ecx, ecx, LT_WORDS
  add ecx, GL_LB_BASE
.unlit:
  mov [rsp + 32], ecx
  cmp dword [rbx + gls.ton], 0
  je .untex
  cmp dword [rbx + gls.rgb], 0                    ; (textures: RGB alone)
  je .untex
  or dword [rsi + 7*4], F_TEX
  add ecx, GL_TB_WORDS
  mov eax, [rbx + gls.treg]                       ; a bicubic texture (0x100 | the format: raster.c
  and eax, 0xf00                                  ; tex_bc) or 0x300B's magnification sharpen (0x08)
  cmp eax, 0x100                                  ; or detail (0x10): the sharpen and detail block
  je .xm                                          ; after it (xmag_block); a bicubic shadow texture's
  cmp eax, 0x500                                  ; (0x500) too
  je .xm
  mov eax, [rbx + gls.treg + 8]
  and eax, 0x18
  cmp eax, 0x08
  je .xm
  cmp eax, 0x10
  jne .tl
.xm:
  or dword [rsi + 7*4], F_XMAG
  add ecx, GL_XB_WORDS
.tl:
  mov eax, [rbx + gls.treg]                       ; the lookup table (the type's bits 5:4: raster.c
  test eax, 0x30                                  ; tex_tlmode; 0x400 and the like have none): its
  jz .untex                                       ; block (tlut_block)
  cmp eax, 0x300
  jae .untex
  or dword [rsi + 7*4], F_TLUT
  add ecx, GL_TL_WORDS
.untex:
  cmp dword [rbx + gls.pat], 0                    ; patterned: triangles (polygons, tmeshes, quad
  je .unpat                                       ; strips), RGB or index, and an old-style
  cmp dword [rec_prim], 0                         ; polygon's outline (rec_pat: hgl_pclos)
  je .pat
  cmp dword [rec_pat], 0
  je .unpat
.pat:
  or dword [rsi + 7*4], F_PAT
  add ecx, GL_PB_WORDS
.unpat:
  cmp dword [rbx + gls.son], 0                    ; the stencil test, displacepolygon (triangles),
  jne .frag                                       ; an RGB colour mask, or a colour index's mask or
                                                  ; clamp below 4095 (hgl_imask): the fragment block
  cmp dword [rbx + gls.zoff], 0
  je .nozoff
  cmp dword [rec_prim], 0
  je .frag
.nozoff:
  call pof_on                                     ; (OpenGL's polygon offset)
  test eax, eax
  jnz .frag
  cmp dword [rbx + gls.rgb], 0
  je .cifrag
  cmp dword [rbx + gls.cmask], 0
  je .unfrag
  jmp .frag
.cifrag:
  cmp dword [rbx + gls.imaskn], 0
  jne .frag
  mov eax, [rbx + gls.cimax]                      ; (a float's bits, which order as its value
  dec eax                                         ; above 0: 0, none sent, wraps above)
  cmp eax, 0x457ff000 - 1                         ; (4095.0)
  jae .unfrag
.frag:
  or dword [rsi + 7*4], F_FRAG
  add ecx, GL_FB_WORDS
.unfrag:
  cmp dword [rbx + gls.fogon], 0                  ; fog (RGB): the fog block, last
  je .unfog
  cmp dword [rec_clip], 0                         ; (clip coordinates: by the table alone, which
  je .fogv                                        ; the projection gives; IRIS GL's single matrix
  cmp dword [rbx + gls.mmode], 0                  ; mode has none, and its eye z would be the
  je .unfog                                       ; clip coordinates')
.fogv:
  cmp dword [rbx + gls.rgb], 0                    ; (colour-index mode: OpenGL's alone, IRIS GL's
  jne .fogr                                       ; fogvertex is RGB's)
  cmp dword [rbx + gls.ogl], 0
  je .unfog
.fogr:
  or dword [rsi + 7*4], F_FOG
  add ecx, GL_GB_WORDS
.unfog:
  cmp dword [rec_clip], 0                         ; (not a draw's or a character's: their vertices
  jne .unclip                                     ; are in clip coordinates)
  cmp dword [rbx + gls.cpon], 0                   ; clip planes on: their block, after the fog's
  je .unclip
  or dword [rsi + 7*4], F_CLIP
  add ecx, GL_CB_WORDS
.unclip:
  jmp .smq
.clipr:                                           ; a draw: unlit, untextured (its vertices carry
  mov dword [rsp + 32], 0                         ; no normal or coordinate), but the stencil test,
  jmp .untex                                      ; the colour mask and fog as any line's
.smq:
  call ms_on                                      ; multisampled (RGB): the multisample block,
  test eax, eax                                   ; before the smooth block (ms_block; gl.frag's
  jz .unms                                        ; per-sample path)
  or dword [rsi + 7*4], F_MS
  add ecx, GL_MB_WORDS
  cmp dword [rbx + gls.rpts], 0                   ; round points (msshape on): points, not a
  je .unms                                        ; character's, drawn by their table, the round
  cmp dword [rec_prim], 2                         ; point block, last (rp_block), and never
  jne .unms                                       ; smooth: the GEs' round point routines take
  cmp dword [rec_glyph], 0                        ; the place of the point routines, smooth or
  jne .unms                                       ; not (6.5.22's sub_FFE7F658; docs/re-raster.md
  call rp_kind                                    ; "Round points")
  mov edx, GL_RB_WORDS + GL_RB_T2                 ; (its words by D)
  cmp eax, 3
  jb .rbw
  mov edx, GL_RB_WORDS + GL_RB_T3
  je .rbw
  mov edx, GL_RB_WORDS + GL_RB_T5
.rbw:
  mov [rb_blk], edx
  add ecx, edx
  or dword [rsi + 7*4], F_RPT
  jmp .unsm
.unms:
  cmp dword [rbx + gls.rgb], 0                    ; lines / points in RGB with their smoothing on:
  je .unsm                                        ; kinds 5 / 6, the smooth block last (sm_block)
  mov eax, [rbx + gls.lsm]
  cmp dword [rec_prim], 1
  je .smk
  mov eax, [rbx + gls.psm]
  cmp dword [rec_prim], RK_VERTS                  ; OpenGL's polygon mode POINT under POINT_SMOOTH:
  jne .smp                                        ; its vertices smooth points (kind 4 kept, the
  cmp dword [rbx + gls.glctx], 0                  ; block for gl.frag's coverage: INFERRED
  jne .smk                                        ; 2026-12-06, probe pp1, GLperf's prim state with
  cmp dword [rbx + gls.ogl], 0                    ; POINT_SMOOTH on, where venice JIT's alpha has
  jne .smk                                        ; the coverage; IRIS GL's polymode POINT under
  jmp .unsm                                       ; pntsmooth not seen)
.smp:
  cmp dword [rec_prim], 2
  jne .unsm
  cmp dword [rec_glyph], 0                        ; (a character's points: never smooth)
  jne .unsm
.smk:
  test eax, eax
  jz .unsm
  or dword [rsi + 7*4], F_SMOOTH
  add ecx, GL_SB_WORDS
.unsm:
  cmp dword [rbx + gls.lson], 0                   ; line stipple (lines, smooth or not; ls_seg):
  je .unls                                        ; its block last, the pattern, the repeat and
  mov eax, GL_LS_WORDS                            ; each segment's count; polymode's edges (RK_EDGES:
  cmp dword [rec_prim], RK_EDGES                  ; kind 8, gl.vert counts each triangle's)
  je .lsw
  cmp dword [rec_prim], 1
  jne .unls
  mov eax, [rec_n]
  shr eax, 1
  mov edx, LS_SEGMAX                              ; (no more than ls_n has: those of a line whose
  cmp eax, edx                                    ; stipple came on inside it weren't counted)
  cmova eax, edx
  add eax, GL_LS_WORDS
.lsw:
  or dword [rsi + 7*4], F_STIP
  mov [ls_blk], eax
  add ecx, eax
.unls:
  mov [rsp + 36], ecx
  mov eax, REC_VW - REC_V0                        ; the record from where its header, its matrix and
  sub eax, ecx                                    ; those blocks end at its vertices: the header, as
  lea r8, [rsi + rax*4]                           ; far as it is made, goes there
  COPYD r8, rsi, DRAW_WORDS
  mov rsi, r8
  test ecx, ecx
  jz .blocks
  test dword [rsi + 7*4], F_LIT
  jz .nolb
  mov edi, REC_V0
  call light_block
.nolb:
  mov edi, REC_V0                                 ; [27]: the texture block, then the pattern
  add edi, [rsp + 32]                             ; block, after the lighting block
  mov [rsi + 27*4], edi
  test dword [rsi + 7*4], F_TEX
  jz .notb
  call tex_block
  add edi, GL_TB_WORDS
  test dword [rsi + 7*4], F_XMAG
  jz .noxb
  call xmag_block
  add edi, GL_XB_WORDS
.noxb:
  test dword [rsi + 7*4], F_TLUT
  jz .notb
  call tlut_block
  add edi, GL_TL_WORDS
.notb:
  test dword [rsi + 7*4], F_PAT
  jz .nopb
  lea rdx, [rsi + rdi*4]                          ; the pattern block: the 32 rows as u.hi 7B gave
  push r8                                         ; them, anchored to the window's lower left
  xor r8d, r8d                                    ; (hgl_pattern): block row r = row (r - wy) & 31
.pb:                                              ; turned right by wx & 31, for gl.frag's rule
  mov eax, r8d                                    ; (bit 31 - (x & 31) of block row y & 31)
  sub eax, [rbx + gls.wy]
  and eax, 31
  mov eax, [rbx + gls.prow + rax*4]
  mov ecx, [rbx + gls.wx]
  ror eax, cl
  mov [rdx + r8*4], eax
  inc r8d
  cmp r8d, 32
  jb .pb
  pop r8
  add edi, GL_PB_WORDS
.nopb:
  test dword [rsi + 7*4], F_FRAG
  jz .nofb
  call frag_block
  add edi, GL_FB_WORDS
.nofb:
  test dword [rsi + 7*4], F_FOG
  jz .nogb
  call fog_block
.nogb:
  test dword [rsi + 7*4], F_CLIP
  jz .nocb
  mov edi, REC_V0                                 ; (the blocks' end less its own, and the
  add edi, [rsp + 36]                             ; multisample, smooth, stipple and round point
  sub edi, GL_CB_WORDS                            ; blocks' after it)
  sub edi, [ls_blk]
  sub edi, [rb_blk]
  test dword [rsi + 7*4], F_SMOOTH
  jz .cbp
  sub edi, GL_SB_WORDS
.cbp:
  test dword [rsi + 7*4], F_MS
  jz .cbm
  sub edi, GL_MB_WORDS
.cbm:
  call clip_block
.nocb:
  test dword [rsi + 7*4], F_MS                    ; the multisample block, before the smooth
  jz .nomb                                        ; block
  mov edi, REC_V0
  add edi, [rsp + 36]
  sub edi, GL_MB_WORDS
  sub edi, [ls_blk]
  sub edi, [rb_blk]
  test dword [rsi + 7*4], F_SMOOTH
  jz .mbp
  sub edi, GL_SB_WORDS
.mbp:
  call ms_block
.nomb:
  test dword [rsi + 7*4], F_SMOOTH                ; the smooth block, last but the stipple block
  jz .nosb                                        ; (never with the round point block)
  mov edi, REC_V0
  add edi, [rsp + 36]
  sub edi, GL_SB_WORDS
  sub edi, [ls_blk]
  call sm_block
.nosb:
  test dword [rsi + 7*4], F_STIP                  ; the stipple block, last: [0] the pattern, [1]
  jz .nolsb                                       ; the repeat, [2 + s] segment s's count
  mov edi, REC_V0
  add edi, [rsp + 36]
  sub edi, [ls_blk]
  lea rdx, [rsi + rdi*4]
  mov eax, [rbx + gls.lspat]
  mov [rdx], eax
  mov eax, [rbx + gls.lsrep]
  mov [rdx + 4], eax
  mov ecx, [ls_blk]
  sub ecx, GL_LS_WORDS
  jz .nolsb
  xor eax, eax
  lea r9, [ls_n]
.lsb:
  mov r8d, [r9 + rax*4]
  mov [rdx + 8 + rax*4], r8d
  inc eax
  cmp eax, ecx
  jb .lsb
.nolsb:
  test dword [rsi + 7*4], F_RPT                   ; the round point block, last: [0] D, then the
  jz .norb                                        ; table (rp_block)
  mov edi, REC_V0
  add edi, [rsp + 36]
  sub edi, [rb_blk]
  call rp_block
.norb:
  mov eax, REC_V0
  add eax, [rsp + 36]
  mov [rsi + 5*4], eax
.blocks:
  cmp dword [rec_lpos], 0                         ; lit, with a lighting place that isn't its
  je .nlp                                         ; vertex's (put_vertex): the places after the
  test dword [rsi + 7*4], F_LIT                   ; vertices, 4 words each (F_LPOS, gl.vert)
  jz .nlp
  or dword [rsi + 7*4], F_LPOS
  mov ecx, [rec_n]
  imul eax, ecx, VWORDS
  add eax, [rsi + 5*4]
  lea rdx, [rsi + rax*4]
  mov r8, [lpos_ptr]
  shl ecx, 2
  xor eax, eax
.lpc:
  vmovaps xmm0, [r8 + rax*4]
  vmovups [rdx + rax*4], xmm0
  add eax, 4
  cmp eax, ecx
  jb .lpc
.nlp:
  mov ecx, [rec_n]
  imul eax, ecx, VWORDS                           ; the entries: header, matrix, block, vertices
  add eax, [rsi + 5*4]                            ; (and the lighting places)
  test dword [rsi + 7*4], F_LPOS
  jz .nlw
  lea eax, [rax + rcx*4]
.nlw:
  add eax, DRAW_WORDS - 1
  xor edx, edx
  mov r8d, DRAW_WORDS
  div r8d
  mov [rsi + 1*4], eax
  mov dword [rsi], DRAW_GL
  mov ecx, [rec_n]
  mov [rsi + 2*4], ecx
  mov eax, [rec_prim]
  test dword [rsi + 7*4], F_SMOOTH                ; (smooth lines 1 -> kind 5, points 2 -> 6;
  jz .kp                                          ; triangles under polysmooth or POLYGON_SMOOTH
  cmp eax, RK_VERTS                               ; 0 -> 7, RGB or index: gl.vert smooth_tri;
  je .kd                                          ; polygon mode POINT's smooth vertices stay 4)
  add eax, RK_SMOOTH - 1
  jmp .kd
.kp:
  cmp eax, 1                                      ; lines (unsmoothed), any width: the RE's band
  je .kpl                                         ; (RK_WLINES, gl.vert band: the GEs' E1 / E2,
  cmp eax, RK_EDGES                               ; a pixel a column or row for width 1, where the
  jne .kp0                                        ; device's lines step elsewhere at times: XOR'd
  mov eax, RK_WEDGES                              ; lines showed it, fog_combo_mess 2026-12-02);
  jmp .kd                                         ; polymode's edges so too (RK_WEDGES: stippled or
.kpl:                                             ; not; RK_SEDGES, the line list, unused since)
  mov eax, RK_WLINES
  test dword [rsi + 7*4], F_MS                    ; (multisampled: the true rectangle, RK_MSLINES;
  jz .kd                                          ; gl.vert ms_seg)
  mov eax, RK_MSLINES
  jmp .kd
.kp0:
  cmp eax, 2                                      ; points, multisampled: the square tested at
  jne .kp1                                        ; the samples (RK_MSPTS; gl.vert ms_point), but
  test dword [rsi + 7*4], F_MS                    ; a character's fragments, which cover every
  jz .kd                                          ; sample of their pixels
  cmp dword [rec_glyph], 0
  jne .kd
  mov eax, RK_MSPTS
  jmp .kd
.kp1:
  test eax, eax
  jnz .kd
  cmp dword [rbx + gls.pysm], 0
  je .kd
  mov eax, RK_PSMOOTH
.kd:
  mov [rsi + 3*4], eax
  mov dword [rsi + 4*4], VWORDS
  mov dword [rsi + 6*4], DRAW_WORDS
  mov eax, [rbx + gls.zon]                        ; [16] the depth test: on, compare, write
  test eax, eax
  jz .z
  mov ecx, [rbx + gls.zfunc]
  shl ecx, 1
  or eax, ecx
  mov ecx, [rbx + gls.zwr]
  shl ecx, 4
  or eax, ecx
.z:
  mov ecx, [rbx + gls.afunc]                      ; and the alpha test (RGB; ALWAYS: none): bit 5
  cmp ecx, 7                                      ; on, bits 8:6 the compare, 19:12 the ref
  je .noaf
  cmp dword [rbx + gls.rgb], 0
  je .noaf
  shl ecx, 6
  or ecx, 32
  or eax, ecx
  mov ecx, [rbx + gls.aref]
  movzx ecx, cl
  shl ecx, 12
  or eax, ecx
.noaf:
  mov [rsi + 16*4], eax
  mov eax, [rbx + gls.lw]                         ; the width: lines' (and RK_EDGES') line width,
  cmp dword [rec_prim], 2                         ; points' and RK_VERTS' the point size (polymode
  je .w4                                          ; POINT's vertices are points of the current
  cmp dword [rec_prim], RK_VERTS                  ; size: newtoy's loop_fat_pnts, pntsize(20), in
  jne .w                                          ; SGI's image and the JIT's frame)
.w4:
  mov eax, [rbx + gls.psz]
  cmp dword [rec_glyph], 0                        ; (a character's: one pixel each)
  je .w4p
  mov eax, [f_one]
  jmp .wr
.w4p:
  mov ecx, [rbx + gls.glctx]
  or ecx, [rbx + gls.ogl]
  jz .w4i
  cmp dword [rec_prim], RK_VERTS                  ; OpenGL's polygon mode POINT: under POINT_SMOOTH
  jne .w                                          ; squares max(size, 1) + 1 pixels on a side, the
  cmp dword [rbx + gls.psm], 0                    ; size as sent, not rounded (INFERRED by
  je .w                                           ; injection, probes pp1 and pp5, both releases'
  vmovd xmm0, eax                                 ; GEs: each vertex an edge primitive E4 = 2 wide,
  vmaxss xmm0, xmm0, [f_one]                      ; its slopes 2 / (size + 1), 0.5 to 10, a smooth
  vaddss xmm0, xmm0, [f_one]                      ; point's box drawn solid); with it off GL_POINTS'
  vmovd eax, xmm0                                 ; int(size + 1/2), at least 1 (.w; INFERRED by
  jmp .wr                                         ; injection, pp4 and pp6: the GEs' rounded size)
.w4i:
  test dword [rsi + 7*4], F_CENTRE                ; IRIS GL's points and polymode POINT's: the size
  jz .wr                                          ; as sent in both releases (probes pp2, pp3), but
  vmovd xmm0, eax                                 ; under subpixel(FALSE) at least 1: the GEs'
  vmaxss xmm0, xmm0, [f_one]                      ; smaller box holds its vertex's pixel centre
  vmovd eax, xmm0                                 ; there (pp2's 0.5s: one pixel each; on the
  jmp .wr                                         ; 1/16 grid pp3's 0.5s hold none)
.w:
  mov ecx, [rbx + gls.glctx]                      ; an OpenGL context's (ge.u's ctx + 0x6D60) width
  or ecx, [rbx + gls.ogl]                         ; or size is int(w + 1/2), IRIS GL's the float
  jz .wr                                          ; as sent: ge.u's sub_FFEC4F88 rounds 0x6D48 (the
  vmovd xmm0, eax                                 ; width) unless line smoothing's on, 0x6D44 (the
  vcvtss2sd xmm0, xmm0, xmm0                      ; size) unless point smoothing's on, the double
  vaddsd xmm0, xmm0, [d_half]                     ; sum truncated (CONFIRMED from its code; igl's
  vcvttsd2si eax, xmm0                            ; linewidthf(3.5) band: E2 - E1 = 3.5 in gt5);
  mov ecx, 1                                      ; at least 1 (GL's rule; GUESS for the GEs, whose
  cmp eax, ecx                                    ; band would be empty).  Smooth lines and points
  cmovl eax, ecx                                  ; don't read [17] (gl.vert smooth_corner,
  vcvtsi2ss xmm0, xmm0, eax                       ; smooth_point)
  vmovd eax, xmm0
.wr:
  mov [rsi + 17*4], eax
  call clipt                                      ; [18] the clip test (clipt) and the
  or eax, [rbx + gls.lop]                         ; logic op
  mov [rsi + 18*4], eax
  mov eax, [rbx + gls.zw5]
  mov [rsi + 20*4], eax
  mov eax, [rbx + gls.zw6]
  mov [rsi + 21*4], eax
  mov eax, [rbx + gls.blend]
  mov [rsi + 22*4], eax
  mov eax, [rbx + gls.bcol]
  mov [rsi + 23*4], eax
  mov eax, [rbx + gls.bcol + 4]
  mov [rsi + 24*4], eax
  call cur_mvp                                   ; the matrix: P x V (single: V), or a draw's
  lea rax, [mvp]                                  ; identity (its vertices in clip coordinates)
  cmp dword [rec_clip], 0
  je .mat
  lea rax, [ident]
.mat:
  COPYD rsi + DRAW_WORDS*4, rax, 16
  mov edx, [rsi + 1*4]                            ; (the last entry's words past the vertices
  imul ecx, edx, DRAW_WORDS                       ; and the places: 0)
  mov eax, [rec_n]
  imul eax, eax, VWORDS
  test dword [rsi + 7*4], F_LPOS
  jz .nlv
  mov r8d, [rec_n]
  lea eax, [rax + r8*4]
.nlv:
  add eax, [rsi + 5*4]
.pad:
  cmp eax, ecx
  jae .put
  mov dword [rsi + rax*4], 0
  inc eax
  jmp .pad
.put:
  mov rcx, rsi
  call hle_put
.empty:
  mov dword [rec_n], 0
  mov dword [rec_held], 0
  mov dword [rec_lpos], 0
  mov rbx, [gcur]
  mov dword [rbx + gls.pstart], 0
.out:
  add rsp, 48
  pop rdi
  pop rsi
  pop rbx
  ret

; hol_draw (rbx = the GL state; rec_flush): the open record's triangles (RK_EDGES under rec_hol:
; IRIS GL's polymode HOLLOW) as ge.u draws HOLLOW in both releases (CONFIRMED by injection into
; gt5's igl polymode cell, IRIX 6.2, and ep4, 5.3, 2026-12-04: docs/re/hle-irisgl.md "polymode"):
; one triangle after another, each in three passes with the stencil test on (0x8000 bit 12):
;   1. its edges that aren't hidden (emask: a polygon's boundary, a quad's) as lines 2 pixels wide
;      whatever the line width (the GEs' E1 / E2 half a pixel past width 1's on each side: gl.vert
;      band at 2.0), under 0x8003 = 0x01019487 (ALWAYS, ref 1, mask 1, zfail and zpass REPLACE)
;      and the depth compare NEVER, the stencil's write mask's bit 0 set (5.3's ep4: 0x8004 0x44
;      over its 0x1C; 6.2's mask was 0xFF already);
;   2. the triangle under 0x0101924A (EQUAL 1, every op ZERO) and the context's depth test and
;      write mask, so its pixels on a band take its fill;
;   3. the edges again under 0x0101924A, NEVER and bit 0: the marks left are cleared.
; The rest is the context's, as the GEs leave it (the line stipple restarting at each triangle's
; edges, as RK_EDGES': hl2's stippled triangle; the pattern on the fill: GUESS).  With the depth
; test off the raster models compare nothing, so passes 1 and 3 draw the edges' colours too (venice
; JIT's frame of gt5: a 2-pixel outline across each edge); the GEs' NEVER says the hardware's
; doesn't, there or at least with the test on (OPEN: docs/re-raster.md "Depth").  The context's
; stencil word, write mask, depth compare and line width are put back, and the record left open
; as HOLLOW's (put_vertex's flush comes in the middle of a surface), empty
hol_draw:
  push rsi
  push rdi
  push r12
  push r13
  push r14
  push r15
  sub rsp, 72
  mov r12d, [rec_n]                               ; the triangles' vertices and places, aside
  mov r15d, [rec_lpos]
  mov rsi, [grec_ptr]
  lea rsi, [rsi + REC_VW * 4]
  mov rdi, [hol_v_ptr]
  imul ecx, r12d, VWORDS
  rep movsd
  test r15d, r15d
  jz .kept
  mov rsi, [lpos_ptr]
  mov rdi, [hol_lp_ptr]
  lea ecx, [r12 * 4]
  rep movsd
.kept:
  mov eax, [rbx + gls.son]                        ; the context's
  mov [rsp + 32], eax
  mov eax, [rbx + gls.sword]
  mov [rsp + 36], eax
  mov eax, [rbx + gls.swm]
  mov [rsp + 40], eax
  mov eax, [rbx + gls.zfunc]
  mov [rsp + 44], eax
  mov eax, [rbx + gls.lw]
  mov [rsp + 48], eax
  mov dword [rec_hol], 0
  mov dword [rbx + gls.son], 1
  xor r13d, r13d                                  ; (the triangle's first vertex)
.tri:
  lea eax, [r13 + 3]
  cmp eax, r12d
  ja .done
  xor r14d, r14d                                  ; (the pass: hol_pass)
.pass:
  imul eax, r13d, VWORDS * 4                      ; the triangle alone in the record
  mov rsi, [hol_v_ptr]
  add rsi, rax
  mov rdi, [grec_ptr]
  lea rdi, [rdi + REC_VW * 4]
  mov ecx, 3 * VWORDS
  rep movsd
  mov dword [rec_n], 3
  mov [rec_lpos], r15d
  test r15d, r15d
  jz .placed
  mov eax, r13d
  shl eax, 4
  mov rsi, [hol_lp_ptr]
  add rsi, rax
  mov rdi, [lpos_ptr]
  mov ecx, 12
  rep movsd
.placed:
  imul eax, r14d, 12
  lea rcx, [hol_pass]
  mov edx, [rcx + rax]
  mov [rec_prim], edx
  mov edx, [rcx + rax + 4]
  mov [rbx + gls.sword], edx
  mov edx, [rsp + 40]                             ; the write mask, compare and width: the
  mov r8d, [rsp + 44]                             ; context's, or the edges' passes' own
  mov r9d, [rsp + 48]
  cmp dword [rcx + rax + 8], 0
  je .set
  or edx, 1
  xor r8d, r8d                                    ; (NEVER)
  mov r9d, [f_two]
.set:
  mov [rbx + gls.swm], edx
  mov [rbx + gls.zfunc], r8d
  mov [rbx + gls.lw], r9d
  call rec_flush
  inc r14d
  cmp r14d, 3
  jb .pass
  add r13d, 3
  jmp .tri
.done:
  mov eax, [rsp + 32]
  mov [rbx + gls.son], eax
  mov eax, [rsp + 36]
  mov [rbx + gls.sword], eax
  mov eax, [rsp + 40]
  mov [rbx + gls.swm], eax
  mov eax, [rsp + 44]
  mov [rbx + gls.zfunc], eax
  mov eax, [rsp + 48]
  mov [rbx + gls.lw], eax
  mov dword [rec_prim], RK_EDGES
  mov dword [rec_hol], 1
  mov dword [rec_n], 0
  mov dword [rec_lpos], 0
  add rsp, 72
  pop r15
  pop r14
  pop r13
  pop r12
  pop rdi
  pop rsi
  ret

; pm_draw (rbx = the GL state; rec_flush): the open record's triangles under glPolygonMode with
; the two faces' modes apart (rec_pmb), as the GEs draw each triangle by its own face's mode
; (INFERRED by injection: docs/re/hle-opengl.md "glPolygonMode"): put out twice, by the front
; face's mode (rec_prim) with the back faces culled, then by the back face's with the front ones
; culled, over GL's own culling (gls.cull's flags: F_CULLBACK culls clockwise, raster y up; GL's
; front face counter-clockwise but under glFrontFace(CW), gls.glff).  So the back faces' pixels
; come after the front faces' (GUESS where they overlap: the GEs' triangles go in turn; GLperf's
; prim tests' don't).  The record is left open as it was (put_vertex's flush comes in the middle
; of a surface), empty
pm_draw:
  push rsi
  push rdi
  push r12
  push r13
  sub rsp, 56
  mov r12d, [rec_n]                               ; the triangles' vertices and places, aside
  mov r13d, [rec_lpos]                            ; (rec_flush moves them past its blocks)
  mov rsi, [grec_ptr]
  lea rsi, [rsi + REC_VW * 4]
  mov rdi, [hol_v_ptr]
  imul ecx, r12d, VWORDS
  rep movsd
  test r13d, r13d
  jz .kept
  mov rsi, [lpos_ptr]
  mov rdi, [hol_lp_ptr]
  lea ecx, [r12 * 4]
  rep movsd
.kept:
  mov eax, [rbx + gls.cull]
  mov [rsp + 32], eax
  mov eax, [rec_prim]
  mov [rsp + 36], eax
  mov eax, [rec_pmb]
  mov [rsp + 40], eax
  mov dword [rec_pmb], 0
  mov ecx, F_CULLBACK                             ; GL's back faces (clockwise, or under
  cmp dword [rbx + gls.glff], 0                   ; glFrontFace(CW) counter-clockwise) culled
  je .f
  mov ecx, F_CULLFRONT
.f:
  mov [rsp + 44], ecx
  or ecx, [rsp + 32]
  mov [rbx + gls.cull], ecx
  call rec_flush
  mov rsi, [hol_v_ptr]                            ; then the front faces culled, the back face's
  mov rdi, [grec_ptr]                             ; mode
  lea rdi, [rdi + REC_VW * 4]
  imul ecx, r12d, VWORDS
  rep movsd
  mov [rec_n], r12d
  mov [rec_lpos], r13d
  test r13d, r13d
  jz .placed
  mov rsi, [hol_lp_ptr]
  mov rdi, [lpos_ptr]
  lea ecx, [r12 * 4]
  rep movsd
.placed:
  mov eax, [rsp + 40]
  dec eax
  mov [rec_prim], eax
  mov ecx, [rsp + 44]
  xor ecx, F_CULLBACK | F_CULLFRONT
  or ecx, [rsp + 32]
  mov [rbx + gls.cull], ecx
  call rec_flush
  mov eax, [rsp + 32]
  mov [rbx + gls.cull], eax
  mov eax, [rsp + 36]
  mov [rec_prim], eax
  mov eax, [rsp + 40]
  mov [rec_pmb], eax
  mov dword [rec_n], 0
  mov dword [rec_lpos], 0
  add rsp, 56
  pop r13
  pop r12
  pop rdi
  pop rsi
  ret

; ── textures (hle-irisgl.md "Textures") ─────────────────────────────────────────────────────────

; tex_block(rsi = the record, edi = the word it starts at): the texture block (gfx.inc DRAW_GL): the
; bind's registers, words 17-19 for raster_gl_tex, the environment and its colour (u.hi 9D's
; 0x2D-0x2F: hgl_texreg), the clamps (0x1008 / 0x1009 / 0x100A: raster_gl_tex)
tex_block:
  mov r8, [gcur]
  lea rdx, [rsi + rdi*4]
  COPYD rdx, r8 + gls.treg, 17
  and dword [rdx], ~0x30                          ; ([0] the type without the lookup table's mode,
  xor eax, eax                                    ; which [20] carries: gl.frag's and gl.vert's
  mov [rdx + 17*4], eax                           ; 0x400 and 0x2xx tests, raster_gl_tex)
  mov [rdx + 18*4], eax
  mov [rdx + 19*4], eax
  mov eax, [r8 + gls.tcol]
  mov [rdx + 21*4], eax
  mov eax, [r8 + gls.tcol + 4]
  mov [rdx + 22*4], eax
  mov eax, [r8 + gls.tclamp]
  mov [rdx + 23*4], eax
  mov eax, [r8 + gls.tclamp + 4]
  mov [rdx + 24*4], eax
  mov eax, [r8 + gls.tclamp + 8]
  mov [rdx + 25*4], eax
  mov eax, [r8 + gls.treg]                       ; [20]: the environment, and the lookup table's
  mov ecx, eax                                    ; mode in bits 4:3 (the type's bits 5:4) and the
  and ecx, 0x30                                   ; format's kind in 6:5 (0 intensity, 1 RGB_5 or
  shr ecx, 1                                      ; RGB_12, 2 another: raster.c Tex tlk; gl.frag)
  and eax, ~0x30                                  ; TV_COMPONENT_SELECT (raster.c tex_selc; raster.asm
  cmp eax, 0x100                                  ; frag_tex): a 2D type whose bits 3:0 are 0-2, the
  jae .nsel                                       ; field's kind, its place s in bits 7:6: bits 10:7
  mov r9d, eax                                    ; 8 | IA << 2 | c, I's channel c (kind 0 s, kind 1
  and r9d, 0xf                                    ; s & 2 with A from c + 1, kind 2 0 or 3), an
  cmp r9d, 2                                      ; intensity texture's kind (gl.frag tex_sel)
  ja .nsel
  shr eax, 6
  cmp r9d, 1
  je .s1
  jb .s0
  xor r9d, r9d                                    ; (kind 2: IA_8's I, or its A)
  test eax, 2
  jz .s2
  mov r9d, 3
.s2:
  mov eax, r9d
  jmp .s0
.s1:
  and eax, 2
  or eax, 4
.s0:
  or eax, 8
  shl eax, 7
  or ecx, eax
  xor r9d, r9d
  jmp .k
.nsel:
  mov eax, [r8 + gls.treg]
  and eax, 0xcf
  xor r9d, r9d
  cmp eax, 3
  je .k
  cmp eax, 4
  je .k
  cmp eax, 8
  je .k
  inc r9d
  cmp eax, 5
  je .k
  cmp eax, 0xc
  je .k
  inc r9d
.k:
  shl r9d, 5
  or ecx, r9d
  or ecx, [r8 + gls.tenv]
  mov eax, [r8 + gls.treg]                        ; a shadow texture's LEQUAL (0x2001 bit 0: raster.c
  and eax, ~0x130                                 ; shadow_pass) in bit 11, for raster.asm
  cmp eax, 0x400                                  ; raster_gl_tex (0x400 and 0x500)
  jne .nle
  test dword [r8 + gls.t2001], 1
  jz .nle
  or ecx, 0x800
.nle:
  mov [rdx + 20*4], ecx
  ret

; tlut_block(rsi = the record, edi = the word it starts at): the lookup table block (gfx.inc
; GL_TL_WORDS): the raster's 0x2100-0x21FF, the bank's (tl_table's [TL_RAST..]).  Clobbers rax, rcx,
; rdx, r8, r9, xmm0
tlut_block:
  call tl_table
  lea r8, [rax + TL_RAST*4]
  lea r9, [rsi + rdi*4]
  COPYD r9, r8, 256
  ret

; xmag_block(rsi = the record, edi = the word it starts at): the sharpen and detail block (gfx.inc
; GL_XB_WORDS): the raster's 0x2080-0x20BF (hle_rtab: sharpen's table, u.hi 66's, then detail's,
; u.hi 67's; a bicubic texture's filter takes all 64), 0x101E, and the detail texture's place, 0
; until raster_gl_tex finds it
xmag_block:
  mov r8, [gcur]
  lea rdx, [rsi + rdi*4]
  lea r9, [hle_rtab]
  COPYD rdx, r9, 64
  mov eax, [r8 + gls.t101e]
  mov [rdx + GL_XB_101E*4], eax
  mov dword [rdx + GL_XB_DETAIL*4], 0
  ret

; u.hi 64 / 65 (32 words): the GEs' sharpen or detail table (SGI's cp_bicubictableentriesone /
; two, GE_BICUBICTABLEENTRIESONE / TWO; docs/re-raster.md "Sharpen and detail": entry i, the LOD
; index (rho's), in word i >> 1's bits 11:0 or 23:12), which the GEs keep (ge.u's state, the bank's
; here) until u.hi 66 / 67 sends it.  libgl sends both at gl_dotexturing, libGLcore at TexturingON
; (glSharpenTexFuncSGIS / glDetailTexFuncSGIS's tables, __venConvTable)
hgl_xtab:
  cmp edx, 32
  jb .ret
  mov r9, [gcur]
  lea r9, [r9 + gls.xtab]
  test r8d, 1                                     ; (u.hi 65: the second table, detail's)
  jz .t
  add r9, 32*4
.t:
  COPYD r9, rcx, 32
.ret:
  ret

; u.hi 66 / 67 (1 word, 0xFEEFFEEF): the GEs send the bank's table to the raster's 0x2080-0x209F /
; 0x20A0-0x20BF (SGI's cp_sendbicubictableone / two: GE_SENDBICUBICTABLEONE passes the 32 words
; through), one set for every bank, for the records made after it (the open one drawn first)
hgl_xsend:
  push rsi
  push rdi
  sub rsp, 40
  mov [rsp + 32], r8d
  call rec_flush
  mov r8d, [rsp + 32]
  mov rsi, [gcur]
  lea rsi, [rsi + gls.xtab]
  lea rdi, [hle_rtab]
  test r8d, 1                                     ; (u.hi 67: detail's)
  jz .t
  add rsi, 32*4
  add rdi, 32*4
.t:
  mov ecx, 32
  rep movsd
  add rsp, 40
  pop rdi
  pop rsi
  ret

; u.hi 62 (32 words): the texture lookup table's words (SGI's cp_xlatetableentries;
; GE_XLATETABLEENTRIES, ge.u's sub_FFEE48E8, copies the 32 into the context's table at its position
; and moves the position on 32: CONFIRMED), into the bank's (tl_table).  Past the table's 256 they
; are dropped (GUESS: ge.u would write on past its end, over the position)
hgl_tlwords:
  cmp edx, 32
  jb .ret
  push rsi
  push rdi
  sub rsp, 40
  mov rsi, rcx
  call tl_table
  mov ecx, [rax + TL_POS*4]
  cmp ecx, 256 - 32
  ja .out
  lea rdi, [rax + rcx*4]
  add ecx, 32
  mov [rax + TL_POS*4], ecx
  mov ecx, 32
  rep movsd
.out:
  add rsp, 40
  pop rdi
  pop rsi
.ret:
  ret

; u.hi 63 (1 word): the table sent (SGI's cp_sendxlatetable; GE_SENDXLATETABLE, ge.u's
; sub_FFEE4970, sets the position back to 0 and, its first word not 0, writes its second word's
; count of the context's table to the raster's 0x2100 on: CONFIRMED).  The command's word is the
; count, libgl gl_tlutbind's 128 for an intensity table (0x2100-0x217F) and 256 for the others,
; libGLcore's 256 (CONFIRMED), taken as both GE words (INFERRED: the CP's handler isn't read; venice
; JIT runs it, probes lut1 and lut2).  The bank's table (tl_table) for the records made after it,
; the open record drawn first
hgl_tlsend:
  cmp edx, 1
  jb .ret
  push rsi
  push rdi
  sub rsp, 40
  mov eax, [rcx]
  mov [rsp + 32], eax
  call rec_flush
  call tl_table
  mov dword [rax + TL_POS*4], 0
  mov ecx, [rsp + 32]
  cmp ecx, 256
  jbe .n
  mov ecx, 256
.n:
  mov rsi, rax
  lea rdi, [rax + TL_RAST*4]
  rep movsd
  add rsp, 40
  pop rdi
  pop rsi
.ret:
  ret

; u.hi 9D (2 words): {register, value}, a texture-unit register (hle-irisgl.md "u.hi 9D"), which
; the GEs write to the raster at once (CONFIRMED by injection, 2026-12-03): 0x2D-0x2F the
; environment colour's R, G, B, 12 bits each (tevdef's TV_COLOR, the raster's 0x4185-0x4187, the
; JIT's blend colour; perfly's sky blends toward 0xCCC each), into the texture blocks made after it;
; 0x0F-0x27 the bind's registers in the bind's order (0x0F 0x1003, 0x10 0x1005, 0x11 0x1004,
; 0x12-0x16 0x1006-0x100A, 0x17 0x300B, 0x18 0x3010, 0x19-0x25 0x1011-0x101D, 0x26 0x101E, 0x27
; 0x2001): libgl zeros them at start, and libGLcore's __venLoadRegTexImage sends 0x18-0x25, a chain's
; offsets, when a level's glTexImage2D completes a mipmapped texture.  The HLE keeps those it draws
; by, each from the next primitive (the record open goes out first): 0x17 the filters, 0x18-0x25 the
; places, 0x26 the detail texture's (a sharpen and detail block's [32]), 0x27 a shadow texture's
; LEQUAL (gls.t2001), and 0x10 the size, the raster's only (the GEs scale s and t by their own copy,
; gls.tgsz;
; CONFIRMED by injection: a 128 x 128 bind under 0x10 = 0x66 repeats twice in the JIT).  Not 0x14 /
; 0x15, the clamps: the GEs' own flags (the bind's word 0) decide how they send s and t, and with
; the raster's alone set the JIT draws black (re-raster.md "Clamping": repeating coordinates biased
; into [N, 2N)).  Only IRIS GL's zeroing sends 0x10-0x17, before any bind.  0x0E the type (the
; raster's 0x7200) and 0x33 0x418F (the bind's word 29): IRIX 6.2 libGLcore's glEnable / glDisable
; of GL_TEXTURE_COLOR_TABLE_SGI (sub_DAE0BF8) sends {0x0E, the bound texture's type with bits 5:4
; 3 or 0} and {0x33, 1 for a LUMINANCE or RGB texture under the table, else 0} (CONFIRMED from its
; code), the lookup table's mode (gl.frag, raster.c tex_tlut); the GEs write 0x0E to 0x7200 and 0x33
; to 0x418F (CONFIRMED by injection into both releases' GEs, 2026-12-07: every index 0x0E-0x3F,
; hle-irisgl.md "u.hi 9D").  Not modelled: 0x0E sent with texturing off (GL_TEXTURE_2D disabled
; with a texture bound) would turn the raster's texturing on, as u.lo DA does (GUESS); venice HLE
; keeps it off
hgl_texreg:
  cmp edx, 2
  jb .out
  mov eax, [rcx]
  lea r9d, [rax - 0x10]
  cmp r9d, 0x27 - 0x10
  jbe .bind
  cmp eax, 0x0e
  je .bind
  cmp eax, 0x33
  je .bind
  mov r8, [gcur]
  mov edx, [rcx + 4]
  and edx, 0xfff
  cmp eax, 0x2d
  je .r
  cmp eax, 0x2e
  je .g
  cmp eax, 0x2f
  jne .out
  mov [r8 + gls.tcol + 4], edx                    ; B
  ret
.r:
  mov eax, [r8 + gls.tcol]
  and eax, 0xffff0000
  or eax, edx
  mov [r8 + gls.tcol], eax
  ret
.g:
  mov eax, [r8 + gls.tcol]
  movzx eax, ax
  shl edx, 16
  or eax, edx
  mov [r8 + gls.tcol], eax
.out:
  ret
.bind:                                            ; (0x0E, 0x10-0x27, 0x33)
  sub rsp, 40
  mov [rsp + 32], rcx
  call rec_flush
  mov rcx, [rsp + 32]
  mov r8, [gcur]
  mov eax, [rcx]
  mov edx, [rcx + 4]
  cmp eax, 0x0e
  je .type
  cmp eax, 0x33
  je .noal
  cmp eax, 0x10
  je .size
  cmp eax, 0x17
  je .filt
  cmp eax, 0x18
  jb .bout                                        ; (0x1004, 0x1006-0x100A: not kept)
  cmp eax, 0x26
  je .det
  cmp eax, 0x27
  je .le
  mov [r8 + gls.treg + 12 + rax*4 - 0x18*4], edx  ; 0x3010, 0x1011-0x101D
  jmp .bout
.le:
  mov [r8 + gls.t2001], edx                       ; 0x2001
  jmp .bout
.det:
  mov [r8 + gls.t101e], edx                       ; 0x101E
  jmp .bout
.size:
  mov [r8 + gls.treg + 4], edx                    ; 0x1005, the raster's
  jmp .bout
.filt:
  mov [r8 + gls.treg + 8], edx                    ; 0x300B
  jmp .bout
.type:
  mov [r8 + gls.treg], edx                        ; 0x7200
  jmp .bout
.noal:
  mov eax, [r8 + gls.tenv]                        ; 0x418F: the environment's bit 2 (tenv_of)
  and eax, ~4
  cmp edx, 1
  jne .noal1
  or eax, 4
.noal1:
  mov [r8 + gls.tenv], eax
.bout:
  add rsp, 40
  ret

; u.hi 5E (12 words, then the data; W_TAG): a download into texture memory (hle-irisgl.md "u.hi
; 5E"): word 0 the bank (<< 20) and an offset, word 1 an offset, both in 2-word units (the raster's
; 0x3010 is 0x600000 | word 0; td_sf's downloads have word 1 = 0x2224, 0x88c ..., each the place a
; later u.lo 6D names in 0x3010 or 0x1011-0x101D: the place is their sum, INFERRED), word 3 the
; texture words, word 9 the data words (32 a chunk, the last padded).  The data
; that doesn't come with the command comes in p.hi FC {1}s: hgl_texmore.  The record open goes out
; first (one drawn after the words change would find the new ones).  -> eax = 1 while more is to
; come (gfx/hle.asm h_texload: ld_kind 3)
hgl_texload:
  push rsi
  push rdi
  sub rsp, 40
  xor eax, eax
  cmp edx, 12
  jb .out
  mov rsi, rcx
  mov edi, edx
  call rec_flush
  mov eax, [rsi]                                  ; the place: g_texw's index
  mov ecx, eax
  and ecx, 0xfffff
  add ecx, [rsi + 4]
  and ecx, 0xfffff
  add ecx, ecx
  test eax, 1 << 20
  jz .b0
  add ecx, [g_recfg + recfg.tbank]
.b0:
  mov [td_pos], ecx
  mov eax, [rsi + 3*4]
  mov [td_left], eax
  mov eax, [rsi + 9*4]
  mov [td_data], eax
  lea rcx, [rsi + 12*4]
  lea edx, [rdi - 12]
  call tex_take
.out:
  add rsp, 40
  pop rdi
  pop rsi
  ret

; hgl_texmore(u32 *words rcx, u32 n edx) -> eax = 1 while more is to come: a download's next data
; words (gfx/hle.asm h_fc: a p.hi FC {1}'s, past its 32-word header)
hgl_texmore:
  jmp tex_take

; tex_take(u32 *words rcx, u32 n edx) -> eax = 1 while more is to come: a download's next n data
; words, the texture words among them into texture memory: raster.asm raster_tex_words, or getest
; -r's g_hle_texw (a 0x0B group for gfxview)
tex_take:
  push rbx
  sub rsp, 32
  mov ebx, edx
  mov r8d, edx
  cmp r8d, [td_left]
  cmova r8d, [td_left]
  test r8d, r8d
  jz .data
  sub [td_left], r8d
  mov eax, [td_pos]
  add [td_pos], r8d
  mov rdx, rcx
  mov ecx, eax
  mov rax, [g_hle_texw]
  test rax, rax
  jz .raster
  call rax
  jmp .data
.raster:
  call raster_tex_words
.data:
  xor eax, eax
  sub [td_data], ebx
  jbe .done
  inc eax
  jmp .out
.done:
  mov dword [td_data], 0
.out:
  add rsp, 32
  pop rbx
  ret

; u.lo 6D (30 words): bind a texture (hle-irisgl.md "u.lo 6D"): word 1 the type (0x7200), 2 / 3
; the s and t scale factors, 5 0x1005, 8 / 9 / 10 0x1008 / 0x1009 / 0x100A (the clamps; r a 3D
; texture's, whose type is 0x200 | the format and whose 0x1005 has log2 D in bits 11:8: ogl's tex3d,
; docs/re-raster.md "3D textures"), 11 0x300B, 12 0x3010,
; 13-25 0x1011-0x101D, 26 0x101E (the detail texture's place: docs/re-raster.md "Sharpen and
; detail"), 28 the environment (0x4184 = word | 2; raster.asm's reading: 0x68 blend,
; 0x1C decal of RGB, 0x54 decal, anything else modulate), 29 1 where the environment keeps the
; fragment's alpha (0x418F: OpenGL's texture of 3 components, IRIS GL's one-component texture and
; every decal; gl.frag: the fragment's alpha not multiplied by the texel's, a decal still mixing by
; it, docs/re-raster.md "A texture without alpha"); texturing on
hgl_texbind:
  sub rsp, 40
  cmp edx, 30
  jb .out
  mov [rsp + 32], rcx
  call rec_flush
  mov rcx, [rsp + 32]
  mov r8, [gcur]
  mov dword [r8 + gls.ton], 1
  mov eax, [rcx + 1*4]
  mov [r8 + gls.treg], eax
  mov eax, [rcx + 5*4]
  mov [r8 + gls.treg + 4], eax
  mov [r8 + gls.tgsz], eax                        ; (the GEs' copy too)
  mov eax, [rcx + 11*4]
  mov [r8 + gls.treg + 8], eax
  mov eax, [rcx + 12*4]
  mov [r8 + gls.treg + 12], eax
  COPYD r8 + gls.treg + 16, rcx + 13*4, 13
  mov eax, [rcx + 26*4]                           ; 0x101E
  mov [r8 + gls.t101e], eax
  mov eax, [rcx + 27*4]                           ; 0x2001
  mov [r8 + gls.t2001], eax
  mov eax, [rcx + 2*4]
  mov [r8 + gls.tsc], eax
  mov eax, [rcx + 3*4]
  mov [r8 + gls.tsc + 4], eax
  mov eax, [rcx + 8*4]                            ; 0x1008 / 0x1009 / 0x100A: the clamps
  mov [r8 + gls.tclamp], eax
  mov eax, [rcx + 9*4]
  mov [r8 + gls.tclamp + 4], eax
  mov eax, [rcx + 10*4]
  mov [r8 + gls.tclamp + 8], eax
  mov eax, [rcx + 28*4]
  mov r9d, [rcx + 29*4]
  call tenv_of
  mov [r8 + gls.tenv], edx
.out:
  add rsp, 40
  ret

; tenv_of(eax = the environment word, the bind's word 28; r9d = its word 29) -> edx: the texture
; block's [20] (gfx.inc), 1 blend (0x68), 2 decal of an RGB texture (0x1C), 3 decal (0x54), 0
; modulate (anything else: raster.asm's reading), | 4 where word 29 is 1: the fragment's alpha kept
; (the GEs pass it to the raster's 0x418F; gl.frag).  Clobbers eax, r10d
tenv_of:
  and eax, 0xfc
  xor edx, edx
  mov r10d, 1
  cmp eax, 0x68
  cmove edx, r10d
  mov r10d, 2
  cmp eax, 0x1c
  cmove edx, r10d
  mov r10d, 3
  cmp eax, 0x54
  cmove edx, r10d
  cmp r9d, 1
  jne .out
  or edx, 4
.out:
  ret

; ── OpenGL's own texture commands (hle-opengl.md "glTexEnv, glTexParameter and glTexImage2D") ──
; The bind (u.lo 6D) carries all of a texture's state; these change part of it between binds, and
; the GEs write what they carry to the raster at once (CONFIRMED by qt3's and injected commands'
; raster words, 2026-12-03), so each takes effect from the next primitive.

; u.lo D4 (2 words): glTexEnv's mode (libGLcore __venLoadRegTexEnv: the environment word __venTexEnv
; compiles for the bound texture and 1 where it keeps the fragment's alpha, as the bind's words 28 and
; 29): the raster's 0x4184 = word | 2 and 0x418F.  GL_BLEND's colour follows it as u.hi 9D 0x2D-0x2F
hgl_gltexenv:
  cmp edx, 2
  jb .ret
  sub rsp, 40
  mov [rsp + 32], rcx
  call rec_flush
  mov rcx, [rsp + 32]
  mov eax, [rcx]
  mov r9d, [rcx + 4]
  call tenv_of
  mov r8, [gcur]
  mov [r8 + gls.tenv], edx
  add rsp, 40
.ret:
  ret

; u.lo D7 (3 words): glTexParameter (libGLcore __venLoadRegTexParameter), word 0 which: 0 / 1 / 4 the
; wrap of s / t / r {the bind's word 0, the raster's 0x1008 / 0x1009 / 0x100A}, 2 the minification
; {0x300B, 0x1005: the filter, and the chain's last level the filter uses; the raster's 0x1005
; only, the GEs scaling s and t by the bind's size still (CONFIRMED by injection)}, 3 the
; magnification {0x300B, 0}.  libGLcore sends it for the bound texture (its own size, so the two
; agree)
hgl_gltexparam:
  cmp edx, 3
  jb .ret
  sub rsp, 40
  mov [rsp + 32], rcx
  call rec_flush
  mov rcx, [rsp + 32]
  mov r8, [gcur]
  mov eax, [rcx]
  mov r9d, [rcx + 4]
  mov r10d, [rcx + 8]
  cmp eax, 1
  jb .s
  je .t
  cmp eax, 3
  jb .min
  je .mag
  cmp eax, 4
  jne .out
  mov [r8 + gls.tclamp + 8], r10d                 ; 0x100A (4: r's wrap, a 3D texture's)
  jmp .out
.s:
  mov [r8 + gls.tclamp], r10d                     ; 0x1008
  jmp .out
.t:
  mov [r8 + gls.tclamp + 4], r10d                 ; 0x1009
  jmp .out
.min:
  mov [r8 + gls.treg + 4], r10d                   ; 0x1005
.mag:
  mov [r8 + gls.treg + 8], r9d                    ; 0x300B
.out:
  add rsp, 40
.ret:
  ret

; u.lo DA (12 words): a texture not mipmapped made complete by glTexImage2D's level 0 (libGLcore
; CheckConsistenceTexImage -> __venLoadRegTexImage(t, 0); a mipmapped one is bound by a u.lo 6D): the
; bind's words 1-5, 8-12, 28 and 29, {type, s scale, t scale, 0x1003, 0x1005, 0x1008, 0x1009, 0x100A,
; 0x300B, 0x3010, environment, 29's}.  The GEs write them as a bind's, texturing on (0x7200 = the
; type after a u.hi 5D too) and the chain's offsets 0x1011-0x101D left as they were, and scale s and
; t by its size from then (CONFIRMED by injection: a 512 x 256 after a 128 x 128 bind drawn whole)
hgl_glteximg0:
  cmp edx, 12
  jb .ret
  sub rsp, 40
  mov [rsp + 32], rcx
  call rec_flush
  mov rcx, [rsp + 32]
  mov r8, [gcur]
  mov dword [r8 + gls.ton], 1
  mov eax, [rcx]
  mov [r8 + gls.treg], eax                        ; 0x7200
  mov eax, [rcx + 4*4]
  mov [r8 + gls.treg + 4], eax                    ; 0x1005
  mov [r8 + gls.tgsz], eax                        ; (the GEs' copy too: the JIT scales by it)
  mov eax, [rcx + 8*4]
  mov [r8 + gls.treg + 8], eax                    ; 0x300B
  mov eax, [rcx + 9*4]
  mov [r8 + gls.treg + 12], eax                   ; 0x3010
  mov eax, [rcx + 1*4]
  mov [r8 + gls.tsc], eax
  mov eax, [rcx + 2*4]
  mov [r8 + gls.tsc + 4], eax
  mov eax, [rcx + 5*4]
  mov [r8 + gls.tclamp], eax
  mov eax, [rcx + 6*4]
  mov [r8 + gls.tclamp + 4], eax
  mov eax, [rcx + 7*4]
  mov [r8 + gls.tclamp + 8], eax
  mov eax, [rcx + 10*4]
  mov r9d, [rcx + 11*4]
  call tenv_of
  mov [r8 + gls.tenv], edx
  add rsp, 40
.ret:
  ret

; u.hi 5D (1 word): texturing off
hgl_notex:
  sub rsp, 40
  call rec_flush
  mov r8, [gcur]
  mov dword [r8 + gls.ton], 0
  add rsp, 40
  ret

; Before an OpenGL texture load's words go into texture memory (gfx/hle.asm h_texnocopy, u.hi 5F): the
; open record drawn first, the bound texture left as it is.  The GEs write the download through 0x7200
; = 0x700 and 0x3010 = 0x600000 and then put the bound texture's back (CONFIRMED by venice JIT's raster
; words, 2026-12-05: after each of gt6's GLperf loads 0x7200 = the bound type, 0x3010 its place, as
; after levels 1-6 of a mipmapped texture bound after its level 0 was loaded)
hgl_texflush:
  sub rsp, 40
  call rec_flush
  add rsp, 40
  ret

; ── the polygon pattern and the alpha test (hle-irisgl.md "u.hi 7A, 7B", "u.hi 41") ────────────

; u.hi 7B (32 words): setpattern's rows, row i in word i (a 16-bit row twice), rows 0-15 then 0-15
; again: the raster's pattern rows 0x4140 + i (CONFIRMED by injection).  A patterned triangle's
; pixel (x, y) is drawn when bit 31 - ((x - wx) & 31) of row (y - wy) & 31 is set: anchored to the
; window's lower left (wx, wy its raster origin, p.hi 1D).  CONFIRMED 2026-12-01 by injection (the
; GEs write the raster's 0x4182 / 0x4183 = -wx & 31, -wy & 31 for windows at (5, 9) and (27, 17),
; IRIS GL's and OpenGL's alike; re-raster.md "Polygon pattern") and by SGI's image of newtoy's
; pat_grid (its window at (0, -1): the HLE's screen-anchored rows were one off, 26% of its pixels).
; The record's block carries the rows so turned (rec_flush) that gl.frag's rule is the screen's
SETFN hgl_pattern, gls.prow, 32

; u.lo B3 (33 words): glPolygonStipple (libGLcore __glvenConvertPolygonStipple: word 0 is 0, then the
; context's 32 rows as it keeps them, row 0 the bottom): the rows of IRIS GL's pattern, drawn by its
; rule (recc1's ideas_ogl, a checkerboard shadow, the JIT's in every pixel), anchored to the window
; as IRIS GL's (CONFIRMED by injection, hgl_pattern: the GEs move it by the window's origin; GL's
; own rule too)
SETFN hgl_glstipple, gls.prow, 32, 1

; u.hi 7A (1 word): the pattern on (1) or off (0: the solid pattern sends all ones and 0)
SETF hgl_patton, gls.pat, NZ

; u.hi 46 (2 words): afunction: ref & 0xFFF, func & 7 (AF_NEVER 0, LESS 1, EQUAL 2, LEQUAL 3,
; GREATER 4, NOTEQUAL 5, GEQUAL 6, ALWAYS 7).  gl.frag compares the fragment's alpha (after the
; texture, at 8 bits: a x 255 / 4095 rounded) with ref (0..255): GUESS in the compare's
; precision (the raster's 0x4197 holds ref x 16 + 7, which the JIT compares in 12 bits: raster.asm
; atest_here; one 8-bit step apart at most)
hgl_afunction:
  cmp edx, 2
  jb .out
  mov r8, [gcur]
  mov eax, [rcx]
  and eax, 0xfff
  mov [r8 + gls.aref], eax
  mov eax, [rcx + 4]
  and eax, 7
  mov [r8 + gls.afunc], eax
.out:
  ret

; u.hi 43 (1 word): logicop(op): LO_ZERO 0 .. LO_ONE 15 (GL/glconsts.h), GL's 4-bit code, the
; source and the stored pixel's bits (docs/re-raster.md "Logic ops": ge.u makes it the image
; engines' function in place of the blend, for any op but LO_SRC 3); gls.lop, each record's [18]
hgl_logicop:
  test edx, edx
  jz .out
  mov r8, [gcur]
  mov eax, [rcx]
  and eax, 15
  xor edx, edx
  cmp eax, 3                                      ; (LO_SRC: none)
  je .set
  shl eax, 12
  lea edx, [rax + 0x800]
.set:
  mov [r8 + gls.lop], edx
.out:
  ret

; u.lo A1 (1 word): glLogicOp(opcode): GL_CLEAR 0x1500 .. GL_SET 0x150F, the same 4-bit code as
; logicop's.  It changes what is drawn at once in colour index with LOGIC_OP on, and in RGB with
; BLEND on under the equation LOGIC_OP; under COLOR_LOGIC_OP the op in use stays until the next
; glEnable of it (frag_lop, below)
hgl_gllogicop:
  test edx, edx
  jz .out
  push rbx
  sub rsp, 32
  mov ebx, [rcx]
  call ogl
  mov r8, [gcur]
  mov eax, ebx
  sub eax, 0x1500
  cmp eax, 15
  ja .done
  mov [r8 + gls.gllop], eax
  mov ecx, gls.glcilop
  cmp dword [r8 + gls.rgb], 0
  je .en
  cmp dword [r8 + gls.glleq], 0
  je .done
  mov ecx, gls.glbon
.en:
  cmp dword [r8 + rcx], 0
  je .done
  call frag_lop
.done:
  add rsp, 32
  pop rbx
.out:
  ret

; u.hi 78 (2 words): setlinestyle: {pattern != 0xFFFF, the 16-bit pattern} (word 0 makes no
; difference to the GEs: on is the pattern not solid, docs/re-raster.md "Line stipple"); the count
; starts again at 0 (the GEs' next StippleInit 0x0FF)
hgl_lstyle:
  cmp edx, 2
  jb .out
  mov r8, [gcur]
  mov eax, [rcx + 4]
  movzx eax, ax
  mov [r8 + gls.lspat], eax
  xor ecx, ecx
  cmp eax, 0xffff
  setne cl
  mov [r8 + gls.lson], ecx
  mov dword [r8 + gls.lsn], 0
.out:
  ret

; u.hi 79 (1 word): lsrepeat(factor): the repeat (1 .. 255: LineStpCtl's 8 bits)
hgl_lsrepeat:
  test edx, edx
  jz .out
  mov r8, [gcur]
  mov eax, [rcx]
  movzx eax, al
  mov ecx, 1
  cmp eax, ecx
  cmovb eax, ecx
  mov [r8 + gls.lsrep], eax
  mov dword [r8 + gls.lsn], 0
.out:
  ret

; u.lo 9E (2 words): glLineStipple(factor, pattern): the repeat (GL's 1 .. 256) and the pattern;
; LINE_STIPPLE's enable (glcap) turns it on
hgl_gllstip:
  cmp edx, 2
  jb .out
  mov r8, [gcur]
  mov eax, [rcx]
  mov edx, 1
  cmp eax, edx
  cmovl eax, edx
  mov edx, 256
  cmp eax, edx
  cmovg eax, edx
  mov [r8 + gls.lsrep], eax
  mov eax, [rcx + 4]
  and eax, 0xffff
  mov [r8 + gls.lspat], eax
.out:
  ret

; u.lo 9D (2 words): glPolygonMode(face, mode): FRONT 0x404, BACK 0x405, FRONT_AND_BACK 0x408; POINT
; 0x1B00, LINE 0x1B01, FILL 0x1B02.  ge.u draws each triangle by its face's mode (INFERRED 2026-12-01 by
; injection into backtrace's state: FRONT LINE drew a 15-vertex GL_POLYGON's front-facing triangles as
; lines, BACK LINE the same ones filled).  Which edges LINE draws (CONFIRMED by injection 2026-12-02,
; by the pixels; the 39 raster lines counted 12-01 for that 15-gon weren't all drawn): a GL_POLYGON's
; boundary for 3 to 11 vertices; for 12 (ge.u's batch, PB_MAX) each fan triangle's first two edges, v0
; to vi and vi to vi+1, so every diagonal and not the closing edge; past the 12th vertex the same, but
; ge.u then hides a few more, which ones changing with what it drew before (OPEN: the same 15-gon lost
; 0-2 in one test and 0-1, 0-11, 14-0 in another); each quad's boundary for quads and quad strips;
; every edge of triangles, their strips and fans.  The hidden ones are a mask on each triangle's first
; vertex (emask).  The HLE draws by the front face's mode, as polymode (gls.pmode: PYM_FILL, POINT,
; LINE 3; bgn: RK_EDGES, RK_VERTS, each triangle's edges or vertices); GUESS where the faces differ:
; the back face's own isn't drawn.
hgl_glpmode:
  cmp edx, 2
  jb .out
  push rbx
  sub rsp, 32
  mov rbx, rcx
  call ogl
  mov r8, [gcur]
  mov r9, [r8 + gls.glpmf]                        ; (both faces' modes before: .done)
  mov eax, [rbx + 4]
  lea ecx, [rax - 0x1B00]
  cmp ecx, 2
  ja .done
  mov ecx, [rbx]
  cmp ecx, 0x405
  je .back
  cmp ecx, 0x404
  je .front
  cmp ecx, 0x408
  jne .done
  mov [r8 + gls.glpmb], eax
.front:
  mov [r8 + gls.glpmf], eax
  sub eax, 0x1B00                                 ; POINT 0, LINE 1, FILL 2 -> PYM_POINT 2, LINE 3,
  mov ecx, PYM_FILL                               ; FILL 1
  cmp eax, 2
  je .pm
  lea ecx, [rax + 2]
.pm:
  mov [r8 + gls.pmode], ecx
  jmp .done
.back:
  mov [r8 + gls.glpmb], eax
.done:
  cmp r9, [r8 + gls.glpmf]                        ; one changed: the offset's enables with it
  je .same
  call pm_off
.same:
  add rsp, 32
  pop rbx
.out:
  ret

; u.lo 9F (1 word): glPushAttrib(mask); u.lo A0 (1 word, 0): glPopAttrib.  GL's state is kept in
; two places.  libGLcore keeps part of it itself (__glvenim_PushAttrib -> ge_opengl_push_attrib,
; sub_DB17594, through its own glGet): the current colour, index, normal, texture coordinate and
; edge flag, the evaluators' grids and their enables, the pixel modes (maps, scales and biases,
; zoom, READ_BUFFER), the texture parameters, environment and enables, LIST_BASE.  On a pop it
; sends that part again as ordinary commands (sub_DB1802C), then u.lo A0.  The GEs keep the rest:
; ge.u's GE_OPENGL_PUSH_ATTRIB (0x59C: sub_FFEF6940 -> sub_FFEF6A28, 5.3's ge.u) tests every group
; (ACCUM, COLOR_BUFFER, CURRENT, DEPTH_BUFFER, EVAL, FOG, HINT, LIGHTING, LINE, PIXEL_MODE, POINT,
; POLYGON, POLYGON_STIPPLE, SCISSOR, STENCIL, TEXTURE, TRANSFORM, VIEWPORT and MULTISAMPLE
; 0x20000000), each with its enables when ENABLE (0x2000) is in the mask too, and
; GE_OPENGL_POP_ATTRIB (0x5A0: sub_FFEF7718) puts them back.  Here a push keeps a copy of the
; bank's state (AT_DEPTH deep, as libGLcore's stack, past which it sends no push), and a pop puts
; back the fields of the groups pushed (attr_tab) and remakes what's made from them.  Which fields
; each group holds is GL 1.1's (6.2's tables): CONFIRMED for 6.5.22's 2026-12-23 (every glGet value
; and enable set, each group pushed and popped alone: the same ones back as SGI's microcode puts
; back), INFERRED for the others
hgl_glpusha:
  test edx, edx
  jz .out
  push rbx
  push rsi
  push rdi
  sub rsp, 32
  mov ebx, [rcx]
  call ogl
  mov rsi, [gcur]
  mov eax, [rsi + gls.asp]
  cmp eax, AT_DEPTH
  jae .done
  inc dword [rsi + gls.asp]
  call at_frame
  mov rcx, [at_mask_ptr]
  mov [rcx + rax*4], ebx
  imul rdi, rax, gls_size
  mov rcx, [at_state_ptr]
  add rdi, rcx
  mov ecx, gls_size / 4
  rep movsd
.done:
  add rsp, 32
  pop rdi
  pop rsi
  pop rbx
.out:
  ret

hgl_glpopa:
  push rbx
  push rsi
  push rdi
  push r12
  sub rsp, 40
  call ogl
  mov rbx, [gcur]
  mov eax, [rbx + gls.asp]
  test eax, eax
  jz .done
  call rec_flush                                  ; (what's open is drawn in the state before)
  mov eax, [rbx + gls.asp]
  dec eax
  mov [rbx + gls.asp], eax
  call at_frame
  mov rcx, [at_mask_ptr]
  mov r12d, [rcx + rax*4]
  imul rsi, rax, gls_size
  mov rcx, [at_state_ptr]
  add rsi, rcx
  test r12d, 0x8                                  ; (POLYGON: a polygon mode that changes back takes
  jz .tab                                         ; the offset's enables from before the pop, as
  mov rax, [rsi + gls.glpmf]                      ; ge.u's pop puts the enables back last)
  cmp rax, [rbx + gls.glpmf]
  je .tab
  mov r8, rbx
  call pm_off
.tab:
  lea rdi, [attr_tab]
.t:
  test [rdi + 8], r12d
  jz .n
  mov eax, [rdi]
  mov ecx, [rdi + 4]
.c:
  mov edx, [rsi + rax]
  mov [rbx + rax], edx
  add eax, 4
  dec ecx
  jnz .c
.n:
  add rdi, 12
  lea rax, [attr_end]
  cmp rdi, rax
  jb .t
  test r12d, 0x4000 | 0x2000                      ; BLEND, LOGIC_OP and COLOR_LOGIC_OP turned as
  jz .made                                        ; glEnable and glDisable would, last and in ge.u's
  mov rdi, rsi                                    ; order, those on whatever they were
  mov r8, rbx
  mov esi, [rdi + gls.glbon]
  lea esi, [rsi + rsi*2]
  call gc_blend
  mov esi, [rdi + gls.glcilop]
  lea esi, [rsi + rsi*2]
  call gc_lop
  mov esi, [rdi + gls.clopon]
  lea esi, [rsi + rsi*2]
  call gc_clop
.made:                                            ; (what's made from the fields)
  call alpha_apply
  call glsc_apply
  call gldraw_apply
  mov r8, rbx
  call cull_set
  mov r8, rbx
  call lsm_gl
  xor eax, eax
  cmp dword [rbx + gls.glcmon], 0
  je .cm
  mov eax, [rbx + gls.glcmf]
.cm:
  mov [rbx + gls.lmc], eax
.done:
  add rsp, 40
  pop r12
  pop rdi
  pop rsi
  pop rbx
  ret

; at_frame(depth eax) -> rax: the selected bank's glPushAttrib frame at that depth.  Clobbers rcx,
; rdx, r8
at_frame:
  mov r8d, eax
  mov rax, [gcur]
  mov rcx, [glst_ptr]
  sub rax, rcx
  xor edx, edx
  mov ecx, gls_size
  div rcx
  imul eax, eax, AT_DEPTH
  add eax, r8d
  ret

section .rdata
align 4
; attr_tab: glPopAttrib's fields, each a dword offset into gls, its dwords and the groups that hold
; it (GL 1.1's attribute bits; 0x2000 ENABLE for the enables).  CURRENT's colour, index, normal and
; texture coordinate come again from libGLcore too; the matrix mode is gls.mcur alone (mmode's
; MSINGLE isn't GL's); texture bindings and environment are libGLcore's (sent again on the pop)
attr_tab:
  dd gls.col, 4, 0x1                              ; CURRENT
  dd gls.cidx, 1, 0x1
  dd gls.nrm, 4, 0x1
  dd gls.tc, 4, 0x1
  dd gls.rpx, 7, 0x1                              ; (rpx, rpy, rpv, rpz, rpq)
  dd gls.rpfx, 13, 0x1                            ; (rpfx, rpfy, rpidx, rpcol, rpfz, rpfw, rptc)
  dd gls.psz, 1, 0x2                              ; POINT
  dd gls.glps, 1, 0x2 | 0x2000
  dd gls.lw, 1, 0x4                               ; LINE
  dd gls.glls, 1, 0x4 | 0x2000
  dd gls.lson, 1, 0x4 | 0x2000
  dd gls.lspat, 2, 0x4                            ; (lspat, lsrep)
  dd gls.glcf, 1, 0x8                             ; POLYGON
  dd gls.glff, 1, 0x8
  dd gls.glcon, 1, 0x8 | 0x2000
  dd gls.glpmf, 2, 0x8                            ; (glpmf, glpmb)
  dd gls.pmode, 1, 0x8
  dd gls.pysm, 1, 0x8 | 0x2000
  dd gls.pat, 1, 0x8 | 0x2000
  dd gls.zoff, 1, 0x8
  dd gls.pofac, 2, 0x8                            ; (pofac, pobias: the GEs' stack keeps them, and
  dd gls.pofon, 1, 0x8 | 0x2000                   ; the enable; probe gpo3)
  dd gls.gofac, 1, 0x8
  dd gls.poffk, 1, 0x8
  dd gls.poln, 2, 0x8 | 0x2000                    ; (poln, popt)
  dd gls.prow, 32, 0x10                           ; POLYGON_STIPPLE
  dd gls.shade, 1, 0x40                           ; LIGHTING
  dd gls.lit, 1, 0x40 | 0x2000
  dd gls.lmask, 1, 0x40 | 0x2000
  dd gls.bmon, 1, 0x40
  dd gls.lmodel, 8, 0x40
  dd gls.mat, 36, 0x40                            ; (mat, bmat)
  dd gls.lights, LT_WORDS * 8, 0x40
  dd gls.glcmon, 1, 0x40 | 0x2000
  dd gls.glcmf, 1, 0x40
  dd gls.glcmface, 1, 0x40
  dd gls.fogon, 1, 0x80 | 0x2000                  ; FOG
  dd gls.fogm, 10, 0x80                           ; (fogm, fogge, fogp, fogc, fogi)
  dd gls.zon, 1, 0x100 | 0x2000                   ; DEPTH_BUFFER
  dd gls.zfunc, 2, 0x100                          ; (zfunc, zwr)
  dd gls.cdepth, 1, 0x100
  dd gls.cacc, 4, 0x200                           ; ACCUM_BUFFER
  dd gls.son, 1, 0x400 | 0x2000                   ; STENCIL_BUFFER
  dd gls.sword, 3, 0x400                          ; (sword, swm, sclr)
  dd gls.vp, 4, 0x800                             ; VIEWPORT
  dd gls.zw5, 2, 0x800                            ; (zw5, zw6)
  dd gls.gldr, 2, 0x800
  dd gls.mcur, 1, 0x1000                          ; TRANSFORM
  dd gls.nmode, 1, 0x1000 | 0x2000
  dd gls.cpon, 1, 0x1000 | 0x2000
  dd gls.cpl, 24, 0x1000
  dd gls.glaon, 1, 0x4000 | 0x2000                ; COLOR_BUFFER
  dd gls.glaf, 2, 0x4000                          ; (glaf, glaref)
  dd gls.glarf, 1, 0x4000
  dd gls.dith, 1, 0x4000 | 0x2000
  dd gls.glbf, 1, 0x4000                          ; (BLEND, LOGIC_OP and COLOR_LOGIC_OP: hgl_glpopa)
  dd gls.bcol, 2, 0x4000
  dd gls.bcolf, 4, 0x4000
  dd gls.gllop, 2, 0x4000                         ; (gllop, glleq)
  dd gls.ccol, 4, 0x4000
  dd gls.ciclr, 3, 0x4000                         ; (ciclr, cimask, cimset)
  dd gls.cmask, 2, 0x4000
  dd gls.imaskn, 1, 0x4000                        ; (INDEX_WRITEMASK)
  dd gls.glwm, 1, 0x4000
  dd gls.gldraw, 1, 0x4000
  dd gls.hpersp, 2, 0x8000                        ; HINT (hpersp, hfog)
  dd gls.gllsh, 1, 0x8000
  dd gls.glpsh, 1, 0x8000
  dd gls.glpysh, 1, 0x8000
  dd gls.tgon, 1, 0x40000 | 0x2000                ; TEXTURE (texgen)
  dd gls.tgmode, 36, 0x40000                      ; (tgmode, tgplane, tgobj)
  dd gls.glrd, 1, 0x20                            ; PIXEL_MODE (glReadBuffer: ge.u's pop re-reads it)
  dd gls.pcsb, 16, 0x20                           ; (pcsb, pmsb)
  dd gls.conv2, 2, 0x20 | 0x2000                  ; (conv2, sep2)
  dd gls.ilace, 1, 0x20
  dd gls.hgon, 2, 0x20 | 0x2000                   ; (hgon, mmon)
  dd gls.glscon, 1, 0x80000 | 0x2000              ; SCISSOR
  dd gls.glsc, 4, 0x80000
  dd gls.msen, 1, 0x20000000 | 0x2000             ; MULTISAMPLE_BIT_EXT
  dd gls.msval, 1, 0x20000000
  dd gls.msinv, 1, 0x20000000
  dd gls.evauto, 1, 0x10000 | 0x2000              ; EVAL: AUTO_NORMAL (the maps' enables, the GEs'
attr_end:                                         ; evaluator state, not kept: not checked)

section .text

; OpenGL's blending and logic op, gls.blend and gls.lop (a record's [22] and [18]): never both.  ge.u
; has one kind of fragment operation in use ([0x3388]: 1 plain, 2 blending, 3 a logic op) and changes
; it in its commands; the kind isn't worked out anew from the state, and what a command leaves alone
; shows: a glLogicOp waits for COLOR_LOGIC_OP's next glEnable, glBlendEquationEXT blends under it,
; glDisable(BLEND) ends it.  The routines here change it as 6.5.22's do (CONFIRMED from its code, and
; by drawing 2026-12-23: 42 triangles between such calls in IRIX 6.5.22 and in 6.2, SGI's
; microcode's records and these the same).  5.3's and 6.2's know no COLOR_LOGIC_OP, and without it on
; all this says what was INFERRED from 5.3's by injection into backtrace's state (2026-12-01,
; tools/re/lopinject.py): the equation LOGIC_OP with BLEND on gives the logic program
; (EXT_blend_logic_op), LOGIC_OP's enable nothing in RGB (GL 1.0: it is colour index's)

; frag_lop(op eax; r8 = the GL state): a logic op, but COPY (sub_FFEA43B0): it ends one in use, or a MIN
; or MAX blend, which the image engines do as one, and leaves other blending.  Clobbers eax, ecx
frag_lop:
  cmp eax, 3
  je .copy
  shl eax, 12
  or eax, 0x800
  mov [r8 + gls.lop], eax
  mov dword [r8 + gls.blend], 0
  ret
.copy:
  mov ecx, [r8 + gls.blend]                       ; (its equation, raster.c's BE_*: MIN 3, MAX 4)
  shr ecx, 8
  and ecx, 7
  cmp ecx, 3
  jae frag_none
  cmp dword [r8 + gls.lop], 0
  jne frag_none
  ret

; frag_none(r8 = the GL state): plain (sub_FFEDDE80)
frag_none:
  mov dword [r8 + gls.blend], 0
  mov dword [r8 + gls.lop], 0
  ret

; frag_blend(r8 = the GL state): glBlendFunc's factors under glBlendEquationEXT's equation, or, that
; LOGIC_OP, glLogicOp's op (COPY: plain, as venice JIT draws GLperf's frag 54 in gt6;
; sub_FFEDDC98).  Clobbers eax, ecx
frag_blend:
  cmp dword [r8 + gls.glleq], 0
  jne .lop
  mov dword [r8 + gls.lop], 0
  mov eax, [r8 + gls.glbf]
  or eax, 0x80000000
  mov [r8 + gls.blend], eax
  ret
.lop:
  call frag_none
  mov eax, [r8 + gls.gllop]
  jmp frag_lop

; u.hi 3C (1 word): polymode (PYM_FILL 1, POINT 2, LINE 3, HOLLOW 4, LINE_FAST 5; GL/glconsts.h): how
; IRIS GL's surfaces draw from the next bgn* on (bgn: hle-irisgl.md "Primitives").  LINE_FAST changes
; nothing: ge.u goes on drawing them as the mode before it did, FILL's after FILL, HOLLOW's after
; HOLLOW, LINE's lines, POINT's points (CONFIRMED by injection into IRIX 5.3's ep4 and 6.2's gt5,
; 2026-12-04).  Other values are kept out (libgl sends only these)
hgl_polymode:
  test edx, edx
  jz .out
  mov eax, [rcx]
  dec eax
  cmp eax, PYM_HOLLOW - 1
  ja .out
  inc eax
  mov r8, [gcur]
  mov [r8 + gls.pmode], eax
.out:
  ret


; ── smooth lines and points (docs/re-raster.md "Antialiasing") ───────────────────────────────────

; u.hi 59 (1 word): linesmooth (SML_OFF 0, SML_ON 1, SML_SMOOTHER 2, SML_END_CORRECT 4, or'd): lines
; drawn smooth while it isn't 0 (rec_flush: kind 5), with SML_ON's box filter only for exactly 1:
; ge.u takes any other value as the smoother, and END_CORRECT changes nothing it sends (CONFIRMED by
; injection: the GEs' tables and edges for 1-7)
SETF hgl_linesmooth, gls.lsm, IS

; u.hi 5A (1 word): pntsmooth (SMP_OFF 0, SMP_ON 1, SMP_SMOOTHER 2): points drawn smooth while it
; isn't 0 (rec_flush: kind 6), SMP_ON's square box filter for exactly 1, the round smoother for
; any other value (ge.u's test, as linesmooth's; CONFIRMED by injection: the tables for 1 and 2)
SETF hgl_pntsmooth, gls.psm, IS

; u.hi 07 (1 word): msshape, IRIS GL's multisampled point shape (libgl gl_multisample_point_shape,
; which sends 0 or 1): points round while it isn't 0 and multisampling is on (rec_flush: kind 12
; with the round point block, rp_block), over smoothing.  The CP broadcasts it (GE_MSPNTSHAPE); a
; new context starts with it off (GE_INIT_CONTEXT clears the context's word, 6.5.22's +0x6D54)
SETF hgl_mspnt, gls.rpts, NZ

; u.hi 5B (1 word): polysmooth (PYSM_OFF 0, PYSM_ON 1, PYSM_SHRINK 2): triangles drawn smooth while it
; isn't 0 (rec_flush: kind 7; gl.vert smooth_tri, gl.frag's count of the RE's 64 samples).  ge.u sends
; the same for PYSM_ON and PYSM_SHRINK (CONFIRMED by injection: docs/re-raster.md "Antialiasing")
SETF hgl_polysmooth, gls.pysm, IS

; u.lo BE (1 word): glEdgeFlag(flag), the flag & 0xFF, sent before the vertex it flags (inside a
; glBegin the CP writes it into the vertex's packet, slot 0x17, and the slot's shadow; outside,
; the shadow alone: cp.u's handlers).  It holds for the vertices after it, through glEnd and the
; next glBegin, on every GE, as GL says (CONFIRMED by injection: probe ef2); FALSE hides
; GL_TRIANGLES' edges under polygon mode LINE (vertex's .tris) and glGet answers it (hgl_glcur).
; A new context starts TRUE (GUESS: the CP's slot isn't the context's; hgl_initctx)
hgl_eflag:
  test edx, edx
  jz .out
  push rbx
  sub rsp, 32
  xor ebx, ebx
  test dword [rcx], 0xFF
  sete bl
  call ogl
  mov r8, [gcur]
  mov [r8 + gls.enof], ebx
  add rsp, 32
  pop rbx
.out:
  ret

; u.lo BF (2 words): glHint(target, mode).  POINT_SMOOTH_HINT (0x0C51) and LINE_SMOOTH_HINT (0x0C52)
; are kept: under NICEST (0x1102) POINT_SMOOTH / LINE_SMOOTH smooth as the smoother, under FASTEST
; and DONT_CARE as SMP_ON / SML_ON (CONFIRMED by injection into bt2: the tables the GEs load);
; POLYGON_SMOOTH_HINT (0x0C53) is kept for glGet and changes nothing (the GEs send the same edges
; under each: CONFIRMED by injection into bt2); PERSPECTIVE_CORRECTION_HINT (0x0C50) and FOG_HINT
; (0x0C54) are kept for glGet too, as ge.u alone keeps them (6.5.22's sub_FFEDF5D8, CONFIRMED)
hgl_glhint:
  cmp edx, 2
  jb .out
  push rbx
  push rsi
  sub rsp, 40
  mov ebx, [rcx + 4]
  mov esi, [rcx]
  lea eax, [rsi - 0x0C50]
  cmp eax, 4
  ja .done
  call ogl
  mov r8, [gcur]
  lea rax, [r8 + gls.hpersp]
  cmp esi, 0x0C50
  je .keep
  lea rax, [r8 + gls.hfog]
  cmp esi, 0x0C54
  je .keep
  sub ebx, 0x1100
  and ebx, 3
  lea rax, [r8 + gls.glpsh]
  cmp esi, 0x0C51
  je .put
  lea rax, [r8 + gls.glpysh]
  cmp esi, 0x0C53
  je .put
  lea rax, [r8 + gls.gllsh]
.put:
  mov [rax], ebx
  call lsm_gl
  jmp .done
.keep:
  mov [rax], ebx
.done:
  add rsp, 40
  pop rsi
  pop rbx
.out:
  ret

; lsm_gl(r8 = the context's state): OpenGL's smoothing as gls.lsm / gls.psm: LINE_SMOOTH /
; POINT_SMOOTH off 0; on, 2 (the smoother) under the hint NICEST, else 1 (SML_ON / SMP_ON).
; Clobbers eax
lsm_gl:
  xor eax, eax
  cmp dword [r8 + gls.glls], 0
  je .l
  mov eax, 1
  cmp dword [r8 + gls.gllsh], 2
  jne .l
  mov eax, 2
.l:
  mov [r8 + gls.lsm], eax
  xor eax, eax
  cmp dword [r8 + gls.glps], 0
  je .p
  mov eax, 1
  cmp dword [r8 + gls.glpsh], 2
  jne .p
  mov eax, 2
.p:
  mov [r8 + gls.psm], eax
  ret

; sm_block(rsi = the record, edi = the word it starts at): the smooth block (gfx.inc DRAW_GL, kinds 5
; and 6): [0] S, the band's or square's half size in pixels, then the coverage table, for the
; context's mode (gls.lsm for lines, gls.psm for points: 1 the box filter, other values the
; smoother) and line width or point size w.  Both tables are ge.u's own (read in 918's ge.u:
; sub_FFED3E38 the sizes' state; sub_FFED4EB8 / sub_FFED4BA0 a line's table and entry, sub_FFED5440 /
; sub_FFED5060 a point's; CONFIRMED: every table 5.3's GEs sent, both modes, sizes 0.5 to 16,
; reproduced to the bit: tools/re/smoothinject.py), with the GE's single and double steps:
;   HW = single(single(w / 2) - 1/2), 0 unless >= 0; S = (w + 1) / 2 for the box filter (under w =
;   1: 1), w / 2 + 1 for the smoother (1.5).
;   A line's, [1..16], entry k (byte k & 3 of word 1 + (k >> 2)) at t = (k + 1/2) / 64 (t single,
;   stepped by 1/64 in double): a = S t, v = a - HW (single); the box filter r = 1 - max(v, 0), the
;   smoother sm_smooth(a, v).
;   A point's, [1..48], its 16 x 16 grid, entry (i, j) at x = (2 i + 1) / 32, y = (2 j + 1) / 32
;   (sm_pt_entry), the entries with j < 8 or i >= 8 (the GE leaves the line table's quarter alone),
;   word 4 j + (i >> 2) at [1 + it] for j < 8, else at [33 + 2 (j - 8) + (i >> 2) - 2], byte i & 3.
;   Each r then through sm_byte: times w when w < 1, trunc(256 r), 255 when more (or negative).
; Clobbers rax, rcx, rdx, r8, r9, xmm0-xmm5
PIPE_STATE hlegl
alignb 8
sm_tmp:     resq 1                                ; (sm_smooth's double kept)
sm_w:       resd 1                                ; sm_block's line width or point size, HW, S,
sm_hw:      resd 1                                ; the mode, a line's t and a point's (x, y): what
sm_s:       resd 1                                ; sm_smooth, sm_byte and sm_pt_entry read
sm_mode:    resd 1
sm_t:       resd 1
sm_x:       resd 1
sm_y:       resd 1
PIPE_STATE_END

sm_block:
  push rbx
  sub rsp, 32
  mov r8, [gcur]
  lea rbx, [rsi + rdi*4]                          ; (the block)
  mov eax, [r8 + gls.lsm]                         ; a line's mode and width, a point's mode and
  mov ecx, [r8 + gls.lw]                          ; size (polygon mode POINT's vertices too)
  cmp dword [rec_prim], 1
  je .ln
  mov eax, [r8 + gls.psm]
  mov ecx, [r8 + gls.psz]
.ln:
  mov [sm_mode], eax
  mov [sm_w], ecx
  vmovss xmm0, [sm_w]
  vcvtss2sd xmm1, xmm1, xmm0                      ; HW: single(single(w x 1/2) - 1/2), 0 unless
  vmulsd xmm2, xmm1, [d_sm]                       ; 0 <= it
  vcvtsd2ss xmm2, xmm2, xmm2
  vcvtss2sd xmm2, xmm2, xmm2
  vsubsd xmm2, xmm2, [d_sm]
  vcvtsd2ss xmm2, xmm2, xmm2
  vxorps xmm3, xmm3, xmm3
  vucomiss xmm2, xmm3
  jae .hw
  vxorps xmm2, xmm2, xmm2
.hw:
  vmovss [sm_hw], xmm2
  vucomisd xmm1, [d_sm + 8]                       ; S: w < 1 (or unordered): 1 (the box), 1.5
  jae .sw
  vmovss xmm3, [f_one]
  cmp dword [sm_mode], 1
  je .s
  vmovss xmm3, [f_sm_1p5]
  jmp .s
.sw:
  vmulsd xmm3, xmm1, [d_sm]                       ; single(w x 1/2 + 1/2), single(w x 1/2 + 1)
  cmp dword [sm_mode], 1
  jne .sw2
  vaddsd xmm3, xmm3, [d_sm]
  jmp .sw3
.sw2:
  vaddsd xmm3, xmm3, [d_sm + 8]
.sw3:
  vcvtsd2ss xmm3, xmm3, xmm3
.s:
  vmovss [sm_s], xmm3
  vmovss [rbx], xmm3                              ; [0] S
  cmp dword [rec_prim], 1
  jne .points
  vmovss xmm0, [f_sm_t0]                          ; a line's 64 entries
  vmovss [sm_t], xmm0
  xor ecx, ecx
.k:
  vmovss xmm0, [sm_s]                             ; a = S t, v = a - HW (single)
  vmulss xmm0, xmm0, [sm_t]
  vsubss xmm1, xmm0, [sm_hw]
  cmp dword [sm_mode], 1
  jne .ksm
  vxorps xmm2, xmm2, xmm2                         ; the box: single(1 - max(v, 0))
  vucomiss xmm1, xmm2
  jae .kon
  vxorps xmm1, xmm1, xmm1
.kon:
  vcvtss2sd xmm1, xmm1, xmm1
  vmovsd xmm2, [d_sm + 8]
  vsubsd xmm2, xmm2, xmm1
  vcvtsd2ss xmm4, xmm2, xmm2
  jmp .kb
.ksm:
  call sm_smooth
.kb:
  call sm_byte
  mov [rbx + 4 + rcx], al                         ; (word 1 + (k >> 2), byte k & 3)
  vmovss xmm0, [sm_t]                             ; t = single(t + 1/64)
  vcvtss2sd xmm0, xmm0, xmm0
  vaddsd xmm0, xmm0, [d_sm + 40]
  vcvtsd2ss xmm0, xmm0, xmm0
  vmovss [sm_t], xmm0
  inc ecx
  cmp ecx, 64
  jb .k
  vpxor xmm0, xmm0, xmm0                          ; (and a point's other 32 words 0, so that a
  vmovdqu [rbx + 17*4], ymm0                      ; record's words come from the state alone:
  vmovdqu [rbx + 25*4], ymm0                      ; getest's comparisons)
  vmovdqu [rbx + 33*4], ymm0
  vmovdqu [rbx + 41*4], ymm0
  jmp .out
.points:                                          ; a point's grid: j the row (y), i the entry (x)
  xor edx, edx
.pj:
  lea eax, [rdx*2 + 1]                            ; y = (2 j + 1) / 32 (the GE's, exactly)
  vcvtsi2ss xmm0, xmm0, eax
  vmulss xmm0, xmm0, [f_sm_32]
  vmovss [sm_y], xmm0
  xor ecx, ecx
.pi:
  cmp edx, 8                                      ; (the line table's quarter: j >= 8, i < 8)
  jb .pdo
  cmp ecx, 8
  jb .pnext
.pdo:
  lea eax, [rcx*2 + 1]                            ; x = (2 i + 1) / 32
  vcvtsi2ss xmm0, xmm0, eax
  vmulss xmm0, xmm0, [f_sm_32]
  vmovss [sm_x], xmm0
  call sm_pt_entry
  mov r8d, ecx                                    ; the word: 4 j + (i >> 2), packed past the line
  shr r8d, 2                                      ; quarter: 32 + 2 (j - 8) + (i >> 2) - 2 for j >= 8
  cmp edx, 8
  jae .phi
  lea r8d, [r8 + rdx*4]
  jmp .pput
.phi:
  lea r8d, [r8 + rdx*2 + 32 - 16 - 2]
.pput:
  mov r9d, ecx
  and r9d, 3
  lea r8, [r8*4 + 4]
  add r8, r9
  mov [rbx + r8], al
.pnext:
  inc ecx
  cmp ecx, 16
  jb .pi
  inc edx
  cmp edx, 16
  jb .pj
.out:
  add rsp, 32
  pop rbx
  ret

; sm_pt_entry() -> eax: a point's entry at (sm_x, sm_y) (sub_FFED5060): ax = S x, ay = S y (single).
; The box (SMP_ON): r = ((1 - ax') - ay') + single(ax' ay'), ax' = 0 if ax < HW else ax - HW (and ay'):
; a square point.  The smoother: d = single(sqrt(single(ax^2 + ay^2))) (the GE's root, frsqr and two
; refinements, gave the rounded root in every table seen), v = d - HW: 0 from 3/2 on, else
; sm_smooth(d, v): a round point.  Then sm_byte.  Clobbers rax, xmm0-xmm5
sm_pt_entry:
  vmovss xmm0, [sm_s]
  vmulss xmm1, xmm0, [sm_y]
  vmulss xmm0, xmm0, [sm_x]
  cmp dword [sm_mode], 1
  jne .round
  vmovss xmm2, [sm_hw]
  vucomiss xmm0, xmm2
  jae .ax
  vxorps xmm0, xmm0, xmm0
  jmp .ay
.ax:
  vsubss xmm0, xmm0, xmm2
.ay:
  vucomiss xmm1, xmm2
  jae .ay2
  vxorps xmm1, xmm1, xmm1
  jmp .box
.ay2:
  vsubss xmm1, xmm1, xmm2
.box:
  vmulss xmm3, xmm0, xmm1
  vcvtss2sd xmm0, xmm0, xmm0
  vcvtss2sd xmm1, xmm1, xmm1
  vcvtss2sd xmm3, xmm3, xmm3
  vmovsd xmm4, [d_sm + 8]
  vsubsd xmm4, xmm4, xmm0
  vsubsd xmm4, xmm4, xmm1
  vaddsd xmm4, xmm4, xmm3
  vcvtsd2ss xmm4, xmm4, xmm4
  jmp sm_byte
.round:
  vmulss xmm0, xmm0, xmm0
  vmulss xmm1, xmm1, xmm1
  vaddss xmm0, xmm0, xmm1
  vsqrtss xmm0, xmm0, xmm0
  vsubss xmm1, xmm0, [sm_hw]
  vcvtss2sd xmm2, xmm1, xmm1
  vucomisd xmm2, [d_sm + 16]                      ; v >= 3/2: 0
  jb .rs
  vxorps xmm4, xmm4, xmm4
  jmp sm_byte
.rs:
  call sm_smooth
  jmp sm_byte

; sm_smooth(xmm0 = a, xmm1 = v = a - HW, singles) -> xmm4 = r (single): the smoother's profile
; (sub_FFED4BA0 / sub_FFED5060): v >= 1/2: u = v - 1/2, r = 1/2 - u ((u / 2 - 1) u^2 + 1); v >= -1/2:
; p = 1/2 - v, q = v + 1/2, r = p + q ((q / 2 - 1) q^2 + 1), or, where p > 2 HW (sizes under 2),
; 1/2 - a - HW ((((3/2 - a) - HW / 2) - a) - HW (((1/4 - a) - HW) - 1)) + q ((q / 2 - 1) q^2 + 1)
; + 2 HW; below: 1.  Clobbers xmm0-xmm5
sm_smooth:
  vcvtss2sd xmm2, xmm1, xmm1                      ; (v)
  vucomisd xmm2, [d_sm]
  jb .lo
  vsubsd xmm2, xmm2, [d_sm]                       ; v >= 1/2: u = single(v - 1/2),
  vcvtsd2ss xmm2, xmm2, xmm2                      ; single(1/2 - u ((u / 2 - 1) single(u u) + 1))
  vmulss xmm3, xmm2, xmm2
  vcvtss2sd xmm3, xmm3, xmm3
  vcvtss2sd xmm2, xmm2, xmm2
  vmulsd xmm5, xmm2, [d_sm]
  vsubsd xmm5, xmm5, [d_sm + 8]
  vmulsd xmm5, xmm5, xmm3
  vaddsd xmm5, xmm5, [d_sm + 8]
  vmulsd xmm5, xmm2, xmm5
  vmovsd xmm4, [d_sm]
  vsubsd xmm4, xmm4, xmm5
  vcvtsd2ss xmm4, xmm4, xmm4
  ret
.lo:
  vucomisd xmm2, [d_sm + 48]                      ; v < -1/2 (or unordered): 1
  jb .one
  vmovsd xmm3, [d_sm]                             ; p = single(1/2 - v), q = single(v + 1/2),
  vsubsd xmm3, xmm3, xmm2                         ; 2 HW = single(HW + HW)
  vcvtsd2ss xmm3, xmm3, xmm3
  vaddsd xmm4, xmm2, [d_sm]
  vcvtsd2ss xmm4, xmm4, xmm4
  vcvtss2sd xmm5, xmm5, dword [sm_hw]
  vaddsd xmm5, xmm5, xmm5
  vcvtsd2ss xmm5, xmm5, xmm5
  vucomiss xmm3, xmm5                             ; p > 2 HW: under 2 pixels
  ja .thin
  vmulss xmm1, xmm4, xmm4                         ; single(p + q ((q / 2 - 1) single(q q) + 1))
  vcvtss2sd xmm1, xmm1, xmm1
  vcvtss2sd xmm4, xmm4, xmm4
  vmulsd xmm2, xmm4, [d_sm]
  vsubsd xmm2, xmm2, [d_sm + 8]
  vmulsd xmm2, xmm2, xmm1
  vaddsd xmm2, xmm2, [d_sm + 8]
  vmulsd xmm2, xmm4, xmm2
  vcvtss2sd xmm3, xmm3, xmm3
  vaddsd xmm3, xmm3, xmm2
  vcvtsd2ss xmm4, xmm3, xmm3
  ret
.thin:
  vcvtss2sd xmm0, xmm0, xmm0                      ; (a)
  vcvtss2sd xmm1, xmm1, dword [sm_hw]             ; (HW)
  vmovsd xmm2, [d_sm + 24]                        ; HW (((1/4 - a) - HW) - 1), kept
  vsubsd xmm2, xmm2, xmm0
  vsubsd xmm2, xmm2, xmm1
  vsubsd xmm2, xmm2, [d_sm + 8]
  vmulsd xmm2, xmm1, xmm2
  vmovsd [sm_tmp], xmm2
  vmulsd xmm2, xmm1, [d_sm]                       ; (((3/2 - a) - HW / 2) - a) - it
  vmovsd xmm3, [d_sm + 16]
  vsubsd xmm3, xmm3, xmm0
  vsubsd xmm3, xmm3, xmm2
  vsubsd xmm3, xmm3, xmm0
  vsubsd xmm3, xmm3, [sm_tmp]
  vmulsd xmm3, xmm1, xmm3                         ; (1/2 - a) - HW (that)
  vmovsd xmm2, [d_sm]
  vsubsd xmm2, xmm2, xmm0
  vsubsd xmm2, xmm2, xmm3
  vmulss xmm1, xmm4, xmm4                         ; + (q ((q / 2 - 1) single(q q) + 1) + 2 HW)
  vcvtss2sd xmm1, xmm1, xmm1
  vcvtss2sd xmm4, xmm4, xmm4
  vmulsd xmm0, xmm4, [d_sm]
  vsubsd xmm0, xmm0, [d_sm + 8]
  vmulsd xmm0, xmm0, xmm1
  vaddsd xmm0, xmm0, [d_sm + 8]
  vmulsd xmm0, xmm4, xmm0
  vcvtss2sd xmm5, xmm5, xmm5
  vaddsd xmm0, xmm0, xmm5
  vaddsd xmm2, xmm2, xmm0
  vcvtsd2ss xmm4, xmm2, xmm2
  ret
.one:
  vmovss xmm4, [f_one]
  ret

; sm_byte(xmm4 = r, single) -> eax: the entry: r times w when w < 1 (single), trunc(256 r), 255
; when more (or negative: unsigned).  Clobbers xmm0, xmm4
sm_byte:
  vmovss xmm0, [sm_w]
  vucomiss xmm0, [f_one]
  jae .full
  vmulss xmm4, xmm0, xmm4
.full:
  vcvtss2sd xmm4, xmm4, xmm4
  vmulsd xmm4, xmm4, [d_sm + 32]
  vcvttsd2si rax, xmm4
  cmp rax, 255
  jbe .b
  mov eax, 255
.b:
  ret

; ── text (hle-irisgl.md "Text and the raster position") ───────────────────────────────────────────

; cur_mvp() -> mvp: the matrix a vertex goes through, P x V (the single matrix mode: V alone).
; Clobbers rax, rcx, rdx, r8, r9, xmm0, xmm1
cur_mvp:
  mov r9, [gcur]
  mov ecx, [r9 + gls.vsp]
  shl ecx, 6
  lea rdx, [r9 + gls.vs + rcx]
  lea rax, [mvp]
  cmp dword [r9 + gls.mmode], 0
  je .single
  mov ecx, [r9 + gls.psp]
  shl ecx, 6
  lea r8, [r9 + gls.ps + rcx]
  COPYD rax, r8, 16
  jmp mulc                                        ; mvp = P x V
.single:
  COPYD rax, rdx, 16
  ret

; u.hi 73 (4 floats): cmov: the character position, (x, y, z, w) through the matrix and the
; viewport as a vertex, snapped to the 1/16-pixel grid as a vertex is (subpixel), the pixel that
; contains it, kept in the window's coordinates.  Outside the clip volume (x, y or z outside
; [-w, w], or w <= 0) the position stays where it was and is invalid: characters aren't drawn and
; u.hi 77 doesn't move it, but u.hi 7F still writes there (hle-irisgl.md "The character position",
; CONFIRMED).  In IRIS GL's select mode the position is a point for the pick test (a hit when it's
; inside the pick volume: pick_rec) and nothing is drawn at it: 6.2 ge.u's GE_CMOV (sub_FFE81D78)
; sends it through the context's point routine (+ 0x32C0) and GE_CHARACTER (sub_FFE81490) draws
; nothing while [0x3310] bit 16 is set, which GE_CMOV sets first and a position inside clears; gt5's
; igl select: cmov2 and charstr("s") under loadname(4) made a hit and drew nothing in venice JIT
; (INFERRED: that the point routine makes the hit and leaves the bit set; GE_PICK's routines weren't
; read)
hgl_cmov:
  push rbx
  sub rsp, 32
  cmp edx, 4
  jb .out
  mov rbx, rcx
  mov r8, [gcur]
  cmp dword [r8 + gls.sel], SEL_IRIS
  jne .render
  mov dword [r8 + gls.rpv], 0
  mov r8d, PR_POINT
  call hgl_bgn
  vmovups xmm0, [rbx]
  vmovups [cv], xmm0
  call vertex
  call hgl_end
  jmp .out
.render:
  call cur_mvp
  vmovups xmm0, [rbx]                             ; clip = mvp (x, y, z, w)
  call xform
  mov r8, [gcur]
  mov dword [r8 + gls.rpv], 0
  vshufps xmm1, xmm0, xmm0, 0xff                  ; w > 0 (and not NaN)
  vxorps xmm2, xmm2, xmm2
  vucomiss xmm1, xmm2
  jbe .out
  vandps xmm2, xmm0, [abs_mask]                   ; |x|, |y|, |z| <= w
  vcmpleps xmm3, xmm2, xmm1
  vmovmskps eax, xmm3
  and eax, 7
  cmp eax, 7
  jne .out
  vshufps xmm2, xmm1, xmm1, 0                     ; x and y: (x / w) vw / 2, in single precision ...
  vdivps xmm2, xmm0, xmm2
  vmovsd xmm3, [r8 + gls.vp + 8]
  vmulps xmm3, xmm3, [f4_half]
  vmulps xmm2, xmm2, xmm3
  vmovsd xmm4, [r8 + gls.vp]                      ; ... and to it the viewport's centre less 1/1024,
  vaddps xmm3, xmm3, xmm4                         ; its distance from the even pixel below it on
  vsubps xmm3, xmm3, [f4_2m10]                    ; top of 12032: the sum has ten bits of fraction
  vmulps xmm5, xmm3, [f4_half]                    ; (hle-irisgl.md "The character position")
  vroundps xmm5, xmm5, 1
  vaddps xmm5, xmm5, xmm5                         ; (xmm5: that pixel)
  vsubps xmm3, xmm3, xmm5
  vaddps xmm3, xmm3, [f4_gebias]
  vaddps xmm2, xmm2, xmm3
  vshufps xmm3, xmm0, xmm0, 0xaa                  ; (z / w: glyph_frag's depth)
  vdivss xmm3, xmm3, xmm1
  vmovss [r8 + gls.rpz], xmm3
  vcvtss2sd xmm3, xmm3, xmm3                      ; (and getcpos's: the viewport's, truncated)
  vcvtss2sd xmm4, xmm4, [r8 + gls.zw5]
  vmulsd xmm3, xmm3, xmm4
  vcvtss2sd xmm4, xmm4, [r8 + gls.zw6]
  vaddsd xmm3, xmm3, xmm4
  vcvttsd2si rax, xmm3
  mov [r8 + gls.rpq + 8], eax
  vandps xmm2, xmm2, [i4_snap16]                  ; the vertex grid: the middle of its sixteenth of
  vorps xmm2, xmm2, [i4_snap32]                   ; a pixel, by the sum's bits
  cmp dword [r8 + gls.snap], 0
  jne .placed
  vandps xmm2, xmm2, [i4_snap1]                   ; subpixel(FALSE): the middle of its pixel, less
  vorps xmm2, xmm2, [i4_snap2]                    ; 1/1024
.placed:
  vsubps xmm2, xmm2, [f4_gebias]                  ; (back in the window)
  vaddps xmm2, xmm2, xmm5
  vmovaps xmm3, xmm2
  vroundps xmm2, xmm2, 1                          ; (floor)
  vsubps xmm3, xmm3, xmm2                         ; (what it leaves: getcpos)
  vmovlps [r8 + gls.rpq], xmm3
  vmaxps xmm2, xmm2, [rp_min]                     ; (within +-2^20: the glyph's sums stay small)
  vminps xmm2, xmm2, [rp_max]
  vcvttps2dq xmm2, xmm2
  vmovd [r8 + gls.rpx], xmm2
  vpextrd [r8 + gls.rpy], xmm2, 1
  mov dword [r8 + gls.rpv], 1
.out:
  add rsp, 32
  pop rbx
  ret

; u.hi 76 (1 word, 0xDEADBEEF): a string begins.  Nothing to do: each character says where it goes
hgl_strbgn:
  ret

; u.hi 77 (2 words): a string ends: the raster position moves by (dx, dy) pixels (libgl's total
; advance: the characters' places were relative to where it began), and is invalid once it is past
; the last column of the clip box (hgl_scrbox), rounded up to an odd one, what its floor left
; counted: the next string draws nothing then (CONFIRMED: GE_ENDSTRING, 6.5.22's sub_FFE81B10, and
; the [0x3284] it compares with, sub_FFEA1278's)
hgl_strend:
  cmp edx, 2
  jb .out
  mov r8, [gcur]
  cmp dword [r8 + gls.rpv], 0                     ; (an invalid position doesn't move)
  je .out
  mov r9, RP_LIM
  mov r10, -RP_LIM
  movsxd rax, dword [r8 + gls.rpx]                ; (64-bit sums, kept within +-2^20)
  movsxd rdx, dword [rcx]
  add rax, rdx
  cmp rax, r9
  cmovg rax, r9
  cmp rax, r10
  cmovl rax, r10
  mov [r8 + gls.rpx], eax
  movsxd rax, dword [r8 + gls.rpy]
  movsxd rdx, dword [rcx + 4]
  add rax, rdx
  cmp rax, r9
  cmovg rax, r9
  cmp rax, r10
  cmovl rax, r10
  mov [r8 + gls.rpy], eax
  call hgl_scrbox                                 ; (r8 kept)
  vcvttss2si eax, [rax + 4]                       ; the last column, on the screen
  add eax, [r8 + gls.wx]
  mov ecx, eax                                    ; (2 x its half, truncated, + 1)
  shr ecx, 31
  add eax, ecx
  or eax, 1
  sub eax, [r8 + gls.wx]
  vcvtsi2ss xmm1, xmm1, eax
  vcvtsi2ss xmm0, xmm0, dword [r8 + gls.rpx]
  vaddss xmm0, xmm0, [r8 + gls.rpq]
  vucomiss xmm0, xmm1
  jbe .out
  mov dword [r8 + gls.rpv], 0
.out:
  ret

; ── OpenGL's raster position and bitmaps (hle-opengl.md "glRasterPos and glBitmap") ───────────────

; u.lo F3 / F5 / F7 (2, 3, 4 floats) and F4 / F6 / F8 (2, 3, 4 integers): glRasterPos: (x, y, z, w),
; z 0 and w 1 when not given, through the matrix and the viewport into the window's coordinates, kept
; as floats (hgl_bitmap rounds them as the GEs do); with the current colour or index as the raster
; colour (unlit: GUESS, text is drawn with lighting off).  Outside the clip volume the position is
; invalid (gls.rpv 0): bitmaps then draw nothing and don't move it
hgl_rp2f:
  mov eax, 2
  xor r8d, r8d
  jmp rasterpos
hgl_rp2i:
  mov eax, 2
  mov r8d, 1
  jmp rasterpos
hgl_rp3f:
  mov eax, 3
  xor r8d, r8d
  jmp rasterpos
hgl_rp3i:
  mov eax, 3
  mov r8d, 1
  jmp rasterpos
hgl_rp4f:
  mov eax, 4
  xor r8d, r8d
  jmp rasterpos
hgl_rp4i:
  mov eax, 4
  mov r8d, 1
rasterpos:                                        ; (rcx: the words, edx: their count, eax: the
  push rbx                                        ; components, r8d: 1 for integers)
  sub rsp, 48
  cmp edx, eax
  jb .out
  xor r9d, r9d                                    ; (0, 0, 0, 1), then the components given
  mov [rsp + 32], r9d
  mov [rsp + 36], r9d
  mov [rsp + 40], r9d
  mov dword [rsp + 44], 0x3f800000
.c:
  mov r10d, [rcx + r9*4]
  test r8d, r8d
  jz .f
  vcvtsi2ss xmm1, xmm1, r10d
  vmovd r10d, xmm1
.f:
  mov [rsp + 32 + r9*4], r10d
  inc r9d
  cmp r9d, eax
  jb .c
  call cur_mvp
  vmovups xmm0, [rsp + 32]                        ; clip = mvp (x, y, z, w)
  call xform
  mov r8, [gcur]
  mov dword [r8 + gls.rpv], 0
  vshufps xmm1, xmm0, xmm0, 0xff                  ; w > 0 (and not NaN)
  vxorps xmm2, xmm2, xmm2
  vucomiss xmm1, xmm2
  jbe .out
  vandps xmm2, xmm0, [abs_mask]                   ; |x|, |y|, |z| <= w
  vcmpleps xmm3, xmm2, xmm1
  vmovmskps eax, xmm3
  and eax, 7
  cmp eax, 7
  jne .out
  vdivss xmm2, xmm0, xmm1                         ; x: vx + (x / w + 1) vw / 2
  vaddss xmm2, xmm2, [f_one]
  vmulss xmm2, xmm2, [r8 + gls.vp + 8]
  vmulss xmm2, xmm2, [f_half]
  vaddss xmm2, xmm2, [r8 + gls.vp]
  vmovss [r8 + gls.rpfx], xmm2
  vshufps xmm3, xmm0, xmm0, 0x55                  ; y the same way
  vdivss xmm3, xmm3, xmm1
  vaddss xmm3, xmm3, [f_one]
  vmulss xmm3, xmm3, [r8 + gls.vp + 12]
  vmulss xmm3, xmm3, [f_half]
  vaddss xmm3, xmm3, [r8 + gls.vp + 4]
  vmovss [r8 + gls.rpfy], xmm3
  vshufps xmm3, xmm0, xmm0, 0xaa                  ; (z / w) / 2 + 1/2, w and the texture coordinate
  vdivss xmm3, xmm3, xmm1                         ; as they came: feedback's vertex for u.lo BC
  vmovss [r8 + gls.rpz], xmm3                     ; (z / w itself: a bitmap's fragments' depth)
  vmulss xmm3, xmm3, [f_half]                     ; (hgl_gldrawother; fb2's BITMAP_TOKEN after
  vaddss xmm3, xmm3, [f_half]                     ; glRasterPos3f(0.5, 0.25, 0.5), the texture
  vmovss [r8 + gls.rpfz], xmm3                    ; coordinate the last glTexCoord's)
  vmovss [r8 + gls.rpfw], xmm1
  vmovups xmm3, [r8 + gls.tc]
  vmovups [r8 + gls.rptc], xmm3
  cmp dword [r8 + gls.rgb], 0                     ; the raster colour in RGB mode, the raster index
  je .rpi                                         ; in colour-index mode, the other as it was: the
  vmovups xmm0, [r8 + gls.col]                    ; index the nearest, a half up, as a vertex's
  vmovups [r8 + gls.rpcol], xmm0                  ; (CONFIRMED by injection: probes gcu1, gcu2's
  jmp .rpv                                        ; glGet, 17.5 -> 18)
.rpi:
  vmovss xmm0, [r8 + gls.cidx]
  vaddss xmm0, xmm0, [f_half]
  vroundss xmm0, xmm0, xmm0, 1
  vmovss [r8 + gls.rpidx], xmm0
.rpv:
  mov dword [r8 + gls.rpv], 1
.out:
  add rsp, 48
  pop rbx
  ret

; u.lo AE (32 words): a tile of glBitmap's bitmap (libGLcore's __glvenRenderBitmap sends u.lo B0,
; then the bitmap in tiles of up to 32 x 28 by sub_DB39C74, then u.lo B1): its width and height,
; its lower left from the raster position (floats: -xorig and -yorig, plus 32 and 28 a tile), then
; 28 rows, bottom first, bit 31 the leftmost pixel (0 past the height).  Drawn as IRIS GL's
; characters are (glyph_draw), in the raster colour (under texturing, fog, blending or a test its
; fragments, at the raster position's depth and texture coordinate: glyph_frag), its lower left at
; floor(position + offset + 3/2048) in x and y: the GEs move a bitmap to the next pixel once the
; window coordinate is within 0.00145 to 0.0015 of it (INFERRED, measured through the JIT: raster
; positions spliced into rec9 at 40 and 100 plus fractions, x and y alike; ge.u's constant or
; arithmetic behind it not found).  So tex_cube's glRasterPos2i(-53, 38) under scale(1/66),
; 12.9999984 in float32, draws its "L" at 14 (with xorig -1), as the GEs do.  A width or height of
; 0 draws nothing (a space)
hgl_bitmap:
  cmp edx, 32
  jb .out
  lea r9, [rcx + 16]
  jmp bm_draw
.out:
  ret

; bm_draw(rcx = a tile's words 0-3, u.lo AE's: width, height, the two offsets; r9 = its 28 rows,
; bottom first, bit 31 the leftmost pixel): drawn as hgl_bitmap says, unless the raster position
; is invalid
bm_draw:
  push rbx
  push rdi
  push r12
  push r13
  sub rsp, 40
  mov rbx, [gcur]
  cmp dword [rbx + gls.rpv], 0
  je .out
  lea rdi, [bm_glyph]                             ; u.hi 75's layout 1: {1, w, h, 0, 0, rows}
  mov dword [rdi], 1
  mov eax, [rcx]
  mov [rdi + 4], eax
  mov eax, [rcx + 4]
  mov [rdi + 8], eax
  xor eax, eax
  mov [rdi + 12], eax
  mov [rdi + 16], eax
  COPYD rdi + 20, r9, 28
  vmovss xmm0, [rbx + gls.rpfx]                   ; the lower left: floor(position + offset)
  vaddss xmm0, xmm0, [rcx + 8]
  vmovss xmm1, [rbx + gls.rpfy]
  vaddss xmm1, xmm1, [rcx + 12]
  vinsertps xmm0, xmm0, xmm1, 0x10
  vaddps xmm0, xmm0, [f4_rpeps]
  vroundps xmm0, xmm0, 1
  vmaxps xmm0, xmm0, [rp_min]                     ; (within +-2^20, NaN to the lower bound)
  vminps xmm0, xmm0, [rp_max]
  vcvttps2dq xmm0, xmm0
  vmovd r12d, xmm0
  vpextrd r13d, xmm0, 1
  mov eax, 1                                      ; (the raster colour)
  call glyph_draw
.out:
  add rsp, 40
  pop r13
  pop r12
  pop rdi
  pop rbx
  ret

; u.lo B1 (2 floats): glBitmap ends: the raster position moves by (xmove, ymove), unless invalid
hgl_bmend:
  cmp edx, 2
  jb .out
  mov r8, [gcur]
  cmp dword [r8 + gls.rpv], 0
  je .out
  vmovss xmm0, [r8 + gls.rpfx]
  vaddss xmm0, xmm0, [rcx]
  vmovss [r8 + gls.rpfx], xmm0
  vmovss xmm0, [r8 + gls.rpfy]
  vaddss xmm0, xmm0, [rcx + 4]
  vmovss [r8 + gls.rpfy], xmm0
.out:
  ret

; u.lo AF (38 or 66 words): glBitmap's tile taken through the CP's swap modes (IRIX 6.2
; libGLcore's __glvenim_ConfigBitmap 0x0DB0F26C and tile sender 0x0DB0F420, which send it for
; GL_UNPACK_LSB_FIRST or a GL_UNPACK_SKIP_PIXELS that isn't a whole word; u.lo AE otherwise):
; words 0-3 as u.lo AE's, then [3][00] (a << 16: the rows' first bit a), [3][0a] (the swap modes
; in SWMODE's layout, bit 21 two words a row), [3][07] (the rows' words: 0x1C, or 0x38 with bit
; 21), 0x02461111, 0x1B, 0, then the 28 rows: a word each, or two (the row's first five bytes;
; gt5's GLperf BitmapTest, a = 16).  Each row as the CPs take it (docs/re-cp.md "u.lo AF's
; two-word rows", INFERRED 2026-12-04; tools/re/repipe/cp.c pbpair): its words through the swap
; modes (bm_swap: 0x111 reverses each byte's bits, GL_UNPACK_LSB_FIRST), and with bit 21 the 32
; bits a into the two; then drawn as u.lo AE's (bm_draw).  Until 2026-12-04 not drawn
hgl_bitmapaf:
  push rbx
  push rsi
  push rdi
  push r12
  sub rsp, 40
  mov rbx, rcx
  mov esi, [rbx + 5*4]                            ; (the swap modes)
  mov eax, 10 + 28
  test esi, 1 << 21
  jz .n
  mov eax, 10 + 56
.n:
  cmp edx, eax
  jb .out
  xor edi, edi                                    ; edi: the row
.row:
  test esi, 1 << 21
  jnz .two
  mov ecx, [rbx + 40 + rdi*4]
  mov edx, esi
  call bm_swap
  jmp .put
.two:
  mov ecx, [rbx + 40 + rdi*8]
  mov edx, esi
  call bm_swap
  mov r12d, eax                                   ; (bits 63:32)
  mov ecx, [rbx + 44 + rdi*8]
  mov edx, esi
  call bm_swap
  mov eax, eax
  shl r12, 32
  or rax, r12
  FIELD ecx, [rbx + 4*4], 16, 31
  shl rax, cl
  shr rax, 32
.put:
  lea rcx, [bm_rows]
  mov [rcx + rdi*4], eax
  inc edi
  cmp edi, 28
  jb .row
  mov rcx, rbx
  lea r9, [bm_rows]
  call bm_draw
.out:
  add rsp, 40
  pop r12
  pop rdi
  pop rsi
  pop rbx
  ret

; u32 bm_swap(ecx = a data word, edx = the swap modes in SWMODE's layout, SWSEL << 8 | SWBYTE << 4
; | SWEN): the word as the CP's swap takes it (tools/re/repipe/cp.c cswap): with SWEN, SWSEL bit 0
; reverses its 32 bits, bit 1 swaps its bytes, bit 2 its halves; then SWBYTE swaps its bytes.
; Clobbers rcx, rdx, r8
bm_swap:
  mov eax, ecx
  test edx, 1
  jz .byte
  test edx, 1 << 8
  jz .nrev
  bswap eax                                       ; (the bits reversed: the bytes swapped, then
  FIELD ecx, eax, 1, 0x55555555                   ; each byte's bits)
  and eax, 0x55555555
  add eax, eax
  or eax, ecx
  FIELD ecx, eax, 2, 0x33333333
  and eax, 0x33333333
  shl eax, 2
  or eax, ecx
  FIELD ecx, eax, 4, 0x0f0f0f0f
  and eax, 0x0f0f0f0f
  shl eax, 4
  or eax, ecx
.nrev:
  test edx, 2 << 8
  jz .nbs
  bswap eax
.nbs:
  test edx, 4 << 8
  jz .byte
  rol eax, 16
.byte:
  test edx, 1 << 4
  jz .out
  bswap eax
.out:
  ret

; u.hi 75 (19 or 33 words): a character of a string (hle-irisgl.md "u.hi 75"): word 0 the layout,
; 1 the width, 2 the height (up to 28), 3 / 4 its lower left from the raster position (signed), then
; the rows, bottom first.  Layout 0 (19 words, widths up to 16): words 5-18, row 2i in bits 31:16 and
; 2i + 1 in 15:0, bit 15 of a half the leftmost pixel.  Layout 1 (33 words, widths 17-32: perfly's
; title's 'o' and 'm'): words 5-32, a row a word, bit 31 the leftmost.  Drawn by glyph_draw, in
; the current colour
hgl_char:
  push rbx
  push rdi
  push r12
  push r13
  sub rsp, 40
  cmp edx, 19
  jb .out
  mov rdi, rcx
  mov rbx, [gcur]
  cmp dword [rbx + gls.rpv], 0
  je .out
  cmp dword [rdi], 1                              ; (layout 1 has 33 words)
  jne .go
  cmp edx, 33
  jb .out
.go:
  mov r12d, [rbx + gls.rpx]                       ; its lower left in the window
  add r12d, [rdi + 3*4]
  mov r13d, [rbx + gls.rpy]
  add r13d, [rdi + 4*4]
  xor eax, eax                                    ; (the current colour)
  call glyph_draw
.out:
  add rsp, 40
  pop r13
  pop r12
  pop rdi
  pop rbx
  ret

; glyph_draw(rdi = a glyph in u.hi 75's layouts, r12d / r13d = its lower left in the window's
; coordinates, eax = its colour: 0 the current colour (IRIS GL's characters), 1 the raster colour
; (OpenGL's bitmaps)): its 1 bits in that colour (as a clear's: RGB rounded, or the index; PUPDRAW
; / OVERDRAW the popup planes), through the screen mask, in the draw buffers: an Edge record with
; the glyph flag, as X's glyphs are (gfx.inc; hlex.asm edge_put).  OpenGL's bitmap under texturing,
; fog, blending, a logic op, a colour mask, or the depth, stencil or alpha test: its fragments
; instead (glyph_frag), as the GEs send it (probe bt1)
glyph_draw:
  mov r8, [gcur]
  test eax, eax                                   ; IRIS GL's character under texturing, fog,
  jnz .bm                                         ; blending or a logic op, or lit (RGB, not the
  cmp dword [r8 + gls.rgb], 0                     ; popup planes): its fragments (glyph_frag)
  je .edge
  cmp dword [r8 + gls.dmode], 0x10                ; (NORMALDRAW)
  jne .edge
  mov ecx, [r8 + gls.ton]
  or ecx, [r8 + gls.fogon]
  or ecx, [r8 + gls.blend]
  or ecx, [r8 + gls.lop]
  jnz glyph_frag
  cmp dword [r8 + gls.lit], 0                     ; lit as a vertex is: lighting on, unless
  je .edge                                        ; lmcolor is COLOR and an RGB colour came after
  cmp dword [r8 + gls.cbit], 0                    ; the last normal (glyph_frag)
  je glyph_frag
  cmp dword [r8 + gls.lmc], 0
  jne glyph_frag
  jmp .edge
.bm:
  mov ecx, [r8 + gls.ton]
  or ecx, [r8 + gls.fogon]
  or ecx, [r8 + gls.blend]
  or ecx, [r8 + gls.lop]
  or ecx, [r8 + gls.cmask]
  or ecx, [r8 + gls.zon]
  or ecx, [r8 + gls.son]
  jnz glyph_frag
  cmp dword [r8 + gls.afunc], 7                   ; (ALWAYS: no alpha test)
  jne glyph_frag
.edge:
  push rbx
  push rsi
  push rdi
  push r12
  push r13
  sub rsp, 48
  mov [rsp + 40], eax
  mov rbx, [gcur]
  mov eax, [rdi + 4]                              ; (the width less 1)
  dec eax
  cmp dword [rdi], 1
  je .wide
  cmp dword [rdi], 0                              ; layout 0: up to 16 wide
  jne .out
  cmp eax, 15
  ja .out
  jmp .high
.wide:
  cmp eax, 31                                     ; layout 1: up to 32 wide
  ja .out
.high:
  mov eax, [rdi + 8]
  dec eax
  cmp eax, 27
  ja .out
  call rec_flush
  mov rsi, [grec_ptr]
  xor eax, eax
  mov ecx, DRAW_WORDS * 4
.z:
  mov [rsi + rcx*4 - 4], eax
  dec ecx
  jnz .z
  mov rsi, [grec_ptr]                             ; (placed's scissor, in the entry after)
  lea rsi, [rsi + 3 * DRAW_WORDS * 4]
  call placed
  mov r9, rsi
  mov rsi, [grec_ptr]
  test eax, eax
  jz .out
  add r12d, [rbx + gls.wx]                        ; r12d = x0, r13d = ys: the bitmap's lower left
  add r13d, [rbx + gls.wy]                        ; on the screen
  mov eax, r12d                                   ; the box: the bitmap's, the scissor's, the screen's
  mov ecx, [r9 + 8*4]
  cmp eax, ecx
  cmovl eax, ecx
  xor ecx, ecx
  cmp eax, ecx
  cmovl eax, ecx
  mov [rsi + 1*4], eax
  mov eax, r13d
  mov ecx, [r9 + 9*4]
  cmp eax, ecx
  cmovl eax, ecx
  xor ecx, ecx
  cmp eax, ecx
  cmovl eax, ecx
  mov [rsi + 2*4], eax
  mov eax, r12d
  add eax, [rdi + 4]
  dec eax
  mov ecx, [r9 + 10*4]
  cmp eax, ecx
  cmovg eax, ecx
  mov ecx, [g_recfg + recfg.xmax]
  cmp eax, ecx
  cmovg eax, ecx
  mov [rsi + 3*4], eax
  cmp eax, [rsi + 1*4]
  jl .out
  mov eax, r13d
  add eax, [rdi + 8]
  dec eax
  mov ecx, [r9 + 11*4]
  cmp eax, ecx
  cmovg eax, ecx
  mov ecx, [g_recfg + recfg.ymax]
  cmp eax, ecx
  cmovg eax, ecx
  mov [rsi + 4*4], eax
  cmp eax, [rsi + 2*4]
  jl .out
  call buffers
  test eax, eax
  js .out
  cmp eax, 3                                      ; (no colour buffer: nothing)
  je .out
  mov [rsi + draw_t.buf], eax
  mov [rsp + 32], edx                             ; (a plane draw mode's a: buffers)
  cmp dword [rsp + 40], 0
  jne .rpc
  call cur_colour
  jmp .popup
.rpc:
  call rp_colour
.popup:
  mov eax, [rsp + 32]
  test eax, eax
  jz .col
  mov [rsi + draw_t.a], eax
.col:
  mov dword [rsi], DRAW_EDGE
  call clipt
  mov [rsi + draw_t.wid], eax
  mov [rsi + 8*4], r13d                           ; ys, x0, n = w - 1, rightwards, upwards, a glyph
  mov [rsi + 9*4], r12d
  mov eax, [rdi + 4]
  dec eax
  mov [rsi + 10*4], eax
  mov dword [rsi + 11*4], 1
  mov dword [rsi + 12*4], 1
  mov dword [rsi + 13*4], 2
  mov eax, r12d                                   ; pixel x0 + j takes bit 31 - j, row ys + k slot k
  neg eax
  and eax, 31
  mov [rsi + 21*4], eax
  mov eax, r13d
  neg eax
  and eax, 31
  mov [rsi + 22*4], eax
  mov ecx, [rdi + 8]                              ; the rows loaded: (1 << h) - 1
  mov eax, 1
  shl eax, cl
  dec eax
  mov [rsi + 23*4], eax
  lea r10, [rsi + DRAW_WORDS*4]                   ; entry 1: E1, E2, E3, E3 + E4 (64-bit) at (x0,
  mov dword [r10 + 1*4], E_HALF                   ; ys), their x steps, their row steps
  mov eax, [rdi + 8]
  imul rax, rax, -E_ONE
  add rax, E_HALF
  mov [r10 + 3*4], eax
  shr rax, 32
  mov [r10 + 4*4], eax
  mov eax, [rdi + 4]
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
  xor ecx, ecx                                    ; the slots: k < h row k (bit 31 the left pixel:
.slot:                                            ; layout 0's half << 16), the rest 0
  xor eax, eax
  cmp ecx, [rdi + 8]
  jae .put
  cmp dword [rdi], 1
  jne .half
  mov eax, [rdi + 20 + rcx*4]                     ; (layout 1: the word as it is)
  jmp .put
.half:
  mov edx, ecx
  shr edx, 1
  mov eax, [rdi + 20 + rdx*4]
  test ecx, 1
  jnz .lo
  shr eax, 16
.lo:
  shl eax, 16
.put:
  cmp ecx, 4                                      ; slots 0-3: the header's [24..27]; 4-6: entry
  jae .s1                                         ; 1's [17..19]; 7-31: entry 2's [1..25]
  mov [rsi + 24*4 + rcx*4], eax
  jmp .snext
.s1:
  cmp ecx, 7
  jae .s2
  mov [r10 + (17 - 4)*4 + rcx*4], eax
  jmp .snext
.s2:
  mov [rsi + 2*DRAW_WORDS*4 + (1 - 7)*4 + rcx*4], eax
.snext:
  inc ecx
  cmp ecx, 32
  jb .slot
  mov rcx, rsi
  mov edx, 3
  call hle_put
.out:
  add rsp, 48
  pop r13
  pop r12
  pop rdi
  pop rsi
  pop rbx
  ret

; rp_texc(rbx = the GL state): gf_v's texture words for the raster position's fragments, a bitmap's
; (glyph_frag) and an OpenGL image's points' (ir_pchk): the raster position's texture coordinate as it
; came; textured, (s', t', r', q') = the texture matrix's, at texel (s' / 4, t' / 4) of level 0: the
; GEs' S = s' 2^12 against W = 2^12, read as S / W / 4 texels (docs/re-raster.md "Texture
; registers"), not scaled by the texture's size as a vertex's are (tc_words), q' not taken; r' / 4 a
; 3D texture's slice (GUESS: R not probed), else 0.  Clobbers rax, xmm0, xmm1
rp_texc:
  vmovups xmm0, [rbx + gls.rptc]
  vmovups [gf_v + 48], xmm0
  cmp dword [rbx + gls.ton], 0
  je .out
  MV 4, xmm0, xmm1, rbx + gls.rptc, rbx + gls.tm
  vinsertps xmm0, xmm0, [f_one], 0x30
  vmulps xmm0, xmm0, [f4_bmtc]
  mov eax, [rbx + gls.treg]
  and eax, 0xf00
  cmp eax, 0x200
  je .b3d
  vinsertps xmm0, xmm0, xmm0, 0x04                ; (r 0: zmask lane 2)
.b3d:
  vmovups [gf_v + 48], xmm0
.out:
  ret

; glyph_frag(rdi = a glyph in u.hi 75's layouts, r12d / r13d = its lower left in the window's
; coordinates): IRIS GL's character as the RE draws it under texturing, fog, blending or a logic op,
; or lit, its fragments a triangle's (docs/re-raster.md "Glyphs", INFERRED from SGI's images of
; newtoy's labels: lit, textured at the texture coordinate the GEs send, S = T = 0, fogged and
; depth-tested at the raster position's depth, blended, under the logic op; raster.c glyph): a point
; record (kind 2, a pixel each, an identity matrix: rec_glyph) with a point at each 1 bit's pixel
; centre, at the raster position's depth, in the current colour and normal, through the context's
; lighting, texture, fragment and fog blocks and its depth test (2026-12-02: SGI's tex_loop_blnd_2
; has labels cut where the cylinder's lines lie in front, and tex_combo_2_afun's are the lit grey,
; not the vertex colours; lights at infinity there, so lit as the normal alone gives).  Lit or not
; as a vertex at the character would be: the GEs take the colour, the normal and the rule (hle-
; irisgl.md "Which vertices are lit") when the character comes, not at cmov (CONFIRMED by injection
; into click6's lit state: a cpack between cmov and the character makes it that colour, unlit; a
; normal there lights it; under LMC_AD a cpack after the normal leaves it lit; dm1's "Please wait..."
; after ant, cpack after ant's normals, is white).  With eax 1, OpenGL's bitmap (glyph_draw): the
; points in the raster colour (or index), unlit (rec_glyph 2), at the raster position's depth, and
; textured at its texture coordinate through the texture matrix, q not taken: the GEs send a
; textured bitmap as a glyph with S = s' 2^12, T = t' 2^12 and W 2^12, no steps, Z the raster
; position's depth (probe bt1, venice JIT's raster words, 2026-12-05: glTexCoord2f(0.5, 0.25) gave
; S 0x800, T 0x400; a glTexCoord after glRasterPos changed nothing; glTexCoord4f(0.5, 0.5, 0, 2) S
; 0x800, W 0x1000; a texture matrix s / 2 + 1/4 on s = 1, 0xC00; each drawn in texel (0, 0)'s
; colour).  Clobbers the volatile registers
glyph_frag:
  mov r11d, eax                                   ; (0: a character, 1: a bitmap)
  mov eax, [rdi + 4]                              ; (glyph_draw's bounds: layout 0 up to 16 wide,
  dec eax                                         ; layout 1 up to 32, 28 rows)
  cmp dword [rdi], 1
  je .wide
  cmp dword [rdi], 0
  jne .bad
  cmp eax, 15
  ja .bad
  jmp .high
.wide:
  cmp eax, 31
  ja .bad
.high:
  mov eax, [rdi + 8]
  dec eax
  cmp eax, 27
  jbe .ok
.bad:
  ret
.ok:
  push rbx
  push rsi
  push r14
  push r15
  sub rsp, 56
  mov [rsp + 48], r11d
  mov rbx, [gcur]
  call rec_flush
  mov dword [rec_prim], 2
  mov dword [rec_clip], 1
  cmp dword [rsp + 48], 0
  jne .bm
  mov dword [rec_glyph], 1
  call curcol                                     ; the point: the colour, the normal, (0, 0, 0, 1)
  vmovups [gf_v + 16], xmm0
  vmovups xmm0, [rbx + gls.nrm]
  vmovups [gf_v + 32], xmm0
  xor eax, eax                                    ; word 11: 1.0 unlit, as `vertex` decides it
  cmp dword [rbx + gls.cbit], 0
  je .lit
  cmp dword [rbx + gls.lmc], 0
  jne .lit
  mov eax, 0x3f800000
.lit:
  mov [gf_v + 44], eax
  vxorps xmm0, xmm0, xmm0
  vmovups [gf_v + 48], xmm0
  mov eax, [f_one]
  mov [gf_v + 60], eax
  mov [gf_v + 12], eax                            ; (w 1, z the raster position's)
  mov eax, [rbx + gls.rpz]
  mov [gf_v + 8], eax
  jmp .rows
.bm:                                              ; a bitmap's point: the raster colour, or index
  mov dword [rec_glyph], 2                        ; (0, 0, 0), unlit (word 11 1.0), no normal
  cmp dword [rbx + gls.rgb], 0
  je .bci
  vmovups xmm0, [rbx + gls.rpcol]
  jmp .bc
.bci:
  vmovss xmm0, [rbx + gls.rpidx]
.bc:
  vmovups [gf_v + 16], xmm0
  vxorps xmm0, xmm0, xmm0
  vmovups [gf_v + 32], xmm0
  mov eax, [f_one]
  mov [gf_v + 44], eax
  mov [gf_v + 12], eax                            ; (w 1, z the raster position's z / w)
  mov eax, [rbx + gls.rpz]
  mov [gf_v + 8], eax
  call rp_texc                                    ; the raster position's texture coordinate
.rows:
  xor r14d, r14d                                  ; r14 = the row k, bottom first
.row:
  cmp r14d, [rdi + 8]
  jae .done
  cmp dword [rdi], 1                              ; the row's bits, bit 31 the left pixel (as
  jne .half                                       ; glyph_draw's slots)
  mov esi, [rdi + 20 + r14*4]
  jmp .bits
.half:
  mov eax, r14d
  shr eax, 1
  mov esi, [rdi + 20 + rax*4]
  test r14d, 1
  jnz .lo
  shr esi, 16
.lo:
  shl esi, 16
.bits:
  vcvtsi2ss xmm0, xmm0, r13d                      ; y: 2 (wy + k + 1/2 - vy) / vh - 1
  vcvtsi2ss xmm1, xmm1, r14d
  vaddss xmm0, xmm0, xmm1
  vaddss xmm0, xmm0, [f_half]
  vsubss xmm0, xmm0, [rbx + gls.vp + 4]
  vaddss xmm0, xmm0, xmm0
  vdivss xmm0, xmm0, [rbx + gls.vp + 12]
  vsubss xmm0, xmm0, [f_one]
  vmovss [gf_v + 4], xmm0
  xor r15d, r15d                                  ; r15 = the column j
.col:
  cmp r15d, [rdi + 4]
  jae .rnext
  mov eax, 0x80000000
  mov ecx, r15d
  shr eax, cl
  test esi, eax
  jz .cnext
  lea eax, [r12 + r15]                            ; x: 2 (wx + j + 1/2 - vx) / vw - 1
  vcvtsi2ss xmm0, xmm0, eax
  vaddss xmm0, xmm0, [f_half]
  vsubss xmm0, xmm0, [rbx + gls.vp]
  vaddss xmm0, xmm0, xmm0
  vdivss xmm0, xmm0, [rbx + gls.vp + 8]
  vsubss xmm0, xmm0, [f_one]
  vmovss [gf_v], xmm0
  lea rcx, [gf_v]
  xor edx, edx
  call put_vertex
.cnext:
  inc r15d
  jmp .col
.rnext:
  inc r14d
  jmp .row
.done:
  call rec_flush
  mov dword [rec_glyph], 0
  mov dword [rec_clip], 0
  add rsp, 56
  pop r15
  pop r14
  pop rsi
  pop rbx
  ret

; ── move, draw and the current graphics position (hle-irisgl.md "u.hi 13-1E") ───────────────────
; The position is kept per context in clip coordinates (gls.gpos, transformed as a vertex when it
; arrives: a matrix change after a move doesn't shift the line's start), with the colour it had
; (gls.gcol) and the object point (gls.gobj, for the relative polygon forms).  A draw is a
; bgnline segment from it to its point: one line record in clip coordinates, an identity matrix
; (rec_clip), drawn at once.  Point vertices move it too; other vertices and cmov don't.

; gp_arg(u32 *words rcx, ints edx) -> xmm0 = (x, y, z, 1): a move / draw command's 3 words, floats
; or integers (libgl's ints; shorts come sign-extended).  Clobbers xmm0
gp_arg:
  test edx, edx
  jnz .i
  vmovsd xmm0, [rcx]
  vinsertps xmm0, xmm0, [rcx + 8], 0x20
  jmp .w
.i:
  vmovsd xmm0, [rcx]
  vpinsrd xmm0, xmm0, [rcx + 8], 2
  vcvtdq2ps xmm0, xmm0
.w:
  vinsertps xmm0, xmm0, [f_one], 0x30
  ret

; xform(xmm0 = v) -> xmm0 = mvp v (cur_mvp made mvp).  Clobbers xmm1, xmm2
xform:
  vshufps xmm1, xmm0, xmm0, 0x00
  vmulps xmm1, xmm1, [mvp]
  vshufps xmm2, xmm0, xmm0, 0x55
  vmulps xmm2, xmm2, [mvp + 16]
  vaddps xmm1, xmm1, xmm2
  vshufps xmm2, xmm0, xmm0, 0xaa
  vmulps xmm2, xmm2, [mvp + 32]
  vaddps xmm1, xmm1, xmm2
  vshufps xmm2, xmm0, xmm0, 0xff
  vmulps xmm2, xmm2, [mvp + 48]
  vaddps xmm0, xmm1, xmm2
  ret

; curcol() -> xmm0: the current colour as a vertex takes it (RGB, or the index in lane 0)
curcol:
  mov rax, [gcur]
  cmp dword [rax + gls.rgb], 0
  je .ci
  vmovups xmm0, [rax + gls.col]
  ret
.ci:
  vmovss xmm0, [rax + gls.cidx]
  ret

; gp_move(xmm0 = an object point (x, y, z, 1)): the position there, with the current colour
gp_move:
  push rbx
  sub rsp, 48
  vmovups [rsp + 32], xmm0
  mov rbx, [gcur]
  vmovups [rbx + gls.gobj], xmm0
  call cur_mvp
  vmovups xmm0, [rsp + 32]
  call xform
  vmovups [rbx + gls.gpos], xmm0
  call curcol
  vmovups [rbx + gls.gcol], xmm0
  add rsp, 48
  pop rbx
  ret

; gp_line(xmm0 = the end, clip coordinates): a segment from the position (its colour; flat: the
; end's) to xmm0 (the current colour), a line record of its own with an identity matrix; then
; the position is the end
gp_line:
  push rbx
  sub rsp, 48
  vmovups [rsp + 32], xmm0
  mov rbx, [gcur]
  call rec_flush
  mov dword [rec_prim], 1
  mov dword [rec_clip], 1
  call curcol
  vmovups [gp_v1 + 16], xmm0
  vmovups xmm1, [rsp + 32]
  vmovups [gp_v1], xmm1
  vmovups xmm1, [rbx + gls.gpos]
  vmovups [gp_v0], xmm1
  vmovups xmm1, [rbx + gls.gcol]
  cmp dword [rbx + gls.shade], 0
  jne .g
  cmp dword [rbx + gls.fb], 0                     ; (feedback mode: each end its own)
  jne .g
  vmovaps xmm1, xmm0                              ; (flat: the draw's colour)
.g:
  vmovups [gp_v0 + 16], xmm1
  lea rcx, [gp_v0]
  xor edx, edx
  call put_vertex
  lea rcx, [gp_v1]
  xor edx, edx
  call put_vertex
  mov dword [rbx + gls.lsn], 0                    ; (its stipple: every draw from 0, ls_seg; the
  lea rcx, [gp_v0]                                ; GEs' StippleInit 0x0FF or 0xFFF by whether
  lea rdx, [gp_v1]                                ; its first pixel is drawn: hle-irisgl.md
  call ls_seg                                     ; "u.hi 13-1E")
  call rec_flush
  mov dword [rec_clip], 0
  vmovups xmm0, [rsp + 32]
  vmovups [rbx + gls.gpos], xmm0
  vmovups xmm0, [gp_v1 + 16]
  vmovups [rbx + gls.gcol], xmm0
  add rsp, 48
  pop rbx
  ret

; gp_draw(xmm0 = an object point): a segment to it
gp_draw:
  push rbx
  sub rsp, 48
  vmovups [rsp + 32], xmm0
  mov rbx, [gcur]
  vmovups [rbx + gls.gobj], xmm0
  call cur_mvp
  vmovups xmm0, [rsp + 32]
  call xform
  add rsp, 48
  pop rbx
  jmp gp_line

; gp_rel(xmm0 = (dx, dy, dz, -)) -> xmm0 = the position plus the delta through the matrix as a
; direction (rmv / rdr: under a translate sent after the move, a delta isn't moved: INFERRED);
; the object point moves by it too
gp_rel:
  push rbx
  sub rsp, 48
  mov rbx, [gcur]
  vxorps xmm1, xmm1, xmm1
  vblendps xmm0, xmm0, xmm1, 1000b                ; (w 0)
  vmovups [rsp + 32], xmm0
  vaddps xmm1, xmm0, [rbx + gls.gobj]
  vmovups [rbx + gls.gobj], xmm1
  call cur_mvp
  vmovups xmm0, [rsp + 32]
  call xform
  vaddps xmm0, xmm0, [rbx + gls.gpos]
  add rsp, 48
  pop rbx
  ret

gp_rmove:
  push rbx
  sub rsp, 32
  call gp_rel
  mov rbx, [gcur]
  vmovups [rbx + gls.gpos], xmm0
  call curcol
  vmovups [rbx + gls.gcol], xmm0
  add rsp, 32
  pop rbx
  ret

gp_rdraw:
  sub rsp, 40
  call gp_rel
  add rsp, 40
  jmp gp_line

; gp_pvert(xmm0 = an object point): a vertex of the polygon pmv began, the position moved there
gp_pvert:
  sub rsp, 56
  vmovups [rsp + 32], xmm0
  vmovups [cv], xmm0
  call vertex
  vmovups xmm0, [rsp + 32]
  add rsp, 56
  jmp gp_move

; gp_pmove(xmm0 = an object point): pmv: a filled polygon begins (as bgnpolygon), at the point
gp_pmove:
  sub rsp, 56
  vmovups [rsp + 32], xmm0
  mov r8d, PR_POLYGON
  call hgl_bgn
  mov rax, [gcur]                                 ; its outline: every edge (hgl_pclos)
  mov [ol_ctx], rax
  mov dword [ol_n], 0
  vmovups xmm0, [rsp + 32]
  add rsp, 56
  jmp gp_pvert

; the relative polygon forms: the object point plus the delta (GUESS: rpmv / rpdr weren't tried)
gp_rpmove:
  mov rax, [gcur]
  vxorps xmm1, xmm1, xmm1
  vblendps xmm0, xmm0, xmm1, 1000b
  vaddps xmm0, xmm0, [rax + gls.gobj]
  jmp gp_pmove
gp_rpdraw:
  mov rax, [gcur]
  vxorps xmm1, xmm1, xmm1
  vblendps xmm0, xmm0, xmm1, 1000b
  vaddps xmm0, xmm0, [rax + gls.gobj]
  jmp gp_pvert

; the commands: u.hi 13 / 14 move, 15 / 16 draw, 17 / 18 rmv, 19 / 1A rdr, 1B / 1C pmv, 1D / 1E
; rpmv; u.lo 4E / 4F pdr, 50 / 51 rpdr: 3 words each, floats / integers.  pclos is u.lo 52 while
; glcompat's GLC_OLDPOLYGON is on (its default: hgl_pclos, the outline too), else u.lo 08 (END)
%macro MVCMD 3
%1:
  cmp edx, 3
  jb .out
  mov edx, %2
  call gp_arg
  jmp %3
.out:
  ret
%endmacro
MVCMD hgl_movef, 0, gp_move
MVCMD hgl_movei, 1, gp_move
MVCMD hgl_drawf, 0, gp_draw
MVCMD hgl_drawi, 1, gp_draw
MVCMD hgl_rmvf, 0, gp_rmove
MVCMD hgl_rmvi, 1, gp_rmove
MVCMD hgl_rdrf, 0, gp_rdraw
MVCMD hgl_rdri, 1, gp_rdraw
MVCMD hgl_pmvf, 0, gp_pmove
MVCMD hgl_pmvi, 1, gp_pmove
MVCMD hgl_rpmvf, 0, gp_rpmove
MVCMD hgl_rpmvi, 1, gp_rpmove
MVCMD hgl_pdrf, 0, gp_pvert
MVCMD hgl_pdri, 1, gp_pvert
MVCMD hgl_rpdrf, 0, gp_rpdraw
MVCMD hgl_rpdri, 1, gp_rpdraw

; u.hi 1F (1 word, n): curveit, for crv, crvn, rcrv and rcrvn: n segments of a curve from the
; graphics position by forward differences.  libgl sends each curve segment as a push (u.lo 8E),
; the forward-difference matrix as a multmatrix (u.lo 6C), a move to (0, 0, 0) (u.hi 13), u.hi 1F
; and a pop (u.lo 8F).  ge.u's GE_CURVEIT (6.2's 0xFFEA8038) takes n from slot 1, slot 0 being 1 on
; the GE that draws and 0 on the others, which only step their matrix (CONFIRMED: getest's steps on
; gt5's igl curves, n 16, 8 and 12).  While n > 0 (signed) it adds the composite matrix's rows in
; place in single precision, row 3 += row 2, row 2 += row 1, row 1 += row 0, and the new row 3, the
; image of (0, 0, 0, 1), is the next vertex in clip coordinates, with the colour the move's vertex
; had (ctx+0xB10, the whole vertex GE_MOVE keeps); the vertices from the graphics position on go
; out as a line strip in batches of 12 (each batch from the last one's last vertex), and the
; graphics position becomes the last vertex (CONFIRMED from ge.u's code).  Here P x V is stepped in
; a copy (the GEs' composite stays stepped until libgl's pop restores it; a curveit sent without
; the pop isn't modelled) and the segments go out as a draw's (gp_line): a line record in clip
; coordinates.  The stipple counts from 0 at the curve's start and on along it (GUESS: whether the
; GEs restart it at each batch of 12 wasn't tried)
hgl_curveit:
  test edx, edx
  jz .ret
  push rbx
  push rsi
  sub rsp, 40
  mov esi, [rcx]
  test esi, esi
  jle .out
  mov rbx, [gcur]
  call cur_mvp
  COPYD crv_m, mvp, 16
  call rec_flush
  mov dword [rec_prim], 1
  mov dword [rec_clip], 1
  mov dword [rbx + gls.lsn], 0
  vmovups xmm0, [rbx + gls.gpos]                  ; (the first segment from the position)
  vmovups [gp_v1], xmm0
  vmovups xmm0, [rbx + gls.gcol]                  ; (every vertex the move's colour)
  vmovups [gp_v0 + 16], xmm0
  vmovups [gp_v1 + 16], xmm0
.seg:
  vmovups xmm0, [gp_v1]
  vmovups [gp_v0], xmm0
  vmovaps xmm0, [crv_m + 32]                      ; row 3 += row 2, row 2 += row 1, row 1 += row 0
  vaddps xmm1, xmm0, [crv_m + 48]                 ; (each lane as ge.u's column)
  vmovaps [crv_m + 48], xmm1
  vmovaps xmm2, [crv_m + 16]
  vaddps xmm0, xmm0, xmm2
  vmovaps [crv_m + 32], xmm0
  vaddps xmm2, xmm2, [crv_m]
  vmovaps [crv_m + 16], xmm2
  vmovups [gp_v1], xmm1
  lea rcx, [gp_v0]
  xor edx, edx
  call put_vertex
  lea rcx, [gp_v1]
  xor edx, edx
  call put_vertex
  lea rcx, [gp_v0]
  lea rdx, [gp_v1]
  call ls_seg
  dec esi
  jnz .seg
  call rec_flush
  mov dword [rec_clip], 0
  vmovups xmm0, [gp_v1]
  vmovups [rbx + gls.gpos], xmm0
.out:
  add rsp, 40
  pop rsi
  pop rbx
.ret:
  ret

; ── texgen (hle-irisgl.md "u.hi 69, 6A") ──────────────────────────────────────────────────────

; u.hi 69 (2 words): texgen on / off: coord (TX_S 0, T 1, R 2, Q 3), 1 on, 0 off.  The latest
; definition (u.hi 6A) applies; with none, nothing changes (mode 0: the GE starts with no mode,
; GUESS)
hgl_tgon:
  cmp edx, 2
  jb .out
  mov eax, [rcx]
  cmp eax, 3
  ja .out
  mov r8, [gcur]
  cmp dword [rcx + 4], 0
  je .off
  bts dword [r8 + gls.tgon], eax
  ret
.off:
  btr dword [r8 + gls.tgon], eax
.out:
  ret

; u.hi 6A (6 words): texgen's definition: coord, mode (TG_CONTOUR 2, TG_LINEAR 3, TG_SPHEREMAP 4),
; the plane p0-p3 (floats).  LINEAR keeps the plane against the object vertex, as the object plane;
; CONTOUR against the eye vertex, as the eye plane, taken back through the modelview current now
; (tg_eye); SPHEREMAP keeps no plane.  Each mode writes its own plane, as GE_TEXGEN_DEF does (ge.u
; sub_FFEB0460: the object planes at the context's 0x00 + 16 c, the eye planes at 0x40 + 16 c, read
; 2026-12-03), so OpenGL's glTexGen finds them (hgl_gltexgen).  Other modes or coords: nothing
; (libgl sends none)
hgl_tgdef:
  cmp edx, 6
  jb .out
  mov eax, [rcx]
  cmp eax, 3
  ja .out
  mov edx, [rcx + 4]
  cmp edx, 2
  jb .out
  cmp edx, 4
  ja .out
  mov r8, [gcur]
  mov [r8 + gls.tgmode + rax*4], edx
  shl eax, 4
  cmp edx, 3
  je .obj
  cmp edx, 2
  jne .out                                        ; (SPHEREMAP: no plane)
  lea rdx, [rcx + 8]                              ; CONTOUR: the eye plane
  lea rcx, [r8 + gls.tgplane + rax]
  jmp tg_eye
.obj:
  vmovups xmm0, [rcx + 8]                         ; LINEAR: the object plane as it is
  vmovups [r8 + gls.tgobj + rax], xmm0
.out:
  ret

; tg_eye(rcx = where, rdx = a plane p0-p3, floats): an eye plane as the GEs keep it, from the
; modelview current now.  GL's EYE_LINEAR is p' = p M^-1; ge.u's (OpenGL's EYE_PLANE in
; GE_OPENGL_TEXGEN, sub_FFEB0C48, and IRIS GL's TG_CONTOUR in GE_TEXGEN, sub_FFEB0460: read
; 2026-12-03) takes sub_FFEA5748's matrix, the modelview's cofactors C (2 x 2 minors, Laplace) with
; the determinant's sign (negated when det < 0, the sign bit) and nothing divided, and
; sub_FFEA5420's p' j = sum i p i C ij: |det M| (p M^-1), the plane |det M| times GL's (CONFIRMED by
; injection: a plane given under scale 2 x 2 drew GL's s and t times 4 in venice JIT).  Here with
; A the modelview as stored (row i its [4 i .. 4 i + 3]: eye = v A), U the adjugate's entries
; unsigned (adj ji = (-1)^(i + j) U ji, U ji = the minor), so p' j = sign(det) (-1)^j sum i U ji
; (-1)^i p i.  Clobbers rax, rcx, rdx, r8-r11, xmm0-xmm5
;
; It is done four lanes at a time, a lane an i, on vectors v: 0-3 are A's columns, the rows 1 0 3 2
; in the lanes, 4-7 the columns' rows 2 2 0 0, 8-11 their rows 3 3 1 1; 12-17 the minors k (columns
; 01 02 03 12 13 23, two rows by two: of rows 2 and 3 in lanes 0 and 1, of rows 0 and 1 in the
; others).  tg_rows has the twelve rows, four a kind of column (times 4), then for each k the four v
; of its v v - v v, then for each j the six of U j = v v - v v + v v (times 2: tg_mul's index)
tg_rows:     db 4, 0, 12, 8,  8, 8, 0, 0,  12, 12, 4, 4
             db 8, 18, 16, 10,  8, 20, 16, 12,  8, 22, 16, 14,  10, 20, 18, 12,  10, 22, 18, 14,  12, 22, 20, 14
             db 2, 34, 4, 32, 6, 30,  0, 34, 4, 28, 6, 26,  0, 32, 2, 28, 6, 24,  0, 30, 2, 26, 4, 24
tg_eye:
  push rbx
  push rsi
  sub rsp, 18 * 16 + 8                            ; (v 0-17)
  mov rbx, rcx
  vmovups xmm2, [rdx]
  vxorps xmm2, xmm2, [tg_alt]                     ; (p0, -p1, p2, -p3)
  call vtop
  mov r9, rax
  lea rsi, [tg_rows]
  mov r10, rsp
  xor ecx, ecx
.rows:                                            ; v 0-11: a row's four go to a lane of four vectors
  lodsb
  movzx eax, al
  mov edx, ecx
  and edx, 12
  lea edx, [rdx + rdx*2]
  add edx, ecx
.column:
  mov r8d, [r9 + rax*4]
  mov [r10 + rdx*4], r8d
  inc eax
  add edx, 4
  test al, 3
  jnz .column
  inc ecx
  cmp ecx, 12
  jb .rows
  shl ecx, 4                                      ; v 12-17: the minors
  xor eax, eax
.minor:
  call tg_two
  vmovaps [r10 + rcx], xmm0
  add ecx, 16
  cmp ecx, 18 * 16
  jb .minor
  xor ecx, ecx
  vpcmpeqd xmm5, xmm5, xmm5
  vpslld xmm5, xmm5, 31                           ; the sign bits
  vmovaps xmm3, xmm5                              ; det = a00 U00 - a01 U10 + a02 U20 - a03 U30 (row 0's
  vxorps xmm4, xmm4, xmm4                         ; cofactors, as ge.u sums them), from -0 on; (-1)^j
.sum:
  call tg_two                                     ; U j
  call tg_mul
  vaddps xmm0, xmm0, xmm1
  vdpps xmm1, xmm0, xmm2, 0xf1                    ; adj p
  vxorps xmm1, xmm1, xmm4
  vmovss [rbx + rcx*4], xmm1
  vmulss xmm0, xmm0, [r9 + rcx*4]
  vxorps xmm0, xmm0, xmm4
  vaddss xmm3, xmm3, xmm0
  vxorps xmm4, xmm4, xmm5
  inc ecx
  cmp ecx, 4
  jb .sum
  vandps xmm3, xmm3, xmm5                         ; det's sign
  vbroadcastss xmm3, xmm3
  vxorps xmm3, xmm3, [rbx]
  vmovups [rbx], xmm3
  add rsp, 18 * 16 + 8
  pop rsi
  pop rbx
  ret

; (tg_eye's) tg_two -> xmm0 = v v - v v, tg_mul -> xmm1 = v v: the next of tg_rows, at rsi (rax is
; below 256), of the vectors at r10.  Clobber rax; tg_two xmm1
tg_two:
  call tg_mul
  vmovaps xmm0, xmm1
  call tg_mul
  vsubps xmm0, xmm0, xmm1
  ret
tg_mul:
  lodsb
  vmovaps xmm1, [r10 + rax*8]
  lodsb
  vmulps xmm1, xmm1, [r10 + rax*8]
  ret

; u.lo AB (6 words) / AC (3 words): glTexGenfv / glTexGenf (the d and i forms too: libGLcore sends
; floats, glTexGeniv's integers converted as they are): coord (S 0x2000 .. Q 0x2003), pname, the
; values.  GE_OPENGL_TEXGEN (ge.u sub_FFEB0C48, read 2026-12-03) works on IRIS GL's texgen state
; (hgl_tgdef): TEXTURE_GEN_MODE 0x2500 takes the coordinate's routine from a table (0xFFF16610) by
; the mode, the same routines IRIS GL's modes take: EYE_LINEAR 0x2400 CONTOUR's, OBJECT_LINEAR
; 0x2401 LINEAR's, SPHERE_MAP 0x2402 SPHEREMAP's (R and Q have none: GL_INVALID_ENUM); OBJECT_PLANE
; 0x2501 is kept as given, EYE_PLANE 0x2502 through the modelview's inverse now (tg_eye), each in
; its own place.  The mode comes as a float, truncated here (the GEs convert it, then index the
; table with it unchecked, and libGLcore's glTexGenfv doesn't check it either: a mode outside the
; three changes nothing here, GL's INVALID_ENUM).  The GEs' errors: INVALID_ENUM (0x500) for a
; coordinate, pname or mode they reject (kept as u.lo AD's, hgl_glerrrec)
hgl_gltexgen:
  cmp edx, 3
  jb .out
  push rbx
  push rsi
  sub rsp, 40
  mov rsi, rcx
  mov ebx, edx                                    ; (the words: 6 for u.lo AB)
  call ogl
  mov r8, [gcur]
  mov eax, [rsi]
  sub eax, 0x2000
  cmp eax, 4
  jae .enum
  mov ecx, [rsi + 4]
  cmp ecx, 0x2500
  je .mode
  cmp ebx, 6                                      ; (the planes: u.lo AB's)
  jb .enum
  shl eax, 4
  cmp ecx, 0x2501
  je .obj
  cmp ecx, 0x2502
  jne .enum
  lea rcx, [r8 + gls.tgplane + rax]               ; EYE_PLANE
  lea rdx, [rsi + 8]
  call tg_eye
  jmp .done
.obj:
  vmovups xmm0, [rsi + 8]                         ; OBJECT_PLANE
  vmovups [r8 + gls.tgobj + rax], xmm0
  jmp .done
.mode:
  vcvttss2si ecx, [rsi + 8]
  sub ecx, 0x2400
  cmp ecx, 3
  jae .enum
  cmp ecx, 2                                      ; SPHERE_MAP: S and T only
  jne .m
  cmp eax, 2
  jae .enum
.m:
  add ecx, 2                                      ; (CONTOUR 2, LINEAR 3, SPHEREMAP 4)
  mov [r8 + gls.tgmode + rax*4], ecx
  jmp .done
.enum:
  cmp dword [r8 + gls.glerr], 0
  jne .done
  mov dword [r8 + gls.glerr], 0x500
.done:
  add rsp, 40
  pop rsi
  pop rbx
.out:
  ret

; tgen(rbx = the state): tg_c's (s, t, r, q) with texgen's coordinates (on, with a mode) in place
; of t2f's: LINEAR the plane . the object vertex (cv), CONTOUR the plane . the eye vertex (the
; modelview's cv), SPHEREMAP (s and t) OpenGL's sphere map with a local viewer: u = the eye
; vertex normalised, n = the eye normal as lighting's (N n: IRIS GL's over N's uniform scale, or
; renormalised when N isn't one; OpenGL's as it is; both renormalised under nmode / GL_NORMALIZE),
; r = u - 2 n (n . u), m = 2 sqrt(rx^2 + ry^2 + (rz + 1)^2), s = rx / m + 1/2, t = ry / m + 1/2.
; Clobbers rax, rcx, rdx, r8, xmm0-xmm5
tgen:
  sub rsp, 40
  call vtop                                       ; the eye vertex: tg_e
  MV 4, xmm0, xmm1, cv, rax
  vmovups [tg_e], xmm0
  mov dword [tg_sph], 0
  xor r8d, r8d                                    ; the coordinate
.c:
  bt dword [rbx + gls.tgon], r8d
  jnc .next
  mov eax, [rbx + gls.tgmode + r8*4]
  mov ecx, r8d
  shl ecx, 4
  lea rdx, [rbx + gls.tgplane + rcx]
  cmp eax, 3
  je .linear
  cmp eax, 2
  je .contour
  cmp eax, 4
  jne .next
  cmp r8d, 1                                      ; SPHEREMAP: s and t
  ja .next
  call .sphere
  lea rax, [tg_sph + 4]
  vmovss xmm0, [rax + r8*4]
  jmp .put
.linear:
  vmovups xmm0, [rbx + gls.tgobj + rcx]           ; (the object plane)
  vdpps xmm0, xmm0, [cv], 0xf1
  jmp .put
.contour:
  vmovups xmm0, [rdx]
  vdpps xmm0, xmm0, [tg_e], 0xf1
.put:
  lea rax, [tg_c]
  vmovss [rax + r8*4], xmm0
.next:
  inc r8d
  cmp r8d, 4
  jb .c
  add rsp, 40
  ret
.sphere:                                          ; (once a vertex: tg_sph = 1, s, t)
  cmp dword [tg_sph], 0
  jne .sdone
  mov dword [tg_sph], 1
  call ntop                                       ; n = N n
  mov rdx, rax
  call n_uni
  mov [tg_nr], eax
  vmovss [tg_ns], xmm0
  mov rax, rdx
  MV 3, xmm3, xmm1, cv + 32, rax                  ; xmm3 = n (lane 3: 0)
  vxorps xmm5, xmm5, xmm5
  cmp dword [rbx + gls.nmode], 0                  ; the eye normal as lighting's (light_block):
  jne .snorm                                      ; nmode / GL_NORMALIZE renormalise it; OpenGL's
  cmp dword [rbx + gls.ogl], 0                    ; as it is; IRIS GL's over N's uniform scale,
  jne .sn                                         ; or renormalised when N isn't one (igl's
  cmp dword [tg_nr], 0                            ; texgen test, gt5: its dome under scale(0.9,
  jne .snorm                                      ; 0.45, 1.0); INFERRED: one eye normal for both)
  vbroadcastss xmm1, [tg_ns]
  vdivps xmm3, xmm3, xmm1
  jmp .sn
.snorm:
  vdpps xmm1, xmm3, xmm3, 01110001b
  vsqrtss xmm1, xmm1, xmm1
  vucomiss xmm1, xmm5
  jbe .sn
  vbroadcastss xmm1, xmm1
  vdivps xmm3, xmm3, xmm1
.sn:
  vmovups xmm4, [tg_e]
  vblendps xmm4, xmm4, xmm5, 1000b                ; the eye vertex, w 0
  vdpps xmm1, xmm4, xmm4, 01110001b
  vsqrtss xmm1, xmm1, xmm1
  vucomiss xmm1, xmm5
  jbe .su
  vbroadcastss xmm1, xmm1
  vdivps xmm4, xmm4, xmm1                         ; u
.su:
  vdpps xmm1, xmm3, xmm4, 01110001b               ; n . u
  vaddss xmm1, xmm1, xmm1
  vbroadcastss xmm1, xmm1
  vmulps xmm1, xmm1, xmm3
  vsubps xmm4, xmm4, xmm1                         ; r
  vmovss xmm2, [f_one]
  vshufps xmm1, xmm4, xmm4, 0xaa
  vaddss xmm1, xmm1, xmm2                         ; rz + 1
  vinsertps xmm2, xmm4, xmm1, 0x28                ; (rx, ry, rz + 1, 0)
  vdpps xmm2, xmm2, xmm2, 01110001b
  vsqrtss xmm2, xmm2, xmm2
  vaddss xmm2, xmm2, xmm2                         ; m
  vucomiss xmm2, xmm5
  jbe .sz
  vbroadcastss xmm2, xmm2
  vdivps xmm4, xmm4, xmm2
.sz:
  vbroadcastss xmm1, [f_half]
  vaddps xmm4, xmm4, xmm1
  vmovss [tg_sph + 4], xmm4                       ; s
  vextractps [tg_sph + 8], xmm4, 1                ; t
.sdone:
  ret

; n_uni(rax = N's three columns) -> eax = 0 when N is a uniform scale of a rotation (its columns
; orthogonal and of one length, within 1e-3 |a|^2: light_block's test), xmm0 = that scale; else
; eax = 1 (renormalise).  Clobbers xmm0-xmm2, xmm4, xmm5
n_uni:
  vmovups xmm0, [rax]
  vdpps xmm5, xmm0, xmm0, 01110001b               ; |a|^2
  vmulss xmm4, xmm5, [f_eps]
  vmovups xmm1, [rax + 16]
  vdpps xmm2, xmm1, xmm1, 01110001b               ; |b|^2 - |a|^2
  vsubss xmm2, xmm2, xmm5
  vandps xmm2, xmm2, [abs_mask]
  vucomiss xmm2, xmm4
  ja .no
  vdpps xmm2, xmm0, xmm1, 01110001b               ; a.b
  vandps xmm2, xmm2, [abs_mask]
  vucomiss xmm2, xmm4
  ja .no
  vmovups xmm1, [rax + 32]
  vdpps xmm2, xmm1, xmm1, 01110001b               ; |c|^2 - |a|^2
  vsubss xmm2, xmm2, xmm5
  vandps xmm2, xmm2, [abs_mask]
  vucomiss xmm2, xmm4
  ja .no
  vdpps xmm2, xmm0, xmm1, 01110001b               ; a.c
  vandps xmm2, xmm2, [abs_mask]
  vucomiss xmm2, xmm4
  ja .no
  vmovups xmm0, [rax + 16]
  vdpps xmm2, xmm0, xmm1, 01110001b               ; b.c
  vandps xmm2, xmm2, [abs_mask]
  vucomiss xmm2, xmm4
  ja .no
  vucomiss xmm5, [f_tiny]
  jbe .no
  vsqrtss xmm0, xmm5, xmm5
  xor eax, eax
  ret
.no:
  mov eax, 1
  ret

; ── pixel rows: writeRGB / writepixels, lrectwrite (hle-irisgl.md "u.hi 7F", "u.hi 8B") ─────────

; img_row(): one row of pixels as an Image record (as X's PutImage makes them, hlex.asm), from the
; ir_ variables: ir_x0 the screen column of the row's pixel 0, ir_y its row, ir_xa .. ir_xb the
; pixels drawn (inside the screen mask and the screen: ir_common, ir_rowok), ir_src / ir_nw the
; row's words and how many there are, ir_bit pixel 0's first bit and ir_bpp its bits (pixel i the
; ir_bpp bits from bit ir_bit + i ir_bpp, bit 0 a word's bit 31, up to 64, format 8's 96 or 128; the
; bits past ir_nw are 0; each word's four bytes reversed first while ir_swap, as the CP's swap mode
; 0x201 does), ir_fmt 0 a 32-bit 0xAABBGGRR pixel (each byte << 4 into R, G, B, A), 1 an index (its
; low 12 bits in every field), 2 either API's colours by the CP's order word ir_ord (hgl_lrect: R,
; G, B and A the unpacker's slots 0-3, slot j from 4 x nibble 4 + j bits after the pixel's first by
; the code in nibble j, each slot >> 4: docs/re-cp.md "The unpacker"), 3 0 in every field (OpenGL's
; indexes in RGBA mode), 4 the record's two words already (u.hi 8A's: af_row; ir_src two words a
; pixel, ir_nw the pixels, ir_bpp, ir_bit and ir_swap unused), 5 and 6 PM_EXPAND's (a 1 bit
; ir_c1, a 0 bit ir_c0, as format 0's value (5) or 1's index (6): hgl_lrect), 7 1's index
; through OpenGL's index shift, offset and I_TO_I map (it_index: hgl_lrect), or 8 IRIS GL's 32-bit
; components, 3 or 4 of them, R first in memory or last (ir_ord 1), each its top 12 bits (no swap);
; ir_kind the record's [5] (0 values, 1 indexes, 3 stencil indexes), ir_planes its [4], ir_buf and
; ir_wid its draw buffers and clip test.  Zoomed (lr_zoom, af_zoom), ir_rows is the rows from ir_y
; up each pixel fills (the record's [20]: 0 is 1) and ir_map the source pixel of each column drawn
; (column xa + j's in its [j], -1 the record words ir_xw: oz_zoom's; 0: pixel xa + j - x0).
; Clobbers the volatile registers
img_row:
  push rbx
  push rsi
  push rdi
  push r12
  push r13
  sub rsp, 32
  mov r12d, [ir_xb]                               ; k: the pixels
  sub r12d, [ir_xa]
  jl .out
  inc r12d
  mov rsi, [grec_ptr]                             ; the record (img_hdr: its 1 + ceil(k / 13)
  cmp dword [ir_pts], 0                           ; entries; points: grec holds their record)
  je .zbuf
  mov rsi, [irec_ptr]
.zbuf:
  mov rcx, rsi
  mov edx, [ir_xa]
  mov r8d, [ir_y]
  mov r9d, r12d
  call img_hdr
  mov ebx, eax
  mov eax, [ir_planes]
  mov [rsi + IMG_A*4], eax
  mov eax, [ir_kind]
  mov [rsi + IMG_KIND*4], eax
  mov eax, [ir_buf]
  mov [rsi + draw_t.buf], eax
  mov eax, [ir_wid]
  mov [rsi + draw_t.wid], eax
  mov eax, [ir_rows]                              ; the rows (lr_zoom's), 1 when none
  test eax, eax
  jz .rows
  mov [rsi + IMG_ROWS*4], eax
.rows:
  call ir_frag                                    ; [11], [12], [18], [19], [22..26]
  mov rdi, [ir_src]
  xor r13d, r13d                                  ; j: the record's pixel
.pix:
  mov rax, [ir_map]                               ; its source pixel: the map's (lr_zoom), else
  test rax, rax                                   ; xa + j - x0
  jz .nomap
  mov eax, [rax + r13*4]
  cmp eax, -1                                     ; (-1: the record words ir_xw, oz_zoom's)
  jne .bit
  mov eax, [ir_xw]
  mov r8d, [ir_xw + 4]
  jmp .store
.nomap:
  mov eax, [ir_xa]
  add eax, r13d
  sub eax, [ir_x0]
.bit:
  cmp dword [ir_fmt], 4                           ; 4: its record words (af_row's), 0 past the row
  jne .bits
  xor r8d, r8d
  cmp eax, [ir_nw]
  jae .pz
  mov r8d, [rdi + rax*8 + 4]
  mov eax, [rdi + rax*8]
  jmp .store
.pz:
  xor eax, eax
  jmp .store
.bits:
  imul eax, [ir_bpp]                              ; its bit: ir_bit + that bpp
  add eax, [ir_bit]
  mov ecx, eax
  and ecx, 31                                     ; c: the bit in its word
  shr eax, 5
  cmp dword [ir_bpp], 64                          ; (format 8's)
  ja .ints
  xor edx, edx
  cmp eax, [ir_nw]
  jae .val
  mov edx, [rdi + rax*4]                          ; a 64-bit window from its word, shifted c up,
  xor r8d, r8d                                    ; the third word's top c bits below (a 64-bit
  xor r9d, r9d                                    ; pixel from past a word's bit 31)
  inc eax
  cmp eax, [ir_nw]
  jae .win
  mov r8d, [rdi + rax*4]
  inc eax
  cmp eax, [ir_nw]
  jae .win
  mov r9d, [rdi + rax*4]
.win:
  cmp dword [ir_swap], 0                          ; GL_UNPACK_SWAP_BYTES: each word's four bytes
  je .wsw                                         ; reversed, as the CP's 0x201 (SGI's ide
  bswap edx                                       ; table), whatever the type
  bswap r8d
  bswap r9d
.wsw:
  shl rdx, 32
  or rdx, r8
  shl rdx, cl
  neg ecx
  add ecx, 32                                     ; (32 - c: 32 when c is 0, so none)
  shr r9, cl
  or rdx, r9
  mov ecx, 64
  sub ecx, [ir_bpp]
  shr rdx, cl                                     ; the pixel
.val:
  cmp dword [ir_fmt], 7                           ; 7: an OpenGL index through the GEs' index
  jne .nitx                                       ; stages (it_index)
  call it_index
  jmp .idx
.nitx:
  cmp dword [ir_fmt], 5                           ; 5, 6: PM_EXPAND's 1-bit pixel picks PM_C1 (1)
  jb .vf                                          ; or PM_C0 (0): an ABGR value (5) or an index
  test edx, edx                                   ; (6)
  mov edx, [ir_c0]
  cmovnz edx, [ir_c1]
  cmp dword [ir_fmt], 6
  je .idx
  jmp .abgr
.vf:
  cmp dword [ir_fmt], 1
  je .idx
  cmp dword [ir_fmt], 3                           ; 3: 0 in every field
  je .blk
  cmp dword [ir_fmt], 2                           ; 2: by the order word
  je .ord
.abgr:
  IMG_ABGR eax, r8d, edx, r9d                     ; each channel << 4 (gfx.inc)
  jmp .store
.idx:
  IMG_IDX eax, r8d, edx                           ; the index in every field
  jmp .store
.ord:
  mov ecx, 64                                     ; 2: the pixel from its first bit, as in memory;
  sub ecx, [ir_bpp]                               ; r9 = A B G R, 12 bits each, made from A down:
  shl rdx, cl                                     ; slot j's bits, then its code's value >> 4, as
  mov r10d, [ir_ord]                              ; venice JIT draws them (each slot >> 4: gt3's
  xor r9d, r9d                                    ; drawushort, 2026-12-03)
  mov r11d, 3
.ordk:
  lea ecx, [r11*4 + 16]
  FIELD eax, r10d, cl, 15
  lea ecx, [rax*4]
  mov rax, rdx
  shl rax, cl                                     ; the slot's bits at the top
  lea ecx, [r11*4]
  FIELD r8d, r10d, cl, 15                         ; the code
  cmp r8d, 6
  je .o8
  test r8d, r8d
  jz .o16
  cmp r8d, 1
  je .oix
  cmp r8d, 2
  je .o1
  cmp r8d, 4
  je .one
  xor eax, eax                                    ; 3, and the codes not seen: none
  jmp .of
.one:
  mov eax, 0xfff                                  ; 4: one (0xffff)
  jmp .of
.o1:
  shr rax, 63                                     ; 2: a bit (v << 4)
  jmp .of
.oix:
  shr rax, 56                                     ; 1: 8 bits (v << 4)
  jmp .of
.o8:
  shr rax, 56                                     ; 6: a byte (b << 8)
  shl eax, 4
  jmp .of
.o16:
  shr rax, 52                                     ; 0: 16 bits
.of:
  shl r9, 12
  or r9, rax
  dec r11d
  jns .ordk
.fields:
  mov eax, r9d                                    ; lo = R | G << 12 | B << 24, hi = B >> 8 | A << 4
  shr r9, 32
  mov r8d, r9d
  jmp .store
.ints:                                            ; 8: 32-bit components: r9 as .ord's, from R's
  mov r11d, [ir_bpp]                              ; last in memory down: from the pixel's first
  shr r11d, 5                                     ; word (R last) up, or from its last word down
  mov r10d, 1
  cmp dword [ir_ord], 0
  jne .ifirst
  lea eax, [rax + r11 - 1]
  mov r10d, -1
.ifirst:
  xor r9d, r9d
.icomp:
  xor edx, edx
  cmp eax, [ir_nw]
  jae .iput
  mov edx, [rdi + rax*4]
  lea r8d, [rax + 1]                              ; (c isn't 0 after a PM_OFFSET alone)
  cmp r8d, [ir_nw]
  jae .ilast
  mov r8d, [rdi + r8*4]
  shld edx, r8d, cl
  jmp .iput
.ilast:
  shl edx, cl
.iput:
  shr edx, 20
  shl r9, 12
  or r9, rdx
  add eax, r10d
  dec r11d
  jnz .icomp
  jmp .fields
.blk:
  xor eax, eax
  xor r8d, r8d
.store:
  mov r9d, eax
  mov eax, r13d                                   ; entry 1 + j / 13, words 1 + 2 (j % 13), 2 + ...
  xor edx, edx
  mov ecx, IMG_PER
  div ecx
  lea ecx, [rax + 1]
  imul ecx, ecx, DRAW_WORDS
  lea ecx, [rcx + rdx*2 + 1]
  mov [rsi + rcx*4], r9d
  movzx r8d, r8w
  mov [rsi + rcx*4 + 4], r8d
  inc r13d
  cmp r13d, r12d
  jb .pix
  mov rcx, rsi
  mov edx, ebx
  cmp dword [ir_pts], 0
  jne .pts
  call hle_put
  jmp .out
.pts:
  call ir_points
.out:
  add rsp, 32
  pop r13
  pop r12
  pop rdi
  pop rsi
  pop rbx
  ret

; ir_frag(rsi = img_row's record): the fragment operations its pixels go through, as both raster
; models take them at an XY_Image (gfx.inc DRAW_IMAGE; raster.asm img_state, raster.c img_put;
; docs/re-raster.md "Images' fragment operations": INFERRED from what the GEs send for every image
; and copy of either API, IRIS GL's lrectwrite, rectwrite, writeRGB, writepixels and rectcopy, and
; OpenGL's glDrawPixels and glCopyPixels): [11] / [12] the stencil test in frag_block's encoding
; (never the depth test: an image has no depth), [18]'s logic op (in a plane draw mode on the
; planes' value, since 2026-12-06), and, not into the planes, [22..24] blending (RGB), [25..26] the
; colour mask (RGB's, or a colour index's mask, M = ~imaskn),
; and [19] = 3 when an RGB mask leaves no channel (the stencil's ops alone, as a triangle's).  Not
; a stencil image's.  Clobbers rax, rcx, rdx, r8, r9
ir_frag:
  cmp dword [ir_kind], IMAGE_STENCIL
  je .out
  mov rdx, [gcur]
  xor eax, eax                                    ; the stencil test
  xor r8d, r8d
  cmp dword [rdx + gls.son], 0
  je .st
  mov r9d, [rdx + gls.sword]
  mov eax, r9d                                    ; (func 2:0 -> 10:8; fail, zfail, zpass 11:3
  and eax, 7                                      ; -> 19:11; the write mask 27:20; on: 5)
  shl eax, 8
  FIELD ecx, r9d, 3, 0x1ff
  shl ecx, 11
  or eax, ecx
  mov ecx, [rdx + gls.swm]
  movzx ecx, cl
  shl ecx, 20
  or eax, ecx
  or eax, 32
  mov r8d, r9d                                    ; (the ref and mask)
  and r8d, 0xffff0000
.st:
  mov [rsi + 11*4], eax
  mov [rsi + 12*4], r8d
  mov eax, [rdx + gls.lop]                        ; the logic op (a plane draw mode's on the
  or [rsi + 18*4], eax                            ; planes' value: raster.comp plane_put)
  mov eax, [ir_planes]                            ; (a plane draw mode's planes: the stencil and
  and eax, 15                                     ; the logic op alone)
  cmp eax, 2
  je .out
  cmp dword [rdx + gls.rgb], 0
  je .ci
  mov eax, [rdx + gls.blend]
  mov [rsi + 22*4], eax
  mov eax, [rdx + gls.bcol]
  mov [rsi + 23*4], eax
  mov eax, [rdx + gls.bcol + 4]
  mov [rsi + 24*4], eax
  mov eax, [rdx + gls.cmask]
  mov ecx, [rdx + gls.cmask + 4]
  mov [rsi + 25*4], eax
  mov [rsi + 26*4], ecx
  cmp eax, 0x80000000
  jne .out
  test ecx, ecx
  jnz .out
  mov dword [rsi + 19*4], 3
  ret
.ci:
  mov eax, [rdx + gls.imaskn]
  test eax, eax
  jz .out
  xor eax, 0xfff
  or eax, 0x80000000
  mov [rsi + 25*4], eax
.out:
  ret

; ir_pchk(): before an OpenGL image's rows (hgl_lrect, hgl_lrectf: ir_kind set), whether the GEs
; draw it as one-pixel points through the whole fragment stage instead of XY_Image spans: under
; the alpha test, the depth test, fog or the GEs' own TEXTURE_1D / 2D flags (gls.gtex, u.lo 98
; 0x0DE0 / 0x0DE1), which an XY_Image doesn't carry (docs/re-raster.md "Images' fragment
; operations", CONFIRMED by injection into gt3 and GLQuake's qt3; IRIS GL's lrectwrite goes as
; spans under all of them, an OpenGL copy too).  A bound texture alone (gls.ton, u.lo 6D) leaves
; the spans: libGLcore never sends the flags, so GLQuake's images under its texture are spans
; (probe dp2).  If so, ir_pts = 1 and the points' record begun, as af_dpts' and glyph_frag's for a
; bitmap: kind 2, a pixel each, an identity matrix (rec_glyph 2), unlit, at the raster position's
; depth, textured at its texture coordinate as a bitmap is (rp_texc: the GEs send the points' S,
; T, U and W planes, steps 0, under a bound texture, CONFIRMED by injection into qt3 under the
; alpha test; their values not compared).  Not a stencil image's.  Clobbers the volatile registers
ir_pchk:
  mov dword [ir_pts], 0
  mov rax, [gcur]
  cmp dword [rax + gls.ogl], 0
  je .out
  cmp dword [ir_kind], IMAGE_STENCIL
  je .out
  cmp dword [rax + gls.afunc], 7                  ; (ALWAYS: no alpha test)
  jne .pts
  mov ecx, [rax + gls.zon]
  or ecx, [rax + gls.fogon]
  or ecx, [rax + gls.gtex]
  jz .out
.pts:
  push rbx
  sub rsp, 32
  mov rbx, rax
  call rec_flush
  mov dword [rec_prim], 2
  mov dword [rec_clip], 1
  mov dword [rec_glyph], 2
  vxorps xmm0, xmm0, xmm0                         ; no normal, unlit (word 11 1.0), w 1, z the
  vmovups [gf_v + 32], xmm0                       ; raster position's z / w
  mov eax, [f_one]
  mov [gf_v + 44], eax
  mov [gf_v + 12], eax
  mov eax, [rbx + gls.rpz]
  mov [gf_v + 8], eax
  call rp_texc
  mov dword [ir_pts], 1
  add rsp, 32
  pop rbx
.out:
  ret

; ir_pdone(): after an OpenGL image's rows, ir_pchk's points drawn (rec_flush) and the mode ended
ir_pdone:
  cmp dword [ir_pts], 0
  je .out
  mov dword [ir_pts], 0
  sub rsp, 40
  call rec_flush
  add rsp, 40
  mov dword [rec_glyph], 0
  mov dword [rec_clip], 0
.out:
  ret

; ir_points(rcx = img_row's record, of values or indexes): its pixels as points into ir_pchk's
; record, one at each screen pixel the record fills (its columns x0 .. x1, its rows from y: [20]),
; at the pixel's centre, in the pixel's colour, each 12-bit field / 4095 (GUESS: the GEs' own
; conversion for the points not read; a byte's field b << 4 comes out up to 15/4095 below b / 255),
; or its index (field 0).  Clobbers the volatile registers
ir_points:
  push rbx
  push rsi
  push rdi
  push r12
  push r13
  push r14
  push r15
  sub rsp, 48
  mov rsi, rcx
  mov rbx, [gcur]
  mov r12d, [rsi + 7*4]                           ; n
  mov eax, [rsi + 20*4]                           ; the rows: from y up, or down when negative
  mov ecx, 1
  test eax, eax
  cmovz eax, ecx
  mov ecx, [rsi + 2*4]
  test eax, eax
  jg .up
  lea edx, [rcx + rax + 1]
  mov [rsp + 32], edx
  mov [rsp + 36], ecx
  jmp .rows
.up:
  mov [rsp + 32], ecx
  lea edx, [rcx + rax - 1]
  mov [rsp + 36], edx
.rows:
  xor r13d, r13d                                  ; j: the pixel
.pix:
  cmp r13d, r12d
  jae .out
  mov eax, r13d                                   ; its words: entry 1 + j / 13, words
  xor edx, edx                                    ; 1 + 2 (j % 13), 2 + ...
  mov ecx, 13
  div ecx
  lea ecx, [rax + 1]
  imul ecx, ecx, DRAW_WORDS
  lea ecx, [rcx + rdx*2 + 1]
  mov r8d, [rsi + rcx*4]
  mov r9d, [rsi + rcx*4 + 4]
  mov eax, r8d                                    ; field 0
  and eax, 0xfff
  vcvtsi2ss xmm0, xmm0, eax
  cmp dword [rsi + 5*4], 1                        ; an index: field 0 alone
  jne .rgb
  vinsertps xmm0, xmm0, xmm0, 0x0e
  jmp .col
.rgb:
  FIELD eax, r8d, 12, 0xfff                       ; fields 1, 2, 3: G, B, A
  vcvtsi2ss xmm1, xmm1, eax
  vinsertps xmm0, xmm0, xmm1, 0x10
  mov eax, r8d
  shr eax, 24
  mov ecx, r9d
  shl ecx, 8
  or eax, ecx
  and eax, 0xfff
  vcvtsi2ss xmm1, xmm1, eax
  vinsertps xmm0, xmm0, xmm1, 0x20
  FIELD eax, r9d, 4, 0xfff
  vcvtsi2ss xmm1, xmm1, eax
  vinsertps xmm0, xmm0, xmm1, 0x30
  vdivps xmm0, xmm0, [f4_4095]
.col:
  vmovups [gf_v + 16], xmm0
  mov eax, [rsi + 1*4]                            ; x: 2 (sx - wx + 1/2 - vx) / vw - 1
  add eax, r13d
  sub eax, [rbx + gls.wx]
  vcvtsi2ss xmm0, xmm0, eax
  vaddss xmm0, xmm0, [f_half]
  vsubss xmm0, xmm0, [rbx + gls.vp]
  vaddss xmm0, xmm0, xmm0
  vdivss xmm0, xmm0, [rbx + gls.vp + 8]
  vsubss xmm0, xmm0, [f_one]
  vmovss [gf_v], xmm0
  mov r14d, [rsp + 32]
.prow:
  mov eax, r14d                                   ; y the same way
  sub eax, [rbx + gls.wy]
  vcvtsi2ss xmm0, xmm0, eax
  vaddss xmm0, xmm0, [f_half]
  vsubss xmm0, xmm0, [rbx + gls.vp + 4]
  vaddss xmm0, xmm0, xmm0
  vdivss xmm0, xmm0, [rbx + gls.vp + 12]
  vsubss xmm0, xmm0, [f_one]
  vmovss [gf_v + 4], xmm0
  lea rcx, [gf_v]
  xor edx, edx
  call put_vertex
  inc r14d
  cmp r14d, [rsp + 36]
  jle .prow
  inc r13d
  jmp .pix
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

; it_index(edx = an OpenGL colour-index image's pixel) -> edx = its index, through the GEs' index
; stages as ge.u builds them for u.hi 8B in an OpenGL context (sub_FFEB0BC8 -> sub_FFEB4F88 and
; sub_FFEB9E68; the stages CONFIRMED from ge.u's code): the index in 12.4 fixed point (the CP's
; field: its low 12 bits, << 4); under INDEX_SHIFT or INDEX_OFFSET ((v & 0xFFF0) >> -shift,
; sub_FFEB44F8, which a shift of 0 takes too, or << shift, sub_FFEB4588; + the offset << 4, 32-bit
; adds); then under MAP_COLOR the I_TO_I map's word at (v >> 4) & (size - 1) (sub_FFEB9610 ->
; sub_FFEB9178; the map's words come as libGLcore makes them, round(index) << 4, sub_DB33D88),
; ge.u's static table's 0s while the maps are the defaults and 0 past the table (af_row's rules);
; the record's index (v >> 4) & 0xFFF, the fraction dropped and the rest wrapped, and the shift
; and offset before the map, GL's order (INFERRED: venice JIT, SGI's ge.u, draws probe ix1's 16
; images so, pixel for pixel: shifts of 1, 3, 5, 31, -1, -4, -20, offsets of -8 and 4000, the
; map under shift -4 and offset 1, map entries of -1 and past 12 bits).  Clobbers rax, rcx, r8, r9
it_index:
  mov r8, [gcur]
  and edx, 0xfff
  shl edx, 4
  mov ecx, [r8 + gls.ishift]
  mov eax, [r8 + gls.ioff]
  mov r9d, ecx
  or r9d, eax
  jz .map
  test ecx, ecx
  jg .left
  neg ecx                                         ; (a logical shift: v & 0xFFF0 >= 0)
  shr edx, cl
  jmp .add
.left:
  shl edx, cl
.add:
  add edx, eax
.map:
  cmp dword [r8 + gls.ptmap], 0
  je .out
  xor eax, eax
  cmp dword [r8 + gls.pmz], 0                     ; (the defaults: the static table's 0s)
  jne .mv
  mov r9d, edx
  shr r9d, 4
  mov ecx, [r8 + gls.pmsz]
  dec ecx
  and r9d, ecx
  add r9d, [r8 + gls.pmoff]
  cmp r9d, PM_WORDS
  jae .mv
  call pm_table                                   ; (rax; clobbers rcx, rdx)
  mov eax, [rax + r9*4]
.mv:
  mov edx, eax
.out:
  shr edx, 4
  and edx, 0xfff
  ret

; ir_common(x0 ecx, n edx) -> eax = 1 when a row of n pixels from screen column x0 has some inside
; the screen mask (placed into pl_tmp) and the screen: ir_x0, ir_xa, ir_xb and the record's
; ir_buf, ir_wid and ir_planes (a plane draw mode's a, buffers; else from ir_kind: an index
; record's 1; a stencil record's the stencil's write mask, whatever the colour buffers)
; set; 0 for none, a draw mode not kept, or no colour buffer.  The rows are ir_rowok's.  Clobbers
; the volatile registers
ir_common:
  push rbx
  push rsi
  sub rsp, 40
  mov [ir_x0], ecx
  mov ebx, edx
  lea rsi, [pl_tmp]
  call placed
  test eax, eax
  jz .none
  mov eax, [ir_x0]                                ; columns xa .. xb
  lea edx, [rax + rbx - 1]
  COLCLIP eax, edx, ecx
  mov [ir_xa], eax
  mov [ir_xb], edx
  cmp edx, eax
  jl .none
  cmp dword [ir_kind], IMAGE_STENCIL              ; stencil indexes: no colour buffer, [4] the
  je .stn                                         ; stencil's write mask
  call buffers
  test eax, eax
  js .none
  cmp eax, 3                                      ; no colour buffer: the stencil's ops alone
  jne .buf                                        ; while its test is on (ir_frag), else nothing
  cmp dword [r8 + gls.son], 0
  je .none
.buf:
  mov [ir_buf], eax
  mov eax, edx                                    ; [4]: a plane draw mode's a (buffers), else an
  test eax, eax                                   ; index record's 1, an RGB one's 0
  jnz .pl
  cmp dword [ir_kind], 0
  je .pl
  mov eax, 1
  jmp .pl
.stn:
  mov dword [ir_buf], 3
  mov rax, [gcur]
  mov eax, [rax + gls.swm]
.pl:
  mov [ir_planes], eax
  call clipt
  mov [ir_wid], eax
  mov eax, 1
  jmp .out
.none:
  xor eax, eax
.out:
  add rsp, 40
  pop rsi
  pop rbx
  ret

; ir_rowok(y ecx) -> eax = 1 when row y is inside the screen mask (pl_tmp, from ir_common) and the
; screen
ir_rowok:
  xor eax, eax
  cmp ecx, [pl_tmp + 9*4]
  jl .out
  cmp ecx, [pl_tmp + 11*4]
  jg .out
  cmp ecx, 0
  jl .out
  cmp ecx, [g_recfg + recfg.ymax]
  jg .out
  mov eax, 1
.out:
  ret

; u.hi 7F (W_TAG: 8 + word 6 words): writeRGB / writepixels: word 0 n, 1 bits to skip (writepixels
; from an odd halfword), 2 bits a pixel (0x20 writeRGB, 0x10 writepixels), 6 the data words, then
; the data: writeRGB a word a pixel (b << 16 | g << 8 | r), writepixels two 16-bit indexes a word
; (the first in bits 31:16).  n pixels from the character position (valid or not), left to right,
; through the screen mask and the screen, then the position moves n right: an Image record, each
; byte << 4 for writeRGB (kind 0), the index for writepixels (kind 1 in colour-index mode, the
; index in every field in RGB mode: as the GEs send it).  Not zoomed or shifted (CONFIRMED by
; injection); its pixels go through the image's fragment operations (ir_frag: the GEs leave the
; blend program, logic op, masks and stencil test loaded for it, docs/re-raster.md "Images' fragment
; operations")
hgl_wpix:
  push rbx
  push rdi
  push r12
  push r13
  sub rsp, 40
  cmp edx, 8
  jb .out
  mov rdi, rcx                                    ; the words
  lea eax, [rdx - 8]
  mov [ir_nw], eax                                ; (the data's)
  mov r12d, [rdi]                                 ; n
  test r12d, r12d
  jle .out
  cmp r12d, 1 << 16
  ja .out
  call rec_flush
  mov rbx, [gcur]
  mov eax, [rbx + gls.wy]                         ; the row and x0: the character position's
  add eax, [rbx + gls.rpy]
  mov [ir_y], eax
  mov r13d, [rbx + gls.wx]
  add r13d, [rbx + gls.rpx]
  movsxd rax, dword [rbx + gls.rpx]               ; (it moves n, kept within +-RP_LIM)
  movsxd rcx, r12d
  add rax, rcx
  mov ecx, RP_LIM
  cmp rax, rcx
  cmovg eax, ecx
  mov [rbx + gls.rpx], eax
  lea rax, [rdi + 8*4]                            ; the data: writeRGB's 32-bit pixels, writepixels'
  mov [ir_src], rax                               ; 16-bit indexes from word 1's bit (an index
  xor eax, eax                                    ; record in colour-index mode, in RGB mode the
  xor ecx, ecx                                    ; index in every field)
  mov edx, 32
  xor r8d, r8d
  cmp dword [rdi + 2*4], 0x10
  jne .fmt
  mov eax, 1
  mov edx, 16
  mov r8d, [rdi + 1*4]
  and r8d, 0xfffff
  cmp dword [rbx + gls.rgb], 0
  jne .fmt
  mov ecx, 1
.fmt:
  mov [ir_fmt], eax
  mov [ir_kind], ecx
  mov dword [ir_swap], 0                          ; (IRIS GL's: no swap)
  mov [ir_bpp], edx
  mov [ir_bit], r8d
  mov ecx, r13d
  mov edx, r12d
  call ir_common
  test eax, eax
  jz .out
  mov ecx, [ir_y]
  call ir_rowok
  test eax, eax
  jz .out
  call img_row
.out:
  add rsp, 40
  pop r13
  pop r12
  pop rdi
  pop rbx
  ret

; hgl_rectw(u32 *words rcx, n edx): u.hi 7E (W_TAG: 10 + word 7 words), IRIS GL's rectwrite
; (gl_g_rectwrite: 16-bit Colorindex pixels): 0 w, 1 h, 2 x, 3 y (the window's coordinates: the
; lower left corner), 4 the bits to skip before the first pixel (0 in gt5; 16 for an array from an
; odd halfword, GUESS: as writepixels' word 1), 5 and 6 the CP's order word (0x61) in colour-index
; and in RGB mode (0x13330, 0x23366), 7 the data words, 8 h - 1, 9 w - 1 (the unpacker's rows are
; [3][09] + 1 pixels: INFERRED, every other pixel command's order; gt5's are 16 x 16), then from
; word 10 the pixels, 16 bits each (the first in bits 31:16), the rows one after another (cp.u sets
; 0x60 = 0x77 = 0: no pad), the bottom row first.  As venice JIT draws gt5's igl ci_rectwrite and
; probes rw1 and rw2 (SGI's microcode, 2026-12-05; docs/re/hle-irisgl.md "u.hi 7E: rectwrite"): at
; the window's origin plus (x, y), through the screen mask and the screen, each pixel the unpacker's
; slots by the mode's order word (ir_fmt 2: in colour-index mode R the index's low 12 bits, G = B =
; 0; in RGB mode R the low byte << 4, G the high byte << 4, B 0), written as values (kind 0: the GEs
; leave 0x4184 bit 10 clear for an image, so the raster takes its pixels as RGB, and the DG2 shows
; them through the window's colour map by its display ID's CIMODE), zoomed by rectzoom as lrectwrite
; is (lr_zoom, the pixel past each row 16 pixels long too).  Under PM_TTOB the GEs turn the image
; about row y0 instead (not as lrectwrite's): data row r at y0 - r, zoomed (lr_zoom's lz_rb rows) y0
; - p(k + 1) + 1 .. y0 - p(k) for y > 0 and from y0 + 2 - p(k) up -trunc(y) rows for y <= -1 (p(k)
; = floor(k y + 1/2) in double, lz_p; CONFIRMED on rw1's nine PM_TTOB images, zooms 1, 1.5, -1 ..
; -3.7, heights 3, 5 and 16).  Word 4's skip is the HLE's GUESS: the JIT draws the bits before (the
; CP model's unpacker skips by register 0x60, and cp.u puts word 4 in 0x76, as writepixels' word 1)
hgl_rectw:
  push rbx
  push rsi
  push rdi
  push r12
  push r13
  push r14
  sub rsp, 40
  cmp edx, 10
  jb .out
  mov rdi, rcx
  mov esi, edx
  mov eax, [rdi]                                  ; w
  test eax, eax
  jle .out
  cmp eax, 1 << 16
  ja .out
  mov r12d, [rdi + 1*4]                           ; h
  test r12d, r12d
  jle .out
  cmp r12d, 1 << 16
  ja .out
  shl eax, 4                                      ; (rw_row: a row's bits, the skip)
  mov [lz_rb], eax
  mov eax, [rdi + 4*4]
  and eax, 31
  mov [lz_sk], eax
  call rec_flush
  mov rbx, [gcur]
  mov eax, [rdi + 5*4]                            ; the order word: colour-index mode's, RGB
  cmp dword [rbx + gls.rgb], 0                    ; mode's
  cmovne eax, [rdi + 6*4]
  mov [ir_ord], eax
  mov dword [ir_fmt], 2
  mov dword [ir_kind], 0
  mov dword [ir_bpp], 16
  mov dword [ir_swap], 0
  cmp dword [rbx + gls.zcls], 0                   ; zoomed: lr_zoom
  jne .zoom
  mov ecx, [rbx + gls.wx]                         ; the columns: the same for every row
  add ecx, [rdi + 2*4]
  mov edx, [rdi]
  call ir_common
  test eax, eax
  jz .done
  xor r14d, r14d                                  ; r: the row, from the bottom
.row:
  mov rbx, [gcur]
  mov ecx, [rbx + gls.wy]
  add ecx, [rdi + 3*4]
  mov eax, r14d                                   ; data row r: at y0 + r, y0 - r under PM_TTOB
  cmp dword [rbx + gls.ttob], 0
  je .up
  neg eax
.up:
  add ecx, eax
  mov [ir_y], ecx
  call ir_rowok
  test eax, eax
  jz .next
  mov r8d, r14d
  mov rcx, rdi
  mov edx, esi
  call rw_row
.next:
  inc r14d
  cmp r14d, r12d
  jb .row
  jmp .done
.zoom:
  mov eax, [rbx + gls.wx]                         ; (x, y in the window: words 2, 3)
  add eax, [rdi + 2*4]
  mov [lz_x0], eax
  mov eax, [rbx + gls.wy]
  add eax, [rdi + 3*4]
  mov [lz_y0], eax
  mov eax, [rdi]
  mov [lz_w], eax
  mov rcx, rdi
  mov edx, esi
  mov r8d, r12d
  xor r9d, r9d
  call lr_zoom
.done:
  mov dword [lz_rb], 0
.out:
  add rsp, 40
  pop r14
  pop r13
  pop r12
  pop rdi
  pop rsi
  pop rbx
  ret

; rw_row(u32 *words rcx, n edx, k r8d): hgl_rectw's data row k as an Image record (img_row; the
; other ir_ variables set): its pixels from bit lz_sk + k lz_rb of the data (word 10 on), at most
; the words the row reaches read (so the pixel past a zoomed row of 16 is 0, as lr_zoom has it)
rw_row:
  mov eax, r8d
  mov r9d, [lz_rb]
  imul rax, r9                                    ; (64 bits: k w 16, then the skip)
  mov r9d, [lz_sk]
  add rax, r9
  mov r9d, eax
  and r9d, 31
  shr rax, 5
  add rax, 10
  mov r10d, edx
  cmp rax, r10
  jae .none
  mov [ir_bit], r9d
  lea r11, [rcx + rax*4]
  mov [ir_src], r11
  sub r10d, eax                                   ; the words left, at most the row's
  add r9d, [lz_rb]
  add r9d, 31
  shr r9d, 5
  cmp r10d, r9d
  cmova r10d, r9d
  mov [ir_nw], r10d
  jmp img_row
.none:
  ret

; hgl_lrect(u32 *words rcx, n edx): u.hi 8B in a GL context's bank (hle.asm h_image): IRIS GL's
; lrectwrite, in X's PutImage's words (hlex.asm hx_image): 0 w, 1 h, 2 x, 3 y (the window's
; coordinates: the lower left corner), 6 1 when a pixel's last component is R (PM_ABGR, PM_BGR),
; 7 bits 23:16 the bits to skip, 8 the bits a pixel, 10 the CP's order word, 12 n, then from word
; 16 h rows of n / h words, the bottom one first (the top one after pixmode(PM_TTOB, 1):
; hgl_pixmode).  td_sf's System Manager logo (137 x 149 at (0, 0), 32-bit ABGR) is drawn at its
; window's origin, as the JIT draws it (the GEs add the origin: INFERRED).  Through the screen mask
; and the screen into the draw buffers.  Zoomed by rectzoom: lr_zoom.
; The format is words 8 and 10 alone (until 2026-12-15 every 32-bit pixel was read as ABGR, 24-bit
; ones were dropped and 8- and 16-bit ones filled every field: IRIX 5.3's imgview, which sends
; PM_RGB, PM_RGBA and PM_LUMINANCE bytes, drew wrong colours).  libgl looks them up by pixmode's
; PM_INPUT_FORMAT and PM_INPUT_TYPE, or for its default, PM_ABGR bytes, by PM_SIZE and the window's
; mode (sub_F185C10's table at 0xF1E25F8, CONFIRMED from its code), and the GEs take the unpacker's
; slots 0-3 as R, G, B and A in either mode, slot 0 the index (venice JIT, CONFIRMED for every
; format, type and size under SGI's microcode of IRIX 5.3, patch 918 and 6.2: hle-irisgl.md "u.hi
; 8B: lrectwrite"): ir_fmt 2, but for ABGR bytes (0) and indexes of 8 bits up (1).  Three or four
; 32-bit components (word 5 1) come in two parts, 64 bits or 32, each with its order word (10, 11):
; each component's top 12 bits here (ir_fmt 8; INFERRED from the two words, which put a component's
; top 16 bits in two slots, and cp.u's loop for them, 0x4BF4: two writes a pixel; venice JIT takes
; each part as a pixel).  A component the format lacks is 0, alpha too (code 3).  A 1-bit pixel
; is PM_EXPAND's colours, else the index 0 or 1 (GUESS: the JIT's GEs draw 16 for 1 at PM_SIZE 1).
; OpenGL's glDrawPixels (__glvenim_DrawPixels) sends the same words in its own context (.ogl):
; hle-opengl.md "glDrawPixels and glPixelZoom"
hgl_lrect:
  push rbx
  push rsi
  push rdi
  push r12
  push r13
  push r14
  sub rsp, 40
  cmp edx, 16
  jb .out
  mov rdi, rcx
  mov esi, edx
  mov eax, [rdi]                                  ; w
  test eax, eax
  jle .out
  cmp eax, 1 << 16
  ja .out
  mov r12d, [rdi + 1*4]                           ; h
  test r12d, r12d
  jle .out
  cmp r12d, 1 << 16
  ja .out
  mov rax, [gcur]                                 ; an OpenGL context's: .ogl
  cmp dword [rax + gls.ogl], 0
  jne .ogl
  mov eax, [rdi + 12*4]                           ; the words a row: n / h
  xor edx, edx
  div r12d
  test eax, eax
  jz .out
  mov r13d, eax
  mov eax, [rdi + 8*4]                            ; the bits a pixel: 1 to 64, or three or four
  lea ecx, [rax - 1]                              ; 32-bit components' in two parts (bits 7:0 and
  cmp ecx, 64                                     ; 15:8)
  jb .bpp
  movzx ecx, al
  movzx edx, ah
  cmp eax, 0x4040                                 ; (PM_ABGR, PM_RGBA)
  je .two
  cmp eax, 0x4020                                 ; (PM_BGR)
  je .two
  cmp eax, 0x2040                                 ; (PM_RGB)
  je .two
  mov ecx, [rdi + 10*4]
  jmp .onot
.two:
  lea eax, [rcx + rdx]
.bpp:
  mov [ir_bpp], eax
  call rec_flush
  mov rbx, [gcur]
  xor edx, edx                                    ; the record: values, or indexes in colour-index
  cmp dword [rbx + gls.rgb], 0                    ; mode (field 0)
  sete dl
  mov r8d, [rdi + 10*4]                           ; the order word
  mov eax, [ir_bpp]
  cmp eax, 1                                      ; PM_EXPAND: each bit PM_C1 (1) or PM_C0 (0), an
  jne .nexp                                       ; ABGR value in RGB mode (CONFIRMED by venice
  cmp dword [rbx + gls.pmexp], 0                  ; JIT running SGI's microcode on gt5's igl
  je .nexp                                        ; pixmode: bit 31 of a row's word its first
  mov eax, [rbx + gls.pmc0]                       ; pixel, as img_row reads bits), an index in
  mov [ir_c0], eax                                ; colour-index mode (GUESS)
  mov eax, [rbx + gls.pmc1]
  mov [ir_c1], eax
  lea ecx, [rdx + 5]
  jmp .fmt
.nexp:
  cmp eax, 64
  ja .ints
  mov ecx, 2                                      ; 2: by the order word
  test edx, edx
  jnz .ci
  cmp r8d, 0x02466666                             ; 0: ABGR bytes
  jne .fmt
  cmp eax, 32
  jne .fmt
  xor ecx, ecx
  jmp .fmt
.ci:
  cmp eax, 8                                      ; 1: an index, 8 bits up (its low 12 are slot
  jb .fmt                                         ; 0's, code 1 or 0; slots 1-3 code 3)
  mov eax, r8d
  and eax, 0xfffe
  cmp eax, 0x3330
  jne .fmt
  mov ecx, 1
  jmp .fmt
.ints:
  mov ecx, 8                                      ; 8: 32-bit components, R the last (word 6 1) or
  mov r8d, [rdi + 6*4]                            ; the first
.fmt:
  mov [ir_fmt], ecx
  mov [ir_kind], edx
  mov [ir_ord], r8d
  mov dword [ir_swap], 0                          ; (IRIS GL's: no swap)
  FIELD eax, [rdi + 7*4], 16, 0xff
  mov [ir_bit], eax
  cmp dword [rbx + gls.zcls], 0                   ; zoomed: lr_zoom
  jne .zoom
  mov ecx, [rbx + gls.wx]                         ; the columns: the same for every row
  add ecx, [rdi + 2*4]
  mov edx, [rdi]
  call ir_common
  test eax, eax
  jz .out
  xor r14d, r14d                                  ; r: the row, from the bottom
.row:
  mov rbx, [gcur]
  mov ecx, [rbx + gls.wy]
  add ecx, [rdi + 3*4]
  add ecx, r14d
  mov [ir_y], ecx
  call ir_rowok
  test eax, eax
  jz .next
  mov eax, r14d                                   ; its data: row r, or h - 1 - r with PM_TTOB
  cmp dword [rbx + gls.ttob], 0
  je .bu
  mov eax, r12d
  dec eax
  sub eax, r14d
.bu:
  imul eax, r13d
  add eax, 16
  cmp eax, esi
  jae .next
  lea rdx, [rdi + rax*4]
  mov [ir_src], rdx
  mov edx, esi
  sub edx, eax
  cmp edx, r13d
  cmova edx, r13d
  mov [ir_nw], edx
  call img_row
.next:
  inc r14d
  cmp r14d, r12d
  jb .row
  jmp .out
.zoom:
  mov eax, [rbx + gls.wx]                         ; (x, y in the window: words 2, 3)
  add eax, [rdi + 2*4]
  mov [lz_x0], eax
  mov eax, [rbx + gls.wy]
  add eax, [rdi + 3*4]
  mov [lz_y0], eax
  mov eax, [rdi]
  mov [lz_w], eax
  mov rcx, rdi
  mov edx, esi
  mov r8d, r12d
  mov r9d, r13d
  call lr_zoom
  jmp .out
; OpenGL: words 2, 3 and 6 aren't used (x, y 0, 0 and word 6 0 from libGLcore, and the JIT drew
; images with x, y (20, 20) or word 6 1 at the raster position all the same).  The image's lower
; left is the raster position's floor(p + 1/2 + 3/2048), x and y alike (the JIT, CONFIRMED by
; injection into bt2's state, 2026-12-02: up at a fraction of 1/2 - 3/2048, down at 1/2 - 3.06/2048,
; hgl_bitmap's 3/2048 again); none while it's invalid.  The format is the bits a pixel (word 8) and
; the unpacker's order word (word 10), from libGLcore's table at 0xDB10500 by format and type:
; 5.3's libGLcore sends u.hi 8A for every other format, any other type, a zoom, pixel transfer,
; and fragment operations (sub_DB35CBC), so these come as u.hi 8B: GL_ABGR_EXT bytes (32,
; 0x02466666), GL_RGBA bytes (32, 0x64206666), colour indexes (1, 0x3332 GL_BITMAP; 8, 0x3331; 16,
; 0x13330; 32, 0x53330), and GL_STENCIL_INDEX (the indexes' words, told apart by u.hi 7C 0xB = 8:
; IRIX 6.2's libGLcore sends word 5 0 and word 7 0x0F00FFFF for them, gt3's drawstencil),
; drawn into the stencil through its write mask and nothing else, as GL defines it and as the GEs
; set the raster up for it (IMAGE_STENCIL records: raster.c XY_Image); 6.2's unsigned shorts too (GL_RGBA's 0xC8400000, GL_LUMINANCE_ALPHA's
; 0x40000000: gt3's drawushort).  Every order word but the four indexes' is drawn by the CP's
; reading of it (ir_fmt 2; docs/re-cp.md "The unpacker", INFERRED from the tables, both models
; since 2026-12-03): R, G, B and A the unpacker's slots 0-3, slot j from 4 x nibble 4 + j bits
; after the pixel's first by the code in nibble j (6 a byte, 0 16 bits, 3 none, 4 one, ...), each
; slot >> 4 as venice JIT draws it (gt3's drawushort and pixelmap: GL's colours).  So any format
; and type libGLcore's tables have comes out as GL defines it (GL_LUMINANCE_ALPHA (L, L, L, A),
; GL_RGB (R, G, B, 1), GL_RED (R, 0, 0, 1) ..), as in the JIT.  Under GL_UNPACK_SWAP_BYTES (u.hi
; F6 0x201) each data word's four bytes are reversed, as the CP's swap mode does whatever the type
; (SGI's ide table; libGLcore sends it for every type): GL's rule for 32-bit components, but
; unsigned shorts come out each with its neighbour's value (R and G exchanged, B and A) and bytes
; a word's the other way round, as on the hardware (INFERRED; the JIT draws the same).  Indexes in
; RGBA mode are black, as the JIT draws them (GL's default pixel maps, I_TO_R .. I_TO_A all 0;
; maps a program sets there aren't carried out here); in colour-index mode through the GEs' index
; shift, offset and I_TO_I map (ir_fmt 7: it_index).  A row is w pixels then word 15's bits
; (libGLcore pads each row to GL_UNPACK_ALIGNMENT; X's PutImage puts its rows' skip and pad there
; too), h rows, so a row needn't start on a word (INFERRED from libGLcore)
.ogl:
  call rec_flush
  mov rbx, [gcur]
  cmp dword [rbx + gls.rpv], 0                    ; an invalid raster position: nothing
  je .out
  cmp dword [rbx + gls.dfmt], 8                   ; GL_STENCIL_INDEX
  je .ostn
  mov eax, [rdi + 8*4]                            ; (bits a pixel, the order word)
  mov ecx, [rdi + 10*4]
  lea edx, [rax - 1]                              ; (1 to 64 bits)
  cmp edx, 63
  ja .onot
  mov edx, 1                                      ; ir_fmt 1: an index, libGLcore's four
  mov r8d, 0x3332
  cmp eax, 1
  je .oidx
  mov r8d, 0x3331
  cmp eax, 8
  je .oidx
  mov r8d, 0x13330
  cmp eax, 16
  je .oidx
  mov r8d, 0x53330
  cmp eax, 32
  jne .ocol
.oidx:
  cmp ecx, r8d
  je .ofmt
.ocol:
  mov edx, 2                                      ; 2: colours, by the order word
  mov [ir_ord], ecx
.ofmt:
  mov [ir_bpp], eax
  mov ecx, [rbx + gls.uswap]                      ; (GL_UNPACK_SWAP_BYTES: the words' bytes
  mov [ir_swap], ecx                              ; reversed)
  xor eax, eax                                    ; the record: values in RGB mode (an index black:
  cmp dword [rbx + gls.rgb], 0                    ; ir_fmt 3), indexes in colour-index mode, where
  jne .okind                                      ; no colours come (libGLcore's error), through
  cmp edx, 1                                      ; the GEs' index stages under INDEX_SHIFT,
  jne .out                                        ; INDEX_OFFSET or MAP_COLOR (ir_fmt 7: it_index;
  mov eax, 1                                      ; ogl's ci_drawpixels, IRIX 6.2's libGLcore
  mov ecx, [rbx + gls.ishift]                     ; sends them as u.hi 8B)
  or ecx, [rbx + gls.ioff]
  or ecx, [rbx + gls.ptmap]
  jz .okfmt
  mov edx, 7
  jmp .okfmt
.okind:
  cmp edx, 1
  jne .okfmt
  mov edx, 3
.okfmt:
  mov [ir_fmt], edx
  mov [ir_kind], eax
  test eax, eax                                   ; RGBA pixels: no further under a histogram's
  jnz .okpos                                      ; or minmax's sink (pix_sink)
  call pix_sink
  test eax, eax
  jnz .out
.okpos:
  call ir_pchk                                    ; (points: the alpha or depth test, fog, ge.u's
                                                  ; texture flags)
  mov rbx, [gcur]
  vmovss xmm0, [rbx + gls.rpfx]                   ; the lower left in the window, then on the
  vinsertps xmm0, xmm0, [rbx + gls.rpfy], 0x10    ; screen
  vaddps xmm0, xmm0, [f4_rphalf]
  vroundps xmm0, xmm0, 1
  vmaxps xmm0, xmm0, [rp_min]
  vminps xmm0, xmm0, [rp_max]
  vcvttps2dq xmm0, xmm0
  vpextrd eax, xmm0, 1
  add eax, [rbx + gls.wy]
  mov [rsp + 32], eax                             ; (the bottom row)
  vmovd ecx, xmm0
  add ecx, [rbx + gls.wx]
  mov r13d, [rdi]                                 ; a row's bits: w pixels and word 15's pad
  imul r13d, [ir_bpp]
  mov eax, [rdi + 15*4]
  movzx eax, ax
  add r13, rax
  cmp dword [rbx + gls.zcls], 0                   ; glPixelZoom (IRIX 6.2's libGLcore sends u.hi
  jne .ozoom                                      ; 8B zoomed too: gt6's GLperf pix 53-60): GL's
                                                  ; rule, oz_zoom
  mov edx, [rdi]
  call ir_common
  test eax, eax
  jz .out
  xor r14d, r14d                                  ; r: the row, from the bottom
.orow:
  mov ecx, [rsp + 32]
  add ecx, r14d
  mov [ir_y], ecx
  call ir_rowok
  test eax, eax
  jz .onext
  FIELD eax, [rdi + 7*4], 16, 0xff                ; its first bit: word 7's skip, then r rows
  mov rdx, r14
  imul rdx, r13
  add rdx, rax
  mov eax, edx
  and eax, 31
  mov [ir_bit], eax
  shr rdx, 5
  add rdx, 16
  cmp rdx, rsi
  jae .onext
  lea rax, [rdi + rdx*4]
  mov [ir_src], rax
  mov eax, esi
  sub eax, edx
  mov [ir_nw], eax
  call img_row
.onext:
  inc r14d
  cmp r14d, r12d
  jb .orow
  jmp .out
.ozoom:
  mov rcx, rbx                                    ; the start on the screen, as the float path's
  call af_rp                                      ; (af_rp)
  mov rcx, rdi
  mov edx, esi
  mov r8d, r12d
  mov r9d, r13d
  call oz_zoom
  jmp .out
.ostn:                                            ; GL_STENCIL_INDEX: the indexes (an index's
  mov eax, [rdi + 8*4]                            ; bits, 1 to 32) into the stencil (ir_common:
  mov ecx, [rdi + 10*4]                           ; IMAGE_STENCIL records)
  lea edx, [rax - 1]
  cmp edx, 31
  ja .onot
  mov [ir_bpp], eax
  mov ecx, [rbx + gls.uswap]
  mov [ir_swap], ecx
  mov edx, 1                                      ; (ir_fmt 1: the index's low 12 bits, the
  mov eax, IMAGE_STENCIL                          ; record's field 0)
  jmp .okfmt
.onot:
  bts dword [bm_logged], 1
  jc .out
  mov [rsp + 32], ecx
  mov ecx, [rdi + 8*4]
  LOG "hle: u.hi 8B: an image not modelled (bits a pixel, order word): ", HEX32 ecx, \
      HEX32 dword [rsp + 32], NL
.out:
  call ir_pdone                                   ; (ir_pchk's points drawn)
  add rsp, 40
  pop r14
  pop r13
  pop r12
  pop rdi
  pop rsi
  pop rbx
  ret

; hgl_lrectf(u32 *words rcx, n edx): u.hi 8A in a GL context's bank, the float path (cp.u's
; cp_lrectwrite_f; docs/re/hle-opengl.md "u.hi 8A: the float path"): an image the CP hands the GEs a
; component at a time as floats.  libGLcore's __glvenim_DrawPixels sends it for every glDrawPixels
; u.hi 8B doesn't carry (sub_DB35CBC): GL_RGB, the luminance and one-channel formats, any type but
; unsigned bytes and shorts, under glPixelZoom, glPixelTransfer or fragment operations.  IRIS GL's
; lrectwrite sends it for PM_FLOAT, for PM_LUMINANCEA and under pixeltransfer (gl_g_lrectwrite;
; docs/re/hle-irisgl.md "u.hi 8A: the float path").  Its words (CONFIRMED from libGLcore's code): 0
; w, 1 h, 2, 3 x, y (0, 0; IRIS GL's lrectwrite: the window's), 4 the components out, 5 the type
; (libGLcore's codes: 1 BYTE, 2 UBYTE, 5 SHORT, 6 USHORT, 7 INT, 8 UINT, 9 FLOAT), 6 the fragment
; flags' 0x20, 7 0 (IRIS GL's: 1 for R last in memory), 8 bits 23:16 the bits before the first pixel
; (u.hi 8B's word 7's), 9-14 the unpacker's fields, 15 the image's words, 16 h - 1, 17 w - 1, 18 the
; bits past each row's w pixels (GL_UNPACK_ALIGNMENT's and ROW_LENGTH's), then the rows, the bottom
; one first.  The format is u.hi 7C 0x0B's (gls.dfmt, the GEs' GE_PIXMODE takes the same): its
; components in memory order, a pixel's bits the components times the type's.  Each component as the
; CP converts it (the ide's conversion tests: tools/re/repipe/cp.c): unsigned x / (2^n - 1) and
; signed x / (2^(n-1) - 1) cut to 24 fraction bits, floats as they are (denormals 0); then as the
; GEs (ge.u sub_FFEC50B8, CONFIRMED from its code): times the type's scale plus its offset (signed
; bytes 254/255 and 1/255, signed shorts 65534/65535 and 1/65535, signed ints 1 and 2^-32, the rest
; 1 and 0: GL's (2c + 1) / (2^n - 1)) and glPixelTransfer's scale and bias (u.hi 8F: hgl_pixxfer),
; one scale and bias a channel; a channel the format lacks R, G, B 0 and A 1 through the transfer's
; alone (GL's rule: luminance into R, G and B).  IRIS GL's (CONFIRMED by venice JIT for every format
; and type but the 12-bit ones, under SGI's microcode of 5.3, patch 918 and 6.2, 2026-12-15):
; without the type's factors, so a signed byte is c / 127, and a luminance's R, G and B are one
; value, through R's scale and bias; its A, where the format has none, is whatever each GE's
; registers held, OpenGL's 1 here.  Under MAP_COLOR (u.hi 8F key 0) each channel then goes through
; its map, R_TO_R .. A_TO_A (glPixelMap: hgl_pmset, hgl_pmdata; af_row has the GEs' rule); IRIS
; GL's under PT_MAP_COLOR through pixelmap's four tables (hgl_pminit), a luminance as R, G, B and A
; through all four, the alpha of PM_RGB and PM_BGR through none (the GEs': a leftover).  Then
; min(4095, floor(v 4096)), 0 below (CONFIRMED for unsigned bytes by the JIT, 2026-12-03: b << 4 | b
; >> 4; the other types INFERRED from the same code).  Placed as hgl_lrect's: OpenGL's at the raster
; position's floor(p + 1/2 + 3/2048) (none while it's invalid), IRIS GL's at x, y in the window,
; PM_TTOB's rows top down.  OpenGL's is zoomed by u.hi 84 by the float path's own rule (af_zoom).
; IRIS GL's isn't zoomed (CONFIRMED by venice JIT under 5.3's, patch 918's, 6.2's and 6.5.22's
; microcode, 2026-12-17; ge.u passes over the zoom when its pixel stage is the float one, 0xFFEAF060
; in 6.5's): a pixel fills one column and a row one row whatever rectzoom says, only as many pixels
; of each as the zoomed span has columns, |N| of N = trunc(w x + 0.5), to the left from x0 for N
; < 0; under PM_TTOB the top row is y0 + trunc(h y + 0.5) - 1.
; OpenGL's depth images (format 9, GL_DEPTH_COMPONENT) are points through the fragment stage
; (af_dpts).  OpenGL's colour images go through the fragment operations as the GEs send them: an
; Image record's stencil test, blending, logic op and masks (ir_frag), or points through the whole
; stage under the alpha or depth test, fog or ge.u's texture flags (ir_pchk).  Not carried out,
; logged once: colour indexes and stencil (formats 7, 8), the 12-bit types and bitmaps
hgl_lrectf:
  push rbx
  push rsi
  push rdi
  push r12
  push r13
  push r14
  push r15
  sub rsp, 48
  cmp edx, 19
  jb .out
  mov rdi, rcx
  mov esi, edx
  mov eax, [rdi]                                  ; w
  test eax, eax
  jle .out
  cmp eax, 1 << 16
  ja .out
  mov [af_w], eax
  mov r12d, [rdi + 1*4]                           ; h
  test r12d, r12d
  jle .out
  cmp r12d, 1 << 16
  ja .out
  mov rbx, [gcur]
  cmp dword [rbx + gls.rgb], 0                    ; (a colour-index window: none, libGLcore's error)
  je .out
  mov eax, [rbx + gls.dfmt]                       ; the format: its components, and each channel's
  mov dword [af_dep], 0
  cmp eax, 9                                      ; (GL_DEPTH_COMPONENT: OpenGL's depth image, its
  jne .fmt                                        ; one component as R: af_dpts)
  cmp dword [rbx + gls.ogl], 0
  je .nfmt
  mov dword [af_dep], 1
  mov dword [af_nc], 1
  mov r13d, 0xffffff00
  jmp .type
.fmt:
  cmp eax, 12
  ja .nfmt
  lea rdx, [af_fmtn]
  movzx ecx, byte [rdx + rax]
  test ecx, ecx
  jz .nfmt
  mov [af_nc], ecx
  lea rdx, [af_fmtmap]
  mov r13d, [rdx + rax*4]
.type:
  mov eax, [rdi + 5*4]                            ; the type: its bits, kind and factors
  cmp eax, 9
  ja .nfmt
  lea rdx, [af_tsz]
  movzx ecx, byte [rdx + rax]
  test ecx, ecx
  jz .nfmt
  mov [af_sz], ecx
  lea rdx, [af_tkind]
  movzx ecx, byte [rdx + rax]
  mov [af_kind], ecx
  lea rcx, [af_tk]
  vmovsd xmm0, [rcx + rax*8]
  vmovsd [af_k], xmm0
  lea rcx, [af_tsc]
  vmovss xmm4, [rcx + rax*4]
  lea rcx, [af_tof]
  vmovss xmm5, [rcx + rax*4]
  xor r9d, r9d
  cmp dword [rbx + gls.ogl], 0                    ; IRIS GL's: no factors, and a luminance takes
  jne .chans                                      ; R's scale and bias alone (r9d 1)
  vmovss xmm4, [f_one]
  vxorps xmm5, xmm5, xmm5
  mov eax, [rbx + gls.dfmt]                       ; (PM_LUMINANCE, PM_LUMINANCEA)
  sub eax, 4
  cmp eax, 1
  setbe r9b
.chans:
  xor ecx, ecx                                    ; each channel c: its component, scale and bias
.ch:
  mov r8d, ecx
  test r9d, r9d
  jz .pair
  cmp ecx, 3
  je .pair
  xor r8d, r8d
.pair:
  vmovss xmm0, [rbx + gls.ptsb + r8*8]            ; (glPixelTransfer's s and b; a depth image's
  vmovss xmm1, [rbx + gls.ptsb + r8*8 + 4]        ; DEPTH_SCALE and DEPTH_BIAS, which libGLcore
  cmp dword [af_dep], 0                           ; keeps and never sends, as 1 and 0)
  je .chs
  vmovss xmm0, [f_one]
  vxorps xmm1, xmm1, xmm1
.chs:
  movzx eax, r13b
  shr r13d, 8
  cmp eax, 0xff
  je .miss
  lea rdx, [af_perm]
  mov [rdx + rcx*4], eax
  lea rdx, [af_pmask]
  mov dword [rdx + rcx*4], -1
  vmulss xmm2, xmm4, xmm0                         ; the type's scale s, its offset s + b
  vmulss xmm3, xmm5, xmm0
  vaddss xmm3, xmm3, xmm1
  jmp .chset
.miss:
  lea rdx, [af_perm]                              ; none: 0 (R, G, B) or 1 (A) through s and b
  mov dword [rdx + rcx*4], 0
  lea rdx, [af_pmask]
  mov dword [rdx + rcx*4], 0
  vxorps xmm2, xmm2, xmm2
  vxorps xmm3, xmm3, xmm3
  cmp ecx, 3
  jne .k0
  vmovaps xmm3, xmm0
.k0:
  vaddss xmm3, xmm3, xmm1
.chset:
  lea rdx, [af_s]
  vmovss [rdx + rcx*4], xmm2
  lea rdx, [af_b]
  vmovss [rdx + rcx*4], xmm3
  inc ecx
  cmp ecx, 4
  jb .ch
  mov eax, [af_nc]                                ; a row's bits: w pixels and word 18's
  imul eax, [af_sz]
  mov ecx, [af_w]
  imul rax, rcx
  mov ecx, [rdi + 18*4]
  cmp ecx, 1 << 24
  ja .out
  add rax, rcx
  mov [af_rbits], rax
  FIELD eax, [rdi + 8*4], 16, 0xff                ; the bits before the first pixel: word 8's
                                                  ; bits 23:16
  mov [af_skip], rax
  lea rax, [rdi + 19*4]                           ; the data, from word 19
  mov [af_data], rax
  lea eax, [rsi - 19]
  mov [af_nw], eax
  mov eax, [rbx + gls.uswap]
  mov [af_swap], eax
  mov dword [af_map], 0                           ; MAP_COLOR: R, G, B, A through maps 6-9 (R_TO_R
  cmp dword [af_dep], 0                           ; .. A_TO_A: af_row), or ge.u's static table's
  jne .nomap                                      ; 0s (not a depth image's: GL's rule)
  cmp dword [rbx + gls.ptmap], 0
  je .nomap
  cmp dword [rbx + gls.ogl], 0
  jne .omap
  cmp dword [rbx + gls.pmz], 0                    ; IRIS GL's: no map sent yet, 0s (GUESS: the GEs
  jne .mzero                                      ; would read other memory)
  mov eax, [rbx + gls.ptmap]
  inc eax
  mov [af_map], eax
  call pm_table
  mov [af_mtab], rax
  mov dword [af_mn], 4
  lea rdx, [af_moff]                              ; its tables: R, G, B, A
  xor eax, eax
.imch:
  mov [rdx + rax*4], eax
  shl dword [rdx + rax*4], 12
  inc eax
  cmp eax, 4
  jb .imch
  mov eax, [rbx + gls.dfmt]
  cmp eax, 4                                      ; PM_LUMINANCE: A the value too
  jne .imrgb
  xor eax, eax
  lea rdx, [af_perm]
  mov [rdx + 3*4], eax
  dec eax
  lea rdx, [af_pmask]
  mov [rdx + 3*4], eax
  lea rdx, [af_s]
  mov eax, [rdx]
  mov [rdx + 3*4], eax
  lea rdx, [af_b]
  mov eax, [rdx]
  mov [rdx + 3*4], eax
  jmp .nomap
.imrgb:
  cmp eax, 1                                      ; PM_BGR, PM_RGB: no A to map
  je .im3
  cmp eax, 3
  jne .nomap
.im3:
  mov dword [af_mn], 3
  jmp .nomap
.omap:
  cmp dword [rbx + gls.pmz], 0
  jne .mzero
  call pm_table
  mov [af_mtab], rax
  lea r8, [af_moff]
  lea r9, [af_msz]
  xor ecx, ecx
.mch:
  mov eax, [rbx + gls.pmoff + 6*4 + rcx*4]
  mov [r8 + rcx*4], eax
  mov eax, [rbx + gls.pmsz + 6*4 + rcx*4]
  dec eax
  vcvtsi2ss xmm0, xmm0, eax
  vmovss [r9 + rcx*4], xmm0
  inc ecx
  cmp ecx, 4
  jb .mch
  mov dword [af_map], 1
  jmp .nomap
.mzero:
  vxorps xmm0, xmm0, xmm0
  vmovaps [af_s], xmm0
  vmovaps [af_b], xmm0
.nomap:
  mov ecx, r12d                                   ; EXT_histogram's and EXT_minmax's counts: every
  call af_hm                                      ; pixel, wherever the image goes (af_hm)
  call rec_flush
  mov rbx, [gcur]
  mov dword [ir_fmt], 4
  mov dword [ir_kind], 0
  mov dword [ir_bit], 0
  mov dword [ir_bpp], 0
  cmp dword [rbx + gls.ogl], 0                    ; where: OpenGL's raster position, IRIS GL's x, y
  je .igl
  cmp dword [rbx + gls.rpv], 0
  je .out
  mov rcx, rbx                                    ; p + 1/2 + 3/2048 (af_rp: af_zoom's start
  call af_rp                                      ; too)
  vroundps xmm0, xmm0, 1                          ; its floor, the lower left
  vcvttps2dq xmm0, xmm0
  vmovd r14d, xmm0
  add r14d, [rbx + gls.wx]
  vpextrd r15d, xmm0, 1
  add r15d, [rbx + gls.wy]
  jmp .at
.igl:
  mov r14d, [rbx + gls.wx]
  add r14d, [rdi + 2*4]
  mov r15d, [rbx + gls.wy]
  add r15d, [rdi + 3*4]
.at:
  cmp dword [af_dep], 0                           ; a depth image: points (af_dpts)
  je .colour
  mov ecx, r12d
  call af_dpts
  jmp .out
.colour:
  call pix_sink                                   ; no further under a histogram's or minmax's
  test eax, eax                                   ; sink
  jnz .out
  call ir_pchk                                    ; (points: the alpha or depth test, fog, ge.u's
                                                  ; texture flags)
  mov rbx, [gcur]
  cmp dword [rbx + gls.zcls], 0
  jne .zoom
  mov ecx, r14d
  mov edx, [af_w]
.cols:
  call ir_common
  test eax, eax
  jz .out
.rows:
  xor r13d, r13d                                  ; r: the row, from the bottom
.row:
  lea ecx, [r15 + r13]
  mov [ir_y], ecx
  call ir_rowok
  test eax, eax
  jz .next
  mov ecx, r13d                                   ; its data: row r, or h - 1 - r with PM_TTOB
  mov rbx, [gcur]
  cmp dword [rbx + gls.ttob], 0
  je .bu
  lea ecx, [r12 - 1]
  sub ecx, r13d
.bu:
  call af_row
  call img_row
.next:
  inc r13d
  cmp r13d, r12d
  jb .row
  mov qword [ir_map], 0                           ; (.mir's)
  jmp .out
.zoom:
  cmp dword [rbx + gls.ogl], 0
  je .igz
  mov ecx, r12d
  call af_zoom
  jmp .out
.igz:                                             ; IRIS GL's: not zoomed (above)
  cmp dword [rbx + gls.ttob], 0
  je .igx
  vmovss xmm0, [rbx + gls.zoomy]
  mov ecx, r12d
  call lz_pt
  sub eax, r12d
  add r15d, eax                                   ; (its lowest row's)
.igx:
  vmovss xmm0, [rbx + gls.zoomx]
  mov ecx, [af_w]
  call lz_pt                                      ; N
  mov edx, eax
  neg edx
  cmovs edx, eax                                  ; |N|, and no more than w
  cmp edx, [af_w]
  cmovg edx, [af_w]
  test edx, edx
  jle .out
  mov ecx, r14d
  test eax, eax
  jg .cols
  sub ecx, edx                                    ; N < 0: x0 - (n - 1) .. x0, column c's pixel
  inc ecx                                         ; x0 - c
  call ir_common
  test eax, eax
  jz .out
  mov r10, [lz_map_ptr]
  mov [ir_map], r10
  mov ecx, [ir_xb]
  sub ecx, [ir_xa]
  sub r14d, [ir_xa]
.mir:
  mov [r10], r14d
  add r10, 4
  dec r14d
  dec ecx
  jns .mir
  jmp .rows
.nfmt:
  bts dword [af_logged], 0
  jc .out
  lea rcx, [s_af_fmt]
  call log_str
  mov rbx, [gcur]
  mov ecx, [rdi + 5*4]
  LOG HEX32 dword [rbx + gls.dfmt], HEX32 ecx, NL
.out:
  call ir_pdone                                   ; (ir_pchk's points drawn)
  add rsp, 48
  pop r15
  pop r14
  pop r13
  pop r12
  pop rdi
  pop rsi
  pop rbx
  ret

; af_hm(h ecx): EXT_histogram's and EXT_minmax's counts of hgl_lrectf's colour image (the af_
; variables set up): each of its h rows through af_row with af_hmode set (hm_px), every pixel once
; wherever the image goes, as the GEs count it: outside the window or the scissor box, zoomed, at
; an invalid raster position (probe hg1 through venice JIT).  The histogram where HISTOGRAM_EXT is
; on and the format has a table, the minmax where MINMAX_EXT is on and the histogram's sink doesn't
; stop it (sub_FFEC7160).  Not a depth image (ge.u: ctx + 0x57E8), nor IRIS GL's, which has no u.hi
; 22.  Clobbers the volatile registers
af_hm:
  push rbx
  push r12
  push r13
  sub rsp, 32
  mov r12d, ecx
  mov rbx, [gcur]
  xor r13d, r13d
  cmp dword [af_dep], 0
  jne .done
  cmp dword [rbx + gls.ogl], 0
  je .done
  cmp dword [rbx + gls.hgon], 0
  je .mm
  mov eax, [rbx + gls.hgw]                        ; (a power of 2 up to 4096: hgl_gethist)
  lea ecx, [rax - 1]
  cmp ecx, 4096
  jae .mm
  test ecx, eax
  jnz .mm
  mov ecx, [rbx + gls.hgfmt]
  call hm_fmask
  test eax, eax
  jz .mm
  mov [hm_hmask], eax
  call hg_table
  mov [hm_tab], rax
  or r13d, 1
.mm:
  cmp dword [rbx + gls.mmon], 0
  je .go
  mov eax, [rbx + gls.hgon]
  and eax, [rbx + gls.hgsink]
  jnz .go
  mov ecx, [rbx + gls.mmfmt]
  call hm_fmask
  test eax, eax
  jz .go
  mov [hm_mmask], eax
  or r13d, 2
.go:
  test r13d, r13d
  jz .done
  mov [af_hmode], r13d
  xor r13d, r13d
.k:
  mov ecx, r13d
  call af_row
  inc r13d
  cmp r13d, r12d
  jb .k
  mov dword [af_hmode], 0
.done:
  add rsp, 32
  pop r13
  pop r12
  pop rbx
  ret

; hm_px(xmm0 = a pixel's R, G, B, A as glPixelTransfer's scale and bias and MAP_COLOR leave them):
; its counts in af_hm's pass (af_hmode; CONFIRMED through venice JIT by probes hg1-hg5).  The
; histogram: each counted channel's v clamped to [0, 1] by its bits, as ge.u's sub_FFE60E9C does
; (above 1.0 as unsigned: 1.0, or 0 with the sign bit, an infinity or a NaN by its sign), its level
; rne(v 4096) (0 .. 4096) counted in the channel's table.  The minmax: each counted channel's value
; as it is (not clamped, whatever the transfer), kept where it's less than the least or greater
; than the greatest in the order of sign and magnitude: the GEs' i860 compares a single with
; exponent field 255 as 1.f x 2^128 (docs/re-ge.md "No infinities or NaNs"), so a NaN lies past the
; infinity of its sign and stays.  Keeps xmm0; clobbers rax, rcx, rdx, r8-r11, xmm1
hm_px:
  lea rdx, [hm_v]
  vmovaps [rdx], xmm0
  test byte [af_hmode], 1
  jz .mm
  mov r8d, [hm_hmask]
  mov r9, [hm_tab]
  xor ecx, ecx
.hc:
  bt r8d, ecx
  jnc .hn
  mov eax, [rdx + rcx*4]
  cmp eax, 0x3f800000
  jbe .hv
  sar eax, 31
  not eax
  and eax, 0x3f800000
.hv:
  vmovd xmm1, eax
  vmulss xmm1, xmm1, [f_4096]
  vroundss xmm1, xmm1, xmm1, 8                    ; (nearest even)
  vcvttss2si eax, xmm1
  inc dword [r9 + rax*4]
  add r9, HG_LEV * 4                              ; (the next channel's table)
.hn:
  inc ecx
  cmp ecx, 4
  jb .hc
.mm:
  test byte [af_hmode], 2
  jz .out
  mov r8d, [hm_mmask]
  mov r9, [gcur]
  xor ecx, ecx
.mc:
  bt r8d, ecx
  jnc .mn
  mov eax, [rdx + rcx*4]                          ; the keys: a word, its magnitude's bits
  mov r10d, eax                                   ; reversed under the sign, as a signed word
  sar r10d, 31
  shr r10d, 1
  xor r10d, eax
  mov r11d, [r9 + gls.mm + rcx*8]
  mov eax, r11d
  sar eax, 31
  shr eax, 1
  xor eax, r11d
  cmp r10d, eax
  jge .nmin
  mov eax, [rdx + rcx*4]
  mov [r9 + gls.mm + rcx*8], eax
.nmin:
  mov r11d, [r9 + gls.mm + rcx*8 + 4]
  mov eax, r11d
  sar eax, 31
  shr eax, 1
  xor eax, r11d
  cmp r10d, eax
  jle .mn
  mov eax, [rdx + rcx*4]
  mov [r9 + gls.mm + rcx*8 + 4], eax
.mn:
  inc ecx
  cmp ecx, 4
  jb .mc
.out:
  ret

; af_row(k ecx): row k of hgl_lrectf's image (the af_ variables) into af_px, each pixel its Image
; record's two words (img_row's ir_fmt 4), or under af_dep its depth d (a float in [0, 1], then a
; 0 word); ir_src = af_px, ir_nw = its pixels.  A component past the image's words is 0.  Clobbers
; the volatile registers
af_row:
  push rbx
  push rsi
  push rdi
  push r12
  push r13
  push r14
  push r15
  mov eax, ecx                                    ; the row's first bit: the skip, then k rows
  imul rax, [af_rbits]
  add rax, [af_skip]
  mov r12, rax
  mov rsi, [af_data]
  mov r13d, [af_nw]
  mov rdi, [af_px_ptr]
  mov [ir_src], rdi
  mov eax, [af_w]
  mov [ir_nw], eax
  mov r14d, eax                                   ; the pixels left
  mov r15d, [af_sz]
.pix:
  xor ebx, ebx                                    ; k: the component
.comp:
  xor edx, edx
  mov rax, r12
  shr rax, 5
  cmp rax, r13
  jae .cv
  mov edx, [rsi + rax*4]                          ; a 64-bit window from its word
  xor r8d, r8d
  inc rax
  cmp rax, r13
  jae .win
  mov r8d, [rsi + rax*4]
.win:
  cmp dword [af_swap], 0                          ; GL_UNPACK_SWAP_BYTES: each word's four bytes
  je .wsw                                         ; reversed, as the CP's 0x201 (SGI's ide
  bswap edx                                       ; table), whatever the type: GL's rule for 32
  bswap r8d                                       ; bits, a short's neighbour for 16, a word's
.wsw:                                             ; bytes the other way round for 8
  shl rdx, 32
  or rdx, r8
  mov ecx, r12d
  and ecx, 31
  shl rdx, cl
  mov ecx, 64
  sub ecx, r15d
  shr rdx, cl                                     ; its bits
.cv:
  mov eax, [af_kind]
  cmp eax, 1
  je .sgn
  ja .flt
  vcvtsi2sd xmm1, xmm1, rdx                       ; unsigned: floor(x 2^24 / D) 2^-24
  vmulsd xmm1, xmm1, [af_k]
  vroundsd xmm1, xmm1, xmm1, 1
  jmp .q
.sgn:
  mov ecx, 64                                     ; signed: the same towards 0
  sub ecx, r15d
  shl rdx, cl
  sar rdx, cl
  vcvtsi2sd xmm1, xmm1, rdx
  vmulsd xmm1, xmm1, [af_k]
  vroundsd xmm1, xmm1, xmm1, 3
.q:
  vminsd xmm1, xmm1, [d_af_qmax]                  ; (x = D: 1 - 2^-24)
  vmulsd xmm1, xmm1, [d_af_q]
  vcvtsd2ss xmm1, xmm1, xmm1
  jmp .put
.flt:
  test edx, 0x7f800000                            ; a float, denormals 0
  jnz .fl
  and edx, 0x80000000
.fl:
  vmovd xmm1, edx
.put:
  lea rax, [af_c]
  vmovss [rax + rbx*4], xmm1
  add r12, r15
  inc ebx
  cmp ebx, [af_nc]
  jb .comp
  cmp dword [af_dep], 0                           ; a depth image: d = the component through the
  jne .dep                                        ; type's scale and offset (.dep)
  vmovaps xmm0, [af_c]                            ; R, G, B, A: their components (0 for none),
  vpermilps xmm0, xmm0, [af_perm]                 ; through each channel's scale and bias, then
  vandps xmm0, xmm0, [af_pmask]                   ; 12 bits: min(4095, floor(v 4096)), 0 below
  vmulps xmm0, xmm0, [af_s]
  vaddps xmm0, xmm0, [af_b]
  cmp dword [af_map], 0
  je .nomap
  vmovaps [af_c], xmm0                            ; MAP_COLOR, as the GEs (CONFIRMED from ge.u's
  lea r8, [af_c]                                  ; code): v clamped to [0, 1] by its bits (sub_
  lea r9, [af_msz]                                ; FFE7BA9C: the sign bit 0, above 1.0 1.0, a NaN
  lea r10, [af_moff]                              ; too), the entry trunc((double) ((entries - 1)
  mov r11, [af_mtab]                              ; v, single) + 1/2) (sub_FFEBA630), the map's word
  xor ecx, ecx                                    ; (sub_FFEB91E0; past the table 0)
  cmp dword [af_map], 1
  jne .imap
.map:
  mov eax, [r8 + rcx*4]
  test eax, eax
  jns .mpos
  xor eax, eax
.mpos:
  cmp eax, 0x3f800000
  jbe .mv
  mov eax, 0x3f800000
.mv:
  vmovd xmm1, eax
  vmulss xmm1, xmm1, [r9 + rcx*4]
  vcvtss2sd xmm1, xmm1, xmm1
  vaddsd xmm1, xmm1, [d_pm_half]
  vcvttsd2si eax, xmm1
  add eax, [r10 + rcx*4]
  xor edx, edx
  cmp eax, PM_WORDS
  jae .mput
  mov edx, [r11 + rax*4]
.mput:
  mov [r8 + rcx*4], edx
  inc ecx
  cmp ecx, 4
  jb .map
  jmp .mapped
.imap:                                            ; IRIS GL's (CONFIRMED by venice JIT under the
  mov eax, [r8 + rcx*4]                           ; microcode of IRIX 5.3, 6.2 and 6.5.22): v
  cmp dword [af_map], 2                           ; clamped the same way by PT_MAP_CLAMP alone, the
  jne .iv                                         ; entry the low 16 bits, signed, of 4095 v + 2^23,
  test eax, eax                                   ; each step single-precision: past a table
  jns .ipos                                       ; (PT_MAP_ENABLE) it is in the next one, or the
  xor eax, eax                                    ; one before; past all four 0 (the GEs': other
.ipos:                                            ; memory)
  cmp eax, 0x3f800000
  jbe .iv
  mov eax, 0x3f800000
.iv:
  vmovd xmm1, eax
  vmulss xmm1, xmm1, [f_4095]
  vaddss xmm1, xmm1, [f_pmi23]
  vmovd eax, xmm1
  movsx eax, ax
  add eax, [r10 + rcx*4]
  xor edx, edx
  cmp eax, PMI_WORDS
  jae .iput
  mov edx, [r11 + rax*4]
.iput:
  mov [r8 + rcx*4], edx
  inc ecx
  cmp ecx, [af_mn]
  jb .imap
.mapped:
  vmovaps xmm0, [af_c]
.nomap:
  cmp dword [af_hmode], 0                         ; (af_hm's pass: the pixel counted)
  je .nohm
  call hm_px
.nohm:
  vmulps xmm0, xmm0, [f4_af4096]
  vroundps xmm0, xmm0, 1
  vxorps xmm1, xmm1, xmm1
  vmaxps xmm0, xmm0, xmm1                         ; (a NaN: 0)
  vminps xmm0, xmm0, [f4_af4095]
  vcvttps2dq xmm0, xmm0
  vmovd eax, xmm0                                 ; the record's words: R | G << 12 | B << 24,
  vpextrd ecx, xmm0, 1                            ; B >> 8 | A << 4
  shl ecx, 12
  or eax, ecx
  vpextrd edx, xmm0, 2
  mov ecx, edx
  shl ecx, 24
  or eax, ecx
  shr edx, 8
  vpextrd ecx, xmm0, 3
  shl ecx, 4
  or edx, ecx
  mov [rdi], eax
  mov [rdi + 4], edx
.pnext:
  add rdi, 8
  dec r14d
  jnz .pix
  pop r15
  pop r14
  pop r13
  pop r12
  pop rdi
  pop rsi
  pop rbx
  ret
.dep:                                             ; d clamped to [0, 1], a NaN 0 (GL's final
  vmovss xmm0, [af_c]                             ; conversion), as a float in the pixel's first
  vmulss xmm0, xmm0, [af_s]                       ; word
  vaddss xmm0, xmm0, [af_b]
  vxorps xmm1, xmm1, xmm1
  vmaxss xmm0, xmm0, xmm1
  vminss xmm0, xmm0, [f_one]
  vmovss [rdi], xmm0
  mov dword [rdi + 4], 0
  jmp .pnext

; af_zoom(h ecx): hgl_lrectf's image (af_w pixels a row, h rows) under glPixelZoom / rectzoom (u.hi
; 84) in an OpenGL context, its start on the screen in af_s0 (the raster position + 1/2 + 3/2048,
; the sum single-precision, plus the window's origin).  The float path's own rule, not u.hi 8B's
; (lr_zoom) nor IRIS GL's (hgl_lrectf), the JIT's: CONFIRMED by injection into bt2's state
; (2026-12-03: 8 x 4 images at 1.5, 1.3, 0.5, -0.5 x -0.3, x -1, -1.5, -2, y -1.5, -2.5, -3.7, each
; at seven places a quarter pixel apart; 16 x 2 at 2): with b(i) = floor(s + z i) in double, pixel
; (row) i fills b(i) .. b(i + 1) - 1, or b(i + 1) .. b(i) - 1 under a negative zoom (mirrored, from
; one left of or below s; whole -z pixels: -2 is widened, unlike u.hi 8B's), none where the two are
; equal; no pixel past the row (a width of 16 is 16 at 2).  Each row one Image record, its pixels
; repeated in [20] (ir_rows), its columns' pixels from lz_map; through the screen mask and the
; screen.  An image left of the screen isn't checked (8B's are: lr_zoom)
af_zoom:
  push rbx
  push rsi
  push rdi
  push r12
  push r13
  push r14
  push r15
  sub rsp, 32
  mov r12d, ecx                                   ; h
  mov ecx, [af_w]                                 ; the columns (zm_cols)
  call zm_cols
  test edx, edx
  jle .out
  call ir_common
  test eax, eax
  jz .out
  mov ecx, [af_w]                                 ; each one's pixel (zm_map)
  mov edx, ecx
  xor r8d, r8d
  call zm_map
  xor r15d, r15d                                  ; j: the image's row from the bottom
  xor ecx, ecx
  mov edx, 8
  call af_at
  mov r13d, eax                                   ; b(j)
.row:
  lea ecx, [r15 + 1]
  mov edx, 8
  call af_at
  mov r14d, eax                                   ; b(j + 1)
  mov ecx, r13d                                   ; its rows (zm_rows)
  mov edx, eax
  call zm_rows
  test eax, eax
  jz .next
  mov ecx, r15d                                   ; its data: row j, or h - 1 - j with PM_TTOB
  mov rbx, [gcur]
  cmp dword [rbx + gls.ttob], 0
  je .bu
  lea ecx, [r12 - 1]
  sub ecx, r15d
.bu:
  call af_row
  call img_row
.next:
  mov r13d, r14d
  inc r15d
  cmp r15d, r12d
  jb .row
.out:
  mov qword [ir_map], 0
  mov dword [ir_rows], 0
  add rsp, 32
  pop r15
  pop r14
  pop r13
  pop r12
  pop rdi
  pop rsi
  pop rbx
  ret

; af_at(i ecx, axis rdx: 0 x, 8 y) -> eax = floor(s + z i), s from af_s0, z the zoom (gls.zd),
; within +-2^24 (a NaN to -2^24): where a zoomed image's or copy's pixel or row i starts by GL's
; rule.  Clobbers only eax, xmm1
af_at:
  vcvtsi2sd xmm1, xmm1, ecx
  mov rax, [gcur]
  vmulsd xmm1, xmm1, [rax + rdx + gls.zd]
  lea rax, [af_s0]
  vaddsd xmm1, xmm1, [rax + rdx]
  vroundsd xmm1, xmm1, xmm1, 1
  vmaxsd xmm1, xmm1, [d_af_lo]
  vminsd xmm1, xmm1, [d_af_hi]
  vcvttsd2si eax, xmm1
  ret

; af_rp(gls *rcx) -> xmm0 = the raster position + 1/2 + 3/2048, the sum single-precision within
; +-2^20 (a NaN to the lower bound), in lanes 0 and 1, and af_s0 = that plus the window's origin,
; in double: where an OpenGL image or copy starts on the screen, unrounded (hgl_lrectf, hgl_lrect's
; zoomed u.hi 8B, hgl_cpgo).  Clobbers xmm1, xmm2
af_rp:
  vmovss xmm0, [rcx + gls.rpfx]
  vinsertps xmm0, xmm0, [rcx + gls.rpfy], 0x10
  vaddps xmm0, xmm0, [f4_rphalf]
  vmaxps xmm0, xmm0, [rp_min]
  vminps xmm0, xmm0, [rp_max]
  vcvtps2pd xmm1, xmm0
  vcvtsi2sd xmm2, xmm2, dword [rcx + gls.wx]
  vaddsd xmm2, xmm2, xmm1
  vmovsd [af_s0], xmm2
  vunpckhpd xmm1, xmm1, xmm1
  vcvtsi2sd xmm2, xmm2, dword [rcx + gls.wy]
  vaddsd xmm2, xmm2, xmm1
  vmovsd [af_s0 + 8], xmm2
  ret

; zm_rows(b0 ecx, b1 edx) -> eax = 1 when rows b0 .. b1 - 1 (b1 .. b0 - 1 when b1 < b0: a negative
; zoom's) have some inside the screen mask's rows and the screen (ROWCLIP), ir_y the first of
; those and ir_rows how many; 0 for none.  zm_clip(first ecx, last edx) the same for rows first ..
; last.  Clobber ecx, edx
zm_rows:
  cmp ecx, edx
  jle .o
  xchg ecx, edx
.o:
  dec edx
zm_clip:
  ROWCLIP ecx, edx, .none
  mov [ir_y], ecx
  sub edx, ecx
  inc edx
  mov [ir_rows], edx
  mov eax, 1
  ret
.none:
  xor eax, eax
  ret

; zm_cols(w ecx) -> ecx, edx: the screen columns of a zoomed image or copy w pixels wide by GL's
; rule (af_zoom, IRIS GL's unzoomed copy: hgl_cpgo), b(0) .. b(w) - 1, either way round (af_at),
; the first and how many (none when <= 0).  Clobbers eax, r8, xmm1
zm_cols:
  sub rsp, 40
  mov r8d, ecx
  xor ecx, ecx
  xor edx, edx
  call af_at
  mov ecx, r8d
  mov r8d, eax                                    ; b(0)
  xor edx, edx
  call af_at                                      ; b(w)
  mov ecx, r8d
  mov edx, eax
  cmp ecx, edx
  jle .o
  xchg ecx, edx
.o:
  sub edx, ecx
  add rsp, 40
  ret

; zm_map(w ecx, w' edx, mirror r8d) -> eax = e0, edx = e1: a zoomed image's or copy's columns'
; pixels (af_zoom, oz_zoom, hgl_cpgo), column ir_xa + j's in lz_map[j], ir_map pointing at it.
; Step i of w' (a row's w pixels, and with oz_span's w' = w + 1 the one past it) fills columns b(i)
; .. b(i + 1) - 1, or b(i + 1) .. b(i) - 1 under a negative zoom (af_at), those inside ir_xa ..
; ir_xb: pixel i, w - 1 - i when mirror isn't 0 (hgl_cpgo's negative zoom: the GEs' copy isn't
; mirrored), -1 past the row, whose columns are e0 .. e1 (none while e0 > e1).  Clobbers the
; volatile registers
zm_map:
  push rbx
  push rsi
  push rdi
  push r12
  push r13
  push r14
  sub rsp, 40
  mov r12d, ecx                                   ; w
  mov r13d, edx                                   ; w'
  mov ebx, r8d
  mov r10d, 0x7fffffff                            ; e0 .. e1
  mov r11d, 0x80000000
  mov rdi, [lz_map_ptr]
  xor esi, esi                                    ; i
  xor ecx, ecx
  xor edx, edx
  call af_at
  mov r8d, eax                                    ; b(i)
.mx:
  lea ecx, [rsi + 1]
  xor edx, edx
  call af_at
  mov r9d, eax                                    ; b(i + 1)
  mov ecx, r8d                                    ; (columns ecx .. edx - 1)
  mov edx, eax
  cmp ecx, edx
  jle .mo
  xchg ecx, edx
.mo:
  cmp ecx, [ir_xa]
  cmovl ecx, [ir_xa]
  mov eax, [ir_xb]
  inc eax
  cmp edx, eax
  cmovg edx, eax
  mov r14d, esi                                   ; its pixel
  test ebx, ebx
  jz .mi
  lea r14d, [r12 - 1]
  sub r14d, esi
.mi:
  cmp esi, r12d
  jb .mf
  mov r14d, -1
  cmp ecx, edx
  jge .mf
  mov r10d, ecx
  lea r11d, [rdx - 1]
.mf:
  cmp ecx, edx
  jge .mn
  mov eax, ecx
  sub eax, [ir_xa]
  mov [rdi + rax*4], r14d
  inc ecx
  jmp .mf
.mn:
  mov r8d, r9d
  inc esi
  cmp esi, r13d
  jb .mx
  mov [ir_map], rdi
  mov eax, r10d
  mov edx, r11d
  add rsp, 40
  pop r14
  pop r13
  pop r12
  pop rdi
  pop rsi
  pop rbx
  ret

; oz_zoom(u32 *words rcx, n edx, h r8d, a row's bits r9d): hgl_lrect's OpenGL image (u.hi 8B;
; ir_fmt, ir_kind, ir_bpp, ir_ord and ir_swap set, row k's pixel 0 at bit word 7's skip + k r9d of
; word 16 on) under glPixelZoom, its start on the screen in af_s0 (the raster position + 1/2 +
; 3/2048, as the float path's).  IRIX 6.2's GEs, from the JIT's raster words for probes pz1 (8 x 2
; images at zooms -2.5 .. 2 each way), pz2 (16 and 48 wide) and pz4 (16 .. 128 wide, 9 rows),
; INFERRED:
; - GL's rule, b(i) = floor(s + z i) (af_at): z > 0, pixel or row i fills b(i) .. b(i + 1) - 1;
;   z < 0, b(i + 1) .. b(i) - 1 (mirrored about s, widened as a positive zoom is: IRIS GL's
;   lrectwrite keeps its own rule on 6.2, lr_zoom, probe pz3).
; - The span and the pixel past each row as oz_span gives them: when w is a multiple of 16 the GEs
;   step w + 1 pixels a row, the one past it the GEs' ring's word (oz_ring): a pixel of this row or
;   an earlier one, or the ring's own word (ir_xw).  It shows only where the span reaches it (since
;   2026-12-15 not at x1: oz_span).
; - Rows by GL's rule, h of them (no extra row), the data's first row the bottom.
; A zoom of 0 or NaN either way draws nothing (GL's: gls.zcls ZM_NONE).  The columns' pixels from
; zm_map, the rows oz_rows': each row one Image record (its rows in [20], ir_rows), through the
; screen mask and the screen; a row whose word past it is a pixel two: the row's own columns
; (oz_split), then that pixel's from its row (oz_extra).  Clobbers the volatile registers
oz_zoom:
  push rbx
  push rsi
  push rdi
  sub rsp, 32
  mov rax, [gcur]                                 ; x or y 0 or NaN: nothing
  cmp dword [rax + gls.zcls], ZM_NONE
  je .out
  mov [oz_words], rcx
  mov [oz_n], edx
  mov [oz_rbits], r9d
  mov esi, r8d                                    ; h
  mov edi, [rcx]                                  ; w, and the span: w' pixels a row, ir_xw
  mov ecx, edi
  call oz_span
  mov ebx, eax
  test edx, edx
  jle .out
  call ir_common
  test eax, eax
  jz .out
  mov ecx, edi                                    ; the columns' pixels (zm_map)
  mov edx, ebx
  xor r8d, r8d
  call zm_map
  mov r8d, eax                                    ; and the rows (oz_rows)
  mov r9d, edx
  mov ecx, esi
  mov edx, edi
  mov dword [oz_kind], 0
  call oz_rows
.out:
  mov qword [ir_map], 0
  mov dword [ir_rows], 0
  add rsp, 32
  pop rdi
  pop rsi
  pop rbx
  ret

; oz_rows(steps ecx, w edx, e0 r8d, e1 r9d): the rows of a zoomed OpenGL image (oz_zoom, oz_kind
; 0) or copy (hgl_cpgo, oz_kind 1) w pixels wide, its columns in ir_xa .. ir_xb and ir_map
; (zm_map), the pixel past each row in columns e0 .. e1 (none while e0 > e1).  Step j fills rows
; b(j) .. b(j + 1) - 1 by GL's rule (zm_rows), one record of ir_rows rows from its source row
; (.src); the pixel past the row is the GEs' ring's (oz_ring): a pixel of this step's row or an
; earlier one, drawn from that row after the row's own columns (oz_split, oz_extra), or the ring's
; own word, an image's in the row's record (the map's -1, ir_xw), a copy's a value (black) after
; the row's columns, as the JIT's raster model takes a word without a reference's 0xFFE (gt6's
; GLperf pix 75: venice JIT's raster words).  Clobbers the volatile registers
oz_rows:
  push rbx
  push rsi
  push rdi
  push r12
  push r13
  push r14
  push r15
  sub rsp, 48
  mov r12d, ecx                                   ; the steps
  mov r13d, edx                                   ; w
  mov [rsp + 32], r8d                             ; e0 .. e1
  mov [rsp + 36], r9d
  mov rbx, [gcur]
  xor r15d, r15d                                  ; j
  xor ecx, ecx
  mov edx, 8
  call af_at
  mov r14d, eax                                   ; b(j)
.row:
  lea ecx, [r15 + 1]
  mov edx, 8
  call af_at
  mov esi, eax                                    ; b(j + 1)
  mov ecx, r14d
  mov edx, eax
  call zm_rows
  test eax, eax
  jz .next
  mov ecx, r15d
  call .src
  test eax, eax
  jz .next
  mov eax, [rsp + 32]                             ; the pixel past the row
  cmp eax, [rsp + 36]
  jg .one
  mov ecx, r15d
  mov edx, r13d
  call oz_ring
  test eax, eax
  jns .ring
  cmp dword [oz_kind], 0
  je .one
.ring:
  mov [rsp + 40], eax
  mov [rsp + 44], edx
  mov ecx, [rsp + 32]
  mov edx, [rsp + 36]
  call oz_split
  mov ecx, [rsp + 40]
  test ecx, ecx
  js .own
  call .src
  mov ecx, [rsp + 32]
  mov edx, [rsp + 36]
  mov r8d, [rsp + 44]
  call oz_extra
  jmp .next
.own:
  xor eax, eax                                    ; (a value; an index in colour-index mode)
  cmp dword [rbx + gls.rgb], 0
  sete al
  mov [ir_kind], eax
  mov ecx, [rsp + 32]
  mov edx, [rsp + 36]
  mov r8d, -1
  call oz_extra
  mov dword [ir_kind], IMAGE_REF
  jmp .next
.one:
  call img_row
.next:
  mov r14d, esi
  inc r15d
  cmp r15d, r12d
  jb .row
  add rsp, 48
  pop r15
  pop r14
  pop r13
  pop r12
  pop rdi
  pop rsi
  pop rbx
  ret
.src:                                             ; step ecx's source row -> eax 0 for none
  cmp dword [oz_kind], 0
  jne .refs
  mov r8, [oz_words]                              ; an image's: the data's row ecx, its first bit
  FIELD eax, [r8 + 7*4], 16, 0xff                 ; word 7's skip then ecx rows of oz_rbits from
                                                  ; word 16 (ir_bit, ir_src, ir_nw), none past the
                                                  ; words
  mov edx, ecx
  mov r9d, [oz_rbits]
  imul rdx, r9
  add rdx, rax
  mov eax, edx
  and eax, 31
  mov [ir_bit], eax
  shr rdx, 5
  add rdx, 16
  mov r9d, [oz_n]
  cmp rdx, r9
  jae .src0
  lea rax, [r8 + rdx*4]
  mov [ir_src], rax
  mov eax, r9d
  sub eax, edx
  mov [ir_nw], eax
  mov eax, 1
  ret
.src0:
  xor eax, eax
  ret
.refs:                                            ; a copy's: its source row as references
  test dword [rbx + gls.zoomy], 0x80000000        ; (cp_refs), step ecx's, or h - 1 - it under a
  jz .rf                                          ; negative zoom (the GEs': not mirrored)
  neg ecx
  lea ecx, [r12 + rcx - 1]
.rf:
  mov edx, r13d
  sub rsp, 40
  call cp_refs
  add rsp, 40
  mov eax, 1
  ret

; oz_span(w ecx) -> ecx, edx: the screen columns of a zoomed OpenGL image (oz_zoom) or copy
; (hgl_cpgo) w pixels wide, the first and how many (none when <= 0), and eax = w', the pixels the
; GEs step a row: w + 1 when w is a multiple of 16 (IRIS GL's lrectwrite's too: lr_zoom), the one
; past the row's word the GEs' ring's (oz_ring), ir_xw = the ring's own word, the float w in bits
; 47:16 (0x4180 for 16, 0x4240 for 48, 0x4280 for 64: black, A 0x418 / 0x424 / 0x428; the bits
; below 32 are a GUESS for w of more than 8 significant bits).  The span, the raster's x0 to x1,
; x1 not included (raster.c's rule both ways): x > 0, b(0) .. b(0) + T - 1, T = trunc(w x + 0.5);
; x < 0, b(0) - 1 down to b(0) - T.  So the pixel past the row shows only where b(w) and T round
; apart, its columns starting inside the span (until 2026-12-15 the raster models drew x1 under
; x > 0, b(0) + T, and it showed there: pz2's); the columns past the pixels' (b(w')) get no Load
; Data word and aren't written.  The rounding is fitted to integer w |x| (pz1, pz2: all of GLperf's
; zooms) and a GUESS for others (lrectwrite's: lz_pt, the product single-precision).  af_s0 set.
; Clobbers the volatile registers
oz_span:
  push rbx
  push rsi
  push rdi
  sub rsp, 32
  vcvtsi2ss xmm0, xmm0, ecx                       ; the ring's own word: the float w << 16
  vmovd eax, xmm0
  mov edx, eax
  shl edx, 16
  mov [ir_xw], edx
  shr eax, 16
  mov [ir_xw + 4], eax
  lea esi, [rcx + 1]                              ; w': w + 1 when w is a multiple of 16
  test ecx, 15
  cmovnz esi, ecx
  mov rax, [gcur]                                 ; T = trunc(w |x| + 0.5)
  vmovss xmm0, [rax + gls.zoomx]
  vandps xmm0, xmm0, [abs_mask]
  call lz_pt
  mov edi, eax
  xor ecx, ecx
  xor edx, edx
  call af_at
  mov ebx, eax                                    ; b(0)
  mov ecx, esi
  xor edx, edx
  call af_at                                      ; b(w')
  mov rcx, [gcur]
  vmovss xmm0, [rcx + gls.zoomx]
  vxorps xmm1, xmm1, xmm1
  vucomiss xmm0, xmm1
  jb .neg
  lea edx, [rbx + rdi - 1]                        ; x > 0: b(0) .. min(b(0) + T - 1, b(w') - 1)
  dec eax
  cmp edx, eax
  cmovg edx, eax
  mov ecx, ebx
  jmp .n
.neg:
  mov ecx, ebx                                    ; x < 0: max(b(0) - T, b(w')) .. b(0) - 1
  sub ecx, edi
  cmp ecx, eax
  cmovl ecx, eax
  lea edx, [rbx - 1]
.n:
  sub edx, ecx
  inc edx
  mov eax, esi
  add rsp, 32
  pop rdi
  pop rsi
  pop rbx
  ret

; oz_ring(k ecx, w edx) -> eax = the row whose pixel edx the GEs send past row k of a zoomed
; OpenGL image or copy w pixels wide (oz_span: w a multiple of 16), -1 for the ring's own word
; (ir_xw).  IRIX 6.2's GEs keep the rows' words in a ring of 128 (8 slots of 16), each row taking
; w / 16 + 1 slots, its pixels in the first w / 16 from where the row before ended, the word past
; the row read from the next slot's first word, which no pixel of this row writes: the last
; pixel that went there, or the ring's own word while none has in this image (INFERRED from probe
; pz4, u.hi 8B images at zoom (2, 1), 9 rows each: 16, 48 and 112 wide the ring's own word in
; every row, 32 rows 0 and 1 its own and row k - 2's pixel 0 after, 64 row k - 1's 16, 80 row
; k - 1's 48, 96 row k - 1's 80, each row 0 its own; 128 its own row's 0; two 32 wide images in a
; row the same, so each image starts the ring afresh; and gt6's GLperf pix 75, glDrawPixels and
; glCopyPixels 64 wide at (2, 1.5): row k - 1's 16).  Rows are the GEs' steps, row 0 the first
; sent; past 128 wide a row goes round the ring, and its last pixel in the slot is taken (GUESS:
; pz4's widest is 128).  Clobbers r8-r11
oz_ring:
  mov r8d, edx
  shr r8d, 4                                      ; cw = w / 16, st = cw + 1 slots a row
  lea r9d, [r8 + 1]
  mov eax, ecx                                    ; the slot read past row k: k st + cw
  imul eax, r9d
  add eax, r8d
  and eax, 7
  xor r10d, r10d                                  ; rows k, k - 1 .. k - 7 (the slots repeat after
.r:                                               ; 8 rows)
  mov r11d, ecx
  sub r11d, r10d
  jl .own
  mov edx, r11d                                   ; m0: that slot from row r's first
  imul edx, r9d
  neg edx
  add edx, eax
  and edx, 7
  cmp edx, r8d
  jb .hit
  inc r10d
  cmp r10d, 8
  jb .r
.own:
  mov eax, -1
  ret
.hit:
  mov eax, r8d                                    ; row r's last slot of 16 pixels there: m0 + 8 n,
  dec eax                                         ; its first pixel
  sub eax, edx
  and eax, -8
  add edx, eax
  shl edx, 4
  mov eax, r11d
  ret

; oz_split(e0 ecx, e1 edx): img_row for the columns of ir_xa .. ir_xb outside e0 .. e1 (the pixel
; past the row's, at one end of it: oz_rows); ir_xa, ir_xb and ir_map kept.  Clobbers the
; volatile registers
oz_split:
  push rbx
  push rsi
  push rdi
  sub rsp, 32
  mov ebx, [ir_xa]
  mov esi, [ir_xb]
  mov rdi, [ir_map]
  cmp ecx, ebx
  jle .head
  dec ecx                                         ; at the row's end: xa .. e0 - 1
  cmp ecx, esi
  cmovg ecx, esi
  mov [ir_xb], ecx
  call img_row
  jmp .out
.head:
  inc edx                                         ; at its start: e1 + 1 .. xb
  cmp edx, esi
  jg .out
  mov [ir_xa], edx
  sub edx, ebx
  lea rax, [rdi + rdx*4]
  mov [ir_map], rax
  call img_row
.out:
  mov [ir_xa], ebx
  mov [ir_xb], esi
  mov [ir_map], rdi
  add rsp, 32
  pop rdi
  pop rsi
  pop rbx
  ret

; oz_extra(e0 ecx, e1 edx, pixel r8d): img_row for columns e0 .. e1 of ir_xa .. ir_xb (ir_map's
; entries there -1), each column the source's pixel r8d (-1: the record words ir_xw); the entries
; -1 again after, and ir_xa, ir_xb and ir_map kept.  Clobbers the volatile registers
oz_extra:
  push rbx
  push rsi
  push rdi
  push r12
  push r13
  sub rsp, 32
  mov ebx, [ir_xa]
  mov esi, [ir_xb]
  mov rdi, [ir_map]
  cmp ecx, ebx
  cmovl ecx, ebx
  cmp edx, esi
  cmovg edx, esi
  cmp ecx, edx
  jg .out
  mov [ir_xa], ecx
  mov [ir_xb], edx
  mov eax, ecx
  sub eax, ebx
  lea r12, [rdi + rax*4]                          ; the map at e0
  mov [ir_map], r12
  sub edx, ecx
  mov r13d, edx
.f:
  mov [r12 + rdx*4], r8d
  dec edx
  jns .f
  call img_row
.b:
  mov dword [r12 + r13*4], -1
  dec r13d
  jns .b
.out:
  mov [ir_xa], ebx
  mov [ir_xb], esi
  mov [ir_map], rdi
  add rsp, 32
  pop r13
  pop r12
  pop rdi
  pop rsi
  pop rbx
  ret

; dpt_colour(xmm0: R, G, B, A) -> xmm0: the colour ge.u gives a depth image's points in RGB mode,
; from the raster colour, as a vertex's 0..1 (INFERRED 2026-12-08 from 6.2's ge.u and venice JIT's
; replays: docs/re/hle-opengl.md "The depth images' colour").  The vertex table holds c x 4095, a
; float32 product (c clamped to [0, 1] here, as gl.vert's); the image's span routine (sub_FFEB7F88)
; multiplies it by 4096.0, an image component's scale in RGB mode, and stores it with GEF code 0x14,
; 10 fraction bits rounded half up and 13 integer bits that wrap, whose integer part n the raster
; takes, 4096 to 8191 as 4095 (raster.c flat_colour): n = floor(4095 c x 4096 + 1/2048) mod 8192,
; at most 4095 (0 and 1 as GL's, 0.3 and 0.7 as 2048, 0.25 as 4095).  Returns n / 4095, which
; gl.vert's floor(c x 4095 + 1/2048) gives back as n.  Clobbers xmm1
dpt_colour:
  vxorps xmm1, xmm1, xmm1
  vmaxps xmm0, xmm0, xmm1
  vminps xmm0, xmm0, [f4_acp1]
  vmulps xmm0, xmm0, [f4_af4095]                  ; the vertex table's 4095 c
  vmulps xmm0, xmm0, [f4_af4096]                  ; x 4096 (exact)
  vroundps xmm1, xmm0, 1                          ; its integer part; the fraction (exact) rounds up
  vsubps xmm0, xmm0, xmm1                         ; into it from 1 - 2^-11 (a lane of all ones, -1)
  vcmpps xmm0, xmm0, [f4_dpcar], 13
  vcvttps2dq xmm1, xmm1                           ; (below 2^24)
  vpsubd xmm1, xmm1, xmm0
  vpand xmm1, xmm1, [i4_8191]                     ; 13 bits, 4096 and up 4095
  vpminsd xmm1, xmm1, [i4_acfff]
  vcvtdq2ps xmm0, xmm1
  vdivps xmm0, xmm0, [f4_af4095]
  ret

; af_dpts(h ecx): hgl_lrectf's depth image (af_dep: GL_DEPTH_COMPONENT, OpenGL's), its start on
; the screen in af_s0: each pixel a point (kind 2, one pixel each, an identity matrix: rec_glyph 2,
; rec_clip) at each screen pixel it fills, as af_zoom places pixels (b(i) = floor(s + z i), z 1
; unzoomed), through the screen mask and the screen.  A point: the pixel's centre, z = 2 d - 1 (the
; context's depth range then maps it, as its depth reads map back: hle-opengl.md "u.hi 8A"), ge.u's
; colour from the raster colour (dpt_colour), unlit, and the raster position's texture coordinate
; through the texture matrix (GL's: texgen's not taken), so the context's depth and stencil tests,
; its texture, fog by the pixel's depth (the RE's table fog), the alpha test, blending, the logic op
; and the masks (rec_flush's blocks) apply as to any point.  The GEs draw such an image as
; edge-function spans with a depth (register 0x21, code 0x18) and that colour (gt3's drawdepth:
; white, from the white raster colour glPopAttrib leaves; its depths the default range's near + d
; (far - near) to within 2^7 of 2^32; INFERRED), which both raster models draw through the fragment
; stage (docs/re-raster.md "Edge primitives' fragments").  Clobbers the volatile registers
af_dpts:
  push rbx
  push rsi
  push rdi
  push r12
  push r13
  push r14
  push r15
  sub rsp, 48
  mov r12d, ecx                                   ; h
  mov rbx, [gcur]
  lea rsi, [pl_tmp]                               ; the screen mask (pl_tmp's [8..11])
  call placed
  test eax, eax
  jz .out
  call rec_flush                                  ; (1, 1 unzoomed: af_at's b(i) = x0 + i)
  mov dword [rec_prim], 2
  mov dword [rec_clip], 1
  mov dword [rec_glyph], 2
  vmovups xmm0, [rbx + gls.rpcol]                 ; the point: ge.u's colour from the raster
  call dpt_colour                                 ; colour (dpt_colour: RGB mode, hgl_lrectf's),
  vmovups [gf_v + 16], xmm0                       ; no normal, unlit (word 11 1.0), w 1
  vxorps xmm0, xmm0, xmm0
  vmovups [gf_v + 32], xmm0
  mov eax, [f_one]
  mov [gf_v + 44], eax
  mov [gf_v + 12], eax
  vmovups xmm0, [rbx + gls.rptc]                  ; its texture words: the raster position's
  vmovups [gf_v + 48], xmm0                       ; coordinate (tc_words)
  cmp dword [rbx + gls.ton], 0
  je .tc
  vmovups [tg_c], xmm0
  call tc_words
  vmovups xmm0, [cv + 48]
  vmovups [gf_v + 48], xmm0
.tc:
  xor r15d, r15d                                  ; j: the image's row from the bottom
.row:
  mov ecx, r15d                                   ; its rows on the screen: b(j) .. b(j + 1) - 1,
  mov edx, 8                                      ; either way round
  call af_at
  mov r13d, eax
  lea ecx, [r15 + 1]
  mov edx, 8
  call af_at
  mov r14d, eax
  cmp r13d, r14d
  jle .ro
  xchg r13d, r14d
.ro:
  dec r14d                                        ; rows r13d .. r14d, inside the mask and the
  ROWCLIP r13d, r14d, .rnext                      ; screen
  mov [rsp + 32], r13d                            ; (the rows, kept across af_row)
  mov [rsp + 36], r14d
  mov ecx, r15d                                   ; its data: row j, or h - 1 - j with PM_TTOB
  cmp dword [rbx + gls.ttob], 0
  je .bu
  lea ecx, [r12 - 1]
  sub ecx, r15d
.bu:
  call af_row
  xor esi, esi                                    ; i: the image's pixel
.pix:
  mov ecx, esi                                    ; its columns b(i) .. b(i + 1) - 1, inside the
  xor edx, edx                                    ; mask and the screen
  call af_at
  mov edi, eax
  lea ecx, [rsi + 1]
  xor edx, edx
  call af_at
  cmp edi, eax
  jle .co
  xchg edi, eax
.co:
  dec eax
  COLCLIP edi, eax, ecx
  mov [rsp + 40], eax                             ; (the last column)
  cmp edi, eax
  jg .pnext
  mov rax, [af_px_ptr]                            ; z = 2 d - 1
  vmovss xmm0, [rax + rsi*8]
  vaddss xmm0, xmm0, xmm0
  vsubss xmm0, xmm0, [f_one]
  vmovss [gf_v + 8], xmm0
.col:
  mov eax, edi                                    ; x: 2 (sx - wx + 1/2 - vx) / vw - 1
  sub eax, [rbx + gls.wx]
  vcvtsi2ss xmm0, xmm0, eax
  vaddss xmm0, xmm0, [f_half]
  vsubss xmm0, xmm0, [rbx + gls.vp]
  vaddss xmm0, xmm0, xmm0
  vdivss xmm0, xmm0, [rbx + gls.vp + 8]
  vsubss xmm0, xmm0, [f_one]
  vmovss [gf_v], xmm0
  mov r13d, [rsp + 32]
.prow:
  mov eax, r13d                                   ; y the same way
  sub eax, [rbx + gls.wy]
  vcvtsi2ss xmm0, xmm0, eax
  vaddss xmm0, xmm0, [f_half]
  vsubss xmm0, xmm0, [rbx + gls.vp + 4]
  vaddss xmm0, xmm0, xmm0
  vdivss xmm0, xmm0, [rbx + gls.vp + 12]
  vsubss xmm0, xmm0, [f_one]
  vmovss [gf_v + 4], xmm0
  lea rcx, [gf_v]
  xor edx, edx
  call put_vertex
  inc r13d
  cmp r13d, [rsp + 36]
  jle .prow
  inc edi
  cmp edi, [rsp + 40]
  jle .col
.pnext:
  inc esi
  cmp esi, [af_w]
  jb .pix
.rnext:
  inc r15d
  cmp r15d, r12d
  jb .row
  call rec_flush
  mov dword [rec_glyph], 0
  mov dword [rec_clip], 0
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

; ── glCopyPixels (hle-opengl.md "u.hi 89: glCopyPixels") ─────────────────────────────────────────

; u.hi 89 (8 words) in a GL context's bank (gfx/hle.asm h_copy): OpenGL's glCopyPixels(x, y, w, h,
; GL_COLOR), libGLcore's {w, h, x, y, 0, 0, h - 1, w - 1}, x and y the window's (gt3's copypixels:
; venice JIT copies from there plus the window's origin, as a read reads); IRIS GL's rectcopy(x1,
; y1, x2, y2, nx, ny), libgl's {w, h, x1, y1, nx, ny, h - 1, w - 1}, all the window's (gt5's igl
; rectcopy: venice JIT copies from x1, y1 plus the window's origin to nx, ny plus it); the copy
; waits for u.hi FF (hgl_cpgo) -> eax = 1.  glCopyPixels' depth and stencil are glReadPixels and
; glDrawPixels in libGLcore (u.hi 87, u.hi 8A: copydepth), not this
hgl_copy:
  mov r8, [gcur]
  mov eax, 1
  cmp edx, 6
  jb .out
  mov r9d, [rcx]
  mov [cpg_w], r9d
  mov r9d, [rcx + 4]
  mov [cpg_h], r9d
  mov r9d, [rcx + 8]
  mov [cpg_sx], r9d
  mov r9d, [rcx + 12]
  mov [cpg_sy], r9d
  mov r9d, [rcx + 16]
  mov [cpg_dx], r9d
  mov r9d, [rcx + 20]
  mov [cpg_dy], r9d
  xor r9d, r9d
  cmp dword [r8 + gls.ogl], 0
  sete r9b
  mov [cpg_igl], r9d
  mov dword [cpg_on], 1
.out:
  ret

; u.hi 2A (5 words) in IRIX 6.2: {w, h, x, y, 0}: libGLcore's question before a glCopyPixels under
; glPixelZoom (gt3's copypixels at 2 x -1.5, GLperf's in gt5 and gt6), the copy's first five words.
; libGLcore waits for the answer, two words in the rdata page (gfx/hle.asm h_cpzoom; live run vl6,
; 2026-12-08: without it ogl waited for ever): 1, then 1 to copy (u.hi 7C, 7C, 89, FF: hgl_copy)
; or 0 to read the source by DMA and draw it (p.hi 11, u.hi 87, u.hi FF, p.hi 12, u.hi 8B: 8 of
; gt6's 25).  The GEs' rule (IRIX 6.2 ge.u's GE command 0x6D0, sub_FFEB9258, CONFIRMED from its
; code, with the CP's handler 0x40B2: a pipe sync, then x and y as floats, w and h as integers):
; 0 when the zoomed copy's destination overlaps its source in a bank both drawn and read, else 1:
; - the source: s0 = x + o, s1 = s0 + w - 1 (single precision), o the window's origin (the
;   context's + 0x6CA4, a float of its short); y the same;
; - the destination: d0 = the raster position (+ 0x5980) + the window's origin (0x32B0, a float),
;   rounded half away from zero (+-1/2 added in double, truncated); k = trunc(w |zx| - 1/2), w |zx|
;   in single precision then less 1/2 in double, zx glPixelZoom's (GE_RECTZOOM keeps |zx| at +
;   0x5840 and zx < 0 at + 0x57D8); d0 .. d0 + k, or d0 - k - 1 .. d0 - 1 for zx < 0; y the same
;   with h m for w, m (+ 0x1484) 2 under glEnable(GL_INTERLACE_SGIX, 0x8094), else 1;
; - 1 when s0 > d1 or d0 > s1 in x or in y; 1 as well when no drawn bank (0x338C of them in 0x33A4)
;   is the read bank (0x33D0).
; Here the window's origin is gls.wx / wy for both, as hgl_cpgo places the copy (INFERRED: the
; GEs' two words agree there), the raster position gls.rpfx / rpfy, m 1 (venice HLE doesn't
; interlace), the drawn banks gldraw_apply's and the read bank the read buffer's (hgl_rdmode's
; rule).  A NaN zoom: not known.  hgl_cpzoom(words rcx, count edx) -> eax = the second word
hgl_cpzoom:
  mov eax, 1
  cmp edx, 4
  jb .out
  push rbx
  push rsi
  sub rsp, 40
  mov rsi, rcx
  mov rbx, [gcur]
  mov ecx, [rbx + gls.nbuf]                       ; a drawn bank that is the read bank: both drawn,
  test ecx, ecx                                   ; or the one the bank read (FRONT the bank on
  jz .done                                        ; display, BACK the other; GL's default BACK when
  cmp ecx, 1                                      ; double buffered, else FRONT)
  jne .test
  mov ecx, [rbx + gls.gldisp]
  mov edx, [rbx + gls.glrd]
  cmp edx, 0x404
  je .rf
  cmp edx, 0x400
  je .rf
  cmp edx, 0x405
  je .rb
  cmp edx, 0x402
  je .rb
  test byte [rbx + gls.gldb], GDB_BACK
  jz .rf
.rb:
  xor ecx, 1
.rf:
  and ecx, 1
  cmp ecx, [rbx + gls.bank]
  jne .done
.test:
  vcvtsi2ss xmm0, xmm0, dword [rbx + gls.wx]      ; x: apart?
  vmovss xmm1, [rbx + gls.rpfx]
  vmovss xmm2, [rbx + gls.zoomx]
  mov ecx, [rsi + 8]
  mov edx, [rsi]
  call cz_axis
  test eax, eax
  jnz .done
  vcvtsi2ss xmm0, xmm0, dword [rbx + gls.wy]      ; y
  vmovss xmm1, [rbx + gls.rpfy]
  vmovss xmm2, [rbx + gls.zoomy]
  mov ecx, [rsi + 12]
  mov edx, [rsi + 4]
  call cz_axis
.done:
  add rsp, 40
  pop rsi
  pop rbx
.out:
  ret

; cz_axis(s ecx, n edx, origin xmm0, raster position xmm1, zoom xmm2) -> eax = 1 when the zoomed
; copy's destination is apart from its source along one axis (hgl_cpzoom: ge.u's arithmetic, step
; by step).  Clobbers r9, xmm0-xmm5
cz_axis:
  vcvtsi2ss xmm3, xmm3, ecx                       ; s0 = s + o
  vaddss xmm3, xmm3, xmm0
  vcvtsi2ss xmm4, xmm4, edx                       ; s1 = s0 + n - 1
  vaddss xmm4, xmm4, xmm3
  vsubss xmm4, xmm4, [f_one]
  vaddss xmm1, xmm1, xmm0                         ; d0 = p + o, rounded half away from zero
  vxorps xmm5, xmm5, xmm5
  vcomiss xmm1, xmm5
  vcvtss2sd xmm5, xmm5, xmm1
  ja .up
  vsubsd xmm5, xmm5, [d_half]
  jmp .rnd
.up:
  vaddsd xmm5, xmm5, [d_half]
.rnd:
  vcvttsd2si eax, xmm5
  vcvtsi2ss xmm1, xmm1, eax
  xor r9d, r9d                                    ; z < 0 (or not ordered): |z| = 0 - z
  vxorps xmm5, xmm5, xmm5
  vcomiss xmm2, xmm5
  jae .pos
  vsubss xmm2, xmm5, xmm2
  mov r9d, 1
.pos:
  vcvtsi2ss xmm5, xmm5, edx                       ; k = trunc(n |z| - 1/2)
  vmulss xmm5, xmm5, xmm2
  vcvtss2sd xmm5, xmm5, xmm5
  vsubsd xmm5, xmm5, [d_half]
  vcvttsd2si eax, xmm5
  test r9d, r9d
  jnz .neg
  vcvtsi2ss xmm5, xmm5, eax                       ; d1 = d0 + k
  vaddss xmm5, xmm5, xmm1
  jmp .cmp
.neg:
  vsubss xmm5, xmm1, [f_one]                      ; d1 = d0 - 1, d0 = d0 - (k + 1)
  inc eax
  vcvtsi2ss xmm2, xmm2, eax
  vsubss xmm1, xmm1, xmm2
.cmp:
  xor eax, eax                                    ; apart: s0 > d1 or d0 > s1
  vcomiss xmm3, xmm5
  ja .apart
  vcomiss xmm1, xmm4
  jbe .out
.apart:
  mov eax, 1
.out:
  ret

; hgl_cpgo() -> eax = 1 when u.hi FF carried out a GL context's copy (hgl_copy's), 0 when none
; waits (gfx/hle.asm h_pixgo).  The open record goes out first.  Nothing with an invalid raster
; position (GL), nor from IRIS GL's readsource(SRC_ZBUFFER) (not yet).  The source: the rectangle
; plus the window's origin, out of the read buffer (cp_snap: OpenGL's as hgl_rdmode takes it, the
; bank on display for FRONT, the other for BACK; IRIS GL's readsource bank), cut to the screen,
; kept by a Snap (so an overlapping copy comes out right).  Each row is one Image record of
; references to the Snap's pixels (field 0 the x, 0 for the popup planes; field 1 the y, field 2
; the x, field 3 0xFFE: as the GEs send them, and hx_go), its pixels repeated over the row's rows
; ([20]), through the screen mask, the screen, the draw buffers and the clip test (ir_common).
; - OpenGL: at the raster position as the float path places an image, af_s0 = position + 1/2 +
;   3/2048 (single precision) plus the window's origin, step i filling floor(s + z i) .. floor(s
;   + z (i + 1)) - 1, z glPixelZoom's (af_zoom's rule: hgl_lrectf), so a negative zoom places the
;   copy leftwards (downwards) as GL does; but the GEs don't mirror it as GL does: step i takes
;   source pixel i, or w - 1 - i under a negative zoom (row j, or h - 1 - j).  venice JIT's copy
;   pixel for pixel, unzoomed and zoomed (gt3, 2026-12-04: the GEs' Image records, at floor(rp +
;   1/2) of the source unzoomed; zoomed 2 x -1.5 in gt3, 2 x 1.5, 2 x -1.5, -2 x 1.5 and -2 x -1.5
;   injected, probes zc1-zc3: the rows and columns the same, the source's order not mirrored).
;   Zoomed, the columns are oz_span's, and with w a multiple of 16 the GEs step a pixel past each
;   row as for glDrawPixels (oz_zoom): its word the GEs' ring's (oz_ring), a reference from this
;   step or an earlier one (step k - 1's pixel 16 for gt6's GLperf pix 75, 64 wide at 2 x 1.5:
;   venice JIT's raster words), or the ring's own, a value (black, A the float w's bits 31:20)
;   that the JIT's raster model draws as one (no reference's 0xFFE), shown under x > 0.
; - IRIS GL (rectcopy): at nx, ny plus the window's origin; unzoomed, pixel i at nx + i (PM_TTOB
;   not heeded); zoomed, as lrectwrite places an image (lr_zoom, its rows the source's from the
;   bottom, from the top under PM_TTOB with y > 0, each row's references cp_refs', cp_zrow), with
;   the GEs' black pixel past a row 16 pixels long.  venice JIT's copy pixel for pixel (gt5's igl
;   rectcopy at 2 x 1.5; probe rc1, 2026-12-05: 1.4995, 0.5 x 0.75, 3.7 x 2.5, -2 x 1.5, 2 x -1.5,
;   -1, -2 x -1.5, 1.25 x 1.1, -0.5 x 1, 0 x 1, 15 x 13 sources, PM_TTOB).
; A source pixel off the screen (GL: undefined) takes the nearest the Snap kept
hgl_cpgo:
  xor eax, eax
  cmp dword [cpg_on], 0
  jne .go
  ret
.go:
  mov dword [cpg_on], 0
  push rbx
  push rsi
  push rdi
  push r12
  push r13
  push r14
  push r15
  sub rsp, 64
  call rec_flush
  mov rbx, [gcur]
  cmp dword [cpg_igl], 0
  jne .igl
  cmp dword [rbx + gls.rpv], 0
  je .done
  cmp dword [rbx + gls.rgb], 0                    ; RGBA pixels: no further under a histogram's
  je .size                                        ; or minmax's sink (pix_sink: GL's, GUESS for
  call pix_sink                                   ; the GEs)
  test eax, eax
  jnz .done
  jmp .size
.igl:
  cmp dword [rbx + gls.rbank], 0                  ; (IRIS GL from SRC_ZBUFFER: not yet)
  jl .done
.size:
  mov r12d, [cpg_w]                               ; r12d, r13d = w, h: 1 .. the screen's
  mov r13d, [cpg_h]
  test r12d, r12d
  jle .done
  test r13d, r13d
  jle .done
  mov eax, [g_recfg + recfg.w]
  cmp r12d, eax
  cmova r12d, eax
  mov eax, [g_recfg + recfg.h]
  cmp r13d, eax
  cmova r13d, eax
  mov eax, [cpg_sx]                               ; the source on the screen, and the box of it
  add eax, [rbx + gls.wx]                         ; on the screen: the Snap's
  mov [cpg_x], eax
  xor ecx, ecx
  cmp eax, ecx
  cmovl eax, ecx
  mov [cpg_box], eax
  mov eax, [cpg_x]
  lea eax, [rax + r12 - 1]
  mov ecx, [g_recfg + recfg.xmax]
  cmp eax, ecx
  cmovg eax, ecx
  mov [cpg_box + 8], eax
  cmp eax, [cpg_box]
  jl .done
  mov eax, [cpg_sy]
  add eax, [rbx + gls.wy]
  mov [cpg_y], eax
  xor ecx, ecx
  cmp eax, ecx
  cmovl eax, ecx
  mov [cpg_box + 4], eax
  mov eax, [cpg_y]
  lea eax, [rax + r13 - 1]
  mov ecx, [g_recfg + recfg.ymax]
  cmp eax, ecx
  cmovg eax, ecx
  mov [cpg_box + 12], eax
  cmp eax, [cpg_box + 4]
  jl .done

  cmp dword [cpg_igl], 0                          ; IRIS GL: the destination plus the window's
  je .glpos                                       ; origin, + 1/2 (p(i) = floor(i z + 1/2)), or
  cmp dword [rbx + gls.zcls], 0                   ; zoomed as lrectwrite is (lr_zoom)
  jne .izoom
  mov eax, [cpg_dx]
  add eax, [rbx + gls.wx]
  vcvtsi2sd xmm1, xmm1, eax
  vaddsd xmm1, xmm1, [d_half]
  vmovsd [af_s0], xmm1
  mov eax, [cpg_dy]
  add eax, [rbx + gls.wy]
  vcvtsi2sd xmm1, xmm1, eax
  vaddsd xmm1, xmm1, [d_half]
  vmovsd [af_s0 + 8], xmm1
  jmp .zoom
.glpos:
  mov rcx, rbx                                    ; the destination's start (hgl_lrectf's)
  call af_rp
.zoom:
  mov r14d, r12d                                  ; w': the steps a row, w (but OpenGL's zoomed
  cmp dword [cpg_igl], 0                          ; copy's oz_span's: the pixel past each row with
  jne .cols                                       ; w a multiple of 16)
  mov eax, [rbx + gls.zcls]
  test eax, eax
  jz .cols
  cmp eax, ZM_NONE                                ; (x or y 0 or NaN: nothing, as oz_zoom)
  je .done
  mov ecx, r12d
  call oz_span
  mov r14d, eax
  jmp .span
.cols:
  mov ecx, r12d                                   ; the columns: b(0) .. b(w) - 1 (zm_cols)
  call zm_cols
.span:
  test edx, edx
  jle .done
  mov dword [ir_kind], IMAGE_REF
  mov dword [ir_fmt], 4
  call ir_common                                  ; (the screen mask into pl_tmp, the buffers)
  test eax, eax
  jz .done

  call cp_snap

  mov ecx, r12d                                   ; each column's source pixel, i or w - 1 - i
  mov edx, r14d                                   ; under a negative zoom (the GEs' copy isn't
  mov r8d, [rbx + gls.zoomx]                      ; mirrored: zm_map)
  and r8d, 0x80000000
  call zm_map
  mov r8d, eax                                    ; and the rows, each step's source row's
  mov r9d, edx                                    ; references (oz_rows)
  mov ecx, r13d
  mov edx, r12d
  mov dword [oz_kind], 1
  call oz_rows
  jmp .done
.izoom:
  call cp_snap                                    ; IRIS GL zoomed: lr_zoom's rows and columns,
  mov eax, [cpg_dx]                               ; each row the source's references (lz_cp)
  add eax, [rbx + gls.wx]
  mov [lz_x0], eax
  mov eax, [cpg_dy]
  add eax, [rbx + gls.wy]
  mov [lz_y0], eax
  mov [lz_w], r12d
  mov dword [ir_kind], IMAGE_REF
  mov dword [ir_fmt], 4
  mov dword [lz_cp], 1
  xor ecx, ecx
  xor edx, edx
  mov r8d, r13d
  xor r9d, r9d
  call lr_zoom
  mov dword [lz_cp], 0
.done:
  mov qword [ir_map], 0
  mov dword [ir_rows], 0
  mov eax, 1
  add rsp, 64
  pop r15
  pop r14
  pop r13
  pop r12
  pop rdi
  pop rsi
  pop rbx
  ret

; cp_refs(j ecx, w edx): hgl_cpgo's source row j, pixels 0 .. w - 1, as references to the Snap's
; pixels (each clamped into cpg_box), two record words a pixel into af_px (img_row's ir_fmt 4);
; ir_src = af_px, ir_nw = w.  Field 0 the x, but 0 for a plane draw mode's planes (ir_planes a
; plane a, bits 3:0 = 2: hx_go's)
cp_refs:
  mov [ir_nw], edx
  mov r8, [af_px_ptr]
  mov [ir_src], r8
  add ecx, [cpg_y]                                ; the source y, << 12
  cmp ecx, [cpg_box + 4]
  cmovl ecx, [cpg_box + 4]
  cmp ecx, [cpg_box + 12]
  cmovg ecx, [cpg_box + 12]
  and ecx, 0xfff
  shl ecx, 12
  xor r9d, r9d                                    ; i
.px:
  cmp r9d, edx
  jae .out
  mov r10d, [cpg_x]                               ; the source x
  add r10d, r9d
  cmp r10d, [cpg_box]
  cmovl r10d, [cpg_box]
  cmp r10d, [cpg_box + 8]
  cmovg r10d, [cpg_box + 8]
  and r10d, 0xfff
  IMG_REFW eax, r11d, r10d, ecx, [ir_planes]      ; (field 0 the x but 0 for a plane draw mode's)
  mov [r8 + r9*8], eax
  mov [r8 + r9*8 + 4], r11d
  inc r9d
  jmp .px
.out:
  ret

; cp_snap(): hgl_cpgo's Snap of cpg_box, out of the copy's read buffer: IRIS GL's readsource bank
; (u.hi A2 word 7), OpenGL's glReadBuffer's as hgl_rdmode takes it (FRONT the bank on display,
; BACK the other); in a plane draw mode the planes' values (the Snap's a, ir_planes: as the JIT's
; Snap under the raster's plane state, raster.asm snap_note).  Clobbers the volatile registers
cp_snap:
  sub rsp, 40
  mov rax, [gcur]
  mov r8d, [rax + gls.rbank]                      ; IRIS GL: readsource's bank (u.hi A2 word 7)
  cmp dword [cpg_igl], 0
  jne .front
  mov r8d, [rax + gls.gldisp]                     ; FRONT: the bank on display; BACK: the other;
  mov ecx, [rax + gls.glrd]                       ; glReadBuffer's, or BACK when double buffered
  cmp ecx, 0x404
  je .front
  cmp ecx, 0x400
  je .front
  cmp ecx, 0x405
  je .back
  cmp ecx, 0x402
  je .back
  test byte [rax + gls.gldb], GDB_BACK
  jz .front
.back:
  xor r8d, 1
.front:
  and r8d, 1
  mov rcx, [grec_ptr]                             ; (snap_put)
  lea rdx, [cpg_box]
  mov r9d, [ir_planes]
  call snap_put
  add rsp, 40
  ret

; cp_zrow(): lr_zoom's row of hgl_cpgo's IRIS GL copy (lz_cp), its source row's references in
; ir_src (cp_refs, ir_nw = w): the columns whose pixel (ir_map) is one of the row's as references
; (img_row), and the pixel the GEs step past a row w pixels long when w is a multiple of 16
; (lr_zoom's w'), at the row's far end where the span reaches it (lr_zoom: under x > 0 since
; 2026-12-15 only where the rounding leaves it inside), as a black one (cp_black): the GEs' word
; there is 0, not a reference, and venice JIT's raster model draws it as a value (probe rc1,
; 2026-12-05).  Clobbers the volatile registers
cp_zrow:
  push rbx
  push rsi
  push rdi
  sub rsp, 32
  mov ebx, [ir_xa]                                ; (kept, and the map)
  mov esi, [ir_xb]
  mov rdi, [ir_map]
  mov eax, [rdi]                                  ; the first column's the pixel past the row:
  cmp eax, [ir_nw]                                ; black (x <= -1, mirrored)
  jb .tail
  mov ecx, ebx
  call cp_black
  inc dword [ir_xa]
.tail:
  mov eax, [ir_xa]
  cmp eax, [ir_xb]
  jg .done
  mov edx, [ir_xb]                                ; the last column's: black (x > 0)
  sub edx, ebx
  mov eax, [rdi + rdx*4]
  cmp eax, [ir_nw]
  jb .refs
  mov ecx, [ir_xb]
  call cp_black
  dec dword [ir_xb]
.refs:
  mov eax, [ir_xa]
  cmp eax, [ir_xb]
  jg .done
  sub eax, ebx
  lea rax, [rdi + rax*4]
  mov [ir_map], rax
  call img_row
.done:
  mov [ir_xa], ebx
  mov [ir_xb], esi
  mov [ir_map], rdi
  add rsp, 32
  pop rdi
  pop rsi
  pop rbx
  ret

; cp_black(column ecx): one black pixel at column ecx of img_row's row (ir_y, ir_rows, the planes,
; draw buffers and clip test as they are): a value 0, an index 0 in colour-index mode, as the
; JIT's raster model takes a word without a reference's 0xFFE (cp_zrow).  The ir_ variables it
; changes come back as they were.  Clobbers the volatile registers
cp_black:
  push rbx
  sub rsp, 96
  mov rax, [ir_src]
  mov [rsp + 32], rax
  mov rax, [ir_map]
  mov [rsp + 40], rax
  mov eax, [ir_nw]
  mov [rsp + 48], eax
  mov eax, [ir_bit]
  mov [rsp + 52], eax
  mov eax, [ir_bpp]
  mov [rsp + 56], eax
  mov eax, [ir_fmt]
  mov [rsp + 60], eax
  mov eax, [ir_kind]
  mov [rsp + 64], eax
  mov eax, [ir_x0]
  mov [rsp + 68], eax
  mov eax, [ir_xa]
  mov [rsp + 72], eax
  mov eax, [ir_xb]
  mov [rsp + 76], eax
  mov [ir_x0], ecx
  mov [ir_xa], ecx
  mov [ir_xb], ecx
  lea rax, [cp_zero]
  mov [ir_src], rax
  mov qword [ir_map], 0
  mov dword [ir_nw], 1
  mov dword [ir_bit], 0
  mov dword [ir_bpp], 32
  xor eax, eax                                    ; RGB: format 0, a value; colour index: format
  mov rbx, [gcur]                                 ; 1, an index
  cmp dword [rbx + gls.rgb], 0
  sete al
  mov [ir_fmt], eax
  mov [ir_kind], eax
  call img_row
  mov rax, [rsp + 32]
  mov [ir_src], rax
  mov rax, [rsp + 40]
  mov [ir_map], rax
  mov eax, [rsp + 48]
  mov [ir_nw], eax
  mov eax, [rsp + 52]
  mov [ir_bit], eax
  mov eax, [rsp + 56]
  mov [ir_bpp], eax
  mov eax, [rsp + 60]
  mov [ir_fmt], eax
  mov eax, [rsp + 64]
  mov [ir_kind], eax
  mov eax, [rsp + 68]
  mov [ir_x0], eax
  mov eax, [rsp + 72]
  mov [ir_xa], eax
  mov eax, [rsp + 76]
  mov [ir_xb], eax
  add rsp, 96
  pop rbx
  ret

; lr_zoom(u32 *words rcx, n edx, h r8d, words a row r9d): hgl_lrect's image under rectzoom (x, y)
; (u.hi 84: hgl_rectzoom), ir_fmt, ir_kind, ir_bpp and ir_bit set, its lower left on the screen in
; lz_x0, lz_y0 and its pixels a row in lz_w (u.hi 8A's float path has its own rule: af_zoom).
; ge.u's rule, CONFIRMED by the
; JIT's raster words for rectzoom injected into ep4 (2026-12-02: 8 x 4 images at 1.1, 1.25, 1.5,
; 1.75, 2, 2.5, 3, 3.7, 0.99, 0.5, 0.3, 0 .. -3.7, with and without PM_TTOB; 64 x 8 ones at 0.37 ..
; 5.3; 8 .. 72 wide at 2; each spliced by tools/re/splice.py, its words from repipe's raster
; stream: docs/re/hle-irisgl.md "u.hi 84: rectzoom"), p(i) = floor(i z + 1/2) in
; double precision (lz_p: ge.u steps a double; GE_LRECTWRITE 0xFFEB76E8's setup sub_FFEBC890 sizes
; the span trunc(w z + 0.5) from a single-precision product, lz_pt):
; - Columns, x > 0: source pixel i fills columns x0 + p(i) .. x0 + p(i + 1) - 1 (none when they're
;   equal: 0.5 keeps every other pixel), as far as the span, x0 .. x0 + trunc(w x + 0.5) - 1 (its x1
;   not included: raster.c, since 2026-12-15); x <= -1: pixel i at x0 - i, one column each (each
;   pixel's Load Data word goes once and the span runs leftwards: -2 isn't widened), as far as the
;   span, x0 .. x0 + trunc(w x + 0.5) + 1 (so -1 loses the last pixel); -1 < x <= 0: nothing (no
;   Load Data words).
; - When w is a multiple of 16 the GEs step one pixel past each row (w + 1 of them: 8 .. 72 wide
;   at 2, only 16, 32, 48 and 64 had it): its word is whatever the GEs' buffer held, 0 in the JIT
;   for the first rows and the small images, an earlier row's word in the others (stale: OPEN); 0
;   here (the pixel past the row's words: img_row), drawn where the span reaches it: under x > 0
;   only where p(w) falls short of the span (until 2026-12-15 at x1 as well), under x <= -1 where
;   the span has w + 1 columns or more (x = -2: its far end, the leftmost).
; - Rows, bottom up (the data's first row the bottom), y > 0: row k fills y0 + p(k) .. y0 + p(k+1)
;   - 1; y <= -1: from y0 + floor(k y + 0.65) down trunc(y) rows (the raster's register 0x0F,
;   constant: -1.5 fills 1 a row, leaving gaps; 0.65 INFERRED, any of 0.6 .. 0.7 fits -1.25, -1.5,
;   -1.6, -2.5 and -3.7, lz_pn); -1 < y <= 0: nothing.
; - PM_TTOB (the data's first row the top), y > 0: the same layout upside down: row k fills
;   y0 + P - p(k + 1) .. y0 + P - p(k) - 1, P = trunc(h y + 0.5); y <= -1: row k from yt down
;   trunc(y) rows, yt = y0 + H + (k + 1) T + floor(0.8 + k f), H = trunc(h y + 0.5) (ge.u's start),
;   T = -trunc(y), f = -y - T (INFERRED from -1.25, -2, -2.5 and -3.7: 0.8 is any of 0.75 .. 0.9,
;   the GEs' pipelined loop not decoded).
; Each row one Image record (its pixels repeated in [20], ir_rows), clipped to the screen mask and
; the screen.  rectzoomoffset (u.hi 85, not in any trace) isn't kept: 0, 0.  An image starting
; left of the screen is clipped here, and by the JIT, zoomed or not, since 2026-12-10 (ge.u sends
; the negative x, which the raster models had read as past the right edge: raster_unx).
; With lz_cp, hgl_cpgo's zoomed rectcopy: no words (rcx, edx, r9d unused), row k the copy's source
; row k from the bottom (cp_refs: references to the Snap's pixels, cp_zrow; the source's top row
; first under PM_TTOB with y > 0, and PM_TTOB not heeded for y <= -1: the JIT on probe rc1).  With
; lz_rb, hgl_rectw's rectwrite: row k the 16-bit pixels from bit lz_sk + k lz_rb of word 10 on
; (rw_row; r9d unused), and under PM_TTOB its own rows (.rttob: hgl_rectw)
lr_zoom:
  push rbx
  push rsi
  push rdi
  push r12
  push r13
  push r14
  push r15
  sub rsp, 48
  mov rdi, rcx
  mov esi, edx
  mov r12d, r8d                                   ; h
  mov r13d, r9d                                   ; words a row
  mov rbx, [gcur]
  vmovss xmm0, [rbx + gls.zoomy]                  ; -1 < y <= 0 (or NaN): no rows
  vxorps xmm1, xmm1, xmm1
  vucomiss xmm0, xmm1
  ja .yok
  vucomiss xmm0, [f_m1]
  jp .out
  ja .out
.yok:
  mov eax, [lz_w]                                 ; w': the pixels the GEs step through, one past
  test eax, 15                                    ; the row when w is a multiple of 16
  jnz .wq
  inc eax
.wq:
  mov [rsp + 32], eax
  mov r14d, [lz_x0]                               ; x0
  vmovss xmm0, [rbx + gls.zoomx]
  vxorps xmm1, xmm1, xmm1
  vucomiss xmm0, xmm1
  jbe .xneg
  mov ecx, [lz_w]                                 ; x > 0: x0 .. x0 + n - 1, n = min(the span's
  call lz_pt                                      ; trunc(w x + 0.5) columns, x1 not included,
  mov edx, eax                                    ; the words' p(w'))
  mov ecx, [rsp + 32]
  call lz_p
  cmp eax, edx
  cmovl edx, eax
  test edx, edx
  jle .out
  mov ecx, r14d
  xor r15d, r15d
  jmp .cols
.xneg:
  vucomiss xmm0, [f_m1]                           ; x <= -1: x0 - (n - 1) .. x0, mirrored, n =
  jp .out                                         ; min(w', -trunc(w x + 0.5)) (the span ends at
  ja .out                                         ; x0 + trunc(w x + 0.5) + 1: -1 loses pixel
  mov ecx, [lz_w]                                 ; w - 1)
  call lz_pt
  neg eax
  mov edx, [rsp + 32]
  cmp eax, edx
  cmovl edx, eax
  test edx, edx
  jle .out
  mov ecx, r14d
  sub ecx, edx
  inc ecx
  mov r15d, 1
.cols:
  call ir_common
  test eax, eax
  jz .out
  mov r10, [lz_map_ptr]
  mov r8d, [ir_xa]                                ; the column
  xor r9d, r9d                                    ; j
  test r15d, r15d
  jz .fwd
.mir:
  mov eax, r14d                                   ; x <= -1: column c's pixel x0 - c
  sub eax, r8d
  mov [r10 + r9*4], eax
  inc r9d
  inc r8d
  cmp r8d, [ir_xb]
  jle .mir
  jmp .rows
.fwd:
  vmovss xmm0, [rbx + gls.zoomx]                  ; x > 0: column c's pixel i, p(i) <= c - x0 <
  sub r8d, r14d                                   ; p(i + 1) (r8d: c - x0)
  xor r11d, r11d                                  ; i
  mov ecx, 1
  call lz_p
  mov edx, eax                                    ; p(i + 1)
.fl:
  cmp edx, r8d
  jg .fset
  lea ecx, [r11 + 1]                              ; (no further than pixel w' - 1)
  cmp ecx, [rsp + 32]
  jae .fset
  mov r11d, ecx
  inc ecx
  call lz_p
  mov edx, eax
  jmp .fl
.fset:
  mov [r10 + r9*4], r11d
  inc r9d
  inc r8d
  lea eax, [r14 + r8]
  cmp eax, [ir_xb]
  jle .fl
.rows:
  mov [ir_map], r10
  mov r14d, [lz_y0]                               ; y0
  xor r15d, r15d                                  ; k: the data's row
.row:
  mov rbx, [gcur]
  vmovss xmm0, [rbx + gls.zoomy]
  vxorps xmm1, xmm1, xmm1
  cmp dword [rbx + gls.ttob], 0
  jne .ttob
  vucomiss xmm0, xmm1
  jbe .bneg
  mov ecx, r15d                                   ; y > 0: y0 + p(k) .. y0 + p(k + 1) - 1
  call lz_p
  lea r8d, [r14 + rax]
  lea ecx, [r15 + 1]
  call lz_p
  lea r9d, [r14 + rax - 1]
  jmp .clip
.bneg:
  mov ecx, r15d                                   ; y <= -1: from y0 + floor(k y + 0.65) down
  call lz_pn                                      ; trunc(y) rows
  lea r9d, [r14 + rax]
  vcvttss2si eax, xmm0
  lea r8d, [r9 + rax + 1]
  jmp .clip
.ttob:
  cmp dword [lz_rb], 0                            ; (hgl_rectw's: .rttob)
  jne .rttob
  vucomiss xmm0, xmm1
  ja .tpos
  cmp dword [lz_cp], 0                            ; (a copy's y <= -1 takes no notice of PM_TTOB:
  jne .bneg                                       ; probe rc1)
  jmp .tneg
.rttob:
  vucomiss xmm0, xmm1                             ; rectwrite under PM_TTOB, y > 0: the image
  jbe .rtneg                                      ; turned about row y0, y0 - p(k + 1) + 1 ..
  lea ecx, [r15 + 1]                              ; y0 - p(k)
  call lz_p
  mov r8d, r14d
  sub r8d, eax
  inc r8d
  mov ecx, r15d
  call lz_p
  mov r9d, r14d
  sub r9d, eax
  jmp .clip
.rtneg:
  mov ecx, r15d                                   ; y <= -1: from y0 + 2 - p(k) up -trunc(y)
  call lz_p                                       ; rows
  lea r8d, [r14 + 2]
  sub r8d, eax
  vcvttss2si eax, xmm0
  mov r9d, r8d
  sub r9d, eax
  dec r9d
  jmp .clip
.tpos:
  mov ecx, r12d                                   ; PM_TTOB, y > 0: y0 + P - p(k + 1) ..
  call lz_pt                                      ; y0 + P - p(k) - 1, P = trunc(h y + 0.5)
  lea r10d, [r14 + rax]
  lea ecx, [r15 + 1]
  call lz_p
  mov r8d, r10d
  sub r8d, eax
  mov ecx, r15d
  call lz_p
  mov r9d, r10d
  sub r9d, eax
  dec r9d
  jmp .clip
.tneg:
  mov ecx, r12d                                   ; PM_TTOB, y <= -1: yt = y0 + H + (k + 1) T +
  call lz_pt                                      ; floor(0.8 + k f), down T rows
  lea r9d, [r14 + rax]
  vcvttss2si eax, xmm0
  neg eax
  mov r10d, eax                                   ; T
  lea ecx, [r15 + 1]
  imul ecx, eax
  add r9d, ecx
  vcvtsi2ss xmm1, xmm1, r10d                      ; f = -y - T
  vxorps xmm2, xmm2, xmm2
  vsubss xmm2, xmm2, xmm0
  vsubss xmm1, xmm2, xmm1
  vcvtss2sd xmm1, xmm1, xmm1
  vcvtsi2sd xmm2, xmm2, r15d
  vmulsd xmm1, xmm1, xmm2
  vaddsd xmm1, xmm1, [d_tzf]
  vroundsd xmm1, xmm1, xmm1, 1
  vcvttsd2si eax, xmm1
  add r9d, eax
  mov r8d, r9d
  sub r8d, r10d
  inc r8d
.clip:
  mov ecx, r8d                                    ; those inside the screen mask's rows and the
  mov edx, r9d                                    ; screen (zm_clip)
  call zm_clip
  test eax, eax
  jz .next
  cmp dword [lz_cp], 0                            ; hgl_cpgo's copy: the source's row k, or h - 1
  je .words                                       ; - k under PM_TTOB with y > 0 (the GEs read
  mov ecx, r15d                                   ; it downwards then: rc1), as references
  mov rbx, [gcur]
  cmp dword [rbx + gls.ttob], 0
  je .cpk
  vmovss xmm0, [rbx + gls.zoomy]
  vxorps xmm1, xmm1, xmm1
  vucomiss xmm0, xmm1
  jbe .cpk
  lea ecx, [r12 - 1]
  sub ecx, r15d
.cpk:
  mov edx, [lz_w]
  call cp_refs
  call cp_zrow
  jmp .next
.words:
  cmp dword [lz_rb], 0                            ; hgl_rectw's rows: one after another (rw_row)
  je .wrow
  mov rcx, rdi
  mov edx, esi
  mov r8d, r15d
  call rw_row
  jmp .next
.wrow:
  mov eax, r15d
  imul eax, r13d
  add eax, 16
  cmp eax, esi
  jae .next
  lea rdx, [rdi + rax*4]
  mov [ir_src], rdx
  mov edx, esi
  sub edx, eax
  cmp edx, r13d
  cmova edx, r13d
  mov [ir_nw], edx
  call img_row
.next:
  inc r15d
  cmp r15d, r12d
  jb .row
.out:
  mov qword [ir_map], 0
  mov dword [ir_rows], 0
  add rsp, 48
  pop r15
  pop r14
  pop r13
  pop r12
  pop rdi
  pop rsi
  pop rbx
  ret

; lz_p(k ecx, z xmm0) -> eax = floor(k z + 1/2) in double precision: where pixel or row k starts
; (ge.u steps a double through the image; single precision puts 1.3's wide pixels a pixel early,
; 5 x 1.3f rounding to 6.5).  Clobbers only eax, xmm1 and xmm2.  lz_pt(k ecx, z xmm0) -> eax =
; trunc(k z + 1/2), the product single-precision: ge.u's zoomed size (sub_FFEBC890: fmul.ss, then
; + 0.5 and the integer part in double).  Clobbers only eax and xmm1
lz_p:
  vcvtsi2sd xmm1, xmm1, ecx
  vcvtss2sd xmm2, xmm2, xmm0
  vmulsd xmm1, xmm1, xmm2
  vaddsd xmm1, xmm1, [d_half]
  vroundsd xmm1, xmm1, xmm1, 1
  vcvttsd2si eax, xmm1
  ret
lz_pn:                                            ; (floor(k z + 0.65): lr_zoom's rows, y <= -1)
  vcvtsi2sd xmm1, xmm1, ecx
  vcvtss2sd xmm2, xmm2, xmm0
  vmulsd xmm1, xmm1, xmm2
  vaddsd xmm1, xmm1, [d_negz]
  vroundsd xmm1, xmm1, xmm1, 1
  vcvttsd2si eax, xmm1
  ret
lz_pt:
  vcvtsi2ss xmm1, xmm1, ecx
  vmulss xmm1, xmm1, xmm0
  vcvtss2sd xmm1, xmm1, xmm1
  vaddsd xmm1, xmm1, [d_half]
  vcvttsd2si eax, xmm1
  ret

; u.hi 84 (2 words) in a GL context's bank: rectzoom (IRIS GL) / glPixelZoom (OpenGL) {x, y}, as
; floats: lrectwrite's factors (lr_zoom).  ge.u's GE_RECTZOOM (0xFFEB6B38) keeps them at ctx +
; 0x56B0 / 0x56B4
hgl_rectzoom:
  cmp edx, 2
  jb .out
  mov r8, [gcur]
  mov rax, [rcx]
  mov [r8 + gls.zoomx], rax
  jmp zoom_set
.out:
  ret
%if gls.zoomy != gls.zoomx + 4
  %error "hgl_rectzoom: gls.zoomx and gls.zoomy apart"
%endif

; zoom_set(gls *r8): what every image and copy reads of the zoom, worked out once at u.hi 84 (and
; reset's 1, 1): gls.zcls, 0 for x and y 1.0 (the paths unzoomed), ZM_NONE for x or y 0 or NaN
; (an OpenGL image or copy draws nothing: oz_zoom, hgl_cpgo), else ZM_ON; gls.zd, x and y in
; double (af_at).  Clobbers eax, xmm0, xmm1
zoom_set:
  vcvtss2sd xmm0, xmm0, [r8 + gls.zoomx]
  vmovsd [r8 + gls.zd], xmm0
  vcvtss2sd xmm0, xmm0, [r8 + gls.zoomy]
  vmovsd [r8 + gls.zd + 8], xmm0
  xor eax, eax
  cmp dword [r8 + gls.zoomx], 0x3f800000
  jne .zoomed
  cmp dword [r8 + gls.zoomy], 0x3f800000
  je .put
.zoomed:
  mov eax, ZM_ON
  vxorps xmm1, xmm1, xmm1
  vmovss xmm0, [r8 + gls.zoomx]
  vucomiss xmm0, xmm1
  jp .none
  je .none
  vmovss xmm0, [r8 + gls.zoomy]
  vucomiss xmm0, xmm1
  jp .none
  jne .put
.none:
  mov eax, ZM_NONE
.put:
  mov [r8 + gls.zcls], eax
  ret

; u.hi 8F {key, value} in a GL context's bank: glPixelTransferf / i (libGLcore
; __glvenim_PixelTransferf, CONFIRMED from its code; 2 words from every store of it, W_TAG in
; cmd_table as IRIS GL's gl_g_pixeltransfer has a branch inside its run).  Keys 1-8: GL_RED_SCALE,
; RED_BIAS, GREEN_SCALE, GREEN_BIAS, BLUE_SCALE, BLUE_BIAS, ALPHA_SCALE, ALPHA_BIAS, the value a
; float, kept for u.hi 8A (hgl_lrectf); key 0: MAP_COLOR 0.0 off, 1.0 on (MAP_STENCIL sends 3.0 on,
; 4.0 off: not kept).  Each call then sends {its pname (0x0D10 ..), the value made an integer}:
; not kept.  The keys 0x80B4 .. 0x80BB are SGI_color_matrix's POST_COLOR_MATRIX scales and biases,
; kept for glGet (the HLE's pixels don't go through the colour matrix); no other key is kept.
; IRIS GL's pixeltransfer sends its own keys 0-8, the same ones, with
; the program's value (CONFIRMED from gl_g_pixeltransfer's code): PT_MAP_COLOR 0.0 PT_MAP_DISABLE,
; 1.0 PT_MAP_CLAMP, 2.0 PT_MAP_ENABLE (gls.ptmap 0, 1, 2), both through its maps (af_row)
hgl_pixxfer:
  cmp edx, 2
  jb .out
  mov r8, [gcur]
  mov eax, [rcx]
  mov edx, [rcx + 4]
  cmp eax, 8
  ja .key
  test eax, eax
  jz .map
  mov [r8 + gls.ptsb + rax*4 - 4], edx
.none:
  ret
.key:                                             ; POST_COLOR_MATRIX_*_SCALE_SGI, _BIAS_SGI
  sub eax, 0x80B4
  cmp eax, 8
  jae .none
  mov [r8 + gls.pmsb + rax*4], edx
  ret
.map:
  xor eax, eax                                    ; MAP_COLOR: 1.0 on, 0.0 off; IRIS GL's on too
  test edx, edx                                   ; with 2.0
  jz .mclr
  inc eax
  cmp edx, 0x3f800000
  je .mclr
  mov ecx, [r8 + gls.glctx]
  or ecx, [r8 + gls.ogl]
  jnz .out
  cmp edx, 0x40000000
  jne .mclr
  inc eax
.mclr:
  mov [r8 + gls.ptmap], eax
.out:
  ret

; u.lo B5 {map, offset, size} (3 words) in a GL context's bank: cp_opengl_pixelmap_setup, a map's
; place in the context's pixel map table, its words to follow by u.hi 95 (hgl_pmdata).  libGLcore
; gives each map 128-byte blocks of the table (sub_DB33984: size * 4 rounded up; the maps are 0-9,
; glPixelMap's enum - 0x0C70, I_TO_I .. A_TO_A), the kernel maps the table into the GEs' heap
; first (p.hi 09, p.hi 20 {0, 0, 1}: gt3's drawfloat), and {0, 0, 0} comes when the maps go back
; to one entry each (sub_DB32B7C, after p.hi 20 {1, 0, 1}).  As ge.u's sub_FFEB05A0 (CONFIRMED from
; its code): {0, x, 0} the defaults (pm_reset), else the map's offset (bytes) and size kept; the
; next u.hi 95 writes at the offset either way.  A map past 9, which ge.u would write past its
; array, is logged once and dropped
hgl_pmset:
  cmp edx, 3
  jb .out
  mov r8, [gcur]
  mov eax, [rcx]                                  ; the map
  mov edx, [rcx + 8]                              ; its entries
  mov r9d, [rcx + 4]                              ; its first byte: a word
  shr r9d, 2
  test eax, eax
  jnz .set
  test edx, edx
  jnz .set
  push rdi                                        ; {0, x, 0}: the defaults
  mov rdi, r8
  call pm_reset
  pop rdi
  mov [r8 + gls.pmpos], r9d
  ret
.set:
  cmp eax, 10
  jae .bad
  mov [r8 + gls.pmoff + rax*4], r9d
  mov [r8 + gls.pmsz + rax*4], edx
  mov [r8 + gls.pmpos], r9d
  mov dword [r8 + gls.pmz], 0
  ret
.bad:
  bts dword [pm_logged], 0
  jc .out
  sub rsp, 40
  mov [rsp + 32], eax
  LOG "hle: u.lo B5: a pixel map past 9 not modelled, dropped: ", HEX32 dword [rsp + 32], NL
  add rsp, 40
.out:
  ret

; u.hi 95 (32 words) in a GL context's bank: cp_sendpixelmap, a map's words into the table from
; the place u.lo B5 gave, 32 at a time; libGLcore pads the last with 0s (sub_DB325D8, CONFIRMED
; from its code; the CP's handler takes 32: gt3).  An OpenGL context's are floats, copied as they
; are (ge.u's handler at 0xFFEB0708: 32 words from the command, the place stepping a word each).
; Words past the bank's PM_WORDS are dropped, logged once.  IRIS GL's are pixelmap's values
; (hgl_pminit; ge.u 0xFFEB0680): each word's low 16 bits into the next entries, as many as u.hi 94
; gave, kept here as the fraction the raster gets, the value's top 12 bits / 4096
hgl_pmdata:
  mov r8, [gcur]
  mov eax, [r8 + gls.glctx]
  or eax, [r8 + gls.ogl]
  jz .igl
  push rsi
  push rdi
  sub rsp, 40
  mov rsi, rcx
  mov [rsp + 32], edx
  call pm_table
  mov rdi, rax
  mov r8, [gcur]
  mov ecx, [r8 + gls.pmpos]
  mov edx, [rsp + 32]
  add [r8 + gls.pmpos], edx
  xor r9d, r9d                                    ; i: the command's word
.w:
  cmp r9d, edx
  jae .done
  lea eax, [rcx + r9]
  cmp eax, PM_WORDS
  jae .big
  mov r10d, [rsi + r9*4]
  mov [rdi + rax*4], r10d
  inc r9d
  jmp .w
.big:
  bts dword [pm_logged], 1
  jc .done
  LOG "hle: u.hi 95: pixel map words past the HLE's table (PM_WORDS a bank) dropped", NL
.done:
  add rsp, 40
  pop rdi
  pop rsi
  ret
.igl:
  push rsi
  mov rsi, rcx
  mov r10d, edx
  call pm_table
  mov r8, [gcur]
  mov ecx, [r8 + gls.pmpos]
  xor r9d, r9d                                    ; i: the command's word
.iw:
  cmp r9d, r10d
  jae .idone
  movzx edx, word [rsi + r9*4]
  shr edx, 4
  vcvtsi2ss xmm0, xmm0, edx
  vmulss xmm0, xmm0, [f_pmi12]
  inc r9d
  mov edx, [r8 + gls.pmrep]
.irep:
  dec edx
  js .iw
  cmp ecx, PMI_WORDS                              ; (past the four tables: lost, as past the GEs'
  jae .idone                                      ; pages)
  vmovss [rax + rcx*4], xmm0
  inc ecx
  jmp .irep
.idone:
  mov [r8 + gls.pmpos], ecx
  pop rsi
  ret

; u.hi 94 {map, size} (2 words) in a GL context's bank: IRIS GL's pixelmap (libgl gl_g_pixelmap;
; cp_initpixelmap), the map's 16-bit values to follow by u.hi 95 (hgl_pmdata), 32 a command; libgl
; complains of a size other than 256 and 4096 and sends it all the same, without what is left of it
; past a multiple of 32.  The GEs (GE_INITPIXELMAP, 0xFFEB0400 in IRIX 6.5's ge.u, and
; GE_SENDPIXELMAP: CONFIRMED from their code and by venice JIT) have four tables of 4096 values, R, G,
; B and A, in eight pages that the kernel gives them at a context's first pixelmap (p.hi 09 and 20,
; for libgl's ioctl 0x272C), and put each value into 4096 / size entries: MAP_I_TO_I (0) into R's
; alone, MAP_I_TO_R .. A (1-4) and MAP_R_TO_R .. A_TO_A (5-8) into R's, G's, B's and A's.  Another
; map's values go on from the last one's place.  The tables start as 0s here (GUESS: the GEs' pages
; hold what they held)
hgl_pminit:
  cmp edx, 2
  jb .out
  mov r8, [gcur]
  mov r9d, [rcx]                                  ; the map
  mov ecx, [rcx + 4]                              ; its size
  xor eax, eax
  test ecx, ecx
  jle .rep
  mov eax, 4096
  xor edx, edx
  div ecx
.rep:
  mov [r8 + gls.pmrep], eax
  cmp dword [r8 + gls.pmz], 0
  je .place
  mov dword [r8 + gls.pmz], 0                     ; (the context's first: its tables cleared)
  call pm_table
  push rdi
  mov rdi, rax
  xor eax, eax
  mov ecx, PMI_WORDS
  rep stosd
  pop rdi
.place:
  cmp r9d, 8
  ja .out
  xor eax, eax
  test r9d, r9d
  jz .put
  lea eax, [r9 - 1]
  and eax, 3
  shl eax, 12
.put:
  mov [r8 + gls.pmpos], eax
.out:
  ret

; u.hi F6 {mode} (1 word) in a GL context's bank: libGLcore's sub_DB31F94 (cp_unpacker_params),
; from glPixelStore and before each glDrawPixels: 0x201 under GL_UNPACK_SWAP_BYTES, else 0
; (CONFIRMED from its code).  Kept for u.hi 8A (hgl_lrectf) and u.hi 8B (hgl_lrect): the CP's swap
; mode 0x201 reverses each 32-bit word's four bytes (SGI's ide table at 0x100054f8: 0x12345678
; comes out 0x78563412; CONFIRMED), and libGLcore sends it whatever the type, so both reverse
; every data word's bytes (INFERRED: the hardware's result, not GL's for 8 and 16 bits)
SETF hgl_unpack, gls.uswap, IS

; u.hi 7C (2 words) in a GL context's bank (hle.asm h_pixmode): pixmode {PM_* name, value}: PM_TTOB
; (8) kept for lrectwrite and lrectread (0 at first: the bottom row first), PM_SIZE (5) for
; lrectread, and 0x0D and 0x0E, a read's format and type (libGLcore's sub_DB346CC(format, type,
; 0), which glReadPixels calls, sends them as 0x0D and 0x0E: GL_ABGR_EXT 0, GL_RGBA 2, GL_RGB 3,
; GL_COLOR_INDEX 7, GL_STENCIL_INDEX 8 ..., GL_UNSIGNED_BYTE 2; glDrawPixels calls it with 1, which
; sends 0x0B and 0x0C instead, then 0x0D 0), and 0x0B, a draw's format (hgl_lrect leaves out
; GL_STENCIL_INDEX's images).  libgl's setup sends PM_SIZE 0x20, 0x0B and 0x0D 0, 0x0C and 0x0E 2
; (GL_ABGR_EXT bytes, as X's 32-bit GetImage asks) and 6 (PM_OFFSET) 0 (td_sf's GL contexts,
; newtoy's in nt1); PM_EXPAND (1), PM_C0 (2) and PM_C1 (3) for lrectwrite's 1-bit pixels
; (hgl_lrect); 0 (PM_SHIFT) and, in an OpenGL context, 6 for OpenGL's glPixelTransfer INDEX_SHIFT
; and INDEX_OFFSET (libGLcore sends them so: docs/re/hle-opengl.md "u.hi 8A"), kept as ge.u's
; handler for GE command 0x2B4 keeps them (sub_FFEAA3D0, CONFIRMED from its code: the shift at ctx +
; 0x57B0, an OpenGL context's offset << 4 at ctx + 0x57E4, an IRIS GL one's 6 PM_OFFSET at ctx +
; 0x57E0) for OpenGL's colour-index images (it_index; IRIS GL's PM_SHIFT, which ge.u's lrectwrite
; stages also take, isn't carried out); PM_OFFSET and the rest aren't used here
hgl_pixmode:
  cmp edx, 2
  jb .out
  mov rax, [gcur]
  mov edx, [rcx + 4]
  mov ecx, [rcx]
  test ecx, ecx
  je .ishift
  cmp ecx, 6
  je .ioff
  cmp ecx, 8
  je .ttob
  cmp ecx, 5
  je .size
  cmp ecx, 1
  je .exp
  cmp ecx, 2
  je .c0
  cmp ecx, 3
  je .c1
  cmp ecx, 0x0b
  je .dfmt
  cmp ecx, 0x0d
  je .fmt
  cmp ecx, 0x0e
  jne .out
  mov [rax + gls.rtype], edx
  ret
.dfmt:
  mov [rax + gls.dfmt], edx
  ret
.fmt:
  mov [rax + gls.rfmt], edx
  ret
.size:
  mov [rax + gls.psize], edx
  ret
.exp:
  mov [rax + gls.pmexp], edx
  ret
.c0:
  mov [rax + gls.pmc0], edx
  ret
.c1:
  mov [rax + gls.pmc1], edx
  ret
.ishift:
  mov [rax + gls.ishift], edx
  ret
.ioff:
  mov ecx, [rax + gls.glctx]                      ; (an OpenGL context's, as ge.u tests ctx +
  or ecx, [rax + gls.ogl]                         ; 0x6D60)
  jz .out
  shl edx, 4
  mov [rax + gls.ioff], edx
  ret
.ttob:
  mov [rax + gls.ttob], edx
.out:
  ret

; hgl_rdmode(rdm_t *mode rcx, edx 1 u.hi 87, 2 u.hi 86, 3 u.hi 80, 4 u.hi 81, 5 u.hi 82): the
; current GL context's host read, for gfx/hlex.asm hx_read (the rectangle, read at u.hi FF:
; gfx/hle.asm h_pixgo).  The same
; u.hi 87 {w, h, x, y, h - 1, w - 1} comes from IRIS GL's lrectread (libgl sub_F157A44: x and y the
; window's) and OpenGL's glReadPixels (__glvenim_ReadPixels), and both libraries copy the answer as
; it comes (bcopy).  u.hi 86 comes from glReadPixels (below) and from lrectread in some pixel modes,
; an IRIS GL context's answered as its u.hi 87 (no trace has one: docs/re-hle.md "What it doesn't carry out yet").  u.hi
; 80, the same six words, is IRIS GL's rectread (libgl sub_F1582E8; GE_RECTREAD, IRIX 6.2's ge.u
; sub_FFEB9EC8, where lrectread's is GE_LRECTREAD, sub_FFEB89F0): 16 bits a pixel whatever PM_SIZE,
; an RGB pixel's G << 8 | R (the ABGR word's low half), a colour-index pixel's index (INFERRED from
; the MPG packer's settings, which ge.u makes under venice JIT, 2026-12-06: in gt5's RGB window
; rectread at PM_SIZE 32, 16 and 8 got Comp 2, 1 in 8 bits (TruncPad 2) each time, as lrectread at
; PM_SIZE 16, whose 32 and 8 got Comp 4, 3, 2, 1 and Comp 1; in its colour-map window and in the
; overlay cell's OVERDRAW Comp 5 in 16 bits (TruncPad 0) each time, where lrectread's was Comp 1 in
; PM_SIZE's bits; Comp 5 is the low 32 bits of the pixel's fields, of which 16 bits take field 0,
; the index, and field 1's low 4 bits: GUESS that they are 0, as in venice JIT's colour-index
; pixels).  u.hi 81 and 82 are its readpixels and readRGB (GE_READPIXELS, GE_READRGB): the same
; sources, but 16 bits that hold the pixel's first field alone, R or the index, whatever the colour
; mode (Comp 1, TruncPad 0), and 32 that hold an ABGR word whatever the colour mode (Comp 4, 3, 2, 1
; in 8 bits, TruncPad 2).  Of the depth's fields (raster.asm raster_read_entry) the first is 0, and
; of a plane draw mode's value readRGB keeps bits 11:4 (both as venice JIT answers: GUESSES for the
; hardware)
; - Where: the GEs add the window's origin (p.hi 1D).  INFERRED from the JIT running ge.u: on nt1
;   cut after newtoy's third read, its rows 0, 1 and 2 (its window at (0, -1)) came from raster
;   rows -1 (off the screen), 0 and 1; a glReadPixels spliced into bt2 read at its window's origin.
; - IRIS GL: the bank u.hi A2's word 7 names (readsource; -1, SRC_ZBUFFER: the depth band, the
;   depth as stored: GUESS for the values, ge.u's read source for -1 is a third one), PM_SIZE's
;   bits a pixel (libgl's word count uses it; u.hi 80's 16); in RGB mode an ABGR word (the
;   GL_ABGR_EXT bytes libgl's setup asks for, as X's 32-bit GetImage does), of 16 bits its low
;   half and of 8 R (ge.u's packer settings, above), in colour-index mode the index; the
;   bottom row first, the top with PM_TTOB (ge.u reads upwards, 0x4194 = 0xC, or downwards, 0xD,
;   in the JIT).  In PUPDRAW, OVERDRAW and UNDERDRAW the planes the mode draws (gl_plane), their
;   value as an index, as the JIT's Snap under the raster's plane state reads (raster.asm
;   snap_note; GUESS for the hardware: gt5's igl overlay cell reads the overlay so).
; - OpenGL: glReadBuffer's buffer (u.lo F2, hgl_glrb) or GL's default, BACK when double-buffered,
;   else FRONT, through the bank on display as glDrawBuffer's are (gldraw_apply).  The JIT read
;   bt2's spliced glReadPixels from the bank not on display, as here.  The bottom row first (GL's
;   order: libGLcore sends no PM_TTOB); the format and type u.hi 7C 0x0D and 0x0E name (rd_gln,
;   rd_gsrc, rd_ty): GL_RGBA bytes an RGBA word, GL_ABGR_EXT bytes an ABGR word, every other format
;   its components as GL packs them, each row from a word's bit 31 (libGLcore's count is h ceil(w
;   bits / 32), __glvenim_ReadPixels: gfx/hlex.asm RDK_GL).  A channel is 12 bits, c: in 8 bits c >>
;   4, in 16 c << 4 | c >> 8 and in 32 c << 20 | c << 8 | c >> 4.  CONFIRMED from 6.5.22's ge.u, whose
;   table (0xFFEFDFD4) has the FCG packer's nibble lists by format and type; 8 and 16 bits also from
;   the MPG's registers 0x20-0x31 as 5.3's and 6.2's set them (gt3's reads under venice JIT, getest
;   -r, GETEST_MPGF: Comp 1-4 in GL's order, TruncPad 2 and 3).  GL_ALPHA's 16 and 32 bits take their
;   low nibble from R's place there (0x0BBA0000), where u.hi A4 puts A too (INFERRED): here A's own.
; - The stencil (the depth band's B) and the colour index are integers, 12 bits at most (GL_BYTE's 7
;   bits: GL's mask), or that number as a float (CONFIRMED from ge.u's code, 6.5.22's 0xFFEBB3A8 for
;   both, and for the stencil from its stores on made-up pixels, 2026-12-22; the GEs also cut an index
;   to the clamp, and to 11 bits for GL_SHORT and GL_INT, a stencil to 7: not here).
; - GL_DEPTH_COMPONENT: the depth band's D as ge.u's float of it, (D - D0) / (D1 - D0) in its
;   arithmetic, D0 and D1 the depths of glDepthRange's 0 and 1 (gfx/hlex.asm RDK_DEPTHF: CONFIRMED
;   2026-12-08, venice JIT's floats from ge.u's own stage, bit for bit, on GETEST_FAKEFB's depths;
;   until then venice JIT read references there, not depths: gfx/raster.asm raster_read_kind), and
;   for the integer types the GEF's 12 bits of that float (hx_fint), as a channel's (CONFIRMED
;   2026-12-22, the same way).  5.3's and 6.2's libGLcore read GL_INT and GL_UNSIGNED_INT as floats
;   and convert them (CONFIRMED from 5.3's code: gt3's depth_ui and copydepth); 6.5.22's sends every
;   type as it is, so a depth read as GL_UNSIGNED_INT has 12 bits there.
;   DEPTH_SCALE and DEPTH_BIAS aren't the GEs': glPixelTransferf keeps them and sends neither, only
;   setting the context's flag 0x200 while the pair isn't 1 and 0 (sub_DB32560, CONFIRMED from its
;   code), which makes 5.3's libGLcore send u.hi 86.
; - u.hi 86 (OpenGL's, since 2026-12-04): glReadPixels through the GEs' float path, {w, h, x, y,
;   n, 0, h - 1, w - 1}, n the channels the GEs fetch.  5.3's libGLcore sends it for an RGB-mode
;   read whose format, type or transfer flags ask for it (GL_RGB, the luminance formats, GL_ALPHA,
;   GL_RED .. GL_BLUE; GL_FLOAT and the signed types; a scale, bias or map: CONFIRMED from its
;   code); IRIX 6.2's chooses differently (gt3: GL_LUMINANCE, GL_RED and GL_RGBA floats and
;   GL_LUMINANCE_ALPHA bytes by u.hi 86, GL_RGB and GL_ALPHA bytes by u.hi 87).  The format's
;   components (rd_fn, rd_fsrc; the luminance R + G + B) as floats, unsigned bytes or unsigned
;   shorts (GL_FLOAT, GL_UNSIGNED_BYTE, GL_UNSIGNED_SHORT), through glPixelTransfer's scales and
;   biases (u.hi 8F) and, under MAP_COLOR, the maps R_TO_R .. A_TO_A as hgl_lrectf takes them
;   (gfx/hlex.asm RDK_FLOAT: each channel c as c x 4097 / 2^24, INFERRED from ge.u's floats under
;   venice JIT; the order of the stages a GUESS).  6.5.22's sends it for the luminance formats, for
;   the signed types and GL_FLOAT, and for a transfer (CONFIRMED from its code).  An integer is the
;   GEF's 12 bits of the float (hx_fint).
; - A format or type not in the tables (GL_BITMAP: libGLcore copies no word of the answer) gets ABGR
;   words, logged once.
; The open record goes out first (the read sees everything drawn before it).  Clobbers rax, rcx,
; rdx, r8-r11
hgl_rdmode:
  push rbx
  push rsi
  push rdi
  sub rsp, 32
  mov rsi, rcx
  mov edi, edx
  call rec_flush
  mov rbx, [gcur]
  mov eax, [rbx + gls.wx]                         ; the window's origin
  mov [rsi + rdm_t.dx], eax
  mov eax, [rbx + gls.wy]
  mov [rsi + rdm_t.dy], eax
  mov dword [rsi + rdm_t.shr], 0
  cmp dword [rbx + gls.ogl], 0
  jne .ogl
  xor eax, eax                                    ; IRIS GL: PM_TTOB
  cmp dword [rbx + gls.ttob], 0
  setne al
  mov [rsi + rdm_t.ttob], eax
  mov eax, [rbx + gls.psize]
  cmp edi, 3                                      ; (rectread, readpixels: 16 bits)
  jb .bpp
  mov eax, 16
  cmp edi, 5                                      ; (readRGB: 32)
  jb .bpp
  mov eax, 32
.bpp:
  mov [rsi + rdm_t.bpp], eax
  mov eax, [rbx + gls.dmode]                      ; (a plane draw mode: its planes)
  cmp eax, 0x20
  je .plane
  cmp eax, 0x40
  je .plane
  cmp eax, 0x80
  je .plane
  mov eax, [rbx + gls.rbank]
  test eax, eax
  js .depth
  and eax, 1
  mov [rsi + rdm_t.band], eax
  mov ecx, RDK_RED                                ; (readpixels)
  cmp edi, 4
  je .kind
  ja .abgr                                        ; (readRGB)
  mov ecx, RDK_INDEX
  cmp dword [rbx + gls.rgb], 0
  je .kind
.abgr:
  mov ecx, RDK_ABGR
.kind:
  mov [rsi + rdm_t.kind], ecx
  jmp .out
.plane:
  cmp edi, 5
  jne .pl
  mov dword [rsi + rdm_t.shr], 4
.pl:
  mov r8, rbx
  call gl_plane
  shr eax, 4
  and eax, 3
  mov ecx, RDK_POPUP                              ; the plane words (vk_read_fb's source 4): the
  mov dword [rsi + rdm_t.band], 4                 ; popup planes, the overlay's banks or the
  jz .kind                                        ; underlay
  lea ecx, [rax + RDK_OVERLAY0 - 1]
  jmp .kind
.depth:
  mov dword [rsi + rdm_t.band], 3
  mov ecx, RDK_DEPTH
  cmp edi, 4
  jb .kind
  mov ecx, RDK_NONE                               ; (readpixels)
  je .kind
  mov ecx, RDK_DEPTHF8                            ; (readRGB)
  jmp .kind
.ogl:
  mov dword [rsi + rdm_t.ttob], 0
  mov eax, [rbx + gls.gldisp]                     ; FRONT: the bank on display; BACK: the other;
  mov ecx, [rbx + gls.glrd]                       ; glReadBuffer's (hgl_glrb), or GL's default:
  cmp ecx, 0x404                                  ; BACK when double buffered, else FRONT (LEFT
  je .front                                       ; too, as the GEs choose)
  cmp ecx, 0x400
  je .front
  cmp ecx, 0x405
  je .back
  cmp ecx, 0x402
  je .back
  test byte [rbx + gls.gldb], GDB_BACK
  jz .front
.back:
  xor eax, 1
.front:
  and eax, 1
  mov [rsi + rdm_t.band], eax
  mov dword [rsi + rdm_t.bpp], 32
  mov dword [rsi + rdm_t.kind], RDK_ABGR
  mov eax, [rbx + gls.rtype]                      ; the type: a component's bits (ecx) and RDT_*
  cmp eax, 9
  ja .onot
  lea rdx, [rd_ty]
  movzx ecx, byte [rdx + rax*2]
  test ecx, ecx
  jz .onot
  movzx edx, byte [rdx + rax*2 + 1]
  mov [rsi + rdm_t.gty], edx
  mov [rsi + rdm_t.gbits], ecx
  mov eax, [rbx + gls.rfmt]                       ; the format
  cmp eax, 12
  ja .onot
  cmp edi, 2
  je .ofloat
  cmp eax, 9                                      ; GL_DEPTH_COMPONENT: from the depth band
  jne .ocol
  mov dword [rsi + rdm_t.band], 3
  mov dword [rsi + rdm_t.kind], RDK_DEPTHF
  mov [rsi + rdm_t.bpp], ecx
  jmp .out
.ocol:
  lea r8d, [rax - 7]                              ; (GL_COLOR_INDEX, GL_STENCIL_INDEX: every type)
  cmp r8d, 2
  jb .opack
  cmp edx, RDT_UINT                               ; a channel in a signed type or a float: the
  jne .ofloat                                     ; float path's (no library sends it so)
  cmp ecx, 8
  jne .opack
  test eax, eax                                   ; GL_ABGR_EXT's bytes
  jz .out
  cmp eax, 2                                      ; GL_RGBA's
  je .rgba
.opack:                                           ; GL's components, packed (rd_gln, rd_gsrc)
  lea rdx, [rd_gln]
  movzx r8d, byte [rdx + rax]
  test r8d, r8d
  jz .ofloat                                      ; (the luminance formats, as above)
  mov [rsi + rdm_t.gn], r8d
  imul r8d, ecx
  mov [rsi + rdm_t.bpp], r8d
  lea rdx, [rd_gsrc]
  mov ecx, [rdx + rax*4]
  mov [rsi + rdm_t.gsrc], ecx
  mov dword [rsi + rdm_t.kind], RDK_GL
  cmp eax, 8                                      ; GL_STENCIL_INDEX: from the depth band
  jne .out
  mov dword [rsi + rdm_t.band], 3
  jmp .out
.rgba:
  mov dword [rsi + rdm_t.kind], RDK_RGBA
  jmp .out
.ofloat:                                          ; u.hi 86: the GEs' float path (RDK_FLOAT),
  lea rdx, [rd_fn]                                ; the format's components (rd_fn, rd_fsrc) ...
  movzx r8d, byte [rdx + rax]
  test r8d, r8d
  jz .onot
  mov [rsi + rdm_t.gn], r8d
  imul r8d, ecx
  mov [rsi + rdm_t.bpp], r8d
  lea rdx, [rd_fsrc]
  mov ecx, [rdx + rax*4]
  mov [rsi + rdm_t.gsrc], ecx
  mov dword [rsi + rdm_t.kind], RDK_FLOAT
  xor ecx, ecx                                    ; ... glPixelTransfer's scales and biases ...
.ofsb:
  mov eax, [rbx + gls.ptsb + rcx*8]
  mov [rsi + rdm_t.fs + rcx*4], eax
  mov eax, [rbx + gls.ptsb + rcx*8 + 4]
  mov [rsi + rdm_t.fb + rcx*4], eax
  inc ecx
  cmp ecx, 4
  jb .ofsb
  mov dword [rsi + rdm_t.fmap], 0                 ; ... and MAP_COLOR's maps, R_TO_R .. A_TO_A,
  cmp dword [rbx + gls.ptmap], 0                  ; as hgl_lrectf takes them (ge.u's static
  je .out                                         ; table's 0s: every value 0)
  cmp dword [rbx + gls.pmz], 0
  je .ofmap
  xor ecx, ecx
.ofz:
  mov dword [rsi + rdm_t.fs + rcx*4], 0
  mov dword [rsi + rdm_t.fb + rcx*4], 0
  inc ecx
  cmp ecx, 4
  jb .ofz
  jmp .out
.ofmap:
  call pm_table
  mov [rsi + rdm_t.fmtab], rax
  mov dword [rsi + rdm_t.fmn], PM_WORDS
  xor ecx, ecx
.ofm:
  mov eax, [rbx + gls.pmoff + 6*4 + rcx*4]
  mov [rsi + rdm_t.fmoff + rcx*4], eax
  mov eax, [rbx + gls.pmsz + 6*4 + rcx*4]
  dec eax
  vcvtsi2ss xmm0, xmm0, eax
  vmovss [rsi + rdm_t.fmsz + rcx*4], xmm0
  inc ecx
  cmp ecx, 4
  jb .ofm
  mov dword [rsi + rdm_t.fmap], 1
  jmp .out
.onot:                                            ; (not modelled: ABGR words, logged once)
  bts dword [rd_logged], 0
  jc .out
  LOG "hle: glReadPixels' format not modelled (answered as GL_ABGR_EXT bytes): u.hi 7C 0x0D ", \
      HEX32 dword [rbx + gls.rfmt], ", 0x0E ", HEX32 dword [rbx + gls.rtype], NL
.out:
  add rsp, 32
  pop rdi
  pop rsi
  pop rbx
  ret

; ── OpenGL's readbacks (hle-opengl.md "Readbacks"; libGLcore venice_get, venice_get_special(2),
; venice_wait_rdata) ──────────────────────────────────────────────────────────────────────────────
; A program waits for each, so each has an answer (live, one missing hangs it): the rmap page as
; every readback (hle.asm h_glans, rdata: word 0 the flag), libGLcore taking word 1 (the values'
; count, for glGetLight / Material / TexGen) and the values from word 2.  Each routine leaves the
; answer from word 1 in gr_buf: rax = gr_buf, edx = its words.  Values the HLE doesn't keep are 0.

; gr_zero(words ecx) -> rax = gr_buf, its first ecx words 0.  Clobbers rcx, rdx
gr_zero:
  lea rax, [gr_buf]
  xor edx, edx
.z:
  mov dword [rax + rcx*4 - 4], edx
  dec ecx
  jnz .z
  ret

; u.lo AD (1 word): a GL error libGLcore records (__glSetError, __glven_dlerror: GL_INVALID_ENUM
; 0x500 ...): the first one since glGetError last asked is kept (GL's error flag)
hgl_glerrrec:
  test edx, edx
  jz .out
  mov r8, [gcur]
  cmp dword [r8 + gls.glerr], 0
  jne .out
  mov eax, [rcx]
  mov [r8 + gls.glerr], eax
.out:
  ret

; u.hi E8 {0xDBDBDBDB}: glGetError: the error kept, then none
hgl_glerr:
  mov ecx, 2
  call gr_zero
  mov r8, [gcur]
  mov ecx, [r8 + gls.glerr]
  mov [rax + 4], ecx
  mov dword [r8 + gls.glerr], 0
  mov edx, 2
  ret

; u.hi ED {0xBABECAFE}: glGetPolygonStipple: 32 rows from word 2 (libGLcore copies 128 bytes): the
; rows glPolygonStipple last sent (u.lo B3, hgl_glstipple), as the GEs answer them (CONFIRMED by
; injection, probes gst1 and gst2: 5.3's ge.u and 6.2's); a new OpenGL context's are all ones
hgl_glstip:
  mov ecx, 33
  call gr_zero
  mov r8, [gcur]
  COPYD rax + 4, r8 + gls.prow, 32
  mov edx, 33
  ret

; u.hi E2 {i}: glGetClipPlane: plane i (libGLcore sends 0-5, not CLIP_PLANE0 + i) as 4 floats from
; word 2, which libGLcore makes doubles: the plane in eye space as glClipPlane left it (hgl_clipdef),
; as the GEs answer (CONFIRMED by injection, probes gcp1 and gcp2: a plane defined under a translate
; and a scale comes back as GL's eye-space plane, in both releases); one never defined (0, 0, 0, 0)
hgl_glclip:
  mov r9d, [rcx]
  mov ecx, 5
  call gr_zero
  cmp r9d, 6
  jae .out
  mov r8, [gcur]
  shl r9d, 4
  vmovups xmm0, [r8 + gls.cpl + r9]
  vmovups [rax + 4], xmm0
.out:
  mov edx, 5
  ret

; u.hi EE {0xBABEFEED}: venice_get_current's block (glGet of the current values, libGLcore's kind 3):
; byte 0 the colour (4 floats), 0x10 the index, 0x14 the normal (3), 0x20 the texture coordinate
; (4), 0x30 the raster colour (4), 0x40 its index, 0x44 its texture coordinate (4), 0x54 the raster
; position (4: window x, y, z, w), 0x64 its valid flag, 0x68 its distance, 0x6C the edge flag, all
; floats (venice_get_current's offsets), after word 1's count, 28, which libGLcore doesn't read.  As
; the GEs answer (CONFIRMED by injection into bt2, probes gcu1 and gcu2; gcu3's 96 positions): the
; colour and the index one place, the index the colour's red (in RGB mode the colour's red, in
; colour-index mode glIndex's index with the colour's green, blue and alpha, glColor ignored:
; hgl_glc3f); the raster's colour, index and texture coordinate those glRasterPos took (rasterpos:
; in RGB mode the colour, in colour-index mode the index rounded; GL's defaults before one); its
; position the window's x and y on the vertex grid's corners, floor(16 v + 3/128) / 16 (the
; vertices' GL_SNAP_UP: gl.vert snap; gcu3's six fractions from 0.9775 up rule out plain floor), z
; and the clip w as floats; its distance 0 (GL's would be the eye's, 8.45 in gcu1)
hgl_glcur:
  push rbx
  mov ecx, 29
  call gr_zero
  mov rbx, [gcur]
  mov dword [rax], 28
  vmovups xmm0, [rbx + gls.col]                   ; the colour, its red the index in colour-index
  vmovups [rax + 4], xmm0                         ; mode, and the index
  mov ecx, [rbx + gls.col]
  cmp dword [rbx + gls.rgb], 0
  jne .ci
  mov ecx, [rbx + gls.cidx]
  mov [rax + 4], ecx
.ci:
  mov [rax + 4 + 0x10], ecx
  vmovups xmm0, [rbx + gls.nrm]                   ; the normal (3)
  vmovss [rax + 4 + 0x14], xmm0
  vextractps [rax + 4 + 0x18], xmm0, 1
  vextractps [rax + 4 + 0x1C], xmm0, 2
  vmovups xmm0, [rbx + gls.tc]                    ; the texture coordinates (s, t, r, q)
  vmovups [rax + 4 + 0x20], xmm0
  vmovups xmm0, [rbx + gls.rpcol]                 ; the raster colour, index and coordinates
  vmovups [rax + 4 + 0x30], xmm0
  mov ecx, [rbx + gls.rpidx]
  mov [rax + 4 + 0x40], ecx
  vmovups xmm0, [rbx + gls.rptc]
  vmovups [rax + 4 + 0x44], xmm0
  vmovss xmm0, [rbx + gls.rpfx]                   ; the raster position (x, y on the grid, z, w)
  call rp_snap
  vmovss [rax + 4 + 0x54], xmm0
  vmovss xmm0, [rbx + gls.rpfy]
  call rp_snap
  vmovss [rax + 4 + 0x58], xmm0
  mov ecx, [rbx + gls.rpfz]
  mov [rax + 4 + 0x5C], ecx
  mov ecx, [rbx + gls.rpfw]
  mov [rax + 4 + 0x60], ecx
  xor ecx, ecx                                    ; valid (as a float: libGLcore's type for it)
  cmp dword [rbx + gls.rpv], 0
  je .iv
  mov ecx, 0x3f800000
.iv:
  mov [rax + 4 + 0x64], ecx
  mov ecx, 0x3f800000                             ; EDGE_FLAG: glEdgeFlag's, as the GEs answer it
  cmp dword [rbx + gls.enof], 0                   ; (probe gcu1: 0.0 after glEdgeFlag(FALSE))
  je .ef
  xor ecx, ecx
.ef:
  mov [rax + 4 + 0x6C], ecx
  mov edx, 29
  pop rbx
  ret
rp_snap:                                          ; (xmm0: floor(16 v + 3/128) / 16; clobbers
  vcvtss2sd xmm0, xmm0, xmm0                      ; nothing else)
  vmulsd xmm0, xmm0, [d_16]
  vaddsd xmm0, xmm0, [d_snapup]
  vroundsd xmm0, xmm0, xmm0, 1
  vmulsd xmm0, xmm0, [d_16th]
  vcvtsd2ss xmm0, xmm0, xmm0
  ret

; u.lo 7C {light, pname, 0}: glGetLightfv / iv: the count, then floats (libGLcore reads word 1):
; AMBIENT, DIFFUSE, SPECULAR 4 (alpha 1), POSITION 4, SPOT_DIRECTION 3 (eye space, as kept),
; SPOT_EXPONENT, SPOT_CUTOFF (degrees, from the cosine kept), the attenuations 1
hgl_gllget:
  push rbx
  push rsi
  sub rsp, 40
  mov rsi, rcx
  mov ecx, 5
  call gr_zero
  xor edx, edx
  mov eax, [rsi]
  sub eax, 0x4000
  cmp eax, 8
  jae .done
  mov rbx, [gcur]
  imul eax, eax, LT_WORDS * 4
  lea rcx, [rbx + gls.lights + rax]
  lea r9, [lt_tab]
  mov eax, [rsi + 4]
  call ml_find
  test r9, r9
  jz .done
  cmp byte [r9 + 5], MLR_CUT
  je .cut
  call ml_get
  jmp .done
.cut:
  lea rax, [gr_buf]
  mov dword [rax + 4], 0x43340000                 ; (180: no spot)
  movzx edx, byte [r9 + 2]
  vmovss xmm0, [rcx + rdx*4]
  vucomiss xmm0, [f_m1]
  jb .cut1
  vcvtss2sd xmm0, xmm0, xmm0                      ; acos(c) = atan2(sqrt(1 - c^2), c), in degrees
  vmovsd [rsp + 32], xmm0
  fld qword [rsp + 32]
  fld st0
  fmul st0, st0
  fld1
  fsubrp st1, st0
  fsqrt
  fxch st1
  fpatan
  fdiv qword [d_rad]
  fstp dword [rax + 4]
.cut1:
  mov edx, 1
.done:
  lea rax, [gr_buf]
  mov [rax], edx
  inc edx
  add rsp, 40
  pop rsi
  pop rbx
  ret

; u.lo 7D {face, pname, 0}: glGetMaterialfv / iv (FRONT 0x404, BACK 0x405): the count, then floats:
; AMBIENT, DIFFUSE (its alpha), SPECULAR, EMISSION 4 (alpha 1 but the diffuse's), SHININESS 1,
; COLOR_INDEXES 3
hgl_glmget:
  push rbx
  push rsi
  sub rsp, 40
  mov rsi, rcx
  mov ecx, 5
  call gr_zero
  mov rbx, [gcur]
  lea rcx, [rbx + gls.mat]
  cmp dword [rsi], 0x405
  jne .f
  lea rcx, [rbx + gls.bmat]
.f:
  xor edx, edx
  lea r9, [mt_tab]
  mov eax, [rsi + 4]
  call ml_find
  test r9, r9
  jz .done
  call ml_get
.done:
  lea rax, [gr_buf]
  mov [rax], edx
  inc edx
  add rsp, 40
  pop rsi
  pop rbx
  ret

; ml_find(r9 = mt_tab or lt_tab, eax = a pname) -> r9 = its first entry, 0 for none.  Clobbers r10
ml_find:
  movzx r10d, word [r9]
  test r10d, r10d
  jz .none
  cmp r10d, eax
  je .out
  add r9, ML_SIZE
  jmp ml_find
.none:
  xor r9d, r9d
.out:
  ret

; ml_put(r9 = the entry, rcx = the material or light, rdx = the four values): the words the entry
; keeps.  Clobbers eax, r10, r11, xmm1
ml_put:
  movzx eax, byte [r9 + 2]
  lea r10, [rcx + rax*4]
  movzx r11d, byte [r9 + 3]
  xor eax, eax
.w:
  vmovss xmm1, [rdx + rax*4]
  vmovss [r10 + rax*4], xmm1
  inc eax
  cmp eax, r11d
  jb .w
  ret

; ml_get(r9 = the entry, rcx = the material or light) -> edx = the words answered, into gr_buf from
; word 1: the kept words, then 1.0 (the alpha GL answers).  Clobbers eax, rcx, r10, r11, xmm1
ml_get:
  movzx eax, byte [r9 + 2]
  lea r10, [rcx + rax*4]
  movzx r11d, byte [r9 + 3]
  movzx edx, byte [r9 + 4]
  lea rcx, [gr_buf]
  xor eax, eax
.w:
  cmp eax, edx
  jae .out
  vmovss xmm1, [f_one]
  cmp eax, r11d
  jae .put
  vmovss xmm1, [r10 + rax*4]
.put:
  vmovss [rcx + 4 + rax*4], xmm1
  inc eax
  jmp .w
.out:
  ret

; u.lo 7E {coord, pname, 0}: glGetTexGen (S 0x2000 .. Q 0x2003): the count, then floats, as the
; GEs answer it.  IRIX 5.3's from a block of their own (the context's 0x7284: GE_OPENGL_GET_TEX_GEN,
; ge.u sub_FFEF0060) that only the context's set-up writes, so whatever glTexGen did:
; TEXTURE_GEN_MODE 0x2500 1, EYE_LINEAR (0x2400); OBJECT_PLANE 0x2501 and EYE_PLANE 0x2502 4, S's
; (1, 0, 0, 0), T's (0, 1, 0, 0), R's and Q's 0 (CONFIRMED by injection into bt2, 2026-12-03:
; venice JIT answered these after glTexGen had set others).  IRIX 6.2's (g_hle_vf VF_TGGET) answer
; glTexGen's state: their block (ctx + 0x7460, 0x24 bytes a coordinate: the mode, the eye plane,
; the object plane; GE_OPENGL_GET_TEX_GEN sub_FFEED9E0, CONFIRMED from its code) holds what
; glTexGen set, the mode as GL's enum, the object plane as given and the eye plane as the GEs keep
; it, |det M| (p M^-1) (tg_eye; CONFIRMED by injection, probe tg62: a plane given under a
; modelview of determinant 4 came back 4 times GL's; the code that puts it in the block not
; found), the set-up's the same as 5.3's but EYE_LINEAR for all four (sub_FFEE7720; R's and Q's
; mode here none).  Patch 918's ge.u reads the block 6.2's does (sub_FFEEDA20), but no recorded
; OpenGL context of 918 is at hand to test it: 5.3's answer (not known).  A coordinate or pname
; the GEs don't know: no values (the GEs read past the block)
hgl_gltgget:
  push rbx
  push rsi
  sub rsp, 40
  mov rsi, rcx
  call ogl
  mov ecx, 5
  call gr_zero
  xor edx, edx
  mov ecx, [rsi]
  sub ecx, 0x2000
  cmp ecx, 4
  jae .done
  mov r8d, [rsi + 4]
  test dword [g_hle_vf], VF_TGGET
  jnz .st
  cmp r8d, 0x2500
  je .mode
  cmp r8d, 0x2501
  je .plane
  cmp r8d, 0x2502
  jne .done
.plane:
  mov edx, 4
  cmp ecx, 2                                      ; S (1, 0, 0, 0), T (0, 1, 0, 0), R and Q 0
  jae .done
  mov dword [rax + 4 + rcx*4], 0x3f800000
  jmp .done
.mode:
  mov dword [rax + 4], 0x46100000                 ; 9216.0: EYE_LINEAR
  mov edx, 1
.done:
  lea rax, [gr_buf]
  mov [rax], edx
  inc edx
  add rsp, 40
  pop rsi
  pop rbx
  ret
.st:                                              ; IRIX 6.2's: the state
  mov r9, [gcur]
  cmp r8d, 0x2500
  je .smode
  lea r10, [r9 + gls.tgobj]
  cmp r8d, 0x2501
  je .spl
  lea r10, [r9 + gls.tgplane]
  cmp r8d, 0x2502
  jne .done
.spl:
  shl ecx, 4
  vmovups xmm0, [r10 + rcx]
  vmovups [rax + 4], xmm0
  mov edx, 4
  jmp .done
.smode:
  mov ecx, [r9 + gls.tgmode + rcx*4]             ; CONTOUR 2, LINEAR 3, SPHEREMAP 4 back to
  sub ecx, 2                                      ; EYE_LINEAR, OBJECT_LINEAR, SPHERE_MAP; none
  cmp ecx, 3                                      ; (R's and Q's from the set-up) EYE_LINEAR
  jb .sm
  xor ecx, ecx
.sm:
  add ecx, 0x2400
  vcvtsi2ss xmm0, xmm0, ecx
  vmovss [rax + 4], xmm0
  mov edx, 1
  jmp .done

; u.hi E7 {pname}: glGet*'s values the GEs keep (libGLcore's __gl_adapters, kind 2: 106 pnames, a
; type and a count each: 3 floats, 4 integers, 0x12 doubles (low word first: libGLcore swaps
; them), 0x13 floats glGetIntegerv maps as GL maps colours and normals; hle-opengl.md
; "Readbacks").  The modelview and projection matrices, IRIX 6.2's colour matrix (0x80B1: as
; the modelview's, from word 2; CONFIRMED by injection, probe cmat1), the scissor box, READ_BUFFER,
; INDEX_WRITEMASK and the blend equation LOGIC_OP here, every other pname from glget_tab; a pname in
; neither 0.  Always 33 words: word 1 0 (libGLcore takes the count from its table), then 32 from
; word 2
hgl_glget:
  push rbx
  push rsi
  push rdi
  sub rsp, 32
  mov esi, [rcx]
  mov ecx, 33
  call gr_zero
  mov rbx, [gcur]
  lea rdx, [gr_buf + 4]
  cmp esi, 0x0BA6
  je .mv
  cmp esi, 0x0BA7
  je .pj
  cmp esi, 0x80B1
  je .cm
  cmp esi, 0x0C10
  je .sb
  cmp esi, 0x0C02
  je .rb
  cmp esi, 0x0C21
  je .im
  cmp esi, 0x8009
  jne .tb
  mov eax, 0x0BF1                                 ; BLEND_EQUATION_EXT: LOGIC_OP (glleq), else
  cmp dword [rbx + gls.glleq], 0                  ; the table's
  je .tb
  mov [rdx], eax
  jmp .done
.im:                                              ; INDEX_WRITEMASK: glIndexMask's word as it came;
  mov eax, [rbx + gls.cimask]                     ; before one, 0 in RGB mode, in colour index the
  cmp dword [rbx + gls.cimset], 0                 ; window's bits (6.5.22's GE_OPENGL_CONFIG,
  jne .imset                                      ; CONFIRMED from its code)
  xor eax, eax
  cmp dword [rbx + gls.rgb], 0
  jne .imset
  mov eax, [rbx + gls.imaskn]
  xor eax, 0xfff
.imset:
  mov [rdx], eax
  jmp .done
.tb:
  lea r8, [glget_tab]                             ; the pname's entry
.find:
  movzx eax, word [r8]
  test eax, eax
  jz .done
  cmp eax, esi
  je .hit
  add r8, GG_SIZE
  jmp .find
.hit:
  movzx r9d, word [r8 + 4]                        ; r9 the field, r10d the words, r11d k
  add r9, rbx
  movzx r10d, byte [r8 + 3]
  mov r11d, [r8 + 8]
  movzx eax, byte [r8 + 2]
  cmp eax, GG_COPY
  je .copy
  cmp eax, GG_FLAG
  je .flag
  cmp eax, GG_BITS
  je .bits
  cmp eax, GG_TAB
  je .tab
  cmp eax, GG_DBL
  je .dbl
.k:                                               ; GG_K: k, n times
  mov [rdx], r11d
  add rdx, 4
  dec r10d
  jnz .k
  jmp .done
.copy:                                            ; GG_COPY: n words, then k (0: the answer's own)
  mov eax, [r9]
  mov [rdx], eax
  add r9, 4
  add rdx, 4
  dec r10d
  jnz .copy
  mov [rdx], r11d
  jmp .done
.flag:                                            ; GG_FLAG: 1 for a field not 0
  xor eax, eax
  cmp dword [r9], 0
  setne al
  mov [rdx], eax
  jmp .done
.bits:                                            ; GG_BITS: word i ((field >> (shift + i)) & mask)
  movzx ecx, byte [r8 + 6]                        ; + k
  movzx edi, byte [r8 + 7]
.b:
  FIELD eax, [r9], cl, edi
  add eax, r11d
  mov [rdx], eax
  add rdx, 4
  inc ecx
  dec r10d
  jnz .b
  jmp .done
.tab:                                             ; GG_TAB: gg_enums[k + ((field >> shift) & mask)]
  movzx ecx, byte [r8 + 6]
  movzx edi, byte [r8 + 7]
  FIELD eax, [r9], cl, edi
  add eax, r11d
  lea rcx, [gg_enums]
  mov eax, [rcx + rax*4]
  mov [rdx], eax
  jmp .done
.dbl:                                             ; GG_DBL: n floats as doubles, low word first
  vcvtss2sd xmm0, xmm0, dword [r9]
  vmovq rax, xmm0
  mov [rdx], eax
  shr rax, 32
  mov [rdx + 4], eax
  add r9, 4
  add rdx, 8
  dec r10d
  jnz .dbl
  jmp .done
.mv:
  call vtop
  jmp .m16
.pj:
  mov ecx, [rbx + gls.psp]
  shl ecx, 6
  lea rax, [rbx + gls.ps + rcx]
  jmp .m16
.cm:
  mov ecx, [rbx + gls.cmsp]
  shl ecx, 6
  lea rax, [rbx + gls.cm + rcx]
.m16:
  lea rdx, [gr_buf + 4]
  COPYD rdx, rax, 16
  jmp .done
.sb:
  mov eax, [rbx + gls.glsc]                       ; x, y, w, h
  mov [rdx], eax
  mov ecx, [rbx + gls.glsc + 8]
  sub ecx, eax
  inc ecx
  mov [rdx + 8], ecx
  mov eax, [rbx + gls.glsc + 4]
  mov [rdx + 4], eax
  mov ecx, [rbx + gls.glsc + 12]
  sub ecx, eax
  inc ecx
  mov [rdx + 12], ecx
  jmp .done
.rb:                                              ; READ_BUFFER: glReadBuffer's mode, or GL's
  mov eax, [rbx + gls.glrd]                       ; default: FRONT, BACK when double buffered
  test eax, eax
  jnz .rbk
  mov eax, [rbx + gls.gldb]
  and eax, GDB_BACK
  add eax, 0x404
.rbk:
  mov [rdx], eax
.done:
  lea rax, [gr_buf]
  mov edx, 33
  add rsp, 32
  pop rdi
  pop rsi
  pop rbx
  ret

; ── copies into texture memory (re-raster.md "Frame buffer to texture memory") ─────────────────────

; u.hi 60 (26 words): a copy of the frame buffer into texture memory, made at u.hi FF (hgl_tcgo): OpenGL's
; glCopyTexSubImage2DEXT (glCopyTexImage2DEXT too), IRIS GL's fbsubtexload and texdef2d with TX_FRAMEBUFFER_SRC
; (shad's shadow maps; docs/irix-fixes.md).  Its words (INFERRED 2026-12-06 by injection into 6.2's
; cp.u and ge.u, docs/re-cp.md "Frame buffer to texture memory"): 0 not 0, no copy; 2 / 3 the texture's bank and
; offset (0x3010 = 0x600000 | both); 6 / 7 its W and H; 8 / 9 the source's x and y in the window; 10 the kind
; (venice.h DST_TEXEL_*); 11-14 s0, t0, s1 and t1, the texels made; 19 the components; 17 / 18 a scale and bias
; (1.0 and 0 in every copy seen; others not modelled); no effect found of the rest
hgl_tcdef:
  cmp edx, 20
  jb .out
  mov r8, [gcur]
  mov eax, 26
  cmp edx, eax
  cmova edx, eax
  xor eax, eax
.w:
  mov r9d, [rcx + rax*4]
  mov [r8 + gls.tcw + rax*4], r9d
  inc eax
  cmp eax, edx
  jb .w
  mov dword [r8 + gls.tcp], 1
.out:
  ret

; hgl_tcgo() -> eax = 1 when the current bank had a copy waiting (u.hi 60), made now (u.hi FF; none when its word
; 0 isn't 0): texels s0..s1 x t0..t1 asked for (words 11-14) of the word 6 x word 7 texture at 0x600000 | word 2
; | word 3, of kind word 10 with word 19 components, the read's first pixel at the window's origin plus (word 8,
; word 9) (until 2026-12-06 words 0 and 1, which shad's copies send as 0 as well), placed as ge.u places them
; (raster_gl_tcopy: texel (s0 & ~1, t0 rounded up to even) that pixel), from the buffer the context reads
; (IRIS GL: readsource's bank, u.hi A2's word 7, -1 the depth; OpenGL: glReadBuffer's, as cp_snap takes it), after
; the open record: a tcb_t through g_hle_tcopy (getest -r) or to raster.asm raster_gl_tcopy, which makes it as
; venice JIT's copies are made (tcopy.comp).  0 when none waited.
hgl_tcgo:
  push rbx
  push rsi
  sub rsp, 40 + 48
  mov rbx, [gcur]
  xor eax, eax
  cmp dword [rbx + gls.tcp], 0
  je .out
  mov dword [rbx + gls.tcp], 0
  cmp dword [rbx + gls.tcw], 0
  jne .made
  call rec_flush
  lea rsi, [rsp + 40]
  mov eax, [rbx + gls.wx]
  add eax, [rbx + gls.tcw + 8*4]
  mov [rsi + tcb_t.x0], eax
  mov eax, [rbx + gls.wy]
  add eax, [rbx + gls.tcw + 9*4]
  mov [rsi + tcb_t.y0], eax
  mov eax, [rbx + gls.tcw + 6*4]
  mov [rsi + tcb_t.w], eax
  mov eax, [rbx + gls.tcw + 7*4]
  mov [rsi + tcb_t.h], eax
  mov eax, [rbx + gls.tcw + 11*4]
  mov [rsi + tcb_t.s0], eax
  mov eax, [rbx + gls.tcw + 12*4]
  mov [rsi + tcb_t.t0], eax
  mov eax, [rbx + gls.tcw + 13*4]
  mov [rsi + tcb_t.s1], eax
  mov eax, [rbx + gls.tcw + 14*4]
  mov [rsi + tcb_t.t1], eax
  mov eax, [rbx + gls.tcw + 10*4]
  mov [rsi + tcb_t.kind], eax
  mov eax, [rbx + gls.tcw + 19*4]
  mov [rsi + tcb_t.n], eax
  mov eax, [rbx + gls.tcw + 2*4]
  or eax, [rbx + gls.tcw + 3*4]
  or eax, 0x600000
  mov [rsi + tcb_t.place], eax
  mov eax, [rbx + gls.rbank]                      ; IRIS GL: readsource's bank, -1 the depth
  cmp dword [rbx + gls.ogl], 0
  jne .ogl
  test eax, eax
  jns .front
  mov eax, 2
  jmp .src
.ogl:
  mov eax, [rbx + gls.gldisp]                     ; OpenGL: FRONT the bank on display, BACK the other
  mov ecx, [rbx + gls.glrd]                       ; (glReadBuffer's, or BACK when double buffered)
  cmp ecx, 0x404
  je .front
  cmp ecx, 0x400
  je .front
  cmp ecx, 0x405
  je .back
  cmp ecx, 0x402
  je .back
  test byte [rbx + gls.gldb], GDB_BACK
  jz .front
.back:
  xor eax, 1
.front:
  and eax, 1
.src:
  mov [rsi + tcb_t.src], eax
  mov rcx, rsi
  mov rax, [g_hle_tcopy]
  test rax, rax
  jnz .call
  lea rax, [raster_gl_tcopy]
.call:
  call rax
.made:
  mov eax, 1
.out:
  add rsp, 40 + 48
  pop rsi
  pop rbx
  ret

; ── clear (hle-irisgl.md "u.lo 85") ──────────────────────────────────────────────────────────────
; u.lo 85 (3 words): {mode, w1, w2}: 3 clear (the colour buffers to the current colour, rounded,
; or index, under wmpack / RGBwritemask or writemask: clr_mask), 2 zclear (the depth to
; 0x7FFFFFFF; nothing under zwritemask(0), as ge.u's depth fill has it, 6.2's sub_FFE881C8 on ctx
; + 0x6D08), 4 czclear (the colour to w1, 0xAABBGGRR rounded, and the depth to w2 as it is, every
; bit whatever wmpack, writemask and zwritemask: ge.u's routine turns them all on for its run,
; 6.2's sub_FFE859E0: CONFIRMED from its code and by injection 2026-12-05, probe mc3), 1 sclear
; (the stencil to w2's low 8 bits through swritemask's mask, while u.hi 3E's stencil bits aren't
; 0: CONFIRMED by injection into gt5's igl state, probe sc1; the 5.3 corpus's windows have none,
; and nothing is written), 7 OpenGL's glTagSampleBufferSGIX and IRIS GL's gl_ms_init_pixels, which
; Performer clears by (perfly's "Tag"): every sample's tag set, so that depth tests against it pass
; until a colour is written into it (SGI's manual page; docs/re-hle.md "Multisampling": here the
; samples' depth made the farthest, no colour or stencil touched, and nothing without samples).  6
; (gl_wordclear: w1 a pixel word, w2 its value and mask) isn't carried out.  Over the screen mask
; clamped to the window, in the draw buffers: a Fill (the compute path, in order with the GL
; records).
hgl_clear:
  push rbx
  push rsi
  push rdi
  sub rsp, 32
  test edx, edx
  jz .out
  mov rdi, rcx
  call rec_flush
  mov rbx, [gcur]
  mov rsi, [grec_ptr]
  xor eax, eax
  mov ecx, DRAW_WORDS * 2
.z:
  mov [rsi + rcx*4 - 4], eax
  dec ecx
  jnz .z
  mov rsi, [grec_ptr]                             ; (placed's values, in the next entry)
  lea rsi, [rsi + DRAW_WORDS * 4]
  call placed
  mov r9, rsi
  mov rsi, [grec_ptr]
  test eax, eax
  jz .out
  mov eax, [r9 + 8*4]                             ; the box: placed's scissor, on the screen
  xor ecx, ecx
  cmp eax, ecx
  cmovl eax, ecx
  mov [rsi + 1*4], eax
  mov eax, [r9 + 9*4]
  cmp eax, ecx
  cmovl eax, ecx
  mov [rsi + 2*4], eax
  mov eax, [r9 + 10*4]
  mov ecx, [g_recfg + recfg.xmax]
  cmp eax, ecx
  cmovg eax, ecx
  mov [rsi + 3*4], eax
  mov eax, [r9 + 11*4]
  mov ecx, [g_recfg + recfg.ymax]
  cmp eax, ecx
  cmovg eax, ecx
  mov [rsi + 4*4], eax
  mov eax, [rsi + 1*4]
  cmp eax, [rsi + 3*4]
  jg .out
  mov eax, [rsi + 2*4]
  cmp eax, [rsi + 4*4]
  jg .out
  mov dword [rsi], DRAW_FILL
  call clipt
  mov [rsi + draw_t.wid], eax
  call buffers
  test eax, eax
  js .out
  mov [rsi + draw_t.buf], eax
  mov r8d, edx                                    ; (a plane draw mode's a: buffers)
  mov ecx, [rdi]                                  ; the mode
  cmp ecx, 1
  je .sclear
  cmp ecx, 2
  je .zclear
  test r8d, r8d                                   ; (PUPDRAW, OVERDRAW, UNDERDRAW: pl_clear)
  jnz .plane
  cmp ecx, 4
  je .czclear
  cmp ecx, 7
  je .tags
  cmp ecx, 3
  jne .out
  cmp eax, 3                                      ; clear: the colour buffers (none: nothing)
  je .out
  call cur_colour
  call clr_mask                                   ; (under wmpack / writemask: clr_mask)
  jmp .put
.zclear:
  cmp dword [rbx + gls.zwr], 0                    ; (under zwritemask(0): nothing, as ge.u's depth
  je .out                                         ; fill has it)
  mov dword [rsi + 8*4], 7                        ; the depth, no colour
  mov dword [rsi + 9*4], 0x7fffffff
  jmp .put
.sclear:
  cmp dword [rbx + gls.sbits], 0                  ; (no stencil planes: nothing)
  je .out
  mov dword [rsi + 8*4], 10                       ; the stencil, no colour: w2's low 8 bits
  mov eax, [rbx + gls.swm]                        ; through swritemask's (glClear's stencil Fill)
  movzx eax, al
  shl eax, 8
  movzx edx, byte [rdi + 8]
  or eax, edx
  mov [rsi + 10*4], eax
  jmp .put
.czclear:
  mov dword [rsi + 8*4], 5                        ; the depth as given ...
  mov eax, [rdi + 8]
  mov [rsi + 9*4], eax
  cmp dword [rsi + draw_t.buf], 3
  jne .cz_col
  mov dword [rsi + 8*4], 7                        ; ... and no colour buffer: the depth alone
  jmp .put
.tags:
  mov dword [rsi + 8*4], 7                        ; the samples' depth alone (ms_clear: the pixels'
  mov eax, 0x7fffffff                             ; own is no sample's): the one every fragment
  mov ecx, [rbx + gls.zfunc]                      ; passes against, the farthest, or under GREATER
  and ecx, 5                                      ; and GEQUAL the nearest
  cmp ecx, 4
  jne .tag_z
  mov eax, 0x80000000
.tag_z:
  mov [rsi + 9*4], eax
  call ms_clear
  jmp .out
.cz_col:
  vpmovzxbd xmm0, [rdi + 4]                       ; the colour: w1's bytes x 4095 / 255, rounded,
  vcvtdq2ps xmm0, xmm0                            ; the alpha's too (colour12)
  vbroadcastss xmm1, [f_inv255]
  vmulps xmm0, xmm0, xmm1
  call colour12
.put:
  mov rcx, rsi
  mov edx, 1
  call hle_put
  call ms_clear                                   ; (multisampled: the samples' depth, stencil)
.out:
  add rsp, 32
  pop rdi
  pop rsi
  pop rbx
  ret
.plane:
  cmp ecx, 3
  je .pl
  cmp ecx, 4
  jne .out
.pl:
  call pl_clear
  test eax, eax
  jnz .put
  jmp .out

; pl_clear(rsi = a clear's Fill, rdi = u.lo 85's words, mode 3 or 4, r8d = buffers' plane a, rbx =
; the GL state) -> eax = 1 when the Fill is to go out: a clear or czclear in PUPDRAW, OVERDRAW or
; UNDERDRAW as ge.u's plane clear makes it (IRIX 6.2's sub_FFE86998, czclear's sub_FFE859E0;
; CONFIRMED from their code, the fills' plane words as venice JIT's raster model reads their
; programs, by injection into gt5's igl state, 2026-12-06).  Nothing while the current plane mask M
; (ge.u's [0x3374], ~imaskn) is 0 or no colour buffer is drawn (u.hi A2 word 2).  The index (clear:
; the current one, rounded; czclear: its colour word) at most the mode's planes' largest, P = (1 <<
; n) - 1, n u.hi 4B's overlay, underlay or popup planes.  A polygon over the screen mask, the index
; into the planes gl_plane names under the GEs' plane masks (here a Fill of that plane a: GUESS that
; the polygon's pixels are the box's), in OVERDRAW while M isn't P (ge.u's merge flag), and in any
; of the three while a pattern is on (ge.u's [0x3310] bit 0x40; drawn unpatterned here, as
; NORMALDRAW's patterned clears: OPEN); else a fill of the plane words (Fill [8] bit 6, no colour):
; PUPDRAW word 0's bits 15:14 under M's low 2 bits; OVERDRAW word 3's byte for the bank (bank 0
; 15:8, bank 1 7:0, two colour buffers both) and word 0's overlay flags for it (bit 8 for bank 0, 9
; for bank 1) set where the index isn't 0 (which the models make from word 3: no change), whatever
; M; UNDERDRAW word 2's bits 15:8 under (M & P) | (~P & 0xFF), every bit with no underlay planes
; (the 4D/480's windows).  czclear the same with M every bit, no merge and no pattern (ge.u's for its
; run), and the depth from its word 2 (when nothing else is written, the depth alone).  Clobbers
; eax, ecx, edx, r9-r11, xmm0
pl_clear:
  mov r10d, [rbx + gls.imaskn]                    ; M
  not r10d
  and r10d, 0xfff
  mov r11d, [rdi]                                 ; (4: czclear)
  cmp r11d, 4
  jne .cur
  mov r10d, -1
  mov eax, [rdi + 4]
  jmp .idx
.cur:
  vmovss xmm0, [rbx + gls.cidx]                   ; (cur_colour's index)
  vaddss xmm0, xmm0, [f_half]
  vcvttss2si eax, xmm0
  and eax, 0xfff
.idx:
  cmp dword [rbx + gls.nbuf], 0
  je .none
  test r10d, r10d
  jz .none
  mov r9d, [rbx + gls.dmode]
  mov ecx, [rbx + gls.auxo]
  cmp r9d, 0x40
  je .n
  mov ecx, [rbx + gls.auxu]
  cmp r9d, 0x80
  je .n
  mov ecx, [rbx + gls.auxp]
.n:
  mov edx, 1
  shl edx, cl
  dec edx                                         ; P
  cmp eax, edx
  cmova eax, edx                                  ; (unsigned)
  cmp r11d, 4
  je .fill
  cmp dword [rbx + gls.pat], 0
  jne .poly
  cmp r9d, 0x40
  jne .fill
  cmp r10d, edx                                   ; (OVERDRAW: the merge flag, M != P)
  jne .poly
.fill:
  or dword [rsi + 8*4], 64 | 2
  cmp r9d, 0x20
  je .pup
  cmp r9d, 0x80
  je .und
  xor ecx, ecx                                    ; OVERDRAW: (the index != 0)
  test eax, eax
  setnz cl
  movzx eax, al
  cmp dword [rbx + gls.nbuf], 2
  je .both
  cmp dword [rbx + gls.bank], 0
  jne .b1
  shl ecx, 8 + 16                                 ; bank 0: word 0 M 0x100, V (ci != 0) << 8;
  or ecx, 0x100                                   ; word 3 M 0xFF00, V ci << 8
  mov [rsi + 20*4], ecx
  shl eax, 8 + 16
  or eax, 0xff00
  mov [rsi + 23*4], eax
  jmp .yes
.b1:
  shl ecx, 9 + 16                                 ; bank 1: word 0 M 0x200, V (ci != 0) << 9;
  or ecx, 0x200                                   ; word 3 M 0xFF, V ci
  mov [rsi + 20*4], ecx
  shl eax, 16
  or eax, 0xff
  mov [rsi + 23*4], eax
  jmp .yes
.both:
  imul ecx, ecx, 0x300 << 16                      ; both: word 0 M 0x300, V (ci != 0) x 0x300;
  or ecx, 0x300                                   ; word 3 M 0xFFFF, V ci x 0x101
  mov [rsi + 20*4], ecx
  imul eax, eax, 0x101 << 16
  or eax, 0xffff
  mov [rsi + 23*4], eax
  jmp .yes
.pup:
  and r10d, 3                                     ; word 0 M (M & 3) << 14, V (ci & 3) << 14
  shl r10d, 14
  and eax, 3
  shl eax, 14 + 16
  or eax, r10d
  mov [rsi + 20*4], eax
  jmp .yes
.und:
  and r10d, edx                                   ; word 2 M ((M & P) | (~P & 0xFF)) << 8, V (ci
  not edx                                         ; & 0xFF) << 8
  movzx edx, dl
  or r10d, edx
  movzx r10d, r10b
  shl r10d, 8
  movzx eax, al
  shl eax, 8 + 16
  or eax, r10d
  mov [rsi + 22*4], eax
  jmp .yes
.poly:
  mov [rsi + 5*4], eax
  mov [rsi + draw_t.a], r8d
.yes:
  cmp r11d, 4                                     ; (czclear: the depth too)
  jne .one
  or dword [rsi + 8*4], 5
  mov ecx, [rdi + 8]
  mov [rsi + 9*4], ecx
.one:
  mov eax, 1
  ret
.none:
  xor eax, eax
  cmp r11d, 4
  jne .out
  mov dword [rsi + 8*4], 7
  mov ecx, [rdi + 8]
  mov [rsi + 9*4], ecx
  mov eax, 1
.out:
  ret

; cur_colour(rsi = a Fill): its colour from the current colour (RGB rounded to 12 bits, a = its
; alpha << 4: colour12) or index (a = 1)
cur_colour:
  mov r9, [gcur]
  cmp dword [r9 + gls.rgb], 0
  je .ci
  vmovups xmm0, [r9 + gls.col]
  jmp colour12
.ci:
  vmovss xmm0, [r9 + gls.cidx]
  vaddss xmm0, xmm0, [f_half]
  vcvttss2si eax, xmm0
  and eax, 0xfff
  mov [rsi + 5*4], eax
  mov dword [rsi + draw_t.a], 1
  ret

; clr_mask(rsi = a clear's Fill): the write mask the GEs' clears go under, into the Fill's
; [25..26] (docs/re-raster.md "Masked writes"): in RGB mode glColorMask's or IRIS GL's wmpack /
; RGBwritemask (gls.cmask, as it is), in colour-index mode glIndexMask's or writemask's, M = ~imaskn
; ([25] = on | M: raster.comp merges the index under R's field; nothing while imaskn is 0).  ge.u
; clears under a mask with a masked-write fill, and under one of no bits sends none, which the
; merge comes to here (INFERRED 2026-12-05 by injection into gt5's ogl and igl cells: probes
; mc1-mc3; IRIS GL's czclear and OpenGL's COLOR | DEPTH write every bit whatever the mask,
; hgl_clear and hgl_glclear).  Clobbers eax, r9
clr_mask:
  mov r9, [gcur]
  cmp dword [r9 + gls.rgb], 0
  je .ci
  mov eax, [r9 + gls.cmask]
  mov [rsi + draw_t.cmask_rg], eax
  mov eax, [r9 + gls.cmask + 4]
  mov [rsi + draw_t.cmask_b], eax
  ret
.ci:
  mov eax, [r9 + gls.imaskn]
  test eax, eax
  jz .none
  not eax
  and eax, 0xfff
  or eax, 0x80000000
  mov [rsi + draw_t.cmask_rg], eax
  mov dword [rsi + draw_t.cmask_b], 0
.none:
  ret

; rp_colour(rsi = a Fill): cur_colour's, from OpenGL's raster colour (the colour or index
; glRasterPos took)
rp_colour:
  mov r9, [gcur]
  cmp dword [r9 + gls.rgb], 0
  je .ci
  vmovups xmm0, [r9 + gls.rpcol]
  jmp colour12
.ci:
  vmovss xmm0, [r9 + gls.rpidx]
  vaddss xmm0, xmm0, [f_half]
  vcvttss2si eax, xmm0
  and eax, 0xfff
  mov [rsi + 5*4], eax
  mov dword [rsi + draw_t.a], 1
  ret

; u.hi 4E (1 word): the accumulation buffer's size (SGI's cp_acbufsize; ge.u's GE_ACBUFSIZE keeps it
; at ctx + 0x6B74): 0 none, 12 (powerflip's, rec8), 24.  libgl and 5.3's libGLcore send it as a
; context is made current, from the visual (libGLcore's ctx + 0x6BB0, whose quarter is the buffer's
; words in u.hi 4F), after p.hi 13 (reset: 0); 6.2's libGLcore sends it as u.lo BD's word 8 instead
; (hgl_glcfg), libgl still as this (recc2)
SETF hgl_acsize, gls.acsize, IS

; Multisampling (docs/re-raster.md "Multisampling", "venice HLE"): a context's samples, their places,
; RGB 8/8/8 or 12-bit, the alpha-to-mask table, the sample masks and alpha to one, as the GEs send
; them to the raster (raster.asm's DRAW_MSST), kept per context; a record drawn in a multisampled
; context (ms_on) carries them in its multisample block (ms_block) for gl.frag's per-sample path.
;
; u.hi 44 (7 words): IRIS GL's multisample state, IRIX 5.3's OpenGL's too (SGI's cp_multisample;
; ge.u's GE_MULTISAMPLE, 0918's sub_FFE80698 -> sub_FFE80410): {on, the coverage (msample: 0 point,
; 1 area, 2 the centre point), msalpha (0 MSA_MASK, 1 MSA_MASK_ONE, 2 none), msmask (a float,
; negative for inverse), the samples (0, 4, 8, 16), the depth bits, the stencil bits} (CONFIRMED
; from ge.u's code; vl4's atlantis {1, 0, 2, 1.0, 8, 32, 0}).  ge.u's coverage control is 0x2A for
; 0 and 2 and 0x3F for 1 (sub_FFED3E38), the area-sampled mask taken as the point-sampled one, as the
; models take it (GUESS); 2 sends every place as 0 (sub_FFE81470: ms_block).  OpenGL's u.lo BD
; (hgl_glcfg) sets it up in IRIX 6.2
hgl_ms:
  cmp edx, 5
  jb .out
  push rbx
  sub rsp, 32
  mov rbx, rcx
  call rec_flush
  mov r8, [gcur]
  mov eax, [rbx]
  mov [r8 + gls.mson], eax
  mov eax, [rbx + 4]
  mov [r8 + gls.msmode], eax
  mov eax, [rbx + 8]
  mov [r8 + gls.msalpha], eax
  mov eax, [rbx + 12]
  mov [r8 + gls.msmask], eax
  mov eax, [rbx + 16]
  mov [r8 + gls.msn], eax
  mov dword [r8 + gls.msgl], 0
  add rsp, 32
  pop rbx
.out:
  ret

; u.hi 45 (W_TAG: 1 + N words): the samples' places (SGI's cp_multisample_pattern; ge.u's
; GE_MULTISAMPLE_PATTERN, 0918's sub_FFE81470): word 0 unused, word s + 1 sample s's six bits, kept
; as MaskSel1-4 (registers 0x47, 0x4E, 0x52, 0x53: sample s in word s >> 2, bits 6 (s & 3) + 5 to 6
; (s & 3); CONFIRMED by injection); two signed 3-bit offsets from the pixel's middle in eighths of a
; pixel, x in bits 2:0 and y in 5:3 (INFERRED: raster.c ms_pos).  vl4: IRIX 6.2's 4-, 8- and
; 16-sample patterns, ideas_ogl's before its u.lo BD
hgl_mspat:
  push rbx
  push rsi
  sub rsp, 40
  mov rbx, rcx
  mov esi, edx
  call rec_flush
  mov r8, [gcur]
  xor eax, eax
  mov [r8 + gls.mspl], eax
  mov [r8 + gls.mspl + 4], eax
  mov [r8 + gls.mspl + 8], eax
  mov [r8 + gls.mspl + 12], eax
  mov r10d, 1                                     ; (word s + 1)
.w:
  cmp r10d, esi
  jae .done
  cmp r10d, 16
  ja .done
  mov eax, [rbx + r10*4]
  and eax, 63
  lea r11d, [r10 - 1]
  mov ecx, r11d
  and ecx, 3
  imul ecx, ecx, 6
  shl eax, cl
  shr r11d, 2
  or [r8 + gls.mspl + r11*4], eax
  inc r10d
  jmp .w
.done:
  add rsp, 40
  pop rsi
  pop rbx
  ret

; u.hi 4F (1 word): the context's layout, which ge.u's sub_FFE80090 makes 0x8005 from (bits 17:12
; and 11:6 as they are, 5:0 its bits 29:24 with multisampling on, else its own 5:0; CONFIRMED from
; its code): kept for its samples' colour words, bits 29:24 less bits 11:6, 3 N for 12-bit colour
; and 3 N / 2 for RGB 8/8/8 (ms_m8; vl4: atlantis's 0x2228428A, 8 samples, 24 words: 12-bit)
hgl_mslay:
  test edx, edx
  jz .out
  push rbx
  sub rsp, 32
  mov ebx, [rcx]
  call rec_flush
  mov r8, [gcur]
  mov [r8 + gls.mslay], ebx
  add rsp, 32
  pop rbx
.out:
  ret

; u.lo 97 (3 words): glSampleMaskSGIS(value, invert) as {invert, value (a float), 0} (IRIX 6.2's
; __glvenim_SampleMaskSGIS): kept, applied under SAMPLE_MASK_SGIS (ms_block)
hgl_glsmask:
  cmp edx, 2
  jb .out
  push rbx
  sub rsp, 32
  mov rbx, rcx
  call ogl
  call rec_flush
  mov r8, [gcur]
  mov eax, [rbx]
  mov [r8 + gls.msinv], eax
  mov eax, [rbx + 4]
  mov [r8 + gls.msval], eax
  add rsp, 32
  pop rbx
.out:
  ret

; ms_on() -> eax = 1 when the current context draws multisampled: RGB in NORMALDRAW (a plane draw
; writes no samples), multisampling on (u.hi 44's word 0; u.lo BD's samples), 4, 8 or 16 samples,
; no more than the multisample store holds a pixel (vof.asm g_mss_n: formats of medium and large
; pixels; none at 1280 x 1024 on one RM, which has no layout with samples, 8 on two RMs and 16 on
; four).  Clobbers r8, r9
ms_on:
  mov r8, [gcur]
  xor eax, eax
  cmp dword [r8 + gls.rgb], 0
  je .out
  cmp dword [r8 + gls.dmode], 0x10
  jne .out
  cmp dword [r8 + gls.mson], 0
  je .out
  mov r9d, [r8 + gls.msn]
  cmp r9d, 4
  je .n
  cmp r9d, 8
  je .n
  cmp r9d, 16
  jne .out
.n:
  cmp r9d, [g_mss_n]
  ja .out
  cmp dword [g_mss_w], 0
  je .out
  mov eax, 1
.out:
  ret

; ms_m8(r8 = the GL state) -> eax = 1 for RGB 8/8/8 samples: u.lo BD's word 1 = 0 (OpenGL's, IRIX
; 6.2), else u.hi 4F's layout's sample colour words 3 N / 2 (12-bit: 3 N).  Clobbers ecx
ms_m8:
  mov eax, [r8 + gls.ms8]
  cmp dword [r8 + gls.msgl], 0
  jne .out
  mov eax, [r8 + gls.mslay]
  mov ecx, eax
  shr eax, 24
  and eax, 63
  shr ecx, 6
  and ecx, 63
  sub eax, ecx
  add eax, eax                                    ; (2 (d - c) against 3 N)
  mov ecx, [r8 + gls.msn]
  lea ecx, [rcx + rcx*2]
  cmp eax, ecx
  sete al
  movzx eax, al
.out:
  ret

; ms_block(rsi = the record, edi = the block's first word; rbx = the GL state): the multisample
; block (gfx.inc GL_MB_WORDS, [7] GL_F_MS), raster.asm's DRAW_MSST words [1..17] as the GEs would
; have set them (docs/re-raster.md "Multisampling"):
;   [0] N | RGB 8/8/8 << 8 | alpha to one << 9 | 0x400 when [7..16] aren't all ones
;   [1..4] MaskSel1-4 (u.hi 45's places), or 0, every sample at the pixel's middle: IRIS GL's centre
;     point (u.hi 44's coverage 2), and
;     OpenGL's MULTISAMPLE_SGIS off (glDisable(0x809D): the GEs' MaskSel1-4 0, the masks and the
;     table all ones, alpha to one off)
;   [5] / [6] the multisample store's w and h (vof.asm g_mss_w, g_mss_h)
;   [7..14] the alpha-to-mask table, entry e in [7 + (e >> 1)] bits 16 (e & 1) + 15 .. 16 (e & 1):
;     the low floor(e N / 16) samples, entry 15 all N, under IRIS GL's msalpha MSA_MASK or
;     MSA_MASK_ONE (0, 1) or OpenGL's SAMPLE_ALPHA_TO_MASK_SGIS (0x809E); else all ones
;   [15..16] the sample masks, mask k in [15 + (k >> 1)]'s half k & 1: IRIS GL's msmask always,
;     OpenGL's glSampleMaskSGIS under SAMPLE_MASK_SGIS (0x80A0), else all ones: round(|value| x
;     4 N) samples (ties up), mask 0 the low q of them, masks 1-3 q or q + 1 (the extras to 1, 2
;     and 3 in turn), all four inverted for invert (IRIS GL's negative msmask)
; Alpha to one: IRIS GL's MSA_MASK_ONE, OpenGL's SAMPLE_ALPHA_TO_ONE_SGIS (0x809F).  Clobbers the
; volatile registers but rsi
ms_block:
  push rdi
  push r12
  push r13
  push r14
  mov r8, rbx
  call ms_m8
  mov r12d, eax                                   ; [0]: N | RGB 8/8/8 << 8 (r12d)
  shl r12d, 8
  or r12d, [rbx + gls.msn]
  lea rdx, [rsi + rdi*4]
  xor r13d, r13d                                  ; r13d: the table on, r14d: the masks' value
  mov r14d, 0x3f800000                            ; (1.0: every sample)
  cmp dword [rbx + gls.msgl], 0
  je .iris
  mov eax, [rbx + gls.msen]                       ; OpenGL's enables
  test eax, 1
  jz .p0                                          ; (MULTISAMPLE_SGIS off: places 0, all ones)
  test eax, 2
  setnz r13b
  test eax, 4
  jz .gm
  or r12d, 0x200                                  ; (alpha to one)
.gm:
  test eax, 8
  jz .pl
  mov r14d, [rbx + gls.msval]
  and r14d, 0x7fffffff
  cmp dword [rbx + gls.msinv], 0
  je .pl
  or r14d, 0x80000000                             ; (invert: the sign, as IRIS GL's msmask)
  jmp .pl
.iris:
  mov eax, [rbx + gls.msalpha]                    ; IRIS GL's msalpha and msmask
  cmp eax, 1
  ja .im
  mov r13d, 1
  jne .im
  or r12d, 0x200
.im:
  mov r14d, [rbx + gls.msmask]
  cmp dword [rbx + gls.msmode], 2                 ; (the centre point: places 0)
  je .p0
.pl:
  mov eax, [rbx + gls.mspl]
  mov [rdx + 1*4], eax
  mov eax, [rbx + gls.mspl + 4]
  mov [rdx + 2*4], eax
  mov eax, [rbx + gls.mspl + 8]
  mov [rdx + 3*4], eax
  mov eax, [rbx + gls.mspl + 12]
  mov [rdx + 4*4], eax
  jmp .wh
.p0:
  xor eax, eax
  mov [rdx + 1*4], eax
  mov [rdx + 2*4], eax
  mov [rdx + 3*4], eax
  mov [rdx + 4*4], eax
  test dword [rbx + gls.msgl], 1                  ; (OpenGL's MULTISAMPLE_SGIS off: no table,
  jz .wh                                          ; masks or alpha to one)
  xor r13d, r13d
  mov r14d, 0x3f800000
  and r12d, ~0x200
.wh:
  mov eax, [g_mss_w]
  mov [rdx + 5*4], eax
  mov eax, [g_mss_h]
  mov [rdx + 6*4], eax
  xor r10d, r10d                                  ; the table: entry e (r10d)
.tab:
  mov eax, 0xffff
  test r13d, r13d
  jz .te
  mov ecx, [rbx + gls.msn]
  cmp r10d, 15
  je .tb
  mov ecx, r10d
  imul ecx, [rbx + gls.msn]
  shr ecx, 4                                      ; (floor(e N / 16))
.tb:
  mov eax, 1
  shl eax, cl
  dec eax
.te:
  mov ecx, r10d
  and ecx, 1
  shl ecx, 4
  shl eax, cl
  mov ecx, r10d
  shr ecx, 1
  test r10d, 1
  jnz .to
  mov [rdx + 28 + rcx*4], eax
  jmp .tn
.to:
  or [rdx + 28 + rcx*4], eax
.tn:
  inc r10d
  cmp r10d, 16
  jb .tab
  vmovd xmm0, r14d                                ; the masks: round(|v| 4 N), at most 4 N
  vandps xmm0, xmm0, [abs_mask]
  vminss xmm0, xmm0, [f_one]
  vcvtsi2ss xmm1, xmm1, dword [rbx + gls.msn]
  vmulss xmm1, xmm1, [f_ms4]
  vmulss xmm0, xmm0, xmm1
  vaddss xmm0, xmm0, [f_half]
  vcvttss2si r9d, xmm0                            ; (the total; |v| a NaN: 0 x 80000000h, so 0)
  test r9d, r9d
  jns .mt
  xor r9d, r9d
.mt:
  mov r11d, r9d
  shr r9d, 2                                      ; q
  and r11d, 3                                     ; the extras
  xor r10d, r10d                                  ; mask k (r10d)
.mk:
  mov ecx, r9d
  test r10d, r10d
  jz .mb
  cmp r10d, r11d
  ja .mb
  inc ecx
.mb:
  mov eax, 1
  shl eax, cl
  dec eax
  test r14d, r14d                                 ; (invert)
  jns .mi
  not eax
  movzx eax, ax
.mi:
  mov ecx, r10d
  and ecx, 1
  shl ecx, 4
  shl eax, cl
  mov ecx, r10d
  shr ecx, 1
  test r10d, 1
  jnz .mo
  mov [rdx + 60 + rcx*4], eax
  jmp .mn
.mo:
  or [rdx + 60 + rcx*4], eax
.mn:
  inc r10d
  cmp r10d, 4
  jb .mk
  mov ecx, 7                                      ; [0] bit 10: a word of [7..16] not all ones
.ones:
  cmp dword [rdx + rcx*4], -1
  jne .notall
  inc ecx
  cmp ecx, 17
  jb .ones
  jmp .flags
.notall:
  or r12d, 0x400
.flags:
  mov [rdx], r12d
  pop r14
  pop r13
  pop r12
  pop rdi
  ret

; ── round multisampled points (u.hi 07: docs/re-raster.md "Round points") ────────────────────────

; rp_kind(rbx = the GL state, multisampled: ms_on's n) -> eax = the footprint's side D, 2, 3 or 5
; pixels, edx = the table's index in its kind.  The GEs' choice (6.5.22's sub_FFE7F658, the round
; point routines' part: CONFIRMED by injection, 600 points each with 4, 8 and 16 samples) by the
; point's size s as sent (gls.psz, not the record's [17], which OpenGL's points have rounded) and n:
;   N = trunc(f32(n f32(s s)) + 1/2) up to n: 2 x 2 pixels, N samples over them (the index N);
;   else r = trunc(4 s^2 + 1/2) (doubles) up to 14: 3 x 3, the index max(r, 5) - 5;
;   else 5 x 5, the index 0 below s = 2.1875, 1 below 2.5625, 2 below 2.9375, 3 below 3.3125, else
;   4: a round point is never wider than 5 pixels.
; Clobbers xmm0-xmm2
rp_kind:
  vmovss xmm0, [rbx + gls.psz]
  vmulss xmm1, xmm0, xmm0                         ; s^2
  vcvtsi2ss xmm2, xmm2, dword [rbx + gls.msn]
  vmulss xmm2, xmm2, xmm1
  vaddss xmm2, xmm2, [f_half]
  vcvttss2si edx, xmm2                            ; (0x80000000, past any n, when not a number or
  cmp edx, [rbx + gls.msn]                        ; too large)
  ja .big
  mov eax, 2
  ret
.big:
  vcvtss2sd xmm1, xmm1, xmm1
  vmulsd xmm1, xmm1, [rp_d4]
  vaddsd xmm1, xmm1, [d_half]
  vucomisd xmm1, [rp_d15]
  jae .five
  jp .five
  vcvttsd2si edx, xmm1
  mov eax, 5
  cmp edx, eax
  cmovl edx, eax
  sub edx, eax
  mov eax, 3
  ret
.five:
  vbroadcastss xmm0, xmm0
  vcmpnltps xmm0, xmm0, [rp_s5]                   ; (s at or past each step)
  vmovmskps edx, xmm0
  popcnt edx, edx
  mov eax, 5
  ret

; rp_block(rsi = the record, edi = the block's first word; rbx = the GL state): the round point
; block ([7] GL_F_RPT; layout.inc GL_RB_*): [0] D, then the table rp_build makes for the current
; places (u.hi 45's, gls.mspl: the GEs make the tables from their own copy, which only
; GE_MULTISAMPLE_PATTERN writes, and again at each pattern), n, D and index (rp_kind), two masks a
; word, the first in the low half.  The last RP_CACHE tables built are kept (rp_cache_ptr, the
; oldest replaced): a table is built again only when the places, n or the size's class change.
; Clobbers the volatile registers but rsi
rp_block:
  push rdi
  push r12
  push r13
  sub rsp, 64
  mov r12d, edi
  call rp_kind
  mov ecx, [rbx + gls.msn]                        ; the key: the first n samples' places (MaskSel
  shl eax, 8                                      ; word w where 4 w < n), then n | D << 8 | the
  or eax, ecx                                     ; index << 16
  shl edx, 16
  or eax, edx
  mov [rsp + 32 + 4*4], eax
  xor edx, edx
.kw:
  xor eax, eax
  lea r8d, [rdx*4]
  cmp r8d, ecx
  jae .kz
  mov eax, [rbx + gls.mspl + rdx*4]
.kz:
  mov [rsp + 32 + rdx*4], eax
  inc edx
  cmp edx, 4
  jb .kw
  mov r13, [rp_cache_ptr]
  vmovdqu xmm1, [rsp + 32]
  xor ecx, ecx
.find:
  imul rdi, rcx, RP_ENT * 4
  add rdi, r13
  mov eax, [rdi + 4*4]
  cmp eax, [rsp + 32 + 4*4]
  jne .fnext
  vpcmpeqd xmm0, xmm1, [rdi]
  vpmovmskb eax, xmm0
  cmp eax, 0xffff
  je .copy
.fnext:
  inc ecx
  cmp ecx, RP_CACHE
  jb .find
  mov ecx, [rp_next]                              ; (none: built in the next entry)
  lea eax, [rcx + 1]
  and eax, RP_CACHE - 1
  mov [rp_next], eax
  imul rdi, rcx, RP_ENT * 4
  add rdi, r13
  vmovdqu [rdi], xmm1
  mov eax, [rsp + 32 + 4*4]
  mov [rdi + 4*4], eax
  mov rcx, rdi
  call rp_build
.copy:
  lea rdx, [rsi + r12*4]
  movzx eax, byte [rdi + 4*4 + 1]                 ; D
  mov [rdx + GL_RB_D*4], eax
  mov ecx, GL_RB_T2                               ; its table's words
  cmp eax, 3
  jb .cw
  mov ecx, GL_RB_T3
  je .cw
  mov ecx, GL_RB_T5
.cw:
  lea rdx, [rdx + GL_RB_WORDS*4]
  lea r8, [rdi + RP_KEY*4]
  xor eax, eax
.cp:
  vmovdqu xmm0, [r8 + rax*4]
  vmovdqu [rdx + rax*4], xmm0
  add eax, 4
  cmp eax, ecx
  jb .cp
  add rsp, 64
  pop r13
  pop r12
  pop rdi
  ret

; rp_build(rcx = a cache entry, its key made): its table, as the GEs' GE_MSPNTSHAPE routine (6.5.22's
; sub_FFE806B0, the same in 5.3's and 6.2's microcode) makes theirs for the key's places, n, D and
; index.  For each place of the point's middle (a row-major, then b: 6 x 6 places for D = 2, 8 x 8
; for 3 and 5), the D x D pixels' sample masks, 16 bits each, the rows from the bottom and each
; row's pixels from the left.  A sample k sits at (x ^ 4, y ^ 4) eighths of a pixel from its pixel's
; lower left corner (u.hi 45's fields); the samples taken are those nearest the middle by their
; squared distance in eighths, against a threshold t: down from t0 until no more than the share is
; inside it, then up a step at a time, adding the samples inside in order (k from n - 1 down) until
; the share is met:
;   2 x 2: the middle 4 + 8 b / 6 eighths from the footprint's left edge (and 4 + 8 a / 6 from its
;     bottom); each pixel on its own, its share of N from SGI's table (rp_counts: N's row, the
;     place's word, pixel (0, 0)'s share in bits 15:12, (1, 0)'s 11:8, (0, 1)'s 7:4, (1, 1)'s 3:0),
;     t0 = 20, steps of 1;
;   3 x 3: the middle 15 - b eighths from the left edge (and 15 - a); all nine pixels' samples
;     together, W = floor(n (index + 5) / 4) of them, t0 = floor(20 W / n), steps of 2;
;   5 x 5: the middle 23 - b; all 25 pixels', W = round(n f^2) for f = 2 + 3 index / 8 (exact in
;     integers), t0 = round(20.372 f^2) (rp_t05), steps of 2.
; CONFIRMED: every table equals SGI's own, word for word, for vl4's places of 4, 8 and 16 samples
; (2026-12-21, the reference model's run with the routine's tables dumped).  Clobbers the volatile
; registers
RPB_XS          equ 0                             ; (rp_build's frame: each sample's x and y, as
RPB_YS          equ 64                            ; the kind measures them; each pixel's mask so
RPB_SET         equ 128                           ; far; the share, W, t0 and D x D; each pixel's
RPB_C           equ 232                           ; squared distances, 16 a pixel)
RPB_W           equ 236
RPB_T0          equ 240
RPB_P           equ 244
RPB_D2          equ 256
RPB_FRAME       equ RPB_D2 + 25 * 16 * 4
RP_TMAX         equ 4096                          ; (a threshold past every distance: no more to
                                                  ; add, a share that can't be met)
rp_build:
  push rbx
  push rsi
  push rdi
  push r12
  push r13
  push r14
  push r15
  sub rsp, RPB_FRAME
  mov rdi, rcx
  movzx r13d, byte [rdi + 4*4]                    ; n
  movzx r14d, byte [rdi + 4*4 + 1]                ; D
  movzx r15d, word [rdi + 4*4 + 2]                ; the index
  lea r12, [rdi + RP_KEY*4]                       ; (the table)
  xor esi, esi                                    ; the samples' places
.pl:
  mov eax, esi
  shr eax, 2
  mov edx, [rdi + rax*4]                          ; (MaskSel word k >> 2, its field 6 (k & 3))
  mov ecx, esi
  and ecx, 3
  imul ecx, ecx, 6
  shr edx, cl
  mov eax, edx
  and eax, 7
  xor eax, 4                                      ; x ^ 4
  shr edx, 3
  and edx, 7
  xor edx, 4                                      ; y ^ 4
  cmp r14d, 2
  je .pl_k
  mov ecx, 15                                     ; (3 x 3, 5 x 5: from the footprint's other
  cmp r14d, 3                                     ; corner, 15 - (x ^ 4), 23 - (x ^ 4))
  je .pl_m
  mov ecx, 23
.pl_m:
  neg eax
  add eax, ecx
  neg edx
  add edx, ecx
.pl_k:
  mov [rsp + RPB_XS + rsi*4], eax
  mov [rsp + RPB_YS + rsi*4], edx
  inc esi
  cmp esi, r13d
  jb .pl
  cmp r14d, 2
  jne .joint
  xor ebx, ebx                                    ; 2 x 2: place a 6 + b
.p2:
  mov eax, ebx
  xor edx, edx
  mov ecx, 6
  div ecx
  lea rcx, [rp_q6]
  movzx r8d, byte [rcx + rdx]                     ; 8 b / 6
  movzx r9d, byte [rcx + rax]                     ; 8 a / 6
  imul eax, r15d, 36
  add eax, ebx
  lea rcx, [rp_counts]
  movzx r10d, word [rcx + rax*2]                  ; (the four pixels' shares)
  xor esi, esi                                    ; pixel py 2 + px
.px2:
  lea ecx, [rsi*4]
  neg ecx
  add ecx, 12
  mov eax, r10d
  shr eax, cl
  and eax, 15                                     ; its share c
  jz .st2
  cmp eax, r13d
  cmova eax, r13d
  mov [rsp + RPB_C], eax
  mov ecx, esi                                    ; the middle from this pixel's corner: 8 b / 6
  and ecx, 1                                      ; + 4 - 8 px, 8 a / 6 + 4 - 8 py
  shl ecx, 3
  lea r11d, [r8 + 4]
  sub r11d, ecx
  mov ecx, esi
  shr ecx, 1
  shl ecx, 3
  lea edx, [r9 + 4]
  sub edx, ecx
  xor ecx, ecx
.d2:
  mov eax, r11d
  sub eax, [rsp + RPB_XS + rcx*4]
  imul eax, eax
  mov edi, edx
  sub edi, [rsp + RPB_YS + rcx*4]
  imul edi, edi
  add eax, edi
  mov [rsp + RPB_D2 + rcx*4], eax
  inc ecx
  cmp ecx, r13d
  jb .d2
  mov edi, 20                                     ; t down from 20
.dn2:
  xor eax, eax
  xor ecx, ecx
.m2:
  cmp [rsp + RPB_D2 + rcx*4], edi
  jg .m2n
  bts eax, ecx
.m2n:
  inc ecx
  cmp ecx, r13d
  jb .m2
  popcnt edx, eax
  cmp edx, [rsp + RPB_C]
  jbe .up2
  dec edi
  jmp .dn2
.up2:
  cmp edx, [rsp + RPB_C]                          ; then up, adding
  jae .st2
  inc edi
  cmp edi, RP_TMAX
  ja .st2
  mov ecx, r13d
.a2:
  dec ecx
  js .up2
  bt eax, ecx
  jc .a2
  cmp [rsp + RPB_D2 + rcx*4], edi
  jg .a2
  bts eax, ecx
  inc edx
  cmp edx, [rsp + RPB_C]
  jb .a2
.st2:
  lea ecx, [rbx*4 + rsi]
  mov [r12 + rcx*2], ax
  inc esi
  cmp esi, 4
  jb .px2
  inc ebx
  cmp ebx, 36
  jb .p2
  jmp .out
.joint:
  cmp r14d, 3                                     ; 3 x 3 or 5 x 5: W and t0
  jne .w5
  lea eax, [r15 + 5]
  imul eax, r13d
  shr eax, 2
  mov [rsp + RPB_W], eax
  imul eax, eax, 20
  xor edx, edx
  div r13d
  mov [rsp + RPB_T0], eax
  jmp .wd
.w5:
  lea eax, [r15 + r15*2 + 16]                     ; (n (16 + 3 index)^2 + 32) / 64
  imul eax, eax
  imul eax, r13d
  add eax, 32
  shr eax, 6
  mov [rsp + RPB_W], eax
  lea rcx, [rp_t05]
  movzx eax, byte [rcx + r15]
  mov [rsp + RPB_T0], eax
.wd:
  mov eax, r14d
  imul eax, r14d
  mov [rsp + RPB_P], eax                          ; (D x D pixels)
  xor ebx, ebx                                    ; place a 8 + b
.pj:
  mov r10d, ebx                                   ; pixel i's row a + 8 (i / D), column b + 8
  shr r10d, 3                                     ; (i % D), each sample's squared distance from
  mov r9d, ebx                                    ; them
  and r9d, 7
  mov r11d, r9d
  xor esi, esi
  xor edi, edi
.dj:
  xor ecx, ecx
  mov r8d, esi
  shl r8d, 4
.djk:
  mov eax, r11d
  sub eax, [rsp + RPB_XS + rcx*4]
  imul eax, eax
  mov edx, r10d
  sub edx, [rsp + RPB_YS + rcx*4]
  imul edx, edx
  add eax, edx
  lea edx, [r8 + rcx]
  mov [rsp + RPB_D2 + rdx*4], eax
  inc ecx
  cmp ecx, r13d
  jb .djk
  inc esi
  add r11d, 8
  inc edi
  cmp edi, r14d
  jb .dj
  xor edi, edi
  mov r11d, r9d
  add r10d, 8
  cmp esi, [rsp + RPB_P]
  jb .dj
  mov edi, [rsp + RPB_T0]                         ; t down from t0
.dnj:
  xor r10d, r10d                                  ; (the samples inside, all pixels')
  xor esi, esi
.sj:
  xor eax, eax
  xor ecx, ecx
  mov r8d, esi
  shl r8d, 4
.sjk:
  lea edx, [r8 + rcx]
  cmp [rsp + RPB_D2 + rdx*4], edi
  jg .sjn
  bts eax, ecx
.sjn:
  inc ecx
  cmp ecx, r13d
  jb .sjk
  mov [rsp + RPB_SET + rsi*4], eax
  popcnt eax, eax
  add r10d, eax
  inc esi
  cmp esi, [rsp + RPB_P]
  jb .sj
  cmp r10d, [rsp + RPB_W]
  jbe .upj
  sub edi, 2
  jmp .dnj
.upj:
  cmp r10d, [rsp + RPB_W]                         ; then up, adding: the pixels in order, each
  jae .stj                                        ; one's samples from n - 1 down
  add edi, 2
  cmp edi, RP_TMAX
  ja .stj
  xor esi, esi
.aj:
  mov eax, [rsp + RPB_SET + rsi*4]
  mov ecx, r13d
  mov r8d, esi
  shl r8d, 4
.ajk:
  dec ecx
  js .ajn
  bt eax, ecx
  jc .ajk
  lea edx, [r8 + rcx]
  cmp [rsp + RPB_D2 + rdx*4], edi
  jg .ajk
  bts eax, ecx
  inc r10d
  cmp r10d, [rsp + RPB_W]
  jb .ajk
  mov [rsp + RPB_SET + rsi*4], eax
  jmp .stj
.ajn:
  mov [rsp + RPB_SET + rsi*4], eax
  inc esi
  cmp esi, [rsp + RPB_P]
  jb .aj
  jmp .upj
.stj:
  mov eax, ebx                                    ; the place's D x D masks
  imul eax, [rsp + RPB_P]
  lea r8, [r12 + rax*2]
  xor esi, esi
.stk:
  mov eax, [rsp + RPB_SET + rsi*4]
  mov [r8 + rsi*2], ax
  inc esi
  cmp esi, [rsp + RPB_P]
  jb .stk
  inc ebx
  cmp ebx, 64
  jb .pj
.out:
  add rsp, RPB_FRAME
  pop r15
  pop r14
  pop r13
  pop r12
  pop rdi
  pop rsi
  pop rbx
  ret

section .rdata
align 16
rp_s5:      dd 2.1875, 2.5625, 2.9375, 3.3125     ; (rp_kind: 5 x 5's steps of size)
rp_d4:      dq 4.0
rp_d15:     dq 15.0
rp_q6:      db 0, 1, 2, 4, 5, 6                   ; (rp_build: 8 b / 6)
rp_t05:     db 81, 115, 154, 199, 250             ; (5 x 5's t0 by the index: round(20.372 f^2))
; SGI's count table (ge.u's at 0xFFEFA430 in 6.5.22's fcg_ge.u, the same in 5.3, 5.3's patch 918,
; 6.2 and 6.2's patch 2739): 2 x 2's shares of N samples among its pixels, N's row of 36 words, one
; a place (a 6 + b).  Each word's four shares add up to N but at N = 12's place 30 (11): kept as SGI
; has it
align 2
rp_counts:  dw 0x0000, 0x0000, 0x0000, 0x0000, 0x0000, 0x0000, 0x0000, 0x0000, 0x0000   ; N = 0
            dw 0x0000, 0x0000, 0x0000, 0x0000, 0x0000, 0x0000, 0x0000, 0x0000, 0x0000
            dw 0x0000, 0x0000, 0x0000, 0x0000, 0x0000, 0x0000, 0x0000, 0x0000, 0x0000
            dw 0x0000, 0x0000, 0x0000, 0x0000, 0x0000, 0x0000, 0x0000, 0x0000, 0x0000
            dw 0x1000, 0x1000, 0x1000, 0x1000, 0x1000, 0x1000, 0x1000, 0x1000, 0x1000   ; N = 1
            dw 0x1000, 0x1000, 0x1000, 0x1000, 0x1000, 0x1000, 0x1000, 0x1000, 0x1000
            dw 0x1000, 0x1000, 0x1000, 0x1000, 0x1000, 0x1000, 0x1000, 0x1000, 0x1000
            dw 0x1000, 0x1000, 0x1000, 0x1000, 0x1000, 0x1000, 0x1000, 0x1000, 0x1000
            dw 0x2000, 0x2000, 0x2000, 0x1100, 0x1100, 0x1100, 0x2000, 0x2000, 0x2000   ; N = 2
            dw 0x1100, 0x1100, 0x1100, 0x2000, 0x2000, 0x2000, 0x1100, 0x1100, 0x1100
            dw 0x1010, 0x1010, 0x1010, 0x1001, 0x1001, 0x1001, 0x1010, 0x1010, 0x1010
            dw 0x1001, 0x1001, 0x1001, 0x1010, 0x1010, 0x1010, 0x1001, 0x1001, 0x1001
            dw 0x3000, 0x3000, 0x2100, 0x2100, 0x1200, 0x1200, 0x3000, 0x3000, 0x2100   ; N = 3
            dw 0x2100, 0x1200, 0x1200, 0x2010, 0x2010, 0x1110, 0x1110, 0x1101, 0x1101
            dw 0x2010, 0x2010, 0x1110, 0x1110, 0x1101, 0x1101, 0x1020, 0x1020, 0x1011
            dw 0x1011, 0x0111, 0x0111, 0x1020, 0x1020, 0x1011, 0x1011, 0x0111, 0x0111
            dw 0x4000, 0x3100, 0x3100, 0x2200, 0x1300, 0x1300, 0x3010, 0x2110, 0x2110   ; N = 4
            dw 0x2101, 0x1201, 0x1201, 0x3010, 0x2110, 0x2110, 0x2101, 0x1201, 0x1201
            dw 0x2020, 0x2011, 0x2011, 0x1111, 0x0211, 0x0211, 0x1030, 0x1021, 0x1021
            dw 0x0121, 0x0112, 0x0112, 0x1030, 0x1021, 0x1021, 0x0121, 0x0112, 0x0112
            dw 0x5000, 0x4100, 0x3200, 0x3200, 0x2300, 0x1400, 0x4010, 0x3110, 0x2210   ; N = 5
            dw 0x2210, 0x2201, 0x1301, 0x3020, 0x2120, 0x2111, 0x2111, 0x1211, 0x1202
            dw 0x3020, 0x2120, 0x2111, 0x2111, 0x1211, 0x1202, 0x2030, 0x2021, 0x1121
            dw 0x1121, 0x1112, 0x0212, 0x1040, 0x1031, 0x1022, 0x1022, 0x0122, 0x0113
            dw 0x6000, 0x5100, 0x4200, 0x3300, 0x2400, 0x1500, 0x5010, 0x4110, 0x3210   ; N = 6
            dw 0x3201, 0x2301, 0x1401, 0x4020, 0x3120, 0x3111, 0x2211, 0x1311, 0x1302
            dw 0x3030, 0x3021, 0x2121, 0x2112, 0x1212, 0x0312, 0x2040, 0x2031, 0x1131
            dw 0x1122, 0x1113, 0x0213, 0x1050, 0x1041, 0x1032, 0x0132, 0x0123, 0x0114
            dw 0x5110, 0x4210, 0x3310, 0x3301, 0x2401, 0x1501, 0x4120, 0x4111, 0x3211   ; N = 7
            dw 0x2311, 0x1411, 0x1402, 0x3130, 0x3121, 0x2221, 0x2212, 0x1312, 0x1303
            dw 0x3031, 0x2131, 0x2122, 0x1222, 0x1213, 0x0313, 0x2041, 0x1141, 0x1132
            dw 0x1123, 0x1114, 0x0214, 0x1051, 0x1042, 0x1033, 0x0133, 0x0124, 0x0115
            dw 0x6110, 0x5210, 0x4310, 0x3401, 0x2501, 0x1601, 0x5120, 0x5111, 0x4211   ; N = 8
            dw 0x2411, 0x1511, 0x1502, 0x4130, 0x4121, 0x3221, 0x2312, 0x1412, 0x1403
            dw 0x3041, 0x2141, 0x2132, 0x1223, 0x1214, 0x0314, 0x2051, 0x1151, 0x1142
            dw 0x1124, 0x1115, 0x0215, 0x1061, 0x1052, 0x1043, 0x0134, 0x0125, 0x0116
            dw 0x7110, 0x6210, 0x4410, 0x4401, 0x2601, 0x1701, 0x6120, 0x6111, 0x4311   ; N = 9
            dw 0x3411, 0x1611, 0x1602, 0x4140, 0x4131, 0x3222, 0x2322, 0x1413, 0x1404
            dw 0x4041, 0x3141, 0x2232, 0x2223, 0x1314, 0x0414, 0x2061, 0x1161, 0x1143
            dw 0x1134, 0x1116, 0x0216, 0x1071, 0x1062, 0x1044, 0x0144, 0x0126, 0x0117
            dw 0x8110, 0x7210, 0x5401, 0x4501, 0x3601, 0x1801, 0x7120, 0x7111, 0x5311   ; N = 10
            dw 0x3511, 0x2611, 0x1702, 0x5140, 0x5131, 0x4222, 0x2422, 0x2413, 0x1504
            dw 0x4051, 0x3151, 0x2242, 0x2224, 0x1324, 0x0415, 0x3061, 0x2161, 0x2143
            dw 0x1234, 0x1225, 0x0316, 0x1081, 0x1072, 0x1054, 0x0145, 0x0136, 0x0118
            dw 0x9110, 0x7310, 0x5510, 0x5501, 0x3701, 0x1901, 0x7130, 0x6221, 0x4421   ; N = 11
            dw 0x4412, 0x2612, 0x1703, 0x5150, 0x4241, 0x3332, 0x3323, 0x2414, 0x1505
            dw 0x5051, 0x4142, 0x3332, 0x2333, 0x1424, 0x0515, 0x3071, 0x2162, 0x2144
            dw 0x1244, 0x1226, 0x0317, 0x1091, 0x1073, 0x1055, 0x0155, 0x0137, 0x0119
            dw 0xA110, 0x8310, 0x6510, 0x5601, 0x3801, 0x1A01, 0x8130, 0x7221, 0x5421   ; N = 12
            dw 0x4512, 0x2712, 0x1803, 0x6150, 0x5241, 0x4332, 0x3423, 0x2514, 0x1605
            dw 0x5061, 0x4152, 0x3243, 0x2334, 0x1425, 0x0516, 0x3081, 0x2172, 0x2154
            dw 0x1245, 0x1227, 0x0318, 0x10A0, 0x1083, 0x1065, 0x0156, 0x0138, 0x011A
            dw 0xB110, 0x9310, 0x7510, 0x5701, 0x3901, 0x1B01, 0x9130, 0x8221, 0x6421   ; N = 13
            dw 0x4612, 0x2812, 0x1903, 0x7150, 0x6241, 0x5332, 0x3523, 0x2614, 0x1705
            dw 0x5071, 0x4162, 0x3253, 0x2335, 0x1426, 0x0517, 0x3091, 0x2182, 0x2164
            dw 0x1246, 0x1228, 0x0319, 0x10B1, 0x1093, 0x1075, 0x0157, 0x0139, 0x011B
            dw 0xC110, 0x9410, 0x7610, 0x6701, 0x4901, 0x1C01, 0x9140, 0x8222, 0x6422   ; N = 14
            dw 0x4622, 0x2822, 0x1904, 0x7160, 0x6242, 0x5333, 0x3533, 0x2624, 0x1706
            dw 0x6071, 0x4262, 0x3353, 0x3335, 0x2426, 0x0617, 0x30A1, 0x2183, 0x2165
            dw 0x1256, 0x1238, 0x031A, 0x10C1, 0x1094, 0x1076, 0x0167, 0x0149, 0x011C
            dw 0xD110, 0xB310, 0x8610, 0x7701, 0x5901, 0x2C01, 0xB130, 0xA221, 0x7521   ; N = 15
            dw 0x6612, 0x4812, 0x1B12, 0x8160, 0x7251, 0x6333, 0x4533, 0x3624, 0x1815
            dw 0x7071, 0x6162, 0x4353, 0x3444, 0x2535, 0x1617, 0x5091, 0x4182, 0x3273
            dw 0x3255, 0x2337, 0x1419, 0x20C1, 0x11B2, 0x1185, 0x1167, 0x1149, 0x111C
            dw 0xE110, 0xB410, 0x8710, 0x7801, 0x4B01, 0x1E01, 0xB140, 0xA222, 0x7522   ; N = 16
            dw 0x5722, 0x2A22, 0x1B04, 0x8170, 0x7252, 0x5443, 0x4534, 0x2725, 0x1807
            dw 0x7081, 0x5272, 0x4354, 0x3445, 0x2527, 0x0718, 0x40B1, 0x22A2, 0x2275
            dw 0x2257, 0x222A, 0x041B, 0x10E1, 0x10B4, 0x1087, 0x0178, 0x014B, 0x011E
section .text

; ms_clear(rsi = a clear's Fill, as put): in a multisampled context (ms_on) the samples' depth and
; stencil the Fill writes (its [8] bits 0 or 2, the depth [9]; bit 3, the stencil [10], value | mask
; << 8), as a DRAW_MSFILL with no colour (gfx.inc; raster.comp ms_fill: [5] bit 21, venice HLE's 8
; stencil bits through the mask).  The Fill's colour write tags its pixels (clipt: [18] bit 16), so
; that their samples take the colour at the next fragment (docs/re-raster.md "Multisampling": the
; tag).  Clobbers the volatile registers
ms_clear:
  push rdi
  sub rsp, 32
  call ms_on
  test eax, eax
  jz .out
  mov edx, [rsi + 8*4]
  test edx, 5 | 8
  jz .out
  lea rdi, [msrec]
  xor eax, eax
  mov ecx, DRAW_WORDS * 2
.z:
  mov [rdi + rcx*4 - 4], eax
  dec ecx
  jnz .z
  mov dword [rdi], DRAW_MSFILL
  vmovdqu xmm0, [rsi + 1*4]                       ; the box
  vmovdqu [rdi + 1*4], xmm0
  mov eax, [rsi + draw_t.wid]
  mov [rdi + draw_t.wid], eax
  mov r8, [gcur]
  call ms_m8
  shl eax, 8
  or eax, [r8 + gls.msn]
  test edx, 8
  jz .ns
  or eax, 0x200000
  mov ecx, [rsi + 10*4]
  mov [rdi + 12*4], ecx
.ns:
  test edx, 5
  jz .nz
  or eax, 0x100000
  mov r9d, [rsi + 9*4]
  mov ecx, [r8 + gls.msn]
.zk:
  mov [rdi + DRAW_WORDS*4 + rcx*4], r9d           ; (entry 1's [1 + k], k < N)
  dec ecx
  jnz .zk
.nz:
  mov [rdi + 5*4], eax
  mov eax, [g_mss_w]
  mov [rdi + 13*4], eax
  mov eax, [g_mss_h]
  mov [rdi + 14*4], eax
  mov rcx, rdi
  mov edx, 2
  call hle_put
.out:
  add rsp, 32
  pop rdi
  ret

; u.lo 86 (2 words): {op, value}: IRIS GL's acbuf, OpenGL's glAccum (re-raster.md "The accumulation
; buffer"; rec8: powerflip's SGI Logo, two AC_CLEARs, then 8 passes of AC_ACCUMULATE 1.0 and AC_RETURN
; 1/n, then AC_CLEAR), as ge.u's GE_ACBUF (sub_FFE7BAC0, and its 12-bit buffer's sub_FFE7DC48) makes
; the raster's 0x8008: nothing without an accumulation buffer (gls.acsize: 12 or 24).  In an OpenGL
; context the operation is GL's (GL_ACCUM 0x100 .. GL_ADD 0x104, libGLcore's __glvenim_Accum) and
; becomes (op & 15) + 1, IRIS GL's 1-5 (GL_LOAD clear-accumulate); IRIS GL's 0-5 are as they are.
; The value, as a double, is 0 when negative (or NaN), for every operation; then
;   0 AC_CLEAR: min(v, 4096) rounded, 4096 -> 4095: the accumulators' value, as operation 6's colour
;   1 accumulate, 2 clear-accumulate: OpenGL's v x 16 (single); min(v, 16); the weight
;     min(round(v 2^20), 0xFFFFFF) << 8 (x 2^28)
;   3 return: min(v, 1); round(v 4096) << 8 (x 2^20: rec8's 1/3 0x55500 .. 1/7 0x24900)
;   4 multiply: min(v, 16); min(round(v 2^24), 0x0FFFFFFF) >> 4 (x 2^20)
;   5 add: OpenGL's v x 4096 (single); min(v, 4096); min(round(v 4096), 0xFFFFFF) << 8
; round(x) = floor(x + 1/2) (sub_FFE7EA58).  Every weight goes to the raster as the GEs make it, and
; OpenGL's return as operation 7, the GEs' OpenGL return program (a pair shorter than IRIS GL's 3):
; the raster's arithmetic holds IRIS GL's values in its 8-bit pixel units and OpenGL's in 12-bit
; colour units, each library's own semantics (INFERRED 2026-12-05, re-raster.md "The accumulation
; buffer"; until then OpenGL's weights went / 16 and / 4096 into units the GEs' own didn't fit, and
; the JIT returned nothing in an OpenGL context).  OpenGL's do
; nothing in feedback or select mode (918's GE_ACBUF, sub_FFE7CA00: its OpenGL flag and 0x3310 &
; 0x1800; 5.3's 0x32D0); IRIS GL's acbuf draws in either (fbi3, by injection into rec8).
; A 24-bit buffer (gls.acsize 24) has ge.u's own routine (6.2's sub_FFE7CA20; 5.3's sub_FFE7BBA0
; not compared), DECODED 2026-12-05 by injecting every operation and sign of both libraries into
; gt6 (docs/re-raster.md "The 24-bit buffer"): .a24, its registers as acc_emit's 24-bit record.
hgl_acbuf:
  sub rsp, 72
  cmp edx, 2
  jb .out
  mov r8, [gcur]
  mov eax, [r8 + gls.acsize]
  cmp eax, 12
  je .on
  cmp eax, 24
  jne .out
.on:
  mov eax, [rcx]                                  ; the operation
  vmovss xmm0, [rcx + 4]                          ; the value
  xor r9d, r9d
  cmp dword [r8 + gls.ogl], 0
  jne .gl
  cmp eax, 0x100
  jb .op
.gl:
  and eax, 15                                     ; (OpenGL's: nothing in feedback or select mode)
  inc eax
  mov r9d, 1
  mov r10d, [r8 + gls.fb]
  or r10d, [r8 + gls.sel]
  jnz .out
.op:
  cmp eax, 5
  ja .out
  cmp dword [r8 + gls.acsize], 24                 ; (a 24-bit buffer: its own routine)
  je .a24
  mov r10d, eax
  vcvtss2sd xmm0, xmm0, xmm0
  vxorpd xmm1, xmm1, xmm1
  vmaxsd xmm0, xmm0, xmm1                         ; (negative or NaN: 0)
  test r10d, r10d
  jz .clr
  cmp r10d, 3
  je .ret
  cmp r10d, 4
  je .mul
  cmp r10d, 5
  je .add
  test r9d, r9d                                   ; 1, 2: accumulate, clear-accumulate
  jz .a1
  vmulsd xmm0, xmm0, [d_acc + 8]                  ; (OpenGL's: x 16)
  vcvtsd2ss xmm0, xmm0, xmm0
  vcvtss2sd xmm0, xmm0, xmm0
.a1:
  vminsd xmm0, xmm0, [d_acc + 8]                  ; min(v, 16) x 2^20
  vmulsd xmm0, xmm0, [d_acc + 16]
  mov ecx, 0xffffff
  call acc_rnd
  shl eax, 8
  jmp .emit
.ret:
  vminsd xmm0, xmm0, [d_acc + 32]                 ; min(v, 1) x 4096
  vmulsd xmm0, xmm0, [d_acc + 24]
  mov ecx, 0x7fffffff
  call acc_rnd
  shl eax, 8
  test r9d, r9d                                   ; (OpenGL's return: its own program, 7)
  jz .emit
  mov r10d, 7
  jmp .emit
.mul:
  vminsd xmm0, xmm0, [d_acc + 8]                  ; min(v, 16) x 2^24
  vmulsd xmm0, xmm0, [d_acc + 40]
  mov ecx, 0x0fffffff
  call acc_rnd
  shr eax, 4
  jmp .emit
.add:
  test r9d, r9d
  jz .d1
  vmulsd xmm0, xmm0, [d_acc + 24]                 ; (OpenGL's: x 4096)
  vcvtsd2ss xmm0, xmm0, xmm0
  vcvtss2sd xmm0, xmm0, xmm0
.d1:
  vminsd xmm0, xmm0, [d_acc + 24]                 ; min(v, 4096) x 4096
  vmulsd xmm0, xmm0, [d_acc + 24]
  mov ecx, 0xffffff
  call acc_rnd
  shl eax, 8
.emit:
  mov edx, eax
  mov ecx, r10d
  call acc_emit
  jmp .out
.clr:
  vminsd xmm0, xmm0, [d_acc + 24]                 ; AC_CLEAR: min(v, 4096), rounded, at most 4095
  mov ecx, 4095
  call acc_rnd
  mov [rsp + 32], eax
  mov [rsp + 36], eax
  mov [rsp + 40], eax
  mov ecx, 6
  lea r8, [rsp + 32]
  call acc_emit
  jmp .out
; A 24-bit buffer's operation (6.2's sub_FFE7CA20): v (double) first clamped to +-2^24, its sign
; choosing the negative program (16), round(x) = ge.u's sub_FFE7F900 (a24_rnd), W at most 0xFFFFFF;
; the registers 0x8008-0x800C at [rsp + 32..48] for acc_emit's 24-bit record (raster.c acc24 has
; what the raster does with them):
;   0 AC_CLEAR: u = round(v) + 0x800000 in 0..0xFFFFFF, a clear (9)
;   1 accumulate, 2 load: W = round(min(|v|, 65536) x 2^8, IRIS GL's, or x 2^23, OpenGL's): 0x8008
;     = W << 8 | 0x80, 0x8009 = 0x10000
;   3 return: v (OpenGL's x 1/2048) in [0, 1], R = round(v 2^24): 0x800C = R << 8 | 0x80 (7), or
;     R = 2^24 its own program (8); IRIS GL's x 16 (32)
;   4 multiply: 0.9999995 < |v| < 1.0000005: nothing for v > 0, else a negate (3); 0 a clear to
;     0x800000; |v| < 1: 0x8008 = round((1 - v) 2^23) << 8, 0x8009 = 0x10000, 0x800A = round(|v|
;     2^24) << 8 (4); |v| > 1: at most 4194303, A = (1 - 1/v) 2^23 (1/v ge.u's frcp and three Newton
;     steps: here a division and the last step), A' = a24_conv(A), F = round(|v| (A - A')), i =
;     a24_conv(|v|), f = round((|v| - i) 2^24) (2^24: i + 1, 0): 0x8008 = A' << 8 | F >> 16, 0x8009
;     = F << 16, 0x800A = i << 8 | f >> 16, 0x800B = f << 16, 0x800C = 0 (5)
;   5 add: W = round(|v|), IRIS GL's, or round(|v| 2^23), OpenGL's: 0x8008 = W << 8 (6)
.a24:
  mov r10d, eax
  vcvtss2sd xmm0, xmm0, xmm0
  vminsd xmm0, xmm0, [d_a24]                      ; (v in +-2^24)
  vmaxsd xmm0, xmm0, [d_a24 + 8]
  vmovsd [rsp + 56], xmm0
  vandpd xmm2, xmm0, [q_a24abs]                   ; |v|
  xor r11d, r11d
  vxorpd xmm1, xmm1, xmm1
  vucomisd xmm0, xmm1
  jae .a24s
  mov r11d, 16                                    ; (v < 0: the negative program)
.a24s:
  xor eax, eax
  mov [rsp + 32], eax
  mov [rsp + 36], eax
  mov [rsp + 40], eax
  mov [rsp + 44], eax
  mov [rsp + 48], eax
  test r10d, r10d
  jz .a24clr
  cmp r10d, 3
  je .a24ret
  cmp r10d, 4
  je .a24mul
  cmp r10d, 5
  je .a24add
  vminsd xmm0, xmm2, [d_a24 + 16]                 ; 1, 2: accumulate, load
  test r9d, r9d
  jnz .a24wg
  vmulsd xmm0, xmm0, [d_a24 + 24]                 ; (IRIS GL's x 2^8)
  jmp .a24w
.a24wg:
  vmulsd xmm0, xmm0, [d_a24 + 32]                 ; (OpenGL's x 2^23)
.a24w:
  call a24_rnd
  mov ecx, 0xffffff
  cmp eax, ecx
  cmova eax, ecx
  shl eax, 8
  or eax, 0x80
  mov [rsp + 32], eax
  mov dword [rsp + 36], 0x10000
  mov ecx, r10d
  or ecx, r11d
  jmp .a24emit
.a24add:
  vmovapd xmm0, xmm2
  test r9d, r9d
  jz .a24d
  vmulsd xmm0, xmm0, [d_a24 + 32]                 ; (OpenGL's x 2^23)
.a24d:
  call a24_rnd
  mov ecx, 0xffffff
  cmp eax, ecx
  cmova eax, ecx
  shl eax, 8
  mov [rsp + 32], eax
  mov dword [rsp + 36], 0x10000
  mov ecx, 6
  or ecx, r11d
  jmp .a24emit
.a24ret:
  vmovsd xmm0, [rsp + 56]
  test r9d, r9d
  jz .a24r
  vmulsd xmm0, xmm0, [d_a24 + 40]                 ; (OpenGL's x 1/2048)
.a24r:
  vxorpd xmm1, xmm1, xmm1
  vmaxsd xmm0, xmm0, xmm1
  vminsd xmm0, xmm0, [d_acc + 32]
  vmulsd xmm0, xmm0, [d_a24]
  call a24_rnd
  mov ecx, 8
  cmp eax, 0x1000000
  jae .a24r8
  shl eax, 8
  or eax, 0x80
  mov [rsp + 48], eax
  mov ecx, 7
.a24r8:
  test r9d, r9d
  jnz .a24emit
  or ecx, 32                                      ; (IRIS GL's: x 16)
  jmp .a24emit
.a24mul:
  vucomisd xmm2, [d_a24 + 48]                     ; |v| about 1: nothing, or a negate
  jbe .a24m0
  vucomisd xmm2, [d_a24 + 56]
  jae .a24m0
  mov ecx, 3
  test r11d, r11d
  jnz .a24emit
  jmp .out
.a24m0:
  vxorpd xmm1, xmm1, xmm1
  vucomisd xmm2, xmm1
  jne .a24m1
  mov eax, 0x800000                               ; (0: a clear to 0)
  jmp .a24fill
.a24m1:
  vucomisd xmm2, [d_acc + 32]
  jae .a24big
  vmovsd xmm0, [d_acc + 32]                       ; |v| < 1
  vsubsd xmm0, xmm0, [rsp + 56]
  vmulsd xmm0, xmm0, [d_a24 + 32]
  call a24_rnd
  shl eax, 8
  mov [rsp + 32], eax
  mov dword [rsp + 36], 0x10000
  vmulsd xmm0, xmm2, [d_a24]
  call a24_rnd
  shl eax, 8
  mov [rsp + 40], eax
  mov ecx, 4
  or ecx, r11d
  jmp .a24emit
.a24big:
  vminsd xmm2, xmm2, [d_a24 + 64]                 ; |v| > 1: at most 4194303
  vmovapd xmm3, xmm2
  test r11d, r11d
  jz .a24b
  vxorpd xmm3, xmm3, [q_a24sgn]                   ; (v)
.a24b:
  vmovsd xmm4, [d_acc + 32]
  vdivsd xmm4, xmm4, xmm3                         ; x = 1/v, then x (2 - v x)
  vmulsd xmm5, xmm3, xmm4
  vmovsd xmm0, [d_a24 + 72]
  vsubsd xmm0, xmm0, xmm5
  vmulsd xmm4, xmm4, xmm0
  vmovsd xmm0, [d_acc + 32]
  vsubsd xmm0, xmm0, xmm4
  vmulsd xmm5, xmm0, [d_a24 + 32]                 ; A = (1 - 1/v) 2^23
  vmovapd xmm0, xmm5
  call a24_conv                                   ; A'
  mov [rsp + 32], eax
  vcvtsi2sd xmm4, xmm4, eax
  vsubsd xmm0, xmm5, xmm4
  vmulsd xmm0, xmm0, xmm2
  call a24_rnd                                    ; F = round(|v| (A - A'))
  mov ecx, [rsp + 32]
  shl ecx, 8
  mov edx, eax
  shr edx, 16
  or ecx, edx
  mov [rsp + 32], ecx
  shl eax, 16
  mov [rsp + 36], eax
  vmovapd xmm0, xmm2
  call a24_conv                                   ; i
  mov r10d, eax
  vcvtsi2sd xmm4, xmm4, eax
  vsubsd xmm0, xmm2, xmm4
  vmulsd xmm0, xmm0, [d_a24]
  call a24_rnd                                    ; f = round((|v| - i) 2^24)
  cmp eax, 0x1000000
  jne .a24b2
  inc r10d
  xor eax, eax
.a24b2:
  shl r10d, 8
  mov edx, eax
  shr edx, 16
  or r10d, edx
  mov [rsp + 40], r10d
  shl eax, 16
  mov [rsp + 44], eax
  mov ecx, 5
  or ecx, r11d
  jmp .a24emit
.a24clr:
  vmovsd xmm0, [rsp + 56]
  call a24_rnd
  add eax, 0x800000
  xor ecx, ecx
  cmp eax, ecx
  cmovl eax, ecx
  mov ecx, 0xffffff
  cmp eax, ecx
  cmovg eax, ecx
.a24fill:
  mov [rsp + 32], eax                             ; (R, G and B the same)
  mov [rsp + 36], eax
  mov [rsp + 40], eax
  mov ecx, 9
.a24emit:
  or ecx, 0x100
  lea r8, [rsp + 32]
  call acc_emit
.out:
  add rsp, 72
  ret

; a24_conv(x xmm0) -> eax = ge.u's double to integer (sub_FFE7F998): x + 2^24 with the double's low
; word's bits 27:0 cleared (the fraction, below 2^25), less 2^24, so floor(x) but for x within 2^-29
; below an integer, which rounds up (sub_FFE7F900's -2.5 then gives multiply's F = 1, as the GEs'
; 0x8009 = 0x10000: plain floor gave 0); only eax and xmm0 change
a24_conv:
  vaddsd xmm0, xmm0, [d_a24]
  vandpd xmm0, xmm0, [q_a24frac]
  vsubsd xmm0, xmm0, [d_a24]
  vcvttsd2si eax, xmm0
  ret

; a24_rnd(x xmm0) -> eax = ge.u's round (sub_FFE7F900): a24_conv(|x| + 1/2), with x's sign; only
; eax, xmm0 and xmm1 change
a24_rnd:
  vxorpd xmm1, xmm1, xmm1
  vucomisd xmm0, xmm1
  jb .neg
  vaddsd xmm0, xmm0, [d_acc]
  jmp a24_conv
.neg:
  vsubsd xmm0, xmm1, xmm0
  vaddsd xmm0, xmm0, [d_acc]
  sub rsp, 8
  call a24_conv
  add rsp, 8
  neg eax
  ret

; acc_rnd(x xmm0 >= 0, max ecx) -> eax = min(floor(x + 1/2), max): ge.u's rounding (sub_FFE7EA58);
; only eax, xmm0 and xmm1 change
acc_rnd:
  vaddsd xmm0, xmm0, [d_acc]
  vroundsd xmm0, xmm0, xmm0, 1
  vcvtsi2sd xmm1, xmm1, ecx
  vminsd xmm0, xmm0, xmm1
  vcvttsd2si eax, xmm0
  ret

; acc_emit(op ecx, weight edx, colour r8): the JIT's accumulation record (raster.asm acc_fill,
; raster.comp acc) over the window's box (placed's scissor, as a clear's) in the draw buffer: a Tri
; of 2 entries with flag 64, the operation in [10] bits 10:8, the weight in [20], the buffer in [19],
; its edges always inside (each a = b = 0, V the sign that passes); operation 6, the clear, takes
; the 3 words at r8 (R, G, B) as its colour, [5..7].  A draw to both buffers (FRONT_AND_BACK) takes
; bank 0 (GUESS: ge.u's names one, b).  A 24-bit buffer's (ecx = 0x100 | its operation: hgl_acbuf
; .a24): [10] = 64, [21] the operation, [11..15] the 5 words at r8 (0x8008-0x800C, or a clear's
; value for R, G, B); its return to both buffers writes both, as the GEs' list of banks does
; (the accumulate's and load's colour bank as the 12-bit one's, GUESS)
acc_emit:
  push rbx
  push rsi
  push rdi
  push r12
  push r13
  sub rsp, 32
  mov r12d, ecx
  mov r13d, edx
  mov rdi, r8
  call rec_flush
  mov rbx, [gcur]
  mov rsi, [grec_ptr]
  xor eax, eax
  mov ecx, DRAW_WORDS * 2
.z:
  mov [rsi + rcx*4 - 4], eax
  dec ecx
  jnz .z
  mov rsi, [grec_ptr]                             ; (placed's values, in the next entry, then
  lea rsi, [rsi + DRAW_WORDS * 4]
  call placed                                     ; the edges there)
  mov r9, rsi
  mov rsi, [grec_ptr]
  test eax, eax
  jz .out
  mov eax, [r9 + 8*4]                             ; the box: placed's scissor, on the screen
  xor ecx, ecx
  cmp eax, ecx
  cmovl eax, ecx
  mov [rsi + 1*4], eax
  mov [rsi + 8*4], eax                            ; (the edges' origin: anywhere)
  mov eax, [r9 + 9*4]
  cmp eax, ecx
  cmovl eax, ecx
  mov [rsi + 2*4], eax
  mov [rsi + 9*4], eax
  mov eax, [r9 + 10*4]
  mov ecx, [g_recfg + recfg.xmax]
  cmp eax, ecx
  cmovg eax, ecx
  mov [rsi + 3*4], eax
  mov eax, [r9 + 11*4]
  mov ecx, [g_recfg + recfg.ymax]
  cmp eax, ecx
  cmovg eax, ecx
  mov [rsi + 4*4], eax
  mov eax, [rsi + 1*4]
  cmp eax, [rsi + 3*4]
  jg .out
  mov eax, [rsi + 2*4]
  cmp eax, [rsi + 4*4]
  jg .out
  xor eax, eax                                    ; entry 1: the edges, always inside
  mov ecx, DRAW_WORDS
.ze:
  mov [r9 + rcx*4 - 4], eax
  dec ecx
  jnz .ze
  mov dword [r9 + 1*4], 1                         ; sg, c
  mov dword [r9 + 2*4], 1
  mov dword [r9 + 4*4], 0x100                     ; V0 = 2^40, V1 = V2 = -2^40 (edges 1 and 2
  mov dword [r9 + 6*4], 0xffffff00                ; are taken with -sg)
  mov dword [r9 + 8*4], 0xffffff00
  mov dword [rsi], DRAW_TRI
  call clipt
  mov [rsi + draw_t.wid], eax
  call buffers
  test eax, eax
  js .out
  cmp eax, 3
  je .out                                         ; (no buffer: nothing)
  cmp eax, 2
  jne .buf
  mov ecx, r12d                                   ; (a 24-bit buffer's return: both)
  and ecx, 0x10f
  cmp ecx, 0x107
  je .buf
  cmp ecx, 0x108
  je .buf
  xor eax, eax
.buf:
  mov [rsi + draw_t.buf], eax
  cmp r12d, 0x100
  jb .a12
  mov eax, r12d                                   ; a 24-bit buffer's: [21], [11..15]
  movzx eax, al
  mov [rsi + 21*4], eax
  mov dword [rsi + 10*4], 64
  COPYD rsi + 11*4, rdi, 5
  jmp .put
.a12:
  mov eax, r12d                                   ; the operation
  shl eax, 8
  or eax, 64
  mov [rsi + 10*4], eax
  cmp r12d, 6
  jne .w
  mov eax, [rdi]                                  ; the clear's colour
  mov [rsi + 5*4], eax
  mov eax, [rdi + 4]
  mov [rsi + 6*4], eax
  mov eax, [rdi + 8]
  mov [rsi + 7*4], eax
  jmp .put
.w:
  mov [rsi + 20*4], r13d                          ; the weight
.put:
  mov rcx, rsi
  mov edx, 2
  call hle_put
.out:
  add rsp, 32
  pop r13
  pop r12
  pop rdi
  pop rsi
  pop rbx
  ret

; ── the fast spheres (u.hi CC, D4, D3: docs/re/hle-irisgl.md "Fast spheres") ─────────────────────
; IRIS GL's sphere library (libsphere, IRIX 6.2's sphere.o; CONFIRMED from its code) draws a sphere
; in its bitmap mode as a square of its own 256 x 256 texture: sphbgnbitmap sends glcompat(0x41A,
; 1) (u.hi CC {1}), zbuffer(FALSE), texbind and tevbind (TV_MODULATE) of the texture; sphcolor
; glcompat(0x41B, c) (u.hi D4 {r, g, b, a}); sphdraw glcompat(0x41C, s) (u.hi D3 {x, y, z,
; radius}); sphendbitmap u.hi CC {0}, tevbind(0) and the zbuffer as it was.  Its texel (point
; sampled) at x, y from -1 to 1: 0 outside the disc x^2 + y^2 <= 0.9999; inside R the highlight
; clamp(2 (N.L) h - 0.7071, 0, 1)^4 / 2, G the diffuse light (max(N.L, 0) + 0.2) / 1.2 / 2, B the
; height h = sqrt(1 - x^2 - y^2), A 1, N = (x, y, h), L = (0.5, 0.5, 0.7071).  What the GEs do with
; the commands is CONFIRMED from their code (6.5.22's fcg_ge.u and IRIX 6.2 patch 2739's ge.u, the
; same instructions): hgl_sphmode, hgl_sphcolor, hgl_sphdraw.  What the image engines then do with
; the texel (ge.u's image engine mode 5, the sphere program) isn't known; here the library's intent
; (Ty's choice, 2026-12-21; GUESS): nothing outside the disc, the colour sphcolor's x 2 G + 2 R,
; the depth the centre's less the height x the depth radius (gl.frag, GL_F_SPH)

; u.hi CC (1 word): GE_FASTSPHERE_MODE, {1} sphbgnbitmap's, {0} sphendbitmap's.  ge.u's
; sub_FFEA40A0 turns sphere mode on for a nonzero word unless the window can't have it: u.hi 4F's
; layout (gls.mslay) & 0x3F, + 5, at least the pixel's words (u.hi C0's word 2: 16 in small pixels,
; 32 in medium, 64 in large; X's screen init, hx_screen), u.hi 3E's word 0 or u.hi A2's 0, or the
; matrix mode MSINGLE: then, as for {0}, it's off.  Either way the image engines' mode becomes "none"
; ([0x3388] = 1, which blendfunction makes 2 and logicop 3): blending and the logic op off until
; those come again (INFERRED: the man page's "reset").  gt5's igl window (u.hi 4F 0x101C440D in
; small pixels: 13 + 5 >= 16) has none
hgl_sphmode:
  test edx, edx
  jz .out
  mov r8, [gcur]
  xor eax, eax
  mov [r8 + gls.blend], eax
  mov [r8 + gls.lop], eax
  cmp dword [rcx], 0
  je .set
  mov ecx, [r8 + gls.mslay]
  and ecx, 0x3f
  add ecx, 5
  mov edx, [scr_px]                               ; (none from X yet: the format's, 16 for small
  test edx, edx                                   ; pixels, 4 x the store's samples a pixel for
  jnz .px                                         ; medium and large: vof.asm g_mss_n)
  mov edx, [g_mss_n]
  shl edx, 2
  mov r9d, 16
  cmp edx, r9d
  cmovb edx, r9d
.px:
  cmp ecx, edx
  jae .set
  cmp dword [r8 + gls.zbits], 0
  je .set
  cmp dword [r8 + gls.lb0], 0
  je .set
  cmp dword [r8 + gls.mmode], 0
  je .set
  inc eax
.set:
  mov [r8 + gls.sph], eax
.out:
  ret

; u.hi D4 (4 floats): GE_FASTSPHERE_COLOR, sphcolor's: in sphere mode R, G and B each clamped to
; [0, 1], x 4095.9 and truncated (ge.u's sub_FFEA41F8: 12 bits, into the raster's constant colour
; with A's word left out); outside it nothing
hgl_sphcolor:
  cmp edx, 3
  jb .out
  mov r8, [gcur]
  cmp dword [r8 + gls.sph], 0
  je .out
  vmovups xmm0, [rcx]
  vxorps xmm1, xmm1, xmm1
  vmaxps xmm0, xmm0, xmm1
  vminps xmm0, xmm0, [f4_acp1]
  vmulps xmm0, xmm0, [f4_sphc]
  vcvttps2dq xmm0, xmm0
  vpextrd eax, xmm0, 1
  shl eax, 12
  vpextrd ecx, xmm0, 0
  or eax, ecx
  mov [r8 + gls.sphc], eax
  vpextrd eax, xmm0, 2
  mov [r8 + gls.sphc + 4], eax
.out:
  ret

; u.hi D3 (4 floats): GE_FASTSPHERE_DATA, sphdraw's {x, y, z, radius}, which the CP gives the GEs
; in turn.  In sphere mode ge.u's sub_FFE8C980 (single precision, each sum in this order):
;   the centre in eye coordinates e = V (x, y, z, 1) (rows 0-2, e's w taken as 1), its clip
;   coordinates c = P e, NDC n = c / c_w; nothing for n_z < -1 or not <= 1 (a NaN);
;   for each of the eye's axes a: r_a = radius |V row a's first three|, the centre moved by r_a
;   along it, c' = c + r_a P column a, n' = c' / c'_w, d_a = |n' - n|;
;   two triangles (v0 v1 v2, v2 v3 v0) through the GEs' plain triangle routine, unsnapped: the
;   corners n_x -+ d_x, n_y -+ d_y in the viewport (lower left v0, then counterclockwise), s and t
;   0 at the lower left, 1 at the upper right; and to the raster's constant colour the depth
;   radius trunc(d_z w5 / 256) and the centre's depth zfix >> 8, 24 bits, zfix =
;   trunc((float)((double)w6 + (double)(float)(n_z w5))) as 32 bits (u.hi 2E's w5, w6).
; In 6.2 + patch 2739's and 6.5.22's microcode the second triangle never comes: the triangle
; routine leaves the mode word in r4, where D3 keeps the routines' table, and the second call reads
; its routine at an address ge.u doesn't map (a GE fault on the board; 5.3's and the 6.2 CD's
; microcode load the table again and draw both).  Both here: the library's intent.  CONFIRMED
; offline (2026-12-21, getest -r through venice JIT's GEs and this, 6.2 + 2739's and 5.3's): the
; depth, depth radius and colour words the same bit for bit, the corners within 0.002 pixel
; (docs/re/hle-irisgl.md "Fast spheres").
; Here they're six vertices of the open record (PRIM_SPH: sph_flush), in NDC under the identity,
; with the depth, the depth radius and sphcolor's colour in words 8-11 (GL_V_SPH: gl.vert's pta),
; u and v level 0's texels (tex_wh; the GEs' vertex scales aren't theirs: GUESS); 1 / c_w by a
; division, sqrt correctly rounded (ge.u's own routines may differ in the last bits).  Outside
; sphere mode, or in colour-index mode (GUESS: the man page's RGB alone), nothing.  hle_run carries
; it out at once (hgl_run), so the spheres one after another go out in one record
hgl_sphdraw:
  cmp edx, 4
  jb .ret
  mov r8, [gcur]
  cmp dword [r8 + gls.sph], 0
  je .ret
  cmp dword [r8 + gls.rgb], 0
  je .ret
  push rbx
  push rsi
  push rdi
  sub rsp, 176                                    ; [32] the words, [48] c, [64] n, [80] the r_a,
  mov rbx, r8                                     ; [96] the d_a, [112] the vertices' words
  vmovups xmm0, [rcx]
  vmovups [rsp + 32], xmm0
  cmp dword [rec_prim], PRIM_SPH                  ; (the open record: spheres, room for one more)
  je .same
  call rec_flush
  mov dword [rec_prim], PRIM_SPH
  mov dword [rec_hol], 0
  mov dword [rec_pmb], 0
.same:
  cmp dword [rec_n], REC_VMAX - 6
  jbe .room
  call rec_flush
.room:
  mov eax, [rbx + gls.vsp]                        ; rdi = V, rsi = P (the stacks' tops)
  shl eax, 6
  lea rdi, [rbx + rax + gls.vs]
  mov eax, [rbx + gls.psp]
  shl eax, 6
  lea rsi, [rbx + rax + gls.ps]
  vbroadcastss xmm0, [rsp + 32]                   ; e = x V_c0, + y V_c1, + z V_c2, + V_c3
  vmulps xmm0, xmm0, [rdi]
  vbroadcastss xmm1, [rsp + 36]
  vmulps xmm1, xmm1, [rdi + 16]
  vaddps xmm0, xmm1, xmm0
  vbroadcastss xmm1, [rsp + 40]
  vmulps xmm1, xmm1, [rdi + 32]
  vaddps xmm0, xmm1, xmm0
  vaddps xmm0, xmm0, [rdi + 48]
  vbroadcastss xmm1, xmm0                         ; c = e_x P_c0, + e_y P_c1, + e_z P_c2, + P_c3
  vmulps xmm1, xmm1, [rsi]
  vshufps xmm2, xmm0, xmm0, 0x55
  vmulps xmm2, xmm2, [rsi + 16]
  vaddps xmm1, xmm2, xmm1
  vshufps xmm2, xmm0, xmm0, 0xaa
  vmulps xmm2, xmm2, [rsi + 32]
  vaddps xmm1, xmm2, xmm1
  vaddps xmm1, xmm1, [rsi + 48]
  vmovups [rsp + 48], xmm1
  vshufps xmm2, xmm1, xmm1, 0xff                  ; n = c / c_w
  vmovss xmm3, [f_one]
  vdivss xmm3, xmm3, xmm2
  vbroadcastss xmm3, xmm3
  vmulps xmm2, xmm1, xmm3
  vmovups [rsp + 64], xmm2
  vshufps xmm3, xmm2, xmm2, 0xaa                  ; (-1 <= n_z <= 1, else nothing: a NaN too)
  vucomiss xmm3, [f_m1]
  jb .out
  vucomiss xmm3, [f_one]
  ja .out
  vmovups xmm0, [rdi]                             ; r_a = radius sqrt(m_a0^2, + m_a1^2, + m_a2^2)
  vmulps xmm0, xmm0, xmm0
  vmovups xmm1, [rdi + 16]
  vmulps xmm1, xmm1, xmm1
  vaddps xmm0, xmm1, xmm0
  vmovups xmm1, [rdi + 32]
  vmulps xmm1, xmm1, xmm1
  vaddps xmm0, xmm1, xmm0
  vsqrtps xmm0, xmm0
  vbroadcastss xmm1, [rsp + 44]
  vmulps xmm0, xmm1, xmm0
  vmovups [rsp + 80], xmm0
  xor ecx, ecx
.axis:
  vbroadcastss xmm0, [rsp + 80 + rcx*4]           ; c' = c + r_a P_ca, n' = c' / c'_w
  mov eax, ecx
  shl eax, 4
  vmulps xmm0, xmm0, [rsi + rax]
  vaddps xmm0, xmm0, [rsp + 48]
  vshufps xmm1, xmm0, xmm0, 0xff
  vmovss xmm2, [f_one]
  vdivss xmm2, xmm2, xmm1
  vbroadcastss xmm2, xmm2
  vmulps xmm0, xmm0, xmm2
  vsubps xmm0, xmm0, [rsp + 64]                   ; d_a = sqrt(dz^2 + (dy^2 + dx^2))
  vmulps xmm0, xmm0, xmm0
  vshufps xmm1, xmm0, xmm0, 0x55
  vaddss xmm1, xmm1, xmm0
  vshufps xmm2, xmm0, xmm0, 0xaa
  vaddss xmm1, xmm2, xmm1
  vsqrtss xmm1, xmm1, xmm1
  vmovss [rsp + 96 + rcx*4], xmm1
  inc ecx
  cmp ecx, 3
  jb .axis
  vmovss xmm0, [rsp + 72]                         ; word 8: the centre's depth, 24 bits (zfix
  vmulss xmm0, xmm0, [rbx + gls.zw5]              ; 64-bit truncated, its low 32 bits: as ge.u's
  vcvtss2sd xmm0, xmm0, xmm0                      ; sub_FFEF5980, unsigned past 2^31)
  vcvtss2sd xmm1, xmm1, [rbx + gls.zw6]
  vaddsd xmm0, xmm1, xmm0
  vcvtsd2ss xmm0, xmm0, xmm0
  vcvttss2si rax, xmm0
  sar eax, 8
  mov [rsp + 112 + 8*4], eax
  vmovss xmm0, [rsp + 104]                        ; word 9: the depth radius
  vmulss xmm0, xmm0, [rbx + gls.zw5]
  vdivss xmm0, xmm0, [f_256]
  vcvttss2si rax, xmm0
  mov [rsp + 112 + 9*4], eax
  mov eax, [rbx + gls.sphc]                       ; words 10, 11: the colour
  mov [rsp + 112 + 10*4], eax
  mov eax, [rbx + gls.sphc + 4]
  mov [rsp + 112 + 11*4], eax
  mov eax, [rsp + 72]                             ; (z n_z, w 1, the colour white, u v r 0, q 1)
  mov [rsp + 112 + 2*4], eax
  mov eax, [f_one]
  mov [rsp + 112 + 3*4], eax
  mov [rsp + 112 + 4*4], eax
  mov [rsp + 112 + 5*4], eax
  mov [rsp + 112 + 6*4], eax
  mov [rsp + 112 + 7*4], eax
  mov [rsp + 112 + 15*4], eax
  xor eax, eax
  mov [rsp + 112 + 12*4], eax
  mov [rsp + 112 + 13*4], eax
  mov [rsp + 112 + 14*4], eax
  call tex_wh                                     ; xmm1 = (W, H, ..)
  vshufps xmm0, xmm1, xmm1, 0x55                  ; xmm0 = H
  vmovss xmm4, [rsp + 64]
  vmovss xmm5, [rsp + 68]
  vsubss xmm2, xmm4, [rsp + 96]                   ; x: xmm2 left, xmm3 right
  vaddss xmm3, xmm4, [rsp + 96]
  vsubss xmm4, xmm5, [rsp + 100]                  ; y: xmm4 bottom, xmm5 top
  vaddss xmm5, xmm5, [rsp + 100]
  mov eax, [rec_n]
  shl eax, 6
  mov r10, [grec_ptr]
  lea r10, [r10 + rax + REC_VW * 4]
  COPYV_R r10, rsp + 112                          ; v0: left, bottom (0, 0)
  vmovss [r10], xmm2
  vmovss [r10 + 4], xmm4
  COPYV_R r10 + 64, rsp + 112                     ; v1: right, bottom (W, 0)
  vmovss [r10 + 64], xmm3
  vmovss [r10 + 64 + 4], xmm4
  vmovss [r10 + 64 + 48], xmm1
  COPYV_R r10 + 128, rsp + 112                    ; v2: right, top (W, H)
  vmovss [r10 + 128], xmm3
  vmovss [r10 + 128 + 4], xmm5
  vmovss [r10 + 128 + 48], xmm1
  vmovss [r10 + 128 + 52], xmm0
  COPYV_R r10 + 192, r10 + 128                    ; v2 again
  COPYV_R r10 + 256, rsp + 112                    ; v3: left, top (0, H)
  vmovss [r10 + 256], xmm2
  vmovss [r10 + 256 + 4], xmm5
  vmovss [r10 + 256 + 52], xmm0
  COPYV_R r10 + 320, r10                          ; v0 again
  mov eax, [rec_n]                                ; (a whole primitive each: held, hgl_settle)
  add eax, 6
  mov [rec_n], eax
  mov [rec_held], eax
.out:
  add rsp, 176
  pop rdi
  pop rsi
  pop rbx
.ret:
  ret

; sph_flush(rbx = the GL state; rec_flush): the open record's spheres (PRIM_SPH: hgl_sphdraw's two
; triangles each) as a record of triangles (kind 0) under GL_F_SPH: RGB, with the texture block when
; texturing is on (sphbgnbitmap's texbind and tevbind; gl.frag draws nothing without the texel), no
; vertex grid (ge.u's triangles are as it works them out), the depth test on with the context's
; compare and write mask whatever zbuffer says (sphbgnbitmap turns it off; GUESS: the sphere
; program tests the depth it makes), no blending, logic op, stencil, colour mask, pattern, fog,
; clip planes or lighting (the man page: not obeyed), the identity matrix (the vertices in NDC).
; In feedback and select mode too, and drawn (GUESS: ge.u's sphere mode puts the plain triangle
; routines back).  Under a plane draw mode nothing (GUESS: RGB alone).  Clobbers the volatile
; registers
sph_flush:
  push rsi
  push rdi
  sub rsp, 40
  mov rsi, [grec_ptr]
  call buffers
  test eax, eax
  js .out
  test ecx, ecx
  jnz .out
  mov [rsi + 19*4], eax
  mov dword [rsi + 7*4], F_RGB | F_SPH
  call placed
  test eax, eax
  jz .out
  xor eax, eax
  mov [rsi + 25*4], eax
  mov [rsi + 26*4], eax
  xor ecx, ecx                                    ; (the blocks' words: the texture block's)
  cmp dword [rbx + gls.ton], 0
  je .untex
  or dword [rsi + 7*4], F_TEX
  mov ecx, GL_TB_WORDS
.untex:
  mov [rsp + 32], ecx
  mov eax, REC_VW - REC_V0                        ; (the header, as far as it's made, to where it,
  sub eax, ecx                                    ; the matrix and the block end at the vertices:
  lea r8, [rsi + rax*4]                           ; rec_flush's way)
  COPYD r8, rsi, DRAW_WORDS
  mov rsi, r8
  mov edi, REC_V0
  mov [rsi + 27*4], edi
  test dword [rsi + 7*4], F_TEX
  jz .notb
  call tex_block
.notb:
  mov eax, REC_V0
  add eax, [rsp + 32]
  mov [rsi + 5*4], eax
  mov ecx, [rec_n]
  imul eax, ecx, VWORDS
  add eax, [rsi + 5*4]
  add eax, DRAW_WORDS - 1
  xor edx, edx
  mov r8d, DRAW_WORDS
  div r8d
  mov [rsi + 1*4], eax
  mov dword [rsi], DRAW_GL
  mov ecx, [rec_n]
  mov [rsi + 2*4], ecx
  mov dword [rsi + 3*4], 0
  mov dword [rsi + 4*4], VWORDS
  mov dword [rsi + 6*4], DRAW_WORDS
  mov eax, [rbx + gls.zfunc]                      ; [16] the depth test on, the compare, the write
  shl eax, 1
  mov ecx, [rbx + gls.zwr]
  shl ecx, 4
  or eax, ecx
  or eax, 1
  mov [rsi + 16*4], eax
  mov eax, [f_one]
  mov [rsi + 17*4], eax
  call clipt
  mov [rsi + 18*4], eax
  mov eax, [rbx + gls.zw5]
  mov [rsi + 20*4], eax
  mov eax, [rbx + gls.zw6]
  mov [rsi + 21*4], eax
  xor eax, eax
  mov [rsi + 22*4], eax
  mov [rsi + 23*4], eax
  mov [rsi + 24*4], eax
  lea rax, [ident]
  COPYD rsi + DRAW_WORDS*4, rax, 16
  mov edx, [rsi + 1*4]                            ; (the last entry's words past the vertices: 0)
  imul ecx, edx, DRAW_WORDS
  mov eax, [rec_n]
  imul eax, eax, VWORDS
  add eax, [rsi + 5*4]
.pad:
  cmp eax, ecx
  jae .put
  mov dword [rsi + rax*4], 0
  inc eax
  jmp .pad
.put:
  mov rcx, rsi
  call hle_put
.out:
  add rsp, 40
  pop rdi
  pop rsi
  ret

; ── picking, selection and feedback (docs/re-pick.md; rec10: chess) ───────────────────────────────
; IRIS GL's pick / gselect: the kernel locks a buffer (p.hi 11, gfx/hle.asm h_odmaset), libgl turns
; select mode on (u.hi 49), draws the scene with names (u.lo B7-BA), turns it off and asks for the
; count (p.hi 12, h_feed: PICKFEED).  In select mode nothing is drawn: each primitive is clipped
; (the pick matrix in the projection makes the clip volume the pick region) and the first to survive
; after a change of the names writes a hit record into the buffer by ODMA, as ge.u's select
; handlers do (sub_FFEB3618): depth << 16 | seq, then the names two a word.  ge.u's GEs each write
; one for the primitives they were dealt, all with one seq, and libgl drops the repeats: one here.
; rec10 (chess: the e2 pawn's square 12, e4's 28, Hint's button 100) is the reference.
;
; Feedback (IRIS GL's feedback(), u.hi 48; OpenGL's glRenderMode(FEEDBACK), u.lo E5) and OpenGL's
; select mode (glRenderMode(SELECT)) write by ODMA too, into the buffer the kernel locked, and draw
; nothing: each primitive of the open record (fb_rec) through its matrix into clip coordinates,
; clipped by ge.u's polygon clipper (fb_clip: its planes, its order, its interpolation), culled,
; and then each vertex in the window's coordinates as the API's feedback words (fb_out), or in
; select mode its window z into the hit's least and greatest (fb_ztrack).  OpenGL's hit records go
; out when the names change (gln_flush, ge.u's sub_FFEB3790): seq, the depth, z min and z max as
; 32-bit fractions, the names.  libgl's bbox2 (compview, imgworks) brackets IRIS GL's feedback with
; u.hi 08 / 09 (gfx/hle.asm h_rdstart, h_rdfinish), its words going into the rdata page.  Probed
; through venice JIT by injection (docs/re-pick.md "Feedback"): bt2 and qt3 for OpenGL, rec8
; (powerflip) and rec10 for IRIS GL

; u.hi 49 (1 word): select mode, on for any word but 0 (gselect and pick send 2), off for 0;
; nothing while feedback is on (ge.u's GE_PICK, sub_FFEB3428, tests the GEs' feedback flag 0x800
; first).  The open record goes out first, drawn or tested in the mode it was made in
hgl_selmode:
  test edx, edx
  jz .out
  push rcx
  sub rsp, 32
  call rec_flush
  add rsp, 32
  pop rcx
  mov r8, [gcur]
  cmp dword [r8 + gls.fb], 0
  jne .out
  xor eax, eax
  cmp dword [rcx], 0
  setne al                                        ; (SEL_IRIS)
  mov [r8 + gls.sel], eax
.out:
  ret

; u.hi 48 (1 word): IRIS GL's feedback mode, on for any word but 0, off for 0; nothing while select
; mode is on (ge.u's GE_FEEDBACK, sub_FFEB3200, tests 0x1000 first).  The open record goes out
; first.  Each primitive then writes its type and its words' count as floats, and 11 words a vertex
; (fb_irisvtx): a point 95, 11; a line 113, 22; a triangle 72, 33 (rec8's, by injection)
hgl_feedback:
  test edx, edx
  jz .out
  push rcx
  sub rsp, 32
  call rec_flush
  add rsp, 32
  pop rcx
  mov r8, [gcur]
  cmp dword [r8 + gls.sel], 0
  jne .out
  xor eax, eax
  cmp dword [rcx], 0
  setne al                                        ; (FB_IRIS)
  mov [r8 + gls.fb], eax
.out:
  ret

; u.hi 98 (1 word): IRIS GL's passthrough(n): 176.0, 1.0 and n as a float (rec8's, by injection:
; -1 as -1.0).  Only in feedback mode here (a GUESS that ge.u writes it in any mode, as it does
; OpenGL's: with no buffer locked the words would go nowhere useful)
hgl_passthru:
  test edx, edx
  jz .out
  push rbx
  sub rsp, 32
  mov ebx, [rcx]
  call rec_flush
  mov r8, [gcur]
  cmp dword [r8 + gls.fb], 0
  je .done
  mov edx, 0x43300000                             ; 176.0
  call fb_word
  mov edx, 0x3f800000                             ; 1.0
  call fb_word
  vcvtsi2ss xmm0, xmm0, ebx
  vmovd edx, xmm0
  call fb_word
.done:
  add rsp, 32
  pop rbx
.out:
  ret

; u.lo E5 (1 word): glRenderMode: RENDER 0x1C00, FEEDBACK 0x1C01, SELECT 0x1C02, as ge.u's
; GE_OPENGL_RENDER_MODE (sub_FFEB4A78) sets it: select mode's last hit record out first (when the
; select flag 0x1000 is on), the name stack emptied, no hit; then RENDER turns both modes off,
; FEEDBACK feedback on and select off, SELECT the other way round (with its clip planes at 1.000375
; w: fc_pl2); another mode changes nothing more (libGLcore raises its error itself)
hgl_glrmode:
  test edx, edx
  jz .out
  push rbx
  sub rsp, 32
  mov ebx, [rcx]
  call ogl
  call rec_flush
  mov r8, [gcur]
  cmp dword [r8 + gls.sel], 0
  je .nf
  call gln_flush
.nf:
  mov r8, [gcur]
  mov dword [r8 + gls.ndepth], 0
  mov dword [r8 + gls.selhit], 0
  xor eax, eax
  xor ecx, ecx
  cmp ebx, 0x1C00
  je .set
  mov eax, FB_GL
  cmp ebx, 0x1C01
  je .set
  xor eax, eax
  mov ecx, SEL_GL
  cmp ebx, 0x1C02
  jne .done
.set:
  mov [r8 + gls.fb], eax
  mov [r8 + gls.sel], ecx
  test ecx, ecx                                   ; (RENDER, FEEDBACK)
  jnz .done
  call pm_off
.done:
  add rsp, 32
  pop rbx
.out:
  ret

; u.lo BB (1 word): glFeedbackBuffer's type, 2D 0x600 .. 4D_COLOR_TEXTURE 0x604, as ge.u's
; sub_FFEB48F0 keeps it, the vertex's words as flags (gls.fbtype, fb_glwin): 0x40 z, 0x80 w, 0x100
; the colour's first word (the index, or red), 0x200 green, blue and alpha (RGB mode alone, as the
; GEs' colour mode is at the call), 0x400 the texture coordinate.  Another type: none of them, and
; GL_INVALID_ENUM (ge.u's sub_FFEED068)
hgl_glfbtype:
  test edx, edx
  jz .out
  push rbx
  sub rsp, 32
  mov ebx, [rcx]
  call ogl
  call rec_flush
  mov r8, [gcur]
  mov dword [r8 + gls.fbtype], 0
  lea eax, [rbx - 0x600]
  cmp eax, 5
  jae .enum
  lea rcx, [fbt_tab]
  mov eax, [rcx + rax*4]
  test eax, 0x100
  jz .t
  cmp dword [r8 + gls.rgb], 0
  je .t
  or eax, 0x200
.t:
  mov [r8 + gls.fbtype], eax
  jmp .done
.enum:
  mov ecx, 0x500
  call gl_seterr
.done:
  add rsp, 32
  pop rbx
.out:
  ret

; u.lo BC (3 words): libGLcore's feedback for glBitmap, glDrawPixels and glCopyPixels in feedback
; and select modes: {kind 0, 1, 2; glBitmap's xmove, ymove as floats}.  In feedback mode
; BITMAP_TOKEN, DRAW_PIXEL_TOKEN or COPY_PIXEL_TOKEN and the raster position's vertex (fb2's, by
; injection: its window coordinates, z, w, colour and texture coordinate as glRasterPos left them;
; no test of its validity).  A bitmap then moves the raster position by its move, as GL says; ge.u
; moves only the copy of the GE that took the command, so venice JIT puts two bitmaps in a row at
; one place (fb2): docs/re-pick.md "Feedback", a difference kept
hgl_gldrawother:
  cmp edx, 3
  jb .out
  push rbx
  push rsi
  sub rsp, 40
  mov rsi, rcx
  call ogl
  call rec_flush
  mov rbx, [gcur]
  mov eax, [rsi]
  cmp eax, 2
  ja .done
  cmp dword [rbx + gls.fb], FB_GL
  jne .move
  lea rcx, [fb_dotok]
  mov edx, [rcx + rax*4]
  call fb_word
  vmovsd xmm0, [rbx + gls.rpfx]                   ; (x, y), (z, w)
  vmovsd [fc_w], xmm0
  vmovsd xmm0, [rbx + gls.rpfz]
  vmovsd [fc_w + 8], xmm0
  vmovups xmm0, [rbx + gls.rpcol]                 ; the colour, at most 1, or the index
  vbroadcastss xmm1, [f_one]
  vminps xmm0, xmm0, xmm1
  cmp dword [rbx + gls.rgb], 0
  jne .c
  vmovss xmm0, [rbx + gls.rpidx]
.c:
  vmovups [fc_w + 16], xmm0
  vmovups xmm0, [rbx + gls.rptc]
  vmovups [fc_w + 32], xmm0
  call fb_glwin
.move:
  cmp dword [rsi], 0
  jne .done
  mov eax, [rbx + gls.fb]
  or eax, [rbx + gls.sel]
  jz .done
  vmovss xmm0, [rbx + gls.rpfx]
  vaddss xmm0, xmm0, [rsi + 4]
  vmovss [rbx + gls.rpfx], xmm0
  vmovss xmm0, [rbx + gls.rpfy]
  vaddss xmm0, xmm0, [rsi + 8]
  vmovss [rbx + gls.rpfy], xmm0
.done:
  add rsp, 40
  pop rsi
  pop rbx
.out:
  ret

; u.lo B6 (1 word): glPassThrough(token): PASS_THROUGH_TOKEN (1792.0), then the float as given.
; ge.u writes it in any mode; here only in feedback mode (a buffer locked for it)
hgl_glpass:
  test edx, edx
  jz .out
  push rbx
  sub rsp, 32
  mov ebx, [rcx]
  call ogl
  call rec_flush
  mov r8, [gcur]
  cmp dword [r8 + gls.fb], 0
  je .done
  mov edx, 0x44e00000
  call fb_word
  mov edx, ebx
  call fb_word
.done:
  add rsp, 32
  pop rbx
.out:
  ret

; u.lo B7 (1 word): initnames, the stack emptied; u.lo B8 (1 word): loadname, the top name replaced,
; or pushed onto an empty stack; u.lo B9 (1 word): pushname, u.lo BA: popname, both in select mode
; alone, the push not past NAME_MAX, the pop not below 0 (ge.u's IRIS GL handlers sub_FFEB38E0,
; sub_FFEB39A0, sub_FFEB3B18, sub_FFEB3C90).  Each first sends the open record out (its primitives
; tested under the names they were drawn with), then marks a change and steps the sequence number
; (name_step); a push or pop refused steps nothing.  An OpenGL context's are OpenGL's (gln_*: ge.u's
; dispatch table holds the one set or the other by p.hi 13's word, sub_FFEE41E0)
hgl_initnames:
  mov r8, [gcur]
  mov eax, [r8 + gls.glctx]
  or eax, [r8 + gls.ogl]
  jnz gln_init
  sub rsp, 40
  call rec_flush
  add rsp, 40
  mov r8, [gcur]
  mov dword [r8 + gls.ndepth], 0
  jmp name_step
hgl_loadname:
  test edx, edx
  jz .out
  mov r8, [gcur]
  mov eax, [r8 + gls.glctx]
  or eax, [r8 + gls.ogl]
  jnz gln_load
  push rcx
  sub rsp, 32
  call rec_flush
  add rsp, 32
  pop rcx
  mov r8, [gcur]
  mov eax, [rcx]
  mov ecx, [r8 + gls.ndepth]
  test ecx, ecx
  jnz .top
  mov [r8 + gls.names], ax
  mov dword [r8 + gls.ndepth], 1
  jmp name_step
.top:
  mov [r8 + gls.names + rcx*2 - 2], ax
  jmp name_step
.out:
  ret
hgl_pushname:
  test edx, edx
  jz .out
  mov r8, [gcur]
  mov eax, [r8 + gls.glctx]
  or eax, [r8 + gls.ogl]
  jnz gln_push
  cmp dword [r8 + gls.sel], 0
  je .out
  cmp dword [r8 + gls.ndepth], NAME_MAX
  jae .out
  push rcx
  sub rsp, 32
  call rec_flush
  add rsp, 32
  pop rcx
  mov r8, [gcur]
  mov eax, [rcx]
  mov ecx, [r8 + gls.ndepth]
  mov [r8 + gls.names + rcx*2], ax
  inc dword [r8 + gls.ndepth]
  jmp name_step
.out:
  ret
hgl_popname:
  mov r8, [gcur]
  mov eax, [r8 + gls.glctx]
  or eax, [r8 + gls.ogl]
  jnz gln_pop
  cmp dword [r8 + gls.sel], 0
  je .out
  cmp dword [r8 + gls.ndepth], 0
  je .out
  sub rsp, 40
  call rec_flush
  add rsp, 40
  mov r8, [gcur]
  dec dword [r8 + gls.ndepth]
  jmp name_step
.out:
  ret

; name_step(gls r8): a change of the names: the next hit writes a record; the sequence number on
; (seq_step: ge.u's one 32-bit counter, 0xFFF13C34, both APIs', 0 skipped; IRIS GL's records carry
; its low 16 bits, hit_put)
name_step:
  mov dword [r8 + gls.nchg], 1
seq_step:
  mov eax, [nseq]
  inc eax
  jnz .s
  inc eax
.s:
  mov [nseq], eax
  ret

; OpenGL's name stack (32-bit names, GLNAME_MAX of them), as ge.u's handlers keep it, in any mode:
; glInitNames (sub_FFEB3958) sends the last hit record out (gln_flush) and empties the stack;
; glLoadName (sub_FFEB3A88) sends it out and replaces the top name, on an empty stack
; GL_INVALID_OPERATION for 918's and IRIX 6.2's GEs, a push for 5.3's (bt2's, by injection);
; glPushName (sub_FFEB3BE8) GL_STACK_OVERFLOW at GLNAME_MAX, else sends it out and pushes;
; glPopName (sub_FFEB3D38) GL_STACK_UNDERFLOW when empty, else sends it out and pops.  Each that
; sends it out leaves no hit (ge.u's + 0x7524) and steps seq
gln_init:
  sub rsp, 40
  call gln_flush
  add rsp, 40
  mov r8, [gcur]
  mov dword [r8 + gls.ndepth], 0
  ret
gln_load:
  push rbx
  sub rsp, 32
  mov ebx, [rcx]
  call gln_flush
  mov r8, [gcur]
  mov eax, [r8 + gls.ndepth]
  test eax, eax
  jnz .top
  test dword [g_hle_vf], VF_918
  jz .push
  mov ecx, 0x502
  call gl_seterr
  jmp .out
.push:
  mov [r8 + gls.names], ebx
  mov dword [r8 + gls.ndepth], 1
  jmp .out
.top:
  mov [r8 + gls.names + rax*4 - 4], ebx
.out:
  add rsp, 32
  pop rbx
  ret
gln_push:
  push rbx
  sub rsp, 32
  mov ebx, [rcx]
  mov r8, [gcur]
  cmp dword [r8 + gls.ndepth], GLNAME_MAX
  jb .ok
  mov ecx, 0x503
  call gl_seterr
  jmp .out
.ok:
  call gln_flush
  mov r8, [gcur]
  mov eax, [r8 + gls.ndepth]
  mov [r8 + gls.names + rax*4], ebx
  inc dword [r8 + gls.ndepth]
.out:
  add rsp, 32
  pop rbx
  ret
gln_pop:
  sub rsp, 40
  mov r8, [gcur]
  cmp dword [r8 + gls.ndepth], 0
  jne .ok
  mov ecx, 0x504
  call gl_seterr
  jmp .out
.ok:
  call gln_flush
  mov r8, [gcur]
  dec dword [r8 + gls.ndepth]
.out:
  add rsp, 40
  ret

; gln_flush(): ge.u's sub_FFEB3790: the open record tested (rec_flush, fb_rec's select mode), then,
; with a hit since the last record, the hit record by ODMA: seq, the depth, z min and z max
; (z32), the names; no hit left; seq stepped whether or not (se1, se2, se2q: seq 0xA, 0xB, 0xD, 0xF
; ... as the JIT's)
gln_flush:
  push rbx
  push rsi
  sub rsp, 40
  call rec_flush
  mov rbx, [gcur]
  cmp dword [rbx + gls.selhit], 0
  je .step
  mov dword [rbx + gls.selhit], 0
  mov edx, [nseq]
  call fb_word
  mov edx, [rbx + gls.ndepth]
  call fb_word
  vmovss xmm0, [rbx + gls.zmin]
  call z32
  mov edx, eax
  call fb_word
  vmovss xmm0, [rbx + gls.zmax]
  call z32
  mov edx, eax
  call fb_word
  xor esi, esi
.n:
  cmp esi, [rbx + gls.ndepth]
  jae .step
  mov edx, [rbx + gls.names + rsi*4]
  call fb_word
  inc esi
  jmp .n
.step:
  call seq_step
  add rsp, 40
  pop rsi
  pop rbx
  ret

; z32(xmm0 = a window z) -> eax: the GEs' 32-bit depth of a hit, ge.u's ftrunc of the double z x
; (2^32 - 1), its low 32 bits (vcvttsd2si: what venice JIT does; no clamp: 1.0 is 0xFFFFFFFF, past
; it the low bits of the truncation).  0.65 is 0xA66665FF (se1's)
z32:
  vcvtss2sd xmm0, xmm0, xmm0
  vmulsd xmm0, xmm0, [d_z32]
  vcvttsd2si rax, xmm0
  ret

; gl_seterr(ecx = a GL error): kept for glGetError if none is
gl_seterr:
  mov r8, [gcur]
  cmp dword [r8 + gls.glerr], 0
  jne .out
  mov [r8 + gls.glerr], ecx
.out:
  ret

; fb_word(edx): one ODMA word (gfx/hle.asm mpgw: MPG-side 0x60, into the buffer the kernel locked).
; Keeps rbx, rsi, rdi, r12-r15; clobbers xmm0-xmm5
fb_word:
  mov ecx, 0x60
  xor r8d, r8d
  jmp mpgw

; hgl_flush(): for gfx/hle.asm's ODMA commands (p.hi 11, 12, u.hi 08, 09): in feedback or select
; mode the open record's words go out first
hgl_flush:
  mov rax, [gcur]
  test rax, rax
  jz .out
  mov ecx, [rax + gls.fb]
  or ecx, [rax + gls.sel]
  jnz rec_flush
.out:
  ret

; pick_rec(): rec_flush in IRIS GL's select mode: the open record's primitives (3 vertices each for
; triangles and RK_EDGES, 2 for lines, 1 for points and RK_VERTS) through the record's matrix (P x
; V, as rec_flush makes it, or the identity for a record in clip coordinates) into clip
; coordinates, in doubles, each clipped to the pick volume -k w <= x, y <= k w, -w <= z <= w
; (pk_clip; k 1.000375 as GE_PICK sets it); the first that leaves anything writes the hit
; (hit_put).  With no change of the names since the last hit there is nothing to write, and
; nothing is tested
pick_rec:
  push rbx
  push rsi
  push rdi
  push r12
  push r13
  sub rsp, 32
  mov rbx, [gcur]
  cmp dword [rbx + gls.nchg], 0
  je .out
  call cur_mvp
  lea rax, [mvp]
  cmp dword [rec_clip], 0
  je .m
  lea rax, [ident]
.m:
  vcvtps2pd ymm0, [rax]                           ; (the matrix in doubles)
  vcvtps2pd ymm1, [rax + 16]
  vcvtps2pd ymm2, [rax + 32]
  vcvtps2pd ymm3, [rax + 48]
  vmovupd [pk_m], ymm0
  vmovupd [pk_m + 32], ymm1
  vmovupd [pk_m + 64], ymm2
  vmovupd [pk_m + 96], ymm3
  mov eax, [rec_prim]                             ; r12d: a primitive's vertices
  mov r12d, 3
  cmp eax, 1
  jne .np1
  mov r12d, 2
.np1:
  cmp eax, 2
  je .pt
  cmp eax, RK_VERTS
  jne .np
.pt:
  mov r12d, 1
.np:
  xor r13d, r13d                                  ; r13d: its first vertex
.prim:
  lea eax, [r13 + r12]
  cmp eax, [rec_n]
  ja .out
  xor edi, edi
.v:
  lea eax, [r13 + rdi]                            ; vertex edi into pk_a
  imul eax, eax, VWORDS * 4
  mov r8, [grec_ptr]
  lea r8, [r8 + REC_VW * 4]
  add r8, rax
  mov eax, edi
  shl eax, 5
  lea r9, [pk_a]
  add r9, rax
  call pk_xform
  inc edi
  cmp edi, r12d
  jb .v
  mov ecx, r12d
  call pk_clip
  test eax, eax
  jnz .hit
  add r13d, r12d
  jmp .prim
.hit:
  vzeroupper
  call hit_put
.out:
  vzeroupper
  add rsp, 32
  pop r13
  pop r12
  pop rdi
  pop rsi
  pop rbx
  ret

; pk_xform(r8 = a vertex's x y z w floats, r9 = its 4 doubles out): pk_m (column-major) times it
pk_xform:
  vcvtps2pd ymm0, [r8]
  vpermpd ymm1, ymm0, 0x00
  vmulpd ymm2, ymm1, [pk_m]
  vpermpd ymm1, ymm0, 0x55
  vmulpd ymm3, ymm1, [pk_m + 32]
  vaddpd ymm2, ymm2, ymm3
  vpermpd ymm1, ymm0, 0xaa
  vmulpd ymm3, ymm1, [pk_m + 64]
  vaddpd ymm2, ymm2, ymm3
  vpermpd ymm1, ymm0, 0xff
  vmulpd ymm3, ymm1, [pk_m + 96]
  vaddpd ymm2, ymm2, ymm3
  vmovupd [r9], ymm2
  ret

; pk_clip(ecx = n) -> eax: the vertices left of pk_a's polygon of n (1 a point, 2 a segment taken as
; its two edges) after the planes k w - x, k w + x, k w - y, k w + y, w - z, w + z >= 0 in turn
; (Sutherland-Hodgman: a vertex kept when its distance is >= 0, a crossing edge's point at t = dc /
; (dc - dn); a NaN distance out).  0: the primitive misses the volume.  Clobbers rax, rcx, rdx, r8,
; r9, ymm0-ymm7
pk_clip:
  push rbx
  push rsi
  push rdi
  push r12
  push r13
  push r14
  lea rsi, [pk_a]
  lea rdi, [pk_b]
  mov r12d, ecx                                   ; r12d: the polygon's vertices
  xor r13d, r13d                                  ; r13d: the plane
.plane:
  cmp r13d, 6
  jae .done
  test r12d, r12d
  jz .done
  xor r14d, r14d                                  ; r14d: the vertices out
  xor ebx, ebx                                    ; ebx: the edge's first vertex
.edge:
  cmp ebx, r12d
  jae .next_plane
  mov eax, ebx                                    ; r8: this vertex, r9: the next
  shl eax, 5
  lea r8, [rsi + rax]
  lea eax, [rbx + 1]
  cmp eax, r12d
  jb .nx
  xor eax, eax
.nx:
  shl eax, 5
  lea r9, [rsi + rax]
  mov eax, r13d                                   ; the distances: (k) w -/+ the plane's coordinate
  shr eax, 1
  vmovsd xmm0, [r8 + 24]
  vmovsd xmm1, [r8 + rax*8]
  vmovsd xmm2, [r9 + 24]
  vmovsd xmm3, [r9 + rax*8]
  cmp r13d, 4
  jae .kz
  vmulsd xmm0, xmm0, [d_pick]
  vmulsd xmm2, xmm2, [d_pick]
.kz:
  test r13d, 1
  jnz .plus
  vsubsd xmm0, xmm0, xmm1
  vsubsd xmm2, xmm2, xmm3
  jmp .dist
.plus:
  vaddsd xmm0, xmm0, xmm1
  vaddsd xmm2, xmm2, xmm3
.dist:
  vxorpd xmm4, xmm4, xmm4
  vucomisd xmm0, xmm4
  jb .out_cur                                     ; (dc < 0, or NaN)
  mov eax, r14d                                   ; in: kept
  shl eax, 5
  vmovupd ymm5, [r8]
  vmovupd [rdi + rax], ymm5
  inc r14d
  vucomisd xmm2, xmm4
  jae .next_edge                                  ; (both in)
  jmp .cross
.out_cur:
  vucomisd xmm2, xmm4
  jb .next_edge                                   ; (both out)
.cross:
  vsubsd xmm5, xmm0, xmm2                         ; t = dc / (dc - dn); this + t (next - this)
  vdivsd xmm5, xmm0, xmm5
  vbroadcastsd ymm5, xmm5
  vmovupd ymm6, [r9]
  vmovupd ymm7, [r8]
  vsubpd ymm6, ymm6, ymm7
  vmulpd ymm6, ymm6, ymm5
  vaddpd ymm6, ymm6, ymm7
  mov eax, r14d
  shl eax, 5
  vmovupd [rdi + rax], ymm6
  inc r14d
.next_edge:
  inc ebx
  jmp .edge
.next_plane:
  mov r12d, r14d
  xchg rsi, rdi
  inc r13d
  jmp .plane
.done:
  mov eax, r12d
  pop r14
  pop r13
  pop r12
  pop rdi
  pop rsi
  pop rbx
  ret

; hit_put(): an IRIS GL hit record by ODMA: depth << 16 | seq's low 16 bits, then the names two a
; word, the first in the high half, the last padded with 0; the change marked written
hit_put:
  push rbx
  push rsi
  sub rsp, 40
  mov rbx, [gcur]
  mov dword [rbx + gls.nchg], 0
  mov edx, [rbx + gls.ndepth]
  shl edx, 16
  movzx eax, word [nseq]
  or edx, eax
  mov ecx, 0x60
  xor r8d, r8d
  call mpgw
  xor esi, esi
.n:
  cmp esi, [rbx + gls.ndepth]
  jae .out
  movzx edx, word [rbx + gls.names + rsi*2]
  shl edx, 16
  lea eax, [rsi + 1]
  cmp eax, [rbx + gls.ndepth]
  jae .w
  movzx eax, word [rbx + gls.names + rsi*2 + 2]
  or edx, eax
.w:
  mov ecx, 0x60
  xor r8d, r8d
  call mpgw
  add esi, 2
  jmp .n
.out:
  add rsp, 40
  pop rsi
  pop rbx
  ret

; fb_rec(): rec_flush in feedback mode (both APIs) and OpenGL's select mode: the open record's
; primitives (3 vertices each for triangles, RK_EDGES and RK_VERTS, 2 for lines, 1 for points)
; through the record's matrix (fb_mat: P x V as rec_flush makes it, the identity for a record in
; clip coordinates) into clip coordinates (fb_xform), then each as its kind (fb_point, fb_line,
; fb_tri), in the order the record holds them: the order the GEs write them in (fb2's, by
; injection: a quad (v3, v0, v1) then (v1, v2, v3), a strip's second triangle (v2, v1, v3), a fan
; and a polygon of 5 from v0: vertex, hgl_end).  Characters write nothing (a GUESS: not injected)
fb_rec:
  push rbx
  push rsi
  push rdi
  push r12
  push r13
  push r14
  sub rsp, 40
  mov rbx, [gcur]
  cmp dword [rec_glyph], 0
  jne .out
  call cur_mvp
  lea rax, [mvp]
  cmp dword [rec_clip], 0
  je .m
  lea rax, [ident]
.m:
  COPYD fb_mat, rax, 16
  lea rax, [fc_pl1]                               ; the clip planes: select mode's x and y wider
  cmp dword [rbx + gls.sel], 0
  je .pl
  lea rax, [fc_pl2]
.pl:
  mov [fc_pl], rax
  mov r14d, [rec_prim]                            ; r12d: a primitive's vertices
  mov r12d, 3
  cmp r14d, 1
  jne .np1
  mov r12d, 2
.np1:
  cmp r14d, 2
  jne .np2
  mov r12d, 1
.np2:
  xor r13d, r13d                                  ; r13d: its first vertex
.prim:
  lea eax, [r13 + r12]
  cmp eax, [rec_n]
  ja .out
  xor edi, edi
.v:
  lea eax, [r13 + rdi]                            ; vertex edi into fc_t
  imul eax, eax, VWORDS * 4
  mov r8, [grec_ptr]
  lea r8, [r8 + REC_VW * 4]
  add r8, rax
  mov eax, edi
  shl eax, 6
  lea r9, [fc_t]
  add r9, rax
  call fb_xform
  inc edi
  cmp edi, r12d
  jb .v
  cmp r12d, 2
  jb .point
  je .line
  imul eax, r13d, VWORDS * 4                      ; (the triangle's hidden edges: emask's, in its
  mov r8, [grec_ptr]                              ; first vertex's word 11)
  lea r8, [r8 + REC_VW * 4 + 11 * 4]
  vcvttss2si edx, [r8 + rax]
  shr edx, 1
  mov ecx, r14d
  call fb_tri
  jmp .next
.point:
  call fb_point
  jmp .next
.line:
  call fb_line
.next:
  add r13d, r12d
  jmp .prim
.out:
  add rsp, 40
  pop r14
  pop r13
  pop r12
  pop rdi
  pop rsi
  pop rbx
  ret

; fb_xform(r8 = a record vertex, r9 = its clip vertex out: x y z w, R G B A, S T R Q, 0): fb_mat
; times its position; its colour, OpenGL's at most 1 (fb2: 2.0 fed back as 1, -1.0 as -1), IRIS
; GL's x 4095 (rec8's), an index as it is (index, 0, 0, 0); its texture coordinate as vertex put it
; (in feedback mode s, t, r, q unscaled).  Clobbers rax, xmm0, xmm1
fb_xform:
  MV 4, xmm0, xmm1, r8, fb_mat
  vmovups [r9], xmm0
  vmovups xmm0, [r8 + 16]
  mov rax, [gcur]
  cmp dword [rax + gls.rgb], 0
  je .c
  cmp dword [rax + gls.fb], FB_IRIS
  je .iris
  vbroadcastss xmm1, [f_one]
  vminps xmm0, xmm0, xmm1
  jmp .c
.iris:
  vbroadcastss xmm1, [f_4095]
  vmulps xmm0, xmm0, xmm1
.c:
  vmovups [r9 + 16], xmm0
  vmovups xmm0, [r8 + 48]
  vmovups [r9 + 32], xmm0
  vxorps xmm0, xmm0, xmm0
  vmovups [r9 + 48], xmm0
  ret

; fb_point(): fc_t's point, when inside every plane (fb2: a point at x 2 writes nothing)
fb_point:
  sub rsp, 40
  lea r8, [fc_t]
  call fb_inside
  test eax, eax
  jz .out
  mov ecx, 1
  lea r8, [fc_t]
  call fb_out
.out:
  add rsp, 40
  ret

; fb_line(): fc_t's segment, clipped (fb_clipseg)
fb_line:
  push rsi
  push rdi
  sub rsp, 40
  lea rsi, [fc_t]
  lea rdi, [fc_e]
  mov ecx, 32
  rep movsd
  call fb_clipseg
  test eax, eax
  jz .out
  mov ecx, 2
  lea r8, [fc_e]
  lea r9, [fc_e + 64]
  call fb_out
.out:
  add rsp, 40
  pop rdi
  pop rsi
  ret

; fb_tri(ecx = the record's kind, edx = the triangle's hidden edges): fc_t's triangle.  Filled
; (kind 0): clipped (fb_clip), the polygon left as a fan from its first vertex, each triangle
; culled or written (fb2: one vertex past x = 1 gives two triangles from the clipped polygon's first
; vertex).  Polygon mode LINE (RK_EDGES): culled by the clipped polygon's area, then each edge not
; hidden, e0, e1, e2, as a segment clipped (GUESS where the triangle is clipped: ge.u's clipper
; marks the edges it makes along a plane, not followed); POINT (RK_VERTS): each vertex inside
fb_tri:
  push rbx
  push rsi
  push rdi
  push r12
  push r13
  sub rsp, 48
  mov r12d, ecx
  mov r13d, edx
  lea rsi, [fc_t]
  lea rdi, [fc_a]
  mov ecx, 48
  rep movsd
  mov ecx, 3
  call fb_clip
  test eax, eax
  jz .out
  mov ebx, eax                                    ; ebx: the clipped polygon's vertices
  cmp dword [rec_pmb], 0                          ; glPolygonMode's faces apart (pm_draw): a back
  je .one                                         ; face's triangle by the back face's mode, the
  cmp r12d, 1                                     ; facing from the clipped polygon's area (GUESS:
  je .one                                         ; GL's rule, the GEs' feedback of it not
  cmp r12d, 2                                     ; injected)
  je .one
  cmp r12d, RK_VERTS
  ja .one
  mov dword [rsp + 32], 0
  mov esi, 1
.parea:
  lea eax, [rsi + 1]
  cmp eax, ebx
  jae .psum
  lea r8, [fc_a]
  mov eax, esi
  shl eax, 6
  lea r9, [r8 + rax]
  lea r10, [r9 + 64]
  call fb_area
  vaddss xmm0, xmm0, [rsp + 32]
  vmovss [rsp + 32], xmm0
  inc esi
  jmp .parea
.psum:
  vxorps xmm1, xmm1, xmm1
  xor eax, eax
  vcomiss xmm1, [rsp + 32]
  setb al                                         ; (counter-clockwise, raster y up)
  mov rcx, [gcur]
  xor eax, [rcx + gls.glff]                       ; (GL's front face: glFrontFace)
  jnz .one
  mov r12d, [rec_pmb]
  dec r12d
.one:
  test r12d, r12d
  jnz .modes
  mov esi, 1                                      ; filled: (0, i, i + 1)
.fan:
  lea eax, [rsi + 1]
  cmp eax, ebx
  jae .out
  lea r8, [fc_a]
  mov eax, esi
  shl eax, 6
  lea r9, [r8 + rax]
  lea r10, [r9 + 64]
  call fb_cull
  test eax, eax
  jnz .fnext
  lea r8, [fc_a]
  mov eax, esi
  shl eax, 6
  lea r9, [r8 + rax]
  lea r10, [r9 + 64]
  mov ecx, 3
  call fb_out
.fnext:
  inc esi
  jmp .fan
.modes:
  mov rax, [gcur]                                 ; culled as one polygon: its fan's areas summed
  test dword [rax + gls.cull], F_CULLBACK | F_CULLFRONT
  jz .kept
  mov dword [rsp + 32], 0
  mov esi, 1
.area:
  lea eax, [rsi + 1]
  cmp eax, ebx
  jae .asum
  lea r8, [fc_a]
  mov eax, esi
  shl eax, 6
  lea r9, [r8 + rax]
  lea r10, [r9 + 64]
  call fb_area
  vaddss xmm0, xmm0, [rsp + 32]
  vmovss [rsp + 32], xmm0
  inc esi
  jmp .area
.asum:
  vmovss xmm0, [rsp + 32]
  call fb_cullby
  test eax, eax
  jnz .out
.kept:
  xor esi, esi                                    ; esi: the edge, or the vertex
  cmp r12d, RK_VERTS
  je .vert
.edge:
  bt r13d, esi
  jc .enext
  lea r8, [fc_t]                                  ; (vertex e, then e + 1, into fc_e)
  mov eax, esi
  shl eax, 6
  add r8, rax
  lea eax, [rsi + 1]
  cmp eax, 3
  jb .e1
  xor eax, eax
.e1:
  lea r9, [fc_t]
  shl eax, 6
  add r9, rax
  lea r10, [fc_e]
  xor eax, eax
.ecopy:
  vmovups xmm0, [r8 + rax]
  vmovups [r10 + rax], xmm0
  vmovups xmm0, [r9 + rax]
  vmovups [r10 + rax + 64], xmm0
  add eax, 16
  cmp eax, 64
  jb .ecopy
  call fb_clipseg
  test eax, eax
  jz .enext
  mov ecx, 2
  lea r8, [fc_e]
  lea r9, [fc_e + 64]
  call fb_out
.enext:
  inc esi
  cmp esi, 3
  jb .edge
  jmp .out
.vert:
  lea r8, [fc_t]
  mov eax, esi
  shl eax, 6
  add r8, rax
  mov rdi, r8
  call fb_inside
  test eax, eax
  jz .vnext
  mov ecx, 1
  mov r8, rdi
  call fb_out
.vnext:
  inc esi
  cmp esi, 3
  jb .vert
.out:
  add rsp, 48
  pop r13
  pop r12
  pop rdi
  pop rsi
  pop rbx
  ret

; fb_inside(r8 = a clip vertex) -> eax: 1 when no plane's distance has its sign bit set
fb_inside:
  vmovups xmm0, [r8]
  mov rax, [fc_pl]
  xor ecx, ecx
.p:
  vdpps xmm1, xmm0, [rax + rcx], 0xf1
  vmovd edx, xmm1
  test edx, edx
  js .no
  add ecx, 16
  cmp ecx, 96
  jb .p
  mov eax, 1
  ret
.no:
  xor eax, eax
  ret

; fb_clip(ecx = n) -> eax: fc_a's polygon of n clip vertices clipped as ge.u's sub_FFE8C858 clips
; one: near (w + z), far (w - z), then x and y (k w -/+ x, k w -/+ y: [fc_pl]), each plane by
; sub_FFE8BEA0: a vertex out when its distance's sign bit is set (-0 too), Sutherland-Hodgman's
; order, a crossing edge's new vertex fb_interp(the one out, the one in).  The result in fc_a (six
; planes: fc_a, fc_b and back each pair); 0: nothing left
fb_clip:
  push rbx
  push rsi
  push rdi
  push r12
  push r13
  push r14
  sub rsp, 40
  lea rsi, [fc_a]
  lea rdi, [fc_b]
  mov r12d, ecx                                   ; r12d: the polygon's vertices
  xor r13d, r13d                                  ; r13d: the plane's offset (16 bytes each)
.plane:
  test r12d, r12d
  jz .done
  cmp r13d, 96
  jae .done
  xor r14d, r14d                                  ; r14d: the vertices out
  xor ebx, ebx                                    ; ebx: the edge's first vertex
.edge:
  cmp ebx, r12d
  jae .pnext
  mov eax, ebx                                    ; r8: this vertex, r9: the next
  shl eax, 6
  lea r8, [rsi + rax]
  lea eax, [rbx + 1]
  cmp eax, r12d
  jb .nx
  xor eax, eax
.nx:
  shl eax, 6
  lea r9, [rsi + rax]
  mov rax, [fc_pl]
  vmovups xmm2, [rax + r13]
  vmovups xmm0, [r8]
  vdpps xmm0, xmm0, xmm2, 0xf1                    ; this one's distance
  vmovups xmm1, [r9]
  vdpps xmm1, xmm1, xmm2, 0xf1                    ; the next one's
  vmovd eax, xmm0
  vmovd edx, xmm1
  test eax, eax
  js .cout
  mov ecx, r14d                                   ; this one in: kept
  shl ecx, 6
  add rcx, rdi
  COPYV rcx, r8, 4
  inc r14d
  test edx, edx
  jns .enext                                      ; (both in)
  vmovaps xmm3, xmm0                              ; (the next one out: it is fb_interp's first)
  vmovaps xmm0, xmm1
  vmovaps xmm1, xmm3
  xchg r8, r9
  jmp .cross
.cout:
  test edx, edx
  js .enext                                       ; (both out)
.cross:
  mov r10d, r14d
  shl r10d, 6
  add r10, rdi
  call fb_interp
  inc r14d
.enext:
  inc ebx
  jmp .edge
.pnext:
  mov r12d, r14d
  xchg rsi, rdi
  add r13d, 16
  jmp .plane
.done:
  mov eax, r12d
  add rsp, 40
  pop r14
  pop r13
  pop r12
  pop rdi
  pop rsi
  pop rbx
  ret

; fb_clipseg() -> eax: fc_e's segment (two clip vertices) clipped by the same planes in the same
; order: both out, nothing (0); one out, it is replaced by fb_interp(it, the other) (GUESS: the
; polygon clipper's arithmetic; ge.u's line clipper not read)
fb_clipseg:
  push rbx
  sub rsp, 32
  xor ebx, ebx                                    ; ebx: the plane's offset
.p:
  mov rax, [fc_pl]
  vmovups xmm2, [rax + rbx]
  lea r8, [fc_e]
  vmovups xmm0, [r8]
  vdpps xmm0, xmm0, xmm2, 0xf1
  vmovups xmm1, [r8 + 64]
  vdpps xmm1, xmm1, xmm2, 0xf1
  vmovd eax, xmm0
  vmovd edx, xmm1
  mov ecx, eax
  and ecx, edx
  js .gone
  mov ecx, eax
  or ecx, edx
  jns .pnext
  lea r9, [r8 + 64]
  test eax, eax
  js .o0
  vmovaps xmm3, xmm0                              ; the second one out: (it, the first)
  vmovaps xmm0, xmm1
  vmovaps xmm1, xmm3
  xchg r8, r9
.o0:
  mov r10, r8                                     ; (the one out replaced)
  call fb_interp
.pnext:
  add ebx, 16
  cmp ebx, 96
  jb .p
  mov eax, 1
  jmp .out
.gone:
  xor eax, eax
.out:
  add rsp, 32
  pop rbx
  ret

; fb_interp(r8 = the vertex out, r9 = the vertex in, xmm0 = its distance, xmm1 = the one in's, r10
; = where the new vertex goes, which may be r8): ge.u's FFE645D8 / FFE64760, each word (out d_in -
; in d_out) rcp_nr(d_in - d_out), in singles; word 12 on 0.  Clobbers xmm0-xmm5
fb_interp:
  vmovaps xmm5, xmm0
  vsubss xmm0, xmm1, xmm0
  call rcp_nr                                     ; (keeps xmm1, xmm5)
  vbroadcastss xmm3, xmm0                         ; R
  vbroadcastss xmm1, xmm1                         ; d_in
  vbroadcastss xmm5, xmm5                         ; d_out
  vmulps xmm0, xmm1, [r8]
  vmulps xmm2, xmm5, [r9]
  vsubps xmm0, xmm0, xmm2
  vmulps xmm0, xmm0, xmm3
  vmulps xmm2, xmm1, [r8 + 16]
  vmulps xmm4, xmm5, [r9 + 16]
  vsubps xmm2, xmm2, xmm4
  vmulps xmm2, xmm2, xmm3
  vmulps xmm4, xmm1, [r8 + 32]
  vmulps xmm1, xmm5, [r9 + 32]
  vsubps xmm4, xmm4, xmm1
  vmulps xmm4, xmm4, xmm3
  vmovups [r10], xmm0
  vmovups [r10 + 16], xmm2
  vmovups [r10 + 32], xmm4
  vxorps xmm0, xmm0, xmm0
  vmovups [r10 + 48], xmm0
  ret

; rcp_nr(xmm0 = a) -> xmm0: 1 / a as the GEs make it: frcp (venice JIT's: 1 / a in double, then
; single), then two Newton steps in singles, r1 = r0 (2 - a r0), r2 = (2 - a r1) r1 (ge.u's
; sub_FFE90C08, its clipper's interpolation).  Keeps xmm1, xmm5; clobbers xmm2-xmm4
rcp_nr:
  vcvtss2sd xmm2, xmm0, xmm0
  vmovsd xmm3, [d_one]
  vdivsd xmm2, xmm3, xmm2
  vcvtsd2ss xmm2, xmm2, xmm2                      ; r0
  vmovss xmm4, [f_two]
  vmulss xmm3, xmm0, xmm2
  vsubss xmm3, xmm4, xmm3
  vmulss xmm2, xmm2, xmm3                         ; r1
  vmulss xmm3, xmm0, xmm2
  vsubss xmm3, xmm4, xmm3
  vmulss xmm0, xmm3, xmm2                         ; r2
  ret

; fb_area(r8, r9, r10 = clip vertices) -> xmm0: the triangle's area (twice it) in normalised device
; coordinates, its sign the window's (times the viewport's width and height's): > 0 counter-
; clockwise with y up, front-facing as gl.vert's rule has it.  Clobbers rax, ecx, edx, xmm0-xmm3
fb_area:
  vmovups xmm0, [r8]
  vshufps xmm3, xmm0, xmm0, 0xff
  vdivps xmm0, xmm0, xmm3
  vmovups xmm1, [r9]
  vshufps xmm3, xmm1, xmm1, 0xff
  vdivps xmm1, xmm1, xmm3
  vmovups xmm2, [r10]
  vshufps xmm3, xmm2, xmm2, 0xff
  vdivps xmm2, xmm2, xmm3
  vsubps xmm1, xmm1, xmm0                         ; (dx1, dy1)
  vsubps xmm2, xmm2, xmm0                         ; (dx2, dy2)
  vshufps xmm2, xmm2, xmm2, 0x01                  ; (dy2, dx2)
  vmulps xmm1, xmm1, xmm2                         ; (dx1 dy2, dy1 dx2)
  vshufps xmm2, xmm1, xmm1, 0x01
  vsubss xmm0, xmm1, xmm2
  mov rax, [gcur]
  vmovss xmm1, [rax + gls.vp + 8]
  vmulss xmm1, xmm1, [rax + gls.vp + 12]
  vmovd edx, xmm1
  and edx, 0x80000000
  vmovd ecx, xmm0
  xor ecx, edx
  vmovd xmm0, ecx
  ret

; fb_cull(r8, r9, r10 = a triangle's clip vertices) -> eax: 1 when the cull mode drops it (fb2: a
; clockwise triangle under glCullFace(BACK) writes nothing); fb_cullby(xmm0 = an area) the same
; for an area: front when > 0 (a zero area back: a GUESS, gl.vert's rule)
fb_cull:
  mov rax, [gcur]
  test dword [rax + gls.cull], F_CULLBACK | F_CULLFRONT
  jz .keep
  call fb_area
  jmp fb_cullby
.keep:
  xor eax, eax
  ret
fb_cullby:
  mov rax, [gcur]
  mov ecx, [rax + gls.cull]
  vxorps xmm1, xmm1, xmm1
  xor eax, eax
  vcomiss xmm0, xmm1
  ja .front
  test ecx, F_CULLBACK
  setnz al
  ret
.front:
  test ecx, F_CULLFRONT
  setnz al
  ret

; fb_out(ecx = n: 1 point, 2 line, 3 triangle; r8, r9, r10 = its clip vertices): in select mode
; each vertex's z into the hit (fb_ztrack); in OpenGL's feedback mode POINT_TOKEN, LINE_TOKEN or
; POLYGON_TOKEN and 3.0, then each vertex (fb_glvtx); in IRIS GL's the type and count (fb_irtok),
; then each vertex (fb_irisvtx)
fb_out:
  push rbx
  push rsi
  push rdi
  push r12
  push r13
  sub rsp, 32
  mov r12d, ecx
  mov rsi, r8
  mov rdi, r9
  mov r13, r10
  mov rbx, [gcur]
  cmp dword [rbx + gls.sel], 0
  je .fb
  mov rcx, rsi
  call fb_ztrack
  cmp r12d, 2
  jb .out
  mov rcx, rdi
  call fb_ztrack
  cmp r12d, 3
  jb .out
  mov rcx, r13
  call fb_ztrack
  jmp .out
.fb:
  cmp dword [rbx + gls.fb], FB_GL
  jne .iris
  lea rax, [fb_gltok]
  mov edx, [rax + r12*4 - 4]
  call fb_word
  cmp r12d, 3
  jne .gv
  mov edx, 0x40400000                             ; (3.0: the polygon's vertices)
  call fb_word
.gv:
  mov rcx, rsi
  call fb_glvtx
  cmp r12d, 2
  jb .out
  mov rcx, rdi
  call fb_glvtx
  cmp r12d, 3
  jb .out
  mov rcx, r13
  call fb_glvtx
  jmp .out
.iris:
  lea rax, [fb_irtok]
  mov edx, [rax + r12*8 - 8]
  call fb_word
  lea rax, [fb_irtok]
  mov edx, [rax + r12*8 - 4]
  call fb_word
  mov rcx, rsi
  call fb_irisvtx
  cmp r12d, 2
  jb .out
  mov rcx, rdi
  call fb_irisvtx
  cmp r12d, 3
  jb .out
  mov rcx, r13
  call fb_irisvtx
.out:
  add rsp, 32
  pop r13
  pop r12
  pop rdi
  pop rsi
  pop rbx
  ret

; fb_glz(rcx = a clip vertex) -> xmm0: its window z as ge.u's sub_FFE90C08 makes it, z 0.5 rw + 0.5
; in singles (no depth range: fb2's point at z 0 under glDepthRange(0.25, 0.75) gave 0.5), xmm1: rw,
; 1 / w (rcp_nr).  Keeps rcx; clobbers xmm2-xmm4
fb_glz:
  vmovss xmm0, [rcx + 12]
  call rcp_nr
  vmovaps xmm1, xmm0
  vmovss xmm0, [rcx + 8]
  vmulss xmm0, xmm0, [f_half]
  vmulss xmm0, xmm0, xmm1
  vaddss xmm0, xmm0, [f_half]
  ret

; fb_ztrack(rcx = a clip vertex): its window z into the hit: the first sets both ends (and makes a
; hit), then ge.u's sub_FFEB3F00: z min replaced when !(z min <= z), else z max when !(z <= z max)
; (pfle: unordered compares as not <=)
fb_ztrack:
  sub rsp, 40
  call fb_glz
  add rsp, 40
  mov rax, [gcur]
  cmp dword [rax + gls.selhit], 0
  jne .cmp
  mov dword [rax + gls.selhit], 1
  vmovss [rax + gls.zmin], xmm0
  vmovss [rax + gls.zmax], xmm0
  ret
.cmp:
  vucomiss xmm0, [rax + gls.zmin]
  jb .min                                         ; (z < z min, or unordered)
  vucomiss xmm0, [rax + gls.zmax]
  jp .max
  jbe .out
.max:
  vmovss [rax + gls.zmax], xmm0
  ret
.min:
  vmovss [rax + gls.zmin], xmm0
.out:
  ret

; fb_glvtx(rcx = a clip vertex): OpenGL's feedback vertex (fb2's, by injection): x and y in the
; window's coordinates (the viewport's, not the screen's) on the 1/16 grid, floor(16 v) / 16; z as
; fb_glz; w the GEs' 1 / rw; the colour; the texture coordinate (venice JIT writes stale words
; there, texturing on or off: not matched); then the words the type asks for (fb_glwin)
fb_glvtx:
  push rbx
  sub rsp, 48
  mov rbx, rcx
  call fb_glz
  vmovss [fc_w + 8], xmm0
  vmovss [rsp + 32], xmm1
  vmovaps xmm0, xmm1
  call rcp_nr
  vmovss [fc_w + 12], xmm0
  mov rax, [gcur]
  vbroadcastss xmm1, [rsp + 32]
  vmovsd xmm0, [rbx]                              ; ((x, y) rw + 1) (vw, vh) / 2 + (vx, vy)
  vmulps xmm0, xmm0, xmm1
  vbroadcastss xmm2, [f_one]
  vaddps xmm0, xmm0, xmm2
  vmovsd xmm2, [rax + gls.vp + 8]
  vmulps xmm0, xmm0, xmm2
  vbroadcastss xmm2, [f_half]
  vmulps xmm0, xmm0, xmm2
  vmovsd xmm2, [rax + gls.vp]
  vaddps xmm0, xmm0, xmm2
  vmulps xmm0, xmm0, [f4_16]
  vroundps xmm0, xmm0, 9                          ; (floor)
  vmulps xmm0, xmm0, [f4_inv16]
  vmovsd [fc_w], xmm0
  vmovups xmm0, [rbx + 16]
  vmovups [fc_w + 16], xmm0
  vmovups xmm0, [rbx + 32]
  vmovups [fc_w + 32], xmm0
  call fb_glwin
  add rsp, 48
  pop rbx
  ret

; fb_glwin(): fc_w's vertex as OpenGL's feedback words, as the type has them (gls.fbtype): x, y;
; 0x40 z; 0x80 w; 0x100 the colour's first word; 0x200 the other three; 0x400 the texture
; coordinate's four
fb_glwin:
  push rbx
  push rsi
  push rdi
  sub rsp, 32
  mov rax, [gcur]
  mov ebx, [rax + gls.fbtype]
  mov edx, [fc_w]
  call fb_word
  mov edx, [fc_w + 4]
  call fb_word
  test ebx, 0x40
  jz .nz
  mov edx, [fc_w + 8]
  call fb_word
.nz:
  test ebx, 0x80
  jz .nw
  mov edx, [fc_w + 12]
  call fb_word
.nw:
  test ebx, 0x100
  jz .nc
  mov edx, [fc_w + 16]
  call fb_word
.nc:
  test ebx, 0x200
  jz .nrgb
  mov edx, [fc_w + 20]
  call fb_word
  mov edx, [fc_w + 24]
  call fb_word
  mov edx, [fc_w + 28]
  call fb_word
.nrgb:
  test ebx, 0x400
  jz .out
  xor esi, esi
.t:
  lea rax, [fc_w + 32]
  mov edx, [rax + rsi*4]
  call fb_word
  inc esi
  cmp esi, 4
  jb .t
.out:
  add rsp, 32
  pop rdi
  pop rsi
  pop rbx
  ret

; fb_irisvtx(rcx = a clip vertex): IRIS GL's feedback vertex, 11 words as ge.u's sub_FFEB3FD8
; writes them: x and y the screen's (the window's origin added: rec10's at 100, 10), on the 1/16
; grid as the GEs snap a vertex, ceil(16 v) - 1/2 over 16, less 0.46875 (rec8's, by injection;
; under subpixel(FALSE) the pixel centre's, ceil(v) - 1/2, a GUESS); z the depth's mapping (zw5,
; zw6) of z rw in doubles, as a float; R G B A x 4095 (fb_xform); s t r q, 0 with texturing off
fb_irisvtx:
  push rbx
  sub rsp, 48
  mov rbx, rcx
  vmovss xmm0, [rbx + 12]
  call rcp_nr
  vmovss [rsp + 32], xmm0
  mov rax, [gcur]
  vbroadcastss xmm1, xmm0
  vmovsd xmm0, [rbx]                              ; ((x, y) rw + 1) (vw, vh) / 2 + (vx, vy), plus
                                                  ; the window's origin (wx, wy)
  vmulps xmm0, xmm0, xmm1
  vbroadcastss xmm2, [f_one]
  vaddps xmm0, xmm0, xmm2
  vmovsd xmm2, [rax + gls.vp + 8]
  vmulps xmm0, xmm0, xmm2
  vbroadcastss xmm2, [f_half]
  vmulps xmm0, xmm0, xmm2
  vmovsd xmm2, [rax + gls.vp]
  vaddps xmm0, xmm0, xmm2
  vcvtsi2ss xmm2, xmm2, dword [rax + gls.wx]
  vcvtsi2ss xmm3, xmm3, dword [rax + gls.wy]
  vinsertps xmm2, xmm2, xmm3, 0x10
  vaddps xmm0, xmm0, xmm2
  vbroadcastss xmm2, [f_half]
  cmp dword [rax + gls.snap], 0
  je .centre
  vmulps xmm0, xmm0, [f4_16]
  vroundps xmm0, xmm0, 10                         ; (ceil)
  vsubps xmm0, xmm0, xmm2
  vmulps xmm0, xmm0, [f4_inv16]
  jmp .xy
.centre:
  vroundps xmm0, xmm0, 10
  vsubps xmm0, xmm0, xmm2
.xy:
  vsubps xmm0, xmm0, [f4_fbiris]
  vmovsd [fc_w], xmm0
  vmovss xmm0, [rbx + 8]                          ; z: (z rw) w5 + w6
  vmulss xmm0, xmm0, [rsp + 32]
  vcvtss2sd xmm0, xmm0, xmm0
  vcvtss2sd xmm1, xmm1, [rax + gls.zw5]
  vmulsd xmm0, xmm0, xmm1
  vcvtss2sd xmm1, xmm1, [rax + gls.zw6]
  vaddsd xmm0, xmm0, xmm1
  vcvtsd2ss xmm0, xmm0, xmm0
  vmovss [fc_w + 8], xmm0
  vmovups xmm0, [rbx + 16]
  vmovups [fc_w + 12], xmm0
  vxorps xmm0, xmm0, xmm0
  cmp dword [rax + gls.ton], 0
  je .st
  vmovups xmm0, [rbx + 32]
.st:
  vmovups [fc_w + 28], xmm0
  xor ebx, ebx
.w:
  lea rax, [fc_w]
  mov edx, [rax + rbx*4]
  call fb_word
  inc ebx
  cmp ebx, 11
  jb .w
  add rsp, 48
  pop rbx
  ret

; colour12(xmm0 = R, G, B, A in 0..1, rsi = a Fill or an Edge): its [5..7] = each of R, G, B x 4095,
; rounded, and [17] the alpha the same way << 4 (gfx.inc: the alpha planes' value, RGB; ge.u's
; clears' and colours' alpha is the colour's, x 4095 / 255 for IRIS GL's bytes: czclear(0x80...)
; 0x808, cpack(0x40...) and clear 0x404, cpack(0x7F...) the A plane 2039.47, INFERRED 2026-12-06 by
; injection into gt5's igl state)
colour12:
  vxorps xmm1, xmm1, xmm1
  vmaxps xmm0, xmm0, xmm1
  vbroadcastss xmm1, [f_one]
  vminps xmm0, xmm0, xmm1
  vbroadcastss xmm1, [f_4095]
  vmulps xmm0, xmm0, xmm1
  vcvtps2dq xmm0, xmm0
  vmovq [rsi + 5*4], xmm0
  vpextrd [rsi + 7*4], xmm0, 2
  vpextrd eax, xmm0, 3
  shl eax, 4
  mov [rsi + draw_t.a], eax
  ret

; ── OpenGL (docs/re/hle-opengl.md) ───────────────────────────────────────────────────────────────
; libGLcore's commands, first from backtrace (bt2).  Most carry GL's own enums and floats as the
; API takes them (glLightfv: the light, the pname, 4 floats; glStencilOp: GL_KEEP ...); the state
; is the bank's (gls), shared with IRIS GL's handlers where the command is the same one (the
; vertices, the matrices, normals, texture coordinates, END).  ogl gives a bank GL's defaults the
; first time an OpenGL command reaches it.  INFERRED from the API and bt2's words unless marked.

; ogl(): the current bank's state an OpenGL context's: GL 1.0's defaults the first time after a new
; context (hgl_newctx; tables 2.10-2.12: the materials, the lights (LIGHT0 white, the rest black),
; the model's ambient 0.2; the depth compare LESS; culling, blending, the alpha and scissor tests
; off; COLOR_MATERIAL's mode AMBIENT_AND_DIFFUSE; the clear depth 1; DITHER on, the hints DONT_CARE,
; the scales past a convolution and the colour matrix 1; and what IRIS GL's commands share with
; OpenGL's: smooth shading, widths 1, a line stipple of ones, depth writes, NORMALIZE, texturing,
; texgen, the stencil test, fog, IRIS GL's pattern, select mode and COLOR_MATERIAL off, no colour
; mask or polygon offset, the clear colour 0, the matrices the identity with MODELVIEW current;
; texgen's modes and planes as the GEs set them up; glReadBuffer's default).  Clobbers rax, rcx,
; rdx, r8, r9, xmm0-xmm3
ogl:
  mov r8, [gcur]
  cmp dword [r8 + gls.ogl], 0
  jne .out
  sub rsp, 40
  call hgl_settle                                 ; (a primitive's own command can be the first)
  add rsp, 40
  mov r8, [gcur]
  mov dword [r8 + gls.ogl], 1
  mov dword [r8 + gls.gllop], 3                   ; (glLogicOp: COPY)
  mov dword [r8 + gls.glpmf], 0x1B02              ; (glPolygonMode: FILL, FILL)
  mov dword [r8 + gls.glpmb], 0x1B02
  lea rdx, [r8 + gls.mat]                         ; the materials: emission 0, ambient 0.2,
  call .mat                                       ; diffuse 0.8, alpha 1, specular 0, shininess 0,
  lea rdx, [r8 + gls.bmat]                        ; indexes 0, 1, 1
  call .mat
  mov dword [r8 + gls.bmon], 1                    ; (the back material GL's own)
  mov eax, 0x3e4ccccd                             ; the model: ambient 0.2, local viewer and two
  mov [r8 + gls.lmodel], eax                      ; sides off, attenuation (1, 0, 0) (IRIS GL's
  mov [r8 + gls.lmodel + 4], eax                  ; words; OpenGL's is the lights')
  mov [r8 + gls.lmodel + 8], eax
  xor eax, eax
  mov [r8 + gls.lmodel + 12], eax
  mov [r8 + gls.lmodel + 16], eax
  mov dword [r8 + gls.lmodel + 20], 0x3f800000
  mov [r8 + gls.lmodel + 24], eax
  mov [r8 + gls.lmodel + 28], eax
  xor ecx, ecx                                    ; the lights
.lt:
  imul r9d, ecx, LT_WORDS * 4
  lea r9, [r8 + gls.lights + r9]
  xor eax, eax
  mov edx, LT_WORDS
.lz:
  mov [r9 + rdx*4 - 4], eax
  dec edx
  jnz .lz
  mov dword [r9 + 8*4], 0x3f800000                ; position (0, 0, 1, 0)
  mov dword [r9 + 11*4], 0xc0000000               ; no spot (-2), direction (0, 0, -1)
  mov dword [r9 + 14*4], 0xbf800000
  mov dword [r9 + 19*4], 0x3f800000               ; attenuation (1, 0, 0)
  test ecx, ecx
  jnz .ln
  mov eax, 0x3f800000                             ; LIGHT0: diffuse and specular white
  mov [r9 + 3*4], eax
  mov [r9 + 4*4], eax
  mov [r9 + 5*4], eax
  mov [r9 + 16*4], eax
  mov [r9 + 17*4], eax
  mov [r9 + 18*4], eax
.ln:
  inc ecx
  cmp ecx, 8
  jb .lt
  xor eax, eax
  mov [r8 + gls.lmask], eax
  mov [r8 + gls.lit], eax
  mov [r8 + gls.lmc], eax
  mov [r8 + gls.cull], eax
  mov [r8 + gls.glcon], eax
  mov [r8 + gls.glff], eax
  mov [r8 + gls.zon], eax
  mov [r8 + gls.glbon], eax
  mov [r8 + gls.blend], eax
  mov [r8 + gls.lop], eax
  mov [r8 + gls.glaon], eax
  mov [r8 + gls.glaref], eax
  mov [r8 + gls.glscon], eax
  mov dword [r8 + gls.zfunc], 1                   ; LESS
  mov dword [r8 + gls.glcf], F_CULLBACK           ; glCullFace(BACK)
  mov dword [r8 + gls.glbf], 1                    ; glBlendFunc(ONE, ZERO), FUNC_ADD
  mov dword [r8 + gls.glaf], 7                    ; glAlphaFunc(ALWAYS)
  mov dword [r8 + gls.afunc], 7
  mov dword [r8 + gls.pmode], PYM_FILL
  mov dword [r8 + gls.glcmf], 5                   ; glColorMaterial(.., AMBIENT_AND_DIFFUSE)
  mov dword [r8 + gls.cdepth], 0x3f800000         ; glClearDepth(1)
  mov dword [r8 + gls.gldraw], 0x405              ; glDrawBuffer(BACK), glColorMaterial's
  mov dword [r8 + gls.glcmface], 0x408            ; FRONT_AND_BACK
  mov dword [r8 + gls.gldr], 0                    ; glDepthRange(0, 1), glAlphaFunc's ref 0,
  mov dword [r8 + gls.gldr + 4], 0x3f800000       ; glColorMask(1, 1, 1, 1)
  mov dword [r8 + gls.glarf], 0
  mov dword [r8 + gls.glwm], 15
  mov dword [r8 + gls.fogm], 2                    ; fog EXP, density 1, start 0, end 1, colour 0
  mov dword [r8 + gls.fogge], 0x0800
  mov dword [r8 + gls.fogp], 0x3f800000
  mov dword [r8 + gls.fogp + 4], 0
  mov dword [r8 + gls.fogp + 8], 0x3f800000
  mov dword [r8 + gls.rpx], 0                     ; the raster position (0, 0, 0, 1) and valid
  mov dword [r8 + gls.rpy], 0
  mov dword [r8 + gls.rpv], 1
  xor eax, eax                                    ; (as feedback has it before any glRasterPos:
  mov [r8 + gls.rpfx], eax                        ; fb2's, by injection: x, y 0, w 1, the colour
  mov [r8 + gls.rpfy], eax                        ; white, the index 1, the texture coordinate
  mov [r8 + gls.rpfz], eax                        ; (0, 0, 0, 1); z stale in venice JIT, 0 here)
  mov [r8 + gls.fb], eax                          ; (render mode)
  mov eax, 0x3f800000
  mov [r8 + gls.rpfw], eax
  mov [r8 + gls.rpidx], eax
  mov [r8 + gls.rpcol], eax
  mov [r8 + gls.rpcol + 4], eax
  mov [r8 + gls.rpcol + 8], eax
  mov [r8 + gls.rpcol + 12], eax
  mov [r8 + gls.rptc + 12], eax
  xor eax, eax
  mov [r8 + gls.rptc], eax
  mov [r8 + gls.rptc + 4], eax
  mov [r8 + gls.rptc + 8], eax
  mov dword [r8 + gls.shade], 1                   ; glShadeModel(SMOOTH); line width and point
  mov dword [r8 + gls.lw], 0x3f800000             ; size 1; depth writes (IRIS GL's programs set
  mov dword [r8 + gls.psz], 0x3f800000            ; these in the bank: ep's flat shading, recc1)
  mov dword [r8 + gls.zwr], 1
  mov dword [r8 + gls.lspat], 0xffff              ; glLineStipple(1, 0xFFFF)
  mov dword [r8 + gls.lsrep], 1
  mov dword [r8 + gls.dith], 1
  mov dword [r8 + gls.hpersp], 0x1100
  mov dword [r8 + gls.hfog], 0x1100
  mov dword [r8 + gls.glzb], 32                   ; (until u.lo BD says)
  vbroadcastss xmm0, [f_one]
  vmovups [r8 + gls.pcsb], xmm0
  vmovups [r8 + gls.pmsb], xmm0
  mov dword [r8 + gls.msen], 1                    ; MULTISAMPLE_SGIS on, glSampleMaskSGIS(1.0,
  mov dword [r8 + gls.msval], 0x3f800000          ; FALSE) (SGIS_multisample's defaults; the
  mov dword [r8 + gls.msinv], 0                   ; other three enables off)
  xor eax, eax                                    ; off: NORMALIZE, texturing and texgen, the
  mov [r8 + gls.nmode], eax                       ; stencil test, fog, IRIS GL's pattern, select
  mov [r8 + gls.ton], eax                         ; mode, COLOR_MATERIAL; no colour mask, no
  mov [r8 + gls.tgon], eax                        ; polygon offset; the clear colour 0
  mov [r8 + gls.son], eax
  mov [r8 + gls.fogon], eax
  mov [r8 + gls.pat], eax
  mov [r8 + gls.sel], eax
  mov [r8 + gls.glcmon], eax
  mov [r8 + gls.cpon], eax                        ; (and the clip planes, LINE_SMOOTH, its hint
  mov [r8 + gls.glls], eax                        ; DONT_CARE; POINT_SMOOTH's too)
  mov [r8 + gls.gllsh], eax
  mov [r8 + gls.lsm], eax
  mov [r8 + gls.glps], eax
  mov [r8 + gls.glpsh], eax
  mov [r8 + gls.psm], eax
  mov [r8 + gls.pysm], eax                        ; (POLYGON_SMOOTH and its hint as well)
  mov [r8 + gls.glpysh], eax
  mov [r8 + gls.cmask], eax
  mov [r8 + gls.cmask + 4], eax
  mov [r8 + gls.zoff], eax
  mov [r8 + gls.ccol], eax
  mov [r8 + gls.ccol + 4], eax
  mov [r8 + gls.ccol + 8], eax
  mov [r8 + gls.ccol + 12], eax
  xor ecx, ecx                                    ; texgen (ge.u sub_FFEEAC80 and sub_FFED80A8,
.tg:                                              ; at an OpenGL context's set-up): S and T
  mov [r8 + gls.tgplane + rcx*4], eax             ; EYE_LINEAR (CONTOUR's routine) with S's planes
  mov [r8 + gls.tgobj + rcx*4], eax               ; (1, 0, 0, 0) and T's (0, 1, 0, 0), eye and
  inc ecx                                         ; object alike; R and Q no routine (they
  cmp ecx, 16                                     ; generate nothing when turned on: GL's
  jb .tg                                          ; EYE_LINEAR with planes 0 would give 0) with
  mov dword [r8 + gls.tgmode], 2                  ; planes 0
  mov dword [r8 + gls.tgmode + 4], 2
  mov [r8 + gls.tgmode + 8], eax
  mov [r8 + gls.tgmode + 12], eax
  mov ecx, 0x3f800000
  mov [r8 + gls.tgplane], ecx
  mov [r8 + gls.tgplane + 20], ecx
  mov [r8 + gls.tgobj], ecx
  mov [r8 + gls.tgobj + 20], ecx
  mov [r8 + gls.glrd], eax                        ; glReadBuffer: GL's default (hgl_glrb)
  mov dword [r8 + gls.sword], 0xff000007          ; (the stencil: ALWAYS, mask 0xFF, keep; all
  mov dword [r8 + gls.swm], 0xff                  ; written; cleared to 0)
  mov [r8 + gls.sclr], eax
  mov [r8 + gls.mcur], eax                        ; MODELVIEW current, projection and modelview
  mov dword [r8 + gls.mmode], 1                   ; (not IRIS GL's single matrix), every matrix
  call mat_reset                                  ; the identity, the colour matrix's stack
  call cm_reset                                   ; empty
  mov r8, [gcur]
  mov eax, -1                                     ; the polygon stipple all ones
  xor ecx, ecx
.st:
  mov [r8 + gls.prow + rcx*4], eax
  inc ecx
  cmp ecx, 32
  jb .st
  mov eax, 0x3f800000                             ; the current colour white, the normal (0, 0, 1),
  mov [r8 + gls.col], eax                         ; the index 1 (GL 1.0's defaults; IRIS GL's
  mov [r8 + gls.col + 4], eax                     ; reset gave black and no normal)
  mov [r8 + gls.col + 8], eax
  mov [r8 + gls.col + 12], eax
  mov [r8 + gls.cidx], eax
  mov dword [r8 + gls.nrm], 0
  mov dword [r8 + gls.nrm + 4], 0
  mov [r8 + gls.nrm + 8], eax
  jmp gldraw_apply
.out:
  ret
.mat:
  xor eax, eax
  mov r9d, 18
.mz:
  mov [rdx + r9*4 - 4], eax
  dec r9d
  jnz .mz
  mov eax, 0x3e4ccccd                             ; ambient 0.2
  mov [rdx + 3*4], eax
  mov [rdx + 4*4], eax
  mov [rdx + 5*4], eax
  mov eax, 0x3f4ccccd                             ; diffuse 0.8
  mov [rdx + 6*4], eax
  mov [rdx + 7*4], eax
  mov [rdx + 8*4], eax
  mov eax, 0x3f800000                             ; alpha 1, indexes 0, 1, 1
  mov [rdx + 9*4], eax
  mov [rdx + 16*4], eax
  mov [rdx + 17*4], eax
  ret

; u.lo BD (4 words in 5.3, 18 from patch 0918: the release's count, gfx/hle.asm ver_apply):
; __venice_config, which libGLcore sends as a context starts: the bank's GL defaults (ogl), the draw
; mode and the window's buffers (hle-opengl.md "Make-current").  The words (CONFIRMED 2026-12-22
; from ge.u's code: 5.3's sub_FFEF5B20, 6.5.22's sub_FFED6578): 5.3's {12-bit colour, the draw mode,
; bit 0 double buffered, bit 1 stereo and bit 2 multisampled, the auxiliary buffers} (bt2: {1, 0x10,
; 1, 0}); 0918's and later {1, 12-bit colour, the draw mode, double buffered, stereo, the samples,
; the bits of the stencil, of the depth and of the accumulation buffer, the auxiliary buffers} for
; the window drawn in (rec9: {1, 1, 0x10, 1, 0, 0, 8, 0x20, ...}), then the same but the draw mode
; for the window read.  A first word 0 there leaves the window drawn in as it was: not told apart
; here (all recorded have 1).  Which layout: the release's (g_hle_vf VF_918, since 2026-11-29; it
; was told by the count before)
hgl_glcfg:
  push rbx
  push rsi
  sub rsp, 40
  mov rbx, rcx
  mov esi, edx
  call ogl
  cmp esi, 3
  jb .out
  test dword [g_hle_vf], VF_918                   ; (0918's: the words from 1 on one later)
  jz .w
  cmp esi, 4
  jb .out
  add rbx, 4
.w:
  mov r8, [gcur]
  mov eax, [rbx + 4]                              ; word 1: the draw mode (NORMALDRAW 0x10, PUPDRAW
  cmp eax, 0x10                                   ; 0x20, OVERDRAW 0x40: IRIS GL's)
  je .dm
  cmp eax, 0x20
  je .dm
  cmp eax, 0x40
  jne .db
.dm:
  mov [r8 + gls.dmode], eax
.db:
  mov eax, [rbx + 8]                              ; word 2's bits 0 and 1: double buffered, stereo;
  and eax, GDB_BACK | GDB_RIGHT                   ; word 3: how many auxiliary buffers
  xor ecx, ecx
  test dword [g_hle_vf], VF_918
  jnz .db18
  cmp esi, 4
  jb .aux
  mov ecx, [rbx + 3*4]
  jmp .aux
.db18:                                            ; 0918's words 3, 4 and 9, a word each
  and eax, GDB_BACK
  cmp esi, 10
  jb .aux
  cmp [rbx + 3*4], ecx
  je .mono
  or eax, GDB_RIGHT
.mono:
  mov ecx, [rbx + 8*4]
.aux:
  imul ecx, ecx, GDB_AUX
  or eax, ecx
  mov [r8 + gls.gldb], eax
  test dword [g_hle_vf], VF_918                   ; 0918's word 8: the accumulation buffer's size,
  jz .apply                                       ; as 5.3's u.hi 4E (hgl_acsize), which 6.2's
  cmp esi, 9                                      ; libGLcore doesn't send (gt3).  CONFIRMED by
  jb .apply                                       ; injection into qt3's state (2026-12-04): 12
  mov eax, [rbx + 7*4]                            ; there gave venice JIT's GEs a buffer that
  mov [r8 + gls.acsize], eax                      ; glClear(ACCUM) fills, word 16 alone didn't
  mov eax, [rbx + 6*4]                            ; word 7: the depth buffer's bits (hgl_poffset)
  mov [r8 + gls.glzb], eax
  mov eax, [rbx + 4*4]                            ; 0918's word 5, the samples, and word 1, 12-bit
  mov [r8 + gls.msn], eax                         ; colour (0: RGB 8/8/8): ge.u's GE_OPENGL_CONFIG
  xor ecx, ecx                                    ; (0918's sub_FFEE7FE0) sets multisampling up
  test eax, eax                                   ; as u.hi 44 {N > 0, point, no alpha to mask,
  setnz cl                                        ; mask 1.0, N} would (CONFIRMED from its code;
  mov [r8 + gls.mson], ecx                        ; vl4's ideas_ogl {.., 0, .., 16, ..}: 16
  xor ecx, ecx                                    ; samples, RGB 8/8/8), OpenGL's enables then
  cmp dword [rbx], 0                              ; applying (ms_block)
  sete cl
  mov [r8 + gls.ms8], ecx
  mov dword [r8 + gls.msgl], 1
  mov dword [r8 + gls.msmode], 0
  mov dword [r8 + gls.msalpha], 2
  mov dword [r8 + gls.msmask], 0x3f800000
.apply:
  call gldraw_apply
.out:
  add rsp, 40
  pop rsi
  pop rbx
  ret

; p.hi 37 (1 word in 5.3, 3 from 6.1 on: the release's count, gfx/hle.asm ver_apply, so the count
; tells the layout): the bank on display (the kernel's, before an activation
; and after a swap: SGI's cp_opengl_validate_bank).  OpenGL's BACK draws the other (gldraw_apply;
; hle-opengl.md "p.hi 37", CONFIRMED); IRIS GL's contexts keep u.hi A2's banks.  From patch 0918 p.hi
; 37 is {x, y, 0}, the window's origin, as the kernel makes a window, and the bank on display comes
; in p.hi 39 {bank, bank}, before activations and after swaps (rec9: tex_cube's {1, 1} after one
; swap, {0, 0} after the next; fadeflip's {0, 0}, then {1, 1}), here too: a word 0 of 2 words, or
; word 2 of 3 (GUESS: 0 at both of rec9's, p.hi 39 straight after)
hgl_glbank:
  test edx, edx
  jz .out
  mov r8, [gcur]
  mov eax, [rcx]
  cmp edx, 3
  jb .b
  mov eax, [rcx + 8]
.b:
  and eax, 1
  mov [r8 + gls.gldisp], eax
  jmp gldraw_apply
.out:
  ret

; gl_bufchk(eax = glDrawBuffer's or glReadBuffer's mode, not NONE; r8 = the GL state) -> edx = 0, or
; the GL error where the window lacks a buffer the mode names, as ge.u checks it (its commands
; GE_OPENGL_DRAW_BUFFER and GE_OPENGL_READ_BUFFER: CONFIRMED from IRIX 5.3's, 6.2's and 6.5's code,
; 2026-12-22): BACK, BACK_LEFT and BACK_RIGHT need a back buffer, FRONT_RIGHT, BACK_RIGHT and RIGHT
; stereo, AUX0-3 that auxiliary buffer (GL_INVALID_OPERATION 0x502); any other mode past
; FRONT_AND_BACK is GL_INVALID_ENUM 0x500.  Clobbers rcx, r9
gl_bufchk:
  mov r9d, [r8 + gls.gldb]
  lea ecx, [rax - 0x400]
  cmp ecx, 9
  jae .aux
  add ecx, ecx
  mov edx, 0x84D8                                 ; each mode's GDB_BACK and GDB_RIGHT, two bits
  shr edx, cl                                     ; a mode, FRONT_LEFT's lowest
  and edx, GDB_BACK | GDB_RIGHT
  not r9d
  and edx, r9d
  jz .ok
.op:
  mov edx, 0x502
.ok:
  ret
.aux:
  mov edx, 0x500
  cmp ecx, 13
  jae .ok
  sub ecx, 9
  shr r9d, 2                                      ; (GDB_AUX's place)
  cmp ecx, r9d
  jae .op
  xor edx, edx
  ret

; u.lo F1 (1 word): glDrawBuffer(mode), kept as the mode (gldraw_apply); one that the window hasn't
; the buffers for is an error (gl_bufchk), the mode unchanged
hgl_gldb:
  test edx, edx
  jz .out
  push rcx
  sub rsp, 32
  call ogl
  add rsp, 32
  pop rcx
  mov r8, [gcur]
  mov eax, [rcx]
  test eax, eax
  jz .keep
  call gl_bufchk
  test edx, edx
  jnz cm_err
.keep:
  mov [r8 + gls.gldraw], eax
  jmp gldraw_apply
.out:
  ret

; u.lo F2 (1 word): glReadBuffer(mode): the buffer glReadPixels reads (rd_mode), kept as the mode,
; unless the window hasn't it (gl_bufchk; FRONT_AND_BACK too is GL_INVALID_ENUM): FRONT and
; FRONT_LEFT read the front, BACK and BACK_LEFT the back, LEFT the back when double buffered, else
; the front.  So do the modes of a window's right and auxiliary buffers, which aren't kept
; (gldraw_apply)
hgl_glrb:
  test edx, edx
  jz .out
  push rcx
  sub rsp, 32
  call ogl
  add rsp, 32
  pop rcx
  mov r8, [gcur]
  mov eax, [rcx]
  mov edx, 0x500
  cmp eax, 0x408
  je cm_err
  call gl_bufchk
  test edx, edx
  jnz cm_err
  mov [r8 + gls.glrd], eax
.out:
  ret

; gldraw_apply(): an OpenGL context's draw buffers (gls.nbuf / bank: buffers()) from glDrawBuffer's
; mode, the bank on display and double buffering (hle-opengl.md "u.lo F1"): FRONT (FRONT_LEFT) the
; bank on display, BACK (BACK_LEFT) the other (single-buffered: bank 0), FRONT_AND_BACK and LEFT
; both banks (GL's; the JIT draws bank 0 alone), NONE none, and FRONT_RIGHT, BACK_RIGHT and RIGHT
; none too: a stereo window's right buffers aren't kept, nor shown (until 2026-12-22 these drew where
; the mode before had, the right eye's picture over the left's).  AUX0-3 do draw where the mode
; before had: those buffers aren't kept either, and a picture drawn in one to be read back (rd_mode's
; BACK) is there so.  Clobbers rax, rcx, r8
gldraw_apply:
  mov r8, [gcur]
  cmp dword [r8 + gls.ogl], 0
  je .out
  mov eax, [r8 + gls.gldraw]
  mov ecx, [r8 + gls.gldisp]
  test eax, eax
  jz .none
  cmp eax, 0x404
  je .front
  cmp eax, 0x400
  je .front
  cmp eax, 0x405
  je .back
  cmp eax, 0x402
  je .back
  cmp eax, 0x408
  je .both
  cmp eax, 0x406
  je .both
  cmp eax, 0x409
  jae .out
.none:
  mov dword [r8 + gls.nbuf], 0
.out:
  ret
.front:
  mov dword [r8 + gls.nbuf], 1
  mov [r8 + gls.bank], ecx
  ret
.back:
  mov dword [r8 + gls.nbuf], 1
  xor ecx, 1
  test byte [r8 + gls.gldb], GDB_BACK
  jnz .bset
  xor ecx, ecx
.bset:
  mov [r8 + gls.bank], ecx
  ret
.both:
  mov dword [r8 + gls.nbuf], 2
  test byte [r8 + gls.gldb], GDB_BACK
  jnz .out
  mov dword [r8 + gls.nbuf], 1
  mov dword [r8 + gls.bank], 0
  ret

; u.lo 92 (2 floats): glDepthRange(near, far): each clamped to [0, 1] and put on the RE's range,
; n' = -2147479552 + n 4286574592 (0x80001000 .. 0x7F800000), then depth = floor(z_ndc (f' - n') / 2
; + (f' + n' + 1) / 2): u.hi 2E's words 5 and 6 (hle-opengl.md "u.lo 92", CONFIRMED)
hgl_gldr:
  cmp edx, 2
  jb .out
  mov r8, [gcur]
  vxorps xmm2, xmm2, xmm2
  vmovss xmm0, [rcx]
  vmaxss xmm0, xmm0, xmm2
  vminss xmm0, xmm0, [f_one]
  vmovss xmm1, [rcx + 4]
  vmaxss xmm1, xmm1, xmm2
  vminss xmm1, xmm1, [f_one]
  vmovss [r8 + gls.gldr], xmm0                    ; (as glGet reads them back)
  vmovss [r8 + gls.gldr + 4], xmm1
  vcvtss2sd xmm0, xmm0, xmm0                      ; (in doubles: the ends are 2^31 apart)
  vcvtss2sd xmm1, xmm1, xmm1
  vmulsd xmm0, xmm0, [d_dr_span]
  vaddsd xmm0, xmm0, [d_dr_base]                  ; n'
  vmulsd xmm1, xmm1, [d_dr_span]
  vaddsd xmm1, xmm1, [d_dr_base]                  ; f'
  vsubsd xmm2, xmm1, xmm0
  vmulsd xmm2, xmm2, [d_half]                     ; (f' - n') / 2
  vaddsd xmm3, xmm1, xmm0
  vaddsd xmm3, xmm3, [d_one]
  vmulsd xmm3, xmm3, [d_half]                     ; (f' + n' + 1) / 2
  vcvtsd2ss xmm2, xmm2, xmm2
  vcvtsd2ss xmm3, xmm3, xmm3
  vmovss [r8 + gls.zw5], xmm2
  vmovss [r8 + gls.zw6], xmm3
.out:
  ret

; u.lo 88 (5 words): the clear values: word 0 0x4000 glClearColor (r, g, b, a), 0x10000000
; glClearIndex (the index, a float), 0x200 glClearAccum (r, g, b, a: clamped to [-1, 1] as ge.u
; keeps them, sub_FFEEA2C0, a NaN -1; for glClear's ACCUM_BUFFER_BIT)
hgl_glcval:
  cmp edx, 5
  jb .out
  mov r8, [gcur]
  cmp dword [rcx], 0x200
  je .acc
  cmp dword [rcx], 0x4000
  je .col
  cmp dword [rcx], 0x10000000
  jne .out
  vcvttss2si eax, [rcx + 4]                       ; (the index: truncated, 12 bits, as ge.u
  and eax, 0xfff                                  ; keeps it)
  vcvtsi2ss xmm0, xmm0, eax
  vmovss [r8 + gls.ciclr], xmm0
  cmp dword [r8 + gls.rgb], 0                     ; (it clears in colour-index mode)
  jne .out
  vmovss [r8 + gls.ccol], xmm0
  ret
.col:
  vmovups xmm0, [rcx + 4]
  vmovups [r8 + gls.ccol], xmm0
.out:
  ret
.acc:
  vmovups xmm0, [rcx + 4]
  vmaxps xmm0, xmm0, [f4_acm1]
  vminps xmm0, xmm0, [f4_acp1]
  vmovups [r8 + gls.cacc], xmm0
  ret

; u.lo 89 (1 float): glClearDepth: clamped to [0, 1] (glClear maps it as the depth range does)
hgl_glcdep:
  test edx, edx
  jz .out
  mov r8, [gcur]
  vxorps xmm1, xmm1, xmm1
  vmovss xmm0, [rcx]
  vmaxss xmm0, xmm0, xmm1
  vminss xmm0, xmm0, [f_one]
  vmovss [r8 + gls.cdepth], xmm0
.out:
  ret

; u.lo 80 (5 words): glLightModelfv(pname, 4 floats): AMBIENT 0x0B53 the model's ambient,
; LOCAL_VIEWER 0x0B51 and TWO_SIDE 0x0B52 on for any nonzero value (hle-opengl.md "Lighting")
hgl_gllmf:
  cmp edx, 2
  jb .out
  push rbx
  sub rsp, 32
  mov rbx, rcx
  call ogl
  mov r8, [gcur]
  mov eax, [rbx]
  cmp eax, 0x0B53
  jne .flag
  mov eax, [rbx + 4]
  mov [r8 + gls.lmodel], eax
  mov eax, [rbx + 8]
  mov [r8 + gls.lmodel + 4], eax
  mov eax, [rbx + 12]
  mov [r8 + gls.lmodel + 8], eax
  jmp .done
.flag:
  xor ecx, ecx
  test dword [rbx + 4], 0x7fffffff
  jz .v
  mov ecx, 0x3f800000
.v:
  cmp eax, 0x0B51
  jne .ts
  mov [r8 + gls.lmodel + 3*4], ecx
.ts:
  cmp eax, 0x0B52
  jne .done
  mov [r8 + gls.lmodel + 4*4], ecx
.done:
  add rsp, 32
  pop rbx
.out:
  ret

; u.lo 61-6A, 74, 75 (3 or 4 words): glColor's integer forms, as the GEs convert them (hle-opengl.md
; "Colours"): b c / 127, i c / (2^31 - 1), ui c / (2^32 - 1), s c / 32767, us c / 65535 (61 / 62 ...
; 69 / 6A, three then four components), ub c / 255 (74 three, 75 four); signed forms sign-extended;
; in colour-index mode nothing (hgl_glc3f).  hgl_glcolx_r is hle_run's (hgl_run): the bytes, GL's
; usual colours, at once, from xmm5
hgl_glcolx_r:
  movzx eax, r8b
  sub eax, 0x74
  cmp eax, 1
  ja hgl_glcolx
  mov r9, [gcur]
  cmp dword [r9 + gls.ogl], 0
  je hgl_glcolx                                   ; (a context's first: ogl)
  lea r10d, [rax + 3]
  cmp edx, r10d
  jb .out
  cmp dword [r9 + gls.rgb], 0
  je .out
  vpand xmm0, xmm5, [d4_ff]
  vcvtdq2ps xmm0, xmm0
  vbroadcastss xmm1, [glcx_k + 10 * 4]
  vmulps xmm0, xmm0, xmm1
  test eax, eax
  jnz .four
  vblendps xmm0, xmm0, [f4_0001], 1000b           ; (three components: alpha 1)
.four:
  vmovups [r9 + gls.col], xmm0
  jmp lmc_put
.out:
  ret
hgl_glcolx:
  push rbx
  push rsi
  sub rsp, 40
  mov rsi, rcx
  mov ebx, edx
  mov [rsp + 32], r8d
  call ogl
  mov eax, [rsp + 32]
  movzx eax, al
  cmp eax, 0x74
  jb .tab
  mov ecx, eax                                    ; ub: index 10, components 3 / 4
  sub ecx, 0x74 - 3                               ; (74: 3, 75: 4)
  mov edx, 10
  jmp .go
.tab:
  sub eax, 0x61
  cmp eax, 9
  ja .done
  mov edx, eax
  mov ecx, eax
  and ecx, 1
  add ecx, 3                                      ; (61: 3, 62: 4, ...)
.go:
  cmp ebx, ecx
  jb .done
  mov r8, [gcur]
  cmp dword [r8 + gls.rgb], 0
  je .done
  lea r9, [glcx_k]
  vmovss xmm2, [r9 + rdx*4]                       ; the scale
  lea r9, [glcx_u]
  movzx r10d, byte [r9 + rdx]                     ; unsigned
  mov dword [r8 + gls.col + 12], 0x3f800000       ; (three components: alpha 1)
  xor r11d, r11d
.c:
  mov eax, [rsi + r11*4]
  cmp edx, 10
  jne .wide
  movzx eax, al
.wide:
  test r10d, r10d
  jz .signed
  mov eax, eax                                    ; (zero-extended to 64 bits)
  vcvtsi2ss xmm0, xmm0, rax
  jmp .scale
.signed:
  movsxd rax, eax
  vcvtsi2ss xmm0, xmm0, rax
.scale:
  vmulss xmm0, xmm0, xmm2
  vmovss [r8 + gls.col + r11*4], xmm0
  inc r11d
  cmp r11d, ecx
  jb .c
  call lmc_put
.done:
  add rsp, 40
  pop rsi
  pop rbx
  ret

; u.lo 57 + mode (1 word, 0 in bt2): glBegin(mode)'s own tags: 57 POINTS, 58 LINES, 59 LINE_LOOP,
; 5A LINE_STRIP, 5B TRIANGLES, 5C TRIANGLE_STRIP, 5D TRIANGLE_FAN, 5E QUADS, 5F QUAD_STRIP, 60
; POLYGON (INFERRED: glEvalMesh1 / 2 store 57, 5A and 5F for their point, line and fill meshes, and
; bt2's vertices after 5C, 5F and 60 run in the CP states a strip, a quad strip and a polygon
; take).  The primitive assembly is IRIS GL's (vertex), with GL's flat shading: a primitive's last
; vertex's colour, a polygon's first
hgl_glbgn:
  push rbx
  sub rsp, 32
  mov ebx, r8d
  call ogl
  mov r8, [gcur]                                  ; (GL: the stipple from each primitive's start)
  mov dword [r8 + gls.lsn], 0
  lea eax, [rbx - 0x57]
  add rsp, 32
  pop rbx
  cmp eax, 9
  ja .out
  lea rcx, [glmode_pr]
  movzx eax, byte [rcx + rax]
  jmp bgn
.out:
  ret

; u.lo F9 (4 floats): glRectf(x1, y1, x2, y2), and glRectd, glRectfv, glRectdv (libGLcore sends
; floats); u.lo FA (4 words): glRecti, glRects and their v forms, as integers.  GL's rectangle is the
; polygon (x1, y1), (x2, y1), (x2, y2), (x1, y2) at z 0 (GL 1.0 2.9.x), and the GEs draw it as that
; GL_POLYGON sent with glVertex2f: their frames of the two are the same in every plane, lit (a near
; positional light, smooth shading), culled by its winding and under glPolygonMode (CONFIRMED by
; injection into bt2, 2026-12-02: docs/re/hle-opengl.md "glRect").  Under GL_FLAT with lighting
; the JIT draws a rectangle in the current colour, unlit, where GL_POLYGON is lit (the CP sends
; it as GE 0x168 vertices: OPEN); the HLE lights it, GL's way.  The 6.2 disks' census of
; 2026-12-02: 15 programs call it (the mouse, keyboard and monitor panels, sgihelp, insight,
; movieplayer, SceneViewer, ivview, perfly_ogl ...)
hgl_glrecti:
  cmp edx, 4
  jb vx_out
  vcvtdq2ps xmm0, [rcx]
  jmp glrect
hgl_glrectf:
  cmp edx, 4
  jb vx_out
  vmovups xmm0, [rcx]
; glrect(xmm0 = x1, y1, x2, y2): glBegin(GL_POLYGON), its four corners, glEnd
glrect:
  push rbx
  sub rsp, 32
  vmovups [rect_v], xmm0
  call ogl
  mov r8, [gcur]                                  ; (GL: the stipple from each primitive's start)
  mov dword [r8 + gls.lsn], 0
  mov eax, PR_GLPOLY
  call bgn
  xor ebx, ebx
.v:
  lea rcx, [rect_ix]
  lea rdx, [rect_v]
  movzx eax, byte [rcx + rbx*2]
  mov eax, [rdx + rax*4]
  mov [cv], eax
  movzx eax, byte [rcx + rbx*2 + 1]
  mov eax, [rdx + rax*4]
  mov [cv + 4], eax
  mov dword [cv + 8], 0
  mov dword [cv + 12], 0x3f800000
  call vertex
  inc ebx
  cmp ebx, 4
  jb .v
  call hgl_end
  add rsp, 32
  pop rbx
  ret

; u.lo 72 (3 floats): glColor3f; u.lo 73 (4 floats): glColor4f: the current colour, as GL keeps it
; (clamped by gl.vert, after lighting: bt2's spotlight pools send 7.2 .. 117); IRIS GL's unlit
; vertices (gls.cbit) are its own rule and don't follow.  In colour-index mode nothing: the GEs keep
; the colour and the index in one place, which glColor leaves as it is there (CONFIRMED by
; injection: probe gcu2's glGet, hgl_glcur), as glIndex does in RGB mode (hgl_glindexi)
hgl_glc3f:
  cmp edx, 3
  jb .out
  mov r8, [gcur]
  cmp dword [r8 + gls.rgb], 0
  je .out
  LDV 3, F
  vmovups [r8 + gls.col], xmm0
  jmp lmc_put
.out:
  ret
hgl_glc4f:
  cmp edx, 4
  jb .out
  mov r8, [gcur]
  cmp dword [r8 + gls.rgb], 0
  je .out
  LDV 4, F
  vmovups [r8 + gls.col], xmm0
  jmp lmc_put
.out:
  ret

; u.lo 70 (1 word): glIndexi / s / sv, the index an integer; u.lo 71 (1 float): glIndexf / d, as
; given (gl.frag rounds it, as IRIS GL's colorf's).  The current index, in colour-index mode alone:
; in RGB mode the GEs keep nothing (CONFIRMED: docs/re/hle-opengl.md "Colours")
hgl_glindexi:
  test edx, edx
  jz .out
  mov r8, [gcur]
  cmp dword [r8 + gls.rgb], 0
  jne .out
  vcvtsi2ss xmm0, xmm0, dword [rcx]
  vmovss [r8 + gls.cidx], xmm0
.out:
  ret
hgl_glindexf:
  test edx, edx
  jz .out
  mov r8, [gcur]
  cmp dword [r8 + gls.rgb], 0
  jne .out
  mov eax, [rcx]
  mov [r8 + gls.cidx], eax
.out:
  ret

; u.lo 82 (1 word): glIndexMask / IRIS GL's writemask, in colour-index mode the index's write mask M
; as ge.u keeps it (IRIX 6.2's sub_FFEA4F00, [0x3374]; CONFIRMED from its code): an OpenGL context's &
; int(u.hi 50's largest index + 1/2) (ctx + 0x7418), IRIS GL's as libgl sends it (& 0xFFF or & 0xFF
; already: hle-irisgl.md "Write masks").  The GEs then write 0x800F = M << 16 and, when M isn't 0xFFF
; (an 8-bit window's 0xFF too), the RGB mask's merge program (raster.c mask_state): the stored index
; keeps its bits where M is clear (gl.frag, from the fragment block's [2]; INFERRED).  Nothing in RGB
; mode, but that the word is kept for glGet (ctx + 0x7414: gls.cimask).  M is
; also the plane draw modes' mask: the writemask routine makes 0x800E / 0x800F for the draw mode
; (plane_rt; ov2 and gt5's igl overlay cell send writemask(3) after each u.hi A2 to OVERDRAW)
hgl_imask:
  test edx, edx
  jz .out
  mov r8, [gcur]
  mov edx, [rcx]
  mov [r8 + gls.cimask], edx
  mov dword [r8 + gls.cimset], 1
  cmp dword [r8 + gls.rgb], 0
  jne .out
  mov eax, [r8 + gls.glctx]
  or eax, [r8 + gls.ogl]
  jz .m
  call ci_top
  and edx, eax
.m:
  not edx
  and edx, 0xfff
  mov [r8 + gls.imaskn], edx
  jmp plane_rt
.out:
  ret

; u.hi 50 (1 float): the largest colour index of the window's planes, sent as a context goes to
; colour-index mode (255.0 in gt5's ogl colour-index window, 4095.0 in igl's 12-bit one).  ge.u
; (IRIX 6.2's sub_FFEA49E8, GE 0x1CC; CONFIRMED from its code), in colour-index mode alone, keeps it
; for its vertex loops' clamp ([0x3510] and [0x3518]: gl.vert, from the fragment block's [3]) and
; in an OpenGL context makes the index mask every bit of the window's, int(max + 1/2) (ctx + 0x7418
; and [0x3374]), whatever glIndexMask said before, and the plane masks again (plane_rt; 6.2's
; sub_FFEAE850 calls the writemask routine there alone)
hgl_cimax:
  test edx, edx
  jz .out
  mov r8, [gcur]
  cmp dword [r8 + gls.rgb], 0
  jne .out
  mov eax, [rcx]
  mov [r8 + gls.cimax], eax
  mov eax, [r8 + gls.glctx]
  or eax, [r8 + gls.ogl]
  jz .out
  call ci_top
  not eax
  and eax, 0xfff
  mov [r8 + gls.imaskn], eax
  jmp plane_rt
.out:
  ret

; ci_top(r8 = the GL state) -> eax: int(u.hi 50's largest index + 1/2) as ge.u's ctx + 0x7418 (the
; double sum truncated, sub_FFEF4720), 4095 before any u.hi 50.  Clobbers xmm0
ci_top:
  mov eax, [r8 + gls.cimax]
  test eax, eax
  jnz .f
  mov eax, 4095
  ret
.f:
  vmovd xmm0, eax
  vcvtss2sd xmm0, xmm0, xmm0
  vaddsd xmm0, xmm0, [d_half]
  vcvttsd2si eax, xmm0
  ret

; u.lo 90 (4 floats): glRotatef(angle, x, y, z): the current matrix times GL's rotation by angle
; degrees about (x, y, z) normalised (GL 1.0 2.9.2), through multmatrix (its 16 words are GL's
; column-major array, which is IRIS GL's row-major one); a zero axis changes nothing
hgl_glrot:
  push rbx
  sub rsp, 32
  cmp edx, 4
  jb .out
  mov rbx, rcx
  vmovups xmm0, [rbx + 4]                         ; the axis (x, y, z; lane 3 dropped), normalised
  vxorps xmm5, xmm5, xmm5
  vblendps xmm0, xmm0, xmm5, 1000b
  vdpps xmm1, xmm0, xmm0, 01110001b
  vucomiss xmm1, [f_tiny]
  jbe .out
  vsqrtss xmm1, xmm1, xmm1
  vbroadcastss xmm1, xmm1
  vdivps xmm0, xmm0, xmm1
  vmovss [rot_x], xmm0
  vextractps [rot_y], xmm0, 1
  vextractps [rot_z], xmm0, 2
  fld dword [rbx]                                 ; sin and cos of the angle
  fmul qword [d_rad]
  fsincos
  fstp dword [rot_c]
  fstp dword [rot_s]
  vmovss xmm0, [f_one]                            ; t = 1 - c
  vsubss xmm0, xmm0, [rot_c]
  vmovss [rot_t], xmm0
  vmovss xmm0, [rot_x]                            ; m0 = t x x + c, m1 = t x y + s z, m2 = t x z - s y
  vmulss xmm1, xmm0, [rot_t]
  vmulss xmm2, xmm1, xmm0
  vaddss xmm2, xmm2, [rot_c]
  vmovss [rot_m + 0*4], xmm2
  vmulss xmm2, xmm1, [rot_y]
  vmovss xmm3, [rot_s]
  vmulss xmm3, xmm3, [rot_z]
  vaddss xmm2, xmm2, xmm3
  vmovss [rot_m + 1*4], xmm2
  vmulss xmm2, xmm1, [rot_z]
  vmovss xmm3, [rot_s]
  vmulss xmm3, xmm3, [rot_y]
  vsubss xmm2, xmm2, xmm3
  vmovss [rot_m + 2*4], xmm2
  vmovss xmm0, [rot_y]                            ; m4 = t x y - s z, m5 = t y y + c, m6 = t y z + s x
  vmulss xmm1, xmm0, [rot_t]
  vmulss xmm2, xmm1, [rot_x]
  vmovss xmm3, [rot_s]
  vmulss xmm3, xmm3, [rot_z]
  vsubss xmm2, xmm2, xmm3
  vmovss [rot_m + 4*4], xmm2
  vmulss xmm2, xmm1, xmm0
  vaddss xmm2, xmm2, [rot_c]
  vmovss [rot_m + 5*4], xmm2
  vmulss xmm2, xmm1, [rot_z]
  vmovss xmm3, [rot_s]
  vmulss xmm3, xmm3, [rot_x]
  vaddss xmm2, xmm2, xmm3
  vmovss [rot_m + 6*4], xmm2
  vmovss xmm0, [rot_z]                            ; m8 = t x z + s y, m9 = t y z - s x, m10 = t z z + c
  vmulss xmm1, xmm0, [rot_t]
  vmulss xmm2, xmm1, [rot_x]
  vmovss xmm3, [rot_s]
  vmulss xmm3, xmm3, [rot_y]
  vaddss xmm2, xmm2, xmm3
  vmovss [rot_m + 8*4], xmm2
  vmulss xmm2, xmm1, [rot_y]
  vmovss xmm3, [rot_s]
  vmulss xmm3, xmm3, [rot_x]
  vsubss xmm2, xmm2, xmm3
  vmovss [rot_m + 9*4], xmm2
  vmulss xmm2, xmm1, xmm0
  vaddss xmm2, xmm2, [rot_c]
  vmovss [rot_m + 10*4], xmm2
  xor eax, eax
  mov [rot_m + 3*4], eax
  mov [rot_m + 7*4], eax
  mov [rot_m + 11*4], eax
  mov [rot_m + 12*4], eax
  mov [rot_m + 13*4], eax
  mov [rot_m + 14*4], eax
  mov dword [rot_m + 15*4], 0x3f800000
  lea rcx, [rot_m]
  mov edx, 16
  call hgl_multmatrix
.out:
  add rsp, 32
  pop rbx
  ret

; u.lo 91 (4 words): glViewport(x, y, w, h) in the window's pixels: the viewport, and the screen mask
; with it (glsc_apply).  ge.u cuts w and h down to the largest viewport it draws to, 2048 x 2048, or
; 2560 x 2048 (VF_VP2560): a wider one's picture is squeezed into that (CONFIRMED from the code of
; every release's: hle-opengl.md "u.lo 91").  The depth's mapping stays winopen's (gls.zw5 / zw6:
; GUESS for OpenGL's glDepthRange(0, 1))
hgl_glvp:
  cmp edx, 4
  jb .out
  mov r8, [gcur]
  mov eax, [g_hle_vf]
  and eax, VF_VP2560                              ; (16: the table's second row)
  lea r9, [vp_max]
  vmovdqu xmm0, [rcx]
  vpminsd xmm0, xmm0, [r9 + rax]
  vcvtdq2ps xmm0, xmm0
  vmovups [r8 + gls.vp], xmm0
  vmovhlps xmm1, xmm0, xmm0                       ; (its centre: hgl_initctx)
  vmulps xmm1, xmm1, [f4_half]
  vaddps xmm1, xmm1, xmm0
  vaddps xmm1, xmm1, [f4_2m10]
  vmovq [r8 + gls.rpc], xmm1
  jmp glsc_apply
.out:
  ret

; u.lo C8 (4 words): glScissor(x, y, w, h): the box the scissor test keeps (glsc_apply)
hgl_glsc:
  cmp edx, 4
  jb .out
  mov r8, [gcur]
  mov eax, [rcx]
  mov [r8 + gls.glsc], eax
  add eax, [rcx + 8]
  dec eax
  mov [r8 + gls.glsc + 8], eax
  mov eax, [rcx + 4]
  mov [r8 + gls.glsc + 4], eax
  add eax, [rcx + 12]
  dec eax
  mov [r8 + gls.glsc + 12], eax
  jmp glsc_apply
.out:
  ret

; glsc_apply(): an OpenGL context's screen mask (gls.sc, the window's pixels): the viewport, and
; within it the scissor box while the scissor test is on.  For OpenGL the GEs clip x and y to the
; viewport, geometrically (CONFIRMED by injection: hle-opengl.md "Clipping"), where IRIS GL's leave
; them to the screen mask (hle-irisgl.md "u.hi 2E").  gl.vert maps to the whole screen, so the
; viewport goes into the mask here: the same pixels, except wide lines and points at its edge,
; which the GEs' clip cuts and the mask doesn't
glsc_apply:
  mov r8, [gcur]
  vcvttps2dq xmm0, [r8 + gls.vp]                  ; x, y, w, h
  vmovd eax, xmm0                                 ; x0 .. x1 = x .. x + w - 1
  vpextrd ecx, xmm0, 2
  lea ecx, [rax + rcx - 1]
  vpextrd edx, xmm0, 1                            ; y0 .. y1
  vpextrd r9d, xmm0, 3
  lea r9d, [rdx + r9 - 1]
  cmp dword [r8 + gls.glscon], 0
  je .set
  cmp eax, [r8 + gls.glsc]
  cmovl eax, [r8 + gls.glsc]
  cmp edx, [r8 + gls.glsc + 4]
  cmovl edx, [r8 + gls.glsc + 4]
  cmp ecx, [r8 + gls.glsc + 8]
  cmovg ecx, [r8 + gls.glsc + 8]
  cmp r9d, [r8 + gls.glsc + 12]
  cmovg r9d, [r8 + gls.glsc + 12]
.set:
  mov [r8 + gls.sc], eax
  mov [r8 + gls.sc + 4], edx
  mov [r8 + gls.sc + 8], ecx
  mov [r8 + gls.sc + 12], r9d
  ret

; u.lo 98 / 99 (1 word): glEnable / glDisable(cap), GL's enums (re-raster.md "Stencil and the clear
; commands"): DEPTH_TEST, STENCIL_TEST, BLEND, LIGHTING, LIGHT0-7, COLOR_MATERIAL, CULL_FACE,
; NORMALIZE, FOG, ALPHA_TEST, SCISSOR_TEST, POLYGON_STIPPLE (IRIS GL's pattern: hgl_glstipple),
; LINE_SMOOTH, POINT_SMOOTH (lsm_gl), POLYGON_SMOOTH, TEXTURE_GEN_S-Q, CLIP_PLANE0-5,
; POLYGON_OFFSET_EXT (GL 1.1's _FILL), 6.5's _LINE and _POINT, the logic ops, HISTOGRAM_EXT and
; MINMAX_EXT; TEXTURE_1D and 2D as the GEs' own flags (gls.gtex: what sends an image as points,
; ir_pchk; libGLcore textures by the bind and u.hi 5D and never sends these); DITHER, which changes
; nothing, and CONVOLUTION_2D_EXT, SEPARABLE_2D_EXT and INTERLACE_SGIX, which the HLE doesn't draw
; with yet, for glGet.  A cap the release's ge.u doesn't know is GL_INVALID_ENUM, as there
hgl_glena:
  mov r9d, 1
  jmp glcap
hgl_gldis:
  xor r9d, r9d
glcap:
  test edx, edx
  jz .out
  push rbx
  push rsi
  sub rsp, 40
  mov ebx, [rcx]
  mov esi, r9d
  call ogl
  mov r8, [gcur]
  lea r9, [gc_tab]
.find:
  movzx edx, byte [r9 + 2]                        ; (a run of 0: gc_tab's end, a cap not known)
  test edx, edx
  jz .enum
  movzx eax, word [r9]
  mov ecx, ebx                                    ; the cap's place in the run
  sub ecx, eax
  cmp ecx, edx
  jb .found
  add r9, GC_SIZE
  jmp .find
.found:
  movzx eax, word [r9 + 6]                        ; (another release's: not known here)
  test eax, eax
  jz .known
  test [g_hle_vf], eax
  jz .enum
.known:
  movzx edx, word [r9 + 4]                        ; the field
  cmp byte [r9 + 3], GC_BIT
  ja .run
  je .bit
  mov [r8 + rdx], esi
  jmp .run
.bit:
  btr dword [r8 + rdx], ecx
  test esi, esi
  jz .run
  bts dword [r8 + rdx], ecx
.run:
  mov eax, [r9 + 8]
  test eax, eax
  jz .done
  AT_RVA rax, r9
  call rax
.done:
  add rsp, 40
  pop rsi
  pop rbx
.out:
  ret
.enum:
  mov ecx, 0x500
  call gl_seterr
  jmp .done

; glcap's routines (gc_tab), each with r8 the GL state, esi 1 on or 0 off, ecx the cap's place in
; its run.

; BLEND, LOGIC_OP and COLOR_LOGIC_OP: what each turn does to the fragments' operation (frag_lop,
; above), as 6.5.22's sub_FFED9DA8 and sub_FFEDA728 do it; esi may be 3 too, on as glPopAttrib turns one
; on, whatever it was.  They keep r8 and esi and clobber eax, ecx, edx.  BLEND, in RGB: on, blending
; (COLOR_LOGIC_OP on: nothing); off, plain, a logic op ended too
gc_blend:
  mov edx, gls.glbon
  call cap_turn
  jz .out
  cmp dword [r8 + gls.rgb], 0
  je .out
  test esi, esi
  jz frag_none
  cmp dword [r8 + gls.clopon], 0
  je frag_blend
.out:
  ret

; LOGIC_OP: colour index's alone (GL 1.0's)
gc_lop:
  mov edx, gls.glcilop
  call cap_turn
  jz .out
  cmp dword [r8 + gls.rgb], 0
  jne .out
  mov eax, [r8 + gls.gllop]
  test esi, esi
  jnz frag_lop
  mov eax, 3
  jmp frag_lop
.out:
  ret

; COLOR_LOGIC_OP: RGB's (OpenGL 1.1's; IRIX 6.5); off, BLEND's blending comes back
gc_clop:
  mov edx, gls.clopon
  call cap_turn
  jz .out
  cmp dword [r8 + gls.rgb], 0
  je .out
  mov eax, [r8 + gls.gllop]
  test esi, esi
  jnz frag_lop
  mov eax, 3
  call frag_lop
  cmp dword [r8 + gls.glbon], 0
  jne frag_blend
.out:
  ret

; cap_turn(r8 = the GL state, rdx an enable's field, esi as gc_blend's): the enable set.  ZF: nothing to
; do, it was so before.  Clobbers eax, ecx
cap_turn:
  mov eax, [r8 + rdx]
  mov ecx, esi
  and ecx, 1
  mov [r8 + rdx], ecx
  xor eax, ecx
  mov ecx, esi
  and ecx, 2
  or eax, ecx
  ret

; LINE_STIPPLE: GL's defaults, factor 1 and all ones, until glLineStipple says otherwise (its
; pattern: hgl_gllstip)
gc_lstip:
  cmp dword [r8 + gls.lsrep], 0
  jne .out
  mov dword [r8 + gls.lsrep], 1
  mov dword [r8 + gls.lspat], 0xffff
.out:
  ret

; COLOR_MATERIAL: the colour into the material, glColorMaterial's mode while on (gl.vert's lmcolor
; modes), and the current colour goes in now
gc_cmat:
  xor eax, eax
  test esi, esi
  jz .cm
  mov eax, [r8 + gls.glcmf]
.cm:
  mov [r8 + gls.lmc], eax
  jmp lmc_put

; CLIP_PLANE0-5: plane ecx's bit
gc_clip:
  mov edx, esi
  jmp clip_set

; u.lo 78 / 7F (6 words): glMateriali(v) / glLighti(v): the face or light, pname, 4 integers, as
; glMaterialfv / glLightfv (hgl_glmat, hgl_gllight) once converted as the release's cp.u converts
; them (gl_icv)
hgl_glmati:
  lea r9, [hgl_glmat]
  jmp gl_ilv
hgl_gllighti:
  lea r9, [hgl_gllight]
gl_ilv:
  cmp edx, 6
  jb .out
  sub rsp, 56
  mov eax, [rcx]
  mov [rsp + 32], eax
  mov eax, [rcx + 4]
  mov [rsp + 36], eax
  vcvtdq2ps xmm0, [rcx + 8]
  call gl_icv
  vmovups [rsp + 40], xmm0
  lea rcx, [rsp + 32]
  mov edx, 6
  call r9
  add rsp, 56
.out:
  ret

; gl_icv(xmm0 = 4 integers as floats, as they are): u.lo 78, 7F and 81's integers as the release's
; cp.u converts them (SGI's cp_opengl_materiali, cp_opengl_lighti, cp_opengl_light_modeli;
; docs/re-hle.md "Microcode versions"): IRIX 5.3's divides every one by 2^31 - 1, colour or not
; (CONFIRMED by injection into bt2: SHININESS 64, SPOT_CUTOFF 60 and CONSTANT_ATTENUATION 2 came
; out about 0 in venice JIT, the colours as GL's), and from patch 918 on (6.2's too) every one is
; taken as it is, colours too (CONFIRMED in GLQuake's state: DIFFUSE (1, 0, 0) drew full red).
; GL's rule (colours normalised, the rest as they are) is neither: the HLE draws what the RE
; draws.  Clobbers xmm1
gl_icv:
  test dword [g_hle_vf], VF_918
  jnz .out
  vbroadcastss xmm1, [glcx_k + 8]
  vmulps xmm0, xmm0, xmm1
.out:
  ret

; u.lo 77 (6 words): glMaterialfv(face, pname, 4 floats): face FRONT 0x404, BACK 0x405,
; FRONT_AND_BACK 0x408; pname AMBIENT 0x1200, DIFFUSE 0x1201 (and the alpha), SPECULAR 0x1202,
; EMISSION 0x1600, SHININESS 0x1601, AMBIENT_AND_DIFFUSE 0x1602, COLOR_INDEXES 0x1603, into the
; materials in lmdef's order (gl.vert); then COLOR_MATERIAL's colour into what it tracks, as the GEs
; put it back after a material (lmc_put; hle-opengl.md "COLOR_MATERIAL": the tracked parameter
; keeps the colour, which then stays when the mode changes: gt6's light 25, GLperf's glMaterial
; (SPECULAR, 1) under light 24's COLOR_MATERIAL(FRONT, SPECULAR), then AMBIENT_AND_DIFFUSE, lit
; with light 24's last colour as the specular in venice JIT)
hgl_glmat:
  cmp edx, 6
  jb .out
  push rbx
  sub rsp, 32
  mov rbx, rcx
  call ogl
  mov r8, [gcur]
  mov eax, [rbx]
  cmp eax, 0x405
  je .back
  lea rcx, [r8 + gls.mat]
  call .one
  cmp dword [rbx], 0x408
  jne .done
.back:
  lea rcx, [r8 + gls.bmat]
  call .one
.done:
  call lmc_put
  add rsp, 32
  pop rbx
.out:
  ret
.one:                                             ; (rcx: a material, rbx: the words; every entry
  lea r9, [mt_tab]                                ; for the pname: AMBIENT_AND_DIFFUSE has two)
.e:
  movzx eax, word [r9]
  test eax, eax
  jz .ret
  cmp eax, [rbx + 4]
  jne .next
  lea rdx, [rbx + 8]                              ; the four values
  call ml_put
  cmp byte [r9 + 5], MLR_SHINE                    ; (the GEs build the material's specular
  jne .next                                       ; table here, sub_FFEDADC8 -> sub_FFE9A370, for
  lea rax, [r8 + gls.mat]                         ; ftrunc(x + 1/2) unless the last one built:
  xor edx, edx                                    ; after any shininess the table is built, the
  cmp rcx, rax                                    ; first in a context -1 (hgl_colormode))
  setne dl
  bts dword [r8 + gls.gtab], edx
.next:
  add r9, ML_SIZE
  jmp .e
.ret:
  ret

; u.lo 79 (6 words): glLightfv(light, pname, 4 floats): light 0x4000 + i; AMBIENT 0x1200, DIFFUSE
; 0x1201, SPECULAR 0x1202, POSITION 0x1203 and SPOT_DIRECTION 0x1204 (into eye space by the
; modelview current now, as GL says: a direction by its 3 x 3, as hgl_light), SPOT_EXPONENT 0x1205,
; SPOT_CUTOFF 0x1206 (degrees: its cosine, -2 for 180), CONSTANT / LINEAR / QUADRATIC_ATTENUATION
; 0x1207-0x1209, into the light's record (LT_WORDS: gl.vert)
hgl_gllight:
  cmp edx, 6
  jb .out
  push rbx
  push rsi
  sub rsp, 40
  mov rsi, rcx
  call ogl
  mov eax, [rsi]
  sub eax, 0x4000
  cmp eax, 8
  jae .done
  mov r8, [gcur]
  imul eax, eax, LT_WORDS * 4
  lea rbx, [r8 + gls.lights + rax]
  lea r9, [lt_tab]
  mov eax, [rsi + 4]
  call ml_find
  test r9, r9
  jz .done
  movzx eax, byte [r9 + 5]
  test eax, eax
  jnz .rule
  mov rcx, rbx
  lea rdx, [rsi + 8]                              ; the four values
  call ml_put
  jmp .done
.rule:
  movzx ecx, byte [r9 + 2]                        ; rbx: the entry's words in the light
  lea rbx, [rbx + rcx*4]
  cmp eax, MLR_DIR
  je .sdir
  ja .cut
  call vtop                                       ; the position: M p (w = 0: M's 3 x 3 d, w 0)
  MV 3, xmm0, xmm1, rsi + 8, rax
  test dword [rsi + 20], 0x7fffffff
  jz .dir
  vbroadcastss xmm1, [rsi + 20]
  vmulps xmm1, xmm1, [rax + 48]
  vaddps xmm0, xmm0, xmm1
  jmp .pos
.dir:
  vxorps xmm1, xmm1, xmm1
  vblendps xmm0, xmm0, xmm1, 1000b
.pos:
  vmovups [rbx], xmm0
  jmp .done
.sdir:
  call vtop                                       ; the spot direction: M's 3 x 3 d
  MV 3, xmm0, xmm1, rsi + 8, rax
  vmovss [rbx], xmm0
  vextractps [rbx + 4], xmm0, 1
  vextractps [rbx + 8], xmm0, 2
  jmp .done
.cut:
  vmovss xmm0, [rsi + 8]
  vucomiss xmm0, [f_180]                          ; the cutoff: its cosine, or -2 for 180
  jae .nospot
  vcvtss2sd xmm0, xmm0, xmm0
  vmulsd xmm0, xmm0, [d_rad]
  vmovsd [rsp + 32], xmm0
  fld qword [rsp + 32]
  fcos
  fstp dword [rbx]
  jmp .done
.nospot:
  mov dword [rbx], 0xc0000000
.done:
  add rsp, 40
  pop rsi
  pop rbx
.out:
  ret

; u.lo 81 (5 words): glLightModeli(v)(pname, 4 integers; glLightModeli pads with 0s, bt2: {0x0B52,
; 1, 0, 0, 0}): converted as the release's cp.u converts them (gl_icv), then as glLightModelfv
; (hgl_gllmf): AMBIENT 0x0B53, LOCAL_VIEWER 0x0B51, TWO_SIDE 0x0B52
hgl_gllm:
  cmp edx, 5
  jb .out
  sub rsp, 56
  mov eax, [rcx]
  mov [rsp + 32], eax
  vcvtdq2ps xmm0, [rcx + 4]
  call gl_icv
  vmovups [rsp + 36], xmm0
  lea rcx, [rsp + 32]
  mov edx, 5
  call hgl_gllmf
  add rsp, 56
.out:
  ret

; u.lo 56 (2 words): glColorMaterial(face, mode): the material parameter COLOR_MATERIAL puts the
; current colour into (EMISSION 1, AMBIENT 2, DIFFUSE 3, SPECULAR 4, AMBIENT_AND_DIFFUSE 5: gl.vert's
; lmcolor modes; both faces' (GUESS for FRONT or BACK alone); the material keeps the last colour
; afterwards, as GL says (lmc_put)
hgl_glcm:
  cmp edx, 2
  jb .out
  push rbx
  sub rsp, 32
  mov rbx, rcx
  call ogl
  mov r8, [gcur]
  mov eax, [rbx]                                  ; the face
  mov [r8 + gls.glcmface], eax
  mov eax, [rbx + 4]
  xor ecx, ecx
  cmp eax, 0x1600
  je .e
  cmp eax, 0x1200
  je .a
  cmp eax, 0x1201
  je .d
  cmp eax, 0x1202
  je .s
  cmp eax, 0x1602
  jne .done
  mov ecx, 5
  jmp .set
.e:
  mov ecx, 1
  jmp .set
.a:
  mov ecx, 2
  jmp .set
.d:
  mov ecx, 3
  jmp .set
.s:
  mov ecx, 4
.set:
  mov [r8 + gls.glcmf], ecx
  cmp dword [r8 + gls.glcmon], 0
  je .done
  mov [r8 + gls.lmc], ecx
  call lmc_put
.done:
  add rsp, 32
  pop rbx
.out:
  ret

; u.lo A5 (3 words): glStencilFunc(func, ref, mask): func GL_NEVER 0x200 .. GL_ALWAYS 0x207, into
; the raster's 0x8003 word (re-raster.md: mask << 24 | ref << 16 | func - 0x200, the ops kept)
hgl_glsfunc:
  cmp edx, 3
  jb .out
  mov r8, [gcur]
  mov eax, [r8 + gls.sword]
  and eax, 0x0000fff8
  mov edx, [rcx]
  and edx, 7
  or eax, edx
  mov edx, [rcx + 4]
  movzx edx, dl
  shl edx, 16
  or eax, edx
  mov edx, [rcx + 8]
  shl edx, 24
  or eax, edx
  mov [r8 + gls.sword], eax
.out:
  ret

; u.lo A6 (3 words): glStencilOp(fail, zfail, zpass): GL_KEEP 0x1E00, GL_ZERO 0, GL_REPLACE 0x1E01,
; GL_INCR 0x1E02, GL_DECR 0x1E03, GL_INVERT 0x150A as IRIS GL's ST_* (0 keep, 1 zero, 2 replace,
; 3 incr, 4 decr, 5 invert) into 0x8003's bits 5:3, 8:6, 11:9 (re-raster.md)
hgl_glsop:
  cmp edx, 3
  jb .out
  mov r8, [gcur]
  mov r9d, [r8 + gls.sword]
  and r9d, ~0xff8
  mov eax, [rcx]
  call .st
  shl eax, 3
  or r9d, eax
  mov eax, [rcx + 4]
  call .st
  shl eax, 6
  or r9d, eax
  mov eax, [rcx + 8]
  call .st
  shl eax, 9
  or r9d, eax
  mov [r8 + gls.sword], r9d
.out:
  ret
.st:                                              ; (eax: GL's op -> ST_*; unknown: keep)
  cmp eax, 0x150A
  je .inv
  test eax, eax
  jz .zero
  sub eax, 0x1E00
  cmp eax, 3
  ja .keep
  jz .decr
  cmp eax, 0
  je .ret                                         ; (KEEP 0)
  inc eax                                         ; REPLACE 1 -> 2, INCR 2 -> 3
.ret:
  ret
.decr:
  mov eax, 4
  ret
.inv:
  mov eax, 5
  ret
.zero:
  mov eax, 1
  ret
.keep:
  xor eax, eax
  ret

; u.lo 8A (1 word): glClearStencil(s): the stencil glClear writes
SETF hgl_glsclr, gls.sclr, AND, 0xff

; u.lo A4 (4 words): glColorMask(r, g, b, a): the mask as a Tri's [25..26], R | G << 16 and B | A <<
; 16 (all on: none; the alpha's lane the alpha planes', 0x800E bits 31:20: docs/re-raster.md
; "Destination alpha")
hgl_glcmask:
  cmp edx, 4
  jb .out
  mov r8, [gcur]
  xor eax, eax                                    ; the four flags, as glGet reads them back
  cmp dword [rcx], 0
  setne al
  xor r9d, r9d
  cmp dword [rcx + 4], 0
  setne r9b
  lea eax, [rax + r9*2]
  xor r9d, r9d
  cmp dword [rcx + 8], 0
  setne r9b
  lea eax, [rax + r9*4]
  xor r9d, r9d
  cmp dword [rcx + 12], 0
  setne r9b
  lea eax, [rax + r9*8]
  mov [r8 + gls.glwm], eax
  xor eax, eax
  xor edx, edx
  cmp dword [rcx], 0
  je .r
  or eax, 0xfff
.r:
  cmp dword [rcx + 4], 0
  je .g
  or eax, 0xfff << 16
.g:
  cmp dword [rcx + 8], 0
  je .b
  mov edx, 0xfff
.b:
  cmp dword [rcx + 12], 0
  je .a
  or edx, 0xfff << 16
.a:
  cmp eax, 0x0fff0fff
  jne .some
  cmp edx, 0x0fff0fff
  jne .some
  xor eax, eax                                    ; (all on: no mask)
  xor edx, edx
  jmp .set
.some:
  or eax, 0x80000000
.set:
  mov [r8 + gls.cmask], eax
  mov [r8 + gls.cmask + 4], edx
.out:
  ret

; u.hi 00 (1 word): IRIS GL's RGBwritemask / wmpack, 0xAABBGGRR: each byte a channel's mask, to the
; raster's 12 bits as m << 4 with the low 4 set if bit 0 is (hle-irisgl.md "Write masks", INFERRED
; by injection; the alpha's byte too, 0x800E bits 31:20, 2026-12-06: wmpack(0x0FFFFFFF) 0x0FF),
; into glColorMask's place (gls.cmask: all on none; all off no colour buffer, the depth still
; written).  recc2's projtex lays its depth down under wmpack(0), then draws its passes with
; zfunction EQUAL and blending
hgl_wmpack:
  test edx, edx
  jz .out
  mov r8, [gcur]
  mov r9d, [rcx]
  xor eax, eax                                    ; eax: R | G << 16, edx: B | A << 16
  xor edx, edx
  xor ecx, ecx
.ch:
  FIELD r10d, r9d, cl, 0xff                       ; (the channel's byte)
  mov r11d, r10d
  shl r11d, 4
  test r10d, 1
  jz .lo
  or r11d, 15
.lo:
  cmp ecx, 0
  jne .g
  or eax, r11d
  jmp .next
.g:
  cmp ecx, 8
  jne .b
  shl r11d, 16
  or eax, r11d
  jmp .next
.b:
  cmp ecx, 16
  jne .a
  or edx, r11d
  jmp .next
.a:
  shl r11d, 16
  or edx, r11d
.next:
  add ecx, 8
  cmp ecx, 32
  jb .ch
  cmp eax, 0x0fff0fff
  jne .some
  cmp edx, 0x0fff0fff
  jne .some
  xor eax, eax                                    ; (all on: no mask)
  xor edx, edx
  jmp .set
.some:
  or eax, 0x80000000
.set:
  mov [r8 + gls.cmask], eax
  mov [r8 + gls.cmask + 4], edx
.out:
  ret

; u.lo A2 (2 words): glBlendFunc(sfactor, dfactor), GL's enums as raster.c's BF_* numbers
; (gl_bfac); it blends with BLEND on and COLOR_LOGIC_OP off, the equation one with factors
; (6.5.22's sub_FFEDDAB0; frag_lop, above).  The words' order is the API's (INFERRED: bt2's
; glass sphere sends {0x303, 0x302}; read the other way round, 11,396 of its pixels differ from the
; JIT's by more than 256 / 4095, against 2,767)
hgl_glbf:
  cmp edx, 2
  jb .out
  push rbx
  sub rsp, 32
  mov rbx, rcx
  call ogl
  mov eax, [rbx]
  call gl_bfac
  test eax, eax
  js .done
  mov ecx, eax
  mov eax, [rbx + 4]
  call gl_bfac
  test eax, eax
  js .done
  shl eax, 4
  or ecx, eax
  mov r8, [gcur]
  mov eax, [r8 + gls.glbf]
  and eax, 0x700
  or eax, ecx
  mov [r8 + gls.glbf], eax
  and eax, 0x700                                  ; (MIN 3 and MAX 4 have none)
  cmp eax, 0x300
  jae .done
  cmp dword [r8 + gls.rgb], 0
  je .done
  cmp dword [r8 + gls.glbon], 0
  je .done
  mov eax, [r8 + gls.clopon]
  or eax, [r8 + gls.glleq]
  jnz .done
  call frag_blend
.done:
  add rsp, 32
  pop rbx
.out:
  ret

; u.lo A3 (1 word): glBlendEquationEXT(mode): FUNC_ADD 0x8006, MIN 0x8007, MAX 0x8008,
; FUNC_SUBTRACT 0x800A, FUNC_REVERSE_SUBTRACT 0x800B as raster.c's BE_* (0 add, 3 min, 4 max, 1
; subtract, 2 reverse subtract), LOGIC_OP 0x0BF1 (EXT_blend_logic_op: glleq, the factors and the
; equation before kept).  A new one takes over at once with BLEND on, COLOR_LOGIC_OP on or not
; (6.5.22's sub_FFEDDEC0; frag_lop, above)
hgl_glbeq:
  test edx, edx
  jz .out
  mov r8, [gcur]
  mov edx, [r8 + gls.glbf]                        ; edx the factors and equation from now on, r9d
  mov r9d, 1                                      ; whether it is LOGIC_OP
  mov eax, [rcx]
  cmp eax, 0x0BF1
  je .new
  xor r9d, r9d
  sub eax, 0x8006
  cmp eax, 5
  ja .out
  lea rcx, [gl_beq]
  movzx eax, byte [rcx + rax]
  cmp eax, 0xff
  je .out
  shl eax, 8
  movzx edx, dl
  or edx, eax
.new:
  cmp r9d, [r8 + gls.glleq]
  jne .put
  cmp edx, [r8 + gls.glbf]
  je .out
.put:
  mov [r8 + gls.glleq], r9d
  mov [r8 + gls.glbf], edx
  cmp dword [r8 + gls.rgb], 0
  je .out
  cmp dword [r8 + gls.glbon], 0
  jne frag_blend
.out:
  ret

; gl_bfac(eax = GL's blend factor) -> eax = raster.c's BF_* (0 zero, 1 one, 2 / 3 the source colour,
; 4 / 5 the source alpha, 6 / 7 the destination alpha, 8 / 9 the destination colour, 10 saturate,
; 11 / 12 the constant colour, 13 / 14 its alpha), or -1
gl_bfac:
  cmp eax, 1
  jbe .ret                                        ; ZERO, ONE
  cmp eax, 0x300
  jb .bad
  cmp eax, 0x308
  ja .k
  sub eax, 0x300 - 2                              ; SRC_COLOR 0x300 .. SRC_ALPHA_SATURATE 0x308
.ret:
  ret
.k:
  sub eax, 0x8001                                 ; CONSTANT_COLOR 0x8001 .. 0x8004
  cmp eax, 3
  ja .bad
  add eax, 11
  ret
.bad:
  mov eax, -1
  ret

; u.lo 9A (2 words): glAlphaFunc(func, ref): func GL_NEVER 0x200 .. GL_ALWAYS 0x207; ref a float
; (GUESS: bt2's is 0), as 8 bits; ALPHA_TEST turns it on (alpha_apply)
hgl_glaf:
  cmp edx, 2
  jb .out
  push rbx
  sub rsp, 32
  mov rbx, rcx
  call ogl
  mov r8, [gcur]
  mov eax, [rbx]
  and eax, 7
  mov [r8 + gls.glaf], eax
  vmovss xmm0, [rbx + 4]
  vxorps xmm1, xmm1, xmm1
  vmaxss xmm0, xmm0, xmm1
  vminss xmm0, xmm0, [f_one]
  vmovss [r8 + gls.glarf], xmm0                   ; (as glGet reads it back)
  vmulss xmm0, xmm0, [f_255]
  vaddss xmm0, xmm0, [f_half]
  vcvttss2si eax, xmm0
  mov [r8 + gls.glaref], eax
  call alpha_apply
  add rsp, 32
  pop rbx
.out:
  ret

; alpha_apply(): the record's alpha test (gls.afunc / aref): OpenGL's while ALPHA_TEST is on, else
; ALWAYS
alpha_apply:
  mov r8, [gcur]
  mov eax, 7
  cmp dword [r8 + gls.glaon], 0
  je .set
  mov eax, [r8 + gls.glaf]
  mov ecx, [r8 + gls.glaref]
  mov [r8 + gls.aref], ecx
.set:
  mov [r8 + gls.afunc], eax
  ret

; u.lo 87 (1 word): glClear(mask): COLOR_BUFFER_BIT 0x4000 (the clear colour into the draw
; buffers), DEPTH_BUFFER_BIT 0x100 (the clear depth, while depth writes are on), STENCIL_BUFFER_BIT
; 0x400 (the clear stencil through the stencil's write mask): one Fill (gfx.inc) over the window,
; or the scissor box while the scissor test is on, not the viewport (GL).  The colour under
; glColorMask (gls.cmask, the Fill's [25..26]: gfx.inc), as GL has it and as the GEs' masked
; writes draw it in venice JIT since 2026-12-04 (docs/re-raster.md "Masked writes": ogl's
; clear_mask in gt3, probe cm1), an index under glIndexMask since 2026-12-05 (clr_mask, probe
; mc1).  COLOR | DEPTH is czclear's in ge.u: GE_OPENGL_CLEAR (6.2's sub_FFEE71D0, 5.3's
; sub_FFEEA730) calls czclear's routine (6.2's sub_FFE859E0, 5.3's sub_FFE849E0), which turns the
; merge flag off and the current plane mask and the depth write mask (6.2's ctx + 0x6D08, 5.3's
; 0x6B68, which the depth fill tests: sub_FFE881C8) all on for its run, so every colour bit and
; the depth are written whatever glColorMask, glIndexMask and glDepthMask (CONFIRMED from both
; releases' code and by injection into gt3 and gt5, 2026-12-05: probe mc1); libGLcore sends the
; mask as the program gives it (__glvenim_Clear).  The depth floor((2 d - 1) zw5 + zw6), the
; depth range's far end 0x7F800000 for 1.0 (bt2's cleared pixels in the JIT's frame).
; ACCUM_BUFFER_BIT 0x200 (ge.u's sub_FFE889C8, with an accumulation buffer, gls.acsize 12 or 24):
; glClearAccum's R, G and B x 4095 (single), truncated, 12 bits each (the GEs' fill masks them:
; a negative one two's complement), the accumulators' value: acc_emit's operation 6, after the
; Fill; a 24-bit buffer's, f x 8388607 + 8388608 in single precision, truncated (INFERRED from the
; GEs' fills, by injection into gt6: 0.5 0xC00000, -0.25 0x600000, 1 0xFFFFFF, -1 1, 0.999 0xFFDF3A,
; -0.5 0x400000), acc_emit's 24-bit clear (9).
; As ge.u's GE_OPENGL_CLEAR (918's sub_FFEE7210) has it: a bit outside 0x4700 is GL_INVALID_VALUE,
; nothing cleared; in feedback or select mode (its 0x3310 & 0x1800) nothing is cleared (fb3, by
; injection into bt2: no raster word; IRIS GL's clear and acbuf draw in either mode, fbi3)
hgl_glclear:
  push rbx
  push rsi
  push rdi
  sub rsp, 64
  test edx, edx
  jz .out
  mov edi, [rcx]
  call ogl
  call rec_flush
  mov rbx, [gcur]
  test edi, ~0x4700
  jz .mask
  mov ecx, 0x501
  call gl_seterr
  jmp .out
.mask:
  mov eax, [rbx + gls.fb]
  or eax, [rbx + gls.sel]
  jnz .out
  mov rsi, [grec_ptr]
  xor eax, eax
  mov ecx, DRAW_WORDS
.z:
  mov [rsi + rcx*4 - 4], eax
  dec ecx
  jnz .z
  xor eax, eax                                    ; the box: the window (the scissor box), on the
  xor edx, edx                                    ; screen
  mov ecx, [rbx + gls.ww]
  dec ecx
  mov r9d, [rbx + gls.wh]
  dec r9d
  cmp dword [rbx + gls.glscon], 0
  je .win
  cmp eax, [rbx + gls.glsc]
  cmovl eax, [rbx + gls.glsc]
  cmp edx, [rbx + gls.glsc + 4]
  cmovl edx, [rbx + gls.glsc + 4]
  cmp ecx, [rbx + gls.glsc + 8]
  cmovg ecx, [rbx + gls.glsc + 8]
  cmp r9d, [rbx + gls.glsc + 12]
  cmovg r9d, [rbx + gls.glsc + 12]
.win:
  add eax, [rbx + gls.wx]
  add ecx, [rbx + gls.wx]
  add edx, [rbx + gls.wy]
  add r9d, [rbx + gls.wy]
  xor r8d, r8d
  cmp eax, r8d
  cmovl eax, r8d
  cmp edx, r8d
  cmovl edx, r8d
  mov r8d, [g_recfg + recfg.xmax]
  cmp ecx, r8d
  cmovg ecx, r8d
  mov r8d, [g_recfg + recfg.ymax]
  cmp r9d, r8d
  cmovg r9d, r8d
  cmp eax, ecx
  jg .acc
  cmp edx, r9d
  jg .acc
  mov [rsi + 1*4], eax
  mov [rsi + 2*4], edx
  mov [rsi + 3*4], ecx
  mov [rsi + 4*4], r9d
  mov dword [rsi], DRAW_FILL
  call clipt
  mov [rsi + draw_t.wid], eax
  call buffers
  test eax, eax
  js .acc
  mov [rsi + draw_t.buf], eax
  xor ecx, ecx                                    ; [8]: what the Fill writes
  test edi, 0x4000                                ; the colour: the clear colour (index or RGB)
  jz .nocol
  cmp eax, 3
  je .nocol
  cmp dword [rbx + gls.rgb], 0
  je .ci
  xor r10d, r10d                                  ; GE_OPENGL_CLEAR's (ge.u FFEEA854): each of
.cc:                                            ; R, G, B, A in [0, 1] (as u.lo 88 keeps them)
  vmovss xmm0, [rbx + gls.ccol + r10*4]           ; x 4095 + 1/2, truncated, in double
  vxorps xmm1, xmm1, xmm1
  vmaxss xmm0, xmm0, xmm1
  vminss xmm0, xmm0, [f_one]
  vcvtss2sd xmm0, xmm0, xmm0
  vmulsd xmm0, xmm0, [d_c4095]
  vaddsd xmm0, xmm0, [d_half]
  vcvttsd2si eax, xmm0
  cmp r10d, 3                                     ; (A: [17] << 4, the alpha planes': 0.375 ->
  je .ca                                          ; 0x600, INFERRED 2026-12-06 by injection into
  mov [rsi + 5*4 + r10*4], eax                    ; gt3, the GEs' fill)
  inc r10d
  jmp .cc
.ca:
  shl eax, 4
  mov [rsi + draw_t.a], eax
  jmp .cmask
.ci:
  vmovss xmm0, [rbx + gls.ccol]
  vaddss xmm0, xmm0, [f_half]
  vcvttss2si eax, xmm0
  and eax, 0xfff
  mov [rsi + 5*4], eax
  mov dword [rsi + draw_t.a], 1
.cmask:
  mov eax, edi                                    ; under glColorMask or glIndexMask (the Fill's
  and eax, 0x4100                                 ; mask, 0: none), but COLOR | DEPTH: every bit
  cmp eax, 0x4100                                 ; (ge.u's combined fill)
  je .col
  call clr_mask
  jmp .col
.nocol:
  mov ecx, 2                                      ; (no colour)
.col:
  test edi, 0x100                                 ; the depth: under glDepthMask, but COLOR | DEPTH
  jz .nodepth                                     ; writes it whatever the mask (ge.u's combined
  test edi, 0x4000                                ; fill)
  jnz .zw
  cmp dword [rbx + gls.zwr], 0
  je .nodepth
.zw:
  or ecx, 5
  vmovss xmm0, [rbx + gls.cdepth]
  vaddss xmm0, xmm0, xmm0                         ; (2 d - 1) zw5 + zw6
  vsubss xmm0, xmm0, [f_one]
  vmulss xmm0, xmm0, [rbx + gls.zw5]
  vaddss xmm0, xmm0, [rbx + gls.zw6]
  vroundss xmm0, xmm0, xmm0, 1
  vcvttss2si eax, xmm0
  mov [rsi + 9*4], eax
.nodepth:
  test edi, 0x400                                 ; the stencil, through its write mask
  jz .nosten
  or ecx, 8
  mov eax, [rbx + gls.swm]
  movzx eax, al
  shl eax, 8
  mov edx, [rbx + gls.sclr]
  movzx edx, dl
  or eax, edx
  mov [rsi + 10*4], eax
.nosten:
  cmp ecx, 2                                      ; (nothing to write)
  je .acc
  mov [rsi + 8*4], ecx
  mov rcx, rsi
  mov edx, 1
  call hle_put
  call ms_clear                                   ; (multisampled: the samples' depth, stencil)
.acc:
  test edi, 0x200                                 ; the accumulation buffer
  jz .out
  mov r8, [gcur]
  mov eax, [r8 + gls.acsize]
  cmp eax, 12
  je .acv
  cmp eax, 24
  jne .out
.acv:
  vmovups xmm0, [r8 + gls.cacc]
  cmp eax, 24
  je .acv24
  vmulps xmm0, xmm0, [f4_af4095]
  vcvttps2dq xmm0, xmm0
  vpand xmm0, xmm0, [i4_acfff]
  vmovdqu [rsp + 32], xmm0
  mov ecx, 6
  lea r8, [rsp + 32]
  call acc_emit
  jmp .out
.acv24:                                           ; (a 24-bit buffer's: f x 8388607 + 8388608 in
  vmulps xmm0, xmm0, [f4_a24m]                    ; single precision, truncated, in 0..0xFFFFFF)
  vaddps xmm0, xmm0, [f4_a24a]
  vxorps xmm1, xmm1, xmm1
  vmaxps xmm0, xmm0, xmm1
  vminps xmm0, xmm0, [f4_a24x]
  vcvttps2dq xmm0, xmm0
  vmovdqu [rsp + 32], xmm0
  mov dword [rsp + 44], 0
  mov ecx, 0x109
  lea r8, [rsp + 32]
  call acc_emit
.out:
  add rsp, 64
  pop rdi
  pop rsi
  pop rbx
  ret

PIPE_STATE_FITS PS_HLEGL
