; hlefcg.inc - the RealityEngine2's command numbers for venice HLE (gfx/hle.asm, fcg_tags)
;
;  The Onyx's fcg_cp.u is built from the Crimson's cp.u's sources, and each of its commands does what
;  the Crimson's does, under another number: the FCG counts a command's data words by its number's
;  low 6 bits (sys/fcg.asm), so SGI gave them out anew.  A line is
;
;    FCGC number, the HLE's         ; data words by the FCG's CMD_MAPPER, SGI's name
;
;  The HLE's numbers are the Crimson's (0x000 u.lo 00, 0x100 u.hi 00, 0x200 p.lo 00, 0x300 p.hi 00).
;  Three have no twin there, the kernel's resync after a context save (0x399, 0x3C1, 0x3CB): they keep
;  their own numbers, which the Crimson doesn't use.  A number that isn't here comes out as TAG_NONE:
;  the commands the FCG carries out itself and the write gatherer's flushes, which never get here, and
;  what only the PROM's and the textport's microcode has.
;
;  Where it comes from (docs/ip19.md "The microcode and the board"): the two microcodes' handlers
;  compared, IRIX 6.2's fcg_cp.u (patches 1442 to 2739) with its cp.u (patch 2739): 450 by their code
;  (CONFIRMED), the 20 marked S by their place in the source (INFERRED).  IRIX 6.5's fcg_cp.u has the
;  same numbers.  SGI's names are from IRIX 6.0's gl_dev headers.
;
  FCGC 0x001, 0x00A ;  2  cp_v2f
  FCGC 0x002, 0x00F ;  3  cp_v3f
  FCGC 0x003, 0x070 ;  1  cp_opengl_color
  FCGC 0x004, 0x020 ;  2  cp_c4s
  FCGC 0x005, 0x031 ;  2  cp_t2f
  FCGC 0x006, 0x010 ;  6  cp_v3d
  FCGC 0x007, 0x008 ;  1  cp_end  (S)
  FCGC 0x008, 0x00B ;  4  cp_v2d
  FCGC 0x009, 0x095 ;  1  cp_zfunction
  FCGC 0x00A, 0x057 ;  1  cp_opengl_points  (S)
  FCGC 0x00B, 0x058 ;  1  cp_opengl_lines
  FCGC 0x00C, 0x059 ;  1  cp_opengl_line_loop  (S)
  FCGC 0x00D, 0x05A ;  1  cp_opengl_line_strip  (S)
  FCGC 0x00E, 0x05B ;  1  cp_opengl_triangles
  FCGC 0x00F, 0x05C ;  1  cp_opengl_triangle_strip  (S)
  FCGC 0x010, 0x05D ;  1  cp_opengl_triangle_fan
  FCGC 0x011, 0x05E ;  1  cp_opengl_quads
  FCGC 0x012, 0x05F ;  1  cp_opengl_quad_strip  (S)
  FCGC 0x013, 0x060 ;  1  cp_opengl_polygon
  FCGC 0x014, 0x039 ;  2  cp_e2f  (S)
  FCGC 0x015, 0x19D ;  2  cp_load_pgs_reg
  FCGC 0x016, 0x0D5 ;  2  cp_x_line
  FCGC 0x018, 0x01A ;  3  cp_c3f
  FCGC 0x019, 0x02C ;  3  cp_t3f
  FCGC 0x01A, 0x050 ;  3  cp_rpdr_f  (S)
  FCGC 0x01B, 0x0DF ;  3  cp_x_filltri
  FCGC 0x01C, 0x01F ;  4  cp_c4i
  FCGC 0x01E, 0x088 ;  5  cp_opengl_clear_data
  FCGC 0x01F, 0x077 ;  6  cp_opengl_materialf
  FCGC 0x020, 0x025 ;  7  cp_cv6f
  FCGC 0x021, 0x015 ;  8  cp_v4d
  FCGC 0x022, 0x0CA ;  8  cp_x_fillspan4
  FCGC 0x023, 0x103 ;  8
  FCGC 0x024, 0x126 ;  9
  FCGC 0x028, 0x18B ; 16  cp_lrectwrite_p
  FCGC 0x029, 0x0FF ; 16  cp_gpi_tex
  FCGC 0x02B, 0x04B ; 18  cp_material
  FCGC 0x02F, 0x17B ; 32  cp_load_pattern
  FCGC 0x030, 0x0BE ;  1  cp_opengl_edge_flag
  FCGC 0x031, 0x0A0 ;  1  cp_opengl_pop_attrib
  FCGC 0x032, 0x0D4 ;  2  cp_opengl_texenv
  FCGC 0x034, 0x07B ;  3  cp_opengl_n3b
  FCGC 0x035, 0x091 ;  4  cp_opengl_viewport
  FCGC 0x036, 0x1E2 ;  1  cp_opengl_get_clip_plane
  FCGC 0x037, 0x121 ;  5
  FCGC 0x039, 0x0B3 ;  1  cp_opengl_pattern
  FCGC 0x03A, 0x1E7 ;  1  cp_opengl_getv
  FCGC 0x03B, 0x017 ;  2  cp_v4s
  FCGC 0x03C, 0x065 ;  3  cp_opengl_c3ui
  FCGC 0x03D, 0x068 ;  4  cp_opengl_c4s
  FCGC 0x03E, 0x06F ;  3  cp_opengl_n3i
  FCGC 0x03F, 0x023 ;  1  cp_color
  FCGC 0x041, 0x00C ;  2  cp_v2i
  FCGC 0x042, 0x011 ;  3  cp_v3i
  FCGC 0x043, 0x071 ;  1  cp_opengl_colorf
  FCGC 0x044, 0x02A ;  2  cp_t4s
  FCGC 0x045, 0x033 ;  2  cp_t2i
  FCGC 0x046, 0x02D ;  6  cp_t3d
  FCGC 0x047, 0x009 ;  1  cp_swaptmesh  (S)
  FCGC 0x048, 0x014 ;  4  cp_v4f
  FCGC 0x049, 0x140 ;  1  cp_ildraw
  FCGC 0x04A, 0x038 ;  1  cp_t1i
  FCGC 0x04B, 0x150 ;  1  cp_colorclamp
  FCGC 0x04C, 0x15A ;  1  cp_pntsmooth
  FCGC 0x04D, 0x16B ;  1  cp_getcolor
  FCGC 0x04E, 0x10A ;  1  cp_stats
  FCGC 0x04F, 0x0B9 ;  1  cp_pushname
  FCGC 0x050, 0x1C3 ;  1  cp_x_glyph_init
  FCGC 0x051, 0x108 ;  1  cp_start_rdata
  FCGC 0x052, 0x105 ;  1  cp_surfend
  FCGC 0x053, 0x137 ;  1  cp_colormode
  FCGC 0x054, 0x185 ;  2  cp_rectzoomoffset
  FCGC 0x055, 0x19F ;  2  cp_load_pgs_reg_ns
  FCGC 0x056, 0x0D8 ;  2  cp_x_rect
  FCGC 0x057, 0x056 ;  2  cp_opengl_color_material
  FCGC 0x058, 0x01B ;  3  cp_c3i
  FCGC 0x059, 0x02E ;  3  cp_t3i
  FCGC 0x05A, 0x051 ;  3  cp_rpdr_i  (S)
  FCGC 0x05B, 0x0EA ;  3  cp_x_setcmap
  FCGC 0x05C, 0x027 ;  4  cp_t4f
  FCGC 0x05E, 0x080 ;  5  cp_opengl_light_modelf
  FCGC 0x05F, 0x078 ;  6  cp_opengl_materiali
  FCGC 0x060, 0x026 ;  7  cp_nv6f
  FCGC 0x061, 0x028 ;  8  cp_t4d
  FCGC 0x062, 0x0CC ;  8  cp_x_fillspan4_dashed
  FCGC 0x068, 0x18D ; 16  cp_lrectproc_p
  FCGC 0x06B, 0x04C ; 18  cp_backmaterial
  FCGC 0x06F, 0x195 ; 32  cp_sendpixelmap
  FCGC 0x070, 0x09C ;  1  cp_opengl_front_face
  FCGC 0x071, 0x098 ;  1  cp_opengl_enable
  FCGC 0x072, 0x09D ;  2  cp_opengl_polygon_mode
  FCGC 0x074, 0x0F5 ;  3  cp_opengl_rp3f
  FCGC 0x075, 0x075 ;  4  cp_opengl_c4ub
  FCGC 0x076, 0x167 ;  1  cp_sendbicubictabletwo
  FCGC 0x077, 0x12A ;  5
  FCGC 0x07A, 0x1E8 ;  1  cp_opengl_get_error
  FCGC 0x07B, 0x01C ;  2  cp_c3s
  FCGC 0x07C, 0x067 ;  3  cp_opengl_c3s
  FCGC 0x07D, 0x06A ;  4  cp_opengl_c4us
  FCGC 0x07E, 0x072 ;  3  cp_opengl_c3f
  FCGC 0x07F, 0x024 ;  1  cp_colorf
  FCGC 0x081, 0x00E ;  2  cp_v2s_ua
  FCGC 0x082, 0x018 ;  3  cp_v4s_ua
  FCGC 0x083, 0x076 ;  1  cp_e1f  (S)
  FCGC 0x084, 0x02F ;  2  cp_t3s
  FCGC 0x085, 0x035 ;  2  cp_t2s_ua
  FCGC 0x086, 0x187 ;  6  cp_lrectread_p
  FCGC 0x087, 0x00D ;  1  cp_v2s
  FCGC 0x088, 0x016 ;  4  cp_v4i
  FCGC 0x089, 0x143 ;  1  cp_logicop
  FCGC 0x08A, 0x04D ;  1  cp_lmcolor
  FCGC 0x08B, 0x151 ;  1  cp_depthcue
  FCGC 0x08C, 0x15B ;  1  cp_polysmooth
  FCGC 0x08D, 0x16C ;  1  cp_getgpos
  FCGC 0x08E, 0x10B ;  1  cp_get_graphics_info
  FCGC 0x08F, 0x0BA ;  1  cp_popname
  FCGC 0x090, 0x1C4 ;  1  cp_x_pixels_init
  FCGC 0x091, 0x109 ;  1  cp_finish_rdata
  FCGC 0x092, 0x08B ;  1  cp_mmode
  FCGC 0x093, 0x139 ;  1  cp_concave
  FCGC 0x094, 0x18F ;  2  cp_pixeltransfer
  FCGC 0x095, 0x0C7 ;  2  cp_x_misc
  FCGC 0x096, 0x0DB ;  2  cp_x_fillrect
  FCGC 0x097, 0x0B1 ;  2  cp_opengl_endstring
  FCGC 0x098, 0x021 ;  3  cp_c4s_ua
  FCGC 0x099, 0x04E ;  3  cp_pdr_f  (S)
  FCGC 0x09A, 0x085 ;  3  cp_clear
  FCGC 0x09C, 0x029 ;  4  cp_t4i
  FCGC 0x09D, 0x0C8 ;  4  cp_opengl_scissor
  FCGC 0x09E, 0x081 ;  5  cp_opengl_light_modeli
  FCGC 0x09F, 0x0B4 ;  6  cp_opengl_pattern_unpack
  FCGC 0x0A0, 0x1C5 ;  7  cp_diag_pixel_packet
  FCGC 0x0A1, 0x17F ;  8  cp_pixelwrite
  FCGC 0x0A2, 0x0CE ;  8  cp_x_point8
  FCGC 0x0A8, 0x1A4 ; 16  cp_hush_hush
  FCGC 0x0B0, 0x0E5 ;  1  cp_opengl_render_mode
  FCGC 0x0B1, 0x099 ;  1  cp_opengl_disable
  FCGC 0x0B2, 0x092 ;  2  cp_opengl_depth_range
  FCGC 0x0B3, 0x0AD ;  1  cp_opengl_set_error
  FCGC 0x0B4, 0x0F6 ;  3  cp_opengl_rp3i
  FCGC 0x0B5, 0x064 ;  4  cp_opengl_c4i
  FCGC 0x0B6, 0x172 ;  1  cp_finish
  FCGC 0x0BB, 0x01D ;  2  cp_c3s_ua
  FCGC 0x0BC, 0x069 ;  3  cp_opengl_c3us
  FCGC 0x0BD, 0x073 ;  4  cp_opengl_c4f
  FCGC 0x0BE, 0x061 ;  3  cp_opengl_c3b
  FCGC 0x0BF, 0x034 ;  1  cp_t2s
  FCGC 0x0C1, 0x012 ;  2  cp_v3s
  FCGC 0x0C2, 0x019 ;  3  cp_n3f
  FCGC 0x0C3, 0x1F6 ;  1  cp_unpacker_params
  FCGC 0x0C4, 0x030 ;  2  cp_t3s_ua
  FCGC 0x0C5, 0x037 ;  2  cp_t1d
  FCGC 0x0C6, 0x1A3 ;  6  cp_read_fbuf
  FCGC 0x0C7, 0x022 ;  1  cp_cpack
  FCGC 0x0C8, 0x01E ;  4  cp_c4f
  FCGC 0x0C9, 0x101 ;  1  cp_drawmode
  FCGC 0x0CA, 0x052 ;  1  cp_pclos  (S)
  FCGC 0x0CB, 0x153 ;  1  cp_fog
  FCGC 0x0CC, 0x15D ;  1  cp_texturing_off
  FCGC 0x0CD, 0x16D ;  1  cp_getcpos
  FCGC 0x0CE, 0x176 ;  1  cp_beginstring
  FCGC 0x0CF, 0x0EC ;  1  cp_endloadgamma
  FCGC 0x0D0, 0x1C6 ;  1  cp_x_glyph_end
  FCGC 0x0D1, 0x0E7 ;  1  cp_x_bgncmap
  FCGC 0x0D2, 0x124 ;  1  cp_nmode
  FCGC 0x0D3, 0x13A ;  1  cp_subpixel
  FCGC 0x0D4, 0x190 ;  2  cp_histogram
  FCGC 0x0D5, 0x0C9 ;  2  cp_x_fillspan
  FCGC 0x0D6, 0x053 ;  2  cp_x_circlepat
  FCGC 0x0D7, 0x09E ;  2  cp_opengl_line_stipple
  FCGC 0x0D8, 0x02B ;  3  cp_t4s_ua
  FCGC 0x0D9, 0x04F ;  3  cp_pdr_i  (S)
  FCGC 0x0DA, 0x08C ;  3  cp_translate
  FCGC 0x0DB, 0x07A ;  3  cp_opengl_n3s
  FCGC 0x0DC, 0x032 ;  4  cp_t2d
  FCGC 0x0DD, 0x0F8 ;  4  cp_opengl_rp4i
  FCGC 0x0DE, 0x0A7 ;  5  cp_opengl_fogf
  FCGC 0x0DF, 0x0AB ;  6  cp_opengl_texgen6
  FCGC 0x0E0, 0x144 ;  7  cp_multisample
  FCGC 0x0E1, 0x186 ;  8  cp_lrectread_f
  FCGC 0x0E2, 0x0D6 ;  8  cp_x_line8
  FCGC 0x0E8, 0x0D1 ; 16  cp_x_dot8
  FCGC 0x0F0, 0x0F1 ;  1  cp_opengl_draw_buffer
  FCGC 0x0F1, 0x09F ;  1  cp_opengl_push_attrib
  FCGC 0x0F2, 0x013 ;  2  cp_v3s_ua
  FCGC 0x0F3, 0x036 ;  1  cp_t1f
  FCGC 0x0F4, 0x063 ;  3  cp_opengl_c3i
  FCGC 0x0F5, 0x066 ;  4  cp_opengl_c4ui
  FCGC 0x0F6, 0x0B8 ;  1  cp_loadname
  FCGC 0x0FB, 0x1F2 ;  2  cp_disable_evaluator
  FCGC 0x0FC, 0x06E ;  3  cp_opengl_n3f
  FCGC 0x0FD, 0x062 ;  4  cp_opengl_c4b
  FCGC 0x0FE, 0x074 ;  3  cp_opengl_c3ub
  FCGC 0x101, 0x03A ;  2  cp_bgnpolygon_v2f
  FCGC 0x102, 0x03F ;  3  cp_bgnpolygon_v3f
  FCGC 0x103, 0x0EB ;  1  cp_bgnloadgamma
  FCGC 0x104, 0x130 ;  2  cp_userclip_enab
  FCGC 0x105, 0x14C ;  2  cp_stencil
  FCGC 0x106, 0x040 ;  6  cp_bgnpolygon_v3d
  FCGC 0x107, 0x005 ;  1  cp_bgntmesh  (S)
  FCGC 0x108, 0x03B ;  4  cp_bgnpolygon_v2d
  FCGC 0x109, 0x094 ;  1  cp_shademodel
  FCGC 0x10A, 0x001 ;  1  cp_bgnpoint  (S)
  FCGC 0x10B, 0x148 ;  1  cp_feedback
  FCGC 0x10C, 0x104 ;  1  cp_fogconfig
  FCGC 0x10D, 0x08F ;  1  cp_popmatrix
  FCGC 0x10E, 0x16E ;  1  cp_getmatrix
  FCGC 0x10F, 0x179 ;  1  cp_lsrepeat
  FCGC 0x110, 0x0EE ;  1  cp_endloadcursor
  FCGC 0x111, 0x0C3 ;  1  cp_x_select_gc
  FCGC 0x112, 0x11F ;  1  cp_curveit
  FCGC 0x113, 0x127 ;  1  cp_rotatex
  FCGC 0x114, 0x17C ;  2  cp_pixmode
  FCGC 0x115, 0x191 ;  2  cp_gethistogram
  FCGC 0x116, 0x0CB ;  2  cp_x_fillspan_dashed
  FCGC 0x117, 0x054 ;  2  cp_x_circle
  FCGC 0x118, 0x114 ;  3  cp_move_i
  FCGC 0x119, 0x118 ;  3  cp_rmove_i
  FCGC 0x11A, 0x11C ;  3  cp_pmv_i
  FCGC 0x11B, 0x08D ;  3  cp_scale
  FCGC 0x11C, 0x12F ;  4  cp_scrmask
  FCGC 0x11D, 0x0C2 ;  4  cp_x_load_dash
  FCGC 0x11E, 0x106 ;  5  cp_surfstrip
  FCGC 0x11F, 0x0E6 ;  6  cp_x_wid
  FCGC 0x120, 0x049 ;  7  cp_bgnpolygon_cv6f
  FCGC 0x121, 0x045 ;  8  cp_bgnpolygon_v4d
  FCGC 0x122, 0x189 ;  8  cp_rectcopy_p
  FCGC 0x123, 0x0D9 ;  8  cp_x_rect4
  FCGC 0x124, 0x0CF ;  9  cp_x_ppoint8
  FCGC 0x125, 0x17E ; 10  cp_rectwrite
  FCGC 0x126, 0x0DA ; 12  cp_opengl_teximage_0
  FCGC 0x127, 0x0B2 ; 15  cp_opengl_push_current_raster
  FCGC 0x129, 0x0D3 ; 16  cp_x_segment8
  FCGC 0x12A, 0x134 ; 17
  FCGC 0x12B, 0x0BD ; 18
  FCGC 0x12C, 0x18A ; 19  cp_lrectwrite_f
  FCGC 0x12D, 0x0C0 ; 27  cp_x_load_gc
  FCGC 0x12E, 0x06D ; 30  cp_texturing
  FCGC 0x12F, 0x162 ; 32  cp_xlatetableentries
  FCGC 0x130, 0x0E8 ;  1  cp_x_cmap
  FCGC 0x131, 0x087 ;  1  cp_opengl_clear
  FCGC 0x132, 0x0BF ;  2  cp_opengl_hint
  FCGC 0x133, 0x0A3 ;  1
  FCGC 0x134, 0x0A6 ;  3  cp_opengl_stencil_op
  FCGC 0x135, 0x0F9 ;  4  cp_opengl_rectf
  FCGC 0x136, 0x0ED ;  1  cp_bgnloadcursor
  FCGC 0x137, 0x0A8 ;  5  cp_opengl_fogi
  FCGC 0x138, 0x160 ; 26  cp_framebuffertextureload
  FCGC 0x139, 0x15F ;  1  cp_nocopytextureload
  FCGC 0x13A, 0x1C2 ;  1  cp_x_text_init
  FCGC 0x13B, 0x043 ;  2  cp_bgnpolygon_v3s_ua
  FCGC 0x13C, 0x0A5 ;  3  cp_opengl_stencil_func
  FCGC 0x13D, 0x0FA ;  4  cp_opengl_recti
  FCGC 0x13E, 0x0BC ;  3  cp_opengl_feedback_drawother
  FCGC 0x13F, 0x132 ;  1  cp_lighting
  FCGC 0x141, 0x03C ;  2  cp_bgnpolygon_v2i
  FCGC 0x142, 0x041 ;  3  cp_bgnpolygon_v3i
  FCGC 0x143, 0x1B7 ;  1  cp_start_stats
  FCGC 0x144, 0x138 ;  2  cp_face
  FCGC 0x145, 0x169 ;  2  cp_texgen_enab
  FCGC 0x146, 0x154 ;  6  cp_fogdef
  FCGC 0x147, 0x006 ;  1  cp_bgnqstrip  (S)
  FCGC 0x148, 0x044 ;  4  cp_bgnpolygon_v4f
  FCGC 0x149, 0x13C ;  1  cp_polymode
  FCGC 0x14A, 0x002 ;  1  cp_bgnline  (S)
  FCGC 0x14B, 0x149 ;  1  cp_pick
  FCGC 0x14C, 0x0A9 ;  1  cp_linewidth
  FCGC 0x14D, 0x14F ;  1  cp_bufconfig
  FCGC 0x14E, 0x16F ;  1  cp_getvmatrix
  FCGC 0x14F, 0x17A ;  1  cp_pattern
  FCGC 0x150, 0x1A1 ;  1  cp_getscrbox
  FCGC 0x151, 0x0C4 ;  1  cp_x_select_stipple
  FCGC 0x152, 0x100 ;  1  cp_wmpack
  FCGC 0x153, 0x128 ;  1  cp_rotatey
  FCGC 0x154, 0x181 ;  2  cp_readpixels
  FCGC 0x155, 0x192 ;  2  cp_minmax
  FCGC 0x156, 0x09A ;  2  cp_opengl_alpha_func
  FCGC 0x158, 0x115 ;  3  cp_draw_f
  FCGC 0x159, 0x119 ;  3  cp_rdraw_f
  FCGC 0x15A, 0x11D ;  3  cp_rpmv_f
  FCGC 0x15B, 0x14B ;  3  cp_auxplanes
  FCGC 0x15C, 0x096 ;  4  cp_blendcolor
  FCGC 0x15D, 0x0C6 ;  4  cp_x_cliprect
  FCGC 0x15E, 0x112 ;  5  cp_eval_data5f
  FCGC 0x160, 0x04A ;  7  cp_bgnpolygon_nv6f
  FCGC 0x161, 0x136 ;  8  cp_lmodel
  FCGC 0x162, 0x196 ;  8  cp_gpi_rectread_p
  FCGC 0x163, 0x0DC ;  8  cp_x_fillrect4
  FCGC 0x164, 0x0E0 ;  9  cp_x_drawmonoimage
  FCGC 0x165, 0x188 ; 10  cp_rectcopy_f
  FCGC 0x166, 0x15E ; 12  cp_textureload
  FCGC 0x168, 0x06B ; 16  cp_loadmatrix
  FCGC 0x169, 0x0DE ; 16  cp_x_fillbox4
  FCGC 0x16A, 0x145 ; 17  cp_multisample_pattern
  FCGC 0x16C, 0x18C ; 19  cp_lrectproc_f
  FCGC 0x16F, 0x164 ; 32  cp_bicubictableentriesone
  FCGC 0x171, 0x08A ;  1  cp_opengl_clear_stencil
  FCGC 0x172, 0x0A2 ;  2  cp_opengl_blend_func
  FCGC 0x173, 0x12C ;  1  cp_opengl_get_pixel_map
  FCGC 0x174, 0x0D7 ;  3  cp_opengl_texparameter
  FCGC 0x175, 0x1D3 ;  4  cp_fastsphere_data
  FCGC 0x176, 0x0CD ;  1  cp_x_point
  FCGC 0x177, 0x13E ;  5  cp_zbuffer
  FCGC 0x179, 0x0B6 ;  1  cp_opengl_passthrough
  FCGC 0x17A, 0x0EF ;  1  cp_odmawc
  FCGC 0x17B, 0x047 ;  2  cp_bgnpolygon_v4s
  FCGC 0x17C, 0x07C ;  3  cp_opengl_get_light
  FCGC 0x17D, 0x0A4 ;  4  cp_opengl_color_mask
  FCGC 0x17E, 0x12B ;  3
  FCGC 0x17F, 0x133 ;  1  cp_unbind_backmaterial
  FCGC 0x180, 0x1FF ;  1  cp_feed_cp_from_gef
  FCGC 0x181, 0x03E ;  2  cp_bgnpolygon_v2s_ua
  FCGC 0x182, 0x048 ;  3  cp_bgnpolygon_v4s_ua
  FCGC 0x183, 0x1BF ;  1  cp_eval_data1f
  FCGC 0x184, 0x141 ;  2  cp_blendfunction
  FCGC 0x185, 0x177 ;  2  cp_endstring
  FCGC 0x186, 0x16A ;  6  cp_texgen_def
  FCGC 0x187, 0x007 ;  1  cp_eval_bgntmesh  (S)
  FCGC 0x188, 0x046 ;  4  cp_bgnpolygon_v4i
  FCGC 0x189, 0x13D ;  1  cp_resetls
  FCGC 0x18A, 0x003 ;  1  cp_bgnclosedline  (S)
  FCGC 0x18B, 0x14A ;  1  cp_displacepixel
  FCGC 0x18C, 0x0AA ;  1  cp_pntwidth
  FCGC 0x18D, 0x163 ;  1  cp_sendxlatetable
  FCGC 0x18E, 0x170 ;  1  cp_getpmatrix
  FCGC 0x18F, 0x198 ;  1  cp_passthrough
  FCGC 0x190, 0x10C ;  1  cp_nop
  FCGC 0x191, 0x0C5 ;  1  cp_x_select_dash
  FCGC 0x192, 0x082 ;  1  cp_writemask
  FCGC 0x193, 0x129 ;  1  cp_rotatez
  FCGC 0x194, 0x182 ;  2  cp_readrgb
  FCGC 0x195, 0x193 ;  2  cp_getminmax
  FCGC 0x196, 0x0D0 ;  2  cp_x_dot
  FCGC 0x198, 0x116 ;  3  cp_draw_i
  FCGC 0x199, 0x11A ;  3  cp_rdraw_i
  FCGC 0x19A, 0x11E ;  3  cp_rpmv_i
  FCGC 0x19B, 0x174 ;  3  cp_setcpos
  FCGC 0x19C, 0x173 ;  4  cp_cmov
  FCGC 0x19D, 0x0DD ;  4  cp_x_fillbox
  FCGC 0x19E, 0x093 ;  5  cp_userclip_def
  FCGC 0x19F, 0x079 ;  6  cp_opengl_lightf
  FCGC 0x1A0, 0x12E ;  7  cp_viewport
  FCGC 0x1A1, 0x10E ;  8  cp_setup_evaluator2
  FCGC 0x1A2, 0x197 ;  8  cp_gpi_rectcopy_p
  FCGC 0x1A3, 0x1D7 ;  8  cp_opengl_rotated
  FCGC 0x1A4, 0x0E1 ;  9  cp_x_imagetext
  FCGC 0x1A5, 0x0AF ; 10  cp_opengl_character_unpack
  FCGC 0x1A8, 0x06C ; 16  cp_multmatrix
  FCGC 0x1A9, 0x1E3 ; 16  cp_checkpipesync16
  FCGC 0x1AF, 0x165 ; 32  cp_bicubictableentriestwo
  FCGC 0x1B0, 0x0C1 ;  1  cp_x_load_stipple
  FCGC 0x1B1, 0x089 ;  1  cp_opengl_clear_depth
  FCGC 0x1B2, 0x0F3 ;  2  cp_opengl_rp2f
  FCGC 0x1B3, 0x1ED ;  1  cp_opengl_get_polygon_stipple
  FCGC 0x1B4, 0x0B5 ;  3  cp_opengl_pixelmap_setup
  FCGC 0x1B5, 0x1D4 ;  4  cp_fastsphere_color
  FCGC 0x1B6, 0x1CC ;  1  cp_fastsphere_mode
  FCGC 0x1B7, 0x175 ;  5  cp_character
  FCGC 0x1B9, 0x0BB ;  1  cp_opengl_feedback_type
  FCGC 0x1BB, 0x10F ;  2  cp_eval_data2f
  FCGC 0x1BC, 0x07D ;  3  cp_opengl_get_material
  FCGC 0x1BD, 0x0AE ;  4  cp_opengl_character
  FCGC 0x1BE, 0x097 ;  3
  FCGC 0x1BF, 0x135 ;  1  cp_unbind_light
  FCGC 0x1C1, 0x042 ;  2  cp_bgnpolygon_v3s
  FCGC 0x1C2, 0x113 ;  3  cp_move_f
  FCGC 0x1C3, 0x0F2 ;  1  cp_opengl_read_buffer
  FCGC 0x1C4, 0x146 ;  2  cp_afunction
  FCGC 0x1C5, 0x178 ;  2  cp_lstipple
  FCGC 0x1C6, 0x180 ;  6  cp_rectread
  FCGC 0x1C7, 0x03D ;  1  cp_bgnpolygon_v2s
  FCGC 0x1C8, 0x111 ;  4  cp_eval_data4f
  FCGC 0x1C9, 0x084 ;  1  cp_swritemask
  FCGC 0x1CA, 0x004 ;  1  cp_bgnpolygon
  FCGC 0x1CB, 0x14E ;  1  cp_acbufsize
  FCGC 0x1CC, 0x107 ;  1  cp_mspntshape
  FCGC 0x1CD, 0x166 ;  1  cp_sendbicubictableone
  FCGC 0x1CE, 0x171 ;  1  cp_gettmatrix
  FCGC 0x1CF, 0x0B7 ;  1  cp_initnames
  FCGC 0x1D0, 0x1C1 ;  1  cp_x_monoimage_init
  FCGC 0x1D1, 0x0E9 ;  1  cp_x_endcmap
  FCGC 0x1D2, 0x083 ;  1  cp_zwritemask
  FCGC 0x1D3, 0x08E ;  1  cp_pushmatrix
  FCGC 0x1D4, 0x184 ;  2  cp_rectzoom
  FCGC 0x1D5, 0x194 ;  2  cp_initpixelmap
  FCGC 0x1D6, 0x0D2 ;  2  cp_x_segment
  FCGC 0x1D7, 0x0F0 ;  2  cp_odmadata
  FCGC 0x1D8, 0x117 ;  3  cp_rmove_f
  FCGC 0x1D9, 0x11B ;  3  cp_pmv_f
  FCGC 0x1DA, 0x110 ;  3  cp_eval_data3f
  FCGC 0x1DB, 0x19E ;  3  cp_load_pgs_reg_field
  FCGC 0x1DC, 0x0F7 ;  4  cp_opengl_rp4f
  FCGC 0x1DD, 0x0E3 ;  4  cp_x_glyph_backrect
  FCGC 0x1DE, 0x1C0 ;  5  cp_x_xinit
  FCGC 0x1DF, 0x07F ;  6  cp_opengl_lighti
  FCGC 0x1E0, 0x0E4 ;  7  cp_x_glyph
  FCGC 0x1E1, 0x152 ;  8  cp_rgbrange
  FCGC 0x1E2, 0x1A2 ;  8  cp_loadbanks
  FCGC 0x1E3, 0x102 ;  8
  FCGC 0x1E4, 0x0E2 ;  9  cp_x_polytext
  FCGC 0x1E6, 0x183 ; 12  cp_do_read
  FCGC 0x1E7, 0x155 ; 15  cp_fogspline
  FCGC 0x1E8, 0x125 ; 16  cp_fast64x64_subtexload
  FCGC 0x1E9, 0x1F4 ; 16  cp_fast64x64_subtexload_abgr
  FCGC 0x1EE, 0x18E ; 30  cp_convolve
  FCGC 0x1F0, 0x09B ;  1  cp_opengl_cull_face
  FCGC 0x1F1, 0x159 ;  1  cp_linesmooth
  FCGC 0x1F2, 0x0F4 ;  2  cp_opengl_rp2i
  FCGC 0x1F3, 0x1EE ;  1  cp_opengl_get_current
  FCGC 0x1F4, 0x0AC ;  3  cp_opengl_texgen3
  FCGC 0x1F5, 0x090 ;  4  cp_opengl_rotatef
  FCGC 0x1F6, 0x0A1 ;  1  cp_opengl_logic_op
  FCGC 0x1F7, 0x1B9 ;  5  cp_setup_evaluator1
  FCGC 0x1F9, 0x0B0 ;  1  cp_opengl_beginstring
  FCGC 0x1FB, 0x086 ;  2  cp_acbuf
  FCGC 0x1FC, 0x07E ;  3  cp_opengl_get_tex_gen
  FCGC 0x1FD, 0x122 ;  4  cp_opengl_config
  FCGC 0x1FE, 0x123 ;  3
  FCGC 0x301, 0x301 ;  2  cp_init_cp
  FCGC 0x302, 0x302 ;  3  cp_init_ge
  FCGC 0x304, 0x339 ;  2
  FCGC 0x308, 0x308 ;  4  cp_checkpipesync
  FCGC 0x309, 0x32A ;  1  cp_passcmd
  FCGC 0x30A, 0x300 ;  1  cp_privmode
  FCGC 0x30B, 0x32E ;  1  cp_passdefcmd
  FCGC 0x312, 0x316 ;  1  cp_act_context
  FCGC 0x313, 0x322 ;  1  cp_tbus_out
  FCGC 0x318, 0x30E ;  3  cp_light_setup
  FCGC 0x319, 0x31A ;  3  cp_store_context
  FCGC 0x320, 0x30B ;  7  cp_kcomm_setup
  FCGC 0x327, 0x303 ; 15  cp_ge_bootstrap
  FCGC 0x32B, 0x305 ; 18  cp_ge_load
  FCGC 0x32F, 0x318 ; 32  cp_act_current_context
  FCGC 0x341, 0x31C ;  2  cp_setscreensize
  FCGC 0x342, 0x30A ;  3  cp_gef_intr
  FCGC 0x343, 0x304 ;  1  cp_ge_goto
  FCGC 0x347, 0x327 ;  1  cp_passdata
  FCGC 0x348, 0x31E ;  4  cp_dispmode
  FCGC 0x349, 0x32B ;  1  cp_passallcmd
  FCGC 0x34B, 0x32F ;  1  cp_passcntr0
  FCGC 0x352, 0x309 ;  1  cp_ge_page
  FCGC 0x353, 0x323 ;  1  cp_geincr
  FCGC 0x358, 0x311 ;  3  cp_start_pickfeed
  FCGC 0x359, 0x320 ;  3  cp_ge_pagekey
  FCGC 0x36F, 0x31B ; 32  cp_load_context
  FCGC 0x381, 0x3FD ;  2  cp_soft_end_activate
  FCGC 0x382, 0x30C ;  3  cp_rdata_setup
  FCGC 0x387, 0x328 ;  1  cp_passdatan
  FCGC 0x389, 0x32C ;  1  cp_passdefpixcmd
  FCGC 0x38A, 0x313 ;  1  cp_init_context
  FCGC 0x38B, 0x3FE ;  1  cp_soft_end_fifo
  FCGC 0x392, 0x30F ;  1  cp_ge_pageload
  FCGC 0x393, 0x324 ;  1  cp_loop
  FCGC 0x398, 0x312 ;  3  cp_finish_pickfeed
  FCGC 0x399, 0x399 ;  3  cp_fcg_war_3
  FCGC 0x3AF, 0x31D ; 32  cp_validateclip
  FCGC 0x3C1, 0x3C1 ;  2  cp_fcg_war_2
  FCGC 0x3C2, 0x30D ;  3  cp_klight_setup
  FCGC 0x3C7, 0x329 ;  1  cp_passdataw
  FCGC 0x3C9, 0x32D ;  1  cp_passpixcnt
  FCGC 0x3CA, 0x314 ;  1  cp_switch_context
  FCGC 0x3CB, 0x3CB ;  1  cp_fcg_war_1
  FCGC 0x3D2, 0x31F ;  1  cp_retrace_seqid
  FCGC 0x3D3, 0x325 ;  1  cp_geptr_ctl
  FCGC 0x3D8, 0x317 ;  3  cp_pixel_restore
  FCGC 0x3D9, 0x337 ;  3
  FCGC 0x3E9, 0x332 ; 16  cp_indir
  FCGC 0x3EA, 0x330 ; 17  cp_intr_idma
  FCGC 0x3EC, 0x321 ; 19  cp_tbus_in
  FCGC 0x3ED, 0x319 ; 27  cp_act_cp_context
  FCGC 0x3EE, 0x315 ; 30  cp_deact_context
  FCGC 0x3EF, 0x326 ; 32  cp_load_pb
