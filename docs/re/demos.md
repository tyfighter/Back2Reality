# The sgidemos archive's demos on IRIX 5.3

The bitsavers archive `sgidemos.tar.Z` (Ty's download; IRIS 4D demo sources from around 1988-91)
has the source of several demos that the IRIX 5.3 media still installs. This page records what
each one should show according to its source, what the emulator showed, and the issues those runs
found, for triage. The 5.3 binaries are later versions, so the sources are a guide, not the exact
programs (flight on the CD is version 3.4; the archive's CLOVER1 flight is older). It is written by
hand, not generated.

Of each issue it keeps the conclusion.

## Status

As of the last runs, 2026-11-03 (run 23):

- **Run live and checked against the model's replay of the run's trace:** flight (runs 17 and 18)
  and ipaint (run 19), the final frame buffer equal in every plane; newton (run 7), the final screen
  pixel for pixel; bounce, the archive's 1989 binary (runs 20-22), live equal to replay. snoop runs
  live with real pixels (runs 10-23); blast, buttonfly and ideas run.
- **Fixed:** issues 1, 3, 4 (in the test setup), 7 and 8, and bounce's menu; issue 6 was explained
  by issue 7's fix. **Not faults:** issues 2 and 5.
- **Open:** bounce's logo and balls ([below](#bounces-depth-open)), and the loose ends of issues 2
  and 8 ([Open questions](#open-questions)).
- The runs' disk (`build/re/irix_re.img` and its backup), their traces (`build/re/demosN.mpgtrace`)
  and screenshots are no longer in `build/re` (2026-11-28); the drive scripts are
  (`build/old/p4/demos_run*.txt`, not in git).

## How they were run

`demos.sw.games` and `demos.sw.tools` were installed onto `build/re/irix_re.img` with inst (backup
`build/re/irix_re_preGames.img`; neither is kept now, so the runs can't be repeated as they were).
The drive scripts are `build/old/p4/demos_run*.txt`, and were run like this:

    python tools/drive.py build/p4/demos_runN.txt --timeout 3000 --tag demosN -- -e -q -n
    build/re/nvram_irix_re.bin -D 0,1,build/re/irix_re.img -G build/re/GE8prom.u -g
    build/re/demosN.mpgtrace -W build/re/demosN.bmp

Each script starts Xsgi with no window manager. Screens were in `build/re/demosN_NNN.bmp`.

- **Window positions:** root's `/.Xdefaults` on the image sets the position (and, when the
  program fixes none, the size) of the GL programs its geometry lines name, whatever they ask for
  ([issue 4](#issue-4-gl-windows-open-at-240-112-explained-and-fixed-2026-11-02)). From run 18 the
  scripts narrow it to buttonfly's line first.
- **Menus:** the guest's serial mouse sends a button change only once the cursor has arrived at
  its event's position (`sys/mouse.asm`), so a script gives the pointer time to arrive before a
  press (run 21 on).
- **Background programs:** IRIS GL programs fork into the background at `winopen` unless they call
  `foreground()`, so a shell's `&` job may end at once (ipaint, snoop, buttonfly) while the program
  keeps running.

## The demos

| Demo | On the media | What the source uses | Result (last run) |
|---|---|---|---|
| newton | `/usr/demos/bin/newton` | `setpattern(HALFTONE)` shadows with `zwritemask(0)`; `blendfunction(BF_SA, BF_MSA)`; lighting; `backbuffer(FALSE)` depth-only polygons | Room, model and halftone shadow drawn; the model drops on a click. The depth-only wall frames write depth only (issue 3, live in run 7). Issue 4 |
| flight | `/usr/demos/bin/flight` (3.4) | colour map; `setpattern(3)` (16 x 16 checker) shadows; `setlinestyle(1)` = 0x3333 dashed HUD ladder and view box; `defpattern` crash pattern; overlay planes | Reaches the runway (any key past the help page, then 3); the dashed "Front view" box and HUD ladder line draw stippled. The sky, the HUD and tower views (issue 7, live in run 17); the window at (0, 0) with the whole panel (issue 4, run 18). Issues 5 and 6 explained |
| blast | `/usr/demos/bin/blast` | (the archive's copy is `blast.skip`) `rectcopy`, `readsource`, overlay, `zdraw` | Starfield drawn, runs |
| buttonfly | `/usr/demos/bin/buttonfly` | lighting, `linewidth`, `backface` | From `/usr/demos` (its `.menu`): the flying menu button with its label |
| ipaint | `/usr/demos/bin/ipaint` | `lrectwrite` / `rectwrite`, `blendfunction`, `rectread` | Paints the image under the left button (issue 2, live in run 19) |
| snoop | `/usr/demos/bin/snoop` | `rectzoom`, `lrectread`, `readsource`, `rectcopy` (the zoom: the X server's ReadDisplay) | Runs (issue 1); the readout reads real pixels and the zoom shows the screen under it, at the x asked for (issue 8, live in run 23) |
| ideas | `/usr/demos/bin/ideas` | (covered earlier: [../re-raster.md](../re-raster.md#polygon-pattern)) | Whole animation plays |
| insect | machine tag LIGHT only | | Not on the RealityEngine |
| bounce | Not on the 5.3 media (only its icons, `Bounce.*.fti`); the archive's 1989 binary (COFF, `-lgl_s -lm`) from `build/re/xfer_bounce.img` | local lights (`lmdef` moved each frame), `czclear`, `lsetdepth`, `dopup` | The 1989 binary runs on 5.3's `libgl_s` (run 20): the lit room with its three moving light spots turns with the mouse; the menu works, with its grey body (run 22). Live equals replay. The logo and balls aren't drawn: **open** |

The polygon pattern and line stipple these demos use are modelled
([../re-raster.md](../re-raster.md#line-stipple)).

## bounce's depth (open)

The logo and balls should be visible (Ty). They aren't drawn: they meet the cleared depth and all
fail.

- **bounce's depth setup:** it's picked from `gversion`. `GL4DPI` and `GL4DGT` get
  `zfunction(ZF_GEQUAL)` with `lsetdepth(0x7fffff, 0xff)`, and anything else gets the original
  4D's `lsetdepth(0, 0x7fffff)`. Both copies of 5.3's IRIS GL (`libgl.so`, `libgl_s`) answer
  `GL4DRE`, so it takes the old path.
- **What the trace has (run 20):** `zfunction` once, 3 (ZF_LEQUAL, libgl's default). Every frame
  clears with `czclear(0, 0)` (u.lo 85 = 4, colour 0, depth 0). `u.hi 2E`'s depth scale and offset
  are both 4.1943e6, so the GE puts the logo's fragments near 0x6A6xxx.
- **The walls** are drawn with the z-buffer off (`zbuffer(FALSE)`). The GE then clears only 0x8000
  bit 13, and 0x8004 keeps 0x1C (compare <=, write on). With the walls' depth stored (raster.c
  `poly`, raster.asm's depth mode: compare 7 with the write), the logo and balls pass against the
  walls and draw inside the room (run 21).
- **But ideas** draws its table with the test off and then the coplanar paper on it with the test
  on. ge.u snaps vertices to 1/16 pixel, so the two can't share a depth, and the table's stored
  depth z-fought the paper. So the hardware must store nothing with the test off.

Decision (Ty, 2026-11-03 evening): nothing is stored with the depth test off
([../re-ge.md](../re-ge.md#speed), [../re-raster.md](../re-raster.md#depth-z)).

How bounce's logo and balls get drawn on the hardware is open: they meet the cleared 0. Is it the
clear, the depth mapping of `lsetdepth(0, 0x7fffff)`, or the compare's sign? Or is the 1989
binary's original-4D path simply wrong on a RealityEngine?

## bounce's menu (fixed 2026-11-03; live in run 22)

The X server fills the menu's body by tiling in the popup planes: a 16 x 16 tile, read back and
copied on, doubling the width each time (16, 32, 52), then 16 rows at a time. Each copy reads a
rectangle aligned out to whole 10-pixel leaps (640..669 for a tile at 647), and through a GE stage
that clears the reference's field 0 the data comes back as (0, y, x, 0xFFE). References now take x
from field 2 (raster.c, gfx/raster.asm `copy_pixel`), and the read-back rows start [0x24] pixels in
(issue 8). Live in run 22 (`build/old/p4/demos_run22.txt`, validation clean, live equals replay):
the body solid grey under its text and borders.

## Issues

### Issue 1: snoop: the GE executed data after a context restore (fixed 2026-11-02)

- **Seen:** `ge: halted at 00000094 on 44194000` in the emulator's log, and `repipe` on the trace
  stops at the same command (`trap at 00000094`).
- **Cause:** the CP's RESTART register ([../re-cp.md](../re-cp.md#the-context-switch)) kept 3 once
  anything had written it, so every context was saved with restart 3. p.hi FD (`POP PC; POP
  RESTART`, no STOP) then always fell into p.hi 16's POP, and a context saved there came back with
  PC 0x281E. One of the two contexts being switched (0x815040a8) had been saved idle, after a
  readback (u.hi 83) that left PBEND set and its stream entries in the packet slots; after its
  restore, the next user command met that POP, and the PBEND rule sent the copy's closing packet,
  GE command 0x2A4 (`GE_PIXELS`: SGI's `gecmds.h` name, carried to 5.3's `ge.u` by matched
  routines, INFERRED) with the restored slots as its stream. The GE ran them as code.
- **The fix (GUESS):** RESTART is the kernel's `cp_restart` flag. It is 3 only for the command that
  interrupted a handler, and a POP of it ends the handler, resuming at PC with 3.
- **Live** (run 5, `build/old/p4/demos_run5.txt`): snoop runs, and newton draws after it. `demos1`
  still halted on replay: its FDs were produced by the old CP.

### Issue 2: ipaint draws nothing (not a fault, 2026-11-02; live in run 19)

- ipaint paints with the image under the left button. From its binary (not stripped of its own
  function names): `main` loads the first image at once and converts it for the 8-bit mode
  (libgutil's `rgbi`, which in colour-index mode calls `color()` with each pixel's index: the
  trace's `color()`s, about 217,600); the main loop calls `drawit` (a `rectwrite` or `lrectwrite`
  of the whole image at the pointer) only while LEFTMOUSE is down; the right button's popup picks
  the image and the mode. The colour-index mode is ipaint's start (libgutil's `colorinit` asks
  `getdisplaymode()`, and a new GL window is in colour-map mode).
- The demo menu's entry (`/usr/demos/Performance/alpha/.m_ipaint`) runs
  `/usr/demos/bin/ipaint /usr/demos/data/images`.
- **Live** (run 19, `build/old/p4/demos_run19.txt`, validation clean): black until the left button
  goes down; two drags stamp the first image (a comic page, "WIN BIG PRIZES") along each path,
  lower-left corner at the pointer, the right way up. The final frame buffer equals the model's
  replay in every plane.
- **Open:** the pointer doesn't land where the script put it (GUESS: X's pointer acceleration on
  the emulated mouse's moves; not looked at).

### Issue 3: newton: depth-only polygons were drawn in colour (fixed 2026-11-02)

- `hide_wall_exterior` draws a frame of polygons around each visible wall with
  `backbuffer(FALSE)`, meant to write depth only; the emulator drew the top and right walls' frames
  as dark-grey bands.
- What changes is the triangles' program at 0x8044 (every newton triangle has GL's 0x8000 =
  0x01C0607C): inverted `0000 8070` / `0000 8071` for the walls and the model, `0000 8002` for the
  8 triangles after each wall's 2. The command is u.hi A2, whose word 2 is how many colour buffers
  are enabled; injecting its values decoded the program
  ([../re-raster.md](../re-raster.md#no-colour-buffer-depth-only)).
- A triangle with no colour buffer now writes only its depth and stencil, in the model and the
  emulator. **Live** (run 7, `build/old/p4/demos_run7.txt`, newton alone): no bands, and the final
  screen matches the model's replay pixel for pixel.

### Issue 4: GL windows open at (240, 112) (explained and fixed 2026-11-02)

- **The test setup, not the emulator.** Root's `/.Xdefaults` on `build/re/irix_re.img` held
  `buttonfly*geometry: 800x800+240+112` and `*geometry: 800x800+240+112`, written by the click6
  and ep4 drive scripts to give those programs a centred window without a window manager; the
  `*geometry` line reaches every GL program.
- IRIS GL's `winopen` (libgl.so `gl_g_winopen`) reads the window's resources (`$HOME/.Xdefaults`,
  `/usr/lib/X11/app-defaults`, `$XENVIRONMENT`), and a `geometry` with both x and y sets the
  position whatever `prefposition` asked; its size is taken only when the program fixed none. It
  applies the change with `XConfigureWindow`, which X honours with no window manager.
- From run 18 (`build/old/p4/demos_run18.txt`) the scripts narrow `/.Xdefaults` to buttonfly's line
  first. The file is on the image, so it stays narrowed; ep no longer gets a centred window unless
  a run adds `ep*geometry`.
- **Live** (run 18, validation clean): flight's window is at (0, 0), the whole panel on the screen,
  and the final frame buffer equals the model's replay of the run's trace in every plane.
- The 66 black rows under the panel are flight's own: it keeps them for its reports (`report_y1` 0 to
  `report_y2` 65 in `calc_window_sizes`, CONFIRMED in IRIX 6.2's flight 3.4.1, IDA, 2026-12-20).

### Issue 5: flight: the instrument dials are red until the panel is redrawn (not a fault, INFERRED 2026-11-02)

- The dial faces are in the popup planes, colour `PUP_COLOR`. flight 3.4 runs in RGB mode (it
  forces colour-index mode only when `getgdesc(16)` or `getgdesc(9)` is 0; libgl answers 12) and
  asks for `underlay(2)`, `overlay(0)`; its "overlay" drawing mode `over_drawmode` and
  `plate_ci_mode` both start as 32, `PUPDRAW` (its exported data, read from the binary).
- Watching a fuel-dial face pixel in the model's replay of run 18 (a scratch build that logs one
  pixel's writes): the panel draws it black in the colour planes, then writes 1 into its popup
  planes. The popup colour map (display ID 0x102, base 16) is written once, just before the panel,
  as 0 black, 1 red, 2 black, 3 white: IRIS GL's `PUP_CLEAR`, `PUP_COLOR`, `PUP_BLACK`, `PUP_WHITE`
  (IRIX 5.3 `GL/glconsts.h`). flight then maps only colour 3, to amber, in RGB mode. So on this
  configuration the faces are `PUP_COLOR`'s red as the guest sets it.
- The black faces "after `H`" were the panel left from before the HUD view (issue 6).

### Issue 6: flight: the 3D scene spills over the instrument panel (explained 2026-11-02)

- With the HUD on (`H`), the scene's viewport is the whole screen (the source:
  `if (hud) viewport(0, XMAXSCREEN, 0, YMAXSCREEN)`), so drawing over the panel is right. The
  panel stayed only because the near ground's huge triangles were dropped (issue 7).
- Without the HUD the scissor is the viewport (241..1279 x 399..910). With issue 7's fix the
  model's replay of run 3 fills the tower view with sky, mountains and ground, with no panel left
  over; live in run 17.

### Issue 7: flight: old frames' text stays where the scene isn't redrawn (fixed 2026-11-02)

- **The sky was never drawn.** Not double buffering: flight's loadbanks (u.hi A2) alternate the
  draw bank, and both buffers held the old page. flight clears only the depth each frame:
  `u.lo 85(2, 0, 0)` where every other clear in the corpus has word 0 = 3, so word 0 is a mask
  (INFERRED: 1 colour, 2 depth) and flight calls `zclear()`. The sky is geometry: a mesh over
  (+-512000, 0, +-512000) to an apex (0, 512000, 0), `cpack(fabe6e)` at the corners and `dc8c3c`
  at the top.
- The raster model dropped it: six XY_Polys a frame (two in the sky's colour, two in the ground's
  green, two grey), huge triangles clipped on two edges, that `poly_triangle` couldn't decode
  ("none" in `rerast --polys`): the vertices rebuilt from the edges lay wholly outside the scissor.
- **The fix:** every triangle is drawn from its edge functions, one span per row, instead of from
  rebuilt vertices ([../re-raster.md](../re-raster.md#xy_poly-triangles), fitted on the triangles
  the vertex decode handles). gfxview equals the model plane for plane on run 3's trace cut at swap
  1001 (validation clean).
- **Live** (run 17, `build/old/p4/demos_run17.txt`, flight alone, validation clean): the help page,
  then the runway under a light-blue sky with no help text, the HUD view and the tower view filled
  with sky, mountains and ground. The final frame buffer equals the model's replay in every plane.

### Issue 8: snoop: the zoom and the pixel readout show no pixel values (fixed 2026-11-02 / 03)

A host read (`lrectread`) goes u.hi 87 + u.hi FF; the GE's read feeds the CP u.hi 83, the readback
stream comes back to the GEs as for a copy (`GE_PIXELS`), and for a read the GE sends the words
to the MPG's packer (MPG-side 0x20-0x31: SGI's `G_PACKER_*` and `MPG_PACKER_*` registers,
`ge_g.h` and `ge_mpg.h`, CONFIRMED names), whose output goes by ODMA to the host. Several faults
lay on that path, each fixed:

- **The packer** (2026-11-02): modelled, fitted to the diagnostics' MPG1_func, which passes
  ([../re-gef.md](../re-gef.md#the-packer-0x20-0x31)). Each of snoop's reads is set up as
  `MPG_PACKER_COMP0`-`COMP3` = 4, 3, 2, 1, 8-bit components (`MPG_PACKER_COMPSIZE` 2),
  `MPG_PACKER_TRUNCPAD` 2 and `MPG_PACKER_DIRECTION` 0: an ABGR word per pixel.
- **The readback words** (2026-11-02): the reference carries x in field 2 as well, which the read
  stage keeps; the emulator's packer resolves it, in either form, from the GPU (a host read waits
  for the GPU; copies don't). Live in run 10: the readout shows `ff000000`, black as in the model.
- **The vertical pixel zoom** (2026-11-02): register 0x0F bits 33:19 carry the rows each pixel
  fills (decoded by injecting `rectzoom`:
  [../re-raster.md](../re-raster.md#image-writes-and-the-vertical-zoom)); the raster drew one row of
  each.
- **X's ReadDisplay** (modelled 2026-11-02): IRIS GL's zoomed `rectcopy` of the screen goes through
  the X server's `venReadDisplay` (re.so), which reads each row five times with u.lo C7 = (6, w)
  and composes what the display shows in software from the words. A read with 0x8005 bits 11:0
  clear now gets made-up words in those layouts from the pixel's colour, colour-index bit, popup
  planes and window ID (`raster.c` `snap_fields`, `gfx/raster.asm` `raster_snap_pixel`; GUESS /
  INFERRED: the hardware's pixel words aren't known, and buffer B's words carry the read buffer's
  colour). `gfxview -S` equals `rerast --snaps` on all 68,218 reads of run 12.
- **snoop's image write reversed the bytes** (2026-11-02): the CP unpacker's 32-bit pixels now take
  bytes from the bottom, field 0 = bits 7:0 (INFERRED: IRIS GL's ABGR, the packer's read order;
  [../re-cp.md](../re-cp.md)). Live in run 15: the zoom is the root weave in black and white.
- **Every other frame was black** (2026-11-02): GL draws now follow 0x807F (loadbanks' draw bank)
  and reads 0x8040 ([../re-raster.md](../re-raster.md#the-frame-buffer-model)); the model's replay
  of run 15 shows the zoom at every swap.
- **Each row came back from 3 pixels left of what was asked** (2026-11-03, live in run 23): a
  read-back row keeps its count of entries and starts [0x24] pixels in (cp.c `rbpop`, gfx/cp.asm;
  INFERRED from bounce's menu). In run 23's trace (`build/old/p4/demos_run23.txt`: snoop over an
  xterm, validation clean) every read's first packed pixel is the x that `u.hi 87` asked for:
  234,580 reads exactly, and 842 at the asked x + 500, asked in window coordinates. The zoom shows
  the xterm's text and cursor.
- **Run 12's "lightweight deactivation timed out"** (2026-11-02): the CP hung in X's cursor load
  (`u.lo ED`) after a context switch, at a stale PBEND
  ([../re-cp.md](../re-cp.md#a-pop-that-meets-a-command), rule 4); the kernel reset the pipe and X
  died.
- **A crash on a garbled stream was the emulator's** (2026-11-03): a misaligned stack, not the
  driver. `vk_draw` and `vk_read_cb`, the two vk.asm functions the raster calls, align their own
  stacks.

The first attempt at host reads hung the host's GPU and the whole machine: the read's rectangle
wasn't clipped, a GL read's y carried garbage in bits 31:25, and the copy buffer had no TRANSFER_SRC
usage. Now the rectangle is clipped (and y masked to 12 bits, GUESS), `vk_read_cb` refuses any
region outside the image, both images have TRANSFER_SRC, and the fix was run under the Vulkan
validation layers ([../re-renderer.md](../re-renderer.md#validation)) first offline, then live.
y carries garbage because GL's reads set it with GEF code 0x15 (`F13p12` in SGI's `ge_gef.h`,
CONFIRMED), a 25-bit field, and bits 31:25 keep what the GEF register held: the model feeds every
GE store, MPG-side included, into that register, and the emulator (`gfx/pipe.asm`) keeps MPG-side
stores out. Which matches the hardware isn't known; not changed.

## Open questions

- **bounce's logo and balls** ([above](#bounces-depth-open)).
- **ipaint's pointer** doesn't land where the script put it (GUESS: X's pointer acceleration;
  issue 2).
- **snoop, run 9:** X exited right after the first mouse move into the window; run 10 didn't repeat
  it. Possibly run 12's deactivation timeout (issue 8).
- **snoop, run 12's trace:** the model halts later, when the GE runs the textport after the
  kernel's reset (`fetch outside memory at 00008000`): not looked at.
- **snoop, a read at y = -77** (its readout with the mouse below the window): the GE draws no
  raster read for it and feeds the CP `u.hi 83(0, 0, 0, 0, 0)`; what the CP does with that isn't
  checked.
- **Copies' lead-in:** copies send one too (ep4's window moves: 8 for source x 8, 2 for 992); 3 for
  a right-to-left copy from x 0 is not understood.
- **The GEF output register after an MPG-side store:** the model and the emulator differ (issue 8);
  which matches the hardware isn't known.

## Sources

- The archive: `sgidemos.tar.Z` (bitsavers; Ty's download), its CLOVER1 sources; the 5.3 binaries
  (`/usr/demos/bin/*`, `libgl.so`, `re.so`) where this page reads them.
- The runs: `build/old/p4/demos_run*.txt` (not in git). Runs 1-23 are this page's; later scripts of
  the series (24-39, 2026-11-03) re-ran the same demos for the renderer and profiling work
  ([../re-renderer.md](../re-renderer.md#how-a-list-is-drawn), [../re-ge.md](../re-ge.md#speed)).
- What the fixes changed: [../re-raster.md](../re-raster.md), [../re-cp.md](../re-cp.md),
  [../re-gef.md](../re-gef.md), [../re-renderer.md](../re-renderer.md).
- SGI's names: IRIX 6.0 `gl_dev`'s `usr/include/VENICE/` (`ge_gef.h`, `ge_mpg.h`, `ge_g.h`; copies
  in `build/re/ucode_versions/include_VENICE_1101386936/`, not in git); the GE command's from the
  microcode report's Appendix B (`build/re/ucode_versions/REPORT.md`, INFERRED).
