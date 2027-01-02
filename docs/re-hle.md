# Venice HLE: the RealityEngine at the command level

Venice HLE carries out the RealityEngine's FIFO commands directly on the host's GPU, where venice
JIT runs the guest's own CP and GE microcode. Each command a program stores (u.lo, u.hi, p.lo or
p.hi, and its words) is decoded at the FIFO and carried out: the GEs' messages and answers to the
host are made store for store as `ge.u` makes them (`gfx/hle.asm`); the X server's drawing becomes
the JIT renderer's own draw records (`gfx/hlex.asm`); IRIS GL's and OpenGL's become GL draw records
(`gfx/hlegl.asm`) that a Vulkan graphics pipeline draws onto the RE's frame buffer
(`gfx/shaders/gl.vert`, `gl.frag`, `frag.glsl`, `tex.glsl`; `gfx/vk.asm` `gl_caps`, `gl_setup`,
`gl_run`).
It is `b2r`'s default with `-G` (Ty), for the `cp.u` / `ge.u` pairs it knows
([Microcode versions](#microcode-versions)); `--jit` selects venice JIT for everything, and `getest`
replays a trace through the HLE with `GETEST_HLE=1` (its default stays the JIT).

What each command means, word by word, and what the HLE does with it:
[re/hle-x.md](re/hle-x.md) (the X server), [re/hle-irisgl.md](re/hle-irisgl.md) (IRIS GL) and
[re/hle-opengl.md](re/hle-opengl.md) (OpenGL).

Decision (Ty, 2026-11-27): a second graphics mode beside venice JIT. Ty: "I think we're close to
the limit of what can be done to optimize the venice implementation as it is. I think it's time to
add a second, and new default graphics emulation mode. What we've currently implemented can be
referred to as venice JIT, and the new implementation can be called venice HLE." The HLE "will use
the Vulkan 3D pipeline to emulate these pieces of the API at CP command level ... emulate the bare
minimum necessary to make each command work (e.g. glVertex3f queues up vertex data into some
buffer to be consumed by Vulkan, increments the 'vertex pointer', etc.). A minimal implementation
designed to be fast."

## Status

As of 2026-12-31. Venice HLE has run IRIX 5.3 on the POWER Series, 6.2 on the Crimson and 6.5.22 on
both Onyxes, from `gfxinit` to the shutdown: with RM4s and RM5s, on one to three pipes, single and
multisampled, in every video format. The programs tried draw as venice JIT draws them but for
[the differences below](#known-differences-from-the-jit). It is checked against venice JIT, which
runs SGI's microcode ([Checks](#checks)): recorded sessions replayed through both, commands that no
session has injected into both ([re-tests.md](re-tests.md#injected-probes)), and both against
pictures that SGI made on the hardware.

### What it carries out

- **The decoder** (`gfx/hle.asm` `cmd_table`, 391 tags): every command with its word count,
  in-band commands, and commands a context switch cuts short ([The decoder](#the-decoder)).
- **The host protocol** (`gfx/hle.asm`): kmap's (p.hi 0B, SGI's `cp_kcomm_setup`, INFERRED: [SGI's
  names](#microcode-versions)) ALIVE and PRINTF and the kernel's messages, the light save,
  activation and restore, the GE state banks, swaps and retrace ids, the DG2's colormaps, display
  IDs, display modes, cursor glyphs and IRIX 6.2's gamma table, the readbacks the X server and both
  GL libraries wait for, and ODMA into user buffers (picking's hit records, patch 0918's texture
  write-backs, the kernel's DMA reads) ([The host protocol](#the-host-protocol)).
- **The X server's drawing** (`gfx/hlex.asm`): everything the desktop traces send, as the JIT
  renderer's draw records ([re/hle-x.md](re/hle-x.md) "Status").
- **IRIS GL** (`gfx/hlegl.asm`): every primitive and NURBS surfaces, lighting, textures, blending
  and the tests of a fragment, fog, text, images, copies and reads, the accumulation buffer, the
  popup, overlay and underlay planes, picking and feedback. What is carried out, and the few
  commands that aren't: [re/hle-irisgl.md](re/hle-irisgl.md#status) "Status".
- **OpenGL** (`gfx/hlegl.asm`'s OpenGL section): immediate mode, display lists and vertex arrays,
  lighting, the evaluators, textures and SGI's extensions to them, the tests, blending and the logic
  op, images, copies and reads, the accumulation buffer, selection and feedback, and every answer
  that libGLcore waits for, as the release's own microcode gives it. What is carried out, and what
  isn't: [re/hle-opengl.md](re/hle-opengl.md#status) "Status".
- **The GL pipeline**: GL records drawn onto the `fb` image inside a fragment-shader-interlock
  critical section ([GL draws](#gl-draws)).

### Results offline

The HLE's frame against the JIT's frame of the same trace, at the last check of each, counted as
that check counted: "visible" is `tools/re/hlevis.py`'s 16 / 4095 (one 8-bit display step) or more
([Fidelity](#fidelity-what-has-to-match)); "differ" counts every pixel, with the spread in 8-bit
steps where the check gave it. Those of 2026-12-31 were drawn on the Radeon of a Ryzen
([re-renderer.md](re-renderer.md#other-graphics-cards)) and compared with the reference model's
planes, which are the JIT's. Those of November were made before venice JIT drew lines and characters
through its fragment stage (2026-12-04) and before both kept alpha planes (2026-12-06), and some
faults that they show are mended since; regress.py compares the same traces at each run by the
probes and planes that it names ([re-tests.md](re-tests.md#checking)).

| Trace | Result | Checked |
|---|---|---|
| wm1, xt5, ov3, ov5 | the JIT's frame exactly in every plane; the displayed image (colormaps, gamma, the cursor) byte for byte | 2026-11-27; the planes of the first three 2026-12-31 |
| promG | the JIT's frame exactly in every plane | 2026-12-31 |
| ov2 | its colour buffers the JIT's | 2026-12-02 |
| shad62 | nothing visible; the depth differs in the 4,080 pixels of its maps' borders ([Lines' depth](#lines-depth)) | 2026-11-28; the depth 2026-11-27 |
| bt2 | 1 visible; the stencil plane exactly the JIT's; the depth within 4,096 of 2^32 | 2026-12-31; stencil and depth 2026-11-28 |
| click6 | 210 visible in one colour buffer, none in the other | 2026-12-31 |
| ideas1 | 12,104 visible (the highlights: pow against the GEs' tables) | 2026-11-28 |
| ep4 | 16 visible | 2026-12-31 |
| shadow62 | nothing visible | 2026-12-31 |
| td_sf | 3,027 visible | 2026-11-28 |
| rec6 (perfly) | 9,131 visible, most on the far road (filtering's rounding) | 2026-11-28 |
| rec9 | fadeflip the JIT's pixel for pixel; tex_cube 1,449 differing, 1,391 by one or two 8-bit steps (the faces' texels and blending), 33 by 16 or more on the box's inner edges | 2026-11-28 |
| rec6, rec7, rec9 | tex_cube's "Loading textures..." the JIT's in every plane | 2026-11-28 |
| rec8 (powerflip -Rs) | 56,789 differing: 55,384 by one 8-bit step (the gradient's Gouraud interpolation), 1,396 by 2 to 15 on the lit tubes, 9 by 16 or more at single edge pixels | 2026-11-28 |
| rec10 (chess) | 18,892 differing: 16,339 by one 8-bit step, 2,553 by more (1,619 of them by 8 to 15 in the purple pieces' shading), 23 by 64 or more; the picks' ODMA words the GEs' word for word | 2026-11-28 |
| sh10 (Crimson) | IRIX 6.2's desktop the JIT's frame in every plane; shad in disco mode 18,000 to 35,000 pixels a colour buffer (shad's map borders, as shadow62) | 2026-11-28 |
| recc1 (Crimson) | ep 556 and atlantis 168 pixels a colour buffer; skyfly the fog the HLE draws; ideas_ogl 2,166, 2,141 of them under 16 / 4095 (its backdrop's Gouraud steps) and 25 at edges; perfly's car the JIT's, its background not ([Known differences](#known-differences-from-the-jit)); shad 1,537 (its map borders); the mix 17 a display step or more, in one small patch | 2026-11-28; the mix 2026-12-02 |
| recc2 (Crimson) | projtex 52,034  (one left-wall triangle a buffer: the JIT's fault then, [re-raster.md](re-raster.md#large-texture-coordinates)); powerflip's NURBS 1,310 in its window, all by under 8 / 255 but one edge pixel; mandel's displayed frame the JIT's byte for byte | 2026-11-28 |
| recc3 (Crimson, recorded with the HLE) | at a window's move (byte 83,886,080): colour buffer 0 the JIT's, colour buffer 1 1,210,320 pixels apart. Those are buttonfly's last frame, left in bank 1 after it exited (X redraws only buffer 0), and they part where buttonfly first clears, byte 79,628,800. The JIT's replay is no reference for its GL windows ([Checks](#checks)): the HLE draws buttonfly as the JIT draws click6's | 2026-11-30 |
| SGI's 157 recorded demos, two places each, both modes drawn on the processor and on an NVIDIA card | 142 equal, or apart only at edges or by rounding (projtex most, 454 pixels 16 of 255 or more apart: its clip planes, which cut each sample since 2027-01-01); 13 by a known difference: mirrors' reflections, skyfly's fog, i3dm's smooth lines, flight's lit bezels, and space's panel, which venice JIT draws into one of two buffers; 2 by Brush's canvas, a pixel buffer ([Known differences](#known-differences-from-the-jit)) | 2026-12-31 |

The decoder gives the CP's commands exactly on every trace, and the host stores and DG2 writes are
the GEs' ([The host protocol](#the-host-protocol)).

### Results live

The runs that other documents name. Every one was under the validation layer (BREAK, sync
validation) and ended with its log empty; "every line" is each line that ogl and igl print
([re-tests.md](re-tests.md)). "JIT" marks the runs of venice JIT that the others are compared with.

| Run | Machine | What it showed |
|---|---|---|
| hle1-hle9 | 4D/480, 2026-11-27/28 | the login, 4Dwm, buttonfly, ideas, atlantis, skyfly, tex_cube, fadeflip, powerflip's accumulation buffer, chess with its picking |
| hc1 | Crimson, 2026-11-28 | recc1's programs: 109,576,775 commands, no unknown tags, none cut short, 6,948 activations |
| aa2 | 4D/480, 2026-12-01 | smooth lines: powerflip's wireframes antialiased |
| nt1, nt4, nt5-nt12 | 4D/480, 2026-12-01/02 | SGI's newtoy with its ten tests ([below](#against-sgis-reference-images)); a GL context's own reads (nt4), reads by DMA (nt11: newtoy's CRCs are its own CRCs of the HLE's words), old-style polygons' outlines (nt12) |
| nt2, nt3, dm1 | 4D/480, JIT, 2026-12-01/02 | newtoy; ten demos, drawn offline through both pipes at each picture ([below](#ten-demos-in-both-modes)) |
| vl1, vl2 | Crimson, 2026-12-07 | other video formats, 1025x768_60 and 640x480_60 in large pixels; X's screens the JIT's |
| vl7, vl8, vl10, vl12 | Crimson at 640x480_60, 2026-12-08 | [multisampling](#multisampling) (atlantis with 8 samples, ideas_ogl with 16); IRIX 6.2's colour matrix and glGetTexGen; depth images in ge.u's colour; EXT_histogram and EXT_minmax. ogl's 47 tests and igl's 53 all run |
| vl9, vl11 | the same, JIT | depth and stencil reads; the GEFs' output bus |
| rm2, rm4 | Crimson, 2026-12-09 | two and four RM4s, 8 and 16 samples at 1280 x 1024: every line vl12's but five colour-index tests whose window hangs off vl12's smaller screen |
| pt1, pt2 (JIT), mem1, mem2 (JIT) | Crimson and 4D/480, 2026-12-10 | [a pipe's state in one block](re.md#a-pipes-state) and the emulator's memory in one range: rm2's pictures; 180 swaps a second for three programs at once under venice JIT |
| ic1 | Crimson, 2026-12-10 | [images drawn at their last word](#drawn-at-the-last-word): the toolchest's icon there with nothing after it |
| dp1, dp2 | Crimson, 2026-12-11 | [two pipes](re-pipes.md#checks): every line ic1's on both displays |
| vl13, vl14 (JIT) | Crimson at 640x480_60, 2026-12-11 | multisampled render passes and the binning: every line vl12's and vl11's |
| f1, f2h, f2 (JIT), f3 | 4D/480, 2026-12-12 | IRIX 5.3's texture levels by IDMA: texmem's 80 reads right; f3 with an RM5 ([re-tests.md](re-tests.md#texture-memory-texmem)) |
| iv53, iv53b | 4D/480, 2026-12-15 | `imgview` and `ipaste`: every pixel its file's ([re/hle-irisgl.md](re/hle-irisgl.md#uhi-8b-lrectwrite)) |
| lo1, lo3, lsub1 | Onyx (IRIX 6.5.22, 24 CPUs, 16 GiB, four RM5s), 2026-12-20 | the login, eight demos and two scenes of a game at 55 to 60 frames a second, 4.8 to 5.9 ms of work a frame; lsub1: textures loaded in part |
| lc1, lp1 | Crimson and 4D/480 (8 CPUs, a host thread each), 2026-12-20 | the login and seven to nine demos, on the Crimson the game too: all right |

### Against SGI's reference images

SGI's newtoy diagnostic draws ten reference tests (`newtoy -d /usr/diags/RE/param -f -c
/usr/diags/RE/gold/CRC_1`), and `gold/CRC_1/NAME.img` holds each as a real RealityEngine with one
RM4 drew it. `tools/re/ntgold.py TRACE OUT --hle` cuts a recording at each test's readback, draws it
and compares the bank read with SGI's image (image row r = raster row 1023 - r; 8 bits = the 12-bit
colour >> 4). The drawing area's pixels (x < 1024), venice HLE, 2026-12-02:

| Test | What it draws | Equal | More than 16 / 255 off |
|---|---|---|---|
| afun_tex_cyl | the default test | 99.81% | 0% |
| ci_mess_xor | colour index, logic op xor | 99.80% | 0.00% |
| fat_tex_stip_line | textured, stippled wide lines, fog | 77.34% | 0.39% |
| fog_combo_mess | per-pixel fog, logic op xor | 72.77% | 3.15% |
| loop_fat_pnts | textured points, logic op xor | 99.99% | 0.01% |
| pat_grid | the polygon pattern | 98.51% | 0.07% |
| round_pnts | lit, decal `RGBA_8`, sharpen, smooth points | 66.92% | 0.38% |
| tex_combo_2_afun | lit, decal `IA_8`, the pattern | 91.82% | 0.45% |
| tex_loop_blnd_2 | lit, decal `RGBA_8`, blended, vertex fog | 77.69% | 2.01% |
| xor_mess | logic op xor | 100.00% | 0.00% |

What is left is colour rounding below an 8-bit step. The images settled these rules (each in
[re-raster.md](re-raster.md) or [re/hle-irisgl.md](re/hle-irisgl.md)): a decal mixes by the texel's
alpha, though the texture spares the fragment's; the pattern is anchored to the window; fog goes
through the GEs' table; a stipple's count starts at the first pixel drawn; a wide line is the RE's
band; and a character's fragments are a triangle's, lit, textured at the coordinate the GEs send,
fogged, depth tested, blended and under the logic op (INFERRED; `glyph_frag`).

### Ten demos in both modes

Live run dm1 recorded ten demos under venice JIT, with each picture's place in the trace.
`tools/re/hlesweep.py TRACE OUT --hle NAME...` replays the trace through both pipes, cut at every
picture, and draws both under the validation layer (17.6 s for all ten through both). Pixels a
display step (16 / 4095) or more apart, colour buffers 0 and 1, 2026-12-02:

| Program | Apart | What is left |
|---|---|---|
| ant, bz | 6 / 2, 0 / 11 | single edge pixels |
| drip, ipaint, newton | 0 / 0 | |
| i3dm | 898 / 0 | three of its grid's smooth lines on a coverage entry's edge |
| blast | 91 / 0 | the planet's specular (pow, not the GEs' table: [Decisions](#decisions)); three stars |
| bongo | 1,184 / 1,184 | its clears under a fill pattern, which the HLE made whole then |
| xcol, seahaven | 0 / 761 | bongo's frame, in buffer 1 |

### The host's cost

Measured on the Crimson, 2026-11-28: four runs of `build/perf/c62/short62s.txt` (skyfly, shad in
disco mode, then skyfly, atlantis and ideas_ogl at once; 30 s windows) through
`tools/perf/run62.sh`, JIT and HLE in turn, without the validation layer; `tools/perf/report62.py`,
the best of each:

| Window | Swaps/s JIT / HLE | Host ms a swap, all threads | Cores used | GE workers (% of a core) | Pipe thread | GPU |
|---|---|---|---|---|---|---|
| skyfly | 59.3 / 58.1 | 6.28 / 2.81 (2.2x less) | 0.37 / 0.16 | 19.9 / 0.1 | 4.8 / 3.3 | 8 / 7 |
| shad | 58.3 / 59.1 | 68.27 / 6.79 (10x less) | 3.98 / 0.40 | 308.3 / 0.1 | 61.4 / 14.5 | 40 / 10 |
| mix | 177.5 / 178.1 | 9.09 / 3.29 (2.8x less) | 1.63 / 0.59 | 100.9 / 0.1 | 19.8 / 16.6 | 8 / 10 |

The frame rate is the display's (60 a program), so the HLE shows as host CPU. What was made faster
since, on both sides, is in [perf-ledger.md](perf-ledger.md).

### Known differences from the JIT

Where the HLE departs from the JIT, each on purpose or within
[Fidelity](#fidelity-what-has-to-match):
- **Fog** ([re-raster.md](re-raster.md#fog)): both take the GEs' table of 512 entries, venice HLE
  with f between two of them (FITTED to SGI's images), venice JIT and the model an entry alone (Ty,
  2026-12-04: no fitted rule in them), so the JIT's fog steps where the HLE's is smooth. With IRIS
  GL's single matrix mode, which gives no projection, the HLE's is GL's continuous function.
- **Sharpen's and detail's ties** (re-raster.md "Sharpen and detail"): a texel coordinate on a
  texel's edge goes to one texel in the HLE's floats and to the other in the models' fixed point,
  as everywhere, and the sum multiplies that step by up to 1 + F (7.5 at libgl's -6.5) or, for
  detail, by the detail's scale (16 at level -4): probes sh1 and dt1, 896 and 71 pixels 16 / 4095
  or more apart.
- **Bicubic ties** (re-raster.md "Bicubic textures"): the filter's weights step at each 1/64 of a
  texel, and a texture coordinate on a step's edge takes one phase in the HLE's floats and the next
  in the models' fixed point: probe bc1, 2,200 of 41,610 pixels 16 / 4095 or more apart (at most 124
  / 4095), each the model's filter a phase from the JIT's coordinates (two in perspective), most in
  the minified cells.
- **Lookup-table ties** (re-raster.md "Texture lookup tables"): a linearly filtered texel on the
  edge between two indexes looks up one entry in the HLE's floats and the next in the models'
  fixed point: probe lut1, 2 pixels 16 / 4095 or more apart (one table step), in its linear cell.
- **The powers are pow**, the GEs' are tables ([Decisions](#decisions)): the highlights of ideas1
  and click6, bt2's spotlit floor (about 2 / 4095 darker) and chess's purple pieces differ.
- **Lighting's odd corners.** gl.vert does the GEs' arithmetic, the microcode's own slips included
  (the ambient of OpenGL's near lights, glScalef's normals, what lies behind the specular tables:
  [re/hle-opengl.md](re/hle-opengl.md#lighting)), but for what hangs on how vertices fall into the
  GEs' threes and batches, or on what a former command left in one of the GEs: a full highlight on
  two of three vertices facing away from a single distant light at shininess 0, the ambient of near
  lights under COLOR_MATERIAL on both faces, and which normals a sphere map finds of unit length.
- **Rounding below a display step**: smooth shading interpolates whole vertex colours where the GE
  iterates a start and slopes (1 or 2 levels), and the depth is float32 (shadow62's and bt2's depth
  bands, and the tip of the wedge in SGI's gold frame of ras, where two glasses' nearly coincident
  surfaces cross: 157 pixels, [re-tests.md](re-tests.md#sgis-gold-frames); making it exact would
  take gl.frag's depth in more than float32: not made).
- **A pixel covered in part** ([re-raster.md](re-raster.md#the-colour-of-a-pixel-covered-in-part)):
  where the middle of a pixel is outside a multisampled primitive or a smooth polygon, the RE, and
  the JIT and its model, take the colour at a sample that is covered. The HLE takes
  it at the middle, clamped to 0 .. 4095. On the molecule of regress.py's "ms stereo" (4 samples)
  that is 16 / 4095 or more on about 2,000 of 922,803 pixels a buffer (1,954 by the model drawn both
  ways; 4,000 in the two on the card, 2026-12-27) and 256 or more on 6 (by the model).
- **A multisampled window's stencil** ([re-raster.md](re-raster.md#the-stencil-clears-stray-bits)):
  SGI's ge.u can clear it to bits the program didn't ask for. The HLE clears it to glClearStencil's
  value, and keeps 8 bits where the window has one. So it draws the mirrors of SGI's demo Smoke &
  Mirrors as they are meant, where the JIT's reflections spill over the walls.
- **Outlines** of polygons: single pixels, and two cases that programs don't depend on ([Polygon
  modes](#polygon-modes)).
- **A primitive at or behind the eye plane is clipped** as GL says: Meteor_Blast's planet in td_sf,
  which the JIT draws as a huge textured triangle with its depths at the near value (INFERRED: the
  GEs project it instead of clipping; the camera's matrix wasn't traced to prove it).
- **OpenGL takes GL's side** for negative colours and glRect under flat lighting (lit)
  ([re/hle-opengl.md](re/hle-opengl.md) "Differences between the JIT and OpenGL").
- **Copies onto themselves from another buffer**
  ([re-raster.md](re-raster.md#copies-onto-themselves)): IRIX 6.2's GEs make them by an in-place
  program of their own, which adds under SUBTRACT and REVERSE_SUBTRACT, makes the second part of a
  copy from BACK onto FRONT_AND_BACK, FRONT's, from the BACK that the first wrote (GUESS), and draws
  the whole rectangle through the scissor. The HLE copies them as its other copies: it subtracts,
  makes both parts from the old BACK (its BACK is the JIT's, its FRONT not), and cuts to the
  scissor: so3's 384 pixels and so4's 1,024 are 16 / 4095 or more apart. Following the GEs would
  take their decision to copy in place, two of whose flags aren't known (ctx 0x6D60 and 0x5810's
  bits 4:0).
- **writepixels' indexes** are flagged colour index in the HLE and RGB in the JIT; the display
  reads both through the window's mode (mandel).
- **Feedback and selection** ([re-pick.md](re-pick.md#differences-the-hle-keeps)): the texture
  coordinate fed back (stale words in the JIT), glBitmap's move and the raster position's default z
  take GL's side; lit colours are fed back unlit; bt2's OpenGL hit records carry seq one higher
  (5.3's counter, which libGLcore drops); one clipped colour came out a ulp off.
- **`rectzoom`'s edges** ([re/hle-irisgl.md](re/hle-irisgl.md#uhi-84-rectzoom)): the word past each
  zoomed row of a width that is a multiple of 16 is drawn 0, where the JIT's is whatever the GEs'
  buffer held.
- **The alpha planes** ([re-raster.md](re-raster.md#destination-alpha)), where
  probes and frame checks compare them:
  - a texture's alpha edge magnifies the texture coordinates' rounding: where a texel of alpha 0
    meets one of 4095, the linear filter's alpha is (4095 f + 128) >> 8 for the weight f in 1/256
    texel steps, so one step of f, which the HLE's interpolated coordinates and the GEs' iterated
    ones are apart at some pixels, is 16 / 4095 of alpha (probe tg1's 6,569 such pixels: 5,875
    exactly 16 apart with both alphas of that form, the other 694 16 to 31 apart, GUESS: where the
    filter mixes across two edges; the colours within 16 / 4095; tg2-tg4, t1, t1b, t2 and tk1 the
    same); shown only through DST_ALPHA blending or an alpha read, one or two byte steps;
  - an image row's last pixel (`rectwrite`, `rectcopy`, writepixels' indexes in gt5 and gt6): venice
    JIT writes the CP's stray field 3 past the row's data, 0x418, as its alpha, venice HLE 0, the
    colours equal (OPEN: the CP's words past the last pixel, [re-cp.md](re-cp.md));
  - smooth coverage's last entry at a few edges of smooth points and lines (probes pp1, ln1, wl5;
    GLperf's smooth points and lines), where the colour, unblended, doesn't show it;
  - X's plane mask after GL (OPEN): GLperf's first window (gt6's cut 100) has X's PutImage of
    85 x 67 pixels, after GL's own writemask code has written ge.u's current plane mask and merge
    flag, which venice HLE's X state doesn't follow, so the HLE merges under X's RGB mask, whose
    alpha lane is 0, keeping the pixels' alpha, where the JIT writes 0
    ([re/hle-x.md](re/hle-x.md#open-questions)); the colour-index draws over them later keep it,
    so 1,360 pixels at (131..215, 992..1007) still differ at the cut. Nothing shows it.
- **perfly's clear colour**: `czclear(0xFF2D1C11)` is navy as IRIS GL reads it (0xAABBGGRR, the
  HLE's), and the JIT's raster gives (0, 0x110, 0x01C), the word's bytes shifted one place
  (INFERRED the JIT's fault: raster.asm's fill colour packings are inferred, and 6.2's GEs may
  pack this one otherwise; not chased).
- **RGB texture levels 2 texels wide** (u.hi 5F, found 2026-12-17 in the Onyx's demos): a row is 6
  bytes, not whole words, and the CP's handler never sets the bits it skips at a row's end ([3][17],
  CONFIRMED: `fcg_cp.u`'s 0x139). venice JIT skips what an earlier image left there (16 bits here),
  so the second row's texels come two bytes late; the HLE reads the rows packed, as the command's
  data count says. Whether a real CP clears [3][17] between commands isn't known.
- **The spare byte of RGB texels from an RGB image** (u.hi 5F, kind 3, 8-bit texels; found
  2026-12-17 in the Onyx's demos): the GEs leave half of a float there, whatever their registers
  held, the HLE 0xFF. Nothing draws it (an RGB texture has no alpha); it shows only in the texels
  the GEs store back for the kernel's texture manager.
- **Reverse subtract in IRIX 5.3** (2026-12-11, open): ge.u up to IRIX 6.2 as shipped sends
  SRC_ALPHA and DST_ALPHA exchanged under FUNC_REVERSE_SUBTRACT_EXT, and leaves (ONE, ZERO)
  unblended under it. venice JIT's raster draws those programs as they are, the alpha factors
  exchanged against the GL call; the HLE draws the GL call. 6.2's RealityEngine rollups, patch 1442
  on, send GL's, and there the two agree (regress.py's "rsub alpha factors":
  [re-raster.md](re-raster.md#reverse-subtracts-operands)).

### What it doesn't carry out yet

Decoded but not carried out (no handler in `gfx/hle.asm` `hnd_table`, or a case logged once and
skipped):
- **Both libraries**: lit colours in feedback mode (the HLE lights in gl.vert; feedback is worked
  out on the CPU: [re-pick.md](re-pick.md#differences-the-hle-keeps)); a 24-bit accumulation
  buffer's AC_CLEAR on a window of more than 12 rectangles; multisampling's depth and stencil reads,
  images and accumulation buffer; on the float path (u.hi 8A) indexes and stencil, IRIS GL's 12-bit
  types, `convolve`, `hgram` and `minmax`
  ([re/hle-opengl.md](re/hle-opengl.md#uhi-8a-the-float-path),
  [re/hle-irisgl.md](re/hle-irisgl.md#uhi-8a-the-float-path)).
- **OpenGL**: glHint but the smoothing hints; glCopyPixels' u.hi 88; IRIX 5.3's histogram and minmax
  (u.hi 90 and 92; IRIX 6.2's are carried out:
  [re/hle-opengl.md](re/hle-opengl.md#ext_histogram-and-ext_minmax)); IRIX 6.2's convolution (u.hi
  21's parameters are counted); IRIX 6.2's colour matrix on pixel transfers (it is kept, with its
  stack of two and its glGets: [re/hle-opengl.md](re/hle-opengl.md#ulo-8b-1-word-glmatrixmode));
  u.hi 5F's fields other than unsigned ones of up to 64 bits.
- **IRIS GL**: characters in feedback mode, which the GEs draw all the same
  ([re-pick.md](re-pick.md#differences-the-hle-keeps)); 3D textures (`texdef3d`: no trace has one;
  OpenGL's are carried out); `rectcopy` from `readsource(SRC_ZBUFFER)`; `resetls` (u.hi 3D: no
  effect on the GEs' stipple count was seen); CURSORDRAW (nothing drawn); the ImageVision Library's
  hidden buffers (u.hi 40: [re/hle-irisgl.md](re/hle-irisgl.md#uhi-40-1-word-ildraw)); the texture
  unit's registers but 0x0E, 0x10, 0x17-0x27, 0x2D-0x2F and 0x33 (u.hi 9D:
  [re/hle-irisgl.md](re/hle-irisgl.md#uhi-5d-1-word-texturing-off-uhi-9d-64-66)).
- **X**: VENICE_LOAD_ALTGAMMA ([re/hle-x.md](re/hle-x.md) "Status").
- **Pixel reads**: ABGR words, and IRIS GL's u.hi 86 (`cp_lrectread_f`, in no trace: answered as
  its u.hi 87 would be) ([Reads](#reads-x-iris-gl-and-opengl)).
- **The textport** (the PROM's and the kernel's image, `GE8prom.u`'s): it runs on the JIT, and
  stays there ([Decisions](#decisions)). In practice it is sent three commands after the GE
  bootstrap: p.hi 06 (the textport's setup, twice a session), p.hi 07 (a character) and p.hi 08
  (the ping: each GE stores its word to `G_ODMA_COUNT`, eight stores in bt2's and hle2's boots).
  What its GE code does: [re-ge.md](re-ge.md) "The textport's GE code".

### Decisions

- Decision (Ty, 2026-11-27): venice HLE, a second graphics mode at the CP command level on
  Vulkan's 3D pipeline, minimal and fast, beside venice JIT.
- Decision (Ty, 2026-11-28, "Yes, visible only"): the HLE matches the RealityEngine where a
  difference is visible or a program can observe it, not to the pixel
  ([Fidelity](#fidelity-what-has-to-match)).
- Decision (Ty, 2026-11-28, "Back to pow for both"): the specular and spot powers are pow, GL's,
  not the GEs' tables ([The GEs' powers](#the-ges-powers)).
- Decision (Ty, 2026-11-29): the HLE runs only the `cp.u` / `ge.u` pairs it knows, matched by
  length and hash ([Microcode versions](#microcode-versions)), and it is the default for them;
  `--jit` selects the JIT for everything.
- Decision (Ty, 2026-11-30): no textport HLE. "I now don't think
  doing HLE on the textport is worth it. It's going to be different on Onyx, so it's not worth
  having multiple." The textport stays on the JIT; what its code does is in
  [re-ge.md](re-ge.md) "The textport's GE code".
- Decision (Ty, 2026-12-01, "Go ahead on it"): smooth lines in both modes, drawn into the single
  shared frame buffer as everything else is, not into per-program attachments resolved into it
  ([Smooth lines, points and polygons](#smooth-lines-points-and-polygons)); points and polygons the
  same way (Ty, 2026-12-01: "Continue implementing point and polygon smoothing and any remaining
  anti-aliasing features supported by RealityEngine").

## The two modes

| | venice JIT (`--jit`, and every image the HLE doesn't know) | venice HLE (the default for the pairs it knows) |
|---|---|---|
| What runs | the guest's own `cp.u` and `ge.u`, translated ([re.md](re.md)) | nothing of the microcode: each FIFO command is carried out directly |
| Where the cut is | the Triangle Bus: the raster stage decodes the GEs' output ([re-raster.md](re-raster.md)) | the FIFO: the command a program stores (u.lo, u.hi, p.lo, p.hi) and its words |
| Geometry | the GEs' i860 code (transform, lighting, clipping, setup) | the CPU assembles primitives and evaluates texgen and surfaces (`gfx/hlegl.asm`); the GPU's vertex stage transforms and lights (`gl.vert`) |
| Pixels | a compute rasterizer of the RE's primitives ([re-renderer.md](re-renderer.md)) | X's drawing, clears, text and pixel rows: the same compute rasterizer, from records the HLE makes; GL's primitives: the GPU's rasterizer, the RE's per-pixel work in the fragment shader (`gl.frag`) |
| Exactness | bit-exact against the reference model ([re.md](re.md)) | the API's behaviour; pixels close to the JIT's, not equal ([Fidelity](#fidelity-what-has-to-match)) |

The JIT stays. It is the reference the HLE is checked against, and the mode for anything the
HLE doesn't do yet. The HLE has the pipe only for a `cp.u` / `ge.u` pair it knows
([Microcode versions](#microcode-versions), "The pairs the HLE knows"): the PROM's and the
kernel's textport image, the diagnostics' and a GL image of any other release run on the JIT.
`--jit` gives the JIT the pipe for everything, and so do `-j`, `-k` and `-K`, which study it.

## What stays and what is replaced

Kept, shared by both modes:
- the MPG and everything the CPU sees of the board: registers, the FIFO, 3-way transfers, IDMA,
  ODMA and the GEF interrupt, the retrace, JTAG, the EEPROMs ([re-mpg.md](re-mpg.md));
- the DG2's state and the display: display IDs, colormaps, the cursor, popup planes, gamma
  ([re-display.md](re-display.md)), `present.comp`;
- the frame buffer's layout: the RE's pixel records in the `fb` storage image
  ([re-renderer.md](re-renderer.md)), so the display, host reads, screenshots and `-F` plane
  dumps work as they are, and an HLE frame can be compared with a JIT frame plane by plane;
- the window, the pipe thread, the Vulkan thread and the pacing.

Replaced in HLE mode: the CP (`cp.asm`), the GEs (`i860jit.asm`, `gework.asm`), the GEF
conversion (`gef.asm`) and the raster stage's decoding of the Triangle Bus (`raster.asm`). The
HLE uses the rest of the raster stage: its draw list (`raster_put`) and `raster.comp`, which
draw the HLE's X records, clears, text, pixel rows and accumulation records; texture memory and
its decode (`raster_tex_words`; `raster_gl_tex` through `tex_find` and `tex_decode`); and the
copies into texture memory, of the depth or a colour buffer (`raster_gl_tcopy`, `tcopy.comp`).

## Where the meaning comes from

- **The command map** ([re/commands.md](re/commands.md)): IRIX 5.3's `cp.u` accepts 492 commands
  (251 u.lo, 160 u.hi, 29 p.lo, which only report a violation of the kernel's privilege, and 52
  p.hi); patch 918's and 6.2's accept 503. 222 have a known sender in `libGLcore.so` (OpenGL),
  `libgl.so` (IRIS GL), `re.so` (the X server) or `gfxinit`, and the sender's name is the API call
  ([re/opengl.md](re/opengl.md), [re/irisgl.md](re/irisgl.md), [re/xserver.md](re/xserver.md)). For
  the 150 the traces sent it also gives the words, the GE state each changes and what reached the
  raster.
- **The APIs**: OpenGL 1.x and IRIS GL. A command's words are its call's arguments, in the
  order the sender stores them (the senders' listings, IDA).
- **The JIT**: whatever the microcode does that no API says (the kernel's context switches, the
  GE's messages, window ownership, the display) is read off the JIT running the same trace.

## The decoder

A FIFO entry is (tag, word); tag 0 is a data word ([re-mpg.md](re-mpg.md#command-fifo)). A
command is a store to its tag, whose word is its first, then its data words. So the stream is
mostly self-delimiting, except:
- **in-band commands**: a data word reaching an idle CP is a command, its low 10 bits the tag
  ([re-cp.md](re-cp.md#the-context-switch)); OpenGL batches commands this way, and the kernel's
  context restore arrives so. Where the previous command's words end must be known exactly.
- a handler that takes fewer words than were sent leaves the rest to be read in-band.

So every command the HLE takes has a word count ([gfx/hle.asm](../gfx/hle.asm) `cmd_table`, 391
tags on 2026-12-17, written by [tools/re/hlecmds.py](../tools/re/hlecmds.py) from the traces'
`repipe --cmdseq` files, the command map's pages and the senders' stores; re-run it, don't edit
the lines):
- N words: in the GL era of every trace, all but 10 commands always take one count;
- a count of the command's own (`W_CNT`, hlecmds.py's OVERRIDE): so many words and as many more as
  one of them says. They are the images, X's (u.lo E0-E2 and E4, u.hi 8B) and GL's (u.hi 7E, 7F,
  8A and 8B), each [drawn at its last word](#drawn-at-the-last-word);
- up to the next tagged store (`W_TAG`), carried out when it comes: X's colormaps (u.lo E7, E8),
  the texture loads (u.hi 5E, and patch 0918's u.hi 5F), glBitmap's two (u.lo AE, AF), IRIS GL's
  characters (u.hi 75, 19 words or 33: [re/hle-irisgl.md](re/hle-irisgl.md) "u.hi 75"), p.hi FD
  (the PC, and RESTART only when it is 3), and commands no trace sent whose senders disagree. All
  of them are always sent by stores, and draw nothing themselves or have another command after
  them;
- also `W_TAG` (hlecmds.py's OVERRIDE): u.lo BD and p.hi 37, whose counts differ between `cp.u`
  versions, until the pair is known: then the release's count (`ver_apply`,
  [Microcode versions](#microcode-versions));
- p.hi FC: an own word of 0 (the kernel's, before a context restore) takes 32 words, and the
  restore's first word comes in-band after it; 1 (the kernel's, before any other input DMA) takes
  everything up to the next tag.

A tag that isn't in the table is logged once and taken up to the next tagged store. A tagged
store that comes before a command has all its N words ends it: a privileged one (the kernel's
light save) suspends a user command, which its bank keeps and finishes after p.hi FD (`cmd_end`,
`h_resume`), as the CP suspends such a handler ([re-cp.md](re-cp.md#the-context-switch)); any
other cuts it short, logged once a tag. A `W_CNT` command cut short by either kind isn't kept:
its routine gets the words there are, and most then draw nothing.

The words go into `buf` a dword store each as they come (`cmd_word`), and the last one calls the
handler, so a handler reads them a word at a time ([gfx/hlegl.asm](../gfx/hlegl.asm) `LDV`, the
vertex, normal, colour and texture coordinate loaders): a wider load across stores that recent
isn't forwarded from them and waits until they are in the cache, where a word's own load takes
its store's value at once (measured, 2026-12-08).

The pipe's thread hands over many entries at once (`hle_run`, 2026-12-19). Nearly all of a game's are a
primitive's own commands: begin, end, vertices, colours, normals, texture coordinates and the edge
flag (`hgl_run`, gfx/hlegl.asm), 1 to 8 words each. When all of such a command's words are among
the next eight entries, they go into `buf` with one store and to its routine at once, in a register
too, by a table that `hle_init` makes (`run_t`, 2026-12-20). Any other command goes word by word
as above, a longer one's words but its last eight at a time. The sequence of commands and what they
draw are the same either way ([how that is checked](#primitives-that-follow-each-other)).

### Drawn at the last word

An image is drawn at its last word, not when the next command comes: one that nothing follows would
wait, and the last thing X draws on a quiet desktop would stay missing (the toolchest's Help icon,
xterm's text cursor at a prompt). Any data word after the last is dropped up to the next tagged
store (`NEED_OVER`), since the CP's handlers stay in these commands until then and take what comes
as more of the image ([re-cp.md](re-cp.md#streams), [re/hle-x.md](re/hle-x.md) "Streams end at the
next command"). venice JIT, running SGI's microcode, holds back only an image's last rows.

The counts are CONFIRMED for u.lo E0-E2 and E4 and u.hi 7E, 8A and 8B: every one in the recordings
on disk has just the words its own count says (2,668, 286, 12 and 16,460 of X's; 39, 7,812 and
80,378). u.hi 7F's is from libgl's code (INFERRED: no recording on disk has one). The other commands
that draw at once have the count every sender gives: IRIS GL's moves and draws (u.hi 13, 15, 1B and
1C, u.lo 4E and 4F: 3 words) and X's small circle (u.lo 54: 2).

Checked by regress.py's "last words" ([re-tests.md](re-tests.md#checking)): each kind draws before
anything follows it. Live in ic1 ([Results live](#results-live)).

### The decoder's check

**Oracle:** `repipe trace - --cmdseq out.txt` writes every command the CP dispatched with the
words its handler took. The HLE's decoder must give the same sequence on every trace (minus the
commands the GEs feed back to the CP, which the HLE never makes):

```
build/repipe.exe build/re/bt2.mpgtrace - --cmdseq cp.txt
GETEST_HLE=1 GETEST_NOLOG=1 GETEST_HLESEQ=hle.txt build/getest.exe -t build/re/bt2.mpgtrace out.bin
python tools/re/hleseq.py cp.txt hle.txt
```

It does, on every trace in `build/re` and `build/ip17/shad`, IRIX 5.3's and 6.2's `cp.u` (a 4D/480's
3D load's 64,725,630 commands, 9,809 of them in-band; bt2's 30,397, 16,545 in-band: OpenGL's
immediate mode).

Which `cp.u` and `ge.u` the guest loaded decides the mode
([Microcode versions](#microcode-versions), "The pairs the HLE knows"). For the log, `hle_image`
still tells a GL image from the others: it counts the distinct handlers of the 256 state-0 u.lo
entries, and `cp.u` (IRIX 5.3's and 6.2's) has 240 where the textport image and the diagnostics'
send them all to their "bad cp cmd" handler (64 or more, `GL_HANDLERS`: a GL image). A GL image of a
release the HLE doesn't know gets a log line with its length and hash.

## The host protocol

The GEs talk to the host through MPG-side stores
([re-mpg.md](re-mpg.md#odma-and-the-gef-interrupt)): messages to the kernel (ALIVE, PRINTF, DEACT,
HEAVY, PICKFEED, ...), ODMA of context saves, readbacks and hit records, the ping's echo, the
retrace sequence id, the DG2's VC bus. The HLE makes the same stores through the same `g_pipe_mpg`,
so the kernel, `gfxinit`, X and the GL libraries see what the microcode would have sent. **Oracle:**
every trace records the GEs' MPG-side stores (kind 6) and interrupts (kind 7); the HLE's must be the
same, in the same order.

`tools/re/hlempg.py` compares them over the GL era, command by command for the host's registers and
as one stream for the DG2's writes, and counts apart what the HLE makes differently on purpose: the
light save's content, PRINTF's text and a read's pixels (the HLE sends them as ODMA data words, the
GEs as reference words through the MPG's packer), though not the count that `readpixels` and
`readRGB` answer before their pixels, which it compares. On wm1, xt5, ov2, ov3, ov5, bt2, click6,
ep4, ideas1, shad62 and shadow62 every command's host stores are the GEs' (2026-11-27; ep4: 643
activations, 2,248 commands with stores; ov2's 222 since its `getcolor` answers), and so is
every DG2 write (ep4: 49,366), the cursor glyphs and IRIX 6.2's gamma table included. The answers to
`getmatrix` differ in their matrices' last bits ([Readbacks](#readbacks)). ALIVE's first argument,
the number of pages in the GEs' heap, is each release's own (compared on bt2, rec8, shad62 and
onyx12; both kernels booted under the HLE have counted 49 and, with patch 918, 29).

The context switch is the hardest part: the kernel saves a context's CP state by ODMA (p.hi 15) and
brings it back by IDMA (p.hi 19 in-band), and activates a context with p.hi 16
([re-cp.md](re-cp.md#the-context-switch), [irix-fixes.md](irix-fixes.md#the-deactivation-in-53)).
The HLE keeps every context's state itself, in the GE state bank the context is in (Banks, below).

### What the GEs tell the host

Read off the GL era of `bt2` and `wm1` (`kind 6` records after each command; 2026-11-27). The MPG
takes only some MPG-side registers ([re-mpg.md](re-mpg.md#odma-and-the-gef-interrupt); SGI's names
from its `ge_g.h`, `ge_mpg.h` and `ge_gef.h`, [Microcode versions](#microcode-versions)): 0x10
`G_VER_RET_SEQ`, 0x41 / 0x42 `MPG_VCBUS` / `MPG_VCBUS_FIFO`, 0x50 `MPG_GEF_INTR`, 0x60-0x6a
(`G_ODMA_DATA` to `MPG_ODMA_LITTLE_SAVE`). The rest (0x23 `MPG_PACKER_NOP`, 0x64 `G_ODMA_FLUSH`,
the packer's 0x30 / 0x31 `MPG_PACKER_ENDIAN` / `MPG_PACKER_DATASTREAM`, 0x72 `GEF_OUTCTL`, 0x74
`GEF_ENDPKT`) have no
effect there, and the HLE needn't make them. SGI's names for the commands below are RE2's,
reached through RE2 (INFERRED).

| Command | Words | What the GEs send |
|---|---|---|
| p.hi 0B (kmap; SGI's `cp_kcomm_setup`) | list pa, 0, count 0x3fd, 0, vector 0xd0, 0, 1 | 0x10 = 0, then two messages through that list: ALIVE (code 0: the pages of the GEs' heap, 0x1c from 5.3's ge.u, 0x1d with patch 918, 0x31 from 6.2's and 0x30 from the Onyx's ([re-ge.md](re-ge.md#geus-page-tables)); its windows, 8; the number of GEs, 8, on the Onyx 12) and PRINTF (code 1: "GE7: Reality GE running...", a character a word; on the Onyx GE 0 says it) |
| p.hi 0A | CPU, code, argument | one message: the code (2 DEACT, 6 VCSTAGE) and the argument; the interrupt (0x50) is 0x1000 \| CPU << 8 \| vector |
| p.hi 0C / 0D / 0E (rmap / kpcx / its +4; SGI's `cp_rdata_setup` / `cp_klight_setup` / `cp_light_setup`) | pa, 0, count | nothing: the pages the selected bank's saves go to |
| p.hi 14 | the bank | nothing taken: selects the GE state bank (below) |
| p.hi 15 (light save; SGI's `cp_deact_context`) | 4 words | ODMA to 0E's page: 0x319 and 156 words of CP state (count 0x4000), then to 0D's page (count 0x329): 0, 0, 0, the CP's PC, its RESTART. With a feedback or selection buffer open its place goes with it ([below](#an-open-buffer-over-a-switch)) |
| p.hi FE | 0xf1f0f1f0 | four more zero words to 0D's page, then 0, 0x9d, 0 (count 3): `idma_cnt` = 157 |
| p.hi 16 | the context (0x12345678 first, then kernel addresses) | nothing taken: activates the context |
| p.hi 19, in-band | 156 words | (IDMA'd back by the kernel: the light context) nothing, or an open buffer's place taken back ([below](#an-open-buffer-over-a-switch)) |
| p.hi FD | the PC, and RESTART if it was 3 | nothing |
| p.hi 1F (swap; SGI's `cp_retrace_seqid`) | the retrace sequence id | VC writes (0x41 / 0x42), then 0x10 = the id |
| p.hi 1E | window ID, mode, now, at the retrace | the window ID's display mode: two SRAM words 9 x wid apart from 0x4ab7 (mode << 7 \| wid << 1 \| 1, mode >> 1); now: the same through the IMP (0xb300 / 0xb303) and a kick; at the retrace: the routine onto VLIST (0xb0a0), which is how a swap waits for it |
| u.lo ED, p.hi FC {1}, u.lo EE | id << 3; 1, 31 fillers, the glyph; id | the kernel's cursor-glyph load (VENICE_LOAD_CURSOR): FC's data words, two halfwords each, halfword k into DG2 SRAM at 0x23E + 560 id + 70 (k >> 6) + 5 + (k & 63) (venice.h `STAGE_CURSOR_PATCH`), by 0x41 stores in whole chunks of 32 words, a partial last chunk padded with zeros ([re/hle-x.md](re/hle-x.md) "The cursor") |
| u.lo EB, p.hi FC {1}, u.lo EC | 0; 1, 31 fillers, 1024 words; 0 | IRIX 6.2's gamma-table load (VENICE_LOAD_GAMMA): word k into DG2 SRAM at 19508 + 70 (k >> 6) + 5 + (k & 63) (venice.h `STAGE_GAMMA_PATCH`: 16 chunks of 64), the same way |
| u.lo E7 / E8 (X's colormaps) | index, colours | HLIST: 0xaa38 = index, 0xaa3a = each colour |
| u.lo E9 | 0 | the kick |
| u.lo EA | n, a, b | HLIST: XMAP display ID n (0xaa00 + n) = a << 4 \| b, then the kick |

The kick (`vc_kick`) is 1 to VC 0xb020 and fourteen writes of 0 to VC 0x4c33. `venice.h` names both
(CONFIRMED, its address map): 0xb020 is `V_DG_FIFO_FULL`, a one-bit VC Xilinx register, and 0x4c33
is `STAGE_NOP`, the SRAM's one-word NOP routine.

So the light context the kernel keeps is the CP's own state. The HLE can write anything it can
read back into those 156 words (it keeps each context's state itself), as long as the sizes, the
pages and `idma_cnt` are what the kernel expects. A command cut short by a save (the CP's RESTART
3) has to be kept and finished after the restore.

**Banks** (INFERRED, 2026-11-27). p.hi 16's word doesn't name a context for its life: a new
context is activated as 0x12345678 and gets its pages (p.hi 0D / 0E / 0C), and later activations
use a kernel address, send no pages, and restore the light context (p.hi FC, in-band p.hi 19,
p.hi FD), which holds no pages. Yet the GEs save it to its own pages again. What tells them is
p.hi 14 {bank}, sent before every activation: the GEs keep a context's state in one of several
banks (bt2 and ep4 use 0 and 1, the 3D load 0-3), and the pages belong to the bank. SGI's names
fit (INFERRED, through RE2): p.hi 14 is `cp_switch_context`, which sends the GEs
`GE_SWITCH_CONTEXT` (0x008), and p.hi 37 is `cp_opengl_validate_bank`. With the pages kept per
bank, every light save in the corpus goes where the GEs' went.

### Contexts and banks in the HLE

- `gfx/hle.asm` keeps 16 banks (`bank_t`): their pages, the context in them, a command a light
  save cut short, and whether the bank is X's.
- The light context the kernel saves and restores (p.hi 15, the in-band p.hi 19) is the CP's own
  state, not GL state: ov2's restores hold the kernel's test words (0x11111111 0x22222222
  0x33333333) and a readback page's address. The GL state stays in the GEs' bank, as the HLE's
  stays in its bank's (`gfx/hlegl.asm`, a copy a bank). The one exception is an [open
  buffer](#an-open-buffer-over-a-switch).
- A bank switch (p.hi 14) sends the open GL record out first; the primitive's assembly is in its
  bank's state, so it goes on in a new record when its context comes back, of its own kind: the
  record's kind (`rec_prim`, `rec_hol`, `rec_pmb`) is kept with the bank (`gls.rprim`, `rhol`,
  `rpmb`). The 3D load's trace (build/perf/load3d.mpgtrace) switches inside a primitive 42 times, 10
  of them with another kind drawn between, and cut just after three of those primitives venice HLE's
  pictures are venice JIT's.
- A new program's context is reset first: the kernel's p.hi 13 (`cp_init_context`, `hgl_initctx`)
  has the GEs clear the context block and set its defaults, IRIS GL's `subpixel(FALSE)` among them
  ([re/hle-irisgl.md](re/hle-irisgl.md#a-new-programs-context)). A new context without it (p.hi 16
  {0x12345678} alone, as ov2's popups get: `hgl_newctx`) keeps the bank's state, as the GEs do; an
  OpenGL context's first command gives it GL's defaults ([re/hle-opengl.md](re/hle-opengl.md)
  "Make-current").
- **X's context**: u.hi 8B and u.hi 7C are X's PutImage and pixel mode in the bank X's GC and
  drawing commands come in (the u.lo C0 .. E6 tags X has handlers for, `X_TAGS`; `bank_t.xctx`,
  cleared when the kernel makes a new context in the bank), and IRIS GL's `lrectwrite` and
  `pixmode` in every other bank ([re/hle-irisgl.md](re/hle-irisgl.md) "u.hi 8B").

### An open buffer over a switch

While a program has a feedback or selection buffer open, or the kernel's DMA buffer for a histogram or a
large read, the GEs write into it through one of the MPG's two register sets for output DMA
([re-pick.md](re-pick.md#the-mpg-the-save-registers)). The other set is the messages': the kernel's
message after a save (p.hi 0A, DEACT) sets it for itself, and the next one takes the buffer's. So the
place in the buffer has to go over a context switch with the context.

- **The GEs** (CONFIRMED 2026-12-23 from 6.5.22's `fcg_ge.u`; 5.3's does the same,
  [re-pick.md](re-pick.md#the-ges-0918-geu)): the context's + 0x6CEC is not 0 while a buffer is
  open. Then GE_DEACT_GE_CONTEXT (0x0C, 0xFFE89940) puts 24 words, `G_ODMA_OFFSET_SAVE` and
  `G_ODMA_COUNT_SAVE` before the light context's words, in blocks of 33, and GE_ACT_CURRENT_CONTEXT
  (0x24, 0xFFE8A3C8) puts the two back.
- **The HLE**: `h_lsave` puts a mark, the list, the position and the count into the
  light context's words when the bank has a buffer open (`bank_t.pf_n`), after sending out what is still
  to be drawn, since a pick's hits go into the buffer too. `h_lrest` takes them back from the in-band
  p.hi 19. `h_rdstart` and `h_rdfinish` (u.hi 08 and 09) say when a DMA buffer is open.
- **Checked** (2026-12-23, no window, four programs at once, `omf`): none of their answers wrong on
  an R10000 Onyx with 24 CPUs and three pipes under `omprun` (2,000 picks and feedbacks each, then
  500 with reads and clears between, 200 with naps inside, 300 histograms), on both Onyxes with 4
  CPUs and one pipe, and on the Crimson. A program that naps inside a pick shows a lost place at
  once; without naps it takes several programs that draw at once.

### Readbacks

A program that asks for a readback waits for it, so one the HLE doesn't answer hangs the program
live, and no offline replay shows that. The HLE answers every readback the GEs answered in the
corpus (a host store to 0x62, `MPG_ODMA_TABLE`, = the context's rmap page, after the command that
asked) and every one the libraries' senders can wait for: into the selected bank's readback pages
(`rdata`: p.hi 0C's rmap pages, word 0 cleared, the answer, then word 0 = 1, with p.hi 0C's count,
0x7ff in IRIX 5.3 and 0x800 in 6.2).

| Command | Asked by | The HLE's answer |
|---|---|---|
| u.hi 0B | every IRIS GL program as it starts | 1, as the GEs in every trace (`h_rd_one`) |
| u.hi 6B | `getcolor`, `gRGBcolor` | colour index: the bank's current index, at most u.hi 50's largest; RGB: 0xAABBGGRR, each channel min(c, 1) x 255 + 1/2 truncated. The GEs' but for the two cases below the table |
| u.hi FF after u.hi 87 | X's GetImage, IRIS GL's `lrectread`, glReadPixels | the pixels, from the GPU through `vk_read_fb` as the JIT's host reads get them (`hx_read`), with the reading context's own state: X's for X's context, a GL context's window, read buffer and pixel mode for its ([Reads](#reads-x-iris-gl-and-opengl)); offline (getest) there is no GPU: zeros, or with `GETEST_FAKEFB=1` made-up pixels that name where they came from. The program waits for the answer in its rdata page; while p.hi 11's buffer is open (the kernel's DMA read) the answer goes into that buffer instead ([Reads by DMA](#reads-by-dma)) |
| u.hi FF after u.hi 81, 82 | `readpixels`, `readRGB` | a count, then a row of pixels from the character position, 16 bits each or 32: the count is 0 when that position is invalid, the row comes all the same, and the position moves on ([re/hle-irisgl.md](re/hle-irisgl.md#uhi-81-and-82-then-uhi-ff-readpixels-readrgb)) |
| u.hi A1 | `getscrbox` | 4 floats: the box the GEs clip to, not the box of what was drawn ([re/hle-irisgl.md](re/hle-irisgl.md#uhi-a1-1-word-getscrbox)) |
| u.hi 6F, 6E | `getvmatrix`, `getmatrix` | the flag word and 16 floats: the viewing matrix (the identity in MSINGLE), the matrix mode's top (P x V outside MSINGLE) (`h_getmat`, `h_getcmat`). td_sf's first four are the GEs' word for word but the matrices' last bits (their sine and cosine; 0x3F7FFFC0 for 1.0 in one) and a few -0s |
| u.hi 70, 71, 6C | `getpmatrix`, `gettmatrix`, `getgpos` | 16, 16 and 4 floats: the projection and texture matrices, and the graphics position in clip coordinates (zeros before any) |
| u.hi 6D | `getcpos` | 3 words: the raster position's pixel on the screen (the window's origin added), x and y each the position on its grid ([re/hle-irisgl.md](re/hle-irisgl.md#the-character-position)) less 15/32, truncated, then its window depth (z / w x u.hi 2E's scale + offset, truncated), which libgl's `getcpos` doesn't read |
| OpenGL's | glGetError, glGet\*, glFinish, the current values, glGetLight / Material / TexGen, glGetClipPlane, glGetPolygonStipple, EXT_histogram | [re/hle-opengl.md](re/hle-opengl.md) "Readbacks (not in bt2)" |

`getcolor`'s, `getgpos`' and `getcpos`' answers above are the GEs' (CONFIRMED 2026-12-17: the code
of IRIX 6.5's `fcg_ge.u`, GE_GETCOLOR, GE_GETGPOS and GE_GETCPOS, and what venice JIT answers with
the microcode of IRIX 5.3, 6.2 and 6.5: some 560 queries put into each of click6 and shad62, and the
Onyx's demos, whose `powerflip` asks for both). The HLE's are the same, bit for bit, but for
`getcpos`' third word (up to 0x80 off in 0x7FFFFFFF, the perspective divide's last bits) and two
cases of `getcolor`:

- **Under lighting** the GEs answer the lit colour of the last normal, which they keep as the
  current colour; the HLE answers the last colour command's. An unlit vertex drawn after lighting is
  turned off, with no colour command in between, takes the lit colour on the RE (INFERRED: the same
  register) and the last command's here.
- **Colour index and red share a register** in the GEs, so after a change from colour-index to RGB
  mode the red is the last index (above 1: full) until a colour comes. The HLE keeps them apart.

Picking's hit records ([re-pick.md](re-pick.md#venice-hle-2026-11-28)), patch 0918's texture
write-backs ([re/hle-opengl.md](re/hle-opengl.md) "glTexImage2D from patch 0918: u.hi 5F") and
the kernel's DMA reads ([Reads by DMA](#reads-by-dma)) go by ODMA into the user buffer the kernel
locked and named in p.hi 11 {page list, offset, count} (`h_odmaset`), after which p.hi 12 {CPU,
5, argument} (`h_feed`) sends the PICKFEED message with a `G_ODMA_COUNT_SAVE` store as the GEs do.

#### Reads: X, IRIS GL and OpenGL

X's GetImage, IRIS GL's `lrectread` (libgl `sub_F157A44`) and OpenGL's glReadPixels
(`__glvenim_ReadPixels`) all send u.hi 87 {w, h, x, y, h - 1, w - 1} and u.hi FF, and the GL
libraries copy the answer as it comes (`bcopy` when there is no PM_STRIDE or PM_OFFSET), so the GEs'
layout is the program's. A GL context's read is its own (`gfx/hlegl.asm` `hgl_rdmode`, given to
`hx_read`):

| | IRIS GL | OpenGL |
|---|---|---|
| Where | u.hi 87's x and y plus the window's origin (p.hi 1D) | the same |
| Which buffer | u.hi A2's word 7: bank 0 or 1, -1 (`readsource(SRC_ZBUFFER)`) the depth | GL's read buffer: glReadBuffer's (u.lo F2: [re/hle-opengl.md](re/hle-opengl.md#ulo-f2-1-word-glreadbuffer)), by default BACK (the bank not on display) when double-buffered, else FRONT, as glDrawBuffer's (`gldraw_apply`) |
| A pixel | PM_SIZE's bits (u.hi 7C 5; 0x20 from libgl's setup); RGB: an ABGR word, R in bits 7:0 (GL_ABGR_EXT bytes, the read format libgl's setup asks for: u.hi 7C 0x0D 0, 0x0E 2, as X's 32-bit GetImage); colour index: the index; the depth: the 32 bits as stored; PUPDRAW, OVERDRAW and UNDERDRAW: the mode's planes, their value as an index (GUESS); `rectread` (u.hi 80): 16 bits a pixel ([re/hle-irisgl.md](re/hle-irisgl.md#uhi-80-then-uhi-ff-rectread)) | the format u.hi 7C 0x0D and 0x0E name (libGLcore `sub_DB346CC`: GL_ABGR_EXT 0, GL_RGBA 2, GL_RGB 3, GL_COLOR_INDEX 7 ..., GL_UNSIGNED_BYTE 2): RGBA bytes an RGBA word, ABGR bytes an ABGR word, colour-index bytes 8-bit indexes; every format and type gt3 reads, packed as ge.u sets the MPG's packer, GL_DEPTH_COMPONENT as GL's floats, and u.hi 86's reads through the GEs' float path, and every format in every type ([re/hle-opengl.md](re/hle-opengl.md#glreadpixels-uhi-87-86-ff)) |
| Rows | the bottom first, the top with PM_TTOB 1 | the bottom first (libGLcore sends no PM_TTOB) |

What says so:
- **The window's origin**: INFERRED from the JIT, which runs ge.u: on nt1 cut after newtoy's third
  read (`getest -r`, then `gfxview -S`), its rows 0, 1 and 2 came from raster rows -1 (off the
  screen, 4095), 0 and 1; reads spliced into nt1 and a glReadPixels spliced into bt2
  (`tools/re/splice.py`) read at their windows' origins too.
- **The bank**: ge.u puts word 7 in the raster's 0x8040, whose low bits are 0x3FF3FFEF for bank 0,
  0x...EE for bank 1 and, in a window of two buffers, 0x...ED for -1 (the reads spliced into nt1,
  `rerast --pt`; IRIX 6.2's ge.u does the same for shad's depth copies: [re-raster.md](re-raster.md)
  "Frame buffer to texture memory"): -1 is a third read source, the depth as libgl names it
  (`gl_loadbanks` sends SRC_ZBUFFER, its bank 4, as -1). The JIT's raster read bank 1 for newtoy's
  word 7 = 1 and bank 0 for 0 (the pixels' sums); for -1 its CP gives the GEs the depth
  (`raster_read_kind`: [re-raster.md](re-raster.md#depth-and-stencil-reads)), which IRIX 6.2's ge.u
  packs as stored, 32 bits (CONFIRMED from its IRIS GL read stage, 0xFFE60AD0, and offline on igl's
  Z read), as the HLE answers.
- **OpenGL's buffer**: the JIT read bt2's spliced glReadPixels (a double-buffered context, bank 1 on
  display, no glReadBuffer) from bank 0, as the HLE does.
- **The rows**: ge.u reads upwards (0x4194 = 0xC) with PM_TTOB 0 and downwards (0xD, y0 above y1)
  with PM_TTOB 1, in the JIT; X sends PM_TTOB 1 before its reads, which come top row first.
- **The formats**: libgl's and libGLcore's code (IDA, 2026-12-01); the GEs' byte order for an RGBA
  answer isn't in any trace (INFERRED from the code GL_RGBA sends).

Checked offline: the corpus above and 14 more traces (nt1, rec7-rec10, recc2, recc3, sh3, hle7,
hle8, bt1, survey9, prom, promG) replay to the same `.rast` streams through the HLE before and
after, and `tools/re/regress.py` passes. `GETEST_FAKEFB=1` gives the reads made-up pixels that say
where they are, and `tools/re/hlereads.py` reads the answers back from `GETEST_HLESEQ`'s log: every
one of nt1's 10,283 reads is explained by the state in force (X's three GetImages: bank 0, 8-bit
indexes, the top first, as before; newtoy's: the bank word 7 names, from its window's origin;
ci_mess_xor's in colour-index mode the index), and so are the spliced ones (the depth for -1,
PM_TTOB's order, PM_SIZE 8's packing, bt2's RGBA from bank 0). `gfxview -R` reads the three bands
back through `vk_read_fb` after drawing nt1's stream, the depth (source 3, new) too, under the
validation layer: equal to `-F`'s dump, the log empty. Live: nt4 ([Results live](#results-live)),
nt1's script again: newtoy's ten saved tests now hold its own drawings, afun_tex_cyl's drawing area
99.81% SGI's image (99.99% within one 8-bit step; nt1's 67.33%, its black background). Every panel
is 99.71% SGI's with the rows aligned to the screen: SGI's newtoy window sat at y 0, ours at y -1
(corrected 2026-12-02; this said "99.97% a row lower" with SGI's panel window a row lower). The
difference was the buttons' right column, which venice HLE drew from 2026-12-02
([old-style polygons](re/hle-irisgl.md#old-style-polygons-ulo-52)); after that, nt11's trace
replayed gives every panel exactly.

**X's ReadDisplay**: after u.lo C7 {6, w} (re.so's venReadDisplay reads each row five times, w = 0,
2, 4, 6, 8) the answer is pixel word w of each pixel, made as venice JIT's host reads make it, by
one routine (gfx/raster.asm `raw_word`), from the four bands `vk_read_fb`'s `RD_SRC_RAW` reads back:
colour buffers 0 and 1, the depth and the plane words
([re-raster.md](re-raster.md#what-a-host-read-gets),
[re/hle-x.md](re/hle-x.md#uhi-87-6-words-read-pixels)). Checked offline by `tools/re/regress.py`'s
"rd1 reads": tools/re/probes/rd1.txt spliced into wm1, its 32 answers on getest's made-up pixels
`hlereads.py`'s RAW rule word for word (approved by Ty).

#### Reads by DMA

A read longer than the rdata page (2,047 words in 5.3) goes through the kernel. VENICE_DMAREAD
(`venice_dmaread`, 5.3 kernel 0x8016C874) locks the user's buffer and sends p.hi 11 {page list,
offset, count}, the commands that the library gives it, u.hi 87 and u.hi FF {0xFEED} (a PIO read's
word is 0xDEADBEEF), and p.hi 12 {CPU, 5, cookie}. The caller divides a large read: libgl's
`lrectread` and `rectread` into at most 0x7F000 words of whole rows, X's `venReadImage` into at most
0x7F000 bytes; libGLcore reads the whole rectangle at once. The kernel returns the words written and
an overflow flag from the PICKFEED message's count left (the WC Save). ge.u tells the two kinds of
read apart by the open buffer, not by FF's word (5.3's ge.u, IDA): START_PICKFEED (GE 0x50,
0xFFE97BE0) keeps p.hi 11's count in the context (+ 0x6B4C), FINISH_PICKFEED (GE 0x54, 0xFFE97CB0)
and GE_INIT_CONTEXT (GE 4, in `sub_FFE9DD00`) set it to 0, and each read's set-up (GE_READPIXELS'
`sub_FFEB7C10`, GE_READRGB's `sub_FFEB7F00`, GE_RECTREAD's `sub_FFEB8A00`; GE_PIXEND and
GE_GETHISTOGRAM test it too: SGI's names, `gecmds.h`) points the ODMA at the rdata page
(`sub_FFE979A8`) only while it is 0. A read with the buffer open goes out as ODMA data into the
buffer, with no flag after it. glGetHistogramEXT's larger tables would go the same way; the HLE's
u.hi 91 doesn't (tables over 0x7FF words answer zeros:
[re/hle-opengl.md](re/hle-opengl.md#ext_histogram-and-ext_minmax)). The HLE does the same: the
bank's `pf_n` (p.hi 11 sets it, p.hi 12 and p.hi 13 clear it) sends u.hi FF's answer to `dma_read`,
which stores it as 0x60 words, the answer as `hx_read` makes it with the reading context's state, at
most the count and one more word (past the count the MPG drops each word, the first with the overrun
interrupt: [re-mpg.md](re-mpg.md)). X's reads over 2,047 words take the same path with X's state
(none is in the traces).

newtoy's CRC pass reads the screen after each test's save in three pieces, rows 0-405, 406-811 and
812-1023 of its window, at 32 bits a pixel (PM_SIZE 0x20: ABGR, or the index in colour-index mode):
519,680 words into a count of 519,680, then 271,360 into 271,360. In nt2f (venice JIT, 2026-12-01)
the GEs sent exactly that many packer inputs in each of the 30 pieces (four 8-bit fields each, one
word) and no store the host sees (no rdata set-up, no flag). Checked offline (2026-12-02): nt2f
replayed through the HLE with `GETEST_FAKEFB=1` answers each piece with the count's words, and
`tools/re/hlereads.py` explains every answer by the state in force (the bank u.hi A2's word 7 names,
from the window's origin (0, -1), the bottom row first; "DMA" on its line). `tools/re/hlempg.py`
against nt2f's GEs: every command's host stores are the GEs' (the DMA reads' pixels counted apart:
13,107,200 words, ten screens), the DG2 writes the same. All 43 recorded traces replay to the same
`.rast`, log and HLE stores as before, but for the DMA reads of the ten newtoy runs with a CRC pass.

Live in nt11 (2026-12-02, [Results live](#results-live)): newtoy's CRC lines print CRCs. Its CRC
is its own, not the RMs' (the 6.2 diags' newtoy in IDA: `compute_crc`, 0x408C18): one `lrectread`
of its window, 1280 x 1024 (the three pieces above), then, from 0, for each word crc = rotl(crc ^
(word & 0x7FFFFFFF), 1). The expected value is a hex number it reads for the test from the gold
directory (`load_macro`: crc_dir/NAME, `%x`; `crc_save` writes them), so a test passes only when
every pixel's low 31 bits are the hardware's, alpha's low 7 bits included. In nt11's trace each
test's three reads carry exactly their counts' words, those words are the test's save rows' pixels,
and their CRC is the one newtoy printed, all ten (`tools/re/ntcrc.py TRACE LOG`): the buffer got
every word the HLE sent, in order. The PICKFEED message the HLE sends after each read (p.hi 12)
is ODMA too: 2 words into a count of 1,021, at 0x543FF4 in nt11.

Not yet:
- **u.hi 86** (`cp_lrectread_f`, 8 words) from IRIS GL, which libgl sends instead of u.hi 87 in
  some pixel modes (`sub_F157A44`: when its `wstate[0x1D9]` is 9, `wstate[0x258]` or `[0x238]` is
  set, or for some read formats): answered as that context's u.hi 87 would be, its pixel mode's
  words, not the float path's (in no trace). OpenGL's u.hi 86 is carried out (gt3
  sends it: [re/hle-opengl.md](re/hle-opengl.md#glreadpixels-uhi-87-86-ff)).
- **Column 1280**: SGI's gold images for newtoy's tests show the hardware returning row 0's pixels
  for row 1024 (its window sat at y 0 there; by the same wrap our sessions' first row, -1, is row
  1023: INFERRED). The HLE does that below the screen and 2026-12-02 above it
  (`hx_read`: a row off the screen is row y mod 1024, or mod 2048 on a higher screen, a GUESS; the
  JIT's model still gives 0: [re-raster.md](re-raster.md) "The readback path"). But column 1280
  isn't simply column 0 (it is in 7 of the 10 images), and the HLE answers 0 there, as the JIT's
  model does.
- PM_OFFSET and PM_STRIDE. (OpenGL's other formats and types are carried out, and
  glReadBuffer, u.lo F2:
  [re/hle-opengl.md](re/hle-opengl.md#glreadpixels-uhi-87-86-ff).)

## The Onyx's RealityEngine2

On the Onyx ([ip19.md](ip19.md#the-graphics-adapter)) the HLE is the default as on
the other machines, and the PROM's and the kernel's text stays on venice JIT. IRIX 6.5's `fcg_cp.u`
and `fcg_ge.u` are built from the sources of the Crimson's microcode: every command means the same,
so what draws (`gfx/hlex.asm`, `gfx/hlegl.asm` and the GL pipeline) is shared without a change. What
differs is all in `gfx/hle.asm`, behind `g_fcg`. CONFIRMED from the two microcodes' listings and
from what their GEs stored in the Onyx's recordings, unless marked.

- **The commands' numbers.** The FCG takes a command's length from its number's low 6 bits
  ([ip19.md](ip19.md#commands)), so SGI gave the commands new numbers.
  [gfx/hlefcg.inc](../gfx/hlefcg.inc) pairs 472 of them with the Crimson's, 450 by the handlers'
  code (CONFIRMED) and 20 by their place in the source (INFERRED). `hle_tag` turns a number into the
  Crimson's as the command is decoded; everything after that, and every page about the commands
  ([re/hle-x.md](re/hle-x.md), [re/hle-irisgl.md](re/hle-irisgl.md),
  [re/hle-opengl.md](re/hle-opengl.md)), knows it by that one. The log and `GETEST_HLESEQ` give the
  number on the pipe. Three commands are the RealityEngine2's alone, the kernel's resync after a
  context save (0x399, 0x3C1, 0x3CB), and draw nothing.
- **The lengths** are the Crimson's but for a few (`fcg_words`). There is no p.hi FC: a stream's
  data, a texture's or a cursor glyph's, are more words of the command itself.
- **The GEs' registers** towards the host have other numbers: the VC bus 0x40 and 0x41, the
  message's interrupt 0x6F ([ip19.md](ip19.md#the-microcode-and-the-board)).
- **Memory** is reached by I/O addresses, so a transfer is an address (0x61) and a count (0x63)
  where the Crimson's has a page list, an offset and a count (`odma_to`).
- **A message** to the kernel goes into kmap's page: the code, the arguments, then the words 1 to 7,
  which fill the burst up (INFERRED: what they are for). Its interrupt is 0x4000 | destination << 7
  | kmap's level, where the destination is the first word's low 7 bits of the command that asked
  (p.hi 0A, 12), or kmap's. An activation ends with message 10, IDMA, which IRIX waits for;
  the Crimson's GEs send none.
- **A context switch** can cut any user command at any word, a texture or an image too, and only
  p.hi 15 does it. That command's words are the FCG's state (7 words), then what the FCG still held,
  a pair for each word: the GEs send them on to the kernel's page (`h_lsave`, `h_idmacnt`), and
  the kernel stores them again when the context comes back. p.hi FD {PC, RESTART} then puts the
  interrupted command in progress again (`h_resume`). The light context is 0x3ED and 156 words, as
  on the Crimson all the CP's own state, for which the HLE writes zeros. While a program has a
  feedback or selection buffer open, its place goes there too: the GEs' as 33-word blocks before the
  0x3ED, the HLE's in the 156 words ([An open buffer over a switch](#an-open-buffer-over-a-switch)). Its
  restore ends with the message IDMA, as the GEs' does.

**A recording made with the HLE** holds those zeros, so the CP model that replays it has `RGBMODE` 0
after the first switch, and takes one word of glColor4ub where the FCG sent four. `hleseq.py` and
`hlempg.py` need a recording made with `--jit` ([Checks](#checks)).

### What was checked

2026-12-17, with IRIX 6.5.22, without the graphics card (in a window since 2026-12-20: lo1 and lo3
in [Results live](#results-live)):

- **The commands** are the CP model's (`hleseq.py`), none unknown and none cut short: gr5 (the login
  and the desktop, 39,084 commands), n8_p1 (the second pipe's, 12,858), n8 (atlantis on two pipes
  with 8 CPUs, 4,305,273), s1 (three programs at once, 17,753,668), dm1j (twelve demos one after
  another, 19,988,440) and dm2j (twenty more, 16,162,952, 255 of them interrupted by a switch).
- **The stores to the host** are the GEs' (`hlempg.py`) but for the differences the Crimson has too:
  the last bits of a matrix that a program reads back; glGet's answer, whose count and unused words
  the HLE writes as 0 (libGLcore takes the count from its own table); a context saved with a
  feedback buffer open (each keeps the buffer's place in its own way: [An open buffer over
  a switch](#an-open-buffer-over-a-switch)); and two in the texels of RGB textures
  ([Known differences](#known-differences-from-the-jit)). Every store to the display board is the
  same.
- **Context switches**, put in where there were none: `tools/re/hleswitch.py` takes an Onyx's
  recording, stops every kind of user command in the middle of its words with the whole sequence
  IRIX sends, brings the context back, and compares the HLE's commands, host stores and draw records
  with the undisturbed replay's. The same on gr3, gr5, n8 and n8_p1 (up to 413 switches a recording,
  48 kinds of commands). Of seven mistakes planted in that code it notices six; the seventh changes
  nothing on an Onyx.
- **Live** with `--no-display`: the login, the desktop and 35 of `/usr/demos`' programs, with 1 and
  8 CPUs, with three programs at once (3,031 activations) and on two pipes, with no command unknown.
  With four RM5s, seven of them one after another: 16,591,401 commands, one unknown, with which i3dm
  asks for round multisampled points (carried out:
  [re/hle-irisgl.md](re/hle-irisgl.md#uhi-07-1-word-round-multisampled-points)).
- **IRIS GL's `readpixels`, `readRGB` and `getscrbox`**: igl's cells for them, with `--no-display`,
  print the same with venice HLE and with venice JIT, as on the other two machines
  ([re-tests.md](re-tests.md#igls-reads)), and probes rp3, sb3 and cp3 show no difference on the
  RealityEngine2's microcode, nor does ip3 for `pixelmap`.
- **The other machines**, with the same build, also with `--no-display`: IRIX 5.3 on the 4D/480 and
  IRIX 6.2 on the Crimson through the login, the desktop, files dropped on it, ten and eleven of the
  demos and the shutdown, with no command unknown.

## The renderer

### X's 2D drawing: the JIT's own draw records

The X server draws rectangles, spans, lines, glyphs, images and copies, with window IDs, clip IDs,
popup planes, colour index and the like. The JIT's raster stage already turns exactly those into
draw records (`gfx.inc` `draw_t`: Fill, Edge, Image, Snap) that `raster.comp` draws on the frame
buffer with the RE's per-pixel rules. So for X the HLE makes those records itself, from the X
server's commands, and puts them in the same draw list (`raster.asm` `raster_put`, through
`hle_put`): no CP, no GE, no Triangle Bus, and no new GPU code, and X's pixels are the JIT's. The 3D
pipeline is for GL, where the vertex work is. Offline, getest writes the HLE's records into a
`.rast` stream (record kind 0x0C) and gfxview draws them, so the HLE's frame can be compared byte
for byte, plane by plane, with the JIT's frame of the same trace. [re/hle-x.md](re/hle-x.md) has the
records each command makes.

### GL draws

A GL draw is a draw-list record (`gfx.inc` `DRAW_GL`) that `gfx/hlegl.asm` builds and `hle_put` puts
in the draw list: a header (the vertices, the primitive, the stride, the flags, the scissor, the
viewport, the depth and alpha tests, the window-ID test, the draw buffer, the depth's scale and
offset, blending), then in the entries after it the matrix (the projection times the viewing matrix,
or the single matrix), the vertices in object coordinates with their colours (and normals and
texture coordinates when lit or textured), and the blocks its flags name: lighting (74 words and 24
a light), texture (25), pattern (32), fragment (the stencil, the colour mask, `displacepolygon` and
OpenGL's polygon offset: 7), fog (12) and clip planes (25). `gfx.inc` has the layout word by word.

- **The CPU side** (`gfx/hlegl.asm`): the GL state, a copy a GE state bank; a primitive's
  vertices assembled as they come (polygons as the GEs split them, tmeshes with SWAPTMESH, quad
  strips, lines and closed lines into segments, points), flat shading's colour put on the
  vertices, texgen and the evaluated surfaces computed per vertex. A record goes out when its
  primitives have ended and another kind of command comes
  ([Primitives that follow each other](#primitives-that-follow-each-other)), when it is full (the
  primitive goes on in the next), or at a bank switch.
- **The pipeline** (`gfx/vk.asm`): `gl_caps` finds fragmentStoresAndAtomics,
  `VK_EXT_fragment_shader_interlock` with the sample-ordered interlock, large points and
  `VK_EXT_sample_locations`, and the device is made with them (without the first two `b2r` goes over
  to venice JIT by itself: [re-renderer.md](re-renderer.md#vulkan-objects)); `gl_pipes` makes the
  pipelines: everything but a plain point is drawn as triangles, by one of three
  ([re-renderer.md](re-renderer.md#specialized-pipelines)), and so in the multisampled passes
  ([Multisampling](#multisampling)). They have no vertex input, the viewport, scissor and culling
  dynamic (the device culls triangles, gl.frag the rest by the same rule), and a render pass with no
  attachments over a framebuffer the screen's size; one push constant word, the record's place.
  `vk_draw` cuts its compute batches at a GL record, and `gl_run` draws the run of GL records in
  render passes between full barriers, a new one where a record needs another kind of pass
  (`gl_pass`), checking first that everything a record names lies inside it. What a record needs set
  (the pipeline, the scissor, the culling, the samples' places) is set where it differs from the
  record before's.
- **gl.vert** reads its vertex and the matrix from the draw buffer by index (no vertex buffers),
  maps NDC to raster pixels the RE's way over a whole-screen Vulkan viewport (x and y aren't
  clipped to the viewport), puts the vertex on the RE's 1/16-pixel grid (IRIS GL's or OpenGL's),
  lights it (two-sided; the GEs' integer exponents, the powers pow), rounds RGB to the GEs' 12-bit
  channels (floor(c x 4095 + 1/2048), `precise`), and passes the colours `noperspective`
  (INFERRED: the RE's raster takes a triangle's colour slopes from the GEs), the texture
  coordinates with q for a divide a pixel at a time, the fog's eye z and the clip planes'
  distances.
- **gl.frag** does the RE's per-pixel work on `fb` itself inside the interlock: culling, the clip
  planes, the pattern, texturing with raster.comp's own filters (`tex.glsl`) and environments, fog,
  the alpha test, the clip-ID test, the stencil and depth tests on the depth band, blending with
  raster.comp's arithmetic, the colour mask, the draw buffers (0, 1, both or none) and the plane
  draws (the popup planes, the overlay's banks, the underlay: the plane words' band, under the plane
  mask and the logic op); an RGB write's alpha goes to the alpha planes, the
  colour buffer's A, through blending's alpha lane, the logic op and the mask's A lane, and
  DST_ALPHA reads them ([re-raster.md](re-raster.md#destination-alpha)). Its
  tests, blending, logic op, masks and plane draws are `frag.glsl`'s functions, which raster.comp
  includes as well.
- **Ties** (2026-12-02): a pixel centre on an edge two triangles share goes to one of them, by a
  rule Vulkan leaves to the device. NVIDIA's gives it to the triangle towards +x of the edge, or
  towards +y on a level edge, in framebuffer coordinates; the reference model gives it to the one
  towards -x, or -y on a level edge, in raster coordinates ([re-raster.md](re-raster.md) "Fill from
  the edge functions", a GUESS for the RE). So the pass's framebuffer is the screen turned half a
  turn: gl.vert negates clip x and y, gl.frag takes raster pixel (w - 1 - x, h - 1 - y), `gl_run`
  turns the scissor, and the device's rule is the model's. Every GL draw is turned alike (the
  interlock orders a pixel's fragments only within one framebuffer pixel); the winding and the 2 x 2
  quads' pairs are kept, the derivatives change sign only. The rule decides the 1/16 grid's ties.
  `subpixel(FALSE)` has none on the RE, whose GEs put each vertex a hair below and left of its pixel
  centre (re/hle-irisgl.md "The vertex grid"): gl.vert moves triangles' and points' vertices and
  lines' bands' corners 1/256 pixel so, the least the device resolves (the GEs' hair is 1/1024,
  which smooth and multisampled shapes have, as gl.frag works their edges out itself; so a centre
  within 1/256 of a plain shape's long edge can go the other way). Each part measured alone, every
  validation log empty:

  | | the turn | the hair on points and bands |
  |---|---|---|
  | dm1 against the JIT (pixels 16 / 4095 or more off, buffer 0 / 1) | ant 6 / 4 -> 6 / 2, bz 0 / 13 -> 0 / 11 (a small shape's edge pixels) | newton 4 / 4 -> 0 / 0 (a line's step at two of the room's corners; blast's buffer 1, newton's frame, 2 -> 0), bongo 1,201 / 1,202 -> 1,184 / 1,184, xcol and seahaven 0 / 774 -> 0 / 761 |
  | The corpus against the JIT | click6 449 -> 438 (12 pixels nearer, 1 further), shadow62 14,872 -> 14,866, ideas3 1,612 -> 1,611; ep4 18 -> 20 (one pixel pair), ideas1 11,926 -> 11,928 (a tie pixel each way, one rounding over the step) | unchanged |
  | newtoy against SGI's images (pixels more than 16 / 255 off) | ci_mess_xor 31 -> 30 (3 tie pixels now SGI's), pat_grid 742 -> 740, round_pnts 4,052 -> 4,038 (a smooth point's square with its top side through row 8's centres: SGI draws the row, 21 pixels from about 40 off to within 1), fat_tex_stip_line 3,803 -> 3,791 | fat_tex_stip_line 4,118 -> 3,803 (and 5 to 16 off 4,404 -> 4,282) |
  | What it costs | the colours' interpolation rounds differently: fat_tex_stip_line 499 fewer pixels exactly SGI's, nearly all within one 8-bit step | fat_tex_stip_line's interpolation moved with its bands (about 700 more pixels 2 to 4 steps off) |

  newtoy's xor_mess keeps 30 pixels off SGI's (the JIT 1): not ties. A vertex of its record 183
  lands 3.4e-5 pixel past a 1/16 grid line (window x 704.375034, 16 x = 11270.0005) in exact
  arithmetic and in the HLE's float32, so the HLE's grid puts it at 704.40625, where the GEs'
  arithmetic (the JIT's decode) gives 704.34375. Matching such vertices needs ge.u's own vertex
  arithmetic (the matrices' order, `frcp` and its Newton steps, the viewport's scale and offset),
  not done.
- **Clears, pixel rows, text, bitmaps and the accumulation buffer** are compute records in the
  same draw list, in order with the GL records: a clear is a Fill; `writeRGB`, `writepixels` and
  `lrectwrite` are Image records; characters and glyph bitmaps are Edge records with the glyph
  flag (`glyph_draw`, as X's glyphs); `acbuf` is the JIT's accumulation record ([The accumulation
  buffer](#the-accumulation-buffer)).
- **Textures**: the HLE keeps no texture memory of its own. A download (u.hi 5E, its data in the
  p.hi FC {1}s after it; patch 0918's u.hi 5F, on IRIX 5.3 also with its data in FC {1}s:
  [re/hle-opengl.md](re/hle-opengl.md) "glTexImage2D from patch 0918: u.hi 5F") goes into the JIT's
  (`raster_tex_words`); a record's texture block names the texture by the raster registers u.lo 6D
  gives, and `raster_gl_tex` finds or decodes it (`tex_find`, `tex_decode`) as the record enters the
  draw list; gl.frag filters it with the functions raster.comp uses (`tex.glsl`). The copies into
  texture memory (u.hi 60, then u.hi FF: shad's depth, OpenGL's glCopyTexSubImage2DEXT and IRIS GL's
  `fbsubtexload` of a colour buffer) are made by the raster stage as it makes venice JIT's, placed
  as ge.u places them (`raster_gl_tcopy`, `tcopy.comp`; re-raster.md "Colour copies"), in order with
  the draws.
- **Offline**, `getest -r` writes the records into the `.rast` stream (0x0C groups, their count
  24 bits), the texture words as 0x0B groups and the copies into texture memory as 0x07 groups
  (a `tcb_t`), and gfxview draws them through the same
  code.

### Primitives that follow each other

Neighbouring primitives share a record. A record is a draw of its own for the graphics card, with a
header, a matrix and its blocks, and a game's walls, models and text are thousands of primitives of
3 to 10 vertices between two changes of state. The recording of one game's two scenes has 19.1
million triangles and lines in 6.75 million primitives, and makes 300,508 records of them: some
1,240 a frame instead of 27,900.

- **What joins**: at END (`hgl_end_r`) filled triangles, lines without a stipple and points stay in the
  record (`rec_held` counts their vertices), and the next primitive's vertices go after them when it
  draws the same kind. A colour, a normal or a texture coordinate between two primitives changes
  nothing that the record has once: they are the vertices' own, and under `lmcolor` or
  `GL_COLOR_MATERIAL` gl.vert takes the material's colour from the vertex.
- **What sends them out** (`rec_split`): any command that isn't a primitive's own, before it is
  carried out (`hgl_settle`), a full record, and the end of the entries that the pipe's thread has.
  A primitive that is still open then stays, as if it had begun with an empty record. So everything in
  a record is drawn in one state, the one it would have had alone.
- **What never joins**: stippled lines (the record's block counts each segment's pixels),
  `polymode`'s and `glPolygonMode`'s edges and vertices, characters, old-style polygons' outlines,
  `move` and `draw`, and everything in feedback and select mode.
- **Their order** is kept on the graphics card: gl.frag's interlock is ordered by primitive inside
  a draw as it is from draw to draw.
- **Only the pipe's thread joins**, and how many depends on how much it finds in the ring. A pipe
  without its thread takes the stores one by one, and each primitive has its record.

A vertex command of a run is also made in one go (`vertex_r`): what its colour, its normal and its
texture coordinate need of the state is looked up once (`vx_look`) and kept until `hgl_settle`.

**How it is checked**, without the graphics card: `build/primhash.exe` takes the records of a replay
apart and hashes each primitive with its state, in order, and
[tools/re/joinchk.py](../tools/re/joinchk.py) compares a trace's hash joined with its hash one record a
primitive (`GETEST_ONE=1`). On 2026-12-20 they were equal for 37 traces, and for 1,000 random streams
of primitives and state commands in recorded programs' contexts; 440 of an earlier set were equal to
the code before it too. Twenty deliberate mistakes are each caught, 19 by the ordinary streams and
one by `--wild`'s, which change states inside long primitives. (The first set of streams had let nine
of them through: a texture has to be on, with a matrix of its own, and only vertices of one word fill
a record within a run of 1,024 stores.) Through the renderer against a stand-in Vulkan driver, ten
traces drew as many vertices joined as not. The streams also found three older faults, all
of them in what no recorded program does: a state changed inside a long primitive could tear a
triangle in two where its record ended, or have a stippled line's counts read from past their table,
and a context switch just before the END of a polygon drawn as edges ended the emulator. All three are
fixed.

On the graphics card, under the validation layer, the code before this (a record a primitive, and
the textures decoded again after each change) and this one drew 166 frames of 36 recordings and 10
of a game's the same, every plane of the frame buffer equal, and regress.py's 273 checks passed
(2026-12-20).

### Smooth lines, points and polygons

IRIS GL's `linesmooth` (u.hi 59, `hgl_linesmooth`) and OpenGL's LINE_SMOOTH with its hint (u.lo 98 /
99 {0x0B20}, u.lo BF {0x0C52}: `lsm_gl`) set the context's mode as ge.u takes it (1 the box filter,
any other non-zero value the smoother). Lines drawn with it on go into records of kind 5
([re-raster.md](re-raster.md#antialiasing) has the RE's side, CONFIRMED from ge.u and by injection,
the coverage by the hardware's frames):
- **The smooth block** (`sm_block`, last after the clip planes', 17 words): S, the band's half
  width, and the 64 coverages, computed on the CPU exactly as ge.u computes the table it loads
  (its single and double steps; smoothinject.py checks the records against the GEs' tables).
- **gl.vert** (`smooth_line`): each segment is six vertices, two triangles over the RE's band, S
  pixels to each side and half a pixel past each end, built from both of its vertices (each run
  through the whole vertex stage), after clipping the segment (`cut`) and putting its ends on the
  RE's grid; the depth and the colours carried on past the ends linearly in the screen, the other
  varyings in clip space; `msa` the segment's ends as the GEs place them. They are drawn by the
  triangles' pipelines.
- **gl.frag** takes a pixel's distance from the line and from its ends out of `msa`, as one that is
  interpolated is off by the corners' rounding, and has the coverage by the RE's rules
  ([re-raster.md](re-raster.md#antialiasing)): the table's entry, by the GEs' slopes where the
  distance is exactly on an entry's edge, and the fade at the ends. In RGB it scales the alpha,
  before the alpha test and the blending; in colour index it becomes the index's low four bits.
- **Points** (kind 6): IRIS GL's `pntsmooth` (u.hi 5A, `hgl_pntsmooth`) and OpenGL's POINT_SMOOTH
  with its hint (u.lo 98 / 99 {0x0B10}, u.lo BF {0x0C51}) the same way. The smooth block's table is
  ge.u's point table (the 48 words outside the line table's quarter, dense), and gl.vert
  (`smooth_point`) draws each point as the RE's square, S pixels to each side of its vertex on the
  RE's grid, six vertices, `msa` its middle. gl.frag takes entry (min(16 |x| / S, 15), min(16 |y| /
  S, 15)) for the offset (x, y) from it, swapped out of the line table's quarter as the JIT's raster
  does. A point outside the near or far plane isn't drawn (GL clips a point whole). Under IRIS GL's
  `subpixel(FALSE)` the middle is the pixel's centre less 1/1024 pixel each way (E1 = 2^-11 at the
  start row, slope 1/2, in gt5's igl `smooth`, `pntsize(3)`), so the pixels 2 left and below are
  inside the square at the table's last entry, those 2 right and above outside, and 1 left takes
  entry 7, 1 right entry 8.
- **Polygons** (kind 7, no block): IRIS GL's `polysmooth` (u.hi 5B, `hgl_polysmooth`) and OpenGL's
  POLYGON_SMOOTH (u.lo 98 / 99 {0x0B41}; its hint, u.lo BF {0x0C53}, kept for glGet and changing
  nothing, as on the GEs) put triangles (not polymode's edges or vertices) into kind-7 records, RGB
  or colour index. gl.vert (`smooth_tri`) reads all three of a triangle's vertices at each corner
  and grows the triangle so that every pixel with one of the RE's 64 samples inside it has its
  middle inside the grown one: each edge moved out by 9/16 (|nx| + |ny|) along its unit normal, the
  corners where the moved edges meet, the varyings carried on past the edges as a smooth line's are.
  It hands gl.frag the vertices as the GEs place them in 1/1024 pixels (`pta`, `ptb`, flat integers)
  and the winding; gl.frag (`tri_cover`) counts the samples inside, exactly, with a plain triangle's
  tie rule (the JIT's raster.c `tri_cover` from the GEs' edges), draws nothing where none is, and
  scales the alpha by count / 64 after the texel's, before the alpha test and the blending. A
  triangle with a vertex at or behind the eye, more than 65,536 pixels out, or a corner sharper than
  about 0.006 degrees is drawn plain (every pixel 64); one with no area isn't drawn. No new Vulkan
  feature (64-bit integers, which the JIT's raster.comp already needs).
- **Not smoothed**: anything in a window with samples, where SGI's microcode leaves the edges to the
  samples: smoothing then only keeps a width or size from being rounded (OpenGL;
  [Multisampling](#multisampling)). And lines and points in the overlay, underlay and popup planes,
  whose indexes have no four bits for a coverage (OPEN: venice JIT draws the whole band).
- **Checked** against venice JIT by injected probes: OpenGL's and IRIS GL's lines and points of many
  widths (ln1, and among polygons' edges and corners py1 and py2: 39 of 13,946 pixels and 107 of
  79,352 are a display step or more apart), and in colour-index windows (sx1 and sx2: 10 and 31
  indexes one step apart).
- **Checked offline, polygons** (2026-12-01, under the validation layer, logs empty): smooth
  polygons (smoothinject.py's four, IRIS GL's PYSM_ON) where the two modes' frames agree before the
  splice, all but 3 of 27,046 pixels the same, those a sample apart at most (the HLE counts from the
  vertices, the JIT's raster from the GEs' fixed-point edges); bt2 with OpenGL's POLYGON_SMOOTH
  under each hint, spliced after its end: within 16 / 4095 everywhere, bt2's usual difference.
  smoothinject.py checks the kinds (IRIS GL's and OpenGL's records).
- **Live** (aa2, [Results live](#results-live)): powerflip's wireframe demos draw with `linesmooth`
  on, and draw antialiased. nt1: newtoy's round_pnts and tex_loop_blnd_2 draw smooth points (and
  lines); round_pnts' points' edges are the RealityEngine's own within a step (re-raster.md
  "Antialiasing"). Polygons haven't run live (no program seen smooths them).

### Polygon modes

glPolygonMode and IRIS GL's `polymode` draw surfaces as their edges (LINE) or corners (POINT);
HOLLOW is IRIS GL's alone. What SGI's microcode does in both libraries is CONFIRMED by injection
into IRIX 6.2's (2027-01-01, venice JIT's pixels: probes py1, py2 and, in multisampled windows, py3
on 6.5.22's and py4). What belongs to one library is in its document:
[OpenGL's](re/hle-opengl.md#glpolygonmode-ulo-9d), [IRIS
GL's](re/hle-irisgl.md#primitives-ulo-01-06-begin-ulo-08-end-ulo-09-swaptmesh).

- **A surface is clipped first**, by the near and the far plane and the program's clip planes, and
  what is left is outlined: the cut is an edge and its ends are corners like the others. The edges
  between a polygon's own triangles, a fan's diagonals and a quad's split, stay hidden.
- **A corner is drawn where the edge that begins there is shown.** So each corner of a polygon comes
  once, into however many triangles it falls, and one more where a plane crosses a hidden diagonal.
- **Culling** is the filled triangle's. One that is seen edge-on, with no area, counts as a
  counter-clockwise one. Lines and points of their own are never culled.
- **Under two-sided lighting** the edges and corners of a triangle that faces away have the back's
  colours (OpenGL's; IRIS GL's INFERRED). glFrontFace says which way that is, for filled ones too.
- **They are lines and points** in all the rest: of the current width or size, smooth where those
  are ([above](#smooth-lines-points-and-polygons)), covering samples in a multisampled window
  ([below](#multisampling)), and stippled, with a count of their own
  ([re-raster.md](re-raster.md#line-stipple)).

**HLE:** gl.vert does all of it. `bgn` puts a surface's triangles into a record whose kind is
GL_K_POLY and a line's or a point's (`rk_kind`), with a mask in each triangle's first vertex
(`emask`): the edges that aren't shown, and the corners that another triangle draws. Of each
triangle the card draws five pieces, or eleven under the program's clip planes, as many corners as
the clipped one can have. `pm_face` culls and chooses the colours, `cut` clips, as it does lines and
points, and a piece is then the line or the point that the kind says; `pm_count` has the stipple's
count. So the device needs neither wide lines nor polygon modes of its own.

What stays different from venice JIT:
- OpenGL's polygons of 7 corners and more under POINT. Which of their corners the GEs draw twice
  changes with what was drawn before, as flags left over from it decide. venice HLE draws each once.
- The dashes of a stippled strip or loop after a clip plane's cut: the GEs count no pixel that is
  clipped away, where `ls_seg` counts the whole segment. Only where the dashes begin differs.
- Single pixels: an edge's first one where the vertex's channel is full, which wraps to 0 in the JIT
  ([re-raster.md](re-raster.md#edge-primitives-fragments)), and a sample of a pixel where an edge
  ends exactly on it.

### Multisampling

Live in vl7 and vl8 ([Results live](#results-live); vl6 stopped before the multisample programs).
One RM multisamples only with medium and large pixels ([re-raster.md](re-raster.md#multisampling)):
at 640x480_60 IRIX 6.2 gives atlantis an 8-sample 12-bit visual and ideas_ogl a 16-sample RGB 8/8/8
one. Venice HLE draws a multisampled context's records into the samples by both raster models' rules
(raster.comp `frag`, raster.c `ms_px`; each rule's label is re-raster.md's), in the store venice
JIT's raster uses (vk.asm's `mss_buf`, binding 6, sized from the video format by
[vof.asm](../gfx/vof.asm) `vof_set`).

- **The state** ([hlegl.asm](../gfx/hlegl.asm) `hgl_ms`, `hgl_mspat`, `hgl_mslay`, `hgl_glsmask`,
  `hgl_glcfg`, `glcap`), per context, is what the GEs turn into the raster's multisample registers:
  - IRIS GL: u.hi 44 (on, the coverage, msalpha, msmask, the samples), u.hi 45 (the samples'
    places) and u.hi 4F's layout (12-bit or RGB 8/8/8 samples).
  - OpenGL: IRIX 6.2's u.lo BD (the samples and 12-bit colour). ge.u's GE_OPENGL_CONFIG sets
    multisampling up from it as u.hi 44 would (CONFIRMED from its code).
  - OpenGL also: u.hi 45, glSampleMaskSGIS (u.lo 97) and the enables 0x809D-0x80A0.
    MULTISAMPLE_SGIS is on by default, and glGet returns them.
- **Which records** (`ms_on`): those of an RGB context in NORMALDRAW with multisampling on and 4, 8
  or 16 samples, no more than the store holds. 1280 x 1024 has none on one RM (eight samples on
  two RMs, 16 on four: `--rms`, `GETEST_RMS`). Each such record carries the multisample block
  ([gfx.inc](../gfx/gfx.inc): [7] bit 29, 17 words). The block holds raster.asm's DRAW_MSST words
  as the GEs would set them: the samples' places, the store's size, the alpha-to-mask table, the
  sample masks, alpha to one and RGB 8/8/8. Under IRIS GL's centre point
  (u.hi 44's coverage 2) and OpenGL's MULTISAMPLE_SGIS off, every place is 0, the pixel's middle
  ([re-raster.md](re-raster.md#multisampling)), and under OpenGL
  there is then no table, masks or alpha to one. Such records still write every sample, as the GEs'
  do, so the samples never go stale.
- **Coverage** ([gl.vert](../gfx/shaders/gl.vert), [gl.frag](../gfx/shaders/gl.frag)):
  - A triangle (kind 0) is grown as a smooth polygon is (`smooth_tri`). It covers the samples
    inside it, each tested at its place by the plain triangle's tie rule.
  - A line (kind 11) is the GEs' true rectangle, its width wide, from end to end (`ms_line`), as the
    models draw it (CONFIRMED for the GEs by injection: re-raster.md).
  - A point (kind 12) is the square of side its size, or [round](re-raster.md#round-points)
    (`ms_point`).
  - Polygon modes' edges and corners are such lines and points.
  - A user clip plane takes the samples behind it, by its distance at each one's place
    (`clip_mask`).
  - Lines and points cover the samples inside them, each pair of edges half-open (GUESS, as the
    models' bands).
  - Glyphs cover every sample of a pixel they draw, as in the models under COVGCtl's fields 0 and 1.
  - Nothing is smooth besides: a smooth line, point or polygon is a multisampled one.
- **The fragment** (gl.frag), in order:
  1. The sample mask and the alpha-to-mask entry are ANDed into the covered samples, and alpha to
     one applies.
  2. The colour, the texel and the fog are the pixel centre's, the colour clamped where the centre is
     outside the primitive ([a known difference](#known-differences-from-the-jit)).
  3. Each covered sample's stencil and depth are tested on their own. Its depth is the plane at its
     place, from dFdx and dFdy of the window depth, negated: the framebuffer is the screen turned
     half a turn.
  4. A tagged pixel's samples first take the draw bank's colour.
  5. Blending, the logic op and the colour mask apply to each sample that passed. RGB 8/8/8's
     samples keep 8 bits a channel and alpha 4095.
  6. The samples' average, truncated, goes into the draw buffer (each of them under
     FRONT_AND_BACK).
- **The tag:** in a multisampled context a clear or another single-sampled write tags its pixels
  (`clipt`'s [18] bit 16; raster.comp's `put`, gl.frag). Their samples take the buffer's colour at
  the next multisampled fragment, the models' rule. A clear also writes the samples' depth and
  stencil (`ms_clear`: a DRAW_MSFILL, the stencil's 8 bits through its mask in raster.comp's
  `ms_fill`).
- **`glTagSampleBufferSGIX`** (u.lo 85 {7, 0, 0}, IRIS GL's `gl_ms_init_pixels` too): SGI's quick
  clear for programs that cover every pixel in every frame, as Performer's viewer does. Each sample
  is tagged, and depth tests against it pass until a colour is written into it
  ([re-raster.md](re-raster.md#multisampling)). venice HLE has no tag a sample, as testing it would
  cost every multisampled fragment. It makes the samples' depth the farthest instead, over the
  scissor (`hgl_clear`'s `.tags`, `ms_clear`), or the nearest under GREATER and GEQUAL; no colour or
  stencil is touched, and nothing is done without samples. Where a program keeps SGI's rule and
  covers every sample the picture is the same. Where it doesn't, two things differ:
  - a pixel covered in part is averaged at once, its old samples with the new; the hardware leaves
    the buffer's colour until the rest is covered;
  - a colour clear after the command doesn't bring the stored depths back.

  regress.py's "ms tags" has both cases among its twelve. On the graphics card (2026-12-22, the
  validation log empty) "ms tags" passes, and the viewer's town on two pipes, before the 60th such
  command, has each thing once, as raster.c's has. Of a colour buffer's 1,310,720 pixels 4,309 to
  30,367 are 16 / 4095 or more from raster.c's, at texels' and polygons' edges, most of them by one
  8-bit step. The largest group further off (862 pixels, by 9 or 10 steps) is one row at the foot of
  a wall, a tie of depths and not the tags' doing: one of the eight samples is about 1/1000 pixel
  from the line where the wall meets the pavement. raster.c's depths there are 1,990 of 2^31 apart
  and give the sample to the pavement; venice HLE's give it to the wall.
- **Outside the store:** a pixel there is drawn single-sampled where the primitive covers its
  middle.
- **The passes of N samples a pixel** (2026-12-11, [perf-ledger.md](perf-ledger.md) section 20).
  Drawn a fragment a pixel, as above, the interlock holds each fragment until those before it at
  its pixel are done, and two triangles that share an edge, grown, both have fragments at every
  pixel along it: vl12's GL pass took 6.3 s of the GPU's time. So `gl_run` draws a multisampled
  RGB record of triangles, lines' rectangles or points' squares (kinds 0, 11 and 12) whose
  scissor lies in the store in a render pass of the record's N samples a pixel (`gl_pass`), where
  the device has them:
  - The device rasterizes the RE's samples at their places (`VK_EXT_sample_locations`, set between
    draws: `gl_places`), so a triangle isn't grown, and a fragment's samples are
    `gl_SampleMaskIn`'s. Its samples are 1/16 of a pixel off the RE's towards -x and -y of the
    framebuffer, and gl.vert moves the primitive the same way: the RE's place -4/8, turned with
    the framebuffer, would be the device's 1, and a device's sample locations end before it (at
    15/16 most often). gl.frag takes what the device interpolates back to the pixel's middle by
    its slopes (`at_mid`; 2026-12-20).
  - The interlock, sample-ordered, holds a fragment back only for one that has a sample of its own.
  - Inside it gl.frag tests the depths four samples at a time and writes the samples alone, marked
    new (ms.glsl `MS_NEW`), and marks the pixel's tile (`tile_mark`). A stencil test, blending, a
    logic op or a colour mask take a sample at a time.
  - After the pass `resolve.comp` averages each marked tile's new pixels into the draw buffer and
    gives a tagged pixel's other samples its colour, the tag cleared.

  The rules are those above; the rounding at an edge differs, the device's interpolation against
  gl.frag's of the grown triangle. vl12's GL pass takes 0.58 s. `gfxview -M` draws a fragment a
  pixel, as a device without the extension would, and regress.py's "ms two ways"
  ([tools/re/msways.py](../tools/re/msways.py)) compares the two: backtrace's frame made
  multisampled by injection, 8 samples of 12-bit colour on two RMs and 16 of RGB 8/8/8 on four, with
  each test, blend, logic op and mask drawn over it. 122 and 1,453 pixels of some 600,000 differ by
  16 / 4095 or more (one 8-bit step is 17), 32 and 34 by over 64 (2026-12-11). Live in vl13
  ([Results live](#results-live)): atlantis's and ideas_ogl's windows drawn so are the trace's
  replay in every pixel, and drawn a fragment a pixel they differ from them in 12 and 50 pixels, by
  7/255 at most.
- **Checked** (2026-12-08, offline, under the validation layer with BREAK and sync, logs empty; the
  passes of N samples are checked in their own bullet above):
  - Live run vl5's trace (recorded through venice JIT at 640x480_60) was cut at its nine shots and
    drawn by both pipes (`GETEST_VOF`, gfxview `--vof`). Compared with venice JIT's displayed
    frames, atlantis's window at shot 7 differs in 78 pixels, 37 by four 8-bit steps or more.
    Single-sampled it differed in 319 (291). ideas_ogl's window at shot 8 differs in 198 (26); it
    was 2,655 (829). Those left are the known differences ([Known differences from the
    JIT](#known-differences-from-the-jit)): atlantis's lighting inside the fish, ideas_ogl's
    backdrop's Gouraud steps and its logo's highlights (at 1280 x 1024, recc1: 168 and 2,166).
    Every other shot is as before.
  - regress.py's "ms venice HLE" draws its masks script through venice HLE: four masked quads,
    points and lines in two sizes. Every colour pixel of ideas_ogl's window is venice JIT's, and so
    is every plane but alpha (below). Single-sampled the check fails: 2,398 pixels differ by 16 /
    4095 or more.
  - Live run vl7 (640x480_60, venice HLE, the validation layer's log empty): atlantis's and
    ideas_ogl's windows at shots 7 and 8 are its trace's replay through venice HLE in every pixel.
    The same replay single-sampled differs from them in those windows alone: 226 and 2,672
    pixels.
  - Live run vl8 (2026-12-08, the same with the colour matrix): those windows are again its
    trace's replay through venice HLE in every pixel.
- **Not done:**
  - RGB 8/8/8's alpha and clear colour. venice HLE's clears keep glClearColor's alpha and 12-bit
    colour; the models' clears give alpha 4095 and 8 bits (the GEs' rounding not measured). With no
    alpha planes this is seen only by a read of alpha or by DST_ALPHA blending, and no trace does
    either.
  - Depth and stencil reads and images use the pixel's planes, not the samples.


### Lines' depth

Lines and points are depth tested and written as polygons are, and a vertex on the near plane (z =
-w) is inside, at depth 0 (gl.vert; INFERRED from the depth planes the GEs send, 0x21: 0.5 x 4096
for a line at z = -w). So the 2-pixel frame of green lines that shad draws at z = -w around each
light's view keeps its depth: a shadow lookup clamped to a map's border is shadowed, and the floor
outside the lights' views is dark (GUESS: that frame is shad's way of shadowing what lies outside a
light's view; a real RE's shad would tell). `tools/re/gltest.py` draws a triangle and a depth-tested
line on the near plane and checks both drawn and the line's depth stored.

### The GEs' powers

The GEs tabulate the specular and spot powers ([re/hle-irisgl.md](re/hle-irisgl.md#the-ges-powers),
from `ge.u`'s code, the same in IRIX 5.3's and 6.2's): 256 entries over [x0, 1] for specular with no
interpolation, 32 over [max(x0, cos(cutoff)), 1] for spots, linear between them, x0 = 0.002^(1/n). A
model of the tables gives the reference model's lit colours to 0.001 / 4095 (specular) and 0.005
(spots) (CONFIRMED by injection), where pow is 77 and 11 away.

With the tables in gl.vert (tried 2026-11-28) bt2's buffer 1 went from 424,146 differing pixels to
186,431 and click6's from 210,847 to 8,516, but 1,228 of shadow62's floor pixels and 163 of ideas1's
came out 4 or more off that hadn't been: where a vertex's N.H differs from the GE's by a few ulps
across an entry's boundary the specular steps a whole entry (83 / 4095 at shininess 40), which pow's
smooth curve hides. Decision (Ty, 2026-11-28, "Back to pow for both"): pow. The tables are the
i860's speed trade (no log or exp instructions), not something GL asks for. So bt2's floor is about
2 / 4095 darker than the JIT's, and highlights differ.

The exponents are the GEs' (gl.vert `gexp`): IRIS GL's as integers, truncated, OpenGL's rounded,
0..128. IRIS GL's 0 has no specular term (chess's boards have SHININESS 0.2), and a spot exponent of
1 or more with a cutoff of 180 is a spot, cos^n.

### The accumulation buffer

`hgl_acbuf` emits the JIT's own record for each operation (raster.asm `acc_fill`, raster.comp `acc`:
[re-raster.md](re-raster.md#the-accumulation-buffer)): a Tri of 2 entries with flag 64 over the
window's box, its edges always inside, the operation in [10], the colour buffer in [19]: the one
read for accumulate and clear-accumulate (`rd_bank`), those drawn into for return. Nothing is done
without an accumulation buffer (u.hi 4E: 12 or 24, kept per context; in IRIX 6.2's OpenGL contexts
u.lo BD's word 8: re/hle-opengl.md "glAccum").

- **IRIS GL, 12 bits** (`acbuf(op, value)`, u.lo 86): the weights are ge.u's own, read from GE_ACBUF
  (sub_FFE7BAC0) and a 12-bit buffer's routine (sub_FFE7DC48): the value as a double, 0 when
  negative or NaN, rounded floor(x + 1/2) (sub_FFE7EA58); accumulate and clear-accumulate min(v,
  16), min(round(v 2^20), 0xFFFFFF) << 8; return min(v, 1), round(v 4096) << 8; multiply min(v, 16),
  min(round(v 2^24), 0x0FFFFFFF) >> 4; add min(v, 4096), min(round(v 4096), 0xFFFFFF) << 8; AC_CLEAR
  min(v, 4096), rounded, 4096 -> 4095, as operation 6 with the value as the colour. Every operation
  injected into rec8 (powerflip's SGI Logo), values past the clamps and negative ones among them,
  leaves the draw buffer and the accumulators the JIT's.
- **OpenGL**: the GEs' own weights, and GL_RETURN as operation 7, its own program. Both raster
  models keep each library's accumulators in its own colour units, IRIS GL's 0-255 and OpenGL's
  0-4095 (INFERRED: re-raster.md).
- **24 bits** (acsize 24): ge.u's own routine (6.2's sub_FFE7CA20) and programs (re-raster.md "The
  24-bit buffer"). `hgl_acbuf` computes the weights as ge.u does, in double precision with ge.u's
  two rounding routines (`a24_rnd`, `a24_conv`), for every operation and sign of both libraries, and
  sends the JIT's record (`acc_emit`: the operation | 0x100, 0x8008-0x800C in [11..15]); a clear,
  AC_CLEAR or a multiply by 0, is its operation 9 with the value; OpenGL's glClear(ACCUM) fills it
  with f x 8388607 + 8388608 (`hgl_glclear`). Probes a24 and a24i: every accumulator equal to venice
  JIT's where the colours they accumulate are.

### Why the fragment shader

Why the fragment shader and not the GPU's blending and depth units: the RE frame buffer mixes
colour-index X windows, RGB GL windows, window IDs, popup planes and double buffers in one
pixel record, and keeping that record keeps everything downstream of it as it is. The host has
an NVIDIA RTX PRO 6000 (Blackwell), which has fragment shader interlock. Measure first; native
attachments are the fallback if the interlock is slow. (The 2026-11-28 measurement is in
[The host's cost](#the-hosts-cost).)

## Fidelity: what has to match

Ty, 2026-11-28 ("Yes, visible only"): the HLE is an idealised IRIS GL / OpenGL / X on Vulkan that
matches the RealityEngine **where a difference is visible or a program can observe it**, not to
the pixel:
- **Visible:** a colour one 8-bit display step off or more (16 / 4095) over more than isolated
  pixels; a primitive missing, extra, misplaced, split along another diagonal, wound, culled or
  clipped otherwise; the wrong buffer, plane, colour index or window.
- **Observable by a program:** readbacks (`lrectread`, `glReadPixels`, the get commands), picking,
  feedback and selection, the depth and stencil outcomes multipass drawing relies on (shadows,
  reflections), and anything that can stall or hang the guest.
- **Not chased:** colour rounding below a step, float32 depth precision, rasterisation tie-breaks
  on shared edges, the GEs' numerical approximations (the powers stay pow), exact line and point
  pixels. The hardware's visible quirks already matched stay (the diagonals, flat shading's
  vertex, the lighting rules: hle-opengl.md "What the HLE must not fix", in
  [its differences](re/hle-opengl.md#differences-between-the-jit-and-opengl)).
- **Drawn as meant, not as the hardware does** (Ty, 2026-12-05): glDrawPixels under texturing
  alone, which the GEs draw as the CP's floats read as packed pixels, each short packet's last
  words whatever that GE was sent before; the HLE draws the image's own colours
  ([hle-opengl.md](re/hle-opengl.md#the-ges-path-and-texturing-alone)).

Measured by `tools/re/hlevis.py` (the JIT's frames against the HLE's: pixels off by 16 and by 64,
indexes, RGB / colour-index flags); `run.sh`'s plane-by-plane counts stay a tripwire between HLE
builds. The numbers, trace by trace, are in [Results offline](#results-offline).

## Checks

- Offline first, always: a recording replayed through the HLE (`getest` with `GETEST_HLE=1`), its
  commands against `repipe --cmdseq`'s (`tools/re/hleseq.py`), its stores to the host against the
  recording's own (`tools/re/hlempg.py`), its answers to pixel reads with made-up pixels that say
  where they are (`GETEST_FAKEFB=1`, `tools/re/hlereads.py`: [Reads](#reads-x-iris-gl-and-opengl)),
  and its frame against the JIT's, plane by plane and by what is visible (`build/re/hle/ref/run.sh`,
  `tools/re/fbcmp.py`, `tools/re/hlevis.py`: [Fidelity](#fidelity-what-has-to-match)).
- What is replayed (not in git): in `build/re` wm1, xt5, ov2, ov3 and ov5 (the X desktop and 4Dwm),
  ep4 (electropaint), click6 (buttonfly), ideas1, bt2 (backtrace, OpenGL), shad62 and shadow62 (IRIX
  6.2's shad) and td_sf (a session with buttonfly, Meteor_Blast, SolidView, atlantis, ideas and
  skyfly); made with the JIT for the HLE, rec6 (perfly), rec7 and rec9 (tex_cube, fadeflip), rec8
  (powerflip's accumulation buffer) and rec10 (chess's picks) in `build/re/hle/live`, recc1 (the
  Crimson's programs) and recc2 (projtex, powerflip's NURBS, mandel) in `build/ip17/hle`, and
  `build/ip17/shad/sh10`; and the RealityEngine tests' runs ([re-tests.md](re-tests.md#status)).
- At the end of every run the HLE lists each command that it decoded and has no routine for: `hle:
  decoded, not carried out: u.hi 59 x 3408, word 0 00000002 (varies)`, the count, the first one's
  first word and whether that ever changed (`gfx/hle.asm` `none_report`). In 34 recordings
  (2026-11-29) those were defaults, markers and kernel traffic with nothing to draw.
- What no trace has, by splicing: `tools/re/splice.py` stores an injection script (repipe
  `--inject`'s format) into a copy of a trace, so the JIT and the HLE replay the same experiment and
  their frames compare plane by plane. A scene appended after a trace's last record lands in
  whatever context the trace ends in (bt2's and ep4's end in X's); bt2's GL context is current up
  to its last u.hi 72 (after its last frame's glEnd and glDisables), ep4's up to its last u.lo 04.
- Every new Vulkan path under the validation layer with BREAK and sync validation
  ([re-renderer.md](re-renderer.md) "Validation"), regions clipped in code
  (feedback from the 2026-11-02 hang).
- A live run logs in through IRIX's own xdm login, under the validation layer first.
- A JIT reference for live GL needs a recording made with `--jit`. One made with the HLE carries the
  HLE's own light-save content, which the GEs can't restore past a GL context's restore (INFERRED:
  hle5's, through the JIT, draws nonsense in the GL windows; recc3's buttonfly comes out on black
  with a yellow slab), and the guest's stream follows the HLE's answers (hle6's through the JIT
  draws skyfly grey).
- A check of a program's frame looks while its window is up (mandel's first check compared frames
  after it had exited, where both pipes show the desktop).
- `tools/re/regress.py` after a change to the code the HLE shares with the JIT (the raster stage's
  texture and copy paths, `tex.glsl`).
- `tools/re/joinchk.py`, and with `--random 1-60`, after a change to how primitives become records or to
  `hle_run` ([Primitives that follow each other](#primitives-that-follow-each-other)).
- `tools/re/texloadchk.py` after a change to OpenGL's texture loads (`h_texnocopy`, its tables) or to
  what a load makes stale ([re/hle-opengl.md](re/hle-opengl.md#part-of-a-level-gltexsubimage2d)): it
  catches what no trace has, such as loads of a part of a level and 3D textures that go back to the
  program.
- `tools/re/vertchk.py` after a change to gl.vert's vertices or to `hlegl.asm`'s matrices, lighting
  or texgen, with more triangles and another seed than the regression's
  ([re-tests.md](re-tests.md#random-vertices)).
- `tools/re/hleswitch.py TRACE`, context switches put into an Onyx's recording, after a change to
  the decoder or to what a context keeps ([What was checked](#what-was-checked)).
- `tools/re/hleprobe.py`, the injected probes (regress.py runs them): GL commands no trace has,
  spliced into recorded programs' states, each against its approved result
  ([re-tests.md](re-tests.md) "Injected probes"). A change that moves a probe fails until the
  difference has been looked at and documented, then approved.

## Microcode versions

Ty expected the command numbers to be the same in every release, with commands added and bugs fixed,
so that the HLE would need no version detection. Every CP and GE image in a large collection of IRIX
CDs was extracted (2026-11-27: 616 distinct files from 833 `.idb` entries, each matching its size
and checksum) and the dispatch tables compared. The report, the files and the scripts are in
`build/re/ucode_versions/` (`REPORT.md`; not in git). In short:

- **`cp.u` from IRIX 5.3 on: the same numbers.** 5.3 (Nov 1994), 6.1, 5.3 + patch 918, 6.2 and
  the 6.2 rollups 1442 / 1702 / 2739 (the Crimson master's) renumber nothing:
  - added: u.hi 01, 02, 03, 21, 22, 23, 26, 2A, 2B (glPolygonOffsetEXT), p.hi 39, p.lo 37, 39 in
    6.1 and 5.3 + 154, and u.hi 2C in 5.3 + 918;
  - removed in 5.3 + 918: u.hi C7 and D5;
  - different counts: u.lo BD (`__venice_config`) 4 words in 5.3, 16 in 6.1, 18 from 918 on;
    p.hi 37 (SGI's `cp_opengl_validate_bank`) 1 word in 5.3, 3 from 6.1 on (CONFIRMED by what
    `cp.u` took in bt2, rec9 and recc1: `repipe --cmdseq`). The HLE takes the release's count
    ("The pairs the HLE knows");
  - different conversions: u.lo 78, 7F, 81 (SGI's `cp_opengl_materiali`, `cp_opengl_lighti`,
    `cp_opengl_light_modeli`; GLMATERIALI, GLLIGHTI, GLLIGHTMODELI in the notes that Ty began with)
    divide every integer by 2^31 - 1 until 918, colours or not, and take every one as it is from 918
    on, colours too (CONFIRMED by injection, 2026-12-03, in 5.3's and 6.2's states). GL's rule,
    colours normalised and the rest as they are, is neither. The HLE converts as the release's
    `cp.u` does (`gl_icv`, by the pair's `VF_918`:
    [re/hle-opengl.md](re/hle-opengl.md#the-commands)).
- **Before 5.3: not the same.** 5.2 to 5.3 moved 77 OpenGL commands from u.hi to u.lo 7F-FA, and
  6.1 reused nine of the freed u.hi tags. Nothing the emulator runs is older than 5.3.
- **RealityEngine2 (`fcg_cp.u`, Everest) numbers its commands differently** (only p.hi 01, 02 and
  08 keep their numbers): the HLE has a table for them
  ([The Onyx's RealityEngine2](#the-onyxs-realityengine2)).
- **GE command numbers change between builds by design**, which doesn't matter above the CP.
- **SGI's own headers are in the collection:** IRIX 6.0's `gl_dev` ships `usr/include/VENICE/`
  (`gecmds.h` with every GE command's name, `gl/fcg_xcpcmds.h` with RE2's CP command names,
  `ge_gef.h`, `ge_mpg.h`, `ge_g.h`, `gemem.h` ...; copies in
  `build/re/ucode_versions/include_VENICE_1101386936/`). Through RE2, the report's Appendix A gives
  SGI's names for 432 of the Crimson master's CP commands (INFERRED: matched through a chain of
  handlers). `gecmds.h` numbers the GE commands of the 1994 builds; the report's Appendix B
  carries its names to 5.3's and 6.2's `ge.u` along matched routines (INFERRED).

Patch 0918 also changed what some words mean, which the counts don't show (rec9, 2026-11-28):
its u.lo BD carries the draw mode in word 2 and the double buffering in word 3, not 1 and 2, and
its kernel sends p.hi 37 as {x, y, 0} as a window is made and the bank on display in p.hi 39
{bank, bank} before activations and after swaps ([re/hle-opengl.md](re/hle-opengl.md) "p.hi 37:
the bank on display (the kernel's)").

### The pairs the HLE knows

The HLE runs only a `cp.u` / `ge.u` pair it has been checked on (Ty: "match CP
and GE microcode lengths and hashes"). The pairs are `gfx/hle.asm`'s `ucode_vers`:

| Release | `cp.u` (the report's name; words, hash) | `ge.u` (words, hash) | u.lo BD, p.hi 37 | Where |
|---|---|---|---|---|
| IRIX 5.3 | cp10; 25,940, `c27eb3bb36fd52f1` | ge12; 225,450, `41b96a1ca8862f31` | 4, 1 | the RealityEngine disk (`build/re`'s traces) |
| IRIX 5.3 + patch 918 | cp13; 26,045, `835804626ffdef32` | ge19; 221,724, `4f262b14df70949a` | 18, 3 (918's layout) | a patched IRIX 5.3 disk (rec9) |
| IRIX 6.2 + patch 2739 | cp15; 26,042, `eb98d7c33decb7e1` | ge23; 197,604, `2b8ccdb9ab54a796` | 18, 3 (918's layout) | the Crimson's master (shad62) |
| IRIX 6.5.5 to 6.5.30, the Onyx's | `fcg_cp.u`; 26,000, `e4fc95bd045befd5` | `fcg_ge.u`; 199,512 without the stamp, `e871161f91d158b7` | 18, 3 (918's layout) | the Onyx's disk (gr5) |

What is hashed is what the pipe sees load, FNV-1a 64 over the words' bytes, low byte first: for
`cp.u` every word of its p.hi F7 loads (each one's address, count and data words, not the
padding), and for `ge.u` every word of the p.hi 05 loads since p.hi 03 (GE_BOOTSTRAP), each
command's own word first. The `ge.u` lengths agree with the files: 16 data words in each 18-word
load gives 801,600, 788,352 and 702,592 bytes, against files of 801,792, 788,512 and 702,752
bytes (the report's section 1). On the Onyx a GE load is its address, its count and that many words,
and the one at 0xFFF0D480 is left out (`GE_STAMP`): it holds the date the file was built, the only
difference between the releases from 6.5.5 to 6.5.30 (CONFIRMED by comparing the files), so one line
knows them all.

How the pipe gets there (`gfx/pipe.asm`; `gfx/hle.asm` `hle_image`, `hle_ucode`):
- At the first command after the CP loads, `hle_image` looks the CP image up. If it is one of the
  table's, the pipe holds: gfxinit's bootstrap (p.hi 01, 02, 03 and the p.hi 05 loads of `ge.u`)
  is kept, not carried out, since the HLE does nothing with it anyway. Any other image goes to
  the JIT.
- At GE_GOTO (p.hi 04), `hle_ucode` looks the pair up. For a pair in the table it sets that
  release's counts and layouts (`ver_apply`), the kept entries go to the HLE, and the HLE has
  the pipe. Otherwise they go to the JIT, which then runs as if nothing had been kept.
- Any other command while the pipe holds, a CP load, or `HOLD_MAX` entries end the hold the
  second way (`hold_abandon`, logged). The bootstrap is about 225,000 entries; `HOLD_MAX` is
  524,288.
- The log says which it was: `hle: GE_GOTO: cp.u N words, hash H; ge.u N words, hash H` at every
  GE_GOTO with the HLE on, then `hle: <release>'s cp.u and ge.u: venice HLE has the pipe` or `hle:
  not a cp.u / ge.u pair this HLE knows: venice JIT has the pipe`.

To add a release: run its disk (or a trace of it through `getest` with
`GETEST_HLE=1`), take the GE_GOTO line's numbers, check u.lo BD's and p.hi 37's counts in
`repipe --cmdseq` and what the release changed (the report's section 2), and add a `VER` line.

Used: the integer conversions of u.lo 78, 7F and 81 (above). Used: the OpenGL 1.1 switches that
6.5's `ge.u` alone knows (`VF_GL11`: COLOR_LOGIC_OP and the polygon offset of lines and points,
[re/hle-opengl.md](re/hle-opengl.md#glenable--gldisable-ulo-98--99-1-word)). Used: the largest
viewport, 2048 x 2048 in 5.3's and 2560 x 2048 in the other two's (`VF_VP2560`,
[re/hle-opengl.md](re/hle-opengl.md#ulo-91-4-words-glviewport)). Used: SGI's correction of
glColorMaterial(GL_FRONT, GL_AMBIENT_AND_DIFFUSE), which 6.2's patch 1442 brought (`VF_CMAD`,
[re/hle-opengl.md](re/hle-opengl.md#the-ambient-of-a-near-light)); with the same flag, that the mode
which a glPopAttrib puts back counts at once
([re/hle-opengl.md](re/hle-opengl.md#glpushattrib-and-glpopattrib-ulo-9f-a0)). Used: the values of
glLight, glFog and glTexGen that 6.2's and 6.5.22's GEs check and the older ones don't (`VF_CHECK`,
[re/hle-opengl.md](re/hle-opengl.md#errors)). Used: the colour that a lit IRIS GL string loses in
6.2's and 6.5.22's `ge.u` (`VF_STRCOL`,
[re/hle-irisgl.md](re/hle-irisgl.md#text-and-the-raster-position)). Not used yet: the other
differences between the releases (u.hi 4A, u.hi 83's order, u.lo A0's GE packet), which don't change
what reaches the screen. Patch 918's p.hi 37 keeps its reading by count (3 words: word 2, then p.hi
39), which is still a GUESS.

**SGI's names.** The RealityEngine documents use SGI's names (Ty: "use the
appropriate SGI naming conventions"), with the name used before at each one's first mention in a
document: the GEF's, the MPG-side registers' and the GE memory map's from `ge_gef.h`, `ge_mpg.h`,
`ge_g.h` and `gemem.h` (CONFIRMED: the headers name those very registers and addresses), the GE
commands' from Appendix B and the CP commands' from Appendix A (both INFERRED). The command
references ([re/hle-x.md](re/hle-x.md), [re/hle-irisgl.md](re/hle-irisgl.md),
[re/hle-opengl.md](re/hle-opengl.md)) still name the CP commands by tag and sender, and give SGI's
name where they had one of their own.

## Open questions

- **X's copies** make as many draw entries as the JIT's (wm1: 103,776 against 103,908 from X's
  start), most the root weave's copies, a 48-bit reference a pixel. A copy record that names a
  rectangle would make them a few (raster.comp work: new GPU code, so Ty's call).
- **shad's map borders on a real RE**: whether their stored depth shadows the floor outside a
  light's view, as in the HLE (GUESS, [Lines' depth](#lines-depth)).
- **Meteor_Blast's planet**: whether the GEs project a primitive at or behind the eye plane
  (INFERRED from the JIT's triangle; the camera's matrix wasn't traced).
- **The overlay and underlay** (OVERDRAW, UNDERDRAW and X's plane visuals): how the display shows
  them is INFERRED from X's ReadDisplay compositor, not seen on a real screen
  ([re-display.md](re-display.md#overlay-and-underlay)); the overlay's and underlay's clip IDs are
  kept, not tested.

- **The stipple count of a y-major line strip**: in an x-major one the GEs count from segment to
  segment on the vertex grid, whose margin is 3/2048 pixel, and so does the HLE. In a y-major one
  their boundary moves from strip to strip by 0.00004 pixel or more about that, so a strip whose
  vertex lies there can have its next segment's dashes a pixel along (GUESS: their arithmetic rounds
  there; re/hle-opengl.md "glLogicOp (u.lo A1) and glLineStipple (u.lo 9E)").
- **u.hi 5F's scale and bias**, and any swap mode but GL_UNPACK_SWAP_BYTES': taken as none (GUESS:
  no trace has one).
- **The GEs' answers no trace has**: glFinish's (the flag alone, GUESS) and OpenGL's readbacks'
  values ([Readbacks](#readbacks)).

## Sources

- **Code**: `gfx/hle.asm` (the decoder, `cmd_table` and `hnd_table`, the host protocol, the
  readbacks), `gfx/hlefcg.inc` (the RealityEngine2's command numbers), `gfx/hlex.asm` (X),
  `gfx/hlegl.asm` (IRIS GL and OpenGL), `gfx/gfx.inc` and `gfx/layout.py` (`draw_t`, `DRAW_GL` and
  its blocks), `gfx/shaders/gl.vert`, `gl.frag`, `frag.glsl`, `tex.glsl`, `gfx/vk.asm` (`gl_caps`,
  `gl_setup`, `gl_run`), `gfx/raster.asm` (the draw list and the shared texture, copy and
  accumulation paths), `gfx/pipe.asm` (where `hle_image`, `hle_fifo` and `hle_run` are called),
  `gfx/test/getest.asm` (`GETEST_HLE`, `GETEST_HLESEQ`, `GETEST_RECS`, `GETEST_NOLOG`,
  `GETEST_FAKEFB`), `gfx/gfxview.asm` (`-R`), `host/b2r.asm` (`--hle`, `--jit`).
- **Tools**: `tools/re/hlecmds.py`, `hleseq.py`, `hlempg.py`, `hleswitch.py`, `hlerecs.py`,
  `hlewords.py`, `hlevis.py`, `hlereads.py`, `gltest.py`, `splice.py`, `fbcmp.py`, `regress.py`,
  `hleprobe.py`, `mpgpack.py`
  ([tools/re/README.md](../tools/re/README.md));
  `build/re/hle/ref/run.sh`; `tools/perf/run62.sh` and `report62.py`.
- **Traces and recordings** (not in git): `build/re/*.mpgtrace` and their command sequences in
  `build/re/hle/cmdseq/`; `build/re/hle/live/` (hle1-hle9, rec6-rec10, and the recipes
  `hle_boot.txt`, `hle_draw.txt`, `hle_gl.txt`, `hle_gl2.txt`, `rec_p4.txt`, `rec_p7.txt`,
  `rec_p8.txt`, `rec_p10.txt`), `nt1/` and `nt4/` (newtoy's reads before and after the fix:
  `nt1.txt`, `nt4.txt`, the scripts); `build/ip17/hle/` (recc1, recc2);
  `build/ip17/shad/sh10.mpgtrace`.
- **SGI**: `build/re/ucode_versions/REPORT.md` (every CP and GE image in the collection; Appendix A,
  SGI's names for the CP commands; Appendix B, for the GE commands; both INFERRED); IRIX 6.0
  `gl_dev`'s `usr/include/VENICE/` (`ge_gef.h`, `ge_mpg.h`, `ge_g.h`, `gemem.h`, `gecmds.h`,
  `gl/fcg_xcpcmds.h`; copies in `build/re/ucode_versions/include_VENICE_1101386936/`, not in git);
  IRIX 5.3's `venice.h`; `libgl.so`, `libGLcore.so` and `re.so` in IDA (the command references'
  Sources).
- **Related documents**: [re.md](re.md), [re-mpg.md](re-mpg.md), [re-cp.md](re-cp.md),
  [re-raster.md](re-raster.md), [re-renderer.md](re-renderer.md), [re-display.md](re-display.md),
  [re-pick.md](re-pick.md), [irix-fixes.md](irix-fixes.md); the command map's
  [re/commands.md](re/commands.md), [re/opengl.md](re/opengl.md), [re/irisgl.md](re/irisgl.md),
  [re/xserver.md](re/xserver.md).
