# The raster board: an inventory from SGI's test vectors

What SGI's own RE diagnostics say about the raster board (RM4) and the display: the chips, the
register map, the Triangle Bus test streams and the reference results, set against what B2R's
raster model understood when the survey was made (2026-10-31). What the raster model does now is
[re-raster.md](re-raster.md).

## Status

- **SGI's evidence** (the board's structure, the reference results, which registers and
  passthrough addresses the 105 1-RM streams write, and how often) is fixed: it is read from SGI's
  files.
- **The "model" columns are a snapshot of 2026-10-31** (the register count was updated for the
  colour steps on 2026-11-01). The model has read much more since: the shading, depth, alpha,
  texture and shadow-texture planes, the line stipple registers and `XY_X` among the registers, and
  the texture, alpha-test and environment passthroughs ([re-raster.md](re-raster.md)). The survey
  hasn't been rerun, so the columns and the stream table's pixel counts aren't current (unverified
  against today's model).
- **The extracted files and the survey's output are gone:** `build/diagcd`, `build/diagre` and
  `build/gefsurvey` were deleted in the 2026-11-13 disk cleanup. The CD image is
  `imgs/812-0121-007_DIAGNOSTICS_5.3.efs`; [Reproducing](#reproducing) makes them again.

Evidence labels as in the other docs:
- **known**: stated by SGI's files: names, comments, formats that decode exactly;
- **inferred**: consistent with everything seen;
- **guess**.

## What SGI's files say about the board's structure

- **Chips (known, names only).** The diagnostics carry boundary-scan files for `pg1`, `ta1`,
  `td1`, `ib1`, `imp6`/`imp7` and `otd1` (`data/rm4/*.bsr`), which list their pins ([The chips and
  their connections](#the-chips-and-their-connections)). The Triangle Bus streams end with
  expected CRCs named `pgcrc`, `tacrc`, `tdcrc` and `ibcrc`. Expanding PG, TA, TD and IB as pixel
  generator, texture address, texture data and image bus is a **guess** from the names. SGI's
  `ge_pgs.h` (IRIX 6.0 `gl_dev`) uses two of them: the Triangle Bus registers are `PG_*`
  (`PG_XY_POLY` ...), and a passthrough's address and value are `IB_ADDRESS` and `IB_DATA_*`
  whatever the address, which fits PG as the chip the registers reach and IB as the path the
  passthroughs take (inferred; the header doesn't expand the names).
- **80 image engines (known).** The reference checksums (`gold/*.ven1`) list, per RM, spans A–E
  of image engines IE0–IEf: 5 x 16 = 80. Each `ibcrc` line has 16 values, five lines per RM.
  This is consistent with the 80 image engines of Akeley's paper.
- **Register groups named in the streams' comments (known):**

  | name | where |
  |---|---|
  | "fast clear" | not a register group: the title on the first line of the fast-clear streams `white` and `black` (the only four files that have it, 1rm and 2rm), whose first write is passthrough 0x7200 = 0x600. The texture tests write 0x7200 with the values the model reads as texture types ([re-raster.md](re-raster.md) "Texturing on") |
  | "imp ucode" | passthrough 0x8000-0x8058, which includes the table at 0x8040 the model calls the plane table. SGI's `ge_pgs.h` has the name too: `GEF_IMP_UCODE(OFF, V)` sends the value complemented ([re-raster.md](re-raster.md#the-plane-table-as-imp-microcode)) |
  | "ib stuff" | passthrough 0x4180-0x4197 (the fill rectangle, 0x4194, glyph alignment) |
  | "set color ... (regs 8008/8009 - rgba 12 bits each)" | white is 8008 = ffffffff, 8009 = ffff0000; black is 8008 = 0, 8009 = 0fff0000, so alpha is 8009 bits 27:16 and R, G, B fill 8008 and 8009 bits 31:28 |
  | "read 0 1279 0 1023 0 fff" | a whole-screen readback (the `imp0`/`imp1` tests) |
  | "load_vof dg2/vof/640x480_60.u", "pix_co..." | `mstri` switches the video format to 640x480 |

- **Display CRCs.** Each stream's comments also carry per-XMAP and per-JTAG-chain CRCs (`# xmap N`,
  `# jtag N`): the expected display output.

### The chips and their connections

Read 2026-12-26 from the boundary-scan files of the 6.2 diagnostics (`/usr/diags/RE/data`):
`rm4/*.bsr` have each chip's pins (a line's fifth field is the pin's place in the scan chain, which
isn't the order of the lines), `rm4/rm4.netmap` the board's 2,487 nets, and `ge8.chain`,
`ge10.chain`, `rm4/rm4_N.chain` and `dg2/dg2.chain` the chips of each board. All of it is **known**
where nothing else is said.

- **Five columns, A to E**, alike: a PG, a TA, a TD, an IB and four IMP chips of four image engines
  each. SGI's messages call a column a "span". Every PG has the whole Triangle Bus (`TBDATA`, 48
  lines, and `TBADR`, 7), and drops what isn't its own.
- **Between a column's chips**, with the number of lines:

  | from - to | lines | what they carry |
  |---|---|---|
  | PG - IB | `PGOUT`, 54 (53:20 go to TD too) | the fragment's colour, alpha, depth and mask, and passthroughs (inferred) |
  | PG - TA | `PGTA`, 31, and `PGTAREQ`, 3 | texture coordinates and passthroughs (inferred) |
  | TA - texture DRAM - TD | eight groups, A0-A3 and B0-B3: 11 address lines and strobes each, 16 data lines each | eight 16-bit texels at a time |
  | TA - TD | `TATD`, 16 | the filter's weights, and passthroughs (inferred) |
  | TD - IB | `TDIB`, 16, and `TDIBDV` | the filtered texel, valid |
  | TA - IB, and back | `TAIBREQ`, `TAIBKILL`; `IBTARDY` | a texel is coming, or none is needed (inferred) |
  | IB - each image engine, and back | 5; `IMPnRDY` | the fragment, 4 bits at a time, and a control line (inferred) |
  | IB - geometry board | `ROUT`, 12, with `RBUSREQ` and `RBUSRDY` | the readback bus: 60 lines from the five columns |
  | each image engine - DG2 | `VIDOUT`, 1 | the pixels for the screen |

- **PG goes on only when both TA and IB can take more**: its `TAPGRDY` input is an AND gate of the
  two chips' ready lines (`ide`'s message "test failed on AND gate").
- **`IDENT`**, 6 lines to PG and IB, says which column of which board the chip is: bits 2:0 the
  column, 0-4, and bits 5:3 the board: 110 for the only one, 10b for board b of two, 0bb for board
  bb of four (`ide`'s `rm_test_ident`: 0x30-0x34; 0x20-0x24 and 0x28-0x2c; 0x00-0x04, 0x08-0x0c,
  0x10-0x14 and 0x18-0x1c).

**Which image engine holds a pixel** (**known**: `ide`'s `map_addr_to_xy` with its table at
0x10052E90, and the program `imp`, which works it out for the person at the console, have the same
rule, and it makes SGI's 3,360 reference sums, one an engine, from SGI's reference frames for 1, 2
and 4 RMs: [re-tests.md](re-tests.md#sgis-gold-frames)). With n RMs, the pixel in column x and row y
from the bottom left has

- the RM (x div 10) mod n, the column (x mod 10) div 2, and the engine 2p + x mod 2, where p comes
  from this table by the row y mod 8 and the group g = (x div 10n) mod 8:

  | y mod 8 | g = 0 | 1 | 2 | 3 | 4 | 5 | 6 | 7 |
  |---|---|---|---|---|---|---|---|---|
  | 0 | 2 | 3 | 0 | 1 | 6 | 7 | 4 | 5 |
  | 1 | 3 | 2 | 6 | 7 | 0 | 1 | 5 | 4 |
  | 2 | 6 | 7 | 3 | 2 | 5 | 4 | 0 | 1 |
  | 3 | 7 | 6 | 5 | 4 | 3 | 2 | 1 | 0 |
  | 4 | 5 | 4 | 7 | 6 | 1 | 0 | 3 | 2 |
  | 5 | 4 | 5 | 1 | 0 | 7 | 6 | 2 | 3 |
  | 6 | 1 | 0 | 4 | 5 | 2 | 3 | 7 | 6 |
  | 7 | 0 | 1 | 2 | 3 | 4 | 5 | 6 | 7 |

- in that engine the address (y mod 8) << 11 | t, 2t or 4t (small, medium, large pixels), counted in
  small pixels of 16 words, where t is the tile: (y div 8) x `tiles_per_line` + (x div 10n) div 8
  ([re-raster.md](re-raster.md#tiles-pixel-sizes-and-the-rm-count)).

The pixel goes to the DG2's XMAP number 0, 2, 4, 6, 8, 1, 3, 5, 7, 9 for x mod 10 = 0 to 9 (`ide`'s
`rm_vbus_connect`, table at 0x10052B68). The models keep whole pixels by x and y and need none of
this; [venfb.py](../tools/re/venfb.py)'s `engine` has it.

The same with figures is in the manual: [Chapter 9](manual/09-fragments.md),
[Chapter 10](manual/10-image.md) and, for the scan chains, [Chapter
18](manual/18-diagnostics.md#scan-chains).

## Reference results

| what | where | format | what it shows |
|---|---|---|---|
| Images rendered by the hardware | `gold/CRC_{1,2,4}/*.img` (10 tests x 1/2/4 RMs) | SGI RGB, 1281 x 1025 ([sgiimg.py](../tools/re/sgiimg.py)) | Screenshots of the diagnostics' GL test tool, with a panel listing every GL state the test set (RGB/CI mode, buffers, Z, shading, blending, fog, texture, multisample...). Tests: `afun_tex_cyl`, `ci_mess_xor`, `fat_tex_stip_line`, `fog_combo_mess`, `loop_fat_pnts`, `pat_grid`, `round_pnts`, `tex_combo_2_afun`, `tex_loop_blnd_2`, `xor_mess`. Each is its test's own drawing under the previous test's panel (alphabetical order: newtoy draws the panel after reading back); newtoy's CRC is the RMs' own. Compared with venice HLE's frames in 2026-12-01's live run nt1 and venice JIT's in nt2 and nt3 ([re-raster.md](re-raster.md#antialiasing)). |
| Frame buffers after GL tests | `gold/fb{fly,ge,ppep,ras,shad,spin}.ven{1,2,4}` | Run-length encoded 32-bit pixels, decoded exactly ([venfb.py](../tools/re/venfb.py)) | Full-screen renderings: `ras` a lit, Gouraud-shaded, Z-buffered model; `fly` textured terrain. 1280 x 1024. |
| Image-engine checksums | `gold/{fly,ge,ppep,ras,shad,spin}.ven{1,2,4}` | Text: per RM, span A-E, IE0-IEf, one 32-bit value each | A sum of each engine's pixels in the middle eighth of the same frames, made by a program from a read-back (`spansum`: [re-tests.md](re-tests.md#sgis-gold-frames) "SGI's pass or fail", 2026-12-26). |
| Internal CRCs per Triangle Bus test | the end of each `.gef` | `pgcrc`, `tacrc`, `tdcrc`, `ibcrc` per RM and chip | Bus-level signatures; matching them needs bit-exact internals and the CRC polynomial. SGI's rmtbus(1): each chip has a signature register on each of its major datapaths, except the IMPs of revision 6. |

What the frame-buffer tests draw is in `RE/scripts`:
- `ras` is `fbspin` with `CRcmd`, "two intersecting martini glasses" (the second at `f 69.9`
  against `f 70`). The odd-coloured wedges across the RealityEngine's `ras` image are the second
  glass showing through where the two intersect.
- The same tests have gold frame buffers, in the same format, for other boards:
  - Express: `EXPRESS/gold/fb*.xs`, `.xs24`, `.e24`;
  - Light: `LIGHT/gold/fb*.i`, 1024 x 768;
  - an older board: `gold/afb*`, `nafb*`.
- The Express `fbras` shows the same intersection wedges under different lighting colours.
- VGX and SkyWriter have their own suites of gold frame buffers: antialiasing, clip, fog,
  specular, texture, Z-buffer, zoom, plus SkyWriter's blend, accumulation, mipmap, overlay and
  logic-op tests.

The tests behind the images and frame buffers aren't in the Triangle Bus archive. They are GL
programs: the diagnostics' `newtoy` (whose panel the images show) and the `vs2ide_gl` tests. How
near the emulator comes to them: [re-tests.md](re-tests.md#sgis-gold-frames) and
[re-hle.md](re-hle.md#against-sgis-reference-images).

## The Triangle Bus registers

75 registers are written across the 105 1-RM streams. The model read 18 of them on 2026-10-31 (24
with the colour steps, 2026-11-01). The names are the diagnostics' (PGGEFRegs,
[regs.py](../tools/re/regs.py)); SGI's `ge_pgs.h` spells the same names `PG_XY_POLY`, `PG_E1SLOPE`,
`PG_LOADDATA` and so on, without numbers (its `pgsregs.h` isn't in the collection). The pixel
generator's attribute registers are a value with X, Y and "Leap" steps for each of R, G, B, A, Z, W,
S, T, U. The edges E1-E4 have slopes and leap steps. There are line and polygon stipple, coverage
control, mask selects and per-edge sample thresholds. What the model didn't read then was exactly
what it didn't draw: shading, Z, alpha, texture coordinates, stipple, antialiasing.

| reg | diagnostics name | streams | words | model (2026-10-31) |
|---|---|---|---|---|
| 00 | XY_Poly | 81 | 18272 | reads |
| 01 | XY_Line | 48 | 5469 | reads |
| 02 | XY_Point | 3 | 9631 | reads |
| 03 | XY_Image | 4 | 20 | reads |
| 04 | XY_X | 3 | 17 | **not read** |
| 05 | S_TexLoad | 51 | 749 | reads |
| 09 | Thresh1 | 97 | 33395 | **not read** |
| 0A | Thresh2 | 101 | 34164 | **not read** |
| 0C | E1/DYDLeap | 97 | 33376 | reads |
| 0D | E1Slope | 97 | 33397 | reads |
| 0E | DE1DLeap | 97 | 33395 | **not read** |
| 0F | E2 | 101 | 34144 | reads |
| 10 | E2Slope | 101 | 34164 | reads |
| 11 | DE2DLeap | 97 | 34144 | **not read** |
| 12 | E3 | 97 | 34123 | reads |
| 13 | E3Slope | 97 | 34144 | reads |
| 14 | DE3DLeap | 97 | 34144 | **not read** |
| 15 | DRDX | 97 | 36072 | reads (Gouraud, 2026-11-01) |
| 16 | DRDY | 97 | 33402 | reads (Gouraud, 2026-11-01) |
| 17 | DRDLeap | 100 | 33409 | reads |
| 18 | DGDX | 97 | 33402 | reads (Gouraud, 2026-11-01) |
| 19 | DGDY | 97 | 33402 | reads (Gouraud, 2026-11-01) |
| 1A | DGDLeap | 100 | 33409 | reads |
| 1B | DBDX | 97 | 33402 | reads (Gouraud, 2026-11-01) |
| 1C | DBDY | 97 | 33402 | reads (Gouraud, 2026-11-01) |
| 1D | DBDLeap | 100 | 33409 | reads |
| 1E | DADX | 97 | 33402 | **not read** |
| 1F | DADY | 97 | 33402 | **not read** |
| 20 | DADLeap | 97 | 33402 | **not read** |
| 21 | Z | 97 | 33382 | reads (depth, 2026-11-01) |
| 22 | DZDX | 97 | 33402 | reads (depth, 2026-11-01) |
| 23 | DZDY | 97 | 33402 | reads (depth, 2026-11-01) |
| 24 | DZDLeap | 95 | 33400 | **not read** |
| 25 | W | 98 | 8952 | **not read** |
| 26 | DWDX | 98 | 8952 | **not read** |
| 27 | DWDY | 98 | 8952 | **not read** |
| 28 | DWDLeap | 98 | 8952 | **not read** |
| 29 | S | 98 | 9701 | **not read** |
| 2A | DSDX | 98 | 9701 | **not read** |
| 2B | DSDY | 98 | 9701 | **not read** |
| 2C | DSDLeap | 98 | 9701 | **not read** |
| 2D | T | 98 | 8952 | **not read** |
| 2E | DTDX | 98 | 8952 | **not read** |
| 2F | DTDY | 98 | 8952 | **not read** |
| 30 | DTDLeap | 98 | 8952 | **not read** |
| 31 | U | 98 | 3155 | **not read** |
| 32 | DUDX | 98 | 3155 | **not read** |
| 33 | DUDY | 98 | 3155 | **not read** |
| 34 | DUDLeap | 98 | 3155 | **not read** |
| 40 | E4 | 99 | 15316 | reads |
| 41 | XSTART | 100 | 100 | **not read** |
| 42 | LineStp1 | 102 | 261 | **not read** |
| 43 | LineStp2 | 102 | 219 | **not read** |
| 44 | StpBackground | 102 | 150 | **not read** |
| 45 | Scissor1 | 102 | 15960 | reads |
| 46 | COVGCtl | 102 | 2585 | **not read** |
| 47 | MaskSel1 | 102 | 2541 | **not read** |
| 48 | Finish | 54 | 753 | **not read** |
| 49 | LoadData | 57 | 271546 | reads |
| 4A | Misc | 102 | 1812 | **not read** |
| 4C | LineStpCtl | 102 | 499 | **not read** |
| 4D | Scissor2 | 102 | 15960 | reads |
| 4E | MaskSel2 | 102 | 2541 | **not read** |
| 4F | Stipple1 | 102 | 321 | **not read** |
| 50 | Stipple2 | 102 | 204 | **not read** |
| 51 | StippleInit | 12 | 221 | **not read** |
| 52 | MaskSel3 | 102 | 2541 | **not read** |
| 53 | MaskSel4 | 102 | 2541 | **not read** |
| 54 | E1SmpThrh | 7 | 445 | **not read** |
| 55 | E1SmpThrl | 7 | 445 | **not read** |
| 56 | E2SmpThrh | 7 | 445 | **not read** |
| 57 | E2SmpThrl | 7 | 445 | **not read** |
| 58 | E3SmpThrh | 7 | 445 | **not read** |
| 59 | E3SmpThrl | 7 | 445 | **not read** |
| 7A | ? | 96 | 544 | **not read** |

## The passthrough address space

Passthrough writes (Triangle Bus register 0x7F) carry a 16-bit board address. 760 addresses are
written across the streams; the model read 109 on 2026-10-31. The common prologue (`init0`) writes
them in blocks:

| block | addresses | range | words | model reads (2026-10-31) |
|---|---|---|---|---|
| 0x00xx | 1 | 0x0000-0x0000 | 60 | 0 |
| 0x10xx | 24 | 0x1001-0x101E | 322684 | 0 |
| 0x20xx | 131 | 0x2001-0x20FF | 5377 | 0 |
| 0x21xx | 256 | 0x2100-0x21FF | 2816 | 0 |
| 0x30xx | 2 | 0x300B-0x3010 | 3529 | 1 |
| 0x40xx | 128 | 0x4000-0x407F | 512 | 0 |
| 0x41xx | 130 | 0x4100-0x41FF | 105857 | 39 |
| 0x72xx | 1 | 0x7200-0x7200 | 3306 | 0 |
| 0x80xx | 87 | 0x8000-0x807F | 69037 | 69 |

Attribution:
- **Named by the streams' comments (known):** 0x80xx "imp ucode", 0x418x/0x419x "ib stuff". (0x72xx
  isn't named: "fast clear" is the title of the streams `white` and `black`, above their first
  write.)
- **Guessed from the CRC names and what the model already knows:**
  - 0x10xx/0x30xx are texture addressing (TA): 0x3010 is where the model already sees the texture
    download base.
  - 0x20xx/0x21xx are texture data (TD), including a 256-entry table at 0x2100-0x21FF.
  - 0x40xx/0x41xx are the image bus (IB): it carries glyph rows at 0x4140-0x415F and the fill
    rectangle (though `ge_pgs.h` calls every passthrough's address `IB_ADDRESS`, whatever its
    block: [above](#what-sgis-files-say-about-the-boards-structure)).

## The streams

Each 1-RM stream through the model:
- 43 draw nothing at all;
- 62 draw something.

On 2026-10-31 none crashed (`mstri` used to, before `fill()` read unwritten registers as 0), and the
model and `gfxview` agreed on every stream tried. "Pixels drawn" counts the frame-buffer entries the
model wrote; it says nothing about whether they're right.

On 2026-12-09 every stream of the three RM counts went through both models at its own count
(`rerast` and `gfxview --rms`, gfxview under the validation layer:
[re-raster.md](re-raster.md#tiles-pixel-sizes-and-the-rm-count)). They agree on all the one-RM and
two-RM streams. Of the 95
four-RM ones they differ on `shift` and `ta120`, in the colour and alpha of 8 and 2,580 pixels.
Those two draw textured with no texture downloaded, so their texels were left by an earlier test
(inferred) and neither model can be judged: `rerast` draws them untextured, `gfxview` reads zeros.

SGI's CRCs tell which of a stream's windows reach the image engines, though the CRCs themselves
can't be computed yet (inferred 2026-12-09). Register 7A = 1 opens a window and 7A = 0 closes it; a
window with nothing to draw in it leaves the same `ibcrc` value for all 80 engines. Of the 206
windows in the one-RM streams 54 do: the 52 that hold no primitive, image or fill, and the two of
`init0` and `init1`, which hold one Load Data word and no XY_Image. The other 152 leave 9 to 32
different values.

| stream | words | pixels drawn (model, 2026-10-31) | registers written | not read by the model (2026-10-31) |
|---|---|---|---|---|
| a2m_scrdoor | 857 | 0 | 265 | 254 |
| abutedges | 17929 | 11 | 271 | 253 |
| addcom | 3394 | 0 | 269 | 255 |
| addroffs | 1670 | 0 | 269 | 255 |
| addroffs_nta | 1670 | 0 | 269 | 255 |
| big_sciss | 1101 | 0 | 264 | 253 |
| black | 79 | 1024 | 69 | 34 |
| clamp | 1286 | 0 | 264 | 253 |
| color_adjust | 99080 | 0 | 264 | 253 |
| color_adjust2 | 99080 | 0 | 264 | 253 |
| crawl_line | 93634 | 22030 | 264 | 247 |
| crawl_pnt | 47234 | 29652 | 264 | 247 |
| gl_stip | 765 | 2084 | 265 | 248 |
| gl_stip_rpt | 1440 | 7997 | 265 | 248 |
| gl_stip_rpt2 | 1023 | 3589 | 265 | 248 |
| image | 880 | 119 | 243 | 238 |
| img_x_prm_rm1 | 1154 | 220 | 248 | 240 |
| img_x_prm_rm2 | 467 | 47 | 247 | 239 |
| img_x_prm_rm4 | 513 | 89 | 247 | 239 |
| imp0 | 12273 | 1310720 | 269 | 153 |
| imp1 | 23454 | 1310720 | 269 | 153 |
| imp_test0 | 12273 | 1310720 | 269 | 153 |
| imp_test1 | 23454 | 1310720 | 269 | 153 |
| init0 | 758 | 1 | 754 | 715 |
| init1 | 758 | 1 | 754 | 716 |
| linesmooth | 14190 | 44014 | 275 | 190 |
| long_lines | 1165 | 2921 | 264 | 247 |
| mstri | 7127 | 307200 | 267 | 183 |
| pat_afun_fog | 889 | 0 | 424 | 381 |
| pencoder | 18640 | 0 | 269 | 255 |
| pnt_sciss | 256988 | 59596 | 264 | 247 |
| rand_cvg | 8203 | 32489 | 272 | 253 |
| right_tri | 620 | 0 | 264 | 253 |
| s | 1289 | 0 | 264 | 253 |
| s_lod | 12510 | 0 | 264 | 253 |
| scissor | 498 | 0 | 264 | 247 |
| shift | 1450 | 0 | 269 | 255 |
| small | 3078 | 0 | 269 | 255 |
| spoke | 128018 | 11217 | 264 | 247 |
| stip_mix | 2077 | 3574 | 265 | 248 |
| t | 1286 | 0 | 264 | 253 |
| t_lod | 12510 | 0 | 264 | 253 |
| ta100 | 1462 | 0 | 268 | 254 |
| ta120 | 1462 | 0 | 268 | 254 |
| ta200 | 124102 | 0 | 333 | 319 |
| ta300 | 576 | 0 | 264 | 253 |
| ta400 | 95851 | 0 | 333 | 319 |
| ta500 | 54716 | 0 | 333 | 319 |
| ta600 | 88879 | 28 | 334 | 313 |
| ta670 | 19623 | 14 | 334 | 313 |
| ta700 | 33828 | 0 | 301 | 287 |
| ta800 | 17459 | 0 | 301 | 287 |
| ta805 | 8599 | 0 | 301 | 287 |
| taclamp | 5282 | 364 | 266 | 248 |
| tatsize | 3505 | 364 | 266 | 248 |
| td0001to0048 | 23589 | 26 | 590 | 569 |
| td0049to0136 | 42254 | 22 | 558 | 537 |
| td0137to0140 | 4105 | 0 | 333 | 319 |
| td0141to0148 | 16285 | 64 | 302 | 281 |
| td0149to0152 | 5071 | 6 | 302 | 281 |
| td0153to0200 | 19127 | 22 | 334 | 313 |
| td0213to0224 | 7554 | 10 | 302 | 281 |
| td0225to0240 | 31077 | 8 | 302 | 281 |
| td0241to0264 | 6746 | 14 | 334 | 313 |
| td0265to0269 | 15908 | 64 | 302 | 281 |
| td0270 | 696 | 0 | 264 | 253 |
| td0271to0326 | 24169 | 30 | 590 | 569 |
| td0327to0331 | 13284 | 0 | 333 | 319 |
| td0332to0334 | 6638 | 10 | 334 | 313 |
| td0335to0340 | 9327 | 0 | 333 | 319 |
| td0344to0375 | 10046 | 22 | 334 | 313 |
| td0502to0503 | 869 | 0 | 366 | 364 |
| td0504to0505 | 5342 | 64 | 526 | 505 |
| td1001to1048 | 24718 | 26 | 590 | 569 |
| td1049to1136 | 43383 | 22 | 558 | 537 |
| td1137to1140 | 5234 | 0 | 333 | 319 |
| td1141to1148 | 17414 | 64 | 302 | 281 |
| td1149to1152 | 6200 | 2 | 302 | 281 |
| td1153to1200 | 20254 | 22 | 334 | 313 |
| td1213to1224 | 8683 | 10 | 302 | 281 |
| td1225to1240 | 32206 | 8 | 302 | 281 |
| td1241to1264 | 7875 | 14 | 334 | 313 |
| td1265to1269 | 17037 | 64 | 302 | 281 |
| td1271to1326 | 25298 | 30 | 590 | 569 |
| td1344to1375 | 11175 | 22 | 334 | 313 |
| tdxtra | 13159 | 30 | 590 | 569 |
| tex_2d3d | 3608 | 0 | 269 | 255 |
| tiny_line | 13648 | 343 | 270 | 253 |
| tiny_tri | 12709 | 0 | 270 | 259 |
| tofinish1 | 411 | 0 | 264 | 253 |
| tofinish2 | 440 | 0 | 264 | 253 |
| tofinish3 | 3 | 0 | 2 | 2 |
| tri_s_stip_rm1 | 1044 | 562 | 271 | 250 |
| tri_s_stip_rm2 | 1045 | 964 | 271 | 250 |
| tri_s_stip_rm4 | 1253 | 1025 | 271 | 250 |
| tri_sciss | 665 | 40 | 265 | 247 |
| u | 1286 | 0 | 264 | 253 |
| u_lod | 12510 | 0 | 264 | 253 |
| very_skinny_H | 4780 | 0 | 269 | 255 |
| very_skinny_V | 6079 | 0 | 269 | 255 |
| w | 8908 | 0 | 264 | 253 |
| white | 79 | 1024 | 69 | 34 |
| x_stip_off_len | 2167 | 6656 | 265 | 248 |
| x_stip_xy | 807 | 1200 | 265 | 248 |
| x_stip_xy2 | 1079 | 4669 | 265 | 248 |

## Since the survey

Where the survey's findings now stand in the model ([re-raster.md](re-raster.md)):
- the fast clear (`white`, `black`): an op-4 block clear whose 16 blocks wrap round the screen from
  x = 1279 (GUESS), its colour 0x8008 / 0x8009 as RGBA 12 bits each;
- the plane table: IMP microcode with a regular format
  ([re-raster.md](re-raster.md#the-plane-table-as-imp-microcode), `tools/re/impdis.py`);
- the stipple registers: LineStp1, LineStpCtl and StippleInit decoded
  ([re-raster.md](re-raster.md#line-stipple)); LineStp2, StpBackground and Stipple1 / 2 aren't;
- `imp0` / `imp1`: the "imp ucode" programs they run between draws aren't followed;
- the reference images and frame buffers: not compared yet (they need the GL programs that made
  them, run in the emulator).

## Reproducing

```bash
python tools/re/idbx.py build/diagcd diag build/diagre "usr/diags/RE/"
```

```bash
python tools/re/gefsurvey.py build/diagre/usr/diags/RE/data/rm4/tbus_archive/1rm build/gefsurvey
```

(The first needs `/dist/diag.idb` and `/dist/diag.sw` copied out of the CD image,
`imgs/812-0121-007_DIAGNOSTICS_5.3.efs`, into `build/diagcd` with `tools/efs.py IMAGE get PATH
OUTFILE`.) `build/gefsurvey/` then holds a PNG per stream, `survey.txt` and `registers.txt`. The
second needs `build/rerast.exe`.

## Sources

- The IRIX 5.3 Diagnostics CD (812-0121-007), `/usr/diags/RE`, extracted with
  [tools/re/idbx.py](../tools/re/idbx.py).
- The diagnostics' register names in [tools/re/regs.py](../tools/re/regs.py).
- SGI's `ge_pgs.h` (IRIX 6.0 `gl_dev`, `usr/include/VENICE/`; a copy in
  `build/re/ucode_versions/include_VENICE_1101386936/`, not in git): the `PG_` spellings,
  `IB_ADDRESS` / `IB_DATA_*`, `GEF_IMP_UCODE`.
- The survey tool [tools/re/gefsurvey.py](../tools/re/gefsurvey.py), which runs every 1-RM
  Triangle Bus test stream through `raster.c`. It records which registers each stream writes
  and which of them the model ever reads.
- [re-raster.md](re-raster.md) (the model now).
