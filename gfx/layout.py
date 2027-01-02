# gfx/layout.py - the layouts the assembly and the shaders share, in one table: the frame buffer
# image's bands, the bins buffer, the draw list's records (with venice HLE's GL records, their
# vertices and blocks) and tcopy.comp's header.  Written once, here: by hand in gfx.inc, bins.glsl,
# vk.asm and as numbers in the shaders they would have to be kept the same.
# What each word means is gfx.inc's to say ("the draw list"); this table gives the words their names
# and numbers, and the code reads them by name.
#
# build.ps1 runs it before the shaders and the assembly: python gfx/layout.py OUTDIR writes
# OUTDIR/layout.inc, which gfx.inc includes (NASM: NAME equ VALUE, draw_t, vk.asm gl_blk's rows,
# GL_BLK_WORDS), and OUTDIR/layout.glsl, which every shader that reads the draw list includes
# (const uint NAME = VALUEu, and blk_off: where a GL record's block starts); Python tools import it
# (tools/livestate.py, tools/re/gltest.py, tools/re/hlerecs.py).  Each row is (name, value,
# comment): a value an integer, or a string, a number as it is to be written (hex) or an expression
# of the names above it in Python's syntax, written out as its value.  The names in INT are GLSL
# ints (the shaders' coordinates), every other one a uint; those in SPEC are the shaders'
# specialization constants.
import os, sys

TABLE = [
    ('#', 'The frame buffer image (vk.asm fb_img; raster.comp): FB_BANDS bands of the frame buffer\'s w x h pixels '
          'side by side, raster coordinates (y = 0 the bottom row); band k of pixel (x, y) at (x + k w, y).  w x h is '
          'the configuration\'s (gfx.inc g_recfg): FB_W x FB_H, or more for a larger video format (vof.asm vof_set), '
          'at most FB_XW x FB_XH.  In the shaders FB_W and FB_H are w and h themselves (specialization constants)'),
    ('FB_W', 1280, 'the least: one RM4\'s 1280 x 1024'),
    ('FB_H', 1024, ''),
    ('FB_XW', 2560, 'the most: what the raster board\'s scissor reaches, x 0 .. 2559 (0x4D: 12 bits, interleaved)'),
    ('FB_XH', 2048, 'and y 0 .. 2047 (0x45: 11 bits)'),
    ('FB_BANDS', 6, 'the bands:'),
    ('BAND_C0', 0, 'colour buffer 0: R, G, B (12 bits; an index in R), A (bit 0 an index, 15:4 the alpha planes)'),
    ('BAND_C1', 1, 'colour buffer 1, the same'),
    ('BAND_ZS', 2, 'the depth (R bits 15:0, G 31:16), the stencil (B), the clip ID (A)'),
    ('BAND_ACC', 3, 'the accumulation buffer (R, G, B: signed 16 bits), a 24-bit one\'s low 12 bits'),
    ('BAND_A24', 4, 'a 24-bit accumulation buffer\'s high 12 bits'),
    ('BAND_PW', 5, 'the plane words: R word 3, G word 2, B word 0 (gfx.inc), A bit 0 the multisample tag'),

    ('#', "The shaders' other specialization constants (SPEC; the assembly has spec_t, below): what a pipeline's "
          "records have.  A shader ANDs a record's word with its constant, and the driver, compiling a pipeline "
          "made for records that have less, leaves out the code that only the rest would run (vk.asm rv_spec, "
          "gv_spec).  Their defaults fit any record"),
    ('SP_MSS', 16, "the multisample store's samples a pixel (vof.asm g_mss_n), 0 none"),
    ('SP_KINDS', '0xffffffff', "the records' kinds, bit k kind k: their types (raster.comp), their GL_KIND (gl.vert, "
                               "gl.frag)"),
    ('SP_FLAGS', '0xffffffff', "Tris' flags (raster.comp), GL records' (gl.vert, gl.frag)"),
    ('SP_EDGE', '0xffffffff', "Edges' flags"),
    ('SP_RS', 'SP_EDGE', "the samples a pixel a GL pipeline rasterizes, 0 for one (gl.vert, gl.frag): SP_EDGE's "
                         "constant, GL records being no Edges"),
    ('SP_WID', '0xffffffff', "GL records' DR_WID (gl.frag)"),
    ('SP_BLEND', '0xffffffff', "their DR_BLEND"),

    ('#', 'The bins buffer (vk.asm bins_buf, BINS_WORDS words, cleared at init; bin.comp, raster.comp, gl.frag, '
          'resolve.comp, texdec.comp, tcopy.comp): [BINS_COUNT] the tiles marked so far in a batch (or in a '
          'multisampled pass of GL records: gl.frag), raster.comp\'s dispatch x (or resolve.comp\'s), and '
          '[BINS_COUNT + 1], [+ 2] its y and z, 1 and 1 (vk.asm sets them at init); [BINS_LIST + i] the i-th tile '
          'marked (tile ty TILES_X + tx); [BINS_FLAGS + t] 1 once tile t is in the list; [BINS_MASKS + t MASKW + w] '
          'tile t\'s entries 32 w .. 32 w + 31 of the batch, a bit each; [TEXR + base + lb + y n + x] a decoded '
          'texture, its base a Tri\'s [TRI_TEX]: level after level, each n x n texels, n = N >> L, lb = (N^2 - n^2) / '
          '3 x 4 (texdec.comp; raster.asm tex_decode keeps which are there); [TMEM + w] texture memory\'s word w '
          '(both banks), for the words a texture copy made on the GPU (tcopy.comp; raster.asm tex_own says which): '
          'texdec.comp reads those from here, the rest from the CPU\'s copy it is given'),
    ('TILE', 16, 'a tile\'s side in pixels (raster.comp\'s workgroup): the frame buffer is whole tiles'),
    ('TILES_X', 'FB_W // TILE', 'the frame buffer\'s tiles across'),
    ('NTILES', '(FB_XW // TILE) * (FB_XH // TILE)', 'the most tiles it has'),
    ('BATCH', 4096, 'entries a bin.comp / raster.comp pass takes'),
    ('MASKW', 'BATCH // 32', 'a tile\'s mask words'),
    ('BINS_COUNT', 0, ''),
    ('BINS_LIST', 4, ''),
    ('BINS_FLAGS', 'BINS_LIST + NTILES', ''),
    ('BINS_MASKS', 'BINS_FLAGS + NTILES', ''),
    ('TEXR', 'BINS_MASKS + NTILES * MASKW', 'the decoded textures'),
    ('TEX_TEXELS', '1 << 24', 'their room: twice an RM5\'s texture memory full of 16-bit texels'),
    ('TMEM', 'TEXR + TEX_TEXELS', 'texture memory'),
    ('TEXM_WORDS', '2 << 21', 'its words, the most: two banks of 2^21 u32s, an RM5\'s (2^19 an RM4\'s, the '
                              'first 2^20 words here; gfx.inc TEXM_WMAX, g_recfg\'s tbank); the CPU keeps them '
                              '(raster.asm g_texw) but for the GPU\'s'),
    ('BINS_WORDS', 'TMEM + TEXM_WORDS', ''),
    ('TEXD_GROUPS', '1 << 15', 'texdec.comp\'s workgroups of 64 words in a row, one row for a level of one bank; more '
                               'rows for more (Vulkan promises 65,535 a row; two banks take 65,536)'),

    ('#', 'The display tables after the gamma table in vk.asm\'s disp_master (vk_lut; u32 each; present.comp reads a '
          'copy a frame slot; the gamma table: 4096 words, the 12-bit value\'s DAC entry, 0x00BBGGRR, raster.asm '
          'gfx_vc): the DG2 XMAPs\' colormap and display-ID table, and the cursor (raster.asm gfx_vc keeps '
          'them): CUR_CTL on, x, y (the cursor chips\' registers); CUR_COL colours 1-3 (0x00BBGGRR) after an unused 0; '
          'CUR_RAM the two chips\' 512-byte RAMs as bytes, bit 1\'s chip first.  The colormap is last, so that each '
          'starts less than 64 KB from vk_lut'),
    ('DID_BASE', 4096, ''),
    ('DID_SIZE', 32, ''),
    ('CUR_CTL', 'DID_BASE + DID_SIZE', ''),
    ('CUR_COL', 'CUR_CTL + 4', ''),
    ('CUR_RAM', 'CUR_COL + 4', ''),
    ('XMAP_PDID', 'CUR_RAM + 256', 'the XMAPs\' popup display ID (register 0x28)'),
    ('IMP_DID', 'XMAP_PDID + 1', 'the IMP\'s registers 0-63 (VDRC IE writes): DIDs 0-31, the overlay display IDs\' '
                                 'modes 0x20-0x27, CONFIG_LO 0x28'),
    ('XMAP_ODID', 'IMP_DID + 64', 'the XMAPs\' overlay display IDs (registers 0x20-0x27)'),
    ('XMAP_UDID', 'XMAP_ODID + 8', 'and the underlay\'s (register 0x29)'),
    ('CMAP_BASE', 'XMAP_UDID + 1', ''),
    ('CMAP_SIZE', 32768, ''),
    ('DISPLAY_WORDS', 'CMAP_BASE + CMAP_SIZE', ''),

    ('#', 'A texture copy\'s header in the draw buffer (raster.asm tc_flush; tcopy.comp says what each word means), '
          'TC_HDR words, then each run\'s first word in texture memory and its word count'),
    ('TC_HDR', 16, ''),
    ('TCH_RUNS', 0, 'the runs'),
    ('TCH_N', 1, 'N, the read\'s rows'),
    ('TCH_BASE', 2, 'the texture\'s first word in texture memory'),
    ('TCH_X0', 3, 'the pixel of the copy\'s first texel, x0, y0 (the read\'s y0)'),
    ('TCH_Y0', 4, ''),
    ('TCH_RX0', 5, 'the read\'s x0, x1, y1'),
    ('TCH_RX1', 6, ''),
    ('TCH_RY1', 7, ''),
    ('TCH_KIND', 8, '0x1000 | the source << 8 | components << 4 | the kind; 0 a copy GE 0 didn\'t tell'),
    ('TCH_W', 9, 'the texture\'s W and H'),
    ('TCH_H', 10, ''),
    ('TCH_S', 11, 'the column and row ge.u puts the pixel (x0, y0) in'),
    ('TCH_T', 12, ''),
    ('TCH_WD', 13, 'w = s1 - s0 + 1'),

    ('#', 'The draw list (raster.asm builds it, vk.asm draws it, in order; gfx.inc "the draw list" says what each word '
          'means): records of one or more entries of DRAW_WORDS u32s, each entry after a record\'s first of type 0, '
          'which the passes skip (types 3, 4, 6, 7, 8 unused; DRAW_FOGT, DRAW_TEXF, DRAW_TLUT and DRAW_MSST tables '
          'the Tris after them name, binned by no pass; DRAW_GL drawn by the graphics pipeline alone, DRAW_TO '
          'vk.asm\'s own)'),
    ('DRAW_WORDS', 28, ''),
    ('DRAW_FILL', 1, 'the types'),
    ('DRAW_TO', 2, 'what the records after it draw into and read from: its x0 a pixel buffer\'s number, 0 the frame '
                   'buffer (vk.asm lay_to)'),
    ('DRAW_SNAP', 5, ''),
    ('DRAW_TRI', 9, ''),
    ('DRAW_EDGE', 10, ''),
    ('DRAW_IMAGE', 11, ''),
    ('DRAW_GL', 12, 'venice HLE\'s GL draw (gl.vert, gl.frag)'),
    ('DRAW_FOGT', 13, 'a fog table for the Tris after it (raster.asm fog_ensure)'),
    ('DRAW_TEXF', 14, 'sharpen\'s and detail\'s tables, a bicubic one\'s (texf_ensure)'),
    ('DRAW_TLUT', 15, 'the texture lookup table, 0x2100-0x21FF (tlut_ensure)'),
    ('DRAW_MSFILL', 16, 'a multisample layout\'s fill (raster.asm ms_fill)'),
    ('DRAW_MSST', 17, 'a multisample layout\'s samples, for the Tris after it (ms_ensure)'),
    ('#', 'Every record\'s header (draw_t\'s fields; the other words by type, below)'),
    ('DR_TYPE', 0, 'the type (0: a later entry of a record)'),
    ('DR_X0', 1, 'the box, x0, y0, x1, y1 (inclusive)'),
    ('DR_Y0', 2, ''),
    ('DR_X1', 3, ''),
    ('DR_Y1', 4, ''),
    ('DR_R', 5, 'the colour, 12 bits each (an index in R)'),
    ('DR_G', 6, ''),
    ('DR_B', 7, ''),
    ('DR_A', 17, 'the pixels\' A: 0 RGB (the alpha in 15:4), 1 an index, 2 | k << 4 a plane draw'),
    ('DR_WID', 18, 'the clip-ID test (bit 10, the ID 29:24), the logic op (bit 11, GL\'s code 15:12), the '
                   'multisample tag (bit 16)'),
    ('DR_BUF', 19, 'the colour buffers written: 0, 1, 2 both, 3 none; + 4 with the other one\'s pixel in the operations'),
    ('DR_BLEND', 22, 'blending: 0x80000000 | sfactor | dfactor << 4 | equation << 8 (0: none)'),
    ('DR_BKRG', 23, 'the blend constant, R | G << 16'),
    ('DR_BKBA', 24, 'and B | A << 16'),
    ('DR_CMRG', 25, 'the colour mask, 0x80000000 | R | G << 16 (0: none)'),
    ('DR_CMBA', 26, 'and B | A << 16'),
    ('#', 'Fill'),
    ('FILL_ZF', 8, 'the depth, stencil, accumulation and plane-word flags (bits 0-6)'),
    ('FILL_Z', 9, 'the depth'),
    ('FILL_S', 10, 'the stencil, value | mask << 8'),
    ('FILL_A24', 11, 'a 24-bit accumulation buffer\'s R, G, B (11-13)'),
    ('FILL_PW', 20, 'the plane words 0-3, M | V << 16 (20-23)'),
    ('#', 'Snap'),
    ('SNAP_KIND', 17, 'what it copies (0 the pixel, 2 | k << 4 a plane draw\'s, 4 / 5 ReadDisplay\'s, 6 the depth band\'s)'),
    ('#', 'Image: a run of a span\'s pixels, then ceil(n / IMG_PER) data entries; pixel i in entry 1 + i / IMG_PER, '
          'words 1 + 2 j and 2 + 2 j, j = i % IMG_PER'),
    ('IMG_A', 4, 'an index\'s A (1, or 2 | k << 4), a stencil image\'s write mask'),
    ('IMG_KIND', 5, '0 values, 1 indexes, IMAGE_REF, IMAGE_STENCIL, IMAGE_SELF'),
    ('IMG_GEN', 6, 'raster.asm\'s count of the state (img_gen; the shaders don\'t read it)'),
    ('IMG_N', 7, 'its pixels'),
    ('IMG_SMODE', 11, 'the stencil test, as a Tri\'s TRI_MODE'),
    ('IMG_SREF', 12, 'its ref and mask, as a Tri\'s TRI_REF'),
    ('IMG_ROWS', 20, 'the rows each pixel fills (the vertical zoom; 0 = 1)'),
    ('IMG_BUF', 21, 'the colour buffer a copy onto itself reads, or 2, the copy buffer'),
    ('IMG_PER', 13, 'pixels a data entry'),
    ('IMAGE_REF', 2, 'the kinds but values and indexes: references'),
    ('IMAGE_STENCIL', 3, 'stencil indexes'),
    ('IMAGE_SELF', 4, 'a copy onto itself (raster.asm inplace)'),
    ('#', 'Tri: the header, then entry 1, entry 2, entry 3 with the pattern, and the perspective entry'),
    ('TRI_XS', 8, 'the start pixel, x and y'),
    ('TRI_YS', 9, ''),
    ('TRI_FLAGS', 10, 'flags; bits 31:16 how many entries back its DRAW_FOGT record is'),
    ('TRI_MODE', 11, 'the depth and stencil mode'),
    ('TRI_REF', 12, "the stencil's ref and mask (31:16) | the texture's size (15:0)"),
    ('TRI_ALX', 13, '0x4182 (15:0) | how many entries back its DRAW_MSST record is (31:16)'),
    ('TRI_ALY', 14, '0x4183'),
    ('TRI_TEX', 15, "the texture's first texel at TEXR"),
    ('TRI_FILTER', 16, 'its filter; bits 31:16 how many entries back its DRAW_TEXF record is'),
    ('TRI_ENVRG', 20, "the environment colour's R | G << 16, the component select in 15:12"),
    ('TRI_ENVB', 21, "its B, the lookup table's mode and kind in 15:12, how many entries back its DRAW_TLUT "
                     'record is (31:16)'),
    ('TRI_ATEST', 27, 'the alpha test'),
    ('TRI_ACCW', 20, "an accumulation buffer operation's weight (0x8008)"),
    ('TRI_A24OP', 21, "a 24-bit buffer's operation"),
    ('TRI_A24R', 11, 'its 0x8008-0x800C (11-15)'),
    ('TRI1_SG', 1, "entry 1: the scan's directions sg and c"),
    ('TRI1_C', 2, ''),
    ('TRI1_E', 3, 'E1-E3 at the start pixel (64-bit: 3, 5, 7)'),
    ('TRI1_EA', 9, 'their a (9-11)'),
    ('TRI1_EB', 12, 'their b (12-14)'),
    ('TRI1_Z', 15, 'the depth at the start, its x and row steps (64-bit)'),
    ('TRI1_ZDX', 17, ''),
    ('TRI1_ZDY', 19, ''),
    ('TRI1_COL', 21, 'R, G, B, A at the start (21-24)'),
    ('TRI1_TR', 25, "a shadow texture's r, a 3D one's: its start, x step and row step"),
    ('TRI1_TRDX', 26, ''),
    ('TRI1_TRDY', 27, ''),
    ('TRI2_COLDX', 1, "entry 2: R, G, B, A's x steps (1-4)"),
    ('TRI2_COLDY', 5, 'their row steps (5-8)'),
    ('TRI2_U', 9, "the texture's u, du/dx, du/dy, v, dv/dx, dv/dy"),
    ('TRI2_UDX', 10, ''),
    ('TRI2_UDY', 11, ''),
    ('TRI2_V', 12, ''),
    ('TRI2_VDX', 13, ''),
    ('TRI2_VDY', 14, ''),
    ('TRI2_PAT', 15, 'pattern rows 0-12'),
    ('TRI3_PAT', 1, 'entry 3: pattern rows 13-31'),
    ('TRIP_S', 1, 'the perspective entry (64-bit words): S, its x step, its row step'),
    ('TRIP_SDX', 3, ''),
    ('TRIP_SDY', 5, ''),
    ('TRIP_T', 7, 'T'),
    ('TRIP_TDX', 9, ''),
    ('TRIP_TDY', 11, ''),
    ('TRIP_W', 13, 'W'),
    ('TRIP_WDX', 15, ''),
    ('TRIP_WDY', 17, ''),
    ('TRIP_R', 19, 'R'),
    ('TRIP_RDX', 21, ''),
    ('TRIP_RDY', 23, ''),
    ('#', "Edge: the header, entry 1, entry 2 with the rows or a smooth line's table (and entry 3 a smooth point's); "
          "then the fragment block, a Tri's words"),
    ('EDGE_YS', 8, 'the start row'),
    ('EDGE_X0', 9, 'the start column'),
    ('EDGE_N', 10, "dx's last (signed)"),
    ('EDGE_FX', 11, "the scan's directions"),
    ('EDGE_FY', 12, ''),
    ('EDGE_FLAGS', 13, 'flags'),
    ('EDGE_PAT', 14, "the line stipple's pattern, index, count + repeat"),
    ('EDGE_PIDX', 15, ''),
    ('EDGE_PCNT', 16, ''),
    ('EDGE_PREP', 20, 'and repeat'),
    ('EDGE_ALX', 21, '0x4182'),
    ('EDGE_ALY', 22, '0x4183'),
    ('EDGE_ROWS', 23, 'the rows loaded (bit i: row i)'),
    ('EDGE_ROW0', 24, 'rows 0-3 (24-27)'),
    ('EDGE1_E', 1, 'entry 1: E1, E2, E3, E3 + E4 at the start (64-bit: 1, 3, 5, 7)'),
    ('EDGE1_DX', 9, 'their dE/dx (9-12)'),
    ('EDGE1_DY', 13, 'their dE/dy (13-16)'),
    ('EDGE1_ROW4', 17, 'rows 4-6'),
    ('EDGE2_ROW7', 1, 'entry 2: rows 7-31'),
    ('EDGE2_TAB', 1, "a smooth line's coverage table (1-16); a smooth point's, its 48 words from entry 2 as a "
                     "table record's (TAB_WORDS)"),
    ('#', 'The table records (DRAW_FOGT, DRAW_TEXF, DRAW_TLUT): word j at 1 + j % TAB_WORDS of entry j / TAB_WORDS'),
    ('TAB_WORDS', 27, ''),
    ('FOGT_N', 131, 'a fog table\'s words: the table\'s 128, then the colour'),
    ('FOGT_COL', 128, ''),
    ('TEXF_N', 65, 'DRAW_TEXF\'s: sharpen\'s table, detail\'s, the detail texture\'s place'),
    ('TEXF_SHARP', 0, ''),
    ('TEXF_DETAIL', 32, ''),
    ('TEXF_DPLACE', 64, ''),
    ('DRAW_TLUT_ENTS', 10, 'DRAW_TLUT\'s entries: 256 words'),
    ('#', 'DRAW_MSST (one entry) and DRAW_MSFILL (two)'),
    ('MSST_N', 1, 'N | RGB 8/8/8 << 8 | alpha to one << 9 | the masks << 10'),
    ('MSST_POS', 2, 'MaskSel1-4, the samples\' places (2-5)'),
    ('MSST_W', 6, 'the multisample store\'s w and h'),
    ('MSST_H', 7, ''),
    ('MSST_AMASK', 8, 'the alpha-to-mask table (8-15)'),
    ('MSST_SMASK', 16, 'the sample masks (16-17)'),
    ('MSF_N', 5, 'N | RGB 8/8/8 << 8 | the buffers << 16 | the depth << 20 | venice HLE\'s stencil << 21'),
    ('MSF_WORDS', 6, 'buffer b\'s pixel word k at 6 + 3 b + k, value | mask << 16'),
    ('MSF_STEN', 12, 'the samples\' stencil bits'),
    ('MSF_W', 13, 'the store\'s w and h'),
    ('MSF_H', 14, ''),
    ('MSF_TAGS', 15, 'the samples\' tags: bit k sample k\'s, set; bit 16 + k written'),
    ('MSF_Z', 1, 'entry 1: sample k\'s depth at 1 + k'),

    ('#', 'GL (venice HLE, gfx/hlegl.asm; gl.vert, gl.frag): the header, its vertices and its blocks'),
    ('GL_ENTS', 1, 'its entries, the header\'s too'),
    ('GL_VERTS', 2, 'its vertices'),
    ('GL_KIND', 3, 'the primitives (gfx.inc): 0 triangles, 7 smooth; 2 points, 6 smooth, 12 multisampled; 9 lines, 5, 11'),
    ('GL_K_POLY', 16, 'added: polygon mode\'s, the triangles\' outlines drawn as those lines or points'),
    ('GL_STRIDE', 4, 'a vertex\'s words'),
    ('GL_VTX', 5, 'the first vertex\'s word, from the header'),
    ('GL_MAT', 6, 'the matrix\'s (16 floats, column-major)'),
    ('GL_FLAGS', 7, 'flags (GL_F_*)'),
    ('GL_SCISSOR', 8, 'the scissor x0, y0, x1, y1 (8-11)'),
    ('GL_VIEW', 12, 'the viewport x, y, w, h (floats, 12-15)'),
    ('GL_ZTEST', 16, 'the depth test (bits 4:0) and the alpha test (19:5)'),
    ('GL_SIZE', 17, 'the line width or point size (a float)'),
    ('GL_ZSCALE', 20, 'the depth\'s scale and offset (floats)'),
    ('GL_ZOFF', 21, ''),
    ('GL_LBLOCK', 25, 'the lighting block\'s first word, from the header'),
    ('GL_LIGHTS', 26, 'its lights'),
    ('GL_BLOCKS', 27, 'the blocks\' first word, from the header (GL_BLK_TABLE\'s order)'),
    ('GL_MAXW', 64, 'the most words a GL vertex may have'),
    ('GL_V_POS', 0, 'a vertex: x, y, z, w'),
    ('GL_V_COL', 4, 'R, G, B, A (or the index in R)'),
    ('GL_V_NRM', 8, 'the normal'),
    ('GL_V_LIT', 11, '1.0 when unlit (and 2 x a polygon mode triangle\'s hidden edges | hidden corners << 3)'),
    ('GL_V_TEX', 12, 'the texture coordinate (u, v, r, q)'),
    ('GL_V_SPH', 8, 'a fast sphere\'s (GL_F_SPH): its depth (24 bits), depth radius, colour R | G << 12, B'),
    ('GL_F_RGB', 1, 'GL_FLAGS: RGB (else colour index)'),
    ('GL_F_SNAP', 2, 'the RE\'s 1/16-pixel vertex grid'),
    ('GL_F_PLANE', 4, 'a plane draw (the planes bits 18:17 name, under the mask in bits 26:19)'),
    ('GL_F_CULLB', 8, 'cull back faces'),
    ('GL_F_CULLF', 16, 'cull front faces'),
    ('GL_F_LIT', 32, 'lit: the lighting block'),
    ('GL_F_TWOSIDE', 64, 'two-sided lighting'),
    ('GL_F_TEX', 128, 'textured: the texture block'),
    ('GL_F_PAT', 256, 'patterned: the pattern block'),
    ('GL_F_FRAG', 512, 'the fragment block (stencil, colour mask, offsets)'),
    ('GL_F_GLSNAP', 1024, 'OpenGL\'s vertex grid (gl.vert)'),
    ('GL_F_FOG', 2048, 'the fog block'),
    ('GL_F_CLIP', 4096, 'the clip-plane block'),
    ('GL_F_SMOOTH', 8192, 'the smooth block'),
    ('GL_F_STIP', 16384, 'the line stipple block'),
    ('GL_F_CENTRE', 32768, 'subpixel(FALSE): vertices at pixel centres'),
    ('GL_F_LPOS', 65536, 'lighting places: after the vertices, 4 words a vertex'),
    ('GL_F_XMAG', '0x8000000', 'the sharpen and detail block (with GL_F_TEX)'),
    ('GL_F_TLUT', '0x10000000', 'the lookup table block (with GL_F_TEX)'),
    ('GL_F_MS', '0x20000000', 'the multisample block'),
    ('GL_F_RPT', '0x40000000', 'round points (kind 12, with GL_F_MS): the round point block'),
    ('GL_F_SPH', '0x80000000', 'fast spheres (kind 0: hlegl.asm hgl_sphdraw), drawn from the texel'),
    ('GL_TB_WORDS', 26, 'the texture block\'s words:'),
    ('GL_TB_TYPE', 0, 'the texture\'s type (0x7200\'s)'),
    ('GL_TB_REGS', 1, '0x1005, 0x300B, 0x3010, 0x1011-0x101D (1-16)'),
    ('GL_TB_PLACE', 17, 'the decoded texture\'s place at TEXR'),
    ('GL_TB_FILTER', 18, 'its filter word'),
    ('GL_TB_DIMS', 19, 'its size and clamps (a Tri\'s TRI_REF low half; 0 none)'),
    ('GL_TB_ENV', 20, 'the environment'),
    ('GL_TB_ENVC', 21, 'its colour (21-22, as a Tri\'s TRI_ENVRG, TRI_ENVB)'),
    ('GL_TB_CLAMP', 23, '0x1008-0x100A (23-25)'),
    ('GL_XB_WORDS', 66, 'the sharpen and detail block\'s: 0x2080-0x20BF (0-63)'),
    ('GL_XB_101E', 64, '0x101E'),
    ('GL_XB_DETAIL', 65, 'the decoded detail texture\'s place'),
    ('GL_TL_WORDS', 256, 'the lookup table block\'s: 0x2100-0x21FF'),
    ('GL_PB_WORDS', 32, 'the pattern block\'s: rows 0-31'),
    ('GL_FB_WORDS', 7, 'the fragment block\'s:'),
    ('GL_FB_STEN', 0, 'the stencil test (a Tri\'s TRI_MODE)'),
    ('GL_FB_REF', 1, 'its ref and mask (a Tri\'s TRI_REF)'),
    ('GL_FB_CMASK', 2, 'the colour mask (2-3, a Tri\'s DR_CMRG, DR_CMBA)'),
    ('GL_FB_DISP', 4, 'displacepolygon\'s factor'),
    ('GL_FB_POF', 5, 'OpenGL\'s polygon offset: factor, constant'),
    ('GL_FB_POB', 6, ''),
    ('GL_GB_WORDS', 16, 'the fog block\'s:'),
    ('GL_GB_MODE', 0, 'the mode'),
    ('GL_GB_DENS', 1, 'the density, start and end (floats)'),
    ('GL_GB_START', 2, ''),
    ('GL_GB_END', 3, ''),
    ('GL_GB_COL', 4, 'the fog colour (4-6)'),
    ('GL_GB_INDEX', 7, 'OpenGL\'s fog index'),
    ('GL_GB_ZROW', 8, 'the modelview\'s z row (8-11)'),
    ('GL_GB_PROJ', 12, 'the projection\'s words 10, 11, 14, 15 (12-15)'),
    ('GL_CB_WORDS', 25, 'the clip-plane block\'s:'),
    ('GL_CB_ON', 0, 'the planes on (bits 5:0)'),
    ('GL_CB_PLANE', 1, 'plane i at 1 + 4 i'),
    ('GL_MB_WORDS', 17, 'the multisample block\'s (DRAW_MSST\'s MSST_N .. at 0 ..):'),
    ('GL_MB_N', 'MSST_N - 1', ''),
    ('GL_MB_POS', 'MSST_POS - 1', ''),
    ('GL_MB_W', 'MSST_W - 1', ''),
    ('GL_MB_H', 'MSST_H - 1', ''),
    ('GL_MB_AMASK', 'MSST_AMASK - 1', ''),
    ('GL_MB_SMASK', 'MSST_SMASK - 1', ''),
    ('GL_SB_WORDS', 49, 'the smooth block\'s:'),
    ('GL_SB_S', 0, 'S, the band\'s or square\'s half size'),
    ('GL_SB_TAB', 1, 'the coverage table (16 words a line\'s, 48 a point\'s)'),
    ('GL_LS_WORDS', 2, 'the line stipple block\'s fixed words:'),
    ('GL_LS_PAT', 0, 'the pattern'),
    ('GL_LS_REP', 1, 'the repeat'),
    ('GL_LS_SEG', 2, 'segment s\'s count at 2 + s (none for polygon mode\'s edges)'),
    ('GL_RB_WORDS', 1, 'the round point block\'s fixed words (hlegl.asm rp_block):'),
    ('GL_RB_D', 0, 'the footprint\'s side D: 2, 3 or 5 pixels; its table from 1 on, two masks a word'),
    ('GL_RB_T2', 72, 'the table\'s words for D = 2: 6 x 6 places, 4 masks each'),
    ('GL_RB_T3', 288, 'for D = 3: 8 x 8 places, 9 masks each'),
    ('GL_RB_T5', 800, 'for D = 5: 8 x 8 places, 25 masks each'),
    ('GL_LB_BASE', 74, 'the lighting block\'s words before its lights:'),
    ('GL_LB_MV', 0, 'the modelview (16)'),
    ('GL_LB_NM', 16, 'the normal matrix\'s columns (16, 20, 24)'),
    ('GL_LB_RENORM', 28, '1.0: renormalise'),
    ('GL_LB_LMC', 29, 'lmcolor\'s or COLOR_MATERIAL\'s mode, and flags (hlegl.asm light_block)'),
    ('GL_LB_AMB', 30, 'the lighting model: ambient (30-32), local viewer, two-sided, k0-k2'),
    ('GL_LB_LOCAL', 33, ''),
    ('GL_LB_FRONT', 38, 'the front material'),
    ('GL_LB_BACK', 56, 'the back material'),
    ('GL_MT_EM', 0, 'a material: emission 3, ambient 3, diffuse 3, alpha, specular 3, -, shininess, indexes 3'),
    ('GL_MT_AM', 3, ''),
    ('GL_MT_DF', 6, ''),
    ('GL_MT_ALPHA', 9, ''),
    ('GL_MT_SP', 10, ''),
    ('GL_MT_SHINE', 14, ''),
    ('GL_MT_IDX', 15, ''),
    ('GL_LB_LIGHT', 24, 'a light\'s words:'),
    ('GL_LT_AMB', 0, 'ambient 3, diffuse colour 3, position 4, spot exponent, cos of the spread, spot direction'),
    ('GL_LT_DIFF', 3, '3, specular colour 3, attenuation k0, k1, k2, its ambient times the front material\'s 3'),
    ('GL_LT_POS', 6, ''),
    ('GL_LT_SPOTE', 10, ''),
    ('GL_LT_SPOTC', 11, ''),
    ('GL_LT_SPOTD', 12, ''),
    ('GL_LT_SPEC', 15, ''),
    ('GL_LT_ATT', 18, ''),
    ('GL_LT_PROD', 21, ''),
]

# The GL record's blocks from its [GL_BLOCKS] on, in this order, each there when its flag is
# (hlegl.asm rec_flush writes them; vk.asm gl_blk, GL_BLK_TABLE; the shaders' blk_off).  The last
# two have words past their fixed ones, a line's stipple counts and a round point's table, and are
# never in one record (lines, points: vk.asm draws neither when both flags are set)
GL_BLOCK_ORDER = [('GL_F_TEX', 'GL_TB_WORDS'), ('GL_F_XMAG', 'GL_XB_WORDS'), ('GL_F_TLUT', 'GL_TL_WORDS'),
                  ('GL_F_PAT', 'GL_PB_WORDS'), ('GL_F_FRAG', 'GL_FB_WORDS'), ('GL_F_FOG', 'GL_GB_WORDS'),
                  ('GL_F_CLIP', 'GL_CB_WORDS'), ('GL_F_MS', 'GL_MB_WORDS'), ('GL_F_SMOOTH', 'GL_SB_WORDS'),
                  ('GL_F_STIP', 'GL_LS_WORDS'), ('GL_F_RPT', 'GL_RB_WORDS')]

# draw_t's fields (the assembly's names for the header's words), and its other words' names
DRAW_T = {'DR_TYPE': 'type', 'DR_X0': 'x0', 'DR_Y0': 'y0', 'DR_X1': 'x1', 'DR_Y1': 'y1', 'DR_R': 'r', 'DR_G': 'g',
          'DR_B': 'b', 'DR_A': 'a', 'DR_WID': 'wid', 'DR_BUF': 'buf', 'DR_BLEND': 'blend', 'DR_BKRG': 'bk_rg',
          'DR_BKBA': 'bk_ba', 'DR_CMRG': 'cmask_rg', 'DR_CMBA': 'cmask_b'}

INT = {'FB_W', 'FB_H', 'TILES_X', 'BAND_C0', 'BAND_C1', 'BAND_ZS', 'BAND_ACC', 'BAND_A24', 'BAND_PW'}

# The shaders' specialization constants, each one's constant_id its place here, its default the
# table's value.  vk.asm spec_set gives every pipeline its own: the frame buffer's size (the
# assembly's FB_W and FB_H are the least; g_recfg has the size) and the SP_ masks (which the assembly
# has no use for by these names: it has spec_t).  GLSL: the names that follow from the size, in GLSL
SPEC = ['FB_W', 'FB_H', 'SP_MSS', 'SP_KINDS', 'SP_FLAGS', 'SP_EDGE', 'SP_WID', 'SP_BLEND']
GLSL = {'TILES_X': 'FB_W / int(TILE)', 'SP_RS': 'SP_EDGE'}

def values():
    """name -> value, in the table's order."""
    v = {}
    for row in TABLE:
        if row[0] == '#': continue
        name, val = row[0], row[1]
        if name in v: raise SystemExit('layout.py: %s twice' % name)
        v[name] = val if isinstance(val, int) else eval(val, {}, dict(v))
    return v

V = values()
globals().update(V)

def written(val):
    """The value as the outputs write it: a hex string as it is, else decimal."""
    return val if isinstance(val, str) and val.startswith('0x') else str(V_of(val))

def V_of(val):
    return val if isinstance(val, int) else eval(val, {}, dict(V))

def wrap(text, width, lead):
    out, line = [], ''
    for w in text.split():
        if line and len(lead) + len(line) + 1 + len(w) > width: out.append(lead + line); line = w
        else: line = (line + ' ' + w) if line else w
    if line: out.append(lead + line)
    return out

def note(val, com):
    """A row's comment: its expression when its value is one, then its words."""
    expr = '' if isinstance(val, int) or val.startswith('0x') else val.replace('//', '/')
    return expr + (': ' if expr and com else '') + com

HEAD = ('generated by gfx/layout.py from its table (edit that, not this): the layouts the assembly and the '
        'shaders share.  What each word means: gfx.inc ("the draw list").')

def nasm():
    o = wrap('layout.inc - ' + HEAD, 100, '; ') + ['']
    for row in TABLE:
        if row[0] == '#': o += [''] + wrap(row[1], 100, '; '); continue
        name, val, com = row
        if name in GLSL or name.startswith('SP_'): continue
        c = note(val, com)
        o.append(('%-23s equ %-12s' % (name, written(val)) + ('; ' + c if c else '')).rstrip())
    o += ['', '; draw_t: a record\'s header as a structure (the words between by type: above)', 'struc draw_t']
    at = 0
    for name, field in sorted(DRAW_T.items(), key=lambda kv: V[kv[0]]):
        if V[name] > at: o.append('             resd %d' % (V[name] - at))
        o.append('  %-10s resd 1' % ('.%s:' % field))
        at = V[name] + 1
    if at < V['DRAW_WORDS']: o.append('             resd %d' % (V['DRAW_WORDS'] - at))
    o += ['endstruc', '',
          "; a pipeline's specialization constants (vk.asm spec_set), each at 4 x its constant_id", 'struc spec_t']
    o += ['  %-10s resd 1' % ('.%s:' % name.lower().replace('sp_', '')) for name in SPEC]
    o += ['endstruc', 'SPEC_N                  equ %d' % len(SPEC), '',
          '; the GL record\'s blocks from [GL_BLOCKS] on, in order: flag, words (vk.asm gl_blk; the line stipple',
          '; block\'s fixed words: kinds 5, 9 and 11 add one a segment; the round point block\'s: its',
          '; table after them, GL_RB_T2, T3 or T5 words by its D)',
          '%macro GL_BLK_TABLE 0']
    o += ['  dd %s, %s' % fw for fw in GL_BLOCK_ORDER]
    o += ['%endmacro', 'GL_BLK_N                equ %d' % len(GL_BLOCK_ORDER),
          'GL_F_BLOCKS             equ ' + ' | '.join(f for f, _ in GL_BLOCK_ORDER),
          '; every block\'s words (the line stipple and round point blocks\' fixed words): the most a record',
          '; carries beside its lighting block, a stippled line record\'s counts and a round point table',
          '; (hlegl.asm BLK_MAX)',
          'GL_BLK_WORDS            equ ' + ' + '.join(w for _, w in GL_BLOCK_ORDER)]
    return '\n'.join(o) + '\n'

def glsl():
    o = wrap('layout.glsl - ' + HEAD, 100, '// ') + ['']
    for row in TABLE:
        if row[0] == '#': o += [''] + wrap(row[1], 100, '// '); continue
        name, val, com = row
        t = 'int' if name in INT else 'uint'
        lit = GLSL[name] if name in GLSL else written(val) + ('' if t == 'int' else 'u')
        c = com if name in GLSL else note(val, com)
        if name in SPEC: o.append('layout(constant_id = %d)' % SPEC.index(name))
        o.append(('const %-4s %-15s = %-10s ' % (t, name, lit + ';') + ('// ' + c if c else '')).rstrip())
    o += ['', '// The GL record\'s block whose flag is f (one of GL_F_BLOCKS, a constant): its first word, from',
          '// the record\'s [GL_BLOCKS] on, past the blocks before it in this order (vk.asm gl_blk, hlegl.asm',
          '// rec_flush) that flags has (gl.vert, gl.frag)',
          'uint blk_off(uint flags, uint f)', '{', '    uint o = 0u;']
    for fl, w in GL_BLOCK_ORDER[:-1]:
        o += ['    if (f == %s) return o;' % fl, '    o += (flags & %s) != 0u ? %s : 0u;' % (fl, w)]
    o += ['    return o;                                       // (%s)' % GL_BLOCK_ORDER[-1][0], '}',
          '', "// Whether a record's kind (its type, a GL record's [GL_KIND]) is k: never, in a pipeline whose",
          '// records have none of kind k',
          'bool is_kind(uint kind, uint k) { return (SP_KINDS & (1u << k)) != 0u && kind == k; }',
          "// Whether a GL record's are lines or points of kind k, polygon mode's with them, and whether they are",
          "// polygon mode's",
          'bool is_shape(uint kind, uint k) { return (SP_KINDS & (0x10001u << k)) != 0u && (kind & 15u) == k; }',
          'bool is_poly(uint kind) { return (SP_KINDS >> GL_K_POLY) != 0u && kind >= GL_K_POLY; }']
    return '\n'.join(o) + '\n'

def write(path, text):
    """Write text unless the file holds it already."""
    if os.path.exists(path) and open(path, encoding='utf-8', newline='').read() == text: return
    with open(path, 'w', encoding='utf-8', newline='\n') as f: f.write(text)

if __name__ == '__main__':
    out = sys.argv[1] if len(sys.argv) > 1 else '.'
    write(os.path.join(out, 'layout.inc'), nasm())
    write(os.path.join(out, 'layout.glsl'), glsl())
