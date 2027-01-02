# OpenGL's commands, word by word

What every FIFO command an OpenGL program sends means, for [venice HLE](../re-hle.md): each
command's words, which `libGLcore.so` call sends it, the state it sets or uses, what the GEs make
of it, and what the HLE does with it (`gfx/hlegl.asm`'s OpenGL section; `gfx/shaders/gl.vert`,
`gl.frag`). It is the OpenGL counterpart of [hle-irisgl.md](hle-irisgl.md) (IRIS GL) and
[hle-x.md](hle-x.md) (the X server), and follows their conventions; where a tag is shared with
IRIS GL this page says whether the words mean the same. The first target was backtrace (`bt2`,
IRIX 5.3): display-list immediate mode in in-band batches, the stencil test for its view through
a glass sphere, lit strips, blending (spotlight pools ONE / ONE, a glass sphere with smooth
alpha), colour masks for per-light shadows, primitives clipped at the window's edge. tex_cube and
fadeflip (rec9: patch 0918's libGLcore) and IRIX 6.2's ideas_ogl (recc1) came later. shad62 and
shadow62 are IRIS GL programs ([below](#what-shad62-and-shadow62-add)).

Labels: **CONFIRMED** means the code and the traces or an injection agree. **INFERRED** means it
follows from the code or the JIT's output but nothing checked the rule as such. **GUESS** is
labelled. "JIT" means what the reference model does with a command ([Sources](#sources)), not the
hardware.

## Status

As of 2026-12-31.
- **Carried out**:
  - immediate mode, display lists (the in-band records) and vertex arrays, whose attributes
    libGLcore sends as the ordinary commands in 3-way blocks (CONFIRMED on the Crimson, 2026-12-11;
    the 4D/480's, IRIX 5.3, aren't checked: no program on its disks calls glDrawArraysEXT);
    glBegin's ten modes, split and flat-shaded as the GEs do, a quad by its normals too ([How the
    GEs assemble each mode](#how-the-ges-assemble-each-mode)); vertices, glColor, glIndex, glNormal
    and glTexCoord in every form, converted as the GEs convert them ([Colours](#colours)); glRect
    ([u.lo F9, FA](#glrect-ulo-f9-fa)); [the evaluators](#evaluators-uhi-b9-0e-f2-ulo-76-39);
  - the matrices, the [normal matrix](#normals-the-normal-matrix) as the GEs keep it, IRIX 6.2's
    colour matrix kept ([glMatrixMode](#ulo-8b-1-word-glmatrixmode)); glViewport, glDepthRange,
    glScissor, clip planes; lighting, two-sided, with
    [COLOR_MATERIAL](#color_material-ulo-56-and-ulo-98-0x0b57), lit once at the provoking vertex
    under [flat shading](#flat-shading-under-lighting), a directional light never a spot ([The
    equation](#the-equation)), in colour index by [the GEs' table rule](#colour-index-lighting) (the
    powers pow, the exponents the GEs' integers);
  - the depth, stencil and alpha tests, the masks (glIndexMask too), blending with its equations and
    colour, glLogicOp and GL_COLOR_LOGIC_OP, [fog](#glfog-ulo-a7-a8) in RGB and colour index,
    culling, glPolygonStipple, [glLineStipple](#gllogicop-ulo-a1-and-gllinestipple-ulo-9e),
    [glPolygonMode](#glpolygonmode-ulo-9d) with glEdgeFlag, [the polygon
    offset](#polygon-offset-uhi-2b-irix-62), smoothing and
    [multisampling](../re-hle.md#multisampling);
  - glClear with its values and masks, the draw and read buffers and the bank on display,
    [the accumulation buffer](#glaccum-ulo-86) of 12 and 24 bits;
  - textures ([u.hi 5F](#glteximage2d-from-patch-0918-uhi-5f), with IRIX 5.3's data by the kernel's
    IDMAs; [glTexEnv, glTexParameter and glTexImage2D between
    binds](#gltexenv-gltexparameter-and-glteximage2d-ulo-d4-d7-da)): every texel kind that u.hi 5F's
    word 9 names, [parts of a level](#part-of-a-level-gltexsubimage2d), [3D textures](#3d-textures),
    sharpen and detail, [colour tables](#sgi_texture_color_table-uhi-62-63-uhi-9d), [copies from the
    frame buffer](#glcopyteximage2dext-and-glcopytexsubimage2dext-uhi-60-then-uhi-ff),
    [glTexGen](#gltexgen-ulo-ab-ac) with the GEs' eye planes;
  - [glRasterPos and glBitmap](#glrasterpos-and-glbitmap), textured bitmaps too;
    [glDrawPixels](#gldrawpixels-and-glpixelzoom-uhi-8b-8a-84) in every format and type of
    libGLcore's tables, zoomed, through [the float path](#uhi-8a-the-float-path) with
    glPixelTransfer and [glPixelMap](#glpixelmap-and-map_color-ulo-b5-uhi-95), as indexes, stencil
    and depth, and [through the fragment operations](#gldrawpixels-fragment-operations);
    [glCopyPixels](#uhi-89-glcopypixels); [glReadPixels](#glreadpixels-uhi-87-86-ff); [IRIX 6.2's
    EXT_histogram and EXT_minmax](#ext_histogram-and-ext_minmax);
  - [glPushAttrib and glPopAttrib](#glpushattrib-and-glpopattrib-ulo-9f-a0), every readback
    libGLcore waits for ([Readbacks](#readbacks-not-in-bt2)), selection and feedback
    ([re-pick.md](../re-pick.md)), and a new context's defaults ([Make-current](#make-current)).
- **Not carried out**: lit colours in feedback (the HLE feeds back unlit ones); the float path's
  indexes and stencil ([The float path](#uhi-8a-the-float-path)), glCopyPixels' u.hi 88
  (cp_rectcopy_f: gt6's pix 77) and the colour-index transfer on its u.hi 89 ([u.hi
  89](#uhi-89-glcopypixels)); [glHint](#glhint-ulo-bf)'s hints for perspective and fog, which are
  kept for glGet; IRIX 6.2's convolution (u.hi 21's parameters are counted, and no trace has a
  kernel); u.hi 5F's fields but unsigned ones of up to 64 bits (logged once); IRIX 5.3's
  EXT_histogram and EXT_minmax (u.hi 90 and 92; its u.hi 91 and 93 answer zeros) and IRIS GL's
  histogram ([EXT_histogram and EXT_minmax](#ext_histogram-and-ext_minmax)).
- **Checked** against venice JIT, which runs SGI's microcode: on recorded sessions and live
  ([re-hle.md](../re-hle.md#results-offline)), by ogl's 47 tests and GLperf's scripts, cut by cut,
  and by injected probes for what no recorded session has ([re-tests.md](../re-tests.md)). Each
  section says how its command was checked.

## Conventions

- **Words** are 32 bits. Floats are IEEE singles; libGLcore converts doubles (`glVertex3d` ...) to
  singles itself, so the GE never sees a double. Integers go as they are (sign-extended bytes and
  shorts, zero-extended unsigned ones): the CP or GE converts them ([Vertex
  attributes](#vertex-attributes)).
- **GL's own enums** are the words almost everywhere (`glEnable(GL_LIGHT0)` is u.lo 98 {0x4000}).
  libGLcore translates three: glMatrixMode (`mmode_to_mmode`), glDepthFunc (`depthfunc_to_zfunc`) and
  glShadeModel (`sm_to_sm`), to IRIS GL's numbers (below).
- **How the words arrive.** Three kinds of sender, and the HLE's decoder already takes all three:
  - **plain stores**: the immediate calls (`__glvenim_Vertex3f`: `swc1 $f12, 0x4078; swc1 $f14,
    0x4000; swc1 $f4, 0x4000`), a tagged store then data stores;
  - **3-way blocks**: the vector forms (`glVertex3fv`: mark 0x0F02, tag 0x0F and count 3), and
    **glBegin / glEnd**, whose marks go into a stack slot ([Primitives](#primitives));
  - **in-band records: display lists.** `__glvenlc_*` compile a call into the list's data block as a
    header word (exactly the tag, e.g. 0x0000000F) and the data words (`__glvenlc_Vertex3f`: `li
    $t6, 0xF; sw $t6, 0($v0)`, then three floats); `__glvenle_Push` sends a block as tag-0 data
    words by 3-way, 60 words at a time, so the CP finds the records in-band. In IRIX 5.3, glBegin
    and glEnd inside a list are records of their own that make **plain tagged stores with word 0**
    (`__glvenle_Begin`: `sw $zero, 0x42B8 + mode * 8`; `__glvenle_End`: `sw $zero, 0x4040`); IRIX
    6.2's and 6.5.22's libraries write them in-band too (`__glvenlc_Begin`, 0x0DB0E3A8: {mode +
    0x57, 0}; `__glvenlc_End`, 0x0DB0D9FC: {8, 0}). So **every in-band command in bt2 is
    display-list data** (16,538 in its GL era), and its begins and ends are tagged (INFERRED: no
    immediate sender makes an in-band record; the other data senders, `__glvenle_Push`'s siblings
    for the evaluators' maps, aren't used by bt2).
- **Junk words**: an immediate glBegin / glEnd's word is whatever the caller's stack slot holds;
  glPushMatrix / glPopMatrix store 0. Ignore them.
- **Coordinate spaces**, as hle-irisgl.md's, with OpenGL's names: object -> eye (modelview) -> clip
  (projection) -> NDC -> window (glViewport, lower left pixel (0, 0)) -> raster (plus the window's
  origin, p.hi 1D: bt2's window is at raster (241, 113), 798 x 763). **Matrices** are OpenGL's
  column-major arrays, the same memory layout as IRIS GL's.
- **Errors.** libGLcore checks most arguments itself and records an error with `__glSetError`, which
  also sends it to the GEs as **u.lo AD {error}** (the hook at `gc + 0x1C40`, `sub_DB152FC`): the
  GEs keep the error for glGetError ([below](#ulo-ad-1-word-a-gl-error)). A rejected call sends
  nothing else. Some arguments it leaves to the GEs, which check them, each release in its own way
  ([Errors](#errors)).
- **SGI's names.** This page names commands by tag and by libGLcore's call. SGI's own names for
  the tags (`cp_opengl_enable`, `cp_opengl_viewport` ...: RealityEngine2's `gl/fcg_xcpcmds.h`,
  reached through RE2, so INFERRED) are in the microcode report's Appendix A
  (`build/re/ucode_versions/REPORT.md`, not in git), and GE commands are named by SGI's
  `gecmds.h`, carried to IRIX 5.3's and 6.2's `ge.u` along matched routines (the report's Appendix
  B: INFERRED; [re-hle.md](../re-hle.md#microcode-versions)). From GE command 0x68C on, 5.3's
  `ge.u` and patch 0918's (6.1's numbering) number their commands differently. Where this page had
  a name of its own for a command, SGI's is given with it.

## The state the commands share

The GEs keep it per context (in the state bank: re-hle.md); so does the HLE.

| State | Set by | Used by |
|---|---|---|
| matrix mode; modelview, projection, texture matrices and stacks; the normal matrix | u.lo 8B, 6B, 6C, 8C, 8D, 90, 8E, 8F | vertices, normals, light positions and spot directions (at the call) |
| current colour (RGBA, unclamped), index, normal, texture coordinate | u.lo 61-75, 6E, 6F, 7A, 7B, 70, 71, 27-38 | vertices; COLOR_MATERIAL |
| the primitive being assembled (mode, vertices so far) | u.lo 57-60, the vertex commands, u.lo 08 | drawing |
| shade model; cull face, front face; polygon mode | u.lo 94; u.lo 9B, 9C; u.lo 9D | primitives |
| viewport, depth range; scissor box | u.lo 91, 92; u.lo C8 | vertices; the scissor test, clears |
| enables | u.lo 98 / 99 | everything below |
| lights 0-7, materials (front, back), light model, colour material | u.lo 79, 7F, 77, 78, 80, 81, 56 | lit vertices |
| depth func and mask; stencil func, ops, mask; colour mask; index mask; blend func, equation, colour; alpha func; logic op | u.lo 95, 83; A5, A6, 84; A4; 82; A2, A3, 96; 9A; A1 | every fragment |
| clear colour, index, accumulation, depth, stencil | u.lo 88, 89, 8A | u.lo 87 |
| draw buffer; the bank on display | u.lo F1; p.hi 37 (the kernel) | every pixel, clears |
| colour mode, pixel layout, depth and stencil sizes, draw mode, double buffering | u.hi 37 / 50, u.hi 4F / 4E / 44 / 3E, u.lo BD (make-current) | everything |
| the GL error | u.lo AD, the GEs' own checks | glGetError (u.hi E8) |
| the window: origin, size, obscured, clip ID | p.hi 1D (the kernel) | every pixel |

**Defaults.** A new context's GE state starts at GL's defaults (INFERRED: what bt2 never sets
measured as GL's by injection into its state: the light model's ambient 0.2, light 5 black at (0,
0, 1, 0), shininess 0, cull face BACK, front face CCW, clear colour 0, clear depth 1.0). bt2 sets
the rest at make-current ([Buffers and frames](#make-current)).

## Summary

Counts are the CP's (`repipe --cmdseq`) for bt2's tags, and libGLcore's stores (and its display-list
records, which are the in-band counts) for the rest. They equal `gfx/hle.asm`'s `cmd_table` for
every command of bt2's GL era (66 tags) and every libGLcore sender, u.lo 39 included since its
count was corrected ([Word counts](#word-counts-and-cmd_table)).

| Tag | Words | OpenGL call(s) | Does | In bt2 |
|---|---|---|---|---|
| u.lo 57 ... 60 | 1 (0 / junk) | glBegin(mode): tag 0x57 + mode | begin POINTS ... POLYGON | 5C 43, 5F 143, 60 7 |
| u.lo 08 | 1 (0 / junk) | glEnd; glEvalMesh*, glDrawArraysEXT paths | end the primitive | 193 |
| u.lo AD | 1 | `__glSetError` (glBegin's bad mode, every rejected call; in a list `__glven_dlerror`) | record a GL error | 2 (0x500) |
| u.lo 0A / 0F / 14 | 2 / 3 / 4 | glVertex2f/d, 3f/d, 4f/d (and the v forms) | a vertex | 0A 1680, 0F 6272 |
| u.lo 0C / 11 / 16 | 2 / 3 / 4 | glVertex2i/s, 3i/s, 4i/s | a vertex, integers | |
| u.lo 72 / 73 | 3 / 4 | glColor3f/d, 4f/d | current colour | 72 6, 73 5880 |
| u.lo 74 / 75, 61 / 62, 69 / 6A, 67 / 68, 65 / 66, 63 / 64 | 3 / 4 each | glColor ub, b, us, s, ui, i | current colour, integers | |
| u.lo 70 / 71 | 1 | glIndexi/s; glIndexf/d | current index | |
| u.lo 6E / 6F / 7A / 7B | 3 | glNormal3f/d; 3i; 3s; 3b | current normal | 6E 915 |
| u.lo 36 / 38, 31 / 33, 2C, 27 / 29 | 1, 2, 3, 4 | glTexCoord 1f/1i, 2f/2i, 3 (all forms), 4f/4i | current texture coordinate | 31 1680 |
| u.lo 39 / 76 | 2 / 1 | glEvalCoord2, glEvalPoint2; glEvalCoord1 | evaluators | |
| u.lo 8B | 1 | glMatrixMode | 1 projection, 2 modelview, 3 texture; IRIX 6.2's 4 the colour matrix | 27 |
| u.lo 6B / 6C | 16 | glLoadMatrix, glLoadIdentity; glMultMatrix, glFrustum, glOrtho | load / multiply | 18 / 8 |
| u.lo 8C / 8D / 90 | 3 / 3 / 4 | glTranslate, glScale, glRotate | multiply | 7 / 3 / 18 |
| u.lo 8E / 8F | 1 (0) | glPushMatrix / glPopMatrix | the current stack | 18 / 18 |
| u.lo 91 / 92 | 4 / 2 | glViewport / glDepthRange | the window mapping | 1 / - |
| u.lo C8 | 4 | glScissor | scissor box | 1 |
| u.lo 98 / 99 | 1 | glEnable / glDisable (most caps) | enables | 62 / 91 |
| u.lo 94 | 1 | glShadeModel | 0 flat, 1 smooth | |
| u.lo 9B / 9C / 9D | 1 / 1 / 2 | glCullFace / glFrontFace / glPolygonMode | GL enums | |
| u.lo 77 / 78 | 6 | glMaterialf(v) / glMateriali(v) | a material parameter | 36 / - |
| u.lo 79 / 7F | 6 | glLightf(v) / glLighti(v) | a light parameter | 33 / - |
| u.lo 80 / 81 | 5 | glLightModelf(v) / glLightModeli(v) | the light model | - / 6 |
| u.lo 56 | 2 | glColorMaterial | face, mode | 7 |
| u.lo 95 / 83 | 1 | glDepthFunc / glDepthMask | depth test | 1 / - |
| u.lo A5 / A6 / 84 / 8A | 3 / 3 / 1 / 1 | glStencilFunc / Op / Mask, glClearStencil | stencil | 2 / 2 / - / 2 |
| u.lo A4 / 82 | 4 / 1 | glColorMask / glIndexMask | write masks | 15 / - |
| u.lo A2 / A3 / 96 | 2 / 1 / 4 | glBlendFunc / glBlendEquationEXT / glBlendColorEXT | blending | 7 / - / - |
| u.lo 9A / A1 | 2 / 1 | glAlphaFunc / glLogicOp | | 1 / - |
| u.lo 87 | 1 | glClear | the mask's buffers | 2 |
| u.lo 88 / 89 | 5 / 1 | glClearColor, glClearIndex, glClearAccum / glClearDepth | clear values | |
| u.lo A9 / AA | 1 | glLineWidth / glPointSize | floats | |
| u.lo F1 / F2 | 1 | glDrawBuffer / glReadBuffer | GL enums | |
| u.lo B6-BB | 1 | glPassThrough, glInitNames, glLoadName, glPushName, glPopName, glFeedbackBuffer | selection / feedback ([re-pick.md](../re-pick.md#feedback-and-opengls-selection-2026-12-03)): nothing drawn in render mode; the name stack kept in any mode | B8 8 |
| u.lo E5 / BC | 1 / 3 | glRenderMode / feedback's bitmaps and pixels | the mode; BITMAP, DRAW_PIXEL or COPY_PIXEL_TOKEN and the raster position ([re-pick.md](../re-pick.md#the-modes)) | |
| u.lo F3-F8 | 2-4 | glRasterPos2-4 f / i | the raster position ([below](#glrasterpos-and-glbitmap)) | |
| u.lo B0 / AE / AF / B1 | 1 / 32 / 38 / 2 | glBitmap: begin, a tile (two forms), the move | a bitmap ([below](#glrasterpos-and-glbitmap)) | |
| u.lo A7 / A8, 93, AB / AC, 9E, BE, BF, 86, 97 | ... | fog, clip planes, texgen, line stipple, edge flag, hints, accumulation, sample mask | not in bt2 ([below](#commands-bt2-doesnt-send)) | |
| u.lo F9 / FA | 4 | glRect f/d / i/s | a GL_POLYGON ([below](#glrect-ulo-f9-fa)) | |
| u.lo 9F / A0 | 1 | glPushAttrib / glPopAttrib | the GEs' part of the state ([below](#glpushattrib-and-glpopattrib-ulo-9f-a0)) | |
| u.hi 7C, F6, 8B / 8A, 84, 8F | 2, 1, the tag's / the tag's, 2, the tag's | glDrawPixels (its format and type, the unpacker, the image), glPixelZoom, glPixelTransfer | an image at the raster position ([below](#gldrawpixels-and-glpixelzoom-uhi-8b-8a-84)) | |
| u.hi 37 + 50, u.lo BD, u.hi 4F, 4E, 44, 3E | 1, 1, 4 (5.3), 1, 1, 7, 5 | make-current (`__venice_config`) | colour mode, pixel layout, sizes, draw mode | 1 each |
| u.hi 72 | 1 | glXSwapBuffers (word 0), glFinish (word 1, then waits) | flush | 1 |
| u.hi E7 / E8 / EE / E2 / ED | 1 each | glGet* / glGetError / the current values / glGetClipPlane / glGetPolygonStipple (`venice_get`, `venice_get_special`) | readbacks ([below](#readbacks-not-in-bt2)) | |
| u.lo 7C / 7D / 7E | 3 each | glGetLight / glGetMaterial / glGetTexGen (`venice_get_special2`) | readbacks | |
| u.hi 91 / 93 | 2 each | glGetHistogramEXT / glGetMinmaxEXT | readbacks (IRIX 6.2's: [EXT_histogram and EXT_minmax](#ext_histogram-and-ext_minmax)) | |
| p.hi 37 | 1 (3 from 6.1 and 0918) | the kernel, at activations and swaps (0918: as it makes a window, {x, y, n}) | the bank on display; 0918's: the corner and the pixel buffer's number of what is read | 3 |
| p.hi 39 | 2 (0918) | the kernel, before activations and after swaps | the bank on display of the drawable drawn to, then of the one read ([p.hi 37](#phi-37-the-bank-on-display-the-kernels)) | 2 |

### Tags shared with IRIS GL

| Tag | The same words and meaning as IRIS GL's? |
|---|---|
| u.lo 08 | yes: the end, its word junk (OpenGL's lists send 0, IRIS GL `$t6`); but the primitive it ends is OpenGL's (u.lo 57-60), with OpenGL's flat-shading vertex for polygons |
| u.lo 0A, 0F, 14, 0C, 11, 16 | yes |
| u.lo 31 | yes (s, t) |
| u.lo 6B, 6C | yes (the same memory layout) |
| u.lo 8B | yes: 1, 2, 3; OpenGL never sends 0 |
| u.lo 8C, 8D | yes; glScalef's effect on normals follows ge.u's API word ([Normals](#normals-the-normal-matrix)) |
| u.lo 8E, 8F | yes (OpenGL's word 0, IRIS GL's 0xDEADBEEF: junk) |
| u.lo 95 | yes: 0-7 (libGLcore subtracts 0x200) |
| u.lo 82, 83, 84 | yes: index mask, depth mask, stencil mask |
| u.lo 96, A9, AA, B7 | yes (OpenGL doesn't clamp u.lo 96's floats in the library) |
| u.hi 37, 50, 4E, 4F | yes |
| u.hi 44 | words 0-4 as IRIS GL's; words 5, 6 the depth and stencil sizes where IRIS GL sends 0 |
| u.hi 3E | words 0, 1 the sizes as IRIS GL's; word 2 (the depth test) always 0: OpenGL's test is GL_DEPTH_TEST |
| u.hi 72 | word 0 as IRIS GL's; OpenGL's glFinish sends 1 and waits |
| u.hi 4A | yes (displacepolygon / glPolygonOffsetEXT, a float) |

## Primitives

### u.lo 57 + mode (1 word): glBegin

| mode | GL | Tag | CP handler (state 0) | The same handler as IRIS GL's |
|---|---|---|---|---|
| 0 | POINTS | u.lo 57 | 4F89 | u.lo 01 `bgnpoint` |
| 1 | LINES | u.lo 58 | 60FF | (OpenGL's own) |
| 2 | LINE_LOOP | u.lo 59 | 3B3E | u.lo 03 `bgnclosedline` |
| 3 | LINE_STRIP | u.lo 5A | 3DF3 | u.lo 02 `bgnline` |
| 4 | TRIANGLES | u.lo 5B | 5E62 | (own) |
| 5 | TRIANGLE_STRIP | u.lo 5C | 556C | u.lo 05 `bgntmesh` |
| 6 | TRIANGLE_FAN | u.lo 5D | 5C60 | (own) |
| 7 | QUADS | u.lo 5E | 603B | (own) |
| 8 | QUAD_STRIP | u.lo 5F | 53B6 | u.lo 06 `bgnqstrip` |
| 9 | POLYGON | u.lo 60 | 6257 | (own: IRIS GL's `bgnpolygon` is 504E) |

- **The sender** (CONFIRMED, code). `__glvenim_Begin`: `slti $at, $a0, 0xA`; for a mode below 10 it
  sets `dword_15A4` (inside begin / end) and makes a one-word 3-way block whose start mark is
  `(mode << 8) + 0x5700 | venice_fifo_base`: tag 0x57 + mode. A mode of 10 or more sends **u.lo AD
  {0x500}** (GL_INVALID_ENUM) instead (`li $t8, 0x500; sw $t8, 0x4568`). It doesn't check for a
  begin inside a begin. In a display list, `__glvenle_Begin` stores 0 to 0x42B8 + mode x 8.
- **The word** is 0 from a display list (all of bt2's: 43, 143 and 7), the caller's stack slot from
  an immediate call: junk either way. The handlers take it and change the CP's STATE (commands.md),
  and the vertex commands then dispatch by state (bt2: 4D, 4E, then 50 / 4F alternating after u.lo
  5C; 58 / 59 after u.lo 5F; 66, 67, 68 after u.lo 60). libGLcore's evaluator paths
  (`glEvalMesh1/2`) store u.lo 57, 5A and 5F themselves.

### u.lo 08 (1 word): glEnd

`__glvenim_End` clears `dword_15A4` and makes a one-word 3-way block with tag 0x08 (mark `0x800 |
base`): word junk. `__glvenle_End` (lists) stores 0 to 0x4040: bt2's 193 are all {0}. The vertex
array paths (`glvarray_*`) and the evaluators store u.lo 08 too. As IRIS GL's u.lo 08: the end of
any primitive (CONFIRMED, the CP's dispatch: one entry per begin's states).

### How the GEs assemble each mode

Measured by injection into bt2's state (identity matrices, lighting and culling off, flat shading,
each vertex a distinct colour; `rerast --polys` for the triangles, the flat colour from registers
0x17 / 0x1A / 0x1D; frame buffers for lines and points). Every row CONFIRMED:

| Mode | Triangles / segments | Flat colour from | Left over |
|---|---|---|---|
| POINTS | one a vertex | its own | |
| LINES | (0, 1), (2, 3) ... | each segment's second vertex | an odd last vertex dropped |
| LINE_STRIP | (0, 1), (1, 2) ... | each segment's second vertex | 1 vertex: nothing |
| LINE_LOOP | the strip, then (last, 0) | second vertex; the closing segment **v0** | 2 vertices: (0, 1) and (1, 0), the second over the first |
| TRIANGLES | (0, 1, 2), (3, 4, 5) ... | each triangle's last vertex (v2, v5) | a partial triangle dropped (7 vertices: 2 triangles) |
| TRIANGLE_STRIP | (0, 1, 2), (1, 2, 3), (2, 3, 4) ... | each triangle's newest vertex | under 3: nothing |
| TRIANGLE_FAN | (0, 1, 2), (0, 2, 3), (0, 3, 4) ... | the newest vertex | |
| QUADS | each quad (0, 1, 2, 3) **split by its normals** (below): with equal ones as (0, 1, 3) and (1, 2, 3) | the quad's last vertex (v3), both triangles, either split | a partial quad dropped (9 vertices: 2 quads) |
| QUAD_STRIP | quad i = (2i, 2i+1, 2i+3, 2i+2), split by its normals as a QUADS quad: with equal ones as (2i, 2i+1, 2i+2) and (2i+1, 2i+2, 2i+3) | v(2i+3), **both triangles** | an odd last vertex dropped |
| POLYGON | a fan from v0: (0, 1, 2), (0, 2, 3) ...; **4 vertices a quad**, split as QUADS (with equal normals (0, 1, 3) and (1, 2, 3): CONFIRMED 2026-11-28, `rerast --polys` in bt2's state, 3-8 vertices: hle-irisgl.md's u.lo 04 too) | **v0**, every triangle | under 3: nothing |

**A quad's split** (2026-12-04, CONFIRMED: ge.u's code and the probes below). ge.u splits a quad
(q0, q1, q2, q3) by its vertices' normals: ge_master.u's sub_FFEC08B8 (6.2's Crimson build; 5.3's
ge.u has the same code at sub_FFECEE78), called for every GL_QUADS quad through the routine pointer
at GE address 0x38A0 (the context's word 0x6BCC, which every context setup sets to it), and its twin
sub_FFEC0A70 for a polygon of 4, compute n0.n2 and n1.n3 in single precision, each (x x' + y y') + z
z', and compare them with `pfle.sd` (CC set unless n0.n2 <= n1.n3). Set, the triangles come from the
table at 0xFFEFD574, **(q0, q1, q2) and (q2, q3, q0)**: split along q0-q2; clear, from 0xFFEFD58C,
**(q3, q0, q1) and (q1, q2, q3)**: along q1-q3. Both triangles' third edge is the hidden one (the
same flags, 0x301). A quad strip's quads go the same way, as (s0, s1, s3, s2) (fbq1: the strip's
feedback is the quad's). The normals are the ones each vertex was sent with: lit or not, not
normalised (lengths 2, 1, 2, 1 split along q0-q2) and not transformed (a modelview scaling z by 4
didn't change it); depth and colours play no part. So with no normal command in the primitive (every
vertex the same normal) n0.n2 = n1.n3 and the split is q1-q3, which is why every earlier measurement
saw (0, 1, 3) and (1, 2, 3). An evaluated surface's vertices carry the evaluator's normal: with
AUTO_NORMAL the partials' cross product normalised (ev2's saddle: its raw cross products tie, yet
two of its four quads split along q0-q2, as the normalised ones say). Flat shading is unchanged:
v3's colour on both triangles of a QUADS quad, v0's on a polygon's, either split. IRIS GL's polygon
of 4 and qstrip quads split the same way (qdi1).

Seen by injection in gt3's eval2 cell (probes qd1, qd2, ev2), powerflip's context (qdi1) and bt2's
feedback (fbq1), venice JIT's triangles against ge.u's tables. **HLE** (qsplit, 2026-12-04): the
rule with the vertices' own normals, the triangles in the GEs' order (the q1-q3 split's first put
as (q0, q1, q3) when drawing, the same triangle); before it, a lit or normal-carrying quad that the
GEs split along q0-q2 was drawn the other way (ev2: vis=339 of 2204).

- **This is GL's flat-shading table** (the last vertex of each primitive, the first of a polygon). It
  differs from IRIS GL's `bgnpolygon`, whose fan takes its last vertex's colour (hle-irisgl.md): the
  two have different CP handlers.
- **HLE:** with `VK_EXT_provoking_vertex` LAST, strips, fans and triangles need nothing (the newest
  vertex is last: a strip's odd triangles as (i+1, i, i+2)); emit a **polygon's** fan triangle as
  (vi, vi+1, v0) (the same winding as (v0, vi, vi+1)) so v0 provokes; QUADS' (0, 1, 3), (1, 2, 3)
  need nothing; a quad strip's first triangle (2i, 2i+1, 2i+2) must carry v(2i+3)'s colour (as IRIS
  GL's qstrip), which only the CPU can give it.
- **Facing** (CONFIRMED, culling on): a counter-clockwise triangle in window coordinates (y up) is
  front-facing with the default front face (CCW). Every triangle of a strip and of a quad strip takes
  the first triangle's facing (GL's rule: all culled or none), fans, quads and polygons their
  vertices' order. **u.lo 9B** glCullFace {0x404 FRONT, 0x405 BACK, 0x408 FRONT_AND_BACK} and **u.lo
  9C** glFrontFace {0x900 CW, 0x901 CCW} do as GL says (front culled the other half; CW swapped them;
  FRONT_AND_BACK culled everything); culling is GL_CULL_FACE (u.lo 98 {0x0B44}). bt2 never sends
  u.lo 9B or 9C: BACK and CCW are the context's defaults. **HLE** (hgl_glcullface, hgl_glfrontface,
  cull_set; 2026-11-28): the raster's culling from GL_CULL_FACE, glCullFace's faces and glFrontFace.
  tex_cube (rec9) draws its box with glFrontFace(GL_CW) and culling: without glFrontFace it shows
  the box's outside face instead of its inside.

### Pixels: the vertex grid, lines, points

- **The grid** (CONFIRMED: six positions whose window coordinates are exact in single precision,
  both axes, and ten others): each window coordinate goes to **(floor(16 v + 3/128) + 1/2) / 16**: a
  value on a 1/16 line goes to the cell above (640.0 -> 640.03125, 494.5 -> 494.53125, 739.75 ->
  739.78125), and so does one within 3/2048 pixel below a line; others to their cell's middle
  (643.1172 -> 643.09375). The 3/128 is CONFIRMED by injection, in x and in y: into GLperf's detail
  state on 6.2 (2026-12-06, gt6 172:522: triangles with one vertex 0.00130 to 0.00170 pixel below a
  line, read from the planes and edges venice JIT's GEs send), where 0.001461 below went to the cell
  above and 0.001469 didn't (3/2048 = 0.0014648), and for 400 line ends under u.hi 3A {1} and {0}
  and 600 points fed back (2026-12-31, probe vg2). It decides about pixels: of the 720 vertex
  coordinates of GLperf's tex 32, 18 lie that near below a line, and with a plain floor 7 of its 120
  triangles, drawn at one texel a pixel, turn from magnified to minified or back (re-raster.md
  "Sharpen and detail"). The raster position is on the same grid
  ([glRasterPos](#glrasterpos-and-glbitmap)). The context is in subpixel mode 1 (u.hi 3A {1} changed
  nothing; {0} snapped to the pixel centre minus 1/1024, as IRIS GL's subpixel(0)). **IRIS GL's
  rounds the other way on a grid line** (640.0 -> 639.96875, 640.25 -> 640.21875, 640.75 ->
  640.71875), its margin 1/2048 pixel above the line
  ([hle-irisgl.md](hle-irisgl.md#uhi-2e-7-words-the-viewport-and-the-depth-range)). INFERRED: both
  paths round a place to 1/1024 pixel, OpenGL's from a viewport's centre 1/1024 too high, IRIS GL's
  from one 1/1024 too low. It matters wherever integer coordinates meet an orthographic projection.
  gl.vert has both (`GL_MARGIN`): an OpenGL record carries the flag `GL_F_GLSNAP` (gfx.inc) and
  takes this rule.
- **Lines** (CONFIRMED, width 1): the pixels whose centre's major coordinate lies between the snapped
  ends, in the column (row) containing the line, as hle-irisgl.md's rule; with OpenGL's snap a
  vertex at a pixel centre lands 1/32 above it, so (500.5, 300.5)-(540.5, 300.5) drew x 501-540: the
  end with the smaller major coordinate is left out (IRIS GL's ends are the other way round). Wide
  lines: width 5 drew 5 rows (minor - 2 .. minor + 2).
- **45 degrees** (2026-12-05, probe wl1, venice JIT's raster words): the GEs take |dx| = |dy| as
  x-major (E3 along x, all four directions), so a wide line's band is rows. gl.vert's segments come
  through NDC, which can make a tie a hair y-major: `x_major` counts |dx| within 1/64 pixel of |dy|
  as x-major, without which wl1's (240.5, 80.5)-(200.5, 120.5) has its end pixels swapped.
- **Ties** (2026-12-05, probe wl5): where a band's side passes exactly through pixel centres, the
  GEs' E1 / E2 there come out a few units of 2^-19 off zero either way (-7 to +12 in wl5's 34
  ties; CONFIRMED from venice JIT's raster words: E1 = -4 where the exact value is 0), and that
  sign picks the pixel; the exact rule would be E >= 0 (the side whose E is 0 drawn). The HLE
  takes the device's rule, and the GEs' arithmetic isn't modelled, so about half the ties differ:
  wl5's 24 pixels, and gt6's line cuts' last pixels (prim 16, 17, 20, 21: 30, 30, 14 and 30).
- **Smooth lines** (venice JIT draws their planes, re-raster.md "Edge primitives' fragments"): the
  GEs' planes for a smooth line are GL's interpolation taken half a pixel towards its start, a
  vertex's colour and depth reached half a pixel past it (probe ln1, venice JIT's raster words: five
  lines each way, the start pixel's colour GL's less 0.5000 +- 0.0001 of a pixel's step, the depth
  within 1/10,000). gl.vert's `smooth_line` carries its corners' values on so (gt6's prim 15 and 19:
  628 and 1,043 pixels past 16 / 4095 down to 85 and 130).
- **Points** (CONFIRMED): the pixel containing the snapped point; size 9 a 9 x 9 square, c - 4 .. c
  + 4. Lines and points take u.lo A9 / AA's float as IRIS GL's do (the same tags and handlers;
  libGLcore rejects sizes <= 0 with GL_INVALID_VALUE), but in an OpenGL context the GEs round them:
  6.2's ge.u `sub_FFEC4F88` keeps int(w + 1/2) (the double sum truncated) as the width unless line
  smoothing is on, and as the size unless point smoothing is on (ctx + 0x6D60, the context's OpenGL
  flag; CONFIRMED from its code), GL's aliased rule, where IRIS GL's linewidthf(3.5) keeps 3.5
  (hle-irisgl.md "Pixels"). venice HLE rounds them so (hlegl.asm, the record's [17]). There is no
  least width: one under 1/2 is 0, and lines and points so thin aren't drawn at all (CONFIRMED by
  injection into 6.2's and 6.5.22's GEs, 2027-01-01).

### u.lo AD (1 word): a GL error

| Word | Meaning |
|---|---|
| 0 | the GL error: 0x500 INVALID_ENUM, 0x501 INVALID_VALUE, 0x502 INVALID_OPERATION, 0x503 STACK_OVERFLOW, 0x504 STACK_UNDERFLOW, 0x505 OUT_OF_MEMORY |

- Sent by `sub_DB152FC`, the venice back end's error hook (installed at `gc + 0x1C40` by the context's
  creation), which `__glSetError(error)` calls after recording the error in the library's context
  (CONFIRMED, code); by glBegin for a bad mode; and in a display list by `__glven_dlerror`, which
  compiles a record {0xAD, error} for an error found at compile time.
- ge.u's handler (GE command 0x5D0, `GE_OPENGL_SET_ERROR`, 0xFFEEF6F8) writes the error word at
  0xFFF36DDC; ge.u records errors of its own the same way (an unknown glEnable cap: `mov 0x500, r16;
  call sub_FFEEF6A8`). glGetError reads it back (u.hi E8). The first error stays until it is read
  and later ones are dropped, u.lo AD's and the GEs' own alike (CONFIRMED by injection on 5.3, 6.2
  and 6.5.22, 2027-01-01).
- **bt2's two** (cmdseq 31226-31227, in-band) are display-list records: GL_INVALID_ENUM from two
  calls in the sphere's list, between glEnable(GL_COLOR_MATERIAL) and glEnable(GL_LIGHT0), that
  compiled to nothing else (INFERRED: `__glven_dlerror`'s records; which calls isn't known).
- SGI's name for the tag is `cp_opengl_set_error` (INFERRED), as for the GE command it sends; Ty's
  name for it, "begin" (in the command map's pages), is its first sender's.
- **HLE** (`gl_err`): the error is kept per context for glGetError; nothing is drawn.

### Errors

What the GEs refuse themselves. CONFIRMED by injection, glGetError and glGet after each call,
2027-01-01: on 6.2 (probe er1), on 6.5.22, which answers as 6.2, and on 5.3 (probe er2). A refused
call changes nothing.

| Call | Refused on 6.2 and 6.5.22 | Error | 5.3 |
|---|---|---|---|
| glStencilFunc, glStencilOp | a func or an op that isn't GL's | 0x500 | the same |
| glBlendFunc | a source but 0, 1, 0x302-0x308 and 0x8001-0x8004; a destination but 0, 1, 0x300-0x305 and 0x8001-0x8004 | 0x500 | the same |
| glBlendEquationEXT, glLogicOp | a mode but 0x8006-0x8008, 0x800A, 0x800B and 0x0BF1; an opcode outside 0x1500-0x150F | 0x500 | the same |
| glDrawBuffer, glReadBuffer | a mode that isn't GL's, or a buffer that the window hasn't ([below](#ulo-f1-1-word-gldrawbuffer)) | 0x500, 0x502 | a mode past AUX3: 0x500, not 0x502 |
| glMaterial | a SHININESS outside 0 to 128 | 0x501 | the same |
| glLight | a SPOT_EXPONENT outside 0 to 128, a SPOT_CUTOFF outside 0 to 90 and not 180, an attenuation below 0 | 0x501 | takes them all |
| glFog | a FOG_MODE that isn't GL's; a FOG_DENSITY below 0 | 0x500; 0x501 | takes them, and glGet gives them back |
| glTexGenfv, glTexGeniv | a mode that isn't GL's | 0x500 | no error; the mode stays as it was |
| glPushMatrix, glPopMatrix | a push onto a full stack, a pop of the last matrix | 0x503, 0x504 | the same |
| glEnable, glDisable | a cap that the release doesn't know ([the caps](#glenable--gldisable-ulo-98--99-1-word)) | 0x500 | the same |

Patch 918's GEs check the buffers as 6.2's do and the lights, the fog and texgen as 5.3's (INFERRED:
measured in an IRIS GL context, as no OpenGL one of 918 is recorded). `VF_CHECK` tells them apart.

**libGLcore refuses the rest itself**, and a program can't notice what the GEs would have said
(CONFIRMED from the three releases' code; the routines that compile display lists weren't read):
glHint, glFrontFace, glCullFace, glPolygonMode, glShadeModel, glDepthFunc, glAlphaFunc, glClipPlane,
glColorMaterial, glLineWidth, glPointSize, a size below 0 in glScissor or glViewport, every pname
and glMaterial's face, glLight's light and glTexGen's coordinate, glTexGeni's and glTexGenf's mode,
and on 5.3 glDrawBuffer's mode. The HLE doesn't check those.

**What the HLE doesn't follow** (a difference kept): a glEnd without its glBegin, a glBegin inside
another and a command that isn't allowed between the two record 0x502 on the GEs, which also write a
line on the console. After glTexGen has refused SPHERE_MAP for R or Q, glGetTexGen on 6.2 and 6.5.22
answers SPHERE_MAP all the same; the HLE answers the mode in force.

## Vertex attributes

The GEs' values were read from the vertex table (words 0-3 the object vertex, 24-27 the colour x
4095), with lighting off; normals through a diffuse light from +x (CONFIRMED by injection unless
said).

### Vertices

| Tag | Words | Meaning |
|---|---|---|
| u.lo 0A | x, y | z = 0, w = 1 |
| u.lo 0F | x, y, z | w = 1 |
| u.lo 14 | x, y, z, w | |
| u.lo 0C / 11 / 16 | integers (2, 3, 4) | the same, each converted to a float: (3, -2) -> (3.0, -2.0) |

The same words as IRIS GL's u.lo 0A / 0F / 14 / 0C / 11 / 16 (libGLcore's `glVertex2s` sign-extends
the shorts into u.lo 0C). A vertex takes the current colour, normal and texture coordinate, which
stay current across primitives (bt2's floor: one normal before 20 strips).

### Colours

| Tag | Words | Call | Becomes (0..1) |
|---|---|---|---|
| u.lo 73 / 72 | r, g, b, a / r, g, b | glColor4f/d / 3f/d | as given; color3 sets alpha 1; in colour-index mode nothing, as each form below (CONFIRMED by injection: probe gcu2's glGet) |
| u.lo 75 / 74 | bytes 0-255 (`andi 0xFF`) | glColor4ub / 3ub | c / 255 (128 -> 0.50196) |
| u.lo 62 / 61 | signed bytes, sign-extended | glColor4b / 3b | **c / 127** (127 -> 1.0, 64 -> 0.50394, -128 -> -1.00787); GL says (2c + 1) / 255 |
| u.lo 6A / 69 | 0-65535 | glColor4us / 3us | c / 65535 |
| u.lo 68 / 67 | signed shorts | glColor4s / 3s | **c / 32767** (16384 -> 0.500015); GL: (2c + 1) / 65535 |
| u.lo 66 / 65 | unsigned ints | glColor4ui / 3ui | c / (2^32 - 1) |
| u.lo 64 / 63 | ints | glColor4i / 3i | c / (2^31 - 1) |
| u.lo 70 / 71 | index (int / float) | glIndexi/s / glIndexf/d | colour-index mode, the nearest index, a half up (17.5 -> 18, 16.5 -> 17, 17.49 -> 17, 17.7 -> 18: CONFIRMED); nothing in RGB mode (CONFIRMED) |

- **Out of range:** an unlit vertex's channel above 1 comes out 1 (glColor4f(2, -1, 7.21, 1.5) ->
  (1, -1, 1, 1)); below 0 it isn't clamped, as with IRIS GL's c4f. **GL_COLOR_MATERIAL takes the
  colour unclamped**: (7.21, 0, 0) into the ambient material under a light ambient of 0.125 lit
  0.9012 = 7.21 x 0.125, and 2.0 lit 0.25 (CONFIRMED). The lit result is clamped to 1, and one below
  0 stays below 0 (CONFIRMED by injection: fed back -1, -0.5, -1). So bt2's pool colours (7.21, 0,
  0, 7.21) fading outwards light to (min(1.45 c, 1), 0, 0) with the model's and lights 3 and 4's
  ambients ([Lighting](#lighting)). GL clamps unlit colours to [0, 1]: the HLE should, and must not
  clamp before lighting.
- **glIndex** (`hgl_glindexi`, `hgl_glindexf`): u.lo 70 sends the integer, which the GEs take as
  unsigned (CONFIRMED by injection, 2027-01-01), u.lo 71 the float as given; the current index,
  which a colour-index window's vertices take and an RGBA window's GEs don't keep (CONFIRMED by
  injection into bt2's state switched to colour index, venice_indexMode(12)'s u.hi 37 {0}, u.hi 50
  {4095.0}: 0x123, 17.7, 17.5, 16.5 and 17.49 drew the JIT's indexes, HLE = JIT). **The GEs keep the
  colour and the index in one place** (CONFIRMED by injection 2026-12-07, glGet's answers: probes
  gcu1, gcu2): CURRENT_INDEX is the colour's red in RGB mode (0.25 after glColor4f(0.25, ...)),
  CURRENT_COLOR's red the index in colour-index mode (17.5 after glIndexf(17.5)), and glColor
  changes nothing there; the HLE keeps the two apart and answers so (`hgl_glcur`), and its glColor
  handlers do nothing in colour-index mode. Whether a context switched between the modes draws with
  the other mode's value isn't known (GUESS that it does: one place). **Past the clamp**, u.hi 50's
  largest index (255.0 in gt5's 8-bit window, 4095.0 in a 12-bit one), ge.u's vertex loop (IRIX
  6.2's 0xFFE63FC0, in colour-index mode) gives vertices 0 and 1 of each three the largest and the
  third [0x351C], which nothing writes by name (CONFIRMED from its code). The third's comes out 1:
  the RGB clamp's 1.0, which an RGB vertex's channels above 1 take (INFERRED: gt5's ci_indexmask
  rectangle, under 255, ramps from 255.5 to 1.5 toward its third corner, (x2, y2), a slope of
  -0x7F00 / 4096 a pixel, and hle-irisgl.md's `color(0x123)` gave 1 on a triangle's third vertex).
  So the JIT draws 4095 (0x1005, -1, -3.0 and 5000.4 alike) with stripes toward one corner. The HLE
  clamps every vertex to the largest (`hgl_cimax`, gl.vert; 4095 before a u.hi 50) and doesn't make
  the third vertex's 1 (OPEN: it needs the GEs' vertex groups), negatives 0 (the JIT's 4095 for -3.0
  isn't understood: ge.u's compare is signed; an integer's -1 is unsigned and so past the clamp). No
  program found sends one (glIndexi's callers on the 6.2 disks: SceneViewer, ivview, moviemaker,
  perfly_ogl).
- libGLcore sends the integers raw, a tag per type, so the conversions are the microcode's, each form
  with its own CP handler (25EF ... 26D1). INFERRED: the CP's (`cp.u`'s versions differ in u.lo 78,
  7F and 81's integer conversions: [The commands](#the-commands)).

### Normals

| Tag | Words | Call | Becomes |
|---|---|---|---|
| u.lo 6E | nx, ny, nz (floats) | glNormal3f/d | as given |
| u.lo 6F | ints | glNormal3i | c / (2^31 - 1) |
| u.lo 7A | sign-extended shorts | glNormal3s | c / 32767 |
| u.lo 7B | sign-extended bytes | glNormal3b | c / 127 (64 -> 0.5039; GL: 0.5059) |

The HLE converts them so (`hgl_n3i`, `hgl_n3s`, `hgl_n3b`). CONFIRMED by injection into bt2's state:
one quad each lit by a directional light, the normal (0.6, 0, 0.8) as floats and as bytes (76, 0,
102), shorts (19660, 0, 26214) and ints (0x4CCCCCCC, 0, 0x66666666) drew the same colours in venice
JIT and the HLE.

### Texture coordinates

| Tag | Words | Call |
|---|---|---|
| u.lo 36 / 38 | s (float / int) | glTexCoord1f/d / 1i/s |
| u.lo 31 / 33 | s, t | glTexCoord2f/d / 2i/s (the same u.lo 31 as IRIS GL's t2f) |
| u.lo 2C | s, t, r | glTexCoord3f/d, **and 3i / 3s with their integers' bits** (`__glvenim_TexCoord3i`: `sw $a0, 0x4160`: a libGLcore bug, INFERRED) |
| u.lo 27 / 29 | s, t, r, q | glTexCoord4f/d / 4i/s |

From libGLcore's code; not measured: with texturing off the GE doesn't fill the vertex table's s,
t, r, q (all 0 for every form). bt2 sends 1,680 glTexCoord2f for its floor but enables no texture
(the demo's `floor.rgb` isn't on the disk: re-raster.md), so they matter only while texturing is
on. The HLE carries out u.lo 31, 2C, 33, 36 and 38 (IRIS GL's `t3f` is u.lo 2C,
and recc2's projtex sends 5,180), r through the texture matrix like s and t, and
glTexCoord4 (u.lo 27, 29: `hgl_t4f`, `hgl_t4i`, the integers as they are): q is the coordinate's
own, through the texture matrix like the others and divided out a pixel at a time, and every
shorter form sets it to 1, as GL says. CONFIRMED by injection into qt3's (GLQuake's) state: a quad
with q 2 and s, t 0-2 drew the texture once over, as venice JIT did, and a glTexCoord2f after a
glTexCoord4f with q 4 drew with q 1 in both.

### No IRIS GL "unlit" rule

hle-irisgl.md's rule that a colour after the last normal leaves vertices unlit under LMC_COLOR
doesn't hold for OpenGL: normal, then glColor4f, then a vertex, with lighting on and
COLOR_MATERIAL off, lit the vertex (CONFIRMED). The HLE's per-vertex "unlit" bit stays 0 for OpenGL.

## The transformation

### u.lo 8B (1 word): glMatrixMode

`__glvenim_MatrixMode` sends `mmode_to_mmode[mode - 0x1700]` = {2, 1, 3} (CONFIRMED, the table at
0xDB0F700): MODELVIEW 2, PROJECTION 1, TEXTURE 3, IRIS GL's MVIEWING, MPROJECTION and MTEXTURE, the
same words and meaning as IRIS GL's u.lo 8B. OpenGL never sends 0 (MSINGLE). No range check: a bad
mode reads past the table. bt2 sends 1 and 2, and loads its viewing transform into the
**projection** matrix (16648-16655: identity, glFrustum's matrix, a look-at rotation, a translate),
leaving the modelview the identity.

**IRIX 6.2: the colour matrix (mode 4).** 6.2's libGLcore sends SGI_color_matrix's GL_COLOR as
**4** (vl7's stream: a glCopyPixels(GL_DEPTH), [below](#uhi-8a-the-float-path)). 6.2's ge.u keeps
it apart (CONFIRMED from its code, the 6.2 CD's ge.u, `build/ip17/ida62/ge62.lst`, whose addresses
these are, and by injection, probe cmat1, 2026-12-08):
- GE_MATRIXMODE (`sub_FFEA8928`) keeps the mode; in an OpenGL context GL_MATRIX_MODE comes from its
  table at 0xFFF12534, {-, PROJECTION, MODELVIEW, TEXTURE, COLOR}: 0x1800 after mode 4.
- Its load (`sub_FFEA8430`) puts mode 4's matrix at 0x3170, a matrix of its own; the modelview
  isn't touched. A multiply goes on the right, as the others' (C = C x M).
- Its stack holds two (GE_PUSHMATRIX `sub_FFEA7888`: the depth at ctx + 0x22F0, the one below at
  ctx + 0x2300). A third push is GL_STACK_OVERFLOW (0x503), a pop of the last GL_STACK_UNDERFLOW
  (0x504), each leaving the stack as it was (GE_POPMATRIX `sub_FFEA7B70`; probe cmat1).
- A context's set-up (`sub_FFEA89F0`) loads it with the identity; the reset at a switch into or out
  of MSINGLE (`sub_FFEA87D0`) leaves it.
- glGet answers COLOR_MATRIX_SGI (0x80B1) with the stack's top, 16 floats from word 2 in the
  order loaded, and COLOR_MATRIX_STACK_DEPTH_SGI (0x80B2) with the depth, 1 or 2.

**HLE** (`gfx/hlegl.asm` `hgl_mmode`, `top`, `hgl_push`, `gls.cm`): mode 4 is the colour matrix,
loaded, multiplied, pushed and popped as above, with those two errors, and those glGets answered.
Nothing applies it: the HLE's pixel transfers don't take a colour matrix (not carried out).

### u.lo 6B / 6C (16 words), u.lo 8C / 8D (3), u.lo 90 (4), u.lo 8E / 8F (1)

| Tag | Words | Call |
|---|---|---|
| u.lo 6B | the matrix, column-major | glLoadMatrixf/d; **glLoadIdentity** sends the identity this way |
| u.lo 6C | the matrix | glMultMatrixf/d; **glFrustum and glOrtho** compute their matrix in double on the CPU and send it this way (errors 0x501 for a zero-size volume, 0x502 inside begin / end) |
| u.lo 8C / 8D | x, y, z | glTranslate / glScale |
| u.lo 90 | angle, x, y, z | glRotatef/d: the angle in **degrees**, the axis as given |
| u.lo 8E / 8F | 0 | glPushMatrix / glPopMatrix |

- The same words and composition as IRIS GL's (CONFIRMED there; here through lighting and drawing).
- **glRotate's axis is normalised by the GE**: a light sent under glRotatef(90, 0, 0, 5) lit +y
  normals, as under (0, 0, 1); (0, 0, -1) turned it the other way: right-handed, counter-clockwise
  looking down the axis (CONFIRMED).
- **The stacks** hold 32 modelview matrices, 2 projection, 2 texture and, from IRIX 6.2 on, 2 colour
  matrices. One push more is GL_STACK_OVERFLOW (0x503), a pop of the last GL_STACK_UNDERFLOW
  (0x504), and both leave the stack as it was (CONFIRMED by injection on 5.3, 6.2 and 6.5.22,
  2027-01-01: probes er1, er2 and cmat1). IRIS GL's are as deep, but only an OpenGL context keeps
  the errors (5.3's GE_PUSHMATRIX, sub_FFEA65E8, and GE_POPMATRIX, sub_FFEA6840, ask the context's
  0x6BC0). The HLE does the same (`hgl_push`, `hgl_pop`).
- OPEN: on 5.3 glGet(GL_TEXTURE_MATRIX) after a glPopMatrix in GL_TEXTURE still answers the matrix
  loaded above the one pushed, in bt2's OpenGL context. Its code puts the pushed one back, and in an
  IRIS GL context the answer shows that; the HLE puts it back in both.

### Normals: the normal matrix

Measured by injection (a diffuse light from +x, the lit colour read back; a dim light where the
values pass 1):

| Modelview set by | Normal (1, 0, 1)/sqrt2 lit | (0.5, 0, 0) lit | Reading |
|---|---|---|---|
| identity, translate | 0.7071 | 0.5 | not renormalised |
| u.lo 6B or 6C `diag(2, 1, 1)` | 0.3536 | 0.25 | **inverse transpose, not renormalised (GL)** |
| u.lo 6B `diag(2, 2, 2)` | 0.3536 | 0.25 | a uniform scale scales normals by 1 / s (GL) |
| u.lo 6B `diag(.5, .5, .5)` | 1.414 | 1.0 | x 2 |
| any of these with GL_NORMALIZE (u.lo 98 {0x0BA1}) | GL's direction, unit length | 1.0 | renormalised |
| u.lo 8D glScalef(2, 1, 1) or (1, 1, 2) | 0.7071 | 0.5 | **unchanged** |
| u.lo 8D glScalef(1, 1, 1) / (2, 2, 2) / (4, 4, 4) / (.5, .5, .5) | 15, 7.5, 3.75, 30 times the identity's (a dim light) | the same factors | **15 / s** |
| u.lo 8D glScalef(.5, 1, 1), then GL_NORMALIZE | 0.896 | 1.0 | GL's direction (0.894) |

So OpenGL's normals follow GL (the inverse transpose of the modelview, renormalised only under
GL_NORMALIZE), where IRIS GL's renormalise and ignore uniform scales (hle-irisgl.md), except for
**glScalef**, which follows ge.u's u.lo 8D handler (GE command 0xA8, `GE_SCALE`; read in IDA,
0xFFE7005C, matrix mode 2; CONFIRMED by 1,200 random scale commands each on 5.3 and 6.5.22):
- it **skips** the normal matrix when the scale is uniform and positive and the context word at
  `ctx + 0x6BC0` is 0 (IRIS GL's contexts: hle-irisgl.md's "a uniform scale leaves normals alone";
  in bt2's OpenGL context the word is set, so uniform scales go on);
- it **skips** when `(sx & sy & sz) << 1 == 0` on the floats' bit patterns, meant for a zero factor
  but also true for scale(2, 1, 1) and scale(1, 1, 2) (2.0 is 0x40000000, 1.0 0x3F800000: no common
  bit) (CONFIRMED by injection: both lit as the identity);
- otherwise it multiplies the normal matrix by diag(1/sx, 1/sy, 1/sz), from `frcp` and two Newton
  steps against GE word 0x3444, 2.0 (0xFFE700E8-0xFFE70144). **They come out 15 / s** (scale(1,
  1, 1) multiplies every normal by 15), and that is SGI's own slip: the step x (2 - s x) is written
  with `mr2p1`, which adds, where `mr2s1` was meant, so each step gives 3 and 5 for 1. CONFIRMED
  from the code: the same step elsewhere in ge.u has `mr2s1` (0xFFE63D44, 0xFFE6E8F4), and all 223
  microcode files looked at, from IRIX 5.1.1 (1993) to 6.5.30 (2006), have the plus here. An object
  scaled by glScalef without GL_NORMALIZE is thus lit 15 times too brightly, on the boards too
  (INFERRED: they run this code). Under GL_NORMALIZE only the direction counts, and it is GL's: bt2
  draws its cones under glScalef(0.25, 0.15, 0.15) with GL_NORMALIZE on; IRIS GL renormalises after
  any such command.
- **IRIS GL's scale command** goes through the same code, so it changes the normal matrix too when
  its factors' bit patterns share a bit and the scale isn't uniform (the three ep4 cases above; on
  6.2 too, probe nm1).

**HLE:** the same, both rules of glScalef included (`hgl_scale`); `n_rule` says when a normal is
made of unit length.

### u.lo 91 (4 words): glViewport

| Word | Meaning |
|---|---|
| 0, 1 | x, y: window pixels (integers) |
| 2, 3 | width, height (libGLcore rejects negatives with GL_INVALID_VALUE; both cut to the largest viewport, below) |

raster x = xorg + x + (x_ndc + 1) width / 2, raster y = yorg + y + (y_ndc + 1) height / 2: NDC -1
is the left edge of pixel x, +1 the right edge of pixel x + width - 1 (CONFIRMED with bt2's (0, 0,
798, 763) and (100, 50, 200, 100) at the window's (241, 113)). IRIS GL's u.hi 2E carries the same
mapping as left / right / bottom / top floats.

**The largest viewport.** ge.u cuts the width and the height down before it works that mapping out,
so a wider viewport's picture is squeezed into the largest one, from the same left edge, and
glGet(GL_VIEWPORT) answers the cut sizes. IRIX 5.1.1's to 6.2's cut both to 2048 (`test.subs 0x800`
twice; patch 918's at 0xFFEEFE90); from January 1997 on, in 6.2's patch 1702 and later, 6.4 and 6.5,
the width goes to 2560 and the height to 2048 (6.5.22's sub_FFEDD228: 0xFFEDD280, 0xFFEDD27C).
CONFIRMED from their code, 2026-12-24. libGLcore has the same limits (6.5.22's: 2560 and 2048 from
glGet of GL_MAX_VIEWPORT_DIMS), and `__glim_Viewport` applies them before it sends the command. So
one viewport covers two displays of 1280 pixels on a RealityEngine2, not three
([re-pipes.md](../re-pipes.md#opengl-multipipe)).

**HLE:** the same (`hgl_glvp`, `VF_VP2560` by the release); the probes
vpm1 (5.3) and vpm2 (6.5.22) compare glGet's answers.

### u.lo 92 (2 words): glDepthRange

| Word | Meaning |
|---|---|
| 0, 1 | near, far: floats (libGLcore converts the doubles, no clamp) |

The GE clamps both to [0, 1] (glDepthRange(-1, 2) stored as (0, 1)) and maps window depth onto the
RE's 32-bit range. With n' = -2147479552 + n x 4286574592 and f' = -2147479552 + f x 4286574592
(0x80001000 and 0x7F800000 at 0 and 1):

    depth = floor(z_ndc (f' - n') / 2 + (f' + n' + 1) / 2)        (signed 32-bit)

which is hle-irisgl.md's u.hi 2E words 5 and 6 with near = n', far = f'; the default (0, 1) is
IRIS GL's `winopen` default exactly. CONFIRMED by injection with the depth test on (the frame
buffer's depth band): z_ndc -1, -0.5, 0, 0.5, 0.999 -> -2147479552, -1075835904, -4192256,
1067451392, 2136951780; (0.25, 0.75), (0, 0.5) and a reversed (1, 0) map as the formula says.

### Clipping

- **x and y are clipped to the viewport** (CONFIRMED): quads from NDC -1.5 to 1.5 and -20 to 20
  under the viewport (100, 50, 200, 100) drew exactly its 200 x 100 pixels. It is geometric
  clipping, not a scissor: a 9-pixel point whose centre was just outside drew nothing, one just
  inside drew its whole square past the viewport's edge; a wide line stopped at the edge. **IRIS
  GL's aren't** (hle-irisgl.md: only the scissor bounds them). gl.vert maps NDC to raster itself
  over a whole-screen Vulkan viewport, so the HLE cuts the box of an OpenGL record of vertices to
  the viewport (`placed_c`). That bounds the pixels as the clip does, but wide lines and points at
  the viewport's edge aren't cut as the GEs' geometric clip cuts them.
- **What a raster position places isn't clipped to the viewport:** bitmaps, images (u.hi 8B and 8A)
  and copies (u.hi 89) go on past its edge, to the window's, as GL has it; only the scissor box cuts
  them, while the scissor test is on (CONFIRMED by injection 2026-12-31, probes rq2 to rq4: 32
  pixels from x 190 of a viewport that ends at 199 filled 190 to 221, and with a scissor box to 194,
  190 to 194). glClear goes by the window and the scissor box too, and so does glAccum (INFERRED
  from GL's rule, not measured).
- z is clipped to -w..w (INFERRED: IRIS GL's rule, the same code; z_ndc 0.999 drew).

### u.lo C8 (4 words): glScissor

| Word | Meaning |
|---|---|
| 0, 1 | x, y: window pixels, y up from the window's bottom row |
| 2, 3 | width, height |

It bounds drawing and clears only while GL_SCISSOR_TEST (u.lo 98 {0x0C11}) is on (CONFIRMED: off,
a full-viewport quad drew the whole window; on, exactly the box); the window bounds it too (a box of
(-16, -16, 8192, 8192) drew the window). bt2 sets it to its viewport at make-current and never
enables it. IRIS GL's u.hi 2F (always on, inclusive corners) is the other API's.

## glEnable / glDisable: u.lo 98 / 99 (1 word)

The word is the cap. **libGLcore handles some caps itself** (CONFIRMED, `__glvenim_Enable`):
- GL_MAP1_* / GL_MAP2_* (0x0D90-0x0DB8): `__glvenim_EnableMap` (u.hi B9 / 0E);
- GL_TEXTURE_1D / 2D (0x0DE0, 0x0DE1), 0x806F (GL_TEXTURE_3D_EXT) and 0x8095 (an SGIS texture
  cap): `__glvenim_TextureEnableDisable` (u.hi 5D, or u.lo 6D and u.hi 64-67 / 9D, the texture's
  registers as IRIS GL's `gl_dotexturing`);
- the vertex arrays (0x8074-0x8079): client state, nothing sent;
- GL_CONVOLUTION_1D_EXT: an error; GL_MINMAX_EXT: u.hi 92.
Every other cap goes to the GEs. **ge.u's switch** (IRIX 5.3's: 0xFFEEE280 for enable, 0xFFEEEC88 for
disable, read in IDA; CONFIRMED) sets a flag in the context (`*0x3820 + 0x6BC8` + the offset), and when
it changed, calls the cap's update routine. A cap not in the table records GL_INVALID_ENUM. The table
is 5.3's; what the later releases' have besides is below it.

| Cap | GL | Flag | What it does in the JIT |
|---|---|---|---|
| 0x0B10 | POINT_SMOOTH | 5D0 | COVGCtl 1 and the point table, SMP_ON's, or the smoother's under glHint(GL_POINT_SMOOTH_HINT, GL_NICEST) (CONFIRMED by injection into bt2: [re-raster.md](../re-raster.md#antialiasing)) |
| 0x0B41 | POLYGON_SMOOTH | 5D4 | COVGCtl 0x10, each edge scaled to slope 1; POLYGON_SMOOTH_HINT changes nothing (CONFIRMED by injection into bt2, 2026-12-01: [re-raster.md](../re-raster.md#antialiasing)) |
| 0x0B20 | LINE_SMOOTH | 5C0 | COVGCtl 4 and the coverage table, SML_ON's, or the smoother's under glHint(GL_LINE_SMOOTH_HINT, GL_NICEST), reloaded when the hint changes (CONFIRMED by injection into bt2: [re-raster.md](../re-raster.md#antialiasing)) |
| 0x0B24 | LINE_STIPPLE | 5C4 | the stipple, as IRIS GL's line style (CONFIRMED by injection: [re-raster.md](../re-raster.md#line-stipple)) |
| 0x0B42 | POLYGON_STIPPLE | 5D8 | not measured (u.lo B3 / B4) |
| 0x0B44 | CULL_FACE | 5AC | culling (CONFIRMED) |
| 0x0B50, 0x4000-0x4007 | LIGHTING, LIGHT0-7 | 5BC; 600 + 4i | lighting (CONFIRMED) |
| 0x0B57 | COLOR_MATERIAL | 5A8 | the current colour into the material (CONFIRMED) |
| 0x0B60 | FOG | 5B8 | 0x4184's fog bits and the GEs' fog table ([re-raster.md](../re-raster.md#fog)); an image as points ([glDrawPixels](#gldrawpixels-fragment-operations)) |
| 0x0B71 | DEPTH_TEST | 5B0 | 0x8000 bit 13 (CONFIRMED, `rerast --pt`): the test, and depth stored only with it on (re-raster.md); an image as points |
| 0x0B90 | STENCIL_TEST | 5E4 | 0x8000 bit 12 (CONFIRMED) |
| 0x0BA1 | NORMALIZE | 5CC | renormalised normals (CONFIRMED) |
| 0x0BC0 | ALPHA_TEST | 59C | 0x4197 the function and ref; off writes ALWAYS (CONFIRMED: [u.lo 9A](#ulo-9a-2-words-glalphafunc)); an image as points |
| 0x0BD0 | DITHER | 5B4 | nothing written (CONFIRMED) |
| 0x0BE2 | BLEND | 5A4 | the blend program (re-raster.md, CONFIRMED by blendinject.py) |
| 0x0BF1 | LOGIC_OP (GL 1.0's colour-index logic op) | 5C8 | nothing in an RGB window (CONFIRMED); GL 1.1's COLOR_LOGIC_OP 0x0BF2 is 6.5.22's alone (below) |
| 0x0C11 | SCISSOR_TEST | 5E0 | the scissor box (CONFIRMED) |
| 0x0C60-0x0C63 | TEXTURE_GEN_S, T, R, Q | 5F0-5FC | the coordinate generated by its mode, as IRIS GL's u.hi 69 turns it on (CONFIRMED by injection, 2026-12-03: [glTexGen](#gltexgen-ulo-ab-ac)) |
| 0x0D80 | AUTO_NORMAL | 5A0 | not measured |
| 0x0DE0, 0x0DE1 | TEXTURE_1D, 2D | 5E8, 5EC | an image as points, nothing else (CONFIRMED by injection into qt3: [glDrawPixels](#gldrawpixels-fragment-operations)); libGLcore doesn't send these through u.lo 98 |
| 0x3000-0x3005 | CLIP_PLANE0-5 | 620 + 4i | the plane cuts as IRIS GL's does (CONFIRMED by injection, 5.3, 6.2 and 6.5.22, 2027-01-01: u.lo 93, hle-irisgl.md "User clip planes") |
| 0x8011, 0x8012, 0x8024 | CONVOLUTION_2D, SEPARABLE_2D, HISTOGRAM (EXT) | | not measured |
| 0x8037 | POLYGON_OFFSET_EXT (GL 1.1's POLYGON_OFFSET_FILL) | 5DC | [the polygon offset](#polygon-offset-uhi-2b-irix-62) |
| 0x809D-0x80A0 | MULTISAMPLE, SAMPLE_ALPHA_TO_MASK / ONE, SAMPLE_MASK (SGIS) | 638 | the GEs re-send the whole multisample state: MULTISAMPLE off puts MaskSel1-4 to 0 (saved in passthroughs 0x8010-0x8013), the masks to all ones and 0x418F bit 1 clear, and sends nothing for the others until it's on; SAMPLE_ALPHA_TO_MASK the alpha-to-mask table (0x4160-0x4167), SAMPLE_ALPHA_TO_ONE 0x418F bit 1, SAMPLE_MASK u.lo 97's masks (0x4180-0x4181) (CONFIRMED by injection, 2026-12-07: re-raster.md "Multisampling"); venice HLE draws single-sampled |

bt2 enables LIGHTING, LIGHT0-4, COLOR_MATERIAL, CULL_FACE, DEPTH_TEST, NORMALIZE, BLEND and
STENCIL_TEST.

**The later releases' caps** (CONFIRMED 2026-12-23: 6.5.22's from its ge.u, where GE_OPENGL_ENABLE,
0x588, goes to 0xFFED9DA8 and GE_OPENGL_DISABLE, 0x58C, to 0xFFEDA728; 6.2's from what it answered to
the test `omf st`, [below](#readbacks-not-in-bt2)):

| Cap | GL | 6.2 | 6.5.22 |
|---|---|---|---|
| 0x0BF2 | COLOR_LOGIC_OP | an error | [the logic op](#the-logic-op-opengl-11-irix-6522) |
| 0x2A01, 0x2A02 | POLYGON_OFFSET_POINT, POLYGON_OFFSET_LINE | an error | [the polygon offset](#polygon-offset-uhi-2b-irix-62) |
| 0x802E | MINMAX_EXT | kept | kept |
| 0x8094 | INTERLACE_SGIX | kept | kept |

6.5.22's flags lie at the context's + 0x732C to + 0x73E0. In the HLE `gc_tab` names each cap's
field, its routine and the releases that have it (`VF_HGRAM` the last two rows, `VF_GL11` the first
two), and any other cap records GL_INVALID_ENUM, as the GEs do.

## Lighting

### The commands

| Tag | Words | Call | Accepted (libGLcore) |
|---|---|---|---|
| u.lo 77 | face, pname, v0, v1, v2, v3 (floats) | glMaterialfv; glMaterialf sends (face, SHININESS, v, 0, 0, 0) | face 0x404 / 0x405 / 0x408; pname AMBIENT 0x1200, DIFFUSE 0x1201, SPECULAR 0x1202, EMISSION 0x1600, SHININESS 0x1601, AMBIENT_AND_DIFFUSE 0x1602, COLOR_INDEXES 0x1603; glMaterialf only SHININESS |
| u.lo 78 | face, pname, 4 integers | glMateriali(v): (face, SHININESS, i, 0, 0, 0) / four ints | as u.lo 77 |
| u.lo 79 | light (0x4000 + i), pname, 4 floats | glLightfv; glLightf sends (light, pname, v, 0, 0, 0) | pname AMBIENT, DIFFUSE, SPECULAR 0x1200-0x1202, POSITION 0x1203, SPOT_DIRECTION 0x1204, SPOT_EXPONENT 0x1205, SPOT_CUTOFF 0x1206, CONSTANT / LINEAR / QUADRATIC_ATTENUATION 0x1207-0x1209; glLightf only 0x1205-0x1209 |
| u.lo 7F | light, pname, integers | glLighti(v) | as glLightf / fv |
| u.lo 80 | pname, 4 floats | glLightModelfv; glLightModelf sends (pname, v, 0, 0, 0) | LOCAL_VIEWER 0x0B51, TWO_SIDE 0x0B52, AMBIENT 0x0B53 (glLightModelf: 0x0B51, 0x0B52) |
| u.lo 81 | pname, int, 0, 0, 0 | glLightModeli(v) | 0x0B51, 0x0B52 only |
| u.lo 56 | face, mode | glColorMaterial | face as above; mode 0x1200-0x1202, 0x1600-0x1603 (libGLcore lets SHININESS and COLOR_INDEXES through) |

- The vector forms always send four values: `glMaterialfv(face, GL_SHININESS, &s)` sends s and the
  three words after it (junk); the scalar forms pad with zeros.
- **The integer forms' words are raw, and the release's `cp.u` converts them** (SGI's
  `cp_opengl_materiali`, `cp_opengl_lighti`, `cp_opengl_light_modeli`: re-hle.md "Microcode
  versions"). **IRIX 5.3's divides every value by 2^31 - 1**, colour or not; **from patch 918 on
  (IRIX 6.2's too) every value is taken as it is**, colours too. GL's rule (colours c / (2^31 - 1),
  everything else as it is) is neither. CONFIRMED by injection, venice JIT against the HLE, one
  quad each under a directional light: in bt2's state (5.3) glMaterialiv DIFFUSE (1, 0, 0, 2^31 - 1)
  drew black; glMateriali SHININESS 64 a full specular term (shininess about 0); glLighti
  SPOT_CUTOFF 60 a cone of about 0 degrees (black), CONSTANT_ATTENUATION 2 a saturated white (1 / (2
  / (2^31 - 1))), and glLightModeliv AMBIENT 0x33333333 0.4. In qt3's (6.2) the same DIFFUSE lit red
  as the float 1.0 does (2838 / 4095 at N.L 0.69); SHININESS 64, SPOT_CUTOFF 60 and
  CONSTANT_ATTENUATION 2 drew what the floats draw; AMBIENT 0x33333333 a saturated white. POSITION
  (1, 2, 3, 0) is the same direction either way. **The HLE converts as the release's `cp.u` does**
  (`gl_icv`, by the pair's `VF_918`): a program sees what the RealityEngine drew. bt1 and bt2 send
  glLightModeli(TWO_SIDE, 1), which is on either way. u.lo 81 takes any of the light model's pnames
  (AMBIENT 0x0B53 too) as u.lo 80 does. An integer with more than 24 bits is cut to a float, not
  rounded (CONFIRMED by injection, glGet's answers, 2027-01-01).
- bt2's set-up (16495-16548): positions and spot directions of lights 0-2 under identity matrices,
  their colours (diffuse red, green, blue; ambient and specular 0), spot exponent 4 and cutoff 90,
  light 3 ambient 0.25 (enabled there and never disabled: every lit vertex of bt2 gets it), light 4
  ambient 1 (enabled for the pools only).

### The equation

Measured by injection (lit colours from the vertex table; identity matrices so eye = object, the
viewer at +z unless LOCAL_VIEWER). Matched to four places unless said (CONFIRMED):

    c = e_m + a_m a_lm + sum over enabled lights of
            ( a_m a_l  +  att spot ( d_m d_l max(N.L, 0)  +  s_m s_l spec(N.H, sh) [N.L > 0] ) )
    alpha = the diffuse material's alpha;  each channel clamped to [0, 1]

- **The light's ambient term** goes whole into the material's ambient sum, where GL puts it inside
  att and spot. In an OpenGL context the GEs take the part too much back a vertex at a time, but
  only where they made the product for it: [The ambient of a near
  light](#the-ambient-of-a-near-light). IRIS GL's stays whole (ep4's state: 1.0 with ATTENUATION
  (0, 1) at distance 2, and outside a spread; diffuse 0.5 there). It shows only where a light with
  ambient is positional (bt2's lights with ambient, 3 and 4, are directional, so its frame doesn't
  show it).
- **att** = 1 / (k0 + k1 d + k2 d^2) for a positional light (w != 0, the position divided by w), per
  light (OpenGL's; IRIS GL's attenuation is the lighting model's); 1 for a direction (6 cases, and
  (4, 0, 0, 2) at distance 2).
- **spot** = (cos of the angle between the spot direction and light -> vertex) ^ exponent, 0 outside
  the cutoff (degrees; 180 = none, but only with exponent 0) and where the cosine is below the
  table's start, the larger of cos(cutoff) and 0.002^(1/n): so a cutoff past 90 degrees with
  exponent 0 ends at 90 (CONFIRMED by 1,200 random lights with cutoffs of 80 to 180 degrees). The
  direction is normalised by the GE ((0, 0, -2), (0, 0, -0.5) gave (0, 0, -1)'s). The power is the
  GE's table, the exponent rounded (hle-irisgl.md "The GEs' powers"; IRIS GL's truncated): exponent
  4 at 26.6 degrees 0.5726 (pow: 0.5724), 128 at 5.7 degrees 0.5279 (0.5263), both the table's (N.L
  included).
- **Only a positional light is a spot** (or attenuated). GE_LIGHT's position routine (ge.u
  sub_FFEA2308, read 2026-12-03) clears the light's local, spot and attenuation flags (bits 1-3 of
  its word 0x90) when w is 0 and sets the local one otherwise; the spot routine (sub_FFEA1370) and
  the attenuation routine (sub_FFEA25F8) do nothing for a light without it. So a direction is never
  spotted, whatever its cutoff, where GL implementations commonly spot it along the light's
  direction. CONFIRMED by injection into bt2's state: bt2's light 0 (spot exponent 4, cutoff 90)
  made directional lit a quad as a plain direction in venice JIT whatever its spot direction ((0, 0,
  -1), (0, 0, 1), against the light), exponent 8 or cutoff 30, while the same light made positional
  left the quad outside its cone, black. gl.vert does the same; the HLE's quads are the JIT's within
  3 / 4095.
- **spec**: the same table for (N.H)^sh as IRIS GL's, value for value, the shininess rounded
  (shininess 10 at angle 0: 0.982; hle-irisgl.md's table). **Shininess 0 gives a full specular
  term** (1 wherever N.H >= 0) where the table is built ([Colour-index
  lighting](#colour-index-lighting)): IRIS GL's shininess 0 turns it off. Nothing when N.L <= 0.
  A normal longer than 1 can bring N.H past 1, and then the GEs read on behind the table:
  [hle-irisgl.md](hle-irisgl.md#past-the-tables-end). The HLE takes pow of the rounded shininess and
  spot exponent (gl.vert `gexp`; Ty kept pow, re-hle.md "The GEs' powers").
- **Separate light colours**: the diffuse term takes the light's DIFFUSE, the specular its SPECULAR
  (a specular (0.5, 0, 0) and diffuse (0, 0.25, 0) light lit (0.5, 0.25, 0)). IRIS GL has one LCOLOR.
- **H** = normalize(L + V): V = (0, 0, 1), or towards the eye under LOCAL_VIEWER (a vertex at (0.5,
  0, -1): 0.9726, GL 0.9732); glLightModelf(LOCAL_VIEWER, 0.7) turned it on (any nonzero value).
- **N** as [the normal matrix](#normals-the-normal-matrix) leaves it: length 2 doubles the diffuse
  term, 0.5 halves it, GL_NORMALIZE makes it unit.
- **Two-sided** (TWO_SIDE 1, by glLightModeli or glLightModelf): a back face (clockwise in window
  coordinates under front face CCW; the other way under u.lo 9C CW) is lit with the back material
  and N negated (front ambient red, back green: the clockwise triangle came out green, and red with
  two-sided off; a +z normal lit by a +z light came out 1 front, 0 back, a -z normal the other way
  round). GL_LINES and GL_POINTS have the front's colour, a polygon mode's edges and corners their
  face's. bt2's cones use it (back ambient red / green / blue, front 0.75).
- **Light positions and spot directions are transformed at the call** (CONFIRMED from ge.u's
  sub_FFEA2308 and sub_FFEA2580 and by what glGetLight answers, probe glm1): a position by the
  modelview, then divided by its w; a direction (w = 0) by the modelview's upper 3 x 3, then made of
  unit length; **a spot direction by the normal matrix**, then made of unit length.
- **Defaults** (bt2's state, never set by bt2): the model ambient (0.2, 0.2, 0.2); an untouched
  light's diffuse and specular 0 and position (0, 0, 1, 0); shininess 0 (GL's).

**Checked** (2026-12-31): the lit colours of random points and triangles, their matrices, materials,
lights and models random too, venice JIT against gl.vert run on the processor, on IRIX 5.3's, 6.2's
and 6.5.22's microcode. All of 1,200 points agree within 16 / 4095 but the power tables' steps and
what the sections here name as kept.

### The ambient of a near light

GL attenuates a light's ambient term and lets its cone cut it. The GEs do that in two steps, and the
second has slips of SGI's in it (CONFIRMED from IRIX 5.3's ge.u and by injection on 5.3, 6.2 and
6.5.22: 41 single commands, then 1,600 random points and 600 triangles). "Near" is a light at a
place (w != 0) with an attenuation other than (1, 0, 0) or a spot.
- **The sum** (sub_FFEA1A00): the material's emission + its ambient x (the model's + every enabled
  light's), nothing attenuated. The front's and the back's are made there.
- **The product** P = the material's ambient x the light's, one a light and material (block + 0x80 +
  0x30 a light), is made at the same time, but only for the lights that have an attenuation then.
  Another light's P keeps its old value, 0 in a new context: so a spot without attenuation has the
  P it had when it was last attenuated.
- **When both are made anew:** at a light's AMBIENT, DIFFUSE or SPECULAR while it is on; when any
  light goes on or off; at a material's EMISSION, AMBIENT or AMBIENT_AND_DIFFUSE; at every light
  model; at u.hi 37 in RGB mode; when COLOR_MATERIAL stops tracking the ambient, with the last
  colour; and at a pop of ENABLE or LIGHTING ([below](#glpushattrib-and-glpopattrib-ulo-9f-a0)).
  **Not** at a light's POSITION, spot or attenuation.
- **The loop** (0xFFE6A880-0xFFE6A90C) then takes, for a near light, (u - att spot) P off the
  colour. u should be 1 and is what a register holds: 1 outside the cone; inside it the fraction of
  the spot table's index; and -d.y, d the unit spot direction in eye space, for a light that is
  attenuated and no spot: 0 for the direction nobody set, so such a light's ambient counts 1 + att
  times.
- **The front material alone**: for a back face the result is dropped (0xFFE6A8E4 branches the wrong
  way). One-sided, only where N.L >= 0, since a light behind the surface is passed over; two-sided,
  always.

**HLE:** the same: `lt_sum` makes the products, a light's words 21-23, at those commands; gl.vert's
`light_at` gives u, `lit` takes the part off.

**Under COLOR_MATERIAL** with AMBIENT or AMBIENT_AND_DIFFUSE the sum and the products are made anew
at every vertex, for every light that is on. Of the four routines only the one for one face's
AMBIENT stores the products it made. The others have `ia1p2` where `mim1p2` was meant, which stores
what is left over in the adder: for the first near light the last three results of the code run
before, 0 for every other. SGI corrected the one for one face's AMBIENT_AND_DIFFUSE in IRIX 6.2's
patch 1442 (microcode of September 1996); the two for both faces, OpenGL's default, have the slip in
all 223 files looked at, 1993 to 2006.
- **HLE:** P = the vertex's colour x the light's ambient where the routine stores it (the front
  tracked alone, by AMBIENT, or by AMBIENT_AND_DIFFUSE on a release with the correction: `VF_CMAD`),
  and 0 elsewhere, which leaves the ambient whole.
- **What is left over isn't followed** (a difference kept): on 5.3 it is 0 but for the first vertex
  of a batch of about twelve; on 6.5.22 mostly (1, 0, 0), a tint of red, INFERRED from the code run
  before. Nor is what each GE keeps for itself: a tracked vertex goes to one of the 8 or 12, and
  the product it leaves behind stays in that one.

### The one-light path

With one light on, at infinity, no local viewer, one-sided lighting and COLOR_MATERIAL not tracking
both faces, the GEs light by a shorter routine (5.3's sub_FFEA1628 chooses it, at 0xFFE69958 on;
CONFIRMED from the code and by injection on 5.3 and 6.5.22). In colour-index mode the viewer and the
sides don't count. It differs in three things:
- **The front takes COLOR_MATERIAL's colour whichever face is named**, GL_BACK too. The HLE does the
  same (`light_block`: the lighting block's word 29, bit 9 with bit 30).
- **Its specular lookup** cuts the table's index off where the general one rounds it, and reads past
  the table's end at half the speed ([hle-irisgl.md](hle-irisgl.md#past-the-tables-end)). So does
  gl.vert.
- **It lights three vertices at a time.** Where the light is behind the surface, the first of the
  three gets no specular term, the second and third the table's first entry: 1 for shininess 0, a
  full highlight, and 0.002 otherwise. A difference kept: the HLE gives none to any of them, as GL.

### Colour-index lighting

OpenGL's colour-index lighting (GL_COLOR_INDEXES, u.lo 77 0x1603 {a, d, s}: the GEs take a,
d - a and s - a) is IRIS GL's arithmetic with OpenGL's output: R + G (1 - B), at most s, and s
where B is past 1.0, or on the one-light path R + G (1 - B) not held to s; the lights' diffuse
and specular weighed (0.30 R + 0.59 G) + 0.11 B
([hle-irisgl.md](hle-irisgl.md#colour-index-lighting), which has the paths and the evidence).

**The specular table** of each material (front, back) is built for its exponent by
`sub_FFE9A370` only when the exponent differs from the last one built, which an OpenGL context
starts at -1 (CONFIRMED in the reference model: bt2's context, IRIX 5.3, and gt5's first ogl
context, 6.2, both at -1). Two commands build it (CONFIRMED from the code of both releases):
- **GL_SHININESS** (u.lo 77 0x1601: `sub_FFEDADC8`), in either mode;
- **u.hi 37 in RGB mode** (GE_COLORMODE: 6.2's `sub_FFEA4BA8` -> `sub_FFEDB220`, 5.3's
  `sub_FFEAE9A8` -> `sub_FFEF1138`), which in an OpenGL context loads both materials again; in
  colour-index mode it loads their indexes alone, and no table.

So a context set to colour-index mode at its start and lit without a GL_SHININESS reads a table
never built: gt5's ogl ci_light (the reference model read 0.0 there, no specular term) against
bt2's RGB contexts (built at their u.hi 37 for exponent 0: every entry 1, a full specular term).
The table lives in the GEs' DRAM, 4 KB a context at 0x03400000; what a board's DRAM holds there
before it is built (zeros in B2R, or a former context's table) is a GUESS: venice HLE takes no
specular term (hlegl.asm `hgl_colormode`, `hgl_glmat`: gls.gtab, the lighting block's word 29 bits
28 and 29). ogl's ci_light in gt5 is the JIT's pixel for pixel, and 1,200 random points each on
5.3's and 6.5.22's microcode come within 1.4 indexes of the JIT's, of 4,095.

### COLOR_MATERIAL: u.lo 56 and u.lo 98 {0x0B57}

With material (ambient 0.1, diffuse 0.2 alpha 0.9), a light (ambient 0.25, diffuse 0.5), N = L, and
the colour (0.8, 0.4, 0.2, 0.5) (CONFIRMED, every row):

| Mode | Lit | Reading |
|---|---|---|
| (off) | 0.125, alpha 0.9 | the material |
| AMBIENT | 0.3, 0.2, 0.15, alpha 0.9 | the colour replaces the ambient |
| DIFFUSE | 0.425, 0.225, 0.125, alpha **0.5** | the diffuse and its alpha |
| AMBIENT_AND_DIFFUSE | 0.6, 0.3, 0.15, alpha 0.5 | both |
| EMISSION | 0.925, 0.525, 0.325 | the emission |
| SPECULAR | 0.525, 0.325, 0.225 (shininess 1, specular light 0.5) | the specular |

- **Face:** COLOR_MATERIAL(FRONT, DIFFUSE) left a two-sided back face's material alone. On [the
  one-light path](#the-one-light-path) the front takes the colour whichever face is named.
- **glGetMaterial** answers what glMaterial set last, never the tracked colour (u.lo 7D:
  [Readbacks](#readbacks-not-in-bt2)).
- **When:** a colour sent before glEnable(COLOR_MATERIAL) took effect at the enable; a glMaterial of
  the tracked parameter after the colour was overridden by the colour while tracking; the colour
  stayed in the material after glDisable (all GL's rules). The HLE puts the colour back into what
  it tracks after each glMaterial (`lmc_put`), so the parameter keeps it when the
  mode changes: gt6's GLperf light 25 sends glMaterial(SPECULAR, 1) under light 24's
  COLOR_MATERIAL(FRONT, SPECULAR), then AMBIENT_AND_DIFFUSE, and venice JIT lights it with light
  24's last colour as the specular. The HLE's picture is the JIT's but for 165 pixels past 16 /
  4095, the specular table's.
- **EMISSION on the back of a two-sided triangle** comes out wrong on the GEs; the HLE has GL's rule
  (a difference kept). CONFIRMED by injection of 200 random triangles a case on 5.3, 6.2 and 6.5.22
  (2026-12-31), no front of which is off. With GL_FRONT_AND_BACK every back is: from 5.3's ge.u
  (0xFFE6B0C8-0xFFE6B0E0), its red is subtracted where it should be added, and its green and blue
  come from other registers than theirs. With GL_BACK nearly every back is (99 of 102, 90 of 93 and
  96 of 102): the back's sum isn't made anew with the front's (0xFFEA1CE8), so the back material's
  own emission stays in beside the colour (single triangles on 5.3 and 6.5.22 are off by exactly
  that).
- **In colour-index mode** it changes the lit index on the GEs, in every one of its modes, on 5.3,
  6.2 and 6.5.22 (CONFIRMED by injection, 2026-12-31: 125 to 199 of 200 random triangles by more
  than 4 indexes; INFERRED: the tracked products go into the index's sums there too). GL gives it no
  effect on an index, and the HLE follows GL (a difference kept).
- **Unclamped** ([Colours](#colours)): bt2's pools rely on it only through the saturation:
  COLOR_MATERIAL(FRONT_AND_BACK, AMBIENT), diffuse and specular materials 0 (alpha 1), lights 0-2 off,
  light 4 on (ambient 1) and light 3 still on from the set-up (ambient 0.25; bt2 never disables it):
  c = (0.2 + 0.25 + 1) x colour, clamped, alpha 1, blended ONE / ONE.
- bt2's sphere: COLOR_MATERIAL(FRONT_AND_BACK, DIFFUSE), glColor4f(1, 1, 1, a) per vertex, LIGHT0-2:
  each vertex's alpha is its colour's (1 down to 0.866 ...), blended (ONE_MINUS_SRC_ALPHA, SRC_ALPHA).

### What gl.vert does for OpenGL

gl.vert's lighting block (`gfx/gfx.inc` DRAW_GL: `GL_LB_BASE` 74 words, then `GL_LB_LIGHT` 24 a
light) carries both APIs' lighting:
- each light's **separate** ambient, diffuse and specular colours and its **own** k0, k1, k2 (a
  light: ambient 3, diffuse colour 3, position 4 in eye space, spot exponent, the cosine of the
  cutoff (below -1: no spot), spot direction 3, specular colour 3, attenuation 3, the product of
  its ambient and the front material's 3); IRIS GL's lights carry their one colour and the model's
  attenuation there (hlegl.asm `light_block`);
- the light's ambient term **outside** att x spot, for both APIs, less OpenGL's correction ([The
  ambient of a near light](#the-ambient-of-a-near-light));
- att and spot only for a positional light (w != 0), as GE_LIGHT keeps them
  ([The equation](#the-equation)), for both APIs;
- the lmcolor word's bit 8 for OpenGL's rules: shininess 0 a **full** specular term, and
  COLOR_MATERIAL's colour **unclamped** (gl.vert clamps it for IRIS GL); bits 9 and 10 the faces
  the mode applies to (glColorMaterial's face; IRIS GL: the front, and the back while it has no
  material of its own), its modes lmcolor's codes (EMISSION 1, AMBIENT 2, DIFFUSE 3, SPECULAR 4,
  AMBIENT_AND_DIFFUSE 5: the same set); bit 11 the products follow the vertex's colour; bits 28 and
  29 the front's and the back's specular table built; bit 30 [the one-light
  path](#the-one-light-path);
- the exponents as the GEs take them, OpenGL's rounded (`gexp`), the powers pow;
- the normal matrix as [the GEs keep it](#normals-the-normal-matrix), renormalised only for
  GL_NORMALIZE (no uniform scale taken out on the CPU);
- word 11 (the IRIS GL "unlit" bit) always 0;
- and outside the lighting: OpenGL's vertex grid (`GL_F_GLSNAP`), the viewport as the screen mask
  ([Clipping](#clipping)), and GL_POLYGON's first-vertex flat colour (put on by the CPU).

### Flat shading under lighting

glShadeModel is u.lo 94 {0} for GL_FLAT and {1} for GL_SMOOTH (libGLcore's table; an injected
0x1D00, GL_FLAT's enum, drew smooth in the JIT). Under GL_FLAT with lighting on the
GEs light a primitive once, at its provoking vertex (each triangle's or segment's last, GL_POLYGON's
first: [How the GEs assemble each mode](#how-the-ges-assemble-each-mode)), with that vertex's
normal and colour **and its place**, and draw the result on the whole primitive. CONFIRMED by
injection into bt2's state, 2026-12-02 (GL_TRIANGLES, GL_POLYGON, GL_QUADS and a strip, flat, lit
under bt2's lights as its frame leaves them, whose lighting depends on the place): the JIT's
primitives are flat. The place matters: with the provoking vertex's colour and normal alone, each
vertex lit at its own place, those lights make gradients (78,027 pixels 16 / 4095 or more apart in
that test). With its place the HLE's primitives are the JIT's. In colour-index mode it is the same,
in both APIs (CONFIRMED by injection of random triangles into the five states of
[vertchk.py](../re-tests.md#random-vertices), 2026-12-31).

- **The HLE** (`put_vertex`, `hgl_end`, `rec_flush`; gl.vert): a vertex's lighting place is its own
  object coordinates or, flat-shaded and lit, its provoking vertex's. A record whose vertices are
  all lit at their own places carries no places; the first vertex whose place differs makes the
  record carry them, 4 words a vertex after the vertices (`GL_F_LPOS`, [7] bit 16, `gfx/gfx.inc`;
  then `REC_VMAXL` vertices a record at most), and gl.vert lights each vertex at its place.
- IRIS GL's flat primitives take their last vertex's lit colour as well ([hle-irisgl.md "Flat
  shading"](hle-irisgl.md#flat-shading-which-vertex-colours-a-primitive)); the same places draw them
  (CONFIRMED by the same triangles).

## Per-fragment state

### Depth: u.lo 95 (1 word), u.lo 83 (1 word), GL_DEPTH_TEST

| Tag | Word |
|---|---|
| u.lo 95 | glDepthFunc: `depthfunc_to_zfunc[func - 0x200]`, the identity (CONFIRMED, the table at 0xDB0F6E0): NEVER 0, LESS 1, EQUAL 2, LEQUAL 3, GREATER 4, NOTEQUAL 5, GEQUAL 6, ALWAYS 7, IRIS GL's ZF_* values and meaning (0x8004 bits 5:3) |
| u.lo 83 | glDepthMask: the flag & 0xFF; 0x8004 bit 2 (CONFIRMED, `rerast --pt`: 0x3FCC -> 0x3FC8), as IRIS GL's zwritemask |

- The test is GL_DEPTH_TEST (0x8000 bit 13). OpenGL's u.hi 3E word 2 is always 0
  ([make-current](#make-current)).
- Depth is stored only with the test on, as for IRIS GL (re-raster.md; bt2 draws its floor and pools
  with it off).
- bt2: glDepthFunc(GL_LESS) at make-current.

### Polygon offset (u.hi 2B, IRIX 6.2)

IRIX 6.2's libGLcore sends glPolygonOffsetEXT(factor, bias) as u.hi 2B {factor, bias, 0} (floats)
and POLYGON_OFFSET_EXT as glEnable / glDisable 0x8037 (gt3's poffset; GLQuake sends {0.002,
0.00002, 0} and enables it once a frame); 5.3's sends u.hi 4A, IRIS GL's `displacepolygon`
([hle-irisgl.md](hle-irisgl.md#shads-shadow-maps-uhi-60-uhi-4a-shadow-textures-irix-62)). The GEs
keep both with no raster or host output, and move a polygon's depth plane while the enable is on:

    depth += factor x max(|dz/dx|, |dz/dy|) + bias x 0xFF800000     (stored units)

0xFF800000 being the depth's range (-2^31 at the near plane to 0x7F800000 at the far one). INFERRED
by injection (2026-12-04, gt3's poffset cell): triangles sloped in x, in y and in both under four
offsets, depth test ALWAYS, venice JIT's depths minus the planes' came to -33,488,707 for factor -1
on a slope of 33,488,858 a pixel, ~4,286,600 for bias 0.001 (0.001 x 0xFF800000 = 4,286,579) and
80,801,955 for (2, 0.0001) on slopes of 20.1M and 40.2M (2 x 40.19M + 428,658 = 80,802,008), to
within the two models' own planes' few tens of units; then probe po1: coplanar copies offset
forward and moved back by 0.9 and 1.1 of that are drawn and not drawn under GL_LESS, for the bias
and for factor -1 on a slope of 0.3 in x and 0.5 in y, which the slopes' sum or length would
have drawn at 1.1. Lines and points aren't moved in this release, whether of their own or a polygon's
under glPolygonMode (CONFIRMED 2026-12-23, `omf st` on the Crimson through SGI's microcode).

The HLE (`hgl_poffset`, the fragment block's [5] and [6]: gfx.inc) moves a filled polygon's depth
so, its slope gl.frag's derivative of the fragment's depth (within a few hundred units of the GEs'
at 40M a pixel).

**glGet and glPushAttrib**. libGLcore sends glGet of POLYGON_OFFSET_EXT (0x8037,
an integer), POLYGON_OFFSET_FACTOR_EXT (0x8038) and POLYGON_OFFSET_BIAS_EXT (0x8039, floats) to
the GEs in both releases (`__gl_adapters` kind 2, CONFIRMED from the tables), and its
glPopAttrib sends no u.hi 2B again (6.2's `__glvenim_PopAttrib`: u.lo A0 and u.hi FF alone). What
the GEs answer (CONFIRMED by injection, word probes):
- **6.2** (gpo1 in gt3's poffset cell, gpo3 in GLQuake's state): the factor and the bias u.hi 2B
  last sent, and 1 while the enable is on. Their attribute stack keeps them: after a push of
  POLYGON, a new offset and a pop, the old factor and bias come back; after POLYGON | ENABLE, a
  glDisable and a pop, the enable; after ENABLE alone the new offset stays.
- **5.3** (gpo2 in bt2's state): its glPolygonOffsetEXT sends u.hi 4A, the factor alone, and drops
  the bias (`__glvenim_PolygonOffsetEXT`), so the factor is u.hi 4A's and the bias 0.

The HLE answers 0x8038 from the last factor either command sent (`gofac`), 0x8039 from u.hi 2B's
bias and 0x8037 from the enable (`glget_tab`), and its pop puts the factor and bias back with
POLYGON, the enable with POLYGON or ENABLE (`attr_tab`; the pop first draws what is open in the
state before it, `rec_flush`).

**IRIX 6.5.22: OpenGL 1.1's** (CONFIRMED 2026-12-23: the library's two calls, ge.u's GE command
0x280 at 0xFFEA7420 and its line and point routines at 0xFFEC4C20, and `omf st`'s 54 triangles drawn
through SGI's microcode):
- glPolygonOffset(factor, units) sends u.hi 2B {factor, units, 1}, glPolygonOffsetEXT(factor, bias)
  {factor, bias, 0}. With word 2 set the constant is units x 2^(32 - the depth buffer's bits), those
  of u.lo BD's word 7: 32 in every window seen, so a unit is one stored step. With it clear, bias x
  0xFF7FF000 (6.2's 0xFF800000 is a part in a million off it; the HLE uses that for both).
- GL_POLYGON_OFFSET_FILL (0x8037, the extension's number) moves filled polygons, and them alone,
  from the next one on, as in 6.2.
- GL_POLYGON_OFFSET_LINE (0x2A02) and GL_POLYGON_OFFSET_POINT (0x2A01) move polygons drawn as lines
  or points under glPolygonMode. **When** they count is SGI's own: which routine draws such polygons
  is settled where glPolygonMode changes a face's mode (a glPopAttrib's change too) and at
  glRenderMode(GL_RENDER or GL_FEEDBACK) (0xFFEC5418), with the two switches as they are then. A
  glEnable or glDisable of them after it does nothing until the next of those.
- A line or point moves by its polygon's offset: the factor times the larger of |dz/dx| and |dz/dy|,
  taken from the triangle's three window vertices, plus the constant, added to each vertex's depth.
  The line keeps its own slope, and a point's square has one depth.
- Measured on lines whose triangle slopes 0.001 and 0.003 of the range a pixel, in stored steps:
  factor 2 + 25,719,452; 100 units + 100; both + 25,719,552; glPolygonOffsetEXT(2, 0.001) +
  30,006,028; (-1, -1) - 12,859,727. Filled polygons and points move by the same to within 10.
- glGet of POLYGON_OFFSET_UNITS (0x2A00) and of POLYGON_OFFSET_BIAS_EXT (0x8039) both answer word 1
  as it came.

The HLE does all of it: the constant in steps (`poffk`), the switches as glPolygonMode found them
(`pmpo`, `pm_off`), and for lines and points gl.vert's `pm_offset`, which works the slope out from
the triangle's three vertices. The two modes' draw records of the same trace give the same offsets
to a few parts in a million. On the graphics card (probe po2, 2026-12-23) the two modes' pictures
are the same in every pixel. The depths differ by rounding: by 594 steps at most for filled polygons
under factor 2, 259 for lines and 183 for points, and by up to 259 without any offset, so of 100
units, 100 steps, nothing shows.

### Stencil: u.lo A5, A6, 84, 8A, GL_STENCIL_TEST

DECODED in re-raster.md, the path CONFIRMED there by `steninject.py`; the words again here by
`rerast --pt` (CONFIRMED):

| Tag | Words | The GE writes |
|---|---|---|
| u.lo A5 | glStencilFunc: func (0x200-0x207), ref, mask (raw) | 0x8003 = mask << 24 \| ref << 16 \| ops \| (func - 0x200): (LEQUAL, 5, 0x3F) -> 0x3F050003 |
| u.lo A6 | glStencilOp: fail, zfail, zpass: KEEP 0x1E00, ZERO 0, REPLACE 0x1E01, INCR 0x1E02, DECR 0x1E03, INVERT 0x150A | 0x8003 bits 5:3 / 8:6 / 11:9 = 0 keep, 1 zero, 2 replace, 3 incr, 4 decr, 5 invert; **with the depth test off zpass goes into zfail's field too** ((ZERO, DECR, INVERT) -> 0xB4F: 1, 5, 5) |
| u.lo 84 | glStencilMask: mask (as IRIS GL's swritemask) | 0x8004 bits 13:6 (0x0F: 0x3FCC -> 0x03CC) |
| u.lo 8A | glClearStencil: value | the next stencil clear's value |
| u.lo 98 {0x0B90} | GL_STENCIL_TEST | 0x8000 bit 12 |

- The stencil is 8 bits, pixel word d + 2 (bt2's layout 0x0A28428A: d = 10), the depth band's B in
  the frame buffer. The mask and ref fields are 8 bits (bt2's mask 0xFFFFFFFF went in as 0xFF:
  INFERRED); glGet answers the whole words that came ([Readbacks](#readbacks-not-in-bt2)). The test
  and ops are GL's (raster.c `poly`, a GUESS there: no hardware evidence).
- **bt2's view through the sphere** (24124-24171): glEnable(STENCIL_TEST); glClearStencil(0);
  glClear(STENCIL); glStencilFunc(ALWAYS, 1, 1); glStencilOp(REPLACE, KEEP, REPLACE);
  glColorMask(0, 0, 0, 0); a 20-sided disc of radius 0.5 about (0, 0, 1), where the sphere is (u.lo
  60, depth test and culling on); glColorMask(1, 1, 1, 1); glStencilFunc(NOTEQUAL, 0, ~0);
  glStencilOp(KEEP, KEEP, KEEP); then the floor, shadows and pools again under a wider projection
  (1.32 on the diagonal against 2.41: 74 degrees against 45), before the sphere itself.
- **HLE:** the GL record's fragment block (gfx.inc `GL_F_FRAG`) has these fields in the GE's
  encoding.

### u.lo A4 (4 words): glColorMask

r, g, b, a (each & 0xFF, GLboolean) -> 0x800E / 0x800F, 12 bits a channel, and a merging program
(re-raster.md "Colour masks", DECODED; blendinject.py checks it). a is the alpha planes' lane,
0x800E[31:20] ([re-raster.md](../re-raster.md#destination-alpha); probe da1). bt2 masks its stencil
pass (0, 0, 0, 0) and each shadow to one channel ((1, 0, 0, 0), (0, 1, 0, 0), (0, 0, 1, 0)) around a
glColor3f(0.0625) polygon. **Clears under a mask** clear the unmasked channels, as GL has it. The
HLE's Fill record carries the mask in [25..26] as a triangle's does (gfx.inc), and raster.comp keeps
the masked channels. ge.u sends such a clear as a masked read-modify-write of each colour word
([re-raster.md](../re-raster.md#masked-writes-glclear-under-glcolormask)). Both pipes give gt3's
clear_mask GL's result: a cell of (0.2, 0.4, 0.6), glColorMask(1, 0, 1, 0) and glClear to (1, 1, 0)
leave (1, 0.4, 0), R and B cleared and G kept (probe cm1 has four masks:
[re-tests.md](../re-tests.md#injected-probes)). The colour mask is applied to drawing too (the
fragment block, gl.frag). glClear(COLOR | DEPTH) ignores it, as ge.u does ([u.lo
87](#ulo-87-1-word-glclear)).

### Blending: u.lo A2 (2 words), A3 (1), 96 (4)

| Tag | Words |
|---|---|
| u.lo A2 | glBlendFunc: sfactor, dfactor (GL enums, raw) |
| u.lo A3 | glBlendEquationEXT: mode |
| u.lo 96 | glBlendColorEXT: r, g, b, a (floats; libGLcore doesn't clamp, unlike IRIS GL's `blendcolor`) |

The GE compiles them into the triangles' program at 0x8044 (re-raster.md "Blending": every valid
pair injected from backtrace's state; blendinject.py checks ten modes). As the HLE's blend word
([22], raster.c's BF_* and BE_*):

| GL factor | Value | raster.c | | GL equation | Value | raster.c |
|---|---|---|---|---|---|---|
| ZERO, ONE | 0, 1 | 0, 1 | | FUNC_ADD_EXT | 0x8006 | 0 add |
| SRC_COLOR, ONE_MINUS_SRC_COLOR (dfactor) | 0x300, 0x301 | 2, 3 | | FUNC_SUBTRACT_EXT | 0x800A | 1 |
| SRC_ALPHA, ONE_MINUS_SRC_ALPHA | 0x302, 0x303 | 4, 5 | | FUNC_REVERSE_SUBTRACT_EXT | 0x800B | 2 |
| DST_ALPHA, ONE_MINUS_DST_ALPHA | 0x304, 0x305 | 6, 7 | | MIN_EXT | 0x8007 | 3 |
| DST_COLOR, ONE_MINUS_DST_COLOR (sfactor) | 0x306, 0x307 | 8, 9 | | MAX_EXT | 0x8008 | 4 |
| SRC_ALPHA_SATURATE (sfactor) | 0x308 | 10 | | | | |
| CONSTANT_COLOR_EXT, ONE_MINUS_ | 0x8001, 0x8002 | 11, 12 | | | | |
| CONSTANT_ALPHA_EXT, ONE_MINUS_ | 0x8003, 0x8004 | 13, 14 | | | | |

- A factor GL 1.0 doesn't allow on a side draws nothing; ONE / ZERO is no blending under any
  equation; the destination alpha is the pixel's alpha planes, which the result's alpha is
  written to, the factors on alpha as GL has them (the destination alpha was 1
  before: [re-raster.md](../re-raster.md#destination-alpha), probe da1).
- bt2: the pools glBlendFunc(ONE, ONE), the sphere (ONE_MINUS_SRC_ALPHA, SRC_ALPHA), both after
  glEnable(GL_BLEND). (IRIS GL's u.hi 41 takes BF_* numbers instead.)

### u.lo 9A (2 words): glAlphaFunc

| Word | Meaning |
|---|---|
| 0 | func, 0x200-0x207 |
| 1 | ref: a float |

The GE writes 0x4197 = (func - 0x200) << 12 \| ref12 while GL_ALPHA_TEST is on, and 0x7000 (ALWAYS)
when it goes off; glAlphaFunc with the test off writes nothing until it goes on (CONFIRMED, `rerast
--pt`). ref12 = 4095 x clamp(ref, 0, 1) - 1/2, rounded down, at least 0 (INFERRED from 0.5 -> 2047,
0.25 -> 1023, 0.999 -> 4090, 1.0 and 1.5 -> 4094, -0.5 and 0 -> 0). IRIS GL's u.hi 46 makes the same
register from an 8-bit ref (ref x 16 + 7). Both renderers make the test: the JIT's raster from
0x4197 (perfly's trees; re-raster.md), the HLE (`hgl_glaf`, gl.frag) with the ref as 8 bits,
round(255 clamp(ref, 0, 1)), against the fragment's alpha at 8 bits, rounded. OPEN: the GEs'
compares 12 bits with ref12, so a fragment whose alpha lies within half of 1/255 of the ref can pass
in the one and fail in the other. glGet can't tell (ALPHA_TEST_REF is the same in both: CONFIRMED by
injection, 2027-01-01), only the picture; ref12 in the fragment block's [16] would settle it. bt2
sends glAlphaFunc(ALWAYS, 0) at make-current and never enables the test.

### u.lo A1 (1 word): glLogicOp; dither; u.lo 82

- **u.lo A1**: the opcode, 0x1500 CLEAR ... 0x150F SET, raw. With GL_LOGIC_OP (0x0BF1) on in bt2's
  RGB window nothing changed (CONFIRMED: no passthrough written): GL 1.0's logic op is colour-index
  only. Not measured in a colour-index window. When it counts in IRIX 6.5.22, with OpenGL 1.1's
  GL_COLOR_LOGIC_OP: [The logic op](#the-logic-op-opengl-11-irix-6522).
- **GL_DITHER** (0x0BD0): a flag; nothing written (CONFIRMED). The RE has no dithering to do.
- **u.lo 82** glIndexMask: the mask. In colour-index mode ge.u keeps M = the mask & int(u.hi
  50's largest index + 1/2) (IRIX 6.2's sub_FFEA4F00: ctx + 0x7414 the mask, ctx + 0x7418 the
  bound, [0x3374] M; in RGB mode it keeps the mask alone) and writes 0x800E = 0, 0x800F = M << 16,
  with the merge program whenever M isn't 0xFFF (sub_FFEA7548; CONFIRMED from its code and gt5's
  stream, [re-raster.md](../re-raster.md#blending)). u.hi 50 itself sets M to the bound, every bit
  of the window's (sub_FFEA49E8). So an 8-bit window draws every index under 0xFF, the stored
  index's bits 11:8 kept. Carried out in venice HLE (`hgl_imask`, `hgl_cimax`:
  the fragment block's [2] and [3]; gl.frag merges the index, INFERRED as the raster models do)
  and in both raster models; on glClear(COLOR) too, as a masked fill, but not on glClear(COLOR |
  DEPTH) ([u.lo 87](#ulo-87-1-word-glclear)). glPushAttrib(COLOR_BUFFER) keeps it.

## Clears

### u.lo 87 (1 word): glClear

| Bit | Buffer |
|---|---|
| 0x4000 | COLOR_BUFFER_BIT: the draw buffer(s), the clear colour |
| 0x0100 | DEPTH_BUFFER_BIT: the clear depth |
| 0x0400 | STENCIL_BUFFER_BIT: the clear stencil (through the stencil mask: re-raster.md) |
| 0x0200 | ACCUM_BUFFER_BIT: the accumulation buffer, to glClearAccum's values ([glAccum](#glaccum-ulo-86)) |

- **Where:** the window, cut to the scissor box when GL_SCISSOR_TEST is on, **never the viewport**
  (CONFIRMED: viewport (100, 50, 200, 100) still cleared the whole window; the scissor on cleared
  exactly its box).
- **The colour** is rounded: glClearColor(0.5, 0.25, 0.1, 1) stored (2048, 1024, 410), (0.001,
  0.0002, 0.9999) stored (4, 1, 4095) (CONFIRMED); a triangle stores floor(c x 4095 + 1/2048), the
  GE's float32 product rounded to 10 fraction bits (hle-irisgl.md "The GE's rounding"). The colour
  band's fourth field isn't the alpha (0 here). ge.u's GE_OPENGL_CLEAR (GE command 0x554,
  sub_FFEEA730) computes it in double, trunc(c x 4095 + 0.5), c clamped to 0..1 as u.lo 88 keeps it,
  and so does the HLE (injected into bt2, 0.3, 0.9, 0.7 -> 1229, 3685, 2866 and 0.1, 0.5, 0.123456
  -> 410, 2048, 506, the JIT's, CONFIRMED).
- **The GEs' checks:** a mask with a bit outside 0x4700 is their error 0x501, nothing cleared, and
  nothing is cleared in selection or feedback (their 0x32D0 & 0x1800; 918's `sub_FFEE7210`, 0x3310
  & 0x1800); the HLE's both (selection and feedback CONFIRMED by injection into
  bt2: no raster word in venice JIT, the frame unchanged in both).
- **The depth** is glClearDepth's value through the [depth range mapping](#ulo-92-2-words-gldepthrange):
  1.0 -> 0x7F800000, 0.5 -> 0xFFC00800, 0.25 -> 0xBFE00C00, 0 -> 0x80001000 (CONFIRMED).
- **Which buffers:** u.lo F1's ([below](#ulo-f1-1-word-gldrawbuffer)); a masked clear (GL's result;
  the JIT clears nothing): [u.lo A4](#ulo-a4-4-words-glcolormask).
- **The masks** (2026-12-05): COLOR alone clears under glColorMask or glIndexMask (a colour
  index's M = the mask & u.hi 50's indexes, so an 8-bit window's under 0xFF whatever the mask; a
  mask of no bits clears nothing) and DEPTH alone under glDepthMask. **COLOR | DEPTH clears every
  colour bit and the depth whatever all three masks**: ge.u takes a mask with both bits to IRIS
  GL's czclear routine (5.3's sub_FFE849E0, 6.2's sub_FFE859E0), which turns the masks on for its
  run (CONFIRMED from both releases' code and by injection into gt3 and gt5), and libGLcore sends
  the program's mask as it is (`__glvenim_Clear`), so this is SGI's behaviour where GL masks both.
  The HLE's (`hgl_glclear`, `clr_mask`; probe mc1;
  [re-raster.md](../re-raster.md#masked-writes-glclear-under-glcolormask)).
- **The stencil** of a multisampled window gets stray bits from ge.u
  ([re-raster.md](../re-raster.md#the-stencil-clears-stray-bits)): under venice JIT the reflections
  in SGI's demo Smoke & Mirrors spill over its walls. The HLE clears to glClearStencil's value.
- **In an overlay visual's context** (u.lo BD's draw mode 0x40: [Make-current](#make-current)) COLOR
  puts glClearIndex's index, held to u.hi 50's planes, into the overlay's planes under glIndexMask,
  as IRIS GL's `clear` does in OVERDRAW
  ([hle-irisgl.md](hle-irisgl.md#the-draw-modes-pupdraw-overdraw-underdraw)); with DEPTH too, under
  every bit. From 918 on such a visual has no depth or stencil and the window's stay; 5.3's GEs
  clear the window's (CONFIRMED by injection, probe ov1 for 6.2).
- **No pattern:** glClear doesn't look at the polygon stipple (CONFIRMED from 5.3's `sub_FFEEA730`).
- bt2: glClear(COLOR | DEPTH) at its frame's start with the defaults (black, depth 0x7F800000:
  CONFIRMED from the frame buffer after it); glClear(STENCIL) before its reflection.
- `glTagSampleBufferSGIX`, the multisampled programs' quick clear, isn't a glClear: it is u.lo 85's
  mode 7 ([hle-irisgl.md](hle-irisgl.md#ulo-85-3-words-clear)).

### u.lo 88 (5 words), u.lo 89 (1), u.lo 8A (1): the clear values

| Tag | Words | Call |
|---|---|---|
| u.lo 88 | 0x4000, r, g, b, a | glClearColor (floats) |
| u.lo 88 | 0x0200, r, g, b, a | glClearAccum |
| u.lo 88 | 0x10000000, index, 0, 0, 0 | glClearIndex (a float) |
| u.lo 89 | depth (a float; libGLcore converts the double, no clamp) | glClearDepth |
| u.lo 8A | value | glClearStencil |

(CONFIRMED, code; u.lo 88 {0x4000} and u.lo 89 by injection.) IRIS GL's clears are u.lo 85.
ge.u (sub_FFEEA2C0) keeps glClearColor's values clamped to 0..1, glClearAccum's to -1..1 (NaN -1;
its ctx + 0x70E0) and glClearIndex's truncated to 12 bits; the HLE the same (glClearAccum's and
the index's truncation: 2.7 had cleared to 3, the GEs' 2).

### glAccum (u.lo 86)

{op, value}: libGLcore's `__glvenim_Accum` sends GL's operation as it is (GL_ACCUM 0x100, GL_LOAD
0x101, GL_RETURN 0x102, GL_MULT 0x103, GL_ADD 0x104; any other is its GL_INVALID_ENUM, unsent) and
the value as a float. IRIS GL's `acbuf` sends its operations 0-5 on the same tag
([re-hle.md](../re-hle.md#the-accumulation-buffer)). The GEs' command is GE_ACBUF (0x1E4,
ge.u sub_FFE7BAC0) (CONFIRMED, code):
- **The buffer:** nothing happens without one. u.hi 4E is its size, the visual's (libGLcore's ctx +
  0x6BB0, sent at [make-current](#make-current)): 0, 12 or 24 (ge.u's ctx + 0x6B74); u.hi 4F's word
  gives it a quarter of that in words (powerflip's 0x1028440D: words 10-12). **IRIX 6.2's libGLcore
  sends neither**: the size is u.lo BD's word 8 (gt3's 12, GLQuake's 0; CONFIRMED by injection into
  GLQuake's state, 2026-12-04: 12 there gave venice JIT's GEs a buffer that
  glClear(GL_ACCUM_BUFFER_BIT) filled, word 16 alone didn't), and the HLE takes it there
  (`hgl_glcfg`: gt3's accum cell, probe ac1). IRIS GL's `gconfig` still sends u.hi 4E in 6.2
  (recc2). A 12-bit buffer's routine is sub_FFE7DC48; a 24-bit buffer's (6.2's sub_FFE7CA20, 5.3's
  sub_FFE7BBA0) has its own programs and weights, which both raster models and the HLE carry out
  ([re-raster.md](../re-raster.md#the-24-bit-buffer)).
- **In an OpenGL context** (ge.u's ctx + 0x6BC0, set by GE_INIT_CONTEXT when p.hi 13's word 1 is
  0) the operation becomes (op & 15) + 1, IRIS GL's: GL_ACCUM 1 accumulate, GL_LOAD 2
  clear-accumulate, GL_RETURN 3, GL_MULT 4, GL_ADD 5; in selection or feedback (the GEs' 0x32D0 &
  0x1800, from glRenderMode's GE_OPENGL_RENDER_MODE, 0x680; 918's GE_ACBUF `sub_FFE7CA00`, 0x3310)
  nothing happens, the HLE's too (IRIS GL's `acbuf` acts in either mode).
- **The weights** (a 12-bit buffer): the value as a double, 0 when negative or NaN; OpenGL's
  accumulate and load x 16, its add x 4096, each rounded to single; then as IRIS GL's (re-hle.md
  "The accumulation buffer"): accumulate and load min(v, 16), min(round(v 2^20),
  0xFFFFFF) << 8; return min(v, 1), round(v 4096) << 8; multiply min(v, 16), min(round(v 2^24),
  0x0FFFFFFF) >> 4; add min(v, 4096), min(round(v 4096), 0xFFFFFF) << 8; round(x) = floor(x +
  1/2).
- **Return happens in an OpenGL context too** (CONFIRMED 2026-12-04 by the raster stream): the GEs
  send OpenGL's return program, injected into bt2's state (5.3's ge.u) and in gt3's accum test
  (6.2's), with its weight (0x8008 = 0x00100000 for 1.0). The program is a word shorter than IRIS
  GL's; both raster models draw it, as their operation 7 (re-raster.md "The accumulation buffer":
  the units), and venice JIT drew nothing there before. It writes the banks a draw writes (0x338C,
  their number, 1 from 6.2's GE_INIT_CONTEXT, and 0x33A4 on; 5.3's number is 0x334C), which OpenGL's
  draw-buffer state sets, one for each buffer drawn (sub_FFED53A0, from glDrawBuffer, glPopAttrib
  and p.hi 39's command), and IRIS GL's u.hi A2 (`gl_loadbanks`, GE_LOADBANKS 0x1E0), 1 while
  GE_ILDRAW's (0x128) word 1 is kept non-zero, else its word 3.
- **The buffers** (CONFIRMED 2027-01-01 by injection, 6.2 and 6.5.22): GL_ACCUM and GL_LOAD read the
  read buffer, glReadBuffer's, whatever is drawn into; GL_RETURN writes every buffer drawn into, and
  with glDrawBuffer(GL_NONE) the GEs send none, while the other operations go on. A colour mask
  doesn't change what is returned, as GL says it should
  ([re-raster.md](../re-raster.md#the-accumulation-buffer)). Probes ac2 and ac3.
- **The HLE** (`hgl_acbuf`) sends the JIT's record (re-raster.md "The accumulation buffer") with the
  GEs' own weights, above, and OpenGL's return as operation 7: the raster models keep each library's
  accumulators in its own colour units, OpenGL's 0-4095 and IRIS GL's 0-255 (re-raster.md "The
  accumulation buffer": the units, INFERRED), so OpenGL's weights give GL's results there.
- **glClear's ACCUM_BUFFER_BIT** (ge.u's sub_FFE889C8, with a buffer of 12 or 24) fills the
  accumulators, after the colour's Fill, with glClearAccum's values: trunc(f x 4095.0) in single
  precision, each & 0xFFF (a negative one wraps: -0.5 -> 2049, -1 -> 1, where GL's would be
  negative), RGBA's four 12-bit values packed in three words; a window of more than 12 rectangles
  takes the polygon path (sub_FFE8A1C0). A 24-bit buffer's value is f x 8388607 + 8388608 in single
  precision, truncated and clamped to 0..0xFFFFFF (INFERRED from the GEs' fills: 0.5 0xC00000, -0.25
  0x600000, 1 0xFFFFFF, -1 1, 0.999 0xFFDF3A, -0.5 0x400000), the HLE's too (`hgl_glclear`).
- **Checked** (2026-12-03) by injection into bt2's state, u.hi 4F 0x1028440D and u.hi 4E 12 sent
  first, venice JIT against venice HLE under the validation layer (BREAK + sync, every log empty):
  the cleared accumulators and colours are the JIT's in every case (0.25, 0.5, 0.75 -> 1023, 2047,
  3071; -0.5, 0.1, -1 -> 2049, 409, 1); without u.hi 4E neither draws; GL_ACCUM 1/32 twice, then
  GL_RETURN 1.0, returns (128, 64, 32) of (2048, 1024, 512); GL_LOAD 0.3, GL_ACCUM 0.37, GL_MULT
  0.77 and GL_RETURN 0.9 on (2866, 1229, 3685) return (1329, 568, 1709), GL's (1330.7, 570.6,
  1711.0); the JIT's accumulators carried the GEs' scales then (16 times the HLE's after GL_ACCUM
  and GL_LOAD, saturated past 32767; GL_ADD 0.0001 adds 1677 there, 0 here), its frames without
  the returns. The two agree: gt6's ogl accum cell (GL_ACCUM 0.5 twice, GL_MULT
  1.5, GL_ADD -0.05, GL_RETURN 1.0) within 3 / 4095, colours and accumulators, and probe ac1
  equal. No program on the disks calls glAccum (the census).

## Buffers and frames

### u.lo F1 (1 word): glDrawBuffer

The mode, raw (5.3's libGLcore accepts 0 and 0x400-0x40C). The GEs' GE_OPENGL_DRAW_BUFFER (0x564)
checks it against the window: a mode that needs a buffer the window hasn't is GL_INVALID_OPERATION,
and the mode stays as it was (CONFIRMED 2026-12-22 from ge.u's code, 6.5.22's sub_FFED6BE0 and 5.3's
sub_FFEF5780, which compare alike):

| Mode | Needs | Drawn |
|---|---|---|
| NONE 0 | | nothing |
| FRONT_LEFT 0x400 | | the left buffer on display |
| FRONT_RIGHT 0x401 | stereo | the right one on display |
| BACK_LEFT 0x402 | a double-buffered window | the left one not on display |
| BACK_RIGHT 0x403 | double-buffered, stereo | the right one not on display |
| FRONT 0x404 | | the buffer on display, in a stereo window the left and the right |
| BACK 0x405 | double-buffered | the one not on display, likewise |
| LEFT 0x406 | | the left buffer, in a double-buffered window front and back |
| RIGHT 0x407 | stereo | the right, likewise |
| FRONT_AND_BACK 0x408 | | every one there is |
| AUX0-3 0x409-0x40C | that auxiliary buffer | it |
| 0x40D and above | | as before: GL_INVALID_ENUM on 5.3, GL_INVALID_OPERATION from patch 918 on (CONFIRMED by injection, 2027-01-01) |
| anything else | | as before: GL_INVALID_ENUM |

**The GEs** keep a flag for each of the four buffers and send the raster a program with a part for
each one drawn ([re-raster.md](../re-raster.md#the-draws-buffers); CONFIRMED by injection in 5.3,
6.2 and 6.5.22: with the bank on display 0, FRONT drew bank 0, BACK bank 1, LEFT and FRONT_AND_BACK
both, and RIGHT and AUX0 in a mono window what was in force before, as the error leaves it).
Blending and a logic op work with one stored pixel for both, the front buffer's. u.lo BD raises the
flag of its window's default buffer and lowers none (CONFIRMED from 6.5.22's sub_FFED6578 and by
injection in 6.2), so a context that had FRONT in force draws into both after a BD of a
double-buffered window, until the glDrawBuffer that libGLcore sends after it.

**The HLE** (`hgl_gldb`, `gl_bufchk`, `gldraw_apply`) checks a mode so, by the window's buffers as
[u.lo BD](#make-current) names them. It keeps the left buffers only, so FRONT_RIGHT, BACK_RIGHT and
RIGHT draw no colour (the depth and the stencil they do), and FRONT, BACK and FRONT_AND_BACK their
left ones. AUX0-3 draw where the mode before them did: a picture drawn there to be read back is
found there. venice JIT draws nothing into one. Under FRONT_AND_BACK both buffers get what the
blending or the logic op makes of the front buffer's pixel, as the GEs do it (`buffers`).

The mode is kept symbolically: it follows the kernel's p.hi 37 (below).

### u.lo F2 (1 word): glReadBuffer

The read side: the buffer glReadPixels reads. libGLcore sends GL's enum
(`__glvenim_ReadBuffer`), and GE_OPENGL_READ_BUFFER (5.3's sub_FFEF5F20 and sub_FFEF5D68, read
2026-12-03; 6.5.22's sub_FFED6E80, 2026-12-22) checks it against the window, as glDrawBuffer's is:

| Mode | Reads |
|---|---|
| FRONT 0x404, FRONT_LEFT 0x400 | the bank on display |
| BACK 0x405, BACK_LEFT 0x402 | the other bank; GL_INVALID_OPERATION in a single-buffered window |
| LEFT 0x406 | the back when double-buffered, else the front |
| FRONT_RIGHT 0x401, BACK_RIGHT 0x403 | the right buffers alike; GL_INVALID_OPERATION without stereo |
| RIGHT 0x407 | the back right one when double-buffered, else the front right one; the same error |
| AUX0-3 0x409-0x40C | that buffer; GL_INVALID_OPERATION where the window hasn't it |
| 0x40D and above | GL_INVALID_ENUM on 5.3, GL_INVALID_OPERATION from patch 918 on |
| FRONT_AND_BACK 0x408, NONE, anything else | GL_INVALID_ENUM |

An error leaves the mode as it was. Before any glReadBuffer the read buffer is GL's default, BACK
when double-buffered, else FRONT; glGet(READ_BUFFER) answers the mode as given (LEFT stays 0x406).
**The HLE** (`hgl_glrb` keeps the mode, `hgl_rdmode` picks the bank) does the
same, and in stereo windows and ones with auxiliary buffers too (`gl_bufchk`; 5.3's
ge.u keeps their sizes at the context's 0x6BCC and 0x6BE0, CONFIRMED). It hasn't those buffers:
their modes read the back when double-buffered, else the front. CONFIRMED by injection into bt2's
double-buffered context, bank 0 on display: FRONT, BACK, LEFT, FRONT_LEFT, FRONT_RIGHT,
FRONT_AND_BACK, BACK_LEFT and AUX0, each followed by a 4 x 4 glReadPixels, read banks 0, 1, 1, 0, 0,
0, 1, 1 in venice JIT (the raster's read bank) and in the HLE; glGet(READ_BUFFER) answered 0x405
before any, then 0x404, 0x402 and 0x406, in both.

### p.hi 37: the bank on display (the kernel's)

**Word 0 is the physical bank on display (the front buffer); BACK draws to the other** (CONFIRMED by
injection: after p.hi 37 {1}, BACK drew bank 0 and FRONT bank 1; FRONT set before a p.hi 37 {1}
then drew bank 1). OpenGL never sends IRIS GL's u.hi A2 (`gl_loadbanks`): the kernel keeps the
bank. In bt2 it is sent before every activation of the GL context with the current front (16474,
16643, 33816: {0}) and after the swap with the new one (33821: {1}, then p.hi 1E / 1F show it).
SGI's name is `cp_opengl_validate_bank` (INFERRED), and 5.3's `cp.u` sends it to the GEs as GE
command 0x6A4, `GE_OPENGL_VALIDATE_BANK`. 1 word in IRIX 5.3's `cp.u`, 3 from 6.1 on (re-hle.md;
the window's origin, below). A single-buffered context (u.lo BD word 2 bit 0 clear) drew BACK into
bank 0 (INFERRED from one injection). **HLE:** keep word 0 per bank (context) and resolve FRONT and
BACK at each draw and clear.

**From patch 0918** (rec9: tex_cube and fadeflip on the fully patched 4D/480, 2026-11-28) the kernel
sends p.hi 37 only as it makes a window, as {x, y, n}: the corner of the drawable that is read, the
window itself as a rule (tex_cube {11, 856, 0}, fadeflip {32, 892, 0}: their viewports' corners),
which 0918's `cp.u` broadcasts as GE command 0x6C0, `GE_OPENGL_VALIDATE_BANK` in 6.1's numbering.
The bank on display comes in **p.hi 39 {bank, bank}** (GE 0x698, a command newer than SGI's
`gecmds.h`: no name), before each activation and after each swap: tex_cube's {0, 0}, then {1, 1}
after its first swap (with p.hi 1F {1}) and {0, 0} after its second; fadeflip's {0, 0} as it starts,
{1, 1} after its swap. fadeflip drew BACK into bank 1 (the JIT) while bank 0 was on display. The
first word is the bank on display of the drawable drawn to, the second of the one read
(glXMakeCurrentReadSGI's; CONFIRMED from 6.5.22's `fcg_ge.u`, sub_FFED6B38 and sub_FFED6320): the
same in every recording of one drawable. The third word of a 3-word p.hi 37 isn't the bank on
display but the number of the [pixel buffer](../re-raster.md#pixel-buffers) that reads and copies
take, 0 for a window's (CONFIRMED from `fcg_ge.u`, 0xFFE8B370, and from SGI's demo Brush, whose
pixel buffer sends 0x38 there and in p.hi 1D's word 3). **HLE** (`hgl_glbank`): both words of p.hi
39, and p.hi 37's corner and number for reads and copies.

**A copy's read starts at that origin** (CONFIRMED on IRIX 6.2's ge.u, 2026-12-10: with a window's
place moved in a trace, its copies read the old place until p.hi 37 is moved as well as p.hi 1D,
which places what is drawn: [rmcount.py](../../tools/re/rmcount.py) moves both). The kernel sends
the two together, with one corner unless another drawable is read, and venice HLE reads from p.hi
37's from patch 0918 on, from p.hi 1D's before.

### Swaps and finish: u.hi 72 (1 word)

- **glXSwapBuffers** (`__glSwapBuffers`): `venice_flush_pgs(0)`, which is **u.hi 72 {0}** (no wait),
  then the swap ioctl (1005). The kernel then sends p.hi 37 and p.hi 1E / 1F
  ([re-hle.md](../re-hle.md#what-the-ges-tell-the-host)). bt2's frame
  ends so: 33798 glDisable(STENCIL_TEST), 33799 u.hi 72 {0}, a context switch to X and back,
  33821-33823 p.hi 37 {1}, p.hi 1E {0xc, 8, 0, 1}, p.hi 1F {1}.
- **glFinish**: `venice_flush_pgs(1)`, **u.hi 72 {1}**, then `venice_wait_rdata`: it waits for a
  readback. No trace has it (no u.hi 72 {1} in any cmdseq); GUESS: the GEs answer as for the other
  readbacks (the rdata page's flag). IRIS GL's finish sends 0 and waits for nothing. glFlush sends
  nothing. **HLE:** the flag alone, nothing else written (`h_finish`; glFinish reads no value).
- The GEs' u.hi 72 handler writes passthrough 0x801F = 0xFEEDDEEF, a marker (hle-irisgl.md): **HLE:**
  a natural point to flush the draw list.

### Make-current

`__venice_config` (CONFIRMED, code) sends, at every make-current, what bt2 sends at 16479-16490:

| Tag | Words (bt2) | Meaning |
|---|---|---|
| u.hi 37 + u.hi 50 | {1}, {255.0} | `venice_rgbMode`; `venice_indexMode(bits)` sends {0}, {2^bits - 1}: IRIS GL's colour mode and clamp words |
| u.lo BD | {1, 0x10, 1, 0} (4 words in 5.3, 16 in 6.1, 18 from 918: re-hle.md) | the window's buffers (the GEs' GE_OPENGL_CONFIG), from the visual's config, which `__venice_config` prints under `GLDEBUG` as "rgb index isize hires db st zb ss acc". Each word's meaning is CONFIRMED from ge.u's code (2026-12-22: 5.3's sub_FFEF5B20, 6.5.22's sub_FFED6578). **5.3's:** word 0 12-bit colour (**hires**); word 1 the draw mode, a table's entry for the visual, 0x10 being IRIS GL's NORMALDRAW (injected 0x20 and 0x40 changed what the pixels got, as PUPDRAW / OVERDRAW do); word 2 bit 0 double-buffered (**db**), bit 1 stereo (**st**), bit 2 multisampled (the config's word 0x40, which also sends glSamplePatternSGIS); word 3 the auxiliary buffers. **From 0918 on:** word 0 is 1 (0 leaves the window drawn in as it was), then 12-bit colour, the draw mode, double-buffered, stereo, the samples, the bits of the stencil, of the depth and of the accumulation buffer, and the auxiliary buffers in word 9; words 10-17 are the same but the draw mode for the window read. rec9's are {1, 1, 0x10, 1, 0, 0, 8, 0x20, ...}, 6.2's gt3's {1, 1, 0x10, 0, 0, 0, 8, 0x20, 0x0C, 1, 1, 0, 0, 0, 8, 0x20, 0x0C, 1}. The GEs work out the pixel's layout from them ([re-raster.md](../re-raster.md#multisampling) "The layout"), and set the draw and the read buffer to BACK in a double-buffered window, else FRONT |
| u.hi 4F | {0x0A28428A} | the pixel layout (`venice_imp_resolve`): double-buffered RGB, depth from word 10, the stencil word 12 (re-raster.md) |
| u.hi 4E | {0} | the accumulation buffer's size, the visual's (libGLcore's ctx + 0x6BB0): 0 none, 12 or 24 ([glAccum](#glaccum-ulo-86)); 5.3's only: 6.2's libGLcore sends u.lo BD's word 8 instead |
| u.hi 44 | {0, 0, 2, 1.0, 0, 0x20, 8} | {multisampling on, 0, 2, 1.0, the config's word 0x40 (GUESS: the samples), zb, ss}: IRIS GL's words (`mssample`, `msalpha` and `msmask` in words 1-3: hle-irisgl.md) but for the depth and stencil sizes at the end (IRIS GL sends 0, 0) |
| u.hi 3E | {0x20, 8, 0, 0, 0} | `venice_zbuffer_resolve`: the depth and stencil sizes; **word 2 (the depth test) always 0** |
| u.lo 9A, 95, A4 | {ALWAYS, 0.0}, {1}, {1, 1, 1, 1} | glAlphaFunc(ALWAYS, 0), glDepthFunc(LESS), glColorMask(1, 1, 1, 1) |
| u.lo 91, C8 | {0, 0, 798, 763} each | `__glVenice_InitViewportScissor`: glViewport and glScissor to the window |

**An overlay visual's context** (SGI's Inventor draws its logo in one, perfly and clipfly their
text, drop its whole help) sends u.hi 37 {0}, u.hi 50 {2^planes - 1} and u.lo BD with the draw mode
0x40 (UNDERDRAW 0x80, PUPDRAW 0x20): word 1 of 5.3's 4, word 2 of 918's. The GEs (GE_OPENGL_CONFIG,
5.3's `sub_FFEF5B20`, 6.5.22's 0xFFED6578) take the mode's number of planes from that index, in
place of IRIS GL's u.hi 4B, and make the plane masks when the draw buffers are set (CONFIRMED from
both codes and by injection, probe ov1). The HLE (`hgl_glcfg`, `gldraw_apply`) the same: everything
such a context draws goes into [the mode's
planes](hle-irisgl.md#the-draw-modes-pupdraw-overdraw-underdraw).

**A new context starts from GL's defaults** (INFERRED, recc1: the Crimson, IRIX 6.2). The kernel makes
contexts in the GE's banks, and an IRIS GL context keeps much of what the bank's last one left
(hle-irisgl.md "Defaults"); libGLcore doesn't send GL's initial state. ideas_ogl's context came in
the bank where ep (IRIS GL) had left flat shading, sends no glShadeModel, and the JIT draws its
backdrop smooth. So the HLE marks a bank not OpenGL's at a new context (p.hi 16 0x12345678:
`hgl_newctx`), and its first OpenGL command (u.lo BD, as libGLcore makes it current) gives it GL's
defaults (`ogl`): besides the materials, lights, tests and colours it always set, smooth shading,
widths 1, depth writes, NORMALIZE, texturing, texgen, the stencil test, fog, the pattern, select
mode and COLOR_MATERIAL off, no colour mask or polygon offset, the clear colour 0, the polygon
stipple all ones, the matrices the identity with MODELVIEW current. An IRIS GL program that comes
into the bank after it (shad and perfly after ideas_ogl) is drawn by IRIS GL's rules.

### Readbacks (not in bt2)

A program waits for each (`venice_wait_rdata`), so one the HLE didn't answer would hang it live, and
no offline replay shows that. bt2 has no OpenGL readback; the layouts below are what libGLcore
reads (CONFIRMED, code), checked by injection into bt2's state and, for glReadPixels, on gt3's 53
reads ([below](#glreadpixels-uhi-87-86-ff)). The HLE answers every one (`gfx/hle.asm` `h_glans`,
`gfx/hlegl.asm` "OpenGL's readbacks").

- **The page:** an answer goes into the context's rmap page as IRIS GL's do (`rdata`: word 0
  cleared, the values from word 1, then word 0 = 1). `venice_wait_rdata` spins on word 0, then
  `sginap`s, and clears it; `venice_get` and `venice_get_special` return the page + 8, so **the
  values start at word 2**; glGetLight / Material / TexGen read a count at word 1 first.
- **The senders:** `venice_get(pname)` stores u.hi E7 {pname}; `venice_get_special(tag, word)` one
  tagged word; `venice_get_special2(tag, a, b)` three, {a, b, 0}.

| Tag | Words | Call | Read from the page | The HLE's answer |
|---|---|---|---|---|
| u.hi E8 | 0xDBDBDBDB | glGetError | word 2, the error | the first error since glGetError last asked, then none, as the GEs (CONFIRMED by injection: [u.lo AD](#ulo-ad-1-word-a-gl-error)) |
| u.hi E7 | pname | glGetBooleanv / Integerv / Floatv / Doublev of the GEs' pnames (below) | from word 2, as libGLcore's table types them | `glget_tab` (below) |
| u.hi EE | 0xBABEFEED | `venice_get_current`: glGet's CURRENT_* and EDGE_FLAG | 28 floats from word 2 (below) | as the GEs answer (CONFIRMED by injection 2026-12-07, probes gcu1-gcu3: venice JIT's words, 0 apart but z's last bit in 13 of gcu3's 96): word 1 the count, 28; the current colour, index (the colour's red in RGB mode, the colour's red the index in colour-index mode: [Colours](#colours)), normal and texture coordinate; the raster's colour, index and texture coordinate as glRasterPos took them, its position the window's x and y on the vertex grid's corners, floor(16 v + 3/128) / 16, z and the clip w ([glRasterPos](#glrasterpos-and-glbitmap)), valid, distance 0 (GL's is the eye's); the edge flag glEdgeFlag's |
| u.lo 7C | the light's index 0-7, pname, 0 | glGetLightfv / iv (`__glvenim_GetLightfv` takes 0x4000 off the light first, on every release) | word 1 the count, then floats | the light as given (`gls.given`), alphas too, but POSITION and SPOT_DIRECTION as they were taken to eye space ([The equation](#the-equation)): the position's w 1 or 0, the direction of unit length. CONFIRMED by injection on 5.3, 6.2 and 6.5.22 (probe glm1) |
| u.lo 7D | face (0x404, 0x405), pname, 0 | glGetMaterialfv / iv | word 1 the count, then floats | what glMaterial set last, alphas too; COLOR_MATERIAL's colour doesn't show in it (CONFIRMED, probe glm1) |
| u.lo 7E | coord, pname, 0 | glGetTexGendv / fv / iv (libGLcore checks the coord and pname: INVALID_ENUM, nothing sent) | word 1 the count, then floats | what GE_OPENGL_GET_TEX_GEN answers. IRIX 5.3's (ge.u sub_FFEF0060): its set-up block (the context's 0x7284), GL's defaults whatever glTexGen set: MODE EYE_LINEAR (count 1), OBJECT_PLANE and EYE_PLANE S (1, 0, 0, 0), T (0, 1, 0, 0), R and Q 0 (count 4). CONFIRMED by injection, 2026-12-03 ([glTexGen](#gltexgen-ulo-ab-ac)). IRIX 6.2's (the 6.2 CD's ge.u's sub_FFEED9E0: a block at ctx + 0x7460, 0x24 bytes a coordinate, CONFIRMED from its code): what glTexGen set, the mode as GL's enum, the object plane as given, the eye plane as the GEs keep it, GL's times \|det M\| (CONFIRMED by injection, probe tg62, 2026-12-08; the code that fills the block not found); its set-up's as 5.3's but EYE_LINEAR for all four. venice HLE answers by the release (`VF_TGGET`; live in vl8, within a float's last bit of the GEs': rule 9). Patch 918's ge.u reads the block 6.2's does (sub_FFEEDA20); with no recorded 918 OpenGL context to test, the HLE answers 5.3's there (not known) |
| u.hi E2 | i (0-5: libGLcore sends the index, not CLIP_PLANE0 + i) | glGetClipPlane | 4 floats from word 2, which libGLcore makes doubles | the plane in eye space as glClipPlane left it (`hgl_clipdef`), as the GEs answer: CONFIRMED by injection (probes gcp1, gcp2, both releases: a plane defined under a translate and a scale comes back as GL's eye-space plane); (0, 0, 0, 0) for one never defined |
| u.hi ED | 0xBABECAFE | glGetPolygonStipple | 32 words from word 2 (libGLcore copies 128 bytes) | the rows u.lo B3 last sent, as the GEs answer them (CONFIRMED by injection, probes gst1, gst2: 5.3's ge.u and 6.2's); a new context's all ones |
| u.hi 91 | 0xDEADBEEF × 2 | glGetHistogramEXT, tables under 0x7FF words (larger ones go by the kernel's DMA read, ioctl 10000: not made, 0s) | each GE's tables from word 1, which libGLcore sums | IRIX 6.2's: the tables as the GEs count them, in the first GE's block, the other seven 0 ([EXT_histogram and EXT_minmax](#ext_histogram-and-ext_minmax), probes hg1-hg6); 5.3's and IRIS GL's 0s up to the rmap count (GUESS values) |
| u.hi 93 | 0xDEADBEEF × 2 | glGetMinmaxEXT | from word 1, each GE's least and greatest R, G, B and A, of which libGLcore takes the least and the greatest: 16 words a GE, 0x40 bytes apart, in 5.3's libGLcore (the context's GE count at 0x6B98), 8 in 6.2's ge.u for an OpenGL context | IRIX 6.2's: the eight values kept, eight times; 5.3's and IRIS GL's 0s, as u.hi 91 |
| u.hi 72 | 1 | glFinish | nothing: the flag | the flag alone (GUESS) |

Every libGLcore function that waits for the GEs is one of these (a scan of its listing for calls of
`venice_wait_rdata` and the `venice_get` family), or glReadPixels
([below](#glreadpixels-uhi-87-86-ff)).

**libGLcore's table**, `__gl_adapters` (0x0DBF0B10): 871 entries of two words, which
`venice_get_offset` indexes by pname (0x0B00-0x0DE1, 0x3000-0x3005, 0x4000-0x4007, 0x8005-0x8039,
0x806B-0x80AC; any other pname GL_INVALID_ENUM). Word 0 is kind << 16 | type << 8 | count, word 1
the context's field or a function (CONFIRMED, code and the table dumped by IDA):
- kinds: 0 not a pname (616 entries), 1 the client's own state, answered from libGLcore's copy
  (100), **2 the GEs' (106: u.hi E7)**, 3 a function (49): `venice_get_current` for CURRENT_* and
  EDGE_FLAG, a readback (u.hi EE); the others (`venice_get_pixel`, `venice_get_evaluator`,
  `venice_get_crud`: the pixel maps' sizes, the evaluators' enables and grids, the vertex arrays'
  enables) copy libGLcore's own state into the page and send nothing;
- types: 3 float, 4 integer, 0x12 double (**answered low word first**: libGLcore swaps the halves),
  0x13 floats glGetIntegerv maps as GL maps colours and normals (the colours, CURRENT_NORMAL,
  ALPHA_TEST_REF).

**The GEs' 106 pnames** (5.3's table; the later releases' are below): the enables (POINT_SMOOTH ...
LIGHT0-7, CLIP_PLANE0-5, TEXTURE_GEN_S-Q, the SGIS multisample ones), POINT_SIZE, LINE_WIDTH,
LINE_STIPPLE_PATTERN / REPEAT, POLYGON_MODE (2), CULL_FACE_MODE, FRONT_FACE, the light model's
(AMBIENT 0x13 × 4), SHADE_MODEL, COLOR_MATERIAL_FACE / PARAMETER, the fog's (COLOR 0x13 × 4),
DEPTH_RANGE (2 doubles), DEPTH_WRITEMASK, DEPTH_CLEAR_VALUE (a double), DEPTH_FUNC,
ACCUM_CLEAR_VALUE, the stencil's eight, MATRIX_MODE, **VIEWPORT (4 floats)**, the stacks' depths,
the three matrices (16 floats), ATTRIB_STACK_DEPTH, the alpha test's (REF 0x13), DITHER, BLEND_SRC /
DST, LOGIC_OP_MODE, DRAW_BUFFER, READ_BUFFER, **SCISSOR_BOX (4 integers)**, INDEX_CLEAR_VALUE,
INDEX_WRITEMASK, COLOR_CLEAR_VALUE (0x13 × 4), COLOR_WRITEMASK (4), the five hints,
NAME_STACK_DEPTH, AUTO_NORMAL, BLEND_COLOR_EXT, BLEND_EQUATION_EXT, POLYGON_OFFSET_EXT / FACTOR /
BIAS, SAMPLE_MASK_VALUE / INVERT_SGIS. **HLE:** the matrices (the colour matrix) and the scissor box
in code, every other from `glget_tab` (12 bytes a pname: how, how many words, the field, a shift, a
mask, a constant): the state the HLE keeps, read back in GL's terms, READ_BUFFER glReadBuffer's mode
or GL's default ([u.lo F2](#ulo-f2-1-word-glreadbuffer)), on every release.

**6.2's and 6.5.22's pnames** (CONFIRMED 2026-12-23: 6.5.22's table in its ge.u, a byte of type and
count a pname at 0xFFEFFE50 and the fields' offsets at 0xFFF001C0, read by GE command 0x5B0's
routine at 0xFFEDB018). 6.5.22's GEs know 139, of which its libGLcore refuses three (0x8026, 0x802D,
0x8030); 6.2's answered to the same names but for GL 1.1's four. Beyond 5.3's:
- CONVOLUTION_2D and SEPARABLE_2D (0x8011, 0x8012), the post-convolution scales and biases
  (0x801C-0x8023), HISTOGRAM and MINMAX (0x8024, 0x802E), INTERLACE_SGIX (0x8094),
  SGI_color_matrix's matrix, its stack's depth ([u.lo 8B](#ulo-8b-1-word-glmatrixmode)) and its
  scales and biases (0x80B1-0x80BB);
- 6.5.22 alone: COLOR_LOGIC_OP (0x0BF2), POLYGON_OFFSET_UNITS, _POINT and _LINE (0x2A00-0x2A02).

Three answers that GL's name for them doesn't tell (CONFIRMED, the same way): INDEX_WRITEMASK is
glIndexMask's word as it came, and before one 0 in an RGB window, the window's bits in a
colour-index one; INDEX_CLEAR_VALUE is glClearIndex's value as an integer & 0xFFF, in an RGB window
too; ATTRIB_STACK_DEPTH is the pushes open, 0 at the start.

**What is kept as it came, and what is cut** (CONFIRMED by injection on 5.3, 6.2 and 6.5.22,
2027-01-01: probes er1 and er2). STENCIL_REF, STENCIL_VALUE_MASK, STENCIL_WRITEMASK,
STENCIL_CLEAR_VALUE and COLOR_WRITEMASK are the whole words, LIGHT_MODEL_AMBIENT has its alpha.
COLOR_CLEAR_VALUE is cut to 0 to 1 and LINE_STIPPLE_REPEAT to 255 at most. FOG_COLOR is cut to 0 to
1 on 6.2 and 6.5.22 and not on 5.3. glSampleMaskSGIS's value is cut so on 5.3 alone; the HLE doesn't
cut it on any (a difference kept).

**Checked** 2026-12-23 with the test program `omf st` on the R10000 Onyx (IRIX 6.5.22) and the
Crimson (6.2), each in both modes and without a window: every pname at its default, set in two ways,
and after a push and a pop of everything and of each group alone. The HLE's answers are SGI's
microcode's, every one. Probe gs1 keeps 6.5.22's.

**The current values' block** (`venice_get_current`'s offsets, CONFIRMED code; all floats): 0x00
CURRENT_COLOR (4), 0x10 CURRENT_INDEX, 0x14 CURRENT_NORMAL (3), 0x20 CURRENT_TEXTURE_COORDS (4),
0x30 CURRENT_RASTER_COLOR (4), 0x40 CURRENT_RASTER_INDEX, 0x44 CURRENT_RASTER_TEXTURE_COORDS (4),
0x54 CURRENT_RASTER_POSITION (4), 0x64 CURRENT_RASTER_POSITION_VALID, 0x68
CURRENT_RASTER_DISTANCE, 0x6C EDGE_FLAG.

**Checked** by injection: every readback above put into bt2's trace after its first glClear and
replayed through the HLE (getest -r, `GETEST_HLESEQ`): each answer framed as described, the
decoder in step after them; glGetError 0x500 and then 0 after two error records (0x500, 0x501);
VIEWPORT (0, 0, 798, 763) as floats and SCISSOR_BOX as integers; DEPTH_RANGE (0, 1) as doubles,
DEPTH_FUNC LESS, MODELVIEW the identity and PROJECTION bt2's frustum and view; light 0's DIFFUSE (1,
0, 0, 1), SPOT_CUTOFF 90 and POSITION (-1.06, -1.06, 2.5, 1) as bt2 set them; the front material's
DIFFUSE (0.8, 0.8, 0.8, 1); glGetTexGen's defaults; the stipple all ones; glFinish the flag.
Also against venice JIT's answers (`GETEST_MPGW`, the GEs' stores to the rdata
page): glGetTexGen after glTexGen had set S OBJECT_LINEAR, S's object plane (2, 0, 0, 1) and T's
eye plane (0, 3, 0, 0.5) answered the defaults above in both, and R's and Q's modes and planes
too (5.3's GEs; 6.2's answer the state as set, and so does the HLE there: probe tg62); glGet
TEXTURE_GEN_S 0, 1 after glEnable, 0 after glDisable, and READ_BUFFER as [u.lo
F2](#ulo-f2-1-word-glreadbuffer) says, in both. The HLE writes 0 for u.hi E7's count at word 1,
where the GEs write the count; libGLcore doesn't read it.

### glReadPixels: u.hi 87, 86, FF

**What the library sends** (CONFIRMED from the code of 5.3's `__glvenim_ReadPixels` and of 6.5.22's,
0x0D96D920 with `pix_setTypeFormat`, 0x0D96D0B0). The format and the type first, in libGLcore's
codes ([u.hi 8A's](#uhi-8a-the-float-path)): u.hi 7C {0x0D, the format} and {0x0E, the type},
6.5.22's with {0x0B, the transfer format} too, and u.hi A4, the channel (below). Then the rectangle,
**u.hi 87** {w, h, x, y, h - 1, w - 1} (x and y the window's), or **u.hi 86** {w, h, x, y, n, 0, h -
1, w - 1} through the GEs' float path (below), and u.hi FF {0}. The answer is h rows of ceil(w bits
/ 32) words, the bottom row first, each row from a word's bit 31; libGLcore waits for it
(`venice_wait_rdata`) and copies it (`bcopy`), or over 0x7FF words lets the kernel's DMA read it
(ioctl 10000). GL_BITMAP is type 0 and has an answer of no words.

5.3's and 6.2's libraries ask for GL_INT and GL_UNSIGNED_INT as GL_FLOAT and convert the floats
themselves (CONFIRMED from 5.3's code; on 6.2 gt3's depth reads). 6.5.22's sends both as they are,
so on the Onyxes a depth read as GL_UNSIGNED_INT has 12 bits.

The HLE answers at u.hi FF from the context's read (`hgl_rdmode`, `hx_read`;
[re-hle.md](../re-hle.md#reads-x-iris-gl-and-opengl)): glReadBuffer's buffer ([u.lo
F2](#ulo-f2-1-word-glreadbuffer)) at the window's origin, in every format and type
(gt3's before).

**u.hi A4 {0x3F0, n, ...}: the channel of a one-component read** (16 words; CONFIRMED 2026-12-22
from 6.5.22's code). The CP hands the words to the GEs' GE_HUSH_HUSH (0x408), whose 0x3F0 keeps n
(the context's 0x6D34) and writes the raster's read program with it (0xFFE94960: passthroughs 0x8040
and 0x8068 on, 0x807C on in a multisample layout). n is 0 for GL_ALPHA, 1 for GL_BLUE, 2 for
GL_GREEN, 3 for GL_RED, and 4 for every other format, whose program has no such word; else its
second word is ~(0xC0000000 | (0x20 | n) << 16 | the bank). The channel then comes in red's place
(INFERRED: the packer takes red's field for GL_GREEN and GL_BLUE too). venice JIT and the raster
models don't carry that word out, so a read of green or blue alone gives red there (OPEN). The HLE
takes the channel by the format and leaves u.hi A4 alone.

**u.hi 86 or u.hi 87** (5.3's libGLcore, CONFIRMED from its code): u.hi 86 when the context is in
RGB mode, its pixel flags (ctx + 0xB57C) have neither 0x300 nor 0x80, and either its transfer flags
(ctx + 0xB578 & 0x700) or the format's and type's (ctx + 0xB57C & 0x2A9C78: GL_RGB, GL_LUMINANCE,
GL_LUMINANCE_ALPHA, GL_ALPHA, GL_RED, GL_GREEN, GL_BLUE; GL_FLOAT, GL_INT, GL_SHORT, GL_BYTE) ask
for it; n is the channels the GEs fetch (ctx + 0xB51C: 4 for the luminance formats). 6.5.22's
(CONFIRMED from its code) asks for u.hi 86 in RGB mode, but not for the depth or the stencil, on the
same transfer flags, on ctx + 0x7B54 & 0x180, and for fewer formats and types (0x2A8030:
GL_LUMINANCE, GL_LUMINANCE_ALPHA; GL_BYTE, GL_SHORT, GL_INT, GL_FLOAT). IRIX 6.2's libGLcore (gt3)
does as 6.5.22's as far as seen: GL_RGB and GL_ALPHA bytes by u.hi 87, GL_LUMINANCE and GL_RED
floats, GL_LUMINANCE_ALPHA bytes and GL_RGBA floats by u.hi 86 (its code not read).

**The types** (CONFIRMED 2026-12-22 for 8 to 32 bits from 6.5.22's ge.u: its stages' stores into the
packer for every format and type, on made-up pixels, and its packer table, below). A channel c and
the integer of a depth's or the float path's value f, min(4095, floor(f x 4096)), have 12 bits:

| Type | A channel's or a depth's answer |
|---|---|
| GL_UNSIGNED_BYTE | c >> 4 |
| GL_UNSIGNED_SHORT | c << 4 \| c >> 8 |
| GL_UNSIGNED_INT (6.5.22) | c << 20 \| c << 8 \| c >> 4 |
| GL_BYTE, GL_SHORT, GL_INT (6.5.22) | the same of f x 0x3EFFFFFF, a half less one unit in the last place: 1.0 gives 127, 0x7FF7 and 0x7FF7FF7F |
| GL_FLOAT | f |

A stencil and a colour index are whole numbers, in the low bits of the type, or as a float for
GL_FLOAT. (`hx_c12`, `hx_fint`, `hx_comp`.)

**u.hi 87, the packer.** On the machines with an MPG ge.u reads the pixels back through its packer,
registers 0x20-0x31 (SGI's ide fitted them: [re-raster.md](../re-raster.md#the-readback-path)), and
sets it for each read (INFERRED from its settings for each of gt3's reads under venice JIT, recorded
with `getest -r` and `GETEST_MPGF`): the components in GL's order (Comp 1-4: GL_RGBA 1, 2, 3, 4,
GL_ABGR_EXT 4, 3, 2, 1, GL_ALPHA 4, GL_RED 1 ...), 8 bits with TruncPad 2 (a 12-bit field's top 8
bits) or 16 with TruncPad 3 (f << 4 | f >> 8), each row started and flushed (PackerStart, Flush),
Endian 0 and Datastream 2 (the word as it is). The Onyx's packer ([ip19.md](../ip19.md#the-packer))
takes its settings from a table by format and type, 0xFFEFDFD4 in 6.5.22's `fcg_ge.u`: a control
word and four lists of nibbles, copied to registers 0x35 and 0x2A-0x2D (0xFFEB1F88 on). It gives the
same bytes and shorts, and the ints above. GL_ALPHA's shorts and ints take their lowest nibble from
red's field instead of alpha's, where u.hi A4 has put alpha too (INFERRED: so nothing is lost). The
HLE packs every format so (`hx_read` RDK_GL, RDK_RGBA, RDK_ABGR); alpha is the alpha planes' 12 bits
([re-raster.md](../re-raster.md#destination-alpha)).

**GL_STENCIL_INDEX:** the depth band's 8 stencil bits (ge.u: Comp 1, TruncPad 2; venice JIT's CP
gives the GEs the stencil: [re-raster.md](../re-raster.md#depth-and-stencil-reads)). Read as bytes
on the Onyx they come out as (S & 15) x 16: the GEs' stage hands the packer S << 4, as for the MPG,
and the table's list for the stencil's bytes takes nibbles 1 and 0, where the colour index's list
takes 2 and 1 after the same shift. (CONFIRMED from the code, alike in every `fcg_ge.u` at hand, of
1994 to 2006; that it is SGI's slip is INFERRED.) The HLE answers S. As GL_SHORT or GL_INT ge.u cuts
a stencil to 7 bits, like GL_BYTE's; the HLE keeps all 8. 5.3's microcode answers GL_BYTE with an
error message.

**GL_COLOR_INDEX:** the index as stored, packed by the type as GL packs it: 8 bits for
GL_UNSIGNED_BYTE, 7 for GL_BYTE, the whole index for the wider types (ogl's colour-index cells read
unsigned shorts), as a float for GL_FLOAT. That is GL's packing. The GEs' is known
(IRIX 6.2's ge.u, CONFIRMED from its code: [re-gef.md](../re-gef.md); 6.5.22's alike, 0xFFEBB3A8):
the index cut to the clamp (`GE_COLORCLAMP`, u.hi 50), to 7 bits for GL_BYTE and 11 for GL_SHORT and
GL_INT, so the HLE's equals it while the visual's indexes are under the clamp, as an 8-bit visual's
are; a 12-bit visual's GL_SHORT and GL_INT reads would differ. venice JIT's colour-index reads
didn't return the pixels (gt5: ogl's cells at x = 256 and 320 had the CRCs of those at 0 and 64,
each index x & 0xFF): the CP's references carried x in field 0, which ge.u's stage cut. They carry
all ones there, and `pk_ref` cuts the pixel's index as the stage cut field 0
(offline: the references reach the packer as (0x0FF, y, x, 0xFFE); the packed answers not seen
live).

**GL_DEPTH_COMPONENT** floats (ge.u: Comp 5, 32 bits, its own conversion) the depth band's D,
signed, as ge.u makes GL's float of it: b + s D in single precision, each step rounded to nearest, s
= 0x2F804028 and b = 0x3F004018 (1 / (D1 - D0) and -D0 / (D1 - D0), D0 = 0x80001000 and D1 =
0x7F800000 the depths of glDepthRange's 0 and 1), nothing clamped (`RDK_DEPTHF`; CONFIRMED
2026-12-08 from 6.2's ge.u, the master's `sub_FFEB6C68`, and equal to venice JIT's floats in every
word offline: [re-raster.md](../re-raster.md#depth-and-stencil-reads). (D - D0) / (D1 - D0) worked
out in doubles is an ulp above it on a few words in 100. ogl's copydepth reads them: [u.hi
8A](#uhi-8a-the-float-path)). The integer types have that float's 12 bits (the table above).
DEPTH_SCALE and DEPTH_BIAS aren't the GEs': glPixelTransferf keeps them and sends neither, only
setting the context's flag 0x200 at ctx + 0xB578 while the pair isn't 1 and 0 (`sub_DB32560`,
CONFIRMED from its code), which makes 5.3's libGLcore choose u.hi 86 (above).

**u.hi 86, the float path** (`hx_read` RDK_FLOAT, 2026-12-04). Each 12-bit channel c becomes the
float c x 4097 / 2^24 exactly, alpha the alpha planes' 12 bits alike (INFERRED: ge.u's own floats
under venice JIT, 24,320 of them in gt3's float-path reads, every one; neither c / 4095 nor c x (1 /
4095) in single precision gives them, and the CP model's normalised conversion would give 0x3F400C03
where ge.u gives 0x3F400C00). Then glPixelTransfer's scale and bias (u.hi 8F, single precision:
GUESS at the GEs' order, exact at 1 and 0), MAP_COLOR's maps as the draw path's
([glPixelMap](#glpixelmap-and-map_color-ulo-b5-uhi-95): GUESS that the reads map alike), the
luminance L = R + G + B (GL's; GUESS at the GEs' order), each component clamped to [0, 1] (GL's
final conversion; a NaN 0), and out by the type. venice JIT's answers here aren't the pixels': its
GEs make the floats from the CP's references (OPEN:
[re-raster.md](../re-raster.md#depth-and-stencil-reads)).

**Checked** offline: gt3's 56 reads (3 of them X's), replayed through venice HLE on getest's made-up
frame buffer (`GETEST_FAKEFB`, pixels that name their place) and matched by `tools/re/hlereads.py`'s
rules, every one explained: GL_RGBA bytes (41, 22 of them one run), the depth as floats (3: 4 x 1,
32 x 32, 64 x 64), GL_STENCIL_INDEX bytes, GL_RGB, GL_ALPHA and GL_ABGR_EXT bytes, GL_RGBA shorts,
and by u.hi 86 GL_LUMINANCE and GL_RED floats, GL_LUMINANCE_ALPHA bytes and GL_RGBA floats.
regress.py keeps that summary approved (`tools/re/probes/reads_gt3.txt`). Probe zr1 reads depths
after a triangle of three depths in drawdepth's cell: under `getest -t` (no raster stage, so no
pixels read back) it checks the words both models write for those reads (2, the same); the values
are hlereads' to check. Not run live. Every format in every type (2026-12-22), as 6.5.22's library
sends them, on the same made-up pixels in ogl's context on the R10000 Onyx: hlereads.py explains all
84 of the HLE's answers. In 25 of them venice JIT's GEs answer with the pixel's value too, and in 20
on IRIX 6.2's microcode and 13 on 5.3's: the same in every word (probes rt1, rt2 and rt3:
[re-tests.md](../re-tests.md#injected-probes)). Live, without a window: ogl's reads on both Onyxes
under SGI's OpenGL Multipipe, none in a format that isn't modelled
([re-pipes.md](../re-pipes.md#opengl-multipipe)).

## glFog: u.lo A7, A8

| Tag | Words | Call |
|---|---|---|
| u.lo A7 / A8 | pname (0x0B61-0x0B66: INDEX, DENSITY, START, END, MODE, COLOR), 4 floats / ints | glFogf(v) / glFogi(v) (the scalar forms pad with zeros); glFogiv's colour as it is: 1 is full, not GL's 2^31 - 1 (CONFIRMED by injection on 5.3, 6.2 and 6.5.22, glGet's answer and the picture) |
| u.lo 98 / 99 {0x0B60} | | glEnable / glDisable(GL_FOG) |

From libGLcore's code (CONFIRMED words). The RE fogs each fragment by a table of 512 factors the GEs
make from these, GL's f of the eye distance (re-raster.md "Fog", FITTED 2026-12-01; OpenGL's
exponent GL's own, IRIS GL's 5.5 times it), which both raster models carry out on triangles, a
pixel's entry alone, and on lines and points too. The HLE (`hgl_glfogf`, `hgl_glfogi`, as for IRIS
GL's `fogvertex`: hle-irisgl.md "Fog: u.hi 54, u.hi 53 (fogvertex)"): a record with fog on (RGB)
carries gfx.inc's fog block (the mode, density, start, end, colour, the modelview's z row and the
projection's terms), and gl.frag moves the colour toward the fog's by f after texturing, the alpha
kept: GL's LINEAR (end - z) / (end - start), EXP e^(-density z) or EXP2 e^(-(density z)^2) at the
two entries of the GEs' table around the pixel's depth, f taken between them by the depth
(`fog_ent`: FITTED to SGI's images of newtoy's fog tests), GL's continuous f with no projection.
glGet answers FOG, FOG_DENSITY, START, END, MODE, COLOR and INDEX from what is kept
([Readbacks](#readbacks-not-in-bt2)); a mode that isn't GL's and a density below 0 are refused from
6.2 on ([Errors](#errors)). OPEN: what 5.3, which takes them, draws with one. Checked (2026-11-28,
GL's continuous f then): white quads spliced into bt2 at eye z 2.5, 5, 7.5 and 12 under blue fog
came out exactly as the equations give (LINEAR 2..10: R = G = 3839, 2559, 1280, 0; EXP2 0.2: 3189,
1506, 432, 13; the JIT unfogged then).

In colour-index mode (gt5's ci_fog) an OpenGL record with fog on carries the
fog block too, its word 7 FOG_INDEX (`hgl_glfogf` keeps it; IRIS GL's `fogvertex` is RGB's
alone), and gl.vert adds (1 - f) i_fog to each vertex's index, GL's I = i + (1 - f) i_fog, the
raster interpolating the result: both raster models fog RGB pixels alone (raster.c: `F->fog` only
for an RGB draw), so venice JIT's fogged indexes are the GEs' vertices' (INFERRED). f is GL's of
the signed eye distance -z_e, not |z|: ci_fog's triangle has vertices at eye z 0.9 and -0.9 under
an identity projection, and venice JIT ramps its indexes 23 -> 77 across it as the signed
distance gives (INFERRED: the GEs' own f, a table entry or GL's, not read). Checked: ci_fog's cut
equal to venice JIT's (1,682 indexes apart before), not live.

## glPolygonStipple: u.lo B3

`__glvenConvertPolygonStipple` (CONFIRMED, libGLcore's code) sends **u.lo B3 {0}, then the 32 rows**
untagged, as the context keeps them (row 0 the bottom): 33 words, which `cmd_table` takes
(`hlecmds.py`'s OVERRIDE: the senders' count, 1, takes only the tagged store). GL_POLYGON_STIPPLE
(0x0B42) turns it on and off. IRIX 6.2's ideas_ogl (recc1) draws its logo's shadow with a
checkerboard (0x55555555, 0xAAAAAAAA alternating), which the JIT draws as a halftone. The HLE
(`hgl_glstipple`, glcap) puts the rows into IRIS GL's pattern rows and its rule draws them, anchored
to the window as GL says: the GEs write the raster's 0x4182 / 0x4183 = -xorg & 31, -yorg & 31 for it
as for IRIS GL's (CONFIRMED by injection, 2026-12-01: hle-irisgl.md "u.hi 7A, 7B"). u.lo B4 (~9
words) isn't traced.

## glPolygonMode (u.lo 9D)

How a surface's edges and corners are clipped, culled, colored, smoothed and stippled is the same in
IRIS GL: [re-hle.md](../re-hle.md#polygon-modes). u.lo 9D's words are face (FRONT 0x404, BACK 0x405,
FRONT_AND_BACK 0x408) and mode (POINT 0x1B00, LINE 0x1B01, FILL 0x1B02). The GEs draw each triangle
by its face's mode (INFERRED by injection into backtrace's state, 2026-12-01: under FRONT LINE a
15-vertex GL_POLYGON's front-facing triangles came as lines, under BACK LINE the same triangles
filled; under POINT the vertices as points).

Which edges LINE draws (CONFIRMED by injection into backtrace's state, 2026-12-02, by the JIT's
pixels: GL_POLYGON with 3 to 15 vertices, GL_QUADS, GL_QUAD_STRIP; the raster stream has lines
for edges that draw nothing, so counting its lines misleads):

| Primitive | Edges drawn |
|---|---|
| GL_TRIANGLES, GL_TRIANGLE_STRIP, GL_TRIANGLE_FAN | every edge of every triangle |
| GL_QUADS, GL_QUAD_STRIP | each quad's boundary: the diagonal it is split along hidden (IRIS GL's quad strips under `polymode` too) |
| GL_POLYGON, 3 to 11 vertices | the boundary |
| GL_POLYGON, 12 vertices (ge.u's batch) | each fan triangle's first two edges, v0 to vi and vi to vi+1: every diagonal, and the boundary but the closing edge |
| GL_POLYGON, 13 or more | as 12, less a few more edges, which ones changing with what was drawn before (OPEN: the same 15-gon lost 0-2 in one test, 0-1, 0-11 and 14-0 in another) |

Under POINT GL_TRIANGLES, strips and fans draw every triangle's three vertices, GL_QUADS and
GL_QUAD_STRIP each quad's four once, and a GL_POLYGON of up to 6 its vertices once each. Of a longer
one the GEs draw some corners twice, which ones changing with what was drawn before (CONFIRMED by
injection into 5.3's, 6.2's and 6.5.22's GEs with a blending that counts, 2027-01-01); the HLE draws
each once.

The HLE (`hgl_glpmode`) draws OpenGL's surfaces by the front face's mode. Where the two faces' modes
differ (gt6's GLperf prim 33, 34, 36 and 37 had the back faces drawn by the front's mode, 46-78% of
their pixels wrong) a record's triangles go out twice (`pm_draw`, the back face's kind kept in
`rec_pmb` by `bgn`): by the front face's mode with the back faces culled, then by the back face's
with the front faces culled, on top of GL's own culling (glFrontFace's choice of front). The back
faces' pixels come after the front faces' (GUESS where they overlap: the GEs draw the triangles in
turn; GLperf's don't overlap). The edges that it hides (`emask`) are the table's; past 12 vertices
the GEs' few more aren't. Feedback mode follows the modes too
([re-pick.md](../re-pick.md#polygon-modes)). glGet(POLYGON_MODE) answers both faces.

**glEdgeFlag** (u.lo BE {flag & 0xFF}, sent before the vertex it flags; carried out, `hgl_eflag`):
cp.u writes it into the vertex's packet (slot 0x17) and the slot's shadow inside a glBegin, the
shadow alone outside (CONFIRMED from 6.2's cp.u). Under LINE the GEs hide only GL_TRIANGLES' edges:
the edge from vertex e to e + 1 of a triangle is drawn only when vertex e's flag is TRUE; a quad's,
a polygon's, a strip's and a fan's edges are drawn whatever the flags, and under POINT every vertex
(CONFIRMED by injection into both releases' GEs, 2026-12-07: probe ef1 in GLperf's prim state, IRIX
6.2, independent triangles flagged 111, 101, 010, 000 and 001, quads 1010, 0101 and 1110, polygons
10101 and 00001, the same at size 4 under POINT, and ef3 the same in bt2's state, 5.3). GL hides a
quad's and a polygon's flagged edges too; the GEs don't. The flag lasts as GL says (ef2): set
outside glBegin it holds through the glBegins after it, past glEnd, and on every GE (GL_TRIANGLES'
triangles go to the GEs in turn). glGet(EDGE_FLAG) answers it ([Readbacks](#readbacks-not-in-bt2)).
The HLE keeps the flag (`gls.enof`; a new context TRUE, GUESS: the CP's slot isn't the context's)
and, at each GL_TRIANGLES triangle, the three vertices' flags (`gls.efh`), which become the
triangle's hidden-edge mask (`emask`, as a quad's split edge). ef1's 1,281 pixels and ef3's 928
equal venice JIT's but for two on a polygon's edge in ef1 (a line's tie:
[Pixels](#pixels-the-vertex-grid-lines-points)) and the size-4 squares' coverage in the alpha planes
(65, a coverage entry apart, as pp1's); ef2's 582 equal.

POINT's corners are GL_POINTS' points: squares of int(size + 1/2) pixels a side (CONFIRMED by
injection: probes pp4 in GLperf's prim state, IRIX 6.2, and pp6 in bt2's, 5.3). Under POINT_SMOOTH
they are smooth points, max(size, 1) + 1 pixels across, 1 more under the NICEST hint, with their
coverage in the alpha planes: probes pp1 (sizes 0.5 to 10) and py1 on 6.2, pp5 on 5.3. So GLperf,
which leaves POINT_SMOOTH on before its prim 33, draws 7-pixel squares there for a size of 6. Every
pixel of pp1 is venice JIT's in the HLE, but for 14 of 1,513 a coverage entry apart.

## glHint (u.lo BF)

The words are the target, 0x0C50 to 0x0C54 for PERSPECTIVE_CORRECTION, POINT_, LINE_ and
POLYGON_SMOOTH and FOG, and the mode, 0x1100 DONT_CARE, 0x1101 FASTEST, 0x1102 NICEST. The GEs keep
all five (6.5.22's `sub_FFEDF5D8`, context + 0x743C on), and two change what is drawn:

- LINE_ and POINT_SMOOTH_HINT choose the filter of smooth lines and points, NICEST the smoother
  ([re-raster.md](../re-raster.md#antialiasing)).
- In a window with samples POINT_SMOOTH_HINT makes multisampled points
  [round](../re-raster.md#round-points) under NICEST and square under any other mode, whether
  POINT_SMOOTH is on or off: it sets the word that IRIS GL's `msshape` does. Polygon mode POINT's
  corners follow. CONFIRMED 2027-01-01 from the code of 5.3, 6.2 and 6.5.22 and by injection into
  6.5.22's.

POLYGON_SMOOTH_HINT changes nothing. The HLE (`hgl_glhint`) does the same.

## glLogicOp (u.lo A1) and glLineStipple (u.lo 9E)

Carried out (re-raster.md "Logic ops", "Line stipple"). glLogicOp's opcode (GL_CLEAR 0x1500 ..
GL_SET 0x150F) is the GEs' 4-bit code; in RGBA the op is drawn only under
glBlendEquationEXT(GL_LOGIC_OP 0x0BF1) with BLEND on (EXT_blend_logic_op: ge.u, injected into
backtrace's state, writes the logic program then and only then; glEnable(LOGIC_OP) and GL 1.1's
COLOR_LOGIC_OP change nothing there), in colour index under LOGIC_OP's enable (GUESS: GL 1.0's
rule). While the equation is LOGIC_OP the op takes blending's place: no blending (`frag_blend`), so
GL_COPY is a plain write (gt6's GLperf frag 54: glBlendEquationEXT(GL_LOGIC_OP),
glLogicOp(GL_COPY)). Its pixels are the JIT's. glGet(LOGIC_OP_MODE) answers the op.
glLineStipple(factor, pattern), the factor 255 at most (CONFIRMED by injection for glGet; INFERRED
for what is drawn: the stipple's register has 8 bits for it), with LINE_STIPPLE on: the count starts
at 0 at each glBegin and, for GL_LINES, at each segment, as GL says. A pixel takes the count plus
its steps along the segment's major axis from the first pixel drawn, so a wide line's column
(x-major) or row (y-major) is one bit and its dashes' ends are cut straight across (CONFIRMED by
SGI's image of newtoy's fat_tex_stip_line, width 20; re-raster.md "Line stipple"; gl.vert `ls_d`;
probe ws1). A strip's count goes on from segment to segment by the pixels each draws along its major
axis between its snapped ends (`ls_seg`), on the grid with its 3/2048 margin ([The
grid](#pixels-the-vertex-grid-lines-points)). Checked by injection into ws1's state (gt6 172:144:
stippled strips whose middle vertex lies 0.00140 to 0.00178 pixel below a line through pixel
centres, 20 a sweep): x-major, the GEs' boundary is 3/2048 exactly and venice HLE equal on every
strip; y-major, the GEs' boundary moves from strip to strip, by 0.00004 or more about 3/2048 (at
window y 100.5 they took 0.00146 below down and 0.00148 up, and 0.0015 up at x 223.5 but down at x
76.5; at 60.5 0.00146 down; GUESS: their y-major count comes from arithmetic that rounds there), and
venice HLE differs on those strips (72 or 92 pixels each, the second segment's dashes a pixel
along).

### The logic op (OpenGL 1.1, IRIX 6.5.22)

What becomes of a fragment (plain; blended; a logic op, or GL_MIN / GL_MAX: 1, 2, 3 in ge.u's
[0x3388], the op in [0x339C]) isn't worked out from the state when something is drawn. Each call
that bears on it changes it there and then, so the order of the calls counts (CONFIRMED 2026-12-23:
the routines read in 6.5.22's ge.u, and 42 changes, each followed by a triangle, drawn through SGI's
microcode: `omf st`, and probe lo1):

| Call | What it makes of the fragments |
|---|---|
| glEnable(GL_COLOR_LOGIC_OP), if it was off | the logic op (0xFFEA43B0); under GL_COPY plain if they were a logic op's (or MIN's or MAX's), else as they were |
| glDisable(GL_COLOR_LOGIC_OP), if it was on | as under GL_COPY; then blending's, with GL_BLEND on |
| glEnable(GL_BLEND), if it was off | blending's (0xFFEDDC98), but not with GL_COLOR_LOGIC_OP on. By the equation: under GL_LOGIC_OP (EXT_blend_logic_op) glLogicOp's op, under GL_COPY plain |
| glDisable(GL_BLEND), if it was on | plain (0xFFEDDE80): **a logic op goes too**, though GL_COLOR_LOGIC_OP stays on |
| glEnable, glDisable(GL_LOGIC_OP) | in a colour-index window as GL_COLOR_LOGIC_OP's; nothing in an RGB one |
| glLogicOp | kept. It counts at once only in a colour-index window under GL_LOGIC_OP, and in an RGB one with GL_BLEND on under the equation GL_LOGIC_OP. **Under GL_COLOR_LOGIC_OP the new op waits** until that is disabled and enabled again |
| glBlendFunc | counts with GL_BLEND on, GL_COLOR_LOGIC_OP off and the equation ADD, SUBTRACT or REVERSE_SUBTRACT |
| glBlendEquationEXT, if it changes | with GL_BLEND on in an RGB window blending's, **whether GL_COLOR_LOGIC_OP is on or not** |
| glPopAttrib | the values first, then GL_BLEND, GL_LOGIC_OP and GL_COLOR_LOGIC_OP in this order, each as its glEnable or glDisable, changed or not |

The three in bold aren't OpenGL's rule but SGI's (GL has GL_COLOR_LOGIC_OP win over blending, with
the op as it is when something is drawn). The HLE does as the GEs do (`frag_lop`, `frag_none`,
`frag_blend`, `gc_blend`, `gc_lop`, `gc_clop`).

## glRect (u.lo F9, FA)

Carried out (`hgl_glrectf`, `hgl_glrecti`). glRectf, glRectd and their v forms
send u.lo F9 {x1, y1, x2, y2} as floats (libGLcore converts the doubles); glRecti, glRects and
theirs u.lo FA with the integers. GL's rectangle is the polygon (x1, y1), (x2, y1), (x2, y2),
(x1, y2) at z 0 (GL 1.0 2.9), and the GEs draw it as that GL_POLYGON sent with glVertex2f: the
JIT's frames of the two are the same in every plane (CONFIRMED by injection into bt2's state,
2026-12-02: both forms; the corners either way round, so that the winding turns and glCullFace
culls it; lit by a near positional light under smooth shading; under glPolygonMode LINE and POINT).
The HLE draws that polygon, glBegin(GL_POLYGON) to glEnd, with the current colour, normal and
texture coordinate.

- **Under GL_FLAT with lighting** the JIT draws a rectangle in the current colour, unlit, where
  the same GL_POLYGON from glBegin is lit ([Flat shading under
  lighting](#flat-shading-under-lighting)). The CP sends a rectangle as GE 0x168 vertex packets
  (slots 16-27: x, y, z, w, the normal, word 23 = 1, the colour), then x and y alone for the next
  corners (masks 16 and 17), then GE 0x158; the shade model reaches the GEs as GE 0xD8. Whether
  the hardware's GEs skip the lighting there too is OPEN; the HLE lights it, as GL says.
- **Who calls it:** 15 programs on the 6.2 disks (the mouse, keyboard and monitor panels, sgihelp,
  insight, movieplayer, SceneViewer, ivview, perfly_ogl ...); no trace has it.

## glPushAttrib and glPopAttrib (u.lo 9F, A0)

Carried out (`hgl_glpusha`, `hgl_glpopa`), checked against SGI's microcode, and group by group
(below). glPushAttrib(mask) sends u.lo 9F {mask}, glPopAttrib u.lo A0 {0}. GL's attributes are kept
in two places:
- **libGLcore keeps part** (`__glvenim_PushAttrib` -> `ge_opengl_push_attrib`, sub_DB17594, through
  its own glGet): the current colour, index, normal, texture coordinate and edge flag; the
  evaluators' grids and enables; the pixel modes (maps, scales and biases, ZOOM_X / Y,
  READ_BUFFER); the texture parameters, environment and enables; LIST_BASE. Its stack is 16 deep:
  past that GL_STACK_OVERFLOW and no u.lo 9F; a pop with none pushed GL_STACK_UNDERFLOW (0x504)
  and no u.lo A0. On a pop it sends its part again as ordinary commands (sub_DB1802C), then
  u.lo A0.
- **The GEs keep the rest** (ge.u, 5.3): GE_OPENGL_PUSH_ATTRIB (0x59C: sub_FFEF6940 ->
  sub_FFEF6A28) tests every group, CURRENT 0x1, POINT 0x2, LINE 0x4, POLYGON 0x8,
  POLYGON_STIPPLE 0x10, PIXEL_MODE 0x20, LIGHTING 0x40, FOG 0x80, DEPTH_BUFFER 0x100, ACCUM
  0x200, STENCIL_BUFFER 0x400, VIEWPORT 0x800, TRANSFORM 0x1000, COLOR_BUFFER 0x4000, HINT 0x8000,
  EVAL 0x10000, TEXTURE 0x40000, SCISSOR 0x80000 and MULTISAMPLE 0x20000000, each with its enables
  when ENABLE (0x2000) is in the mask too, into a frame of 0x1F4 words; GE_OPENGL_POP_ATTRIB
  (0x5A0: sub_FFEF7718) puts them back. The GEs' CURRENT is the raster position's block (ctx +
  0x57B8: its window x and y, z, w, distance, valid flag, colour or index and texture
  coordinates). Their stack is at ctx + 0x7350 {top, 16 deep, depth, base, free, limit 0x2000};
  its base [ctx + 0x6A24] only the kernel sets, after libGLcore's ioctl 10028 {3, 0, 0x8000, 0} at
  a context's first push; their errors are 0x503 (overflow) and 0x505 (out of memory).
- **The HLE** keeps a copy of the bank's state at each push (16 deep, as libGLcore's stack), and a
  pop puts back the fields of the groups pushed (`attr_tab`: each group's fields as the GEs keep
  them every one that glGet can ask for) and remakes what is made from them (blending, the logic op,
  the alpha test, the scissor, the draw buffers, culling, smooth lines, COLOR_MATERIAL's tracking).
  libGLcore's part needs nothing: it comes again as commands. The polygon offset's factor, bias and
  enable are among the fields (6.2's GEs keep them, probe gpo3: [Polygon
  offset](#polygon-offset-uhi-2b-irix-62)), and a pop first draws what is open, in the state before
  it (`rec_flush`).
- **Checked against the JIT** (the probes pa1 and pa1q, [re-tests.md](../re-tests.md) "Injected
  probes"). bt2 never pushes, so in its state the GEs' stack base is 0 and an injected push alone
  writes over the GEs' low memory: after such pops the model drew a glRect as one triangle, kept the
  polygon mode and left blending odd (2026-12-02), and venice JIT draws 29 of pa1's 291,885 pixels.
  The kernel's paging commands first (p.hi 09 x10 and p.hi 20 {0, 3, 10}, as gt2's kernel sent them:
  [re-ge.md](../re-ge.md) "The trap and the windows") put the stack in a window. Then a push of
  everything, blending, culling, LINE polygons, the scissor, a small viewport, flat shading and a
  colour mask changed, and a pop: venice JIT draws exactly what the control draws with nothing
  pushed, in bt2's state and in GLQuake's (6.2's ge.u), and so does the HLE. Not checked: a stack
  more than one deep in what it draws, libGLcore's own part (it comes again as commands).
- **Group by group** (CONFIRMED 2026-12-23, `omf st` on 6.5.22 and on 6.2: each group pushed alone,
  everything changed, a pop, every pname read; the HLE puts the same ones back). Besides what GL
  lists: PIXEL_MODE has the convolution, histogram, minmax and interlace switches and all sixteen
  scales and biases of 0x801C-0x8023 and 0x80B4-0x80BB; ENABLE has them too, but not INTERLACE_SGIX,
  and DITHER, AUTO_NORMAL and the multisample switches; COLOR_BUFFER has the clear index and
  glIndexMask's word; MULTISAMPLE the sample mask, which GL_ALL_ATTRIB_BITS doesn't bring back.
- **The order of 6.5.22's pop** (CONFIRMED from its ge.u, 0xFFEE0770) is ACCUM, COLOR_BUFFER,
  CURRENT, DEPTH, EVAL, FOG, HINT, LIGHTING, LINE, PIXEL_MODE, POINT, POLYGON, POLYGON_STIPPLE,
  SCISSOR, STENCIL, TEXTURE, TRANSFORM, MULTISAMPLE and ENABLE last. A group's switches go with it
  only when ENABLE wasn't pushed too. It shows in two places: the logic op's and blending's switches
  come after their values ([The logic op](#the-logic-op-opengl-11-irix-6522)), and a polygon mode
  put back takes GL_POLYGON_OFFSET_LINE's and _POINT's switches as they were before the pop.
- **What lights after a pop** of LIGHTING or ENABLE isn't all GL's (CONFIRMED by injection on 5.3,
  6.2 and 6.5.22, probes pa2 and pa3). The GEs put the materials back as glMaterial set them,
  without the colour that COLOR_MATERIAL had left there, and then run glEnable's and glDisable's
  routines for COLOR_MATERIAL and the lights. So what COLOR_MATERIAL followed until the pop takes
  the current colour as it was last kept: at glPushAttrib, glColorMaterial, glDisable and
  glRasterPos, not at glEnable, glMaterial, glLight or a vertex. The [near lights' ambient
  products](#the-ambient-of-a-near-light) are made again. With COLOR_MATERIAL on before and after
  the pop and another face or mode in between, 5.3's GEs go on with the one in between, until the
  next glColorMaterial or glEnable of COLOR_MATERIAL, though glGet answers the one put back; 6.2's
  and 6.5.22's light with the one put back. The HLE (`hgl_glpopa`, `col_keep`, `gls.lmcf`) does as
  the release's (`VF_CMAD`; GUESS: 918's as 5.3's), checked 2027-01-01 against venice JIT's lit
  colours, fed back, in 145 cases each on 5.3 and 6.2.
- **Who calls them:** 8 programs on the 6.2 disks (the keyboard, monitor and mouse panels,
  moviemaker, movieplayer, perfly_ogl, presenter, webspace), none on 5.3's; no trace.

## glRasterPos and glBitmap

tex_cube's "Loading textures..." (rec6, rec7 and rec9, from 0918's libGLcore): in its 132 x 132
window, `glRasterPos2i(-53, 38)` under `glScale(1/66, 1/66, 1)` in PROJECTION, then 19 `glBitmap`
calls, white, into the back buffer.
- **u.lo F3-F8** (2, 3 or 4 floats / integers: F3 / F4 2, F5 / F6 3, F7 / F8 4): glRasterPos. The
  GEs send the position through their vertex code (GE_OPENGL_RASTER_POS 0x568, ge.u's 0xFFEF49A0,
  calls the context's vertex routine). The HLE (`rasterpos`): (x, y, z, w), z 0 and w 1 when not
  given, through the matrices and the viewport. The raster colour (RGB mode) or index (colour-index
  mode, the nearest, a half up: 17.5 becomes 18; the window's largest at most, and one below 0 cut
  to the window's bits: CONFIRMED by injection on 6.2 and 6.5.22, 2027-01-01) and the raster texture
  coordinate are the current ones at the call, the other mode's kept as it was (CONFIRMED by
  injection 2026-12-07, glGet's answers: probes gcu1, gcu2), unlit under lighting too, where GL has
  the lit colour (CONFIRMED by injection 2027-01-01: 5.3, 6.2 and 6.5.22, with and without
  COLOR_MATERIAL and two-sided lighting). OPEN: 5.3's GEs add 1 to the index, not 1/2, so that glGet
  answers 4 for 3, and 0 for the largest; whether they draw with that isn't known, and the HLE does
  as 6.2's.
- **When it is valid** (CONFIRMED by injection 2026-12-31: probe rq1, and 300 values of z at or near
  w): where w + x and w - x have one sign, and so for y and z: within -w .. w, and for a w below 0
  between w and -w, where GL has it invalid. An invalid one keeps the former x and y, and bitmaps
  then draw nothing and don't move it.
- **Its place P** (CONFIRMED by injection: gcu3 and rq1): the middle of the vertex grid's cell,
  floor(16 v + 3/128) / 16 + 1/32 ([Pixels](#pixels-the-vertex-grid-lines-points)), kept to 1/1024
  pixel. A glBitmap's move is added to it, and each sum rounded to 1/1024. glGet and feedback's u.lo
  BC answer P less 1/32: the cell's corner while nothing has moved it; feedback's w is 1 always,
  glGet's the clip w. A later glViewport leaves P where it is (IRIS GL's character position goes
  with the viewport). A new context begins at P = 1/32, glGet's 0. The HLE does the same
  (`rasterpos`, `ras_vtx`, `vgrid`, `rp_move`).
- **glBitmap** (libGLcore `__glvenRenderBitmap`, CONFIRMED from its code): **u.lo B0** {0}; then the
  bitmap in tiles of up to 32 x 28 (`sub_DB39C74`), each **u.lo AE**, 32 words: width, height, the
  tile's lower left from the raster position as floats (-xorig + 32 i, -yorig + 28 j), then 28 rows,
  bottom first, a row's bytes in one word MSB first (bit 31 the leftmost pixel), 0 past the height;
  then **u.lo B1** {xmove, ymove}. `__glvenim_Bitmap` sends **u.lo AF** instead when the context's
  flag at +0x178 bit 2 is clear: 38 words, the tile with six more words after the offsets (three context
  words, a raster setup word 0x2461111, 0x1B, 0), then the rows, taken through the CP's swap modes,
  some two words a row (GLperf's in gt5: [re-cp.md](../re-cp.md#ulo-afs-two-word-rows-glbitmap)).
- **Where the GEs put a bitmap** (CONFIRMED by injection 2026-12-31: one value at a time swept
  across a pixel's border, x and y; probe rq3): its lower left at **floor(P + offset)**, the sum
  rounded to 1/1024. So a position on a whole pixel, or up to 3/2048 below one, gives that pixel
  (tex_cube's is 12.9999984, 1/66 in float32 being a little large, and its "L", xorig -1, lands at
  14), while an offset or a move takes the bitmap to the next pixel from 1/32 below it on: it
  matters for the letters of a font whose widths aren't whole pixels.
- **Past the window's right edge** (CONFIRMED 2026-12-22 from 6.5.22's ge.u, 0xFFE81D14 to
  0xFFE81D68, in the routine that ends a glBitmap; other releases not looked at): once a move has
  taken the raster position's x past the edge ([0x3284]) the GEs set a flag (0x3310, bit 16), and
  every bitmap and move after it is skipped until the next glRasterPos, those too that would come
  back into the window. So venice JIT; the HLE draws them, as GL has it. OpenGL Multipipe shows the
  difference, whose render servers' windows end where their displays do: three columns of a string
  across the edge ([re-pipes.md](../re-pipes.md#opengl-multipipe)).
- **The HLE** (gfx/hlegl.asm `hgl_bitmap`, `hgl_bmend`, `hgl_bitmapaf`): each tile drawn as IRIS GL's
  characters are (`glyph_draw`: a glyph Edge record through the screen mask, into the draw buffers),
  in the raster colour; B1 moves the position unless it is invalid. AF's rows are first made into
  AE's as the CP takes them (`bm_swap`, the swap modes as cp.asm's `cswap`; with [3][0a] bit 21,
  two words shifted by [3][00] bits 20:16), then drawn the same way (`bm_draw`).
- **Textured** (2026-12-05, probe bt1 and gt6's misc 42, venice JIT's raster words): the GEs send a
  bitmap as a glyph in the raster colour with Z the raster position's depth and texture planes
  S = s' 2^12, T = t' 2^12, W = 2^12, no steps, (s', t', r', q') the texture coordinate current at
  glRasterPos through the texture matrix: a glTexCoord between glRasterPos and glBitmap changes
  nothing, as in GL, and q' isn't taken (glTexCoord4f(0.5, 0.5, 0, 2) sent S 0x800, W 0x1000). The
  raster reads a texel coordinate as S / W / 4 ([re-raster.md](../re-raster.md#texture-registers)),
  and the GEs don't scale s' by the texture's size as they scale a vertex's, so a bitmap takes
  level 0's texel (s' / 4, t' / 4) (INFERRED: ge.u's planes, the raster model's reading): texel
  (0, 0) for coordinates in [0, 4), where GL takes (64 s, 64 t) of a 64 x 64 texture. GLperf's
  BitmapTest sends no glTexCoord, so all its bitmaps are texel (0, 0)'s red under GL_DECAL.
  The HLE: under texturing, fog, blending, a logic op, a colour mask, or the depth, stencil or
  alpha test, a bitmap is a point record (`glyph_frag` with eax 1: unlit, `rec_glyph` 2), a point
  at each 1 bit's pixel centre in the raster colour or index, at the raster position's z / w
  (`gls.rpz`, which glRasterPos now sets too), at texel (s' / 4, t' / 4) with q 1 (r' / 4 a 3D
  texture's slice: GUESS, R not probed), through the context's texture, fragment and fog blocks;
  otherwise the flat glyph as before. Fog and the tests on a bitmap aren't probed: the raster
  models apply them to any glyph ([re-raster.md](../re-raster.md#edge-primitives-fragments)), and
  the GEs send the depth.
- **Checked:** rec9's, rec7's and rec6's text frames the JIT's in every plane, and the five
  experiments' (validation logs empty). AF: probe bm1's three tiles, GL's image exactly in both
  ([re-tests.md](../re-tests.md#injected-probes)). Textured: probe bt1's ten bitmaps (texture
  coordinates 0.125 to 129, a texture matrix, q 2; 2,560 pixels) the JIT's exactly; gt6's misc 42
  9,455 visible pixels to 0.

## glDrawPixels and glPixelZoom (u.hi 8B, 8A, 84)

u.hi 8B is carried out (`hgl_lrect`'s OpenGL branch; the format from u.hi 7C, `hgl_pixmode`), and
so is u.hi 8A ([below](#uhi-8a-the-float-path)). What follows is from libGLcore's code and from
injections into bt2's state, and the RealityEngine tests in gt3 and GLperf in gt6 agree; bt2 itself
draws no image. Callers: fadeflip, insight, sgihelp and tex_cube on 5.3's disks; on 6.2's 11
(annotator, dmconvert, fadeflip, insight, moviemaker, movieplayer, nsmovieplayer, sgihelp, tex_cube,
videoin, webspace); glPixelZoom 2 and 8.

- **The sequence** (`__glvenim_DrawPixels`, CONFIRMED from its code): u.hi 7C {0x0B, the format},
  {0x0D, 0} and {0x0C, the type} (`sub_DB346CC(format, type, 1)`; it sends u.hi A4 only for
  glReadPixels); u.hi F6 {0x201 under GL_UNPACK_SWAP_BYTES, else 0} (`cp_unpacker_params`,
  `sub_DB31F94`, which glPixelStore calls too); then u.hi 8B or 8A, its header and the image. The
  formats in
  u.hi 7C: GL_ABGR_EXT 0, GL_RGBA 2, GL_RGB 3, GL_LUMINANCE 4, GL_LUMINANCE_ALPHA 5,
  GL_COLOR_INDEX 7, GL_STENCIL_INDEX 8; the type GL_UNSIGNED_BYTE 2 (glReadPixels sends 0x0D and
  0x0E instead: [Readbacks](#readbacks-not-in-bt2)).
- **8B or 8A** (5.3's `sub_DB35CBC`, CONFIRMED from its code): u.hi 8B carries GL_RGBA and
  GL_ABGR_EXT in unsigned bytes or shorts in an RGBA window with the zoom 1, 1, no pixel transfer
  (libGLcore's transfer flags clear) and none of the operations the context's enable flags at
  +0x6BB8 mark (& 0x19, & 2, & 0xE0), and colour and stencil indexes of every type in either mode
  (float indexes made integers first). Everything else is u.hi 8A, GL_RGB and the luminance formats
  included: [its words](#uhi-8a-the-float-path). IRIX 6.2's `__glvenim_DrawPixels`
  (0x0DB0B888-0x0DB0B994, CONFIRMED from its code) tests gc + 0x76DC, whose bits glEnable sets
  (`__glvenim_Enable`, 0x0DAEA1E8 on): 1 texturing (TEXTURE_1D, 2D, 0x8095), 2 DEPTH_TEST, 8 FOG,
  0x10 ALPHA_TEST, 0x20 CONVOLUTION_2D_EXT, 0x40 SEPARABLE_2D_EXT, 0x80 HISTOGRAM_EXT, 0x100
  MINMAX_EXT, 0x200 MULTISAMPLE_SGIS (on a multisampled visual). In an RGBA window a colour image
  goes as u.hi 8A under one component (the transfer flags' 0x200), & 0x219, & 2, the pixel
  transfer's flags (+0x178 & 0x700), the transfer flags' 0x3A8000 (not followed) or & 0x1E0, and as
  u.hi 8B otherwise, zoomed or not. 5.3's 0x19, 2 and 0xE0 are the same bits but those 6.2 added
  (INFERRED). So blending, logic ops, the stencil test and colour masks leave an image u.hi 8B, and
  texturing, the alpha and depth tests, fog and multisampling make it u.hi 8A: [Fragment
  operations](#gldrawpixels-fragment-operations).
- **u.hi 02, for a convolution** (INFERRED 2027-01-01 from the code; no trace has one): with
  CONVOLUTION_2D_EXT or SEPARABLE_2D_EXT on and the transfer flags' 0x10 set (not followed), 6.2's
  libGLcore begins the image with u.hi 02 (8 words; 0x0DB0B9C4), not with u.hi 8A. The GEs' command
  for it (0x6BC: 6.2's ge.u 0xFFEAC828, 6.5.22's 0xFFEAC908) answers through the host interface with
  the CP's u.hi 03 (0x023 on RE2), whose program converts the pixels that follow. venice HLE knows
  neither and reports them.
- **u.hi 8B's words** (libGLcore's, X's PutImage's layout:
  [hle-x.md](hle-x.md#uhi-8b-16--n-words-putimage)):

| Word | Meaning |
|---|---|
| 0, 1 | w, h |
| 2, 3 | 0, 0 (the GEs take the raster position) |
| 4 | the components (ctx + 0x118) |
| 5 | 1 for GL_STENCIL_INDEX (the format at ctx + 0x114 = 8), else 0 (5.3's libGLcore; IRIX 6.2's sends 0 for gt3's stencil image) |
| 6 | 0 (IRIS GL's `lrectwrite` sends 1, X's PutImage 0) |
| 7 | 0x0F000000 \| ctx + 0x154: bits 23:16 the bits before the first pixel (X's: the data address & 3, x 8); 0x0F00FFFF in every image of gt3 (IRIX 6.2) |
| 8, 9 | the bits a pixel |
| 10 | the unpacker's order word (cp.u puts it in the CP's register 0x61) |
| 11 | ctx + 0x150 (0 in the cases above) |
| 12 | the image's words |
| 13, 14 | h - 1, w - 1 |
| 15 | a row's bits past its w pixels: the pad to GL_UNPACK_ALIGNMENT |
| 16.. | the rows, the bottom first (GL's order) |

| Format and type (libGLcore's table at 0xDB10500) | Bits a pixel | Order word |
|---|---|---|
| GL_ABGR_EXT, unsigned bytes | 32 | 0x02466666 (X's 32-bit word) |
| GL_RGBA, unsigned bytes | 32 | 0x64206666 (R in bits 31:24, as the bytes are in memory) |
| GL_ABGR_EXT / GL_RGBA, unsigned shorts | 64 | 0x048C0000 / 0xC8400000 |
| GL_LUMINANCE_ALPHA, unsigned shorts (6.2's libGLcore sends it by u.hi 8B: gt3's drawushort) | 32 | 0x40000000 |
| an index: GL_BITMAP, 8, 16 and 32-bit types | 1, 8, 16, 32 | 0x3332, 0x3331, 0x13330, 0x53330 |

The whole of 5.3's table: entries of (bits, bits, order word, a second word); 9 formats by four
types, unsigned bytes, shorts, unsigned shorts and ints (in IDA, 2026-12-03). The second word
isn't in u.hi 8B. The order words:

| Format | Unsigned bytes | Shorts | Unsigned shorts | Ints |
|---|---|---|---|---|
| ABGR | 0x02466666 | 0x159D0000 | 0x048C0000 | 0x028A1111 (bits 0x4040) |
| BGR (bits 0x18, 0x30) | 0x00243666 | 0x01594000 | 0x00484000 | 0x00023311 (bits 0x4020) |
| RGBA | 0x64206666 | 0xD9510000 | 0xC8400000 | 0xEC641111 |
| RGB | 0x04203666 | 0x09513000 | 0x08403000 | 0xEC641111 (bits 0x2040) |
| LUMINANCE | 0x00004666 | 0x11114000 | 0x00004000 | 0x55554000 |
| LUMINANCE_ALPHA | 0x02226666 | 0x51110000 | 0x40000000 | 0xD5550000 |
| one component | 0x00006333 | 0x00010333 | 0x00000333 | 0x00050333 |
| colour and stencil indexes | 0x3331 | 0x13330 | 0x13330 | 0x53330 |

6.2's IP17REC library has its own table (file offset 0x3A2D4; unsigned bytes, unsigned shorts and
32 bits): ABGR 0x02466666 and 0x048C0000, RGBA 0x64206666 and 0xC8400000, RGB 0x64204666 (bits
0x18) and 0x08404000 (0x30), LUMINANCE 0x00004666, 0x00004000 and 0x05554000, LUMINANCE_ALPHA
0x20006666, 0x40000000 and 0x85550000 (bits 0x20), the indexes 0x3331, 0x13330 and 0x53330, with
groups of 0x6333, 0x0333 and 0x50000333 (one component), 0x4336, 0x4330 and 0x54330, 0x4363, 0x4303
and 0x54303, and 0x4633 and 0x4033. Its BGR entries are zeros. 5.3's LUMINANCE_ALPHA bytes,
0x02226666, have L and A the other way round from 6.2's 0x20006666. How the CP reads these words
is in [re-cp.md](../re-cp.md) "The unpacker".

- **Where** (the JIT, CONFIRMED by injection into bt2's state, 2026-12-02: 8 x 4 images, each row
  and column its own colour, at 18 raster positions with fractions from 0 to 2045/2048 in x and y):
  the image's lower left is the raster position's **floor(P + 1/2)**, x and y alike, P the middle of
  its cell ([above](#glrasterpos-and-glbitmap)): it goes up at a fraction of 1/2 - 3/2048 and stays
  at 1/2 - 3.06/2048, but after a glBitmap's move goes up from 1/2 - 1/32 on (CONFIRMED the same way
  2026-12-31, u.hi 8A and 89 alike: probes rq2, rq3). Nothing is drawn while the raster position is
  invalid. Words 2, 3 and 6 don't matter: images with x, y = 20, 20 or word 6 = 1 drew at the raster
  position all the same.
- **Indexes in an RGBA window are black** in the JIT: GL's default maps (I_TO_R .. I_TO_A, one
  entry, 0) send every index to 0; the HLE's float path doesn't take indexes, so it carries out
  only the colour maps ([glPixelMap](#glpixelmap-and-map_color-ulo-b5-uhi-95)). In a colour-index
  window they are drawn as indexes ([below](#colour-index-images)); an RGBA image never comes there
  (libGLcore's error).
- **The JIT's unpacker** (`tools/re/repipe/cp.c`, `gfx/cp.asm`) reads register 0x61's order word and
  takes word 15's pad after each row ([re-cp.md](../re-cp.md) "The unpacker"; INFERRED from these
  tables): R, G, B and A are the unpacker's slots 0-3, slot j from 4 x nibble 4 + j bits after the
  pixel's first, by the code in nibble j (6 a byte, 0 16 bits, 3 none, 4 one ...). So every entry
  above comes out as GL defines it: GL_RGBA bytes and unsigned shorts (ogl's drawushort and pixelmap
  in gt3: 0/4095 off), GL_LUMINANCE_ALPHA (L, L, L, A), GL_LUMINANCE (L, L, L, 1), 6.2's GL_RGB (R,
  G, B, 1), GL_RED (R, 0, 0, 1) ..., and rows that aren't whole words (GL_UNPACK_ALIGNMENT below 4).
  GL_UNPACK_SWAP_BYTES (u.hi F6 0x201) reverses each data word's four bytes whatever the type, as
  SGI's ide gives the swap mode ([re-cp.md](../re-cp.md) "The unpacker"): GL's result for 32-bit
  components, but drawushort's swapped unsigned shorts come out with R and G exchanged and B showing
  the alpha, and bytes a word's the other way round (INFERRED: the hardware's too).
- **The HLE** (`hgl_lrect`'s `.ogl`): the four index entries as indexes (black in an RGBA window),
  every other order word as the CP reads it (`img_row`'s format 2: each slot >> 4, as the JIT draws
  it), rows of w pixels then word 15's bits, word 7's skip first (INFERRED: libGLcore's), and under
  GL_UNPACK_SWAP_BYTES each data word's bytes reversed first, as the CP does.
  GL_STENCIL_INDEX (told apart by u.hi 7C 0x0B = 8, IRIX 6.2's word 5 being 0) [goes into the
  stencil](#stencil-images-uhi-8b-after-uhi-7c-0x0b-8). Checked against the JIT under VVL
  (2026-12-02, before the JIT's unpacker read the order word): GL_ABGR_EXT at the 18 positions (no
  pixel 16 or more apart) and at fractions either side of 1/2 - 3/2048, and an invalid position;
  GL_RGBA (GL's colours; the JIT's were reversed then) and indexes in an RGBA window at alignments
  1, 2, 4 and 8 (black in both; the JIT's rows were sheared then where they weren't whole words).
  The other formats by the probes dp1 and dp2 (2026-12-03, [re-tests.md](../re-tests.md) "Injected
  probes"; 5.3's state and 6.2's): GL_RGBA's and GL_ABGR_EXT's unsigned shorts, a skip of 16 and a
  64-bit row pad among them; and in dp2 GL_LUMINANCE_ALPHA's unsigned shorts and bytes, GL_RGB's
  bytes and unsigned shorts, GL_LUMINANCE's bytes, GL_RED, GL_GREEN, GL_BLUE and swapped GL_RGBA
  bytes and unsigned shorts: the HLE the JIT's pixel for pixel, and both 0/4095 from GL's colours
  but for the swap's.
- <a id="stencil-images-uhi-8b-after-uhi-7c-0x0b-8"></a>**Stencil images** (u.hi 8B after u.hi 7C
  0x0B 8; gt3's drawstencil): the GEs set the raster up to write the stencil and
  nothing else: 0x8005 gets GL's layout with bits 15 and 12 and the FIFO word's high half
  (0x0D28D34D in gt3's window, 0x434D else; bits 15 and 12 alone before a read of the depth and
  stencil words), 0x8000 no colour buffer, the colour mask 0x800E = the write mask << 12 and 0x800F
  = 0 (glStencilMask's mask: CONFIRMED by injection, probe ds1: 5 -> 0x00005000), the indexes in the
  Load Data words' field 0 ([re-raster.md](../re-raster.md#stencil-images)). Both raster models
  write field 0's low 8 bits into the stencil through that mask (an Image record of kind 3,
  `IMAGE_STENCIL`). The HLE draws the same records from the image's own words (ir_fmt 1, the index)
  with GL's state: glStencilMask's mask, the scissor and the window's clip ID, whatever the draw
  buffer (GL's rule: only the ownership and scissor tests and the write mask apply). Checked by
  gt3's drawstencil cut (both models GL's values, its quads through the stencil test) and probe ds1
  (unsigned bytes under a mask of 5, unsigned shorts' low 8 bits), not live.
- <a id="colour-index-images"></a>**Colour-index images** (u.hi 8B in a colour-index window; gt5's
  ci_drawpixels): indexes come as u.hi 8B under any pixel transfer (above), INDEX_SHIFT and
  INDEX_OFFSET as u.hi 7C {0, shift} and {6, offset} (glPixelTransfer), the I_TO_I map as u.lo B5
  {0, offset, size} and u.hi 95 ([glPixelMap](#glpixelmap-and-map_color-ulo-b5-uhi-95)), whose words
  for I_TO_I and S_TO_S are round(v) << 4 (`sub_DB33D88`, CONFIRMED from its code: v + 1/2 truncated
  above 0, v - 1/2 at or below). The GEs keep the shift at ctx + 0x57B0 and an OpenGL context's
  offset << 4 at ctx + 0x57E4 (GE command 0x2B4, `sub_FFEAA3D0`; in an IRIS GL context 6 is
  PM_OFFSET, ctx + 0x57E0) and run the indexes in 12.4 fixed point through two stages (ge.u's
  builder `sub_FFEB0BC8` -> `sub_FFEB4F88`, `sub_FFEB9E68`; CONFIRMED from its code): under a shift
  or an offset, (v & 0xFFF0) >> -shift (`sub_FFEB44F8`, which a shift of 0 takes too) or << shift
  (`sub_FFEB4588`), plus the offset << 4, 16 pixels a step; then under MAP_COLOR the I_TO_I map's
  word at (v >> 4) & (size - 1) (`sub_FFEB9610` -> `sub_FFEB9178`), ge.u's static table's 0s while
  the maps are the defaults. The index written is (v >> 4) & 0xFFF, the fraction dropped and the
  rest wrapped (an offset of -8 makes index 0 4088, a map entry of -1 4095), the shift and offset
  before the map, GL's order (INFERRED: venice JIT, SGI's ge.u, draws probe ix1's 16 images so). The
  HLE does the same (`it_index`, ir_fmt 7). Checked: ci_drawpixels' cut and probe ix1, every index
  venice JIT's. Not carried out: IRIS GL's PM_SHIFT (ge.u's `lrectwrite` stages take it too), the
  stencil's shift, offset and S_TO_S, and I_TO_R .. I_TO_A for indexes drawn in RGBA mode (black,
  the default maps).
- <a id="gldrawpixels-fragment-operations"></a>**Fragment operations**
  ([re-raster.md](../re-raster.md#images-fragment-operations)). What the GEs send (CONFIRMED by
  injection into gt3 and qt3): an image's `XY_Image` spans under the stencil registers and the
  triangles' 0x8044 program, which the raster takes as the stencil test, blending, the logic op and
  the colour mask and nothing else (INFERRED: GL's results); and under the GEs' own ALPHA_TEST,
  DEPTH_TEST, FOG or TEXTURE_1D / 2D flags (u.lo 98; ge.u's 59C, 5B0, 5B8, 5E8 / 5EC) one-pixel
  points through the whole fragment stage instead, at the raster position's depth, with texture
  planes under a bound texture. IRIX 5.3's start an unzoomed colour image's points at floor(P), as a
  bitmap's, not at floor(P + 1/2); 6.2's and 6.5.22's don't, nor 5.3's a zoomed or a depth image's
  (CONFIRMED by injection 2026-12-31, positions 1/16 pixel apart: probe rq4 has two; patch 918's
  INFERRED to be as 6.2's). libGLcore never sends TEXTURE_1D / 2D through u.lo 98 (6.2's glEnable
  takes them to `__glvenim_TextureEnableDisable`, past its u.lo 98 store at 0x0DAEA4A4: CONFIRMED
  from its code; the [table](#glenable--gldisable-ulo-98--99-1-word)), so with a texture bound and
  enabled an image goes as u.hi 8A (bit 1 above) and the GEs draw it as spans, untextured (GLQuake's
  in qt3: probe dp2). The HLE (`ir_frag`, `ir_pchk`, `ir_points`): each Image record of an OpenGL or
  IRIS GL image or copy carries the context's stencil test (its ops, zpass when it passes),
  blending, logic op and colour mask (gfx.inc `DRAW_IMAGE` [11], [12], [18], [22..26]; the source
  alpha the pixel's own, a reference's 1.0: GUESS), and an OpenGL image under the alpha test (not
  ALWAYS), the depth test, fog or the GEs' texture flags (`gls.gtex`, which glEnable's u.lo 98
  {0x0DE0 / 0x0DE1} alone sets) is a point at each screen pixel it fills instead (one pixel,
  `rec_glyph` 2, as `af_dpts`' depth points): the pixel's colour, each 12-bit field / 4095 (GUESS:
  the GEs' conversion not read), the raster position's depth, unlit, at its texture coordinate
  through the texture matrix under a bound texture (`rp_texc`), so every test, fog, blending and
  mask applies as to a point. Not a stencil image (GL's rule). Checked offline by probes im1 and
  im2, 16 cases each in 6.2's and 5.3's states (blend functions and equations, XOR, colour masks,
  the stencil test and the stencil an image writes, the alpha and depth tests, fog, the depth an
  image writes, copies under blending and the stencil test): every slot within 25 / 4095 of GL's
  result in venice JIT and venice HLE alike, the HLE the JIT's but for 128 pixels under 16 / 4095
  apart and 72 depths (the half-slot quads' planes, up to 51 units).
- **glPixelZoom** sends u.hi 84 {x, y} (IRIS GL's `rectzoom` too: [hle-irisgl.md "u.hi
  84"](hle-irisgl.md#uhi-84-rectzoom)); the HLE keeps it in the bank (`hgl_rectzoom`), with what
  every image and copy reads of it worked out there once (`zoom_set`: whether it is 1, and x and y
  in double). libGLcore keeps ZOOM_X / Y itself and sends them again after glPopAttrib. IRIX 6.2's
  libGLcore sends u.hi 8B zoomed too (gt6's GLperf pix 53-60; the 5.3 code above sends a zoom other
  than 1 as u.hi 8A).
- <a id="the-zooms-rule"></a>**The zoom's rule** is GL's, the same for u.hi 8B, u.hi 8A and a copy
  (u.hi 89) (`zm_draw`; CONFIRMED by injection 2026-12-31: 1,550 random images and copies on 6.2, 1
  to 64 pixels wide, zooms from -4 to 4, every column and row; u.hi 8A on 5.3 by probe rq3): with s
  = P + 1/2 and b(i) = floor(s + z i), pixel i of a row, and row i from the bottom, fills b(i) ..
  b(i + 1) - 1, or b(i + 1) .. b(i) - 1 under a negative zoom, and nothing where the two are equal.
  So a negative zoom mirrors an image (a copy keeps its order:
  [glCopyPixels](#uhi-89-glcopypixels)), 0.5 keeps every other pixel, and a zoom of 0 or NaN draws
  nothing. When w is a multiple of 16 the GEs step a pixel past each row, but the span ends before
  it (its last column isn't filled: [re-raster.md](../re-raster.md#images-xy_image--load-data)), so
  it never shows.
- **Where s is a whole number** the GEs round their own way (the same measurement: 77 of 100 images
  3 to 5 pixels wide differ from GL's rule there): the columns of a positive zoom are those of an s
  just below it, begun one further right, a negative zoom's end one short. P's fraction would have
  to be exactly 1/2, which only fractional moves of glBitmap can add up to; the HLE keeps GL's rule.
- **EXT_histogram and EXT_minmax** (IRIX 6.2, the sinks, the tables: [EXT_histogram and
  EXT_minmax](#ext_histogram-and-ext_minmax)): with HISTOGRAM_EXT or MINMAX_EXT on (glEnable 0x8024,
  0x802E) and its sink, an RGBA image goes no further than the operation (GL's rule; `pix_sink`):
  venice JIT draws none of gt6's GLperf pix 69 and 71. venice JIT's frames for pix 68 and 70 (no
  sink) are the GEs' float path reading u.hi 8B's packed words (INFERRED: [EXT_histogram and
  EXT_minmax](#ext_histogram-and-ext_minmax)).

### u.hi 8A: the float path

Carried out (`hgl_lrectf`, `af_row`; a zoomed one `zm_draw`). The CP hands the GEs each component as
a float and the GEs do the arithmetic per component, so this is the path for every image u.hi 8B
doesn't carry (above): GL_RGB, the luminance and one-channel formats, every type but unsigned bytes
and shorts, and any image under glPixelZoom, glPixelTransfer or a fragment operation, when the GEs
know of it ([below](#the-ges-path-and-texturing-alone)). Its words (`__glvenim_DrawPixels`,
CONFIRMED from its code; the CP's registers: [hle-irisgl.md "u.hi
8A"](hle-irisgl.md#uhi-8a-the-float-path)):

| Word | Meaning |
|---|---|
| 0, 1 | w, h |
| 2, 3 | 0, 0 (IRIS GL's `lrectwrite`: x, y in the window) |
| 4 | the components the CP hands on a pixel: 4, or 1 under ctx + 0x17C's 0x200 |
| 5 | the type, libGLcore's codes: 1 BYTE, 2 UNSIGNED_BYTE, 5 SHORT, 6 UNSIGNED_SHORT, 7 INT, 8 UNSIGNED_INT, 9 FLOAT (0 BITMAP, 3 / 4 12-bit fields) |
| 6 | the fragment flags' 0x20 (ctx + 0x6BB8) |
| 7 | the CP's flip: 1 for GL_ABGR_EXT, else 0 |
| 8 | ((the components - 1) << 28 & 0x30000000) \| ctx + 0x158 \| ctx + 0x154: bits 23:16 the bits before the first pixel |
| 9-14 | the unpacker's words, libGLcore's table at 0xDB10840 by format and type |
| 15 | the image's words |
| 16, 17 | h - 1, w - 1 |
| 18 | a row's bits past its w pixels (GL_UNPACK_ALIGNMENT's and ROW_LENGTH's) |
| 19.. | the rows, the bottom one first |

- **Before it**: u.hi 7C {0x0B, the format}, {0x0D, 0}, {0x0C, the type} and u.hi F6, as for u.hi
  8B (no u.hi A4: `sub_DB346CC` sends that for glReadPixels alone). The formats, libGLcore's codes:
  0 ABGR_EXT, 1 BGR_EXT, 2 RGBA, 3 RGB, 4 LUMINANCE, 5 LUMINANCE_ALPHA, 6 ALPHA, 7 COLOR_INDEX, 8
  STENCIL_INDEX, 9 DEPTH_COMPONENT, 10 RED, 11 GREEN, 12 BLUE. An image over 0x4000 words, or one
  with the fragment flags' 0x20, goes by the kernel's DMA (ioctl 0x2711), the same words.
- **u.hi 8F {key, value}: glPixelTransfer** (`__glvenim_PixelTransferf`, CONFIRMED from its
  code). Keys 1-8 RED_SCALE, RED_BIAS, GREEN_SCALE, GREEN_BIAS, BLUE_SCALE, BLUE_BIAS, ALPHA_SCALE,
  ALPHA_BIAS, the value a float; key 0 MAP_COLOR (1.0 on, 0.0 off) and MAP_STENCIL (3.0 on, 4.0
  off). Each call then sends u.hi 8F {its pname (0x0D10 ..), the value made an integer}.
  INDEX_SHIFT and INDEX_OFFSET go as u.hi 7C {0, n} and {6, n}, the post-convolution scales and
  biases (0x801C .. 0x8023) as u.hi 8E {pname, 0, 0, 0, 0, the value} (6.2 and 6.5.22: u.hi 21 {pname,
  the value, 0, 0, 0}, and the colour matrix's, 0x80B4 .. 0x80BB, as u.hi 8F {pname, the value}:
  CONFIRMED 2026-12-23; the HLE keeps both for glGet and applies neither); DEPTH_SCALE and DEPTH_BIAS
  send nothing. `cmd_table` takes u.hi 8F to the next tag: IRIS GL's sender has a branch inside
  its run.
- **u.hi F6 {mode}: GL_UNPACK_SWAP_BYTES** (`sub_DB31F94`, from glPixelStore and before each
  glDrawPixels): 0x201 under GL_UNPACK_SWAP_BYTES, else 0 (CONFIRMED from its code), whatever the
  type. The CP reverses each data word's four bytes for it (SGI's ide, CONFIRMED:
  [re-cp.md](../re-cp.md) "The unpacker"), and so does the HLE: GL's result for 32-bit components;
  unsigned and signed shorts each take its neighbour's value, byte-swapped, and bytes a word's the
  other way round (INFERRED: the hardware's).
- **A component's value**, in three steps:
  1. The CP's conversion (`tools/re/repipe/cp.c`, fitted to the ide's conversion tests): an
     unsigned field x / (2^n - 1), a signed one x / (2^(n-1) - 1), each cut to 24 fraction bits
     (one less when exact); a float as it is, denormals 0.
  2. The GEs' scale and bias (ge.u `sub_FFEC50B8`, which the pipeline builder `sub_FFEBBF70` calls
     at 0xFFEBC840; CONFIRMED from its code). Each channel's scale is the type's times the
     transfer's, its bias the type's offset times the transfer's scale plus the transfer's bias
     (fmul.ss, then fadd.ss). The type's factors (ge.u's table at 0xFFF16E00) make signed fields
     GL's (2c + 1) / (2^n - 1): bytes 254/255 and 1/255, shorts 65534/65535 and 1/65535, ints 1
     and 2^-32; every other type 1 and 0. The transfer's values are at ctx + 0x14F0 .. 0x150C,
     the channels' at ctx + 0x14D0 .. 0x14EC.
  3. 12 bits: min(4095, floor(v x 4096)), 0 below (CONFIRMED for every type and transfer below).
- **Which component each channel takes**: the format's bits (1 << the format's code) choose it in
  ge.u. RED, GREEN, BLUE and ALPHA give their channel the component; RGB and LUMINANCE give R, G and
  B, RGBA and LUMINANCE_ALPHA all four. A channel the format lacks takes the plain transfer scale
  and bias on 0 (R, G, B) or 1 (A), GL's rule. ABGR_EXT and BGR_EXT have no bit there: libGLcore's
  table sends them as RGBA and RGB (BGR's int and float [3][05] excepted: 0x20202020 against RGB's
  0x00202020). For ABGR_EXT it sets the CP's flip, word 7, which turns each pixel's components round
  (CONFIRMED 2026-12-31 from 6.2's and 6.5.22's code, 0x0DB0BA3C and 0x0D96EAD4, and by injection:
  bytes and shorts, every pixel venice JIT's and the HLE's).
- **Where and the zoom** (the JIT, CONFIRMED by injection into bt2's state, 2026-12-03): an unzoomed
  image's lower left is the raster position's floor(P + 1/2), as u.hi 8B's, and a zoomed one goes by
  [the zoom's rule](#the-zooms-rule). 5.3's GEs send a zoomed one as a rectangle a pixel (Edge
  primitives), 6.2's as Image records.
- **MAP_COLOR**: each channel through its map, R_TO_R .. A_TO_A, after the scale
  and bias ([glPixelMap](#glpixelmap-and-map_color-ulo-b5-uhi-95), below).
- **GL_RGB floats' fourth field** (2026-12-04): libGLcore sends GL_RGB floats with [3][05] =
  0x00202020 and four fields a pixel, three words a pixel (gt3's drawfloat: word 15 0x300 for 16 x
  16); the CP takes a 0-bit field as no bits (INFERRED: taken as 8 bits, each pixel would take four
  words and the image run into the next command's), its value by its order word, 0x5433: 1.0
  ([re-cp.md](../re-cp.md#the-float-paths-fields)). ge.u doesn't take a fourth component for GL_RGB
  (its alpha is 1: "Which component each channel takes", above), so the value draws nothing either
  way.
- **Depth images** (GL_DEPTH_COMPONENT, format 9). The GEs draw one as edge-function spans, one a
  pixel, each with its depth (register 0x21, code 0x18) and a colour in the colour planes made from
  the raster colour, under the context's raster state (ge.u's stream under venice JIT, gt3's
  drawdepth: 4095 in every plane, white, the current colour glPopAttrib leaves). That colour is GL's
  only for channels of 0 and 1 (INFERRED 2026-12-08 from 6.2's ge.u, the master's, and venice JIT's
  replays of vl9's trace with the copydepth's glColor changed: the [depth images'
  colour](#depth-images-colour), below). Both raster models draw them through the fragment stage
  ([re-raster.md](../re-raster.md#edge-primitives-fragments)), so drawdepth's depth-tested quad
  shows the image as GL draws it. Its depths are the default range's near + d (far - near) to within
  2^7 of 2^32 (d = 0.5 exactly z_ndc 0's depth; the GEs' rounding not fitted). The HLE (`af_dpts`)
  draws each pixel as a point (one pixel, in clip coordinates: `rec_glyph` 2) at each screen pixel
  it fills, placed and zoomed as a colour image's pixels, at z_ndc = 2 d - 1 through the context's
  depth range, as its depth reads map back ([glReadPixels](#glreadpixels-uhi-87-86-ff); GL's rule
  takes d as the window z, without the range: the GEs' rule under another range is OPEN). d is the
  component through the type's scale and offset, clamped to [0, 1]; DEPTH_SCALE and DEPTH_BIAS,
  which libGLcore never sends, count as 1 and 0. The point is in ge.u's colour from the raster
  colour (`dpt_colour`: [below](#depth-images-colour)), unlit, at the raster position's texture
  coordinate through the texture matrix (texgen not taken: GL's rule, the GEs' not seen), so the
  context's tests, texture, fog (by each pixel's depth, the RE's table fog), blending, logic op and
  masks apply to it as to any point. glCopyPixels(GL_DEPTH) is a read and a depth image in libGLcore
  (gt3's copydepth). **Checked** offline: drawdepth and copydepth, venice HLE = venice JIT in colour
  (drawdepth's raster colour white, which the GEs' arithmetic keeps; copydepth's copy showing
  nowhere in gt3), the depths within 2^8 (344 and 272 pixels differ that much: single precision).
  Not in a colour-index window (hgl_lrectf draws nothing there). **Live** (vl7, 2026-12-08,
  [re-hle.md](../re-hle.md#results-live)) copydepth's cell lost its depth-tested quad. Around the
  read libGLcore saves the colour matrix with glGet(GL_COLOR_MATRIX_SGI), u.hi E7 {0x80B1}, and
  loads it under matrix mode 4 (u.lo 8B {4}, then u.lo 6B): the identity before the read, the saved
  matrix after it, then mode 2 again (mode 4 the colour matrix: CONFIRMED, [u.lo
  8B](#ulo-8b-1-word-glmatrixmode)). Live (ogl's copydepth, vl8 and vl9, 2026-12-08) both modes copy
  the triangle's depths, 0.882 to 0.107 left to right in its bottom row, 0.0125 less each row up and
  1.0 outside it, and the copy is nearer than the quad in a sliver of 272 pixels, which takes the
  depth image's colour (next).
- <a id="depth-images-colour"></a>**The depth images' colour** (INFERRED 2026-12-08: the code below,
  from 6.2's ge.u, the master's, `build/ip17/shad/ge_master.lst`, run by venice JIT; the GEF's wrap
  CONFIRMED from SGI's vectors). The raster position's code (0xFFE812F8) copies the vertex's colour,
  which the vertex code keeps as 4095 c (what code 0x14 takes for a vertex: the triangle before it
  sends 1228.5 for 0.3), to ctx + 0x5940 .. 0x594C. For a depth image (`sub_FFEB7888`, 0xFFEB7B88,
  under ctx + 0x57E8) the span routine's colour pointers, ctx + 0x1430 .. 0x143C, are those four
  words with a step of 0 (ctx + 0x1444), and `sub_FFEB7F88` multiplies each by ctx + 0x1488
  (`fmul.ss f8, f18, f19` at 0xFFEB81B4) as it does an image's components: 1.0 (0xFFEFD320) when the
  flags word [0x3310] has bit 0 set (colour-index mode: GE_COLORMODE, the master's `sub_FFEA4BA8`,
  sets it for u.hi 37 {0} and clears it for {1} in either API, CONFIRMED from its code;
  `sub_FFEE40F0` sets it from a configuration's word too;
  [hle-irisgl.md](hle-irisgl.md#a-new-programs-context)), else 4096.0 (0xFFEFD328), the scale for
  components in [0, 1]. So in RGB mode the point's colour start values are 4095 c x 4096 (0.3:
  5,031,936.0; alpha 4095 x 4096), stored with code 0x14, 13 integer bits and 10 fraction bits at
  47:25, which wraps (SGI's `conv.in` / `conv.out`: 4096 gives 0x800000000000, 8192 and 16384 give
  0, [re-gef.md](../re-gef.md#the-conversion-codes)): each channel arrives as 4095 c (as the vertex
  code rounds it) x 4096 modulo 8192, about 389,120 c, 0 as 0, 1 as 4096, 0.3 and 0.7 as 2048 (0.5),
  0.25 as 7168. The models read a flat primitive's 13 integer bits unsigned, 4096 to 8191 as 4095
  (raster.c `flat_colour`), so 1 and 0.25 draw white; a smooth plane's they read signed (`plane12`).
  venice JIT's replays of vl9's trace (`getest -c`, the copydepth's u.lo 72 words changed) sent
  floor(4095 c x 4096 x 1024 + 1/2) modulo 2^23, 4095 c the float32 product, for every value tried
  (129, from 0.01 to 0.999, in each channel), and the glGets, the read and the colour matrix's loads
  before the image changed nothing (each left out in turn). The hardware's GEs run the same code on
  the same state, so the RE draws a depth image so too (INFERRED; no image of the hardware's). How
  the hardware's raster reads a flat start value of 4096 to 8191 is not known. **venice HLE** draws
  ge.u's colour (Ty, 2026-12-08: "Match ge.u"; GL's would differ wherever a channel lies strictly
  between 0 and 1; `dpt_colour` in `gfx/hlegl.asm`): floor(4095 c x 4096 + 1/2048) modulo 8192 a
  channel, alpha too, 4096 to 8191 as 4095, the models' reading, with c clamped to [0, 1] as its
  vertices' colours are (a channel below 0, which the GEs wrap, draws 0:
  [hle-irisgl.md](hle-irisgl.md#the-colour-commands)). **Checked** offline: vl9's trace cut at shot
  4 through venice HLE, copydepth's cell venice JIT's in every pixel (the sliver 191 grey, 155
  before) and nothing else changed at any of the nine shots; the same cell with copydepth's
  glColor3f set to four other colours, venice HLE's equal to venice JIT's each time (the validation
  layer's logs empty); probe dc1 (eight depth images in eight raster colours, two blended by their
  alpha: [re-tests.md](../re-tests.md#injected-probes)), every colour word venice JIT's. **Live** in
  vl10 (2026-12-08, venice HLE, on Ty's word, "Approve, run live": vl9's script,
  [re-hle.md](../re-hle.md#results-live)): copydepth's sliver 191 grey, its cell venice JIT's live
  cell (vl9's) in every pixel and its CRC vl9's, e2aa181a.
- **Fragment operations** as u.hi 8B's ([above](#gldrawpixels-fragment-operations)).
- **Not carried out, logged once**: the indexes and stencil (formats 7, 8), BITMAP and the 12-bit
  fields. An image over `HLE_WMAX` words (2^20) draws 0 past them.
- **Checked** against the JIT under VVL, 8 x 4 images spliced into bt2's state at seven places
  each (fractions 0 to 3/4), every pixel the JIT's, its place and its value:
  - zoomed RGBA bytes at 2, 1.5, 1.3, 0.5, -0.5 x -0.3, x -1, -1.5 and -2, y -1.5, -2.5 and -3.7,
    and 16 x 2 at 2;
  - zoomed RGBA in every type: bytes, shorts, ints (signed and unsigned) and floats;
  - under glPixelTransfer: scales 0.5, -1 and 2, biases 0.25, -0.125, 0.5 and -2 (the clamps
    too), with and without libGLcore's {pname, integer} follow-ups;
  - clipped at the window's four edges, zoomed either way;
  - under GL_UNPACK_SWAP_BYTES (2026-12-03): RGBA bytes, unsigned shorts, unsigned ints and
    floats zoomed at 2, the shorts' and ints' bytes all different, each word's bytes reversed in
    both (bytes (A, B, G), shorts (G, R, A) each byte-swapped, ints and floats GL's).
- **Where the JIT drew wrong colours** (2026-12-03, the places agreeing): under glPixelTransfer
  every channel the scaled alpha, and GL_RGB's components moved. Both were the models' faults,
  fixed 2026-12-04: the GEF's colour codes 0x1C-0x1F each write one field, not 1-4 copies from bit
  0 ([re-gef.md](../re-gef.md) "Colours"), and the CP's 0-bit field (above). gt3's drawfloat (GL_RGB
  floats under RED_SCALE 0.5 and GREEN_BIAS 0.25, unzoomed and zoomed 1.5 x 2) and pixelmap are
  the HLE's in venice JIT, pixel for pixel. The injections' unzoomed images without a transfer,
  which the JIT drew as the CP's floats read as packed pixels (green near 0x3F0 from the floats'
  exponents; bt2's state on 2026-12-03, gt3's at 172:3, 13, 15 and 19 on 2026-12-05), are what ge.u
  itself does with them, not a model's fault ([next](#the-ges-path-and-texturing-alone)). Still
  OPEN: GL_LUMINANCE bytes injected into bt2's state drew four luminances to a pixel and half the
  rows. 5.3's ge.u takes them down the float path (its format test, next) and converts them right,
  so the injection's unpacker words are the likely cause (libGLcore 5.3's table entry at 0xDB10840 +
  format x 0x90 + type x 24 isn't in the disassembly this was read from).
- <a id="the-ges-path-and-texturing-alone"></a>**Which path the GEs take, and texturing alone**
  (2026-12-05; INFERRED, every step from SGI's code, the results measured in venice JIT). The CP
  sends u.hi 8A's components as floats whatever the GEs will do with them: GE_LRECTWRITE (0x288)
  {the GE's number, w, h, x, y} to every GE, then 8 pixels to a 32-word GE_PIXELS packet, each
  packet to the next GE and a row's last packet short (cp.u 0x4139; the row loop at 0x4863 sends
  at PBCONTINUE: [re-cp.md](../re-cp.md)). ge.u picks its path at GE_LRECTWRITE (5.3's
  `sub_FFEB76E8`) from its own state:
  - **The float path** (ctx + 0x14A4 = 1, 5.3's `sub_FFEB70A0`; ctx + 0x1474, 6.2's
    `sub_FFEB7F50`) under the depth format, glPixelZoom or a transfer (5.3's ctx + 0x5690 & 0xF,
    GE_RECTZOOM setting 0x100; 6.2's + 0x5810 & 0x1F), the GEs' own ALPHA_TEST, DEPTH_TEST, FOG or
    TEXTURE flags (the points rule, [above](#gldrawpixels-fragment-operations)), the histogram or
    minmax sinks (5.3's + 0x1540, + 0x15A0), a type other than unsigned bytes and shorts (+ 0x568C &
    0xEA, 6.2's + 0x580C), and in 5.3 a format outside ABGR_EXT, BGR_EXT, RGBA and the two indexes
    (+ 0x5688 & 0x1E78, GE_PIXMODE's bit 1 << the format: GL_RGB, the luminance and one-channel
    formats, DEPTH). 6.2 adds multisampling and colour indexes (+ 0x5808 & 0x80) and has no such
    format mask (how its one-component images get there is not traced). In a colour-index window
    5.3 takes only CI, SI and DEPTH, the indexes packed. Otherwise **the packed path** (0x14A4 = 0),
    u.hi 8B's: two words a pixel, `C12p4RGBA`, the stages at 0xFFE60400 (in) and 0xFFE60508 (out).
  - **Texturing alone**: libGLcore sends u.hi 8A under texturing (6.2's gc + 0x76DC & 1, CONFIRMED;
    5.3's + 0x6BB8 & 1, INFERRED), which the GEs never hear of (no u.lo 98 0x0DE0 / 0x0DE1). So an
    image drawn with a texture enabled and none of the float path's conditions (unzoomed, no
    transfer, unsigned bytes or shorts, and in 5.3 ABGR_EXT, BGR_EXT or RGBA) takes the packed
    path with the CP's floats in it. The same holds for anything else libGLcore sends as u.hi 8A
    and the GEs can't see (6.2's convolution flags, + 0x76DC & 0x60, not traced).
  - **What the GEs draw then** (5.3's ge.u in bt2's state, GL_RGBA bytes w x 2 for w = 4, 12, 16
    and 24): each packet's 32 words as 16 pixels. A float pixel's R and G words make one pixel and
    its B and A the next, each word's low 16 bits >> 4 one field and its high 16 bits >> 4 the
    next (R = R's low half, G = R's high half, B = G's low half, A = G's high half), so every
    other field is near 0x3F0, the float's exponent, and the rest the low mantissa bits. The
    packets go at 16-pixel steps along the rows, floor(w / 16) + 1 steps a row (`sub_FFEBBF70`'s
    count in this state, ctx + 0x1404; u.hi 8B's widths that are multiples of 16 step one more
    too, [above](#gldrawpixels-and-glpixelzoom-uhi-8b-8a-84)), each step drawing min(16, w - x)
    pixels from its x. 4 wide draws each row's first two pixels; 12 wide each packet as a row of
    its own (twice as tall, the short packets' last 4 pixels whatever that GE's buffer held: 0
    there); 16 wide each row's first packet and nothing of its second; 24 wide 3 rows for 2. The
    stale words depend on the GE count and on what came before. Measured to 24 wide.
  - **venice HLE** draws the image's own colours there, untextured (the spans rule above), not
    the hardware's (Ty, 2026-12-05: the image's colours, an exception to matching what's visible,
    [re-hle.md](../re-hle.md#fidelity-what-has-to-match); the hardware's pixels hang on each GE's
    earlier words). No recorded trace has the case.

### glPixelMap and MAP_COLOR: u.lo B5, u.hi 95

Carried out (`hgl_pmset`, `hgl_pmdata`, `pm_reset`, `af_row`), on the float path
(an RGBA image under MAP_COLOR always goes there), and I_TO_I on u.hi 8B's
indexes ([Colour-index images](#colour-index-images), `it_index`).
- **The words** (libGLcore, CONFIRMED from its code): glPixelMap gives each map 128-byte blocks of
  the context's pixel map table (`sub_DB33984`: size x 4 rounded up; the maps 0-9 are glPixelMap's
  enum - 0x0C70, I_TO_I .. A_TO_A) and sends u.lo B5 {map, offset, size} (SGI's
  cp_opengl_pixelmap_setup), then u.hi 95 (cp_sendpixelmap) 32 words at a time, the last padded with
  0s (`sub_DB325D8`). The kernel maps the table into the GEs' heap first: p.hi 09 and p.hi 20 {0,
  0, 1} (gt3). When the maps go back to one entry each, u.lo B5 {0, 0, 0} follows p.hi 20 {1, 0, 1}
  (`sub_DB32B7C`). MAP_COLOR is u.hi 8F key 0 (1.0 on, 0.0 off).
- **The GEs** (ge.u, CONFIRMED from its code): the CP hands the 32 words on raw, so they arrive as
  floats; GE_OPENGL_PIXELMAP_SETUP (GE command 0x660, `sub_FFEB05A0`) keeps a map's offset and size,
  {0, x, 0} resetting every map to GL's default (`sub_FFEAA000`: one entry, maps 0 and 1 at byte
  0x10 of a static table at 0xFFEFCFD4, the rest at 0, the table all 0s); GE_SENDPIXELMAP (0x2E4)
  writes 32 words from there, a word a step. The float path clamps each component to [0, 1] by its
  bits (stage 0xFFE7BA9C: a set sign bit 0, above 1.0 1.0, a NaN too), makes the index trunc((double)
  ((size - 1) v, single) + 1/2) (`sub_FFEBA630`) and takes the map's word per channel
  (`sub_FFEB91E0` / `sub_FFEB9130`, 8 pixels a step, maps 6-9's offsets read at 0xFFEB9210), past
  the table 0. The HLE does the same (`af_row`); a new context's maps are the defaults
  (`pm_reset`, p.hi 13's GE_INIT_CONTEXT).
- **IRIS GL's** pixel maps (libgl `gl_g_pixelmap`, u.hi 94 and 95) go to 16-bit tables of their own
  and by another rule, carried out
  ([hle-irisgl.md](hle-irisgl.md#uhi-94-and-95-pixelmap)).
- **Checked** (probe pm1, in gt3's pixelmap cell, 2026-12-04): maps of 7, 3, 33 (two u.hi 95s) and 2
  entries; unsigned bytes covering every value, the same under scales and biases that leave [0, 1],
  GL_RGB floats at and around each map's ties, 0, 1, past them, -0, the infinities, NaNs and
  denormals; then u.lo B5 {0, 0, 0} and the bytes again (the static table: black). Every pixel the
  JIT's, the bytes GL's too.

### EXT_histogram and EXT_minmax

Carried out for IRIX 6.2 (`hgl_hist`, `hgl_minmax`, `af_hm`, `hm_px`,
`hgl_gethist`, `hgl_getmm`; the sinks, `pix_sink`).
- **The words** (6.2's libGLcore, CONFIRMED from its code; gt6's GLperf pix 68-71 and ogl's
  histogram test send them): glHistogramEXT(GL_HISTOGRAM_EXT, width, internalformat, sink) sends
  u.hi 22 {width, internalformat, sink, 0}, glResetHistogramEXT the same with word 3 1;
  glMinmaxEXT(GL_MINMAX_EXT, internalformat, sink) sends u.hi 23 {0, internalformat, sink}, and
  u.hi 23 {2, internalformat, ...} puts the format's values back (glResetMinmaxEXT's: INFERRED).
  A context's first command is u.hi 23 {0, GL_RGBA, 0} (ideas_ogl, recc1); the proxies send
  nothing; HISTOGRAM_EXT and MINMAX_EXT (0x8024, 0x802E) go to the GEs as u.lo 98 and 99.
  In an RGBA window libGLcore sends an image as u.hi 8A while either is enabled (gc + 0x76DC bits
  7 and 8, among the bits 0x1E0 its choice tests: CONFIRMED from `__glvenim_DrawPixels`' code at
  0x0DB0B888), as ogl's histogram test's RGBA bytes go (gt6), unless the image's own flags
  (gc + 0xD74C bits 7 and 8, tested first; what sets them not traced) send it as u.hi 8B, as
  gt6's GLperf pix 68 and 70 send their RGBA bytes with the histogram (68) or the minmax (70)
  on. glGetHistogramEXT sends u.hi 91 {0xDEADBEEF, 0xDEADBEEF} and glGetMinmaxEXT u.hi 93, the
  same ([Readbacks](#readbacks-not-in-bt2)).
- **The definitions** (6.2's ge.u, CONFIRMED from its code and by injection through venice JIT,
  probes hg1-hg6): u.hi 22 with word 3 0 keeps the width, the format and the sink and empties the
  tables, with word 3 set empties them alone. u.hi 23's mode 0 keeps the format (its low 16 bits)
  and the sink and puts all eight values back, mode 1 all eight (its sender not traced), mode 2
  those of word 1's format (`sub_FFEEB4A8`); a least value starts at 2139095040.0 and a greatest
  at -8388608.0 (0x7F800000 and 0xFF800000 converted as integers).
- **The formats** (`sub_FFEC7160`'s and `sub_FFEEB4A8`'s switches): GL_RED, GREEN, BLUE and ALPHA
  count their channel, RGB R, G and B, RGBA and ABGR_EXT all four, LUMINANCE R, LUMINANCE_ALPHA R
  and A, a histogram's tables in R, G, B, A order. A sized format (GL_RGBA8_EXT,
  GL_LUMINANCE8_EXT ...) counts nothing: no table, and the minmax keeps its start (probe hg6).
  Mode 2 puts back A for ALPHA, R, G and B for RGB, all four for RGBA, R for LUMINANCE, R and A
  for LUMINANCE_ALPHA, nothing for the others.
- **The path**: the GEs take their float path for every colour image while the histogram is on
  with a table (ctx + 0x5810 bit 3, set by the enable and by u.hi 22: `sub_FFEEB120`,
  `sub_FFEEB330`) or the minmax is on (bit 4, `sub_FFEEB9E0`), whatever the command
  (`sub_FFEB7F50`; CONFIRMED from its code). So a u.hi 8B image's packed words are read as floats
  (INFERRED from the code: venice JIT's frames of pix 68 and 70 are such words drawn, 38,123 and
  65,536 pixels from venice HLE's image, [re-tests.md](../re-tests.md#glperf-in-both-modes-gt6));
  [texturing alone](#gldrawpixels-and-glpixelzoom-uhi-8b-8a-84) is the other way round, floats
  read as packed words. venice HLE draws such an image's own colours, as Ty chose for texturing
  alone (2026-12-05), and counts nothing of it (OPEN, Ty's call: its values as GL counts them, the
  GEs' counts of its words, or nothing). No recorded trace reads a table after such images.
- **Counting**: an image on the float path is counted after glPixelTransfer's scale and bias and
  MAP_COLOR, every pixel once wherever it goes: outside the window or the scissor box, zoomed, at
  an invalid raster position (probe hg1); a depth image isn't (ctx + 0x57E8).
  - The histogram: each counted channel's value is clamped to [0, 1] by its bits (`sub_FFE60E9C`:
    above 1.0 as an unsigned word 1.0, or 0 with the sign bit; an infinity or a NaN by its sign),
    and its level q = rne(4096 v), 0 to 4096, counted. glGetHistogramEXT's bin of level q, with k
    = 4096 / width, is q / k below 2048, else max(width / 2, (q - 1) / k) (`sub_FFEBBD28`), so 1.0
    is in the last bin, and 0.5 (level 2048) in bin width / 2.
  - The minmax: each counted channel's value as the transfer leaves it, not clamped, kept where it
    is less than the least or greater than the greatest; a -0 arrives as +0 (the transfer's bias
    added). The comparison runs in sign-and-magnitude order in both models, whose i860 reads a
    single with exponent field 255 as 1.f x 2^128 (GUESS:
    [re-ge.md](../re-ge.md#floating-point-values-precision-and-rounding)), so an infinity is
    ordered as IEEE's and a NaN lies past the infinity of its sign and, once kept, stays.
- **The sinks** (GL's rule; `sub_FFEC7160`): with HISTOGRAM_EXT on and its sink, the image goes no
  further and the minmax isn't counted, wherever the histogram is on, with a table or not; with
  MINMAX_EXT on and its sink, no further: venice JIT draws none of gt6's GLperf pix 69 and 71.
- **The answers**: each GE counts the pixels of the packets the CP deals it (8 pixels a packet, [The
  packed path](#gldrawpixels-and-glpixelzoom-uhi-8b-8a-84)) in tables and values of its own. u.hi
  91's answer (`sub_FFEBBEA8`) is the flag and each GE's tables, width words a table, the GEs one
  after another on the output bus, GE active + 1's first and the active GE's last
  ([re-gef.md](../re-gef.md#the-output-bus-in-the-models)): GEs x tables x width words from word 1,
  which libGLcore sums (5.3's `sub_DB3E2E0`), the flag alone with no table. Over 0x7FF words
  libGLcore has the kernel's DMA read them (ioctl 10000). u.hi 93's (`sub_FFEBC4D8`) is the flag and
  each GE's eight floats, R's least and greatest, then G's, B's and A's, 8 words a GE in an OpenGL
  context (16 in an IRIS GL one, ctx + 0x6D60 clear), of which libGLcore takes the least and the
  greatest. The answers need the GEs' turns on [their output
  bus](../re-gef.md#the-output-bus-in-the-models).
- **venice HLE** keeps one set for each context (`gls.hgw`, `hgfmt`, `hgsink`, `mm`, `mmfmt`,
  `mmsink`; `hg_tab`, 4097 levels for each of four channels), counts in `hgl_lrectf`'s float path
  before the raster position's test (`af_hm`: each row through `af_row` with `af_hmode` set,
  `hm_px`), and answers u.hi 91 with the bins in the first GE's block, the other GEs' 0, and u.hi 93
  with its eight values once for each GE, so libGLcore's sums and its least and greatest are the
  GEs'. IRIX 6.2's pair and the Onyx's answer so (`VF_HGRAM`), the Onyx's for 12 GEs; 5.3's and
  patch 918's contexts answer zeros, as before.
- **Checked** (2026-12-08, offline): probes hg1-hg6 in ogl's histogram cell (gt6,
  [re-tests.md](../re-tests.md#injected-probes)), venice HLE's answers, folded as libGLcore takes
  them, venice JIT's in every word: four images under one definition (plain, zoomed, past the
  scissor box, at an invalid raster position: hg1), the transfer and extremes (+-infinity, -0.5,
  1.5, -0 and a denormal: hg2), LUMINANCE_ALPHA tables with a LUMINANCE minmax and an image with
  the histogram off (hg3), an ALPHA table with its sink (hg4), the resets (hg5) and sized formats
  (hg6); before them 19 cases by hand, NaNs among them. Live (on Ty's word, "Approve, run live"):
  in vl11 (venice JIT, 2026-12-08) ogl's histogram test read 32032 in each of its 32 bins (R + 1000
  G: 32 pixels of each) and the minmax 0, 0, 10280, 51400, 65535, 65535, 65535 and 51400, its own
  values, and in vl12 (venice HLE) the same, where vl9 read the eight GEs' answers out of order and
  vl10 zeros ([re-hle.md](../re-hle.md#results-live)).
- **Not made**: IRIX 5.3's protocol (u.hi 90 {sink ? width : -width, internalformat} for
  glHistogramEXT, u.hi 92 for glMinmaxEXT and its enable), nor patch 918's (no recorded 918
  context sends either); IRIS GL's histogram (libgl's `gl_g_gethgram`); the DMA read of tables
  over 0x7FF words (zeros); colour-index images' counts (not traced). A NaN: each of venice JIT's
  GEs keeps one in its own values and venice HLE in its one set, so libGLcore's least and greatest
  can differ (how libGLcore orders a NaN not traced); the colour matrix isn't applied before the
  counts (OPEN: [u.lo 8B](#ulo-8b-1-word-glmatrixmode)).

## u.hi 89: glCopyPixels

| Tag | Words | Call |
|---|---|---|
| u.hi 2A | w, h, x, y, 0 | IRIX 6.2's libGLcore, before a zoomed copy's u.hi 89: that command's first five words, a question libGLcore waits for the GEs to answer ([below](#uhi-2a-the-zoomed-copys-question)) |
| u.hi 89 | w, h, x, y, 0, 0, h - 1, w - 1 | glCopyPixels(x, y, w, h, GL_COLOR) (SGI's `cp_rectcopy_p`, [re-cp.md](../re-cp.md)); x and y the window's |
| u.hi FF | | the copy goes, as a read does ([glReadPixels](#glreadpixels-uhi-87-86-ff)) |

Carried out (`hgl_copy`, `hgl_cpzoom`, `hgl_cpgo`, `cp_refs`). Between u.hi 2A and u.hi 89 gt3's
libGLcore sends u.hi 7C {0x0B, 0} and {0x0D, 0}, the draw's and the read's format words. Not this
command: glCopyPixels' depth and stencil, which libGLcore does as a glReadPixels and a glDrawPixels
(u.hi 87, u.hi 8A: gt3's copydepth); u.hi 88 (`cp_rectcopy_f`, a copy through the float path: {w,
h, x, y, 0, 0, 4, 1 under convolution, h - 1, w - 1}), which IRIX 6.2's libGLcore sends for an RGBA
window's copy under the imaging extensions (gc + 0x76DC & 0x1E0) or a pixel transfer (its flags'
0x700; gt6's pix 77, under MAP_COLOR, has 8: not carried out); IRIS GL's `rectcopy`, the same u.hi
89 with words 4 and 5 its destination, placed as `lrectwrite` places an image
([hle-irisgl.md](hle-irisgl.md#uhi-89-then-uhi-ff-rectcopy)).

**What the GEs do** (venice JIT on gt3's copypixels and the probes zc1-zc3, 2026-12-04): they read
the rectangle, plus the window's origin, back through the CP as X's copies are read
([re-raster.md](../re-raster.md) "The readback path"), and write it at the raster position as
Image records of references to the source's pixels, a record a row:
- **Where**: as an image, by [the zoom's rule](#the-zooms-rule); a negative zoom places the copy
  leftwards (downwards) from s, as GL does (CONFIRMED 2026-12-31: 550 of the random ones were
  copies).
- **Not mirrored**: GL's step i takes source pixel i, so a negative zoom mirrors the copy; the GEs'
  takes pixel w - 1 - i (row h - 1 - j), so the copy keeps the source's order whichever way the
  zoom goes. Unlike the float path's images, which a negative zoom does mirror. 6.5.22's GEs do the
  same (CONFIRMED 2026-12-23: a copy and an image under glPixelZoom(-1, 1), recorded on the R10000 Onyx
  and replayed through its `fcg_ge.u`: the image mirrored, the copy not). A program that counts on GL's
  rule gets another picture from SGI's own microcode, in every release looked at.
- **After a zoomed row** whose width is a multiple of 16 the GEs send one word more, which the span
  never reaches (above). IRIS GL's copies show it under a zoom of -1 or less
  ([hle-irisgl.md](hle-irisgl.md#uhi-89-then-uhi-ff-rectcopy), probe rc1).

**The HLE** waits for u.hi FF, then keeps the source, cut to the screen, by a Snap (so an
overlapping copy comes out right), out of GL's read buffer as glReadPixels takes it (`hgl_rdmode`:
glReadBuffer's, FRONT the bank on display, BACK the other). Each destination row is one Image record
of references to the Snap's pixels (field 0 the x, 0 for the popup planes; field 1 the y; field 2
the x; field 3 0xFFE, as the GEs send them), its pixels repeated over the row's rows, through the
screen mask, the screen, the draw buffers and the clip test. Nothing with an invalid raster position
(GL); a source pixel off the screen (GL: undefined) takes the nearest the Snap kept.

**Not carried out: the colour-index transfer on a copy.** IRIX 6.2's libGLcore sends a colour-index
window's copy as u.hi 89 whatever INDEX_SHIFT, INDEX_OFFSET and MAP_COLOR are (CONFIRMED from its
code: `__glvenim_PixelTransferf`'s index cases send u.hi 7C alone, and `__glvenim_CopyPixels` tests
none of them), so the GEs apply the transfer to the pixels they read back. The HLE's references are
resolved in raster.comp, which knows no transfer, so it copies the indexes as they are (OPEN, the
same design as pix 77's colour maps: [re-tests.md](../re-tests.md#glperf-in-both-modes-gt6)); venice
JIT writes index 0 there ([re-raster.md](../re-raster.md#the-readback-path)). A copy onto itself is
the exception: the GEs send no read and leave its pixels as they were, under a transfer too
([re-raster.md](../re-raster.md#copies-onto-themselves)), as the HLE's copy of each pixel onto
itself does (probe sc2); a transfer carried out on copies would have to leave it out.

**Fragment operations** (6.2's `__glvenim_CopyPixels` from 0x0DB0BF74, CONFIRMED from its code):
under texturing, the depth test, fog, the alpha test or multisampling (gc + 0x76DC & 0x21B) a
GL_COLOR copy is a glReadPixels and a glDrawPixels in libGLcore (u.hi 87, then u.hi 8A, which the
GEs draw as [above](#gldrawpixels-fragment-operations)); otherwise u.hi 7C {0x0B, 0} and {0x0D, 0},
u.hi 88 or 89, and u.hi FF. The GEs' copy goes through the stencil test, blending, the logic op and
the colour mask as an image's spans do ([re-raster.md](../re-raster.md#images-fragment-operations)),
and so do the HLE's Image records of references (`hgl_cpgo` through `ir_frag`; the
source alpha 1.0, GUESS). Checked by probes im1 and im2's last two slots (a copy under (ONE, ONE),
one under the stencil test) and im3's IRIS GL `rectcopy` slots, offline.

**A copy onto itself from another buffer** (the raster position on its source, glReadBuffer's
buffer not glDrawBuffer's; [re-raster.md](../re-raster.md#copies-onto-themselves)): IRIX 6.2's GEs
read nothing back and draw it by a program of their own, whose pixels the HLE's copy draws too
(probes so2 and so3, 2026-12-06) but under SUBTRACT and REVERSE_SUBTRACT, which the program adds,
onto FRONT_AND_BACK under blending or a logic op, where it gives both parts one destination buffer,
and through the scissor, which it doesn't cut (so3, so4:
[re-hle.md](../re-hle.md#known-differences-from-the-jit)). IRIX 5.3's GEs read such a copy back
(so1).

**Checked** (2026-12-04): gt3's copypixels cut, an unzoomed copy and one at 2 x -1.5, venice JIT's
pixel for pixel (`check.py --delta`, [re-tests.md](../re-tests.md)); the probes zc1-zc3 in that
cell's state, zoomed 2 x 1.5, 2 x -1.5, -2 x 1.5 and -2 x -1.5, every pixel the JIT's.

### u.hi 2A: the zoomed copy's question

Before a zoomed copy IRIX 6.2's libGLcore sends u.hi 2A {w, h, x, y, 0}, the copy's first five
words, and waits for the GEs' answer in the rdata page, as for a readback: word 0 cleared, words 1
and 2, then word 0 = 1 (every zoomed copy in gt3, gt5, gt6 and vl3-vl6 has one). Word 1 is 1. Word
2 says how the copy goes:
- **1**: as a copy, u.hi 7C {0x0B, 0} and {0x0D, 0}, u.hi 89 and u.hi FF (above);
- **0**: as a DMA read of the source and a glDrawPixels of it: u.hi 8F's transfer state, p.hi 11,
  u.hi 87, u.hi FF {0xFEED}, p.hi 12, then u.hi 8B with the pixels (GLperf's zoomed copies in gt5
  and gt6: 8 of their 25), each of which venice HLE carries out.

**The GEs' rule** (IRIX 6.2 ge.u's GE command 0x6D0, `sub_FFEB9258`, and cp.u's handler 0x40B2,
which syncs the pipe and sends x and y as floats, w and h as integers: CONFIRMED from their code):
word 2 is 0 when the zoomed copy's destination overlaps its source in a bank both drawn and read,
else 1:
- the source: s0 = x + o, s1 = s0 + w - 1 in single precision, o the window's origin (the
  context's + 0x6CA4, a float of its short); y the same;
- the destination: d0 = the raster position's place P (+ 0x5980; probe cz3, after moves) + the
  window's origin (0x32B0, a float), rounded half away from zero (1/2 added or taken in double, then
  truncated); k = trunc(w |zx| - 1/2), the product in single precision, the 1/2 taken in double; d0
  .. d0 + k, or d0 - k - 1 .. d0 - 1 for zx < 0 (GE_RECTZOOM keeps |zx| at + 0x5840 and the sign
  at + 0x57D8 in an OpenGL context); y the same with h m for w, m 2 under
  glEnable(GL_INTERLACE_SGIX) (0x8094; + 0x1484), else 1;
- 1 when s0 > d1 or d0 > s1 in x or in y; 1 as well when no drawn bank (0x338C of them in 0x33A4)
  is the read bank (0x33D0).

**The HLE** (`h_cpzoom`, `hgl_cpzoom`) answers the same from its own state: the window's origin
`gls.wx` / `wy` for both (INFERRED: as the copy is placed, and the answers below agree), the raster
position, the zoom, the drawn banks (`gldraw_apply`) and the read buffer's bank (`hgl_rdmode`'s
rule). m is 1: venice HLE doesn't interlace. Not known: a NaN zoom. **Checked** (2026-12-08,
offline, words probes against venice JIT's GEs): cz1 in gt3's copypixels cell, 44 questions at zooms
(+-2, +-1.5), (0.5, 0.25), (+-0.03, 0.03), (1, +-1), (+-0, 1.5) and (8, 8), raster positions on and
beside the source, half-pixel ties, 1 x 1, 0 x 0 and 64 x 48 sources: the GEs answered as the rule
predicts at the 36 places predicted, venice HLE as the GEs at all 44 (ogl's window there refuses
glReadBuffer(BACK), INFERRED: single-buffered, so its buffer questions all match); cz2 in qt3's
double-buffered window, 17 questions with sources that overlap any destination or none:
FRONT_AND_BACK and LEFT draw both banks, NONE none, LEFT reads the back buffer, a refused
glReadBuffer(AUX0) leaves the read buffer as it was, venice HLE the same in each. **Live** in vl7
(2026-12-08, [re-hle.md](../re-hle.md#results-live)): ogl ran past copypixels to its last test,
copypixels' CRC venice JIT's in vl5.

## glTexImage2D from patch 0918: u.hi 5F

Patch 0918's libGLcore sends a texture level with **u.hi 5F** (SGI's `cp_nocopytextureload`,
INFERRED; rec9's tex_cube and fadeflip): 39 words, then word 35's texels, which `cmd_table` takes
to the next tagged store, a component a slot through the CP's pixel buffer
([re-cp.md](../re-cp.md#opengls-texture-load-uhi-5f)). RGBA_8's slices are A B, then G R
(libGLcore's `RGBA_8toRGBA`, CONFIRMED; ge.u's own writes of tex_cube's texels agree). ge.u makes
RGBA_8's 2 x 2 blocks of the texels, row y's A B, row y + 1's, row y's G R, row y + 1's, and puts
them where word 9 bit 8 says. The HLE (`h_texnocopy`, gfx/hle.asm; `nc_word`) does the same:
- clear (tex_cube): into texture memory at the place (word 2's bank and its offset plus word 3, as
  u.hi 5E's), in its order, strips of min(32, W) columns, each all its row pairs; the bound texture
  is then as it was (the GEs put its 0x7200 and 0x3010 back: `hgl_texflush`; GLperf binds a mipmap
  before its levels 1-6 come);
- set (fadeflip: word 4 the buffer's host address): back to the program by ODMA, as 0x60
  (`G_ODMA_DATA`) stores, a row pair's blocks at a time from the first rows, into the buffer the
  kernel locked and named in **p.hi 11** {page list, offset, count} (`h_odmaset`: 0x62
  `MPG_ODMA_TABLE`, 0x61 `G_ODMA_OFFSET`, 0x63 `G_ODMA_COUNT` with the overrun bit, 0x65
  `G_ODMA_LITTLE`; SGI's names, from `ge_g.h` and `ge_mpg.h`), after which **p.hi 12** {CPU, 5,
  argument} (`h_feed`) sends the PICKFEED message with a `G_ODMA_COUNT_SAVE` store (`msg_wcs`) as
  picking's does ([re-mpg.md](../re-mpg.md)). fadeflip's libGL then reorders the words and downloads
  them with u.hi 5E (its download is a permutation of the write-back).

**The kernel's IDMAs (IRIX 5.3).** On the 4D/480, libGLcore stores a level's 39 words and its first
data words, and the kernel DMAs the rest into the FIFO, as it does u.hi 5E's data:
- p.hi FC {1}s follow the command, each its own word, 31 fillers (1 to 0x1F) and up to 21,504 data
  words (CONFIRMED from texmem's 256 x 256 RGBA levels in r2b's trace: the first came with 570 data
  words, then 21,504 three times and 454, word 35's 65,536; the second with 232). 21,504 words are
  21 pages; that the store goes to the end of the host page the texels start in and the IDMAs
  bring the rest is INFERRED from those counts. In r2b (ogl, igl, texmem, texmemi) only u.hi 5E
  (1,476), u.hi 5F (160) and the kernel's cursor loads (u.lo ED, 8) are followed by IDMAs.
- venice JIT's CP takes an FC {1}'s words as more words for the handler it interrupts (a rule
  that is a GUESS: [re-cp.md](../re-cp.md#a-pop-that-meets-a-command)), and ge.u makes the level
  as any other: r2b replayed through venice JIT writes texture 0's 65,536 words back, each its
  texels (CONFIRMED, 2026-12-12); live (f2, one RM4), texmem's 80 reads right, venice HLE's
  lines.
- The HLE keeps a level that comes with fewer data words than its texels take
  when word 35 has them all (`h_texnocopy` `.short`, `nc_cbuf`: up to `NC_CMAX`, 2^22 + 64 words,
  4M RGBA bytes; a larger one is logged once and not loaded). Each FC {1} of the bank the level
  came in adds its data words (`h_fc`, `nc_more`), and the level is made at word 35's last word,
  before the p.hi 12 that follows: on r2b, texture 0's 65,536 words, venice JIT's word for word;
  live on the 4D/480 (2026-12-12), texmem's 80 reads right on one RM4 (f1) and on one RM5 (f3)
  ([re-tests.md](../re-tests.md#texture-memory-texmem)).
  Another u.hi 5E, u.hi 5F or kernel u.lo ED or EB in that bank first ends the wait, the level not
  loaded (logged once), since the FC {1}s after it are that command's. The CP would end the loop
  at any user command of its context; the HLE doesn't look for one (GUESS that none comes: every
  traced level's IDMAs bring word 35's words exactly).

The traces' loads come in six forms (word 24 the components, `[3][00]` bits 31:28, `[3][05]` the
components' field widths from the low byte), each made as ge.u makes them. The CP reads each field
and makes it a 32-bit value by its order word, `[3][01 + k]`
([re-cp.md](../re-cp.md#the-float-paths-fields)); the HLE reads them the same way.

| Kind | Components, [3][00], [3][05] | Texels sent | What ge.u makes |
|---|---|---|---|
| RGBA bytes | 4, 3, 0x08080808 (tex_cube, fadeflip; GLQuake's pictures) | a word each, R G B A from the top | RGBA_8, as above |
| RGB | 3, 2, 0x00100808 (GLQuake's walls, its console's background) | a word each: R, G, then blue and a padding byte (0xFF) as one 16-bit field, whose order word 0x1111 takes its first byte | RGBA_8: blue B (`nc_rgb`); alpha 0xFF here (ge.u's is whatever its register held, which the raster doesn't read: the bind's word 29 = 1, 0x418F, [re-raster.md](../re-raster.md#a-texture-without-alpha-0x418f); the HLE's texture block carries it too) |
| Luminance bytes | 1, 0, 0x00000008 (GLQuake's 128 x 128 lightmaps) | four a word, rows packed (or each row's to a word, when the count says so) | I_12A_4 ([re-raster.md](../re-raster.md#texturing-on)): alpha 0, intensity round(b x 4095 / 255) (the "X XYX" rule of thumb is one off for 28 of the 125 bytes in GLQuake's first lightmap); to the host a row pair's two words per column pair, row y's then row y + 1's |
| Any other unsigned RGB or RGBA (2026-12-04) | 3 or 4, [3][00]'s low half 0xFFFF, fields of up to 64 bits; or the two above under the CP's swap (word 38 0x201: GL_UNPACK_SWAP_BYTES) | rows packed, or each row's to a word, as the data count says; a field at a time as the CP reads it (`nc_gtexel`, `nc_gval`), each word's bytes reversed first under the swap | RGBA_8 as the first two: the field's 32-bit value made 8 bits as ge.u makes it (`nc_cv`, below; bytes come out as they are), alpha 0xFF for three components (gt3's texgen, sharpen and filter4: ogl's 8 x 8 and 16 x 16 GL_RGB bytes at GL_UNPACK_ALIGNMENT 1, 0x00080808, 24 bits a texel, ge.u's texels under venice JIT) |
| Any other luminance (2026-12-04) | 1, [3][00]'s low half 0xFFFF, a field of up to 64 bits (gt4's GLperf tex: GL_RGBA unsigned shorts into one component, [3][05] = 0x40, one 64-bit field, order word 0x02021111: R) | as the kind above (`nc_lgen`) | I_12A_4 as the luminance bytes: alpha 0, the intensity 12 bits as ge.u makes them (`nc_t16`, `nc_cv`) |
| Two components (2026-12-05) | 2 (gt6's GLperf tex: a 64 x 64 GL_LUMINANCE_ALPHA load, unsigned shorts) | as the kind above | IA_8, A << 8 \| I, placed as I_12A_4's (`nc_t16`), each byte as ge.u makes it (`nc_cv`; CONFIRMED: every IA_8 word of that load, from 2,249 16-bit values, the JIT's ge.u's) |

**The flip** (word 27; CONFIRMED 2026-12-31): 1 for GL_ABGR_EXT, whose last component comes first in
memory. The CP then turns round every four values it hands the GEs, or every three of three
components ([re-cp.md](../re-cp.md#opengls-texture-load-uhi-5f)), so with one or two components
texels change places too. The HLE does the same a texel at a time (`nc_fp`, `nc_fx`). SGI's demo
Smoke & Mirrors shows it: the movie it plays is GL_ABGR_EXT, and without the word its red and blue
change places. Checked against ge.u by [texloadchk.py](../../tools/re/texloadchk.py) for every kind
of texel, and on a recording of the demo: its 226 pictures go to the host word for word as SGI's
microcode sends them.

Those are the texel kinds libGLcore asks for in every trace: **word 9's low byte** (`DST_TEXEL_*`)
is 7 (RGBA_8) for three and four components, 2 (I_12A_4) for one and 3 (IA_8) for two. The GEs make
whatever kind word 9 names (CONFIRMED 2026-12-05 by injection into venice JIT's GEs in gt3's state:
every kind with each count of components it takes, of shorts and of bytes, 2D and 3D, where ge.u
put each texel and what it made), and the HLE does too
([re-raster.md](../re-raster.md#texturing-on) has the layouts and the value rule):

| Word 9 | Kind | Components | Texel (`h_texnocopy`) |
|---|---|---|---|
| 1 | I_16 | 1 | 16 bits (`nc_t16`) |
| 2 | I_12A_4 | 1 or 2 | A << 12 \| I, A the second's top 4 bits (one: 0) |
| 3 | IA_8 | 1 or 2 | A << 8 \| I (one: A = I) |
| 4 | RGB_5 | 3 | B << 11 \| G << 5 \| R (`nc_t16`) |
| 5 | RGBA_4 | 4 | A << 12 \| B << 8 \| G << 4 \| R |
| 6 | IA_12 | 2 | two slices: A, then I (`nc_wk`) |
| 7 | RGBA_8 | 3 or 4 | two slices: A B, then G R (the kinds above) |
| 8 | RGB_12 | 3 | four slices: B, G, R, then one ge.u leaves as it was (0 here) |
| 9 | RGBA_12 | 4 | four slices: A, B, G, R |

Any other count of components reads the CP's stream out of step (each kind reads its own count a
texel): logged with the kind and not loaded. Any kind but the three in the traces is read a field
at a time; each value is made as ge.u makes it in single precision (`nc_cv`: f = trunc24(v) x 2^-32,
the CP's u32n, then (f x scale) + magic, the field from the mantissa's low bits; under MXCSR's round
to nearest, which `h_texnocopy` sets for its run). The 16-bit kinds go into texture memory as
I_12A_4, the 32-bit ones as RGBA_8, and the 64-bit ones in strips of min(32, W) columns, a column
pair's 8 words in a row pair; to the host the 64-bit kinds as RGBA_8's pattern with 8 words a column
pair (GUESS: not injected). Checked offline (2026-12-05): the HLE's texture memory words venice
JIT's for 120 loads but where ge.u writes nothing meaningful (RGBA_8 of three components' alphas,
RGB_12's fourth slice); probes tk1 and tk2 ([re-tests.md](../re-tests.md#injected-probes)).

**By tables** (2026-12-19). In nearly every kind each of a texel's components comes from one whole
byte of the data, and the texel is then the exclusive or of one table word for each of those bytes.
`nc_tabfor` (gfx/hle.asm) finds whether a level is such a one and has the texel-at-a-time code
(`nc_texel`) make the tables, so they can't differ from it; `nc_tchunk` makes the words of two rows
from them. The other levels go a texel at a time as before: 16-bit fields read in full, packed
pixels, a field of constants, the 12-bit kinds, GL_ABGR_EXT's, and a last strip whose width isn't a
power of two. Checked on 60 random sets of loads, each into texture memory and to the host, and on
ten whole programs: the same words. A game that loads its light maps anew as it goes, RGB bytes into
RGB_5, waited 5 ms a frame for them before ([perf-ledger.md](../perf-ledger.md) section 29).

CONFIRMED offline (2026-11-29, `build/quake/qt1`, GLQuake on the Crimson): every one of its loads
the HLE's words against the JIT's ge.u, through `getest -t` with `GETEST_MPGW`: 873 RGB loads
(4,311,176 words, all equal but the alpha bytes), 10 lightmaps (81,920 words, all equal) and 56 RGBA
loads (all equal). GLQuake sends every load to the host (word 9 bit 8): libGL's texture manager
keeps the formatted texels and downloads them with u.hi 5E when it needs them, so a load not made
gave its later downloads stale words (magenta, striped walls). Into texture memory the luminance
kind goes in 16-bit strips of min(64, W) columns (CONFIRMED by injection, 2026-12-05; no program
seen loads one there). Any other form (signed or float fields, a field of more than 64 bits, an
order word code other than 1, 3, 4 or 5, a kind of word 9 that doesn't take the components) is
logged, each once with its components, `[3][00]`, `[3][05]` and size, and not loaded; a scale, bias
or swap mode other than none or 0x201, or a data count other than the texels', logged once, is taken
as none (GUESS: no trace has one). tex3d's texture is a 3D one ([3D textures](#3d-textures)).
tex_cube loads one 64 x 64 RGBA texture, its seven levels alternating between the banks (64, 16, 4,
1 at 0x8C, 0xC, 4, 0 in bank 0; 32, 8, 2 at 0x24, 4, 0 in bank 1), binds it with u.lo 6D (0x7200 =
9, 0x1005 = 0x6066) and draws its cube twice (it redraws on events only). Checked offline (rec9):
fadeflip's frame the JIT's pixel for pixel, and every MPG-side store of its three textures'
write-backs, p.hi 11 and 12 included, the GEs' (65,652, all equal but for the stores to 0x23
`MPG_PACKER_NOP` and 0x64 `G_ODMA_FLUSH`); live, hle7.

### Part of a level: glTexSubImage2D

**When the library refuses it** (CONFIRMED 2026-12-23: 6.5.22's libGLcore,
`__glvenim_TexSubImage2DEXT` at 0x0D967520, and the test `omf sub2` on the R10000 Onyx). It needs
its own copy of the level in the host's memory. glTexImage2D with pixels loads them and frees that
copy at once (`__glvenim_TexImage`, 0x0D95CAF8); with a NULL image it keeps one, and
glCopyTexImage2D's texture has one too. So **a texture made with pixels takes no glTexSubImage2D**:
GL_INVALID_OPERATION, and nothing reaches the GEs. One made with NULL and then filled takes every
part, and glGetTexImage gives back what was put in. Its other refusals: a level but 0, or a border,
GL_INVALID_VALUE; GL_MAP_COLOR or one of glPixelTransfer's scales and biases in use,
GL_INVALID_OPERATION; a format and type it has no conversion for, GL_INVALID_ENUM.

**glGetTexImage of a texture made with pixels** gives them back in the wrong places when it is more
than 32 texels wide, SGI's own fault (CONFIRMED 2026-12-23 from the library and a recorded run). The
library has the GEs format such a level to the host (word 9 bit 8, above: whole row pairs, one after
the other), reorders that for u.hi 5E's download into strips of 32 columns, and keeps it so.
`__glvenim_GetTexImage` (0x0D9646F0) reads what is kept as if it were still in whole row pairs. Of a
level whose own copy the library has it asks for a new one (ioctl 0x2738), and gives the right
texels. A 64 x 64 image of random bytes came back with 11,859 of its 16,384 bytes different, the
same ones through SGI's microcode, through the HLE and on the R4400 Onyx, and exactly as many as
that mistake makes when it is worked out.

Words 10-13 are a rectangle of the level, x0, y0, x1, y1: 0, 0, W - 1, H - 1 for a whole level
(all 2,777 loads in 57 traces), and a part of it for `glTexSubImage2DEXT`, whose texels alone come
as the data (word 36 its rows - 1, word 37 its columns - 1). CONFIRMED 2026-12-20 three ways:
IRIX 6.5.22's libGLcore (`__glvenim_TexSubImage2DEXT`) widens the part to multiples of 32 columns
and rows from the level's corner (its `andi 0x1F`s) and has the kernel send it
(`venice_subtexload`, the rectangle at +0x80 to +0x8C of the record it copies); a running game's
headers (sgironwail's light maps on the Onyx: 144 different ones in 4 s, RGB_5 128 x 128, columns
0-127, rows in strips of 32); and venice JIT, whose ge.u puts each texel of such a part where the
whole level has it and leaves the rest.

- The HLE (`h_texnocopy` `.kpart`, `.part`) puts a part's texels where the whole level has them:
  strip by strip, the row pairs from y0 / 2 in each, by the tables or a texel at a time as a
  level's, in runs of at most 256 words (`nc_put`).
- It takes a part that lies inside a level whose sides are powers of two, with x0 and y0 even and
  x1 and y1 odd. ge.u takes columns in eights and rows in twos (venice JIT, 2026-12-20), and every
  part libGLcore sends fits. Any other is logged once as a format not modelled and not loaded.
- A part to the host (word 9 bit 8) goes as a level of the part's size, as ge.u sends it
  (CONFIRMED by venice JIT).
- Of a level smaller than 32 texels one way libGLcore sends a rectangle larger than the level. ge.u
  then lays the texels out otherwise and writes past the level's end (venice JIT, 2026-12-20: of a
  16 x 16 RGBA_8 level half the words as a whole load has them, and 256 words after it). The HLE
  doesn't load such a part (logged); no program seen sends one.
- Levels 1 texel wide or tall: ge.u writes some words of a 1-wide one and nothing of a 1-tall one,
  and after a 64 x 1 RGB_12 level nothing more of that stream (venice JIT, 2026-12-20). libGLcore
  sends a side of 1 as 2, and the HLE loads neither.
- **sgironwail's light maps** (`gl_texsubimage 2`, its default) come this way: the changed strips of
  each 128 x 128 block, every frame.

Checked offline (2026-12-20, `tools/re/texloadchk.py`): random loads of every texel kind into gt3's
state, through venice JIT (SGI's ge.u) and the HLE, 240 whole levels from 2 x 2 to 256 x 128 and 240
parts in multiples of 32 into texture memory, and about 400 of them to the host: the same words but
those ge.u fills from a register (RGB_12's fourth slice, the alpha of RGBA_8 from three components)
and the zeros it writes past a 2-wide level's end. With `build/getest_chk.exe`, textures drawn with
parts loaded between the draws: each draw gets what texture memory holds then. The build before the
fix fails every set of parts. There are large levels too, a side of 512 to 4096 by
one of 2 to 32: 480 of them the same. The game's own forms (RGB_5 and RGBA_8 from RGB bytes, 16-bit
luminance into I_12A_4 and I_16), 6 whole blocks and 60 strips of 32 to 96 rows each, are ge.u's
word for word. Live, run lsub1 ([re-hle.md](../re-hle.md#results-live), 2026-12-20, sgironwail's
build ob77 with `gl_texsubimage 2`): ad_tears' flight drew right, without the log line that the runs
before it have once each, at 59.6 frames a second. A standing view where the lights pulse hasn't
been looked at live with the parts loaded.

### 3D textures

GL_EXT_texture3D (the RealityEngine's libGLcore lists it; ogl's tex3d in gt3), carried out as both
raster models draw them ([re-raster.md](../re-raster.md#3d-textures)):
- **The load**: u.hi 5F with word 9's 0x20000; word 8 is the depth D, and the texels are H D rows of
  W, slice after slice, read as a W x H D level of the kinds above. Into texture memory they go in
  ge.u's 3D order (`h_texnocopy` `.mem`, CONFIRMED by ge.u's placements): strips of min(16, W)
  columns, min(4, D) slices (32 bits) or min(8, D) (16 bits) taking turns in each row pair; the
  64-bit kinds' strips min(8, W) columns of min(4, D) slices (CONFIRMED by injection, 2026-12-05).
  To the host (word 9 bit 8) it goes as a level of W x H D texels, the slices' rows one after
  another, two at a time (CONFIRMED 2026-12-24 against ge.u: `tools/re/texloadchk.py`, 240 random 3D
  textures of every kind up to 64 x 64 x 32, 211 of them to the host too). OpenGL Volumizer has
  every volume made this way, and libGL's texture manager downloads the copy whenever it needs it.
  libGLcore's glTexSubImage3DEXT is empty (IRIX 6.5.22), so only whole 3D textures come.
- **The bind** (u.lo 6D): type 0x200 | the 2D type (tex3d's 0x209), 0x1005's bits 11:8 log2 D,
  word 10 0x100A, r's clamp (0x80000 - D under GL_CLAMP, the GL record's texture block [25]),
  which u.lo D7 {4, word 0, 0x100A} changes
  ([below](#gltexenv-gltexparameter-and-glteximage2d-ulo-d4-d7-da)).
- **The coordinates**: s and t scaled by W and H as a 2D texture's, r by D (`tex_wh`, `tc_words`:
  the GEs' R / W / 4 is r D, INFERRED from tex3d's planes), r over q a pixel at a time as s and t.
- **The sampling**: gl.frag samples level 0 as both models do (`tex.glsl` `tex_sample3`: the
  nearest texel, or linear between two slices' bilinear texels; GUESS: GL's rule), rho taking r's
  derivatives too.

Checked offline: gt3's tex3d cut venice JIT's pixel for pixel (`check.py --delta`), and probe t3d
in tex3d's state, the JIT's but for one column of NEAREST ties and 66 pixels an 8-bit step apart
([re-tests.md](../re-tests.md#injected-probes)); not live.

## glTexEnv, glTexParameter and glTexImage2D: u.lo D4, D7, DA

Carried out. A bind (u.lo 6D, hle-irisgl.md "u.lo 6D") carries all of a
texture's state; libGLcore's `__venLoadRegTex*` (libGLcore.dis) send these when a call changes part
of it for the bound texture. The GEs write what they carry to the raster at once (CONFIRMED: qt3's
and injected commands' raster words, `getest -t` with `GETEST_WORDS`, 2026-12-03), so each takes
effect from the next primitive. The HLE flushes the open record and changes the context's texture
state (`hgl_gltexenv`, `hgl_gltexparam`, `hgl_glteximg0`, `hgl_texreg`: gfx/hlegl.asm).

| Command | Words (libGLcore) | Raster writes (the JIT's ge.u) |
|---|---|---|
| u.lo D4 | glTexEnv's mode (`__venLoadRegTexEnv`): {the environment word, 1 where it keeps the fragment's alpha}, as `__venTexEnv` compiles them for the bound texture: MODULATE 8, DECAL 0x1C for an RGB texture or else 0x54, BLEND 0x68; the flag 1 for every DECAL and for MODULATE and BLEND of 1 or 3 components but a `GL_INTENSITY_EXT` texture's (CONFIRMED from `__venTexEnv`'s code, 2026-12-12; an alpha texture's is 1: [re-raster.md](../re-raster.md#texturing-on) "Alpha textures") | 0x4184 = word \| 2, 0x418F = flag; GL_BLEND's colour follows as u.hi 9D 0x2D-0x2F |
| u.lo D7 | glTexParameter (`__venLoadRegTexParameter`): {which, a, b}: 0 / 1 / 4 the wrap of s / t / r {the bind's word 0 with its clamp bits, 0x1008 / 0x1009 / 0x100A}; 2 MIN_FILTER {0x300B, 0x1005}; 3 MAG_FILTER, and the detail texture's 0x809A / 0x809B {0x300B, 0}; the border colour sends nothing | 0x1008 / 0x1009 / 0x100A = b (a doesn't reach the raster); 0x300B = a, and for 2 also 0x1005 = b |
| u.lo DA | level 0's glTexImage2D completing a texture whose minification isn't mipmapped (`CheckConsistenceTexImage` -> `__venLoadRegTexImage(t, 0)`; a mipmapped one gets a bind or u.hi 9D): 12 words, the bind's 1-5, 8-12, 28 and 29 {type, s scale, t scale, 0x1003, 0x1005, 0x1008, 0x1009, 0x100A, 0x300B, 0x3010, environment, flag} | 0x100C = 0x7FF, 0x7200 = type, 0x1001 = type nine times, 0x100C = 0x249, then 0x1003, 0x1005, 0x1004 = 0, 0x1008, 0x1009, 0x100A, 0x300B, 0x3010, 0x4184 = environment \| 2, 0x418F = flag; not 0x1011-0x101D. Texturing on, after a u.hi 5D too |
| u.hi 9D | {register, value}: 0x18-0x25 a mipmapped texture's places, when a level's glTexImage2D completes it (`__venLoadRegTexImage`); 0x2D-0x2F GL_BLEND's colour; IRIS GL's libgl zeros 0x0F-0x27 as it starts; 0x0E and 0x33 the colour table's on and off ([SGI_texture_color_table](#sgi_texture_color_table-uhi-62-63-uhi-9d)) | one register each: 0x0E 0x7200, 0x0F 0x1003, 0x10 0x1005, 0x11 0x1004, 0x12-0x16 0x1006-0x100A, 0x17 0x300B, 0x18 0x3010, 0x19-0x25 0x1011-0x101D, 0x26 0x101E, 0x27 0x2001, 0x28 0x4180, 0x2C 0x4184, 0x2D-0x2F 0x4185-0x4187, 0x33 0x418F (every index from 0x0E to 0x3F: [hle-irisgl.md](hle-irisgl.md#uhi-5d-1-word-texturing-off-uhi-9d-64-66) "u.hi 9D") |

**The GEs' own copy.** The GEs scale s and t to texels by the size of the last bind or u.lo DA,
not by the raster's 0x1005: u.lo D7's minification and u.hi 9D 0x10 change only the raster's, which
wraps and clamps at its own size. CONFIRMED by injection: in the JIT a 128 x 128 bind under u.hi 9D
0x10 = 0x66 repeats twice across s and t from 0 to 1, a 256 x 256 one under u.lo D7 {2, 0x60, 0x77}
twice too, and a 512 x 256 u.lo DA after a 128 x 128 bind is drawn whole. The HLE keeps the GEs'
copy (`gls.tgsz`, `tex_wh`) apart from the raster's (its texture block's). D7 carries the bound
texture's own 0x1005, so the two agree in what programs send.

The clamps are the GEs' too: they send s and t by their own flags (the bind's word 0, D7's a),
biased into [N, 2N) where they repeat ([re-raster.md](../re-raster.md#clamping)). u.hi 9D 0x14 /
0x15 alone, the raster's clamps without the GEs' flags, draw black in the JIT, and the HLE doesn't
keep them (only IRIS GL's zeroing sends them, before any bind). Nor u.hi 9D 0x0F, 0x11-0x13, 0x16
and 0x26-0x2C: the HLE draws by none of them. A u.hi 5D writes 0x7200 = 0x600, 0x4184 = 0xE,
0x418F = 1 and 0x300B again (the value last sent; whether the GEs' copy or the raster's, where
they differ, wasn't measured); texturing is off then, and the next bind or u.lo DA writes them
anew.

Checked by injection (`tools/re/splice.py`) into qt3's state, GLQuake on the Crimson before its
446th bind (record 28,928,555), with identity matrices and no depth, blending, alpha test, fog,
culling or lighting. Eight quads each followed one change: D7's magnification nearest and back,
D4's decal under a red fragment, D7's clamps of s and t, u.hi 9D's place, size and filter, u.lo DA,
D7's nearest minification of a mipmapped texture, and u.hi 9D's places of another chain. Eight more
tested the GEs' copy and u.hi 9D's registers one at a time. The HLE's frames are the JIT's except
for three things:
- the u.hi 9D clamps alone (black in the JIT);
- the small differences GLQuake's own frame already has (4,981 pixels 16 / 4095 or more apart,
  nearly all 16 or 17, before the injection);
- one row of ties in nearest sampling.

GLQuake's own D4s and D7s restate what its binds set. In all of qt3, 6,109 runs of primitives follow
one before the next bind, none under a changed state, so its frames don't change. No trace has u.lo
DA; only qt3 has D4 and D7.

**What the library takes** (CONFIRMED 2026-12-24 from 6.5.22's libGLcore and a program on both
Onyxes):

- A side may be 8 times the `GL_MAX_TEXTURE_SIZE` that it reports (512), 4096 texels, where level 0
  fits one bank ([re-raster.md](../re-raster.md#binding), "The largest side").
- A mipmapped texture loaded while `GL_TEXTURE_2D` is off counts as incomplete: binding it later turns
  texturing off until the next glEnable, which looks at the levels anew (`__glvenim_BindTextureEXT`,
  0x0D965D30; `CheckConsistenceTexImage`). So a program binds first and enables then.

## glCopyTexImage2DEXT and glCopyTexSubImage2DEXT: u.hi 60, then u.hi FF

IRIX 6.2's libGLcore copies a colour buffer into a texture through the kernel, as IRIS GL's
`fbsubtexload` does (`__glvenim_CopyTexSubImage2DEXT`; ioctl 0x2725, whose kernel side,
`venice_subtexload`, sends u.hi 60 and u.hi FF {0xDEADBEEF}): u.hi 60's 26 words name the texture
(its kind, components, W x H and place), the source's lower left in the window and the texels s0 ..
s1 x t0 .. t1 ([re-cp.md](../re-cp.md) "Frame buffer to texture memory" has every word). libGLcore
refuses with GL_INVALID_VALUE a copy whose xoffset, yoffset, width or height isn't a multiple of 32,
so OpenGL's copies are of whole 32-texel blocks; glCopyTexImage2DEXT is a glTexImage2D of no pixels
where the texture needs one, then a copy at (0, 0). The source is the read buffer ([u.lo
F2](#ulo-f2-1-word-glreadbuffer)). 6.5.22's is the same (`__glvenim_CopyTexSubImage2DEXT`, 0x0D9671A0:
CONFIRMED 2026-12-23), and works on a texture made with pixels too, which
[glTexSubImage2D](#part-of-a-level-gltexsubimage2d) doesn't. (Under SGI's OpenGL Multipipe a
glCopyTexSubImage2D becomes a glTexSubImage2D, and is refused: [re-pipes.md](../re-pipes.md).)

ge.u packs each texel from the read's pixel as it packs u.hi 5F's and writes them in the kind's
layout, texel (S + i, T + j) the pixel (x0 + i, y0 + j) with S = s0 & ~1 and T = t0 rounded up to
even, which for OpenGL's offsets are s0 and t0 ([re-raster.md](../re-raster.md#colour-copies) has
the rule, the pad past w and what is OPEN). **The HLE** (`hgl_tcdef` keeps the words, `hgl_tcgo` at
u.hi FF hands the raster stage the copy, `raster_gl_tcopy`) makes the same words from the frame
buffer with `tcopy.comp`, in order with the draws, from the read buffer's bank (glReadBuffer's, as
the HLE's reads take it), at the corner the GEs take it from, which for a [pixel
buffer](../re-raster.md#pixel-buffers) that isn't drawn into too is the screen's. Probes cx1-cx3
(OpenGL's kinds and counts, the 12-bit kinds, odd places and sizes, in ogl's tex3d cell) and cx4 (an
IRIS GL window): venice HLE equal to venice JIT in every pixel; offline, no recorded session has a
copy.

## SGI_texture_color_table: u.hi 62, 63, u.hi 9D

IRIX 6.2's libGLcore looks a texture's texels up in a colour table (SGI_texture_color_table)
through the commands IRIS GL's `tlutbind` sends, u.hi 62 and 63, and turns the table on and off
through u.hi 9D 0x0E and 0x33, which the GEs write to the raster's 0x7200 (the texture's type)
and 0x418F (CONFIRMED: libGLcore's code, 2026-12-07, and the GEs' writes by injection; the GEs'
side, the layout and the lookup are [re-raster.md](../re-raster.md#texture-lookup-tables)'s):
- **glColorTableSGI** (`__glvenim_ColorTableSGI`, target `GL_TEXTURE_COLOR_TABLE_SGI`; a width
  neither 0 nor a power of 2 is `GL_INVALID_VALUE`, one above 256 `GL_TABLE_TOO_LARGE_EXT`) makes
  the table's 256 words in the raster's layout and sends them as u.hi 62 x 8, then u.hi 63
  {0x100}, then turns the table on or off as glEnable does; a width of 0 frees the table and turns
  it off. The mode is always 3, RGBA.
- **glEnable / glDisable(GL_TEXTURE_COLOR_TABLE_SGI)** (`__ven_enabledisable_tct`) turn the table
  on when it is enabled and has entries, through `sub_DAE0BF8`, which sends, when a texture is
  current (INFERRED: the word it tests), u.hi 9D {0x0E, the texture's type with bits 5:4 3 (on) or
  0 (off)} and {0x33, v}: on, v is 1 for a `GL_LUMINANCE` or `GL_RGB` texture and 0 otherwise; off,
  the texture's own (1 under `GL_DECAL`, or for a format without alpha, INFERRED from its
  descriptor's bit 0, but `GL_INTENSITY`).
- **Binds** (u.lo 6D): `__ven_tctupdatetexregs`, which `__venTexturingON`, `__venDefRegTexImage`,
  `__glvenim_BindTextureEXT` and two others call, puts 0x30 into a texture's type while the table
  is on, and the enabled rule's v into the word after it (+0x2A8; INFERRED to be 0x418F's), and
  takes bits 5:4 out while it is off, so a texture bound under the table carries its mode.

glColorTableParameterSGI (the scales and biases) and the glGet forms write nothing to the pipe
themselves (CONFIRMED: no FIFO write in their code). **The HLE** keeps the table as for IRIS GL
(`hgl_tlwords`, `hgl_tlsend`:
[hle-irisgl.md](hle-irisgl.md#uhi-5d-1-word-texturing-off-uhi-9d-64-66) "u.hi 62"), and
`hgl_texreg` takes 0x0E as the texture's type and 0x33 as its no-alpha bit from the next
primitive, as the GEs write them. Checked offline by probe lut2 in ogl's tex3d cell (gt3
`172:23`): the table through u.hi 62 x 8 and u.hi 63, then enabled over `RGBA_8`, `GL_LUMINANCE`
(`I_12A_4`), `GL_RGB` (`RGB_5`) and `GL_LUMINANCE_ALPHA` (`IA_8`) textures, disabled, and an
`RGBA_8` bound with type 0x39: venice HLE equal to venice JIT but for 796 pixels' colour and 536
alpha planes under 16 / 4095 (the blends' rounding), `raster.c` equal to venice JIT in every pixel
and plane. No recorded session has a colour table; not live.

## glTexGen (u.lo AB, AC)

| Tag | Words | Call |
|---|---|---|
| u.lo AB | coord, pname, 4 floats | glTexGenfv / dv / iv (libGLcore sends floats; glTexGeniv's integers converted as they are) |
| u.lo AC | coord, pname, a float | glTexGenf / d / i |

The coordinate is S 0x2000, T 0x2001, R 0x2002 or Q 0x2003; the pname TEXTURE_GEN_MODE 0x2500,
OBJECT_PLANE 0x2501 or EYE_PLANE 0x2502; the modes EYE_LINEAR 0x2400, OBJECT_LINEAR 0x2401 and
SPHERE_MAP 0x2402. glEnable's TEXTURE_GEN_S-Q (0x0C60-0x0C63) turn the coordinates on.

**What the GEs do** (GE_OPENGL_TEXGEN, ge.u sub_FFEB0C48, read 2026-12-03): OpenGL's texgen is
IRIS GL's ([hle-irisgl.md](hle-irisgl.md#uhi-69-6a-texgen)) under GL's names, on the same state:
- **TEXTURE_GEN_MODE** sets the coordinate's routine from a table (0xFFF16610) by the mode:
  EYE_LINEAR takes TG_CONTOUR's, OBJECT_LINEAR TG_LINEAR's and SPHERE_MAP TG_SPHEREMAP's (S and T
  only: R's and Q's is GL_INVALID_ENUM). The mode arrives as a float, which the GEs truncate and use
  unchecked; libGLcore checks it in glTexGeni and glTexGenf alone. Modes 0x2403 and 1 changed
  nothing in venice JIT (CONFIRMED). Any mode outside the three is GL_INVALID_ENUM on 6.2 and 6.5.22
  and no error on 5.3, in the HLE too ([Errors](#errors)).
- **OBJECT_PLANE** is kept as given, the coordinate's own (the context's 0x00 + 16 c); **EYE_PLANE**
  is taken through the modelview current at the call into a place of its own (0x40 + 16 c), as GL
  says, **but scaled by |det M|**: sub_FFEA5748 builds the modelview's cofactors (2 x 2 minors,
  Laplace) with the determinant's sign, negated when it is negative, and divides by nothing;
  sub_FFEA5420 multiplies the plane by them. So p' = |det M| (p M^-1), GL's plane |det M| times
  over. IRIS GL's TG_CONTOUR calls the same two routines (GE_TEXGEN, sub_FFEB0460), and nothing
  else does.
- **The defaults** (the context's set-up): every coordinate EYE_LINEAR, both planes S (1, 0, 0, 0),
  T (0, 1, 0, 0), R and Q 0; all four off.
- **Errors** (u.lo AD's, kept for glGetError): GL_INVALID_ENUM for a coordinate or pname the GEs
  reject, and for the mode as above.
- **IRIS GL's planes are OpenGL's**: TG_LINEAR writes the object plane and TG_CONTOUR the eye plane
  (GE_TEXGEN_DEF), each in its place, so a mode set by either API takes the plane last given for it.
- **SPHERE_MAP's normal** is lighting's: N n as it is, 15 / s times as long after a glScalef
  ([Normals](#normals-the-normal-matrix)), and of unit length under GL_NORMALIZE. **But the GEs make
  only those normals of unit length that they would light**: a vertex goes into that list by a table
  (0x330C; 0xFFE6C684) which lighting's being switched on sets by the shade model, every vertex
  under GL_SMOOTH, the one that is lit under GL_FLAT (glShadeModel sets it too while lighting is
  on), and which stays when lighting goes off and when another context comes. CONFIRMED from the
  code and by injection of 120 triangles a state: before any program had switched lighting on, the
  sphere map took unlit normals as they were (6.2 and 6.5.22); after it was on once, of unit length;
  and under GL_FLAT only the last vertex's. The HLE makes every one of unit length, as GL and as a
  machine that has lit something smooth does (a difference kept).
- IRIX 5.3's glGetTexGen doesn't read this state; 6.2's does ([Readbacks](#readbacks-not-in-bt2)).

**The HLE** (`hgl_gltexgen`, `tg_eye`, `tgen` in `gfx/hlegl.asm`) does the same on
the CPU, a vertex at a time: the modes, planes and enables kept per coordinate where IRIS GL's
are; the eye plane as the GEs make it (the adjugate in single precision, its sign from the
determinant's, nothing divided); the generated s, t, r and q through the texture matrix, q divided
out a pixel at a time ([Texture coordinates](#texture-coordinates)).

**Checked** by injection into qt3's (GLQuake's) state, a textured quad each, venice JIT against the
HLE under the validation layer (every log empty): GL's defaults (s = x_eye, t = y_eye),
OBJECT_LINEAR (s = 2x + 1, t = 2y), OBJECT_LINEAR under a translated modelview, SPHERE_MAP with
normals leaning out, texgen's q (Q OBJECT_LINEAR (0, 0, 0, 2)); eye planes given under scale(2,
2, 1) (det 4: GL's s and t four times over in both), a translate and that scale, scale(-1, 1, 1),
rotate(30) and scale(-0.5, 1, 1), a projective modelview, a singular one (det 0: the adjugate, where
GL has no inverse), scale(0.5, 0.5, 0.5) (det 1/8) and a plane drawn under a later translate; the
errors (R and Q SPHERE_MAP, modes 0x2403 and 1, coordinate 0x2004, pname 0x2503: nothing changed in
either). Every quad is the JIT's within 33 / 4095, texture-coordinate precision: a quad given
texgen's default coordinates by glTexCoord2f differs from the JIT's exactly as much as the generated
one (2,455 pixels 16 / 4095 or more, at most 32). And the coordinates at the corners of random
triangles, taken from the planes venice JIT sends the rasterizer (2026-12-31, on 5.3, 6.2 and
6.5.22, 200 each of SPHERE_MAP, eye planes and object planes under random matrices, and as many
after glScalef): within 1/32 of the texture, as glTexCoord's own are, but for a few thin triangles,
which the vertex grid moves by more.

## Evaluators: u.hi B9, 0E, F2, u.lo 76, 39

| Tag | Words | Call |
|---|---|---|
| u.hi B9 | target, coordinates (1-4), order, u1, u2 | glMap1 (SGI's `cp_setup_evaluator1`); its points follow |
| u.hi 0E | target, coordinates, u order, v order, u1, u2, v1, v2 | glMap2 (`cp_setup_evaluator2`; IRIS GL's NURBS patches too: [hle-irisgl.md](hle-irisgl.md#evaluated-surfaces-uhi-0e-11-ulo-07-ulo-39-uhi-05)); its points follow |
| u.hi BF, 0F, 10, 11 | 1, 2, 3, 4 floats | a point (`cp_eval_data1f` .. `4f`), coordinates not given 0, w 1 |
| u.hi F2 | 1 a curve's or 2 a surface's, target | `cp_disable_evaluator`: that map off |
| u.lo 76 | u | glEvalCoord1f, and glEvalMesh1's and glEvalPoint1's (libGLcore's own u.lo 76s) |
| u.lo 39 | u, v | glEvalCoord2f, and glEvalMesh2's and glEvalPoint2's |

**The words** (libGLcore, CONFIRMED from its code, `sub_DB308D4` / `sub_DB30DA8`): the GEs hold
only the maps that are on. `__glvenim_EnableMap` sends a map when glEnable turns it on, glMap1 and
glMap2 send one at once when it is on already, and glDisable sends u.hi F2 when it leaves the
target no map on. The targets: 0 the vertex (MAP1/2_VERTEX_3 or _4: the coordinate count tells
them apart), 1 the texture coordinate (the highest TEXTURE_COORD_n on), 2 the colour (COLOR_4 in
RGBA mode, INDEX in colour-index mode), 3 the normal. A surface's points come with v fastest:
point (i, j), i along u and j along v, is the (j + v order x i)th sent (CONFIRMED by injection: a
2 x 3 patch over [0, 1] x [-1, 1] drew on that order's points and on none of the other three's).

**What the GEs do, and the HLE** (`hgl_evdef1`, `hgl_evdef`, `hgl_evdis`, `hgl_evpt1`-`4`,
`ev_eval`, `ev_attrs`, `ev_save`, `ev_restore`, `hgl_evc1`, `hgl_evc2`; u.hi 0E and u.lo 39 are IRIS
GL's NURBS' too):
- **A curve** is kept as a surface of v order 1 over v 0 .. 1, so both evaluate the same way: the
  Bernstein basis of the order's degree at ((u - u1) / (u2 - u1), (v - v1) / (v2 - v1)), with its
  derivatives for the partials. Orders past 8 aren't kept (8 x 8 points: `EV_MAXP`; GL's limit on
  the RealityEngine isn't read).
- **glEvalCoord** evaluates the texture-coordinate, colour and normal maps that are on, as the
  current texture coordinate (coordinates not given 0, q 1), colour (an index in colour-index mode)
  and normal, then sends the vertex map's point as a vertex of four coordinates (VERTEX_4's w
  kept). Nothing without a vertex map, as GL says.
- **The normal** of glEvalCoord2: under AUTO_NORMAL the partials' cross product, normalised (a
  rational map's from the projected point's partials); else the normal map's; else the current
  normal (CONFIRMED, probe ev2: the JIT's saddles lit by each). IRIS GL's NURBS always take the
  cross product.
- **The current values stay as they were**: an evaluated vertex's colour, normal and texture
  coordinate are its own, as GL says (CONFIRMED, probe ev1: the JIT's quad after a curve's colour
  map took the colour from before it), the material's colour put back too under COLOR_MATERIAL.

**Checked** (2026-12-04): gt3's eval1 cut venice JIT's pixel for pixel, its eval2 within 1/4095
([re-tests.md](../re-tests.md)); the probes ev1 (a curve's colour map on a line strip, then a quad
with no colour command: the HLE's line smooth, the JIT's flat, the JIT's known gap in
[Pixels](#pixels-the-vertex-grid-lines-points)) and ev2 (lit saddles without a normal map, with one,
under AUTO_NORMAL, with both, and a quad after the maps: every pixel the JIT's).

## Commands bt2 doesn't send

From libGLcore's code (CONFIRMED words); what the GEs do with them wasn't measured but where a
section says. Of these the HLE carries out u.lo 93, 9D, 9E, 9F / A0, A7 / A8, AB / AC, B3, BE, D4,
D7, DA, F2, F3-F8, F9 / FA, u.hi 4A, 62 / 63 and u.hi 8B ([Status](#status)):

| Tag | Words | Call |
|---|---|---|
| u.lo 93 | plane, a, b, c, d (floats from the doubles) | glClipPlane (plane 0x3000-0x3005); IRIS GL's `clipplane` sends the same with 0-5, and the GEs fix it in eye space at once (CONFIRMED for IRIS GL: hle-irisgl.md "User clip planes"); the HLE makes both |
| u.lo A7 / A8 | pname (0x0B61-0x0B66: INDEX, DENSITY, START, END, MODE, COLOR), 4 floats / ints | glFogf(v) / glFogi(v) (the scalar forms pad with zeros); the HLE draws fog with GL's equations, as hle-irisgl.md "Fog" (glEnable(FOG) 0x0B60): [glFog](#glfog-ulo-a7-a8) |
| u.lo AB / AC | coord (0x2000-0x2003 S, T, R, Q), pname (0x2500 MODE, 0x2501 OBJECT_PLANE, 0x2502 EYE_PLANE), 4 floats / coord, MODE, value | glTexGenfv / glTexGenf: [below](#gltexgen-ulo-ab-ac) |
| u.lo 9D | face, mode (0x1B00 POINT, 0x1B01 LINE, 0x1B02 FILL) | glPolygonMode: [above](#glpolygonmode-ulo-9d) |
| u.lo 9E | factor, pattern & 0xFFFF | glLineStipple |
| u.lo B3 / B4 | 33 / (9) | glPolygonStipple: [above](#glpolygonstipple-ulo-b3) |
| u.lo BE | flag & 0xFF | glEdgeFlag: [glPolygonMode](#glpolygonmode-ulo-9d) |
| u.lo BF | target (0x0C50-0x0C54), mode (0x1100-0x1102) | glHint: [above](#glhint-ulo-bf) |
| u.lo 86 | op (0x100-0x104), value | glAccum (the same tag as IRIS GL's `acbuf`): [above](#glaccum-ulo-86) |
| u.lo 97 | invert & 0xFF, value (a float), 0 | glSampleMaskSGIS: the GEs put round(value x 4 N) samples in the four sample masks (0x4180-0x4181) while SAMPLE_MASK_SGIS is on (CONFIRMED by injection, 2026-12-07: re-raster.md "Multisampling"); not carried out (venice HLE draws single-sampled) |
| u.lo 9F / A0 | mask / 0 | glPushAttrib / glPopAttrib (libGLcore keeps a copy; 0x504 on underflow): [above](#glpushattrib-and-glpopattrib-ulo-9f-a0) |
| u.lo F3-F8 | 2-4 floats / ints | glRasterPos2-4 f / i: [glRasterPos and glBitmap](#glrasterpos-and-glbitmap) |
| u.lo F9 / FA | x1, y1, x2, y2 floats / ints | glRect: [above](#glrect-ulo-f9-fa) |
| u.lo F2 | mode | glReadBuffer: [above](#ulo-f2-1-word-glreadbuffer) |
| u.hi 4A | factor (a float) | glPolygonOffsetEXT (IRIS GL's `displacepolygon` too) |
| u.lo 39 / 76, u.hi B9 / 0E / F2 | | evaluators (glEvalCoord, glMap1 / 2, glEnableMap) |
| 3-way only | | `gldrawArrays*`, `glvarray_*` (glDrawArraysEXT, glArrayElementEXT), then u.lo 08 |
| u.hi 21 | 5: {0x8013, target, mode, 0, 0} or {0x801C-0x8023, value, 0, 0, 0} | IRIX 6.2's convolution parameters: CONVOLUTION_BORDER_MODE_EXT of a target (gt3 and gt6 send 0x8011 and 0x8012, CONVOLUTION_2D and SEPARABLE_2D, REDUCE_EXT), the POST_CONVOLUTION scales and biases (CONFIRMED 2026-12-23, `omf st`; gt3 and gt6 send the defaults alone); the scales and biases kept for glGet, nothing drawn by them |
| u.hi 7C, 84, 86-8B, 8E-95, A4, F6, FF | | pixel paths (glDrawPixels, glReadPixels, glCopyPixels, glPixelZoom, convolution ...: opengl.md; [glDrawPixels](#gldrawpixels-and-glpixelzoom-uhi-8b-8a-84), [Readbacks](#readbacks-not-in-bt2)) |
| u.lo 6D, u.hi 5D, 64-67, 9D, u.lo D4 / D7 / DA | | textures (`TexturingON`, `__venLoadRegTex*`): [glTexEnv, glTexParameter and glTexImage2D](#gltexenv-gltexparameter-and-glteximage2d-ulo-d4-d7-da) |
| u.hi 62 / 63, u.hi 9D 0x0E / 0x33 | 32 / 1 (0x100), 2 each | glColorTableSGI (`GL_TEXTURE_COLOR_TABLE_SGI`) and glEnable / glDisable of it: [SGI_texture_color_table](#sgi_texture_color_table-uhi-62-63-uhi-9d) |

## bt2's frame

```
make-current  u.hi 37 {1}; u.hi 50 {255.0}; u.lo BD; u.hi 4F; u.hi 4E; u.hi 44; u.hi 3E; u.lo 9A; u.lo 95;
              u.lo A4; u.lo 91; u.lo C8
set-up        { mode 2: load I; mode 1: load I; glLightfv(i, POSITION / SPOT_DIRECTION) } x 3;
              light colours, spot exponent / cutoff; glEnable(LIGHT3); glClearStencil(0)
frame start   mode 1: load I; mode 2: load I; mode 1: mult glFrustum's matrix; mult a look-at; translate;
              glClear(COLOR | DEPTH); glLoadName ...   [the rest is display-list replay: in-band records,
              begins and ends as tagged stores]
floor         normal (0,0,1); LIGHTING, LIGHT0-2 (LIGHT3 stays on throughout); materials; CULL_FACE;
              20 x { u.lo 5C; (glTexCoord2f, glVertex2f) x 42; u.lo 08 }
shadows       3 x { push; rotate; glColorMask(one channel); DEPTH_TEST off; glColor3f(.0625);
              u.lo 60; glVertex3f x 20 (a teardrop); u.lo 08; glColorMask(1,1,1,1); pop }
pools         3 x { LIGHTING, LIGHT4 (and LIGHT3); diffuse, specular 0; glColorMaterial(F&B, AMBIENT) on;
              glBlendFunc(ONE, ONE) on; 20 x { u.lo 5F; (glColor4f(c,0,0,c), glVertex3f) x 42; u.lo 08 } }
cones         3 x { DEPTH_TEST, LIGHTING, two-sided; back / front materials; NORMALIZE;
              glScalef(.25, .15, .15); u.lo 5F of (normal, vertex, vertex) x 21; normal; u.lo 5C (a cap) }
through glass STENCIL_TEST; glClear(STENCIL); stencil ALWAYS 1 / REPLACE; glColorMask(0,0,0,0);
              u.lo 60 (a disc where the sphere is); glColorMask(1,1,1,1); stencil NOTEQUAL 0 / KEEP;
              a wider projection; floor, shadows, pools again
sphere        glBlendFunc(ONE_MINUS_SRC_ALPHA, SRC_ALPHA); LIGHTING; glColorMaterial(F&B, DIFFUSE) on;
              u.lo AD {0x500} x 2; LIGHT0-2;
              20 x { u.lo 5F; (glColor4f(1,1,1,a), glNormal3f, glVertex3f) x 42; u.lo 08 }
end           disables; u.hi 72 {0}; [kernel: context switch, p.hi 37 {1}, p.hi 1E, p.hi 1F]
```

## What shad62 and shadow62 add

**They are IRIS GL programs**: IRIX 6.2's shad ("Fast Shadows", re-cp.md) on IRIS GL's `libgl.so`.
Their commands are IRIS GL's (`bgntmesh` u.lo 05 and `swaptmesh` 09, `n3f` u.lo 19, `lmdef` u.lo 4B,
`lmbind` u.hi 32 / 34 / 36, the viewport u.hi 2E / 2F, `gl_loadbanks` u.hi A2, `getmatrix` /
`getvmatrix` u.hi 6E / 6F, `texgen` u.hi 69 / 6A ...), none of OpenGL's. So they belong to
hle-irisgl.md's scope. What they send that hle-irisgl.md doesn't cover:

| Tag | Words | shad62 / shadow62 | Meaning |
|---|---|---|---|
| u.hi 60 | 26 | 1 / 3 | `texdef2d` with `TX_FRAMEBUFFER_SRC`: a frame-buffer rectangle (shad: its depth, after `readsource(SRC_ZBUFFER)`) copied into texture memory (OpenGL's glCopyTexSubImage2DEXT sends the same: [above](#glcopyteximage2dext-and-glcopytexsubimage2dext-uhi-60-then-uhi-ff)); the words, the CP's and GEs' path and what the raster stage makes are in re-cp.md "Frame buffer to texture memory", re-raster.md and irix-fixes.md |
| u.hi 83 | 5 | 159 / 161 | not sent by the program: the GEs feed it to the CP (the copy's rows, X's copies); the HLE never sees it as a command to carry out |
| u.hi 4A | 1 | 2 / 6 | `displacepolygon` (a float: shad sends 1.0 and 0.0); OpenGL's glPolygonOffsetEXT sends the same tag |
| p.hi 37 | 3 (6.2's `cp.u`) | 3 / 3 | as above ([p.hi 37](#phi-37-the-bank-on-display-the-kernels)) |

shad's other commands are hle-irisgl.md's (and re-hle.md's readbacks). The HLE has the raster
stage make the frame-buffer copy, from the frame buffer's depths into the texture, as it makes a
colour copy (raster.asm `raster_gl_tcopy`; re-raster.md "Colour copies"; hle-irisgl.md "shad's
shadow maps").

## Differences between the JIT and OpenGL

INFERRED from the injections; each is marked in its section. The HLE takes GL's side but where
said:
1. **glScalef and normals**: the GEs leave the normal matrix alone for scale(2, 1, 1)-like factors
   and scale normals by 15 / s otherwise, a slip of SGI's
   ([Normals](#normals-the-normal-matrix)). The HLE does the same.
2. **glDrawBuffer(FRONT_AND_BACK)** blends and logic-ops both buffers with the front one's pixel,
   where GL means each with its own ([glDrawBuffer](#ulo-f1-1-word-gldrawbuffer)). The HLE does the
   same.
3. **Specular and spot powers** are the GE's tables, within 0.02 (specular) and 0.3% (spot) of
   pow (hle-irisgl.md "The GEs' powers"); the HLE keeps GL's pow, of the GEs' integer exponents,
   and a cutoff of 180 is no spot only with an exponent of 0, as the GEs' (Ty, 2026-11-28:
   re-hle.md "The GEs' powers").
4. **Colour conversions** of glColor b / s and glNormal b: c / 127 and c / 32767 where GL says
   (2c + 1) / (2^n - 1); negative colours aren't clamped. Here the HLE takes the GEs' side
   (`hgl_glcolx`, `hgl_n3i`), and clamps negative colours at the end, as GL.
5. **glRect under GL_FLAT with lighting** is unlit in the JIT, though the same GL_POLYGON is lit
   ([glRect](#glrect-ulo-f9-fa)). The HLE lights it.
6. **glDrawPixels under GL_UNPACK_SWAP_BYTES**: both draw the CP's swap, each word's bytes reversed,
   not GL's (unsigned shorts with R and G exchanged and B showing the alpha): the hardware's result
   as far as SGI's ide and libGLcore show it
   ([glDrawPixels](#gldrawpixels-and-glpixelzoom-uhi-8b-8a-84)).

Four more, which are ge.u's or `cp.u`'s own arithmetic rather than the model's,
and where the HLE takes the GEs' side (a program sees what the RealityEngine draws and answers):

7. **EYE_PLANE** is GL's plane times |det M| ([glTexGen](#gltexgen-ulo-ab-ac)), IRIS GL's
   TG_CONTOUR too.
8. **A directional light is never a spot** ([The equation](#the-equation)).
9. **glGetTexGen** answers GL's defaults whatever glTexGen set
   ([Readbacks](#readbacks-not-in-bt2)): IRIX 5.3's GEs. IRIX 6.2's answer the state as set, the
   eye plane as the GEs keep it (rule 7; ogl's texgen: S's eye plane (2, 0, 0, 0.5) given under a 20
   degree turn comes back (1.879, 0.684, 0, 0.5); probe tg62), and so does venice HLE. Its y and w
   are a float's last bit above the GEs' (0.684040308 and 0.5 against venice JIT's 0.684040248 and
   0.49999997): the HLE's is the correctly rounded plane, the GEs' a bit low (the order of their
   float operations: INFERRED).
10. **glMateriali, glLighti and glLightModeli** convert every value by the release's rule, not
    GL's: IRIX 5.3 normalises them all, 918 and 6.2 none ([The commands](#the-commands)).

Three in feedback mode, where the HLE takes GL's side
([re-pick.md](../re-pick.md#differences-the-hle-keeps)):

11. **The texture coordinate** fed back is stale words in the JIT, texturing on or off.
12. **glBitmap's move**: the JIT moves the raster position only on the GE that took the bitmap, so
    two bitmaps in a row are fed back at one place. The HLE moves it, as GL says.
13. **The raster position before any glRasterPos** has a stale z in the JIT (-1.166e-10); the HLE's
    is GL's 0.

Two in copies and accumulation, where the HLE takes the GEs' side:

14. **glCopyPixels under a negative zoom** is placed as GL places it but not mirrored: the GEs take
    source pixel w - 1 - i at step i ([u.hi 89](#uhi-89-glcopypixels)).
15. **glAccum's negative values** are 0 to the GEs, so GL_ADD of -0.05 does nothing
    ([glAccum](#glaccum-ulo-86)).

Three of the microcode's own, where the HLE takes GL's side:

16. **Bitmaps after the raster position has passed the window's right edge** aren't drawn until the
    next glRasterPos ([glBitmap](#glrasterpos-and-glbitmap)).
17. **The stencil read as bytes** is (S & 15) x 16 on the Onyx, and as GL_SHORT or GL_INT loses its
    top bit on every machine ([glReadPixels](#glreadpixels-uhi-87-86-ff)).
18. **COLOR_MATERIAL** in colour-index mode, and its EMISSION on the back of a two-sided triangle
    ([COLOR_MATERIAL](#color_material-ulo-56-and-ulo-98-0x0b57)).

What the HLE must not "fix", because the GEs do it on purpose (or GL says so):
- the light's ambient term: IRIS GL's outside attenuation and spot, OpenGL's put right in part ([The
  ambient of a near light](#the-ambient-of-a-near-light));
- glScalef's normals, 15 times too long ([Normals](#normals-the-normal-matrix));
- glFogiv's colour, whose 1 is full ([glFog](#glfog-ulo-a7-a8));
- OpenGL's x / y clipping and vertex grid (each differing from IRIS GL's);
- GL_POLYGON's flat colour from v0, a quad strip's from v(2i + 3) on both triangles;
- shininess 0 = full specular (OpenGL), COLOR_MATERIAL's unclamped colour;
- depth stored only with the test on.

## Word counts and cmd_table

- **bt2:** every command of its GL era (66 tags, from line 16479) has `cmd_table`'s count or is
  `W_TAG` by design (u.lo BD and p.hi 37, whose counts differ by version: the release's count,
  re-hle.md "The pairs the HLE knows"; X's u.lo E2; p.hi FD). CONFIRMED (a script over the cmdseq).
- **libGLcore's senders and display-list records** (the in-band counts: every `__glvenlc_*` header
  and its word count, 97 tags) match `cmd_table` too. **u.lo 39** (glEvalCoord2f, glEvalPoint2) is
  2 words from every sender (`__glvenlc_EvalCoord2f` writes {0x39, s, t}; `__glvenim_EvalPoint2` two
  stores on either branch; CONFIRMED, code); the senders' static scan saw "1 2 ~3", which made it
  `W_TAG`, and in a display list W_TAG would swallow the rest of the in-band block, so `cmd_table`
  takes 2 (`hlecmds.py`'s OVERRIDE).
- u.lo AD is 1 (`__glven_dlerror`: {0xAD, error}).
- **The readbacks** no trace has: u.hi E2, E8, ED and EE 1 word, u.lo 7C, 7D and 7E 3, from their
  senders ([Readbacks](#readbacks-not-in-bt2); CONFIRMED, code), now in `cmd_table` through
  `tools/re/hlecmds.py`'s EXTRA (u.hi 91 and 93, 2 each, were already there from the senders'
  scan). A program waits after each, so a wrong count would hang it.

## Open questions

- **The readbacks' values as the GEs send them** (no trace has an OpenGL readback; the HLE's
  layouts are libGLcore's, [Readbacks](#readbacks-not-in-bt2)): whether glFinish's answer carries
  more than the flag, and the precision of what they keep.
- **p.hi 37's word 2** in IRIX 6.x.
- **u.lo BD** from patch 0918 on: a word 0 of 0, which leaves the window drawn in as it was, isn't
  told apart by the HLE (every recorded one is 1). And the GEs set the draw and read buffer back to
  BACK or FRONT at each, where the HLE keeps the program's: whether libGLcore sends glDrawBuffer's
  mode again after it wasn't looked at.
- **Kept for glGet and not carried out** by the HLE (2026-12-23): convolution, its scales and
  biases, the colour matrix on pixels with its own, and INTERLACE_SGIX (GE context + 0x1484:
  0xFFEABA58). Nor does it add a polygon's offset to the depths it returns in feedback mode, which
  6.5.22's GEs do (0xFFEC4F50, 0xFFEC50B8). Of the programs seen only those of OpenGL Shader 3.1 use
  one of them, the colour matrix, for glCopyPixels
  ([irix-software.md](../irix-software.md#sgis-opengl-toolkits-on-a-realityengine)). A plain copy
  goes as u.hi 89, which has no matrix on the GEs either (CONFIRMED: venice JIT's GEs pass the
  pixels on as they are); one under the alpha test the library makes as a glReadPixels and a
  glDrawPixels (u.hi 87, u.hi 8A), and there the HLE lacks the matrix.
- **The stencil ref and mask** above 8 bits in what is drawn; INCR / DECR's clamping (GL's,
  assumed).
- **The alpha test** at 12 bits in the HLE ([glAlphaFunc](#ulo-9a-2-words-glalphafunc)); the logic
  op in a colour-index window.
- **The accumulation buffer**: how the hardware holds OpenGL's values (the GEs scale GL_ACCUM and
  GL_LOAD by 16 and GL_ADD by 4096, not GL_RETURN), what OpenGL's return program does (a word
  shorter than IRIS GL's), and its storage ([glAccum](#glaccum-ulo-86); re-raster.md "The
  accumulation buffer").
- **Right and auxiliary buffers**: the HLE keeps none ([glDrawBuffer](#ulo-f1-1-word-gldrawbuffer)),
  and the raster models have two colour buffers, whatever the window has. Nor is a stereo picture
  shown: the stereo video formats aren't modelled
  ([re-display.md](../re-display.md#video-formats-vof)).
- **Not measured**: fog (the HLE's f between two of the GEs' table's entries, the JIT's an entry
  alone: gt3's fog cells, below), clip planes, polygon stipple, line stipple, smooth points and
  lines, polygon offset (but by injection: [Polygon offset](#polygon-offset-uhi-2b-irix-62)),
  accumulation, vertex arrays and texturing (none is in bt2); gt3 (2026-12-04) has the RealityEngine
  tests' cells for glCopyPixels, the evaluators, the pixel maps and the reads
  ([re-tests.md](../re-tests.md)).
- **gt3's fog cells** (fog_fastest, fog_nicest): 310 pixels each differ visibly between venice HLE's
  fog and venice JIT's, all just past 16/4095. Both use the GEs' 512-entry table; the HLE
  interpolates between its entries (FITTED to SGI's images: hle-irisgl.md "Fog"), the JIT and the
  model take an entry alone (re-raster.md "Fog"), so the JIT's fog steps where the HLE's is smooth.
  Which the hardware does with a fragment between two entries is open; the model and the JIT keep an
  entry alone (Ty, 2026-12-04: no fitted interpolation in them).
- **glDrawPixels**: whether the hardware's unpacker reads the order word (register 0x61, u.hi 8B's
  word 10) and word 15's pad as re-cp.md's INFERRED rules do (they give every format of libGLcore's
  tables as GL defines it), and whether a swapped image of shorts or bytes really comes out with its
  components moved, as the CP's swap mode and libGLcore's code say ([re-cp.md](../re-cp.md) "The
  unpacker"). Also open: u.hi 88, glCopyPixels' float path (gt6's pix
  77 has 8; not carried out); a depth image's depths under a glDepthRange other than (0, 1)
  ([above](#uhi-8a-the-float-path)).
- **glReadPixels**: whether MAP_COLOR applies to reads as to draws, and the order of the
  transfer's scale and bias against the conversion ([glReadPixels](#glreadpixels-uhi-87-86-ff);
  ge.u's depth floats and venice JIT's depth and stencil reads settled 2026-12-08:
  [re-raster.md](../re-raster.md#depth-and-stencil-reads)).
- **glPushAttrib / glPopAttrib**: what is drawn under a stack more than one deep (no recording of a
  program that pushes: the 6.2 desktop's panels do).
- **glRect under flat lighting**: whether the hardware's GEs light GE 0x168's vertices.
- **GL_POLYGON past 12 vertices** under glPolygonMode LINE: which more edges the GEs hide.
- **glIndex past u.hi 50's clamp**: the third vertex of each three, which ge.u gives [0x351C]
  (1.0, INFERRED) in the JIT; the HLE clamps it ([Colours](#colours)). Negative indexes.
- **Which calls** made bt2's two GL_INVALID_ENUM records.

## Sources

In order of authority:
1. **libGLcore.so** (`/usr/gfx/arch/IP7RE/libGLcore.so`, IRIX 5.3), read in an IDA database
   (`libGLcore_IP7RE.idb`, Ty's `venice_map_t` / `venice_fifo_t` naming the tags), dumped from a
   copy ([How this was found](#how-this-was-found)). Every word layout above comes from the code
   that stores it (`__glvenim_*`: immediate calls; `__glvenlc_*` / `__glvenle_*`: display-list
   compile and execute).
2. **bt2's command sequence**, `build/re/hle/cmdseq/bt2.txt` (the words each CP handler took, in-band
   commands marked), from its GL era (line 16479, the context's make-current) to its swap (33823).
3. **What the JIT does with them.** Commands injected into bt2's state in the reference model
   (`repipe --inject` at bt2's first u.lo 5C, cmdseq 16668), read as in hle-irisgl.md: the drawing
   GE's vertex table, `rerast --polys`, the passthroughs (`rerast --pt`) and whole frame buffers.
   "JIT" in this page means this result, not the hardware.
4. **ge.u** in IDA 8.3 (Ty's `i860xp` module, `tools/re/ida/coff_dump.idc`), only where an injection
   left a question: the glEnable switch, glScalef's normal update, glViewport; texgen's eye planes,
   GE_LIGHT's flags, glReadBuffer and glGetTexGen.

The HLE's side: `gfx/hlegl.asm`'s OpenGL section, `gfx/hle.asm` (the readbacks, u.hi 5F),
`gfx/shaders/gl.vert` and `gl.frag`; its checks are [re-hle.md](../re-hle.md)'s.

SGI's names: the microcode report, `build/re/ucode_versions/REPORT.md` (Appendix A for the CP
commands, Appendix B for the GE commands, both INFERRED), and IRIX 6.0 `gl_dev`'s
`usr/include/VENICE/` (`gecmds.h`, `ge_g.h`, `ge_mpg.h`; copies in
`build/re/ucode_versions/include_VENICE_1101386936/`, not in git).

### How this was found

1. **libGLcore's listing.** The database `libGLcore_IP7RE.idb` copied to a scratch directory (IDA's
   window may hold the original's unpacked files), then from Git Bash with
   `PYTHONPATH='ROOT\tools\re\ida\pyshim'` (ROOT: this repository's folder): `idat.exe -A -Lida.log
   "-SROOT/tools/re/ida/idadis.py OUT/libGLcore.dis" libGLcore_IP7RE.idb` (and `idastructs.py` for
   `venice_fifo_t`). Data tables (`mmode_to_mmode`, `depthfunc_to_zfunc`, `sm_to_sm`) through a
   small IDAPython script printing a name's words (`ida_names.py`). The listing and structs are kept
   in `build/re/hle/ogl/ida/` (not in git); in `build/re/hle/ogl/scripts/`, `fn.py NAME` prints a
   function from it, `lclist.py` lists every display-list record with its count against `cmd_table`,
   `cmdcmp.py` the immediate senders' counts.
2. **ge.u** (`build/re/ucode/ge.u`, copied): `idat.exe -A -pi860xp -oge_u.idb
   "-SROOT/tools/re/ida/coff_dump.idc OUT/ge_u sweep" ge.u` gives `ge_u.lst` (also in
   `build/re/hle/ogl/ida/`). The glEnable switch is `sub_FFEEE280` / `sub_FFEEEC88`, glScalef's
   handler 0xFFE7005C (GE command 0xA8, `GE_SCALE`), glViewport's `sub_FFEF2410` (0x544,
   `GE_OPENGL_VIEWPORT`).
3. **bt2 as GL calls:** `python tools/re/gltrace.py build/re/hle/cmdseq/bt2.txt` (the names come out
   as tags without the cmdmap scans; the words and GL enums are right).
4. **Injection** (`build/re/hle/ogl/scripts/oinj.py`, on copies of `repipe.exe` / `rerast.exe` in
   `../bin`): `repipe build/re/bt2.mpgtrace - --inject 1 script --tag 0x5c --rast X.rast [--whole]`,
   before bt2's first u.lo 5C (cmdseq 16668: the CP idle, lighting on with lights 0-2, culling on,
   the depth test off, the projection loaded, the modelview the identity). Most scripts reset what
   they need (identity matrices, lighting or culling off). Read as hle-irisgl.md does: the vertex
   table ("vtx" lines: words 0-3 the object vertex, 8 / 9 window x / y plus a bias, 10 clip z, 11
   1/w, 24-27 RGBA x 4095), `rerast --polys` (triangles in raster coordinates), `rerast --pt` (the
   passthroughs written), and whole frame buffers (`--whole`, `rerast X.rast x.png fb.bin`, diffed
   against an empty script's: bands 0 / 1 the colour buffers, 2 depth (R low, G high) and stencil (B)).
   A whole replay to that point takes about a second. The scripts: `prim.py`, `cull.py`, `lines.py`
   (primitives), `snap.py`, `snap2.py` (the grid), `colour.py`, `attr.py`, `attr2.py` (attributes),
   `depth.py`, `frag1.py`-`frag4.py`, `clip2.py`, `bd.py` (viewport, clipping, scissor, clears, draw
   buffers, p.hi 37, alpha test, masks, u.lo BD), `olight.py` and `l1.py`-`l9.py` (lighting),
   `irisscale.py`, `irisamb.py` (the same two questions in ep4's IRIS GL state, through
   `build/re/hle/gl/scripts/hinj.py`).
