;
; hle.asm - venice HLE: the RealityEngine's FIFO commands carried out directly (docs/re-hle.md)
;
; ════════════════════════════════════════════════════════════════════════════════════════════════
;  Two ways to run the pipe behind the MPG (Ty, 2026-11-27; docs/re-hle.md):
;    venice JIT  the guest's own cp.u and ge.u, translated (gfx/cp.asm, gfx/i860jit.asm), the
;                GEs' output decoded at the Triangle Bus (gfx/raster.asm): every image the HLE
;                doesn't know, and every image with b2r --jit; getest's default
;    venice HLE  this file: each command a program stores to the FIFO is decoded here and
;                carried out directly, the drawing by the GPU's 3D pipeline: B2R's default
;                since 2026-11-29 (Ty)
;  g_hle = 1 turns the HLE on (B2R's default, --jit off; getest: GETEST_HLE=1).  It has the
;  pipe (g_hle_on = 1) only for a cp.u / ge.u pair it knows (ucode_vers: the IRIX releases it has
;  been checked on), told apart by their lengths and hashes (Ty, 2026-11-29: "match CP and GE
;  microcode lengths and hashes"):
;    - gfx/pipe.asm hashes each CP image as its p.hi F7 loads write it (hle_cpnew, hle_cpword),
;      and ge.u as gfxinit's p.hi 05 loads bring it, from p.hi 03 (GE_BOOTSTRAP) on (hle_ucode);
;    - at the first command after the CP loads, hle_image looks the CP image up.  If it is one of
;      ucode_vers', the pipe holds (g_hle_on = 2): gfxinit's bootstrap, p.hi 01, 03 and the
;      p.hi 05 loads, is kept by gfx/pipe.asm, not carried out (the HLE does nothing with it);
;    - at GE_GOTO (p.hi 04) hle_ucode looks the pair up.  A known pair: that release's settings
;      are made (ver_apply), the kept entries go to the HLE, and it has the pipe.  Anything else:
;      they go to the JIT, which then runs as if nothing had been kept.
;  Every other image runs on the JIT, which carries it out exactly: the PROM's and the kernel's
;  textport image, the diagnostics', and a GL image of a release not in ucode_vers (logged with
;  its length and hash).
;
;  Phase 0 (2026-11-27): the decoder.  Phase 1: the host protocol, what the GEs tell the host
;  through their MPG-side stores (docs/re-hle.md "What the GEs tell the host"), made as ge.u makes
;  them, store for store, through g_pipe_mpg (sys/mpg.asm mpg_gef_store):
;    - the kernel's messages: kmap's ALIVE and PRINTF (p.hi 0B), and any p.hi 0A asks for;
;    - the contexts: the light save (p.hi 15, FE), activation (p.hi 16), and a user command a
;      light save cuts short, kept and finished after p.hi FD (cmd_end, h_resume);
;    - the DG2: display IDs, colormaps, window IDs' display modes, the swap's retrace id.
;  Then the drawing: X's (phase 2, gfx/hlex.asm), IRIS GL's (phase 3) and OpenGL's (phase 4, both
;  gfx/hlegl.asm, onto the Vulkan pipeline), and in phase 5 their readbacks and IRIS GL's picking.
;  docs/re-hle.md "What it carries out" and "What it doesn't carry out yet" have the state.
;
;  The Onyx's RealityEngine2 (g_fcg; docs/re-hle.md "The Onyx's RealityEngine2").  Its fcg_cp.u and
;  fcg_ge.u are built from the Crimson's sources, so every command means the same; but
;    - the commands have other numbers: hle_tag gives the Crimson's, by which everything here knows
;      them (fcg_tags, gfx/hlefcg.inc), and a few other word counts (fcg_words), as there is no
;      p.hi FC: a stream's data are always more words of the command itself;
;    - the GEs' registers have other numbers (mpgw), and memory is reached by I/O addresses instead
;      of page lists (odma_to, pages);
;    - a context switch saves more: the FCG's own state and the words it still held come with p.hi
;      15 (h_lsave) and go to the kernel with p.hi FE (h_idmacnt).  It can interrupt any user
;      command at any word, a stream too, and p.hi FD puts that one back in progress (cmd_end,
;      suspend, h_resume).  No other privileged command lets an interrupted one go on (CONFIRMED:
;      fcg_cp.u 6.5 writes RESTART nowhere else).
;  Every release's fcg_ge.u has its build's date in it, at GE_STAMP: that load isn't hashed, so one
;  entry of ucode_vers knows IRIX 6.5.5's to 6.5.30's (hle_ucode).
;
;  The decoder.  A FIFO entry is (tag, word), tag 0 a data word (docs/re-mpg.md).  The CP takes
;  a command's words as its handler POPs them (docs/re-cp.md, gfx/cp.asm cp_run):
;    - a store to a tag (not 0) is a command; its own word is the command's first word, the data
;      words after it the rest;
;    - a data word that reaches an idle CP is a command in-band: its low 10 bits are the tag, and
;      the word itself is the dispatch's, not one of the command's: the handler takes the words
;      after it.  OpenGL sends most of its immediate mode this way (bt2: every vertex3f, color4f
;      and normal3f), and the kernel's context restore arrives so (p.hi 19, by IDMA).
;  So where a command's words end must be known exactly, or the next in-band header is taken for
;  a word (or a word for a header).  cmd_table gives each tag its count:
;    N       N words (with an in-band command, N words after its header)
;    W_TAG   every data word up to the next tagged store, carried out when that comes.  Only for
;            commands that are always sent by stores, draw nothing by themselves or are always
;            followed by one (X's colormaps, a glBitmap), and those whose count isn't known
;    W_CNT   a count of the command's own, (b, k): b words and as many as word k says.  The images:
;            X's (PutImage, its 1-bit images and glyphs) and GL's.  Carried out at the last of
;            them; any data word after it is dropped, up to the next tagged store, where the CP's
;            handlers stay too (docs/re/hle-x.md "Streams end at the next command").  Until
;            2026-12-10 they were W_TAG, and one that nothing followed waited: the toolchest's Help
;            icon, the last thing X draws on a quiet desktop, stayed missing (rm2's trace)
;    W_FC    p.hi FC: an own word of 0 (the kernel's, before a context restore) is 32 words, the
;            restore's first word then in-band; 1 (the kernel's, before other input DMAs) is W_TAG
;  A tag the table doesn't have is logged once and taken as W_TAG.  A tagged store that comes
;  before a command has its N words ends it: a privileged one suspends a user command (cmd_end),
;  anything else cuts it short, logged once per tag (docs/re-cp.md "The context switch").  One
;  that comes before a W_CNT command's last word has it carried out with the words it has.
;
;  Where the counts come from (tools/re/hlecmds.py writes cmd_table's lines; re-run it, don't edit
;  them):
;    traced    repipe --cmdseq over the trace corpus's GL era: the words the CP's own handlers took
;    commands.md   the older traces' counts in docs/re/commands.md
;    senders   the stores in the sender's listing (docs/re/opengl.md, irisgl.md, xserver.md,
;              gfxinit.md), when every sender agrees and none has a branch inside its run
;  The check: getest -t trace with GETEST_HLE=1 and GETEST_HLESEQ=FILE writes every command in
;  repipe --cmdseq's form ("n state tag flags words...", state 00, flags i for in-band), and
;  tools/re/hleseq.py compares it with repipe's over the GL era (docs/re-hle.md "The decoder's check").
; ════════════════════════════════════════════════════════════════════════════════════════════════
;

%include "gfx.inc"
%include "hostcpu.inc"
%include "short.inc"                              ; (sys/: shorter instructions)
%include "logf.inc"                               ; (sys/: LOG)

default rel
bits 64

extern log_str, log_hex32, log_hex8, log_hex64, log_dec, log_nl, log_flush
extern os_write                                   ; (sys/osutil.asm)
extern g_pipe_mpg                                 ; (gfx/pipe.asm: where the GEs' MPG-side stores go)
extern g_fcg                                      ; (gfx/pipe.asm: 1: the Onyx's pipes, behind an FCG)
extern os_valloc, os_vfree                        ; (sys/osutil.asm)
extern raster_put                                 ; (gfx/raster.asm: records at the draw list's end)
extern raster_tex_words                           ; (gfx/raster.asm: words into texture memory)
PIPE_EXTERN g_recfg                               ; (gfx/vof.asm: the configuration, gfx.inc recfg)
PIPE_EXTERN g_pipe_pos                            ; (gfx/pstat.asm)
extern hx_screen, hx_gcload, hx_gcsel, hx_gcover, hx_scissor, hx_box1, hx_box4, hx_rect1, hx_rect4
extern hx_wplanes, hx_stload, hx_stsel, hx_span1, hx_span4, hx_point1, hx_point8, hx_pointrel
extern hx_pointabs, hx_line, hx_text, hx_textbg, hx_glyph, hx_bitmap, hx_arc, hx_pixmode
extern hx_rgbmode, hx_copy, hx_image, hx_go, hx_rdrect, hx_read, hx_glyphend, hx_init   ; (gfx/hlex.asm: X's drawing)
extern hgl_init, hgl_bank, hgl_initctx, hgl_newctx, hgl_window, gl_own ; (gfx/hlegl.asm: IRIS GL)
extern hgl_bgn, hgl_end, hgl_pclos, hgl_swaptmesh, hgl_v2f, hgl_v3f, hgl_v4f, hgl_v2i, hgl_v3i
extern hgl_fogon, hgl_fogdef, hgl_glfogf, hgl_glfogi, hgl_depthcue, hgl_rgbrange
extern hgl_c3f, hgl_c4f, hgl_cpack, hgl_color, hgl_colorf, hgl_c3i
extern hgl_shademodel, hgl_face, hgl_subpixel, hgl_concave, hgl_zbuffer, hgl_zfunction, hgl_zwritemask
extern hgl_blendcolor
extern hgl_copy, hgl_cpgo, hgl_cpzoom, hgl_gethist, hgl_getmm
extern hgl_n3f, hgl_t2f, hgl_t3f, hgl_t1f, hgl_t2i, hgl_t1i, hgl_lighting, hgl_nmode, hgl_lmcolor, hgl_material, hgl_backmaterial
extern hgl_unbindback, hgl_lmodel, hgl_light, hgl_unbindlight
extern hgl_loadmatrix, hgl_multmatrix, hgl_mmode, hgl_translate, hgl_scale, hgl_push, hgl_pop
extern hgl_rotx, hgl_roty, hgl_rotz, hgl_viewport, hgl_scrmask, hgl_colormode, hgl_loadbanks
extern hgl_linewidth, hgl_pntsize, hgl_clear, hgl_blendfunction
extern hgl_linesmooth, hgl_pntsmooth, hgl_polysmooth, hgl_glhint, hgl_eflag, hgl_mspnt
extern hgl_sphmode, hgl_sphcolor, hgl_sphdraw
extern hgl_texload, hgl_texmore, hgl_texbind, hgl_notex, hgl_texflush, raster_gl_tex, hgl_glcullface, hgl_glfrontface, hgl_acbuf, hgl_acsize, hgl_cv
extern hgl_gltexenv, hgl_gltexparam, hgl_glteximg0
extern hgl_selmode, hgl_initnames, hgl_loadname, hgl_pushname, hgl_popname
extern hgl_glrmode, hgl_glfbtype, hgl_gldrawother, hgl_glpass, hgl_feedback, hgl_passthru, hgl_flush
extern hgl_cmov, hgl_strbgn, hgl_char, hgl_strend, hgl_nv
extern hgl_rp2f, hgl_rp2i, hgl_rp3f, hgl_rp3i, hgl_rp4f, hgl_rp4i, hgl_bitmap, hgl_bmend, hgl_bitmapaf
extern hgl_glstipple, hgl_wmpack, hgl_clipdef, hgl_clipon
extern hgl_evdef, hgl_evpt2, hgl_evpt3, hgl_evpt4, hgl_evbgn, hgl_evend, hgl_evc2
extern hgl_evdef1, hgl_evdis, hgl_evpt1, hgl_evc1
extern hgl_logicop, hgl_gllogicop, hgl_lstyle, hgl_lsrepeat, hgl_gllstip, hgl_glpmode
extern hgl_v2s, hgl_v2sl, hgl_v3s, hgl_v3sl, hgl_v4s, hgl_v4sl, hgl_v2d, hgl_v3d, hgl_v4d
extern hgl_c4i, hgl_c3s, hgl_c3sl, hgl_c4s, hgl_c4sl
extern hgl_t3i, hgl_t2s, hgl_t2sl, hgl_t3s, hgl_t3sl, hgl_t4s, hgl_t4sl, hgl_t2d, hgl_t3d, hgl_t4d
extern hgl_pattern, hgl_patton, hgl_afunction, hgl_polymode, hgl_texreg, hgl_curmat, hgl_vmat, hgl_getcolor
extern hgl_xtab, hgl_xsend, hgl_tlwords, hgl_tlsend
extern hgl_pmat, hgl_tmat, hgl_gpos, hgl_cpos, hgl_scrbox, hgl_rdspan
extern hgl_movef, hgl_movei, hgl_drawf, hgl_drawi, hgl_rmvf, hgl_rmvi, hgl_rdrf, hgl_rdri
extern hgl_pmvf, hgl_pmvi, hgl_rpmvf, hgl_rpmvi, hgl_pdrf, hgl_pdri, hgl_rpdrf, hgl_rpdri, hgl_curveit
extern hgl_tgon, hgl_tgdef, hgl_wpix, hgl_rectw, hgl_lrect, hgl_pixmode, hgl_rdmode, hgl_stencil, hgl_swmask
extern hgl_glcfg, hgl_glbgn, hgl_glc3f, hgl_glc4f, hgl_glrot, hgl_glvp, hgl_glsc, hgl_glena
extern hgl_gldis, hgl_glmat, hgl_gllight, hgl_gllm, hgl_glcm, hgl_glsfunc, hgl_glsop, hgl_glsclr
extern hgl_glcmask, hgl_glbf, hgl_glbeq, hgl_glaf, hgl_glclear, hgl_tcdef, hgl_tcgo, hgl_dispoly
extern hgl_ms, hgl_mspat, hgl_mslay, hgl_glsmask
extern hgl_poffset, hgl_hist, hgl_minmax, hgl_convpar
extern hgl_glbank, hgl_gldb, hgl_gldr, hgl_glcval, hgl_glcdep, hgl_gllmf, hgl_glcolx, hgl_glrectf, hgl_glrecti
extern hgl_glindexi, hgl_glindexf, hgl_glpusha, hgl_glpopa, hgl_imask, hgl_cimax, hgl_auxplanes
extern hgl_rectzoom, hgl_lrectf, hgl_pixxfer, hgl_unpack, hgl_pmset, hgl_pmdata, hgl_pminit
extern hgl_glerrrec, hgl_glerr, hgl_glstip, hgl_glclip, hgl_glcur, hgl_gllget, hgl_glmget
extern hgl_gltgget, hgl_glget
extern hgl_gltexgen, hgl_glrb, hgl_t4f, hgl_t4i, hgl_v4i, hgl_n3i, hgl_n3s, hgl_n3b
extern hgl_glmati, hgl_gllighti
extern hgl_run, hgl_settle                        ; (hle_run)

global g_hle, g_hle_on, g_hle_seq, g_hle_apart, hle_init, hle_image, hle_fifo, hle_run, hle_reset, hle_finish, hle_cut
global g_hle_vf, g_hle_ver, hle_cpnew, hle_cpword, hle_ucode
global g_hle_draw, g_hle_texw, g_hle_tcopy, hle_put
global mpgw                                       ; (gfx/hlegl.asm: picking's hit records)

%define W_TAG   0xffff                            ; cmd_table: the words up to the next tagged store
%define W_FC    0xfffe                            ; cmd_table: p.hi FC's rule (see the header)
%define W_CNT(b, k) (0x8000 | (b) << 8 | (k))     ; cmd_table: b words and the count in word k (k < b)
NEED_TAG        equ 0xffffffff                    ; cur_need for W_TAG: never reached
NEED_OVER       equ 0xfffffffe                    ; cur_need of a W_CNT command carried out: its data
                                                  ; words up to the next tag are dropped
HLE_WMAX        equ (1 << 22) + 64                ; a command's words kept: the Onyx's images and
                                                  ; textures come whole (an RM5's largest level is
                                                  ; 4M words and 39; NC_CMAX)
TAG_NONE        equ 0x3ff                         ; hle_tag: a number the Crimson has nothing for
TAG_LSAVE       equ 0x315                         ; p.hi 15: save the light context
TAG_RESUME      equ 0x3fd                         ; p.hi FD: the interrupted command goes on
GE_STAMP        equ 0xfff0d480                    ; fcg_ge.u's load with the build's date (hle_ucode)
FCG_STATE       equ 7                             ; p.hi 15's first words behind an FCG: its state
RAW_MAX         equ 4096                          ; ... and the most words kept of it (h_lsave)
SEQ_BUF         equ 1 << 20                       ; GETEST_HLESEQ's buffer
RD_WMAX         equ 0x1000                        ; the readback pages' words at most (p.hi 0C's count:
                                                  ; 0x800 on the Crimson, 0x1000 on the Onyx)
DMA_WMAX        equ 1 << 23                       ; a DMA read's words at most (p.hi 11's count has 23
                                                  ; bits), and the one past them that overruns
NC_CMAX         equ (1 << 22) + 64                ; a u.hi 5F whose data the kernel's IDMAs bring
                                                  ; (h_texnocopy's nc_cbuf): its words at most, 39
                                                  ; and the data (4M RGBA bytes: twice the texels of
                                                  ; an RM5's largest level, 2^21 of RGBA_8 a bank)
GL_HANDLERS     equ 64                            ; hle_image: distinct u.lo handlers of a GL image
FNV_BASIS       equ 0xcbf29ce484222325            ; FNV-1a 64 (fnv_word): the images' hashes
FNV_PRIME       equ 0x100000001b3

; A cp.u / ge.u pair the HLE knows (ucode_vers).  The images as the pipe sees them load: the CP
; image's p.hi F7 loads (each one's address, count and data words: hle_cpword) and ge.u's p.hi 05
; loads (each one's words, the command's own first, since p.hi 03: hle_ucode), as word counts and
; FNV-1a 64 of their bytes, low byte first.  Then what differs between the releases the HLE knows
; (build/re/ucode_versions/REPORT.md "Answer"; docs/re-hle.md "Microcode versions")
struc ver_t
  .name:     resd 1                               ; the release, for the log (its RVA)
  .cp_n:     resd 1                               ; the CP image: its loads' words ...
  .ge_n:     resd 1                               ; ge.u: its loads' words ...
  .cp_h:     resq 1                               ; ... and their hashes
  .ge_h:     resq 1
  .bd:       resd 1                               ; u.lo BD's words (__venice_config)
  .p37:      resd 1                               ; p.hi 37's words (SGI's cp_opengl_validate_bank)
  .flags:    resd 1                               ; VF_* (gfx/gfx.inc)
  .hs:       resd 1                               ; the pages of a GE's memory behind ge.u: the kernel
endstruc                                          ; hands them out (h_kmap's ALIVE)

; VER name, cp words, ge words, cp hash, ge hash, u.lo BD's words, p.hi 37's words, flags, pages
%macro VER 9
  RVA %1
  dd %2, %3
  dq %4, %5
  dd %6, %7, %8, %9
%endmacro

; CMD tag, words: one command's count (see the header), in a word: the tag, and in its upper 6 bits
; the count, or from CMD_PLAIN + 1 on a place in cmd_odd, whose counts CMD_ODDS lists
%assign CMD_PLAIN 48
%macro CMD_ODDS 1-*
  %assign cmd_odds 0
cmd_odd:
  %rep %0
    %assign CMD_ODD_%[cmd_odds] %1
    dw %1
    %assign cmd_odds cmd_odds + 1
    %rotate 1
  %endrep
%endmacro
%macro CMD 2
  %assign %%n %2
  %if %%n > CMD_PLAIN
    %assign %%i 0
    %assign %%n 0
    %rep cmd_odds
      %if CMD_ODD_%[%%i] == (%2)
        %assign %%n CMD_PLAIN + 1 + %%i
      %endif
      %assign %%i %%i + 1
    %endrep
    %if %%n == 0
      %error "CMD_ODDS lacks this count"
    %endif
  %endif
  dw (%1) | %%n << 10
%endmacro

X_TAGS          equ 0x5F7805E6DB                  ; X's handled u.lo C0-FF, bit tag - 0xC0 (hnd_table)
BANKS           equ 16                            ; GE state banks (p.hi 14's word; the 3D load uses 0-3)
SUSP_MAX        equ 256                           ; a suspended command's words (the longest fixed
                                                  ; count is p.hi 19's 156)
%define LC_WORDS 156                              ; the light context after its 0x319 (cp.u's p.hi 19)
LC_OPEN         equ 0x4f50454e                    ; its first word when p.hi 11's buffer is open ("OPEN"),
LC_OPEN_WORDS   equ 4                             ; then the buffer's list, position and count (h_lsave)
VC_KICK_PAD     equ 14                            ; the (0, 0x4c33) VC writes after a DG2 run (ge.u's)

; A GE state bank: where a context's GE-side state lives while the kernel keeps it on the pipe
; (INFERRED from the traces: p.hi 14 {bank} comes before each activation; a context made in bank 0
; is saved to bank 0's pages again when bank 0 is selected later, though other banks' pages came
; in between and its light context holds no pages; SGI names p.hi 37 cp_opengl_validate_bank).
; Its pages (p.hi 0C / 0D / 0E), the context in it (p.hi 16), and a command a light save cut short.
struc bank_t
  .used:     resd 1                               ; 1: a context has been activated in it
  .id:       resd 1                               ; p.hi 16's word (0x12345678 for a new one)
  .pcx_pa:   resd 1                               ; p.hi 0D: the context's kernel page list ...
  .pcx_n:    resd 1
  .lc_pa:    resd 1                               ; p.hi 0E: the light context's page list ...
  .lc_n:     resd 1
  .rm_pa:    resd 1                               ; p.hi 0C: the readback pages (rmap) ...
  .rm_n:     resd 1
  .s_tag:    resd 1                               ; the suspended command (0: none) ...
  .s_inband: resd 1
  .s_have:   resd 1                               ; ... its words so far ...
  .s_need:   resd 1                               ; ... and how many it takes
  .xctx:     resd 1                               ; 1: X's context (its drawing came: cmd_done)
  .pf_n:     resd 1                               ; p.hi 11's count while its buffer is open (0:
                                                  ; none; u.hi 08's rdata page counts too): a read's
                                                  ; pixels go there (dma_read), and the light save
                                                  ; keeps its place (h_lsave)
  .s_raw:    resd 1                               ; the suspended command's number on the pipe
  .s_count:  resd 1                               ; and its cur_count
  .s_mem:    resq 1                               ; its words, when s_words can't hold them (0: in
             resq 1                               ; s_words): os_valloc's
  .s_words:  resd SUSP_MAX
endstruc

section .rdata
s_words:    db " words, hash ", 0
s_v53:      db "IRIX 5.3's cp.u and ge.u", 0
s_v918:     db "IRIX 5.3 + patch 918's cp.u and ge.u", 0
s_v62:      db "IRIX 6.2 + patch 2739's cp.u and ge.u", 0
s_v65:      db "IRIX 6.5.5 to 6.5.30's fcg_cp.u and fcg_ge.u", 0
align 8
; The pairs the HLE knows: each as the pipe hashed it on that release's disks (the log's "GE_GOTO"
; line: build/re's traces for 5.3, a patched 5.3 disk's for 918, the Crimson master's for 6.2),
; u.lo BD's and p.hi 37's words as cp.u takes them (repipe --cmdseq: bt2 4 and 1, rec9 and recc1
; 18 and 3; CONFIRMED), and the pages as ge.u counts them when it starts, from its image's end to
; 0xFFFDD000 without the stack's eight (its ALIVE in getest -r's MPG stores, GETEST_MPGF; CONFIRMED)
ucode_vers:                                       ; (the report's names for the images; the traces)
  VER s_v53,  25940, 225450, 0xc27eb3bb36fd52f1, 0x41b96a1ca8862f31,  4, 1, 0, 28   ; cp10, ge12 (bt2)
  VER s_v918, 26045, 221724, 0x835804626ffdef32, 0x4f262b14df70949a, 18, 3, VF_918, 29  ; cp13, ge19 (rec9)
  VER s_v62,  26042, 197604, 0xeb98d7c33decb7e1, 0x2b8ccdb9ab54a796, 18, 3, VF_918 | VF_TGGET | VF_HGRAM | VF_VP2560 | VF_CMAD | VF_STRCOL | VF_CHECK, 49  ; cp15, ge23 (shad62)
  VER s_v65,  26000, 199512, 0xe4fc95bd045befd5, 0xe871161f91d158b7, 18, 3, VF_918 | VF_TGGET | VF_HGRAM | VF_VP2560 | VF_CMAD | VF_STRCOL | VF_CHECK | VF_GL11, 48  ; the Onyx's (gr5)
ucode_vers_end:
s_region:   db "u.lou.hip.lop.hi"                  ; 4 characters a region (tag >> 8)

; ── the word counts (tools/re/hlecmds.py; see the header) ───────────────────────────────────────
align 4
  CMD_ODDS W_TAG, W_FC, LC_WORDS, W_CNT(9, 6), W_CNT(7, 5), W_CNT(10, 7), W_CNT(8, 6), W_CNT(19, 15), W_CNT(16, 12)
cmd_table:
;@@TABLE (tools/re/hlecmds.py writes the lines from here to the end marker)
  CMD 0x001, 1     ; u.lo 01  pnt, pnt2, pnt2i, pnt2s +2         traced
  CMD 0x002, 1     ; u.lo 02                                     traced
  CMD 0x003, 1     ; u.lo 03  rect, recti, rects, sbox +2        traced
  CMD 0x004, 1     ; u.lo 04  rectf, rectfi, rectfs, sboxf +2    traced
  CMD 0x005, 1     ; u.lo 05                                     traced
  CMD 0x006, 1     ; u.lo 06                                     an evaluated quad strip begins: libgl gl_x_bgnqstrip, as u.lo 07's (docs/re/hle-irisgl.md)
  CMD 0x007, 1     ; u.lo 07                                     an evaluated mesh begins: libgl gl_x_bgntmesh / bgnqstrip / surfmesh store 0xDEADBEEF (recc2)
  CMD 0x008, 1     ; u.lo 08  glEvalMesh1, glEvalMesh2, glvarray traced
  CMD 0x009, 1     ; u.lo 09                                     traced
  CMD 0x00A, 2     ; u.lo 0A  vertex2f: glVertex2d, glVertex2dv, traced
  CMD 0x00B, 4     ; u.lo 0B                                     v2d: IRIS GL's (docs/re/hle-irisgl.md)
  CMD 0x00C, 2     ; u.lo 0C  vertex2i: glVertex2i, glVertex2s,  traced
  CMD 0x00D, 1     ; u.lo 0D                                     v2s: IRIS GL's (docs/re/hle-irisgl.md)
  CMD 0x00E, 2     ; u.lo 0E                                     v2s from a low half: IRIS GL's (docs/re/hle-irisgl.md)
  CMD 0x00F, 3     ; u.lo 0F  vertex3f: glVertex3d, glVertex3dv, traced
  CMD 0x010, 6     ; u.lo 10                                     v3d: IRIS GL's (docs/re/hle-irisgl.md)
  CMD 0x011, 3     ; u.lo 11  vertex3i: glVertex3i, glVertex3s,  senders
  CMD 0x012, 2     ; u.lo 12                                     v3s: IRIS GL's (docs/re/hle-irisgl.md)
  CMD 0x013, 2     ; u.lo 13                                     v3s from a low half: IRIS GL's (docs/re/hle-irisgl.md)
  CMD 0x014, 4     ; u.lo 14  vertex4f: glVertex4d, glVertex4dv, senders
  CMD 0x015, 8     ; u.lo 15                                     v4d: IRIS GL's (docs/re/hle-irisgl.md)
  CMD 0x016, 4     ; u.lo 16  vertex4i: glVertex4i, glVertex4s,  senders
  CMD 0x017, 2     ; u.lo 17                                     v4s: IRIS GL's (docs/re/hle-irisgl.md)
  CMD 0x018, 3     ; u.lo 18                                     v4s from a low half: IRIS GL's (docs/re/hle-irisgl.md)
  CMD 0x019, 3     ; u.lo 19  normal                             traced
  CMD 0x01A, 3     ; u.lo 1A                                     traced
  CMD 0x01B, 3     ; u.lo 1B  RGBcolor                           traced
  CMD 0x01C, 2     ; u.lo 1C                                     c3s: IRIS GL's (docs/re/hle-irisgl.md)
  CMD 0x01D, 2     ; u.lo 1D                                     c3s from a low half: IRIS GL's (docs/re/hle-irisgl.md)
  CMD 0x01E, 4     ; u.lo 1E                                     traced
  CMD 0x01F, 4     ; u.lo 1F                                     c4i: IRIS GL's (docs/re/hle-irisgl.md)
  CMD 0x020, 2     ; u.lo 20                                     c4s: IRIS GL's (docs/re/hle-irisgl.md)
  CMD 0x021, 3     ; u.lo 21                                     c4s from a low half: IRIS GL's (docs/re/hle-irisgl.md)
  CMD 0x022, 1     ; u.lo 22  cpack                              traced
  CMD 0x023, 1     ; u.lo 23  color, splf, splf2, splf2i +3      traced
  CMD 0x024, 1     ; u.lo 24  colorf                             senders
  CMD 0x025, 7     ; u.lo 25                                     gl_n_c3f's merge, c3f + v3f (hle-irisgl.md); powerflip's backgrounds (rec8)
  CMD 0x026, 7     ; u.lo 26                                     traced
  CMD 0x027, 4     ; u.lo 27  texcoord4f: glTexCoord4d, glTexCoo senders
  CMD 0x028, 8     ; u.lo 28                                     t4d: IRIS GL's (docs/re/hle-irisgl.md)
  CMD 0x029, 4     ; u.lo 29  texcoord4i: glTexCoord4i, glTexCoo senders
  CMD 0x02A, 2     ; u.lo 2A                                     t4s: IRIS GL's (docs/re/hle-irisgl.md)
  CMD 0x02B, 3     ; u.lo 2B                                     t4s from a low half: IRIS GL's (docs/re/hle-irisgl.md)
  CMD 0x02C, 3     ; u.lo 2C  texcoord3f: glTexCoord3d, glTexCoo senders
  CMD 0x02D, 6     ; u.lo 2D                                     t3d: IRIS GL's (docs/re/hle-irisgl.md)
  CMD 0x02E, 3     ; u.lo 2E                                     t3i: IRIS GL's (docs/re/hle-irisgl.md)
  CMD 0x02F, 2     ; u.lo 2F                                     t3s: IRIS GL's (docs/re/hle-irisgl.md)
  CMD 0x030, 2     ; u.lo 30                                     t3s from a low half: IRIS GL's (docs/re/hle-irisgl.md)
  CMD 0x031, 2     ; u.lo 31  texcoord2f: glTexCoord2d, glTexCoo traced
  CMD 0x032, 4     ; u.lo 32                                     t2d: IRIS GL's (docs/re/hle-irisgl.md)
  CMD 0x033, 2     ; u.lo 33  texcoord2i: glTexCoord2i, glTexCoo senders
  CMD 0x034, 1     ; u.lo 34                                     t2s: IRIS GL's (docs/re/hle-irisgl.md)
  CMD 0x035, 2     ; u.lo 35                                     t2s from a low half: IRIS GL's (docs/re/hle-irisgl.md)
  CMD 0x036, 1     ; u.lo 36  texcoord1f: glTexCoord1d, glTexCoo senders
  CMD 0x038, 1     ; u.lo 38  texcoord1i: glTexCoord1i, glTexCoo senders
  CMD 0x039, 2     ; u.lo 39  evalcoord2f: glEvalCoord2d, glEval glEvalCoord2f / glEvalPoint2: 2 words from every sender and display-list record (docs/re/hle-opengl.md)
  CMD 0x04B, 18    ; u.lo 4B                                     traced
  CMD 0x04C, 18    ; u.lo 4C                                     lmbind(BACKMATERIAL)'s material, as u.lo 4B's (hle-irisgl.md; recc2: powerflip)
  CMD 0x04D, 1     ; u.lo 4D  lmcolor                            traced
  CMD 0x04E, 3     ; u.lo 4E  pdr, pdr2, polf, polf2 +2          x, y, z from every libgl sender (docs/re/hle-irisgl.md)
  CMD 0x04F, 3     ; u.lo 4F  pdr2i, pdr2s, pdri, pdrs +8        x, y, z from every libgl sender (docs/re/hle-irisgl.md)
  CMD 0x050, 3     ; u.lo 50  rpdr, rpdr2                        senders
  CMD 0x051, 3     ; u.lo 51  rpdr2i, rpdr2s, rpdri, rpdrs       senders
  CMD 0x052, 1     ; u.lo 52  pclos, polf, polf2, polf2i +15     traced
  CMD 0x053, 2     ; u.lo 53  venPolyFillArc                     senders
  CMD 0x054, 2     ; u.lo 54  venPolyFillArc                     X's small circle, {x, y} (docs/re/hle-x.md)
  CMD 0x056, 2     ; u.lo 56  colormaterial: glColorMaterial     traced
  CMD 0x057, 1     ; u.lo 57  glEvalMesh1, glEvalMesh2           senders
  CMD 0x058, 1     ; u.lo 58                                     glBegin(GL_LINES): u.lo 57 + mode, one word as 57 / 5A / 5C / 5F / 60 (INFERRED)
  CMD 0x059, 1     ; u.lo 59                                     glBegin(GL_LINE_LOOP): u.lo 57 + mode, one word (INFERRED)
  CMD 0x05A, 1     ; u.lo 5A  glEvalMesh1, glEvalMesh2           senders
  CMD 0x05B, 1     ; u.lo 5B                                     glBegin(GL_TRIANGLES): u.lo 57 + mode, one word (INFERRED)
  CMD 0x05C, 1     ; u.lo 5C                                     traced
  CMD 0x05D, 1     ; u.lo 5D                                     glBegin(GL_TRIANGLE_FAN): u.lo 57 + mode, one word (INFERRED)
  CMD 0x05E, 1     ; u.lo 5E                                     glBegin(GL_QUADS): u.lo 57 + mode, one word (INFERRED)
  CMD 0x05F, 1     ; u.lo 5F  glEvalMesh2                        traced
  CMD 0x060, 1     ; u.lo 60                                     traced
  CMD 0x061, 3     ; u.lo 61  color3b: glColor3b, glColor3bv     senders
  CMD 0x062, 4     ; u.lo 62  color4b: glColor4b, glColor4bv     senders
  CMD 0x063, 3     ; u.lo 63  color3i: glColor3i                 senders
  CMD 0x064, 4     ; u.lo 64  color4i: glColor4i                 senders
  CMD 0x065, 3     ; u.lo 65  color3ui: glColor3ui               senders
  CMD 0x066, 4     ; u.lo 66  color4ui: glColor4ui               senders
  CMD 0x067, 3     ; u.lo 67  color3s: glColor3s, glColor3sv     senders
  CMD 0x068, 4     ; u.lo 68  color4s: glColor4s, glColor4sv     senders
  CMD 0x069, 3     ; u.lo 69  color3us: glColor3us, glColor3usv  senders
  CMD 0x06A, 4     ; u.lo 6A  color4us: glColor4us, glColor4usv  senders
  CMD 0x06B, 16    ; u.lo 6B  loadmatrixf: glLoadMatrixd, glLoad traced
  CMD 0x06C, 16    ; u.lo 6C  multmatrixf: glMultMatrixd, glMult traced
  CMD 0x06D, 30    ; u.lo 6D                                     traced
  CMD 0x06E, 3     ; u.lo 6E  normal3f: glNormal3d, glNormal3dv, traced
  CMD 0x06F, 3     ; u.lo 6F  normal3i: glNormal3i               senders
  CMD 0x070, 1     ; u.lo 70  indexi: glIndexi, glIndexs, glInde senders
  CMD 0x071, 1     ; u.lo 71  indexf: glIndexd, glIndexdv, glInd senders
  CMD 0x072, 3     ; u.lo 72  color3f: glColor3d, glColor3dv, gl traced
  CMD 0x073, 4     ; u.lo 73  color4f: glColor4d, glColor4dv, gl traced
  CMD 0x074, 3     ; u.lo 74  color3u: glColor3ub, glColor3ubv   senders
  CMD 0x075, 4     ; u.lo 75  color4ub: glColor4ub, glColor4ubv  senders
  CMD 0x076, 1     ; u.lo 76  evalcoord1f: glEvalCoord1d, glEval senders
  CMD 0x077, 6     ; u.lo 77  materialf: glMaterialf, glMaterial traced
  CMD 0x078, 6     ; u.lo 78  materiali: glMateriali, glMaterial senders
  CMD 0x079, 6     ; u.lo 79  lightf: glLightf, glLightfv        traced
  CMD 0x07A, 3     ; u.lo 7A  normal3s: glNormal3s, glNormal3sv  senders
  CMD 0x07B, 3     ; u.lo 7B  normal3b: glNormal3b, glNormal3bv  senders
  CMD 0x07C, 3     ; u.lo 7C                                     glGetLight: venice_get_special2 stores the light, the pname and 0, then waits
  CMD 0x07D, 3     ; u.lo 7D                                     glGetMaterial: venice_get_special2 stores the face, the pname and 0, then waits
  CMD 0x07E, 3     ; u.lo 7E                                     glGetTexGen: venice_get_special2 stores the coord, the pname and 0, then waits
  CMD 0x07F, 6     ; u.lo 7F  lighti: glLighti, glLightiv        senders
  CMD 0x080, 5     ; u.lo 80  lightmodelf: glLightModelf, glLigh senders
  CMD 0x081, 5     ; u.lo 81  lightmodeli: glLightModeli, glLigh traced
  CMD 0x082, 1     ; u.lo 82  indexmask: glIndexMask, writemask  traced
  CMD 0x083, 1     ; u.lo 83  depthmask: glDepthMask, zwritemask traced
  CMD 0x084, 1     ; u.lo 84  clearstencilmask: glStencilMask, s traced
  CMD 0x085, 3     ; u.lo 85  tagsamplebuffersgix: clear, czclea traced
  CMD 0x086, 2     ; u.lo 86  accum: acbuf, glAccum              senders
  CMD 0x087, 1     ; u.lo 87  clear: glClear                     traced
  CMD 0x088, 5     ; u.lo 88  clearaccum: glClearAccum, glClearC senders
  CMD 0x089, 1     ; u.lo 89  cleardepth: glClearDepth           senders
  CMD 0x08A, 1     ; u.lo 8A  clearstencil: glClearStencil       traced
  CMD 0x08B, 1     ; u.lo 8B  matrixmode: glMatrixMode, mmode    traced
  CMD 0x08C, 3     ; u.lo 8C  translatef: glTranslated, glTransl traced
  CMD 0x08D, 3     ; u.lo 8D  scalef: glScaled, glScalef, scale  traced
  CMD 0x08E, 1     ; u.lo 8E  pushmatrix: glPushMatrix, pushmatr traced
  CMD 0x08F, 1     ; u.lo 8F  popmatrix: glPopMatrix, popmatrix  traced
  CMD 0x090, 4     ; u.lo 90  rotatef: glRotated, glRotatef      traced
  CMD 0x091, 4     ; u.lo 91  viewport: glViewport               traced
  CMD 0x092, 2     ; u.lo 92  depthrange: glDepthRange           senders
  CMD 0x093, 5     ; u.lo 93  clipplane: clipplane, glClipPlane  senders
  CMD 0x094, 1     ; u.lo 94  shademodel: glShadeModel, shademod traced
  CMD 0x095, 1     ; u.lo 95  depthfunc: glDepthFunc, zfunction  traced
  CMD 0x096, 4     ; u.lo 96  blendcolorext: blendcolor, glBlend traced
  CMD 0x097, 3     ; u.lo 97  samplemasksgis: glSampleMaskSGIS   senders
  CMD 0x098, 1     ; u.lo 98  enable: glEnable                   traced
  CMD 0x099, 1     ; u.lo 99  disable: glDisable                 traced
  CMD 0x09A, 2     ; u.lo 9A  alphafunc: glAlphaFunc             traced
  CMD 0x09B, 1     ; u.lo 9B  cullface: glCullFace               senders
  CMD 0x09C, 1     ; u.lo 9C  frontface: glFrontFace             senders
  CMD 0x09D, 2     ; u.lo 9D  polygonmode: glPolygonMode         senders
  CMD 0x09E, 2     ; u.lo 9E  linestipple: glLineStipple         senders
  CMD 0x09F, 1     ; u.lo 9F  pushattrib: glPushAttrib           senders
  CMD 0x0A0, 1     ; u.lo A0  popattrib: glPopAttrib             senders
  CMD 0x0A1, 1     ; u.lo A1  logicop: glLogicOp                 senders
  CMD 0x0A2, 2     ; u.lo A2  blendfunc: glBlendFunc             traced
  CMD 0x0A3, 1     ; u.lo A3  blendequationext: glBlendEquationE senders
  CMD 0x0A4, 4     ; u.lo A4  colormask: glColorMask             traced
  CMD 0x0A5, 3     ; u.lo A5  stencilfunc: glStencilFunc         traced
  CMD 0x0A6, 3     ; u.lo A6  stencilop: glStencilOp             traced
  CMD 0x0A7, 5     ; u.lo A7  fogf: glFogf, glFogfv              senders
  CMD 0x0A8, 5     ; u.lo A8  fogi: glFogi, glFogiv              senders
  CMD 0x0A9, 1     ; u.lo A9  linewidth: glLineWidth, linewidth, traced
  CMD 0x0AA, 1     ; u.lo AA  pointsize: glPointSize, pntsize, p traced
  CMD 0x0AB, 6     ; u.lo AB  texgenfv: glTexGendv, glTexGenfv,  senders
  CMD 0x0AC, 3     ; u.lo AC  texgenf: glTexGend, glTexGenf, glT senders
  CMD 0x0AD, 1     ; u.lo AD  begin: glBegin                     traced
  CMD 0x0AE, W_TAG ; u.lo AE                                     senders: ~4
  CMD 0x0AF, W_TAG ; u.lo AF                                     senders: ~27
  CMD 0x0B0, 1     ; u.lo B0  bitmap_start: glBitmap             senders
  CMD 0x0B1, 2     ; u.lo B1  bitmap_end: glBitmap               senders
  CMD 0x0B3, 33    ; u.lo B3  glPolygonStipple                   glPolygonStipple: u.lo B3 {0}, then the 32 rows untagged (libGLcore __glvenConvertPolygonStipple; recc1's ideas_ogl)
  CMD 0x0B4, W_TAG ; u.lo B4  glPolygonStipple                   senders: ~9
  CMD 0x0B5, 3     ; u.lo B5                                     senders
  CMD 0x0B6, 1     ; u.lo B6  passthrough: glPassThrough         senders
  CMD 0x0B7, 1     ; u.lo B7  initnames: glInitNames, initnames  traced
  CMD 0x0B8, 1     ; u.lo B8  loadname: glLoadName, loadname     traced
  CMD 0x0B9, 1     ; u.lo B9  pushname: glPushName, pushname     senders
  CMD 0x0BA, 1     ; u.lo BA  popname: glPopName, popname        senders
  CMD 0x0BB, 1     ; u.lo BB  glFeedbackBuffer                   senders
  CMD 0x0BC, 3     ; u.lo BC                                     feedback's bitmaps and pixels: libGLcore stores {0 bitmap / 1 drawpixels / 2 copypixels, glBitmap's xmove, ymove} (docs/re-pick.md)
  CMD 0x0BD, W_TAG ; u.lo BD                                     cp.u version: 4 words in 5.3, 16 in 6.1, 18 from 5.3 + 918 and in 6.2 (REPORT.md)
  CMD 0x0BE, 1     ; u.lo BE  edgeflag: glEdgeFlag, glEdgeFlagv  senders
  CMD 0x0BF, 2     ; u.lo BF  glHint: glHint                     senders
  CMD 0x0C0, 27    ; u.lo C0                                     traced
  CMD 0x0C1, 33    ; u.lo C1                                     traced
  CMD 0x0C3, 1     ; u.lo C3  venImageGlyphBlt, venImageGlyphBlt traced
  CMD 0x0C4, 1     ; u.lo C4  venPolyFillRectStippledC, venPolyF traced
  CMD 0x0C6, 4     ; u.lo C6  venImageGlyphBlt, venImageGlyphBlt traced
  CMD 0x0C7, 2     ; u.lo C7  venLineSS, venPolyFillArc, venPoly traced
  CMD 0x0C8, 4     ; u.lo C8  scissor: glScissor                 traced
  CMD 0x0C9, 2     ; u.lo C9                                     traced
  CMD 0x0CA, 8     ; u.lo CA                                     traced
  CMD 0x0CD, 1     ; u.lo CD  venDrawPoints, venLineSS, venPolyP traced
  CMD 0x0CE, 8     ; u.lo CE  venDrawPoints, venPolyPoint        X: eight points, word 0 tagged, 1-7 by a 3-way block (docs/re/hle-x.md)
  CMD 0x0CF, 9     ; u.lo CF  venPolyPoint                       X: a base point and eight steps, word 0 tagged, 1-8 by a 3-way block (docs/re/hle-x.md)
  CMD 0x0D0, 2     ; u.lo D0  venPolyPoint                       senders
  CMD 0x0D2, 2     ; u.lo D2  venLineSS, venSegmentSS, venSolidZ commands.md
  CMD 0x0D4, 2     ; u.lo D4                                     senders
  CMD 0x0D7, W_TAG ; u.lo D7                                     senders: ~3
  CMD 0x0DA, 12    ; u.lo DA                                     senders
  CMD 0x0DB, 2     ; u.lo DB  venPolyFillRectSolid, venPolyFillR traced
  CMD 0x0DC, 8     ; u.lo DC  venPolyFillRectSolid, venPolyFillR traced
  CMD 0x0DD, 4     ; u.lo DD  venDrawSolidRects, venLineSS, venP traced
  CMD 0x0DE, 16    ; u.lo DE  venDrawSolidRects, venPaintWindowB traced
  CMD 0x0E0, W_CNT(9, 6) ; u.lo E0                                     X's 1-bit image: 9 + word 6 words (docs/re/hle-x.md)
  CMD 0x0E1, W_CNT(9, 6) ; u.lo E1  venImageGlyphBltTE10, venImageGlyp terminal-font text: 9 + word 6 words (docs/re/hle-x.md)
  CMD 0x0E2, W_CNT(9, 6) ; u.lo E2  venPolyGlyphBltSolidTE10, venPolyG terminal-font text: 9 + word 6 words (docs/re/hle-x.md)
  CMD 0x0E3, 4     ; u.lo E3  venImageGlyphBlt, venImageGlyphBlt traced
  CMD 0x0E4, W_CNT(7, 5) ; u.lo E4  venImageGlyphBlt, venImageGlyphBlt one glyph: 7 + word 5 words (docs/re/hle-x.md)
  CMD 0x0E5, 1     ; u.lo E5  glRenderMode                       senders
  CMD 0x0E6, 6     ; u.lo E6  venDrawCID, venPaintWindowBackgrou traced
  CMD 0x0E7, W_TAG ; u.lo E7  venInstallColormap, venStoreColors traced: 1 5 257 4097
  CMD 0x0E8, W_TAG ; u.lo E8  venStoreColors                     traced: 2 3 6 129
  CMD 0x0E9, 1     ; u.lo E9  venInstallColormap, venStoreColors traced
  CMD 0x0EA, 3     ; u.lo EA  venChangeDIDCmap, venValidateMode  traced
  CMD 0x0EB, 1     ; u.lo EB                                     traced
  CMD 0x0EC, 1     ; u.lo EC                                     traced
  CMD 0x0ED, 1     ; u.lo ED                                     traced
  CMD 0x0EE, 1     ; u.lo EE                                     traced
  CMD 0x0F1, 1     ; u.lo F1  drawbuffer: glDrawBuffer           senders
  CMD 0x0F2, 1     ; u.lo F2  readbuffer: glReadBuffer           senders
  CMD 0x0F3, 2     ; u.lo F3  rasterpos2f: glRasterPos2d, glRast senders
  CMD 0x0F4, 2     ; u.lo F4  rasterpos2i: glRasterPos2i, glRast senders
  CMD 0x0F5, 3     ; u.lo F5  rasterpos3f: glRasterPos3d, glRast senders
  CMD 0x0F6, 3     ; u.lo F6  rasterpos3i: glRasterPos3i, glRast senders
  CMD 0x0F7, 4     ; u.lo F7  rasterpos4f: glRasterPos4d, glRast senders
  CMD 0x0F8, 4     ; u.lo F8  rasterpos4i: glRasterPos4i, glRast senders
  CMD 0x0F9, 4     ; u.lo F9  rectf: glRectd, glRectdv, glRectf, senders
  CMD 0x0FA, 4     ; u.lo FA  recti: glRecti, glRectiv, glRects, senders
  CMD 0x100, 1     ; u.hi 00  RGBwritemask, wmpack               traced
  CMD 0x104, 1     ; u.hi 04                                     traced
  CMD 0x105, 1     ; u.hi 05                                     an evaluated surface ends: libgl gl_x_endsurf (recc2)
  CMD 0x107, 1     ; u.hi 07                                     msshape: libgl gl_multisample_point_shape (glcompat), 0 / 1, broadcast as GE_MSPNTSHAPE: round multisampled points (docs/re/hle-irisgl.md)
  CMD 0x108, 1     ; u.hi 08                                     cp_start_rdata: libgl's bbox2 (compview, imgworks), its feedback words to the rdata page (docs/re-pick.md)
  CMD 0x109, 1     ; u.hi 09                                     cp_finish_rdata: libgl's bbox2, the rdata page's flag (docs/re-pick.md)
  CMD 0x10B, 1     ; u.hi 0B                                     traced
  CMD 0x10C, 1     ; u.hi 0C                                     traced
  CMD 0x10E, W_TAG ; u.hi 0E                                     senders: 1 8
  CMD 0x10F, 2     ; u.hi 0F                                     an evaluator patch's 2-coordinate point: libgl gl_x_surfpts (recc2: the texture patch)
  CMD 0x110, 3     ; u.hi 10                                     an evaluator patch's 3-coordinate point: libgl gl_x_surfpts (recc2: the vertex patch)
  CMD 0x111, 4     ; u.hi 11                                     an evaluator patch's 4-coordinate (rational) point: libgl gl_x_surfpts
  CMD 0x113, 3     ; u.hi 13  move, move2, poly, poly2 +2        x, y, z from every libgl sender (docs/re/hle-irisgl.md)
  CMD 0x114, 3     ; u.hi 14  move2i, move2s, movei, moves +4    traced
  CMD 0x115, 3     ; u.hi 15  draw, draw2, poly, poly2           x, y, z from every libgl sender (docs/re/hle-irisgl.md)
  CMD 0x116, 3     ; u.hi 16  draw2i, draw2s, drawi, draws +4    traced
  CMD 0x117, 3     ; u.hi 17  rmv, rmv2                          senders
  CMD 0x118, 3     ; u.hi 18  rmv2i, rmv2s, rmvi, rmvs           senders
  CMD 0x119, 3     ; u.hi 19  rdr, rdr2                          senders
  CMD 0x11A, 3     ; u.hi 1A  rdr2i, rdr2s, rdri, rdrs           senders
  CMD 0x11B, 3     ; u.hi 1B  pmv, pmv2, polf, polf2 +2          x, y, z from every libgl sender (docs/re/hle-irisgl.md)
  CMD 0x11C, 3     ; u.hi 1C  pmv2i, pmv2s, pmvi, pmvs +8        x, y, z from every libgl sender (docs/re/hle-irisgl.md)
  CMD 0x11D, 3     ; u.hi 1D  rpmv, rpmv2                        senders
  CMD 0x11E, 3     ; u.hi 1E  rpmv2i, rpmv2s, rpmvi, rpmvs       senders
  CMD 0x11F, 1     ; u.hi 1F  curveit, rcrv, rcrvn               senders
  CMD 0x121, 5     ; u.hi 21                                     IRIX 6.2's EXT_convolution parameters: {0x8013 BORDER_MODE, target, mode, 0, 0}, {0x801C-0x8023 POST_CONVOLUTION_*_SCALE / _BIAS, the value, 0, 0, 0} (gt3, gt6: the defaults); not carried out
  CMD 0x122, 4     ; u.hi 22                                     IRIX 6.2's glHistogramEXT: {width, internalformat, sink, 0} (gt6's GLperf pix 68); hgl_hist
  CMD 0x123, 3     ; u.hi 23                                     6.1's pixels.s:434 (REPORT.md): IRIX 6.2's glMinmaxEXT, {0, internalformat, sink} (gt6's pix 70; ideas_ogl's {0, GL_RGBA, 0} at its start, recc1); hgl_minmax
  CMD 0x124, 1     ; u.hi 24  nmode                              senders
  CMD 0x127, 1     ; u.hi 27  gl_rotatex                         traced
  CMD 0x128, 1     ; u.hi 28  gl_rotatey                         traced
  CMD 0x129, 1     ; u.hi 29  gl_rotatez                         traced
  CMD 0x12A, 5     ; u.hi 2A                                     IRIX 6.2's libGLcore before a zoomed glCopyPixels' u.hi 89: {w, h, x, y, 0} (gt3); the GEs' answer (h_cpzoom)
  CMD 0x12B, 3     ; u.hi 2B                                     glPolygonOffsetEXT: IRIX 6.2's GLQuake, {factor, bias, 0} (2,242 in qt2 + qt3, whose cmdseqs aren't kept; gt3's poffset); hgl_poffset
  CMD 0x12E, 7     ; u.hi 2E                                     traced
  CMD 0x12F, 4     ; u.hi 2F                                     traced
  CMD 0x130, 2     ; u.hi 30  clipplane                          senders
  CMD 0x132, 1     ; u.hi 32                                     traced
  CMD 0x133, 1     ; u.hi 33                                     commands.md
  CMD 0x134, 17    ; u.hi 34                                     traced
  CMD 0x135, 1     ; u.hi 35                                     traced
  CMD 0x136, 8     ; u.hi 36                                     traced
  CMD 0x137, 1     ; u.hi 37                                     traced
  CMD 0x138, 2     ; u.hi 38  backface, frontface                traced
  CMD 0x139, 1     ; u.hi 39  concave                            traced
  CMD 0x13A, 1     ; u.hi 3A  subpixel                           traced
  CMD 0x13C, 1     ; u.hi 3C  polymode                           traced
  CMD 0x13D, 1     ; u.hi 3D                                     traced
  CMD 0x13E, 5     ; u.hi 3E                                     traced
  CMD 0x140, 1     ; u.hi 40                                     ildraw: libgl gl_g_ildraw, for the ImageVision Library (imgview's 114 are {0}); not carried out (docs/re/hle-irisgl.md)
  CMD 0x141, 2     ; u.hi 41  blendfunction                      traced
  CMD 0x143, 1     ; u.hi 43  logicop                            traced
  CMD 0x144, 7     ; u.hi 44                                     traced
  CMD 0x145, W_TAG ; u.hi 45                                     senders: ~5
  CMD 0x146, 2     ; u.hi 46  afunction                          traced
  CMD 0x148, 1     ; u.hi 48                                     feedback mode: IRIS GL's feedback / endfeedback, 1 / 0 (docs/re-pick.md)
  CMD 0x149, 1     ; u.hi 49                                     select mode: IRIS GL's gselect / pick 2, endselect / endpick 0 (docs/re-pick.md; rec10)
  CMD 0x14A, 1     ; u.hi 4A  displacepolygon, glPolygonOffsetEX traced
  CMD 0x14B, 3     ; u.hi 4B                                     traced
  CMD 0x14C, 2     ; u.hi 4C  stencil                            commands.md
  CMD 0x14E, 1     ; u.hi 4E                                     traced
  CMD 0x14F, 1     ; u.hi 4F                                     traced
  CMD 0x150, 1     ; u.hi 50                                     traced
  CMD 0x151, 1     ; u.hi 51  depthcue                           traced
  CMD 0x152, 8     ; u.hi 52                                     traced
  CMD 0x153, 1     ; u.hi 53  fogvertex                          commands.md
  CMD 0x154, 6     ; u.hi 54  fogvertex                          traced
  CMD 0x155, W_TAG ; u.hi 55  fogvertex                          senders: ~6
  CMD 0x159, 1     ; u.hi 59  linesmooth                         traced
  CMD 0x15A, 1     ; u.hi 5A  pntsmooth                          senders
  CMD 0x15B, 1     ; u.hi 5B  polysmooth                         senders
  CMD 0x15D, 1     ; u.hi 5D                                     traced
  CMD 0x15E, W_TAG ; u.hi 5E                                     traced: 58 318 588 644 866 ...
  CMD 0x15F, W_TAG ; u.hi 5F                                     glTexImage2D's level (0918 libGL): 39 words, then word 35's texels (docs/re-cp.md)
  CMD 0x160, 26    ; u.hi 60                                     traced
  CMD 0x162, 32    ; u.hi 62                                     the texture lookup table's words (cp_xlatetableentries; SGI's texture.s:425, REPORT.md): libgl gl_tlutbind, libGLcore __glvenim_ColorTableSGI; hgl_tlwords
  CMD 0x163, 1     ; u.hi 63                                     the texture lookup table sent (cp_sendxlatetable; texture.s:461): {the words, 256 or 128}; hgl_tlsend
  CMD 0x164, 32    ; u.hi 64                                     traced
  CMD 0x165, 32    ; u.hi 65                                     senders
  CMD 0x166, 1     ; u.hi 66                                     traced
  CMD 0x167, 1     ; u.hi 67                                     senders
  CMD 0x169, 2     ; u.hi 69  texgen                             traced
  CMD 0x16A, 6     ; u.hi 6A  texgen                             traced
  CMD 0x16B, 1     ; u.hi 6B                                     traced
  CMD 0x16C, 1     ; u.hi 6C                                     getgpos: libgl gl_g_getgpos stores one word (0xDEADBEEF), then waits for 4 floats
  CMD 0x16D, 1     ; u.hi 6D                                     getcpos: libgl gl_g_getcpos stores one word (0xDEADBEEF), then reads 2 of the 3 words
  CMD 0x16E, 1     ; u.hi 6E                                     traced
  CMD 0x16F, 1     ; u.hi 6F                                     traced
  CMD 0x170, 1     ; u.hi 70                                     getpmatrix: libgl gl_getpmatrix stores one word (0xDEADBEEF), then waits for 16 floats
  CMD 0x171, 1     ; u.hi 71                                     gettmatrix: libgl gl_gettmatrix stores one word (0xDEADBEEF), then waits for 16 floats
  CMD 0x172, 1     ; u.hi 72                                     traced
  CMD 0x173, 4     ; u.hi 73  cmov, cmov2, cmov2i, cmov2s +2     traced
  CMD 0x175, W_TAG ; u.hi 75                                     charstr's characters: 19 words, or 33 for widths 17-32 (perfly's title; docs/re/hle-irisgl.md)
  CMD 0x176, 1     ; u.hi 76                                     traced
  CMD 0x177, 2     ; u.hi 77                                     commands.md
  CMD 0x178, 2     ; u.hi 78  setlinestyle                       traced
  CMD 0x179, 1     ; u.hi 79  lsrepeat                           traced
  CMD 0x17A, 1     ; u.hi 7A  setpattern                         traced
  CMD 0x17B, 32    ; u.hi 7B  setpattern                         traced
  CMD 0x17C, 2     ; u.hi 7C  glCopyPixels, glPixelTransferf, ve traced
  CMD 0x17E, W_CNT(10, 7) ; u.hi 7E                                     rectwrite: 10 + word 7 words (docs/re/hle-irisgl.md); gt5's 138 is one size
  CMD 0x17F, W_CNT(8, 6) ; u.hi 7F                                     writeRGB / writepixels: 8 + word 6 words (docs/re/hle-irisgl.md); td_sf's 145 is one size
  CMD 0x180, 6     ; u.hi 80                                     IRIS GL's rectread (cp_rectread): h_rectrd; IRIX 6.5's libgl on the Onyx
  CMD 0x181, 2     ; u.hi 81                                     IRIS GL's readpixels (cp_readpixels), {n, n - 1}: h_rdpixels
  CMD 0x182, 2     ; u.hi 82                                     IRIS GL's readRGB (cp_readrgb), {n, n - 1}: h_rdrgb
  CMD 0x183, 5     ; u.hi 83                                     commands.md
  CMD 0x184, 2     ; u.hi 84  pixelzoom: glPixelZoom             senders
  CMD 0x186, 8     ; u.hi 86  glReadPixels                       senders
  CMD 0x187, 6     ; u.hi 87  glReadPixels                       traced
  CMD 0x188, W_TAG ; u.hi 88  glCopyPixels                       senders: ~10
  CMD 0x189, 8     ; u.hi 89  glCopyPixels, venCopyRect          traced
  CMD 0x18A, W_CNT(19, 15) ; u.hi 8A  glDrawPixels                       glDrawPixels' float path: 19 + word 15 words (docs/re/hle-opengl.md)
  CMD 0x18B, W_CNT(16, 12) ; u.hi 8B  glDrawPixels                       PutImage, lrectwrite, glDrawPixels: 16 + word 12 words (docs/re/hle-x.md)
  CMD 0x18E, W_TAG ; u.hi 8E  glConvolutionParameterfvEXT, glCon senders: ~16 ~6
  CMD 0x18F, W_TAG ; u.hi 8F  glPixelTransferf                   senders: 2 ~2
  CMD 0x190, W_TAG ; u.hi 90  glHistogramEXT, glResetHistogramEX senders: 1 2 ~2
  CMD 0x191, 2     ; u.hi 91  glGetHistogramEXT                  senders
  CMD 0x192, W_TAG ; u.hi 92  glDisable, glEnable, glMinmaxEXT,  senders: 2 ~2
  CMD 0x193, 2     ; u.hi 93  glGetMinmaxEXT                     senders
  CMD 0x194, 2     ; u.hi 94                                     IRIS GL's pixelmap (cp_initpixelmap), {map, size}, its values by u.hi 95: hgl_pminit
  CMD 0x195, 32    ; u.hi 95                                     glPixelMap's words (cp_sendpixelmap): 32 each, the last padded with 0s (libGLcore sub_DB325D8; gt3: the CP's handler takes 32)
  CMD 0x198, 1     ; u.hi 98  passthrough                        senders
  CMD 0x19D, 2     ; u.hi 9D                                     traced
  CMD 0x19E, 3     ; u.hi 9E                                     traced
  CMD 0x1A1, 1     ; u.hi A1                                     IRIS GL's getscrbox (cp_getscrbox): h_getscrbox
  CMD 0x1A2, 8     ; u.hi A2                                     traced
  CMD 0x1A4, 16    ; u.hi A4                                     senders
  CMD 0x1B9, W_TAG ; u.hi B9                                     cp_setup_evaluator1: a curve's map {target, coordinates, order, u0, u1} (5: gt3's eval1)
  CMD 0x1BF, 1     ; u.hi BF                                     cp_eval_data1f: an evaluator map's 1-coordinate point (libGLcore: TEXTURE_COORD_1, INDEX)
  CMD 0x1C0, 5     ; u.hi C0                                     traced
  CMD 0x1C1, 1     ; u.hi C1                                     traced
  CMD 0x1C2, 1     ; u.hi C2  venImageGlyphBltTE10, venImageGlyp traced
  CMD 0x1C3, 1     ; u.hi C3  venImageGlyphBlt, venImageGlyphBlt traced
  CMD 0x1C4, 1     ; u.hi C4  venCopyRect                        traced
  CMD 0x1C6, 1     ; u.hi C6  venImageGlyphBlt, venImageGlyphBlt traced
  CMD 0x1CC, 1     ; u.hi CC                                     sphbgnbitmap / sphendbitmap (glcompat): {1} / {0} to every GE, GE_FASTSPHERE_MODE: the fast spheres (docs/re/hle-irisgl.md)
  CMD 0x1D3, 4     ; u.hi D3                                     sphdraw (glcompat): {x, y, z, radius} to one GE in turn, GE_FASTSPHERE_DATA (docs/re/hle-irisgl.md)
  CMD 0x1D4, 4     ; u.hi D4                                     sphcolor (glcompat): {r, g, b, a} to every GE, GE_FASTSPHERE_COLOR (docs/re/hle-irisgl.md)
  CMD 0x1E2, 1     ; u.hi E2                                     glGetClipPlane: libGLcore stores the plane, then waits for 4 doubles
  CMD 0x1E7, 1     ; u.hi E7                                     senders
  CMD 0x1E8, 1     ; u.hi E8                                     glGetError: libGLcore stores 0xDBDBDBDB, then waits for one word
  CMD 0x1ED, 1     ; u.hi ED                                     glGetPolygonStipple: libGLcore stores 0xBABECAFE, then waits for 32 words
  CMD 0x1EE, 1     ; u.hi EE                                     the current values (venice_get_current): libGLcore stores 0xBABEFEED, then waits for 28 words
  CMD 0x1F2, W_TAG ; u.hi F2                                     cp_disable_evaluator: {1 a curve's / 2 a surface's, target} (2: gt3)
  CMD 0x1F6, 1     ; u.hi F6                                     senders
  CMD 0x1FF, 1     ; u.hi FF  glCopyPixels, glReadPixels, venCop traced
  CMD 0x301, 2     ; p.hi 01  mpg_init_cp                        traced
  CMD 0x302, 3     ; p.hi 02                                     traced
  CMD 0x303, 15    ; p.hi 03  mpg_cp_ge_bootstrap                traced
  CMD 0x304, 1     ; p.hi 04  mpg_cp_ge_goto                     traced
  CMD 0x305, 18    ; p.hi 05  mpg_cp_ge_load                     traced
  CMD 0x306, 6     ; p.hi 06                                     the textport era (GE8prom image): the kernel textport setup, GUESS the same in cp.u
  CMD 0x307, 1     ; p.hi 07                                     the textport era (GE8prom image): one character, GUESS the same in cp.u
  CMD 0x308, 4     ; p.hi 08                                     traced
  CMD 0x309, 1     ; p.hi 09                                     cp_ge_page: the kernel, GE memory for a context's attribute stack (docs/re-ge.md); nothing to carry out
  CMD 0x30A, 3     ; p.hi 0A                                     traced
  CMD 0x30B, 7     ; p.hi 0B                                     traced
  CMD 0x30C, 3     ; p.hi 0C                                     traced
  CMD 0x30D, 3     ; p.hi 0D                                     traced
  CMD 0x30E, 3     ; p.hi 0E                                     traced
  CMD 0x311, 3     ; p.hi 11                                     commands.md
  CMD 0x312, 3     ; p.hi 12                                     commands.md
  CMD 0x313, 1     ; p.hi 13                                     traced
  CMD 0x314, 1     ; p.hi 14                                     traced
  CMD 0x315, 4     ; p.hi 15                                     traced
  CMD 0x316, 1     ; p.hi 16                                     traced
  CMD 0x317, 3     ; p.hi 17                                     traced
  CMD 0x318, 32    ; p.hi 18                                     traced
  CMD 0x319, 156   ; p.hi 19                                     traced
  CMD 0x31D, 32    ; p.hi 1D                                     traced
  CMD 0x31E, 4     ; p.hi 1E                                     traced
  CMD 0x31F, 1     ; p.hi 1F                                     traced
  CMD 0x320, 3     ; p.hi 20                                     cp_ge_pagekey: the kernel, after ten p.hi 09s {0 or 1, 3, 10} (docs/re-ge.md); nothing to carry out
  CMD 0x337, W_TAG ; p.hi 37                                     cp.u version: 1 word in 5.3, 3 from 6.1 on (REPORT.md)
  CMD 0x339, 2     ; p.hi 39                                     p.hi 39 {bank, bank}: the banks on display of what OpenGL draws into and of what it reads (from patch 0918 on; gfx/hlegl.asm hgl_glbank)
  CMD 0x3FC, W_FC  ; p.hi FC                                     traced: 32 92 96 100 160 ...
  CMD 0x3FD, W_TAG ; p.hi FD                                     traced: 1 2
  CMD 0x3FE, 1     ; p.hi FE                                     traced
;@@TABLE_END
cmd_table_end:

; ── the RealityEngine2's commands (the Onyx: see the header) ────────────────────────────────────
; fcg_twins: the HLE's number of each command on the pipe that has one (gfx/hlefcg.inc: a line each,
; in order), from bit 10 on how many numbers before it have none; hle_init makes fcg_tags of them
%assign fcg_next 0
%macro FCGC 2
%rep ((%1) - fcg_next) / 64
  dw TAG_NONE | 63 << 10
%assign fcg_next fcg_next + 64
%endrep
  dw (%2) | ((%1) - fcg_next) << 10
%assign fcg_next %1 + 1
%endmacro
fcg_twins:
%include "hlefcg.inc"
  FCGC 1023, TAG_NONE                             ; (the last)
[section .bss]
alignb 64
fcg_tags: resw 1024                               ; a command's number on the pipe, the HLE's (hle_tag)
__SECT__

; the word counts that aren't cmd_table's: the loads whose data the Crimson has in p.hi FC, the
; context switch, and the kernel's resync
align 4
fcg_words:
  CMD 0x0ED, W_TAG ; a cursor glyph: its number, then its words
  CMD 0x0EB, W_TAG ; the gamma table: 0, then its words
  CMD 0x315, W_TAG ; the light save: the FCG's state, then the words it still held
  CMD 0x3FD, 2     ; PC, RESTART
  CMD 0x399, 3
  CMD 0x3C1, 2
  CMD 0x3CB, 1
fcg_words_end:

; ── the commands carried out (phase 1: the host protocol and the DG2) ────────────────────────────
; HND tag, routine[, ANS]: hle_init puts the routine in cmd_fn.  cmd_done calls it once the command
; has all its words: rcx = the words, edx = how many, r8d = the tag.  ANS: an OpenGL readback's
; routine (gfx/hlegl.asm), which leaves its answer (rax = its words from word 1, edx = how many):
; cmd_fn has h_glans, which runs it (cmd_arg) and sends the answer
ANS             equ 1
%macro HND 2-3 0                                  ; (one RVA, x86.inc: bit 21 ANS, from 22 on the tag)
  dd (%2) + ((%1) << 22 | (%3) << 21) wrt ..imagebase
%endmacro
align 8
hnd_table:
  HND 0x0E7, h_cmap                               ; X: colormap entries, from an index on
  HND 0x0E8, h_cmap                               ; X: one colormap entry
  HND 0x0E9, h_vckick                             ; X: the DG2 runs what it was given
  HND 0x0EA, h_did                                ; X: an XMAP display ID
  HND 0x0ED, h_curid                              ; the kernel: a cursor glyph's load starts
  HND 0x0EB, h_gamma                              ;   or the gamma table's (IRIX 6.2)
  HND 0x3FC, h_fc                                 ;   ... their words (p.hi FC {1})
  HND 0x0EE, h_ldend                              ;   ... and the end
  HND 0x0EC, h_ldend
  HND 0x1C0, hx_screen                            ; X's drawing (gfx/hlex.asm): screen init
  HND 0x0C0, hx_gcload                            ;   a GC slot
  HND 0x0C3, hx_gcsel                             ;   select a GC
  HND 0x0C7, hx_gcover                            ;   override the current GC
  HND 0x0C6, hx_scissor                           ;   a temporary scissor
  HND 0x0C1, hx_stload                            ;   a stipple slot
  HND 0x0C4, hx_stsel                             ;   select a stipple
  HND 0x0DD, hx_box1                              ;   boxes
  HND 0x0DE, hx_box4
  HND 0x0DB, hx_rect1                             ;   rectangles, relative
  HND 0x0DC, hx_rect4
  HND 0x0E6, hx_wplanes                           ;   window planes
  HND 0x0C9, hx_span1                             ;   spans
  HND 0x0CA, hx_span4
  HND 0x0CD, hx_point1                            ;   points: relative
  HND 0x0CE, hx_point8
  HND 0x0CF, hx_pointrel                          ;     each from the last
  HND 0x0D0, hx_pointabs                          ;     screen-absolute
  HND 0x0D2, hx_line                              ;   a sloped line
  HND 0x053, hx_arc                               ;   small circles: the bitmap
  HND 0x054, hx_arc                               ;     each circle drawn
  HND 0x0E1, hx_text                              ;   terminal-font text: ImageText
  HND 0x0E2, hx_text                              ;     PolyText
  HND 0x0E3, hx_textbg                            ;   ImageText's background
  HND 0x0E4, hx_glyph                             ;   one glyph
  HND 0x1C6, hx_glyphend                          ;   the glyphs' end (E3's GXcopy ends)
  HND 0x0E0, hx_bitmap                            ;   a 1-bit image
  HND 0x17C, h_pixmode                            ;   pixel transfers: the mode (X's or GL's)
  HND 0x1C4, hx_rgbmode                           ;     RGB or colour index
  HND 0x189, h_copy                               ;     a copy (u.hi FF does it): X's, or glCopyPixels
  HND 0x12A, h_cpzoom                             ;     6.2's zoomed glCopyPixels: its question
  HND 0x18B, h_image                              ;     PutImage, or GL's lrectwrite
  HND 0x184, hgl_rectzoom                         ;     GL's rectzoom / glPixelZoom
  HND 0x18A, hgl_lrectf                           ;     GL's float path: glDrawPixels, lrectwrite
  HND 0x18F, hgl_pixxfer                          ;     glPixelTransfer's scales and biases
  HND 0x0B5, hgl_pmset                            ;     glPixelMap: a map's place, its words
  HND 0x195, hgl_pmdata
  HND 0x194, hgl_pminit                           ;     IRIS GL's pixelmap: the same for its map
  HND 0x1F6, hgl_unpack                           ;     GL_UNPACK_SWAP_BYTES
  HND 0x14C, hgl_stencil                          ; IRIS GL's stencil
  HND 0x160, hgl_tcdef                            ; a copy into texture memory (u.hi FF makes it)
  HND 0x14A, hgl_dispoly                          ; displacepolygon
  HND 0x12B, hgl_poffset                          ; IRIX 6.2's glPolygonOffsetEXT
  HND 0x122, hgl_hist                             ; IRIX 6.2's glHistogramEXT, glMinmaxEXT
  HND 0x121, hgl_convpar                          ; EXT_convolution's parameters (kept for glGet),
  HND 0x18E, hgl_convpar                          ; IRIX 6.2's and 5.3's
  HND 0x123, hgl_minmax
  HND 0x084, hgl_swmask                           ; swritemask, glStencilMask
  HND 0x0BD, hgl_glcfg                            ; OpenGL (gfx/hlegl.asm): __venice_config
  HND 0x057, hgl_glbgn                            ;   glBegin(mode): u.lo 57 + mode
  HND 0x058, hgl_glbgn
  HND 0x059, hgl_glbgn
  HND 0x05A, hgl_glbgn
  HND 0x05B, hgl_glbgn
  HND 0x05C, hgl_glbgn
  HND 0x05D, hgl_glbgn
  HND 0x05E, hgl_glbgn
  HND 0x05F, hgl_glbgn
  HND 0x060, hgl_glbgn
  HND 0x072, hgl_glc3f                            ;   glColor3f, glColor4f
  HND 0x073, hgl_glc4f
  HND 0x06E, hgl_n3f                              ;   glNormal3f
  HND 0x06F, hgl_n3i                              ;   glNormal3i, 3s, 3b (the CP's / (2^31 - 1),
  HND 0x07A, hgl_n3s                              ;     / 32767, / 127)
  HND 0x07B, hgl_n3b
  HND 0x090, hgl_glrot                            ;   glRotatef
  HND 0x091, hgl_glvp                             ;   glViewport
  HND 0x0C8, hgl_glsc                             ;   glScissor
  HND 0x098, hgl_glena                            ;   glEnable, glDisable
  HND 0x099, hgl_gldis
  HND 0x09B, hgl_glcullface                       ;   glCullFace, glFrontFace
  HND 0x09C, hgl_glfrontface
  HND 0x077, hgl_glmat                            ;   glMaterialfv
  HND 0x078, hgl_glmati                           ;   glMaterialiv (the release's rule: gl_icv)
  HND 0x079, hgl_gllight                          ;   glLightfv
  HND 0x07F, hgl_gllighti                         ;   glLightiv (gl_icv)
  HND 0x081, hgl_gllm                             ;   glLightModeli (gl_icv)
  HND 0x056, hgl_glcm                             ;   glColorMaterial
  HND 0x0A5, hgl_glsfunc                          ;   glStencilFunc, glStencilOp, glClearStencil
  HND 0x0A6, hgl_glsop
  HND 0x08A, hgl_glsclr
  HND 0x0A4, hgl_glcmask                          ;   glColorMask
  HND 0x100, hgl_wmpack                           ;   IRIS GL's RGBwritemask / wmpack
  HND 0x093, hgl_clipdef                          ;   clip planes: clipplane / glClipPlane's plane,
  HND 0x130, hgl_clipon                           ;     IRIS GL's on / off
  HND 0x10E, hgl_evdef                            ;   evaluators (NURBS surfaces): a patch,
  HND 0x10F, hgl_evpt2                            ;     its points (2, 3, 4 coordinates),
  HND 0x110, hgl_evpt3
  HND 0x111, hgl_evpt4
  HND 0x007, hgl_evbgn                            ;     a mesh of them, its (s, t) vertices,
  HND 0x039, hgl_evc2
  HND 0x105, hgl_evend                            ;     the surface's end
  HND 0x1B9, hgl_evdef1                           ;   OpenGL's curves: a map (u.hi B9), points of
  HND 0x1BF, hgl_evpt1                            ;     1 coordinate (any map's), a map off
  HND 0x1F2, hgl_evdis                            ;     (u.hi F2, either kind's), glEvalCoord1
  HND 0x076, hgl_evc1
  HND 0x0A2, hgl_glbf                             ;   glBlendFunc, glBlendEquationEXT
  HND 0x0A3, hgl_glbeq
  HND 0x09A, hgl_glaf                             ;   glAlphaFunc
  HND 0x087, hgl_glclear                          ;   glClear
  HND 0x0AD, hgl_glerrrec                         ;   a GL error recorded (glGetError's)
  HND 0x172, h_finish                             ;   glFinish's flush (u.hi 72 {1}: a readback)
  HND 0x1E7, hgl_glget, ANS                       ;   readbacks: glGet*
  HND 0x1E8, hgl_glerr, ANS                       ;     glGetError
  HND 0x1ED, hgl_glstip, ANS                      ;     glGetPolygonStipple
  HND 0x1EE, hgl_glcur, ANS                       ;     the current values
  HND 0x1E2, hgl_glclip, ANS                      ;     glGetClipPlane
  HND 0x07C, hgl_gllget, ANS                      ;     glGetLight
  HND 0x07D, hgl_glmget, ANS                      ;     glGetMaterial
  HND 0x07E, hgl_gltgget, ANS                     ;     glGetTexGen
  HND 0x191, h_gethist                            ;     glGetHistogramEXT, glGetMinmaxEXT
  HND 0x193, h_getmm
  HND 0x088, hgl_glcval                           ;   glClearColor, glClearIndex (glClearAccum)
  HND 0x089, hgl_glcdep                           ;   glClearDepth
  HND 0x092, hgl_gldr                             ;   glDepthRange
  HND 0x0F1, hgl_gldb                             ;   glDrawBuffer
  HND 0x0F2, hgl_glrb                             ;   glReadBuffer
  HND 0x0F3, hgl_rp2f                             ;   glRasterPos (2, 3, 4 floats or integers)
  HND 0x0F4, hgl_rp2i
  HND 0x0F5, hgl_rp3f
  HND 0x0F6, hgl_rp3i
  HND 0x0F7, hgl_rp4f
  HND 0x0F8, hgl_rp4i
  HND 0x0F9, hgl_glrectf                          ;   glRect (floats, integers): a GL_POLYGON
  HND 0x0FA, hgl_glrecti
  HND 0x0AE, hgl_bitmap                           ;   glBitmap: a tile, the move after (B0 nothing)
  HND 0x0B1, hgl_bmend
  HND 0x0AF, hgl_bitmapaf                         ;     (through the CP's swap modes, two-word rows)
  HND 0x0B3, hgl_glstipple                        ;   glPolygonStipple (IRIS GL's pattern rows)
  HND 0x337, hgl_glbank                           ;   the kernel's: the bank on display; from 6.1's cp.u on where
  HND 0x339, hgl_glbank                           ;     what is read lies, and the banks by p.hi 39
  HND 0x080, hgl_gllmf                            ;   glLightModelfv
  HND 0x061, hgl_glcolx                           ;   glColor's integer forms
  HND 0x062, hgl_glcolx
  HND 0x063, hgl_glcolx
  HND 0x064, hgl_glcolx
  HND 0x065, hgl_glcolx
  HND 0x066, hgl_glcolx
  HND 0x067, hgl_glcolx
  HND 0x068, hgl_glcolx
  HND 0x069, hgl_glcolx
  HND 0x06A, hgl_glcolx
  HND 0x074, hgl_glcolx
  HND 0x075, hgl_glcolx
  HND 0x070, hgl_glindexi                         ;   glIndex (colour-index mode)
  HND 0x071, hgl_glindexf
  HND 0x082, hgl_imask                            ;   glIndexMask, writemask (colour-index mode)
  HND 0x150, hgl_cimax                            ;   the largest colour index (colour-index mode)
  HND 0x14B, hgl_auxplanes                        ;   the window's overlay, underlay and popup planes
  HND 0x09F, hgl_glpusha                          ;   glPushAttrib, glPopAttrib (the GEs' part)
  HND 0x0A0, hgl_glpopa
  HND 0x001, hgl_bgn                              ; IRIS GL (gfx/hlegl.asm): bgnpoint
  HND 0x002, hgl_bgn                              ;   bgnline
  HND 0x003, hgl_bgn                              ;   bgnclosedline
  HND 0x004, hgl_bgn                              ;   bgnpolygon
  HND 0x005, hgl_bgn                              ;   bgntmesh
  HND 0x006, hgl_bgn                              ;   bgnqstrip
  HND 0x008, hgl_end                              ;   end
  HND 0x151, hgl_depthcue                         ;   depthcue: on / off
  HND 0x152, hgl_rgbrange                         ;     lRGBrange, lshaderange
  HND 0x153, hgl_fogon                            ;   fogvertex(FG_ON / FG_OFF)
  HND 0x154, hgl_fogdef                           ;   fogvertex's definition
  HND 0x0A7, hgl_glfogf                           ;   glFogf(v)
  HND 0x0A8, hgl_glfogi                           ;   glFogi(v)
  HND 0x0AB, hgl_gltexgen                         ;   glTexGen's planes {coord, pname, 4 floats}
  HND 0x0AC, hgl_gltexgen                         ;     and its mode {coord, 0x2500, mode}
  HND 0x052, hgl_pclos                            ;   rectf / polf / pclos's end in libgl's
                                                  ;   wstate + 0x88 mode (GLC_OLDPOLYGON): END's
                                                  ;   triangles, then the outline
  HND 0x009, hgl_swaptmesh                        ;   swaptmesh
  HND 0x00A, hgl_v2f                              ;   vertices
  HND 0x00C, hgl_v2i
  HND 0x00F, hgl_v3f
  HND 0x011, hgl_v3i
  HND 0x014, hgl_v4f
  HND 0x016, hgl_v4i                              ;   glVertex4i, 4s
  HND 0x00D, hgl_v2s                              ;   (shorts, then those from a low half; doubles)
  HND 0x00E, hgl_v2sl
  HND 0x012, hgl_v3s
  HND 0x013, hgl_v3sl
  HND 0x017, hgl_v4s
  HND 0x018, hgl_v4sl
  HND 0x00B, hgl_v2d
  HND 0x010, hgl_v3d
  HND 0x015, hgl_v4d
  HND 0x01A, hgl_c3f                              ;   colours
  HND 0x01B, hgl_c3i
  HND 0x01E, hgl_c4f
  HND 0x01F, hgl_c4i
  HND 0x01C, hgl_c3s
  HND 0x01D, hgl_c3sl
  HND 0x020, hgl_c4s
  HND 0x021, hgl_c4sl
  HND 0x022, hgl_cpack
  HND 0x023, hgl_color
  HND 0x024, hgl_colorf
  HND 0x06B, hgl_loadmatrix                       ;   matrices
  HND 0x06C, hgl_multmatrix
  HND 0x08B, hgl_mmode
  HND 0x08C, hgl_translate
  HND 0x08D, hgl_scale
  HND 0x08E, hgl_push
  HND 0x08F, hgl_pop
  HND 0x127, hgl_rotx
  HND 0x128, hgl_roty
  HND 0x129, hgl_rotz
  HND 0x12E, hgl_viewport                         ;   the window's state
  HND 0x12F, hgl_scrmask
  HND 0x137, hgl_colormode
  HND 0x1A2, hgl_loadbanks
  HND 0x0A9, hgl_linewidth
  HND 0x159, hgl_linesmooth                       ;   linesmooth (sm_block: kind 5 lines)
  HND 0x15A, hgl_pntsmooth                        ;   pntsmooth (kind 6 points)
  HND 0x107, hgl_mspnt                            ;   msshape: round multisampled points (kind 12)
  HND 0x1CC, hgl_sphmode                          ;   the fast spheres: sphere mode,
  HND 0x1D4, hgl_sphcolor                         ;   their colour,
  HND 0x1D3, hgl_sphdraw                          ;   a sphere
  HND 0x15B, hgl_polysmooth                       ;   polysmooth (kind 7 triangles)
  HND 0x0BF, hgl_glhint                           ;   glHint: POINT_ and LINE_SMOOTH_HINT
  HND 0x0BE, hgl_eflag                            ;   glEdgeFlag: GL_TRIANGLES' edges under LINE
  HND 0x0AA, hgl_pntsize
  HND 0x085, hgl_clear                            ;   clear
  HND 0x086, hgl_acbuf                            ;   acbuf / glAccum: the accumulation buffer
  HND 0x14E, hgl_acsize                           ;   its size (none: acbuf does nothing)
  HND 0x144, hgl_ms                               ;   multisampling: u.hi 44's state (IRIS GL's
  HND 0x145, hgl_mspat                            ;     mssample, msalpha, msmask), u.hi 45's sample
  HND 0x14F, hgl_mslay                            ;     places, u.hi 4F's layout,
  HND 0x097, hgl_glsmask                          ;     glSampleMaskSGIS
  HND 0x149, hgl_selmode                          ;   picking: select mode (gselect, pick)
  HND 0x148, hgl_feedback                         ;   feedback (IRIS GL), its passthrough
  HND 0x198, hgl_passthru
  HND 0x108, h_rdstart                            ;   bbox2's rdata page
  HND 0x109, h_rdfinish
  HND 0x0E5, hgl_glrmode                          ;   OpenGL: glRenderMode, glFeedbackBuffer's
  HND 0x0BB, hgl_glfbtype                         ;   type, its bitmaps and pixels, glPassThrough
  HND 0x0BC, hgl_gldrawother
  HND 0x0B6, hgl_glpass
  HND 0x0B7, hgl_initnames                        ;     the name stack
  HND 0x0B8, hgl_loadname
  HND 0x0B9, hgl_pushname
  HND 0x0BA, hgl_popname
  HND 0x141, hgl_blendfunction                    ;   blending
  HND 0x143, hgl_logicop                          ;   logic ops: logicop, glLogicOp
  HND 0x0A1, hgl_gllogicop
  HND 0x178, hgl_lstyle                           ;   line stipple: setlinestyle, lsrepeat,
  HND 0x179, hgl_lsrepeat                         ;     glLineStipple
  HND 0x09E, hgl_gllstip
  HND 0x09D, hgl_glpmode                          ;   glPolygonMode
  HND 0x096, hgl_blendcolor
  HND 0x094, hgl_shademodel                       ;   shading, culling, the vertex grid
  HND 0x138, hgl_face
  HND 0x13A, hgl_subpixel
  HND 0x139, hgl_concave                          ;   concave polygons (cc_end)
  HND 0x13E, hgl_zbuffer                          ;   the depth test
  HND 0x095, hgl_zfunction
  HND 0x083, hgl_zwritemask
  HND 0x019, hgl_n3f                              ;   normals, texture coordinates
  HND 0x026, hgl_nv                               ;   a normal and a vertex (cp_nv6f)
  HND 0x025, hgl_cv                               ;   a colour and a vertex (gl_n_c3f's merge)
  HND 0x031, hgl_t2f
  HND 0x02C, hgl_t3f                              ;   t3f, glTexCoord3f (the sweep of 2026-11-29)
  HND 0x036, hgl_t1f                              ;   glTexCoord1f
  HND 0x033, hgl_t2i                              ;   glTexCoord2i
  HND 0x038, hgl_t1i                              ;   glTexCoord1i
  HND 0x027, hgl_t4f                              ;   glTexCoord4f, 4i (q kept)
  HND 0x029, hgl_t4i
  HND 0x02E, hgl_t3i                              ;   IRIS GL's t3i, shorts and doubles
  HND 0x034, hgl_t2s
  HND 0x035, hgl_t2sl
  HND 0x02F, hgl_t3s
  HND 0x030, hgl_t3sl
  HND 0x02A, hgl_t4s
  HND 0x02B, hgl_t4sl
  HND 0x032, hgl_t2d
  HND 0x02D, hgl_t3d
  HND 0x028, hgl_t4d
  HND 0x132, hgl_lighting                         ;   lighting
  HND 0x124, hgl_nmode
  HND 0x04D, hgl_lmcolor
  HND 0x04B, hgl_material
  HND 0x04C, hgl_backmaterial
  HND 0x133, hgl_unbindback
  HND 0x136, hgl_lmodel
  HND 0x134, hgl_light
  HND 0x135, hgl_unbindlight
  HND 0x15E, h_texload                            ;   textures: a download (data: p.hi FC {1})
  HND 0x15F, h_texnocopy                          ;     OpenGL's load of a level (or to the host)
  HND 0x06D, hgl_texbind                          ;     bind
  HND 0x15D, hgl_notex                            ;     off
  HND 0x19D, hgl_texreg                           ;     a texture-unit register (bind, blend colour)
  HND 0x164, hgl_xtab                             ;     sharpen's and detail's tables (the GEs')
  HND 0x165, hgl_xtab
  HND 0x166, hgl_xsend                            ;     ... sent to the raster
  HND 0x167, hgl_xsend
  HND 0x162, hgl_tlwords                          ;     the lookup table's words (the GEs')
  HND 0x163, hgl_tlsend                           ;     ... sent to the raster
  HND 0x0D4, hgl_gltexenv                         ;     OpenGL: glTexEnv's mode
  HND 0x0D7, hgl_gltexparam                       ;       glTexParameter: filters, wraps
  HND 0x0DA, hgl_glteximg0                        ;       glTexImage2D: a texture not mipmapped
  HND 0x17B, hgl_pattern                          ;   the polygon pattern: its rows
  HND 0x17A, hgl_patton                           ;     on / off
  HND 0x146, hgl_afunction                        ;   the alpha test
  HND 0x13C, hgl_polymode                         ;   polymode: surfaces as edges or vertices
  HND 0x113, hgl_movef                            ;   move / draw: move
  HND 0x114, hgl_movei
  HND 0x115, hgl_drawf                            ;     draw
  HND 0x116, hgl_drawi
  HND 0x117, hgl_rmvf                             ;     rmv, rdr
  HND 0x118, hgl_rmvi
  HND 0x119, hgl_rdrf
  HND 0x11A, hgl_rdri
  HND 0x11B, hgl_pmvf                             ;     pmv, rpmv: a filled polygon
  HND 0x11C, hgl_pmvi
  HND 0x11D, hgl_rpmvf
  HND 0x11E, hgl_rpmvi
  HND 0x11F, hgl_curveit                          ;     curveit: crv, crvn, rcrv, rcrvn
  HND 0x04E, hgl_pdrf                             ;     pdr, rpdr
  HND 0x04F, hgl_pdri
  HND 0x050, hgl_rpdrf
  HND 0x051, hgl_rpdri
  HND 0x169, hgl_tgon                             ;   texgen: on / off
  HND 0x16A, hgl_tgdef                            ;     a definition
  HND 0x17F, hgl_wpix                             ;   writeRGB, writepixels
  HND 0x17E, hgl_rectw                            ;     rectwrite
  HND 0x173, hgl_cmov                             ;   text: the raster position
  HND 0x176, hgl_strbgn                           ;     a string: begin
  HND 0x175, hgl_char                             ;     a character
  HND 0x177, hgl_strend                           ;     end (the position advances)
  HND 0x31D, h_window                             ; the kernel: the context's window
  HND 0x10B, h_rd_one                             ; IRIS GL's start: a readback (1)
  HND 0x16B, h_getcolor                           ; getcolor: a readback (the current index)
  HND 0x16E, h_getcmat                            ; getmatrix: a readback (the current matrix)
  HND 0x16F, h_getmat                             ; getvmatrix: a readback (the viewing matrix)
  HND 0x170, h_getpmat                            ; getpmatrix: the projection matrix
  HND 0x171, h_gettmat                            ; gettmatrix: the texture matrix
  HND 0x16C, h_getgpos                            ; getgpos: the graphics position
  HND 0x16D, h_getcpos                            ; getcpos: the character position
  HND 0x1A1, h_getscrbox                          ; getscrbox: the clip box
  HND 0x186, h_rdpixf                             ; ... through the GEs' float path
  HND 0x180, h_rectrd                             ; IRIS GL's rectread: 16 bits a pixel
  HND 0x181, h_rdpixels                           ;   readpixels: a row of them, 16 bits
  HND 0x182, h_rdrgb                              ;   readRGB: 32
  HND 0x187, h_rdpix                              ; glReadPixels' rectangle (read by u.hi FF)
  HND 0x1FF, h_pixgo                              ; a pixel transfer goes: copies, reads
  HND 0x30A, h_msg                                ; the kernel: a message when the pipe gets here
  HND 0x311, h_odmaset                            ; the kernel: a locked user buffer for the ODMA
  HND 0x312, h_feed                               ; the kernel: PICKFEED when the buffer's filled
  HND 0x30B, h_kmap                               ; the kernel's message pages: ALIVE, PRINTF
  HND 0x30C, h_rmap                               ; the context's readback pages
  HND 0x30D, h_kpcx                               ; the context's kernel page (PC, RESTART, idma_cnt)
  HND 0x30E, h_lcpage                             ; the context's light-context pages
  HND 0x315, h_lsave                              ; save the light context
  HND 0x313, h_initctx                            ; a new context's state (GE_INIT_CONTEXT)
  HND 0x314, h_bank                               ; select a GE state bank
  HND 0x316, h_activate                           ; activate a context
  HND 0x319, h_lrest                              ; the light context restored
  HND 0x31E, h_widmode                            ; a window ID's display mode (DG2 SRAM, the IMP)
  HND 0x31F, h_swapid                             ; the swap: the DG2 runs, the retrace sequence id
  HND 0x3FD, h_resume                             ; the CP's PC / RESTART: a suspended command goes on
  HND 0x3FE, h_idmacnt                            ; the light context's size, for the restore
hnd_table_end:

; kmap's PRINTF (ge.u's: "GE7: Reality GE running...(sherwood-root 9410312049 SS=0x8000 HS=0x1c) \n";
; the kernel prints it as "RE pipe 0: GE7: ...").  The Onyx's comes from GE 0
s_alive:    db "GE7: Reality GE running...(venice HLE) ", 10, 0
s_alive_end:
align 4
msg_fill:   dd 1, 2, 3, 4, 5, 6, 7                ; (its messages' end: a burst filled up)
rd_one:     dd 1                                  ; (h_rd_one's answer)
; h_texnocopy's texel kinds (u.hi 5F word 9's low byte, DST_TEXEL_*: 1 I_16, 2 I_12A_4, 3 IA_8, 4
; RGB_5, 5 RGBA_4, 6 IA_12, 7 RGBA_8, 8 RGB_12, 9 RGBA_12): the components each takes, a bit a
; count (CONFIRMED 2026-12-05 by injection into the JIT's ge.u: any other count reads the CP's
; stream out of step, each kind reading its own count of values a texel)
align 4
nc_kcomp:   dd 1 << 1, 1 << 1 | 1 << 2, 1 << 1 | 1 << 2, 1 << 3, 1 << 4, 1 << 2, 1 << 3 | 1 << 4
            dd 1 << 3, 1 << 4
; nc_cv's conversions: {scale, magic, shift, mask}, the scale and the magic number ge.u's own (its
; table at 0xFFF13D10 in 6.2's ge.u, INFERRED from its stages; CONFIRMED by injection, every value;
; RGB_5's follow it, their scales as doubles: CONFIRMED 2026-12-31, all 125 steps' first values)
NC_16       equ 0                                 ; I_16: 65535/65536, 128.0, the low 16 bits
NC_12       equ 1                                 ; the 12-bit kinds: 4095/4096, 2048.0, low 12
NC_8        equ 2                                 ; RGBA_8: 255/256, 32768.0, low 8
NC_4        equ 3                                 ; RGBA_4: 15/16, 128.03125, bits 15:12
NC_IA8      equ 4                                 ; IA_8: 255/256, 128.001953125, bits 15:8
NC_R5       equ 5                                 ; RGB_5, component k's NC_R5 + k: 31/32, 4.015625,
NC_G6       equ 6                                 ; bits 20:16; 63/64, 4096.0078125, bits 10:5;
NC_B5       equ 7                                 ; 31/32, 128.015625, bits 15:11
nc_cvt:     dd 0x3F7FFF00, 0x43000000, 0, 0xFFFF
            dd 0x3F7FF000, 0x45000000, 0, 0xFFF
            dd 0x3F7F0000, 0x47000000, 0, 0xFF
            dd 0x3F700000, 0x43000800, 12, 0xF
            dd 0x3F7F0000, 0x43000080, 8, 0xFF
            dd 0x3F780000, 0x40808000, 16, 0x1F
            dd 0x3F7C0000, 0x45800010, 5, 0x3F
            dd 0x3F780000, 0x43000400, 11, 0x1F
nc_2m32:    dd 0x2F800000                         ; 2^-32
align 64
run_odd:    dd 1, 3, 5, 7, 9, 11, 13, 15          ; hle_run: the words of eight entries,
            times 8 dd 0
run_tags:   dq 0x3ff << 3                         ; and an entry's command number
NC_TSETS    equ 8                                 ; h_texnocopy's tables (nc_tabfor): the kinds kept,
NC_TSET     equ 64 + 4 * 256 * 4                  ; and one's bytes

section .data
align 8
g_hle:      dd 0                                  ; 1: the HLE for a pair it knows (B2R sets it
                                                  ; unless --jit; getest with GETEST_HLE)
            dd 0
g_hle_apart: dd 0                                 ; 1: every primitive has a draw record of its own
                                                  ; (gfx/hlegl.asm hgl_end_r; getest's GETEST_TWIN)
            align 8
g_hle_seq:  dq 0                                  ; a file HANDLE: every command decoded, as repipe
                                                  ; --cmdseq writes them (getest GETEST_HLESEQ)
g_hle_draw: dq 0                                  ; void (*)(draw_t *, u32 k): where hle_put sends
                                                  ; the draw records instead of the draw list
                                                  ; (getest -r: into the .rast)
g_hle_tcopy: dq 0                                 ; void (*)(tcb_t *): where a copy into texture
                                                  ; memory goes (getest -r: a 0x07 group; 0: raster.asm
                                                  ; raster_gl_tcopy)
g_hle_texw: dq 0                                  ; void (*)(u32 place, u32 *, u32 n): where a texture
                                                  ; download's words go instead of texture memory
                                                  ; (raster.asm raster_tex_words; getest -r: the .rast)

PIPE_STATE hle
g_hle_on:   resd 1                                ; 1: the HLE has the pipe; 2: gfx/pipe.asm keeps
                                                  ; the entries till GE_GOTO (hle_image, hle_ucode)
g_hle_vf:   resd 1                                ; the pair in use: its VF_* (ver_apply)
g_hle_ver:  resq 1                                ; ... its ucode_vers entry (0: none)
cmd_words_ptr: array 1024 * 2                     ; cmd_table expanded: 0 = not in the table
cmd_fn_ptr: array 1024 * 8                        ; hnd_table expanded: 0 = nothing to carry out
cmd_arg_ptr: array 1024 * 8                       ; (HND's ANS: the answer's routine, h_glans')
run_tab_ptr: array 1024 * run_t_size              ; a run_t for each number on the pipe (hle_run)
buf_ptr:    array HLE_WMAX * 4                    ; the command's words
bank_cur:   resq 1                                ; the selected bank (p.hi 14), a bank_t
seen_unk:   resd 32                               ; tags logged as unknown (a bit each)
seen_short: resd 32                               ; tags logged as cut short
cur_tag:    resd 1                                ; the command in progress (0: idle)
cur_raw:    resd 1                                ; ... its number on the pipe (hle_tag)
cur_inband: resd 1                                ; 1: it came in-band
cur_need:   resd 1                                ; its words (NEED_TAG: up to the next tag; NEED_OVER)
cur_have:   resd 1                                ; its words so far
cur_count:  resd 1                                ; W_CNT: cmd_table's entry until word k has come, then
            resd 1                                ; 1 (cur_need is its words); 0: another kind
n_cmds:     resq 1                                ; commands decoded
n_inband:   resq 1                                ; ... of them in-band
n_unknown:  resq 1                                ; distinct unknown tags
n_short:    resq 1                                ; commands cut short
n_susp:     resq 1                                ; commands suspended (suspend)
n_none_ptr: array 1024 * 8                        ; decoded with no routine, a count a tag (cmd_done),
none_w0_ptr: array 1024 * 4                       ; its first one's first word,
none_var:   resd 1024 / 32                        ; and a bit a tag: a later first word differed
seq_n:      resq 1                                ; GETEST_HLESEQ: the line number,
seq_len:    resq 1                                ; the bytes waiting
seq_buf_ptr: array SEQ_BUF + 4096                 ; and those
seen_img_ptr: array 65536 / 8                     ; hle_image: a bit per handler address
id_cp_h:    resq 1                                ; the CP image being loaded: its hash and words
id_ge_h:    resq 1                                ; (hle_cpnew, hle_cpword), and ge.u's (hle_ucode)
id_cp_n:    resd 1
id_ge_n:    resd 1
gld_at:     resd 1                                ; behind an FCG (hle_ucode): the p.hi 05 in hand,
gld_pos:    resd 1                                ; its address, its words so far and in all
gld_end:    resd 1
; the host protocol: the pages the kernel gave for the GEs' messages, and the banks
banks_ptr:  array BANKS * bank_t_size
kl_pa:      resd 1                                ; p.hi 0B: the messages' page list (kmap) ...
kl_n:       resd 1                                ; ... its word count
k_vec:      resd 1                                ; ... the GEF interrupt's vector (behind an FCG
k_dst:      resd 1                                ; its level, and its destination)
ctx_n:      resd 1                                ; activations (p.hi 16)
rd_pending: resd 1                                ; 1: a u.hi 87 read waits for its u.hi FF, 2 a u.hi 86,
                                                  ; 3 a u.hi 80 (rectread), 4 a u.hi 81
                                                  ; (readpixels), 5 a u.hi 82 (readRGB)
rd_span:    resd 4                                ; 4 and 5: the row of pixels (hx_rdrect's words),
rd_count:   resd 1                                ; the count that goes before them, and 1 while the
rd_lead:    resd 1                                ; read that u.hi FF makes has one (rd_answer)
rd_mode:    resb rdm_t_size                       ; a GL context's read (h_pixgo: hgl_rdmode)
rd_col:     resd 1                                ; getcolor's answer (h_getcolor)
rd_cz:      resd 2                                ; a zoomed copy's answer (h_cpzoom)
ld_kind:    resd 1                                ; a DG2 load (h_fc): 1 a cursor glyph (u.lo ED),
ld_base:    resd 1                                ; 2 the gamma table (u.lo EB); its SRAM; 3 a
                                                  ; texture download's data (u.hi 5E: hgl_texmore)
ld_buf:     resd 32                               ; ge.u's chunk of 32 words
msg_wcs:    resd 1                                ; 1: msg's next message has the WC Save (h_feed)
nc_logged:  resd 1                                ; h_texnocopy's notes, logged once each (bits)
nc_nseen:   resd 1                                ; h_texnocopy's formats not modelled, logged
nc_seen:    resd 3 * 16                           ;   (components, [3][00], [3][05]) each
nc_w:       resd 1                                ; h_texnocopy: the data's width and height (the
nc_h:       resd 1                                ; level's, or its part's; a 3D texture's H D), a 3D
nc_d:       resd 1                                ; texture's depth D (0: 2D) and its slices' height H
nc_h3:      resd 1
nc_part:    resd 1                                ; 1: part of a level into texture memory (.part):
nc_px:      resd 1                                ; its first column and row in the level, the level's
nc_py:      resd 1                                ; width and height, and the place of the words that
nc_lw:      resd 1                                ; wait in nc_buf
nc_lh:      resd 1
nc_pat:     resd 1
nc_cols:    resd 1                                ; texture memory's order (h_texnocopy .mem): a
nc_chunk:   resd 1                                ; strip's columns, a slice's row pair's words in
nc_k:       resd 1                                ; it, a group's slices and columns, a slice's
nc_gw:      resd 1                                ; rows; the group's first slice, the strip's first
nc_hs:      resd 1                                ; column, the row pair's first row, the slice in
nc_z0:      resd 1                                ; the group, its row pair's first row in the data
nc_x0:      resd 1
nc_y0:      resd 1
nc_zs:      resd 1
nc_yb:      resd 1
alignb 8
nc_data:    resq 1
nc_kind:    resd 1                                ; h_texnocopy: 0 RGBA bytes, 1 RGB, 2 luminance bytes
nc_stride:  resd 1                                ;   or any 16-bit kind (nc_lgen), 3 any 32- or 64-bit
                                                  ;   (nc_gtexel, nc_wk); luminance's bytes a row
nc_rbits:   resq 1                                ; kind 3: a row's bits, a texel's, its components
nc_bits:    resd 1                                ;   and their widths (R first), the data's words,
nc_nc:      resd 1                                ;   and the CP's 0x201 swap (1) or none
nc_fw:      resd 4
nc_fp:      resd 4                                ;   kinds 3 and 2 read so (nc_lgen): each one's place
nc_fo:      resd 4                                ;   in a texel's bits and order word, [3][00]'s low
nc_one:     resd 1                                ;   half, and what turns the texels round (nc_gval)
nc_fx:      resd 1
nc_lgen:    resd 1                                ; kind 2 read a field at a time (nc_gval): 1
nc_tk:      resd 1                                ; word 9's texel kind (nc_kcomp), its slices (1, 2
nc_ns:      resd 1                                ;   or 4: 16, 32 or 64 bits) and log2 of twice
nc_sh:      resd 1                                ;   that (a column pair's words in a row pair)
nc_nw:      resd 1
nc_swap:    resd 1
nc_ctot:    resd 1                                ; h_texnocopy's u.hi 5F waiting for its data (the
nc_cn:      resd 1                                ; kernel's IDMAs, h_fc: nc_more): its words in all,
alignb 8                                          ; 39 + word 35 (0: none waits), and so far, the bank
nc_cbank:   resq 1                                ; it came in (bank_cur's), whose FC {1}s they are,
nc_cbuf_ptr: array NC_CMAX * 4, 4096              ; and they
alignb 8
nc_tab:     resq 1                                ; the level's tables (nc_tabfor), 0 without; a row's
nc_trow:    resd 1                                ;   bytes, each component's byte in a texel; the next
nc_toff:    resd 4                                ;   set to make; the level's kind (a set's first 16
nc_tnext:   resd 1                                ;   words), and the texel a set is made from
nc_tkey:    resd 16
nc_ttmp:    resd 16
nc_tsets_ptr: array NC_TSETS * NC_TSET            ; NC_TSETS of {its kind, 4 tables of 256 words}
nc_buf_ptr: array 256 * 4                         ; texture memory's words, 256 at a time
rd_words_ptr: array RD_WMAX * 4                   ; a read's answer (hx_read: at most the rmap count)
zero_words_ptr: array RD_WMAX * 4                 ; (never written: h_glzero's answer, h_lsave's)
dma_buf_ptr: array DMA_WMAX * 4, 4096             ; dma_read's answer
raw_w_ptr:  array RAW_MAX * 4                     ; behind an FCG, p.hi 15's words, for p.hi FE
raw_n:      resd 1                                ; (h_lsave, h_idmacnt), and how many
res_on:     resd 1                                ; 1: the command in progress is one h_resume put
res_at:     resd 1                                ; back, with this many words then, after p.hi FD's
res_w:      resd 2                                ; two (behind an FCG; seq_line)
prt_words:  resd 64                               ; kmap's PRINTF, a character a word
sbuf4:      resb 64                               ; log_tag / log_char_ / put_dec scratch
PIPE_STATE_END

; what hle_run needs of a command that it carries out whole, by its number on the pipe (hle_init)
struc run_t
  .fn:    resq 1                                  ; its routine
  .tag:   resw 1                                  ; the HLE's tag for it (hle_tag)
  .n:     resb 1                                  ; its words, its own first: 1 to RUN_WORDS (0: not one
                                                  ; that hle_run takes whole)
  .rest:  resb 1                                  ; a bit for each of its entries but the first
          resd 1
endstruc
RUN_WORDS       equ 8

; void hle_init(): cmd_table into cmd_words, hnd_table into cmd_fn, and what hle_run needs of both
; and of hgl_run into run_tab (once a machine: B2R's mpg_init path and getest; g_fcg is set by then)
hle_init:
  sub rsp, 40
  call hgl_init
  call hx_init
  add rsp, 40
  call put_tags
  lea rcx, [cmd_table]
  lea rdx, [cmd_table_end]
  call put_counts
  lea rcx, [hnd_table]                            ; the routines
  lea rdx, [hnd_table_end]
  call put_routines
  cmp dword [g_fcg], 0                            ; the Onyx's own
  je .bank
  lea rcx, [fcg_words]
  lea rdx, [fcg_words_end]
  call put_counts
.bank:
  mov rax, [banks_ptr]                            ; (bank 0 until a p.hi 14)
  mov [bank_cur], rax
  mov ecx, 1                                      ; hle_run's: a primitive's own commands (hgl_run),
.run:                                             ; each of a plain count of words, RUN_WORDS at most
  call hle_tag
  cmp eax, 0x200
  jae .run_next
  mov rdx, [cmd_words_ptr]
  movzx r9d, word [rdx + rax*2]
  lea edx, [r9 - 1]
  cmp edx, RUN_WORDS
  jae .run_next
  mov rdx, [cmd_fn_ptr]
  mov rdx, [rdx + rax*8]
  lea r8, [__ImageBase]
  sub rdx, r8
  lea r8, [hgl_run]
.run_find:
  mov r11d, [r8]
  test r11d, r11d
  jz .run_next
  add r8, 4
  mov r10d, r11d                                  ; what hle_run calls: the same ...
  btr r11d, RUN_PAIR_BIT
  jnc .run_one
  mov r10d, [r8]                                  ; ... or the next
  add r8, 4
.run_one:
  cmp r11, rdx
  jne .run_find
  AT_RVA r10, rdx
  mov r11d, ecx
  shl r11d, 4
  add r11, [run_tab_ptr]
  mov [r11 + run_t.fn], r10
  mov [r11 + run_t.tag], ax
  mov [r11 + run_t.n], r9b
  mov edx, 0xfe
  bzhi edx, edx, r9d
  mov [r11 + run_t.rest], dl
.run_next:
  inc ecx
  cmp ecx, 0x300
  jb .run
  ret
%if run_t_size != 16
%error "hle_init and hle_run take a run_t's 16 bytes as a shift"
%endif

; put_tags(): fcg_tags of fcg_twins.  Clobbers rax, rcx, rdx, r8
put_tags:
  push rsi
  push rdi
  lea rsi, [fcg_twins]
  lea rdi, [fcg_tags]
  lea r8, [rdi + 1024 * 2]
.one:
  movzx edx, word [rsi]
  add rsi, 2
  mov ecx, edx
  shr ecx, 10
  mov eax, TAG_NONE
  rep stosw
  and edx, eax                                    ; (TAG_NONE: ten bits)
  xchg eax, edx
  stosw
  cmp rdi, r8
  jb .one
  pop rdi
  pop rsi
  ret

; put_counts(CMD lines rcx up to rdx): into cmd_words.  A leaf
put_counts:
  mov r8, [cmd_words_ptr]
  lea r10, [cmd_odd - 2 * (CMD_PLAIN + 1)]
.one:
  cmp rcx, rdx
  jae .done
  movzx eax, word [rcx]
  mov r9d, eax
  and r9d, 0x3ff
  shr eax, 10
  cmp eax, CMD_PLAIN
  jbe .put
  movzx eax, word [r10 + rax*2]
.put:
  mov [r8 + r9*2], ax
  add rcx, 2
  jmp .one
.done:
  ret

; put_routines(HND lines rcx up to rdx): into cmd_fn.  A leaf
put_routines:
  mov r8, [cmd_fn_ptr]
  lea r11, [__ImageBase]
.fn:
  cmp rcx, rdx
  jae .fns
  mov r9d, [rcx]
  mov eax, r9d
  shr eax, 22
  and r9d, (1 << 22) - 1
  btr r9d, 21
  lea r9, [r9 + r11]                              ; (keeps the flags)
  jnc .put
  mov r10, [cmd_arg_ptr]                          ; (an answer's routine: h_glans runs it)
  mov [r10 + rax*8], r9
  lea r9, [h_glans]
.put:
  mov [r8 + rax*8], r9
  add rcx, 4
  jmp .fn
.fns:
  ret

; void hle_reset(): MPG RESET: a command in progress is dropped (the CP starts over: gfx/pipe.asm),
; the banks' suspended ones, and so is a u.hi 5F waiting for its data (h_texnocopy)
hle_reset:
  push rbx
  push rsi
  sub rsp, 40
  mov dword [cur_tag], 0
  mov dword [nc_ctot], 0
  mov rbx, [banks_ptr]
  mov [bank_cur], rbx
  mov esi, BANKS
.bank:
  call susp_drop
  add rbx, bank_t_size
  dec esi
  jnz .bank
  add rsp, 40
  pop rsi
  pop rbx
  ret

; u32 hle_cut(u32 tag ecx, u32 now edx) -> eax: getest -c's cut (gfx/pipe.asm pipe_cut), before a
; tagged store ecx.  With edx set (the store comes straight here) the command in progress ends now
; as hle_fifo would end it for that store (cmd_end), so the store then finds the HLE idle and the
; rest goes as without the cut; that is also what hle_finish does at a replay's end (cmd_end(0):
; the same, but that a user command short of its words is cut short there and suspended here,
; which carries out neither): 0.  Without, nothing changes: the command in progress's tag (0: none)
hle_cut:
  test edx, edx
  jz .stays
  sub rsp, 40
  call hle_tag
  mov ecx, eax
  call cmd_end
  add rsp, 40
  xor eax, eax
  ret
.stays:
  xor eax, eax
  cmp dword [cur_need], NEED_OVER                 ; (a W_CNT command carried out: none)
  cmovne eax, [cur_tag]
  ret

; ── which cp.u and ge.u (see the header) ────────────────────────────────────────────────────────

; rax = fnv_word(rax = hash, ecx = word): FNV-1a 64 over the word's bytes, low byte first.  A leaf;
; clobbers rcx, rdx, r8
fnv_word:
  mov r8, FNV_PRIME
  movzx edx, cl
  xor rax, rdx
  imul rax, r8
  movzx edx, ch
  xor rax, rdx
  imul rax, r8
  shr ecx, 16
  movzx edx, cl
  xor rax, rdx
  imul rax, r8
  movzx edx, ch
  xor rax, rdx
  imul rax, r8
  ret

; void hle_cpnew(): a CP image begins (gfx/pipe.asm: a p.hi F7 load after any other command)
hle_cpnew:
  mov dword [id_cp_n], 0
  mov rax, FNV_BASIS
  mov [id_cp_h], rax
  ret

; void hle_cpword(u32 word ecx): a word of a CP load: its address, its count, a data word (gfx/pipe.asm;
; not the padding after the count)
hle_cpword:
  mov rax, [id_cp_h]
  call fnv_word
  mov [id_cp_h], rax
  inc dword [id_cp_n]
  ret

; ver_t *rax = cp_known(): the first ucode_vers entry with the CP image just loaded (0: none).
; A leaf; clobbers rcx, rdx
cp_known:
  lea rax, [ucode_vers]
.one:
  lea rcx, [ucode_vers_end]
  cmp rax, rcx
  jae .none
  mov ecx, [id_cp_n]
  cmp ecx, [rax + ver_t.cp_n]
  jne .next
  mov rcx, [id_cp_h]
  cmp rcx, [rax + ver_t.cp_h]
  je .out
.next:
  add rax, ver_t_size
  jmp .one
.none:
  xor eax, eax
.out:
  ret

; void ver_apply(ver_t *rcx): a pair's settings: u.lo BD's and p.hi 37's word counts into cmd_words
; (cmd_table has W_TAG for both: their counts differ between the releases), its flags.  A leaf
ver_apply:
  mov [g_hle_ver], rcx
  mov eax, [rcx + ver_t.flags]
  mov [g_hle_vf], eax
  mov rdx, [cmd_words_ptr]
  mov eax, [rcx + ver_t.bd]
  mov [rdx + 0x0BD*2], ax
  mov eax, [rcx + ver_t.p37]
  mov [rdx + 0x337*2], ax
  ret

; u32 hle_ucode(u32 tag ecx, u32 word edx): gfx/pipe.asm, for each p.hi 03, 04 and 05 store and each
; data word of a p.hi 05: ge.u's hash, and at GE_GOTO the pair.  eax = what gfx/pipe.asm does with
; the entries it kept: 0 nothing (it kept none), 1 to the HLE (a known pair: it has the pipe),
; 2 to the JIT (it has the pipe).  Behind an FCG a p.hi 05's words are its address, its count and
; that many, and the one at GE_STAMP, with fcg_ge.u's build date, isn't hashed
hle_ucode:
  cmp ecx, 0x305
  je .word
  cmp ecx, 0x303
  je .boot
  cmp ecx, 0x304
  je .goto
  xor eax, eax
  ret
.boot:                                            ; GE_BOOTSTRAP: ge.u's loads come next
  mov dword [gld_pos], 0
  mov dword [id_ge_n], 0
  mov rax, FNV_BASIS
  mov [id_ge_h], rax
  xor eax, eax
  ret
.word:                                            ; a p.hi 05's word (its own first)
  cmp dword [g_fcg], 0
  je .hash
  mov eax, [gld_pos]
  inc dword [gld_pos]
  test eax, eax
  jnz .count
  mov [gld_at], edx
  mov dword [gld_end], 2
.count:
  cmp eax, 1
  jne .last
  add [gld_end], edx
.last:
  mov eax, [gld_pos]
  cmp eax, [gld_end]
  jb .stamp
  cmp eax, 2
  jb .stamp
  mov dword [gld_pos], 0                          ; (its last word: a new one comes next)
.stamp:
  cmp dword [gld_at], GE_STAMP
  je .not
.hash:
  mov rax, [id_ge_h]
  mov ecx, edx
  call fnv_word
  mov [id_ge_h], rax
  inc dword [id_ge_n]
.not:
  xor eax, eax
  ret
.goto:
  push rbx
  push rdi
  sub rsp, 40
  xor edi, edi                                    ; edi = the answer
  cmp dword [g_hle], 0
  je .out
  LOG "hle: GE_GOTO: cp.u "                       ; "GE_GOTO: cp.u N words, hash H; ge.u ..."
  call log_cp
  LOG "; ge.u ", DEC dword [id_ge_n], " words, hash ", HEX64 qword [id_ge_h], NL
  cmp dword [g_hle_on], 2
  jne .out                                        ; (nothing kept: the JIT has the pipe)
  lea rbx, [ucode_vers]
.find:
  lea rax, [ucode_vers_end]
  cmp rbx, rax
  jae .unknown
  mov eax, [id_cp_n]
  cmp eax, [rbx + ver_t.cp_n]
  jne .next
  mov rax, [id_cp_h]
  cmp rax, [rbx + ver_t.cp_h]
  jne .next
  mov eax, [id_ge_n]
  cmp eax, [rbx + ver_t.ge_n]
  jne .next
  mov rax, [id_ge_h]
  cmp rax, [rbx + ver_t.ge_h]
  je .found
.next:
  add rbx, ver_t_size
  jmp .find
.found:
  mov rcx, rbx
  call ver_apply
  mov dword [g_hle_on], 1
  mov edi, 1
  mov eax, [rbx + ver_t.name]
  AT_RVA rax, rcx
  LOG "hle: ", STR rax, ": venice HLE has the pipe", NL
  jmp .out
.unknown:
  mov dword [g_hle_on], 0
  mov edi, 2
  LOG "hle: not a cp.u / ge.u pair this HLE knows: venice JIT has the pipe", NL
.out:
  mov eax, edi
  add rsp, 40
  pop rdi
  pop rbx
  ret

; log_cp(): "N words, hash H" for the CP image just loaded
log_cp:
  sub rsp, 40
  mov ecx, [id_cp_n]
  call log_dec
  lea rcx, [s_words]
  call log_str
  mov rcx, [id_cp_h]
  call log_hex64
  add rsp, 40
  ret

; void hle_image(cp_t *rcx): after the CP loads (gfx/pipe.asm, at the next command).  With g_hle, a
; CP image of ucode_vers holds the pipe (g_hle_on = 2) till GE_GOTO (hle_ucode); any other is the
; JIT's (g_hle_on = 0).  For the log, a GL image is told by its user-lo dispatch: cp.u gives most
; of the 256 state-0 u.lo entries handlers of their own, where the textport image and the
; diagnostics' send them all to the one "bad cp cmd" handler (docs/re-cp.md "Microcode RAM and
; dispatch": entry i is RAM halfword i, low half first).  At least GL_HANDLERS distinct: GL, and a
; GL image no entry has is worth a line
hle_image:
  push rbx
  push rsi
  push rdi
  sub rsp, 32
  mov rsi, rcx
  mov rdi, [seen_img_ptr]
  xor eax, eax
  mov ecx, 65536 / 8 / 8
.clr:
  mov [rdi + rcx*8 - 8], rax
  dec ecx
  jnz .clr
  xor ebx, ebx                                    ; distinct handlers
  xor ecx, ecx                                    ; u.lo entry (state 0: the dispatch index)
.entry:
  mov eax, ecx
  shr eax, 1
  mov edx, [rsi + cp_t.ram + rax*4]
  test ecx, 1
  jz .low
  shr edx, 16
.low:
  movzx edx, dx
  bts [rdi], edx                                  ; (a bit string: rdi + edx / 8)
  jc .seen
  inc ebx
.seen:
  inc ecx
  cmp ecx, 256
  jb .entry
  mov qword [g_hle_ver], 0                        ; (no pair in use till GE_GOTO says so)
  mov dword [g_hle_vf], 0
  cmp dword [g_hle], 0
  je .jit
  call cp_known
  test rax, rax
  jz .unknown
  mov dword [g_hle_on], 2                         ; a cp.u the HLE knows: held till GE_GOTO
  LOG "hle: a cp.u this HLE knows ("
  call log_cp
  LOG "): the pipe keeps gfxinit's bootstrap till GE_GOTO", NL
  jmp .out
.unknown:
  cmp ebx, GL_HANDLERS
  jb .jit
  mov dword [g_hle_on], 0                         ; a GL image of another release
  LOG "hle: a GL image this HLE doesn't know (cp.u "
  call log_cp
  LOG "): venice JIT has the pipe", NL
  jmp .out
.jit:                                             ; the textport image, the diagnostics'
  cmp dword [g_hle_on], 0
  je .out                                         ; (logged only when it changes)
  mov dword [g_hle_on], 0
  LOG "hle: the CP holds another image: venice JIT has the pipe", NL
.out:
  add rsp, 32
  pop rdi
  pop rsi
  pop rbx
  ret

; hle_tag(ecx = a command's number on the pipe) -> eax: the HLE's, the Crimson's cp.u's: behind an
; FCG fcg_tags has it (TAG_NONE: no twin).  A leaf; keeps the rest
hle_tag:
  mov eax, ecx
  cmp dword [g_fcg], 0
  je .out
  lea rax, [fcg_tags]
  movzx eax, word [rax + rcx*2]
.out:
  ret

; void hle_fifo(u32 tag ecx, u32 word edx): one FIFO entry, while the HLE has the pipe
hle_fifo:
  push rbx
  push rsi
  push rdi
  sub rsp, 32
  mov ebx, ecx
  mov esi, edx
  test ebx, ebx
  jz .data
  call hle_tag
  mov edi, eax
  mov ecx, eax
  call cmd_end                                    ; a tagged store ends the command in progress
  mov [cur_raw], ebx
  mov ecx, edi
  mov edx, esi
  xor r8d, r8d
  call cmd_start                                  ; its own word is its first
  jmp .out
.data:
  cmp dword [cur_tag], 0
  je .inband
  mov ecx, esi
  call cmd_word
  jmp .out
.inband:
  mov ecx, esi                                    ; a data word at an idle CP: a command in-band
  and ecx, 0x3ff                                  ; (the header, none of the command's words)
  mov [cur_raw], ecx
  call hle_tag
  mov ecx, eax
  mov edx, esi
  mov r8d, 1
  call cmd_start
.out:
  add rsp, 32
  pop rdi
  pop rsi
  pop rbx
  ret

; u32 hle_run(const u64 *entries rcx, u32 n edx (1 or more), u32 position r8d) -> eax: the FIFO
; entries ({tag << 3, the word}: the ring's, the first at that position) that the HLE takes one
; after another, as hle_fifo would each: user commands and their data words.  It stops before a
; privileged command and before a word at an idle CP (in-band), which pipe_fifo_now has rules for,
; and when the HLE gives the pipe up: 0 is none.  The pipe thread's (gfx/pipe.asm).
;
; A primitive's own commands (gfx/hlegl.asm hgl_run: vertices, colours, glBegins), 99 in 100 of a
; game's and of 1 to 8 words, go to their routines at once when all their words are among the next
; eight entries (run_tab, hle_init): the words into buf with one store and in ymm5, and nothing of
; a command in progress is written, since none is.  Any other, and the last few entries of a run, go
; cmd_start's and cmd_word's way, a longer one's words but its last eight at a time.  Until
; 2026-12-19 each entry was a call of its own there, a light map's 16,384 words too: twice the time
; for a store; until 2026-12-20 each short command went that way too (docs/perf-ledger.md).
hle_run:
  push rbx
  push rsi
  push rdi
  push r12
  push r13
  push r14
  push r15
  sub rsp, 48
  mov rbx, rcx                                    ; rbx = the next entry, rsi past the last
  lea rsi, [rcx + rdx*8]
  mov r14, rcx
  mov [rsp + 40], r8d                             ; (the first's position)
  mov r15, [run_tab_ptr]
  xor r12d, r12d                                  ; r12: the last entry with seven more after it
  lea rax, [rsi - 8 * 8]                          ; (GETEST_HLESEQ: none: cmd_done writes each)
  cmp qword [g_hle_seq], 0
  cmove r12, rax
.next:
  cmp rbx, r12
  ja .slow
  mov eax, [rbx]
  and eax, 0x3ff << 3                             ; the command's number x 8
  cmp dword [cur_tag], 0
  jne .slow
  lea r9, [r15 + rax*2]                           ; its run_t
  movzx edx, byte [r9 + run_t.n]
  test edx, edx
  jz .slow                                        ; (a data word too: number 0)
  V4
  vmovdqu64 zmm16, [rbx]
  vptestmq k1, zmm16, [run_tags]{1to8}
  kmovb eax, k1
  test al, [r9 + run_t.rest]
  jnz .slow                                       ; (another command before its last word)
  vmovdqa64 zmm17, [run_odd]
  vpermd zmm16, zmm17, zmm16
  vmovdqa32 ymm5, ymm16
  V4_ELSE
  vmovdqu ymm0, [rbx]
  vmovdqu ymm1, [rbx + 32]
  vpbroadcastq ymm3, [run_tags]
  vpand ymm4, ymm3, ymm0
  vpand ymm3, ymm3, ymm1
  vpxor xmm2, xmm2, xmm2
  vpcmpeqq ymm4, ymm4, ymm2                       ; (-1: no command)
  vpcmpeqq ymm3, ymm3, ymm2
  vmovmskpd eax, ymm4
  vmovmskpd ecx, ymm3
  shl ecx, 4
  or eax, ecx
  xor eax, 0xff
  test al, [r9 + run_t.rest]
  jnz .slow
  vshufps ymm5, ymm0, ymm1, 0xdd                  ; words 0 1 4 5 | 2 3 6 7
  vpermq ymm5, ymm5, 0xd8
  V4_END
  mov rcx, [buf_ptr]
  vmovdqu [rcx], ymm5
  movzx r8d, word [r9 + run_t.tag]
  lea r13, [rbx + rdx*8]
  inc qword [n_cmds]
  call [r9 + run_t.fn]                            ; (as cmd_done: rcx = the words, edx how many, r8d
  mov rbx, r13                                    ; the tag, ymm5 the words again)
  jmp .next
.slow:
  cmp rbx, rsi
  jae .out
  mov rdi, rbx                                    ; edi = its position
  sub rdi, r14
  shr edi, 3
  add edi, [rsp + 40]
  FIELD r13d, [rbx], 3, 0x3ff                     ; the command's number
  test r13d, r13d
  jz .data
  cmp r13d, 0x300
  jae .out
  mov [g_pipe_pos], edi
  mov ecx, r13d
  call hle_tag
  cmp dword [cur_tag], 0                          ; it ends the one in progress
  je .idle
  mov [rsp + 32], eax
  mov ecx, eax
  call cmd_end
  mov eax, [rsp + 32]
.idle:
  mov [cur_raw], r13d
  mov ecx, eax
  mov edx, [rbx + 4]                              ; (the word)
  xor r8d, r8d
  call cmd_start
.one:
  add rbx, 8
.ran:
  cmp dword [g_hle_on], 1
  je .next
.out:
  vzeroupper
  call hgl_settle
  mov rax, rbx
  sub rax, r14
  shr eax, 3
  add rsp, 48
  pop r15
  pop r14
  pop r13
  pop r12
  pop rdi
  pop rsi
  pop rbx
  ret
.data:
  cmp dword [cur_tag], 0
  je .out
  mov r8d, [cur_have]
  mov r9d, [cur_need]                             ; r9d = the words to come before the last, as far
  dec r9d                                         ; as they are kept (cmd_word) and queued
  mov eax, HLE_WMAX
  cmp r9d, eax
  cmova r9d, eax
  sub r9d, r8d
  jbe .word                                       ; (this is the last, or one not kept)
  mov rax, rsi
  sub rax, rbx
  shr rax, 3
  cmp r9d, eax
  cmova r9d, eax
  mov r10, [buf_ptr]
  lea r10, [r10 + r8*4]
  xor ecx, ecx                                    ; ecx = the words copied
  V4
.eight:
  mov edx, r9d
  sub edx, ecx
  mov eax, 8                                      ; (of the entries left; bzhi takes a count's low
  cmp edx, eax                                    ; byte alone)
  cmova edx, eax
  mov eax, 0xff
  bzhi eax, eax, edx
  kmovb k2, eax
  vmovdqu64 zmm16{k2}{z}, [rbx + rcx*8]
  vptestmq k1{k2}, zmm16, [run_tags]{1to8}
  vpsrlq zmm16, zmm16, 32
  vpmovqd ymm16, zmm16
  kmovb r11d, k1
  test r11d, r11d
  jnz .tagged
  vmovdqu32 [r10 + rcx*4]{k2}, ymm16
  add ecx, 8
  cmp ecx, r9d
  jb .eight
  mov ecx, r9d
  jmp .copied
.tagged:                                          ; a command among them: the words before it
  tzcnt edx, r11d
  bzhi eax, eax, edx
  kmovb k2, eax
  vmovdqu32 [r10 + rcx*4]{k2}, ymm16
  add ecx, edx
  V4_ELSE                                         ; (up to a command, or r9d of them)
  vpbroadcastq ymm2, [run_tags]
.four:
  lea edx, [rcx + 4]
  cmp edx, r9d
  ja .one_word
  vmovdqu ymm0, [rbx + rcx*8]
  vptest ymm0, ymm2
  jnz .one_word
  vextracti128 xmm1, ymm0, 1
  vshufps xmm0, xmm0, xmm1, 0xdd
  vmovups [r10 + rcx*4], xmm0
  mov ecx, edx
  jmp .four
.one_word:
  cmp ecx, r9d
  jae .copied
  mov rdx, [rbx + rcx*8]
  test edx, 0x3ff << 3
  jnz .copied
  shr rdx, 32
  mov [r10 + rcx*4], edx
  inc ecx
  jmp .one_word
  V4_END
.copied:
  add [cur_have], ecx
  lea rbx, [rbx + rcx*8]
  jmp .ran
.word:
  mov [g_pipe_pos], edi
  mov ecx, [rbx + 4]
  call cmd_word
  jmp .one

; cmd_start(tag ecx, word edx, in-band r8d): a command begins
cmd_start:
  push rbx
  push rsi
  sub rsp, 40
  mov ebx, ecx
  mov esi, edx
  mov [cur_tag], ecx
  mov [cur_inband], r8d
  mov dword [cur_have], 0
  mov dword [cur_count], 0
  mov rax, [cmd_words_ptr]
  movzx eax, word [rax + rbx*2]
  test ax, ax
  jle .rule                                       ; (bit 15: W_TAG, W_FC, W_CNT; 0: no entry)
.need:
  mov [cur_need], eax
  cmp dword [cur_inband], 0
  jne .out                                        ; in-band: the words come after the header
  mov ecx, esi
  call cmd_word
.out:
  add rsp, 40
  pop rsi
  pop rbx
  ret
.rule:
  jz .unknown
  cmp eax, W_TAG
  je .tag
  cmp eax, W_FC
  je .fc
  mov [cur_count], eax                            ; W_CNT: first the words up to its count's
  movzx eax, al
  inc eax
  jmp .need
.fc:                                              ; p.hi FC: 0 -> 32 words, else to the next tag
  cmp dword [cur_inband], 0
  jne .tag
  test esi, esi
  jnz .tag
  mov eax, 32
  jmp .need
.unknown:
  mov ecx, ebx                                    ; not in the table: logged once, W_TAG
  call note_unknown
.tag:
  mov eax, NEED_TAG
  jmp .need

; cmd_word(word ecx): the command's next word; the last one carries it out
cmd_word:
  mov eax, [cur_have]
  cmp eax, HLE_WMAX
  jae .over                                       ; (counted, not kept)
  mov rdx, [buf_ptr]
  mov [rdx + rax*4], ecx
.over:
  inc eax
  mov [cur_have], eax
  cmp eax, [cur_need]
  jb .more
  mov edx, [cur_count]
  test edx, edx
  jnz .count
  mov ecx, 1                                      ; (carried out)
  jmp cmd_done
.more:
  ret
.count:                                           ; W_CNT:
  test edx, 0x8000
  jz .all
  mov dword [cur_count], 1                        ; word k is here: the command's words are b more
  mov r8, [buf_ptr]
  movzx ecx, dl
  FIELD edx, edx, 8, 0x7f
  add edx, [r8 + rcx*4]
  jc .tag                                         ; (a count past any: taken as W_TAG)
  cmp edx, NEED_OVER
  jae .tag
  mov [cur_need], edx
  cmp eax, edx
  jae .all                                        ; (no data, and word k the last)
  ret
.tag:
  mov dword [cur_need], NEED_TAG
  ret
.all:                                             ; all its words are here: carried out, and any
  push rbx                                        ; more up to the next tagged store dropped
  sub rsp, 32
  mov ebx, [cur_tag]
  mov ecx, 1
  call cmd_done
  mov [cur_tag], ebx
  mov dword [cur_need], NEED_OVER
  add rsp, 32
  pop rbx
  ret

; cmd_end(new tag ecx): a tagged store has come: the command in progress (if any) is over.
;   - one that takes the words up to the next tag (W_TAG) has them: carried out;
;   - one with a count of its own (W_CNT) was carried out at its last word (cmd_word);
;   - a user command still short of its words when a privileged one comes is suspended, as the
;     CP suspends its handler for the kernel's context switch (docs/re-cp.md "The context
;     switch"; the 3D load has five): written to GETEST_HLESEQ with its words so far, as the CP's
;     log has it, kept in the active context, and finished by the words that come after p.hi FD
;     when the context is back (h_resume).  Behind an FCG only p.hi 15 (TAG_LSAVE) does this, and
;     to any user command in progress, one of the two above too: its next words, if it has more,
;     come after p.hi FD (see the header);
;   - anything else short of its words is cut short: logged once a tag, not carried out, but that a
;     W_CNT one's routine gets the words there are, and looks at how many (most then draw nothing).
cmd_end:
  mov eax, [cur_tag]
  test eax, eax
  jz .idle
  cmp dword [g_fcg], 0
  je .now
  cmp ecx, TAG_LSAVE
  jne .now
  cmp eax, 0x200
  jb .suspend
.now:
  cmp dword [cur_need], NEED_OVER
  ja .run                                         ; (NEED_TAG)
  je .ended
  cmp dword [cur_count], 0
  jne .short
  cmp ecx, 0x200
  jb .short
  cmp eax, 0x200
  jae .short
  cmp dword [g_fcg], 0
  jne .short
.suspend:
  call suspend                                    ; (the active context keeps it)
  cmp dword [cur_need], NEED_OVER                 ; (its line is written)
  je .ended
  xor ecx, ecx
  jmp cmd_done
.run:
  mov ecx, 1
  jmp cmd_done
.short:
  inc qword [n_short]
  bts [seen_short], eax
  jc .short_done
  push rbx
  sub rsp, 32
  mov ebx, eax
  LOG "hle: cut short by a tagged store (words, of): "
  mov ecx, ebx
  call log_tag
  mov ecx, ' '
  call log_char_
  mov ecx, [cur_have]
  call log_dec
  mov ecx, '/'
  call log_char_
  mov ecx, [cur_need]
  call log_dec
  call log_nl
  add rsp, 32
  pop rbx
.short_done:
  mov ecx, [cur_count]                            ; (a W_CNT command carried out: with what it has)
  jmp cmd_done
.ended:
  mov dword [cur_tag], 0
.idle:
  ret

; cmd_done(carry out ecx): the command is over: written to GETEST_HLESEQ, counted, and, with ecx
; set, carried out by its routine (cmd_fn) with its words.  A tag with no routine is counted in
; n_none instead (hle_finish lists them: what the HLE decodes but doesn't carry out yet)
cmd_done:
  push rbx
  sub rsp, 32
  mov ebx, ecx
  call hgl_settle
  inc qword [n_cmds]
  cmp dword [cur_inband], 0
  je .tagged
  inc qword [n_inband]
.tagged:
  cmp qword [g_hle_seq], 0
  je .noseq
  call seq_line
.noseq:
  mov r8d, [cur_tag]
  mov rax, [cmd_fn_ptr]
  mov rax, [rax + r8*8]
  test rax, rax
  jnz .routine
  mov rax, [n_none_ptr]                           ; (and its first word, and whether that ever
  mov rcx, [none_w0_ptr]                          ; changes)
  mov rdx, [buf_ptr]
  mov edx, [rdx]
  cmp qword [rax + r8*8], 0
  jne .seen
  mov [rcx + r8*4], edx
  jmp .count
.seen:
  cmp [rcx + r8*4], edx
  je .count
  lea rcx, [none_var]
  bts [rcx], r8d
.count:
  inc qword [rax + r8*8]
  jmp .over
.routine:
  test ebx, ebx
  jz .over
  lea r9d, [r8 - 0x0C0]                           ; X's GC and drawing commands (u.lo C0 .. E6
  cmp r9d, 63                                     ; with an X handler: X_TAGS) mark its bank as X's
  ja .x                                           ; context (h_image, h_pixmode); OpenGL has u.lo
  mov r10, X_TAGS                                 ; C8, D4, D7, DA and E5 among them
  bt r10, r9
  jnc .x
  mov r9, [bank_cur]
  mov dword [r9 + bank_t.xctx], 1
.x:
  mov rcx, [buf_ptr]
  mov edx, [cur_have]
  cmp edx, HLE_WMAX
  jbe .n
  mov edx, HLE_WMAX
.n:
  mov dword [cur_tag], 0                          ; (h_resume puts another one in progress)
  call rax                                        ; (words rcx, count edx, tag r8d)
  add rsp, 32
  pop rbx
  ret
.over:
  mov dword [cur_tag], 0
  add rsp, 32
  pop rbx
  ret

; suspend(): the command in progress into the selected bank (one a bank), its words with it: in
; s_words, or, more than those (behind an FCG: an image's), in memory of their own.  One that has been
; carried out (NEED_OVER) needs none of them any more
suspend:
  push rbx
  push rsi
  push rdi
  sub rsp, 40                                     ; (3 pushes, and cmd_end has no frame of its own)
  inc qword [n_susp]
  mov rbx, [bank_cur]
  call susp_drop
  mov eax, [cur_raw]
  mov [rbx + bank_t.s_raw], eax
  mov eax, [cur_inband]
  mov [rbx + bank_t.s_inband], eax
  mov eax, [cur_need]
  mov [rbx + bank_t.s_need], eax
  mov eax, [cur_count]
  mov [rbx + bank_t.s_count], eax
  mov eax, [cur_have]
  mov [rbx + bank_t.s_have], eax
  call kept_words
  mov esi, eax
  lea rdi, [rbx + bank_t.s_words]
  cmp esi, SUSP_MAX
  jbe .copy
  lea ecx, [rsi*4]
  call os_valloc
  test rax, rax
  jz .out                                         ; (no memory: the command is lost)
  mov [rbx + bank_t.s_mem], rax
  mov rdi, rax
.copy:
  mov ecx, esi
  mov rsi, [buf_ptr]
  rep movsd
  mov eax, [cur_tag]
  mov [rbx + bank_t.s_tag], eax
.out:
  add rsp, 40
  pop rdi
  pop rsi
  pop rbx
  ret

; kept_words(rbx = a bank) -> eax: how many words of its suspended command are kept.  A leaf
kept_words:
  mov eax, [rbx + bank_t.s_have]
  cmp eax, HLE_WMAX
  jbe .n
  mov eax, HLE_WMAX
.n:
  cmp dword [rbx + bank_t.s_need], NEED_OVER
  jne .out
  xor eax, eax
.out:
  ret

; susp_drop(rbx = a bank): it has no suspended command any more.  Keeps rbx, rsi, rdi
susp_drop:
  mov dword [rbx + bank_t.s_tag], 0
  mov rcx, [rbx + bank_t.s_mem]
  test rcx, rcx
  jz .out
  mov qword [rbx + bank_t.s_mem], 0
  sub rsp, 40
  call os_vfree
  add rsp, 40
.out:
  ret

; ── the GEs' MPG-side stores, as the HLE makes them ─────────────────────────────────────────────

; M reg, value: one store (mpgw), the value an immediate, a register or memory dword
%macro M 2
  mov ecx, %1
  mov edx, %2
  xor r8d, r8d
  call mpgw
%endmacro

; mpgw(reg ecx, value edx, high r8d): one GE MPG-side store, as gfx/pipe.asm pipe_out hands the
; GEs' on (g_pipe_mpg: sys/mpg.asm mpg_gef_store, or getest's recorder), with conversion code 0
; (the GEs make them in format 0x8000); with GETEST_HLESEQ, also a "> reg value high" line after
; the command's.  Behind an FCG the registers go out under its numbers: the VC bus's one lower, the
; GEF interrupt's 0x6F (sys/mpg.asm fcg_regs).  Keeps rbx, rsi, rdi, r12-r15.
mpgw:
  push rbx
  push rsi
  push rdi
  sub rsp, 32
  mov ebx, ecx
  mov esi, edx
  mov edi, r8d
  cmp dword [g_fcg], 0
  jne .fcg
.reg:
  cmp qword [g_hle_seq], 0
  je .noseq
  mov ecx, ebx
  call seq_store                                  ; (edx, r8d as given)
.noseq:
  mov rax, [g_pipe_mpg]
  test rax, rax
  jz .out
  mov ecx, ebx
  mov edx, esi
  mov r8d, edi
  xor r9d, r9d
  call rax
.out:
  add rsp, 32
  pop rdi
  pop rsi
  pop rbx
  ret
.fcg:
  lea eax, [rbx - 0x41]
  cmp eax, 1
  ja .gef
  dec ebx
  jmp .reg
.gef:
  cmp ebx, 0x50
  jne .reg
  mov ebx, 0x6f
  jmp .reg

; vcw(reg ecx = 0x41 / 0x42, value edx, VC address r8d): a DG2 write as the GEs make it, one 64-bit
; MPG-side store: the value, then the address as its high word (docs/re-display.md: 0x42 goes to
; HLIST, 0xb080, the DG2's display list; 0x41 writes DG2 SRAM)
vcw:
  push rbx
  push rsi
  push rdi
  sub rsp, 32
  mov ebx, ecx
  mov esi, edx
  mov edi, r8d
  mov ecx, ebx
  mov edx, esi
  xor r8d, r8d
  call mpgw
  mov ecx, ebx
  mov edx, edi
  mov r8d, 1
  call mpgw
  add rsp, 32
  pop rdi
  pop rsi
  pop rbx
  ret

; vch(value ecx): a word into HLIST (0x42 to 0xb080); vcs(value ecx, address edx): into DG2 SRAM
vch:
  mov edx, ecx
  mov ecx, 0x42
  mov r8d, 0xb080
  jmp vcw
vcs:
  mov r8d, edx
  mov edx, ecx
  mov ecx, 0x41
  jmp vcw

; vc_kick(): the DG2 runs what HLIST was given: 1 to SRAM 0xb020, then VC_KICK_PAD writes of 0 to
; VC 0x4c33 (ge.u's, after every DG2 change; their purpose isn't known: GUESS a delay)
vc_kick:
  push rbx
  sub rsp, 32
  mov ecx, 1
  mov edx, 0xb020
  call vcs
  mov ebx, VC_KICK_PAD
.pad:
  mov ecx, 0x42
  xor edx, edx
  mov r8d, 0x4c33
  call vcw
  dec ebx
  jnz .pad
  add rsp, 32
  pop rbx
  ret

; msg(code ecx, u32 *args rdx, n r8d, CPU r9d): a GEF message to the kernel through kmap's page
; list, as ge.u sends one (docs/re-mpg.md "The message protocol"): the interrupt off, the list,
; offset 0, kmap's count with the overrun bit, little endian off, the code and the arguments,
; (with msg_wcs set, then a WC Save store: h_feed's), the count to 0, then the interrupt on:
; 0x1000 | CPU << 8 | kmap's vector.  Behind an FCG: to kmap's page, seven more words after the
; arguments, 1 to 7 (they fill the FCG's burst: INFERRED), and the interrupt 0x4000 | destination
; r9d << 7 | kmap's level (fcg_ge.u's stores in its order, CONFIRMED: its sub_FFE93EA0 and
; sub_FFE93F28, and gr5's)
msg:
  push rbx
  push rsi
  push rdi
  push r12
  sub rsp, 40
  mov ebx, ecx
  mov rsi, rdx
  mov edi, r8d
  mov r12d, r9d
  M 0x50, 0
  mov ecx, [kl_pa]
  xor edx, edx
  mov r8d, [kl_n]
  call odma_open
  M 0x60, ebx
  mov rcx, rsi
  mov edx, edi
  call odma_words
  cmp dword [msg_wcs], 0                          ; h_feed's PICKFEED: then the WC Save, whose
  je .no_wc                                       ; store sends the other register set's word
  mov dword [msg_wcs], 0                          ; count as the next word (docs/re-mpg.md)
  M 0x68, 0
.no_wc:
  cmp dword [g_fcg], 0
  jne .fcg
  M 0x63, 0x800000
  mov eax, r12d
  shl eax, 8
  or eax, [k_vec]
  or eax, 0x1000
.int:
  M 0x50, eax
  add rsp, 40
  pop r12
  pop rdi
  pop rsi
  pop rbx
  ret
.fcg:
  lea rcx, [msg_fill]
  mov edx, 7
  call odma_words
  M 0x63, 0x800000
  mov eax, r12d
  shl eax, 7
  or eax, [k_vec]
  or eax, 0x4000
  jmp .int

; ── the routines (cmd_fn: words rcx, count edx, tag r8d) ────────────────────────────────────────

; p.hi 0B, kmap: {list, 0, count, 0, vector, 0, 1}.  ge.u answers it with the retrace sequence id
; 0 and two messages, ALIVE (code 0) and PRINTF (code 1: a character a word, then 0), each between
; two swaps of the ODMA register sets (the traces' order exactly).  Behind an FCG: {0, the page's
; I/O address, count, the interrupt's destination, its level, 0, 1}
h_kmap:
  push rbx
  sub rsp, 32
  cmp edx, 5
  jb .out
  mov rbx, rcx
  mov eax, [rbx + 8]
  mov [kl_n], eax
  mov eax, [rbx + 16]
  cmp dword [g_fcg], 0
  jne .fcg
  movzx eax, al
  mov [k_vec], eax
  mov eax, [rbx]
  mov [kl_pa], eax
  M 0x62, eax
  jmp .page
.fcg:
  and eax, 0x7f
  mov [k_vec], eax
  mov eax, [rbx + 4]
  mov [kl_pa], eax
  mov eax, [rbx + 12]
  and eax, 0x7f
  mov [k_dst], eax
.page:
  call odma_home
  M 0x10, 0
  M 0x66, 1
  lea rdx, [prt_words]                            ; ALIVE: the heap's pages (what PRINTF calls HS),
  mov rax, [g_hle_ver]                            ; its windows, and how many GEs there are
  mov eax, [rax + ver_t.hs]                       ; (fcg_ge.u's sub_FFE945D8)
  mov [rdx], eax
  mov dword [rdx + 4], 8
  mov eax, [g_pipe_nge]
  mov [rdx + 8], eax
  xor ecx, ecx
  mov r8d, 3
  mov r9d, [k_dst]                                ; (0 behind an MPG)
  call msg
  M 0x66, 1
  M 0x66, 1
  lea rcx, [s_alive]                              ; PRINTF: the string's bytes as words
  lea rdx, [prt_words]
  xor r8d, r8d
.ch:
  movzx eax, byte [rcx + r8]
  mov [rdx + r8*4], eax
  inc r8d
  cmp r8d, s_alive_end - s_alive
  jb .ch
  cmp dword [g_fcg], 0
  je .ge7
  mov dword [rdx + 2*4], '0'
.ge7:
  mov ecx, 1
  mov r9d, [k_dst]
  call msg                                        ; (r8d: the words, the 0 among them)
  M 0x66, 1
.out:
  add rsp, 32
  pop rbx
  ret

; p.hi 0A: {CPU, code, argument}: a message when the pipe gets here (DEACT 2 when a context's
; deactivation has drained, VCSTAGE 6 ...), between two ODMA set swaps.  Behind an FCG the first
; word is the interrupt's destination on the Ebus, 7 bits
h_msg:
  push rbx
  sub rsp, 32
  cmp edx, 3
  jb .out
  mov rbx, rcx
  M 0x66, 1
  mov ecx, [rbx + 4]
  lea rdx, [rbx + 8]
  mov r8d, 1
  call msg_dest
  call msg
  M 0x66, 1
.out:
  add rsp, 32
  pop rbx
  ret

; msg_dest(rbx = a message command's words) -> r9d: whom msg interrupts.  A leaf; clobbers nothing else
msg_dest:
  mov r9d, [rbx]
  and r9d, 0x7f
  cmp dword [g_fcg], 0
  jne .out
  and r9d, 0xf
.out:
  ret

; p.hi 19: the light context is back: h_lsave's words.  The ODMA goes on in the buffer the context
; had open, where it stood (ge.u's GE_ACT_CURRENT_CONTEXT, fcg_ge.u 0xFFE8A3C8, does the same from
; its own save's words).  Behind an FCG ge.u then ends the activation with a message, IDMA (10) with
; no argument, to kmap's destination, which IRIX waits for; the Crimson's ge.u doesn't (CONFIRMED:
; GE_END_ACTIVATE, fcg_ge.u's 0xFFE94728; every activation of gr5 and n8_p1)
h_lrest:
  push rbx
  sub rsp, 32
  mov rbx, rcx
  mov rax, [bank_cur]
  cmp dword [rax + bank_t.pf_n], 0
  je .closed
  cmp edx, LC_OPEN_WORDS
  jb .closed
  cmp dword [rbx], LC_OPEN                        ; (a recording of ge.u's has ge.u's own words)
  jne .closed
  cmp dword [g_fcg], 0
  jne .place                                      ; (no page lists there)
  M 0x62, [rbx + 4]
.place:
  M 0x61, [rbx + 8]
  M 0x63, [rbx + 12]
  M 0x65, 0
.closed:
  cmp dword [g_fcg], 0
  je .out
  M 0x66, 1
  mov ecx, 10
  lea rdx, [msg_fill]                             ; (none of it)
  xor r8d, r8d
  mov r9d, [k_dst]
  call msg
  M 0x66, 1
.out:
  add rsp, 32
  pop rbx
  ret

; p.hi 11 {page list, offset, count}: a user buffer the kernel has locked for the GEs to fill by
; ODMA (picking's hit records; the formatted texels of a u.hi 5F to the host: fadeflip): ge.u sets
; the list, the offset and the count with the overrun bit, little endian off (rec9, every one:
; docs/re-mpg.md, re-pick.md).  The words follow as 0x60 stores (h_texnocopy), and so do a read's
; pixels while the buffer is open: ge.u keeps the count in the context (5.3 ge.u's START_PICKFEED,
; GE 0x50 at 0xffe97be0: context + 0x6b4c), and its read sets the ODMA to the rdata page only while
; that is 0 (h_pixgo, dma_read)
h_odmaset:
  push rbx
  push rsi
  sub rsp, 40
  mov rbx, rcx
  mov esi, edx
  call hgl_flush                                  ; (feedback or select mode's open record first)
  cmp esi, 3
  jb .out
  mov ecx, [rbx]
  mov edx, [rbx + 4]
  mov r8d, [rbx + 8]
  call odma_open
  mov rax, [bank_cur]
  mov ecx, [rbx + 8]
  mov [rax + bank_t.pf_n], ecx
.out:
  add rsp, 40
  pop rsi
  pop rbx
  ret

; p.hi 12 {CPU, code, argument}: when the buffer p.hi 11 gave is done, a message as p.hi 0A's (code
; 5, PICKFEED, for the texture write-backs and picking alike) whose third word is the buffer's
; count left: ge.u's WC Save store after the argument (msg_wcs; docs/re-mpg.md), between two set
; swaps, then the count to 0 again (rec9: ge.u's stores in this order but for its 0x23 No Ops and
; 0x64 Flushes, which have no effect: docs/re-mpg.md).  The buffer is closed: a read goes to the
; rdata page again (5.3 ge.u's FINISH_PICKFEED, GE 0x54 at 0xffe97cb0, clears context + 0x6b4c)
h_feed:
  push rbx
  push rsi
  sub rsp, 40
  mov rbx, rcx
  mov esi, edx
  call hgl_flush                                  ; (feedback or select mode's open record first)
  mov rax, [bank_cur]
  mov dword [rax + bank_t.pf_n], 0
  cmp esi, 3
  jb .out
  M 0x66, 1
  mov dword [msg_wcs], 1
  mov ecx, [rbx + 4]
  lea rdx, [rbx + 8]
  mov r8d, 1
  call msg_dest
  call msg
  M 0x66, 1
  call odma_home
.out:
  add rsp, 40
  pop rsi
  pop rbx
  ret

; u.hi 08 (1 word): cp_start_rdata, from libgl's bbox2 (compview, imgworks: feedback over a box to
; learn whether any of it is in view): the ODMA to the rdata page with its count, the overrun bit
; and bit 31, then one 0 word; the feedback words follow there (rec8's, by injection: the JIT's 62
; the page, 61 0, 63 0x808007FF, 65 0, 0x60 0).  libgl's gl_waitrdata then waits on the page's word
; 0 for u.hi 09's flag.  Until then ge.u has the page as its open buffer, p.hi 11's count the
; page's (CONFIRMED: fcg_ge.u 0xFFE94150 sets it, 0xFFE941E0 for u.hi 09 clears it)
h_rdstart:
  push rbx
  sub rsp, 32
  call hgl_flush
  mov rbx, [bank_cur]
  mov ecx, [rbx + bank_t.rm_pa]
  xor edx, edx
  mov r8d, [rbx + bank_t.rm_n]
  mov [rbx + bank_t.pf_n], r8d
  or r8d, 0x80000000
  call odma_open
  M 0x60, 0
  add rsp, 32
  pop rbx
  ret

; u.hi 09 (1 word): cp_finish_rdata: between two set swaps a one-word transfer to the page's word 0,
; whose word is the G_ODMA_COUNT_SAVE store's, the feedback transfer's count (sys/mpg.asm odma_run
; .save): gl_waitrdata's non-zero word (rec8's stores, by injection: 66 1, 62 the page, 61 0, 63
; 0x800001, 65 0, 68 0, 63 0x800000, 66 1, 63 0x800000)
h_rdfinish:
  push rbx
  sub rsp, 32
  call hgl_flush
  mov rbx, [bank_cur]
  mov dword [rbx + bank_t.pf_n], 0
  M 0x66, 1
  mov ecx, [rbx + bank_t.rm_pa]
  xor edx, edx
  mov r8d, 1
  call odma_open
  M 0x68, 0
  call odma_home
  M 0x66, 1
  call odma_home
  add rsp, 32
  pop rbx
  ret

; p.hi 13 (GE_INIT_CONTEXT): a new context has no buffer open (5.3 ge.u's GE 4 at 0xffe8c458 clears
; context + 0x6b4c in sub_ffe9dd00), then its GL state (gfx/hlegl.asm hgl_initctx)
h_initctx:
  push rbx
  push rcx
  push rdx
  mov rbx, [bank_cur]
  mov dword [rbx + bank_t.pf_n], 0
  call susp_drop                                  ; (the context that was here won't be back)
  pop rdx
  pop rcx
  pop rbx
  jmp hgl_initctx

; p.hi 0C / 0D / 0E: {page list, 0, count}: the selected bank's readback pages, its kernel page
; (PC, RESTART, idma_cnt) and its light-context pages (the kernel sends them for a new context);
; behind an FCG {0, I/O address, count}
h_rmap:
  mov r9d, bank_t.rm_pa
  jmp pages
h_kpcx:
  mov r9d, bank_t.pcx_pa
  jmp pages
h_lcpage:
  mov r9d, bank_t.lc_pa
pages:
  cmp edx, 3
  jb .out
  add r9, [bank_cur]
  mov eax, [rcx]
  cmp dword [g_fcg], 0
  je .page
  mov eax, [rcx + 4]
.page:
  mov [r9], eax
  mov eax, [rcx + 8]
  mov [r9 + 4], eax
.out:
  ret

; p.hi 14: {bank}: the GE state bank the next activation, saves and pages are for
h_bank:
  mov eax, [rcx]
  and eax, BANKS - 1
  mov ecx, eax
  imul eax, eax, bank_t_size
  mov rdx, [banks_ptr]
  add rax, rdx
  mov [bank_cur], rax
  jmp hgl_bank                                    ; (its GL state: gfx/hlegl.asm)

; p.hi 1D (32 words): the context's window, before its activation (gfx/hlegl.asm hgl_window)
h_window:
  jmp hgl_window

; p.hi 15: save the light context.  cp.u has the GEs ODMA 0x319 (its first word comes back as the
; in-band p.hi 19 that restores it) and LC_WORDS words of CP state to the light-context pages,
; then 0, 0, 0, the CP's PC and RESTART to the kernel page.  The words are the CP's own state (the
; commands' last words, a readback page: not GL state, which stays in the GEs' bank), so the
; HLE's are zeros, and the PC is 0, or 0x8000 | the tag of the command this save suspended
; (cmd_end), so that the kernel's p.hi FD brings it back (h_resume).  Behind an FCG it comes with
; the FCG's state (FCG_STATE words) and what it still held, a word and its flag each: the GEs send
; all that to the kernel page after RESTART (CONFIRMED: gr5's stores), here at p.hi FE (h_idmacnt).
;   A buffer the context has open (p.hi 11: feedback, selection, a read) is only in the ODMA's
; registers, which the kernel's next message takes: ge.u saves their position and count with its own
; words (CONFIRMED: GE_DEACT_GE_CONTEXT, fcg_ge.u 0xFFE89940: G_ODMA_OFFSET_SAVE and
; G_ODMA_COUNT_SAVE while its open count isn't 0; the Crimson's ge.u the list too, docs/re-pick.md),
; here after LC_OPEN, in place of the first zeros, for h_lrest.  Feedback's or select mode's open
; record goes into the buffer first
h_lsave:
  push rbx
  push rsi
  push rdi
  sub rsp, 32
  cmp edx, RAW_MAX                                ; (kept; an MPG's has none of use)
  jbe .raw
  mov edx, RAW_MAX
.raw:
  mov [raw_n], edx
  mov rsi, rcx
  mov rdi, [raw_w_ptr]
  mov ecx, edx
  rep movsd
  call hgl_flush
  mov rsi, [bank_cur]
  M 0x66, 1
  mov ecx, [rsi + bank_t.lc_pa]
  xor edx, edx
  mov r8d, [rsi + bank_t.lc_n]
  call odma_open
  mov eax, 0x319
  mov ecx, 0x3ed                                  ; (the same command's)
  cmp dword [g_fcg], 0
  cmovne eax, ecx
  M 0x60, eax
  mov ebx, LC_WORDS
  cmp dword [rsi + bank_t.pf_n], 0
  je .zeros
  M 0x60, LC_OPEN
  mov eax, 0x69                                   ; the other set's registers: the buffer's list
  mov ecx, 0x60                                   ; (behind an FCG a plain 0: no page lists, and
  cmp dword [g_fcg], 0                            ; no register to save one)
  cmovne eax, ecx
  M eax, 0
  M 0x67, 0                                       ; its position
  M 0x68, 0                                       ; and its count
  sub ebx, LC_OPEN_WORDS
.zeros:
  mov rcx, [zero_words_ptr]
  mov edx, ebx
  call odma_words
  mov ecx, [rsi + bank_t.pcx_pa]
  xor edx, edx
  mov r8d, [rsi + bank_t.pcx_n]
  call odma_to
  M 0x60, 0
  M 0x60, 0
  M 0x60, 0
  mov ebx, [rsi + bank_t.s_tag]
  test ebx, ebx
  jz .pc
  or ebx, 0x8000
.pc:
  M 0x60, ebx
  M 0x60, 3
  add rsp, 32
  pop rdi
  pop rsi
  pop rbx
  ret

; p.hi FE: the light context's size for the kernel (idma_cnt, LC_WORDS + 1): four more zeros to
; the kernel page, then 0, idma_cnt, 0 at its start.  Behind an FCG: p.hi 15's words instead of the
; zeros, and how many of them weren't the FCG's state instead of the last 0
h_idmacnt:
  push rbx
  push rsi
  sub rsp, 40
  mov rbx, [bank_cur]
  xor esi, esi
  mov rcx, [zero_words_ptr]
  mov edx, 4
  cmp dword [g_fcg], 0
  je .words
  mov rcx, [raw_w_ptr]
  mov edx, [raw_n]
  cmp edx, FCG_STATE
  jb .words
  lea esi, [rdx - FCG_STATE]
.words:
  call odma_words
  mov ecx, [rbx + bank_t.pcx_pa]
  xor edx, edx
  mov r8d, 3
  call odma_to
  M 0x60, 0
  M 0x60, LC_WORDS + 1
  M 0x60, esi
  call odma_home
  add rsp, 40
  pop rsi
  pop rbx
  ret

; p.hi 16: {the context}: the kernel activates a context in the selected bank (its word: 0x12345678
; for a new context, which then gets its pages; a kernel address for one already made: INFERRED)
h_activate:
  mov rdx, [bank_cur]
  mov eax, [rcx]
  mov [rdx + bank_t.id], eax
  mov dword [rdx + bank_t.used], 1
  inc dword [ctx_n]
  cmp eax, 0x12345678                             ; a new context: its bank keeps most of its GL
  jne .old                                        ; state (gfx/hlegl.asm hgl_newctx), and it isn't
  mov dword [rdx + bank_t.xctx], 0                ; X's until X's drawing comes
  jmp hgl_newctx
.old:
  ret

; u.hi 8B: X's PutImage (gfx/hlex.asm) in X's context's bank, else IRIS GL's lrectwrite (the same
; words: gfx/hlegl.asm hgl_lrect).  X's bank is the one its GC and drawing commands come in
; (cmd_done; td_sf: only bank 0, before its first u.hi 7C or 8B; libgl's lrectwrite of the System
; Manager logo in bank 1)
h_image:
  mov rax, [bank_cur]
  cmp dword [rax + bank_t.xctx], 0
  jne hx_image
  jmp hgl_lrect

; u.hi 89: X's copy (gfx/hlex.asm hx_copy) in X's context's bank, else OpenGL's glCopyPixels or
; IRIS GL's rectcopy (gfx/hlegl.asm hgl_copy, drawn at u.hi FF by hgl_cpgo)
h_copy:
  mov rax, [bank_cur]
  cmp dword [rax + bank_t.xctx], 0
  jne hx_copy
  sub rsp, 56
  mov [rsp + 32], rcx
  mov [rsp + 40], rdx
  call hgl_copy
  mov rcx, [rsp + 32]
  mov rdx, [rsp + 40]
  add rsp, 56
  test eax, eax
  jz hx_copy
  ret

; u.hi 7C: pixmode: X's (gfx/hlex.asm) in X's context's bank, else the GL context's (hgl_pixmode:
; libgl's setup sends PM_SIZE 0x20, which X's GetImage would otherwise take as its pixel size)
h_pixmode:
  mov rax, [bank_cur]
  cmp dword [rax + bank_t.xctx], 0
  jne hx_pixmode
  jmp hgl_pixmode

; p.hi FD: {the CP's PC, RESTART if the PC isn't 0, then the suspended command's last words}.  The
; kernel sends back what the light save put in its page; a PC other than 0 means the command
; the save suspended goes on, and the words after FD's own are its rest (the CP's log has them
; on FD's line).  The HLE keeps its own record of the suspended command (cmd_end, suspend).
; Behind an FCG FD has two words, and the suspended command, which can be one with no count, is the
; command in progress again
h_resume:
  push rbx
  push rsi
  push rdi
  sub rsp, 32
  mov rsi, rcx
  mov edi, edx
  mov rbx, [bank_cur]
  cmp dword [rbx + bank_t.s_tag], 0
  je .out
  cmp dword [g_fcg], 0
  jne .fcg
  mov ecx, 1                                      ; FD's own words: the PC, and RESTART after a PC
  cmp edi, 2                                      ; that isn't 0
  jb .own
  cmp dword [rsi], 0
  je .own
  mov ecx, 2
.own:
  mov eax, [rbx + bank_t.s_have]
.more:
  cmp ecx, edi
  jae .fed
  cmp eax, SUSP_MAX
  jae .fed
  mov edx, [rsi + rcx*4]
  mov [rbx + bank_t.s_words + rax*4], edx
  inc eax
  inc ecx
  jmp .more
.fed:
  mov [rbx + bank_t.s_have], eax
  cmp eax, [rbx + bank_t.s_need]
  jb .out                                         ; (still short: kept)
  mov r8d, [rbx + bank_t.s_tag]
  mov dword [rbx + bank_t.s_tag], 0
  mov rax, [cmd_fn_ptr]
  mov rax, [rax + r8*8]
  test rax, rax
  jz .out
  lea rcx, [rbx + bank_t.s_words]
  mov edx, [rbx + bank_t.s_have]
  call rax
.out:
  add rsp, 32
  pop rdi
  pop rsi
  pop rbx
  ret
.fcg:
  mov eax, [rsi]                                  ; (FD's words, for the log: seq_line, but of a
  mov [res_w], eax                                ; command carried out already, whose line is
  mov eax, [rsi + 4]                              ; written)
  mov [res_w + 4], eax
  xor eax, eax
  cmp dword [rbx + bank_t.s_need], NEED_OVER
  setne al
  mov [res_on], eax
  mov eax, [rbx + bank_t.s_have]
  mov [cur_have], eax
  mov [res_at], eax
  mov eax, [rbx + bank_t.s_tag]
  mov [cur_tag], eax
  mov eax, [rbx + bank_t.s_raw]
  mov [cur_raw], eax
  mov eax, [rbx + bank_t.s_inband]
  mov [cur_inband], eax
  mov eax, [rbx + bank_t.s_need]
  mov [cur_need], eax
  mov eax, [rbx + bank_t.s_count]
  mov [cur_count], eax
  call kept_words
  mov ecx, eax
  lea rsi, [rbx + bank_t.s_words]
  mov rax, [rbx + bank_t.s_mem]
  test rax, rax
  cmovnz rsi, rax
  mov rdi, [buf_ptr]
  rep movsd
  call susp_drop
  jmp .out

; p.hi 1F: {the retrace sequence id}: the swap.  The DG2 runs what it was given, and the id goes
; to the MPG (0x10), where the kernel's retrace interrupt compares it with the swaps it waits for
; (docs/re-mpg.md)
h_swapid:
  push rbx
  sub rsp, 32
  mov ebx, [rcx]
  call vc_kick
  M 0x10, ebx
  add rsp, 32
  pop rbx
  ret

; p.hi 1E: {window ID, mode, now, at the retrace}: a window ID's display mode (its buffer, double
; buffering: docs/re-display.md).  ge.u patches the window ID's entry of a DG2 routine, two SRAM
; words 9 * wid apart from 0x4ab7: mode << 7 | wid << 1 | 1, and mode >> 1.  Then, now: the same
; two values through the IMP (0xb300 address, 0xb303 data; at 0 and 2) and the DG2 runs; at the
; retrace: the routine (3 words before the entry) goes on VLIST (0xb0a0), which runs at the next
; retrace (how a swap waits for it).  Fitted to every 1E in the corpus (wm1's 40 window IDs).
h_widmode:
  push rbx
  push rsi
  push rdi
  push r12
  push r13
  sub rsp, 32
  cmp edx, 4
  jb .out
  mov r12, rcx
  mov eax, [r12]                                  ; wid
  imul edi, eax, 9
  add edi, 0x4ab7                                 ; the entry
  mov ebx, [r12 + 4]                              ; mode
  shl ebx, 7
  lea ebx, [ebx + eax*2 + 1]                      ; mode << 7 | wid << 1 | 1
  mov esi, [r12 + 4]
  shr esi, 1                                      ; mode >> 1
  mov ecx, ebx
  mov edx, edi
  call vcs
  mov ecx, esi
  lea edx, [edi + 4]
  call vcs
  cmp dword [r12 + 8], 0
  je .later
  mov ecx, 0x4000b300
  call vch
  xor ecx, ecx
  call vch
  mov ecx, 0x4000b303
  call vch
  mov ecx, ebx
  call vch
  mov ecx, 0x4000b300
  call vch
  mov ecx, 2
  call vch
  mov ecx, 0x4000b303
  call vch
  mov ecx, esi
  call vch
  call vc_kick
.later:
  cmp dword [r12 + 12], 0
  je .out
  lea ecx, [edi - 3]
  or ecx, 0x80000000
  mov edx, 0xb0a0
  call vcs
.out:
  add rsp, 32
  pop r13
  pop r12
  pop rdi
  pop rsi
  pop rbx
  ret

; u.lo EA: {display ID, a, b}: an XMAP display ID (docs/re-display.md: VC 0xaa00 + n), a << 4 | b,
; and the DG2 runs
h_did:
  push rbx
  sub rsp, 32
  cmp edx, 3
  jb .out
  mov rbx, rcx
  mov ecx, [rbx]
  or ecx, 0x4000aa00
  call vch
  mov ecx, [rbx + 4]
  shl ecx, 4
  or ecx, [rbx + 8]
  call vch
  call vc_kick
.out:
  add rsp, 32
  pop rbx
  ret

; u.lo E7 / E8: {colormap index, colours...}: the DG2's colormap from the index on (address register
; 0xaa38, data 0xaa3a, which steps).  (ge.u's E8 sends its colour with the next command's first
; store: the same order of DG2 writes.)
h_cmap:
  push rbx
  push rsi
  push rdi
  sub rsp, 32
  test edx, edx
  jz .out
  mov rsi, rcx
  mov edi, edx
  mov ecx, 0x4000aa38
  call vch
  mov ecx, [rsi]
  call vch
  mov ecx, 0x4000aa3a
  call vch
  mov ebx, 1
.c:
  cmp ebx, edi
  jae .out
  mov ecx, [rsi + rbx*4]
  call vch
  inc ebx
  jmp .c
.out:
  add rsp, 32
  pop rdi
  pop rsi
  pop rbx
  ret

; u.lo ED {id << 3}: the kernel loads cursor glyph id (0-31: the VENICE_LOAD_CURSOR ioctl, in X's
; context); u.lo EB {0}: the gamma table (VENICE_LOAD_GAMMA, IRIX 6.2).  Their words come in the
; p.hi FC {1} after them (h_fc), behind an FCG as more of the command's own, and u.lo EE {id} / EC
; {0} end them (docs/re/hle-x.md "The cursor")
h_curid:
  test edx, edx
  jz .out
  sub rsp, 40
  call nc_cut                                     ; (keeps rcx, rdx)
  FIELD eax, [rcx], 3, 31
  imul eax, eax, 560                              ; STAGE_CURSOR_PATCH(id, 0)
  add eax, 0x23e + 5
  mov [ld_base], eax
  mov dword [ld_kind], 1
  add rcx, 4
  dec edx
  call dg2_load
  add rsp, 40
.out:
  ret

h_gamma:
  test edx, edx
  jz .out
  sub rsp, 40
  call nc_cut
  mov dword [ld_base], 19508 + 5                  ; STAGE_GAMMA_PATCH(0) = 0x4C39
  mov dword [ld_kind], 2
  add rcx, 4
  dec edx
  call dg2_load
  add rsp, 40
.out:
  ret

h_ldend:
  mov dword [ld_kind], 0
  ret

; u.hi 5E: a texture download (gfx/hlegl.asm hgl_texload); the data it didn't bring comes in the
; p.hi FC {1}s after it (h_fc, ld_kind 3)
h_texload:
  sub rsp, 40
  call nc_cut                                     ; (keeps rcx, rdx)
  call hgl_texload
  test eax, eax
  jz .out
  mov dword [ld_kind], 3
.out:
  add rsp, 40
  ret

; nc_cut(): a u.hi 5F of the selected bank's that waits for its data (h_texnocopy) is dropped when
; another command whose data come in p.hi FC {1}s comes first in that bank (u.hi 5E, the kernel's
; u.lo ED and EB): the FC {1}s after it are that command's.  (The CP ends a stream's handler at
; the next user command of its context, docs/re-cp.md "A POP that meets a command"; the HLE ends
; the wait only at these, a new u.hi 5F and hle_reset: every traced u.hi 5F's IDMAs bring word
; 35's words exactly.)  Keeps rcx, rdx, r8 (the routine's words, count and tag)
nc_cut:
  cmp dword [nc_ctot], 0
  jne .waits
  ret
.waits:
  push rcx
  push rdx
  push r8
  sub rsp, 32
  mov rax, [bank_cur]
  cmp rax, [nc_cbank]
  jne .out
  call nc_drop
.out:
  add rsp, 32
  pop r8
  pop rdx
  pop rcx
  ret

; nc_drop(): the u.hi 5F waiting for its data is dropped, not loaded (logged once)
nc_drop:
  mov dword [nc_ctot], 0
  bts dword [nc_logged], 4
  jc .out
  sub rsp, 40
  LOG "hle: u.hi 5F short of its data (the kernel's IDMAs), another command first: not loaded", NL
  add rsp, 40
.out:
  ret

; nc_more(u32 *words rcx, u32 n edx): the next data words of the u.hi 5F waiting for them, a p.hi
; FC {1}'s past its own word and 31 fillers (h_fc), after the words nc_cbuf has; with word 35's
; last, the load: h_texnocopy over nc_cbuf.  Words past word 35's are dropped (GUESS: none come;
; texmem's IDMAs end at its 65,536th, CONFIRMED from r2b's trace)
nc_more:
  push rsi
  push rdi
  sub rsp, 40
  mov eax, [nc_ctot]
  sub eax, [nc_cn]
  cmp edx, eax
  cmova edx, eax
  mov rsi, rcx
  mov eax, [nc_cn]
  mov rdi, [nc_cbuf_ptr]
  lea rdi, [rdi + rax*4]
  mov ecx, edx
  add [nc_cn], edx
  rep movsd
  mov edx, [nc_cn]
  cmp edx, [nc_ctot]
  jb .out
  mov dword [nc_ctot], 0                          ; (all here: no longer waiting)
  mov rcx, [nc_cbuf_ptr]
  call h_texnocopy
.out:
  add rsp, 40
  pop rdi
  pop rsi
  ret

; u.hi 5F (W_TAG: 39 words, then word 35's data words): a level of OpenGL's glTexImage2D in 0918's
; libGL (SGI's cp_nocopytextureload; docs/re-cp.md "OpenGL's texture load (u.hi 5F)").  Words 6 / 7
; the level's width and height (a side of 1 comes as 2), 2 the bank (<< 20) and 3 the offset in
; 2-word units (the place their sum, as u.hi 5E's: hgl_texload), 9 bit 8 the formatted texels to the
; host instead, 10-13 the rectangle of the level that comes (x0, y0, x1, y1: the whole level, or a
; part of it, below), 14-17 the scales and 18-22 the biases, 24 the components, 27 the CP's flip, 28 /
; 29 its float path ([3][00], [3][05]), 35 the data words, 38 the swap modes; then a texel a word, R G
; B A from the top.  IRIX 5.3's libGLcore (patch 0918) stores only a level's first data words with it and
; has the kernel IDMA the rest: p.hi FC {1}s, each its own word, 31 fillers and up to 21,504 words
; (21 pages; texmem's 256 x 256 RGBA level, r2b's trace: 570 words with the command, then 21,504 x
; 3 and 454, CONFIRMED; that the store stops at the texels' next page of host memory is INFERRED
; from the counts), the same as its u.hi 5E downloads (h_texload).  The CP takes them as more words
; for the handler they interrupt (docs/re-cp.md "A POP that meets a command").  So a level short of
; its texels whose word 35 has them all waits for the rest (nc_cbuf: the words so far; h_fc and
; nc_more add each FC {1}'s of its bank) and is made at the last of them.  Until 2026-12-12 it
; wasn't loaded at all: 5.3's OpenGL wrote nothing back to the host for texmem's levels, whose u.hi
; 5E then brought texels of 0, and decal drew the white of the fragments.  The GEs make RGBA_8's 2
; x 2 blocks of the texels: row y's A B, row y + 1's, row y's G R, row y + 1's (nc_word;
; docs/re-raster.md), and put them
;   - into texture memory at the place (bit 8 clear: tex_cube), in its order: strips of min(32, W)
;     columns, each all its row pairs (raster.c tex_level); the bound texture is then as it was
;     (the GEs put its 0x7200 and 0x3010 back: hgl_texflush; until 2026-12-05 texturing was turned
;     off here, which left gt6's GLperf mipmaps, bound before their levels 1-6, untextured);
;   - to the host (set: fadeflip, into the buffer the kernel's p.hi 11 gave), as 0x60 stores, a row
;     pair's blocks at a time from the first rows (rec9: every word as ge.u's, CONFIRMED).
; The kinds of texels (word 24 the components, 1 to 4; words 28-34 the CP's float path:
; [3][00] bits 31:28 the components - 1, its low half 0xFFFF (unsigned: the CP's u32n), [3][05] /
; [3][06] each field's bits and move, from the low byte, at most 64, [3][01] .. each one's order
; word, codes 1, 3, 4 and 5: docs/re-cp.md "The float path's fields"), each what ge.u makes of them
; (CONFIRMED against the JIT's ge.u on GLQuake's loads, 2026-11-29: build/quake/qt1, all of them
; to the host), the first three unswapped with each field moving its bits and order words 0x1111:
;   - RGBA bytes (4, 3, 0x08080808: tex_cube, fadeflip, GLQuake's pictures): RGBA_8, as above;
;   - RGB (3, 2, 0x00100808: GLQuake's walls), a word a texel, R, G, then blue and libGL's padding
;     byte as one 16-bit field, its first byte the value: RGBA_8, alpha 0xFF (nc_rgb);
;   - luminance bytes (1, 0, 0x00000008: GLQuake's lightmaps), four a word, rows packed (or each
;     row's to a word, when the data count says so): I_12A_4 16-bit texels (nc_word16), to the
;     host a row pair's two words per column pair (row y's, then row y + 1's), into texture memory
;     in 16-bit strips of min(64, W) columns (CONFIRMED 2026-12-05 against the JIT's ge.u on gt6's
;     GLperf 64 x 64 loads, this one-component kind's and the two-component one's below);
;   - any other RGB or RGBA, or the two above under the CP's 0x201 swap (word 38:
;     GL_UNPACK_SWAP_BYTES): kind 3, read a field at a time as the CP reads it (nc_gval), rows
;     packed or each row's to a word as the data count says: RGBA_8 as the first two (2026-12-04:
;     ogl's 8 x 8 and 16 x 16 GL_RGB bytes at GL_UNPACK_ALIGNMENT 1, 0x00080808, 24 bits a texel,
;     the JIT's ge.u's texels in gt3);
;   - any other luminance (GLperf's of GL_RGBA unsigned shorts, gt4: one 64-bit field, order word
;     0x02021111, R): as luminance bytes, read a field at a time (nc_lgen), as kind 3;
;   - two components (GL_LUMINANCE_ALPHA; GLperf's of GL_RGBA unsigned shorts, gt6's tex 4-7: a
;     48-bit field and a 16-bit one, order words 0x02021111, R and A): IA_8 16-bit texels, A << 8
;     | I, placed as I_12A_4's (nc_word16, nc_t16: CONFIRMED, every word of gt6's 64 x 64 load the
;     JIT's ge.u's).
; Word 27, 1: the program's texels are GL_ABGR_EXT, the last component first (6.5.22's libGLcore,
; CONFIRMED 2026-12-31).  The CP turns round every four values it hands the GEs, three of three
; components, so with one or two components texels change places too (cp.u's [0][02], its loops from
; 0x48D6; every kind CONFIRMED by texloadchk.py; a row that ends within such a group leaves ge.u
; values nothing wrote).  SGI's demo Smoke & Mirrors loads its movie so, a picture a frame: until
; 2026-12-31 the word was passed over, and the movie was red where it is blue.
; Those are the texel kinds libGLcore asks for in every trace, word 9's low byte (DST_TEXEL_*: 7
; RGBA_8 for three and four components, 2 I_12A_4 for one, 3 IA_8 for two).  Word 9 says which the
; GEs make, whatever the components (2026-12-05, CONFIRMED by injection into the JIT's ge.u: every
; kind, 2D and 3D, its texels' values and places, docs/re-raster.md "Texturing on"): 1 I_16, 2
; I_12A_4, 3 IA_8, 4 RGB_5, 5 RGBA_4 16 bits (nc_t16), 6 IA_12 and 7 RGBA_8 32 (two slices), 8
; RGB_12 and 9 RGBA_12 64 (four, nc_wk), each kind with the components it reads (nc_kcomp; any
; other count reads the CP's stream out of step: logged and not loaded), any kind but the three
; above read a field at a time, each value made as ge.u makes it (nc_cv).  The 32- and 64-bit kinds
; go into texture memory as RGBA_8, a column pair's words in a row pair 2 x the slices, the 16-bit
; ones as I_12A_4 (2D strips of min(32, W) and min(64, W) columns; raster.c tex_level).
; A 3D texture (GL_EXT_texture3D: word 9's 0x20000, word 8 its depth D; ogl's tex3d) is H D rows of
; W texels, slice after slice, read as a W x H D level, and goes into texture memory in its 3D order
; (.mem; raster.c tex_level3, CONFIRMED by ge.u's placements), to the host as a level of those H D
; rows (CONFIRMED 2026-12-24, tools/re/texloadchk.py: every kind but RGB_12, whose fourth slice ge.u
; doesn't write; OpenGL Volumizer's volumes.  Until then nothing was sent).
; A part of a level (glTexSubImage2DEXT: words 10-13 not 0, 0, W - 1, H - 1; libGLcore widens it to
; multiples of 32 columns and rows; sgironwail's light maps send changed strips of 32 rows) brings
; its own texels only: into texture memory each goes where the whole level has it (.kpart, .part:
; strip by strip, the row pairs from y0 / 2; CONFIRMED against venice JIT's ge.u, 2026-12-20); to
; the host as a level of the part's size, as ge.u sends it.  It must lie inside a level whose sides
; are powers of two, x0 and y0 even, x1 and y1 odd (ge.u takes columns in eights, rows in twos);
; libGLcore's larger rectangle for a level under 32 texels one way, which ge.u lays out otherwise
; and writes past, isn't loaded.  Until 2026-12-20 no part was loaded at all (docs/re/hle-opengl.md
; "Part of a level: glTexSubImage2D").
; Anything else is logged, each kind once (components and word 9's kind, [3][00], [3][05], its
; size), and not loaded.  A scale or bias other than none, another swap mode, or a data count other
; than the texels', is logged once and taken as none (GUESS: no trace has one)
h_texnocopy:
  push rbx
  push rsi
  push rdi
  push r12
  push r13
  push r14
  push r15
  sub rsp, 48
  stmxcsr [rsp + 32]                              ; MXCSR: round to nearest, no FTZ / DAZ, for
  mov dword [rsp + 36], 0x1f80                    ; nc_cv's single-precision steps (the caller's put
  ldmxcsr [rsp + 36]                              ; back at .out: the R3000's may hold the R3010's)
  cmp edx, 39
  jb .out
  mov rbx, rcx
  mov esi, edx
  cmp dword [nc_ctot], 0                          ; (a u.hi 5F still waiting for its data: dropped,
  je .fresh                                       ; nc_cut)
  call nc_drop
.fresh:
  mov ecx, [rbx + 24*4]                           ; the kind: components 1 to 4 ...
  mov dword [nc_swap], 0
  mov dword [nc_lgen], 0
  lea eax, [rcx - 1]
  cmp eax, 3
  ja .fmt
.kc:
  mov eax, [rbx + 28*4]                           ; ... [3][00]'s top nibble the components - 1,
  shr eax, 28                                     ; its low half 0xFFFF (unsigned fields: the CP's
  lea r8d, [rcx - 1]                              ; u32n loop), no bits skipped at the first texel
  cmp eax, r8d
  jne .fmt
  cmp word [rbx + 28*4], 0xffff
  jne .fmt
  test dword [rbx + 28*4], 0x0fff0000
  jnz .fmt
  movzx eax, word [rbx + 28*4]
  mov [nc_one], eax
  mov eax, [rbx + 38*4]                           ; the CP's swap: none or 0x201
  test eax, eax
  jz .ksw
  cmp eax, 0x201
  jne .fmt
  mov dword [nc_swap], 1
.ksw:
  xor edi, edi                                    ; r13 = whose the first field is, r14 the step to the
  xor r13d, r13d                                  ; next one's: component 0 and 1, or under the CP's
  lea r14d, [rdi + 1]                             ; flip (word 27) the last and -1.  The CP then turns
  cmp [rbx + 27*4], r14d                          ; round every four values, three of three components:
  jne .kdir                                       ; so with one or two, texels change places as well
  dec ecx                                         ; (edi = nc_fx: x xor 3, x xor 1)
  mov r13d, ecx
  neg r14
  lea edi, [r14 + 4]
  shr edi, cl
  inc ecx
.kdir:
  mov [nc_fx], edi
  mov r10d, [rbx + 29*4]                          ; field k: [3][05]'s byte k its bits, [3][06]'s
  mov r11d, [rbx + 30*4]                          ; how far it moves (each at most 64), its order
  xor r8d, r8d                                    ; word [3][01 + k] codes 1, 3, 4 and 5 alone
  xor r9d, r9d                                    ; (r8d: a texel's bits, the moves' sum)
.kf:
  movzx eax, r10b
  cmp eax, 64
  ja .fmt
  mov [nc_fw + r13*4], eax
  mov [nc_fp + r13*4], r8d
  movzx eax, r11b
  cmp eax, 64
  ja .fmt
  add r8d, eax
  mov eax, [rbx + 31*4 + r9*4]
  mov [nc_fo + r13*4], eax
  add r13, r14
  mov r12d, 4
.kcode:
  mov edx, eax
  and edx, 15
  cmp edx, 1
  je .kcok
  cmp edx, 3
  jb .fmt
  cmp edx, 5
  ja .fmt
.kcok:
  shr eax, 4
  dec r12d
  jnz .kcode
  shr r10d, 8
  shr r11d, 8
  inc r9d
  cmp r9d, ecx
  jb .kf
  test r10d, r10d                                 ; (no field past the components, and a texel
  jnz .fmt                                        ; takes bits)
  test r11d, r11d
  jnz .fmt
  test r8d, r8d
  jz .fmt
  mov [nc_bits], r8d
  mov [nc_nc], ecx
  test r14d, r14d                                 ; the kinds ge.u's texels were checked on: not
  js .kgen                                        ; flipped, unswapped, each field moving its bits,
  cmp dword [nc_swap], 0                          ; every order word 0x1111
  jne .kgen
  mov edx, [rbx + 29*4]
  cmp edx, [rbx + 30*4]
  jne .kgen
  xor r9d, r9d
.k11:
  cmp dword [rbx + 31*4 + r9*4], 0x1111
  jne .kgen
  inc r9d
  cmp r9d, ecx
  jb .k11
  cmp ecx, 1
  je .kl
  cmp ecx, 3
  je .krgb
  cmp edx, 0x08080808                             ; RGBA bytes
  jne .kgen
  mov dword [nc_kind], 0
  jmp .kind
.krgb:
  cmp edx, 0x00100808                             ; RGB, blue and the padding byte one field
  jne .kgen
  mov dword [nc_kind], 1
  jmp .kind
.kl:
  cmp edx, 0x00000008                             ; luminance bytes
  jne .kgen
  mov dword [nc_kind], 2
  jmp .kind
.kgen:                                            ; any other: kind 3, a field at a time (nc_gval),
  mov dword [nc_kind], 3                          ; or for one or two components, kind 2 read so
  cmp ecx, 2                                      ; (nc_lgen)
  ja .kind
  mov dword [nc_kind], 2
  mov dword [nc_lgen], 1
.kind:                                            ; word 9's texel kind with the components it takes
  movzx eax, byte [rbx + 9*4]                     ; (nc_kcomp); its slices nc_ns, 1 for 1-5, 2 for
  lea edx, [rax - 1]                              ; IA_12 and RGBA_8, 4 for RGB_12 and RGBA_12
  cmp edx, 8
  ja .fmt
  lea r8, [nc_kcomp]
  mov edx, [r8 + rdx*4]
  mov ecx, [nc_nc]
  bt edx, ecx
  jnc .fmt
  mov [nc_tk], eax
  mov ecx, 1
  mov edx, 1
  cmp eax, 6
  jb .ns
  mov ecx, 2
  mov edx, 2
  cmp eax, 8
  jb .ns
  mov ecx, 4
  mov edx, 3
.ns:
  mov [nc_ns], ecx
  mov [nc_sh], edx
  cmp eax, 7                                      ; RGBA_8: the kinds above as they are (three and
  je .tk_ok                                       ; four components: 0, 1 or 3)
  cmp ecx, 1                                      ; IA_12, RGB_12, RGBA_12: kind 3, a field at a time
  je .tk16                                        ; (nc_wk)
  mov dword [nc_kind], 3
  jmp .tk_ok
.tk16:                                            ; 16 bits: luminance bytes as I_12A_4 as above (nc_word16),
  cmp eax, 2                                      ; any other kind 2 read a field at a time (nc_t16)
  jne .tk_gen
  cmp dword [nc_kind], 2
  je .tk_ok
.tk_gen:
  mov dword [nc_kind], 2
  mov dword [nc_lgen], 1
.tk_ok:
  mov eax, [rbx + 6*4]                            ; W and H: 2 to 4096, even
  mov ecx, [rbx + 7*4]
  lea edx, [rax - 2]
  cmp edx, 4096 - 2
  ja .fmt
  lea edx, [rcx - 2]
  cmp edx, 4096 - 2
  ja .fmt
  test eax, 1
  jnz .fmt
  test ecx, 1
  jnz .fmt
  mov dword [nc_d], 0                             ; (2D)
  mov dword [nc_part], 0
  test dword [rbx + 9*4], 0x20000                 ; a 3D texture: word 8 its depth D; W, H and D
  jz .k2d                                         ; powers of two (GL's), W H D at most 2^22; the
  mov edx, [rbx + 8*4]                            ; data H D rows of W texels (ecx = H D from here)
  lea r8d, [rdx - 1]
  cmp r8d, 4096 - 1
  jae .fmt
  test edx, r8d
  jnz .fmt
  lea r8d, [rax - 1]
  test eax, r8d
  jnz .fmt
  lea r8d, [rcx - 1]
  test ecx, r8d
  jnz .fmt
  mov r8d, eax
  imul r8, rcx
  imul r8, rdx
  cmp r8, 1 << 22
  ja .fmt
  mov [nc_d], edx
  mov [nc_h3], ecx
  imul ecx, edx
  jmp .kdim
.k2d:
  mov r8d, [rbx + 10*4]                           ; words 10-13 the columns and rows the data are: the
  mov r9d, [rbx + 11*4]                           ; whole level's, 0, 0, W - 1, H - 1 ...
  mov r10d, [rbx + 12*4]
  mov r11d, [rbx + 13*4]
  lea edx, [r10 + 1]
  cmp edx, eax
  jne .kpart
  lea edx, [r11 + 1]
  cmp edx, ecx
  jne .kpart
  mov edx, r8d
  or edx, r9d
  jz .kdim
.kpart:                                           ; ... or a part's, in a level of powers of two (GL's):
  cmp r10d, eax                                   ; whole column pairs and row pairs inside it
  jae .fmt
  cmp r11d, ecx
  jae .fmt
  lea edx, [rax - 1]
  test eax, edx
  jnz .fmt
  lea edx, [rcx - 1]
  test ecx, edx
  jnz .fmt
  cmp r8d, r10d
  ja .fmt
  cmp r9d, r11d
  ja .fmt
  mov edx, r8d
  or edx, r9d
  test edx, 1
  jnz .fmt
  mov edx, r10d
  and edx, r11d
  test edx, 1
  jz .fmt
  mov [nc_lw], eax
  mov [nc_lh], ecx
  mov [nc_px], r8d
  mov [nc_py], r9d
  mov eax, r10d                                   ; (from here on the data are a part's columns by its
  sub eax, r8d                                    ; rows; to the host they go as a level of that size,
  inc eax                                         ; as ge.u's: CONFIRMED)
  mov ecx, r11d
  sub ecx, r9d
  inc ecx
  test dword [rbx + 9*4], 0x100
  jnz .kdim
  mov dword [nc_part], 1
.kdim:
  mov [nc_w], eax
  mov [nc_h], ecx
  imul eax, ecx
  mov edi, eax                                    ; edi = the data words: a texel a word, or
  cmp dword [nc_kind], 3                          ; kind 3's bits (and luminance's read so), or
  je .w3                                          ; luminance's bytes four a word, rows packed or
  cmp dword [nc_kind], 2                          ; (when the count says so) each row's to a word
  jne .words
  cmp dword [nc_lgen], 0
  jne .w3
  mov eax, [nc_w]
  mov [nc_stride], eax
  add eax, 3
  shr eax, 2
  imul eax, ecx
  cmp [rbx + 35*4], eax
  jne .packed
  shl eax, 2                                      ; (W rounded up to 4 bytes a row)
  xor edx, edx
  div ecx
  mov [nc_stride], eax
.packed:
  mov eax, [nc_stride]
  imul eax, ecx
  add eax, 3
  shr eax, 2
  mov edi, eax
  jmp .words
.w3:                                              ; kind 3: rows packed, or each row's to a word when
  mov eax, [nc_w]                                 ; the count says so (neither: packed, the count
  imul eax, [nc_bits]                             ; logged below)
  mov [nc_rbits], rax
  mov r8d, eax                                    ; (a row's bits)
  imul rax, rcx
  add rax, 31
  shr rax, 5
  mov edi, eax                                    ; packed
  cmp [rbx + 35*4], eax
  je .words
  lea eax, [r8 + 31]
  and eax, ~31
  mov r8d, eax
  imul rax, rcx
  shr rax, 5
  cmp [rbx + 35*4], eax
  jne .words
  mov [nc_rbits], r8                              ; each row's to a word
  mov edi, eax
.words:
  lea edx, [rsi - 39]
  cmp edx, edi
  jb .short                                       ; (fewer words than texels: the IDMAs' to come?)
  xor edx, edx                                    ; the transfer as none?
  cmp [rbx + 35*4], edi
  setne dl
  mov r8d, 14
.scale:
  cmp dword [rbx + r8*4], 0x3f800000
  setne al
  or dl, al
  inc r8d
  cmp r8d, 18
  jb .scale
.bias:
  cmp dword [rbx + r8*4], 0
  setne al
  or dl, al
  inc r8d
  cmp r8d, 23
  jb .bias
  cmp dword [nc_kind], 3                          ; (kind 3 and luminance read so carry the swap
  je .xsw                                         ; out)
  cmp dword [nc_lgen], 0
  jne .xsw
  cmp dword [rbx + 38*4], 0
  setne al
  or dl, al
.xsw:
  test dl, dl
  jz .xfer_ok
  bts dword [nc_logged], 1
  jc .xfer_ok
  LOG "hle: u.hi 5F with a scale, bias, swap or data count not modelled: taken as is", NL
.xfer_ok:
  lea rax, [rbx + 39*4]
  mov [nc_data], rax
  lea eax, [rsi - 39]
  mov [nc_nw], eax
  call nc_tabfor
  test dword [rbx + 9*4], 0x100
  jz .mem
                                                  ; to the host: for each row pair, each column
  xor r12d, r12d                                  ; pair's block, its 2 nc_ns words, k: (slice 0,
  cmp qword [nc_tab], 0                           ; row y), (0, y + 1), (1, y), (1, y + 1) ...
  jne .h_tab                                      ; (a 3D texture as a level of its H D rows)
.h_row:
  cmp r12d, [nc_h]                                ; (RGBA_8's, CONFIRMED: rec9; 16 bits' row y's
  jae .out                                        ; then row y + 1's, CONFIRMED: GLQuake's
  xor r13d, r13d                                  ; lightmaps; the four-slice kinds' eight as
.h_col:                                           ; RGBA_8's, CONFIRMED: texloadchk.py's RGBA_12)
  cmp r13d, [nc_w]
  jae .h_rows
  xor r14d, r14d
.h_k:
  mov r8d, r13d
  mov r9d, r14d
  and r9d, 1
  add r9d, r12d
  mov ecx, r14d
  shr ecx, 1
  call nc_texel
  M 0x60, eax
  inc r14d
  mov eax, [nc_ns]
  add eax, eax
  cmp r14d, eax
  jb .h_k
  add r13d, 2
  jmp .h_col
.h_rows:
  add r12d, 2
  jmp .h_row
.h_tab:                                           ; (by the tables, at most 64 words at a time: edi
  mov edi, 64                                     ; columns)
  mov ecx, [nc_sh]
  dec ecx
  shr edi, cl
  cmp edi, [nc_w]
  cmova edi, [nc_w]
.h_trow:
  cmp r12d, [nc_h]
  jae .out
  xor r13d, r13d
.h_tcol:
  mov rdx, [nc_buf_ptr]
  mov r8d, r13d
  mov r9d, r12d
  mov ecx, edi
  call nc_tchunk
  mov r15d, edi
  imul r15d, [nc_ns]
  xor r14d, r14d
.h_tword:
  mov rax, [nc_buf_ptr]
  M 0x60, [rax + r14*4]
  inc r14d
  cmp r14d, r15d
  jb .h_tword
  add r13d, edi
  cmp r13d, [nc_w]
  jb .h_tcol
  add r12d, 2
  jmp .h_trow

; Into texture memory (CONFIRMED by ge.u's placements: gt6's GLperf loads, and 16 RGBA_8 sizes, 27
; 16-bit ones and 5 of each other kind in 3D), in its order (raster.c tex_level, tex_level3): a 2D
; level is a 3D one of depth 1.  Groups of k slices, each in strips of cols columns left to right,
; a strip all its row pairs, a row pair each slice's chunk in turn, nc_ns cols words: word c the
; column pair c >> nc_sh's, row c & 1, slice (c >> 1) mod nc_ns (RGBA_8's A B, G R; 16 bits:
; columns c & ~1 and the next, nc_word16).  2D: cols min(32, W), min(64, W) for 16 bits, the last
; strip part of one where W isn't a multiple; 3D: cols min(16, W), min(8, W) for 64 bits, k min(4,
; D), min(8, D) for 16 bits.  The open record goes first (hgl_texflush: the bound texture kept, as
; the GEs put it back)
.mem:
  call hgl_texflush
  mov eax, [rbx + 2*4]                            ; the place: g_texw's index
  mov ecx, eax
  and ecx, 0xfffff
  add ecx, [rbx + 3*4]
  and ecx, 0xfffff
  add ecx, ecx
  test eax, 1 << 20
  jz .b0
  add ecx, [g_recfg + recfg.tbank]
.b0:
  mov r12d, ecx                                   ; r12d = the next word's place
  cmp dword [nc_part], 0
  jne .part
  cmp dword [nc_d], 0
  jne .m3
  mov ecx, 32                                     ; 2D: cols at most (ecx), k (edx), a slice's
  cmp dword [nc_ns], 1                            ; rows (eax)
  jne .m2
  mov ecx, 64
.m2:
  mov edx, 1
  mov eax, [nc_h]
  jmp .dims
.m3:
  mov ecx, 16                                     ; 3D
  cmp dword [nc_ns], 4
  jne .m3c
  mov ecx, 8
.m3c:
  mov edx, 4
  cmp dword [nc_ns], 1
  jne .m3k
  mov edx, 8
.m3k:
  cmp edx, [nc_d]
  cmova edx, [nc_d]
  mov eax, [nc_h3]
.dims:
  mov [nc_hs], eax
  mov [nc_k], edx
  mov eax, [nc_w]
  cmp eax, ecx
  cmova eax, ecx
  mov [nc_cols], eax
  mov ecx, eax
  imul eax, [nc_ns]
  mov [nc_chunk], eax
  mov eax, [nc_w]                                 ; a group's columns: W, up to whole strips
  add eax, ecx
  dec eax
  xor edx, edx
  div ecx
  imul eax, ecx
  mov [nc_gw], eax
  mov edi, [nc_w]                                 ; edi = the words: W H (D) nc_ns / 2
  imul edi, [nc_h]
  imul edi, [nc_ns]
  shr edi, 1
  xor r14d, r14d                                  ; r14d = the words so far, r15d nc_buf's
  xor r15d, r15d
  mov dword [nc_z0], 0
.grp:
  mov dword [nc_x0], 0
.strip:
  mov dword [nc_y0], 0
.rpair:
  mov dword [nc_zs], 0
.slice:
  mov eax, [nc_z0]                                ; the slice's row pair in the data: rows z H + y0
  add eax, [nc_zs]                                ; and the next
  imul eax, [nc_hs]
  add eax, [nc_y0]
  mov [nc_yb], eax
  cmp qword [nc_tab], 0
  jne .tabs
  xor r13d, r13d                                  ; r13d = word c
.word:
  mov r8d, r13d
  mov ecx, [nc_sh]
  shr r8d, cl
  add r8d, r8d
  add r8d, [nc_x0]
  mov r9d, r13d
  and r9d, 1
  add r9d, [nc_yb]
  mov ecx, r13d
  shr ecx, 1
  mov eax, [nc_ns]
  dec eax
  and ecx, eax
  call nc_texel
  mov rdx, [nc_buf_ptr]
  mov [rdx + r15*4], eax
  inc r15d
  inc r14d
  cmp r15d, 256
  jb .room
  mov ecx, r12d
  mov edx, r15d
  add r12d, r15d
  xor r15d, r15d
  call nc_put
.room:
  cmp r14d, edi
  jae .last
  inc r13d                                        ; the next word, slice, row pair, strip, group
  cmp r13d, [nc_chunk]
  jb .word
.sliced:
  inc dword [nc_zs]
  mov eax, [nc_zs]
  cmp eax, [nc_k]
  jb .slice
  add dword [nc_y0], 2
  mov eax, [nc_y0]
  cmp eax, [nc_hs]
  jb .rpair
  mov eax, [nc_cols]
  add eax, [nc_x0]
  mov [nc_x0], eax
  cmp eax, [nc_gw]
  jb .strip
  mov eax, [nc_k]
  add [nc_z0], eax
  jmp .grp
.tabs:                                            ; the whole chunk by the tables (its words divide 256)
  mov rdx, [nc_buf_ptr]
  lea rdx, [rdx + r15*4]
  mov r8d, [nc_x0]
  mov r9d, [nc_yb]
  mov ecx, [nc_cols]
  call nc_tchunk
  mov eax, [nc_chunk]
  add r15d, eax
  add r14d, eax
  cmp r15d, 256
  jb .troom
  mov ecx, r12d
  mov edx, r15d
  add r12d, r15d
  xor r15d, r15d
  call nc_put
.troom:
  cmp r14d, edi
  jb .sliced
.last:
  test r15d, r15d
  jz .out
  mov ecx, r12d
  mov edx, r15d
  call nc_put
  jmp .out

; Part of a level (words 10-13: glTexSubImage2D's) into texture memory: each texel where the whole
; level has it (CONFIRMED 2026-12-20 by injection into ge.u: every kind, the part's columns multiples
; of 8, its rows even; libGLcore widens every part to multiples of 32 of both), the rest of the level
; as it was.  So strip by strip, in each the part's row pairs, whose words there are one run
; (edi nc_ns of them) or, the strip's whole width, go on from one row pair to the next.  r12d the
; level's place; nc_w and nc_h the part's size, nc_x0 its column in hand, r14d its row, r13d the row
; pair's place, r15d nc_buf's words, the first one's place nc_pat.  (Until 2026-12-20 a part wasn't
; loaded: a level short of its texels, logged once.  A game that sends only the rows of its light maps
; that changed kept the light of the first frame it drew them in: docs/re/hle-opengl.md.)
.part:
  mov ecx, 64                                     ; a strip's columns, and a row pair's words in it
  cmp dword [nc_ns], 1
  je .pcols
  mov ecx, 32
.pcols:
  mov eax, [nc_lw]
  cmp eax, ecx
  cmova eax, ecx
  mov [nc_cols], eax
  imul eax, [nc_ns]
  mov [nc_chunk], eax
  mov dword [nc_x0], 0
.pstrip:
  mov eax, [nc_px]                                ; the column in the level, edx in its strip, eax the
  add eax, [nc_x0]                                ; strip's first, edi the part's columns in it
  mov ecx, [nc_cols]
  lea edx, [rcx - 1]
  and edx, eax
  sub eax, edx
  sub ecx, edx
  mov edi, [nc_w]
  sub edi, [nc_x0]
  cmp edi, ecx
  cmova edi, ecx
  imul eax, [nc_lh]                               ; the first row pair's place: the strips before it,
  shr eax, 1                                      ; the row pairs above it, the columns before it
  add eax, edx
  imul eax, [nc_ns]
  mov ecx, [nc_py]
  shr ecx, 1
  imul ecx, [nc_chunk]
  add eax, ecx
  lea r13d, [r12 + rax]
  xor r14d, r14d
  xor r15d, r15d
.ppair:
  test r15d, r15d
  jnz .pgo
  mov [nc_pat], r13d
.pgo:
  cmp qword [nc_tab], 0
  je .pslow
  mov rdx, [nc_buf_ptr]
  lea rdx, [rdx + r15*4]
  mov r8d, [nc_x0]
  mov r9d, r14d
  mov ecx, edi
  call nc_tchunk
  jmp .pdone
.pslow:
  xor esi, esi                                    ; (word c, as above)
.pword:
  mov r8d, esi
  mov ecx, [nc_sh]
  shr r8d, cl
  add r8d, r8d
  add r8d, [nc_x0]
  mov r9d, esi
  and r9d, 1
  add r9d, r14d
  mov ecx, esi
  shr ecx, 1
  mov eax, [nc_ns]
  dec eax
  and ecx, eax
  call nc_texel
  mov rdx, [nc_buf_ptr]
  lea ecx, [r15 + rsi]
  mov [rdx + rcx*4], eax
  inc esi
  mov eax, edi
  imul eax, [nc_ns]
  cmp esi, eax
  jb .pword
.pdone:
  mov eax, edi
  imul eax, [nc_ns]
  add r15d, eax
  add r13d, [nc_chunk]
  add r14d, 2
  cmp eax, [nc_chunk]
  jne .pput
  add eax, r15d
  cmp eax, 256
  ja .pput
  cmp r14d, [nc_h]
  jb .ppair
.pput:
  mov ecx, [nc_pat]
  mov edx, r15d
  xor r15d, r15d
  call nc_put
  cmp r14d, [nc_h]
  jb .ppair
  add edi, [nc_x0]
  mov [nc_x0], edi
  cmp edi, [nc_w]
  jb .pstrip
  jmp .out

.short:                                           ; fewer data words than the texels take: the rest
  mov eax, [rbx + 35*4]                           ; in the kernel's IDMAs (see above), if word 35
  cmp eax, edi                                    ; has them all and the store's words were all
  jb .fmt                                         ; kept (HLE_WMAX); the level then waits for them
  cmp esi, HLE_WMAX                               ; in nc_cbuf, for its bank's p.hi FC {1}s (h_fc,
  jae .fmt                                        ; nc_more).  Else not loaded (.fmt), and over
  cmp eax, NC_CMAX - 39                           ; NC_CMAX logged once (.big)
  ja .big
  add eax, 39
  mov [nc_ctot], eax
  mov [nc_cn], esi
  mov rax, [bank_cur]
  mov [nc_cbank], rax
  mov ecx, esi
  mov rsi, rbx
  mov rdi, [nc_cbuf_ptr]
  rep movsd
  jmp .out
.big:
  bts dword [nc_logged], 3
  jc .out
  mov ecx, [rbx + 35*4]
  LOG "hle: u.hi 5F whose data the kernel's IDMAs bring, more words than the HLE keeps: not ", \
      "loaded; data words ", DEC ecx, NL
  jmp .out

.fmt:                                             ; each new (components | word 9's kind << 8, [3][00],
  mov eax, [rbx + 24*4]                           ; [3][05]) logged once, with its first size
  movzx ecx, byte [rbx + 9*4]                     ; (nc_seen, 16 kinds)
  shl ecx, 8
  or eax, ecx
  mov ecx, [rbx + 28*4]
  mov edx, [rbx + 29*4]
  xor r8d, r8d
.fs:
  cmp r8d, [nc_nseen]
  jae .fnew
  lea r9, [nc_seen]
  imul r10d, r8d, 12
  cmp eax, [r9 + r10]
  jne .fn
  cmp ecx, [r9 + r10 + 4]
  jne .fn
  cmp edx, [r9 + r10 + 8]
  je .out
.fn:
  inc r8d
  jmp .fs
.fnew:
  cmp r8d, 16
  jae .out
  lea r9, [nc_seen]
  imul r10d, r8d, 12
  mov [r9 + r10], eax
  mov [r9 + r10 + 4], ecx
  mov [r9 + r10 + 8], edx
  inc dword [nc_nseen]
  mov ecx, [rbx + 24*4]
  mov r8d, [rbx + 28*4]
  mov r9d, [rbx + 29*4]
  mov r10d, [rbx + 6*4]
  mov r11d, [rbx + 7*4]
  LOG "hle: u.hi 5F (glTexImage2D) of a format not modelled: not loaded: components ", DEC ecx, \
      ", [3][00] ", HEX32 r8d, ", [3][05] ", HEX32 r9d, ", first ", DEC r10d, " x ", DEC r11d, \
      ", data words "
  mov ecx, [rbx + 35*4]
  mov r8d, [rbx + 9*4]
  LOG DEC ecx, " of ", DEC esi, ", word 9 ", HEX32 r8d, NL
.out:
  ldmxcsr [rsp + 32]
  add rsp, 48
  pop r15
  pop r14
  pop r13
  pop r12
  pop rdi
  pop rsi
  pop rbx
  ret

; nc_tabfor(): h_texnocopy's texels by tables (nc_tchunk), 2026-12-19.  In nearly every kind each of a
; texel's components comes from one whole byte of the data: the texel is then the exclusive or of a
; table's word for each of those bytes.  nc_tab = the level's tables, or 0 where that doesn't hold
; (16-bit fields read in full, packed pixels, a field of constants), for the 12-bit kinds (nc_wk) and
; for a width that isn't a power of two (a last strip in part): a texel at a time then, as before.
; nc_texel itself makes the tables, from one texel with each byte in turn, so they can't differ from
; it: 768 to 1,024 texels' work, once a kind; the last NC_TSETS kinds' are kept.  A 16-bit texel is in
; the word's low half, an RGBA_8 one A B G R from the top.  (A game's light maps, RGB_5 from RGB
; bytes: 5.4 ms of the pipe's thread a frame, the game asleep until they were in, now 0.2:
; docs/perf-ledger.md.)  Keeps every register but the volatile ones.
nc_tabfor:
  push rbx
  push rsi
  push rdi
  push r12
  push r13
  push r14
  push r15
  sub rsp, 48
  mov qword [nc_tab], 0
  mov eax, [nc_tk]                                ; 16 bits a texel, or RGBA_8
  cmp eax, 7
  je .tk
  cmp eax, 5
  ja .out
.tk:
  cmp dword [nc_fx], 0                            ; (a texel's bytes are its own)
  jne .out
  cmp dword [nc_part], 0                          ; (a part asks for the columns it has)
  jne .wide
  mov eax, [nc_w]
  lea ecx, [rax - 1]
  test eax, ecx
  jnz .out
.wide:
  mov eax, [nc_rbits]                             ; a row's bits: a field's kinds', a word a texel, or
  cmp dword [nc_kind], 3                          ; luminance's bytes
  je .row
  cmp dword [nc_lgen], 0
  jne .row
  mov eax, [nc_w]
  shl eax, 5
  cmp dword [nc_kind], 2
  jne .row
  mov eax, [nc_stride]
  shl eax, 3
.row:
  mov ecx, eax
  or ecx, [nc_bits]
  test ecx, 7
  jnz .out
  shr eax, 3
  mov [nc_trow], eax
  vpxor xmm0, xmm0, xmm0
  vmovdqu [nc_tkey], ymm0
  vmovdqu [nc_tkey + 32], ymm0
  vmovdqu [nc_ttmp], ymm0
  vmovdqu [nc_ttmp + 32], ymm0
  movzx eax, byte [nc_kind]                       ; the kind: what nc_texel goes by
  mov ah, [nc_lgen]
  mov ecx, [nc_tk]
  shl ecx, 16
  or eax, ecx
  mov ecx, [nc_nc]
  shl ecx, 24
  or eax, ecx
  mov [nc_tkey], eax
  mov eax, [nc_swap]
  mov [nc_tkey + 4], eax
  mov eax, [nc_bits]
  mov [nc_tkey + 8], eax
  mov eax, [nc_one]
  mov [nc_tkey + 12], eax
  lea rsi, [nc_tkey]
  xor ebx, ebx                                    ; ebx = component k, r12d its field's first bit,
  xor r13d, r13d                                  ; r13d the bytes taken so far
.field:
  mov eax, [nc_fw + rbx*4]
  mov [rsi + rbx*4 + 16], eax
  mov r12d, [nc_fp + rbx*4]
  mov [rsi + rbx*4 + 32], r12d
  mov edx, [nc_fo + rbx*4]
  mov [rsi + rbx*4 + 48], edx
  mov r8d, -1                                     ; r8d = the 4-bit step that every code 1 of its
  xor ecx, ecx                                    ; order word takes (nc_gval)
.code:
  mov eax, edx
  shr eax, cl
  and eax, 15
  cmp eax, 1
  jne .coded
  mov r9d, edx
  shr r9d, 16
  shr r9d, cl
  and r9d, 15
  test r8d, r8d
  js .step
  cmp r8d, r9d
  jne .out
.step:
  mov r8d, r9d
.coded:
  add ecx, 4
  cmp ecx, 16
  jb .code
  test r8d, r8d
  js .out                                         ; (none: a constant)
  lea eax, [r12 + r8*4]
  test eax, 7
  jnz .out
  lea ecx, [rax + 8]
  cmp ecx, [nc_bits]
  ja .out
  shr eax, 3
  bts r13d, eax
  jc .out                                         ; (two components of one byte)
  mov [nc_toff + rbx*4], eax
  inc ebx
  cmp ebx, [nc_nc]
  jb .field
  mov rdi, [nc_tsets_ptr]                         ; made already?
  vmovdqu ymm0, [nc_tkey]
  vmovdqu ymm1, [nc_tkey + 32]
  mov ecx, NC_TSETS
.set:
  vpcmpeqd ymm2, ymm0, [rdi]
  vpcmpeqd ymm3, ymm1, [rdi + 32]
  vpand ymm2, ymm2, ymm3
  vpmovmskb eax, ymm2
  cmp eax, -1
  je .have
  add rdi, NC_TSET
  dec ecx
  jnz .set
  mov edi, [nc_tnext]                             ; no: the set made longest ago
  inc dword [nc_tnext]
  and edi, NC_TSETS - 1
  imul edi, edi, NC_TSET
  add rdi, [nc_tsets_ptr]
  mov rax, [nc_data]
  mov [rsp + 32], rax
  mov eax, [nc_nw]
  mov [rsp + 40], eax
  lea rax, [nc_ttmp]                              ; a texel and its neighbour, every byte 0
  mov [nc_data], rax
  mov dword [nc_nw], 16
  call .texel
  mov r14d, eax                                   ; r14d = the texel of 0s
  xor ebx, ebx
.table:
  lea rax, [nc_toff]                              ; r15 = the component's byte in host memory, rsi its
  mov r15d, [rax + rbx*4]                         ; table
  cmp dword [nc_swap], 0
  jne .swapped
  xor r15d, 3
.swapped:
  lea rax, [nc_ttmp]
  add r15, rax
  mov esi, ebx
  shl esi, 10
  lea rsi, [rdi + rsi + 64]
  xor r12d, r12d
.byte:
  mov [r15], r12b
  call .texel
  xor eax, r14d
  mov [rsi + r12*4], eax
  inc r12d
  cmp r12d, 256
  jb .byte
  mov byte [r15], 0
  inc ebx
  cmp ebx, [nc_nc]
  jb .table
  xor r12d, r12d                                  ; (the first table's have the 0s' too)
.zero:
  xor [rdi + r12*4 + 64], r14d
  inc r12d
  cmp r12d, 256
  jb .zero
  mov rax, [rsp + 32]
  mov [nc_data], rax
  mov eax, [rsp + 40]
  mov [nc_nw], eax
  vmovdqu ymm0, [nc_tkey]
  vmovdqu [rdi], ymm0
  vmovdqu ymm0, [nc_tkey + 32]
  vmovdqu [rdi + 32], ymm0
.have:
  add rdi, 64
  mov [nc_tab], rdi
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
; -> eax: nc_ttmp's first texel, as the tables have it
.texel:
  sub rsp, 40
  xor r8d, r8d
  xor r9d, r9d
  xor ecx, ecx
  call nc_texel
  cmp dword [nc_ns], 1
  jne .two
  shr eax, 16
  add rsp, 40
  ret
.two:                                             ; RGBA_8: A B of slice 0, G R of slice 1
  and eax, 0xffff0000
  mov [rsp + 32], eax
  mov ecx, 1
  call nc_texel
  shr eax, 16
  or eax, [rsp + 32]
  add rsp, 40
  ret

; nc_tchunk(u32 x r8d, u32 y r9d, u32 columns ecx (even), u32 *words rdx): h_texnocopy's words of rows
; y and y + 1 from column x by the tables (nc_tab), in its order: for each column pair each slice's
; word of row y, then of row y + 1.  Clobbers the volatile registers.
%macro NC_PIX 2                                   ; %1 = the texel at byte ebx (%2 components); ebx on
  lea ecx, [rbx + r12]
  xor ecx, r11d
  movzx ecx, byte [rsi + rcx]
  mov %1, [r8 + rcx*4]
%if %2 > 1
  lea ecx, [rbx + r13]
  xor ecx, r11d
  movzx ecx, byte [rsi + rcx]
  xor %1, [r8 + rcx*4 + 0x400]
%endif
%if %2 > 2
  lea ecx, [rbx + r14]
  xor ecx, r11d
  movzx ecx, byte [rsi + rcx]
  xor %1, [r8 + rcx*4 + 0x800]
%endif
%if %2 > 3
  lea ecx, [rbx + r15]
  xor ecx, r11d
  movzx ecx, byte [rsi + rcx]
  xor %1, [r8 + rcx*4 + 0xc00]
%endif
  add ebx, ebp
%endmacro
%macro NC_ROW 2                                   ; %1 components, %2 slices: r10d column pairs to r9
%%pair:
  NC_PIX eax, %1
  NC_PIX edx, %1
%if %2 == 1
  shl eax, 16
  or eax, edx
  mov [r9], eax
  add r9, 8
%else
  mov edi, eax                                    ; A B, A B; then G R, G R
  and edi, 0xffff0000
  mov ecx, edx
  shr ecx, 16
  or edi, ecx
  mov [r9], edi
  shl eax, 16
  movzx edx, dx
  or eax, edx
  mov [r9 + 8], eax
  add r9, 16
%endif
  dec r10d
  jnz %%pair
  ret
%endmacro
nc_tchunk:
  push rbx
  push rbp
  push rsi
  push rdi
  push r12
  push r13
  push r14
  push r15
  sub rsp, 40
  mov [rsp], rdx
  mov eax, ecx
  shr eax, 1
  mov [rsp + 8], eax                              ; the column pairs
  mov edi, [nc_bits]
  shr edi, 3                                      ; a texel's bytes
  mov ebx, r9d
  imul ebx, [nc_trow]
  imul r8d, edi
  add ebx, r8d                                    ; ebx = the first texel's
  mov eax, ebx
  add eax, [nc_trow]
  mov [rsp + 12], eax                             ; (and the first of row y + 1)
  mov r12d, [nc_toff]
  mov r13d, [nc_toff + 4]
  mov r14d, [nc_toff + 8]
  mov r15d, [nc_toff + 12]
  xor r11d, r11d                                  ; r11d: a word's bytes from its top, or swapped
  cmp dword [nc_swap], 0
  jne .sw
  mov r11d, 3
.sw:
  mov rsi, [nc_data]
  mov r8, [nc_tab]
  mov eax, [nc_nc]                                ; by the components and the slices
  lea eax, [rax*2 + 5 - 3]
  cmp dword [nc_ns], 1
  jne .way
  mov eax, [nc_nc]
  dec eax
.way:                                             ; (1-4 components 0-3; RGBA_8's 3 and 4: 8 and 10)
  mov [rsp + 16], eax
  mov ebp, edi                                    ; ebp = a texel's bytes (pipe_t's no more: the rows
  mov r9, rdx                                     ; read none of it)
  mov r10d, [rsp + 8]
  call .rows
  mov r9, [rsp]                                   ; row y + 1's words between row y's
  add r9, 4
  mov r10d, [rsp + 8]
  mov ebx, [rsp + 12]
  mov eax, [rsp + 16]
  call .rows
  add rsp, 40
  pop r15
  pop r14
  pop r13
  pop r12
  pop rdi
  pop rsi
  pop rbp
  pop rbx
  ret
.rows:
  cmp eax, 2
  je .c3
  jb .c12
  cmp eax, 3
  je .c4
  cmp eax, 8
  jne .w4
  NC_ROW 3, 2
.w4:
  NC_ROW 4, 2
.c12:
  test eax, eax
  jnz .c2
  NC_ROW 1, 1
.c2:
  NC_ROW 2, 1
.c3:
  NC_ROW 3, 1
.c4:
  NC_ROW 4, 1

; nc_texel(x r8d, y r9d, slice ecx) -> eax: h_texnocopy's word there, nc_word's, or for 16-bit
; texels (nc_ns 1) nc_word16's (the slice 0).  Clobbers rdx, r10, r11
nc_texel:
  cmp dword [nc_ns], 1
  je nc_word16
  jmp nc_word

; nc_put(place ecx, n edx): nc_buf's first n words into texture memory from the place: getest -r's
; g_hle_texw (into the .rast), or raster_tex_words.  Keeps rbx, rsi, rdi, r12-r15
nc_put:
  sub rsp, 40
  mov r8d, edx
  mov rdx, [nc_buf_ptr]
  mov rax, [g_hle_texw]
  test rax, rax
  jz .raster
  call rax
  add rsp, 40
  ret
.raster:
  call raster_tex_words
  add rsp, 40
  ret

; nc_word(x r8d, y r9d, slice ecx) -> eax: h_texnocopy's word for texels (x, y) and (x + 1, y) of
; nc_data's W x H (R G B A from the top): slice 0 their A B, slice 1 their G R, (x, y)'s in the high
; half; word 9's other kinds of two or four slices nc_wk's.  Clobbers rdx, r10, r11.
nc_word:
  cmp dword [nc_tk], 7
  jne nc_wk
  cmp dword [nc_kind], 3                          ; kind 3: each read by nc_gtexel
  je .gen
  mov eax, r9d
  imul eax, [nc_w]
  add eax, r8d
  mov r10, [nc_data]
  mov edx, [r10 + rax*4]                          ; (x, y)
  mov r11d, [r10 + rax*4 + 4]                     ; (x + 1, y)
  cmp dword [nc_kind], 1                          ; RGB: each as RGBA first (nc_rgb)
  jne .rgba
  mov eax, edx
  call nc_rgb
  mov edx, eax
  mov eax, r11d
  call nc_rgb
  mov r11d, eax
.rgba:
  test ecx, ecx
  jnz .gr
  movzx edx, dx                                   ; B A -> A B
  rol dx, 8
  movzx r11d, r11w
  rol r11w, 8
  jmp .put
.gr:
  shr edx, 16                                     ; R G -> G R
  rol dx, 8
  shr r11d, 16
  rol r11w, 8
.put:
  mov eax, edx
  shl eax, 16
  or eax, r11d
  ret
.gen:
  call nc_gtexel
  push rax
  inc r8d
  call nc_gtexel
  dec r8d
  mov r11d, eax
  pop rdx
  jmp .rgba

; nc_gtexel(x r8d, y r9d) -> eax: texel (x, y) of h_texnocopy's kind 3 as RGBA (R in bits 31:24):
; nc_nc components, each its 32-bit value from the CP's float path (nc_gval) made 8 bits as ge.u
; makes them (nc_cv NC_8; until 2026-12-05 round(v x 255 / (2^32 - 1)), ties up, which gives the
; same on every byte, every 16-bit value and 200,000 random 32-bit ones); alpha 0xFF for three
; components (nc_rgb's).  Clobbers rdx, r10, r11.
nc_gtexel:
  push rcx
  push rdi
  push r12
  mov edi, 0xff                                   ; the texel, alpha 0xFF until a fourth field
  xor r12d, r12d                                  ; k
.c:
  mov ecx, r12d
  call nc_gval
  mov ecx, NC_8
  call nc_cv
  lea ecx, [r12*8]                                ; component k's byte: 3 - k
  neg ecx
  add ecx, 24
  cmp r12d, 3
  jne .nota
  and edi, 0xffffff00
.nota:
  shl eax, cl
  or edi, eax
  inc r12d
  cmp r12d, [nc_nc]
  jb .c
  mov eax, edi
  pop r12
  pop rdi
  pop rcx
  ret

; nc_gval(x r8d, y r9d, k ecx) -> eax: component k of texel (x, y) of h_texnocopy's kind 3 (or 2 read
; so: nc_lgen) as the CP's float path makes it (tools/re/repipe/cp.c pbfield; docs/re-cp.md "The
; float path's fields"): its field, nc_fw[k] bits from bit y nc_rbits + (x xor nc_fx) nc_bits +
; nc_fp[k], MSB first in nc_data's nc_nw words (0 past them), each word's bytes reversed first
; under nc_swap; byte j of the value by nibble j of its order word nc_fo[k]: code 1 the field's 8
; bits from 4 x nibble (4 + j) bits after its first (0 past its width), 4 and 5 nc_one's low and
; high byte, 3 zero (h_texnocopy took no others).  Clobbers rdx, r10, r11.
nc_gval:
  push rbx
  push rcx
  push rsi
  push rdi
  mov ebx, ecx
  mov eax, r9d
  imul rax, [nc_rbits]
  mov edx, r8d
  xor edx, [nc_fx]
  imul edx, [nc_bits]
  add rax, rdx
  mov edx, [nc_fp + rbx*4]
  add rax, rdx                                    ; rax = the field's first bit
  mov rsi, [nc_data]
  mov r10, rax                                    ; its word and the two after it
  shr r10, 5
  xor edx, edx
  xor r11d, r11d
  xor edi, edi
  cmp r10d, [nc_nw]
  jae .ld
  mov edx, [rsi + r10*4]
  inc r10d
  cmp r10d, [nc_nw]
  jae .ld
  mov r11d, [rsi + r10*4]
  inc r10d
  cmp r10d, [nc_nw]
  jae .ld
  mov edi, [rsi + r10*4]
.ld:
  cmp dword [nc_swap], 0
  je .ns
  bswap edx
  bswap r11d
  bswap edi
.ns:
  shl rdx, 32
  or rdx, r11
  shl rdi, 32
  mov ecx, eax
  and ecx, 31
  shld rdx, rdi, cl                               ; the 64 bits from the field's first
  mov ecx, [nc_fw + rbx*4]                        ; its width w: the bits past it cleared
  test ecx, ecx
  jnz .w
  xor edx, edx
  jmp .val
.w:
  neg ecx
  add ecx, 64
  shr rdx, cl
  shl rdx, cl
.val:
  mov r10d, [nc_fo + rbx*4]                       ; r10d: the order word
  xor eax, eax
  xor ebx, ebx                                    ; j
.byte:
  lea ecx, [rbx*4]
  FIELD r11d, r10d, cl, 15
  cmp r11d, 1
  jne .n1
  add ecx, 16                                     ; code 1: the field's 8 bits from 4 x nibble
  FIELD r11d, r10d, cl, 15                        ; (4 + j)
  lea ecx, [r11*4]
  mov r11, rdx
  shl r11, cl
  shr r11, 56
  jmp .put
.n1:
  cmp r11d, 4
  jne .n4
  movzx r11d, byte [nc_one]
  jmp .put
.n4:
  cmp r11d, 5
  jne .n5
  movzx r11d, byte [nc_one + 1]
  jmp .put
.n5:
  xor r11d, r11d
.put:
  lea ecx, [rbx*8]
  shl r11d, cl
  or eax, r11d
  inc ebx
  cmp ebx, 4
  jb .byte
  pop rdi
  pop rsi
  pop rcx
  pop rbx
  ret

; nc_rgb(eax = an RGB texel as libGL sends it: R, G, then blue and a padding byte as one 16-bit
; field, [3][05] = 0x00100808) -> eax = the RGBA texel ge.u makes of it: R, G and B as they are (the
; 16-bit field's order word 0x1111 takes its first byte, four times: the CP's float path), alpha
; 0xFF.  Until 2026-12-04 (the float path's order words) blue was the 16-bit field rounded to 8
; bits, round(v / 257), as venice JIT made it then (0x07FF -> 0x08: CONFIRMED against its ge.u on
; GLQuake's first minute, build/quake/qt1): one step more than B for most padding bytes 0xFF.  ge.u's
; alpha is whatever its register held (it varied from texel to texel); an RGB texture's alpha is 1.
nc_rgb:
  and eax, 0xffffff00
  or eax, 0xff
  ret

; nc_word16(x r8d, y r9d) -> eax: the luminance texels (x, y) and (x + 1, y) of nc_data (bytes, four
; a word from the top, a row nc_stride bytes) as I_12A_4 (re-raster.md "Texturing on"), (x, y) in
; the high half: alpha 0, the intensity round(b x 4095 / 255) (nc_cv NC_12's for every byte).
; CONFIRMED against the JIT's ge.u on GLQuake's first lightmap (128 x 128, all 125 byte values in
; it; the "X XYX" rule of thumb is one off for 28 of them).  x is even, so the two bytes are one
; word's high or low half.  Read a field at a time (nc_lgen), any 16-bit kind of word 9's: nc_t16.
; Clobbers rdx, r10, r11.
nc_word16:
  cmp dword [nc_lgen], 0
  jne .gen
  push rcx
  mov eax, r9d
  imul eax, [nc_stride]
  add eax, r8d
  mov r10, [nc_data]
  mov edx, eax
  shr edx, 2
  mov edx, [r10 + rdx*4]
  test eax, 2
  jnz .lo
  shr edx, 16
.lo:
  movzx ecx, dh                                   ; (x, y)
  movzx edx, dl                                   ; (x + 1, y)
  imul ecx, ecx, 4095
  add ecx, 127
  imul rcx, rcx, 16843010                         ; / 255: 2^32 / 255 rounded up, exact below 2^24
  shr rcx, 32
  imul edx, edx, 4095
  add edx, 127
  imul rdx, rdx, 16843010
  shr rdx, 32
  mov eax, ecx
  shl eax, 16
  or eax, edx
  pop rcx
  ret
.gen:                                             ; read a field at a time (nc_lgen): nc_t16's
  push r12
  call nc_t16
  mov r12d, eax
  inc r8d
  call nc_t16
  dec r8d
  shl r12d, 16
  or eax, r12d
  pop r12
  ret

; nc_t16(x r8d, y r9d) -> eax: texel (x, y) of h_texnocopy's 16-bit kinds read a field at a time
; (nc_lgen), as ge.u makes it of word 9's kind nc_tk from the components' values (nc_gval: the CP's
; float path), CONFIRMED 2026-12-05 by injection into the JIT's ge.u (every value of 35,000-odd
; 16-bit ones, each kind with each count of components it takes; docs/re-raster.md "Texturing on"):
;   1 I_16     the intensity's 16 bits (nc_cv NC_16)
;   2 I_12A_4  A << 12 | I: I 12 bits (NC_12), A the second component's 12 bits >> 8 (one: 0)
;   3 IA_8     A << 8 | I, each NC_IA8 (one component: A = I)
;   4 RGB_5    B << 11 | G << 5 | R: NC_R5, NC_G6, NC_B5
;   5 RGBA_4   A << 12 | B << 8 | G << 4 | R, each NC_4
; Clobbers rdx, r10, r11.
nc_t16:
  push rbx
  push rcx
  push r12
  mov r12d, [nc_tk]
  cmp r12d, 4
  jae .parts
  xor ecx, ecx
  call nc_gval
  cmp r12d, 1
  jne .n1
  mov ecx, NC_16
  call nc_cv
  jmp .out
.n1:
  mov ecx, NC_12                                  ; I_12A_4
  cmp r12d, 2
  je .first
  mov ecx, NC_IA8                                 ; IA_8
.first:
  call nc_cv
  mov ebx, eax                                    ; ebx = I
  cmp dword [nc_nc], 2
  je .two
  xor eax, eax                                    ; one component: I_12A_4's A 0, IA_8's I
  cmp r12d, 2
  je .ia
  mov eax, ebx
  jmp .ia
.two:
  mov ecx, 1                                      ; the second component: A
  call nc_gval
  mov ecx, NC_12
  cmp r12d, 2
  je .a12
  mov ecx, NC_IA8
.a12:
  call nc_cv
  cmp r12d, 2
  jne .ia
  shr eax, 8                                      ; I_12A_4: its top 4 bits
  shl eax, 12
  or eax, ebx
  jmp .out
.ia:
  cmp r12d, 2                                     ; (one component: I_12A_4's alpha 0)
  je .i12
  shl eax, 8                                      ; IA_8: A << 8 | I
.i12:
  or eax, ebx
  jmp .out
.parts:                                           ; RGB_5 and RGBA_4: each component's bits as its
  xor ebx, ebx                                    ; conversion has them, the last one's on top
  mov ecx, [nc_nc]
.part:
  dec ecx
  call nc_gval
  push rcx
  add ecx, NC_R5
  cmp r12d, 4
  je .conv
  mov ecx, NC_4
.conv:
  call nc_cv
  popcnt ecx, [r11 + r10 + 12]
  shl ebx, cl
  or ebx, eax
  pop rcx
  test ecx, ecx
  jnz .part
  mov eax, ebx
.out:
  pop r12
  pop rcx
  pop rbx
  ret

; nc_wk(x r8d, y r9d, slice ecx) -> eax: slice ecx of texels (x, y) (the high half) and (x + 1, y) of
; h_texnocopy's kinds of 12-bit components (word 9's nc_tk 6 IA_12: A, then I; 8 RGB_12: B, G, R,
; and a fourth slice ge.u leaves as texture memory had it, 0 here (GUESS: nothing reads it); 9
; RGBA_12: A, B, G, R), so the slice holds component nc_nc - 1 - slice, each NC_12 in the half's low
; 12 bits, the top 4 bits 0 (CONFIRMED 2026-12-05 by injection into the JIT's ge.u).  Clobbers rdx,
; r10, r11.
nc_wk:
  push rbx
  push rcx
  push r12
  mov eax, [nc_nc]
  dec eax
  sub eax, ecx
  jb .none                                        ; (RGB_12's fourth slice)
  mov r12d, eax                                   ; the component
  mov ecx, r12d
  call nc_gval
  mov ecx, NC_12
  call nc_cv
  mov ebx, eax
  inc r8d
  mov ecx, r12d
  call nc_gval
  dec r8d
  mov ecx, NC_12
  call nc_cv
  shl ebx, 16
  or eax, ebx
  jmp .out
.none:
  xor eax, eax
.out:
  pop r12
  pop rcx
  pop rbx
  ret

; nc_cv(eax = v, ecx = the conversion: NC_16 .. NC_B5) -> eax: a component as ge.u makes it of the
; CP's 32-bit value v (its float path's u32n, a single: f = trunc24(v) x 2^-32, which is exact), in
; single precision as ge.u's stage does it (INFERRED from 6.2's ge.u, its kinds' stages at
; 0xFFED9C50: CONFIRMED 2026-12-05 by injection, every one of 35,000-odd values in 9 kinds and the 3
; that round(v (2^n - 1) / (2^32 - 1)) misses): u = (f x scale) + magic, each rounded to nearest
; (h_texnocopy's MXCSR), and the field's bits from u's mantissa (nc_cvt: its row at r11 + r10).
; Keeps rcx; clobbers rdx, r10, r11, xmm0.
nc_cv:
  push rcx
  mov r10d, ecx
  mov edx, eax                                    ; trunc24(v): its top 24 significant bits (the CP
  bsr ecx, edx                                    ; rounds toward zero: cp.c conv)
  jz .t
  sub ecx, 23
  jbe .t
  shr edx, cl
  shl edx, cl
.t:
  cvtsi2ss xmm0, rdx                              ; exact: 24 significant bits at most
  mulss xmm0, [nc_2m32]
  shl r10d, 4
  lea r11, [nc_cvt]
  mulss xmm0, [r11 + r10]                         ; f x scale
  addss xmm0, [r11 + r10 + 4]                     ; + magic
  movd eax, xmm0
  mov ecx, [r11 + r10 + 8]
  shr eax, cl
  and eax, [r11 + r10 + 12]
  pop rcx
  ret

; p.hi FC {1, 31 fillers, the words}: after a u.lo ED, a cursor glyph, and after a u.lo EB, the
; gamma table (dg2_load).  While a u.hi 5F waits for its data (h_texnocopy: IRIX 5.3's OpenGL
; levels), its bank's FC {1}s are its: nc_more.  FC {0} (the kernel's flush before a context
; restore) and an FC {1} after none of these (more words for a suspended stream: IRIS GL's pixel
; streams, phase 3): nothing.
h_fc:
  sub rsp, 40
  cmp edx, 32
  jbe .out
  cmp dword [rcx], 1
  jne .out
  cmp dword [nc_ctot], 0                          ; a u.hi 5F's data, in the bank it came in
  je .ld
  mov rax, [bank_cur]
  cmp rax, [nc_cbank]
  jne .ld
  lea rcx, [rcx + 32*4]
  sub edx, 32
  call nc_more
  jmp .out
.ld:
  cmp dword [ld_kind], 0
  je .out
  cmp dword [ld_kind], 3                          ; a texture download's data (hgl_texmore), to
  jne .dg2                                        ; the end of its word 9's
  lea rcx, [rcx + 32*4]
  sub edx, 32
  call hgl_texmore
  test eax, eax
  jnz .out
  mov dword [ld_kind], 0
  jmp .out
.dg2:
  lea rcx, [rcx + 32*4]
  sub edx, 32
  call dg2_load
.out:
  add rsp, 40
  ret

; dg2_load(u32 *words rcx, n edx): a cursor glyph's words, halfword k (word k >> 1's bits 31:16,
; then 15:0; ld_kind 1), or the gamma table's, entry k a word (2).  Entry k goes to DG2 SRAM ld_base
; + 70 (k >> 6) + (k & 63) (venice.h STAGE_CURSOR_PATCH(id, chunk) = 0x23E + 560 id + 70 chunk + 5,
; STAGE_GAMMA_PATCH(chunk) = 19508 + 70 chunk + 5: routines of 70 words, the data at +5) by 0x41
; stores, as ge.u makes them: whole chunks of 32 words, a partial last one completed with zeros
; (xt5's 60-word and shad62's 68-word glyphs)
dg2_load:
  push rbx
  push rsi
  push rdi
  push r12
  push r13
  push r14
  sub rsp, 40
  mov rsi, rcx
  mov edi, edx
  mov r12d, [ld_base]
  xor ebx, ebx                                    ; the word
.chunk:
  cmp ebx, edi
  jae .out
  xor ecx, ecx                                    ; the chunk's words into the buffer, zeros
  lea rdx, [ld_buf]                               ; past the last
.fill:
  lea eax, [rbx + rcx]
  xor r8d, r8d
  cmp eax, edi
  jae .zero
  mov r8d, [rsi + rax*4]
.zero:
  mov [rdx + rcx*4], r8d
  inc ecx
  cmp ecx, 32
  jb .fill
  xor r13d, r13d
.put:
  lea eax, [rbx + r13]                            ; entry k: the word's (gamma) or its first
  cmp dword [ld_kind], 1                          ; halfword's, 2 word (cursor)
  jne .k
  add eax, eax
.k:
  mov ecx, eax                                    ; -> SRAM base + 70 (k >> 6) + (k & 63)
  shr ecx, 6
  imul ecx, ecx, 70
  and eax, 63
  add eax, ecx
  add eax, r12d
  mov r14d, eax
  lea rdx, [ld_buf]
  mov ecx, [rdx + r13*4]
  mov edx, r14d
  cmp dword [ld_kind], 1
  jne .word
  shr ecx, 16                                     ; (the cursor: bits 31:16, then 15:0)
  call vcs
  lea edx, [r14 + 1]
  lea rax, [ld_buf]
  mov ecx, [rax + r13*4]
  movzx ecx, cx
.word:
  call vcs
  inc r13d
  cmp r13d, 32
  jb .put
  add ebx, 32
  jmp .chunk
.out:
  add rsp, 40
  pop r14
  pop r13
  pop r12
  pop rdi
  pop rsi
  pop rbx
  ret

; u.lo E9: the DG2 runs what it was given
h_vckick:
  sub rsp, 40
  call vc_kick
  add rsp, 40
  ret

; ── drawing: the JIT renderer's draw records (docs/re-hle.md "X's 2D drawing") ──────────────────

; hle_put(draw_t *records rcx, u32 k edx): k draw records the HLE made, at the end of the draw list
; (raster.asm raster_put: vk.asm draws them in order with everything else; a GL record's texture
; found or decoded first, raster_gl_tex), or to g_hle_draw when it is set (getest -r: gfxview
; resolves the textures)
hle_put:
  mov rax, [g_hle_draw]
  test rax, rax
  jz .list
  jmp rax
.list:
  push rsi
  push rdi
  sub rsp, 40
  mov rsi, rcx
  mov edi, edx
  call raster_gl_tex                              ; (a GL record's texture, found or decoded: a
  mov rcx, rsi                                    ; decode draws what's pending first)
  mov edx, edi
  call raster_put
  add rsp, 40
  pop rdi
  pop rsi
  ret

; ── the ODMA (the GEs' transfers to host memory: docs/re-mpg.md) ────────────────────────────────

; odma_to(page ecx, offset edx, count r8d): where the next 0x60 stores go, as ge.u sets it: 0x62
; the page list, 0x61 the offset, 0x63 the count with the overrun bit (bit 23; the count's other
; bits as given).  Behind an FCG there are no page lists: page is an I/O address, and 0x61 gets it
; with the offset added.  odma_open: the same, then 0x65 0, little endian off.  odma_home(): the
; transfer ends, a count of 0 with the overrun bit; behind an FCG kmap's page first, where it then
; stays.  Keep rbx, rsi, rdi, r12-r15
odma_open:
  sub rsp, 40
  call odma_to
  M 0x65, 0
  add rsp, 40
  ret
odma_to:
  push rbx
  push rsi
  sub rsp, 40
  mov ebx, edx
  mov esi, r8d
  cmp dword [g_fcg], 0
  jne .fcg
  mov edx, ecx
  mov ecx, 0x62
  xor r8d, r8d
  call mpgw
.offset:
  M 0x61, ebx
  or esi, 0x800000
  M 0x63, esi
  add rsp, 40
  pop rsi
  pop rbx
  ret
.fcg:
  add ebx, ecx
  jmp .offset
odma_home:
  sub rsp, 40
  cmp dword [g_fcg], 0
  je .count
  M 0x61, [kl_pa]
.count:
  M 0x63, 0x800000
  add rsp, 40
  ret

; odma_words(u32 *words rcx, n edx): n 0x60 stores, the words in order.  Keeps rbx, rsi, rdi,
; r12-r15
odma_words:
  push rbx
  push rsi
  push rdi
  sub rsp, 32
  mov rsi, rcx
  mov edi, edx
  xor ebx, ebx
.w:
  cmp ebx, edi
  jae .out
  M 0x60, [rsi + rbx*4]
  inc ebx
  jmp .w
.out:
  add rsp, 32
  pop rdi
  pop rsi
  pop rbx
  ret

; ── readbacks (rdata: the selected bank's rmap pages; libgl's venice_wait_rdata waits on word 0) ──

; rdata(u32 *values rcx, n edx): an answer, as the GEs send one: between two ODMA set swaps, word
; 0 cleared and the values after it (the transfer's count: the selected bank's rmap count), then
; word 0 = 1 on its own (count 1): the reader's flag
rdata:
  push rbx
  push rsi
  push rdi
  sub rsp, 32
  mov rsi, rcx
  mov edi, edx
  mov rbx, [bank_cur]
  M 0x66, 1
  mov ecx, [rbx + bank_t.rm_pa]
  xor edx, edx
  mov r8d, [rbx + bank_t.rm_n]
  call odma_open
  M 0x60, 0
  mov rcx, rsi
  mov edx, edi
  call odma_words
  mov ecx, [rbx + bank_t.rm_pa]
  xor edx, edx
  mov r8d, 1
  call odma_to
  M 0x60, 1
  call odma_home
  M 0x66, 1
  add rsp, 32
  pop rdi
  pop rsi
  pop rbx
  ret

; u.hi 0B {0xdeadbeef}: every IRIS GL program sends it as it starts and waits for the answer.  The
; GEs answer 1 in every trace (what is asked isn't known: GUESS), with the rmap count
h_rd_one:
  sub rsp, 40
  lea rcx, [rd_one]
  mov edx, 1
  call rdata
  add rsp, 40
  ret

; u.hi 6B {0xdeadbeef}: IRIS GL's getcolor, gRGBcolor (docs/re/irisgl.md): the current colour,
; one word: the index or 0xAABBGGRR (gfx/hlegl.asm hgl_getcolor)
h_getcolor:
  sub rsp, 40
  call hgl_getcolor
  mov [rd_col], eax
  lea rcx, [rd_col]
  mov edx, 1
  call rdata
  add rsp, 40
  ret

; u.hi 2A {w, h, x, y, 0}: IRIX 6.2's libGLcore before a zoomed glCopyPixels waits for the GEs'
; answer, two words: 1, then 0 when the zoomed copy would overlap its source in a bank both drawn
; and read, else 1 (gfx/hlegl.asm hgl_cpzoom; without it ogl waited for ever in live run vl6)
h_cpzoom:
  sub rsp, 40
  call hgl_cpzoom
  mov dword [rd_cz], 1
  mov [rd_cz + 4], eax
  lea rcx, [rd_cz]
  mov edx, 2
  call rdata
  add rsp, 40
  ret

; u.hi 6F {0xdeadbeef}: IRIS GL's getvmatrix (libgl gl_getvmatrix, docs/re/irisgl.md): the
; viewing matrix, its 16 floats as the GEs answer (td_sf: 2,383 of them, each word 0 then 16
; floats after push / translate / rotate commands, the last row a translation; INFERRED from the
; stores, which the HLE's match to the floats' last bits); u.hi 6E (gl_getmatrix): the matrix
; mode's top (shad62 and shadow62, OpenGL's: 10 between them; gfx/hlegl.asm hgl_curmat, hgl_vmat)
h_getcmat:
  sub rsp, 40
  call hgl_curmat
  jmp h_getmat.send
h_getpmat:                                        ; u.hi 70, 71 (libgl's senders store one word and
  sub rsp, 40                                     ; read 16 floats)
  call hgl_pmat
  jmp h_getmat.send
h_gettmat:
  sub rsp, 40
  call hgl_tmat
  jmp h_getmat.send
; u.hi 6C {0xdeadbeef}: getgpos, 4 floats (gfx/hlegl.asm hgl_gpos); u.hi 6D: getcpos, 3 words
; (hgl_cpos)
h_getgpos:
  sub rsp, 40
  call hgl_gpos
  mov rcx, rax
  mov edx, 4
  jmp h_getmat.count
h_getcpos:
  sub rsp, 40
  call hgl_cpos
  mov rcx, rax
  mov edx, 3
  jmp h_getmat.count
; u.hi A1 {1.0}: getscrbox, 4 floats (hgl_scrbox)
h_getscrbox:
  sub rsp, 40
  call hgl_scrbox
  mov rcx, rax
  mov edx, 4
  jmp h_getmat.count
h_getmat:
  sub rsp, 40
  call hgl_vmat
.send:
  mov rcx, rax
  mov edx, 16
.count:
  call rdata
  add rsp, 40
  ret

; OpenGL's readbacks (gfx/hlegl.asm, each leaving its answer: rax = its words from word 1, edx =
; how many; HND's ANS): h_glans(words rcx, n edx, tag r8d) runs the tag's (cmd_arg) and sends the
; answer as every readback (rdata: libGLcore's venice_wait_rdata waits on word 0, reads the values
; from word 2)
h_glans:
  sub rsp, 40
  mov rax, [cmd_arg_ptr]
  call [rax + r8*8]
  mov rcx, rax
  call rdata
  add rsp, 40
  ret

; u.hi 72 {0 / 1}: IRIS GL's finish and glXSwapBuffers' flush (0) wait for nothing; glFinish's (1)
; waits for a readback (libGLcore venice_flush_pgs(1), venice_wait_rdata): the flag alone
; (hle-opengl.md "Swaps and finish": GUESS that nothing else is read)
h_finish:
  test edx, edx
  jz .out
  cmp dword [rcx], 1
  jne .out
  sub rsp, 40
  xor edx, edx
  call rdata
  add rsp, 40
.out:
  ret

; u.hi 91 {2 words}: glGetHistogramEXT's read, u.hi 93 {2 words}: glGetMinmaxEXT's: the GEs'
; tables and values, a block a GE from word 1, which libGLcore sums or takes the least and greatest
; of (gfx/hlegl.asm hgl_gethist, hgl_getmm; hle-opengl.md "EXT_histogram and EXT_minmax")
h_gethist:
  sub rsp, 40
  call hgl_gethist
  jmp h_getmm.send
h_getmm:
  sub rsp, 40
  call hgl_getmm
.send:
  cmp edx, -1
  je .zero
  mov rcx, rax
  call rdata
  add rsp, 40
  ret
.zero:
  add rsp, 40
  jmp h_glzero

; h_glzero(): what venice HLE can't answer of u.hi 91 and 93 (a read over 0x7FF words, which
; libGLcore has the kernel's DMA read, ioctl 10000; IRIS GL's): words 1 .. rm_n - 1 of the page 0
; (GUESS: the values), so neither waits forever
h_glzero:
  sub rsp, 40
  mov rax, [bank_cur]
  mov edx, [rax + bank_t.rm_n]
  test edx, edx
  jz .n
  dec edx
.n:
  mov eax, RD_WMAX                                ; (zero_words' size)
  cmp edx, eax
  cmova edx, eax
  mov rcx, [zero_words_ptr]
  call rdata
  add rsp, 40
  ret

; u.hi 87 {6 words}: glReadPixels' (and the X server's) rectangle to read; u.hi FF reads it
h_rdpix:
  mov dword [rd_pending], 1
  jmp hx_rdrect

; u.hi 80 {6 words}: IRIS GL's rectread (cp_rectread, libgl's sub_F1582E8), u.hi 87's rectangle
; {w, h, x, y, h - 1, w - 1}, its pixels 16 bits whatever PM_SIZE (gfx/hlegl.asm hgl_rdmode);
; u.hi FF reads it
h_rectrd:
  mov dword [rd_pending], 3
  jmp hx_rdrect

; u.hi 86 {8 words}: {w, h, x, y, n, 0, h - 1, w - 1}: glReadPixels' rectangle through the GEs'
; float path (gfx/hlegl.asm hgl_rdmode: what __glvenim_ReadPixels sends it for, n the channels the
; GEs fetch, libGLcore's context + 0xB51C: 4 for the luminance formats, which add R, G and B); u.hi
; FF reads it
h_rdpixf:
  mov dword [rd_pending], 2
  jmp hx_rdrect

; u.hi 81 {n, n - 1}: IRIS GL's readpixels, and u.hi 82 its readRGB (cp_readpixels, cp_readrgb): a
; row of n pixels from the character position to the right, 16 bits each or 32 (gfx/hlegl.asm
; hgl_rdmode); u.hi FF reads it.  The answer begins with a count: n, or 0 when the position is
; invalid, and the pixels follow either way.  The position moves on at once (hgl_rdspan)
h_rdpixels:
  mov eax, 4
  jmp h_rdrgb.span
h_rdrgb:
  mov eax, 5
.span:
  sub rsp, 40
  test edx, edx
  jz .out                                         ; (cut short before its n)
  mov [rd_pending], eax
  lea rdx, [rd_span]
  call hgl_rdspan
  mov [rd_count], eax
  lea rcx, [rd_span]
  mov edx, 4
  call hx_rdrect
.out:
  add rsp, 40
  ret

; u.hi FF {0xdeadbeef}: a pixel transfer goes (venCopyRect's copies, glCopyPixels, glReadPixels). A
; copy (u.hi 89) is drawn (gfx/hlex.asm hx_go).  After a read (u.hi 87, 86, 80, 81 or 82) the answer
; goes to the rdata page, as every readback (with the rmap count: 0x7ff in IRIX 5.3, 0x800 in 6.2):
; the pixels (gfx/hlex.asm hx_read, from the GPU), after u.hi 81's and 82's count (rd_answer), then
; the flag.  X's context reads with X's state
; (GetImage); a GL context's read is the one its state describes (gfx/hlegl.asm hgl_rdmode: the
; window, the bank u.hi A2's word 7 names or OpenGL's read buffer, the pixel mode), not X's (nt1,
; 2026-12-01: newtoy's lrectreads of bank 1 got X's bank 0).  (The GEs' own stores in the traces
; carry no pixels: the MPG's packer turns the reference words they send into the pixels, sys/mpg.asm
; pk_ref.  X waits for the flag: the first live run stopped there.)  While the kernel has a buffer
; open for it (p.hi 11: its DMA read) the answer goes there instead, with no flag (dma_read).
h_pixgo:
  sub rsp, 40
  mov rax, [bank_cur]                             ; a GL context's copy into texture memory
  cmp dword [rax + bank_t.xctx], 0                ; (u.hi 60: gfx/hlegl.asm hgl_tcgo)
  jne .x
  call hgl_tcgo
  test eax, eax
  jnz .out
  call hgl_cpgo                                   ; a GL context's glCopyPixels (hgl_copy)
.x:
  call hx_go
  mov edx, [rd_pending]                           ; (1 u.hi 87, 2 u.hi 86, 3 u.hi 80, 4 u.hi 81,
  test edx, edx                                   ; 5 u.hi 82)
  je .out
  mov dword [rd_pending], 0
  xor eax, eax
  cmp edx, 4
  setae al
  mov [rd_lead], eax
  xor r8d, r8d                                    ; X's context: X's own read (no mode)
  mov rax, [bank_cur]
  cmp dword [rax + bank_t.xctx], 0
  jne .rd
  lea rcx, [rd_mode]                              ; a GL context's
  call hgl_rdmode
  lea r8, [rd_mode]
.rd:
  mov rax, [bank_cur]
  cmp dword [rax + bank_t.pf_n], 0
  je .pio
  call dma_read                                   ; (r8: the mode)
  jmp .out
.pio:
  mov rcx, [rd_words_ptr]
  mov rax, [bank_cur]
  mov edx, [rax + bank_t.rm_n]
  mov eax, RD_WMAX                                ; (rd_words' size)
  cmp edx, eax
  cmova edx, eax
  call rd_answer
  mov edx, eax
  mov rcx, [rd_words_ptr]
  call rdata
.out:
  add rsp, 40
  jmp gl_own                                      ; (gl_read's: a read or a copy into texture memory)

; rd_answer(u32 *out rcx, u32 max edx, rdm_t *mode r8) -> eax = its words: hx_read's pixels, after
; the count when the read has one (rd_lead: readpixels' and readRGB's)
rd_answer:
  cmp dword [rd_lead], 0
  je hx_read
  sub rsp, 40
  mov eax, [rd_count]
  mov [rcx], eax
  add rcx, 4
  sub edx, 1
  adc edx, 0                                      ; (max - 1, 0 at least)
  call hx_read
  inc eax
  add rsp, 40
  ret

; dma_read(rdm_t *mode r8): a read while a buffer is open (u.hi FF after p.hi 11): the kernel's
; DMA read, venice_dmaread (5.3 kernel 0x8016c874): p.hi 11 {the user's buffer locked}, the
; library's u.hi 87 and u.hi FF {0xfeed} (a PIO read's is 0xdeadbeef), then p.hi 12 {PICKFEED},
; whose message's WC Save gives the words left.  ge.u's reads decide by the open buffer, not by
; that word: each read's set-up (GE_READPIXELS' sub_ffeb7c10, GE_READRGB's sub_ffeb7f00,
; GE_RECTREAD's sub_ffeb8a00; GE_PIXEND and GE_GETHISTOGRAM test it too) points the ODMA at the
; rdata page (sub_ffe979a8) only while context + 0x6b4c is 0 (h_odmaset), so the pixels go out as
; ODMA Data (0x60) into the buffer, and no flag follows (nt2f's GEs: none of the host's registers
; stored between u.hi FF and p.hi 12).  The answer as hx_read makes it, at most the count and one
; more word: past the count the MPG drops each word, the first with the overrun interrupt
; (sys/mpg.asm), so the rest would change nothing.  (newtoy's CRC pass, nt2f: 1280 x 406 rows of
; 32-bit pixels, 519,680 words, p.hi 11's count exactly, as the GEs' 519,680 packer inputs of four
; 8-bit fields; 2026-12-02.)
dma_read:
  sub rsp, 40
  mov rax, [bank_cur]
  mov edx, [rax + bank_t.pf_n]
  and edx, DMA_WMAX - 1                           ; the count (bit 23: the overrun interrupt's)
  inc edx
  mov rcx, [dma_buf_ptr]
  call rd_answer                                  ; (r8: the mode)
  mov rcx, [dma_buf_ptr]                          ; the words
  mov edx, eax
  call odma_words
  add rsp, 40
  ret

; note_unknown(tag ecx): logged once a tag, behind an FCG with its number there
note_unknown:
  mov eax, [cur_raw]
  bts [seen_unk], eax
  jc .out
  push rbx
  sub rsp, 32
  mov ebx, ecx
  inc qword [n_unknown]
  LOG "hle: a command not in the table, taken to the next tagged store: "
  cmp ebx, TAG_NONE
  je .raw
  mov ecx, ebx
  call log_tag
.raw:
  cmp dword [g_fcg], 0
  je .nl
  LOG " (fcg_cp.u's) ", HEX32 dword [cur_raw]
.nl:
  call log_nl
  add rsp, 32
  pop rbx
.out:
  ret

; log_tag(tag ecx): "u.lo 0F"
log_tag:
  push rbx
  sub rsp, 32
  mov ebx, ecx
  shr ecx, 8
  and ecx, 3
  lea rax, [s_region]
  lea rcx, [rax + rcx*4]
  mov eax, [rcx]
  mov [sbuf4], eax
  mov byte [sbuf4 + 4], ' '
  mov byte [sbuf4 + 5], 0
  lea rcx, [sbuf4]
  LOG STR rcx, HEX8 ebx
  add rsp, 32
  pop rbx
  ret

; log_char_(ecx): one character through log_str
log_char_:
  sub rsp, 40
  mov [sbuf4 + 8], cl
  mov byte [sbuf4 + 9], 0
  lea rcx, [sbuf4 + 8]
  call log_str
  add rsp, 40
  ret

; seq_line(): the command as repipe --cmdseq writes it: "n 00 tag flags words...", the tag its number
; on the pipe.  Behind an FCG the words of a command that p.hi FD puts back in progress are on FD's
; line, as in the CP's log (its handler goes on inside FD's): that line is written when that command
; is done, not here at FD
seq_line:
  cmp dword [res_on], 0
  jne .line                                       ; (the resumed command is done)
  cmp dword [cur_tag], TAG_RESUME
  jne .line
  cmp dword [g_fcg], 0
  je .line
  mov rax, [bank_cur]
  cmp dword [rax + bank_t.s_tag], 0
  je .line
  cmp dword [rax + bank_t.s_need], NEED_OVER      ; (carried out already: it has no more words)
  je .line
  ret
.line:
  push rbx
  push rsi
  push rdi
  sub rsp, 32
  mov rdi, [seq_len]
  mov rsi, [seq_buf_ptr]
  add rdi, rsi                                    ; where the line goes
  mov rax, [seq_n]                                ; n, decimal
  inc qword [seq_n]
  call put_dec
  mov dword [rdi], ' 00 '
  add rdi, 4
  cmp dword [res_on], 0
  jne .resumed
  mov eax, [cur_raw]
  mov ecx, 3
  call put_hex
  mov byte [rdi], ' '
  mov byte [rdi + 1], '-'
  cmp dword [cur_inband], 0
  je .flag
  mov byte [rdi + 1], 'i'
.flag:
  add rdi, 2
  xor ebx, ebx
.word:
  cmp ebx, [cur_have]
  jae .eol
  cmp ebx, HLE_WMAX
  jae .eol
  mov byte [rdi], ' '
  inc rdi
  mov rax, [buf_ptr]
  mov eax, [rax + rbx*4]
  mov ecx, 8
  call put_hex
  inc ebx
  mov rax, [seq_buf_ptr]
  lea rax, [rax + SEQ_BUF]
  cmp rdi, rax
  jb .word
  sub rdi, rsi                                    ; full mid-line: written out, the line goes on
  mov [seq_len], rdi
  call seq_flush
  mov rdi, [seq_buf_ptr]
  jmp .word
.resumed:                                         ; "381 - PC RESTART", then its words since
  mov dword [res_on], 0
  mov dword [rdi], '381 '
  mov word [rdi + 4], '- '
  add rdi, 6
  mov eax, [res_w]
  mov ecx, 8
  call put_hex
  mov byte [rdi], ' '
  inc rdi
  mov eax, [res_w + 4]
  mov ecx, 8
  call put_hex
  mov ebx, [res_at]
  jmp .word
.eol:
  mov byte [rdi], 10
  inc rdi
  sub rdi, rsi
  mov [seq_len], rdi
  cmp rdi, SEQ_BUF
  jb .out
  call seq_flush
.out:
  add rsp, 32
  pop rdi
  pop rsi
  pop rbx
  ret

; put_dec(rax) at rdi (advanced)
put_dec:
  lea r8, [sbuf4 + 40]
  mov r9, r8
  mov ecx, 10
.d:
  xor edx, edx
  div rcx
  add dl, '0'
  dec r8
  mov [r8], dl
  test rax, rax
  jnz .d
.copy:
  mov al, [r8]
  mov [rdi], al
  inc rdi
  inc r8
  cmp r8, r9
  jb .copy
  ret

; put_hex(eax, digits ecx) at rdi (advanced), lower case as repipe's %08x
put_hex:
  mov r8d, ecx
  lea rdx, [rdi + rcx]
.h:
  mov r9d, eax
  and r9d, 15
  add r9d, '0'
  cmp r9d, '9'
  jbe .dig
  add r9d, 'a' - '9' - 1
.dig:
  dec rdx
  mov [rdx], r9b
  shr eax, 4
  dec r8d
  jnz .h
  add rdi, rcx
  ret

; seq_store(reg ecx, value edx, high r8d): an MPG-side store, "> rr vvvvvvvv h", after the line of
; the command that made it (tools/re/hlempg.py reads them)
seq_store:
  push rbx
  push rsi
  push rdi
  push r12
  sub rsp, 40
  mov ebx, ecx
  mov r12d, edx
  mov esi, r8d
  mov rax, [seq_buf_ptr]
  mov rdi, [seq_len]
  add rdi, rax
  mov word [rdi], '> '
  add rdi, 2
  mov eax, ebx
  mov ecx, 2
  call put_hex
  mov byte [rdi], ' '
  inc rdi
  mov eax, r12d
  mov ecx, 8
  call put_hex
  mov byte [rdi], ' '
  mov eax, esi
  add eax, '0'
  mov [rdi + 1], al
  mov byte [rdi + 2], 10
  add rdi, 3
  mov rax, [seq_buf_ptr]
  sub rdi, rax
  mov [seq_len], rdi
  cmp rdi, SEQ_BUF
  jb .out
  call seq_flush
.out:
  add rsp, 40
  pop r12
  pop rdi
  pop rsi
  pop rbx
  ret

; seq_flush(): seq_buf to the file
seq_flush:
  sub rsp, 40
  mov rcx, [g_hle_seq]
  mov rdx, [seq_buf_ptr]
  mov r8, [seq_len]
  call os_write
  mov qword [seq_len], 0
  add rsp, 40
  ret

; none_report(): what the HLE decoded and has no routine for (n_none), a line a tag in tag order,
; with the first one's first word and whether that varied: "hle: decoded, not carried out: u.hi
; 5A x 1234, word 0 00000002 (varies)" (hle_finish; the sweep of 2026-11-29)
none_report:
  push rbx
  push rsi
  sub rsp, 40
  xor ebx, ebx
.tag:
  mov rax, [n_none_ptr]
  mov rsi, [rax + rbx*8]
  test rsi, rsi
  jz .next
  LOG "hle: decoded, not carried out: "
  mov ecx, ebx
  call log_tag
  mov rax, [none_w0_ptr]
  mov ecx, [rax + rbx*4]
  LOG " x ", DEC rsi, ", word 0 ", HEX32 ecx
  lea rax, [none_var]
  bt [rax], ebx
  jnc .one
  LOG " (varies)"
.one:
  call log_nl
.next:
  inc ebx
  cmp ebx, 1024
  jb .tag
  add rsp, 40
  pop rsi
  pop rbx
  ret

; void hle_finish(): at exit: the counts logged, GETEST_HLESEQ's last lines written
hle_finish:
  sub rsp, 40
  cmp dword [g_hle], 0
  je .out
  cmp dword [cur_tag], 0
  je .counts
  xor ecx, ecx                                    ; (the last command, if it waits for a tag:
  call cmd_end                                    ; as if a user command came)
.counts:
  LOG "hle: commands decoded ", DEC qword [n_cmds], ", in-band ", DEC qword [n_inband], \
      ", unknown tags ", DEC qword [n_unknown], ", cut short ", DEC qword [n_short], \
      ", activations ", DEC dword [ctx_n], ", commands a context switch interrupted ", \
      DEC qword [n_susp], NL
  call none_report
  cmp qword [g_hle_seq], 0
  je .out
  cmp qword [seq_len], 0
  je .out
  call seq_flush
.out:
  add rsp, 40
  ret

PIPE_STATE_FITS PS_HLE
