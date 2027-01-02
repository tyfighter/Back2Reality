# IRIS GL's commands, word by word

What every FIFO command an IRIS GL program sends means, for [venice HLE](../re-hle.md): each
command's words, which `libgl.so` call sends it, the state it sets or uses, what reaches the pixels,
and what the HLE does with it (`gfx/hlegl.asm`; `gfx/shaders/gl.vert`, `gl.frag`). It is the IRIS GL
counterpart of [hle-x.md](hle-x.md) (the X server's commands) and [hle-opengl.md](hle-opengl.md)
(OpenGL's). The first targets were electropaint (`ep4`), buttonfly (`click6`) and ideas (`ideas1`);
td_sf (a session by hand), shad62 and shadow62 (IRIX 6.2's shad), and the recordings rec6 (perfly),
rec8 (powerflip), rec10 (chess), recc1 and recc2 (the Crimson) brought the rest. The host protocol
(contexts, swaps, colormaps) is [re-hle.md](../re-hle.md)'s and only referred to.

Labels: **CONFIRMED** means the code and the traces or an injection agree. **INFERRED** means it
follows from the code or the JIT's output but nothing checked the rule as such. **GUESS** is
labelled. "JIT" means what the reference model does with a command ([Sources](#sources)): what
the HLE is compared with, not the hardware.

## Status

As of 2027-01-01.
- **Carried out** (`gfx/hlegl.asm`, as GL records, Fills, Image and Edge records):
  - the matrices, their stacks and the normal matrix, under `scale` as GE_SCALE changes it
    ([Normals](#normals-the-normal-matrix)); every primitive, split and flat-shaded as the GEs do,
    with [concave polygons](#concave-polygons), [old-style ones](#old-style-polygons-ulo-52) and
    their outlines, [`curveit`](#curves-uhi-1f-1-word-n-curveit), moves and draws, evaluated (NURBS)
    surfaces, the [short, integer and double forms](#the-short-integer-and-double-forms), [round
    multisampled points](#uhi-07-1-word-round-multisampled-points) and [fast
    spheres](#fast-spheres-uhi-cc-d4-d3);
  - colour index and RGB with the GEs' rounding, the index's [write
    mask](#write-masks-ulo-82-uhi-00-ulo-83-ulo-84) and
    [clamp](#uhi-37-1-word-colour-mode-then-uhi-50-1-word-the-clamp); lighting, two-sided, with
    lmcolor and the rule for which vertices are lit ([The equation](#the-equation); the powers pow:
    [The GEs' powers](#the-ges-powers)), in colour index by the GEs' three paths ([Colour-index
    lighting](#colour-index-lighting));
  - the depth test, blending, the alpha test, `logicop`, the RGB write mask, the stencil and
    `sclear` ([u.lo 85](#ulo-85-3-words-clear)); the polygon pattern, anchored to the window ([u.hi
    7A, 7B](#uhi-7a-7b-setpattern)); line stipple by the GEs' count; fog by the GEs' tables
    ([Fog](#fog-uhi-54-uhi-53-fogvertex)) and [depth cueing](#depth-cueing-uhi-51-52); `polymode`;
    user clip planes; every aliased line as the RE's band and `subpixel(FALSE)`'s pixel centres
    ([Pixels](#pixels-fill-lines-points)); smoothing and multisampling
    ([re-hle.md](../re-hle.md#multisampling));
  - textures: downloads, binds, the texture matrix, [texgen](#uhi-69-6a-texgen), clamps, W x H, the
    environment colour, sharpen, detail and bicubic filters, lookup tables ([u.hi 62 to
    67](#uhi-5d-1-word-texturing-off-uhi-9d-64-66)), component select ([u.lo
    6D](#ulo-6d-30-words-bind-a-texture)), shadow textures with their LEQUAL and bicubic filters,
    copies of the depth or a colour buffer into texture memory ([u.hi
    60](#shads-shadow-maps-uhi-60-uhi-4a-shadow-textures-irix-62)), `displacepolygon`;
  - text, as fragments wherever a flat glyph isn't enough ([Text](#text-and-the-raster-position)),
    and [the character position](#the-character-position); `writeRGB`, `writepixels`, `rectwrite`
    ([u.hi 7E](#uhi-7e-rectwrite)), `lrectwrite` in `pixmode`'s formats, types and sizes ([u.hi
    8B](#uhi-8b-lrectwrite)), under `pixeltransfer` ([u.hi 8A](#uhi-8a-the-float-path)) and
    `pixelmap` ([u.hi 94 and 95](#uhi-94-and-95-pixelmap)), zoomed by `rectzoom` ([u.hi
    84](#uhi-84-rectzoom)); `rectcopy` ([u.hi 89](#uhi-89-then-uhi-ff-rectcopy));
  - the draw buffers; PUPDRAW, OVERDRAW and UNDERDRAW, each in its own planes ([The draw
    modes](#the-draw-modes-pupdraw-overdraw-underdraw)); the accumulation buffer; picking, feedback
    mode, `passthrough` and libgl's `bbox2` ([re-pick.md](../re-pick.md)), lit colours fed back
    unlit;
  - the readbacks ([re-hle.md](../re-hle.md#readbacks)), `readpixels` and `readRGB` ([u.hi 81 and
    82](#uhi-81-and-82-then-uhi-ff-readpixels-readrgb)), `getscrbox` ([u.hi
    A1](#uhi-a1-1-word-getscrbox)), and `lrectread` from the bank that `readsource` names, the depth
    too, at the window's origin, in the context's pixel mode, by the kernel's DMA too ([u.hi
    87](#uhi-87-then-uhi-ff-lrectread)).
- **Not carried out**: `resetls` (u.hi 3D: no effect on the GEs' count seen); lit colours in
  feedback mode; CURSORDRAW (nothing drawn); PM_SHIFT and PM_ADD24; on the float path the 12-bit
  types, `convolve`, `hgram` and `minmax` ([u.hi 8A](#uhi-8a-the-float-path)); the ImageVision
  Library's hidden buffers ([u.hi 40](#uhi-40-1-word-ildraw)); 3D textures (`texdef3d`: no trace has
  one; OpenGL's are carried out, [hle-opengl.md](hle-opengl.md#3d-textures)); the texture unit's
  registers (u.hi 9D) but 0x0E, 0x10, 0x17-0x27, 0x2D-0x2F and 0x33; glyphs taller than 28 rows; the
  commands in [Word counts](#word-counts-and-cmd_table)'s last table (each is logged once and taken
  to the next tagged store).
- **Checked** against venice JIT on recorded sessions and live
  ([re-hle.md](../re-hle.md#results-offline)), by igl's tests and, for what no recorded session uses
  (sharpen, detail and bicubic textures, lookup tables, component select, the bicubic shadow maps
  and much else), by injected probes ([re-tests.md](../re-tests.md#injected-probes)).

## Conventions

- **Words** are 32 bits. Floats are IEEE singles. libgl sends a float with `swc1` (its bits),
  integers with `sw`.
- **How the words arrive.** Two kinds of sender:
  - plain stores: a tagged store, then data stores (state commands);
  - **3-way blocks** (every vertex, normal, colour and texture-coordinate command, and
    `loadmatrix` / `multmatrix` / `cp_texturing` (u.lo 6D, SGI's name: INFERRED, below) through
    `gl_tway_addr_16` / `_30`): libgl stores 0 to 0x3000, then two halfword marks into the user's
    own array; the MPG fetches the array's words between the marks into the FIFO. The first mark
    carries the tag and the count minus 1 in its low 7 bits (`__GLv2f`: 0x0A01, two words;
    `__GLc4f`: 0x1E03, four). The HLE sees an ordinary tagged command either way.
  - **IRIS GL sends nothing in-band** (CONFIRMED: no u.lo / u.hi command in the three traces has
    the in-band flag). Every command starts with a tagged store.
- **Junk words.** `bgn*` and `end*` store whatever `$t6` holds (`__GLbgnpolygon`: `sw $t6, 0x4020`):
  ignore the word (ep4 has 0x72, 1, 0x10012080). `pushmatrix`, `popmatrix`, `beginstring` and u.hi
  0B, the graphics-info readback libgl sends at its start (SGI's `cp_get_graphics_info`, INFERRED),
  store 0xDEADBEEF.
- **Coordinate spaces.**
  - object -> eye: the modelview (or the single) matrix; -> clip: the projection matrix;
  - clip -> NDC: divide by w;
  - NDC -> window: the viewport (u.hi 2E), window coordinates with the window's lower left
    pixel at (0, 0);
  - window -> raster: plus the window's origin, which the kernel sends in p.hi 1D (`xorg << 16 |
    yorg`, [re-raster.md](../re-raster.md#clip-ids-obscured-gl-windows)). Raster row 0 is the
    bottom of the 1280 x 1024 screen. Pixel (i, j) covers [i, i + 1) x [j, j + 1); its centre is
    (i + 1/2, j + 1/2).
  - IRIS GL's own convention (`ortho2(-0.5, w - 0.5, -0.5, h - 0.5)`, which every program here
    loads first) puts pixel i's centre at object coordinate i.
- **Matrices** are row-major with row vectors, IRIS GL's `Matrix[4][4]`: words 0-3 are row 0,
  words 12-14 the translation, words 3, 7, 11 the w column; a point is v' = v M. This is the same
  memory layout as OpenGL's column-major matrices.
- **SGI's names.** This page names commands by tag and by libgl's call. SGI's own names for the
  tags (`cp_mmode`, `cp_loadmatrix` ...: RealityEngine2's `gl/fcg_xcpcmds.h`, reached through RE2,
  so INFERRED) are in the microcode report's Appendix A (`build/re/ucode_versions/REPORT.md`, not
  in git), and GE commands are named by SGI's `gecmds.h`, carried to IRIX 5.3's and 6.2's `ge.u`
  along matched routines (the report's Appendix B: INFERRED;
  [re-hle.md](../re-hle.md#microcode-versions)). Where this page had a name of its own for a
  command, SGI's is given with it.

## The state the commands share

The GEs keep it per context, in the context's GE state bank; the light save and restore carry the
CP's own state, not this ([re-hle.md](../re-hle.md#what-the-ges-tell-the-host), "Banks"). The HLE
keeps it on the CPU, a copy a bank (`gfx/hlegl.asm`).

| State | Set by | Used by |
|---|---|---|
| matrix mode; projection, modelview, texture and single matrices, each a stack; the normal matrix | u.lo 8B, 6B, 6C, 8C, 8D, 8E, 8F, u.hi 27-29 | vertices, normals, light positions (u.hi 34), texture coordinates, the raster position |
| current colour (RGBA floats), current index | u.lo 1A, 1B, 1E, 22, 23, 24 (and the 3-way variants) | vertices (unlit), clears, text |
| current normal; current texture coordinate | u.lo 19; u.lo 31 | vertices |
| colour mode and clamp | u.hi 37, u.hi 50 | colour commands, drawing |
| shading; backface / frontface; concave | u.lo 94; u.hi 38; u.hi 39 | primitives |
| viewport (left, right, bottom, top), depth range words; screen mask | u.hi 2E; u.hi 2F | vertices; the scissor, clears |
| subpixel; nmode | u.hi 3A; u.hi 24 | vertex positions; normals |
| line width, point size, line style, polygon pattern | u.lo A9, u.lo AA, u.hi 78/79/3D, u.hi 7A/7B | lines, points, polygons |
| depth test, function, write mask; write masks; blend factors; logic op; alpha function | u.hi 3E, u.lo 95, u.lo 83, u.lo 82, u.hi 00, u.hi 41, u.hi 43, u.hi 46 | every pixel |
| draw buffers, read buffer | u.hi A2 | every pixel, clears, reads |
| lighting: front / back material, lights 0-7 (bound, positions in eye space), lighting model, lmcolor mode, on / off | u.lo 4B, 4C, u.hi 34, 35, 36, 33, u.lo 4D, u.hi 32 | vertices with normals |
| a colour since the last normal | u.lo 1A, 1B, 1E, 22, 25, in colour-index mode 23 and 24 (set); u.lo 19, 26 (clear) | lit or unlit vertices under LMC_COLOR ([Which vertices are lit](#which-vertices-are-lit)) |
| texture memory; the bound texture's registers; texturing off | u.hi 5E; u.lo 6D; u.hi 5D | textured primitives |
| texgen: each coordinate's mode, plane and on / off | u.hi 6A, u.hi 69 | vertices' texture coordinates |
| the current graphics position, with its colour | u.hi 13-1E, `bgnpoint`'s vertices | draws (u.hi 15 / 16 / 19 / 1A) |
| the raster (character) position, and whether it is valid | u.hi 73, u.hi 77, u.hi 7F, u.hi 81 / 82; moved with u.hi 2E and p.hi 1D | text (u.hi 75), pixel rows (u.hi 7F, 81, 82), `getcpos` |
| the window: origin, size, obscured, clip ID | p.hi 1D (the kernel, at every validation) | every raster coordinate and pixel |

**Defaults.** Most programs send their state at `winopen` and `gconfig` (ep4 16968-17052, click6
16648-16775, ideas1 16356-16477); what one doesn't send is what the GEs give a new program's
context ([below](#a-new-programs-context)), which the HLE's `reset` stands for. Look at a trace
before relying on a default.

### A new program's context

The kernel sends **p.hi 13** (SGI's `cp_init_context`; 1 word: 1 IRIS GL, 0 OpenGL) 136 bytes
before a new program's activation (p.hi 16 0x12345678; recc1, ov2, dm1). The CP sends the GEs
command 4, `GE_INIT_CONTEXT` (0918 ge.u `sub_FFE8D4F8`): `sub_FFE9EFE0` clears the whole context
block (a bzero of [0x3860], 0x7548 bytes) but for four words (+0x6B98, +0x6CC8 .. +0x6CD0: GUESS,
the window the kernel validated), keeps word == 0 at +0x6D60, and its callees set the defaults;
`sub_FFE9F4E0` sets the GEs' flags word [0x3310] to 0x02082001 for IRIS GL and 0x80001 for OpenGL,
and 0x2000 is the bit `GE_SUBPIXEL` (`sub_FFEAF5C8`) sets for `subpixel(0)`: an IRIS GL program
starts on pixel centres, IRIS GL's default (0x02000000, which GE_COLORMODE sets with bit 0 in an
IRIS GL context's colour-index mode, is its colour-index lighting's per-light 1 - T: [Colour-index
lighting](#colour-index-lighting)). The CP's light-context flags go back to POLYSMOOTH alone (every
new context's first light context in recc1 has FLAGSRC 8, after contexts with 0x18 and 0x98).
CONFIRMED by injection into click6's state (the JIT, 2026-12-02): `shademodel(FLAT)`, p.hi 13 and a
new context, then a triangle of three colours: Gouraud; without the p.hi 13, flat.

What a new program finds reset, then:
- **texgen and the texture matrix**: shad leaves texgen on and its shadow maps' texture matrix;
  perfly, next in the bank (recc1), sends neither and the JIT draws its wheels' rims from their
  own coordinates.
- **The matrix mode**: recc2's mandel opens its window in the bank powerflip left in MVIEWING under
  a perspective projection, sends no `mmode`, loads an ortho matrix for its 100 x 100 viewport and
  writes its rows with `cmov` and `writepixels`; the JIT puts them in the window.
- **The shade model**: dm1's bongo sends no `shademodel` after newton's FLAT and is Gouraud in the
  JIT.
- **subpixel**: FALSE for IRIS GL, as above (dm1's bongo, which never sends it: its lines' steps
  are the JIT's only so).
- **The character position**: valid before any `cmov`, in the window's lower left pixel in a bank's
  first context, and some 12032 pixels left of that and below it in every later one
  ([The character position](#the-character-position)).

`hgl_initctx` gives the bank `reset`'s state (identity matrices, MSINGLE, Gouraud, texgen off and
the rest of its defaults), clears the rest of the block (select mode, clip planes, evaluators),
keeps the window (p.hi 1D's), and sets the subpixel mode by the word.

**A new context without p.hi 13** keeps its bank's state (`hgl_newctx`): the activation, GE
command 0x20 (`GE_ACT_CONTEXT`), tests its word only for zero. ov2's popups are drawn in such
contexts: every `getcolor` after one answers the bank's last `color()`, 26 times, and the popup is
drawn with the matrix the bank's last context loaded (resetting the matrices there cost 1,400 of
its popup pixels).

**An OpenGL context** gets GL's defaults at its first OpenGL command ([hle-opengl.md](hle-opengl.md)
"Make-current").

## Summary

Counts are the CP's (`repipe --cmdseq`), and equal `gfx/hle.asm`'s `cmd_table` for every GL-era
command of the three traces ([Word counts](#word-counts-and-cmd_table)). The move / draw, texgen
and u.hi 7F rows are td_sf's: none of them is in the three targets. The other rows that name a
trace came with it; their counts are `cmd_table`'s.

| Tag | Words | IRIS GL call(s) (libgl) | Does |
|---|---|---|---|
| u.lo 01 / 02 / 03 / 04 / 05 / 06 | 1 (junk) | `bgnpoint`, `bgnline`, `bgnclosedline`, `bgnpolygon`, `bgntmesh`, `bgnqstrip`; `pnt*`, `rect*`, `sbox*` | begin a primitive |
| u.lo 07 | 1 (0xDEADBEEF) | `gl_x_bgntmesh`, `gl_x_bgnqstrip`, `gl_x_surfmesh` (NURBS; recc2) | an evaluated mesh begins ([below](#evaluated-surfaces-uhi-0e-11-ulo-07-ulo-39-uhi-05)) |
| u.lo 08 | 1 (junk) | `end*`, `pnt*`, `rect*`, `polf*`, `pclos` | end it: draw |
| u.lo 09 | 1 | `swaptmesh` | toggle which kept vertex the next replaces ([Primitives](#primitives-ulo-01-06-begin-ulo-08-end-ulo-09-swaptmesh)) |
| u.lo 0A / 0C / 0F / 11 / 14 / 16 | 2 / 2 / 3 / 3 / 4 / 4 | `v2f`, `v2i`, `v3f`, `v3i`, `v4f`, `v4i` (and `pnt2` ...) | a vertex |
| u.lo 19 | 3 | `n3f`, `normal` | current normal |
| u.lo 1A / 1B / 1E | 3 / 3 / 4 | `c3f`; `c3i`, `RGBcolor`; `c4f` | current RGB(A) colour |
| u.lo 22 / 23 / 24 | 1 | `cpack`; `color`; `colorf` | packed colour; colour index |
| u.lo 25 / 26 | 7 | `gl_n_c3f` / `gl_n_n3f`, libgl's display-list player (rec8; td_sf) | a colour or a normal, and a vertex ([Vertex commands](#vertex-commands)) |
| u.lo 31 | 2 | `t2f` | current texture coordinate |
| u.lo 39 | 2 | `gl_x_s2ftmesh`, `s2fqstrip`, `s2foutline` (recc2) | an (s, t) for the GEs to evaluate: a vertex |
| u.lo 4B / 4C | 18 | `lmbind(MATERIAL / BACKMATERIAL)`, `lmdef` of the bound one | front / back material |
| u.lo 4D | 1 | `lmcolor` | which material colour `c*` commands replace |
| u.lo 4E / 4F, 50 / 51 | 3 | `pdr*`, `rpdr*` (`polf*`, `splf*`) | a filled polygon's next point ([move, draw](#uhi-13-1e-move-draw-and-the-current-graphics-position)) |
| u.lo 52 | 1 (0xDEADBEEF) | `rectf`, `sboxf`, `polf`, `splf`, `pclos` while glcompat's `GLC_OLDPOLYGON` is on, its default (libgl's wstate + 0x88; ov2, newtoy, dm1) | end it: the triangles, then the outline ([Old-style polygons](#old-style-polygons-ulo-52)) |
| u.lo 6B / 6C | 16 | `loadmatrix` / `multmatrix` (3-way) | load / multiply the current matrix |
| u.lo 6D | 30 | `texbind` (`gl_dotexturing`, 3-way) | bind a texture: its registers |
| u.lo 82 / 83 / 84 | 1 | `writemask`; `zwritemask`; `swritemask` | write masks |
| u.lo 85 | 3 | `clear`, `zclear`, `sclear`, `czclear` | clear |
| u.lo 86 | 2 | `acbuf` (rec8) | the accumulation buffer, ge.u's weights, nothing without u.hi 4E's buffer ([re-hle.md](../re-hle.md) "The accumulation buffer") |
| u.lo 8B | 1 | `mmode` | matrix mode |
| u.lo 8C / 8D | 3 | `translate` / `scale` | multiply the current matrix |
| u.lo 8E / 8F | 1 (0xDEADBEEF) | `pushmatrix` / `popmatrix` | the current mode's stack |
| u.lo 93 | 5 | `clipplane(i, CP_DEFINE, params)` (recc2) | a user clip plane ([above](#user-clip-planes-ulo-93-5-words-uhi-30-2-words)) |
| u.lo 94 | 1 | `shademodel` | FLAT 0 / GOURAUD 1 |
| u.lo 95 | 1 | `zfunction` | depth compare |
| u.lo 96 | 4 | `blendcolor` | blend constant |
| u.lo A9 / AA | 1 | `linewidth(f)` / `pntsize(f)` | width / size, a float |
| u.lo B7 / B8 / B9 / BA | 1 | `initnames` (`gselect`, `pick`), `loadname`, `pushname`, `popname` (rec10) | picking's name stack ([re-pick.md](../re-pick.md#venice-hle-2026-11-28)) |
| u.hi 00 | 1 | `RGBwritemask`, `wmpack` | RGB write mask |
| u.hi 04 | 1 | the start (`RE_FOG_MODE`) | fog mode |
| u.hi 05 | 1 (0xDEADBEEF) | `gl_x_endsurf` (recc2) | an evaluated surface ends |
| u.hi 0B | 1 (0xDEADBEEF) | the start | graphics info: a readback (the HLE answers 1) |
| u.hi 0E / 0F / 10 / 11 | 8 / 2 / 3 / 4 | `gl_x_surfpts` (recc2) | a Bezier patch; its points |
| u.hi 13 / 14, 15 / 16 | 3 | `move*`, `draw*`, `poly*` (floats / integers) | move the current graphics position; a line from it ([below](#uhi-13-1e-move-draw-and-the-current-graphics-position)) |
| u.hi 17 / 18, 19 / 1A; 1B-1E | 3 | `rmv*`, `rdr*`; `pmv*`, `rpmv*` | the same, relative; a filled polygon's first point |
| u.hi 24 | 1 | `nmode` | normal renormalisation |
| u.hi 27 / 28 / 29 | 1 | `rot`, `rotate`, `gl_rotatex/y/z` | rotate about x / y / z |
| u.hi 2E | 7 | `viewport`, `lsetdepth`, `setdepth`, `reshapeviewport`, `popviewport` | viewport and depth range |
| u.hi 2F | 4 | `viewport`, `scrmask` | the screen mask (scissor) |
| u.hi 30 | 2 | `clipplane(i, CP_ON / CP_OFF)` (recc2) | a user clip plane on / off |
| u.hi 32 / 33 / 34 / 35 / 36 | 1 / 1 / 17 / 1 / 8 | `lmbind` | lighting on / off; unbind the back material; bind / unbind a light; the lighting model |
| u.hi 37 + u.hi 50 | 1 + 1 | `cmode`, `RGBmode` (`gl_pipecmode`, `gl_pipeRGBmode`) | colour mode; colour clamp |
| u.hi 38 | 2 | `backface`, `frontface` | culling |
| u.hi 39 / 3A | 1 | `concave` / `subpixel` | |
| u.hi 3C | 1 | `polymode` (td_sf, hle6) | surfaces as their edges or vertices ([Primitives](#primitives-ulo-01-06-begin-ulo-08-end-ulo-09-swaptmesh)) |
| u.hi 3D / 78 / 79 | 1 / 2 / 1 | `setlinestyle`, `lsrepeat`, `resetls` | line stipple |
| u.hi 3E (+ u.hi 41 before it) | 5 | `zbuffer` (`gl_zbuffer_resolve`) | depth test on / off |
| u.hi 40 | 1 | `ildraw` (imgview) | the hidden buffer drawn into, 0 the window ([below](#uhi-40-1-word-ildraw)) |
| u.hi 41 | 2 | `blendfunction` | blend factors |
| u.hi 43 / 46 | 1 / 2 | `logicop` / `afunction` | |
| u.hi 44 / 4B / 4E / 4F | 7 / 3 / 1 / 1 | `gconfig` | multisample, aux planes, accumulation, pixel layout |
| u.hi 48 / 49 | 1 | `feedback` / `endfeedback` (1 / 0); `gselect`, `pick` (2) / `endselect`, `endpick` (0) (rec10) | feedback mode ([re-pick.md](../re-pick.md#feedback-and-opengls-selection-2026-12-03)); select mode ([re-pick.md](../re-pick.md#venice-hle-2026-11-28)) |
| u.hi 98 / 08 / 09 | 1 | `passthrough`; libgl's `bbox2`: `cp_start_rdata` / `cp_finish_rdata` | feedback's words ([re-pick.md](../re-pick.md#the-modes)) |
| u.hi 4A | 1 | `displacepolygon` (shadow62) | a polygon's depth moved ([shad's shadow maps](#shads-shadow-maps-uhi-60-uhi-4a-shadow-textures-irix-62)) |
| u.hi 4C | 2 | `stencil` | the stencil test (`hgl_stencil`) |
| u.hi 51 / 52 | 1 / 8 | `depthcue` / `lRGBrange`, `lshaderange` | depth cueing ([below](#depth-cueing-uhi-51-52)) |
| u.hi 53 / 54 | 1 / 6 | `fogvertex` (td_sf) | fog on / off; its definition ([Fog](#fog-uhi-54-uhi-53-fogvertex)) |
| u.hi 5D | 1 | `gl_notexturing` | texturing off |
| u.hi 5E | 12 + data | texture downloads | words into texture memory |
| u.hi 60 | 26 | `texdef2d` with `TX_FRAMEBUFFER_SRC` (shad62, shadow62), `fbsubtexload` | a copy of the depth or a colour buffer into texture memory, done at u.hi FF ([shad's shadow maps](#shads-shadow-maps-uhi-60-uhi-4a-shadow-textures-irix-62)) |
| u.hi 62 / 63 | 32 / 1 | `gl_tlutbind` | the texture lookup table and its send to the raster ([below](#uhi-5d-1-word-texturing-off-uhi-9d-64-66)) |
| u.hi 64 / 66 | 32 / 1 | `gl_dotexturing` | sharpen's table and its send to the raster (u.hi 65 / 67 detail's: [below](#uhi-5d-1-word-texturing-off-uhi-9d-64-66)) |
| u.hi 69 / 6A | 2 / 6 | `texgen` | a texture coordinate generated: on / off; its mode and plane ([below](#uhi-69-6a-texgen)) |
| u.hi 6B | 1 | `getcolor`, `gRGBcolor` | a readback: the current index or colour |
| u.hi 6C / 6D / 6E / 6F / 70 / 71 | 1 | `getgpos`, `getcpos`, `getmatrix` (shad62), `getvmatrix` (td_sf), `getpmatrix`, `gettmatrix` (6C, 6D, 70 and 71 store 0xDEADBEEF) | readbacks ([re-hle.md](../re-hle.md#readbacks)) |
| u.hi 72 | 1 (0) | `swapbuffers`, `finish`, `gsync` | pipe flush |
| u.hi 73 | 4 | `cmov*` | raster position |
| u.hi 75 / 76 / 77 | 19 / 1 / 2 | `charstr`, `lcharstr` | one character / begin / end a string |
| u.hi 7A / 7B | 1 / 32 | `setpattern` | polygon pattern |
| u.hi 7C | 2 | `pixmode` | ([hle-x.md](hle-x.md#uhi-7c-2-words-pixmode)) |
| u.hi 7E | 10 + data | `rectwrite` | 16-bit pixels in a rectangle ([below](#uhi-7e-rectwrite)) |
| u.hi 7F | 8 + data | `writeRGB`, `writepixels` | a row of pixels at the character position ([below](#uhi-7f-writergb-writepixels)) |
| u.hi 81 / 82 (+ u.hi FF) | 2 | `readpixels`, `readRGB` | a readback: a row of pixels from the character position ([below](#uhi-81-and-82-then-uhi-ff-readpixels-readrgb)) |
| u.hi 89 (+ u.hi FF) | 8 | `rectcopy` | a copy in the window ([below](#uhi-89-then-uhi-ff-rectcopy)) |
| u.hi 8A | 19 + data | `lrectwrite` under `pixeltransfer`, or of floats (imgview) | an image, each component through a scale and a bias ([below](#uhi-8a-the-float-path)) |
| u.hi 8B | 16 + data | `lrectwrite` | an image ([below](#uhi-8b-lrectwrite)) |
| u.hi 8F | 2 | `pixeltransfer` (imgview) | a scale or a bias of u.hi 8A's, or its maps on ([below](#uhi-8a-the-float-path)) |
| u.hi 94 / 95 | 2 / 32 | `pixelmap` | a table for u.hi 8A's maps / its values ([below](#uhi-94-and-95-pixelmap)) |
| u.hi 9D | 2 | `gl_init_texturing_hw`, `gl_dotexturing`, `tevdef` | a texture-unit register |
| u.hi A1 | 1 (1.0) | `getscrbox` | a readback: the clip box ([below](#uhi-a1-1-word-getscrbox)) |
| u.hi A2 | 8 | `gl_loadbanks` (`frontbuffer`, `backbuffer`, `zdraw`, `readsource`, `swapbuffers`, `drawmode`) | draw and read buffers |

## The transformation

### u.lo 8B (1 word): mmode

| Word | Meaning |
|---|---|
| 0 | MSINGLE 0, MPROJECTION 1, MVIEWING 2, MTEXTURE 3 (`glconsts.h`) |

- Matrix commands act on the current mode's matrix and stack. In MSINGLE one matrix does the
  whole transform; otherwise a vertex is v MV P (CONFIRMED by injection: a projection that halves
  x and a modelview translation of 0.25 moved a vertex 80 pixels of 640, not 160).
- **Switching into or out of MSINGLE resets the matrices to identity.** CONFIRMED by injection:
  with P = scale 0.5 and MV = translate 0.25, `mmode(0)` drew untransformed, and `mmode(2)` after
  it drew untransformed too; a matrix loaded in MSINGLE was gone after `mmode(2)`. libgl calls
  `gl_init_matrixstack` for its own copy in exactly these two cases (`gl_i_mmode`).
- Switching between 1, 2 and 3 keeps every matrix (CONFIRMED).

### u.lo 6B (16 words): loadmatrix; u.lo 6C (16 words): multmatrix

| Word | Meaning |
|---|---|
| 0-15 | the matrix, row-major, row vectors: words 12-14 translate |

- **6B** replaces the current matrix; **6C** makes it A M, so A applies to the vertex first
  (CONFIRMED by injection: words 12, 13 = 0.25, 0.125 moved a vertex by (160, 64) pixels; words 3,
  7 changed w; a multiplied scale applied before an earlier translate).
- **libgl's projection path** (`gl_i_loadmatrix`): in MSINGLE and MPROJECTION, it calls a helper
  (`loc_F182F80`) that may return a "pre-correction" matrix; if it does, libgl sends that as u.lo
  6B and the user's matrix as u.lo 6C (`gl_multprecmat`). In the corpus the helper returned none:
  every `loadmatrix` is one u.lo 6B. INFERRED; the HLE needs nothing special, it just runs both.
- ep4 17797 (MPROJECTION): `3.73205 0 0 0 / 0 3.73205 0 0 / 0 0 -1 -1 / 0 0 -0.02 0`, a
  perspective with the far plane at infinity. click6 16727: `ortho2(-0.5, 799.5, -0.5, 799.5)`.

### u.lo 8C, u.lo 8D (3 words): translate, scale; u.hi 27 / 28 / 29 (1 word): rotate

| Command | Words |
|---|---|
| 8C | x, y, z (floats) |
| 8D | x, y, z scale factors (floats) |
| 27 / 28 / 29 | the angle in **degrees**, a float, about x / y / z |

- Each makes M = C M (applied to the vertex before the existing transform; CONFIRMED by
  injection for all five, including `translate(.5); scale(.5)` against the other order).
- **Angles.** `rot(a, axis)` sends a as is; `rotate(a, axis)` (Angle, tenths of a degree) sends
  a x 0.1 (`gl_i_rotate`: `cvt.s.w` then a multiply by the constant 0.1 at 0xF10E550). ep4's
  u.hi 29 words are 57.1, 57.2 ...: degrees.
- **Sense:** right-handed, counter-clockwise looking down the axis (CONFIRMED by injection):
  `rotatez(90)` took (0.5, 0) to (0, 0.5); `rotatex(90)` took (0, 0, 0.5) to (0, -0.5, 0);
  `rotatey(90)` took (0, 0, 0.5) to (0.5, 0, 0). As row-vector matrices:
  x: y' = y c - z s, z' = y s + z c; y: x' = x c + z s, z' = -x s + z c; z: x' = x c - y s,
  y' = x s + y c.
- **scale changes the normal matrix as ge.u's GE_SCALE does**: not when the scale is uniform and
  positive, nor when the factors' bit patterns share no bit, else N times diag(1/sx, 1/sy, 1/sz)
  ([Normals](#normals-the-normal-matrix)).

### u.lo 8E / u.lo 8F (1 word, 0xDEADBEEF): pushmatrix / popmatrix

- Push copies the current mode's matrix onto its stack; pop restores it (CONFIRMED by injection:
  push, translate, pop drew untransformed). The normal matrix goes with the modelview (CONFIRMED:
  a `diag(2, 1, 1)` pushed, replaced and popped renormalised normals again).
- **Depth: 32** (CONFIRMED in MVIEWING: 32 nested push / translate / pop came back to the
  identity; with 33 or 34 the next triangle was garbled or not drawn). ep4 nests 2 deep, ideas1 3.
  MSINGLE's is as deep; MPROJECTION's and MTEXTURE's hold 2 (CONFIRMED by injection on 5.3 and 6.2,
  2027-01-01: getmatrix, getpmatrix and gettmatrix after every pop). A push onto a full stack and a
  pop of the last matrix change nothing, and no call of IRIS GL's tells of them.

### Normals: the normal matrix

Measured by injection (diffuse lighting from +x, the lit colour read from the vertex table):

| Modelview set by | Normal (1, 0, 1)/sqrt2 lit | Normal (0.5, 0, 0) lit | Reading |
|---|---|---|---|
| identity | 0.7071 | 0.5 | not renormalised |
| `rotatez(90)`, or the same by u.lo 6B | rotated | | normals rotate |
| u.lo 6B or 6C `diag(2, 1, 1)` | 0.4472 | 1.0 | inverse transpose, renormalised |
| u.lo 6B `diag(.5, .5, .5)` or `diag(2, 2, 2)`, u.lo 6C `diag(.5, .5, .5)` | 0.7071 | 0.5 | a uniform scale leaves normals alone |
| u.lo 6B 2 x `rotatez(45)` | rotated, length kept ((0.5, -0.5, 0) lit 0.7071) | | a scaled rotation only rotates |
| u.lo 8D `scale(2, 1, 1)` or `scale(.5, .5, .5)` | 0.7071 | 0.5 | **these scales don't change normals** (no common bit; uniform: below) |
| u.lo 8C translate | | | nothing |
| u.hi 24 `nmode(NNORMALIZE)` = 1, any of these | 0.7071 | 1.0 | always renormalised |

**What the GEs do**, and the HLE with them: they keep a 3 x 3 normal matrix N beside the modelview.
u.lo 6B sets N to the inverse transpose of the matrix's upper 3 x 3, the rotations multiply it in
the same order as the modelview, u.lo 8C leaves it alone. **u.lo 8D** multiplies it by diag(1/sx,
1/sy, 1/sz), 15 times over, as ge.u's GE_SCALE (0xFFE7005C) does
([hle-opengl.md](hle-opengl.md#normals-the-normal-matrix)), but leaves it when the scale is uniform
and positive (ctx + 0x6BC0 is 0 in IRIS GL's contexts) or when (sx & sy & sz) << 1 is 0 on the
floats' bit patterns, meant for a zero factor, true for scale(2, 1, 1) too (CONFIRMED on 6.2 by
injection, probe nm1: scale(0.2, 0.64, 1.0) drew igl's dome as diag(0.2, 0.64, 1.0) by multmatrix
does, scale(0.25, 1.0, 2.0) left it; the HLE: `hgl_scale`). **u.lo 6C sets N to the inverse
transpose of the product's upper 3 x 3**, not N times the new matrix's: the two differ when the new
matrix is projective, which mixes the translation before it into the 3 x 3 (INFERRED from click6,
below). **When a normal is made of unit length** (CONFIRMED 2026-12-31 from 5.3's code and by 1,200
random scale commands each on 5.3 + 918 and 6.2; the HLE's `n_rule`): u.lo 6B and 6C sort the
modelview's upper 3 x 3 (sub_FFE6EED8: its columns' squares and products, within 2^-12 of the
first's square). A rotation is N as it is and a uniform scale of one is taken out of N; anything
else marks the context (sub_FFEA6358, the byte 0x3212), and then every normal is made of unit
length, as under `nmode(NNORMALIZE)`. **A u.lo 8D that changes N marks it too, whatever comes out**:
after scale(-1, -1, -1), or a stretch and its opposite, normals are of unit length until the next
load or multmatrix. Push and pop keep the mark with the matrix. ideas1 relies on the uniform rule:
it lights tubes drawn under `scale(0.1, 0.1, 0.1)` (19835) with unit normals; scaled by the inverse
transpose they would be 10 long and saturate.

### u.hi 2E (7 words): the viewport and the depth range

| Word | Meaning |
|---|---|
| 0 | 1.0; 0.0 while wstate + 0x840 = 1, which `gselect` tests (GUESS: pick / select mode). No effect on x, y or z (CONFIRMED by injection) |
| 1, 2 | left, right: window pixels, inclusive, as floats |
| 3, 4 | bottom, top: the same |
| 5 | (far - near) / 2 |
| 6 | (far + near + 1) / 2 |

- **Senders.** `viewport(l, r, b, t)` (`gl_g_viewport` -> `gl_do_viewport`) sends u.hi 2E and then
  u.hi 2F with the same rectangle. `lsetdepth(near, far)` / `setdepth` (`sub_F1C6954`) compute
  words 5 and 6 in double and send u.hi 2E again (u.hi 2F not). With `gl_zrangemap` set,
  `lsetdepth` first rescales its arguments (`sub_F1C6A50`).
- **x and y** (CONFIRMED by injection: viewport 100..299 x 50..149, and click6's window at
  (240, 112)):

      raster x = xorg + left   + (x_ndc + 1) (right - left + 1) / 2
      raster y = yorg + bottom + (y_ndc + 1) (top - bottom + 1) / 2

  NDC -1 is the left edge of pixel `left`, +1 the right edge of pixel `right`. The character
  position moves with the viewport ([The character position](#the-character-position)).
- **The vertex grid** (CONFIRMED by injection, with u.hi 3A `subpixel(1)`, which every target
  sends): each window coordinate is moved to **(floor(16 (v - 1/2048)) + 1/2) / 16**, the middle of
  a 1/16-pixel cell, the cell below when v is on a grid line (640.0 -> 639.96875, 640.01 ->
  640.03125) or less than 1/2048 pixel past it. Whole coordinates under `ortho2` lie on the lines
  but for a rounding, which the margin takes out: x_ndc -0.9 under a 1280 viewport is 64.000015, and
  its corner is at 63.96875 (probe qdi1, read from the raster words). The margin is CONFIRMED
  2026-12-31: of 400 line ends and 400 corners of triangles within 3/1024 pixel of a line, x and y,
  `subpixel(1)` and `subpixel(0)`, those up to 0.487 / 1024 past it went below and those from 0.500
  / 1024 above (probes vg1, vgd1). INFERRED, as [The character position](#the-character-position)
  has it: a place is kept with 10 bits of fraction, from a viewport's centre 1/1024 too low, and
  rounding does the rest. With `subpixel(0)`: to the centre of the pixel containing it by the same
  rule, floor(v - 1/2048) + 1/2, a hair low (640.0 -> 639.499, 640.01 -> 640.499), a line's edges
  set a little outside both end centres so both end pixels draw (2026-12-02). gl.vert applies either
  snap to get the JIT's edges, `hlegl.asm vgrid` the cells for what the processor counts and feeds
  back: subpixel(0)'s (the record's flag 0x8000: the centres, with a line's ends nudged out; a
  triangle's vertices 1/256 pixel below and left of the centres, the hair as far as the rasterizer
  resolves it, and smooth and multisampled shapes' the GEs' own 1/1024. With the vertices on the
  centres, Vulkan's rule gave dm1's newton's block's lowest row to the face below it, where the
  JIT's is the front face's: the hair gives the JIT's, for points' vertices and lines' bands'
  corners too: [re-hle.md](../re-hle.md) "GL draws", Ties). OpenGL's grid rounds the other way on a
  grid line, with a margin of 3/2048 ([hle-opengl.md](hle-opengl.md) "Pixels: the vertex grid,
  lines, points"). gl.vert snaps the window coordinates as the GEs make them, (x_ndc + 1) w / 2 + x
  from the record's viewport and the clip coordinates, not the screen's NDC (whose w / 1280 isn't
  exact): gt3's 64-pixel cells had vertices on a pixel's edge snapped 1/16 pixel the wrong way,
  their depth planes tilted (2^21 at a corner) and detail's texels a step off.
- **z** (CONFIRMED by injection, with the depth test on; the GE sends no depth plane with it off):
  the depth plane register 0x21 holds 4096 (z_ndc w5 + w6) exactly, for every w5, w6 tried, and
  the stored depth is its integer part ([re-raster.md](../re-raster.md#depth-z)):

      depth = floor(z_ndc * word5 + word6)        (signed 32-bit)

  In the frame buffer's depth band that is R = bits 15:0, G = bits 31:16 (B the stencil, A the
  clip ID: `tools/re/fbcmp.py`). The depth plane is computed through the snapped vertices, so a
  sloped plane's steps differ from the unsnapped ones by the snap (327,360 against 327,680 a
  pixel on a 12.8-pixel triangle).

- **The default range.** Every program here leaves the `winopen` default: words
  0x4EFF7FF0 0xCA7FDFFE = 2143287296.0, -4192255.5, so near = 0x80001000 and far = 0x7F800000:
  z_ndc -1 stores -2147479552, +1 stores 2139095040 (CONFIRMED by injection). ep4 sets the range
  0..0x7FFFFF (words 4194303.5, 4194304.0, from 17804 on) but never enables the depth test.
- **Clipping** (CONFIRMED by injection, full frame buffers):
  - z is clipped to -w <= z <= w (a quad from z -2 to +2 kept its middle half);
  - which also clips w <= 0 (a triangle with one vertex at w = -1 drew the part with w > 0, out
    to the screen's edge);
  - **x and y are not clipped to the viewport**: a quad from NDC -1.5 to 1.5 drew 1.5 times the
    viewport, and one from -20 to 20 the whole screen. Only the scissor (u.hi 2F) and the window
    bound them. The HLE: gl.vert maps NDC to raster pixels itself and hands Vulkan clip
    coordinates over the whole screen (vk.asm's viewport is the screen), so x and y meet only the
    scissor and the screen's edge; z is clipped as the GEs clip it.

### u.hi 2F (4 words): the screen mask (scissor)

| Word | Meaning |
|---|---|
| 0, 1 | left, bottom: window pixels, integers |
| 2, 3 | right, top: inclusive |

- `viewport` sends it with the viewport's rectangle; `scrmask(l, r, b, t)` (`gl_g_scrmask`) sends
  it alone. ep4 17029: {0, 0, 0x4FF, 0x3FF}.
- It bounds every pixel drawn: primitives, clears, text (CONFIRMED). The GE clamps it to the
  window: a mask of (-100, -100)..(2000, 2000) in click6's 800 x 800 window drew exactly the
  window (CONFIRMED, triangles and clears). It reaches the raster as Scissor1 / Scissor2
  (0x45 / 0x4D).
- An obscured window's pixels are further limited to its clip ID (p.hi 1D;
  [re-raster.md](../re-raster.md#clip-ids-obscured-gl-windows)). ep4 is obscured until 18427 (its
  window, at raster (8, -3), 995 x 995, under the bottom edge), then full screen.

### u.hi A1 (1 word): getscrbox

IRIS GL's `getscrbox(left, right, bottom, top)` sends u.hi A1 {1.0} and takes four floats from the
rdata page, words 1-4 in the arguments' order, each truncated (CONFIRMED: libgl of IRIX 5.3 and 6.5;
6.2's INFERRED the same). The GEs answer with the box they clip to, in the window's pixels,
inclusive (CONFIRMED: GE_GETSCRBOX, IRIX 5.3's `sub_FFEB00B8`, 6.2's `sub_FFEA5D88`, 6.5.22's
`sub_FFEA5D68`, and the routine that makes the box, 5.3's `sub_FFEA8290` and 6.5.22's
`sub_FFEA1278`; probes sb1-sb3):

- **The box** is the screen mask (u.hi 2F) cut to the window and then to the screen. It isn't drawn
  tight round what a program drew: libgl's `scrbox` sends the RealityEngine nothing. SGI's manual
  pages allow a box larger than that (scrbox(3G), getscrbox(3G), IRIX 3.3), but not what follows: a
  program that asks after `scrbox(SB_RESET)`, with nothing drawn, should get a left past the right.
- **Nothing left** (a mask inside out, an empty window, or a box wholly off the screen): the answer
  is W, W - 2, H, H - 2 less the window's origin, where W x H is the screen: the pixel past the
  screen's last, and the one before its last.
- **HLE:** `hgl_scrbox` (gfx/hlegl.asm), from gfx/hle.asm's `h_getscrbox`.

### User clip planes: u.lo 93 (5 words), u.hi 30 (2 words)

| Command | Words | Call |
|---|---|---|
| u.lo 93 | i (0-5), a, b, c, d (floats) | `clipplane(i, CP_DEFINE, params)`; OpenGL's `glClipPlane` sends it with 0x3000 + i ([hle-opengl.md](hle-opengl.md)) |
| u.hi 30 | on (1.0 or 0, a float), i | `clipplane(i, CP_ON / CP_OFF)`; OpenGL's is `glEnable(GL_CLIP_PLANE0 + i)` |

- **The plane is fixed in eye space by the modelview current at its definition**, as GL's
  (p_eye = p MV^-1), and a vertex is kept where p_eye . v_eye >= 0 (CONFIRMED by injection through
  the model, 2026-11-28, ep4's state: x >= 0 defined under `translate(0.05, 0, 0)` and a triangle
  drawn without it cut at x = 0.05; defined without it and the triangle drawn under it, the cut
  stayed where it was. Each cut matched a polygon cut by hand at that x).
- recc2's projtex (Projected Textures) defines two at its start, under MVIEWING's identity, and
  turns them on around the passes that lay down and light its projector's pool: the projector's
  near and far planes (q >= 10 and q <= 2500 of its texture matrix) written as eye-space planes,
  though its texgen gives world coordinates. Near the left wall's front the eye-space near plane
  lets through points with q down to -6.3, behind the projector.
- The HLE (`hgl_clipdef`, `hgl_clipon`): the eye-space plane from the modelview's inverse transpose
  (affine; GUESS for a projective modelview), each record carrying its planes in its own object
  space (gfx.inc's clip-plane block), gl.vert a distance a vertex, gl.frag dropping a pixel where
  any is below 0, or in a multisampled window the samples behind it (`clip_mask`: the distance at
  each sample's place, as the samples smooth the GEs' cut; probe uc1). Without them projtex's light
  is projected backwards over the half of the room behind the projector.
- **The clipped polygon's colours** (OPEN in the HLE): the GEs clip a primitive into new vertices
  and snap them like any other, under `subpixel(FALSE)` to the pixel, keeping the colour of the
  point on the plane. So the clipped polygon's planes tilt. gt5's igl `clipplane` (a triangle cut
  by a plane defined under `rot(30, 'z')`): the drawn pixels are the same in both pipes within a
  pixel on the left edge, but venice JIT's colours differ from the triangle's own planes by up to
  26 of 4095 near the cut, and its B varies along a row where the unclipped triangle's doesn't (212
  pixels past 16/4095). venice HLE tests the plane at each pixel and keeps the exact planes. To
  match, gl.vert would clip each triangle into a fan of new vertices and snap those (a record
  drawn as 3 x (planes + 1) vertices a triangle, the unused ones empty). Not done: OpenGL's
  subpixel snap is 1/16, and its `clipplane` cut differs in 1 pixel.
- **Lines, points and outlines** (CONFIRMED by injection, 2027-01-01; OpenGL's the same on 5.3, 6.2
  and 6.5.22): the GEs cut a line as a segment, its new end put on the vertex grid as any vertex,
  keep or drop a point whole, and clip a polygon under `polymode` before they outline it
  ([re-hle.md](../re-hle.md#polygon-modes)). gl.vert's `cut` does all three. The planes cut in
  feedback and picking too ([re-pick.md](../re-pick.md#the-pick-volume)).

## Vertices and primitives

### Vertex commands

| Tag | Words | Meaning |
|---|---|---|
| u.lo 0A | x, y | `v2f`: z = 0, w = 1 |
| u.lo 0F | x, y, z | `v3f`: w = 1 |
| u.lo 14 | x, y, z, w | `v4f` |
| u.lo 0C / 11 / 16 | integers | `v2i` / `v3i` / `v4i` (and `v2s` ... through `pnt2s`) |
| u.lo 19 | nx, ny, nz | `n3f`: the current normal |
| u.lo 31 | s, t | `t2f`: the current texture coordinate |

- A vertex takes the current colour, normal and texture coordinate (CONFIRMED for colour:
  [Flat shading](#flat-shading-which-vertex-colours-a-primitive)).
- Vertices, colours and texture coordinates also come as shorts, integers and doubles:
  [below](#the-short-integer-and-double-forms).
- **u.lo 25 / 26 (7 words)**: libgl's display-list player (`gl_n_c3f`, `gl_n_n3f`) merges a `c3f` or
  `n3f` with the `v3f` after it: words 0-2 the colour or normal, word 3 the v3f record's header
  (junk), words 4-6 x, y, z. INFERRED from the code. **HLE:** u.lo 26 `hgl_nv`, u.lo 25 `hgl_cv`
  (2026-11-28: powerflip's backgrounds draw their gradient quads with it, rec8).

### The short, integer and double forms

IRIS GL's other number forms do what the float forms do. No program in the recordings sends one;
their tags and word counts come from libgl's 3-way senders, SGI's names from IRIX 6.0's headers.
(bt1 has a u.lo 18 among stray words, the rest of a new context's save area, which the kernel
restores with it. The HLE takes its 3 words, as the CP model does, and the words after it as
commands.)

| Form | Tag | Words |
|---|---|---|
| `v2s` / `v3s` / `v4s` | u.lo 0D / 12 / 17 | 1 / 2 / 2 |
| the same from a low half | u.lo 0E / 13 / 18 | 2 / 2 / 3 |
| `c3s` / `c4s` | u.lo 1C / 20 | 2 / 2 |
| the same from a low half | u.lo 1D / 21 | 2 / 3 |
| `t2s` / `t3s` / `t4s` | u.lo 34 / 2F / 2A | 1 / 2 / 2 |
| the same from a low half | u.lo 35 / 30 / 2B | 2 / 2 / 3 |
| `v2d` / `v3d` / `v4d` | u.lo 0B / 10 / 15 | 4 / 6 / 8 |
| `t2d` / `t3d` / `t4d` | u.lo 32 / 2D / 28 | 4 / 6 / 8 |
| `c4i` | u.lo 1F | 4 |
| `t3i` | u.lo 2E | 3 |

- **Shorts** are sign-extended, two a word, the first in the word's high half. libgl stores the
  words that hold the array: one that begins in a word's low half has its own number (`cp_v2s_ua`
  and so on, "unaligned"), and the half before it isn't read.
- **Doubles** come high word first and are cut off to a float's 24 bits, not rounded.
- **Colours** (shorts, and the integers of `c3i`, `c4i`, `RGBcolor` and `cpack`) are multiplied by
  0x3B808080, 1/255 rounded down. The HLE multiplies by the nearest float, 0x3B808081: a colour can
  differ in its last bit of 24, and a pixel keeps 12.
- CONFIRMED (2026-12-17, the venice JIT with IRIX 5.3's `ge.u`): three triangles with each form, put
  into click6 after its 100th primitive, gave the same 2,953,456 raster words as the same values
  sent as floats, for every form above and for `v2i`, `v3i`, `v4i`, `t2i`, `t4i`, `c3i` and `cpack`.
  The comparison notices a double that is rounded (8 words) and a colour times the nearest 1/255 (2
  to 5 words). It can't tell which half of an aligned array's last word is left over.
- **HLE:** `hgl_v2s` to `hgl_t4d` ([hlegl.asm](../../gfx/hlegl.asm), `LDV`): the same draw records
  as the float form's, for each of them.

### Primitives: u.lo 01-06 (begin), u.lo 08 (end), u.lo 09 (swaptmesh)

The GE draws a polygon at its end; strips and lines as their vertices come. Measured by
injection (`rerast --polys` and frame buffers; CONFIRMED):

| Begin | Primitive | Triangles / segments |
|---|---|---|
| u.lo 04 | polygon, `concave(0)` | a fan from v0: (0, 1, 2), (0, 2, 3), ... But **4 vertices are a quad**, split as OpenGL's QUADS by the vertices' normals (hle-opengl.md "How the GEs assemble each mode": along v0-v2 when n0.n2 > n1.n3, probe qdi1, 2026-12-04), with equal normals (3, 0, 1) and (1, 2, 3), along v1-v3 (CONFIRMED by injection 2026-11-28, `rerast --polys` of regular polygons of 3-8 vertices in ep4's state: only 4 differs; a Gouraud quad spliced into ep4 showed it). Fewer than 3 vertices draw nothing; a repeated vertex's degenerate triangle is dropped |
| u.lo 04 | polygon, `concave(1)` (u.hi 39 = 1) | ge.u's decomposition, ear clipping in the polygon's own plane: [Concave polygons](#concave-polygons) (a U-shaped polygon drew its 500 pixels exactly, where the fan drew 545: it fills the notch) |
| u.lo 05 | tmesh | (0, 1, 2), (1, 2, 3), (2, 3, 4) ...: each vertex replaces the older of the two kept |
| u.lo 09 | swaptmesh | the next vertex replaces the newer kept vertex instead: after v3, `swaptmesh` made v5's triangle (2, 4, 5) instead of (3, 4, 5). **Each one toggles**: two in a row are none, three are one (CONFIRMED by injection through the model, 2026-11-28: the triangles' vertices and which ones `backface(1)` culled). The GEs keep two vertex registers and a pointer to the one the next vertex replaces, flipped by every vertex and every `swaptmesh`, and draw each triangle as (register 0, register 1, new): its winding for culling and two-sided lighting. libgl's surface tessellator sends them in pairs ([Evaluated surfaces](#evaluated-surfaces-uhi-0e-11-ulo-07-ulo-39-uhi-05)) |
| u.lo 06 | qstrip | quads (0, 1, 3, 2), (2, 3, 5, 4) ..., each two triangles split by the vertices' normals as OpenGL's QUADS (probe qdi1, 2026-12-04); with equal normals (0, 1, 2) and (1, 2, 3): split along v1-v2, as OpenGL's QUAD_STRIP (2026-11-27, repipe injection into ep4: of an irregular quad, neither v0 nor v3 pushed out lay on the shared edge) |
| u.lo 02 | line | segments (0, 1), (1, 2) ... |
| u.lo 03 | closed line | the same, then (last, 0) at the end |
| u.lo 01 | points | one per vertex |

- `rect*`, `sbox*`, `pnt*`, `polf*` and `pclos` are made of these in libgl (u.lo 03 / 04 / 01,
  vertices, u.lo 08). `rectf`, `sboxf`, `polf`, `splf` and `pclos` end with **u.lo 52** (1 word,
  0xDEADBEEF) instead of u.lo 08 while wstate + 0x88 is set (`gl_i_rectf`): glcompat's
  `GLC_OLDPOLYGON`, on by default. The GEs fill the polygon and then draw its outline ([Old-style
  polygons](#old-style-polygons-ulo-52), CONFIRMED 2026-12-02). u.lo 07 (`gl_x_*`) begins an
  evaluated surface's mesh ([below](#evaluated-surfaces-uhi-0e-11-ulo-07-ulo-39-uhi-05)).
- **The polygon's flat colour** comes from its last vertex for every fan triangle (below), so the
  HLE can fan or decompose without tracking which triangle it is in.
- **`polymode` (u.hi 3C, 1 word: PYM_FILL 1, POINT 2, LINE 3, HOLLOW 4, LINE_FAST 5)** draws
  surfaces as their edges or corners, as OpenGL's polygon modes do.
  [re-hle.md](../re-hle.md#polygon-modes) has what the two libraries share: the clipping, the
  culling, the corners, the smoothing and the stipple. IRIS GL's own (CONFIRMED by injection into
  5.3's and 6.2's GEs, probes hol1 to hol4, pp2, pp3 and py2):
  - LINE and HOLLOW show a polygon's boundary, however many corners it has, every edge of a tmesh's
    triangles, and each quad's boundary in a quad strip. Gouraud colours run along them; under flat
    shading each edge takes the polygon's colour, its last vertex's.
  - POINT draws a polygon's vertices once each, a quad strip's four for each quad and a tmesh's
    three for each triangle, as squares of the point size, square under `msshape` too
    ([below](#uhi-07-1-word-round-multisampled-points)).
  - Feedback and picking take a surface as filled, whatever the mode
    ([re-pick.md](../re-pick.md#polygon-modes)).
- **LINE_FAST changes nothing**: ge.u goes on drawing surfaces as the mode before it did, FILL's
  after FILL, HOLLOW's after HOLLOW, LINE's lines after LINE, POINT's points after POINT
  (CONFIRMED by injection into IRIX 5.3's ep4 and 6.2's gt5, 2026-12-04: the raster streams).
  That is why both earlier readings held for their cases: ep4's polygons (2026-12-01: "LINE_FAST
  fills, word for word") came after FILL, and igl's polymode test (gt5) sends HOLLOW just before
  LINE_FAST. The HLE keeps the mode it had (`hgl_polymode` takes 1-4 only).
- **HOLLOW**, the same in both releases (CONFIRMED by injection into gt5's igl polymode cell, 6.2,
  and ep4, 5.3, 2026-12-04, `RERAST_REGLOG` with the passthroughs): one triangle after another,
  each in three passes with 0x8000's stencil bit (12) set over the program's word:
  1. the triangle's edges that the mode shows (a polygon's fan: each triangle's boundary edges,
     2, 1, 2 for a pentagon; a tmesh triangle all 3; a quad strip's or a 4-vertex polygon's two
     triangles 2 each, the split hidden) as XY_Lines, under 0x8003 0x01019487 (ALWAYS, ref 1,
     mask 1, zfail and zpass REPLACE) and 0x8004 = the program's with the compare NEVER and the
     stencil write mask's bit 0 set (6.2: 0x3FC4, its mask 0xFF already; ep4: 0x44 over its
     0x1C). The lines are LINE's own (the same x span, E3 and E4) with E1 and E2 half a pixel
     further out on each side: 2 pixels wide whatever the line width (`linewidth(3)` sends the
     same: probe hol2), and stippled by the line style as LINE's are (0x4C, 0x42, 0x51 sent);
  2. the triangle, an XY_Poly with the fill's planes, under 0x0101924A (EQUAL 1, every op ZERO) and
     the program's 0x8004, so its pixels on a marked band take its fill, and clear the marks if the
     program's write mask has bit 0;
  3. the same lines again under 0x0101924A with the NEVER word: where a mark is left it is cleared,
     and the pixel takes the edge's colour again; then the program's 0x8003, 0x8000 and 0x8004
     again. Both 0x8003 words have bits 15:12 = 9, outside the fields the models read.

  **The window's stencil bits decide the picture**, as the program's write mask is cut to them
  ([Write masks](#write-masks-ulo-82-uhi-00-ulo-83-ulo-84)). With stencil bits venice JIT's frame
  shows a 2-pixel outline across each edge, the fill's colours inside the triangle and the edges'
  outside. Without any, as in 5.3's windows, pass 2 clears no mark, and pass 3 paints the whole band
  in the edges' colours (CONFIRMED by injection, 2027-01-01: ep4's window, probe hol3, and a
  multisampled one, py4).

  That is with the depth test off (0x8000 bit 13 clear, as in the cases seen), where the raster
  models compare nothing and the lines of passes 1 and 3 draw. The GEs' NEVER says the hardware's
  lines leave the colour alone at least with the test on, where the outline is the band's inside
  half (OPEN: whether the raster compares with bit 13 clear; [re-raster.md](../re-raster.md)
  "Depth").

  **HLE** (`hol_draw`): a HOLLOW surface's triangles go into an edge record, and each triangle is
  then drawn as the three passes, records of its own: its edges as lines 2.0 wide and the triangle,
  with the GEs' stencil words, compare and write mask (`st_mask`), the context's put back after. The
  fragment stage then does what the raster models do, the depth test off or on. The probes' frames
  are the JIT's but for a few pixels at the bands' corners and cuts, among them the first one at a
  vertex whose channel is 0xFF, which the JIT draws 0 there (OPEN: the colour past 4095,
  [Pixels](#pixels-fill-lines-points)), and steps of one or two of 4095 along the edges.
- skyfly sends LINE_FAST and back around 6 tmeshes a frame after FILL (hle6: 10,893 pairs; td_sf's
  61 at its end are skyfly's too): filled. newtoy's loop_fat_pnts draws its mesh under
  polymode(PYM_POINT) with pntsize(20): SGI's image and the JIT's frame have 20-pixel squares there.
  **HLE** (`bgn`; LINE_FAST as the mode before it): from the next `bgn*` on a surface goes into a
  record of edges or of corners.

### Old-style polygons: u.lo 52

libgl ends a polygon with u.lo 52 (1 word, 0xDEADBEEF) instead of u.lo 08 while its wstate + 0x88
is set: glcompat's `GLC_OLDPOLYGON`, 1 by default. Its man page calls "old-style" every polygon not
drawn by `bgnpolygon`, `bgntmesh` or `bgnqstrip`, and says setting the mode to 0 makes them faster
and subtly different. Its senders are `rectf`, `sboxf`, `polf` and `splf` (after their u.lo 04 or
`pmv`'s u.hi 1B / 1C and `pdr`'s u.lo 4E / 4F) and `pclos` itself. 5.3 ge.u's GE_PCLOS
(`sub_FFEB27B0`) calls the context's [+0x3408], whose lazy resolver stub (FFE94C88) picks the code
by `sub_FFE95348`'s table at FFF06B50. It then writes GEF_ENDPKT (0x20183A0) and empties the vertex
list.

What the GEs draw was measured by injection on 2026-12-02. The polygons were put into nt2f at
newtoy's first u.lo 04 (its menu window's context) with `repipe --inject` and drawn by the model,
with a debug build of `raster.c` printing each `XY_Line`'s edges. All of the following is
CONFIRMED except where marked:

- **The fill, then the outline.** The polygon's triangles are END's. Then each boundary edge
  becomes an `XY_Line` (register 0x01, E1-E4), with both its end pixels and no diagonals.
  `rectf(7, y0, 250, y1)` therefore fills columns 7-250, where END's triangles stop at 249. SGI's
  images of newtoy's panel have the buttons' column 250 (screen x 1273); venice HLE missed it, 715
  pixels a test.
- **Everything goes out at u.lo 52**, each triangle followed by its boundary edges:
  - 3 vertices: the triangle, then 0→1, 1→2, 2→0.
  - 4: (3, 0, 1), 3→0, 0→1, (1, 2, 3), 1→2, 2→3.
  - 5 or more: (0, 1, 2), 0→1, 1→2, then each (0, k, k + 1) with k→k+1; the last one also
    (m - 1)→0.
- **Batches of 12 vertices.** The twelfth vertex completes a batch, and the next starts from v0
  and that vertex. Only the last batch is outlined, including its edge from v0 to the vertex it
  carried over. Polygons of n vertices got these lines:
  - n ≤ 11: n.
  - 12: 0. 13: 3. 21: 11. 22: 0.
  - 127: 7. 260 and 300: 10.

  So polygons of 12, 22, 32 ... vertices have no outline, and a big one only a sliver of it. END
  keeps no batches: 14 vertices under END are the plain fan.
- **A last batch of 4** after a full one (14, 24 ... vertices) is split as a quad, (0, 1, 3) and
  (1, 2, 3), where the fan has (0, 1, 2) and (0, 2, 3). The pixels are the same.
- **The lines' state:**
  - Always one pixel wide and solid, whatever `linewidth` and `setlinestyle` say.
  - Smooth under `linesmooth` only at a width of exactly 1.0. They were plain at 0.5, 0.8, 0.99,
    1.01, 1.2, 1.5, 2 and 3. The smooth outline isn't stippled either.
  - Under `polymode` LINE and `linesmooth` at another width they are true rectangles a pixel wide,
    E1 and E2 a pixel apart along the line, at full coverage (CONFIRMED by injection, 6.2,
    2027-01-01). venice HLE draws the plain lines there: some pixels beside a slanted edge differ.
  - Subpixel lines under `subpixel(TRUE)` (an integer rectangle's outline drew 511 pixels).
  - Flat shading: the polygon's colour (its last vertex's). Gouraud: each line shaded between its
    vertices' colours.
- **Under `polymode`** (CONFIRMED by injection, 6.2, 2027-01-01: 3 to 24 corners, concave ones too;
  probe py2): POINT draws the corners as u.lo 08 does. LINE draws each edge of the boundary as the
  outline's lines are, one pixel wide and unstippled whatever `linewidth` and `setlinestyle` say,
  and nothing else, however many corners there are. HOLLOW draws its three passes unstippled, the
  outline's lines inside each triangle's second pass. In feedback mode there is no outline.
- **Under `setpattern`**, ge.u writes 0x418E = 2 before each triangle, then the triangle, its
  outline's lines and 3 again (its stores, GE by GE, 2026-12-05). So the triangles and the lines are
  drawn in the glyph mode, where both models pattern a triangle by the glyph rows loaded since the
  last glyph and stipple a line by them (INFERRED from SGI's polf(3G) and rectf(3G), which give
  these polygons the fill pattern: [re-raster.md](../re-raster.md#polygon-pattern)). **HLE**
  (2026-12-02, `gfx/hlegl.asm` `hgl_pclos`, `pb_add`):
- A polygon's vertices also go into a batch, as ge.u keeps it.
- u.lo 52 draws END's triangles, then the last batch's edges as a line record: width 1,
  unstippled, smooth only under `linesmooth` at width 1.0, patterned as the triangles are, and flat
  in the polygon's colour and normal (its last vertex's).
- The triangles go out first and then the lines, where ge.u interleaves them. The pixels are the
  same, each drawn the same number of times.
- Not modelled: the quad split of a last batch of 4.
- Under HOLLOW the outline's lines are left out: the bands have the same pixels.
- `pmv` / `pdr` polygons (`pmv`, `pdr`, `pclos`; libgl's `circf` sends 80 vertices) outline every
  edge, the closing one too, not the last batch's (2026-12-05, INFERRED from venice JIT's frame of
  gt5's igl `circles`: the whole circle outlined; 6.2's ge.u dispatches them to `GE_MOVE`
  0xFFEA77C8, `GE_PMVDR` 0xFFEA7C10 and `GE_PCLOS` 0xFFEA7D50, whose outline loop wasn't read). The
  HLE keeps their vertices from the `pmv` on (`ol_v`, up to 512, `OL_MAX`; a longer one outlines the
  last batch: GUESS) and `hgl_pclos` draws each edge (`ol_seg`), flat in the last vertex's colour
  unless Gouraud. `circles` has 0 pixels past 16/4095.
- Subpixel(TRUE) outlines weren't compared.

Checked offline, every frame drawn by gfxview under the validation layer, its log empty:
- nt11's trace up to each newtoy test's SaveImage: every test's panel equals SGI's gold image on
  all 263,168 pixels. Before the change, each test's panel differed in 715 pixels, all in column
  1273. ci_mess_xor counts too once its 12-bit read is compared whole (the gold stores it low byte
  first, in R and G).
- dm1's 38 u.lo 52s (a demo's menu, x 17-110): 98 pixels in column 107 now equal the JIT's.
  Before the change they were visibly different from it.
- ov2's one rectangle is unchanged: its outline falls outside its 110 x 40 window.

Checked live in nt12 (2026-12-02, [Results live](../re-hle.md#results-live)), its validation log
empty:
- newtoy's ten saves, the rows newtoy itself got: every panel equals SGI's image on all 263,168
  pixels, as offline.
- i3dm (dm1's demo with the 38 u.lo 52s, run again): its menu equals the JIT's frame from dm1 in
  every row between its window's frames. 4Dwm's frames and the pointer differ, because each run
  left the pointer somewhere else.

### Flat shading: which vertex colours a primitive

u.lo 94 (1 word): 0 FLAT, 1 GOURAUD (`shademodel`; FLAT and GOURAUD in `glconsts.h`). In flat
shading (CONFIRMED by injection, five colours on five vertices):

| Primitive | The colour of |
|---|---|
| polygon | its **last** vertex, for every triangle (lit or not: a lit flat polygon took the last vertex's lit colour) |
| tmesh | each triangle's last vertex |
| qstrip | each quad's last vertex (v3, v5, ...) |
| line, closed line | each segment's second vertex; the closing segment v0's |
| point | its own |

So the provoking vertex is the last. The HLE puts the flat colour on a primitive's vertices itself
(`gfx/hlegl.asm`), which also covers polygons, whose last vertex's colour goes on every triangle.
Lit, a flat primitive is lit once, at that vertex's place as well as with its normal and colour; the
HLE lights every vertex of one at the provoking vertex's place ([hle-opengl.md "Flat shading under
lighting"](hle-opengl.md#flat-shading-under-lighting): CONFIRMED for OpenGL by injection, INFERRED
for IRIS GL).

**Gouraud lines** are shaded along their length, by the JIT
([re-raster.md](../re-raster.md#edge-primitives-fragments)) and by the HLE.

### u.hi 38 (2 words): backface, frontface

| Word | Meaning |
|---|---|
| 0 | `backface` on (1) |
| 1 | `frontface` on (1) |

Both calls send both words. A polygon whose window-space vertices run **clockwise** (raster y up) is
back-facing: backface(1) culls it, frontface(1) culls counter-clockwise ones, both cull all
(CONFIRMED by injection). click6 sends {1, 0}; ep4 {0, 0}. Two-sided lighting uses the same facing
([Lighting](#lighting)). A polygon seen edge-on, with no area, counts as a counter-clockwise one.
Culling applies under every `polymode`, in feedback and in picking too; lines and points of their
own are never culled (CONFIRMED by injection, 6.2, 2027-01-01).

### u.hi 39 (1 word): concave; u.hi 3A (1 word): subpixel

0 or 1 each (`gl_i_concave`, `gl_i_subpixel`). ep4 sends `concave(0)`, all three `subpixel(1)`.
`concave(1)`: ge.u's GE_CONCAVE (6.2's 0xFFEC2E08) keeps the word at ctx+0x6BD0 and swaps the
polygon's routines: its end (ctx+0x3958) 0xFFE691A0 instead of 0xFFE697E0, its vertex stages
(ctx+0x3954, 0x3960) 0xFFEC1090 / 0xFFEC1ED8 or another pair by ctx+0x6BE0 bit 1 (the routine
table at 0xFFEFB06C-0xFFEFB0FC). What that end draws: [Concave polygons](#concave-polygons).

### Concave polygons

Under `concave(1)` the GEs keep a polygon's vertices whole, in clip coordinates, until its end (a
table of 0x80-byte entries from 0x38C0, the count at [0x3810]), and decompose it there: 6.2's
0xFFE691A0, read 2026-12-04 (5.3's ge.u the same). Every rule here is CONFIRMED by injection: the
triangles venice JIT's GEs sent (`rerast --polys`) against a model of the reading, for igl's star
and 15 other polygons in gt5's state (IRIX 6.2: 15 the same, the sixteenth a comb of 131 vertices
whose slivers can't be told apart) and 15 in ep4's (5.3: all the same).

- **3 vertices**: the triangle. **4**: (v3, v0, v1) and (v1, v2, v3), or split by the normals as
  under `concave(0)` (the u.lo 04 row of
  [Primitives](#primitives-ulo-01-06-begin-ulo-08-end-ulo-09-swaptmesh)), but when that split's two
  triangles turn opposite ways and the other split's don't, along the other diagonal (a dart whose
  reflex vertex is v1, with normals that prefer v0-v2: drawn as (0, 1, 3), (1, 2, 3); 5.3, and 6.2's
  three cases agree). `concave(0)` never checks: the same dart is drawn across its notch. Which turn
  ge.u computes isn't read: the HLE takes the sign of the clip (x, y, w) determinant (GUESS).
- **5 to 143 vertices**:
  1. A vertex the same as the one before it (its clip x, y, z, w compared as integers) is
     dropped, and the last when it's the first. Fewer than 3 kept draw nothing.
  2. The plane: of (x, y), (x, z), (x, w), (y, z), (y, w), (z, w), the one where the polygon's
     area, the sum over its edges of a_i b_i+1 - b_i a_i+1, is largest in magnitude (compared
     strictly, from 0, in that order; none: (x, w)). r19 = 1 when that area is positive.
  3. A vertex's turn: (a1 - a0)(b2 - b1) >= (b1 - b0)(a2 - a1), from the vertex before it to the
     one after. When every vertex turns the same way the polygon is a fan from v0 (a pentagram
     too).
  4. Else ear clipping, walking a ring from (v0, v1, v2): a triple (prev, cur, next) whose cur
     turns as r19 says (so a collinear vertex is convex in a counter-clockwise polygon, reflex in
     a clockwise one), with no other vertex of the ring in it, is a triangle. In it means in its
     box, then on the inner side of all three edges or on one: (A a + B b) + C >= 0 for each edge
     (u, w) under r19 = 1, <= 0 else, A = u.b - w.b, B = w.a - u.a, C = u.a w.b - w.a u.b. cur
     leaves the ring, and the walk goes on from prev. Else the triple moves on by one. Three
     left are the last triangle; a walk once round the ring without an ear gives up, and the rest
     isn't drawn.

  All in single precision, as the GEs compute.
- **144 and more**: past the table's end (0x8040). At igl's concave test both releases drew
  garbage for 144 (a fan of the polygon and a line to a corner of the window), and an earlier
  injection's 144 to 180 drew nothing; 200, 300 and 520 drew garbage. The HLE draws nothing
  (GUESS: what the GEs draw depends on what lies past the table).
- **Edges** (sub_FFE69958's flags): each triangle marks its edges that are the polygon's own, from a
  kept vertex to the next. polymode HOLLOW draws those; an old-style polygon (u.lo 52) draws them as
  lines right after its triangle, an XY_Poly and then an XY_Line each (igl's star: 8 triangles, 10
  lines), so a later triangle covers an earlier one's outline where they overlap (a figure of
  eight). Every `polymode` draws the boundary that it draws without `concave` (CONFIRMED by
  injection, 6.2, 2027-01-01).
- **Flat shading**: the last vertex kept's colour ([0xFFF8C898]; a last vertex equal to the first
  was dropped, so the one before it).
- Zero-area triangles (after the vertex snap) never reach the raster stream, as with any polygon:
  a collinear ear, a comb's slivers.

**HLE** (2026-12-04, `cc_end`): the vertices wait in a buffer of the bank's (`ccv_vb`), and END does
the same from xform's clip coordinates (the GEs' own rounding of the transform isn't modelled: only
ties could tell). An old-style polygon's outline follows each triangle in a record of its own
(`cc_lines`), as the GEs order them. Feedback mode hands back the same triangles (CONFIRMED by
injection: probe fbi4). igl's concave cut is now venice JIT's: 1,052 pixels each, none different.
Probes cc1-cc3 ([re-tests.md](../re-tests.md#injected-probes)): the fills (cc1 on 6.2, cc3 on 5.3)
are the JIT's pixels, colours within 16/4095; the outlines (cc2) differ at their ends as lines do
(hol1's), a quarter of those where the JIT's colour passes 4095 at a vertex of 0xFF and wraps to 0
(OPEN).

### Curves: u.hi 1F (1 word, n): curveit

`crv`, `crvn`, `rcrv` and `rcrvn` (and `patch`'s curves) send each curve segment as a push (u.lo
8E), the curve's forward-difference matrix as a multmatrix (u.lo 6C), a move to (0, 0, 0) (u.hi
13), u.hi 1F n (the precision) and a pop (u.lo 8F). ge.u's GE_CURVEIT (6.2's 0xFFEA8038, CONFIRMED
from its code and getest's steps on gt5's igl curves, n 16, 8 and 12): n from slot 1; slot 0 is 1
on the GE that draws, 0 on the others, which only step their matrix. While n > 0 (signed) it
adds the composite matrix's rows in place in single precision, row 3 += row 2, row 2 += row 1,
row 1 += row 0, and the new row 3, the image of (0, 0, 0, 1), is the next vertex, in clip
coordinates, with the colour the move's vertex had (ctx+0xB10: GE_MOVE keeps the whole moved
vertex there, its position at +0x20). The vertices from the graphics position on go out as a line
strip in batches of 12 (each batch from the last one's last vertex), and the graphics position
becomes the curve's last vertex. **HLE** (2026-12-04, `hgl_curveit`): P x V stepped so in a copy
(the GEs' composite stays stepped until libgl's pop restores it; a curveit without the pop around
it isn't modelled), the segments a draw's line record in clip coordinates; the stipple counts from
0 at the curve's start and on along it (GUESS: whether the GEs restart it at each batch of 12
wasn't tried). gt5's igl curves and patch: the HLE's pixels venice JIT's (162 and 482, 0
differing).

### Pixels: fill, lines, points

From frame buffers drawn by the JIT (CONFIRMED by injection; `ortho2` so that object
coordinates are pixel centres). Everything here is after [the vertex
snap](#uhi-2e-7-words-the-viewport-and-the-depth-range), which moves a vertex at a pixel centre
1/32 down and left. So no pixel centre lies on an axis-aligned edge or on a line's end, and most
of the rules below are the snap's doing.

- **Polygons:** a pixel is drawn when its centre is inside. A square from (500, 100) to (510,
  110) filled x 500-509, y 100-109: the snap put its edges at x 500.47 and 510.47, y 100.47 and
  110.47, so centres 500.5 and 100.5 are in and 510.5 and 110.5 out. Centres exactly on a sloped
  edge take the raster model's tie rule ([re-raster.md](../re-raster.md#xy_poly-triangles), a
  GUESS there), as venice HLE's draws do ([re-hle.md](../re-hle.md) "GL draws").
- **Lines, width 1:** the pixels whose centre's major coordinate lies between the snapped ends,
  and in each such column (row) the row (column) that contains the line there.
  - In effect the end with the **larger** major coordinate is left out, whichever way the line
    runs: (200, 100)-(210, 100) drew x 200-209; (230, 120)-(220, 125) drew (229, 120) to
    (220, 125), its start left out; a downward vertical drew its lower end and not its upper;
    (200.3, 100)-(209.7, 100) drew 201-209.
  - (200, 120)-(210, 125) drew two pixels a row, (200, 120) (201, 120) (202, 121) ...: at column
    201's centre the snapped line is at 120.98.
  - A closed square therefore misses its top-right corner pixel (both edges into it leave it
    out). In general a joint is drawn only by a segment whose lower end it is: twice, once, or
    (the apex of a ^) not at all (INFERRED from the rule; the square's corner CONFIRMED).
  - Vulkan's Bresenham lines (diamond exit) leave out the end the line runs towards. With the
    same snap, emitting every segment from its lower to its upper end gives the JIT's pixels
    (INFERRED). The HLE's lines are Vulkan's default ones: exact line and point pixels aren't
    chased ([re-hle.md](../re-hle.md) "Fidelity").
- **Wide lines** (u.lo A9 = the width): `width` pixels across the minor axis, from minor -
  floor(width / 2) (width 2: rows y - 1 and y; width 3: y - 1 .. y + 1); the ends as for width 1. A
  fractional width is kept as sent (CONFIRMED 2026-12-05: gt5's igl `wide`, linewidthf(3.5), has
  E2 - E1 = 3.5 exactly, and 6.2's ge.u `sub_FFEC4F88` rounds the width in OpenGL contexts alone):
  the band holds the pixel centres within w / 2 of the line, 3 or 4 a column for 3.5. Likewise
  `pntsizef`: a 4.5 square covers 4 or 5 centres each way (the HLE's points too).
- **A line's shading** under `subpixel(FALSE)` (Gouraud, any width): the GEs step a line's planes
  from its start pixel along the major axis alone
  ([re-raster.md](../re-raster.md#edge-primitives-fragments)), and each vertex's values fall 1/16
  pixel past its snapped vertex the way the line runs (INFERRED 2026-12-05 from gt5's igl
  `polymode`, its LINE triangle's three edges in the raster stream: R 4268.88 at the start pixel's
  column 66, -163.80 a column; G 4267.72 at row 962, -163.80 a row; B 4268.19 at row 989, the rows
  going down. So 4095 falls at 67.0615, 963.0545 and 987.9427 and 0 at 92.0615, 988.0545 and
  962.9427: the snapped vertices 67, 963 and 988 moved 0.05-0.06 along each edge, 25 pixels apart).
  venice HLE's band (gl.vert `band`) carries the vertices' values so.
- **A line's colour past 4095** (OPEN): the start pixel lies off the line, so a channel that is
  0xFF at the first vertex starts past 4095: 4267.72 above, which the plane's 23-bit start
  register holds as 0x42AEE4. Read as signed, as the raster models read it (raster.c `plane12`),
  that is -3924.3, so the first pixel drawn (4103.9 unsigned) comes out 0. That gives a black
  pixel at the vertex in both venice JIT and the model: polymode's 4 pixels, and 46 of probe cc2's.
  venice HLE keeps the vertex's colour. A reading of the start as [-2048, 6144) would saturate it
  instead, and keep the negative starts (-172.7, 0x7D4D1C) right. SGI's newtoy images don't
  decide it: the model changed that way drew every compared pixel of the ten tests the same.
- **Points** (u.lo AA = the size): a size x size square, from c - floor(size / 2) (size 3: 419..421
  for 420; size 4: 438..441 for 440), `polymode` POINT's corners too. One under 1 covers its
  vertex's pixel under `subpixel(FALSE)`, and on the 1/16 grid the pixel whose centre it holds, if
  any (probes pp2 on 6.2, pp3 on 5.3).
- **u.lo A9 / AA (1 word):** the width or size as a float: `linewidth(n)` sends (float) n, or 1.0
  when n <= 0; `linewidthf(f)` sends f, or 1.0 when f <= 0. Likewise `pntsize`, `pntsizef`.
- **Line stipple** (u.hi 78 {on, pattern}, u.hi 79 {repeat}, u.hi 3D {reset}) and the **polygon
  pattern** (u.hi 7A, u.hi 7B) are in [re-raster.md](../re-raster.md#line-stipple) and
  [Polygon pattern](../re-raster.md#polygon-pattern); [below](#uhi-7a-7b-setpattern) for the
  words.

### u.hi 07 (1 word): round multisampled points

`glcompat`'s mode 1011 (IRIX 6.5's libgl `gl_multisample_point_shape`; i3dm, and IRIS
Performer's `libpf_igl.so`, `perfly_igl` and `mekton_player`) sends {1} to make the points of a
multisampled context round and {0}, the default, for the RE's square. The GEs keep it
(GE_MSPNTSHAPE, GE command 0x134). Under {1} a point up to 3.3125 pixels wide covers a footprint of
2 x 2, 3 x 3 or 5 x 5 pixels by its size, with each pixel's samples from a table the GEs make from
the sample places: the samples nearest the point's middle, for the place of the middle within its
pixel, so that a moving point keeps its brightness. [re-raster.md](../re-raster.md#round-points)
has the GEs' rules and what they send the raster.

venice HLE does the same (`hlegl.asm` "round multisampled points"): `rp_kind`
picks the footprint as the GEs do, `rp_build` makes their table for the context's sample places
(the last few kept), and a point record carries it in its round point block ([7] `GL_F_RPT`,
`gfx/gfx.inc`). gl.vert covers the footprint (`ms_point`, with the GEs' place of the middle, 1/1024
low under `subpixel(FALSE)`), and gl.frag takes each pixel's samples from the table in place of the
sample masks; alpha to mask still applies. CONFIRMED offline: the footprint's choice by injection
(600 points each with 4, 8 and 16 samples), every table equal to the GEs' word for word for vl4's
places of 4, 8 and 16 samples, and the footprint and place of 1800 points the same as the GEs' (4, 8
and 16 samples, OpenGL's vertex grid and both of IRIS GL's). The round point routines are the same
in 6.2 + patch 2739's microcode and 6.5.22's (only their tables' addresses differ), the table's
routine also in 5.3's, and SGI's count table in all five builds (5.3, 918, 6.2, 2739 and 6.5.22;
CONFIRMED from their code), so the HLE draws them alike on every machine. On the graphics card
(2026-12-21, `gfxview -q` under the validation layer, its log empty) the same 1800 points come out
as venice JIT's model draws SGI's microcode in every pixel of their windows: IRIS GL's two
colour-index windows at 4 and 8 samples (12,500 and 10,000 pixels) and ideas_ogl's RGB window at
16 (8,000 pixels, 2,548 of them partly covered, in all 17 levels). Not modelled: {1} without
multisampling. `polymode(PYM_POINT)`'s points stay square under it (CONFIRMED by injection, 6.2,
2027-01-01).

OpenGL sets the same word by glHint(GL_POINT_SMOOTH_HINT, GL_NICEST) in a window with samples, and
its polygon mode POINT then has round points too ([hle-opengl.md](hle-opengl.md#glhint-ulo-bf)).

**The GEs' memory.** SGI's routines build the tables in the context's window 2: they take its
address from the context's + 0x6BA8, where GE_PAGEKEY (GE command 0x504, the CP's p.hi 20) keeps
window n's at + 0x6BA0 + 4n (CONFIRMED in 6.5.22's microcode, read in IDA: `sub_FFE8BC18` stores
it, `sub_FFE7F658` and the table's routine `sub_FFE806B0` read it; in 6.2 + patch 2739's by venice
JIT). So libgl's ioctl 0x272C has the kernel map 0x8000 bytes there, by p.hi 09 and p.hi 20
{0, 2, 8} (INFERRED: no recording has it; vl4's kernel mapped windows 0, 1 and 3 so). The model
run on the card above was given a table area by hand; without one the GEs build the tables over
their own low memory (window 2 at address 0) and never leave the routine (venice JIT at the 159th
point of 4 samples, 2026-12-22). With the two commands first venice JIT's GEs draw those three
frames pixel for pixel (on the card 2026-12-22, venice HLE's the same), and regress.py checks the
points so at each run ([re-tests.md](../re-tests.md#checking) "Round points"). The HLE needs no
memory for them.

### u.hi 13-1E: move, draw and the current graphics position

IRIS GL's old line calls. None is in the three targets; td_sf's skyfly sends u.hi 14 and u.hi 16
only (2,907 and 5,814 in the whole cmdseq): its crosshair (`move2i` / `draw2i` pairs, 24274864)
and its aircraft icons (`poly2i` outlines, 24275131). Every sender makes 3 plain stores
(`gl_i_move2i` ..., and the display-list players beside them).

| Tag | Words | Calls (libgl) |
|---|---|---|
| u.hi 13 / 14 | x, y, z: floats / integers | `move`, `move2` (z 0.0) / `movei`, `moves`, `move2i`, `move2s` (shorts sign-extended; z 0); `poly*`'s first point. u.hi 13 also starts `crv*` curves (u.hi 1F) |
| u.hi 15 / 16 | the same | `draw`, `draw2` / `drawi`, `draws`, `draw2i`, `draw2s`; `poly*`'s other points |
| u.hi 17 / 18, 19 / 1A | dx, dy, dz | `rmv*`, `rdr*`: relative |
| u.hi 1B / 1C, 1D / 1E | x, y, z; dx, dy, dz | `pmv*`, `rpmv*`: a filled polygon's first point |
| u.lo 4E / 4F, 50 / 51 | x, y, z; dx, dy, dz | `pdr*`, `rpdr*`: its next points |

Measured by injection into ep4's state under `ortho2` (frame buffers, and the raster registers
with `RERAST_REGLOG`):
- **The current graphics position.** A move or a draw sets it to its point, transformed as a
  vertex when it arrives: a `translate(50, 0)` between `move2i(100, 300)` and `draw2i(200, 300)`
  drew 100-249, the start where the move put it (CONFIRMED). A draw draws a segment from it to
  its point. A move alone draws nothing (CONFIRMED).
- **A draw's segment is a `bgnline` segment.** For the same two points and colours the GE writes
  the same raster registers word for word, flat and Gouraud, the `XY_Line` word too (CONFIRMED).
  So [Pixels](#pixels-fill-lines-points) holds as it is: the vertex snap; the end with the larger
  major coordinate left out (a closed square by four draws missed its top-right corner, as
  `bgnclosedline`'s does); the width (u.lo A9 = 3 drew three rows); the flat colour of the
  draw's point (the second vertex); Gouraud from the colour current at the move (or the last
  draw) to the draw's; the matrix (a `translate(5, 3)` moved a segment by (5, 3)).
- **What else moves it** (CONFIRMED, a draw after each): `bgnpoint`'s vertices (the draw started
  at the last point); not the vertices of `bgnline`, `bgnclosedline`, `bgnpolygon` or
  `bgntmesh` (the draw started at the last move or draw, however far away), nor `cmov`.
- **Relative forms** add (dx, dy, dz) to it: `move2i(300, 300)`, `rdr2i(10, 0)`, `rdr2i(0, 10)`,
  `rmv2i(5, 5)`, `rdr2i(10, 0)` drew the two sides and then 315-324 on row 315 (CONFIRMED). The
  delta goes through the current matrix as a direction, and the position stays where it is on the
  screen: under a `translate(0, 20)` sent after `move2i(400, 300)`, `rdr2i(10, 0)` drew to (410,
  300), not (410, 320). A polygon's `rpmv` and `rpdr` do the same (CONFIRMED 2026-12-31 by
  injection, probe gm1: moves, draws and polygons, floats and integers, a translate, a scale and a
  rotation between a move and what is relative to it, each fed back word for word).
- **`poly*`** (outlines; `gl_i_poly2i`) is a move to the first point, a draw to each of the others
  and a draw back to the first: td_sf 24275131-24275135 is `poly2i` of a triangle.
- **`pmv` / `pdr` / `pclos`** make a filled polygon: u.hi 1C, two u.lo 4F and u.lo 08 filled a
  triangle, and so did u.hi 1B and u.lo 4E (CONFIRMED). `pclos` sends u.lo 08 (0xDEADBEEF), or
  u.lo 52 while wstate + 0x88 is set (`gl_i_pclos`, as `polf`'s end: `GLC_OLDPOLYGON`, the
  default, which outlines the polygon too: [Old-style polygons](#old-style-polygons-ulo-52)).
  `polf*` and `splf*` are made of them. Not in td_sf.
- **Line stipple:** each draw starts the pattern afresh: its first pixel drawn takes bit 0. Before
  each draw's `XY_Line` the GE writes StippleInit 0x0FF, or 0xFFF where the pixel at the word's
  start isn't drawn (a draw heading +x or +y, nearly always), with u.hi 3D 0 or 1; `bgnline`'s
  later segments go on counting (CONFIRMED by the registers, 2026-12-02; the rule is in
  [re-raster.md](../re-raster.md#line-stipple)).

**HLE** (`hgl_movef` ... `hgl_rpdri`, `gp_line`): the current graphics position per context,
transformed (clip coordinates) with the colour it had, and set at every point vertex too. A draw is
a two-vertex line record with it and the new point (both already transformed: an identity matrix in
the record), then the new point is the position; `pmv` / `pdr` make a filled polygon, whose vertices
are object points: a relative one's is the point which the matrix takes to the position moved by the
delta (`gp_robj`). Under a line style each draw's stipple is the GEs': from 0 at its first pixel
drawn (`ls_seg`, `gl.vert ls_d`). A draw's record also takes the fragment block (the stencil test,
the colour mask) and fog (by the GEs' table, which needs only the depth; not in the single matrix
mode) as any line does: under `wmpack(0xFF0000F0)` injected into ep4's state its pixels keep R's top
4 bits alone, as `bgnline`'s do (the JIT's lines take no mask at all: its Edge records, re-raster.md
"Edge-function primitives"). Still unlit and untextured: its vertices carry no normal or texture
coordinate.

### Evaluated surfaces: u.hi 0E-11, u.lo 07, u.lo 39, u.hi 05

libgl's NURBS tessellator (`nurbssurface` and its trims: `gl_x_surfpts`, `gl_x_bgntmesh` /
`bgnqstrip` / `surfmesh`, `s2ftmesh` / `s2fqstrip` / `s2foutline`, `swaptmesh`, `gl_x_endsurf`)
cuts a trimmed surface into Bezier patches and sends each with the (s, t) of its trimmed region's
triangles, for the GEs to evaluate. recc2's powerflip (buttonfly's "Textured, Trimmed Nurbs") is
the only trace with any: a bicubic vertex patch (4 x 4 points, 3 coordinates) and a bilinear
texture patch (2 x 2, 2 coordinates) over [-1, 1] x [-1, 1], trimmed to the unit disc, 264
triangles a frame in 78 meshes with 106 `swaptmesh`.

| Command | Words | Does |
|---|---|---|
| u.hi 0E | 8 | a patch: target (0 the vertex, 1 the texture coordinate), a point's coordinates (2-4), u order, v order, u0, u1, v0, v1; its points follow |
| u.hi 0F / 10 / 11 | 2 / 3 / 4 | the patch's next point: x, y (, z (, w)) |
| u.lo 07 | 1 (0xDEADBEEF) | a mesh begins: a tmesh's triangles, `swaptmesh` (u.lo 09) included |
| u.lo 39 | 2 | (s, t): a vertex, evaluated |
| u.lo 08 | 1 (0xDEADBEEF) | the mesh ends |
| u.hi 05 | 1 (0xDEADBEEF) | the surface ends |

- **Point order** (CONFIRMED by injection through the model, 2026-11-28): s takes the u order and
  [u0, u1], t the v order and [v0, v1], and point (i, j) (i along s, j along t) is the
  (j + v order x i)th sent: t fastest. A 2 x 3 patch over [0, 1] x [-1, 1] put its mesh's triangle
  on that order's points and on none of the three other orders'; a 2 x 2 patch's triangle, wound
  counter-clockwise in (s, t), came out where that order puts it, and `backface(1)` culled it as it
  did the same triangle sent as a polygon. recc2's trim is a disc, its own transpose: evaluated
  with the points s fastest it lay in the right place, wound the other way.
- **Colours**: `nurbssurface`'s colour surface is target 2, as OpenGL's. A rational one's points,
  five numbers each (type N_C4DR), go as u.hi 12 (libgl's `gl_x_surfpts`, CONFIRMED from its code;
  no recording has any), which the HLE doesn't carry out: such a surface is drawn without its
  colours.
- **Winding**: the tessellator's triangles are counter-clockwise in (s, t) (188 of recc2's 264;
  the rest slivers), wound as a tmesh's: lit with the back material when the patch turns them
  clockwise on the screen (two-sided lighting, powerflip's).
- **Normal**: Ps x Pt of the vertex patch, normalised (INFERRED: recc2's lit faces then match the
  JIT's, and the other way round the light comes from behind). A rational patch (4 coordinates):
  the projected point's partials (GUESS: X' w - X w' each, the scale left out).
- **The texture patch** gives the vertex's texture coordinate at the same (s, t).
- The HLE (`hgl_evdef` .. `hgl_evc2`) evaluates each vertex on the CPU and sends it on as `v4f`'s
  with that normal and texture coordinate: the triangles, lighting and texturing are a tmesh's.
  recc2's frame then differs from the JIT's in 1,310 pixels of powerflip's window, all by less
  than 8 / 255 but one edge pixel. Taken the other way (the points s fastest, a pair of
  `swaptmesh` as one), the surface comes out the right shape and texture but wound the other way,
  lit with powerflip's back material.
- OpenGL's `glEvalCoord2` is u.lo 39 too (hle.asm's table); `glMap2` and `glEvalMesh` aren't
  traced (GUESS that they're these commands).

## Colour

### The colour commands

The GEs' vertex colours were read from the vertex table (x 4095) and the registers (CONFIRMED by
injection):

| Tag | Words | Meaning | Becomes |
|---|---|---|---|
| u.lo 1E | r, g, b, a (floats) | `c4f` | c x 4095 |
| u.lo 1A | r, g, b | `c3f`; a = 1 | c x 4095 |
| u.lo 1B | r, g, b (integers, sign-extended shorts from `RGBcolor`) | `c3i`, `RGBcolor`; a = 1 | c x 4095 / 255 (128 -> 2055.53) |
| u.lo 22 | 0xAABBGGRR | `cpack` | each byte x 4095 / 255 |
| u.lo 23 | index & 0xFFFF | `color` (colour-index mode) | the index |
| u.lo 24 | a float | `colorf` (colour-index mode) | index f + 1/2 (so the stored index is f rounded) |

- **Out of range:** values above 1 (above 255) come out 4095 (c4f's r = 2, RGBcolor's 300).
  Negative ones aren't clamped by the GE (-1 -> -4095), and the raster model then reads the
  wrapped field (G = -4095 is stored as 4097 mod 8192, clamped to 4095). GL clamps to 0, and the
  HLE clamps to [0, 1] (gl.vert).
- **The mode decides which take effect:** in RGB mode `color` and `colorf` change nothing; in
  colour-index mode `c4f` changes nothing (CONFIRMED by injection).
- **What is stored** (CONFIRMED, frame buffers): an RGB triangle stores the integer part of the
  GE's colour (c4f 0.5, 0.25, 0.1 -> 2047, 1023, 409); a clear rounds (the same colour cleared as
  2048, 1024, 410). A colour-index draw stores the index in R, 12 bits (0x123, 0xABC), with the
  colour-index flag set ([re-raster.md](../re-raster.md#writing-a-pixel)).
- **The GE's rounding** (CONFIRMED by injection, 2026-11-28): c x 4095 is a float32 product (the
  vertex table's value), which the GE rounds to the raster's 10 fraction bits, ties up. A flat
  polygon's start fields (0x17 / 0x1A / 0x1D, the alpha's 0x20) were floor(c x 4095 x 1024 + 1/2)
  for 128 of 128 values, IRIS GL in ep4's state and OpenGL in bt2's (both IRIX 5.3's `ge.u`), and
  in shad62's (IRIX 6.2's, the 1998 `ge.u`: glColor4f and `c4f` alike); truncation fits 55, 57
  and 57 of them, ties to even 118, 119 and 119. So a flat triangle stores
  floor(c x 4095 + 1/2048), not floor(c x 4095): 0.99999994 (0x3F7FFFFF, which ep4 sends 2,050
  times) is 4094.99976 in the vertex table and 4095 stored. A smooth triangle's start field is
  its plane at the start pixel's centre, rounded the same way (INFERRED: one conversion).

### u.hi 37 (1 word): colour mode, then u.hi 50 (1 word): the clamp

| Command | Word |
|---|---|
| u.hi 37 | 0 colour index (`cmode`), 1 RGB (`RGBmode`) |
| u.hi 50 | a float: 255.0 in RGB mode (`gl_pipeRGBmode`), 4095.0 in colour-index mode (`gl_pipecmode`); `sub_F1774D8` sends its argument instead (GUESS: another draw mode's largest index) |

- libgl sends both, in this order, at `gconfig` (`gl_pipeRGBmode`, `gl_pipecmode`).
- In colour-index mode the GE clamps an index to u.hi 50's value on vertices 0 and 1 of each
  three and gives the third [0x351C], 1.0 (IRIX 6.2's ge.u, its vertex loop at 0xFFE63FC0:
  CONFIRMED from its code; the 1.0 INFERRED: with 255, `color(0x123)` gave 255 on two vertices of
  a triangle and 1 on the third; no program sends one). venice HLE clamps every vertex to the
  value (gl.vert, from the fragment block's [3];
  [hle-opengl.md](hle-opengl.md#colours)).
- The GE sends the raster 0x4184 bit 10 for colour index (cmode: 0x4184 = 0x40E).

### Write masks: u.lo 82, u.hi 00, u.lo 83, u.lo 84

| Tag | Word | Call |
|---|---|---|
| u.lo 82 | the colour-index write mask: in NORMALDRAW & 0xFFF when wstate + 0x5C = 1 (12-bit indexes), else & 0xFF; in the other draw modes & their plane mask | `writemask` |
| u.hi 00 | 0xFF000000 \| b << 16 \| g << 8 \| r (`RGBwritemask`); the packed word as given (`wmpack`) | `RGBwritemask`, `wmpack` |
| u.lo 83 | 0 / 1 | `zwritemask` (only in NORMALDRAW; sent only when it changes) |
| u.lo 84 | the stencil write mask, & 0xFF | `swritemask` |

- **u.hi 00 to the raster's 12-bit masks** (INFERRED by injection, 0x800E / 0x800F,
  [re-raster.md](../re-raster.md#blending)): an 8-bit mask m becomes m << 4, with the low 4 bits
  set if bit 0 is (0xFF -> 0xFFF, 0xF0 -> 0xF00, 0x01 -> 0x01F). A mask that isn't all ones
  switches the triangles' program to read-modify-write. Every target sends `wmpack(0xFFFFFFFF)`.
  `wmpack`'s alpha byte (bits 31:24; `RGBwritemask` sends 0xFF) is the alpha planes' mask,
  0x800E[31:20], the same way (INFERRED 2026-12-06 by injection; probe da2).
- **u.lo 82** matters for colour-index clears in the JIT: from ep4's RGB state, `cmode` and a
  `clear` drew nothing until u.lo 82 {0xFFF} was sent, and then index 42 everywhere (CONFIRMED by
  injection; the mask in force before isn't known): a clear under a mask of no bits draws nothing
  ([u.lo 85](#ulo-85-3-words-clear)). X's fills take their GC's planemask
  ([hle-x.md](hle-x.md#alu-and-planemask)).
- **u.lo 82 on triangles and lines**: ge.u keeps the mask, as sent in IRIS GL,
  as M and writes 0x800F = M << 16 with the merge program when M isn't 0xFFF (IRIX 6.2's
  sub_FFEA4F00 and sub_FFEA7548, CONFIRMED from its code; [re-raster.md](../re-raster.md#blending)),
  in colour-index mode alone. Both raster models and venice HLE (`hgl_imask`) merge the index
  under it, the stored bits kept where M is clear (INFERRED). An 8-bit window's mask, & 0xFF,
  keeps the stored index's bits 11:8.
- **u.lo 82 in PUPDRAW, OVERDRAW and UNDERDRAW** is the plane mask, which ge.u turns into the
  raster's 0x800E / 0x800F for the mode, naming the planes drawn
  ([The draw modes](#the-draw-modes-pupdraw-overdraw-underdraw)).
- **u.lo 83** is 0x8004 bit 2 ([re-raster.md](../re-raster.md#depth-z)).
- **u.lo 84 is cut to the stencil bits there are** before it goes to 0x8004 bits 13:6: the window's
  (u.hi 3E's word 1), or with multisampling on its samples' (u.hi 44's word 6). A window without any
  so writes no stencil, which shows under `polymode` HOLLOW
  ([above](#primitives-ulo-01-06-begin-ulo-08-end-ulo-09-swaptmesh)). CONFIRMED 2027-01-01 by
  injection into 5.3's and 6.2's GEs (8 bits 0x3FDC, 4 bits 0x3DC, 1 bit 0x5C, none 0x1C) and from
  6.2's `sub_FFE80398`. The HLE: `st_mask`.
- **The HLE takes u.hi 00 as its colour mask** (`hgl_wmpack`): each byte to 12 bits as above, the
  alpha's too; all off writes no colour and still writes the depth. recc2's
  projtex lays its projector pool's depth down under `wmpack(0)` and then adds the light with
  `zfunction(ZF_EQUAL)` and blending.

### u.hi 41 (2 words): blendfunction; u.lo 96, u.hi 43, u.hi 46

| Tag | Words |
|---|---|
| u.hi 41 | sfactor, dfactor: IRIS GL's BF_* (`glconsts.h`): ZERO 0, ONE 1, DC / SC 2, MDC / MSC 3, SA 4, MSA 5, DA 6, MDA 7, MIN_SA_MDA 8, CA 9, MCA 10, CC 11, MCC 12, MIN 13, MAX 14. libgl rejects values outside 0-14 |
| u.lo 96 | r, g, b, a (floats, clamped to [0, 1] by libgl): `blendcolor` |
| u.hi 43 | the op & 0xF (`logicop`; LO_SRC = 3) |
| u.hi 46 | ref & 0xFFF, func & 7 (`afunction`): the raster's 0x4197 (ref 0x80, func 4 -> 0x4807) |

- Result = src x sfactor + dst x dfactor (IRIS GL); DC / SC (2) is the destination colour as a
  source factor and the source colour as a destination factor. The JIT's arithmetic and its program
  words are [re-raster.md](../re-raster.md#blending). The destination alpha (DA, MDA, MIN_SA_MDA's
  1 - Ad) is the pixel's alpha planes, which the result's alpha is written to
  ([re-raster.md](../re-raster.md#destination-alpha), probe da2).
- `gl_zbuffer_resolve` re-sends u.hi 41 with the current factors before every u.hi 3E (or {14,
  0} when multisampling resolves depth: not in the corpus).
- ep4 sends `blendfunction(SA, MSA)` (17049) and draws with alpha 1, so blending changes nothing
  it draws. click6 switches between (1, 0) and (SA, MSA) for its textured labels (548 u.hi 41).

## Lighting

### The commands

**u.lo 4B (front) / u.lo 4C (back), 18 words: a material** (`lmdef(DEFMATERIAL)` of the bound
material, `lmbind(MATERIAL / BACKMATERIAL)`; `sub_F15BABC`, `gl_lmbind_material`):

| Word | Field (`lmdef` token) |
|---|---|
| 0-2 | EMISSION r, g, b |
| 3-5 | AMBIENT |
| 6-8 | DIFFUSE |
| 9 | ALPHA |
| 10-12 | SPECULAR |
| 13 | (no token sets it: 0 in the corpus) |
| 14 | SHININESS (libgl clamps below 0 to 0) |
| 15-17 | COLORINDEXES: cia, cid - cia, cis - cia |

click6 16779: emission 0, ambient 0.5, diffuse 0.5, alpha 1, specular 1, shininess 20, indexes
(0, 127.5, 255).

**u.hi 34, 17 words: bind or redefine a light** (`gl_lmbind_light`, `sub_F15C1A0`):

| Word | Field |
|---|---|
| 0 | the light: 0-7 for LIGHT0-LIGHT7 |
| 1-3 | AMBIENT |
| 4-6 | LCOLOR (the light's diffuse and specular colour) |
| 7-10 | POSITION x, y, z, w (w = 0: a direction) |
| 11, 12 | SPOTLIGHT: exponent, spread (degrees; 180 = no spot) |
| 13-15 | SPOTDIRECTION |
| 16 | which fields to take: bit 0 colours, 1 position, 2 direction, 3 spot (an `lmdef` of a bound light sends only what it changed; `lmbind` sends 0xF) |

**The position is transformed by the modelview current when u.hi 34 arrives, the spot direction by
the normal matrix**, and made of unit length (CONFIRMED by injection: a light at (1, 0, 0, 0) bound
under `rotatez(90)` lit +y normals afterwards under the identity; one with the direction (0, 1, -1)
bound under diag(1, 4, 1) lit the point in front of it as (0, 1/4, -1) does; ge.u's sub_FFEA2308 and
sub_FFEA2580, OpenGL's too). ideas1 binds its lights after its viewing transform (19826-19831).

**A direction (w = 0) stays a direction**: it goes through the modelview's upper 3 x 3 only
(CONFIRMED from sub_FFEA2308; first seen in click6). buttonfly flattens its buttons onto a plane
with a projective `multmatrix` (55234-55237: `translate(0, 0, .125)`, `translate(0, 0, 1.125)`, the
matrix `1.125 0 0 0 / 0 1.125 0 0 / 0 0 1.125 -1 / 0 0 0 0` (w' = -z), `translate(0, 0, -1.25)`; the
product maps every point to z = 0.125 and has the upper 3 x 3 diag(1.125, 1.125, -0.125)), then
binds its light (-1.5, 2, 0.4, 0) under it (55238) and draws the buttons rotated 180 degrees
(`rotatex(-180)`, `rotatez(180)`). The full 4 x 4 would make the light the point (4.22, -5.63,
0.125), lighting the bevels at the bottom right. The GEs' bevels (buffer 0 at the trace's end: the
purple material, ambient 0.9 0.5 0.9 under the model's 0.1) give N.L = 0.0177 for the face, 0.1059
for the top bevel, 0.0837 for the one on the left and 0 for the right and bottom: the direction
(-1.6875, 2.25, -0.05) normalised, with N the inverse transpose of that 3 x 3 (normal z scaled by
-8) and the normals renormalised, gives 0.0178, 0.106 and 0.0839. A positional light under a
projective modelview isn't in the corpus (the HLE: M p, GUESS).

**u.hi 35, 1 word:** unbind light n (CONFIRMED by injection). **u.hi 33, 1 word** (the float of
0xDEADBEEF): unbind the back material.

**u.hi 36, 8 words: the lighting model** (`gl_lmbind_model`, `sub_F15C58C`):

| Word | Field |
|---|---|
| 0-2 | AMBIENT |
| 3 | LOCALVIEWER: 0 / 1 (libgl: 1 when the value >= 0.5) |
| 4 | TWOSIDE: 0 / 1 |
| 5, 6 | ATTENUATION: k0, k1 (clamped >= 0) |
| 7 | ATTENUATION2: k2 |

**u.hi 32, 1 word:** 1.0 lighting on, 0.0 off. libgl sends it when "a material and a model are
bound" changes.

**u.lo 4D, 1 word:** `lmcolor` mode: LMC_COLOR 0, EMISSION 1, AMBIENT 2, DIFFUSE 3, SPECULAR 4,
AD 5, NULL 6.

### Which vertices are lit

**While lighting is on, the GE lights a vertex unless lmcolor is LMC_COLOR and a colour command
came after the last normal.** Such a vertex is unlit: it takes the current colour, alpha
included (cpack's top byte, c4f's a, 1 for c3f and RGBcolor). LMC_COLOR is the default, and the
only mode td_sf sends. Measured by injection into ep4's state (the vertex table's colours; a
material that lights to (0.6, 0.7, 0.8, 0.6) and the cpack 0x20FF0B00), every row CONFIRMED:

| Before each vertex (LMC_COLOR) | The vertex |
|---|---|
| n3f, v3f | lit: the material's colour and alpha |
| cpack, v3f (or c3f, c4f, RGBcolor u.lo 1B, or u.lo 25's colour), no normal in the primitive, after a lit one | unlit: cpack's (0, 0.043, 1, 0.125) |
| n3f before `bgnpolygon`, nothing inside | lit |
| n3f then cpack, before `bgnpolygon` or inside | unlit |
| cpack then n3f, before or per vertex | lit |
| n3f / cpack / n3f, one each, in one primitive | lit, unlit, lit (Gouraud between them) |
| v3f with nothing of its own | as the vertex before it: lit with the last normal, or unlit |
| u.lo 26 (n3f and v3f in one) | lit |
| `color` (u.lo 23) in RGB mode | lit (it changes nothing in RGB mode) |
| `color`, `colorf` (u.lo 23, 24) in colour-index mode, after the last normal | unlit: the index (5.3 and 6.2) |

- **Only normals and colours change it.** Between a cpack or an n3f and the vertex, none of
  lighting off and on (u.hi 32), a material (u.lo 4B), a light (u.hi 34), the lighting model
  (u.hi 36), lmcolor, t2f, a translate or a primitive's end changed which way it went
  (CONFIRMED).
- **The mode is the one at the vertex.** Under the other modes a colour command doesn't unlight
  (below), but a colour sent under DIFFUSE or NULL and then lmcolor COLOR made the next vertex
  unlit (CONFIRMED).
- **On td_sf's own state** (SolidView's context, replayed to its X-ray pass, the u.hi 41 {SA,
  MSA} at 8070190, the 7,146th u.hi 41, then fed that command, its material and the trace's
  polygons): its body (8070161-8070170, n3f + v3f) came out lit, (0.235, 0.276, 0.255, 1); its
  X-ray polygon (8072236-8072245, cpack + v3f) unlit, each vertex its cpack (0, 0.153 ..., 1,
  0.1255), as the JIT draws it; the same polygon with an n3f after each cpack lit (CONFIRMED).

**HLE:** a bit per context, "a colour since the last normal" (`gls.cbit`): set by u.lo 1A, 1B, 1E,
22 and 25, in colour-index mode by 23 and 24 (and, INFERRED, the other colour forms u.lo 1C-21,
which the HLE doesn't carry out), cleared by u.lo 19 and 26, untouched by everything else. A
vertex is lit when lighting is on and not (lmcolor is COLOR and the bit is set). It is a property
of each vertex (its word 11, which gl.vert reads): one primitive can mix lit and unlit vertices
(none of td_sf's does: SolidView's polygons are all n3f or all cpack).

### The equation

Measured by injection: lit vertex colours from the vertex table for chosen materials, lights and
normals (eye space, viewer at +z unless LOCALVIEWER). Everything below matched to four places
(CONFIRMED) except the specular term's shape, LOCALVIEWER (only checked to give 0 where it
should) and LCOLOR in the specular term (every specular test used a white light):

    c = emission + ambient_m * ambient_lmodel
        + sum over bound lights of  ambient_m * ambient_l
                                  + att * spot * ( diffuse_m * lcolor * max(N.L, 0)
                                                 + specular_m * lcolor * spec(N.H, shininess) )
    alpha = the material's ALPHA (the current colour's under lmcolor DIFFUSE and AD);
    each channel at most 1 (one below 0 stays below 0: CONFIRMED, fed back)

- **att** = 1 / (k0 + k1 d + k2 d^2) for a positional light at distance d; 1 for a direction
  (0.3333 at d = 2 with k0 = k1 = 1; 0.5 with k1 = 1 alone; 0.2 with k0 = k2 = 1). **The light's
  ambient term is outside att and spot** (CONFIRMED by injection into ep4's state: a light
  ambient lit 1.0 with ATTENUATION (0, 1) at distance 2, and outside a spread; OpenGL's is put right
  in part: [hle-opengl.md](hle-opengl.md#the-ambient-of-a-near-light)).
- **spot** = (cos of the angle between SPOTDIRECTION and light -> vertex) ^ exponent, 0 outside the
  spread (exponent 2, spread 45: 0.913 at 14 degrees off axis, 0 at 51, N.L included), the power the
  GE's own ([The GEs' powers](#the-ges-powers)). **Only a positional light is a spot or
  attenuated**: the light commands' position routine (ge.u sub_FFEA2308) clears the light's local,
  spot and attenuation flags when w is 0, and the spot and attenuation routines (sub_FFEA1370,
  sub_FFEA25F8) need the local one (read 2026-12-03; CONFIRMED for OpenGL's lights by injection,
  hle-opengl.md "The equation"; IRIS GL's take the same routines). gl.vert does the same for both.
- **N** is the normal as the [normal matrix](#normals-the-normal-matrix) leaves it: not
  renormalised by default, so a normal of length 0.5 halves the diffuse term.
- **H** = normalize(L + V), V = (0, 0, 1), or towards the eye with LOCALVIEWER.
- **spec** approximates (N.H)^shininess. Measured with specular 1:

  | shininess | angle 0 | 5 | 10 | 15 | 20 | 30 | 40 | 50 | 60 |
  |---|---|---|---|---|---|---|---|---|---|
  | 1 | 1.0000 | 0.9961 | 0.9843 | 0.9648 | 0.9374 | 0.8630 | 0.7652 | 0.6399 | 0.4990 |
  | 2 | 1.0000 | 0.9851 | 0.9629 | 0.9265 | 0.8767 | 0.7485 | 0.5837 | 0.4101 | 0.2480 |
  | 10 | 0.9820 | 0.9469 | 0.8482 | 0.7040 | 0.5289 | 0.2364 | 0.0694 | 0.0120 | 0 |
  | 50 | 1.0000 | 0.8133 | 0.4560 | 0.1739 | 0.0441 | 0 | 0 | 0 | 0 |
  | 128 | 1.0000 | 0.6061 | 0.1400 | 0.0116 | 0 | 0 | 0 | 0 | 0 |

  Within 0.02 of pow (cos 20 ^ 10 = 0.5367), small values flushed to 0, and shininess 10 at
  angle 0 gives 0.982. The GE's method: a table ([The GEs' powers](#the-ges-powers), which gives
  every value above to 0.0001). **Shininess 0 turns the specular term off** (pow would give 1).
  The HLE: pow, 0 for shininess 0 (Ty kept pow, 2026-11-28).
- **lmcolor** (u.lo 4D): with EMISSION, AMBIENT, DIFFUSE, SPECULAR or AD the current colour
  (`cpack`, `c3f` ...) replaces that material colour (AD: ambient and diffuse; DIFFUSE and AD its
  alpha too) and the vertices stay lit, whatever the order of colours and normals; with NULL (6)
  colour commands change nothing (CONFIRMED by injection for all seven, without saturating:
  `exp_litwhen2.py`). The colour goes in at each colour command, at the lmcolor command and after a
  u.lo 4B (a material sent after the colour kept it), and stays in the material when the mode goes
  back to COLOR (CONFIRMED, `exp_litwhen4.py`). With COLOR (0) colour commands don't touch the
  material: they make the vertices after them unlit, until the next normal ([Which vertices are
  lit](#which-vertices-are-lit)). **The front material alone takes the colour**; the back does while
  it has none of its own, since u.hi 33 points it at the front's (sub_FFEA2998). CONFIRMED from
  5.3's code and by 600 random triangles lit on both sides, on 5.3 + 918 and 6.2.
- **Two-sided** (TWOSIDE = 1): a back-facing polygon (clockwise, as for `backface`) is lit with
  the back material (the front one if none is bound) and the normal negated (CONFIRMED: back
  material (0, 1, 0) drew green; with none, a back triangle with normals +z came out black,
  with -z lit).
- **Lighting off** (u.hi 32 0.0): the vertex takes the current colour (the GEs' is the last normal's
  lit one until a colour command comes: [re-hle.md](../re-hle.md#readbacks)).
- In colour-index mode the material's COLORINDEXES give the index:
  [Colour-index lighting](#colour-index-lighting).

**Checked** (2026-12-31): random points and triangles, their matrices, materials, lights, models and
lmcolor's modes random too, venice JIT's colours against gl.vert's run on the processor, on 5.3 +
918's and 6.2's microcode: all of 1,200 points within 16 / 4095, what the power tables' steps make.

### The GEs' powers

spec(N.H, shininess) and the spot's power are tables the GE fills when the material or the light
changes (CONFIRMED from `ge.u`'s code, IDA with the `i860xp` module, IRIX 5.3's addresses; 6.2's
1998 `ge.u` has the same per-vertex code instruction for instruction, the same fill routine and
the same constants; 2026-11-28):
- **The integer exponent n** (0..128): IRIS GL's material and light commands truncate
  (`ftrunc(shininess)`, sub_FFEA1858; `ftrunc(exponent)` in GE_LIGHT, 0xFFEA41FC), OpenGL's
  round (`ftrunc(x + 0.5)`: GE_OPENGL_MATERIAL 0xFFEF0F68; sub_FFEA43E8's SPOT_EXPONENT,
  0xFFEA47A8, reached from the OpenGL commands' code: INFERRED as glLight's); the table builders
  clamp it to 0..128.
- **x0[n]** = 0.002^(1/n) to six digits, a 129-entry table in `.data` (5.3: 0xFFF15C6C; 6.2:
  0xFFEFC258, the same words): below x0, x^n < 0.002, and the power is 0 ("small values flushed").
- **Specular** (sub_FFEA11D8): 256 entries over [x0, 1]; scale = 255 / (1 - x0) (`frcp` and two
  Newton steps), step = 1 / scale. The vertex takes entry trunc((N.H - x0) scale) (0 below x0) on
  the one-light path (one light, at infinity; 6.2's 0xFFE6A160), and the nearest entry on the
  rest (0xFFE6B1C0, `pfix` under round-to-nearest, 0 where N.H < x0: CONFIRMED in colour-index
  mode, probe cl3's 1,170 lookups in the reference model; RGB's is the same code, INFERRED),
  **no interpolation**: shininess 10 at angle 0 lands on entry 254 (the float product falls just
  short of 255), 0.998185^10 = 0.982. IRIS GL's shininess 0 sets x0 = 1.01, so nothing passes;
  OpenGL's leaves x0 = 0 and every entry 1 (the context's word at +0x6BC0 decides: INFERRED as
  the OpenGL flag, from the measured rules). The builder builds only for an exponent other than
  the last one built, -1 in a new context; OpenGL's tables are built at GE_COLORMODE in RGB mode
  and at GL_SHININESS ([hle-opengl.md](hle-opengl.md#colour-index-lighting)).
- **Spot** (sub_FFEA1370, called by the light commands): none when the exponent is 0 and the
  cutoff exactly 180; otherwise 32 entries over [lo, 1], lo = max(x0[n], cos(cutoff)) (the
  cutoff times float32(pi / 180), the cosine in double), at most 0.9999; step = (1 - lo) / 31,
  scale = 0.9999 / step. t = (cos - lo) scale, 0 below 0; **linear** between entries trunc(t)
  and trunc(t) + 1. A cutoff of 180 with an exponent still makes a spot (cos^n, 0 below x0).
- **The fill** (0xFFE6B828, dual-instruction mode): x for entry k from four chains of float32
  adds (x0, x0 + s, x0 + 2s, (x0 + s) + 2s, then each chain + 4s, which a pipelined add's
  result landing before the instruction's operands are read gives), x^n by binary
  exponentiation in float32 (odd: multiply, n - 1; even: square, n / 2), the last entry 1. It
  writes into the region SGI's `gemem.h` calls `GE_TABLE_BASE` (0x03400000, "Lookup Tables
  Specular/Spotlgt" in its map; [re-ge.md](../re-ge.md#geus-page-tables)).

CONFIRMED by injection, both microcodes: a Python model of the above (scratch `spec/gemodel.py`)
gives the reference model's lit colours to 0.001 / 4095 for specular and 0.005 for spots (IRIS GL
lighting in ep4's and shad62's states, 270 triangles each, read from flat triangles' start
fields; OpenGL's in bt2's, 270 vertices each from the vertex table: 0.000 and 0.031), where pow
is 77 and 11 away. The GE's N.H is its own arithmetic (its normal matrix, `frsqr` and Newton
steps): where an HLE vertex's N.H differs from it by a few ulps across an entry's boundary, the
specular steps by a whole entry (83 / 4095 for shininess 40 near 1). The HLE keeps GL's pow for
both (Ty, 2026-11-28: re-hle.md "The GEs' powers"), **of
the GEs' integer exponents** (2026-11-28, gl.vert `gexp`: IRIS GL's truncated, OpenGL's rounded,
0..128): chess's board materials have SHININESS 0.2, which the GEs take as 0, no specular term
(re-hle.md "The GEs' powers"). Also as the GEs, a spot exponent of 1 or more
with a cutoff of 180 is a spot, cos^n.

### Past the table's end

A normal longer than 1 can bring N.H past 1, and the GEs don't hold the lookup inside the specular
table: they read what lies behind it (CONFIRMED 2026-12-31 from 5.3's code, a dump of that memory
and injection on 5.3 and 6.5.22, for OpenGL's lighting and IRIS GL's, in RGB and in colour index). A
context's 4 KB there hold the front's 256 entries, the back's 256, then the eight lights' spot
tables of 32 each, then zeros. So past 1 a highlight falls back to 0 and rises again by the back
material's table: a ring with a dark middle.
- **How far on**: y = (N.H - x0) 255 / (1 - x0). The general routine takes the entry nearest y; the
  one-light path makes the index from a float's bits and cuts off: y below 256, 256 + (y - 256) / 2
  below 768, 512 + (y - 768) / 4 from there.
- **HLE** (gl.vert `spec_past`): the back's power at that entry for a front face, 0 past the back's
  end and for a back face; the back's table is there when it was built (OpenGL), or while a back
  material with a shininess is bound (IRIS GL).
- **A scale for exponent 0** has x0 1.01 and M 500: where N.H passes 1.01 the GEs read entry (N.H -
  1.01) 500 of the table there is. Colour-index lighting's one-light path comes to that with a table
  of its own, when the light came before the material ([below](#colour-index-lighting)): the HLE the
  same (CONFIRMED by injection 2026-12-31 on 5.3 and 6.2, N.H up to 1.52).
- **Differences kept**: behind the back's table the GEs read the lights' spots', the HLE 0; in IRIS
  GL the back's table stays in memory after u.hi 33 and after a back material of shininess 0, and an
  RGB front of shininess 0 reads its own last table where N.H passes 1.01. In colour-index mode a
  back material builds no table: behind the front's the GEs find an older one of the front's or
  none, by the order of the commands (OPEN).

### Colour-index lighting

In colour-index mode the GEs light with the RGB lighting's code and make an index from it
(IRIX 6.2's 1998 `ge.u`, read 2026-12-04/05; CONFIRMED from its code and in the reference model).
GE_CI_MATERIAL puts COLORINDEXES' three words, a, d - a and s - a, into the RGB lighting's
material slots, and IRIS GL's GE_LIGHT makes every light's ambient, colour and specular 1.0 in
colour-index mode. Each light l then gives D_l = att spot max(N.L, 0) and, where N.L > 0, T_l, its
specular table's value, and S_l = att spot T_l; the lighting leaves R = a + sum S_l (s - a),
G = sum D_l (d - a), B = sum S_l (read at 0xFFE6BF20), and one of three outputs makes the index:

- **The one-light path** (one light bound, at infinity, whatever the light model says:
  `sub_FFE9A7C0`): 0xFFE6AA70 takes R + G (1 - B), GL's a + D (1 - S) (d - a) + S (s - a), **not
  held to s** (probes cl1, cl2: up to 56 with s 30). Its specular lookup floors j and takes x0 and
  the scale M from where they were last made: GE_LIGHT, GE_UNBIND_LIGHT and GE_LMODEL (u.hi 34,
  35, 36) or an RGB material, never a colour-index material (`sub_FFE9C380`, `sub_FFE9B828`), while
  the table itself is the material's own, built again at each of those but for exponent 0, which
  keeps the last. So a colour-index material sent after the light keeps the exponent the light found
  (probe cl2; CONFIRMED by the JIT's images): the HLE keeps both exponents, the lighting block's
  word 29 bits 19:12 the table's and 27:20 the scale's.
- **The rest, IRIS GL's**: GL's 1 - S light by light. Under the flags word's 0x02000000 (which
  GE_COLORMODE sets in an IRIS GL context's colour-index mode: all of probe cl3's lookups take
  it, none of gt5's RGB lighting) 0xFFE6B410 takes D_l T_l (d - a) from R, and 0xFFE6BED8 holds
  R + G to s: the index is a + sum (D_l (1 - T_l) (d - a) + S_l (s - a)), at most s. CONFIRMED:
  the reference model's R and G at cl3's 1,056 vertices (local lights, attenuation and a spot
  among them) within float rounding. The lookup rounds j (`pfix`) and gives 0 where c < x0, with
  the material's own x0 and M.
- **The rest, OpenGL's**: 0xFFE6BFA0 takes R + G (1 - B), at most s, and s where B is past 1.0
  ([0x3544]); OpenGL's light set-up weighs a light's diffuse and specular colours as
  (0.30 R + 0.59 G) + 0.11 B in float32 (0xFFE9D7A8). OpenGL's table:
  [hle-opengl.md](hle-opengl.md#colour-index-lighting).

No ambient term (a alone where N.L <= 0, whatever the model's and the lights' ambient: igl's
ci_light, 32 there under the model's 0.2 and the light's 1.0; INFERRED), no local viewer and no
two-sided lighting (the light model's set-up, `sub_FFE9DC80`, clears both in colour-index mode:
CONFIRMED from its code). gl.vert `lit_ci` is this, with GL's pow for the table (Ty, 2026-11-28:
[The GEs' powers](#the-ges-powers)). The table's steps then leave an index either way where the GEs'
entry falls on the other side of a boundary, and up to 5 higher under the one-light path in cl1's
cell of indexes (1000, 4000, 4095), the probes' approved differences (cl1-cl3,
tools/re/probes/probes.txt). igl's ci_light in gt5 is the JIT's pixel for pixel, and 1,200 random
points each on 5.3 + 918's and 6.2's microcode come within one index of the JIT's, of 4,095. Past
the table's end the lookup goes on as in RGB ([Past the table's end](#past-the-tables-end)).

## Depth cueing: u.hi 51, 52

`depthcue(b)` is **u.hi 51** (1 word, 0 / 1); `lRGBrange` (RGB) and `lshaderange` (colour index)
send **u.hi 52** (8 words), the ramp as libgl works it out: zmin and zmax (floats, in the depth's
units: igl's are its window's whole range, -2147479552 .. 2139095040), then a slope and an offset
for R, G and B in the GEs' colour units (0 .. 4095; `lshaderange`'s index in R, G and B 0). gt5's
igl `lRGBrange(255, 255, 0, 0, 40, 160, zmin, zmax)` came as slopes (9.55e-7, 8.06e-7, -5.99e-7) and
offsets (2051.75, 2372.13, 1282.74): (0, 40, 160) at zmin and (255, 255, 0) at zmax. ge.u (6.2's,
CONFIRMED from its code): GE_RGBRANGE keeps the words at ctx+0x57A4 / 0x57A8 (zmin, zmax),
0x5784-0x578C (slopes) and 0x5794-0x579C (offsets); GE_DEPTHCUE keeps the switch at ctx+0x57AC and
puts a colour stage into the vertex chain (ctx+0x3EF0): 0xFFE8C060 in RGB mode, 0xFFE8C1B8 in
colour-index mode. For each vertex the stage takes its window depth (the double at +0x70) as a
float, clamps it to [zmin, zmax], and writes z x slope + offset (float32, the product rounded before
the add) into R, G and B (+0x60-0x68; colour-index mode the index alone), alpha kept. The raster
stores an index's integer part, and the stage adds no 1/2 (`colorf`'s does: [The colour
commands](#the-colour-commands)), so a depth-cued index is truncated. **HLE** (2026-12-04,
`hgl_depthcue`, `hgl_rgbrange`, `dc_colours` at `rec_flush`): each vertex of a record drawn while
depthcue is on gets those colours on the CPU, its window depth from the record's matrix and the
depth's scale and offset (the clip z / w, in double, as `hgl_cmov`); the index is handed to gl.frag
1/2 less, as gl.frag rounds. A lit record is drawn unlit: the stage follows the lighting's in ge.u's
chain and its colour replaces the lighting's (CONFIRMED 2027-01-01 from the templates of the chains
in 5.3's and 6.2's ge.u: clip test, lighting, texture, the projection with the clip, colour index,
pixel grid, depth cue). It runs after the clip too, so that the GEs cue a clipped vertex by its own
depth, where the HLE gives it the record's interpolation. GUESS: characters aren't cued. gt5's igl
depthcue and ci_depthcue: 0 pixels past 16/4095 and 0 differing indexes against venice JIT.

## Fog: u.hi 54, u.hi 53 (fogvertex)

`fogvertex(mode, params)`: **u.hi 54, 6 words**, the definition: the mode (IRIX 5.3's
GL/glconsts.h: FG_VTX_EXP 2, FG_VTX_LIN 3, FG_PIX_EXP 4, FG_PIX_LIN 5, FG_VTX_EXP2 6, FG_PIX_EXP2
7), then two parameters, then R, G, B; **u.hi 53, 1 word**, FG_ON as 1.0 (FG_OFF 0.0, GUESS).
td_sf's skyfly sends u.hi 54 {7, 0.025, 0.025, 0.779, 0.783, 0.992}, then u.hi 53 {1.0}: per-pixel
EXP2 fog of density 0.025 toward a pale sky blue, the density in both parameter words (INFERRED:
libgl's layout for an EXP mode; the LIN modes' start and end, in that order, GUESS). u.hi 55
(~6 words, `fogvertex` too) isn't in the corpus.

The RE applies it per fragment from the depth through a table the GEs load (re-raster.md "Fog",
FITTED 2026-12-01 to the GEs' tables: every entry within 1): IRIS GL's EXP is e^(-5.5 density z) and
EXP2 e^(-5.5 (density z)^2), 5.5 times GL's exponent; its LINEAR modes are GL's (start, end, in that
order: CONFIRMED the same way); OpenGL's glFog is GL's own. The reference model fogs triangles by
the table, and so does the JIT's raster, a pixel's entry alone. The HLE moves the colour toward the
fog's by f of the eye distance |eye z|, LINEAR (end - z) / (end - start), EXP e^(-density z), EXP2
e^(-(density z)^2), IRIS GL's density scaled by 5.5 or sqrt 5.5 (`hgl_fogdef`), the alpha kept, RGB
only; the vertex modes drawn as the pixel ones (the GEs build the same table). The HLE makes the two
entries of the GEs' table around each pixel's depth from these and takes f between them (gl.frag
`fog_ent`, FITTED to SGI's images of newtoy's fog tests: re-raster.md "Fog"); with no projection
(IRIS GL's single matrix mode) f stays GL's continuous one. gfx.inc's fog block carries the mode,
the parameters, the colour, the modelview's z row (gl.vert's eye z) and the projection's terms.

## Depth, buffers and clears

### u.hi 3E (5 words): zbuffer

| Word | Meaning (`gl_zbuffer_resolve`) |
|---|---|
| 0 | wstate + 0x124: the depth bits, 0x20 in the corpus |
| 1 | wstate + 0x13C: the stencil bits (0; bt2's OpenGL 8, igl's window on the Crimson 8): with 0, `sclear` writes nothing ([u.lo 85](#ulo-85-3-words-clear)); `swritemask`'s mask is cut to them ([Write masks](#write-masks-ulo-82-uhi-00-ulo-83-ulo-84)) |
| 2 | **the depth test on (1) / off (0)** |
| 3, 4 | two flags (multisampled depth resolve; GUESS), 0 in the corpus |

- Before it libgl sends u.hi 41 (the blend factors again).
- Word 2 is the raster's 0x8000 bit 13 (CONFIRMED by injection).
- **With the test off the GE sends no depth plane and nothing is stored** (CONFIRMED: no 0x21
  register without it; [re-raster.md](../re-raster.md#depth-z) on why the raster must not store).
- ideas1 turns it on and off every frame (1,602 u.hi 3E); ep4 and click6 never on.

### u.lo 95 (1 word): zfunction

func & 7: ZF_NEVER 0, LESS 1, EQUAL 2, LEQUAL 3, GREATER 4, NOTEQUAL 5, GEQUAL 6, ALWAYS 7; sent
in NORMALDRAW only. 0x8004 bits 5:3 (CONFIRMED by injection). Stored and new depths compare as
signed 32-bit values ([re-raster.md](../re-raster.md#depth-z)). The corpus: LEQUAL.

### u.lo 85 (3 words): clear

| Word 0 | Words 1, 2 | Call | Clears (JIT, CONFIRMED by injection) |
|---|---|---|---|
| 3 | 0, 0 | `clear` | the draw buffers to the current colour (RGB rounded, x 4095; its alpha byte x 4095 / 255 rounded into the alpha planes: cpack(0x40...) 0x404) or index |
| 3 | 1, colour | `czclear` outside NORMALDRAW | in PUPDRAW, OVERDRAW and UNDERDRAW the mode's planes to the colour word's index under every bit, and the depth ([The draw modes](#the-draw-modes-pupdraw-overdraw-underdraw); probe pl3) |
| 2 | 0, 0 | `zclear` (NORMALDRAW only) | the depth to 0x7FFFFFFF; nothing under `zwritemask(0)` (probe mc3) |
| 4 | cval, zval | `czclear` in NORMALDRAW | the colour to cval (0xAABBGGRR, x 4095 / 255 rounded: 0x00FF8001 -> 16, 2056, 4095; AA the alpha planes the same way, 0x80 -> 0x808) and the depth to zval, the raw 32-bit value (0x12345678 stored as is), whether the depth test is on or not, and every bit whatever `wmpack`, `writemask` and `zwritemask` (probe mc3) |
| 1 | 1, sval | `sclear` (NORMALDRAW only) | the stencil to sval's low 8 bits through `swritemask`'s mask, over the screen mask; nothing while u.hi 3E's stencil bits are 0, as in the 5.3 corpus's windows (CONFIRMED by injection into gt5's igl state, 8 stencil bits: probe sc1) |
| 6 | word, value halves | `gl_wordclear` | one pixel word of every pixel to a value (a diagnostic's; CONFIRMED from ge.u's code). Nothing in venice HLE |
| 7 | 0, 0 | `gl_ms_init_pixels` (NORMALDRAW only), OpenGL's `glTagSampleBufferSGIX` | nothing: every sample tagged, so that depth tests against it pass until a colour is written into it; nothing without samples ([re-raster.md](../re-raster.md#multisampling)). venice HLE makes the samples' depth the farthest ([re-hle.md](../re-hle.md#multisampling)) |

- **Where:** the screen mask (u.hi 2F) clamped to the window, not the viewport (a mask larger than
  the viewport cleared the whole mask). And the clip ID for an obscured window.
- **Which buffers:** u.hi A2's (both banks with two buffers, none with none).
- **The masks** (2026-12-05, by injection into gt5's igl cells; CONFIRMED from ge.u's code for
  czclear): `clear` writes under `wmpack` / `RGBwritemask` (the 12-bit masks above) or, colour
  index, `writemask` (as libgl sends it; 0xFFF a plain fill), as ge.u's masked fills, and nothing
  under a mask of no bits; `zclear` writes nothing under `zwritemask(0)`; `czclear` writes every
  colour bit and the depth whatever the three, as ge.u's czclear routine turns them on for its run
  (in a window without a depth buffer, u.hi 3E's word 0 being 0, it writes the colour alone, seen by
  injection 2027-01-01; venice HLE writes a depth there too, which nothing in such a window shows)
  (5.3's sub_FFE849E0, 6.2's sub_FFE859E0; OpenGL's glClear(COLOR | DEPTH) goes there too). venice
  HLE's (`hgl_clear`, `clr_mask`; probes mc2 and mc3;
  [re-raster.md](../re-raster.md#masked-writes-glclear-under-glcolormask)).
- ideas1 clears with `clear` then `zclear` each frame; ep4 and click6 `clear` only.

- **A pattern** (`setpattern`, u.hi 7B and 7A): `clear` takes it, as polygons do: the GEs draw a
  polygon over the screen mask, and only the pixels at the pattern's 1 bits change (CONFIRMED from
  5.3's `sub_FFE85998` -> `sub_FFE89240` and by injection on 5.3, 6.2 and 6.5.22, probes cl4 to cl6;
  SGI's demo bongo clears with 1 bit in 16, which leaves its frames' trails). `wmpack`,
  `RGBwritemask` and `writemask` hold for it bit by bit, in both colour buffers if both are drawn
  (probe bb3), and nothing else does: not the depth and alpha tests, blending or a logic op, which
  polygons heed. In PUPDRAW, OVERDRAW and UNDERDRAW it is the same, in the mode's planes ([The draw
  modes](#the-draw-modes-pupdraw-overdraw-underdraw); probe pl4). `zclear`, `czclear` and OpenGL's
  clears don't take it. venice HLE's (`hgl_clear`, `edge_geo`) is one glyph of the window's size,
  whose 32 rows repeat.

### u.hi A2 (8 words): loadbanks, the draw and read buffers

| Word | Meaning (`gl_loadbanks`) |
|---|---|
| 0 | wstate + 0x68: 1 in the corpus |
| 1 | the draw mode: NORMALDRAW 0x10, PUPDRAW 0x20, OVERDRAW 0x40, UNDERDRAW 0x80, CURSORDRAW 0x100 |
| 2 | how many colour buffers to draw: 0, 1 or 2 (stereo up to 4) |
| 3-6 | the physical banks drawn: 0 or 1, word 3 the one whose pixel a blend or a logic op takes for all of them ([re-raster.md](../re-raster.md#the-draws-buffers)). 0xFFFFFFFF is libgl's bank 4, which `gl_loadbanks` sends as -1 (GUESS: the depth buffer as a colour target, `zdraw`); newton's `backbuffer(FALSE)` sends it with word 2 = 0 |
| 7 | the read bank (0 / 1; -1 = the depth buffer, `readsource(SRC_ZBUFFER)`), `lrectread`'s ([below](#uhi-87-then-uhi-ff-lrectread)) and the one that `acbuf` loads and accumulates from |

- **The words name physical banks, not "front" and "back".** IRIS GL's `swapbuffers` sends u.hi
  72, flips its bank state and sends u.hi A2 again: ep4 alternates {1, 0x10, 1, 0, 0, 0, 0, 0}
  and {1, 0x10, 1, 1, 0, 0, 0, 1} (160 and 159 times), drawing into the bank that isn't shown
  (the kernel's p.hi 1E / 1F then flip the window ID's `BUFFER` bit:
  [re-hle.md](../re-hle.md#what-the-ges-tell-the-host)).
- `frontbuffer(TRUE)` on a double-buffered window: word 2 = 2, both banks (newton in
  [re-raster.md](../re-raster.md#the-draws-buffers)); `backbuffer(FALSE)`: word 2 = 0, a draw that
  writes only depth and stencil.
- CONFIRMED by injection for clears: two buffers cleared both, bank 0 only bank 0, none nothing.
- ov2 (snapshot) sends draw mode 0x40 (overlay) with word 4 = 1 and word 2 = 1: word 4 is unused
  when word 2 is 1 (INFERRED). In OVERDRAW word 3 is the overlay's bank, and GE_LOADBANKS (IRIX
  6.2's `sub_FFE81B08`) sends the plane masks again for it, for OVERDRAW alone
  ([The draw modes](#the-draw-modes-pupdraw-overdraw-underdraw)).
- **Word 7** is a physical bank too: libgl's `gl_readsource` keeps the source (SRC_BACK only when
  double-buffered, SRC_ZBUFFER only with a z-buffer) and `gl_loadbanks` turns SRC_AUTO, FRONT and
  BACK into its front or back bank, SRC_ZBUFFER into its bank 4, sent as -1. ge.u puts it in the
  raster's 0x8040: low bits 0x3FF3FFEF for 0, 0x...EE for 1, and for -1 the bank that the window's
  depth begins in: 0x...EE, 0x...ED or 0x...EC by the layout (CONFIRMED by injection:
  [re-raster.md](../re-raster.md#depth-and-stencil-reads)). nt1's newtoy reads bank 1 or bank 0 test
  by test, as its last A2 says.

### u.hi 40 (1 word): ildraw

`ildraw(n)` names the buffer that the context draws into: 0 the window, 1 and up one of the hidden
buffers that `ilbuffer` gets for the ImageVision Library (`libil`, which IRIX 5.3's `imgview` draws
its pictures with). Neither call is in `gl.h`; `readsource`'s `SRC_ILBUFFER_1` to `_16` (1000 to
1015) are the same buffers.

- **libgl** (CONFIRMED from its code). `gl_g_ilbuffer(n)` asks the kernel for 3 n banks
  (graphics ioctl 0x271D, {1, 3 n}) and keeps a third of the number it gets at wstate + 0x60.
  `gl_g_ildraw(n)` does nothing while that is 0. Otherwise it keeps n at wstate + 0x64, sends u.hi
  40 {n}, then works out the banks again: in imgview's stream a u.hi A2 follows each u.hi 40.
- **The CP** (0x31F3 in patch 918's `cp.u`) sends every GE `GE_ILDRAW` (0x128), slot 1 the word.
- **The GEs** (patch 918's `ge.u`, 0xFFEAD1C0; CONFIRMED from its code) keep the word at ctx +
  0x6CF8. When it goes from 0 to another value, the window's origin and size are put aside and 0, 0
  and 1600 x 1200 take their place; when it goes back to 0 they return. While it isn't 0,
  `GE_LOADBANKS` (u.hi A2) sets one bank whatever its words say and turns the window-ID test off
  (0x8318 bits 1:0), and the bank's number is counted down from a limit (0xFFFA0F58), three a buffer
  (`sub_FFE80090`, `sub_FFE875D8`). The limit is the number of words of a pixel, so the buffers are
  its last words, three each, buffer n from that number less 3 n on (CONFIRMED 2027-01-01 from
  6.5.22's ge.u, whose block fills multiply a tile's number by the same variable, 0xFFF8E138).
- **In venice JIT** (CONFIRMED 2026-12-15, injections into load3d's IRIS GL window, whose origin is
  (20, 472)): after u.hi 40 {1} or {2} an image at (10, 10) goes to (10, 10) of the screen's
  coordinates; after u.hi 40 {0} it goes to the window's (10, 10), as it does with no u.hi 40.
- **HLE:** the word is taken and nothing is done with it. `imgview` sends only 0 (114 times in
  iv53), which changes nothing. OPEN: a program that draws into a hidden buffer would have its
  drawing in its window; no recording has one.

### The draw modes: PUPDRAW, OVERDRAW, UNDERDRAW

`drawmode` sends u.hi A2 with word 1 the mode (PUPDRAW 0x20, OVERDRAW 0x40, UNDERDRAW 0x80), and the
GEs draw in the popup planes, the overlay or the underlay: the raster's plane state, the planes
0x800E / 0x800F name ([re-raster.md](../re-raster.md#overlay-underlay-and-popup-planes)). Found
2026-12-06 in IRIX 6.2's ge.u and by injection into gt5's igl overlay cell, read as venice JIT's
raster stream (probes pl1-pl3).

- **The plane masks** (ge.u's writemask routine, IRIX 6.2's `sub_FFEB2060`, the Crimson's master
  build's `sub_FFEA7548`; CONFIRMED from their code): from the current plane mask M (ge.u's
  [0x3374], the colour-index write mask `writemask` sends: [u.lo
  82](#write-masks-ulo-82-uhi-00-ulo-83-ulo-84)), NORMALDRAW 0x800E = 0 and 0x800F = M << 16; in the
  others a value v: PUPDRAW M << 22; OVERDRAW 0 with no colour buffer, M for bank 0, M << 8 for bank
  1, M << 8 | M for both; UNDERDRAW ((M & P)
  | (~P & 0xFF)) << 16, P = (1 << the window's underlay planes) - 1; then 0x800E = v[31:24] << 24 |
  v[23:16] << 12 | v[15:8] and 0x800F = v[7:0] << 20. So OVERDRAW's bank 0 is 0x800F's bits 27:20,
  bank 1 0x800E's 7:0, UNDERDRAW 0x800E's 19:12 and PUPDRAW its 19:18, the raster's rule for which
  planes. ge.u runs it at u.lo 82 in any mode and at u.hi A2 in OVERDRAW alone: a PUPDRAW or
  UNDERDRAW draw straight after u.hi A2 goes where the last masks name (INFERRED by injection,
  probe pl1's upper left). u.hi 37 resets them to the colour mode's (0x800E = 0, 0x800F =
  0x0FFF0000 in colour index: ov2's OVERDRAW has that until its u.lo 82 {3}).
- **The program:** 0x8040 = 0x3FF3FFEF in PUPDRAW, 0x3FF3FFEE in OVERDRAW and UNDERDRAW (INFERRED
  by injection), 0x8000 with no colour buffer or buffer 0 alone (6.2's OVERDRAW 0x01204000).
- **u.hi 4B** (`cp_auxplanes`, GE_AUXPLANES, 6.2's `sub_FFE821A0`: ctx + 0x6D20, 0x6D24, 0x6D28;
  CONFIRMED from its code): the window's overlay, underlay and popup planes, {2, 0, 2} for the
  4D/480's windows and gt5's, for UNDERDRAW's mask and the clears.
- **Clears** (`clear`, and `czclear`: ge.u's plane clear, 6.2's `sub_FFE86998`, and czclear's
  `sub_FFE859E0`; CONFIRMED from their code and by injection, probes pl1 and pl3): nothing while M
  is 0 or no colour buffer is drawn (u.hi A2's word 2); the index (`clear`'s the current one,
  rounded; `czclear`'s its colour word) clamped to the mode's planes, P = 2^n - 1; a fill of the
  plane words: PUPDRAW word 0's bits 7:6 under M's low 2 bits, OVERDRAW the bank's byte of word 3
  (both banks with two buffers) and its flag in word 0, set where the index isn't 0, whatever M,
  UNDERDRAW word 2's bits 7:0 under (M & P) | (~P & 0xFF), every bit with no underlay planes. In
  OVERDRAW while M isn't P (ge.u's merge flag), and in any of the three while a pattern is on, a
  polygon over the screen mask instead, the index into the planes under the masks, at the pattern's
  1 bits (probe pl4; venice HLE: a Fill with that plane draw, GUESS that the polygon's pixels are
  the box's, or with a pattern a glyph). `czclear` takes M as every bit, with no merge and no
  pattern, and writes the depth from its word 2, the depth alone when no colour buffer is drawn.
- **Draws:** every primitive writes its index into the planes, under the masks. `logicop` applies
  to the planes' value (probe pl2: polygons, a line and `rectcopy` in OVERDRAW, PUPDRAW and
  UNDERDRAW under LO_XOR), and `zbuffer`'s test as in NORMALDRAW (probe pl3, OVERDRAW). An RGB
  window's OVERDRAW index is the colour's red field (GUESS).
- **Copies and reads:** `rectcopy` copies planes to planes; `rectread` and `lrectread` read the
  mode's planes, their value as an index ([u.hi 80](#uhi-80-then-uhi-ff-rectread)), as venice
  JIT's reads in the raster's plane state do (GUESS for the hardware).
- **HLE:** `hgl_loadbanks`, `hgl_auxplanes`, `plane_rt` (the masks, gls.pe / gls.pf), `gl_plane`
  (a record's plane a), `pl_clear`; GL records carry the planes in their flags (bit 2, bits 18:17
  the planes, 26:19 the mask: gfx.inc), drawn by gl.frag's plane branch.

### u.hi 72 (1 word, 0): finish

- Sent by `swapbuffers` (before the swap ioctl), `finish` and `gsync` (`gl_swapbuffers`,
  `gl_g_finish`, `gl_g_gsync`).
- The GEs (GE_FINISH, 0x4D4) write passthrough 0x801F = 0xFEEDDEEF, a marker; no host store
  (CONFIRMED by injection; the traces' MPG-side stores have none either: re-hle.md "What the GEs
  tell the host"). **HLE: nothing** (a natural point to flush the draw list); OpenGL's glFinish
  sends {1} and waits ([hle-opengl.md](hle-opengl.md) "Swaps and finish").

### Configuration at gconfig: u.hi 4F, 44, 4B, 4E

| Tag | Words | Meaning |
|---|---|---|
| u.hi 4F | 1 | the pixel layout ([re-raster.md](../re-raster.md#depth-z) "Which words"): 0x0A1C4287 single-buffered, 0x0D28434A double-buffered, and with an accumulation buffer 0x101C440D (one colour buffer, 24 bits: gt5's igl) or 0x1028440D (two, 12 bits: powerflip); the GE writes 0x8005 |
| u.hi 44 | 7 | multisampling (libgl's `gl_multisample_resolve`): {on, `mssample` (`MSS_POINT` 0, `MSS_AREA` 1, `MSS_CENTER_POINT` 2), `msalpha` (`MSA_MASK` 0, `MSA_MASK_ONE` 1, `MSA_ALPHA` 2), `msmask` (a float, negative for its inverse), the samples, their depth bits, their stencil bits}: {0, 0, 2, 1.0, 0, 0, 0} in the corpus (off), {1, 0, 2, 1.0, 8, 32, 0} atlantis's; the GE re-sends the raster's mode words: COVGCtl (0x2A, 0x3F with `MSS_AREA`; 0 off), MaskSel1-4, the alpha-to-mask table (0x4160-0x4167: `MSA_MASK` and `MSA_MASK_ONE`), the sample masks from `msmask` (0x4180-0x4181), alpha to one (0x418F bit 1: `MSA_MASK_ONE`) and the pixel layout (0x8005) (INFERRED 2026-12-07: re-raster.md "Multisampling") |
| u.hi 4B | 3 | aux planes: the window's overlay, underlay and popup planes, {2, 0, 2} ([The draw modes](#the-draw-modes-pupdraw-overdraw-underdraw)) |
| u.hi 4E | 1 | the accumulation buffer's size (`acsize`): 0 in the corpus, 12 in rec8 (powerflip), or 24; ge.u's GE_ACBUFSIZE keeps it |

The HLE's frame buffer has fixed bands (two colour buffers, depth, the accumulators), so these only
say how many buffers the window has, and u.hi 4E whether `acbuf` (and OpenGL's glAccum) does
anything: ge.u's GE_ACBUF does nothing without a buffer of 12 or 24.

## Textures (click6)

buttonfly draws its button labels as textured quads cut from a 256 x 256 font texture: no
`charstr`. The raster side (texture memory, its order, the decode, sampling) is
[re-raster.md](../re-raster.md#textures). The HLE keeps no texture memory of its own: its
downloads go into the JIT's, and a GL record names its texture by the registers u.lo 6D gives,
decoded as the JIT decodes a bind ([re-hle.md](../re-hle.md#gl-draws)).

### u.hi 5E (12 words + data): words into texture memory

| Word | Meaning | click6 16896 / 16899 |
|---|---|---|
| 0 | the destination: bank << 20 \| offset (the raster's 0x3010 = 0x600000 \| word 0, CONFIRMED by injection) | 0 / 0x100000 |
| 1 | an offset in the bank, 2-word units, added to word 0's (0 in click6; td_sf's are 0x2224, 0x88c, 0x3338 ..., each the place a later u.lo 6D names in 0x3010 or 0x1011-0x101D: INFERRED). The GEs send it in the raster's 0x05 word as word 1 << 12 (td_sf: 0x02224000, 0x0088c000) | 0 / 0 |
| 2 | 3: bits 22:21 of register 0x3010 during the load (GE 0x214 ORs word 2 << 21 into it) | 3 / 3 |
| 3 | texture words in this download | 0x888A / 0x2222 (34,954 and 8,738: levels 256, 64, 16, 4, 1 and 128, 32, 8, 2) |
| 4, 5 | the first level's width and height | 256 x 256 / 128 x 128 |
| 6 | the texel format, `venice.h` DST_TEXEL_*: I_16 1, I_12A_4 2, IA_8 3, RGB_5 4, RGBA_4 5, IA_12 6, RGBA_8 7, RGB_12 8, RGBA_12 9 | 3 (IA_8) |
| 7 | 0 | |
| 8 | 0x02461111 (a CP unpacker word, as hle-x.md's u.hi C2; GUESS) | |
| 9 | data words that follow: 32 x chunks, the last chunk padded | 0x88A0 / 0x2240 |
| 10 | chunks - 1 | 0x444 / 0x111 |
| 11 | words per chunk - 1 | 31 |
| 12.. | the data, in libgl's texture-memory order | |

- **The data runs past the tagged store.** The first download's header and 306 words came by the
  store, the rest by two kernel IDMAs (p.hi FC {1}, 21,536 and 13,198 words, each with its 31
  fillers: [hle-x.md](hle-x.md#the-cursor-ulo-ed-phi-fc-1-ulo-ee)): 306 + 21,504 + 13,166 = 34,976 =
  word 9. The HLE's decoder already takes u.hi 5E to the next tagged store and FC {1} as its
  continuation.
- The HLE (`h_texload`) takes word 3 of the word-9 words (the rest is padding) into texture
  memory from word 0's place plus word 1's.
- **Where the JIT puts a download** (since 2026-11-27): 0x3010's bank, at the
  0x05 word's bits 31:12 in 2-word units (INFERRED; shad's copy chunks fit it too). The GEs' 0x3010
  is 0x600000 | bank << 20 | X and their 0x05 is X << 12, X = word 1 here: both carry the offset,
  so it is taken once.

### u.lo 6D (30 words): bind a texture

`texbind` ends in `gl_dotexturing`, which sends u.hi 9D, 64-67 as needed and this as a 3-way
block. The GE writes most words straight to the raster's texture registers (CONFIRMED by
injection, each word changed in turn):

| Word | Raster register | Meaning ([re-raster.md](../re-raster.md#textures)) | click6 |
|---|---|---|---|
| 0 | none seen | flags (CONFIRMED from IRIX 5.3 libgl's code, `sub_F1AAA30`): 1, \| 4 for a 3D or a `TX_I_16` texture (the GEs send the R plane only with it: INFERRED by injection, [re-raster.md](../re-raster.md#lequal-and-bicubic-shadow-maps)), \| 0x10 / 0x20 when s / t wrap `TX_CLAMP` or `TX_SELECT` (0x302, 0x303), \| 0x40 when r does or the texture is `TX_I_16`, \| 0x80 / 0x100 when s / t wrap `TX_SELECT` (shad's 0x75) | 1 |
| 1 | 0x7200 | the texture's type (pairs with the download's format; a 3D texture's is 0x200 \| the 2D type: [re-raster.md](../re-raster.md#3d-textures); a bicubic texture's 0x100 \| it: [re-raster.md](../re-raster.md#bicubic-textures); a shadow texture's 0x400, a bicubic one's 0x500: [re-raster.md](../re-raster.md#shadow-textures)); bits 5:4 the lookup table's mode, 1-3 for `tlutbind`'s table of 2, 3 or 4 components ([re-raster.md](../re-raster.md#texture-lookup-tables)); bits 7:6 and 3:0 a `TV_COMPONENT_SELECT` selection's, which replaces the type's (0, 0x40, 0x80, 0xC0, 1, 0x81, 2 or 0x82: [re-raster.md](../re-raster.md#component-select)) | 3 |
| 2, 3 | none | s and t scale factors: S doubled with word 2 = 2.0, T with word 3 (CONFIRMED) | 1.0, 1.0 |
| 4 | 0x1003 | 5 at 16 bits a texel, 4 otherwise; a bicubic texture's 4 and 3 (CONFIRMED from libgl's tables; INFERRED: log2 of a strip's column pairs, [re-raster.md](../re-raster.md#texturing-on)) | 5 |
| 5 | 0x1005 | the size: log2 W (bits 3:0), log2 H (7:4), a 3D texture's log2 D (11:8); the last mipmap level (15:12) | 0x8088 |
| 6-10 | 0x1006-0x100A | 8 / 9: 0x1008 / 0x1009, s / t clamp to the edge when set (0x80000 - W / H; word 0's bits 4 / 5 with them: perfly, re-raster.md "Clamping"); 10: 0x100A, r's (a 3D texture's, 0x80000 - D, word 0's bit 6 with it) | 0 |
| 11 | 0x300B | the filter: bits 1:0 the minification, bits 6:2 the magnification (0x60 nearest, 0x64 linear, 0x08 sharpen: `TX_SHARPEN`; the others detail and sharpen's or detail's colour or alpha alone), bits 11:9 a detail texture's level + 4 ([re-raster.md](../re-raster.md#sharpen-and-detail); 9 = bilinear and sharpen, buttonfly's font and newtoy's round_pnts) | 9 |
| 12 | 0x3010 | level 0's address | 0 |
| 13 | 0x1011 | level 1's offset | 0 |
| 14-25 | 0x1012-0x101D | the next levels' offsets | 0x4000, 0x1000, 0x4400 ... |
| 26 | 0x101E | a detail texture's place: its offset, as 0x1011's, in the bank level 0 isn't in ([re-raster.md](../re-raster.md#sharpen-and-detail)); a bicubic texture's odd columns', there too ([re-raster.md](../re-raster.md#bicubic-textures)) | 0 |
| 27 | 0x2001 | 1 under `TX_BILINEAR_LEQUAL` or `TX_BICUBIC_LEQUAL`, a shadow texture's test turned round (CONFIRMED from libgl's code, 0x0F1AB900; the GEs pass it as it is: CONFIRMED by injection; [re-raster.md](../re-raster.md#lequal-and-bicubic-shadow-maps)) | 0 |
| 28 | 0x4184 = word \| 2 | the texture environment (8 -> 0xA, modulate) | 8 |
| 29 | 0x418F | 1 where the environment keeps the fragment's alpha: OpenGL's texture of 3 components (by libGLcore's rule every OpenGL decal and texture of 1 or 3 components but an intensity one, an alpha texture too: [re-raster.md](../re-raster.md#a-texture-without-alpha-0x418f)); IRIS GL's one-component texture and every decal (newtoy). The fragment's alpha isn't multiplied by the texel's; a decal still mixes by it ([re-raster.md](../re-raster.md#a-texture-without-alpha-0x418f)). Under a lookup table libgl sets it by the table's mode ([re-raster.md](../re-raster.md#texture-lookup-tables)) | 0 |

(0x1004 is written 0 and 0x100C 0x7FF, 0x249 with every bind; 0x418F 0 for click6's binds. In IRIX
6.2 + patch 2739, 0x418F is word 29 in all 36,309 of GLQuake's binds, 0 and 1: CONFIRMED by trace,
2026-11-29. In IRIX 5.3 + patch 918, newtoy's 14 binds in live run nt1 carry word 29 as follows, and
the GEs write it to 0x418F in the 11 the JIT's replay reaches (CONFIRMED, `getest -t` with
`GETEST_WORDS`, 2026-12-01; the replay sends nothing for tex_loop_blnd_2's three): 1 for the
one-component texture (0x7200 = 4) under modulate and decal and for `RGBA_8` and `IA_8` under decal,
0 for `RGBA_8` under modulate.)

**HLE** (gfx/hlegl.asm `hgl_texbind`): word 29 = 1 sets the texture block's no-alpha bit, which
gl.frag reads as above; word 11's magnification and word 26 reach gl.frag in a textured record's
sharpen and detail block (`xmag_block`: re-raster.md "Sharpen and detail").

### u.lo 31 (2 words): t2f; the texture matrix

- s, t floats. The texel coordinate is (s, t, 0, 1) times the texture matrix (MTEXTURE, `mmode(3)`:
  a translate of 0.25 moved S by N / 4; a scale of 2 doubled the steps; CONFIRMED by injection),
  times u.lo 6D's word 2 / 3, times the size: u = s' w2 W texels, v = t' w3 H (the raster's S plane
  is u x 2^19 less a base: [re-raster.md](../re-raster.md#textures)). W and H are 0x1005's (word
  5); they differ in perfly's textures, 128 x 64 and others (2026-11-28, `tex_wh`).
- `texgen` replaces s and t (and r, q) before the texture matrix ([below](#uhi-69-6a-texgen)).
- **A projective texture matrix** (projtex's projector, recc2: texgen's world coordinates through
  the projector's view and projection) makes q vary across a triangle. The HLE keeps s, t and q a
  vertex and divides a pixel at a time (gl.frag), as the RE's raster divides. The GEs move each
  triangle's coordinates by a whole period from its vertices' s / q
  ([re-raster.md](../re-raster.md#textures): base = floor(min s) - 1), also of a triangle with a
  vertex at q <= 0. projtex has one on its left wall, where the eye-space near plane ([User clip
  planes](#user-clip-planes-ulo-93-5-words-uhi-30-2-words)) lets q reach -6.3. Its S goes so far
  that the GEs halve it and say so in passthrough 0x1004, once a frame (CONFIRMED, a recording on
  the Crimson, 2026-12-24): the projection's spots run on from the triangle beside it
  ([re-raster.md](../re-raster.md#large-texture-coordinates)). A divide at the vertices is wrong
  across any triangle whose q varies.

### u.hi 69, 6A: texgen

Not in the three targets. td_sf's atlantis defines S and T once (u.hi 6A at 229632 and 229633)
and turns them on at each frame's start and off at its end (1,872 u.hi 69: 468 frames), with an
RGBA_8 128 x 128 texture bound. `gl_i_texgen` makes plain stores; a coordinate outside 0-3 or a
mode outside 0-4 sends nothing.

| Tag | Words | Meaning |
|---|---|---|
| u.hi 69 | coord, on | `texgen(coord, TG_OFF / TG_ON, ...)`: 0 off, 1 on. coord: TX_S 0, TX_T 1, TX_R 2, TX_Q 3 (`glconsts.h`) |
| u.hi 6A | coord, mode, p0, p1, p2, p3 | a definition: TG_CONTOUR 2 or TG_LINEAR 3 with the plane (floats); TG_SPHEREMAP 4 with four zeros |

atlantis sends {1, 2, 0, 0, 0.0005, 0} and {0, 2, 0.0005, 0, 0, 0}: s = 0.0005 x_eye, t = 0.0005
z_eye, under the identity modelview.

Measured by injection into click6's state, one triangle a case with a `t2f` of (0.9, 0.8) at each
vertex. The drawing GE's vertex table holds a vertex's s, t, r, q, after the texture matrix, in
words 20-23:
- **TG_LINEAR:** c = p . (x, y, z, w) in object coordinates: the plane (2, 3, 5, 0.25) gave s =
  -2.25 at (0, 0, -0.5), -2.05 at (0.1, 0, -0.5). The modelview, when drawing or when the plane
  was sent, changes nothing (CONFIRMED).
- **TG_CONTOUR:** eye coordinates, the plane taken back through the modelview current when u.hi 6A
  arrives, as OpenGL's EYE_LINEAR: c = v_eye . (|det M_d| M_d^-1 p), p a column, M_d that modelview
  (IRIS GL's row-vector matrix: v_eye = v M). **The |det M_d| is ge.u's**: GE_TEXGEN (sub_FFEB0460,
  read 2026-12-03) takes the plane through sub_FFEA5748's cofactors with the determinant's sign,
  never divided, the routines OpenGL's EYE_PLANE takes (CONFIRMED there by injection:
  [hle-opengl.md](hle-opengl.md#gltexgen-ulo-ab-ac); INFERRED here). Every measurement below sent
  its plane under a modelview of determinant 1. With p = (1, 0, 0, 0): drawn under `translate(.2,
  .1, 0)`, s = x + 0.2; sent under it and drawn under the identity, s = x - 0.2; sent under
  `rotatez(90)`, s = y (and T's (0, 1, 0, 0) gave t = -x); drawn under `scale(2, 2, 2)`, s = 2x
  (CONFIRMED). On td_sf's own state and commands (its first fish, 229659-229668, the modelview being
  the GEs' u.hi 6F answer just before it) every s, t was 0.0005 x_eye, 0.0005 z_eye to five places
  (CONFIRMED).
- **TG_SPHEREMAP:** OpenGL's sphere map with a local viewer: u = normalize(v_eye), n the eye
  normal, r = u - 2 n (n . u), m = 2 sqrt(rx^2 + ry^2 + (rz + 1)^2), s = rx / m + 1/2, t = ry / m +
  1/2. It matched nine vertices under the identity, `rotatez(90)` and a translate (n (0.6, 0, 0.8)
  at (0.1, 0, -0.5): 0.838; an infinite viewer would give 0.8). The normal is used as it comes: one
  of length 2 gave the formula's 0.8105 (CONFIRMED). The eye normal is lighting's ([normal
  matrix](#normals-the-normal-matrix)): N n over N's scale when N is a uniform scale of a rotation,
  renormalised when it isn't or under nmode(NNORMALIZE) (CONFIRMED on 6.2: igl's texgen test draws
  its dome under scale(0.9, 0.45, 1.0), which changes N; venice HLE's is the JIT's but for 5 ties;
  probe tgs1). The GEs renormalise only the vertices they light or last lit
  ([hle-opengl.md](hle-opengl.md#gltexgen-ulo-ab-ac)), the HLE all.
- **On and off, per coordinate.** S off with T on took S from `t2f`. u.hi 6A doesn't turn a
  coordinate on; u.hi 69 {c, 1} uses its latest definition, which survives off and on, and a
  definition sent while on applies at once (CONFIRMED). Turned on with nothing ever defined (click6
  never sends u.hi 6A) it changed nothing (CONFIRMED; GUESS: the GE starts with no mode).
- **Then as a `t2f`'s.** The generated values go through the texture matrix (a
  `translate(.25, .5)` added 0.25, 0.5), and the raster's S, T and W planes were word for word
  those of `t2f`s with the same values, with and without a texture `scale(2, 2, 1)` (CONFIRMED),
  so u.lo 6D's word 2 / 3 scale follows as for `t2f` (INFERRED). R and Q generate too (r = x and q
  = 2 in words 22 and 23); q = 2 gave the planes of (s / 2, t / 2) (CONFIRMED for a constant q).

**HLE** (`hgl_tgon`, `hgl_tgdef`, on the CPU): each coordinate's mode, plane and on bit per context;
at u.hi 6A a TG_CONTOUR plane is stored as |det M_d| M_d^-1 p (`tg_eye`; GL's is M_d^-1 p, the same
for a determinant of 1), a TG_LINEAR plane as the object plane, each in its own place, as
GE_TEXGEN_DEF keeps them, so OpenGL's glTexGen finds them. At each vertex, for the coordinates on,
the generated value replaces `t2f`'s before the texture matrix: the plane against the object vertex
(LINEAR) or the eye vertex (CONTOUR), or the sphere map of the eye vertex and the eye normal. Then
(s, t, r, q) go through the texture matrix, and s and t are divided by q a pixel at a time ([u.lo
31](#ulo-31-2-words-t2f-the-texture-matrix)).

### u.hi 5D (1 word): texturing off; u.hi 9D, 64, 66

- **u.hi 5D** (`gl_notexturing`): the GE stops sending texture planes (CONFIRMED: S, T, W 0).
- **u.hi 9D (2 words): {register, value}**, a texture-unit register, which the GEs write to the
  raster at once (CONFIRMED by injection, 2026-12-03). 0x0E is 0x7200 (the type) and 0x0F-0x27 are
  the bind's registers in the bind's order: 0x0F 0x1003, 0x10 0x1005, 0x11 0x1004, 0x12-0x16
  0x1006-0x100A, 0x17 0x300B, 0x18 0x3010, 0x19-0x25 0x1011-0x101D, 0x26 0x101E, 0x27 0x2001; then
  0x28-0x32 0x4180-0x418A, 0x33 0x418F, 0x34-0x36 0x4195-0x4197, 0x37 0x4199, 0x38 0x418E, 0x39
  0x8000, 0x3A-0x3D 0x8002-0x8005, 0x3E 0x8008 and 0x3F 0x8009 (CONFIRMED by injection, 2026-12-07:
  every index from 0x0E to 0x3F into both releases' GEs, bt2's and gt3's, the same in both;
  0x00-0x0D reach raster registers 0x41-0x53, not passthroughs; ge.u's table is at 0xFFFF8150, a
  value and a register a word each: `GE_SEND_PGS_REG`, `sub_FFE9F4F8`). At start libgl zeros
  0x0F-0x27 (25 commands in every target, `gl_init_texturing_hw`); OpenGL's libGLcore sends
  0x18-0x25, a mipmapped texture's places (hle-opengl.md "glTexEnv, glTexParameter and
  glTexImage2D"). 0x2D-0x2F carry `tevdef`'s colour ([re-raster.md](../re-raster.md#textures),
  INFERRED there), 12 bits each: perfly sends 0xCCC for its cloud sky under TV_BLEND, 46,298 times.
  A register reaches only the raster: the GEs scale s and t by their own copy of the bind's 0x1005
  and send them by their own clamp flags (in the JIT, 0x10 = 0x66 under a 128 x 128 bind repeats it
  twice; 0x14 / 0x15 alone draw black). **HLE:** `hgl_texreg` keeps 0x2D-0x2F for the texture
  blocks' [21] / [22], and 0x10 (the raster's size), 0x17 and 0x18-0x25 from the next primitive;
  0x0E and 0x33, the type and 0x418F, by which IRIX 6.2's libGLcore turns its colour table on and
  off ([hle-opengl.md](hle-opengl.md#sgi_texture_color_table-uhi-62-63-uhi-9d)); not the clamps 0x14
  / 0x15, nor the registers it draws by none of.
- **u.hi 62 (32 words), u.hi 63 (1 word):** the texture lookup table (SGI's
  `cp_xlatetableentries`, `cp_sendxlatetable`). `gl_tlutbind` sends the bind first, then u.hi 62
  x N / 32 and u.hi 63 {N}, N 0x80 for a table of 2 components and 0x100 otherwise; the GEs keep
  the words in the context and write the first N to the raster's 0x2100 on at u.hi 63, and all
  256 again when the context is activated (CONFIRMED: ge.u's code, and an injection of N = 0x100,
  0x80, 3 and 0). The layout, the modes and the lookup are
  [re-raster.md](../re-raster.md#texture-lookup-tables)'s. **HLE** (logged and
  dropped before): `hgl_tlwords` and `hgl_tlsend` keep the table a context's, and a textured
  record whose type has a mode carries it (probe lut1).
- **u.hi 64 (32 words), u.hi 66 (1 word, 0xFEEFFEEF):** sharpen's table and its send to the
  raster's 0x2080-0x209F; u.hi 65 / 67 detail's, to 0x20A0-0x20BF (SGI's names are the bicubic
  filter's: `cp_bicubictableentriesone` / `two`, `cp_sendbicubictableone` / `two`). libgl sends
  them at `gl_dotexturing`; its sharpen table is about log2 rho at every entry, and -6.5 at rho 0
  ([re-raster.md](../re-raster.md#sharpen-and-detail)). A bicubic texture takes the 64 words as
  one table of weights, libgl's default or `TX_BICUBIC_FILTER`'s
  ([re-raster.md](../re-raster.md#bicubic-textures)). **HLE** (ignored before):
  `hgl_xtab` keeps them, `hgl_xsend` copies them to the raster's (`hle_rtab`), and a sharpened,
  detailed or bicubic record carries both tables (`xmag_block`; all 64 words).

### shad's shadow maps: u.hi 60, u.hi 4A, shadow textures (IRIX 6.2)

SGI's shad ("Fast Shadows", shadow62) renders each light's depth, copies it into texture memory and
draws the eye view through the copies (re-raster.md "Frame buffer to texture memory" and "Shadow
textures"; hle-opengl.md "What shad62 and shadow62 add"; re-hle.md "Lines' depth"):
- **u.hi 60 (26 words), then u.hi FF:** `texdef2d` with TX_FRAMEBUFFER_SRC after
  readsource(SRC_ZBUFFER): words 2 and 3 the bank and offset of the texture's 0x3010 place, 6 and 7
  the size (512 x 512); the window's region from its origin, the depths' low 16 bits. `fbsubtexload`
  and a colour `readsource` send the same, of any texel kind, the source's lower left in words 8 and
  9 and the texels s0 .. s1 x t0 .. t1 in 11-14 (s0 = trunc(W u0), s1 = trunc(W u1 - 1), t0 and t1
  the same), which ge.u places from column s0 & ~1 and row t0 rounded up to even
  ([re-raster.md](../re-raster.md#colour-copies); re-cp.md has every word). **HLE:** the raster
  stage makes it as it makes venice JIT's copies (raster.asm `raster_gl_tcopy`, `tcopy.comp`), from
  `loadbanks`' read bank, or the Z buffer (probe cx4: a colour copy in igl's acbuf cell, venice HLE
  equal to venice JIT).
- **u.hi 4A (1 float):** `displacepolygon(s)`: a polygon's depth moved by s (its largest depth slope
  a pixel + 1) (INFERRED from the JIT's maps: their depths are the HLE's plus exactly that).
- **Shadow textures** (u.lo 6D's 0x7200 = 0x400): texgen CONTOUR on S, T, R and Q and a texture
  matrix putting the light's depth in R; a texel lights the pixel when texel x 256 >= r, r = R / Q
  x 256 (INFERRED), bilinear as raster.comp's `tex_shadow`.
- **Lines and points are depth tested and written** as polygons are, and a vertex on the near plane
  (z = -w) is inside (INFERRED). shad draws each light's view after a 2-pixel frame of green lines
  at z = -w, the view's viewport inset by 2 inside it (shad62 33721-33765: `czclear(0, 0xFFFF)`,
  ZF_LEQUAL, an ortho matrix taking z = 1 to z = -w). The GEs send those lines' depth planes (0x21
  0.5 x 4096 for a line at z = -w, 32.27 x 4096 at -0.999 w: repipe injection at shad62's first
  `bgnline`), and the
  reference model draws a polygon on the near plane, at depth 0. With the lines' depth stored, a
  shadow lookup clamped to a map's border finds the nearest depth, so what lies outside a light's
  view is in its shadow (GUESS: why shad draws the frame). The JIT's raster draws lines and
  points without depth (re-raster.md "Missing"; raster.c `prim` only puts colour), so its maps keep
  the clear there and its floor is lit to the edges.
- **lmcolor's colours stay in the material** ([The equation](#the-equation)): shad sets its knot's
  colours so.

## Fast spheres: u.hi CC, D4, D3

SGI's sphere library can draw a sphere as a picture of one. `sphbgnbitmap` and `sphendbitmap` send
CC {1} and CC {0}, `sphcolor` D4 {r, g, b, a}, and `sphdraw` between them D3 {x, y, z, radius}
(`glcompat`'s modes 1050, 1051 and 1052; CONFIRMED from the library's code in mview and in IRIX
6.2's `libsphere.a`). mview, the molecule viewer in the demos of all three IRIX releases, draws its
atoms so once its "Bitmap Spheres" button or its key b asks for it. i3dm and drive hold the library
too; no call of `sphbgnbitmap` was found in them (not settled). SGI's man page (`sphbgnbitmap(3G)`,
IRIX 6.2's gl_dev) says the picture is of a Phong-shaded sphere in `sphcolor`'s diffuse colour;
RealityEngine only, in RGB with the standard z-buffer, no multisample buffers and orthographic
projections only; accumulation, blending, fog, lighting, logic ops, picking, stencil, texturing and
the write masks aren't obeyed, and `blendfunction` and `logicop` go back to their defaults.

### The library's picture

IRIX 6.2's `libsphere.a` (read 2026-12-21: CONFIRMED from its code):
`sphbgnbitmap` makes its texture the first time, 256 x 256 texels of four components, `TX_POINT`
both ways, with the environment `TV_MODULATE`; then sends CC {1}, turns `zbuffer` off and binds
both. `sphendbitmap` sends CC {0}, unbinds the environment and turns `zbuffer` back to what it
was. Texel (i, j) is the unit disc's point x = 2i / 255 - 1, y = 2j / 255 - 1 (row j from the
bottom), with h = sqrt(1 - x^2 - y^2), the normal N = (x, y, h), the light L = (1/2, 1/2, 1/sqrt 2)
and the eye along z:
- outside x^2 + y^2 <= 0.9999 every component is 0;
- inside, alpha 255, blue h, green (max(N.L, 0) + 0.2) / 1.2 / 2 and red ((2 (N.L) h - 1/sqrt 2)
  clamped to 0..1)^4 / 2, each times 255 and truncated. The halves are the library's weights of the
  diffuse and the specular part (its texture routine's two arguments).

### What the GEs do

Read in 6.5.22's `fcg_ge.u` (CC's routine 0xFFEA40A0, D4's 0xFFEA41F8, D3's 0xFFE8C980) and 6.2 +
patch 2739's `ge.u` (0xFFEA40C0, 0xFFEA4218, 0xFFE8C9C0), which are the same instruction for
instruction but for their addresses; 5.3's `ge.u` (`sub_FFEAD580`, `sub_FFEAD900`) and the 6.2
CD's are an unoptimised build of the same routines. CONFIRMED from the code unless said:

- The command processor sends CC's word (GE command 0x254) and D4's four (0x258) to every GE, and
  D3's four (0x25C) to one GE in turn (5.3's, 918's and 6.2's `cp.u` alike).
- CC {1} counts only with `zbuffer` on (u.hi 3E's word 0), with u.hi A2's word 0 set, outside
  MSINGLE, and when (u.hi 4F's word 0 & 0x3F) + 5 is below the pixel's 16-bit words (u.hi C0's word
  2: 16, 32 or 64; INFERRED: room for the sphere program's words past the window's own). The tests
  are the same in 5.3's microcode, at its own context offsets. Else the spheres aren't drawn on the
  hardware either: gt5's igl window has the layout 0x101C440D (13 + 5, with small pixels of 16
  words), which is why the GEs refused CC {1} there (0x0A1C4287 and 0x0D28434A pass). Taken, CC {1}
  picks a frame buffer program of its own (blend mode 5) and the GEs clear those words over the
  window. Every CC, taken or not, leaves the GEs' blending and logic op at their defaults
  (INFERRED: the man page's reset).
- D4 clamps r, g and b to 0..1 and, in sphere mode, sends them times 4095.9, truncated: three 12-bit
  fields of the raster word pair 0x800C / 0x800D (R from bit 16 up, then G and B, a flag bit above
  them).
- D3 transforms the middle by the modelview (its w taken as 1) and the projection, in single
  precision, and draws nothing past the near or far plane (z / w outside -1..1: the man page's
  spheres that pop). For each eye axis a it scales the radius by the length of the modelview's row
  a (its upper 3 x 3), moves the middle that far along the axis, projects that point and takes its
  distance from the projected middle, d_a. d_x and d_y times the viewport's scales are the square's
  half width rx and half height ry in pixels, trunc(d_z times the depth scale / 256) the radius in
  depth units. It sends the raster that radius and the middle's depth with its low 8 bits dropped
  (0x800E / 0x800F: the depth's 24 bits from bit 16 up, the radius above them), then the square,
  corners x -+ rx and y -+ ry, as two triangles (lower left, lower right, upper right; upper right,
  upper left, lower left) through the GEs' own triangle routine, not on the vertex grid, s and t 0
  at the lower left and 1 at the upper right, the colour 4095.
- **SGI's bug: the second triangle.** In 6.2 + patch 2739's and 6.5.22's microcode D3 calls the
  triangle routine through a table address it keeps in r4 (0xFFF8F110 / 0xFFF90A90, which CC {1}
  fills), a register the compiler expects a call to keep. The hand-written routine (6.2 + 2739's
  `sub_FFE756E0`) loads the mode word at 0x3310 into r4 and never puts it back, so the second call
  reads its routine's address at that word's value (0x00C820A0 in gt5's state, CONFIRMED by `getest
  -s`), which ge.u's page tables don't map. The models read 0 there and run the GEF window's words
  as code: venice JIT draws each sphere's first triangle and, with the output bus on (as B2R runs),
  then waits for that GE for ever. On the board the load takes a data access fault, which ge.u's
  trap handler answers with "GE(n) Fault" and a register dump: it serves only the `trap` instruction
  (CONFIRMED from its code; INFERRED for the board). 5.3's and the 6.2 CD's microcode load the table
  address again before each call and draw both triangles (5.3's CONFIRMED by a run, below).
- What the image engines make of the texel, the colour and the depths is in the raster's program
  and those words, not in any code read.

### What venice HLE does

`hlegl.asm` "the fast spheres":
- `hgl_sphmode` makes the GEs' five tests, with the pixel's words from u.hi C0's word 2 (`hlex.asm`
  `hx_screen` keeps it as `scr_px`; before any, 16, or four times the samples), and leaves blending
  and the logic op off at every CC. `hgl_sphcolor` keeps the colour as the GEs' 12-bit fields.
- `hgl_sphdraw` does D3's arithmetic as the GEs do, in single precision and in their order (1/w by a
  division where they take a reciprocal), and puts each sphere's two triangles into a record of its
  own (`PRIM_SPH`, `sph_flush`: [7] `GL_F_SPH`, RGB, the texture block when a texture is bound, the
  vertices in NDC under the identity), each vertex with the depth, the radius and the colour
  (`GL_V_SPH`, words 8-11): a run of spheres is one record. Both triangles: the library's intent,
  and what 5.3's and the 6.2 CD's microcode draw.
- gl.frag draws a sphere from its texel, not through the texture environment: nothing where the
  texel's alpha is 0 (outside the disc); the colour `sphcolor` times twice green plus twice red, in
  12 bits, clamped; alpha 4095; the depth the middle's less blue times the radius / 256 (blue's 8
  bits, h times 255); then the depth test with the context's `zfunction` and write mask, whatever
  `zbuffer` says.

GUESSes: the colour and depth rule and its rounding (the texture's halves taken as headroom); the
depth test (the library turns `zbuffer` off, and the sphere program presumably tests the depth it
makes); white before any `sphcolor`; spheres drawn in feedback and select mode too; nothing drawn
in colour index, under a plane draw mode or without a texture bound; the texture coordinates not
scaled by the bind's s and t factors.

Checked offline (2026-12-21: `getest -r`, seven spheres spliced in, through venice JIT's GEs and
through the HLE, in two colours, under a perspective and a rotated, unevenly scaled modelview). In
gt5's igl window (6.2 + patch 2739, the layout made 0x0D28434A): six spheres drawn by both and the
seventh, behind the eye, by neither; the depth, radius and colour words the same bit for bit; the
first triangle's corners within 0.002 pixel (`rerast --polys`). In ideas1's window (5.3's
microcode): both triangles of each sphere, all twelve within 0.0017 pixel, the words the same. With
a texture bound the record carries its block.

Drawn on the graphics card (2026-12-21: `gfxview -q` under the validation layer, its log empty):
six spheres in five colours under an orthographic projection, spliced into ideas1's 800 x 800
window after a `czclear`, with the library's own texture (256 x 256 RGBA bytes by the rule above,
loaded with u.hi 5F and bound as RGBA_8, point sampled). Lit balls, each with its highlight up and
to the right, toward the library's light; where two cut into each other the nearer surface wins
pixel by pixel along a curve, and a ball behind is hidden where the others are in front.

regress.py checks the spheres at each run ([re-tests.md](../re-tests.md#checking)
"Fast spheres"): eight in ideas1's window under its perspective, one white cutting into the first
and one behind the eye, the words and corners against venice JIT's GEs and the picture against
the rule above.

## Text and the raster position

Not in the three targets (click6's labels are textured); `charstr` appears in td_sf
(36850736-36862181): skyfly's dialogs, each an IRIS GL window of 721 x 33 with white text on red.
The HLE's (gfx/hlegl.asm hgl_char) is pixel-identical to the JIT's in the one dialog nothing
covers (td_sf to byte 1244600000, buffer 0, 34 rows). CONFIRMED by injection into ep4's state, two
strings of a 6 x 10 glyph:

| Tag | Words | Meaning |
|---|---|---|
| u.hi 73 | x, y, z, w (floats) | `cmov*`: the raster position, transformed as a vertex (`cmov2(32, 8)` -> {32, 8, 0, 1}) |
| u.hi 76 | 0xDEADBEEF | begin a string |
| u.hi 75 | 19 or 33 | one character (below) |
| u.hi 77 | dx, dy | end the string: the raster position moves by (dx, dy) pixels (libgl's total advance) |

**u.hi 75** (`sub_F119B44`, per character of the font):

| Word | Meaning |
|---|---|
| 0 | 0: rows two a word (width <= 16, 19 words); 1: a row a word (widths 17-32, 33 words) |
| 1 | width in pixels |
| 2 | height in rows |
| 3, 4 | x, y offset of the bitmap's lower left from the raster position: the string's advance so far minus the glyph's offset (signed) |
| 5-18 | rows, **bottom row first**: bits 31:16 row 2i, bits 15:0 row 2i + 1; bit 15 of a half is the leftmost pixel; zero-padded (word 0 = 1: words 5-32, a row a word, bit 31 the leftmost) |

- The bitmap's lower-left pixel is the pixel whose centre the raster position is, plus words 3
  and 4: `cmov2(300, 200)` (under `ortho2`) put the first glyph's lower left at (300, 200), the
  third with offset (16, -2) at (316, 198), and a second string after u.hi 77 {24, 0} at x 324.
- The position is put on a grid first, so that one exactly on a pixel's corner draws its string one
  pixel further left or down ([The character position](#the-character-position)).
- 1 bits draw in the current colour; 0 bits nothing. The scissor bounds it (INFERRED). The colour is
  the one current when the string begins (u.hi 76), not at `cmov`, and on IRIX 5.3 lit as a vertex
  would be: lighting on, unless `lmcolor` is COLOR and an RGB colour came after the last normal
  (CONFIRMED by injection into click6's lit state, 2026-12-02; [re-raster.md](../re-raster.md)
  "Glyphs"). Lit, or in NORMALDRAW under texturing, fog, blending, a logic op, the z-buffer, the
  alpha or the stencil test or a write mask, in RGB and in colour index, the HLE draws them as the
  RE's fragments: one-pixel points at the raster position's depth, lit, textured at (0, 0), fogged,
  tested and masked (`glyph_frag`; CONFIRMED by injection, probe ch1); dm1's "Please wait..." (drawn
  after ant, with ant's lighting on and a `cpack` after ant's normals) is white, unlit, as the
  JIT's.
- **On IRIX 6.2 and 6.5.22 a lit string's colour is lost**: it comes out, unlit, in the colour or
  index of the last unlit string, 0 in a new context, whatever colours, normals, polygons and `cmov`
  came between (CONFIRMED 2027-01-01 by injection, 6.2's gt5 and 6.5.22's gr3: every kind of light,
  the `lmcolor` modes, colour index; 5.3's rec8 has them lit). The cause is ge.u's own: the string's
  routine (6.2's sub_FFE81880) keeps the place for the colour, context + 0x5940, in r4; the lighting
  routine (sub_FFE6A160, in that vertex's chain since 6.2) uses r4 for numbers of its own, and the
  lit colour goes elsewhere (the reference model's registers). The HLE does the same (`hgl_strbgn`,
  VF_STRCOL; probe lc1).
- Wider glyphs (2026-11-28, perfly's title, an italic font: its 'o', 24 x 18, and 'm', 19 x 12):
  word 0 = 1 and 33 words, a row a word in words 5-32 (bottom first, zero-padded to 28), bit 31 the
  leftmost pixel (CONFIRMED: the HLE's pixels for both equal the JIT's, ge.u's own, in perfly's
  frame). The decoder takes u.hi 75 to the next tagged store (hlecmds.py's OVERRIDE): with 19 words
  the rest of a wide glyph was read as in-band commands. libgl branches at width 16 and height 28
  (`sub_F119B44`); taller glyphs (GUESS: split into several u.hi 75s) not seen.

### The character position

Measured with u.hi 7F rows ([below](#uhi-7f-writergb-writepixels)) and one-glyph strings, by
injection into ep4's state, and read in the GEs' code and asked for with `getcpos`
(u.hi 6D; probes cp1-cp3), with the microcode of IRIX 5.3, 6.2 and 6.5.22, which do the same
(CONFIRMED unless said):
- **Its pixel.** u.hi 73's point goes through the matrices and the viewport as a vertex, is put on
  a grid, and the position is the pixel that contains it. `cmov2(100.6, 130.4)` under
  `ortho2(-0.5, ...)` gave (101, 130); a point on a pixel corner, window (701.0, 301.0), gave
  (700, 300), the pixel below and left (so did (290.0, 100.0) in a smaller viewport: (289, 99)).
- **The grid.** The GEs keep a place as its distance from 12032 pixels before an even pixel, in
  single precision, which leaves 10 bits of fraction. With c the viewport's centre on the screen (the
  window's origin added) less 1/1024, E the last even pixel not past it, e = c - E: the place is
  p = (x_ndc w / 2) + (12032 + e), rounded to 1/1024 by that sum, then moved to the middle of its
  sixteenth of a pixel, or under `subpixel(FALSE)`, IRIS GL's own setting, to 511/1024 of its pixel.
  So a point exactly on a pixel's edge is 1/1024 before it, in the pixel left of it or below it, in
  both settings, and one less than about 1/2048 past the edge is too.
- **It moves with the viewport and the window.** What the GEs keep is the place's distance from E,
  and u.hi 2E makes a new E, so a viewport sent after the `cmov` moves the position by as much as
  E moved: by an even number of pixels. p.hi 1D (the window's origin) moves it with the window,
  whole. Only `cmov` makes it anew.
- **A new context** (p.hi 13) zeroes the place, and the window's p.hi 1D after it subtracts the
  bank's last 12032 + e and adds the new one, as for any window that moves. A bank that has had no
  context yet has 0 there, so its first context begins with a valid position in the window's lower
  left pixel. Every later one begins 12032 + e pixels left of that and below it (e the last
  context's), valid too, where strings, rows and reads are off the screen until a `cmov` (INFERRED:
  an oversight of SGI's). A program that draws text with no `cmov` before it shows it only in a
  bank's first context.
- **A string's end** (u.hi 77) moves it, and marks it invalid once it is past the last column of the
  clip box ([u.hi A1](#uhi-a1-1-word-getscrbox)), rounded up to an odd one of the screen's: the next
  string draws nothing, as after a `cmov` outside.
- **Outside the clip volume** (x, y or z outside [-w, w], or w <= 0: left of the screen, above
  it, right of it, z = 2, w = -1, and just outside a viewport smaller than the window) the GE
  keeps the position it had and marks it invalid: characters aren't drawn and u.hi 77 doesn't
  move it, but u.hi 7F still writes there and moves it. The next cmov inside makes it valid.
  The test is the clip volume, not the window: x 1.05 in NDC, inside the window, was outside.
- **Text and pixel rows share it.** A row after a string starts where u.hi 77 left the position
  (after one, two and three strings, and a string of two characters), and a string after a row
  where the row ended.
- **HLE:** gfx/hlegl.asm's `hgl_cmov` (`ras_vtx`, which glRasterPos shares), `hgl_strend`,
  `hgl_viewport`, `hgl_initctx` and `ge_even` (`gls.rpx`, `.rpq` what the floor left, `.rpv`, and
  `.rpc` the viewport's centre). The clip volume and an invalid position; the 1/1024 grid, the
  moves, the new context and the string's end.
- **Not modelled:** a position asked for between p.hi 13 and the window's p.hi 1D, whose fraction the
  GEs have otherwise. IRIX always sends the window first (every recording).

### u.hi 7F: writeRGB, writepixels

IRIS GL's `writeRGB(n, r, g, b)` and `writepixels(n, colors)` (`gl_g_writeRGB`,
`gl_g_writepixels`): n pixels in a row from the character position, left to right. (`lrectwrite`
is u.hi 8B: [below](#uhi-8b-lrectwrite).) td_sf has 149, all one image: `cmov2i(0, y)` and
`writeRGB(137, ...)` for y = 0 to 148, bottom row first (20094-20391; System Manager's logo,
`tools/re/repipe/raster.c`), sent while the context's window is still the kernel's 1 x 1
placeholder at (0, 0), so only pixel (0, 0) takes one; the logo itself is drawn by `lrectwrite`
once the window is made. The words, and where cp.u puts them (its handler `CMD(USER,HI,7F,H0)`,
ep4's CP image at 0x3F72):

| Word | writeRGB | writepixels | cp.u |
|---|---|---|---|
| 0 | n | n | to every GE |
| 1 | 0 | 0; 16 when `colors` starts at an odd halfword (the data then begin with the halfword before it) | CP register 0x76 |
| 2, 3 | 0x20, 0x20 | 0x10, 0x10 | 0x65 (the unpacker's bits a pixel), 0x66 |
| 4, 5 | 0x53330, 0x2466666 | 0x13330, 0x23366 | 0x61: word 4 in colour-index mode, word 5 in RGB mode (the other is dropped) |
| 6 | n | ceil(n / 2); ceil((n + 1) / 2) with word 1 = 16 | 0x67: the data words |
| 7 | n - 1 | n - 1 | 0x69: the row's pixels - 1 |
| 8.. | a word a pixel: b << 16 \| g << 8 \| r (bits 31:24 0) | two 16-bit indexes a word, the first in bits 31:16 | the unpacker, 16 pixels to each GE in turn |

- **Length:** 8 + word 6 words, all plain stores (no IDMA: libgl stores every data word itself;
  n is a short). `cmd_table` had 145, td_sf's one size, then took the words to the next tagged
  store; it takes that many (`W_CNT`, tools/re/hlecmds.py's OVERRIDE).
- **What the GE writes** (CONFIRMED by injection): passthroughs 0x7200 = 0x600, 0x4184 = 0xE (bit
  10 clear), 0x418F = 1, register 0x0F with a zoom of 1, then an `XY_Image` (y + 4096, x0 .. x1)
  and a Load Data word a pixel: R, G, B, A = each byte << 4 (0x00010203 stored R 48, G 32, B
  16; 0xF9 stored 3984; bits 31:24 go to field 3, which the frame buffer doesn't keep), as X's
  32-bit PutImage ([hle-x.md](hle-x.md)). A writepixels index goes to all four fields (Load Data
  0x123123123123; stored 291 in R, G and B). The JIT makes the same words in either colour mode
  (both calls tried in both), but cp.c's unpacker doesn't read register 0x61, so what words 4
  and 5 select in the hardware isn't known.
- **Where:** from the character position, which then moves n right, valid or not (two rows
  after one cmov drew 100-103 and 104-107); rows of 16 to 300 pixels all came out whole. Through
  the screen mask (a mask to x 102 kept 100-102) and the screen (from x 1270, 1270-1279).
  (CONFIRMED)
- **Not** zoomed by `rectzoom` (u.hi 84 {2.0, 3.0} changed nothing; register 0x0F stayed 1), not
  changed by `pixmode` (PM_SHIFT 4) (CONFIRMED, the JIT).
- **Blended**, and through the logic op, `wmpack` and the stencil test, as any image: the GEs leave
  the triangles' blend program and stencil registers in place for its spans, and both raster models
  now apply them (INFERRED: GL's results in probe im3's slots 8 and 15;
  [re-raster.md](../re-raster.md#images-fragment-operations)).
- **Word 1:** the JIT doesn't skip. writepixels from an odd halfword drew the halfword before the
  array (0xDEAD as 0xEAD) first and lost the last index: cp.c's unpacker takes its skip from CP
  register 0x60 bits 20:16, where X's PutImage puts it, and cp.u sets 0x60 to 0 and word 1 into
  0x76. libgl means word 1's bits of the first word to be skipped (INFERRED from
  `gl_g_writepixels`; GUESS that the hardware's unpacker does it). Not in td_sf.

**HLE:** an Image record a u.hi 7F (gfx.inc `DRAW_IMAGE`, made as `hx_image` makes PutImage's)
at the position for n pixels, cut to the screen mask and the screen: kind 0 with each byte << 4
for writeRGB; the index for writepixels (kind 1 keeps 8 bits: GUESS that 12-bit indexes need
more), skipping word 1's bits; through the context's stencil test, blending, logic op and write
mask (`ir_frag`). Then the position moves n, valid or not (a row before any
cmov: not tried).

### u.hi 8B: lrectwrite

IRIS GL's `lrectwrite(x1, y1, x2, y2, parray)` sends the words of X's PutImage
([hle-x.md](hle-x.md#uhi-8b-16--n-words-putimage)), by `pixmode`'s state (libgl's
`gl_g_lrectwrite`, 0x0F186750: CONFIRMED from its code):

| Word | What |
|---|---|
| 0, 1 | w, h |
| 2, 3 | x, y in the window's coordinates (the lower left corner) |
| 4, 5 | the format's components; 1 for 32-bit components, else 0 |
| 6 | 1 where R is last in memory (PM_ABGR, PM_BGR), else 0 (X's is 0) |
| 7 | 0x0F000000 \| PM_OFFSET << 16, with 0x40000000 for 1-bit pixels |
| 8, 9 | the bits a pixel |
| 10, 11 | the order word, [the CP's](../re-cp.md#streams) ("The slots"); a second one for pixels of three or four 32-bit components |
| 12-15 | n, the data words; h - 1; w - 1; the bits between a row's last pixel and the next row's first |
| 16 on | h rows of n / h words |

td_sf has 3, all System Manager's logo: {137, 149, 0, 0, 4, 0, 1, 0x0F000000, 32, 32, 0x2466666, 0,
20413, 148, 136, 0} and 20,413 ABGR words (0xFFF9F9F9 ...), once when its window is made (cmdseq
line 20,511) and at two exposes (12,529,514; 29,974,897). The JIT draws them at the window's origin
plus (x, y) (INFERRED: the GEs add the origin, as for every GL primitive), the bottom row first.

- **The formats and types** (libgl's table at 0x0F1E25F8, made by `sub_F185C10`; CONFIRMED from the
  code). PM_INPUT_FORMAT and PM_INPUT_TYPE give words 8 to 11, unless they are the defaults, PM_ABGR
  and PM_UNSIGNED_BYTE, when PM_SIZE does (next). The signed and the unsigned type of a size have
  the same words. Word 10:

  | PM_INPUT_FORMAT | 8-bit types | PM_SHORT_12, PM_UNSIGNED_SHORT_12 | PM_SHORT, PM_UNSIGNED_SHORT | PM_INT, PM_UNSIGNED_INT (word 8; words 10, 11) |
  |---|---|---|---|---|
  | PM_ABGR (0) | 0x02466666 | 0x159D0000 | 0x048C0000 | 0x4040; 0x028A1111 twice |
  | PM_BGR (1) | 0x00243666 | 0x01593000 | 0x00483000 | 0x4020; 0x00023311, 0x028A1111 |
  | PM_RGBA (2) | 0x64206666 | 0xD9510000 | 0xC8400000 | 0x4040; 0x8A021111 twice |
  | PM_RGB (3) | 0x04203666 | 0x09513000 | 0x08403000 | 0x2040; 0x8A021111, 0x00023311 |
  | PM_LUMINANCE (4) | 0x3666 | 0x13000 | 0x3000 | 32; 0x3000 |

  PM_LUMINANCEA and PM_FLOAT go by [u.hi 8A](#uhi-8a-the-float-path).
- **PM_SIZE**, under the default format and type (CONFIRMED from the same code). Word 10:

  | PM_SIZE | RGB window | Colour-index window |
  |---|---|---|
  | 1, 4, 8 | 0x3332, 0x3337, 0x3336 | 0x3332, 0x3332, 0x3331 |
  | 12, 16 | 0x13376, 0x23366 | 0x3330, 0x13330 |
  | 24, 32, 64 | 0x00243666, 0x02466666, 0x048C0000 | 0x33330, 0x53330, 0xD3330 |

- **What is drawn** (venice JIT under the microcode of 5.3, of 5.3 with patch 918 and of 6.2, a 5 x
  2 image of each; CONFIRMED 2026-12-15): a byte b as b << 4, a short its top 12 bits, a 12-bit
  short its low 12, an index its low 12; a signed value the bits it has, so 0x7F is half of full
  scale; a component the format lacks 0, alpha too.
- **imgview** (iv53) sends a picture this way when its file's header gives 0 to 255 as the range:
  PM_LUMINANCE, PM_RGB or PM_RGBA for one, three or four channels, unsigned bytes, in strips of 17
  to 30 rows. `ipaste` sends PM_ABGR words.
- **Which context's:** the same tag is X's PutImage in X's context. `pixmode` (u.hi 7C) is the
  context's state too, and libgl's set-up sends its own (PM_SIZE 0x20; names 6, 0x0B .. 0x0E; no
  PM_TTOB, so the bottom row first), which X's context never sees.
- **HLE:** u.hi 8B and u.hi 7C go to X (gfx/hlex.asm) in the bank X's GC and drawing commands (u.lo
  C0 .. E6) come in, cleared when the kernel makes a new context in the bank (td_sf, shad62, ideas1,
  ep4, click6, wm1: only bank 0, and always before its first u.hi 7C or 8B), else to `hgl_lrect` /
  `hgl_pixmode`. `hgl_lrect`: an Image record a row (`img_row`, as for u.hi 7F) at the window's
  origin plus (x, y), through the screen mask, the screen and the draw buffers; the fields by words
  8 and 10, as the CP places them; in colour-index mode the index (kind 1); the top row first after
  the context's `pixmode(PM_TTOB, 1)`. td_sf's logo window comes out the JIT's pixel for pixel
  (CONFIRMED offline). Zoomed by `rectzoom` ([u.hi 84](#uhi-84-rectzoom)). PM_EXPAND: an image of
  1-bit pixels (word 8 = 1) under `pixmode(PM_EXPAND, 1)` comes out PM_C1 for each 1 bit and PM_C0
  for each 0 (ABGR values in RGB mode, CONFIRMED by venice JIT running SGI's microcode on gt5's igl
  pixmode: bit 31 of a row's word is its first pixel, 512 pixels the JIT's; indexes in colour-index
  mode, GUESS), zoomed or not (img_row's formats 5 and 6); the values PM_C0 and PM_C1 have before
  any `pixmode` sets them are taken as 0 (GUESS). The JIT's expanded colours differ from the HLE's
  below 16/4095 (the GEs' own conversion of PM_C0 and PM_C1, not read). Not applied: PM_SHIFT and
  PM_ADD24 (td_sf's and imgview's are libgl's defaults). Through the context's stencil test,
  blending, logic op and `wmpack` (`ir_frag`:
  [re-raster.md](../re-raster.md#images-fragment-operations)), not `afunction` or `zbuffer`, which
  the GEs' spans don't carry (probe im3, 16 cases within 26 / 4095 of GL's results in venice JIT and
  venice HLE).
- **Checked** (2026-12-15, on the CPU: the HLE's draw records against the frame that `rerast` makes
  of venice JIT's). Every format by every 8- and 16-bit type, PM_LUMINANCE's 32-bit ones and every
  PM_SIZE but 1 are the JIT's at every pixel, alpha too, under each of the three microcodes, and so
  are the colour-index window's sizes 8 to 64. imgview's eight pictures in iv53 are their files' at
  every pixel. Probes iv1 and iv2 hold the same cases; drawn by gfxview, every plane is the same in
  both (2026-12-15). Live on the fixed build ([re-hle.md](../re-hle.md#results-live), iv53b), the
  eight pictures and `ipaste`'s are their files' at every pixel of the screen, through the DAC's
  table.
- **OPEN:**
  - PM_INT and PM_UNSIGNED_INT of three or four components. Word 5 = 1 takes the CP to loops
    (0x4BF4 in patch 918's `cp.u`, 0x4C21 where word 6 is 1) that read a pixel as two fields,
    words 10 and 11 their order words, each field's value two components' top 16 bits (INFERRED
    from the loops and the table). Word 7 names one field a pixel, so venice JIT and the model
    take each half for a pixel. The HLE draws each component's top 12 bits, what the format says
    (INFERRED).
  - PM_SIZE 1 without PM_EXPAND: a set bit is 1 in the HLE and 0x10 in the JIT.
  - PM_SIZE 4, and PM_SIZE 12's green in an RGB window: the CP's codes 2 and 7, four bits each
    (INFERRED: [re-cp.md](../re-cp.md#streams), "Four bits"), which are taken here as one bit and as
    nothing. A 4-bit index comes out 1 in the HLE and 0 in the JIT, the colours 0 in both.
- `rectwrite`'s 16-bit pixels are u.hi 7E: [below](#uhi-7e-rectwrite). u.hi 8A, the float path,
  which `lrectwrite` sends in some pixel modes: [below](#uhi-8a-the-float-path).

### u.hi 7E: rectwrite

IRIS GL's `rectwrite(x1, y1, x2, y2, parray)` writes 16-bit pixels (`Colorindex`). igl's
`rectwrite` and `ci_rectwrite` (gt5) send it, 138 words for 16 x 16 pixels; no other trace has
one. cp.u's handler (3F30) takes ten words, then the data:

| Word | What | Where cp.u puts it |
|---|---|---|
| 0, 1 | w, h | |
| 2, 3 | x, y in the window's coordinates (the lower left) | |
| 4 | the bits skipped before the first pixel | CP register 0x76 |
| 5, 6 | the order word in colour-index mode (0x13330) and in RGB mode (0x23366): one slot of 16 bits ([re-cp.md](../re-cp.md)) | |
| 7 | the data words | 0x67 |
| 8, 9 | h - 1, w - 1 (INFERRED: gt5's images are square; a probe that sent them the other way round had the CP cut rows of h pixels) | 0x68, 0x69 |
| 10 on | the pixels, 16 bits each, the first in bits 31:16, rows one after another (0x60 = 0x77 = 0) | |

The CP then sends GE_RECTWRITE (0x284: the GE's number, w, h, x and y as floats), GE_PIXELS
(0x2A4) a row a packet to the GEs in turn, and GE_PIXEND (0x2A8). What venice JIT draws, running
SGI's microcode (the reference here; no hardware image has one):
- **The value:** written as is (0x4184 bit 10 clear): in colour-index mode R = the index & 0xFFF,
  G = B = 0; in RGB mode R = the low byte << 4, G = the high byte << 4, B = 0.
- **Where:** the window's origin plus (x, y), the bottom row first; zoomed by `rectzoom` as
  `lrectwrite` is ([u.hi 84](#uhi-84-rectzoom)), the black pixel past a row 16 pixels long too.
- **PM_TTOB:** the top row first, in its own rows. CONFIRMED by probe rw1 (zooms 1, 1.5, -1,
  -1.25, -1.5, -2, -2.5 and -3.7; heights 3, 5 and 16), with p(k) = floor(k y + 1/2) in doubles and
  y0 the image's y: unzoomed, row r at y0 - r; for y > 0 source row k on rows y0 - p(k + 1) + 1 to
  y0 - p(k); for y <= -1 from y0 + 2 - p(k) up, -trunc(y) rows.
- **Word 4:** the JIT's CP model doesn't skip by it (it skips by 0x60), so rw1's images with a skip
  differ.

**HLE** (2026-12-05, `gfx/hlegl.asm` `hgl_rectw`, `rw_row`): an Image record a row (`img_row`,
kind 0) through the window's origin, the screen mask, the screen and the draw buffers, the fields
placed by the order word as the CP places them, so the JIT's values. Zoomed through `lr_zoom`, with
the PM_TTOB rule above. It skips word 4's bits before the first row (GUESS, as `writepixels`' word
1). Checked offline: igl's ci_rectwrite (gt5's cut 96) the JIT's; probes rw1 (23 images in igl's
colour-index window) and rw2 (9 in its RGB window, widths 1 to 32) approved 2026-12-05, rw2 equal
and rw1's 91 pixels the skip.

### u.hi 84: rectzoom

IRIS GL's `rectzoom(xfactor, yfactor)` sends u.hi 84 {x, y}, two floats; OpenGL's glPixelZoom
sends the same ([hle-opengl.md](hle-opengl.md#gldrawpixels-and-glpixelzoom-uhi-8b-8a-84)). ge.u's
GE_RECTZOOM (0xFFEB6B38) keeps them at ctx + 0x56B0 / 0x56B4. They zoom `lrectwrite`'s u.hi 8B
(GE_LRECTWRITE 0xFFEB76E8, sized by its setup sub_FFEBC890), not its u.hi 8A
([the float path](#uhi-8a-the-float-path)), nor `writepixels` or `writeRGB`
([u.hi 7F](#uhi-7f-writergb-writepixels)).

No trace zooms. The rule below is the JIT's raster words (XY_Image spans, register 0x0F, Load
Data counts) for images spliced into ep4's state before its 11,740th u.lo 04
(`tools/re/splice.py`), 2026-12-02: 8 x 4 images at 1.1, 1.25, 1.5, 1.75, 2, 2.5, 3, 3.7, 0.99,
0.5, 0.3 and 0 to -3.7 in either direction, with and without PM_TTOB; 64 x 8 ones at 0.37 to 5.3;
8 to 72 wide at 2. CONFIRMED for those factors where not marked. With p(i) = floor(i z + 1/2) in
double precision (ge.u steps a double) and the span trunc(w z + 0.5) from a single-precision
product:

| Factor | Columns (x), rows (y) |
|---|---|
| z > 0 | pixel (row) i fills x0 + p(i) .. x0 + p(i + 1) - 1, none where the two are equal (0.5 keeps every other pixel), as far as the span |
| -1 < z <= 0 | nothing (no Load Data words) |
| x <= -1 | pixel i at x0 - i, one column each: each pixel's word goes once and the span runs leftwards, so -2 isn't widened; as far as x0 + trunc(w x + 0.5) + 1, so -1 loses the last pixel |
| y <= -1 | row k from y0 + floor(k y + 0.65) down trunc(y) rows (register 0x0F, a constant: -1.5 fills one row a row, leaving gaps); 0.65 INFERRED, any of 0.6 to 0.7 fits -1.25, -1.5, -1.6, -2.5 and -3.7 |

- **PM_TTOB** (the data's first row the top): for y > 0 the same layout upside down, row k
  filling y0 + P - p(k + 1) .. y0 + P - p(k) - 1, P = trunc(h y + 0.5); for y <= -1 row k from
  y0 + H + (k + 1) T + floor(0.8 + k f) down trunc(y) rows, H = trunc(h y + 0.5) (ge.u's start),
  T = -trunc(y), f = -y - T (INFERRED from -1.25, -2, -2.5 and -3.7: 0.8 is any of 0.75 to 0.9;
  the GEs' pipelined loop wasn't decoded).
- **Widths that are a multiple of 16** (at 2, of 8 to 72 wide: 16, 32, 48 and 64): the GEs step one
  pixel past each row, w + 1 words. The extra word is whatever the GEs' buffer held: 0 in the JIT
  for the first rows and the small images, an earlier row's word in the others (OPEN: whether the
  hardware shows it too). The HLE draws 0 there, where the span reaches it: under x > 0 only where
  p(w) falls short of the span's trunc(w x + 0.5) columns
  ([re-raster.md](../re-raster.md#images-xy_image--load-data), the span's last column); under x <=
  -1 where the span has w + 1 columns or more (x = -2: at its far end, the leftmost).
- **Left of the screen**: an image starting at a negative x is clipped to the screen, zoomed or
  not, by the JIT too: ge.u sends the negative x ([re-raster.md](../re-raster.md#coordinates)).
- **HLE** (`hgl_rectzoom`, `lr_zoom`): u.hi 84 kept in the context's bank (1, 1 at first); a
  zoomed `lrectwrite` drawn as one Image record a source row (`gfx/gfx.inc`), its columns' pixels
  from a map of the rule above and its rows in the record's [20], the rows each pixel fills (the
  JIT's register 0x0F), through the screen mask and the screen.
- **`rectzoomoffset`** (u.hi 85 {ox, oy}, integers; `cp_rectzoomoffset`) says that the image is the
  part from column ox and row oy on of a larger one, so that parts drawn side by side get the widths
  and heights they would have in the whole (INFERRED). With factors above 0 pixel i fills
  x0 + p(ox + i) - p(ox) .. x0 + p(ox + i + 1) - p(ox) - 1, and row k starts at
  y0 + p(oy + k) - trunc(oy y + 1/2) (CONFIRMED 2026-12-17 by venice JIT under 6.2's microcode: 8 x 3
  images at four pairs of factors and seven offsets; GE_RECTZOOMOFFSET is 6.5.22's 0xFFEABE98).
  Factors below 0 move the rows otherwise, not worked out. The HLE takes 0, 0, as nothing is known to
  send another: it is libgl's `glcompat(GLC_ILCMD, {GLC_IL_RECTZOOMOFF, ox, oy})`, by its name meant
  for the ImageVision Library, but no program or library on the disks of IRIX 5.3, 6.2 and 6.5.22
  makes that call. The one other caller of GLC_ILCMD, IRIS Performer, asks whether a texture is
  loaded.

### u.hi 8A: the float path

`lrectwrite` and OpenGL's glDrawPixels send u.hi 8A (`cp_lrectwrite_f`) instead of u.hi 8B
(`cp_lrectwrite_p`) when the pixels need arithmetic per component. The CP then hands the GEs each
component as a float. OpenGL's is carried out ([hle-opengl.md "u.hi
8A"](hle-opengl.md#uhi-8a-the-float-path): the arithmetic, the zoom, what was checked). IRIS GL's
goes through the same code (`hgl_lrectf`) at x, y in the window, by IRIS GL's own rules (below);
`imgview` gave the first recording that has it (iv53, 2026-12-15).

- **When** (libgl's `gl_g_lrectwrite` and the calls that set the fields it looks at: CONFIRMED from
  their code). u.hi 8A goes out when one of these holds, else u.hi 8B:
  - `pixmode` has set PM_INPUT_TYPE to PM_FLOAT or PM_INPUT_FORMAT to PM_LUMINANCEA, or an output
    format of fewer than three components for an input of three or more (wstate + 0x1D9, 0x1D8,
    0x1DC and 0x1DE);
  - `pixeltransfer` has set a scale other than 1, a bias other than 0 (+ 0x238) or PT_MAP_COLOR
    (+ 0x214);
  - `convolve` (+ 0x258), `hgram` (+ 0x23C) or `minmax` (+ 0x254) is on.

  `rectzoom` isn't among them: an image that only `rectzoom` changes goes as u.hi 8B
  ([u.hi 84](#uhi-84-rectzoom)).
  OpenGL's rule is libGLcore's:
  [hle-opengl.md](hle-opengl.md#gldrawpixels-and-glpixelzoom-uhi-8b-8a-84).
- **`pixeltransfer(key, value)`** sends u.hi 8F {key, value}, the value a float (CONFIRMED from the
  code): PT_MAP_COLOR 0 (0.0 PT_MAP_DISABLE, 1.0 PT_MAP_CLAMP, 2.0 PT_MAP_ENABLE), then a scale and
  a bias for each channel, PT_RED_SCALE 1, PT_RED_BIAS 2 and so on to PT_ALPHA_BIAS 8. They are
  OpenGL's keys.
- **Words** (from both senders and `cp.u`'s handler 4139; the names after venice.h's
  `texmemslot`, which keeps the same fields for texture loads: INFERRED):

| Word | Meaning | CP register |
|---|---|---|
| 0, 1 | w, h | |
| 2, 3 | x, y (OpenGL: 0, 0) | |
| 4 | components (`pm_inumc`) | CTR1 |
| 5 | input type (`pm_itype`) | CTR0 |
| 6 | 1 if a convolution filter is on (libgl: `[0x258]`, which `gl_g_convolve` sets; libGLcore: its flag 0x20, glEnable's two convolutions) | [0][01] |
| 7 | flip (`pm_flip`): each pixel's components reversed, ABGR to RGBA | [0][02] |
| 8-14 | `cp_pixmode_f[7]`, the unpacker's modes | [3][00], [3][05], [3][06], [3][01]-[3][04] |
| 15 | the image's words | [3][07] |
| 16, 17 | h - 1, w - 1 | [3][08], [3][09] |
| 18 | the end-of-line offset (`cp_eol_offset`) | [3][17] |

- **What the CP sends** (CONFIRMED: injected u.hi 8As' GE packets through the model, `repipe` with
  REPIPE_PACKETS, 2026-12-02): GE_LRECTWRITE (0x288) {the GE's number, w, h, x, y as floats} to
  every GE; then GE_PIXELS (0x2A4) of the components as floats, 32 to a packet (30 for 3
  components), each packet to the next GE in turn and a row's last packet short (cp.u's row loop
  sends at PBCONTINUE); then GE_PIXEND (0x2A8). Word 5's types as the CP converts them: 0 integers
  (bitmaps), 1 signed bytes, 2 unsigned bytes, 3 and 4 signed and unsigned 12-bit fields, 5 signed
  and 6 unsigned shorts, 7 signed and 8 unsigned ints, all as fractions; 9 floats as they are. The
  unsigned ones are made a 32-bit fraction, the field repeated down the word, then converted with
  truncation: 0x80 is 0x3F008080 (0.50196) and 0xFF is 0x3F7FFFFF, just under 1.
- **What IRIS GL's images come out as** (CONFIRMED 2026-12-15 by venice JIT under the microcode of
  5.3, of 5.3 with patch 918 and of 6.2: injections of all six formats by seven types, each channel
  under a scale and a bias of its own, into ep4's, load3d's and gt5's windows; probe iv1 holds the
  second):
  - Each channel is value x scale + bias, then 12 bits as OpenGL's. The type's factors, which
    OpenGL folds in, are absent: a signed byte c is c / 127, a signed short c / 32767.
  - A luminance is one value for R, G and B, through R's scale and bias, and under a map for alpha
    too ([u.hi 94 and 95](#uhi-94-and-95-pixelmap)).
  - Where the format has no alpha, the GEs send whatever their registers hold: in the JIT, the
    alpha of what was drawn before, in runs of a packet's pixels. The HLE sends 1 through alpha's
    scale and bias.
  - The output format (u.hi 7C 0x0D, which `imgview` sets to PM_RGB) changes no colour when it is
    PM_ABGR, PM_BGR, PM_RGBA or PM_RGB, under maps neither. PM_LUMINANCE changes a luminance image's
    colours under maps, and with PM_LUMINANCEA a luminance image isn't drawn, after which 6.2's
    microcode draws nothing more (venice JIT, 2026-12-17). Nothing is known to set those two, and
    the HLE takes no notice of them.
  - With no scale, bias or map the GEs take the packed path and draw the floats' bits, as they do
    for OpenGL ([hle-opengl.md](hle-opengl.md#the-ges-path-and-texturing-alone)), but for PM_FLOAT
    and PM_LUMINANCEA. libgl sends the others so only under `convolve`, `hgram`, `minmax` or an
    output format of fewer components (not injected).
  - In venice JIT the GEs send a row in whole packets (8 pixels of four components, 10 of three, 16
    of two, 32 of one), so a row whose width isn't a whole number of them comes with the rest of its
    last packet, which neither pipe draws
    ([re-raster.md](../re-raster.md#images-xy_image--load-data), the span's last column).
- **`rectzoom` doesn't zoom them** (CONFIRMED 2026-12-17 by venice JIT under the microcode of 5.3, of
  5.3 with patch 918, of 6.2 and of 6.5.22, and from the code: 6.5.22's `sub_FFEAEB98` leaves its
  zoomed start out where the context's stage is the float path's, 0xFFEB09C8). What it does is cut
  the rows: with N = trunc(w x + 0.5), x the columns' factor, a row draws its first min(w, |N|)
  pixels, pixel i at x0 + i where N > 0 and at x0 - i where N < 0, and each row of the image is one
  row of the screen whatever the rows' factor y. Under PM_TTOB the top row is y0 + trunc(h y +
  0.5) - 1. OpenGL's images on this path are zoomed
  ([hle-opengl.md](hle-opengl.md#uhi-8a-the-float-path)).
- **imgview** (iv53) sends a picture this way when its file's header gives another range than 0 to
  255: u.hi 8F {1, 3, 5} = 255 / the header's maximum (1.0669 for `flowers2.rgb`, whose maximum is
  239), then strips {w, h, x, y, 3, 2, 0, 0, 0x20000000, 0x08080808 twice, 0x1111 four times, n, h -
  1, w - 1, the pad} of RGB bytes, then the scales back at 1.0. The HLE draws all three of iv53's
  (header maxima 239, 251 and 239) as the file times the scale, at every pixel.
- **Not carried out by the HLE**: PM_SHORT_12 and PM_UNSIGNED_SHORT_12 (logged once, not drawn);
  any of these images in a colour-index window (not drawn); `convolve`, `hgram` and `minmax`, which
  no recording has.
- **What the GEs do with OpenGL's** (2026-12-03, from ge.u's code and injections into bt2's state:
  [hle-opengl.md](hle-opengl.md#uhi-8a-the-float-path)): each channel times a scale plus a bias,
  the type's factors folded into glPixelTransfer's (u.hi 8F), the components routed by the format
  (u.hi 7C 0x0B, as GE_PIXMODE takes it), then 12 bits. The earlier injections drew wrong colours
  because they were unzoomed with no transfer, where ge.u's own state picks u.hi 8B's packed path
  and reads the CP's floats as packed pixels (SGI's code, not a model's fault: hle-opengl.md
  ["Which path the GEs take"](hle-opengl.md#the-ges-path-and-texturing-alone)), or GL_LUMINANCE
  (OPEN, likely the injection's own unpacker words). The JIT draws zoomed four-component images
  exactly as the HLE does.

### u.hi 94 and 95: pixelmap

IRIS GL's `pixelmap(map, size, values)` loads a table of 16-bit values, which the images of
[the float path](#uhi-8a-the-float-path) go through once `pixeltransfer(PT_MAP_COLOR, ...)` turns the
maps on. The ImageVision Library applies its look-up tables with it (`ilHwState::setup`: CONFIRMED
from IRIX 6.2's libil). No recording has it.

- **Words** (CONFIRMED: libgl's `gl_g_pixelmap`, IRIX 5.3 and 6.5): u.hi 94 {map, size}, then the
  values by u.hi 95, 32 to a command, a word each; what is left past a multiple of 32 isn't sent.
  size is 256 or 4096 (libgl complains about any other and goes on). On the Onyx the commands are
  0x1D5 and 0x06F (gfx/hlefcg.inc).
- **The GEs' memory**: at its first call libgl has the kernel give the context 0x8000 bytes of it
  (ioctl 0x272C), whose commands are p.hi 09 and 20, as for OpenGL's maps (INFERRED: no recording);
  the HLE needs none. Without them the GEs halt (venice JIT).
- **The tables** (CONFIRMED: GE_INITPIXELMAP and GE_SENDPIXELMAP, 6.5.22's 0xFFEB0400 and 0xFFEB06B0,
  the other releases' the same, and venice JIT): four, of 4,096 entries each, one after another. The
  maps load them so, each value filling 4096 / size entries and counting by its top 12 bits:

  | Map | Table |
  |---|---|
  | MAP_I_TO_I (0) | R's alone |
  | MAP_I_TO_R, _G, _B, _A (1 to 4) | R's, G's, B's, A's |
  | MAP_R_TO_R, MAP_G_TO_G, MAP_B_TO_B, MAP_A_TO_A (5 to 8) | the same four |

- **An image's component** (CONFIRMED 2026-12-17 by venice JIT under the microcode of 5.3, of 5.3
  with patch 918, of 6.2 and of 6.5.22) is v = value x scale + bias, in single precision, and takes
  entry 4095 v of its channel's table, rounded to the nearest, a tie to the even one:
  - Under PT_MAP_CLAMP (1.0) v is clamped to 0 to 1 first. Under PT_MAP_ENABLE (2.0) it isn't: a v
    above 1 takes the next channel's entries and one below 0 the channel's before, the entry's number
    taken as a signed 16-bit one. Outside all four the GEs read whatever their memory holds.
  - A luminance takes the entry of v in each of the four tables: R, G, B and alpha.
  - A format without alpha leaves it as it is without maps: what the GEs' registers hold.
- **ImageVision's use** (CONFIRMED from libil's code): one table on a one-channel image goes as map
  0, on more channels as maps 5 to 7, the same table each; three or four tables as maps 1 to 3 or 4
  for a one-channel image, else 5 to 7 or 8. Then `pixeltransfer(PT_MAP_COLOR, 1.0)`, or 2.0 when
  one of its flags is clear, and an image of PM_LUMINANCE, PM_RGB, PM_RGBA, PM_BGR or PM_ABGR.
- **HLE**: gfx/hlegl.asm's `hgl_pminit` and `hgl_pmdata` (the tables, in
  `pm_tab`), `hgl_pixxfer`, and `af_row`'s `.imap` (a row's entries). The tables begin as 0s in a
  context, and outside the four it takes 0 (GUESS for both: what the GEs' memory holds isn't known).
- **Checked** on the CPU against venice JIT's draw records, all six formats by seven types in both
  modes, under random scales, biases and tables of both sizes: 56,448 pixels, none differs but
  outside the four tables. Probes ip1 to ip3 hold a set of them for IRIX 5.3 with patch 918, 6.2 and
  the Onyx ([re-tests.md](../re-tests.md)). Not run live: no program on the disks that calls it was
  tried.

### u.hi 87, then u.hi FF: lrectread

IRIS GL's `lrectread(x1, y1, x2, y2, parray)` (`gl_g_lrectread` -> libgl `sub_F157A44`) sends u.hi
87 {w, h, x1, y1, h - 1, w - 1}, x and y the window's, and u.hi FF {0xDEADBEEF}, waits on the rdata
page and copies the answer from word 1 as it comes: h rows of ceil(w bits / 32) words, the bits a
pixel PM_SIZE's while the read format is libgl's own (`wstate[0x1DA]` 0, `[0x1DB]` 2; else its
components times their bits), with `bcopy` when there's no PM_STRIDE or PM_OFFSET. A read of 0x7FF
words or more goes through the kernel instead (VENICE_DMAREAD: p.hi 11, u.hi 87, u.hi FF {0xFEED},
p.hi 12, by ODMA into the buffer), and u.hi 86 (8 words: w, h, x1, y1, `wstate[0x1DC]`, a flag,
h - 1, w - 1) replaces u.hi 87 in some modes. nt1's newtoy saves each test with 1,025 of them,
1,281 x 1, then reads it again for its CRC in three by DMA (1280 x 406, 406, 212, 32-bit pixels).

- **Where**: the window's origin plus (x, y), as for `lrectwrite` (INFERRED: the JIT, running
  ge.u, read newtoy's rows 0, 1 and 2, its window at (0, -1), from raster rows -1, 0 and 1).
- **Which buffer**: u.hi A2's word 7, which `gl_loadbanks` makes from `readsource` (SRC_AUTO, FRONT,
  BACK as physical banks; SRC_ZBUFFER -1):
  [u.hi A2](#uhi-a2-8-words-loadbanks-the-draw-and-read-buffers).
- **A pixel**: in RGB mode an ABGR word (R in bits 7:0: libgl's set-up asks for format 0, bytes,
  u.hi 7C 0x0D 0 and 0x0E 2, as X's 32-bit GetImage), in colour-index mode the index, with
  PM_SIZE 8 or 16 packed from bit 31 down, the first pixel leftmost.
- **The rows**: the bottom first; the top first after `pixmode(PM_TTOB, 1)` (ge.u reads downwards
  then, 0x4194 = 0xD, in the JIT).
- **HLE:** `hgl_rdmode` describes the read and `hx_read` makes the answer from the GPU's frame
  buffer; the depth, for word 7 = -1, the 32 bits as stored, as IRIX 6.2's ge.u packs them
  ([re-hle.md](../re-hle.md#reads-x-iris-gl-and-opengl)); PUPDRAW, OVERDRAW and UNDERDRAW read the
  mode's planes, their value as an index (GUESS: [The draw
  modes](#the-draw-modes-pupdraw-overdraw-underdraw)). The DMA path: with p.hi 11's buffer open the
  answer goes there by ODMA, as ge.u's does ([re-hle.md](../re-hle.md#reads-by-dma)). Not carried
  out: u.hi 86, PM_OFFSET, PM_STRIDE, the other formats
  ([re-hle.md](../re-hle.md#reads-x-iris-gl-and-opengl)). Live in nt4: newtoy's saved afun_tex_cyl
  is SGI's gold image in 99.81% of its drawing area; in nt11 (2026-12-02) its CRC lines are its own
  CRC of the words the HLE's DMA reads sent, all ten.

### u.hi 80, then u.hi FF: rectread

IRIS GL's `rectread` (libgl `sub_F1582E8`; GE_RECTREAD, IRIX 6.2's ge.u `sub_FFEB9EC8`, where
`lrectread`'s is GE_LRECTREAD, `sub_FFEB89F0`) sends u.hi 80 with u.hi 87's six words, {w, h, x1,
y1, h - 1, w - 1}, then u.hi FF, and takes the answer as `lrectread` does, but w x h values of 16
bits without a gap.

- **A pixel**, 16 bits whatever PM_SIZE: an RGB pixel's G << 8 | R (the ABGR word's low half), a
  colour-index pixel's index. INFERRED 2026-12-06 from the MPG packer's settings ge.u makes under
  venice JIT: in gt5's RGB window `rectread` at PM_SIZE 32, 16 and 8 got Comp 2, 1 in 8 bits
  (TruncPad 2) each time, as `lrectread` at PM_SIZE 16, whose 32 and 8 got Comp 4, 3, 2, 1 and
  Comp 1; in its colour-map window and in the overlay cell's OVERDRAW Comp 5 in 16 bits (TruncPad
  0) each time, where `lrectread`'s was Comp 1 in PM_SIZE's bits. Comp 5 is the low 32 bits of the
  pixel's fields, of which 16 take field 0, the index, and field 1's low 4 bits (GUESS that those
  are 0, as in venice JIT's colour-index pixels).
- **Where, which buffer, the rows:** as `lrectread`'s ([above](#uhi-87-then-uhi-ff-lrectread)); in
  PUPDRAW, OVERDRAW and UNDERDRAW the mode's planes, their value as an index (GUESS for the
  hardware).
- **The rows** follow each other without a gap, where `lrectread`'s begin at a word each: with an
  odd width a word holds the end of one row and the beginning of the next (CONFIRMED 2027-01-01:
  6.2's libgl, `gl_g_rectread`, copies w x h x 2 bytes as they come, and ge.u's stores into the
  packer leave no gap, 5.3's, 6.2's and 6.5.22's: probe rz1).
- **gt5's igl overlay test** (cut 172:92) reads its cell in OVERDRAW: venice HLE answers with the
  overlay's bank 0 as the cell's own drawing leaves it (offline, `hlereads.py`), whose CRC is
  bac5b715. No live run has checked it (gt5's and gt6's, under venice JIT, came before its reads
  took the planes).
- **HLE:** `h_rectrd` (gfx/hle.asm), `hgl_rdmode` and `hx_read`, as `lrectread`'s.

### u.hi 81 and 82, then u.hi FF: readpixels, readRGB

IRIS GL's `readpixels(n, colors)` sends u.hi 81 {n, n - 1} and `readRGB(n, red, green, blue)` u.hi 82
{n, n - 1}, then both u.hi FF {0xDEADBEEF}: a row of n pixels from the character position to the
right. libgl cuts n to 0x780, sends nothing for n <= 0, and takes the lesser of n and the answer's
first value as the number of pixels it copies and returns (CONFIRMED: libgl of IRIX 5.3 and 6.5;
6.2's INFERRED the same). On the Onyx the commands are 0x154 and 0x194 (gfx/hlefcg.inc).

What the GEs answer (CONFIRMED: GE_READPIXELS and GE_READRGB, IRIX 5.3's `sub_FFEB7CB0` and
`sub_FFEB7FC8`, 6.2's `sub_FFEACEE8` and `sub_FFEAD1A8`, 6.5.22's `sub_FFEACFB0` and `sub_FFEAD220`;
probes rp1-rp3):

- **The count**, the word after the flag: n, or 0 when
  [the character position](#the-character-position) is invalid. The n pixels follow in either case.
- **Where:** the position's x and y in the window, truncated, plus the window's origin; from the
  window's lower left pixel when the position is invalid.
- **The position moves** n to the right, valid or not, and is invalid from there on when its x,
  fraction included, is greater than the window's width. So after a read up to the right edge the
  next one's count is 0.
- **A pixel** of `readpixels` is 16 bits, two a word, the first in bits 31:16: the pixel's first
  field alone, the colour index or R's 12 bits, whatever the colour mode and PM_SIZE (`rectread`
  answers G << 8 | R in RGB mode). Of `readRGB` it is a word whatever the colour mode: R in bits
  7:0, G 15:8, B 23:16 and A 31:24, each the top 8 of its 12 bits.
- **Which buffer:** as `lrectread`'s ([above](#uhi-87-then-uhi-ff-lrectread)). Of the depth,
  `readpixels` gets zeros and `readRGB` the depth's bits 7:0, 19:12 and 31:24 in bytes 1-3; in
  PUPDRAW, OVERDRAW and UNDERDRAW `readpixels` gets the planes' value and `readRGB` its bits 11:4
  (both as venice JIT answers: GUESS for the hardware).
- **An odd n** leaves the last word's low half as the MPG's packer had it, which libgl doesn't read;
  the HLE sends 0 there.
- **HLE:** gfx/hle.asm's `h_rdpixels`, `h_rdrgb` and `rd_answer`, gfx/hlegl.asm's `hgl_rdspan` (the
  row and the count) and `hgl_rdmode`, and gfx/hlex.asm's `hx_read`.
- **Who sends them**: SGI's `cedit`, `imged` and `interp` (IRIX 5.3 and 6.2; 6.5.22 has the first and
  the last) take the colour under the pointer anywhere on the screen with `screenspace`, `cmov2i` and
  `readpixels(1)` (CONFIRMED from their code), so a click outside their window hung them.

**Checked** by probes rp1 to rp3, every word of the answers against venice JIT's; with a program on
all three machines; and with `cedit` and `interp` on the Crimson, each without a display: [igl's
reads](../re-tests.md#igls-reads) (2026-12-17). Not yet seen on one.

### u.hi 89, then u.hi FF: rectcopy

IRIS GL's `rectcopy(x1, y1, x2, y2, newx, newy)` sends u.hi 89 {w, h, x1, y1, newx, newy, h - 1, w -
1}, all the window's, then u.hi FF {0xDEADBEEF} (gt5's igl rectcopy: {0x10, 0x10, 0x40, 0x80, 0x60,
0x80, 0xF, 0xF}). OpenGL's glCopyPixels sends the same command with words 4 and 5 0
([hle-opengl.md](hle-opengl.md#uhi-89-glcopypixels)). What the GEs do, from venice JIT on gt5's igl
rectcopy (a copy at 1, one at rectzoom(2, 1.5)) and on probe rc1 (2026-12-05: 18 copies of a Gouraud
source whose every pixel has its own colour, on a grey ground):

- **Where**: from (x1, y1) plus the window's origin to (newx, newy) plus it, out of the bank u.hi
  A2's word 7 names (`readsource`: [u.hi A2](#uhi-a2-8-words-loadbanks-the-draw-and-read-buffers)).
- **Unzoomed**: pixel i at newx + i, row j at newy + j, PM_TTOB not heeded.
- **Zoomed**: as `lrectwrite` places an image ([u.hi 84](#uhi-84-rectzoom)): floor(i z + 1/2) for
  z > 0 (1.4995 tells it from [OpenGL's](hle-opengl.md#the-zooms-rule), which starts from the middle
  of a 1/16-pixel cell), one mirrored column a pixel for x <= -1 (-1 losing the last), rows down
  from floor(k y + 0.65) for y <= -1, nothing for -1 < z <= 0. The rows are the source's from the
  bottom, from the top under PM_TTOB, but for y > 0 only: y <= -1 takes no notice of PM_TTOB, where
  `lrectwrite` has its own rule. A 15 x 13 source came out the same way.
- **The pixel past each row**: a source row 16 pixels long gets one more word, 0, which the JIT
  draws black where the span reaches it, as for `lrectwrite`'s widths that are a multiple of 16;
  none at 15 wide, none unzoomed. (OpenGL's rows get the word too, but their span never reaches it:
  [hle-opengl.md](hle-opengl.md#the-zooms-rule).) Under a positive zoom only where the rounding
  leaves it inside the span (probe rc1; [re-raster.md](../re-raster.md#images-xy_image--load-data),
  the span's last column); under x <= -1 where the span has w + 1 columns or more.
- **HLE** (`hgl_copy`, `hgl_cpgo`, `cp_snap`, `cp_zrow`, `cp_black`): the source kept by a Snap,
  each destination row an Image record of references to it, unzoomed as above and zoomed through
  `lr_zoom`, the pixel past a row a black value (an index 0 in colour-index mode). venice JIT's
  copies pixel for pixel: gt5's rectcopy cut, 1,328 pixels; rc1 within 16/4095, its Gouraud source
  the HLE's own shading. Through the stencil test, blending, the logic op and
  `wmpack`, not `zbuffer` (probe im3's slots 10-14;
  [re-raster.md](../re-raster.md#images-fragment-operations)). Not carried out: a copy from
  `readsource(SRC_ZBUFFER)` (nothing drawn). In PUPDRAW, OVERDRAW and UNDERDRAW a copy takes
  the planes' value and writes it into the planes, as venice JIT's (probe pl2:
  [The draw modes](#the-draw-modes-pupdraw-overdraw-underdraw)).

## The minor commands

| Tag | Words | Call | Effect |
|---|---|---|---|
| u.hi 04 | 1 | the start (`RE_FOG_MODE`, 0 by default) | the raster's 0x4195 |
| u.hi 0B | 1 (0xDEADBEEF) | the start | graphics-info readback: the HLE answers 1, as the GEs in every trace |
| u.hi 6B | 1 | `getcolor`, `gRGBcolor` | readback: the bank's current index, kept across a new context as the GEs keep it (ov2), or the RGB colour ([re-hle.md](../re-hle.md#readbacks)) |
| u.hi 24 | 1 | `nmode` | NAUTO 0, NNORMALIZE 1 ([Normals](#normals-the-normal-matrix)) |
| u.hi 51 | 1 | `depthcue` | 0 / 1 ([Depth cueing](#depth-cueing-uhi-51-52)) |
| u.hi 52 | 8 | `lRGBrange`, `lshaderange` | the depth-cue ramp ([Depth cueing](#depth-cueing-uhi-51-52)) |
| u.lo B7 | 1 | `initnames` | picking's name stack ([re-pick.md](../re-pick.md#venice-hle-2026-11-28)); not on the drawing path |
| u.hi 78 | 2 | `setlinestyle` | {pattern != 0xFFFF, the 16-bit pattern} ([re-raster.md](../re-raster.md#line-stipple)) |
| u.hi 79 | 1 | `lsrepeat` | the repeat factor |
| u.hi 3D | 1 | `resetls` | 1: the stipple restarts at each segment (IRIS GL's meaning; INFERRED) |
| u.hi 7C | 2 | `pixmode` | the pixel-transfer mode, the context's own (as for X); the HLE keeps PM_TTOB for `lrectwrite` and `lrectread`, PM_EXPAND, PM_C0 and PM_C1 for `lrectwrite` (u.hi 8B), the input format (0x0B) for u.hi 8A, PM_SIZE and the read format and type (0x0D, 0x0E) for `lrectread` |

### u.hi 7A, 7B: setpattern

- **u.hi 7B (32 words):** the pattern's rows, row i in word i, each a 16-bit row twice (row << 16
  \| row), rows 0-15 then 0-15 again (`gl_i_setpattern`). They go to the raster's pattern rows
  0x4140 + i (CONFIRMED by injection, distinct words).
- **u.hi 7A (1 word):** 1 pattern on, 0 off (the solid pattern sends all ones and 0).
- **Drawing** (the JIT's rule, [re-raster.md](../re-raster.md#polygon-pattern)): a polygon's pixel
  (x, y) in raster coordinates is drawn when bit 31 - ((x - xorg) & 31) of row (y - yorg) & 31 is
  set: anchored to the window's lower left (xorg, yorg its raster origin, p.hi 1D). CONFIRMED
  2026-12-01: the GEs write the raster's 0x4182 / 0x4183 = -xorg & 31, -yorg & 31 (injected window
  validations at (5, 9) and (27, 17)), and SGI's image of newtoy's pat_grid (its window at (0, -1))
  has its dots there. The HLE turns the record's pattern block by the origin (`rec_flush`), so
  `gl.frag` keeps its screen rule. ideas1 sends 287 patterns (HALFTONE, 0x5555 / 0xAAAA, for its
  shadow) and 287 solid.

## Typical streams

```
gl start    u.hi 9D x25 (texture registers 0); u.hi 0B; u.hi 04; u.hi 7C x6; u.hi 46; u.lo 95 {LEQUAL};
            u.lo 83 {1}; u.lo 96; u.hi 41; u.hi 43; u.lo B7; u.hi 37 {0} u.hi 50; u.lo 84; u.hi 4E;
            u.hi 4B; u.hi 4F; u.hi 44; u.hi 41; u.hi 3E {0x20,0,0,0,0}
winopen     u.hi A2; u.lo 23 {0}; u.lo 82 {0xFFF}; u.hi 78 x2; u.hi 79; u.hi 3D; u.lo A9 {1};
            u.hi 7B; u.hi 7A {0}; u.hi 2E; u.hi 2F; u.lo 6B (ortho2 of the screen); u.hi 51; u.hi 38;
            u.hi 2E (default depth range); u.hi 52; u.hi 6B
gconfig     (per window) u.hi 2E; u.hi 2F; u.lo 6B (ortho2 of the window); u.hi 3A; u.hi 37 {1} u.hi 50;
            u.hi 4E; u.hi 4F; u.hi 44; u.hi 41; u.hi 3E; u.hi A2 (bank 1, read 1); u.lo 22; u.hi 00
ep4 frame   c4f; clear; push; transforms; { push; translate/rotate/scale; c4f; bgnpolygon v2f x4 end;
            c4f; bgnclosedline v2f x4 end; pop; rotatez; translate } x ~37; pop;
            u.hi 72; u.hi A2 (the other bank); [kernel: p.hi 1E, p.hi 1F]
click6      c3f; clear; light; material; push; translate; rotatex; rotatez; lmodel; lighting on;
            bgnpolygon (n3f (t2f v3f) x4) end ...; lighting off; translate; c3i; scale;
            blendfunction(SA, MSA); push; ...; u.hi 5E (+ FC, FC); u.hi 5E; u.hi 64; u.hi 66; u.lo 6D;
            bgnpolygon (t2f v2f) x4 end ...
ideas1      mmode 1; loadmatrix; mmode 2; loadmatrix I; rotatez; multmatrix x2; translate; light x2;
            material; push; translate; scale .1; rotations; material; lmodel; lighting on;
            bgntmesh (n3f v3f) ... end ...; [setpattern; ... ]; zbuffer on/off; clear; zclear
td_sf:
skyfly HUD  { cpack; (move2i draw2i) x1-2 } (the crosshair); subpixel 1; cpack; { move2i; draw2i x4 } x3
atlantis    (once) texgen S, T (TG_CONTOUR); u.hi 5E; (a frame) u.lo 6D; texgen S, T on; { push;
            translate; rotations; push; translate; getmatrix (u.hi 6F); bgnpolygon (n3f v3f) ... } ...;
            texgen S, T off; u.hi 5D
logo        (in the 1 x 1 placeholder window) { cmov2i(0, y); writeRGB(137, ...) } x 149;
            (its window made, and at each expose) lrectwrite (u.hi 8B) 137 x 149 at (0, 0)
```

## Differences between the JIT and IRIS GL

The HLE has to choose; what it does is said with each. INFERRED from the injections; each is
marked in its section.

1. **A Gouraud line's first pixel** can lose a channel in the JIT: under `subpixel(FALSE)`, and on
   a smooth line, the GEs' start pixel lies a little before the vertex, so a channel at its largest
   starts past 4095 there and wraps to 0
   ([re-raster.md](../re-raster.md#edge-primitives-fragments)). In the HLE it stays at its
   largest.
2. **Specular** is the GE's table, within 0.02 of pow, and spots are a table too ([The GEs'
   powers](#the-ges-powers)). The HLE uses pow (Ty, 2026-11-28; the tables were tried: re-hle.md
   "The GEs' powers").
3. **Negative colours**, a light's sum below 0 too, are drawn at full brightness by the JIT (4095
   for -0.0001 to -3). The HLE clamps them to 0 (gl.vert).
4. **Colour indexes past u.hi 50's clamp**: the GEs give the largest index on two vertices of each
   three and 1 on the third ([the clamp](#uhi-37-1-word-colour-mode-then-uhi-50-1-word-the-clamp)).
   The HLE gives the largest on all three. No program sends one.
5. **Triangles take the integer part, clears round** colour to 12 bits (a triangle's colour is
   the GE's, rounded to 10 fraction bits: floor(c x 4095 + 1/2048), [The colour
   commands](#the-colour-commands)). The HLE does both.
6. **Depth is stored only with the test on**, though zwritemask stays 1
   ([re-raster.md](../re-raster.md#depth-z)). The HLE does the same.
7. **writepixels from an odd halfword** draws libgl's extra halfword first in the JIT (u.hi 7F
   word 1 isn't applied). IRIS GL skips it, and so does the HLE (no trace sends it).

What the HLE must not "fix", because the GEs do it on purpose:
- a uniform scale leaves normals alone (ideas1 depends on it);
- shininess 0 means no specular;
- x and y aren't clipped to the viewport, only to the scissor;
- lines leave out their upper end, closed lines their last corner;
- a flat polygon takes its last vertex's colour on every triangle;
- under LMC_COLOR a colour command after the last normal leaves the vertices after it unlit, in
  that colour and its alpha (SolidView's X-ray polygons in td_sf);
- only moves, draws and point vertices set the current graphics position, and each draw starts
  the line stipple afresh;
- a cmov outside the clip volume keeps the old position for u.hi 7F rows, while text isn't
  drawn there.

## Word counts and cmd_table

**Every GL-era command of ep4, click6 and ideas1 has the count `cmd_table` gives** (95 tags,
CONFIRMED by `build/re/hle/gl/scripts/wcmp.py` over the three cmdseq files). No mismatch.

**td_sf's move / draw, texgen and u.hi 7F:** u.hi 14 and 16 (3 words), u.hi 69 (2) and u.hi 6A
(6) have `cmd_table`'s counts in all of td_sf. u.hi 7F is 8 + word 6 words: 145 is the one size
td_sf sends (`writeRGB(137)`), so a fixed count would cut another row short or run it into the
next command; `cmd_table` takes the count from word 6 (`W_CNT`, `hlecmds.py`'s OVERRIDE), as it
takes u.hi 7E's and 8B's from theirs ([re-hle.md](../re-hle.md#drawn-at-the-last-word)). u.hi 75's
19 or 33 words it takes to the next tagged store (`W_TAG`: IRIS GL never sends in-band). u.hi 13,
15, 1B, 1C and u.lo 4E, 4F are 3 words from every libgl sender (INFERRED; all but 4F always so in
the recordings on disk, CONFIRMED), as are u.hi 17-1A, 1D, 1E and u.lo 50, 51, and `cmd_table` has
them all as 3 (the first six, `W_TAG` before).

**In it by hand** (`hlecmds.py`'s EXTRA), as `hlecmds.py` doesn't see 3-way senders: u.lo 07 (1) and
u.lo 4C (18, the back material), the surfaces' u.hi 05 (1), u.hi 0F / 10 / 11 (2 / 3 / 4) and u.hi
0E (8, taken to the next tagged store), all from recc2's powerflip; u.lo 25 (7: rec8's powerflip);
u.hi 40 (1, `ildraw`: iv53's `imgview`, 2026-12-15); u.lo 06 (1, an evaluated surface's `bgnqstrip`)
and [the short, integer and double forms](#the-short-integer-and-double-forms) (2026-12-17); u.hi 81
and 82 (2, `readpixels` and `readRGB`), u.hi A1 (1, `getscrbox`) and u.hi 94 (2, `pixelmap`), which
no recording had (2026-12-17); u.hi 07 (1,
[round multisampled points](#uhi-07-1-word-round-multisampled-points)) and the
[fast spheres](#fast-spheres-uhi-cc-d4-d3)' u.hi CC, D4 and D3 (1, 4 and 4), which no recording
had either (2026-12-21). Their counts are the command processor's: the same handlers in IRIX 5.3's,
5.3 + patch 918's and 6.2's `cp.u` (CONFIRMED from the three images, `build/old/imgview53/uc`), and
the Onyx's `fcg_cp.u` takes CC, D4 and D3 as FCG commands 0x1B6, 0x1B5 and 0x175
(`gfx/hlefcg.inc`).

**Not in `cmd_table`.** The HLE logs one of these as unknown, takes it to the next tagged store
(which is right for IRIS GL, which never sends in-band) and does nothing. None came in any
recording or live run (the one there was, i3dm's u.hi 07 on the Onyx with four RM5s on
2026-12-17, is in it). Word counts from the RealityEngine2's command processor,
senders from IRIX 6.5's libgl:

| Tag | Words | Sender | Without it |
|---|---|---|---|
| u.hi 12 | 5 | an evaluated surface's points of five numbers (`gl_x_surfpts`): `nurbssurface`'s type N_C4DR, a rational colour surface | the surface has no colours of its own |
| u.hi 85 | 2 | `rectzoomoffset`: nothing known ([above](#uhi-84-rectzoom)) | a zoomed part of an image can have columns or rows a pixel off |
| u.lo FF, u.hi 96 / 97 | 16, 8 / 8 | the GPI's reads, copies and texture loads (video) | nothing moves |
| u.hi 0A, u.hi B7 | 1 / 1 | statistics (`glcompat`) | none |

## Open questions

- **Colour-index lighting's table steps**: the HLE takes pow, which leaves an index either way
  of the GEs' (up to 5 on wide index ranges): whether to take the GEs' table there is Ty's call.
- **u.lo 85 {3, 1, colour}** (`czclear` outside NORMALDRAW): what the colour word is.
- **Stereo windows** (`stereobuffer`): which bank numbers u.hi A2 then has, up to four, wasn't looked
  at; OpenGL's are ([hle-opengl.md](hle-opengl.md#ulo-f1-1-word-gldrawbuffer)).
- **u.hi 2E word 0** (pick / select mode): untested in a picking trace.
- **u.lo 6D word 0** past bit 2 (what the GEs make of bit 0, the clamp bits and `TX_SELECT`'s
  0x80 / 0x100) and 0x1003 (INFERRED only): meaning.
- **Text:** glyphs taller than 28 rows (GUESS: split into several u.hi 75s) and the scissor on
  them.
- **The current colour under lighting**: the GEs keep the last normal's lit colour as the current
  one ([re-hle.md](../re-hle.md#readbacks)); the HLE lights in the vertex shader and doesn't.
  Whether a program draws unlit after lit without a colour of its own isn't known.

- **u.hi 7F:** whether the hardware skips word 1's bits (the JIT doesn't); words 3-5's fields
  (cp.u takes word 4 or 5 by its colour mode; the JIT's pixels don't depend on them); a row
  before any cmov.
- **texgen:** what R does in the raster; the GE's state before any u.hi 6A in other programs. A q
  that varies across a primitive is projtex's (recc2,
  [u.lo 31](#ulo-31-2-words-t2f-the-texture-matrix)).
- **Move / draw:** whether draws are lit.
- **rectzoom** ([u.hi 84](#uhi-84-rectzoom)): the word past each row of a width that is a
  multiple of 16, on the hardware; the constants 0.65 and 0.8 of the negative factors' rows (the
  GEs' loop not decoded).
- **u.hi 8B** ([lrectwrite](#uhi-8b-lrectwrite)): three and four 32-bit components (how the CP
  counts a pixel's two fields), PM_SIZE 1 without PM_EXPAND, PM_SIZE 4.
- **u.hi 8A** ([the float path](#uhi-8a-the-float-path)): the 12-bit types, which the HLE doesn't
  carry out; a colour-index window's images, through `pixelmap`'s MAP_I_TO_I or not (not looked at).
- **The fast spheres' picture** ([Fast spheres](#fast-spheres-uhi-cc-d4-d3)): how the image
  engines make it from the texel, the colour and the depths (the HLE's rule is a GUESS), and
  whether anything on the hardware used them with 6.2 + patch 2739's or 6.5.22's microcode, where
  the GEs fault at each sphere's second triangle.
- **Round multisampled points** ([u.hi 07](#uhi-07-1-word-round-multisampled-points)) on the
  hardware: the GEs' side is CONFIRMED; no picture of the board's to compare.
- **u.hi 40** ([ildraw](#uhi-40-1-word-ildraw)): drawing into a hidden buffer, and reading or
  copying one (`readsource(SRC_ILBUFFER_1)` and up); no recording has any.

## Sources

In order of authority:
1. **libgl.so** (`/gfx/arch/IP7RE/libgl.so`), read in an IDA listing (see
   [How this was found](#how-this-was-found)). Every word layout above comes from the code that
   stores it.
   - The copy listed is `usr_full_p0.img`'s, which its version string names patch 918's build
     (January 1996). The traces ran IRIX 5.3's own (October 1994). From file offset 0x28000 to
     0xF0000, which holds all the code, the two differ only in that string (14 words). They are
     quickstarted at different bases, 918's at 0xF0E0000, 5.3's at 0xF0B0000 (the dynamic and data
     sections weren't compared word by word).
   - So this listing's addresses are 0x30000 above [irisgl.md](irisgl.md)'s: `sub_F166CF8` there
     is `sub_F196CF8` here.
2. **The traces' command sequences**: `build/re/hle/cmdseq/{ep4,click6,ideas1}.txt` (real
   values), and `td_sf` for text, move / draw, texgen and u.hi 7F; iv53 (IRIX 5.3's `imgview`, live
   with venice HLE on 2026-12-15: [re-hle.md](../re-hle.md)) for u.hi 40, 8A, 8B and 8F.
3. **What the JIT does with them.** The reference model (`repipe`, `rerast`) runs the real `cp.u`
   and `ge.u`, then the raster model ([re-raster.md](../re-raster.md)). Commands were injected
   into a trace's state and the result read three ways: the drawing GE's vertex table (window
   coordinates, colours), the raster registers (`rerast --polys`: each triangle's raster
   vertices), and whole frame buffers (`--whole`, `rerast ... fb.bin`, diffed against a run that
   injects nothing). "JIT" in this page means this result. It is what the HLE is compared with; it
   is not the hardware.

The HLE's side: `gfx/hlegl.asm`, `gfx/gfx.inc` (`DRAW_GL`), `gfx/shaders/gl.vert` and `gl.frag`;
its checks are [re-hle.md](../re-hle.md)'s.

SGI's names: the microcode report, `build/re/ucode_versions/REPORT.md` (Appendix A for the CP
commands, Appendix B for the GE commands, both INFERRED), and IRIX 6.0 `gl_dev`'s
`usr/include/VENICE/gecmds.h` (copy in `build/re/ucode_versions/include_VENICE_1101386936/`, not
in git).

### How this was found

1. **Extract libgl.so** (read-only): `MSYS_NO_PATHCONV=1 python tools/efs.py
   build/re/usr_full_p0.img get /gfx/arch/IP7RE/libgl.so build/re/hle/gl/libgl/libgl.so`. Then, from
   Git Bash with `PYTHONPATH='ROOT\tools\re\ida\pyshim'` (ROOT: this repository's folder): `idat.exe
   -A -pmipsb -Lbuild/re/hle/gl/libgl/ida.log -obuild/re/hle/gl/libgl/libgl.idb
   "-Stools/re/ida/idadis.py build/re/hle/gl/libgl/libgl.dis" build/re/hle/gl/libgl/libgl.so`.
   (PowerShell splits the `-L` argument at its dot.) IRIX 5.3's own build has the same code, at base
   0xF0B0000 ([Sources](#sources)).
2. **Senders.** A tag's stores are `sw`/`swc1 $r, 0x4000 + tag * 8($zero)`; data words go to
   0x4000. `build/re/hle/gl/scripts/senders.py TAG --show` prints every function that stores to
   a tag. 3-way senders store 0 to 0x3000 and halfword marks `0xTTNN` / `0xTT80|NN` (the tag, the
   count less 1) into the user's array.
3. **The traces' commands** with names: `build/re/hle/gl/scripts/gl.py FILE first last --noctx`
   (cpnames.txt's names; `tools/re/gltrace.py`'s lookups are empty without the cmdmap scans).
4. **Injection**: `build/re/hle/gl/scripts/hinj.py` runs the copied tools
   (`build/re/hle/gl/bin/repipe.exe`, `rerast.exe`): `repipe TRACE - --inject K script --tag 4
   --rast X.rast [--whole]`, K counting the trace's u.lo 04 commands (ep4 200: full screen, RGB,
   double-buffered, depth test off; click6 50 / 60: the 800 x 800 window at (240, 112)). Then:
   - geometry and colour: the vertex table ("vtx" lines: words 8, 9 window x, y plus a bias,
     10 clip z, 11 1/w, 24-27 RGBA x 4095) and `rerast --polys` (each triangle in raster
     coordinates);
   - planes: the "reg" lines (0x17 / 0x1A / 0x1D the flat colour in bits 47:25 / 1024; 0x21-0x23
     depth x 4096; 0x29 / 0x2D S and T);
   - registers a command writes: `rerast --pt`;
   - pixels: `--whole`, `rerast X.rast x.png fb.bin`, diffed against an empty script's dump.
   The experiments are `exp_*.py` there (scratch, not in git): xform, xform2, depth, depth2,
   depth3, colour, prim, lines, lines2, linecol, clear, clip, zclip, window, light, light2,
   light3, masks, subpix, tex, tex2, qstrip, concave, ci_text; the stack depth and a few one-off
   checks were run inline.
5. **Move / draw, texgen, u.hi 7F** (td_sf's families), the same way: `exp_movedraw.py`,
   `exp_movedraw2.py` (ep4 200: pixels), `exp_mdcol.py`, `exp_mdstip.py` (the registers a draw
   and a `bgnline` segment make: `RERAST_REGLOG=1 rerast X.rast x.png` prints every register
   write); `exp_tgvtx.py` (where s, t, r, q sit in the vertex table), `exp_texgen.py`,
   `exp_texgen2.py`, `exp_texgen3.py` (click6 60), `exp_tgatl.py` (td_sf itself, injected at its
   first u.hi 6F: `--tag 0x16f`, K = 1); `exp_wpix.py` to `exp_wpix3.py`, `exp_wlong.py`,
   `exp_cpos.py` to `exp_cpos4.py` (ep4 200). Which vertices are lit: `exp_litwhen.py` to
   `exp_litwhen4.py` (ep4 200), `exp_litsv.py` (td_sf, `--tag 0x141`, K = 7146). Two things to
   know when injecting:
   - **A u.hi 7F's last pixels wait for the next command:** cp.u sends a row 16 pixels at a time,
     and the last chunk only when another tagged store arrives. End a script with one (u.hi 72).
   - **repipe's script lines take 64 tokens:** a longer command goes on in lines tagged `000`
     (data words), as `exp_wlong.py` does. (Rows past 55 pixels on one line came out wrong.)
   Helpers in `build/re/hle/gl/scripts/`: `fn.py NAME|ADDR` prints a function from `libgl.dis`;
   `tscan.py TRACE TAG [n] [count]` prints the GEs' MPG-side stores after a trace's n-th command
   of a tag (the answer to td_sf's first u.hi 6F came this way). cp.u's handlers:
   `REPIPE_CPIMG=FILE` makes repipe dump the CP image as loaded, and `python tools/re/cpdis.py
   FILE` lists it (u.hi 7F: `CMD(USER,HI,7F,H0)`).
