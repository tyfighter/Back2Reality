// raster.c -- the RealityEngine raster and display reference model: draws a raster stream (.rast)
// to a PNG and a dump of every plane.
//
//   rerast x.rast out.png [fb.bin] [--survey] [--polys] [--pt] [--frames PREFIX N] [--snaps] [--tex FILE]
//          [--cut PNG FB]... [--rms 1|2|4] [--vof FORMAT.u]
//
// The stream (repipe --rast, or gef2rast.py from SGI's Triangle Bus tests): 8-byte records,
// little-endian, u32 address and u32 value - a GE output store (address 0x2000000 + ..., bits
// 31:28 the GE: each has its own GEF output register; a doubleword store is two records, low word
// first), a CPU write to a DG2 register (address 0x0F000000 | VC register), or a Triangle Bus word
// written directly (0x0E000000 | register with bits 31:0, then a record with bits 47:32; getest -r's
// 0x0D000000 | register << 16 | bits 47:32 has it in one).  The PNG is what gfxview.exe draws for
// the same file (imgcmp.py checks they are equal; its deflate stream is stored, not compressed);
// the dump is gfx/vk.asm vk_dump_fb's format (fbcmp.py).  out.png "-" writes none.
//
// getest -c's cuts (0x09000000 | N, the trace's record): the N-th --cut's PNG and dump are written
// there, the frame at that cut ("-" for either: not written); gfxview -F / -W do the same
// (tools/re/ntgold.py --model draws its ten tests in one run, 2026-12-02).
//
// --survey prints what gefsurvey.py needs: the pixels drawn, and the registers and passthrough
// addresses the model read ("read reg 0d", "read pt 4190": a register written but never read is
// one the model doesn't understand), and how often each was written ("wrote reg RR count", "wrote
// pt AAAA count nvalues v...").  --polys prints each XY_Poly's decode: the triangle, its
// scan senses and colour planes ("poly <word> tri x y x y x y sg c planes s dx dy s dx dy s dx
// dy"; "poly <word> none" when no arrangement fits), and each XY_Line's start and end x and start y
// ("line <word> x x0 x1 y y0": the pixel columns unx and the row sy give), for the injection checks
// (inject.py, the concave outlines' of 2026-12-04).  --pt
// prints every passthrough write in order ("pt <address> <value>"), and before each, when
// triangles were drawn since the last, their count ("polys <n>"), and getest -c's cuts where they
// fall ("cut <n>", since 2026-12-07): impdis.py reads it.
// --frames PREFIX N writes the screen as shown (as out.png) at every Nth swap, PREFIX_NNNNN.png:
// a swap is an IMP write that flips a display ID's BUFFER bit, so the file is the frame just
// finished; an animation frame by frame, whatever the speed it ran at live.  --snaps prints, at
// every read (0x4194 = 0xC), "snap x0 y0 x1 y1 sum": the rectangle ordered and the sum of the
// four 12-bit fields a host read gets for each of its pixels on the screen (snap_fields), as
// gfxview -S prints from the emulator's host-read path (the check that a host read gets the
// model's pixels); 0 for a depth or stencil read, whose pixels go to the GEs as values (util.c
// rdkind), not to a host read as references.  --tex FILE writes texture memory as the stream
// left it, both banks of 2^19 u32s (gfxview -X writes the emulator's, from the GPU where a copy
// put it there).
//
// The GE output stores, through the GEF output conversion (gefconv.c), become 48-bit Triangle
// Bus words; this decodes the words (each rule inferred from the streams, the software and
// SGI's tests; nothing is confirmed on hardware):
//   rectangle fill, through passthrough (reg 0x7F: register address in word bits 47:32, the
//   value in 31:0) register writes:
//     0x4190/0x4192 = x0/x1, 0x4191/0x4193 = y0/y1 (inclusive), x in fragment-generator
//     interleaved form x' = (x/10)<<4 | ((x/2)%5)<<1 | (x&1); writing 0x4194 fills.
//     Colour = a packed pixel, laid out by the GE for the frame buffer's mode (0x8000):
//       the PROM's (0x8000 bit 24 clear; fitted to its setup's colours): B[11:8]=0x8008[15:12],
//       B[7:4]=0x800A[31:28], G[11:4]=0x800A[19:12], R[11:8]=0x800C[27:24], R[7:4]=0x800C[19:16];
//       GL's RGB window (bit 24 set, 0x1CC407C; MEASURED: ge.u's clear, command 0x1DC with
//       RGBA floats in slots 24-27, rerun in the model one bit at a time): R[7:0]=0x800A[19:12],
//       R[11:8]=0x800A[27:24], G[3:0]=0x800A[31:28], G[11:4]=0x8009[27:20], B[7:0]=0x8008[7:0],
//       B[11:8]=0x8008[15:12], A[3:0]=0x8008[19:16], A[11:4]=0x8008[31:24] (0x800C keeps the
//       restore value 0xFFF00000).  buttonfly's clear is (0.1, 0.1, 0.1, 1): .backcolor in
//       /usr/demos/.menu.
//       SGI's fast-clear streams 'white' / 'black' (0x8000 = 0xC0000, bits 23:21 clear, and not
//       the popup planes): "regs 8008/8009 - rgba 12 bits each" (their comment; white is
//       FFFFFFFF / FFFF0000, black 0 / 0FFF0000, so A = 0x8009[27:16]); R, G, B in that order
//       from 0x8008 bit 31 down is a GUESS (both colours are grey).  Only these two use it.
//     The value written to 0x4194 (GUESS, from the X server's start and GL's window clears):
//     0 = the rectangle; 4 = a clear of rows y0..y1 from x0 (0x4190 bits 12:0; its upper bits
//     carry 0x8000's bits 23:12) - x1 is never written for it.  The GE uses it for spans whose
//     ends are 80-pixel aligned (the rectangle otherwise) and describes the span in a table at
//     0x8040 on: 16-bit entries (each word high half first) up to the first with bit 15 clear.
//     FITTED (ge.u's clears rerun in the model with other rectangles: the X server's command
//     0x3B4 = x0, y0, x1, y1 in slots 0-3, value / flags in 30 / 31): the table depends on the
//     x extent only; entry bits 11:7, inverted, count 80-pixel blocks from x0, so the span ends
//     at x0 + 80 (largest + 1) - 1 (clipped to the scissor too).  Inverted bits 6:0 look like
//     an address within the pixel and bits 15:12 a kind: the colour clears (GL's, kind 0xC at
//     0x38 / 0x41 / 0x4A; the X server's first full-screen clear, 0xC at all 16 multiples of 8)
//     versus the X server's 0x3B4 clears (kinds 0xD / 0xA / 0x8 at 0 / 1), whose 5-bit value
//     goes to 0x8009 bits 27:23 (flags 0x11: 26:22, 0x8008 0xFC for 0xF8) - a GL window's
//     values 7 / 12 / 1 / 0 / 9 look like window IDs and overlays, not colours.  So a clear
//     with no kind-0xC entry draws nothing (GUESS); 0xC = a readback of the rectangle (the GE feeds the CP
//     through MPG-side 0x11/0x12 right after; the X server reads growing strips at the top),
//     nothing drawn: the rectangle is kept as it is now for the references the copy's
//     image writes then carry (see image; repipe streams the read back into the CP).
//   glyph: bitmap rows at passthrough 0x4140+i (bottom row first, 32 px, MSB = left: GUESS,
//     the textport's 8-px glyphs leave bits 23:0 clear and X's text packs two 12-px glyphs a
//     word), alignment 0x4182 = (-x)&31; XY_Point (0x02) word = bottom y (47:34) |
//     x1 (25:13) | x0 (12:0), x in the interleaved form (the GE stores y, then x0/10 and x1/10,
//     the last with SEND: that draws).  The rows are a 32 x 32 pattern anchored to the screen:
//     pixel (x, y) shows row (y + 0x4183) & 31, bit 31 - ((x + 0x4182) & 31), 0x4183 = (-y)&31
//     of the glyph's bottom; drawn as the edge-function primitive draws (below: the edges' spans
//     from ys and x0, as many rows as they cover, the scissor) with the pattern as a mask (FITTED: the PROM and X set the
//     edges to each glyph's box, and 0x4183 names the row E1 starts at, ys or the row above for a
//     comma or a parenthesis; 4Dwm's frames are two-pass 32 x 32 stipples of any alignment with
//     edges a row or two high, which cover its title text otherwise, and its menu text is glyphs
//     a few pixels apart each showing a slice); colour = regs 0x17/0x1A/0x1D, 12-bit integer part of
//     the conversion-0x14 field (47:25, 10 fraction bits), and the rest of a triangle's fragment
//     stage, as an edge-function primitive's (glyph).  Only in the glyph mode: 0x418E neither 0
//     nor 3 (glyph_mode).
//   image: XY_Image (0x03) word = y | x1 | x0 as XY_Point, then one Load Data (0x49) word per
//     pixel from x0 up to x1, x1 not included (INFERRED 2026-12-15, below: words from x1 on are
//     dropped): R/G/B/A = 12-bit fields 11:0 / 23:12 / 35:24 / 47:36 (the PROM's
//     "RealityEngine" logo comes out right with this order).  Each pixel fills n rows from the
//     span's y, n = register 0x0F bits 33:19 as the XY_Image finds them, signed (downwards when
//     negative; 0 or never written: 1): the vertical pixel zoom (DECODED 2026-11-02 by injecting
//     IRIS GL's rectzoom, u.hi 84, before snoop's own zoomed lrectwrite: zoom 1, 2, 3, 4, 6, 8,
//     16, 31, 32, 100 give n = the zoom and each row's y steps by it; 1.5 alternates 2, 1; -2 gives
//     -2 and y steps down; the GE does the horizontal zoom itself, repeating each pixel's Load
//     Data).  Every XY_Image of the corpus has n = 1.  ge.u's image writes and copies
//     (one row per XY_Image, from GE k for row k mod n) store y + 4096 and x + 5120, one wrap
//     of each (CONFIRMED in ge.u: it adds them to the window's origin, sub_FFE8E5F0): x comes
//     out as it is, signed (unx), and y drops the 4096 here, from 2048 up: a row below the
//     screen, sent as 4095, 4094 ..., is negative (INFERRED: 4096 is row 0, so a zoomed span's
//     rows go from 4095 on to it).  In the colour-index mode (below) a pixel's field 0 is its
//     index (cp.c's unpacker puts an 8-bit pixel in all four fields).  Field 3 = 0xFFE makes
//     the word a reference to a pixel read
//     back (cp.c: fields 1/2 = its y, x, field 0 all ones; no pixel word has 0xE in a field's
//     low bits): the pixel as it was when the read (0x4194 = 0xC) ran - copies read the whole
//     source first - and one off the screen draws nothing (GUESS, as raster.comp).  Its x is
//     taken from field 2: the X server's popup-plane copies (bounce's menu, 2026-11-03) come
//     through a GE stage that clears field 0 (which was x until 2026-12-04).
//     With passthrough 0x8005's top two word fields (bits 29:24, 23:18) not both 0 at the
//     XY_Image the pixels are stencil indexes (glDrawPixels(GL_STENCIL_INDEX), 2026-12-04 from
//     IRIX 6.2's GEs in gt3's drawstencil: 0x8005 = GL's layout | 0x0D28D000, the fields 5:0 ..
//     29:24 = 13, 13, 13, 10, 13; 2026-12-05 in gt6's GLperf pix 49-51, whose depth is at word 7:
//     0x071C71C7, all five 7, bit 15 clear (the rule was bit 15 till then); INFERRED from the two
//     layouts: GL's layouts, the reads' (w << 12, 0xD34D the depth and stencil reads) and X's
//     leave bits 29:18 clear), no colour buffer in 0x8000, the colour mask 0x800E = 0x000FF000,
//     0x800F = 0, the program 3603 0011 0000 0180 0F0C 0D11 0000 8FA1, and the indexes in field
//     0.  Field 0's bits 7:0 go into
//     the stencil where 0x800E bits 19:12 are set (INFERRED: B's bits 11:4 in the mask, the
//     stencil's eight; they are glStencilMask's mask, CONFIRMED by injection, probe ds1: mask 5
//     -> 0x800E = 0x00005000), through the scissor and the clip ID (GL: only the ownership and
//     scissor tests and the stencil's write mask apply); nothing else is written.  A copy's references (field 3 = 0xFFE) stay colour:
//     glCopyPixels(GL_STENCIL) isn't modelled.
//   edge-function primitive (XY_Point 0x02 / XY_Line 0x01 with passthrough 0x418E = 0 or 3; the
//     textport's glyphs set 0x418E = 2): start row ys and the x span x0..x1 from the word as
//     above; edges E1/E2/E3 (0x0C/0x0F/0x12) and E4 (0x40) in bits 33:0 (signed), their x/y
//     slopes in 0x0D/0x10/0x13 (dE/dx in 24:0, dE/dy in 47:25, the same scale), E4 an offset of
//     E3.  A pixel (x, y) is drawn when, with dx = (x - x0) * fx and dy = (y - ys) * fy (fx = -1
//     when x1 < x0, fy = -1 when E3's slope is negative: lines scan in any direction) and dx
//     within |x1 - x0|, exactly one of E1
//     and E2 is >= 0 and exactly one of E3 and E3 + E4 is (two bands between parallel edges).
//     Fitted to the X server's rectangles (ge.u sub_FFEF9100: E1 = ys + 0.5 - bottom, E2 = ys +
//     0.5 - top, E3 = x0 + 0.5 - right, E4 = the width), spans (sub_FFF000C8) and lines
//     (sub_FFEFE000, which orients its bands either way).  Colour as for glyphs.  Clipped to
//     the scissor: 0x45 = ymin << 11 | ymax, 0x4D = xmax << 12 | xmin (interleaved x), both
//     inclusive (the X server sets them to the window it draws in; full screen by default).
//     Line stipple (XY_Line only; INFERRED from what ge.u sends for IRIS GL's setlinestyle /
//     lsrepeat, u.hi 78 / 79, nothing seen on hardware): on while LineStpCtl (0x4C) has bit 1
//     (0x7FE with a pattern, 0x7FC for the solid 0xFFFF and from the X server); LineStp1 (0x42)
//     15:0 = the pattern; LineStpCtl 10:3 = -repeat; before each segment StippleInit (0x51) =
//     the polyline's state at its first pixel: index [11:8] = (n / repeat) & 15 and count [7:0]
//     = n % repeat - repeat, n the pixels of the earlier segments (each its major-axis length;
//     fitted: 16 segments over repeats 1, 2, 3, 7).  (x0, ys) is always the segment's first
//     vertex (a wide line's band's corner), and pixel (x, y) is i steps along the major axis from
//     it, dx on an x-major line and dy on a y-major one (E3 along x or y), and takes bit
//     (index + (count + repeat + i) / repeat) & 15, the low bit first (GUESS: GL's order).  The
//     count along the major axis is CONFIRMED by SGI's image of newtoy's fat_tex_stip_line (width
//     20: every dash's ends cut straight across, a row of a y-major line one bit; 2026-12-05);
//     until then i was max(dx, dy), which cut a wide line's dashes on the diagonal from the band's
//     corner and gave a near-45-degree line's first pixel N + 1 against ge.u's StippleInit.
//     Stipple1 / Stipple2 (0x4F / 0x50) aren't used, StpBackground (0x44) only by an opaque XY_X.
//     The glyph rows as a stipple (XY_Line in the glyph mode; INFERRED 2026-11-06 from one case): a
//     pixel is drawn only where the rows have their bit, the glyphs' rule (row (y + 0x4183) & 31,
//     bit 31 - ((x + 0x4182) & 31), the rows as last loaded: a stipple leaves them, as ge.u's
//     patterned old-style polygons need: docs/re-raster.md "Polygon pattern").  X's fill of
//     a rectangle with a stipple: the disabled entries of a menu (4Dwm's Restore, toolchest's
//     Empty Dumpster) are 2-pass, 32 rows of 55555555 / AAAAAAAA and value 2, then the rows
//     swapped and value 1, 326 XY_Lines, each after its own 32 rows: grey text, drawn row by row
//     of the font.
//   colour index (GUESS): while passthrough 0x4184 has bit 10 set (the X server: 0x40E; the
//     textport: 0xE) or 0x8000 has bit 14 without bit 24 (fitted to three cases: everything
//     the X server draws has 0xE0407C / 0xEC407C, the textport 0xE00000 / 0xEC0000, GL's
//     double-buffered RGB window 0x1C0407C / 0x1CC407C; ge.u's image writes clear 0x4184 bit 10;
//     not X's RGB windows, by their colour mask: ci_mode),
//     whatever is drawn writes its "red" (the 12-bit value's low 8 bits) as an 8-bit colour
//     index; the DG2's XMAP turns it into a colour at scan-out, through the map of the display ID in the
//     pixel's window-ID planes (a colour-index GL window has its own: gr_osview's background is entry 46 of
//     DID 13's map, grey, and black in the X server's DID 1's): DID table entry n (VC 0xAA00 + n)
//     = colormap offset << 4 | length, colormap address/data at 0xAA38/0xAA3A (auto-incrementing;
//     30 bits: 10-bit R/G/B in 29:20/19:10/9:0; venice.h V_DG_XMAP_*).  Written by the CPU
//     (trace VC writes) and by the GE (MPG-side registers 0x41 / 0x42: (value, VC address)
//     pairs; 0xB080 is HLIST, where 0x4000xxxx selects VC register xxxx).  Indexed pixels are
//     resolved when the image is written, with the colormap as it is then.
//     The DG2 decides at scan-out: the IMP's CIMODE bit (0x01) of the pixel's display ID (venice.h
//     V_DG_IE_DID_CIMODE) says its red field is an index.  So a pixel is an index if that bit is set
//     or ci_mode said so when it was drawn.  mandel needs the bit (2026-11-06): its writepixels rows
//     have 0x4184 = 0xE, 0x8000 = 0x2C0407C (clip ID 2), so ci_mode says RGB, but its DID 12 has IMP
//     0x05; its write mask, R only (0x800E = 0, 0x800F = 0x0FFF0000), leaves the index in red.
//   the DG2's display lists and cursor (as gfx/raster.asm gfx_vc, whose header has the detail):
//     SRAM at VC 0-0x7FFF holds tagged lists (data, 0x4000xxxx address, 0x8000xxxx call,
//     0xC0000000 return, 0xE0000000 wait); HLIST (0xB080) runs words as they come, a VLIST
//     (0xB0A0) call runs at once.  The cursor chips (0xAC00-0xAC03: pointer, RAM, registers) and
//     the DAC's cursor colours (0xB800-0xB802, addresses 0x101-0x103, 0x00BBGGRR) make a 64x64
//     2-bit cursor, drawn on the image at the chips' (x - 330, y) (measured, see present.comp),
//     with no gamma.  The DAC's primary RAM (0xB803, 1024 entries) is the gamma table.
//   triangle: XY_Poly (0x00) word = start row y0 (47:34) | x0 (12:0, interleaved).  INFERRED from
//     ge.u's setup (sub_FFE74EE0) by feeding the model triangles of known geometry and reading
//     its vertex table (GEF RAM 0x3880 + 0x80 k): every one of 105 decodes exactly in y and
//     shape.  The slopes 0x0D / 0x10 / 0x13 (as above) are 1024 x the edge vectors, dx =
//     dE/dy / 1024, dy = fy dE/dx / 1024 (fy = +-1, not sent), with e1 = e2 + e3: the triangle
//     is P, Q = P + e2 (arrangement A) or P + e3 (B), R = P + e1.  0x0C, 0x0F and 0x12 are the
//     edge functions E1, E2, E3 of e1 (through P), e2 (through Y1 = P (A) / R (B)) and e3
//     (through Q) at (xc, yc) = (x0 + 0.5, y0 + 0.5) (E2 and E3 decode the position; E1 is the
//     third, as the X server's primitives use the registers):
//     sg dE/dy (yc - V.y) + c dE/dx (xc - V.x), sg = +1 (A) / -1 (B), c = +1 when
//     the span grows right ((A, fy < 0) or (B, fy > 0): x0 even), -1 otherwise (x0 odd).  Two
//     linear equations for the triangle's position; exactly one arrangement puts the start
//     vertex S (R when fy > 0, else P) within a row of yc and within x0 - 0.5 .. x0 + 1.5 (ge.u
//     sets x0 to S - 0.5 cut to 2 pixels, plus 1 or 0 by the parity).  FITTED on 83 triangles
//     (efit, 2026-10-30): all exact in x and y once the i860 model's adder read its register
//     operands at the result precision (i860.c dualop; before, the x terms were lost and x
//     was only known to the 2-pixel window, which cracked shared edges), and with the
//     multiplier's depth keyed on the source precision (before, every edge value landed one
//     register along: E2 in 0x0C, E3 in 0x0F, E1 lost).  DExDLeap =
//     (10 a2, 0, 10 a3); Thresh1/2 depend on the slopes only (antialiasing, not modelled).
//     That decode (poly_triangle) now serves --polys and the injection checks only: the fill
//     takes the edge functions themselves (tri_setup, FITTED 2026-11-02 against it: pixel
//     centres with sg E1 > 0, sg E2 < 0, sg E3 < 0).  Colour (Gouraud; INFERRED by feeding ge.u
//     smooth-shaded triangles through the CP, shademodel u.lo 94 = 1, with a c4f per vertex:
//     16 random triangles exact): each of R, G, B is a plane like the texture's - DRDLeap (0x17,
//     0x1A, 0x1D) bits 47:25 the colour at the start pixel's centre (x0 + 0.5, y0 + 0.5), 10
//     fraction bits, modulo 8192 (the start pixel can lie outside the triangle: -2540 comes as
//     5651.6, 8892 as 700.3), and bits 24:0 10 x the x step; DRDX (0x15, 0x18, 0x1B) and DRDY
//     (0x16, 0x19, 0x1C), 48-bit signed, 4096 x dC/dx in the x direction c and 4096 x dC/dy in
//     the row direction sg.  A pixel gets start 4 + DX nx + DY ny, nx = c (x - x0), ny = sg (y -
//     y0) its steps from the start pixel, wrapped to 25 bits and read signed (the same modular
//     arithmetic: inside the triangle the true value is 0 .. 4095), >> 12, clamped to 0 .. 4095
//     (GUESS: truncated); flat triangles have zero steps (their colour as the glyphs').
//   textures (buttonfly's label; FITTED by feeding ge.u textured triangles, see the README):
//     a download: register 0x05 starts it, in the texture memory bank passthrough 0x3010 names
//     (0x600000: bank 0, the even mipmap levels, 0x700000 bank 1, the odd), at the 0x05 word's
//     bits 31:12 in units of 2 words from the bank's start (INFERRED 2026-11-27, below); each
//     Load Data word after it
//     (until the next XY_Image) is the next 32 bits, in libGL's memory order: 64-column strips j,
//     each of all row pairs i; word c of a strip's 64-word chunk is row 2 i + (c & 1), its high
//     half column 64 j + (c & ~1) and its low half the column right of it (big-endian texels);
//     a texel is 16 bits, intensity | alpha << 8.  (Found on buttonfly's font atlas: reading a
//     word as one column of a row pair striped every stroke.)  Texture memory is two banks of
//     2^19 words: 0x3010 is 0x600000 | bank << 20 | offset, in units of 2 words, and a bank holds
//     every other mipmap level end to end (256, 64, 16, 4, 1: 34,954 words; a 1 x 1 level is
//     stored as 2 x 2).
//     The 0x05 word's bits 31:12 are the place itself, not added to 0x3010's (INFERRED 2026-11-27
//     from the GE streams, getest -r): at every download seen, 0x3010's offset is the same as the
//     0x05's, or the first chunk's for a texture copy, and the bind names it.  The downloads in
//     td_sf (a session by hand, buttonfly's labels among them) have 0x3010 = 0x600000 | bank <<
//     20 | X and 0x05 = X << 12 (17 of them, X = 0x88c .. 0x16df4: u.hi 5E's word 1, as the venice
//     HLE found), and their binds have 0x3010 = bank << 20 | X (0x10088c) or 0x1011.. = X
//     (0x2224).  shad's third copy (shadow62) has 0x3010 = 0x610000 for all its 4096 chunks, and
//     their 0x05s run 0x10000000 .. 0x1FFF0000, chunk k at (0x10000 + 16 k) << 12; it is bound at
//     0x010000.  Adding the two, as this did before (with bits 31:16 in 32-word units, INFERRED
//     2026-11-15 from shad's first two copies, at offset 0), put such a download at twice its
//     offset, where nothing reads it: td_sf's labels drew scrambled, and the third copy's texels
//     counted from 0x3010's place fell past the texture (tex_copy: zero).  The bank is 0x3010's
//     bit 20: bank 1's 0x05s carry no bank bit.  Bits 47:32 and 11:0 were 0 in all 16,405 0x05
//     words seen (td_sf, shadow62, shad62, click6).  The corpus's libGL downloads are all at offset
//     0 (0x05 = 0), so they fit either rule.
//     The last chunk of a download comes twice, the first time early.  ge.u's loop (sub_FFE7B980)
//     reads each 32-word packet ahead with pipelined loads, so a chunk goes out only when that GE's
//     next packet arrives.  The GE holding the last, partial chunk takes it as that next packet and
//     writes its full chunk, the partial one and register 0x48 at once, while the seven GEs after it
//     still wait for theirs; the close (u.hi 5E's 0x21C) lets those go, and dispatches the partial
//     chunk's writer once more, which sends it at its right place.  INFERRED: on the hardware the
//     GEs' writes are kept in turn by the acknowledge each sends after a chunk (not modelled: a GE's
//     words go out as it runs), so only the last copy of it, after everything, would be odd there.
//     Here a 0x48 in a download takes back what it followed: count % 32 words, 32 if none.  Found by
//     comparing the mipmap levels with the level above: every level from the partial chunk on was
//     shifted by its length; a texture with no chain had its last 224 words 32 words out.
//     A download whose chunks each have their own 0x05 (u.hi 5F's: 0x29, 0x05, 16 words, 0x48) can
//     have its last chunk come after the close's passthroughs, 0x3010 among them put back to the
//     bound texture's place (2026-12-04, probe t3d: a 32 x 8 x 2 3D texture's chunk 0xF8 after
//     0x7200 = 0x600, 0x100C = 0x249, 0x3010 = 0x100000): the GE that held it sends it at its close
//     or its next command, and the merge keeps the CP's order of sends (gfx/gework.asm), so another
//     GE's close went first.  On the hardware the GEs' output goes in turn (INFERRED, docs/re-gef.md
//     "OUTCTL and the output bus"), and the chunk would come before them.  So a 0x05 met while
//     0x3010 names no download (no 0x600000 bits) goes where the last download's 0x3010 put its
//     chunks (R.dl3010); before, its words were dropped and the texture kept what was there.  No
//     recorded stream has such a 0x05 (gt3; GLQuake's first 240 MB, 997 of them): only the order
//     of an injected download's GEs made one.
//     The texture drawn is the one bound (INFERRED 2026-11-05 from buttonfly with two textures, the
//     filter 2026-11-06 from libGLcore's __venTexParameter and the u.lo 6D bind's words): 0x3010
//     again, bit 20 the bank of level 0 and the rest its offset; 0x1005's bits 3:0 log2 W, bits 7:4
//     log2 H (0x8088: 256 x 256; 0x7077: 128 x 128; perfly's 0x7067: 128 x 64, 0x9096: 64 x 512,
//     INFERRED 2026-11-28 from its downloads' sizes, u.hi 5E words 4 and 5) and bits 15:12 the last
//     mipmap level (0: a texture with no chain; a W x H's chain runs to 1 x 1, max(log2 W, log2 H));
//     0x1011.. the other levels' offsets, their banks alternating from level 0's.  With 0x1005 clear, the
//     download at 0x600000, N the smallest power of two for which 2 N^2 words would be more than it
//     holds (tex_chain).  A triangle is textured by tex_on's test (GUESS: the real switch is still
//     unknown).
//     0x300B is the filter (tex_filter): bits 1:0 the minification, 0 nearest, 1 bilinear, 2
//     trilinear (libGLcore sends both GL_*_MIPMAP_LINEAR as 2, and GL_NEAREST_MIPMAP_NEAREST as 0);
//     bits 6:2 the magnification, bit 2 linear, bit 3 sharpen and bit 4 detail (with bit 2 its ADD,
//     bits 6:5 the colour or the alpha left plain, bits 11:9 the detail's level + 4: tex_xmag).
//     The level is per pixel (the paper: "the worst-case of the four pixel-to-texel X and Y ratios",
//     INFERRED that it's the plain maximum): rho = max |du/dx|, |du/dy|, |dv/dx|, |dv/dy| in level-0
//     texels, lambda its log2 in 8.8, integer part the top bit and the fraction the next 8 bits
//     (GUESS: linear between powers of two, so raster.comp gets the same number).  lambda <= 0
//     magnifies.  Bilinear is 2 x 2 texels around (u, v) - half a texel, wrapping, 8-bit fractions,
//     each component widened to 12 bits and each step rounded (tex_x12, tex_mix); trilinear mixes
//     two levels by lambda's fraction.  Clamping: tex_setup (0x1008, 0x1009; a 3D
//     texture's r, 0x100A).  3D textures: tex_level3.
//     0x29-0x2C (S), 0x2D-0x30 (T),
//     0x25-0x28 (W) are planes, 48-bit words with 12 fraction bits: start value at the start
//     pixel's centre, step in its x direction (c, as the edges), step per row (sg), and 10 x the
//     x step; S = (s - base) N 2^19, W = 2^17 q (base = floor(min s) - 1: whole units wrap), so a
//     texel coordinate is S / W / 4 whatever N is: the GE has already scaled s by N (INFERRED
//     2026-11-06 from the two sizes seen, 128 and 256.  S / W across a 128 x 128 button face spans
//     512, and Skyfly's 128 x 128 clouds jump by whole 512s as base changes.  Taking it as / 1024 x N
//     wrapped them at twice the period, and the sky popped by half a texture).  Each plane is
//     evaluated at the pixel when W has steps (a
//     button turning in perspective; constant W, one divide at the start and stepped).  Drawn: the
//     texel filtered as above (16.16 fixed point), its intensity modulating the triangle's colour and
//     its alpha blending over the frame buffer in 12-bit linear space (GUESS: buttonfly's state).
//   depth (Z; INFERRED 2026-11-01 from newtoy, the diagnostics' Z-buffered GL test, by injecting
//     triangles of known depth from its trace's state: 1000 random ones exact; libgl.so's
//     zfunction / zwritemask / czclear give the FIFO commands, and injecting each value shows what
//     the GE writes): a triangle's 0x21 (Z) is the depth at the start pixel's centre and 0x22 /
//     0x23 (DZDX / DZDY) its steps in the x direction c and the row direction sg, all 48-bit
//     signed with 12 fraction bits (the colour planes' layout); 0x24 (DZDLeap) isn't used.  A
//     pixel's depth is (Z + DZDX nx + DZDY ny) >> 12 (nx, ny as for the colours; GUESS: truncated,
//     and clamped to 32 bits), a signed 32-bit value: GL's window depth runs from -2^31 at the near
//     plane to 0x7F800000 at the far one (FITTED on newtoy's triangles), and zclear writes
//     0x7FFFFFFF (signed: GUESS, but it makes the clear value the farthest).
//     Passthrough 0x8000 bit 13 turns the test on (zbuffer: ge.u's mode update, FIFO u.hi 3E word
//     2; ep, which doesn't use it, has it clear); 0x8004 bits 5:3 are the compare (zfunction's
//     ZF_NEVER .. ZF_ALWAYS, FIFO u.lo 95: 0 never, 1 <, 2 ==, 3 <=, 4 >, 5 !=, 6 >=, 7 always, the
//     new depth against the stored one) and bit 2 the depth write (zwritemask, u.lo 83).  A pixel
//     that fails is not drawn; one that passes is, and its depth stored when bit 2 is set.  With
//     the test off nothing is stored, bit 2 or not (zbuffer(FALSE) makes the GE clear only bit 13,
//     0x8004 keeps bit 2): INFERRED 2026-11-03 from ideas, with Ty.  It draws its table with the
//     test off, then the paper on it, coplanar, with the test on; ge.u snaps vertices to 1/16
//     pixel and its depth planes go through the snapped vertices, so two coplanar surfaces' depths
//     differ by up to the gradient x 1/32 pixel, and a stored table depth z-fought the paper
//     (wedges of it missing; re-ge.md "Speed").  The cost is bounce (the sgidemos archive's 1989
//     binary): it clears the depth to 0 with lsetdepth(0, 0x7fffff) and ZF_LEQUAL on GL4DRE,
//     draws its walls with the test off, then the logo and balls with it on, which pass only
//     against the walls' depth; they are open again (re/demos.md).  Only
//     triangles test (GUESS: GL's lines and points haven't been looked at).  A triangle with no
//     colour buffer enabled (draw_buf, below: backbuffer(FALSE)) writes only what its tests do.
//     The depth is the pixel's words d and d + 1 in the fill programs' terms, d = passthrough
//     0x8005 bits 5:0: the GE's copy of GL's pixel layout (gconfig's FIFO u.hi 4F word: bits 17:12
//     the first word a read or a raw write takes, 4 (bit 14 set), bits 5:0 the first depth word,
//     after the colour buffers and the accumulation buffer's words, 11:6 the end of the depth /
//     stencil words, 23:18 the end of the colour buffers; IRIX 5.3's libgl.so sub_F149AE4, read
//     2026-12-07: docs/re-raster.md "Which words").  The corpus's GL programs ask for d = 10 (two
//     buffers, 32-bit Z: 0x434A); others 13, past an accumulation buffer (0x434D), 7, single-buffered
//     (0x41C7), and with large pixels 16 (0x4410: imp_size).  (The GE wrote 0x8005 = 0 in ideas
//     from frame 29, and its Z clear then wrote words 0 and 1, until the CP's hand-off packets were
//     fixed (cp.c, the
//     shadow of [01]): those went out as command 0 and the GE ran its packet buffer as code,
//     overwriting its own state.  The register is kept as GL's own layout says.)  GL's Z clear writes the two words from sources
//     4 and 5 (0x800C / 0x800D), and czclear (FIFO u.lo 85 = 4, colour, depth) with known depths
//     gives the packing: depth bits 31:24 = 0x800C[31:24], 23:16 = 0x800C[19:12], 15:8 =
//     0x800C[7:0], 7:0 = 0x800D[27:20] (GUESS: that word d holds bits 31:8 and word d + 1 bits
//     7:0; the clears write both).  A fill that writes the depth words and no colour word (4-9)
//     or word 0 draws no colour; one that writes nothing else (the depth clear) isn't the
//     every-word clear a write of word 0 otherwise is (the PROM's and X's, which write 2-15 too).
//   stencil (DECODED 2026-11-01 by injecting IRIS GL's and OpenGL's stencil calls; the test
//     itself is GUESSED from GL's definition: no program in the corpus has stencil planes):
//     passthrough 0x8000 bit 12 turns it on; 0x8003 = mask << 24 | ref << 16 | zpass << 9 | zfail
//     << 6 | fail << 3 | func (IRIS GL's stencil word as sent; OpenGL's GL_NEVER..GL_ALWAYS and
//     GL_KEEP.. map to the same 0-7: func as zfunction's, ops 0 keep, 1 zero, 2 replace, 3 incr,
//     4 decr, 5 invert; with the depth test off the GE puts zpass in the zfail field); 0x8004 bits
//     13:6 the stencil write mask (swritemask / glStencilMask).  A triangle's pixel: (ref & mask)
//     func (stencil & mask) else the fail op and no draw; then the depth test, else the zfail op
//     and no draw; else the zpass op and the draw.  incr / decr clamp to 0..255, values 6 / 7
//     keep, and the write mask picks the bits changed (GUESSES, GL's rules).  The stencil is
//     pixel word d + 2 (backtrace's glClear(GL_STENCIL_BUFFER_BIT), injected: the third word of
//     GL's 32-bit-Z depth / stencil block): a fill writes it with masked ops (2, 0, 5: the source's
//     bits 31:24 the mask, 19:12 the value; GUESS that op 3, a plain write, does the same).
// Raster y = 0 is the bottom row.  The display stage puts each 12-bit colour through the gamma
// table the stream loaded into the RGB DAC (c8: its top 10 bits pick the entry, each channel its
// byte); until it loads one, the table IRIX loads (gamma 1.7).
// The pixel record (as gfx/shaders/raster.comp; docs/re-raster.md): two colour buffers, the
// pixel's words 4-6 and 7-9 in the IMP microcode's terms (l12 / al / ci, buffer 1 at BUF1),
// the window ID (word 0), the popup planes, the clip ID (clip_fail) and the depth (words 10-11; the
// dump's third 1280 columns, bits 15:0 in R and 31:16 in G, the stencil in B, the clip ID in A).  The display shows a pixel's buffer 1 when the
// BUFFER bit (0x08) of the IMP's display-ID entry for its window ID is set (venice.h; the VDRC
// IE writes at VC 0xB300 / 0xB303): buttonfly's swaps flip just that bit.  Which buffer a GL
// window's draws write and its reads read: passthroughs 0x807F and 0x8040 (word, below).
//
// Here a register never written reads the default the text gives (0 unless stated); a pixel's
// colour index is -1 for "none".
#include "repipe.h"
#include <limits.h>
#include <math.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>

static int W = 1280, H = 1024;               // the configuration (the emulator's g_recfg: gfx/gfx.inc
                                             // recfg): the frame buffer's size (a larger video
                                             // format's: --vof, gfx/vof.asm recfg_fb), the x
#define GRP 10                               // interleave's group (unx: every RM count's), a fill's
static int RMS = 1;                          // block (80 pixels an RM: --rms, recfg_rms), and the
#define BLK (80 * RMS)                       // scissor's reset, y 0 .. H - 1 and x 0 .. W - 1,
#define SC45 (H - 1)                         // interleaved (x' 0x7F9 for 1279)
#define SC4D (((W - 1) / GRP << 4 | (W - 1) % GRP / 2 << 1 | (W - 1) % 2) << 12)
#define NPIX (W * H)
enum { W_MAX = 2560, H_MAX = 2048, NPIX_MAX = W_MAX * H_MAX };   // (gfx/layout.py FB_XW, FB_XH)
static int VW = 1280, VH = 1024, VFX = 330, VFY;   // the display's format (--vof; 1280x1024_60's
                                             // without it): its active area, the frame buffer's
                                             // lowest rows and leftmost columns, and the cursor
                                             // chips' offsets (png)
#define TEXM_BANK5 (1 << 21)                 // a texture memory bank's 32-bit words: TEXM_BANK, 2^19 an RM4's
static int TEXM_BANK = 1 << 19;              // (venice.h: 1024 * 1024 16-bit), TEXM_BANK5 an RM5's (--rmtype
                                             // 5: 16 MB, gfxinit's 0x400000 words; gfx/gfx.inc)
#define GLYPH_DY 33                          // a glyph's box starts within this many rows of ys

// a read pixel: a = the frame buffer's a word as gfx/shaders/raster.comp keeps it (bit 0 colour
// index; from buffer 0 only, bits 5:4 the popup planes and 12:8 the window ID), for snap_fields;
// z its depth (for a texture copy: tex_copy); pw its plane words 0-3 (pw_get), for ReadDisplay's
// (snap_fields); pop the plane a plane draw's copy takes (plane_val)
// al its alpha (the pixel's A field, 12 bits: snap_fields' fourth, a copy's source alpha); c2 both
// buffers' R, G and B (12 bits), whatever the read's buffer, for ReadDisplay's colour words
typedef struct { int16_t ci; uint16_t l12[3]; uint8_t pop; uint16_t a; int32_t z; uint16_t pw[4]; uint16_t al;
                 uint16_t c2[2][3]; } Snap;

static struct {
    uint16_t l12[2 * NPIX_MAX][3];           // the two colour buffers' R, G and B (buffer 1 at NPIX)
    uint16_t al[2 * NPIX_MAX];               // each buffer's alpha planes (12 bits: put; 2026-12-06)
    int16_t ci[2 * NPIX_MAX];                // colour index, -1: none
    uint8_t pop[NPIX_MAX];                   // the popup planes
    uint8_t wid[NPIX_MAX];                   // the window-ID planes
    uint8_t cid[NPIX_MAX];                   // the clip IDs (word 1 bits 7:2: clip_fail)
    uint8_t odid[NPIX_MAX], nop[NPIX_MAX];   // the overlay display ID, X's opaque-normal bits (pw_get)
    uint16_t w2[NPIX_MAX], w3[NPIX_MAX];     // pixel words 2 (the underlay) and 3 (the overlay's banks)
    int fpw; uint16_t fpm[4], fpv[4];        // the fill's plane-word writes: bit w word w, (word &
                                             // ~fpm) | (fpv & fpm) (fill, plane_fill)
    int fponly;                              // ... and it writes nothing else
    int pw, pwm;                             // the draw's planes (plane_kind): 0 the colour buffers,
                                             // 1 popup, 2 overlay bank 0, 3 bank 1, 4 underlay; mask
    uint32_t xodid[8], udid;                 // the XMAPs' overlay display IDs (0x20-0x27), underlay's (0x29)
    int wbuf, dbuf;                          // the buffer written, 0, 1, 2 both or 3 none, with 4 the other
                                             // one's pixel in its operations (op_buf); the registers' own
    int rbuf;                                // the buffer reads take (banks)
    uint32_t imp[64], vdrc, ie_a, ie_d0;     // the IMP's registers (DID entries 0-31)
    uint32_t pt[65536]; uint8_t ptset[65536];
    uint64_t reg[128]; uint8_t regset[128];
    uint32_t col[3];                         // 0x17 / 0x1A / 0x1D fields 47:25
    uint32_t rows[32]; uint32_t rowset;     // (rowset: the rows ever loaded; rowfresh: those loaded
    uint32_t rowfresh;                       // since the last glyph, for poly's glyph mode)
    int ix, ix1, iy, irows, ileft;           // (irows: the image span's rows, from reg 0x0F)
    int64_t icy0, icy1, icx0, icx1;          // (the scissor at its XY_Image)
    uint32_t cmap[32768], cmap_a, did[32], pdid;
    uint32_t sram[0x8000], hl_addr; int vl_busy;
    uint32_t cur_ptr, cur_regs[16]; uint8_t cur_ram[2][512];
    uint32_t dac_addr, cur_col[4], dac[1024];   // (dac: the RGB DAC's primary RAM, the gamma table)
    int popw;
    Snap *snap; int64_t sx0, sx1, sy0, sy1; // the last read rectangle
    int ssrc;                                // its first pixel word, or -1 (snap_fields)
    int rdraw;                               // 0x8005 written since 0x8004 / 0x4183: ReadDisplay's (snap_fields)
    uint32_t w8005; int pbn; uint64_t pbat;  // 0x8005 as written; the pixel buffer drawn into (0: none), and
                                             // those drawn into so far, a bit each (pb_layout)
    uint32_t *tex; size_t ntex, tpos, tload; int tex600;     // texture memory; words of the download at
    uint32_t texgen;                                  // 0x600000; the next word; that one's filling;
                                                      // counts changes to memory
    size_t tbase;                                     // the download's start (0x3010 at its 0x05)
    uint32_t dl3010;                                  // the last 0x3010 a download began under
    int tcopy, szread; int64_t tx0;                   // a read just ran (a texture copy may follow), of
                                                      // the depth; the copy's first column (tex_copy)
    uint32_t tcpk, tcpo, tcpe;                        // the next copy's RW_TC_KIND (0: none), RW_TC_ORG
                                                      // and RW_TC_END as GE 0 told them (word: the read
                                                      // takes them)
    uint32_t tkind, torg, tend; int tmode, trbuf;     // this copy's, its TCM_* and its colour buffer
    int lmode;                               // 0 none, 1 image, 2 texture download, 3 XY_X spans
    int istn; uint32_t istm;                 // the image: stencil indexes (0x8005 bits 29:18), their mask
    int64_t xx_y, xx_x, xx_x1;               // XY_X: its row, the next group's first pixel, x1
    uint64_t xx_w;                           // ... and its word's x0 field (xyx_group)
    int sg, c;                               // the triangle's arrangement sign and x direction
    uint8_t touched[2 * NPIX_MAX], popset[NPIX_MAX];   // (--survey: the pixels ever written, popup
                                             // planes set)
    uint8_t reg_read[128], pt_read[65536];
    // (--survey: how often each passthrough and register was written, and up to 8 of its values)
    uint32_t pt_n[65536], reg_n[128]; uint8_t pt_nv[65536];
    uint32_t pt_v[65536][8];
    int polys;                               // --polys
    int ptlog; long npoly;                   // --pt; the triangles since the last passthrough
    int snaplog;                             // --snaps
    int32_t z[NPIX_MAX];                     // the depth (pixel words d, d + 1; 0x8005)
    int fz; uint32_t fz10, fz11; int fnocol; // the fill: bit 0 / 1 words d / d + 1 written (their
                                             // source registers), no colour words
    uint8_t st[NPIX_MAX];                    // the stencil (pixel word d + 2)
    int fs, fsonly; uint32_t fsrc;           // the fill writes it (from fsrc), and nothing else
    int32_t acc[NPIX_MAX][3];                // the accumulation buffer, R G B (acc_op); a 24-bit
                                             // buffer's low 12 bits (acc24)
    uint16_t acchi[NPIX_MAX][3];             // a 24-bit buffer's high 12 bits (acc24)
    int facc;                                // the fill writes it (from the fill colour)
    int facc24; uint32_t fu24[3];            // the fill is an accumulation buffer's clear (acc24_clear): R G B
    int cm_on; int64_t cm[4];                // the triangle being drawn: its colour mask, R G B A (put)
    int fmw; int64_t fmc[4], fmm[4];         // the fill's colour words under a mask (fill): R G B A
                                             // and their masks
    int lop;                                 // the primitive being drawn: its logic op (logic_op), -1 none
    int msn, ms8; uint32_t msfull;           // 0x8005's multisample layout (ms_layout): its samples
                                             // (0: none), RGB 8/8/8, the mask of every sample
    const char *fprefix; int frames; long nswap, nframe;   // --frames PREFIX N
} R;
// A multisample layout's samples (ms_layout, ms_fill, ms_px; allocated at the first use): sample s
// of pixel p at s NPIX + p, its colour (R, G, B, A, 12 bits), depth (32 bits) and stencil; a
// tag a pixel, set where its samples are all the colour its draw bank's displayable buffer holds
// (Akeley's 4.3: ms_px); and SGI's tags of the samples themselves (glTagSampleBufferSGIX), sample
// s's in stag's bit s, none set while the pixel's own tag is
static struct { uint16_t (*c)[4], *stag; int32_t *z; uint8_t *st, *tag; } MS;
static void ms_alloc(void)
{
    if (MS.c) return;
    MS.c = calloc((size_t)16 * NPIX, sizeof *MS.c); MS.z = calloc((size_t)16 * NPIX, sizeof *MS.z);
    MS.st = calloc((size_t)16 * NPIX, 1); MS.tag = malloc(NPIX); MS.stag = calloc(NPIX, sizeof *MS.stag);
    if (!MS.c || !MS.z || !MS.st || !MS.tag || !MS.stag) halt("rerast: no memory for the samples");
    memset(MS.tag, 1, NPIX);                 // (GUESS: the samples as the buffer until written)
}
// A pixel's own tag taken from it: its samples get buffer b's colour
static void ms_untag(int p, int b)
{
    if (!MS.tag[p]) return;
    int q = p + b * NPIX;
    for (int s = 0; s < R.msn; s++) {
        uint16_t *c = MS.c[(size_t)s * NPIX + (size_t)p];
        c[0] = R.l12[q][0]; c[1] = R.l12[q][1]; c[2] = R.l12[q][2]; c[3] = R.al[q];
    }
    MS.tag[p] = 0;
}
// ... and given to it, by what writes a displayable buffer itself: its samples follow the buffer
static void ms_retag(int p)
{
    if (R.msn) { ms_alloc(); MS.tag[p] = 1; MS.stag[p] = 0; }
}
static void frame_png(void);

// a 12-bit value through the gamma table, channel k (0 R, 1 G, 2 B): the RGB DAC's primary RAM as
// the stream loaded it, entry v >> 2 (the colour's top 10 bits, as gfx/shaders/present.comp), the
// channel's byte of its 0x00BBGGRR
static uint8_t c8(int64_t v, int k)
{
    v = v <= 0 ? 0 : v >= 4095 ? 4095 : v;
    return (uint8_t)(R.dac[v >> 2] >> (8 * k));
}
static int64_t sxb(uint64_t v, int bits) { v &= (1ull << bits) - 1; return (v >> (bits - 1)) & 1 ? (int64_t)v - (int64_t)(1ull << bits) : (int64_t)v; }
// a word's x field, 13 bits interleaved and signed (see the header): its pixel, -2560 .. 2559 (the
// scissor's 12-bit ones are the half from 0 up)
static int64_t unx(uint64_t xp)
{
    int64_t v = sxb(xp, 13);
    return (v >> 4) * GRP + ((v >> 1) & 7) * 2 + (v & 1);
}
// an image span's two columns, x0 in bits 12:0 and x1 in 25:13.  13 bits hold 5,120 columns, so a
// span that comes out 2,560 or more wide has its negative end past column 2559, not left of the
// screen (GUESS: gt5 draws a 2560 x 2560 image at x 72, which ends at 2632, -2488 signed, and
// copies it leftwards from 2631)
static void image_x(uint64_t w, int64_t *x0, int64_t *x1)
{
    *x0 = unx(w); *x1 = unx(w >> 13);
    if (*x0 - *x1 >= 256 * GRP) *x1 += 512 * GRP;
    else if (*x1 - *x0 >= 256 * GRP) *x0 += 512 * GRP;
}
// a read's two columns (0x4190, 0x4192), the way 0x4194's value op says it goes: leftwards with
// bit 1 set (INFERRED: the corners agree with the bit in 12,000 recorded reads but for two, of
// gt5's copies 2,560 columns wide: their far ends are past column 2559)
static void read_x(uint32_t op, int64_t *x0, int64_t *x1)
{
    if (op & 2 && *x0 < *x1) *x0 += 512 * GRP;
    if (!(op & 2) && *x1 < *x0) *x1 += 512 * GRP;
}
// a read's y (0x4191 / 0x4193): the 25-bit field the GEs' conversion 0x15 writes, signed (fill)
static int64_t sx25(int64_t v) { return (int64_t)((int32_t)((uint32_t)v << 7) >> 7); }
static int64_t sy(uint64_t w) { int64_t y = (int64_t)((w >> 34) & 0x3fff); return y & 0x2000 ? y - 0x4000 : y; }
static uint32_t PT(uint32_t r) { R.pt_read[r] = 1; return R.pt[r]; }
static int PTSET(uint32_t r) { R.pt_read[r] = 1; return R.ptset[r]; }
static uint64_t REG(int r, uint64_t def) { R.reg_read[r] = 1; return R.regset[r] ? R.reg[r] : def; }

static int clip_fail(int p);
// GL's logic op `op` (its 4-bit code: bit 3 - (2 s + d) is the result for the source bit s and the
// stored bit d; logic_op) on 12 bits
static int64_t lopf(int op, int64_t s, int64_t d)
{
    int64_t r = 0;
    if (op & 8) r |= ~s & ~d;
    if (op & 4) r |= ~s & d;
    if (op & 2) r |= s & ~d;
    if (op & 1) r |= s & d;
    return r & 0xfff;
}
// GL's comparison func f, as the alpha, stencil and depth tests take it (0 never, 1 <, 2 ==, 3 <=,
// 4 >, 5 !=, 6 >=, 7 always): a f b
static int cmp(int f, int64_t a, int64_t b)
{
    return f == 7 || (f == 1 && a < b) || (f == 2 && a == b) || (f == 3 && a <= b)
        || (f == 4 && a > b) || (f == 5 && a != b) || (f == 6 && a >= b);
}
// The plane words 0-3 (2026-12-06; docs/re-raster.md "Overlay, underlay and popup planes"): the
// pixel's 16-bit words as ge.u's fills write them (fill: the masked writes' lanes) and as X's
// ReadDisplay compositor (re.so sub_5F83EF18) reads them, word w's low byte in bits 31:24 of the
// read word and its high byte in 23:16, word w + 1's in 15:8 and 7:0 (INFERRED 2026-12-06 from
// X's fills of each plane and the compositor's fields; docs/re/hle-x.md's E6 table):
//   word 0: 15:14 the popup planes (pop), 13:10 X's opaque-normal bits (nop: 13 buffer 0's, 12
//           buffer 1's, which hide the underlay; X sets 11:10 with them), 9:8 the overlay banks'
//           flags (1, 0; here a bank's value != 0, as ge.u's overlay clear writes them: not kept),
//           7:3 the window ID (wid), 2:0 the overlay display ID (odid)
//   word 1: 7:2 the clip ID (cid; the rest not kept, 0)
//   word 2: 15:8 the underlay planes, 7:4 the overlay clip ID, 3:1 the underlay clip ID, 0 the
//           underlay enable (w2)
//   word 3: 15:8 the overlay planes' bank 0, 7:0 bank 1 (w3)
// Both buffers share them.  The clip IDs of the overlay and underlay are kept, not tested (no trace
// has an obscured overlay or underlay window: which ID a draw there tests is OPEN).
static uint16_t pw_get(int p, int w)
{
    switch (w) {
    case 0: return (uint16_t)(R.pop[p] << 14 | R.nop[p] << 10 | (R.w3[p] & 0xff ? 0x200 : 0) |
                              (R.w3[p] >> 8 ? 0x100 : 0) | R.wid[p] << 3 | R.odid[p]);
    case 1: return (uint16_t)(R.cid[p] << 2);
    case 2: return R.w2[p];
    default: return R.w3[p];
    }
}
static void pw_write(int p, int w, uint16_t m, uint16_t v)
{
    uint16_t n = (uint16_t)((pw_get(p, w) & ~m) | (v & m));
    switch (w) {
    case 0:
        R.pop[p] = (uint8_t)(n >> 14); R.nop[p] = (uint8_t)((n >> 10) & 15);
        R.wid[p] = (uint8_t)((n >> 3) & 31); R.odid[p] = (uint8_t)(n & 7);
        if (m & 0xc000) R.popset[p] = R.pop[p] != 0;
        break;
    case 1: R.cid[p] = (uint8_t)((n >> 2) & 63); break;
    case 2: R.w2[p] = n; break;
    default: R.w3[p] = n; break;
    }
}
static int plane_val(int p);
// A plane draw's value v (an index: the colour's red field) under its mask (R.pw, R.pwm), after the
// logic op on the planes' value (R.lop: logic_op; INFERRED 2026-12-06 by injection, probe xp1:
// ge.u's programs for X's GXxor in the overlay and popup visuals and IRIS GL's logicop in OVERDRAW
// carry the op in their function entry, on the plane word, as the colour-index visuals' do on the
// index; X11's GXxor.  Until 2026-12-06 neither model applied it there)
static void plane_put(int p, int v)
{
    if (R.lop >= 0) v = (int)lopf(R.lop, v, plane_val(p));
    switch (R.pw) {
    case 1: pw_write(p, 0, (uint16_t)((R.pwm & 3) << 14), (uint16_t)((v & 3) << 14)); R.popset[p] = 1; break;
    case 2: pw_write(p, 3, (uint16_t)(R.pwm << 8), (uint16_t)((v & 0xff) << 8)); break;
    case 3: pw_write(p, 3, (uint16_t)R.pwm, (uint16_t)(v & 0xff)); break;
    case 4: pw_write(p, 2, (uint16_t)(R.pwm << 8), (uint16_t)((v & 0xff) << 8)); break;
    }
}
// the value of the planes a plane draw writes (a copy's source: fill's read)
static int plane_val(int p)
{
    switch (R.pw) {
    case 2: return R.w3[p] >> 8;
    case 3: return R.w3[p] & 0xff;
    case 4: return R.w2[p] >> 8;
    default: return R.pop[p];
    }
}
// Whether buffer b is written, and the one whose stored pixel a draw's blending and logic op take:
// one for every buffer written (docs/re-raster.md "The draws' buffers"; draw_buf)
static int wr_buf(int b) { return (R.wbuf & 3) == 2 || (R.wbuf & 3) == b; }
static int op_buf(void) { return (R.wbuf ^ R.wbuf >> 2) & 1; }
// A pixel's colour into the buffer(s) written (R.wbuf): its 12-bit colour, or an index ci, and a
// its alpha (12 bits), through the logic op (R.lop) once, over op_buf's pixel, and the colour mask
// (R.cm_on), which merges the result with each buffer's own: each channel, or of an index (flagged
// one, or the red field of a pixel that isn't: png's rule) itself under cm[0], 0x800F's R bits
// (glIndexMask's or writemask's & the window's indexes; INFERRED: the GEs send the RGB mask's merge
// program: mask_state).  The alpha planes (2026-12-06; docs/re-raster.md "Destination alpha"):
// every buffer's pixel words hold A above B, G and R (word 4's bits 15:4, 7's), and an RGB write
// writes it as it writes them, through the logic op and the colour mask's A lane (0x800E[31:20]:
// INFERRED from ge.u's programs and fills, which carry A with the rest); a colour index leaves it
// as it was (GUESS: what the program writes there under an index isn't known, and no colour-index
// window reads it).
static int stored(int q, int k, int ci)         // channel k (R G B A, or 0 the index) of a buffer's pixel
{
    return k == 3 ? R.al[q] : !k && ci >= 0 && R.ci[q] >= 0 ? R.ci[q] : R.l12[q][k];
}
static void put(int64_t x, int64_t y, int ci, const uint16_t l12[3], int a)
{
    if (x < 0 || x >= W || y < 0 || y >= H) return;
    int p = (int)((H - 1 - y) * W + x);
    if (clip_fail(p)) return;
    if (R.popw) { plane_put(p, ci >= 0 ? ci : l12[0]); return; }   // the popup, overlay or
    // underlay planes instead (plane_kind; the index the colour's red field when the window's
    // colours aren't indexes: IRIS GL's OVERDRAW in an RGB window, GUESS)
    int op = R.lop >= 0, n = ci < 0 ? 4 : 1;    // (the channels with operations)
    int v[4] = {l12[0], l12[1], l12[2], a & 0xfff};
    if (ci >= 0 && (op || R.cm_on)) v[0] = ci;
    for (int k = 0, q = p + op_buf() * NPIX; op && k < n; k++) v[k] = (int)lopf(R.lop, v[k], stored(q, k, ci));
    for (int b = 0; b < 2; b++) {
        if (!wr_buf(b)) continue;
        int q = p + b * NPIX, o[4];
        for (int k = 0; k < 4; k++)
            o[k] = R.cm_on && k < n ? (stored(q, k, ci) & ~(int)R.cm[k]) | (v[k] & (int)R.cm[k]) : v[k];
        for (int k = 0; k < 3; k++) R.l12[q][k] = (uint16_t)o[k];
        if (ci < 0) R.al[q] = (uint16_t)o[3];
        R.ci[q] = (int16_t)(ci < 0 ? -1 : op || R.cm_on ? o[0] : ci); R.touched[q] = 1;
    }
    // In a multisample layout what is written here straight into a displayable buffer (an image, a
    // copy, a fill the model doesn't decode as a multisample clear) tags the pixel: its samples
    // follow the buffer (ms_px; GUESS: the paper says only that pixel operations work as without
    // samples)
    ms_retag(p);
}
static void put12(int64_t x, int64_t y, const int64_t v12[3], int ci, int64_t a)   // a 12-bit colour, alpha a
{
    uint16_t l[3] = {(uint16_t)v12[0], (uint16_t)v12[1], (uint16_t)v12[2]};
    put(x, y, ci, l, (int)(a < 0 ? 0 : a > 4095 ? 4095 : a));
}

// How an obscured GL window is clipped (2026-11-05).  KNOWN from the kernel (VenValidateClip) and
// ge.u (p.hi 1D, sub_FFE8E5F0, sub_FFE81460): the kernel sends RRM_ValidateClip's wid word, the
// origin and size, obscured << 16 | the number of pieces (0xF: obscured, no list) and 14 pieces.
// ge.u puts the wid word's low half in 0x8000 bits 29:24 (the high half, the window ID 12 / 13, it
// never reads), and obscured in bits 1:0 (0 not obscured, 1 obscured, 2 obscured with its 0x6B60
// state = 0x40: meaning unknown, not seen).  Clears and its other listed commands it replays per
// piece under a scissor, which needs nothing here; triangles and images it doesn't.
// INFERRED: those are clipped per pixel.  X writes each GL window's visible region with the same
// number, in word 1 bits 7:2 (its masked fills: 0x8008 = 0xFC, the value in 0x8009 bits 27:22; 0 to
// take it back), and a draw with 0x8000 bit 0 set touches only the pixels holding 0x8000's number.
// The fills' region equals the kernel's pieces on every pixel in the traces that have them (td_ty's
// logo, 44 x 149; td_live's buttonfly under an xterm).  That a failed test spares the depth and
// stencil too is a GUESS.  Called the clip ID here; not RRM's clipid, which isn't sent.
// A non-zero ID stands for a GL RGB window (GUESS: a colour-index GL program would have one too, and
// none has been seen; with bit 24 alone the second GL program drew colour indices into the wrong
// buffer).  X has 0; buttonfly 1 alone, 2 after System Manager took 1.
static int clip_id(void) { return (PT(0x8000) >> 24) & 0x3f; }
static int gl_win(void) { return clip_id() || R.pbn; }   // (a pixel buffer has none, and is GL's as well)
static int clip_fail(int p) { return (PT(0x8000) & 1) && R.cid[p] != clip_id(); }
// X's RGB windows (window modes 0x81 and 0x40101) have no clip ID and are told by their colour mask
// (below), 0x800E: re.so's ven_parseCachedGC sets its bits 9:8, B's low bits, for every RGB visual
// whatever the plane mask (TrueColor's 0xF00, DirectColor's 0xC03C0) and nothing above bit 19; its
// colour-index visuals have 0 there, an underlay's mask bits 19:12, the popup visual's 19:18, and
// CopyWindow's "every plane" (0x201) all 32 (docs/re/hle-x.md's table, CONFIRMED from its code).
// So RGB is bits 9:8 set and 31:20 clear.  INFERRED 2026-11-06 from System Manager's logo, whose
// save-under X wrote back as true pixels (u.hi 8B, 32 bits) and which came out through the colormap,
// black and yellow; until 2026-12-05 the rule was 0x800E = 0xFFFFF exactly, every bit of B and G,
// which a plane mask clearing any of them broke (an RGB window's pixels stored as indexes).
static int ci_mode(void)
{
    uint32_t m = PT(0x800e);
    return (PT(0x4184) & 0x400) || ((PT(0x8000) & 0x4000) && !gl_win() && (m & 0xfff00300) != 0x300);
}

// ---- the VC bus: display lists, the cursor, the XMAPs ----
static void vl_run(uint32_t pc);
static void vc(uint32_t a, uint32_t v)
{
    if (a < 0x8000) { R.sram[a] = v; return; }
    if (a == 0xb080) {                          // HLIST: an address, or data for it
        if (v >> 30 == 1) R.hl_addr = v & 0xffff;
        else if (v >> 30 == 0 && R.hl_addr != 0xb080) vc(R.hl_addr, v);
        return;
    }
    if (a == 0xb0a0) {                          // VLIST: a call, run at once
        if (v >> 30 == 2 && !R.vl_busy) vl_run(v & 0x7fff);
        return;
    }
    if (a >= 0xac00 && a <= 0xac03) {           // the cursor chips
        v &= 0xffff;
        if (a == 0xac00) R.cur_ptr = (R.cur_ptr & ~0xffu) | (v & 0xff);
        else if (a == 0xac01) R.cur_ptr = (R.cur_ptr & ~0xff00u) | (v & 0xff) << 8;
        else {
            uint32_t p = R.cur_ptr++;
            if (a == 0xac02) { R.cur_ram[0][p & 511] = (uint8_t)(v >> 8); R.cur_ram[1][p & 511] = (uint8_t)v; }
            else R.cur_regs[p & 15] = v & 0xff;
        }
        return;
    }
    if (a >= 0xb800 && a <= 0xb803) {           // the RGB DAC, as gfx/raster.asm gfx_vc: the
                                                // address (10 bits), the cursor's colours 1-3 at
                                                // 0x101-0x103 of 0xb802's register space, the
                                                // gamma table at 0xb803 (the primary RAM)
        if (a == 0xb800) R.dac_addr = (R.dac_addr & ~0xffu) | (v & 0xff);
        else if (a == 0xb801) R.dac_addr = (R.dac_addr & ~0x300u) | (v & 3) << 8;
        else if (a == 0xb803) { R.dac[R.dac_addr] = v & 0xffffff; R.dac_addr = (R.dac_addr + 1) & 0x3ff; }
        else if (R.dac_addr < 0x200) {          // (a control register, 0x200 on: no step)
            if (R.dac_addr >= 0x101 && R.dac_addr <= 0x103) R.cur_col[R.dac_addr - 0x100] = v & 0xffffff;
            R.dac_addr++;
        }
        return;
    }
    if (a == 0xb300) { R.vdrc = v; return; }    // V_DG_VDRC_CNTRL
    if (a == 0xb303) {                          // V_DG_VDRC_IE_WRITE: an IMP register in two bytes
                                                // (venice.h): A5..A0 and D0, then D5..D1
        if (R.vdrc & 1) return;
        if (!(R.vdrc & 2)) { R.ie_a = (v >> 1) & 63; R.ie_d0 = (v >> 7) & 1; }
        else {
            uint32_t old = R.imp[R.ie_a];
            R.imp[R.ie_a] = (v & 31) << 1 | R.ie_d0;
            static int implog = -1;             // RERAST_IMPLOG: every IMP register write to
            if (implog < 0) implog = getenv("RERAST_IMPLOG") != NULL;   // stderr, "imp AA VV"
            if (implog) fprintf(stderr, "imp %02x %02x\n", R.ie_a, R.imp[R.ie_a]);  // (debugging)
            if (R.frames && R.ie_a < 32 && ((old ^ R.imp[R.ie_a]) & 8) && R.nswap++ % R.frames == 0)
                frame_png();                    // --frames: the screen at every Nth swap
        }
        return;
    }
    if (!(a >= 0xa000 && a < 0xab00)) return;
    uint32_t r = a & 0xff;
    if (r < 0x20) R.did[r] = v;
    else if (r < 0x28) R.xodid[r - 0x20] = v;   // the overlay display IDs (venice.h XMAP_ODID)
    else if (r == 0x28) R.pdid = v;             // the popup display ID
    else if (r == 0x29) R.udid = v;             // the underlay's (XMAP_UDID)
    else if (r == 0x38) R.cmap_a = v & 0x7fff;
    else if (r == 0x3a) { R.cmap[R.cmap_a] = v & 0x3fffffff; R.cmap_a = (R.cmap_a + 1) & 0x7fff; }
}
static void vl_run(uint32_t pc)
{
    R.vl_busy = 1; uint32_t stack[8]; int sp = 0; uint32_t addr = 0;
    for (int i = 0; i < 65536; i++) {
        uint32_t w = R.sram[pc & 0x7fff]; pc++; uint32_t t = w >> 29;
        if (t < 2) vc(addr, w);
        else if (t < 4) addr = w & 0xffff;
        else if (t < 6) { if (sp >= 8) break; stack[sp++] = pc; pc = w & 0xffff; }
        else if (t == 6 && sp) pc = stack[--sp];
        else break;
    }
    R.vl_busy = 0;
}

// ---- fills ----
// a fill's plane-word writes (R.fpw: fill) over [x0, x1] x [y0, y1]
static void plane_fill(int64_t x0, int64_t x1, int64_t y0, int64_t y1)
{
    if (!R.fpw) return;
    for (int64_t y = y0 < 0 ? 0 : y0; y <= y1 && y < H; y++)
        for (int64_t x = x0 < 0 ? 0 : x0; x <= x1 && x < W; x++) {
            int p = (int)((H - 1 - y) * W + x);
            if (clip_fail(p)) continue;
            for (int w = 0; w < 4; w++) if (R.fpw >> w & 1) pw_write(p, w, R.fpm[w], R.fpv[w]);
        }
}

static void pixel(int64_t x, int64_t y, Snap *s)
{
    memset(s, 0, sizeof *s); s->ci = -1;
    if (x < 0 || x >= W || y < 0 || y >= H) return;
    int q = (int)((H - 1 - y) * W + x) + R.rbuf * NPIX;
    s->ci = R.ci[q]; memcpy(s->l12, R.l12[q], sizeof s->l12);
    s->al = R.al[q];
    s->z = R.z[(H - 1 - y) * W + x];
}

// What a host read gets for a pixel of the last read (gfx/raster.asm raster_snap_pixel, through
// sys/mpg.asm pk_ref): four 12-bit fields, f0 | f1 << 12 | f2 << 24 | f3 << 36.
//
// A colour read (R.ssrc = -1) gives R, G, B and A as stored (the alpha planes, since 2026-12-06:
// glReadPixels' GL_ALPHA is the packer's Comp 4, field 3; A = 0xFFF until then); a
// colour-index pixel its index as R, so that a one-component read with TruncPad 0 (X's 8-bit
// GetImage: Comp 1, 0) gets the whole index.  GL's lrectread (0x8005 = 0x434A) is one, and so is X's
// GetImage (venReadImage, for save-unders and clients), which asks ge.u for format 0, bytes (u.hi 7C
// 0xD = 0, 0xE = 2: Comp 4, 3, 2, 1) and passes the words on as they are, as ABGR: what its PutImage
// (u.hi 8B) takes back, R in the low byte.
//
// A raw read gives the pixel words from word w on (0x8005 = w << 12, bits 11:0 clear), which the
// model doesn't keep, so the fields are made up to give the X server what it wants (GUESS /
// INFERRED, 2026-11-02, from re.so).  It is told from GetImage only by the order of the writes
// (R.rdraw): u.lo C7 = 6, w writes 0x8005 just before the rectangle, and GetImage writes 0x8004 or
// 0x4183 after it (every read of 2 sessions, 2026-11-06).  That isn't the hardware's rule: at w = 4 the raster's registers are the same
// for both (compared 2026-11-06: only the rectangle, the stipple and a stale 0x8048-B differ), and
// the GE adds no stage to either, so what really separates them is not known.  X's ReadDisplay (venReadDisplay, for IRIS GL's rectcopy of
// the screen: snoop's zoom) reads each row five times, w = 0, 2, 4, 6, 8 (FIFO u.lo C7 = 6, w ->
// 0x8005), with the packer as for lrectread (bytes f3[11:4] f2[11:4] f1[11:4] f0[11:4] from bit 31
// down: ge.u's Comp 4, 3, 2, 1, TruncPad 2), and composes the displayed colour in software
// (sub_5F83EF18) from those five words by the pixel's display ID, whose IMP entry it keeps a copy
// of (re.so's table at 0x5F9F1024 starts as the IMP is loaded: DIDs 0-8 0x01 CIMODE, 10 0x02
// GAMMA, 11 0x20 8BIT; snoop's window, DID 12, 0x04 / 0x0C).  The words it reads, as made here,
// buffer A's colour buffer 0's and buffer B's buffer 1's, whatever the read's buffer (since
// 2026-12-07: B's carried the read buffer's colour before; gfx/raster.asm raw_word the same):
//   w 0, 2: the plane words w and w + 1 (pw_get), word w's low byte in bits 31:24, its high byte
//     in 23:16, word w + 1's in 15:8 and 7:0, as X reads them (since 2026-12-06): w 0 the display
//     ID in 31:27, the overlay display ID in 26:24, the popup planes in 23:22, the opaque-normal
//     bits in 21:18, the overlay flags in 17:16 (bank 1, bank 0), the clip ID in 15:10; w 2 the
//     overlay clip ID in 31:28, the underlay's in 27:25, the underlay enable in 24, the underlay
//     in 23:16, the overlay's bank 1 in 15:8 and bank 0 in 7:0
//   w 4, 6, 8: by the IMP entry of the display ID (a = alpha, 0xFF):
//     CIMODE: the index in w 6 bits 31:16 (buffer A) and w 8 bits 15:0 (B); w 4 the colour word
//     8BIT: B G R bytes from bit 23 down, w 4 for buffer A and w 6 for B (a in bits 31:24)
//     GAMMA (X then looks the bytes up in its gamma table): A: R = w 6 [25:18], G = w 4 [5:0] :
//       w 6 [31:30], B = w 4 [17:10], a = w 4 [29:22]; B: R = w 8 [9:2], G = w 8 [21:14],
//       B = w 6 [1:0] : w 8 [27:22], a = w 6 [13:6]
//     neither: A: R = w 6 [27:20], G = w 4 [7:0], B = w 4 [19:12], a = w 4 [31:24]; B: R =
//       w 8 [11:4], G = w 8 [23:16], B = w 6 [3:0] : w 8 [31:28], a = w 6 [15:8]
//   other w: 0.
static uint64_t snap_fields(const Snap *s)
{
    uint64_t r12 = s->l12[0] & 0xfff, g12 = s->l12[1] & 0xfff, b12 = s->l12[2] & 0xfff;
    if (R.ssrc < 0) return r12 | g12 << 12 | b12 << 24 | (uint64_t)(s->al & 0xfff) << 36;
    // buffer A (0) and B (1): each channel's top 8 bits, the index (the red field) all 12
    uint32_t ra = (s->c2[0][0] & 0xfff) >> 4, ga = (s->c2[0][1] & 0xfff) >> 4, ba = (s->c2[0][2] & 0xfff) >> 4;
    uint32_t rb = (s->c2[1][0] & 0xfff) >> 4, gb = (s->c2[1][1] & 0xfff) >> 4, bb = (s->c2[1][2] & 0xfff) >> 4;
    uint32_t ia = s->c2[0][0] & 0xfff, ib = s->c2[1][0] & 0xfff, a = 0xff;
    uint32_t did = (s->a >> 8) & 31, mode = R.imp[did];
    uint32_t w4 = a << 24 | ba << 16 | ga << 8 | ra, w6 = 0, w8 = 0, word = 0;
    if (mode & 1) { w6 = ia << 16; w8 = ib; }
    else if (mode & 0x20) w6 = a << 24 | bb << 16 | gb << 8 | rb;
    else if (mode & 2) {
        w4 = ga >> 2 | ba << 10 | a << 22;
        w6 = ra << 18 | (ga & 3) << 30 | bb >> 6 | a << 6;
        w8 = rb << 2 | gb << 14 | (bb & 0x3f) << 22;
    } else {
        w4 = ga | ba << 12 | a << 24;
        w6 = ra << 20 | bb >> 4 | a << 8;
        w8 = rb << 4 | gb << 16 | (bb & 0xf) << 28;
    }
    switch (R.ssrc) {                           // (words 0-3: the plane words, pw_get, each
    case 0: case 2:                             // word's low byte above its high byte)
        word = (uint32_t)(s->pw[R.ssrc] & 0xff) << 24 | (uint32_t)(s->pw[R.ssrc] >> 8) << 16 |
               (uint32_t)(s->pw[R.ssrc + 1] & 0xff) << 8 | (uint32_t)(s->pw[R.ssrc + 1] >> 8);
        break;
    case 4: word = w4; break;
    case 6: word = w6; break;
    case 8: word = w8; break;
    }
    uint64_t f = 0;
    for (int k = 0; k < 4; k++) f |= (uint64_t)((word >> 8 * k) & 0xff) << 4 << 12 * k;
    return f;
}

// a fill's stencil write over [x0, x1] x [y0, y1]: the source's bits 19:12 where bits 31:24 are set
static void stencil_fill(int64_t x0, int64_t x1, int64_t y0, int64_t y1)
{
    uint8_t m = (uint8_t)(R.fsrc >> 24), v = (uint8_t)(R.fsrc >> 12);
    for (int64_t y = y0 < 0 ? 0 : y0; y <= y1 && y < H; y++)
        for (int64_t x = x0 < 0 ? 0 : x0; x <= x1 && x < W; x++) {
            int p = (int)((H - 1 - y) * W + x);
            if (clip_fail(p)) continue;
            R.st[p] = (uint8_t)((R.st[p] & ~m) | (v & m));
        }
}

static int imp_block(uint32_t h);               // (an entry's block by the pixel size: imp_size)
static void fill_planes(uint32_t op, const uint32_t *hs, int nh, int64_t x0, int64_t x1, int64_t y0, int64_t y1)
{
    int64_t spans[2][2]; int ns = 1;
    spans[0][0] = x0; spans[0][1] = x1;
    if (op & 4) {
        x0 = unx(PT(0x4190) & 0x1fff);
        int mx = 0; for (int i = 0; i < nh; i++) { int b = imp_block(hs[i]); if (b > mx) mx = b; }
        int64_t n = BLK * (mx + 1); if (n > W) n = W;
        // the blocks wrap around the screen's (16 on one RM; GUESS: SGI's fast-clear streams
        // 'white' / 'black' list all 16 blocks with x0 = 1279, and must clear the whole screen)
        if (x0 + n <= W) { spans[0][0] = x0; spans[0][1] = x0 + n - 1; ns = 1; }
        else { spans[0][0] = x0; spans[0][1] = W - 1; spans[1][0] = 0; spans[1][1] = x0 + n - 1 - W; ns = 2; }
        if (R.fs) {                             // (to the scissor's right edge, as the colour)
            int64_t xr = unx((REG(0x4d, SC4D) >> 12) & 0xfff);
            for (int k = 0; k < ns; k++) stencil_fill(spans[k][0], spans[k][1] < xr ? spans[k][1] : xr, y0, y1);
        }
        if (R.fsonly) return;
        int has_c = R.fmw != 0, has_d = 0, has_3 = 0;     // (a masked colour write: colour planes)
        for (int i = 0; i < nh; i++) { int k = hs[i] >> 12; has_c |= k == 0xc; has_d |= k == 0xd; has_3 |= k == 3; }
        if (!has_c) {
            // (no colour planes: the plane words alone, as the op-0 fills write them, their blocks
            // whole: the scissor is often the last window drawn in)
            (void)has_d; (void)has_3;
            for (int s = 0; s < ns; s++) plane_fill(spans[s][0], spans[s][1], y0, y1);
            return;
        }
        int64_t xr = unx((REG(0x4d, SC4D) >> 12) & 0xfff);  // (colour: to the scissor's right edge)
        for (int s = 0; s < ns; s++) if (spans[s][1] > xr) spans[s][1] = xr;
    }
    else if (R.fs) { stencil_fill(x0, x1, y0, y1); if (R.fsonly) return; }
    if (!(op & 4) && R.fponly) { plane_fill(x0, x1, y0, y1); return; }   // the plane words alone (fill)
    uint32_t p0 = PT(0x8008), p9 = PT(0x8009), p1 = PT(0x800a), p2 = PT(0x800c);
    // The alpha, c[3]: word 4's bits 15:4 (A above B[11:8]), which the op-3 entry writes from its
    // source a as a[31:24]:a[19:12], word 4's source 0x8008 in GL's packing and the PROM's: A =
    // 8008[31:24] << 4 | 8008[19:16] (CONFIRMED 2026-12-06 by injection: glClearColor's alpha 0.375
    // gives 0x6000B0FF, A = 0x600; docs/re-raster.md "Destination alpha"); SGI's fast-clear streams'
    // 8009[27:16] (their comment: "rgba 12 bits each"; black's 0xFFF)
    int64_t c[4];
    if (gl_win()) {                             // (GL's RGB window: ge.u's own packing, see the header)
        c[0] = ((p1 >> 24) & 15) << 8 | ((p1 >> 12) & 0xff);
        c[1] = ((p9 >> 20) & 0xff) << 4 | ((p1 >> 28) & 15);
        c[2] = ((p0 >> 12) & 15) << 8 | (p0 & 0xff);
        c[3] = (p0 >> 24) << 4 | ((p0 >> 16) & 15);
    } else if (!(PT(0x8000) & 0xe00000) && !R.popw) {   // (SGI's fast-clear streams)
        c[0] = p0 >> 20; c[1] = (p0 >> 8) & 0xfff; c[2] = (p0 & 0xff) << 4 | p9 >> 28;
        c[3] = (p9 >> 16) & 0xfff;
    } else {                                    // (the PROM's setup colours)
        c[0] = ((p2 >> 24) & 15) << 8 | ((p2 >> 16) & 15) << 4;
        c[1] = ((p1 >> 12) & 0xff) << 4;
        c[2] = ((p0 >> 12) & 15) << 8 | ((p1 >> 28) & 15) << 4;
        c[3] = (p0 >> 24) << 4 | ((p0 >> 16) & 15);
    }
    if (R.fmw)                                  // a masked colour write (fill): its value, put under
        for (int k = 0; k < 4; k++) { c[k] = R.fmc[k]; R.cm[k] = R.fmm[k]; }   // its mask
    int ci = ci_mode() ? (int)(c[0] & 0xfff) : -1;
    // A colour index merges under the R lanes' mask, cm[0] (put): ge.u's colour-index clears under
    // glIndexMask or writemask are these fills, M = the mask & the window's indexes (OpenGL's 8-bit
    // window 0xFF under glIndexMask(0xFFFF) too; INFERRED 2026-12-05 by injection, probes mc1 and
    // mc2: docs/re-raster.md "Masked writes").  Until then the index was written whole
    if (R.fmw) R.cm_on = 1;
    for (int s = 0; s < ns; s++) {
        plane_fill(spans[s][0], spans[s][1], y0, y1);
        for (int64_t y = y0; y <= y1; y++)
            for (int64_t x = spans[s][0]; x <= spans[s][1]; x++) {
                if (R.facc && x >= 0 && x < W && y >= 0 && y < H) {   // the accumulation buffer's
                    int p = (int)((H - 1 - y) * W + x);                // clear, from the fill colour
                    if (!clip_fail(p)) for (int k = 0; k < 3; k++) R.acc[p][k] = (int32_t)c[k];
                }
                if (R.facc24 && x >= 0 && x < W && y >= 0 && y < H) { // a 24-bit buffer's (fill)
                    int p = (int)((H - 1 - y) * W + x);
                    if (!clip_fail(p))
                        for (int k = 0; k < 3; k++) { R.acchi[p][k] = (uint16_t)(R.fu24[k] >> 12); R.acc[p][k] = (int32_t)(R.fu24[k] & 0xfff); }
                }
                if (R.fz && x >= 0 && x < W && y >= 0 && y < H) {   // the depth (see the header)
                    int p = (int)((H - 1 - y) * W + x);
                    uint32_t z = (uint32_t)R.z[p];
                    if (clip_fail(p)) continue;              // (put would refuse the colour too)
                    if (R.fz & 1) z = (z & 0xff) | (R.fz10 >> 24) << 24 | ((R.fz10 >> 12) & 0xff) << 16 | (R.fz10 & 0xff) << 8;
                    if (R.fz & 2) z = (z & ~0xffu) | ((R.fz11 >> 20) & 0xff);
                    R.z[p] = (int32_t)z;
                }
                if (!R.fnocol) put12(x, y, c, ci, c[3]);
            }
    }
    if (R.fmw) R.cm_on = 0;
}

// A copy onto itself: an op-0 rectangle under ge.u's in-place program (inplace, after img_put)
static void inplace(int64_t x0, int64_t x1, int64_t y0, int64_t y1);

// The pixel size (CONFIRMED 2026-12-07 from IRIX 6.2's ge.u, docs/re-raster.md "Tiles, pixel sizes
// and the RM count"): a pixel is 16, 32 or 64 words for small, medium and large pixels, and a fill
// program's entry names block b's word w as bits 11:3 = b x (words a pixel) + w (ge.u's builder,
// sub_FFE86620, ORs (block x its words a pixel) << 3 into each word's template); 0x8001 tells the
// raster the size, 0, 0x20 or 0x40 (GE_X_XINIT from X's u.hi C0, the textport's setup; 0x60 isn't
// sent, and is taken as large).  imp_word and imp_block read a stored (inverted) entry by it.
static int imp_sz(void) { int s = (int)(PT(0x8001) >> 5) & 3; return s > 2 ? 2 : s; }
static int imp_word(uint32_t h) { return (int)((~h >> 3) & ((16u << imp_sz()) - 1)); }
static int imp_block(uint32_t h) { return (int)(((~h >> 3) & 0x1ff) >> (4 + imp_sz())); }
// A multisample layout: 0x8005's bits 11:6, where the samples' colours start, below its bits 5:0,
// their depths' first word (CONFIRMED 2026-12-22 from ge.u's code, 6.5.22's 0xFFE7EB48; until then
// INFERRED from live run vl3's layouts, atlantis's 0x42A2 with 10 < 34 and ideas_ogl's 0x4220 with
// 8 < 32).  In a single-sample layout OpenGL has the depth's first word in both, IRIS GL the depth's
// and stencil's end in bits 11:6 (IRIX 5.3's libgl.so, sub_F149AE4).
static int layout_ms(void) { uint32_t w5 = PT(0x8005); return ((w5 >> 6) & 63) < (w5 & 63); }
// The model holds words 0-15 and, past them, the words of GL's single-sample layout it models, to
// the stencil, word d + 2 (d = 0x8005 bits 5:0, the depth's first word: fill): its accumulation,
// depth and stencil, which a medium or large pixel puts past word 15 (vl3: OpenGL's single-buffered
// visual with two aux buffers, 0x4410, its accumulation in words 13-15, the depth 16-17, the
// stencil 18).  An entry of any other word past 15 becomes one that writes nothing (op 1), its last
// bit and source kept: X's clears of every word (0x8005 = 0x4000, d = 0), a multisample layout's
// words (not modelled).  Small pixels (0x8001 = 0) are left as they are.
static void imp_size(uint32_t *hs, int nh)
{
    if (!imp_sz()) return;
    int d = (int)(PT(0x8005) & 63), top = layout_ms() || d + 2 < 15 ? 15 : d + 2;
    for (int i = 0; i < nh; i++)
        if (imp_word(hs[i]) > top) hs[i] = ~((~hs[i] & 0x8007) | 0x1000) & 0xffff;
}

// ---- pixel buffers (docs/re-raster.md "Pixel buffers") ----
// A pixel buffer (GLX_SGIX_pbuffer) is pixels no window shows: of the words that every pixel of the
// screen has, some that no visual takes, at the screen's top left corner.  X gives it a number, 6 or
// more, for the first of them, counted from word 4, where a window's colours are, and ge.u adds the
// number to every place in its layout, 0x8005.  Here each has planes of its own, which take the
// frame buffer's place in R while it is drawn into or read (draw_to: 25 ms), and a window's layout
// (pb_layout, fill).

// draw_to: what R's planes hold from here on, pixel buffer n's or (0) the frame buffer's
#define PLANE(a) {R.a, sizeof R.a / NPIX_MAX}
static const struct { void *at; size_t each; } PLANES[] = {   // (bytes a pixel)
    PLANE(l12), PLANE(al), PLANE(ci), PLANE(pop), PLANE(wid), PLANE(cid), PLANE(odid), PLANE(nop), PLANE(w2),
    PLANE(w3), PLANE(z), PLANE(st), PLANE(acc), PLANE(acchi)};
enum { NPLANES = sizeof PLANES / sizeof *PLANES };
static void draw_to(int n)
{
    static void *kept[64][NPLANES]; static int now;
    if (n == now) return;
    for (int i = 0; i < NPLANES; i++) {
        void *at = PLANES[i].at; size_t z = PLANES[i].each * (size_t)NPIX;
        if (!kept[now][i]) kept[now][i] = malloc(z);
        memcpy(kept[now][i], at, z);
        if (kept[n][i]) memcpy(at, kept[n][i], z); else memset(at, at == (void *)R.ci ? 0xff : 0, z);
    }
    now = n;
}
// 0x8005 was written: what is drawn into from here on, and PT(0x8005) as it would be in a window.
// The first word drawn, bits 17:12, is a window's 4 with the number added, so 10 or more, and lies
// before the depth's, bits 5:0.  A window has 10 or more there too, for its depth or its
// accumulation buffer drawn raw: bits 11:0 are as they were then, and so is what is drawn into.
static void pb_layout(void)
{
    uint32_t w5 = R.pt[0x8005], same = !((w5 ^ R.w8005) & 0xfff), v = 0;
    int w = (int)(w5 >> 12 & 63), d = (int)(w5 & 63);
    if (w < 10) R.pbn = 0;
    else if (!same) {
        R.pbn = w < d ? w - 4 : 0;              // (its words are its own now: no other is found there)
        if (R.pbn) R.pbat = (R.pbat & ~(((1ull << (d - w)) - 1) << R.pbn)) | 1ull << R.pbn;
    }
    R.w8005 = w5;
    for (int k = 0; k < 30; k += 6) {
        uint32_t f = w5 >> k & 63;
        v |= (R.pbn && (int)f - R.pbn >= 4 ? f - (uint32_t)R.pbn : f) << k;
    }
    R.pt[0x8005] = v | (w5 & 3u << 30);
    draw_to(R.pbn);
}
// What a read of bank q takes: the colour buffer, and the pixel buffer it is in.  Its program's
// bits 3:0 (rd_prog's; an in-place pair's, ip_parts), inverted, name the bank (CONFIRMED from
// 6.5.22's ge.u, 0xFFE7EB48): 0 and 1 the colour buffers of what is drawn into; 2 to 7 the words
// that many times 3 (RGB 8/8/8: 2) behind the first one drawn, a colour buffer, or the depth
// (util.c rdkind); 8 the word that 0x8005's bits 11:6 name.  ge.u takes one of 0 to 7 if it can,
// and else 8.
static int rd_place(int q, int *from)
{
    int c = (int)(R.w8005 >> 6 & 63), at;
    *from = R.pbn;
    at = (q == 8 ? c : (int)(R.w8005 >> 12 & 63) + q * (R.ms8 ? 2 : 3)) - 4;
    if (q < 2 || q > 8 || (q < 8 && at + 4 == (int)(R.w8005 & 63))) return R.rbuf;
    int n = at;                                 // the last one that begins at the word or before it
    while (n > 0 && !(R.pbat >> n & 1)) n--;
    if (n <= 0 && q < 8) return R.rbuf;
    *from = n > 0 ? n : 0;
    return at != *from;                         // (past its first: its second colour buffer)
}

// ---- multisampling ----
// Multisampling (2026-12-07; docs/re-raster.md "Multisampling").  IRIX 6.2 offers multisample
// visuals with medium and large pixels (findvis at 640x480_60: 12-bit RGBA with 4 or 8 samples,
// RGB 8/8/8 with 4, 8 or 16), whose layouts (0x8005) have bits 11:6, c, where the samples' colours
// start, below bits 5:0, d, where their depths do (layout_ms): the displayable buffers and OpenGL's
// accumulation buffer are in words 4 to c - 1.  How many samples and of which colour: ms_layout.
// Live run vl4's three layouts, which the GEs' u.hi 44 words and their clears agree with: 0x4296
// (12-bit, 4 samples, words 10-21 and a 32-bit depth in 22-29), atlantis's 0x42A2 (12-bit, 8:
// 10-33, 34-49) and ideas_ogl's 0x4220 (8-bit, 16: 8-31 and a 24-bit depth in 32-55).  What the
// model does (Akeley's SIGGRAPH '93
// paper, sections 2.3, 2.4 and 4.3, CONFIRMED where it says so; the rest as labelled):
// - a clear (ms_fill) writes the displayable buffer it names and tags its pixels (their samples
//   are that colour: the paper's immediate resolution), every sample's depth as its depth words
//   say, and in an RGB 8/8/8 layout each sample's stencil bit;
// - a polygon under COVGCtl's polygon field 2 or 3 (u.hi 44's point- and area-sampled masks)
//   covers the samples whose positions (MaskSel1-4: ms_pos) are inside it, as a plain triangle's
//   pixel centre (ms_cover; the area-sampled mask, the paper's Schilling-like one, isn't
//   modelled: point-sampled too); a line or a point under its field 2 or 3 the samples inside its
//   rectangle or square (ms_edge); anything else (glyphs, smooth lines and points, images) every
//   sample of a pixel it draws (GUESS);
// - the multisample fragment operations (INFERRED 2026-12-07 by injection into ideas_ogl's state,
//   vl4's trace; the order GL's, SGIS_multisample's, GUESS for the RE): the samples ANDed with
//   the alpha-to-mask table's entry for the fragment's alpha (16 entries of 16 bits, entry e in
//   passthrough 0x4160 + (e >> 1), bits 16 (e & 1) + 15 .. 16 (e & 1): with OpenGL's
//   SAMPLE_ALPHA_TO_MASK_SGIS or IRIS GL's MSA_MASK and MSA_MASK_ONE entry e the low
//   floor(e N / 16) samples, entry 15 all N, else all ones; the entry alpha >> 8: GUESS, and the
//   paper's "pseudo-random masks" aren't modelled) and with the sample mask, four 16-bit masks in
//   0x4180's and 0x4181's halves, which hold round(value x 4 N) samples between them (ties up),
//   each its low samples, a mask's extra sample going to masks 1, 2 and 3 in turn, inverted whole,
//   all ones with the mask off (glSampleMaskSGIS, u.lo 97 {invert, value, 0}, under
//   SAMPLE_MASK_SGIS; IRIS GL's msmask, u.hi 44's word 3, negative inverted), mask (y & 1) << 1 |
//   (x & 1) for the pixel (GUESS: a 2 x 2 dither); a fragment left no sample does nothing; then,
//   with 0x418F bit 1 (SAMPLE_ALPHA_TO_ONE_SGIS, MSA_MASK_ONE; bit 0 is a texture's lack of alpha:
//   Tex noalpha), the fragment's alpha is 4095 for the alpha test, the blending and the write.
//   The GEs send all ones and bit 1 clear while GL's MULTISAMPLE_SGIS is off (which also puts every
//   sample at place 0, the pixel's middle: MaskSel1-4 0, saved in passthroughs 0x8010-0x8013) or
//   u.hi 44's word 0 is 0;
// - each covered sample is stencil- and depth-tested at its own depth, the depth plane at its
//   position (the paper: the depth at the centre-most sample and the X and Y slopes; CONFIRMED),
//   and takes the fragment's colour through blending, the logic op and the colour mask against
//   its own colour; the texture and the fog are the pixel centre's, and so are the colour and the
//   alpha of a pixel whose centre is inside the primitive, else they are a covered sample's
//   (colour_at: the paper);
// - if a sample changed, the samples' average (truncated, GUESS) goes into the draw bank's
//   displayable buffer at once (the paper: CONFIRMED), each one drawn into (draw_buf);
// - a tagged pixel's samples take its bank's colour before any of them changes (the paper: a
//   pixel a fragment covers whole and every depth test passes is written into the buffer alone
//   and tagged, its samples left; the model writes them, which is the same);
// - besides that tag of a pixel each sample has one of its own (glTagSampleBufferSGIX, IRIS GL's
//   gl_ms_init_pixels: u.lo 85 {7, 0, 0}; CONFIRMED from SGI's manual page, which gives it to the
//   RealityEngine, RealityEngine2 and VTX alone; the bits below).  The command sets every sample's and
//   leaves its depth and stencil.  While it is set a depth test against the sample passes whatever
//   the function; the stencil test is the usual one.  A colour written into the sample clears it, and
//   clearing the colour buffer clears every sample's.  The samples' average goes into the buffer only
//   when none of the pixel's samples has it set.  (What blending finds in such a sample SGI leaves
//   undefined: here its last colour.)
// RGB 8/8/8 samples keep 8 bits (the fragment's 12-bit colour >> 4, GUESS: no dither), their alpha
// 4095 (no alpha planes), their average x << 4 | x >> 4 in the 12-bit buffer.  The depth is 32 bits
// a sample in the model, a 24-bit clear's value its top 24 bits (a 24-bit sample's low 8 bits are
// kept: not modelled).  Word 1's low byte has the tags of samples 0-7 and word 63's those of 8-15,
// a bit each, 0 set (INFERRED 2026-12-22: ge.u's program for the tag command writes these two
// alone, word 63 with more than 8 samples only, their low bytes 0, where a clear writes 0xFF; which
// bit is which sample's, GUESS).  Not modelled: a 12-bit layout's stencil (not seen in any clear)
// and those words' high byte, 0x04 in both (the clip ID 1 in 15:10, GUESS: X writes the window's
// clip ID in bits 7:2 as for any window, and the model keeps that, not the fill's).

// The multisample layout into R.msn, R.ms8 and R.msfull (word: at each write of 0x8000 or 0x8005);
// R.msn 0 for any other layout.  0x8000's bits 17:16 name the samples, 1, 2 and 3 for 4, 8 and 16 and
// 0 for none, and 0x8005's bits 11:6, c, and 5:0, d, their colour words, c to d - 1: 3 a sample for
// 12-bit colour and 3 a two samples for RGB 8/8/8, which tells the two apart (CONFIRMED from ge.u's
// code: its multisample routine and its OpenGL configuration, in IRIX 5.3's, patch 918's, 6.2's and
// 6.5's; 0x8000's bits 23:21 name the format too, 4 to 7 for 12 bits).  Below c, from word 4 (more
// with aux planes): the colour buffers, 3 words each for 12-bit colour and 2 for RGB 8/8/8, one, or
// two double-buffered, three or four in stereo, and the auxiliary buffers; then OpenGL's
// accumulation buffer, a quarter of its bits in words, 3 for 12 bits or 6 for 24, or IRIS GL's
// single-sample depth and stencil (libgl.so's gl_imp_resolve).  Until 2026-12-22 the samples came
// from c and d alone, by a list of what c - 4 could be, which had no 18: four 12-bit buffers and a
// 24-bit accumulation buffer, the visual OpenGL Multipipe SDK's demos take, black in every frame.
static void ms_layout(void)
{
    R.msn = ms_samples(R.pt, &R.ms8);
    R.msfull = R.msn ? (1u << R.msn) - 1 : 0;
}
// Sample s's position: (*i, *j) eighths of a pixel from the pixel's middle in x and y, -4 to 3.
// CONFIRMED by injection (2026-12-07): u.hi 44 and u.hi 45 put sample s's six bits in MaskSel1-4
// (0x47, 0x4E, 0x52, 0x53) s >> 2, bits 6 (s & 3) + 5 to 6 (s & 3); IRIX 6.2's 4-sample pattern
// 0x2F, 0x19, 0x0D, 0x3B, every row and column of the grid once.  INFERRED (2026-12-20): bits 2:0
// and 5:3 two signed 3-bit offsets from the middle, x then y, as IRIS GL's centre point
// (MSS_CENTER_POINT, u.hi 44's coverage 2) and OpenGL's MULTISAMPLE_SGIS off send every place as
// 0, and SGIS_multisample has drawing with it off be drawing with one sample at the middle; read so,
// libGLcore's 4-sample pattern is the rotated grid (-1, -3), (1, 3), (-3, 1), (3, -1) / 8
// (docs/re-raster.md "Multisampling").  GUESS: x the column, y the row, each signed towards +x and
// +y.  (Until 2026-12-20 the places were the middles of an 8 x 8 grid's cells, (2 i + 1) / 16 of
// the pixel, place 0 near its corner: 2D drawn with multisampling off took the row and column
// past its edges, slivers of the font's neighbouring glyphs along a text's edge.)
static void ms_pos(int s, int *i, int *j)
{
    static const int mr[4] = {0x47, 0x4e, 0x52, 0x53};
    uint32_t v = (uint32_t)(REG(mr[s >> 2], 0) >> (6 * (s & 3))) & 63;
    *i = (int)((v & 7) ^ 4) - 4; *j = (int)(((v >> 3) & 7) ^ 4) - 4;
}

// A multisample layout's fill (2026-12-07; ms_fill's caller, fill, gives it the program before
// imp_size).  The entries' values come by the source lanes (INFERRED 2026-12-07 by injection,
// glClearColor, glClearDepth and glClearStencil into ideas_ogl's state, vl4's trace): op 3 writes a
// word whole, from an even source s Ps[31:24]:Ps[19:12], from an odd one P(s - 1)[7:0]:Ps[27:20]
// (a 12-bit buffer's three words from 0x8008-0x800A as fill_planes decodes a GL window's colour,
// word 1 and 63 0x04FF from 0x800E = 0x040FF000); op 4 its high byte and op 6 its low byte, from
// Ps[31:24] (even) or Ps[27:20] (odd), as the overlay clear's op 4 and 6 (fill).  So:
// - RGB 8/8/8: word 4 (buffer 0) or 6 (buffer 1) B in its high byte (op 4), the next word G:R;
//   glClearColor gives B = 0x8008[31:24], G = 0x8008[7:0], R = 0x8009[27:20] (CONFIRMED: red,
//   green and blue cleared alone); the stencil bits of samples 0-7 and 8-15 in words 4's and 6's
//   low bytes (op 6 from 0x800A, 0xFF for glClearStencil(1) and 0 for 0: INFERRED, ideas_ogl's
//   visual has one stencil bit; that each bit is a sample's, GUESS);
// - 12-bit: a buffer's three words as a single-sample layout's (fill_planes);
// - the depth: words d on, from sources 2, 3, 4 (24 bits) or 2, 3, 4, 5 (32 bits) in turn, each
//   group of three or four words two samples' depths interleaved by byte, the first sample's the
//   even bytes, most significant first (INFERRED: glClearDepth 1.0, 0.5 and 0.25 give 24-bit
//   0x7F8000, 0xFFC008 and 0xBFE00C, the top of OpenGL's 32-bit 0x7F800000; atlantis's 32-bit
//   clear 0x7FFFFFFF, IRIS GL's GD_ZMAX); the width told by the groups' sources, and with an
//   8-bit stencil the groups a word apart (two samples' stencils, which the depth's clear leaves);
// - words 1 and 63: the samples' tags in their low bytes (0xFF in a clear, 0 in the tag command's
//   fill: ms header), their high bytes not kept;
// - the samples' colour words (no clear writes them) aren't kept; the plane words 0, 2 and 3 and the
//   masked writes (ops 2, 5 and 7) not seen in a multisample layout (not modelled).
// The rectangle as fill_planes's: op 4's blocks from 0x4190, to the scissor's right edge.
static void ms_fill(uint32_t op, const uint32_t *hs, int nh, int64_t x0, int64_t x1, int64_t y0, int64_t y1)
{
    uint32_t w5 = PT(0x8005); int d = (int)(w5 & 63), N = R.msn, cw = R.ms8 ? 2 : 3;
    uint16_t wv[64], wm[64]; int8_t ws[64]; int mx = 0;
    memset(wv, 0, sizeof wv); memset(wm, 0, sizeof wm); memset(ws, -1, sizeof ws);
    for (int i = 0; i < nh; i++) {
        int o3 = (~hs[i] >> 12) & 7, wd = imp_word(hs[i]), s = ~hs[i] & 7, b = imp_block(hs[i]);
        if (wd > 63) continue;
        if (b > mx) mx = b;
        uint32_t P = PT(0x8008 + s), Pe = PT(0x8008 + (s & 6));
        uint16_t v16 = s & 1 ? (uint16_t)((Pe & 0xff) << 8 | (P >> 20 & 0xff)) : (uint16_t)((P >> 24) << 8 | (P >> 12 & 0xff));
        uint16_t v8 = s & 1 ? (uint16_t)(P >> 20 & 0xff) : (uint16_t)(P >> 24);
        if (o3 == 3) { wv[wd] = v16; wm[wd] = 0xffff; ws[wd] = (int8_t)s; }
        else if (o3 == 4) { wv[wd] = (uint16_t)((wv[wd] & 0xff) | v8 << 8); wm[wd] |= 0xff00; }
        else if (o3 == 6) { wv[wd] = (uint16_t)((wv[wd] & 0xff00) | v8); wm[wd] |= 0x00ff; }
    }
    // the colour buffers written (bit b: buffer b; two of the one, two or four: the model's)
    int bufs = 0;
    for (int b = 0; b < 2; b++) {
        int w0 = 4 + b * cw;
        if (w0 + cw > (int)((w5 >> 6) & 63)) break;
        if (R.ms8 ? (wm[w0] & 0xff00) | wm[w0 + 1] : wm[w0] | wm[w0 + 1] | wm[w0 + 2]) bufs |= 1 << b;
    }
    // the depth: from d, N / 2 groups of words written whole from sources 2 to 5 (32 bits) or 2, 3
    // and 4 (24) in turn, a group two samples' depths, one after another, or a word apart with an
    // 8-bit stencil (the word the depth's clear leaves, two samples' stencils: INFERRED from the
    // clears of R12 G12 B12 A12, Z32 and S8, 2026-12-20: 0x4296's words 22-25 and 27-30, 0x4365's
    // 37-40, 42-45, 47-50 and 52-55)
    int zb = 0, zs = 0;
    for (int bits = 32; bits >= 24 && !zb; bits -= 8)
        for (int gw = bits / 8, st = gw; st <= gw + 1 && !zb; st++) {
            int ok = 1;
            for (int g = 0; ok && g < N / 2; g++)
                for (int k = 0; ok && k < gw; k++) {
                    int w = d + g * st + k;
                    ok = w < 64 && wm[w] == 0xffff && ws[w] == 2 + k;
                }
            if (ok) { zb = bits; zs = st; }
        }
    int32_t zv[16];
    for (int g = 0; zb && g < N / 2; g++) {
        int gw = zb / 8, at = d + g * zs;               // (3 or 4 words: 6 or 8 bytes)
        uint32_t za = 0, zb2 = 0;
        for (int k = 0; k < gw; k++) {
            za = za << 8 | (uint32_t)(wv[at + k] >> 8); zb2 = zb2 << 8 | (uint32_t)(wv[at + k] & 0xff);
        }
        if (zb == 24) { za <<= 8; zb2 <<= 8; }
        zv[2 * g] = (int32_t)za; zv[2 * g + 1] = (int32_t)zb2;
    }
    // the stencil bits (RGB 8/8/8): sample s's in word 4 + 2 (s >> 3)'s bit s & 7
    int sw = R.ms8 && ((wm[4] | wm[6]) & 0xff);
    // the samples' tags: those written (tm), and of these the ones set (ts: the bits 0)
    uint32_t tm = ((wm[1] & 0xff) | (wm[63] & 0xffu) << 8) & R.msfull, ts = ~((wv[1] & 0xff) | (wv[63] & 0xffu) << 8) & tm;
    if (!bufs && !zb && !sw && !tm) return;
    ms_alloc();
    int64_t spans[2][2]; int ns = 1;
    spans[0][0] = x0; spans[0][1] = x1;
    if (op & 4) {                                       // (fill_planes's blocks)
        x0 = unx(PT(0x4190) & 0x1fff);
        int64_t n = BLK * (mx + 1); if (n > W) n = W;
        if (x0 + n <= W) { spans[0][0] = x0; spans[0][1] = x0 + n - 1; }
        else { spans[0][0] = x0; spans[0][1] = W - 1; spans[1][0] = 0; spans[1][1] = x0 + n - 1 - W; ns = 2; }
        int64_t xr = unx((REG(0x4d, SC4D) >> 12) & 0xfff);
        for (int s = 0; s < ns; s++) if (spans[s][1] > xr) spans[s][1] = xr;
    }
    for (int s = 0; s < ns; s++)
        for (int64_t y = y0 < 0 ? 0 : y0; y <= y1 && y < H; y++)
            for (int64_t x = spans[s][0] < 0 ? 0 : spans[s][0]; x <= spans[s][1] && x < W; x++) {
                int p = (int)((H - 1 - y) * W + x);
                if (clip_fail(p)) continue;
                for (int b = 0; b < 2; b++) {
                    if (!(bufs >> b & 1)) continue;
                    int q = p + b * NPIX, w0 = 4 + b * cw;
                    if (R.ms8) {                        // (B, then G:R, 8 bits each)
                        uint16_t W0 = (uint16_t)((R.l12[q][2] >> 4) << 8), W1 = (uint16_t)((R.l12[q][1] >> 4) << 8 | R.l12[q][0] >> 4);
                        W0 = (uint16_t)((W0 & ~wm[w0]) | (wv[w0] & wm[w0])); W1 = (uint16_t)((W1 & ~wm[w0 + 1]) | (wv[w0 + 1] & wm[w0 + 1]));
                        uint16_t c8b[3] = {(uint16_t)(W1 & 0xff), (uint16_t)(W1 >> 8), (uint16_t)(W0 >> 8)};
                        for (int k = 0; k < 3; k++) R.l12[q][k] = (uint16_t)(c8b[k] << 4 | c8b[k] >> 4);
                        R.al[q] = 4095;
                    } else {                            // (A B[11:8], B[7:0] G[11:4], G[3:0] R)
                        uint16_t *l = R.l12[q], A = R.al[q];
                        uint16_t W0 = (uint16_t)(A << 4 | l[2] >> 8), W1 = (uint16_t)((l[2] & 0xff) << 8 | l[1] >> 4),
                                 W2 = (uint16_t)((l[1] & 15) << 12 | l[0]);
                        W0 = (uint16_t)((W0 & ~wm[w0]) | (wv[w0] & wm[w0]));
                        W1 = (uint16_t)((W1 & ~wm[w0 + 1]) | (wv[w0 + 1] & wm[w0 + 1]));
                        W2 = (uint16_t)((W2 & ~wm[w0 + 2]) | (wv[w0 + 2] & wm[w0 + 2]));
                        l[0] = W2 & 0xfff; l[1] = (uint16_t)((W1 & 0xff) << 4 | W2 >> 12);
                        l[2] = (uint16_t)((W0 & 15) << 8 | W1 >> 8); R.al[q] = W0 >> 4;
                    }
                    R.ci[q] = -1; R.touched[q] = 1;
                }
                if (bufs) ms_retag(p);
                if (ts) ms_untag(p, R.rbuf);        // (GUESS: a read's, which names none for the draws)
                MS.stag[p] = (uint16_t)((MS.stag[p] & ~tm) | ts);
                if (zb) for (int k = 0; k < N; k++) MS.z[(size_t)k * NPIX + p] = zv[k];
                if (sw)
                    for (int k = 0; k < N; k++) {
                        int w = 4 + 2 * (k >> 3);
                        if (wm[w] & 0xff) MS.st[(size_t)k * NPIX + p] = (uint8_t)(wv[w] >> (k & 7) & 1);
                    }
            }
}

static int acc24_clear(const uint32_t *hs, int nh, uint32_t u[3]);
static int tc_mode(uint32_t k, int zread);
static void fill(void)
{
    uint32_t op = PT(0x4194);
    int64_t x0 = unx(PT(0x4190)), x1 = unx(PT(0x4192)), y0 = PT(0x4191), y1 = PT(0x4193);
    R.tcopy = 0;
    if (op & 8) {                               // (0xC-0xE: a read, GUESS - see the header): the
                                                // rectangle's pixels as they are now
        if (PTSET(0x4196) && PT(0x4196) == 1) {
            int vals = rdkind(R.pt);            // (the depth's or the stencil's values)
            int own = R.rbuf, from = 0;
            R.tcopy = 1; R.szread = vals == 1 && ~rd_prog(R.pt) & 3; R.tx0 = INT64_MIN;    // (tex_copy)
            R.tkind = R.tcpk; R.torg = R.tcpo; R.tend = R.tcpe; R.tcpk = 0;   // (what GE 0 told of it)
            R.trbuf = R.rbuf = rd_place((int)(~rd_prog(R.pt) & 15), &from);
            draw_to(from);
            R.tmode = tc_mode(R.tkind, R.szread);
            read_x(op, &x0, &x1);
            y0 = sx25(y0); y1 = sx25(y1);       // (INFERRED: GL's reads set y as a 25-bit field,
                                                // code 0x15, and bits 31:25 keep whatever the GEF
                                                // register held; the emulator's register differs
                                                // there, as it keeps MPG-side stores out of it.
                                                // Signed: a window's rows below the screen are
                                                // negative, newtoy's reads start at -1, 0x1FFFFFF,
                                                // and bits 24:12 of every read's y in its trace
                                                // are bit 11's sign; until 2026-12-01 bits 11:0,
                                                // which made that 4095: re-raster.md)
            R.sx0 = x0 < x1 ? x0 : x1; R.sx1 = x0 < x1 ? x1 : x0;
            R.sy0 = y0 < y1 ? y0 : y1; R.sy1 = y0 < y1 ? y1 : y0;
            free(R.snap);
            R.snap = malloc((size_t)(R.sx1 - R.sx0 + 1) * (size_t)(R.sy1 - R.sy0 + 1) * sizeof *R.snap);
            uint32_t w8005 = PT(0x8005);        // a raw read only as ReadDisplay's (snap_fields)
            R.ssrc = (!R.rdraw || (w8005 & 0xfff)) ? -1 : (int)((w8005 >> 12) & 0x3f);
            size_t i = 0;
            for (int64_t y = R.sy0; y <= R.sy1; y++)
                for (int64_t x = R.sx0; x <= R.sx1; x++, i++) {
                    pixel(x, y, &R.snap[i]);
                    int64_t p = (H - 1 - y) * W + x;
                    if (x >= 0 && x < W && y >= 0 && y < H) {
                        R.snap[i].pop = (uint8_t)plane_val((int)p);   // (a plane draw's copy's source)
                        R.snap[i].a = (uint16_t)((R.snap[i].ci >= 0) |   // (the window ID either
                                      R.pop[p] << 4 | R.wid[p] << 8);       // buffer's: the pixel's word 0)
                        for (int w = 0; w < 4; w++) R.snap[i].pw[w] = pw_get((int)p, w);   // (both
                        // buffers': the plane words are the pixel's)
                        memcpy(R.snap[i].c2[0], R.l12[p], sizeof R.snap[i].c2[0]);
                        memcpy(R.snap[i].c2[1], R.l12[p + NPIX], sizeof R.snap[i].c2[1]);
                        if (R.popw) {                  // a read under a plane draw's state: its
                            Snap *q = &R.snap[i];      // planes' value as an index (GUESS: IRIS
                            q->ci = q->pop;            // GL's lrectread in OVERDRAW, X's GetImage
                            q->l12[0] = q->pop; q->l12[1] = q->l12[2] = 0;   // of a popup or
                        }                                                    // overlay window)
                    }
                }
            R.rbuf = own;
            draw_to(R.pbn);
            if (R.snaplog) {                    // (a depth or stencil read's pixels are values
                uint64_t sum = 0; i = 0;        // in the CP's stream, and no host read takes
                for (int64_t y = R.sy0; y <= R.sy1; y++)     // them from here: 0, as raster.asm's
                    for (int64_t x = R.sx0; x <= R.sx1; x++, i++)   // snap_note makes them)
                        if (!vals && x >= 0 && x < W && y >= 0 && y < H) {
                            uint64_t f = snap_fields(&R.snap[i]);
                            sum += (f & 0xfff) + (f >> 12 & 0xfff) + (f >> 24 & 0xfff) + (f >> 36 & 0xfff);
                        }
                printf("snap %lld %lld %lld %lld %llu\n", (long long)R.sx0, (long long)R.sy0, (long long)R.sx1,
                       (long long)R.sy1, (unsigned long long)sum);
            }
        }
        return;
    }
    // A copy onto itself: op 0 under ge.u's in-place program (inplace), whose first pair reads a
    // stored pixel with nothing to combine it with, B = 001b (b the buffer), A a factor's 0x0C or
    // a register load's 8000 / 4000; no fill's program starts so (none in regress's streams)
    if (op == 0) {
        uint32_t w0 = ~PT(0x8040);
        uint32_t a0 = w0 >> 16;
        if ((w0 & 0xfff0) == 0x0010 && ((a0 & 0xff) == 0x0c || a0 == 0x8000 || a0 == 0x4000)) {
            inplace(unx(PT(0x4190) & 0x1fff), unx(PT(0x4192) & 0x1fff), y0, y1);
            return;
        }
    }
    uint32_t hs[128]; int nh = 0;               // the 0x8040 table, to its last entry
    for (uint32_t k = 0x8040; k < 0x8080; k++) {
        uint32_t hh[2] = {PT(k) >> 16, PT(k) & 0xffff};
        for (int j = 0; j < 2; j++) if (!nh || (hs[nh - 1] & 0x8000)) hs[nh++] = hh[j];
    }
    if (R.pbn) for (int i = 0; i < nh; i++)     // (a pixel buffer's words: a window's, pb_layout)
        if (imp_word(hs[i]) - R.pbn >= 4) hs[i] = ~((~hs[i] & 0xffff) - ((uint32_t)R.pbn << 3)) & 0xffff;
    R.facc24 = acc24_clear(hs, nh, R.fu24);     // (an accumulation buffer's clear)
    if (!R.facc24) {
        if (R.msn) { ms_fill(op, hs, nh, x0, x1, y0, y1); return; }   // (a multisample layout's: ms_fill)
        imp_size(hs, nh);                       // (medium and large pixels: the words held)
    }
    // A program none of whose entries writes (each of op 0 or 1, inverted bits 14:12) draws nothing
    // (INFERRED 2026-12-06: ge.u's copy onto itself under glDrawBuffer(NONE) is an op-0 rectangle
    // under 0x8040 = ~0x8000 alone, probe so2, where GL draws nothing; until then the model filled
    // it with 0x8008's colour.  No other fill in bt2's or qt3's traces has such a program.)
    {
        int writes = 0;
        for (int i = 0; i < nh; i++) if (((~hs[i] >> 12) & 7) >= 2) writes = 1;
        if (!writes) return;
    }
    // The words written, bit w word w (0-63: words past 15 with medium and large pixels, imp_size)
    uint64_t words = 0; int d = PT(0x8005) & 63;    // d: the depth's first word (see the header)
    R.fz = 0;
    for (int i = 0; i < nh; i++) if (((~hs[i] >> 12) & 7) == 3) {
        int wd = imp_word(hs[i]); uint32_t src = PT(0x8008 + (~hs[i] & 7));
        words |= 1ull << wd;
        if (wd == d) { R.fz |= 1; R.fz10 = src; }     // the depth, from its source registers
        if (wd == d + 1) { R.fz |= 2; R.fz11 = src; }
    }
    R.fs = 0; R.fsonly = nh > 0;                     // the stencil, word d + 2 (see the header)
    for (int i = 0; i < nh; i++) {
        int o3 = (~hs[i] >> 12) & 7, wd = imp_word(hs[i]);
        if (d >= 4 && wd == d + 2 && (o3 == 0 || o3 == 2 || o3 == 3 || o3 == 5)) {   // (d < 4: X's
            // 0x8005 = 0, no depth or stencil; its fills of word 2 are the underlay's and the
            // overlay's clip IDs, pw_get: not the stencil, which they had been taken for)
            if (!R.fs) R.fsrc = PT(0x8008 + (~hs[i] & 7));
            R.fs = 1;
        } else R.fsonly = 0;
    }
    if (R.fs && !R.fsonly) words &= ~(1ull << (d + 2));   // (R.fs: d + 2 is a word, at most 63)
    // A masked colour write (glClear under glColorMask; INFERRED 2026-12-04 by injection into gt3's
    // state, docs/re-raster.md "Masked writes"): a colour word's op-5 entry on source b, after an
    // op-2 entry of the same word on source a (ge.u's 2 a, 2 b, 7 a, 5 b), writes it as (stored &
    // ~M) | (V & M), M = a[31:24]:a[7:0] and V = a[19:12]:b[27:20], 16 bits (GUESS: the ops' roles;
    // the lanes are measured, and are the stencil clear's and X's window-ID fills' too).  Words 4-6
    // (7-9) are buffer 0's (1's) A, B, G, R, 12 bits each, from word 4's (7's) bit 15 down.
    R.fmw = 0;
    {
        uint64_t fv[2] = {0, 0}, fm[2] = {0, 0}; int sa[16];
        for (int k = 0; k < 16; k++) sa[k] = -1;
        for (int i = 0; i < nh; i++) {
            int o3 = (~hs[i] >> 12) & 7, wd = imp_word(hs[i]), sr = ~hs[i] & 7;
            if (wd < 4 || wd > 9) continue;
            if (o3 == 2 && sa[wd] < 0) sa[wd] = sr;
            if (o3 != 5 || sa[wd] < 0) continue;
            uint32_t a = PT(0x8008 + sa[wd]), b = PT(0x8008 + sr);
            uint64_t m16 = (uint64_t)((a >> 24 & 0xff) << 8 | (a & 0xff)), v16 = (uint64_t)((a >> 12 & 0xff) << 8 | (b >> 20 & 0xff));
            int bf = wd >= 7, j = wd - 4 - 3 * bf;
            fm[bf] |= m16 << 16 * (2 - j); fv[bf] |= v16 << 16 * (2 - j); R.fmw |= 1 << wd;
        }
        int bf = (R.fmw & 0x70) ? 0 : 1;
        for (int k = 0; k < 4; k++) { R.fmc[k] = (int64_t)(fv[bf] >> 12 * k & 0xfff); R.fmm[k] = (int64_t)(fm[bf] >> 12 * k & 0xfff); }
    }
    // the accumulation buffer: the words from the colour buffers' end (10) to the depth (acc_op;
    // GUESS: two colour buffers, as every program with one so far), past word 15 too with medium and
    // large pixels (since 2026-12-07: vl3's 0x4410, words 13-15; there words 10-12 are an aux
    // buffer, which isn't modelled); a multisample layout's words there are its samples' (not
    // modelled: layout_ms)
    R.facc = d > 10 && !layout_ms() && (words & ((1ull << d) - 1) & ~0x3ffull) != 0;
    if (R.fz && !(words & ~(3ull << d))) words = 0;    // (the depth alone: no colour, no window IDs)
    R.fnocol = (R.fz || R.facc) && !(words & 0x3f1) && !R.fmw;
    // The plane words 0-3 (pw_get: the window ID, the overlay display ID, the popup planes, the clip
    // IDs, the underlay and the overlay; INFERRED 2026-12-06 by injection, docs/re-raster.md
    // "Overlay, underlay and popup planes").  On each word: op-2 entries load the sources a (the
    // first) and b (the second), and its op-5 entry writes it as (word & ~M) | (V & M), M =
    // a[31:24]:a[7:0] and V = a[19:12]:b[27:20], the masked colour writes' lanes (below; X's fills
    // are 2 a, 2 b, 5 a, 7 b, or 7 a, 5 b: X's overlay display ID 2 is 0x8008 = 7, 0x8009 = 2 << 20,
    // b's).  With one op-2 entry, the high byte alone (GUESS: ge.u's overlay clear, 2 a, 4, 5 a,
    // has a = 0x01000000 | (index != 0) << 12 | index, whose low byte would else set the overlay
    // display ID's bits under the index to 0, and a window cleared in colour 3 would lose its
    // overlay; IRIS GL's and X's clears to 0 can't tell).  Op 4 and op 6 on word 3 write its
    // high and low byte (the overlay's banks 0 and 1) from the source's bits 27:20 (the overlay
    // clear's 0x8009 = index << 20); op 3 writes a word whole from its source, V's lanes (GUESS: the
    // PROM's and X's clears of every word, whose sources are 0).  X's window-ID fills (word 0, mask
    // 0xF8, the ID in 0x8009 bits 27:23) and clip-ID fills (word 1, 0xFC, 27:22) are these; until
    // 2026-12-06 they were matched alone, and every fill of words 0-3 but the clip IDs' cleared the
    // popup planes (GUESS, from 4Dwm's menus), where now only those that write them do (X's E6
    // 0xF8: its menus' rectangles going away).  (INFERRED 2026-11-06: X's clip-ID fills leave the
    // popup planes alone.  X rewrites a GL window's clip IDs just after drawing a menu over it, and
    // clearing them there left only the row it redrew: gr_osview's window menu, Move alone.)
    R.fpw = 0;
    {
        int sa[4] = {-1, -1, -1, -1}, sb[4] = {-1, -1, -1, -1}, op5[4] = {0, 0, 0, 0};
        for (int i = 0; i < nh; i++) {
            int o3 = (~hs[i] >> 12) & 7, wd = imp_word(hs[i]), sr = ~hs[i] & 7;
            if (wd > 3) continue;
            uint32_t src = PT(0x8008 + sr);
            if (o3 == 2) { if (sa[wd] < 0) sa[wd] = sr; else if (sb[wd] < 0) sb[wd] = sr; }
            else if (o3 == 5) op5[wd] = 1;
            else if (o3 == 3) {
                R.fpw |= 1 << wd; R.fpm[wd] = 0xffff;
                R.fpv[wd] = (uint16_t)((src >> 12 & 0xff) << 8 | (src >> 20 & 0xff));
            } else if ((o3 == 4 || o3 == 6) && wd == 3) {
                uint16_t m = o3 == 4 ? 0xff00 : 0x00ff, v = (uint16_t)((src >> 20 & 0xff) * 0x101);
                if (!(R.fpw & 8)) { R.fpm[3] = 0; R.fpv[3] = 0; }
                R.fpw |= 8; R.fpm[3] |= m; R.fpv[3] = (uint16_t)((R.fpv[3] & ~m) | (v & m));
            }
        }
        for (int w = 0; w < 4; w++) {
            if (!op5[w] || sa[w] < 0) continue;
            uint32_t a = PT(0x8008 + sa[w]);
            uint16_t m = (uint16_t)((a >> 24) << 8), v = (uint16_t)((a >> 12 & 0xff) << 8);
            if (sb[w] >= 0) { uint32_t b = PT(0x8008 + sb[w]); m |= (uint16_t)(a & 0xff); v |= (uint16_t)(b >> 20 & 0xff); }
            if (!(R.fpw >> w & 1)) { R.fpm[w] = 0; R.fpv[w] = 0; }
            R.fpw |= 1 << w; R.fpm[w] |= m; R.fpv[w] = (uint16_t)((R.fpv[w] & ~m) | (v & m));
        }
    }
    // The colour buffers: word 0 (every word) both; words 7-9 buffer 1, with 4-6 too both; else
    // buffer 0.  INFERRED 2026-11-08: skyfly's first clear of its full-screen window lists words
    // 4-9 (0x3F0, its clip ID); taken as buffer 0 alone, its margin, which it never draws again,
    // kept the covered windows' old pixels in buffer 1 and showed them on every other swap.
    // Words 7-9 are buffer 1's only below the depth's first word d: ogl's colour-index window
    // (gt5, single-buffered) has 0x8005 = 0x41C7, d = 7, and its clears write words 4-8, the
    // depth's two among them, so a pixel there has no buffer 1 (INFERRED 2026-12-05: until then
    // both models wrote its clears' colour into a second buffer too, ci_logicop's 4,096 pixels)
    uint64_t cw = (d >= 4 && d < 10) ? words & ((1ull << d) - 1) : words;
    R.wbuf = (words & 1) ? 2 : (cw & 0x380) ? ((cw & 0x70) ? 2 : 1) : 0;
    if (R.fmw) R.wbuf = (R.fmw & 0x380) ? ((R.fmw & 0x70) ? 2 : 1) : 0;   // (the masked words' buffers)
    // a 24-bit accumulation buffer's clear writes its six words and nothing else (acc24_clear)
    if (R.facc24) { R.facc = 0; R.fz = 0; R.fs = R.fsonly = 0; R.fnocol = 1; R.fmw = 0; R.fpw = 0; }
    // the plane words and nothing else: no colour, depth, stencil or accumulator word (gfx/raster.asm
    // td_fill's fponly)
    R.fponly = R.fpw && !(words & ~(uint64_t)0xf) && !R.fmw && !R.fs && !R.fz && !R.facc24;
    fill_planes(op, hs, nh, x0, x1, y0, y1);
    R.wbuf = R.dbuf; R.fz = 0; R.fnocol = 0; R.fs = R.fsonly = 0; R.fpw = 0; R.fponly = 0; R.fmw = 0; R.facc24 = 0;
}

// ---- the edge-function primitives and glyphs ----
typedef struct { int on, sf, df, eq; int64_t k[4]; } Blend;   // (blending, below: smooth lines blend)
static int blend_state(Blend *b);
static int logic_op(void);
static int imp_prog(int e[128]);
static void blend_px(const Blend *b, int64_t s[4], const int64_t d[4]);
typedef struct { int64_t e[4]; int64_t sl[3][2]; } Edges;   // sl: (dE/dx, dE/dy)
static void edges(Edges *E)
{
    static const int er[4] = {0x0c, 0x0f, 0x12, 0x40}, sr[3] = {0x0d, 0x10, 0x13};
    for (int i = 0; i < 4; i++) E->e[i] = sxb(REG(er[i], 0), 34);
    for (int i = 0; i < 3; i++) { uint64_t v = REG(sr[i], 0); E->sl[i][0] = sxb(v & 0x1ffffff, 25); E->sl[i][1] = sxb((v >> 25) & 0x7fffff, 23); }
}
static void span(const Edges *E, int64_t dy, int64_t n, int64_t *plo, int64_t *phi)
{
    int64_t lo = 0, hi = n;
    for (int band = 0; band < 2; band++) {
        int64_t a0, b0, a1, b1;
        if (!band) { a0 = E->e[0] + E->sl[0][1] * dy; b0 = E->sl[0][0]; a1 = E->e[1] + E->sl[1][1] * dy; b1 = E->sl[1][0]; }
        else { a0 = E->e[2] + E->sl[2][1] * dy; b0 = E->sl[2][0]; a1 = E->e[2] + E->e[3] + E->sl[2][1] * dy; b1 = E->sl[2][0]; }
        if (b0 == 0 || b1 == 0) {
            if ((a0 >= 0) == (a1 >= 0)) { *plo = 0; *phi = -1; return; }
            continue;
        }
        double qa = (double)(-a0) / (double)b0, qb = (double)(-a1) / (double)b1;
        if (b0 > 0) {                           // E >= 0 from dx = ceil(-a/b) on
            int64_t A = (int64_t)ceil(qa), B = (int64_t)ceil(qb);
            int64_t mn = A < B ? A : B, mx = A < B ? B : A;
            if (mn > lo) lo = mn; if (mx - 1 < hi) hi = mx - 1;
        } else {                                // E >= 0 up to dx = floor(-a/b)
            int64_t A = (int64_t)floor(qa), B = (int64_t)floor(qb);
            int64_t mn = A < B ? A : B, mx = A < B ? B : A;
            if (mn + 1 > lo) lo = mn + 1; if (mx < hi) hi = mx;
        }
    }
    *plo = lo; *phi = hi;
}
static void flat_colour(int64_t c[3], int *ci)   // the 12-bit integer part of each field (23 bits,
{                                                // 10 of them fraction)
    for (int k = 0; k < 3; k++) { int64_t v = R.col[k] >> 10; c[k] = v < 0 ? 0 : v > 4095 ? 4095 : v; }
    *ci = ci_mode() ? (int)((R.col[0] >> 10) & 0xfff) : -1;
}
static void scissor(int64_t *cy0, int64_t *cy1, int64_t *cx0, int64_t *cx1)
{                                               // 0x45 = ymin << 11 | ymax, 0x4D = xmax << 12 | xmin
    uint64_t s_y = REG(0x45, SC45), s_x = REG(0x4d, SC4D);
    *cy0 = (s_y >> 11) & 0x7ff; *cy1 = s_y & 0x7ff;
    *cx0 = unx(s_x & 0xfff); *cx1 = unx((s_x >> 12) & 0xfff);
}

// The colour planes' registers, R, G, B, A: the x step, the row step, the start (poly, prim)
static const int shr[4][3] = {{0x15, 0x16, 0x17}, {0x18, 0x19, 0x1a}, {0x1b, 0x1c, 0x1d}, {0x1e, 0x1f, 0x20}};
// A plane's value at a pixel: wrapped to 25 bits, read signed, >> 12, clamped to 0 .. 4095 (poly's);
// *raw the value before the clamp (a colour index takes its low 12 bits)
static int64_t plane12(int64_t s, int64_t *raw)
{
    int64_t v = ((s & 0x1ffffff) ^ 0x1000000) - 0x1000000;
    if (raw) *raw = v;
    int64_t q = v >> 12;
    return q < 0 ? 0 : q > 4095 ? 4095 : q;
}


static void glyph(uint64_t w);              // (after the fragment stage: its fragments are prim's)

// ---- triangles ----
static int poly_triangle(uint64_t w, double tri[3][2])
{
    int64_t y0 = sy(w), x0 = unx(w & 0x1fff); double yc = (double)y0 + 0.5;
    int64_t sl[3][2]; static const int sr[3] = {0x0d, 0x10, 0x13};
    for (int i = 0; i < 3; i++) { uint64_t v = REG(sr[i], 0); sl[i][0] = sxb(v & 0x1ffffff, 25); sl[i][1] = sxb((v >> 25) & 0x7fffff, 23); }
    int64_t V0 = sxb(REG(0x0f, 0), 34), V1 = sxb(REG(0x12, 0), 34);
    int64_t cy0, cy1, cx0, cx1; scissor(&cy0, &cy1, &cx0, &cx1);
    // An edge's slopes can come scaled by 16 or 1/16 (INFERRED from backtrace's fans past its
    // window's left edge and buttonfly's, whose edges close only as e1 = e2 + e3 / 16, e1 = (e2 +
    // e3) / 16, e1 = e2 + 16 e3 ...; the edge functions are scaled alike, so the signs the raster
    // tests don't change, but the vertices rebuilt from the edges need the true lengths): the
    // factors g / 16 (g = 1, 16 or 256 per edge) whose edges close, g1 e1 = g2 e2 + g3 e3, all
    // 16 first (the ordinary triangle); where they leave the size open the start vertex decides.
    static const int gs[3] = {16, 1, 256};
    int ms[27][3], nm = 0;
    for (int k = 0; k < 27; k++) {
        int g1 = gs[k % 3], g2 = gs[k / 3 % 3], g3 = gs[k / 9];
        if (k && g1 == g2 && g2 == g3) continue;      // (the same shape as all 16)
        if (g1 * sl[0][0] == g2 * sl[1][0] + g3 * sl[2][0] && g1 * sl[0][1] == g2 * sl[1][1] + g3 * sl[2][1])
            { ms[nm][0] = g1; ms[nm][1] = g2; ms[nm][2] = g3; nm++; }
    }
    if (!nm) { ms[0][0] = ms[0][1] = ms[0][2] = 16; nm = 1; }   // (no closure: as the slopes are)
    int found = 0;
    for (int mi = 0; mi < nm; mi++)
    for (int kind = 0; kind < 2; kind++)               // A, B: which short edge comes first from P
        for (int fyi = 0; fyi < 2; fyi++) {
            int fy = fyi ? -1 : 1;
            int right = (kind == 0) == (fy < 0);
            if ((x0 & 1) != (right ? 0 : 1)) continue;
            double e[3][2];
            for (int i = 0; i < 3; i++) {
                e[i][0] = (double)sl[i][1] / 1024 * ms[mi][i] / 16;
                e[i][1] = (double)(fy * sl[i][0]) / 1024 * ms[mi][i] / 16;
            }
            double P[2] = {0.0, 0.0}, *Rv = e[0], *Q = kind == 0 ? e[1] : e[2];
            double *S = fy > 0 ? Rv : P, *Y1 = kind == 0 ? P : Rv;
            int sg = kind == 0 ? 1 : -1, c = right ? 1 : -1;
            double xc = (double)x0 + 0.5;
            // the edge values at (x0 + 0.5, yc) are linear in the triangle's position (tx, ty):
            // c a tx + sg b ty = k for E2 (through Y1) and E3 (through Q)
            int64_t a2 = sl[1][0], b2 = sl[1][1], a3 = sl[2][0], b3 = sl[2][1];
            double k0 = (double)(sg * b2) * (yc - Y1[1]) + (double)(c * a2) * (xc - Y1[0]) - (double)V0;
            double k1 = (double)(sg * b3) * (yc - Q[1]) + (double)(c * a3) * (xc - Q[0]) - (double)V1;
            int64_t det = c * a2 * sg * b3 - sg * b2 * c * a3;
            if (det == 0) continue;
            double tx = (k0 * sg * (double)b3 - (double)(sg * b2) * k1) / (double)det;
            double ty = ((double)(c * a2) * k1 - (double)(c * a3) * k0) / (double)det;
            // (a start vertex outside the window: the GE starts at the window's edge instead,
            // INFERRED: backtrace's floor past its window's right and bottom edges starts at
            // column 1039 / row 112, ideas' tubes past the top at row 911 (x0's parity kept, x0
            // the vertex's when only the row is clipped).  The raster knows the window only as
            // the scissor, which is the window (ideas: 240..1039 x 112..911) or one pixel inside
            // it (backtrace's OpenGL: 241..1038 x 113..875), so the edge and one past it are
            // both taken.  Undecoded, these triangles were dropped: backtrace's black floor
            // edges (Ty spotted the pattern), most of ideas' 17,539 undecodable XY_Polys)
            double sxv = S[0] + tx, syv = S[1] + ty;
            int clipx = (sxv > (double)cx1 + 1.5 && x0 >= cx1 && x0 <= cx1 + 1)
                     || (sxv < (double)cx0 - 0.5 && x0 >= cx0 - 1 && x0 <= cx0);
            int clipy = (syv - 0.5 < (double)cy0 - 1.0 && y0 >= cy0 - 1 && y0 <= cy0)
                     || (syv - 0.5 > (double)cy1 + 1.0 && y0 >= cy1 && y0 <= cy1 + 1);
            int oky = fabs(syv - 0.5 - (double)y0) < 1.0;
            double dx_ = sxv - (double)x0;
            int okx = -0.5 <= dx_ && dx_ <= 1.5;
            if (!(oky || clipy) || !(okx || clipx)) continue;
            int exact = oky && okx;             // (an exact start beats a clipped one: X's icon
            if (!exact && found == 2) continue; // labels have both, the clipped one wrong)
            // a clipped start must lie within the triangle's box, 1.5 pixels around (backtrace's
            // floor below its window: both arrangements of one quad's half start at the window's
            // edge, and the last that fit lay wholly below it, a hole in the floor)
            if (!exact) {
                double *vv[3] = {P, Q, Rv}, lo[2] = {1e300, 1e300}, hi[2] = {-1e300, -1e300};
                for (int i = 0; i < 3; i++) for (int j = 0; j < 2; j++) {
                    double v = vv[i][j] + (j ? ty : tx);
                    if (v < lo[j]) lo[j] = v;
                    if (v > hi[j]) hi[j] = v;
                }
                double px = (double)x0 + 0.5, py = (double)y0 + 0.5;
                if (px < lo[0] - 1.5 || px > hi[0] + 1.5 || py < lo[1] - 1.5 || py > hi[1] + 1.5) continue;
            }
            double *vs[3] = {P, Q, Rv};
            for (int i = 0; i < 3; i++) { tri[i][0] = vs[i][0] + tx; tri[i][1] = vs[i][1] + ty; }
            R.sg = sg; R.c = c; found = exact ? 2 : 1;
        }
    return found != 0;
}

// The fill: a triangle's pixels come from its edge functions, as the raster walks them (FITTED
// 2026-11-02).  No vertices are needed: in the scan's own steps from the start pixel, nx = c (x -
// x0) and ny = sg (y - y0), each edge function is E = V + a nx + b ny (V the value at the start
// pixel, 0x0C / 0x0F / 0x12; a and b its slope register's 24:0 and 47:25, as poly_triangle reads
// them; an edge's x16 scale is the same on V, a and b, so its sign and its line hold).  FITTED on
// run 3's 160,000 triangles that poly_triangle decodes: c is +1 for an even x0 (exact, as above);
// sg is the sign of E1's b (97.5%; E1 is the long edge the start lies on, so the rows walk into
// the triangle; no triangle there has b = 0); inside is sg E1 > 0, sg E2 < 0, sg E3 < 0.  On
// 3,000 of them this covers the vertex fill's pixels to 95 in 1.67 million, all beside an edge,
// where the vertices rebuilt in doubles were the approximate ones.  A pixel centre on an edge (E =
// 0) is inside when the edge's inward gradient on the screen (t E's, t the sign above) points to
// -x, or straight down when level: the vertex fill's top-left rule, so of two triangles sharing an
// edge exactly one takes it (without it ideas3 and bt2 cracked along shared edges: a diagonal
// line of 8 holes, single dark pixels inside surfaces).  The corpus screens then moved by 0 to 8
// pixels, each a hole or stray pixel of the vertex fill's gone.  A vertex fill from
// poly_triangle drops the triangles it can't rebuild:
// flight's sky and near ground, huge and clipped on two of the viewport's edges, their starts at
// its corners (demos.md issue 7).  The rows: the lines' pairwise crossings are the vertices
// (exact whatever the x16 scales), widened by a row and clipped to the scissor; each edge bounds a
// row's nx on one side, so a row is one span (floor divisions, exact).  The tie rule is the
// vertex fill's (GUESS that the hardware's is the same; the screens say it is watertight).
typedef struct { int64_t V[3], a[3], b[3], x0, y0; int sg, c; } TriEdges;
static int tri_setup(uint64_t w, TriEdges *h)
{
    static const int er[3] = {0x0c, 0x0f, 0x12}, sr[3] = {0x0d, 0x10, 0x13};
    for (int i = 0; i < 3; i++) {
        uint64_t v = REG(sr[i], 0);
        h->a[i] = sxb(v & 0x1ffffff, 25); h->b[i] = sxb((v >> 25) & 0x7fffff, 23);
        h->V[i] = sxb(REG(er[i], 0), 34);
    }
    // E1 with no row step is no guide to the rows, but a first edge with no steps at all is: all
    // three constant, E1 > 0 and E2, E3 < 0, put every pixel inside, the scissor and the clip IDs
    // bounding them.  ge.u clears that way a window cut into more than 12 rectangles (its clear's
    // check: 0918 ge.u 0xFFE85460, primary 0xFFE843A0; 15 marks "too many to list"): CPU Eater's
    // root window under the toolchest, panels and icons (INFERRED 2026-11-12, re-raster.md "Clears
    // of a cut-up window").  The rows then go E1's way.
    if (!h->b[0] && (h->a[0] || !h->V[0])) return 0;   // (no row direction: nothing to go on)
    h->x0 = unx(w & 0x1fff); h->y0 = sy(w);
    h->c = (h->x0 & 1) ? -1 : 1;
    h->sg = h->b[0] ? (h->b[0] > 0 ? 1 : -1) : (h->V[0] > 0 ? 1 : -1);
    return 1;
}

// A raw write of the depth (INFERRED 2026-11-12 by injection: CPU Eater's clears under ge.u's
// many-rectangle path): 0x8000 bit 21 with 0x8005's word field (bits 17:12, as a raw read's; 15:12
// until 2026-12-07, which held every small pixel's words) on the depth's first word d (its bits
// 5:0).  The triangle's channel planes then carry a 32-bit value D,
// not colour: A's start (0x20 bits 47:25) bits 21:8 = D 31:18, B's (0x1D) bits 19:10 = D 17:8, G's
// (0x1A) bits 21:14 = D 7:0; R's is 0 (clears of 0x80001000, 0x11223344, 0xA5C3E19F and 0 all
// decode).  Every pixel it covers gets depth D: no compare, no colour.  GUESS: the masks ge.u sets
// with it (0x800E = all bits, 0x800F = 0: word d only?) aren't modelled, the whole depth is
// written.  -> 1 and *d = D for one.
static int raw_depth(int64_t *d)
{
    uint32_t w5 = PT(0x8005), wd = (w5 >> 12) & 63;
    if (!(PT(0x8000) & 0x200000) || !wd || wd != (w5 & 63)) return 0;
    uint64_t a = (REG(0x20, 0) >> 25) & 0x7fffff, b = (REG(0x1d, 0) >> 25) & 0x7fffff, g = (REG(0x1a, 0) >> 25) & 0x7fffff;
    *d = (int32_t)(uint32_t)(((a >> 8) & 0x3fff) << 18 | ((b >> 10) & 0x3ff) << 8 | ((g >> 14) & 0xff));
    return 1;
}
static void tri_rows(const TriEdges *h, int64_t *ylo, int64_t *yhi)  // narrows the scissor's rows
{
    double mn = 1e300, mx = -1e300;
    for (int i = 0; i < 3; i++) {               // edges i, j in screen steps: A dx + B dy = -V
        int j = (i + 1) % 3;
        double Ai = (double)(h->c * h->a[i]), Bi = (double)(h->sg * h->b[i]);
        double Aj = (double)(h->c * h->a[j]), Bj = (double)(h->sg * h->b[j]);
        double det = Ai * Bj - Aj * Bi;
        if (det == 0) return;                   // (parallel edges: the scissor's rows)
        double dy = (Aj * (double)h->V[i] - Ai * (double)h->V[j]) / det;
        if (dy < mn) mn = dy;
        if (dy > mx) mx = dy;
    }
    if (mn > 1e7 || mx < -1e7) { *ylo = 1; *yhi = 0; return; }   // (wholly off any screen)
    int64_t lo = h->y0 + (int64_t)floor(fmax(mn, -1e7)) - 1, hi = h->y0 + (int64_t)ceil(fmin(mx, 1e7)) + 1;
    if (lo > *ylo) *ylo = lo;
    if (hi < *yhi) *yhi = hi;
}
static int64_t fdiv(int64_t a, int64_t b) { int64_t q = a / b; return (a % b && (a < 0) != (b < 0)) ? q - 1 : q; }
static int tri_span(const TriEdges *h, int64_t y, int64_t xl, int64_t xh, int64_t *xa, int64_t *xb)
{
    int64_t ny = h->sg * (y - h->y0);
    int64_t lo = h->c > 0 ? xl - h->x0 : h->x0 - xh, hi = h->c > 0 ? xh - h->x0 : h->x0 - xl;   // nx
    for (int i = 0; i < 3 && lo <= hi; i++) {
        int t = i == 0 ? h->sg : -h->sg;        // t (V + b ny + a nx) > 0, or = 0 on a tie edge
        int64_t B = t * (h->V[i] + h->b[i] * ny), A = t * h->a[i];
        int64_t gx = h->c * A, gy = h->sg * t * h->b[i];   // (t E's gradient on the screen)
        int tie = gx < 0 || (gx == 0 && gy < 0);
        if (A > 0) { int64_t m = tie ? -fdiv(B, A) : fdiv(-B, A) + 1; if (m > lo) lo = m; }
        else if (A < 0) { int64_t m = tie ? fdiv(B, -A) : -fdiv(-B, -A) - 1; if (m < hi) hi = m; }
        else if (tie ? B < 0 : B <= 0) return 0;
    }
    if (lo > hi) return 0;
    *xa = h->c > 0 ? h->x0 + lo : h->x0 - hi; *xb = h->c > 0 ? h->x0 + hi : h->x0 - lo;
    return 1;
}

// A triangle's edges at pixel (x, y), for its samples (tri_cover, ms_cover): each edge's 16 t E at
// the pixel's middle, mid, its steps gx and gy a sixteenth of a pixel (tri_cover's) and its tie
// rule.  cover_setup -> 0 when no sample can be inside (the edges' extremes over the box -8/16 ..
// 7/16 of a pixel from the middle in x and y, which holds both tri_cover's cells and ms_cover's
// places), 2 when every one is, else 1
typedef struct { int64_t mid[3], gx[3], gy[3]; int tie[3]; } Cover;
static int cover_setup(const TriEdges *h, int64_t x, int64_t y, Cover *cv)
{
    int64_t nx = h->c * (x - h->x0), ny = h->sg * (y - h->y0), *mid = cv->mid, *gx = cv->gx, *gy = cv->gy;
    int *tie = cv->tie, all = 1;
    for (int k = 0; k < 3; k++) {
        int64_t t = k == 0 ? h->sg : -h->sg;
        gx[k] = h->c * t * h->a[k]; gy[k] = h->sg * t * h->b[k];
        tie[k] = gx[k] < 0 || (gx[k] == 0 && gy[k] < 0);
        mid[k] = 16 * t * (h->V[k] + h->a[k] * nx + h->b[k] * ny);
        int64_t hi = mid[k] + (gx[k] > 0 ? 7 * gx[k] : -8 * gx[k]) + (gy[k] > 0 ? 7 * gy[k] : -8 * gy[k]);
        int64_t lo = mid[k] + (gx[k] < 0 ? 7 * gx[k] : -8 * gx[k]) + (gy[k] < 0 ? 7 * gy[k] : -8 * gy[k]);
        if (tie[k] ? hi < 0 : hi <= 0) return 0;        // (the box's extremes: none in, or all)
        all &= tie[k] ? lo >= 0 : lo > 0;
    }
    return all ? 2 : 1;
}
static int cover_in(const Cover *cv, int ox, int oy)     // the sample ox, oy sixteenths of a pixel
{                                                        // from the middle inside every edge
    int in = 1;
    for (int k = 0; k < 3 && in; k++) {
        int64_t v = cv->mid[k] + cv->gx[k] * ox + cv->gy[k] * oy;
        in = cv->tie[k] ? v >= 0 : v > 0;
    }
    return in;
}

// Where a fragment takes its colour and its alpha, when it covers its pixel in part: at the pixel's
// middle if that is inside the primitive, else at a covered sample near the middle of the part it
// covers.  So a plane is never read outside its primitive, where it can pass 4095 and wrap (plane12):
// taken at the middle always, as until 2026-12-27, it drew yellow and black hairlines along the
// brightest edges.  The depth, the texture and the fog are the middle's whatever is covered.
// CONFIRMED from Akeley's paper (section 2.4) for a triangle's colour, its depth and its texture.
// INFERRED: the alpha goes with the colour (SGI's patent US 5,684,939, filed that year, takes red,
// green, blue and alpha at the centroid of the part covered and the depth at the pixel's own point),
// and the middle is the paper's centre-most sample (ms_pos: place 0).  GUESS: which sample is near the
// centroid (of the mask's own, a multisample layout's 4, 8 or 16 or a smooth polygon's 64, the one
// nearest the mean of the covered ones, the first of equals), and a multisample line or point as a
// triangle.  A smooth line or point has no such mask: the middle's (CONFIRMED for lines by SGI's frame
// ppep, their last pixels included).
// m the covered samples of n, bit s sample s, pl their places in sixteenths of a pixel from the
// middle, which is outside: -> at, the place taken
static void colour_at(uint64_t m, int n, const int (*pl)[2], int at[2])
{
    int c = 0, x = 0, y = 0, best = INT_MAX;
    for (int s = 0; s < n; s++) if (m >> s & 1) { c++; x += pl[s][0]; y += pl[s][1]; }
    for (int s = 0; s < n; s++) {
        int dx = c * pl[s][0] - x, dy = c * pl[s][1] - y, d = dx * dx + dy * dy;   // (c times as far)
        if ((m >> s & 1) && d < best) { best = d; at[0] = pl[s][0]; at[1] = pl[s][1]; }
    }
}

// A smooth polygon (polysmooth, OpenGL's POLYGON_SMOOTH; docs/re-raster.md "Antialiasing"): COVGCtl
// (0x46) bits 5:4 = 1.  CONFIRMED by injection (ep4 and bt2, 2026-12-01): ge.u sends the plain
// triangle's edges scaled so that each one's larger slope part is 1 (E then the distance along x or
// y), from a start pixel up to two pixels further out, nothing else changed; PYSM_SHRINK sends what
// PYSM_ON does, and OpenGL's hint changes nothing.  CONFIRMED from Akeley's paper (section 3.1): a
// polygon's coverage is the count of 1s in the full 8 x 8 coverage mask, and it scales the fragment's
// alpha (0 to 1); fragments are made for the pixels the polygon covers in part as well as whole.
// GUESS: the mask point-sampled (the paper's default mask for multisampling: a sample is in when
// its location is inside, a tie as a plain triangle's pixel centre), its 64 locations the middles of
// the grid's cells ((2 i + 1) / 16 of the pixel, i and j 0..7), a fragment only where the count isn't
// 0.  -> the count at pixel (x, y), and at, the colour's place (colour_at).  16 t E at sample (i, j) is
// 16 t E at the middle + gx (2 i - 7) + gy (2 j - 7), with t, gx and gy as tri_span's.
static int tri_cover(const TriEdges *h, int64_t x, int64_t y, int at[2])
{
    Cover cv; int r = cover_setup(h, x, y, &cv), n = 0, pl[64][2];
    uint64_t m = 0;
    at[0] = at[1] = 0;
    if (r != 1) return r ? 64 : 0;
    for (int s = 0; s < 64; s++) {
        pl[s][0] = 2 * (s & 7) - 7; pl[s][1] = 2 * (s >> 3) - 7;
        if (cover_in(&cv, pl[s][0], pl[s][1])) { m |= 1ull << s; n++; }
    }
    if (!cover_in(&cv, 0, 0)) colour_at(m, 64, pl, at);
    return n;
}

// A multisample polygon's mask at pixel (x, y) (the ms header: the point-sampled mask): bit s set
// where sample s's position (ms_pos: 16 t E there 16 t E at the middle + gx 2 i + gy 2 j) is
// inside the triangle, each tested as tri_cover's samples; at the colour's place (colour_at)
static uint32_t ms_cover(const TriEdges *h, int64_t x, int64_t y, int at[2])
{
    Cover cv; int r = cover_setup(h, x, y, &cv), pl[16][2];
    uint32_t m = 0;
    at[0] = at[1] = 0;
    if (r != 1) return r ? R.msfull : 0;
    for (int s = 0; s < R.msn; s++) {
        int i, j; ms_pos(s, &i, &j);
        pl[s][0] = 2 * i; pl[s][1] = 2 * j;
        m |= (uint32_t)cover_in(&cv, 2 * i, 2 * j) << s;
    }
    if (!cover_in(&cv, 0, 0)) colour_at(m, R.msn, pl, at);
    return m;
}

// A multisample line's or point's mask at the pixel sx = fx (x - x0), dy steps from its start (prim;
// the ms header): bit s where sample s's position is inside both bands, each tested as span tests a
// pixel's middle (one edge of the pair >= 0, the other < 0: E1 and E2, E3 and E3 + E4), 16 E at the
// sample (ms_pos) 16 E at the middle + fx a 2 i + fy b 2 j, a and b the edge's steps along the
// scan's x and y.  CONFIRMED by injection (2026-12-07, ideas_ogl's state, vl4's trace): under
// COVGCtl's line field 2 the GEs send a line of width w as its rectangle, E1 and E2 parallel to it
// w |(a, b)| apart, E3 along it (aliased: a band of w rows or columns, E3 along x or y); a point is a
// square either way.  The paper: a point-sampled mask's bit is set if and only if its sample is
// within the point's, line's or polygon's outline.  at: the colour's place (colour_at)
static uint32_t ms_edge(const Edges *E, int64_t sx, int64_t dy, int64_t fx, int64_t fy, int at[2])
{
    static const int sr[4] = {0, 1, 2, 2};
    int64_t v[4], gx[4], gy[4];
    int pl[16][2];
    for (int k = 0; k < 4; k++) {
        const int64_t *s = E->sl[sr[k]];
        int64_t e = k < 3 ? E->e[k] : E->e[2] + E->e[3];
        v[k] = 16 * (e + s[0] * sx + s[1] * dy);
        gx[k] = 2 * fx * s[0]; gy[k] = 2 * fy * s[1];
    }
    uint32_t m = 0;
    for (int s = 0; s < R.msn; s++) {
        int i, j; ms_pos(s, &i, &j);
        int in = 1;
        for (int b = 0; b < 4 && in; b += 2)
            in = (v[b] + gx[b] * i + gy[b] * j >= 0) != (v[b + 1] + gx[b + 1] * i + gy[b + 1] * j >= 0);
        m |= (uint32_t)in << s;
        pl[s][0] = 2 * i; pl[s][1] = 2 * j;
    }
    at[0] = at[1] = 0;
    if ((v[0] >= 0) == (v[1] >= 0) || (v[2] >= 0) == (v[3] >= 0)) colour_at(m, R.msn, pl, at);
    return m;
}

// Texturing (2026-11-06, INFERRED).  0x7200 is the bound texture's type, word 1 of the bind (u.lo 6D,
// IRIS GL's gl_dotexturing), which pairs with the download's format (u.hi 5E's seventh word, venice.h
// DST_TEXEL_*):
//   0x7200   0x1003   the download                    the 16-bit or 32-bit texel
//   3        5        3 DST_TEXEL_IA_8                intensity in the low byte, alpha in the high
//   4        5        2 DST_TEXEL_I_12A_4             alpha in the high 4 bits, intensity in the low 12
//   5        5        4 DST_TEXEL_RGB_5               B 15:11, G 10:5, R 4:0 (perfly; libgl's packing)
//   6        5        5 DST_TEXEL_RGBA_4              A 15:12, B 11:8, G 7:4, R 3:0 (format 7 here)
//   9        4        7 DST_TEXEL_RGBA_8              two halves: A B, then G R (tex_level)
//   8                 6 DST_TEXEL_IA_12               two halves: A, then I, 12 bits each (tex_tn)
//   0xC               8 DST_TEXEL_RGB_12              four halves: B, G, R, then nothing
//   0xE               9 DST_TEXEL_RGBA_12             four halves: A, B, G, R
//   0x600, 0x700      no texture (X; SolidView; u.hi 5D, gl_notexturing)
// (8, 0xC and 0xE from libGLcore's __venDefRegTexImage, CONFIRMED 2026-12-04 from its code; their
// layouts and values CONFIRMED 2026-12-05 by injection into ge.u, docs/re-raster.md "Texturing on":
// no recorded trace binds one.)
// (I_12A_4 from Skyfly's one-component textures: every texel of byte XY is X XYX, the byte widened to 12
// bits with its top nibble as the alpha.  Alpha on top is IA_8's arrangement too.)
// So a texture is on unless 0x7200 says none, whatever the blend program.  What used to look like a switch
// in the blend list (a kind-0xD entry, GL_SRC_ALPHA) was buttonfly's labels: its faces have a texture too,
// and the font's blank texels are I = 255, A = 0, so a face with only the font bound (click6) and no
// blending looks untextured.  SolidView's translucent piston has that blend program and no texture.
// A trace that never writes 0x7200 goes by the list as before, with the font's format (PTSET: a 0
// written is TV_COMPONENT_SELECT's I_GETS_R, below).
// 0x400 is a shadow texture (INFERRED 2026-11-15 from shad, which binds its copied TX_I_16 depths with
// TX_BILINEAR_GEQUAL and sees 0x400 with 0x1003 = 5, 0x300B = 0x65): format 6 here, its texels 16-bit depths
// that a pixel's R is tested against (tex_shadow).
// 0x200 | the format is a 3D texture (2026-12-04, INFERRED from ogl's tex3d, GL_EXT_texture3D: its
// 8 x 8 x 8 GL_RGBA texture binds 0x209; tex_level3): the formats as above (GUESS for all but 9:
// no 16-bit 3D texture has been bound in a trace).
// 0x100 | the format is a bicubic texture (2026-12-07, CONFIRMED from IRIX 5.3 libgl's bind,
// sub_F17AA30: 0x7200 is 0x100 | the type for a texture whose TX_MINFILTER or TX_MAGFILTER is
// TX_BICUBIC; tex_bicubic), the formats as above; 0x500, 0x100 | 0x400, a bicubic shadow texture
// (TX_BICUBIC_GEQUAL / LEQUAL on a TX_I_16 texture, the same code: format 6, laid out in halves as a
// bicubic texture's; tex_shadow).
// Bits 5:4 are the texture lookup table's mode (2026-12-07, CONFIRMED from IRIX 5.3 libgl's
// gl_dotexturing, which ORs 0x10, 0x20 or 0x30 into the type for tlutdef's 2, 3 or 4 components, and
// IRIX 6.2 libGLcore's sub_DAE0BF8, which sends the type | 0x30 for GL_TEXTURE_COLOR_TABLE_SGI;
// tex_tlut), whatever the type: tex_fmt's type is the rest.
// IRIS GL's TV_COMPONENT_SELECT (2026-12-07; docs/re-raster.md "Component select"): libgl's
// gl_dotexturing (IRIX 5.3, 0x0F1A30D0, CONFIRMED from its code) replaces the type's bits 7:6 and 3:0
// by the selection, keeping bits 5:4 (the lookup table's mode, ORed in after it) and the rest:
//   TV_I_GETS_R 0, _G 0x40, _B 0x80, _A 0xC0 for a TX_RGBA_4 texture or 0x82 for a TX_IA_8 one
//   (others keep their type), TV_IA_GETS_RG 1, _BA 0x81, TV_I_GETS_I 2;
// word 29 (0x418F) 1 for the I_GETS selections and 0 for the IA_GETS ones.  INFERRED from those two
// formats' texels (RGBA_4: R 3:0, G 7:4, B 11:8, A 15:12; IA_8: I 7:0, A 15:8): bits 7:6 are a
// field's place in the 16-bit texel, s nibbles up, and bits 3:0 its kind: 0 a 4-bit I (nibble s),
// 1 a 4-bit I and the 4-bit A above it (nibbles s, s + 1), 2 an 8-bit I (nibbles s, s + 1).  So
// tex_fmt decodes kinds 0 and 1 as RGBA_4 (each nibble x 17, a channel each) and kind 2 as IA_8
// (the low byte the channels' I, the high byte A), and tex_sel takes the field's channels after
// the filter, before the lookup table: I from channel c, A from channel c + 1 (kind 1) or I itself
// (kinds 0 and 2, GUESS: 0x418F = 1 leaves the fragment's alpha, and only a decal reads it).  2D
// textures alone (a bicubic or 3D type, bits 11:8 1 or 2, with a selection: not modelled, as before
// no texture).
static int tex_selt(uint32_t *k, uint32_t *s)      // 0x7200 is a selection: its kind and place
{
    uint32_t f = PT(0x7200) & ~0x30u;
    if (!PTSET(0x7200) || f >= 0x100 || (f & 0xf) > 2) return 0;
    *k = f & 3; *s = (f >> 6) & 3;
    return 1;
}
// The selection's code for tex_sel: 0 none, else 8 | IA << 2 | c, the channel I comes from (kind 0: s;
// kind 1: s & 2, libgl's 0 and 2; kind 2: IA_8's I, channel 0, or its A, channel 3, for s 0 or 2,
// GUESS 1 and 3 as 0 and 2: libgl sends neither)
static int tex_selc(void)
{
    uint32_t k, sl;
    if (!tex_selt(&k, &sl)) return 0;
    return k == 2 ? 8 | (sl & 2 ? 3 : 0) : k == 1 ? 8 | 4 | (int)(sl & 2) : 8 | (int)sl;
}
static int tex_3d(void) { return (PT(0x7200) & 0xf00) == 0x200; }
static int tex_bc(void) { uint32_t f = PT(0x7200) & 0xf00; return f == 0x100 || f == 0x500; }
static int tex_tlmode(void) { uint32_t f = PT(0x7200); return f & 0xf00 && (f & 0xf00) != 0x100 && (f & 0xf00) != 0x200 ? 0 : (int)(f >> 4 & 3); }
static int tex_fmt(void)
{
    uint32_t f = PT(0x7200), k, sl;
    if (!PTSET(0x7200)) return 3;
    if (tex_selt(&k, &sl)) return k == 2 ? 3 : 7;       // a selection (tex_selt): IA_8's or RGBA_4's texels
    if ((f & 0xf00) == 0x500) return 6;                 // (a bicubic shadow texture)
    if ((f & 0xf00) == 0x200 || (f & 0xf00) == 0x100) f &= 0xff;
    f &= ~0x30u;
    return f == 3 || f == 4 || f == 5 || f == 8 || f == 9 || f == 0xc || f == 0xe ? (int)f
         : f == 6 ? 7 : f == 0x400 ? 6 : 0;
}
// The halves a texel of format fmt (tex_fmt) takes, its slices: 1 (16 bits), 2 (IA_12, RGBA_8: 32 bits),
// 4 (RGB_12, RGBA_12: 64 bits)
static int tex_n(int fmt) { return fmt == 8 || fmt == 9 ? 2 : fmt == 0xc || fmt == 0xe ? 4 : 1; }

// The texture environment (2026-11-06).  0x4184 bits 7:2 are the word libGLcore's __venTexEnv compiles the
// mode to, and u.lo D4 sends (IRIS GL's tevbind reaches the same register another way):
//   0x08 GL_MODULATE, 0x68 GL_BLEND, 0x1C GL_DECAL of an RGB texture, 0x54 GL_DECAL of any other;
//   0x0C is what a draw with no texture has (0x7200 says that too).
// Measured across a session: 0xA modulate, 0x369 blend (Skyfly's terrain and clouds, whose tevdefs say
// TV_BLEND), 0xE and 0x30D no texture.  Bits 9:8 = 3 with bits 1:0 = 1 is fog on (fog_px).  The
// environment colour is 0x4185-0x4187, 12 bits each (u.hi 9D 2D-2F; R, G, B by their order: INFERRED, Skyfly's
// are grey).  The formulas are GL's definition, in the 12-bit colours and the texel's 12 bits (tex_x12; GUESS:
// the hardware's rounding, each truncated):
//   modulate  C = Cf T             A = Af At
//   blend     C = Cf (1 - T) + Cc T    A = Af At
//   decal     C = Cf (1 - At) + T At   A = Af    (an RGB texture: C = T)
// The 1 - At of a one-component texture: __venTexEnv's second word for u.lo D4 says a texture of an odd number
// of components has no alpha.  Not modelled: At is the nibble above, and no program seen blends with one.
enum { ENV_MODULATE, ENV_BLEND, ENV_DECAL_RGB, ENV_DECAL };
static int tex_env(void)
{
    uint32_t m = PT(0x4184) & 0xfc;
    return m == 0x68 ? ENV_BLEND : m == 0x1c ? ENV_DECAL_RGB : m == 0x54 ? ENV_DECAL : ENV_MODULATE;
}
static uint32_t prog_at(void);
static int tex_listd(void)                       // the program (imp_prog) holds a kind-0xD entry
{
    for (uint32_t k = prog_at(); k < 0x8080; k++) {
        uint32_t hh[2] = {PT(k) >> 16, PT(k) & 0xffff};
        for (int j = 0; j < 2; j++) { if (hh[j] >> 12 == 0xd) return 1; if (!(hh[j] & 0x8000)) return 0; }
    }
    return 0;
}
static int tex_on(void) { return tex_fmt() && (PTSET(0x7200) || tex_listd()); }

// Fog (2026-12-01; docs/re-raster.md "Fog").  0x4184 bits 9:8 = 3 with bits 1:0 = 1 is fog on
// (fogvertex's FG_ON, glEnable(FOG): 0x30D untextured).  The GEs load a table of 512 fog factors at
// passthroughs 0x4000-0x407F, entry i in byte i & 3 of word 0x4000 + (i >> 2) (low byte first), and
// the fog colour at 0x4188-0x418A (R, G, B, 12 bits).  FITTED: entry i is round(255 f(d)) for the eye
// distance d at window depth (i << 23) - 2^31 through the projection (every entry within 1 of it,
// newtoy's three fog tests and injections: f is GL's for OpenGL; IRIS GL's EXP / EXP2 use 5.5 times
// GL's exponent).  INFERRED from SGI's image of fog_combo_mess (the model's triangles within 16 / 255
// of it on 95% of its drawing area where they were 66% unfogged): a pixel takes entry
// ((z + 2^31) >> 23) of its depth z (newtoy's depths run from -2^31 at the near plane to
// 0x7F800000 at the far: 512 steps), and C = (C f + Cfog (255 - f)) / 255 (GUESS the rounding:
// others tried were no better; venice HLE's f between the entry and the next by the depth's low
// bits, C rounded, came closer to SGI's three fog tests: docs/re-raster.md "Fog").  Triangles only:
// the model's lines and points have no depth (the GEs send one; not modelled), so they go unfogged
// here and in the JIT's raster (raster.comp fogged: Tris), where SGI's fog_combo_mess fogs its lines.
static int fog_on(void) { return (PT(0x4184) & 0x303) == 0x301; }
static void fog_px(int64_t col[3], int64_t z)
{
    uint32_t i = ((uint32_t)(int32_t)z + 0x80000000u) >> 23;
    int64_t f = (PT(0x4000 + (i >> 2)) >> (8 * (i & 3))) & 0xff;
    for (int k = 0; k < 3; k++) col[k] = (col[k] * f + (int64_t)(PT(0x4188 + k) & 0xfff) * (255 - f)) / 255;
}

// Blending (INFERRED 2026-11-01: every glBlendFunc x glBlendEquationEXT injected from backtrace's
// state, 470 combinations, tools/re/blendinject.py; the arithmetic is a GUESS).  ge.u compiles the
// GL state into the 0x8044 list (16-bit entries, stored inverted, high half first, bit 15 of the
// stored entry clear on the last):
//   - blending off, or sfactor ONE with dfactor ZERO: two entries (0000 807x); under any equation
//     up to IRIX 6.2 as shipped, while 6.2's rollups (patch 1442 on: the test at FFEA4490 in its
//     ge.u, FFEA45F0 in 2739's) blend (ONE, ZERO) under reverse subtract, GL's 0 - S;
//   - on: the factor entries, low byte 0x04 for sfactor and 0x0C for dfactor, sfactor's first
//     except under GL_FUNC_REVERSE_SUBTRACT; bits 13:12 the use (0 zero, 2 the operand, 3 one
//     minus it) and 11:8 the operand: 0 / 2 the source / destination alpha, 1 / 3 the source /
//     destination colour, 0xC / 0xD the constant alpha / colour, 6 none (so ONE = one minus
//     none), under every equation (blend_factor: up to 6.2 as shipped ge.u sends the alphas
//     the other way round under reverse subtract); the equation an entry whose bits 11:8
//     are 8 (add), 9 (subtract: reverse when the dfactor entry comes first) or 0xE (min, max by
//     bit 7) and whose low byte is 0xA1 / 0x21 (the last entry: written out) or 0x91 / 0x11
//     (under a colour mask: written to be merged, below), bit 0 aside: it follows the frame's buffer,
//     set for buffer 1 and clear for buffer 0 (SolidView's 0x88A1 / 0x88A0: going by 0x21 alone, every
//     other frame was drawn unblended, a solid piston flickering with a glassy one, 2026-11-05);
//   - GL_SRC_ALPHA_SATURATE: a longer program with an entry 0x0E00 (min(As, 1 - Ad); bit 0 follows the
//     frame's buffer, as the equation's: buffer 0's 2004 0000 3204 0C90 0D04 0E00 360C 0F90 0000 88A0
//     for (SATURATE, ONE), gt3's polysmooth, which drew unblended while only 0x0E01 was taken, 2026-12-04;
//     under reverse subtract ge.u sends ZERO instead).
// glColorMask (INFERRED the same way, every mask with and without blending): any mask that isn't
// all on makes the program a read-modify-write, a 0x0F0C (0x0F04 under reverse subtract) entry
// and the last entry 0x8FA1 (stored 0x705E), "merge under the mask": without blending
// 3604 0000 0F0C 0191 0000 8FA1, with it the blend program's equation written to merge.  The
// masks are 0x800E / 0x800F, 12 bits per component: A = 0x800E[31:20], B = 0x800E[19:8], G =
// 0x800E[7:0]:0x800F[31:28], R = 0x800F[27:16] (all on: 0xFFFFFFFF / 0xFFFF0000).  A masked
// triangle pixel keeps the stored colour's bits where its mask is clear (raster.c put; RGB only:
// glIndexMask's colour-index masks aren't modelled).  backtrace masks its floor's stencil pass
// (0, 0, 0, 0) and draws each light's shadow into that light's channel only.
// glBlendColorEXT's constant: A = 0x800C[31:20], B = 0x800C[19:8], G = 0x800C[7:0]:0x800D[31:28],
// R = 0x800D[27:16] (12 bits each; glColorMask's 0x800E / 0x800F layout).  The source alpha is the
// fourth colour plane, 0x1E / 0x1F / 0x20 (DADX / DADY / DADLeap) in R's form (INFERRED: IRIS GL
// triangles with known per-vertex alpha; shadeinject.py checks it against ge.u's vertex table),
// per pixel when its own steps aren't 0.  The destination alpha is the pixel's own (put: the alpha
// planes, since 2026-12-06; Ad = 1 until then).  A blended pixel, per 12-bit channel, A's lane
// too: (s fs + d fd) / 4095 (s fs - d fd, d fd - s fs; min, max), truncated and clamped to 0..4095
// (GUESS), A's factors GL's (INFERRED 2026-12-06: the program's operands are per lane, the source
// or destination colour's lane A being the alpha, the constant's its alpha, and saturate's comes
// with the constant (1, 1, 1, 0) in 0x800C / 0x800D, which gives GL's (f, f, f, 1)).  Colour-index pixels and the popup planes aren't blended (GL
// ignores blending in colour-index mode), nor textured triangles: texel_put blends with the
// texel's alpha itself (buttonfly's labels, whose program is SRC_ALPHA / ONE_MINUS_SRC_ALPHA).
enum { BF_ZERO, BF_ONE, BF_SC, BF_MSC, BF_SA, BF_MSA, BF_DA, BF_MDA, BF_DC, BF_MDC, BF_SAT,
       BF_CC, BF_MCC, BF_CA, BF_MCA };
enum { BE_ADD, BE_SUB, BE_RSUB, BE_MIN, BE_MAX };
// A factor entry's (blend_factor) or pair's (ip_factor) use, bits 13:12 (0 zero, 2 the operand, 3 one
// minus it), on its operand, bits 11:8 (6 the constant one), whose factor is f (-1: an operand never
// seen, drawn unblended) -> BF_*
static int bf_use(int e, int f)
{
    int use = (e >> 12) & 3;
    if (use == 0) return BF_ZERO;
    if (((e >> 8) & 15) == 6) return use == 3 ? BF_ONE : BF_ZERO;
    if (f < 0) return BF_ONE;
    return use == 3 ? f + 1 : f;
}
// A factor entry's operand (bits 11:8) names the same value under every equation (INFERRED
// 2026-12-11 from ge.u's code and SGI's release note; docs/re-raster.md "Reverse subtract's
// operands"): 0 / 1 the fragment's alpha / colour, 2 / 3 the stored pixel's, the codes of the
// entry's low byte, its multiplicand, shifted left 2 (0x04 the fragment's colour, 0x0C the stored
// pixel's).  ge.u builds the colour factors from the other entry's low byte in every release
// (DST_COLOR as sfactor is 3 under reverse subtract too), and IRIX 6.2's rollups (patch 1442 on:
// sub_FFE952B0 in 2739's ge.u) send SRC_ALPHA as 0 and DST_ALPHA as 2 (ONE without alpha planes)
// on either entry under every equation.  IRIX 5.3's ge.u (sub_FFE993B0), patch 918's and 6.2's as
// shipped send SRC_ALPHA as the alpha of the first entry's side and DST_ALPHA as the second's:
// 2 and 0 under reverse subtract, where the dfactor's entry, the stored pixel's, comes first.
// SGI's release note for patch SG0002739, which replaces 1442, lists a fix for "Incorrect
// handling of GL_FUNC_REVERSE_SUBTRACT_EXT blend function" (bug 370840).  So the models draw
// those releases' reverse subtract with the alpha factors exchanged against the GL call, as the
// hardware would by this reading (GUESS where such a program uses the stored pixel without a
// read, bit 4 of an entry's second half: (ONE, DST_ALPHA)'s 200C 0001 3604 0C81; the models
// don't look at the read).  Until 2026-12-11 the models exchanged 0 and 2 under reverse subtract
// (INFERRED from 5.3's ge.u alone, 2026-11-01), and 6.2's programs drew them exchanged.
static int blend_factor(int e)                  // a factor entry (inverted) -> BF_*
{
    int op = (e >> 8) & 15;
    return bf_use(e, op == 0 ? BF_SA : op == 1 ? BF_SC : op == 2 ? BF_DA : op == 3 ? BF_DC : op == 0xc ? BF_CA
                   : op == 0xd ? BF_CC : -1);
}

// The fragment operations' program (imp_prog: blend_state, mask_state, logic_op and tex_listd read
// it) starts at 0x8044's high half, or in a multisample layout (R.msn) at 0x8040's
// (INFERRED 2026-12-11 by injection, IRIX 6.2's ge.u: every blend function and equation, colour
// mask and logic op, 567 states, into ideas_ogl's and atlantis's multisample states from vl4's
// trace and into gt3's single-sample one; triangles, lines, points and images alike;
// docs/re-raster.md "The program in a multisample layout").  There ge.u writes the single-sample
// layout's program a pair of entries at a time, each pair's second entry with bits 3:0 = 0xC where
// a single-sample one has the frame's buffer (bits 3:0 = 0 or 1): (SRC_ALPHA, ONE_MINUS_SRC_ALPHA)
// is 2004 000C 300C 0C9C 0000 88AC there and 2004 0000 300C 0C90 0000 88A0 in buffer 0's.
// imp_prog gives such an entry with bits 3:0 clear, and the decoders read the rest as they read a
// single-sample layout's (GUESS: that the 0xC names the samples, the buffer being the bank's:
// "Multisampling" there).  Two programs differ from a single-sample layout's: a colour mask without
// blending is the logic op COPY's merged (360C 001C 3604 018C 0F0C 019C 0000 8FAC), which the
// decoders take as the mask alone; and in a layout without alpha planes (ideas_ogl's RGB 8/8/8)
// ge.u sends the destination alpha as one (its entries' operand 2 as ONE, one minus it as ZERO),
// the GEs' own choice.  0x8044 there holds 0000 8078 (or a longer program's tail), which names no
// blending: until 2026-12-11 the models drew a multisample layout's primitives unblended, unmasked
// and without their logic op (venice HLE did them).
static uint32_t prog_at(void) { return R.msn ? 0x8040 : 0x8044; }
static int imp_list(int e[128], uint32_t a0)    // the list from a0's high half, inverted; its length
{
    int n = 0;
    for (uint32_t k = a0; k < 0x8080 && n < 128; k++) {
        uint32_t hh[2] = {PT(k) >> 16, PT(k) & 0xffff}; int last = 0;
        for (int j = 0; j < 2 && !last; j++) { e[n++] = ~hh[j] & 0xffff; last = !(hh[j] & 0x8000); }
        if (last) break;
    }
    return n;
}
static int imp_prog(int e[128])                 // the fragment operations' program, inverted; its length
{
    int n = imp_list(e, prog_at());
    if (R.msn) for (int i = 1; i < n; i += 2) if ((e[i] & 15) == 0xc) e[i] &= ~15;   // (each pair's second)
    return n;
}

// The colour buffers a draw writes, in R.wbuf's form (CONFIRMED 2027-01-01 by injection, IRIX 5.3,
// 6.2 and 6.5.22, OpenGL's glDrawBuffer and IRIS GL's u.hi A2, with every kind of primitive and
// operation; docs/re-raster.md "The draws' buffers").  The program has a whole part for each
// buffer, whose end names it in bits 1:0: `0000 007b` for a plain write, `0000 08Ab` and the like
// for a function or a mask's merge.  Every part blends and logic-ops with the stored pixel of ONE
// buffer, the last part's (OpenGL's front one).  In a multisample layout that program writes the
// samples, and the list at 0x8050 has the buffers their average goes into, `0600 08Ab` each, the
// last one's colour a tagged pixel's samples.  Without any (glDrawBuffer(GL_NONE); newton's
// backbuffer(FALSE)) the list is `0000 800b`, or `0000 8880` with samples, whatever the operation:
// 3, the tests alone.  A GL window's draws into its colour words name them so; the registers do for
// the rest (X's programs; a stencil image's; SGI's diagnostics': banks).
static int draw_buf(void)
{
    int e[128], n = imp_list(e, R.msn ? 0x8050 : 0x8044), w = 0, o = 0;
    if (R.popw) return R.dbuf;                  // (the planes instead: plane_put)
    for (int i = 1; i < n; i += 2)              // (each pair's second entry)
        if ((e[i] & 0x60) == 0x20 || (e[i] & 0x7c) == 0x70) { o = e[i] & 3; w |= 1 << o; }
        else if (!w && (e[i] & 0xf770) == 0x8000) return 3;
    if (!w || !gl_win() || (PT(0x8005) >> 12 & 63) != 4) return R.dbuf;
    w = (w & 3) - 1;                            // (2 and 3, a stereo window's right buffers, aren't kept)
    return w < 0 ? 3 : w | ((w == 2 ? 0 : w) ^ (o & 1)) << 2;
}

// In colour-index mode the same merge carries the index's mask (CONFIRMED from ge.u's code, IRIX
// 6.2's sub_FFEA7548, and gt5's stream): 0x800E = 0, 0x800F = M << 16, M ge.u's [0x3374]: glIndexMask's
// mask & int(u.hi 50's largest index + 1/2) in OpenGL (u.hi 50 itself sets M to all the window's
// bits), writemask's as libgl sends it in IRIS GL; the program merges whenever M isn't 0xFFF, so an
// 8-bit window's every draw (M = 0xFF) keeps the stored index's bits 11:8.  m[0] is the index's
// mask (put; INFERRED: that the image engine merges the index as it merges R).  m[3] is A's lane,
// 0x800E[31:20] (put: the alpha planes; glColorMask's fourth, INFERRED 2026-12-06 by injection:
// glColorMask(0, 0, 0, 1) sends 0xFFF00000 / 0).
static int mask_state(int64_t m[4])             // a colour mask: the program merges (above)
{
    int e[128], n = imp_prog(e);
    if (n < 3 || (e[n - 1] & 0x7ffe) != 0x0fa0) return 0;   // (bit 0: the buffer, as the equation's)
    uint32_t a = PT(0x800e), b = PT(0x800f);
    m[0] = (b >> 16) & 0xfff; m[1] = (a & 0xff) << 4 | b >> 28; m[2] = (a >> 8) & 0xfff; m[3] = a >> 20;
    return 1;
}

// Logic ops (INFERRED 2026-12-01 by injection, tools/re/lopinject.py: IRIS GL's logicop, u.hi 43, all
// 16 ops from ep4's state, with and without blending and a colour mask; and newtoy's own XOR
// drawing in colour index, ci_mess_xor).  The program's function entry is its last, or the third
// from last when the last is the merge under a colour mask (0x8FA1: then ... E 0000 8FA1); its bits
// 11:7 are the image engine's function, 17 add (0x08A1), 19 subtract (0x09A1), 28 / 29 min / max
// (0x0E21 / 0x0EA1), 31 the merge, and 0-15 a logic op, GL's 4-bit code (logicop's LO_ZERO ..
// LO_ONE, glLogicOp's GL_CLEAR .. GL_SET: the same numbering), low 7 bits 0x21 (0x11 under a
// mask), bit 0 the frame's buffer as the equation's.  For any op but LO_SRC (3) ge.u writes the
// factors ONE / ONE whatever the blend function, 360c 0011 3604 0181 0000 E with E = 0x8021 | op << 7
// (0x0011 | op << 7 before the merge), so the op replaces blending; LO_SRC leaves the blend program
// or the plain write (0000 8071), and a colour mask without blending is the op COPY (0x0191) then the
// merge.  newtoy's ci_mess_xor (8000 bit 14, colour index) has the same program as RGB.  The op's
// operands: the source and the stored pixel, each 12-bit channel (an index: the index) on its own
// (GUESS: which input is the source for the ops that aren't symmetric; only XOR has been seen on
// the hardware: newtoy's gold images); -1 for none.
static int logic_op(void)
{
    int e[128], n = imp_prog(e);
    if (n < 2) return -1;
    int merge = (e[n - 1] & 0x7ffe) == 0x0fa0, f = merge ? (n >= 3 ? e[n - 3] : -1) : e[n - 1];
    if (f < 0 || (f & 0x800) || (f & 0x7e) != (merge ? 0x10 : 0x20)) return -1;
    int op = (f >> 7) & 15;
    return op == 3 ? -1 : op;
}

static int blend_state(Blend *b)
{
    int e[128], n = imp_prog(e);
    b->on = 0;
    if (n < 3) return 0;
    b->eq = -1;
    for (int i = 0; i < n && b->eq < 0; i++) {
        int op = (e[i] >> 8) & 15, lo = e[i] & 0x7e;    // (bit 0: the buffer)
        if ((lo != 0x20 && lo != 0x10) || (op != 8 && op != 9 && op != 0xe)) continue;
        b->eq = op == 8 ? BE_ADD : op == 9 ? BE_SUB : e[i] & 0x80 ? BE_MAX : BE_MIN;
    }
    if (b->eq < 0) return 0;
    int s = -1, d = -1, sat = 0, rev = -1;
    for (int i = 0; i < n - 1; i++) {
        if ((e[i] & 0xfffe) == 0x0e00) sat = 1;    // (bit 0: the buffer)
        if ((e[i] & 0xff) != 0x04 && (e[i] & 0xff) != 0x0c) continue;
        if (rev < 0) rev = (e[i] & 0xff) == 0x0c;
        if ((e[i] & 0xff) == 0x04 && s < 0) s = e[i];
        if ((e[i] & 0xff) == 0x0c && d < 0) d = e[i];
    }
    if (b->eq == BE_SUB && rev == 1) b->eq = BE_RSUB;
    b->sf = sat ? BF_SAT : s < 0 ? BF_ONE : blend_factor(s);
    b->df = d < 0 ? BF_ZERO : blend_factor(d);
    uint32_t c = PT(0x800c), dd = PT(0x800d);
    b->k[0] = (dd >> 16) & 0xfff; b->k[1] = (c & 0xff) << 4 | dd >> 28; b->k[2] = (c >> 8) & 0xfff; b->k[3] = c >> 20;
    return b->on = 1;
}

// a factor for lane ch (0-2 R, G, B, 3 A) of the source s and destination d, each R, G, B, A
static int64_t bfac(int f, int ch, const int64_t s[4], const int64_t d[4], const int64_t k[4])
{
    int64_t as = s[3], da = d[3];
    switch (f) {
    case BF_ZERO: return 0;             case BF_ONE: return 4095;
    case BF_SC: return s[ch];           case BF_MSC: return 4095 - s[ch];
    case BF_SA: return as;              case BF_MSA: return 4095 - as;
    case BF_DA: return da;              case BF_MDA: return 4095 - da;
    case BF_DC: return d[ch];           case BF_MDC: return 4095 - d[ch];
    case BF_SAT: return ch == 3 ? 4095 : as < 4095 - da ? as : 4095 - da;
    case BF_CC: return k[ch];           case BF_MCC: return 4095 - k[ch];
    case BF_CA: return k[3];            default: return 4095 - k[3];
    }
}

static void blend_px(const Blend *b, int64_t s[4], const int64_t d[4])   // s = the result, R G B A
{
    int64_t o[4];
    for (int ch = 0; ch < 4; ch++) {
        int64_t x = s[ch] * bfac(b->sf, ch, s, d, b->k), y = d[ch] * bfac(b->df, ch, s, d, b->k);
        int64_t v = b->eq == BE_ADD ? (x + y) / 4095 : b->eq == BE_SUB ? (x - y) / 4095 : b->eq == BE_RSUB ? (y - x) / 4095
                  : b->eq == BE_MIN ? (s[ch] < d[ch] ? s[ch] : d[ch]) : (s[ch] > d[ch] ? s[ch] : d[ch]);
        o[ch] = v < 0 ? 0 : v > 4095 ? 4095 : v;
    }
    for (int ch = 0; ch < 4; ch++) s[ch] = o[ch];
}

typedef struct {
    int lw, lh, last; uint32_t filt;                    // the size W x H's log2s; the last mipmap level; tex_filter
    int cs, ct;                                         // s, t clamp at the edge (0x1008, 0x1009 set: tex_setup)
    uint8_t *I, *A; uint32_t u0, dux, duy, v0, dvx, dvy;
    int persp; int64_t pl[12];                          // W has steps: S, T, W, R, each start, x, row
    int shadow; uint32_t r0, drx, dry;                  // a shadow texture (tex_shadow): r = 2 R / W, 24.8;
                                                        // a 3D texture's r = R / W / 4 in 16.16, as u and v
    int sle;                                            // a shadow texture's LEQUAL (0x2001 bit 0: shadow_pass)
    int t3, ld, cr;                                     // a 3D texture (tex_level3): log2 D, r clamped (0x100A)
    int noalpha;                                        // passthrough 0x418F bit 0: the fragment's alpha isn't
                                                        // the texel's times it (a decal still mixes by it: poly)
    int xm, xadd, xcol, xalp, xlv;                      // sharpen or detail (tex_xmag): the mode (0 none, 1
                                                        // sharpen, 2 detail), detail's ADD, the colour and the
                                                        // alpha left plain, the detail's level + 4
    uint32_t xtab[32];                                  // the mode's table, 0x2080-0x209F or 0x20A0-0x20BF
    int bc; uint32_t bctab[64];                         // a bicubic texture (tex_bicubic): 0x2080-0x20BF
    int tl, tlk; uint32_t tltab[256];                   // the lookup table (tex_tlut): its mode (0 none), the
                                                        // format's kind, and 0x2100-0x21FF
    int sel;                                            // TV_COMPONENT_SELECT's code (tex_selc; 0 none)
} Tex;
enum { TLK_I, TLK_RGB, TLK_RGBA };                       // (Tex tlk: an intensity format, RGB_5 or
                                                        // RGB_12, any other)
// The texture decoded, level after level, each row-major: R | G << 8 | B << 16 | A << 24 (a shadow texture's
// texel: its 16 bits), a 3D texture's (tex_level3) slice after slice.  Level 0 is at most as many texels as the two
// banks' words hold, two a word (an RM5's), the levels after it a third as many again.
#define TEX_NLOG 12                                     // log2 of the longest side bound (gfx.inc TEX_N_LOG)
static uint32_t texT[6 * TEXM_BANK5];
static int64_t tdiv(int64_t a, int64_t b) { int64_t q = (a < 0 ? -a : a) / (b < 0 ? -b : b); return (a < 0) == (b < 0) ? q : -q; }
#define TEX_K ((int64_t)1 << 14)                        // 16.16 texels: S / W / 4 x 2^16, for every N (the header)
// A W x H chain (lw, lh the sides' log2): level L is max(W >> L, 1) x max(H >> L, 1) (tex_side), its first texel
// the levels before it (tex_lbase; tex.glsl has the closed form)
static int tex_side(int l, int L) { return 1 << (l > L ? l - L : 0); }
static uint32_t tex_lbase(int lw, int lh, int L)
{
    uint32_t s = 0;
    for (int l = 0; l < L; l++) s += (uint32_t)tex_side(lw, l) * (uint32_t)tex_side(lh, l);
    return s;
}
// Level L's words in texture memory, as stored: each side max(its size, 2), 16 bits a texel a slice (tex_n)
static size_t tex_words(int lw, int lh, int L, int fmt)
{
    int a = lw - L < 1 ? 1 : lw - L, b = lh - L < 1 ? 1 : lh - L;
    return ((size_t)tex_n(fmt) << (a + b)) >> 1;
}

// A 16-bit texel h of format fmt (tex_fmt) as texT holds it
static uint32_t tex_t16(uint32_t h, int fmt)
{
    uint32_t I = fmt == 4 ? (h >> 4) & 0xff : h & 0xff, A = fmt == 4 ? (h >> 12) * 17 : h >> 8;
    if (fmt == 6) return h;
    if (fmt == 5) {                                     // RGB_5: B 15:11, G 10:5, R 4:0, widened, opaque
        uint32_t r = h & 31, g = (h >> 5) & 63, bl = h >> 11;
        return (r << 3 | r >> 2) | (g << 2 | g >> 4) << 8 | (bl << 3 | bl >> 2) << 16 | 255u << 24;
    }
    if (fmt == 7)                                       // RGBA_4: A 15:12, B 11:8, G 7:4, R 3:0, x 17
        return (h & 15) * 17 | ((h >> 4) & 15) * 17 << 8 | ((h >> 8) & 15) * 17 << 16 | (h >> 12) * 17 << 24;
    return I | I << 8 | I << 16 | A << 24;
}

// A texel of two or four slices (tex_n), h[s] slice s's 16 bits, as texT holds it.  RGBA_8: A B, then G R,
// a byte each.  The 12-bit formats' components are a slice's low 12 bits (ge.u writes the top 4 as 0,
// libgl's IRIS GL formatter leaves what was there: so the hardware reads 12, INFERRED), each made 8 bits
// as I_12A_4's intensity is (its top 8 bits: texT is 8 bits a component, so the 12-bit formats keep no
// more than that here): IA_12 A, then I; RGBA_12 A, B, G, R; RGB_12 B, G, R and a fourth slice ge.u
// doesn't write (what texture memory held), opaque (GUESS, as RGB_5: GL's alpha of an RGB texture).
static uint32_t tex_tn(const uint32_t h[4], int fmt)
{
    if (fmt == 9) return (h[1] & 0xff) | (h[1] >> 8 & 0xff) << 8 | (h[0] & 0xff) << 16 | (h[0] >> 8 & 0xff) << 24;
    if (fmt == 8) { uint32_t I = (h[1] & 0xfff) >> 4; return I | I << 8 | I << 16 | (h[0] & 0xfff) >> 4 << 24; }
    int c = fmt == 0xc;                                 // RGB_12: R, G, B in slices 2, 1, 0; else 3, 2, 1
    uint32_t r = h[3 - c] & 0xfff, g = h[2 - c] & 0xfff, b = h[1 - c] & 0xfff, a = c ? 0xfff : h[0] & 0xfff;
    return r >> 4 | g >> 4 << 8 | b >> 4 << 16 | a >> 4 << 24;
}

// Level L at memory index `at`, into texT.  Memory order (libGL's __venLevelToTexMemoryOrder, CHECKED by rendering
// the downloads and by every level against the level above): vertical strips of columns, each all its row
// pairs.  A 16-bit format: strips of min(64, W) columns; word c of a row pair's chunk is row 2 i + (c & 1),
// its high half column (c & ~1) of the strip and its low half the column right of it.  RGBA_8: strips of
// min(32, W) columns and chunks twice the words: word c has the row in bit 0, the slice in bit 1 (0: A B, 1:
// G R, a byte each, a texel's pair a half: CONFIRMED 2026-11-28 by libGLcore's RGBA_8toRGBA, glGetTexImage's
// converter, and by ge.u's own writes of tex_cube's GL RGBA texels, u.hi 5F; until then read as A R / G B, which
// swapped red and blue in every RGBA_8 texture), the columns in the rest.  A side of 1 is stored as 2 (a 1 x 1 level: its texel four
// times).  W x H levels (2026-11-28, perfly's 128 x 64s, 512 x 64s, 64 x 512s...) as the squares: their
// downloads' word counts are the levels' as stored, a W x 1 level taking W words.  The four-slice formats
// (RGB_12, RGBA_12; CONFIRMED 2026-12-05 by injection into ge.u, and from libgl's formatter): strips of
// min(32, W) columns as RGBA_8's, a column pair's 8 words slice 0's two rows, slice 1's, and so on.  In
// all: word (x / cols) (H / 2) n cols + (y / 2) n cols + 2 n ((x % cols) / 2) + 2 slice + (y & 1), n the
// slices (tex_n), the even column the high half.
// tex_lay: a level of lwd x lht texels at memory index `at` into T, texel (x, y) at T[y (lwd << bc) + (x << bc)
// + hb]: bc 0 an ordinary level (tex_level_to), 1 a bicubic texture's half hb, whose strips are half as wide,
// 32 and 16 columns (tex_bicubic), its texels the texture's columns 2 x + hb.
static void tex_lay(uint32_t *T, size_t at, int lwd, int lht, int fmt, int bc, int hb)
{
    int sw = lwd < 2 ? 2 : lwd, sh = lht < 2 ? 2 : lht, row = lwd << bc;     // (sw x sh: as stored)
    int n = tex_n(fmt);
    if (n > 1) {
        int cap = 32 >> bc, cols = sw < cap ? sw : cap, chunk = n * cols, per = chunk * (sh / 2);
        for (int i = 0; i < sw * sh * n / 2; i++) {
            int c = i % per, cw = c % chunk;
            if ((cw >> 1) % n) continue;                    // (slice 0's words)
            int x = cols * (i / per) + 2 * (cw / (2 * n)), y = 2 * (c / chunk) + (cw & 1);
            if (x >= lwd || y >= lht) continue;
            for (int k = 0; k < 2 && x + k < lwd; k++) {
                uint32_t h[4] = {0, 0, 0, 0};
                for (int s = 0; s < n; s++) h[s] = (R.tex[at + i + 2 * s] >> (k ? 0 : 16)) & 0xffff;
                T[y * row + ((x + k) << bc) + hb] = tex_tn(h, fmt);
            }
        }
        return;
    }
    int cap = 64 >> bc, cols = sw < cap ? sw : cap, per = cols * (sh / 2);
    for (int i = 0; i < sw * sh / 2; i++) {
        int c = i % per, cw = c % cols;
        int x = cols * (i / per) + (cw & ~1), y = 2 * (c / cols) + (cw & 1); uint32_t v = R.tex[at + i];
        for (int k = 0; k < 2; k++)
            if (x + k < lwd && y < lht) T[y * row + ((x + k) << bc) + hb] = tex_t16(k ? v & 0xffff : v >> 16, fmt);
    }
}
static void tex_level_to(uint32_t *T, size_t at, int lw, int lh, int L, int fmt)     // (into T: tex_detail's)
{
    tex_lay(T, at, tex_side(lw, L), tex_side(lh, L), fmt, 0, 0);
}
static void tex_level(size_t at, int lw, int lh, int L, int fmt) { tex_level_to(texT + tex_lbase(lw, lh, L), at, lw, lh, L, fmt); }

// 3D textures (2026-12-04; docs/re-raster.md "3D textures").  ogl's tex3d (GL_EXT_texture3D) binds an
// 8 x 8 x 8 GL_RGBA texture: 0x7200 = 0x209 (tex_3d), 0x1005 = 0x333, log2 D in bits 11:8 (bits 11:8
// are 0 in every 2D bind seen), 0x1008-0x100A 0 (its wrap; s, t and r), 0x1011.. 0 (no chain).  Its
// quads carry R in 0x31-0x34 as the shadow texture's, scaled as S and T: R / W / 4 is r in level-0
// texels (tex_setup).  Memory order (CONFIRMED 2026-12-04 by injection: ge.u's placement of every
// texel of 16 RGBA_8 sizes, W 2-128, D 1-64, and 27 16-bit ones, u.hi 5F's 0x20000 in the
// format word): vertical strips of s = min(16, W) columns, as the 2D chunks, but k slices take turns
// in each row pair, k = min(4, D) RGBA_8 (2 s words each: word c bit 0 the row, bit 1 A B / G R,
// the column pair above) and k = min(8, D) for 16 bits (s words each, the 2D 16-bit chunk's
// arrangement), so a row pair's block is 8 s words; a strip runs down all row pairs of k slices,
// then the strips across, then the next k slices:
//   RGBA_8  (z / k) W H k + (x / s) (H / 2) 2 k s + (y / 2) 2 k s + (z % k) 2 s + 4 ((x % s) / 2) + (y & 1)
//   16-bit  (z / k) W H k / 2 + (x / s) (H / 2) k s + (y / 2) k s + (z % k) s + ((x % s) & ~1) + (y & 1)
// (the RGBA_8 texel's A B word; G R two words on; the even column the high half).  In all, n slices
// (tex_n): (z / k) W H k n / 2 + (x / s) (H / 2) n k s + (y / 2) n k s + (z % k) n s + 2 n ((x % s) / 2)
// + 2 slice + (y & 1), IA_12 as RGBA_8, and the four-slice formats s = min(8, W), k = min(4, D), every
// row pair's block 128 words still (CONFIRMED 2026-12-05 by injection: 16 x 4 x 4, 32 x 2 x 8, 8 x 8 x 2,
// 4 x 4 x 16 and 64 x 2 x 4).  GUESSES: a side of 1 stored as 2, as the 2D levels' (not injected); no 3D
// mipmaps (none seen: level 0 alone).
static size_t tex_words3(int lw, int lh, int ld, int fmt)
{
    int a = lw < 1 ? 1 : lw, b = lh < 1 ? 1 : lh;
    return ((size_t)tex_n(fmt) << (a + b + ld)) >> 1;
}
static void tex_level3(size_t at, int lw, int lh, int ld, int fmt)
{
    int w = 1 << lw, h = 1 << lh, d = 1 << ld, sw = w < 2 ? 2 : w, sh = h < 2 ? 2 : h, n = tex_n(fmt);
    int s = n == 4 ? (sw < 8 ? sw : 8) : (sw < 16 ? sw : 16), k = n == 1 ? (d < 8 ? d : 8) : (d < 4 ? d : 4);
    for (int z = 0; z < d; z++)
        for (int y = 0; y < h; y++)
            for (int x = 0; x < w; x++) {
                int hi = x & 1 ? 0 : 16; uint32_t hv[4] = {0, 0, 0, 0};
                size_t a = at + (size_t)(z / k) * sw * sh * k * n / 2 + (size_t)(x / s) * (sh / 2) * n * k * s
                         + (size_t)(y >> 1) * n * k * s + (size_t)(z % k) * n * s + (size_t)((x % s) >> 1) * 2 * n + (y & 1);
                for (int j = 0; j < n; j++) hv[j] = (R.tex[a + 2 * j] >> hi) & 0xffff;
                texT[((size_t)z * h + y) * w + x] = n == 1 ? tex_t16(hv[0], fmt) : tex_tn(hv, fmt);
            }
}

// The bound texture's memory index of level L (see the header): banks alternate, 0x1011.. the offsets.
static size_t tex_at(int L)
{
    uint32_t a = PT(0x3010), bank = (a >> 20) & 1;
    if (L == 0) return (size_t)bank * TEXM_BANK + (size_t)(a & 0xfffff) * 2;
    return (size_t)(bank ^ (L & 1)) * TEXM_BANK + (size_t)(PT(0x1010 + L) & 0xfffff) * 2;
}
// The memory index 0x101E names: its offset (bits 19:0, in 2 words, as 0x1011's) in the bank level 0 isn't
// in, as level 1's: a detail texture's (tex_detail) and a bicubic texture's odd columns (tex_bicubic)
static size_t tex_at101e(void)
{
    uint32_t bank = ((PT(0x3010) >> 20) & 1) ^ 1;
    return (size_t)bank * TEXM_BANK + (size_t)(PT(0x101e) & 0xfffff) * 2;
}

// Decode what's bound into texT (as decoded already, unless memory changed): *plw, *plh the sides' log2, *pl
// the last level.  0x1005 (see the header): log2 W in bits 3:0, log2 H in 7:4 (2026-11-28: perfly binds its
// 128 x 64s with 0x7067, its 64 x 512s with 0x9096; a square's two are equal), the last level in 15:12.
// A bicubic texture (tex_bicubic): level 0 alone, its halves at 0x3010 and 0x101E's place, W at least 2.
static int tex_chain(int *plw, int *plh, int *pld, int *pl)
{
    int lw = 0, lh = 0, ld = 0, last = 0, t3 = tex_3d(), bc = tex_bc(); size_t at = 0, atb = 0;
    uint32_t bind = PT(0x1005);
    if (bind) {                                         // the texture bound (see the header)
        lw = bind & 0xf; lh = (bind >> 4) & 0xf;
        last = (bind >> 12) & 0xf;
        at = tex_at(0);
        if (t3) { ld = (bind >> 8) & 0xf; last = 0; }   // a 3D texture's D, level 0 alone (tex_level3)
        if (bc) { last = 0; atb = tex_at101e(); }       // a bicubic texture's odd columns
    } else {                                            // N x N
        int N = 1;
        if (!R.ntex || t3 || bc) return 0;
        while ((size_t)(2 * N * 2 * N / 2) <= R.ntex && N < 256) N *= 2;
        while (1 << lw < N) lw++;
        lh = lw;
    }
    int fmt = tex_fmt(), M = lw > lh ? lw : lh;
    if (t3) {
        if (lw + lh + ld == 0 || lw > TEX_NLOG || lh > TEX_NLOG || ld > TEX_NLOG || !R.tex
            || at + tex_words3(lw, lh, ld, fmt) > 2 * TEXM_BANK) return 0;
    } else if (bc) {                                    // (each half W / 2 x H)
        if (lw < 1 || lw > TEX_NLOG || lh > TEX_NLOG || !R.tex || at + tex_words(lw - 1, lh, 0, fmt) > 2 * TEXM_BANK
            || atb + tex_words(lw - 1, lh, 0, fmt) > 2 * TEXM_BANK) return 0;
    } else if (lw + lh == 0 || lw > TEX_NLOG || lh > TEX_NLOG || !R.tex || at + tex_words(lw, lh, 0, fmt) > 2 * TEXM_BANK) return 0;
    for (int L = 1; L <= last; L++)                     // (no further than 1 x 1 or memory's end)
        if (L > M || tex_at(L) + tex_words(lw, lh, L, fmt) + 2 > 2 * TEXM_BANK) { last = L - 1; break; }
    *plw = lw; *plh = lh; *pld = ld; *pl = last;
    static int klw, klh, kld, kt3, kbc, kf, kl; static size_t kat, katb; static uint32_t kgen;
    if (klw == lw && klh == lh && kld == ld && kt3 == t3 && kbc == bc && kat == at && katb == atb && kf == fmt && kl == last
        && kgen == R.texgen) return 1;
    klw = lw; klh = lh; kld = ld; kt3 = t3; kbc = bc; kat = at; katb = atb; kf = fmt; kl = last; kgen = R.texgen;
    if (t3) { tex_level3(at, lw, lh, ld, fmt); return 1; }
    if (bc) {
        tex_lay(texT, at, 1 << (lw - 1), 1 << lh, fmt, 1, 0);
        tex_lay(texT, atb, 1 << (lw - 1), 1 << lh, fmt, 1, 1);
        return 1;
    }
    tex_level(at, lw, lh, 0, fmt);
    for (int L = 1; L <= last; L++) tex_level(tex_at(L), lw, lh, L, fmt);
    return 1;
}

// 0x300B as raster.comp takes it (see the header): bits 1:0 the minification, bit 2 magnify linearly (any
// of 0x300B's bits 4:2: linear, sharpen and detail each start from the bilinear texel, tex_xmag)
static uint32_t tex_filter(void)
{
    uint32_t w = PT(0x300B);
    return (w & 3) | (w & 0x1c ? 4 : 0);
}

// The detail texture (tex_xmag), decoded into texD unless memory and its place are as they were: 256 x 256,
// level 0 alone, in the texture's own format (libGLcore checks the two formats are one:
// __venUseDetailTexture), at 0x101E's offset (bits 19:0, in 2 words, as 0x1011's) in the bank level 0
// isn't in, as level 1's (INFERRED 2026-12-06 from GLperf's detail test in gt6: its 256 x 256 downloaded
// with 0x3010 = 0x720264, bank 1, drawn with 0x101E = 0x20264 and level 0 at 0x3010 = 0x8C, bank 0; so
// both can be read at once, as trilinear reads levels L and L + 1; libGLcore's __venSetAddTexAdr takes
// 0x101E from one of two words of the detail's allocation, +0x28 or +0x2C, by a test on the base's
// allocation).  0 when it doesn't fit in texture memory.
static uint32_t texD[256 * 256];
static int tex_detail(int fmt)
{
    size_t at = tex_at101e();
    if (!R.tex || at + tex_words(8, 8, 0, fmt) > 2 * TEXM_BANK) return 0;
    static size_t kat = (size_t)-1; static int kf; static uint32_t kgen;
    if (kat == at && kf == fmt && kgen == R.texgen) return 1;
    kat = at; kf = fmt; kgen = R.texgen;
    tex_level_to(texD, at, 8, 8, 0, fmt);
    return 1;
}

// tex_pw: a coordinate plane's word, register r's 48 bits, signed, times 2^h (h below 0: down)
static int64_t tex_pw(int r, int h) { int64_t v = sxb(REG(r, 0), 48); return h < 0 ? v >> -h : v * ((int64_t)1 << h); }

// A 16.16 coordinate or step past 2^b, for its 32 bits to hold it over a whole triangle (tex_setup)
static int tex_far(int64_t q, int b) { q >>= b; return q != 0 && q != -1; }

static int tex_setup(Tex *t)
{
    int lw, lh, ld, last; if (!tex_chain(&lw, &lh, &ld, &last)) return 0;
    // The GEs scale S, T and R down by a power of two in a triangle that reaches 2^13 texels from its base, so that
    // the words hold them, and tell how far in 0x1004, S in bits 2:0, T in 5:3 and R in 8:6; the bind's word is back
    // after the triangle: 0, or 5 << 6 for a shadow texture (CONFIRMED 2026-12-24 from ge.u, the same in IRIX 6.2's
    // and 6.5.22's: 0xFFE66FA8 on, and 0xFFE74A20 on for the polygons that 0xFFE74848 scales, which masks no field:
    // shad sends 0x5FE, read as the 3 bits, GUESS; docs/re-raster.md "Large texture coordinates").  So a plane is
    // 2^shift times its word (tex_pw), a shadow texture's R 2^(shift - 5) times it, its r 2 R / W at 5.  What is
    // past 3 comes off W instead, for the products to stay in 64 bits.  Such a triangle divides at every pixel, and
    // so does a clamped texture's that starts 2^14 texels off or steps by 4 a pixel (tex_far): the stepped
    // coordinates wrap at 2^15, which a masked index doesn't show and a clamped one does
    uint32_t sc = PT(0x1004); int hs = sc & 7, ht = (sc >> 3) & 7, hr = (sc >> 6) & 7, hw;
    hr = tex_3d() ? hr : tex_fmt() == 6 ? hr - 5 : 0;
    int scaled = hs || ht || hr;
    hw = hs > ht ? hs : ht; if (hr > hw) hw = hr;
    hw = hw > 3 ? hw - 3 : 0; hs -= hw; ht -= hw; hr -= hw; hw = -hw;
    int64_t W0 = tex_pw(0x25, hw);
#define F_(r, h) tex_pw(r, h)
    // W at the start pixel may be 0 or less, in perspective: a triangle whose first vertex (its lowest or highest)
    // lies past the scissor's edge starts in the edge's row but in that vertex's column, which can lie outside the
    // triangle and beyond its plane's horizon (sgironwail's demo1: a ceiling's triangle at the window's top, drawn
    // white until 2026-12-24).  W at each pixel decides then (texel), and the start's coordinates go unused
    t->persp = F_(0x26, 0) != 0 || F_(0x27, 0) != 0;
    if (W0 <= 0) { if (!t->persp) return 0; W0 = 1; }
    int64_t k = TEX_K;
    int64_t q; int far = 0;
#define M_(v, b) (q = tdiv((v) * k, W0), far |= tex_far(q, b), (uint32_t)q)
    t->lw = lw; t->lh = lh; t->last = last; t->filt = tex_filter();
    // A 3D texture (tex_level3): r = R / W / 4 as u and v, wrapping, or clamped when 0x100A is set (GUESS, by
    // 0x1008 and 0x1009's rule: tex3d's are all 0)
    t->t3 = tex_3d(); t->ld = ld; t->cr = t->t3 && PT(0x100a) != 0;
    // Clamping (INFERRED 2026-11-28 from perfly's binds and the GEs' planes): 0x1008 / 0x1009 are 0, or
    // 0x80000 - W / 0x80000 - H, the latter with the axis clamped (shad's TX_CLAMP map: 0x7FE00 both).  The
    // GEs leave a clamped axis's coordinates as they are (perfly's 512 x 64 road, s clamped: u 0 .. 511 at its
    // corners, v 64 .. 127, its t wrapping and moved by a period as every wrapping axis is), so a clamped
    // index stays inside the level, nearest and bilinear alike (tex_ix): to the edge, no border.
    t->cs = PT(0x1008) != 0; t->ct = PT(0x1009) != 0;
    t->u0 = M_(F_(0x29, hs), 30); t->dux = M_(R.c * F_(0x2a, hs), 18); t->duy = M_(R.sg * F_(0x2b, hs), 18);
    t->v0 = M_(F_(0x2d, ht), 30); t->dvx = M_(R.c * F_(0x2e, ht), 18); t->dvy = M_(R.sg * F_(0x2f, ht), 18);
    t->shadow = tex_fmt() == 6;                         // r = 2 R / W in 24.8 (tex_shadow)
    t->sle = t->shadow && (PT(0x2001) & 1);             // (LEQUAL: shadow_pass)
    // A texture without alpha (INFERRED 2026-11-29 from GLQuake, build/quake/qt3): u.lo 6D's last word is 1
    // for a texture of 3 components and 0 for one of 4, and the GEs pass it to 0x418F (all 36,309 binds of
    // the session agree).  ge.u leaves the alpha bytes of RGB texels as whatever its register held, and
    // GLQuake draws its status bar, an RGB texture, with the alpha test on (GL_GREATER 0.666): read, those
    // bytes cut holes in it that GL (an RGB texture's alpha is 1) and the HLE's frames don't have.  So 1
    // keeps the fragment's alpha: it isn't multiplied by the texel's, for the alpha test or the blend; a
    // decal still mixes the colours by the texel's alpha (FITTED 2026-12-01 to SGI's images of newtoy's
    // round_pnts and tex_loop_blnd_2, docs/re-raster.md "A texture without alpha"; the reading until then,
    // the texels' alpha 1, drew those decals in the texture's colour alone).  The shadow texture's alpha is
    // 1; glDrawPixels' 1 (with 0x7200 = 0x600) has no texture to act on.
    t->noalpha = PT(0x418f) & 1;                        // (bit 1: alpha to one, ms_px)
    // Sharpen and detail (tex_xmag): 0x300B's bits 4:3, 1 sharpen and 2 detail (3 isn't sent: none here),
    // on a 2D colour texture; bit 2 detail's ADD, bit 5 the alpha left plain, bit 6 the colour, bits 11:9
    // the detail's level + 4
    uint32_t xf = PT(0x300b);
    t->xm = t->t3 || t->shadow ? 0 : (int)((xf >> 3) & 3);
    if (t->xm == 3 || (t->xm == 2 && !tex_detail(tex_fmt()))) t->xm = 0;
    t->xadd = (int)((xf >> 2) & 1); t->xalp = (int)((xf >> 5) & 1); t->xcol = (int)((xf >> 6) & 1);
    t->xlv = (int)((xf >> 9) & 7);
    for (int j = 0; t->xm && j < 32; j++) t->xtab[j] = PT((t->xm == 1 ? 0x2080u : 0x20a0u) + (uint32_t)j);
    t->bc = tex_bc();                                   // bicubic (tex_bicubic), whatever 0x300B says: its
    if (t->bc) t->xm = 0;                               // table
    for (int j = 0; t->bc && j < 64; j++) t->bctab[j] = PT(0x2080u + (uint32_t)j);
    int f = tex_fmt();                                  // the lookup table (tex_tlut): not a shadow
    t->tl = t->shadow ? 0 : tex_tlmode();               // texture's (GUESS)
    t->sel = tex_selc();                                // (a selection's I or I and A: an intensity
    t->tlk = f == 3 || f == 4 || f == 8 || t->sel ? TLK_I : f == 5 || f == 0xc ? TLK_RGB : TLK_RGBA;   // texture's)
    for (int j = 0; t->tl && j < 256; j++) t->tltab[j] = PT(0x2100u + (uint32_t)j);
    int rf = far; k = t->t3 ? TEX_K : (int64_t)1 << 9;  // (a shadow texture's r: 2 R / W in 24.8)
    t->r0 = M_(F_(0x31, hr), 30); t->drx = M_(R.c * F_(0x32, hr), 18); t->dry = M_(R.sg * F_(0x33, hr), 18);
    if (!t->t3) far = rf;                               // (R's words are a 3D or a shadow texture's alone)
    if (scaled || (far && (t->cs || t->ct || t->cr || t->shadow))) t->persp = 1;
    if (t->persp) {
        const int r0[4] = {0x29, 0x2d, 0x25, 0x31}, h[4] = {hs, ht, hw, hr};
        for (int i = 0; i < 4; i++) {
            t->pl[3 * i] = F_(r0[i], h[i]); t->pl[3 * i + 1] = R.c * F_(r0[i] + 1, h[i]); t->pl[3 * i + 2] = R.sg * F_(r0[i] + 2, h[i]);
        }
    }
#undef F_
#undef M_
    return 1;
}

// Level L: the nearest texel, or the 4 around (u, v), each component mixed in 12 bits by 8-bit fractions
// (tex.glsl's tex_bilinear).
// tex_ix: an index on a side of n, wrapped or clamped to the edge (cl), as tex.glsl's
static uint32_t tex_ix(int32_t c, uint32_t n, int cl)
{
    return cl ? (uint32_t)(c < 0 ? 0 : c > (int32_t)n - 1 ? (int32_t)n - 1 : c) : (uint32_t)c & (n - 1);
}
static uint32_t tex_near(const Tex *t, int L, uint32_t u, uint32_t v)
{
    uint32_t w = (uint32_t)tex_side(t->lw, L), h = (uint32_t)tex_side(t->lh, L);
    uint32_t x = tex_ix((int32_t)u >> (16 + L), w, t->cs), y = tex_ix((int32_t)v >> (16 + L), h, t->ct);
    return texT[tex_lbase(t->lw, t->lh, L) + y * w + x];
}
// A filtered texel: its four components, R, G, B and A, 12 bits each at bits 0, 16, 32 and 48.  The texture's
// bytes are widened to 12 bits, each x as x << 4 | x >> 4 (tex_x12), and mixed in 12 bits, each linear step
// rounded (tex_mix); the environment works in 12 bits.  INFERRED 2026-12-05 from SGI's gold frames, with the
// paper's "maximum RBGA texel resolution is 12-bits per component" (docs/re-raster.md "The texel's precision"):
// bytes mixed with each step truncated, as before, drew fly's textured terrain 1 or 2 / 255 too dark in 28% of
// the screen.
static uint64_t tex_x12(uint32_t t)
{
    uint64_t r = 0;
    for (int s = 0; s < 4; s++) { uint64_t x = (t >> (8 * s)) & 0xff; r |= (x << 4 | x >> 4) << (16 * s); }
    return r;
}
static uint64_t tex_mix(uint64_t a, uint64_t b, uint32_t f)     // each component (a (256 - f) + b f + 128) >> 8
{
    uint64_t r = 0;
    for (int s = 0; s < 64; s += 16) r |= ((((a >> s) & 0xfff) * (256 - f) + ((b >> s) & 0xfff) * f + 128) >> 8) << s;
    return r;
}
static uint64_t tex_bilinear(const Tex *t, int L, uint32_t u, uint32_t v)
{
    uint32_t w = (uint32_t)tex_side(t->lw, L), h = (uint32_t)tex_side(t->lh, L);
    uint32_t base = tex_lbase(t->lw, t->lh, L);
    int32_t uu = (int32_t)((uint32_t)((int32_t)u >> L) - 0x8000u), vv = (int32_t)((uint32_t)((int32_t)v >> L) - 0x8000u);
    int32_t xi = uu >> 16, yi = vv >> 16;               // (32-bit wrap-around, as the GPU's ints)
    uint32_t x0 = tex_ix(xi, w, t->cs), x1 = tex_ix(xi + 1, w, t->cs);
    uint32_t y0 = tex_ix(yi, h, t->ct) * w, y1 = tex_ix(yi + 1, h, t->ct) * w;
    uint32_t fx = (uint32_t)(uu >> 8) & 0xff, fy = (uint32_t)(vv >> 8) & 0xff;
    return tex_mix(tex_mix(tex_x12(texT[base + y0 + x0]), tex_x12(texT[base + y0 + x1]), fx),
                   tex_mix(tex_x12(texT[base + y1 + x0]), tex_x12(texT[base + y1 + x1]), fx), fy);
}

// Sharpen and detail (2026-12-06; docs/re-raster.md "Sharpen and detail"): the magnification filters of
// SGIS_sharpen_texture and SGIS_detail_texture (and IRIS GL's TX_SHARPEN), in 0x300B's bits 6:2 (CONFIRMED
// from IRIX 6.2 libGLcore's __venTexParameter): 0x18 nearest and 0x19 linear (bits 6:5 set: the plain
// filters), 2 sharpen (0x08; the alpha alone 0x48 and the colour alone 0x28: bit 6 leaves the colour plain,
// bit 5 the alpha), 5 detail ADD and 4 MODULATE (0x14, 0x10; the alpha alone with bit 6, the colour alone
// with bit 5), bits 11:9 the detail's level + 4 (GL_DETAIL_TEXTURE_LEVEL_SGIS, -4 to 0).  Both start from
// level 0's bilinear texel, Tb, and move it by k times a difference d, k from a table of 64 entries that the
// GEs load: sharpen's at passthroughs 0x2080-0x209F (u.hi 64, sent by u.hi 66), detail's at 0x20A0-0x20BF
// (u.hi 65, 67), entry i in word i / 2, bits 11:0 when even and 23:12 when odd.  An entry is m (signed,
// bits 11:2) and e (bits 1:0), k = m 2^(e - 9) (CONFIRMED from libGLcore's converter, sub_DB16970, which
// picks the e that holds both k and 1 - k: the hardware's sum is a lerp, (1 - k) Tb + k O).  The entry
// is the level of detail's: r << 2 | c from rho (16.16 level-0 texels a pixel, under 1 here), c = min(3,
// 15 - its top bit) and r its next 4 bits, rho >> (12 - c) (under 8 only at c = 3, rho under 1/16; rho 0,
// a point's, entry 3) (INFERRED from both libraries' tables: libGLcore's __venConvTable samples its spline
// at LOD -(c + (16 - r) / 8 - 2^(c - 6)) for r >= 8, IRIS GL's holds about log2 rho at every r and c, and
// -6.5 at rho 0, the F FITTED 2026-12-01 to SGI's image of newtoy's round_pnts).  libGLcore stores -F for
// sharpen and 2 F for detail, F its function of the LOD (SGIS's points; (0, 0) and (-4, 1) by default).
//   sharpen  O = level 1's bilinear texel (the last level's when there's no level 1: plain linear, GUESS:
//            GL's rule), d = O - Tb: T = (1 + F) Tb - F O
//   detail   O = the detail texture's bilinear texel (tex_detail), wrapping, at u, v << 4 - level (GL's
//            2^-L), d = O - 2048, T = Tb + F (2 O - 1) (ADD), or d = Tb (O - 2048) >> 12, T = Tb (1 +
//            F (2 O - 1)) (MODULATE) (GUESS: 1/2 as 2048, the product's >> 12)
// T = Tb + ((m d + 2^(s - 1)) >> s), s = 9 - e, clamped to 0..4095 (GUESS: the rounding), each component
// but those left plain.
static int xmag_index(uint32_t rho)                     // the table's entry for rho, or -1 (not magnified)
{
    if (rho >= 0x10000u) return -1;
    int c = rho ? 15 - (31 - __builtin_clz(rho)) : 3;
    if (c > 3) c = 3;
    return (int)(rho >> (12 - c)) << 2 | c;
}
static uint64_t tex_bilinear_d(uint32_t u, uint32_t v) // the detail texture's (texD), wrapping, as tex_bilinear
{
    int32_t uu = (int32_t)(u - 0x8000u), vv = (int32_t)(v - 0x8000u);
    uint32_t x0 = (uint32_t)(uu >> 16) & 255, x1 = (x0 + 1) & 255;
    uint32_t y0 = ((uint32_t)(vv >> 16) & 255) << 8, y1 = (y0 + 256) & 0xff00;
    uint32_t fx = (uint32_t)(uu >> 8) & 0xff, fy = (uint32_t)(vv >> 8) & 0xff;
    return tex_mix(tex_mix(tex_x12(texD[y0 + x0]), tex_x12(texD[y0 + x1]), fx),
                   tex_mix(tex_x12(texD[y1 + x0]), tex_x12(texD[y1 + x1]), fx), fy);
}
static uint64_t tex_xmag(const Tex *t, uint64_t b, uint32_t u, uint32_t v, uint32_t rho)
{
    int i = xmag_index(rho);
    if (i < 0) return b;
    uint32_t c = (t->xtab[i >> 1] >> (i & 1 ? 12 : 0)) & 0xfff;
    int64_t m = (int64_t)((c >> 2) & 0x3ff) - (c & 0x800 ? 0x400 : 0);
    int s = 9 - (int)(c & 3), sh = 4 - t->xlv;
    uint64_t o = t->xm == 1 ? tex_bilinear(t, t->last < 1 ? t->last : 1, u, v)
               : sh >= 0 ? tex_bilinear_d(u << sh, v << sh)
               : tex_bilinear_d((uint32_t)((int32_t)u >> -sh), (uint32_t)((int32_t)v >> -sh));
    uint64_t r = 0;
    for (int ch = 0; ch < 4; ch++) {
        int64_t B = (int64_t)((b >> (16 * ch)) & 0xfff), O = (int64_t)((o >> (16 * ch)) & 0xfff), T = B;
        if (!(ch < 3 ? t->xcol : t->xalp)) {
            int64_t d = t->xm == 1 ? O - B : t->xadd ? O - 2048 : (B * (O - 2048)) >> 12;
            T = B + ((m * d + ((int64_t)1 << (s - 1))) >> s);
            T = T < 0 ? 0 : T > 4095 ? 4095 : T;
        }
        r |= (uint64_t)T << (16 * ch);
    }
    return r;
}

// lambda in 8.8 from rho in 16.16 level-0 texels a pixel (the header); 0 for magnification
static int tex_lambda(uint32_t rho)
{
    if (rho <= 0x10000u) return 0;
    int m = 31 - __builtin_clz(rho);
    return (m - 16) << 8 | (int)((rho >> (m - 8)) & 0xff);
}

// A 3D texture's texel at (u, v, r) (tex_level3): the nearest, or linear, the bilinear texels of the two
// slices around r - 1/2 mixed by its 8-bit fraction (GUESS: GL's rule, in the 2D filter's 12-bit arithmetic;
// tex3d's filter is linear both ways, 0x300B = 0x65)
static uint32_t tex3_near(const Tex *t, uint32_t u, uint32_t v, uint32_t r)
{
    uint32_t w = 1u << t->lw, h = 1u << t->lh, d = 1u << t->ld;
    uint32_t x = tex_ix((int32_t)u >> 16, w, t->cs), y = tex_ix((int32_t)v >> 16, h, t->ct), z = tex_ix((int32_t)r >> 16, d, t->cr);
    return texT[(z * h + y) * w + x];
}
static uint64_t tex3_linear(const Tex *t, uint32_t u, uint32_t v, uint32_t r)
{
    uint32_t w = 1u << t->lw, h = 1u << t->lh, d = 1u << t->ld;
    int32_t uu = (int32_t)(u - 0x8000u), vv = (int32_t)(v - 0x8000u), rr = (int32_t)(r - 0x8000u);
    int32_t xi = uu >> 16, yi = vv >> 16, zi = rr >> 16;
    uint32_t x0 = tex_ix(xi, w, t->cs), x1 = tex_ix(xi + 1, w, t->cs);
    uint32_t y0 = tex_ix(yi, h, t->ct) * w, y1 = tex_ix(yi + 1, h, t->ct) * w;
    uint32_t z0 = tex_ix(zi, d, t->cr) * w * h, z1 = tex_ix(zi + 1, d, t->cr) * w * h;
    uint32_t fx = (uint32_t)(uu >> 8) & 0xff, fy = (uint32_t)(vv >> 8) & 0xff, fz = (uint32_t)(rr >> 8) & 0xff;
#define X12(i) tex_x12(texT[i])
    uint64_t a = tex_mix(tex_mix(X12(z0 + y0 + x0), X12(z0 + y0 + x1), fx), tex_mix(X12(z0 + y1 + x0), X12(z0 + y1 + x1), fx), fy);
    uint64_t b = tex_mix(tex_mix(X12(z1 + y0 + x0), X12(z1 + y0 + x1), fx), tex_mix(X12(z1 + y1 + x0), X12(z1 + y1 + x1), fx), fy);
#undef X12
    return tex_mix(a, b, fz);
}

// Bicubic textures (2026-12-07; docs/re-raster.md "Bicubic textures").  IRIS GL's TX_BICUBIC (0x230), a
// texture's TX_MINFILTER or TX_MAGFILTER, has libgl lay the whole texture out for the bicubic filter
// (CONFIRMED from IRIX 5.3's libgl: texdef sets a flag for TX_BICUBIC, TX_BICUBIC_GEQUAL or _LEQUAL as either
// filter, and sub_F18354C packs the texture): no mipmaps, 0x7200 = 0x100 | the type (tex_bc), 0x1005 the
// whole W x H, 0x300B = 0 with TX_BICUBIC both ways (each filter's field left 0), and the texture in two
// halves, the even columns at 0x3010 and the odd ones at 0x101E's place (tex_at101e, a detail texture's),
// each laid out as an ordinary W / 2 x H level whose strips are half as wide, 32 columns of the half for the
// 16-bit formats and 16 for the others, texel (x, y) of half h the texture's (2 x + h, y) (tex_lay: libgl's
// loops, CONFIRMED).  0x1003 is 4 for a bicubic 16-bit format and 3 for the others where an ordinary 2D
// texture has 5 and 4 (and a 3D one 0x33, 0x23 and 0x22): log2 of a strip's column pairs, with a 3D
// texture's interleaved slices' in bits 7:4 (INFERRED from the layouts; not read here).  The GEs pass the
// bind and the table through and send a bicubic texture's draws the planes they send an ordinary bind's
// (CONFIRMED 2026-12-07 by injection into repipe's GEs in gt6 172:80): the filter is the raster's.  Its
// table is 0x2080-0x20BF (u.hi 64 / 65, sent by u.hi 66 / 67: SGI's cp_bicubictableentriesone / two, the
// registers sharpen's and detail's tables reuse): group k (0-31) in words 0x2080 + 2 k and 0x2081 + 2 k, the
// weights of the taps at -1 and 0 in the first's bits 11:0 and 23:12, of +1 and +2 in the second's, signed
// 12 bits, 2048 = 1, for the fraction f = (2 k + 1) / 128 (CONFIRMED by extraction: libgl's default table is
// round(2048 c(t)) of the cubic with B = 0 and C = 1 at those f, group 0's tap 0 2047; TX_BICUBIC_FILTER's B
// and C make another).  The filter (GUESS beyond the table's meaning): the 4 x 4 texels around (u, v) - half
// a texel, wrapping or clamped as bilinear's (tex_ix), at every level of detail; the fraction's top 6 bits
// a phase p, its weights group p's for p < 32 and group 63 - p's reversed for p >= 32 (32 groups hold f <
// 1/2 alone: a symmetric kernel's weights for 1 - f are those for f reversed, INFERRED); each row's four
// texels summed with the x weights and rounded to 12 bits, (s + 1024) >> 11, then the four rows with the y
// weights the same way, clamped to 0..4095.
static int32_t sx12(uint32_t x) { return (int32_t)(x << 20) >> 20; }
static void bc_weights(const Tex *t, uint32_t c, int32_t w[4])       // c: 16.16, half a texel back
{
    int p = (int)((c >> 10) & 63), k = p < 32 ? p : 63 - p;
    uint32_t a = t->bctab[2 * k], b = t->bctab[2 * k + 1];
    int32_t g[4] = {sx12(a), sx12(a >> 12), sx12(b), sx12(b >> 12)};
    for (int i = 0; i < 4; i++) w[i] = g[p < 32 ? i : 3 - i];
}
static uint64_t tex_bicubic(const Tex *t, uint32_t u, uint32_t v)
{
    uint32_t w = 1u << t->lw, h = 1u << t->lh;
    int32_t uu = (int32_t)(u - 0x8000u), vv = (int32_t)(v - 0x8000u), xi = uu >> 16, yi = vv >> 16;
    int32_t wx[4], wy[4]; uint32_t xs[4], ys[4];
    bc_weights(t, (uint32_t)uu, wx); bc_weights(t, (uint32_t)vv, wy);
    for (int i = 0; i < 4; i++) { xs[i] = tex_ix(xi - 1 + i, w, t->cs); ys[i] = tex_ix(yi - 1 + i, h, t->ct) * w; }
    uint64_t r = 0;
    for (int ch = 0; ch < 64; ch += 16) {
        int32_t s = 0;
        for (int j = 0; j < 4; j++) {
            int32_t rs = 0;
            for (int i = 0; i < 4; i++) rs += wx[i] * (int32_t)((tex_x12(texT[ys[j] + xs[i]]) >> ch) & 0xfff);
            s += wy[j] * ((rs + 1024) >> 11);
        }
        s = (s + 1024) >> 11;
        r |= (uint64_t)(s < 0 ? 0 : s > 4095 ? 4095 : s) << ch;
    }
    return r;
}

static uint64_t tex_sample(const Tex *t, uint32_t u, uint32_t v, uint32_t r, uint32_t rho)
{
    int lam = tex_lambda(rho), mn = (int)(t->filt & 3);
    if (t->bc) return tex_bicubic(t, u, v);
    if (t->t3) return (lam == 0 ? t->filt & 4 : (uint32_t)mn) ? tex3_linear(t, u, v, r) : tex_x12(tex3_near(t, u, v, r));
    if (lam == 0) {                                     // (magnified: sharpen and detail, tex_xmag)
        if (!(t->filt & 4)) return tex_x12(tex_near(t, 0, u, v));
        uint64_t b = tex_bilinear(t, 0, u, v);
        return t->xm ? tex_xmag(t, b, u, v, rho) : b;
    }
    if (mn >= 2 && t->last) {                           // trilinear
        int L = lam >> 8;
        if (L >= t->last) return tex_bilinear(t, t->last, u, v);
        return tex_mix(tex_bilinear(t, L, u, v), tex_bilinear(t, L + 1, u, v), (uint32_t)lam & 0xff);
    }
    int L = (lam + 128) >> 8;
    if (L > t->last) L = t->last;
    return mn ? tex_bilinear(t, L, u, v) : tex_x12(tex_near(t, L, u, v));
}

static uint32_t tex_abs(uint32_t a) { return (int32_t)a < 0 ? 0u - a : a; }

// A shadow texture (format 6, tex_fmt; raster.comp tex_shadow, word for word).  INFERRED 2026-11-15 from shad
// (IRIX 6.2's "Fast Shadows": its depth from the light, copied into a TX_I_16 texture, tex_copy, then drawn with
// TX_BILINEAR_GEQUAL and texgen): its triangles carry a fourth plane after S, T and W, R in 0x31-0x34, and 2 R / W
// equals the depth texel at (S / W / 4, T / W / 4) on the lit surfaces (5,022 of 26,950 triangles' start pixels
// exactly 2.00, the bulk within 3%), texel - 2 R / W 0 to +50 there (shad's polygon offset), negative where
// something nearer the light hides the pixel.  So r = 2 R / W, and a texel passes when texel >= r (GEQUAL; the
// other way round the lit surfaces would fail).  INFERRED 2026-12-05 from SGI's gold frame of shad
// (build/diag62/usr/diags/RE/gold/fbshad.ven1, drawn by the hardware; its three lights are red, green and blue
// passes added together, so each component's value over its shade is that light's result at the pixel): r is
// compared in whole texel units, texel >= floor(2 R / W) (the knot's lit faces, where the texel and r are
// within one unit, came out shadowed by up to 14/255 with the fraction kept: pixels past 4/255 40 -> 6); and
// with a filter (0x300B, as tex_filter) the 4 texels around (u, v) are mixed as a colour texture's are, each
// 4095 if it passes and 0 if not, in 12 bits by the 8-bit fractions (tex_mix; percentage-closer, TX_BICUBIC_GEQUAL
// drawn this way too): mixed in bytes and widened, the penumbras were up to 3/255 off (pixels past 1/255 513 ->
// 328, mixed in bytes and rounded 356).  GUESS: r's fraction is 8 bits (24.8); texels outside clamped to the
// edge (shad asks TX_CLAMP; 0x1008-0x100A aren't decoded).  The result an intensity, alpha 4095, through the
// environment (shad: modulate).  OPEN: the penumbras' remaining 1 to 3/255, ours lighter as often as darker, are
// the fractions: where two texels pass, SGI's fraction is on average 0.7/256 of a texel below ours (no relation to
// the distance from the triangle's first pixel or to the coordinate seen).
// LEQUAL (2026-12-07): IRIX 5.3 libgl's bind (0x0F1AB900) sets word 27 to 1 when TX_MINFILTER or
// TX_MAGFILTER is TX_BILINEAR_LEQUAL (0x2C0) or TX_BICUBIC_LEQUAL (0x2A0), else 0 (CONFIRMED from its code),
// and the GEs write word 27 to 0x2001 (CONFIRMED by injection into repipe's GEs in shad's state): 0x2001 bit 0
// is the comparison, a texel passing under LEQUAL when texel <= floor(r) (GUESS: GEQUAL's rule turned round,
// a tie passing either way).  A bicubic shadow texture (0x7200 = 0x500, tex_bc; libgl's TX_BICUBIC_GEQUAL /
// LEQUAL, CONFIRMED from its code): the 4 x 4 texels around (u, v) - half a texel, clamped to the edge, each
// 4095 if it passes and 0 if not, filtered by the bicubic table as tex_bicubic filters a colour texture's
// texels (GUESS: the bilinear filter's percentage-closer rule with the bicubic weights).
static int shadow_pass(uint32_t t, int32_t r, int le)
{
    int32_t a = (int32_t)((t & 0xffff) << 8), b = r & ~0xff;
    return le ? a <= b : a >= b;
}
static uint64_t shadow_tex(uint32_t t, int32_t r, int le)
{
    return shadow_pass(t, r, le) ? 0x0fff0fff0fff0fffull : 0x0fff000000000000ull;
}
static int clampi(int v, int lo, int hi) { return v < lo ? lo : v > hi ? hi : v; }
static uint64_t tex_shadow(const Tex *t, uint32_t u, uint32_t v, int32_t r)
{
    uint32_t tw = 1u << t->lw;                          // (its width: the stride)
    int n1 = (int)tw - 1, m1 = (1 << t->lh) - 1, le = t->sle;
    if (t->bc) {                                        // bicubic: tex_bicubic's arithmetic on the
        int32_t uu = (int32_t)(u - 0x8000u), vv = (int32_t)(v - 0x8000u), xi = uu >> 16, yi = vv >> 16;
        int32_t wx[4], wy[4], s = 0;                    // passes, one channel
        bc_weights(t, (uint32_t)uu, wx); bc_weights(t, (uint32_t)vv, wy);
        for (int j = 0; j < 4; j++) {
            uint32_t y = (uint32_t)clampi(yi - 1 + j, 0, m1) * tw;
            int32_t rs = 0;
            for (int i = 0; i < 4; i++)
                if (shadow_pass(texT[y + (uint32_t)clampi(xi - 1 + i, 0, n1)], r, le)) rs += wx[i] * 4095;
            s += wy[j] * ((rs + 1024) >> 11);
        }
        s = (s + 1024) >> 11;
        uint64_t c = (uint64_t)(s < 0 ? 0 : s > 4095 ? 4095 : s);
        return c | c << 16 | c << 32 | 0x0fffull << 48;
    }
    if (!(t->filt & 7)) {
        uint32_t x = (uint32_t)clampi((int32_t)u >> 16, 0, n1), y = (uint32_t)clampi((int32_t)v >> 16, 0, m1);
        return shadow_tex(texT[y * tw + x], r, le);
    }
    int32_t uu = (int32_t)u - 0x8000, vv = (int32_t)v - 0x8000, xi = uu >> 16, yi = vv >> 16;
    uint32_t fx = (uint32_t)(uu >> 8) & 0xff, fy = (uint32_t)(vv >> 8) & 0xff;
    uint32_t x0 = (uint32_t)clampi(xi, 0, n1), x1 = (uint32_t)clampi(xi + 1, 0, n1);
    uint32_t y0 = (uint32_t)clampi(yi, 0, m1) * tw, y1 = (uint32_t)clampi(yi + 1, 0, m1) * tw;
    return tex_mix(tex_mix(shadow_tex(texT[y0 + x0], r, le), shadow_tex(texT[y0 + x1], r, le), fx),
                   tex_mix(shadow_tex(texT[y1 + x0], r, le), shadow_tex(texT[y1 + x1], r, le), fx), fy);
}

// The texture lookup table (2026-12-07; docs/re-raster.md "Texture lookup tables"): IRIS GL's tlutdef
// and tlutbind, IRIX 6.2's SGI_texture_color_table.  The GEs keep the 256 words u.hi 62 sends (32 a
// command) and write them to 0x2100-0x21FF at u.hi 63 (ge.u's GE_XLATETABLEENTRIES and
// GE_SENDXLATETABLE, sub_FFEE48E8 and sub_FFEE4970: CONFIRMED), and again from the context's copy
// when a context is activated (GE_ACT_CONTEXT, sub_FFE8D0D0: CONFIRMED).  Entry e is in the
// half e & 1 of 0x2100 + (e >> 1), A << 8 | R (an intensity table's I), and of 0x2180 + (e >> 1),
// B << 8 | G (CONFIRMED from the packers: libgl's gl_g_tlutdef for 3 and 4 components and
// libGLcore's identity fills, which put e's own value in entry e; the bytes' names INFERRED from
// IRIS GL's 0xAABBGGRR words).  0x7200 bits 5:4 are the mode: 1 an intensity table (tlutdef's 2
// components; libgl sends 0x2100-0x217F alone), 2 RGB, 3 RGBA (tex_tlmode).  What the lookup does
// follows SGI's tlutdef(3G) table (INFERRED): after the filter, a component's 12 bits looked up by
// their top 8 (truncated: GUESS; texdef(3G)'s BUGS: the table takes 8 bits) and the entry's byte
// widened to 12 bits as x << 4 | x >> 4 (GUESS, as the texels' bytes);
//   mode 1: an intensity format's I looks up R (into R, G and B) and its A looks up A; the colour
//           formats pass through;
//   mode 2: each of R, G and B looks up its own (an intensity format's I all three), A as it was,
//           where 0x418F is 1 (libgl leaves it nc & 1, and tlutdef's table passes 2- and
//           4-component textures through: INFERRED);
//   mode 3: each of R, G, B looks up its own and A looks up A, by B in RGB_5 and RGB_12, which have
//           no alpha (tlutdef's "R,G,B,B": INFERRED).
static uint32_t tl_byte(const Tex *t, uint32_t c, int hi, int sh)  // entry c >> 4's byte: 0x2100's (hi 0)
{                                                                   // or 0x2180's, bits sh + 7:sh of the half
    uint32_t e = c >> 4, w = t->tltab[(hi ? 128 : 0) + (e >> 1)];
    uint32_t x = (w >> ((e & 1) * 16 + (uint32_t)sh)) & 0xff;
    return x << 4 | x >> 4;
}
static uint64_t tex_tlut(const Tex *t, uint64_t T)
{
    uint32_t r = T & 0xfff, g = (T >> 16) & 0xfff, b = (T >> 32) & 0xfff, a = (T >> 48) & 0xfff;
    if (t->tl == 1) {
        if (t->tlk != TLK_I) return T;
        r = g = b = tl_byte(t, r, 0, 0); a = tl_byte(t, a, 0, 8);
    } else if (t->tl == 2) {
        if (!t->noalpha) return T;
        r = tl_byte(t, r, 0, 0); g = tl_byte(t, g, 1, 0); b = tl_byte(t, b, 1, 8);
    } else {
        a = tl_byte(t, t->tlk == TLK_RGB ? b : a, 0, 8);
        r = tl_byte(t, r, 0, 0); g = tl_byte(t, g, 1, 0); b = tl_byte(t, b, 1, 8);
    }
    return (uint64_t)r | (uint64_t)g << 16 | (uint64_t)b << 32 | (uint64_t)a << 48;
}

// TV_COMPONENT_SELECT's field (tex_selc's code sc, after the filter: tex.glsl tex_sel, word for word):
// I from channel sc & 3 into R, G and B, A from the channel above it (sc bit 2) or I
static uint64_t tex_sel(int sc, uint64_t T)
{
    int c = sc & 3;
    uint64_t i = (T >> (16 * c)) & 0xfff, a = sc & 4 ? (T >> (16 * (c + 1))) & 0xfff : i;
    return i | i << 16 | i << 32 | a << 48;
}

// A pixel's coordinate, 16.16, as 32 bits: cut, the axis wrapping; clamped, held to 2^14 texels, past any side
static uint32_t tex_c32(int64_t c, int cl)
{
    return (uint32_t)(!cl ? c : c < -(1 << 30) ? -(1 << 30) : c > 1 << 30 ? 1 << 30 : c);
}

static uint64_t texel(int64_t x, int64_t y, const Tex *t, uint64_t w)     // the texel at a pixel, filtered
{
    int64_t x0 = unx(w & 0x1fff), y0 = sy(w);
    uint32_t u = (uint32_t)(t->u0 + t->dux * (uint32_t)(x - x0) + t->duy * (uint32_t)(y - y0));
    uint32_t v = (uint32_t)(t->v0 + t->dvx * (uint32_t)(x - x0) + t->dvy * (uint32_t)(y - y0));
    int32_t r = (int32_t)(t->r0 + t->drx * (uint32_t)(x - x0) + t->dry * (uint32_t)(y - y0));   // (tex_shadow)
    uint32_t rho = 0;
    if (t->persp) {                                     // S / W at this pixel (W <= 0: texel 0, GUESS)
        const int64_t *l = t->pl; int64_t dx = x - x0, dy = y - y0, k = TEX_K;
        int64_t wp = l[6] + l[7] * dx + l[8] * dy;
        int64_t us = wp > 0 ? tdiv((l[0] + l[1] * dx + l[2] * dy) * k, wp) : 0;
        int64_t vs = wp > 0 ? tdiv((l[3] + l[4] * dx + l[5] * dy) * k, wp) : 0;
        u = tex_c32(us, t->cs || t->shadow); v = tex_c32(vs, t->ct || t->shadow);
        int64_t rs = 0;
        if (t->shadow) {                                // R / W: 2 R / W in 24.8
            rs = wp > 0 ? tdiv((l[9] + l[10] * dx + l[11] * dy) * 512, wp) : 0;
            r = rs < INT32_MIN ? INT32_MIN : rs > INT32_MAX ? INT32_MAX : (int32_t)rs;
        } else if (t->t3) {                             // a 3D texture's: R / W / 4, as S's
            rs = wp > 0 ? tdiv((l[9] + l[10] * dx + l[11] * dy) * k, wp) : 0;
            r = (int32_t)tex_c32(rs, t->cr);
        }
        if (t->filt | t->last) {                        // d(S/W)/dx = (dS/dx - (S/W) dW/dx) / W, the worst of
            int64_t n[6] = {l[1] * k - us * l[7], l[2] * k - us * l[8], l[4] * k - vs * l[7], l[5] * k - vs * l[8],
                            l[10] * k - rs * l[7], l[11] * k - rs * l[8]};
            int64_t mx = 0;                             // the four (a 3D texture's six, GUESS: GL's): one divide
            for (int i = 0; i < (t->ld ? 6 : 4); i++) { int64_t a = n[i] < 0 ? -n[i] : n[i]; if (a > mx) mx = a; }
            mx = wp > 0 ? mx / wp : 0;
            rho = mx > 0x7fffffff ? 0x7fffffffu : (uint32_t)mx;
        }
    } else if (t->filt | t->last) {
        rho = tex_abs(t->dux);
        if (tex_abs(t->duy) > rho) rho = tex_abs(t->duy);
        if (tex_abs(t->dvx) > rho) rho = tex_abs(t->dvx);
        if (tex_abs(t->dvy) > rho) rho = tex_abs(t->dvy);
        if (t->ld && tex_abs(t->drx) > rho) rho = tex_abs(t->drx);  // (a 3D texture of depth 1 samples
        if (t->ld && tex_abs(t->dry) > rho) rho = tex_abs(t->dry);  // as a 2D one: raster.comp's rule)
    }
    if (t->shadow) return tex_shadow(t, u, v, r);
    uint64_t T = tex_sample(t, u, v, (uint32_t)r, rho);
    if (t->sel) T = tex_sel(t->sel, T);
    return t->tl ? tex_tlut(t, T) : T;
}

// A label (the font with GL_SRC_ALPHA blending, as buttonfly's): its intensity modulating the flat colour,
// its alpha over the buffer, in this one formula.  Any other texture goes through poly's: the colour
// planes times the texel, then the blend program.  Each channel takes the texel's own (2026-12-07: an
// IA_8 texel is grey, I in all three, but for a lookup table's colours, tex_tlut; GUESS, as the rule)
// label_mix: the colour c and the texel T over the stored dst (R, G, B, A), into out; texel_put: the
// pixel (x, y) of a label
static void label_mix(const int64_t c[3], uint64_t T, const int64_t dst[4], int64_t out[4])
{
    int64_t A = (int64_t)((T >> 48) & 0xfff);
    for (int k = 0; k < 3; k++)
        out[k] = (c[k] * (int64_t)((T >> (16 * k)) & 0xfff) / 4095 * A + dst[k] * (4095 - A)) / 4095;
    out[3] = (A * A + dst[3] * (4095 - A)) / 4095;      // (A's lane: the same blend, its source alpha A)
}
static void texel_put(int64_t x, int64_t y, const Tex *t, const int64_t l12[3], uint64_t w)
{
    if (x < 0 || x >= W || y < 0 || y >= H) return;
    uint64_t T = texel(x, y, t, w);
    int q = (int)((H - 1 - y) * W + x) + op_buf() * NPIX;
    int64_t dst[4] = {R.l12[q][0], R.l12[q][1], R.l12[q][2], R.al[q]}, out[4];
    label_mix(l12, T, dst, out);
    put12(x, y, out, -1, out[3]);
}

// a stencil op on the stencil *st (a pixel's or a sample's; see the header): 0 keep, 1 zero, 2
// replace (ref), 3 incr, 4 decr, 5 invert, through the write mask
static void stencil_apply(uint8_t *st, int op, uint32_t sw, uint8_t wm)
{
    int v = *st, n = op == 1 ? 0 : op == 2 ? (int)((sw >> 16) & 0xff) : op == 3 ? (v < 255 ? v + 1 : 255)
          : op == 4 ? (v > 0 ? v - 1 : 0) : op == 5 ? (~v & 0xff) : v;
    *st = (uint8_t)((v & ~wm) | (n & wm));
}
// The stencil test of the state sw (0x8003: the func in bits 2:0, the ref in 23:16, the mask in
// 31:24) at the stored stencil v (a pixel's or a sample's): ref & mask f v & mask
static int st_cmp(uint32_t sw, int v) { int m = (sw >> 24) & 0xff; return cmp(sw & 7, (sw >> 16) & m, v & m); }

// An XY_Image span's pixels, an image's or a copy's references, go through the image engines' part
// of the fragment stage (2026-12-05, INFERRED from what ge.u sends: docs/re-raster.md "Images'
// fragment operations"): the stencil test and its ops (0x8000 bit 12, 0x8003, 0x8004's write mask),
// then the 0x8044 program's blending, logic op and colour mask, as for a primitive's fragment
// (frag_px).  IRIX 5.3's and 6.2's ge.u load them for an image and for a copy as for a triangle; an
// OpenGL image under the alpha test, the depth test, fog or ge.u's own TEXTURE_1D / 2D flags (u.lo
// 98 0x0DE0 / 0x0DE1, which libGLcore never sends: a bound texture alone leaves XY_Image) they draw
// as one-pixel primitives through the whole stage instead (prim; CONFIRMED by injection), XY_Image
// having no depth or texture planes, and a copy goes as XY_Image under those too, which then don't
// apply.  The source alpha, blended and written as the colour, is the pixel's field 3, a reference's
// the alpha its source pixel has (the copy takes the pixel words whole: INFERRED 2026-12-06; 4095,
// no alpha planes kept, until then).  img_begin takes the state at the XY_Image, img_put draws a pixel
// through it.
static struct { int blend, son, cm_on, lop, wbuf; Blend bl; uint32_t sw; uint8_t swm; int64_t cm[4]; } IB;
static void img_begin(void)
{
    IB.blend = !ci_mode() && !R.popw && blend_state(&IB.bl);
    IB.son = (PT(0x8000) >> 12) & 1; IB.sw = PT(0x8003); IB.swm = (uint8_t)(PT(0x8004) >> 6);
    IB.cm_on = mask_state(IB.cm);
    IB.wbuf = draw_buf();
    IB.lop = logic_op();                               // (in the plane state too: plane_put)
}
// pixel (x, y): its 12-bit colour v (an index in v[0] when ci >= 0) and alpha a
static void img_put(int64_t x, int64_t y, const int64_t v[3], int64_t a, int ci)
{
    if (x < 0 || x >= W || y < 0 || y >= H) return;
    int p = (int)((H - 1 - y) * W + x);
    if (clip_fail(p)) return;                            // (before the tests: frag_px)
    if (IB.son) {
        uint32_t sw = IB.sw; int pass = st_cmp(sw, R.st[p]);
        stencil_apply(&R.st[p], pass ? (sw >> 9) & 7 : (sw >> 3) & 7, sw, IB.swm);   // (zpass: no depth
        if (!pass) return;                                                         // test)
    }
    if (IB.wbuf == 3) return;
    int64_t col[4] = {v[0], v[1], v[2], a};
    R.wbuf = IB.wbuf; R.lop = IB.lop; R.cm_on = IB.cm_on; memcpy(R.cm, IB.cm, sizeof R.cm);   // (put's)
    if (IB.blend && ci < 0) {
        int q = p + op_buf() * NPIX;
        int64_t dst[4] = {R.l12[q][0], R.l12[q][1], R.l12[q][2], R.al[q]};
        blend_px(&IB.bl, col, dst);
    }
    put12(x, y, col, ci, col[3]);
    R.wbuf = R.dbuf; R.cm_on = 0; R.lop = -1;
}

// A copy onto itself (glCopyPixels with the raster position on its own source, from the buffer
// glReadBuffer names to the ones glDrawBuffer names): docs/re-raster.md "Copies onto themselves".
// IRIX 6.2's ge.u (CONFIRMED from its code: sub_FFEADAB0 decides, sub_FFEAD778 sends, sub_FFE97930
// builds) sends no read but an op-0 rectangle over the copy's area under a program of its own from
// 0x8040, which runs on past 0x8043 into the draw program's place when it is long: one part for each
// buffer written, each from one of three builders by ge.u's blend mode [0x3388] (entries inverted, A
// a word's high half, B its low; B bit 4 reads buffer B & 1, and B & 0x7e = 0x20 writes it, the
// function in bits 11:7; s the source [0x33D0], d the destination [0x33C8], the same in every part,
// w the buffer the part writes):
//   plain (FFE970D8)  360C 001s, then 0000 81Aw, or under a colour mask 0F0C 019w 0000 8FAw
//   logic (FFE971C8)  360C 001d 360C 019s, then 0000 (f << 7 | 0x20 | w), or 0F0C (f << 7 | 0x10 | w)
//                     0000 8FAw: f the logic op, or 28 / 29 min / max (glBlendEquationEXT's)
//   blend (FFE972D8)  [8000 001d] [4000 001s] F(sfactor) 001s [3224 0C9d 0D0C 0E1s] F(dfactor) 019d,
//                     then 0000 08Aw, or 0F0C 089w 0000 8FAw: ADD, whatever glBlendEquationEXT says
//                     (the builder writes no other equation)
// 8000 001d loads the destination into a register for a destination factor on the source (DC, MDC,
// DA, MDA), 4000 001s the source for a source factor on the destination or for saturate, whose
// program adds the bracketed pairs, F(dfactor) taking 0F9d; IRIS GL's BF_MIN / BF_MAX as sfactor
// make it 360C 001s 360C 0C9d F(dfactor) 0E1d / 0E9d.  A factor pair's A is use << 12 | operand << 8
// | 0x0C (0x0C a stored pixel, where a draw program's factors have 0x04, the fragment): use 0 zero, 2
// the operand, 3 one minus it; operand 6 none, 2 / 3 the pixel's own alpha / colour (s's for sfactor,
// d's for dfactor), 8 / 9 the source register's, 0xA / 0xB the destination register's, 0xC / 0xD the
// constant's (ge.u's jump tables at 0xFFEFB5EC and 0xFFEFB620).  The model draws each part as an
// image of buffer s's pixels into w through the image engines' part of the fragment stage (img_put)
// with the part's own blending, logic op and merge: s and d are the buffers of its operand pairs (a
// blend's sfactor pair reads s and its dfactor pair d, a logic op's first pair d and its second s, a
// plain copy's one pair s); blending and the logic op take d's pixel where d isn't w (each part of
// a FRONT_AND_BACK copy but d's own: INFERRED from the program, probe so4), the merge w's; the parts
// go over the rectangle in turn, so a later part reads what an earlier one wrote (GUESS: the order
// the hardware runs a pixel's pairs in).  The rectangle as the GEs send it, not cut to the scissor
// (probe so4; an op-0 rectangle's rule, GUESS for the raster stage: ge.u cuts a glClear's rectangle
// to the scissor itself, this one not), y signed as a read's, cut to the screen.  Until 2026-12-06
// both models drew only sc2's form (nothing, as s = w there) and took the rest for fills.  Nothing in
// a plane draw's state (not seen).
typedef struct { int s, d, w, f, merge, sat, sfa, dfa, dfb, sb, db; } IpPart;
static int ip_parts(IpPart *o, int max)
{
    int n = 0, mb = -1;
    const IpPart c0 = {0, -1, 0, 0, 0, 0, -1, -1, 0, -1, -1};
    IpPart c = c0;
    for (uint32_t k = 0x8040; k < 0x8080 && n < max; k++) {
        uint32_t v = ~PT(k);
        int A = (int)(v >> 16), B = (int)(v & 0xffff);
        int rb = (B & 0x10) ? B & 15 : -1;              // (the bank the pair reads)
        if ((B & 0x7e) == 0x20) {                       // the write
            c.w = B & 1; c.f = (B >> 7) & 31;
            if (c.f == 31) { c.merge = 1; c.f = mb < 0 ? 3 : (mb >> 7) & 31; }
            if (c.dfa < 0) c.s = c.sb;                  // a plain copy's one pair
            else if (c.f == 17 || c.f == 19) { c.s = c.sb; c.d = c.db; }   // a blend's
            else { c.s = c.db; c.d = c.sb; }            // a logic op's, or min / max
            if (c.s < 0) c.s = c.w;
            o[n++] = c;
            mb = -1; c = c0;
        } else {
            if (A == 0x0f0c) mb = B;                    // (the merge: its function)
            else if ((A & 0xff) == 0x24) c.sat = 1;
            else if ((A & 0xff) == 0x0c) {
                int m = B & 0xfe0;
                if (m == 0) { if (c.sfa < 0) { c.sfa = A; c.sb = rb; } }   // the first operand
                else if (m == 0x180 || m == 0xf80 || (B & 0xf00) == 0xe00) { c.dfa = A; c.dfb = B; c.db = rb; }
            }                                           // (the second: the last such pair)
        }
        if (B & 0x8000) break;                          // (the last)
    }
    return n;
}
static int ip_factor(int A, int dside)                  // a factor pair's A -> BF_* (bf_use)
{
    int op = (A >> 8) & 15;
    return bf_use(A, op == 2 ? (dside ? BF_DA : BF_SA) : op == 3 ? (dside ? BF_DC : BF_SC) : op == 8 ? BF_SA
                   : op == 9 ? BF_SC : op == 0xa ? BF_DA : op == 0xb ? BF_DC : op == 0xc ? BF_CA : op == 0xd ? BF_CC : -1);
}
static void ip_state(const IpPart *p)                   // the part's own over img_begin's (IB)
{
    IB.blend = 0; IB.lop = -1; IB.cm_on = 0;
    IB.wbuf = p->w | (p->d >= 0 && p->d != p->w) << 2;
    if (p->f < 16) IB.lop = p->f == 3 ? -1 : p->f;
    else if (!ci_mode() && (p->f == 17 || p->f == 19 || p->f == 28 || p->f == 29)) {   // (RGB alone:
        Blend *b = &IB.bl;                                                             // img_begin)
        b->eq = p->f == 19 ? BE_SUB : p->f == 28 ? BE_MIN : p->f == 29 ? BE_MAX : BE_ADD;
        if (p->f == 17 && !p->sat && p->dfa >= 0 && (p->dfb & 0xf00) == 0xe00) b->eq = (p->dfb & 0x80) ? BE_MAX : BE_MIN;
        b->sf = p->sat ? BF_SAT : p->sfa < 0 ? BF_ONE : ip_factor(p->sfa, 0);
        b->df = p->dfa < 0 ? BF_ZERO : ip_factor(p->dfa, 1);
        uint32_t c = PT(0x800c), d = PT(0x800d);
        b->k[0] = (d >> 16) & 0xfff; b->k[1] = (c & 0xff) << 4 | d >> 28; b->k[2] = (c >> 8) & 0xfff; b->k[3] = c >> 20;
        IB.blend = b->on = 1;
    }
    if (p->merge) {                                     // (mask_state's layout)
        uint32_t a = PT(0x800e), b = PT(0x800f);
        IB.cm[0] = (b >> 16) & 0xfff; IB.cm[1] = (a & 0xff) << 4 | b >> 28; IB.cm[2] = (a >> 8) & 0xfff; IB.cm[3] = a >> 20;
        IB.cm_on = 1;
    }
}
static void inplace(int64_t x0, int64_t x1, int64_t y0, int64_t y1)
{
    if (R.popw) return;
    y0 = sx25(y0); y1 = sx25(y1);
    if (x0 > x1) { int64_t t = x0; x0 = x1; x1 = t; }
    if (y0 > y1) { int64_t t = y0; y0 = y1; y1 = t; }
    if (x0 < 0) x0 = 0;
    if (y0 < 0) y0 = 0;
    if (x1 > W - 1) x1 = W - 1;
    if (y1 > H - 1) y1 = H - 1;
    if (x0 > x1 || y0 > y1) return;
    IpPart pt[16];
    int np = ip_parts(pt, 16), rb = R.rbuf;
    Snap *s0 = malloc((size_t)(x1 - x0 + 1) * (size_t)(y1 - y0 + 1) * sizeof *s0), *s;
    for (int i = 0; i < np; i++) {                      // (each part over the rectangle in turn: the
        int from = R.pbn;                               // same as the IMP's part after part a pixel,
        R.rbuf = pt[i].s < 2 ? pt[i].s : rd_place(pt[i].s, &from);      // no pixel reading another)
        draw_to(from); s = s0;                          // (s in a pixel buffer, or from one in the window)
        for (int64_t y = y0; y <= y1; y++) for (int64_t x = x0; x <= x1; x++) pixel(x, y, s++);
        draw_to(R.pbn); s = s0;
        img_begin(); ip_state(&pt[i]);
        for (int64_t y = y0; y <= y1; y++)
            for (int64_t x = x0; x <= x1; x++, s++) {
                int64_t v[3] = {s->l12[0], s->l12[1], s->l12[2]};
                img_put(x, y, v, s->al, s->ci);
            }
    }
    free(s0); R.rbuf = rb;
}

// The accumulation buffer (INFERRED 2026-11-12 by injection into powerflip's X Logo, whose -Rs
// anti-aliases through it: IRIS GL's acbuf, OpenGL's glAccum; FIFO u.lo 86 -> GE command 0x1E4;
// re-raster.md "The accumulation buffer").  The pixel layout puts it between the colour buffers
// and the depth (powerflip's gconfig 0x1028440D: words 10-12, the depth from 13).  AC_CLEAR is a
// fill of those words (fill: R.facc), or a polygon when the window is cut into more than 12
// rectangles (raw_acc); ge.u rounds its value to a whole unit, 0..4095, the same in every component.  The
// rest draw one polygon over the window (constant edges, the clip IDs bounding it) with 0x8000 bit
// 21 and a program at 0x8044 naming the operation, its weight in 0x8008 (measured: the value x 2^28
// or x 2^20; OpenGL's accumulate and clear-accumulate x 16 more, its add's x 4096: ge.u's code):
//   accumulate        360c 0292 080c 019b 084c 089b 0000 8aa2         acc += colour(b) x 0x8008 / 2^32
//   clear-accumulate  080c 001b 084c 089b 0000 8aa2                   acc = colour(b) x 0x8008 / 2^32
//   return (IRIS GL)  080c 0292 0000 0180 0000 0d80 0000 0d80 084c 0d92 0000 0880 0000 0d80 0000 82aB
//                                                                     colour(B) = acc x 0x8008 / 2^16
//   return (OpenGL)   080c 0292 0000 0180 0000 0d80 0000 0d80 084c 0d92 0000 0880 0000 82aB
//                                                                     colour(B) = acc x 0x8008 / 2^20
//   multiply          (return's first ten) 088c 0892 0000 8aa2         acc = acc x 0x8008 / 2^20
//   add               360c 0292 3620 0180 0ce1 0880 0000 88a2         acc += 0x8008 / 2^20
// b is the buffer read (glReadBuffer's, u.hi A2's last word), B one drawn, a pair `0000 02aB` more
// in front for each other one (CONFIRMED 2027-01-01 by injection, IRIX 6.2 and 6.5.22, both
// libraries and both sizes of buffer); a colour mask isn't in the return.  The 2s are the
// accumulation buffer's group of three words, counted from the colours' first: 2 after two colour
// buffers, 4 after two more that are aux buffers (CONFIRMED 2027-01-01 from IRIX 6.5.22's programs,
// a window's 0x44D3).  The units (INFERRED 2026-12-05 from both libraries' weights and clamps in
// ge.u, re-raster.md "The accumulation buffer"): IRIS GL's accumulators hold its 8-bit pixel units
// (its colours are 0-255: AC_CLEAR's and AC_ADD's values go in as they are, up to 4096, and its
// return's one more `0000 0d80` makes them colour again, x 16), OpenGL's 12-bit colour units (its x
// 16 makes a 12-bit colour x its value; glClear(ACCUM) fills f x 4095; its add's x 4096 adds GL's
// value in them), so each library gets its own semantics from the one arithmetic; GUESS: that the
// extra pair is the x 16.  GUESSES too: the storage (one 16-bit word a channel, R G B, signed; 3
// words x 16 bits is the paper's arithmetic), truncation and saturation, add's addend (0x8009 =
// 0x10000 with it, unused).  -> the operation (1 accumulate, 2 clear-accumulate, 3 IRIS GL's
// return, 4 multiply, 5 add, 7 OpenGL's return) and *b, the buffer read or a return's buffers
// written (0, 1, 2 both, 3 none: acc_banks), or 0; a 24-bit buffer's (acc24_op), 0x100 | its
// operation.
static int acc24_op(int *b);
static int acc_banks(int bk) { return (bk - 1) & 3; }   // from 1 << each bank (2 and 3, a stereo window's
                                                    // right buffers, aren't kept)
static int acc_same(int e, int t)                   // an entry of a program against the table's: bit 0 may
{                                                   // differ, and a 2 stands for any group past the first
    return (t & 2) ? ((e ^ t) & ~15) == 0 && (e & 15) > 0 : ((e ^ t) & ~1) == 0;
}
static int acc_op(int *b)
{
    static const struct { int op, n, bufe; uint16_t e[14]; } T[] = {   // (bufe: the entry whose bit 0 is b)
        {1, 8, 3, {0x360c, 0x0292, 0x080c, 0x0190, 0x084c, 0x0890, 0x0000, 0x8aa2}},
        {2, 6, 1, {0x080c, 0x0010, 0x084c, 0x0890, 0x0000, 0x8aa2}},
        {3, 14, 0, {0x080c, 0x0292, 0x0000, 0x0180, 0x0000, 0x0d80, 0x0000, 0x0d80, 0x084c, 0x0d92, 0x0000, 0x0880,
                     0x0000, 0x0d80}},
        {4, 14, 0, {0x080c, 0x0292, 0x0000, 0x0180, 0x0000, 0x0d80, 0x0000, 0x0d80, 0x084c, 0x0d92, 0x088c, 0x0892,
                     0x0000, 0x8aa2}},
        {5, 8, 0, {0x360c, 0x0292, 0x3620, 0x0180, 0x0ce0, 0x0880, 0x0000, 0x88a2}},
        {7, 12, 0, {0x080c, 0x0292, 0x0000, 0x0180, 0x0000, 0x0d80, 0x0000, 0x0d80, 0x084c, 0x0d92, 0x0000, 0x0880}},
    };
    int e[128], n = imp_list(e, 0x8044), bk = 0;    // (0x8044's in a multisample layout too: mol1's window)
    for (; n > 1 && !e[n - 2] && (e[n - 1] & 0x7ff0) == 0x02a0; n -= 2) bk |= 1 << (e[n - 1] & 15);
                                                    // (a return's banks: taken off its end)
    for (size_t t = 0; t < sizeof T / sizeof T[0]; t++) {
        if (n != T[t].n) continue;
        int i = 0;
        while (i < n && acc_same(e[i], T[t].e[i])) i++;
        if (i < n) continue;
        *b = bk ? acc_banks(bk) : e[T[t].bufe] & 1;
        return T[t].op;
    }
    int ctl = acc24_op(b);
    return ctl ? 0x100 | ctl : 0;
}

// A 24-bit accumulation buffer (acsize 24: IRIS GL's on gt6's single-buffered igl window; OpenGL's
// from u.lo BD's word 8) has ge.u's own routine (6.2's sub_FFE7CA20, 5.3's sub_FFE7BBA0) and its own
// programs, DECODED 2026-12-05 by injecting every operation and sign of both libraries into gt6
// (docs/re-raster.md "The 24-bit buffer").  The buffer is the six pixel words from the colour
// buffers' end a (7 after one buffer's words, 10 after two): a value's high 12 bits in words a..a+2
// and its low 12 bits in a+3..a+5, each group packed as a colour buffer's A, B, G, R, the value in
// offset binary (0x800000 is 0).  ge.u writes the groups' numbers counted from the first colour word,
// H = (a - 4) / 3 and L = H + 1, into the entries marked H and L below; C is the colour buffer
// accumulate and load read (its 0x33D0), B the bank return writes (0x33A4, then one entry for each
// further bank).  The model keeps the value whole: the high 12 bits in acchi, the low in acc (the
// words a 24-bit buffer takes on 1 RM are buffer 1's or the depth's, which such a window lacks).
// The operations, as the weights ge.u computes for them say (re-raster.md: INFERRED; truncation and
// saturation at 0 and 0xFFFFFF GUESSES), c the colour's 12-bit component:
//   1 accumulate    u +- c W >> 12           W = 0x8008 >> 8 (IRIS GL |v| 2^8, OpenGL |v| 2^23)
//   2 load          0x800000 +- c W >> 12
//   3 negate        0x1000000 - u            (multiply by -1)
//   4 multiply      K +- u M >> 24           |v| < 1: K = 0x8008 >> 8 = (1 - v) 2^23, M = 0x800A >> 8
//   5 multiply      (u - A) V >> 24 - F, or (A - u) V >> 24 + F under the negative program: |v| > 1,
//                   A + F / |v| = (1 - 1 / v) 2^23 (0x8008 >> 8; F, 0x8008[7:0] : 0x8009[31:16]),
//                   V = |v| 2^24 (0x800A >> 8 : 0x800A[7:0] : 0x800B[31:16])
//   6 add           u +- W                   W = 0x8008 >> 8 (IRIS GL |v|, OpenGL |v| 2^23)
//   7 return        colour = (u - 0x800000) R >> 24, or >> 20 for IRIS GL's (its 0da0 where
//                   OpenGL's has 02a0: x 16, as its 12-bit return's extra pair), R = 0x800C >> 8
//   8 return        the same with R = 2^24, which 0x800C can't hold: its own program
// 16 is the negative program's bit (+- above: -), 32 IRIS GL's return.  Multiplying by 0 is a fill
// of 0x800000, by 1 nothing.
static const char *const A24_BIG =
    " 0a0c 029H 0000 0180 0000 0d80 0000 0d80 0a0c 0d9L 0a4c 089H 0000 0880 0000 0d80 0000 0d80"
    " 0a4c 0d9L 0a8c 089H 0a8c 089L 0acc 0a9H 0ce3 0a80";
static const struct { int ctl; const char *t[3]; } A24[] = {
    {1,      {"360c 001H 08cc 089L 080c 089C 084c 089C 0000 0aaH 0000 8f2L"}},
    {1 | 16, {"360c 001H 08cc 089L 080c 089C 084c 099C 0000 0baH 0000 8f2L"}},
    {2,      {"3622 0000 080c 089C 084c 089C 0000 0aaH 0000 8f2L"}},
    {2 | 16, {"3622 0000 080c 089C 084c 099C 0000 0baH 0000 8f2L"}},
    {3,      {"360c 029L 0000 0180 0000 052L 360c 029H 0000 0180 08cc 051L 08f0 0880 0000 08aH 0000 8f2L"}},
    {4,      {"3620 0280 08e1 0180 0328 089H 0328 089L 0329 0a9H 0000 0aaH 0000 8f2L"}},
    {4 | 16, {"3620 0280 08e1 0180 0328 089H 0328 099L 0329 0b9H 0000 0baH 0000 8f2L"}},
    {5,      {"360c 029H 0ccc 019L 3620 0880 0ce1 0980 0000 09aH 0000 0f2L", NULL, " 3622 0980 0000 09aH 0000 8f2L"}},
    {5 | 16, {"3620 0280 0ce1 0180 360c 089H 0ccc 099L 0000 09aH 0000 0f2L", NULL, " 3622 0880 0000 08aH 0000 8f2L"}},
    {6,      {"360c 029H 08cc 019L 3620 0880 08e1 0880 0000 08aH 0000 8f2L"}},
    {6 | 16, {"360c 029H 08cc 019L 3620 0880 08e1 0980 0000 09aH 0000 8f2L"}},
};
static const char *const A24_RET = "760c 029H 8ccc 019L 3632 0880 0000 09aH 0000 0f2L";
static const char *const A24_RET8 = "360c 029H 0ccc 019L 0000 0880 0000 0d80 0000 0d80 0000 0d80";
static const char *const A24_RET7 =
    "0c0c 029H 0000 0180 0000 0d80 0000 0d80 0c4c 0d9H 0c0c 089L 0c4c 089L 0000 0a80";
// e[*i..] against the template t (hex entries; one ending in H, L, C or B has that slot's number,
// 0-15, in its low digit): -> 1 with *i past it and the slots seen in s[] (-1 unseen), or 0
static int a24_match(const int *e, int n, int *i, const char *t, int s[4])
{
    int j = *i;
    while (*t) {
        while (*t == ' ') t++;
        if (!*t) break;
        char h[5] = {t[0], t[1], t[2], t[3], 0}; t += 4;
        const char *sl = strchr("HLCB", h[3]);
        int slot = sl && h[3] ? (int)(sl - "HLCB") : -1;
        if (slot >= 0) h[3] = '0';
        int base = (int)strtol(h, NULL, 16);
        if (j >= n) return 0;
        if (slot < 0) { if (e[j] != base) return 0; }
        else {
            if ((e[j] & ~15) != base) return 0;
            if (s[slot] >= 0 && s[slot] != (e[j] & 15)) return 0;
            s[slot] = e[j] & 15;
        }
        j++;
    }
    *i = j;
    return 1;
}
// the 0x8044 list to its last entry, a low half whose stored bit 15 is clear (a 24-bit return's
// second entry, 8ccc, has bit 15 set in a high half), inverted: -> its length
static int acc_prog(int e[128])
{
    int n = 0;
    for (uint32_t k = 0x8044; k < 0x8080 && n < 120; k++) {
        uint32_t v = PT(k);
        e[n++] = ~(v >> 16) & 0xffff; e[n++] = ~v & 0xffff;
        if (!(v & 0x8000)) break;
    }
    return n;
}
// -> the 24-bit buffer's operation the program is (bits 3:0; 16 the negative program, 32 IRIS GL's
// return) and *b as acc_op's, or 0
static int acc24_op(int *b)
{
    int e[128], n = acc_prog(e);
    for (size_t t = 0; t < sizeof A24 / sizeof A24[0]; t++) {
        int s[4] = {-1, -1, -1, -1}, i = 0;
        if (!a24_match(e, n, &i, A24[t].t[0], s)) continue;
        if (A24[t].t[2] && (!a24_match(e, n, &i, A24_BIG, s) || !a24_match(e, n, &i, A24[t].t[2], s))) continue;
        if (i != n || s[0] < 0 || s[1] != s[0] + 1) continue;
        *b = s[2] >= 0 ? s[2] : 0;
        return A24[t].ctl;
    }
    int s[4] = {-1, -1, -1, -1}, i = 0, ctl;
    if (!a24_match(e, n, &i, A24_RET, s)) return 0;
    int i0 = i;
    if (a24_match(e, n, &i, A24_RET8, s)) ctl = 8;
    else { i = i0; if (!a24_match(e, n, &i, A24_RET7, s)) return 0; ctl = 7; }
    int s3[4] = {-1, -1, -1, -1};                       // the banks: the first IRIS GL's 0da0 (x 16) or
    if (a24_match(e, n, &i, "0000 0daB", s3)) ctl |= 32;   // 02a0, each further one 02a0
    else if (!a24_match(e, n, &i, "0000 02aB", s3)) return 0;
    int bk = 1 << s3[3];
    for (;;) {
        int s4[4] = {-1, -1, -1, -1}, i1 = i;
        if (!a24_match(e, n, &i, "0000 02aB", s4)) { i = i1; break; }
        bk |= 1 << s4[3];
    }
    if (!a24_match(e, n, &i, "0000 02cH 0000 82dL", s) || i != n || s[0] < 0 || s[1] != s[0] + 1) return 0;
    *b = acc_banks(bk);
    return ctl;
}
static uint32_t sat24(int64_t x) { return x < 0 ? 0 : x > 0xffffff ? 0xffffff : (uint32_t)x; }
// the 24-bit operation ctl (acc24_op) on the value u, c the colour's component (accumulate, load):
// -> the new value, or for a return the colour (0..4095)
static int64_t acc24(int ctl, uint32_t u, int64_t c, const uint32_t r[5])
{
    int64_t w = r[0] >> 8, neg = ctl & 16;
    switch (ctl & 15) {
    case 1: { int64_t d = c * w >> 12; return sat24((int64_t)u + (neg ? -d : d)); }
    case 2: { int64_t d = c * w >> 12; return sat24(0x800000 + (neg ? -d : d)); }
    case 3: return sat24(0x1000000 - (int64_t)u);
    case 4: { int64_t d = (int64_t)u * (r[2] >> 8) >> 24; return sat24(neg ? w - d : w + d); }
    case 5: {
        int64_t f = (int64_t)(r[0] & 0xff) << 16 | r[1] >> 16, vi = r[2] >> 8, vf = (int64_t)(r[2] & 0xff) << 16 | r[3] >> 16;
        int64_t x = neg ? w - (int64_t)u : (int64_t)u - w;
        int64_t y = x * vi + (x * vf >> 24);            // (x (vi 2^24 + vf) >> 24, in 64 bits)
        return sat24(neg ? y + f : y - f);
    }
    case 6: return sat24((int64_t)u + (neg ? -w : w));
    case 7: case 8: {
        int64_t a = (int64_t)u - 0x800000, rr = (ctl & 15) == 8 ? (int64_t)1 << 24 : (int64_t)(r[4] >> 8);
        int64_t col = a * rr >> (ctl & 32 ? 20 : 24);
        return col < 0 ? 0 : col > 4095 ? 4095 : col;
    }
    case 9: return u;                                   // (venice HLE's clear: the value as it is)
    }
    return u;
}
// A 24-bit buffer's clear (AC_CLEAR, glClear's ACCUM_BUFFER_BIT, multiplying by 0): a fill of its
// six words, a..a+5 from sources 0-5 (DECODED by injection: AC_CLEAR 100 and -5, glClearAccum 0.5,
// -0.25, 1, 0 and -1, 0, 0.999, -0.5), each source pair 0x8008 + 2k, 0x8009 + 2k two words,
// P[31:24]:P[19:12] then P[7:0]:Q[27:20] (the lanes the 12-bit colour clears take: their decoding
// in fill_planes is this); u -> the value for R, G and B, or 0 when the fill isn't one.  a is 7 or
// 10 (after one or two colour buffers), or, past them, d - 6: the six words below the depth's first
// (d = 0x8005 bits 5:0; IRIX 5.3's libgl.so, sub_F149AE4, makes d the colour buffers' end + the
// accumulation's words, acsize / 4, CONFIRMED from its code 2026-12-07; every one seen has a = 7 or
// 10).  In a multisample layout a 12-bit buffer's too, three words from sources 0-2: the buffer
// ends where the samples' colours begin, 0x8005 bits 11:6 (CONFIRMED 2027-01-01 by injection,
// 0x45A2, 0x44DF, 0x4428, 0x4359, IRIX 6.5.22), and a colour buffer's clear writes the samples'
// tags, word 1, as well
static int acc24_clear(const uint32_t *hs, int nh, uint32_t u[3])
{
    int src[64], a, d = (int)(PT(0x8005) & 63);
    for (int k = 0; k < 64; k++) src[k] = -1;
    for (int i = 0; i < nh; i++) {
        if (((~hs[i] >> 12) & 7) != 3) return 0;
        src[imp_word(hs[i])] = ~hs[i] & 7;
    }
    if (nh != 6 && !(R.msn && nh == 3)) return 0;
    if (R.msn) a = (int)((PT(0x8005) >> 6) & 63) - nh;
    else a = src[7] == 0 ? 7 : src[10] == 0 || d <= 16 ? 10 : d - 6;
    for (int k = 0; k < nh; k++) if (a < 0 || src[a + k] != k) return 0;
    uint32_t w[6];
    for (int k = 0; k < nh; k++) {
        uint32_t p = PT(0x8008 + (k & ~1)), q = PT(0x8009 + (k & ~1));
        w[k] = k & 1 ? (p & 0xff) << 8 | (q >> 20 & 0xff) : (p >> 24 & 0xff) << 8 | (p >> 12 & 0xff);
    }
    u[0] = u[1] = u[2] = 0;
    for (int g = 0; 3 * g < nh; g++) {                  // (each group's R, G, B: as a colour buffer's)
        uint32_t x = w[3 * g], y = w[3 * g + 1], z = w[3 * g + 2];
        uint32_t c[3] = {z & 0xfff, (y & 0xff) << 4 | z >> 12, (x & 15) << 8 | y >> 8};
        for (int k = 0; k < 3; k++) u[k] = u[k] << 12 | c[k];
    }
    return 1;
}
// AC_CLEAR on ge.u's many-rectangle path (INFERRED 2026-11-12 from Ty's live switches of 4Dwm's
// background, SGI Logo -> X Logo -> SGI Logo, the second SGI Logo drawn over the X:
// build/bgsw/sw1.mpgtrace; the values by injection there).  With the window cut into more than 12
// rectangles the clear is, like the depth's (raw_depth), one polygon over the scissor, the clip IDs
// bounding it: 0x8000 bit 21 and 0x8005 = 0xA40D, the word field (17:12) on the accumulation
// buffer's first word, 10, in a layout with one (the depth's first word, 5:0, past it; since
// 2026-12-07 any of the words fill's rule takes for the accumulation, 10 to d - 1, as medium and
// large pixels put it past word 10: vl3's 0x4410, words 13-15, whose clear on this path no stream
// has).  The R, G
// and B (and A) start planes carry the value as a colour: bits 47:25 = the value x 1024 (a colour
// plane's 10 fraction bits).  ge.u rounds the value to a whole unit and clamps it to 0..4095, as on
// the fill path (injected on both: 0.4999 -> 0, 0.5001 -> 1, 2.5 -> 3, 100 -> 100, 4095 and up ->
// 4095; here also negative -> 0; every channel the same).  Without this the accumulators kept the
// last program's sums, which the next program's passes added to.  -> 1 and v (R, G, B) for one.
static int raw_acc(int64_t v[3])
{
    uint32_t w5 = PT(0x8005), d = w5 & 63, wd = (w5 >> 12) & 63;
    if (!(PT(0x8000) & 0x200000) || wd < 10 || wd >= d || layout_ms()) return 0;
    static const int st[3] = {0x17, 0x1a, 0x1d};           // R's, G's and B's start
    for (int k = 0; k < 3; k++) v[k] = (int64_t)(((REG(st[k], 0) >> 25) & 0x7fffff) >> 10);
    return 1;
}
// the operation over the polygon's pixels; 6, the clear (raw_acc), loads lv
static void acc_poly(const TriEdges *te, int op, int b, const int64_t *lv)
{
    int64_t cy0, cy1, cx0, cx1; scissor(&cy0, &cy1, &cx0, &cx1);
    int64_t ylo = cy0 < 0 ? 0 : cy0, yhi = cy1 > H - 1 ? H - 1 : cy1;
    int64_t xlo = cx0 < 0 ? 0 : cx0, xhi = cx1 > W - 1 ? W - 1 : cx1;
    tri_rows(te, &ylo, &yhi);
    int big = op & 0x100, o = op & (big ? 15 : 255), ret = o == 7 || o == (big ? 8 : 3);   // (big: a 24-bit buffer's, acc24)
    int64_t wt = PT(0x8008), c[3];
    uint32_t r24[5] = {PT(0x8008), PT(0x8009), PT(0x800a), PT(0x800b), PT(0x800c)};
    for (int64_t y = ylo; y <= yhi; y++) {
        int64_t xs, xe;
        if (!tri_span(te, y, xlo, xhi, &xs, &xe)) continue;
        for (int64_t x = xs; x <= xe; x++) {
            int p = (int)((H - 1 - y) * W + x), q = p + (b & 1) * NPIX;
            if (clip_fail(p)) continue;
            int32_t *a = R.acc[p];
            for (int k = 0; k < 3; k++) {
                if (big) {
                    c[k] = acc24(op & 0xff, (uint32_t)R.acchi[p][k] << 12 | ((uint32_t)a[k] & 0xfff), o < 3 ? R.l12[q][k] : 0, r24);
                    if (!ret) { R.acchi[p][k] = (uint16_t)(c[k] >> 12); a[k] = (int32_t)(c[k] & 0xfff); }
                } else if (ret) {                           // (IRIS GL's x 16: its pixel units)
                    c[k] = (int64_t)a[k] * wt >> (o == 3 ? 16 : 20);
                    c[k] = c[k] < 0 ? 0 : c[k] > 4095 ? 4095 : c[k];
                } else if (o == 6) a[k] = (int32_t)lv[k];
                else {
                    int64_t v = o == 1 ? a[k] + ((int64_t)R.l12[q][k] * wt >> 32)
                              : o == 2 ? (int64_t)R.l12[q][k] * wt >> 32
                              : o == 4 ? (int64_t)a[k] * wt >> 20
                              : a[k] + (wt >> 20);
                    a[k] = (int32_t)(v < -32768 ? -32768 : v > 32767 ? 32767 : v);
                }
            }
            // a return's alpha 0 (GUESS: the accumulators hold R, G and B alone, and the polygon
            // ge.u draws for it has every colour plane, A's too, 0: docs/re-raster.md "Destination
            // alpha")
            if (ret) {
                for (int bb = 0; bb < 2; bb++) {
                    if (b != 2 && bb != b) continue;
                    q = p + bb * NPIX;
                    for (int k = 0; k < 3; k++) R.l12[q][k] = (uint16_t)c[k];
                    R.ci[q] = -1; R.al[q] = 0; R.touched[q] = 1;
                }
                if (b != 3) ms_retag(p);
            }
        }
    }
}

// ---- the fragment stage (poly, prim) ----
// What a primitive's pixels go through, by the registers as they are when it comes: the colour planes
// (Gouraud), the texture, the alpha test, the stencil and depth tests, fog, blending, the colour mask
// and the logic op (the header's sections on each).  Triangles (poly) and edge primitives (prim)
// share it: every plane steps from the primitive's start pixel (x0, y0), its steps signed by R.c
// and R.sg, a triangle's c and sg, an edge primitive's scan directions fx and fy (prim).
typedef struct {
    uint64_t w; int64_t x0, y0;                          // the primitive's word, its start pixel
    int64_t c[3]; int ci;                                // the flat colour (flat_colour)
    Tex t; int tex, env, label; int64_t ec[3];           // the texture (tex_setup, tex_env)
    Blend bl; int blend;                                 // blending (blend_state)
    uint32_t af; int aon;                                // the alpha test (below)
    int64_t sh[4][3]; int smooth; int64_t fa;            // R, G, B, A: start x 4, x step, row step
    int at[2];                                           // where in the pixel they are taken (colour_at)
    int zon, zf, zw, son; uint32_t sw; uint8_t swm;      // the depth and stencil tests
    int64_t zs, zdx, zdy;                                // the depth plane
    int nocol, fog;
    int smo;                                             // alpha antialiased (COVGCtl: poly, prim)
    uint16_t msat[16], msm[4]; int msmk, msone;          // a multisample layout's alpha-to-mask table, sample
                                                         // masks, either not all ones, alpha to one (ms_px)
} Frag;

// The stage's state for a primitive whose word is w (start pixel x0 = unx(w & 0x1fff), y0 = sy(w):
// XY_Poly's and the edge primitives' alike), R.c / R.sg set.  Sets R.cm_on, R.lop and R.wbuf, which
// put goes by and frag_end takes back.  -> 0 when the primitive writes nothing at all (no colour
// buffer, no test).
static void frag_end(void) { R.cm_on = 0; R.lop = -1; R.wbuf = R.dbuf; }
static int frag_begin(Frag *F, uint64_t w)
{
    F->w = w; F->x0 = unx(w & 0x1fff); F->y0 = sy(w);
    F->smo = 0;
    flat_colour(F->c, &F->ci);
    int ci = F->ci;
    F->tex = tex_on() && tex_setup(&F->t);
    F->env = F->tex ? tex_env() : ENV_MODULATE;
    F->ec[0] = PT(0x4185) & 0xfff; F->ec[1] = PT(0x4186) & 0xfff; F->ec[2] = PT(0x4187) & 0xfff;
    F->label = F->tex && F->env == ENV_MODULATE && tex_fmt() == 3 && !tex_selc() && tex_listd();   // (texel_put's formula)
    F->blend = !F->label && ci < 0 && !R.popw && blend_state(&F->bl);
    // The alpha test (INFERRED 2026-11-28 from perfly, whose trees are billboards of RGBA_4 textures clear
    // around the tree, drawn between afunction(70, AF_GREATER) and afunction(0, AF_ALWAYS)): passthrough
    // 0x4197, the func (AF_*: 0 never, 1 <, 2 ==, 3 <=, 4 >, 5 !=, 6 >=, 7 always, the test off) in bits
    // 14:12 and the ref in 11:0 (IRIS GL's 8-bit ref x 16 + 7; OpenGL's 4095 ref - 1/2, rounded down:
    // hle-opengl.md "u.lo 9A").  The fragment's alpha, the A plane times the texel's alpha as for
    // blending, is compared with the ref in 12 bits (GUESS: the precision) before the stencil and the
    // depth; a fragment that fails is not drawn and changes nothing.  Not on a label, a colour index or
    // the popup planes (raster.asm atest_here, raster.comp).
    F->af = PTSET(0x4197) ? PT(0x4197) : 0x7000;
    F->aon = ((F->af >> 12) & 7) != 7 && !F->label && ci < 0 && !R.popw;
    F->smooth = 0; F->at[0] = F->at[1] = 0;
    for (int k = 0; k < 4; k++) {                        // (A, the fourth, doesn't decide smooth)
        F->sh[k][0] = (int64_t)((REG(shr[k][2], 0) >> 25) & 0x7fffff) * 4;
        F->sh[k][1] = R.c * sxb(REG(shr[k][0], 0), 48);
        F->sh[k][2] = R.sg * sxb(REG(shr[k][1], 0), 48);
        if (k < 3 && (F->sh[k][1] || F->sh[k][2])) F->smooth = 1;
    }
    {                                                    // a flat primitive's alpha: as flat_colour
        int64_t fa = (int64_t)((REG(0x20, 0) >> 25) & 0x7fffff) >> 10;
        F->fa = fa < 0 ? 0 : fa > 4095 ? 4095 : fa;
    }
    F->zon = (PT(0x8000) >> 13) & 1; F->zf = (PT(0x8004) >> 3) & 7;
    F->zw = F->zon & (PT(0x8004) >> 2);                  // (no store with the test off)
    F->son = (PT(0x8000) >> 12) & 1; F->sw = PT(0x8003); F->swm = (uint8_t)(PT(0x8004) >> 6);
    F->zs = sxb(REG(0x21, 0), 48); F->zdx = R.c * sxb(REG(0x22, 0), 48); F->zdy = R.sg * sxb(REG(0x23, 0), 48);
    R.cm_on = mask_state(R.cm);                         // (an index's too)
    R.wbuf = draw_buf();
    F->nocol = R.wbuf == 3;                             // (no colour buffer: the tests only)
    int64_t rawd;                                       // a raw write of the depth (raw_depth)
    if (raw_depth(&rawd)) { F->zon = 1; F->zf = 7; F->zw = 1; F->zs = rawd * 4096; F->zdx = F->zdy = 0; F->nocol = 1; }
    if (F->nocol && !F->zon && !F->zw && !F->son) { frag_end(); return 0; }
    R.lop = F->nocol ? -1 : logic_op();                // (plane_put's in the plane state)
    F->fog = ci < 0 && !R.popw && fog_on();           // fog (fog_px), RGB
    F->msmk = F->msone = 0;                             // a multisample layout's masks (ms_px)
    if (R.msn) {
        for (int e = 0; e < 16; e++) {
            uint32_t r = 0x4160 + (uint32_t)(e >> 1);
            F->msat[e] = PTSET(r) ? (uint16_t)(PT(r) >> (16 * (e & 1))) : 0xffff;
            F->msmk |= F->msat[e] != 0xffff;
        }
        for (int k = 0; k < 4; k++) {
            uint32_t r = 0x4180 + (uint32_t)(k >> 1);
            F->msm[k] = PTSET(r) ? (uint16_t)(PT(r) >> (16 * (k & 1))) : 0xffff;
            F->msmk |= F->msm[k] != 0xffff;
        }
        F->msone = (PT(0x418f) >> 1) & 1;
    }
    return 1;
}

// A plane of the stage at pixel (x, y), at the place F->at in it (its middle, but for a pixel covered
// in part: colour_at): 16 times its value there, truncated to it (GUESS); poly's wrap, shift and clamp
// (plane12)
static int64_t frag_plane(const Frag *F, int k, int64_t x, int64_t y, int64_t *raw)
{
    uint64_t v = 16 * (uint64_t)(F->sh[k][0] + F->sh[k][1] * (x - F->x0) + F->sh[k][2] * (y - F->y0));
    v += (uint64_t)(F->sh[k][1] * F->at[0] + F->sh[k][2] * F->at[1]);
    return plane12((int64_t)(v >> 4), raw);
}
// The depth plane at (x, y), x 4096 (frag_begin's), and a depth clamped to 32 bits
static int64_t frag_z(const Frag *F, int64_t x, int64_t y) { return F->zs + F->zdx * (x - F->x0) + F->zdy * (y - F->y0); }
static int64_t sat32(int64_t z) { return z < INT32_MIN ? INT32_MIN : z > INT32_MAX ? INT32_MAX : z; }

// The fragment's alpha at (x, y): the A plane, times the texel's as the environment has it (not a
// label's), times the coverage (frag_colour's); the texel fetched into *T (*haveT set) when taken
static int64_t frag_alpha(const Frag *F, int64_t x, int64_t y, int cov, int covd, uint64_t *T, int *haveT)
{
    int64_t a = F->fa;
    if (F->sh[3][1] || F->sh[3][2]) a = frag_plane(F, 3, x, y, NULL);
    if (F->tex && !F->label) {
        if (!*haveT) { *T = texel(x, y, &F->t, F->w); *haveT = 1; }
        if (F->env <= ENV_BLEND && !F->t.noalpha) a = a * (int64_t)((*T >> 48) & 0xfff) / 4095;   // (Tex noalpha)
    }
    return a * cov / covd;
}
// The alpha test's compare (frag_begin) of the alpha a: -> 0 when it fails
static int frag_acmp(const Frag *F, int64_t a) { return cmp((F->af >> 12) & 7, a, F->af & 0xfff); }
// The alpha test (frag_begin) of the fragment at (x, y): -> 0 when it fails; the texel fetched into
// *T (*haveT set) when the test takes it
static int frag_atest(const Frag *F, int64_t x, int64_t y, int cov, int covd, uint64_t *T, int *haveT)
{
    if (!F->aon) return 1;
    return frag_acmp(F, frag_alpha(F, x, y, cov, covd, T, haveT));
}

// The fragment's colour at (x, y): col (or *pci, an index), the planes through the texture
// environment and fog; *pa its alpha, the A plane times the texel's as the environment has it,
// times the coverage (frag_px)
static void frag_colour(const Frag *F, int64_t x, int64_t y, int cov, int covd, uint64_t *T, int *haveT,
                        int64_t col[3], int *pci, int64_t *pa)
{
    for (int k = 0; k < 3; k++) col[k] = F->c[k];
    *pci = F->ci;
    if (F->smooth && !F->label) {
        int64_t v0;
        for (int k = 0; k < 3; k++) col[k] = frag_plane(F, k, x, y, k ? NULL : &v0);
        if (*pci >= 0) *pci = (int)((v0 >> 12) & 0xfff);
    }
    int64_t ta = 4095;                                   // a texture, through the environment (tex_env);
    if (F->tex && !F->label) {                           // ta scales the A plane for the blend program
        if (!*haveT) { *T = texel(x, y, &F->t, F->w); *haveT = 1; }
        int64_t At = (int64_t)((*T >> 48) & 0xfff);
        // An index is the pixel's R, so a texture's R goes into it as into a colour's (INFERRED
        // 2026-12-09 from SGI's Triangle Bus streams: docs/re-raster.md "Colour index mode"; until
        // then the index stayed the untextured R, where raster.comp textured it)
        if (*pci >= 0) col[0] = *pci;
        for (int k = 0; k < 3; k++) {
            int64_t Tk = (int64_t)((*T >> (16 * k)) & 0xfff);
            if (F->env == ENV_MODULATE) col[k] = col[k] * Tk / 4095;
            else if (F->env == ENV_BLEND) col[k] = (col[k] * (4095 - Tk) + F->ec[k] * Tk) / 4095;
            else {
                int64_t da = F->env == ENV_DECAL ? At : 4095;
                col[k] = (col[k] * (4095 - da) + Tk * da) / 4095;
            }
        }
        if (*pci >= 0) *pci = (int)col[0];
        if (F->env <= ENV_BLEND && !F->t.noalpha) ta = At;   // (Tex noalpha: the fragment's alpha)
    }
    if (F->fog) fog_px(col, sat32(frag_z(F, x, y) >> 12));   // fog (fog_px) at the pixel's depth
    // The fragment's alpha: the A plane (its own steps say whether it varies) times the texel's as
    // the environment has it, times the coverage; blended (over the buffer written, the first of
    // both, as texel_put) and written as the colour (put: the alpha planes, 2026-12-06; GL's alpha,
    // the coverage in it even unblended: CONFIRMED for lines by SGI's gold frame ppep)
    int64_t a = F->fa;
    if (F->sh[3][1] || F->sh[3][2]) a = frag_plane(F, 3, x, y, NULL);
    *pa = a * ta / 4095 * cov / covd;
}

// The stencil test (see the header) at a pixel's or a sample's stencil *st: -> 1 when it passes, else
// 0 after the sfail op; then frag_ztest, the depth test and write at the depth *zp, z the fragment's
// there (frag_z's, shifted; read when the depth is tested or written), any of them passing where tag is
// set (a sample's tag: the ms header): -> 1 when it passes, after the zpass op, else 0 after the zfail
// op (frag_px, ms_px)
static int frag_stest(const Frag *F, uint8_t *st)
{
    if (!F->son || st_cmp(F->sw, *st)) return 1;
    stencil_apply(st, (F->sw >> 3) & 7, F->sw, F->swm);
    return 0;
}
static int frag_ztest(const Frag *F, uint8_t *st, int32_t *zp, int64_t z, int tag)
{
    uint32_t sw = F->sw;
    if (F->zon || F->zw) {
        z = sat32(z);
        if (F->zon && !tag && !cmp(F->zf, z, *zp)) { if (F->son) stencil_apply(st, (sw >> 6) & 7, sw, F->swm); return 0; }
        if (F->zw) *zp = (int32_t)z;
    }
    if (F->son) stencil_apply(st, (sw >> 9) & 7, sw, F->swm);
    return 1;
}

static void ms_px(const Frag *F, int64_t x, int64_t y, uint32_t mask, int cov, int covd);

// The pixel (x, y), which the primitive covers cov / covd of (a smooth polygon's samples, 64; a
// smooth line's or point's coverage, 128; else all): its coverage scales the alpha for the alpha
// test and the blending, after the texel's (truncated: CONFIRMED for a line's, GUESS for a
// polygon's).  A smooth primitive's colour index takes the coverage as its low four bits (CONFIRMED
// for lines and points by SGI's linesmooth(3G) and pntsmooth(3G): a ramp of 16 indexes from the
// background to the colour; a polygon's INFERRED from OpenGL's rule, as IRIS GL's polysmooth is for
// RGB alone; all of it 15, the scale GUESS: the coverage's 16ths, truncated).  A plane draw's
// (popw) is as it was: OPEN, two planes haven't four bits (docs/re-raster.md "Antialiasing").  In a
// multisample layout an RGB fragment covers every sample of the pixel (ms_px; poly gives a
// multisample polygon's its mask)
static void frag_px(const Frag *F, int64_t x, int64_t y, int cov, int covd)
{
    if (R.msn && !R.popw && F->ci < 0) { ms_px(F, x, y, R.msfull, cov, covd); return; }
    int p = (int)((H - 1 - y) * W + x);
    if (clip_fail(p)) return;                            // (before the tests: clip_fail)
    uint64_t T = 0; int haveT = 0;                       // (the texel, fetched once)
    if (!frag_atest(F, x, y, cov, covd, &T, &haveT)) return;   // the alpha test (frag_begin)
    if (!frag_stest(F, &R.st[p])                         // the stencil test, then the depth test and
        || !frag_ztest(F, &R.st[p], &R.z[p], frag_z(F, x, y) >> 12, 0)) return;   // write (the header)
    if (F->nocol) return;
    int64_t col[3], a; int pci;
    frag_colour(F, x, y, cov, covd, &T, &haveT, col, &pci, &a);
    if (pci >= 0 && F->smo && !R.popw) pci = (pci & ~15) | (16 * cov / covd > 15 ? 15 : 16 * cov / covd);
    int64_t s4[4] = {col[0], col[1], col[2], a};
    if (F->blend) {
        int q = p + op_buf() * NPIX;
        int64_t dst[4] = {R.l12[q][0], R.l12[q][1], R.l12[q][2], R.al[q]};
        blend_px(&F->bl, s4, dst);
    }
    if (F->label) texel_put(x, y, &F->t, col, F->w);
    else put12(x, y, s4, pci, s4[3]);
}

// A multisample layout's fragment at (x, y) (ms header): the samples in mask, cov / covd its
// coverage as frag_px's (a smooth line's or point's entry scales the alpha; a multisample polygon's
// mask is its coverage, 64 / 64).  The alpha test once, on the fragment; then each sample's stencil
// and depth tests and writes, the depth the plane at the sample's position (16 x frag_px's sum,
// plus the slopes times its offset from the pixel's middle in sixteenths, 2 i (ms_pos), >> 16); the
// fragment's one colour (frag_colour, at the place F->at) into each sample that passed, through the
// label's blend (texel_put's), the blending, the logic op and the colour mask (put's, on the
// sample's own colour); then the samples' average into each buffer written.
static uint16_t ms_w8(int64_t v) { return (uint16_t)(v << 4 | v >> 4); }   // 8 bits widened to 12
static void ms_px(const Frag *F, int64_t x, int64_t y, uint32_t mask, int cov, int covd)
{
    int p = (int)((H - 1 - y) * W + x);
    if (clip_fail(p)) return;
    ms_alloc();
    uint64_t T = 0; int haveT = 0;
    if (F->msmk || F->msone) {                           // (the masks and alpha to one: the ms header)
        int64_t a = frag_alpha(F, x, y, cov, covd, &T, &haveT);
        mask &= (uint32_t)F->msat[a >> 8] & F->msm[(y & 1) << 1 | (x & 1)];
        if (!mask || (F->aon && !frag_acmp(F, F->msone ? 4095 : a))) return;
    } else if (!frag_atest(F, x, y, cov, covd, &T, &haveT)) return;
    int N = R.msn; uint32_t pass = 0;
    int64_t zc = 16 * frag_z(F, x, y);
    for (int s = 0; s < N; s++) {
        if (!(mask >> s & 1)) continue;
        size_t q = (size_t)s * NPIX + (size_t)p;
        if (!frag_stest(F, &MS.st[q])) continue;         // (frag_px's tests, on the sample)
        int64_t z = 0;
        if (F->zon || F->zw) { int i, j; ms_pos(s, &i, &j); z = (zc + F->zdx * (2 * i) + F->zdy * (2 * j)) >> 16; }
        if (frag_ztest(F, &MS.st[q], &MS.z[q], z, MS.stag[p] >> s & 1)) pass |= 1u << s;
    }
    if (F->nocol || !pass) return;
    int64_t col[3], a; int pci;
    frag_colour(F, x, y, cov, covd, &T, &haveT, col, &pci, &a);
    if (F->msone) a = 4095;
    ms_untag(p, op_buf());                               // (a tagged pixel: its samples the bank's)
    if (F->label && !haveT) { T = texel(x, y, &F->t, F->w); haveT = 1; }
    for (int s = 0; s < N; s++) {
        if (!(pass >> s & 1)) continue;
        uint16_t *c = MS.c[(size_t)s * NPIX + (size_t)p];
        int64_t dst[4] = {c[0], c[1], c[2], c[3]}, v[4] = {col[0], col[1], col[2], a};
        if (F->label) label_mix(col, T, dst, v);         // (texel_put's, over the sample)
        else if (F->blend) blend_px(&F->bl, v, dst);
        if (R.lop >= 0) for (int k = 0; k < 4; k++) v[k] = lopf(R.lop, v[k], dst[k]);
        if (R.cm_on) for (int k = 0; k < 4; k++) v[k] = (dst[k] & ~R.cm[k]) | (v[k] & R.cm[k]);
        v[3] = v[3] < 0 ? 0 : v[3] > 4095 ? 4095 : v[3];
        if (R.ms8) { for (int k = 0; k < 3; k++) v[k] = ms_w8(v[k] >> 4); v[3] = 4095; }
        for (int k = 0; k < 4; k++) c[k] = (uint16_t)v[k];
    }
    MS.stag[p] &= (uint16_t)~pass;                       // (their tags cleared: the ms header)
    if (MS.stag[p]) return;
    int64_t sum[4] = {0, 0, 0, 0};                       // the resolve: the samples' average
    for (int s = 0; s < N; s++) {
        const uint16_t *c = MS.c[(size_t)s * NPIX + (size_t)p];
        for (int k = 0; k < 4; k++) sum[k] += R.ms8 && k < 3 ? c[k] >> 4 : c[k];
    }
    uint16_t o[4];
    for (int k = 0; k < 4; k++) o[k] = (uint16_t)(sum[k] / N);
    if (R.ms8) { for (int k = 0; k < 3; k++) o[k] = ms_w8(o[k]); o[3] = 4095; }
    for (int b = 0; b < 2; b++) {
        if (!wr_buf(b)) continue;
        int q = p + b * NPIX;
        for (int k = 0; k < 3; k++) R.l12[q][k] = o[k];
        R.al[q] = o[3]; R.ci[q] = -1; R.touched[q] = 1;
    }
}

static int glyph_mode(void);

static void poly(uint64_t w)
{
    if (R.polys) {                                       // --polys: the vertex decode and its planes
        double tri[3][2];                                // (the injection checks; it doesn't draw)
        if (!poly_triangle(w, tri)) printf("poly %012llx none\n", (unsigned long long)w);
        else {
            printf("poly %012llx tri %.17g %.17g %.17g %.17g %.17g %.17g sg %d c %d planes", (unsigned long long)w,
                   tri[0][0], tri[0][1], tri[1][0], tri[1][1], tri[2][0], tri[2][1], R.sg, R.c);
            for (int k = 0; k < 3; k++)
                printf(" %lld %lld %lld", (long long)((REG(shr[k][2], 0) >> 25) & 0x7fffff) * 4,
                       (long long)(R.c * sxb(REG(shr[k][0], 0), 48)), (long long)(R.sg * sxb(REG(shr[k][1], 0), 48)));
            printf("\n");
        }
    }
    TriEdges te;                                         // the fill (above)
    if (!tri_setup(w, &te)) return;
    R.sg = te.sg; R.c = te.c;
    int ab, aop = (PT(0x8000) & 0x200000) ? acc_op(&ab) : 0;   // the accumulation buffer (acc_op)
    if (aop) { acc_poly(&te, aop, ab, NULL); return; }
    int64_t lv[3];                                       // its clear on ge.u's many-rectangle
    if (raw_acc(lv)) { acc_poly(&te, 6, 0, lv); return; }   // path (raw_acc)
    // Another of ge.u's whole-window programs (0x8000 bit 21, a constant first edge) is not
    // modelled, not drawn, but for two kinds.  With 0x8005's word field (17:12) as GL's layout has
    // it, on the colours (4), it is a colour's in a window with a stencil, which is what bit 21 says
    // of the format: IRIS GL's patterned clear sends the same words but for it and 0x8004 in windows
    // with and without one (CONFIRMED 2027-01-01 by injection, 5.3, 6.2 and 6.5.22: probe cl6).  And
    // in the plane state (plane_kind: bit 21 alone is IRIS GL's OVERDRAW) ge.u's plane clear under a
    // plane mask (IRIX 6.2's sub_FFE86998, its polygon sub_FFE8A260 with every step 0:
    // docs/re-raster.md "Overlay, underlay and popup planes") is one over the scissor, drawn in the
    // planes (INFERRED 2026-12-06 by injection, probe pl1)
    int64_t rdz;
    if (!te.b[0] && (PT(0x8000) & 0x200000) && ((PT(0x8005) >> 12) & 63) != 4 && !R.popw &&
        !raw_depth(&rdz)) return;
    int64_t cy0, cy1, cx0, cx1; scissor(&cy0, &cy1, &cx0, &cx1);
    int64_t ylo = cy0 < 0 ? 0 : cy0, yhi = cy1 > H - 1 ? H - 1 : cy1;      // the scissor and the screen,
    int64_t xlo = cx0 < 0 ? 0 : cx0, xhi = cx1 > W - 1 ? W - 1 : cx1;      // the rows narrowed to the
    tri_rows(&te, &ylo, &yhi);                                             // triangle's
    // IRIS GL's polygon pattern (setpattern; INFERRED 2026-11-01 by injecting its commands from
    // ep4's state: u.hi 7B's 32 words and u.hi 7A = 1 make the GE write the pattern into the glyph
    // rows 0x4140-0x415F, 0x4182 / 0x4183 = -xorg & 31, -yorg & 31 of the window's origin
    // (CONFIRMED 2026-12-01 by injection, OpenGL's glPolygonStipple too) and 0x418E = 3;
    // setpattern(0) writes 0x418E = 0): with 0x418E = 3 a triangle's pixel is drawn only where the
    // pattern has its bit, the glyphs' rule (row (y + 0x4183) & 31, bit 31 - ((x + 0x4182) & 31):
    // the pattern anchored to the window's lower left), before the stencil and depth tests, as GL's
    // polygon stipple.  Points and lines aren't patterned (glyph_mode).  ideas' halftone shadow.
    // In the glyph mode too, while rows have been loaded since the last glyph (INFERRED
    // 2026-12-05): an old-style polygon (u.lo 52) under setpattern gets 0x418E = 2 before each of
    // its triangles, its outline's lines after it and 3 again (ge.u's stores: 2, the triangle,
    // its lines, 3), and SGI's polf(3G) and rectf(3G) name the fill pattern among the properties
    // they obey.  Every other triangle the corpus draws in the glyph mode (about 1.34 million at
    // every boot, after the textport's glyphs; X's runs of empty XY_Polys after its stipples) has
    // no rows loaded since a glyph, or draws nothing (docs/re-raster.md "Polygon pattern").  GUESS:
    // all 32 rows apply, as under 3, whichever were loaded.
    int pat = PT(0x418e) == 3 || (glyph_mode() && R.rowfresh);
    int64_t pax = PT(0x4182), pay = PT(0x4183);
    Frag F;
    if (!frag_begin(&F, w)) return;
    // a smooth polygon (tri_cover): each pixel any of its samples may reach (the edges moved out by
    // |a| + |b|, more than the farthest sample's 1/2 (|a| + |b|); tri_rows's rows reach a row past
    // the vertices), its count scaling the alpha (alpha x count / 64, GUESS: truncated) for the alpha
    // test and the blending; drawn whole with blending off
    int psm = F.smo = ((REG(0x46, 0) >> 4) & 3) == 1;
    // a multisample polygon (the ms header): COVGCtl's polygon field 2 or 3 in a multisample
    // layout, each pixel any of its samples may reach (as psm's) drawn with the mask of the samples
    // inside (ms_cover)
    int msp = R.msn && !R.popw && F.ci < 0 && ((REG(0x46, 0) >> 4) & 3) >= 2;
    TriEdges tw = te;
    if (psm || msp) for (int k = 0; k < 3; k++) tw.V[k] += (k == 0 ? te.sg : -te.sg) * (llabs(te.a[k]) + llabs(te.b[k]));
    for (int64_t y = ylo; y <= yhi; y++) {
        int64_t xs, xe;
        if (!tri_span(psm || msp ? &tw : &te, y, xlo, xhi, &xs, &xe)) continue;
        for (int64_t x = xs; x <= xe; x++) {
            if (msp) {
                uint32_t m = ms_cover(&te, x, y, F.at);
                if (!m || (pat && !(R.rows[(y + pay) & 31] & (0x80000000u >> ((x + pax) & 31))))) continue;
                ms_px(&F, x, y, m, 64, 64);
                continue;
            }
            int cov = 64;
            if (psm && !(cov = tri_cover(&te, x, y, F.at))) continue;
            if (pat && !(R.rows[(y + pay) & 31] & (0x80000000u >> ((x + pax) & 31)))) continue;
            frag_px(&F, x, y, cov, 64);
        }
    }
    frag_end();
}

// Passthrough 0x418E's glyph mode: an XY_Point is a glyph (glyph) and an XY_Line is stippled by the
// glyph rows (prim).  0 is not it: both are edge primitives.  Neither is 3, IRIS GL's setpattern
// and OpenGL's glPolygonStipple, which patterns the triangles alone (poly): newtoy's round_pnts and
// pat_grid draw every point and line under 3, and SGI's images of them show them solid, not
// patterned (INFERRED 2026-12-04, docs/re-raster.md "Polygon pattern").  Any other value is: X's
// glyphs and stipples write 2, its image text 0xFF; unset counts as 2.  In it a triangle is
// patterned while rows have been loaded since the last glyph (poly, R.rowfresh); neither a glyph
// nor a stipple uses the rows themselves up (glyph, prim).
static int glyph_mode(void)
{
    uint32_t v = PTSET(0x418e) ? PT(0x418e) : 2;
    return v != 0 && v != 3;
}

static void prim(uint64_t w, int line)
{
    int64_t ys = sy(w), x0 = unx(w & 0x1fff), x1 = unx((w >> 13) & 0x1fff);
    if (R.polys && line)                                 // (--polys: a line's start and end x too)
        printf("line %012llx x %lld %lld y %lld\n", (unsigned long long)w, (long long)x0, (long long)x1, (long long)ys);
    Edges E; edges(&E);
    // line stipple (header): the pattern, the repeat and the segment's start state
    int stip = line && (REG(0x4c, 0) & 2);
    // the glyph rows as a stipple (header)
    int gpat = line && glyph_mode();
    int64_t pax = PT(0x4182), pay = PT(0x4183);
    uint32_t spat = REG(0x42, 0) & 0xffff, sinit = REG(0x51, 0) & 0xfff;
    int64_t srep = -(int64_t)(int8_t)(REG(0x4c, 0) >> 3); if (srep < 1) srep = 1;
    int64_t sidx = sinit >> 8, scnt = (int8_t)(sinit & 0xff) + srep;
    // the scan direction: x from x0 towards x1, y up unless E3's slope (its non-zero part) is
    // negative (fitted to the X server's lines, whose GE code reflects them into the first
    // octant: every line comes out between its end points with this)
    int64_t fx = x1 < x0 ? -1 : 1;
    int64_t s3 = E.sl[2][0] ? E.sl[2][0] : E.sl[2][1];
    int64_t fy = s3 < 0 ? -1 : 1;
    // a stippled line's count along its major axis (header): y-major where E3, along the line,
    // changes more with y than with x (an aliased line's E3 is along x or y alone, a smooth
    // line's along the line itself)
    int ymaj = llabs(E.sl[2][0]) < llabs(E.sl[2][1]);
    int64_t n = x1 > x0 ? x1 - x0 : x0 - x1;
    int64_t cy0, cy1, cx0, cx1; scissor(&cy0, &cy1, &cx0, &cx1);
    // The fragment stage (frag_begin; INFERRED 2026-12-04, docs/re-raster.md "Edge primitives'
    // fragments"): an edge primitive's planes step as a triangle's from its start pixel (x0, ys),
    // but in its scan's directions, R.c = fx and R.sg = fy: a pixel n_x = fx (x - x0) and n_y = dy
    // steps along.  The GEs send a line every plane a triangle has (colour, alpha, depth, texture),
    // stepping the major axis alone (DxDX on an x-major line, DxDY on a y-major one, the other 0),
    // and every line's ends then come out at its vertices' values: pushpop's outline (gt3), red
    // 4087.5 down to 7.5 over its 51 steps (the start pixel's centre 3/32 of a pixel inside the
    // vertex), its depth from 0.75 to 0.5 of the range.  The scissor and the clip IDs bound it as
    // any primitive.  A flat primitive's planes have no steps (every edge primitive in the
    // regression's streams): its colour is the start (flat_colour).
    R.c = (int)fx; R.sg = (int)fy;
    Frag F;
    if (!frag_begin(&F, w)) return;
    // A smooth line (linesmooth, OpenGL's LINE_SMOOTH; docs/re-raster.md "Antialiasing"): COVGCtl
    // (0x46) bits 3:2 = 1.  CONFIRMED from ge.u (read in IDA, every table it sent reproduced): E1 and
    // E2 bound a band 2 S pixels across the line (S = (width + 1) / 2 for SML_ON, width / 2 + 1 for
    // the smoother), 2 units apart, so (E1 + E2) / 2 runs from -1 to 1 across it; E3 / E3 + E4 its
    // length plus half a pixel at each end.  The GEs load 64 coverages, entry k for the distance
    // (k + 1/2) / 64 of the way from the middle to the band's side, byte k & 3 of passthrough 0x4120
    // + (k >> 3) 4 + ((k >> 2) & 1).  INFERRED: a pixel's coverage is entry floor(|E1 + E2| / 2 x 64)
    // (the table's 64 steps over the half band); Akeley's paper: it scales the fragment's alpha,
    // which blending then mixes in.  CONFIRMED 2026-12-26 by SGI's frames (docs/re-raster.md
    // "Antialiasing"): the entry counts in 7 bits, rounded, (entry + 1) >> 1 of 128, so 255 is all of
    // it; and within a pixel of an end, E3's or E3 + E4's distance in 32nds of a pixel (the edge's
    // value >> 14: rounded down where it is positive, up where it is negative) scales it, truncated
    // (GUESS: the nearer end's alone, where a line is so short that a pixel is near both).  With
    // blending off the band is drawn whole, as any pixel the edges pass.  The coverage scales the
    // fragment's alpha for the alpha test too, as a smooth polygon's (frag_px).
    // A smooth point (pntsmooth, OpenGL's POINT_SMOOTH): COVGCtl bits 1:0 = 1.  CONFIRMED from ge.u
    // (918's sub_FFED5440 / sub_FFED5060; every table 5.3's GEs sent reproduced): E1 / E2 bound the
    // rows, E3 / E3 + E4 the columns of a square 2 S pixels across (S as a line's, from the point
    // size), each pair 2 units apart, so (E1 + E2) / 2 and (E3 + E3 + E4) / 2 run from -1 to 1 over
    // it.  The GEs load a 16 x 16 table of coverages, entry (i, j) for the distances ((i + 1/2) / 16,
    // (j + 1/2) / 16) of S from the middle, byte i & 3 of passthrough 0x4100 + 4 j + (i >> 2), in
    // every word but the line table's (j >= 8 and i < 8): SMP_ON's a separable box filter (a
    // square point), the smoother's its smooth step over the radius (a round one).  INFERRED: a
    // pixel takes entry (floor(16 |dx|), floor(16 |dy|)), with the two swapped where they would
    // fall in the line table's quarter (both filters are symmetric in x and y).
    int sm = line && !gpat && ((REG(0x46, 0) >> 2) & 3) == 1;
    int sp = !line && (REG(0x46, 0) & 3) == 1;
    int cvon = F.smo = sm || sp;                        // (the coverage scales the alpha: for the alpha
                                                        // test, the blending and the alpha planes, which
                                                        // it reaches unblended too since 2026-12-06: GL's
                                                        // rule, and the RE's by SGI's gold frame ppep)
    // A multisample line or point (the ms header, ms_edge): COVGCtl's line or point field 2 or 3 in
    // a multisample layout, each pixel any of its samples may reach (both bands widened by |a| + |b|
    // of their edges, more than a sample's 1/2 (|a| + |b|) from the middle; the rows from the start
    // row as ever: the GEs start the injected points and lines one or two rows before their
    // outline) drawn with the mask of the samples inside them (raster.asm writes the widened bands
    // into the Edge record, raster.comp narrows them back for the samples)
    int msl = R.msn && !R.popw && F.ci < 0 && ((REG(0x46, 0) >> (line ? 2 : 0)) & 3) >= 2;
    Edges Ew = E;
    if (msl) {
        int64_t w0 = llabs(E.sl[0][0]) + llabs(E.sl[0][1]), w1 = llabs(E.sl[1][0]) + llabs(E.sl[1][1]);
        int64_t w2 = llabs(E.sl[2][0]) + llabs(E.sl[2][1]);
        if (E.e[0] >= E.e[1]) { Ew.e[0] += w0; Ew.e[1] -= w1; } else { Ew.e[0] -= w0; Ew.e[1] += w1; }
        if (E.e[3] >= 0) { Ew.e[2] -= w2; Ew.e[3] += 2 * w2; } else { Ew.e[2] += w2; Ew.e[3] -= 2 * w2; }
    }
    int drawn = 0;
    for (int64_t dy = 0; dy < 2 * H; dy++) {
        int64_t row = ys + fy * dy;
        if (!(row >= 0 && row < H)) {
            if (drawn || (fy > 0 ? row >= H : row < 0)) break;
            continue;
        }
        int64_t lo, hi; span(msl ? &Ew : &E, dy, n, &lo, &hi);
        if (lo > hi) { if (drawn) break; continue; }   // (a primitive's rows are contiguous)
        drawn = 1;
        if (!(cy0 <= row && row <= cy1)) continue;
        int64_t xa = x0 + fx * lo, xb = x0 + fx * hi;
        if (xa > xb) { int64_t t = xa; xa = xb; xb = t; }
        int64_t a = xa > cx0 ? xa : cx0; if (a < 0) a = 0;
        int64_t b = xb < cx1 ? xb : cx1; if (b > W - 1) b = W - 1;
        for (int64_t x = a; x <= b; x++) {
            if (stip) {
                int64_t i = ymaj ? dy : x > x0 ? x - x0 : x0 - x;
                if (!(spat >> ((sidx + (scnt + i) / srep) & 15) & 1)) continue;
            }
            if (gpat) {
                int ri = (int)((row + pay) & 31);
                if (!(R.rowset >> ri & 1) || !(R.rows[ri] & (0x80000000u >> ((x + pax) & 31)))) continue;
            }
            int64_t cv = 128;                   // (of 128)
            if (cvon) {                         // the coverage (above)
                int64_t sx = fx * (x - x0);
                int64_t u = E.e[0] + E.e[1] + (E.sl[0][0] + E.sl[1][0]) * sx + (E.sl[0][1] + E.sl[1][1]) * dy;
                if (sm) {                       // (2^19 a unit: |E1 + E2| / 2 x 64)
                    int64_t k = (u < 0 ? -u : u) >> 14; if (k > 63) k = 63;
                    cv = (PT(0x4120 + (uint32_t)(k >> 3) * 4 + (uint32_t)((k >> 2) & 1)) >> (8 * (k & 3))) & 0xff;
                    cv = (cv + 1) >> 1;
                    int64_t l = E.e[2] + E.sl[2][0] * sx + E.sl[2][1] * dy;             // (its ends)
                    int64_t m = llabs(l >> 14), m2 = llabs((l + E.e[3]) >> 14); if (m2 < m) m = m2;
                    if (m < 32) cv = cv * m >> 5;
                } else {                        // |E3 + E3 + E4| / 2 x 16 across, |E1 + E2| / 2 x 16 up
                    int64_t v = 2 * E.e[2] + E.e[3] + 2 * (E.sl[2][0] * sx + E.sl[2][1] * dy);   // (e[3]: E4)
                    int64_t i = (v < 0 ? -v : v) >> 16, j = (u < 0 ? -u : u) >> 16;
                    if (i > 15) i = 15; if (j > 15) j = 15;
                    if (j >= 8 && i < 8) { int64_t t = i; i = j; j = t; }
                    cv = (PT(0x4100 + (uint32_t)(4 * j + (i >> 2))) >> (8 * (i & 3))) & 0xff;
                    cv = (cv + 1) >> 1;
                }
            }
            if (msl) {
                uint32_t m = ms_edge(&E, fx * (x - x0), dy, fx, fy, F.at);
                if (m) ms_px(&F, x, row, m, 255, 255);
                continue;
            }
            frag_px(&F, x, row, (int)cv, 128);
        }
    }
    frag_end();
}

// A glyph (XY_Point in the glyph mode: glyph_mode): the glyph rows as last loaded, a 32 x 32 pattern
// anchored to the screen by 0x4182 / 0x4183, inside the edges' bands and the scissor (docs/re-raster.md
// "Glyphs": its rows from ys upwards, x from x0 rightwards, nothing when x1 < x0, its box starting within
// GLYPH_DY rows).  A glyph leaves the rows (INFERRED 2026-12-07: X sends a small circle's rows, u.lo 53,
// once for a run of its u.lo 54s, and a transparent stipple's, u.lo C4, once for many fills, and ge.u's
// context restore loads the circle's again; rows never loaded draw nothing, GUESS: their contents at
// power-on).  Its fragments are an edge primitive's (frag_begin / frag_px, the scan's directions 1 and
// 1).  INFERRED 2026-12-01 from SGI's images of newtoy's labels (`charstr` under a texture, blending and
// fog): textured through the environment at the texture planes the GEs send (S = T = 0 with no steps for
// newtoy's labels: one texel), fogged at its depth, blended with the A plane (times the texel's alpha,
// as a triangle's), under the logic op; depth-tested and written at that depth (INFERRED 2026-12-02:
// SGI's tex_loop_blnd_2 has labels cut where nearer lines lie, as venice HLE's depth-tested glyphs draw
// them).  The alpha test, the stencil test and the colour mask as a triangle's too (2026-12-04, when
// glyphs came to share the stage: GL's rule; newtoy's labels under the alpha test, tex_combo_2_afun's and
// tex_loop_blnd_2's, come out as before against SGI's images).  The corpus's glyphs (the PROM's, X's,
// 4Dwm's, the textport's) have no colour or depth steps, no test, texture, blending or fog: their flat
// colour.
static void glyph(uint64_t w)
{
    int64_t ys = sy(w), x0 = unx(w & 0x1fff), x1 = unx((w >> 13) & 0x1fff);
    int64_t ax = PT(0x4182), ay = PT(0x4183);
    Edges E; edges(&E);
    int64_t cy0, cy1, cx0, cx1; scissor(&cy0, &cy1, &cx0, &cx1);
    R.c = 1; R.sg = 1;
    Frag F;
    if (!frag_begin(&F, w)) { R.rowfresh = 0; return; }
    int drawn = 0;
    for (int64_t dy = 0; dy < 2 * H; dy++) {
        int64_t y = ys + dy;
        if (y >= H) break;
        int64_t lo, hi; span(&E, dy, x1 - x0, &lo, &hi);
        if (lo > hi) { if (drawn || dy >= GLYPH_DY) break; continue; }   // (its rows are contiguous; the
        // pattern repeats: xterm's scrollbar is 208 high)
        drawn = 1;
        int ri = (int)((y + ay) & 31);
        if (!(R.rowset >> ri & 1) || !(cy0 <= y && y <= cy1) || y < 0) continue;   // (rows never loaded: none)
        uint32_t word = R.rows[ri];
        int64_t a = x0 + lo > cx0 ? x0 + lo : cx0, b = x0 + hi < cx1 ? x0 + hi : cx1;
        if (a < 0) a = 0;
        if (b > W - 1) b = W - 1;
        for (int64_t x = a; x <= b; x++)
            if (word & (0x80000000u >> ((x + ax) & 31))) frag_px(&F, x, y, 64, 64);
    }
    frag_end();
    R.rowfresh = 0;
}

// An XY_X group (Load Data after XY_X: word, above), its pixels through the fragment stage as a
// one-row glyph's (frag_begin / frag_px, the scan's directions 1 and 1, the planes from the XY_X's own
// first pixel).  ge.u draws X's 1-bit images (u.lo E0) under the GC's IMP program, its logic op and
// its plane mask's merge, as X11 has both apply to every drawing (INFERRED 2026-12-05 by injection
// into wm1: docs/re/hle-x.md "alu and planemask"); that the rest of the stage applies as to a glyph
// is a GUESS (X enables none of it).  Opaque: under Misc (0x4A) bit 7, which ge.u sets for an opaque
// E0 alone (a GC of fill style 3; bit 1 otherwise; INFERRED the same way: 6.2's corpus has only 0, 1
// and 2 there), a pixel of the enable mask whose bit is clear is drawn in StpBackground's colour,
// register 0x44 (R | G << 12 | B << 24, 12 bits each, or the index in 11:0: ge.u sends the GC's bg
// there), through the same operations (GUESS).
static void xyx_group(uint64_t w)
{
    uint32_t en = (uint32_t)(w >> 16) & 0x3ff, fg = en & (uint32_t)w;
    uint32_t bg = REG(0x4a, 0) & 0x80 ? en & ~(uint32_t)w : 0;
    int64_t x0 = R.xx_x, y = R.xx_y;
    R.xx_x += 10;
    int64_t cy0, cy1, cx0, cx1; scissor(&cy0, &cy1, &cx0, &cx1);
    if (!(fg | bg) || y < cy0 || y > cy1 || y < 0 || y >= H) return;
    R.c = 1; R.sg = 1;
    Frag F;
    if (!frag_begin(&F, (uint64_t)y << 34 | R.xx_w)) return;
    Frag B = F;                                          // (the background's: flat, its colour)
    uint64_t s = REG(0x44, 0);
    for (int k = 0; k < 3; k++) B.c[k] = (int64_t)(s >> 12 * k & 0xfff);
    if (B.ci >= 0) B.ci = (int)(s & 0xfff);
    B.smooth = 0;
    for (int i = 0; i < 10; i++) {
        int64_t x = x0 + i;
        if (x >= R.xx_x1 || x < cx0 || x > cx1 || x < 0 || x >= W) continue;
        if (fg >> i & 1) frag_px(&F, x, y, 64, 64);
        else if (bg >> i & 1) frag_px(&B, x, y, 64, 64);
    }
    frag_end();
}

// ---- the frame buffer into texture memory (shad's TX_FRAMEBUFFER_SRC) ----
// INFERRED 2026-11-15 from SGI's shad ("Fast Shadows", IRIX 6.2's demos: texdef2d(..., 1, 512, 512,
// NULL, props) with TX_FRAMEBUFFER_SRC, TX_I_16 and TX_BILINEAR_GEQUAL, after
// readsource(SRC_ZBUFFER); IRIX 6.2's gl.h has the tokens), its copy fed through repipe with every
// pixel's 16-bit value made distinct: all 262,144 texels landed as below.  After a read (fill,
// 0x4194 = 0xC), the GEs write the read's pixels as a download: 0x05 then 32 Load Data words then
// 0x48, per 32-word chunk, the 0x05 word's bits 31:12 the chunk's place in its bank in 2-word
// units, 0x3010's offset + 16 k for chunk k (word; the place's rule, 2026-11-27, is in the header);
// a texel is 16 bits, two a word, in libGL's download order (64-column strips of row pairs,
// tex_level), texel (s, t) the pixel (x0 + s, y0 + t): y0 the read's first row, x0 its first
// column, which is [0x24] (u.hi 83's x mod 10) pixels into the read's first 10-pixel leap.  ge.u
// passes the CP's 16-bit field through unchanged (u16n, then packed: all 65,536 values).  The CP
// and the GEs have only references for the pixels (cp.c rbentry), so the texels are made here, from
// the frame buffer as the read found it (R.snap): a reference's 16-bit field 3 is 0xFFE0 | x[3:0]
// (cp.c rbword), which places x0 within its leap.  The read is of the depth buffer when its
// program's bank is the depth's (rdkind; CONFIRMED: shad's loadbanks, u.hi A2, send read source 0,
// 1 and -1, and 0x8040 ends in ...EF, ...EE and ...ED), and a texel is the stored depth's low 16
// bits (GUESS: lsetdepth(0, 0xFFFF) keeps its depths below 0x10000, and TX_I_16 is 16 bits).  N,
// the texture's size, is the read's rows (GUESS: texdef2d defines the whole N x N texture; shad's
// 512 rows give the 4096 chunks of 64 texels seen).  gfx/raster.asm does the same on the GPU
// (.tc_word, gfx/shaders/tcopy.comp).
//
// Copies in general (2026-12-06; docs/re-cp.md "Frame buffer to texture memory"): u.hi 60's 26 words
// (OpenGL's glCopyTexSubImage2DEXT, IRIS GL's fbsubtexload), then u.hi FF, which the CP sends the
// GEs as command 0x220, the words in slots: 0 the GE's number in the copy, 0x0F word 0 (not 0: no
// copy), 1 / 2 the texture's bank and offset (0x3010 = 0x600000 | both), 6 / 7 its W and H, 0x0D /
// 0x0E the source's x and y in the window, 8 the kind (venice.h DST_TEXEL_*: I_16 1, I_12A_4 2, IA_8
// 3, RGB_5 4, RGBA_4 5, IA_12 6, RGBA_8 7, RGB_12 8, RGBA_12 9), 0x10 its components, 9-0x0C s0, t0,
// s1 and t1 (INFERRED 2026-12-06 by injecting u.hi 60 into shadow62's state, IRIX 6.2's cp.u and
// ge.u, with every read-back field a chosen value, tools/re/repipe/cp.c REPIPE_RBF in a scratch
// build): the GEs write the W x H texture's texels in the kind's layout (tex_level's, docs/re-raster.md
// "Texel kinds") from column S = s0 & ~1 and row T, t0 rounded up to even, texel (S + i, T + j) the
// read's pixel (x0 + i, y0 + j) for i < w = s1 - s0 + 1, and j < h = t1 - t0 + 1 rounded down to
// even: an odd h's last row isn't written, and an odd w's last column pair has a pad in its second
// texel, ge.u's packing of a pixel 0 with alpha 0, or 4095 for 4 components (INFERRED 2026-12-06 by
// injection into ge.u, repipe's GEs, every texel's stand-ins read back: s0 and t0 0-6 and w and h
// 1-9, and each kind's pad, but RGBA_8 of 3 components, whose pad's alpha byte is ge.u's register's;
// GL's rule would have texel (s0 + i, t0 + j) the pixel (x0 + i, y0 + j)).  OpenGL can't ask for odd
// ones: IRIX 6.2's libGLcore (__glvenim_CopyTexSubImage2DEXT) refuses with GL_INVALID_VALUE a copy
// whose offsets or size aren't multiples of 32, and glCopyTexImage2DEXT is a glTexImage2D and a
// copy at (0, 0); IRIS GL's fbsubtexload can (s0 = trunc(W u0) and so on, through the same ioctl,
// 0x2725, whose kernel side, venice_subtexload, sends u.hi 60 with them as they are).  ge.u
// packs each texel from the CP's fields as u.hi 5F's texels (CONFIRMED: every 12-bit value, each kind with
// the counts it reads; RGB_5 FITTED as u.hi 5F's): 1 component field 0 (R), or with [0][05] (libGLcore
// sets it for I_16 alone) the 16-bit field 3; 2 fields 0 and 3 (R, A); 3 fields 0-2; 4 all four.
// What kind and where the stand-ins can't say, so GE 0 tells the raster stage at the 0x220, before
// the copy's read (gfx/i860jit.asm tc_info, ge.c's REPIPE hook): RW_TC_KIND (0xFD) kind | components
// << 4 | W << 8 | H << 20, RW_TC_ORG (0xFC) s0 | t0 << 16 and RW_TC_END (0xFB) s1 | t1 << 16; the
// read takes them (fill), and the
// copy is TCM_Z (the depth into I_16 of one component), TCM_C (a colour buffer, a kind and count ge.u
// packs) or TCM_NONE (anything else: the GEs' words stay); a copy not told is TCM_OLD, as above.  The
// stand-ins (cp.c rbword) put the pixel's x[3:0] in every 12-bit field's low 4 bits (fields 0 and 2
// x[3:0] x 0x111, 12-bit field 3 0xE00 + x[3:0] x 0x11), so every kind's every slice has it in its
// low 4 bits as ge.u packs it, but RGB_5's R, round(31 v / 4095), whose (R 15 + 15) / 31 is x[3:0].
// A colour pixel's fields are R, G, B and A, 12 bits (GUESS: the read-back's layout isn't known,
// beyond the loops' cuts); its 16-bit field 3 A << 4 | A >> 8 (GUESS, as the host reads' 16-bit
// fields).  RGBA_8 of three components gets alpha 0xFF (GUESS: ge.u's is its register's, as u.hi
// 5F's), RGB_12's fourth slice 0.  OPEN: the scale and bias words (17, 18: 1.0 and 0 in every copy
// seen; others scale every component, not modelled), words 1, 15, 16, 21 and 22 (no effect found).
enum { TCM_OLD, TCM_Z, TCM_C, TCM_NONE };
static int tc_mode(uint32_t k, int zread)
{
    static const uint8_t counts[10] = {0, 0x02, 0x06, 0x06, 0x08, 0x10, 0x04, 0x18, 0x08, 0x10};
    if (!k) return TCM_OLD;
    int kind = (int)(k & 15), n = (int)((k >> 4) & 15);
    if (zread) return kind == 1 && n == 1 ? TCM_Z : TCM_NONE;
    return kind <= 9 && n <= 4 && (counts[kind] >> n & 1) ? TCM_C : TCM_NONE;
}
static Snap *tex_snap(int64_t x, int64_t y)         // the read's pixel (x, y), or NULL outside it
{
    if (!R.snap || x < R.sx0 || x > R.sx1 || y < R.sy0 || y > R.sy1 || x < 0 || x >= W || y < 0 || y >= H) return NULL;
    return &R.snap[(size_t)(y - R.sy0) * (size_t)(R.sx1 - R.sx0 + 1) + (size_t)(x - R.sx0)];
}
static uint32_t tex_depth(int64_t x, int64_t y)     // the read's pixel (x, y): its depth's low 16 bits
{
    Snap *p = tex_snap(x, y);
    return p ? (uint32_t)p->z & 0xffff : 0;
}
static uint32_t tc8(uint32_t v) { return (510 * v + 4095) / 8190; }    // ge.u's packing of the CP's
static uint32_t tc4(uint32_t v) { return (30 * v + 4095) / 8190; }     // 12-bit value v, exact (see
static uint32_t tcia8(uint32_t v) { return ((130560 * v + 4095) / 8190 + 128) >> 8; }   // above)
static uint32_t tex_cpack(int kind, int n, int slice, uint32_t r, uint32_t g, uint32_t b, uint32_t a)
{                                                   // a colour pixel's slice, as ge.u packs it
    switch (kind) {
    case 1: return (a << 4 | a >> 8) & 0xffff;
    case 2: return (n == 2 ? (a >> 8) << 12 : 0) | r;
    case 3: { uint32_t i = tcia8(r); return (n == 2 ? tcia8(a) : i) << 8 | i; }
    case 4: return (((126976 * b + 4095) / 8190 + 1024) >> 11) << 11 | (((4032 * g + 4095) / 8190 + 16) >> 5) << 5
                   | (62 * r + 4095) / 8190;
    case 5: return tc4(a) << 12 | tc4(b) << 8 | tc4(g) << 4 | tc4(r);
    case 6: return slice ? r : a;
    case 7: return slice ? tc8(g) << 8 | tc8(r) : (n == 4 ? tc8(a) : 0xff) << 8 | tc8(b);
    case 8: return slice == 0 ? b : slice == 1 ? g : slice == 2 ? r : 0;
    case 9: return slice == 0 ? a : slice == 1 ? b : slice == 2 ? g : r;
    }
    return 0;
}
static uint32_t tex_ctexel(int kind, int n, int slice, int64_t x, int64_t y)   // the read's pixel's
{
    Snap *p = tex_snap(x, y);
    return p ? tex_cpack(kind, n, slice, p->l12[0], p->l12[1], p->l12[2], p->al) : tex_cpack(kind, n, slice, 0, 0, 0, 0);
}
static uint32_t tex_told(uint32_t v, int64_t rel)   // a told copy's word (TCM_Z, TCM_C)
{
    if (R.tmode == TCM_Z && ((v >> 20) != 0xffe || ((v >> 4) & 0xfff) != 0xffe)) return v;
    int kind = (int)(R.tkind & 15), n = (int)((R.tkind >> 4) & 15);
    int64_t Ws = (R.tkind >> 8) & 0xfff, Hs = (R.tkind >> 20) & 0xfff;     // (12 bits each: 0 is 4096)
    Ws = !Ws ? 4096 : Ws < 2 ? 2 : Ws;
    Hs = !Hs ? 4096 : Hs < 2 ? 2 : Hs;
    int64_t nsl = kind == 6 || kind == 7 ? 2 : kind == 8 || kind == 9 ? 4 : 1, lim = nsl == 1 ? 64 : 32;
    int64_t cols = Ws < lim ? Ws : lim, rpw = nsl * cols, per = (Hs / 2) * rpw;
    int64_t r1 = rel % per, r2 = r1 % rpw, r3 = r2 % (2 * nsl);
    int64_t s0 = (int64_t)(R.torg & 0xffff), w = (int64_t)(R.tend & 0xffff) - s0 + 1;
    int64_t i = cols * (rel / per) + 2 * (r2 / (2 * nsl)) - (s0 & ~1);           // texel (S + i, T + j)
    int64_t j = 2 * (r1 / rpw) + (r3 & 1) - (((int64_t)(R.torg >> 16) + 1) & ~1);   // (see above)
    int slice = (int)(r3 >> 1);
    if (R.tx0 == INT64_MIN) {                       // x0: from the high texel's stand-in, as above
        int64_t h = (int64_t)(v >> 16), x4 = kind == 4 && R.tmode == TCM_C ? ((h & 31) * 15 + 15) / 31 : h & 15;
        int64_t x = R.sx0 + i;
        for (int k = 0; k < 16 && (x & 15) != x4; k++) x++;
        R.tx0 = x - i;
    }
    int64_t x = R.tx0 + i, y = R.sy0 + j;
    uint32_t hi, lo, pad = R.tmode == TCM_Z ? 0 : tex_cpack(kind, n, slice, 0, 0, 0, n == 4 ? 4095 : 0);
    if (R.tmode == TCM_Z) { hi = tex_depth(x, y); lo = tex_depth(x + 1, y); }
    else { hi = tex_ctexel(kind, n, slice, x, y); lo = tex_ctexel(kind, n, slice, x + 1, y); }
    return (i < w ? hi : pad) << 16 | (i + 1 < w ? lo : pad);
}
static uint32_t tex_copy(uint32_t v)                // Load Data word v at R.tpos, during a copy
{
    if (R.tmode == TCM_NONE) return v;
    if (R.tmode != TCM_OLD) return (int64_t)R.tpos < (int64_t)R.tbase ? v : tex_told(v, (int64_t)R.tpos - (int64_t)R.tbase);
    if (!R.szread || (v >> 20) != 0xffe || ((v >> 4) & 0xfff) != 0xffe) return v;   // (not a depth copy's)
    int64_t n = R.sy1 - R.sy0 + 1, S = n < 2 ? 2 : n, cols = S < 64 ? S : 64, per = cols * (S / 2);
    int64_t rel = (int64_t)R.tpos - (int64_t)R.tbase;
    if (rel < 0) return v;
    int64_t c = rel % per, cw = c % cols, t = 2 * (c / cols) + (cw & 1), s = cols * (rel / per) + (cw & ~1);
    if (R.tx0 == INT64_MIN) {                       // x0: the high texel's x is the one of the ten
        int64_t x = R.sx0 + s;                      // from the leap's start with its x[3:0]
        for (int k = 0; k < 16 && (x & 15) != (int64_t)((v >> 16) & 15); k++) x++;
        R.tx0 = x - s;
    }
    return tex_depth(R.tx0 + s, R.sy0 + t) << 16 | tex_depth(R.tx0 + s + 1, R.sy0 + t);
}

// A draw's planes (R.pw, R.pwm; INFERRED 2026-12-06 by injecting X's boxes in every visual and IRIS
// GL's OVERDRAW / UNDERDRAW / PUPDRAW draws and clears, docs/re-raster.md "Overlay, underlay and
// popup planes"): a format without 12-bit colour (0x8000 bits 23:21 = 0, or 1 with a stencil), a
// table whose first entry is op 4 (0x8040's kind 3) and 0x8005's word field (bits 17:12), the first
// pixel word a draw takes, on a plane word, 0-3 (it is 0; X's draws in its RGB 8/8/8 visual,
// 0x20401, have the format and the table too, and word 4, buffer 0's colour: INFERRED 2026-12-24
// from VisFly's windows) draws in the planes the colour mask names:
// 0x800F bits 27:20 the overlay's bank 0 (X's overlay visuals, OVERDRAW), 0x800E bits 7:0 its
// bank 1 (IRIS GL's second overlay buffer), 0x800E bits 19:12 the underlay when 0x8040 bit 0 is
// clear (0x3FF3FFEE: X's underlay visuals, UNDERDRAW), else 19:18 the popup planes (0x3FF3FFEF: X's
// popup visual, PUPDRAW, 4Dwm's menus), each under that mask.  Until 2026-12-06 every such draw
// went to the popup planes, its index & 3 (raster.asm pmode)
static void plane_kind(void)
{
    uint32_t eb = (PT(0x8000) >> 21) & 7, e = PT(0x800e), f = PT(0x800f);
    R.popw = (eb == 0 || eb == 1) && PT(0x8040) >> 28 == 3 && ((PT(0x8005) >> 12) & 63) < 4;
    R.pw = 0; R.pwm = 0;
    if (!R.popw) return;
    if ((f >> 20) & 0xff) { R.pw = 2; R.pwm = (int)((f >> 20) & 0xff); }
    else if (e & 0xff) { R.pw = 3; R.pwm = (int)(e & 0xff); }
    else if (!(PT(0x8040) & 1) && ((e >> 12) & 0xff)) { R.pw = 4; R.pwm = (int)((e >> 12) & 0xff); }
    else { R.pw = 1; R.pwm = (int)((e >> 18) & 3); }
}

// The colour buffers by the registers, in a GL RGB window (clip_id) and for X's drawing (0x8000 bit
// 14, a table loaded); buffer 0 for the rest.  Reads take buffer 1 where bit 0 of their program's
// low entry (rd_prog) is clear: glReadBuffer's and IRIS GL's readsource's (u.hi A2 word 7).  A draw
// that its program says nothing of (draw_buf) writes buffer 1 where 0x807F's is clear, or 0x8040's
// until that is written; where the program does say it, 0x807F names the buffer whose pixel its
// operations take.  (INFERRED 2026-11-02: snoop reads the front and draws the back.  X moves a
// double-buffered window by sending the copy twice, 0x8040 / 0x807F at ..EE / ..FE for buffer 1 and
// ..EF / ..FF for buffer 0: a drag of buttonfly, 2026-11-05.)
static void banks(void)
{
    int sel = gl_win() || ((PT(0x8000) & 0x4000) && PT(0x8040));
    R.rbuf = sel && !(rd_prog(R.pt) & 1);
    R.wbuf = R.dbuf = sel && !((PTSET(0x807f) ? PT(0x807f) : PT(0x8040)) & 1);
}

// ---- a Triangle Bus word ----
static void word(void *ctx, int side, int reg, uint64_t w)
{
    (void)ctx;
    if (side) { if (reg == 0x41 || reg == 0x42) vc((uint32_t)(w >> 32) & 0xffff, (uint32_t)w); return; }
    if (reg == 0x7f) {
        uint32_t r = (uint32_t)(w >> 32) & 0xffff, v = (uint32_t)w;
        if (R.ptlog) {
            if (R.npoly) { printf("polys %ld\n", R.npoly); R.npoly = 0; }
            printf("pt %04x %08x\n", r, v);
        }
        R.pt[r] = v; R.ptset[r] = 1;
        if (r == 0x8005) pb_layout();
        if (r == 0x8005) R.rdraw = 1; else if (r == 0x8004 || r == 0x4183) R.rdraw = 0;  // (snap_fields)
        R.pt_n[r]++;
        int seen = 0;
        for (int i = 0; i < R.pt_nv[r] && i < 8 && !seen; i++) seen = R.pt_v[r][i] == v;
        if (!seen && R.pt_nv[r] < 9) { if (R.pt_nv[r] < 8) R.pt_v[r][R.pt_nv[r]] = v; R.pt_nv[r]++; }
        if (r >= 0x4140 && r < 0x4160) { R.rows[r - 0x4140] = v; R.rowset |= 1u << (r - 0x4140); R.rowfresh |= 1u << (r - 0x4140); }
        if (r == 0x4194) fill();
        if (r == 0x8000 || r == 0x8005) ms_layout();
        if (r == 0x8000 || r == 0x8005 || r == 0x800e || r == 0x800f || r == 0x8040) plane_kind();
        if (r == 0x8000 || r == 0x8005 || r == 0x8040 || r == 0x807c || r == 0x807f) banks();
    } else if (reg >= 0x80) {                           // GE 0's own words (gfx/i860jit.asm): a copy's
        if (reg == 0xfd) R.tcpk = (uint32_t)w;          // kind and place, before its read (tex_copy);
        else if (reg == 0xfc) R.tcpo = (uint32_t)w;     // a skipped copy's (0xFE, 0xFF: -J) aren't modelled
        else if (reg == 0xfb) R.tcpe = (uint32_t)w;
    } else if (reg == 0x01 || (reg == 0x02 && !glyph_mode())) { R.tcopy = 0; prim(w, reg == 0x01); }
    else if (reg == 0x00) { R.tcopy = 0; poly(w); R.npoly++; }
    else if (reg == 0x02) { R.tcopy = 0; glyph(w); }    // (a copy ends at anything drawn: tex_copy)
    else if (reg == 0x17 || reg == 0x1a || reg == 0x1d) R.col[(reg - 0x17) / 3] = (uint32_t)(w >> 25) & 0x7fffff;
    static int reglog = -1;                     // RERAST_REGLOG: every register write to stderr,
    static uint8_t reglog_reg[256];             // "r RR word" (debugging); with RERAST_REGLOG_ONLY=RR,RR
    if (reglog < 0) {                           // (hex), only those registers' (lsinject.py reads two
        reglog = getenv("RERAST_REGLOG") != NULL;   // of a whole replay's 8 million, most of them 0x49)
        const char *s = getenv("RERAST_REGLOG_ONLY");   // (the passthroughs, 0x7F, word = register
        for (int r = 0; r < 256; r++) reglog_reg[r] = !s && r != 0x7f;  // << 32 | value, only when
        while (s && *s) {                       // named: --pt lists them; named, they fall in order
            char *e; unsigned long r = strtoul(s, &e, 16);  // among the others)
            if (e == s) break;
            if (r < 256) reglog_reg[r] = 1;
            s = *e ? e + 1 : e;
        }
    }
    if (reglog && reglog_reg[reg & 0xff]) fprintf(stderr, "r %02x %012llx\n", reg, (unsigned long long)w);
    if (reg < 0x7f) { R.reg[reg] = w; R.regset[reg] = 1; R.reg_n[reg]++; }
    if (reg == 0x03) {
        R.lmode = 1; R.tcopy = 0;
        R.istn = (PT(0x8005) & 0x3ffc0000) != 0; R.istm = (PT(0x800e) >> 12) & 0xff;   // (see the header)
        img_begin();                                    // (its fragment operations: img_put)
        int64_t x0, x1; image_x(w, &x0, &x1);
        R.iy = (int)sy(w); R.ix = (int)x0; R.ix1 = (int)x1;
        R.ileft = R.ix > R.ix1;                      // (it goes leftwards: below)
        // The scissor clips an image as anything else (INFERRED 2026-11-05: System Manager's logo
        // comes first with the scissor at its fresh 0..0 x 0..0, 137 x 149 of it, and was drawn at
        // the screen's corner.  In the corpus, of 22 million image pixels only the PROM's column
        // 1279 is outside, its scissor ending at 1278; since 2026-12-15 that column is its spans'
        // x1, which isn't drawn either: below.)
        scissor(&R.icy0, &R.icy1, &R.icx0, &R.icx1);
        if (R.iy >= 2048) R.iy -= 4096;                 // (ge.u's + 4096, a whole wrap: see the header)
        int z = R.regset[0x0f] ? (int)((R.reg[0x0f] >> 19) & 0x7fff) : 1;   // the vertical zoom
        z = z & 0x4000 ? z - 0x8000 : z;                // (see the header: signed, rows from y)
        R.irows = z == 0 ? 1 : z < -H ? -H : z > H ? H : z;
    } else if (reg == 0x04) {
        // XY_X (0x04, the diagnostics' name): a span of masked pixels, the IRIX 6.2 microcode's
        // text (the X server's glyphs come as one XY_X per glyph row; IRIX 5.3's X server never
        // sends one, but its ge.u draws X's 1-bit images, u.lo E0, as XY_X too: injected
        // 2026-12-05).  INFERRED 2026-11-14 from the diagnostics' img_x_prm streams (6.2 diag CD)
        // and the 6.2 X server's greeter: the word is y (43:34) | x1 (25:13) | x0 (12:0), x in the
        // interleaved form; then one Load Data word per 10-pixel group from x0 rightwards, an
        // enable mask in 25:16 and the pixels' bits in 9:0, bit i = pixel x + i (the diagnostics'
        // trapezoids lose low bits on the left, high bits on the right, row by row).  A pixel is
        // drawn where both bits are set (transparent: the bits come outside the mask, as a glyph
        // word's neighbours would), and where the mask's alone is under Misc bit 7 (opaque:
        // xyx_group).  The row is y's low 10 bits (GUESS: the X server sends 0..1023 there; the
        // diagnostics' words have 47:44 = 0xF and land at 143..204, beside their images at 190),
        // 11 on a screen over 1024 rows high (GUESS).  Groups stop at x1 or at the next register.
        R.lmode = 3; R.tcopy = 0;
        R.xx_y = (int64_t)((w >> 34) & (H > 1024 ? 0x7ff : 0x3ff));
        image_x(w, &R.xx_x, &R.xx_x1); R.xx_w = w & 0x1fff;
    } else if (reg == 0x49 && R.lmode == 3) {
        xyx_group(w);
    } else if (reg == 0x05) {
        uint32_t a = PT(0x3010);                        // (see the header)
        if ((a & 0xe00000) == 0x600000) {
            R.dl3010 = a;
            if (PT(0x4196) != 1) R.tcopy = 0;           // (a download of its own after a copy: tex_copy)
        } else if (R.dl3010) a = R.dl3010;              // (a chunk sent after its download's close: where
                                                        // the download went; the header)
        R.lmode = 2; R.tex600 = a == 0x600000; R.texgen++;
        if (!R.tex) R.tex = calloc(2 * TEXM_BANK, 4);
        R.tbase = (a & 0xe00000) == 0x600000 ? (size_t)((a >> 20) & 1) * TEXM_BANK + (size_t)(a & 0xfffff) * 2 : 2 * TEXM_BANK;
        // The words go to the word's bits 31:12, in 2-word units from the start of 0x3010's bank
        // (INFERRED 2026-11-27, see the header: the same as 0x3010's offset, or a copy's chunk's
        // place; GUESS: 20 bits wide, 47:32 and 11:0 were always 0).  R.tbase stays 0x3010's place,
        // which a copy's texels count from (tex_copy).
        R.tpos = R.tbase;
        if (R.tbase < 2 * TEXM_BANK) {
            R.tpos = (size_t)((a >> 20) & 1) * TEXM_BANK + (size_t)((w >> 12) & 0xfffff) * 2;
            if (R.tpos > 2 * TEXM_BANK) R.tpos = 2 * TEXM_BANK;
        }
        if (R.tex600) R.ntex = 0;
        R.tload = 0;
    } else if (reg == 0x49 && R.lmode == 2) {
        uint32_t v = R.tcopy ? tex_copy((uint32_t)w) : (uint32_t)w;   // (a copy's texels: tex_copy)
        if (R.tpos < 2 * TEXM_BANK) R.tex[R.tpos++] = v;
        R.tload++;
        if (R.tex600 && R.tload > R.ntex) R.ntex = R.tload;
        R.texgen++;
    } else if (reg == 0x48 && R.lmode == 2) {           // the last chunk ran ahead (see the header)
        size_t back = R.tload % 32 ? R.tload % 32 : 32;
        if (back > R.tload) back = R.tload;
        R.tload -= back;
        if (R.tpos < 2 * TEXM_BANK) R.tpos -= back;
    } else if (reg == 0x49 && R.lmode == 1) {           // (lmode 0, no XY_Image before it: nothing)
        // x0 > x1: the span goes leftwards, down to x1 + 1 (a window moved right over itself: the
        // read goes leftwards too, cp.c rbpop); x0 < x1 rightwards, up to x1 - 1, and x0 = x1 has
        // no pixel.  Each word is a pixel, drawn or not: off the screen, either side, the scissor
        // has no columns.  x1 isn't drawn either way (INFERRED 2026-12-15, docs/re-raster.md "The
        // span's last column": ge.u sends x1 = x0 + w for w pixels, SGI's diagnostics |x1 - x0|
        // words a span, and XY_X's groups stop before x1; a word more, one the GEs had left over
        // after a zoomed row or an IRIS GL scaled image, was drawn at x1 until then).
        int left = R.ileft;
        if ((left ? R.ix > R.ix1 : R.ix < R.ix1) && R.ix >= R.icx0 && R.ix <= R.icx1) {
            int64_t f[4]; for (int k = 0; k < 4; k++) f[k] = (int64_t)((w >> (12 * k)) & 0xfff);
            if (f[3] == 0xffe) {                        // a pixel read back (popup to popup): x from
                Snap s; memset(&s, 0, sizeof s); s.ci = -1;     // field 2 (see the header)
                if (R.snap && f[2] >= R.sx0 && f[2] <= R.sx1 && f[1] >= R.sy0 && f[1] <= R.sy1)
                    s = R.snap[(size_t)(f[1] - R.sy0) * (size_t)(R.sx1 - R.sx0 + 1) + (size_t)(f[2] - R.sx0)];
                int64_t sv[3] = {s.l12[0], s.l12[1], s.l12[2]};
                int off = f[2] >= W || f[1] >= H;       // (off the screen: nothing, the header)
                for (int k = 0; !off && k < abs(R.irows); k++) {
                    int64_t y = R.iy + (R.irows < 0 ? -k : k);
                    if (y < R.icy0 || y > R.icy1) continue;
                    if (R.popw) put(R.ix, y, s.pop, s.l12, s.al);
                    else img_put(R.ix, y, sv, s.al, s.ci);      // (its fragment operations)
                }
            } else if (R.istn) {                        // stencil indexes (see the header)
                for (int k = 0; k < abs(R.irows); k++) {
                    int64_t y = R.iy + (R.irows < 0 ? -k : k);
                    if (y < R.icy0 || y > R.icy1 || R.ix < 0 || R.ix >= W || y < 0 || y >= H) continue;
                    int p = (int)((H - 1 - y) * W + R.ix);
                    if (!clip_fail(p)) R.st[p] = (uint8_t)((R.st[p] & ~R.istm) | ((uint32_t)f[0] & R.istm));
                }
            } else
                for (int k = 0; k < abs(R.irows); k++) {
                    int64_t y = R.iy + (R.irows < 0 ? -k : k);
                    if (y >= R.icy0 && y <= R.icy1) img_put(R.ix, y, f, f[3], ci_mode() ? (int)(f[0] & 0xfff) : -1);
                }
        }
        R.ix += left ? -1 : 1;
    }
}

// ---- output: the PNG and the planes ----
static uint32_t crc_tab[256];
static uint32_t crc(uint32_t c, const uint8_t *p, size_t n)
{
    for (size_t i = 0; i < n; i++) c = crc_tab[(c ^ p[i]) & 0xff] ^ (c >> 8);
    return c;
}
static void chunk(FILE *f, const char *t, const uint8_t *d, uint32_t n)
{
    uint8_t h[8] = {n >> 24, n >> 16, n >> 8, (uint8_t)n, t[0], t[1], t[2], t[3]};
    fwrite(h, 1, 8, f); if (n) fwrite(d, 1, n, f);
    uint32_t c = ~crc(crc(~0u, h + 4, 4), d, n);
    uint8_t cb[4] = {c >> 24, c >> 16, c >> 8, (uint8_t)c}; fwrite(cb, 1, 4, f);
}
// The screen as shown, as a PNG: the display's active area (VW x VH, the frame buffer's lowest rows
// and leftmost columns; display row r is raster row VH - 1 - r, as gfx/shaders/present.comp)
static void png(const char *path)
{
    uint8_t *img = malloc((size_t)NPIX * 3);
    if (!img) halt("rerast: no memory for the image");
    draw_to(0);                                         // (the frame buffer, not a pixel buffer's planes)
    for (int p = 0; p < NPIX; p++) {                    // the buffer shown: the BUFFER bit (0x08) of the
        int q = R.imp[R.wid[p]] & 8 ? NPIX + p : p;     // IMP's entry for the pixel's window ID
        if (R.ci[q] >= 0 || (R.imp[R.wid[p] & 31] & 1)) {  // indexed pixels through the colormap of their
                                                        // display ID (both buffers' pixels share the
                                                        // window-ID planes; the IMP's CIMODE: the red field
                                                        // is the index, see the header), into the image
                                                        // alone, the model's colours kept (2026-12-08)
            uint32_t idx = R.ci[q] >= 0 ? (uint32_t)R.ci[q] : R.l12[q][0];
            uint32_t d = R.did[R.wid[p] & 31], len = d & 15;    // its length: log2 of its entries (X 8, GL 12);
            uint32_t base = (d >> 4) & 0x7fff, m = len ? (1u << len) - 1 : 0xff;    // (none set: as X's, GUESS)
            uint32_t c = R.cmap[(base + (idx & m)) & 0x7fff];
            for (int k = 0; k < 3; k++) img[3 * p + k] = c8(((c >> (20 - 10 * k)) & 0x3ff) * 4, k);
        } else for (int k = 0; k < 3; k++) img[3 * p + k] = c8(R.l12[q][k], k);   // (RGB: through the gamma table)
    }
    // Over and under it (2026-12-06; INFERRED from X's ReadDisplay compositor, re.so sub_5F83EF18,
    // which composes the screen as the display does: docs/re-display.md "Overlay and underlay"):
    // the popup planes when they're not 0, through the popup display ID (XMAP 0x28); else the
    // overlay, when the IMP's entry for the pixel's overlay display ID (0x20 + odid) has ENABLE
    // (4) and the bank it shows isn't 0, through the XMAP's overlay
    // display ID odid (0x20 + odid: an index's colormap base and length, as a display ID); else
    // the colour buffer, and where that is 0 (an index 0, or RGB 0 in its top 8 bits) the underlay,
    // when the IMP's CONFIG_LO (0x28) has GUNDERLAY (8), the pixel's underlay enable is set and its
    // opaque-normal bit for the buffer shown (word 0 bit 13, 12 for buffer 1) clear, through the
    // underlay display ID (XMAP 0x29).  (The IMP's OPAQUE bit, 2, isn't one X reads: not modelled.)
    // The bank shown is bank 0 (word 3's high byte, which 0x800F's overlay mask draws) when the
    // entry's BUFFER bit (1) is set, bank 1 when it's clear (INFERRED: X loads overlay display IDs
    // 0 and 1 as hwd 5 and 7, BUFFER set, with the hardware-independent mode 0x3C00, whose bit 2
    // clear has its compositor show bank 0, and draws its overlay windows there: re.so's mode
    // table at 0x5F9F1024; snapshot's rubber band, ov2, is drawn there under ODID 2 = 5)
    for (int p = 0; p < NPIX; p++) {
        uint32_t ix = 0, d = 0; int on = 0;
        if (R.pop[p]) { ix = R.pop[p]; d = R.pdid & ~15u; on = 1; }   // (length 0: the whole index)
        else {
            uint32_t ie = R.imp[0x20 + R.odid[p]], v = ie & 1 ? R.w3[p] >> 8u : R.w3[p] & 0xff;
            if ((ie & 4) && v) { ix = v; d = R.xodid[R.odid[p]]; on = 1; }
            else if ((R.imp[0x28] & 8) && (R.w2[p] & 1)) {
                int b = (R.imp[R.wid[p]] & 8) != 0, q = p + b * NPIX, zero;
                if (R.ci[q] >= 0 || (R.imp[R.wid[p] & 31] & 1)) {
                    uint32_t dd = R.did[R.wid[p] & 31], len = dd & 15, m = len ? (1u << len) - 1 : 0xff;
                    zero = !(((uint32_t)(R.ci[q] >= 0 ? R.ci[q] : R.l12[q][0])) & m);
                } else zero = !((R.l12[q][0] | R.l12[q][1] | R.l12[q][2]) >> 4);
                if (zero && !((R.nop[p] >> (b ? 2 : 3)) & 1)) { ix = R.w2[p] >> 8; d = R.udid; on = 1; }
            }
        }
        if (!on) continue;
        uint32_t len = d & 15, m = len ? (1u << len) - 1 : 0xff;
        uint32_t c = R.cmap[(((d >> 4) & 0x7fff) + (ix & m)) & 0x7fff];
        for (int k = 0; k < 3; k++) img[3 * p + k] = c8(((c >> (20 - 10 * k)) & 0x3ff) * 4, k);
    }
    uint8_t *const top = img + (size_t)3 * W * (H - VH);   // (the display's row 0)
    if (R.cur_regs[0] & 0x40) {                         // the cursor (0xE00 on negative: present.comp s12)
        int64_t x0 = (int64_t)(((R.cur_regs[2] & 15) << 8) | R.cur_regs[1]); if (x0 >= 0xe00) x0 -= 4096; x0 -= VFX;
        int64_t y0 = (int64_t)(((R.cur_regs[4] & 15) << 8) | R.cur_regs[3]); if (y0 >= 0xe00) y0 -= 4096; y0 -= VFY;
        for (int gy = 0; gy < 64; gy++)
            for (int gx = 0; gx < 64; gx++) {
                int i = gy * 8 + (gx >> 3), b = 7 - (gx & 7);
                int cc = ((R.cur_ram[0][i] >> b) & 1) * 2 + ((R.cur_ram[1][i] >> b) & 1);
                int64_t x = x0 + gx, y = y0 + gy;
                if (cc && x >= 0 && x < VW && y >= 0 && y < VH) {
                    uint32_t c = R.cur_col[cc]; uint8_t *o = top + 3 * (y * W + x);
                    o[0] = (uint8_t)c; o[1] = (uint8_t)(c >> 8); o[2] = (uint8_t)(c >> 16);
                }
            }
    }
    // zlib, stored blocks: rows of filter 0
    size_t rawn = (size_t)VH * (VW * 3 + 1);
    uint8_t *raw = malloc(rawn);
    for (int y = 0; y < VH; y++) { raw[y * (VW * 3 + 1)] = 0; memcpy(raw + y * (VW * 3 + 1) + 1, top + y * W * 3, VW * 3); }
    size_t nblk = (rawn + 65534) / 65535, zn = 2 + rawn + 5 * nblk + 4;
    uint8_t *z = malloc(zn), *o = z;
    *o++ = 0x78; *o++ = 0x01;
    uint32_t s1 = 1, s2 = 0;
    for (size_t i = 0; i < rawn; i++) { s1 = (s1 + raw[i]) % 65521; s2 = (s2 + s1) % 65521; }
    for (size_t off = 0; off < rawn; off += 65535) {
        size_t n = rawn - off < 65535 ? rawn - off : 65535;
        *o++ = off + n == rawn; *o++ = (uint8_t)n; *o++ = (uint8_t)(n >> 8); *o++ = (uint8_t)~n; *o++ = (uint8_t)(~n >> 8);
        memcpy(o, raw + off, n); o += n;
    }
    uint32_t ad = s2 << 16 | s1;
    *o++ = ad >> 24; *o++ = ad >> 16; *o++ = ad >> 8; *o++ = (uint8_t)ad;
    FILE *f = fopen(path, "wb");
    if (!f) halt("can't write %s", path);
    static const uint8_t sig[8] = {0x89, 'P', 'N', 'G', 13, 10, 26, 10};
    fwrite(sig, 1, 8, f);
    uint8_t ih[13] = {0, 0, (uint8_t)(VW >> 8), (uint8_t)VW, 0, 0, (uint8_t)(VH >> 8), (uint8_t)VH, 8, 2, 0, 0, 0};
    chunk(f, "IHDR", ih, 13); chunk(f, "IDAT", z, (uint32_t)(o - z)); chunk(f, "IEND", NULL, 0);
    fclose(f); free(raw); free(z); free(img);
    draw_to(R.pbn);
}

static void fbdump(const char *path)
{
    FILE *f = fopen(path, "wb");
    if (!f) halt("can't write %s", path);
    uint32_t hdr[4]; memcpy(hdr, "B2R-FBUF", 8); hdr[2] = 6 * W; hdr[3] = H;
    fwrite(hdr, 4, 4, f);
    draw_to(0);                                          // (the frame buffer, not a pixel buffer's planes)
    static uint16_t row[6 * W_MAX * 4];
    for (int y = 0; y < H; y++) {
        for (int x = 0; x < 6 * W; x++) {
            int b = x / W, p = (H - 1 - y) * W + (x % W), q = p + (b & 1) * NPIX;
            if (b == 5) {                                // the plane words (pw_get): word 3 (the overlay's
                uint16_t *o = row + 4 * x;               // banks), word 2 (the underlay), word 0 but its
                o[0] = R.w3[p]; o[1] = R.w2[p];          // bits 9:8 (made from word 3)
                o[2] = (uint16_t)(pw_get(p, 0) & ~0x300); o[3] = 0;
                continue;
            }
            if (b == 2) {                                // the depth: bits 15:0, 31:16; the stencil
                uint16_t *o = row + 4 * x; o[0] = (uint16_t)R.z[p]; o[1] = (uint16_t)((uint32_t)R.z[p] >> 16);
                o[2] = R.st[p]; o[3] = R.cid[p];
                continue;
            }
            if (b == 3 || b == 4) {                      // the accumulation buffer: R, G, B, 16 bits each;
                uint16_t *o = row + 4 * x;               // a 24-bit buffer's high 12 bits after
                for (int k = 0; k < 3; k++) o[k] = b == 3 ? (uint16_t)R.acc[p][k] : R.acchi[p][k];
                o[3] = 0;
                continue;
            }
            uint16_t r = R.l12[q][0], g = R.l12[q][1], bl = R.l12[q][2], a = (uint16_t)(R.al[q] << 4);
            if (R.ci[q] >= 0) { r = (uint16_t)R.ci[q]; a |= 1; }   // (A: bit 0 an index, 15:4 the alpha)
            uint16_t *o = row + 4 * x; o[0] = r; o[1] = g; o[2] = bl; o[3] = a;
        }
        fwrite(row, 2, 6 * W * 4, f);
    }
    fclose(f);
    draw_to(R.pbn);
}

static void frame_png(void)                     // --frames: PREFIX_NNNNN.png, the screen as shown now
{
    char path[1024];
    snprintf(path, sizeof path, "%s_%05ld.png", R.fprefix, R.nframe++);
    png(path);
}

// --vof FILE: the display's video format, as gfxview's (SGI's dg2/vof/*.u; gfx/vof.asm vof_body,
// vof_set, recfg_fb): its active area and the cursor's offsets, and the frame buffer, 1280 x 1024
// or, where the format is larger, the fewest steps of 320 columns and 256 rows that hold it
static uint32_t be32(const uint8_t *p) { return (uint32_t)p[0] << 24 | (uint32_t)p[1] << 16 | (uint32_t)p[2] << 8 | p[3]; }
static void vof(const char *path)
{
    static uint8_t b[1 << 16];
    FILE *f = fopen(path, "rb");
    size_t n = f ? fread(b, 1, sizeof b, f) : 0, at = 0;
    if (f) fclose(f);
    if (n >= 0x14 && be32(b) == 0x45810003 && be32(b + 0x10) == 0xe04) at = be32(b + 0xc);   // the body
    if (!at || at + 0xe04 > n) halt("rerast: --vof: not a video format file: %s", path);
    const uint8_t *i = b + at + 0x54 + 0xd30;           // the file info
    VW = (int)be32(i); VH = (int)be32(i + 4); VFX = (int)be32(i + 8); VFY = (int)be32(i + 12);
    if (VW < 1 || VW > W_MAX || VH < 1 || VH > H_MAX) halt("rerast: --vof: %d x %d: more than the model holds", VW, VH);
    int w = (VW + 319) / 320 * 320, h = (VH + 255) / 256 * 256;
    W = w > 1280 ? w : 1280; H = h > 1024 ? h : 1024;
}

int main(int argc, char **argv)
{
    if (getenv("RERAST_REGLOG")) setvbuf(stderr, NULL, _IOFBF, 1 << 16);   // (the register log
    // unbuffered, a write a line: ep4's whole replay, 8 million lines, took 14 s, the drawing 0.8 s)
    int survey = 0, na = 0; char *args[4] = {0}; const char *texpath = NULL, *lutpath = NULL;
    enum { CUT_MAX = 64 };                              // (as getest -c's)
    const char *cutpng[CUT_MAX], *cutfb[CUT_MAX]; int ncut = 0;
    for (int i = 1; i < argc; i++) {
        if (!strcmp(argv[i], "--survey")) survey = 1;
        else if (!strcmp(argv[i], "--tex") && i + 1 < argc) texpath = argv[++i];
        else if (!strcmp(argv[i], "--lut") && i + 1 < argc) lutpath = argv[++i];
        else if (!strcmp(argv[i], "--cut") && i + 2 < argc && ncut < CUT_MAX) { cutpng[ncut] = argv[++i]; cutfb[ncut++] = argv[++i]; }
        else if (!strcmp(argv[i], "--polys")) R.polys = 1;
        else if (!strcmp(argv[i], "--pt")) R.ptlog = 1;
        else if (!strcmp(argv[i], "--snaps")) R.snaplog = 1;
        else if (!strcmp(argv[i], "--frames") && i + 2 < argc) { R.fprefix = argv[++i]; R.frames = atoi(argv[++i]); }
        else if (!strcmp(argv[i], "--vof") && i + 1 < argc) vof(argv[++i]);
        else if (!strcmp(argv[i], "--rms") && i + 1 < argc) {   // the RM count: 1, 2 or 4
            RMS = atoi(argv[++i]);
            if (RMS != 1 && RMS != 2 && RMS != 4) { fprintf(stderr, "rerast: --rms: 1, 2 or 4\n"); return 1; }
        }
        else if (!strcmp(argv[i], "--rmtype") && i + 1 < argc) {   // the RM type: 4 or 5 (its texture memory)
            int t = atoi(argv[++i]);
            if (t != 4 && t != 5) { fprintf(stderr, "rerast: --rmtype: 4 or 5\n"); return 1; }
            TEXM_BANK = t == 5 ? TEXM_BANK5 : 1 << 19;
        }
        else if (na < 4) args[na++] = argv[i];
    }
    if (na < 2) { fprintf(stderr, "usage: rerast x.rast out.png [fb.bin] [--survey] [--polys] [--pt] [--frames PREFIX N] [--snaps] [--tex FILE] [--lut FILE] [--cut PNG FB]... [--rms 1|2|4] [--rmtype 4|5] [--vof FORMAT.u]\n"); return 1; }
    for (uint32_t i = 0; i < 256; i++) { uint32_t c = i; for (int k = 0; k < 8; k++) c = c & 1 ? 0xedb88320u ^ (c >> 1) : c >> 1; crc_tab[i] = c; }
    for (int i = 1; i < 1024; i++)                      // the gamma table until the stream loads one:
        R.dac[i] = 0x010101u * (uint32_t)(int)(255 * pow(i / 1023.0, 1 / 1.7) + 0.5);   // IRIX's (vk.asm fill_lut)
    for (int q = 0; q < 2 * NPIX; q++) R.ci[q] = -1;
    R.lop = -1;
    FILE *f = fopen(args[0], "rb");
    if (!f) { fprintf(stderr, "rerast: can't open %s\n", args[0]); return 1; }
    fseek(f, 0, SEEK_END); long long sz = _ftelli64(f); fseek(f, 0, SEEK_SET);
    size_t n = (size_t)(sz / 8);
    uint32_t *d = malloc(n * 8 + 8);
    if (fread(d, 8, n, f) != n) { fprintf(stderr, "rerast: short read\n"); return 1; }
    fclose(f);
    GEFOut gefs[16]; memset(gefs, 0, sizeof gefs);
    for (int g = 0; g < 16; g++) gefs[g].sink = word;
    for (size_t i = 0; i < n; i++) {                    // the stream
        uint32_t a = d[2 * i], v = d[2 * i + 1];
        if (a >> 24 == 0x0f) { vc(a & 0xffffff, v); continue; }
        if (a >> 24 == 0x09) {                          // getest -c's cut N: its frame (--cut);
            uint32_t k = a & 0xffffff;                  // with --pt a line "cut N" (stages of a
            if (R.ptlog) printf("cut %u\n", k);         // trace told apart: impdis.py)
            if (k < (uint32_t)ncut) {
                if (strcmp(cutpng[k], "-")) png(cutpng[k]);
                if (strcmp(cutfb[k], "-")) fbdump(cutfb[k]);
            }
            continue;
        }
        if (a >> 24 == 0x0d) {                          // a Triangle Bus word in one record (getest -r;
            for (int g = 0; g < 16; g++) gef_flush(&gefs[g]);   // repipe's GE 0 words, after its
            word(NULL, 0, (a >> 16) & 0xff, (uint64_t)(a & 0xffff) << 32 | v);   // stores before:
            continue;                                   // reg, bits 47:32; 31:0)
        }
        if (a >> 24 == 0x0e) {                          // a Triangle Bus word: low 32 bits, then a
            uint32_t hi = i + 1 < n ? d[2 * (i + 1) + 1] : 0;   // record with bits 47:32
            i++;
            word(NULL, (a >> 16) & 1, a & 0xff, (uint64_t)(hi & 0xffff) << 32 | v);
            continue;
        }
        gef_feed(&gefs[a >> 28], a & 0x0fffffff, v);
    }
    if (survey) {                                       // (before png: it reads no registers)
        long drawn = 0;
        for (int q = 0; q < 2 * NPIX; q++) drawn += R.touched[q] || (q < NPIX && R.popset[q]);
        printf("drawn %ld\n", drawn);
        for (int r = 0; r < 128; r++) if (R.reg_read[r]) printf("read reg %02x\n", r);
        for (int r = 0; r < 65536; r++) if (R.pt_read[r]) printf("read pt %04x\n", r);
        // what was written: "wrote reg RR count", "wrote pt AAAA count nvalues v..." (up to 8
        // distinct values listed; nvalues 9: more than 8); cmdmap.py coverage reads them
        for (int r = 0; r < 128; r++) if (R.reg_n[r]) printf("wrote reg %02x %u\n", r, R.reg_n[r]);
        for (int r = 0; r < 65536; r++) if (R.pt_n[r]) {
            printf("wrote pt %04x %u %d", r, R.pt_n[r], R.pt_nv[r]);
            for (int i = 0; i < R.pt_nv[r] && i < 8; i++) printf(" %08x", R.pt_v[r][i]);
            printf("\n");
        }
    }
    if (strcmp(args[1], "-")) png(args[1]);
    if (na > 2) fbdump(args[2]);
    if (texpath) {                                      // --tex: texture memory, both banks, u32 words (2 TEXM_BANK)
        FILE *tf = fopen(texpath, "wb");
        if (!tf) halt("can't write %s", texpath);
        static uint32_t zero[1024];
        for (size_t k = 0; k < 2 * TEXM_BANK; k += 1024) fwrite(R.tex ? R.tex + k : zero, 4, 1024, tf);
        fclose(tf);
    }
    if (lutpath) {                                      // --lut: the gamma table at the end, as gfxview
        FILE *lf = fopen(lutpath, "wb");                // -L writes it (u32[4096]: the 12-bit value v's
        if (!lf) halt("can't write %s", lutpath);       // DAC entry v >> 2, 0x00BBGGRR)
        for (int v = 0; v < 4096; v++) fwrite(&R.dac[v >> 2], 4, 1, lf);
        fclose(lf);
    }
    return 0;
}
