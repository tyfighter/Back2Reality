# Chapter 12. Video Formats

<!-- ix video format -->
This chapter explains how the display generator produces the signals for different monitors. It
covers these topics:

* [“About Video Formats”](#about-video-formats)
* [“Timing of a Format”](#timing-of-a-format)
* [“How the VOF Works”](#how-the-vof-works)
* [“Format Files”](#format-files)
* [“Pixel Sizes on the Video Bus”](#pixel-sizes-on-the-video-bus)
* [“The Pixel Clock and Genlock”](#the-pixel-clock-and-genlock)
* [“Stereo”](#stereo)
* [“Interlaced and Field Sequential Formats”](#interlaced-and-field-sequential-formats)
* [“Selecting a Format”](#selecting-a-format)
* [“The Multi-Channel Option”](#the-multi-channel-option)
* [“Hyperpipe†”](#hyperpipe)
* [“Video Connectors”](#video-connectors)

[Chapter 11, “The Display Generator”](11-dg2.md) describes the parts of the board that are mentioned
here. [Appendix E, “Video Formats”](e-formats.md) lists the formats that are supplied with IRIX.

## About Video Formats

<!-- ix format file: directory; vofc; Video Format Compiler -->
RealityEngine graphics does not have a fixed set of monitor types. The timing of the video signals
is data: tables in the memories of the VOF chip. A *video format* is one set of these tables,
together with settings of the pixel clock and information for the software. Each format is a file in
the directory */usr/gfx/ucode/RE/dg2/vof*. The files are produced by a compiler, **vofc**, from a
description of the signals.

The name of a file gives the size of the visible picture, the rate and the kind of format.
*1280x1024_60.u* contains the format for the standard monitor, with 1280 × 1024 pixels at 60 Hz.
[Table 12-1](#tab-video-letters) explains the letters that can follow the rate.

<a id="tab-video-letters"></a>**Table 12-1** Letters in the Names of Formats

<!-- table w=54,* tight -->
| Letter | Meaning |
|---|---|
| i | Interlaced. The rate is that of the complete frames |
| s | Stereo. The rate is that of the fields |
| t | The upper half of the screen contains the primary view of an old-style stereo format |
| q | Field sequential. The rate is that of the fields, also in interlaced formats (qi) |
| f | Can be locked to a video signal of a different format (framelock) |
| k | Uses an ordinary composite sync signal in place of the three-level sync of HDTV |

## Timing of a Format

<!-- ix timing: video; blanking interval: timing; sync: timing; 1280x1024_60: timing -->
A monitor needs time to move its beam from the end of a line to the beginning of the next, and from
the bottom of the screen to the top. A format therefore has more pixels in a line and more lines in
a frame than the picture. [Figure 12-1](#fig-video-frame) shows this for 1280x1024_60, and [Table
12-2](#tab-video-timing) gives the figures.

![Figure 12-1](figures/video-frame.svg)

<a id="fig-video-frame"></a>**Figure 12-1** Picture and Blanking of 1280x1024_60

<a id="tab-video-timing"></a>**Table 12-2** Timing of 1280x1024_60

<!-- table w=93,60,63,* tight -->
| Interval | Pixels | Time | Lines |
|---|---|---|---|
| Sync | 120 | 1.12 μs | 3 |
| Back porch | 240 | 2.24 μs | 35 |
| Picture | 1,280 | 11.92 μs | 1,024 |
| Front porch | 40 | 0.37 μs | 3 |
| Total | 1,680 | 15.65 μs | 1,065 |

The pixel clock of this format is 107.352 MHz. Division by 1,680 gives a line rate of 63.9 kHz, and
division by 1,065 gives a frame rate of 60 Hz.

## How the VOF Works

<!-- ix VOF chip: operation; vertical state; line type; edge memory -->
The VOF describes a frame in two steps:

* A frame is a sequence of up to 64 *vertical states*. Each state has a line type and the number of
  lines, from 1 to 255, for which it lasts.
* A *line type* describes a single line: its length, and the positions at which signals change.
  There are up to 16 types.

The VOF measures a line in units of five pixels, because the board processes five pixels with each
clock. A line can have up to 512 units.

[Table 12-3](#tab-video-states) shows the vertical states of 1280x1024_60. Nine line types are
sufficient, because most lines of a frame are alike. The first 1,023 lines of the picture need five
states, because a state cannot last longer than 255 lines.

<a id="tab-video-states"></a>**Table 12-3** Vertical States of 1280x1024_60

<!-- table w=54,54,48,* tight -->
| State | Line Type | Lines | Interval |
|---|---|---|---|
| 0 | 0 | 2 | Vertical sync, second and third line |
| 1 | 1 | 1 | Vertical sync ends |
| 2 | 2 | 13 | Back porch |
| 3 | 3 | 1 | Back porch; the VLIST begins |
| 4 | 2 | 19 | Back porch |
| 5 | 4 | 1 | Last line of the back porch; requests the first line of the picture |
| 6–9 | 5 | 4 × 255 | Picture |
| 10 | 5 | 3 | Picture |
| 11 | 6 | 1 | Last line of the picture |
| 12 | 7 | 1 | Front porch; the time for the VLIST ends |
| 13 | 2 | 2 | Front porch |
| 14 | 8 | 1 | Vertical sync, first line |

<!-- ix composite sync; composite blank; VWALK; HWALK; video address request -->
The positions at which signals change are called *edges*. The VOF has 25 edges for nine signals,
which [Table 12-4](#tab-video-signals) lists. A line type can use each edge at several positions, or
not at all.

<a id="tab-video-signals"></a>**Table 12-4** Signals of the VOF

<!-- table w=48,102,36,* -->
| Number | Signal | Edges | Function |
|---|---|---|---|
| 0 | Composite sync | 7 | Horizontal and vertical sync for the monitor |
| 1 | Composite blank | 3 | Turns the outputs of the DACs to black |
| 2 | Stereo | 1 | Not used by the supplied formats |
| 3 | Horizontal cursor | 4 | Start of a line, for the cursor chips |
| 4 | Vertical cursor | 2 | Start of the frame, for the cursor chips |
| 5 | Video address request | 2 | Makes the VDRC request the next line |
| 6 | Active video | 2 | The XMAPs deliver pixels |
| 7 | VWALK | 2 | Time for the VLIST |
| 8 | HWALK | 2 | Time for the HLIST |

[Figure 12-2](#fig-video-line) shows the signals in a line of the picture. The line is counted from
the start of the sync pulse. The first pixel leaves the XMAPs after 300 pixel clocks and reaches the
monitor 60 clocks later, because of the delay in the DACs;† the blanking signal takes this into
account. The request for a line is made in the line before it, at 1,225.

![Figure 12-2](figures/video-line.svg)

<a id="fig-video-line"></a>**Figure 12-2** Signals in a Line of the Picture, 1280x1024_60

The time for the HLIST lasts from one HWALK edge at 1,575 to the other at 165 in the next line. The
formats allow at least 0.7 microseconds for each word of the list, so that this interval of 2.5
microseconds is sufficient for three.

### Loading the VOF

<!-- ix VOF chip: loading; VOF_CNTRL register -->
The VOF must be stopped while its memories are written. The register `VERT_SEQ_COUNTER` (0xB101)
provides the address. The software loads a format in these steps:

1. Set bit 0 of `VOF_CNTRL` (0xB100) to stop the VOF.
2. For each line type, write its number to `VERT_SEQ_COUNTER` and to `LINE_TYPE_LUT`, and the length
   to `LINE_LENGTH_LOW` and `LINE_LENGTH_HIGH`. The value is the number of units, less three.
3. For each vertical state, write its number to `VERT_SEQ_COUNTER`, the line type to `LINE_TYPE_LUT`
   and the number of lines to `LINE_DURATION`.
4. For each line type and each of the 512 positions, load the edge memory. Its address has 13 bits:
   the line type in bits 12:9 and the position in bits 8:0. Write the lower eight bits to
   `VERT_SEQ_COUNTER`. Then set bit 6 of `VOF_CNTRL` and write the upper five bits to the same
   register. The memory holds one bit for each edge at this address. Write the number of each edge
   to `EDGE_MEMORY_ADDR` and its bit to `EDGE_MEMORY_DATA`. The number contains the signal in bits
   6:3 and the edge of this signal in bits 2:0.
5. Write the value of the format to `VOF_CNTRL`, which starts the VOF.

[Table 12-5](#tab-video-control) shows the bits of `VOF_CNTRL`.

<a id="tab-video-control"></a>**Table 12-5** Bits of `VOF_CNTRL`

<!-- table w=24,102,* -->
| Bit | Name | Meaning |
|---|---|---|
| 0 | `STOP` | Stops the VOF, so that its memories can be loaded |
| 1 | `XMAP_MUX_TOGGLE` | Exchanges the two halves of each group of ten pixels. Set in formats whose picture begins at an odd multiple of five pixels |
| 2 | `BLANK_SCREEN` | Blanks the screen; the sync signals continue |
| 3 | `DVI_BLANK_L` | Blanks the digital video output if 0 |
| 5:4 | `SYNC_TYPE` | Sync signal: 0 = three levels for HDTV, 1 = 4 V, 2 = 2 V, 3 = composite |
| 6 | | While loading, selects the upper part of the edge memory address |
| 7 | | While loading, selects the display screen table |

<!-- ix display screen table -->
The *display screen table* has one entry for each of eight screens that a format can contain. Bit 10
of an entry turns the cursor off on that screen. The lower nine bits give the position in the line
at which the screen ends, 25 pixels after its last pixel.† The supplied formats for a single monitor
have eight equal entries, except 640x1024_60, which turns the cursor off in the second. The table is
loaded through `LINE_LENGTH_LOW` and `LINE_LENGTH_HIGH`, while bit 7 of `VOF_CNTRL` is set and the
number of the entry is in `VERT_SEQ_COUNTER`.

## Format Files

<!-- ix format file: layout; microcode file: video format -->
A format file has the same outer structure as the other microcode files of RealityEngine graphics.
[Table 12-6](#tab-video-file) shows the layout. All numbers are in big-endian order.

<a id="tab-video-file"></a>**Table 12-6** Layout of a Format File

<!-- table w=60,60,* tight -->
| Offset | Size | Contents |
|---|---|---|
| 0x0000 | 4 | Identification, 0x45810003 |
| 0x0004 | 4 | Size of this header, 44 |
| 0x0008 | 4 | Length of the comment |
| 0x000C | 8 | Offset and size of the body |
| 0x002C | | Comment: version of the compiler, date and user |
| **Body** | | |
| +0x0000 | 8 | Offset and size of the clock section: 0, 0x44 |
| +0x0008 | 68 | Clock section |
| +0x004C | 8 | Offset and size of the timing section: 0, 0xDA8 |
| +0x0054 | 3,496 | Timing section |
| +0x0DFC | 8 | End of the body: 0xDA8, and a size of 0 |

The clock section and the timing section are also stored in the EEPROM of the display generator, in
the same form (see [“The EEPROM”](11-dg2.md#the-eeprom)). [Table 12-7](#tab-video-clocksect) and
[Table 12-8](#tab-video-timesect) show their contents.

<a id="tab-video-clocksect"></a>**Table 12-7** Clock Section

<!-- table w=54,* tight -->
| Offset | Contents |
|---|---|
| 0x00 | Nominal frequency of the pixel clock oscillator, as a code for `PROG_CLK` (0xAF00); 0x14 = 99.6 MHz for 1280x1024_60 |
| 0x04 | Period of a line in picoseconds; 15,649,452 for 1280x1024_60 |
| 0x08 | Value of `VOF_CNTRL` |
| 0x0C | Eight registers of the VIF for an external sync signal |
| 0x2C | Level for the genlock circuit, or –1; not loaded by the programs of IRIX |
| 0x30 | Origin of the composite output, as in [Table 12-9](#tab-video-info); not loaded either |
| 0x38 | Three registers of the VIF for the internal reference: `SYNC_WIDTH`, `GENSRC_CNTRL` and `BPORCH_CLAMP` |

<a id="tab-video-timesect"></a>**Table 12-8** Timing Section

<!-- table w=54,102,* tight -->
| Offset | Size | Contents |
|---|---|---|
| 0x0000 | 64 bytes | Number of lines of each vertical state |
| 0x0040 | 64 bytes | Line type of each vertical state |
| 0x0080 | 16 halfwords | Length of each line type in units of five pixels, less two |
| 0x00A0 | 16 × 25 × 4 halfwords | Edges: for each line type and each edge, up to four positions, or 0x8000 if a place is not used |
| 0x0D20 | 8 halfwords | Display screen table |
| 0x0D30 | 120 bytes | Information for the software |

### Information for the Software

<!-- ix file information; format flags; cursor_fudge_x; pix_density -->
The last part of the timing section does not go to the hardware. It tells the kernel, the X server
and the utilities about the format. [Table 12-9](#tab-video-info) describes the fields. In a system
with the Multi-Channel Option, there is one such structure for each channel.

<a id="tab-video-info"></a>**Table 12-9** Information in a Format File

<!-- table w=42,132,* tight -->
| Offset | Name | Contents |
|---|---|---|
| 0x00 | `vof_width`, `vof_height` | Size of the picture. In new-style stereo formats and formats with replicated pixels, the height is twice that of the picture in the frame buffer |
| 0x08 | `cursor_fudge_x`, `cursor_fudge_y` | Offset of the cursor position |
| 0x10 | `flags` | See [Table 12-10](#tab-video-flags) |
| 0x16 | `fields_per_frame` | Fields of a frame: 1, 2, 3 or 6 (one byte) |
| 0x17 | `field_with_uppermost_line` | Field with the first line of the picture (one byte) |
| 0x18 | `hwalk_length` | Words of the HLIST in one line |
| 0x1C | `vof_framerate` | Frames per second |
| 0x20 | `monitor_type` | The value that **getmonitor()** returns |
| 0x24 | `vof_total_width`, `vof_total_height` | Size of a frame with the blanking intervals |
| 0x2C | `encoder_x_offset`, `encoder_y_offset` | Origin of the composite output, or –1 if the format does not permit it |
| 0x34 | `pix_density` | Permitted pixel sizes: three rows for one, two and four raster memory boards, with three words each |
| 0x58 | `lines_in_field` | Lines of each field, up to eight |

<a id="tab-video-flags"></a>**Table 12-10** Flags of a Format

<!-- table w=84,96,* tight -->
| Flag | Name | Meaning |
|---|---|---|
| 0x00001 | `BRESENHAM` | Transfers the picture to a Multi-Channel Option |
| 0x00002 | `INTERLACED` | A frame has several fields |
| 0x00004 | `OLD_STEREO` | Old-style stereo format |
| 0x00008 | `STEREO` | New-style stereo format |
| 0x00010 | `PIXREP_X_2` | Pixels are replicated |
| 0x00020 | `SPLIT_REQ` | The VDRC divides each request into two |
| 0x00040 | `DO_GENLOCK` | Lock to an external sync signal |
| 0x00080 | `TTL_OUTSYNC` | The sync output has TTL levels |
| 0x00100 | `DO_FRAMELOCK` | Lock to a signal of a different format |
| 0x00200 | `SEQ_RGB` | Field sequential format |
| 0x00400 | `FRAMESWAP` | Swap buffers only at the end of a frame, not of a field |
| 0x00800 | `SPLITSCREEN` | Special interlaced mode |
| 0x01000–0x08000 | `NOSYNC_RED`, `_GREEN`, `_BLUE`, `_ALPHA` | No sync signal on this output |
| 0x10000 | `CUSTOM_VDRC` | The VDRC needs a configuration of its own |
| 0x20000 | `LEAPFROG_MCO` | Hyperpipe with a Multi-Channel Option on another pipe |

## Pixel Sizes on the Video Bus

<!-- ix video bus: bandwidth; pixel size: video bus; bandwidth: video bus; 10-bit RGBA; 8-bit RGB
     -->
A pixel is sent with 42, 32 or 26 bits, as [“The Path of a Pixel”](11-dg2.md#the-path-of-a-pixel)
explains. The largest size gives 10 bits for each component and alpha. It is used if the raster
memory boards can deliver the pixels of a line in time. One board sends 4,000 million bits per
second, two or four boards twice as much. A pixel takes two bits more than its size on this path,†
so that one board delivers 90.9 million pixels of 42 bits, 117.6 million of 32 bits, or 142.9
million of 26 bits per second.

The compiler of the formats compares these rates with the format. The pixels of a line must be sent
within 87 percent of the time of the line, computed with the nominal frequency of the pixel clock
oscillator. For 1280x1024_60, this is 14.7 μs, and 1,280 pixels of 42 bits take 14.1 μs. One board
can send these pixels. For 1280x1024_72, only 11.7 μs are allowed, so that one board can send only
pixels without alpha. The compiler also makes sure that the FIFOs of the XMAP chips do not run
empty. The table `pix_density` in the format file contains the result: for each number of boards,
the sizes that are possible. The kernel tries 10-bit RGBA first, then 10-bit RGB, then 8-bit RGB,
and writes the result to `VDRC_MODE` (0xB301). [Table 12-11](#tab-video-sizes) shows the supplied
formats that cannot use all sizes with a single board. With two or four boards, every supplied
format can use 10-bit RGBA. The **gfxinfo** command prints the size that is in use.

<a id="tab-video-sizes"></a>**Table 12-11** Formats with Restricted Pixel Sizes on One Raster Memory Board

<!-- table w=186,* tight -->
| Format | Largest Size |
|---|---|
| 1025x946_180qi, 1280x512_120s, 1280x960_76, 1280x1024_25f, 1280x1024_50f, 1280x1024_72, 1600x1200_50 | 10-bit RGB |
| 1600x1200_60 | 8-bit RGB |
| 1280x1024_180qi, 1920x1080_60 | Not possible with one board |

> **Note:** The size on the video bus has nothing to do with the pixel depth in the frame buffer.
> The number of boards limits both, but in different ways. A format must also fit into the frame
> buffer; see [“Pixel Sizes”](10-image.md#pixel-sizes).

## The Pixel Clock and Genlock

<!-- ix pixel clock; genlock; VIF chip: function; phase-locked loop; reference clock -->
The pixel clock comes from an oscillator whose frequency can be changed. The VIF compares the line
rate, which the VOF derives from the pixel clock, with a reference, and corrects the oscillator
until both agree.† [Figure 12-3](#fig-video-clock) shows this loop.

![Figure 12-3](figures/video-clock.svg)

<a id="fig-video-clock"></a>**Figure 12-3** Generation of the Pixel Clock

The reference is one of these signals:

* *Internal*. A crystal oscillator of 107.352 MHz, divided to the line rate of the format. The
  driver computes the divisor from the line period in the format file and the period of the
  reference, 9,315 picoseconds. For 1280x1024_60, the quotient is 1,680. The divider has two
  counters, *N* of 10 bits and *A* of 7 bits, and divides by 20 × *N* + *A*, or on P1 to P3 boards
  by 128 × *N* + *A*. *A* must not be greater than *N*, so that these older boards receive 1,677 in
  place of 1,680. *N* and *A*, followed by a 0, are shifted into the divider as a word of 18 bits
  over the serial line of the board.
* *External*. The sync signal at the Genlock input. The VIF separates the horizontal and the
  vertical sync, so that the frames are locked as well as the lines.

The bit `GENLOCK` (0xA73C) selects the external reference. Three registers of the VIF have a
separate value for the internal reference. Both sets of values are in the clock section of the
format file.

<!-- ix framelock -->
Ordinary genlock requires an external signal with the same line rate as the format. The *framelock*
formats, with the letter f, relax this rule. Their line rate is four times that of a television
signal. 1280x1024_60f has 63.0 kHz and 1,050 lines, that is, four lines for each line of a 525-line
signal and one frame for each of its fields. 1280x1024_50f has the same relation to a 625-line
signal. If the internal reference is selected, a framelock format locks to the sync signal of the
encoder on the board.

1280x1024_30f and 1280x1024_25f show every frame twice, once for each field of the television
signal. Buffers are swapped only after the second time.

## Stereo

<!-- ix stereo; stereo: old-style; stereo: new-style; shutter glasses; GSTEREO; STR_RECT; quad
     buffering -->
For stereoscopic viewing, the monitor shows the views of the left and the right eye alternately.
Glasses with shutters open one eye at a time, controlled by the stereo sync signal at the monitor
connector. There are two kinds of stereo formats, which [Figure 12-4](#fig-video-stereo) compares.

![Figure 12-4](figures/video-stereo.svg)

<a id="fig-video-stereo"></a>**Figure 12-4** Old-Style and New-Style Stereo

*Old-style* formats, such as 1280x492_120s, are compatible with earlier SGI graphics systems. The
screen has 1280 × 1024 pixels as usual, but the VOF shows the upper and the lower half one after the
other, each filling the monitor. An application opens a window that covers the whole screen and
draws one view into each half. Between the halves are 40 lines that are not visible. Everything else
on the screen, such as the windows of other programs, appears distorted.

*New-style* formats, such as 1025x768_96s, provide stereo in a window. Each window can have a left
and a right color buffer, or four color buffers if it is double buffered as well. A program requests
them with **stereobuffer()** or a stereo visual of the GLX extension. The monitor shows the whole
screen twice in each frame, once with the left and once with the right buffers. Windows without
stereo look the same in both fields and are not disturbed.

<!-- ix permanent entry: stereo -->
The permanent entry of the VLIST does the work. In a stereo format of either kind, it calls the
routine `STAGE_STEREO`:

1. At the first vertical retrace, the routine sets the stereo sync signal and the bit `GSTEREO` in
   the display register `CONFIG_LO` of all Image Engines. It enables the retrace interrupt and ends
   with a wait word.
2. At the second retrace, the routine continues. It clears the stereo sync signal and `GSTEREO`, and
   disables the interrupt.

The words behind the permanent entry, among them those for buffer swaps, are thus carried out only
after the second part. A swap can never separate the two views of a frame. The host receives one
interrupt for each frame, not for each field.

## Interlaced and Field Sequential Formats

<!-- ix interlaced format; field sequential format; FRAMESWAP; SWIZZLE; HDTV; NTSC: video format;
     PAL: video format -->
An *interlaced* format shows the odd lines of a frame in one field and the even lines in the next.
Formats of this kind serve television equipment: 645x486_30i for the 525-line standard, 770x576_25i
for the 625-line standard, and 1920x1035_30i for HDTV. Others serve monitors with a low line rate,
such as 1280x1024_30i. In an interlaced format, buffers can be swapped after each field, so that a
moving object is smoother. If the format has the flag `FRAMESWAP`, the permanent entry calls
`STAGE_PERM_FRAMESWAP`, which lets the VLIST and the interrupt pass only at every second retrace.

A *field sequential* format shows the components of a color one after another. Such formats are
meant for displays that produce color with a single picture tube and changing filters.† Three fields
make up a complete picture, which is why the rate is 180 Hz. An interlaced format of this kind, such
as 1280x1024_180qi, needs six: three for the odd lines and three for the even lines. The routine
`STAGE_SWIZZLE` writes the display register `CONFIG_HI` at each retrace. Its field `SWIZZLE` selects
green for one field, red for the next and blue for the third. The Image Engines then send this
component on all three color outputs.† The routine lets the interrupt pass once in three retraces.

## Selecting a Format

<!-- ix setmon program; getmonitor; startgfx command; stopgfx command; xpmax -->
The **setmon** program selects the video format. It must be run by the superuser. [Table
12-12](#tab-video-setmon) lists the options that apply to RealityEngine graphics.

<a id="tab-video-setmon"></a>**Table 12-12** Options of **setmon**

<!-- table w=72,* -->
| Option | Effect |
|---|---|
| **-n** *format* | Loads the format at once, but does not store it |
| **-x** *format* | Stores the format in the EEPROM of the display generator. It takes effect when graphics is started the next time |
| **-g** | Locks to an external sync signal |
| **-t** | The external sync signal has TTL levels |
| **-s** *signals* | Selects the outputs that carry sync: any of the letters **r**, **g**, **b** and **a**, or **n** for the sync connector only. The default is green |
| **-T** | The sync output has TTL levels |
| **-m** *w*x*h* | With **-x**: makes the X server manage an area of *w* × *h* pixels, which can be larger than the picture |
| **-S** *format* | With **-x**: selects a format of the Multi-Channel Option |
| **-p** *pipe* | Selects the pipe |
| **-v** | Prints more information |

Without **-n** and **-x**, **setmon** asks whether the format is to be stored, and loads it.

For example, these commands store a format and restart graphics with it:

```
setmon -x 1025x768_96s
/usr/gfx/stopgfx
/usr/gfx/startgfx
```

**setmon** also accepts the names of monitor types that other SGI systems use, such as `60HZ`,
`NTSC`, `PAL`, `HDTV` and `STR_RECT`, and translates them into the names of format files.

When the driver loads a format, it stops the VOF, resets the clocks of the DACs, and loads the clock
divider, the VIF, the VOF, and the VDRC. It then sets the pixel clock oscillator, selects the
routine for the permanent entry and starts the VOF again. **setmon** does not load a format whose
picture is larger than the managed area. If the format in the EEPROM does not fit into the frame
buffer, **gfxinit** loads 1280x1024_60 instead.

## The Multi-Channel Option

<!-- ix Multi-Channel Option; MCO; VS2 board; managed area; timebase -->
The Multi-Channel Option divides the picture of one graphics pipeline over up to six monitors. It is
a VMEbus board, called VS2 in the software, that takes the place of the video output of the DG2
board. While it is in use, the standard outputs show nothing.

The display generator reads the whole picture and sends it to the option as digital data. For this
transfer, the DG2 runs a format of its own, which is not meant for a monitor. The option stores the
pixels in a buffer and reads them out for each channel at the rate of the channel's format.† The
delay that this adds is less than half a millisecond.

![Figure 12-5](figures/video-mco.svg)

<a id="fig-video-mco"></a>**Figure 12-5** Multi-Channel Option with the Format 2@640x480_60+1@1280x1024_60

The X server manages one screen that is large enough for all channels, up to 2560 × 2048 pixels.
Each channel shows a rectangle of this *managed area*. [Figure 12-5](#fig-video-mco) gives an
example. A program can use one window for all channels or one for each. If it uses one window, all
channels swap at the same moment.

<!-- ix genlock: Multi-Channel Option; mcogamma -->
The six channels are driven by two timebases. Timebase 1 drives channels 0 and 1, and timebase 2 the
others. Only timebase 1 can be locked to an external signal, but all channels have a common vertical
retrace.

The formats of the option are found in the directories *1rm*, *2rm* and *4rm* below
*/usr/gfx/ucode/RE/vs2/vof*, sorted by the number of raster memory boards that they need. A name
such as 2@640x480_60+1@1280x1024_60 gives the number of channels for each picture size. Each format
is a directory with the transfer format of the DG2 (*dg2_vof.u*), the contents of its VDRC SRAM
(*dg2_vdrc.u*), a format for the textport (*dg2_textportvof.u*), the formats of the two timebases
(*vs2_vof0.u*, *vs2_vof1.u*), and the places of the channels (*vs2_parameters*). These programs know
about the option:

* **setmon -S** selects a format. It stores the formats of the two timebases, the channels, and the
  name of the directory in the EEPROM of the option. The format for the textport goes to the EEPROM
  of the DG2, which has room for a second format.
* **gfxinfo -v** prints the managed area and the origin of each channel.
* **vout** shows a panel for the option instead of the composite output. It adjusts the phase, the
  levels and the sync signal of each channel.
* **mcogamma** loads a gamma table of 1,024 entries with 10 bits for a single channel.

## Hyperpipe†

<!-- ix hyperpipe; VX2; mswapbuffers(); SWAP_BUFFER -->
In a system with several pipelines, two or three of them can draw successive frames of the same
animation. This arrangement is called a *hyperpipe*. Each pipe then has two or three times as long
for a frame, although the first frame also takes that much longer to appear. A video multiplexer,
the VX2, selects one pipe after the other for the monitor. [Figure 12-6](#fig-video-hyper) shows two
pipes.

![Figure 12-6](figures/video-hyper.svg)

<a id="fig-video-hyper"></a>**Figure 12-6** Hyperpipe of Two Pipes

A program sets up the team with **mswapbuffers()** and the constants `HYPER0`, `HYPER1` and
`HYPER2`. The driver forms the team at its first swap and counts its pipes. At the retrace that
makes a pipe's new frame visible, it patches the number of this pipe into the permanent routines,
which write it to `SWAP_BUFFER` (0xA53C) of the display generators. This bit controls the
multiplexer. The DG2 board of the second pipe carries bit 0 of the number, and that of the third
pipe bit 1.

The directory */usr/gfx/ucode/RE/vx2* contains the formats for this arrangement: 1280x1024_60,
640x480_60, 640x480_180q and, up to IRIX 6.0.1, 1280x960_180qi.

## Video Connectors

<!-- ix connector: video; 13W3 connector; I/O panel; Genlock connector; stereo: sync signal -->
[Table 12-13](#tab-video-connectors) lists the video connectors of a RealityEngine² or VTX system.
[Table 12-14](#tab-video-13w3) shows the pins of the monitor connector.

<a id="tab-video-connectors"></a>**Table 12-13** Video Connectors

<!-- table w=96,72,* -->
| Connector | Type | Signal |
|---|---|---|
| Monitor | 13W3 | Red, green and blue, stereo sync and power for the stereo emitter |
| Alpha | BNC | Alpha component |
| Sync | BNC | Composite sync |
| Genlock In | BNC | External sync signal |
| Genlock Out | BNC | The same signal, for the next device |
| Composite A, B | BNC | Composite video from the encoder |
| S-Video A, B | 4-pin mini-DIN | Composite video, with luminance and color separated |
| Swap Ready | BNC | Joins the swaps of several systems |
| Frame Grab Trigger | BNC | Starts the storage of a field |

<a id="tab-video-13w3"></a>**Table 12-14** Pins of the Monitor Connector

<!-- table w=84,* tight -->
| Pin | Signal |
|---|---|
| A1, A2, A3 | Red, green, blue (coaxial) |
| 4 | Stereo sync |
| 5 | Power for the stereo emitter, +10 V |
| 8, 9, 10 | Ground |
| 1, 2, 6, 7 | Reserved |
| 3 | Not used |
