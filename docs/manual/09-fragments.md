# Chapter 9. The Fragment Generators

<!-- ix Fragment Generator -->
This chapter describes the Fragment Generators. They convert the primitives of the Triangle Bus into
fragments, apply texture and fog to them, and pass them to the Image Engines. The chapter covers
these topics:

* [“What a Fragment Generator Does”](#what-a-fragment-generator-does)
* [“Coverage”](#coverage)
* [“Antialiasing”](#antialiasing)
* [“Parameters”](#parameters)
* [“Texture Memory”](#texture-memory)
* [“Texture Formats”](#texture-formats)
* [“Addressing and Level of Detail”](#addressing-and-level-of-detail)
* [“Filtering”](#filtering)
* [“Shadow Maps”](#shadow-maps)
* [“Texture Lookup Tables”](#texture-lookup-tables)
* [“The Texture Environment”](#the-texture-environment)
* [“Fog”](#fog)
* [“The Alpha Test”](#the-alpha-test)
* [“Performance”](#performance)

The register addresses in this chapter are those of passthrough registers, unless the text says
otherwise. [Appendix D, “Triangle Bus Registers”](d-tbusregisters.md) lists them all.

## What a Fragment Generator Does

<!-- ix fragment -->
A *fragment* is the contribution of one primitive to one pixel. It consists of a color with alpha, a
depth, and a mask that tells which samples of the pixel are covered. A pixel, in contrast, is a
place in the frame buffer. Fragments of many primitives can arrive at the same pixel, one after the
other.

Each raster memory board has five Fragment Generators. All of them receive every primitive, but each
produces fragments only for the columns that belong to it (see [“Raster
Coordinates”](08-tbus.md#raster-coordinates)). A Fragment Generator serves the 16 Image Engines that
hold the pixels of these columns.

<!-- ix PG chip; TA chip; TD chip; IB chip; checksum: raster memory board -->
A Fragment Generator is a pipeline of four chips and eight DRAMs, shown in [Figure
9-1](#fig-frag-fg). [Table 9-1](#tab-frag-chips) lists the functions of the chips. The two-letter
names appear in the messages of the diagnostics and in the names of the checksums: `pgcrc`, `tacrc`,
`tdcrc` and `ibcrc`.

![Figure 9-1](figures/frag-fg.svg)

<a id="fig-frag-fg"></a>**Figure 9-1** Data Path of a Fragment Generator

<!-- table w=30,81,* -->
<a id="tab-frag-chips"></a>**Table 9-1** Chips of a Fragment Generator†

| Chip | Name | Functions |
|---|---|---|
| PG | Pixel generator‡ | Receives the Triangle Bus. Evaluates the edge functions, determines the coverage, and interpolates colors, depth and texture coordinates |
| TA | Texture address‡ | Divides the texture coordinates by *w*, computes the level of detail, and addresses the texture memory |
| TD | Texture data‡ | Combines the texels into one color. Contains the texture lookup table and the tables of the magnification filters |
| IB | Image bus‡ | Applies texture and fog to the color, makes the alpha test, and distributes the fragments to the Image Engines. Contains the coverage tables, the pattern and the fog table |

<!-- ix PGOUT signals; PGTA signals; TATD signals; TDIB signals; ROUT signals; IDENT signals;
     Readback Bus: source; Fragment Generator: number -->
[Table 9-2](#tab-frag-signals) lists the signals between the chips. The names appear in the lists of
nets and in the error messages of the scan tests. `IDENT` tells a Fragment Generator which columns
are its own. The lower three lines give its place on the board, A through E. The upper three are the
same for the whole board. They are 110 for the only board of a pipe, 10*b* for board *b* of two, and
0*bb* for board *bb* of four.

<!-- table w=93,60,39,* wide -->
<a id="tab-frag-signals"></a>**Table 9-2** Signals of a Fragment Generator

| Signals | Path | Lines | Purpose |
|---|---|---|---|
| `TBDATA`, `TBADR` | To PG | 48 + 7 | Triangle Bus: data and register address |
| `TBUSREQ`, `TBUSRDY` | To and from PG | 1 + 1 | Triangle Bus: a word is present, and the chip can take it |
| `PGOUT` | PG to IB | 54 | Color, alpha, depth and sample mask of the fragments, and passthrough words. Lines 53:20 also go to TD |
| `PGTA`, `PGTAREQ` | PG to TA | 31 + 3 | Texture coordinates and passthrough words |
| `TAPGRDY` | To PG | 1 | Both TA and IB can take the next fragment |
| `A0`–`A3`, `B0`–`B3` | TA to memory | 8 × 11 | Addresses of eight groups of texture memory, each with its own strobes |
| | Memory to TD | 8 × 16 | Eight texels at a time |
| `TATD` | TA to TD | 16 | Weights for the filter, and passthrough words† |
| `TDIB`, `TDIBDV` | TD to IB | 16 + 1 | Filtered texels, and a line that marks valid data |
| `TAIBREQ`, `TAIBKILL` | TA to IB | 1 + 1 | Announces a texel, or discards a fragment that lies outside of the part of the texture to be drawn† |
| `IBTARDY` | IB to TA | 1 | IB can take more |
| `IMP0DAT`–`IMPFDAT` | IB to Image Engines | 16 × 5 | Fragments, 4 bits at a time, and one control line for each Image Engine† |
| `IMP0RDY`–`IMPFRDY` | Image Engines to IB | 16 × 1 | The Image Engine can take more |
| `ROUT`, `RBUSREQ`, `RBUSRDY` | IB to geometry board | 12 + 1 + 1 | Readback Bus: one component of a pixel, with request and ready lines |
| `IDENT` | To PG and IB | 6 | Number of the board and of the Fragment Generator |

There is a FIFO at the input of the Fragment Generator, and the address and data ports of each
texture DRAM have FIFOs of their own. They smooth the flow of the pipeline when an access to texture
memory crosses a page of the DRAM.

Passthrough words travel through the same pipeline as the fragments. Each chip takes the words with
its own addresses, and a new value applies to all primitives that follow.

## Coverage

<!-- ix coverage; COVGCTL; PG_COVGCTL -->
For each pixel of its columns, the PG chip determines whether the primitive covers the pixel. The
Triangle Bus register `PG_COVGCTL` selects the method, separately for polygons, lines and points.
[Figure 9-2](#fig-frag-covgctl) shows the register, and [Table 9-3](#tab-frag-coverage) lists the
values of its fields.

![Figure 9-2](figures/frag-covgctl.svg)

<a id="fig-frag-covgctl"></a>**Figure 9-2** Format of the Coverage Control Register

<!-- table w=36,* -->
<a id="tab-frag-coverage"></a>**Table 9-3** Coverage Modes

| Value | Mode |
|---|---|
| 0 | No antialiasing. A pixel is covered if its center is inside the primitive |
| 1 | Alpha antialiasing. The covered fraction of the pixel multiplies the alpha of the fragment |
| 2 | Multisampling with point-sampled masks |
| 3 | Multisampling with area-sampled masks |

The microcode sets this register when a program calls **pntsmooth()**, **linesmooth()**,
**polysmooth()** or **multisample()**, or enables the corresponding modes of OpenGL.

A covered pixel can still be rejected before it becomes a fragment. The scissor, the line stipple
and the pattern are tested here as well. They are described in [Chapter 8, “The Triangle
Bus”](08-tbus.md).

## Antialiasing

<!-- ix antialiasing -->
The hardware supports two different methods:

* *Alpha antialiasing* reduces the alpha of a fragment according to the covered area. The Image
  Engines then blend the fragment into the color buffer. The method needs no additional frame buffer
  memory. It gives the best lines and points, but polygons must be drawn in sorted order.
* *Multisampling* keeps 4, 8 or 16 samples for each pixel, each with a color and a depth. Points,
  lines and polygons can be drawn in any order. The method requires medium or large pixels (see
  [“Pixel Sizes”](10-image.md#pixel-sizes)).

### Smooth Lines and Points

<!-- ix antialiasing: lines; coverage: table; linesmooth(); line: smooth -->
The coverage of a smooth line depends on the distance of the pixel from the center of the line. The
IB chip looks it up in a table of 64 entries with 8 bits each. The band between the edges E1 and E2
is wider than the line, by one or two pixels, and half the sum of the two edge functions is the
distance from the center, scaled so that it is 1 at the border of the band. The upper six bits of
this distance select the entry.

The Geometry Engines compute the table, and send it again whenever the width or the mode changes.
The microcode has two filters, which are compared in [Figure 9-3](#fig-frag-filter):

* The *box filter* is the result of moving a square of one pixel over the line. The band is one
  pixel wider than the line. It is used for `SML_ON` in the IRIS GL, and for `GL_LINE_SMOOTH` in
  OpenGL.
* The *smoother filter* extends over two pixels and has no corners. The band is two pixels wider
  than the line. It is used for `SML_SMOOTHER`, and if the OpenGL hint for line smoothing is
  `GL_NICEST`.

![Figure 9-3](figures/frag-filter.svg)

<a id="fig-frag-filter"></a>**Figure 9-3** Coverage of Smooth Lines

For lines narrower than one pixel, all entries are multiplied by the width. The line becomes fainter
instead of thinner.

Seven bits of the entry are used: it is rounded to a number from 0 to 128, and the alpha of the
fragment is multiplied by this number and divided by 128. The entry 255 therefore leaves the alpha
as it is. In color index mode, the coverage replaces the lowest four bits of the index instead. The
program loads 16 entries of the color map with steps from the background to the color of the line.

<!-- ix coverage: ends of lines; line: ends of smooth lines -->
The ends of a smooth line are also antialiased. The band extends half a pixel beyond each end point
of the line. Within one pixel of the end of the band, the coverage is multiplied by the distance
from this end, which is measured in steps of 1/32 of a pixel. If an end point is at the center of a
pixel, this pixel has half the coverage of the line.

<!-- ix antialiasing: points; pntsmooth(); point: smooth -->
Smooth points work in the same way, with a table of 16 × 16 entries for the horizontal and the
vertical distance from the center. The box filter gives a square with soft edges. The smoother
filter gives a round point. Both tables use the registers 0x4100 through 0x413F. Because points are
symmetrical, one quarter of their table is never needed, and the table for lines occupies this
quarter.

### Smooth Polygons

<!-- ix antialiasing: polygons; polysmooth() -->
For smooth polygons, the PG chip evaluates the edge functions at 64 places in each pixel, on a grid
of 8 × 8. The number of places inside the polygon, divided by 64, multiplies the alpha. Fragments
are also produced for pixels whose center is outside, if the polygon covers any of the 64 places.
Pixels next to the polygon can produce fragments with a coverage of 0. The mode `PYSM_SHRINK` of the
IRIS GL has the same effect as `PYSM_ON`.

Where two smooth polygons meet, the fragments of both are blended with the background. The program
must therefore draw the polygons from front to back, with the blending function that adds up
coverage, to avoid a visible seam.

### Multisampling

<!-- ix multisampling; sample; antialiasing: multisampling -->
With multisampling, each pixel has 4, 8 or 16 samples. The PG chip evaluates the edge functions at
the place of each sample and produces a mask with one bit for each. [Figure 9-4](#fig-frag-mask)
shows an example. Color, texture and fog are computed only once for the whole fragment, so that the
work for a pixel does not increase with the number of samples, as it would if the scene were drawn
several times.

![Figure 9-4](figures/frag-mask.svg)

<a id="fig-frag-mask"></a>**Figure 9-4** Samples Covered at the Edge of a Triangle

<!-- ix sample: pattern; mspattern(); PG_MASKSEL1; MASKSEL -->
The samples can be at any of the 64 places of the 8 × 8 grid. The place is the same in every pixel.
The Triangle Bus registers `PG_MASKSEL1` through `PG_MASKSEL4` hold the places of four samples each,
with six bits for a sample. The six bits contain the horizontal and the vertical distance from the
center of the pixel, in units of 1/8 pixel, as two signed numbers.† [Figure 9-5](#fig-frag-patterns)
shows the patterns that the graphics libraries use.

![Figure 9-5](figures/frag-patterns.svg)

<a id="fig-frag-patterns"></a>**Figure 9-5** Default Sample Patterns†

In these patterns, each row and each column of the grid contains the same number of samples, or at
most one. Edges that are nearly horizontal or vertical, where aliasing is most visible, then pass
the samples one at a time. **mspattern()** and **glSamplePatternSGIS()** select other patterns,
which are meant for programs that draw a scene in two or four passes and add up the results in the
accumulation buffer. The passes together sample the pixel at two or four times as many places.

A multisampled line is a rectangle of exactly the width and the length of the line. A point is a
square, unless the program selects round points, in OpenGL with the hint `GL_NICEST` for
`GL_POINT_SMOOTH_HINT`. A round point is at most five pixels wide. The Geometry Engines draw it in
squares of 2 × 2 pixels, with the sample masks set to the shape of the point. The modes for smooth
lines, points and polygons have no effect under multisampling.

<!-- ix mssample(); sample: point-sampled mask; sample: area-sampled mask -->
There are three ways to determine the mask, selected by **mssample()** in the IRIS GL. OpenGL always
uses the first:

* A *point-sampled* mask (`MSS_POINT`) contains exactly the samples that are inside the primitive.
  The image is geometrically correct. A thin triangle can, however, pass between the samples and
  lose part of its weight.
* An *area-sampled* mask (`MSS_AREA`) contains the number of samples that corresponds to the covered
  area, within half a sample. Edges look smoother. Since the mask can contain samples outside the
  primitive, small spikes can appear at the corners of silhouettes and where the edges of a polygon
  mesh do not meet at vertices. The Geometry Engines send a threshold for each sample of each edge,
  in the Triangle Bus registers 0x54 through 0x59.
* A *center-sampled* mask (`MSS_CENTER_POINT`) is either full or empty, because all samples are at
  the center of the pixel.

### Sample Masks

<!-- ix alpha to mask; sample: mask; msalpha(); msmask() -->
Two more masks can remove samples from the coverage mask:

* The *alpha mask* converts the alpha of the fragment to a number of samples. A table with 16
  entries, in the registers 0x4160 through 0x4167, contains a mask for each value of the upper four
  bits of alpha.† Entry *e* contains *e*/16 of the samples, and entry 15 contains all. Trees and
  fences that are drawn as textured polygons with an alpha matte are antialiased in this way without
  sorting. The function is turned on by **msalpha()**, or by `GL_SAMPLE_ALPHA_TO_MASK_SGIS`.
* The *sample mask* is set by the program. The registers 0x4180 and 0x4181 contain four masks, for
  the four pixels of a square of 2 × 2. The microcode distributes the value that is passed to
  **msmask()** or **glSampleMaskSGIS()** over the four, so that it has four times as many steps as
  there are samples. A program can fade from one object to another with complementary masks.

When the alpha has been converted to a mask, it can be replaced by 1 before the fragment is blended
or written. Bit 1 of register 0x418F selects this.†

## Parameters

<!-- ix interpolation; color: interpolation -->
The PG chip computes color, alpha, depth and texture coordinates for each pixel, from the values and
slopes described in [“Parameters”](08-tbus.md#parameters). For primitives without antialiasing, all
of them are taken at the center of the pixel. When a pixel has several samples, the place matters:

* The *depth* is always taken at the sample nearest to the center, whether it is covered or not. The
  Image Engines know the slopes of the depth, and compute the depth of the other samples from it.
* The *texture coordinates* are taken at the same place, so that the texture continues without a
  break from one triangle to the next.
* The *color* and alpha are taken there only if the sample is covered. If it is not, they are taken
  at a covered sample near the middle of the covered part. A color outside the triangle could lie
  outside the range that can be represented, and wrap around.

Colors have 12 bits for each component. In color index mode, the red component carries the index,
and texture and fog do not apply.†

## Texture Memory

<!-- ix texture memory -->
Texture memory consists of eight DRAMs with a data path of 16 bits each, which the Fragment
Generator reads in parallel. A fragment that is filtered from two levels of detail needs eight
texels, and gets them in one access. The whole bandwidth of the memory is required for this. Every
Fragment Generator therefore has its own complete copy of all textures, and texture performance
grows with the number of raster memory boards. The capacity does not. A system with four boards can
hold the same textures as a system with one.

<!-- ix RM4: texture memory; RM5: texture memory -->
The RM4 raster memory board has 4 MB of texture memory for each Fragment Generator, and the RM5 has
16 MB. All boards of a pipe must have the same type. The graphics initialization reads the type over
the scan chain, and passes it to the kernel and the graphics libraries (see [Chapter 13, “Microcode
Images and Initialization”](13-microcode.md)).

### Banks and Levels

<!-- ix texture memory: banks; mipmap: storage -->
Texture memory is divided into two *banks* of four DRAMs. The levels of a mipmap alternate between
them: if level 0 is in bank 0, levels 2, 4 and so on are also in bank 0, and levels 1, 3 and 5 are
in bank 1, as shown in [Figure 9-6](#fig-frag-levels). Two neighboring levels can then be read at
the same time. A level is stored in consecutive locations. Levels of one bank usually follow each
other directly, but the start of each level is given to the hardware by a separate register (0x3010
for level 0, 0x1011 through 0x101D for the others).

![Figure 9-6](figures/frag-levels.svg)

<a id="fig-frag-levels"></a>**Figure 9-6** Levels of a Mipmap in the Two Banks

Because all of level 0 must fit into one bank, the largest texture is half as large as the memory.
[Table 9-4](#tab-frag-capacity) lists the largest textures for each size of texel. The width and the
height must be powers of two. They can differ, and either can be up to 4096.

<!-- table w=100,58,58,58,* -->
<a id="tab-frag-capacity"></a>**Table 9-4** Largest Textures†

| Bits in Memory | RM4 | RM4, Mipmap | RM5 | RM5, Mipmap |
|---|---|---|---|---|
| 16 | 1024 × 1024 | 1024 × 512 | 2048 × 2048 | 2048 × 1024 |
| 32 | 1024 × 512 | 512 × 512 | 2048 × 1024 | 1024 × 1024 |
| 64 | 512 × 512 | 512 × 256 | 1024 × 1024 | 1024 × 512 |

A mipmap needs a third more memory than its level 0 alone: four fifths of the total are in the bank
of level 0, and one fifth is in the other. Level 0 is normally in bank 0. When this bank is full,
the kernel stores a texture with the banks exchanged (see [“Textures”](16-driver.md#textures)). A
level with a width or a height of one texel is stored with two.

### Order of the Texels

<!-- ix texel: order in memory -->
Texels are not stored row by row. A level is divided into vertical *strips* of 64 columns, or 32
columns if the texels have more than 16 bits. The rows of a strip are stored in pairs. [Figure
9-7](#fig-frag-texels) shows the order for texels of 16 bits. Each word of 32 bits contains two
neighboring texels of the same row, and the next word contains the two texels above them.

![Figure 9-7](figures/frag-texels.svg)

<a id="fig-frag-texels"></a>**Figure 9-7** Order of 16-Bit Texels in a Bank

In this order, the four texels of any square of 2 × 2 are in four different DRAMs, even if the
square does not begin at an even row or column. One access per bank is sufficient for bilinear
filtering.† Images are brought into this order before they are written, by the host software or by
the Geometry Engines, and a texture load writes consecutive locations at the full speed of the bus:
160 MB, or 80 million texels of 16 bits, per second.

## Texture Formats

<!-- ix texture: internal formats; texel: formats; TX_INTERNAL_FORMAT -->
The internal format of a texture determines its precision, its speed and the memory it takes. [Table
9-5](#tab-frag-formats) lists the formats. Programs that use the IRIS GL select one with
`TX_INTERNAL_FORMAT`. OpenGL programs select one with the internal format of **glTexImage2D()**.
Formats that contain only alpha, and textures with borders, are not supported.

<!-- table w=66,30,132,* wide -->
<a id="tab-frag-formats"></a>**Table 9-5** Internal Texture Formats

| IRIS GL Name | Bits | Components (Bit Fields) | OpenGL Internal Formats |
|---|---|---|---|
| `TX_I_12A_4` | 16 | I (11:0), A (15:12) | `GL_LUMINANCE4` through `GL_LUMINANCE16`, `GL_LUMINANCE12_ALPHA4` |
| `TX_IA_8` | 16 | I (7:0), A (15:8) | `GL_LUMINANCE8_ALPHA8`, `GL_LUMINANCE4_ALPHA4`, `GL_INTENSITY8` and the other intensity formats |
| `TX_RGB_5` | 16 | R (4:0), G (10:5), B (15:11) | `GL_RGB2`, `GL_RGB4`, `GL_RGB5` |
| `TX_RGBA_4` | 16 | R (3:0), G (7:4), B (11:8), A (15:12) | `GL_RGBA2`, `GL_RGBA4`, `GL_RGB5_A1` |
| `TX_I_16` | 16 | Depth of a shadow map | None |
| `TX_IA_12` | 32 | I and A, 12 bits each | `GL_LUMINANCE12_ALPHA12`, `GL_LUMINANCE16_ALPHA16` |
| `TX_RGBA_8` | 32 | R, G, B and A, 8 bits each | `GL_RGB8`, `GL_RGBA8`, `GL_RGB10_A2` |
| `TX_RGB_12` | 64 | R, G and B, 12 bits each | `GL_RGB10`, `GL_RGB12`, `GL_RGB16` |
| `TX_RGBA_12` | 64 | R, G, B and A, 12 bits each | `GL_RGBA12`, `GL_RGBA16` |

<!-- ix texel: slices -->
Texels with more than 16 bits are stored in *slices* of 16 bits. `TX_RGBA_8` has two slices, one
with alpha and blue and one with green and red. The formats with 12 bits for each of three or four
components have one slice for each component, and occupy the space of four. The hardware reads one
slice of all eight texels at a time. The fill rate for textured polygons therefore decreases in
proportion to the number of slices.

All components are expanded to 12 bits before they are filtered. The most significant bits are
repeated at the lower end, so that the largest value of each format becomes 4095.†

<!-- ix texture: component select; TV_COMPONENT_SELECT -->
**Component Select.** Four textures with one component of 4 bits, or two with 8 bits, can be stored
in the place of one texture. The property `TV_COMPONENT_SELECT` of **tevdef()** selects the field
that is used as intensity, or the pair of fields that is used as intensity and alpha. The program
can then change from one texture to another by a change of the texture environment.

## Addressing and Level of Detail

### Perspective

<!-- ix texture: perspective; texture coordinates; w coordinate: texture -->
The plane equations of *s/w*, *t/w*, *r/w* and 1/*w* are linear on the screen, but *s*, *t* and *r*
are not. The TA chip divides for each pixel, so that textures are correct at any perspective. The
Geometry Engines have already multiplied the coordinates by the size of the texture. The results of
the division are positions in texels, with fractions.

If a coordinate is repeated, the Geometry Engines subtract a whole number of repetitions from the
coordinates of each primitive, so that they stay small. If a single triangle contains so many
repetitions that its coordinates do not fit into the format of the bus, the microcode divides them
by a power of two and writes the exponent to register 0x1004. The TA chip multiplies the results
accordingly.

### Wrapping and Clamping

<!-- ix texture: clamping; texture: wrapping; TX_WRAP -->
A coordinate outside the texture is repeated or clamped, separately for *s*, *t* and *r*:

* If the register for the coordinate contains 0, the position is taken modulo the size of the
  texture.
* If the register contains 0x80000 minus the size, the position is clamped to the first or last
  texel.

The registers are 0x1008 for *s*, 0x1009 for *t*, and 0x100A for *r*.

The IRIS GL can also suppress the pixels that lie outside of the texture (`TX_SELECT`), or outside
of one part of it (`TX_TILE`). The registers 0x1006 for *s* and 0x1007 for *t* then contain a value
in bits 31:16 and a mask in bits 15:0. A fragment is drawn only if the position, in units of four
texels and with the mask applied, is equal to the value.†

### Level of Detail

<!-- ix level of detail; mipmap: level of detail -->
The level of detail is computed for every pixel. It is the logarithm to the base 2 of the number of
texels per pixel. The TA chip computes this number from the change of *s* and *t* in the *x* and *y*
directions, and takes the largest of the four ratios. A texture that is seen at a grazing angle is
therefore blurred rather than aliased.

If the ratio is less than one, the texture is magnified. Otherwise it is minified. The integer part
of the level of detail selects a level of the mipmap, and the fraction gives the weight of the next
one. Register 0x1005 contains the logarithms of the width and height, and the number of the last
level.

## Filtering

<!-- ix texture: filters; TX_MINFILTER; TX_MAGFILTER; mipmap: filters -->
Register 0x300B selects the filters for minification and magnification. [Table
9-6](#tab-frag-filters) lists them.

<!-- table w=130,38,* wide -->
<a id="tab-frag-filters"></a>**Table 9-6** Texture Filters

| Filter | Texels | Description |
|---|---|---|
| **Minification** | | |
| `TX_POINT`, `GL_NEAREST` | 1 | The nearest texel of level 0, or of the nearest level |
| `TX_BILINEAR`, `GL_LINEAR` | 4 | Linear interpolation between four texels of level 0, or of the nearest level |
| `TX_MIPMAP_TRILINEAR`, `GL_LINEAR_MIPMAP_LINEAR` | 8 | Linear interpolation between two levels, each filtered from four texels. The other mipmap filters of the IRIS GL and `GL_NEAREST_MIPMAP_LINEAR` have the same effect |
| `TX_MIPMAP_QUADLINEAR` | 16 | The same for three-dimensional textures, with eight texels of each level |
| **Magnification** | | |
| `TX_POINT`, `GL_NEAREST` | 1 | The nearest texel of level 0 |
| `TX_BILINEAR`, `GL_LINEAR` | 4 | Linear interpolation between four texels |
| `TX_SHARPEN`, `GL_LINEAR_SHARPEN_SGIS` | 8 | Extrapolation from levels 1 and 0 |
| `TX_ADD_DETAIL`, `TX_MODULATE_DETAIL`, `GL_LINEAR_DETAIL_SGIS` | 8 | Combination of level 0 with a detail texture |
| `TX_BICUBIC` | 16 | Cubic interpolation, for textures without mipmaps |

The positions have 8 bits of fraction, and the arithmetic is carried out with 12 bits for each
component.† Separate magnification filters can be selected for color and for alpha. An outline that
is stored in the alpha can be sharpened, for example, while the colors are interpolated.

### Sharpen and Detail

<!-- ix sharpen texture; detail texture; TX_CONTROL_POINT -->
When a viewer comes close to a surface, linear interpolation makes the texture look blurred. Two
filters improve it without a larger texture:

* *Sharpen* extends the difference between level 1 and level 0 beyond level 0. The edges in the
  image become crisper as the viewer approaches.
* *Detail* adds a second texture of 256 × 256 texels, which shows the fine structure of the surface.
  One of its texels is as large as a texel of level 0, or 2 to 16 times smaller, depending on the
  level that the program assigns to it. Its colors are added to those of level 0, or multiply them.
  The detail texture is stored in the bank that does not contain level 0.

The weight of the second term depends on the magnification. The TD chip contains one table for each
filter, with 64 entries. The libraries fill eight entries for each of the four octaves from 1 to 16
times, and eight more for greater magnification. The other 24 are not needed.† The curves that are
set with `TX_CONTROL_POINT`, **glSharpenTexFuncSGIS()** or **glDetailTexFuncSGIS()** are converted
to these tables by the graphics library.

### Bicubic Filter

<!-- ix bicubic filter; TX_BICUBIC; TX_BICUBIC_FILTER -->
The bicubic filter uses 4 × 4 texels. It is available for two-dimensional textures without mipmaps
in the IRIS GL. The texture is stored in two halves, with its even columns in one bank and the odd
columns in the other, so that eight texels can be read at once. The registers of the sharpen and
detail tables then contain the weights: 32 sets of four numbers, for 32 positions in the first half
of the distance between two texels. For the second half, the sets are used in reverse order.† The
default is the cubic with the parameters *B* = 0 and *C* = 1 in the notation of Mitchell and
Netravali. `TX_BICUBIC_FILTER` sets other parameters. The filter always applies to both minification
and magnification, and needs a format with 12 bits for each component.

### Three-Dimensional Textures

<!-- ix 3D texture; texture: three-dimensional; volume rendering -->
A three-dimensional texture is a stack of images. The third coordinate, *r*, selects the position
between them. The linear filter combines four texels from each of two neighboring images. Programs
for volume rendering draw a series of parallel polygons through the volume, from back to front, and
blend them.

The IRIS GL supports mipmaps for three-dimensional textures, OpenGL does not. The texels of a
three-dimensional texture are stored in narrower strips, in which several images alternate: eight
for texels of 16 bits, four for larger ones, or all images if there are fewer. The texels of
neighboring images are then close to each other in memory. The largest three-dimensional texture has
256 × 256 × 64 texels of 16 bits on an RM5, or 128 × 128 × 64 on an RM4.

## Shadow Maps

<!-- ix shadow map; TX_BILINEAR_GEQUAL; texture: shadow -->
A texture can contain depths instead of colors. To draw shadows, a program first draws the scene as
seen from the light, and copies the depth buffer into a texture of the format `TX_I_16`. It then
draws the scene as seen by the viewer. For each fragment, the texture coordinates *s*, *t* and *r*
give the position and the distance as seen from the light. If the distance is greater than the depth
in the texture, something is between the surface and the light.

The TD chip compares *r* with each of the four texels around the position, and then interpolates
between the results of the comparisons, not between the depths. The borders of shadows are therefore
soft. The result is used as an intensity, usually with the environment `TV_MODULATE`, so that the
light falls only on surfaces that are not in shadow.

The filter determines the comparison. With `TX_BILINEAR_GEQUAL`, a texel passes if it is greater
than or equal to *r*. With `TX_BILINEAR_LEQUAL`, it passes if it is less than or equal to *r*.† Bit
0 of register 0x2001 selects the second form. There are also bicubic versions of both.

The copy from the depth buffer to texture memory does not go through the host. The Image Engines
read the depths, the Command Processor and the Geometry Engines bring them into the order of the
texels, and the Triangle Bus carries them to texture memory (see [“Reading
Pixels”](10-image.md#reading-pixels)).

## Texture Lookup Tables

<!-- ix texture lookup table; tlutdef(); tlutbind(); GL_TEXTURE_COLOR_TABLE_SGI -->
The TD chip contains a table with 256 entries for each of the four components, 8 bits wide. If it is
turned on, the filtered color of the texture is looked up in this table before it is applied to the
fragment. The upper 8 bits of each component select the entry.† Since the lookup takes place after
filtering, it is suited to adjust the contrast of images and to assign colors and opacities to the
densities of a volume. It does not turn color indexes into colors.

[Table 9-7](#tab-frag-lookup) lists the modes. They depend on the number of components of the table
that a program defines with **tlutdef()**. OpenGL always uses a table with four components
(`GL_TEXTURE_COLOR_TABLE_SGI`).

<!-- table w=54,60,* -->
<a id="tab-frag-lookup"></a>**Table 9-7** Modes of the Texture Lookup Table†

| Mode | Table | Function |
|---|---|---|
| 0 | None | The color of the texture is not changed |
| 1 | I, A | Intensity selects an intensity, and alpha selects an alpha. With one component, intensity selects both. Applies to textures with one or two components |
| 2 | R, G, B | Each color component selects the corresponding component. An intensity selects all three. Alpha is not changed. Applies to textures with one or three components |
| 3 | R, G, B, A | As mode 2, and alpha selects an alpha. For textures without alpha, blue selects it |

The mode is in bits 5:4 of register 0x7200, together with the format of the texture. The table is
part of the graphics context. The microcode loads it again each time that a context is activated.

## The Texture Environment

<!-- ix texture environment; tevdef(); TV_MODULATE; TV_BLEND; TV_DECAL -->
The IB chip combines the color of the texture with the color of the fragment, applies fog, and makes
the alpha test. [Figure 9-8](#fig-frag-ib) shows the order.

![Figure 9-8](figures/frag-ib.svg)

<a id="fig-frag-ib"></a>**Figure 9-8** Data Path of the IB Chip

The texture environment determines how the colors are combined. In [Table 9-8](#tab-frag-tev), *C*
and *A* are the color and alpha of the fragment, *T* and *T*<sub>A</sub> those of the texture, and
*E* is the environment color in the registers 0x4185 through 0x4187. All values are fractions
between 0 and 1. The mode is in bits 7:2 of register 0x4184.

<!-- table w=108,120,* -->
<a id="tab-frag-tev"></a>**Table 9-8** Texture Environments

| Mode | Color | Alpha |
|---|---|---|
| `TV_MODULATE`, `GL_MODULATE` | *C* × *T* | *A* × *T*<sub>A</sub> |
| `TV_BLEND`, `GL_BLEND` | *C* × (1 – *T*) + *E* × *T* | *A* × *T*<sub>A</sub> |
| `TV_DECAL`, `GL_DECAL` | *C* × (1 – *T*<sub>A</sub>) + *T* × *T*<sub>A</sub> | *A* |
| `TV_ALPHA` | *C* | *A* × *T* |

`TV_ALPHA` is defined only for shadow maps. For a texture without alpha, which has one or three
components, the library sets bit 0 of register 0x418F. The alpha of the fragment then remains
unchanged.† The intensity formats of OpenGL also have one component, but their intensity is the
alpha as well, and the bit stays 0.

The hardware has no function for `GL_REPLACE`. The OpenGL library of IRIX 6.5 accepts it and uses
the function of `GL_MODULATE`.

## Fog

<!-- ix fog; fogvertex(); glFog() -->
Fog blends the color of a fragment with a fog color, depending on its depth. The IB chip contains a
table of 512 fog factors with 8 bits each, in the registers 0x4000 through 0x407F. The upper 9 bits
of the depth select an entry, and the chip interpolates between this entry and the next. A factor of
255 means no fog, and 0 means only fog.

The fog functions of the libraries are defined by the distance from the viewer, but the depth in the
frame buffer is not proportional to this distance. When a program defines fog, the Geometry Engines
compute the distance for each of the 512 depths from the projection matrix, and from it the factor.
The three functions are these, where *d* is the distance and *p* is the density:

* Linear: (*end* – *d*) / (*end* – *start*)
* Exponential: *e*<sup>–*pd*</sup>
* Exponential squared: *e*<sup>–(*pd*)²</sup>

The exponents contain the additional factor 5.5 in the IRIS GL. If the projection changes, the table
must be computed again. The fog color is in the registers 0x4188 through 0x418A.

The pixel and vertex modes of **fogvertex()** use the same hardware and give the same image. Fog is
applied after the texture and before blending. It does not change alpha.

## The Alpha Test

<!-- ix alpha test; afunction(); glAlphaFunc() -->
The alpha test compares the alpha of the fragment with a constant, and discards the fragment if the
test fails. It is the last step before the Image Engines. Register 0x4197 contains the reference
value in bits 11:0 and the function in bits 14:12, as [Figure 9-9](#fig-frag-alpha) shows.

![Figure 9-9](figures/frag-alpha.svg)

<a id="fig-frag-alpha"></a>**Figure 9-9** Format of the Alpha Test Register

The functions 0 through 7 are never, less, equal, less or equal, greater, not equal, greater or
equal, and always. The alpha that is tested includes the alpha of the texture and the coverage.
Programs often use the test to skip the transparent parts of a texture, so that they change neither
the color nor the depth.

A fragment that passes is sent to one of the 16 Image Engines, over a path of 4 bits. The slopes of
the depth have been sent to all Image Engines when the primitive arrived.

## Performance

<!-- ix performance: fill rate; fill rate; bandwidth: raster subsystem -->
The rate at which pixels are filled depends on the number of raster memory boards. [Table
9-9](#tab-frag-rates) lists measured rates in millions of fragments per second. The rates with
texture and multisampling depend on the order of the polygons and are averages.

<!-- table w=174,42,42,* -->
<a id="tab-frag-rates"></a>**Table 9-9** Fill Rates in Millions of Fragments per Second

| Operation | 1 RM | 2 RMs | 4 RMs |
|---|---|---|---|
| Smooth-shaded, depth-buffered | 85 | 180 | 360 |
| Smooth-shaded, depth-buffered, textured (trilinear), multisampled | – | 120 | 240 |

[Table 9-10](#tab-frag-bandwidth) shows how the amount of data grows on the way from the Triangle
Bus to the frame buffer. This is the reason why the Triangle Bus, and not the path to the frame
buffer, is the place where all processors are connected with each other.

<!-- table w=225,* -->
<a id="tab-frag-bandwidth"></a>**Table 9-10** Bandwidth with Two Raster Memory Boards

| Path | MB per Second |
|---|---|
| Triangle Bus | 240 |
| Fragment Generators to Image Engines, 160 paths | 3,200 |
| Image Engines to frame buffer memory, 160 paths | 6,400 |
