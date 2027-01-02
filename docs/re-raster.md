# RealityEngine raster stage (the Triangle Bus as modelled)

How the emulator turns the GEs' raster output (the "Triangle Bus" words) into pixels: the
register words it understands, every primitive it draws, the frame buffer it draws into, and how
much of each is known, fitted or guessed. Nothing here is confirmed on hardware.

The code is [gfx/raster.asm](../gfx/raster.asm) (Triangle Bus words to the draw list; its header is
the spec), which follows the C reference model
[tools/re/repipe/raster.c](../tools/re/repipe/raster.c) (`rerast`) operation for operation, and the
compute shaders that draw the list ([re-renderer.md](re-renderer.md),
[re-renderer.md](re-renderer.md#how-a-list-is-drawn)). The DG2 display side of raster.asm is
[re-display.md](re-display.md)'s subject.

## Status

As of 2026-12-30. The evidence labels (KNOWN, CONFIRMED, INFERRED, FITTED, DECODED, MEASURED,
CHECKED, GUESS) are the source's own; each section says how its rules were found.

**Works:** everything that the PROM, the X server, IRIX's desktop and the programs recorded so far
send, and what libgl and libGLcore can send besides, as far as their code and injected commands show
it:
- **Primitives:** rectangles, spans, glyphs, X's masked spans with their logic function and plane
  mask ([XY_X](#xy_x-masked-spans-irix-62s-text)); lines, points and characters through the
  triangles' fragment stage ([Edge primitives' fragments](#edge-primitives-fragments)); triangles
  from their edge functions; the [polygon pattern](#polygon-pattern), [line stipple](#line-stipple)
  and [smoothing](#antialiasing).
- **Pixels:** the depth, stencil and alpha tests, [blending](#blending) with [destination
  alpha](#destination-alpha), [logic ops](#logic-ops), colour masks ([masked
  clears](#masked-writes-glclear-under-glcolormask) too), [fog](#fog), colour index and RGB, one and
  two buffers, the [overlay, underlay and popup planes](#overlay-underlay-and-popup-planes), and the
  accumulation buffer of [12](#the-accumulation-buffer) and [24 bits](#the-24-bit-buffer).
- **Pixel sizes:** small, medium and large pixels on one, two and four RMs ([Tiles, pixel sizes and
  the RM count](#tiles-pixel-sizes-and-the-rm-count)), display formats of up to 2560 x 2048, and
  [multisampling](#multisampling) with 4, 8 and 16 samples, its masks, alpha to mask, [round
  points](#round-points) and the samples' tags.
- **Textures:** every texel kind, 2D and [3D](#3d-textures), W x H up to the RM type's size
  ([Texture memory and the RM type](#texture-memory-and-the-rm-type)), filtered in [12
  bits](#the-texels-precision); [sharpen and detail](#sharpen-and-detail),
  [bicubic](#bicubic-textures) and [shadow textures](#shadow-textures), [lookup
  tables](#texture-lookup-tables), [component select](#component-select); copies of the depth or a
  colour buffer into texture memory ([Frame buffer to texture
  memory](#frame-buffer-to-texture-memory), [Colour copies](#colour-copies)).
- **Images and reads:** images and copies through [the fragment
  operations](#images-fragment-operations), stencil and depth images, zooms, copies from one buffer
  [onto itself](#copies-onto-themselves), and [host reads](#the-readback-path), of depth and stencil
  too.

**Checked:** the emulator's raster draws what the C model draws, in every pixel, on the recorded
traces and injected probes that regress.py keeps; a live run equals its replay; and SGI's own
pictures, newtoy's ten reference images and the diagnostics' six gold frames, say how near both are
to the hardware ([re-tests.md](re-tests.md#sgis-gold-frames)). What no recorded session uses
(bicubic textures, lookup tables, component select, the LEQUAL shadow maps, colour copies, copies
between buffers, destination alpha and more) is checked by probes alone: SGI's microcode, given the
command under venice JIT. Its section says so.

**Missing:** the area-sampled multisample mask and the rest of [Multisampling](#multisampling)'s
open list; the pixel transfer on copies (a reference carries no value: [The readback
path](#the-readback-path)); and what ge.u and the libraries ask for, but no recording has, found as
the manual was checked (2027-01-01): the overlay's clip ID under `OVERDRAW` ([Overlay, underlay and
popup planes](#overlay-underlay-and-popup-planes)), `TV_ALPHA` for a shadow map ([The texture
environment](#the-texture-environment)), and `TX_SELECT` and `TX_TILE` (0x1006 / 0x1007, [Open
questions](#open-questions-and-codecomment-disagreements)).

## Role

On the real RealityEngine the GEs (i860XP) send raster commands over the Triangle Bus to the
raster memory boards (RM4), whose fragment generators scan-convert and write the frame buffer.
Ty's notes: *nothing* about the Triangle Bus is documented; it is to be inferred from GL commands
traced through CP and GE. No raster hardware is
modelled.

Decision (Ty, 2026-10-28): the emulator's cut is at the Triangle Bus. The guest's own CP
and GE microcode run translated, the GE's output stores go through the GEF conversion
([gfx/gef.asm](../gfx/gef.asm), see [re-gef.md](re-gef.md)) and arrive here as (register, 48-bit
word) pairs. `raster_word` decodes them into a list of host draw entries, which
[re-renderer.md](re-renderer.md)'s compute shaders draw.

Names (2026-11-29): the GEF's conversions and output-address fields (`ge_gef.h`), the MPG-side
registers (`ge_g.h`, `ge_mpg.h`) and the GE's memory regions (`gemem.h`) are SGI's, from IRIX 6.0's
VENICE headers (CONFIRMED: the headers name those codes, fields and addresses themselves); the
registers' `PG_` spellings and the formats SGI's microcode stores them in are `ge_pgs.h`'s; GE
commands are named from `gecmds.h`, carried to 5.3's and later `ge.u` by matched routines
(INFERRED: the microcode report's Appendix B). The names this page used before follow each at its
first mention.

Every rule below was inferred from what ge.u / GE8prom.u send for known inputs and from the
pictures they must produce (the PROM boot screen, the X server, 4Dwm, xterm, buttonfly, and the GL
programs named in each section).

## Interfaces

### Emulator-internal

| Symbol | Contract |
|---|---|
| `raster_word(u32 reg ecx, u64 word rdx)` | One Triangle Bus word. Called through `g_gef_word` by [gfx/gef.asm](../gfx/gef.asm) for every raster-side store with SEND, and by `gfxview` for its word records. Runs on the thread that runs the pipe: the pipe thread by default, the CPUs' thread with `-u`, `-a` or `-g` ([re-threads.md](re-threads.md#the-pipe-thread)); with the GEs on worker threads (the default) their words reach it through the merge on the pipe thread ([re-threads.md](re-threads.md#the-ges-on-workers)). [raster.asm:2198](../gfx/raster.asm#L2198) |
| `g_draw_cur`, `g_draw_n` | The draw list being filled, `draw_t[DRAW_MAX]` (65536), and its entries so far. The list is `raster.asm`'s own array, or with `-2` one of the lists [gfx/vkthread.asm](../gfx/vkthread.asm) hands round. `new_entry` calls `vk_draw` when full ([raster.asm:736](../gfx/raster.asm#L736)); `vk_draw` resets the count. |
| `g_texw`, `tex_ctab` | Texture memory as the CPU has it (two banks of 2^19 words, an RM5's of 2^21), and the textures decoded on the GPU at the bins buffer's TEXR (`tex_decode`, one `vk_tex` a level: W x H u32s, R \| G << 8 \| B << 16 \| A << 24), up to `TEX_SLOTS` of them ([Which textures stay decoded](#which-textures-stay-decoded)). |
| `g_raster_readback` | `void (*)(x0, x1, y0, y1)`: a raster read for the CP. [gfx/pipe.asm](../gfx/pipe.asm) sets it to `pipe_readback` → `cp_readback`. 0 = none. |
| `raster_snap_pixel(x, y)` | A pixel of the last read, as a host read's packer gets it ([What a host read gets](#what-a-host-read-gets)); called by [sys/mpg.asm](../sys/mpg.asm). |
| `g_swaps` | IMP writes that flip a display ID's BUFFER bit: the guest's swaps, which the host presents on ([re-renderer.md](re-renderer.md)). |
| `g_raster_verbose` | Log each register nothing draws, once (host `-V`, gfxview `-v`). |
| `gfx_vc`, `gfx_mpg_vc`, `gfx_vc_read`, `g_dg_cur_x/y` | The DG2 side: see [re-display.md](re-display.md). |

`getest.exe` links `raster.asm` with a stub `vk_draw` that draws nothing and `vk_lut = 0`
([gfx/test/getest.asm:650](../gfx/test/getest.asm#L650)).

### Coordinates

Raster coordinates have y = 0 at the bottom row ([gfx.inc:45](../gfx/gfx.inc#L45)); the display
flips. The frame buffer is 1280 x 1024, the textport's setup (Ty's first config: 1 RM4,
1280x1024), on one, two or four RM4s: small pixels on one, medium on two, large on four ([Tiles,
pixel sizes and the RM count](#tiles-pixel-sizes-and-the-rm-count)). A larger video format has a
frame buffer its own size ([Formats past 1280 x 1024](#formats-past-1280-x-1024)).

**x interleave.** Every x on the bus (rectangle corners, XY words, the scissor) is in
fragment-generator interleaved form ([raster.asm:19](../gfx/raster.asm#L19), `raster_unx` at
[raster.asm:2007](../gfx/raster.asm#L2007), its 10 the configuration's group: [Tiles, pixel sizes
and the RM count](#tiles-pixel-sizes-and-the-rm-count)):

    x' = (x / 10) << 4 | ((x / 2) % 5) << 1 | (x & 1)
    x  = (x' >> 4) * 10 + ((x' >> 1) & 7) * 2 + (x' & 1)

read as 5 fragment generators, each owning 2 adjacent columns of a 10-pixel group (INFERRED from
the textport, raster.c header). The GEF's conversions `FX9p1p3` / `FX9p1p3S13` (codes 0x16 /
0x17) produce exactly this form from a float x ([re-gef.md](re-gef.md)).

**x is signed**, its 13 bits columns -2560 to 2559, negative left of the screen (INFERRED,
2026-12-10): SGI's `img_x_prm_rm1` streams have image spans from 0x1FF0, 0x1FE9 and 0x1FD0 to
columns 11, 12 and -8, which signed are columns -10, -11 and -30, as far from their ends as the 21,
23 and 22 Load Data words that follow them; and the conversions wrap a negative x the same way, at
512 groups of 10 columns. (The scissor's 12 bits are the half from 0 up.) ge.u adds 5120 to the x of
an image or a copy and 4096 to its y, a whole wrap of each (CONFIRMED in `sub_FFE8E5F0`), so a place
left of the screen or below it comes wrapped from the GEs as well; triangles and lines start at the
scissor's edge (the setup's limits 0x3280-0x328C, made by `sub_FFEA1278`). Taken as unsigned, x
would lose what is on the screen of an image that starts left of it.

**XY word** (`XY_Point`, `XY_Line`, `XY_Image`, `XY_Poly`): y in bits 47:34 (14-bit signed), x1 in
25:13, x0 in 12:0, both interleaved. `ge_pgs.h`'s store macros call x0 the initial x and x1 the end
x (`PGS_TINITX_W` / `PGS_TENDX` for `XY_Poly`, `PGS_LINITX_W` / `PGS_LENDX` for `XY_Line` ...,
formats `FX9p1p3` / `FX9p1p3S13`, y `F14p0S34`): SGI's INITX and ENDX (INFERRED from the macro
names).

An image's span whose x0 and x1 come out 2,560 columns or more apart has its negative end past
column 2559 instead (GUESS: 13 bits can't tell them apart. GLperf's 2560 x 2560 image in the gltest
run gt5 is drawn at x 72 to 2632, -2488 signed, and copied leftwards from 2631).

## The Triangle Bus registers

The register numbers are GEF output register numbers (store address bits 9:3,
`GEF_OUTREGS_DST_ADDR` in `ge_gef.h`). The names are the RE diagnostics' (`PGGEFRegs`, via
[tools/re/regs.py](../tools/re/regs.py)): **known** as names, not as semantics. SGI's `ge_pgs.h`
spells the same names `PG_XY_POLY`, `PG_E1SLOPE`, `PG_DRDLEAP`, `PG_SCISSOR1`, `PG_LOADDATA`,
`PG_FINISH`, `PG_PASSTHROUGH` and so on; its `pgsregs.h`, which numbers them, isn't in the
collection. "Use" is what the model does with the word.

| Reg | Diags name | Use in the model |
|---|---|---|
| 0x00 | XY_Poly | A triangle (`poly`) |
| 0x01 | XY_Line | Edge primitive; in the glyph mode (passthrough 0x418E neither 0 nor 3), the glyph rows are its stipple ([below](#the-glyph-rows-as-a-stipple-xy_line-in-the-glyph-mode)) |
| 0x02 | XY_Point | Edge primitive when 0x418E = 0 or 3, else a glyph |
| 0x03 | XY_Image | Starts an image span (Load Data pixels follow) |
| 0x04 | XY_X | A span of masked pixels, 10 a Load Data word: IRIX 6.2's X text ([below](#xy_x-masked-spans-irix-62s-text)) |
| 0x05 | S_TexLoad | Starts a texture download |
| 0x09-0x0B | Thresh1-3 | Not used (multiples of the edges' slopes: [What the GE sends for a triangle](#what-the-ge-sends-for-a-triangle)) |
| 0x0C / 0x0F / 0x12 | E1 (also "DYDLeap") / E2 / E3 | Edge values, bits 33:0 signed |
| 0x0D / 0x10 / 0x13 | E1Slope / E2Slope / E3Slope | dE/dx in 24:0, dE/dy in 47:25, both signed |
| 0x0E / 0x11 / 0x14 | DE1DLeap ... | Not used (the edges' change over ten columns: [What the GE sends for a triangle](#what-the-ge-sends-for-a-triangle)) |
| 0x15 / 0x16, 0x18 / 0x19, 0x1B / 0x1C | DRDX / DRDY ... DBDY | A triangle's colour steps (Gouraud, [below](#xy_poly-triangles)); flat elsewhere |
| 0x17 / 0x1A / 0x1D | DRDLeap / DGDLeap / DBDLeap | The colour R / G / B at the start pixel (`F13p10S25`, conversion 0x14: field 47:25, 10 fraction bits), and 10 x the x step in 24:0 |
| 0x1E-0x20 | DADX .. DADLeap | Alpha: the steps and the start value, in R's form; used when blending ([Blending](#blending)) and by the alpha test |
| 0x21-0x23 | Z / DZDX / DZDY | The depth plane: start, x step, row step ([Depth](#depth-z)) |
| 0x24 | DZDLeap | Not used (the depth's change over ten columns, as the other leaps) |
| 0x25-0x28 | W .. DWDLeap | Texture W: start, x step, y step (leap unused) |
| 0x29-0x2C | S .. DSDLeap | Texture S: start, x step, y step (leap unused) |
| 0x2D-0x30 | T .. DTDLeap | Texture T, as S |
| 0x31-0x34 | U .. DUDLeap | A shadow texture's R plane, as S ([Shadow textures](#shadow-textures)) |
| 0x40 | E4 | Offset of E3 (the second edge of E3's band) |
| 0x42 | LineStp1 | Line stipple pattern, 15:0, low bit first ([Line stipple](#line-stipple)) |
| 0x44 | StpBackground | An opaque `XY_X`'s background: R \| G << 12 \| B << 24, 12 bits each, or the index in 11:0 ([XY_X](#xy_x-masked-spans-irix-62s-text)) |
| 0x45 | Scissor1 | y scissor: ymin << 11 \| ymax (inclusive); reset value 0x3FF (0..1023; a larger screen's last row) |
| 0x46 | COVGCtl | A field for each kind, points 1:0, lines 3:2, polygons 5:4: 1 smooth, a line's or point's alpha scaled by the coverage table, a polygon's by its count of 64 samples; 2 and 3 multisampling, a polygon's, line's or point's samples inside it (3's area-sampled mask taken as 2's point-sampled one: [Multisampling](#multisampling)) |
| 0x47, 0x4E, 0x52, 0x53 | MaskSel1-4 | A multisample pattern: sample s's place, two signed 3-bit offsets from the pixel's middle in eighths of a pixel, in register s >> 2, bits 6 (s & 3) + 5 to 6 (s & 3) ([Multisampling](#multisampling)); 0 under `linesmooth` ([Antialiasing](#antialiasing)) |
| 0x48 | Finish | Written by the GE with a download's last, partial chunk; takes back the copy that came early ([Textures](#textures)) |
| 0x49 | LoadData | Next image pixel, or next texture download word |
| 0x4A | Misc | Bit 0: the texture uses r (3D, shadow). Bit 1: an image goes from left to right, 0 under `PM_RTOL`. Bit 2: in the colour index mode, from bit 0 of the context's 0x6BE0 (not understood). Bit 7: an opaque `XY_X` (its 0 bits in StpBackground); X's 1-bit images 0x02 or 0x82 ([XY_X](#xy_x-masked-spans-irix-62s-text)) |
| 0x4C | LineStpCtl | Bit 1 = line stipple on; 10:3 = -repeat (INFERRED) |
| 0x4D | Scissor2 | x scissor: xmax << 12 \| xmin (interleaved, inclusive); reset 0x7F9000 (0..1279; a larger screen's last column) |
| 0x51 | StippleInit | A line segment's stipple state at its first pixel: index 11:8, count 7:0 (INFERRED) |
| 0x7F | Passthrough | A raster-board register write: word = register address (47:32) \| value (31:0) |

**SGI's stores fit these uses** (2026-11-29). `ge_pgs.h`'s macros send the colour start values to
the leap registers (`PGS_R` = `F13p10S25` into `PG_DRDLEAP`, beside the leap, `PGS_DRDLEAP_W` =
`F13p12` into 24:0; G and B alike), dy/dleap into E1's top bits (`PGS_DYDLEAP_W` = `F14p0S34` into
`PG_E1`, beside `PGS_E1` = `F15p19`, 33:0), an edge's dE/dx into 24:0 and dE/dy into 47:25 of its
slope (`PGS_DE1DX_W` = `F6p19`, `PGS_DE1DY` = `F4p19S25`), the colour steps and the depth and
texture planes as 48-bit words with 12 fraction bits (`F36p12`), and pixel data as `C12p4RGBA` into
`PG_LOADDATA` (`PGS_PIX48`) followed by `PIXEL_FINISH` (`PG_FINISH`). So DRDLeap carrying the
colour, E1's second name and Finish after a download's chunks are SGI's own use (INFERRED: the
header has names and fields but no numbers, and its fields are the ones the model reads at 0x17,
0x0C, 0x0D and 0x48).

Every non-passthrough word is also kept as the register's last value (`rword`,
[raster.asm:375](../gfx/raster.asm#L375)); the primitives read the edges, slopes, scissor and
texture planes from there. Anything else is ignored and, with `g_raster_verbose`, logged once per
register ([raster.asm:3168](../gfx/raster.asm#L3168)). Words past the bus's registers (above 0x7F)
are the emulator's own, for skipped texture copies ([Skipped copies](#skipped-copies)).

### Passthrough register map

A 0x7F word is `fst.d {value, register}` from the GE: the register address is a raster-board
address that the model only knows by use. SGI's `ge_pgs.h` writes one with
`GEF_PGSREGVAL(OFF, V)`: the address is `IB_ADDRESS` (the high word, held), the value
`IB_DATA_PASS`, or converted on the way, `IB_DATA_F2F` (`F13p12`) and `IB_DATA_FIX` (`FX9p1p3`).
raster.asm keeps the registers below in one table sorted by register, `pt_tab`
([raster.asm:2151](../gfx/raster.asm#L2151)): each range's first and last register, the variable
its values go to and what follows the store (a record to make again, the plane mode, a fill), which
`raster_word`'s `.pt_addr` finds by halving. Kept registers:

| Address | Use |
|---|---|
| 0x1004 | How far the GEs scaled a triangle's S, T and R down ([Large texture coordinates](#large-texture-coordinates)) |
| 0x1005 | The bound texture's size W x H and its last mipmap level ([Binding](#binding)) |
| 0x1008 / 0x1009 | Set: s / t clamp to the edge ([Clamping](#clamping)) |
| 0x1011-0x101D | The bound texture's mipmap levels' offsets ([Binding](#binding)) |
| 0x2001 | Bit 0: a shadow texture's test is LEQUAL, IRIS GL's `TX_BILINEAR_LEQUAL` or `TX_BICUBIC_LEQUAL` ([Shadow textures](#shadow-textures)) |
| 0x2100-0x21FF | The texture lookup table: entry e in half e & 1 of 0x2100 + (e >> 1) (A << 8 \| R) and of 0x2180 + (e >> 1) (B << 8 \| G) ([Texture lookup tables](#texture-lookup-tables)) |
| 0x300B | The texture filter ([Binding](#binding)) |
| 0x4100-0x413F | The coverage tables: linesmooth's 64 entries in 0x4120-0x413D, pntsmooth's 16 x 16 in the other 48 words ([Antialiasing](#antialiasing)) |
| 0x3010 | Texture memory place: of the next download (0x600000 \| bank << 20 \| offset; libGL's downloads 0x600000 for even mipmap levels, 0x700000 odd: [Download](#download)), and of the bound texture's level 0 ([Binding](#binding)) |
| 0x4140-0x415F | Glyph pattern rows 0-31 (bottom row first, 32 pixels, bit 31 = left); each write sets the row's bit in `rowmask` (the rows loaded so far) and `rowfresh` (since the last glyph) |
| 0x4160-0x4167 | A multisample layout's alpha-to-mask table: entry e in 0x4160 + (e >> 1) bits 16 (e & 1) + 15 to 16 (e & 1), all ones while it's off ([Multisampling](#multisampling)) |
| 0x4180 / 0x4181 | The four sample masks, mask k in half k & 1 of 0x4180 + (k >> 1), all ones while it's off ([Multisampling](#multisampling)) |
| 0x4182 / 0x4183 | Pattern alignment: (-x) & 31 / (-y) & 31 of the glyph's bottom-left |
| 0x4184 | Bit 10: colour-index drawing (X server 0x40E, textport 0xE); bits 7:2: the texture environment ([The texture environment](#the-texture-environment)) |
| 0x4185-0x4187 | The texture environment's colour, 12 bits each ([The environment colour](#the-environment-colour)) |
| 0x418E | 0 = XY_Point / XY_Line are edge primitives; 3 = so are they, and triangles go through the glyph rows as a polygon pattern ([Polygon pattern](#polygon-pattern)); anything else, the glyph mode (glyphs and X's stipples set 2, X's image text 0xFF; unset counts as 2) = XY_Point is a glyph and XY_Line is stippled by the glyph rows, and a triangle is patterned while rows have been loaded since the last glyph (ge.u's old-style polygons under `setpattern`, [Polygon pattern](#polygon-pattern)) |
| 0x418F | Bit 0: the bound texture has no alpha, its texels' alpha is 1 ([A texture without alpha](#a-texture-without-alpha-0x418f)); under a lookup table's mode 2 the table is used only when it is set ([Texture lookup tables](#texture-lookup-tables)). Bit 1: alpha to one in a multisample layout ([Multisampling](#multisampling)) |
| 0x4190 / 0x4192 | Rectangle x0 / x1 (interleaved; for op 4 only bits 12:0 of x0 are x, the upper bits carry 0x8000's bits 23:12) |
| 0x4191 / 0x4193 | Rectangle y0 / y1 (inclusive) |
| 0x4194 | Write = do it: 0 rectangle fill, 4 block clear, bit 3 (0xC, 0xD, 0xE) a read |
| 0x4196 | 1: a read (0x4194 bit 3) goes back to the CP |
| 0x4197 | The alpha test: func in 14:12, ref in 11:0 ([The alpha test](#the-alpha-test)) |
| 0x7200 | The bound texture's type ([Texturing on](#texturing-on)); bits 5:4 the lookup table's mode ([Texture lookup tables](#texture-lookup-tables)). The diagnostics' texture tests write it with the same kind of values (3, 4, 5, 6, 9, 0xC, 0xE, 0x209, 0x306) and 0x600 or 0x700 where nothing is textured. The "fast clear" above it in the streams `white` and `black` is those streams' title, not its name (2026-11-29, [re-raster-inventory.md](re-raster-inventory.md)) |
| 0x8000 | Plane / mode register: bits 29:24 = the clip ID, bit 0 = its window is obscured ([Clip IDs](#clip-ids-obscured-gl-windows); bits 1:0 = 2: the overlay's clip ID, in `OVERDRAW`, not seen), a non-zero ID standing for a GL RGB window in the raster's rule, as a [pixel buffer](#pixel-buffers) without one does (GUESS; wrong for `mandel`'s images, see [Colour index mode](#colour-index-mode-guess)), bit 14 = colour index in that rule (otherwise; ge.u sets it in every context), bits 20:18 = 3 for a fill, 0 for drawing, in a multisample layout 4 or, if the program reads the stored colour, 6 (CONFIRMED 2027-01-01 from ge.u's code), bits 6:2 = how X's opaque-normal bits are written (INFERRED), bits 23:21 = the pixel's format: 6 for 12-bit colour with a 32-bit depth, 4 with another or none, 0 for RGB 8/8/8 and in the overlay, underlay and popup draw modes, and 1 more with a stencil (CONFIRMED 2026-12-22 from 6.5.22's ge.u, 0xFFE80578; 0 or 1 with an op-4 table and 0x8005's word field on a plane word: the plane state, [Overlay, underlay and popup planes](#overlay-underlay-and-popup-planes)), bits 17:16 = the samples (1, 2 and 3 for 4, 8 and 16) and bit 11 = multisampling is on ([Multisampling](#multisampling)), bit 13 = the depth test, bit 12 = the stencil test ([Stencil](#stencil-and-the-clear-commands)); bits 4:3 clear with 0x8005 = 0 (ideas) |
| 0x8003 | GL's `stencil` word as sent: mask << 24, ref << 16, zpass / pass / fail / func in 3-bit fields |
| 0x8004 | Bits 13:6 = the stencil's write mask, in a GL window cut to its stencil bits ([Stencil](#stencil-and-the-clear-commands)), 5:3 = the depth compare (ZF_NEVER .. ZF_ALWAYS), bit 2 = the depth write |
| 0x8005 | GL's pixel layout (gconfig's u.hi 4F word): bits 5:0 the depth's first word, 11:6 the end of the depth / stencil words from IRIS GL and the depth's first word again from OpenGL, 17:12 the first word a read or a raw write takes (4 in GL's word: bit 14 set) ([Depth](#depth-z)); rewritten at `loadbanks`; bits 11:6 below bits 5:0: a multisample layout ([Multisampling](#multisampling)); in a pixel buffer each has the buffer's number added ([Pixel buffers](#pixel-buffers)) |
| 0x8008 / 0x8009 / 0x800A / 0x800C | The fill colour, a packed pixel (below) |
| 0x8008-0x800F | A fill program's source registers (0x8008 + an entry's bits 2:0); the depth clear's are 0x800C / 0x800D |
| 0x800C / 0x800D | Also glBlendColorEXT's constant: A = 0x800C[31:20], B = 0x800C[19:8], G = 0x800C[7:0]:0x800D[31:28], R = 0x800D[27:16] ([Blending](#blending)) |
| 0x800E / 0x800F | glColorMask's masks, in the same layout ([Blending](#blending)); in the plane state they name the planes ([Overlay, underlay and popup planes](#overlay-underlay-and-popup-planes)); 0x800E also tells X's RGB windows ([Colour index mode](#colour-index-mode-guess)); before a stencil image, 0x800E bits 19:12 are glStencilMask's mask ([Stencil images](#stencil-images)) |
| 0x8040-0x807F | The plane table: 16-bit entries, high half of each word first, bit 15 = another follows; bits 15:12 = kind; the read program of a one-component glReadPixels has a word for its channel, which the models don't carry out ([What a host read gets](#what-a-host-read-gets)); a read's program stands at 0x8040, in a multisample layout at 0x807C, and its bits 3:0 name the bank read ([Pixel buffers](#pixel-buffers)) |
| 0x8044- | The draws' program: the blend function and equation ([Blending](#blending)) and the colour buffers written ([The draws' buffers](#the-draws-buffers)); in a multisample layout at 0x8040 instead, with the buffers at 0x8050 ([The program in a multisample layout](#the-program-in-a-multisample-layout)) |

Other passthrough addresses have no effect (in no range of `pt_tab`: `.pt_addr` returns,
[raster.asm:2301](../gfx/raster.asm#L2301)). The GE also writes about 60 passthroughs at raster
init (Ty's notes: `raster_init_regs`) that the model ignores.

## The frame buffer model

The frame buffer is an `rgba16ui` image ([re-renderer.md](re-renderer.md)) of six bands side by
side, each W x H pixels: 1280 x 1024, or a larger video format's size ([Formats past 1280 x
1024](#formats-past-1280-x-1024)). Together they are the pixel record, organised by the pixel
words the IMP microcode names ([below](#the-plane-table-as-imp-microcode)). Colour buffer 0 (words
4-6) is at x, colour buffer 1 (words 7-9) at x + W, the depth (words 10-11, a signed 32-bit value;
13-14 with an accumulation buffer) at x + 2 W, bits 15:0 in r and 31:16 in g ([Depth](#depth-z)),
with the stencil in b, and the accumulation buffer (words 10-12 when a program asks for one) at
x + 3 W, R, G, B in r, g, b, each a signed 16-bit value ([below](#the-accumulation-buffer)); a
24-bit buffer (six words) keeps its low 12 bits there and its high 12 bits at x + 4 W
([The 24-bit buffer](#the-24-bit-buffer)); and the plane words 0-3 at x + 5 W ([Overlay, underlay
and popup planes](#overlay-underlay-and-popup-planes)):

| Channel | Contents |
|---|---|
| r, g, b | 12-bit colour (0..4095), linear; or, for a colour-index pixel, r = the 12-bit index |
| a bit 0 | 1 = the pixel is a colour index (shown through the DG2 colormap of its window ID's display ID) |
| a bits 15:4 | The alpha planes, 12 bits (word 4's or 7's bits 15:4, [Destination alpha](#destination-alpha)) |
| a (the depth band) | The clip ID (word 1's bits 15:10, [below](#clip-ids-obscured-gl-windows)) |
| r, g, b (the sixth band) | Word 3 (the overlay's banks), word 2 (the underlay, the overlay's and underlay's clip IDs, the underlay enable), word 0 (its bytes exchanged, as the models hold all plane words: the popup planes 15:14, shown over the colour through the XMAPs' PDID; X's opaque-normal bits 13:10; the window ID 7:3, which IMP display-ID entry shows the pixel; the overlay display ID 2:0; bits 9:8, the overlay's flags, made from word 3) |

**Which buffer is shown** is the `BUFFER` bit (0x08) of the IMP's display-ID entry for the
pixel's window ID (KNOWN: `venice.h` V_DG_IE_DID_BUFFER; [re-display.md](re-display.md)).
buttonfly flips exactly that bit for its window's ID 12 between frames.

**Which buffer is written:**
- a fill writes the words its table names: a write of word 0 (every word: the PROM's and X's first
  clears) both buffers, and the plane words as its entries on them write (0 there); words 7-9
  without 4-6 buffer 1; else buffer 0. Words 7-9 are buffer 1's only below the depth's first word
  (0x8005 bits 5:0): ogl's colour-index window (gt5, single-buffered) has 0x8005 = 0x41C7, its depth
  at words 7 and 8, and its clears write words 4-8, so it has no buffer 1 (INFERRED 2026-12-05);
- a GL window's draws write the buffers their program names ([The draws'
  buffers](#the-draws-buffers)); every other draw writes buffer 1 when 0x8000 has a clip ID, or bit
  14 with a table loaded (X's drawing), and 0x807F has bit 0 clear (set when inverted); else buffer
  0 (INFERRED 2026-11-02 from snoop; 0x8040 until 0x807F is written). X moves a double-buffered
  window with two copies of the same rectangle, 0x8040 / 0x807F at ..ee / ..fe for buffer 1 and ..ef
  / ..ff for buffer 0 (2026-11-05). IRIS GL's loadbanks (u.hi A2: 1, 0x10, buffers, draw bank, 0, 0,
  0, read source) sets 0x807F / 0x806C (only ever `ffff7fff` / `ffff7ffe`) from the draw bank and
  0x8040 / 0x8068 from the read source (0 front, 1 back, -1 the Z buffer). The rule was first fitted
  to 0x8040 on buttonfly, which reads where it draws; snoop reads the front, so its zoom stayed in
  buffer 0 while its swaps alternated, and every other frame showed black
  ([re/demos.md](re/demos.md) issue 8). 0x8044's first entries are no guide: buttonfly's textured
  programs there set bit 0 for either bank;
- reads (0x4194 = 0xC) take buffer 1 by the same test on 0x8040, in a multisample layout on 0x807C.
  A host read of the depth (the bank that begins at the depth's words, as IRIS GL's
  `readsource(SRC_ZBUFFER)` has it) gives the GEs the depths in venice JIT ([Depth and stencil
  reads](#depth-and-stencil-reads)); the reference model's CP, which has no frame buffer, gives them
  0. The depth copies into texture memory take the depth (below), and venice HLE's reads the depth
  band ([re-hle.md](re-hle.md#reads-x-iris-gl-and-opengl)).

**The window IDs** are set by X's window-ID fills (u.lo E6 1), op 2 on word 0 with the mask 0x8008 =
0xF8, the value 0x8009 bits 27:23 (X writes 7, 12 and 9 over buttonfly's window, and sets the
entries of those IDs). Its other masks on word 0 are other fields: 0x07 the overlay display ID,
0x03000000 the overlay's flags, 0xC0000000 the popup planes, 0x3C03C000 X's opaque-normal bits
([Overlay, underlay and popup planes](#overlay-underlay-and-popup-planes); reading every such fill
as a window ID tears double-buffered windows after a drag).

Decision (Ty, 2026-10-28): colour precision doesn't matter (low-precision modes may run as RGBA32), so
12-bit colour is a modelling choice. gfxinfo under the emulator reports "small pixel depth, 10-bit
RGB" (Ty's notes); the real bit layout within the words is unknown.

### Tiles, pixel sizes and the RM count

(Which image engine holds which pixel of a tile:
[re-raster-inventory.md](re-raster-inventory.md#the-chips-and-their-connections).)

The model's frame buffer is 1280 x 1024 on one, two or four RM4s (`--rms`:
**The RM count**, below): small pixels in SGI's terms on one (gfxinfo's "small pixel depth",
above), medium on two and large on four; a smaller video format uses part of it (2026-12-07), and
a larger one has a larger frame buffer (2026-12-09, [below](#formats-past-1280-x-1024)).
venice.h's comment on the frame buffer configuration (KNOWN) cuts the frame buffer into tiles of 8
lines by 80 pixels for each RM, at most 32 tiles in each 8 lines, and gives the pixel size by the
RM count and the resolution, each entry the largest resolution ("DG2 max res.") that size holds:

| RMs | Tile | Large pixels (512 tiles) | Medium (1024 tiles) | Small (2048 tiles) |
|---|---|---|---|---|
| 1 | 8 x 80 | 640 x 512 | 1024 x 640 | 1280 x 1024 |
| 2 | 8 x 160 | 1024 x 640 | 1280 x 1024 | 2048 x 1280 |
| 4 | 8 x 320 | 1280 x 1024 | 2048 x 1280 | 2560 x 2048 |

The kernel keeps the configuration in `venice_info`: `rm_count`, `pixel_depth` (small, medium or
large), `tiles_per_line` ("xpmax / (80 * #RMs)"), `baseTileAddr` ("Starting tile number of frame
buffer"), `ilOffset` ("Initial Line Offset (pixel/10 offset within tile)") and `pixel_density`
(10-bit RGBA, 10-bit RGB or 8-bit RGB). With Akeley's 4K, 8K or 16K pixels an Image Engine
([Antialiasing](#antialiasing)), large, medium and small pixels are 1024, 512 and 256 bits
(arithmetic: an Image Engine's 4 Mbit over its pixels).

How the kernel picks the pixel size (CONFIRMED 2026-12-07 from IRIX 6.2's `venice_calcframebuffer`,
0x80177284): `tiles_per_line` = ceil(w / (80 x RMs)), the tiles = `tiles_per_line` x ceil(h / 8)
for the format's active w x h, and the pixels are large up to 512 tiles, medium up to 1024 and
small up to 2048; more tiles fail. The density comes from the format's `pix_density`
([re-display.md](re-display.md#video-formats-vof)). On one RM:

| Format | Tiles | Pixels |
|---|---|---|
| 640x480_60 | 8 x 60 = 480 | large |
| 800x600_60 | 10 x 75 = 750 | medium |
| 1025x768_60 | 13 x 96 = 1,248 | small |
| 1280x1024_60 | 16 x 128 = 2,048 | small |

venice.h's table above divides the pixels by a tile's 640; the code counts whole tiles, so 1024 x
640 is 13 x 80 = 1,040 tiles, small on one RM. The display takes the count's progressive formats
([re-display.md](re-display.md#video-formats-vof)): one RM's, in small pixels
first, then in medium and large, and two and four RMs', at 1280 x 1024 and below
first, then the larger ones ([below](#formats-past-1280-x-1024)).

What in the model is the configuration, each of which another would change. Its values are one
block, `g_recfg` ([gfx/vof.asm](../gfx/vof.asm); the layout `recfg` in [gfx.inc](../gfx/gfx.inc)),
read wherever the code needs them: the frame buffer's width and height (1280 x 1024) and its last
column and row, the bits of a row number that wraps, the interleave's group (10), a fill's block and
a tile's width (80 pixels an RM) and the RM count. It holds one RM4's at 1280 x 1024 until
`recfg_rms` sets another count (2026-12-09: **The RM count**, below) and `vof_set` a larger format
([Formats past 1280 x 1024](#formats-past-1280-x-1024)), both before anything reads it:
- the bus x interleave ([Coordinates](#coordinates)): 5 fragment generators of 2 columns, the
  configuration's group on every count, which `raster_unx` reads (the assembly's one copy: venice
  HLE's X and getest's reads call it; repipe's raster.c keeps its own, `GRP`). The X words' 10
  pixel enables and the texture copies' x[3:0] stand-ins are fields of the bus words and are left
  as they are;
- the IMP entry's address, bits 11:3 ([The plane table as IMP
  microcode](#the-plane-table-as-imp-microcode)): block x (words a pixel) + word (CONFIRMED
  2026-12-07, below), the block a tile's column (INFERRED 2026-12-06), 80 pixels an RM (below),
  its width the configuration's, in `blk_span` (`.fill`'s and the multisample fills'); the
  model's wrap of a fill's blocks past the last column, x = 1279, to x = 0 (a GUESS from SGI's
  `white` and `black`, the same streams on one and two RMs) fits 1280 pixels being 16, 8 or 4
  tiles (OPEN for another width: 1025x768_60's line is 13 tiles on one RM, 1,040 pixels);
- the pixel's words: the model holds a small pixel's 16 (256 bits, gfx.inc's `PX_WORDS`) and puts
  a medium or large pixel's fill programs in that form, an entry of a word past 15 writing nothing
  (below); what those words hold isn't known;
- the scissor's reset (0x4D = 0x7F9000, x 0 to 1279; gfx.inc's `RM1_SC4D` and `RM1_SC45`, made from
  the one-RM screen and checked against those values when it assembles; for a larger format
  `raster_screen` sets it again), and reads past the screen, whose row 1024 is row 0 (GUESS: the
  2048 tiles wrapping; [Open questions](#open-questions-and-codecomment-disagreements)), the row
  masked by the configuration's `rowm`, 1023;
- the tiles a video format takes (`vof_tiles`, the configuration's tile width), which pick its
  pixel size, and so the multisample store's samples a pixel (`mss_set`: none in small pixels, 8
  in medium, 16 in large: 1280x1024_60 has 8 on two RMs and 16 on four, a store of 160 or 320
  MiB, [Multisampling](#multisampling));
- the frame buffer image's bands: 1280 x 1024 (`FB_W` x `FB_H`, [gfx/layout.py](../gfx/layout.py)),
  or a larger format's size ([Formats past 1280 x 1024](#formats-past-1280-x-1024)). A smaller
  format's screen is the bands' lowest rows and leftmost columns
  ([re-display.md](re-display.md#video-formats-vof)).

**The RM count** (2026-12-09). `--rms 2` or `--rms 4` (B2R, gfxview and repipe's rerast;
getest's `GETEST_RMS`) sets the configuration's count, which `recfg_rms`
([gfx/vof.asm](../gfx/vof.asm)) takes before anything reads it; one RM4 without it. What follows
from the count:
- the XMAPs' `V_DG_RM_PRESENT_L`: XMAP1 0xE, 0xC or 0 and XMAP2 0xE
  ([re-mpg.md](re-mpg.md#vc-bus-and-the-dg2)), which IRIX 6.2's kernel decodes as one, two or four
  boards (CONFIRMED from its code, `sub_80171550`); the kernel then picks the pixel size by its rule
  (above), sends the count to the CP and the GEs (p.hi 01 and 02) and the pixel size and
  `tiles_per_line` in the textport's setup, and X's xinit carries them (**How the pixel size
  reaches the raster**, below);
- a tile's width and a fill's block, 80 pixels an RM: ge.u's clear (`sub_FFE85BC8`) cuts its
  rectangle at multiples of RMs x 0x50 pixels and steps its block fills' x by RMs x 8 leaps
  (`sub_FFE86420`; IRIX 6.2's ge.u, CONFIRMED from its code), and SGI's `linesmooth` clears its
  640 columns with blocks 0-7 on one RM and 0-3 on two (INFERRED);
- the multisample store's samples (above).

What doesn't: the bus x, its interleave the GEF's conversion (`FX9p1p3`) on every count (SGI's
one- and two-RM streams carry the same XY words, scissors and fill x: INFERRED), and the words a
pixel the models hold (16, a fill program read by 0x8001 as below). What ge.u sends on two and
four RMs (2026-12-09: shad62's trace with its count's words rewritten by
[tools/re/rmcount.py](../tools/re/rmcount.py), replayed through venice JIT's GEs): 0x8001 = 0x20
and 0x418B = 8 in every write on two RMs, 0x40 and 4 on four (0 and 16 on one), and the fill
programs (0x8040-0x807F) for those pixel sizes.

Checked offline (2026-12-09, gfxview under the validation layer): SGI's 106 two-RM and 95 four-RM
streams through rerast at their count and at one RM, the same frame buffers; through both models
at their count, the same but on the four-RM `shift` and `ta120`, which draw textured with no
texture downloaded ([re-raster-inventory.md](re-raster-inventory.md#the-streams)); shad62 and the
640x480_60 runs vl4 (ideas_ogl's 16 samples), vl5, vl7 and vl12 rewritten for two and four RMs
and replayed at that count through venice JIT and venice HLE, their frames at 3 to 8 cuts each
the same as one RM's, plane by plane (the two-RM shad62 drawn by one RM's raster instead, its
blocks 80 pixels wide, differed at its last cut in up to 761,856 pixels a plane). regress.py's
rows "rms models" and "rms replays" keep SGI's `2rm/mstri`, `2rm/linesmooth` and
`4rm/linesmooth` and shad62's replays. OPEN: SGI's gold frames for two and four RMs
([re-tests.md](re-tests.md)) and the texture copies' word of x / RMs (u.hi 83,
[re-cp.md](re-cp.md#frame-buffer-to-texture-memory-uhi-60--83): the models make the pixels from
the raster's read registers, and the rewritten shad62 copied the same texels).

Run live on two and four RMs (2026-12-09, Ty: "Rebuild and start the live run with 2 RMs", then
"Yes, run 4 RMs": the Crimson under IRIX 6.2, venice HLE at 1280 x 1024; rm2 and rm4 in
[re-hle.md](re-hle.md#results-live)). Both boot, log in, run their GL programs and shut down
cleanly, and gfxinit prints no complaint. The kernel and X send the words rmcount.py writes
(CONFIRMED by the runs' traces):

| | Two RMs | Four RMs |
|---|---|---|
| `gfxinfo -v` | "2 RM4 boards", "Medium pixel depth" | "4 RM4 boards", "Large pixel depth" |
| p.hi 01, CP_INIT | {0, 1}, {7, 1} | {0, 3}, {7, 3} |
| p.hi 02, GE_INIT | {1, 2, 0}, {8, 2, 0x21} | {1, 4, 0}, {8, 4, 0x21} |
| p.hi 06, the textport's setup | {0, 1280, 1024, 1, 8, 0} | {0, 1280, 1024, 2, 4, 0} |
| u.hi C0, X's xinit | {1280, 1024, 0x20, 8, 0} | {1280, 1024, 0x40, 4, 0} |
| 0x8001 and 0x418B, all 19 writes of each (the trace through venice JIT's GEs) | 0x20 and 8 | 0x40 and 4 |
| glxinfo's multisample visuals (one RM at this size: none) | 27 with 4 samples, 10 with 8 | 28 with 4, 30 with 8, 8 with 16 |
| atlantis's samples, ideas_ogl's | 8, 8 | 8, 16 |

Four RMs' visuals are those of one RM in large pixels, line for line (vl12's, at 640x480_60:
INFERRED, IRIX picks them by the pixel size). Two RMs' with eight samples are in 12-bit RGBA
without depth, or in RGB 8/8/8 without depth or with 24 bits of it and a stencil bit. The two
runs' shots are the same pixel for pixel but for atlantis's and ideas_ogl's. On four RMs gfxinfo
also said "8-bit RGB pixels", where one and two have 10-bit RGBA: the emulator's DG2 EEPROM held
the GE8 image's backup VOF, whose `pix_density` has zeros for four. It holds
1280x1024_60 as IRIX's installer writes it, 1 1 1 for four
([re-display.md](re-display.md#video-formats-vof)).

What IRIX 6.2's ge.u sends at 1025x768_60 (CONFIRMED 2026-12-07 from live run vl1's trace,
replayed to its end through venice JIT's GEs, 26,325,112 Triangle Bus words): its own full-screen
scissor, 0x4D x 0 to 1024 and 0x45 y 0 to 767, and no 1279 or 1023 (the model's 0x7F9000 and 0x3FF
are what it reads before a stream sets them; the GE PROM's textport code sets x 0 to 1278 and y 0
to 1022, as at 1280 x 1024); every block fill (op 4, 141 of them) starting on an 80-pixel boundary
and ending by x 1024, a full-screen clear being twelve one-block fills over x 0 to 959 and a
rectangle over x 960 to 1024; no read outside rows 0 to 767, and 16 reads into texture memory over
x 0 to 1029 (the screen's 1025 rounded up to the interleave's 10 pixels: columns 1025 to 1029 are
off the screen, in its last tile). So IRIX doesn't reach the fill wrap, the scissor's defaults or
the reads' row wrap at this format, and the model keeps them as they are; what the hardware does
past a 13-tile line stays OPEN.

**How the pixel size reaches the raster** (CONFIRMED 2026-12-07 from IRIX 6.2's ge.u,
`build/ip17/ida62/ge62.lst`, its kernel and live run vl1's trace). Four passthroughs carry it:
0x8001 = `pixel_depth` << 5 (0, 0x20 or 0x40), 0x418C = 0, 1 or 3 by `pixel_depth` (ge.u's table
at 0xFFF16F30), 0x418B = `tiles_per_line`, and 0x418D a fifth word, 0 in every stream seen. Their
senders:
- the textport image: its p.hi 02 (`cp_init_ge`) writes all four and its setup, GE_TPORT_INIT
  (p.hi 06) in mode 0, the first three (from the traces' writers;
  [re-ge.md](re-ge.md#the-textports-ge-code)), the setup from the PROM's or the kernel's
  words: the kernel's `sub_801717CC` sends {mode, xres, yres, `pixel_depth`, `tiles_per_line`,
  console}, the two from the globals 0x801DBCA0 and 0x801DBCA4, which `venice_calcframebuffer`
  sets;
- X's u.hi C0 (`cp_x_xinit`; GE_X_XINIT, 0x308, ge.u's `sub_FFEF7A50`): {width, height, words a
  pixel, `tiles_per_line`, the fifth word} (the last venice_info's `baseTileAddr` by
  [re/hle-x.md](re/hle-x.md#uhi-c0-5-words-screen-init)). ge.u keeps the words a pixel at
  0xFFFA0258 and the tiles at 0xFFFA2968, and sends 0x418C and 0x8001 by the words (0x40: 3 and
  0x40; 0x20: 1 and 0x20; anything else: 0 and 0), then 0x418B and 0x418D. vl1 sent
  {1025, 768, 16, 13, 0} at 1025x768_60, gt6 {1280, 1024, 16, 16, 0} at 1280 x 1024;
- GE_DIAG_REINIT (0x4F8, `sub_FFF02DF0`) from its words, and ge.u's start (`sub_FFF01FF0`) with
  1280 x 1024, `pixel_depth` = RMs >> 1 and `tiles_per_line` = 16 / RMs, both through
  `sub_FFF02A68`.

ge.u has a rule of its own as well (`sub_FFEA1348`, which no code in the listing calls): from
1280 x 1024 and GE_INIT_GE's RM count (its word at 0x208C, kept at 0xFFFA033C), k = RMs x 512 /
(ceil(1280 / 320) x 128) = RMs, and the words a pixel 64 for k >= 4, 32 for k >= 2, else 16. In
vl1, 0x418B is 16 in eight writes at the start, one a GE (the textport image's p.hi 02: INFERRED
from the map above), then 13 at the textport's setup and at X's xinit; 0x8001 and 0x418C are 0
throughout, and nothing writes the four again before the shutdown. In vl2 (640x480_60, large
pixels, 2026-12-07) the GEs' start writes 0x8001 = 0, 0x418B = 16, 0x418C = 0 and 0x418D = 0, the
textport's setup 0x8001 = 0x40, 0x418B = 8 and 0x418C = 3, and X's xinit, {640, 480, 64, 8, 0},
0x418C = 3, 0x8001 = 0x40, 0x418B = 8 and 0x418D = 0, as the rules above say.

**A fill program's addresses** (CONFIRMED 2026-12-07 from ge.u). ge.u's builder (`sub_FFE86620`)
makes the entry of a block's word as the word's template ORed with (block x 0xFFFA0258) << 3, so an
entry's bits 11:3 are block x (words a pixel) + word: with small pixels bits 11:7 the block and 6:3
the word, with medium bits 11:8 and 7:3, with large bits 11:9 and 8:3. SGI's streams read so as
whole blocks: `1rm/mstri` (0x8001 = 0x40, 640 x 480) as 8 blocks of 64 words, its clear writing
words 1 and 4-6 and its samples' fill words 31-34, 36-39, 41-44 and 46-49; `2rm/mstri` (0x20, 1280 x
1024) as 8 of 32, words 1, 4-6, 19-22 and 24-27; `2rm/linesmooth` (0x20, 640 x 512) as 4 of 32,
word 1. Read as small pixels (bits 11:7 the block), `1rm/mstri`'s entries would name blocks up to 31
and words 0-15 of each, colour buffer 1's among them. Every stream whose 0x8001 is 0 reads as
before; IRIX's own fill programs (vl1's) are one block each, block 0, the tile from x0. With large
pixels (vl2) X's screen clear is five programs: words 0-7 of blocks 0-7 in one of 64 entries, then
words 8-63 of two blocks in each of four of 112 entries, so every word of every block; its colour
programs name words 4-6, as vl1's do, and its plane programs word 0 of blocks 0-7, where vl1's name
block 0's. The models read a fill's entries by 0x8001 (raster.c `imp_word` and `imp_block`,
raster.asm `imp_wm` and `imp_bsh`) and hold words 0-15 and, past them, a single-sample GL layout's
accumulation, depth and stencil, to the stencil's word d + 2 (`imp_size`; GL's layouts with large
pixels, below); an entry of any other word past 15 becomes one that writes nothing (op 1): X's
clears of every word. A multisample layout's fills are read whole before that
([Multisampling](#multisampling)). What a medium or large pixel's other words hold is known only
from GL's layouts (below; `mstri`'s fills write four of each five from word 31 with large pixels and
from 19 with medium); the in-place copies' programs with those sizes aren't known (their bits 11:7
aren't blocks). vl2's trace through venice JIT draws X's screens at large pixels as venice HLE does
(the login and the desktop, [re-hle.md](re-hle.md#results-live)); its GL windows were recorded under
venice HLE and are no reference ([re-hle.md](re-hle.md#checks)), so vl3 recorded one with `--jit`.

**GL's layouts with large pixels** (CONFIRMED 2026-12-07 from live run vl3: the Crimson under
venice JIT at 640x480_60, IRIX 6.2, its trace through venice JIT's GEs, against gt6's at 1280 x
1024; the replay equal to the live shots but for the cursor). GL's layout, 0x8005 ([Which
words](#depth-z)), puts the depth past word 15 where a visual has more words than a small pixel
holds:

| Program, visual | 0x8005 | its clears' words, large pixels | at 1280 x 1024 (gt6) |
|---|---|---|---|
| ogl: OpenGL visual 0x58 (12-bit RGBA, 2 aux buffers, 32-bit Z, 8-bit stencil, accumulation; renderer `REC/L/1/2`) | 0x4410 | colour 4-6, depth 16-17 (d = 16), stencil 18 (masked), accumulation 13-15 | visual 0x5C (`REC/S/1/2`), 0x434D: 4-6, 13-14 (d = 13), 15, 10-12 |
| buttonfly (IRIS GL) | 0x434A (single-sample: two 12-bit buffers, 32-bit Z) | 7-9, its one clear in vl4 and vl5 (d = 10) | not run there |
| atlantis (IRIS GL) | 0x42A2 | 1 with 4-6 or with 7-9, and 34-49 (d = 34) | not run there |
| ideas_ogl | 0x4220 | 1 with 4-5 or with 6-7, and 32-55 and 63 (d = 32) | not run there |
| igl (IRIS GL) | 0x440D | 4-6, 13-14 (d = 13), 15 | the same |

Before the depth come the colour buffers and, by GL's computation, any multisample words; with
large pixels IRIX 6.2 offers multisample visuals (findvis in vl3 and vl4: 12-bit RGBA with 4 or 8
samples from 0x62 on, RGB 8/8/8 with 4, 8 or 16 at 0x8E-0xA5), so atlantis's and ideas_ogl's
depths at words 34 and 32 follow sample words (INFERRED). The read program is the same at both
sizes (one entry, word 1). IRIX 5.3's `libgl.so` computes the layout so ([Which
words](#depth-z)): d is the colour buffers' end plus the accumulation buffer's words, and bits
11:6 are d + 2 or d + 3 with a depth or stencil, d without, never below d; atlantis's and
ideas_ogl's (IRIX 6.2) are 10 and 8, their colour buffers' end, below d. The models take bits 11:6
below bits 5:0 for a multisample layout (raster.c `layout_ms`; INFERRED then from these two
layouts, CONFIRMED 2026-12-22 from ge.u's code: [Multisampling](#multisampling)).

**The words past 15 in the models** (after vl3). A single-sample layout's accumulation buffer (a
clear's words from 10 to d - 1), depth (d and d + 1) and stencil (d + 2) are held wherever they
fall: `imp_size` keeps a fill's entries up to word d + 2, the fill's readers take the word by
0x8001, a raw depth or accumulation write's word field is bits 17:12, and a 24-bit accumulation
buffer's clear may start at d - 6 ([The 24-bit buffer](#the-24-bit-buffer)). A multisample layout's
words past 15 are its samples' ([Multisampling](#multisampling)). Checked on vl3's trace cut at its
shot 4 (ogl's window at 640x480_60, every test drawn): the two models are the same in every plane,
and live under venice JIT the window equals its replay (regress's "imp GL layout",
[re-tests.md](re-tests.md)). igl's layout is the same at both sizes, all in words 0-15. OPEN: the
aux buffers (ogl's 0x4410 has two, words 7-12 by GL's arithmetic, INFERRED; a clear of words 10-12
would be taken for the accumulation buffer's), and 8-bit colour layouts' accumulation buffer. On 640
x 480 the tests' windows overlap: igl's colour-index window, asked for at x 520, is at x 128 over
its RGB window (from the frames), so its cells and its unpainted area (the RGB window's pixels
through its 64-entry colour map, black with coloured streaks) cover the RGB window's; frame by frame
(every 100 KB of trace through the tests, every 14 MB through the demos) no GL drawing fell outside
the windows.

SGI's Triangle Bus streams for 1, 2 and 4 RMs ([re-raster-inventory.md](re-raster-inventory.md))
differ in every stream the RM counts share, all in length (measured 2026-11-05): the 4-RM
`scissor.gef` sets 0x4D = 0x807008 and 0x45 = 0x4407 where the 1-RM one sets 0x7F9000 and 0x3FF,
which the 1-RM decode reads as x 8 to 1287 and y 8 to 1031 (GUESS: an offset such as `baseTileAddr`
or `ilOffset`). Multisampling needs medium or large pixels ([Antialiasing](#antialiasing)), so on
one RM a format of 1024 x 640 or less: SGI's multisample diagnostic, `mstri`, loads
`dg2/vof/640x480_60.u` first (INFERRED from its name and that load). The video formats are in
[re-display.md](re-display.md#video-formats-vof).

### Formats past 1280 x 1024

The display takes the RM count's larger formats as well: of IRIX 6.2's, `1600x1200_50`,
`1600x1200_60` and `1920x1080_60`, in small pixels on two RMs and, with 8 samples a pixel, in medium
on four ([re-display.md](re-display.md#video-formats-vof)). It takes any size that the RMs have room
for ([window.md](window.md#which-sizes-there-are)). Both graphics modes and the reference model draw
in them. IRIX's desktop has run in such sizes on all four machines, on the graphics card on the
R10000 Onyx alone, and SGI's `ideas` with it ([window.md](window.md#checked)); other programs' 3D
drawing there is checked offline only.

**The size.** `vof_set`'s `recfg_fb` ([gfx/vof.asm](../gfx/vof.asm)) sets the frame buffer's width
and height in `g_recfg` before anything reads them: 1280 x 1024 where the format fits it, else in
each direction the larger of that and the format's, in steps of 320 x 256 pixels (`FB_STEPW`,
`FB_STEPH`): 1600 x 1280 for `1600x1200_60`, 1920 x 1280 for `1920x1080_60`, whose rows past the
format's aren't shown. A step holds many sizes, and between two of them the pipelines, which are
compiled for the frame buffer's size, stay ([re-renderer.md](re-renderer.md#specialized-pipelines)).
The most is 2560 x 2048 (`FB_XW` x `FB_XH`): what the scissor's words hold (x 0 to 2559 in 0x4D's 12
bits, interleaved; rows 0 to 2047 in 0x45's 11) and the largest configuration of venice.h's table,
four RMs in small pixels.

**While the machine runs** IRIX can load another format: `disp_format`
([re-renderer.md](re-renderer.md#interfaces)) then sets the size anew by the same rule, with the
pipe's words all drawn, and the frame buffer starts black.

What follows it:
- the frame buffer image's bands and the copy buffer, with the dumps, reads and captures of them
  ([re-renderer.md](re-renderer.md#captures)), and the image shown;
- the scissor as it starts (`raster_screen`), the clips to the screen, a fill's blocks' wrap at
  the last column, the rows a zoomed image's pixel can fill;
- the shaders, which have the size as specialization constants
  ([re-renderer.md](re-renderer.md#specialized-pipelines));
- `rerast` with `--vof FORMAT.u`, its image too.

What is a GUESS, each for a screen of more than 1024 rows:
- a host read's row off the screen is taken mod 2048 (`recfg.rowm`), where a 1024-row screen's is
  mod 1024 ([The readback path](#the-readback-path)), so it gives 0 from the screen's top row up
  to row 2047;
- an `XY_X` word's row is its low 11 bits, not 10 ([XY_X](#xy_x-masked-spans-irix-62s-text)).

Checked offline (2026-12-09, gfxview under the validation layer, its logs empty):
- **At 1280 x 1024 nothing moved:** against the build before, getest's 110 replays and gfxview's
  frame buffers at 59 cuts of eight traces, through both pipes, the same byte for byte.
- **The models agree:** promG's stream, and SGI's streams moved into the part of the screen that
  1280 x 1024 doesn't have ([tools/re/rastmove.py](../tools/re/rastmove.py)), the 106 two-RM ones
  at 1600x1200_60 on two RMs (by 960, 672 pixels), the 95 four-RM ones at 1920x1080_60 on four (by
  1280, 544) and the 105 one-RM ones on one RM at 640 x 1920, SGI's `4@640x480_60` for the VS2 (by
  0, 1024): the same through both models, in every plane, but the four-RM `shift` and `ta120`,
  which differ at 1280 x 1024 too (above). Each moved picture is the unmoved one's
  (`img_x_prm_rm1`'s, its spans left of the screen at 1280 x 1024:
  [Coordinates](#coordinates)).
- **X's sessions wm1, xt5 and click6**, moved by 320, 160 at 1600x1200_60 on two RMs: the models
  the same, with the screens, the cursor and every read's pixels.
- **Replays:** shadow62 and bt2, recorded at 1280 x 1024, rewritten for 1600x1200_60 on two RMs
  with their GL windows in the new part ([tools/re/rmcount.py](../tools/re/rmcount.py)): through
  venice JIT what the programs draw there is the 1280 x 1024 picture, pixel for pixel, and through
  venice HLE no pixel is more than 6/4095 off.

regress.py's rows "vof large" and "vof large replays" keep a part of these
([re-tests.md](re-tests.md#checking)).

What IRIX 6.2's ge.u sends at these sizes (shadow62 rewritten for 1600x1200_60 on two RMs and
1920x1080_60 on four, through venice JIT's GEs): 0x8001 and 0x418B first the RM count's at 1280 x
1024 (its start: 0x20 and 8, 0x40 and 4; eight writes, one a GE: INFERRED), then the format's, 0
and 10 on two RMs and 0x20 and 6 on four; every block fill starts on a tile's column and none
runs past the last one; no read leaves the screen. So the wraps don't come up. What X and GL's
programs do on such a screen, and how the hardware wraps there, is OPEN.

### Clip IDs: obscured GL windows

**KNOWN** (the kernel's `VenValidateClip`, ge.u's p.hi 1D `sub_FFE8E5F0`, the routine of
`GE_VALIDATECLIP` in 5.3's ge.u (INFERRED name), and `sub_FFE81460`). For a
window the kernel sends p.hi 1D: RRM_ValidateClip's `wid` word; `xorg << 16 | yorg`; `xsize << 16 |
ysize`; `obscured << 16 | numpieces`, with numpieces 0xF when obscured with no list; then 14 pieces,
`x << 16 | y`, `xsize << 16 | ysize`. Real values of the `wid` word: 0xC0001 and 0xD0002 (high half the
window ID, as X writes it to word 0). ge.u:

- never reads the high half; the low half goes to 0x8000 bits 29:24;
- sets 0x8000 bits 1:0 = 0 not obscured, 1 obscured, 2 obscured in the draw mode `OVERDRAW` (its
  state 0x6B60 = 0x40; not seen), which INFERRED tests the overlay's clip ID;
- replays clears and its other listed commands once per piece under a scissor (`sub_FFE84BC8`).
  With obscured and no pieces it draws nothing (`sub_FFE843A0`).

Triangles and images aren't replayed: their scissor stays the whole window.

A pixel buffer's p.hi 1D has word 3's top byte set and no window ID ([Pixel
buffers](#pixel-buffers)).

**INFERRED: they are clipped per pixel.** X writes the visible region of each GL window with the same
number, in word 1 bits 15:10 (masked fills with a first entry of op 2 on word 1, 0x8008 = 0xFC, the
value in 0x8009 bits 27:22; 0 to take it back), and a draw with 0x8000 bit 0 set touches only pixels
holding 0x8000's number. Replaying those fills gives exactly the kernel's pieces in the traces that
have them: td_ty's System Manager logo (one piece, 6,556 pixels) and td_live's buttonfly under an
xterm (three pieces, 371,512 pixels), none different. That is the evidence; the hardware test itself
is not documented. That a failed test also spares the depth and stencil is a GUESS.

The name is ours; RRM's own `clipid` isn't sent. It may be the pipe context (`venice.h`
`VENICE_PCX_CNT`), but the field has 6 bits, which fits word 1's mask and not 16 contexts.

raster.c `clip_fail`; raster.asm `clipchk`, every entry's [18] bit 10; raster.comp `draw`. Reads aren't
tested.

### Pixel buffers

GLX_SGIX_pbuffer on IRIX 6.5.22. CONFIRMED 2027-01-01, where it doesn't say otherwise, from the code
of the X server's `glx.so`, `Xsgi` and `res.so`, of the kernel and of ge.u, and from recordings of
SGI's demo Brush, which paints in one, and of `pbuf` ([re-tests.md](re-tests.md)).

- **Where one lies.** It is pixels that no window shows: of the words every pixel of the screen has,
  some that no visual takes, in the screen's top left corner (x and y 0, its own width and height).
  X gives it a number n, and its first colour word is 4 + n. The server's allocator
  (`glxMiAllocPbuffer`) looks from the top down for as many free numbers in a row as the buffer
  needs words, from the pixel's words less 4 (59 for a pixel of 64) down to 6. Brush's, three words
  on a machine with 64 a pixel, is 0x38: words 60-62. With 16 words a pixel such a buffer's number
  is 9 or 6, over the depth or accumulation words of the windows in that corner.
- **Its words** are a window's in a window's order: 3 a colour buffer, 6 for two aux buffers, 3 or 6
  for an accumulation buffer, 3 for the depth and stencil. X offers colour indexes of 8 and 12 bits
  and RGBA of 12, one or two buffers, stereo, a 32-bit depth, a stencil of 8 and accumulation
  buffers of 12 and 24 bits, these always with two aux buffers, and never samples (`glxinfo
  -fbcinfo` on four RM5s).
- **What the GEs are told.** p.hi 1D's word 3 has n in its top byte, and its word 0 no window ID:
  0x8000 then has no clip ID, but bit 14. p.hi 37 gives the corner and the number of the drawable
  that is read. ge.u's GE_VALIDATECLIP (6.5.22's `sub_FFE8B3E0`) adds n, less the number before, to
  each of 0x8005's five fields: Brush's buffer has 63, 63 and 60 from bit 0 on (0x3CFFF) where a
  window of the same kind has 7, 7 and 4 (0x41C7).
- **A read's place** (`sub_FFE7EB48`): q = (the first word read - W) / w, W being 0x8005's bits
  17:12 and w a colour buffer's words. Where q is whole and from 0 to 7, bits 3:0 of the read's
  program (0x8040, in a multisample layout 0x807C), inverted, are q, and bits 11:6 of 0x8005 stay
  the layout's. Otherwise they are 8, and bits 11:6 name the word: 0x4F07 (7, 60, 4) while Brush's
  window copies out of its buffer.
- **A read's corner** is that of p.hi 37's drawable (`sub_FFE8B1F8`), but a copy into texture memory
  (u.hi 60, `sub_FFECD7C0`) takes it only with a bank of 0 to 7, and else 0, 0, the screen's lower
  left corner. So a texture copied out of a pixel buffer while another drawable is drawn into comes
  from the wrong place, and is black as a rule: SGI's own fault, which both venice modes keep. With
  the buffer current for drawing and for reading, q is 0 and the copy right. (INFERRED: the banks
  past 7 were meant for video as a source.)
- **The swap.** glXSwapBuffers turns a pixel buffer's bank over, as a window's, while it is current
  for drawing. One that is only read isn't swapped: the GEs are sent nothing.
- **What X refuses** (BadAlloc, `glxMakeCurrentHelper`): a window and a pixel buffer current
  together whose words overlap, a window's being those up to its layout's end and a pixel buffer's n
  to n + its words - 1.

**The models** give each pixel buffer a picture of its own, with all the frame buffer's bands, and a
window's layout, so that everything else here holds for it as for a window. `pb_layout` (raster.c,
raster.asm) looks at each write of 0x8005. Bits 17:12 of 10 or more, before the depth's first word
and written with other bits 11:0 than were there, are a pixel buffer's; a window that names its
depth or its accumulation buffer there, to draw it raw, leaves bits 11:0 as they were. The number
comes off the fields that have it, a `DRAW_TO` record says where the draws after it go
([re-renderer.md](re-renderer.md#pixel-buffers)), and `rd_place` says where a read comes from: the
last buffer that begins at its word or before it. As a pixel buffer has no clip ID, which is how the
raster tells a GL RGB window ([Colour index mode](#colour-index-mode-guess)), it counts as one
(`gl_win`); one of indexes has 0x4184's bit 10, as such a window has. venice HLE takes the number
from p.hi 1D and 37 (`hlegl.asm` `gl_own`, `gl_read`).

**Checked** (2027-01-01, offline): Brush's strokes, and `pbuf` in every kind X offers without
stereo: scenes with depth, stencil, blending and lighting in both buffers, swaps, copies into the
window and back, texture copies, and accumulation buffers of both sizes. The program draws venice
JIT's stream as raster.c does, byte for byte, and no tile of the two modes differs visibly. Probe
pb1 keeps the copies, those in place too ([re-tests.md](re-tests.md#injected-probes)).

**OPEN:** with 16 words a pixel, a pixel buffer of number 6 right after an OpenGL window with an
accumulation buffer (13, 13, 4, then 13, 13, 10) looks like that buffer drawn raw, and venice JIT
draws over the screen; a pixel buffer's aux buffers, and its right ones in stereo, aren't kept
([Open questions](#open-questions-and-codecomment-disagreements)); captures don't hold pixel
buffers; who sends the fill that empties Brush's buffer at the start; IRIS GL's hidden buffers
(`ildraw`, u.hi 40: [ideas.md](ideas.md#drawing)).

### Writing a pixel

`raster.comp`'s `put` ([raster.comp](../gfx/shaders/raster.comp)) uses the entry's `a`:

| Entry a | Effect |
|---|---|
| 0 | RGB colour into the entry's buffer(s); the CI bit cleared, the plane words kept |
| 1 | Colour index (r = index); the CI bit set, the plane words kept |
| 2 \| k << 4 | A plane draw: r's low bits into the planes k names (0 the popup planes, 1 the overlay's bank 0, 2 its bank 1, 3 the underlay), under the mask in bits 15:8 with bit 6; colour kept ([Overlay, underlay and popup planes](#overlay-underlay-and-popup-planes)) |

The entry's `buf` ([19]: 0, 1, 2 = both; 3 = none, a triangle with no colour buffer) names the
colour buffer. `wid` ([18]): bit 10 draws only where the clip ID is bits 29:24. A Fill's plane-word
writes are its [8] bit 6 and [20..23] ([gfx.inc](../gfx/gfx.inc)).

### Colour index mode (GUESS)

`cimode` ([raster.asm](../gfx/raster.asm) `.cimode`) is on while passthrough 0x4184 has bit 10, or
0x8000 has bit 14 with no clip ID (bits 29:24 zero), outside a [pixel buffer](#pixel-buffers), and
the colour mask 0x800E isn't an X RGB visual's, bits 9:8 set and 31:20 clear (raster.c `ci_mode`;
below). Fitted on three cases (raster.c header): everything the X server draws has 0x8000 = 0xE0407C
/ 0xEC407C, the textport 0xE00000 / 0xEC0000, GL's double-buffered RGB window 0x1C0407C / 0x1CC407C.
While on, whatever is drawn writes the low 12 bits of its red as an index (entry a = `ci_a`), and
the pixel's display ID's length says how many of them count at scan-out
([re-display.md](re-display.md)). ge.u's image writes clear 0x4184 bit 10 but not 0x8000 bit 14.

**ge.u doesn't mean an index by bit 14** (CONFIRMED 2027-01-01 from 5.3's, 6.2's and 6.5.22's): each
context's first 0x8000 has it set (0x407D OpenGL's, 0x407C IRIS GL's, 0xE0407C X's) and no routine
ever changes it. Its own sign of an index is 0x4184 bit 10. Where that bit is clear, the rule so
goes by the clip ID and 0x800E alone.

**12 bits, from `mandel` (2026-11-06).** It sends 16-bit `writepixels` (FIFO 17F) of 0x0280 and up,
and loads its 250 colours at colormap 0x2280 (E7 0x2000, E8 0x2280): display ID base 0x2000 + index
0x280, so its DID's length 0xC does mean 12 bits (INFERRED; the colours and pixels agree). Not
checked: indexes wider than 12 bits, which no program here has sent.

**This rule isn't what the display goes by (2026-11-06, also from `mandel`).** Its rows have 0x4184 =
0xE and 0x8000 = 0x2C0407C, clip ID 2, so `cimode` is off and each is stored as R = G = B = the
index, grey through the gamma table (0x282 and 0x37A come out near the 117 and 138 seen). Scan-out
honours the IMP's `CIMODE` ([re-display.md](re-display.md)), and red is the index either way. The
write mask fits: R only, 0x800E = 0, 0x800F = 0x0FFF0000. So X's and GL's windows may not need
`cimode` to tell an index at all; what it still decides is how a draw's colour is stored (GUESS, not
tried without it).

The rule tests the clip ID (bits 29:24) rather than bit 24 alone, and excludes one case more: X's
own RGB windows (window mode 0x81) have no clip ID, so they are told by their colour mask. INFERRED
2026-11-06 from System Manager's logo, whose save-under X wrote back as true pixels (u.hi 8B, 32
bits) and which came out through the colormap, black and yellow; then 0x800E = 0xFFFFF (every bit
of B and G) was the test. It is re.so's pmask0 for the RGB visuals, which has
0xF00 (0x81, 0x20401) or 0xC03C0 (0x40101) whatever the planemask and nothing above bit 19
([re/hle-x.md](re/hle-x.md#ulo-c0-27-words-load-a-gc-slot)): a planemask without every plane gave
0x800E = 0xFF0F for 0x0F0F0F, read as colour index. X's colour-index visuals have 0x800E = 0, GL's
all-on 0xFFFFFFFF; CopyWindow's 0x201 has the planemask itself (~0: colour index, as before).

**A textured index is R after the texture environment** (INFERRED 2026-12-09), as a colour's R is.
Of SGI's 105 one-RM Triangle Bus streams, 39 have textured draws that the rule calls indexes but
that are almost certainly RGB (next paragraph), so their R goes through the environment. No real
program's stream here textures an index.

**The rule misjudges SGI's streams** (INFERRED 2026-12-09). In 62 of the 105 one-RM streams
([re-raster-inventory.md](re-raster-inventory.md#the-streams)) it calls primitives indexes for
0x8000's bit 14 alone (0xC0407D in most), with 0x4184 bit 10 clear and 0x800E = 0xFFFFFFFF, the
mask GL's RGB windows have. The streams that do draw indexes (`imp0`, `imp1`, `imp_test0`,
`imp_test1`) set 0x4184 to 0x40E, as X does, and 0x800E to 0, only R written; and in 19 raster
streams of real programs every triangle, line and point the rule takes has bit 10, except X's in
xt5 (0x4184 = 0xE), which have 0x800E = 0. So where bit 10 is clear, a mask that writes G, B or A
seems to mean RGB; the models don't test it. Meanwhile those streams' pixels are indexes in both:
R's low 12 bits where a colour's R clamps, the alpha planes kept, the colormap at scan-out.

### Overlay, underlay and popup planes

The places of the fields CONFIRMED 2027-01-01 from ge.u's handler of u.lo E6, which holds each as a
16-bit mask and a 16-bit value (5.3's `sub_FFF01900` and `sub_FFE87DB8`), and from X's compositor;
the rest INFERRED 2026-12-06 by injection: X's boxes, copies and text in each of its popup, overlay
and underlay visuals and every u.lo E6 mode into wm1 (IRIX 5.3's ge.u under the 4D/480's X server),
and IRIS GL's `PUPDRAW`, `OVERDRAW` and `UNDERDRAW` draws, clears, `logicop` and `rectcopy` into
gt5's igl overlay cell (IRIX 6.2's ge.u), each read as venice JIT's raster stream; the fields'
meanings from X's ReadDisplay compositor (re.so `sub_5F83EF18`), which reads them back to compose
the screen in software.

**The plane words** are pixel words 0-3, 16 bits each, one set for both colour buffers:

| Word | Bits | Contents | Written by |
|---|---|---|---|
| 0 | 15:11 | the window ID, the display ID 0-31 the pixel shows through | E6 1 ([Clip IDs](#clip-ids-obscured-gl-windows) has its use) |
| 0 | 10:8 | the overlay display ID 0-7 (the XMAPs' 0x20 + n, the IMP's 0x20 + n) | E6 2 |
| 0 | 7:6 | the popup planes | `PUPDRAW`, X's popup visual (0x18); E6 0xF8 clears them |
| 0 | 5:2 | X's opaque-normal bits: 5 buffer 0's, 4 buffer 1's, 3 and 2 the next two buffers', hide the underlay where set | E6 0xC1 sets all four, 0xD1 clears them |
| 0 | 1:0 | the overlay's flags: bank 1's (1), bank 0's (0) | ge.u's overlay clears; E6 0xD2 clears them (the models make them from word 3: a bank's value isn't 0) |
| 1 | 15:10 | the clip ID | E6 0x11 |
| 1 | 7:0 | the tags of samples 0-7 in a multisampled window ([Multisampling](#multisampling); the models keep them elsewhere) | that window's clears |
| 2 | 15:12 | the overlay clip ID | E6 0x12 |
| 2 | 11:9 | the underlay clip ID | E6 0x14 |
| 2 | 8 | the underlay enable | E6 0xE4 sets it, 0xF4 clears it |
| 2 | 7:0 | the underlay planes | `UNDERDRAW`, X's underlay visuals (0x14, 0x24, 0x44) |
| 3 | 15:8 | the overlay's bank 1 | `OVERDRAW` in IRIS GL's second overlay buffer |
| 3 | 7:0 | the overlay's bank 0 | `OVERDRAW`, X's overlay visuals (0x12, 0x22, 0x42); E6 0xF2 clears both banks |

**The models hold each word with its two bytes exchanged** (raster.c, raster.asm, venice HLE, the
shaders and the captures: the popup planes in bits 15:14 of word 0, the display ID in 7:3, bank 0 in
word 3's 15:8), as this table had them until 2027-01-01. Nothing shows it, as a host read exchanges
them back.

X reads them as two words of ReadDisplay, word 0 above word 1 and word 2 above word 3 ([What a host
read gets](#what-a-host-read-gets)); the E6 modes are [re/hle-x.md "Window
planes"](re/hle-x.md#window-planes-ulo-e6-6-words). The overlay's and underlay's clip IDs are kept
and not tested. In `OVERDRAW` in an obscured window ge.u sets 0x8000 bits 1:0 to 2 in place of 1, in
`UNDERDRAW` it doesn't (CONFIRMED 2027-01-01 from its code): so the overlay's ID is tested there
(INFERRED; no trace has one). The models test bit 0 alone, so there they test none.
[re-display.md](re-display.md#overlay-and-underlay) shows them.

**Fills of the plane words.** A fill's entries on a word w < 4 (inverted bits 6:3) write it as the
masked colour writes write their lanes ([Masked writes](#masked-writes-glclear-under-glcolormask)):
op 5 writes the word's low byte and op 7 its high byte. X's fills are 2 a, 2 b, 5 a, 7 b (a the even
source, b the odd one), so the word becomes (word & ~M) | (V & M) with M = a[7:0]:a[31:24] and V =
b[27:20]:a[19:12] (CONFIRMED 2027-01-01: ge.u takes them apart from a 16-bit mask and value): E6 1's
display ID 9 is 0x8008 = 0xF8 and 0x8009 = 9 << 23, so M = 0xF800 and V = 9 << 11; E6 0xC1's 0x8008
= 0x3C03C000 is M = V = 0x003C. Also:
- op 5 without op 7: the low byte alone (ge.u's overlay clear, 2 a, 4, 5 a, has a = 0x01000000 |
  (index != 0) << 12 | index: a[31:24] and a[19:12] are the mask and the value of the overlay's
  flags, a[7:0] is op 4's index);
- op 4 or op 6 on word 3: its low or high byte (banks 0 and 1) from the upper half of its source,
  which for b is a[7:0] (the overlay clear puts the index into 0x8009[27:20] as well, where the
  models take it from);
- op 3: the word whole, from its source's two halves.

The models take M and V as a colour's 7 a, 5 b has them, which exchanges the bytes (above).

A fill of the plane words and nothing else writes no colour, depth or stencil, and an op-4 block
clear of them takes its blocks whole, not clamped to the scissor (often the last window drawn in).

**The plane state** (raster.c `plane_kind`, raster.asm `pmode`, recomputed when 0x8000, 0x8005,
0x800E, 0x800F or the table's first word is written): a draw writes planes instead of colour when
- 0x8000's format is one without 12-bit colour (bits 23:21 = 0 or 1),
- the table's first entry is op 4 (0x8040's kind 3), and
- 0x8005's word field (bits 17:12), the first pixel word the draw takes, is a plane word, 0-3: 0 in
  every plane draw recorded or injected (X's 0x8005 is 0, IRIS GL's 0x287 or 0x40D), and 4, buffer
  0's colour, in X's colour draws (0x4000).

The word field counts (INFERRED): RGB 8/8/8 has those formats too. IRIX offers it with samples only,
and OpenGL's own draws there begin their table with their program, not with kind 3 (INFERRED from
the recorded windows). But X draws in such a window as in any other, with the kind-3 table: its
visual 0x20401 comes with 0x8000 = `0x0020407C` and 0x8005 = `0x4000` (VisFly's control panels on
the R10000 Onyx). Venice HLE goes by the visual's code. Probe xp2 draws in it.

A plane draw's planes are those the colour mask names, the first of:
1. 0x800F bits 27:20: the overlay's bank 0 (X's overlay visuals, whose pmask1 is (pm & cimask) <<
   20; `OVERDRAW` drawing bank 0);
2. 0x800E bits 7:0: the overlay's bank 1 (`OVERDRAW` drawing bank 1);
3. 0x800E bits 19:12 with 0x8040's bit 0 clear (0x3FF3FFEE): the underlay (X's underlay visuals,
   (pm & cimask) << 12; `UNDERDRAW`);
4. else the popup planes, under 0x800E bits 19:18 (0x8040 = 0x3FF3FFEF: X's popup visual, (pm & 3)
   << 18; `PUPDRAW`; 4Dwm's menus, background 1 and text 2).

The planes outside the mask are kept. The value is the draw's index (the colour's red field: an RGB
window's `OVERDRAW`, GUESS), the colour buffers untouched. X's own colour-index drawing has the same
kind-3 table with bits 23:21 = 7, the main planes. IRIS GL's masks are ge.u's writemask routine's
for the draw mode (IRIX 6.2's `sub_FFEB2060`; [re/hle-irisgl.md](re/hle-irisgl.md)), X's re.so's
pmask0 / pmask1 ([re/hle-x.md](re/hle-x.md#ulo-c0-27-words-load-a-gc-slot)). perfly's title,
`drawmode(OVERDRAW)` then `charstr` in colours 2 and 1, comes with 0x8000 = `0x01204000` (6.2; ov2's
`OVERDRAW` on 5.3 `0x01004000`).

**ge.u's plane clears** (IRIS GL's `clear` and `czclear` in the three modes: IRIX 6.2's
`sub_FFE86998` and `sub_FFE859E0`, CONFIRMED from their code and by injection) are fills of the
plane words: `PUPDRAW` word 0's bits 7:6 under the plane mask's low 2 bits; `OVERDRAW` the bank's
byte of word 3 and its flag in word 0 (set where the index isn't 0), whatever the mask; `UNDERDRAW`
word 2's bits 7:0 under (M & P) | (~P & 0xFF), P the window's underlay planes (u.hi 4B). The index
is clamped to the mode's planes (P = 2^n - 1). Nothing is drawn while the plane mask is 0 or no
buffer is drawn (u.hi A2's word 2). In `OVERDRAW` under a mask of fewer than every plane (ge.u's
merge flag), and in all three while a pattern is on, the clear is a polygon instead (`sub_FFE8A260`
with every step 0: a triangle over the scissor with constant edges, E1 = +2^19, E2 = E3 = -2^19),
with 0x8000 bit 21 (6.2's `OVERDRAW`, `0x01204000`), drawn in the planes as any draw in the plane
state, under the pattern too (probe pl4). Both models skip whole-window programs of ge.u's that they
don't know, 0x8000 bit 21 with a constant first edge ([The accumulation
buffer](#the-accumulation-buffer)), but draw this one (probe pl1).

**Logic ops** apply in the plane state, on the planes' value (INFERRED by injection, probes xp1 and
pl2): ge.u's programs for X's `GXxor` in its overlay and popup visuals (the overlay's
`3603 0000 0000 0180 360b 0d11 0f0c 0311 0000 8fa1`, inverted) and for IRIS GL's `logicop(LO_XOR)`
in `OVERDRAW` carry the op in their function entry ([Logic ops](#logic-ops)), and the planes get the
op of the index and their value, as X11's `GXxor` asks; X's `GXcopy` programs there have none.

**The depth test** applies as 0x8000 has it (bit 13): `OVERDRAW`'s polygons in gt5's cell, each
over the one before, are drawn or not by the depth (probe pl3). The stencil test isn't tried.

**u.lo C7 {2, m} in X's plane visuals:** ge.u puts 0 in 0x800E and re.so's value for the visual in
0x800F (CONFIRMED by injection, probe xp1): the overlay's (m & cimask) << 20, bank 0's planes as
before; the popup's (m & 3) << 18 and the underlay's (m & cimask) << 12, which in 0x800F name no
planes, so the GC draws nothing until the next C3. What the hardware makes of 0x800F's bits 19:12
there is OPEN; X sends C7 {2} only for general tiles (venTiledCFillRects), which no trace has.

**Reads and copies:** a Snap in the plane state keeps the planes' value as the pixel's index (Snap
[17], [gfx.inc](../gfx/gfx.inc)), which a copy's references then write into the planes, so a copy in
the plane state copies planes to planes (X's CopyArea in its plane visuals, IRIS GL's `rectcopy` in
`OVERDRAW`), and a host read gets that index (raster.asm `snap_note`, `raster_snap_pixel`, from the
copy buffer; venice HLE's reads the same: IRIS GL's `rectread` of gt5's overlay cell,
[re/hle-irisgl.md](re/hle-irisgl.md)). GUESS for the hardware, which may read the planes otherwise.

**The emulator:** the plane words are the frame buffer image's sixth band at x + 6400 (R word 3,
G word 2, B word 0's bits 13:10 and 2:0), word 0's popup planes and window ID in buffer 0's A and
word 1's clip ID in the depth band's A, as before. raster.c `pw_get`, `pw_write`, `plane_put`,
`plane_val`, `plane_fill`; raster.asm `pmode`, `td_fill` (a Fill's [8] bit 6 and [20..23], M | V
<< 16 for word w), `snap_note`; raster.comp `pwrite`, `plane_put`, `plget`; a record's a, 2 | k <<
4 | 0x40 | the mask << 8, names the planes (k: 0 the popup planes, 1 bank 0, 2 bank 1, 3 the
underlay: [gfx.inc](../gfx/gfx.inc)). venice HLE: gfx/hlex.asm (`pl_kind`, `e6_tab`), gfx/hlegl.asm
(`plane_rt`, `gl_plane`, `pl_clear`), gl.frag's plane branch.

**Checked** (offline, and live in snap1): probes pl1-pl3 and xp1, venice HLE equal to venice JIT in
every plane ([re-tests.md](re-tests.md#injected-probes)); ov2, ov3, ov5, wm1 and xt5, the corpus's
plane drawing, venice HLE equal to venice JIT in every plane. ov2's screen has 142 red pixels on the
left and bottom edges of snapshot's button: X's overlay clip-ID fill (E6 0x12) doesn't clear the
popup planes. They are snapshot's red frame around the whole screen, `fullscrn();
drawmode(MACHMODE); color(RED); recti(0, 0, xmaxscrn, ymaxscrn)` (4Dgifts' snapshot.c, its first
"area of interest"; `MACHMODE` is `OVERDRAW` on the RE), drawn where the kernel had just validated
its overlay window with the button's own origin and size (p.hi 1D {0x220001, (240, 872), 110 x 40},
`repipe --cmdseq`'s command 17075; libgl's `fullscrn` sends one RRM FULLSCREEN message, for the
normal planes' window, which had been validated full screen at 17041), so the GEs clip it to the
button. The overlay window is validated full screen only at 17162, after X's clip-ID fills
(17118-17155), so the first click's `color(BLACK)` frame lands on the screen's edges and misses it,
and each erase of the rubber band where its right edge crossed the button's bottom edge (x 302, 314,
318, 326, 334, 342) leaves a hole. Both models draw what the stream says, and IRIX's own code lets
it happen (CONFIRMED from IRIX 5.3's base libgl.so, kernel, Xsgi and re.so): the FULLSCREEN message
invalidates only the clip the program is drawing through (the kernel's `RRM_Message`); X's handler
for it (re.so's `rrmFunctionTable[6]`, sub_5F84F3E0, called by Xsgi's `rrmEvent`) only marks the
window and its overlay and underlay windows full screen for their next validation, where
`venValidateClip` sends origin (0, 0) and the screen's size; and `drawmode(OVERDRAW)` (libgl's
`gl_wmdrawmode`: XSync, then the ioctl RRM_BINDRNTOCLIP) finds the overlay window's clip still valid
from start-up, so the kernel's `RRM_BindRNToClip` loads it as it was and tells X nothing. The
overlay's clip changes only when X hands out the window's clip IDs again (INFERRED: re.so's
sub_5F84D214 invalidates the clip of a window whose clip ID it takes). In ov2 that came just after
the frame, in X's run at 17110: snapshot's cursor loaded (u.lo ED and EE), the normal and overlay
windows' clip IDs taken (E6 0x11 0, E6 0x12 0), a colormap installed (E7, `venInstallColormap`, then
E9) and the normal window's clip ID given back (E6 0x11 1). ov2 was recorded under a bare X server,
no xdm and no 4Dwm, with snapshot's window under the pointer (INFERRED: its trace has about 400 X
commands before snapshot's, its screen no window manager, and the cursor load names snapshot's
window). It wasn't X's clip-ID work procedure (`rrmWorkProc`, which with its block and wakeup
handlers takes a waiting window at most every 50 ms by X's clock): X's VALIDATECLIP handler
validated snapshot's windows at once, as they had clip IDs, so none waited. snapshot was recorded
again live on 2026-12-06 (snap1, build/re/hle/live/snap1: venice JIT, `-g`, the 4D/480 logged in
through xdm with 4Dwm, the validation layer's log empty), started three times in one session. 4Dwm
placed the windows at (25, 25), (50, 50) and (75, 75), away from the pointer, and every start-up
frame went to the button's left and bottom edges through the same stale overlay clip. X drew nothing
at all for 99 s, until the session's first drag, and handed out no clip IDs until the pointer
entered the window (a click on its button, 125 s after the start), when a colormap was installed
(E7, INFERRED to be 4Dwm's colormap focus) and the windows got their clip IDs again; snapshot's next
frame, the whole screen when its button is clicked, went to the screen's edges, and the rubber band
was drawn where it was dragged. The model's drawing of the trace cut after the start-up, after the
click and after the band equals the screen the emulator presented live at each (the second but for
the cursor). So with the window away from the pointer the frame on the button is IRIX 5.3's own
drawing whatever the timing (INFERRED: nothing in IRIX's code or the stream changes the overlay's
clip sooner). A real machine frames the whole screen at start-up only if something like that
colormap install comes before snapshot's frame, as it nearly did in ov2: a race the stream doesn't
time. ov2's new screen was approved by Ty on 2026-12-06.

## Primitives

### Rectangle fill and block clear (0x4194)

Writing 0x4194 ([raster.asm:2507](../gfx/raster.asm#L2507)) acts on its value (GUESS, raster.c,
from the X server's start and GL's window clears):

- **Op 0: the rectangle** x0..x1, y0..y1 from 0x4190-0x4193, inclusive. No scissor.
- **Op 4: a block clear** of rows y0..y1 from x0 (0x4190 bits 12:0) over whole 80-pixel blocks; x1
  is never written for it. The GE uses it for spans whose ends are 80-pixel aligned. The span
  comes from the plane table: walk the 16-bit entries from 0x8040 to the first with bit 15 clear;
  each entry's bits 11:7, inverted, count blocks from x0; the span ends at x0 + 80 * (largest + 1) -
  1, clipped to the scissor's right edge (FITTED: ge.u's clear, `GE_X_WID` (0x3B4), rerun in the
  model with other rectangles; the table depends on the x extent only). Inverted bits 6:0 look like
  an address within the pixel (not used).
- **Blocks past the right edge wrap to x = 0** (GUESS). SGI's fast-clear streams `white` and
  `black` list all 16 blocks with x0 = 1279 and must clear the whole screen. So a span that runs
  past the last column, x = 1279, is drawn as x0..1279 and then 0..the rest. X's clears never
  wrap.
- **The table's kinds** (bits 15:12; meanings GUESS):
  - **0xC** = colour planes. GL's colour clears and the X server's first full-screen clear
    have kind-0xC entries.
  - **0xD / 0xA / 0x8**: the X server's `GE_X_WID` fills (u.lo E6) of the plane words: the
    window ID, the clip IDs, the overlay display ID, the popup planes and the rest (SGI's name
    for the command fits: WID is the kernel's word for a window ID too, `RRM_ValidateClip`'s
    `wid`; [Overlay, underlay and popup planes](#overlay-underlay-and-popup-planes)).
  - **3**: op 4, a plane draw's table (`pmode`: the plane state).
  - **0xD in the 0x8044 list**: texturing on (see Textures).
  - An op-4 clear with no kind-0xC entry writes the plane words its entries name and nothing
    else, over its whole blocks, not clamped to the scissor, which is often still the last window
    drawn in (toolchest's menus are cleared as op 0 at their edges and op 4 between).
- **Bit 3 set (0xC, 0xE): a read**, nothing drawn; see [The readback path](#the-readback-path).
- **Op 0 under ge.u's in-place program** (0x8040 inverted B = 0x001b, a stored pixel read with
  nothing to combine it with, A a factor's xx0C or a register load's 8000 / 4000, which no fill's
  program starts with): a copy onto itself, each pixel from one buffer into another at the same
  place ([Copies onto themselves](#copies-onto-themselves)).

A fill of the plane words writes its fields and nothing else: the window ID, the clip IDs and the
rest each leave the popup planes (word 0's bits 7:6) alone, which only E6 0xF8 clears, as 4Dwm's
menus go away (INFERRED 2026-12-06: [Overlay, underlay and popup
planes](#overlay-underlay-and-popup-planes)). X rewrites a GL window's clip IDs right after drawing
a menu over it, and clearing the popup planes there had erased all of gr_osview's window menu but
the row X redrew afterwards, Move (INFERRED 2026-11-06). Closing the menu sends its own clear, of
exactly the menu's rectangle.

### The plane table as IMP microcode

The streams' comments call passthrough 0x8000-0x807F the "imp ucode": microcode for the image engine
processors. SGI's `ge_pgs.h` has the name as well: `GEF_IMP_UCODE(OFF, V)` sends `{~V, OFF}` through
`PG_PASSTHROUGH`, the value complemented, which fits reading every entry inverted (INFERRED: the
macro is SGI's, its comment calls it a hack; that ge.u's tables go out this way is the model's
reading). The plane table at 0x8040 is one program in it; SGI's `imp*` streams load several (at
0x8040, 0x8044, 0x8068, 0x806C, 0x807F) and run them through 0x8004 / 0x8005 writes the model
doesn't follow. Disassembled with [impdis.py](../tools/re/impdis.py), every fill seen (SGI's
streams, the PROM, X, GL) reads consistently this way (GUESS, field by field):

| bits (entry inverted) | field | evidence |
|---|---|---|
| 15 | last entry | the raw entry has bit 15 clear: what the model already walks to |
| 14:12 | operation | 3 = write a source register into the word (all unmasked colour clears); 4 = a plane draw's program / the read program (`4.0:1.4`, the raw `3:0c`; on word 3, ge.u's overlay clear: [Overlay, underlay and popup planes](#overlay-underlay-and-popup-planes)); 4 and 6 = write the source's upper half into the word's low or high byte; 2, 5, 7 = the same under a mask, a read-modify-write (5 the low byte, 7 the high byte; where no other entry stands between a 2 and its 5, an op 0 does, INFERRED to do nothing): glClear under glColorMask ([Masked writes](#masked-writes-glclear-under-glcolormask)), the stencil clear, X's fills of the plane words (0x8008 = 0xF8 and the window ID in 0x8009 bits 27:23, and the rest) |
| 11:3 | the address: block b's word w is b x (words a pixel) + w, so with small pixels (16 words) bits 11:7 the 80-pixel block and 6:3 a 16-bit word within the pixel, with medium (32) bits 11:8 and 7:3, with large (64) bits 11:9 and 8:3 | CONFIRMED 2026-12-07 from ge.u's fill-program builder ([Tiles, pixel sizes and the RM count](#tiles-pixel-sizes-and-the-rm-count)); the block FITTED earlier (the span from x0), a tile's column (INFERRED 2026-12-06); 16 words = 256 bits per pixel, what an image engine's 4-Mbit DRAM holds for 1280 x 1024 / 80 pixels (arithmetic, not a source). Other programs use bits 11:7 otherwise (an in-place copy's function, below) |
| 2:0 | the source register, 0x8008 + n | GL's colour words take 0 / 1 / 2 and its data is in 0x8008-0x800A; the PROM's take 0 / 2 / 4 and its data is in 0x8008 / 0x800A / 0x800C; `imp0`'s take 4 / 5 with data in 0x800C / 0x800D; whole-pixel clears and `white` take 0 for every word |

The words each program writes:

| words | written by | reading (GUESS) |
|---|---|---|
| 0-3 | X's fills of the plane words (ops 2/5/7: word 0 with mask 0xF8, word 1 with 0xFC, ...), ge.u's plane clears | the plane words: the window ID, the clip IDs, the popup planes, the overlay and underlay (INFERRED 2026-12-06: [Overlay, underlay and popup planes](#overlay-underlay-and-popup-planes)) |
| 1 (op 4) | a plane draw's program, the read program | the plane state's planes (named by the colour mask) |
| 4, 5, 6 | the PROM, X's rectangles, `white` / `black`, one of GL's two clears | a colour buffer |
| 7, 8, 9 | GL's other clear, `imp0` / `imp1` | the other colour buffer (double buffering) |
| 10, 11 | GL's Z clear (sources 4 / 5: 0x800C / 0x800D), every frame of a Z-buffered program | the depth ([Depth](#depth-z); measured with czclear) |
| 0-15 | the PROM's and X's first clears (word 14 skipped by some) | everything |

What doesn't fit yet: how 16 bits of the word come from a 32-bit register. GL's 0x8008 carries
24 bits of data (A and B), and the PROM's, X's and GL's packings put the same component in
different bit positions of the same word. So 0x8000 (which differs between all three) probably
configures the path from register to word, and the display reads the words through the DG2's
configuration. The fill colour decode (below) stays keyed on 0x8000 until that is understood.

**Fill colour packing.** 0x8008 / 0x8009 / 0x800A / 0x800C hold one pixel packed by the GE for
the frame buffer's mode (`.fill`, [raster.asm:2810](../gfx/raster.asm#L2810)):

| Mode | R (12-bit) | G | B | Evidence |
|---|---|---|---|---|
| 0x8000 bit 24 clear (the PROM) | 800C[27:24] << 8 \| 800C[19:16] << 4 | 800A[19:12] << 4 | 8008[15:12] << 8 \| 800A[31:28] << 4 | FITTED on the PROM setup's 19 colours; low nibbles never seen |
| bit 24 set (GL RGB window) | 800A[27:24] << 8 \| 800A[19:12] | 8009[27:20] << 4 \| 800A[31:28] | 8008[15:12] << 8 \| 8008[7:0] | MEASURED: ge.u's `GE_CLEAR` (0x1DC, RGBA floats in slots 24-27) rerun in the model one bit at a time. A = 8008[31:24] << 4 \| 8008[19:16], unused; 0x800C keeps 0xFFF00000 |
| bits 24:21 clear, not the popup planes (SGI's `white` / `black`) | 8008[31:20] | 8008[19:8] | 8008[7:0] << 4 \| 8009[31:28] | KNOWN that 8008/8009 are "rgba 12 bits each" (the streams' comment) with A = 8009[27:16] (black's is 0xFFF); the R, G, B order is a GUESS: both colours are grey |

In colour-index mode the fill writes R's low 12 bits as the index. The PROM's boot screen colours
(background 0x400040, logo 0x606070) through a 2.41 gamma give exactly Ty's sgibootscreen
recreation (Ty's notes; their recreation "could easily be off"); the display
shows them through the table the PROM loads, gamma 1.7, darker
([re-display.md](re-display.md#gamma)). buttonfly clears to (0.1, 0.1, 0.1),
its `.backcolor` in `/usr/demos/.menu`; Ty's real-hardware screenshot (IRIX 6) shows lavender,
an open point (README).

### The plane table's decode

raster.asm reads the plane table in one place, `tab_dec`
([raster.asm:1068](../gfx/raster.asm#L1068)), which decodes both of its programs into one block,
`td_0` .. `td_1`, that the rest of the raster stage reads:

- **The fill program** (`td_fill`, from 0x8040's high half to the last entry): the entries
  inverted (`td_e`), which ms_fill walks, the words written (`td_wr`, ops 2-7) and the largest
  block (`td_mx`), which `.fill` walks; the words written from a source register and their sources
  (`fwords`, `td_src`); the depth's (`td_z`, `td_fz10`, `td_fz11`: [Depth](#depth-z)) and the
  stencil's (`fsten`, `fsrc`: [Stencil](#stencil-and-the-clear-commands)); the colour words under a
  mask (`fcmask`, `fm_v`, `fm_m`: [Masked writes](#masked-writes-glclear-under-glcolormask)); the
  plane words (`fpw`, `fpmv`, `tp_sa`, `tp_sb`, `fponly`:
  [Overlay, underlay and popup planes](#overlay-underlay-and-popup-planes)); a 24-bit buffer's
  clear (`td_a24`, `a24_u`: [The 24-bit buffer](#the-24-bit-buffer)); a kind-0xC entry (`tab_c`).
- **The fragment operations' list** (`td_list`, from 0x8044's high half to its last entry): the
  blend function (`lt_bm`, `lt_bkrg`, `lt_bkba`: [Blending](#blending)), the colour mask (`lt_cm`,
  `lt_cmrg`, `lt_cmb`), no colour buffer (`lt_nocol`), the logic op (`lt_lop`:
  [Logic ops](#logic-ops)) and the kind-0xD entry (`lt_texd`), which `tab_blend`, `lop_bits` and
  `frag_tex` copy into a primitive's record.

The decode's inputs are the table, the fill's source registers (0x8008-0x800F), 0x8005's depth
word and the pixel size (0x8001); `imp_size` and `imp_unsize` rewrite the table for medium and
large pixels. It is kept until one of them is written: each such store clears `td_ok` (the
passthrough table's hooks for 0x8001, 0x8005, 0x8008-0x800F and 0x8040-0x807F, `imp_size` and
`imp_unsize`), as does putting a capture's state back (`raster_state_fix`), and `tab_dec` decodes
again at its next use. The block is not in a capture: it follows from what is. Two values stay
across fills: the depth words' source registers' values (`fz10`, `fz11`, as raster.c's `R.fz10`
and `R.fz11`), each from the last fill that wrote its word; a fill that writes one word alone puts
the other's old value into bytes of its Fill record that raster.comp's `zset` ignores.

`.\build.ps1 -Check` builds `build\getest_chk.exe` as well, raster.asm assembled with
`RASTER_CHECK`: there `tab_dec` decodes again at every use and compares the result with the kept
block (`td_check`), counting the differences in `td_stale` and logging the first eight ("kept decode
is stale", the first differing byte's offset), which is what a store that changes an input without
clearing `td_ok` gives. Checked 2026-12-08: `getest -t` through it on every trace in build/re,
build/vof/live (vl1-vl12) and build/perf/load3d.mpgtrace, venice JIT and venice HLE, logged nothing,
and its draw records and the normal build's were those from before the decode, byte for byte.

### Masked writes (glClear under glColorMask)

INFERRED 2026-12-04 by injection: glColorMask and glClear(GL_COLOR_BUFFER_BIT) spliced into gt3's
state at ogl's clear_mask cell, each fill's sources and program read as venice JIT's ge.u sends
them. A clear under a mask is the same 0x4194 fill as any clear, with another plane program: four
entries a colour word, on two source registers, where an unmasked clear has one (impdis's
`op:word.source`, the last entry marked `|`):

| glColorMask, clear colour | 0x8008-0x800D | program |
|---|---|---|
| all on, (1, 0.5, 0.25, 1) | ff0f4000 08000000 0f0ff000 | `3:4.0 3:5.1 3:6.2\|` |
| (1, 0, 1, 0), the same | 000ff00f 0f400000 ff000000 08000000 0f00f0ff 0ff00000 | `2:4.0 2:4.1 7:4.0 5:4.1 2:5.2 2:5.3 7:5.2 5:5.3 2:6.4 2:6.5 7:6.4 5:6.5\|` |
| (0, 1, 0, 0), (0, 0.9, 0, 0) | 00000000 00000000 000000ff 0e600000 f0050000 00000000 | the same |

- **The rule** (the lanes MEASURED from such clears; the ops' roles CONFIRMED 2027-01-01 from ge.u's
  builders): a source s gives 16 bits, an upper half, Ps[31:24] (s even) or P(s - 1)[7:0] (odd), and
  a lower, Ps[19:12] or Ps[27:20]. Op 3 writes the two as the word. Op 4 writes the upper half to
  the word's low byte, op 6 to its high byte. Op 2 loads the stored word; after it op 5 writes the
  low byte and op 7 the high byte as (stored & ~upper) | (lower & upper). A colour word has 7 a, 5
  b, so it becomes (stored & ~M) | (V & M), with M = a[31:24]:a[7:0] and V = a[19:12]:b[27:20], 16
  bits. Words 4-6 hold buffer 0's A, B, G and R, 12 bits each, from word 4's bit 15 down (word 4 =
  A:B[11:8], word 5 = B[7:0]:G[11:4], word 6 = G[3:0]:R); words 7-9 buffer 1's. So (1, 0, 1, 0)
  gives word 4 M = 0x000F (B's top bits), word 5 0xFF00, word 6 0x0FFF, and (0, 1, 0, 0) at 0.9
  writes G = 0xE65.
- The same lanes carry the stencil clear's masked write (word d + 2, ops 2, 0, 5: [Stencil and the
  clear commands](#stencil-and-the-clear-commands)). X's window-ID and clip-ID fills (ops 2, 5 and 7
  on words 0 and 1, the mask 0xF8 or 0xFC in 0x8008:
  [above](#rectangle-fill-and-block-clear-0x4194)) are the same read-modify-write with 5 a, 7 b, so
  that M and V have their bytes the other way round ([Overlay, underlay and popup
  planes](#overlay-underlay-and-popup-planes)).
- **The models** ([raster.c](../tools/re/repipe/raster.c) `fill`, [raster.asm](../gfx/raster.asm)
  `td_fill`): the masked words' value is the fill's colour and their mask the Fill record's colour
  mask, as a triangle's (gfx.inc Fill [25..26]: the stored bits kept where it is clear), which
  raster.comp's `put` applies; words 7-9 alone write buffer 1. venice HLE's glClear fills the same
  field from glColorMask.
- **Checked** (offline): gt3's clear_mask (glColorMask(1, 0, 1, 0), glClear to (1, 1, 0) over the
  cell's (0.2, 0.4, 0.6)): venice JIT = venice HLE = GL's (1, 0.4, 0); probe cm1, four quarters
  under the scissor (G alone, R and B, no channel, R, G and B with the stencil), JIT = HLE
  ([re-tests.md](re-tests.md#injected-probes)).

**Colour-index clears, IRIS GL's masks, and the clears that ignore them** (INFERRED 2026-12-05 by
injection into gt5's ogl and igl cells and gt3's clear_mask, each fill read as venice JIT's ge.u
sends it; the code read in both releases' ge.u):

| Clear | ge.u's fill |
|---|---|
| OpenGL glClear(COLOR), colour index, glIndexMask(m) | the masked fill under M = m & the window's indexes (u.hi 50's: 0xFF in gt5's 8-bit window, so glIndexMask(0xFFFF) merges under 0xFF too), 0x800C = M, 0x800D = (index & 0xFF) << 20; M = 0: no fill |
| IRIS GL `clear`, colour index, `writemask(m)` | the masked fill under m as libgl sends it (& 0xFFF in gt5's 12-bit window); 0xFFF: the plain fill; 0: none |
| IRIS GL `clear`, RGB, `wmpack` / `RGBwritemask` | the masked fill under 12-bit masks, each byte b as b << 4 with the low 4 bits set when bit 0 is (0x0F 0x0FF, 0xF0 0xF00, 0x3C 0x3C0; `cpack`'s 0x80 is 0x808); `wmpack(0)`: none |
| IRIS GL `czclear`, OpenGL glClear(COLOR \| DEPTH) | one plain fill of the colour and the depth, whatever the colour masks and `zwritemask` / glDepthMask |
| IRIS GL `zclear`, OpenGL glClear(DEPTH) | the depth fill; under `zwritemask(0)` / glDepthMask(FALSE): none |

- **COLOR | DEPTH is czclear** (CONFIRMED from both releases' code and by injection): ge.u's
  GE_OPENGL_CLEAR (5.3's sub_FFEEA730, 6.2's sub_FFEE71D0) takes a mask with both bits to
  czclear's routine (5.3's sub_FFE849E0, 6.2's sub_FFE859E0), which turns the merge flag off and the
  current plane mask and the depth write mask (5.3's ctx + 0x6B68, 6.2's ctx + 0x6D08) all on for
  its run. glColorMask(0, 0, 0, 0) in gt3, glIndexMask(0) and (0xF0) in gt5 and `zwritemask(0)` in
  both gave the same plain fill as no mask. libGLcore sends glClear's mask as the program gives it
  (`__glvenim_Clear`), so a program's glClear(COLOR | DEPTH) under a mask clears every bit, where
  GL masks both.
- **The depth fill** (6.2's sub_FFE881C8, 5.3's sub_FFE871A0, which `zclear`, glClear(DEPTH) and
  czclear's routine share) sends nothing while the depth write mask is 0, the window has no depth
  planes (ctx + 0x6D0C, u.hi 3E's word 0) or u.hi 3E's word 3 is set (GUESS: multisampling's
  flag). 6.2's GE_ZBUFFER (sub_FFE81820) reads six words of the five u.hi 3E has, its word 3
  0x8000 bit 13, which is u.hi 3E's word 2, so the CP sends a word before them (INFERRED).
  venice HLE follows the write mask only (the corpus's GL windows have depth planes and word 3
  clear).
- **The models** merge a colour index under a fill's mask (R's lanes, gfx.inc Fill [25]: raster.c
  `fill_planes`, raster.comp's `cmask` and frag.glsl's `put_px`), as they merge it on triangles.
  venice HLE puts glIndexMask's or `writemask`'s mask in the Fill's [25] (`clr_mask` in
  gfx/hlegl.asm), and none on czclear or COLOR | DEPTH.
- **Checked** (offline): probes mc1 (OpenGL colour index: glIndexMask 0xF0, 0x0F, 0xFFFF, and 0
  with glDepthMask(FALSE) under COLOR | DEPTH), mc2 (IRIS GL colour index: `writemask` 0xF0, 0x0F,
  0, 0xFFF) and mc3 (IRIS GL RGB: `wmpack` G alone, `RGBwritemask(0x0F, 0xF0, 0x3C)`, `czclear`
  under `wmpack(0)` and `zwritemask(0)`, `zclear` under `zwritemask(0)`): venice HLE equal to
  venice JIT in every pixel, each quarter as the rules above give it
  ([re-tests.md](re-tests.md#injected-probes)).

### XY_X: masked spans (IRIX 6.2's text)

`xyx_group` ([raster.asm](../gfx/raster.asm)); raster.c's `reg == 0x04` case. INFERRED 2026-11-14.

1. The word: row y in 43:34 (its low 10 bits; the diagnostics' words have 47:44 = 0xF and land
   at 143..204, beside their images, GUESS; 44:34 on a screen of more than 1024 rows, GUESS), x1
   in 25:13 and x0 in 12:0, x interleaved.
2. Each Load Data word after it is the next 10 pixels from x0 rightwards: an enable mask in 25:16
   and the pixels' bits in 9:0, bit i = pixel x + i. Groups stop at x1 (the diagnostics'
   `img_x_prm_rm1` sends 4 groups of a 10-group span).
3. A pixel is drawn in the flat colour (as a glyph's) where both bits are set, inside the
   scissor: transparent text. The pixel bits come outside the mask as a glyph word's neighbours
   would.
4. Under Misc (0x4A) bit 7 the enabled pixels whose bit is clear are drawn too, in StpBackground
   (0x44): R | G << 12 | B << 24, 12 bits each, or the index in 11:0. INFERRED 2026-12-05 by
   injection: IRIX 5.3's ge.u, given u.lo E0 under an opaque GC (fill style 3), sends Misc 0x82
   and bg there (0x120340560 for X's 0x123456), a transparent one 0x02; the rule for the hardware
   is a GUESS. No trace has an opaque E0.
5. The pixels go through the fragment stage as a glyph's do ([Edge primitives'
   fragments](#edge-primitives-fragments)), the planes' origin at the span's first pixel: X's logic
   function and plane mask, which the GEs load for every draw ([re/hle-x.md "alu and
   planemask"](re/hle-x.md#alu-and-planemask)), and whatever else the state enables. Evidence: the
   RE diagnostics' `tbus_archive/1rm/img_x_prm_rm*.gef` (6.2 diagnostics CD), whose trapezoids lose
   low mask bits on the left and high ones on the right row by row; and IRIX 6.2's xdm greeter
   (trace build/ip17/g62c.mpg), where each of the X server's 42 glyph commands (u.lo E0: x, y,
   width, height and the bitmap) becomes one XY_X per row whose mask covers exactly [x, x + width)
   and whose bits are the bitmap reversed by the CP's swap modes ([re-cp.md](re-cp.md)). The greeter
   is drawn exactly so, by the model and by the emulator (0 pixels apart).

The emulator draws each group with pixels as a one-row Edge record with the glyph flag: the
group's box on the row, edges every pixel passes, and all 32 pattern rows the group's bits at
31 - (x & 31) with no alignment, so raster.comp's glyph test draws exactly them (3 entries a
group, 6 with the fragment block). An opaque group's 0 bits are a second record in StpBackground's
colour, its rows the bits inverted.

### Glyphs (XY_Point in the glyph mode)

raster.asm `glyph`; raster.c `glyph` ([raster.c](../tools/re/repipe/raster.c)). FITTED
(2026-10-31) but where an item says otherwise:

1. The pattern is the glyph rows 0x4140 + i **as last loaded**: a 32 x 32 pattern anchored to the
   screen. Pixel (x, y) shows row (y + 0x4183) & 31, bit 31 - ((x + 0x4182) & 31). A glyph leaves
   the rows for the next one (INFERRED 2026-12-07 from what X sends): re.so sends a small circle's
   rows (u.lo 53) once for a run of circles of one size and expects each u.lo 54, a glyph of those
   rows, to draw one, ge.u's context restore loads those rows again
   ([re/hle-x.md](re/hle-x.md#ulo-53-2-words-and-ulo-54-2-words-small-circles)), and X loads a
   transparent stipple's rows (u.lo C4) once for many fills, for which ge.u sends no rows
   ([re/hle-x.md](re/hle-x.md#how-the-current-gc-draws)). Rows never loaded draw nothing (`rowmask`,
   the rows loaded so far; GUESS: what they hold at power-on isn't known). So the rows outlast a
   glyph (probes xc2 and xs1: a run of circles, and fills after a C4). Nothing recorded tells that
   from a rule by which a glyph uses its rows up otherwise: the regression's screens are the same
   under both, and in the 31 streams on disk (276,947 glyphs) no glyph or stippled line draws a
   pixel from a row kept past an earlier glyph (a model counting them, 2026-12-07).
2. The glyph is drawn as the edge primitive draws (next section): the same edges E1-E4 and
   slopes, from the word's ys and x0, every row the edges cover (the pattern repeats: xterm's
   scrollbar thumb is one 208-row glyph, 4Dwm's frame sides 180-row ones), inside the scissor,
   with the pattern as a mask. Rows are scanned upward only, and x from x0 rightwards towards x1
   (nothing when x1 < x0); scanning stops at the first empty row after the box, or if the box
   hasn't started within `GLYPH_DY` = 33 rows of ys.
3. Colour: 0x17 / 0x1A / 0x1D, the 12-bit integer part of the 47:25 field (`c12`, clamped to
   4095, [raster.asm:2111](../gfx/raster.asm#L2111)).
4. **Its fragments are a triangle's** (INFERRED 2026-12-01 from SGI's images of newtoy's vertex
   labels, `charstr` drawn with a texture bound, blending, fog or a logic op on; raster.c `glyph`):
   textured through the environment at the texture planes the GEs send (for newtoy's labels S = T =
   0 with no steps, W 0x1000: one texel; for OpenGL's bitmaps S = s' 2^12 and T = t' 2^12, the
   raster position's coordinate not scaled by the texture's size, so texel (s' / 4, t' / 4): probe
   bt1, [re/hle-opengl.md](re/hle-opengl.md#glrasterpos-and-glbitmap)), fogged at the depth 0x21
   holds (its start; no steps), blended with the A plane's flat value (times the texel's alpha, as a
   triangle), under the logic op; RGB, not into the popup planes. The evidence: where the model drew
   tex_combo_2_afun's labels in the GEs' colour c (2, 3, 3 of 255 and a few bluer), SGI's image has
   0.68 c + 41 (43, 44, 44: 5,304 of 5,976 pixels), a decal of a texel with I x A = 41 and A = 0.32
   x 255 over c; drawn so, those pixels are within 4 / 255 of SGI's (the test's pixels more than 16
   off 1.84% -> 0.76%), and tex_loop_blnd_2's labels (blended SA / MSA, fogged red) within 1 or 2 on
   54,323 pixels. With texturing, blending, fog and the logic op off (X's text, the textport's,
   4Dwm's) a glyph is its flat colour, as before. **And depth-tested** at that depth (INFERRED
   2026-12-02 from the same images: SGI's tex_loop_blnd_2 has labels cut where nearer lines lie,
   "13,3" drawn as "13,"; the model since then, `glyph`, with the triangles' compare and write). The
   colour the GEs send is the current one when the string begins (u.hi 76), not at `cmov`, lit as a
   vertex would be: lighting on, unless `lmcolor` is COLOR and an RGB colour came after the last
   normal (CONFIRMED 2026-12-02 by injection into click6's lit state, the JIT: a `cpack` between
   `cmov` and the glyph gives that colour unlit, a normal there lights it, LMC_AD with a `cpack`
   after the normal lights it; the GEs send all of a character's raster words at the character).
   IRIX 6.2's and 6.5.22's GEs lose a lit string's colour
   ([re/hle-irisgl.md](re/hle-irisgl.md#text-and-the-raster-position)). newtoy's labels: near black,
   (40, 49, 58) of 4095, under its lit cylinder's material and infinite lights. **The stage is an
   edge primitive's** (2026-12-04, the model and the JIT's raster alike: raster.c `glyph` through
   `frag_begin` / `frag_px` with the scan's directions 1 and 1; raster.asm `glyph` sends the
   fragment block when `frag_need` asks, as `edge` does, [below](#edge-primitives-fragments)), so
   the alpha test, the stencil test and the colour mask apply as they do to a triangle (GL's rule;
   GUESS for the hardware: no image tests them). newtoy's labels under the alpha test
   (tex_combo_2_afun's, tex_loop_blnd_2's) pass it: the model's images of its ten tests are byte for
   byte what they were. gfxview equals the model on all ten (tex_loop_blnd_2's pixels more than 16 /
   255 off SGI's image 0.40%, tex_combo_2_afun's 0.03%). The corpus's 171,620 glyphs (the PROM's,
   X's, 4Dwm's, the textport's, buttonfly's and ideas' titles) have no colour or depth steps, no
   test, texture, blending or fog: their flat colour, as before. venice HLE (2026-12-02, hlegl.asm
   `glyph_frag`): an IRIS GL character that is lit, or under texturing, fog, blending, a logic op, a
   write mask or one of the tests, is a record of one-pixel points, one at each 1 bit, at the raster
   position's depth, in the current colour and normal, through the context's lighting, texture (S =
   T = 0), fragment and fog blocks and its depth test. Against SGI's images: tex_combo_2_afun's
   labels (the vertex colours before) are the lit grey, its pixels more than 16 / 255 off 1.21 ->
   0.45%; tex_loop_blnd_2's are cut as SGI's, 5.28 -> 2.01%; dm1's "Please wait..." (after ant:
   lighting on, a `cpack` after the last normal) white, as the JIT's. Other characters are the X
   glyph records as before.

Evidence (README): the PROM and X set the edges to each glyph's box, and 0x4183 always names the
row E1 starts at: ys, or the row above for a comma or parenthesis. 4Dwm dithers its frames with
two-pass 32 x 32 stipples of any alignment whose edges are a row or two high (without the edges
they covered its title text), and draws its menu text as glyphs a few pixels apart each showing a
slice. Glyph rows are whole 32-bit words: the textport's 8-pixel glyphs leave bits 23:0 clear, X
packs two 12-pixel glyphs a word (GUESS that the whole word counts).

Output: one `DRAW_EDGE` record with the glyph flag and the 32 rows loaded. `edgerun.comp` finds its
rows and `raster.comp` tests each pixel ([re-renderer.md](re-renderer.md#how-a-list-is-drawn)).

### Images (XY_Image + Load Data)

([raster.asm:3060](../gfx/raster.asm#L3060)) An `XY_Image` word starts a span at (x0, y) towards
x1; each Load Data (0x49) word is the next pixel up to x1, which isn't drawn, and the words from x1
on are dropped ("The span's last column" below):

- **The scissor clips it** (INFERRED 2026-11-05), unlike an op-0 rectangle. System Manager's logo is
  sent twice: first at (0, 0) under a fresh scissor of 0..0 x 0..0, with 0x8000 = 0xC0407D, then in
  its window under the window's scissor, 0x8000 = 0x1C0407C. Drawn regardless, the first came out as
  a speckled logo in the screen's corner. Of 22,074,800 image pixels in the corpus only 4,664 are
  outside the scissor, all the PROM's column 1279 (its scissor ends at 1278), and clipping them
  changes no approved screen. That column is the x1 of the PROM's spans there (x 640 to 1279, a
  word more than |x1 - x0|: below), so it isn't drawn either way. 0x8000 =
  0xC0407D is the first validate's: obscured, clip ID 0
  ([Clip IDs](#clip-ids-obscured-gl-windows)).
- **A Load Data word before any `XY_Image` draws nothing** (INFERRED 2026-12-09). SGI's `init0` and
  `init1` send one, and the CRCs that SGI lists for their 80 image engines are all the same, as in
  the 52 CRC windows that hold nothing to draw; in the 152 that hold a primitive or an image they
  take 9 to 32 values ([re-raster-inventory.md](re-raster-inventory.md#the-streams)).
- Fields R / G / B / A = 12-bit fields 11:0 / 23:12 / 35:24 / 47:36 (A unused). The PROM's
  "RealityEngine" logo comes out right with this order (README), which is the order of SGI's name
  for the pixels' conversion, `C12p4RGBA` (code 0x01).
- **The pixels left of the screen are used up and not drawn**: the span's first Load Data word is
  its x0's, whether that is on the screen or not ([Coordinates](#coordinates)). A row below the
  screen comes as y + 4096, so y from 2048 up has 4096 taken off, and a zoomed image that starts
  below the screen draws the rows that reach up onto it (INFERRED: 4096 is row 0, so the rows run
  from 4095 to it). regress.py's `images off screen` draws both ([re-tests.md](re-tests.md)).
- **The span's last column.** Both models end a span before x1, a rightward one at x1 - 1 as a
  leftward one at x1 + 1, and drop the words from x1 on (INFERRED 2026-12-15). venice HLE's zoomed
  images end where the models' do (`zm_draw`, `lr_zoom`):
  - ge.u gives a span of w pixels x1 = x0 + w, and so do SGI's diagnostics. In their streams
    (`image.gef` and `img_x_prm_rm1`, `rm2` and `rm4.gef`, from IRIX 6.2's ide) every span is
    followed by exactly |x1 - x0| Load Data words, but one whose words another register cuts off.
  - [XY_X](#xy_x-masked-spans-irix-62s-text)'s pixels end before x1 in both models (INFERRED
    2026-11-14), and its word has the same fields: SGI's `ge_pgs.h` names them `PGS_XINITX_W` and
    `PGS_XENDX` there, `PGS_IINITX_W` and `PGS_IENDX` for an image, in the same conversions
    (FX9p1p3 and FX9p1p3S13: CONFIRMED, the header). The header doesn't say whether x1 is drawn.
  - In the recordings most spans have |x1 - x0| words: 10,076 of ep4's 10,500, 13,538 of load3d's
    13,962, 21,393 of gt3's 21,410 and 262,887 of gt5's 283,303. The others have a word more: 424 at
    the boot in each of IRIX 5.3's (ep4, load3d, wm1), at x 640 to 1279 with column 1279 outside the
    scissor, and the rows past a zoomed image. A few of gt3's and gt5's have fewer.
  - The words more are ones the GEs had left over: the rest of a row's last packet after IRIS GL's
    scaled images, whose width isn't a whole number of the GEs' packets (10 pixels of RGB: rows 9,
    33 and 95 wide get 1, 7 and 5 words more, 60 and 200 wide none;
    [re/hle-irisgl.md](re/hle-irisgl.md#uhi-8a-the-float-path)), and the step past each row of a
    zoomed image whose width is a multiple of 16
    ([re/hle-irisgl.md](re/hle-irisgl.md#uhi-84-rectzoom)). Drawn at x1, the first of them is an
    extra column beside the picture (seen beside imgview's `flowers2.rgb`, 95 wide).
- In colour-index mode field 0's low 12 bits are the index (the CP's unpacker puts an 8/16-bit
  pixel in all four fields, `p << 4`: [re-cp.md](re-cp.md)).
- **A reference**: field 3 = 0xFFE makes the word a reference to a pixel read back, at (field 2,
  field 1). The CP makes it as (0xFFF, y, x, 0xFFE) ([re-gef.md](re-gef.md)), and the X server's
  popup copies come through a GE stage that clears field 0 (`image_pixel`).

Output: one `DRAW_IMAGE` record per run of the span's pixels of one kind (values, colour indices or
references) under one fragment state ([below](#images-fragment-operations)), the words as they came.
A colour-index or reference record carries the plane state's a, so a copy in the plane state copies
planes to planes (toolchest's cascade arrows in the popup planes, X's CopyArea in its overlay and
underlay visuals; GUESS: [Overlay, underlay and popup planes](#overlay-underlay-and-popup-planes)).
Image writes come one `XY_Image` per packet, and one more where a packet goes on in the next row.
The CP deals packets of pixels, packet c to GE c mod n ([re-cp.md](re-cp.md)): 16 pixels on the
packed path, 32, 16, 10 or 8 on the float path for one to four components.

### Images' fragment operations

INFERRED 2026-12-05 from what IRIX 5.3's and 6.2's ge.u send for images and copies (raster.c
`img_begin` / `img_put`, raster.asm `img_state`, raster.comp's `DRAW_IMAGE`); which images go as
points CONFIRMED by injection. ge.u loads the stencil registers and the 0x8044 program for an image
and for a copy as for a triangle, and an `XY_Image` span has no depth, alpha, fog or texture planes,
so its pixels go through part of the fragment stage:
- **Applied**, after the clip ID and the scissor ([above](#images-xy_image--load-data)): the
  stencil test and its ops (0x8000 bit 12, 0x8003, 0x8004's write mask in bits 13:6), a passing
  pixel taking zpass as no depth test runs; then the 0x8044 program as a triangle's fragment takes
  it ([Edge primitives' fragments](#edge-primitives-fragments)): blending (RGB, not in the popup
  planes; the source alpha a value's field 3, a reference's its source pixel's alpha, either
  written to the alpha planes: [Destination alpha](#destination-alpha)), the logic op and the
  colour mask (0x800E / 0x800F), a colour index's logic op and mask too. A copy's references
  (field 3 = 0xFFE) go through the same, and so does a copy onto itself, under its own program's
  blending, logic op and merge in place of 0x8044's ([Copies onto
  themselves](#copies-onto-themselves)).
- **Not applied:** the alpha test, the depth test (ge.u clears 0x8000 bit 13 before a copy's
  readback), fog and texturing. An image writes no depth.
- **OpenGL's images as points:** under the GEs' own alpha test, depth test, fog or TEXTURE_1D / 2D
  flags (u.lo 98 {0x0BC0, 0x0B71, 0x0B60, 0x0DE0 / 0x0DE1}: ge.u's 59C, 5B0, 5B8, 5E8 / 5EC),
  OpenGL's ge.u sends an image (u.hi 8A or 8B) as one-pixel `XY_Point` primitives through the whole
  stage instead, each with the pixel's colour in its colour planes, the raster position's depth
  and, under a bound texture, S, T, U and W planes with steps of 0. CONFIRMED by injection into gt3
  (probe im1's slots 10-13) and into GLQuake's qt3 at 172:1: its images went as `XY_Image` under its
  bound texture until u.lo 98 {0x0DE1}, and as points under u.lo 98 {0x0BC0} or {0x0B60}.
  libGLcore never sends 0x0DE0 / 0x0DE1 (its glEnable(GL_TEXTURE_2D) binds the texture instead:
  [hle-opengl.md](re/hle-opengl.md#gldrawpixels-fragment-operations)), so a bound texture alone
  leaves an image `XY_Image` spans, untextured (probe dp2).
- **IRIS GL's** `lrectwrite` and `writeRGB` stay `XY_Image` under `afunction` and `zbuffer`, which
  then don't apply (probe im3's slots 6 and 7: INFERRED from the words), and `rectcopy` likewise
  (slot 14). OpenGL's copies (u.hi 89) go as `XY_Image` references, and libGLcore sends none under
  the alpha or depth test, fog, texturing or multisampling: it reads the pixels back and draws them
  as an image then ([hle-opengl.md](re/hle-opengl.md#uhi-89-glcopypixels)).
- **The Image records** ([gfx.inc](../gfx/gfx.inc) `DRAW_IMAGE`): [11] / [12] the stencil test as
  a Tri's (never the depth test), [18]'s logic op, [19] = 3 with no colour buffer, [22..24]
  blending, [25..26] the colour mask; raster.asm counts each new state in [6] (`img_gen`), and a
  record holds one.
- **Checked** (offline): probes im1 (OpenGL in gt3's state, IRIX 6.2), im2 (the same in bt2's, IRIX
  5.3) and im3 (IRIS GL in gt5's igl window), 16 cases each: blend functions and equations, logic
  ops, colour masks, the stencil test and the stencil an image writes, the alpha and depth tests,
  fog, the depth an image writes, and copies under blending, the stencil test, a logic op, a colour
  mask and `zbuffer`. venice JIT and venice HLE are within 26 / 4095 of GL's result in every slot,
  15 of it a byte's 12 bits (b << 4 against b x 4095 / 255) and the rest the blend's rounding
  ([re-tests.md](re-tests.md#injected-probes)).

### Edge-function primitives (XY_Point / XY_Line with 0x418E = 0 or 3)

`ed_load` / `edge` ([raster.asm:4627](../gfx/raster.asm#L4627)), then `edgerun.comp` / `raster.comp`
on the GPU; raster.c `prim` / `span`. Pineda edge functions (Akeley's paper, per Ty's notes); the
rule is FITTED to the X server's rectangles (ge.u `sub_FFEF9100`: E1 = ys + 0.5 - bottom,
E2 = ys + 0.5 - top, E3 = x0 + 0.5 - right, E4 = the width), spans (`sub_FFF000C8`: x, y, length,
integer edges, slopes 2 x length) and lines (`sub_FFEFE000`).

- **State:** start row ys and span x0..x1 from the word; E1, E2, E3 and E4 (0x0C, 0x0F, 0x12,
  0x40, bits 33:0 signed); slopes of E1-E3 (0x0D / 0x10 / 0x13: dE/dx 24:0, dE/dy 47:25, signed,
  same scale). The fourth edge is E3 + E4 with E3's slopes.
- **Scan direction:** x runs from x0 towards x1 (fx = -1 when x1 < x0), dx = 0 .. |x1 - x0|;
  rows from ys upward unless E3's slope (dE/dx if non-zero, else dE/dy) is negative (fy = -1).
  Pixel (x0 + fx dx, ys + fy dy). Fitted: all 937 X lines in a trace land between their
  endpoints (Ty's notes).
- **Inside:** E = E0 + dE/dx dx + dE/dy dy. A pixel is drawn when exactly one of E1, E2 is >= 0
  and exactly one of E3, E3 + E4 is >= 0: two bands, each between parallel edges.
- **Per row:** each band gives a dx interval: thresholds round(-a / b) (ceil when b > 0, floor
  when b < 0), in doubles in raster.c. `edgerun.comp` uses integer floor and ceiling division,
  which is exact and the same for the registers' ranges. An edge with no x dependence passes or
  empties the row. A primitive's rows are contiguous: the first empty row after a drawn one ends it.
- **Clip:** the scissor 0x45 / 0x4D and the screen.
- **Colour:** the colour planes (0x17 / 0x1A / 0x1D and their steps) through the fragment stage,
  with the rest of it ([below](#edge-primitives-fragments)); colour index as above.
- **Wide lines** are what the GEs' E1 / E2 band makes them: w pixels along the minor axis, rows for
  an x-major segment and columns for a y-major one, the ends cut along the minor axis (a
  parallelogram, GL's aliased wide line; hle-irisgl.md "Pixels": `linewidth(3)` drew three rows).
  CONFIRMED by SGI's image of newtoy's fat_tex_stip_line (width 20: parallelograms, not the
  rectangles of a device's wide lines; venice HLE draws the band, `gl.vert band`, and at width 1
  too: the device's own lines stepped a column or row away from the RE's at times, which XOR'd lines
  show). w is IRIS GL's width as sent, fractions too (E2 - E1 = 3.5 for gt5's igl `linewidthf(3.5)`:
  3 or 4 pixels a column), and OpenGL's rounded, int(w + 1/2), unless line smoothing is on (6.2's
  ge.u `sub_FFEC4F88`, CONFIRMED from its code; the point size alike). A width or size under 1/2 so
  is 0, and nothing is drawn (CONFIRMED by injection into 6.2's and 6.5.22's GEs, 2027-01-01). A
  line with |dx| = |dy| is x-major (E3 along x, its band rows: probe wl1, all four directions).
- **Ties:** where a band's side passes exactly through pixel centres (OpenGL's ends in their 1/16
  cells' middles make that rare but not impossible: probe wl5's 34), the side's E1 or E2 there is
  what the GEs computed, a few units of 2^-19 off zero either way (-7 to +12 in wl5; E1 = -4
  where the exact value is 0), so the GEs' rounding picks the pixel, not a rule (CONFIRMED from
  venice JIT's raster words, 2026-12-05). The exact values would draw the side whose E is 0
  (E >= 0). venice HLE takes the device's rule there
  ([re/hle-opengl.md](re/hle-opengl.md#pixels-the-vertex-grid-lines-points)).

Output: one `DRAW_EDGE` record. `edgerun.comp` finds the run of rows and `raster.comp` the pixels.

### Edge primitives' fragments

INFERRED 2026-12-04 (raster.c `prim` and `glyph` through `frag_begin` / `frag_px`; raster.asm
`edge`, `glyph`, `frag_need` and `frag_words`; raster.comp `frag`). An edge primitive's pixels, a
glyph's ([Glyphs](#glyphs-xy_point-in-the-glyph-mode)) and, an `XY_X` span's
([XY_X](#xy_x-masked-spans-irix-62s-text)) go through the triangles' fragment stage: the colour
planes, the texture through its environment, the alpha test, the stencil and depth tests, fog,
blending, the colour mask and the logic op, by the registers as they are when the primitive comes.

- **Planes:** every plane steps from the primitive's start pixel (x0, ys) in its scan's directions:
  a pixel n_x = fx (x - x0) and n_y = dy steps along, plane = start + DX n_x + DY n_y, a triangle's
  planes with c = fx and sg = fy. A glyph's directions are 1 and 1 (its rows go up, x rightwards).
- **What the GEs send** (CONFIRMED): a line comes with every plane a triangle has (colour, alpha,
  depth, texture), stepping its major axis alone (DxDX on an x-major line, DxDY on a y-major one,
  the other 0), so each line's ends come out at its vertices' values. By injection into click6's
  state (2026-12-02), a two-colour line: 0x15 = ffffffff5c33, 0x18 = a3cd; gt3's pushpop outline,
  red 4087.5 down to 7.5 over its 51 steps (the start pixel's centre 3/32 of a pixel inside the
  vertex), its depth from 0.75 to 0.5 of the range. Under IRIS GL's `subpixel(FALSE)` (gt5's igl
  `polymode`, 2026-12-05: its LINE triangle's three edges) each vertex's values fall 1/16 pixel past
  its snapped vertex the way the line runs (4095 at 67.0615, 963.0545 and 987.9427 for vertices
  snapped to 67, 963 and 988; [hle-irisgl.md](re/hle-irisgl.md#pixels-fill-lines-points)). The start
  pixel is off the line, so a channel at 0xFF there starts past 4095 (4267.72, 0x42AEE4 in the
  start's 23 bits) and `plane12` reads it as negative: the first pixel drawn is 0 in that channel.
  Whether the hardware wraps or saturates there is OPEN (SGI's newtoy images don't touch it). A
  smooth line's planes (OpenGL's LINE_SMOOTH, 2026-12-05, probe ln1: five lines each way, the raster
  words) step along the line too and are GL's interpolation taken half a pixel back towards the
  start: the start pixel's colour is GL's there less 0.5000 +- 0.0001 of a pixel's step, its depth
  within 1/10,000, so each vertex's values are reached half a pixel past it (the first pixel's
  channel at 0xFF then wraps as above). venice HLE's `gl.vert smooth_line` follows them
  ([re/hle-opengl.md](re/hle-opengl.md#pixels-the-vertex-grid-lines-points)). Under flat shading
  each segment comes in its end vertex's colour with no steps. A textured point (newtoy's
  round_pnts, live run nt1, `getest -t` with `GETEST_WORDS`) sends S and T (0x29, 0x2D) with zero
  steps (0x2A, 0x2B, 0x2E, 0x2F) and 0x25, 0x31 before its XY_Point: one texel.
- **Which tests apply:** GL's rule (every fragment goes through them all). From hardware images:
  SGI's fog_combo_mess has its lines fogged, tex_loop_blnd_2 its labels depth-tested; the rest
  (stencil, colour mask, alpha test on lines and points) is the GUESS that the hardware has one
  fragment stage for every primitive.
- **Smooth lines and points:** their coverage entry scales the fragment's alpha, for the alpha
  test, blending and the alpha planes ([Antialiasing](#antialiasing)).
- **The JIT's raster:** an Edge record carries a fragment block, a Tri's header and entries after
  its own (gfx.inc `DRAW_EDGE` flag 32), when the primitive does more than put its flat colour
  through the logic op (`frag_need`): shaded, a depth or stencil test, textured, fogged, blended,
  under a colour mask or the alpha test, or a test with no colour buffer. With no colour buffer and
  no test it draws nothing, as a triangle. raster.comp draws each of its pixels through the Tri's
  `frag`. Edge primitives, glyphs and `XY_X` groups set it up the same way: `frag_begin` (the
  planes from the start pixel in the scan's directions, the texture, `frag_need`), `frag_alloc`
  (the list's reference records, [The draw list](#the-draw-list), then the record's entries, the
  logic op in its header) and `frag_block` (the block's words). A triangle's fragments are its own
  entries: it takes `frag_alloc` alone.
- **The corpus's** edge primitives (X's lines and spans, 4Dwm's) and glyphs (171,620: the PROM's,
  X's, 4Dwm's, the textport's) have no steps, no test, texture, blending or fog: their flat colour
  (shadow62's frame lines write their depth).
- **Checked:** gfxview equals the model (regress; newtoy's ten tests, pixel for pixel). Against
  SGI's images (`tools/re/ntgold.py`, venice JIT; the drawing area's pixels more than 16 / 255 off):
  loop_fat_pnts' textured fat points all equal, fat_tex_stip_line 0.03%, tex_loop_blnd_2 (blended,
  fogged lines and labels) 0.40% (5.16% with glyphs flat), tex_combo_2_afun 0.03%, pat_grid 0.03%,
  round_pnts 0.79% ([Sharpen and detail](#sharpen-and-detail)). gt3 (ogl's tests against GL's
  results, [re-tests.md](re-tests.md)): varray's, pushpop's and clear_mask's lines as GL draws them,
  and drawdepth's depth image, which ge.u sends as edge-function spans with a depth
  ([re/hle-opengl.md](re/hle-opengl.md#uhi-8a-the-float-path)).

### The glyph rows as a stipple (XY_Line in the glyph mode)

INFERRED 2026-11-06 from one kind of drawing, X's fill of a rectangle with a stipple. It is an edge
primitive, scanned as above, that draws a pixel only where the glyph rows have its bit: row
(y + 0x4183) & 31, bit 31 - ((x + 0x4182) & 31), the rows as last loaded. A stipple leaves the
rows for the next primitive, as a glyph does (below).

A menu's disabled entry is drawn this way (4Dwm's `Restore` on a window that isn't minimized). For
each rectangle of the text's shape, X loads 32 rows of `55555555` / `AAAAAAAA` and draws value 2,
then loads the rows swapped and draws value 1: grey text in the popup planes, two passes with the
same word. Restore's row is 326 XY_Lines. In the whole of that session all 3,130 had all 32 rows
loaded just before them, so nothing tests whether the rows outlast a stipple, or what a stipple with
some rows missing does; the glyphs' rule is the GUESS.

IRIS GL's old-style polygons under `setpattern` draw their outlines this way (2026-12-02,
[hle-irisgl.md](re/hle-irisgl.md#old-style-polygons-ulo-52)): ge.u writes 0x418E = 2 before each
triangle, whose outline's lines follow it, so they are stippled by the pattern's rows ([Polygon
pattern](#polygon-pattern)). `setpattern` loaded those rows once, possibly long before, and a
polygon is several triangles and lines. So the rows outlast a line: INFERRED 2026-12-05 from ge.u's
code and SGI's man pages, which give old-style polygons the fill pattern. They outlast a glyph too
([Glyphs](#glyphs-xy_point-in-the-glyph-mode)). The corpus can't tell that from rows used up by a
line anywhere else: every stipple in 17 recorded sessions had all 32 rows loaded just before it, and
the glyphs that see more rows under this rule (3 in newtoy's session nt2f, 3 in dm1's, 37 in the
Crimson's recc3; the others' not counted) draw no pixel more: none in all 17 sessions (a model
counting them, 2026-12-05).

### XY_Poly: triangles

raster.asm `poly` / `tri_setup` / `tri_rows` / `tri_span` / `poly_fill`, raster.c `poly` /
`tri_setup` / `tri_rows` / `tri_span`, the same integer arithmetic. A triangle is drawn from its
edge functions ([Fill](#fill-from-the-edge-functions) below). The vertex decode that comes first
here (raster.c `poly_triangle`) serves `rerast --polys` and the injection checks, which compare it
with ge.u's vertex table. INFERRED from ge.u's setup (`sub_FFE74EE0`) by feeding the model triangles
of known geometry and reading its vertex table (0x3880 + 0x80 k, in `gemem.h`'s second fast access
region `GE_FAST_2_20K`, the models' "GEF RAM" window).

#### Setup decode

The `XY_Poly` word gives the start row y0 and x0. The slopes 0x0D / 0x10 / 0x13 are 1024 x the edge
vectors: e_j = (dE/dy / 1024, fy dE/dx / 1024), fy = +-1 not sent, with e1 = e2 + e3. The triangle
is P, Q = P + e2 (arrangement A) or P + e3 (B), R = P + e1. 0x0C, 0x0F, 0x12 are the edge functions
of e1 (through P), e2 (through Y1 = P for A, R for B) and e3 (through Q) at (x0 + 0.5, y0 + 0.5):

    E = sg dE/dy (yc - V.y) + c dE/dx (xc - V.x)
    sg = +1 (A) / -1 (B);  c = +1 when the span grows right (x0 even), -1 (x0 odd)

E2 and E3 give two linear equations for the triangle's position, solved by Cramer's rule. Of the
four arrangements (A/B x fy), the one kept (the last that fits) has x0's parity and puts the start
vertex S (R when fy > 0, else P) within a row of the start row and within x0 - 0.5 .. x0 + 1.5
(ge.u sets x0 to S - 0.5 cut to 2 pixels, plus 1 or 0 by the parity).

**Clipped starts (INFERRED, 2026-11-01).** When S is outside the window, ge.u starts at the
window's edge instead: backtrace's floor triangles past its window's right edge start at column
1039, those below its bottom at row 112 (x0 then the vertex's), ideas' tubes past the top at row
911. The raster has the window only as the scissor, which is the window itself (ideas: 240..1039
x 112..911) or one pixel inside it (backtrace's OpenGL: 241..1038 x 113..875), so the decode takes
the scissor's edge or one past it: y0 = cy0 - 1 / cy0 for S below, cy1 / cy1 + 1 above; x0 = cx1 /
cx1 + 1 for S to the right, cx0 - 1 / cx0 to the left (left: a GUESS by symmetry). An exact start
beats a clipped one (snapshot's icon label has both, the clipped one wrong), and a clipped start
must lie within the triangle's box, 1.5 pixels around (one of backtrace's floor halves had a
second fit wholly below the window: a hole).

**Scaled edges (INFERRED, 2026-11-01).** An edge's slopes can come 16 times too big or too small:
five of backtrace's XY_Polys (its fans past the window's left edge, the red and blue gaps Ty saw)
and twelve of buttonfly's close only as e1 = e2 + e3 / 16, e1 = (e2 + e3) / 16, e1 = e2 + 16 e3.
The edge functions come scaled alike, so the signs the raster tests are unchanged, but the
vertices the decode rebuilds from the edges need the true lengths. The decode tries the factors g /
16 per edge (g = 1, 16, 256; all 16 first, the ordinary case) whose edges close, g1 e1 = g2 e2 + g3
e3, with the start vertex deciding where the size is left open. Every XY_Poly in the corpus decodes.
Why ge.u scales them (precision for long or short edges?) isn't known.

**Evidence.** All 105 random triangles decode uniquely, exact in y and shape; FITTED on 83
triangles (2026-10-30), all exact in x and y once two i860 model bugs were fixed: the dual-op
adder reads register operands at the result precision, and the multiplier's depth is keyed on
the source precision. Lesson recorded in Ty's notes: a decoder fitted to model output can hide a
model bug as a register permutation. `polyinject.py` checks it: it replays a GL trace to its
first IRIS GL vertex packet (`GE_VERTEX_POLYGON`, 0x168), feeds n random triangles, and demands
every decoded triangle equal ge.u's own vertex table up to one translation (the window's place).

#### What the GE sends for a triangle

CONFIRMED 2026-12-26 where nothing else is said: read in 6.5.22's `fcg_ge.u` (0xFFE72960) and
measured on the words of recorded streams. The raster needs only the edges, the slopes and the
planes' values and steps; the rest is here to say what it is.

- **The order:** Thresh2, Thresh1, E1, E2, E3, DE1DLeap to DE3DLeap, E1Slope to E3Slope, the depth,
  the colours, the texture planes, and `XY_Poly` last, which starts the fill.
- **The number of words:** 16 flat, 20 flat with depth, 28 smooth with depth, 32 flat with depth and
  texture, 40 smooth with depth and texture, 44 when the texture has a third coordinate. A line
  takes 13 (X's), 21 flat with depth, 29 smooth with depth, 45 with a texture as well.
- **Which edge is which:** the vertices are sorted by window x (ties by y). E1 is always the edge
  across the triangle's whole width, and `XY_Poly`'s x0 and x1 are the first and the last column.
  The fill goes the way in which E1's dE/dx and dE/dy never have the same sign.
- **The leaps** (0x0E, 0x11, 0x14 and each plane's): the change over ten columns, which is one FG's
  way to its next pair of columns: 10 dE/dx + DYDLeap dE/dy. DYDLeap, E1's bits 47:34, is 0 for a
  triangle, and for a line the largest even number of rows it climbs in ten columns. The leaps
  don't depend on the number of RMs.
- **The thresholds:** Thresh1 has -dE/dy (bits 24:0) and -3 dE/dy (47:25) of E1, Thresh2 -2 dE/dy
  of E2 and of E3, less dE/dx where that has the other sign or dE/dy is 0. A margin is in them for
  smooth polygons and points, (|dE/dx| + |dE/dy|) / 2, and for lines, 0.002 of the sum. GUESS: with
  them the PG sees, without an addition, that the next rows cross an edge.

For a line E1 is the side the fill reaches first and E2 the other, E3 is the far end and E3 + E4 the
near one. The manual has this with figures: [Chapter 8](manual/08-tbus.md#triangles).

#### Fill from the edge functions

FITTED 2026-11-02. The raster needs no vertices. In the scan's steps from the start pixel,
nx = c (x - x0) and ny = sg (y - y0), each edge function is

    E = V + a nx + b ny

with V the value at the start pixel (0x0C / 0x0F / 0x12, 34-bit signed) and a, b the slope
register's bits 24:0 and 47:25, as the decode reads them (an edge's x16 scale is on V, a and b
alike, so its sign and its line hold). Fitted on run 3's 160,000 triangles that the vertex decode
handles: c follows x0's parity (exact), sg is the sign of E1's b (97.5%: E1 is the long edge the
start lies on, so the rows walk into the triangle; no triangle there has b = 0, which draws
nothing), and a pixel centre is inside when sg E1 > 0, sg E2 < 0, sg E3 < 0. On an edge (E = 0) it
is inside when the edge's inward gradient on the screen (that of t E, t the sign in the test) points
to -x, or straight down when it's level: the vertex fill's top-left rule, so of two triangles
sharing an edge exactly one takes the pixel (GUESS that the hardware's rule is the same; venice HLE
breaks its ties so, as SGI's images of newtoy have them: re-hle.md "GL draws"). On 3,000 sampled
triangles the edges cover the vertex fill's pixels to 95 in 1.67 million, all beside an edge, where
the vertices rebuilt in doubles were the approximate ones.

Each edge bounds a row's nx on one side, so a row is one span, found with floor divisions (exact).
The rows are the scissor's (clipped to the screen), narrowed to the triangle's: the edge lines'
pairwise crossings are its vertices whatever the x16 scales, computed in doubles and widened by a
row. In the emulator the triangle is one `DRAW_TRI` record: the box, the edge functions, the planes
and the modes. `raster.comp` tests each pixel of the box with the inequalities the floor divisions
solve (the same pixel set), then evaluates the planes there; a smooth polygon's pixels and alpha
are its count of samples ([Antialiasing](#antialiasing)). **Not modelled:** shading on lines.

Why: the vertex decode dropped every triangle it couldn't rebuild. flight's sky and near ground are
huge triangles clipped on two of the viewport's edges, their starts at its corners (the scissor is
the viewport clamped to the screen, 241..1279 x 399..910); every rebuild lay wholly outside the
scissor, so the sky was never painted ([re/demos.md](re/demos.md) issues 6 and 7). A strict test
without the tie rule cracked ideas3 and bt2 along shared edges (a diagonal line of 8 holes).

#### Colour (Gouraud)

INFERRED 2026-11-01 by feeding `ge.u` smooth-shaded triangles through the CP (`shademodel` u.lo 94
= 1, a `c4f` u.lo 1E before each `v2f` u.lo 0A) from ep's state, and fitting the registers to the
GE's vertex table (screen x, y at words 8-9, colour x 4095 at 24-27): 16 random triangles, every
value exact. `shadeinject.py` repeats the check on any RGB-mode GL trace (`build/re/ep4.mpgtrace`;
1000 random triangles, all within single precision of ge.u's setup, which computes on window
coordinates near 11,500 and reaches 24,000 colour units a pixel on slivers). Each of R, G, B is a
plane, the same form as the texture's S / T / W:

| Reg (R / G / B) | Holds |
|---|---|
| 0x17 / 0x1A / 0x1D (DxDLeap) | bits 47:25: the colour at the start pixel's centre (x0 + 0.5, y0 + 0.5), 10 fraction bits (the GE's float rounded to them, ties up: [hle-irisgl.md](re/hle-irisgl.md#the-colour-commands)), modulo 8192 (the start pixel can lie outside the triangle: -2540 arrives as 5651.6, 8892 as 700.3); bits 24:0: 10 x the x step (the leap; unused here) |
| 0x15 / 0x18 / 0x1B (DxDX) | 4096 x dC/dx along the scan's x direction c, 48-bit signed |
| 0x16 / 0x19 / 0x1C (DxDY) | 4096 x dC/dy along the row direction sg, 48-bit signed |

A pixel's colour is start x 4 + DX nx + DY ny, nx = c (x - x0), ny = sg (y - y0) (the steps an
incremental rasteriser takes from the start pixel), wrapped to 25 bits and read signed, >> 12,
clamped to 0 .. 4095. The wrap is the same modular arithmetic as the start field's; inside the
triangle the true value is 0 .. 4095, and what the rounding adds at its edges is less than 1 and is
cut off or clamped. A value of 4096 or more would come out as 0.
Rounding is a GUESS (truncated). A flat triangle has zero steps, so its colour is the start value's
integer part, as before. Reversing a triangle's winding gives the same words. In the colour-index
mode the index is the red channel's integer part, low 12 bits (GUESS; raster.c `poly`,
raster.comp), textured as R is ([Colour index mode](#colour-index-mode-guess)).

#### The colour of a pixel covered in part

A multisampled primitive ([Multisampling](#multisampling)) and a smooth polygon
([Antialiasing](#antialiasing)) draw pixels whose middle lies outside them. There a colour plane can
be past 4095 or below 0, and the arithmetic above reads a value just past 4095 as 0. The RE takes
such a pixel's colour at another place:

- CONFIRMED (Akeley's paper, section 2.4), for a triangle: the colour is the centre-most sample's if
  that sample is inside the triangle, else that of a sample inside it near the centroid of the part
  it covers, so that no colour wraps. The depth and the texture coordinates are the centre-most
  sample's in either case.
- INFERRED: the centre-most sample is the pixel's middle (a multisample pattern's place 0). The
  alpha goes with the colour: SGI's patent US 5,684,939, filed in 1993, takes red, green, blue and
  alpha at the centroid of the part covered, because the pixel's own point may give illegal values,
  but the depth at the pixel's own point. The fog goes with the texture. The part covered is the
  geometry's alone, before the alpha and sample masks: they need the fragment's alpha.
- GUESS: which sample is near the centroid. The models take one of those the coverage is made of
  (the pattern's 4, 8 or 16; a smooth polygon's 64): the covered one nearest the mean place of the
  covered ones, the first of equals. A multisampled line or point is treated as a triangle, and the
  value truncated as at the middle.

A smooth line or point has a coverage from its table and no samples; its colour is the middle's
(CONFIRMED for lines by SGI's gold frame ppep). raster.c `colour_at`; raster.comp `tri_cover`,
`ms_cover` and `ms_edge`.

With the middle's colour always, the brightest edge of a multisampled highlight gets yellow and
black hairlines. One frame of SGI's `ideas_ogl` shows the difference (16 samples, four RM4s, its
window as large as a screen of 1280 x 1024 has room for; the recording: build/vof/live/hair1, not in
git). Its polygons read 441,234 colour values for pixels with their middle outside: at the middle
2,214 of them are past 4095 and 897 below 0, at the samples that the rule takes none is (99 to
4095). 14,202 of the frame's pixels change, in their colour alone, and the hairlines are gone. The
choice of the sample matters little: with the first covered sample, the one nearest the middle or
the mean place itself, no more than 1,203 pixels are over 16 of 4095 from the rule's, and none over
144.

regress.py checks the rule on injected shapes with a channel at its greatest along their edges: "ms
colours" on multisampled triangles, blended ones and lines (no colour wraps), smoothinject.py's
`py_shade` on smooth polygons; raster.comp gives raster.c's planes there and on `ideas_ogl`'s frame
(its code run on the CPU, build/headless/nullicd/soft, not in git). SGI's six gold frames have no
such pixels.

### Polygon pattern

INFERRED 2026-11-01 by injecting IRIS GL's `setpattern` from ep4's state.
- **What setpattern sends:** `u.hi 7B` with 32 words (the 16 x 16 `defpattern` mask expanded to
  32 x 32 rows) and `u.hi 7A` = 1.
- **What the GE writes:** the rows into the glyph rows 0x4140-0x415F, 0x4182 / 0x4183 = -xorg & 31,
  -yorg & 31 (the window's raster origin, p.hi 1D), and 0x418E = 3. `setpattern(0)` writes 0x418E =
  0 before the next draw. CONFIRMED 2026-12-01 by injection (a window validation, p.hi 1D, at (5, 9)
  and at (27, 17), then the pattern: 0x4182 / 0x4183 = 27 / 23 and 5 / 15), for OpenGL's
  glPolygonStipple (u.lo B3) too; ep4's window sits at (0, 0), where the rule was first fitted, so
  0 / 0 there.
- **Drawing:** with 0x418E = 3, a triangle's pixel is drawn only where the pattern has its bit, by
  the glyphs' rule: row (y + 0x4183) & 31, bit 31 - ((x + 0x4182) & 31), so the pattern is anchored
  to the window's lower left. It is tested before the stencil and depth tests, as GL's polygon
  stipple is. SGI's image of newtoy's pat_grid (its window at (0, -1): 0x4183 = 1) has its dots
  where this rule puts them (venice HLE's 98.5% of the drawing area equal).
- **Points and lines:** 0x418E = 3 patterns triangles alone. An `XY_Point` or `XY_Line` under it is
  an edge primitive, drawn whole, not a glyph or a line stippled by the rows. INFERRED 2026-12-04
  from SGI's images: newtoy's round_pnts and pat_grid draw their points and lines with the pattern
  on, and SGI's images show them solid. GL's polygon stipple patterns polygons alone too, and ge.u
  writes 2 before an old-style polygon's triangles and outline when it wants its lines patterned as
  well (the next item). pat_grid is 99.97% equal to SGI's image, and round_pnts' textured points are
  drawn (raster.c `glyph_mode`, raster.asm's dispatch).
- **Old-style polygons** (IRIS GL u.lo 52, `rectf`, `polf` and the rest): INFERRED 2026-12-05. ge.u
  writes 0x418E = 2 before each triangle, then the triangle, its outline's lines and 3 again (its
  stores, GE by GE, in igl's ci_pattern and a probe in RGB mode: 2, triangle, line, line, 3). The
  docs had this as 3 before the triangles and 2 before the lines, read off the merged raster stream,
  where one triangle's closing 3 and the next one's 2 sit back to back. So the triangles are drawn
  in the glyph mode. SGI's polf(3G) and rectf(3G) pages list the fill pattern among the properties
  that apply to these polygons, so the glyph mode patterns a triangle too, by the same rows, and the
  lines are stippled by them ([above](#the-glyph-rows-as-a-stipple-xy_line-in-the-glyph-mode)).
  Everywhere else the corpus never patterns a triangle in the glyph mode. Each boot draws about 1.34
  million triangles in it (1,341,531 in every 4D/480 session, after the textport's glyphs), and X
  draws runs of XY_Polys that write no pixel after its stipples. Those either come after a glyph
  with no rows loaded since, or draw nothing (17 recorded sessions scanned, 2026-12-05). The rule
  that fits all of it: a triangle in the glyph mode is patterned when rows have been loaded since
  the last glyph (GUESS: by all 32 rows, as under 3, whichever were loaded). Since glyphs keep their
  rows (2026-12-07, [Glyphs](#glyphs-xy_point-in-the-glyph-mode)) this is a flag of its own
  (raster.c `R.rowfresh`, raster.asm `rowfresh`), which a row's load sets and a glyph clears.
  Patterning a triangle in the glyph mode by any rows loaded so far changes nothing recorded either:
  no stream on disk has a triangle that tells the two apart (2026-12-07; only gt5 and gt6 draw any
  in the glyph mode, two each). raster.c `poly`, raster.asm `tri_pat`. igl's ci_pattern (gt5) is the
  only such drawing in a recording.
- **Where:** [raster.c](../tools/re/repipe/raster.c) `poly`, and `glyph_mode` for points and
  lines. In the emulator, a patterned triangle's Tri record carries the 32 rows (gfx.inc).
- **Seen in:** ideas' shadow, `setpattern(HALFTONE)` with 0x5555 / 0xAAAA rows.
- **Checked:** [patinject.py](../tools/re/patinject.py), a halftone and a diagonal, with gfxview
  equal to the model.
- **Also seen in:** newton's model shadow (`setpattern(HALFTONE)`, `zwritemask(0)`), from the
  sgidemos archive ([re/demos.md](re/demos.md)).

### Line stipple

IRIS GL's `setlinestyle` / `deflinestyle` / `lsrepeat` on `XY_Line` edge primitives. INFERRED
from what ge.u sends (probes injected into ep4's state, `repipe --inject`); nothing has been
compared with hardware.

- **What the commands send:** `setlinestyle` is u.hi 78, 2 words (word 1 = the 16-bit pattern; word
  0 goes only to the CP: its register 0x0A, which keeps a patterned line strip in one piece);
  `lsrepeat` is u.hi 79, 1 word (the factor). The GE writes LineStp1 (0x42) = the pattern and
  LineStpCtl (0x4C) = -repeat << 3 | 6. For the solid pattern 0xFFFF it writes LineStpCtl = 0x7FC
  instead (bit 1 clear) and no pattern. The X server and newton leave 0x7FC too. So bit 1 is the
  stipple's on bit.
- **Per segment:** before each `XY_Line` of a stippled polyline the GE writes StippleInit (0x51):
  index [11:8] = (n / repeat) & 15 and count [7:0] = n % repeat - repeat, where n is the pixels
  the polyline's earlier segments used (each segment's major-axis length at the GE's own
  precision). That is the counter's state at the segment's first pixel.
  - FITTED: one n per segment gives every repeat's StippleInit (repeats 1, 2, 3, 7 in one probe;
    1, 2, 3 in [lsinject.py](../tools/re/lsinject.py)).
  - n stays within 2 pixels of the lengths between the `XY_Line` words' starts.
  - A fresh line starts at 0x0FF or 0xFFF. 0xFFF is n = -1: the first pixel uses bit 15.
- **Where pixels start:** the `XY_Line` word's (x0, ys) is always the segment's first vertex, in
  all eight octants (probed both ways round); a wide line's is its band's corner, at the vertex's
  major coordinate.
- **Drawing:** pixel (x0 + fx dx, ys + fy dy) is i steps along the segment's major axis, dx on an
  x-major segment and dy on a y-major one (E3 along x or y; a smooth line's E3, along the line,
  changes more with the major axis), and takes bit (index + (count + repeat + i) / repeat) & 15 of
  the pattern. It is drawn only if that bit is set, so every pixel of a wide line's column (x-major)
  or row (y-major) takes one bit. Low bit first: SGI's page of glLineStipple says that bit zero is
  used first, and the GEs pass the pattern on as it comes (INFERRED; OpenGL kept IRIS GL's order).
  The count along the major axis is CONFIRMED by SGI's image of newtoy's fat_tex_stip_line
  (2026-12-05: its 20-pixel bands' dashes end straight across, where i = max(dx, dy) would cut them
  on the diagonal from the band's corner; 0.03% of the drawing is more than 16 / 255 off SGI's in
  the JIT and the model). It also gives the first pixel drawn the count N in every case, as ge.u's
  StippleInit intends (next bullets), where max(dx, dy) gave a near-45-degree line's N + 1 (gt6's
  GLperf prim 20).
- **Not used:** Stipple1 / Stipple2 (0x4F / 0x50) hold how far the stipple's counter moves in 1, 2,
  8 and 16 pixels and in 10, 20 and 40 columns (a leap on one, two and four boards): the remainders
  and the quotients of the division by the repeat count (CONFIRMED 2027-01-01 from 6.5.22's
  `sub_FFEA6EB8` and `sub_FFE93540`). LineStp2 (0x43) and StpBackground (0x44) are not written by
  the IRIS GL commands; the X server writes 0x42-0x44 with zero low bits.
- **Where:** [raster.c](../tools/re/repipe/raster.c) `prim`; in the emulator the Edge record carries
  the stipple's state ([14] the pattern, [15] the index, [16] count + repeat, [20] the repeat, and
  flag 64 for a y-major line: gfx.inc) and `raster.comp` tests each pixel.
- **Checked:** lsinject.py, a four-segment polyline in four styles (0x3333 x1 and x3, 0x0101 x2,
  0x00FF x1). The drawn pixels are exactly the pixels of the segments drawn alone whose bit is
  set, and gfxview equals the model.
- **The count: the first pixel drawn takes it** (FITTED 2026-12-02 to every StippleInit of the
  probes: IRIS GL's move / draw, `bgnline`, `bgnclosedline` and random polylines injected into ep4's
  state, `repipe --inject` and `RERAST_REGLOG`, each segment's drawn pixels found from its E3 / E4).
  StippleInit holds N - d, where N is the line's running count and d is 1 when the pixel at the
  `XY_Line` word's (x0, ys) isn't drawn (the segment's start lies past its centre), else 0. So with
  the rule above the first pixel a segment draws takes N. N is 0 at each line's start: each `draw`
  (after a move or not), each `bgnline` / `bgnclosedline`, each triangle's edges in an outline
  (below). Through a line's segments it goes on by:
  - `subpixel(TRUE)`: the pixels the segment draws (30 of 30 random segments; the rounded length
    fitted 21);
  - `subpixel(FALSE)`: the distance between its end pixels (the pixels drawn less 1: both end
    pixels are drawn, the shared one counted once; 30 of 30);
  - a smooth line (`linesmooth`, width 3) on the 1/16 grid: one less than a thin line's count (14 of
    15 segments), an outline's smooth edge too.

  A smooth or multisampled line begins a little before its first vertex. Those pixels have i below 0
  and take the pattern's last bits.
- **An outline** (polygon mode LINE, `polymode` LINE and HOLLOW) is no one line: each triangle of
  the fan about the clipped polygon's first vertex counts for itself, from 0 at the first of its
  edges that is shown and on over the others that are, in the order 0→1, 1→2, 2→0; a hidden edge
  neither counts nor restarts. So edge i of c corners belongs to the fan's triangle clamp(i, 1, c -
  2), and a quad is (v3, v0, v1) and (v1, v2, v3) (CONFIRMED by injection into 5.3's and 6.2's GEs
  for both libraries, 2027-01-01: probes hol4, py1 and py2). gl.vert `pm_count`.

- **subpixel(FALSE)** (u.hi 3A = 0): the GEs put each vertex at its pixel's centre (the 1/16 grid's
  rule a pixel wide: a vertex on a pixel's edge, or less than 1/2048 pixel past it, goes to the
  pixel below it), and set a line's E3 / E4 a little outside both centres, so both end pixels draw
  (14 ends measured). Not probed: what it does to polygons' edges.
- `resetls` (u.hi 3D = 1) changed nothing probed.
- **On the hardware:** SGI's images of newtoy's tests with `setlinestyle` (tex_combo_2_afun and
  tex_loop_blnd_2: coarse dashes on the cylinders' lines, the second's smooth and 3 wide;
  fat_tex_stip_line: a polymode LINE tmesh 20 pixels wide under `subpixel(FALSE)`) agree with the
  rule above: venice HLE drawing it came closer to all three (below).
- **venice HLE** (2026-12-01/02; [re-hle.md](re-hle.md)): the pattern and the repeat from u.hi 78 /
  79 (OpenGL: glLineStipple, u.lo 9E, and LINE_STIPPLE). `hlegl.asm ls_seg` counts N as the GEs do:
  both ends on the RE's grid (or at pixel centres under `subpixel(FALSE)`: the record's flag
  0x8000), from 0 at each line, each draw and (OpenGL) each glBegin and GL_LINES segment. `gl.vert
  ls_px` finds the first pixel drawn (under `subpixel(FALSE)` the first vertex's own pixel, which
  both end pixels are: gt5's igl linestyle); `gl.frag` takes the RE's rule, i the steps along the
  major axis from that pixel (`gl.vert ls_d`; gt6's GLperf prim 21, 30 pixels past 16 / 4095 against
  venice JIT, all ties; probe ws1). Under `subpixel(FALSE)` `gl.vert snap` centres the vertices and
  `nudge` moves a line's ends out, so both end pixels draw.
  - Injected through the JIT (the GEs' own ucode) and the HLE in ep4's state: thin move / draw lines
    match on all 328 stippled pixels, polylines on 654 of 655; under `subpixel(FALSE)` 330 / 330 and
    653 / 655; smooth width-3 lines 1302 / 1311 and 2587 / 2602. The rest are single pixels that
    Vulkan's line rasterization places differently.
  - SGI's images (`tools/re/ntgold.py --hle`, the share of the drawing area more than 16 / 255 off):
    fat_tex_stip_line 1.26 -> 0.39%, tex_combo_2_afun 1.53 -> 1.37%, tex_loop_blnd_2 6.52 -> 5.28%
    (the rest of it is its labels); with the count along the major axis (2026-12-05, nt2f's trace)
    fat_tex_stip_line 0.33 -> 0.07%.

### Antialiasing

Smooth lines, points and polygons are modelled, in both modes. The JIT's raster: raster.c `prim`
(lines, points) and `tri_cover` (polygons), raster.asm `ed_smooth` and the Tri's flag 0x1000,
raster.comp. Venice HLE: hlegl.asm `sm_block` and kinds 5-7, gl.vert `smooth_line` / `smooth_point`
/ `smooth_tri`, gl.frag ([re-hle.md](re-hle.md#smooth-lines-points-and-polygons)). Multisampling
needs medium or large pixels: [Multisampling](#multisampling).

- **The method** (CONFIRMED: Akeley's SIGGRAPH '93 paper, section 3.1). Points and lines use
  *alpha antialiasing*: "subpixel and line-slope indexed tables" give each fragment a coverage
  from 0.0 to 1.0 that scales its alpha, and pixel blending mixes it into the colour buffer, so a
  program draws them with blending on (IRIS GL's `blendfunction(BF_SA, BF_MSA)`). A polygon's
  coverage is the count of 1s in the full 8 x 8 coverage mask, and fragments are made for the
  pixels it covers in part as well as whole (section 2.3). Multisampling, 4, 8 or 16 samples a
  pixel chosen from a regular 8 x 8 grid, is the other technique (u.hi 44; every trace at 1280 x
  1024 turns it off: [Multisampling](#multisampling)).
- **Turning it on** (CONFIRMED by injection, ge.u 5.3: [smoothinject.py](../tools/re/smoothinject.py),
  [aainject.py](../tools/re/aainject.py)). COVGCtl (0x46) has a 2-bit field for each kind of
  primitive: points in bits 1:0, lines 3:2, polygons 5:4. 0 is aliased, 1 alpha antialiasing, 2
  and 3 multisampling (below).
  - Lines: IRIS GL's `linesmooth` (u.hi 59, SGI's `cp_linesmooth`) with any word but 0 sets COVGCtl
    to 4 and MaskSel1-4 (0x47, 0x4E, 0x52, 0x53) to 0; 0 sets COVGCtl to 0. ge.u stores the word as
    it comes: exactly 1 (`SML_ON`) is the box filter below, every other value the smoother
    (`SML_SMOOTHER` 2, and 3-7: `SML_END_CORRECT`, 4, changes nothing the GEs send). OpenGL's
    `glEnable(GL_LINE_SMOOTH)` (u.lo 98 {0x0B20}) is the box filter, or the smoother under
    `glHint(GL_LINE_SMOOTH_HINT, GL_NICEST)` (u.lo BF {0x0C52, 0x1102}); a hint changed while it
    is on reloads the table (injected into bt2's context).
  - Points: `pntsmooth` (u.hi 5A) sets COVGCtl to 1, with `SMP_ON` (exactly 1) the box filter and
    any other value the smoother, as for lines. OpenGL's `POINT_SMOOTH` (0x0B10) the same way, its
    hint `POINT_SMOOTH_HINT` (0x0C51).
  - Polygons: `polysmooth` (u.hi 5B) sets COVGCtl to 0x10; `PYSM_SHRINK` (2) sends exactly what
    `PYSM_ON` does. OpenGL's `POLYGON_SMOOTH` (u.lo 98 / 99 {0x0B41}) sends the same; its hint
    (u.lo BF {0x0C53}) changes nothing (injected into bt2's context: DONT_CARE, NICEST, FASTEST).
  - SGI's `linesmooth.gef` test stream writes COVGCtl = 0x2A, 2 in each field, as multisampling does.
- **The line table** (CONFIRMED: ge.u's code, read in IDA in 918's ge.u, `sub_FFED3E38` the width's
  state, `sub_FFED4EB8` the table, `sub_FFED4BA0` an entry; every table 5.3's GEs sent, both modes,
  widths 0.5 to 16, reproduced to the bit by smoothinject.py's `ge_table`, which hlegl.asm's
  `sm_block` also is). On a change of mode to one that smooths, and of the line width while it
  does, the GEs load 64 coverages into passthrough 0x4100-0x413F: entry k in byte k & 3 of word
  0x4120 + (k >> 3) 4 + ((k >> 2) & 1), the other words 0. With w the line width (as given: not
  rounded while smoothing), S = (w + 1) / 2 for `SML_ON` and w / 2 + 1 for the smoother (under
  w = 1: 1 and 1.5) and HW = max((w - 1) / 2, 0), entry k is for the distance a = S t from the
  line's middle, t = (k + 1/2) / 64, v = a - HW:
  - `SML_ON`: 1 - max(v, 0): the box filter, a line w wide convolved with a 1-pixel box;
  - the smoother, a smooth step over 2 pixels, from 1 at v = -1/2 to 0 at v = 3/2: 1 below -1/2;
    p + q ((q / 2 - 1) q^2 + 1) = 1 - q^3 + q^4 / 2 with q = v + 1/2, p = 1/2 - v, up to v = 1/2;
    1/2 - u ((u / 2 - 1) u^2 + 1) = 1/2 - u + u^3 - u^4 / 2 with u = v - 1/2 after (the two pieces
    meet at 1/2 with slope -1, and flatten at both ends); where p > 2 HW (widths under 2) the first
    piece is 1/2 - a - HW (3/2 - 2 a + HW / 4 + a HW + HW^2) + q ((q / 2 - 1) q^2 + 1) + 2 HW,
    which is the same at HW = 0;
  - times w when w < 1; the byte is trunc(256 r), 255 at most. Single and double steps as the GE's.
  `SML_ON` at width 1 is the straight ramp 254, 250 .. 2; at 3, 255 to entry 31, then 252 down.
- **The point table** (CONFIRMED: 918's ge.u, `sub_FFED5440` the table, `sub_FFED5060` an entry;
  every table 5.3's GEs sent, both modes, sizes 0.5 to 12, reproduced by smoothinject.py's
  `ge_pt_table`). On a change of mode to one that smooths, and of the point size while it does,
  the GEs load a 16 x 16 grid of coverages into the same 64 words: entry (i, j) for the distances
  (x, y) = ((i + 1/2) / 16, (j + 1/2) / 16) of S from the middle (S and HW as a line's, from the
  size), in byte i & 3 of word 4 j + (i >> 2), every word but the line table's (j >= 8 and i < 8,
  whose words keep what they hold). With ax = S x and ay = S y:
  - `SMP_ON`: a separable box filter (a square point): each of ax, ay less HW (0 below HW), then
    r = ((1 - ax) - ay) + ax ay;
  - the smoother: the line's smooth step over the radius d = sqrt(ax^2 + ay^2) (a round point),
    0 where d - HW >= 3/2;
  - the byte as a line's.
- **The band and the square** (CONFIRMED by injection: smoothinject.py's band check, aainject.py).
  A smooth line's E1 and E2 are 2 units apart with slopes of length 1 / S: the band between them
  is 2 S pixels across, centred on the line, and (E1 + E2) / 2 runs from -1 to 1 over it. E3 and
  E3 + E4 bound its length: the segment's plus half a pixel at each end (E3's slope a unit vector
  along the line; a plain line's is a 1-pixel row or column band). A smooth point's E1 / E2 bound
  the rows and E3 / E3 + E4 the columns of a square 2 S pixels across, each pair 2 units apart, so
  (E1 + E2) / 2 and (E3 + E3 + E4) / 2 run from -1 to 1 over it. The thresholds Thresh1 / Thresh2
  change with the edges; the model doesn't need them.
- **A line's or point's coverage** (the index INFERRED from the tables' layouts and the bands, and
  CONFIRMED against the hardware below for lines, `SML_ON` at width 3, and points, `SMP_ON` at size
  20; the scale and the ends CONFIRMED 2026-12-26 by SGI's frames, below).
  A pixel inside a line's band takes entry min(floor(|E1 + E2| / 2 x 64), 63). A pixel inside a
  point's square takes entry (min(floor(16 |E3 + E3 + E4| / 2), 15),
  min(floor(16 |E1 + E2| / 2), 15)), the two swapped where they would fall in the line table's
  quarter (j >= 8 and i < 8: both filters are symmetric in x and y).
  - **The scale:** the entry counts in 7 bits, rounded, c = (entry + 1) >> 1: 255 is 128, full
    coverage, as the wide lines' middle has it, and 254 is 127. The fragment's alpha (the A plane's
    start, 0x20: lines and points are flat in the model) becomes alpha x c / 128, truncated.
  - **A line's ends:** within a pixel of an end of the band, which lies half a pixel past the vertex,
    c is first multiplied by the distance to that end and truncated, c x m / 32. m is the distance in
    32nds of a pixel, abs(E >> 14) of E3 (the end the scan goes to) or E3 + E4 (the end it starts
    at): rounded down where the edge's value is positive, up where it is negative. The GEs' values
    are positive at a line's lower end on the screen and negative at its upper one, at a horizontal
    line's first vertex positive and at its second negative (all 29,730 end pixels in three
    recordings). So a line's last pixel, with its centre on the vertex, has half the coverage.
    GUESS: where a line is so short that a pixel is near both ends, the smaller m alone.

  The pixel is blended by the blend program ([Blending](#blending)). With blending off the band or
  square is drawn as it is, the coverage in the alpha planes alone (CONFIRMED by SGI's gold frame
  ppep: [Destination alpha](#destination-alpha)). Not modelled on lines and points (as on plain
  ones): the depth and alpha tests, shading.
- **In colour index** the coverage takes the place of the index's lowest four bits, so that a
  program that puts a ramp of 16 entries into its colour map has the line fade into the background.
  CONFIRMED for lines and points by SGI's manual pages linesmooth(3G) and pntsmooth(3G); the GEs
  send the same COVGCtl and tables as in RGB and nothing else (CONFIRMED by injection, 6.2,
  2027-01-01), so the raster does it. That the four bits are the coverage in sixteenths, truncated,
  and 15 for all of it is a GUESS. A smooth polygon's are the same (INFERRED from OpenGL's text;
  SGI's page has `polysmooth` for RGB alone). In the overlay, underlay and popup planes, whose
  indexes are shorter, OPEN: the models draw the whole band.
- **Polygon modes:** the edges and corners are smoothed as lines and points are, in both libraries
  (CONFIRMED by injection, 6.2, 2027-01-01: probes py1, py2; IRIX 6.2's GLperf, whose prim 33 leaves
  POINT_SMOOTH on, draws such corners: probe pp1). [re-hle.md](re-hle.md#polygon-modes).
- **On an entry's edge.** On the RE's grid a pixel's distance from a line is often exactly an
  entry's edge (the smoother at width 1, S = 1.5: distances m / 32, entries 3 / 128 apart, so one m
  in three). There the slopes of E1 and E2 decide, which are whole units of 2^-19 (CONFIRMED by the
  registers of IRIX 6.2's GEs, 2027-01-01). For S = 1, 2 and 4 they are exact, and the pixel takes
  the entry past the edge on either side. Else they are a part of a unit off, 349525 and -349526 for
  1 / 1.5: a pixel on the line's right takes the entry past the edge, one on its left the one before
  it, and the other way about on a line that goes straight to the left, which is scanned upwards
  too; a point's left and lower side take the one past it. A distance from a line's end that is a
  whole number of 32nds stays so on a line along x or y, and falls short of it on a diagonal one.
  venice HLE has these rules in gl.frag; at S = 2.5, whose slopes round otherwise, it stays an entry
  off on a line straight up.
- **Polygons** (the edges CONFIRMED by injection, 2026-12-01: ep4's state for IRIS GL, bt2's for
  OpenGL). ge.u sends the plain triangle's edges scaled so that each one's larger slope part is
  exactly 1 (2^19), E then a distance along x or y, from a start pixel up to two pixels further out
  (its x parity, which is the scan's direction, kept); at that pixel each edge is the plain one
  times the scale to within a 1/1000 unit. Nothing else changes: no table, the colour, depth and
  texture planes the plain triangle's. The raster makes the mask itself (Akeley); how is GUESS, the
  model's: the mask point-sampled (the paper's default for multisampling: a sample is in when it
  lies inside, a sample on an edge as a plain triangle's pixel centre), its 64 samples the middles
  of the grid's cells, (2 i + 1) / 16 of the pixel in x and y. A pixel with any sample inside is
  drawn; its alpha (after the texel's) is alpha x count / 64, truncated (GUESS), before the alpha
  test and the blending; with blending off it is drawn whole, so the polygon grows by its edge
  pixels. The depth and the texture are taken at the pixel's centre, inside the polygon or not, the
  colour and the alpha at a covered sample where the centre is outside ([The colour of a pixel
  covered in part](#the-colour-of-a-pixel-covered-in-part)). raster.c `tri_cover`, raster.comp (the
  Tri's flag 0x1000; its box's rows reach a row past the vertices, which every such pixel is
  within); venice HLE grows each triangle (gl.vert `smooth_tri`: each edge moved out by 9/16 (|nx| +
  |ny|), past the farthest sample's reach) and counts the samples from the vertices on the RE's
  grid in exact integers (gl.frag `tri_cover`). A triangle with a vertex at or behind the eye is
  drawn plain by venice HLE.
- **Polygons under linesmooth draw as polygons** (INFERRED): COVGCtl 4 leaves a triangle's registers
  as they are (the edges aren't normalised as a smooth line's are, so the table has no distance to
  be indexed by), and the line field (bits 3:2) is the lines'. So skyfly, the only program seen to
  draw with `linesmooth` on (td_sf, hle6, recc1), shows no antialiasing: its paper planes' second
  pass, under `blendfunction(BF_SA, BF_MSA)`, `linesmooth(SML_SMOOTHER)` and
  `polymode(PYM_LINE_FAST)`, reaches the raster as the plane's triangles, which **ge.u sends as it
  sends `PYM_FILL`'s, word for word** (CONFIRMED by injection, 2026-12-01: a triangle and a tmesh at
  ep4's 500th and last polygons, with and without linesmooth), with alpha 1: the planes filled
  again. rec8 and recc2 only switch linesmooth on and straight off with nothing drawn between.
- **Multisampling: not at 1280 x 1024 on one RM** (CONFIRMED from Akeley's paper, section 2.5). Each
  Image Engine holds 4K, 8K or 16K pixels, and "the 16K partition cannot be used to support
  multisample antialiasing": "a single raster board system supports 16-sample antialiasing at 640 x
  512 resolution or aliased rendering at 1280 x 1024". One RM4 at 1280 x 1024 is 16K pixels for each
  of the 80 Image Engines; a smaller format (`--vof`, medium or large pixels) has it, which the
  models multisample ([Multisampling](#multisampling)). What the GEs send (injected, 2026-12-01,
  ep4's state): u.hi 44 (`cp_multisample`, OpenGL's `__venice_config`, 7 words; the corpus's `0 0 2
  1.0 0 0x20 8`, off) with word 0 = 1 sets COVGCtl to 0x2A, and with word 1 = 1 too to 0x3F; either
  way every triangle's edges come scaled as `polysmooth`'s. INFERRED: word 1 is IRIS GL's `mssample`
  (`MSS_POINT` 0, `MSS_AREA` 1), so a field of 2 is the point-sampled mask and 3 the area-sampled
  one (Akeley: point and area sampling, selectable per primitive). u.hi 44 also writes MaskSel1-4
  (the samples' places, which `mspattern` / `glSamplePatternSGIS`, u.hi 45, changes), passthroughs
  0x4160-0x4167 (the alpha-to-mask table) and 0x4180-0x4181 (the sample masks; both INFERRED
  2026-12-07, [Multisampling](#multisampling)) and the pixel layout (0x8005: [Which
  words](#depth-z)'s "multisample words"). Two or four RM4s have it at 1280 x 1024 (`--rms`: eight
  samples a pixel on two, 16 on four; [Tiles, pixel sizes and the RM
  count](#tiles-pixel-sizes-and-the-rm-count)).
- **Against the hardware: smooth lines and points CONFIRMED** (2026-12-01, Ty: "Yes, run it live",
  then "Yes, JIT run"). Lines first: newtoy's `tex_loop_blnd_2` drawn by venice JIT (live run nt3,
  the test alone, the first readback of its own newtoy process) against SGI's image of it, newtoy's
  own saved image (`/usr/tmp/tex_loop_blnd_2.img`) against SGI's directly. On its 219 marks standing
  alone on the white clear (dashes of the coarsely stippled smooth lines of width 3, `SML_ON`, and
  small smooth points), each pixel's darkening of white over its mark's darkest pixel's
  (`build/re/hle/live/nt1/dashprof.py`) is the hardware's within one step of 16 / 255 on 9,931 of
  10,356 pixels, rows such as 0.93 1.00 1.00 0.23 / 0.61 1.00 1.00 0.54 in both; the rest are vertex
  labels' glyphs crossing a mark, whose colour differs (they darken white by 251 here, 115 on the
  hardware), the smooth pixels beside them still the hardware's relative to their own core. So the
  line table's indexing holds for `SML_ON` at width 3, its scale to that step (alpha x entry / 255
  then), and the JIT's line stipple with them. Points, from venice HLE's nt1 (the run below): SGI's
  diagnostics have reference images rendered by a RealityEngine of two tests that smooth
  ([inventory](re-raster-inventory.md#reference-results)): `round_pnts` (pntsmooth on, points of
  size 20 under BF_SA / BF_MSA, a decal texture, lit, the alpha test != 0) and `tex_loop_blnd_2`
  (pntsmooth and linesmooth on, size 3, line stipple and fog too), in `/usr/diags/RE/gold/CRC_1`,
  their settings in `/usr/diags/RE/param`. The live run nt1 ([re-hle.md](re-hle.md#results-live))
  ran all ten of newtoy's tests as SGI's `newtoy_crc` does (`newtoy -d /usr/diags/RE/param -f -c
  /usr/diags/RE/gold/CRC_1`) and recorded its trace; venice HLE's frame at each of newtoy's ten
  readbacks (the trace cut there, replayed, drawn: `build/re/hle/live/nt1/ntcut.py`) was compared
  with SGI's image, image row r being raster row 1023 - r and a pixel the 12-bit colour >> 4. The
  default test matches on 99.81% of its drawing area, the rest within 1. On round_pnts' 114 isolated
  points, each pixel's darkening of the white clear over its point's interior darkening, which is
  its coverage whatever the point's colour (`ptprof.py`), is the hardware's within one step of 16 /
  255 on 57,384 of 57,615 edge pixels (0.33, then 0.98, at every edge, in both): the point table's
  indexing holds for `SMP_ON` at size 20, and its scale to that step. 182 pixels are a point at the
  screen's top row, which the hardware leaves undrawn and the HLE draws. No test has other sizes or
  smoothers, or smooths polygons. round_pnts' frame is within 4 / 255 of SGI's on 99% of its drawing
  area. SGI's images hold each test's own drawing under the previous test's panel (newtoy draws the
  panel after reading back). newtoy's CRC lines are its own CRC of a DMA read of its window, not the
  RMs' (`compute_crc`: [re-hle.md](re-hle.md#reads-by-dma)).
- **Against the hardware: the scale and the ends CONFIRMED** (2026-12-26, on the CPU: the model drew
  the streams of venice JIT's GEs, which SGI's pictures were compared with).
  - *Unblended.* SGI's gold frame ppep ([re-tests.md](re-tests.md#sgis-gold-frames)) has smooth
    lines of alpha 1 drawn with blending off, so their alpha planes hold the coverage itself: 253,
    249 .. 1 of 255 for the entries 254, 250 .. 2, which is 4095 x c / 128 with c = 127, 125 .. 1.
    Of the 511 pixels within a pixel of a line's end 489 have exactly the alpha that the ends' rule
    gives; the other 22 were drawn over by something else. The model's alpha is SGI's on all but 72
    of the frame's 1,310,720 pixels, and 66 of its 80 sums are SGI's. OPEN: those 72 are one table
    entry off, 4 / 255 (one of them two).
  - *Blended.* Alpha x entry / 256, truncated, would give the same bytes there. Newtoy's `round_pnts`
    and `tex_loop_blnd_2` tell the two rules apart: where they make different colours, SGI's image has
    the 7 bits' on 1,637 components and the 8 bits' on 425, and on 2,202 and 459; 7 bits cut instead
    of rounded (entry >> 1) lose as clearly, 594 against 4,713 and 211 against 1,026. The drawing
    area's equal pixels go from 65.82 to 68.97% and from 84.96 to 85.85%, and none of
    tex_loop_blnd_2's is more than 16 / 255 off any more (0.18% were: its lines' ends). What is left
    of both is spread evenly around zero, so it isn't the alpha's scale. The other eight tests don't
    change.
  - The points' scale rests on `round_pnts`. No frame of the hardware's shows a line shorter than a
    pixel, or a smoother.
- **Checked** (smoothinject.py, in regress.py's injected checks): the line and point tables and
  bands as above; the polygons' edges, IRIS GL's and OpenGL's; the model's count at every pixel of
  four polygons against the count of the samples from the vertices the GEs drew (rerast --polys,
  exact in 1/32 pixels): 50,959 of 50,961 pixels equal, two a sample apart (the GEs' fixed-point
  edges); venice HLE's smooth blocks and kinds; and gfxview (raster.comp) equal to the model plane
  by plane on 19 runs over ep4's state (lines, points and polygons, both modes, plain and
  unblended; the polygons shaded too, no pixel of them in a colour that wrapped:
  [above](#the-colour-of-a-pixel-covered-in-part)). Spliced into ep4 and drawn by both modes
  (getest -r, gfxview): 98.9% of the smooth
  lines' pixels the same in the JIT and the HLE; points 98.4%; polygons all but 3 of 27,046 where
  the two frames agree before (one sample apart at most). Live (2026-12-01): venice HLE's smooth
  lines (powerflip's wireframes) and points (newtoy's round_pnts and tex_loop_blnd_2, nt1); venice
  JIT's smooth lines and points (newtoy, nt2 and nt3), the validation layer's log empty in all
  three; smooth polygons haven't run live in either mode (no program seen smooths them).

### Multisampling

Modelled in the JIT's raster, in both models: raster.c `ms_layout`, `ms_fill`, `ms_cover`, `ms_edge`
and `ms_px`; raster.asm `ms_layout`, `ms_fill`, `ms_ensure` and `ed_widen`, raster.comp `frag`,
`ms_edge` and `ms_fill`, and vk.asm's multisample store; the sample masks, alpha to mask and alpha
to one, and multisampled lines and points too. venice HLE multisamples (live run vl7,
[re-hle.md](re-hle.md#multisampling)). Multisampling needs medium or large pixels (one RM's 16K
partition can't: [Antialiasing](#antialiasing)), so on one RM a format of 1024 x 640 or less
([Tiles, pixel sizes and the RM count](#tiles-pixel-sizes-and-the-rm-count)); there IRIX 6.2 offers
multisample visuals (findvis at 640x480_60: 12-bit RGBA with 4 or 8 samples from 0x62 on, RGB 8/8/8
with 4, 8 or 16 at 0x8E-0xA5), at 1280 x 1024 none on one RM, 4 and 8 samples on two and 4, 8 and 16
on four (live runs rm2 and rm4).

**The layout** (CONFIRMED 2026-12-22 from ge.u's code: the routine that makes it of an OpenGL
window's configuration, 6.5.22's `sub_FFED6578`, and those that write the two registers,
`sub_FFE7EDD0` and `sub_FFE7EB48`; 5.3's, patch 0918's and 6.2's compute it alike; IRIS GL's on
2026-12-20 from its library's code). 0x8000's bits 17:16 name the samples N, 1, 2 and 3 for 4, 8 and
16 and 0 for none. 0x8005's bits 11:6, c, are the first word of the samples' colours and its bits
5:0, d, of their depths; d is past c, where a single-sample layout's c is at d or past it ([Tiles,
pixel sizes and the RM count](#tiles-pixel-sizes-and-the-rm-count)). d - c is 3 N in 12-bit colour
and 3 N / 2 in RGB 8/8/8, which tells the two apart.

Below c, from word 4 on, are the pixel's own words:
- **OpenGL's:** its colour buffers, three words each in 12-bit colour and two in RGB 8/8/8: one, two
  when double-buffered, three in a stereo window and four in a double-buffered stereo one, and the
  auxiliary buffers (in RGB 8/8/8 room for two where there is one alone, with a stencil and fewer
  than 16 samples); then the accumulation buffer, a word for every four of its bits, 3 for 12 bits
  and 6 for 24. There is no single-sample depth.
- **IRIS GL's** (libgl.so's `gl_imp_resolve`, IRIX 6.5): its colour words, then a single-sample depth
  and stencil, 3 words with a 32-bit depth, 2 with another or a stencil alone; its multisampled
  windows have neither.

ge.u makes 0x8005 from one word that holds all of a window's places: bits 29:24 the samples' depths,
23:18 the end of the colour buffers, 17:12 the first colour word (4), 11:6 c, and 5:0 a
single-sample depth's first word (OpenGL's c again). It takes 29:24 while multisampling is on, else
5:0.

The models take N from 0x8000 and the colour from d - c (`ms_layout`), and any other layout as one
without samples. (c - 4 can be 18: two stereo pairs in 12-bit colour with a 24-bit accumulation
buffer, the visual of the windows of SGI's OpenGL Multipipe SDK.) regress's "ms stereo" draws two of
its demo's pictures ([re-tests.md](re-tests.md#checking)).

| 0x8005 | drawn by | colour | N | the samples' colour words | their depth |
|---|---|---|---|---|---|
| 0x4296 | restored twice while buttonfly starts in vl4 and vl5, with no fill and no drawing (the program not told apart; buttonfly draws in 0x434A, single-sample) | 12-bit, two buffers | 4 | 10-21 | 32-bit, 22-29 |
| 0x42A2 | atlantis (IRIS GL) | 12-bit, two buffers | 8 | 10-33 | 32-bit, 34-49 |
| 0x4220 | ideas_ogl (OpenGL) | RGB 8/8/8, two buffers | 16 | 8-31 | 24-bit, 32-55 |
| 0x4214 | OpenGL Performer's viewer, perfly, on the Onyx (OpenGL, RGB 8/8/8, Z24; four RM5s) | RGB 8/8/8, two buffers | 8 | 8-19 | 24-bit, 20-31 |
| 0x420E | SGI's demo Smoke & Mirrors on the R10000 Onyx (OpenGL, RGB 8/8/8, Z24, S1; four RM5s) | RGB 8/8/8, two buffers | 4 | 8-13 | 24-bit, 14-19 |
| 0x41DF | SGI's `mstri` (1rm, large pixels) | 12-bit, one buffer | 8 | 7-30 | from 31 |
| 0x4296 | ironwail on the Crimson (OpenGL, R12 G12 B12 A12, Z32, S8; two RM4s) | 12-bit, two buffers | 4 | 10-21 | 32-bit and an 8-bit stencil, 22-31 (five words a two samples) |
| 0x4359 | ironwail on the Onyx (OpenGL, R12 G12 B12 A12, Z32, S8; a 12-bit accumulation buffer, words 10-12) | 12-bit, two buffers | 4 | 13-24 | 32-bit and an 8-bit stencil, 25-34 |
| 0x4365 | the same with 8 samples | 12-bit, two buffers | 8 | 13-36 | 32-bit and an 8-bit stencil, 37-56 |
| 0x4428 | OpenGL Performer's town, perfly, on the R10000 Onyx (OpenGL; a 24-bit accumulation buffer, words 10-15) | 12-bit, two buffers | 8 | 16-39 | from 40 |
| 0x45A2 | the OpenGL Multipipe SDK's demos (OpenGL, stereo, Z32, S8; a 24-bit accumulation buffer, words 16-21) | 12-bit, four buffers | 4 | 22-33 | 32-bit and an 8-bit stencil, 34-43 |

**The clears** (INFERRED 2026-12-07 by injection: glClearColor, glClearDepth and glClearStencil into
ideas_ogl's state from vl4's trace). A clear's entries take their sources by lanes: op 3 writes a
pixel word whole, from an even source s Ps[31:24]:Ps[19:12], from an odd one P(s -
1)[7:0]:Ps[27:20]; op 4 its low byte and op 6 its high byte, from Ps[31:24] (even) or P(s - 1)[7:0]
(odd), as the overlay clear's ops 4 and 6 (CONFIRMED 2027-01-01: [Masked
writes](#masked-writes-glclear-under-glcolormask); until then this document had the two bytes
exchanged).

- RGB 8/8/8: word 4 (buffer 0) or 6 (buffer 1) has B in its low byte (op 4), the next word G:R;
  glClearColor gives B = 0x8008[31:24], G = 0x8008[7:0] and R = 0x8009[27:20] (CONFIRMED: red, green
  and blue cleared alone). The high bytes of words 4 and 6 hold the stencil bits of samples 0-7 and
  8-15, one bit a sample (INFERRED: the visuals have one stencil bit, and a clear writes word 6 only
  with more than 8 samples). The clear is op 6 from 0x800A, 0xFF for any value but 0 (CONFIRMED from
  ge.u's code, which sends [stray bits](#the-stencil-clears-stray-bits) too).
- 12-bit: a buffer's three words as a single-sample layout's.
- The depth: words d on, from sources 2, 3 and 4 (24 bits) or 2 to 5 (32 bits) in turn, each group
  of three or four words two samples' depths interleaved by byte, the first sample's the high
  bytes, most significant first (INFERRED: glClearDepth 1.0, 0.5 and 0.25 give 24-bit 0x7F8000,
  0xFFC008 and 0xBFE00C, 1.0's the top of OpenGL's 32-bit 0x7F800000; atlantis's 32-bit clear is
  0x7FFFFFFF, IRIS GL's `GD_ZMAX`); the width is told by the groups' sources. With an 8-bit
  stencil each group of four is followed by a word the depth's clear doesn't write (two samples'
  stencils: INFERRED from ironwail's clears in R12 G12 B12 A12, Z32 and S8, 2026-12-20: the
  Crimson's 0x4296 writes words 22-25 and 27-30, the Onyx's 0x4359 25-28 and 30-33 and its 0x4365
  37-40, 42-45, 47-50 and 52-55).
- Words 1 and 63 (0x04FF, from 0x800E's 0x040FF000) have the samples' own tags in their low bytes
  (below): samples 0-7's in word 1 and 8-15's in word 63, which ge.u writes only with more than 8
  samples. Every clear of a colour buffer writes 0xFF there, no sample tagged (CONFIRMED from ge.u's
  code and by every multisample fill of vl4's, vl12's and perfly's recordings, 2026-12-22; which bit
  is which sample's: GUESS). The high byte is the window's clip ID << 2 (CONFIRMED, ge.u's code; the
  models keep the clip ID that X painted). No clear writes the samples' colour words.

The rectangle is a fill's (op 4's blocks from 0x4190 to the scissor's right edge). A clear writes
the displayable buffer it names and tags its pixels: their samples are that colour (below).

**The banks** (CONFIRMED 2027-01-01 by injection in IRIX 5.3, 6.2 and 6.5.22; until then the models
took the draw bank from 0x807C). In a multisample layout the list at 0x8050 names the buffers drawn,
whatever the operation and the order of the commands ([The draws' buffers](#the-draws-buffers)), and
a read's program stands at 0x807C, where a single-sample layout has it at 0x8040: 0x3FF3FFEF for
bank 0 and 0x3FF3FFEE for bank 1, as glReadBuffer says. 0x8040 is the fragment operations' program
there ([The program in a multisample layout](#the-program-in-a-multisample-layout)). A clear's
program names the words it writes. A stereo window has four buffers where the models have two: a
draw into a right one alone writes nothing (OPEN; venice HLE the same:
[re/hle-opengl.md](re/hle-opengl.md#ulo-f1-1-word-gldrawbuffer)).

**Drawing** (Akeley's SIGGRAPH '93 paper, sections 2.3, 2.4 and 4.3; CONFIRMED where it says so,
the rest as labelled):

- Coverage: a polygon under COVGCtl's polygon field 2 or 3 covers the samples whose places
  (MaskSel1-4) are inside it, each tested as a plain triangle's pixel centre, ties and all
  (`ms_cover`: the point-sampled mask; field 3's area-sampled one, the paper's Schilling-like mask,
  is taken as it: GUESS); its Tri's box is a smooth polygon's. A line or a point under its field 2
  or 3 (COVGCtl bits 3:2 and 1:0) covers the samples inside its outline (`ms_edge`; the paper: a
  point-sampled mask's bit is set if and only if its sample is within the point's, line's or
  polygon's outline). Under field 2 the GEs send a line of width w as its true rectangle, E1 and E2
  parallel to it w |(a, b)| apart, E3 along it and E4 its length, and a point as a square (CONFIRMED
  by injection, 2026-12-07, into ideas_ogl's state; with multisampling off the GEs send the aliased
  line, a band of w rows or columns with E3 along x or y alone, and a point the same square). Each
  band is tested at a sample as a pixel's middle (one edge of the pair >= 0, the other < 0: E1 and
  E2, E3 and E3 + E4), 16 E at the place (i, j) being 16 E at the middle + fx a 2 i + fy b 2 j, a
  and b the edge's steps along the scan's x and y; the pixels are those the bands widened by |a| +
  |b| of their edges reach (more than a sample's 1/2 of it from the middle), each drawn with the
  samples inside. Anything else, glyphs, smooth lines and points (their fields' 1), images and
  polygons under fields 0 and 1, covers every sample of a pixel it draws (GUESS). The GEs send no
  smooth primitive in a multisample layout: COVGCtl stays 0x2A whatever smoothing is on, for polygon
  modes' edges and corners too (CONFIRMED by injection into 6.2's and 6.5.22's, 2027-01-01).
- The masks (INFERRED 2026-12-07 by injection into ideas_ogl's state, vl4's trace; GL's order,
  SGIS_multisample's, GUESS for the RE): before the stencil and depth tests the covered samples
  are ANDed with the alpha-to-mask table's entry for the fragment's alpha (the alpha test's: the A
  plane, the texel's, the coverage), alpha >> 8 (GUESS), and with the pixel's sample mask; a
  fragment left no sample does nothing. The table is 16 entries of 16 bits, entry e in passthrough
  0x4160 + (e >> 1) bits 16 (e & 1) + 15 to 16 (e & 1): with OpenGL's
  SAMPLE_ALPHA_TO_MASK_SGIS (0x809E) or IRIS GL's `msalpha(MSA_MASK)` or `MSA_MASK_ONE` entry e
  is the low floor(e N / 16) samples and entry 15 all N (16 samples: 0, 1, 3, 7 ... 0x3FFF,
  0xFFFF; 8: 0, 0, 1, 1, 3 ... 0x7F, 0xFF), else all ones; the paper's "pseudo-random masks" (a
  different mask at each pixel) aren't seen. The sample masks are four of 16 bits in 0x4180's and
  0x4181's halves (mask k in half k & 1 of 0x4180 + (k >> 1)), the pixel's mask (y & 1) << 1 |
  (x & 1) (GUESS: a 2 x 2 dither): `glSampleMaskSGIS(value, invert)` (u.lo 97 {invert, value, 0},
  from IRIX 6.2's `__glvenim_SampleMaskSGIS`) under SAMPLE_MASK_SGIS (0x80A0), and IRIS GL's
  `msmask(mask, inverse)` (u.hi 44's word 3, a float, negative for inverse: always applied), put
  round(value x 4 N) samples (ties up) in the four, each mask its low q or q + 1 samples, the
  extras to masks 1, 2 and 3 in turn, all four inverted for invert (0.3 with 16 samples
  0x001F000F and 0x001F001F, with 8 0x00070003 and 0x00030007; 1.0 0x00FF00FF with 8 and
  0x000F000F with 4), all ones with the mask off. Then with 0x418F bit 1, SAMPLE_ALPHA_TO_ONE_SGIS
  (0x809F) or `MSA_MASK_ONE` (bit 0 stays the texture's lack of alpha: [A texture without
  alpha](#a-texture-without-alpha-0x418f)), the fragment's alpha is 4095 for the alpha test, the
  blending and the write. Each u.lo 97, and each glEnable or glDisable (u.lo 98 and 99) of
  0x809D-0x80A0, re-sends the whole state. glDisable(MULTISAMPLE_SGIS) (0x809D) leaves COVGCtl
  (0x2A) and puts the masks to all ones, bit 1 clear and MaskSel1-4 to 0 (every sample at place
  0; their values first sent to passthroughs 0x8010-0x8013, 0x8010 MaskSel1's (0x47), 0x8011
  0x4E's, 0x8012 0x52's and 0x8013 0x53's), and enables made while it's off send nothing until
  it's on again, which restores them all; u.hi 44 with word 0 = 0 (IRIS GL's
  `multisample(FALSE)`) sends COVGCtl 0, 0x8005 = 0x4208 and the masks all ones.
- The places (the packing CONFIRMED by injection, 2026-12-07): u.hi 44 and u.hi 45 put sample s's
  six bits in MaskSel1-4 (0x47, 0x4E, 0x52, 0x53) s >> 2, bits 6 (s & 3) + 5 to 6 (s & 3). Bits
  2:0 and 5:3 are two signed 3-bit offsets (i, j) from the pixel's middle in eighths of a pixel,
  -4 to 3, a sample at (x + 1/2 + i / 8, y + 1/2 + j / 8) (INFERRED, 2026-12-20; which field is x,
  and their signs, GUESS):
  - IRIS GL names coverage 2 `MSS_CENTER_POINT` (`MSS_POINT` 0, `MSS_AREA` 1: 6.2's oldgl/gl.h,
    5.3's GL/glconsts.h), and for it ge.u sends every place as 0 (0918's `sub_FFE81470`);
  - glDisable(MULTISAMPLE_SGIS) sends every place as 0 as well, and SGIS_multisample has drawing
    with multisampling off be drawing with one sample at the pixel's middle;
  - read so, IRIX's 4-sample pattern, 0x2F, 0x19, 0x0D, 0x3B (libGLcore's table of the patterns
    at 0x171C58: 1, 2 and 4 passes of 4, 8 and 16 samples), is the rotated grid (-1, -3), (1, 3),
    (-3, 1), (3, -1) eighths about the middle, and the 8- and 16-sample patterns put a sample in
    every row and column of the grid once or twice, some of them at -4, on the pixel's edge.

  So a white quad drawn with multisampling off has the pixels whose middles it holds
  and no others, and with it on each pixel's samples inside it are those the places say (the C
  model against a count of its own, 2026-12-20, every pixel).
- Tests: the alpha test is the fragment's, once; then each covered sample is stencil- and
  depth-tested and written on its own, the depth the plane at its place (CONFIRMED: the paper's
  depth at the centre-most sample and the slopes): (16 x the pixel's sum + the x slope x 2 i + the
  y slope x 2 j) >> 16.
- Colour: a fragment has one colour, whatever samples it covers. Its texel and fog are the pixel
  centre's; its colour and alpha are the centre's too where that is inside the primitive, else a
  covered sample's ([The colour of a pixel covered in
  part](#the-colour-of-a-pixel-covered-in-part)). Blending, the label rule, the logic op and the
  colour mask work on each sample that passed against its own colour. RGB 8/8/8 samples keep 8 bits a
  channel (the 12-bit colour >> 4, no dither: GUESS) and alpha 4095.
- Resolve: the samples' average (truncated: GUESS) goes into the draw bank's displayable buffer
  (both, drawing to both) at once (CONFIRMED: the paper); RGB 8/8/8's widened as x << 4 | x >> 4.
- The tag (the paper, CONFIRMED: a pixel a fragment covers whole and whose every depth test passes
  is written into the displayable buffer alone and tagged, its samples left). In the models every
  write straight into a displayable buffer (a clear, an image, a copy, a colour index, an
  accumulation return) tags the pixel, and a multisample fragment first gives a tagged pixel's
  samples the buffer's colour and untags it, which comes to the same (GUESS for the writes that
  aren't primitives: the paper says only that pixel operations work as without samples). Every
  pixel is tagged at the start.
- The samples' own tags: `glTagSampleBufferSGIX`, u.lo 85 {7, 0, 0}, which IRIS
  GL's `gl_ms_init_pixels` sends too, a quick clear for a program that covers every pixel in every
  frame. SGI's rule (CONFIRMED: its manual page, glTagSampleBufferSGIX(3G)):
  - the command tags every sample and changes neither the depths nor the stencils;
  - a depth test against a tagged sample passes, whatever depth is stored; a stencil test takes the
    stored stencil;
  - a colour written into a sample clears its tag, and a clear of the main colour buffer clears
    them all;
  - the samples are averaged into the displayable buffer only while none of the pixel's is tagged;
  - blending into a tagged sample is undefined, and without samples the command does nothing.

  ge.u makes it a fill of word 1 (and of word 63 with more than 8 samples) with a low byte of 0, over
  the scissor, and of nothing else (CONFIRMED: 5.3's `sub_FFE88268`, perfly's recording on the Onyx,
  and by injection into vl4's 16-sample layout). In the models these tags stand beside the pixel's
  own above: a pixel that gets one loses its own, its samples taking the buffer's colour (GUESS; it
  shows only under a colour mask), and a write straight into a displayable buffer clears them.
- Colour-index fragments and plane draws are written as single samples, as before.

**In the models.** raster.c keeps 16 samples (colour, depth, stencil, and the
sample's own tag, `MS.stag`) and a tag for every pixel. On the GPU (gfx.inc "Multisampling") the
samples live in vk.asm's multisample store, raster.comp's binding 6: N x the active area's pixels
for a format of medium or large pixels (8 samples with medium pixels, 16 with large: a layout's most
there), none in small pixels. The tag is the plane band's A bit 0 (clear: tagged); a sample's own is
bit 8 of its stencil word (ms.glsl `MS_TAG`), which counts only in a pixel whose own tag is clear.
raster.asm marks every record made in a multisample layout (ew bit 16: put tags the pixel), makes a
fill a DRAW_MSFILL record, gives a Tri's or an Edge's fragment block flag 0x4000, with a DRAW_MSST
record (the samples, MaskSel1-4, the store's size, the alpha-to-mask table, the sample masks and
alpha to one: a new one when those passthroughs change) entries back, and a multisample polygon flag
0x8000; a multisample line's or point's Edge record has flag 128 and its bands widened (`ed_widen`),
so that the runs and the pixel test take every pixel a sample may reach, and raster.comp's `ms_edge`
narrows them back by the order each pair keeps (E1 >= E2, E3 + E4 >= E3) for the samples. A pixel
outside the store has no samples on the GPU, and raster.comp draws its fragments as single samples
where raster.c multisamples them: a replay of a trace recorded at another format needs gfxview's
`--vof` (a trace doesn't record its format).

**Results** (2026-12-07). vl4's trace (the Crimson, IRIX 6.2, venice JIT at 640x480_60) through
both models, cut at its shots 7 and 8: the same in every plane at both cuts, the validation
layer's log empty, 11 s for raster.c and 8 s for gfxview over 1.26 GB of stream; at shot 8
ideas_ogl's window has its logo, its halftone shadow and its floor, none of it red (0.0% of the
window, against 96.4% in the same frame before), and at shot 7 atlantis's fish are drawn (specks
live). SGI's `mstri` (layout 0x41DF, 8 samples, large pixels) through both models: the same,
nothing outside 640 x 480, colour buffer 1 untouched (regress's "imp pixel sizes", gfxview at
640x480_60 since).

Live run vl5 (2026-12-07, on Ty's word, "Run live first": vl4's script, build/vof/live/vl5.txt,
on this build; the Crimson, IRIX 6.2 copy-on-write with the RE tests' run disk, `-2 -N --jit
--vof 640x480_60`, the validation layer with BREAK and sync, trace recorded): ideas_ogl's logo,
shadow and floor drawn at shot 8 (0.0% of its window red, 95.2% in vl4's shot), atlantis's fish at
shot 7, buttonfly as in vl4 (it draws in a single-sample layout); ogl's and igl's results the same
as vl4's; the validation layer's log
empty, a clean shutdown, 253 s. vl5's trace cut at its nine shots (`getest -c`, 13 s) through
both models (11 and 8 s): the same in every plane at each cut, and each shot its replay's in every
pixel but shot 1's pointer and text cursor at the login (188 pixels, the same in vl4's replay).
vl4's trace through these models gives its live shots in every pixel but inside atlantis's window
(227 pixels) and ideas_ogl's (all 8,000) and shot 1's 188, so nothing outside a multisample
layout's windows changed (vl5's shots 4 and 5 differ from vl4's in the Icon Catalog's keyboard
focus highlight alone, drawn by X in each trace). In both traces atlantis's layout and ideas_ogl's
run with COVGCtl's polygon field 2 (0x2A: the point-sampled mask), in vl4 atlantis's for 18.7 M
stream records and 7,044 fills, ideas_ogl's for 130.9 M and 1,491; buttonfly draws in 0x434A, a
single-sample layout, and 0x4296 is only restored twice as it starts. There is no image of the
hardware's multisampling to compare with.

The masks, lines and points (2026-12-07, offline): injected into ideas_ogl's state (vl4's trace
before its glClear at byte 542,583,280, through venice JIT's GEs), four white quads on black, plain
(4095), under glSampleMaskSGIS(0.3) (1011 where x and y are even, 4 samples, else 1268, 5: RGB
8/8/8's 63 and 79 widened), under alpha to mask with alpha 0.25 (754, 3 samples) and with alpha to
one and blending too (754), and points of sizes 1 and 4 and lines of widths 1 and 3, whose pixels on
their outlines are now grey between black and white: both models the same in every plane, the
validation layer's log empty (regress's "ms masks", where vl4's trace is on disk). The same script
through venice HLE (regress's "ms venice HLE", 2026-12-08) gives the models' colour in every pixel
of the window. vl5's trace cut at its nine shots through both models: the same at every cut (the
script on ideas_ogl's plaque, "ideas in motion", is lines, 593,866 of them under COVGCtl 0x2A
between shots 7 and 8). Neither trace changes a sample (0x4160-0x4167 all ones, and 0x4180-0x4181
but for IRIS GL's u.hi 44 with `msmask` 1.0, 0x000F000F with 4 samples and 0x00FF00FF with 8, all of
them) or sets 0x418F bit 1.

The samples' own tags (2026-12-22). OpenGL Performer's viewer, perfly, begins every frame with that
command and no clear ("BG: Tag" on its panel): without the tags each frame would be drawn against
the nearest depths of all the frames before it. Twelve cells injected into ideas_ogl's state (vl4's
trace, 16 samples, through IRIX 6.2's ge.u; regress's "ms tags", [re-tests.md](re-tests.md)) come
out as SGI's rule has them in raster.c, and raster.comp gives raster.c's planes there and in every
pixel of perfly's town on two of the R10000 Onyx's three pipes, both buffers as they stand before
the 60th such command (8 samples). venice HLE's pictures of the same:
[re-hle.md](re-hle.md#multisampling).

**OPEN:** what the samples' colour words hold and in what order (no clear writes them); the
area-sampled mask (COVGCtl 3, for polygons, lines and points); which pixel takes which sample mask,
the alpha-to-mask index and where the masks and alpha to one come among the tests (GUESS above);
glyphs and images under multisampling; a 12-bit layout's stencil, whose clear the models don't carry
out ([ge.u's](#the-stencil-clears-stray-bits)); which bit of words 1 and 63 is which sample's tag
(GUESS); the resolve's rounding and RGB 8/8/8's dither; which covered sample gives the colour where
the pixel's middle is outside (GUESS: [The colour of a pixel covered in
part](#the-colour-of-a-pixel-covered-in-part)); whether a smooth polygon's 64 samples are the
middles of the 8 x 8 grid's cells, as the models have them, or the places a multisample pattern
chooses from, which include the pixel's middle (the paper has one grid for both; an edge's coverage
would move by about 1/16 of a pixel); a 24-bit depth's low 8 bits (kept from before the clear);
which half of a place's bits is x (GUESS above); the samples in captures; and more RMs (not
modelled). venice HLE multisamples, live in vl7 ([re-hle.md](re-hle.md#multisampling)).

#### The program in a multisample layout

INFERRED 2026-12-11 by injection. In a multisample layout the fragment operations' program,
which a single-sample layout has at 0x8044 ([Blending](#blending), [Logic ops](#logic-ops)), is at
0x8040, from its high half, for triangles, lines, points and images alike. 0x8044 there holds
`0000 8078`, which names no blending, or the tail of a program longer than eight entries (ten for
GL_SRC_ALPHA_SATURATE). ge.u writes the single-sample layout's program a pair of entries at a
time, with 0xC in bits 3:0 of each pair's second entry where a single-sample layout's has the
frame's buffer (0 or 1). Inverted:

| State | Single-sample, buffer 0 (0x8044) | Multisample (0x8040) |
|---|---|---|
| Blending (SRC_ALPHA, ONE_MINUS_SRC_ALPHA) | `2004 0000 300C 0C90 0000 88A0` | `2004 000C 300C 0C9C 0000 88AC` |
| glColorMask(1, 0, 1, 1) | `3604 0000 0F0C 0190 0000 8FA0` | `360C 001C 3604 018C 0F0C 019C 0000 8FAC` |
| logicop XOR (u.hi 43) | `360C 0010 3604 0180 0000 8320` | `360C 001C 3604 018C 0000 832C` |
| None, glDrawBuffer(BACK) / (FRONT) | `0000 8070` | `0000 8070` / `0000 8071` |
| glDrawBuffer(NONE) | `0000 8000`, whatever the operations | `0000 8000` with none; with one, its program (0x8050 says it: [The draws' buffers](#the-draws-buffers)) |

The models read it there (raster.c `imp_prog`, raster.asm `td_list`), each pair's second entry's 0xC
as 0, and decode it as a single-sample layout's: the blending, the colour mask, the logic op and the
kind-0xD entry (texturing). Two programs differ from a single-sample layout's beyond the 0xC: a
colour mask without blending is the logic op COPY's program merged under the mask, which the
decoders read as the mask alone; and in a layout without alpha planes (ideas_ogl's RGB 8/8/8) ge.u
sends the destination alpha as one, its operand-2 entries as ONE and one minus it as ZERO. With
blending, a colour mask or a logic op, 0x8000 bit 19 is set there (0x0133487C to 0x013B487C in
ideas_ogl's window), and without blending 0x800C is 0xFFF00000 where a single-sample layout's is 0;
the models use neither. The 0xC names the samples: it is the same whichever buffers are drawn, which
the list at 0x8050 names ([The draws' buffers](#the-draws-buffers); CONFIRMED 2027-01-01). The
evidence: IRIX 6.2's ge.u through venice JIT's GEs (`getest -c`), the states spliced into vl4's
trace in ideas_ogl's window (0x8005 = 0x4220: 16 samples of RGB 8/8/8) and in atlantis's (0x42A2: 8
samples of 12-bit colour), against gt3's single-sample state in ogl's window: every glBlendFunc
under add, subtract and reverse subtract (13 x 12 x 3) and min and max, each glColorMask alone and
under blending, and each logic op alone, under a mask and under blending, 567 states in each window;
and triangles, wide lines, points and images (u.hi 8B) under blending, a mask, XOR and blending with
a mask. Each multisample program is the single-sample one pair for pair but for the 0xC and the two
forms above, and for ge.u's own choices in each context (atlantis's IRIS GL context takes
glBlendEquationEXT's min and max but not its subtracts). IRIX 5.3's ge.u, in backtrace's state made
multisampled as tools/re/msways.py makes it (8 samples of 12-bit colour, 0x8005 = 0x42A2), writes
the same programs; its 16-sample state gives 0x8005 = 0x18, no multisample layout. SGI's diagnostic
streams that draw in a multisample layout (mstri and nine others on one and two RMs) have `0000
8070` at 0x8040 and `0000 8078` at 0x8044 at every primitive, drawn the same either way.

regress.py's
"ms operations" draws a blended, a masked and an XORed quad in ideas_ogl's window, every pixel the
same by both models and venice HLE, and as GL's arithmetic gives it (blending's within an 8-bit
step).

#### Round points

CONFIRMED 2026-12-21 from the GEs' code (6.5.22's `fcg_ge.u`, the round point routines from
0xFFE67D40 on: `sub_FFE7F658` picks the footprint, `sub_FFE806B0` makes the tables at GE_MSPNTSHAPE,
`sub_FFE68D80` draws; 6.2 + patch 2739's the same) and by injection. Under IRIS GL's u.hi 07 {1}
([re/hle-irisgl.md](re/hle-irisgl.md#uhi-07-1-word-round-multisampled-points)) and OpenGL's NICEST
point hint ([re/hle-opengl.md](re/hle-opengl.md#glhint-ulo-bf)) a point in a multisample layout
isn't the RE's square but a footprint of D x D pixels:

- **D**, by the point's size s as sent and the samples n: N = trunc(f32(n f32(s^2)) + 1/2) up to n
  gives D = 2, N samples over its four pixels; else r = trunc(4 s^2 + 1/2) (in doubles) up to 14
  gives D = 3, floor(n max(r, 5) / 4) samples over its nine; else D = 5, round(n f^2) samples over
  its 25, f = 2 + 3 i / 8 for i the count of 2.1875, 2.5625, 2.9375 and 3.3125 at or below s. A
  round point is never wider than five pixels.
- **Where**: with c the vertex on the RE's grid in raster pixels, the footprint's lower left pixel
  F and the place of c in its pixel are, for D = 2, floor(c - 1/2) and floor(6 (c - 1/2 - F)) of 6
  each way; for D = 3 and 5, floor(c) - (D - 1) / 2 and 7 - floor(8 fract(c)) of 8 each way. Under
  `subpixel(FALSE)` c is a hair low, the pixel's centre less 1/1024 (the GEs' biased floats' step).
- **Which samples**: those nearest the point's middle at that place, by their squared distance in
  eighths of a pixel (the places as u.hi 45 sets them), against a threshold the GEs lower and raise
  until the share is met (venice HLE's `rp_build` has the steps). For D = 2 each pixel has its own
  share of N, from SGI's count table (0xFFEFA430 in 6.5.22's microcode; the same table in 5.3's,
  918's, 6.2's and patch 2739's); for 3 and 5 the footprint's samples are taken together. So a
  moving point keeps its brightness.
- **What the GEs send**: COVGCtl (register 0x46), then for each 2 x 2 quad of the footprint its four
  pixels' masks in place of the sample masks (0x4180, 0x4181) and an XY_Point whose edges take in
  every sample of the quad; at the end the context's own sample masks again. Alpha to mask still
  applies on top.

venice HLE draws them itself (gl.vert `ms_point`, gl.frag `rp_mask`). The evidence: the footprint's
choice for 600 points each with 4, 8 and 16 samples and the footprint and place of 1800 points
(OpenGL's vertex grid and both of IRIS GL's), injected through venice JIT's GEs; every table the
same word for word as the GEs' own for vl4's places of 4, 8 and 16 samples (the reference model's
run, the routine's tables dumped); and venice HLE's pictures of those points on the graphics card
the same as the model's of the GEs' streams in every pixel of the windows, at 4, 8 and 16 samples
(2026-12-21: [re/hle-irisgl.md](re/hle-irisgl.md#uhi-07-1-word-round-multisampled-points)).

### Depth (Z)

INFERRED 2026-11-01 from `newtoy`, the RE diagnostics' Z-buffered GL test tool
(`/usr/diags/RE/bin/newtoy`; its default test is a plane of Gouraud triangles with `zbuffer`
on, `zfunction` <=, `czclear` to the far plane, double buffered). Its trace (`b2r -g`; run
from `/usr/diags/RE/scripts`, where its texture image `fendi.rgb` is) gave the state to inject
from; `libgl.so` (IRIS GL, `/usr/gfx/arch/IP7RE/libgl.so`, read with IDA) gave the FIFO commands
of `zfunction`, `zwritemask` and `czclear`; injecting each value showed what ge.u writes.

**The plane.** 0x21 (Z) is the depth at the start pixel's centre, 0x22 (DZDX) its step in the x
direction c and 0x23 (DZDY) its step per row in the direction sg: the colour planes' layout, but
whole 48-bit signed words with 12 fraction bits. A pixel's depth is (Z + DZDX nx + DZDY ny) >> 12
with nx, ny as for the colours (truncation and the clamp to 32 bits are GUESSES; SGI's gold frame of
ras, two glasses drawn into each other, has 17 pixels where its depth tie went the other way, and
rounding to nearest makes them 69: truncation fits better, and neither is the hardware's, since one
of the 17 needs a depth 1.02 units off the exact plane's;
[re-tests.md](re-tests.md#sgis-gold-frames)). `zinject.py` checks it on random triangles with a
random z per vertex: 1000 of 1000 exact to the reference's precision. The reference is GL's window
depth, which isn't in ge.u's vertex table: word 10 is clip-space z, word 11 1/w, and newtoy's
constant-depth triangles fit Z = 2^20 (2044 z/w - 4) (FITTED). So GL's depth runs from -2^31 at the
near plane to 0x7F800000 at the far one.

**The test** (passthroughs, each found by injecting the GL command and watching the GE's
writes):

| What | Where | GL / FIFO |
|---|---|---|
| test on | 0x8000 bit 13 | `zbuffer`: ge.u's mode update, u.hi 3E word 2 (newtoy: set; ep, which doesn't use Z: clear) |
| compare | 0x8004 bits 5:3 | `zfunction` (u.lo 95, the value & 7): ZF_NEVER 0, LESS 1, EQUAL 2, LEQUAL 3, GREATER 4, NOTEQUAL 5, GEQUAL 6, ALWAYS 7 (`GL/glconsts.h`) |
| write | 0x8004 bit 2 | `zwritemask` (u.lo 83) |

The new depth is compared with the stored one as signed 32-bit values (GUESS: it puts the clear
value 0x7FFFFFFF farthest and GL's near plane, -2^31, nearest). A pixel that fails isn't drawn;
one that passes is, and its depth is stored when the write bit is set. Only triangles test (GL's
lines and points not looked at yet).

**With the test off, nothing is stored** (INFERRED 2026-11-03, with Ty). Decision (Ty, 2026-11-03
evening): nothing is stored with the test off. `zbuffer(FALSE)` makes the
GE clear only 0x8000 bit 13, and 0x8004 keeps the write bit, so the registers alone don't say.
- **ideas needs it.** It draws its table with the test off, then the paper, coplanar (both at
  y = 0), with the test on.
- **Coplanar surfaces can't share a depth.** ge.u snaps every vertex to 1/16 pixel, at
  (k + 1/2) / 16, and its depth planes, computed in double and sent as doubles (`fst.d`), go
  through the snapped vertices. Two surfaces of one plane from different vertices then differ by
  up to the depth gradient x 1/32 pixel. Measured by injecting coplanar triangles: up to 55,000
  in 2^31 at ideas' grazing view (1.78 million a row).
- **Nor does a triangle always keep its depth without its texture** (2026-12-24, IRIX 6.5.22's
  microcode). sgironwail drew a surface with its texture, then its light where the depth is
  EQUAL, then its fog without texture, again where it is EQUAL. Of 2,716 triangles of the fog
  65 had another depth plane than the first time, with a corner 1/16 pixel away, and of the
  2,732 textured ones of the light none. So a surface here and there stood without its fog for a
  frame. The reference model and venice JIT gave the same results for the whole recording,
  6,525,992,448 bytes, so it is the microcode's and a real machine should do it too (INFERRED). A
  program avoids it with texture on in every pass, as sgironwail does now: no triangle of its fog
  has another depth plane then. venice HLE places a vertex the same way with texture and without
  (CONFIRMED 2026-12-24 on the card: a recording of the game with its fog drawn without texture
  and one with it, the same to the pixel in 62 frames).
- **Stored, the table's depth z-fought the paper:** wedges of it flickered away at full screen
  (runs 34 and 35). So the
  hardware must store nothing with the test off, as Ty's first instinct had it (the bandwidth
  saved), even with `zwritemask(1)` as in both traces.
- **The cost is bounce** (the sgidemos archive's 1989 binary; [re/demos.md](re/demos.md)):
  - On GL4DRE it takes its original-4D path: `lsetdepth(0, 0x7fffff)` and `czclear(0, 0)`,
    with ZF_LEQUAL.
  - It draws its room's walls with the test off, then the logo and balls with it on. They pass
    only against the walls' depth, and Ty knows them to be visible.
  - So under this rule its logo and balls fail: open.
- **HOLLOW's NEVER** (2026-12-04): ge.u draws polymode HOLLOW by marking a triangle's edges in
  the stencil under the compare NEVER, then filling the triangle where they are marked
  ([re/hle-irisgl.md](re/hle-irisgl.md) "polymode"), and in both cases seen the test was off
  (0x8000 bit 13 clear: igl's polymode test and ep4). That only works if the raster draws no
  colour for a NEVER pixel with bit 13 clear. The models compare nothing with the test off, so
  they draw the marked edges' colours (venice JIT's frame: a 2-pixel outline across each edge,
  where the GEs' method gives the band's inside half). OPEN, with bounce: whether, or which, of
  the compares apply with bit 13 clear.

**The clear.** A depth clear is a fill whose program writes the depth's pixel words (10 and 11
in GL's layout: 0x8005, below) from sources 4 and 5 (0x800C, 0x800D). `czclear` (u.lo 85 = 4,
then the colour and the depth) with chosen depths gives the packing: depth bits 31:24 =
0x800C[31:24], 23:16 = 0x800C[19:12], 15:8 = 0x800C[7:0], 7:0 = 0x800D[27:20]. (That word 10 holds
bits 31:8 and word 11 bits 7:0 is a GUESS: the clears write both.) `zclear` (u.lo 85 = 2) writes
0x7FFFFFFF. A fill that writes the depth words and no colour word (4-9) or word 0 draws no colour.

**Which words: 0x8005.** The depth is pixel words d and d + 1, d = passthrough 0x8005 bits 5:0
(raster.c `fill`, raster.asm `td_fill`). 0x8005 is the GE's copy of the pixel layout GL computes
at `gconfig` (`libgl.so` `sub_F149AE4`, sent as FIFO u.hi 4F; OpenGL's `venice_imp_resolve`
builds the same word). The fields as IRIX 5.3's `libgl.so` computes them (CONFIRMED 2026-12-07
from its code: `sub_F149AE4` in the command map's database, [re/commands.md](re/commands.md#uhi-4f),
`sub_F179AE4` in `build/re/hle/gl/libgl`'s), w the words of a colour buffer, 3 for 12-bit colour
and 2 otherwise:

| bits | field (GL's computation) |
|---|---|
| 5:0 | d, the first depth word: 4 + colour buffers x w, + the accumulation buffer's words, its `acsize` / 4 (none where the window state's word 0x160 is set: IRIS GL's software buffer, [The accumulation buffer](#the-accumulation-buffer)); IRIX 6.2's multisample layouts put it past their samples ([Tiles, pixel sizes and the RM count](#tiles-pixel-sizes-and-the-rm-count)) |
| 11:6 | the end of the depth / stencil words: d + 2, or d + 3 for a 32-bit `zbsize`, when there's Z or stencil; d with neither |
| 17:12 | the first word a read or an image takes: 4, the first colour word, in GL's word (so bit 14 set); ge.u writes the depth's first word there for a read of the depth / stencil words and for a stencil image, so bit 15 is set for both in every layout seen ([What a host read gets](#what-a-host-read-gets), [Stencil images](#stencil-images)) |
| 23:18 (FIFO word only) | the end of the colour buffers: 4 + buffers x w |
| 31:24 (FIFO word only) | bits 11:6's value + (6 for 12-bit colour, 3 otherwise) x (the window state's word 0xE0 >> 1), a word not identified (not the end of the accumulation buffer: the routine puts that below the depth) |

Every GL program in the corpus sends 0x0A1C4287 (one buffer: depth from word 7) and then
0x0D28434A (two buffers, words 4-6 and 7-9; depth from 10, its words ending at 13), so newtoy's
depth is words 10-11 as measured. Others since: powerflip's `0x1028440D` and gt6's OpenGL visual
0x5C, 0x434D (an accumulation buffer in words 10-12, the depth from 13), gt5's single-buffered
0x41C7 (the depth from 7), and with large pixels vl3's, whose depth can pass word 15 ([Tiles, pixel
sizes and the RM count](#tiles-pixel-sizes-and-the-rm-count)). The models read the word field,
bits 17:12, whole. A fill that writes the depth words and nothing
else is a depth clear, not the every-word clear a write of word 0 otherwise is.

**Evidence on hardware.** SGI's reference image of newtoy's default test
(`gold/CRC_1/afun_tex_cyl.img`, a frame-buffer readback from a real RealityEngine) and the model's
replay of the live run agree on all 19,669 pixels of the plane and its border (the 12-bit colour's
upper 8 bits are the image's). That checks edges, Gouraud and the clear and test, though only
trivially for depth: the plane is face-on.

### Image writes and the vertical zoom

DECODED 2026-11-02 by injection, from snoop's trace (`demos11`, [re/demos.md](re/demos.md) issue 8).
IRIS GL's `rectzoom` (FIFO u.hi 84, two floats) before snoop's own zoomed `lrectwrite` (u.hi 8B):
- **Horizontal:** the GE repeats each pixel's Load Data word: a 56-pixel row at zoom 6 is one
  XY_Image spanning 337 pixels with 336 words.
- **Vertical:** one XY_Image per source row, its y stepping by the zoom, and register 0x0F
  (written before each XY_Image) carries the rows each pixel fills in bits 33:19, signed: zoom 1,
  2, 3, 4, 6, 8, 16, 31, 32, 100 give exactly that; 1.5 alternates 2, 1 row by row; -2 gives -2,
  with y stepping down. 0x0F is edge E2 for the edge primitives, but every XY_Image in the corpus
  finds 1 there (the GE writes it for each image).
- **The model:** each image pixel fills n rows from the span's y, downwards when n is negative
  (0 or never written: 1; clamped to +- the screen's rows) ([raster.c](../tools/re/repipe/raster.c)
  image; [raster.asm](../gfx/raster.asm) `.image` puts it in the Image record's [20], and the
  shader repeats the pixel down the rows).

### Stencil images

INFERRED 2026-12-04 from IRIX 6.2's GEs in gt3's drawstencil (`build/gltest/live/gt3`), the mask
CONFIRMED by injection (probe ds1, [re-tests.md](re-tests.md)). OpenGL's
glDrawPixels(GL_STENCIL_INDEX) is u.hi 8B after u.hi 7C {0x0B, 8} (venice HLE's side:
[hle-opengl.md "Stencil images"](re/hle-opengl.md#stencil-images-uhi-8b-after-uhi-7c-0x0b-8)).
- **The raster's state at the XY_Image:**
  - 0x8005 = GL's layout | 0x0D28D000. Its word field (bits 17:12) is the depth's first word,
    as for a read of the depth / stencil words (0xD34D in gt3's layout), so bit 15 is set.
  - No colour buffer in 0x8000, and the colour mask 0x800E = 0x000FF000, 0x800F = 0.
  - The program: `3603 0011 0000 0180 0F0C 0D11 0000 8FA1`.
  - The indexes: each Load Data word's field 0.
- **The mask:** 0x800E bits 19:12 (B's bits 11:4 in glColorMask's layout, the stencil's eight)
  are glStencilMask's mask. CONFIRMED by injection: mask 5 gives 0x800E = 0x00005000 (and 0x8004
  = 0x14C, the mask in bits 13:6 as for the other stencil writes).
- **The rule** (GL's: only the ownership and scissor tests and the stencil's write mask apply): with
  0x8005's top two word fields (bits 29:24 and 23:18) not both 0 at the XY_Image, field 0's bits 7:0
  go into the stencil where the mask's bits are set, through the scissor and the clip ID. Nothing
  else is written and no test runs ([raster.c](../tools/re/repipe/raster.c) at register 0x49,
  [raster.asm](../gfx/raster.asm) `image_pixel`: an Image record of kind `IMAGE_STENCIL`, the
  shader's `sset`). INFERRED 2026-12-05 from two layouts: gt3's above (fields 13, 13, 13, 10, 13
  from bit 0) and gt6's GLperf pix 49-51, whose depth is at word 7: 0x8005 = 0x071C71C7, all five
  fields 7, bit 15 clear. GL's layouts, the reads' (w << 12, 0xD34D) and X's leave bits 29:18 clear.
  The rule holds for what ge.u sends, not for the hardware: SGI's own test streams `image.gef` and
  `img_x_prm_rm1.gef` draw colour images with 0x8005 = 0x0A284287, both fields 10. The two fields
  are what is left of GL's whole word, of which ge.u replaces only bits 17:12 here; the program must
  be what writes the stencil (INFERRED).
- **Not modelled:** a copy's references (field 3 = 0xFFE) stay colour, so glCopyPixels(GL_STENCIL)
  isn't.

### The draws' buffers

Which colour buffers a draw writes, and whose stored pixel it blends with. CONFIRMED 2027-01-01 by
injection: OpenGL's glDrawBuffer and IRIS GL's `frontbuffer` and `backbuffer`, with either buffer on
display, under blending, a colour mask, both, GL_MIN and a logic op, for triangles, lines, points
and images, in IRIX 5.3, 6.2 and 6.5.22, and in a colour-index window (IRIS GL's on 6.2: probe bb3).

- **The program at 0x8044 has a whole part for each buffer written**, each with the operation in
  full, and a part's last entry names its buffer in bits 1:0. Only the last part ends the list (bit
  15). GL_FRONT_AND_BACK with buffer 0 on display, inverted:

  | Operation | The list |
  |---|---|
  | none | `0000 0071 0000 8070` |
  | (SRC_ALPHA, ONE_MINUS_SRC_ALPHA) | `2004 0000 300c 0c90 0000 08a1 2004 0000 300c 0c90 0000 88a0` |
  | glColorMask(1, 0, 1, 1) | `3604 0000 0f0c 0191 0000 0fa1 3604 0000 0f0c 0190 0000 8fa0` |
  | the two together | `2004 0000 300c 0c90 0f0c 0891 0000 0fa1 2004 0000 300c 0c90 0f0c 0890 0000 8fa0` |
  | GL_MIN | `360c 0010 3604 0180 0000 0e21 360c 0010 3604 0180 0000 8e20` |
  | XOR | `360c 0010 3604 0180 0000 0321 360c 0010 3604 0180 0000 8320` |

  One buffer alone has the last part only, and with buffer 1 on display the two change places.
  GL_LEFT in a window of two buffers is GL_FRONT_AND_BACK.
- **All parts work with one stored pixel**, that of the buffer the last one writes: the front
  buffer's in OpenGL, in IRIS GL that of the bank in u.hi A2's word 3. GL means each buffer's own.
  Only a colour mask's merge takes each buffer's own. So blending, GL_MIN and a logic op without a
  mask leave the same colour in both buffers. (Copies onto themselves do the same: [Copies onto
  themselves](#copies-onto-themselves).)
- **No colour buffer** (GL_NONE; newton's `backbuffer(FALSE)` round its walls:
  [re/demos.md](re/demos.md) issue 3): `0000 8000`, whatever the operation. Such a draw writes no
  colour; the stencil and depth tests run and write what they write, and with neither on it draws
  nothing (GUESS for what the hardware does with it; it is GL's meaning). It isn't applied while the
  popup planes are drawn.
- **In stereo** the right buffers are banks 2 and 3, and each buffer written has its part: GL_FRONT
  `0000 0073 0000 8071` with bank 1 on display, GL_FRONT_AND_BACK four, the left front buffer's the
  last. The models keep the left buffers alone and leave out the parts for the others.
- **With samples** (0x8005's multisample layouts) the program is at 0x8040 and writes the samples,
  and the list at 0x8050 writes their average into the buffers: `06d4 0079 074c 0198` for a plain
  draw, `4000 001B 0000 0000 0000 0048 0000 0049 0000 4009 074c 0018 06cc 0199` with an operation
  (0x8000 bit 19 set), then a pair `0600 08aW` for each buffer W, the last one's `0600 88aB`, or,
  with none drawn, `0000 8880` and `0000 8000`. The last one, B, is also the buffer whose colour a
  tagged pixel's samples take. The list at 0x8048 has such pairs too, but only a plain draw's are
  right, and 0x8044 and 0x807F don't change.
- **IRIS GL's** u.hi A2 (8 words) is {1, 0x10, n, b0, b1, 0, 0, r}: n buffers drawn, b0 and b1 their
  banks (-1 for none), b0 the last part's; r is the bank that is read (0x8040's bit 0; -1 the
  depth).
- **Where this holds:** for a GL window's draws into its colour words (0x8005's bits 17:12 = 4). X's
  programs, a stencil image's, a raw depth write's and SGI's diagnostics' name other words or banks
  there, so for those the models go on taking the buffer from 0x807F's bit 0, or 0x8040's until
  0x807F is written (raster.c `banks`, raster.asm `pmode`).
- **In the models** raster.c `draw_buf`, and raster.asm `td_list` (`lt_wbuf`) with `tab_blend`, read
  the lists. A record's `DR_BUF` has the buffers written in bits 1:0 (0, 1, 2 both, 3 none) and bit
  2 set when the pixel blended with is the other buffer's (gfx.inc); the shaders' `buf0`, `buf1` and
  `op_buf1` take it apart. venice HLE puts the same there from the GL state (`hlegl.asm` `buffers`).
- **Checked:** probes bb1 (OpenGL) and bb2 (IRIS GL), and regress's "ms buffers"
  ([re-tests.md](re-tests.md)): both modes alike, and as the rule worked out by hand says. Until
  2027-01-01 venice JIT drew one of the two buffers alone, so that what flight and space draw into
  both flickered, and in a multisampled window the back buffer whatever glDrawBuffer said; venice
  HLE blended each buffer with its own pixel.
- **Not looked at:** colour-index windows of two buffers; the aux buffers (the models draw nothing
  into one; venice HLE draws where the mode before had).

### Clears of a cut-up window

INFERRED 2026-11-12 from CPU Eater (4Dwm's live background `powerflip -R` on the root window),
the depth part by injection. Recordings: `build/bgtest4/bg4.mpgtrace` (no longer kept); ge.u
addresses are the 0918 ge.u's, the primary's in brackets. (Without this rule
both of the clear's polygons are dropped, and CPU Eater's logo shrinks to slivers after about 65
frames.)
- **ge.u's side:** a window's visible region reaches the GE as a list of rectangles (the kernel's
  clip update, `sub_FFE8F9B0`): the count at context + 0x6C16 [+ 0x6A8E], the list from + 0x6C18.
  More than 14 can't be listed: ge.u stores 15 as a marker and keeps the old list. The clear's check
  (`0xFFE85460` [`0xFFE843A0`]) then sets a flag for more than 12, and the plane program's builder
  (`0xFFE86A18`) hands the clear to `0xFFE8A2E0` instead of building rectangle fills. The root
  window passed 12 when 4Dwm restored the toolchest, the Background panel, xclock and the icons.
- **The many-rectangle clear** is two polygons over the whole scissor, the clip IDs keeping them
  to the window's pixels (0x8000 bit 0, its number): all three edges constant, no steps (`a = b =
  0`), E1 = +2^19 and E2 = E3 = -2^19, so every pixel is inside. The first, 0x8000 =
  `0x01C0407D`, 0x8004 = 0, draws the clear colour. The second sets 0x8000 bit 21 (`0x01E0407D`)
  and 0x8005 = `0xD40D`: the word field (17:12) is the depth's first word, as a raw read's, and its
  channels carry the clear depth D, packed (A's start plane bits 21:8 = D 31:18, B's 19:10 = D
  17:8, G's 21:14 = D 7:0, R's 0; injected clears 0x80001000, 0x11223344, 0xA5C3E19F and 0 all
  decode). The masks ge.u sets with it, 0x800E = all bits and 0x800F = 0, aren't modelled
  (GUESS: the whole depth is written).
- **The rule** ([raster.c](../tools/re/repipe/raster.c) `tri_setup` / `raw_depth`,
  [raster.asm](../gfx/raster.asm) `tri_setup` / `raw_depth`): a first edge with no steps at all
  gives the direction by its own sign; a triangle drawn with 0x8000 bit 21 and 0x8005's word field on
  the depth's first word writes depth D at every pixel it covers, no compare, no colour (raster.asm
  makes it an ordinary depth-only Tri record: Z = D, no steps, compare 7 and the write). The
  corpus didn't change; CPU Eater draws to its end in the model, gfxview and live.

### The accumulation buffer

INFERRED 2026-11-12 from 4Dwm's live backgrounds X Logo and SGI Logo (`powerflip -Rs` on the root
window), the operations by injecting IRIS GL's command into X Logo's recording
(`build/bgtest3/bg3.mpgtrace`, no longer kept); ge.u addresses as above.
- **What powerflip does:** `-Rs` anti-aliases by jittering, and shows the sum as it builds: AC_CLEAR
  twice, then 8 passes, each a depth clear, the drawing, `acbuf(AC_ACCUMULATE, 1.0)`,
  `acbuf(AC_RETURN, 1/n)` (n the pass, 1..8) and a swap; then AC_CLEAR once more (the recording
  below). IRIS GL's `acbuf(op, value)` (OpenGL's `glAccum`) is FIFO u.lo 86, CP handler 0x3041, GE
  command `GE_ACBUF` (0x1E4). No corpus trace has u.lo 86; rec8 (2026-11-28, 0918's ucode) has
  powerflip's 19. ge.u's weights, read from its code (GE_ACBUF, sub_FFE7BAC0, and a 12-bit buffer's
  sub_FFE7DC48), are in re-hle.md "The accumulation buffer"; nothing is drawn without a buffer of 12
  or 24 (u.hi 4E, GE_ACBUFSIZE).
- **The storage:** powerflip's gconfig asks for one, and its pixel layout (0x8005's word fields,
  `0x1028440D`) puts the colour buffers in words 4-9, the accumulation buffer in 10-12 and the depth
  from 13 (programs without one: the depth at 10). Akeley's paper gives each pixel 16 words of 16
  bits (256K x 16 DRAMs per Image Engine, 12-bit colour). Words 10-12 are packed like a colour
  buffer's: alpha, B, G and R of 12 bits each (CONFIRMED 2027-01-01 from ge.u's clear, 6.5.22's
  `sub_FFE86030`), in the library's own colour units (**the units**, below): IRIS GL's 0-255, 16
  passes of a full colour (powerflip's eight: 2040), OpenGL's 0-4095, one (INFERRED: unsigned, as
  ge.u clamps AC_CLEAR's value to 0..4095). The models keep R, G and B as signed 16-bit values
  instead, which overflow later. GL puts the buffer's `acsize` / 4 words between the colour buffers
  and the depth ([Which words](#depth-z)), so with medium and large pixels it can lie further on:
  vl3's OpenGL visual 0x58 (0x4410, large pixels) clears words 13-15, after a colour buffer and two
  aux buffers (the aux buffers' place INFERRED from GL's arithmetic). The models take a clear of any
  of words 10 to d - 1 for the buffer's; with samples the words are others (**With samples**,
  below).
- **AC_CLEAR** (op 0) is a fill of words 10-12 from 0x8008-0x800A. The model sets the three
  accumulators to the fill's colour, decoded as for any fill (`raster.c` `fill`: `R.facc`;
  `raster.asm`: Fill [8] bit 4, no colour when the table writes none). ge.u rounds the value to a
  whole unit (of IRIS GL's 0-255) and clamps it to 0..4095, the same in every component (injected on
  both paths: 0.4999 -> 0, 0.5001 -> 1, 2.5 -> 3, 100 -> 100, 4095 and up -> 4095; negative, tried
  on the polygon path below, -> 0).
- **AC_CLEAR on a cut-up window:** with more than 12 rectangles (ge.u's check, [as the
  clear's](#clears-of-a-cut-up-window)) it is one polygon over the scissor, the clip IDs bounding
  it, 0x8000 = `0x01E0407D` (bit 21) and 0x8005 = `0xA40D`: the word field (17:12) is the
  accumulation buffer's first word, 10, as a raw depth write's is the depth's (the models take any
  word from 10 to d - 1 there; no stream has this clear past word 10). Its R, G, B
  and A start planes each carry the value as a colour: bits 47:25 = the value x 1024 (a colour
  plane's 10 fraction bits), rounded and clamped as on the fill path (the same injections). The
  model loads the accumulators with it at every pixel the polygon covers (`raster.c` `raw_acc`,
  `acc_poly` operation 6).
- **The other operations** each draw one polygon over the window with constant edges (as the
  [many-rectangle clear](#clears-of-a-cut-up-window), the clip IDs bounding it), 0x8000 =
  `0x01E0407D` (bit 21), a program at 0x8044 that names the operation, and the weight w in
  0x8008, unsigned: IRIS GL's value x 2^28 for accumulate and clear-accumulate, x 2^20 for return,
  multiply and add (add also sets 0x8009 = 0x10000); OpenGL's accumulate and clear-accumulate
  value is x 16 first, its add's x 4096 (re/hle-opengl.md "glAccum": ge.u's clamps and rounding).
  The programs, inverted, `b` the colour buffer read and `B` one written:

  | Operation (IRIS GL's op) | 0x8044 | The model (`raster.c` `acc_poly`) |
  |---|---|---|
  | 1 accumulate | `360c 0292 080c 019b 084c 089b 0000 8aa2` | acc += colour(b) x w >> 32 |
  | 2 clear-accumulate | `080c 001b 084c 089b 0000 8aa2` | acc = colour(b) x w >> 32 |
  | 3 return, IRIS GL's | `080c 0292 0000 0180 0000 0d80 0000 0d80 084c 0d92 0000 0880 0000 0d80`, then `0000 02aB` for each buffer, the last `82aB` | colour(B) = acc x w >> 16, clamped to 0..4095 |
  | 7 return, OpenGL's | `080c 0292 0000 0180 0000 0d80 0000 0d80 084c 0d92 0000 0880`, then the same | colour(B) = acc x w >> 20, clamped to 0..4095 |
  | 4 multiply | return's first ten, then `088c 0892 0000 8aa2` | acc = acc x w >> 20 |
  | 5 add | `360c 0292 3620 0180 0ce1 0880 0000 88a2` | acc += w >> 20 |

  The entries ending in `2` (`0292`, `0d92`, `0892`, `8aa2`, `88a2`) name the buffer's group of
  three words counted from word 4, 2 being words 10-12 (CONFIRMED 2027-01-01 from IRIX 6.5.22's
  programs: 4 for words 16-18, past two colour and two aux buffers, 0x8005 = 0x44D3; 3 for vl3's
  visual 0x58, words 13-15; 1 for a buffer straight behind one colour buffer). The models take any
  group from 1 on. (The model's operation 7 is OpenGL's GL_RETURN; its GEs send its 1-5 as IRIS
  GL's.) GUESSES: truncation (arithmetic shifts), saturation at 16 bits signed, add's addend (0x8009
  unused), no depth or stencil test, and the shifts themselves, which only the units (next) fix.
- **Which colour buffers** (CONFIRMED 2027-01-01 by injection, IRIX 6.2 and 6.5.22, both libraries,
  both sizes of buffer): accumulate and clear-accumulate read the buffer that reads take,
  glReadBuffer's or the bank in u.hi A2's last word, whatever is drawn into. Return writes every
  buffer drawn into, in the order of a draw's parts ([The draws' buffers](#the-draws-buffers)); with
  none drawn into the GEs don't send it, while the others go on. Blending and a colour mask change
  nothing in any of the programs (GL masks what is returned).
- **With samples** (CONFIRMED 2027-01-01 by injection, 6.5.22's ge.u in a window of the Multipipe
  SDK's demo with 4 and 8 samples, one and two buffers, mono and stereo): X offers a 12-bit and a
  24-bit accumulation buffer with its visuals of 12-bit RGBA with samples, 0x62 to 0x8D, and none
  with the 8-bit ones. The buffer is the last 3 or 6 words before the samples', whose first is c,
  0x8005's bits 11:6. Its clear is a fill of those words alone from sources 0 on (`3080 3089 b092`,
  words 16-18; `3050 3059 3062 306b 3074 b07d`, words 10-15), where every colour clear writes the
  samples' tags in word 1 too: so the models tell them (raster.c `acc24_clear`, raster.asm
  `td_fill`, for both sizes). The operations' programs are the ones above, at 0x8044 there too. They
  read and write the displayable buffers, and a pixel returned is tagged, its samples the colour
  returned (GUESS, as for a clear's pixel: nothing else would put the colour into the samples).
  Probe ac3.
- **The units** (INFERRED 2026-12-05, from both libraries' weights and clears). Neither library
  scales the value (below). ge.u's 12-bit routine gives OpenGL's accumulate and clear-accumulate
  weights 16 times IRIS GL's and its add's 4096 times, return's and multiply's the same, and
  OpenGL's glClear(ACCUM) (sub_FFE889C8) fills the buffer with glClearAccum's f x 4095, truncated to
  12 bits (a negative one two's complement; RGBA's four packed in the fill's three words), where
  IRIS GL's AC_CLEAR stores its value as it is. One arithmetic serves both if each library keeps the
  accumulators in its own colour units: IRIS GL's 0-255 (its colours, and AC_CLEAR's and AC_ADD's
  values), OpenGL's 0-4095 (its clear's 4095 a 1.0). Accumulate is then colour x w >> 32 (IRIS GL's
  1.0, 2^28, makes a 12-bit colour an 8-bit one; OpenGL's, 0xFFFFFF00 after ge.u's clamp, keeps it),
  add w >> 20 (IRIS GL's v, OpenGL's v x 4096), multiply acc x w >> 20, and return acc x w >> 20
  into 12 bits, which OpenGL's program does and IRIS GL's must do 16 times over: its seventh word,
  `0000 0d80`, which OpenGL's lacks (below), is taken as that x 16 (GUESS). The 24-bit routine
  agrees (below): its IRIS GL clear stores v, OpenGL's f x 2^23, and OpenGL's accumulate weight is
  again 16 times IRIS GL's against them. So IRIS GL's accumulate drops a 12-bit colour's low 4 bits,
  as the 8-bit pixels its acbuf was made for would have no such bits (truncated, GUESS), and
  OpenGL's GL_ACCUM 1.0 gives the colour less 1 above 0 (truncated, GUESS; rounding would give it
  back).
- **What the units rest on**, read 2026-12-03 (ge.u; re/hle-opengl.md "glAccum"; Ty: "the pixel
  depths change" with 2 and 4 RMs):
  - **Neither library scales the value:** libGLcore's `__glvenim_Accum` stores it as it is, and
    libgl's `gl_i_acbuf` too, unless its window state's word 0x160 is set, when it runs a software
    accumulation buffer instead (sub_F0E61CC: signed 16-bit accumulators of lrectread's 8-bit
    colours; "acbuf not allocated" without one).
  - **The 24-bit routine** (a buffer of acsize 24: 6.2's sub_FFE7CA20, 5.3's sub_FFE7BBA0; [The
    24-bit buffer](#the-24-bit-buffer)) keeps signed values, in offset binary (0x800000 is 0): IRIS
    GL's AC_CLEAR v + 0x800000, OpenGL's clear f x 8388607 + 8388608; accumulate's weight |v| x 2^8
    for IRIS GL, x 2^23 for OpenGL (v at most 65536); return's v x 2^24 into 0x800C, OpenGL's v /
    2048 first, and IRIS GL's return its own first bank entry (0xDA0 against OpenGL's 0x2A0). Each
    library's clear and return agree there, and OpenGL's accumulate is again 16 times IRIS GL's
    against them: the x 16 isn't the 12-bit buffer's (the units, above).
  - **The return programs differ by library** in the 12-bit routine too: IRIS GL's (the table above,
    powerflip's) has a seventh word, `0000 0d80`, that OpenGL's lacks (ge.u emits it when ctx +
    0x6BC0, the OpenGL flag, is 0). What the word does is unknown; the model takes it as a x 16 (the
    units, above; GUESS): IRIS GL's return, operation 3, shifts 16 where OpenGL's, 7, shifts 20.
  - **OpenGL's return is sent** (CONFIRMED 2026-12-04 by the raster stream): injected into bt2's
    state (5.3's ge.u) and in gt3's accum test (6.2's), the GEs draw the polygon with the program
    `080c 0292 0000 0180 0000 0d80 0000 0d80 084c 0d92 0000 0880 0000 82ab` (14 entries) and the
    weight (0x00100000 for 1.0). Both models draw it, as operation 7 (`raster.c` `acc_op`,
    `raster.asm` `acc_tab`).
  - **The bank count** is the number of banks return writes, 1-4 (the routines switch on it; the
    banks follow it: 5.3's 0x334C and 0x3364-0x3370, 6.2's 0x338C and 0x33A4-0x33B0). 6.2's
    GE_INIT_CONTEXT sets 1, bank 0. GE_LOADBANKS (IRIS GL's u.hi A2) sets it, and in 6.2 so does
    OpenGL's draw-buffer state, a bank for each buffer drawn (sub_FFED53A0: glDrawBuffer,
    glPopAttrib, p.hi 39's command).
  - **The pixel:** powerflip's layout, 0x1028440D, uses all 16 words of a 1-RM pixel (colour 4-9,
    accumulation 10-12, depth and stencil 13-15; bits 31:24 = 16). A 24-bit buffer's 6 words fit a
    1-RM pixel with one colour buffer (igl's single-buffered window on gt6: colour 4-6, the buffer
    7-12; [The 24-bit buffer](#the-24-bit-buffer)); with two, only a deeper one, 2 or 4 RMs (GUESS:
    the layout's word fields are 6 bits, up to 64 words, 4 x 16).
- **Other programs with 0x8000 bit 21** on a polygon with a constant first edge, neither an
  operation here nor a raw write of the accumulation buffer or [the
  depth](#clears-of-a-cut-up-window), are not drawn (ge.u's whole-window programs not decoded yet),
  but for two kinds: in the plane state one is ge.u's plane clear under a plane mask, drawn in the
  planes ([Overlay, underlay and popup planes](#overlay-underlay-and-popup-planes)); and with
  0x8005's word field on the colours (bits 17:12 = 4) it is a colour's in a window with a stencil,
  which is all that bit 21 says there. IRIS GL's patterned clear sends the same words but for that
  bit and 0x8004 in windows with and without a stencil (CONFIRMED 2027-01-01 by injection on 5.3,
  6.2 and 6.5.22: probe cl6).
- **The emulator:** the accumulators are the frame buffer image's fourth band; `raster.comp` reads
  and writes it in place, at the entries that use it (the rest of a pixel stays in registers through
  a batch: nothing is held for the band). `raster.asm` `acc_op` matches the programs and `acc_fill`
  makes a 2-entry Tri record, flag 64 (the operation in [10] bits 10:8, the weight in [20], the
  buffer read or those written in [19]: [gfx.inc](../gfx/gfx.inc)); `raster.comp` `acc` is
  `raster.c`'s arithmetic. The clear on a cut-up window (`raster.asm` `raw_acc`) is the same record
  with operation 6 and the value in the colour, [5..7], which `raster.comp` stores as a fill's.
- **Checked:** X Logo (`build/bgtest3/bg3.mpgtrace`) and SGI Logo (`build/bgtest2/bg6.mpgtrace`, no
  longer kept; script `build/old/p4/bg6.txt`) draw their logos anti-aliased in the model; gfxview
  equals the model on every pixel and plane, the accumulation buffer's included (and on CPU Eater's
  recording, which has none). Neither uses clear-accumulate, multiply or add: injected after X
  Logo's first frame (`repipe ... --inject 10 OPS --tag 0x86 --whole`: 2 0.5, 4 1.5, 5 0.125, 1
  0.25, 3 1.0), two pixels worked by hand give the model's values (R 2506 -> 1253 -> 1879 -> 2390 ->
  3016, returned), and gfxview equals the model on every pixel and plane. Live, under the validation
  layers: both logos draw, their regions of the exit screen identical to the replays'.
- **Checked, the cut-up clear:** a session by hand, recorded (`build/bgsw/sw1.mpgtrace`, no longer
  kept): SGI Logo at login, X Logo, SGI Logo, then SGI Logo again, with the Background panel, xclock
  and the icons open. The first program's clears were fills; from the second on, every clear was the
  polygon. The model draws the second SGI Logo clean, and gfxview equals it on every pixel and
  plane, the accumulation buffer's included, under the validation layers (BREAK, synchronization):
  the whole recording, a cut after the second SGI Logo's last pass, and clears of 100 and 3 injected
  at the 22nd acbuf (the root window's 1143789 visible pixels loaded, the other windows' kept).
  Live, 4Dwm's X Logo, then SGI Logo, are drawn clean.
- **Checked, the units** (2026-12-05, offline, the validation layer's logs empty): rec8 (powerflip's
  eight passes, 0918's ucode) replayed to its last AC_CLEAR, gfxview equals the model on every pixel
  and plane; against the 12-bit units, 786,757 pixels of the frame moved, by 15 / 4095 at most (the
  low bits IRIS GL's accumulate drops), and the accumulators hold a sixteenth (2040 for eight passes
  of a full colour, where 32760 was). gt6's ogl accum cell (glClearAccum, GL_ACCUM 0.5 twice,
  GL_MULT 1.5, GL_ADD -0.05, GL_RETURN 1.0, on IRIX 6.2): venice JIT returns the image within 3 /
  4095 of venice HLE's in the colours and the accumulators, where it returned nothing and its
  accumulators had saturated at 32767; probe ac1, venice JIT equals venice HLE.
- **Checked, the buffers** (2027-01-01, offline): probes ac2 (loads from either buffer with the
  other drawn into, returns into one, the other and both, both sizes, either bank on display) and
  ac3; the program draws venice JIT's streams as raster.c does, byte for byte. Until then venice JIT
  returned into one buffer, venice HLE loaded from the one drawn into, and in a multisampled window
  venice JIT lost the clear.
- **OPEN:** a 12-bit buffer straight behind one colour buffer in a layout without samples (0x434A,
  words 7-9; made by injection, no visual seen has it): its operations are drawn, its clear is taken
  for the second colour buffer's. AC_CLEAR on a cut-up window in a multisample layout.

### The 24-bit buffer

DECODED 2026-12-05 from IRIX 6.2's ge.u (GE_ACBUF's routine for a buffer of acsize 24,
sub_FFE7CA20; 5.3's, sub_FFE7BBA0, not compared) and by injecting every operation and sign of both
libraries into gt6's igl acbuf cell, the programs and registers read off venice JIT's raster stream;
the arithmetic INFERRED from the weights.

- **Who gets one:** igl's acbuf cell on gt6 (IRIX 6.2, a single-buffered RGB window) asks
  `acsize(24)` and gets it on 1 RM (getgdesc's acbuf bits 24, getgconfig -24): its pixel has one
  colour buffer, words 4-6, and the buffer in 7-12. A double-buffered small pixel on 1 RM has no
  room (colour 4-9, then 6 words would take the rest); probe a24 gives gt3's double-buffered accum
  cell one anyway, by u.lo BD's word 8 (24 for 12), to see OpenGL's weights and return (whether
  IRIX offers such a visual on 1 RM: not looked at).
- **The storage** (INFERRED from the clears' fills and the programs' word fields): six pixel words
  from the colour buffers' end a (7 after one buffer, 10 after two; or d - 6, which the models take
  for a medium or large pixel's buffer past aux buffers, as GL puts the buffer's `acsize` / 4 words
  just below the depth, [Which words](#depth-z)), R, G and B's high 12 bits in a..a+2 and their low
  12 bits in a+3..a+5, each group packed as a colour buffer is, a value in offset binary (0x800000
  is 0). The emulator keeps the low 12 bits in the frame buffer's fourth band (the 12-bit buffer's)
  and the high 12 bits in a fifth, at x + 5120 (`raster.c` `acc` and `acchi`).
- **Clears** (AC_CLEAR, glClear's ACCUM_BUFFER_BIT, and multiplying by 0) are fills of words a..a+5
  from sources 0-5, source pair k (0x8008 + 2k, 0x8009 + 2k) two words, P[31:24]:P[19:12] then
  P[7:0]:Q[27:20] (the lanes a 12-bit colour clear's take; DECODED by injection: AC_CLEAR 100 and
  -5, glClearAccum 0.5, -0.25, 1, 0 and -1, 0, 0.999, -0.5). IRIS GL's value is round(v) + 0x800000
  in all three, clamped to 0..0xFFFFFF (AC_CLEAR -40: 0x7FFFD8); OpenGL's each component's f x
  8388607 + 8388608 in single precision, truncated, clamped (0.5 0xC00000, -0.25 0x600000, 1
  0xFFFFFF, -1 1, 0.999 0xFFDF3A, -0.5 0x400000; INFERRED from the fills). There is no alpha.
  `raster.c` `acc24_clear`; `raster.asm` `td_fill`, a Fill with rowmask bit 5, the value in
  [11..13].
- **The operations** each draw one polygon over the window, as the 12-bit buffer's do, with their
  own programs at 0x8044 (`raster.c`'s `A24` templates: H and L the groups' numbers counted from the
  first colour word, H = (a - 4) / 3 and L = H + 1; C the colour buffer accumulate and load read,
  ge.u's 0x33D0; B a bank return writes, 0x33A4, one entry more for each further bank) and weights
  in 0x8008-0x800C, which ge.u computes in double precision from the value v (IRIS GL's op, OpenGL's
  `(op & 15) + 1`; v clamped to +-2^24), c being the colour's 12-bit component and u the value:

  | Operation | Weights | The model |
  |---|---|---|
  | 1 accumulate | W = round(min(\|v\|, 65536) x 2^8), IRIS GL's, or x 2^23, OpenGL's, at most 0xFFFFFF; 0x8008 = W << 8 \| 0x80, 0x8009 = 0x10000 | u +- c W >> 12 |
  | 2 clear-accumulate | as accumulate | 0x800000 +- c W >> 12 |
  | 5 add | W = round(\|v\|), IRIS GL's, or round(\|v\| x 2^23), OpenGL's; 0x8008 = W << 8 | u +- W |
  | 4 multiply, 0 < \|v\| < 1 | K = round((1 - v) 2^23), M = round(\|v\| 2^24); 0x8008 = K << 8, 0x8009 = 0x10000, 0x800A = M << 8 | K +- u M >> 24 |
  | 4 multiply, \|v\| > 1 (at most 4194303) | A = (1 - 1 / v) 2^23, A' = floor(A), F = round(\|v\| (A - A')), i = floor(\|v\|), f = round((\|v\| - i) 2^24) (2^24: i + 1 and 0); 0x8008 = A' << 8 \| F >> 16, 0x8009 = F << 16, 0x800A = i << 8 \| f >> 16, 0x800B = f << 16, 0x800C = 0 | (u - A') V >> 24 - F, or (A' - u) V >> 24 + F, V = i 2^24 + f |
  | 4 multiply by -1 | none: its own program | 0x1000000 - u |
  | 4 multiply by 0 | a clear to 0x800000 (above) | |
  | 4 multiply by 1 (0.9999995 < v < 1.0000005) | nothing sent | |
  | 3 return | v clamped to 0..1 (OpenGL's v / 2048 first), R = round(v 2^24); 0x800C = R << 8 \| 0x80; R = 2^24 has its own program | colour = (u - 0x800000) R >> 24, IRIS GL's >> 20, clamped to 0..4095 |

  A negative value has its own program for each but return (+- above: the -). round is ge.u's
  sub_FFE7F900, the sign times floor(\|x\| + 1/2), and floor its sub_FFE7F998: x + 2^24 with the
  double's low 28 bits cleared, less 2^24, which is a floor but for values within 2^-29 below a
  whole number, which go up (multiplying by -2.5 needs it: F = 1, as the GEs send). 1 / v is frcp
  and three Newton steps (venice HLE: a division and one more step, INFERRED to agree). IRIS GL's
  return shifts 20 where OpenGL's shifts 24: its first bank entry is `0da0` where OpenGL's is
  `02a0`, taken as a x 16, as its 12-bit return's extra pair (GUESS). Truncation in the products and
  saturation at 0 and 0xFFFFFF are GUESSES. The units come out as the 12-bit buffer's ([The
  units](#the-accumulation-buffer)): IRIS GL's 1.0 makes 4095 into 255, its return x 16 gives it
  back, and OpenGL's buffer holds 1.0 as 2^23, its clear's f x 8388607.
- **The emulator:** `raster.c` `acc24_op` matches the programs and `acc24` does the arithmetic;
  `raster.asm` `acc_op` hands the programs the 12-bit table doesn't know to `acc24_op` (its table
  `a24_tab` has the same templates, as numbers of the pairs of words in `a24_pair`), and `acc_fill`
  makes a 2-entry Tri record, flag 64, operation 0, the operation in [21], 0x8008-0x800C in [11..15]
  and the buffer in [19]; `raster.comp` `acc24` (`a24get`, `a24set`) is `raster.c`'s arithmetic in
  64 bits. venice HLE (`hlegl.asm` `hgl_acbuf`) computes ge.u's weights (`a24_conv`, `a24_rnd`: its
  two rounding routines) and sends the same records (`acc_emit`, the operation | 0x100; its clears
  operation 9, the value in [11..13]), and `hgl_glclear` OpenGL's clear.
- **Checked** (offline, the validation layer's logs empty): the model against the arithmetic by hand
  on the injections (IRIS GL 24 cuts, the igl cell's own operations 8, OpenGL 23); gfxview equals
  the model on all 55 cuts, every plane and both accumulation bands. Probe a24 (OpenGL in gt3's
  accum cell, a 24-bit buffer given: glClearAccum, then a quarter each of GL_LOAD, GL_MULT 2.5,
  GL_ADD, GL_RETURN; GL_LOAD -0.5, GL_MULT -1, GL_ADD, GL_RETURN 1.5; GL_ACCUM, GL_MULT 0.6,
  GL_RETURN; GL_LOAD, GL_MULT 0, GL_ACCUM 0.8, GL_MULT 1, -2.5 and -0.25, GL_ADD, GL_RETURN): venice
  HLE equals venice JIT in every accumulator but where the colours they accumulate differ, and in no
  returned colour visibly. Probe a24i (IRIS GL in igl's cell: AC_CLEAR -40, a smooth polygon, then
  every operation and sign in quarters): every pixel of both modes is the arithmetic above applied
  to its own colours (simulated from the polygon drawn alone); venice HLE's polygon is one 12-bit
  step off venice JIT's on 3,840 of 3,969 pixels (its shading, invisible), and as the polygon's
  colours sit at the 64-step boundaries of its 64-pixel gradients, IRIS GL's units (an accumulator
  unit returns as 16 / 4095) carry most of that to 12 or 16 / 4095 in the returned colours: 1,584
  pixels at 16 / 4095.
- **OPEN:** AC_CLEAR on a cut-up window (ge.u's polygon path) with a 24-bit buffer; 5.3's routine;
  frcp's table. Returns to banks 2 and 3, a stereo window's right buffers, are left out ([The draws'
  buffers](#the-draws-buffers)).

### Stencil and the clear commands

Found by injecting the GL libraries' own commands (their FIFO tags read from `libgl.so`'s
`gl_i_*` and `libGLcore.so`'s `__glvenim_*` functions) with [glinject.py](../tools/re/glinject.py)
from newtoy's, ideas' and backtrace's states. The registers are DECODED; the test itself (what
the raster does with them) is GUESSED from GL's definition, since no program in the corpus draws
with stencil planes.

**OpenGL sends GL's own enums** (Ty's recollection, confirmed): `glEnable(cap)` is u.lo 98 = the
cap (0x0B71 GL_DEPTH_TEST, 0x0B90 GL_STENCIL_TEST, 0x0BE2 GL_BLEND, 0x4000 GL_LIGHT0 ...),
`glDisable` u.lo 99; the CP / GE microcode takes them as they are. The OpenGL calls found:

| GL call | FIFO | What the raster sees |
|---|---|---|
| `glStencilFunc(func, ref, mask)` | u.lo A5: func (0x0200 GL_NEVER .. 0x0207 GL_ALWAYS), ref, mask | 0x8003 = mask << 24 \| ref << 16 \| (func - 0x200), the ops kept |
| `glStencilOp(fail, zfail, zpass)` | u.lo A6: GL_KEEP 0x1E00, GL_ZERO 0, GL_REPLACE 0x1E01, GL_INCR 0x1E02, GL_DECR 0x1E03, GL_INVERT 0x150A | 0x8003 bits 5:3 fail, 8:6 zfail, 11:9 zpass as IRIS GL's ST_* (0 keep, 1 zero, 2 replace, 3 incr, 4 decr, 5 invert); with the depth test off the GE puts zpass in the zfail field |
| `glStencilMask(m)` | u.lo 84 (as `swritemask`) | 0x8004 bits 13:6, the mask cut to the window's stencil bits, or with multisampling on to its samples' (CONFIRMED 2027-01-01: [re/hle-irisgl.md](re/hle-irisgl.md#write-masks-ulo-82-uhi-00-ulo-83-ulo-84)); before a stencil image also 0x800E bits 19:12 ([Stencil images](#stencil-images)) |
| `glClearStencil(v)` | u.lo 8A | (the next clear's value) |
| `glClear(mask)` | u.lo 87: GL_DEPTH_BUFFER_BIT 0x100, GL_STENCIL_BUFFER_BIT 0x400, GL_COLOR_BUFFER_BIT 0x4000 | a fill per buffer: the stencil one writes pixel word d + 2 with ops 2, 0, 5 (a masked write) from 0x800A = write mask << 24 \| value << 12 |
| `glColorMask(r, g, b, a)` | u.lo A4 | 0x800E / 0x800F: 12 bits per component, A at 0x800E[31:20], B [19:8], G 0x800E[7:0] : 0x800F[31:28], R 0x800F[27:16] (all on: 0xFFFFFFFF / 0xFFFF0000, the value everywhere in the corpus); on triangles: [Colour masks](#blending) |

IRIS GL's (no stencil planes in newtoy's or ideas' windows, so the stencil writes show nothing):

| GL call | FIFO | What the raster sees |
|---|---|---|
| `stencil(enable, ref, func, mask, fail, pass, zpass)` | u.hi 4C: word 0 = mask << 24 \| (ref & 0xFF) << 16 \| zpass << 9 \| pass << 6 \| fail << 3 \| func (3 bits each; SF_* / ST_* of `GL/glconsts.h`), word 1 = enable (GL sends 1 only with stencil planes: `stensize` > 0) | 0x8003 = word 0 unchanged; 0x8000 bit 12 = enable (0x6000 -> 0x7000 in both states) |
| `swritemask(m)` | u.lo 84 = m & 0xFF | 0x8004 written again, its bits 13:6 as above: 0 in both states, which have no stencil planes |
| `sclear(v)` | u.lo 85 = 1, then 1, v | nothing (no stencil planes); with them (u.hi 3E word 1, the stencil bits, not 0: igl's window on the Crimson, probe sc1) the stencil's fill, v's low 8 bits through `swritemask`'s mask |
| `zclear()` | u.lo 85 = 2, then 0, 0 | the depth clear |
| `clear()` | u.lo 85 = 3, then 0, 0 | the colour clear; `czclear` sends 85 = 3 with 1 and the colour |
| `czclear(c, z)` | u.lo 85 = 4, c, z, then 85 = 3, 1, c | the depth and colour clears |

So u.lo 85's first word picks the clear (1 stencil, 2 depth, 3 colour, 4 colour and depth); the
words after it are a flag (1: the value follows, 0: the current one) and the value.
ideas clears with `clear()` then `zclear()` every frame; newtoy's trace has one `stencil` call,
with enable 0. 0x8003 was already written at raster init (0 by the PROM and X; 3 by X and GL,
probably the init's default; backtrace's state has 0xFF000007: mask 0xFF, ref 0, GL_ALWAYS).

**The test** ([raster.c](../tools/re/repipe/raster.c) `frag_stest`, frag.glsl `zs_test`; GUESSED
from GL's definition): with 0x8000 bit 12 set, a triangle's pixel passes when (ref & mask) func
(stencil & mask); a failing pixel takes the fail op and isn't drawn. Then the depth test (when
on): a failing pixel takes the zfail op and isn't drawn; one that passes takes the zpass op and
is drawn. The ops go through the write mask; incr / decr clamp to 0..255; 6 and 7 keep. The
stencil is 8 bits, pixel word d + 2 (backtrace's layout word 0x0A28428A has d = 10; the stencil
clear writes word 12, the third word of GL's 32-bit-Z depth / stencil block). A fill entry on
that word with op 0, 2, 3 or 5 writes it (the source's value bits 19:12 where its mask bits
31:24 are set; op 3 the same is a GUESS); a table that writes nothing else draws nothing else.

[steninject.py](../tools/re/steninject.py) checks the path from backtrace's trace (regress.py
runs it): its GEs derail before backtrace stencils anything (below), so the commands are
injected at its first `u.lo 5F` primitive, with the depth test off: the stencil cleared to 0,
one of its own primitives drawn with GL_ALWAYS / REPLACE 1, then another three ways (GL_ALWAYS /
INCR for its footprint, GL_EQUAL 1 / INCR, GL_NOTEQUAL 1 / fail INVERT). The model leaves
exactly the stencil GL's rules give (14,127 pixels, 10,008 of them over the first primitive),
and gfxview's planes equal the model's. That checks the decode through the real GE microcode
and the emulator against the model; the test's rules against hardware remain unchecked.

**backtrace** (`/usr/demos/bin/backtrace`, OpenGL; it wants `./data/floor.rgb`, which isn't on the
CD's image, so a stock texture is linked there). `bt2` is in the corpus: the floor drawn into the
stencil (GL_ALWAYS / REPLACE 1, colour masked) and the reflections drawn where it isn't 0
(GL_NOTEQUAL 0), emulator equal to the model plane by plane. Open there: the floor untextured; not
checked against what the demo should look like.

**0x8005 and 0x8000's low bits.** 0x8005 is the pixel layout ([Which words](#depth-z)); the X
server's 0x4000 (no depth) and GL's 0x4287 / 0x434A come with low bits 0x7C / 0x7D. GL's `loadbanks`
(u.hi A2) makes the GE rewrite both. ideas doesn't call `stencil`; it calls `mssize` / `zbsize` only
from its popup menu (32-bit Z, or 4 / 8 / 16 samples), so its run never changes the layout itself.

#### The stencil clear's stray bits

With multisampling on, ge.u clears the stencil by a routine of its own (0xFFE858B0 in 6.5.22's). It
does nothing without stencil bits or under glStencilMask(0). Else it adds its entries to the fill's
program and sends 0x800A = mask << 24 | value << 12 (CONFIRMED 2026-12-31 from its code, which is
the same but for addresses in all 136 ge.u files that have it, from patch 1442 for IRIX 6.2 to
6.5.22):

- **RGB 8/8/8**, one stencil bit: the mask is 0xFF for any value but 0, else 0, and op 6 on word 4,
  with more than 8 samples on word 6 too, writes bits 31:24. The routine never sets the value here:
  it sends whatever an earlier command left in that place of the GE's stack. A word larger than
  0xFFF runs into the mask.
- **12-bit colour**: ops 2, 2, 5 and 7 on the word after each pair of samples' depths, the mask
  glStencilMask's bits that the window has, the value its low byte. The models don't carry this one
  out: under venice JIT such a window's stencil keeps what it held (OPEN).

**SGI's demo Smoke & Mirrors** shows what the stray word does. It clears the stencil before each of
its three mirrors, before the second and the third right after glDisable(GL_CLIP_PLANE0), and that
command saves its argument, 0x3000, in this very place (CONFIRMED: the C model of the GEs told who
had written the word that each clear of a recording read). 0x3000 << 12 is 0x03000000, so samples 0
and 1 hold a 1 all over the window. The program counts the layers of its mirrors in the stencil
(ALWAYS / INCR, EQUAL 1 / INCR, EQUAL 2): two of the four samples count wrong, and the reflections
spill half transparent over the walls. venice JIT and the C model both draw that, and by the code a
real RealityEngine² under this microcode does too (INFERRED). venice HLE clears to what the program
asks for.

**OPEN: counting in one bit.** That program counts to 3 in a window with one stencil bit. The models
count in 8 bits and write through the mask's one, so INCR takes 1 to 0, and they compare all 8 bits
of the reference (ge.u sends it uncut). GL has INCR stop at the largest value the planes hold, and
cuts the reference to them. What the raster managers do isn't known. venice HLE keeps 8 stencil bits
in every window, and draws the demo's mirrors in mirrors as they are meant.

### Blending

INFERRED 2026-11-01 by injection; the arithmetic is a GUESS.
- **The rounding** (FITTED 2026-12-02 through venice HLE, gl.frag `blend`): (s x sf + d x df) / 4095
  rounded, not truncated, brought SGI's images of newtoy's two blended tests closer (round_pnts 64.2 ->
  65.6%, tex_loop_blnd_2 76.4 -> 77.7% of their drawing areas equal; truncated they leaned a step dark).
  raster.c `blend_px` and raster.comp still truncate (changing them moves approved screens: not done).
  A smooth primitive's coverage times its alpha stays truncated (rounded matched fewer pixels).
- **What was injected:** every valid glBlendFunc x glBlendEquationEXT pair (470 of them), from
  backtrace's state, before one of its own primitives.
- **Where it shows:** the bits that glBlendFunc changes are only in the plane table at 0x8044.
- **The model:** [raster.c](../tools/re/repipe/raster.c) `blend_state` / `blend_px`.
- **The emulator:** `raster.asm` `tab_blend`, and the shader's `blend`.

**The program.** ge.u compiles the blend state into the list at 0x8044, the triangles' program
in the IMP microcode (in a multisample layout at 0x8040: [The program in a multisample
layout](#the-program-in-a-multisample-layout)). Its entries are 16 bits, stored inverted and high
half first, and the stored bit 15 is clear on the last entry. Inverted:

| Entries | Blending |
|---|---|
| `0000 807x` (two) | off; also sfactor ONE with dfactor ZERO, under any equation up to IRIX 6.2 as shipped (ge.u skips blending even for reverse subtract, where GL would give -src, 0 once clamped); 6.2's rollups blend it under reverse subtract ([Reverse subtract's operands](#reverse-subtracts-operands)) |
| sfactor, `0001`/`0011`, dfactor, `0C81`/`0C91`, `0000`, the equation | on |
| sfactor = `2004 0001 3204 0C91 0D04 0E01`, then dfactor ... | GL_SRC_ALPHA_SATURATE: min(As, 1 - Ad) computed in the program |

- **Which entry is which factor:** the low byte. 0x04 is sfactor, 0x0C dfactor. sfactor comes
  first, except under reverse subtract.
- **The factor's value:** bits 13:12 are the use (0 zero, 2 the operand, 3 one minus the operand).
  Bits 11:8 are the operand:
  - 0 / 2: the source / destination alpha, under every equation; IRIX 5.3's ge.u sends them
    exchanged under reverse subtract: [Reverse subtract's operands](#reverse-subtracts-operands).
  - 1 / 3: the source / destination colour.
  - 0xC / 0xD: the constant alpha / colour.
  - 6: none, so GL_ONE is "one minus none".
- **The equation:** the entry whose bits 11:8 are 8 (add), 9 (subtract; reverse when dfactor's entry
  comes first) or 0xE (min, or max with bit 7 set), with low 7 bits 0x21 or 0x11. Bit 0 names the
  buffer written, 0x88A1 buffer 1 and 0x88A0 buffer 0, and a draw into both has such a program for
  each ([The draws' buffers](#the-draws-buffers)). Going by 0x21 alone, every other frame of a
  double-buffered blended program went unblended: SolidView's piston flickering between solid and
  glassy (2026-11-05). Without a colour mask it is the last entry: 0x08A1, 0x09A1, 0x0E21, 0x0EA1.
  Under a mask its low byte is 0x91 / 0x11 (the result goes to the merge, below). For min and max
  the factor entries are ONE / ONE.
- **Factors GL 1.0 doesn't allow on a side** (GL_SRC_COLOR as sfactor, GL_DST_COLOR or
  saturate as dfactor): the primitive isn't drawn at all.
- **Saturate under reverse subtract:** ge.u sends ZERO.
- **Bit 0 of the other entries follows the buffer too** (2026-12-04, gt3's polysmooth): the
  table's entries are buffer 1's. Buffer 0's (SATURATE, ONE) is `2004 0000 3204 0C90 0D04 0E00
  360C 0F90 0000 88A0`. Both models take 0x0E00 or 0x0E01 (raster.c `blend_state`, raster.asm
  `tab_blend`).

The middle entries (`0001` / `0011`, `0C81` / `0C91`) change with whether a factor needs the
destination or the constant. They aren't needed to read the mode.

**Colour masks** (glColorMask, INFERRED the same way: every mask, with and without blending).
- **The program:** a mask that isn't all on makes the program read, modify and write. It gets an
  entry 0x0F0C (0x0F04 under reverse subtract), and its last entry becomes 0x8FA1 (stored
  0x705E), "merge under the mask". Without blending the program is
  `3604 0000 0F0C 0191 0000 8FA1`; with blending, it's the blend program with the equation
  written to the merge.
- **The masks:** 0x800E / 0x800F, 12 bits per component: A = 0x800E[31:20], B = 0x800E[19:8],
  G = 0x800E[7:0]:0x800F[31:28], R = 0x800F[27:16]. All on is 0xFFFFFFFF / 0xFFFF0000. The
  model reads them only when the program merges.
- **A masked pixel:** keeps the stored colour's bits wherever its channel's mask is clear, in
  every buffer written. That covers triangles, textured or not ([raster.c](../tools/re/repipe/raster.c)
  `put`; the shader's `put`, from the entry's [25..26]).
- **Colour-index masks**: ge.u writes a colour index's mask M into the same
  merge, 0x800E = 0 and 0x800F = M << 16, and sends the merge program whenever M isn't 0xFFF
  (CONFIRMED from IRIX 6.2's ge.u, sub_FFEA7548, and gt5's stream: ci_indexmask's
  glIndexMask(0xF0) wrote 0x800F = 0x00F00000 and `3604 0000 0F0C 0190 0000 8FA0`). M is
  glIndexMask's mask & int(u.hi 50's largest index + 1/2) in OpenGL (u.hi 50 itself sets it to
  every bit of the window's), `writemask`'s as libgl sends it in IRIS GL, so an 8-bit window's
  every draw merges under 0xFF. Both models merge the index (the red field: R's mask) on
  triangles and edge primitives, the stored index keeping its bits where M is clear (INFERRED:
  that the image engine merges an index as it merges R), and fills (ge.u's
  colour-index clears: [Masked writes](#masked-writes-glclear-under-glcolormask))
  ([raster.c](../tools/re/repipe/raster.c) `mask_state`, `put`; raster.asm `mask_here`;
  frag.glsl `put_px`). ci_indexmask is the GL result under it, but for the GEs' third vertex
  ([re/hle-opengl.md](re/hle-opengl.md#colours)).
- **Fills** (clears) under a mask
  ([Masked writes](#masked-writes-glclear-under-glcolormask)).
- **backtrace:** masks its floor's stencil pass (0, 0, 0, 0), and draws each light's shadow of
  the sphere (a teardrop in grey 0.0625) into that light's channel only. Masked, each is tinted
  toward its light's complement (cyan for red, yellow for blue, magenta for green).

**The rest.**
- **glBlendColorEXT's constant:** in 0x800C / 0x800D, 12 bits per component (table above), in
  the same layout as glColorMask's 0x800E / 0x800F. ge.u converts each float as x 4095, truncated.
- **The source alpha:** the fourth colour plane, 0x1E / 0x1F / 0x20, in R's form. INFERRED from
  IRIS GL triangles with known vertex alpha (alpha 1 starts at 0x7FF8, 0.5 at 0x3FFC).
  [shadeinject.py](../tools/re/shadeinject.py) checks all four planes against ge.u's vertex
  table: 100 random smooth triangles exact. A triangle takes the plane per pixel when alpha's
  own steps aren't 0, and the start value's 12-bit integer part when they are.
- **The destination alpha** is the pixel's alpha planes, and the result's alpha is written to
  them ([Destination alpha](#destination-alpha)).
- **The arithmetic:** per 12-bit channel, the alpha's too, (s fs + d fd) / 4095 (or the
  difference, or min / max), truncated and clamped to 0..4095. GUESS.
- **Not blended:** colour-index pixels, the popup planes, and buttonfly's labels (a textured
  triangle under its label rule keeps the texel's own alpha blend, below). Other textured triangles
  blend with the A plane times the texel's alpha, except under a decal.
- **In the emulator:** a blended triangle's Tri record has [22..24] set (gfx.inc).

[blendinject.py](../tools/re/blendinject.py) checks the decode in the regression. From the same
state as the stencil check, it draws one of backtrace's primitives over another and compares
every footprint pixel with GL's blend of the two. It runs ten modes: add, multiply, screen,
(1 - dst colour, src colour), subtract, reverse subtract, min, max, constant colour and constant
alpha. gfxview's planes equal the model's on all twelve streams. Source-alpha modes aren't in it,
because backtrace's primitives are lit and their alpha isn't known there. Reverse subtract's alpha
factors are checked in IRIX 6.2's state instead ([Reverse subtract's
operands](#reverse-subtracts-operands)).

**backtrace** blends twice:
- The spotlight pools: glBlendFunc(GL_ONE, GL_ONE), in-band, after glEnable(GL_BLEND).
- Its sphere: (GL_ONE_MINUS_SRC_ALPHA, GL_SRC_ALPHA).

With blending, both look like light and glass. Not yet checked against what the demo should
look like.

**Texturing, revisited.** `tex_on`'s "kind-0xD entry" is this program's sfactor = GL_SRC_ALPHA
entry (stored 0xDFFB). buttonfly's texture-5 program is exactly SRC_ALPHA / ONE_MINUS_SRC_ALPHA.
So the texturing switch is still a GUESS that happens to fit buttonfly, where only the labels are
both textured and blended. Enabling GL_TEXTURE_2D with no texture bound draws nothing, so the
real switch wasn't found that way.

#### Reverse subtract's operands

INFERRED 2026-12-11 from ge.u's code and SGI's release note; IRIX 6.2's checked in the regression.

A factor entry's operand (bits 11:8) names the same value under every equation: 0 / 1 the
fragment's alpha / colour, 2 / 3 the stored pixel's. Those are the codes of the entry's low byte,
its multiplicand, shifted left 2 (0x04 the fragment's colour, 0x0C the stored pixel's). What
differs between releases is how ge.u sends the alpha factors under reverse subtract:

| ge.u | Under reverse subtract |
|---|---|
| IRIX 5.3's (`sub_FFE993B0` in ge12) through patch 918's (ge19), and 6.2's as shipped (ge20) | SRC_ALPHA as the alpha of the first entry's side, DST_ALPHA as the second's: 2 and 0, since the dfactor's entry, the stored pixel's, comes first. sfactor ONE with dfactor ZERO isn't blended (`0000 807x`): the fragment is written. |
| IRIX 6.2's RealityEngine rollups, patch 1442 (ge21) on (`sub_FFE952B0` in 2739's ge23) | SRC_ALPHA as 0 and DST_ALPHA as 2 (ONE without alpha planes), as under every other equation. (ONE, ZERO) is blended, GL's 0 - S (the test at FFEA4490 in 1442's ge.u, FFEA45F0 in 2739's). |

Why the operands, not the 5.3 programs, are taken as the hardware's:
- **The colours:** every release builds a colour factor from the other entry's low byte shifted
  left 6, so the operands 1 and 3 name the fragment's and the stored pixel's colour whichever
  entry comes first (DST_COLOR as sfactor is 3 under reverse subtract as under add, in gt3's and
  bt2's programs alike).
- **The alpha planes:** 918's and 6.2's as shipped send ONE for operand 2 where the window has no
  alpha planes. Under reverse subtract that is SRC_ALPHA's: ge.u took 2 for the stored alpha even
  where it sent SRC_ALPHA as 2.
- **The release note:** SGI's for patch SG0002739, which replaces 1442, 1702 and 2038, lists a fix
  for "Incorrect handling of GL_FUNC_REVERSE_SUBTRACT_EXT blend function" (bug 370840). It doesn't
  say whether that is the alphas, (ONE, ZERO), or both; 1442's ge.u changes both.
- **The programs:** ge.u's programs for every glBlendFunc pair under each equation, written from
  gt3's state (2739's ge.u) and from bt2's (5.3's), 2026-12-11. Read as they are, all of gt3's
  decode as their GL calls, but saturate's (ge.u sends ZERO: above). With 0 and 2 exchanged under
  reverse subtract, the 92 with an alpha factor decode exchanged. bt2's are the other way round.
  Some of 5.3's reverse-subtract programs use the stored pixel with no read flagged at all (bit 4
  of an entry's second half, `0010` / `0C90`): (ONE, DST_ALPHA) is `200C 0001 3604 0C81`. Under
  any reading of the operands, 5.3's flags don't follow them.

Both models read the operand as it is (raster.c `blend_factor`, raster.asm `blend_factor`). So
6.2's programs from patch 1442 on draw GL's result, and IRIX 5.3's draw the alpha factors
exchanged against the GL call, as the hardware would by this reading. The models don't look at
the read flag, so they take the stored pixel where 5.3's program flags no read; what the hardware
multiplies there is a GUESS. venice HLE draws the GL call in every release ([Open
questions](#open-questions-and-codecomment-disagreements)).

regress.py's "rsub alpha factors" checks it in gt3's state
([re-tests.md](re-tests.md#checking): "Reverse subtract's alpha factors").

### Destination alpha

Carried out 2026-12-06 in both raster models and venice HLE. Every colour buffer keeps 12 bits of
alpha a pixel, the alpha planes, in its first pixel word above B's top 4 bits (word 4's bits 15:4,
word 7's in buffer 1: INFERRED from ge.u's fill programs, whose op-3 entry writes word 4 from its
source a as a[31:24]:a[19:12], and from where glClearColor's alpha lands, below). The frame buffer
image keeps it in each colour band's A, bits 15:4
([The frame buffer model](#the-frame-buffer-model)).

- **What writes it:** every RGB write, as a fourth channel beside R, G and B:
  - a primitive's fragment alpha: the A plane (the source alpha of [Blending](#blending)), times the
    texel's alpha under modulate or blend unless 0x418F says the texture has none ([A texture
    without alpha](#a-texture-without-alpha-0x418f)), times a smooth primitive's coverage
    ([Antialiasing](#antialiasing)), blended or not (GL's rule, and the RE's: unblended, the
    coverage reaches the alpha planes alone, CONFIRMED 2026-12-26 for lines by SGI's gold frame
    ppep, below);
  - blending's A lane: the factors as GL applies them to alpha (a colour factor takes its operand's
    alpha: SRC_COLOR As, DST_COLOR Ad, CONSTANT_COLOR the constant's A; SRC_ALPHA_SATURATE 1), under
    the same equation, truncated and clamped as the colours are (GUESS for the RE's lanes: ge.u's
    program names each operand once for all four channels);
  - the logic op on the 12 bits, and glColorMask's A lane, 0x800E[31:20] ([Blending](#blending)'s
    colour masks);
  - fills, from ge.u's packing: A = 0x8008[31:24] << 4 | 0x8008[19:16] (CONFIRMED 2026-12-06 by
    injection: glClearColor's alpha 0.375 gave 0x8008 = 0x6000B0FF, A = 0x600). OpenGL's
    glClearColor alpha is trunc(a 4095 + 1/2), as its colours; IRIS GL's alpha byte b in cpack,
    clear and czclear round(b 4095 / 255) (INFERRED 2026-12-06 by injection into gt5's igl state:
    czclear(0x80...) gave 0x808, a clear after cpack(0x40...) 0x404; a primitive's A plane from
    cpack(0x7F...) starts at 2039.47, the byte x 4095 / 255). SGI's fast-clear streams carry it in
    0x8009[27:16] (their comment: "rgba 12 bits each"), a masked-write fill in its value's bits
    47:36, under the mask's ([Masked writes](#masked-writes-glclear-under-glcolormask));
  - images: a value's field 3 (glDrawPixels' alpha; X's PutImage sends 0); a reference (a copy)
    its source pixel's alpha ([Images' fragment operations](#images-fragment-operations));
  - buttonfly's label rule: A = (A A + Ad (4095 - A)) / 4095, its blend's A lane ([The label
    rule](#the-label-rule));
  - the accumulation buffer's return: 0 (GUESS: ge.u's return programs name R, G and B).
- **What keeps it:** a colour-index write (the index in R; GUESS: what the IMP writes to word 4's
  top bits under an index isn't known, and no colour-index window reads them); the plane draws
  (PUPDRAW, OVERDRAW, UNDERDRAW, X's plane visuals: the plane words alone); depth, stencil and
  accumulation writes.
- **What reads it:** the blend factors DST_ALPHA and ONE_MINUS_DST_ALPHA (operand 2), DST_COLOR's A
  lane and SRC_ALPHA_SATURATE's min(As, 1 - Ad) (IRIS GL's BF_DA, BF_MDA, BF_DC's lane and
  BF_MIN_SA_MDA); host reads, as raster_snap_pixel's fourth field, which the MPG's packer takes for
  glReadPixels' GL_ALPHA and GL_RGBA (Comp 4: field 3); copies.
- **IRIS GL's alpha mask:** wmpack's alpha byte m is 0x800E[31:20] = m << 4, the low 4 bits set
  with m's bit 0, as its colour bytes (INFERRED 2026-12-06 by injection into gt5's igl state).
- **Polygon mode POINT under POINT_SMOOTH** draws smooth points, the coverage in the alpha planes
  ([Antialiasing](#antialiasing)).
- **Checked** by probes da1 (OpenGL: every blend factor and equation that reads or writes the
  alpha, glColorMask's A lane, a masked clear, in gt3's copypixels cell) and da2 (IRIS GL: wmpack's
  alpha byte, BF_DA, BF_MDA and BF_MIN_SA_MDA, in gt6's acbuf cell), venice HLE within 16 / 4095 of
  venice JIT in every pixel, approved 2026-12-06 by Ty with the 24 probes' results the alpha
  planes moved; every probe and frame check compares the alpha planes since
  ([re-tests.md](re-tests.md#checking)). Offline, not run live.
- **Against the hardware** (2026-12-26): SGI's six gold frames carry their alpha, and the model's is
  the same in every pixel of ge, ras, spin and shad, in all but 3 of fly and in all but 72 of ppep: 0
  where the screen was cleared, 255 where a polygon was drawn. ppep's smooth lines, drawn unblended,
  have the coverage there and colours that don't fade with it; the coverage's scale and its fade at a
  line's ends come from them ([Antialiasing](#antialiasing);
  [re-tests.md](re-tests.md#sgis-gold-frames)).

### Logic ops

INFERRED 2026-12-01 by injection (`tools/re/lopinject.py`: IRIS GL's `logicop`, all sixteen ops, from
ep4's state with and without blending and a colour mask; OpenGL's from backtrace's), and newtoy's own
XOR drawing in colour index (ci_mess_xor, a JIT replay of live run nt2f). XOR CONFIRMED by SGI's images.
- **The program:** ge.u compiles the op into the 0x8044 list ([Blending](#blending)). The list's
  *function entry* is its last, or the third from last when the last is the merge under a colour mask
  (0x8FA1: then `... E 0000 8FA1`); its bits 11:7 are the image engines' function: 0-15 a logic op,
  17 add (0x08A1), 19 subtract (0x09A1), 28 / 29 min / max (0x0E21 / 0x0EA1), 31 the merge. Its low
  7 bits are 0x21 (0x11 before the merge), bit 0 the frame's buffer as an equation's.
- **The op:** GL's 4-bit code, which `logicop`'s LO_ZERO .. LO_ONE and glLogicOp's GL_CLEAR ..
  GL_SET both are: bit 3 - (2 s + d) of the code is the result for the source bit s and the stored bit
  d. For any op but LO_SRC (3) ge.u writes the factors ONE / ONE whatever the blend function:
  `360c 0011 3604 0181 0000 E`, E = 0x8021 | op << 7 (0x0011 | op << 7 before the merge), so the op
  replaces blending. LO_SRC leaves the blend program or the plain write (0000 8071); a colour mask
  without blending is the op COPY (0x0191) then the merge. newtoy's colour-index XOR has the same
  program as RGB (0x8000 bit 14 set).
- **OpenGL:** in RGBA only through EXT_blend_logic_op: glBlendEquationEXT(GL_LOGIC_OP 0x0BF1) with
  BLEND on gives the logic program; glEnable(LOGIC_OP) changes nothing in RGBA (GL 1.0's colour-index
  switch), nor does GL 1.1's COLOR_LOGIC_OP (0x0BF2). In colour index, LOGIC_OP's enable (GUESS: no
  colour-index OpenGL program has been traced).
- **The operands:** the source and the stored pixel, one buffer's for every buffer written ([The
  draws' buffers](#the-draws-buffers)), each 12-bit channel on its own (a colour index: the index),
  before the colour mask's merge. GUESS: which input is the source for the ops that aren't symmetric
  (only XOR has been seen on the hardware).
- **On the hardware:** SGI's images of newtoy's XOR tests (`tools/re/ntgold.py`, nt2f): xor_mess
  70.9% -> 100% of its drawing area equal, ci_mess_xor 64% -> 99.9% (the rest one column at the
  drawing area's edge), loop_fat_pnts 59% -> 91% (its points are textured on the hardware, not in the
  JIT); venice HLE the same (0.9% -> 99.8% for ci_mess_xor).
- **X's alu** is the same op in the same programs, on every X draw: fills, spans, lines, glyphs,
  `XY_X` spans, images and copies ([re/hle-x.md "alu and planemask"](re/hle-x.md#alu-and-planemask);
  glyphs, images: [Images' fragment
  operations](#images-fragment-operations)).
- **In the plane state** the op applies to the planes' value (X's `GXxor` in its overlay and popup
  visuals, IRIS GL's `logicop` in `OVERDRAW`; INFERRED 2026-12-06 by injection, probes xp1 and pl2:
  [Overlay, underlay and popup planes](#overlay-underlay-and-popup-planes)).
- **Where:** raster.c `logic_op` / `lopf` / `put`; raster.asm `lop_bits` puts the op into a Tri's,
  an Edge's or an Image's [18] (bit 11 | op << 12: gfx.inc), raster.comp `put` / `lopped` applies it
  to any record; venice HLE: hlegl.asm `hgl_logicop`, `hgl_gllogicop`, `frag_lop`, the record's
  [18], gl.frag `lopped`, and X's records (a Fill's too) from `gfx/hlex.asm` `lop_now`.
- **Checked:** lopinject.py (in regress.py): fifteen IRIS GL ops and four OpenGL ops, every pixel of
  the injected triangle the op of the two colours, and gfxview equal to the model.

### Fog

FITTED 2026-12-01 to the fog tables the GEs make (ge.u in the JIT on newtoy's three fog tests and on
injected `fogvertex` / `glFog`), and INFERRED from SGI's image of fog_combo_mess.
- **The registers:** 0x4184 bits 9:8 = 3 with bits 1:0 = 1 is fog on (fogvertex's FG_ON,
  glEnable(FOG): 0x30D untextured; [The texture environment](#the-texture-environment)). The fog
  colour is 0x4188-0x418A (R, G, B, 12 bits). The GEs load a table of 512 fog factors (8 bits, 255
  no fog) at passthroughs 0x4000-0x407F, entry i in byte i & 3 of word 0x4000 + (i >> 2), low byte
  first.
- **The table:** entry i is round(255 f(d)) for the eye distance d (along the view axis) at window
  depth (i << 23) - 2^31, through the projection: newtoy's (near 0.1, far 10) and injected ones put
  every entry within 1 of it (963 of 1024 exact). f is GL's: LINEAR (end - d) / (end - start), EXP
  e^(-k p d), EXP2 e^(-k (p d)^2), p the density, k = 1 for OpenGL's glFog and **5.5 for IRIS GL's
  `fogvertex`** (EXP and EXP2 alike; its LINEAR modes are GL's, start then end); the pixel and vertex
  modes (`FG_PIX_*`, `FG_VTX_*`) give the same table. In a state whose depth range is empty (ep4's)
  every entry is the near plane's.
- **The pixel** (INFERRED: the model's triangles, so fogged, are within 16 / 255 of SGI's fog_combo_mess
  on 95% of its drawing area, 66% unfogged): entry ((z + 2^31) >> 23) for its depth z (newtoy's depths
  run from -2^31 at the near plane to 0x7F800000 at the far: 512 steps), and C = (C f + Cfog (255 -
  f)) / 255 per 12-bit channel (GUESS the arithmetic: the variants tried were no closer), before
  blending and logic ops (fog_combo_mess XORs its fogged triangles). Closer still (FITTED 2026-12-02
  through venice HLE, all three fog tests, both IRIS GL's pixel and vertex modes): f between that
  entry and the next by the depth's low 23 bits, and C rounded. Equal pixels against plain entries:
  fat_tex_stip_line 76.2 -> 77.3%, fog_combo_mess 72.1 -> 72.8%, tex_loop_blnd_2 71.5 -> 75.5% (GL's
  continuous f: 76.7, 71.7, 75.5). Rounding the interpolated f instead helped the vertex tests by
  0.2-0.3% and cost the pixel test 0.9%. The model and the JIT still take the entry alone.
- **Where:** raster.c `fog_px` on triangles (the model's lines and points have no depth). The JIT's
  raster the same (2026-12-01): raster.asm `fog_ensure` puts the table and the colour into a
  DRAW_FOGT record in the draw list (made again when they change or the list is sent), a fogged Tri
  carrying flag 0x2000 and, in [10] bits 31:16, how many entries back its record is (vk_draw cuts a
  list into batches, each its own base); raster.comp `fogged`. gfxview equals the model on every
  plane of fog_combo_mess and tex_loop_blnd_2. venice HLE (2026-12-01) draws fog by GL's equations
  with IRIS GL's density x 5.5 (EXP) or x sqrt 5.5 (EXP2) (hlegl.asm `hgl_fogdef`): fog_combo_mess
  32.7% -> 3.7% of its drawing area more than 16 / 255 off; skyfly's haze is denser so (hle6).
  Through the GEs' table, a pixel at a time: gl.frag `fog_ent` makes the two entries around the
  pixel's depth (d at an entry's depth back through the depth mapping and the projection, the fog
  block's words 12-15), f between them as above, C rounded; IRIS GL's single matrix mode keeps the
  continuous |eye z|. skyfly's haze moved by at most 3 / 255.

### Textures

FITTED by feeding ge.u textured triangles with known s, t (vertex packet slots 28-31); the
texel layout is CHECKED (README).

Bicubic textures have been modelled ([Bicubic textures](#bicubic-textures)), sharpen and detail
([Sharpen and detail](#sharpen-and-detail)), fog ([Fog](#fog)), and textures on points and lines
([Edge primitives' fragments](#edge-primitives-fragments)). Compared with SGI's gold images
(`usr/diags/RE/gold/CRC_1`) on 2026-12-01, through venice HLE: live run nt1 recorded newtoy's ten
reference tests (`build/re/hle/live/nt1`). Its `RGBA_8` download decodes to `fendi.rgb` exactly, and
round_pnts' points showed the decal's alpha ([A texture without
alpha](#a-texture-without-alpha-0x418f)) and sharpen ([Sharpen and detail](#sharpen-and-detail)).

#### Download

Register 0x05 starts a download into texture memory, in the bank passthrough 0x3010 names
(0x600000 | bank << 20 | offset, the offset in units of 2 words), at the 0x05 word's bits 31:12 in
units of 2 words from the bank's start. Each Load Data word after it, until the next `XY_Image`, is
the next 32 bits. (SGI's `ge_pgs.h` stores S_TexLoad as `PGS_S_TEXLOAD`, format `F36p12`, so an
offset sent as a number lands 12 bits up, where the place is read: INFERRED.)

The place is INFERRED (2026-11-27) from the GE streams (`getest -r`): at every download seen, 0x3010's
offset is the same as the 0x05's (for a texture copy, the first chunk's; below), and the texture's bind
names it, so the 0x05's offset is the place itself, not something to add to 0x3010's:

- td_sf (a session by hand, buttonfly's labels among its textures): 17 downloads at offsets 0x88c ..
  0x16df4, each with 0x3010 = 0x600000 | bank << 20 | X and 0x05 = X << 12 (X is u.hi 5E's word 1, as
  the venice HLE found). The binds name the same places: 0x3010 = 0x10088c (bank 1, 0x88c), 0x1011 =
  0x2224.
- shadow62, shad's third copy: all 4096 chunks have 0x3010 = 0x610000, and their 0x05s run 0x10000000 ..
  0x1FFF0000, chunk k at (0x10000 + 16 k) << 12. The texture is bound at 0x010000.
- The bank is 0x3010's bit 20: bank 1's 0x05s carry no bank bit. Bits 47:32 and 11:0 were 0 in all
  16,405 0x05 words seen (td_sf, shadow62, shad62, click6). 20 bits wide is INFERRED: ge.u's
  subtexture loaders mask offsets to 20 bits (`andnoth 0xFFF00000`; 5.3's ge.u 0xFFE7C434, 6.2's
  0xFFE7C374), and 2^20 units of 2 words is an RM5's bank ([Texture memory and the RM
  type](#texture-memory-and-the-rm-type)).
- The corpus's libGL downloads are all at offset 0 (0x05 = 0, 0x3010 = 0x600000 or 0x700000), so they
  fit either rule.

Memory is two banks of 2^19 words on an RM4 (`venice.h`: 1024 x 1024 16-bit words a bank) and of
2^21 on an RM5 ([Texture memory and the RM type](#texture-memory-and-the-rm-type)), and a bank holds
every other mipmap level end to end: 256, 64, 16, 4, 1 is 34,954 words in one, 128, 32, 8, 2 is
8,738 in the other. A 1 x 1 level is stored as 2 x 2 (its texel four times: 2 words at 16 bits, 4
RGBA).

**The last chunk comes twice, the first time early.** ge.u's fast loop (`sub_FFE7B980`) reads each
32-word packet ahead with pipelined loads, so a chunk goes out only when that GE's next packet
arrives. The GE that holds the last, partial chunk (`sub_FFEE4A30`, `GE_STARTTEXLOAD`'s routine in
5.3's ge.u, picks it: (GEs + chunks - 1) mod GEs) takes it as that next packet, and `sub_FFEE4F90`
(`GE_ENDTEXELDATA`'s) writes its full chunk, the partial one and register 0x48 at once, while the
seven GEs after it still wait for theirs. The close (u.hi 5E's `GE_ENDTEXELDATA`, 0x21C) lets those
go, and dispatches `sub_FFEE4F90` on the owner once more, which sends the partial chunk at its right
place. So the raster gets T + rem words, the copy at T - rem - 224, and every later level would be
shifted by its length: the small levels looked scrambled until each was compared with the level
above. A 0x48 in a download takes back what it followed: count mod 32 words, 32 if none (`raster.c`,
`raster.asm` `.ldend`). After that, every level of buttonfly's marble and font matches a 2 x 2 box
of the level above, best shift (0, 0). INFERRED: on the hardware the GEs' writes are kept in turn by
the end of packet each sends after a chunk (`GEF_ENDPKT`, the store to MPG-side register 0x74),
which isn't modelled.

**A chunk after its download's close.** u.hi 5F's downloads give each chunk its own 0x05 (0x29,
0x05, 16 Load Data words, 0x48), and the GE holding the last one sends it at the close or at its
next command. Our GE workers' merge emits each GE's records in the CP's order of sends
(`gfx/gework.asm`), so another GE's close can go first: probe t3d's 32 x 8 x 2 texture had its chunk
0xF8 after the close's 0x7200 = 0x600, 0x100C = 0x249 and 0x3010 = 0x100000, the bound texture's
place, which names no download. On the hardware the GEs' output goes in turn
([re-gef.md](re-gef.md#outctl-and-the-output-bus), INFERRED), and the chunk would come before the
close. So a 0x05 met while 0x3010 names no download goes where the last download's 0x3010 put its
chunks (2026-12-04: `raster.c` `R.dl3010`, `raster.asm` `tex_dl`). No recorded stream has one (gt3;
GLQuake's first 240 MB, 997 such 0x05s): only an injected download's GEs made it. Modelling the
turns in the merge would be the hardware's way (OPEN).

#### Texture memory and the RM type

An RM5, RealityEngine2's raster manager, has 16 MB of texture memory where an RM4 has 4 MB, and
IRIX 5.3's and 6.2's gfxinit know it on GE8 pipes (2026-12-12; the sources are in the RM5
findings, `--rmtype` below):

- `venice.h` (5.3 and 6.2): `tex_memory_size` is the "# of 16 bit words in one texture memory
  bank RM4: 1024\*1024; RM5: 2048\*2048" (CONFIRMED). In 32-bit words, a bank is 2^19 on an RM4 and
  2^21 on an RM5: two banks, 4 or 16 MB. The RM count doesn't change it: SGI's specifications give
  RealityEngine2 "4 or 16MB" (the 1996 Onyx graphics specifications) for every count.
- gfxinit's `venice_bdrev` (the same code in both releases) reads the type by JTAG (CONFIRMED from
  its code): it selects the RM's chain (`VENICE_RMn`: chain codes 0x0, 0x4, 0x8 and 0xC for RMs
  0-3, 6.2's table at 0x10009990), shifts 160 IR bits of 0x22 (every 4-bit IR 2), then a 0x2000-bit
  DR scan, and answers 1 when DR bits 0x11E5 and 0x11E6 both read 1. `venice_init` sets
  `tex_memory_size` to 0x400000 for a 1 and 0x100000 for a 0, and gfxinfo prints "RM%d" with the
  answer + 4. What the two bits are on the board isn't known.
- IRIX uses the size (CONFIRMED from the code): libGLcore's renderer string (`REC/S/1/2` on an
  RM4, `REC/S/1/8` on an RM5) and its texture allocator's bank limit (the size >> 1), and the
  kernel's texture shadows, which IRIS GL's texture slots go through.

The emulator's RM type is a pipe's configuration, like its count: `--rmtype 4` or `--rmtype 5` (B2R,
gfxview and repipe's rerast; getest's `GETEST_RMTYPE`), 4 without it, every RM of a pipe the same
type. `recfg_rmt` ([gfx/vof.asm](../gfx/vof.asm)) sets `recfg.rmt` and the bank's words,
`recfg.tbank`, which every reader of texture memory takes for its bank 1 (raster.asm, hle.asm,
hlegl.asm and `raster.c`'s `TEXM_BANK`). Texture memory is always kept at an RM5's size (`TEXM_WMAX`
in [gfx/gfx.inc](../gfx/gfx.inc), `TEXM_WORDS` in [gfx/layout.py](../gfx/layout.py) for the GPU's
copy), so one binary runs both; an RM4's two banks are the first 2^20 words, end to end. A texture
placed past an RM4's memory isn't modelled: IRIX never places one there.

The JTAG answer is in [sys/mpg.asm](../sys/mpg.asm) (`.jt_rm`): on an RM chain of a board that is
present, a DR scan's bits 0x11E5 and 0x11E6 read the type (1 and 1 on an RM5, 0 and 0 on an RM4);
every other bit reads back what was shifted in (GUESS). The RMs' IDCODEs aren't modelled, yet
`gfxinfo -v` prints "(rev. 00112)" (live 2026-12-12, on either type), a real RM5's (the RM5
findings). In gfxinit's `venice_rm_rev` (6.2 0x41182C) those digits are pgrev 0, tarev 0 and tdrev
1, three constants, then ibrev 1 and imprev 2: `venice_ibrev` (0x411664) and `venice_imprev`
(0x411470) return those when no IB's or IMP's IDCODE matches the older parts' (0x0180A057;
0x1451450B or 0x0C30C30B) (CONFIRMED from its code). Read back, the scan's buffer (20 bytes of 0x11,
then what the stack held) has matched none. A real RM4's parts may be the older ones (not known).

What an RM5 adds and what limits it:
- Each pipe keeps 12 MB more in `g_texw` (and 12 MB more in `tex_up`'s staging) and the GPU's
  texture memory 12 MB more.
- A texture download's staging header has a word of its own for the place
  (`tex_stage`: 22 bits of texels), which the 20-bit field of the place word before it couldn't
  hold.
- The room for decoded textures (`TEX_TEXELS`) holds any of them: 2^24 texels, twice as many as an
  RM5's texture memory has at 16 bits each, 64 MB of GPU memory a pipe.
- A trace doesn't record the type: a replay of an RM5 session's trace takes `GETEST_RMTYPE=5` and
  `--rmtype 5`, as a count takes `--rms`. A capture records it (`H_RMT`) and is refused by a run of
  the other type.

Checked by [tools/re/rm5check.py](../tools/re/rm5check.py): five texture probes (tk1, tk2, t3d,
cx1 and bc1: 16-bit and wider texels, a 3D texture, copies into texture memory, IRIS GL's bicubic
textures) with every place moved 0x60000 units into its bank, past an RM4's memory, draw on an RM5
as the probes do at their own places, pixel for pixel, through venice JIT, venice HLE and rerast,
and differently on an RM4 (2026-12-12). regress.py's "rm5 places" runs four of them (not tk2,
whose places are tk1's), the RM4 runs through venice JIT alone.

Live (2026-12-12, the Vulkan validation layer silent in every run):
- The Crimson, IRIX 6.2, one RM5: gfxinfo says "1 RM5 board", OpenGL's renderer is `REC/S/1/8`,
  and tools/gltest's ogl and igl answer as on an RM4 otherwise (the same run without `--rmtype`:
  `REC/S/1/2`, "1 RM4 board"). Performer's perfly reports the town's textures as a share "of 16MB
  memory" where an RM4 gives 4MB: `pfQuerySys`'s texture memory is the renderer string's last
  number << 21, 16777216 on an RM5 (CONFIRMED from perfly_ogl's code). The town's 2.9 MB fit an
  RM4, so none of its places passes 2^18.
- texmem and texmemi ([re-tests.md](re-tests.md#texture-memory-texmem)), 10 MB of textures: on an
  RM5 all 40 stay resident, IRIX places them up to 0x98000 units into each bank (in the trace, 264
  of 440 u.lo 6D places and 48 of 80 u.hi 5E places past an RM4's 2^18), each pass takes 0-5 ms,
  and every texture reads back right through venice HLE (and through venice JIT, run with a small
  ring in the Vulkan thread: re-tests.md's jf); on an RM4 16 stay resident, each pass
  loads the others again (90-115 ms), and every texture reads back right too.
- The 4D/480, IRIX 5.3, one RM5: gfxinfo says "1 RM5 board", 5.3's OpenGL renderer is `RE/S/1/8` (an
  RM4's `RE/S/1/2`), ogl and igl run to their ends, and texmemi's 40 textures stay resident and read
  back right. (5.3's kernel brings the texels by IDMAs:
  [re/hle-opengl.md](re/hle-opengl.md#glteximage2d-from-patch-0918-uhi-5f).) texmem's 80 reads are
  right through venice HLE on an RM4 (f1, f2h) and an RM5 (f3), and through venice JIT on an RM4
  (f2) ([re-tests.md](re-tests.md#texture-memory-texmem)).
- Two pipes, an RM5 and an RM4 (`--rmtype 5,4`): each board's gfxinfo line and renderer string its
  own, and otherwise the same answers and readbacks on both ([re-pipes.md](re-pipes.md#checks)).

#### Binding

INFERRED 2026-11-05, from buttonfly with two textures; the chain and filter 2026-11-06 from
libGLcore's `__venTexParameter` and `TexturingON`. From passthroughs the GE writes at the bind:

| Passthrough | Font alone | Font second | Reading |
|---|---|---|---|
| 0x3010 | 0 | 0x10088C | level 0: bit 20 the bank, the rest the offset |
| 0x1005 | 0x8088 | 0x8088 | the size W x H: bits 3:0 log2 W, bits 7:4 log2 H; bits 15:12 the last mipmap level, 0 for no chain (0x7077 on a 128 x 128; perfly's 0x7067 on a 128 x 64, 0x9096 on a 64 x 512, 0x9069 on a 512 x 64) |
| 0x1011 | 0 | 0x2224 | level 1's offset, in the other bank |
| 0x1012 .. 0x1019 | 0x4000 .. | 0x488C .. | the next levels' offsets, in turn (0x488C = 0x88C + 32,768 words / 2: level 2, after level 0 in its bank); a level's bank is level 0's xor L's low bit. A 512's chain has 9 levels after level 0, to 0x1019; a 4096's would have 12, to 0x101C |
| 0x300B | 9 | 9 | the filter (0x66 on the marble): bits 1:0 the minification (0 nearest, 1 bilinear, 2 trilinear: libGLcore sends both GL_*_MIPMAP_LINEAR as 2 and GL_NEAREST_MIPMAP_NEAREST as 0), bits 6:2 the magnification (0x60 nearest, 0x64 linear, the others sharpen and detail; bit 2 of the filter word raster.comp gets is any of bits 4:2: a linear level 0), bits 11:9 the detail texture's level + 4 ([Sharpen and detail](#sharpen-and-detail)) |
| 0x1003 | 5 | 5 | unused by the models (INFERRED: log2 of a strip's column pairs, [Texturing on](#texturing-on)) |

With 0x1005 clear the texture is the download at 0x600000, N x N, N the largest power of two up to
256 whose level (N² / 2 words) fits it, with no chain. The GPU decodes a whole chain at TEXR, level
after level (`tex_decode`, once per level through `vk_tex`), so binding one again costs nothing
while it stays decoded.

**The largest side** (2026-12-24). A side has up to 4096 texels (`TEX_N_MAX` in
[gfx/gfx.inc](../gfx/gfx.inc)), as much as SGI's library binds. CONFIRMED from the R10000 Onyx's
libGLcore (`CheckTexImageArgs`): it takes any side of a power of two up to 8 times the
`GL_MAX_TEXTURE_SIZE` it reports, which is 512 on a RealityEngine, when level 0 fits half of the
texture memory, one bank. With RM5s that is 1024 x 1024 in `RGBA_8` and 2048 x 2048 in `RGB_5`.
OpenGL Shader 3.1's programs make such a texture, one as large as the window rounded up to powers of
two. A chain has up to 13 levels then, their places in 0x1011-0x101D.

- A copy's `RW_TC_KIND` holds W and H in 12 bits each ([Colour copies](#colour-copies)): 0 is 4096.
- The decode of a level is one dispatch of at most 65,535 groups on many cards
  (`maxComputeWorkGroupCount`). A larger level, 2048 x 2048 and up, goes as rows of 2^15 groups
  (`TEXD_GROUPS`, `texdec.comp`).
- Checked offline by a program for the guest: eight textures of 1024 x 1024 to 4096 x 8, one of them
  mipmapped and one filled by a copy, against plain rectangles in the colours that they must give,
  equal in every pixel (2026-12-24).
  Probe lt1 ([re-tests.md](re-tests.md#injected-probes)) keeps four chapters' cases: a side of
  1024 texels here, [large coordinates](#large-texture-coordinates), [clamped ones](#clamping) and a
  download [after a copy](#colour-copies). On the graphics card venice JIT and venice HLE draw it the
  same in every pixel (2026-12-24).

#### Which textures stay decoded

`tce`, `tex_find`, `tex_decode`, `tex_mark` in raster.asm. (Forgetting them all at any change to
texture memory cost a Quake engine's heavy scenes 130 to 450 decodes a frame, nearly all of
unchanged textures: [perf-ledger.md](perf-ledger.md) section 33.)

- A decoded texture is known by the place of each of its levels in texture memory, W x H, the last
  level and the format. They are in chains by level 0's place.
- What the HLE's downloads and the texture copies write makes stale only the textures with a level
  there (`tex_mark`). A stale one is decoded again, into the place it has, when a draw next has it.
  venice JIT's downloads come on the bus a word at a time, so there a change still forgets them all.
- A new one goes into the place of a stale one of its chain, if it has the room, else into the next
  room at TEXR. They all go (`tex_forget`) when the 2^24 texels or the `TEX_SLOTS` = 1,024 entries
  are used up. With that room the bins buffer is 94.5 MB (`BINS_WORDS`). Vulkan promises a shader
  128 MiB of one buffer (`maxStorageBufferRange`), so more than about 10 million texels on top would
  need a look at the device's limit.
- A place is decoded into again only after the draws that have its old texels: the draw list goes
  first (`vk_draw`) if it may hold one. `tce.batch` is the number of the list when a draw last got
  the texture; the draw may be in the next one, since a list can go between the two. On the graphics
  card the decode waits for those draws: vk.asm records a full barrier after every dispatch and
  every render pass.
- In a window each list is a render pass of its own, so none goes without need; a long list goes to
  the Vulkan thread when that has nothing to do (`vk_send`,
  [re-threads.md](re-threads.md#vulkan-on-a-thread-of-its-own)).
- A GL record whose texture block has the same words as one before it gets what that one got
  (`raster_gl_tex`, `tce.raw`), which is nearly every one: a texture's polygons come together.

**Checks.** `build.ps1 -Check` makes `build\getest_chk.exe`, a replay with raster.asm assembled for
checking and [gfx/test/texchk.c](../gfx/test/texchk.c) linked in. That keeps what each decode put
where at TEXR, works out on its own, from texture memory and the records' registers, what each
textured draw must find there, and looks that no decode goes over a texture that a draw still in the
list has. [tools/re/texchk.py](../tools/re/texchk.py) runs traces through it.

- All of the recorded traces, with venice HLE and with venice JIT (4.2 million textured triangles in the
  longest): no error.
- A Quake engine's three heavy scenes with the checker in the emulator itself, 5.4 million textured
  records: no error.

- Nine deliberate mistakes (a write not noticed, a place taken too early, a place too small, a
  block's answer kept too long and the like): each was caught.
- Lists sent early to the Vulkan thread: seven recorded traces, venice HLE, through a checking
  gfxview with a stand-in for the driver (no graphics card) and `GFXVIEW_VT=1`. No error, and the
  same number of draws as on the caller's thread, also with `DRAW_SEND` at 64 and at 1. At 4,096
  there are 1.2 to 2.8 times as many render passes; what they cost the graphics card hasn't been
  measured.

#### W x H

2026-11-28, perfly: `-t -m 8`, Performer's town, recorded live on the 4D/480. 46 of its 128
downloads are not square: 128 x 64, 256 x 128, 512 x 64, 64 x 512, 16 x 128 and others. u.hi 5E's
words 4 and 5 are the download's first level's width and height, and 0x1005's two low nibbles are
log2 W and log2 H (INFERRED: every bind's nibbles match a download's sizes; a square's are equal, as
before). A W x H's chain runs to 1 x 1: level L is max(W >> L, 1) x max(H >> L, 1), and the last
level is max(log2 W, log2 H) (0x7067: 128 x 64, last level 7). A side of 1 is stored as 2, as a 1 x
1 level is: the downloads' word counts are exactly the levels' as stored (a 512 x 64's even bank:
16,384 + 1,024 + 64 + 8 + 2 = 17,482 words, its level 6, 8 x 1, taking 8). Decoded, a level is w x h
texels, its first texel the levels before it (`tex.glsl` `tex_lbase`); coordinates wrap at w and h.
Texture coordinates: s is scaled by W and t by H (the HLE's `tex_wh`; the GEs' planes for the JIT
already are, as 16.16 texels).

- libGL's memory order (`__venPoolToTexMemoryOrder` / `__venLevelToTexMemoryOrder`), vertical strips
  j, each of all row pairs i. At 16 bits a texel: strips of min(64, W) columns; word c of a chunk is
  row 2i + (c & 1), its high half column (c & ~1) of the strip, its low half the column right of it
  (big-endian texels). `RGBA_8`: strips of min(32, W) columns, chunks twice the words; word c has
  the row in bit 0, the slice in bit 1 (0: A B, 1: G R, a texel's pair in each half), the columns in
  the rest. The slices' bytes are CONFIRMED (2026-11-28) by libGLcore's `RGBA_8toRGBA`
  (glGetTexImage's converter: a 2 x 2 block's four words are row 0's A B, row 1's A B, row 0's G R,
  row 1's G R, each byte widened x 0x01010101 into R, G, B, A words; `RGBAtoR` takes the first) and
  by ge.u's own writes of tex_cube's GL RGBA texels (u.hi 5F,
  [re-cp.md](re-cp.md#opengls-texture-load-uhi-5f)). The rest CHECKED by rendering the downloads:
  terrain rock, a nebula, the buttons' surface; W x H (each strip H / 2 row pairs) on 17 of perfly's
  16-bit textures, from 16 x 128 to 512 x 64 (its mountains, roads, lamp posts, building fronts, the
  Mobil sign). `RGBA_8` W x H is INFERRED by analogy: perfly has none.
- CHECKED: level 0 is buttonfly's font atlas (a 256 x 256 Times italic sheet), and each level of it
  and of the 128 x 128 marble is the 2 x 2 box filter of the level above (mean difference 0.36 to
  3.4 of 255).

#### Texturing on

INFERRED 2026-11-06, raster.c `tex_fmt`. 0x7200 is the bound texture's type: word 1 of the bind
(u.lo 6D, IRIS GL's `gl_dotexturing`), pairing with the download's format (u.hi 5E's seventh word,
`venice.h` `DST_TEXEL_*`). `gl_notexturing` is u.hi 5D. Bits 5:4 are the lookup table's mode,
whatever the type ([Texture lookup tables](#texture-lookup-tables)); the table below is the rest.
Types 0, 1 and 2 with any bits 7:6 are IRIS GL's component selections ([Component
select](#component-select)).

| 0x7200 | 0x1003 | Download format | Texel |
|---|---|---|---|
| 3 | 5 | 3 `IA_8` | 16 bits: intensity low byte, alpha high byte (CONFIRMED 2026-12-05: every word of gt6's GLperf 64 x 64 GL_LUMINANCE_ALPHA load as ge.u made it, placed as `I_12A_4`'s; each byte as below, from the CP's 32-bit value: [re/hle-opengl.md](re/hle-opengl.md#glteximage2d-from-patch-0918-uhi-5f)) |
| 4 | 5 | 2 `I_12A_4` | 16 bits: alpha the high 4, intensity the low 12 (the top 8 bits kept). From Skyfly's one-component textures: byte XY is stored as X XYX |
| 5 | 5 | 4 `RGB_5` | 16 bits: B 15:11, G 10:5, R 4:0, each widened to 8 bits by repeating its top bits; opaque |
| 6 | 5 | 5 `RGBA_4` | 16 bits: A 15:12, B 11:8, G 7:4, R 3:0, each nibble x 17 (decoded as format 7: 6 is the shadow textures') |
| 9 | 4 | 7 `RGBA_8` | 32 bits, in two slices: A B, then G R (CONFIRMED: libGLcore's `RGBA_8toRGBA`) |
| 8 | 4 | 6 `IA_12` | 32 bits, two slices: A, then I, 12 bits each, a slice's low 12 |
| 0xC | 4 | 8 `RGB_12` | 64 bits, four slices: B, G, R, then one ge.u doesn't write (opaque, GUESS) |
| 0xE | 4 | 9 `RGBA_12` | 64 bits, four slices: A, B, G, R, 12 bits each |
| 0x600, 0x700 | | | no texture: X, SolidView |

libGLcore makes the type from the internal format's `DST_TEXEL` kind (`__venDefRegTexImage`,
CONFIRMED from its code, 2026-12-04): `I_16` 0 (1D and 2D: 0x400, the shadow textures'),
`I_12A_4` 4, `IA_8` 3, `RGB_5` 5, `RGBA_4` 6, `IA_12` 8, `RGBA_8` 9, `RGB_12` 0xC, `RGBA_12` 0xE,
and 0x1003 5 for the first five, 4 for the 12-bit kinds and `RGBA_8`; a 3D texture's type is 0x200
| the same ([3D textures](#3d-textures)), and IRIS GL's bicubic texture's 0x100 | the same, with
0x1003 one less ([Bicubic textures](#bicubic-textures); 0x500 a bicubic `TX_I_16` texture's, a
shadow texture: [Shadow textures](#shadow-textures)). 0x1003 is log2 of a strip's column pairs
(INFERRED: 64 columns at 16 bits a texel, 32 otherwise, and a bicubic half's strips half as wide).

Which kind an OpenGL internal format gets is libGLcore's table `sub_DAF2B3C` (6.2's o32 libGLcore,
indexed by the format less 0x803B; CONFIRMED from its code, 2026-12-12), and the driver's own
component sizes (`glGetTexLevelParameteriv`, GL_TEXTURE_RED_SIZE_EXT on) say the same under both
venice modes (CONFIRMED, o32 and n32, 2026-12-12: a guest probe loading a 16 x 16 GL_RGBA image
under every format, each texel drawn and read back, venice HLE equal to venice JIT on all of them):

| Internal formats | Kind | The driver's sizes |
|---|---|---|
| 1, `LUMINANCE4`-`16` | `I_12A_4` | L 12 |
| `LUMINANCE12_ALPHA4` | `I_12A_4` | L 12, A 4 |
| 2, `LUMINANCE4_ALPHA4`, `LUMINANCE6_ALPHA2`, `LUMINANCE8_ALPHA8` | `IA_8` | L 8, A 8 |
| `INTENSITY`, `INTENSITY4`-`16` | `IA_8` | I 8 |
| `ALPHA4`-`16` | `IA_8` | A 8 |
| `LUMINANCE12_ALPHA12`, `LUMINANCE16_ALPHA16` | `IA_12` | L 12, A 12 |
| `RGB2`, `RGB4`, `RGB5` | `RGB_5` | 5 each (the texel keeps 6 bits of green) |
| `RGBA2`, `RGBA4`, `RGB5_A1` | `RGBA_4` | 4 each |
| 3, 4, `RGB8`, `RGBA8`, `RGB10_A2` | `RGBA_8` | 8 each |
| `RGB10`, `RGB12`, `RGB16` | `RGB_12` | 12 each |
| `RGBA12`, `RGBA16` | `RGBA_12` | 12 each |

So no texel is under 16 bits (a luminance or intensity byte takes two), and `RGB5_A1` keeps 4 bits
a component, one less than `RGB5` for the same 16 bits. Dark colours show it: sgironwail's shotgun
skin as `RGB5_A1` (2026-12-12) holds its rails' (15, 11, 7) as (17, 17, 0) and (7, 7, 0) as black,
which the game's brightened display showed as yellow-green and black stripes; `RGB5` keeps (16,
12, 8) and (8, 8, 0). Both venice modes drew it alike, every texel of its download equal to ge.u's
rule ([re/hle-opengl.md](re/hle-opengl.md#glteximage2d-from-patch-0918-uhi-5f)): the driver's
choice, not the models'. The base names as internal formats (`GL_ALPHA` to `GL_LUMINANCE_ALPHA`,
0x1906-0x190A) take another path in libGLcore, the function's second jump table, to the cases of
`ALPHA4`-`16`, `RGB8`, `RGBA8`, `LUMINANCE4`-`16` and `LUMINANCE4_ALPHA4`-`LUMINANCE8_ALPHA8`
(CONFIRMED from the jump table's targets in the library, 2026-12-12).

**Alpha textures** (2026-12-12). SGI's OpenGL has none on the RE: glTexImage2D(3G)'s MACHINE
DEPENDENCIES, in IRIX 6.2's and 6.5.22's `gl_dev` man pages
([re-venice-files.md](re-venice-files.md)), say "Texture formats composed only of alpha are not
supported" on RealityEngine, RealityEngine2 and VTX (CONFIRMED: SGI's document). libGLcore takes
`ALPHA4`-`16` all the same (no GL error in the probe above), and `GL_ALPHA` by the same code, and
loads them as it loads an intensity texture (CONFIRMED from 6.2's code,
`build/old/sgiron/ida/glc17.dis`, and its table's bytes; 6.5.22's IP19REV libGLcore picks the kind
and the flag the same way):
- **The kind**: `sub_DAF2B3C` gives them one component and base format `GL_ALPHA`, as it gives the
  intensity formats one component and base `GL_INTENSITY_EXT`: `IA_8` both.
- **The load**: `__venDefRegTexImage` takes u.hi 5F's float-path words from a table by the
  source's type and format and the internal format's count of components, never its base format
  ([re-cp.md](re-cp.md#the-texture-loads-table)). One component of `GL_RGBA` bytes is one 32-bit
  field over the pixel, order word 0x1111: R. The `ALPHA4`-`16` loads in
  `build/old/sgiron/tp2.mpgtrace` and `tp4.mpgtrace` (o32 and n32) are word for word their intensity
  loads (word 9 = 0x1503, [3][00] = 0x0000ffff, [3][05] = [3][06] = 0x20); the luminance loads
  differ only in word 9's kind. One component of `GL_ALPHA` bytes has the order word 0x3333: texels
  of 0 (from the table; not run).
- **The flag**: the bind's word 29 is 1 under `GL_DECAL`, and otherwise for an odd count of
  components unless the base format is `GL_INTENSITY_EXT` ([A texture without
  alpha](#a-texture-without-alpha-0x418f)): 1 for an alpha texture, 0 for an intensity one.

So the texture holds R where GL's alpha texture holds A, and its environment keeps the fragment's
alpha. Both venice modes draw them (R, R, R, 1) under `GL_MODULATE` with white (the probe above,
`build/old/sgiron/texprobe.c`, whose image has R = i), where GL's rule is (1, 1, 1, A). That the
hardware draws the same is INFERRED: the load is the intensity textures' word for word
(CONFIRMED), whose texels are GL's I = R by the CP's fields (INFERRED:
[re-cp.md](re-cp.md#the-float-paths-fields)) and ge.u's one-component `IA_8` (CONFIRMED), and the
models' reading of 0x418F is INFERRED. Whatever the hardware makes of 0x418F, the texels don't hold
A. Blended by GL_SRC_ALPHA under modulate, such a texture meets the OPEN question below: the models'
label rule blends by the texel's alpha, R, venice HLE by the fragment's.

The kinds no trace has (2026-12-05, every one CONFIRMED by injection: u.hi 5F loads of each kind,
word 9's low byte, with each count of components, of 16-bit and 8-bit values, 2D in three sizes and
3D in five, into venice JIT's GEs in gt3's state, where ge.u put each texel and what it made of it;
and from libgl's IRIS GL formatter, `sub_F1AD1D0` / `sub_F1B2CE8`, for the layouts):

- **Layout**: word (x / cols) (H/2) n cols + (y/2) n cols + 2 n ((x % cols) / 2) + 2 slice + (y & 1),
  n the slices (1 for 16 bits, 2 for `IA_12` and `RGBA_8`, 4 for `RGB_12` and `RGBA_12`), cols =
  min(64, W) for 16 bits and min(32, W) otherwise, the even column in the high half: so the 32-bit
  kinds as `RGBA_8`, and the 64-bit ones a column pair's 8 words in a row pair, slice 0's two rows,
  slice 1's... (`raster.c` `tex_level`, `texdec.comp`). 3D: [3D textures](#3d-textures).
- **Values**: a 12-bit component sits in its slice's low 12 bits (ge.u writes the top 4 as 0;
  libgl's IRIS GL formatter leaves what was there, so the hardware reads 12: INFERRED). The models
  keep 8 bits a component (the top 8, as `I_12A_4`'s intensity): their textures hold no more. The
  filter widens them to 12 bits as it does any byte ([The texel's precision](#the-texels-precision)),
  so their low 4 bits are the top 4 again, not the texture's (GUESS).
- **Components**: each kind reads its own count of the CP's values a texel: `I_16` 1, `I_12A_4` 1
  or 2 (the second's top 4 bits the alpha; one: alpha 0), `IA_8` 1 or 2 (one: the alpha the
  intensity), `RGB_5` 3, `RGBA_4` 4, `IA_12` 2, `RGBA_8` 3 or 4 (three: the alpha bytes whatever
  ge.u's register held), `RGB_12` 3, `RGBA_12` 4. Any other count reads the stream out of step.
- **Each value** ge.u makes in single precision from the CP's 32-bit value v (its float path's u32n:
  f = trunc24(v) x 2^-32, the single the CP makes, exact): u = (f x scale) + magic, each step
  rounded to nearest, the field the low bits of u's mantissa; scale and magic ge.u's own (its table
  at 0xFFF13D10 in 6.2's ge.u; CONFIRMED by injection, every one of 35,000-odd values and the 3 that
  round(v (2^n - 1) / (2^32 - 1)) misses, and for `RGB_5` all 65,536 values of 16 bits):

  | Kind | Scale | Magic | Field |
  |---|---|---|---|
  | `I_16` | 65535/65536 | 128.0 | low 16 bits |
  | 12 bits (`I_12A_4`, `IA_12`, `RGB_12`, `RGBA_12`) | 4095/4096 | 2048.0 | low 12 |
  | `RGBA_8` | 255/256 | 32768.0 | low 8 |
  | `RGBA_4` | 15/16 | 128.03125 | bits 15:12 |
  | `IA_8` | 255/256 | 128.001953125 | bits 15:8 |
  | `RGB_5`, R | 31/32 | 4.015625 | bits 20:16 |
  | `RGB_5`, G | 63/64 | 4096.0078125 | bits 10:5 |
  | `RGB_5`, B | 31/32 | 128.015625 | bits 15:11 |

  Bytes come out as they are in every 8-bit field and as round(b x 4095 / 255) in a 12-bit one.
- **Checked** offline (2026-12-05): venice HLE's texture memory words equal venice JIT's for all
  120 loads (every kind and count of components, shorts and bytes, 32 x 8, 64 x 16, 16 x 4 x 4, 8 x
  8 x 2 and 32 x 2 x 8) but where ge.u writes nothing meaningful (`RGBA_8` of three components'
  alphas, `RGB_12`'s fourth slice: venice HLE writes 0xFF and 0); probes tk1 and tk2
  ([re-tests.md](re-tests.md#injected-probes)): each of the eight kinds drawn NEAREST, blended over
  grey, within 0.11 / 255 of GL's colour in venice JIT and in venice HLE (with the byte filter,
  before [The texel's precision](#the-texels-precision); not measured since), both models' planes
  the same (`rerast` and gfxview). Not run live; no program seen uses one.
- **OPEN**: an `IA_8` texture under 0x418F = 1 (td_sf binds 397 so) drawn with GL_SRC_ALPHA
  blending and modulated: the raster models' label rule (`raster.c` `texel_put`, buttonfly's
  labels) blends by the texel's alpha, venice HLE ([A texture without
  alpha](#a-texture-without-alpha-0x418f)) by the fragment's. Which the hardware does isn't known.
  And an `I_16` texture is bound as a shadow texture's (0x400, 0x500 bicubic), so the models test
  against it rather than sample it ([Shadow textures](#shadow-textures)): what tells the hardware
  apart is OPEN.

`RGB_5` and `RGBA_4` (2026-11-28) are perfly's: 0x7200 pairs with the format by the bind's address,
each bind's 0x3010 a download's place. The packing is libgl's (`sub_F1AD1D0`'s cases for the two
formats, the source's A B G R 16 bits apart): CONFIRMED by decoding 22 of perfly's downloads each
way, only these giving pictures (brick, grass, signs) rather than colour noise.

So a texture is on unless 0x7200 says none, whatever the blend program. The list at 0x8044 only
looked like a switch because of buttonfly's labels (a kind-0xD entry is GL_SRC_ALPHA). Its faces are
textured too, with a brushed grey surface. In click6 they have only the font bound, whose blank
texels are I = 255, A = 0: with no blending that looks untextured. A trace that never writes 0x7200
goes by the list, with the font's format. A 0 written is `TV_I_GETS_R`'s type ([Component
select](#component-select)).

#### The texture environment

2026-11-06, raster.c `tex_env`. 0x4184 bits 7:2 are the word libGLcore's `__venTexEnv` compiles the
mode to, which OpenGL sends in u.lo D4. IRIS GL's `tevbind` reaches the same register another way
(u.lo D4 never appears in its traces; how isn't traced, only the result). The colour is 0x4185-0x4187,
12 bits each, from u.hi 9D 2D-2F (GL's order R, G, B: INFERRED, Skyfly's are grey).

| 0x4184 bits 7:2 | Mode | Colour | Alpha |
|---|---|---|---|
| 0x08 | `GL_MODULATE` | Cf T | Af At |
| 0x68 | `GL_BLEND` | Cf (1 - T) + Cc T | Af At |
| 0x1C | `GL_DECAL`, RGB texture | T | Af |
| 0x54 | `GL_DECAL`, otherwise | Cf (1 - At) + T At | Af |
| 0x0C | no texture (0x7200 says so too) | | |
| 0x0C | IRIS GL's `TV_ALPHA`, which `tevdef` takes only with a `TX_I_16` texture, a shadow map | Cf | Af T |

CHECKED against every triangle state in `td_live5`'s first 180 M records (a session by hand with
buttonfly, Skyfly and other demos): 0xA is modulate; 0x369 is blend, on exactly Skyfly's terrain and
clouds, whose `tevdef`s say `TV_BLEND` with colours 0.1 and 1; 0xE and 0x30D go with no texture. The
formulas are GL's definition in 12-bit colours and the texel's 12 bits ([The texel's
precision](#the-texels-precision)): modulate C T / 4095, blend (C (4095 - T) + Cc T) / 4095, decal
(C (4095 - At) + T At) / 4095, the alpha A At / 4095, each truncated (GUESS: the hardware's
rounding; fly's frame is the same either way). The decal rows are from libGLcore; IRIS GL's
`TV_DECAL` sends 0x54 too (newtoy: 0x4184 = 0x56), and SGI's image of newtoy's round_pnts fits the
0x54 row with the texel's own alpha (FITTED, 2026-12-01: [A texture without
alpha](#a-texture-without-alpha-0x418f)). Modulate and blend were the first two with pixels to
compare; Skyfly under modulate had black holes in its sky and inverted terrain shading.

A one-component texture's alpha goes by the flag libGLcore sends as the bind's word 29 and u.lo
D4's second word, which the GEs pass to 0x418F ([A texture without
alpha](#a-texture-without-alpha-0x418f)): 1 for a luminance texture, whose environment keeps the
fragment's alpha; 0 for an intensity texture, whose texels' alpha is their intensity (`IA_8` of one
component).

Open: bits 9:8 = 3 with bits 1:0 = 1 is fog on, not modelled: the colour is 0x4188-0x418A (GUESS
from Skyfly's values). The table at 0x4120-0x413C is linesmooth's coverage table, not fog's
([Antialiasing](#antialiasing)); a 128-word table at 0x4000-0x407F comes with the fog colour in
recc1 (INFERRED: fog's, not decoded).

#### Drawing

The colour planes through the environment, the A plane times the texel's alpha (not under a decal),
then the blend program. The font with GL_SRC_ALPHA under modulate keeps its own formula
([The label rule](#the-label-rule), below).

#### A texture without alpha (0x418F)

INFERRED 2026-11-29 from GLQuake on IRIX 6.2 + patch 2739 (`build/quake/qt3`, recorded with
`--jit`); raster.c `Tex` `noalpha`, raster.asm `poly_fill` (a Tri's flag 0x800), raster.comp
`tri_texel`. OpenGL's u.lo 6D sends a flag in its last word (word 29: 1 for GLQuake's textures of
three components, 0 for those of four; libGLcore's rule is below), and the GEs pass it to
passthrough 0x418F: in all 36,309 binds of the session, 32,725 with 1 and 3,584 with 0, 0x418F was
the word (`getest -t` with `GETEST_WORDS`).
`ge.u` leaves the alpha byte of the RGB texels it formats (u.hi 5F) as whatever its register held
([re/hle-opengl.md](re/hle-opengl.md) "glTexImage2D from patch 0918: u.hi 5F"), and GLQuake draws its
status bar, an RGB texture, with the alpha test on (GL_GREATER 0.666). With those bytes read as the
texels' alpha the bar was cut into stripes, older frames' digits and text showing through (the live
JIT run too). With 0x418F = 1 read as GL's rule, an RGB texture's alpha is 1, the replay's last frame
has the bar whole, as the HLE draws it (the HLE makes the bytes 0xFF itself), and so has a live
JIT run since (`build/quake/qj2`).

**OpenGL's rule for word 29** (CONFIRMED from IRIX 6.2 libGLcore's code, 2026-12-12:
`__venTexturingON` for the bind, `__venTexEnv` for u.lo D4's second word): 1 under `GL_DECAL`;
under `GL_MODULATE` and `GL_BLEND` 1 for a texture of an odd count of components (one or three)
unless its base format is `GL_INTENSITY_EXT`, else 0. 6.5.22's IP19REV `__venTexturingON` has the
same rule. So it is 1 for a luminance or RGB texture, whose GL alpha is the fragment's, and for an
alpha texture, whose GL alpha takes the texel's: libGLcore loads those as intensity textures
([Texturing on](#texturing-on) "Alpha textures"). A colour table, while on, sets it by its own rule
([re/hle-opengl.md](re/hle-opengl.md#sgi_texture_color_table-uhi-62-63-uhi-9d)).

**What 0x418F = 1 does** (INFERRED 2026-12-01, from SGI's newtoy images): the environment's alpha is
the fragment's, Af, not multiplied by the texel's; a decal still mixes the colours by the texel's
alpha. IRIX 5.3's IRIS GL sends word 29 = 1 exactly where GL's environment leaves the fragment's
alpha alone: in live run nt1 (newtoy's ten tests, CONFIRMED by the trace's 14 binds, and by the GEs'
0x418F in `getest -t` with `GETEST_WORDS` for the 11 its replay reaches: it sends nothing for
tex_loop_blnd_2's three), 1 for a one-component texture (0x7200 = 4) under modulate or decal and for
`RGBA_8` and `IA_8` under decal (0x4184 = 0x56), 0 for `RGBA_8` under modulate. round_pnts decals an
`RGBA_8` texture whose texels' alpha is their red byte (its download decodes to newtoy's
three-channel `fendi.rgb`, A = R) with 0x418F = 1, and its 119 isolated points on SGI's image fit Cf
(1 - At) + T At with the texel's own alpha (sharpened: [Sharpen and detail](#sharpen-and-detail);
mean error 0.6 of 255), not T alone (the texel's alpha 1: mean 16). For GLQuake's RGB textures,
under modulate, the two readings draw the same pixels. venice HLE has this reading (gl.frag), and so
have the model and the JIT's raster since the next night (raster.c `noalpha`: the A plane not
multiplied by the texel's alpha for the alpha test or the blend, a decal mixing by it; raster.asm's
flag 0x800, raster.comp's Tri), where texels' alpha of 255 would draw such a decal as T: SGI's
tex_combo_2_afun through the JIT went from 9.8% of its drawing area more than 16 / 255 off to 1.8%
(`tools/re/ntgold.py`). The label keeps its texel's alpha, as before, and a shadow texture's is its
own. Other commands write it too (u.hi 44, 83, 89, 8B and p.hi 17): glDrawPixels' u.hi 8B writes 1
with 0x7200 = 0x600, no texture ([re/hle-irisgl.md](re/hle-irisgl.md)), and every bind writes it
again. click6's IRIS GL binds (its `IA_8` font under modulate) write 0
([re/hle-irisgl.md](re/hle-irisgl.md) "u.lo 6D").

#### The label rule

The texel's intensity modulates the triangle's colour and its alpha blends over the frame buffer in
12-bit linear space: `out = (c * I / 4095 * A + dst * (4095 - A)) / 4095`, I and A the texel's 12 bits
([The texel's precision](#the-texels-precision)), written as RGB (GUESS:
buttonfly's state). It applies to an `IA_8` texture under modulate when the 0x8044 list has its
kind-0xD (GL_SRC_ALPHA) entry (raster.c `texel_put`). Textured spans take the depth test too.
Each channel takes the texel's own value (GUESS, as the rule): an `IA_8` texel is
I in all three but after a lookup table, whose colours the rule had made grey ([Texture lookup
tables](#texture-lookup-tables); probe lut2's `GL_LUMINANCE_ALPHA` cell). A component select's
texture never takes the rule (GUESS: [Component select](#component-select)).

#### The alpha test

INFERRED 2026-11-28 from perfly; `raster.c` `poly`, `raster.asm` `atest_here`, `raster.comp`.
Passthrough 0x4197 holds the func (AF_*: 0 never, 1 <, 2 ==, 3 <=, 4 >, 5 !=, 6 >=, 7 always, the
test off) in bits 14:12 and a 12-bit ref in 11:0: IRIS GL's `afunction` (u.hi 46) sends its 8-bit
ref x 16 + 7, OpenGL's glAlphaFunc 4095 ref - 1/2 rounded down ([re/hle-opengl.md](re/hle-opengl.md)
"u.lo 9A", CONFIRMED there by `rerast --pt`). perfly's trees are billboards of `RGBA_4` textures
clear around the tree, drawn between afunction(70, AF_GREATER) (0x4197 = 0x4467) and afunction(0,
AF_ALWAYS) (0x7007), 115,740 times each in its recording; without the test their clear texels drew
as olive rectangles over the town behind them. The model: the fragment's alpha (the A plane times
the texel's alpha, as for blending) is compared with the ref in 12 bits (GUESS: the precision)
before the stencil and the depth, and a fragment that fails changes nothing. Not on a label, a
colour index or the popup planes. A triangle carries it in its header's [27] (gfx.inc).

#### The environment colour

TV_BLEND's: 0x4185-0x4187 from u.hi 9D's registers 0x2D-0x2F, 12 bits each. perfly blends its cloud
sky (a 128 x 128 `I_12A_4`) toward 0xCCC in each (0.8 grey). The venice HLE takes them from u.hi 9D
(`hgl_texreg`) into its texture blocks.

#### Texture registers

([raster.asm:7892](../gfx/raster.asm#L7892), `tex_setup`) 48-bit words with 12 fraction bits. W
0x25, S 0x29, T 0x2D hold the start value at the start pixel's centre; +1 is the step in the span's
x direction (signed by c), +2 the step per row (signed by sg), +3 10 x the x step. S = (s - base) N
2^19 and W = 2^17 q (base = floor(min s) - 1), so a texel coordinate is S / W / 4 whatever N is: the
GE has already scaled s by N. The model computes 16.16 texel coordinates as `S 2^14 / W` (toward
zero). With constant W that is one divide at the start pixel, then steps. When W has steps, as on a
button turning in perspective, every plane is evaluated and divided per pixel (2026-11-05: ignoring
them garbled buttonfly's labels while they moved, and only then).

W at the start pixel can be 0 or less when it has steps. A triangle whose first vertex, its lowest
or highest, lies past the scissor's edge starts in the edge's row but in that vertex's column, which
can lie outside the triangle and beyond its plane's horizon (INFERRED from sgironwail's demo1). W at
each pixel decides then. INFERRED 2026-11-06 from the two sizes seen, 128 and 256 (no trace has
another). S / W across one 128 x 128 button face spans 512. At a fixed screen point Skyfly's 128 x
128 clouds jump between frames, always by a whole multiple of 512 as base changes (134 such jumps in
400 frames, nothing else).

#### Sampling

`raster.comp` / `tex.glsl` `tex_sample`, `raster.c` of the same name; coordinates wrapping mod the
level's size, or clamped to the edge (below). The level is per pixel. The paper: "based on the
worst-case of the four pixel-to-texel X and Y ratios". INFERRED that it's the plain maximum: rho =
max |du/dx|, |du/dy|,
|dv/dx|, |dv/dy| in 16.16 level-0 texels; in perspective each is (dS/dx - (S/W) dW/dx) / W, one divide at the
pixel. Lambda is log2 rho in 8.8, the fraction the next 8 bits below the top one, so linear between
powers of two (GUESS). Lambda 0 magnifies: level 0, bilinear if 0x300B says so, then sharpened or
detailed if it says so ([Sharpen and detail](#sharpen-and-detail)). Otherwise trilinear mixes the
two levels' bilinear texels by lambda's fraction (only the last level past the end of the chain),
bilinear and nearest take the nearest level. A bilinear texel mixes the 4 around (u - 1/2, v - 1/2)
by 8-bit fractions, in 12 bits: each byte widened, x as `x << 4 | x >> 4`, then each step `(x (256 -
f) + y f + 128) >> 8`, rounded; trilinear's two levels and a 3D texture's two slices are mixed the
same way ([The texel's precision](#the-texels-precision)). A triangle with no filter and no chain
([16] = 0) keeps one fetch of the nearest texel.

#### The texel's precision

INFERRED 2026-12-05 from SGI's gold frames ([re-tests.md](re-tests.md#sgis-gold-frames)), with the
paper's "maximum RBGA texel resolution is 12-bits per component", the frame buffer's. `raster.c`
`tex_x12` and `tex_mix`, `tex.glsl`'s of the same names (raster.comp and venice HLE's gl.frag share
it): a texel's bytes are widened to 12 bits, each x as `x << 4 | x >> 4`; the filter mixes the
12-bit components, each step rounded, `(x (256 - f) + y f + 128) >> 8`; and the environment takes
the 12-bit texel ([The texture environment](#the-texture-environment), [The label
rule](#the-label-rule), the alpha test and the blend's alpha the same).

- **fly** (fbfly.ven1: its terrain `RGBA_8` under modulate, trilinear and magnified near the eye),
  drawn by the model from live run gd1's trace: 95.0% of the screen equal to SGI's, the misses one
  step either way in balance (33,181 darker, 31,533 lighter). Variants on the same frame: bytes,
  each step truncated, 72.0% (1 or 2 / 255 too dark in 28%), bytes with each step rounded 83.2%
  (centred, but a byte's step is 16 / 4095 and SGI's aren't so coarse), widened as `x << 4` 85.2%
  and widened with each step truncated 93.7% (both too dark), the modulate rounded the same as
  truncated, `(C (T + T >> 11)) >> 12` for `C T / 4095` 93.7%. The fractions' width can't be told
  apart from 7 to 12 bits (95.06% to 94.79%); 6 bits is less (92.7%). In a 32 x 32 box whose texels
  and fractions were logged, the exact bilinear value floored is centred on SGI's (+0.025 / 255 on
  average) and a fitted texture coordinate offset is nil (0.003 texel), so the coordinates and the
  colour are right: what is left is the arithmetic's last bit.
- **newtoy** (SGI's images, `tools/re/ntgold.py` on nt2f), the drawing area equal to SGI's, where
  bytes truncated gave the figure in brackets: in venice JIT and the model fat_tex_stip_line 84.7%
  (76.1%), tex_combo_2_afun 97.1% (92.0%), tex_loop_blnd_2 (lines and labels) 85.0% (73.1%); in
  venice HLE fat_tex_stip_line 84.3%, tex_combo_2_afun 95.9%, tex_loop_blnd_2 88.9%, round_pnts
  67.0%, and fly 94.8%.
- **shad** (a shadow texture under modulate) was 99.69% equal either way, its percentage-closer mix
  kept in bytes; that mix is in 12 bits too, as SGI's frame shows ([Shadow
  textures](#shadow-textures)).
- **Not known:** the 16-bit kinds' fields are widened to bytes first (`texdec.comp`, `raster.c`
  `tex_t16`) and the 12-bit kinds keep their top 8 bits ([Texturing on](#texturing-on)), so the low
  bits of those are the widening's, not the texture's (GUESS); no gold frame has one.

#### Sharpen and detail

The magnification filters of `SGIS_sharpen_texture` and `SGIS_detail_texture` (1995) and IRIS GL's
`TX_SHARPEN`, in both models and venice HLE (`raster.c` `tex_xmag`; `tex.glsl`'s of
the name, which raster.comp and gl.frag share). Akeley's paper: "Texture magnification can be done
by extrapolation of mipmap levels". SGIS_sharpen_texture's T = (1 + F) T0 - F T1 extrapolates level
0's linear sample T0 away from level 1's, T1; SGIS_detail_texture's T = T0 + F (2 D - 1) (ADD) or T0
(1 + F (2 D - 1)) (MODULATE) adds a detail texture's sample D, taken at 2^-L times level 0's scale;
F is a function of the LOD in both (SGIS's default points (0, 0) and (-4, 1)).

- **0x300B's magnification** (CONFIRMED from IRIX 6.2 libGLcore's `__venTexParameter`): bits 6:2,
  beside the minification in 1:0. 0x60 nearest and 0x64 linear (bits 6:5 set: the plain filters);
  0x08 sharpen, 0x48 its alpha alone (bit 6 leaves the colour plain) and 0x28 its colour alone (bit
  5 the alpha); 0x14 detail ADD and 0x10 MODULATE, 0x54 / 0x50 the alpha alone and 0x34 / 0x30 the
  colour alone; bits 11:9 the detail's level + 4 (`GL_DETAIL_TEXTURE_LEVEL_SGIS`, -4 to 0). OpenGL
  sends it as u.lo D7 {3, 0x300B, 0} (glTexParameter's MAG_FILTER, DETAIL_TEXTURE_MODE_SGIS and
  DETAIL_TEXTURE_LEVEL_SGIS alike), IRIS GL in the bind (u.lo 6D) or as u.hi 9D {0x17, 0x300B}:
  `TX_SHARPEN` is 0x08 (filter words 9 and 0xA: buttonfly's font, newtoy's round_pnts, igl's texmag
  cell). Bits 4:3 = 3 aren't sent.
- **The tables** (u.hi 64-67; SGI's names are the bicubic filter's, `cp_bicubictableentriesone` /
  `two`, `GE_SENDBICUBICTABLEONE` / `TWO`): the GEs keep 32 words from u.hi 64 (sharpen's) and u.hi
  65 (detail's) and pass them through at u.hi 66 / 67 (one word, 0xFEEFFEEF) to 0x2080-0x209F and
  0x20A0-0x20BF. 64 entries each, entry i in word i / 2's bits 11:0 (i even) or 23:12 (odd): m
  signed in bits 11:2, e in 1:0, k = m 2^(e - 9) (CONFIRMED from libGLcore's converter, sub_DB16970,
  which picks the e that holds both k and 1 - k: the hardware's sum is a lerp, (1 - k) T0 + k O).
  libgl sends both at `gl_dotexturing`, libGLcore at `TexturingON`. `TX_BICUBIC` takes the two
  tables as one table of weights ([Bicubic textures](#bicubic-textures)).
- **The entry** (INFERRED from both libraries' tables): r << 2 | c from rho (16.16 level-0 texels a
  pixel; magnified under 1): c = min(3, 15 - rho's top bit), r the 4 bits below it, rho >> (12 - c)
  (r under 8 only at c = 3, rho under 1/16; rho 0, a point's, takes entry 3). libGLcore's
  `__venConvTable` samples its function at LOD -(c + (16 - r) / 8 - 2^(c - 6)) for r >= 8 and stores
  -F for sharpen and 2 F for detail. IRIS GL's table holds about log2 rho at every r and c, and -6.5
  at rho 0: the F FITTED 2026-12-01 to SGI's image of round_pnts, whose points have no slopes.
- **The sum** (`tex_xmag`; GUESS where not said): T0 is level 0's bilinear texel in 12 bits ([The
  texel's precision](#the-texels-precision)). Sharpen: O is level 1's bilinear texel (the last
  level's when the chain has no level 1: plain linear, GL's rule), d = O - T0. Detail: O is the
  detail texture's bilinear texel at (u, v) << (4 - the level field), wrapping (2^-L times level 0's
  coordinates), and d = O - 2048 (ADD) or T0 (O - 2048) >> 12 (MODULATE) (GUESS: 1/2 as 2048, the
  product's >> 12). Then T = T0 + ((m d + 2^(s - 1)) >> s), s = 9 - e, clamped to 0..4095 (GUESS:
  the rounding), in each component the mode doesn't leave plain. A 3D or a shadow texture is drawn
  plain.
- **The detail texture** (INFERRED 2026-12-06 from GLperf's detail test, gt6's tex 32): 256 x 256,
  level 0 alone, in the texture's own format (libGLcore checks the two formats are one:
  `__venUseDetailTexture`), at 0x101E's offset (bits 19:0, in 2 words, as 0x1011's) in the bank
  level 0 isn't in, as level 1's: GLperf's was downloaded with 0x3010 = 0x720264, bank 1, and drawn
  with 0x101E = 0x20264 and level 0 at 0x3010 = 0x8C, bank 0, so the two can be read at once, as
  trilinear reads levels L and L + 1 (libGLcore's `__venSetAddTexAdr` takes 0x101E from one of two
  words of the detail's allocation by a test on the base's). The model decodes it into a 256 x 256
  of its own (`tex_detail`); raster.asm's `tex_xfind` decodes it into TEXR and gives its place to
  raster.comp (a Tri's `DRAW_TEXF`) and to gl.frag (the block's [65], gfx.inc `GL_XB_DETAIL`).
- **The GEs' coordinates** (INFERRED 2026-12-06 by injection into GLperf's detail state, gt6
  172:522, the planes venice JIT's GEs send): the move of [Texture registers](#texture-registers),
  base = floor(min s) - 1, takes its minimum over each primitive's own vertices: a triangle's three,
  a line's two, a point's one, a quad's or a polygon's triangles each their own. A clamped axis
  isn't moved. Level 0 repeats, so only the detail texture sees the move: its coordinates wrap at
  256 texels, and a move of W level-0 texels is W << (4 - level) of the detail's (a 16-texel texture
  at level -3: 128). venice HLE moves a detail draw's coordinates the same way in gl.vert
  (`ge_toff`).
- **The level of detail**: the entry a pixel takes needs rho to a few parts in 65,536 near each
  power of two. Venice HLE's gl.frag takes the texture coordinates' derivatives at
  the pixel itself, as the model does ([Sampling](#sampling): d(S/W)/dx = (dS/dx - (S/W) dW/dx) /
  W), from tc over the clip w, which is linear in the screen; it had differenced its 2 x 2 quad's
  neighbours, half a pixel off, so in perspective every entry's band came out shifted (dt1 1,260 ->
  71, sh1 2,098 -> 896). A primitive drawn at one texel a pixel is magnified or not as its snapped
  vertices make its slopes, up to 0.1% either side of 1: GLperf's tex 32 draws 120 triangles so, 30
  magnified by venice JIT's GEs, and venice HLE took 7 of them the other way until gl.vert had
  OpenGL's grid rule: a window coordinate within 3/2048 pixel below a 1/16 line goes to the cell
  above ([re/hle-opengl.md](re/hle-opengl.md#pixels-the-vertex-grid-lines-points), CONFIRMED by
  injection).
- **venice HLE** (`gfx/hlegl.asm`): u.hi 64 / 65 into the context's tables (`hgl_xtab`), u.hi 66 /
  67 copied to the raster's (`hgl_xsend`, `hle_rtab`), 0x101E from the bind's word 26 or u.hi 9D
  0x26; a textured record whose magnification is sharpen or detail carries the sharpen and detail
  block after its texture block (`xmag_block`, gfx.inc's `GL_F_XMAG`, `GL_XB_WORDS`: both tables,
  0x101E and the decoded detail's place), which gl.frag's texture branch applies with tex.glsl's
  `tex_xmag`.
- **Measured** (offline): newtoy's round_pnts against SGI's image (libgl's table, decal, sharpened
  points): venice JIT and the model 65.82% of the drawing area equal, 0.79% more than 16 / 255 off
  (without sharpening 43.96% and 26.08%); venice HLE 66.92% and 0.38%. gt6's GLperf tex 32 (DETAIL)
  and 33 (SHARPEN), venice HLE against venice JIT: 119 and 144 pixels 16 / 4095 or more apart (tex
  33's texture has one level, so its sharpen is linear). Probes sh1 (IRIS GL's `TX_SHARPEN` in igl's
  texmag cell) and dt1 (OpenGL's detail in GLperf's state): venice HLE within 16 / 4095 of venice
  JIT but on 896 and 71 of their 42,942 and 44,512 pixels. Those are ties, a texel coordinate on a
  texel's edge, which venice HLE's floats and the models' fixed point take to different texels; the
  sum multiplies the step by up to 7.5 (sh1's 1 + 6.5) and 16 (dt1 at level -4, the detail's
  coordinates 16 times level 0's).
- **Not known:** the sum's rounding and MODULATE's scale (GUESS above); a detail texture of another
  size (GLperf's and dt1's are 256 x 256); SGI's gold images have no magnified triangle under either
  filter (round_pnts' points take entry 3 alone), so the other entries are the libraries' tables,
  read as the models read them.

#### Bicubic textures

IRIS GL's `TX_BICUBIC` (0x230 in IRIX 5.3's `GL/glconsts.h` and 6.2's `oldgl/gl.h`), in both
models and venice HLE (`raster.c` `tex_bicubic`; `tex.glsl`'s of the name, which
raster.comp and gl.frag share). No recorded session and no gold frame has one: probe bc1 is the
evidence.

- **The texture** (CONFIRMED from IRIX 5.3's libgl, the IP7RE library: its `texdef` and its packer,
  `sub_F18354C`): libgl marks a texture bicubic when `texdef2d`'s minification or magnification is
  `TX_BICUBIC`, `TX_BICUBIC_GEQUAL` or `TX_BICUBIC_LEQUAL` (0x230, 0x290, 0x2A0), and lays it out as
  two halves of one level, with no mipmaps: the even columns at 0x3010's place (half 0) and the odd
  columns at 0x101E's offset in the other bank (half 1), where a detail texture goes ([Sharpen and
  detail](#sharpen-and-detail)). Each half is an ordinary W / 2 x H level in the format's memory
  order ([W x H](#w-x-h)) whose strips are half as wide: 32 half-columns at 16 bits a texel, 16
  otherwise. Half h's texel (x, y) is the texture's (2x + h, y). u.hi 5E downloads each half as a
  level of its own.
- **The bind** (CONFIRMED from libgl's jump tables): 0x7200 = 0x100 | the type ([Texturing
  on](#texturing-on)); 0x1005 the whole texture's W x H, with no chain; 0x300B 0 when both filters
  are `TX_BICUBIC`; 0x1003 4 for the 16-bit formats and 3 for the others, one less than an ordinary
  texture's; 0x101E the odd columns' offset. The GEs pass the bind and the tables through as they
  are, and a bicubic texture's planes are an ordinary one's (CONFIRMED by injection into igl's
  texmag cell, gt6 172:80), so the filter is the raster's.
- **The table** (CONFIRMED by extraction and from libgl's loop): the 64 words of 0x2080-0x20BF
  that u.hi 64 / 65 and 66 / 67 send. These are [Sharpen and detail](#sharpen-and-detail)'s two
  tables, read here as one table (SGI's names, `cp_bicubictableentriesone` / `two`, are this
  filter's): 32 groups of two words. Group k holds the weights of the four texels about a sample
  at f = 1/128 + k / 64 of a texel, the middle of phase k: word 2k texels -1 and 0 (bits 11:0 and
  23:12), word 2k + 1 texels +1 and +2, each signed in 12 bits, 2048 = 1.
  - libgl's default table is round(2048 c(x)) of Mitchell and Netravali's cubic with B = 0 and C
    = 1: c(x) = |x|^3 - 2 x^2 + 1 below 1 and -|x|^3 + 5 x^2 - 8 |x| + 4 below 2. Group 0's texel
    0 is 2047, the field's largest.
  - `TX_BICUBIC_FILTER` (0x4000) gives B and C. libgl evaluates the cubic in single precision
    (`sub_F183350`) and converts each weight (`sub_F1834B4`): below -1 0x800, from 2047 / 2048
    up 0x7FF, else trunc(2048 x) & 0xFFF.
- **The filter** (GUESS beyond the table): uu = u - 0.5 texel (16.16, as bilinear's), the texels
  floor(uu) - 1 to + 2 in each axis, wrapping or clamped to the edge as any texture's
  ([Clamping](#clamping)). The phase p is uu's bits 15:10. Phase p takes group p below 32 and group
  63 - p, its four weights reversed, from 32 up (INFERRED: the cubic is symmetric and the 32 groups
  cover half a texel). Each row's four texels (12 bits: [The texel's
  precision](#the-texels-precision)) are summed under the horizontal weights and rounded, (s +
  1024) >> 11, unclamped. Then the four rows are summed under the vertical weights in the same way
  and clamped to 0..4095. The filter is the same at every level of detail: with no mipmaps, a
  minified texture aliases.
- **The models**: `raster.c` decodes the halves into one W x H texture (`tex_lay`, `tex_chain`).
  raster.asm's `tex_find` / `tex_decode` decode each half through `texdec.comp` into one texture at
  TEXR (a header's bit 29 marks a half and bit 30 which one: each texel goes to column 2x + h). A
  Tri's filter word bits 4:3 = 3 is bicubic, its table the batch's `DRAW_TEXF` record (all 64
  words).
- **venice HLE**: a textured record whose type is 0x100 | the format carries the sharpen and detail
  block (gfx.inc `GL_XB_WORDS`, 66 words: both tables, 0x101E and the detail
  texture's place). gl.frag's bicubic branch takes its table; the texture is decoded as the JIT's.
- **Checked** (offline, 2026-12-07): probe bc1, IRIS GL in igl's texmag cell (gt6 172:80): six
  formats; libgl's default table and Mitchell's B = C = 1/3 through libgl's conversion; magnified,
  minified, wrapping, clamped, in perspective, and about a strip's edge.
  - `raster.c` is equal to venice JIT in every pixel and plane.
  - venice HLE is within 16 / 4095 of venice JIT but on 2,200 of 41,610 pixels (at most 124 /
    4095). Each pixel of venice HLE's that differs is the model's filter at a phase (1/64 texel)
    from venice JIT's coordinates, two in the perspective cells (CHECKED by search, every pixel).
  - These are ties: venice HLE's float coordinates against the GEs' fixed point, which a phase's
    step makes visible. They are most in the minified cells, where a pixel covers many texels.
  - Approved 2026-12-07 by Ty.
- **Not known:**
  - the filter's arithmetic beyond the table: the rounding, rows before columns, the phase's bits,
    the mirror;
  - a texture whose other filter isn't bicubic: libgl still lays it out in halves, with 0x300B =
    0x64 under a `TX_BILINEAR` magnification; the models filter it bicubic throughout (GUESS);
  - a bicubic shadow map's filter (`TX_BICUBIC_GEQUAL` / `LEQUAL`, 0x7200 = 0x500): the models
    weigh the texels' passes with this filter's arithmetic (GUESS: [Shadow
    textures](#shadow-textures));
  - borders, and `TX_TILE` and `TX_SELECT` ([Open
    questions](#open-questions-and-codecomment-disagreements));
  - IRIX 6.2's libgl, not read for this: bc1 runs in IRIX 6.2's GE state with 5.3's layout and
    binds.

#### Texture lookup tables

IRIS GL's `tlutdef` / `tlutbind` and IRIX 6.2's `SGI_texture_color_table`, in both models and venice
HLE (`raster.c` `tex_tlut`; `tex.glsl`'s of the name, which raster.comp and gl.frag
share). No recorded session has one: probes lut1 and lut2 are the evidence.

- **The table** (CONFIRMED from ge.u): u.hi 62 (SGI's `cp_xlatetableentries`, 32 words) is
  `GE_XLATETABLEENTRIES` (`sub_FFEE48E8`), which copies its words into the context's table at
  ctx + 0x2A40 from the table's position (ctx + 0x2E40) and moves the position on 32, unbounded.
  u.hi 63 (`cp_sendxlatetable`, 1 word, N) is `GE_SENDXLATETABLE` (`sub_FFEE4970`): the position
  back to 0, then the table's first N words to 0x2100 on (CONFIRMED by injection into venice JIT's
  GEs in gt3's state: N = 0x100, 0x80 and 3 sent that many words, 0 none). `GE_ACT_CONTEXT`
  (`sub_FFE8D0D0`) writes all 256 from the context's copy when it activates a context.
- **The senders** (CONFIRMED from their code):
  - IRIX 5.3 libgl's `gl_tlutbind`: the bind first (`gl_dotexturing`, below), then u.hi 62 x N /
    32 and u.hi 63 {N}, N 0x80 for a table of 2 components (0x2100-0x217F alone) and 0x100
    otherwise. `tlutbind(0)` clears the table's state and binds the texture again without it.
  - IRIX 6.2 libGLcore's `__glvenim_ColorTableSGI`: u.hi 62 x 8, u.hi 63 {0x100}.
- **The layout**: entry e is in half e & 1 (e even, the low half) of 0x2100 + (e >> 1), A << 8 |
  R (a 2-component table's A << 8 | I), and of 0x2180 + (e >> 1), B << 8 | G (CONFIRMED from the
  packers: libgl's `gl_g_tlutdef` for 3 and 4 components, and libGLcore's identity tables, which
  put e's own value in entry e; the bytes' names INFERRED from IRIS GL's 0xAABBGGRR entries).
  libgl copies a 2-component table's words as the program gives them.
- **The mode**, 0x7200 bits 5:4 (CONFIRMED from the senders):
  - libgl's `gl_dotexturing` ORs 0x10, 0x20 or 0x30 into the bound texture's type for a table of
    2, 3 or 4 components: 1 an intensity table, 2 RGB, 3 RGBA. The bind's word 29 (0x418F) then
    follows the table: under 1, 0 for a 1-component texture, else its components & 1; under 2,
    its components & 1; under 3, 0.
  - libGLcore's glEnable / glDisable(`GL_TEXTURE_COLOR_TABLE_SGI`) (`__ven_enabledisable_tct`,
    `sub_DAE0BF8`) sends u.hi 9D {0x0E, the bound texture's type with bits 5:4 3 or 0} and {0x33,
    v}: on (enabled, with entries), v 1 for a `GL_LUMINANCE` or `GL_RGB` texture, else 0; off, the
    texture's own rule (1 under `GL_DECAL`, or for a format without alpha, INFERRED from its
    descriptor's bit 0, but `GL_INTENSITY`). While the table is on, `__ven_tctupdatetexregs` puts
    0x30 into every texture's type, so later binds (u.lo 6D) carry it. OpenGL's table is always
    RGBA, mode 3. The GEs write u.hi 9D's 0x0E to 0x7200 and 0x33 to 0x418F (CONFIRMED by injection
    into both releases' GEs:
    [re/hle-irisgl.md](re/hle-irisgl.md#uhi-5d-1-word-texturing-off-uhi-9d-64-66) "u.hi 9D").
- **The lookup** (INFERRED from SGI's `tlutdef(3G)` table; the arithmetic GUESS): after the filter
  and before the environment, each component's 12 bits look up by their top 8 (truncated), the
  entry's byte widened to 12 bits as x << 4 | x >> 4, as a texel's ([The texel's
  precision](#the-texels-precision)):
  - mode 1: an intensity texture's (`IA_8`, `I_12A_4`, `IA_12`, and a component select's:
    [Component select](#component-select)) I looks up R, into R, G and B, and its A looks up A;
    the colour textures pass through;
  - mode 2: under 0x418F = 1 alone (libgl leaves word 29 the texture's components & 1, and the
    table in the man page passes 2- and 4-component textures through: INFERRED), R, G and B each
    look up their own entry's R, G and B (an intensity texture's I all three), A as it was;
  - mode 3: R, G and B as mode 2's and A looks up A; `RGB_5` and `RGB_12`, which have no alpha,
    look A up by B (the man page's "R,G,B,B": INFERRED).

  A shadow texture (0x7200 = 0x400 or 0x500) takes no table (GUESS). The label rule takes each
  channel the table gives ([The label rule](#the-label-rule)).
- **The models**: raster.asm keeps 0x2100-0x21FF (`p2100`). A textured Tri with a table carries the
  mode and the format's kind in [21] bits 13:12 and 15:14 (0 intensity, 1 `RGB_5` or `RGB_12`, 2
  another) and in bits 31:16 how many entries back its batch's `DRAW_TLUT` record is (`tlut_ensure`:
  10 entries, word j at word 1 + j % 27 of entry j / 27, as `DRAW_TEXF`'s); raster.comp's
  `tri_texel` looks the filtered texel up (`tab_word`).
- **venice HLE**: `hgl_tlwords` and `hgl_tlsend` keep the GEs' table and position and the raster's
  copy, a bank's each (`tl_table`: per context, so a context's activation needs nothing more), and
  a textured record whose type has bits 5:4 set carries the lookup table block (gfx.inc
  `GL_TL_WORDS`, 256 words, [7] bit 28) after the sharpen and detail block; the texture block's
  [20] has the mode and the kind, and gl.frag looks the texel up as raster.comp does.
  `hgl_texreg` takes u.hi 9D's 0x0E and 0x33 as the type and the no-alpha bit.
- **Checked** (offline, 2026-12-07):
  - probe lut1, IRIS GL in igl's texmag cell (gt6 172:80): `IA_8` under modes 1, 2 and 3,
    `I_12A_4` (a 1-component texture's) under mode 2 with word 29 = 1, `RGBA_8` under 1, 2 (word
    29 0 and 1) and 3, `I_12A_4`, `RGB_5`, `RGBA_4`, `RGB_12` and `RGBA_12` under 3, `IA_12` under
    1, then a second table, nearest and linear. venice HLE equals venice JIT but for 2 pixels, one
    table step apart in the linear cell (a filter tie: venice HLE's float coordinates against the
    GEs' fixed point), and colour and alpha differences under 16 / 4095 (blending's rounding, as
    tk1's);
  - probe lut2, OpenGL's table through u.hi 9D in ogl's tex3d cell (gt3 172:23): enabled for
    `RGBA_8`, `GL_LUMINANCE` (`I_12A_4`), `GL_RGB` (`RGB_5`) and `GL_LUMINANCE_ALPHA` (`IA_8`)
    textures, disabled, and an `RGBA_8` bound while it is on: no visible difference;
  - `raster.c` equal to venice JIT in every pixel and plane on both, the validation layer's log
    empty.
- **Not known**: the lookup on the hardware (no image of one: the rules above are the man page's
  table as the models read it), the index's rounding and the entries' widening; a 2-component
  table's entry order (libgl copies the program's words); u.hi 62s past 256 words with no u.hi 63
  between (ge.u writes on past its table, over the position; venice HLE drops them); u.hi 9D's
  0x0E while texturing is off (venice HLE doesn't turn texturing on).

#### Component select

IRIS GL's `TV_COMPONENT_SELECT`, a `tevdef` property (glconsts.h's texture environment definitions:
`TV_I_GETS_R` 0x310 to `TV_I_GETS_I` 0x370), in both models and venice HLE (`raster.c` `tex_selt`,
`tex_selc` and `tex_sel`; `tex.glsl`'s `tex_sel`, which raster.comp and gl.frag share). A selection
draws one or two of a 16-bit texel's fields as an intensity texture. No recorded session has one:
probe cs1 is the evidence.

- **The bind** (CONFIRMED from libgl's code: IRIX 5.3's `gl_dotexturing`, its selection at
  0x0F1A30D0): a selection replaces the type's bits 7:6 and 3:0 (type & 0xFFFFFF30) and sets the
  bind's word 29 (0x418F). The lookup table's mode is ORed into bits 5:4 after it, and the
  environment sets words 28 and 29 after that, as for any texture (a decal's word 29 is 1):

  | Selection | 0x7200's bits 7:6 and 3:0 | Word 29 |
  |---|---|---|
  | `TV_I_GETS_R` | 0 | 1 |
  | `TV_I_GETS_G` | 0x40 | 1 |
  | `TV_I_GETS_B` | 0x80 | 1 |
  | `TV_I_GETS_A` | 0xC0 for a `TX_RGBA_4` texture, 0x82 for a `TX_IA_8` one; other formats keep their type | 1 |
  | `TV_IA_GETS_RG` | 1 | 0 |
  | `TV_IA_GETS_BA` | 0x81 | 0 |
  | `TV_I_GETS_I` | 2 | 1 |

- **The GEs** (CONFIRMED by injection: probe cs1's 16 binds through venice JIT's GEs in gt6's
  state, `rerast --pt`): word 1 reaches 0x7200 and word 29 reaches 0x418F unchanged for every
  selection (0, 0x40, 0x80, 0xC0, 1, 0x81, 2 and 0x82), and with a lookup table (0x90, 0x31).
- **The fields** (INFERRED from the two formats' texels, [Texturing on](#texturing-on): `RGBA_4`'s
  R 3:0, G 7:4, B 11:8 and A 15:12; `IA_8`'s I 7:0 and A 15:8): bits 7:6 are a field's place s in
  the 16-bit texel, in nibbles, and bits 3:0 its kind:
  - 0: a 4-bit I at nibble s (`I_GETS_R`, `_G`, `_B`, and `RGBA_4`'s `I_GETS_A`);
  - 1: a 4-bit I at nibble s and a 4-bit A at nibble s + 1 (`IA_GETS_RG` s = 0, `IA_GETS_BA`
    s = 2);
  - 2: an 8-bit I at nibbles s and s + 1 (`I_GETS_I` s = 0, the intensity byte, and `IA_8`'s
    `I_GETS_A` s = 2, the alpha byte).

  libgl sends no other kind, and kind 2 at places 0 and 2 alone.
- **The models**: a selection's texels decode as `RGBA_4`'s, each nibble x 17 a channel (kinds 0
  and 1), or as `IA_8`'s, the low byte I in R, G and B and the high byte A (kind 2). After the
  filter and before the lookup table, the selection takes its I from channel c into R, G and B:
  c = s for kind 0, s & 2 for kind 1 (libgl's s is 0 or 2), and 0 or 3 for kind 2 at s = 0 or 2
  (GUESS: places 1 and 3 as 0 and 2). Its A comes from channel c + 1 for kind 1, and is the I
  itself for kinds 0 and 2 (GUESS; the I kinds' word 29 = 1 keeps the fragment's alpha, and only a
  decal mixes by the texel's: [A texture without alpha](#a-texture-without-alpha-0x418f)). A lookup
  table looks the result up as an intensity texture's ([Texture lookup
  tables](#texture-lookup-tables)), and the label rule never applies to a selection (GUESS:
  buttonfly's font has none).
  - `raster.c` `tex_fmt` returns 7 or 3 for a selection, and `texel` applies `tex_sel`.
  - raster.asm's `frag_tex` keeps the code (8 | IA << 2 | c, `tx_sel`) for a Tri's [20] bits
    15:12, which raster.comp's `tri_texel` applies.
  - `raster_gl_tex` decodes venice HLE's textures as the models do. venice HLE's `tex_block`
    (gfx/hlegl.asm) puts the code in the texture block's [20] bits 10:7, which gl.frag applies.
  - Only plain 2D types (bits 11:8 0) take a selection. A bicubic or 3D type with one draws no
    texture, as before.
- **A 0 written** is `TV_I_GETS_R` (`raster.c` `PTSET`, raster.asm `p7200w`). A trace that never
  writes 0x7200 still goes by the 0x8044 list ([Texturing on](#texturing-on)). Every recorded
  trace in the regression draws as before (2026-12-07: 231 checks, cs1 new).
- **Checked** (offline, 2026-12-07): probe cs1, in igl's texmag cell (gt6 172:80), uses lut1's
  two textures, drawn as 48 x 48-pixel quads, white, modulated and blended over grey:
  - `RGBA_4` under each `I_GETS` selection, `IA_GETS_RG` and `IA_GETS_BA`;
  - `IA_8` under `I_GETS_I` and `I_GETS_A`;
  - `I_GETS_G` magnified and linear; `IA_GETS_BA` decaled;
  - `I_GETS_B` through lut1's mode-1 table and `IA_GETS_RG` through its mode-3 table;
  - `IA_8`'s two selections and `RGBA_4`'s `I_GETS_A` and `IA_GETS_BA`, magnified and linear.

  Each cell is drawn as the textures' fields predict: `RGBA_4`'s R rises across the texture and G
  falls up it, B falls across and A rises up; `IA_8`'s I and A are bytes in x and y. venice HLE
  equals venice JIT but for differences under 16 / 4095 (5,332 pixels' colour and 3,648 alpha
  planes: blending's rounding). `raster.c` equals venice JIT in every pixel and plane before and
  after the script, and the validation layer's log is empty. Approved by Ty, 2026-12-07.
- **Not known**: the selection on the hardware (no image of one: the fields are the models'
  reading of libgl's bits); the alpha of the I kinds; kind 2 at places 1 and 3; a selection on a
  texture of another format (the models read any texture's texels as 16-bit ones then, which a
  32- or 64-bit texture's aren't); a bicubic or 3D texture with a selection.

#### Clamping

INFERRED 2026-11-28 from perfly; `raster.c` `tex_ix`, `tex.glsl` of the name. u.lo 6D's words 8 and
9, passthroughs 0x1008 and 0x1009, are 0, or 0x80000 - W and 0x80000 - H (a 128 x 64: 0x7FF80 and
0x7FFC0; shad's 512 x 512, which asks for TX_CLAMP: 0x7FE00 both), and the bind's word 0 has bits 4
and 5 set with them. The GEs' planes say what they mean: a wrapping axis's coordinates come moved by
a whole period (base = floor(min s) - 1, above), a clamped axis's as they are. At the corners of
perfly's first triangles a 512 x 64 road with 0x1008 set starts at u = 0 and 511, v = 64 and 127; a
32 x 32 with 0x1009 set at u = 32 and 63, v = 0 and 31; every texture with neither starts both in
[N, 2N). So 0x1008 set clamps s to the edge and 0x1009 t: a texel index past the level's side is its
last texel (nearest and bilinear alike, no border), a wrapping one is masked. perfly clamps most of
its textures in one axis or both (its sky, mountains, building fronts, lamp posts, a road). 0x100A
is r's, 0x80000 - D or 0, for 3D textures ([3D textures](#3d-textures)); shad's 2D map has 0x7FFFF,
D being 1. A shadow texture clamps whatever they say.

A clamped coordinate stays at the edge however far off it is: each pixel's is held to 2^14 texels
(`tex_c32`) before it becomes 32 bits. The coordinates that a triangle with constant W steps through
wrap at 2^15 texels, which a masked index doesn't show and a clamped one does, so a clamped
texture's triangle divides at every pixel when it starts 2^14 texels off or steps by 4 a pixel
(`tex_far`).

#### Large texture coordinates

2026-12-24; `raster.c` `tex_setup`, `tex_pw`; `tex_setup` in raster.asm. A word of a coordinate plane
holds 2^13 texels at a vertex. In a triangle that goes further from its base the GEs scale S, T or R
down by a power of two and say so in passthrough 0x1004: S's in bits 2:0, T's in 5:3 and R's in 8:6.
The raster scales them up again. The bind's own word follows the triangle: 0, or 0x140 (R's field 5)
for a shadow texture.

- CONFIRMED from `ge.u`, the same code in IRIX 6.2's and 6.5.22's. A triangle's setup has it from
  0xFFE66FA8 on: with e the exponent of the axis's largest coordinate and n log2 of the side, the
  plane is made with 2^(18 - e) in place of the bind's 2^(5 + n), and the field is e + n - 13. u.lo 6D's
  routine (0xFFE70D00) keeps the limit, 2^(13 - n) less a margin, the scale and n of each axis at
  0x32C0, 0x32D8 and 0x32F0. The routine at 0xFFE74848 does the same for the polygons that are cut
  up first, and masks no field: shad sends 0x5FE, whose R field would be 23. The models take 3 bits
  (GUESS).
- Every whole microcode at hand has it, 181 releases from IRIX 4.0.5 to 6.5.22.
- It takes more than about 63 repeats of a 128-texel side in one triangle, 31 of 256, 15 of 512, 7
  of 1024 or 3 of 2048; a side of 4096 has it in a single one, the base being floor(min s) - 1.
- A clamped axis has no base and only its greatest coordinate is looked at (CONFIRMED from a
  recording: s from -2000 to 1.5 on 64 texels came unscaled, more than the word's 48 bits hold).
- A shadow texture's R is 2 R / W at 5 ([Shadow textures](#shadow-textures)), so 2^(field - 5) times it.
- What is past 3 comes off W's words instead, for the products to stay in 64 bits, and the triangle
  divides at every pixel.

Among some 60 recordings:

- SGI's projtex ("Projected Textures", the Crimson) sends 1 for S in every frame, for a triangle of
  the left wall with a vertex behind the projector ([re/hle-irisgl.md](re/hle-irisgl.md), "u.lo
  31"). With the scale its spots of light run on from the triangle beside it (16,600 pixels of the
  frame). CONFIRMED by the planes: with the scale S / W and T / W are the same functions of the
  pixel as in the wall's other triangles, to 0.0003 of a repeat, and without it they agree with no
  triangle's.
- shad and Volumizer 1.1's Inventor viewers send up to 7 on an axis, always with clamped textures
  and far outside them. Their pictures are the same in every pixel with and without it.

The other check is a program for the guest, run on both Onyxes: textures repeated 14 to 2,000 times
across a square, flat and in perspective, right in every pixel but the few within 1/256 pixel of a
texel block's edge (2026-12-24).

**venice HLE** takes the coordinates from the vertices, so it has nothing to scale up. Its own limit
was 2^15 texels from s = 0, where the 16.16 of `gl.frag` ends: past it, 64 repeats of a 512-texel side
or 32 of 1024, a repeating texture stayed at its last texel. Probe lt1 found it in its first run on the
graphics card (2026-12-24), in the last four columns of its 37 repeats. `tex_fix` takes whole repeats
off there since, which loses nothing: the float has steps of 1/256 texel at 2^15 texels and of an
eighth at 2^20.

#### Frame buffer to texture memory

INFERRED 2026-11-15 from SGI's shad, "Fast Shadows" in IRIX 6.2's demos; `raster.c` `tex_copy`. shad
defines its shadow map with `texdef2d(index, 1, 512, 512, NULL, props)` after
`readsource(SRC_ZBUFFER)`, the props being `TX_INTERNAL_FORMAT` `TX_I_16`, `TX_BILINEAR_GEQUAL` (or
`TX_BICUBIC_GEQUAL`), `TX_CLAMP` and `TX_FRAMEBUFFER_SRC` (IRIX 6.2's `gl.h` has the tokens; IDA on
shad has the calls). The GE reads the window's 512 x 512 region (a read, 0x4194 = 0xC: the CP side
is [re-cp.md](re-cp.md) "Frame buffer to texture memory") and writes the pixels back as a download:
`0x05`, 32 Load Data words, `0x48`, chunk after chunk. Fed through repipe with every pixel's 16-bit
value made distinct, all 262,144 texels landed as follows:

- each chunk's `0x05` word has its place in the bank, bits 31:12 in units of 2 words: 0x3010's
  offset + 16 k for chunk k ([Download](#download): the place's rule, 2026-11-27);
- a texel is 16 bits, two a word, in libGL's download order above (64-column strips of row pairs), and
  texel (s, t) is pixel (x0 + s, y0 + t): y0 the read's first row, x0 its first column, which is [0x24]
  (u.hi 83's x mod 10) pixels into the read's first 10-pixel leap;
- ge.u passes the CP's 16-bit field through unchanged (u16n into the GE, packed back: all 65,536
  values).

The CP and the GEs only ever have references for the read's pixels, so the texels are made here. A
depth copy's Load Data words are pairs of stand-ins, each half `0xFFE0 | x[3:0]` (cp.c `rbword`),
whose low bits place x0 within its leap. The real texel is the pixel's depth's low 16 bits, from the
frame buffer as the read found it. The read is of the depth buffer when its program's bank is the
depth's ([Depth and stencil reads](#depth-and-stencil-reads); shad's `loadbanks`, u.hi A2, send read
source 0, 1 and -1, and 0x8040 ends in ...EF, ...EE and ...ED: banks 0, 1 and 2). The low 16 bits
are a GUESS: shad's `lsetdepth(0, 0xFFFF)` keeps its depths below 0x10000. A copy GE 0 doesn't
describe ([Colour copies](#colour-copies), below: a trace replayed by an older build) is an N x N
texture, N the read's rows (GUESS: `texdef2d` defines the whole N x N texture). A copy ends at
anything drawn, a fill, another read, or the next download's opening ([Colour
copies](#colour-copies)).

On the GPU (`raster.asm` `tc_word` / `tc_flush`, `tcopy.comp`): the copy's words are marked in
`tex_own` and gathered in runs, and at the copy's end one compute pass, in order with the draws,
makes them from the frame buffer's depth band, or the read's colour band, into texture memory's GPU
copy (the bins buffer's TMEM). The decodes (`texdec.comp`) take a marked word from there and every
other word from the CPU's `g_texw` they are given, so the pixels never come to the host. Nothing on
the host reads texture memory but the decodes; if the guest ever did, the marked words are what it
would fetch (`vk_read_tm` does that for `gfxview -X`). CHECKED offline: texture memory from
`gfxview -X` equals `rerast --tex` word for word on shad's traces, under the validation layer, and
on 18 colour copies (below).

#### Colour copies

2026-12-06: copies of a colour buffer into any texel kind, OpenGL's `glCopyTexImage2DEXT` and
`glCopyTexSubImage2DEXT` and IRIS GL's `fbsubtexload` and `texdef2d` with `TX_FRAMEBUFFER_SRC`, in
both models and venice HLE (`raster.c` `tex_told`, `tex_cpack`; `raster.asm` `tc_word`, `tc_flush`,
`raster_gl_tcopy`; `tcopy.comp`). u.hi 60's words carry the whole copy ([re-cp.md](re-cp.md) "Frame
buffer to texture memory" has them): the texture's kind (`DST_TEXEL_*`, word 10), its components
(19), its size W x H (6, 7) and place (0x3010, 2 and 3), the source's window x and y (8, 9) and the
texels asked for, s0 .. s1 x t0 .. t1 (11-14). ge.u packs each texel from the CP's fields as it
packs u.hi 5F's ([Texturing on](#texturing-on); CONFIRMED by injection: every 12-bit value, each
kind with the counts it reads): one component field 0 (R), or the 16-bit field 3 with `[0][05]` set
(the depth copy's `I_16`); two components R and A; three R, G and B; four all four. It places them
so (INFERRED 2026-12-06 by injection into ge.u, repipe's GEs, every texel's stand-in read back: s0
and t0 0-6, w and h 1-9, larger ones, and each kind's pad):

- texel (S + i, T + j) is the read's pixel (x0 + i, y0 + j), S = s0 & ~1 and T = t0 rounded up to
  even, for i < w = s1 - s0 + 1 and j < h = t1 - t0 + 1 rounded down to even: an odd h's last row
  isn't written, and an odd s0 or t0 puts the copy a texel left or up of where GL would (texel (s0 +
  i, t0 + j));
- each row pair is ceil(w k / 4) 4 words from column S in the kind's layout, k the texel's 16-bit
  slices (1; 2 for `IA_12` and `RGBA_8`; 4 for `RGB_12` and `RGBA_12`), so the texels past w that
  fill those words are written too, as a pad: ge.u's packing of the pixel (0, 0, 0, 0), or of alpha
  4095 with 4 components (`RGBA_8` of three components: alpha 0xFF, GUESS, ge.u's is its register's
  as u.hi 5F's), and a 4-slice kind's odd w ends in a column pair's first two slices alone (A and
  B).

OpenGL can't ask for the odd ones: IRIX 6.2's libGLcore (`__glvenim_CopyTexSubImage2DEXT`) refuses
with GL_INVALID_VALUE a copy whose offsets or size aren't multiples of 32, and `glCopyTexImage2DEXT`
is a `glTexImage2D` and a copy at (0, 0). IRIS GL's `fbsubtexload` can (s0 = trunc(W u0), s1 =
trunc(W u1 - 1), t0 and t1 the same), through the same ioctl, 0x2725, whose kernel side,
`venice_subtexload`, sends u.hi 60 with them as they are.

The stand-ins say only a texel's column within its leap (cp.c `rbword`: fields 0 and 2 x[3:0] x
0x111 and the 12-bit field 3 0xE00 + x[3:0] x 0x11, which every kind ge.u packs keeps in each
slice's low 4 bits, `RGB_5`'s R as round(31 v / 4095), all 16 distinct), so GE 0 tells the raster
stage the rest at the copy's 0x220, before its read, as three words past the bus's registers
(`i860jit.asm` `tc_info`; repipe's GE 0 the same, `ge.c`): `RW_TC_KIND` (0xFD) the kind | components
<< 4 | W << 8 | H << 20 (a side of 4096 is 0), `RW_TC_ORG` (0xFC) s0 | t0 << 16 and `RW_TC_END`
(0xFB) s1 | t1 << 16. The read takes them, and each word the GEs then write is made from its own
place in the texture: a depth copy's (the depth buffer read, `I_16` of one component) as shad's, a
colour copy's (a colour buffer, a kind and count ge.u packs) by the rule above from the read's
buffer, as the frame buffer was at the read. A word the GEs don't write isn't made. A colour pixel's
fields are R, G, B and the alpha planes' A, 12 bits each (GUESS: the read-back's layout isn't known
beyond the loops' cuts), and an `I_16` colour copy's 16-bit field A << 4 | A >> 8 (GUESS, as the
host reads' 16-bit fields); any other kind and count keeps the GEs' words. `tcopy.comp`'s header has
S, T and w ([11] .. [13]).

A copy is over when its read's mode ends (0x4196 = 0) and the next download opens (0x3010 with
0x600000, then `0x05`) (2026-12-24; `.texstart` in raster.asm, reg 0x05 in `raster.c`). In every
recording with a copy the close (0x3010 with the bound texture's place) is the first thing after the
mode's end, then come a draw, a fill, a read or a download with its own opening, and no late chunk
of the copy. OpenGL Shader's chrome downloads a texture right after one: the picture that its ball
mirrors. venice HLE makes a copy whole at u.hi FF and never had the fault.

**venice HLE** makes the copy from u.hi 60's words at u.hi FF (`hlegl.asm` `hgl_tcdef`, `hgl_tcgo`;
`raster.asm` `raster_gl_tcopy`): the source the read buffer (IRIS GL `loadbanks`' read bank, or the
Z buffer; OpenGL's `glReadBuffer` buffer) of the drawable that is read, its corner as the GEs choose
it ([Pixel buffers](#pixel-buffers)), the words the rule's, made by `tcopy.comp` in order with the
draws.

Checked offline (2026-12-06): the model's texels against ge.u's own words (repipe's GEs, every
read-back field a chosen value: 13 copies over the kinds, odd places and sizes, 0 words apart);
`tcopy.comp` against `raster.c` on the same streams (18 copies, 0 words apart, the validation
layer's log empty); venice JIT's and venice HLE's texture memory against the rule on their own frame
buffers (the same 18, 0 texels apart); and probes cx1-cx4
([re-tests.md](re-tests.md#injected-probes): OpenGL's kinds and counts at multiples of 32, the
12-bit kinds, odd places and sizes, an IRIS GL window), venice HLE equal to venice JIT in every
pixel, cx1's `RGBA_8` quarter and cx2's `RGBA_12` quarter, drawn a texel a pixel, the source's own
values (approved 2026-12-06 by Ty). Not run live: no recorded session has a colour copy.

**OPEN:**

- a row wider than one of ge.u's packets (32, 16, 8 and 8 pixels for 1-4 components) whose width
  isn't a multiple of it: repipe's GEs, running ge.u, wrote such a row's first chunk at its second
  chunk's place and the second there again (w 40 of one component: chunks at words 32, 32, 96, 96 of
  the texture, for 0, 32, 64, 96), so texels went unwritten and others written twice. Whether the
  hardware does that, or the read-back's model feeds ge.u such rows wrongly, isn't known; both
  models make the words ge.u writes by the rule, and venice HLE makes them all. OpenGL can't ask for
  one; IRIS GL can;
- the scale and bias words (17, 18: 1.0 and 0 in every copy seen; not modelled);
- words 1, 15, 16, 21 and 22. In 6.5.22's handler a word 1 other than 0 takes the read's bank from
  word 15 and the colours' first word from word 16 (CONFIRMED from its code, `sub_FFECD7C0`); they
  are 0, 0 and 4 in every copy seen, and who sends others isn't known. 21 changed nothing ge.u
  wrote, by injection (0, 1, 2); 22 wasn't tried.

#### Skipped copies

2026-11-26; opt-in, `-J`. With IRIX 6.2's microcode and `-J`, the CP and the GEs skip a depth copy's
rows ([irix-fixes.md](irix-fixes.md#depth-copies-into-texture-memory)). GE 0 then sends two words
past the bus's registers, `RW_TC_BASE` (the chunks' 0x3010) and `RW_TC_COPY` (x0 | chunks << 16),
and `tc_bulk` makes in one pass what the 4,096 chunks would have: `g_texw`'s stand-ins, `tex_own`'s
bits, the runs for `tcopy.comp`, x0 and the download's state. On shad's traces the dispatches,
texture memory and `tex_own` are the same either way, and so are gfxview's screen and planes.

#### Shadow textures

INFERRED 2026-11-15 from shad; `raster.c` `tex_shadow`, `raster.comp` / `tex.glsl` of the name. shad
binds the copy with 0x7200 = 0x400, 0x1003 = 5, 0x1005 = 0x99 (512), 0x300B = 0x65, 0x1008 / 0x1009
= 0x7FE00 and 0x100A = 0x7FFFF, then 0x1011-0x101E with floats (not decoded). Its eye-view triangles
carry a fourth plane after S, T and W: R, 0x31-0x34, laid out as theirs. Against the copied depths,
2 R / W equals the texel at (S / W / 4, T / W / 4) on the lit surfaces (of 26,950 triangles' start
pixels, 5,022 at exactly 2.00 and the bulk within 3%), with texel - 2 R / W from 0 to +50 there
(shad's polygon offset), and negative where something nearer the light hides the pixel. So:

- r = 2 R / W, in 24.8 depth units (the 8 fraction bits a GUESS), a fourth plane evaluated as S and
  T are (stepped, or per pixel in perspective);
- a texel passes when texel >= floor(r), compared in whole depth units (`GEQUAL`; the other way
  round the lit surfaces would fail; the whole units INFERRED 2026-12-05 from SGI's gold frame,
  below), and under IRIS GL's LEQUAL filters (0x2001 bit 0) when texel <= floor(r) ([LEQUAL and
  bicubic shadow maps](#lequal-and-bicubic-shadow-maps));
- with a filter, the 4 texels around (u, v), each 4095 if it passes and 0 if not, are mixed by the
  8-bit fractions in 12 bits as a colour texture's texels are ([The texel's
  precision](#the-texels-precision); INFERRED 2026-12-05, below; percentage-closer). With no filter
  the nearest texel alone is used, and a bicubic shadow map (0x7200 = 0x500) mixes 4 x 4 texels'
  passes ([LEQUAL and bicubic shadow maps](#lequal-and-bicubic-shadow-maps));
- texels outside the texture are clamped to the edge (shad asks for `TX_CLAMP`; GUESS: a shadow
  texture clamps whatever 0x1008-0x100A say, [Clamping](#clamping));
- the result is an intensity with alpha 4095, through the environment (shad: modulate, 0x4184 =
  0xA).

**Against the hardware** (2026-12-05). SGI's gold frame of shad, `fbshad.ven1` among the RE
diagnostics' screens ([re-tests.md](re-tests.md#sgis-gold-frames)), was drawn by a RealityEngine.
shad's three lights are a red, a green and a blue pass, added together (the second and third
blended ONE, ONE), so each component of a pixel is one light's shade times its shadow texel, and the
frame's 8-bit components give the hardware's shadow texel at every lit pixel to within 16 / shade.
- **r in whole units.** With r kept to 24.8 the knot's faces that shadow themselves, where the texel
  and r are within a unit, came out shadowed where SGI's are lit: 40 pixels past 4/255 (up to 14),
  ours darker in 35 of the 40. At (723, 403), the blue light's four texels were 60,847, 60,752,
  60,893 and 60,821 against r = 60,752.555: the 24.8 compare fails the second and gives 141/255,
  and SGI's frame has the light's whole shade there. Compared with floor(r), 6 pixels are past
  4/255 (r - 1/2 left 22, and texel > r changes nothing, since texel x 256 never equals r here).
- **The mix in 12 bits.** Mixed in bytes and widened, the penumbras were 1 to 3/255 off (513 pixels
  past 1/255); in 12 bits, as a colour texture's, 328 (rounded or truncated alike; bytes rounded
  356).
- Together: shad 99.691% -> 99.747% equal to SGI's in venice JIT and the model, max 20 -> 14, pixels
  past 1/255 598 -> 328, past 4 40 -> 6, past 16 1 -> 0; venice HLE (the same `tex.glsl`) 98.830% ->
  98.883%, past 16 12 -> 11.
- **OPEN:** what is left is the penumbras' fractions. Where exactly two of the four texels pass, the
  light's value fixes the hardware's fraction: on the base (2,050 such samples), SGI's is on average
  0.7/256 of a texel below ours, at every fraction and with no relation to the distance from the
  triangle's first pixel or to the coordinate. Subtracting half a 1/256 step would take the 328 to
  271, and fractions truncated to 7 bits to 285: neither is a rule found in the hardware, so neither
  is modelled.

0x7200 = 0x400 is format 6 here, its texels decoded as raw 16-bit values. N may be 512 for a bound
texture; a texture guessed from a download's size (0x1005 clear) is still at most 256. CHECKED
offline: on shad's third frame (the corpus's `shadow62`) `gfxview` equals the model, every pixel and
plane; and live (default threads and `-2`, under the validation layer) shad's window equals that
frame, 0 pixels apart. The knot shadows the base and itself. The base shows patches tinted by shad's
three coloured lights where some of them are hidden. Compared with the hardware: SGI's gold frame of
shad, above.

#### LEQUAL and bicubic shadow maps

2026-12-07, in both models and venice HLE. shad asks for `TX_BILINEAR_GEQUAL`; IRIS GL's
`texdef2d` takes `TX_BILINEAR_LEQUAL` (0x2C0), `TX_BICUBIC_GEQUAL` (0x290) and `TX_BICUBIC_LEQUAL`
(0x2A0) for a `TX_I_16` texture too. No recorded session and no gold frame has one: probe sm1 is
the evidence.

- **The bind** (IRIX 5.3's libgl, `sub_F1AAA30` and the bind's packer at 0x0F1AB900, CONFIRMED
  from their code): u.lo 6D word 27 is 1 under either LEQUAL filter, else 0; word 1 is 0x400, or
  0x500 for a bicubic texture (0x100 | the type, the texture in two halves with the 64-word table:
  [Bicubic textures](#bicubic-textures)). The GEs write word 27 to 0x2001 and word 1 to 0x7200 as
  they are (CONFIRMED by injection: through the reference model's GEs in shad62's state, and
  through venice JIT's in sm1's binds, `rerast --pt`).
- **Word 0** (CONFIRMED from libgl's code): 1, | 4 for a 3D or a `TX_I_16` texture, | 0x10 and
  0x20 when s and t wrap `TX_CLAMP` or `TX_SELECT` (0x302, 0x303), | 0x40 when r does or the
  texture is `TX_I_16`, | 0x80 and 0x100 when s and t wrap `TX_SELECT`; shad's is 0x75. Bit 2 has
  the GEs send the R plane: without it R = 0 (INFERRED by injection: texgen R in four forms, R = 0
  until word 0 had bit 2).
- **r**: with texgen R (`texgen(TX_R, TG_LINEAR)`, u.hi 6A {2, 3, plane}, and `TG_ON`, u.hi 69
  {2, 1}) 2 R / W is r in 16-bit depth units, as shad's (CHECKED: a plane of 65536 over 48 rows
  gave 1365.3 a row).
- **LEQUAL** (0x2001 bit 0): a texel passes when texel <= floor(r) (GUESS: `GEQUAL`'s test turned
  round; a texel equal to floor(r) passes either way).
- **Bicubic** (0x7200 = 0x500): the 4 x 4 texels about (u, v) - 1/2 texel, clamped to the edge,
  each 4095 if it passes and 0 if not, filtered with [Bicubic textures](#bicubic-textures)'
  arithmetic and table in one channel: an intensity with alpha 4095 (GUESS: percentage-closer,
  as the bilinear mix).
- **The models**: `raster.c` `tex_shadow` (`shadow_pass`, the Tex's `sle`, the bicubic branch);
  raster.asm keeps 0x2001 (`p2001`) and gives a shadow Tri's filter word [16] bit 15 for LEQUAL
  and bits 4:3 = 3 for bicubic, its table the batch's `DRAW_TEXF` record; tex.glsl `tex_shadow`
  reads both. venice HLE keeps word 27 (`gls.t2001`, also the texture register 0x27 of u.hi 9D)
  and puts it in the texture block's [20] bit 11, which `raster_gl_tex` moves into [18] bit 15
  for gl.frag.
- **Checked** (offline, 2026-12-07): probe sm1, IRIS GL in igl's texmag cell (gt6 172:80): a 16 x
  16 depth map (texel 0x1000 x + 0x100 y + 0x80) under GEQUAL and LEQUAL, nearest, bilinear and
  bicubic, magnified, clamped, in perspective, and r below 0 and past 65535.
  - `raster.c` is equal to venice JIT in every pixel and plane, the validation layer's log empty.
    Each LEQUAL cell is its GEQUAL twin's complement but for the filters' rounding (1 / 4095
    bilinear, at most 4 bicubic).
  - venice HLE is within 16 / 4095 of venice JIT but on 267 of 53,243 pixels (at most 70 /
    4095). Each of the 377 pixels that differ is the model's filter at venice JIT's r, with u and
    v at most a step from venice JIT's (a bilinear fraction or a bicubic phase; two phases in the
    perspective bicubic cell; CHECKED, every pixel): ties of venice HLE's float coordinates, as
    [Bicubic textures](#bicubic-textures)' are.
  - Approved 2026-12-08 by Ty.
- **Not known:** the hardware's LEQUAL tie, its bicubic filter on the passes, and whether libgl
  ever sends a shadow map with a nearest filter (sm1's nearest cells, 0x300B = 0x60, test the
  models' path).

#### 3D textures

2026-12-04, from ogl's tex3d (gt3: GL_EXT_texture3D on the Crimson, IRIX 6.2) and libGLcore's code
(`libGLcore.dis`: [re/hle-opengl.md](re/hle-opengl.md#how-this-was-found)); `raster.c`
`tex_level3`, `tex3_near` and `tex3_linear`, `texdec.comp` `tex3`, `tex.glsl` `tex_sample3`.

- **The bind** (u.lo 6D; libGLcore's `__venDefRegTexImage`, CONFIRMED from its code): 0x7200 is
  0x200 | the type a 2D texture of the format has ([Texturing on](#texturing-on)); 0x1003 is 0x33
  (`DST_TEXEL` kinds 1-5), 0x23 (6, 7) or 0x22 (8, 9); 0x1005 has log2 D in bits 11:8 (0 in every
  2D bind seen). tex3d's 8 x 8 x 8 GL_RGBA texture: 0x7200 = 0x209, 0x1005 = 0x333, 0x300B = 0x65,
  0x1008-0x100A 0 (s, t and r wrap), 0x1011 on 0 (no chain).
- **The download**: one u.hi 5F of H D rows, slice after slice (word 9's 0x20000, word 8 D:
  [re/hle-opengl.md](re/hle-opengl.md#glteximage2d-from-patch-0918-uhi-5f)), each chunk with its
  own 0x05 ([Download](#download)). ge.u puts the texels in an order of their own (CONFIRMED by
  injection: where ge.u put every texel of 16 `RGBA_8` sizes, W 2-128 and D 1-64, and of 27 16-bit
  ones): vertical strips of s = min(16, W) columns, as the 2D chunks, but k slices take turns in
  each row pair, k = min(4, D) for `RGBA_8` (2 s words a slice's row pair, word c as a 2D chunk's:
  bit 0 the row, bit 1 A B or G R, the column pair above) and min(8, D) for 16 bits (s words, as a
  2D 16-bit chunk's), so a row pair's block is 8 s words. A strip runs down all the row pairs of its
  k slices, then the strips go across, then the next k slices. Texel (x, y, z)'s word from the
  level's first (`RGBA_8`: its A B word, G R two words on; the even column the high half):

  ```
  RGBA_8  (z/k) W H k + (x/s) (H/2) 2 k s + (y/2) 2 k s + (z%k) 2 s + 4 ((x%s)/2) + (y&1)
  16-bit  (z/k) W H k/2 + (x/s) (H/2) k s + (y/2) k s + (z%k) s + ((x%s) & ~1) + (y&1)
  ```

  In all, n slices ([Texturing on](#texturing-on)): (z/k) W H k n/2 + (x/s) (H/2) n k s + (y/2) n k
  s + (z%k) n s + 2 n ((x%s)/2) + 2 slice + (y&1); `IA_12` as `RGBA_8`, and `RGB_12` and `RGBA_12` s
  = min(8, W), k = min(4, D), a row pair's block 128 words still (CONFIRMED 2026-12-05 by injection:
  16 x 4 x 4, 32 x 2 x 8, 8 x 8 x 2, 4 x 4 x 16 and 64 x 2 x 4 of each kind).

  Decoded, level 0 is W x H x D texels, slice after slice.
- **r**: the GEs send R in 0x31-0x34 as for a shadow texture ([Shadow textures](#shadow-textures)),
  scaled as S and T: R / W / 4 is r D, r in level-0 texels (INFERRED from tex3d's planes: the bind
  has no scale for r, and its quads' r of 0 to 1 spans D texels). venice HLE scales r by D
  (`tc_words`).
- **r's wrap** (CONFIRMED from libGLcore's `__venTexParameter`): under GL_CLAMP the bind's word 0
  has bit 6 (0x40; bits 4 and 5 are s and t's) and 0x100A = 0x80000 - D; under GL_REPEAT neither.
  glTexParameter's u.lo D7 {4, word 0, 0x100A} changes it. 0x100A set clamps r to the edge as 0x1008
  and 0x1009 clamp s and t ([Clamping](#clamping); GUESS for r: tex3d wraps).
- **Sampling** (GUESS: GL's rule, in the 2D filter's byte arithmetic): level 0 alone; the nearest
  texel, or linear: the bilinear texels of the two slices around r - 1/2, mixed by r's 8-bit
  fraction. lambda chooses the filter as a 2D texture's does (0x300B bit 2 magnifying, bits 1:0
  minifying, linear for any but 0), rho taking dr/dx and dr/dy too when D > 1 (GL's; a texture of
  depth 1 samples as a 2D one).
- **Checked** offline (2026-12-04): tex3d's cell in the model within 2 / 255 of GL_LINEAR and
  GL_REPEAT sampling of ogl.c's texture at each pixel's centre (a script); the JIT's raster equal to
  the model; venice HLE equal to venice JIT on gt3's tex3d cut (`check.py --delta`,
  [re-tests.md](re-tests.md)); probe t3d ([re-tests.md](re-tests.md#injected-probes)): a 32 x 8 x 2
  `RGBA_8` texture magnified under NEAREST, minified under LINEAR with r wrapping and magnified
  under LINEAR with r clamped, and a 16 x 4 x 8 `I_12A_4` one in perspective. Not run live.
- **Not known** (GUESSES as modelled): a side of 1 (stored as 2, as a 2D level's: not injected);
  3D mipmaps (none seen: level 0 alone); the 16-bit types (decoded as the 2D formats: only `RGBA_8`
  is bound in a trace; `I_12A_4` injected, and `RGBA_12` in probe tk2); 0x200 alone, `I_16`'s
  (drawn untextured).

## The readback path

Real hardware: unknown (Ty: "readback path unknown"). The model (README, "the copy path";
[raster.asm:2935](../gfx/raster.asm#L2935), `raster_word`'s `.read`):

1. X's `venCopyRect` sends u.hi 89 + u.hi ff; on `GE_FEED_CP_FROM_GEF` (0x58) the GE reads the
   source: 0x4194 with bit 3 and 0x4196 = 1, the rectangle in whole 10-pixel leaps from 0x4190 /
   0x4192 bits 12:0, then feeds the CP u.hi 83 through MPG-side 0x11 / 0x12, `G_FEED_CP` /
   `G_FEED_CP_END` (SGI's `ge_g.h`; [gfx/pipe.asm](../gfx/pipe.asm)).
2. `raster_word` appends a `DRAW_SNAP` entry (the frame buffer rectangle into the copy buffer `cb`,
   as it is at that point in the list) and calls `g_raster_readback(x0, x1, y0, y1, kind, seq)` →
   `pipe_readback` → `cp_readback`, which queues the rectangle with the read's kind
   (`raster_read_kind`: the colour, the depth or the stencil) and its place in the draw list
   (`g_draw_seq`), 16 deep, dropped when full ([gfx/cp.asm:2807](../gfx/cp.asm#L2807)).
3. The CP's stream with bit 9 emits one 64-bit entry per pixel, row by row: for a colour read `x <<
   4 | y << 20 : 0xFFF << 4 | 0xFFE << 20` (a reference; the hardware's readback format isn't
   known), for a depth or stencil read the pixel's value where ge.u's stage takes it ([Depth and
   stencil reads](#depth-and-stencil-reads)). A row's end goes to PBEND ([re-cp.md](re-cp.md)).
4. The GEs write the destination rows as `XY_Image` + Load Data; the conversion `C12p4RGBA` (code
   0x01) turns each reference into fields x, y, x, 0xFFE, and `image_pixel` puts them in
   `DRAW_IMAGE` records of references.
5. `raster.comp` copies from `cb`, so a copy's whole source is read before any of its destination
   is written (overlapping copies come out right). Copies stay on the GPU.

raster.c does the same with a dictionary snapshot. With 8 GEs the X server's root weave (a 4 x 4
tile and 17 doubling copies) is drawn pixel-exact (README).

**Read directions** (INFERRED, from moving windows, 2026-11-01 and 2026-11-05):
- **0x4194 = 0xD comes with y0 > y1** (rows 991 down to 8 of a 990 x 984 window): the rows are
  read downwards, y0 first, the order an overlapping copy downwards needs. With it, `ep` runs and X
  stays up (without it X goes down).
- **0x4194 = 0xE comes with x0 > x1**: each row is read leftwards. x0 is the leap's right end (raw
  0x7b9 = 1239) and the row's first pixel is that leap's left end + [0x24], the same x mod 10 as
  for a rightward read: source right edges 1239, 1279 and 1254 came with 9, 9 and 4
  ([re-cp.md](re-cp.md#streams)). The destination's `XY_Image` goes leftwards too, x0 > x1 (1279
  down to 324: 955 pixels, down to x1 + 1), the order a move over itself needs. 0xF is both.
- Bit 0 = rows downwards, bit 1 = columns leftwards: the corners agree in all but two of 11,995
  reads in 18 recorded traces. The two are of copies 2,560 columns wide in gt5, whose far end is
  past column 2559 and comes out 5,120 less (x is signed: [Coordinates](#coordinates)), so the
  models take the columns' direction from bit 1 (from the corners before), and
  the rows' from the corners.
- **y is signed** (INFERRED, 2026-12-01): the GEs write a read's y0 / y1 (0x4191 / 0x4193) as 25-bit
  fields (conversion 0x15; bits 31:25 keep what the GEF register held), and a window's rows below
  the screen are negative. newtoy's 1281 x 1025 window starts a row below the screen, so its reads
  start at -1, 0x1FFFFFF: IRIS GL's row reads at -1, 0, ... 1023, and the kernel's DMA read of
  window rows 0-405 as -1 to 404 with 0x4194 = 0xC, not downwards. Every read in newtoy's trace nt2
  has bits 24:12 all 0 or all 1 (16,790 y's positive, 24 negative), and taken signed the corners
  agree with 0x4194's bits on all of them (8,403 0xC, 4 0xD). The model sign-extends both fields
  (raster.asm `.read`, raster.c `fill`, repipe's pipe.c, `getest -r`'s `word_r`), the CP's queue
  compares them signed (cp.asm `rb_nextrow`, cp.c), `snap_note` drops the rows below the screen, and
  `gfxview -S` prints y signed as `rerast --snaps` does. Taken unsigned (bits 11:0), -1 to 404 is a
  read downwards from 4095 that never runs out, and every later read in the session comes back
  black.
- **Checked live** (2026-12-01, runs nt2f and nt3f: nt2.txt and nt3.txt again on the fix, venice
  JIT, `-2 -g`, the 4D/480, under the validation layer with BREAK and sync, no errors): newtoy ran
  all ten tests and exited 0, and the second newtoy process got its image too. Each RGB test's saved
  image equals the frame buffer at its read on every pixel of the screen (1280 x 1024, the frame
  buffer drawn offline from the run's own trace up to that read: nine of nt2f's ten, both of
  nt3f's); ci_mess_xor, a colour-index read that newtoy turns into colours itself, wasn't compared.
  Against SGI's images the tests are now 49-98% exact (round_pnts the least, afun_tex_cyl the most):
  what is left is the drawing, not the read.
- **Row 1024 reads row 0 on the hardware** (CONFIRMED by SGI's images; corrected 2026-12-02).
  newtoy's gold images (`/usr/diags/RE/gold/CRC_1`, 1281 x 1025) are read from its window's
  origin, and on SGI's machine that window sat at screen y 0. The evidence: with the images' rows
  taken as screen rows 0-1024, the panel (x ≥ 1023) equals ours on every pixel in all ten
  (venice HLE's, nt11). So the images' top row is row 1024, and in all ten it equals the bottom
  row, row 0: the hardware wraps a read's y (mod 1024, presumably).
  - Our sessions' 4Dwm puts newtoy's window a row lower, at y -1, so its first saved row is row
    -1. By the same wrap that is row 1023 (INFERRED).

  - The model gives no pixels off the screen (0).
  - Column 1280 isn't simply column 0 (it is in 7 of the 10, not in loop_fat_pnts, pat_grid or
    round_pnts).
  - venice HLE wraps rows below the screen and rows above it
    (gfx/hlex.asm hx_read: y mod 1024, a read reaching off the screen fetching the whole height; on
    a screen of more rows mod 2048, a GUESS).
    Checked with `GETEST_FAKEFB` and hlereads.py: newtoy's first SaveImage row answers row 1023,
    and a read of row 1024 spliced into nt11 answers row 0. The model and the JIT's raster still
    don't wrap.
- The snapshot (`DRAW_SNAP`) takes the rectangle with its corners ordered either way.
- **A reference carries no value** (2026-12-05): it names the source pixel, so nothing the GEs
  compute from a copy's values can be carried out on it. IRIX 6.2's libGLcore sends a colour-index
  window's copy as u.hi 89 whatever INDEX_SHIFT, INDEX_OFFSET and MAP_COLOR are (CONFIRMED from its
  code: glPixelTransfer's index cases send u.hi 7C alone, and `__glvenim_CopyPixels` tests none of
  them), so the GEs apply the transfer to what the CP reads back. Under INDEX_OFFSET 16 or
  INDEX_SHIFT 1 (two copies a row up in GLperf misc 41's window, by injection) venice JIT writes
  index 0 for every pixel, where GL offsets or shifts each index; an RGB copy through the colour
  maps (u.hi 88, GLperf's pix 77) maps the references' words, not the colours
  ([re-tests.md](re-tests.md#glperf-in-both-modes-gt6)). OPEN, Ty's call: the CP would have to read
  the pixels' values, which venice JIT's frame buffer keeps on the GPU. venice HLE copies such
  indexes untransformed ([re/hle-opengl.md](re/hle-opengl.md#uhi-89-glcopypixels)). A copy onto
  itself is apart: the GEs leave its pixels as they were ([Copies onto
  themselves](#copies-onto-themselves)).
- **Depth and stencil reads** give the GEs the pixels' values, not references
  ([below](#depth-and-stencil-reads)).

### Depth and stencil reads

Venice JIT's CP gives the GEs a depth or stencil read's values, where a colour
read's entries stay references: ge.u's stages for those reads work on the values themselves (the
depth made GL's float, the stencil cut to glStencilMask's bits: [re-gef.md](re-gef.md)), which no
reference can carry.

- **Which reads** (gfx/raster.asm `raster_read_kind`, repipe's util.c `rdkind`): a read's program
  names a bank, by the inverse of its first word's bits 3:0 (0x8040, in a multisample layout 0x807C:
  [The banks](#multisampling); raster.c `rd_prog`), and the bank is three pixel words, counted from
  0x8005's word field (bits 17:12). The depth is the bank that begins at the depth's first word
  (bits 5:0). The stencil is bank 1 when the word field itself is that word. Any other read is the
  colour, or raw (0x8005 bits 11:0 clear: X's ReadDisplay). CONFIRMED 2027-01-01 by injection into
  5.3's, 6.2's and 6.5.22's ge.u (probes rt1-rt3 and rz1), and by every read in the recorded traces:

  | 0x8005 | The window, and who reads | The depth |
  |---|---|---|
  | 0x4287 | one colour buffer: IRIS GL's `loadbanks` with read source -1 (`readsource(SRC_ZBUFFER)`) | bank 1, ...EE |
  | 0x434A | two: the same, and shad's depth copies into texture memory | bank 2, ...ED |
  | 0x440D | one and a 24-bit accumulation buffer, or two and a 12-bit one: the same | bank 3, ...EC |
  | 0x428A | two: OpenGL on IRIX 5.3 | bank 2, ...ED |
  | 0x71C7, 0xA28A, 0xD34D | OpenGL from 6.2 on, which moves the word field to the depth (ge.u's `sub_FFEAE640`) | bank 0, ...EF; the stencil's (`sub_FFEAE7E8` and `sub_FFEB12C8`; 5.3's too) bank 1, ...EE |

  In gt5's and gt6's OpenGL reads 0x8000's format (bits 23:21) is 7 for a depth read, the windows'
  own, and 0 for a stencil read.
- **The entries**: the depth D as D[31:20] << 52 | D[19:8] << 36 | D[7:0] << 24, the bits ge.u takes
  it from (CONFIRMED from 6.2's ge.u, the master's, `build/ip17/shad/ge_master.lst`: OpenGL's depth
  stage, `sub_FFEB6C68`, makes D = (hi & 0xFFF00000) | (hi & 0xFFF0) << 4 | lo >> 24, and IRIS GL's
  read stage at 0xFFE60AD0 packs the same bits); the stencil S as S << 40 (CONFIRMED by injection:
  the stencil read's stage takes bits 47:40, field 2's top 8 bits); the entry's other bits 0 (GUESS:
  the GEs pass none of them on).
- **ge.u's float** (CONFIRMED from `sub_FFEB6C68`, and bit for bit by venice JIT running it, below):
  f = b + s D in single precision, each step rounded to nearest, D signed, s and b the context's
  words 0x14F0 and 0x14F4, 0x2F804028 and 0x3F004018 (1 / (D1 - D0) and -D0 / (D1 - D0)), so
  glDepthRange's 0, D0 = 0x80001000, gives 0.0 and its 1, D1 = 0x7F800000, 1.0; nothing is clamped
  (0x7FFFFFFF gives 1.00195694). venice HLE makes the same float (gfx/hlex.asm `RDK_DEPTHF`; (D -
  D0) / (D1 - D0) in doubles would be an ulp above on a few words in 100).
- **Where the values come from**: `rb_take` (gfx/cp.asm) asks `raster_read_entry` (gfx/raster.asm)
  for each pixel of the stream, which reads the read's whole rectangle, clipped to the screen, from
  the depth band (`vk_read_fb` source 3: the depth's bits 15:0 in R and 31:16 in G, the stencil in
  B) at its first pixel and keeps it while `vk_read_fb`'s buffer holds it. While nothing has been
  drawn since the read (`g_draw_seq` as queued) the band is the frame buffer as the read found it;
  else the read's Snap, kind 6 (`snap_note`), has kept the band's pixels in the copy buffer at the
  read's place in the list (`raster.comp`), and those are read. A texture copy's stream
  (`h_rbword`, `h_tcopy`) keeps references: the raster stage takes the depth itself there
  ([Frame buffer to texture memory](#frame-buffer-to-texture-memory)). The packer (sys/mpg.asm
  `pk_ref`) passes a depth or stencil read's words as they are.
- **The reference model** (repipe) has no frame buffer at its CP: such a read's entries are 0 there
  (cp.c `rbentry`), as in getest without `GETEST_FAKEFB`, and `rerast --snaps` sums 0 for it, as
  `gfxview -S` does.
- **Checked** offline (2026-12-08): vl5's trace to byte 80,171,256 (ogl's and igl's runs) through
  `getest -r` with `GETEST_FAKEFB` and `GETEST_MPGF`, venice JIT's GEs: each of ogl's three depth
  reads' 5,124 floats is ge.u's float of the made-up depth, bit for bit; the stencil read gives the
  made-up stencil, 0x30; igl's Z read (`readsource(SRC_ZBUFFER)`, 32 bits) the made-up depth itself;
  `getest -t` gives the same as `-r`. venice HLE's answers to the three depth reads equal venice
  JIT's in every word. regress.py's "gt3 JIT reads" checks ogl's depth and stencil reads so on gt3's
  trace ([re-tests.md](re-tests.md)).
- **Live** (run vl9, 2026-12-08, on Ty's word, "Run vl9 live": vl8's script,
  `build/vof/live/vl9.txt`, on this build; the Crimson, IRIX 6.2 copy-on-write with the RE tests'
  run disk, `-2 -N --jit --vof 640x480_60`, the validation layer with BREAK and sync, trace
  recorded): ogl's drawstencil read back 0 1 2 3 0 1 2 3 (vl5, venice JIT before: all 0), venice
  HLE's answer in vl8; poffset's four depths 0.496337891 to 0.472900391, vl8's to the last digit
  (vl5: 0.5005 each); igl's zread the depths drawn (vl5: 0), their top 16 bits venice HLE's in vl8
  and the low 16 the two pipes' own depths; copydepth's depth image the triangle's depths, so its
  cell shows the copied quarter's sliver nearer than the quad, the same 272 pixels as vl8's (vl5:
  none). The sliver is 0.5 grey (191 of 255 on the screen) where venice HLE drew GL's raster colour,
  0.3 (155): ge.u's own colour for a depth image, not the read, which venice HLE draws too, live in
  vl10 ([re/hle-opengl.md](re/hle-opengl.md#depth-images-colour)). readformats' depth_ui (a float
  depth read) differs from vl8's while the read gives both pipes the same 4,096 words offline (vl9's
  trace on `GETEST_FAKEFB`'s pixels): the depths drawn differ, not the read. Against vl5's live shot
  4 copydepth's cell changed (272 pixels) and, outside ogl's window, the Icon Catalog scrollbar's
  keyboard focus highlight (413 pixels, drawn by X, as between vl4's and vl5's shots); ogl's results
  lines but copydepth's, poffset's, drawstencil's and readformats' are vl5's, igl's but zread's. The
  run's host reads took 111 GPU round trips and 55 ms of waiting in all (vl5: 106 and 25 ms; `vk:`
  at exit). vl9's trace cut at its nine shots through venice JIT gives every live shot in every
  pixel but shot 1's pointer and text cursor at the login (188 pixels, as vl5's). Validation log
  empty, a clean shutdown, 254 s.
- **OPEN**: a multisample layout's depth and stencil reads take the depth band (the pixel's planes,
  not its samples); a colour read through the GEs' float path (u.hi 86) still converts references
  ([What a host read gets](#what-a-host-read-gets)); what the hardware's CP sends for any read.

### What a host read gets

A host read's packer turns each reference into four 12-bit fields (`raster_snap_pixel`;
raster.c `snap_fields`, where the rule is written out in full):

- **A colour read:** R, G, B and the alpha planes ([Destination alpha](#destination-alpha)), a
  colour index as R. GL's `lrectread` (0x8005 = 0x434A, whose bits 17:12 = 4 name the first colour
  word) is one, and so is X's GetImage (0x8005 = 0x4000), which asks ge.u for format 0, bytes (u.hi
  7C 0xD = 0, 0xE = 2) and treats the words as ABGR, or, at 8 bits (the packer's `MPG_PACKER_COMP0`
  / `COMP1` = 1, 0 and `MPG_PACKER_TRUNCPAD` 0: SGI's `ge_mpg.h`), takes field 0's low 8 bits as the
  index. X's save-unders are these reads, written back with u.hi 8B when a menu goes away.
- **A colour read of one component** (OpenGL's GL_RED, GL_GREEN, GL_BLUE and GL_ALPHA): the read
  program has a second word, ~(0xC0000000 | (0x20 | n) << 16 | the bank), n 3 for red, 2 for green, 1
  for blue and 0 for alpha (CONFIRMED 2026-12-22 from 6.5.22's ge.u, 0xFFE94960; other releases not
  read), which puts the channel in red's place (INFERRED: the packer takes red's field for each).
  Neither the models nor venice JIT's CP carry it out, so green and blue read alone give red (OPEN;
  venice HLE takes the channel by the format:
  [re/hle-opengl.md](re/hle-opengl.md#glreadpixels-uhi-87-86-ff)).
- **A raw read** (0x8005 = w << 12, bits 11:0 clear, and written since 0x8004 and 0x4183: the X
  server's ReadDisplay, w = 0, 2, 4, 6, 8, whose u.lo C7 = 6, w writes it just before the
  rectangle): pixel words from word w on. **The order of the writes is the model's rule, not the
  hardware's** (INFERRED 2026-11-06): at w = 4 the raster's registers are the same for ReadDisplay
  and GetImage (only the rectangle, the stipple and a stale 0x8048-B differ) and the GE adds no
  stage to either, yet one wants layout words and the other ABGR. What really separates them is
  open. Words 0 and 2 are the plane words 0-1 and 2-3, the first above the second; the models
  exchange the bytes of each word for it, as they hold them the other way round (word 0 the display
  ID in bits 31:27, the overlay display ID 26:24, the popup planes 23:22, X's opaque-normal bits
  21:18, the overlay's flags 17:16, the clip ID 15:10; word 2 the overlay's and underlay's clip IDs
  31:28 and 27:25, the underlay enable 24, the underlay 23:16, the overlay's banks 1 and 0 in 15:8
  and 7:0: [Overlay, underlay and popup planes](#overlay-underlay-and-popup-planes)). The model
  keeps no colour words in this layout, so words 4-8 are made up (GUESS / INFERRED, 2026-11-02) to
  give X's ReadDisplay compositor (re.so `sub_5F83EF18`, which venReadDisplay calls at 0x5F83FB68 in
  build/re/hle/x/re.so) the displayed colour: the colour in the layout of the display ID's IMP entry
  (colour index, 8BIT, GAMMA or neither), buffer A's words colour buffer 0's and buffer B's colour
  buffer 1's. The fields are the bytes of those words, as the packer keeps each field's bits 11:4
  (ge.u's `MPG_PACKER_TRUNCPAD` 2).
- **Where a raw read's words come from** (2026-12-07): venice JIT's host reads (`raster_snap_pixel`)
  and venice HLE's (`gfx/hlex.asm` `hx_read`) make them with one routine, `raw_word`, from the
  pixel's four bands, which `vk_read_fb`'s `RD_SRC_RAW` reads back one rectangle after another
  (colour buffers 0 and 1, the depth, for the clip ID, and the plane words), the read's columns and
  the 64 rows either side, so that one read-back serves a row's five reads and the rows near it
  while nothing is drawn. Once something has been drawn since the read's Snap, venice JIT takes the
  Snap's own pixels from the copy buffer instead: a Snap of kind 4 (words 0 and 2) keeps the plane
  words 0-3 there, one of kind 5 (the other words) both buffers' 12-bit R, 8-bit G and B and the
  window ID (`raster.comp`), which `raster_snap_pixel` sets out as the four bands' pixels for
  `raw_word`.

`gfxview -S` and `rerast --snaps` sum the four fields of every pixel of every read; they must be
equal ([re/demos.md](re/demos.md) issue 8). tools/re/regress.py's "rd1 reads" runs them on the
reads of tools/re/probes/rd1.txt, X's ReadDisplay spliced into wm1 over display IDs of the CIMODE,
GAMMA and 8BIT layouts and both buffers' colours (2026-12-07: the 32 reads and wm1's 17 equal,
under the validation layer; the copy buffer's path, forced once, gave the same sums).

### Copies onto themselves

A glCopyPixels whose raster position puts the copy on its own source, from the buffer glReadBuffer
names to the ones glDrawBuffer names, reads nothing back under IRIX 6.2's ge.u: the GEs send a plane
program of their own from 0x8040 and an op-0 rectangle over the copy's area, nothing else. Found
2026-12-05 in GLperf's misc 41 in gt6 (CopyPixelsTest in a colour-index window: its 10th copy, 64 x
48 at (192, 0), the raster position at (192.375, 0.375); the trace has no MPG-side records for it,
where each of the test's other copies has 480) and probe sc2. The decision and the programs'
builders CONFIRMED 2026-12-06 from 6.2's ge.u (IDA, the master's listing,
`build/ip17/shad/ge_master.lst`), the programs as the GEs send them seen in probes so2-so4.

**The decision** (`sub_FFEADAB0`, which u.hi 89's handler `sub_FFEADCF8` calls after the zoom's
geometry, `sub_FFEAC060`; ctx the context, [0x3860]):
- Only where ctx[0x6D60] is set (unknown; sc2's colour-index window and GLQuake's RGBA one have it).
  Then a read, the ordinary copy ([The readback path](#the-readback-path)), where ctx[0x5810] & 0x1F
  is set (unknown: so2's copy under glColorMask(0, 0, 0, 1) is read back), under a zoom
  (ctx16[0x5830], INFERRED), or where ctx16[0x22F6] is 0: `sub_FFE9E5A0` sets it only when [0x3170]
  & [0x3184] & [0x3198] & [0x31AC] = 0x3F800000 (GUESS: the four colour scales all 1.0; sc2's copies
  under INDEX_OFFSET and INDEX_SHIFT stay in place).
- The source rectangle is the raster position's, truncated: nothing is drawn when it lies wholly
  off the screen, or when ctx[0x13B8] is set (GUESS: an invalid raster position); the copy is in
  place only when the raster position equals the source's corner, both as floats.
- `sub_FFEAD778` then sends the rectangle (0x4191, 0x4193, 0x4190, 0x4192, then 0x4194 with op 0)
  whole: not cut to the scissor (probe so4), where ge.u cuts a glClear's rectangle itself.

**The program** (`sub_FFE97930`, by ge.u's blend mode [0x3388]: 2 blend, 3 logic op, else plain): a
part for each buffer written, a loop over [0x338C], each from s = [0x33D0] (the source), d =
[0x33C8] (the destination, the same in every part) and w, the buffer the part writes ([0x33B0],
[0x33AC], [0x33A8]); the colour mask ([0x3370]) adds a merge. The entries are inverted, A a word's
high half, B its low: B bit 4 reads a stored pixel, bits 3:0 its bank (0 or 1: the buffers of what
is drawn into), B & 0x7E = 0x20 writes buffer B & 1 by the function in bits 11:7 (0-15 a logic op, 3
COPY; 17 ADD, 19 SUBTRACT; 28 and 29 min and max; 31 the merge, whose function is the 0F0C pair's),
and B bit 15 marks the last pair. A long program runs on past 0x8043 into the window's draw program
at 0x8044, which the GEs load again before the next draw.

| Builder | Pairs |
|---|---|
| plain (`FFE970D8`) | 360C 001s, then 0000 81Aw, or under a colour mask 0F0C 019w 0000 8FAw |
| logic (`FFE971C8`) | 360C 001d 360C 019s, then 0000 (f << 7 \| 0x20 \| w), or 0F0C (f << 7 \| 0x10 \| w) 0000 8FAw: f the logic op, or 28 / 29 for glBlendEquationEXT's MIN / MAX |
| blend (`FFE972D8`) | [8000 001d] [4000 001s] F(sfactor) 001s [3224 0C9d 0D0C 0E1s] F(dfactor) 019d, then 0000 08Aw, or 0F0C 089w 0000 8FAw |

- **A factor pair**'s A is use << 12 | operand << 8 | 0x0C (a draw program's factors have 0x04, the
  fragment, where these have 0x0C, a stored pixel): use 0 zero, 2 the operand, 3 one minus it;
  operand 6 none, 2 / 3 the pixel's own alpha / colour (s's on the sfactor pair, d's on the
  dfactor's), 8 / 9 the source register's, 0xA / 0xB the destination register's, 0xC / 0xD the
  constant's (the jump tables at 0xFFEFB5EC and 0xFFEFB620, by IRIS GL's `BF_*` numbers). 8000 001d
  loads d's pixel into a register for a destination factor on the source (DC, MDC, DA, MDA), 4000
  001s s's for a source factor on the destination or for saturate, whose program adds the
  bracketed pairs and makes F(dfactor)'s B 0F9d; IRIS GL's `BF_MIN` / `BF_MAX` as sfactor make it
  360C 001s 360C 0C9d F(dfactor) 0E1d / 0E9d.
- **Only ADD**: the blend builder writes no other equation, so a copy in place under
  FUNC_SUBTRACT_EXT or FUNC_REVERSE_SUBTRACT_EXT adds (probe so3), where the window's draw program
  subtracts (89A0, its operands the other way round for the reverse).
- **FRONT_AND_BACK**: a part for each buffer, BACK's first in every program seen, each blending or
  logic-opping with d's pixel (FRONT's in so4), as in a draw into both ([The draws'
  buffers](#the-draws-buffers)). BACK onto FRONT_AND_BACK under (ONE, ONE) is 360C 0011 360C 0190
  0000 08A1, then 360C 0011 360C 0190 0000 88A0: BACK = BACK + FRONT, then FRONT = BACK + FRONT, the
  BACK just written (GUESS: each pair reads the frame buffer as it is then; were the reads made
  first, FRONT would be the old BACK + FRONT).
- **Seen** (so3, BACK onto FRONT): (ONE_MINUS_DST_ALPHA, DST_ALPHA) 8000 0010 3A0C 0011 220C 0190
  0000 88A0; (SRC_ALPHA_SATURATE, ONE) 4000 0011 220C 0011 3224 0C90 0D0C 0E11 360C 0F90 0000 88A0;
  SUBTRACT (ONE, ONE) 360C 0011 360C 0190 0000 88A0; MIN_EXT 360C 0010 360C 0191 0000 8E20, AND the
  same but 80A0, INVERT 8520; (SRC_ALPHA, ONE_MINUS_SRC_ALPHA) under glColorMask(1, 1, 0, 1) 4000
  0011 220C 0011 380C 0190 0F0C 0890 0000 8FA0.
- **IRIX 5.3's ge.u** builds the plain form in `sub_FFE9CA98`, to which no direct call is in the
  listing; bt2's copies between buffers are read back (raster op 0xC, onto itself 0xF: probe so1).
- **Out of a pixel buffer, or into one:** a window that lies where the pixel buffer does, at the
  screen's lower left corner, a full-screen one for example, gets its copies in place too (IRIX
  6.5.22, CONFIRMED by injection 2027-01-01, probe pb1). Both drawables' words are the same pixel's:
  the reading pairs' bits 3:0 are the source's bank as a read's are ([Pixel
  buffers](#pixel-buffers)). Buffer 0x29's first colour buffer into a window's back one is 360C 0018
  0000 81A1 under 0x8005 = 0x4B53, whose bits 11:6 are 0x2D, the word. The colour buffer a pair
  reads is the picture's that `rd_place` finds.
- **No transfer**: sc2's copies under INDEX_OFFSET 16 and INDEX_SHIFT 1 send the same words as the
  identity's, so the GEs leave the indexes as they were, where GL adds 16 or doubles each.

**The models** (raster.c `inplace`, `ip_parts`; raster.asm `inplace`, `ip_part`): an op-0 rectangle
whose program's first pair reads a stored pixel with nothing to combine it with (the [op-0
rule](#rectangle-fill-and-block-clear-0x4194)) is drawn part by part, each an image of buffer s's
pixels into w at the same place through the image engines' part of the fragment stage ([Images'
fragment operations](#images-fragment-operations): the stencil test, then the part's own blending,
logic op and merge), raster.asm's an Image record of kind 4 (`IMAGE_SELF`: [21] s, its buf w, with
bit 2 where d isn't w: gfx.inc) a part, which raster.comp draws from the pixel it holds. Where s is
in another picture, a pixel buffer's or from one the window's, a Snap of it goes before, and [21] is
2, the copy buffer's pixel at the same place. s and d are the buffers of the part's operand pairs: a
blend's sfactor pair reads s and its dfactor pair d, a logic op's first pair d and its second s, a
plain copy's one pair s; blending and the logic op take d's pixel where it isn't w (INFERRED from
the programs), the merge w's; and the parts go over the rectangle in turn (the GUESS above). The
rectangle as the GEs send it, not cut to the scissor (the op-0 rule, GUESS for the raster stage:
[Open questions](#open-questions-and-codecomment-disagreements)), y signed as a read's, cut to the
screen; nothing in a plane draw's state (not seen).

**venice HLE** copies these as it copies the rest
([re/hle-opengl.md](re/hle-opengl.md#uhi-89-glcopypixels)), which comes to the program's pixels but
under SUBTRACT or REVERSE_SUBTRACT, in FRONT when BACK goes onto FRONT_AND_BACK under blending or a
logic op (the BACK just written), and through the scissor
([re-hle.md](re-hle.md#known-differences-from-the-jit)).

**Checked** (offline, 2026-12-06): probes so2-so4 in GLQuake's state and sc2 in misc 41's; venice
JIT's pixels equal ge.u's program worked out by hand from the probes' grounds (so4's FRONT_AND_BACK
parts and its scissor among them), raster.c's equal venice JIT's on all four (0 pixels apart over
the screen), and venice HLE's equal venice JIT's in every slot of so2 and so3 (so3's constant colour
within 1 / 4095) but so3's SUBTRACT and REVERSE_SUBTRACT (384 pixels, the program's ADD), and in so4
but where the program departs from it (1,024 pixels in FRONT: 832 of the copies from BACK onto both,
192 at the scissor); so1's (IRIX 5.3's read) equal in every pixel
([re-tests.md](re-tests.md#injected-probes); approved 2026-12-07 by Ty).

## The draw list

`draw_t`: 28 u32s, drawn in order for every pixel. A record can take several consecutive
entries; the extra ones have type 0, and the passes skip them.

| Type | Fields |
|---|---|
| 1 `DRAW_FILL` | [x0, x1] x [y0, y1] inclusive, colour [5..7], a [17]; [8] != 0: the depth from [9] (bit 0 bits 31:8, bit 2 bits 7:0), bit 1 without the colour, bit 3 the stencil from [10] (value \| mask << 8), bit 4 the accumulation buffer from the colour |
| 2 `DRAW_TO` | [1] what the records after it draw into and read: a pixel buffer's number, or 0, the frame buffer ([Pixel buffers](#pixel-buffers)) |
| 5 `DRAW_SNAP` | [x0, x1] x [y0, y1] of the frame buffer into the copy buffer |
| 9 `DRAW_TRI` | A whole triangle in 3 entries (4 with the pattern): the box [1..4], flat colour, start pixel, flags, depth / stencil mode, blending, colour mask, alpha test; then the edge functions, the depth, colour, alpha and texture planes, the pattern rows. An accumulation buffer operation (flag 64) is 2 entries: the header and the edges |
| 10 `DRAW_EDGE` | An edge primitive (2 entries) or a glyph (3, with its 32 pattern rows): the box, colour, ys / x0 / n / directions, the line stipple's state; then E1, E2, E3, E3 + E4 and their slopes. `edgerun.comp` finds its rows (the first run with pixels, into its box), `raster.comp` the pixels |
| 11 `DRAW_IMAGE` | A run of an XY_Image span: x0, y, x1, n, the kind (values, colour indices, copy-buffer references, stencil indexes, or a copy onto itself: each pixel another buffer's, or the copy buffer's, at the same place, no data), the zoom rows; then the Load Data words, 13 to a data entry |
| 12 `DRAW_GL` | The venice HLE's GL records, drawn by the graphics pipeline, never in a compute batch (gfx.inc, [re-hle.md](re-hle.md)); the raster stage never makes them |

[gfx.inc](../gfx/gfx.inc) says what each word means; [gfx/layout.py](../gfx/layout.py)'s table gives
the words their names and numbers, one table for the assembly (layout.inc, which gfx.inc includes,
with `draw_t`), the shaders (layout.glsl) and the Python tools that read records (build.ps1 runs it
into build/gfx). Types 3, 4 and 6-8 are retired: their work is the GPU's
([re-renderer.md](re-renderer.md#how-a-list-is-drawn)). [19] of a record says which colour buffers
it writes ([The draws' buffers](#the-draws-buffers)).

A primitive's fragments also read up to four reference records: `DRAW_MSST` (a multisample
layout), `DRAW_TLUT` (the texture lookup table), `DRAW_TEXF` (sharpen's and detail's tables) and
`DRAW_FOGT` (the fog table and colour), made in that order before the primitive's own entries.
Each is made once a list and again only when what it carries changes (raster.asm `rec_keep`,
through `ms_ensure`, `tlut_ensure`, `texf_ensure` and `fog_ensure`): a write to its passthroughs
(`pt_tab`'s hooks) or a change of its key (`DRAW_MSST`'s MaskSel1-4 and layout, `DRAW_TEXF`'s
detail texture's place). The list is sent first when the four and the primitive wouldn't all fit,
so a primitive's references are in its own list. A record's word j goes at word 1 + j % 27 of its
entry j / 27; the primitive's record says how many entries back each one is.

A texture is decoded by `texdec.comp`, one dispatch a mipmap level, into its place in the bins buffer
(vk.asm `vk_tex`).

## Open questions and code/comment disagreements

- **venice HLE and IRIX 5.3's reverse subtract:** ge.u through 6.2 as shipped sends SRC_ALPHA and
  DST_ALPHA exchanged under reverse subtract, and doesn't blend (ONE, ZERO) under it
  ([Reverse subtract's operands](#reverse-subtracts-operands)). Both models draw those programs as
  they are; venice HLE draws the GL call. Whether venice HLE should draw 5.3's results is open.
- **An RGB draw in the plane state:** both models write the planes with the colour's red field as
  the index. What the hardware does with an RGB window's `OVERDRAW` colour is a GUESS.
- **CI index of edge / glyph / triangle colour:** `raster.asm` clamps the 13-bit integer part to
  4095 (`c12`) before taking its low 12 bits; `raster.c` takes bits 21:10 of the field unclamped
  (`(col >> 10) & 0xfff`). These differ only for values above 4095.
- **gfx.inc's comments on colour indexes** say an Image record's index is field 0's low 8 bits, an
  Edge record's colour "an 8-bit index", and a Tri's "R its low 8 bits"; `raster.comp` and `raster.c`
  take 12 bits.
- **Which draws are colour index** where 0x4184 bit 10 is clear: SGI's one-RM streams and real
  programs' suggest that 0x800E's mask tells, which the models' rule doesn't test ([Colour index
  mode](#colour-index-mode-guess)).
- **The op-0 rectangle ignores the scissor; op 4 is clipped only on the right** (and not at all for
  fills of the plane words alone). Consistent with raster.c; not known to be right. ge.u cuts a
  glClear's rectangle to the scissor itself and sends an in-place copy's whole (probe so4), and no
  raster register follows glScissor in GLQuake's stream, so such a copy draws through the scissor
  in both models (GUESS for the hardware).
- **What the plane-table entries mean** (kinds, the inverted low 7 bits), which buffer an op writes,
  and the meaning of 0x8000's other bits.
- **Stereo and auxiliary buffers** in a layout without samples: a draw into a window's third buffer
  or a later one writes nothing ([The draws' buffers](#the-draws-buffers)), and a colour clear of
  one (words 10 on) is taken for the accumulation buffer's, which is where a window of two has it.
  No recorded program does either: ogl's window in vl3 has two auxiliary buffers and never draws
  them, and none of these layouts is in stereo.
- **Texture state:** 0x1004, 0x1005, 0x1011-0x101D, 0x300B, the clamps 0x1008 / 0x1009 / 0x100A
  (r's, [3D textures](#3d-textures)), 0x101E (a detail texture's or a bicubic texture's odd columns'
  place) and 0x2080-0x20BF (the sharpen, detail and bicubic tables) are decoded
  ([Textures](#textures)); 0x1003 is read only as INFERRED (log2 of a strip's column pairs, unused
  by the models); 0x2100-0x21FF are the lookup table ([Texture lookup
  tables](#texture-lookup-tables)); 0x1006 and 0x1007 are known from 5.3's libgl
  (0x0F17AF18-0x0F17B194) and ignored, since no recording sets them: IRIS GL's `TX_TILE` puts n <<
  (k - 2) into bits 31:16 and (N - 1) << (k - 2) into 15:0 for tile n of N with a side of 2^k
  texels, `TX_SELECT` 1 << (k - 2) and 0xFFFF << (k - 2), everything else 0, as OpenGL always does;
  `texdef`'s page says that the pixels outside aren't drawn (so the upper half is what the place in
  units of four texels, under the mask, has to be: INFERRED). The rest of 0x100B-0x101D (a shadow
  texture's 0x1011-0x101E floats among them) and 0x20C0-0x20FF (README) aren't.
- **bounce's logo and balls** under the depth rule ([Depth](#depth-z)).
- **The overlay and underlay clip IDs** are kept and not tested, and what a colour index or a plane
  draw makes of buffer 1's masks (u.lo C7 {7}) isn't known ([Overlay, underlay and popup
  planes](#overlay-underlay-and-popup-planes)); nor what 0x800F's bits 19:12 do in the plane state
  (X's C7 {2} in its popup and underlay visuals).
- **An image or a read past column 2559**, where the 13-bit x wraps: which end of a span 2,560
  columns or more wide is past it is a GUESS ([Coordinates](#coordinates)).
- **A read's rows outside the screen and column 1280:** the hardware gives row 1024 row 0's pixels
  (SGI's newtoy images); by the same wrap, row -1 would be row 1023 (INFERRED). The model gives
  none. Where the wrap happens (the read's address, mod 1024? GUESS: the frame buffer's 2048 tiles,
  [Tiles, pixel sizes and the RM count](#tiles-pixel-sizes-and-the-rm-count)), what column 1280
  gives and how a larger screen wraps aren't known ([The readback path](#the-readback-path)).
- **Whether the glyph rows outlast a stippled XY_Line and a glyph on the hardware:** INFERRED from
  what the programs expect (a patterned old-style polygon's outline, X's runs of small circles and
  of transparent stipples), and both models keep them past a line and past a
  glyph; no hardware frame tests either
  ([The glyph rows as a stipple](#the-glyph-rows-as-a-stipple-xy_line-in-the-glyph-mode),
  [Glyphs](#glyphs-xy_point-in-the-glyph-mode)).
- **Alpha textures on the hardware:** libGLcore loads `ALPHA4`-`16` as intensity textures,
  `IA_8` of R, bound with 0x418F = 1, and both venice modes draw them (R, R, R, 1) under
  modulate ([Texturing on](#texturing-on) "Alpha textures"). That the hardware does is INFERRED: no
  hardware image has an `IA_8` texture modulated under 0x418F = 1 (newtoy's `IA_8` binds with it
  are decals).

## Sources

**Code:**
- [gfx/raster.asm](../gfx/raster.asm): Triangle Bus words to the draw list (its header is the
  spec); also the DG2 VC-bus side, which is [re-display.md](re-display.md)'s subject.
- [tools/re/repipe/raster.c](../tools/re/repipe/raster.c): the reference model (`rerast`); its header
  documents every rule, and `raster.asm` follows it "exactly" (operation for operation for `XY_Poly`).
- [gfx/shaders/raster.comp](../gfx/shaders/raster.comp), [edgerun.comp](../gfx/shaders/edgerun.comp),
  [tex.glsl](../gfx/shaders/tex.glsl), [texdec.comp](../gfx/shaders/texdec.comp),
  [tcopy.comp](../gfx/shaders/tcopy.comp): draw the draw list into the frame buffer.
- [gfx/gfx.inc](../gfx/gfx.inc): `draw_t` and the entry types.

**Checks:** [tools/re/polyinject.py](../tools/re/polyinject.py) (the `XY_Poly` decode),
[shadeinject.py](../tools/re/shadeinject.py) (the Gouraud colour and alpha planes),
[zinject.py](../tools/re/zinject.py), [steninject.py](../tools/re/steninject.py),
[blendinject.py](../tools/re/blendinject.py), [patinject.py](../tools/re/patinject.py),
[lsinject.py](../tools/re/lsinject.py), [glinject.py](../tools/re/glinject.py), and the regression
([tools.md](tools.md)).

**SGI's material:** the register names from the RE diagnostics' tables
([tools/re/regs.py](../tools/re/regs.py), [re-raster-inventory.md](re-raster-inventory.md)); IRIX
5.3's `sys/venice.h`; `libgl.so`, `libGLcore.so` and ge.u read with IDA; glTexImage2D(3G)'s machine
dependencies, in IRIX 6.2's and 6.5.22's `gl_dev` man pages
([re-venice-files.md](re-venice-files.md)). SGI's names: IRIX 6.0 `gl_dev`'s `usr/include/VENICE/`
(`ge_gef.h`: the conversions and the output address; `ge_pgs.h`: the `PG_` registers, their store
formats, `GEF_IMP_UCODE`; `ge_g.h` / `ge_mpg.h`: the MPG-side registers; `gemem.h`: the GE's memory
map; `gecmds.h`: the GE commands), copies in `build/re/ucode_versions/include_VENICE_1101386936/`
(not in git), with the GE command names carried to 5.3's and later ge.u in
`build/re/ucode_versions/REPORT.md` Appendix B (INFERRED).

**Traces:** the corpus ([tools/re/corpus.txt](../tools/re/corpus.txt)) and the recordings named in
each section. Several of those are not in `build/` any more (td_live, td_live5, td_ty, the demos
runs, bgtest2-4, bgsw, rec8; the 2026-11-13 disk cleanup deleted most of them); the findings stand
on the record of those runs.

**Related:** [re.md](re.md) (overview), [re-gef.md](re-gef.md) (the GEF output conversion that
produces these words), [re-ge.md](re-ge.md), [re-cp.md](re-cp.md) (the readback stream),
[re-display.md](re-display.md) (scan-out), [re-renderer.md](re-renderer.md) (Vulkan).
