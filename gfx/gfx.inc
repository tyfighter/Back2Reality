;
; gfx.inc - the RealityEngine graphics: shared structures and module interfaces
;
; ════════════════════════════════════════════════════════════════════════════════════════════════
;  The emulator's RealityEngine is not a model of the hardware's units.  The guest's own CP and
;  GE microcode is translated to host code (gfx/cp.asm, gfx/i860jit.asm), the GE's output stores
;  (the raster or "Triangle Bus" stream) become a draw list (gfx/raster.asm), and the draw list
;  is drawn with Vulkan (gfx/vk.asm).  The semantics of every piece are the C reference model's
;  (tools/re/repipe: build/repipe.exe, build/rerast.exe), also the oracle each is checked against.
;
;  Modules (Win64 ABI):
;    gfx/pipe.inc, pipes.asm   pipe_t, a pipe's state, which the modules reach by rbp
;    gfx/pipe.asm     the MPG's FIFO -> the CP; the GEs' output stores -> raster / MPG side
;    gfx/cp.asm       the CP: its microcode translated, packets dealt to the GEs
;    gfx/i860jit.asm  the GEs: i860XP code translated
;    gfx/gework.asm   the GEs on threads of their own
;    gfx/gef.asm      the GEF output conversion: GE stores -> 48-bit Triangle Bus words
;    gfx/hle.asm, hlex.asm, hlegl.asm   venice HLE: the FIFO's commands, without the microcode
;    gfx/raster.asm   Triangle Bus words -> draw list; the DG2's VC bus registers
;    gfx/vof.asm      the configuration: the RM count, the video format
;    gfx/screen.asm   the windows, on a thread of their own: where the pipes' displays are, the
;                     mouse and keyboard
;    gfx/vk.asm       Vulkan: the device, the frame buffer, drawing the list, presenting
;    gfx/vkthread.asm Vulkan on a thread of its own
;    gfx/capture.asm  a capture: the raster stage's state, then its words
;    gfx/pstat.asm    the pipe's counters and timeline
;    gfx/geaot_none.asm  what stands in for a profiling image of the GE code
;    gfx/gfxview.asm, gfx/test/getest.asm   the check tools (docs/tools.md)
; ════════════════════════════════════════════════════════════════════════════════════════════════
;

%ifndef GFX_INC
%define GFX_INC 1

%include "x86.inc"                                ; (sys/: FIELD)
%include "pipe.inc"                               ; (a pipe's state, through rbp)

; The layouts the assembly and the shaders share, named once: the frame buffer image's bands, the
; bins buffer, the draw list's records (their words, draw_t, venice HLE's GL blocks) and tcopy.comp's
; header.  gfx/layout.py's table writes it, with the shaders' layout.glsl (build.ps1: build/gfx).
%include "layout.inc"

; ── the frame buffer ────────────────────────────────────────────────────────────────────────────
; The frame buffer image's size is g_recfg's w x h (below): 1280 x 1024 (FB_W x FB_H), or a larger
; video format's.  Raster coordinates: y = 0 is the bottom row.
; (The bands, FB_BANDS of them, each w columns: layout.inc, BAND_C0 .. BAND_PW)
PX_WORDS                equ 16                  ; words a pixel the image holds: a small pixel's 16
                                                ; (256 bits); a fill program's words past them
                                                ; write nothing (raster.asm imp_size)
; The configuration (2026-12-08; docs/re-raster.md "Tiles, pixel sizes and the RM count"): what the
; RM count and the video format make of the frame buffer, read where the code needs the frame
; buffer's size, the x interleave, a fill's blocks or the tiles (raster.asm, venice HLE, vof.asm,
; vk.asm, capture.asm, gfxview, sys/mpg.asm's XMAPs).  Its one instance, g_recfg (gfx/vof.asm),
; holds one RM4's at 1280 x 1024 until recfg_rms sets 2 or 4 (2026-12-09: B2R and gfxview --rms,
; getest GETEST_RMS) and vof_set a format larger than that (2026-12-09: --vof, GETEST_VOF), both
; before anything reads it.  While the machine runs, only the format can change (2026-12-27: vk.asm
; disp_format, with everything drawn and the GPU idle).  FB_W and FB_H are the least size, FB_XW and
; FB_XH the most, which sizes the arrays that hold a row.  Data that starts as the screen is assembled
; from the one-RM configuration's values below, RM1_W and the rest, and set again with the size:
; raster.asm's scissor in rword by raster_screen (vof_set), hlex.asm's scr_w and scr_h by hx_init and
; hx_sized.
struc recfg
  .rms:      resd 1                             ; RM4 boards: 1, 2 or 4
  .w:        resd 1                             ; the frame buffer's pixels across and up (whole
  .h:        resd 1                             ; tiles of the image, TILE; vk.asm spec_set gives
                                                ; the shaders the two)
  .xmax:     resd 1                             ; w - 1 and h - 1: its last column and row
  .ymax:     resd 1
  .rowm:     resd 1                             ; the row bits of what wraps in y, a host read's
                                                ; rows (hlex.asm hx_read) and XY_X's (raster.asm
                                                ; .xyx): 1023, and 2047 with more rows than 1024
                                                ; (GUESS; docs/re-raster.md "The readback path")
  .grp:      resd 1                             ; the x interleave's group (docs/re-raster.md
                                                ; "Coordinates"): 10 pixels, 5 fragment generators
                                                ; of 2 columns (raster.asm raster_unx), for every
                                                ; RM count (vof.asm recfg_rms)
  .blk:      resd 1                             ; a fill's block (the IMP address's, raster.asm
                                                ; blk_span): a tile's width (vof.asm recfg_rms)
  .tile:     resd 1                             ; a tile's pixels across, 8 rows high: 80 an RM
                                                ; (venice.h; vof.asm vof_tiles)
  .rmt:      resd 1                             ; the RM boards' type, every one of a pipe's
                                                ; the same: 4 an RM4, 5 an RM5 (RealityEngine2's,
                                                ; 4 times the texture memory): gfxinit reads it
                                                ; by JTAG (sys/mpg.asm .jt_rm; vof.asm recfg_rmt)
  .tbank:    resd 1                             ; a texture memory bank's 32-bit words: TEXM_BANK4
  .twords:   resd 1                             ; or TEXM_BANK5; twords both banks' (raster.asm
                                                ; g_texw holds the most: TEXM_WMAX)
endstruc
RM1_W                   equ FB_W                ; the one-RM configuration (g_recfg's values)
RM1_H                   equ FB_H
RM1_ROWM                equ 1023
RM1_GRP                 equ 10
RM1_BLK                 equ 80
RM1_TILE                equ 80
; Texture memory (2026-12-12; docs/re-raster.md "Texture memory and the RM type"): two banks, 0x3010's
; bit 20, each addressed by a 20-bit offset in units of 2 words (ge.u masks 20 bits).  A bank holds
; venice.h's tex_memory_size 16-bit words, "RM4: 1024*1024; RM5: 2048*2048" (CONFIRMED; gfxinit sets
; 0x100000 or 0x400000 by the type it reads): 2^19 32-bit words on an RM4, 4 MB the two banks, and
; 2^21 on an RM5, 16 MB.  The RM count doesn't change it (SGI gives one size, 4 or 16 MB, for every
; count).
TEXM_BANK4              equ 1 << 19
TEXM_BANK5              equ 1 << 21
TEXM_WMAX               equ 2 * TEXM_BANK5      ; the words kept, the most: an RM5's (layout.py
                                                ; TEXM_WORDS, the GPU's copy, the same)
; the scissor's reset, the screen: 0x45 = y 0 .. 1023, 0x4D = x 0 .. 1279 interleaved, x' 0x7F9
; (1279's group 127, fragment generator 4 and column 1: docs/re-raster.md "Coordinates")
RM1_SC45                equ RM1_H - 1
RM1_XG                  equ (RM1_W - 1) / RM1_GRP
RM1_XF                  equ ((RM1_W - 1) % RM1_GRP) >> 1
RM1_XC                  equ (RM1_W - 1) & 1
RM1_SC4D                equ (RM1_XG << 4 | RM1_XF << 1 | RM1_XC) << 12
%if RM1_SC45 != 0x3ff || RM1_SC4D != 0x7f9000
%error "gfx.inc: the one-RM scissor's reset moved"
%endif
; The plane words 0-3 (2026-12-06; docs/re-raster.md "Overlay, underlay and popup planes", raster.c
; pw_get), shared by both colour buffers: word 0 is the popup planes (15:14), X's opaque-normal bits
; (13:10), the window ID (7:3) and the overlay display ID (2:0), kept in the sixth band's B as they
; are, and the overlay flags (9:8: bank 1, bank 0), made from word 3 (a bank's value != 0); word 1
; the clip ID (7:2), the depth band's A (bits 5:0); word 2 the underlay (15:8), the overlay's and
; underlay's clip IDs (7:4, 3:1) and the underlay enable (0), the sixth band's G; word 3 the
; overlay's bank 0 (15:8) and bank 1 (7:0), the sixth band's R.
; A colour buffer's pixel (bands 0 and 1): R, G, B (12 bits each; a colour index the index in R)
; and A: bit 0 a colour index, bits 15:4 the alpha planes (12 bits, docs/re-raster.md "Destination
; alpha"; the window ID and the popup planes were kept in A's bits 12:8 and 5:4 until 2026-12-06).

; ── the draw list (raster.asm builds it, vk.asm draws it, in order) ─────────────────────────────
; Entries are 28 u32s (std430 uint array in the shaders, gfx/shaders/raster.comp):
;   [0] type  [1] x0  [2] y0  [3] x1  [4] y1  [5] r  [6] g  [7] b  (12-bit colour, 0..4095)
;   [8..16] by type (below)  [17] a (below)
;   [18] wid: bit 10: draw only on pixels whose
;   clip ID is bits 29:24 (0x8000's, when bit 0 of it says the window is obscured: raster.c
;   clip_fail); not a Snap, which only reads; bit 11 (Tri, Edge and Image records, and venice
;   HLE's X Fills: gfx/hlex.asm lop_now): a logic op, GL's 4-bit code in bits 15:12 (raster.asm
;   lop_bits, raster.c logic_op), over one written buffer's stored pixel ([19]), each 12-bit channel or
;   a colour index's index, before the colour mask (raster.comp put); bit 16 (raster.asm pmode,
;   every record made in a multisample layout; venice HLE's in a multisampled context, hlegl.asm
;   clipt): put tags the pixel, its samples then its draw bank's colour (below, DRAW_MSFILL; gl.frag
;   tags a pixel it writes single-sampled).  (Bits 8 and 9 set the
;   window and clip IDs and a = 3 cleared the popup planes until 2026-12-06: X's fills of them, now
;   plane words, Fill [8] bit 6.)
;   [19] buf: the colour buffers written, 0 (pixel words 4-6), 1 (words 7-9) or 2 = both; 3 = none (a
;   triangle with no colour buffer enabled: only its depth and stencil tests write).  Blending and the
;   logic op take one stored pixel for all that is written, as ge.u's programs do (docs/re-raster.md "The
;   draws' buffers"): buffer 1's with [19] = 1, else 0's, or with bit 2 set (4, 5, 6) the other's.  The
;   colour mask keeps each buffer's own bits (raster.comp put)
; Fill: every pixel of [x0, x1] x [y0, y1] (inclusive) gets the colour; and [8] != 0 writes the
; depth from [9] (bit 0: its bits 31:8, bit 2: bits 7:0; pixel words d / d + 1), bit 1 without the
; colour (a Z clear), bit 3 the stencil (word d + 2): [10] = value | mask << 8, the bits under the
; mask set to the value's; bit 4 the accumulation buffer, set to the colour (AC_CLEAR: raster.c
; fill, R.facc); bit 5 set to [11..13] (R, G, B: a 24-bit one, or a 12-bit one in a multisample
; layout: raster.asm td_fill, with bit 1).  [25..26] a colour mask as a Tri's (RGB: the stored bits
; kept where a channel's mask is clear; a colour index's where R's is, since 2026-12-05; 0, none):
; glClear under glColorMask, glIndexMask, IRIS GL's wmpack and writemask, venice HLE's and the GEs'
; masked writes (raster.asm td_fill, docs/re-raster.md "Masked writes").  Bit 6, the plane words 0-3
; (above; raster.c fill, plane_fill): [20 + w] = M | V << 16 for word w, written (word & ~M) | (V &
; M), none where M = 0; with bit 1, nothing else (X's window-ID, clip-ID and overlay fills, ge.u's
; overlay and underlay clears, venice HLE's u.lo E6: gfx/hlex.asm).  Fill [17] = the pixels' A: bit
; 0 clear = 12-bit RGB, its alpha in bits 15:4 (raster.asm fill_alpha: the packing's), 1 = colour
; index (r = the index, through the DG2's colormap when shown: present.comp; the stored alpha kept),
; 2 | k << 4 = a plane draw (raster.asm pmode, raster.c plane_kind): r's low bits into the planes k
; names, the colour kept: k = 0 the popup planes (2 bits), 1 the overlay's bank 0 (8 bits, word 3's
; high byte), 2 its bank 1 (word 3's low byte), 3 the underlay (word 2's high byte); with bit 6 only
; the bits of the mask in bits 15:8 (the popup planes' its bits 1:0; without it every bit: venice
; HLE's popup draws, 2); glyphs, Tris and Images' indexes ([4]) use it the same way (a Tri's and an
; Edge's RGB alpha comes from the A plane, an Edge's flat one in [17]: raster.asm flat_alpha).  An
; RGB write writes the alpha planes as a fourth channel through the logic op and A's lane of the
; colour mask ([26] bits 27:16).  Snap: [x0, x1] x [y0, y1] of the frame buffer, of buffer [19]
; (raster.comp get), into the copy buffer (a readback, 0x4194 = 0xC: the pixels as they are now, for
; the references the copy then writes).  [17]: 0 the pixel as get() has it, with the popup planes in
; A's bits 3:2 (which a plane draw's copy of a pixel takes); 2 | k << 4, a plane draw's state (as
; Fill's [17]): the value of the planes k names in R, as an index, A = 3 (bit 1: a plane value,
; which a plane draw's copy takes); 4, X's ReadDisplay of pixel word 0 or 2 (raster.asm snap_note):
; the plane words 0-3 in R, G, B, A (raster.asm raster_snap_pixel); 5, its other words: the pixel, A
; = bit 0 an index | the window ID << 8; 6, a depth or stencil read's (raster.asm raster_read_kind):
; the depth band's pixel as it is, the depth's bits 15:0 in R and 31:16 in G, the stencil in B, the
; clip ID in A (raster.asm raster_read_entry).  Image: a run of an XY_Image span's pixels
; (raster.asm image_pixel; docs/re-renderer.md "How a list is drawn"): [1] x0, [2] y, [3] x1 (the
; last pixel's x), [7] n = x1 - x0 + 1; [5] the kind: 0 values (R, G, B = the word's 12-bit fields
; 0, 1, 2), 1 colour indices (R = field 0, a 12-bit index, A = [4]: 1, or 2 = the popup planes), 2
; references (the copy buffer's pixel at (field 2, field 1), what a Snap kept: field 3 = 0xFFE; its
; colour and alpha, or with [4]'s low bits 2 | k << 4, a plane draw's: the reference's plane value,
; A bit 1's R or else its popup planes, into the planes k names, as a Fill's [17]), 3 stencil
; indexes (glDrawPixels(GL_STENCIL_INDEX): field 0's bits 7:0 into the pixel's stencil where [4]'s
; bits 7:0, the write mask, are set; no colour: raster.c's XY_Image under 0x8005 bit 15), 4 a copy
; onto itself (raster.asm inplace: each pixel colour buffer [21]'s own, its colour and alpha, at the
; same place, or with [21] = 2 the copy buffer's; no data entries, [20] the rectangle's rows); [20]
; the rows each pixel fills from y (the vertical zoom, register 0x0F: raster.c; signed, downwards
; when negative, 0 = 1, at most 1024 either way); [19] buf.  Values and references go through the
; image engines' part of the fragment stage (raster.c img_put; docs/re-raster.md "Images' fragment
; operations"): [11] / [12] the stencil test as a Tri's (no depth test), [22..24] blending as a
; Tri's (RGBA; the source alpha a value's field 3, a reference's its stored alpha, written as the
; alpha: docs/re-raster.md "Destination alpha"), [18]'s logic op and [25..26] the colour mask as a
; Tri's (an index's too).  [6] is raster.asm's count of the state (img_gen), which the shaders don't
; read.  Then ceil(n / 13) data entries (type 0; none for kind 4): pixel i is entry 1 + i / 13's
; words 1 + 2 j, 2 + 2 j, j = i mod 13, the Load Data word as it came (bits 31:0, 47:32).  A
; reference record is a Copy for vk.asm's batches. venice HLE makes those words as the GEs send
; them, GL's images (gfx/hlegl.asm img_row, cp_refs) and X's (gfx/hlex.asm hx_image, hx_go) alike:
; IMG_ABGR lo, hi, v, tmp a 32-bit 0xAABBGGRR value v, each channel << 4 (lo = R << 4 | G << 16 | B
; << 28, hi = B >> 4 | A << 8; v and tmp clobbered); IMG_IDX lo, hi, v an index, v's low 12 bits in
; every field (v clobbered); IMG_REFW lo, hi, x, ysh, planes a reference to the Snap's pixel at
; column x (its 12 bits, kept) and row ysh (its 12 bits << 12, kept): field 2 x, field 1 y, field 3
; 0xFFE, field 0 the x but 0 for a plane draw's planes (planes' bits 3:0 2: the GEs send none; GUESS
; that the raster doesn't read it).  Each a register pair lo, hi (hi's bits 15:0)
%macro IMG_ABGR 4.nolist
  mov %1, %3
  and %1, 0xff
  shl %1, 4
  mov %2, %3
  shr %2, 8
  and %2, 0xff
  shl %2, 16
  or %1, %2
  mov %2, %3
  shr %2, 16
  and %2, 0xff
  mov %4, %2
  shl %4, 28
  or %1, %4
  shr %2, 4
  shr %3, 24
  shl %3, 8
  or %2, %3
%endmacro
%macro IMG_IDX 3.nolist
  and %3, 0xfff
  mov %1, %3
  shl %1, 12
  or %1, %3
  mov %2, %3
  shl %2, 24
  or %1, %2
  mov %2, %3
  shr %2, 8
  shl %3, 4
  or %2, %3
%endmacro
%macro IMG_REFW 5.nolist
  mov %1, %5
  and %1, 15
  cmp %1, 2
  mov %1, %3
  jne %%f0
  xor %1, %1
%%f0:
  or %1, %4
  mov %2, %3
  shl %2, 24
  or %1, %2
  mov %2, %3
  shr %2, 8
  or %2, 0xffe0
%endmacro
; (The types and every record's word names: layout.inc, DRAW_FILL .. DRAW_MSST, DR_*, FILL_*,
; SNAP_*, IMG_*, IMAGE_*, TRI_*, EDGE_*, the tables', MSST_*, MSF_*, GL_*.)  GL: venice HLE's GL
; draw (gfx/hlegl.asm), drawn by the graphics pipeline (gl.vert / gl.frag; vk.asm gl_run), never in
; a compute batch.  The header, then its data in the entries after it, all 28 words of each: [1] its
; entries in all (the header too); [2] the vertices, [3] what they are drawn as (GL_KIND; gl.vert
; makes two triangles of a line and of a point, but for kind 2): plain ones: 0 triangles, 9 lines,
; the RE's band, 2 points, the device's own; smooth ones (docs/re-raster.md "Antialiasing"): 7
; triangles (polysmooth, POLYGON_SMOOTH), grown by gl.vert (smooth_tri), gl.frag drawing a pixel
; where any of the RE's 64 samples is inside, its alpha times their count / 64; 5 lines (linesmooth,
; LINE_SMOOTH), a rectangle, and 6 points (pntsmooth, POINT_SMOOTH), a square, their coverage
; gl.frag's (the smooth block, [7] bit 13); multisampled ones ([7] bit 29, the multisample block): 0
; triangles, 11 lines, the RE's true rectangle, 12 points, its square, gl.frag drawing the samples
; inside them; GL_K_POLY (16) + a line's or a point's kind: polygon mode LINE or POINT (IRIS GL's
; polymode, HOLLOW's edges too): triangles, drawn as the lines along their edges or the points at
; their corners, as the planes leave them (gl.vert cut, docs/re-hle.md "Polygon modes"), culled as
; triangles; [4] a vertex's words (8 to 64); [5] the first vertex's word and [6] the matrix's (16
; floats, column-major: clip = M v, GL's clip z), both counted from the record's first word; [7]
; flags: bit 0 RGB (else colour index), bit 1 the RE's 1/16-pixel vertex grid, bit 2 a plane draw
; (PUPDRAW, OVERDRAW, UNDERDRAW: the index into the planes bits 18:17 name, as a Tri's a = 2 | k <<
; 4: 0 the popup planes, 1 the overlay's bank 0, 2 its bank 1, 3 the underlay, under the mask in
; bits 26:19; gl.frag, raster.comp plane_put; until 2026-12-06 the popup planes alone, no mask),
; bits 3 / 4 cull back / front faces, bit 5 lit (the lighting block, gl.vert: its first word [25],
; its lights [26]), bit 6 two-sided lighting, bit 7 textured, bit 8 patterned, bit 9 stencilled or
; colour-masked (the texture block, the pattern block, then the fragment block, from [27]: below;
; bit 27 the sharpen and detail block between the texture and pattern blocks), bit 10 with bit 1
; OpenGL's vertex grid, else IRIS GL's (the middle of a 1/16-pixel cell; they differ in what is near
; a line: gl.vert snap, docs/re/hle-opengl.md), bit 15 (without bit 1) IRIS GL's subpixel(FALSE):
; each vertex at its pixel's centre, a line's ends nudged out so both end pixels draw (the GEs'
; edges: docs/re-raster.md "Line stipple"), bit 16 lighting places (GL_F_LPOS: 4 words a vertex
; after the vertices, the object coordinates gl.vert lights it at; with bit 5 a flat-shaded vertex's
; are its provoking vertex's, as the GEs light a flat primitive once, there: docs/re/hle-opengl.md
; "Flat shading under lighting"), bit 29 multisampled (GL_F_MS: the multisample block, below), bit
; 30 round points (GL_F_RPT: the round point block, below), bit 31 fast spheres (GL_F_SPH, below);
; [8..11] the scissor x0, y0, x1, y1 (inclusive, raster pixels); [12..15] the viewport x, y, w, h
; (floats, raster pixels, y up from the bottom row: x and y aren't clipped to it); [16] the depth
; test: bit 0 on, bits 3:1 the compare, bit 4 the write; and the alpha test: bit 5 on, bits 8:6 the
; compare (AF_*, the depth's order: alpha against ref), bits 19:12 the ref (0..255, against the
; alpha at 8 bits); [17] the line width or point size (a float; a point of kind 2 is drawn from 1 to
; 64); [18] wid (bit 10: the clip-ID test, as the others'); [19] buf (3 none: the depth alone); [20]
; / [21] the depth's scale and offset (floats: depth = floor(z_ndc [20] + [21])); [22..24] blending,
; as a Tri's.  A vertex: x, y, z, w, then R, G, B, A in 0..1 (or the colour index in R); lit or
; textured (its words read only then, the stride 16 or more) the normal (3 words, 1 unused), then
; the texture coordinate in level 0's texels (u, v; 2 unused).  The texture block (GL_TB_WORDS): [0]
; the texture's type (the raster's 0x7200: 3 IA_8, 4 I_12A_4, 5 RGB_5, 6 RGBA_4, 9 RGBA_8, 0x400 a
; shadow texture, 0x500 a bicubic one; bits 5:4, the lookup table's mode, cleared: [20] has them),
; [1..3] the raster's 0x1005, 0x300B, 0x3010 and [4..16] 0x1011-0x101D, as u.lo 6D gives them
; (docs/re/hle-irisgl.md "u.lo 6D"); [17..19] the decoded texture: its place at TEXR, the filter
; word (a Tri's [16] but bits 31:16: sharpen or detail in bits 4:3 drawn from the sharpen and detail
; block, docs/re-raster.md "Sharpen and detail") and its size and clamps as a Tri's [12] low half
; (log2 W | log2 H << 4 | 0x100 | s clamps << 9 | t clamps << 10; 0: none, drawn untextured), which
; raster.asm raster_gl_tex writes as the record enters the draw list; [20] the environment (bits 1:0
; a Tri's: 0 modulate, 1 blend, 2 decal of an RGB texture, 3 decal; bit 2 no alpha, u.lo 6D's word
; 29 = 1, the raster's 0x418F: the fragment's alpha not multiplied by the texel's, a decal still
; mixing by the texel's: docs/re-raster.md "A texture without alpha"; a Tri's 0x800 has the JIT's
; older reading, the texels' alpha 1; bits 4:3 the lookup table's mode and 6:5 the format's kind, a
; Tri's [21] bits 13:12 and 15:14, with [7] bit 28; bits 10:7 the component select's code, a Tri's
; [20] bits 15:12; bit 11 a shadow texture's LEQUAL, 0x2001 bit 0, a Tri's [16] bit 15: hlegl.asm
; tex_block), [21] / [22] its colour (a Tri's [20] / [21]); [23] / [24] / [25] the raster's 0x1008 /
; 0x1009 / 0x100A, u.lo 6D's words 8 / 9 / 10 (set: s / t / r clamp to the edge; r a 3D texture's,
; type 0x200 | the format).  The sharpen and detail block (GL_XB_WORDS; [7] bit 27, with bit 7,
; right after the texture block, 0x300B's magnification sharpen or detail, or a bicubic texture,
; type 0x100 | the format: hlegl.asm xmag_block): [0..63] the raster's 0x2080-0x20BF as u.hi 66 / 67
; last sent them, sharpen's table then detail's, a bicubic texture's all 64 (a Tri's DRAW_TEXF),
; [64] 0x101E (the detail texture's place, or a bicubic texture's odd columns', in the bank opposite
; level 0's), [65] the decoded detail texture's place at TEXR (raster_gl_tex: raster.asm tex_xfind;
; 0 none, its bits cleared from the filter word).  The lookup table block (GL_TL_WORDS; [7] bit 28,
; with bit 7, after the sharpen and detail block or where it would be, the type's bits 5:4 set:
; hlegl.asm tlut_block): the raster's 0x2100-0x21FF as u.hi 63 last sent them (docs/re-raster.md
; "Texture lookup tables").  The pattern block (GL_PB_WORDS, triangles only): rows 0-31, pixel (x,
; y) drawn when bit 31 - (x & 31) of row y & 31 is set (IRIS GL's setpattern, anchored to the screen
; as a Tri's flag 8).  The fragment block (GL_FB_WORDS; [7] bit 9, after the pattern block or where
; it would be), the stencil and the colour mask in a Tri's encodings (raster.comp tests, masked):
; [0] the stencil test, bit 5 on, bits 10:8 the compare, 13:11 / 16:14 / 19:17 the fail / zfail /
; zpass ops (0 keep, 1 zero, 2 replace, 3 incr, 4 decr, 5 invert), 27:20 the write mask; [1] bits
; 23:16 the ref, 31:24 the mask ((ref & mask) compare (stencil & mask)); [2] / [3] the colour mask
; as a Tri's [25] / [26] (0 in [2]: none; a pixel keeps the stored bits where its channel's mask is
; clear); [4] displacepolygon's factor s (a float, triangles: the depth moved by s (its largest
; slope a pixel + 1)); [5] / [6] OpenGL's polygon offset (IRIX 6.2's glPolygonOffsetEXT and 6.5's
; glPolygonOffset, u.hi 2B, with its enable on: hlegl.asm pof_on), floats: the depth moved by [5] x
; its largest slope a pixel + [6] steps (the GEs', docs/re/hle-opengl.md "Polygon offset"), the
; slope a triangle's own, and for polygon mode LINE's and POINT's lines and points their polygon's
; (gl.vert pm_offset).  The fog block (GL_GB_WORDS; [7] bit 11, RGB and OpenGL's colour index, last:
; after the fragment block or where it would be): [0] the mode (1 linear, 2 exp, 3 exp2), [1] the
; density, [2] / [3] the start and end (floats), [4..6] the fog colour (R, G, B in 0..1), [7]
; OpenGL's fog index (a float: gl.vert's colour-index fog), [8..11] the modelview's z row (eye z =
; row . v: gl.vert), [12..15] the projection's words 10, 11, 14 and 15 (column-major: clip z = [12]
; ze + [14], clip w = [13] ze + [15]; all 0 in IRIS GL's single matrix mode).  gl.frag takes the
; GEs' table: entry i = round(255 f(d)) for the eye distance d at window depth (i << 23) - 2^31
; through the projection, the pixel's f between entries (z + 2^31) >> 23 and the next by its depth's
; low bits, C = (C f + Cfog (255 - f)) / 255 rounded (docs/re-raster.md "Fog"); with no projection,
; the colour toward the fog's by f of |eye z|.  The clip-plane block (GL_CB_WORDS; [7] bit 12, last:
; after the fog block or where it would be): [0] the planes on (bits 5:0), [1 + 4 i] plane i in the
; record's object space (a, b, c, d: gl.vert's distance a x + b y + c z + d w, 0 or more on the side
; kept: gl.frag keeps a triangle's pixels or samples by it, clip_mask, gl.vert cuts lines, points
; and polygon modes' triangles, cut).  A textured record whose texture is a shadow texture (its
; block's [0] 0x400) has a vertex's texture words (u, v, r, q) homogeneous, r in 24.8 depth units,
; divided a pixel at a time (gl.frag: tex_shadow).  The multisample block (GL_MB_WORDS; [7] bit 29:
; an RGB NORMALDRAW record of a context drawing multisampled, hlegl.asm ms_on, ms_block; after the
; clip-plane block or where it would be): raster.asm's DRAW_MSST words [1..17] as the GEs would have
; set them, [0] N (4, 8 or 16) | RGB 8/8/8 << 8 | alpha to one << 9 | 0x400 when [7..16] aren't all
; ones, [1..4] the samples' places (MaskSel1-4; all 0, the pixel's middle, under IRIS GL's centre
; point, u.hi 44's coverage 2, and OpenGL's MULTISAMPLE_SGIS off), [5] / [6] the multisample store's
; w and h (vof.asm g_mss_w, g_mss_h), [7..14] the alpha-to-mask table, [15..16] the sample masks.
; gl.frag draws such a record's fragments into the samples as raster.comp's frag draws a Tri's
; (docs/re-hle.md "Multisampling"): a triangle (kind 0) covers the samples inside it, a line (11) or
; a point (12) those inside its rectangle or square, a character's point (2) every sample of a
; pixel; a pixel outside the store is drawn single-sampled where the primitive covers its middle.
; Nothing smooth has this block: the GEs smooth nothing there.  The smooth block (GL_SB_WORDS; [7]
; bit 13, smooth lines' and points', polygon mode's too, last: after the multisample block or where
; it would be): [0] S, the band's or square's half size in pixels (a float: (size + 1) / 2 for
; SML_ON / SMP_ON, size / 2 + 1 for the smoothers; under size 1, 1 and 1.5), then the coverage
; table, ge.u's (hlegl.asm sm_block; docs/re-raster.md "Antialiasing").  A line's, [1..16]: entry k
; in byte k & 3 of word 1 + (k >> 2), for the distance (k + 1/2) / 64 S from the middle.  A point's,
; [1..48]: its 16 x 16 grid, entry (i, j) for ((i + 1/2) / 16 S, (j + 1/2) / 16 S), in byte i & 3 of
; word 4 j + (i >> 2), the 48 words with j < 8 or i >= 8 (at [1 + 4 j + (i >> 2)] for j < 8, else
; [33 + 2 (j - 8) + (i >> 2) - 2]).  gl.vert makes a line's band S pixels to each side of the
; segment and half a pixel past each end, a point's square S pixels to each side of it; gl.frag
; takes the entry for (min(16 |dx| / S, 15), min(16 |dy| / S, 15)), the two swapped when j >= 8 and
; i < 8 (a line's: min(64 |d| / S, 63)), as 7 bits of coverage, (entry + 1) >> 1 of 128, a line's
; less within a pixel of its ends, which scales an RGB fragment's alpha before the alpha test and
; the blending, or is a colour index's low four bits, all of it 15 (not in the planes).  The line
; stipple block (GL_LS_WORDS + a word a segment of a line's record; [7] bit 14, last: after the
; smooth block or where it would be): [0] the 16-bit pattern, [1] the repeat (1 .. 256), then [2 +
; s] segment s's count at its first pixel drawn (the pixels the line's earlier segments drew, from
; 0: hlegl.asm ls_seg); gl.vert counts polygon mode's edges itself (pm_count).  gl.frag draws a
; pixel i steps along the segment's major axis from its first one drawn (gl.vert ls_d; less than 0
; before it) where bit ((count + i) / repeat) & 15 of the pattern is set (docs/re-raster.md "Line
; stipple": the RE's rule).  The round point block (GL_RB_WORDS + the table; [7] bit 30, GL_F_RPT,
; kind 12, polygon mode's in an OpenGL context too: IRIS GL's round multisampled points, u.hi 07,
; OpenGL's under glHint(GL_POINT_SMOOTH_HINT, GL_NICEST); last: after the line stipple block or
; where it would be): [0] D, the footprint's side (2, 3 or 5 pixels), then the GEs' table for the
; context's sample places and the point's size, two 16-bit masks a word, the first in the low half:
; for each place of the point's middle in its pixel (6 x 6 for D = 2, 8 x 8 for 3 and 5, a row of
; places at a time) the D x D pixels' masks, the rows from the bottom (GL_RB_T2 / T3 / T5 words;
; hlegl.asm rp_block, rp_build).  gl.vert (ms_point) covers the footprint and gl.frag (rp_mask)
; takes each pixel's mask from the table in place of the sample masks (docs/re-raster.md "Round
; points").  [7] bit 31 (GL_F_SPH, kind 0, no block of its own; the texture block when bit 7 is
; set): IRIS GL's fast spheres (hlegl.asm hgl_sphdraw, sph_flush), two triangles a sphere in NDC
; under the identity matrix, each vertex's words GL_V_SPH (8-11) the sphere's depth (24 bits), its
; radius in depth units, its colour R | G << 12 and B (12 bits each); gl.frag draws from the texel
; instead of the texture environment (docs/re/hle-irisgl.md "Fast spheres").  gl_run draws a record
; only when what it names lies inside it (docs/re/hle-irisgl.md; gfx/hlegl.asm makes them).  Edge:
; an edge primitive (XY_Point / XY_Line with 0x418E = 0 or 3; XY_Line otherwise, the glyph rows a
; stipple) or a glyph (XY_Point otherwise), 2 entries (3 with rows), the others' type 0 (raster.asm
; edge / glyph; docs/re-renderer.md "How a list is drawn").  Rows: from ys, dy = 0, 1, ... in the
; scan direction fy (a glyph's: up), the first run of rows with an x interval (dx = 0 .. n, x = x0 +
; fx dx) where exactly one of E1, E2 and exactly one of E3, E3 + E4 is >= 0 (raster.c span: E = e +
; dE/dx dx + dE/dy dy); a primitive's run counts only rows on the screen, a glyph's must start
; before dy = 33 (raster.c prim / glyph).  edgerun.comp finds the run and narrows the box's rows to
; it, raster.comp the pixels, in the box.
;   header: [1..4] the box x0, y0, x1, y1 (the scissor and the screen, and the x range); [5..7]
;     the colour (the glyph colour: a 12-bit index when [17] says so); [8] ys, [9] x0, [10] n
;     (signed: a glyph's x1 - x0, nothing when negative), [11] fx, [12] fy; [13] flags (1 line
;     stipple, 2 a glyph, 4 the glyph rows as a stipple: scanned as a primitive, masked as a
;     glyph, 8 a smooth line, 16 a smooth point, 32 the fragment block: below, 64 the stipple's
;     count along y, a y-major line, 128 a multisample line or point: its bands widened by
;     raster.asm ed_widen, its samples those inside the narrowed ones, raster.comp ms_edge); the
;     stipple's [14] pattern, [15] index, [16] count + repeat,
;     [20] repeat (raster.c prim: the pixel i steps along the major axis, dx or with flag 64 dy,
;     takes bit (index + (count + i) / repeat) & 15); [17] a, [18] wid (the clip test),
;     [19] buf (3: no colour buffer, the fragment block's tests alone); with rows (flag 2 or 4)
;     [21] / [22] 0x4182 / 0x4183, [23] the rows loaded (bit i = row i), [24..27] rows 0-3
;   entry 1: [1..8] E1, E2, E3, E3 + E4 at (x0, ys) (64-bit), [9..12] their dE/dx, [13..16] their
;     dE/dy (E3 + E4 has E3's); rows 4-6 in [17..19]
;   entry 2 (with rows): [1..25] rows 7-31.  Pixel (x, y) shows row (y + 0x4183) & 31 if loaded, bit
;     31 - ((x + 0x4182) & 31).  A smooth line's: [1..16] the coverage table (entry k in byte k & 3
;     of word 1 + (k >> 2)), a pixel's entry min(|E1 + E2| >> 14, 63).  A smooth point's, entries
;     2 and 3: the 48 words of its 16 x 16 table outside the line table's quarter (raster.asm
;     ed_smooth, raster.comp)
;   the fragment block (flag 32; raster.asm edge / glyph, raster.c prim / glyph / frag_begin): after
;     the entries above, a Tri's header, entry 1, entry 2 and, textured in perspective, its
;     perspective entry, their words a Tri's (raster.asm frag_words) but the type (0), the box, the
;     edges and the pattern: the start pixel is (x0, ys), the planes' steps signed by fx and fy (a
;     glyph's 1 and 1).  raster.comp draws each pixel of the Edge through the Tri's fragment stage
;     (frag), covered 255 / 255, or a smooth line's or point's coverage of 128.  Without it
;     the Edge's pixels are its flat colour and alpha ([17]: through the logic op): raster.asm
;     sends the block when the primitive is shaded (its alpha too, RGB), tested (depth, stencil,
;     alpha), textured, fogged, blended or masked, writes no colour buffer (frag_need), or is a
;     smooth RGB line or point (its coverage in the alpha it writes).
; Tri: a whole triangle (raster.asm poly_fill; docs/re-renderer.md "How a list is drawn"), 3 consecutive
; entries (4 with the pattern), the others' type 0 so the passes skip them.  raster.comp tests
; each pixel of the box against the edge functions exactly as raster.c tri_span bounds a row,
; then evaluates the planes there.
;   header: [1..4] the box x0, y0, x1, y1 (the scissor, the screen, the triangle: tri_rows); [5..7]
;     the flat colour (a label's texture modulates it); [8] / [9] the start pixel x0 / y0; [10] flags
;     (1 a label: raster.c texel_put, 2 textured: the planes through the environment, 4 in perspective, 8
;     the pattern, bits 5:4 the environment: raster.c tex_env, 0 modulate, 1 blend, 2 decal of an RGB
;     texture, 3 decal; 64 an accumulation buffer operation, below, bits 10:8 which; 128 a shadow
;     texture, raster.c tex_shadow: the texel is how much of it passes the depth test against R; 0x800
;     a texture with no alpha, passthrough 0x418F = 1: the fragment's alpha isn't the texel's times it (for
;     the alpha test and the blend; a decal still mixes by the texel's alpha), raster.c Tex; 0x1000 a
;     smooth polygon, COVGCtl bits 5:4 = 1: the pixels with any of 64 samples inside, the alpha
;     times their count / 64, raster.c tri_cover; 0x2000 fogged, bits 31:16 how many entries before
;     this one its DRAW_FOGT record is (in the same list: raster.c fog_px, raster.comp fogged); [11] the
;     depth and stencil mode (below); [15] the texture's first texel at TEXR;
;     [16] its filter: bits 1:0 the minification (0 nearest, 1 bilinear, 2 trilinear), bit 2 magnify
;     linearly, bits 11:8 the last mipmap level (raster.c tex_filter, tex_chain; 0: the nearest level-0 texel);
;     sharpen or detail (raster.c tex_xmag, tex.glsl's; else bits 7:3 and 14:12 clear): bits 4:3 1 sharpen
;     and 2 detail, bit 5 the alpha left plain, bit 6 the colour, bit 7 detail's ADD, bits 14:12 the
;     detail's level + 4, bits 31:16 how many entries before this one its DRAW_TEXF record is (raster.asm
;     texf_ensure: the tables and the detail texture's place); a shadow texture's (flag 128) bit 15 its
;     LEQUAL (0x2001 bit 0) and bits 4:3 3 a bicubic one's (0x7200 = 0x500: tex.glsl tex_shadow);
;     [12] the stencil's ref and mask (high half) | the texture's size W x H (low half: log2 W | log2 H << 4 |
;     0x100, raster.asm tex_dims; bits 9 / 10: s / t clamp to the edge, 0x1008 / 0x1009 set, else they
;     wrap: tex_clamp; a 3D texture's log2 D in bits 15:12 and r's clamp, 0x100A, in bit 11: tex.glsl
;     tex_sample3); [13] / [14] 0x4182 / 0x4183 (the
;     pattern's alignment); [17] a, [18] wid (the clip test), [19] buf; [20] / [21] the environment
;     colour, R | G << 16 / B, 12 bits each (G and B raw: raster.comp masks them), in [20] bits 15:12
;     IRIS GL's TV_COMPONENT_SELECT (raster.asm tx_sel, raster.c tex_selc: 0 none, else 8 | IA << 2 |
;     c, the texel's I from channel c, its A from c + 1 or I: tex.glsl tex_sel), and in [21] the texture
;     lookup table (raster.c tex_tlut): bits 13:12 its mode (0 none), 15:14 the format's kind (0
;     intensity, 1 RGB_5 or RGB_12, 2 another), 31:16 how many entries before this one its DRAW_TLUT
;     record is (raster.asm tlut_ensure: 0x2100-0x21FF, word j at word 1 + j % 27 of its entry
;     j / 27); [22..24] blending, [25..26]
;     the colour mask, [27] the alpha test (below)
;   entry 1: [1] sg, [2] c; [3..8] E1-E3 at the start pixel (64-bit), [9..11] their a, [12..14]
;     their b (raster.c TriEdges); [15..16] / [17..18] / [19..20] the depth's start, x and row
;     steps (64-bit, 12 fraction bits); [21..24] R, G, B, A at the start (1/4096 units, low 32
;     bits; a flat triangle's colour x 4096); [25..27] a shadow texture's r = 2 R / W, 24.8 depth
;     units (registers 0x31-0x33), or a 3D texture's r = R / W / 4 in 16.16 texels, as u and v: its
;     start, x step and row step (32-bit wrap-around, as u and v)
;   entry 2: [1..4] R, G, B, A's x steps, [5..8] their row steps (low 32 bits); [9..14] the
;     texture's u, du/dx, du/dy, v, dv/dx, dv/dy (16.16, low 32 bits); [15..27] pattern rows 0-12
;   entry 3 (the pattern): [1..19] pattern rows 13-31 (the glyph rows, 0x4140 + i)
;   the last entry (in perspective): [1..18] S, T, W, each start, x step, row step, 64-bit (the
;     registers 0x29, 0x2D, 0x25, signed by c and sg), for S N 2^6 / W at the pixel; [19..24] R (0x31)
;     the same way, for a shadow texture's 2 R / W or a 3D texture's R / W / 4
; Every plane is start + x step (x - x0) + row step (y - y0): the colours, alpha and texture in
; 32-bit wrap-around (only their low bits matter), the depth in 64 bits.
; A Tri's mode words (raster.comp tests):
;   [11], the depth and stencil mode: bit 0 the depth test on (else none), bits 3:1 the compare
;     (0 never, 1 <, 2 ==, 3 <=, 4 >, 5 !=, 6 >=, 7 always: the new depth against the stored),
;     bit 4 the write.  With the hardware's test off, raster.asm sends bits 4:0 = 0: no depth is
;     stored, whatever its write says.  The stencil test, bit 5 on: bits 10:8 the
;     func (as the compare: ref against the stored), 13:11 the fail op, 16:14 zfail, 19:17 zpass
;     (0 keep, 1 zero, 2 replace, 3 incr, 4 decr, 5 invert), 27:20 the write mask; [12] bits
;     23:16 the ref, 31:24 the mask.
;   The colour (Gouraud): each channel's plane value wrapped to 25 bits, read signed, >> 12,
;     clamped to 0..4095 (the start value wraps at 8192: raster.c), R its low 12 bits instead
;     (wrapped, not clamped) when [17] says colour index ([17] as Fill's).
;   [22] blending (raster.c blend_state; 0: none): 0x80000000 | sfactor (bits 3:0) | dfactor << 4
;     | equation << 8, the factors raster.c's BF_* (0 zero, 1 one, 2 src colour, 3 one minus it,
;     4 src alpha, 5, 6 dst alpha, 7, 8 dst colour, 9, 10 saturate, 11 const colour, 12, 13 const
;     alpha, 14), the equation its BE_* (0 add, 1 subtract, 2 reverse subtract, 3 min, 4 max);
;     the source alpha is the A plane, as the colours, the destination's the pixel's alpha planes,
;     and A blends as a fourth channel (the colour factors on it the alphas', saturate's 1:
;     raster.c bfac); [23] = the constant's R | G << 16, [24] = B | A << 16 (12 bits each).
;   [25..26] the colour mask (raster.c mask_state; 0 in [25]: none): [25] = 0x80000000 | R | G <<
;     16, [26] = B | A << 16, 12 bits each; a pixel keeps the stored colour's bits where its
;     channel's mask is clear, in each buffer written (A's: the alpha planes).
;   [27] the alpha test (raster.asm atest_here; 0: none): 0x80000000 | the func (AF_*, the depth's
;     order: alpha against ref) << 12 | the 12-bit ref, passthrough 0x4197; the A plane times the
;     texel's alpha (as for blending) is tested first, before the stencil and the depth.
;   The polygon pattern (raster.c poly, IRIS GL's setpattern; flag 8): pixel (x, y) is drawn only
;     when row (y + 0x4183) & 31 has bit 31 - ((x + 0x4182) & 31) set, before the tests.
;   Textured (flags 1, 2): the texture's texel, filtered by [16] (each level row-major u32s, R | G << 8 | B <<
;     16 | A << 24, level after level at the bins buffer's TEXR + [15]: bins.glsl, texdec.comp).  A label (1): its intensity modulating
;     the flat colour, its alpha blending over the frame buffer (raster.c texel_put).  Otherwise (2): the
;     colour planes through the environment; the A plane times the texel's alpha for the blend program
;     ([22]), except under a decal.
;   An accumulation buffer operation (flag 64; raster.asm acc_fill, raster.c acc_op / acc_poly): 2
;     entries, the header and entry 1's edges; [11] = 0, no pattern, no blending or mask.  Bits
;     10:8 of [10]: 1 accumulate, 2 clear-accumulate (both from colour buffer [19]), 3 IRIS GL's
;     return and 7 OpenGL's (into those of [19]), 4 multiply, 5 add; [20] its weight (0x8008); 6 the
;     clear on ge.u's many-rectangle path (raster.asm raw_acc), the value in [5..7] as a fill's
;     colour.  The accumulation buffer is the frame buffer's fourth band (raster.comp: R, G, B each
;     a signed 16-bit value, in the library's own colour units: IRIS GL's 0-255, OpenGL's 0-4095).
;     Op 0, a 24-bit buffer's operation (raster.asm acc24_op, raster.c acc24): [21] the operation
;     (bits 3:0: 1 accumulate, 2 load, both from colour buffer [19]; 3 negate, 4 multiply under 1, 5
;     multiply over 1, 6 add; 7 return, 8 return at 2^24, into those of [19]; 9 venice HLE's
;     clear, the value in [11..13]; 16 the negative program, 32 IRIS GL's return), [11..15]
;     0x8008-0x800C; the value offset binary (0x800000 = 0), its low 12 bits in the fourth band and
;     its high 12 in the fifth.
; Multisampling (2026-12-07; raster.asm ms_layout, raster.c's ms header, docs/re-raster.md
; "Multisampling"): in a multisample layout (0x8005 bits 11:6 below bits 5:0) each pixel's N samples
; (4, 8 or 16) live in vk.asm's multisample store (raster.comp's binding 6: sample s of pixel (x, y)
; at (y w + x) g_mss_n + s, R | G << 16, B | A << 16, the depth, the stencil; w x h the active
; area's, g_mss_w x g_mss_h, 0 x 0 none: the records carry them, raster.comp drawing no sample
; outside), the colour buffers holding their resolved colour (but in a multisampled pass of GL
; records, bit 15 of R marking a sample it drew until resolve.comp ends it: ms.glsl MS_NEW), and a tag
; a pixel (the plane band's A bit 0 clear: its samples all the colour of its draw bank's buffer; every
; pixel tagged at init).
;   DRAW_MSST (raster.asm ms_ensure; one entry): [1] N | RGB 8/8/8 << 8 | alpha to one << 9
;     (0x418F bit 1) | 0x400 when [8..17] aren't all ones, [2..5] MaskSel1-4 (registers 0x47, 0x4E,
;     0x52, 0x53: sample s's place in [2 + (s >> 2)] bits 6 (s & 3) + 5 .. 6 (s & 3), signed eighths
;     of a pixel from its middle (bits 2:0 x, bits 5:3 y, raster.c ms_pos), [6] / [7] w and h,
;     [8..15] the alpha-to-mask table (passthroughs 0x4160-0x4167: entry e in [8 + (e >> 1)] bits 16
;     (e & 1) + 15 .. 16 (e & 1)), [16..17] the sample masks (0x4180-0x4181: mask k in [16 + (k >>
;     1)]'s half k & 1), raster.c's ms header.  A Tri's, or an Edge's fragment block's, [10] flag
;     0x4000 (an RGB fragment of a multisample layout, not a plane draw: raster.c frag_px) is drawn
;     into its samples (raster.comp frag), its record [13] bits 31:16 entries back (bits 15:0 the
;     pattern's 0x4182); flag 0x8000 (a Tri under COVGCtl bits 5:4 = 2 or 3) covers the samples
;     inside it (ms_cover), an Edge's flag 128 the samples inside the line or point (ms_edge), else
;     every sample of a pixel drawn; with [1] bit 10 only those the table's entry for the fragment's
;     alpha and the pixel's sample mask keep.  Each covered sample's stencil and depth tests and
;     writes, the depth the plane at its place; the fragment's colour (the pixel's middle's, or a
;     covered sample's where the middle is outside: raster.c colour_at; its alpha 4095 with [1] bit
;     9) blended, logic-opped and masked over each sample that passed (8 bits a channel, A 4095, in
;     RGB 8/8/8); the samples' average into the buffers of [19], the tag cleared.
;   DRAW_MSFILL (raster.asm ms_fill; two entries): the box [1..4]; [5] N | RGB 8/8/8 << 8 | the
;     colour buffers written << 16 (bit b: buffer b) | 0x100000 with the depth; [6 + 3 b + k]
;     buffer b's pixel word k (from 4 + b x 3, or b x 2 in RGB 8/8/8), its value | mask << 16, as
;     raster.c ms_fill merges them (the buffer's pixel as those words, the words merged, decoded
;     back, the pixel tagged); [12] the samples' stencil bits (bit k sample k's value, bit 16 + k
;     written), or with [5] bit 21 venice HLE's 8-bit stencil, value | mask << 8, into every sample
;     (hlegl.asm ms_clear); [13] / [14] w and h; [15] the samples' tags (glTagSampleBufferSGIX's: a
;     sample's depth test passes until a colour is written into it, and the pixel isn't resolved
;     while it has any; bit 8 of the stencil's word in the store, looked at only in a pixel whose own
;     tag is clear), bit k sample k's set and bit 16 + k written, 0 from venice HLE; entry 1's [1 + k]
;     sample k's depth.  [18] the clip test as every record's.
TEX_N_MAX               equ 4096                ; the longest side of a texture bound: SGI's libGLcore takes one up
TEX_N_LOG               equ 12                  ; to 8 x GL_MAX_TEXTURE_SIZE (512), level 0 in one bank of texture
                                                ; memory (docs/re-raster.md "Binding"); its log2
TEX_N_WORDS             equ 256                 ; the largest guessed from a download's words (0x1005 clear: raster.c tex_chain)
TEX_SLOTS               equ 1024                ; textures kept decoded at once (raster.asm tex_decode)
; (TEX_TEXELS, the decoded textures' room at TEXR, and TEXM_WORDS, texture memory's: layout.inc)
TEX_WMAX                equ 65536               ; download words kept
DRAW_MAX                equ 65536               ; entries; raster.asm calls vk_draw when full
DRAW_SEND               equ 4096                ; the entries from which a list goes as soon as the Vulkan
                                                ; thread has nothing to do (raster.asm raster_put, vk_send)
LAYERS                  equ 63 / 2 - 2          ; the pictures besides the frame buffer, each as large, for what is
                                                ; drawn into pixel buffers: one for every two of their
                                                ; numbers, 6 to 63 (vk.asm lay_to)
; (DRAW_WORDS and draw_t, a record's header as a structure: layout.inc)

; The display tables after the gamma table in vk.asm's disp_master (DID_BASE .. DISPLAY_WORDS, the
; DG2 XMAPs' display-ID table and colormap, the cursor): layout.inc.

; ── the geometry engines (gfx/i860jit.asm) ──────────────────────────────────────────────────────
; The board says how many it has, and the software asks it: a GE8 (the Power Series', the Crimson's
; RealityEngine) 8, in the MPG's UBUS_STATUS (sys/mpg.asm), a GE10 (the Onyx's RealityEngine2) 12,
; in the FCG's 0xa818 (sys/fcg.asm).  cp.u can only deal images and copies out to 6, 8 or 12.
; g_pipe_nge is the pipe's (gfx/pipe.asm); they share the translations.
GE_GE8                  equ 8
GE_GE10                 equ 12
GE_MAX                  equ 12
; The i860's architectural state, laid out for the translated code (rbx = this struct): the
; register files, then everything the helpers keep.  A floating value in flight (pipelines,
; KR/KI/T) is a ge_val: its bits in its own precision and a kind (tools/re/repipe/i860.c Val):
;   0 single float, 1 double float, 2 raw 32-bit integer, 3 raw 64-bit integer (fix, ftrunc,
;   fiadd, fmlow results; read as an operand they are 0.0, as in i860.c)
GV_SINGLE               equ 0
GV_DOUBLE               equ 1
GV_RAW32                equ 2
GV_RAW64                equ 3
struc ge_val
  .bits:     resq 1
  .kind:     resd 1
             resd 1
endstruc
struc ge_lval                                   ; a load pipeline stage: up to 4 words
  .w:        resd 4
  .n:        resd 1                             ; 0 = empty
             resd 1
endstruc

GE_STATUS_RUN           equ 0
GE_STATUS_BLOCKED       equ 1                   ; read the command register with no packet queued
GE_STATUS_HALT          equ 2                   ; an instruction the model doesn't do (trap, ...)
GE_STATUS_STOP          equ 3                   ; ge_run: reached stop_pc (tests)
GE_QMAX                 equ 64                  ; queued packets
EPSR_RO                 equ 0x1fff              ; epsr bits that st.c can't change: type, stepping
EPSR_ID                 equ 0x0302              ; type 2 (i860XP), stepping 3 (GUESS: ge.u's
                                                ; startup takes a stepping < 3 for a simulator)
GRAM_SIZE               equ 0x8000              ; the GEF RAM window, 0x0000-0x7fff (GUESS; see
                                                ; i860jit.asm); 0x00-0xff alias 0x2000-0x20ff
GRAM_LOGGED             equ 0x2000              ; canonical 0x2000-0x20ff accesses are logged
GRAM_NOP                equ 0xa0000000          ; the Nop register (0x2004): an i860 nop
GEF_BASE                equ 0x01000000          ; the GEF control registers (read back; Mode = 8)
GEF_SIZE                equ 0x2000
GE_PKT_WORDS            equ 36                  ; queue entry: cmd, slot mask, words[32], stream entries,
                                                ; the default command

DRAM_BASE               equ 0xFFE00000          ; 2 MiB, to the top of the address space
PB_TOP                  equ 0xFFFFFF80          ; its last 128 bytes: the packet buffer instead
                                                ; while GEF Mode bit 3 is set (i860jit.asm h_ld)
DRAM_SIZE               equ 0x200000
GE_TABLE_BASE           equ 0x03400000          ; SGI's lookup tables (gemem.h: "funny mapped memory
GE_TABLE_SIZE           equ 0x400000            ; for overflow wrap", specular and spotlights): ge.u's
GE_TABLE_DRAM           equ 0xFFFE8000          ; page tables (sub_FFEA9560; docs/re-ge.md) map these
GE_TABLE_MASK           equ 0xFFFF              ; 4 MiB onto the 64 KiB of DRAM at GE_TABLE_DRAM, 64
                                                ; times over (i860jit.asm h_ld, h_st).  The base is
                                                ; SGI's name; the others are ours (RING_VA, RING_VA_SIZE,
                                                ; RING_DRAM, RING_MASK until 2026-11-30)
GE_HEAP_BASE            equ 0xFFC00000          ; the eight 256 KiB windows (gemem.h's heap segments;
GE_HEAP_TOTAL_SIZE      equ 0x200000            ; SGI's names): the one range translated through
                                                ; ge.u's page tables (i860jit.asm win_xlat)
GE_TRAP_HANDLER         equ 0xFFFFFF00          ; where a trap goes (SGI's name; i860jit.asm BR_TRAP)
TC_SAVE                 equ 320                 ; ge_t.tc_save: r, f, then cr .. tmp (i860jit.asm tc_*)
RW_TC_BASE              equ 0xFE                ; raster words past the Triangle Bus's registers that GE 0
RW_TC_COPY              equ 0xFF                ; sends for a skipped texture copy: its chunks' 0x3010, then
                                                ; x0 | chunks << 16 (raster.asm tc_bulk)
RW_TC_KIND              equ 0xFD                ; ... and at every copy's 0x220 (i860jit.asm tc_info): its
RW_TC_ORG               equ 0xFC                ; kind | components << 4 | W << 8 | H << 20, then s0 | t0 << 16,
RW_TC_END               equ 0xFB                ; then s1 | t1 << 16 (raster.asm tc_pseudo: what the stand-ins
                                                ; can't say)
; (TC_HDR, tcopy.comp's header in words: layout.inc)

struc tcb_t                                     ; a copy into texture memory as venice HLE makes it (raster.asm
  .x0:       resd 1                             ; raster_gl_tcopy; gfx/hlegl.asm hgl_tcgo): the pixel texel
  .y0:       resd 1                             ; (s0, t0) comes from, on the screen; the texture's W and H;
  .w:        resd 1                             ; the texels made, s0..s1 x t0..t1; the DST_TEXEL kind (1
  .h:        resd 1                             ; I_16 .. 9 RGBA_12) and its components; the source (0 / 1
  .s0:       resd 1                             ; a colour buffer, 2 the depth); the texture's 0x3010 place
  .t0:       resd 1                             ; (0x600000 | bank | offset)
  .s1:       resd 1
  .t1:       resd 1
  .kind:     resd 1
  .n:        resd 1
  .src:      resd 1
  .place:    resd 1
endstruc
TCB_WORDS               equ tcb_t_size / 4

struc ge_t
  .r:        resd 32                            ; 0    integer registers (r0 is never written)
  .f:        resd 32                            ; 128  floating registers (f0, f1 never written)
  .snap_r:   resd 32                            ; 256  copies taken before a dual pair
  .snap_f:   resd 32                            ; 384
  .cr:       resd 12                            ; 512  fir psr dirbase db fsr epsr bear ccr p0-p3
  .cc:       resd 1                             ; 560  (psr bits kept apart: composed by ld.c)
  .lcc:      resd 1
  .sc:       resd 1
  .tmp:      resd 1                             ;      a delayed branch's target register value
  .pc:       resd 1                             ; 576
  .mode:     resd 1                             ;      dual | enter_dual << 8 | leave_dual << 16
  .status:   resd 1
  .snapon:   resd 1                             ;      1 while a pair's reads come from snap_*
  .icount:   resq 1                             ; 592  units completed (pairs count 2), as i860.c
  .dram:     resq 1                             ; 600  host pointer to the 2 MiB
  .junk:     resq 2                             ; 608  writes to r0 / f0 / f1 go here
  .kr:       resb ge_val_size                   ; 624
  .ki:       resb ge_val_size
  .t:        resb ge_val_size
  .apipe:    resb 3 * ge_val_size               ; 672  adder pipeline, stage 0 first (rotated
                                                ;      within a translated block: i860jit.asm)
  .mpipe:    resb 3 * ge_val_size               ; 720  multiplier pipeline, the same
  .lpipe:    resb 3 * ge_lval_size              ; 768  load pipeline, the same
  .gpipe:    resb ge_val_size                   ; 840  graphics unit: its one stage
  .merge:    resq 1                             ;      the MERGE register
  .stop_pc:  resd 1                             ; 864  ge_run stops here (0 = never)
  .flush:    resd 1                             ;      translations must be dropped (it stops a chain)
  .cmd:      resd 1                             ; 872  the current packet's command
  .fcmd:     resd 1                             ;      the command a fetch at address 0 took
  .qhead:    resd 1                             ;      packet queue (ring)
  .qtail:    resd 1
  .qn:       resd 1
  .halt_w:   resd 1                             ;      the instruction that halted, and its pc
  .halt_pc:  resd 1
  .snap_cc:  resd 1                             ;      CC before a pair (its core half's bc/bnc read it)
  .cmp_cc:   resd 1                             ;      a pair's FP compare's CC (it outlasts the core half's)
  .pend_t:   resd 1                             ;      with MODE_PEND in mode (gfx/i860jit.asm): the
                                                ;      branch taken before the delay unit that blocked
  .link:     resq 1                             ;      the exit just taken, for ge_run to chain (0: none)
  .codepage: resb DRAM_SIZE / 4096              ;      1 = translated code was made from this page
  .queue:    resd GE_QMAX * GE_PKT_WORDS
  .gef:      resb GEF_SIZE                      ;      the GEF control registers, 0x01000000+
  .gram:     resb GRAM_SIZE                     ;      the GEF RAM by canonical address (the last
                                                ;      command at 0x2008, the packet buffer at 0x2080)
  .gw:       resq 1                             ;      its worker (gfx/gework.asm), with the GEs on
                                                ;      threads of their own
  .tc_arm:   resd 1                             ;      1: in a texture copy whose rows the CP may skip
  .tc_jmp:   resd 1                             ;      1: it did: ge_run resumes after the rows (i860jit.asm
                                                ;      "Texture copies skipped")
  .tc_save:  resb TC_SAVE                       ;      the registers at the copy's start (tc_arm)
endstruc

; A GE worker's GEF output state (gfx/gework.asm gw_t.gef; gef.asm assembled with -dGEF_W keeps it
; at [rbp]): the 48-bit register, a low word waiting for its high word (address, value, waiting)
GEFW_REG                equ 0
GEFW_PA                 equ 8
GEFW_PV                 equ 12
GEFW_POK                equ 16
GEFW_SIZE               equ 32

; ── the Command Processor (gfx/cp.asm) ──────────────────────────────────────────────────────────
CP_RAM_WORDS            equ 65536
CP_FIFO_MAX             equ 65536               ; FIFO entries the CP hasn't consumed yet
CP_STATUS_OK            equ 0
CP_STATUS_NEEDDATA      equ 1                   ; a POP found the FIFO empty: resume at that uop
CP_STATUS_ABANDON       equ 2                   ; a POP found a command: privileged, it interrupts
                                                ; the handler; user, the handler goes to PBEND,
                                                ; or is dropped (cp_run)
CP_STATUS_ROWEND        equ 3                   ; a readback row ended: on at PBEND
CP_STATUS_ROWCONT       equ 4                   ; an unpacked row ended: on at PBCONTINUE
CP_STATUS_PBDONE        equ 5                   ; a counted stream's packets ran out: on at PBEND
CP_STATUS_COLEND        equ 6                   ; a pixel-buffer column ended: on at cp_t.pc
                                                ; (PBCONTINUE, or PBEND after the last: c_colend)
PKT_DW                  equ 34                  ; a GE's packet being built: slots[32], mask,
                                                ; stream entries
RBQ_MAX                 equ 16                  ; readback rectangles queued
RBQ_SH                  equ 5                   ; each 32 bytes (cp_t.rbq), 1 << RBQ_SH
; what a read returns (gfx/raster.asm raster_read_kind; docs/re-raster.md "The readback path"):
RK_REF                  equ 0                   ; references (the pixel's colour: the CP's stand-ins)
RK_DEPTH                equ 1                   ; the depth's value
RK_STENCIL              equ 2                   ; the stencil's value
struc cp_t
  .reg:      resd 128                           ; 0    the CP registers (STATE = reg 0x1d)
  .pc:       resd 1                             ; 512  the uop to run (while running)
  .running:  resd 1                             ;      a handler is in progress
  .pst:      resd 1                             ;      resume state: bit 0 STOP pending, bit 1 branch pending
  .ptgt:     resd 1                             ;      the pending branch's target
  .tmp:      resd 1                             ;      a branch's outcome, for its delay slot
  .first:    resd 1                             ;      the command entry's own data word ...
  .first_ok: resd 1                             ;      ... not yet POPped
  .status:   resd 1
  .slots:    resd 32                            ; 544  the current GE's packet being built
  .mask:     resd 1                             ;      slots written (right after the slots)
  .strm:     resd 1                             ;      stream entries in it
  .loaded:   resd 1                             ;      ucode has been loaded (else commands drop)
  .fhead:    resd 1                             ;      the FIFO's ring (cp.asm fifo_ptr)
  .ftail:    resd 1
  .fn:       resd 1
  .flush:    resd 1                             ;      translations must be dropped
  .seen:     resd 1                             ;      unexplained fields logged once (bits)
  .zero:     resd 1                             ;      always 0 (unused: a WR.D with no source
                                                ;      peeks the FIFO)
  .latch:    resd 1                             ;      WR with no destination bits (cp.asm)
  .dval:     resd 1                             ;      WR.D.26 [01]: the command word
  .ipst:     resd 1                             ;      the interrupted handler's resume state
  .iptgt:    resd 1                             ;      (its uop: register PC; cp.asm cp_run)
  .shadow:   resd 3 * 32                        ;      the shadow slots, stages 0-2 (cp.asm)
  .cur:      resd 1                             ;      the current GE (.NEXT steps it)
  .dealt:    resd 1                             ;      packets to one GE since the last to all
  .scmd:     resd 1                             ;      the stream packets' command (WR.I.26 [02])
  .ucol:     resd 1                             ;      the unpacker: pixels of the row so far,
  .urows:    resd 1                             ;      rows done,
  .uword:    resd 1                             ;      the word being cut (top bits next),
  .ubits:    resd 1                             ;      its bits left,
  .uskip:    resd 1                             ;      bits to drop before the next pixel,
  .ustart:   resd 1                             ;      the command's [3][00] skip still to take
  .rbh:      resd 1                             ;      readback rectangles: ring head, tail, count
  .rbt:      resd 1
  .rbn:      resd 1
  .rbx:      resd 1                             ;      the next readback pixel in the head one
  .rby:      resd 1
  .pbn:      resd 1                             ;      the pixel buffer's column: POP.SW fields left
                                                ;      + 1 (0: unarmed; tools/re/repipe/cp.c)
  .pbnew:    resd 1                             ;      PBEND set by the handler that ran last
  .intr:     resd 1                             ;      the next dispatch interrupted a handler
                                                ;      (RESTART stays 3; tools/re/repipe/cp.c)
  .priv:     resd 1                             ;      the handler running is a privileged command's
  .ipriv:    resd 1                             ;      (PBEND isn't its: cp.asm cp_run); the
                                                ;      interrupted handler's
  .rowend:   resd 1                             ;      the uop running took a readback row's last
                                                ;      pixel: PBEND after it (rb_take, c_rowend)
  .colend:   resd 1                             ;      ... a pixel-buffer column's last field: on at
                                                ;      PBCONTINUE or PBEND after it (h_pbpop, c_colend)
  .fword:    resd 1                             ;      the pixel buffer's fields (cp.asm h_pbpop): the
  .fbits:    resd 1                             ;      word being cut, its bits left (top bits next),
  .fk:       resd 1                             ;      the next field of the pixel
  .rbq:      resd RBQ_MAX * 8                   ;      {x0, x1, y0, y1, kind, seq, 0, 0}: cp_readback
  .pkts:     resd GE_MAX * PKT_DW               ;      each GE's packet while it isn't current
  alignb 8
  .nge:      resd 1                             ;      (kept over a reset, from here on) the GEs
             resd 1
  .ges:      resq GE_MAX
  .ram:      resd CP_RAM_WORDS                  ;      the CP's microcode RAM (dispatch table + uops)
endstruc

; ── venice HLE: the release of the cp.u / ge.u pair in use (gfx/hle.asm ucode_vers, g_hle_vf) ──
RUN_PAIR_BIT            equ 31                  ; gfx/hlegl.asm hgl_run: a routine's hle_run form follows it
VF_918                  equ 1                   ; patch 918's layout of u.lo BD (gfx/hlegl.asm hgl_glcfg)
VF_TGGET                equ 2                   ; glGetTexGen answers glTexGen's state (IRIX 6.2's
                                                ; ge.u; 5.3's answers its defaults: hgl_gltgget)
VF_HGRAM                equ 4                   ; EXT_histogram's and EXT_minmax's counts answered
                                                ; (IRIX 6.2's u.hi 91 and 93: hgl_gethist; 5.3's
                                                ; protocol, u.hi 90 and 92, isn't made: zeros);
                                                ; glEnable of MINMAX_EXT and INTERLACE_SGIX (gc_tab)
VF_GL11                 equ 8                   ; OpenGL 1.1's enables (IRIX 6.5's ge.u): COLOR_LOGIC_OP,
                                                ; POLYGON_OFFSET_LINE and _POINT (gfx/hlegl.asm gc_tab)
VF_VP2560               equ 16                  ; glViewport takes up to 2560 x 2048 (ge.u since 6.2's
                                                ; patch 1702), not 2048 x 2048 (hgl_glvp)
VF_CMAD                 equ 32                  ; COLOR_MATERIAL's AMBIENT_AND_DIFFUSE on the front alone
                                                ; keeps the lights' ambient products (ge.u since 6.2's
                                                ; patch 1442: gfx/hlegl.asm light_block), and a
                                                ; glPopAttrib's mode counts at once (hgl_glpopa)
VF_STRCOL               equ 64                  ; a lit string (charstr) keeps the last unlit one's
                                                ; colour (6.2's and 6.5's ge.u: hgl_strbgn)
VF_CHECK                equ 128                 ; glLight's, glFog's and glTexGen's values checked, the
                                                ; fog's colour cut to 0 .. 1 (6.2's and 6.5's ge.u:
                                                ; hgl_gllight, hgl_glfogf, hgl_gltexgen)

; ── venice HLE: a GL context's host read (u.hi 87, then u.hi FF: gfx/hle.asm h_pixgo) ─────────────
; gfx/hlegl.asm hgl_rdmode fills it from the context's state, gfx/hlex.asm hx_read answers with it.
; X's reads don't use one: X's own state says the same things (hx_read with none).
struc rdm_t
  .dx:       resd 1                             ; added to u.hi 87's x and y: the window's origin
  .dy:       resd 1
  .bpp:      resd 1                             ; bits a pixel in the answer: 8, 16 or 32 (RDK_GL and
                                                ; RDK_FLOAT up to 128)
  .kind:     resd 1                             ; RDK_*: what a pixel's bits hold
  .shr:      resd 1                             ; ... less this many low bits (readRGB's of a plane);
                                                ; 0x100: no row ends with the rest of a word (rectread's)
  .band:     resd 1                             ; vk_read_fb's source: 0 / 1 a colour buffer, 3 the depth
  .ttob:     resd 1                             ; 1: the answer's first row is the top, else the bottom
  .gn:       resd 1                             ; RDK_GL, RDK_FLOAT: the components a pixel (1-4) ...
  .gbits:    resd 1                             ; ... each one's bits (8, 16 or 32; bpp = gn gbits) ...
  .gsrc:     resd 1                             ; ... and byte j component j's source: 0-3 R, G, B, A,
                                                ; 12 bits as gty has them, 4 the stencil (the depth
                                                ; band's B), 5 the colour index; RDK_FLOAT's 4 is L
  .gty:      resd 1                             ; RDK_GL, RDK_FLOAT, RDK_DEPTHF: RDT_*, the type's kind
  .fs:       resd 4                             ; RDK_FLOAT: R, G, B, A's scales and biases
  .fb:       resd 4                             ; (glPixelTransfer's), then with .fmap MAP_COLOR's
  .fmap:     resd 1                             ; maps: each one's first word in .fmtab's table
  .fmoff:    resd 4                             ; (.fmn words) and (float) (entries - 1)
  .fmsz:     resd 4
  .fmn:      resd 1
  .fmtab:    resq 1
endstruc
RDK_INDEX               equ 0                   ; the colour index, as stored (R)
RDK_POPUP               equ 1                   ; the popup planes' value (the plane words' B bits 15:14)
RDK_ABGR                equ 2                   ; R | G << 8 | B << 16 | A << 24, each channel's top 8 bits
RDK_RGBA                equ 3                   ; R << 24 | G << 16 | B << 8 | A (A the alpha planes)
RDK_DEPTH               equ 4                   ; the depth as stored, 32 bits (the depth band's R | G << 16)
RDK_DEPTHF              equ 5                   ; the depth as GL's float in [0, 1] (OpenGL's GL_DEPTH_COMPONENT),
                                                ; or gty's integer of it, bpp bits
RDK_GL                  equ 6                   ; OpenGL's packed components (gn, gbits, gsrc, gty)
RDK_FLOAT               equ 7                   ; the GEs' float path's (u.hi 86): gn, gbits, gsrc, gty, fs ...
RDK_OVERLAY0            equ 9                   ; the overlay's bank 0 (the plane words' band, vk_read_fb's
RDK_OVERLAY1            equ 10                  ; source 4: R bits 15:8), its bank 1 (R bits 7:0) and the
RDK_UNDERLAY            equ 11                  ; underlay (G bits 15:8)
RDK_RAW                 equ 12                  ; X's ReadDisplay: pixel word w (u.lo C7 {6, w}), 32 bits,
                                                ; from RD_SRC_RAW's four bands (raster.asm raw_word)
RDK_NONE                equ 13                  ; zeros (readpixels of the depth)
RDK_DEPTHF8             equ 14                  ; the depth D as readRGB packs it: bytes 0, D 7:0, D
                                                ; 19:12, D 31:24 from bit 0 up (the top 8 bits of
                                                ; raster.asm raster_read_entry's four 12-bit fields)
RDK_RED                 equ 15                  ; readpixels' pixel: R, or the index, its 12 bits alone
RDT_UINT                equ 0                   ; gty: GL_UNSIGNED_BYTE, _SHORT, _INT,
RDT_INT                 equ 1                   ; GL_BYTE, GL_SHORT, GL_INT
RDT_FLOAT               equ 2                   ; and GL_FLOAT
RD_SRC_RAW              equ 16                  ; vk_read_fb's source for that: colour buffers 0 and 1,
                                                ; the depth and the plane words, one after another

; PK_CONV target: to target when the MPG-side store at address ecx is the packer's data (register
; 0x20, the low word) in a numeric or colour conversion code (0x0D-0x1F), which the GEF converts
; (gfx/pipe.asm pipe_out).  Clobbers eax
%macro PK_CONV 1
  mov eax, ecx
  and eax, 0x7f << 3 | 4
  cmp eax, 0x20 << 3
  jne %%no
  FIELD eax, ecx, 10, 0x1f
  cmp eax, 0x0d
  jae %1
%%no:
%endmacro

; ── interfaces ──────────────────────────────────────────────────────────────────────────────────
extern ge_init                  ; void ge_init(ge_t *, void *dram): reset; dram = 2 MiB, zeroed
extern ge_load                  ; void ge_load(ge_t *, u32 addr, void *src, u32 bytes): DRAM write
extern ge_start                 ; void ge_start(ge_t *, u32 pc)
extern ge_send                  ; u32  ge_send(ge_t *, u32 cmd, u32 *words, u32 mask, u32 r10d its
                                ;   stream entries, u32 r11d the CP's default command): queue a
                                ;   packet: words[i] for each slot i in mask, 32 words given
extern ge_run                   ; u32  ge_run(ge_t *): run until it waits, halts or reaches stop_pc;
                                ;   returns the status
; g_ge_out (the pipe's)         ; void (*)(u32 addr, u32 value): GEF output stores (0x2000000+)
; g_ge_out64 (the pipe's)       ; void (*)(u32 addr, u64 value): the raster side's 64-bit ones, if set
                                ;   and g_ge_log isn't (h_fstx: straight to the GEF, past g_ge_out)
; g_ge_ras (the pipe's)         ; void (*)(u32 addr, u32 value): and its single words (set with it)
extern g_ge_step                ; void (*)(ge_t *): debugging, each time ge_run enters a block
extern g_ge_units               ; u32: debugging, units per block (BLOCK_UNITS normally)
extern g_ge_chain               ; u32: blocks chain (0: each back through ge_run, for g_ge_step, stop_pc)
extern g_ge_log                 ; void (*)(u32 kind | size << 8, u32 addr, u32 value): every GEF
                                ;   access but the RAM outside 0x2000-0x20ff (kind 0 read, 1 write),
                                ;   or 0

extern cp_init                  ; void cp_init(cp_t *, ge_t **ges, u32 n)
extern cp_reset                 ; void cp_reset(cp_t *): MPG RESET (the ucode RAM stays)
extern cp_fifo                  ; void cp_fifo(cp_t *, u32 tag, u32 data): one FIFO entry
extern cp_run                   ; void cp_run(cp_t *): run until it needs data or the FIFO is empty
extern cp_load                  ; void cp_load(cp_t *, u32 word_addr, u32 *words, u32 n): ucode
extern cp_readback              ; void cp_readback(cp_t *, u32 x0, u32 x1, u32 y0, u32 y1): the
                                ;   raster read that rectangle (inclusive) for the CP's stream
; g_ge_cur (the pipe's)         ; u32: the GE running now (cp.asm sets it; GEF state, logs)

extern pipe_init                ; void pipe_init(): the pipe's CP and g_pipe_nge GEs
extern pipe_fifo                ; void pipe_fifo(u32 offset, u32 data): a store to MPG FIFO + offset
extern pipe_reset               ; void pipe_reset(): MPG RESET
extern g_pipe_mpg               ; u32 (*)(u32 reg, u32 value, u32 high, u32 code): a GE MPG-side store
                                ;   (high = address bit 2); 1 = taken
; ges_ptr (the pipe's)          ; ge_t *: the pipe's GEs (tests read GE 0's state)
extern g_pipe_nge               ; u32: its GEs (0 till pipe_init, which takes the board's: GE_GE8 or
                                ; GE_GE10; getest sets it from the trace)
extern g_raster_readback        ; void (*)(u32 x0, u32 x1, i32 y0, i32 y1, u32 kind, u32 seq): a
                                ;   raster read, for the CP (pipe.asm sets it), or 0: kind RK_* (raster.asm
                                ;   raster_read_kind), seq g_draw_seq at the read (raster_read_entry)
extern raster_read_kind         ; u32 raster_read_kind(u32 p8005, u32 p8040): what a read returns, RK_*
extern raster_read_entry        ; u64 raster_read_entry(u32 x, i32 y, u32 *rd): a depth or stencil read's
                                ;   64-bit entry for pixel (x, y); rd = the CP's queue entry (cp_t.rbq)
; g_draw_seq (the pipe's)       ; u32: the draws recorded so far (raster.asm; a Snap doesn't count)
; g_rd_kind (the pipe's)        ; u32: the last read's kind (RK_*: sys/mpg.asm pk_ref resolves no
                                ;   reference after a depth or stencil read)
extern raster_word              ; void raster_word(u32 reg, u64 word): one Triangle Bus word
extern gef_store                ; void gef_store(u32 ge_addr, u32 value): one GE output store (raster side)
extern gef_store64              ; void gef_store64(u32 ge_addr, u64 value): a low word and its high word
extern gef_flush                ; void gef_flush(): the end of a GE run (a waiting low word goes through)
extern gef_conv                 ; u64  gef_conv(u32 ge_addr, u32 value): an MPG-side store converted (PK_CONV):
                                ;   the output register after it
extern gef_reset                ; void gef_reset()
extern gef_select               ; void gef_select(u32 ge): that GE's output register from now on
; g_draw_cur (the pipe's)       ; draw_t *: the draw list being filled, DRAW_MAX entries
; g_draw_n (the pipe's)         ; u32: its entries so far
extern g_raster_verbose         ; u32: log raster stores nothing draws (once each)
; g_vk_dirty (the pipe's)       ; u32: the frame buffer changed since the last present

extern screen_init              ; u32 screen_init(): the windows and Vulkan, every pipe's; 0 = ok
extern scr_pump                 ; u32 scr_pump(): window messages; 1 = a window was closed
extern scr_layout               ; u32 scr_layout(char *words): --layout (gfx/screen.asm); 1 = ok
extern vk_draw                  ; void vk_draw(): draw the pending entries into the frame buffer, n = 0
extern vk_send                  ; void vk_send(): vk_draw, if the Vulkan thread has nothing to do
extern vk_tex                   ; void vk_tex(u32 n, u32 *words, u32 count): decode a texture's level on the GPU
extern vk_tcopy                 ; void vk_tcopy(u32 *buf, u32 runs): a texture copy's words, made on the GPU (tcopy.comp)
extern vk_read_tm               ; u32 *vk_read_tm(): texture memory as the GPU has it, on the host (gfxview -X)
extern vk_present               ; void vk_present(u32 flags): frame buffer -> window (gamma);
                                ;   flags: screen.inc SHOW_*
extern vk_dump_bmp              ; u32 vk_dump_bmp(char *path): the displayed image as a BMP
extern vk_dump_win              ; u32 vk_dump_win(char *path): a window's, the displays in it
extern vk_dump_fb               ; u32 vk_dump_fb(char *path): the frame buffer, every plane (raw)
extern vk_read_fb               ; u8 *vk_read_fb(x0, y0, x1, y1, source): a rectangle of a colour buffer
                                ;   (0 / 1), the copy buffer (2) or the depth (3), on the host
; g_rb_gen (the pipe's)         ; u32: vk_read_fb's buffer changed (a read-back or a dump)
extern vk_finish                ; void vk_finish()

%endif
