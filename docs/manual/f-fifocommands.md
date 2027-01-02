# Appendix F. FIFO Commands

<!-- ix command: list of all; FIFO: commands -->
This appendix lists the commands that programs, the X server and the kernel store in the FIFO of the
pipe. It contains these sections:

* [“Reading the Tables”](#reading-the-tables)
* [“User Commands u.lo”](#user-commands-ulo)
* [“User Commands u.hi”](#user-commands-uhi)
* [“Kernel Commands”](#kernel-commands)
* [“Other Commands”](#other-commands)
* [“Numbers of RealityEngine²”](#numbers-of-realityengine²)

[Chapter 14, “The Command Set”](14-commands.md) explains the commands by subject, with the meaning
of their data words. [Appendix C, “Geometry Engine Commands”](c-gecommands.md) lists the commands
that the Command Processor sends to the Geometry Engines.

## Reading the Tables

The tables are ordered by the number of the command on the MP Bus. The columns have the following
meanings:

* *MP Bus* is the number on RealityEngine: `u` for the user FIFO or `p` for the privileged FIFO,
  `lo` or `hi` for the half of the region, and the number in the region.
* *RE²* is the number on RealityEngine² and VTX.
* *Words* is the number of data words. In an entry such as 9 + *w*<sub>6</sub>, data words follow
  the fixed part, and word 6 of the fixed part contains their number. The first word is word 0. A
  plus sign alone means that the length depends on other words. Two numbers separated by a semicolon
  belong to different releases or to the two kinds of pipe.
* *Name* is the name in the header file *fcg_xcpcmds.h*, without the prefix `cp_`. A dash means that
  the file does not contain the command, because it was added later or exists only on the MP Bus.
* *Function* tells what the command does. A name in bold is a GL function that sends the command,
  and *X:* marks the commands of the X server. The word *floating-point* means 32-bit numbers. A
  name such as **glTexGen()** stands for all versions of the function.

Commands with the letters `s_ua` take 16-bit integers from an address that is not a multiple of
four. The first halfword of the data is then not used.

The tables are valid from IRIX 5.3 on. `u.hi 01`–`03`, `21`–`23`, `26`, `2A`, `2B` and `p.hi 39`
were added in IRIX 6.1 and in patch 154 for IRIX 5.3, and `u.hi 2C` in IRIX 6.2 and in patch 918. On
RealityEngine², three commands had other numbers before: `opengl_config` 0x1FD in IRIX 5.3, and
0x128 in IRIX 6.1 and with patch 154; `opengl_validate_bank` 0x303 in IRIX 5.3; and `drawmode` 0x073
in IRIX 6.1 and with patch 154.

## User Commands `u.lo`

[Table F-1](#tab-fifo-ulo) lists the commands of the lower half of the user FIFO region: primitives,
vertices, OpenGL, and the X server.

<!-- table w=45,42,48,141,* wide tight -->
<a id="tab-fifo-ulo"></a>**Table F-1** User Commands `u.lo`

| MP Bus | RE² | Words | Name | Function |
|---|---|---|---|---|
| `u.lo 00` | – | – | `data` | Not a command: further data words |
| `u.lo 01` | 0x10A | 1 | `bgnpoint` | Begins points (**bgnpoint()**) |
| `u.lo 02` | 0x14A | 1 | `bgnline` | Begins a line strip (**bgnline()**) |
| `u.lo 03` | 0x18A | 1 | `bgnclosedline` | Begins a loop (**bgnclosedline()**, **rect()**) |
| `u.lo 04` | 0x1CA | 1 | `bgnpolygon` | Begins a polygon (**bgnpolygon()**, **rectf()**) |
| `u.lo 05` | 0x107 | 1 | `bgntmesh` | Begins a triangle strip (**bgntmesh()**) |
| `u.lo 06` | 0x147 | 1 | `bgnqstrip` | Begins a quadrilateral strip (**bgnqstrip()**) |
| `u.lo 07` | 0x187 | 1 | `eval_bgntmesh` | Begins a triangle strip of an evaluated surface |
| `u.lo 08` | 0x007 | 1 | `end` | Ends the primitive (**endpoint()** and others, **glEnd()**) |
| `u.lo 09` | 0x047 | 1 | `swaptmesh` | Exchanges the last two vertices (**swaptmesh()**) |
| `u.lo 0A` | 0x001 | 2 | `v2f` | Vertex: 2 floating-point |
| `u.lo 0B` | 0x008 | 4 | `v2d` | Vertex: 2 double-precision |
| `u.lo 0C` | 0x041 | 2 | `v2i` | Vertex: 2 integer |
| `u.lo 0D` | 0x087 | 1 | `v2s` | Vertex: 2 16-bit |
| `u.lo 0E` | 0x081 | 2 | `v2s_ua` | Vertex: 2 16-bit, second halfword first |
| `u.lo 0F` | 0x002 | 3 | `v3f` | Vertex: 3 floating-point |
| `u.lo 10` | 0x006 | 6 | `v3d` | Vertex: 3 double-precision |
| `u.lo 11` | 0x042 | 3 | `v3i` | Vertex: 3 integer |
| `u.lo 12` | 0x0C1 | 2 | `v3s` | Vertex: 3 16-bit |
| `u.lo 13` | 0x0F2 | 2 | `v3s_ua` | Vertex: 3 16-bit, second halfword first |
| `u.lo 14` | 0x048 | 4 | `v4f` | Vertex: 4 floating-point |
| `u.lo 15` | 0x021 | 8 | `v4d` | Vertex: 4 double-precision |
| `u.lo 16` | 0x088 | 4 | `v4i` | Vertex: 4 integer |
| `u.lo 17` | 0x03B | 2 | `v4s` | Vertex: 4 16-bit |
| `u.lo 18` | 0x082 | 3 | `v4s_ua` | Vertex: 4 16-bit, second halfword first |
| `u.lo 19` | 0x0C2 | 3 | `n3f` | Normal: 3 floating-point |
| `u.lo 1A` | 0x018 | 3 | `c3f` | Color: 3 floating-point |
| `u.lo 1B` | 0x058 | 3 | `c3i` | Color: 3 integer |
| `u.lo 1C` | 0x07B | 2 | `c3s` | Color: 3 16-bit |
| `u.lo 1D` | 0x0BB | 2 | `c3s_ua` | Color: 3 16-bit, second halfword first |
| `u.lo 1E` | 0x0C8 | 4 | `c4f` | Color: 4 floating-point |
| `u.lo 1F` | 0x01C | 4 | `c4i` | Color: 4 integer |
| `u.lo 20` | 0x004 | 2 | `c4s` | Color: 4 16-bit |
| `u.lo 21` | 0x098 | 3 | `c4s_ua` | Color: 4 16-bit, second halfword first |
| `u.lo 22` | 0x0C7 | 1 | `cpack` | Color, 8 bits a component in one word (**cpack()**) |
| `u.lo 23` | 0x03F | 1 | `color` | Color index, integer (**color()**) |
| `u.lo 24` | 0x07F | 1 | `colorf` | Color index, floating-point (**colorf()**) |
| `u.lo 25` | 0x020 | 7 | `cv6f` | Color and vertex, 7 words |
| `u.lo 26` | 0x060 | 7 | `nv6f` | Normal and vertex, 7 words |
| `u.lo 27` | 0x05C | 4 | `t4f` | Texture coordinates: 4 floating-point |
| `u.lo 28` | 0x061 | 8 | `t4d` | Texture coordinates: 4 double-precision |
| `u.lo 29` | 0x09C | 4 | `t4i` | Texture coordinates: 4 integer |
| `u.lo 2A` | 0x044 | 2 | `t4s` | Texture coordinates: 4 16-bit |
| `u.lo 2B` | 0x0D8 | 3 | `t4s_ua` | Texture coordinates: 4 16-bit, second halfword first |
| `u.lo 2C` | 0x019 | 3 | `t3f` | Texture coordinates: 3 floating-point |
| `u.lo 2D` | 0x046 | 6 | `t3d` | Texture coordinates: 3 double-precision |
| `u.lo 2E` | 0x059 | 3 | `t3i` | Texture coordinates: 3 integer |
| `u.lo 2F` | 0x084 | 2 | `t3s` | Texture coordinates: 3 16-bit |
| `u.lo 30` | 0x0C4 | 2 | `t3s_ua` | Texture coordinates: 3 16-bit, second halfword first |
| `u.lo 31` | 0x005 | 2 | `t2f` | Texture coordinates: 2 floating-point |
| `u.lo 32` | 0x0DC | 4 | `t2d` | Texture coordinates: 2 double-precision |
| `u.lo 33` | 0x045 | 2 | `t2i` | Texture coordinates: 2 integer |
| `u.lo 34` | 0x0BF | 1 | `t2s` | Texture coordinates: 2 16-bit |
| `u.lo 35` | 0x085 | 2 | `t2s_ua` | Texture coordinates: 2 16-bit, second halfword first |
| `u.lo 36` | 0x0F3 | 1 | `t1f` | Texture coordinates: 1 floating-point |
| `u.lo 37` | 0x0C5 | 2 | `t1d` | Texture coordinates: 1 double-precision |
| `u.lo 38` | 0x04A | 1 | `t1i` | Texture coordinates: 1 integer |
| `u.lo 39` | 0x014 | 2 | `e2f` | Vertex from evaluators: 2 floating-point |
| `u.lo 3A` | 0x101 | 2 | `bgnpolygon_v2f` | `bgnpolygon` and first vertex: 2 floating-point |
| `u.lo 3B` | 0x108 | 4 | `bgnpolygon_v2d` | `bgnpolygon` and first vertex: 2 double-precision |
| `u.lo 3C` | 0x141 | 2 | `bgnpolygon_v2i` | `bgnpolygon` and first vertex: 2 integer |
| `u.lo 3D` | 0x1C7 | 1 | `bgnpolygon_v2s` | `bgnpolygon` and first vertex: 2 16-bit |
| `u.lo 3E` | 0x181 | 2 | `bgnpolygon_v2s_ua` | `bgnpolygon` and first vertex: 2 16-bit, second halfword first |
| `u.lo 3F` | 0x102 | 3 | `bgnpolygon_v3f` | `bgnpolygon` and first vertex: 3 floating-point |
| `u.lo 40` | 0x106 | 6 | `bgnpolygon_v3d` | `bgnpolygon` and first vertex: 3 double-precision |
| `u.lo 41` | 0x142 | 3 | `bgnpolygon_v3i` | `bgnpolygon` and first vertex: 3 integer |
| `u.lo 42` | 0x1C1 | 2 | `bgnpolygon_v3s` | `bgnpolygon` and first vertex: 3 16-bit |
| `u.lo 43` | 0x13B | 2 | `bgnpolygon_v3s_ua` | `bgnpolygon` and first vertex: 3 16-bit, second halfword first |
| `u.lo 44` | 0x148 | 4 | `bgnpolygon_v4f` | `bgnpolygon` and first vertex: 4 floating-point |
| `u.lo 45` | 0x121 | 8 | `bgnpolygon_v4d` | `bgnpolygon` and first vertex: 4 double-precision |
| `u.lo 46` | 0x188 | 4 | `bgnpolygon_v4i` | `bgnpolygon` and first vertex: 4 integer |
| `u.lo 47` | 0x17B | 2 | `bgnpolygon_v4s` | `bgnpolygon` and first vertex: 4 16-bit |
| `u.lo 48` | 0x182 | 3 | `bgnpolygon_v4s_ua` | `bgnpolygon` and first vertex: 4 16-bit, second halfword first |
| `u.lo 49` | 0x120 | 7 | `bgnpolygon_cv6f` | `bgnpolygon` and first `cv6f` |
| `u.lo 4A` | 0x160 | 7 | `bgnpolygon_nv6f` | `bgnpolygon` and first `nv6f` |
| `u.lo 4B` | 0x02B | 18 | `material` | Binds a material (**lmbind()**) |
| `u.lo 4C` | 0x06B | 18 | `backmaterial` | Binds a material for the back side |
| `u.lo 4D` | 0x08A | 1 | `lmcolor` | Lets the color change the material (**lmcolor()**) |
| `u.lo 4E` | 0x099 | 3 | `pdr_f` | Next point of a filled polygon, floating-point (**pdr()**) |
| `u.lo 4F` | 0x0D9 | 3 | `pdr_i` | Same, integer (**pdri()**) |
| `u.lo 50` | 0x01A | 3 | `rpdr_f` | Same, relative (**rpdr()**) |
| `u.lo 51` | 0x05A | 3 | `rpdr_i` | Same, relative, integer (**rpdri()**) |
| `u.lo 52` | 0x0CA | 1 | `pclos` | Closes the polygon (**pclos()**) |
| `u.lo 53` | 0x0D6 | 2 | `x_circlepat` | X: loads the pattern of a small circle |
| `u.lo 54` | 0x117 | 2 | `x_circle` | X: draws the circle |
| `u.lo 56` | 0x057 | 2 | `opengl_color_material` | **glColorMaterial()** |
| `u.lo 57` | 0x00A | 1 | `opengl_points` | **glBegin**(`GL_POINTS`) |
| `u.lo 58` | 0x00B | 1 | `opengl_lines` | **glBegin**(`GL_LINES`) |
| `u.lo 59` | 0x00C | 1 | `opengl_line_loop` | **glBegin**(`GL_LINE_LOOP`) |
| `u.lo 5A` | 0x00D | 1 | `opengl_line_strip` | **glBegin**(`GL_LINE_STRIP`) |
| `u.lo 5B` | 0x00E | 1 | `opengl_triangles` | **glBegin**(`GL_TRIANGLES`) |
| `u.lo 5C` | 0x00F | 1 | `opengl_triangle_strip` | **glBegin**(`GL_TRIANGLE_STRIP`) |
| `u.lo 5D` | 0x010 | 1 | `opengl_triangle_fan` | **glBegin**(`GL_TRIANGLE_FAN`) |
| `u.lo 5E` | 0x011 | 1 | `opengl_quads` | **glBegin**(`GL_QUADS`) |
| `u.lo 5F` | 0x012 | 1 | `opengl_quad_strip` | **glBegin**(`GL_QUAD_STRIP`) |
| `u.lo 60` | 0x013 | 1 | `opengl_polygon` | **glBegin**(`GL_POLYGON`) |
| `u.lo 61` | 0x0BE | 3 | `opengl_c3b` | Color (**glColor()**): 3 8-bit signed |
| `u.lo 62` | 0x0FD | 4 | `opengl_c4b` | Color (**glColor()**): 4 8-bit signed |
| `u.lo 63` | 0x0F4 | 3 | `opengl_c3i` | Color (**glColor()**): 3 integer |
| `u.lo 64` | 0x0B5 | 4 | `opengl_c4i` | Color (**glColor()**): 4 integer |
| `u.lo 65` | 0x03C | 3 | `opengl_c3ui` | Color (**glColor()**): 3 unsigned integer |
| `u.lo 66` | 0x0F5 | 4 | `opengl_c4ui` | Color (**glColor()**): 4 unsigned integer |
| `u.lo 67` | 0x07C | 3 | `opengl_c3s` | Color (**glColor()**): 3 16-bit |
| `u.lo 68` | 0x03D | 4 | `opengl_c4s` | Color (**glColor()**): 4 16-bit |
| `u.lo 69` | 0x0BC | 3 | `opengl_c3us` | Color (**glColor()**): 3 16-bit unsigned |
| `u.lo 6A` | 0x07D | 4 | `opengl_c4us` | Color (**glColor()**): 4 16-bit unsigned |
| `u.lo 6B` | 0x168 | 16 | `loadmatrix` | Replaces the matrix (**loadmatrix()**, **glLoadMatrix()**) |
| `u.lo 6C` | 0x1A8 | 16 | `multmatrix` | Multiplies the matrix (**multmatrix()**, **glMultMatrix()**) |
| `u.lo 6D` | 0x12E | 30 | `texturing` | Turns on a texture and loads its registers |
| `u.lo 6E` | 0x0FC | 3 | `opengl_n3f` | Normal (**glNormal3()**): 3 floating-point |
| `u.lo 6F` | 0x03E | 3 | `opengl_n3i` | Normal (**glNormal3()**): 3 integer |
| `u.lo 70` | 0x003 | 1 | `opengl_color` | **glIndexi()** |
| `u.lo 71` | 0x043 | 1 | `opengl_colorf` | **glIndexf()** |
| `u.lo 72` | 0x07E | 3 | `opengl_c3f` | Color (**glColor()**): 3 floating-point |
| `u.lo 73` | 0x0BD | 4 | `opengl_c4f` | Color (**glColor()**): 4 floating-point |
| `u.lo 74` | 0x0FE | 3 | `opengl_c3ub` | Color (**glColor()**): 3 8-bit |
| `u.lo 75` | 0x075 | 4 | `opengl_c4ub` | Color (**glColor()**): 4 8-bit |
| `u.lo 76` | 0x083 | 1 | `e1f` | Vertex from evaluators: 1 floating-point |
| `u.lo 77` | 0x01F | 6 | `opengl_materialf` | **glMaterialfv()** |
| `u.lo 78` | 0x05F | 6 | `opengl_materiali` | **glMaterialiv()** |
| `u.lo 79` | 0x19F | 6 | `opengl_lightf` | **glLightfv()** |
| `u.lo 7A` | 0x0DB | 3 | `opengl_n3s` | Normal (**glNormal3()**): 3 16-bit |
| `u.lo 7B` | 0x034 | 3 | `opengl_n3b` | Normal (**glNormal3()**): 3 8-bit signed |
| `u.lo 7C` | 0x17C | 3 | `opengl_get_light` | **glGetLight()** |
| `u.lo 7D` | 0x1BC | 3 | `opengl_get_material` | **glGetMaterial()** |
| `u.lo 7E` | 0x1FC | 3 | `opengl_get_tex_gen` | **glGetTexGen()** |
| `u.lo 7F` | 0x1DF | 6 | `opengl_lighti` | **glLightiv()** |
| `u.lo 80` | 0x05E | 5 | `opengl_light_modelf` | **glLightModelfv()** |
| `u.lo 81` | 0x09E | 5 | `opengl_light_modeli` | **glLightModeliv()** |
| `u.lo 82` | 0x192 | 1 | `writemask` | Color write mask (**writemask()**, **glIndexMask()**) |
| `u.lo 83` | 0x1D2 | 1 | `zwritemask` | Depth write mask (**zwritemask()**, **glDepthMask()**) |
| `u.lo 84` | 0x1C9 | 1 | `swritemask` | Stencil write mask (**swritemask()**, **glStencilMask()**) |
| `u.lo 85` | 0x09A | 3 | `clear` | Clears color, depth, stencil or samples (**clear()**, **czclear()**) |
| `u.lo 86` | 0x1FB | 2 | `acbuf` | Accumulation buffer (**acbuf()**, **glAccum()**) |
| `u.lo 87` | 0x131 | 1 | `opengl_clear` | **glClear()** |
| `u.lo 88` | 0x01E | 5 | `opengl_clear_data` | **glClearColor()**, **glClearAccum()**, **glClearIndex()** |
| `u.lo 89` | 0x1B1 | 1 | `opengl_clear_depth` | **glClearDepth()** |
| `u.lo 8A` | 0x171 | 1 | `opengl_clear_stencil` | **glClearStencil()** |
| `u.lo 8B` | 0x092 | 1 | `mmode` | Selects a matrix (**mmode()**, **glMatrixMode()**) |
| `u.lo 8C` | 0x0DA | 3 | `translate` | Moves (**translate()**, **glTranslate()**) |
| `u.lo 8D` | 0x11B | 3 | `scale` | Scales (**scale()**, **glScale()**) |
| `u.lo 8E` | 0x1D3 | 1 | `pushmatrix` | Saves the matrix (**pushmatrix()**, **glPushMatrix()**) |
| `u.lo 8F` | 0x10D | 1 | `popmatrix` | Restores the matrix (**popmatrix()**, **glPopMatrix()**) |
| `u.lo 90` | 0x1F5 | 4 | `opengl_rotatef` | **glRotatef()** |
| `u.lo 91` | 0x035 | 4 | `opengl_viewport` | **glViewport()** |
| `u.lo 92` | 0x0B2 | 2 | `opengl_depth_range` | **glDepthRange()** |
| `u.lo 93` | 0x19E | 5 | `userclip_def` | Clipping plane (**clipplane()**, **glClipPlane()**) |
| `u.lo 94` | 0x109 | 1 | `shademodel` | Flat or smooth (**shademodel()**, **glShadeModel()**) |
| `u.lo 95` | 0x009 | 1 | `zfunction` | Depth test function (**zfunction()**, **glDepthFunc()**) |
| `u.lo 96` | 0x15C | 4 | `blendcolor` | Constant color for blending (**blendcolor()**) |
| `u.lo 97` | 0x1BE | 3 | – | **glSampleMaskSGIS()** |
| `u.lo 98` | 0x071 | 1 | `opengl_enable` | **glEnable()** |
| `u.lo 99` | 0x0B1 | 1 | `opengl_disable` | **glDisable()** |
| `u.lo 9A` | 0x156 | 2 | `opengl_alpha_func` | **glAlphaFunc()** |
| `u.lo 9B` | 0x1F0 | 1 | `opengl_cull_face` | **glCullFace()** |
| `u.lo 9C` | 0x070 | 1 | `opengl_front_face` | **glFrontFace()** |
| `u.lo 9D` | 0x072 | 2 | `opengl_polygon_mode` | **glPolygonMode()** |
| `u.lo 9E` | 0x0D7 | 2 | `opengl_line_stipple` | **glLineStipple()** |
| `u.lo 9F` | 0x0F1 | 1 | `opengl_push_attrib` | **glPushAttrib()** |
| `u.lo A0` | 0x031 | 1 | `opengl_pop_attrib` | **glPopAttrib()** |
| `u.lo A1` | 0x1F6 | 1 | `opengl_logic_op` | **glLogicOp()** |
| `u.lo A2` | 0x172 | 2 | `opengl_blend_func` | **glBlendFunc()** |
| `u.lo A3` | 0x133 | 1 | – | **glBlendEquationEXT()** |
| `u.lo A4` | 0x17D | 4 | `opengl_color_mask` | **glColorMask()** |
| `u.lo A5` | 0x13C | 3 | `opengl_stencil_func` | **glStencilFunc()** |
| `u.lo A6` | 0x134 | 3 | `opengl_stencil_op` | **glStencilOp()** |
| `u.lo A7` | 0x0DE | 5 | `opengl_fogf` | **glFogfv()** |
| `u.lo A8` | 0x137 | 5 | `opengl_fogi` | **glFogiv()** |
| `u.lo A9` | 0x14C | 1 | `linewidth` | Line width (**linewidth()**, **glLineWidth()**) |
| `u.lo AA` | 0x18C | 1 | `pntwidth` | Point size (**pntsize()**, **glPointSize()**) |
| `u.lo AB` | 0x0DF | 6 | `opengl_texgen6` | **glTexGen()** with a plane |
| `u.lo AC` | 0x1F4 | 3 | `opengl_texgen3` | **glTexGen()** with a mode |
| `u.lo AD` | 0x0B3 | 1 | `opengl_set_error` | Records an error for **glGetError()** |
| `u.lo AE` | 0x1BD | 4 + 28 | `opengl_character` | Bitmap in rows of whole words (**glBitmap()**) |
| `u.lo AF` | 0x1A5 | 10 + *w*<sub>6</sub> | `opengl_character_unpack` | Bitmap with an unpacking mode (**glBitmap()**) |
| `u.lo B0` | 0x1F9 | 1 | `opengl_beginstring` | Begins bitmaps |
| `u.lo B1` | 0x097 | 2 | `opengl_endstring` | Ends bitmaps |
| `u.lo B2` | 0x127 | 15 | `opengl_push_current_raster` | Loads the current raster position, with its color and texture coordinates |
| `u.lo B3` | 0x039 | 1 + 32 | `opengl_pattern` | Polygon stipple (**glPolygonStipple()**) |
| `u.lo B4` | 0x09F | 6 + *w*<sub>2</sub> | `opengl_pattern_unpack` | Same, with an unpacking mode |
| `u.lo B5` | 0x1B4 | 3 | `opengl_pixelmap_setup` | **glPixelMap()**: map and size |
| `u.lo B6` | 0x179 | 1 | `opengl_passthrough` | **glPassThrough()** |
| `u.lo B7` | 0x1CF | 1 | `initnames` | Clears the name stack (**initnames()**, **glInitNames()**) |
| `u.lo B8` | 0x0F6 | 1 | `loadname` | Replaces a name (**loadname()**, **glLoadName()**) |
| `u.lo B9` | 0x04F | 1 | `pushname` | Pushes a name (**pushname()**, **glPushName()**) |
| `u.lo BA` | 0x08F | 1 | `popname` | Pops a name (**popname()**, **glPopName()**) |
| `u.lo BB` | 0x1B9 | 1 | `opengl_feedback_type` | **glFeedbackBuffer()** |
| `u.lo BC` | 0x13E | 3 | `opengl_feedback_drawother` | Feedback of bitmaps and pixel rectangles |
| `u.lo BD` | 0x12B | 4–18 | `opengl_config` | Visual of the context (**glXMakeCurrent()**) |
| `u.lo BE` | 0x030 | 1 | `opengl_edge_flag` | **glEdgeFlag()** |
| `u.lo BF` | 0x132 | 2 | `opengl_hint` | **glHint()** |
| `u.lo C0` | 0x12D | 27 | `x_load_gc` | X: loads a GC into a slot |
| `u.lo C1` | 0x1B0 | 1 + 32 | `x_load_stipple` | X: loads a tile or stipple |
| `u.lo C2` | 0x11D | 4 | `x_load_dash` | X: loads a dash pattern |
| `u.lo C3` | 0x111 | 1 | `x_select_gc` | X: selects a GC |
| `u.lo C4` | 0x151 | 1 | `x_select_stipple` | X: selects a tile or stipple |
| `u.lo C5` | 0x191 | 1 | `x_select_dash` | X: selects a dash pattern |
| `u.lo C6` | 0x15D | 4 | `x_cliprect` | X: clipping rectangle |
| `u.lo C7` | 0x095 | 2 | `x_misc` | X: changes a mode |
| `u.lo C8` | 0x09D | 4 | `opengl_scissor` | **glScissor()** |
| `u.lo C9` | 0x0D5 | 2 | `x_fillspan` | X: fills a span |
| `u.lo CA` | 0x022 | 8 | `x_fillspan4` | X: fills four spans |
| `u.lo CB` | 0x116 | 2 | `x_fillspan_dashed` | X: fills a span with a dash pattern |
| `u.lo CC` | 0x062 | 8 | `x_fillspan4_dashed` | X: fills four such spans |
| `u.lo CD` | 0x176 | 1 | `x_point` | X: draws a point |
| `u.lo CE` | 0x0A2 | 8 | `x_point8` | X: draws eight points |
| `u.lo CF` | 0x124 | 9 | `x_ppoint8` | X: draws eight points, each relative to the one before |
| `u.lo D0` | 0x196 | 2 | `x_dot` | X: draws a dot |
| `u.lo D1` | 0x0E8 | 16 | `x_dot8` | X: draws eight dots |
| `u.lo D2` | 0x1D6 | 2 | `x_segment` | X: draws a segment |
| `u.lo D3` | 0x129 | 16 | `x_segment8` | X: without effect |
| `u.lo D4` | 0x032 | 2 | `opengl_texenv` | **glTexEnv()** |
| `u.lo D5` | 0x016 | 2 | `x_line` | X: without effect |
| `u.lo D6` | 0x0E2 | 8 | `x_line8` | X: not usable; its Geometry Engine command is empty |
| `u.lo D7` | 0x174 | 3 | `opengl_texparameter` | **glTexParameter()** |
| `u.lo D8` | 0x056 | 2 | `x_rect` | X: outline of a rectangle |
| `u.lo D9` | 0x123 | 8 | `x_rect4` | X: not usable; its Geometry Engine command is empty |
| `u.lo DA` | 0x126 | 12 | `opengl_teximage_0` | **glTexImage2D()**: registers of the bound texture, if it uses no mipmap |
| `u.lo DB` | 0x096 | 2 | `x_fillrect` | X: fills a rectangle relative to the drawable |
| `u.lo DC` | 0x163 | 8 | `x_fillrect4` | X: fills four such rectangles |
| `u.lo DD` | 0x19D | 4 | `x_fillbox` | X: fills a box given by its corners |
| `u.lo DE` | 0x169 | 16 | `x_fillbox4` | X: fills four boxes |
| `u.lo DF` | 0x01B | 3 | `x_filltri` | X: not usable; its Geometry Engine command is empty |
| `u.lo E0` | 0x164 | 9 + *w*<sub>6</sub> | `x_drawmonoimage` | X: image with one bit for each pixel |
| `u.lo E1` | 0x1A4 | 9 + *w*<sub>6</sub> | `x_imagetext` | X: text with background |
| `u.lo E2` | 0x1E4 | 9 + *w*<sub>6</sub> | `x_polytext` | X: text without background |
| `u.lo E3` | 0x1DD | 4 | `x_glyph_backrect` | X: background of the characters that follow |
| `u.lo E4` | 0x1E0 | 7 + *w*<sub>5</sub> | `x_glyph` | X: one character |
| `u.lo E5` | 0x0B0 | 1 | `opengl_render_mode` | **glRenderMode()** |
| `u.lo E6` | 0x11F | 6 | `x_wid` | X: writes a window ID into a rectangle |
| `u.lo E7` | 0x0D1 | 1 + | `x_bgncmap` | X: begins to load a color map |
| `u.lo E8` | 0x130 | 1 + | `x_cmap` | X: colors |
| `u.lo E9` | 0x1D1 | 1 | `x_endcmap` | X: ends the load |
| `u.lo EA` | 0x05B | 3 | `x_setcmap` | X: assigns a color map to a display ID |
| `u.lo EB` | 0x103 | 1 + | `bgnloadgamma` | Begins to load a gamma table |
| `u.lo EC` | 0x0CF | 1 | `endloadgamma` | Ends the load |
| `u.lo ED` | 0x136 | 1 + | `bgnloadcursor` | Begins to load the glyph of a cursor |
| `u.lo EE` | 0x110 | 1 | `endloadcursor` | Ends the load |
| `u.lo EF` | 0x17A | 1 | `odmawc` | Word count of an output DMA, for tests |
| `u.lo F0` | 0x1D7 | 1 + *w*<sub>0</sub> | `odmadata` | Data for an output DMA, for tests |
| `u.lo F1` | 0x0F0 | 1 | `opengl_draw_buffer` | **glDrawBuffer()** |
| `u.lo F2` | 0x1C3 | 1 | `opengl_read_buffer` | **glReadBuffer()** |
| `u.lo F3` | 0x1B2 | 2 | `opengl_rp2f` | **glRasterPos2f()** |
| `u.lo F4` | 0x1F2 | 2 | `opengl_rp2i` | **glRasterPos2i()** |
| `u.lo F5` | 0x074 | 3 | `opengl_rp3f` | **glRasterPos3f()** |
| `u.lo F6` | 0x0B4 | 3 | `opengl_rp3i` | **glRasterPos3i()** |
| `u.lo F7` | 0x1DC | 4 | `opengl_rp4f` | **glRasterPos4f()** |
| `u.lo F8` | 0x0DD | 4 | `opengl_rp4i` | **glRasterPos4i()** |
| `u.lo F9` | 0x135 | 4 | `opengl_rectf` | **glRectf()** |
| `u.lo FA` | 0x13D | 4 | `opengl_recti` | **glRecti()** |
| `u.lo FF` | 0x029 | 16 | `gpi_tex` | Texels from a video option board |

## User Commands `u.hi`

[Table F-2](#tab-fifo-uhi) lists the commands of the upper half: state of IRIS GL, textures, pixels,
and queries.

<!-- table w=45,42,48,141,* wide tight -->
<a id="tab-fifo-uhi"></a>**Table F-2** User Commands `u.hi`

| MP Bus | RE² | Words | Name | Function |
|---|---|---|---|---|
| `u.hi 00` | 0x152 | 1 | `wmpack` | Write mask for RGB components (**wmpack()**) |
| `u.hi 01` | 0x0C9 | 1 | `drawmode` | Has no effect |
| `u.hi 02` | 0x1E3 | 8 | – | Begins an image that passes through a convolution filter (**glDrawPixels()**) |
| `u.hi 03` | 0x023 | 8 + | – | Takes the image of `u.hi 02`; comes only from a Geometry Engine |
| `u.hi 04` | 0x10C | 1 | `fogconfig` | How fog and depth share the depth bits |
| `u.hi 05` | 0x052 | 1 | `surfend` | Ends a surface |
| `u.hi 06` | 0x11E | 5 | `surfstrip` | Draws a strip of a surface |
| `u.hi 07` | 0x1CC | 1 | `mspntshape` | Shape of multisampled points |
| `u.hi 08` | 0x051 | 1 | `start_rdata` | Begins an answer |
| `u.hi 09` | 0x091 | 1 | `finish_rdata` | Ends an answer |
| `u.hi 0A` | 0x04E | 1 | `stats` | Reports statistics |
| `u.hi 0B` | 0x08E | 1 | `get_graphics_info` | Asks for the configuration of the pipe |
| `u.hi 0C` | 0x190 | 1 | `nop` | No operation |
| `u.hi 0E` | 0x1A1 | 8 | `setup_evaluator2` | Sets up an evaluator with two parameters |
| `u.hi 0F` | 0x1BB | 2 | `eval_data2f` | Control point with 2 values |
| `u.hi 10` | 0x1DA | 3 | `eval_data3f` | Control point with 3 values |
| `u.hi 11` | 0x1C8 | 4 | `eval_data4f` | Control point with 4 values |
| `u.hi 12` | 0x15E | 5 | `eval_data5f` | Control point with 5 values |
| `u.hi 13` | 0x1C2 | 3 | `move_f` | Graphics position, floating-point (**move()**) |
| `u.hi 14` | 0x118 | 3 | `move_i` | Same, integer (**movei()**) |
| `u.hi 15` | 0x158 | 3 | `draw_f` | Line from the graphics position (**draw()**) |
| `u.hi 16` | 0x198 | 3 | `draw_i` | Same, integer (**drawi()**) |
| `u.hi 17` | 0x1D8 | 3 | `rmove_f` | Relative move (**rmv()**) |
| `u.hi 18` | 0x119 | 3 | `rmove_i` | Same, integer (**rmvi()**) |
| `u.hi 19` | 0x159 | 3 | `rdraw_f` | Relative line (**rdr()**) |
| `u.hi 1A` | 0x199 | 3 | `rdraw_i` | Same, integer (**rdri()**) |
| `u.hi 1B` | 0x1D9 | 3 | `pmv_f` | First point of a filled polygon (**pmv()**) |
| `u.hi 1C` | 0x11A | 3 | `pmv_i` | Same, integer (**pmvi()**) |
| `u.hi 1D` | 0x15A | 3 | `rpmv_f` | Same, relative (**rpmv()**) |
| `u.hi 1E` | 0x19A | 3 | `rpmv_i` | Same, relative, integer (**rpmvi()**) |
| `u.hi 1F` | 0x112 | 1 | `curveit` | Draws a curve (**curveit()**, **rcrv()**) |
| `u.hi 21` | 0x037 | 5 | – | **glConvolutionParameterEXT()** |
| `u.hi 22` | 0x1FD | 4 | – | **glHistogramEXT()**: size and format |
| `u.hi 23` | 0x1FE | 3 | – | **glMinmaxEXT()**: format |
| `u.hi 24` | 0x0D2 | 1 | `nmode` | How to treat normals (**nmode()**) |
| `u.hi 25` | 0x1E8 | 16 + *w*<sub>12</sub> | `fast64x64_subtexload` | Loads a texture block of 64 × 64 texels |
| `u.hi 26` | 0x024 | 9 | – | Same as `u.hi 97`, with a format for the pixels† |
| `u.hi 27` | 0x113 | 1 | `rotatex` | Rotates about the *x* axis |
| `u.hi 28` | 0x153 | 1 | `rotatey` | Rotates about the *y* axis |
| `u.hi 29` | 0x193 | 1 | `rotatez` | Rotates about the *z* axis |
| `u.hi 2A` | 0x077 | 5 | – | Asks whether the destination of a zoomed **glCopyPixels()** overlaps its source |
| `u.hi 2B` | 0x17E | 3 | – | **glPolygonOffsetEXT()**, **glPolygonOffset()** |
| `u.hi 2C` | 0x173 | 1 | `opengl_get_pixel_map` | **glGetPixelMap()** |
| `u.hi 2E` | 0x1A0 | 7 | `viewport` | Viewport and depth range (**viewport()**, **lsetdepth()**) |
| `u.hi 2F` | 0x11C | 4 | `scrmask` | Scissor rectangle (**scrmask()**) |
| `u.hi 30` | 0x104 | 2 | `userclip_enab` | Enables a clipping plane |
| `u.hi 32` | 0x13F | 1 | `lighting` | Turns lighting on or off |
| `u.hi 33` | 0x17F | 1 | `unbind_backmaterial` | Uses the front material for both sides |
| `u.hi 34` | 0x12A | 17 | `light` | Binds a light source |
| `u.hi 35` | 0x1BF | 1 | `unbind_light` | Unbinds a light source |
| `u.hi 36` | 0x161 | 8 | `lmodel` | Binds a lighting model |
| `u.hi 37` | 0x053 | 1 | `colormode` | RGB or color map mode |
| `u.hi 38` | 0x144 | 2 | `face` | Sides of polygons to be drawn (**backface()**) |
| `u.hi 39` | 0x093 | 1 | `concave` | Concave polygons (**concave()**) |
| `u.hi 3A` | 0x0D3 | 1 | `subpixel` | Positions with fractions of a pixel (**subpixel()**) |
| `u.hi 3C` | 0x149 | 1 | `polymode` | Filled, outlined or points (**polymode()**) |
| `u.hi 3D` | 0x189 | 1 | `resetls` | Restarts the line stipple (**resetls()**) |
| `u.hi 3E` | 0x177 | 5 | `zbuffer` | Turns the depth test on or off (**zbuffer()**) |
| `u.hi 40` | 0x049 | 1 | `ildraw` | Draws into a hidden buffer (**ildraw()**) |
| `u.hi 41` | 0x184 | 2 | `blendfunction` | Blending function (**blendfunction()**) |
| `u.hi 43` | 0x089 | 1 | `logicop` | Logical operation (**logicop()**) |
| `u.hi 44` | 0x0E0 | 7 | `multisample` | Multisampling |
| `u.hi 45` | 0x16A | 17 | `multisample_pattern` | Sample positions of a pass (**mspattern()**) |
| `u.hi 46` | 0x1C4 | 2 | `afunction` | Alpha test (**afunction()**) |
| `u.hi 48` | 0x10B | 1 | `feedback` | Feedback on or off (**feedback()**) |
| `u.hi 49` | 0x14B | 1 | `pick` | Selection on or off (**gselect()**, **pick()**) |
| `u.hi 4A` | 0x18B | 1 | `displacepixel` | Depth offset (**displacepolygon()**, **glPolygonOffsetEXT()**) |
| `u.hi 4B` | 0x15B | 3 | `auxplanes` | Overlay, underlay and popup planes |
| `u.hi 4C` | 0x105 | 2 | `stencil` | Stencil test (**stencil()**) |
| `u.hi 4E` | 0x1CB | 1 | `acbufsize` | Size of the accumulation buffer |
| `u.hi 4F` | 0x14D | 1 | `bufconfig` | Buffers for drawing (**frontbuffer()** and others) |
| `u.hi 50` | 0x04B | 1 | `colorclamp` | Limit of color indices |
| `u.hi 51` | 0x08B | 1 | `depthcue` | Depth-cueing on or off (**depthcue()**) |
| `u.hi 52` | 0x1E1 | 8 | `rgbrange` | Colors for depth-cueing (**lRGBrange()**) |
| `u.hi 53` | 0x0CB | 1 | `fog` | Fog on or off |
| `u.hi 54` | 0x146 | 6 | `fogdef` | Fog function (**fogvertex()**) |
| `u.hi 55` | 0x1E7 | 5 + 2*w*<sub>0</sub> | `fogspline` | Fog function as a curve |
| `u.hi 59` | 0x1F1 | 1 | `linesmooth` | Antialiased lines (**linesmooth()**) |
| `u.hi 5A` | 0x04C | 1 | `pntsmooth` | Antialiased points (**pntsmooth()**) |
| `u.hi 5B` | 0x08C | 1 | `polysmooth` | Antialiased polygons (**polysmooth()**) |
| `u.hi 5D` | 0x0CC | 1 | `texturing_off` | Turns texturing off |
| `u.hi 5E` | 0x166 | 12 + *w*<sub>9</sub> | `textureload` | Loads a texture that is in its internal format |
| `u.hi 5F` | 0x139 | 39 + *w*<sub>35</sub> | `nocopytextureload` | Loads a texture in the program's own format, with conversion |
| `u.hi 60` | 0x138 | 26 | `framebuffertextureload` | Loads a texture from the frame buffer |
| `u.hi 62` | 0x12F | 32 | `xlatetableentries` | Texture lookup table: 32 entries |
| `u.hi 63` | 0x18D | 1 | `sendxlatetable` | Ends the texture lookup table |
| `u.hi 64` | 0x16F | 32 | `bicubictableentriesone` | Table of the sharpen filter, or first half of the bicubic filter |
| `u.hi 65` | 0x1AF | 32 | `bicubictableentriestwo` | Table of the detail filter, or second half of the bicubic filter |
| `u.hi 66` | 0x1CD | 1 | `sendbicubictableone` | Ends the first table |
| `u.hi 67` | 0x076 | 1 | `sendbicubictabletwo` | Ends the second table |
| `u.hi 69` | 0x145 | 2 | `texgen_enab` | Generation of texture coordinates on or off |
| `u.hi 6A` | 0x186 | 6 | `texgen_def` | Definition of the generation (**texgen()**) |
| `u.hi 6B` | 0x04D | 1 | `getcolor` | **getcolor()** |
| `u.hi 6C` | 0x08D | 1 | `getgpos` | **getgpos()** |
| `u.hi 6D` | 0x0CD | 1 | `getcpos` | **getcpos()** |
| `u.hi 6E` | 0x10E | 1 | `getmatrix` | **getmatrix()** |
| `u.hi 6F` | 0x14E | 1 | `getvmatrix` | Reads the viewing matrix |
| `u.hi 70` | 0x18E | 1 | `getpmatrix` | Reads the projection matrix |
| `u.hi 71` | 0x1CE | 1 | `gettmatrix` | Reads the texture matrix |
| `u.hi 72` | 0x0B6 | 1 | `finish` | **finish()**, **glFinish()** |
| `u.hi 73` | 0x19C | 4 | `cmov` | Character position (**cmov()**) |
| `u.hi 74` | 0x19B | 3 | `setcpos` | Sets the character position in window coordinates |
| `u.hi 75` | 0x1B7 | 5 + | `character` | One character of a string (**charstr()**) |
| `u.hi 76` | 0x0CE | 1 | `beginstring` | Begins a string |
| `u.hi 77` | 0x185 | 2 | `endstring` | Ends a string |
| `u.hi 78` | 0x1C5 | 2 | `lstipple` | Line stipple (**setlinestyle()**) |
| `u.hi 79` | 0x10F | 1 | `lsrepeat` | Repeat factor (**lsrepeat()**) |
| `u.hi 7A` | 0x14F | 1 | `pattern` | Polygon stipple on or off (**setpattern()**) |
| `u.hi 7B` | 0x02F | 32 | `load_pattern` | Loads a polygon stipple |
| `u.hi 7C` | 0x114 | 2 | `pixmode` | Mode of pixel transfers (**pixmode()**) |
| `u.hi 7E` | 0x125 | 10 + *w*<sub>7</sub> | `rectwrite` | Draws a rectangle, 16 bits a pixel (**rectwrite()**) |
| `u.hi 7F` | 0x0A1 | 8 + *w*<sub>6</sub> | `pixelwrite` | Draws pixels from the character position (**writepixels()**) |
| `u.hi 80` | 0x1C6 | 6 | `rectread` | Reads a rectangle, 16 bits a pixel (**rectread()**) |
| `u.hi 81` | 0x154 | 2 | `readpixels` | Reads pixels from the character position (**readpixels()**) |
| `u.hi 82` | 0x194 | 2 | `readrgb` | Same in RGB mode (**readRGB()**) |
| `u.hi 83` | 0x1E6 | 5; 12 | `do_read` | Starts a read; sent only by the Geometry Engines |
| `u.hi 84` | 0x1D4 | 2 | `rectzoom` | Zoom (**rectzoom()**, **glPixelZoom()**) |
| `u.hi 85` | 0x054 | 2 | `rectzoomoffset` | Place of a zoomed image in a larger image |
| `u.hi 86` | 0x0E1 | 8 | `lrectread_f` | Reads a rectangle in the float path (**glReadPixels()**) |
| `u.hi 87` | 0x086 | 6 | `lrectread_p` | Reads a rectangle (**lrectread()**, **glReadPixels()**) |
| `u.hi 88` | 0x165 | 10 | `rectcopy_f` | Copies a rectangle in the float path (**glCopyPixels()**) |
| `u.hi 89` | 0x122 | 8 | `rectcopy_p` | Copies a rectangle (**rectcopy()**, **glCopyPixels()**) |
| `u.hi 8A` | 0x12C | 19 + *w*<sub>15</sub> | `lrectwrite_f` | Draws a rectangle in the float path (**glDrawPixels()**) |
| `u.hi 8B` | 0x028 | 16 + *w*<sub>12</sub> | `lrectwrite_p` | Draws a rectangle (**lrectwrite()**, **glDrawPixels()**) |
| `u.hi 8C` | 0x16C | 19 + *w*<sub>15</sub> | `lrectproc_f` | Processes a rectangle in main memory, float path† |
| `u.hi 8D` | 0x068 | 16 + *w*<sub>12</sub> | `lrectproc_p` | Same, packed path† |
| `u.hi 8E` | 0x1EE | 6 + *w*<sub>4</sub> | `convolve` | Convolution filter (**glConvolutionFilter2DEXT()**) |
| `u.hi 8F` | 0x094 | 2 | `pixeltransfer` | Scale and bias (**glPixelTransfer()**) |
| `u.hi 90` | 0x0D4 | 2 | `histogram` | Histogram (**glHistogramEXT()**, **glResetHistogramEXT()**) |
| `u.hi 91` | 0x115 | 2 | `gethistogram` | **glGetHistogramEXT()** |
| `u.hi 92` | 0x155 | 2 | `minmax` | Minimum and maximum (**glMinmaxEXT()**) |
| `u.hi 93` | 0x195 | 2 | `getminmax` | **glGetMinmaxEXT()** |
| `u.hi 94` | 0x1D5 | 2 | `initpixelmap` | Pixel map (**pixelmap()**) |
| `u.hi 95` | 0x06F | 32 | `sendpixelmap` | 32 entries of a pixel map |
| `u.hi 96` | 0x162 | 8 | `gpi_rectread_p` | Reads a rectangle from a video option board into memory |
| `u.hi 97` | 0x1A2 | 8 | `gpi_rectcopy_p` | Draws a rectangle from a video option board |
| `u.hi 98` | 0x18F | 1 | `passthrough` | Marker in feedback data (**passthrough()**) |
| `u.hi 9D` | 0x015 | 2 | `load_pgs_reg` | Stores and sends a raster register |
| `u.hi 9E` | 0x1DB | 3 | `load_pgs_reg_field` | Stores and sends a field of a raster register |
| `u.hi 9F` | 0x055 | 2 | `load_pgs_reg_ns` | Sends a raster register |
| `u.hi A1` | 0x150 | 1 | `getscrbox` | **getscrbox()** |
| `u.hi A2` | 0x1E2 | 8 | `loadbanks` | Base addresses of the buffers |
| `u.hi A3` | 0x0C6 | 6 | `read_fbuf` | Reads the frame buffer, for tests |
| `u.hi A4` | 0x0A8 | 16 | `hush_hush` | Sets variables of the microcode |
| `u.hi B7` | 0x143 | 1 | `start_stats` | Starts statistics |
| `u.hi B9` | 0x1F7 | 5 | `setup_evaluator1` | Sets up an evaluator with one parameter |
| `u.hi BF` | 0x183 | 1 | `eval_data1f` | Control point with 1 value |
| `u.hi C0` | 0x1DE | 5 | `x_xinit` | X: state of the server |
| `u.hi C1` | 0x1D0 | 1 | `x_monoimage_init` | X: begins an image with one bit for each pixel |
| `u.hi C2` | 0x13A | 1 | `x_text_init` | X: begins text with characters of the same width |
| `u.hi C3` | 0x050 | 1 | `x_glyph_init` | X: begins text of single characters |
| `u.hi C4` | 0x090 | 1 | `x_pixels_init` | X: RGB values or color indexes in the transfers that follow |
| `u.hi C5` | 0x0A0 | 7 | `diag_pixel_packet` | Packet with pixels, for tests |
| `u.hi C6` | 0x0D0 | 1 | `x_glyph_end` | X: ends text of single characters |
| `u.hi C7` | 0x0AF | 32 | `opengl_multmatrixd` | **glMultMatrixd()**; through IRIX 6.1 |
| `u.hi CC` | 0x1B6 | 1 | `fastsphere_mode` | Begins or ends spheres (**sphbgnbitmap()**) |
| `u.hi D3` | 0x175 | 4 | `fastsphere_data` | Sphere: center and radius (**sphdraw()**) |
| `u.hi D4` | 0x1B5 | 4 | `fastsphere_color` | Color of the spheres (**sphcolor()**) |
| `u.hi D5` | 0x0EF | 32 | `opengl_loadmatrixd` | **glLoadMatrixd()**; through IRIX 6.1 |
| `u.hi D7` | 0x1A3 | 8 | `opengl_rotated` | **glRotated()** |
| `u.hi E2` | 0x036 | 1 | `opengl_get_clip_plane` | **glGetClipPlane()** |
| `u.hi E3` | 0x1A9 | 16 | `checkpipesync16` | Alive test with a full packet |
| `u.hi E7` | 0x03A | 1 | `opengl_getv` | **glGet()** |
| `u.hi E8` | 0x07A | 1 | `opengl_get_error` | **glGetError()** |
| `u.hi ED` | 0x1B3 | 1 | `opengl_get_polygon_stipple` | **glGetPolygonStipple()** |
| `u.hi EE` | 0x1F3 | 1 | `opengl_get_current` | Reads the current color, normal and texture coordinates |
| `u.hi F2` | 0x0FB | 2 | `disable_evaluator` | Turns an evaluator off |
| `u.hi F4` | 0x1E9 | 16 + *w*<sub>12</sub> | `fast64x64_subtexload_abgr` | Loads a texture block, components in reverse order |
| `u.hi F6` | 0x0C3 | 1 | `unpacker_params` | Unpacking mode of pixels |
| `u.hi FF` | 0x180 | 1 | `feed_cp_from_gef` | Lets a Geometry Engine send a command to the Command Processor, such as the start of a read |

## Kernel Commands

<!-- ix command: privileged -->
[Table F-3](#tab-fifo-phi) lists the commands that only the kernel, **gfxinit** and the diagnostics
can send. [Chapter 16, “The Kernel Driver”](16-driver.md) and [Chapter 13, “Microcode Images and
Initialization”](13-microcode.md) describe their use. The commands `p.hi 21` through `p.hi 32` are
for tests; see [“Diagnostic Microcode and
Commands”](18-diagnostics.md#diagnostic-microcode-and-commands).

<!-- table w=45,42,48,141,* wide tight -->
<a id="tab-fifo-phi"></a>**Table F-3** Kernel Commands `p.hi`

| MP Bus | RE² | Words | Name | Function |
|---|---|---|---|---|
| `p.hi 00` | 0x30A | 1 | `privmode` | Privileged mode† |
| `p.hi 01` | 0x301 | 2 | `init_cp` | Number of Geometry Engines and of boards |
| `p.hi 02` | 0x302 | 3 | `init_ge` | Same, for the Geometry Engines |
| `p.hi 03` | 0x327 | 15 | `ge_bootstrap` | Loads the bootstrap program of the Geometry Engines |
| `p.hi 04` | 0x343 | 1 | `ge_goto` | Starts a program of the Geometry Engines |
| `p.hi 05` | 0x32B | 18 | `ge_load` | Sixteen words of a program |
| `p.hi 06` | 0x306 | 6 | `tport_init` | Starts the textport; only in the textport microcode |
| `p.hi 07` | 0x307 | 1 | `tport_char` | Draws a character of the textport; same |
| `p.hi 08` | 0x308 | 4 | `checkpipesync` | Alive test |
| `p.hi 09` | 0x352 | 1 | `ge_page` | Adds a page to a list |
| `p.hi 0A` | 0x342 | 3 | `gef_intr` | Interrupt from a Geometry Engine |
| `p.hi 0B` | 0x320 | 7 | `kcomm_setup` | Buffer for messages to the kernel |
| `p.hi 0C` | 0x382 | 3 | `rdata_setup` | Buffer for answers |
| `p.hi 0D` | 0x3C2 | 3 | `klight_setup` | Page list for the kernel context |
| `p.hi 0E` | 0x318 | 3 | `light_setup` | Page list for the light context |
| `p.hi 0F` | 0x392 | 1 + | `ge_pageload` | Fills pages of the heap |
| `p.hi 11` | 0x358 | 3 | `start_pickfeed` | Opens a buffer for feedback or pixels |
| `p.hi 12` | 0x398 | 3 | `finish_pickfeed` | Closes the buffer |
| `p.hi 13` | 0x38A | 1 | `init_context` | New context |
| `p.hi 14` | 0x3CA | 1 | `switch_context` | Selects a bank |
| `p.hi 15` | 0x3EE | 4; 7 | `deact_context` | Takes the pipe from a process |
| `p.hi 16` | 0x312 | 1 | `act_context` | Announces a context |
| `p.hi 17` | 0x3D8 | 3 | `pixel_restore` | Continues an interrupted pixel transfer at its position |
| `p.hi 18` | 0x32F | 32 | `act_current_context` | Restores 32 words of an open primitive, or the position in an open buffer |
| `p.hi 19` | 0x3ED | 156 | `act_cp_context` | Restores the state of the Command Processor |
| `p.hi 1A` | 0x319 | 3 | `store_context` | Saves the heavyweight context |
| `p.hi 1B` | 0x36F | 32 | `load_context` | Restores 32 words of a heavyweight context |
| `p.hi 1C` | 0x341 | 2 | `setscreensize` | Size of the screen |
| `p.hi 1D` | 0x3AF | 32 | `validateclip` | Position and clipping of the window |
| `p.hi 1E` | 0x348 | 4 | `dispmode` | Display mode of a window; swap |
| `p.hi 1F` | 0x3D2 | 1 | `retrace_seqid` | Sequence number of a swap |
| `p.hi 20` | 0x359 | 3 | `ge_pagekey` | Maps, unmaps or saves the pages of the list |
| `p.hi 21` | 0x3EC | 2 + | `tbus_in` | Sends words to the Triangle Bus |
| `p.hi 22` | 0x313 | 1 | `tbus_out` | Diverts the output for the Triangle Bus to the host |
| `p.hi 23` | 0x353 | 1 | `geincr` | Next Geometry Engine |
| `p.hi 24` | 0x393 | 1 | `loop` | Endless loop |
| `p.hi 25` | 0x3D3 | 1 | `geptr_ctl` | Rotation of the Geometry Engines |
| `p.hi 26` | 0x3EF | 32 | `load_pb` | Fills the packet buffer |
| `p.hi 27` | 0x347 | 1 + | `passdata` | Data without end for one Geometry Engine, with the default command |
| `p.hi 28` | 0x387 | 1 + *w*<sub>0</sub> | `passdatan` | Same, for a counted number of words |
| `p.hi 29` | 0x3C7 | 1 + *w*<sub>0</sub> | `passdataw` | Same, in every second slot and without a command |
| `p.hi 2A` | 0x309 | 1 | `passcmd` | Any Geometry Engine command, for one |
| `p.hi 2B` | 0x349 | 1 | `passallcmd` | Any Geometry Engine command, for all |
| `p.hi 2C` | 0x389 | 1 | `passdefpixcmd` | Default pixel command |
| `p.hi 2D` | 0x3C9 | 1 | `passpixcnt` | Pixel count |
| `p.hi 2E` | 0x30B | 1 | `passdefcmd` | Default command |
| `p.hi 2F` | 0x34B | 1 | `passcntr0` | Value of a counter |
| `p.hi 30` | 0x3EA | 1 + | `intr_idma` | Ends `passdata`; then loads a register of the Geometry Engine with each word, without end |
| `p.hi 32` | 0x3E9 | 2 + *w*<sub>0</sub> | `indir` | Any packet |
| `p.hi 37` | 0x3D9 | 1; 3 | `opengl_validate_bank` | Bank on display; since patch 918, position of the window that is read, and number of a pixel buffer |
| `p.hi 39` | 0x304 | 2 | – | Banks on display of the windows for drawing and for reading |
| `p.hi F7` | 0x3F7 | 2 + *w*<sub>1</sub>; 3 + *w*<sub>2</sub> | `loaducode` | Loads Command Processor microcode |
| `p.hi FC` | – | 32 | – | Filler that the kernel sends in front of an input DMA; an interrupted command can go on behind it |
| `p.hi FD` | 0x381 | 2 | `soft_end_activate` | Restores the program counter |
| `p.hi FE` | 0x38B | 1 | `soft_end_fifo` | Ends the saving of the FIFO |
| `p.hi FF` | – | 2 | – | Starts an input DMA; carried out by the MPG |

## Other Commands

[Table F-4](#tab-fifo-re2) lists the commands of *fcg_xcpcmds.h* that the tables above do not
contain. The commands that begin with `arcs_` exist only in the textport microcode of the PROM, and
the column *MP Bus* shows the number that they have there. Some others were removed from the
graphics microcode, or never had a routine in it. The commands that the FCG itself carries out are
listed in [Table 4-3](04-fcg.md#tab-fcg-own).

<!-- table w=42,45,42,150,* wide tight -->
<a id="tab-fifo-re2"></a>**Table F-4** Other Commands

| RE² | MP Bus | Words | Name | Function |
|---|---|---|---|---|
| 0x017 | `u.hi 4D` | 2 | `arcs_cmov2i` | Textport: position of a character |
| 0x01D | `u.hi 61` | 4 | `arcs_mapcolor` | Textport: entry of the color map |
| 0x033 | – | 1 | `opengl_get_tex_env` | No routine in the microcode |
| 0x05D | `u.hi 7D` | 4 | `arcs_sboxfi` | Textport: filled rectangle |
| 0x079 | `u.lo 79` | 1 | `opengl_swap` | Buffers of a context after a swap; through IRIX 5.2 and 6.0.1 |
| 0x09B | – | 3 | `n3i` | No routine in the microcode |
| 0x0FA | – | 1 | `opengl_get_map` | No routine in the microcode |
| 0x0FF | – | 1 | `wg_flush_0` | Sends out the write gatherer |
| 0x157 | `u.hi 0D` | 2 | `arcs_movec` | Textport: moves the cursor |
| 0x15F | `u.hi A0` | 6 | `arcs_bmove` | Textport: moves a block of pixels |
| 0x170 | `u.hi 56` | 1 | `arcs_color` | Textport: color |
| 0x197 | `u.hi 20` | 2 | `arcs_pnt2i` | Textport: point |
| 0x1A6 | – | 12 | `arcs_bitmap` | No routine in the microcode |
| 0x1BA | `u.hi F8` | 1 | `end_load_texture_bump` | Ends the exchange of textures†; through IRIX 5.2 and 6.0.1 |
| 0x1ED | `u.hi F7` | 3 + | `start_load_texture_bump` | Begins the exchange of textures†; through IRIX 5.2 and 6.0.1 |
| 0x1EF | – | 32 | `endtexeldata` | No routine in the microcode |
| 0x1FA | `u.hi F9` | 1 | `stop_texture_bump` | Stops the exchange of textures†; through IRIX 5.2 and 6.0.1 |
| 0x1FF | – | 1 | `wg_flush_1` | Sends out the write gatherer |
| 0x2FF | – | 1 | `wg_flush_2` | Same |
| 0x326 | – | 12 | `peek_poke` | No routine in the microcode |
| 0x399 | – | 3 | `fcg_war_3` | Has no effect; three words that fill a gap for the FCG† |
| 0x3C1 | – | 2 | `fcg_war_2` | Same, two words |
| 0x3CB | – | 1 | `fcg_war_1` | Same, one word |
| 0x3FF | – | 1 | `wg_flush_3` | Sends out the write gatherer |

## Numbers of RealityEngine²

<!-- ix command: numbers of RealityEngine²; command mapper: numbers -->
[Table F-5](#tab-fifo-matrix) translates a number of RealityEngine² to the number on the MP Bus. The
row is given by the low six bits of the number, which also determine the number of data words, and
the column by the upper bits. The command 0x14C, for example, is in the row 0x0C and the column
0x140: it is `u.lo A9`, which sets the line width. The columns from 0x300 on contain kernel
commands. A bullet stands for a command of [Table F-4](#tab-fifo-re2), and a dash for a free number.

<!-- table w=36,36,36,36,36,36,36,36,36,36,36,36,36,* wide tight -->
<a id="tab-fifo-matrix"></a>**Table F-5** Numbers of RealityEngine² and Their MP Bus Equivalents

| Bits | Words | 0x000 | 0x040 | 0x080 | 0x0C0 | 0x100 | 0x140 | 0x180 | 0x1C0 | 0x300 | 0x340 | 0x380 | 0x3C0 |
|---|---|---|---|---|---|---|---|---|---|---|---|---|---|
| 0x01 | 2 | `lo 0A` | `lo 0C` | `lo 0E` | `lo 12` | `lo 3A` | `lo 3C` | `lo 3E` | `lo 42` | `hi 01` | `hi 1C` | `hi FD` | • |
| 0x02 | 3 | `lo 0F` | `lo 11` | `lo 18` | `lo 19` | `lo 3F` | `lo 41` | `lo 48` | `hi 13` | `hi 02` | `hi 0A` | `hi 0C` | `hi 0D` |
| 0x03 | 1 | `lo 70` | `lo 71` | `lo 76` | `hi F6` | `lo EB` | `hi B7` | `hi BF` | `lo F2` | – | `hi 04` | – | – |
| 0x04 | 2 | `lo 20` | `lo 2A` | `lo 2F` | `lo 30` | `hi 30` | `hi 38` | `hi 41` | `hi 46` | `hi 39` | – | – | – |
| 0x05 | 2 | `lo 31` | `lo 33` | `lo 35` | `lo 37` | `hi 4C` | `hi 69` | `hi 77` | `hi 78` | – | – | – | – |
| 0x06 | 6 | `lo 10` | `lo 2D` | `hi 87` | `hi A3` | `lo 40` | `hi 54` | `hi 6A` | `hi 80` | `hi 06` | – | – | – |
| 0x07 | 1 | `lo 08` | `lo 09` | `lo 0D` | `lo 22` | `lo 05` | `lo 06` | `lo 07` | `lo 3D` | `hi 07` | `hi 27` | `hi 28` | `hi 29` |
| 0x08 | 4 | `lo 0B` | `lo 14` | `lo 16` | `lo 1E` | `lo 3B` | `lo 44` | `lo 46` | `hi 11` | `hi 08` | `hi 1E` | – | – |
| 0x09 | 1 | `lo 95` | `hi 40` | `hi 43` | `hi 01` | `lo 94` | `hi 3C` | `hi 3D` | `lo 84` | `hi 2A` | `hi 2B` | `hi 2C` | `hi 2D` |
| 0x0A | 1 | `lo 57` | `lo 38` | `lo 4D` | `lo 52` | `lo 01` | `lo 02` | `lo 03` | `lo 04` | `hi 00` | – | `hi 13` | `hi 14` |
| 0x0B | 1 | `lo 58` | `hi 50` | `hi 51` | `hi 53` | `hi 48` | `hi 49` | `hi 4A` | `hi 4E` | `hi 2E` | `hi 2F` | `hi FE` | • |
| 0x0C | 1 | `lo 59` | `hi 5A` | `hi 5B` | `hi 5D` | `hi 04` | `lo A9` | `lo AA` | `hi 07` | – | – | – | – |
| 0x0D | 1 | `lo 5A` | `hi 6B` | `hi 6C` | `hi 6D` | `lo 8F` | `hi 4F` | `hi 63` | `hi 66` | – | – | – | – |
| 0x0E | 1 | `lo 5B` | `hi 0A` | `hi 0B` | `hi 76` | `hi 6E` | `hi 6F` | `hi 70` | `hi 71` | – | – | – | – |
| 0x0F | 1 | `lo 5C` | `lo B9` | `lo BA` | `lo EC` | `hi 79` | `hi 7A` | `hi 98` | `lo B7` | – | – | – | – |
| 0x10 | 1 | `lo 5D` | `hi C3` | `hi C4` | `hi C6` | `lo EE` | `hi A1` | `hi 0C` | `hi C1` | – | – | – | – |
| 0x11 | 1 | `lo 5E` | `hi 08` | `hi 09` | `lo E7` | `lo C3` | `lo C4` | `lo C5` | `lo E9` | – | – | – | – |
| 0x12 | 1 | `lo 5F` | `hi 05` | `lo 8B` | `hi 24` | `hi 1F` | `hi 00` | `lo 82` | `lo 83` | `hi 16` | `hi 09` | `hi 0F` | `hi 1F` |
| 0x13 | 1 | `lo 60` | `hi 37` | `hi 39` | `hi 3A` | `hi 27` | `hi 28` | `hi 29` | `lo 8E` | `hi 22` | `hi 23` | `hi 24` | `hi 25` |
| 0x14 | 2 | `lo 39` | `hi 85` | `hi 8F` | `hi 90` | `hi 7C` | `hi 81` | `hi 82` | `hi 84` | – | – | – | – |
| 0x15 | 2 | `hi 9D` | `hi 9F` | `lo C7` | `lo C9` | `hi 91` | `hi 92` | `hi 93` | `hi 94` | – | – | – | – |
| 0x16 | 2 | `lo D5` | `lo D8` | `lo DB` | `lo 53` | `lo CB` | `lo 9A` | `lo D0` | `lo D2` | – | – | – | – |
| 0x17 | 2 | • | `lo 56` | `lo B1` | `lo 9E` | `lo 54` | • | • | `lo F0` | – | – | – | – |
| 0x18 | 3 | `lo 1A` | `lo 1B` | `lo 21` | `lo 2B` | `hi 14` | `hi 15` | `hi 16` | `hi 17` | `hi 0E` | `hi 11` | `hi 12` | `hi 17` |
| 0x19 | 3 | `lo 2C` | `lo 2E` | `lo 4E` | `lo 4F` | `hi 18` | `hi 19` | `hi 1A` | `hi 1B` | `hi 1A` | `hi 20` | • | `hi 37` |
| 0x1A | 3 | `lo 50` | `lo 51` | `lo 85` | `lo 8C` | `hi 1C` | `hi 1D` | `hi 1E` | `hi 10` | – | – | – | – |
| 0x1B | 3 | `lo DF` | `lo EA` | • | `lo 7A` | `lo 8D` | `hi 4B` | `hi 74` | `hi 9E` | – | – | – | – |
| 0x1C | 4 | `lo 1F` | `lo 27` | `lo 29` | `lo 32` | `hi 2F` | `lo 96` | `hi 73` | `lo F7` | – | – | – | – |
| 0x1D | 4 | • | • | `lo C8` | `lo F8` | `lo C2` | `lo C6` | `lo DD` | `lo E3` | – | – | – | – |
| 0x1E | 5 | `lo 88` | `lo 80` | `lo 81` | `lo A7` | `hi 06` | `hi 12` | `lo 93` | `hi C0` | – | – | – | – |
| 0x1F | 6 | `lo 77` | `lo 78` | `lo B4` | `lo AB` | `lo E6` | • | `lo 79` | `lo 7F` | – | – | – | – |
| 0x20 | 7 | `lo 25` | `lo 26` | `hi C5` | `hi 44` | `lo 49` | `lo 4A` | `hi 2E` | `lo E4` | `hi 0B` | – | – | – |
| 0x21 | 8 | `lo 15` | `lo 28` | `hi 7F` | `hi 86` | `lo 45` | `hi 36` | `hi 0E` | `hi 52` | – | – | – | – |
| 0x22 | 8 | `lo CA` | `lo CC` | `lo CE` | `lo D6` | `hi 89` | `hi 96` | `hi 97` | `hi A2` | – | – | – | – |
| 0x23 | 8 | `hi 03` | – | – | – | `lo D9` | `lo DC` | `hi D7` | `hi 02` | – | – | – | – |
| 0x24 | 9 | `hi 26` | – | – | – | `lo CF` | `lo E0` | `lo E1` | `lo E2` | – | – | – | – |
| 0x25 | 10 | – | – | – | – | `hi 7E` | `hi 88` | `lo AF` | – | – | – | – | – |
| 0x26 | 12 | – | – | – | – | `lo DA` | `hi 5E` | • | `hi 83` | • | – | – | – |
| 0x27 | 15 | – | – | – | – | `lo B2` | – | – | `hi 55` | `hi 03` | – | – | – |
| 0x28 | 16 | `hi 8B` | `hi 8D` | `hi A4` | `lo D1` | – | `lo 6B` | `lo 6C` | `hi 25` | – | – | – | – |
| 0x29 | 16 | `lo FF` | – | – | – | `lo D3` | `lo DE` | `hi E3` | `hi F4` | – | – | – | `hi 32` |
| 0x2A | 17 | – | – | – | – | `hi 34` | `hi 45` | – | – | – | – | – | `hi 30` |
| 0x2B | 18 | `lo 4B` | `lo 4C` | – | – | `lo BD` | – | – | – | `hi 05` | – | – | – |
| 0x2C | 19 | – | – | – | – | `hi 8A` | `hi 8C` | – | – | – | – | – | `hi 21` |
| 0x2D | 27 | – | – | – | – | `lo C0` | – | – | • | – | – | – | `hi 19` |
| 0x2E | 30 | – | – | – | – | `lo 6D` | – | – | `hi 8E` | – | – | – | `hi 15` |
| 0x2F | 32 | `hi 7B` | `hi 95` | `hi C7` | `hi D5` | `hi 62` | `hi 64` | `hi 65` | • | `hi 18` | `hi 1B` | `hi 1D` | `hi 26` |
| 0x30 | 1 | `lo BE` | `lo 9C` | `lo E5` | `lo F1` | `lo E8` | • | `lo C1` | `lo 9B` | – | – | – | – |
| 0x31 | 1 | `lo A0` | `lo 98` | `lo 99` | `lo 9F` | `lo 87` | `lo 8A` | `lo 89` | `hi 59` | – | – | – | – |
| 0x32 | 2 | `lo D4` | `lo 9D` | `lo 92` | `lo 13` | `lo BF` | `lo A2` | `lo F3` | `lo F4` | – | – | – | – |
| 0x33 | 1 | • | – | `lo AD` | `lo 36` | `lo A3` | `hi 2C` | `hi ED` | `hi EE` | – | – | – | – |
| 0x34 | 3 | `lo 7B` | `lo F5` | `lo F6` | `lo 63` | `lo A6` | `lo D7` | `lo B5` | `lo AC` | – | – | – | – |
| 0x35 | 4 | `lo 91` | `lo 75` | `lo 64` | `lo 66` | `lo F9` | `hi D3` | `hi D4` | `lo 90` | – | – | – | – |
| 0x36 | 1 | `hi E2` | `hi 67` | `hi 72` | `lo B8` | `lo ED` | `lo CD` | `hi CC` | `lo A1` | – | – | – | – |
| 0x37 | 5 | `hi 21` | `hi 2A` | – | – | `lo A8` | `hi 3E` | `hi 75` | `hi B9` | – | – | – | `hi F7` |
| 0x38 | 26 | – | – | – | – | `hi 60` | – | – | – | – | – | – | – |
| 0x39 | 1 | `lo B3` | • | – | – | `hi 5F` | `lo B6` | `lo BB` | `lo B0` | – | – | – | – |
| 0x3A | 1 | `hi E7` | `hi E8` | – | • | `hi C2` | `lo EF` | • | • | – | – | – | – |
| 0x3B | 2 | `lo 17` | `lo 1C` | `lo 1D` | `hi F2` | `lo 43` | `lo 47` | `hi 0F` | `lo 86` | – | – | – | – |
| 0x3C | 3 | `lo 65` | `lo 67` | `lo 69` | `lo 6E` | `lo A5` | `lo 7C` | `lo 7D` | `lo 7E` | – | – | – | – |
| 0x3D | 4 | `lo 68` | `lo 6A` | `lo 73` | `lo 62` | `lo FA` | `lo A4` | `lo AE` | `hi 22` | – | – | – | – |
| 0x3E | 3 | `lo 6F` | `lo 72` | `lo 61` | `lo 74` | `lo BC` | `hi 2B` | `lo 97` | `hi 23` | – | – | – | – |
| 0x3F | 1 | `lo 23` | `lo 24` | `lo 34` | • | `hi 32` | `hi 33` | `hi 35` | • | – | – | – | • |
