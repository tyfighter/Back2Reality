# Appendix D. Triangle Bus Registers

<!-- ix Triangle Bus: register list; registers: Triangle Bus -->
This appendix lists the registers that the Geometry Engines write over the Triangle Bus. It contains
these sections:

* [“Notation”](#notation)
* [“Registers That Start a Primitive”](#registers-that-start-a-primitive)
* [“Edge Registers”](#edge-registers)
* [“Parameter Registers”](#parameter-registers)
* [“State and Data Registers”](#state-and-data-registers)
* [“Passthrough Registers”](#passthrough-registers)

[Chapter 8, “The Triangle Bus”](08-tbus.md) explains the use of the Triangle Bus registers. [Chapter
9, “The Fragment Generators”](09-fragments.md) and [Chapter 10, “The Image Engines and the Frame
Buffer”](10-image.md) explain the passthrough registers.

## Notation

<!-- ix fixed-point formats: notation -->
The addresses of Triangle Bus registers have 7 bits, those of passthrough registers have 16 bits.
All registers can only be written.

The tables give the format of a field as the name of the GEF conversion that produces it. `F15p19`,
for example, is a signed number with 15 bits before and 19 bits after the binary point.
[“Conversions”](07-gef.md#conversions) lists all conversions. If a table shows no format, the
microcode stores the bits without a conversion.

## Registers That Start a Primitive

<!-- ix PG_XY_POLY; PG_XY_LINE; PG_XY_POINT; PG_XY_IMAGE; PG_XY_X; PG_S_TEXLOAD -->
The registers 0x00 through 0x04 have the same format. Bits 47:34 contain the row (`F14p0S34`), bits
25:13 the last column (`FX9p1p3S13`), and bits 12:0 the first column (`FX9p1p3`). [Table
D-1](#tab-tbreg-start) lists them.

<!-- table w=48,99,* -->
<a id="tab-tbreg-start"></a>**Table D-1** Registers That Start a Primitive

| Address | Name | Primitive |
|---|---|---|
| 0x00 | `PG_XY_POLY` | Triangle |
| 0x01 | `PG_XY_LINE` | Line |
| 0x02 | `PG_XY_POINT` | Point. In the character mode, a whole character from the pattern registers |
| 0x03 | `PG_XY_IMAGE` | Span of an image. The pixels follow in `PG_LOADDATA` |
| 0x04 | `PG_XY_X` | Masked span with 10 pixels in each word of `PG_LOADDATA` |
| 0x05 | `PG_S_TEXLOAD` | Texture load. The value is the *s* coordinate (`F36p12`) |

## Edge Registers

<!-- ix edge function: registers; PG_E1; PG_E1SLOPE; PG_DE1DLEAP; PG_THRESH1 -->
[Table D-2](#tab-tbreg-edge) lists the registers for the edge functions of triangles, lines and
points. *E* is the value at the first pixel.

<!-- table w=48,87,48,75,* wide -->
<a id="tab-tbreg-edge"></a>**Table D-2** Edge Registers

| Address | Name | Bits | Format | Contents |
|---|---|---|---|---|
| 0x09 | `PG_THRESH1` | 24:0 | `F6p19` | Threshold of edge 1 |
| | | 47:25 | `F4p19S25` | Second threshold of edge 1 |
| 0x0A | `PG_THRESH2` | 24:0 | `F6p19` | Threshold of edge 2 |
| | | 47:25 | `F4p19S25` | Threshold of edge 3 |
| 0x0C | `PG_E1` | 33:0 | `F15p19` | *E*<sub>1</sub> |
| | | 47:34 | `F14p0S34` | Rows that a line climbs in ten columns; 0 for triangles |
| 0x0D | `PG_E1SLOPE` | 24:0 | `F6p19` | *dE*<sub>1</sub>/*dx* |
| | | 47:25 | `F4p19S25` | *dE*<sub>1</sub>/*dy* |
| 0x0E | `PG_DE1DLEAP` | 33:0 | `F15p19` | Change of *E*<sub>1</sub> in a leap |
| 0x0F | `PG_E2` | 33:0 | `F15p19` | *E*<sub>2</sub>. For images, the number of rows that each pixel fills, negative for rows downward |
| 0x10 | `PG_E2SLOPE` | | As 0x0D | Slopes of *E*<sub>2</sub> |
| 0x11 | `PG_DE2DLEAP` | 33:0 | `F15p19` | Change of *E*<sub>2</sub> in a leap |
| 0x12 | `PG_E3` | 33:0 | `F15p19` | *E*<sub>3</sub> |
| 0x13 | `PG_E3SLOPE` | | As 0x0D | Slopes of *E*<sub>3</sub> |
| 0x14 | `PG_DE3DLEAP` | 33:0 | `F15p19` | Change of *E*<sub>3</sub> in a leap |
| 0x40 | `PG_E4` | 33:0 | `F15p19` | Lines: length of the line, measured in *E*<sub>3</sub> |

A second set of conversions, `F25p0`, `F23p0S25` and `F34p0`, puts edges without fraction bits into
the same fields. The microcode uses it for the lines of the X server, and for the triangles of the
fast spheres.

## Parameter Registers

<!-- ix parameter: registers; PG_DRDX; PG_Z; PG_W; PG_S; PG_T; PG_U -->
[Table D-3](#tab-tbreg-param) lists the registers for the interpolated parameters. Each parameter
has a value at the first pixel, a slope in *x*, a slope in *y* and a leap.

<!-- table w=57,93,48,75,* wide -->
<a id="tab-tbreg-param"></a>**Table D-3** Parameter Registers

| Address | Name | Bits | Format | Contents |
|---|---|---|---|---|
| 0x15 | `PG_DRDX` | 47:0 | `F36p12` | Slope of red in *x* |
| 0x16 | `PG_DRDY` | 47:0 | `F36p12` | Slope of red in *y* |
| 0x17 | `PG_DRDLEAP` | 24:0 | `F13p12` | Leap of red |
| | | 47:25 | `F13p10S25` | Red at the first pixel |
| 0x18–0x1A | `PG_DGDX`, `PG_DGDY`, `PG_DGDLEAP` | | As 0x15–0x17 | Green |
| 0x1B–0x1D | `PG_DBDX`, `PG_DBDY`, `PG_DBDLEAP` | | As 0x15–0x17 | Blue |
| 0x1E–0x20 | `PG_DADX`, `PG_DADY`, `PG_DADLEAP` | | As 0x15–0x17 | Alpha |
| 0x21 | `PG_Z` | 47:0 | `F36p12` | Depth at the first pixel |
| 0x22 | `PG_DZDX` | 47:0 | `F36p12` | Slope of the depth in *x* |
| 0x23 | `PG_DZDY` | 47:0 | `F36p12` | Slope of the depth in *y* |
| 0x24 | `PG_DZDLEAP` | 47:0 | `F36p12` | Leap of the depth |
| 0x25–0x28 | `PG_W`, `PG_DWDX`, `PG_DWDY`, `PG_DWDLEAP` | 47:0 | `F36p12` | 1/*w* |
| 0x29–0x2C | `PG_S`, `PG_DSDX`, `PG_DSDY`, `PG_DSDLEAP` | 47:0 | `F36p12` | *s*/*w* |
| 0x2D–0x30 | `PG_T`, `PG_DTDX`, `PG_DTDY`, `PG_DTDLEAP` | 47:0 | `F36p12` | *t*/*w* |
| 0x31–0x34 | `PG_U`, `PG_DUDX`, `PG_DUDY`, `PG_DUDLEAP` | 47:0 | `F36p12` | *r*/*w*, for three-dimensional textures and shadow maps |

## State and Data Registers

<!-- ix PG_LOADDATA; PG_FINISH; PG_COVGCTL; PG_MASKSEL1; PG_SCISSOR1; PG_LINESTPCTL; PG_STIPPLEINIT;
     PG_MISC -->
[Table D-4](#tab-tbreg-state) lists the remaining registers. The diagnostics know three more, which
the microcode does not use: 0x0B, a third threshold register, 0x41, `XSTART`, and 0x4B, `XYDiag`.

<!-- table w=57,99,48,* wide -->
<a id="tab-tbreg-state"></a>**Table D-4** State and Data Registers

| Address | Name | Bits | Contents |
|---|---|---|---|
| 0x42 | `PG_LINESTP1` | 15:0 | Line stipple. Bit 0 belongs to the first pixels of a line |
| 0x43 | `PG_LINESTP2` | 31:0 | Second half of a dash pattern of the X server, which has up to 64 bits. The first half is in `PG_LINESTP1` |
| 0x44 | `PG_STPBACKGND` | 35:0 | Background color of opaque masked spans, and of the gaps in the double dashes of the X server†: red in bits 11:0, green in 23:12, blue in 35:24. Color indexes use bits 11:0 |
| 0x45 | `PG_SCISSOR1` | 10:0 | Last row of the scissor |
| | | 21:11 | First row |
| 0x46 | `PG_COVGCTL` | 1:0 | Antialiasing of points: 0 none, 1 smooth, 2 multisampling with point samples, 3 multisampling with area samples |
| | | 3:2 | Lines |
| | | 5:4 | Polygons |
| 0x47, 0x4E, 0x52, 0x53 | `PG_MASKSEL1` through `PG_MASKSEL4` | 23:0 | Positions of the samples 0–3, 4–7, 8–11 and 12–15, in 6 bits for each |
| 0x48 | `PG_FINISH` | – | Ends a block of texels. It can be omitted after a full block of 32 words |
| 0x49 | `PG_LOADDATA` | 47:0 | Pixels (`C12p4RGBA`), masked pixels or texels |
| 0x4A | `PG_MISC` | 0 | 1 if the bound texture uses the coordinate *r*: a three-dimensional texture or a shadow map† |
| | | 1 | Direction of an image: 1 from left to right, 0 from right to left |
| | | 7 | 1: the pixels of a masked span whose image bit is 0 receive the background color† |
| 0x4C | `PG_LINESTPCTL` | 0 | 1: pixels whose stipple bit is 0 receive the background color. Used for the double dashes of the X server† |
| | | 1 | Turns on the line stipple |
| | | 2 | 1 for a stipple of 16 bits, 0 for the dash pattern of the X server, whose length takes the place of the repeat count† |
| | | 10:3 | Repeat count as a negative number |
| 0x4D | `PG_SCISSOR2` | 11:0 | First column of the scissor, as a raster coordinate |
| | | 23:12 | Last column |
| 0x4F | `PG_STIPPLE1` | 46:0 | Line stipple: remainders by the repeat count *r*. For lines closer to the horizontal, 8 is 1 mod *r*, 10:9 2 mod *r*, 14:11 8 mod *r*, 19:15 16 mod *r*, 30:23, 38:31 and 46:39 those of 10, 20 and 40 columns, and 7:0 *r* – 1 |
| 0x50 | `PG_STIPPLE2` | 26:0 | The quotients by *r*: 1 by *r* in bit 1, 2 in 3:2, 8 in 7:4, 16 in 11:8, 10, 20 and 40 in 18:15, 22:19 and 26:23. Bit 0 is 1 for lines closer to the horizontal |
| | | | For lines closer to the vertical, the rows in 10, 20 and 40 columns take the place of the columns, 1 and 2 rows are in bits 20 and 22:21 of `PG_STIPPLE1` and bits 12 and 14:13 of `PG_STIPPLE2` |
| 0x51 | `PG_STIPPLEINIT` | 7:0 | Pixels up to the next bit of the stipple, at the first pixel of a line, as a negative number |
| | | 11:8 | Bit of the stipple at the first pixel |
| 0x54–0x59 | `PG_E1SMPTHRH` through `PG_E3SMPTHRL` | 47:0 | Multisampling with area samples: a threshold of 6 bits for each sample at the edges 1, 2 and 3. The registers with H hold the samples 8–15, those with L the samples 0–7, the lowest in the lowest bits |
| 0x7A | – | 0 | Diagnostics: turns on the checksums of the chips† |
| 0x7F | `PG_PASSTHROUGH` | 47:32 | Address of a passthrough register |
| | | 31:0 | Value |

## Passthrough Registers

<!-- ix passthrough registers: register list -->
The registers in this section have no names in the header files. The tables describe the values that
the graphics microcode writes.

### Texture Registers

<!-- ix texture: registers -->
[Table D-5](#tab-tbreg-tex) lists the registers that describe the bound texture. The microcode
writes them when a texture is bound, and when a parameter of the texture changes.

<!-- table w=81,48,* wide -->
<a id="tab-tbreg-tex"></a>**Table D-5** Texture Registers†

| Address | Bits | Contents |
|---|---|---|
| 0x1003 | 2:0 | Logarithm of the number of column pairs in a strip of texture memory: 5 for texels of 16 bits, 4 for larger ones, one less for the bicubic filter. Three-dimensional textures: 3, or 2 for texels of 48 bits |
| | 6:4 | Three-dimensional textures: logarithm of the number of images that take turns in a strip, 3 for texels of 16 bits and 2 for larger ones |
| 0x1004 | 2:0 | Exponent by which the coordinate *s* was scaled down. The Fragment Generators scale it up again. The microcode writes the register before a triangle with very large coordinates, and restores it afterward |
| | 5:3 | Exponent of *t* |
| | 8:6 | Exponent of *r* |
| 0x1005 | 3:0 | Logarithm of the width |
| | 7:4 | Logarithm of the height |
| | 11:8 | Logarithm of the depth |
| | 15:12 | Number of the last level |
| 0x1006, 0x1007 | 15:0 | *s* and *t*: mask for the position in units of four texels, to draw only a part of the texture. 0 to draw all |
| | 31:16 | Value that the masked position must have |
| 0x1008–0x100A | 19:0 | *s*, *t* and *r*: 0 to repeat the texture, 0x80000 less the size to clamp it |
| 0x1011–0x101D | 19:0 | Offsets of the levels 1 through 13 in texture memory, in units of 8 bytes |
| 0x101E | 19:0 | Offset of a detail texture, or of the odd columns of a texture for the bicubic filter |
| 0x1001, 0x100C | 31:0 | Written around each change of the texture: 0x7FF to 0x100C before it and 0x249 after it, and the value of 0x7200 nine times to 0x1001‡ |
| 0x2001 | 0 | Shadow comparison: 1 less or equal, 0 greater or equal |
| 0x2003 | 31:0 | Written by the microcode of IRIX 5.3 after the last word of a texture load, with the same contents |
| 0x2080–0x209F | 23:0 | Table for sharpened textures, with two entries of 12 bits in each register |
| 0x20A0–0x20BF | 23:0 | Table for detail textures, in the same format. For the bicubic filter, both tables together contain the weights, four in two registers for each of 32 positions |
| 0x2100–0x217F | 31:0 | Texture lookup table: alpha and red of two entries in each register |
| 0x2180–0x21FF | 31:0 | Texture lookup table: blue and green of two entries in each register |
| 0x300B | 1:0 | Minification filter: 0 none, 1 bilinear, 2 trilinear |
| | 6:2 | Magnification filter, including the functions of sharpened and detail textures |
| | 11:9 | Level of a detail texture, plus 4 |
| 0x3010 | 19:0 | Offset of level 0 in texture memory, in units of 8 bytes. During a texture load, the offset of the level to be loaded |
| | 20 | Bank of texture memory |
| | 22:21 | 3 during a texture load |
| 0x7200 | 3:0 | Texel format, as listed in [Table D-6](#tab-tbreg-format) |
| | 5:4 | Mode of the texture lookup table |
| | 7:6 | Component select |
| | 8 | Bicubic filter |
| | 9 | Three-dimensional texture |
| | 10 | Shadow map. If bits 10 and 9 are both 1, no texture is applied |

<!-- table w=54,117,* -->
<a id="tab-tbreg-format"></a>**Table D-6** Texel Format Codes

| Code | Texel Format | Contents |
|---|---|---|
| 0x0 | `TX_I_16` | One component of 16 bits. Also one component of 4 bits, which bits 7:6 select |
| 0x1 | – | Two components of 4 bits: red and green, or with 2 in bits 7:6 blue and alpha |
| 0x2 | – | One component of 8 bits: intensity, or with 2 in bits 7:6 alpha |
| 0x3 | `TX_IA_8` | Two components of 8 bits |
| 0x4 | `TX_I_12A_4` | Intensity of 12 bits, alpha of 4 bits |
| 0x5 | `TX_RGB_5` | Red and blue of 5 bits, green of 6 bits |
| 0x6 | `TX_RGBA_4` | Four components of 4 bits |
| 0x8 | `TX_IA_12` | Two components of 12 bits |
| 0x9 | `TX_RGBA_8` | Four components of 8 bits |
| 0xC | `TX_RGB_12` | Three components of 12 bits |
| 0xE | `TX_RGBA_12` | Four components of 12 bits |

### Fragment Registers

<!-- ix fragment: registers; texture environment: registers; fog: registers; pattern: registers -->
[Table D-7](#tab-tbreg-frag) lists the registers for the operations between the texture filter and
the Image Engines.

<!-- table w=81,48,* wide -->
<a id="tab-tbreg-frag"></a>**Table D-7** Fragment Registers†

| Address | Bits | Contents |
|---|---|---|
| 0x4000–0x407F | 31:0 | Fog table |
| 0x4100–0x413F | 31:0 | Coverage tables for smooth lines and points |
| 0x4140–0x415F | 31:0 | Pattern of 32 rows, bottom row first. Bit 31 is the leftmost pixel. Characters use the same registers |
| 0x4160–0x4167 | 31:0 | Table that converts alpha to a sample mask, with two entries of 16 bits in each register |
| 0x4180, 0x4181 | 31:0 | Four sample masks of 16 bits |
| 0x4182 | 4:0 | Horizontal position of the pattern |
| 0x4183 | 4:0 | Vertical position of the pattern |
| 0x4184 | 1:0, 9:8 | 1 and 3 to turn on fog |
| | 7:2 | Function of the texture environment: 2 modulate, 3 `TV_ALPHA` or no texture, 7 decal for three components, 21 decal for four, 26 blend and shadow |
| | 10 | Color index mode |
| 0x4185–0x4187 | 11:0 | Red, green and blue of the texture environment color |
| 0x4188–0x418A | 11:0 | Red, green and blue of the fog color |
| 0x418B | 31:0 | Number of tiles in a row of the screen |
| 0x418C | 1:0 | Pixel size: 0 small, 1 medium, 3 large |
| 0x418D | 31:0 | Address of the first tile |
| 0x418E | 7:0 | Pattern mode: 0 for no pattern, 3 for polygons with a pattern, other values for characters |
| 0x418F | 0 | 1 if the bound texture has no alpha |
| | 1 | Replaces alpha by 1 after its conversion to a sample mask |
| 0x4190, 0x4192 | 12:0 | First and last column of a rectangle, as raster coordinates |
| 0x4191, 0x4193 | 24:0 | First and last row of a rectangle, as signed numbers |
| 0x4194 | 3:0 | Starts an operation on the rectangle: 0 fill, 4 fill of whole tiles, 12 to 15 read. In a read, bit 0 selects the rows from top to bottom, and bit 1 the columns from right to left |
| 0x4195 | 31:0 | Fog mode, 0. The environment variable `RE_FOG_MODE` of the IRIS GL sets it‡ |
| 0x4196 | 0 | 1 if the pixels of a read are sent to the Command Processor |
| 0x4197 | 11:0 | Reference value of the alpha test |
| | 14:12 | Function of the alpha test |

### Image Engine Registers

<!-- ix Image Engine: registers -->
[Table D-8](#tab-tbreg-imp) lists the registers of the Image Engines.

<!-- table w=81,48,* wide -->
<a id="tab-tbreg-imp"></a>**Table D-8** Image Engine Registers†

| Address | Bits | Contents |
|---|---|---|
| 0x8000 | 31:0 | Mode register (see [“Operations on Fragments”](10-image.md#operations-on-fragments)) |
| 0x8001 | 6:5 | Pixel size: 0 small, 1 medium, 2 large |
| 0x8002 | 15:0 | Written once by the X server, with all bits set‡ |
| 0x8003 | 2:0 | Function of the stencil test |
| | 5:3 | Operation if the stencil test fails |
| | 8:6 | Operation if the depth test fails |
| | 11:9 | Operation if both tests succeed |
| | 12, 15 | Both 1 in the words that the microcode makes for hollow polygons. Bit 15 repeats the bit of register 0x8000 that turns on the stencil test† |
| | 23:16 | Reference value of the stencil test |
| | 31:24 | Mask of the stencil test |
| 0x8004 | 2 | Turns on writing of the depth |
| | 5:3 | Function of the depth test |
| | 13:6 | Write mask of the stencil |
| 0x8005 | 5:0 | First word of the depth |
| | 11:6 | First word of the samples' colors in a multisampled window; the word to be read from a pixel buffer |
| | 17:12 | First word of the color, or the word to be read or written directly |
| 0x8008–0x800F | 31:0 | Values for fills; weights of the accumulation buffer |
| 0x800C, 0x800D | 31:0 | Constant color for blending, in the format of the color mask |
| 0x800E | 7:0 | Color mask: green (11:4) |
| | 19:8 | Color mask: blue |
| | 31:20 | Color mask: alpha |
| 0x800F | 27:16 | Color mask: red |
| | 31:28 | Color mask: green (3:0) |
| 0x8010–0x8013 | 23:0 | Positions of the samples, with the contents of `PG_MASKSEL1` through `PG_MASKSEL4` |
| 0x8040–0x807F | 31:0 | Image Engine programs (see [“Image Engine Programs”](10-image.md#image-engine-programs)) |
