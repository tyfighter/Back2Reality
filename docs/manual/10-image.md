# Chapter 10. The Image Engines and the Frame Buffer

<!-- ix Image Engine; frame buffer -->
This chapter describes the Image Engines, which contain the frame buffer and carry out all
operations on stored pixels. It covers these topics:

* [“What an Image Engine Does”](#what-an-image-engine-does)
* [“Tiles”](#tiles)
* [“Pixel Sizes”](#pixel-sizes)
* [“Layout of a Pixel”](#layout-of-a-pixel)
* [“Window Planes”](#window-planes)
* [“Operations on Fragments”](#operations-on-fragments)
* [“Stencil and Depth Tests”](#stencil-and-depth-tests)
* [“Blending and Logical Operations”](#blending-and-logical-operations)
* [“Multisampled Pixels”](#multisampled-pixels)
* [“The Accumulation Buffer”](#the-accumulation-buffer)
* [“Fills”](#fills)
* [“Image Engine Programs”](#image-engine-programs)
* [“Reading Pixels”](#reading-pixels)
* [“Copies”](#copies)

The register addresses in this chapter are those of passthrough registers. [Appendix D, “Triangle
Bus Registers”](d-tbusregisters.md) lists them all.

## What an Image Engine Does

<!-- ix IMP chip; frame buffer: memory -->
An Image Engine is a processor for the pixels of a small part of the screen. It has a DRAM of 256K ×
16 bits of its own, and no other processor has access to this memory. Each Fragment Generator is
connected to 16 Image Engines, so that a raster memory board has 80. Four Image Engines share a
chip. [Figure 10-1](#fig-image-ie) shows the arrangement. In the diagnostics and in the names of
registers, an Image Engine is called *IMP*, for image memory processor.

![Figure 10-1](figures/image-ie.svg)

<a id="fig-image-ie"></a>**Figure 10-1** Image Engines of One Fragment Generator

An Image Engine has these functions:

* It receives fragments over a path of 4 bits, and tests and merges them with the pixels in its
  memory.
* It fills its part of a rectangle with a value.
* It delivers its pixels when an area is read back.
* It sends its pixels to the display generator during the refresh of the screen, over a path of 1
  bit at 50 MHz. The 80 paths of a board carry 500 MB per second.

<!-- ix DRAM: frame buffer; refresh of the screen -->
The frame buffer consists of ordinary DRAM, not of video RAM with a separate port for the display.
In a system with two boards, the memories have a bandwidth of 6,400 MB per second. The refresh of a
screen of 1280 × 1024 pixels at 76 Hz takes about 12 percent of it.

## Tiles

<!-- ix tile; frame buffer: tiles -->
The frame buffer is organized in *tiles*. A tile is 8 rows high, and 80 columns wide for each raster
memory board. It is the unit in which memory is assigned to the screen. A tile gives each Image
Engine eight pixels, one in every row.

[Figure 10-2](#fig-image-tile) shows a tile of a system with one board. In each group of ten
columns, a Fragment Generator owns two, and the 16 pixels of these two columns belong to its 16
Image Engines.

![Figure 10-2](figures/image-tile.svg)

<a id="fig-image-tile"></a>**Figure 10-2** A Tile and Its Image Engines

<!-- ix pixel: Image Engine that holds it; interleaving: raster memory boards; interleaving: Image
     Engines; raster memory board: columns of the screen -->
If there are several boards, the groups of ten columns go to them in turn. In a system with *n*
boards, the pixel in column *x* and row *y*, counted from the lower left corner of the screen, has
the following place:

* The number of the raster memory board is (*x* div 10) mod *n*.
* The number of the Fragment Generator is (*x* mod 10) div 2.
* The number of the Image Engine is 2*p* + *x* mod 2. [Table 10-1](#tab-image-pairs) gives *p*, the
  number of a pair of Image Engines. The row in the tile is *y* mod 8. The group is (*x* div 10*n*)
  mod 8, which counts only the groups of the same board.

<!-- table w=72,30,30,30,30,30,30,30,30 tight -->
<a id="tab-image-pairs"></a>**Table 10-1** Pairs of Image Engines by Row and Group

| Row \ Group | 0 | 1 | 2 | 3 | 4 | 5 | 6 | 7 |
|---|---|---|---|---|---|---|---|---|
| 0 | 2 | 3 | 0 | 1 | 6 | 7 | 4 | 5 |
| 1 | 3 | 2 | 6 | 7 | 0 | 1 | 5 | 4 |
| 2 | 6 | 7 | 3 | 2 | 5 | 4 | 0 | 1 |
| 3 | 7 | 6 | 5 | 4 | 3 | 2 | 1 | 0 |
| 4 | 5 | 4 | 7 | 6 | 1 | 0 | 3 | 2 |
| 5 | 4 | 5 | 1 | 0 | 7 | 6 | 2 | 3 |
| 6 | 1 | 0 | 4 | 5 | 2 | 3 | 7 | 6 |
| 7 | 0 | 1 | 2 | 3 | 4 | 5 | 6 | 7 |

Every row and every column of the table contains all eight pairs. Neighboring pixels are therefore
always in different memories. Horizontal and vertical lines are spread as evenly as areas, and even
a small triangle keeps many Image Engines busy.

The memory of an Image Engine is addressed by a word number of 18 bits. The upper 3 bits are the row
in the tile. The bits below them are the number of the tile, counted along the rows of tiles, and
the number of the word in the pixel.

When the video format is loaded, the kernel computes the number of tiles in a row. The commands that
start the textport and the X server pass it to the raster memory boards (register 0x418B). The width
of the screen is rounded up to whole tiles.

## Pixel Sizes

<!-- ix pixel size; frame buffer: pixel sizes; sample: number -->
The memory of each Image Engine can be divided into 16K, 8K or 4K pixels. The pixels then have 256,
512 or 1024 bits. [Table 10-2](#tab-image-sizes) lists the sizes and what they make possible.

<!-- table w=48,48,66,54,* -->
<a id="tab-image-sizes"></a>**Table 10-2** Pixel Sizes

| Size | Bits | Pixels per Image Engine | Tiles | Samples per Pixel |
|---|---|---|---|---|
| Small | 256 | 16K | 2048 | None |
| Medium | 512 | 8K | 1024 | 4, or 8 with 8-bit colors and 24-bit depth, or with 12-bit colors and no depth |
| Large | 1024 | 4K | 512 | 4 or 8, or 16 with 8-bit colors and 24-bit depth |

The number of tiles does not depend on the number of boards, but the tiles of a system with more
boards are wider. Additional boards can therefore be used for a larger screen, for more bits per
pixel, or for both. [Table 10-3](#tab-image-screens) lists screens that use the memory of each
combination almost completely. Of the pixel sizes with which a screen fits, the kernel always
chooses the largest.

<!-- table w=90,81,81,* -->
<a id="tab-image-screens"></a>**Table 10-3** Largest Screens

| Boards | Large Pixels | Medium Pixels | Small Pixels |
|---|---|---|---|
| 1 | 640 × 512 | 960 × 680 | 1280 × 1024 |
| 2 | 960 × 680 | 1280 × 1024 | 1920 × 1360 |
| 4 | 1280 × 1024 | 1920 × 1360 | 2560 × 2048 |

<!-- ix setmon program: pixel size -->
The pixel size is a property of the whole screen and changes only with the video format. A system
with one board that runs at 1280 × 1024 pixels cannot display multisampled windows. The same system
can display them after a change to a smaller format with **setmon**.

Register 0x8001 contains the pixel size: 0 for small, 0x20 for medium and 0x40 for large pixels.

## Layout of a Pixel

<!-- ix pixel: layout; color buffer; depth buffer; pixel: words -->
A pixel consists of 16, 32 or 64 words of 16 bits. The first four words contain the window planes.
They have the same place in every pixel, because the X server and the display generator must
interpret them without knowing the window. All other words are at the disposal of the window. The
library lays them out when a window is configured, by **gconfig()** in the IRIS GL or when an OpenGL
context is created for it. [Figure 10-3](#fig-image-layouts) shows three examples.

![Figure 10-3](figures/image-layouts.svg)

<a id="fig-image-layouts"></a>**Figure 10-3** Layouts for Double-Buffered Windows With 12-Bit Colors

The words are assigned in this order:

1. The color buffers, from word 4 on. A double-buffered stereo window has four, one for each eye and
   each phase of the double buffer. OpenGL places auxiliary buffers after them.
2. The accumulation buffer, if the window has one.
3. The depth and the stencil planes. With multisampling, the colors of the samples come first, and
   then their depths and stencils.

Words that no window needs can contain buffers that are never displayed. The hidden buffers of the
ImageVision Library take three words each, from the end of the pixel. In IRIX 6.5, the X server also
places the *pixel buffers* of OpenGL (`GLX_SGIX_pbuffer`) in unused words, in the same order as the
buffers of a window.

Register 0x8005 describes the layout. Bits 17:12 contain the number of the first color word, and
bits 5:0 the first word of the depth. In a multisampled window, bits 11:6 contain the first word of
the samples' colors. In other windows, the microcode uses them only to read a pixel buffer.

<!-- ix color: storage; alpha: storage -->
A color with 12 bits for each component takes three words, as [Figure 10-4](#fig-image-color) shows.
Alpha is always stored. A color with 8 bits for each of red, green and blue takes two words and has
no alpha. Color indexes take the place of red.

![Figure 10-4](figures/image-color.svg)

<a id="fig-image-color"></a>**Figure 10-4** Format of a 12-Bit Color

Colors are stored as linear intensities. The display generator applies the gamma correction. With
only 8 bits, the darkest steps of a linear scale would be visible as bands. With 12 bits they are
not, and errors do not add up visibly if many layers are blended.

A depth has 32 or 24 bits. It is a signed number, and the depth of the near plane is the smallest.
The stencil has up to 8 bits.

## Window Planes

<!-- ix window planes; display ID; clip ID; overlay planes; underlay planes; popup planes -->
The first four words of a pixel determine which window it belongs to and how it is displayed.
[Figure 10-5](#fig-image-planes) shows their format, and [Table 10-4](#tab-image-planes) lists the
fields.

![Figure 10-5](figures/image-planes.svg)

<a id="fig-image-planes"></a>**Figure 10-5** Format of the Window Planes

<!-- table w=48,87,* -->
<a id="tab-image-planes"></a>**Table 10-4** Fields of the Window Planes

| Word | Field | Function |
|---|---|---|
| 0 | Popup | Two planes for menus. They cover everything else and are used by **drawmode**(`PUPDRAW`) and by the popup visual of the X server |
| 0 | Opaque | One bit for each of the color buffers 0 (bit 5) to 3 (bit 2). The underlay is hidden if the bit of the displayed buffer is 1 |
| 0 | Overlay valid | One bit for each overlay buffer. A bit is 1 if the overlay contains an index other than 0 |
| 0 | Display ID | Selects one of 32 display modes for the main planes: the color buffer, the format and the color map |
| 0 | Overlay ID | Selects one of eight display modes for the overlay planes |
| 1 | Clip ID | The number of the visible part of a window (see below) |
| 1 | Tags | In multisampled windows, one bit for each of the samples 0 to 7, which is 0 if the sample is tagged (see [“Multisampled Pixels”](#multisampled-pixels)). Word 63 contains the bits of the samples 8 to 15 |
| 2 | Underlay | Eight planes under the main planes |
| 2 | Overlay clip ID, underlay clip ID | Clip IDs for windows in these planes |
| 2 | E | Turns on the underlay |
| 3 | Overlay | Two buffers with eight planes each |

The X server writes most of these fields by fills when windows are mapped, moved or removed. To swap
the buffers of a window, the server or the kernel does not change the pixels. It changes the display
mode that the display ID selects, which takes effect for all pixels of the window at the next
retrace (see [Chapter 11, “The Display Generator”](11-dg2.md)).

<!-- ix clip ID: test; window: obscured -->
**Clip IDs.** A window that is partly covered consists of several rectangles. The X server writes
the same clip ID into all visible pixels of a window in which a GL program draws. The microcode puts
this number into the mode register, bits 29:24, and turns on the comparison. The Image Engines then
discard fragments for pixels with another clip ID. The program can draw into its whole window as if
it were not covered. Windows that are fully visible do not need the test.

<!-- ix writemask(): planes; drawmode() -->
**Drawing Into the Planes.** The overlay, underlay and popup planes can be drawn with all
primitives. The microcode sets bits 17:12 of register 0x8005 to 0, and the color masks in the
registers 0x800E and 0x800F select the planes. The index is then written into the planes instead of
a color buffer.

## Operations on Fragments

<!-- ix fragment operations; mode register; IMP mode register -->
A fragment goes through the operations that [Figure 10-6](#fig-image-ops) shows. If a test fails,
the operations that follow are skipped.

![Figure 10-6](figures/image-ops.svg)

<a id="fig-image-ops"></a>**Figure 10-6** Operations of an Image Engine

Register 0x8000 is the mode register of the Image Engines. It turns the tests on and off, and
determines the interpretation of the pixels. [Figure 10-7](#fig-image-mode) shows its format, and
[Table 10-5](#tab-image-mode) describes the fields.

![Figure 10-7](figures/image-mode.svg)

<a id="fig-image-mode"></a>**Figure 10-7** Format of the Image Engine Mode Register

<!-- table w=42,42,* -->
<a id="tab-image-mode"></a>**Table 10-5** Fields of the Image Engine Mode Register

| Bits | Field | Function |
|---|---|---|
| 29:24 | Clip ID | Clip ID of the window |
| 23:21 | Format | Format of the pixel: bit 23 is 1 for 12-bit colors, bit 22 for a depth of 32 bits, and bit 21 if there is a stencil |
| 20:18 | Write | 0 for drawing, 3 for a fill. In multisampled windows, 4 for drawing, or 6 if the program reads the stored color |
| 17:16 | N | Number of samples: 0 for one, 1 for 4, 2 for 8, 3 for 16 |
| 13 | Z | Turns on the depth test |
| 12 | S | Turns on the stencil test |
| 11 | M | Turns on multisampling |
| 6:2 | Opaque | How the opaque bits are written in a window with underlay planes. All ones in other windows† |
| 1:0 | C | Clip ID test: 0 for none, 1 for the clip ID of the main planes, 2 for that of the overlay planes† |

Whether a window has a depth buffer, a stencil or several samples depends on its layout alone. A
program that never turns on a test pays for the memory, but not in performance.

## Stencil and Depth Tests

<!-- ix stencil test; stencil(); glStencilFunc() -->
The stencil test compares a reference value with the stored stencil. The comparison uses only the
bits that are set in the mask. Depending on the result of this test and of the depth test, one of
three operations modifies the stored value. The registers 0x8003 and 0x8004 control both tests, as
[Figure 10-8](#fig-image-tests) shows. [Table 10-6](#tab-image-tests) lists the codes.

![Figure 10-8](figures/image-tests.svg)

<a id="fig-image-tests"></a>**Figure 10-8** Formats of the Stencil and Depth Registers

<!-- table w=36,111,* -->
<a id="tab-image-tests"></a>**Table 10-6** Codes of the Functions and Stencil Operations

| Code | Function | Stencil Operation |
|---|---|---|
| 0 | Never | Keep |
| 1 | Less | Set to zero |
| 2 | Equal | Replace by the reference value |
| 3 | Less or equal | Increment, up to 255 |
| 4 | Greater | Decrement, down to 0 |
| 5 | Not equal | Invert |
| 6 | Greater or equal | – |
| 7 | Always | – |

<!-- ix depth test; zfunction(); glDepthFunc(); zbuffer() -->
The depth test compares the depth of the fragment with the stored depth, as signed numbers. If it
succeeds and the write bit (bit 2 of register 0x8004) is 1, the new depth is stored. The depth
buffer is not modified while the depth test is turned off, even if the write bit is 1.†

The far plane has the depth 0x7F800000 in OpenGL, and the near plane 0x80001000. The IRIS GL uses
the same range for its default **lsetdepth()**, and clears the depth buffer to 0x7FFFFFFF.

If both the stencil test and the depth test are on, their three outcomes are these:

* The stencil test fails. The operation in the *fail* field is applied.
* The stencil test succeeds, and the depth test fails. The operation in the *z fail* field is
  applied.
* Both succeed. The operation in the *z pass* field is applied, and the fragment continues.

When the depth test is off, the microcode of OpenGL puts the third operation into the *z fail* field
as well.

## Blending and Logical Operations

<!-- ix blending; blendfunction(); glBlendFunc() -->
Blending combines the color of the fragment with the stored color. Each is multiplied by a factor,
and the products are combined. The result is computed with 12 bits for each component, and clamped
to the range 0 to 4095. Alpha is treated as a fourth component.

The factor can be 0, 1, or one of the following values or its complement:

* The alpha or the color of the fragment
* The alpha or the color of the stored pixel
* A constant color or alpha, set by **blendcolor()** or **glBlendColorEXT()** and stored in the
  registers 0x800C and 0x800D
* The smaller one of the alpha of the fragment and the complement of the stored alpha, for polygons
  with alpha antialiasing

RealityEngine cannot combine the last of these factors with a constant factor for the stored color:
the result of such a combination is wrong.

The products can be added or subtracted, in either direction. The minimum or maximum of the two
colors can also be selected. In this case, the factors are not used.

<!-- ix logical operation; logicop(); glLogicOp(); XOR -->
A logical operation replaces blending. It combines the bits of the fragment with the stored bits, by
one of the 16 functions of two variables. The code of the function is that of the X server's *alu*,
of **logicop()** and of **glLogicOp()**, which are identical. X servers and window managers use the
exclusive OR to draw outlines that can be removed by drawing them again.

<!-- ix color mask; writemask(); RGBwritemask(); glColorMask() -->
The color mask selects the bits that are written, with 12 bits for each component, in the registers
0x800E and 0x800F. It applies to the result of blending or of the logical operation.

None of these functions has a mode bit of its own. The microcode translates each combination into a
program for the Image Engines, which is described in [“Image Engine
Programs”](#image-engine-programs). An operation that needs the stored color must first read it.
Blending, logical operations and masks therefore take more memory cycles than opaque drawing.†

A window can have several color buffers enabled for drawing. The program then contains the whole
operation once for each buffer. Each time it combines the fragment with the same stored color, which
is that of the front buffer in OpenGL. Only a color mask keeps the stored bits of each buffer. With
no buffer enabled, the program contains no write operation, and only the depth and stencil are
updated.

## Multisampled Pixels

<!-- ix multisampling: frame buffer; sample: tag; tag; resolve -->
In a multisampled window, a pixel contains the colors and depths of 4, 8 or 16 samples, in addition
to the color buffers. The color buffer always contains the average of the samples. It is updated by
every fragment, so that the image is complete at any time, and no separate step is needed at the end
of the frame.

An Image Engine handles a fragment in these steps:

1. It computes the depth at each sample, from the depth of the fragment and from the slopes that
   were broadcast at the beginning of the primitive.
2. It makes the stencil and the depth test for each sample in the mask, separately. The samples that
   pass receive the color and the new depth.
3. It computes the average of the colors of all samples and writes it to the color buffer.

![Figure 10-9](figures/image-samples.svg)

<a id="fig-image-samples"></a>**Figure 10-9** Complete and Partial Fragments

Most fragments cover their pixel completely. For these there is a shorter way, shown in the upper
part of [Figure 10-9](#fig-image-samples). If the mask contains all samples and all tests succeed,
the color is the average. The Image Engine writes it to the color buffer, sets a *tag* in the pixel,
and does not touch the colors of the samples. Only when a partial fragment arrives at a tagged pixel
is the color copied to the samples first. A multisampled scene therefore needs much less bandwidth
than its number of samples suggests. A clear of the color writes the color buffer and the tag, not
the colors of the samples.

<!-- ix clear: samples; glTagSampleBufferSGIX() -->
Each sample also has a tag of its own. **glTagSampleBufferSGIX()** sets the tags of all samples
without a change to colors or depths. A depth test at a tagged sample always succeeds, and the
sample loses its tag when a color is written to it. The average is computed only for pixels without
tagged samples. A program that covers every pixel in each frame, such as a visual simulation with a
sky, can use this function in place of a clear of the depth buffer.

Colors of the samples have the same precision as the color buffers. In the layouts with 8 bits for a
component, the depths have 24 bits and the stencils one bit. The stencils of eight samples take the
half of a word that the blue of a color buffer leaves free.

## The Accumulation Buffer

<!-- ix accumulation buffer; acbuf(); glAccum() -->
The accumulation buffer adds up several images, for example to simulate motion blur or depth of
field. It is part of the pixel, and its operations are carried out by the Image Engines. The GEs
only send a polygon that covers the window, with a program for the operation and the weight in
register 0x8008.

The program selects the size of the buffer with **acsize()**, or by its choice of an OpenGL visual.
A 12-bit buffer takes three words in the format of a color. The IRIS GL stores a full color as 255
there, which leaves room for the sum of 16 images.† A 24-bit buffer takes six words, three with the
upper and three with the lower 12 bits of the components. Its values are signed. [Table
10-7](#tab-image-accum) lists the operations.

<!-- table w=102,72,* -->
<a id="tab-image-accum"></a>**Table 10-7** Operations of the Accumulation Buffer

| **acbuf()** | **glAccum()** | Function |
|---|---|---|
| `AC_CLEAR` | – | Sets the buffer to a value. OpenGL uses **glClear()** |
| `AC_ACCUMULATE` | `GL_ACCUM` | Adds the color buffer, multiplied by a value |
| `AC_CLEAR_ACCUMULATE` | `GL_LOAD` | Stores the color buffer, multiplied by a value |
| `AC_RETURN` | `GL_RETURN` | Stores the product of the buffer and a value in the color buffer |
| `AC_MULT` | `GL_MULT` | Multiplies the buffer by a value |
| `AC_ADD` | `GL_ADD` | Adds a value to the buffer |

A clear is a fill, unless the window is covered by many others. The operations that take a color
read the buffer that is selected for reading. `AC_RETURN` writes all color buffers that are enabled
for drawing, without regard to the color mask. All operations are limited to the scissor and to the
visible part of the window.

## Fills

<!-- ix fill; clear: fill; block clear -->
A fill writes the same value into all pixels of a rectangle, without any test. Clears of the color,
depth, stencil and accumulation buffers are fills, and so are the rectangles of the X server and the
changes of the window planes.

The microcode sends the program, the corners of the rectangle and an operation code (see
[“Rectangles and Clears”](08-tbus.md#rectangles-and-clears)). The registers 0x8008 through 0x800F
contain the value. Their contents are defined by the program, which copies them to the words of the
pixel. A fill can thus clear the color and the depth at the same time.

There are two ways to clear a window:

* If the window is a rectangle, or consists of up to 12 visible rectangles, the microcode sends a
  fill for each. A wide rectangle is divided into a middle part that begins and ends at tile
  boundaries, which uses the block operation, and the edges, which use the normal operation.
* If the window has more than 12 visible rectangles, the microcode draws polygons over the whole
  window, one for the color and one for the depth. The clip ID test limits them to the visible
  pixels.

A clear with a color mask is a fill with a longer program, which reads each word, replaces the
enabled bits, and writes it back. While a pattern is active, **clear()** of the IRIS GL draws a
polygon instead. All other clears ignore the pattern.

## Image Engine Programs

<!-- ix Image Engine: programs; IMP microcode; GEF_IMP_UCODE -->
All operations that write pixels are controlled by short programs, which the Geometry Engines send
as passthrough words to the registers 0x8040 through 0x807F. The programs are not part of the
microcode files. The graphics microcode computes them whenever the state changes.

A program consists of entries of 16 bits, two in each register. The entry in the upper half comes
first. The entries are sent in inverted form, and the macro `GEF_IMP_UCODE` in the microcode's
header files takes care of the inversion. [Figure 10-10](#fig-image-entry) shows the format of an
entry, before the inversion. Bit 15 (*L*) marks the last entry of a program.

![Figure 10-10](figures/image-entry.svg)

<a id="fig-image-entry"></a>**Figure 10-10** Format of an Entry of a Fill Program

* The *operation* determines how the word is written. Operation 3 writes a word completely.
  Operations 4 and 6 write the upper half of the source to the lower and to the upper half of the
  word. Operations 5 and 7 write the lower half of the source there, under the mask in its upper
  half. Each of these two needs an earlier operation 2 with the same word and source, and one entry
  between them. Operation 0 fills this place if nothing else is to be written.†
* The *address* is the number of the word: the number of the tile, multiplied by the words per
  pixel, plus the word in the pixel. The tile number is 0 except in block operations.
* The *source* selects one of the registers 0x8008 through 0x800F. The upper and the lower half of
  the source are bits 31:24 and 19:12 of an even register. With an odd register, the lower half is
  bits 27:20, and the upper half is bits 7:0 of the register before it.

The following passthrough words clear color buffer 0 of an area to dark gray, with small pixels. The
value of all three components is 0x19A, or 0.1.

```
0x8000   0x00EC407C   mode: fill
0x8008   0xFF0F109A   alpha, blue
0x8009   0x01900000   green (11:4)
0x800A   0xA109A000   green (3:0), red
0x8040   0xCFDFCFD6   word 4 from 0x8008, word 5 from 0x8009
0x8041   0x4FCDFFFF   word 6 from 0x800A, last entry
0x4190   x0           corners of the rectangle
0x4191   y0
0x4192   x1
0x4193   y1
0x4194   0            start
```

A fill starts at the first entry, in register 0x8040. In a block operation, the program contains the
entries for up to 16 neighboring tiles. The Image Engines then clear all of these tiles in one pass
over their rows.†

<!-- ix blending: program -->
Programs for drawing begin at register 0x8044. In a multisampled window, the program at 0x8040
writes the samples, and a second one at 0x8050 writes their average to the color buffers. The
entries have another format, in which pairs of entries select the operands and the factors, and the
last pair selects the function: one of the 16 logical operations, addition, subtraction, minimum or
maximum. If a color mask is active, a final pair merges the result with the stored color. A program
for opaque drawing has one pair for each enabled color buffer.

## Reading Pixels

<!-- ix readback: Image Engines; lrectread(); glReadPixels(); Readback Bus -->
To read a rectangle, the microcode writes its corners to the registers 0x4190 through 0x4193, and a
code with bit 3 set to 0x4194. The Image Engines then send the pixels over the *Readback Bus* to the
geometry board, where they arrive at the Command Processor. Register 0x4196 contains 1 while reads
for the Command Processor are active.

* Pixels are read in whole groups of ten columns. The microcode tells the Command Processor where
  the first pixel lies in its group, and how many pixels are in a row (see [“Pixel
  Data”](05-cp.md#pixel-data)). The Command Processor drops the rest.
* Rows are read from bottom to top. If bit 0 of the operation is set, they are read from top to
  bottom. If bit 1 is set, the pixels of a row are read from right to left. Copies between areas
  that overlap need these directions.
* Register 0x8005 and the program at register 0x8040, or at 0x807C in multisampled windows, select
  what is read: a color buffer, the depth, the stencil, or two words of the pixel without
  interpretation. The program contains the number of the bank, counted in units of a color buffer
  from the first color word in register 0x8005. The X server uses the last method to read the window
  planes.

A color arrives as four components with 12 bits each. The Command Processor deals the pixels to the
Geometry Engines in small packets. What happens then depends on the command:

* For **lrectread()** and **glReadPixels()**, the Geometry Engines apply the pixel transfer
  functions, and send the result to the host interface, which packs it and writes it to memory by
  DMA. [“Diverted Output”](07-gef.md#diverted-output) describes this path.
* For a copy, the Geometry Engines send the pixels to their destination as the spans of an image.
* For a copy to texture memory, the Geometry Engines convert the pixels to the internal format and
  send them as a texture load.

Since the pixels travel through the whole pipe, a read waits until everything before it has been
drawn, and it returns exactly the state of the frame buffer at its place in the command stream.

## Copies

<!-- ix copy: frame buffer; rectcopy(); glCopyPixels() -->
A copy within the frame buffer is a read followed by an image. The X server uses copies to move
windows and to scroll text, and programs start them with **rectcopy()** or **glCopyPixels()**.
Because the pixels pass through the Geometry Engines, they can be zoomed, scaled, or looked up in a
table on their way. They go through the same fragment operations as other images.

The Geometry Engines receive the rows in turn. If source and destination overlap, the direction of
the read is chosen so that no pixel is overwritten before it has been read. Moving a window down by
a few lines, for example, is done from the bottom up.

In one case the pixels do not leave the Image Engines: **glCopyPixels()** from one color buffer to
another at the same place, without a zoom or scaled colors. In IRIX 6.2 and later, the microcode
then sends a program that reads one buffer and writes the other, and a rectangle over the area.
