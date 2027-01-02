# Chapter 17. The X Server and the Graphics Libraries

<!-- ix libraries: graphics; IRIS GL; OpenGL; X server -->
Programs never see the commands of the pipe. They call the routines of a graphics library or send
requests to the X server, and these turn the calls into commands. This chapter describes the parts
of the libraries and of the server that belong to RealityEngine. It contains these sections:

* [“Libraries and Modules”](#libraries-and-modules) lists the files and explains how a system gets
  the right ones.
* [“Storing Commands”](#storing-commands) shows how a library routine reaches the pipe on each
  system.
* [“IRIS GL”](#iris-gl) and [“OpenGL”](#opengl) describe the two libraries.
* [“The X Server”](#the-x-server) describes the device-dependent layer of the server, which draws
  windows, text and images.
* [“Several Pipes”](#several-pipes) describes systems with more than one pipe.
* [“Environment Variables”](#environment-variables) lists the variables that the libraries and the
  server read.

The commands themselves are described in [Chapter 14, “The Command Set”](14-commands.md).

## Libraries and Modules

<!-- ix libgl.so library; libGL.so library; libGLcore.so library; direct rendering; indirect
     rendering; DGL; dgld daemon; glx.so module -->
[Figure 17-1](#fig-lib-paths) shows the ways from a program to the pipe. An IRIS GL or OpenGL
program that runs on the same system draws *directly*: when its window exists, the library stores
commands into the pipe itself. The X server takes no part in this until the window is moved, and the
kernel takes part only when the pipe changes from one process to another (see [“Getting the
Pipe”](16-driver.md#getting-the-pipe)).

![Figure 17-1](figures/lib-paths.svg)

<a id="fig-lib-paths"></a>**Figure 17-1** From the Program to the Pipe

Programs that use only Xlib or a toolkit leave all drawing to the X server. The server also draws
for OpenGL programs that run on another system. Its GLX extension receives the routines over the
network and executes them (*indirect rendering*). For IRIS GL programs on another system, the daemon
**dgld** does the same with the protocol of the Distributed Graphics Library (DGL).

[Table 17-1](#tab-lib-files) lists the files.

<!-- table w=144,* -->
<a id="tab-lib-files"></a>**Table 17-1** Graphics Libraries and X Server Modules

| File | Contents |
|---|---|
| */usr/lib/libgl.so* | IRIS GL |
| */usr/lib/libGL.so* | OpenGL: GLX, the part that connects it to the X Window System |
| */usr/lib/libGLcore.so* | OpenGL: the entry points and the routines that do the work |
| */usr/lib/X11/dyDDX/re.so* | Device-dependent layer of the X server; the name depends on the system |
| */usr/lib/X11/dyDDX/glx.so* | GLX extension of the X server |

<!-- ix /usr/gfx/arch directory; libraries: installation; inst: graphics libraries -->
The libraries and the server's module differ from system to system, because each processor board
reaches the FIFO in its own way and the two host interfaces number the commands differently. The
installation program copies only the files that fit the hardware. It stores the libraries in a
directory below */usr/gfx/arch*, and the names in */usr/lib* are symbolic links that lead there
through */var/arch/lib*. [Table 17-2](#tab-lib-arch) lists the directories.

<!-- table w=120,99,* -->
<a id="tab-lib-arch"></a>**Table 17-2** Library Directories and X Server Modules

| System | Directory | Module |
|---|---|---|
| POWER Series, SkyWriter | *IP7RE* | *re.so* |
| Crimson | *IP17REC* | *rec.so* |
| Onyx with R4400 | *IP19REV* | *rev.so* |
| Onyx with R8000 | *IP21RET* | *ret.so* |
| Onyx with R10000 | *IP25RES* | *res.so* |

These directories contain the libraries for programs of the o32 interface. From IRIX 6.1 on,
directories with the suffix 32 or 64, such as *IP19REV32*, contain those for the n32 and the 64-bit
interface. The IRIS GL does not exist for 64-bit programs.

## Storing Commands

<!-- ix FIFO: stores of the libraries; glVertex3f(); store, processor: graphics commands -->
A routine without arguments to check consists of little more than the stores that make up its
command. The FIFO appears at a fixed address in every graphics process, so the routine does not even
have to load a base address. This is **glVertex3f()** in the library for POWER Series, with the
command `v3f` (`u.lo 0F`) and its three data words:

```
sw    a2, 8(sp)
lwc1  $f4, 8(sp)
swc1  $f12, 0x4078(zero)       # v3f: x
swc1  $f14, 0x4000(zero)       # y
jr    ra
swc1  $f4, 0x4000(zero)        # z
```

On an Onyx with R4400 processors, two words fit into one store, and the write gatherer combines the
stores to one transfer on the bus. The number of `v3f` is 0x002 there, and each command has 32 bytes
of addresses:

```
dsll32 v0, v0, 0
or     v0, v0, v1
sd     v0, 0x4040(zero)        # v3f: x, y
jr     ra
swc1   $f14, 0x400c(zero)      # z
```

The R10000 processor sends its stores in blocks that contain no addresses. The number of the command
is a word of its own (see [“R10000 Processors”](04-fcg.md#r10000-processors)):

```
li    at, 2
sw    at, 0x4000(zero)         # v3f
swc1  $f12, 0x4000(zero)       # x
swc1  $f13, 0x4000(zero)       # y
jr    ra
swc1  $f14, 0x4000(zero)       # z
```

<!-- ix three-way transfer: libraries; vector routines -->
On the MP Bus, the vector forms of the routines are faster, because one transfer on the bus carries
the whole vector. On a POWER Series system, they do not load the data into registers at all.
**glVertex3fv()** stores a zero into the trigger page and a halfword to the first and to the last
word of the vector, and the hardware moves the three words from the cache or from memory to the pipe
(see [“Three-Way Transfers”](03-mpg.md#three-way-transfers)). On a Crimson system, the routine loads
the vector and sends it with two doubleword stores (see [“Pseudo Three-Way Transfers on
Crimson”](03-mpg.md#pseudo-three-way-transfers-on-crimson)). This is why a program on a POWER Series
or a Crimson system should pass its vertices by address.

A library routine never looks at the fill level of the FIFO. If the pipe falls behind, the kernel
stops the process in the middle of its stores and continues it later (see [“FIFO Flow
Control”](16-driver.md#fifo-flow-control)).

The device-dependent layer of the X server serves several boards from one process. It keeps the
address of the FIFO in the private data of the screen, and its instructions contain only the offset
of the command.

## IRIS GL

<!-- ix IRIS GL: structure of the library; gl_i_ routines; gl_c_ routines; gl_d_ routines; graphical
     object; window state: IRIS GL -->
Behind each entry point of *libgl.so* are up to three routines. Their names begin with `gl_i_`,
`gl_c_`, and `gl_d_`:

* `gl_i_color()`, for example, sends the command `color` to the pipe. The routines of this kind are
  used in *immediate mode*, that is, if the pipe belongs to the same system and no graphical object
  is being defined.
* `gl_c_color()` stores the call in the graphical object that the program has opened with
  **makeobj()** or **editobj()**. **callobj()** executes the calls one after the other.
* `gl_d_color()` sends the call to the system that has the screen, by means of the DGL.

The entry point looks at two variables and jumps to one of them. Routines that never go into an
object, such as **winopen()** and **getlwidth()**, have a routine that begins with `gl_g_` instead
of the first two.

For each window, the library keeps a copy of the state that the program sets. It serves two
purposes. Routines such as **getlstyle()** and **getlwidth()** answer from the copy and do not have
to wait for the pipe, and when the program returns to a window with **winset()**, the library knows
its configuration. State that only the pipe can know, such as the matrices, the current color and
the position of characters, is read with the queries of [“Queries”](15-contexts.md#queries).

### Opening a Window

<!-- ix winopen(); gconfig(); pixel size: choice by gconfig(); window: opening -->
**winopen()** creates a window through the X server, opens the pipe, and creates a rendering node
for the window (see [“Rendering Nodes and Resources”](16-driver.md#rendering-nodes-and-resources)).
Then the library brings a new context into a known state: it sends the texture registers, the fog
configuration, the pixel modes, the alpha and depth functions, and all other commands whose values
the microcode does not set by itself.

**gconfig()** puts the sizes that the program has asked for, with **RGBsize()**, **zbsize()**,
**mssize()**, **acsize()**, **stensize()**, and similar routines, into a pixel. The number of bits
is given by the video format and by the number of raster memory boards; [“Layout of a
Pixel”](10-image.md#layout-of-a-pixel) describes the possible layouts. If everything together does
not fit, the library reduces some of the sizes. The result is sent with the commands of [“Window
Configuration”](14-commands.md#window-configuration), and the kernel receives the *display mode* of
the window, which tells the XMAPs how to interpret the pixels. The program can read the sizes that
it got with **getgconfig()**.

### Drawing

<!-- ix IRIS GL: composite routines; polf(); rectf(); rpatch(); charstr(); splf(); circles: IRIS GL
     -->
Most routines send exactly one command, whose name and data words are those of the routine. [Table
17-3](#tab-lib-igl) lists those that send more.

<!-- table w=126,* tight -->
<a id="tab-lib-igl"></a>**Table 17-3** IRIS GL Routines That Send Several Commands

| Routines | Commands |
|---|---|
| **pnt()** | `bgnpoint`, `v3f`, `end` |
| **poly()** | `move_f`, then `draw_f` for each vertex and for the closing edge |
| **polf()** | `pmv_f`, `pdr_f` for each vertex, `pclos` |
| **splf()** | As **polf()**, with a `color` before each vertex |
| **rect()**, **sbox()** | `bgnclosedline`, four `v2f`, `end` |
| **rectf()**, **sboxf()** | `bgnpolygon`, four `v2f`, `pclos` |
| **clear()**, **zclear()**, **czclear()** | `clear` with different functions (see [“Clearing, Finishing and Swapping”](14-commands.md#clearing-finishing-and-swapping)) |
| **rcrv()** | `pushmatrix`, `multmatrix`, `move_f`, `curveit`, `popmatrix` |
| **rpatch()** | `pushmatrix`, `multmatrix` twice, `move_f`, `curveit`, and `popmatrix` for each curve |
| **charstr()** | `beginstring`, a `character` for each character, with its bitmap, `endstring` |
| **setpattern()** | `load_pattern` if the pattern has changed, `pattern` |
| **fogvertex()** | `fogdef` or `fogspline`, `fog` |
| **clipplane()** | `userclip_def`, `userclip_enab` |
| **gselect()** | `pick`, `initnames` |
| **pixelmap()** | `initpixelmap`, then `sendpixelmap` for each 32 entries |
| **lrectread()**, **readpixels()**, **readRGB()**, **rectcopy()** | The command of the image, then `feed_cp_from_gef` |

NURBS surfaces go the longest way. The library converts the surface to Bezier patches and sends the
control points of each patch with the evaluator commands. Then it divides the part of the patch that
lies inside the trimming curves into triangle meshes. It sends only the parameters *s* and *t* of
their corners. The Geometry Engines compute the vertices, the normals and the texture coordinates
(see [“Evaluators”](14-commands.md#evaluators)).

Characters are part of the command stream. The microcode has no memory of fonts: each `character`
command contains the bitmap with its size and its offset from the current character position. The
command `endstring` at the end of a string moves the position.

### Capabilities

<!-- ix getgdesc(); capabilities of the graphics; GD_ constants; NBLINKS -->
**getgdesc()** tells a program what the graphics system can do. Most answers are constants of the
library. The size of the screen and `GD_MULTISAMPLE` depend on the video format, and `GD_NSCRNS`,
`GD_SCRNTYPE`, and `GD_TEXTPORT` on the system. For a constant that it does not know, the library
returns -1. [Table 17-4](#tab-lib-getgdesc) lists the constants.

<!-- table w=204,87,* wide tight -->
<a id="tab-lib-getgdesc"></a>**Table 17-4** Answers of **getgdesc()** on RealityEngine

| Constant | Value | Meaning |
|---|---|---|
| `GD_XPMAX`, `GD_YPMAX` | Format | Size of the screen in pixels |
| `GD_XMMAX`, `GD_YMMAX` | 340, 272 | Size of the screen in millimeters |
| `GD_ZMIN`, `GD_ZMAX` | 0x80001000, 0x7F800000 | Range of depth values |
| `GD_BITS_NORM_SNG_RED` to `GD_BITS_NORM_DBL_ALPHA` | 12 | Bits for each color component, in single- and in double-buffered windows |
| `GD_BITS_NORM_SNG_CMODE`, `_DBL_CMODE` | 12 | Bits of a color index |
| `GD_BITS_NORM_SNG_MMAP`, `_DBL_MMAP` | 8 | Bits of a color index in multimap mode |
| `GD_BITS_NORM_ZBUFFER` | 32 | Bits of the depth buffer |
| `GD_BITS_OVER_SNG_CMODE`, `GD_BITS_UNDR_SNG_CMODE` | 8 | Overlay and underlay planes |
| `GD_BITS_PUP_SNG_CMODE`, `GD_BITS_CURSOR` | 2 | Popup and cursor planes |
| `GD_BITS_STENCIL` | 8 | Stencil planes |
| `GD_BITS_ACBUF`, `GD_BITS_ACBUF_HW` | 24 | Bits for each component of the accumulation buffer |
| `GD_CLIPPLANES` | 6 | User clipping planes |
| `GD_NURBS_ORDER`, `GD_TRIMCURVE_ORDER` | 8 | Highest order of NURBS surfaces and trimming curves |
| `GD_NVERTEX_POLY` | 256 | Vertices of a polygon |
| `GD_NBLINKS` | 20 | Color map entries that can blink |
| `GD_TIMERHZ` | 67 | Rate of timer events |
| `GD_MULTISAMPLE` | 0 or 1 | 0 if the video format uses the small pixel size |
| `GD_AFUNCTION`, `GD_AFUNCTION_MODES`, `GD_BLEND`, `GD_BLENDCOLOR`, `GD_CIFRACT`, `GD_DITHER`, `GD_FOGPIXEL`, `GD_FOGVERTEX`, `GD_LIGHTING_ATT2`, `GD_LIGHTING_SPOTLIGHT`, `GD_LIGHTING_TWOSIDE`, `GD_LINESMOOTH_CMODE`, `GD_LINESMOOTH_RGB`, `GD_LOGICOP`, `GD_PNTSMOOTH_CMODE`, `GD_PNTSMOOTH_RGB`, `GD_POLYMODE`, `GD_POLYSMOOTH`, `GD_READSOURCE`, `GD_READSOURCE_ZBUFFER`, `GD_SCRBOX`, `GD_STEREO`, `GD_STEREO_IN_WINDOW`, `GD_SUBPIXEL_LINE`, `GD_SUBPIXEL_PNT`, `GD_SUBPIXEL_POLY`, `GD_TEXTURE`, `GD_TEXTURE_3D`, `GD_TEXTURE_DETAIL`, `GD_TEXTURE_LUT`, `GD_TEXTURE_PERSP`, `GD_TEXTURE_SHARP`, `GD_ZDRAW_GEOM`, `GD_ZDRAW_PIXELS` | 1 | The feature exists |
| `GD_ALPHA_OVERUNDER`, `GD_FRAMEGRABBER`, `GD_MUXPIPES`, `GD_NMMAPS`, `GD_OVERUNDER_SHARED`, `GD_PATSIZE_64`, `GD_PUP_TO_OVERUNDER` | 0 | The feature does not exist |

**dither()** is accepted and has no effect. The frame buffer stores all bits that are computed, and
when the Image Engines reduce the colors of a window to 10 bits for the display, they always dither
them (see [Table 11-2](11-dg2.md#tab-dg2-display)). An environment variable makes **dither()** turn
this last dithering on and off, as it did before IRIX 5.3 (see [“Environment
Variables”](#environment-variables)).

## OpenGL

<!-- ix OpenGL: structure of the library; __glven routines; software renderer; dispatch table,
     OpenGL -->
The library *libGL.so* contains GLX, the part that connects OpenGL to the X Window System. All
routines whose names begin with `gl` are in *libGLcore.so*. It consists of a *common part*, which is
the same for all graphics systems of Silicon Graphics, and a *RealityEngine part*. The common part
keeps the state of a context, checks arguments, manages display lists, and contains a complete
software renderer. Each entry point jumps to a routine through a table that belongs to the current
context. When a context becomes current for a window on a RealityEngine pipe, the RealityEngine part
fills the tables with its own routines. [Figure 17-2](#fig-lib-opengl) shows this structure, and
[Table 17-5](#tab-lib-families) lists the families of routines with their number in IRIX 6.2.

![Figure 17-2](figures/lib-opengl.svg)

<a id="fig-lib-opengl"></a>**Figure 17-2** Structure of the OpenGL Library

<!-- table w=99,50,* tight -->
<a id="tab-lib-families"></a>**Table 17-5** Families of Routines in *libGLcore.so*

| Prefix | Number | Purpose |
|---|---|---|
| `__glim_` | 376 | Execute a routine at once; common part |
| `__gllc_` | 326 | Compile a routine into a display list; common part |
| `__glle_` | 248 | Execute a routine from a display list; common part |
| `__glvenim_` | 357 | Execute a routine at once; RealityEngine |
| `__glvenlc_` | 250 | Compile a routine; RealityEngine |
| `__glvenle_` | 11 | Execute from a display list; RealityEngine |
| `__glvenDrawArrays` | 45 | Draw vertex arrays: one routine for each combination of arrays |

The software renderer draws into GLX pixmaps, which lie in main memory. The library installs it when
a context becomes current for a pixmap. A context for a window never uses it.

### Contexts

<!-- ix rendering context, OpenGL: creation; GL_RENDERER string; renderer string -->
When a context becomes current for the first time, the library reads the description of the pipe
from the driver. The name of the board has to begin with `RE`; otherwise, the library that is
installed does not fit the hardware, and the program ends with a message. The description also
provides the string that **glGetString(GL_RENDERER)** returns. It consists of four parts, as in
`REC/M/2/8`:

* The name of the board: `RE` on POWER Series and SkyWriter, `REC` on Crimson, `REV`, `RET`, or
  `RES` on Onyx.
* The pixel size: `S`, `M`, or `L` for small, medium, and large pixels.
* The number of raster memory boards.
* The size of a texture memory bank in megabytes: 2 with RM4 boards, 8 with RM5 boards.

<!-- ix GL_EXTENSIONS string; extensions, OpenGL -->
[Table 17-6](#tab-lib-extensions) shows the extensions that a context on RealityEngine offers in
each release.

<!-- table w=168,36,36,36,* wide tight -->
<a id="tab-lib-extensions"></a>**Table 17-6** OpenGL Extensions by Release of IRIX

| Extension | 5.3 | 6.2 | 6.5 | Function |
|---|---|---|---|---|
| `GL_EXT_abgr` | • | • | • | Pixels with the components in the order of the IRIS GL |
| `GL_EXT_blend_color` | • | • | • | Constant blending color |
| `GL_EXT_blend_logic_op` | • | • | • | Logical operation in RGB mode |
| `GL_EXT_blend_minmax` | • | • | • | Minimum and maximum |
| `GL_EXT_blend_subtract` | • | • | • | Subtractive blending |
| `GL_EXT_polygon_offset` | • | • | • | Displaced depth values |
| `GL_EXT_texture` | • | • | • | Texel formats by size |
| `GL_EXT_texture3D` | • | • | • | Three-dimensional textures |
| `GL_SGIS_multisample` | • | • | • | Multisample antialiasing |
| `GL_EXT_histogram` | | • | • | Histogram, minimum and maximum of images |
| `GL_EXT_texture_object` | | • | • | Named textures |
| `GL_EXT_vertex_array` | | • | • | Vertex arrays |
| `GL_SGI_color_matrix` | | • | • | Matrix for the colors of images |
| `GL_SGI_texture_color_table` | | • | • | Color table after the texture filter |
| `GL_SGIS_detail_texture` | | • | • | Detail textures |
| `GL_SGIS_sharpen_texture` | | • | • | Sharpened textures |
| `GL_SGIX_tag_sample_buffer` | | • | • | Fast clearing of the sample buffer |
| `GL_SGIS_texture_edge_clamp` | | | • | Clamping to the edge texels |

In IRIX 5.3 and 6.2 the library implements OpenGL 1.0, in IRIX 6.5 version 1.1.

### Vertices and Display Lists

<!-- ix display list: OpenGL; glCallList(); glNewList(); display list: compilation; vertex array -->
The routines for vertices, normals, colors, and texture coordinates send one command each, as
[“Storing Commands”](#storing-commands) shows. On POWER Series systems, a vertex array is drawn with
one three-way transfer for each attribute of a vertex. On Crimson systems, two doubleword stores
take its place.

While a display list is open, the entries of the `__glvenlc_` family are active. They write the
commands into a block of memory instead of the FIFO, each as a word with the number of the command,
followed by its data. [Figure 17-3](#fig-lib-dlist) shows an example. The data has already the
format of the pipe, so that the execution of the list is a mere copy: **glCallList()** sends the
block as plain data words, and the Command Processor finds the commands in the data (see [“In-Band
Commands”](14-commands.md#in-band-commands)). On POWER Series systems, the library uses three-way
transfers of up to 60 words, and on Crimson systems pseudo three-way transfers of up to 64 words. On
Onyx systems, it stores the words.

![Figure 17-3](figures/lib-dlist.svg)

<a id="fig-lib-dlist"></a>**Figure 17-3** A Display List of OpenGL (IRIX 5.3)

In IRIX 5.3, **glBegin()** and **glEnd()** are kept as separate records, and are stored as normal
commands when the list is executed. From IRIX 6.2 on, they are commands of the block like the
others, with a zero as their data word. Routines that the pipe cannot execute by itself, such as
**glTexImage2D()** and **glDrawPixels()**, become records that call the library.

### Images and Textures

<!-- ix glDrawPixels(): library; glTexImage2D(): library; packed pixels: conversion -->
For **glDrawPixels()**, the library translates the format, the type, and the pixel storage modes of
the program into the header of an image command and lets the Command Processor convert the pixels
while they pass through. [“Images”](14-commands.md#images) describes the header. The library stores
the pixels into the FIFO word by word. It leaves images of more than 16,384 words (IRIX 5.3) or of
24,576 words or more (IRIX 6.5) to the driver, which uses input DMA. On Crimson systems, all images
pass through the pseudo three-way page.

Textures need two steps. **glTexImage2D()** copies the texels into memory that belongs to the
library. When a texture that has changed is used for the first time, the library chooses the format
in texture memory, computes the lengths of all levels, and passes a description to the driver. The
driver finds a place for the texture and loads it (see [“Textures”](16-driver.md#textures)). The
library keeps the copy as long as the texture exists, because the texture can be thrown out of
texture memory at any time.

The largest texture that the library accepts has a side of 4,096 texels, as long as level 0 fits
into one bank of the texture memory. `GL_MAX_TEXTURE_SIZE` returns 512, the largest size that is
possible with all formats.†

### Errors

<!-- ix glGetError(); opengl_set_error command; errors: OpenGL -->
Errors are found in two places. The library checks the arguments of most routines, and the Geometry
Engines find others, such as a **glEnd()** without **glBegin()**. Only the first error since the
last call of **glGetError()** may be reported. Therefore, the library sends its own errors to the
pipe with `opengl_set_error` (`u.lo AD`), and the Geometry Engines keep the one that comes first.
**glGetError()** is a query, and has to wait until all commands before it have been executed.

## The X Server

<!-- ix Xsgi; device-dependent layer; re.so module; dyDDX directory; X server: start -->
The X server **Xsgi** consists of a device-independent part and of modules that it loads from
*/usr/lib/X11/dyDDX* when it starts. The driver reports a name for each graphics board, such as
`RE`. In lower case, it is the name of the module that the server loads for the board. The module
draws everything that belongs to the X protocol, and also performs the duties of the board manager:
it sets the window planes and the color maps.

When the module starts, it sends these commands:

1. `x_xinit` with the size of the screen and the pixel size. The microcode initializes the raster
   subsystem and clears the frame buffer.
2. The display modes of the 40 window IDs, through the driver.
3. The 42 display IDs of the XMAPs, with `x_setcmap`.
4. The cursor and the color maps.
5. The display and clip IDs of the whole screen, with `x_wid`.
6. The first graphics context, with `x_load_gc`, and the background of the root window.

### Graphics Contexts

<!-- ix graphics context: cache; GC cache; stipple cache; ValidateGC -->
An X client draws with a graphics context (GC) that can change with each request. Instead of sending
its 26 words each time, the module keeps copies of 256 GCs and 152 stipple patterns in the Geometry
Engines. [Figure 17-4](#fig-lib-gc) shows how a request uses them.

![Figure 17-4](figures/lib-gc.svg)

<a id="fig-lib-gc"></a>**Figure 17-4** A Drawing Request and the Cache of Graphics Contexts

The device-independent part calls the module's *validate* function when a GC is used after a change,
or with another window. The module then collects everything the microcode needs: the colors, the
logical operation, the plane mask in the layout of a pixel, the position of the window, the clipping
rectangle, and the origin of the pattern. It loads the result into the slot of the GC. If the GC has
no slot, it takes the one that was used least recently. A drawing function only selects the slot,
and sends nothing at all if it is still selected.

A slot has one clipping rectangle. If the visible part of a window consists of several rectangles,
the slot gets the whole screen, and the module clips in software: fills are cut into boxes, and text
and lines are sent once for each rectangle, between two `x_cliprect` commands.

### Drawing Functions

<!-- ix X server: drawing functions; text: terminal fonts; CopyArea; PutImage; GetImage; arcs, X -->
[Table 17-7](#tab-lib-xdraw) lists the functions of the module with the commands that they send
after the GC has been selected.

<!-- table w=126,150,* wide tight -->
<a id="tab-lib-xdraw"></a>**Table 17-7** Drawing Functions of the X Server

| X Request | Functions | Commands |
|---|---|---|
| **XFillRectangle()** | `venPolyFillRectSolid`, `venDrawSolidRects` | `x_fillrect4`, `x_fillrect` if one clipping rectangle suffices; otherwise `x_fillbox4`, `x_fillbox` |
| The same, stippled or tiled | `venPolyFillRectStippledC`, `venPolyFillRectTiledC` | `x_select_stipple`, then the same; for a tile with several colors, a pass for each plane, with `x_misc` |
| Window background and border | `venPaintWindowBackground`, `venPaintWindowBorder` (IRIX 5.3); `venDrawSolidRects`, `venTileRects` (later releases) | `x_fillbox4`, `x_fillbox`; a pattern is drawn once, and then doubled with `rectcopy_p` until it fills the window |
| **XFillPolygon()**, wide lines | `venFillSpansSolid`, `venFillSpansStippledC` | `x_fillspan4`, `x_fillspan`; the device-independent part computes the spans |
| **XDrawLine()**, width 0 | `venLineSS`, `venSegmentSS` | `x_segment` for sloping lines, `x_fillbox` for horizontal and vertical ones, `x_point` for the last point |
| **XDrawPoints()** | `venPolyPoint` | `x_point8`, `x_point`; `x_ppoint8` for relative coordinates |
| **XFillArc()** | `venPolyFillArc` | Circles of up to 32 pixels: `x_circlepat`, `x_circle`; all others as spans |
| **XDrawImageString()** | `venImageGlyphBltTE8` and others | Terminal fonts: `x_text_init`, `x_imagetext`; other fonts: `x_glyph_init`, `x_glyph_backrect`, `x_glyph`, `x_glyph_end` |
| **XDrawString()** | `venPolyGlyphBltSolidTE8` and others | The same with `x_polytext`, or without `x_glyph_backrect` |
| **XCopyArea()** | `venCopyRect` | `pixmode`, `x_pixels_init`, `rectcopy_p`, `feed_cp_from_gef` |
| **XPutImage()** | `venDrawImage`, `venDrawMonoImage` | `pixmode`, `x_pixels_init`, `lrectwrite_p`; for bitmaps `x_monoimage_init`, `x_drawmonoimage` |
| **XGetImage()** | `venReadImage` | `pixmode`, `x_pixels_init`, `lrectread_p`, `feed_cp_from_gef` |

A terminal font is one whose characters have all the same size and lie completely in their boxes.
The module has functions for widths up to 6, 8, 10, 16 and 32 pixels. The width determines how many
characters fit into a data word.

A move of a window copies all bits of the color buffer, not only those that the window displays. For
this copy, the module selects a visual that includes every color plane. In a double-buffered window,
it copies both buffers.

### Windows and Planes

<!-- ix clip ID: X server; display ID: X server; overlay planes: visuals; underlay planes: X server;
     visual -->
When the arrangement of the windows changes, the device-independent part computes the visible part
of every window. The module then writes the *display ID* of each window that got visible, box by
box, into the window planes. Each visible window of a GL program also gets a *clip ID*. There are 63
for the normal planes, 15 for the overlay planes, and 7 for the underlay planes. If none is left,
the module takes one from another window. The microcode compares the IDs only if the window is
partly covered; otherwise the scissor suffices (see [“Windows”](15-contexts.md#windows)).

A display ID stands for a pixel format and a color map. [Table 17-8](#tab-lib-visuals) shows the
kinds of visuals from which the server builds its list. The overlay visuals, PseudoColor with 12
bits, and TrueColor with 24 bits exist with single and with double buffering, the last two also with
stereo buffers. All others have a single buffer. The list is the same for every video format.

<!-- table w=96,78,* tight -->
<a id="tab-lib-visuals"></a>**Table 17-8** Kinds of Visuals

| Planes | Depth | Use |
|---|---|---|
| Normal | 8 bits | PseudoColor and the other classes; the default |
| Normal | 12 bits | All classes; OpenGL uses PseudoColor |
| Normal | 24 bits | TrueColor, DirectColor; OpenGL uses TrueColor |
| Overlay | 2, 4, or 8 bits | PseudoColor; with pixel value 0 transparent, or without a transparent value |
| Underlay | 2, 4, or 8 bits | PseudoColor; not for OpenGL |
| Popup | 2 bits | Menus of the window manager; pixel value 0 is transparent |

The module sets the property `SERVER_OVERLAY_VISUALS` of the root window. It lists all visuals
outside the normal planes, and those with a transparent value, each with its layer: 2 for the popup
planes, 1 for the overlay planes, 0 for the normal planes, and -1 for the underlay planes.

<!-- ix multisampling: visuals; GLX visuals; glxinfo -->
The list of GLX visuals depends on the pixel size, because the samples have to fit into the pixel.
With small pixels, there are no multisample visuals at all. With medium pixels, a visual can have 4
or 8 samples, and with large pixels 4, 8 or 16. The program **glxinfo** prints the list.

### Color Maps

<!-- ix color map: X server; InstallColormap; gamma: X server -->
RealityEngine can show several color maps at the same time, one for each display ID. The module
divides the color map of the display generator into sections: six with 256 colors, three with 4,096
colors, and one each for the overlay, the underlay and the popup planes. A color map gets a section
when it is installed. If all sections of its size are in use, it takes the one whose map was
installed the longest time ago. Windows with different maps can therefore have correct colors side
by side. A DirectColor map of 24 bits goes into the alternate gamma table, through the driver.

`venStoreColors` sends the entries that changed, between `x_bgncmap` and `x_endcmap`. The microcode
puts them on the HLIST of the display generator, which carries out a few words in each horizontal
blanking interval (see [“Display Lists”](11-dg2.md#display-lists)). When a window gets another color
map or another mode, `venChangeDIDCmap` changes the entry of its display ID with `x_setcmap`; the
pixels of the window remain as they are.

The gamma table is not part of a color map. The server's option **-gamma** and the program **gamma**
load it through the driver (see [Chapter 11, “The Display Generator”](11-dg2.md)).

### Reading the Screen

<!-- ix screen capture; venReadDisplay function; ReadDisplay extension -->
**XGetImage()** returns the planes of one window. A program that wants to capture the screen, as it
appears on the monitor, uses the ReadDisplay extension. For this request, the function
`venReadDisplay` reads the complete words of each pixel: the window planes, the overlay and the
popup planes, and the colors. It then combines them in software in the same way as the display
generator does.

## Several Pipes

<!-- ix multiple pipes: X server; Xinerama; genlock: several pipes; screen, X; GANGDRAW -->
A system with several pipes has one X server, which manages one X screen for each pipe. Screen 0
belongs to the first pipe. A program chooses the pipe with the name of its display: `:0.1` is the
second screen. The options **-hw** and **-stacked** of the server tell it how the monitors are
arranged, so that the pointer can move from one to the next.

A window cannot be moved to another screen, and a library draws only through the pipe of its window.
If a program uses several pipes, it opens a window on each of them, usually from a separate process
for each pipe.

With the option **+xinerama**, the X server of IRIX 6.5 joins all screens into one. X clients can
then use windows that cover several monitors. The GL libraries still draw through the first pipe
only. A program that runs with the environment variable `XINERAMA_AWARE` set to 1 sees the screens
of the pipes as without the option, and can open a window on each of them.

<!-- ix halfword, three-way: second pipe -->
On a POWER Series system with two pipes, the halfword that starts a three-way transfer contains a
bit that selects the pipe (0x40). The libraries read it from the data of the window. On Onyx, each
pipe has its own addresses, and the kernel maps the right ones.

To present the images of all pipes at the same moment, two things are necessary:

* The display generators must run in step. The first supplies its sync signal, and the others lock
  to it with **setmon -g** (see [Chapter 12, “Video Formats”](12-video.md)).
* The buffers must be swapped at the same vertical retrace. The display generator boards are
  connected by the *swap ready* line, and the programs swap with **mswapbuffers(NORMALDRAW |
  GANGDRAW)**. SkyWriter systems do not have this mode.

## Environment Variables

<!-- ix environment variables; RE_FOG_MODE variable; GL_GRROOT variable; VENICE_BUFFERS variable;
     VENICE_GL_PIPE_TRAP variable; GLDEBUG variable -->
[Table 17-9](#tab-lib-env) lists variables that the libraries and the X server read. They are meant
for tests and for finding errors. Programs should not depend on them.

<!-- table w=126,60,* wide tight -->
<a id="tab-lib-env"></a>**Table 17-9** Environment Variables

| Variable | Read By | Effect |
|---|---|---|
| `GL_GRROOT` | IRIS GL | A directory that is put before */usr/gfx/ucode* in the names of files |
| `GLRES` | IRIS GL | X resources, added to those of the program |
| `RE_ENABLE_DITHERCMD` | IRIS GL | **dither()** turns the dithering of the window on the display on and off |
| `RE_FOG_MODE` | IRIS GL; OpenGL (IRIX 6) | Selects another method for fog (`fogconfig`, `u.hi 04`): 1, 0xDEAD, or 0xDEED. The method 0xDEAD needs the second revision of the IB chip |
| `VENICE_BUFFERS` | IRIS GL | **gconfig()** prints the sizes and places of the buffers in the pixel |
| `VENICE_GL_PIPE_TRAP` | IRIS GL | Name of a file. The library catches the faults of stores to the addresses of the pipe, and writes the commands and data words to the file |
| `DGLSERVER`, `DGLTYPE`, `DGLBUFSIZE`, `DGLDEBUG` | IRIS GL | For remote rendering: the server, the transport (`DGLLOCAL`, `DGLTSOCKET`, or `DGL4DDN`), the size of the buffer, and the level of messages |
| `GLDEBUG` | OpenGL | Prints the sizes of the context's structures and the configuration of each window |
| `GLERRORABORT` | OpenGL | An error that the library finds ends the program with **abort()** |
| `GLFORCEDIRECT` | OpenGL | `y` makes every context direct, and `n` makes it indirect, whatever the program asks for |
| `GLALLOWREMOTE` | OpenGL | With `n`, a program that gets an indirect context ends with a message |
| `GLFORCEVISUALS` | OpenGL, 6.5 | Name of a file with a list of visuals that replaces that of the server† |
| `GLFORCEZBITS` | OpenGL | Number of bits of the depth buffer in the software renderer |
| `GLVENICE_SIMULATE` | OpenGL | Connects to no pipe, catches the faults of the stores, and prints the commands and data words that a program sends |
| `DYNAMICDDXDIR` | X server | Directory of the device-dependent modules, in place of */usr/lib/X11/dyDDX*. The option **-ddxdir** of the server has priority |
| `VEN_X_LIMIT_MAIN_CID`, `VEN_X_LIMIT_OVERLAY_CID` | X server | Number of clip IDs that the server uses, 1 to 64 and 1 to 15 |
| `VEN_X_LIMIT_MAIN_DID`, `VEN_X_LIMIT_OVERLAY_DID` | X server | Number of display IDs that the server uses, 13 to 32 and 3 to 8 |
| `VEN_X_NO_PRIMED_CMAP` | X server | Color maps of 12 bits are not loaded in advance† |
