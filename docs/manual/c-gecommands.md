# Appendix C. Geometry Engine Commands

<!-- ix Geometry Engine: commands; command: Geometry Engine; gecmds.h -->
This appendix lists the commands that the Command Processor can put into the packets for the
Geometry Engines. It contains these sections:

* [“How to Read the Tables”](#how-to-read-the-tables)
* [“Contexts and Messages”](#contexts-and-messages)
* [“Matrices and Lighting”](#matrices-and-lighting)
* [“Raster State”](#raster-state)
* [“Vertices”](#vertices)
* [“Other Primitives”](#other-primitives)
* [“Textures”](#textures)
* [“Pixels”](#pixels)
* [“Queries”](#queries)
* [“The X Window System”](#the-x-window-system)
* [“Cursor, Gamma, and Text”](#cursor-gamma-and-text)
* [“OpenGL State”](#opengl-state)
* [“Diagnostics”](#diagnostics)

[Chapter 6, “The Geometry Engines”](06-ge.md) explains how the microcode reads and dispatches the
commands, and [Chapter 7, “The GEF”](07-gef.md) explains packets and the purpose of the word ENDPKT.

## How to Read the Tables

A command number is the offset of an entry in the dispatch table of the Geometry Engine microcode,
so that all numbers are multiples of four. The numbers come from the file *gecmds.h*. A script
assigns them in the order of the file. When a command is inserted, all commands after it get new
numbers, and both microcodes have to be built again. The numbers in this appendix are those of IRIX
5.3. Later releases differ in the numbers from 0x68C on. They lack the three commands for the
exchange of textures, and have six others.

The names begin with `GE_`, which the tables leave out. The columns have the following meanings:

* *To* tells whether the Command Processor sends the packet to one Geometry Engine or to all of
  them. A dash means that the microcode of IRIX 5.3 does not send the command.
* *ENDPKT* is the category that is explained in [Table 7-7](07-gef.md#tab-gef-endpkt). A dash means
  that *gecmds.h* does not state it. Where the microcode does not do what that file says, the tables
  follow the microcode.
* *Function* tells what the command does, or which GL function it carries out. A name in bold is an
  IRIS GL function if it does not begin with **gl**.

## Contexts and Messages

<!-- ix graphics context: Geometry Engine commands -->
[Table C-1](#tab-gecmd-context) lists the commands that serve the kernel. [Chapter 15, “Graphics
Contexts, Feedback, and Queries”](15-contexts.md) describes how they work together.

<!-- table w=45,156,30,45,* wide tight -->
<a id="tab-gecmd-context"></a>**Table C-1** Commands for Contexts, Messages, and Synchronization

| Number | Name | To | ENDPKT | Function |
|---|---|---|---|---|
| 0x000 | `INIT_GE` | All | Yes | Sets up the variables after the microcode has been loaded |
| 0x004 | `INIT_CONTEXT` | All | No | Gives a new context its default state |
| 0x008 | `SWITCH_CONTEXT` | All | No | Selects the bank of another context |
| 0x00C | `DEACT_GE_CONTEXT` | One | No | Begins to save the state of a process that loses the pipe |
| 0x010 | `DEACT_CP_CONTEXT_32` | One | No | Passes the state of the Command Processor to the host, 32 words at a time |
| 0x014 | `DEACT_CP_CONTEXT` | One | No | The same for the last words |
| 0x018 | `DEACT_FIFO_CONTEXT_32` | One | No | Passes the words left in the FIFO to the host, 32 words at a time |
| 0x01C | `DEACT_FIFO_CONTEXT` | One | Yes | The same for the last words |
| 0x020 | `ACT_CONTEXT` | All | Extra | Sends the raster registers that belong to the context |
| 0x024 | `ACT_CURRENT_CONTEXT` | One | No | Receives 32 words of an open primitive, or the position in an open buffer, which `DEACT_GE_CONTEXT` has saved |
| 0x028 | `STORE_CONTEXT` | One | Yes | Sends the bank of the current context to main memory |
| 0x02C | `LOAD_CONTEXT` | All | No | Receives 32 words for the bank |
| 0x030 | `END_ACTIVATE` | – | No | Without effect; later releases report the end of an activation to the kernel |
| 0x034 | `GEF_INTR` | One | Yes | Sends an interrupt to the host |
| 0x038 | `KCOMM_SETUP` | All | No | Sets address, size and interrupt vector of the buffer for messages to the kernel |
| 0x03C | `RDATA_SETUP` | All | No | Sets the page list of the buffer for answers |
| 0x040 | `KLIGHT_SETUP` | All | No | Sets the page list for the kernel context |
| 0x044 | `LIGHT_SETUP` | All | No | Sets the page list for the light context |
| 0x050 | `START_PICKFEED` | All | Extra | Opens a buffer for feedback, selection or a large read |
| 0x054 | `FINISH_PICKFEED` | All | Extra | Closes the buffer and tells the kernel |
| 0x400 | `SETSCREENSIZE` | All | – | Sets the size of the screen |
| 0x404 | `VALIDATECLIP` | All | – | Receives position, size and pieces of the window |
| 0x4CC | `DISPMODE` | One | – | Changes the entry of a window in the display ID tables |
| 0x4D0 | `RETRACE_SEQID` | One | – | Writes the sequence number of a swap to the host interface |
| 0x4D4 | `FINISH` | One | – | Tells the host that everything before it is done (**finish()**, **glFinish()**) |
| 0x4DC | `CHECKPIPESYNC` | All | Yes | Sends an ENDPKT and nothing else |
| 0x4E0 | `CHECKPIPESYNC16` | All | Yes | Same |
| 0x500 | `PAGE` | All | – | Adds a page to a list for the paged heap |
| 0x504 | `PAGEKEY` | All | – | Maps, unmaps or stores the pages of the list |
| 0x508 | `PAGELOAD` | All | – | Fills pages with data from the host |
| 0x620 | `START_STATS` | All | Active | Begins to count statistics |
| 0x50C | `STATS` | All | – | Reports the statistics |
| 0x510 | `GET_GRAPHICS_INFO` | One | – | Reports the configuration of the pipe |
| 0x408 | `HUSH_HUSH` | All | – | Sets variables of the microcode that have no command of their own |

## Matrices and Lighting

[Table C-2](#tab-gecmd-geometry) lists the commands that change the state of the geometry
calculations.

<!-- table w=45,156,30,45,* wide tight -->
<a id="tab-gecmd-geometry"></a>**Table C-2** Commands for Matrices, Clipping, Lighting, and Fog

| Number | Name | To | ENDPKT | Function |
|---|---|---|---|---|
| 0x084 | `MMODE` | All | No | Selects the matrix that later commands change (**mmode()**, **glMatrixMode()**) |
| 0x088 | `NMODE` | All | No | Tells how to treat normals (**nmode()**) |
| 0x08C | `MULTMATRIX` | All | Maybe | Multiplies the current matrix |
| 0x090 | `LOADMATRIX` | All | Maybe | Replaces the current matrix |
| 0x094 | `PUSHMATRIX` | All | No | Saves the current matrix on the stack |
| 0x098 | `POPMATRIX` | All | No | Restores the matrix from the stack |
| 0x09C | `ROTATEX` | All | Maybe | Rotates about the x, y or z axis |
| 0x0A0 | `ROTATEY` | All | Maybe | Same |
| 0x0A4 | `ROTATEZ` | All | Maybe | Same |
| 0x0A8 | `SCALE` | All | Maybe | Scales |
| 0x0AC | `TRANSLATE` | All | Maybe | Moves |
| 0x0B0 | `VIEWPORT` | All | Active | Sets the viewport (**viewport()**, **lsetdepth()**) |
| 0x0B4 | `USERCLIP_DEF` | All | No | Defines a clipping plane (**clipplane()**, **glClipPlane()**) |
| 0x0B8 | `USERCLIP_ENAB` | All | No | Enables or disables a clipping plane |
| 0x0BC | `TEXGEN_DEF` | All | – | Defines the generation of a texture coordinate (**texgen()**) |
| 0x0C0 | `TEXGEN_ENAB` | All | – | Enables or disables it |
| 0x05C | `LIGHTING` | All | No | Turns lighting on or off |
| 0x060 | `RGB_MATERIAL` | All | No | Binds a material in RGB mode |
| 0x064 | `CI_MATERIAL` | All | No | Binds a material in color map mode |
| 0x068 | `RGB_BACKMATERIAL` | All | No | Same, for the back side of polygons |
| 0x06C | `CI_BACKMATERIAL` | All | No | Same |
| 0x070 | `UNBIND_BACKMATERIAL` | All | No | Uses the front material for both sides |
| 0x074 | `LIGHT` | All | No | Binds a light source |
| 0x078 | `UNBIND_LIGHT` | All | No | Turns a light source off |
| 0x07C | `LMODEL` | All | No | Binds a lighting model |
| 0x080 | `LMCOLOR` | All | – | Lets the color of a vertex change the material (**lmcolor()**) |
| 0x0F4 | `FOG` | All | – | Turns fog on or off |
| 0x0F8 | `FOGDEF` | All | – | Defines the fog function (**fogvertex()**) |
| 0x0FC | `FOGSPLINE` | All | – | Defines a fog function by a curve |
| 0x100 | `FOGCONFIG` | All | – | Selects how fog and depth values share the depth bits |
| 0x0EC | `DEPTHCUE` | All | – | Turns depth-cueing on or off |
| 0x0F0 | `RGBRANGE` | All | – | Sets the colors for depth-cueing (**lRGBrange()**) |
| 0x0C8 | `COLORMODE` | All | – | Selects RGB or color map mode |
| 0x0CC | `FACE` | All | – | Selects the sides of polygons to be drawn (**backface()**, **frontface()**) |
| 0x0D0 | `CONCAVE` | All | – | Announces concave polygons (**concave()**) |
| 0x0D4 | `SUBPIXEL` | All | – | Selects positions with fractions of a pixel (**subpixel()**) |
| 0x0D8 | `SHADEMODEL` | All | – | Selects flat or smooth shading |
| 0x0DC | `POLYMODE` | All | – | Selects filled polygons, outlines or points (**polymode()**) |

## Raster State

<!-- ix Triangle Bus: state commands -->
The commands in [Table C-3](#tab-gecmd-raster) change registers of the raster memory boards. Most of
them store the new state in the bank of the context, combine it with other state, and send the
registers that depend on it. The commands `STORE_PGS_REG` and `SEND_PGS_REG` load a raster register
directly.

<!-- table w=45,156,30,45,* wide tight -->
<a id="tab-gecmd-raster"></a>**Table C-3** Commands for the State of the Raster Memory Boards

| Number | Name | To | ENDPKT | Function |
|---|---|---|---|---|
| 0x118 | `SCRMASK` | All | – | Sets the scissor rectangle (**scrmask()**) |
| 0x120 | `ZFUNCTION` | All | – | Sets the function of the depth test |
| 0x124 | `ZBUFFER` | All | – | Turns the depth test on or off |
| 0x128 | `ILDRAW` | All | – | Selects a hidden buffer for drawing (**ildraw()**) |
| 0x130 | `BUFCONFIG` | All | – | Selects the buffers for drawing (**frontbuffer()**, **backbuffer()** and others) |
| 0x134 | `MSPNTSHAPE` | All | – | Selects round or square points for multisampling |
| 0x104 | `LINEWIDTH` | All | – | Sets the width of lines |
| 0x108 | `PNTWIDTH` | All | – | Sets the size of points |
| 0x10C | `RESETLS` | All | – | Restarts the line stipple at each segment (**resetls()**) |
| 0x110 | `LINESMOOTH` | All | – | Turns antialiasing on or off |
| 0x114 | `PNTSMOOTH` | All | – | Same |
| 0x11C | `POLYSMOOTH` | All | – | Same |
| 0x1D0 | `WRITEMASK` | All | – | Sets the write mask for color (**writemask()**) |
| 0x1D4 | `WMPACK` | All | – | Sets the write mask for RGB components (**wmpack()**) |
| 0x1D8 | `ZWRITEMASK` | All | – | Sets the write mask for depth |
| 0x270 | `SWRITEMASK` | All | – | Sets the write mask for the stencil |
| 0x1DC | `CLEAR` | One | – | Clears the buffers that the mask of the command names (**clear()**, **czclear()**) |
| 0x1E0 | `LOADBANKS` | All | – | Receives the base addresses of the buffers of the window |
| 0x1E4 | `ACBUF` | One | – | Transfers between color buffer and accumulation buffer (**acbuf()**) |
| 0x274 | `ACBUFSIZE` | All | – | Sets the size of the accumulation buffer |
| 0x1E8 | `AUXPLANES` | All | – | Selects the overlay, underlay or popup planes |
| 0x1FC | `STORE_PGS_REG` | All | – | Stores a value for a raster register |
| 0x200 | `STORE_PGS_REG_FIELD` | All | – | Stores a field of a raster register |
| 0x204 | `SEND_PGS_REG` | One | – | Sends the stored value of a raster register |
| 0x208 | `SEND_PGS_REG_NS` | One | – | Sends a value without storing it |
| 0x248 | `BLENDFUNCTION` | All | – | Sets the blending function (**blendfunction()**) |
| 0x24C | `BLENDCOLOR` | All | – | Sets the constant blending color (**blendcolor()**) |
| 0x250 | `LOGICOP` | All | – | Sets the logical operation |
| 0x260 | `AFUNCTION` | All | – | Sets the alpha test (**afunction()**) |
| 0x264 | `MULTISAMPLE` | All | – | Turns multisampling on or off |
| 0x268 | `MULTISAMPLE_PATTERN` | All | – | Selects the sample pattern of a pass (**mspattern()**) |
| 0x26C | `STENCIL` | All | – | Sets the stencil test (**stencil()**) |
| 0x278 | `LSTIPPLE` | All | – | Sets the line stipple |
| 0x27C | `LSREPEAT` | All | – | Sets the repeat factor of the line stipple |
| 0x280 | `DISPLACEPIXEL` | All | – | Sets the depth offset for polygons (**displacepolygon()**) |
| 0x3E4 | `PATTERN` | All | – | Turns the polygon stipple on or off |
| 0x3E8 | `LOAD_PATTERN` | All | – | Loads a polygon stipple |

## Vertices

<!-- ix vertex: Geometry Engine commands; evaluator: Geometry Engine commands -->
Each vertex of a primitive has a packet of its own, which goes to one Geometry Engine and does not
send an ENDPKT. The command tells the place of the vertex in the primitive. [Table
C-4](#tab-gecmd-vertex) lists these commands. Most of them exist in three versions. The first takes
the coordinates from the packet. The version with the prefix `EVAL_` takes the two parameters of a
surface and evaluates the coordinates, and the version with the prefix `EVAL1_` takes the parameter
of a curve.

<!-- table w=129,48,48,48,* wide tight -->
<a id="tab-gecmd-vertex"></a>**Table C-4** Vertex Commands

| Name | Number | EVAL_ | EVAL1_ | Meaning of the Vertex |
|---|---|---|---|---|
| `VERTEX_POINT` | 0x13C | 0x5E8 | 0x64C | Point |
| `VERTEX_LINE` | 0x144 | 0x148 | 0x62C | Vertex of a line strip or loop |
| `VERTEX_CLOSE` | 0x154 | 0x5F0 | 0x654 | First vertex again, to close a loop |
| `VERTEX_ODD_LINES` | 0x5F4 | 0x5FC | 0x658 | First vertex of a separate line |
| `VERTEX_EVEN_LINES` | 0x5F8 | 0x600 | 0x65C | Second vertex of a separate line |
| `VERTEX_1_POLYGON` | 0x6B0 | 0x6B4 | 0x6B8 | First vertex of a polygon |
| `VERTEX_POLYGON` | 0x168 | 0x5EC | 0x650 | Another vertex of a polygon |
| `VERTEX1_BGNTMESH` | 0x170 | 0x17C | – | First vertex of a triangle strip |
| `VERTEX2_BGNTMESH` | 0x174 | 0x180 | – | Second vertex of a triangle strip |
| `VERTEX_TMESH` | 0x178 | 0x184 | – | Another vertex of a triangle strip |
| `VERTEX_BGNQSTRIP` | 0x190 | – | – | First vertex of a quadrilateral strip; not sent, `VERTEX_ODD_QSTRIP` takes its place |
| `VERTEX_ODD_QSTRIP` | 0x194 | 0x5E0 | 0x644 | Odd vertex of a quadrilateral strip |
| `VERTEX_EVEN_QSTRIP` | 0x198 | 0x5E4 | 0x648 | Even vertex of a quadrilateral strip |
| `VERTEX_TRIFAN` | 0x5B8 | 0x5BC | 0x630 | Vertex of a triangle fan |
| `VERTEX_TRIS_M1` | 0x5C4 | 0x5C8 | 0x634 | First vertex of a separate triangle |
| `VERTEX_TRIS_M2` | 0x610 | 0x614 | 0x638 | Second vertex of a separate triangle |
| `VERTEX_TRIS_M3` | 0x618 | 0x61C | 0x63C | Third vertex of a separate triangle |
| `VERTEX_QUADS` | 0x5D4 | 0x5D8 | 0x640 | Vertex of a separate quadrilateral |

[Table C-5](#tab-gecmd-end) lists the commands that end primitives. All of them send an ENDPKT but
`SWAPTMESH` and `CLEAR_VERTEX_LIST`, which do not end a packet group.

<!-- table w=45,156,30,45,* wide tight -->
<a id="tab-gecmd-end"></a>**Table C-5** Commands That End Primitives

| Number | Name | To | ENDPKT | Function |
|---|---|---|---|---|
| 0x138 | `ENDPOINT` | Both | – | Ends a group of points |
| 0x140 | `ENDLINE` | One | – | Ends a group of line segments |
| 0x14C | `ENDCLOSEDLINE` | One | – | Ends a loop |
| 0x150 | `ENDLINE_CLOSE` | – | – | Ends a loop with its first vertex |
| 0x604 | `END_LINES` | One | Yes | Ends a group of separate lines |
| 0x158 | `ENDPOLYGON` | One | – | Ends a polygon that fits in one packet group |
| 0x15C | `ENDPOLYGON_START` | One | – | Ends the first, a middle or the last part of a long polygon |
| 0x160 | `ENDPOLYGON_MID` | One | – | Same |
| 0x164 | `ENDPOLYGON_END` | One | – | Same |
| 0x16C | `ENDTMESH` | One | – | Ends a group of a triangle strip |
| 0x188 | `SWAPTMESH` | One | No | Exchanges the last two vertices of a triangle strip (**swaptmesh()**) |
| 0x18C | `ENDQSTRIP` | One | – | Ends a group of a quadrilateral strip |
| 0x5C0 | `END_TRIFAN` | One | Yes | Ends a group of a triangle fan |
| 0x5CC | `END_TRIS` | One | Yes | Ends a group of separate triangles |
| 0x5DC | `END_QUADS` | One | Yes | Ends a group of separate quadrilaterals |
| 0x19C | `CLEAR_VERTEX_LIST` | One | No | Forgets the vertices that have been collected |

## Other Primitives

[Table C-6](#tab-gecmd-prims) lists the commands for curves and surfaces, for the older drawing
functions of IRIS GL, and for spheres.

<!-- table w=45,156,30,45,* wide tight -->
<a id="tab-gecmd-prims"></a>**Table C-6** Commands for Curves, Surfaces, Spheres, and Single Primitives

| Number | Name | To | ENDPKT | Function |
|---|---|---|---|---|
| 0x0C4 | `CURVEIT` | All | – | Draws a curve by iterating a matrix (**curveit()**) |
| 0x1A0 | `SETUP_EVALUATOR2` | All | No | Sets up an evaluator with two parameters, or with one |
| 0x624 | `SETUP_EVALUATOR1` | All | No | Same |
| 0x1A4 | `EVAL_DATA` | All | No | Receives control points |
| 0x628 | `DISABLE_EVALUATOR` | All | No | Turns an evaluator off |
| 0x1A8 | `SURFEND` | All | No | Ends a surface |
| 0x1AC | `SURFSTRIP` | One | No | Without effect: prints that the command no longer exists |
| 0x1B0 | `MOVE` | All | No | Sets the graphics position, absolute or relative (**move()**, **rmv()**) |
| 0x1B8 | `RMOVE` | All | No | Same |
| 0x1B4 | `DRAW` | All | Active | Draws a line from the graphics position (**draw()**, **rdr()**) |
| 0x1BC | `RDRAW` | All | Active | Same |
| 0x1C0 | `PMVDR` | All | No | Adds a vertex to a polygon (**pmv()**, **pdr()**, **rpmv()**, **rpdr()**) |
| 0x1C4 | `RPMVDR` | All | No | Same |
| 0x1C8 | `PCLOS` | One | Yes | Closes the polygon (**pclos()**) |
| 0x254 | `FASTSPHERE_MODE` | All | – | Prepares or ends the drawing of spheres |
| 0x258 | `FASTSPHERE_COLOR` | All | – | Sets the color of the spheres |
| 0x25C | `FASTSPHERE_DATA` | One | – | Draws spheres from their centers and radii |

## Textures

[Table C-7](#tab-gecmd-texture) lists the commands that define and load textures.

<!-- table w=45,156,30,45,* wide tight -->
<a id="tab-gecmd-texture"></a>**Table C-7** Texture Commands

| Number | Name | To | ENDPKT | Function |
|---|---|---|---|---|
| 0x20C | `TEXTURING` | All | – | Turns on texturing and loads the registers of a texture |
| 0x210 | `TEXTURING_OFF` | All | – | Turns off texturing |
| 0x214 | `STARTTEXLOAD` | All | – | Begins to load a texture image |
| 0x218 | `TEXELDATA` | Both | – | Contains texels |
| 0x21C | `ENDTEXELDATA` | All | – | Ends the image |
| 0x220 | `FRAMEBUFFER_TEXLOAD` | All | – | Loads a texture from the frame buffer |
| 0x224 | `NOCOPY_TEXLOAD` | All | – | Prepares a load that needs no conversion of the texels |
| 0x228 | `FAST64x64_SUBTEXLOAD` | All | – | Loads a block of 64 × 64 texels |
| 0x22C | `FAST64x64_SUBTEXLOAD_ABGR` | All | – | Same |
| 0x230 | `XLATETABLEENTRIES` | All | – | Receives 32 entries of the texture lookup table |
| 0x234 | `SENDXLATETABLE` | All | – | Sends the table to the raster memory boards |
| 0x238 | `BICUBICTABLEENTRIESONE` | All | – | Receives 32 coefficients of a bicubic filter |
| 0x23C | `BICUBICTABLEENTRIESTWO` | All | – | Same |
| 0x240 | `SENDBICUBICTABLEONE` | One | – | Sends the coefficients to the raster memory boards |
| 0x244 | `SENDBICUBICTABLETWO` | One | – | Same |
| 0x68C | `SAVE_TEXTURE_BUMP_SIZE` | – | No | Without effect in IRIX 5.3, and removed from later releases |
| 0x690 | `SAVE_TEXTURE_BUMP_IMAGE` | – | No | Same |
| 0x694 | `STOP_TEXTURE_BUMP` | – | No | Same |
| 0x6A8 | `GPI_TEX` | All | – | Prepares a load of texels from a video option board |

## Pixels

[Table C-8](#tab-gecmd-pixels) lists the commands for drawing, reading, copying and processing
rectangles of pixels.

<!-- table w=45,156,30,45,* wide tight -->
<a id="tab-gecmd-pixels"></a>**Table C-8** Pixel Commands

| Number | Name | To | ENDPKT | Function |
|---|---|---|---|---|
| 0x284 | `RECTWRITE` | All | – | Sets up **rectwrite()** |
| 0x288 | `LRECTWRITE` | All | – | Sets up **lrectwrite()** and **glDrawPixels()** |
| 0x28C | `PIXELWRITE` | All | – | Sets up **writepixels()** and **writeRGB()** |
| 0x2A4 | `PIXELS` | Both | – | Contains pixels |
| 0x2A8 | `PIXEND` | Both | – | Contains the last pixels |
| 0x2C4 | `PIXELS_BROADCAST` | All | – | Same, for all Geometry Engines |
| 0x2C8 | `PIXEND_BROADCAST` | All | – | Same |
| 0x290 | `RECTREAD` | All | – | Sets up **rectread()** |
| 0x294 | `LRECTREAD` | All | – | Sets up **lrectread()** and **glReadPixels()** |
| 0x298 | `READPIXELS` | All | – | Sets up **readpixels()** |
| 0x29C | `READRGB` | All | – | Sets up **readRGB()** |
| 0x2A0 | `RECTCOPY` | All | – | Sets up a copy (**rectcopy()**, **glCopyPixels()**) |
| 0x058 | `FEED_CP_FROM_GEF` | One | No | Returns pixels to the Command Processor through its FIFO |
| 0x2AC | `RECTZOOM` | All | – | Sets the zoom factor and the position of the zoom (**rectzoom()**, **glPixelZoom()**) |
| 0x2B0 | `RECTZOOMOFFSET` | All | – | Same |
| 0x2B4 | `PIXMODE` | All | – | Changes a mode of pixel transfers (**pixmode()**) |
| 0x2B8 | `CONVOLVE` | All | – | Loads a convolution filter |
| 0x2BC | `CONVOLVE2` | All | – | Same |
| 0x2C0 | `LRECTPROC` | All | – | Sets up an operation on a rectangle in main memory (**lrectproc**)† |
| 0x2CC | `PIXELTRANSFER` | All | – | Sets scale and bias (**glPixelTransfer()**) |
| 0x2D0 | `HISTOGRAM` | All | No | Defines the histogram, or the table for minimum and maximum |
| 0x2D8 | `MINMAX` | All | No | Same |
| 0x2D4 | `GETHISTOGRAM` | All | Extra | Returns their contents |
| 0x2DC | `GETMINMAX` | All | Extra | Same |
| 0x2E0 | `INITPIXELMAP` | All | – | Begins to load a pixel map |
| 0x2E4 | `SENDPIXELMAP` | All | – | Contains entries of a pixel map |
| 0x660 | `OPENGL_PIXELMAP_SETUP` | All | No | Selects a pixel map (**glPixelMap()**) |
| 0x2E8 | `PIXEL_RESTORE` | All | – | Continues an interrupted pixel transfer at its position |
| 0x1CC | `COLORCLAMP` | All | Active | Limits color indices |

## Queries

<!-- ix query: Geometry Engine commands -->
Each command in [Table C-9](#tab-gecmd-query) returns state to the host. The answer is enclosed in
`START_RDATA` and `FINISH_RDATA`; see [“Queries”](15-contexts.md#queries).

<!-- table w=45,156,30,45,* wide tight -->
<a id="tab-gecmd-query"></a>**Table C-9** Query Commands

| Number | Name | To | ENDPKT | Function |
|---|---|---|---|---|
| 0x048 | `START_RDATA` | All | Extra | Begins an answer |
| 0x04C | `FINISH_RDATA` | All | Extra | Ends the answer |
| 0x2EC | `GETCOLOR` | One | Yes | Current color |
| 0x2F0 | `GETGPOS` | One | Yes | Graphics position |
| 0x2F4 | `GETCPOS` | One | Yes | Character position |
| 0x2F8 | `GETMATRIX` | One | Yes | Matrix of the mode `MSINGLE`, or product of the viewing and projection matrices |
| 0x2FC | `GETVMATRIX` | One | Yes | Viewing matrix |
| 0x300 | `GETPMATRIX` | One | Yes | Projection matrix |
| 0x304 | `GETTMATRIX` | One | Yes | Texture matrix |
| 0x12C | `GETSCRBOX` | One | – | Region to which drawing is clipped (**getscrbox()**) |
| 0x5B0 | `OPENGL_GETV` | One | Yes | State variables (**glGet()**) |
| 0x5B4 | `OPENGL_GET_ERROR` | All | Active | Error code (**glGetError()**) |
| 0x5D0 | `OPENGL_SET_ERROR` | All | No | Records an error of the library |
| 0x66C | `OPENGL_GET_CLIP_PLANE` | One | Yes | Clipping plane |
| 0x670 | `OPENGL_GET_LIGHT` | One | Yes | Light source |
| 0x674 | `OPENGL_GET_MATERIAL` | One | Yes | Material |
| 0x678 | `OPENGL_GET_POLYGON_STIPPLE` | One | Yes | Polygon stipple |
| 0x67C | `OPENGL_GET_TEX_GEN` | One | Yes | Texture coordinate generation |
| 0x698 | `OPENGL_GET_CURRENT` | One | Yes | Current color, normal and texture coordinates |

[Table C-10](#tab-gecmd-feedback) lists the commands for selection and feedback.

<!-- table w=45,156,30,45,* wide tight -->
<a id="tab-gecmd-feedback"></a>**Table C-10** Commands for Selection and Feedback

| Number | Name | To | ENDPKT | Function |
|---|---|---|---|---|
| 0x0E0 | `PICK` | All | – | Begins or ends picking or selection (**pick()**, **gselect()**) |
| 0x0E4 | `FEEDBACK` | All | – | Begins or ends feedback (**feedback()**) |
| 0x0E8 | `PASSTHROUGH` | One | – | Puts a marker in the feedback data (**passthrough()**) |
| 0x1EC | `INITNAMES` | All | – | Clears the name stack |
| 0x1F0 | `LOADNAME` | All | – | Replaces the name on top of the stack |
| 0x1F4 | `PUSHNAME` | All | – | Pushes a name |
| 0x1F8 | `POPNAME` | All | – | Pops a name |
| 0x680 | `OPENGL_RENDER_MODE` | All | Maybe | Selects drawing, selection or feedback (**glRenderMode()**) |
| 0x684 | `OPENGL_FEEDBACK_TYPE` | All | No | Selects the contents of feedback data (**glFeedbackBuffer()**) |
| 0x688 | `OPENGL_PASSTHROUGH` | One | Yes | Puts a marker in the feedback data (**glPassThrough()**) |
| 0x6AC | `OPENGL_FEEDBACK_DRAWOTHER` | One | Yes | Returns the feedback of bitmaps and pixel rectangles |

## The X Window System

[Table C-11](#tab-gecmd-x) lists the commands of the X server. The word GC stands for the X graphics
context.

<!-- table w=45,156,30,45,* wide tight -->
<a id="tab-gecmd-x"></a>**Table C-11** X Server Commands

| Number | Name | To | ENDPKT | Function |
|---|---|---|---|---|
| 0x308 | `X_XINIT` | All | Active | Sets up the state of the X server |
| 0x30C | `X_LOAD_GC` | All | No | Loads the values of a GC into a slot |
| 0x310 | `X_LOAD_STIPPLE_ID` | All | No | Loads a tile or stipple: its number, then its contents |
| 0x314 | `X_LOAD_STIPPLE` | All | No | Same |
| 0x318 | `X_LOAD_DASH` | All | Active | Loads a dash pattern |
| 0x31C | `X_SELECT_GC` | All | Active | Selects a loaded GC, stipple or dash pattern |
| 0x320 | `X_SELECT_STIPPLE` | All | Active | Same |
| 0x324 | `X_SELECT_DASH` | All | Active | Same |
| 0x328 | `X_CLIPRECT` | All | Active | Sets a clipping rectangle |
| 0x32C | `X_MISC` | All | Active | Changes one of several modes |
| 0x330 | `X_SETSPAN` | – | – | Without effect |
| 0x334 | `X_FILLSPAN` | One | Yes | Fills one span, or four |
| 0x338 | `X_FILLSPAN4` | One | Yes | Same |
| 0x33C | `X_FILLSPAN_DASHED` | One | Yes | Same, with a dash pattern |
| 0x340 | `X_FILLSPAN4_DASHED` | One | Yes | Same |
| 0x344 | `X_POINT` | One | Yes | Draws a point |
| 0x348 | `X_POINT8` | One | Yes | Draws eight points |
| 0x34C | `X_PPOINT8` | One | Yes | Draws eight points, each relative to the one before |
| 0x350 | `X_SEGMENT` | One | Yes | Draws one segment |
| 0x354 | `X_SEGMENT8` | One | Yes | Without effect; only sends an ENDPKT |
| 0x358 | `X_LINE` | One | Yes | Same |
| 0x35C | `X_LINE8` | One | Yes | Draws one point at a place on the screen |
| 0x360 | `X_RECT` | One | Yes | Draws the outline of one rectangle |
| 0x364 | `X_RECT4` | One | No | Without effect |
| 0x368 | `X_FILLRECT` | One | Yes | Fills one rectangle, or four, relative to the drawable |
| 0x36C | `X_FILLRECT4` | One | Yes | Same |
| 0x370 | `X_FILLBOX` | One | Yes | Fills one box, or four, given by its corners on the screen |
| 0x374 | `X_FILLBOX4` | One | Yes | Same |
| 0x378 | `X_FILLTRI` | One | No | Without effect |
| 0x37C | `X_CIRCLEPAT` | All | Active | Loads the pattern of a circle, and draws the circle |
| 0x380 | `X_CIRCLE` | One | Yes | Same |
| 0x384 | `X_MONOIMAGE` | All | Active | Sets up an image of one bit for each pixel |
| 0x388 | `X_DRAWMONOIMAGE` | One | Yes | Contains bits of the image |
| 0x38C | `X_ENDIMAGE` | All | Active | Ends the image |
| 0x390 | `X_IMAGETEXT` | All | Active | Sets up text with a background |
| 0x394 | `X_POLYTEXT` | All | Active | Sets up text without a background |
| 0x398 | `X_DRAWTEXT` | One | Yes | Contains bits of the characters |
| 0x39C | `X_ENDTEXT` | All | Active | Ends the text |
| 0x3A0 | `X_GLYPH_INIT` | All | Active | Prepares text with characters that are sent one by one |
| 0x3A8 | `X_GLYPH_BACKRECT` | One | Yes | Draws the background of the text |
| 0x3AC | `X_GLYPH` | All | Active | Sets up a character |
| 0x3B0 | `X_DRAWGLYPH` | One | Yes | Contains bits of the character |
| 0x3A4 | `X_GLYPH_END` | All | Active | Ends the text |
| 0x3B4 | `X_WID` | One | Yes | Writes window IDs into a rectangle |
| 0x3B8 | `X_BGNCMAP` | One | Yes | Begins to load a color map |
| 0x3BC | `X_CMAPADDR` | One | Yes | Sets the address in the color map |
| 0x3C0 | `X_CMAP` | One | Yes | Contains colors: less than 32, or 32 |
| 0x3C4 | `X_CMAP_32` | One | Yes | Same |
| 0x3C8 | `X_ENDCMAP` | One | Yes | Ends the load |
| 0x3CC | `X_SETCMAP` | One | Yes | Assigns a color map to a display ID |

## Cursor, Gamma, and Text

[Table C-12](#tab-gecmd-misc) lists the commands for the cursor and the gamma tables, which the X
server sends, and the commands that GL programs use for bitmaps and characters.

<!-- table w=45,156,30,45,* wide tight -->
<a id="tab-gecmd-misc"></a>**Table C-12** Commands for Cursor, Gamma, and Text

| Number | Name | To | ENDPKT | Function |
|---|---|---|---|---|
| 0x3D0 | `LOADCURSOR` | One | No | Begins to load the glyph of a cursor |
| 0x3D4 | `LOADCURSOR_CHUNK_32` | One | Yes | Contains the glyph, 32 words at a time |
| 0x3D8 | `LOADCURSOR_CHUNK` | One | Yes | The same for the last words |
| 0x3DC | `LOADGAMMA` | One | No | Begins to load a gamma table |
| 0x3E0 | `LOADGAMMA_CHUNK_32` | One | Yes | Contains 32 words of the table |
| 0x3EC | `CMOV` | All | – | Sets the character position in object coordinates (**cmov()**) |
| 0x3F0 | `SETCPOS` | All | – | Sets the character position in window coordinates |
| 0x3F4 | `BEGINSTRING` | All | – | Begins a string |
| 0x3FC | `CHARACTER` | One | – | Draws a character |
| 0x3F8 | `ENDSTRING` | All | – | Ends a string |
| 0x69C | `OPENGL_BEGINSTRING` | All | Active | Begins a bitmap (**glBitmap()**) |
| 0x6BC | `OPENGL_PUSH_CURRENT_RASTER` | All | No | Loads the current raster position, with its color and texture coordinates |

## OpenGL State

The names of the commands in [Table C-13](#tab-gecmd-opengl) are those of the OpenGL functions that
send them. Functions that work as in IRIS GL use the commands of the other tables.

<!-- table w=45,156,30,45,* wide tight -->
<a id="tab-gecmd-opengl"></a>**Table C-13** OpenGL Commands

| Number | Name | To | ENDPKT | Function |
|---|---|---|---|---|
| 0x530 | `OPENGL_CULL_FACE` | All | – | **glCullFace()** |
| 0x534 | `OPENGL_DEPTH_RANGE` | All | – | **glDepthRange()** |
| 0x538 | `OPENGL_FRONT_FACE` | All | – | **glFrontFace()** |
| 0x53C | `OPENGL_ROTATE` | All | – | **glRotate()** |
| 0x540 | `OPENGL_SCISSOR` | All | – | **glScissor()** |
| 0x544 | `OPENGL_VIEWPORT` | All | – | **glViewport()** |
| 0x548 | `OPENGL_LINE_STIPPLE` | All | – | **glLineStipple()** |
| 0x54C | `OPENGL_POLYGON_MODE` | All | – | **glPolygonMode()** |
| 0x550 | `OPENGL_ALPHA_FUNC` | All | Active | **glAlphaFunc()** |
| 0x554 | `OPENGL_CLEAR` | One | Yes | **glClear()** |
| 0x558 | `OPENGL_CLEAR_DATA` | All | No | **glClearColor()**, **glClearAccum()**, **glClearIndex()** |
| 0x55C | `OPENGL_CLEAR_DEPTH` | All | No | **glClearDepth()** |
| 0x560 | `OPENGL_CLEAR_STENCIL` | All | No | **glClearStencil()** |
| 0x564 | `OPENGL_DRAW_BUFFER` | All | Active | **glDrawBuffer()** |
| 0x668 | `OPENGL_READ_BUFFER` | All | Active | **glReadBuffer()** |
| 0x568 | `OPENGL_RASTER_POS` | All | – | **glRasterPos()** |
| 0x56C | `OPENGL_STENCIL_FUNC` | All | Active | **glStencilFunc()** |
| 0x570 | `OPENGL_STENCIL_OP` | All | Active | **glStencilOp()** |
| 0x574 | `OPENGL_COLOR_MATERIAL` | All | No | **glColorMaterial()** |
| 0x578 | `OPENGL_LIGHT` | All | No | **glLight()** |
| 0x57C | `OPENGL_LIGHT_MODEL` | All | No | **glLightModel()** |
| 0x580 | `OPENGL_MATERIAL` | All | No | **glMaterial()** |
| 0x584 | `OPENGL_FOG` | All | Yes | **glFog()** |
| 0x588 | `OPENGL_ENABLE` | All | Active | **glEnable()** |
| 0x58C | `OPENGL_DISABLE` | All | Active | **glDisable()** |
| 0x590 | `OPENGL_TEXENV` | All | Active | **glTexEnv()** |
| 0x594 | `OPENGL_TEXPARAMETER` | All | Active | **glTexParameter()** |
| 0x664 | `OPENGL_TEXGEN` | All | No | **glTexGen()** |
| 0x598 | `OPENGL_TEXIMAGE_0` | All | Active | **glTexImage2D()**: registers of the bound texture, if it uses no mipmap |
| 0x59C | `OPENGL_PUSH_ATTRIB` | All | – | **glPushAttrib()** |
| 0x5A0 | `OPENGL_POP_ATTRIB` | All | – | **glPopAttrib()** |
| 0x5A4 | `OPENGL_LOGIC_OP` | All | Active | **glLogicOp()** |
| 0x5A8 | `OPENGL_BLEND_FUNC` | All | Active | **glBlendFunc()** |
| 0x5AC | `OPENGL_DEPTH_FUNC` | – | Active | **glDepthFunc()**; `ZFUNCTION` does it instead |
| 0x608 | `OPENGL_COLOR_MASK` | All | Active | **glColorMask()** |
| 0x60C | `OPENGL_HINT` | All | Active | **glHint()** |
| 0x6A0 | `OPENGL_CONFIG` | All | Active | Sets the visual of a context |
| 0x6A4 | `OPENGL_VALIDATE_BANK` | All | – | Selects the buffers after a swap |
| 0x6C0 | – | All | Active | **glSampleMaskSGIS()** |
| 0x6C4 | – | All | Active | **glBlendEquationEXT()** |

## Diagnostics

<!-- ix diagnostics: Geometry Engine commands -->
[Table C-14](#tab-gecmd-errors) lists the commands that the Command Processor sends when it finds an
error in the command stream. The Geometry Engine reports the error to the kernel with a message.

<!-- table w=45,156,30,45,* wide tight -->
<a id="tab-gecmd-errors"></a>**Table C-14** Commands That Report Errors

| Number | Name | To | ENDPKT | Function |
|---|---|---|---|---|
| 0x4E4 | `BAD_CP_CMD` | One | – | A command that does not exist |
| 0x4E8 | `BAD_CP_CMD_ORDER` | One | – | A command that is not allowed in the present state, such as a vertex outside of a primitive |
| 0x4EC | `CP_PRIV_VIOLATION` | One | – | The number of a privileged command in the region `p.lo`; slot 3 has the command's number in `p.hi` |

[Table C-15](#tab-gecmd-diags) lists the commands for tests. The Command Processor sends the first
group itself; see [“Diagnostic Microcode and
Commands”](18-diagnostics.md#diagnostic-microcode-and-commands).

<!-- table w=45,156,30,45,* wide tight -->
<a id="tab-gecmd-diags"></a>**Table C-15** Diagnostic Commands Sent by the Command Processor

| Number | Name | To | ENDPKT | Function |
|---|---|---|---|---|
| 0x410 | `TBUS_IN_32` | One | – | Sends the words of the packet to the Triangle Bus: 32, or as many as the counter tells |
| 0x414 | `TBUS_IN` | One | – | Same |
| 0x418 | `TBUS_OUT` | All | – | Diverts the output for the Triangle Bus to the host |
| 0x430 | `SAVE_DEFCMD` | One | – | Stores a default command |
| 0x434 | `DO_DEFCMD` | One | – | Carries out the default command |
| 0x438 | `SET_ODMAWC` | One | – | Sets the word count of the output DMA |
| 0x43C | `SEND_ODMADATA` | One | – | Sends data by output DMA |
| 0x460 | `SET_IMMEDIATE` | One | – | Loads a register with a value |
| 0x4C4 | `DIAG_PIXEL_PACKET` | One | – | Tests packets with pixels |

The microcode for normal operation also contains the commands in [Table C-16](#tab-gecmd-tests), but
no command of the Command Processor stands for them. A diagnostic program sends them with `passcmd`,
`passallcmd` or `indir`. Their purpose is derived from the names.†

<!-- table w=93,279,* wide -->
<a id="tab-gecmd-tests"></a>**Table C-16** Other Diagnostic Commands†

| Numbers | Names | Purpose |
|---|---|---|
| 0x41C–0x42C | `SPIN`, `UNSPIN`, `WHO_AM_I`, `NOP`, `SAVE_ARGS` | `SPIN` lets one Geometry Engine alone work and holds the bus for it until `UNSPIN` comes; the others answer with their number, or do nothing |
| 0x40C, 0x4D8 | `DEBUG`, `PEEKPOKE` | Reading and changing the memory of a Geometry Engine |
| 0x440–0x45C | `SET_ODMADATA`, `SEND_ODMAPIXELS`, `SEND_CPDATA`, `SEND_OUTFIFO`, `SEND_WRBUF`, `PROCESS_INFIFO`, `INIT_DIAGS`, `CMD_DIAGS` | Tests of the paths through the GEF |
| 0x464–0x47C | `SET_DIAGSREGS`, `SET_MODE`, `SET_DOUBLE_IMMEDIATE`, `SET`, `WALK_DIAGSCMD`, `WALK_DIAGSDATA`, `WALK_DIAGSADDR` | Tests of the registers of the GEF |
| 0x480 | `CONVERT` | Test of the converter in the GEF |
| 0x484–0x49C | `GEN_DATA`, `INIT_INDEX`, `INC_INDEX`, `COMPINC_INDEX`, `GET_INDEX`, `SET_FLAG`, `COMPINCSEND_INDEX` | Generation of data, and tests of the order of the Geometry Engines |
| 0x4A0 | `DELAY` | Waiting for a given time |
| 0x4A4–0x4C0, 0x4C8 | `DIAG_FB_MEMORY`, `DIAG_TEXMEM_INIT`, `DIAG_TEXMEM_WRITE`, `DIAG_TEXMEM_READ`, `DIAG_SEND_PGS_REG`, `DIAG_READ_FB`, `SIM_COLLECT_CRC`, `DIAG_X_TEST`, `DIAG_READBACK` | Tests of the memories and chips on the raster memory boards |
| 0x4F0–0x4FC | `TPORT_INIT`, `TPORT_CHAR`, `DIAG_REINIT`, `DIAG_CLEAR_PLANE` | Textport and preparation of tests; the textport commands only print their names |
| 0x514–0x52C | `ARCSTP_MOVECUR`, `ARCSTP_PNT2I`, `ARCSTP_SBOXFI`, `ARCSTP_MAPCOLOR`, `ARCSTP_CMOV2I`, `ARCSTP_COLOR`, `ARCSTP_BMOVE` | Textport of the ARCS PROM; without effect in the normal microcode |
