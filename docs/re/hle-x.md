# The X server's commands, word by word

What every FIFO command the IRIX 5.3 X server sends means, for [venice HLE](../re-hle.md): each
command's words, which X operation sends it, the state it sets or uses, and what it draws. The
HLE (`gfx/hlex.asm`) draws the X desktop from these commands alone, as the JIT renderer's own draw
records ([re-hle.md](../re-hle.md) "X's 2D drawing"). The colormap and display-ID commands (u.lo
E7, E8, E9, EA) and the cursor's are carried out by `gfx/hle.asm` ([re-hle.md](../re-hle.md) "What
the GEs tell the host") and only listed here. This is the X server's counterpart of
[hle-irisgl.md](hle-irisgl.md) (IRIS GL) and [hle-opengl.md](hle-opengl.md) (OpenGL).

Labels: **CONFIRMED** means the code and the traces or the JIT agree. **INFERRED** means it follows
from the code but nothing checked it. **GUESS** is labelled. "JIT" means what the reference model
does with a command ([Sources](#sources)): what the HLE is compared with, not the hardware.

## Status

As of 2026-12-30:
- **Carried out** by `gfx/hlex.asm`, as the JIT renderer's draw records (`gfx.inc` `draw_t`):
  u.hi C0; the GC and stipple slots (u.lo C0, C1, C3, C4, C7) and the temporary scissor (C6);
  boxes, rectangles, spans, points and sloped lines (DD, DE, DB, DC, C9, CA, CD, CE, CF, D0, D2);
  text and 1-bit images (E1, E2, E3, E4, E0); window planes (E6); the pixel transfers (u.hi 7C,
  C4, 89, FF, 8B, 87), a read's pixels from the GPU through `vk_read_fb` live and zeros offline
  (getest has no GPU), ReadDisplay's pixel words (C7 {6, w})
  ([u.hi 87](#uhi-87-6-words-read-pixels)), small circles (53, 54)
  ([u.lo 53 and 54](#ulo-53-2-words-and-ulo-54-2-words-small-circles)). `gfx/hle.asm` makes the
  colormaps and display IDs (E7-EA), the cursor glyphs (ED, FC {1}, EE) and IRIX 6.2's gamma table
  (EB, FC {1}, EC) as the GEs' DG2 writes.
- **Not carried out**: VENICE_LOAD_ALTGAMMA (in no trace); u.lo C2 / C5 (never sent, and not in
  `cmd_table`: one would be logged once as unknown).
- **alu and planemask** are applied by both raster models and venice HLE as the GEs load them,
  ge.u's merge-flag rule too ([alu and planemask](#alu-and-planemask)). Checked by probes xl1 and
  xl2, offline.
- **The popup, overlay and underlay visuals and E6's fields:** each visual draws in its own planes
  under its mask and alu, and every E6 mode writes its own field of the plane words, in both raster
  models and venice HLE ([In the plane visuals](#in-the-plane-visuals), [Window
  planes](#window-planes-ulo-e6-6-words)). Checked by probe xp1 and the corpus (wm1, xt5, ov2, ov3,
  ov5: venice HLE equal to venice JIT in every plane), offline.
- **Checked**: wm1, xt5, ov3 and ov5 through the HLE are the JIT's frame exactly in every plane
  (colour, index, popup, window ID, clip ID, depth, stencil, both buffers; the plane words), and the
  displayed image (colormaps, gamma, the cursor) byte for byte. Every trace's DG2 writes are the
  GEs' (`tools/re/hlempg.py`). shad62 cut just after its four 1-bit images is the JIT's frame
  exactly, and its 98 x 98 RGB PutImage CONFIRMED the RGB channels' packing (each << 4). Live: the
  4D/480's desktop (hle4, 2026-11-27) and the Crimson's (hc1, 2026-11-28), under the validation
  layer with empty logs.
- **Transparent stipples and small circles** are drawn as X expects in both modes: both raster
  models keep the glyph rows past a glyph
  ([Differences](#differences-found-between-xs-expectations-and-the-jit)).

## Conventions

- **X coordinates:** screen-absolute, x to the right, y down, (0, 0) at the top left. H and W are
  the screen's height and width (u.hi C0's words: 1024 and 1280 under the 1280x1024 formats, the
  video format's in general, [re-display.md](../re-display.md#video-formats-vof)). Frame buffer
  (raster) row = H - 1 - Y.
- **Boxes** `{x1, y1, x2, y2}` are X's BoxRec, x2 and y2 exclusive, unless a command says
  *inclusive*.
- **Packed points** are `x << 16 | (y & 0xFFFF)`, both signed 16-bit, as X's xPoint is in memory.
  xRectangle is `x << 16 | y`, then `width << 16 | height` (both unsigned).
- **Relative coordinates** get the current **origin** added. That is the selected GC's
  `win_x` / `win_y` (u.lo C0 words 7-8), until a u.lo C7 {5, …} overrides it. Commands without the
  word *relative* are screen-absolute.
- **3-way blocks.** X sends a command's first word as an ordinary FIFO store with its tag, and
  long runs of data words as 3-way transfers (`venSeqData3/4/7/8/26/32_ip7`). The HLE sees one
  command either way.
  - Traces recorded before commit 7311475 (at least xt5) duplicate two words of a block that
    starts 8 bytes into a 16-byte line ([re-mpg.md](../re-mpg.md#3-way-transfers)).
  - xt5's cache-slot C0s are garbled this way: their clip appears two words late. Check against
    wm1 / ov3 / ep4 instead.
- **Streams end at the next command.** E0-E4 (and u.hi 8B) are run by CP loops that only the next
  tagged command ends. An injected E1 drew its background but no glyphs until a command followed.
  Each says how many words it has, and the HLE draws it at the last of them
  ([re-hle.md](../re-hle.md#drawn-at-the-last-word)).
- **SGI's names.** This page names commands by tag and by the X server's function. SGI's own
  names for the tags (`cp_x_load_gc`, `cp_x_fillbox` ...: RealityEngine2's `gl/fcg_xcpcmds.h`,
  reached through RE2, so INFERRED) are in the microcode report's Appendix A
  (`build/re/ucode_versions/REPORT.md`, not in git), and GE commands are named by SGI's
  `gecmds.h`, carried to IRIX 5.3's `ge.u` along matched routines (the report's Appendix B:
  INFERRED) ([re-hle.md](../re-hle.md#microcode-versions)). Where this page had a name of its own
  for a command, SGI's is given with it.

## The state the commands share

The GEs keep X's graphics contexts. The X server only refers to them by slot number afterwards.

| State | Set by | Used by |
|---|---|---|
| GC slots 0-256 (C0's 26 words each) | u.lo C0 | u.lo C3 |
| The current GC: colours, alu, masks, plane group, buffer, scissor, fill style, origin, pattern alignment | u.lo C3 (copies a slot); u.lo C7 overrides parts until the next C3 | every drawing command |
| Temporary scissor | u.lo C6 | everything the scissor clips, until C6 {0xFFFFFF, 0, 0, 0} |
| Stipple slots 1-152 (32 rows each) | u.lo C1 | u.lo C4 |
| The current pattern (32 × 32 bits) | u.lo C4; also overwritten by glyph runs (E1-E4, E0) and u.lo 53 | patterned fills, spans and lines |
| Pixel transfer state | u.hi 7C (pixmode), u.hi C4 (RGB mode) | u.hi 89, 8B, 87 |

**Slots.**
- `ven_initGCCaches` makes 256 GC entries with ids 1..0x100, used LRU. Id 0 is the "nfb GC", which
  re.so loads itself (`ven_loadNfbGC`) for window backgrounds and borders, solid rectangles,
  images, copies and reads.
- It makes 152 stipple entries, ids 1..0x98.
- Ids seen: GCs count down from 0x100; stipples from 0x98.

**C0 doesn't select; C3 does.** CONFIRMED by injection: C0 of another slot, without C3, leaves the
next fill in the old GC's colour. re.so behaves accordingly:
- When it reloads the slot that is current, it forgets its "current id", so the next draw sends C3
  again.
- C3 of the same id re-derives the state from the slot and drops every C7 override.
- One exception looks like an SGI bug: `venImageGlyphBlt(CW)` on a GC-cache miss sends C0 and
  records the id as current without a C3.

**Stipples.**
- C1 stores a slot. CONFIRMED: no rows reach the raster until C4.
- C4 selects a slot and loads its rows into the raster's pattern rows (passthrough 0x4140-0x415F).
- The current pattern survives C3 (CONFIRMED).
- On a stipple-cache miss, `venStippledCFillRects` sends C1 and records the id as current without
  C4, as above. Validation normally loads stipples beforehand, and the draw sends C4. In the corpus
  every patterned fill had its C4.

### How the current GC draws

- **Colour.**
  - Colour-index visuals: fg / bg is the index. The JIT stores it as the 12-bit index (r = index).
  - RGB visuals (0x81, 0x20401, 0x40101): fg is X's TrueColor pixel 0x00BBGGRR. The JIT stores
    R = (fg & 0xFF) << 4, G = ((fg >> 8) & 0xFF) << 4, B = ((fg >> 16) & 0xFF) << 4 (CONFIRMED for
    0x81, and for 0x20401 on 2026-12-24 from VisFly's windows on the Onyx and by probe xp2).
  - OPEN: DirectColor, 0x40101. There SGI's microcode stores each component << 2 (CONFIRMED by
    injection into wm1, 2026-12-24; its plane masks say the same), so that its top 10 bits are the
    8-bit value, an entry of a colour map (INFERRED), and venice HLE stores << 4 as in TrueColor.
    The display shows either as a colour, without a map ([re-display.md](../re-display.md)). No
    recording has such a window.
  - A FillTiled GC draws solid fills in tileFg, not fg (CONFIRMED, JIT).
- **Which planes:** the visual code (C0 word 6) and drawmode (word 17, low half). See the
  [visual table](#ulo-c0-27-words-load-a-gc-slot).
  - Main colour planes: CI 8 / 12-bit or RGB.
  - Popup planes: visual 0x18; overlay planes: visuals 0x12, 0x22, 0x42 (the overlay's bank 0);
    underlay planes: visuals 0x14, 0x24, 0x44. The GEs' programs and pmask0 / pmask1 put the raster
    in its plane state, which draws fg into the planes the mask names, under it (INFERRED
    2026-12-06 by injection: [re-raster.md](../re-raster.md#overlay-underlay-and-popup-planes),
    [re-display.md](../re-display.md#overlay-and-underlay)).
- **Which buffer:** colour buffer 1 when word 17's bit 28 is set (bits 31:16 0x1000: CONFIRMED) or
  after a C7 {7} with bit 12 set (IRIX 5.3's X server sends 0x1000, 6.2's 0x5000); otherwise buffer
  0 ("u.lo C7 (2 words): override the current GC", below).
- **Clip:** the scissor, words 23-24 (inclusive raster bounds), or C6's box. It clips fills, spans,
  lines, points, arcs, glyphs and images. **E6 ignores it** (CONFIRMED).
- **alu and planemask:** X's logic function and write mask, which the GEs load at C3 as the IMP
  program and 0x800E / 0x800F: [alu and planemask](#alu-and-planemask). No recorded session (the
  4D/480's or the Crimson's) has a GC with another alu than GXcopy, a partial planemask in the main
  planes or a C7 {2}.
- **Pattern (fill styles).**
  - Solid: fill style 0, with pattern mode off.
  - Stippled (2): fg where the pattern bit is 1, nothing elsewhere.
  - Opaque stippled (3): fg on 1s, bg on 0s.
  - Tiled (1), only with C7 {1, 1}: tileFg on 1s, tileBg on 0s.
  - The pattern is screen-anchored by words 25-26. At X pixel (X, Y): row
    i = 31 - ((1023 - Y + wpaty) & 31) of the C1 data (row 0 = the top row), bit
    31 - ((X + wpatx) & 31) of that row's word. The column rule is CONFIRMED on the JIT: a
    0xFFFF0000 pattern with wpatx = 0 fills X 96-111, 112-127 alternately. The row rule is
    CONFIRMED too (2026-11-27): the GEs send words 25-26 as 0x4182 / 0x4183 at C3, C4 writes row 0
    to 0x415F, and the HLE's records on that rule draw wm1's and ov3's tiled spans exactly.
- **The rows persist.** X expects one C4 to serve many boxes, and both raster models keep the
  pattern rows past a transparent-stipple primitive
  ([re-raster.md](../re-raster.md#glyphs-xy_point-in-the-glyph-mode)): probe xs1 (one C4, then
  fills, boxes and an opaque stipple's C4 between them) has venice JIT equal to venice HLE in every
  pixel and plane.
  - Opaque stipples and tiles are unaffected: the GE re-sends the rows for every primitive.
  - No trace has a second transparent-stipple fill after one C4, so the corpus never showed this.
  - The HLE draws the pattern with every primitive, as X expects.

### alu and planemask

Decoded 2026-12-05 by injection into wm1 (IRIX 5.3's ge.u under the 4D/480's X server, every alu
and visual) and read in both releases' ge.u (5.3's routines named below; 6.2's are the same code
at its own addresses). INFERRED where not said otherwise.

**The program.** C3 loads the GC's IMP program (0x8044 on; inverted, as 16-bit halves):

| GC | Program |
|---|---|
| colour index, GXcopy, no merge | `3604 0000 0000 81a0` |
| RGB, GXcopy, no merge | `0000 8070` |
| another alu, no merge | `360c 0010 3604 0180 0000 E`, E = 0x8020 \| alu << 7 |
| GXcopy, merged | `3604 0000 0f0c 0190 0000 8fa0` |
| another alu, merged | `360c 0010 3604 0180 0f0c F 0000 8fa0`, F = 0x0010 \| alu << 7 |
| the popup, overlay and underlay visuals | their own, the alu in the function entry (the overlay's GXxor `3603 0000 0000 0180 360b 0d11 0f0c 0311 0000 8fa1`), never merged: pmask0 / pmask1 name the planes ([below](#in-the-plane-visuals)) |

- The alu is GL's logic op: X's GXclear .. GXset have GL's numbering (re-raster.md "Logic ops"),
  on each 12-bit channel, or on the index.
- `8fa0` merges the result under 0x800E / 0x800F, the colour mask's fields (re-raster.md "Colour
  masks"), which C3 loads from the GC's pmask0 / pmask1 every time.

**Whether it merges: ge.u's merge flag** (5.3's [0x3330], 6.2's [0x3370]).
- GE_X_LOAD_GC (u.lo C0, sub_FFEFBD38) stores in the slot whether the planemask lacks some of the
  visual's planes, (pm & planes) != planes: planes 0xFF, 0xFFF and 0x7FFF for the colour-index
  visuals 0x10011, 0x10021 and 0x10041, 0xFFFFFF for 0x81, 0x20401, 0x40101 and 0x201 (CONFIRMED
  by injection for 0x10011, 0x10021 and 0x201: 0x201 merges under 0xFFFFFE, not under 0xFFFFFF),
  else 1. The pmask words don't decide it: a GC of planemask ~0 with a partial pmask1 merges
  nothing.
- GE_X_SELECT_GC (u.lo C3, sub_FFEFC4B0; 6.2's sub_FFEF9878) copies the slot's flag into the merge
  flag **only when the GC's planemask isn't the current plane mask** (5.3's [0x3334], 6.2's
  [0x3374]), which it then becomes. Else the flag stays as the last GC or override left it.
- The current plane mask is also set by u.hi C0 (0, and the flag set), by C7 {2} (its value) and
  by buffer 1, of C7 {7} or of a GC's drawmode 0x40 (pm << 8).
- So after C7 {2, m} on a GC of every plane, which doesn't merge, a GC whose planemask is m draws
  without its mask, until a C3 of another planemask: CONFIRMED by injection (GXor under 0xF0 after
  C7 {2, 0xF0} wrote all 8 bits, also after a C3 of another slot) and from the code. X expects the
  mask there. No trace has a C7 {2}.

**C7 {2, m}** (GE_X_MISC, sub_FFEFB7E0): ge.u computes 0x800E / 0x800F from m as re.so computes
pmask0 / pmask1 for the visual ([the table](#ulo-c0-27-words-load-a-gc-slot); sub_FFEFB528) and
rebuilds the program with the merge flag as it is; m becomes the current plane mask. Over a GC of
every plane it changes nothing drawn. Its 0x201 case isn't modelled (X never sends it).

**Buffer 1** (C7 {7}: 5.3's value 0x1000, 6.2's & 0x3000 = 0x1000; or C3 of drawmode 0x40 with
word 17's bit 28): 0x800E = pmask1 >> 20 and 0x800F = 0, and the current plane mask pm << 8. What
a colour index in buffer 1 makes of those masks isn't known (GUESS: a CI pixel's second buffer a
byte up); the models and venice HLE take them as they are.

**ImageText draws in GXcopy** whatever the alu, as X11 has it: ge.u loads the copy program (merged
when the flag is set) for E1's background and glyphs, then the GC's again; and from E3 until u.hi
C6 (GE_X_GLYPH_END) or the next C3. E2 (PolyText) and E4 without E3 take the GC's alu.

**Opaque 1-bit images.** Under fill style 3 E0's XY_X spans carry Misc (Triangle Bus 0x4A) bit 7,
0x82 where a transparent one has 0x02: the enabled pixels whose bit is clear are drawn in
StpBackground (0x44), bg's 12-bit R | G << 12 | B << 24 (0x120340560 for 0x123456) or the index in
bits 11:0, through the same logic op and mask (GUESS: the hardware's rule; the corpus has no
opaque E0).

**Where they apply:** every draw, fills, spans, lines, points, text, 1-bit images, images and
copies.

#### In the plane visuals

The popup (0x18), overlay (0x12, 0x22, 0x42) and underlay (0x14, 0x24, 0x44) visuals' draws go to
the raster's plane state, whose planes and mask 0x800E / 0x800F name
([re-raster.md](../re-raster.md#overlay-underlay-and-popup-planes)): the planemask is that mask, and
the alu applies to the planes' value (INFERRED 2026-12-06 by injection into wm1, probe xp1: GXxor in
each visual, and planemasks 0x0F, 1, 0xF0 and 2). C7 {2, m} there puts 0 in 0x800E and re.so's value
for the visual in 0x800F (CONFIRMED by injection, 5.3's ge.u): the overlay's (m & cimask) << 20
names bank 0's planes as pmask1 does, but the popup's (m & 3) << 18 and the underlay's (m & cimask)
<< 12 name no planes there, so the GC draws nothing until the next C3 (what the hardware makes of
0x800F's bits 19:12 is OPEN; X sends C7 {2} only in venTiledCFillRects' general tiles, which no
trace has). venice HLE: gfx/hlex.asm `gc_ops` (the op, no merge), `planes`, `pl_kind`, C7 {2}'s
`.mpl`.
- Both raster models: the program's logic op and merge on every record (re-raster.md "XY_X").
- venice HLE (`gfx/hlex.asm` `gc_ops`, `gc_mflag`, `lop_now`): each record's [18] carries the logic
  op; under the merge an Edge record's fragment block carries the mask, and a box is an Edge record
  instead of a Fill (venice JIT's X boxes are edge primitives); Image records carry both.

**Checked** offline (docs/re-tests.md "Injected probes"): probes xl1 and xl2, every X primitive
under GXcopy, GXxor, GXcopy under 0x0F, GXxor under 0x3C, GXclear, GXinvert, GXand, and GXor under
0xF0 after a C7 {2, 0xF0} (the flag rule: unmasked), in an 8-bit colour-index visual and in
TrueColor. venice HLE equals venice JIT in every pixel X reads; in colour-index pixels' unused G
and B fields an image's or a copy's values carry the index in the HLE and 0 in the JIT. gfxview
equals raster.c on the injections, the validation layer's logs empty.

## Summary

| Tag | Words | X server function(s) | X operation | Does |
|---|---|---|---|---|
| u.hi C0 | 5 | venInit (sub_5F8300B8) | server start | screen size; raster set-up; clears the whole frame buffer |
| u.lo C0 | 27 | ven_loadAndAllocCachedGC, ven_loadNfbGC | ValidateGC / any draw | load GC slot |
| u.lo C3 | 1 | every drawing function | any draw | select GC slot |
| u.lo C1 | 33 | ven_loadCachedStipple | ValidateGC, stippled / tiled draws | load stipple slot |
| u.lo C4 | 1 | stippled / tiled fills and spans | | select stipple, load pattern rows |
| u.lo C7 | 2 | lines, tiles, arcs, copies, reads, underlay | | override one thing in the current GC |
| u.lo C6 | 4 | lines, glyphs | | temporary scissor / restore |
| u.lo DD | 4 | all rectangle fills, lines, window paint | PolyFillRect, FillRects, PolyLine, PaintWindow | fill one box |
| u.lo DE | 16 | FillRects, PaintWindow | | fill four boxes |
| u.lo DB | 2 | venPolyFillRect* | PolyFillRectangle (1 clip rect) | fill one relative rectangle |
| u.lo DC | 8 | venPolyFillRect* | PolyFillRectangle (1 clip rect) | fill four relative rectangles |
| u.lo C9 | 2 | venFillSpans* | FillSpans | one span |
| u.lo CA | 8 | venFillSpans* | FillSpans | four spans |
| u.lo C2, C5 | 4, 1 | venFillSpansStippled64 | FillSpans, opaque stipple narrower than 64 | one-row pattern (never sent) |
| u.lo D2 | 2 | venLineSS, venSegmentSS | PolyLine, PolySegment (thin, solid) | one sloped line |
| u.lo CD | 1 | venPolyPoint, venDrawPoints, venLineSS, arcs | PolyPoint, a line's last point | one point |
| u.lo CE | 8 | venPolyPoint, venDrawPoints | PolyPoint | eight points |
| u.lo CF | 9 | venPolyPoint | PolyPoint CoordModePrevious | eight relative points |
| u.lo D0 | 2 | venPolyPoint | PolyPoint (many clip rects) | one absolute point |
| u.lo 53 | 2 | venPolyFillArc, venZeroPolyArc | PolyFillArc, PolyArc (circles ≤ 32) | choose a circle pattern |
| u.lo 54 | 2 | same | | draw that circle |
| u.hi C2 | 1 | venImageGlyphBltTE*, venPolyGlyphBltSolidTE* | ImageText / PolyText, terminal fonts | starts an E1 / E2 run |
| u.lo E1 | 9 + n | venImageGlyphBltTE6/8/10/16/32 | ImageText8/16, terminal font | background box + glyphs |
| u.lo E2 | 9 + n | venPolyGlyphBltSolidTE6/8/10/16/32 | PolyText8/16, terminal font | glyphs |
| u.hi C3 | 1 | venImageGlyphBlt(CW), venPolyGlyphBltSolid(CW) | ImageText / PolyText, other fonts | starts an E3 / E4 run |
| u.lo E3 | 4 | venImageGlyphBlt(CW) | ImageText | background box |
| u.lo E4 | 7 + n | venImageGlyphBlt(CW), venPolyGlyphBltSolid(CW) | | one glyph |
| u.hi C6 | 1 | the same four | | ends an E3 / E4 run |
| u.hi C1 | 1 | venDrawMonoImage, venDrawOpaqueMonoImage | 1-bit images | starts an E0 |
| u.lo E0 | 9 + n | same | | a 1-bit image |
| u.hi 7C | 2 | copies, images, reads | | pixel transfer mode (IRIS GL `pixmode`) |
| u.hi C4 | 1 | copies, images, reads | | RGB or colour-index transfer |
| u.hi 89 | 8 | venCopyRect, CopyWindow (sub_5F82DE44) | CopyArea, CopyWindow | copy a rectangle |
| u.hi FF | 1 | copies, reads | | go (SGI's `cp_feed_cp_from_gef`): the GEs act on the copy / read |
| u.hi 8B | 16 + n | venDrawImage | PutImage | write pixels |
| u.hi 87 | 6 | venReadImage, venReadDisplay | GetImage, ReadDisplay | read pixels to the host |
| u.lo E6 | 6 | venValidateVisual, venDrawCID, venPaintWindowBackground, ven_initUnderlay | window map / move / expose | window-ID, clip-ID, overlay, popup planes |
| u.lo ED, p.hi FC {1}, u.lo EE | 1, 32 + n, 1 | the kernel (VENICE_LOAD_CURSOR ioctl), in X's context | cursor change | cursor glyph into DG2 SRAM |
| u.lo E7, E8, E9, EA | | venInstallColormap, venStoreColors, venValidateMode, venChangeDIDCmap | colormaps, display IDs | carried out by `gfx/hle.asm` ([re-hle.md](../re-hle.md#what-the-ges-tell-the-host)) |

`venSetSpans` is an empty stub: SetSpans sends nothing. `venSolidZeroSeg` (which builds a D2) is
dead code. The server's own commands: u.hi 83 after a copy or read is fed back by the GEs to the CP
(the `f` records in cmdseq); the HLE never makes it.

## Screen and graphics contexts

### u.hi C0 (5 words): screen init

| Word | Meaning | Value seen |
|---|---|---|
| 0 | pScreen->width | 0x500 (0x401 at 1025x768_60, vl1) |
| 1 | pScreen->height | 0x400 (0x300 at 1025x768_60) |
| 2 | pixel size: 0x10 small, 0x20 medium, 0x40 large (venice_info `pixel_depth` 0 / 1 / 2) | 0x10 |
| 3 | venice_info `tiles_per_line` (ceil(xpmax / (80 × RMs)), the kernel's rule: [re-raster.md](../re-raster.md#tiles-pixel-sizes-and-the-rm-count)) | 0x10 (13 at 1025x768_60) |
| 4 | venice_info `baseTileAddr` | 0 |

- **Sent by:** venInit's helper sub_5F8300B8, once per server start. The 42 EAs follow from the
  same function.
- **What it does:** ge.u's handler (GE command 0x308, `GE_X_XINIT`; SGI's name for u.hi C0 is
  `cp_x_xinit`) initialises the raster for X: passthroughs 0x1001-0x101E, 0x4160-0x4199,
  0x8000-0x807F. Then it clears the whole screen in 80-pixel blocks: 0x4194 op 4, with a plane
  table of 128 entries naming word after word of the pixel, every block. Words 2-4 set the raster's
  pixel size (CONFIRMED 2026-12-07 from 6.2's ge.u, `sub_FFEF7A50`): ge.u keeps word 2 as the
  words a pixel (0xFFFA0258, by which its fill programs address a pixel's words) and sends
  0x418C / 0x8001 = 3 / 0x40 for 0x40, 1 / 0x20 for 0x20 and 0 / 0 otherwise, then 0x418B = word
  3 and 0x418D = word 4 ([re-raster.md](../re-raster.md#tiles-pixel-sizes-and-the-rm-count)).
- **In the JIT:** window IDs become 0 and colour 0 everywhere. CONFIRMED by injection.
- **HLE** (`hx_screen`): the JIT's records exactly: a Fill of the screen that clears both colour
  buffers to colour index 0, the depth, the stencil, the window IDs and the clip IDs, then buffer
  1 again.

### u.lo C0 (27 words): load a GC slot

Word 0 is stored with the tag. Words 1-26 are `pvenCGC` + 0x18 .. + 0x7C, sent as one 3-way block.
The names are re.so's own, from `ven_printCachedGC`.

| Word | Name | Meaning |
|---|---|---|
| 0 | cache_id | slot 0-256 |
| 1 | planemask | gc->planemask, as X has it |
| 2 | fg | gc->fgPixel |
| 3 | bg | gc->bgPixel |
| 4 | alu | gc->alu: GXclear 0 .. GXset 15; 3 = GXcopy |
| 5 | lineWidth | gc->lineWidth |
| 6 | visual | the window's visual code (nfbWindowPriv + 0x14; table below) |
| 7, 8 | win_x, win_y | the drawable's screen origin (pDrawable->x, y), signed: the origin |
| 9, 10 | pat_x, pat_y | gc->patOrg |
| 11 | fillStyle | 0 FillSolid, 1 FillTiled, 2 FillStippled, 3 FillOpaqueStippled |
| 12, 13 | tileFg, tileBg | a two-colour tile's colours (venGCPriv + 0x10 / 0x14). Junk unless the GC is tiled: 0x3c006e00 seen |
| 14, 15 | pmask0, pmask1 | the plane mask in the pixel's layout (below) |
| 16 | cimask | 0xFF (CI 8), 0xFFF (CI 12), 0x7FFF (0x10041), 3 / 0xF / 0xFF (2- / 4- / 8-plane overlay, underlay or popup), 0 (RGB) |
| 17 | buffer << 16 \| drawmode | bits 31:16 = 0x1000 when the window is multibuffered (MBX) and the GC writes its other buffer: colour buffer 1. Bits 15:0: drawmode 0x10 main planes, 0x20 popup, 0x40 overlay, 0x80 underlay |
| 18 | patternctl | 2 when fillStyle is 2 or 3, else 0 |
| 19 | clipql | float: x1 & ~1 |
| 20 | clipqr | float: (x2 & ~1) + 1 |
| 21 | clipqt | float: (ytop & ~1) + 1 |
| 22 | clipqb | float: ybot & ~1 |
| 23 | scissor1 | (ytop - 1) \| ybot << 11: raster rows ymax \| ymin << 11, inclusive (Triangle Bus 0x45) |
| 24 | scissor2 | il(x1) \| il(x2 - 1) << 12, inclusive, x interleaved ([re-raster.md](../re-raster.md#coordinates); 0x4D) |
| 25 | wpatx | (-(win_x + pat_x)) & 31: passthrough 0x4182 |
| 26 | wpaty | (win_y + pat_y - H) & 31; slot 0 uses H + 1. Passthrough 0x4183 |

**The clip box (x1, ytop, x2, ybot)** is in raster terms: (box.x1, H - box.y1, box.x2, H - box.y2)
of the GC's composite clip, **only if that clip is one rectangle**. Otherwise it is the whole
screen (0, H, W, 0), and X clips in software: it sends absolute pieces (DD, D0, C9) or brackets
commands with C6.
- The relative commands that rely on the scissor are only sent when the clip is one rectangle: DB,
  DC, CE, CF, 53/54, and D2 without C6.
- The clipq floats are only for coarse rejects. The scissors are the exact bounds.

**Decoded (wm1 16462):** id 0xFD, fg 1, bg 1, GXcopy, visual 0x18 (popup), window (900, 600),
clipq 900 / 987 / 425 / 362, scissor x 900..986, raster rows 363..423 = X rows 600..660: an 87 × 61
popup menu. CONFIRMED.

**pmask0 / pmask1** are computed by `ven_parseCachedGC` from planemask (pm) per visual:

| Visual & 0xFFFFF | X visual (re.so's tables) | pmask0 | pmask1 | cimask | drawmode |
|---|---|---|---|---|---|
| 0x10011 | the 8-bit main-plane visuals, every class (X's default) | 0 | (0x7F00 \| pm & 0xFF) << 16 | 0xFF | 0x10 |
| 0x10021 | the 12-bit main-plane visuals | 0 | (pm & 0xFFF) << 16 | 0xFFF | 0x10 |
| 0x10041 | (not in re.so's visual tables) | 0 | (pm & 0x7FFF) << 16 | 0x7FFF | 0x10 |
| 0x81, 0x20401 | 24-bit TrueColor (R 7:0, G 15:8, B 23:16) | B << 12 \| 0xF00 \| G | R << 20 \| 0xF00F0000 | 0 | 0x10 |
| 0x40101 | 24-bit DirectColor | (pm & 0xFC00) >> 10 \| (pm & 0xFF0000) >> 6 \| 0xC03C0 | (pm & 0xFF) << 18 \| (pm & 0x300) << 22 \| 0x3C030000 | 0 | 0x10 |
| 0x201 | none: what CopyWindow forces, "every plane" | pm | pm | 0 | 0x10 |
| 0x12 / 0x22 / 0x42 | 2 / 4 / 8-plane overlay PseudoColor | 0 | (pm & cimask) << 20 | 3 / 0xF / 0xFF | 0x40 |
| 0x14 / 0x24 / 0x44 | 2 / 4 / 8-plane underlay PseudoColor | (pm & cimask) << 12 | 0 | 3 / 0xF / 0xFF | 0x80 |
| 0x18 | the popup visual (2 planes) | (pm & 3) << 18 | 0 | 3 | 0x20 |

- **Flags above bit 19** (CONFIRMED 2027-01-01 in the modules' capability tables and
  `venValidateMode`, 5.3, 6.2 and 6.5.22): 0x100000 turns the transparent pixel round: with it a
  normal-plane visual has pixel 0 transparent, so that the underlay shows, and an overlay visual has
  no transparent pixel (the overlay display ID's `OPAQUE`). 0x200000 marks the visuals with stereo
  buffers (the display ID's `STEREO`). The parser masks them off. A C0 with 0x110011 draws like
  0x10011, in buffer 0 (CONFIRMED). The buffer comes from word 17 only.
- **The GEs pass pmask0 / pmask1 on** as passthroughs 0x800E / 0x800F (raster doc's "colour mask").
- **TrueColor's R and B:** ge.u's C7 {2} computes them as above, and so they land in the colour
  mask's R, G and B fields (INFERRED).
- **Seen in the corpus:** 0x10011 (X's windows), 0x18 (4Dwm's menus), 0x12 (ov2), 0x201 (CopyWindow,
  ep4), 0x81 (load3d).

**Senders:**
- `ven_loadAndAllocCachedGC` (sub_5F839958), from ValidateGC and from any draw whose GC has no slot.
- `ven_loadNfbGC` (sub_5F839C54) for slot 0. It sends C0 {0, …} only when a field changed, then
  always C3 {0}.

**HLE:** store the 26 words in the slot; nothing else (CONFIRMED).

### u.lo C3 (1 word): select a GC

| Word | Meaning |
|---|---|
| 0 | cache_id |

The current GC becomes the slot's state, and every C7 override is dropped.
- X sends it before a draw whenever its own current id differs.
- After a C0 of the current slot, after tiles (TiledC), and after a negative line origin, X forgets
  its current id, so C3 comes again.
- What the GEs send the raster: 0x4182 / 0x4183 = words 25 / 26, 0x4184, 0x418E = 0 (or 2 with a
  pattern), 0x8000, 0x8005, 0x800E / 0x800F, the IMP programs at 0x8040-0x804B, 0x8068-0x806C and
  0x807F.
- Whether the program merges under the plane mask is ge.u's merge flag, taken from the slot only
  when the GC's planemask isn't the current plane mask ([alu and planemask](#alu-and-planemask)).
- CONFIRMED.

### u.lo C1 (33 words): load a stipple slot

| Word | Meaning |
|---|---|
| 0 | stipple id, 1-0x98 |
| 1-32 | rows 0-31, top row first; bit 31 = the leftmost pixel |

- **Sender:** `ven_loadCachedStipple` (sub_5F839EAC). The rows are a 3-way block straight from the
  pixmap's bits: already expanded to 32 × 32 by venExpandStipple / venTilePatterns.
- **Loaded from:**
  - ValidateGC: the GC's stipple; a two-colour tile as a 1-bit pattern (1 = tileFg); or each plane
    of a general tile.
  - The fills on a cache miss.
- Stores only (CONFIRMED). If the slot was X's current stipple, X forgets that, so C4 follows.
- **Example:** wm1 16610, id 0x95, rows alternating 0x55555555 / 0xAAAAAAAA (4Dwm's grey).

### u.lo C4 (1 word): select a stipple

| Word | Meaning |
|---|---|
| 0 | stipple id |

- The slot's rows become the current pattern. The GE writes them to 0x415F down to 0x4140 (row 0 →
  0x415F).
- **Senders:** venStippledCFillRects, venTiledCAccelFillRects, venTiledCFillRects,
  venPolyFillRectStippledC / TiledC / TiledCAccel, venFillSpansStippledC / TiledCAccel / TiledC.
  Sent when the id differs from X's current stipple, which X resets to -1 after any glyph run or 53.
- CONFIRMED.

### u.lo C7 (2 words): override the current GC

| Word | Meaning |
|---|---|
| 0 | selector |
| 1 | value |

| Selector | Value | Meaning | Senders | Confidence |
|---|---|---|---|---|
| 1 | 1 / 0 | Pattern mode on / off (0x418E = 2 / 0). On: draws go through the current pattern. A FillTiled GC draws opaque tileFg on 1s and tileBg on 0s; any other GC draws fg on 1s only | {1,1}: TiledCAccel and TiledC fills and spans. {1,0}: after 53/54, TiledC's first pass, Stippled64 | CONFIRMED (JIT) |
| 2 | mask | the plane mask: 0x800E / 0x800F recomputed for the visual, the program rebuilt with ge.u's merge flag as it is; the value becomes the current plane mask ([alu and planemask](#alu-and-planemask)); in the popup and underlay visuals nothing is drawn after it ([In the plane visuals](#in-the-plane-visuals)) | TiledC | INFERRED (injection, every visual; ge.u's code) |
| 3 | pixel | Colour override. A solid GC fills in it. A following C7 {1,1} draws the pattern's 1 bits in it, on a FillTiled GC too (0 bits: tileBg). A FillTiled GC's pattern-off fills stay tileFg | TiledC (0, then all ones) | CONFIRMED (JIT): see below |
| 5 | x << 16 \| y | the origin for relative commands | lines: {5,0} first, {5, win origin} after | CONFIRMED. A negative x or y draws nothing (JIT); X never sends one |
| 6 | 0xFFFF, w, 0xFFFE | ReadDisplay: start, read pixel words from w, end (0x8005) | venReadDisplay | code |
| 7 | 0x1000 (IRIX 6.2: 0x5000) / 0 | colour buffer 1 (bit 12) / 0 | CopyWindow, venValidateClip | CONFIRMED for 0x1000; 0x5000 INFERRED (recc3: the JIT draws it in buffer 1). 0x4000 not known |
| 8 | 1 / 0 | underlay mode on / off | ven_initUnderlay, ven_closeUnderlay | GUESS; no effect in the JIT |

Every override lasts until the next C3 (CONFIRMED for 5).

**venTiledCFillRects** (general tiles, every plane its own stipple) relies on 1-3:
1. C7 {3,0}, C7 {2, ~varying planes}, C7 {1,0}, then the boxes.
2. C7 {3, all ones}, C7 {1,1}.
3. Per varying plane i: C7 {2, 1 << i}, plane i's C1 / C4, the boxes.

For a general tile, tileFg (venGCPriv + 0x10) is 0. So step 1 zeroes the planes the tile never
sets, and each pass of step 3 writes 1 on the pattern's 1 bits and tileBg on its 0 bits, through
the one-plane mask.

**Injected (JIT):**
- On a FillTiled GC with tileFg = tileBg = 0, C7 {3, 0xFF}, then C7 {1,1}, drew 0xFF on the 1 bits
  and 0 on the 0 bits. The mask C7 {2, 1} changed nothing: a GC of every plane doesn't merge, and
  C7 {2} doesn't change that (ge.u's merge flag). What makes a TiledC GC merge isn't known.
- The colour is taken when the pattern mode is set: C7 {3, 0x33} sent after C7 {1,1} left the
  pattern tileFg / tileBg.
- On a solid GC, C7 {3, 0x55} filled in 0x55. A C7 {1,1} after it drew 0x55 on the 1 bits.

No trace has a TiledC sequence: only two-colour tiles (TiledCAccel) occur.

### u.lo C6 (4 words): temporary scissor

| Word | Meaning |
|---|---|
| 0-3 | x1, y1, x2, y2: a box, screen-absolute, exclusive |
| restore form | 0x00FFFFFF, 0, 0, 0: back to the GC's own scissor |

- **What it does:** replaces the scissor (it doesn't intersect it) until the restore form
  (CONFIRMED by injection).
- **Senders:**
  - venLineSS / venSegmentSS around a sloped line (D2) that crosses one clip box: C6 {box}, D2,
    restore. Once per box it touches.
  - Every glyph function, when a multi-rectangle clip meets the text box in exactly one rectangle.
- **Example:** td_sf 12516575: C6 {95, 281, 134, 291}, then E3 / E4 text, then the restore.
  wm1 / ov3 have none.

## Rectangles and spans

All of them draw with the current GC: colour, alu, planemask, plane group, buffer, pattern, and
the scissor (C6 or words 23-24). **Fill rule:** X's, every pixel in [x1, x2) × [y1, y2).

### u.lo DD (4 words) and u.lo DE (16 words): boxes

| Word | Meaning |
|---|---|
| DD 0-3 | x1, y1, x2, y2: screen-absolute, exclusive, signed |
| DE 0-15 | four boxes, box i in words 4i..4i+3 |

- **Senders:** X sends boxes four at a time as DE and the rest as DD.
  - venSolidFillRects, venStippledCFillRects, venTiledCAccelFillRects, venTiledCFillRects (nfb's
    FillRects: boxes already clipped).
  - venDrawSolidRects (slot 0).
  - venPaintWindowBackground / Border (slot 0, GXcopy, the window's background or border pixel).
  - venPolyFillRect* when the clip has several rectangles: X intersects every rectangle with every
    clip box itself.
  - venLineSS / venSegmentSS for horizontal and vertical segments.
  - venValidateClip (slot 0, colour 0, both buffers of a double-buffered window). It sends each box
    as {x1, y1, x2 - 1, y2 - 1}, one pixel short on the right and bottom; that is in its code.
- **Examples:**
  - DD {100, 100, 110, 105} filled [100,110) × [100,105) with the origin at (200, 300): no origin
    (CONFIRMED by injection).
  - wm1 16614, its first DE: {193, 169, 948, 201}, {193, 201, 201, 409}, {940, 201, 948, 409},
    {193, 409, 948, 417}: four boxes framing (201, 201)-(940, 409), with slot 0.

### u.lo DB (2 words) and u.lo DC (8 words): rectangles, relative

| Word | Meaning |
|---|---|
| DB 0 | x << 16 \| y: signed, relative |
| DB 1 | width << 16 \| height: unsigned |
| DC 0-7 | four rectangles, two words each, as DB (the request's xRectangle words) |

- **Senders:** venPolyFillRectSolid, …StippledC, …TiledC, …TiledCAccel (PolyFillRectangle) when
  the GC's clip is one rectangle. Batches of four go as DC (word 0 stored, words 1-7 by 3-way); the
  rest as DB. The GE adds the origin; the scissor clips.
- **Draws:** [x + ox, x + ox + w) × [y + oy, y + oy + h). Zero width or height draws nothing.
- **CONFIRMED** by injection: DB {(5,6), (4,3)} with origin (10, 20) filled X 15-18 × 26-28, and
  y = -1 is signed.
- **Example:** ov3's DC `00000000 00010019 00000000 03220001 00000018 03220001 03210000 00010019`
  is an 802 × 25 outline: four 1-pixel rectangles.

### u.lo C9 (2 words) and u.lo CA (8 words): spans

| Word | Meaning |
|---|---|
| C9 0 | x << 16 \| y: screen-absolute |
| C9 1 | width |
| CA 0-3 | four points |
| CA 4-7 | their four widths |

- **Draws:** pixels x .. x + width - 1 on X row y.
- **Senders:** venFillSpansSolid, …StippledC, …TiledCAccel, …TiledC (sub_5F846210), and Stippled64
  (C9 only). That is X's FillSpans: polygons, wide lines, arcs drawn by mi. Spans go four at a time
  as CA, the rest as C9.
  - With a multi-rectangle clip, X clips them itself (miClipSpans) and the scissor is the whole
    screen.
- **CONFIRMED** by rerast:
  - wm1 16506: C9 {(902, 656), 82} drew raster row 367, x 902-983, with the GC's origin at
    (900, 600). No origin.
  - ov3 16885: CA {(1055,220), (1054,221), (1053,222), (1056,222); 2, 3, 2, 2} matches row by row.

### u.lo C2 (4 words) and u.lo C5 (1 word): one-row patterns (never sent)

- **Sender:** venFillSpansStippled64 only. ValidateGC picks it for FillOpaqueStippled with an
  uncacheable stipple narrower than 64 pixels. It calls ErrorF for every span: debug code.
- **Sequence:** C3, C7 {1,0}, C5 {6} (5 if FillStippled). Per span: C2 {stipple width,
  (x + patOrg.x) mod width, row word 1, row word 0}, then C9. At the end: C5 {0}, C7 {1,1}.
- **What they do** (INFERRED 2027-01-01 from ge.u and SGI's Triangle Bus stream of X's dashes,
  `x_stip_xy`): C2 is a pattern of up to 64 bits: its length, the place in it where the next span
  begins, and its two words (PG_LINESTP1 and 2, 0x42 and 0x43). C5 turns it on and off in
  PG_LINESTPCTL's (0x4C) bits 1:0 (6.5.22's 0xFFEE64A0): 0 clears bit 1, off; 1 and 5 make them 2,
  on, the gaps left alone; 2 and 6 make them 3, the gaps drawn in the background's colour. Not in
  any trace, and not in `cmd_table`: the HLE would log one once as unknown and draw nothing.
- SGI's names for them are `cp_x_load_dash` and `cp_x_select_dash`: a dash pattern loaded and
  selected, which this sender uses for spans.

## Lines, points and arcs

From the line functions' code and injection into the JIT. X sends these only for zero-width
(`lineWidth` 0 / 1), solid, FillSolid GCs. Wide, dashed and patterned lines go to mi, which
produces spans (C9 / CA), DD / DE and points.

### u.lo D2 (2 words): a sloped line

| Word | Meaning |
|---|---|
| 0 | x1 << 16 \| (y1 & 0xFFFF): start, relative |
| 1 | x2 << 16 \| (y2 & 0xFFFF): end, relative |

- **Senders:** venLineSS (PolyLine) and venSegmentSS (PolySegment), only for segments neither
  horizontal nor vertical; those become DD. X sends C7 {5,0} first, so in practice the words are
  screen coordinates.
- **Draws (JIT):** |dmajor| + 1 pixels, both endpoints included. The pixel at major step k is offset
  floor(k · |dminor| / |dmajor| + 1/2) on the minor axis: ties round away from the start point.
  Example: (100,100)→(110,105) puts the tie pixels at y = 101 for x = 101 and 102; the reverse line
  puts them at y = 100 for x = 100 and 101. A zero-length D2 draws nothing.
  - X's PolyLine sends the last point separately as CD (below). Real hardware may leave the last
    pixel out, as GL lines do: that is an open question.
- **Example:** bt3's cmdlog: {0x014000FB, 0x01450100} = (320, 251)→(325, 256). The only D2 trace
  (bt3) is gone; the rule above comes from injected lines.

### u.lo CD (1 word), CE (8 words), CF (9 words), D0 (2 words): points

| Command | Words | Coordinates |
|---|---|---|
| CD | x << 16 \| y | relative |
| CE | eight points, x << 16 \| y (word 0 stored, 1-7 by 3-way: the CP takes 8 words, and so does `cmd_table`: hlecmds.py's OVERRIDE, as for CF's 9) | relative |
| CF | word 0: base point (not drawn); words 1-8: dx << 16 \| dy | each point = the previous + d, relative |
| D0 | x, y as two signed words | absolute |

- **Draws:** one pixel per point, clipped by the scissor (CONFIRMED by injection, each).
- **Senders:**
  - venPolyPoint, one clip rectangle: CE for batches of 8, CD for the rest. CoordModePrevious: CD
    {first}, a CF per 8, CD for the rest.
  - venPolyPoint, several clip rectangles: D0 for each point inside a clip box.
  - venDrawPoints (nfb's DrawPoints, origin 0): CE / CD.
  - venLineSS: CD for a PolyLine's last point, unless capStyle is CapNotLast or the line is closed
    (first request point = last, more than 2 points). X tests the point against the clip boxes
    itself and sends it with origin 0.
  - venZeroPolyArc's helpers: arcs as points.
- **Example:** wm1 16637-16644, GC 0xF9 with its window at (201, 201): C7 {5,0}, DD {314,203,325,204},
  DD {325,203,326,219}, DD {315,219,326,220}, DD {314,204,315,220}, CD 0x013A00CB = (314, 203),
  C7 {5, 0x00C900C9}. A closed 12 × 17 rectangle.
  - Its last point still got a CD, because the closed test compares raw request words.

### u.lo 53 (2 words) and u.lo 54 (2 words): small circles

| Command | Word | Meaning |
|---|---|---|
| 53 | 0 | d: the circle's diameter (width = height) |
| 53 | 1 | 1 filled (PolyFillArc), 0 outline (PolyArc) |
| 54 | 0, 1 | x, y: the arc's bounding box's top left corner, relative |

- **What ge.u does** (CONFIRMED 2026-12-07 from IRIX 5.3's base ge.u):
  - 53 (`GE_X_CIRCLEPAT`, 0xFFEF8F10) keeps a descriptor at 0xFFFA4B7C: rows << 16 | entry << 8 |
    3, bit 24 set above 16 rows. A filled circle has d rows and entry d + 32; an outline has d + 1
    rows and entry d. It then loads the entry's bitmap into the pattern rows (sub_FFEF8E00, from
    the pointers at 0xFFF0A944: 16-bit rows up to 16 rows, 32-bit rows above).
  - 54 (`GE_X_CIRCLE`, 0xFFEF9000) draws those rows as a rows × rows glyph at (x, y) plus the GC's
    origin, in fg, through the scissor. It leaves 0x418E = 2, so X sends C7 {1,0} after the run
    and forgets its current stipple.
  - ge.u's context restore (sub_FFEFA320) loads the circle rows again when the descriptor's type
    is 3.
- **The bitmaps are X's own circles** (INFERRED 2026-12-07: every table in every ge.u from IRIX 5.0
  to 6.5 equals these rules, row for row; IRIX 4.0.5's ge.u has no circles):
  - **Filled, d = 1-32:** X11's rule for PolyFillArc. X's coordinates are pixel centres, so a full
    circle at (0, 0) of width d has its centre at (d/2, d/2) and radius d/2. Pixel (x, y) is drawn
    when (2x - d)² + (2y - d)² < d². A pixel whose centre is on the circle is drawn when the inside
    is to its right (2x < d), or at the top when the inside is below it (2x = d, 2y < d): the
    protocol's rule for a pixel on a boundary. The `<=` form gives 28 of the 32; it differs at
    d = 10, 20, 26 and 30, whose circles pass through pixel centres.
  - **Outline, d = 1-31:** the sample server's zero-width arc, `miZeroArcPts` (mi/mizerarc.c, after
    Pitteway), for a full circle of width d, on d + 1 rows.
  - The outlines equal re.so's own table (off_5F942EC0) except for d = 12 and 13.
  - `build/re/hle/x/circles53.txt` holds the bitmaps as the JIT's ge.u drew them (not in git).
- **When X sends them** (re.so's venPolyFillArc, 0x5F8479B8, and venZeroPolyArc, 0x5F840D94):
  - PolyFillArc with one clip rectangle, |angle2| ≥ 360 × 64, width = height ≤ 32. An arc of
    width 1 and odd height is dropped (X's rule draws nothing for it: INFERRED).
  - PolyArc with width = height < 32, or the arc's box entirely inside a multi-rectangle clip.
  - 53 at a request's first circle, and again only when d changes; 54 for every circle; C7 {1,0}
    after the run, or before an arc that goes to mi.
- X expects every 54 to draw the last 53's circle (INFERRED from re.so's run and ge.u's restore), so
  both raster models keep the rows
  ([re-raster.md](../re-raster.md#glyphs-xy_point-in-the-glyph-mode)).
- Not in any trace. Everything above comes from the code and injection.
- **HLE** (`hx_arc`): 53 makes the bitmap by the rules above (`circ_fill`, `circ_line`); 54 draws it
  as a glyph through the GC (`glyph`), every 54 the last 53's circle, as X expects. Checked offline
  by probes xc1 and xc2 ([re-tests.md](../re-tests.md#injected-probes)): venice HLE equals venice
  JIT in every pixel and plane (approved 2026-12-07 by Ty).

## Text and 1-bit images

All glyph bitmaps are MSB-first (bit 31, or bit 15 of a 16-bit row, is the leftmost pixel). Only
1 bits are drawn. Each run overwrites the pattern rows, so X forgets its current stipple
afterwards.

### u.hi C2 (1 word), u.hi C3 (1 word), u.hi C1 (1 word): run prefixes

- SGI's names for the three (INFERRED) are `cp_x_text_init`, `cp_x_glyph_init` and
  `cp_x_monoimage_init`: each sets up the run it prefixes.
- The word is always 0x02461111. It is a CP unpacker setting (GUESS); u.hi 5E carries the same
  word.
- **C2** comes before every E1 / E2. It is CP-only: PBCOUNT, PBEND, PBCONTINUE and registers 60/61
  and 65/66; no GE packet.
- **C3** opens an E3 / E4 run. GE 0x3A0 (`GE_X_GLYPH_INIT`) sets 0x418E = 2 and the edge slopes.
- **C1** comes before E0. It appears in no IRIX 5.3 trace; IRIX 6.2's X sends it before every E0.
- **HLE:** draw nothing.

### u.lo E1 and u.lo E2 (9 + n words): terminal-font text

| Word | Meaning |
|---|---|
| 0 | x: the first cell's left edge, relative |
| 1 | y - fontAscent: the cells' top row, relative |
| 2 | w: font minbounds.characterWidth, the cell width |
| 3 | h: fontAscent + fontDescent |
| 4 | ngroups = ceil(nglyph / k) |
| 5 | nglyph |
| 6 | ngroups × h = n, the number of data words |
| 7 | ngroups - 1 |
| 8 | h - 1 |
| 9.. | the data, group by group; each group h words, top row first |

- **Glyphs per word**, k = 5 for w ≤ 6 (TE6), 4 for 7-8, 3 for 9-10, 2 for 11-16, 1 for 17-32.
  These are venValidateGC's thresholds; k is not 32 / w.
- **Packing:** in a group's row word, bit (31 - j·w - i) is pixel i of the group's glyph j. Group g
  starts at x + g·k·w.
- **E1 (ImageText; venImageGlyphBltTE6/8/10/16/32):**
  - First fills [x, x + nglyph·w) × [y, y + h) (plus the origin) in **bg**.
  - Then draws the glyph bits in **fg**.
  - A group's empty slots draw nothing.
  - These functions are installed for terminal fonts shorter than 32 pixels.
- **E2 (PolyText; venPolyGlyphBltSolidTE*, FillSolid GCs only):** the glyph bits in fg, no
  background.
- **alu:** E1 draws in GXcopy whatever the GC's alu, as X11's ImageText; E2 takes the GC's
  ([alu and planemask](#alu-and-planemask)).
- **Sequence:** [C0] [C3 id] [C6 box] u.hi C2, E1 or E2 [C6 restore].
- **CONFIRMED:**
  - wm1 16627 (E1): an edge box 96 pixels wide for 8 glyphs in bg 0x18, then four groups at
    x = 218, 242, 266, 290 in fg 0x19.
  - xt5 16309: {17, 2, 12, 17, 1, 1, 17, 0, 16} + 17 words with the window at (101, 101): one
    12 × 17 cell, [118,130) × [103,120).
  - bt2 16614 (E2): {8, 4, 12, 17, 2, 4, 34, 1, 16}.
  - Raster row = 1023 - Y (X rows 103-119 drew on raster rows 904-920).
  - Injected with the origin at (10, 20), fg 0x2A, bg 0x2B: E1 {5, 6, 8, 4, 1, 2, 4, 0, 3,
    FF000000, 81810000, 00FF0000, 18180000} filled [15, 31) × [26, 30) in bg. It drew glyph 0's
    bits 31:24 and glyph 1's bits 23:16 of each row in fg.

### u.lo E3 (4 words): ImageText background

| Word | Meaning |
|---|---|
| 0-3 | x1, y1, x2, y2: screen-absolute, exclusive: (x, y - fontAscent, x + overallWidth, y + fontDescent); CW fonts: x + nglyph·w |

- **Draws:** fills the box with bg, in GXcopy whatever the GC's alu; the E4 glyphs after it too,
  until u.hi C6 ([alu and planemask](#alu-and-planemask)).
- **CONFIRMED** on wm1 16649: {237, 179, 275, 195} in bg 0xF became raster x 237-274 on rows
  829-844.

### u.lo E4 (7 + n words): one glyph

| Word | Meaning |
|---|---|
| 0 | x + leftSideBearing: relative |
| 1 | y - ascent: the glyph's top row, relative |
| 2 | w = rsb - lsb, 1-32 |
| 3 | h = ascent + descent, 1-32 |
| 4 | packed: 1 if w ≤ 16, else 0 |
| 5 | n = (h + 1) / 2 if packed, else h |
| 6 | n - 1 |
| 7.. | rows, top first |

- **Rows:** packed, rows 2i and 2i+1 are bits 31:16 and 15:0, with bit 15 of each half the left
  pixel. Unpacked, one row per word, bit 31 the left pixel.
- **Odd h, packed:** the last word's low half is memory junk; ignore it.
- **Draws:** the glyph's 1 bits in fg.
- **Senders:** venImageGlyphBlt(CW) after E3, and venPolyGlyphBltSolid(CW) for proportional or
  constant-width fonts up to 32 × 32. Glyphs with zero width or height are skipped.
- **Sequence:** [C0] [C3] [C6 box] u.hi C3, [E3], E4 × n [C6 restore], u.hi C6.
- **CONFIRMED** on wm1 16650: {44, 15, 9, 8, 1, 4, 3, 31803300, 16001c00, 1c003400, 6600c600}
  drew a 9 × 8 'e' at screen (237, 184) in fg 0. The window was at (193, 169).
- **Injected** with the origin at (10, 20): E4 {5, 6, 9, 3, 1, 2, 1, 8080FF80, 0080ABCD} drew rows
  x 15 and 23 / 15-23 / 23 at y 26-28. The junk half 0xABCD was ignored.

### u.hi C6 (1 word, always 0): end of an E3 / E4 run

SGI's name for it is `cp_x_glyph_end` (INFERRED). GE 0x3A4 (`GE_X_GLYPH_END`) restores the GC's
raster state: 0x4182 / 0x4183, 0x418E = 0, 0x8000, 0x8044-0x804B, 0x806C, 0x807F. HLE: the GC's
alu again after E3's GXcopy (`hx_glyphend`).

### u.lo E0 (9 + n words): a 1-bit image

| Word | Meaning |
|---|---|
| 0, 1 | x, y: screen-absolute, the top left |
| 2, 3 | width, height (already clipped by X) |
| 4 | bit offset of each row's first pixel, 0-31 |
| 5 | wpr: words per row = ceil((offset + width) / 32) |
| 6 | height × wpr = n |
| 7 | height - 1 |
| 8 | wpr - 1 |
| 9.. | rows, top first. Pixel i is bit 31 - ((offset + i) & 31) of row word (offset + i) >> 5. Drop the bits past the width: they are junk |

- **Senders:** venDrawMonoImage (transparent) and venDrawOpaqueMonoImage (opaque), nfb's 1-bit
  image hooks.
- **Colours come from slot 0, not from E0.** Both senders first load slot 0 with fg, alu, planemask
  and fillStyle 2 (transparent: fg on 1s). The opaque one also loads bg and fillStyle 3 (bg on 0s).
  The E0 words are the same for both. INFERRED.
- **Opaque:** the GEs mark the XY_X spans with Misc bit 7 and send bg as StpBackground
  ([alu and planemask](#alu-and-planemask)).
- **Sequence:** [C0 {0, …}, C3 {0}] u.hi C1, E0.
- Not in any IRIX 5.3 trace. IRIX 6.2's server sends the same layout, e.g. shad62 13953
  {464, 703, 6, 20, 0, 1, 20, 19, 0} + 20 words.

## Copies, images and reads

These all use slot 0, loaded with the operation's alu, planemask, the window's visual and buffer.
Its scissor is the whole screen. Their y word is a **raster** row: the rectangle's bottom row,
H - (Y + h) for an X rectangle at Y of height h.

### u.hi 7C (2 words): pixmode

| Word | Meaning |
|---|---|
| 0 | name: an IRIS GL `PM_*` token (`GL/glconsts.h`) |
| 1 | value |

| Name | Token | X's value | Meaning |
|---|---|---|---|
| 0 | PM_SHIFT | 0 | |
| 1 | PM_EXPAND | 0 | no 1-bit expansion |
| 5 | PM_SIZE | the drawable's bits per pixel (8 / 16 / 32); 32 for ReadDisplay | bits per host pixel |
| 6 | PM_OFFSET | 0 | (X puts its row skip in 8B's header) |
| 8 | PM_TTOB | 1 for images and reads; 0 around a copy, then 1 again | 1: the first row is the top row |
| 9 | PM_RTOL | 0 | |
| 0xB / 0xC | PM_INPUT_FORMAT / TYPE | 0 (PM_ABGR) / 2 (unsigned byte) | RGB visuals only |
| 0xD / 0xE | PM_OUTPUT_FORMAT / TYPE | 0 / 2 | RGB visuals only |
| 0x64 | (not in glconsts.h) | 1 before, 0 after | visual 0x40101 only (GUESS) |

The state lasts in the context: CopyWindow sends only {9,0} and {8,0}. CONFIRMED (code, every
trace).

### u.hi C4 (1 word): RGB mode

| Word | Meaning |
|---|---|
| 0 | 1: RGB transfers (32-bit ABGR, the 7C formats); 0: colour index of PM_SIZE bits |

- Sent before every X 89, 8B and 87 (SGI's name for it, `cp_x_pixels_init`, INFERRED, says as
  much). It is 0 on the 5.3 desktop and 1 for RGB visuals (load3d) and ReadDisplay. Only the CP's
  RGBMODE changes.
- RGBMODE is part of the context's CP state, saved and restored with it
  ([re-cp.md](../re-cp.md#the-context-switch)).

### u.hi 89 (8 words): copy a rectangle

| Word | Meaning |
|---|---|
| 0, 1 | w, h |
| 2 | source x |
| 3 | source y: raster bottom row |
| 4 | destination x |
| 5 | destination y: raster bottom row |
| 6, 7 | h - 1, w - 1 |

- **Draws:** destination (dx + i, dy + j) gets source (sx + i, sy + j). The whole source is read
  first, so overlapping copies come out right ([re-raster.md](../re-raster.md#the-readback-path)).
- **Senders:**
  - **venCopyRect (CopyArea, one box at a time):** [C0 / C3 0], 7C {9,0} {8,0} {6,0} {0,0}
    {5, bpp} {1,0}, [the RGB formats], u.hi C4, 89, FF, 7C {9,0} {8,1}.
  - **CopyWindow (sub_5F82DE44):** slot 0 with visual forced to 0x201 (every plane), GXcopy,
    planemask ~0. For a double-buffered window it first sends C7 {7, 0x1000} (IRIX 6.2: 0x5000)
    and copies every box in buffer 1, then C7 {7, 0}. Then per box: 7C {9,0} {8,0}, 89, FF. Boxes
    are pre-sorted against overlap. On 6.2 this is the window move of recc3 (2026-11-29: the Icon
    Catalog moved 18 left and 51 up, a 1080 x 802 copy from (53, 122) to (35, 173), once per
    buffer).
- **Which planes move:**
  - CI8 → the index planes; 0x18 → the popup planes; the overlay and underlay visuals → their
    planes (the raster's plane state: a copy there takes the planes' value, probe xp1's CopyArea;
    GUESS for the hardware); 0x201 → everything.
  - Whether "everything" includes the plane words (the window ID, the clip IDs, the popup planes,
    the overlay and underlay) is open: the models copy the colour.
- **Examples:**
  - wm1 16216 {8, 4, 0, 0x3FC, 8, 0x3FC, 3, 7}: the root weave, X (0,0) → (8,0). One 4 × 4 image
    and 17 doubling copies fill the screen.
  - ep4 17863 {984, 984, 8, 8, 0, 40, 983, 983}: a window moved.
- Words CONFIRMED (code; re-cp.md agrees). Planes INFERRED.

### u.hi FF (1 word, 0xDEADBEEF): go

- Always right after 89 or 87. The CP gives it to one GE as GE command 0x58,
  `GE_FEED_CP_FROM_GEF`, and only then do the GEs do the copy or read. The HLE acts at FF
  (INFERRED; `gfx/hle.asm` `h_pixgo`). SGI's name for u.hi FF is `cp_feed_cp_from_gef` (INFERRED).
- After FF the GEs feed back u.hi 83 (SGI's `cp_do_read`) {leaps - 1, x mod 10, 0, 0,
  (rows - 1) >> 8} through their MPG-side `G_FEED_CP` / `G_FEED_CP_END` stores
  ([re-gef.md](../re-gef.md)). That is internal.

### u.hi 8B (16 + n words): PutImage

| Word | Meaning |
|---|---|
| 0, 1 | w, h |
| 2 | x |
| 3 | y: raster bottom row |
| 4, 5, 6 | 4, 0, 0 (GL's lrectwrite sends word 6 = 1) |
| 7 | 0x0F000000 \| skip << 16; skip = (data address & 3) × 8 bits |
| 8, 9 | bpp, bpp: 8, 16 or 32 |
| 10 | 0x3331 / 0x13330 / 0x2466666 per bpp (GUESS: CP unpacker set-up; ignore) |
| 11 | 0 |
| 12 | n = h × wpr, wpr = ceil((skip + w·bpp) / 32) |
| 13, 14 | h - 1, w - 1 |
| 15 | skip + pad: the bits of each row that aren't pixels |
| 16.. | n data words: rows top first, wpr words each, pixels MSB-first from bit 31 - skip |

- **Pixel format:** 8 / 16-bit pixels are indexes. A 32-bit pixel is ABGR, R in bits 7:0 (INFERRED
  from the read format; the corpus' RGB data are grey). IRIX 6.2's shad62 has a 98 x 98 RGB image,
  channels up to 255: drawn as ABGR, each channel << 4, it gives the JIT's pixels (CONFIRMED,
  2026-11-27: `gfx/hlex.asm` `hx_image`). A goes to the alpha planes as A << 4 (CONFIRMED by
  injection, 2026-12-08: xl2's PutImages with twelve A values from 0x01 to 0xFF, venice JIT's
  alpha planes), as GL's ABGR images' A does. None of the 7,531 RGB PutImages on disk (in 37 of
  the 57 traces) has an A byte set.
- **Transport:** up to 10240 words go by 3-way blocks; larger images by the VENICE_DMAWRITE ioctl
  (IDMA), the same words.
- **Draws:** w × h pixels at X (x, H - y - h), through the slot-0 GC.
- **Examples:**
  - wm1 16196 {4, 4, 0, 0x3FC, 4, 0, 0, 0x0F000000, 8, 8, 0x3331, 0, 4, 3, 3, 0} + 00000007
    00070000 00000700 07000000: the root weave's 4 × 4 tile, white (7) at x = 3, 1, 2, 0 on the
    top four rows. CONFIRMED with rerast.
  - ov3 16552: 18 × 16 at X (1013, 119), pad 16, the first of a column of four 26 rows apart.

### u.hi 87 (6 words): read pixels

| Word | Meaning |
|---|---|
| 0, 1 | w, h |
| 2 | x |
| 3 | y: raster bottom row |
| 4, 5 | h - 1, w - 1 |

**GetImage (venReadImage):**
- The pixmode block, u.hi C4, 87, FF.
- X then polls the rdata page (screen private + 0xC = map base + 0x5000). It waits for a non-zero
  word 0, clears it, and copies h rows of wpr words from word 1 on: rows top first, packed per
  PM_SIZE (indexes, or ABGR words).
- Reads over 2047 words go through VENICE_DMAREAD instead, at most 0x7F000 bytes of whole rows a
  call (X divides them): the kernel sends each call's 87 and FF between a p.hi 11 and a p.hi 12, and
  the answer goes by ODMA into X's buffer (the HLE's too, with X's state:
  [re-hle.md](../re-hle.md#reads-by-dma); none is in the traces).
- X's save-unders are these reads, written back with 8B when a menu goes away.
- **The pixels:** the GEs' own stores carry none: they send reference words through the MPG's
  packer, which turns them into the pixels (sys/mpg.asm `pk_ref`). The traces show what X got:
  shad62's 6 × 20 read at (464, 703) came back as rows of two words, `16161616 16160000`, 8-bit
  indexes from bit 31 down and the rest of the word 0, which X wrote back with 8B. The HLE sends
  the words itself (gfx/hlex.asm `hx_read`): live, the pixels from the GPU through `vk_read_fb`,
  as the JIT's host reads get them; offline (getest), zeros, or with `GETEST_FAKEFB=1` made-up
  pixels that say where they came from (`tools/re/hlereads.py`: nt1's three GetImages read bank
  0's 8-bit indexes, the top row first). hle4's live reads gave X the screen's
  pixels: the 105 x 159 PutImage X wrote back over the toolchest's area was the marble.
- **Whose state:** X's, in X's context (the current GC's colour buffer, X's u.hi 7C PM_SIZE and u.hi
  C4). The same u.hi 87 from IRIS GL's `lrectread` and OpenGL's glReadPixels is answered with the GL
  context's own window, read buffer and pixel mode (gfx/hlegl.asm `hgl_rdmode`:
  [re-hle.md](../re-hle.md#reads-x-iris-gl-and-opengl)).

**ReadDisplay (venReadDisplay, re.so 0x5F83F5BC; the words below CONFIRMED from its code):**
1. Slot 0's GC (sub_5F839C54: C0 and C3 {0} when its words change, C3 {0} alone while the screen's
   flag at +0x78 is set), u.hi 7C {0xB, 0}, {0xC, 2}, {6, 0}, {0, 0}, {5, 0x20} (PM_SIZE 32),
   {1, 0}: ABGR / unsigned byte; C4 {1}, C7 {6, 0xFFFF}.
2. Per row, five times with w = 0, 2, 4, 6, 8: C7 {6, w}; 87 {n, 1, x, 1023 - row, 0, n - 1}; FF
   {0xDEADBEEF}; wait; copy n words. Then the compositor (sub_5F83EF18) makes the row's colours
   from the five words.
3. C7 {6, 0xFFFE} at the end.

The words are raw pixel words, which X composites
([re-raster.md](../re-raster.md#what-a-host-read-gets)). The HLE makes them as venice JIT's host
reads do, with the same routine (gfx/raster.asm `raw_word`): pixel word w of each pixel from its
four bands (`vk_read_fb`'s `RD_SRC_RAW`: colour buffers 0 and 1, the depth and the plane words),
words 4-8 in the layout of the pixel's display ID's IMP entry, other words 0, and zeros before the
first {6, w}. One read-back, of the read's columns and the 64 rows either side, serves the row's
five reads and the rows near it while nothing is drawn (`hx_read`'s `rdc_*`, as `raster_snap_pixel`
keeps its own). Checked offline by tools/re/regress.py's "rd1 reads" (tools/re/probes/rd1.txt
spliced into wm1): venice HLE's 32 answers on getest's made-up pixels are `tools/re/hlereads.py`'s
RAW rule word for word, and venice JIT's 32, with wm1's 17 before them, equal the model's (gfxview
-S and rerast --snaps), over display IDs of the CIMODE, GAMMA and 8BIT layouts; the summary approved
2026-12-07 by Ty. Not run live.

**Example:** load3d 15455 {6, 0x14, 0x1D0, 0x12D, 0x13, 5} = X (464, 703), 6 × 20. Words CONFIRMED;
the answer's layout INFERRED from X's copy loop.

## Window planes: u.lo E6 (6 words)

| Word | Meaning |
|---|---|
| 0 | mode (below) |
| 1 | id |
| 2, 3 | x1, y1 |
| 4, 5 | x2, y2: **inclusive** (X sends box.x2 - 1, box.y2 - 1); screen-absolute |

**Draws:** a masked write of one field into every pixel of the rectangle. **The scissor doesn't clip
it** (CONFIRMED: a GC scissor of x 102-105 left E6's 100-109 whole).

Each mode is a GE plane program: a word of the pixel record, a mask (0x8008) and a value (0x8009),
read off ge.u's output for each mode, injected. The two sources hold a 16-bit mask M =
0x8008[7:0]:[31:24] and value V = 0x8009[27:20]:0x8008[19:12], and the word becomes (word & ~M) | (V
& M) ([re-raster.md](../re-raster.md#overlay-underlay-and-popup-planes), the plane words):

| Mode | Id | Pixel word, 0x8008, 0x8009 | Field written | Sender |
|---|---|---|---|---|
| 1 | display ID 0-31 | word 0, 0xF8, id << 23 | word 0 bits 15:11, the window ID | venValidateVisual → sub_5F82B088 (the window's DID over the region that changed) |
| 2 | overlay display ID 0-7 (DID 32-39) | word 0, 0x07, id << 20 | word 0 bits 10:8, the overlay display ID | same, for ids ≥ 32 |
| 0x11 | clip ID 0-63 | word 1, 0xFC, id << 22 | word 1 bits 15:10, the clip ID | venDrawCID: the window's rrm clip ID, normal windows |
| 0x12 | overlay clip ID (cid - 0x3F) | word 2, 0xF0, id << 24 | word 2 bits 15:12, the overlay clip ID | venDrawCID, overlay windows |
| 0x14 | underlay clip ID (cid - 0x4E) | word 2, 0x0E, id << 21 | word 2 bits 11:9, the underlay clip ID | venDrawCID, underlay windows |
| 0xC1 | 0 | word 0, 0x3C03C000, 0 | word 0 bits 5:2 set (M = V = 0x003C): X's opaque-normal bits | ven_initUnderlay (whole screen), venDrawCID (underlay screens), venPaintWindowBackground, plane group 0 |
| 0xD1 | 0 | word 0, 0x3C000000, 0 | word 0 bits 5:2 cleared | plane group 1 |
| 0xD2 | 0 | word 0, 0x03000000, 0 | word 0 bits 1:0 cleared, the overlay's flags | plane group 2 |
| 0xF2 | 0 | word 3, 0xFF0000FF, 0 | word 3 cleared, both of the overlay's banks | plane group 2 |
| 0xF4 | 0 | word 2, 0x01, 0 | word 2 bit 8 cleared, the underlay enable | plane group 0 |
| 0xE4 | 0 | word 2, 0x01, 1 << 20 | word 2 bit 8 set | venValidateVisual, region index 41 (sub_5F82B140) |
| 0xF8 | 0 | word 0, 0xC0000000, 0 | word 0 bits 7:6 cleared, the popup planes | plane group 3: popup (sub_5F82B1E8) |

- **The fields** are INFERRED 2026-12-06 from where X's ReadDisplay compositor (re.so
  `sub_5F83EF18`) takes each and what it does with it
  ([re-display.md](../re-display.md#overlay-and-underlay)): the opaque-normal bits (5 buffer 0's, 4
  buffer 1's, X setting 3:2 with them) hide the underlay, the underlay enable shows it where the
  colour is 0. Every mode writes its field and nothing else, in both models (the fill rule on ge.u's
  own programs) and venice HLE (gfx/hlex.asm `e6_tab`), equal for every mode (probe xp1's row 5).
- **Plane groups:** venValidateVisual clears plane group k over the region that changed with
  sub_5F82B1E8: 0 → 0xC1 + 0xF4 (the underlay off), 1 → 0xD1, 2 → 0xD2 + 0xF2 (the overlay
  cleared), 3 → 0xF8 (the popup planes cleared). 4Dwm's menus going away send 0xF8 over the
  menu's rectangle (ov3, nine times). What group 1, the opaque-normal bits cleared, stands for in
  X is a GUESS: the main planes, made transparent to the underlay.
- **The popup planes stay** under modes 1, 2, 0x12 and the rest; only 0xF8 clears them. In ov2,
  snapshot's full-screen frame, which the kernel's stale overlay clip puts on its button's left and
  bottom edges, stays when X sends 0x12 over the button
  ([re-raster.md](../re-raster.md#overlay-underlay-and-popup-planes)).
- **Sequence at server start:** E6 {1, 0, 0, 0, 1279, 1023}, E6 {1, 1, 0, 0, 1279, 1023}: the root's
  display ID 1 everywhere.
- **Mapping a GL window:** E6 {1, did} over its region (DIDs 7, 9, 12 seen), then E6 {0x11, cid}
  (clip IDs 0, 1).
- **Modes in the corpus:** 1, 2, 0x11, 0x12, 0xF8.

## The cursor: u.lo ED, p.hi FC {1}, u.lo EE

These aren't in re.so. The kernel sends them for the VENICE_LOAD_CURSOR ioctl, in X's graphics
context: **they are cursor glyphs**, from FC's own data words.

| Command | Words | Meaning |
|---|---|---|
| u.lo ED | id << 3 | start loading cursor glyph id (0-31; VENICE_MAX_CURSOR_ID) |
| p.hi FC | 1, then 31 fillers (1, 2, … 0x1F), then the glyph's words | the kernel's continuation of a stream: the IDMA'd glyph |
| u.lo EE | id | end of the load (the GEs send only `GEF_ENDPKT`, the end of their output packet) |

**What the GEs do.**
- ED's handler pops the id, then takes glyph words in an endless loop that only the next command
  ends. In cmdseq they are FC's words 32 on: FC takes its own word and 31 fillers, then the
  suspended ED handler resumes and takes the rest ([re-cp.md](../re-cp.md#a-pop-that-meets-a-command)).
- Glyph word j holds halfwords 2j (bits 31:16) and 2j + 1 (bits 15:0). Halfword k goes to DG2 SRAM
  `STAGE_CURSOR_PATCH(id, k >> 6) + (k & 63)` = 0x23E + 560·id + 70·(k >> 6) + 5 + (k & 63) (venice.h:
  routines from 0x200, 8 chunks of 70 words per glyph, data at +5), by MPG-side 0x41
  (`MPG_VCBUS`) stores.
- **Sizes:** 256 words (512 halfwords, a full 64 × 64 2-bit glyph) for id 0; 64 or 128 words for
  the others.
- **The kernel** then loads the cursor chips by calling the chunk routines from VLIST
  ([re-display.md](../re-display.md#sram-display-lists)).

**CONFIRMED** on 27 of 29 loads in wm1, ov3, ep4, click6, xt5 and shad62: the SRAM writes equal this
rule exactly. The other two:
- xt5 id 29: the trace has 60 data words, but the GEs wrote 64.
- shad62 id 30: 68 data words, 96 written.

So ge.u works in whole chunks of 32 words. A partial last chunk is completed with zeros: in both
cases the extra words are 0 (CONFIRMED 2026-11-27: xt5's chunk 1 held 0x142A0000 where the GEs
wrote 0). With that rule all 29 loads in the corpus are exact (gfx/hle.asm `h_fc`), and so is IRIX
6.2's gamma table, which the kernel loads the same way: u.lo EB {0}, p.hi FC {1, 31 fillers, 1024
words}, u.lo EC {0}, word k to SRAM 19508 + 70 (k >> 6) + 5 + (k & 63) (venice.h
`STAGE_GAMMA_PATCH`).

**p.hi FC {1} in general** means "more data for the suspended stream". click6 has two of 21536 and
13198 words continuing a u.hi 5E pixel stream (IRIS GL's lrectwrite). After an ED, it is a cursor
glyph. FC {0} (32 words) is the kernel's flush before a context restore
([re-hle.md](../re-hle.md#the-decoder)).

## Typical streams

```
server start   u.hi C0 {1280,1024,0x10,0x10,0} (screen cleared); (the kernel's p.hi 1E x 40); EA x 42;
               ED/FC/EE (cursor 0); E7/E9 colormaps; E6 {1,0,screen}; E6 {1,1,screen}; C0 {0,...}; C3 {0};
               7C x 6; u.hi C4 {0}; 8B 4x4 tile;
               then 17 x (7C x 6, u.hi C4, 89, FF, 7C {9,0} {8,1}): the root weave doubled to 1280 x 1024
window paint   [C0 {0, bg pixel}] C3 {0}; DE/DD boxes
window map     E6 {1, did} per changed box; [E6 {0x11, cid}] for GL windows; E6 {0xF8} where a popup went
fill           [C0 id] [C3 id] [C1 / C4 st] [C7 {1,1}] DB/DC (one clip rect) or DD/DE (boxes)
spans          [C0] [C3] [C4] [C7 {1,1}] CA/C9
text           [C0] [C3] [C6 box] u.hi C2 E1|E2 [C6 restore]
               [C0] [C3] [C6 box] u.hi C3 [E3] E4... [C6 restore] u.hi C6
lines          [C0] [C3] C7 {5,0}; DD | D2 | C6 {box} D2 C6 {restore} per segment; [CD last]; C7 {5,origin}
circles        [C0] [C3] 53 {d, filled} 54 {x, y} [54 ...] [53 {d', filled} 54 ...] C7 {1,0}
copy           [C0 {0}] [C3 {0}] 7C x 6 u.hi C4 89 FF 7C {9,0} {8,1}   (GEs feed back u.hi 83)
image          [C0 {0}] [C3 {0}] 7C ... u.hi C4 8B + data
read           7C ... u.hi C4 87 FF  (X polls the rdata page)
cursor         ED {id<<3}; p.hi FC {1, 1..31, glyph}; EE {id}
```

## Differences found between X's expectations and the JIT

Where X11's behaviour and the hardware's, as the JIT has it, could part. None of them occurs in
the trace corpus.

1. **alu and planemask** apply as the GEs load them, and ge.u's own merge-flag rule leaves a GC
   unmasked after a C7 {2} of its planemask, where X expects the mask ([alu and
   planemask](#alu-and-planemask)). The HLE keeps the GEs'.
2. **Transparent stipples (fill style 2) and small circles:** X expects the pattern to persist, one
   C4 or one 53 for many draws. Both raster models keep the glyph rows for that
   ([re-raster.md](../re-raster.md#glyphs-xy_point-in-the-glyph-mode)), and venice JIT equals venice
   HLE on both (probes xs1 and xc2).
3. **C1 and C0 don't select their slot.** X's cache-miss paths in venStippledCFillRects and
   venImageGlyphBlt(CW) assume they do. The HLE doesn't select either: that matches the JIT, and
   SGI's ge.u presumably did the same.

## Open questions

- **D2's last pixel:** the JIT draws both ends; real hardware may not. GXxor joints would show the
  difference.
- **E6's opaque-normal bits and underlay enable** (0xC1, 0xD1, 0xE4, 0xF4): their meanings come
  from X's compositor alone, and no trace shows an underlay. The overlay's and underlay's clip IDs
  (0x12, 0x14) are kept, and no draw tests them, though ge.u asks for the overlay's in an obscured
  window's `OVERDRAW` ([re-raster.md](../re-raster.md#overlay-underlay-and-popup-planes)).
- **u.hi 89 with visual 0x201:** whether "every plane" includes the window-ID, clip-ID and popup
  planes.
- **u.hi 87's answer:** the pixel words X copies from the rdata page; see above.
- **C7 {8} (underlay mode)** and **u.hi 7C name 0x64**: meaning unknown.
- **8B words 4-6 and 10.**
- **C2 / C5:** never sent.
- **Opaque E0:** decoded by injection (Misc bit 7, StpBackground), never seen in a trace.
- **The current plane mask and GL:** GL's own writemask code writes ge.u's current plane mask and
  merge flag too (6.2's sub_FFEB2060 and its callers); venice HLE's X state doesn't follow it. Seen
  since the alpha planes (2026-12-06): in gt6's cut 100, X's PutImage of 85 x 67 pixels at (131,
  941), after GLperf's first window, is merged by the HLE under X's RGB mask, whose alpha lane is 0,
  keeping the pixels' alpha, where venice JIT, which runs ge.u's rule, writes them whole (alpha 0);
  the colours are equal, so nothing shows it
  ([re-hle.md](../re-hle.md#known-differences-from-the-jit)).
- **Buffer 1's masks** (C7 {7}, drawmode 0x40): pmask1 >> 20 and 0; what a colour index in buffer 1
  makes of them.

## Sources

In order of authority:
1. **re.so** (`/usr/lib/X11/dyDDX/re.so`, the X server's RealityEngine module), read in an IDA
   listing (see [How this was found](#how-this-was-found)). Every word layout above comes from the
   code that stores it.
2. **The traces' command sequences**: `build/re/hle/cmdseq/{wm1,xt5,ov2,ov3,ov5,ep4,bt2}.txt`, real
   word values.
3. **What the JIT does with them.** The JIT runs the real `cp.u` and `ge.u`, then the raster model
   ([re-raster.md](../re-raster.md)). To see it, commands were injected into wm1 and the frame
   buffer diffed plane by plane: `repipe wm1.mpgtrace - --inject 37 X.txt --tag 0xc3 --whole --rast
   X.rast`, then `rerast X.rast X.png X.bin`. "JIT" in this page means this result. It is what the
   HLE is compared with. It is not the hardware.

The HLE's side: `gfx/hlex.asm` (X's drawing) and `gfx/hle.asm` (the colormaps, display IDs, the
cursor and the gamma table); its checks are [re-hle.md](../re-hle.md)'s.

SGI's names: the microcode report, `build/re/ucode_versions/REPORT.md` (Appendix A for the CP
commands, Appendix B for the GE commands, both INFERRED), and IRIX 6.0 `gl_dev`'s
`usr/include/VENICE/` (`gecmds.h`, `ge_g.h`, `ge_mpg.h`, `ge_gef.h`; copies in
`build/re/ucode_versions/include_VENICE_1101386936/`, not in git).

### How this was found

1. **Extract re.so** (read-only): `MSYS_NO_PATHCONV=1 python tools/efs.py build/re/usr_full_p0.img
   get /lib/X11/dyDDX/re.so build/re/hle/x/re.so`. Then `idat.exe -A -pmipsb
   -obuild/re/hle/x/re.so.idb "-Stools/re/ida/idadis.py build/re/hle/x/re.so.dis"
   build/re/hle/x/re.so` with `PYTHONPATH=tools/re/ida/pyshim`.
   - The listing loads re.so at its own base, so its addresses differ from
     [xserver.md](xserver.md)'s: there `sub_5F8F8838` is C0's sender; here it is `sub_5F8390E8`.
2. **fifoscan.py misses most stores.** It follows the FIFO pointer (screen private + 8) only
   through registers and stack slots it can track.
   - A scan of every `sw $r, OFF($base)` with OFF = tag << 3 found these: C2, C5, C9, CA and E0;
     u.hi 87, 8B and C1; and more senders of C7, 7C, 89, C4 and FF.
3. **Field names** come from re.so's own debug printers (`ven_printCachedGC`). Visual codes come
   from its visual tables (`venSmVisuals`, `venSmVisualPrivs`, and the medium and large ones).
   Struct offsets come from IRIX 5.3's `venice.h` / `gfx.h` (`venice_info`, `STAGE_*`).
4. **JIT behaviour** comes from injection into wm1 at its 37th C3:
   - `repipe --inject 37 X.txt --tag 0xc3 --whole`. The script has one command per line: the tag
     in hex, then its words in hex.
   - Then `rerast X.rast X.png X.bin` and a diff of the planes against a run that injects nothing.
   - Raster words were read with `rerast --pt` (passthroughs) and `RERAST_REGLOG=1` (Triangle Bus
     registers).
   - Injected glyph and other stream commands need a command after them before they draw.
   - The scripts were scratch files and aren't kept.
