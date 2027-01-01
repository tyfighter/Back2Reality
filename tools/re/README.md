# RealityEngine reverse-engineering tools

Tools for working out how the RealityEngine ("Venice") microcode behaves, and for checking the
emulator against what was worked out. None of this is part of the emulator. The reference model
in `repipe/` (C: the CP, the GEs, the GEF output conversion, the raster and display) is the oracle
that the emulator's translated pipe (`gfx/`, `sys/mpg.asm`) is checked against; the Python files
are the readers, analysis and experiment drivers around it. What the work found is in the
component documents ([docs/re.md](../../docs/re.md) and the pages it links); how the tools fit
with the rest of the project's is in [docs/tools.md](../../docs/tools.md).

## Status

- The model is C. `build.ps1` builds `build/repipe.exe` and `build/rerast.exe` with clang-cl and no
  fused multiply-adds, so the doubles stay exact.
- `regress.py` runs checks 1-3 below over the trace corpus (`corpus.txt`), plus
  `getest -r`'s stream, six injected checks, `hleprobe.py`'s probes and the capture check
  ([docs/tools.md](../../docs/tools.md#the-regression-runner)).
- The traces, SGI's microcode and SGI's diagnostics are inputs that the repository doesn't have.
- `getest`'s script mode (`getest GE8prom.u script.bin out.bin`) is still built, but nothing in the
  tree makes its scripts or checks its results; the trace checks exercise the JIT far more widely.

## Getting the inputs

Extract the IRIX files with `idbx.py`. It reads an inst product (`.idb` + `.sw`) and unpacks
compress(1) streams itself:

```
python tools/re/idbx.py <dist dir> eoe1 <outdir> "VENICE|venice|IP7RE"
```

On the IRIX 5.3 disc this gives:
- `usr/gfx/ucode/RE/{GE8prom.u, cp.u, ge.u}` and the RE2 pair `{fcg_cp.u, fcg_ge.u}`;
- `GE10prom.u`;
- the DG2 video timing and Xilinx files;
- `usr/gfx/gfxinit`, the user-space GL ucode loader;
- `usr/cpu/sysgen/*boot/venice.a`, the kernel driver;
- `libGL*`/`libgl*` for IP7RE.

The output matches Ty's own copies byte for byte.

## Files

### The reference model: `repipe/`

| File | What it is |
|---|---|
| `repipe/` | The reference model, built by `build.ps1` with clang-cl: `cp.c` (the Command Processor: runs raw CP ucode from MPG FIFO entries, builds GE packets; [docs/re-cp.md](../../docs/re-cp.md)), `i860.c` (the i860XP interpreter: core and FP units, the pipelines, dual operations and dual-instruction mode, the graphics unit, IEEE rounding by the FSR, computed exactly), `ge.c` (one geometry engine: the i860, 2 MiB of DRAM, the GEF window, the packet queue; [docs/re-ge.md](../../docs/re-ge.md)), `gefconv.c` (the GEF output conversion, fitted to SGI's vectors; [docs/re-gef.md](../../docs/re-gef.md)), `pipe.c` and `raster.c` (below), `cmdlog.c` (`repipe --cmdlog` and `--cmdseq`), `util.c` (what `repipe` and `rerast` share: stopping on a state the model doesn't handle) and `repipe.h`. Each rule, its evidence and its label (GUESS, INFERRED, FITTED ...) are in the source next to the code. A model change goes here first, then into `gfx/`. |
| `build/repipe.exe` (`pipe.c`) | Replays an MPG trace through the CP and GEs ([docs/re-mpg.md](../../docs/re-mpg.md)): `repipe trace golden.bin [--rast x.rast]` writes every GEF access (the result file `getest -t` must equal; `-` writes none) and the raster stream; `--inject K script [--prim V] [--tag T] [--whole]` runs a script of FIFO commands from the trace's K-th polygon (`u.lo 04` = V, default 1; newtoy's triangles use 3; `--tag`: the K-th command of tag T, for OpenGL's primitives; `--whole`: the `.rast` from the trace's start, so rerast draws the injection over the trace's state) and prints each XY_Poly's registers and the GE's vertex table (the decoding experiments); `--states` / `--steps` find where `getest`'s GE state parts from the model's; `--gefvec` / `--gefcheck` handle SGI's conversion vectors; `repipe trace - --cmdlog out.txt` writes what every command did at each stage (`cmdlog.c`: CP handler, words, CP registers, GE packets, GE memory written, GEF output, passthroughs) for `cmdmap.py`; `repipe trace - --cmdseq out.txt` writes every dispatched command in order with its words (`gltrace.py`); both may be given. ep's trace: 16 s. |
| `build/rerast.exe` (`raster.c`) | The raster and display model ([docs/re-raster.md](../../docs/re-raster.md), [docs/re-display.md](../../docs/re-display.md)). Draws a raster stream to a PNG, and every plane with a third argument: `rerast x.rast out.png [fb.bin] [--survey] [--polys] [--pt] [--frames PREFIX N] [--snaps] [--tex FILE] [--cut PNG FB]... [--rms 1\|2\|4] [--vof FORMAT.u]`; `--survey` reports the registers and passthroughs read and, for each written, how often and up to 8 values (`cmdmap.py`'s coverage page), `--polys` each triangle's decode, `--pt` every passthrough write, `--frames PREFIX N` the screen as shown at every Nth swap (an animation frame by frame, whatever speed it ran at live), `--snaps` each read's pixel sum (against `gfxview -S`, the emulator's host-read path), `--tex FILE` texture memory as the stream left it (against `gfxview -X`), `--cut PNG FB` the screen and the planes at the stream's next cut (`getest -c`), `--rms N` the stream's RM count and `--vof FORMAT.u` its video format, as `gfxview`'s. |

### What the scripts share

| File | What it is |
|---|---|
| `common.py` | What the Python tools share: `ROOT` (the checkout) and `exe(name)` (`build/NAME.exe`), `fb_read` / `fb_words` (a frame-buffer dump: `gfxview -F`, the emulator's `-F`, `rerast`'s third argument) and `fb_band` (the width of its bands, the screen's), `png` (an 8-bit RGB PNG), `f2b` / `b2f` / `f32` (a float's single-precision bits, back, and rounding) and `sx` (sign extension). A script puts its own folder on `sys.path` and imports it (`python -I` leaves the folder off). `geaot.py` keeps its own `ROOT`: IDA's Python runs it. |
| `inproc.py` | The programs run in the Python process that calls them, as `subprocess.run` would run them: `run(['getest', '-t', TRACE, '-'])`, and `gfxview`'s drawings on one Vulkan device with no window, under the validation layer (`view`, and `frames`, buffers for what they write); the regression's, the probes' and the sweeps' ([docs/tools.md](../../docs/tools.md#one-process)). The DLLs are `build.ps1`'s: `build/inproc/NAME.dll`, the program's objects with `test/inproc.asm`, or for the C ones `inproc.c` and `inproc.h`. |
| `native.c` | `build/inproc/native.dll`: the comparing of two frame-buffer dumps and the hashing of files and pipes, for `common.py`'s `fb_diff`, `sha_file` and `sha_handle`, which the regression's threads do at once (Python's own code runs one thread at a time). |

### Comparisons and the regression

| File | What it is |
|---|---|
| `rescmp.py` | Finds the first difference between two pipe result files (`repipe`'s, `getest -t`'s), with the six records before it. |
| `imgcmp.py` | Compares two screens pixel for pixel (PNG or BMP), and with `--lut` checks a gamma table dump (`gfxview -L`) against `raster.c`'s formula. |
| `fbcmp.py` | Compares two frame-buffer dumps (`gfxview -F`, the emulator's `-F`, `rerast`'s third argument) plane by plane: the colour-index flag, the index and the 12-bit colour of each colour buffer, the popup planes, the window IDs, the depth, the stencil, the clip IDs, the accumulation buffer. |
| `rastcmp.c` | `build/rastcmp.exe`: two raster streams word for word, whichever form each is in; how `getest -r`'s stream was checked against `repipe`'s, and why they differ in unread bits ([docs/tools.md](../../docs/tools.md#from-a-trace-to-a-picture-fast)). |
| `primhash.c` | `build/primhash.exe`: what a stream of venice HLE's draw records draws, hashed a primitive at a time with its state, however many share a record; `-p` and `-w` print primitives and a state's words. |
| `joinchk.py` | Neighbouring primitives in one record against a record each, by `primhash`: the corpus's traces, or with `--random A-B` random streams of primitives and state commands in recorded programs' contexts; `--with EXE` adds another build's `getest.exe` ([docs/re-hle.md](../../docs/re-hle.md#primitives-that-follow-each-other)). |
| `vertchk.py` | Random triangles, with matrices, lights, materials and texgen of their own, in recorded programs' GL states: venice HLE's vertices (`gl.vert` as C++, by `spvsame.py`) against SGI's microcode in venice JIT, without a graphics card; `--cases` and `--seed` for more and others, `--show` prints the worst ([docs/re-tests.md](../../docs/re-tests.md#random-vertices)). |
| `spvsame.py` | Two versions of a shader (`.spv`), without a graphics card: both translated to C++ and run on the same made-up buffers, images and constants, everything they write compared bit for bit, with the blocks that were reached. For [gfx/shrink.py](../../gfx/shrink.py) ([docs/re-renderer.md](../../docs/re-renderer.md#small-shaders)). |
| `capcheck.py` | A capture (`gfx/capture.asm`) must redraw exactly what the straight run draws: captures from a stream at the start, the middle, mid image span and mid texture download, each redrawn by `gfxview` and compared byte for byte, screen and planes ([docs/re-renderer.md](../../docs/re-renderer.md#captures)); the runs at once as far as each waits on another's capture (`--jobs`, 4). In the regression on promG and click6. |
| `regress.py` | Runs every check over the trace corpus (`corpus.txt`): pipe, screen, planes, the approved screen, `getest -r`, the injected checks and probes, captures, and the R3000 tests, in one process, with one Vulkan device and no window ([docs/tools.md](../../docs/tools.md#the-regression-runner)). |
| `corpus.txt` | The trace corpus: each trace, its checks and its approved screen hash. |

### Readers and disassemblers

| File | What it is |
|---|---|
| `mpgtrace.py` | Reads an emulator MPG trace (`b2r -G GE8prom.u -g file`, format in `sys/mpg.asm`) and prints a summary: register traffic and the FIFO command stream. For a long trace, `tracescan`. |
| `tracescan.c` | `build/tracescan.exe`: lists a trace's FIFO commands (byte position, tag, length, first words) and VC writes at 2-3 GB/s, with no replay; finds colormap loads and big images in a long session ([docs/tools.md](../../docs/tools.md#finding-things-in-a-trace-tracescan)). |
| `gltrace.py` | Prints a `repipe --cmdseq` file (every command the CP dispatched, in order, in-band ones included, with the words its handler took) as GL calls, named from the command map's scans, with GL enum names: `python tools/re/gltrace.py bt2.seq [first [last]] [--x]` (`--x` keeps the X server's commands). Which calls a frame makes, in order, with their arguments: how backtrace's frame was read. |
| `pickscan.py` | GL picking in a trace: for every pickfeed (p.hi 11 ... p.hi 12 ... the PICKFEED interrupt), the select-mode and name commands, the hit records the GEs wrote into the user's buffer, and the count `endpick` gets back with the ODMA save registers (SGI's `G_ODMA_OFFSET_SAVE`, `G_ODMA_COUNT_SAVE`, `MPG_ODMA_TABLE_SAVE`, `MPG_ODMA_LITTLE_SAVE`; "ODMA Save registers" here until 2026-11-29) dropped (the emulator before 2026-11-13) and modelled. Replays the GEs' ODMA stores as `odma_run` does ([docs/re-pick.md](../../docs/re-pick.md)). `--words` lists every ODMA word. |
| `impdis.py` | Disassembles the "imp ucode" (passthrough 0x8000-0x807F, the plane table) at every fill of a `.gef` or `.rast` stream (a `.rast` through `rerast --pt`); the fields it reads are a GUESS fitted to the clears ([docs/re-raster.md](../../docs/re-raster.md#the-plane-table-as-imp-microcode)). |
| `ge8prom.py` | Layout of `GE8prom.u`. As a script, it writes the CP image and an i860 COFF of the GE code. |
| `cpdis.py` | Disassembles raw CP images (such as the one inside `GE8prom.u`). It started as a port of Ty's decoder, cpdisasm; its names (header) come from the ide's CP2 tests. |
| `regs.py` | GEF output register names, from the diagnostics' tables. The documents use SGI's own names for them since 2026-11-29 (`ge_gef.h`, `ge_mpg.h`, `ge_g.h`; [docs/re-gef.md](../../docs/re-gef.md)); the two disagree at MPG-side 0x3d, the diagnostics' PackerCtrl and SGI's `MPG_PACKER_CTRL_SAVE`. |

### Decoding experiments

| File | What it is |
|---|---|
| `inject.py` | Runs triangles of known geometry and colour through `repipe --inject` and pairs the GE's vertex tables with `rerast --polys`'s decodes: the base of `polyinject.py`, `shadeinject.py` and `zinject.py`. Its `model()` is the injected checks' run of the model (`steninject.py` to `smoothinject.py` below), kept while its inputs are the same: the model's sources, the trace, the script and the arguments (`NAME.key` beside the run's files; `INJECT_FRESH=1` runs anyway). |
| `polyinject.py` | Checks the XY_Poly decode: random triangles from a GL trace's state, against ge.u's vertex table. |
| `shadeinject.py` | Checks the Gouraud colour decode: random smooth-shaded triangles from a GL trace's state (`ep4`), against ge.u's vertex table. |
| `zinject.py` | Checks the depth decode: random triangles with a z per vertex from a Z-buffered GL trace's state (newtoy's), against ge.u's vertex table. |
| `glinject.py` | Feeds GL's FIFO commands ("tag word ..." lines) to the CP and GEs from a trace's state and prints what the raster sees: each fill's plane table, each XY_Poly, with -v every passthrough. For finding where a GL call lands (stencil, the clears: [docs/re-raster.md](../../docs/re-raster.md#stencil-and-the-clear-commands)). |
| `steninject.py` | Checks the stencil path: injects OpenGL stencil commands into backtrace's trace (`bt1.mpgtrace`) and checks the stencil the reference model leaves against GL's rules ([docs/re-raster.md](../../docs/re-raster.md#stencil-and-the-clear-commands)); regress.py also compares gfxview's planes on its streams. |
| `lopinject.py` | Checks the logic ops: IRIS GL's `logicop`, fifteen ops, a triangle over another in ep4's state, and OpenGL's glLogicOp under glBlendEquationEXT(GL_LOGIC_OP), four ops, in backtrace's; every pixel of the top triangle the op of the two colours ([docs/re-raster.md](../../docs/re-raster.md#logic-ops)). regress.py also compares gfxview's planes on its streams. |
| `blendinject.py` | Checks the blending path: ten glBlendFunc / glBlendEquationEXT / glBlendColorEXT modes injected into backtrace's trace (`bt1.mpgtrace`), one of its primitives over another, every pixel against GL's formula ([docs/re-raster.md](../../docs/re-raster.md#blending)); what it checks is the decode, the 12-bit arithmetic being a GUESS. regress.py also compares gfxview's planes on its streams. |
| `patinject.py` | Checks IRIS GL's polygon pattern (setpattern): a triangle injected into ep4's trace plainly and through two patterns; the drawn pixels must be its footprint's under the pattern's bits ([docs/re-raster.md](../../docs/re-raster.md#polygon-pattern)); regress.py also compares gfxview's planes. |
| `lsinject.py` | Checks IRIS GL's line stipple (setlinestyle / lsrepeat): a four-segment polyline injected into ep4's trace plainly, segment by segment and in four styles; StippleInit must decode to one running count under every repeat and the drawn pixels must be the segments' pixels whose bit is set ([docs/re-raster.md](../../docs/re-raster.md#line-stipple)); regress.py also compares gfxview's planes. |
| `aainject.py` | Shows what the GEs send for smooth lines and points: four lines plainly, with linesmooth(SML_ON) and (SML_SMOOTHER), and three points with and without pntsmooth, injected into ep4's trace; prints the coverage registers, the table loaded at passthrough 0x4100-0x413F, and each line's thresholds and side-edge slope ([docs/re-raster.md](../../docs/re-raster.md#antialiasing)). A record, not a check: `smoothinject.py` checks smooth lines. |
| `smoothinject.py` | Checks smooth lines ([docs/re-raster.md](../../docs/re-raster.md#antialiasing)), on ep4's trace: every coverage table the GEs load (both modes, widths 0.5-16) against `ge_table`, a transcription of ge.u's computation (which gfx/hlegl.asm `sm_block` also is); each smooth line's band 2 S pixels across; venice HLE's kind-5 records (smooth lines spliced into ep4, `getest -r` with `GETEST_HLE`) holding ge.u's S and table; then eight runs drawn by the model for regress.py to compare gfxview's planes with. About 10 s, 2 s with the model's runs kept (2026-12-02). |
| `packfit.py` | Checks the MPG packer's rules against the RE diagnostics' MPG1_func ([docs/re-gef.md](../../docs/re-gef.md#the-packer-0x20-0x31)): replays a run's GE MPG-side stores (`build/re/pack2.mpgtrace`) and compares with the words the subtests expected (`build/re/pack2.drive.log`, from before the packer was modelled, when every word was wrong and printed). Neither input is kept (retired 2026-11-29). |
| `splice.py` | An injection script (repipe `--inject`'s "tag word..." lines) stored into a copy of an MPG trace, before the K-th FIFO command of a tag (`--at K --tag T`) or after the last record (`--end`: in whatever context the trace ends in, often X's), so the JIT (`getest -r`) and venice HLE (`GETEST_HLE=1 getest -r`) replay the same experiment and their frames compare plane by plane. bt2's GL context is current up to its last u.hi 72 (`--at 1 --tag 172`); ep4's up to its last u.lo 04 (`--at 11739 --tag 004`). |

### SGI's test material

| File | What it is |
|---|---|
| `idbx.py` | `idbx.py DISTDIR PRODUCT OUTDIR REGEX`: extracts the files of an IRIX inst image whose idb line matches REGEX ([above](#getting-the-inputs); SGI's test vectors: [docs/tools.md](../../docs/tools.md#sgis-test-vectors)). |
| `venicefiles.py` | Every RealityEngine file in the catalogued IRIX collection (`build/irixsw.db`), by version, with every product and patch that carries it: `build` (the map, `build/re/venice/`), `show REGEX`, `extract --kind KIND` (checked against the .idb, stored by SHA-256), `kernel` (each RE driver build against `sys/irixcur.asm`'s layouts). [docs/re-venice-files.md](../../docs/re-venice-files.md) |
| `gef2rast.py` | Converts an SGI Triangle Bus test stream (`.gef`, RE diagnostics) to a `.rast` file; `-v` prints its comments, the expected CRCs among them, which nothing checks yet. |
| `rmcount.py` | `rmcount.py IN.mpgtrace OUT.mpgtrace N [WxH [DX,DY]]`: a trace's count-bearing words (CP_INIT's and GE_INIT's RM count, the textport setup's and X xinit's pixel size and tiles a line, by the kernel's rule) rewritten for N RM4s (1, 2 or 4), so a one-RM trace replays as on two or four (`GETEST_RMS`, gfxview `--rms`); what the programs ask stays the one-RM session's. With `WxH` the screen's size in them too, and with `DX,DY` its GL windows moved (p.hi 1D), so that what their programs draw lands elsewhere on a larger screen (X's drawing stays). regress.py's "rms replays" and "vof large replays" ([docs/re-raster.md](../../docs/re-raster.md#tiles-pixel-sizes-and-the-rm-count)). |
| `rastmove.py` | `rastmove.py IN.rast OUT.rast DX DY`: a stream of Triangle Bus words (gef2rast.py's, `getest -r`'s through venice JIT) with every absolute coordinate moved DX pixels right (a multiple of 320) and DY rows up (of 32), so that it draws the same picture there: the part of a larger video format's screen that no recorded stream reaches. regress.py's "vof large" ([docs/re-raster.md](../../docs/re-raster.md#formats-past-1280-x-1024)). |
| `gefsurvey.py` | Surveys the Triangle Bus test streams through `rerast`: renders, registers written, registers read ([docs/re-raster-inventory.md](../../docs/re-raster-inventory.md)). |
| `sgiimg.py` | Reads an SGI image file (the diagnostics' reference images) and writes a PNG. |
| `ntgold.py` | `ntgold.py TRACE OUT [--hle] [--model] [--keep] [NAME...]`: SGI's newtoy gold tests (`newtoy -d /usr/diags/RE/param -f -c /usr/diags/RE/gold/CRC_1`, run live: `build/re/hle/live/nt5.txt`) against a run's trace: each test's frame at its SaveImage's first read (one replay cut at every read, `getest -c`, venice JIT's GEs or the HLE), drawn in one run by gfxview under the validation layer through a pipe (`cutdraw.py`; or the model, `--model`: `rerast --cut` on `OUT/ntgold.rast`), compared with SGI's image of it (`build/diag62/.../gold/CRC_1`); a table of the drawing area's pixels equal, within 1, 4, 16 and further, and a PNG each (SGI's, ours, where they differ). About 5 s for the ten (nt2f, venice JIT; 14 s a replay each until 2026-12-02). |
| `ntcrc.py` | `ntcrc.py TRACE [LOG]`: newtoy's CRC pass in a live venice HLE run's trace (`-g`): per test, the words its DMA reads carried (the HLE's 0x60 stores into p.hi 11's buffer), whether they are the test's save rows' pixels, and newtoy's own CRC of them (`compute_crc`: rotate and XOR, [docs/re-hle.md](../../docs/re-hle.md) "Reads by DMA"); with LOG, the run's console, beside the CRC lines newtoy printed. About 4 s for nt11's ten. |
| `venfb.py` | Decodes a diagnostics frame-buffer dump (`gold/fb*.ven*`: run-length encoded 32-bit pixels) to a PNG. `venfb.py --sums FRAME N`: the sums SGI's screen compares make of a frame on N RMs, one an image engine, in their own text (`cmp` with `gold/NAME.venN`). The format is CONFIRMED since 2026-12-26: read so, SGI's 18 frames give SGI's 18 files of sums ([docs/re-tests.md](../../docs/re-tests.md#sgis-gold-frames)). |

### The command map

| File | What it is |
|---|---|
| `fifoscan.py` | Finds the FIFO commands a MIPS binary sends (libGLcore, libgl, re.so, gfxinit) in an `idadis.py` listing: tag, words, the calls ([docs/re/README.md](../../docs/re/README.md)). |
| `cmdmap.py` | The command map: `log` runs `repipe --cmdlog --rast` and `rerast --survey` over the traces, `docs` merges the logs and the scans into [docs/re/](../../docs/re/README.md) (senders -> FIFO tag -> CP handler -> GE command and ge.u routine -> GE state -> GEF -> raster). |

### Venice HLE

The tools that check venice HLE against the JIT ([docs/re-hle.md](../../docs/re-hle.md)); `splice.py`
(above) sets up its experiments.

| File | What it is |
|---|---|
| `hlecmds.py` | Venice HLE's word counts: reads `repipe --cmdseq` files and the command map's pages, and writes `gfx/hle.asm`'s `cmd_table` between its markers. |
| `hleseq.py` | Venice HLE's decoder against the CP's: `repipe --cmdseq`'s GL era against the HLE's commands (`GETEST_HLE=1 GETEST_HLESEQ=FILE getest -t`), tag, in-band flag and words, line by line. |
| `hlempg.py` | Venice HLE's MPG-side stores against the GEs' own: a trace's kind 6 records against the `> reg value high` lines `GETEST_HLESEQ` writes after each command, the host's registers command by command and the DG2's writes as one stream, with the differences the HLE makes on purpose (the light save's content, PRINTF's text, a read's pixels, though not the count before `readpixels`' and `readRGB`'s) and what it doesn't make yet counted apart. An Onyx's trace too, known by its first record; one recorded with the HLE shows nothing (its kind 6 records are the HLE's own). |
| `hleswitch.py` | `hleswitch.py TRACE [-n N] [-s SEED]`, an Onyx's trace: a context switch in the middle of the first N uses of every user command, the whole sequence IRIX sends and the way back, put into a copy of the trace; both replayed through venice HLE, and the commands, the host stores and the draw records compared, GL draws primitive by primitive. |
| `hlerecs.py` | Venice HLE's draw records against the JIT's: two `GETEST_RECS=FILE getest -t` runs (the records `vk_draw` would draw, with a marker before each tagged command), counts by type, then the first differences with the commands they came after; `--dump` lists a range (phase 2). |
| `hlewords.py` | The Triangle Bus words a trace's commands make, grouped under each command (`GETEST_WORDS=1 getest -t`'s markers): two runs compared command by command, or `--dump` a tag's first commands' words. |
| `hlevis.py` | Venice HLE's visible differences from the JIT ([docs/re-hle.md](../../docs/re-hle.md) "Fidelity"): the frames per trace in `build/re/hle/ref` (made by `build/re/hle/ref/run.sh`, not in git: each trace through `getest -r` and `gfxview -F`, JIT and HLE), both colour buffers: pixels differing at all, by one 8-bit step (16 / 4095) or more, by 64 or more, indexes, RGB / colour-index flags. |
| `hlesweep.py` | `hlesweep.py TRACE OUT [--log LOG] [--at NAME=BYTE,...] [--hle] [--keep] [NAME...]`: venice HLE against venice JIT at a JIT-recorded live run's shots (B2R logs each shot's trace byte; `build/re/hle/live/dm1.txt`'s stamps name them): one replay per pipe cut at every shot (`getest -c`), both at once, each into one gfxview under the validation layer through a pipe (`cutdraw.py`: no stream on disk; `--keep` writes and keeps them), every shot's frame written at its cut; a table of the pixels differing (both colour buffers, as `hlevis.py` counts them) and a PNG each of where. `--hle`: the HLE's side alone, against an earlier sweep's JIT frames. 17.6 s for dm1's ten shots through both pipes, 12.1 s with `--hle` ([docs/re-hle.md](../../docs/re-hle.md) "Ten demos in both modes"). |
| `cutdraw.py` | hlesweep.py's and ntgold.py's replay and draw: `getest -c TRACE - BYTES \| gfxview - -F ... -W ...` under the validation layer (BREAK, sync), the frames written at their cuts, the replay and the draw at once with no stream on disk; or through a stream file, kept ([docs/tools.md](../../docs/tools.md#from-a-trace-to-a-picture-fast)). A video format (`vof`) and an RM count (`rms`) go to both. |
| `msways.py` | `msways.py [DIR]`: venice HLE's multisampled drawing both ways `gfx/vk.asm` has, in passes of N samples a pixel and a fragment a pixel (`gfxview -M`), compared: backtrace's frame (`build/re/bt2.mpgtrace`) made multisampled by injection, 8 samples of 12-bit colour on two RMs and 16 of RGB 8/8/8 on four, a 6 x 5 grid of cells with each test, blend, logic op and mask over it, four frames drawn at once in one process (`inproc.py`) under the validation layer. It passes where no plane but the colour buffers differs, the N-sample passes ran, and no more than 100 colour pixels differ by over 64 / 4095; with `DIR`, the frames are kept there. regress.py's "ms two ways" ([docs/re-tests.md](../../docs/re-tests.md) "Multisampling's masks, lines and points"). |
| `hleprobe.py` | `hleprobe.py [NAME...] [--jobs N] [--keep] [--approve]`: the injected probes, GL commands no recorded trace has (feedback, selection, glGet, texgen, the integer forms, the texture commands between binds, glPushAttrib with the GEs' stack in a window, glDrawPixels' unsigned shorts) spliced into a recorded program's GL state (`splice.py`'s scripts), venice HLE against venice JIT: the host-memory words each command writes through the output DMA (`getest -t`, `GETEST_WORDS`, `GETEST_MPGW`), the same with the pixels of a host read, from made-up ones (`getest -r`, `GETEST_FAKEFB`, `mpgpack.py`), the images that a script leaves in the draw list, pixel by pixel without the graphics card (`getest -t`, `GETEST_RECS`, `gfx/layout.py`), or the pixels it draws (`cutdraw.py`, cut before and after, compared as `tools/gltest/check.py` compares), each probe against its approved result. regress.py runs them all, 20 at once ([docs/re-tests.md](../../docs/re-tests.md) "Injected probes"). |
| `probes/` | The probes' scripts (`NAME.txt`) and their list, `probes.txt`: each probe's kind, trace, the command it goes before and its approved result, with the documented differences each group's approval holds. Also the scripts of three of `regress.py`'s own checks, which `probes.txt` doesn't list: `rd1.txt`, `lw1.txt` and `lw2.txt`. |
| `mpgpack.py` | What a program gets from venice JIT's host reads, worked out offline for `hleprobe.py`'s "reads" probes: the GEs' stores into the MPG's packer, or the Onyx's (`getest -r`, `GETEST_MPGF`), through a copy of `sys/mpg.asm`'s and `sys/fcg.asm`'s packers, with the made-up pixels (`GETEST_FAKEFB`) that the stored references name in place of the references: the host words ([docs/re-gef.md](../../docs/re-gef.md) "The packer"). |
| `hlereads.py` | Venice HLE's answers to pixel reads (u.hi 87, 86, 80, 81 and 82, then u.hi FF; the Crimson's and the 4D/480's command numbers only): from a `GETEST_HLE=1 GETEST_FAKEFB=1 GETEST_HLESEQ=FILE getest -r` run, whose reads get made-up pixels that say where they are, each answer matched against the read modes `hx_read` can have (the buffer, the origin, the row order, what a pixel holds and its bits), printed run by run with the bank's state at the time: u.hi A2's word 7, the colour mode, the pixel mode, the window ([docs/re-hle.md](../../docs/re-hle.md) "Reads: X, IRIS GL and OpenGL"). |
| `gltest.py` | Venice HLE's GL pipeline offline: `gltest.py IN.rast OUT.rast` appends test records (`gfx/gfx.inc` `DRAW_GL`) to a stream: an RGB triangle, a colour-index quad through its own viewport and scissor in both buffers, lines and points, culled triangles, a textured quad with its download as an 0x0B group, a halftone pattern, the alpha test, the stencil written with no colour buffer and then tested, a red-only colour mask (the fragment block), a triangle and a depth-tested line on the near plane, a flat triangle in colours just below a 12-bit step, then an X Fill; gfxview draws it under the validation layer, and `gltest.py --check fb.bin` checks the pixels (phases 3 and 4). |

### Profiling the GEs

| File | What it is |
|---|---|
| `geaot.py` | The GE code as a static image, for profiling ([docs/re-ge.md](../../docs/re-ge.md#speed) "Profiling the GEs"). `image DUMP OUT.asm` turns a run's translations (`b2r -j DUMP`, or `GETEST_GEDUMP=DUMP getest`) into NASM: a symbol per block, a source line per i860 unit (its words, and IDA's listing of ge.u for the text: by default `build/re/ge_u.lst`, no longer kept, which the `idat` line in `geaot.py`'s header makes again; `GEAOT_IDA=PREFIX` names another listing, such as 0918's `build/re918/ge_u`), and a counter per block. `build.ps1 -Aot DUMP` links it into `b2r_aot.exe` and `getest_aot.exe`. `report OUT.tab COUNTS` lists the blocks by executions (`b2r_aot -k COUNTS`, or `GETEST_GECOUNT`). `dll DUMP OUT.asm` writes the same blocks without counters for IDA (`build.ps1 -AotDll`: [docs/re-ge.md](../../docs/re-ge.md#speed) "The GE code in IDA"). |

### IDA scripts: `ida/`

| File | What it is |
|---|---|
| `ida/dump.idc` | Headless IDA dump of a database to a `.lst` and a function list. |
| `ida/coff_dump.idc` | Loads an i860 COFF with Ty's `i860xp` module, then dumps it (`sweep`: also disassembles every word still unexplored). |
| `ida/tport_names.idc` | Names and comments for the textport GE code. |
| `ida/fn.py` | `fn.py PREFIX NAME-OR-HEXADDR...`: prints the named functions from a `.lst` and its function list. |
| `ida/idadis.py` | IDAPython: every function's disassembly to a text file, `$zero`-based addresses resolved (`;@hex`): the listings `fifoscan.py` reads. |
| `ida/idaflow.py` | IDAPython: every code head as `ea<TAB>disassembly<TAB>branch targets` (IDA's code references), for rebuilding a path the emulator recorded through an IRIX kernel ([docs/irix-tlb.md](../../docs/irix-tlb.md#two-identical-entries-for-one-page)). |
| `ida/idastructs.py` | IDAPython: a database's structs (members, comments, cross-references), enums and functions to JSON (Ty's `venice_map_t` / `venice_fifo_t`). |
| `ida/pyshim/imp.py` | Put on `PYTHONPATH` for IDA 8.3's IDAPython under Python 3.12 or later, which removed the `imp` module IDAPython imports (for Python processor modules). |

## Running

`GE8prom.u` is the file from [Getting the inputs](#getting-the-inputs).

```
python tools/re/ge8prom.py GE8prom.u <outdir>
python tools/re/cpdis.py <outdir>/tport_cp.bin > tport_cp.s
```

`ge8prom.py` writes `tport_cp.bin` and `tport_ge.coff`.

From the emulator: boot the IP15 PROM with the RealityEngine attached and record the MPG, then draw
what the PROM drew. With `console=G` in the NVRAM the PROM asks for the logo screen; with
`console=g` the GE draws the console window without it.

```
build/b2r.exe --system IP15 --mem 32 -c 4000 -G GE8prom.u -g build/re/prom.mpgtrace
python tools/re/mpgtrace.py build/re/prom.mpgtrace
build/repipe.exe build/re/prom.mpgtrace - --rast build/re/prom.rast
build/rerast.exe build/re/prom.rast build/re/prom.png
```

To use IDA headlessly, run IDA 8.3's `idat.exe` with IDC scripts. IDA 8.3's IDAPython imports
`imp`, which Python removed in 3.12 (this machine has Python 3.14): for the IDAPython scripts, put
`tools/re/ida/pyshim` on `PYTHONPATH` first.

```
idat.exe -A -pi860xp -otport_ge.idb "-Stools/re/ida/coff_dump.idc <prefix> sweep" tport_ge.coff
```

## Debugging the model

Environment variables of `repipe.exe` and `rerast.exe`, for debugging; their output goes to stderr,
the two rings' when `repipe` halts or exits:

| variable | what it prints |
|---|---|
| `REPIPE_BRANCHES=1` | The last 256 taken branches of the GEs (where one left its code). |
| `REPIPE_PACKETS=1` | The last 64 packets the CP sent, with the FIFO command each came from. |
| `REPIPE_CPLOG=K` | Every CP dispatch of FIFO commands K to K + 399 with the CP's STATE (a CP in the wrong state sends "bad command order", GE command 0x4E8: SGI's `GE_BAD_CP_CMD_ORDER`, a name carried to 5.3's `ge.u` from IRIX 6.0's `gecmds.h` by matched routines, INFERRED). |
| `REPIPE_CPSTEP=K` | Every CP step from FIFO command K on, 3000 at most. |
| `REPIPE_WATCHOUT=RR` | Each GE output store to raster register RR (hex) with the GE's pc (which ge.u code computes it). |
| `REPIPE_TRACEPC=lo,hi[,n[,K]]` | The first n (400) instructions the GEs run in [lo, hi), from FIFO command K on, with KR, T, the pipes and every f register (how the K-load timing was found). |
| `REPIPE_TRACER=1` | With `REPIPE_TRACEPC`: also the FIFO command's index, the GE and every r register, between the pipes and the f registers (how OpenGL's specular table builds were found). |
| `REPIPE_CPIMG=FILE` | The CP ucode RAM as loaded (the last pipe's), as big-endian words, for `cpdis.py`. |
| `RERAST_REGLOG=1` | (`rerast.exe`) Every raster register write ("r RR word"). |
| `RERAST_REGLOG_ONLY=RR,RR` | (`rerast.exe`, with `RERAST_REGLOG`) Only those registers' writes (hex; `lsinject.py`'s 0x01 and 0x51). |
| `INJECT_FRESH=1` | (the injected checks, `inject.model`) Run the model even when the run is kept; `regress.py --fresh` sets it. |
| `RERAST_IMPLOG=1` | (`rerast.exe`) Every IMP register write ("imp AA VV": the display IDs' modes). |

## Checking the emulator against the model

The emulator's RealityEngine (`gfx/`) translates the guest's CP and GE microcode to x86 and draws
with Vulkan. Each stage is checked against the reference model, byte for byte or pixel for pixel;
`regress.py` runs the first three over the whole corpus.

1. **The whole pipe** (FIFO → translated CP → translated GE) against `repipe`.

   ```
   build/repipe.exe prom.mpgtrace golden.bin --rast prom.rast
   build/getest.exe -t prom.mpgtrace out.bin
   python tools/re/rescmp.py golden.bin out.bin
   ```

   When they differ, find where: the GE's registers before every FIFO command, then unit by unit
   (r, f, the adder and multiplier stages) from the command before the first difference.
   `getest -s` translates one unit per block and writes `steps.bin` in the current directory. (Both
   walks run one GE.)

   ```
   build/getest.exe -t trace.mpgtrace out.bin st.bin
   build/repipe.exe --states trace.mpgtrace st.bin
   build/getest.exe -s trace.mpgtrace out.bin K
   build/repipe.exe --steps trace.mpgtrace K steps.bin [K2]
   ```

2. **The Vulkan back end.** It must draw a raster stream exactly as `rerast` does, every plane
   included.

   ```
   build/rerast.exe prom.rast ref.png ref.fb
   build/gfxview.exe prom.rast -W vk.bmp -L lut.bin -F vk.fb -q
   python tools/re/imgcmp.py ref.png vk.bmp --lut lut.bin
   python tools/re/fbcmp.py ref.fb vk.fb
   ```

3. **The approved screens**: each corpus trace's final screen against the one looked at and
   approved (`regress.py --approve`).

4. **The GEF output conversion** (`gfx/gef.asm`) against `gefconv.c`, over SGI's vectors (all but
   the byte-masked raw lines); `--gefcheck` checks the model itself against all 626.

   ```
   build/repipe.exe --gefcheck conv.in conv.out
   build/repipe.exe --gefvec conv.in gefvec.bin
   build/getest.exe -g gefvec.bin
   ```

5. **In the emulator.** `b2r --system IP15 -G GE8prom.u -g live.mpgtrace -W live.bmp`; `imgcmp.py`
   must find `live.bmp` equal to the trace's replay drawn by `rerast`.

`getest`'s modes and environment variables are listed in
[docs/tools.md](../../docs/tools.md#the-pipes-check-tools-getest-and-gfxview).

## Open questions

The tools carry the model's open points where they read or check it:

- The expected CRCs in SGI's Triangle Bus test streams: `gef2rast.py -v` prints them, and nothing
  checks them yet.
- The plane table's fields as `impdis.py` prints them: a GUESS fitted to the clears
  ([docs/re-raster.md](../../docs/re-raster.md#the-plane-table-as-imp-microcode)).
- Blending's 12-bit arithmetic in `raster.c`: a GUESS; `blendinject.py` checks the decode only.

## Sources

- The findings: [docs/re.md](../../docs/re.md) (overview and status),
  [re-mpg.md](../../docs/re-mpg.md), [re-cp.md](../../docs/re-cp.md),
  [re-ge.md](../../docs/re-ge.md), [re-gef.md](../../docs/re-gef.md),
  [re-raster.md](../../docs/re-raster.md), [re-display.md](../../docs/re-display.md) and
  [re-renderer.md](../../docs/re-renderer.md). The history of each finding is in the git log.
- The tools' headers: every file here starts with its usage and what it checks.
