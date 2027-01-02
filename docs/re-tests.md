# RealityEngine tests: GLperf, ogl and igl

Programs that run in IRIX on the emulated RealityEngine and print what a program sees (readbacks,
feedback and selection buffers, queries, errors), and the tools that build them in IRIX 6.2, run
them live on the 4D/480 and the Crimson, and compare venice HLE with venice JIT offline. venice JIT
runs SGI's microcode, so it is the reference: a test is passed when venice HLE draws and answers as
venice JIT does, where the difference is visible (16/4095 or more in a channel) or the program can
observe it ([re-hle.md](re-hle.md) "Fidelity: what has to match"). The code is in
[tools/gltest/](../tools/gltest/).

- **GLperf** 3.1.2, SPEC OPC's OpenGL benchmark (John Spitzer, SGI, 1996; unchanged), run with
  scripts that sweep OpenGL's state through IRIX's own `libGLcore` paths: primitives, lighting,
  per-fragment operations, textures, pixel paths, display lists and vertex arrays, colour index.
- **ogl** (`ogl.c`): OpenGL tests GLperf can't express or doesn't print: feedback and selection
  buffers, `glGet` answers, errors, glReadPixels in other formats, evaluators, the extensions'
  odd corners.
- **igl** (`igl.c`): the same for IRIS GL: concave polygons, curves, patches and NURBS, depth
  cueing, `lrectwrite` / `rectcopy` / `pixmode`, line styles, patterns, fonts with wide glyphs,
  feedback, `gselect`, `bbox2`, the overlay planes and a colour-map window;
  `readpixels`, `readRGB`, `writepixels` and `getscrbox` ([igl's reads](#igls-reads)).
- **texmem** and **texmemi** (`texmem.c`, OpenGL's and IRIS GL's, 2026-12-12): more textures than
  an RM4's texture memory holds, each drawn texel for pixel and read back
  ([Texture memory: texmem](#texture-memory-texmem)).

Decision (Ty, 2026-12-03): tests come before more features ("Write tests first"), and GLperf is
used for OpenGL's breadth (Ty pointed at it: "It might be something you'd like to use here").

## Status

As of 2026-12-31:

- **The programs** are built in IRIX 6.2 with MIPSpro 7.3, as o32 MIPS I programs that start on IRIX
  5.3 too (`libcheck.py`). GLperf names one function that 5.3 lacks, `glTexImage4DSGIS`, which is
  fatal only if it is called; no script calls it.
- **Run live:** ogl's 47 tests and igl's 53 through both modes on the Crimson
  ([re-hle.md](re-hle.md#results-live), [re-pipes.md](re-pipes.md#checks)), and ogl on both Onyxes
  ([re/hle-opengl.md](re/hle-opengl.md#glreadpixels-uhi-87-86-ff)); GLperf's six scripts through
  venice JIT on the Crimson (gt6, 2026-12-05: prim 50 s, light 11, frag 2, tex 8, pix 38, misc 30).
  GLperf reports three GL errors: GL_INVALID_ENUM for GL_UNSIGNED_BYTE_3_3_2_EXT and
  GL_UNSIGNED_SHORT_4_4_4_4_EXT, GL's answer where there is no EXT_packed_pixels, and
  GL_INVALID_VALUE after pix's glCopyPixels(GL_DEPTH) (ogl's copydepth gets none; who raises it is
  OPEN).
- **Recorded** through venice JIT, so that both modes can be compared offline, a cut at each test's
  glFinish: gt3 (ogl), gt5 and gt6 (all of it), in `build/gltest/live/`, not in git, with copies in
  its `keep/`.
- **ogl and igl in both modes:** 79 of their 100 cuts agree but for colours less than 16/4095 apart
  and depths within their rounding (counted 2026-12-05). The others are the differences that
  [re-hle.md](re-hle.md#known-differences-from-the-jit) gives (fog, the GEs' power tables, ties, the
  accumulation buffer's rounding), and three more: igl's clipplane, 212 pixels by up to 26/4095,
  since the GEs clip a triangle and snap its new corners to the pixel grid where venice HLE tests
  the plane at each pixel (OPEN: a clipper in gl.vert,
  [re/hle-irisgl.md](re/hle-irisgl.md#user-clip-planes-ulo-93-5-words-uhi-30-2-words)); igl's
  polymode, 4 pixels, a colour past 4095 at a vertex (OPEN); and ogl's ci_indexmask, 435 indexes
  that ge.u gives 1 past the clamp ([re/hle-opengl.md](re/hle-opengl.md#colours)).
- **The regression**, [regress.py](../tools/re/regress.py): 351 checks, 221 of them injected probes
  ([Injected probes](#injected-probes)); a run of 291 took 46 s on the graphics card (2026-12-29);
  without it (`--no-screen --no-capture --no-inject`) 28 to 31, as the traces here allow.

## GLperf in both modes (gt6)

venice HLE against venice JIT on gt6's 739 GLperf cuts (`check.py --delta --batch 60 --jobs 12` on
`build/gltest/live/gt6/gt6.mpgtrace`, some 2 minutes with ogl's and igl's 100). On 2026-12-06 99 of
the trace's first 739 cuts (ogl's, igl's and all of GLperf's but misc) had a pixel 16/4095 or more
apart; misc's 100 were last compared on 2026-12-05. By class, the counts being such pixels:

- **The specular table** (light 0-27 and 31-34, misc 29; 83,126 in light, 4,730 in misc 29): the
  GEs light with ge.u's specular table (256 entries over [0.002^(1/n), 1], each the power of its
  lower bound, no interpolation), venice HLE with pow() (Decision, Ty, 2026-11-28).
- **Sub-texel filtering** (tex 21-31, 35, 37 and 43, 29 to 53 each; 32 and 33, DETAIL and SHARPEN,
  119 and 144, whose sums multiply a tie's step: [re-raster.md](re-raster.md#sharpen-and-detail)):
  LINEAR magnification's weights, which the GEs' raster takes in 8-bit steps and the GPU's filter
  in its own; tex 38's sphere map (26).
- **Fog** (frag 1, 81, 82: 93, 760, 621, just past 16/4095): venice HLE interpolates the GEs' fog
  table (FITTED to SGI's images), the JIT takes an entry alone (Ty: the JIT and the model stay so).
- **Alpha-test ties** (frag 14-17: 538, 359, 359, 538): fragments whose alpha is the reference's,
  from the GEs' alpha planes against the GPU's float interpolation.
- **Edges and ties:** triangles' edge pixels (tex 44, 9); lines' ties, where a side passes exactly
  through pixel centres and the GEs' rounding picks the pixel (probe wl5, CONFIRMED from the raster
  words:
  [re-raster.md](re-raster.md#edge-function-primitives-xy_point--xy_line-with-0x418e--0-or-3)). Both
  modes take the same vertex grid, with its margins (OpenGL's: a window coordinate within 3/2048
  pixel below a 1/16 line goes to the cell above; CONFIRMED by injection:
  [re/hle-opengl.md](re/hle-opengl.md#pixels-the-vertex-grid-lines-points)).
- **Smooth lines' first pixel** (prim 14, 15, 18, 19: 4, 57, 5, 110): the start pixel's channel
  at 0xFF is past 4095 in the GEs' planes; the models wrap it to 0, venice HLE saturates (OPEN:
  the hardware's, [re-raster.md](re-raster.md#edge-primitives-fragments)).
- **ge.u's own** (the HLE draws the image, as texturing alone's): pix 68 and 70, the histogram and
  minmax without the sink (38,123 and 65,536): RGBA bytes sent as u.hi 8B, which 6.2's ge.u reads as
  floats while the histogram has a table or the minmax is on (INFERRED from its code:
  [re/hle-opengl.md](re/hle-opengl.md#ext_histogram-and-ext_minmax)).
- **venice JIT's own gaps** (the HLE draws GL's result): pix 64 and 65 (48 and
  3,356: image pixels whose alpha is 0xFFE, the copy references' mark, which the JIT's CP takes for
  references); pix 77, glCopyPixels through a colour map (63,296: the JIT maps the references'
  words; venice HLE doesn't carry out u.hi 88, the float path's copy, OPEN for Ty: a lookup table in
  the draw list, applied where raster.comp resolves the references); pix 72 (28,656) and misc 41's
  24th copy, a copy leftward from off the screen, whose rows the models take from x < 1280 alone
  (misc 41: 25,169 indexes in all; [re-raster.md](re-raster.md#copies-onto-themselves)); and misc's
  colour-index diagonals (112 indexes, cuts 813 and 833), a tie.

## SGI's gold frames

SGI's RE diagnostics carry six frames drawn by RealityEngine hardware, for 1, 2 and 4 RMs each:
`/usr/diags/RE/gold/fb{ge,ppep,ras,spin,fly,shad}.ven{1,2,4}` on the IRIX 6.2 Diagnostics CD
(812-0303-004; in `build/diag62/usr/diags/RE/gold`), whole 1280 x 1024 screens, 8 bits a component,
in the format [venfb.py](../tools/re/venfb.py) reads (found 2026-12-05). `makegold` made them with
the screen compares (`RE/scripts/ccomploop`: the window system restarted by `wm.sub`, then each test
under `grabfb`), which compare sums of a machine's frames (**SGI's pass or fail**, below).

| Test | Program (`RE/scripts/*.sub`) | What it draws |
|---|---|---|
| ge | `fbspin -I < CGEcmd` | the X-29 (`x29.bin`), local lighting, pewter (`L 2 M 11`), clipped at the right edge |
| ppep | `fbspin -I < CPPEPcmd` | the X-29 as anti-aliased lines in colour-index mode (`l 2 C 1`, multispec, pewter), then as polygons over them without a clear (`c 0 l 0 f 95 L 4`), then two `rectcopy` zooms (2 x 2 and 5 x 3) |
| ras | `fbspin -I < CRcmd` | two martini glasses: gold under specular lighting (`f 70`, fbspin's defaults), then pewter under multispec (`f 69.9 L 1 M 11`) without a clear, its wedges where it is nearer |
| spin | `fbspin -I < CSpcmd` | the SGI logo, local lighting, shiny brass |
| fly | `fly/fly1 -f` (in its directory) | textured terrain (`fly.rgb`; `texdef2d`, `fogvertex`, `scrsubdivide` among its calls) over a sky-blue clear |
| shad | `shad1 -c -s knot.sgo base.sgo` (in `/usr/demos/data/sgo`) | the knot over its base, shadowed |

`grabfb` (IDA, 2026-12-05) opens a full-screen single-buffered RGB window first, forks and execs
the test over it, waits for it to exit, sleeps, and reads its own window back with `lrectread`,
so it saves what the test left on the screen. The three boards' frames agree to within 1/255 in
every component on all but 4 to 73 pixels a test (and one pixel of `ras` on 4 RMs), so they are
an exact reference for one RM.

- **The run:** `sh tools/gltest/lrun.sh gold TAG jit` (the Crimson, IRIX 6.2, venice JIT, the
  trace recorded): `live62g.txt` logs in through xdm, unpacks the run disk
  (`tools/gltest/mkgold.sh`: SGI's programs, models and command files, unmodified, from the CD's
  inst image) into `/usr/tmp/gt`, and runs [gold.sh](../tools/gltest/gold.sh): its `x` step is
  `ccomploop`'s start (gfxinfo, then `wm.sub`: stopgfx, gfxinit, `Xsgi -bs` with no window
  manager), then each test as its `.sub` script runs it, the frame to `res/fbNAME.img`.
- **The comparison:** `python tools/re/goldcmp.py GOLD OURS [OUT.png]`: pixels equal, the largest
  difference, the counts past 1, 4 and 16 / 255, and the three frames side by side.
- **Live run gd1** (2026-12-05; the Crimson, venice JIT, the validation layer's log
  empty): every step exit 0; after `stopgfx` xdm stayed and no X server ran, so `gold.sh`'s
  fallback wasn't needed; the six frames in `build/gltest/live/gd1/res`. Replaying gd1's trace to
  each test's first `lrectread` (`getest -c` into gfxview, [cutdraw.py](../tools/re/cutdraw.py);
  cuts at bytes 120657400, 147369992, 175041272, 201314840, 233098432 and 262036648) gives the
  live frames exactly, so fixes are checked offline. Against SGI's 1-RM frames (pixels whose
  largest component difference is past 1 or 16 / 255; venice JIT is the model, pixel for pixel):

  | Test | venice JIT: equal | > 1 | > 16 | venice HLE: equal | > 16 |
  |---|---|---|---|---|---|
  | ge | 99.99% | 0 | 0 | 92.87% | 3 |
  | ppep | 99.99% | 0 | 0 | 91.55% | 216 |
  | ras | 99.98% | 17 | 17 | 91.64% | 157 |
  | spin | 99.97% | 0 | 0 | 68.38% | 22 |
  | fly | 95.04% (71.97% live) | 249 | 3 | 94.83% (71.98% before) | 3 |
  | shad | 99.75% (99.69% live) | 328 (598) | 0 (1) | 98.88% (98.83% before) | 11 (12) |

  fly's terrain was 1 or 2 / 255 too dark in 28% of the screen; the texture filter now works in 12
  bits ([re-raster.md](re-raster.md#the-texels-precision)). shad's knot was up to 14 / 255 too dark
  where it shadows itself and its penumbras 1 to 3 / 255 off: its shadow test now compares whole
  depth units and mixes in 12 bits ([re-raster.md](re-raster.md#shadow-textures)); OPEN, its
  remaining 328 (the penumbras' fractions, SGI's 0.7/256 of a texel below ours on average). OPEN:
  venice JIT's 17 in ras, single pixels where the second glass meets the first, a depth tie each:
  at (985, 241) the second glass's exact depth is 6,817,422.9985 and the first's 6,817,422.0879,
  equal truncated, so LEQUAL draws the second where SGI's frame keeps the first; rounding to
  nearest mends 4 of the 5 looked at but makes the frame's 17 into 69 (spin 0 -> 1, shad 328 ->
  378), and the fifth, (438, 555), needs the second glass drawn though its exact depth is 1.02
  units behind: the hardware's depths aren't the exact planes' truncated or rounded (its arithmetic
  OPEN; the models truncate, as [re-raster.md](re-raster.md#depth-z) has it). venice HLE's equal
  shares are its own lighting arithmetic, one step either way; spin's 60,083 pixels past 1 / 255 are
  its specular (pow, by choice: [re-hle.md](re-hle.md)); ppep's 216 are single pixels on the lines
  and polygon edges, some copied in 2 x 2 and 5 x 3 blocks by the zooms; ras's 157 are mostly the
  tip of the wedge where the two glasses' nearly coincident surfaces cross, which the HLE's float
  depth moves (venice JIT draws SGI's wedge).

- **The alpha** (2026-12-26). SGI's frames carry it too; the table above leaves it out, and gd1 ran a
  day before the models had alpha planes. gd1's trace drawn by the model of 2026-12-26 (`getest -c`
  at the cuts above, `rerast --cut`; 4 s on the CPU) has SGI's alpha in every pixel of ge, ras, spin
  and shad, in all but 3 of fly and in all but 72 of ppep, whose smooth lines gave the coverage's
  scale and its fade over a line's last pixel ([re-raster.md](re-raster.md#antialiasing); 74,379
  pixels of ppep differed before the models had them). The 72 are one step of the coverage table off
  (OPEN).
- **SGI's pass or fail** (CONFIRMED 2026-12-26). `ccomploop` compares no pictures. `grabfb` saves the
  screen, `fbtool` draws the file again, `spansum -i` reads it back with `lrectread` and writes one
  sum for each image engine ([which pixels are
  whose](re-raster-inventory.md#the-chips-and-their-connections)), and `cmp` wants that text to be
  `gold/NAME.venN` to the byte. A sum adds bits 25:4 of the engine's pixels (0xAABBGGRR: alpha's low
  2 bits, blue, green, red's high 4) in rows 448 to 575, the screen's middle eighth, modulo 2^32
  (`spansum` read in IDA). `venfb.py --sums FRAME N` writes the same text, and makes all 18 of
  SGI's files from SGI's 18 frames. So a single pixel one step off in those rows fails a test, and
  the model fails all six: of the 80 sums ppep has 66 right, ge 58, spin 53, ras 51, shad 9 and fly
  none. A comment in SGI's script calls ppep's compare unstable.

## The pieces

| File | What it does |
|---|---|
| `ogl.c`, `igl.c` | The test programs |
| `texmem.c` | texmem and (`-DIGL`) texmemi: an RM5's texture memory ([Texture memory: texmem](#texture-memory-texmem)) |
| `glperf/*.gp` | GLperf scripts: `prim`, `light`, `frag`, `tex`, `pix`, `misc` |
| `pbuf.c` | pbuf: OpenGL's pixel buffers of every kind IRIX 6.5.22 offers ([Pixel buffers: pbuf](#pixel-buffers-pbuf)) |
| `build.sh [NAME...]` | Runs in IRIX 6.2: builds GLperf, ogl, igl, texmem, texmemi and pbuf into `out/`, or those named |
| `mkdisk.sh` | The transfer disk with the sources (`build/gltest/xfer.img`) |
| `build62.txt` | The `drive.py` script that builds them in IRIX 6.2 (no graphics) |
| `brun.sh [TAG]` | mkdisk + build62.txt + extract + libcheck: `build/gltest/TAG/` |
| `libcheck.py PROGRAM...` | Will a program start on IRIX 5.3? Its ISA, DSOs, versions and symbols against the 4D/480's disks |
| `mkrun.sh [BUILD]` | The run disk with the built programs, the scripts and `run.sh` (`build/gltest/run.img`); runs `gpcheck.py` first |
| `gpcheck.py [GLPERF_SRC] [SCRIPT.gp...]` | The GLperf scripts against GLperf 3.1.2's own property tables: a property or value GLperf would stop at, found offline |
| `run.sh [WHAT...]` | Runs in IRIX: the programs, each one's output to `res/` |
| `live53.txt`, `live62.txt` | The `drive.py` scripts of a live run on the 4D/480 and the Crimson |
| `mkgold.sh`, `gold.sh`, `live62g.txt` | SGI's screen compares: the run disk (`build/gltest/gold.img`), the steps in IRIX, the `drive.py` script ([SGI's gold frames](#sgis-gold-frames)) |
| `lrun.sh 480\|crimson\|gold TAG jit\|hle` | A live run: `build/gltest/live/TAG/` |
| `check.py` | venice HLE against venice JIT: a trace's frames, or two runs' outputs |
| `gpcuts.py RES TRACE` | Which GLperf test each of a run's cuts belongs to, from its `res/gp_*.txt` |

## Building

`sh tools/gltest/brun.sh TAG` boots the Crimson without graphics (no `-G`: no window, no Vulkan)
on a copy-on-write master (`-o`), with the transfer disk read-write as SCSI ID 2; `build62.txt`
unpacks it, runs `build.sh` and writes `build.log` and `out/` back as a tar on partition 7;
`xferdisk.py --extract` brings them to `build/gltest/TAG/`. About 34 s of host time (2026-12-03).

- **MIPS I.** The 4D/480's R3000 runs only MIPS I, and the Crimson runs it too, so one build
  serves both: `-32 -mips1`. IRIX 6.2's own `crt1.o` and `crtn.o` are MIPS II (CONFIRMED, `file`
  in IRIX 6.2), and `ld` marks a program with the highest ISA among its objects, so each program is
  linked a second time by `cc -v`'s own `ld` command with IRIX 5.3's `crt1.o` and `crtn.o` in their
  place (Development System `dev` 1021572036, through `tools/irixsw` and
  `tools/re/idbx.py`, into `build/gltest/dev53/` once).
- **GLperf** is built as its makefile's "sgi" configuration, but `-32 -mips1`, no `-O`, its
  generators run as `./NAME`, only `FULL_COLOR_PATHS` and `FULL_TEXTURE_PATHS`, and `-Xcpluscomm`
  (MakeTab.c has C++ comments, which the o32 front end refuses). Windows reserves the name `aux`,
  so the copy has `libaux/_aux.c` and `_aux.h`; `build.sh` copies them back to their names.
- **libcheck.py** reads the 4D/480's disks (`build/re/irix_re_full_p0.img`,
  `usr_full_p0.img`) with `tools/efs.py`, following symbolic links a path component at a time
  (5.3's `/usr/lib/libgl.so` is a link through `/var/arch`), and checks the program's ISA, its
  needed DSOs and their interface versions, and its undefined symbols: a missing function is
  fatal only if called, missing data at once. The DSOs are cached in `build/gltest/lib53/` with
  case-safe names (`libGL.so` and `libgl.so` are different libraries).

## Running live

`sh tools/gltest/lrun.sh 480|crimson TAG jit|hle` runs `live53.txt` or `live62.txt` under the
Khronos validation layer with BREAK and sync validation, with `-N`, `-2`, `-W` (shots) and `-g`
(the trace `TAG.mpgtrace`); IRIX's disks copy-on-write, the run disk (a copy of
`build/gltest/run.img`) read-write as SCSI ID 2. The scripts log in through IRIX's own xdm login
(root's icon, double-clicked), then from the serial console run ogl and igl (each held on screen
8 s for a shot: `GLTEST_HOLD`), then GLperf's six scripts one at a time, and shut IRIX down.
Each wait ends at the program's "I done" or run.sh's "X NAME exit" line, or at its bound (300 s);
after each program and each GLperf script, `res/` and the run logs go onto the run disk's
partition 7, so a run that fails later keeps them (gt3 lost its `res/`: its one save came last). A
program still running at its bound fails the run. Typed lines stay under IRIX's 256-character
canonical line (`MAX_CANON`), so the wait is a shell function, `gtw`, typed once. Results:
`build/gltest/live/TAG/res/`, the console in `out.txt`, a stamp per stage in
`build/run/drive_stamps_gl_TAG.txt`, the validation log in `vvl.log` (empty: no errors).

| Machine | Emulator | Disks | GE microcode | NVRAM |
|---|---|---|---|---|
| `480` | `build/b2r.exe --system 4D/480 --mem 256` (8 CPUs, 256 MiB, one RM4) | `build/re/irix_re_full_p0.img`, `usr_full_p0.img` | `build/re918/GE8prom.u` | `build/re/nvram_re.bin` |
| `crimson` | `build/b2r.exe --system Crimson`, the process on 0x55550000 | `imgs/irix62_ip17.img` | `build/re/GE8prom.u` | `build/ip17/nvram62_ip17.bin` |

A run through venice JIT (`jit`) records the reference trace; a run through venice HLE (`hle`)
gives the outputs to compare with it.

## Checking

`python tools/gltest/check.py TRACE OUT [--names RUN.txt] [--tag T] [--batch N] [--only K,K-L,...]
[--jobs N] [--delta]` replays a trace recorded through venice JIT twice, through venice JIT's GEs
and through venice HLE (`getest -c` into `gfxview -F` under the validation layer:
`tools/re/cutdraw.py`), with a cut at each finish (tag `0x172`, u.hi 72, by default), and compares
the two frames at each cut plane by plane. ogl and igl finish once per test and nowhere else, so
`--names` with their outputs, one after the other, labels the cuts with the tests. A frame dump is
63 MB, so the cuts go in batches (default 10, at most 64, gfxview's limit) and each dump is removed
once compared. `--jobs N` runs N `check.py` at once, each over its own share of the cuts and in its
own directory, and merges their lines: gt6's 739 GLperf cuts take 66 s with 8, and its 100 ogl and
igl cuts 11 s with 4.

GLperf finishes twice in most tests, and its output names no cut, so `python
tools/gltest/gpcuts.py RES TRACE` works out which test each cut belongs to from the run's
`res/gp_*.txt`, as GLperf's source calls glFinish (its comment): after the test's clear (`clear`)
and after the test (`draw`), but once for a compiled display list; once a texture object as
TexImageTest's texture objects load (`tri`); and when the window is closed, for another visual and
at each script's end (`close`). Each script starts at the first cut after its context's p.hi 13.
On gt6 it labels every cut, 100 to 838, each script's count as the trace has it.

| Column | Counts pixels where |
|---|---|
| `vis`, `vis1` | an RGB pixel's colour differs by 16/4095 or more in a channel, in the first or second buffer |
| `<16`, `<16_1` | it differs by less |
| `index`, `index1` | a colour-index pixel's index differs |
| `ciflag` | one is flagged colour index and the other RGB; their indexes (R's 12 bits) are compared too, into `index` (the flag is the models' own, which the hardware hasn't, and a colour-index window shows either through its colour map; venice JIT's raster writes an image's indexes unflagged, venice HLE flagged), so a cut isn't counted as differing for the flag alone |
| `popup`, `wid` | the popup planes or the window ID differ (both in word 0 of the plane words, one set for both buffers) |
| `depth`, `stencil`, `clipid` | the depth, stencil or clip ID differs |
| `accum` | the accumulation buffer differs (both bands) |
| `overlay`, `underlay`, `odid` | the plane words differ: the overlay's two banks (word 3), the underlay with its enable and clip IDs (word 2), or the overlay display ID with X's opaque-normal bits (both in word 0) (the frame buffer's sixth band) |
| `alpha`, `a<16` | the alpha planes differ (a's bits 15:4, either buffer: [re-raster.md](re-raster.md#destination-alpha)), by 16/4095 or more, or by less |
| `jit`, `hle` | (`--delta` only) how many pixels each replay changed since the cut before |

With `--delta` only the pixels that either replay changed since the cut before are compared, as a
frame probe compares them ("Injected probes"), so a test is judged by what it drew and not by what
earlier tests left; gt3's comparison is made so.

A cut whose first or second buffer differs beyond small colour differences gets `OUT/cutK.png`:
venice JIT, venice HLE and where they differ (white where equal, redder the further), over the
box around the differences.

**gt3's reads** (regress.py's "gt3 reads", 2026-12-04): gt3's trace replayed through venice HLE with
`GETEST_FAKEFB` (getest's made-up pixels, each saying where it was read from), and
`tools/re/hlereads.py` explaining every answer by the read's mode, as
`tools/re/probes/reads_gt3.txt` approves it (19 lines: every glReadPixels format and type ogl reads,
through u.hi 87 and u.hi 86, the depth as floats, and the X server's index reads). Under a second;
to approve a change, the new summary (`build/regress/reads/reads.txt`) becomes the file.
hlereads.py's depth floats are ge.u's, b + s D in single precision (venice HLE's
`RDK_DEPTHF` too).

**venice JIT's depth and stencil reads** (regress.py's "gt3 JIT reads", 2026-12-08): gt3's trace
through venice JIT's GEs on the same made-up pixels, every GE store to the packer kept
(`GETEST_MPGF`): ogl's three depth reads must give the packer ge.u's float of a made-up depth in
each of their 5,124 words, and its drawstencil read field 0 = 0x300 in each of its 8 entries, which
the packer makes the made-up stencil, 0x30 ([re-raster.md](re-raster.md#depth-and-stencil-reads)).
Under a second; nothing to approve (the numbers are in regress.py).

**X's ReadDisplay** (regress.py's "rd1 reads", 2026-12-07): no recorded trace has one, so
`tools/re/probes/rd1.txt` puts one into wm1 (spliced just before its 37th u.lo C3, as
`hleprobe.py` splices a probe; not a probe of its own, as `getest -t`, which the words probes
compare, doesn't make a host read's pixels): window IDs of the CIMODE, GAMMA and 8BIT layouts and
both buffers' colours under the reads, then re.so's own sequence, rows of 1 to 1280 pixels, a row
reaching past x = 1279, a fill between two reads of a row, and pixel words 1 and 10, which re.so
never reads. Two checks: venice HLE's answers on getest's made-up pixels against
`tools/re/probes/reads_rd1.txt` (hlereads.py's RAW rule: the four bands' made-up pixels set out as
`gfx/raster.asm` `raw_word` sets them, with no display tables; to approve a change, the new
summary `build/regress/rd1/reads.txt` becomes the file), and venice JIT's host reads against the
model's, the JIT's stream through `gfxview -S` under the validation layer and `rerast --snaps`,
every read's sum equal ([re-raster.md](re-raster.md#what-a-host-read-gets)). 32 reads; the
summary approved 2026-12-07 by Ty.

**Drawn at the last word** (regress.py's "last words", 2026-12-10): venice HLE has to draw an
image, a glyph or a line when its last word comes, not when the next command does
([re-hle.md](re-hle.md#drawn-at-the-last-word)). Two scripts are spliced into recorded states, as
`hleprobe.py` splices a probe: `tools/re/probes/lw1.txt`, X's images, text and circle (u.lo E0,
E1, E2, E4 and 54, u.hi 8B), into wm1 before its 37th u.lo C3; and `tools/re/probes/lw2.txt`, IRIS
GL's line and images (u.hi 15, 7E, 7F, 8A and 8B), into ep4 before its 500th polygon. A `mark` line
in them is a write of a VC bus address that nothing else there writes: it is no FIFO command, so it
ends none, and `getest -r` puts it into its stream where it comes. So the draw records between two
marks are what the commands between them had drawn by the second one: each image's must be there by
the mark after it, and the command that follows it, one that draws nothing, must add none. u.lo E4
and u.hi 8B come once more with a box's words (u.lo DD) after their last, and must draw what they
drew without. 13 commands, 0.3 s; nothing to approve.

**Video formats** (regress.py's "vof screens", 2026-12-07): promG's stream, drawn by gfxview with
`-q -W` under the validation layer, once as 1280x1024_60 and once with `--vof` for each of IRIX
6.2's `1025x768_60.u`, `1200x900_72.u` and `850x850_60.u` (small pixels), `800x600_60.u` (medium)
and `640x480_60.u` (large) (from `build/re/venice`'s files:
[re-venice-files.md](re-venice-files.md)). Each format's BMP has to be its size (rows padded to 4
bytes) and equal, row for row, to the 1280 x 1024 screen's bottom-left corner of that size, since
a smaller format shows the frame buffer image's lowest rows and leftmost columns
([re-display.md](re-display.md#video-formats-vof)); each validation log has to be empty. It waits
on promG's replay, a few seconds. promG's stream is in small pixels, so this checks the display
alone.

**Pixel sizes** (regress.py's "imp pixel sizes", 2026-12-07): SGI's one-RM multisample test `mstri`
(`build/diag62`'s `tbus_archive/1rm/mstri.gef` through gef2rast.py: 640x480_60 in large pixels,
0x8001 = 0x40, a clear of words 1 and 4-6 on blocks 0-7, then a fill of the samples' words 31-49)
drawn by rerast and by gfxview (`--vof 640x480_60`, its multisample store that size) under the
validation layer: the two the same plane by plane, nothing drawn outside 640 x 480, and colour
buffer 1 untouched. That is the fill programs' addresses by the pixel size
([re-raster.md](re-raster.md#tiles-pixel-sizes-and-the-rm-count)): read as small pixels, the
samples' fill would write buffer 1's words over 480 rows. Its layouts (0x8005, `rerast --pt`) are
0x4287, then 0x41C7, then 0x41DF to its end, which is multisample (8 samples, one 12-bit buffer), so
both models multisample it ([re-raster.md](re-raster.md#multisampling)). 0.1 s.

**Two and four RMs** (regress.py's "rms models" and "rms replays", 2026-12-09;
[re-raster.md](re-raster.md#tiles-pixel-sizes-and-the-rm-count)): SGI's `2rm/mstri` (1280 x 1024
in medium pixels, the multisample store's eight samples), `2rm/linesmooth` and `4rm/linesmooth`
(large pixels, the store's 16 samples, 320 MiB) drawn by rerast and gfxview at their count
(`--rms`), under the validation layer, the same plane by plane; and shad62's trace rewritten for
two and four RMs ([tools/re/rmcount.py](../tools/re/rmcount.py)) and replayed at that count
(`GETEST_RMS`, gfxview `--rms`) through venice JIT and venice HLE, its frames at three cuts the
same as one RM's, plane by plane, and venice JIT's GEs' 0x8001 and 0x418B the count's (0x20 and 8
on two, 0x40 and 4 on four). Drawn by one RM's raster instead, the two-RM replay's last frame
differs. 0.2 s and 0.8 s.

**Formats past 1280 x 1024** (regress.py's "vof large" and "vof large replays", 2026-12-09;
[re-raster.md](re-raster.md#formats-past-1280-x-1024)), at 1600x1200_60 on two RMs and 1920x1080_60
on four, gfxview under the validation layer, its logs empty:
- "vof large": promG's stream (its replay's, waited for), and SGI's `linesmooth` for that RM count
  moved into the part of the screen that 1280 x 1024 doesn't have
  ([tools/re/rastmove.py](../tools/re/rastmove.py)), drawn by rerast and gfxview (`--vof`,
  `--rms`) the same, plane by plane and as shown (`rerast`'s PNG, `-W`'s BMP); promG's screen the
  1280 x 1024 one in its lower left corner and nothing outside it; the moved picture the unmoved
  one.
- "vof large replays": shadow62's trace rewritten for that size and count, shad's window moved into
  the new part ([tools/re/rmcount.py](../tools/re/rmcount.py)), replayed through venice JIT and
  venice HLE. At 7/8 of the trace the two give the same frame buffer, plane by plane; at its end
  shad's picture in both colour buffers is the 1280 x 1024 one's, through venice JIT every pixel,
  through venice HLE none 16/4095 or more off (398 of each buffer's by 6/4095 at most, 1600 x
  1200: its floats at another place).

2.2 s and 2.8 s.

**Images that start off the screen** (regress.py's "images off screen", 2026-12-10;
[re-raster.md](re-raster.md#coordinates)):
- SGI's `img_x_prm_rm1` on one and four RMs, which has image spans that start left of the screen:
  drawn by rerast and gfxview the same, plane by plane, each of those spans' pixels on the screen
  having its own word's stencil; and the same picture again with its six spans that start on the
  screen made to end 2,560 columns on, past column 2559.
- The probes im2 and pz3, their windows moved from the start of their traces
  ([tools/re/rmcount.py](../tools/re/rmcount.py)), im2's 520 columns left, its images across the
  left edge, and pz3's 922 rows down, where rows of its zoomed images reach up over the bottom one:
  venice JIT's and venice HLE's scripts change the same number of pixels (2,924 and 144), and no
  plane differs by more than the probe's approval has.

0.8 s.

**An RM5's texture memory** (regress.py's "rm5 places", 2026-12-12;
[re-raster.md](re-raster.md#texture-memory-and-the-rm-type)): the probes tk1, t3d and cx1 (gt3) and
bc1 (gt6), with every texture place their commands give (u.hi 5E, 5F and 60, u.lo DA and 6D) moved
0x60000 units of 2 words into its bank, past an RM4's memory
([tools/re/rm5check.py](../tools/re/rm5check.py), which has tk2 as well). Replayed on an RM5
(`GETEST_RMTYPE=5`, gfxview `--rmtype 5`) through venice JIT and venice HLE, each moved probe leaves
every plane as the probe does at its own places on an RM4, pixel for pixel, and `rerast --rmtype 5`
draws venice JIT's moved stream as `rerast` draws the probe's; on an RM4 the moved probes draw
something else (3,600 to 72,104 pixels through venice JIT), so the check reaches the new memory. A
probe whose trace isn't here is skipped. The four run at once.

**Two pipes** (regress.py's "pipes twin" and "pipes displays", 2026-12-10;
[re-pipes.md](re-pipes.md)):
- "pipes twin": bt2's trace (IRIX 5.3's microcode) and shadow62's (6.2's, with its copies into
  texture memory and its host reads), each replayed into one pipe, and into two with pipe 1 5,000
  records behind pipe 0 (`getest`'s `GETEST_TWIN`), through venice JIT and venice HLE, all on one
  thread and on the emulator's threads (the pipe's, the GE workers). What a pipe puts out (the
  raster's words, the GEs' stores to the MPG side, the draw records) is counted and hashed, and for
  each trace and mode every pipe of every run has to have the same. Anything two pipes share that
  each should have of its own shows here.
- "pipes displays": promG's stream and click6's (their replays', waited for), drawn by pipe 0 and
  pipe 1 of one `gfxview`, in turns, under the validation layer: each pipe's frame buffer and screen
  as the stream's drawn alone, and the window's picture (`-O`) the two screens where the layout puts
  them and black elsewhere. Eight runs: side by side, swapped, stacked, at a place given in pixels
  and docked, then with pipe 0's display at 1600 x 1200 on two RMs, two of them with each pipe's
  Vulkan on a thread of its own.

1.6 s and 5.8 s by themselves.

**GL's layout in large pixels** (regress.py's "imp GL layout", 2026-12-07): live run vl3's trace
(`build/vof/live/vl3/vl3.mpgtrace`: the Crimson, IRIX 6.2, `--vof 640x480_60`, recorded through
venice JIT; the check is skipped where the trace isn't on disk) cut by `getest -c` at its shot 4,
ogl's window with every test drawn in OpenGL's visual 0x58 (0x8005 = 0x4410: the accumulation
buffer in pixel words 13-15, the depth in 16-17, the stencil in 18), drawn by rerast and by
gfxview (`--vof 640x480_60`, the format it was recorded in) under the validation layer: the two
the same plane by plane, the validation layer's log
empty, the depth ogl's clear, 0x7F800000, at more than half of the window's pixels (156,014 of
196,608), and poffset's cell a whole triangle, 2048 blue pixels, as gt6 draws it at 1280 x 1024.
That is the words past 15 of a single-sample layout
([re-raster.md](re-raster.md#tiles-pixel-sizes-and-the-rm-count)): with them dropped no depth is
cleared and the cell has 1024 blue pixels, and the check fails. 0.6 s.

**Multisampling's masks, lines and points** (regress.py's "ms masks", 2026-12-07): the commands in
regress.py's `MS_SCRIPT` spliced into live run vl4's trace (`build/vof/live/vl4/vl4.mpgtrace`; the
check is skipped where it isn't on disk) before ideas_ogl's glClear at byte 542,583,280, its window
in the 16-sample RGB 8/8/8 layout 0x4220 under COVGCtl 0x2A, run through venice JIT's GEs (`getest
-c`, cut before a closing glSampleMaskSGIS(1.0)) and drawn by rerast and by gfxview (`--vof
640x480_60`) under the validation layer: the two the same plane by plane, the validation layer's log
empty; four white quads on the black window, plain (4095), under glSampleMaskSGIS(0.3) (1011 where x
and y are even, else 1268: 4 and 5 of the 16 samples), under alpha to mask with alpha 0.25 (754, 3
samples) and with alpha to one and blending too (754), every pixel inside them so; and points and
lines with pixels partly covered (grey between black and white) as well as whole ones
([re-raster.md](re-raster.md#multisampling)). Its second row, "ms venice HLE" (2026-12-08), runs the
same trace through venice HLE (`GETEST_HLE`, `GETEST_VOF`: the store's size) into gfxview under the
validation layer: the quads and the lines and points as above, and every colour pixel of the window
within 16 / 4095 of the models' (all equal when written). It fails on venice HLE drawn
single-sampled ([re-hle.md](re-hle.md#multisampling)). Its third row, "ms operations" (2026-12-11),
is the fragment operations over the samples: the script's last lines draw a strip of (0.2, 0.6, 1.0)
in the upper half's right part and over it a quad blended (SRC_ALPHA, ONE_MINUS_SRC_ALPHA) at alpha
0.6, one under glColorMask(1, 0, 1, 1) and one under logicop XOR, and the check wants every pixel
inside them (two pixels in from their edges) at the value `MS_OPS` has for it, (0xAEA, 0x3D3,
0x858), (0xFFF, 0x999, 0) and (0xCCC, 0x666, 0xFFF), in venice JIT's model's frame and in venice
HLE's. ([re-raster.md](re-raster.md#the-program-in-a-multisample-layout) has the program that they
need.) Its fourth row, "ms tags" (2026-12-22), is a second frame from the same replays, cut after
the commands of regress.py's `tag_script`: twelve cells of the same window, in each a red quad near
the eye and then, but for the first, `glTagSampleBufferSGIX` (u.lo 85 {7, 0, 0}) in the cell's
scissor and a farther blue one. The cells are: no tag; the farther quad alone; a nearer one over it;
a farther one under it; the depth function GREATER; the pixel's samples in two halves by two sample
masks; one half alone; the colour cleared after the command; the stencil test; half the cell tagged;
a colour mask over a cleared cell; two frames one after the other. The check wants the two models
the same plane by plane, each cell as SGI's rule has it in them, and in venice HLE's frame the same
but for "one half" and "colour cleared", which its simpler rule draws otherwise and the check has as
they are ([re-hle.md](re-hle.md#multisampling)). Its fifth row, "ms colours" (2026-12-27), is a
third frame, from `place_script`: where a pixel covered in part takes its colour
([re-raster.md](re-raster.md#the-colour-of-a-pixel-covered-in-part)). It draws shaded triangles and
lines, and triangles blended by a shaded alpha over flat ones, each with a channel at 1.0 along an
edge and never under 0.4; a plane that wraps past 1.0 gives a pixel a colour that no point of its
shape has. The check wants the models the same and no such pixel in either's frame or in venice
HLE's; on the card, 2026-12-27, there was none, of 1,717 and 1,716. Its sixth row, "ms buffers"
(2027-01-01), is a fourth frame, from `buf_script`: 14 cells over a FRONT of one colour and a BACK
of another, a quad in each drawn into FRONT, BACK, both, NONE and LEFT, plain and then blended, a
copy from either buffer into the other, and a quad into both under a colour mask and under XOR. The
check wants the models the same, and each cell of both buffers, in theirs and in venice HLE's, the
colour that SGI's rule gives ([re-raster.md](re-raster.md#the-draws-buffers)). 6.6-7.4 s for the
first three rows, the replays of vl4's 542 MB most of it.

**Multisampled drawing two ways** (regress.py's "ms two ways", 2026-12-11,
[tools/re/msways.py](../tools/re/msways.py)): venice HLE draws a multisampled record in a pass of N
samples a pixel where the device can place the samples, else a fragment a pixel
([re-hle.md](re-hle.md#multisampling)), and the check draws the same frames both ways (`gfxview -M`
for the second) and compares them. The frame is backtrace's (`build/re/bt2.mpgtrace`, from its
first glClear to its second; the check is skipped where it isn't on disk) made multisampled by
injection (u.hi 44, 45 with the places IRIX 6.2 sends, and 4F): 8 samples of 12-bit colour on two
RMs and 16 of RGB 8/8/8 on four. The depth and stencil are cleared, the upper rows' colour cleared
under a scissor (tagged pixels with a colour), and over the frame a 6 x 5 grid of cells, each with
its own modes: blending (min, reverse subtract and two pairs of factors), the colour mask, logic
ops (xor, and under a mask), the depth test with and without writes, the stencil test and its ops,
culling, flat shading, alpha to mask and alpha to one, sample masks (one inverted), the alpha
test, the polygon stipple, both buffers, smooth lines and points. It
passes when the N-sample passes ran, no plane but the colour buffers differs, and no more than 100
pixels differ by over 64 / 4095: the edges' rounding differs, the device's interpolation against
gl.frag's of the grown triangle. 2026-12-11: 8 samples, 22,397 colour pixels differ, 122 by 16 /
4095 or more and 32 by over 64; 16 samples, 1,453, all by a step of RGB 8/8/8 (17) or more, 34 by
over 64. A stencil never stored, blending, logic ops and masks left out, or a tagged pixel's colour
lost each fails it (15,900 to 209,000 pixels over 64). About 2.5 s alone.

**Reverse subtract's alpha factors** (regress.py's "rsub alpha factors", 2026-12-11): eight 14-pixel
squares of (0.4, 0.2, 0.8, 0.25) over a ground of (0.6, 0.3, 0.1, 0.75), spliced into gt3's state at
ogl's copypixels cell (`build/gltest/live/gt3/gt3.mpgtrace`'s 13th glFinish, as probe da1: IRIX 6.2
patch 2739's ge.u, an RGBA window with alpha planes; the check is skipped where the trace isn't on
disk). One is drawn without blending; six under FUNC_REVERSE_SUBTRACT_EXT with an alpha factor,
(ZERO, SRC_ALPHA), (ZERO, DST_ALPHA), (SRC_ALPHA, ONE), (DST_ALPHA, ONE), (ONE_MINUS_SRC_ALPHA,
SRC_ALPHA) and (ONE_MINUS_DST_ALPHA, DST_ALPHA); and one (ONE, ZERO), which 6.2's rollups blend (0).
They run through venice JIT's GEs (`getest -c`, cut before a closing glBlendEquationEXT), are drawn
by rerast and gfxview under the validation layer, and run through venice HLE. It wants the two
models the same plane by plane, and each square's middle 8 x 8 pixels within 1 / 4095 of GL's
arithmetic in R, G, B and A in the models' frame (they truncate), and within 16 / 4095 in venice
HLE's. The operands: [re-raster.md](re-raster.md#reverse-subtracts-operands). 2.1 s alone.

**Round points** (regress.py's "rp models" and "rp venice HLE", 2026-12-22): 600 white points each,
at places from Python's `random` seeded with the sample count and of 25 sizes from 0.5 to 8 pixels
in turn, under u.hi 07 {1} ([round multisampled
points](re/hle-irisgl.md#uhi-07-1-word-round-multisampled-points)), spliced into three of vl4's
multisampled windows (`build/vof/live/vl4/vl4.mpgtrace`, IRIX 6.2 + patch 2739's microcode at
640x480_60; the check is skipped where the trace isn't on disk): IRIS GL's colour-index windows of 4
and 8 samples (half the points under `subpixel(TRUE)`) and ideas_ogl's RGB window of 16. The
kernel's commands for the GEs' memory come first, p.hi 09 {0} to {7} and p.hi 20 {0, 2, 8}: SGI's
code builds the round point tables in the context's window 2 (INFERRED as IRIS GL's ioctl 0x272C
sends them). The points run through venice JIT's GEs (`getest -c`, cut before u.hi 07 {0} or
glSampleMaskSGIS), are drawn by rerast and gfxview under the validation layer, and run through
venice HLE into gfxview. It wants the two models the same plane by plane, and every pixel of the
three windows in venice HLE's frame within 16 / 4095 of the models' (a colour-index pixel by its
index), with points lit and, at 16 samples, pixels partly covered. 2026-12-22, on the card
(validation log empty): 12,500, 10,000 and 8,000 pixels, every one the same; 1,326, 627 and 3,601
lit; the RGB window in all 17 levels of 16 samples, 2,548 of them between black and white; 19 s
alone, the three runs side by side. Without the paging commands venice JIT's GEs build the tables
over their own low memory and never leave SGI's routine (at the 159th point of 4 samples).

**Fast spheres** (regress.py's "sph GE words" and "sph venice HLE", 2026-12-22): eight spheres
through u.hi CC, D4 and D3 ([fast spheres](re/hle-irisgl.md#fast-spheres-uhi-cc-d4-d3)) with the
library's sphere texture (its rule for the shading, the highlight, the height and the edge), spliced
into ideas1's 800 x 800 window (`build/re/ideas1.mpgtrace`, IRIX 5.3's microcode, whose GEs draw
both of a sphere's triangles where 6.2 + patch 2739's and 6.5.22's fault at the second; the check is
skipped where the trace isn't on disk): three colours, a white sphere that cuts into the first, the
others apart or in front of each other, and one behind the eye. Both pipes run between two cuts
(`getest -c`) and the stream between them is read. "sph GE words" wants each sphere venice HLE draws
to be two of venice JIT's XY_Polys, its depth, depth radius and colour the triangles' passthroughs
0x800E, 0x800F and 0x800C-D bit for bit, and its corners theirs within 1 / 512 pixel (rerast
`--polys`); the sphere behind the eye drawn by neither. "sph venice HLE" draws venice HLE's frame
with gfxview under the validation layer and wants every pixel of the window in colour buffer 1, the
one ideas1 draws into there, within 16 / 4095 of a colour the HLE's rule allows (the texel at the
pixel's middle, or either one where the middle is within 1 / 16 texel of an edge; the nearer sphere,
or either where they are level). 2026-12-22, on the card (validation log empty): 14 XY_Polys for the
7 spheres in front, every word the same, the corners within 0.0017 pixel; 63,720 of the 640,000
pixels a sphere's, 8,460 allowing two colours, none 16 / 4095 or more from the rule's; 3.8 s alone;
where the white sphere and the first are both drawn, the first is nearer in 773 pixels and the white
in 3,384. The models can't check the picture: they don't have the image engines' program for
spheres, and venice JIT's model draws each sphere's two triangles as a textured square (black in the
corner pixels the rule leaves alone, other colours in those it shades).

**A stereo window** (regress.py's "ms stereo", 2026-12-23): two pictures of the OpenGL Multipipe
SDK's demo ([re-pipes.md](re-pipes.md#opengl-multipipe)), a molecule over the whole screen in a
double-buffered stereo window of 12-bit colour with 4 samples and a 24-bit accumulation buffer, the
layout 0x45A2 ([re-raster.md](re-raster.md#multisampling)). The trace, `build/ip25/run/mol1.trace`
(33 MB; the check is skipped where it isn't on disk), was recorded on 2026-12-22 through venice JIT
on the R10000 Onyx with four RM5s, and is cut at a glClear, with one picture in each colour buffer.
It runs through venice JIT's GEs (`getest -c`), is drawn by rerast and gfxview under the validation
layer, and runs through venice HLE into gfxview. The check wants the two models the same plane by
plane, 922,803 pixels lit in each colour buffer, and at most 4,000 of venice HLE's pixels in the two
buffers 16 / 4095 or more off the models'. The models take the colour of a pixel covered in part at
a sample inside ([re-raster.md](re-raster.md#the-colour-of-a-pixel-covered-in-part)) and venice HLE
doesn't: on the card (2026-12-27) 654,836 of its pixels differ, 4,000 of them by 16 / 4095 or more,
1,954 a buffer by the model drawn both ways. The check allows just as many, so another graphics
driver may need a few more.

`python tools/gltest/check.py --outputs A.txt B.txt` compares two runs' outputs test by test: the
`T` lines, so what the program itself saw. Two runs in the same mode should agree word for word;
a run through venice HLE against one through venice JIT shows what venice HLE still answers
differently.

## Injected probes

Some GL commands are in no recorded trace: what a program reads back from feedback, selection and
`glGet`, texgen, the integer forms, the texture commands between binds, glPushAttrib with the
GEs' stack in a window (the kernel's paging commands first), glDrawPixels' unsigned shorts. The
injected probes run them without a live run. `tools/re/hleprobe.py` replays a recorded trace up to
just before one of the program's own commands and then a short script of FIFO commands in place of
the rest (getest's `GETEST_SPLICE`), so the commands run in that program's GL state, through venice
JIT and through venice HLE, and compares them. A script is
[tools/re/splice.py](../tools/re/splice.py)'s format: one command a line, `TAG WORD...`, the tag in
hex (u.hi is 0x100 up, p.hi 0x300 up), floats written with a point. Each probe's result must equal
the one approved when it was written, so a change to either pipe that moves a probe fails until
someone has looked at it.

```
python tools/re/hleprobe.py [NAME...] [--jobs N] [--keep] [--approve]
```

The probes are `tools/re/probes/NAME.txt`, each listed in `tools/re/probes/probes.txt` with its
kind, its trace, the command it goes before (`TAG:K`, the K-th command of TAG; `TAG@R`, record R)
and its approved result. The replay ends at the script (a frame probe's one command later, for the
cut), so nothing the program does after it runs. A trace of a machine with other raster managers
than one RM4 is replayed and drawn with its own (`rms=4,rmtype=5` in the list), as without them a
window with samples has no memory for them. The numbers of the commands are the Crimson's and the
4D/480's in both files; for an Onyx's trace `hleprobe.py` puts in the RealityEngine2's
([gfx/hlefcg.inc](../gfx/hlefcg.inc)). There are four kinds:

- **words**: what the program could read back. `getest -t` replays it through each pipe and
  records the MPG's stores (`GETEST_MPGW`) with a marker before each FIFO command
  (`GETEST_WORDS`). `hleprobe.py` follows the output DMA's registers as the MPG takes them
  ([re-mpg.md](re-mpg.md)), to get the host-memory words each injected command writes. Every
  word venice JIT writes must be in venice HLE's memory once the same command is done. Words the
  HLE writes besides (an answer's padding) aren't counted, since nobody reads them. The result is
  `words=` (how many words the JIT wrote), `diff=` (how many differ) and `sig=` (the CRC-32 of
  their list, `build/hleprobe/NAME/diff.txt`). EXT_histogram's and EXT_minmax's answers (u.hi 91
  and 93) are compared as libGLcore takes them (`fold`): venice JIT's eight GEs each count the
  pixels they're dealt and venice HLE keeps one set, so the eight blocks are summed, or their
  least and greatest taken, in both before the words are compared.
- **reads**: the same for a script that reads pixels back. `getest -t` has no
  frame buffer and no MPG packer, so a words probe sees no pixel. Here `getest -r` answers the reads
  with made-up pixels, each of which says where it is and in which buffer (`GETEST_FAKEFB`). venice
  HLE sends those out itself; venice JIT's GEs store references to them into the packer
  (`GETEST_MPGF`), and [tools/re/mpgpack.py](../tools/re/mpgpack.py) makes of those stores the words
  that the MPG or the Onyx's board would send out, as `sys/mpg.asm` and `sys/fcg.asm` do. So every
  word of an answer is compared, its pixels too.
- **image**: what a script of images alone draws, without the graphics card.
  `getest -t` writes the draw list that gfxview would draw (`GETEST_RECS`, in
  [gfx/layout.py](../gfx/layout.py)'s words), and `hleprobe.py` lays its images out pixel by pixel,
  the later over the earlier. A draw record of anything but an image fails the probe, as what a
  fragment shader does with it can't be told here. The result is `jit=` and `hle=` (how many pixels
  each pipe's images cover) and, where they aren't 0, `vis` (pixels that one pipe alone draws, or
  whose colours are 16/4095 or more apart), `<16` (other colours that differ) and `state` (the same
  colour under other fragment operations). What the operations make of a pixel isn't compared.
- **frame**: what is drawn. It is replayed into gfxview through each pipe, under the
  validation layer with BREAK and sync (`tools/re/cutdraw.py`), and cut just before the script
  and just after it. The pixels the script changed, in either pipe, are compared plane by plane
  as check.py compares them ("Checking" above). The result is `jit=` and `hle=` (how many pixels
  each pipe's script changed) and each plane's count of pixels that differ. A difference beyond
  small colour differences is drawn into `build/hleprobe/NAME/cut.png`.

A probe passes when all of the following hold:

- `words=` and `jit=` are as approved.
- No count of differences is above the approved one.
- If the same number of words differ as approved, `sig=` matches too.
- The validation layer's log is empty.

A lower count is reported as `better`, to be approved. `tools/re/regress.py` runs every probe, 20 at
once, in its own process ([tools.md](tools.md#one-process)); the probes set its pace.

| Trace (not in git) | Program | Probes go before |
|---|---|---|
| `build/re/bt2.mpgtrace` | backtrace (OpenGL), 4D/480 | `172:1`, its first glFinish (and gst1, gcp1, gpo2, im2, so1, ef3, pp5, pp6, gcu1-gcu3, rt3, vg2, vgd2, fb4, rq1-rq4, glm1) |
| `build/re/hle/live/rec8.mpgtrace` | powerflip (IRIS GL), 4D/480 (recorded again 2027-01-01) | `086:12`, its twelfth acbuf, an `AC_RETURN` (and rp1, sb1, cp1, ip1, vf1, gm1, vg1, vgd1, fbi4) |
| `build/re/hle/live/hle9.mpgtrace` | chess (IRIS GL), 4D/480 | `149:1`, its first pick (u.hi 49) |
| `build/quake/qt3.mpgtrace` | GLQuake, the Crimson | `172:1`, its first glFinish (se2q, pa1q, pa1qb, gst2, gcp2, gpo3, so2-so4, cz2, ac2, bb1); `06D@28928555`, its 446th bind, a texture bound (the other frame probes) |
| `build/gltest/live/gt3/gt3.mpgtrace` | ogl (OpenGL), the Crimson | `172:K`, the glFinish of ogl's test K - 1, in that test's cell: 2 clear_mask (cm1), 5 poffset (po1, gpo1), 12 eval2 (ev1, ev2, qd1, qd2), 13 copypixels (zc1-zc3, cz1, cz3, rq6, im1, da1, rt2), 15 drawstencil (ds1), 16 drawdepth (zr1, dd1, dc1), 17 pixelmap (pm1), 21 accum (ac1, a24), 23 tex3d (t3d, tl1, tk1, tk2, lut2, cx1-cx3, lt1) |
| `build/gltest/live/gt5/gt5.mpgtrace` | ogl, igl and GLperf, the Crimson | `172:38`, the glFinish of ogl's test 37, bitmap, in its cell (bm1); `172:42`, ogl's colour-index window at ci_indexmask's finish (mc1, sx2); `172:46`, at ci_drawpixels' finish (ix1); `172:49`, the finish of igl's test 1, concave (cc1, cc2); `172:62`, igl's test 14, nmode (sc1, nm1); `172:65`, igl's test 17, rectcopy (rc1, op1, rw2, im3); `172:66`, igl's test 18, zread (pz3); `172:75`, igl's test 27, masks (mc3); `172:79`, igl's test 31, texgen (tgs1); `172:89`, igl's test 41, polymode (hol1, hol2, hol4, pp2, py2, py4, pk1, lc1); `172:93`, igl's colour-map window at ci_writemask's finish (mc2, sx1); `172:95` and `172:97`, at ci_light's finish (cl1-cl3; op2, rw1, iv2) |
| `build/gltest/live/gt6/gt6.mpgtrace` | ogl, igl and GLperf, the Crimson | `172:K`, the glFinish of cut K - 1 ([GLperf in both modes](#glperf-in-both-modes-gt6)): 80, in igl's texmag cell (bc1, lut1, cs1, sm1, rp2, sb2, cp2, ip2); 132, prim 15 (ln1); 134, prim 16 (wl2); 142, prim 20 (wl5); 144, prim 21 (wl1, ws1, py1, fb5, se3); 167, prim 33's clear (pp1, pp4, ef1, ef2); 693, pix 58's clear (pz1, pz2, pz4, rq5); 835, misc 41 (sc2); 837, misc 42's clear (bt1); `086:7`, the AC_CLEAR of igl's acbuf test, in its cell (a24i, da2, bb2, rz1); `191:1`, the first glGetHistogramEXT (u.hi 91) of ogl's histogram test, in its cell (hg1-hg6) |
| `build/re/ep4.mpgtrace` | electropaint (IRIS GL), the 4D/480 | `004:500`, before its 500th polygon (hol3, cc3, pp3) |
| `build/perf/load3d.mpgtrace` | ideas (IRIS GL), the 4D/480 with patch 918's microcode | `004:1`, before its first polygon (iv1) |
| `build/re/wm1.mpgtrace` | the X server and 4Dwm (IRIX 5.3), the 4D/480 | `0C3:37`, its 37th u.lo C3, a GC select (xl1, xl2, xp1, xp2, xc1, xc2, xs1, cr1) |
| `build/ip25/run/og1.trace` | ogl (OpenGL) on the R10000 Onyx, IRIX 6.5.22 | `187:7`, its seventh glReadPixels, in its first cell (rt1, gs1, lo1, po2) |
| `build/ip25/run/mol1.trace` | the Multipipe SDK's demo (OpenGL) on the R10000 Onyx with four RM5s, IRIX 6.5.22 | `087@4128391`, a glClear in its stereo window of 4 samples (ac3, uc1, py3) |
| `build/gltest/live/pbuf/pbuf.trace` | pbuf (OpenGL) on the R10000 Onyx with four RM5s, IRIX 6.5.22, recorded with `--jit` | `086@3979493`, a glClearAccum among its last copies, both drawables current (pb1) |
| `build/ip19/run/gr3.trace` | the X server's start on the Onyx (IRIX 6.5.22) | `1C6@1901064`, the end of one of X's glyphs (rp3, sb3, cp3, ip3: no GL program ran, so each script makes a context of its own first, with what libgl sends at its start) |

The approved results keep these differences, each one documented:

| Probes | Kind | What they run | Differences approved |
|---|---|---|---|
| fb1, fb2, fb3, fb3a, fb3b | words, frame | OpenGL feedback (u.lo E5 glRenderMode, BB glFeedbackBuffer, B6 glPassThrough, BC the bitmap and pixel tokens); glClear in feedback and select modes (fb3a; fb3b is its control, in render mode) | the JIT's stale texture-coordinate words, lit colours fed back unlit by the HLE, glBitmap's move, the raster position's default z ([re-pick.md](re-pick.md) "Differences the HLE keeps") |
| se1, se2, se2q | words | OpenGL selection: the name stack (u.lo B7-BA), hits flushed by glRenderMode | 5.3's seq one higher in the HLE (libGLcore drops it) |
| fbi1, fbi2, fbi3 | words | IRIS GL feedback (u.hi 48), passthrough (98), bbox2's answer (u.hi 08, 09) and select; clear and acbuf in those modes | a clipped colour a ulp off (fbi1); chess's lit colours and the JIT's texture words (fbi2) |
| fb5, fbi4 | words | feedback of surfaces that are cut, culled or under a polygon mode: OpenGL's on IRIX 6.2, where a polygon is clipped, by the program's planes too, and then its edges or corners are given (fb5, 38 cases); IRIS GL's on 5.3, where the mode counts for nothing, old-style and concave polygons among them (fbi4, 52) ([re-pick.md](re-pick.md#polygon-modes)) | none: 1,152 and 5,478 words |
| se3, pk1 | words | selection and picking, a name a case: the program's planes, culling, the polygon modes and how far past the region's edge a hit still counts, in OpenGL (se3, 29 cases) and IRIS GL (pk1, 42), whose points and character position go by the pixel ([re-pick.md](re-pick.md#the-pick-volume)) | pk1 6 of 50 words: every GE writes the character position's hit, venice HLE one |
| vf1 | words | every number form of IRIS GL's vertices, colours and texture coordinates in feedback (u.hi 48), a triangle each: shorts from either half of a word, integers, doubles ([re/hle-irisgl.md](re/hle-irisgl.md#the-short-integer-and-double-forms)) | 143 of 455 words: a colour's last bit (the integers' factor) and the JIT's stale texture-coordinate words, as fbi2's; measured 2026-12-31, not approved yet |
| gm1 | words | IRIS GL's relative moves, draws and polygons in feedback (`rmv`, `rdr`, `rpmv`, `rpdr`, floats and integers), with a translation, a scale or a rotation between a move and what is relative to it ([re/hle-irisgl.md](re/hle-irisgl.md#uhi-13-1e-move-draw-and-the-current-graphics-position)) | 60 of 677 words, of vf1's two kinds; measured 2026-12-31, not approved yet |
| vg1, vg2 | words | points a few hundredths to 1.6 of 1/1024 pixel from a line of the vertex grid, in x and in y, fed back: IRIS GL's grid under `subpixel(TRUE)` and `(FALSE)` (vg1), OpenGL's (vg2) ([re/hle-irisgl.md](re/hle-irisgl.md#uhi-2e-7-words-the-viewport-and-the-depth-range), [re/hle-opengl.md](re/hle-opengl.md#pixels-the-vertex-grid-lines-points)) | none (260 and 30 words); measured 2026-12-31, not approved yet |
| vgd1, vgd2 | frame | what is drawn from such places: quads whose left and lower edges lie at a pixel's centre, so that a cell of the grid decides about a column and a row of pixels, and lines with such ends: vg1's places (vgd1), vg2's (vgd2) | none of 25,400 and 810 pixels, drawn without a graphics card ([re-renderer.md](re-renderer.md#validation)) 2026-12-31; not run on a card yet |
| fb4 | words | OpenGL's integer and rarer forms in feedback: glVertex2i, 3i and 4i, glTexCoord1i, 2i and 4i, every form of glRasterPos (u.lo F3-F8) told by a bitmap's token, one of them outside the clip volume, and a curve whose texture coordinate has one component ([re/hle-opengl.md](re/hle-opengl.md#glrasterpos-and-glbitmap)) | 15 of 183 words, the JIT's stale texture-coordinate words, as fb2's; measured 2026-12-31, not approved yet |
| gget, tgget, tgget2 | words | glGet (u.hi E7) of texgen and the read buffer; glGetTexGen (u.lo 7E) | E7's count at word 1, 0 from the HLE: libGLcore reads only the values ([re/hle-opengl.md](re/hle-opengl.md) "Readbacks (not in bt2)"); two bad requests that libGLcore's checks never send |
| hg1-hg6 | words | IRIX 6.2's EXT_histogram and EXT_minmax (u.hi 22, 23, 91 and 93) in ogl's histogram cell (gt6, `191:1`), 16 x 4 RGB float images, one read of the tables and the values at the end of each: four images under RGBA tables of width 32 and an RGBA minmax, plain, zoomed 2 x 2, past the scissor box and at an invalid raster position (hg1); the transfer (R x 2, G + 0.25), then +-infinity, -0.5, 1.5, -0 and a denormal (hg2); LUMINANCE_ALPHA tables of width 16 with a LUMINANCE minmax, then an image with the histogram off (hg3); an ALPHA table with its sink, the minmax not counted (hg4); the tables emptied between two images and minmax mode 2 (hg5); sized formats, nothing counted (hg6) ([re/hle-opengl.md](re/hle-opengl.md#ext_histogram-and-ext_minmax)) | none: venice HLE's 1090, 1090, 322, 130, 578 and 66 words venice JIT's, folded; approved 2026-12-08 by Ty; live in vl11 and vl12, ogl's histogram test's own values under both ([re-hle.md](re-hle.md#results-live)) |
| tg62, cmat1 | words | IRIX 6.2 in ogl's context (gt3, `172:13`): glTexGen's modes and planes for S, T, R and Q, S's eye plane under a modelview of determinant 4, then glGetTexGen of each coordinate and pname (tg62); the colour matrix, libGLcore's matrix mode 4: a load, a multiply, a push past its two levels and a pop past its last, with glGet's COLOR_MATRIX_SGI and COLOR_MATRIX_STACK_DEPTH_SGI and glGetError after each, then MATRIX_MODE, the modelview (untouched) and the stacks' depths (cmat1) ([re/hle-opengl.md](re/hle-opengl.md#ulo-8b-1-word-glmatrixmode)) | none: venice HLE's 61 and 157 words venice JIT's (cmat1 leaves out u.hi E7's and E8's count, word 1, as `ignore=`); approved 2026-12-08 by Ty |
| gst1, gst2, gcp1, gcp2, gpo1, gpo2, gpo3 | words | glGetPolygonStipple (u.hi ED) before and after a stipple of 32 distinct rows; glGetClipPlane (u.hi E2) of planes defined under the context's modelview and under a translate and a scale, and of one never defined; glGet of the polygon offset's factor, bias and enable (u.hi E7 0x8038, 0x8039, 0x8037) after 6.2's u.hi 2B (gpo1), 5.3's u.hi 4A (gpo2) and 6.2's under glPushAttrib / glPopAttrib (gpo3); in bt2's state (5.3), GLQuake's and gt3's poffset cell (6.2) ([re/hle-opengl.md](re/hle-opengl.md#readbacks-not-in-bt2), [Polygon offset](re/hle-opengl.md#polygon-offset-uhi-2b-irix-62)) | the count at word 1 alone, which libGLcore doesn't read (as gget's): every value the GEs' |
| gcu1, gcu2, gcu3 | words | glGet's current values (u.hi EE, `venice_get_current`) in bt2's state (IRIX 5.3): EDGE_FLAG after glEdgeFlag(FALSE) and (TRUE), then glColor4f, glTexCoord4f, glRasterPos3f and a new colour and coordinate (gcu1); the context switched to colour index (u.hi 37 {0}, u.hi 50 {4095.0}), glIndexf(17.5), a glColor4f, glRasterPos3f and glIndexf(3) (gcu2); 96 glRasterPos3f (gcu3) ([re/hle-opengl.md](re/hle-opengl.md#readbacks-not-in-bt2)) | gcu3's z, the last bit in 13 of 96 (the GEs' order of float operations); every other word the GEs'; approved 2026-12-07 by Ty |
| glm1 | words | glGetLight and glGetMaterial (u.lo 7C and 7D) after glLight and glMaterial, floats and integers, under matrices, glPushAttrib and GL_COLOR_MATERIAL, and of a light that the program never set ([re/hle-opengl.md](re/hle-opengl.md#readbacks-not-in-bt2)) | 34 of 998 words, each in its last bit (the GEs' order of float operations); measured 2026-12-31, not approved yet |
| tg1-tg4 | frame | texgen's modes, planes given under every kind of modelview, its error paths, glTexCoord4's q | 16/4095 at most (3 pixels): the texture coordinates' precision and filtering's rounding |
| ni1, ni2, li5, li6, sp1 | frame | the integer forms (glNormal3i/s/b, glMateriali, glLighti, glLightModeli); a directional light that a spot cutoff never spots | li6 25/4095 at most, the 6.2 GEs' power table (the HLE keeps pow); sp1 under 16/4095 |
| pa1, pa1b, pa1q, pa1qb | frame | glPushAttrib(GL_ALL_ATTRIB_BITS) and glPopAttrib with the GEs' stack in a window: the kernel's p.hi 09 x10 and p.hi 20 {0, 3, 10} first (gt2's), then blending, culling, LINE polygons, the scissor, a small viewport, flat shading and a colour mask under the push, and quads drawn after the pop, in bt2's state (5.3's ge.u) and GLQuake's (6.2's); pa1b and pa1qb, the controls, draw the quads with nothing pushed | the smooth quad's colours 1/4095 apart (the shading's rounding; the controls have them, so each probe's result is its control's) |
| pa2, pa3 | frame | what lights after a glPopAttrib of GL_ENABLE_BIT, GL_LIGHTING_BIT or both, on 5.3 (pa2) and 6.2 (pa3): GL_COLOR_MATERIAL turned on, off or to another face or mode before, between and after, and an attenuated light's ambient changed in between; 160 cases, a front and a back each ([re/hle-opengl.md](re/hle-opengl.md#glpushattrib-and-glpopattrib-ulo-9f-a0)) | none |
| gsq1, vf2, ev3 | words | OpenGL's setters in the forms that no recorded program sends, each asked back by glGet (gsq1, and glFogiv's colour, vf2); every evaluator map in feedback (ev3) | the last binary digits; glGet's first word, which the library doesn't read |
| er1, er2 | words | what the GEs refuse of OpenGL's calls and with which error, and glGet after each, on 6.2 (er1) and on 5.3, which takes more (er2): the stencil's, blending's, the logic op's, the buffers', the lights', the materials', the fog's and texgen's values, and the matrix stacks past their depths ([re/hle-opengl.md](re/hle-opengl.md#errors)) | none: 1,037 and 1,001 words (without u.hi E7's and E8's count, `ignore=`); measured 2027-01-01, not approved yet |
| ov1 | frame | an OpenGL context of an overlay visual over a window's picture: glClear by index, mask and box, with DEPTH too, triangles, a bitmap, a line and a point, then the window's own context again ([re/hle-opengl.md](re/hle-opengl.md#make-current)) | none |
| iqm1 | words | IRIS GL's queries that no recorded program sends: getgpos, getvmatrix, gettmatrix and getmatrix in every matrix mode, getcolor | none |
| ch1 | frame | IRIS GL's characters under the z-buffer, the alpha test, a logic op, blending and write masks, in RGB and colour index, lit and after a colour (5.3) | the hidden alpha planes |
| cl4, cl5 | frame | IRIS GL's `clear` under a pattern, whole and under the screen mask, with the z-buffer and blending on, on 5.3 (cl4) and 6.2 (cl5) ([re/hle-irisgl.md](re/hle-irisgl.md#ulo-85-3-words-clear)) | none of 16/4095 |
| cl6 | frame | the patterned `clear` in igl's RGB window (gt5 `172:89`, 6.2) under `RGBwritemask`, a channel each, four bits of each and none, and with a logic op, the alpha test, blending, the depth test and stencil planes, which it doesn't heed ([re/hle-irisgl.md](re/hle-irisgl.md#ulo-85-3-words-clear)) | none; `raster.c` equal to venice JIT |
| zc4 | frame | IRIS GL's `rectcopy` under `rectzoom` right after an image in PUPDRAW or OVERDRAW, in NORMALDRAW and in the planes | none of 16/4095 |
| t1, t1b, t2 | frame | the texture commands between binds (u.lo D4, D7, DA, u.hi 9D) | GLQuake's own small differences (t1b, the control: 9/4095 at most); ties in nearest sampling (t1: 42 pixels, 32 to 160/4095, and 103 at 16 to 18); u.hi 9D's clamps alone, black in the JIT (t2) ([re/hle-opengl.md](re/hle-opengl.md), "Checked by injection" under the texture commands) |
| dp1, dp2 | frame | glDrawPixels' unsigned shorts (u.hi 8B with 64-bit pixels; the GE_PIXMODE words and u.hi F6 before each): GL_RGBA and GL_ABGR_EXT 16 x 16 images with drawushort's data, and a 5 x 3 GL_RGBA image with a skip of 16 and a 64-bit row pad, in bt2's state (dp1) and GLQuake's (dp2); dp2 also GL_LUMINANCE_ALPHA's unsigned shorts and bytes, GL_RGB's bytes and unsigned shorts, GL_LUMINANCE's bytes, GL_RED, GL_GREEN, GL_BLUE, and GL_RGBA's unsigned shorts and bytes under GL_UNPACK_SWAP_BYTES | none ([re-cp.md](re-cp.md) "The unpacker") |
| zc1, zc2, zc3 | frame | glCopyPixels zoomed (u.hi 2A, 89, FF): (2, 1.5) and (2, -1.5), (-2, 1.5), (-2, -1.5), from copypixels' 16 x 16 source ([re/hle-opengl.md](re/hle-opengl.md#uhi-89-glcopypixels)) | none |
| cz1, cz2 | words | IRIX 6.2's question before a zoomed glCopyPixels (u.hi 2A) and the GEs' answer in the rdata page: 44 questions in copypixels' cell (zooms of each sign, fractions, 0, -0 and 8, raster positions on and beside the source, half-pixel ties, 1 x 1, 0 x 0 and 64 x 48 sources) (cz1), 17 in GLQuake's double-buffered window, the drawn and read banks with sources that overlap any destination or none (cz2) ([re/hle-opengl.md](re/hle-opengl.md#uhi-2a-the-zoomed-copys-question)) | none (venice HLE's 132 and 51 words venice JIT's); approved 2026-12-08 by Ty |
| cz3 | words | the same question after a glBitmap that moved the raster position by a fraction of a pixel | none (30 words); measured 2026-12-31, not approved yet |
| ev1, ev2 | frame | the evaluators (u.hi B9, 0E, BF, 0F-11, F2, u.lo 76, 39): a curve's colour map on a line strip, then a quad with no colour command (ev1); lit saddles without a normal map, with one, under AUTO_NORMAL, with both, then a quad (ev2) ([re/hle-opengl.md](re/hle-opengl.md#evaluators-uhi-b9-0e-f2-ulo-76-39)) | ev1's line: 22 pixels under 16/4095; small colour differences |
| qd1, qd2, qdi1, fbq1 | frame, words | quads split by their vertices' normals: GL_QUADS unlit and lit (qd1); a GL_POLYGON of 4, flat GL_QUADS and GL_POLYGON, a GL_QUAD_STRIP quad, two quads in one GL_QUADS (qd2); IRIS GL's polygon of 4 and qstrip quad in powerflip's context (rec8: qdi1); the triangles' vertex order in OpenGL feedback (bt2: fbq1) ([re/hle-opengl.md](re/hle-opengl.md#how-the-ges-assemble-each-mode)) | small colour differences; fbq1's 54 words, the JIT's stale texture-coordinate words, as fb2's |
| pm1 | frame | glPixelMap (u.lo B5, u.hi 95) and MAP_COLOR on the float path: maps of 7, 3, 33 and 2 entries, bytes, scales and biases, floats at the ties and special values, the maps reset ([re/hle-opengl.md](re/hle-opengl.md#glpixelmap-and-map_color-ulo-b5-uhi-95)) | none |
| zr1 | words | glReadPixels' GL_DEPTH_COMPONENT floats (u.hi 7C, 87, FF) | none: under `getest -t` neither model reads pixels back, so the words for the reads (the floats are regress's "gt3 reads": `tools/re/hlereads.py`) |
| ac1 | frame | IRIX 6.2's accumulation buffer, its size from u.lo BD's word 8: glClearAccum, glClear(GL_ACCUM_BUFFER_BIT), glAccum(GL_RETURN, 1.0) ([re/hle-opengl.md](re/hle-opengl.md#glaccum-ulo-86)) | none ([re-raster.md](re-raster.md#the-accumulation-buffer)) |
| ac2 | frame | which colour buffers glAccum reads and writes, in GLQuake's state (qt3 `172:1`) with an accumulation buffer of 12 bits, then of 24: GL_LOAD and GL_ACCUM from either buffer with the other, both or none drawn into, GL_RETURN into one, the other, both, LEFT and none, one under blending and one under a colour mask, which it ignores (ge.u's program has neither); the first with bank 0 on display, the second with bank 1 ([re/hle-opengl.md](re/hle-opengl.md#glaccum-ulo-86)) | none |
| ac3 | frame | the accumulation buffer in a multisampled window (mol1): a single-buffered one of 4 samples with 12 bits, then a stereo one with 24, a half of the screen each: cleared, loaded, accumulated and returned, and a shape drawn over what was returned, whose edges show the samples ([re-raster.md](re-raster.md#the-accumulation-buffer)) | none past 16/4095 |
| ds1 | frame | glDrawPixels(GL_STENCIL_INDEX) (u.hi 8B after u.hi 7C 0x0B 8): unsigned bytes under glStencilMask(5), unsigned shorts, then a quad through the stencil test ([re-raster.md](re-raster.md#image-writes-and-the-vertical-zoom)) | none: both write GL's values (the index's low 8 bits through the mask) |
| cm1 | frame | glClear under glColorMask (u.lo A4, u.lo 87) in clear_mask's cell, a quarter each under the scissor: G alone, R and B, no channel, R, G and B with the stencil ([re-raster.md](re-raster.md#masked-writes-glclear-under-glcolormask)) | none: both keep the masked channels (GL's) |
| dd1 | frame | glDrawPixels(GL_DEPTH_COMPONENT, GL_FLOAT) (u.hi 8A after u.hi 7C 0x0B 9) in drawdepth's cell: a red 8 x 8 image under GL_LESS against the cell's depth, a blue 8 x 4 one zoomed (2, 1.5) under GL_ALWAYS, then a quad at window depth 0.4 under GL_LESS that shows the depths they left ([re/hle-opengl.md](re/hle-opengl.md#uhi-8a-the-float-path)) | 3,734 pixels' depths, all within 2^8 of 2^32 (the GEs' arithmetic against the HLE's single precision, the images' and the quad's); the colours equal |
| dc1 | frame | The depth images' colour (u.hi 8A after u.hi 7C 0x0B 9) in drawdepth's cell: over a grey ground drawn under GL_ALWAYS, eight 8 x 8 float images of depth 0.3 under GL_ALWAYS, each in its own raster colour, the last two blended (SRC_ALPHA, ONE_MINUS_SRC_ALPHA) by glColor4f's alpha, 0.5 and 0.3 ([re/hle-opengl.md](re/hle-opengl.md#depth-images-colour)) | the images' 512 depths, each 64 apart (the GEs' arithmetic against single precision, as dd1's); every colour word venice JIT's, ge.u's 4095 c x 4096 modulo 8192 a channel: (0.3, 0.7, 0.25) drawn (2048, 2048, 4095), alpha 0.5 opaque and 0.3 a half; approved 2026-12-08 by Ty; live in vl10, copydepth's cell venice JIT's ([re-hle.md](re-hle.md#results-live)) |
| t3d | frame | 3D textures (u.hi 5F with a depth; u.lo 6D's type 0x209 or 0x204; glTexCoord3f, u.lo 2C; r's wrap, u.lo D7 {4, ...}): a 32 x 8 x 2 `RGBA_8` texture magnified under NEAREST, minified under LINEAR with r wrapping and magnified under LINEAR with r clamped, then a 16 x 4 x 8 `I_12A_4` one in perspective ([re-raster.md](re-raster.md#3d-textures)) | one column of NEAREST ties (6 pixels: s 19.996 texels, the JIT's 19, the HLE's 20), 60 pixels one 8-bit step apart (16/4095: the fractions of s and r rounded the other way) and 11 one 12-bit unit apart; the 16-bit quad every pixel the JIT's |
| tl1 | frame | the texture load's float-path fields (u.hi 5F through the CP's `WR.D POP.SW`): four 8 x 8 loads in tex3d's cell, GLperf's 64-bit field, GLQuake's merged blue, GL_RGBA unsigned shorts and GL_RGBA bytes under the swap ([re-cp.md](re-cp.md#the-float-paths-fields)) | none: venice HLE draws venice JIT's 2,304 pixels exactly, every texel the CP rule's |
| bm1 | frame | glBitmap's u.lo AF through the swap modes in bitmap's cell: a 24 x 16 tile MSB first with the rows' first bit 16 (two words a row, GLperf's form), a 16 x 8 one LSB first (a word a row) and a 20 x 12 one LSB first from bit 5 ([re-cp.md](re-cp.md#ulo-afs-two-word-rows-glbitmap)) | none: both draw GL's image exactly (261 pixels) |
| hol1, hol2, hol3, hol4 | frame | polymode (u.hi 3C) as both releases' ge.u draw it: HOLLOW's surfaces, each triangle in the GEs' three stencil passes (a pentagon, a tmesh, a quad strip, LINE_FAST after HOLLOW: hol1; under linewidth 3 and linestyle 0xF0F0, a polygon of 4: hol2), LINE_FAST after each mode on IRIX 5.3 (hol3), LINE's polygons under flat shading, a pentagon stippled (hol4) ([re/hle-irisgl.md](re/hle-irisgl.md) "polymode") | the bands' end pixels at vertices, a pixel past or short of the GEs' E3 / E4, and one or two 8-bit steps of the edges' shading (hol1 16 pixels past 16/4095 and 712 under it, hol2 4 and 355); hol3 and hol4 none |
| py1, py2, py3, py4 | frame | how polygon modes, lines and points are drawn, a rule a cell: smoothing, stipples, widths under 1/2, corners drawn once, the outline of a surface that a plane cuts, two-sided lighting under either front face, lines and points cut by a plane, and in IRIS GL old-style and concave polygons: OpenGL's (py1) and IRIS GL's (py2) on IRIX 6.2, and the same in multisampled windows, OpenGL's on 6.5.22 (py3) and IRIS GL's in one without stencil bits (py4), with round points in both ([re-hle.md](re-hle.md#polygon-modes)) | single pixels at corners and cuts: 39 of 13,946 pixels past 16/4095, 107 of 79,352, 20 of 127,540 and 16 of 73,266 |
| lc1 | frame | IRIS GL's strings under lighting on IRIX 6.2: lit ones come out in the last unlit one's colour; `lmcolor` AD, blending, the z-buffer ([re/hle-irisgl.md](re/hle-irisgl.md#text-and-the-raster-position)) | none |
| uc1 | frame | user clip planes in a window of 4 samples and, with multisampling off, in the same one: a quad cut by one plane and by two, a triangle in perspective, lines and points on either side of a plane ([re/hle-irisgl.md](re/hle-irisgl.md#user-clip-planes-ulo-93-5-words-uhi-30-2-words)) | 31 of 349,332 pixels past 16/4095, along the cuts |
| cc1, cc2, cc3 | frame | concave polygons (u.hi 39) in a 4 x 3 grid: igl's star, a U, the star clockwise, squares with repeated and collinear vertices, a comb, a wavy polygon of 143 vertices, a staircase, a pentagram, a figure of eight, a dart of 4 (cc1 on IRIX 6.2, cc3 on 5.3); old-style outlines (u.lo 52), flat shading, polymode HOLLOW and LINE (cc2) ([re/hle-irisgl.md](re/hle-irisgl.md#concave-polygons)) | cc1 and cc3 none past 16/4095; cc2's 194 pixels at the outlines' and bands' ends (the HLE 23 more), 46 of them where the JIT's colour passes 4095 at a vertex of 0xFF and wraps to 0 (OPEN) |
| mc1-mc3 | frame | Clears under the masks, a quarter each under the scissor or screen mask: mc1 OpenGL's colour-index glClear under glIndexMask 0xF0, 0x0F and 0xFFFF and glClear(COLOR \| DEPTH) under glIndexMask(0) and glDepthMask(FALSE), from a known start of plain clears (the cell's own middle rectangle differs: the third vertex past u.hi 50's clamp); mc2 IRIS GL's colour-index `clear` under `writemask` 0xF0, 0x0F, 0 and 0xFFF; mc3 IRIS GL's RGB `clear` under `wmpack` (G alone, R and G) and `RGBwritemask(0x0F, 0xF0, 0x3C)`, `czclear` under `wmpack(0)` and `zwritemask(0)`, and `zclear` under `zwritemask(0)` ([re-raster.md](re-raster.md#masked-writes-glclear-under-glcolormask)) | none: venice HLE equal to venice JIT in every pixel, each quarter ge.u's rule |
| sc1 | frame | IRIS GL's `sclear` (u.lo 85 {1, 1, v}) in a window with 8 stencil planes: a polygon writes stencil 0x5A, then `swritemask(0x0F)`, a smaller screen mask and `sclear(0xA3)`; another `sclear` with u.hi 3E's stencil bits 0; the stencil shown through SF_EQUAL ([re/hle-irisgl.md](re/hle-irisgl.md#ulo-85-3-words-clear)) | none: both write 0x53 and 0x03 inside the mask, nothing outside it or with no stencil bits |
| nm1 | frame | IRIS GL's scale command and the normal matrix (ge.u's GE_SCALE): igl's lit dome under scale(0.2, 0.64, 1.0), scale(0.25, 1.0, 2.0) then scale(0.5, 0.5, 0.5), multmatrix diag(0.2, 0.64, 1.0) and scale(-0.2, 0.64, 1.0) ([re/hle-irisgl.md](re/hle-irisgl.md#normals-the-normal-matrix)) | each dome the JIT's shape; 695 pixels a dome (826 in the second) at the specular peak, blue at most 26/4095 (35): the GEs' power table against the HLE's pow |
| tgs1 | frame | IRIS GL's sphere map (texgen TG_SPHEREMAP, u.hi 6A / 69) in igl's texgen cell: igl's dome with s and t sphere-mapped under scale(0.2, 0.64, 1.0), scale(0.25, 1.0, 2.0) then scale(0.5, 0.5, 0.5), multmatrix diag(0.2, 0.64, 1.0) and a uniform loadmatrix 0.4 I ([re/hle-irisgl.md](re/hle-irisgl.md#uhi-69-6a-texgen)) | 67 isolated pixels: POINT sampling's ties at texel boundaries |
| rc1 | frame | IRIS GL's `rectcopy` (u.hi 89, u.hi FF) under `rectzoom` in igl's rectcopy cell: 18 copies of a 16 x 16 Gouraud source, every pixel its own colour, on a grey ground, at 1.4995, 0.5 x 0.75, 3.7 x 2.5, -2 x 1.5, 2 x -1.5, -1, -2 x -1.5, 1.25 x 1.1, -0.5 x 1, 0 x 1, 1 and 2 x 1.5, of its 15 x 13 corner at 2 x 1.5, -2 x -1.5 and 1, and under PM_TTOB at 1, 2 x 1.5 and 2 x -1.5 ([re/hle-irisgl.md](re/hle-irisgl.md#uhi-89-then-uhi-ff-rectcopy)) | none past 16/4095: the HLE's Gouraud source within 16/4095 of the JIT's in 225 of its 256 pixels, and the copies with it |
| rw1, rw2 | frame | IRIS GL's `rectwrite` (u.hi 7E: ten words, then 16-bit pixels) in igl's colour-map window (rw1: 23 images of 7 sizes from 40 x 3 to 16 x 16, one from an odd halfword, unzoomed, under eight zooms and under PM_TTOB at ten) and its RGB window (rw2: nine images, widths 1 to 32, two bytes that differ) ([re/hle-irisgl.md](re/hle-irisgl.md#uhi-7e-rectwrite)) | rw2 none; rw1's 91 pixels the 7 x 3 images from an odd halfword: the HLE skips word 4's 16 bits (GUESS), the JIT's CP model doesn't |
| op1, op2 | frame | IRIS GL's old-style polygons (u.lo 52) under `setpattern`, drawn in the glyph mode (0x418E = 2 before each triangle): a rectf, polfs of 5, 14 and 26 vertices, a bgnpolygon triangle and a thin old-style one under an asymmetric pattern, then a rectf after `setpattern(0)`; op1 in igl's RGB window, op2 in its colour-map window ([re-raster.md](re-raster.md#polygon-pattern)) | none: both models pattern the triangles and stipple the outlines as venice HLE does |
| po1 | frame | glPolygonOffsetEXT (u.hi 2B, glEnable 0x8037): coplanar copies offset forward and moved back by 0.9 and 1.1 of the GEs' offset under GL_LESS, for the bias and for the factor on a slope in x and y ([re/hle-opengl.md](re/hle-opengl.md)) | the depths' few units (the two models' planes); both draw the 0.9 copies and not the 1.1 ones |
| cl1, cl2, cl3 | frame | colour-index lighting (venice HLE's `lit_ci`) in igl's colour-map window, igl's dome in twelve viewports: changes of the model, the lights, the material, two-sided and flat (cl1); the shininess of materials sent after the light (cl2); the general path, two and three lights, local ones, attenuation, a spot (cl3) ([re/hle-irisgl.md](re/hle-irisgl.md#colour-index-lighting)) | the GEs' table steps, which pow doesn't take (Ty, 2026-11-28): an index either way, up to 5 higher under the one-light path in cl1's cell of indexes (1000, 4000, 4095); 7,543, 3,656 and 3,087 indexes |
| ix1 | frame | OpenGL's colour-index images: u.hi 8B's indexes through INDEX_SHIFT, INDEX_OFFSET and I_TO_I in ogl's colour-index window ([re/hle-opengl.md](re/hle-opengl.md#colour-index-images)) | 4,087 pixels' colour-index flag; the indexes equal |
| pp1, pp2, pp3 | frame | polygon mode POINT's point size: glPolygonMode(GL_POINT) in GLperf's prim state, squares max(size, 1) + 1 wide (pp1, smooth points under the POINT_SMOOTH GLperf leaves on: their coverage in the alpha planes); polymode(PYM_POINT) on IRIX 6.2 (pp2, igl) and 5.3 (pp3, electropaint), the size as sent ([re/hle-opengl.md](re/hle-opengl.md#glpolygonmode-ulo-9d)) | pp1's 39 alpha planes, a coverage entry apart at the larger sizes (approved 2026-12-06 by Ty) |
| pp4, pp5, pp6 | frame | polygon mode POINT's squares at sizes 0.5 to 10: with POINT_SMOOTH off in GLperf's prim state (pp4, IRIX 6.2, and 1.2, 1.7, 2.2, 2.7, 3.3, 4.4 and 5.6, which tell rounding from a ceiling) and in bt2's (pp6, 5.3), int(size + 1/2) wide, as GL_POINTS'; with it on in bt2's (pp5), max(size, 1) + 1, as 6.2's (pp1) ([re/hle-opengl.md](re/hle-opengl.md#glpolygonmode-ulo-9d)) | none: venice HLE equal to venice JIT in every pixel and plane; approved 2026-12-07 by Ty |
| ef1, ef2, ef3 | frame | glEdgeFlag (u.lo BE) under glPolygonMode(GL_LINE) and (GL_POINT): independent triangles flagged 111, 101, 010, 000 and 001, quads 1010, 0101 and 1110, polygons 10101 and 00001, the same at size 4 under POINT, in GLperf's prim state (ef1, IRIX 6.2) and bt2's (ef3, 5.3); the flag set outside glBegin for later glBegins, changing within ten triangles, and strips, a fan and a quad strip under FALSE (ef2) ([re/hle-opengl.md](re/hle-opengl.md#glpolygonmode-ulo-9d)) | ef1's two pixels on a polygon's edge (a line's tie) and 65 alpha planes, the size-4 smooth squares' coverage a table entry apart, as pp1's; ef2 and ef3 none; approved 2026-12-07 by Ty |
| pz1, pz2, pz3, pz4 | frame | glPixelZoom on IRIX 6.2's u.hi 8B images: where the GEs put each pixel and row at zooms -2.5 to 2, in GLperf's pix state (pz1, pz2, pz4) and igl's zread cell (pz3) ([re/hle-opengl.md](re/hle-opengl.md#gldrawpixels-and-glpixelzoom-uhi-8b-8a-84)) | none |
| rq1 | words | OpenGL's raster position, as glGet gives it: when it is valid, its place on the grid, glBitmap's moves to 1/1024 pixel, a glViewport after it, a new context ([re/hle-opengl.md](re/hle-opengl.md#glrasterpos-and-glbitmap)) | none (1,397 words); measured 2026-12-31, not approved yet |
| rq2, rq5 | image | where glDrawPixels' images go: u.hi 8B and 8A at raster positions near half a pixel, after glBitmap's moves, and past a viewport's edges with and without the scissor test (rq2); u.hi 8B zoomed on IRIX 6.2, in GLperf's pix state (rq5) ([re/hle-opengl.md](re/hle-opengl.md#clipping), [the zoom](re/hle-opengl.md#gldrawpixels-and-glpixelzoom-uhi-8b-8a-84)) | none (500 and 809 pixels); measured 2026-12-31, not approved yet |
| rq3, rq6 | frame | the same of bitmaps, copies and zoomed 8A images on IRIX 5.3, which sends a rectangle a pixel (rq3), and of glCopyPixels zoomed on 6.2 (rq6) | rq3: every pixel where the JIT has it, 2,652 of the 5,526 one step of 4095 apart; rq6 none (1,134 pixels); measured 2026-12-31, not approved yet, without a graphics card |
| rq4 | frame | blended bitmaps and alpha-tested images past the viewport's edges, which venice HLE draws as points, and a rectangle that ends there | 61 of 18,582 pixels, drawn without a graphics card 2026-12-31; not run on a card yet |
| bt1 | frame | OpenGL glBitmap under texturing: the texture coordinate the GEs give its fragments, in GLperf's BitmapTest state (misc 42) ([re/hle-opengl.md](re/hle-opengl.md#glrasterpos-and-glbitmap)) | none |
| ln1 | frame | smooth OpenGL lines: the GEs' colour planes along a line, in GLperf's prim state ([re/hle-opengl.md](re/hle-opengl.md#pixels-the-vertex-grid-lines-points)) | 13 pixels past 16/4095 and 1,018 under it, as approved (2026-12-05) |
| sx1, sx2 | frame | smooth lines and points in colour-index windows, where an index's low four bits are the coverage: widths and sizes under both filters, flat, shaded and stippled lines, strips and a write mask in igl's 12-bit window (sx1); the same under the hints, smooth polygons, polygon modes and the depth test in ogl's 8-bit one (sx2) ([re-raster.md](re-raster.md#antialiasing)) | 10 and 31 indexes one step apart |
| wl1, wl2, wl5, ws1 | frame | aliased OpenGL lines in GLperf's prim states: width 2 at 45 degrees each way and near it, a tie taken as x-major (wl1); width 3 in the 8 directions (wl2); width 1 at exact ties, the stipple off (wl5); width 2 stippled, the count along the major axis (ws1) ([re-raster.md](re-raster.md#line-stipple)) | wl5's 24 pixels: ties the GEs' rounding of E decides (CONFIRMED from the raster words) |
| sc2 | frame | glCopyPixels onto itself (u.hi 89 with the raster position on its source) in GLperf misc 41's colour-index window: the 10th copy again, then under INDEX_OFFSET 16, a 32 x 32 one under INDEX_SHIFT 1, a 16 x 16 one, and a 16 x 16 copy one pixel to the right ([re-raster.md](re-raster.md#copies-onto-themselves)) | none: both leave the first four copies' pixels as they were and change the last copy's 256 alike |
| im1, im2, im3 | frame | images and copies through the fragment operations ([re-raster.md](re-raster.md#images-fragment-operations)), 16 cases each on a ground of (0.6, 0.3, 0.1, 0.75): u.hi 8B under blend functions (SA, 1 - SA), (ONE, ONE), the constant colour, the logic op XOR, MAX, two colour masks, the stencil test (EQUAL over half a slot) and an image writing the stencil; u.hi 8A under the alpha test, the depth test, LINEAR fog and an image writing the depth (the GEs' points); u.hi 89 copies under (ONE, ONE) and the stencil test (im1 in ogl's copypixels cell, IRIX 6.2; im2 the same in bt2, 5.3); IRIS GL's `lrectwrite`, `writeRGB` and `rectcopy` under `blendfunction`, `logicop`, `wmpack`, the stencil, `afunction` and `zbuffer` (im3, igl's rectcopy cell) | none: venice HLE draws venice JIT's pixels but for 128 under 16/4095 (im1, im2) and 72 depths (the half-slot quads' planes, up to 51 units); every slot within 26/4095 of GL's result in both |
| tk1, tk2 | frame | u.hi 5F's texel kinds no trace has (word 9's low byte, `DST_TEXEL_*`), each loaded 8 x 8 (one 8 x 8 x 4), bound as libGLcore binds its kind (u.lo 6D) and drawn NEAREST, white, blended over grey in tex3d's cell: `IA_8` of one component, `RGB_5`, `RGBA_4` of bytes and `I_12A_4` of two components (tk1); `IA_12`, `RGB_12`, `RGBA_12` and a 3D `RGBA_12` texture (tk2) ([re-raster.md](re-raster.md#texturing-on), [re/hle-opengl.md](re/hle-opengl.md#glteximage2d-from-patch-0918-uhi-5f)) | 981 pixels (tk1) and 978 (tk2) one 12-bit unit apart, venice JIT's the lower, where a quad blends (the blend's rounding; none in `RGB_5`'s and `RGB_12`'s opaque quads); every pixel within 0.11 / 255 of GL's colour in both (measured before the filter had 12 bits) |
| a24, a24i | frame | the 24-bit accumulation buffer (acsize 24): a24, OpenGL in gt3's accum cell, given one by u.lo BD's word 8 (24 for 12): glClearAccum and glClear, two smooth triangles, then a quarter each under the scissor of GL_LOAD, GL_MULT (2.5, -1, 0.6, 0, 1, -2.5, -0.25), GL_ADD, GL_ACCUM and GL_RETURN (1.0 and 1.5); a24i, IRIS GL in igl's acbuf cell (gt6): AC_CLEAR -40, a smooth polygon, then every operation and sign, a quarter each under scrmask ([re-raster.md](re-raster.md#the-24-bit-buffer)) | a24: none visible, 3,036 pixels under 16/4095 (the triangles' shading, a 12-bit step) and 4,624 accumulators apart, where the colours they accumulate are; a24i: 1,584 pixels at 16/4095 and 928 under, venice HLE's polygon one 12-bit step off venice JIT's (3,840 of its 3,969 pixels) carried by IRIS GL's units, every pixel of both the 24-bit arithmetic on its own colours |
| xl1, xl2 | frame | X's logic function and plane mask: every X primitive (boxes, rectangles, spans, points, a polyline, a segment, ImageText, PolyText, glyphs, 1-bit images transparent and opaque, PutImage, CopyArea, stippled and opaque stippled fills, a fill after u.lo C7 {2}) under eight GCs: GXcopy, GXxor, GXcopy under planemask 0x0F, GXxor under 0x3C, GXclear, GXinvert, GXand, and GXor under 0xF0 after a C7 {2, 0xF0} (ge.u's merge flag stays off: drawn unmasked), in an 8-bit colour-index visual (xl1) and in TrueColor (xl2) ([re/hle-x.md](re/hle-x.md#alu-and-planemask)) | none: venice HLE equal to venice JIT in every pixel X reads; in colour-index pixels' unused G and B fields an image's or a copy's values carry the index in the HLE and 0 in the JIT, which the probe doesn't compare |
| pl1-pl3 | frame | IRIS GL's draw modes in igl's overlay cell (gt5's state at its OVERDRAW, `1a2:102`: two overlay planes, two popup), a quarter each under the screen mask: pl1 clears and draws in OVERDRAW's bank 0 (a fill, then under `writemask(1)` a polygon under the masks) and bank 1, PUPDRAW (a draw straight after u.hi A2, then clears under `writemask` 3 and 1) and UNDERDRAW with no underlay planes and with four (u.hi 4B); pl2 `logicop(LO_XOR)` in OVERDRAW (`polf`, a polygon, a line, `rectcopy`), PUPDRAW and UNDERDRAW; pl3 `czclear` in each mode and in OVERDRAW with no colour buffer (the depth alone), then depth-tested polygons in OVERDRAW ([re/hle-irisgl.md](re/hle-irisgl.md#the-draw-modes-pupdraw-overdraw-underdraw)) | venice HLE equal to venice JIT in every plane; their colour differences under 16/4095 (185, 185 and 548 pixels) are the cell's own drawing, and pl3's depth the HLE's float depth; approved 2026-12-06 by Ty |
| pl4 | frame | the patterned `clear` in OVERDRAW, PUPDRAW and UNDERDRAW in the same cell: plain, under `writemask`, with an index past the mode's planes, a logic op, stencil planes and no buffer drawn, and `czclear`, which takes no pattern | none |
| xp1 | frame | X's plane visuals and window-plane fills in wm1's state (`0C3:37`, IRIX 5.3): boxes in the 8- and 2-plane overlay and underlay visuals and the popup visual, under planemasks, in GXxor and after u.lo C7 {2, m}; CopyArea in each; PolyText in the 8-plane overlay; every u.lo E6 mode ([re/hle-x.md](re/hle-x.md#in-the-plane-visuals), [Window planes](re/hle-x.md#window-planes-ulo-e6-6-words)) | none: venice HLE equal to venice JIT in every plane; approved 2026-12-06 by Ty |
| xc1, xc2 | frame | X's small circles (u.lo 53, 54) in wm1's state (`0C3:37`, IRIX 5.3): every size, filled (d = 1-32) and outlined (d = 1-31), each 54 after its own 53, on a ground; GXxor circles over each other, GXcopy under the plane mask 0x3C, a circle through u.lo C6's scissor and one outside it, one from u.lo C7 {5}'s origin, and four over the screen's edges (xc1); X's own run of one 53 for several 54s, as re.so's venPolyFillArc sends them (xc2) ([re/hle-x.md](re/hle-x.md#ulo-53-2-words-and-ulo-54-2-words-small-circles)) | none: venice HLE equal to venice JIT in every pixel and plane in both (xc2's repeated circles need the glyph rows kept past a glyph: [re-raster.md](re-raster.md#glyphs-xy_point-in-the-glyph-mode)); approved 2026-12-07 by Ty |
| xs1 | frame | X's transparent stipple (fill style 2) in wm1's state (`0C3:37`): one C1 / C4 of a pattern whose rows differ, then in a GC of fill style 2 two rectangles (DD), DE's four boxes, the box forms (DB, DC), an opaque stipple after its own C4 (fill style 3, DD twice) and the transparent GC again (C3 alone, DD twice), as X draws many fills from one C4 ([re/hle-x.md](re/hle-x.md#how-the-current-gc-draws)) | none: venice HLE equal to venice JIT in every pixel and plane; approved 2026-12-07 by Ty |
| da1 | frame | destination alpha in OpenGL, in ogl's copypixels cell (gt3, `172:13`): on a ground of (0.6, 0.3, 0.1, 0.75), 16 squares each setting the alpha one way, most with a white square over their right half under (DST_ALPHA, ZERO) or (ONE_MINUS_DST_ALPHA, ZERO) showing it as grey: (DST_ALPHA, ONE_MINUS_DST_ALPHA) over the ground and over a drawn alpha, an alpha ramp under glColorMask(0, 0, 0, 1), colour under glColorMask(1, 1, 1, 0) then (ONE_MINUS_DST_ALPHA, DST_ALPHA), (SRC_ALPHA, ONE_MINUS_SRC_ALPHA), (SRC_ALPHA_SATURATE, ONE) twice, (ONE, ONE), (ZERO, ONE_MINUS_SRC_ALPHA), CONSTANT_ALPHA, MIN, the logic op XOR, REVERSE_SUBTRACT, a clear of the alpha alone under a scissor, a smooth quad's alphas, (DST_COLOR, ZERO) and (ONE_MINUS_DST_COLOR, ONE) ([re-raster.md](re-raster.md#destination-alpha)) | none past 16/4095: 905 pixels' colour and 774 alpha planes under it, the blends' rounding; approved 2026-12-06 by Ty |
| da2 | frame | destination alpha in IRIS GL, in igl's acbuf cell (gt6, `086:7`), a quarter each under scrmask over a `cpack(0x40808080)` clear, each shown by a white polygon under `blendfunction(BF_DA, BF_ZERO)` or `(BF_MDA, BF_ZERO)`: `wmpack(0xFF000000)` then a clear of alpha 0xC0, `(BF_SA, BF_MSA)` of alpha 0x80, `(BF_MIN_SA_MDA, BF_ONE)` twice, a smooth polygon of alphas 0x00, 0x55, 0xFF and 0xAA ([re-raster.md](re-raster.md#destination-alpha), [re/hle-irisgl.md](re/hle-irisgl.md)) | none past 16/4095: 881 pixels' colour and 811 alpha planes under it, the blends' and the smooth polygon's rounding; approved 2026-12-06 by Ty |
| sh1 | frame | sharpen (IRIS GL's `TX_SHARPEN`) in igl's texmag cell (gt6, `172:80`): a 2-texel checker drawn black under DECAL as 51 x 51-pixel quads of 1, 4, 16 and 48 texels (entries 11, 43, 41 and 60) under libgl's table, the colour or the alpha alone, s's and t's derivatives apart, libGLcore's default table, and two quads in perspective under libgl's table and one of k = (r - 8) / 4 ([re-raster.md](re-raster.md#sharpen-and-detail)) | 896 pixels past 16/4095 and 7,965 under it of 42,942: ties, a texel coordinate on a texel's edge, whose step the sum multiplies by up to 7.5; approved 2026-12-06 by Ty |
| dt1 | frame | the detail texture (SGIS_detail_texture) in GLperf's detail state (gt6's tex 32, `172:522`): the same quads under ADD, MODULATE, each one's colour or alpha alone and detail levels -4 to -1, and two in perspective under GLperf's table and one of k = (r - 8) / 4 ([re-raster.md](re-raster.md#sharpen-and-detail)) | 71 pixels past 16/4095 and 5,321 under it of 44,512: ties, whose step level -4 multiplies by 16; approved 2026-12-06 by Ty |
| cx1-cx4 | frame | colour copies into texture memory (u.hi 60, then u.hi FF) of an exact source (OpenGL: flat rects under glColorMask; IRIS GL: clears under `scrmask` and `wmpack`; R by column, G by row, B and A by 8 x 8 block, each 64 values permuted), each texture bound as libGLcore binds its kind and drawn NEAREST over a quarter of the cell: OpenGL's kinds and counts at multiples of 32 in ogl's tex3d cell (gt3, `172:23`), `RGBA_8`, `RGB_5` (64 x 64, then a sub-image), `RGBA_4` and `IA_8` (cx1); `RGBA_12`, `RGB_12`, `IA_12` and `I_12A_4` (cx2); odd places and sizes over a whole copy, as IRIS GL's `fbsubtexload` can ask: each kind's pad and a 4-slice kind's part column pair (cx3); IRIS GL in igl's acbuf cell (gt6, `086:7`), read from `loadbanks`' bank (cx4) ([re-raster.md](re-raster.md#colour-copies)) | none: venice HLE equal to venice JIT in every pixel and plane; cx1's `RGBA_8` quarter and cx2's `RGBA_12` quarter, drawn a texel a pixel, the source's own values in both; approved 2026-12-06 by Ty |
| so1-so4 | frame | glCopyPixels onto itself from another buffer (the raster position on its source, glReadBuffer's buffer not glDrawBuffer's): in bt2's state (IRIX 5.3, whose GEs read it back) BACK onto FRONT, FRONT onto BACK, BACK onto itself and an ordinary copy (so1); in GLQuake's (qt3 `172:1`, IRIX 6.2's in-place program), over a ground cleared square by square so the alpha planes hold values (a quad's fragments write alpha 0 in that window), 16 x 16 copies between the buffers, onto itself, under colour masks (one alpha-only, which the GEs read back), (ONE, ONE), XOR, FRONT_AND_BACK, NONE, 1 x 1, 16 x 1 and 13 x 7 (so2); every blend factor that reads an alpha or a colour, the constant, saturate, SUBTRACT, REVERSE_SUBTRACT, MIN and MAX, the logic ops AND, OR_REVERSE, COPY_INVERTED, INVERT and XOR, under colour masks (so3); FRONT_AND_BACK under (ONE, ONE) from each buffer, (DST_ALPHA, ONE_MINUS_DST_ALPHA), XOR, a masked (SRC_ALPHA, ONE_MINUS_SRC_ALPHA) and AND_REVERSE, and a copy through the scissor's corner (so4) ([re-raster.md](re-raster.md#copies-onto-themselves)) | so3's SUBTRACT and REVERSE_SUBTRACT slots (384 pixels: the program adds) and so4's (1,024 pixels in FRONT: its part of a copy from BACK onto both, and the uncut rectangle, [re-hle.md](re-hle.md#known-differences-from-the-jit)); venice JIT's pixels ge.u's program's, worked out by hand; so3's constant colour 1 / 4095 apart; so1 and so2 none; approved 2026-12-07 by Ty |
| bb1, bb2 | frame | draws into both colour buffers at once: in GLQuake's state (qt3 `172:1`) over stripes, FRONT's in two colours and BACK's in two others, a rectangle, a smooth triangle, lines, one of them antialiased, points and an image, plain, blended (three pairs of factors), under a colour mask, under both, GL_MIN and XOR, with FRONT_AND_BACK and bank 0 on display, then the rectangle and the image with LEFT and bank 1 (bb1); IRIS GL's in igl's acbuf cell (gt6 `086:7`), polygons plain, blended, added, under `wmpack` and XOR, with either bank the first of u.hi A2's (bb2) ([re-raster.md](re-raster.md#the-draws-buffers)) | none past 16/4095 |
| bb3 | frame | IRIS GL's draws into both buffers in a colour-index window (igl's, gt5 `172:93`, laid out with two), with either bank the first: polygons plain, under four logic ops, `writemask`, both, and a pattern with a logic op; clears plain, under `writemask`, with a pattern under it and with a pattern and stencil planes ([re-raster.md](re-raster.md#the-draws-buffers)) | none that shows (3,456 pixels' index flag, which the display doesn't read); `raster.c` equal to venice JIT |
| pb1 | frame | a pixel buffer (pbuf's recording, IRIX 6.5.22): two triangles by depth into its front buffer, one into its back; each copied into a cell of the window, the first where the pixel buffer itself lies, which the GEs copy in place, and half of it again under the other, added; two copies of the window into it, one in place; then a triangle of the window's that its own depth decides ([re-raster.md](re-raster.md#pixel-buffers)) | none |
| bc1 | frame | bicubic textures (IRIS GL's `TX_BICUBIC`) in igl's texmag cell (gt6, `172:80`): each texture downloaded as libgl lays it out, two halves (u.hi 5E twice: the even columns at 0x3010's place, the odd at 0x101E's in the other bank) and bound as `gl_dotexturing` binds it (u.lo 6D: 0x7200 = 0x100 \| the type, 0x1003 4 or 3), drawn white and modulated as 51 x 51-pixel quads: `I_12A_4` 128 x 16 under libgl's default table about the strips' edge, whole (minified), wrapping and clamped; `RGBA_8` 64 x 32, its halves in banks 1 and 0, magnified, whole, in perspective and clamped at a fraction; `RGBA_12` 32 x 32 under the default table, then under Mitchell's B = C = 1/3 (`TX_BICUBIC_FILTER`'s table through libgl's conversion) the same, whole and t clamped; `IA_12` 16 x 16 and `RGB_12` 16 x 8 under Mitchell's; `RGBA_4` 32 x 8 wrapping and `RGBA_8` clamped both ways in perspective under the default ([re-raster.md](re-raster.md#bicubic-textures)) | 2,200 of 41,610 pixels 16 / 4095 or more apart (at most 124 / 4095): each venice HLE pixel the model's filter a phase (1/64 texel) from venice JIT's coordinates, two in the perspective cells (ties: [re-hle.md](re-hle.md#known-differences-from-the-jit)); `raster.c` equal to venice JIT in every pixel and plane; approved 2026-12-07 by Ty |
| lut1 | frame | texture lookup tables (IRIS GL's `tlutdef` / `tlutbind`: u.hi 62 and 63, the bind's 0x7200 bits 5:4 and word 29 as `gl_dotexturing` sets them) in igl's texmag cell (gt6, `172:80`): 16 x 16 textures downloaded through u.hi 5E, drawn white, modulated and blended over a grey ground as 48 x 48-pixel quads on pixel edges, nearest: `IA_8` under modes 1 (a 2-component table, 128 words), 2 (word 29 0) and 3, `I_12A_4` (a 1-component texture's) under 2 with word 29 1, `RGBA_8` under 1, 2 (word 29 0 and 1) and 3, `I_12A_4`, `RGB_5`, `RGBA_4`, `RGB_12` and `RGBA_12` under 3, `IA_12` under 1, then a second table over `RGBA_8`, nearest and linear (magnified) ([re-raster.md](re-raster.md#texture-lookup-tables)) | 2 pixels past 16/4095, one table step apart in the linear cell (a filter tie: venice HLE's float coordinates against the GEs' fixed point, as bc1's), 24,310 pixels' colour and 14,253 alpha planes under it, the blends' rounding; `raster.c` equal to venice JIT in every pixel and plane; approved 2026-12-07 by Ty |
| lut2 | frame | OpenGL's `SGI_texture_color_table` in ogl's tex3d cell (gt3, `172:23`): the table as `__glvenim_ColorTableSGI` sends it (u.hi 62 x 8, u.hi 63 {0x100}), 8 x 8 textures drawn as 16 x 16 quads over a grey ground, blended: enabled (u.hi 9D {0x0E, type \| 0x30}, {0x33, v}) over `RGBA_8` (v 0), `GL_LUMINANCE` (`I_12A_4`, the bind's word 29 1, v 1), `GL_RGB` (`RGB_5`, v 1) and `GL_LUMINANCE_ALPHA` (`IA_8`, v 0) textures, disabled ({0x0E, 9}, {0x33, 0}), and an `RGBA_8` bound with type 0x39 ([re/hle-opengl.md](re/hle-opengl.md#sgi_texture_color_table-uhi-62-63-uhi-9d)) | none past 16/4095: 796 pixels' colour and 536 alpha planes under it, the blends' rounding; `raster.c` equal to venice JIT in every pixel and plane; approved 2026-12-07 by Ty |
| cr1 | frame | the kernel's cursor load right after one of X's reads, with no command between them, as live run vl2 sent them (IRIX 6.2, 2026-12-07), in wm1's state (`0C3:37`, IRIX 5.3) after re.so's ReadDisplay start: u.hi 87 and u.hi FF (the GEs feed the CP u.hi 83, the read's copy loop, whose PBEND is its row end), u.lo ED, p.hi FC's 100 words, u.lo EE, re.so's end, then a fill of 0x55 over (100, 400)-(300, 440) ([re-cp.md](re-cp.md#a-pop-that-meets-a-command), rule 3) | none: venice HLE equal to venice JIT in every pixel and plane (jit=8000 hle=8000); with PBEND kept over u.lo ED's dispatch venice JIT stalls at u.lo EE; approved 2026-12-07 by Ty |
| cs1 | frame | IRIS GL's component select (`TV_COMPONENT_SELECT`: the bind's 0x7200 bits 7:6 and 3:0 and word 29 as `gl_dotexturing` sets them) in igl's texmag cell (gt6, `172:80`), lut1's `IA_8` and `RGBA_4` textures drawn as 48 x 48-pixel quads, white, modulated and blended over a grey ground: `RGBA_4` under `I_GETS_R`, `_G`, `_B` and `_A`, `IA_GETS_RG` and `IA_GETS_BA`, `IA_8` under `I_GETS_I` and `I_GETS_A`; `I_GETS_G` magnified and linear, `IA_GETS_BA` decaled, `I_GETS_B` through lut1's mode-1 table (0x90) and `IA_GETS_RG` through its mode-3 table (0x31); then `IA_8`'s two and `RGBA_4`'s `I_GETS_A` and `IA_GETS_BA` magnified, linear ([re-raster.md](re-raster.md#component-select)) | none past 16/4095: 5,332 pixels' colour and 3,648 alpha planes under it, the blends' rounding; the GEs pass each bind's word 1 to 0x7200 and word 29 to 0x418F unchanged (`rerast --pt`); `raster.c` equal to venice JIT in every pixel and plane; approved 2026-12-07 by Ty |
| sm1 | frame | IRIS GL's shadow maps under LEQUAL (0x2001, libgl's word 27) and bicubic (0x7200 = 0x500) in igl's texmag cell (gt6, `172:80`): a 16 x 16 `TX_I_16` depth map (texel 0x1000 x + 0x100 y + 0x80; in two halves with bc1's table for the bicubic cells), drawn white and modulated as 48 x 48-pixel quads over a grey ground under texgen R (r 0 to 65536 up each cell): 2D nearest and bilinear, GEQUAL and LEQUAL; bicubic GEQUAL and LEQUAL; 4 x 4 texels magnified, bicubic and bilinear, each way; s and t -0.5 to 1.5, clamped, bilinear and bicubic; in perspective, bilinear GEQUAL and bicubic LEQUAL; r below 0 and past 65535 ([re-raster.md](re-raster.md#lequal-and-bicubic-shadow-maps)) | 267 pixels past 16/4095 (at most 70) and 110 under it, in the magnified, clamped and perspective cells alone: each the model's filter at venice JIT's r with u and v a step away (two phases in the perspective bicubic cell), venice HLE's float coordinates; the GEs pass 0x7200 and 0x2001 unchanged (`rerast --pt`); `raster.c` equal to venice JIT in every pixel and plane; approved 2026-12-08 by Ty |
| iv1, iv2 | frame | IRIS GL's `lrectwrite` as libgl sends it under `pixmode` and `pixeltransfer`, which IRIX 5.3's `imgview` uses, each image 5 x 2 pixels or a few GE packets wide: u.hi 8B in five formats (PM_ABGR, PM_BGR, PM_RGBA, PM_RGB, PM_LUMINANCE) by six 8- and 16-bit types, PM_LUMINANCE's 32-bit ones and PM_SIZE 4 to 64; u.hi 8A under `imgview`'s scale of 255 / 239, then six formats by seven types, each channel under a scale and a bias of its own (iv1, in ideas' window); PM_SIZE 8 to 64 in igl's colour-map window (iv2) ([re/hle-irisgl.md](re/hle-irisgl.md#uhi-8b-lrectwrite)) | none: 1,606 and 60 pixels drawn by both, every plane the same (iv2's 60 flagged colour index by venice HLE alone: `ciflag`, as ix1's); the validation log empty; approved 2026-12-15 by Ty |
| rp1, rp2, rp3 | reads | IRIS GL's `readpixels` and `readRGB` (u.hi 81 and 82, each with its u.hi FF), 254 reads with `getcpos` after most: from a valid and an invalid character position, up to the window's right edge, one pixel short of it and past it, 1 to 1,920 pixels; after strings that end near the edge of the window or of the screen mask; in four windows, two of them partly off the screen; anywhere on the screen under `screenspace`, as SGI's `cedit` reads; under `pixmode` and `rectzoom`; in RGB and colour-index mode from both buffers, the depth and the three plane draw modes; on the microcode of IRIX 5.3 (rp1), 6.2 (rp2) and 6.5.22 (rp3) ([re/hle-irisgl.md](re/hle-irisgl.md#uhi-81-and-82-then-uhi-ff-readpixels-readrgb)) | none: 5,145, 5,145 and 5,149 words; approved 2026-12-17 by Ty |
| sb1, sb2, sb3 | words | IRIS GL's `getscrbox` (u.hi A1) after 17 screen masks in each of four windows: inside, across and beside the window, inside out, about the screen's corner; the same three microcodes ([re/hle-irisgl.md](re/hle-irisgl.md#uhi-a1-1-word-getscrbox)) | none: 340, 340 and 344 words; approved 2026-12-17 by Ty |
| cp1, cp2, cp3 | words | IRIS GL's character position, 340 `getcpos` (u.hi 6D): after `cmov` to pixels' corners and centres in four windows, with and without `subpixel`; after a new viewport, a moved and a smaller window; in a bank's first context and in later ones, IRIS GL and OpenGL; the same three microcodes ([re/hle-irisgl.md](re/hle-irisgl.md#the-character-position)) | none: 1,360, 1,360 and 1,364 words; approved 2026-12-17 by Ty |
| rz1 | reads | IRIS GL's `lrectread` at each size of a pixel and `rectread`, of an odd width, from each read source that `readsource` names, the depth too, in the three pixel layouts that IRIX 6.2's libgl asks for ([re-raster.md](re-raster.md#the-readback-path)) | none: 294 words |
| rt1, rt2, rt3 | reads | OpenGL's glReadPixels in the formats and types that venice JIT answers with a pixel's value (u.hi 7C, A4, 87 and FF as 6.5.22's libGLcore sends them), each of a rectangle of 5 x 3 pixels and of one of 37 x 2, whose rows span the GEs' chunks: 50 reads on the microcode of IRIX 6.5.22 (rt1), 40 on 6.2's (rt2) and 26 on 5.3's (rt3): the colours in 8 and 16 bits, on 6.5.22 in 32, the stencil and the depth in every type. rt1's comment names the reads left out, whose differences are known ([re/hle-opengl.md](re/hle-opengl.md#glreadpixels-uhi-87-86-ff)) | none: 2,679, 1,394 and 1,004 words; approved 2026-12-23 by Ty |
| ip1, ip2, ip3 | image | IRIS GL's `pixelmap` (u.hi 94 and 95) and the images of the float path (u.hi 8A) that go through it: maps 0 to 8, of 256 and 4,096 values, then PM_LUMINANCE, PM_LUMINANCEA, PM_RGBA, PM_ABGR, PM_RGB and PM_BGR in turn under PT_MAP_CLAMP and PT_MAP_ENABLE, with scales and biases that take values past a table's ends, then under `rectzoom`, mirrored too, and PM_TTOB; a format without alpha with its alpha planes masked; the same three microcodes ([re/hle-irisgl.md](re/hle-irisgl.md#uhi-94-and-95-pixelmap)) | none: 836 pixels each; approved 2026-12-17 by Ty |
| gs1 | words | OpenGL 1.1's state on IRIX 6.5.22: 994 glGets (u.hi E7) of what its GEs keep besides the older releases', at the start, set in two ways, after glPushAttrib(GL_ALL_ATTRIB_BITS) and glPopAttrib, and with ten groups pushed alone ([re/hle-opengl.md](re/hle-opengl.md#readbacks-not-in-bt2)) | none: 3,080 words; approved 2026-12-23 by Ty |
| lo1 | image | the logic op and blending a fragment gets there: 42 changes of GL_COLOR_LOGIC_OP, GL_LOGIC_OP, GL_BLEND, glLogicOp, glBlendFunc and glBlendEquationEXT, two of them by glPopAttrib, each before a 4 x 1 image of its own place ([re/hle-opengl.md](re/hle-opengl.md#the-logic-op-opengl-11-irix-6522)) | none: 168 pixels; approved 2026-12-23 by Ty |
| po2 | frame | the polygon offset there: a sloping triangle as GL_FILL, GL_LINE and GL_POINT, 18 of each, under glPolygonOffset and glPolygonOffsetEXT with the three switches on and off, then copies of each under GL_LESS a little nearer and a little farther than SGI's rule puts it: green is right ([re/hle-opengl.md](re/hle-opengl.md#polygon-offset-uhi-2b-irix-62)) | the colours in none; the depths in 4,633, by 594 of 2^32 at most (rounding); approved 2026-12-23 by Ty |
| vpm1, vpm2 | words | glGet(GL_VIEWPORT) after viewports as large as the board takes and larger, on the microcode of IRIX 5.3 (vpm1) and 6.5.22 (vpm2) ([re/hle-opengl.md](re/hle-opengl.md#ulo-91-4-words-glviewport)) | none: 37 words each; approved 2026-12-24 by Ty |
| lt1 | frame | textures drawn NEAREST in ogl's tex3d cell (gt3, `172:23`): one of 1024 x 2 texels once and 37 times across a square, 4,600 times up one, and clamped, 60 widths off its edge; then a colour copy into a texture and another texture downloaded right after it ([re-raster.md](re-raster.md#large-texture-coordinates)) | none: venice HLE equal to venice JIT in all 4,096 pixels, each the texel it must be; approved 2026-12-24 by Ty |
| xp2 | frame | X's two TrueColor visuals, 0x81 and 0x20401, in wm1's state (`0C3:37`, IRIX 5.3): boxes, then under a planemask of one component and in GXxor ([re/hle-x.md](re/hle-x.md#how-the-current-gc-draws)) | none: venice HLE equal to venice JIT in all 1,200 pixels, each the colour that X means, and no plane changes; approved 2026-12-24 by Ty |

rp1-rp3, sb1-sb3 and cp1-cp3 were tried on 19 mistakes put into venice HLE's code one at a time
(2026-12-17): they noticed 18. The other, a position 512 and not 511 of its pixel's 1,024 steps in
under `subpixel(FALSE)`, changes no answer. ip1-ip3 noticed 17 of 17, put into the code of the maps
and of the zoom, each of the three every time.

po2's colours were tried on four mistakes put into its commands (2026-12-23, venice JIT and the
raster model): no offset for lines and points, none at all, a factor 10% short and the extension's
bias twice. Each left the triangles it moves in another colour. As it was first written it had the
depth planes alone to tell, where nearly every pixel differs by rounding anyway, so a lost offset
would have passed.

lt1 and xp2 were tried on the raster model of before 2026-12-24, offline: all of lt1's pixels are wrong
there and half of xp2's. With nothing but the largest side put right, 2,016 of lt1's still are (the
repeats, the clamped texture, the one downloaded after the copy). In its first run on the graphics card
lt1 found a fault of venice HLE besides: 128 pixels where the texture repeats past 2^15 texels.

To add a probe:

1. Write its script, starting with a comment line `# NAME: what it runs`.
2. Add its line to probes.txt, with `-` as the approved result.
3. Run `hleprobe.py NAME --keep` and look at `diff.txt` or `cut.png`.
4. Document every difference that stays. re-hle.md's rule applies: a difference must be fixed if
   it is visible or a program can observe it.
5. Run `hleprobe.py --approve NAME`.

## Random vertices

What a program's vertices become in venice HLE is gl.vert's work and hlegl.asm's: the places on the
vertex grid, the lighting, the texture coordinates with texgen and the texture matrix.
`tools/re/vertchk.py` holds it against SGI's microcode, without a graphics card:

```
python tools/re/vertchk.py [NAME...] [--cases N] [--seed S] [--show K]
```

Random triangles go into a recorded program's GL state as the [injected probes](#injected-probes)
do: IRIS GL's on IRIX 5.3 (rec8) and 6.2 (gt5), OpenGL's on 5.3 (bt2), 6.2 (gt6) and 6.5.22 (og1),
each in RGB and in colour-index mode, 400 a check, the same ones every time. Each triangle has its
own

- perspective, modelview (a turn, with one scale or a scale each way), scale command after it, and
  texture matrix, which has a q;
- one to eight lights, at infinity or at a place, there with a spot, an attenuation, both or
  neither;
- front and back material, lighting model, tracked colour (lmcolor, COLOR_MATERIAL) and shading;
- normals, from 0.3 of unit length to twice it, with and without the GEs making them 1 long;
- texgen: none, eye planes, object planes or the sphere map.

**venice JIT** runs SGI's ge.u and gives the triangles as the GEs hand them to the rasterizer. Their
corners are where the edges cross, and the planes of the colours and the texture coordinates are
taken there. **venice HLE** gives its draw records, and the shader itself
(`build/gfx/gl_vert.spv`) makes the corners of them, translated to C++ by `tools/re/spvsame.py` and
compiled by clang-cl.

A triangle fails that is off at a corner by more than 1/64 pixel, 50 / 4095 of a colour (or 4 of 255
indexes) or 1/1024 of the texture. The colour's limit is half a step of the GEs' table of powers
([re/hle-irisgl.md](re/hle-irisgl.md#the-ges-powers)) in one light's highlight; gl.vert takes the
power itself. No failure is allowed for: all ten checks pass with none off, and so do 3,000
triangles a check with two other seeds, the most of them off by 0.003 pixel, 23 / 4095, 2.3 indexes
and 0.00006 of the texture (2026-12-31).

The triangles stay clear of the slips of SGI's that venice HLE leaves out on purpose. `scene()`
names each where it avoids it: what COLOR_MATERIAL does to a near light's ambient, to the back's
emission and in colour-index mode, and the one-light path's shininess 0
([re/hle-opengl.md](re/hle-opengl.md#lighting)); normals that reach past the end of the table of
powers ([re/hle-irisgl.md](re/hle-irisgl.md#past-the-tables-end)); the sphere map's normals in a
flat triangle ([re/hle-opengl.md](re/hle-opengl.md#gltexgen-ulo-ab-ac)).

It takes some 10 s, and the regression runs it ([tools.md](tools.md#the-regression-runner)). After a
change to gl.vert's vertices, or to hlegl.asm's matrices, lighting or texgen, run more triangles
with another seed: `--cases 3000 --seed 2`. `--show 1` prints each check's worst triangle: what the
two made of each corner, and its commands in a probe's form. Not in it: lines and points, longer
primitives, clipping, fog, and a texture's filtering.

## Output

ogl and igl print one line per test and a few others:

```
I ...                       what the program found: strings, the visual, getgdesc / getgconfig
T NAME crc=XXXXXXXX ...     a test: CRC-32 of its 64 x 64 cell read back, then what it was answered
S NAME skipped: WHY         the machine lacks what the test needs (an extension, planes)
E ...                       the program couldn't start (no display, no visual)
X NAME exit N               run.sh: the program's exit status
```

ogl's `T` lines carry `err=`: each `glGetError` code after the test (`0`: none). IRIS GL has no
error queue: igl's errors are IRIS GL's own messages on stderr, which `run.sh` sends to the same
file. igl's `n=` is `lrectread`'s pixel count (4096 unless the cell was obscured). Floats are
printed with `%.9g`, buffers as words.

Each test draws in its own 64 x 64 cell of a 512 x 384 single-buffered window at the screen's top
left (ogl: an override-redirect window; igl: `prefposition` and `noborder` under 4Dwm), the
colour-index (ogl) or colour-map (igl) tests in a second window beside it. ogl puts its state back
between tests with `glPushAttrib(GL_ALL_ATTRIB_BITS)`; igl, which has no such stack for most of
its modes, sets each mode a test may change back to IRIS GL's default (`reset()`).

## Texture memory: texmem

texmem (OpenGL) and texmemi (IRIS GL), from [texmem.c](../tools/gltest/texmem.c) (2026-12-12):
40 textures of 256 x 256 `GL_RGBA8_EXT` (IRIS GL: 4 components), `RGBA_8` on the RealityEngine, 32
bits a texel: 256 KB each and 10 MB in all, two and a half times an RM4's texture memory and under
two thirds of an RM5's ([re-raster.md](re-raster.md#texture-memory-and-the-rm-type)). Texture k's
texel (s, t) is R = s + 7k, G = t + 13k, B = s ^ t ^ 29k (mod 256), so a texture drawn from the
wrong place, or another texture, shows. Each is made, drawn over a 256 x 256 window texel for pixel
(point sampled, decal) and read back; then all are drawn three times, timed; then each once more
and read back. `build.sh` builds both (`sh build.sh texmem texmemi`); `run.sh` doesn't run them yet.

```
T first K bad=B crc=C     texture K's first readback: B pixels more than one step from its texels
                          in R, G or B (0 when right), C the read's CRC-32
T again K bad=B crc=C     the same, after the passes
I resident R of N         (OpenGL) glAreTexturesResidentEXT after every texture was drawn once
I pass P ms=M             a pass of every texture drawn in turn, ended by a finish
I ties dx=X dy=Y good=G   (IRIS GL) texture 0 drawn under subpixel(FALSE): see below
```

IRIS GL's default `subpixel(FALSE)` snaps a vertex to a pixel. The first texmemi put its polygon's
corners at -0.5 and 255.5, between two pixels, and drew texel (i + 1, j + 1) at pixel (i, j) in
65,025 of the 65,536 pixels, all but the last row and column, through venice HLE and venice JIT
alike: ge.u rounds those corners down (CONFIRMED by venice JIT's run, which runs SGI's microcode).
texmemi draws its `T` lines under `subpixel(TRUE)` instead, and reports the rounding as `I ties`.

Live (2026-12-12, venice HLE unless it says otherwise; `build/old/rm5live/`,
[re-raster.md](re-raster.md#texture-memory-and-the-rm-type)). But for the fault below every texel
was right, and `I ties` gives dx=1 dy=1:

| Machine | Textures resident | A pass of texmem |
|---|---|---|
| Crimson, IRIX 6.2, one RM5; each program 13 times, 2,080 reads (rdfix) | 40 of 40 | 0-5 ms |
| Crimson, IRIX 6.2, one RM4 (r7) | 16 of 40 | 87-95 ms |
| Crimson, IRIX 6.2, two pipes, an RM5 and an RM4, both at once (r3) | 40 and 16 of 40 | |
| 4D/480, IRIX 5.3, one RM4 (f1, f2h) | 16 of 40 | 20-30 ms |
| The same through venice JIT (f2) | 16 of 40 | 50-60 ms |
| 4D/480, IRIX 5.3, one RM5 (f3) | 40 of 40 | 0-10 ms |

They found a fault that no picture had shown: about one read in 400 gave the picture of the texture
before, since [gfx/vkthread.asm](../gfx/vkthread.asm) `put` lost an item's two arguments when its
wake of the Vulkan thread came between them (fixed 2026-12-12; the comment at `put` says what it has
to keep).

## Pixel buffers: pbuf

pbuf, from [pbuf.c](../tools/gltest/pbuf.c) (2027-01-01), runs on IRIX 6.5.22, whose X offers
GLX_SGIX_pbuffer ([re-raster.md](re-raster.md#pixel-buffers)); `sh build.sh pbuf` builds it in IRIX
6.2 with the others. It makes nine kinds: RGBA and colour index, one colour buffer and two, with and
without depth, stencil and an accumulation buffer of 12 or 24 bits. Each has a window and a pixel
buffer, into which the same two scenes are drawn; then the pixel buffer's buffers are copied into
the window beside them, after a swap once more, and into textures. The program compares the copies
with the scenes by glReadPixels and says how many pixels differ. Its header has the tiles and what
each has to be.

`pbuf` alone makes the seven kinds that fit beside each other in a pixel of 64 words (four RM5s);
`pbuf 3 5` and `pbuf 3 9` run the two others. Recorded on the R10000 Onyx with `--jit` and drawn
offline in both modes, every tile is right (2027-01-01); the last, a texture copied while the window
is drawn into, is black, as SGI's microcode takes it from another place.

## igl's reads


igl's cells `readpixels` and, in the colour-map window, `ci_readpixels` (2026-12-17) ask for what no
recorded program asks: `getscrbox` under a screen mask, `readRGB` twice along a row, `readpixels`,
`writeRGB` of the pixels read, a read up to the window's right edge and the one after it, one from a
position outside the viewport, then `readpixels` and `writepixels` of colour indexes. What doesn't
depend on a pixel is known beforehand:

```
T readpixels ... box=1,60,3,50 rgb=20 ... cpos=24,3 then=10 ... red=20 ... wrote=34,40 edge=8,0 out=0
T ci_readpixels ... ci=10 ... cpos=14,3 wrote=14,40
```

`box=` is the screen mask, left, right, bottom and top; `rgb=`, `then=`, `red=` and `ci=` are the
counts that the calls returned; `cpos=` and `wrote=` are where `getcpos` finds the position after a
read and after a write; `edge=` is the two counts at the edge and `out=` the one from outside. Places
count from the cell's corner.

Run on 2026-12-17 (igl's tests smoke, font, gets, readpixels and ci; one build of the program, b10;
copy-on-write disks; `--no-display`, so nothing is drawn and every pixel reads 0, but the counts, the
box and the positions need none):

| Machine | venice HLE | venice JIT (`--jit`) |
|---|---|---|
| Crimson, IRIX 6.2 | the values above, exit 0 | the same |
| 4D/480, IRIX 5.3 with patch 918's microcode | the same | the same |
| Onyx, IRIX 6.5.22 | the same | the same |

Each `--jit` recording, replayed through venice HLE (`getest -t`), has the same stores to the host
(`tools/re/hlempg.py`, which compares the counts, the box and the positions) but for the last bits of
`getgpos`', `getvmatrix`' and `getcpos`' floats ([re-hle.md](re-hle.md#readbacks)). The pixels
themselves are compared offline, by probes rp1 to rp3; a run with a display is still to come.

SGI's own programs that use the calls run too (the same day, on the Crimson with IRIX 6.2 and
`--no-display`, the pointer moved and its buttons pressed by [tools/drive.py](../tools/drive.py)):
`cedit`, which takes the colour under the pointer, takes three outside its window and goes on;
`interp` takes two.

The HLE logged no unknown command, and IRIX shut down cleanly. `imged`, which reads the same way,
wasn't run.

## Open questions

- **perfly's mipmaps on IRIX 6.2** (2026-12-12): perfly_ogl (Performer 2.0.4, [ip17.md](ip17.md))
  loading `town_ogl.pfb` prints "gluBuild2DMipmaps failed" 62 times, for `treewall.rgba`,
  `noise.int`, `grnd.int` and others, each followed by "Defaulting to bilinear.", through venice
  HLE on an RM4 as on an RM5; perfly_igl prints none (`build/old/rm5live/r1/res/perfly_ogl.txt`,
  `r4/`). Whether a real RealityEngine prints them too isn't known.
- IRIS GL's `finish()` sends the same u.hi 72 as OpenGL's `glFinish`: INFERRED from gt5, whose
  trace has one u.hi 72 for each of igl's 53 tests, so igl's cuts need no `--tag`.
- IRIS GL's feedback buffer on the RealityEngine: igl assumes 32-bit floats (GUESS) and prints
  words, so the layout doesn't matter to the comparison.
- `fogvertex`'s parameter layout (density and colour for the exponential modes; start, end and
  colour for the linear ones) is from memory of the IRIS GL manual, not checked (GUESS).
- GLperf's `TexImageTest` loads textures without drawing them, except for the texture objects'
  source, which draws a one-pixel triangle with each object as it loads them
  (`TexImage__Initialize`, a glFinish each: from its source). The rest show only in what the GEs are
  sent.
- **Colour-index reads** through venice JIT are right for the integer types (all six of ogl's, live
  in gt6). The float types' stage converts the cut index to a float, which a reference can't carry
  (OPEN). venice HLE packs the indexes as GL does, which is ge.u's cut while the visual's indexes
  are under the clamp; a 12-bit visual's GL_SHORT reads would differ.
- **Reads through the float stage and of other planes**: venice JIT's are wrong (gt6: readformats'
  float and luminance reads; igl's overlay read, which the raster's plane state gives now, not run
  live since). The packer has only the colour buffer's R, G and B to give, and the GEs convert
  references, not pixels. Depth and stencil reads give the GEs the pixels themselves, the CP waiting
  for the GPU at the read ([re-raster.md](re-raster.md#depth-and-stencil-reads)); a colour read's
  are still references (OPEN: a copy's references are what the raster stage draws from).
- GL_INVALID_VALUE after GLperf's glCopyPixels(GL_DEPTH) (pix, gt5 and gt6), where ogl's copydepth
  gets none: who raises it, libGLcore or ge.u, and on what, is OPEN.

## Sources

- GLperf 3.1.2, not in the repository (its README, `Test.c`, `Drawn.c`, `Parse.l`); its manual,
  <https://www.spec.org/gwpg/opc/glperf_publish/>.
- IRIX 6.2's headers on `imgs/irix62_ip17.img`: `/usr/include/gl/gl.h` (IRIS GL),
  `/usr/include/GL/gl.h` (OpenGL 1.0 and its EXT and SGIS extensions).
- [tools/re/hleprobe.py](../tools/re/hleprobe.py) and
  [tools/re/probes/probes.txt](../tools/re/probes/probes.txt) (the injected probes),
  [tools/re/splice.py](../tools/re/splice.py) (the scripts' format),
  [tools/re/mpgpack.py](../tools/re/mpgpack.py) (the words a read sends out).
- [tools/re/cutdraw.py](../tools/re/cutdraw.py) (the replay into gfxview),
  [tools/re/fbcmp.py](../tools/re/fbcmp.py) (the frame dump's planes),
  [tools/re/ntgold.py](../tools/re/ntgold.py) (the same method against SGI's gold images).
- [re-hle.md](re-hle.md) (what venice HLE has to match),
  [irix-software.md](irix-software.md#sgiquake-on-the-crimson) (the Crimson's live recipe these
  follow), [tools.md](tools.md) (`drive.py`, `xferdisk.py`).
