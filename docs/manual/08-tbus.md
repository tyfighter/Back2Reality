# Chapter 8. The Triangle Bus

<!-- ix Triangle Bus -->
This chapter describes the Triangle Bus, which carries the output of the Geometry Engines to the
raster memory boards, and the primitives that the raster memory boards understand. It covers these
topics:

* [“What the Triangle Bus Does”](#what-the-triangle-bus-does)
* [“Words and Registers”](#words-and-registers)
* [“Raster Coordinates”](#raster-coordinates)
* [“Triangles”](#triangles)
* [“Lines and Points”](#lines-and-points)
* [“Line Stipple”](#line-stipple)
* [“Patterns and Glyphs”](#patterns-and-glyphs)
* [“Images”](#images)
* [“Texture Loads”](#texture-loads)
* [“Rectangles and Clears”](#rectangles-and-clears)
* [“The Scissor”](#the-scissor)
* [“Passthrough Words”](#passthrough-words)
* [“Testing the Bus”](#testing-the-bus)

[Appendix D, “Triangle Bus Registers”](d-tbusregisters.md) lists the registers with their addresses
and number formats.

## What the Triangle Bus Does

A Geometry Engine can receive the vertices of any triangle, and a triangle can cover pixels anywhere
on the screen. Every Geometry Engine must therefore be able to reach every Fragment Generator. The
Triangle Bus makes this connection by broadcast: the Geometry Engines take turns in sending, and all
Fragment Generators on all raster memory boards receive every word. Each Fragment Generator works on
the part of a triangle that falls on its own pixels, and ignores the rest. [Figure
8-1](#fig-tbus-overview) shows the arrangement.

![Figure 8-1](figures/tbus-overview.svg)

<a id="fig-tbus-overview"></a>**Figure 8-1** Geometry Engines and Fragment Generators on the Triangle Bus

<!-- ix Triangle Bus: bandwidth -->
The Triangle Bus has these properties:

* It carries 48 bits of data and a 7-bit register address in each word.
* Every Fragment Generator of every board receives each word. Each has a ready line of its own, with
  which it delays the next word when its input FIFO is full.†
* It transfers 240 MB per second, which is 40 million words.
* It carries everything that the raster memory boards receive: primitives, images, textures and
  state. All of it travels in one sequence, so that a change of state takes effect exactly between
  two primitives.
* It works in one direction. Pixels that are read back from the frame buffer return to the Command
  Processor over the *Readback Bus* (see [“Pixel Data”](05-cp.md#pixel-data)).

The Geometry Engines send in the order in which the Command Processor dealt the packets, although
they work on them at the same time. The GEFs maintain this order. They are described in [“Output
Order”](07-gef.md#output-order).

## Words and Registers

<!-- ix Triangle Bus: registers; PG_ registers -->
Each Fragment Generator has a set of the Triangle Bus registers. Most registers hold the parameters
of a primitive, and keep their contents until they are written again. A write to one of the first
five registers starts a primitive. The primitive then uses the current contents of all others.
[Table 8-1](#tab-tbus-groups) gives an overview.

<!-- table w=72,117,* wide -->
<a id="tab-tbus-groups"></a>**Table 8-1** Triangle Bus Registers by Function

| Address | Registers | Function |
|---|---|---|
| 0x00–0x04 | `PG_XY_POLY`, `PG_XY_LINE`, `PG_XY_POINT`, `PG_XY_IMAGE`, `PG_XY_X` | Start a triangle, a line, a point or character, a span of an image, a masked span |
| 0x05 | `PG_S_TEXLOAD` | Starts a texture load |
| 0x09–0x14, 0x40 | `PG_THRESH1` through `PG_DE3DLEAP`, `PG_E4` | Edge functions |
| 0x15–0x20 | `PG_DRDX` through `PG_DADLEAP` | Red, green, blue and alpha |
| 0x21–0x24 | `PG_Z` through `PG_DZDLEAP` | Depth |
| 0x25–0x34 | `PG_W` through `PG_DUDLEAP` | Texture coordinates |
| 0x42–0x44, 0x4C, 0x4F–0x51 | `PG_LINESTP1`, `PG_STPBACKGND`, `PG_LINESTPCTL`, `PG_STIPPLEINIT` and others | Line stipple, background color |
| 0x45, 0x4D | `PG_SCISSOR1`, `PG_SCISSOR2` | Scissor rectangle |
| 0x46, 0x47, 0x4E, 0x52–0x59 | `PG_COVGCTL`, `PG_MASKSEL1` and others | Antialiasing |
| 0x48, 0x49 | `PG_FINISH`, `PG_LOADDATA` | Pixels and texels |
| 0x4A | `PG_MISC` | Options for images, masked spans and textures |
| 0x7F | `PG_PASSTHROUGH` | Writes a register elsewhere on the raster memory board |

<!-- ix triangle: words on the Triangle Bus -->
The number of words that a primitive takes depends on what must be interpolated. [Table
8-2](#tab-tbus-words) lists the most common cases, as the graphics microcode sends them. At 40
million words per second, the bus can carry 1.4 million smooth-shaded triangles with depth, or 1.0
million textured triangles, per second.

<!-- table w=225,* -->
<a id="tab-tbus-words"></a>**Table 8-2** Triangle Bus Words per Primitive

| Primitive | Words |
|---|---|
| Triangle, flat-shaded | 16 |
| Triangle, flat-shaded, with depth | 20 |
| Triangle, smooth-shaded, with depth | 28 |
| Triangle, flat-shaded, with depth and texture | 32 |
| Triangle, smooth-shaded, with depth and texture | 40 |
| The same with a third texture coordinate | 44 |
| Line of the X server | 13 |
| Line, flat-shaded, with depth | 21 |
| Line, smooth-shaded, with depth | 29 |
| Span of *n* pixels of an image | *n* + 1 |
| Masked span of *n* pixels | *n*/10 + 1 |

The microcode finishes its tests before it writes the first word. A triangle that faces away from
the viewer, covers no area or lies outside the scissor rectangle takes no time on the bus.

## Raster Coordinates

<!-- ix raster coordinates; x coordinate: interleaved; interleaving: Fragment Generators -->
The origin of raster coordinates is the lower left pixel of the screen. The *y* coordinate counts
rows upward, and is a signed number of 14 bits.

The *x* coordinate is not a plain binary number. Each Fragment Generator owns two neighboring
columns in every group of ten that belongs to its board, and a coordinate on the bus names the
group, the Fragment Generator and the column. With *n* boards, group *g* belongs to board *g* mod
*n*. [Figure 8-2](#fig-tbus-columns) shows the division of the columns and the format. The value for
column *x* is

&nbsp;&nbsp;&nbsp;&nbsp;*x'* = (*x* div 10) × 16 + ((*x* div 2) mod 5) × 2 + *x* mod 2

![Figure 8-2](figures/tbus-columns.svg)

<a id="fig-tbus-columns"></a>**Figure 8-2** Columns of the Fragment Generators and the *x* Coordinate

The group number is signed. Coordinates therefore range from –2560 through 2559.† The conversions
`FX9p1p3` and `FX9p1p3S13` of the GEF compute this format from a floating point number (see [“Raster
x Coordinates”](07-gef.md#raster-x-coordinates)).

<!-- ix XY word -->
The five registers that start primitives have the same format, shown in [Figure 8-3](#fig-tbus-xy).
The word contains the row, the column of the first pixel and the column of the last. If the last
column is to the left of the first, the primitive is filled from right to left.

![Figure 8-3](figures/tbus-xy.svg)

<a id="fig-tbus-xy"></a>**Figure 8-3** Format of the Words That Start a Primitive

If a triangle or a line begins outside the scissor rectangle, the microcode starts the fill at the
edge of that rectangle, so that the first pixel is always on the screen. Images are not cut in this
way. A span of an image can begin to the left of the screen. The Fragment Generators then take and
discard the pixels up to column 0.†

## Triangles

<!-- ix triangle: scan conversion; edge function -->
A triangle is described by its *edge functions* and by a plane equation for each parameter. The
vertices themselves are not sent.

### Edge Functions

An edge function is a linear function of *x* and *y* that is zero on the edge, positive on one side
of it and negative on the other. The setup microcode computes three of them, as [Figure
8-4](#fig-tbus-triangle) shows:

* E1 belongs to the *long edge*, the one that reaches across the whole width of the triangle.
* E2 and E3 belong to the other two. Each of the slopes of E1 is the sum of the corresponding slopes
  of E2 and E3.

![Figure 8-4](figures/tbus-triangle.svg)

<a id="fig-tbus-triangle"></a>**Figure 8-4** Edge Functions and Direction of the Fill

For each edge, the microcode sends the value at the center of the first pixel and two slopes. The
value *i* columns and *j* rows further is

&nbsp;&nbsp;&nbsp;&nbsp;*E*(*i*, *j*) = *E* + *i* · *dE/dx* + *j* · *dE/dy*

Here, *i* counts columns from the first column toward the last, and *j* counts rows from the long
edge into the triangle. The direction is not sent separately. If the first column is even, the fill
goes to the right, otherwise to the left. The sign of *dE/dy* of E1 gives the vertical direction.
The microcode chooses the horizontal direction in which the long edge runs toward the inside of the
triangle, so that *dE/dx* and *dE/dy* of E1 never have the same sign.

A sample is inside the triangle if E1 has the same sign as its slope *dE/dy*, and E2 and E3 have the
opposite sign. If an edge passes exactly through the sample, only one of the two triangles that
share the edge takes it. Meshes of triangles have neither gaps nor pixels that are drawn twice.

The slopes are 1024 times the lengths of the edges in pixels, in units of 2<sup>–19</sup>. Since the
microcode has placed the vertices on a grid of 1/16 pixel, the slopes are exact. Only the signs of
the edge functions matter, and an edge that is too long or too short for the format can be sent on
another scale.† The edges of smooth and multisampled polygons are scaled so that the larger slope of
each is 1, and their fill starts up to two pixels further out, so that pixels covered in part are
included.

### The Fill

<!-- ix triangle: fill; leap; DYDLEAP; threshold registers -->
A Fragment Generator moves along the long edge from the first column to the last. In each of its
pairs of columns, it begins at the long edge and moves away from it, two rows at a time, until it
has crossed one of the other two edges.† The following registers support this method:

* The *leaps* contain the change over ten columns, which is the distance from one of its pairs of
  columns to the next. For each edge function and each parameter,

  &nbsp;&nbsp;&nbsp;&nbsp;*leap* = 10 · *d/dx* + `DYDLEAP` · *d/dy*

  `DYDLEAP`, in the upper bits of `PG_E1`, is a number of rows. It is zero for triangles. A leap
  then stays in the same row, and because of the direction of the long edge, it ends in front of the
  triangle and never inside.† For lines, `DYDLEAP` is the even number of rows by which the line
  rises in ten columns, so that the next pair of columns also begins on the line. The leaps are the
  same for any number of raster memory boards. With two or four boards, a Fragment Generator takes
  two or four of them at a time.†
* The *thresholds* contain multiples of the slopes with the opposite sign: `PG_THRESH1` contains
  –*dE/dy* and –3 · *dE/dy* of E1, and `PG_THRESH2` contains –2 · *dE/dy* of E2 and of E3, less
  *dE/dx* if the two slopes differ in sign or *dE/dy* is zero. By comparing an edge function with
  its thresholds, the Fragment Generator learns without an addition whether the edge will be crossed
  in the next rows.‡

For lines, points and smooth polygons, a margin is included in the thresholds. It is half the sum of
the two slopes, which is half a pixel, for points and smooth polygons, and 0.2 percent of the sum
for lines.

### Parameters

<!-- ix plane equation; color: on the Triangle Bus -->
Color, alpha, depth and texture coordinates vary linearly over the triangle. For each, the microcode
sends the value at the center of the first pixel, the slopes in *x* and *y*, for the same directions
as those of the edges, and the leap.

* The colors and alpha have 12 bits with 10 bits of fraction. The value at the first pixel shares a
  word with the leap. Values outside the range 0 to 4095 can occur when the center of the first
  pixel lies outside the triangle. They are not drawn: the Fragment Generators take the color of a
  pixel at a place that is inside the triangle (see [“Parameters”](09-fragments.md#parameters)).
* The depth is a 36-bit number with 12 bits of fraction.
* The texture coordinates are sent as *s/w*, *t/w* and *r/w*, together with 1/*w*, all with 12 bits
  of fraction. The Fragment Generators divide them for each pixel, so that textures are correct in
  perspective.

In color index mode, the red parameter carries the index.

A parameter that is not needed is not sent. For flat-shaded triangles, only the values of the colors
are sent. The slopes have been set to zero before.†

## Lines and Points

<!-- ix line: scan conversion; point: scan conversion; E4 register -->
A line is a narrow rectangle, and so is a point. Both are described by two pairs of parallel edges,
as shown in [Figure 8-5](#fig-tbus-line). A sample is inside if it is between the edges of both
pairs.

![Figure 8-5](figures/tbus-line.svg)

<a id="fig-tbus-line"></a>**Figure 8-5** Edge Functions of a Line

* E1 is the side that the fill reaches first, and E2 the other. They have the same slopes, and their
  values differ by the width of the line.
* E3 is the far end. The end at the first pixel has the same slopes and the value E3 + E4, where E4
  (`PG_E4`) is the length of the line.

For lines without antialiasing, the ends are parallel to the columns if the line is closer to the
horizontal, and parallel to the rows if it is closer to the vertical. A line of width one then has
exactly one pixel in each column or row, and a wide line is a band of *n* pixels in each. For smooth
lines, the slopes are those of vectors of a constant length, so that E1 and E2 measure the distance
from the center of the line. The Fragment Generators use this distance to look up the coverage of a
pixel (see [“Antialiasing”](09-fragments.md#antialiasing)). The ends of a smooth line are
perpendicular to it.

The fill is that of a triangle whose long edge is one side of the line. Because `DYDLEAP` follows
the slope of the line, the Fragment Generators do not have to search for it in each group of
columns. The parameters are the same as those of triangles, and lines can be shaded, textured and
fogged.

A point is a square with sides parallel to the axes. A point of size one covers exactly one pixel
center.

The IRIS GL can draw lines and points whose width or size has a fraction. In OpenGL, the microcode
rounds the width or the size to a whole number unless the line or the point is smooth. It draws
nothing if the result is zero.

## Line Stipple

<!-- ix line stipple; setlinestyle(); PG_LINESTP1; PG_STIPPLEINIT -->
A line can be drawn in a pattern of 16 bits. **setlinestyle()** and **lsrepeat()** in the IRIS GL,
and **glLineStipple()** in OpenGL, set the registers `PG_LINESTP1` and `PG_LINESTPCTL`. The first
contains the pattern, with the bit for the first pixel in bit 0. The second contains the bit that
turns the stipple on (bit 1) and the repeat factor with a negative sign (bits 10:3).

The pattern must continue from one segment of a line to the next. Before each segment, the microcode
writes the state of the stipple at its first pixel to `PG_STIPPLEINIT`: the current bit of the
pattern in bits 11:8, and in bits 7:0 the count of pixels up to the next bit, which is negative.
`PG_STIPPLE1` and `PG_STIPPLE2` contain how far this state advances in 1, 2, 8 and 16 pixels and in
one, two and four leaps, so that the Fragment Generators need no division. They compute the bit for
each pixel from its distance along the longer axis of the segment. All pixels of a column or row of
a wide line therefore have the same bit.


## Patterns and Glyphs

<!-- ix pattern; glyph; setpattern(); X server: text -->
The raster memory board holds a pattern of 32 × 32 bits, which the microcode writes to the
passthrough registers 0x4140 through 0x415F, one row in each. It covers the whole screen by
repetition. The passthrough registers 0x4182 and 0x4183 move its origin.

The pattern mode (passthrough register 0x418E) determines its use:

* 0: The pattern is not used.
* 3: Triangles are drawn only where the pattern has a 1. **setpattern()** and **glPolygonStipple()**
  use this mode, and set the origin to that of the window.
* 2: Points, lines and triangles are drawn only where the pattern has a 1.† In this mode, a point
  can draw a character: the microcode writes the bits of the character to the pattern, aligns the
  pattern with the position of the character, and sends a point with the size of the character.
  Characters of the IRIS GL, bitmaps of OpenGL and the text of the X server in IRIX 5.3 are drawn in
  this way. The X server also uses this mode for stipples, with one point or line for each rectangle
  that must be filled.

The pattern stays in place after a primitive has used it. Several characters can therefore be
written to it at a time, and drawn with one point for each.

A character goes through all the steps that other fragments go through. It has a depth, and it can
be textured, blended and fogged.†

## Images

<!-- ix image: spans; PG_XY_IMAGE; PG_LOADDATA; copy: pixels -->
An image is sent in horizontal spans. `PG_XY_IMAGE` contains the row, the first column and the
column after the last. Each of the following writes to `PG_LOADDATA` contains one pixel, with 12
bits for each component: red in bits 11:0, green in bits 23:12, blue in bits 35:24 and alpha in bits
47:36. A span contains the pixels of one packet, or those of its pixels that lie in the same row.
Consecutive packets come from consecutive Geometry Engines. A span can also run from right to left.
Its last column is then to the left of the first, and bit 1 of `PG_MISC`, which is 1 for images from
left to right, is 0.

To enlarge an image, the microcode repeats each pixel within the span. It does not repeat the span:
bits 33:19 of `PG_E2` contain the number of rows that each pixel fills, which is 1 without a zoom
and negative if the rows go down.

Copies inside the frame buffer use the same primitive. The pixels are read back to the Command
Processor, which deals them to the Geometry Engines, and they return to the raster memory boards as
the spans of an image (see [“Copies”](10-image.md#copies)).

The fragments of an image go through the stencil test, blending, the logical operation and the
masks. The depth test, the alpha test, fog and texture do not apply to them. If a program has turned
on the depth test, the alpha test or fog, the OpenGL microcode sends each pixel of the image as a
point.

### Masked Spans

<!-- ix masked span; PG_XY_X; X server: bitmaps -->
Text and bitmaps of the X server in IRIX 6.2 and later use `PG_XY_X`. It starts a span of the
current color. Each of the following writes to `PG_LOADDATA` contains ten pixels: an enable mask in
bits 25:16 and the bits of the image in bits 9:0. A pixel is drawn if both of its bits are 1. If bit
7 of `PG_MISC` is set, a pixel whose image bit is 0 is drawn in the color of `PG_STPBACKGND`.†

Ten columns are one group of the interleave, in which each Fragment Generator owns two. A 1-bit
image needs a tenth of the words that `PG_XY_IMAGE` would need.

## Texture Loads

<!-- ix texture: load; PG_S_TEXLOAD; PG_FINISH -->
The Triangle Bus is also the path into texture memory. A texture is loaded in these steps:

1. The microcode writes the bank and the place of the texture in it to passthrough register 0x3010.
2. `PG_S_TEXLOAD` starts a block of texels. It contains the place of the first one, in units of 8
   bytes, as an *s* coordinate.†
3. Each write to `PG_LOADDATA` contains 32 bits of texels: two texels of 16 bits, for example. A
   block has 32 words, in some loads 16.
4. A write to `PG_FINISH` ends a block that is not full. Copies into a texture and the loads of
   OpenGL end every block with it.

Every Fragment Generator has its own copy of all textures. A load is therefore received by all of
them at the same time and is not faster with more boards. [“Texture
Memory”](09-fragments.md#texture-memory) describes the organization of texture memory.

## Rectangles and Clears

<!-- ix clear; rectangle: fill; block clear -->
Clearing the screen as two triangles would take much longer than necessary, since the Fragment
Generators would have to produce every pixel. The raster memory boards have a faster way. The
microcode writes the corners of a rectangle to the passthrough registers 0x4190 through 0x4193, the
pixel value to the Image Engines, and an operation code to 0x4194, which starts the operation:

* 0: Fill the rectangle. The Image Engines write the pixel value to all of its pixels.
* 4: Block clear. The Image Engines clear whole blocks, which are 80 pixels wide for each raster
  memory board. The microcode uses this operation for the middle part of a rectangle, and operation
  0 for its edges.
* 8 and higher (bit 3 set): Read the rectangle. The pixels go to the Command Processor, or stay on
  the board as the source of a copy or a texture load.

What a fill writes is not fixed. It is given by a program for the Image Engines, and can include the
color, the depth, the stencil planes, window IDs, or all of them at once (see
[“Fills”](10-image.md#fills)).

## The Scissor

<!-- ix scissor; PG_SCISSOR1; scrmask(); glScissor() -->
`PG_SCISSOR1` contains the lowest and the highest row that can be drawn, and `PG_SCISSOR2` the first
and the last column in the interleaved format. Both ends are included. [Figure
8-6](#fig-tbus-scissor) shows the formats. The scissor applies to triangles, lines, points, images
and masked spans.

![Figure 8-6](figures/tbus-scissor.svg)

<a id="fig-tbus-scissor"></a>**Figure 8-6** Formats of the Scissor Registers

The microcode sets the scissor to the screen mask of the program, cut to the window and to the
screen. In the IRIS GL, **viewport()** sets the screen mask to the viewport, and **scrmask()** can
change it afterward. In OpenGL, the scissor is the rectangle of **glScissor()** while the scissor
test is on, and the whole window otherwise. A window that is partly covered by others is not
described by the scissor. Depending on the operation, the microcode repeats a clear for each visible
rectangle, or the Image Engines compare the clip ID of each pixel (see [“Window
Planes”](10-image.md#window-planes)).

## Passthrough Words

<!-- ix passthrough registers: raster memory board; PG_PASSTHROUGH; registers: raster memory board
     -->
The registers of the Triangle Bus belong to the part of the Fragment Generator that computes the
coverage and the parameters. All other registers of the raster memory board are reached through
`PG_PASSTHROUGH`. The word contains the address of the register and a value of 32 bits, as in
[Figure 8-7](#fig-tbus-pass). It travels through the Fragment Generators in the order of the
primitives.

![Figure 8-7](figures/tbus-pass.svg)

<a id="fig-tbus-pass"></a>**Figure 8-7** Format of a Passthrough Word

The addresses fall into the blocks listed in [Table 8-3](#tab-tbus-blocks). They are used mainly for
state that changes rarely, such as the texture environment, the texture filter, the alpha test, the
depth function and the programs of the Image Engines. A change of such state costs one word on the
bus and does not require that the pipe be empty.

<!-- table w=90,* -->
<a id="tab-tbus-blocks"></a>**Table 8-3** Passthrough Addresses†

| Addresses | Function |
|---|---|
| 0x1000–0x10FF | Texture addressing: size, levels, clamping |
| 0x2000–0x20FF | Texture data path, including the shadow comparison |
| 0x2100–0x21FF | Texture lookup table |
| 0x3000–0x30FF | Texture filter, base address in texture memory |
| 0x4000–0x407F | Fog table |
| 0x4100–0x413F | Coverage tables for smooth lines and points |
| 0x4140–0x415F | Pattern |
| 0x4160–0x4167 | Alpha to sample mask table |
| 0x4180–0x4199 | Sample masks, pattern mode, texture environment, rectangles, alpha test |
| 0x7200 | Texture format |
| 0x8000–0x8013 | Image Engines: mode, depth and stencil functions, fill values, masks, sample positions |
| 0x8040–0x807F | Image Engines: programs |

## Testing the Bus

<!-- ix diagnostics: Triangle Bus; checksum: raster memory board; init sequence -->
The raster memory boards can be tested without Geometry Engine microcode. The diagnostics send
prepared streams of Triangle Bus words and compare the results with expected values. There are
streams for edges, smooth lines, texture formats, the programs of the Image Engines and many other
functions.

The four chips of a Fragment Generator compute checksums of their data while register 0x7A contains
1.† The diagnostics write 0 to this register, read the checksums over the scan chains, and compare
them with those in the stream. Revision 6 of the IMP chip has no checksums. Streams that read pixels
back test it through the checksums of the IB chip. A faulty chip also spoils the data of the chips
that follow it. If several checksums are wrong, the first of these chips in the direction of the
data is the one to suspect (see [“Test Streams”](18-diagnostics.md#test-streams)).
