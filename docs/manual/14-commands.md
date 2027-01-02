# Chapter 14. The Command Set

<!-- ix command set; X server: commands; IRIS GL: commands; OpenGL: commands -->
This chapter describes the commands that the X server and the graphics libraries send to the pipe.
It explains what each group of commands does and how its data words are laid out. The chapter covers
these topics:

* [“How Commands Are Sent”](#how-commands-are-sent)
* [“Command Numbers”](#command-numbers)
* [“Coordinates”](#coordinates)
* [“Vertices and Attributes”](#vertices-and-attributes)
* [“Primitives”](#primitives)
* [“State Commands”](#state-commands)
* [“Clearing, Finishing and Swapping”](#clearing-finishing-and-swapping)
* [“Raster Position, Text and Bitmaps”](#raster-position-text-and-bitmaps)
* [“Images”](#images)
* [“Textures”](#textures)
* [“Evaluators”](#evaluators)
* [“X Server Commands”](#x-server-commands)
* [“Privileged Commands”](#privileged-commands)
* [“Typical Streams”](#typical-streams)

The commands belong to the microcode. They are not an interface for programs, and they can change
from one release of IRIX to the next. This chapter describes IRIX 5.3 and points out later
additions.

The tables give the number of each command on the MP Bus, in the notation of [“Command
Regions”](03-mpg.md#command-regions). The names are those of the header files, without the prefix
`cp_`. [Appendix F, “FIFO Commands”](f-fifocommands.md) lists all commands with their numbers on
both kinds of pipe.

## How Commands Are Sent

<!-- ix command: ways to send; three-way transfer: commands; input DMA: images -->
A command consists of its number and one or more data words. [Chapter 3, “The MPG Host
Interface”](03-mpg.md) and [Chapter 4, “The Onyx Host Interface: F Chip and FCG”](04-fcg.md) explain
how the pipe tells the commands from the data. The libraries use three methods to send them:

* **Stores.** The processor stores one word after the other into the FIFO window. Most state
  commands are sent this way.
* **Three-way transfers.** On POWER Series systems, the library starts a transfer of a whole vector
  or block from the program's memory. Vertices, normals, colors, texture coordinates and matrices
  are sent this way. On Crimson systems, pseudo three-way transfers take their place, and on Onyx
  systems stores.
* **Input DMA.** The library stores the command and its header and leaves the rest of the data to
  the kernel. This method is used for textures and large images: by the X server for images of more
  than 10,240 words, and by OpenGL for images of more than 16,384 words in IRIX 5.3, and of 24,576
  words or more in IRIX 6.5. With IRIX 6.2 on Crimson systems, the processor stores all images and
  textures.

### In-Band Commands

<!-- ix in-band command; display list: OpenGL; glCallList() -->
On the MP Bus, a command normally arrives with its number in the tag of the FIFO entry. There is a
second form. If the Command Processor has completed a handler and finds a plain data word in the
FIFO, it takes the low ten bits of this word as the number of a command, and the words that follow
as its data.†

This *in-band* form makes it possible to send a sequence of commands as one block. OpenGL stores the
vertices of its display lists in the form of such records:

```
0000006E  nx  ny  nz        glNormal3f()
0000000F  x   y   z         glVertex3f()
0000006E  nx  ny  nz        glNormal3f()
0000000F  x   y   z         glVertex3f()
```

**glCallList()** sends the records as plain data: on POWER Series systems with three-way transfers
of up to 60 words, on Crimson systems with pseudo three-way transfers of up to 64 words. The kernel
uses the same form to restore the state of the Command Processor when it returns the pipe to a
process (see [Chapter 15, “Graphics Contexts, Feedback, and Queries”](15-contexts.md)).

The handler of an in-band command must take exactly the words that belong to it. If a word were left
over, it would be taken as the next command.

### Operands without Meaning

A command that has no operands still carries one data word. The libraries store any value that is at
hand, or a conspicuous constant such as 0xDEADBEEF, which is easy to find in a listing of the FIFO.
The microcode ignores it. In the tables of this chapter, such commands have no description of their
contents.

## Command Numbers

<!-- ix command: numbers; command mapper: lengths -->
[Table 14-1](#tab-cmd-groups) shows how the numbers are distributed on MP Bus systems. The
arrangement follows the history of the microcode: the IRIS GL and the X server came first, and the
commands of OpenGL were added in the gaps.

<!-- table w=86,* tight -->
<a id="tab-cmd-groups"></a>**Table 14-1** Command Numbers on MP Bus Systems

| Numbers | Commands |
|---|---|
| `u.lo 01`–`09` | IRIS GL primitives |
| `u.lo 0A`–`4A` | Vertices, normals, colors, texture coordinates |
| `u.lo 4B`–`52` | IRIS GL materials, old-style drawing |
| `u.lo 53`, `54` | X server: small circles |
| `u.lo 56`–`BF` | OpenGL; matrices and state that both libraries use |
| `u.lo C0`–`EE` | X server; some OpenGL commands in the gaps |
| `u.lo F1`–`FA` | OpenGL buffers, raster positions, rectangles |
| `u.hi 00`–`5B` | IRIS GL state; evaluators; old-style drawing |
| `u.hi 5D`–`6A` | Textures and texture generation |
| `u.hi 6B`–`71` | IRIS GL queries |
| `u.hi 72`–`7B` | Finish, text, line styles and patterns |
| `u.hi 7C`–`95` | Images and pixel transfer |
| `u.hi A1`–`BF` | Buffers, curves |
| `u.hi C0`–`D4` | X server setup, spheres |
| `u.hi E2`–`FF` | OpenGL queries, reading |

On RealityEngine², the same commands have different numbers. The command mapper of the FCG derives
the number of data words from the low six bits of the command (see [“The Command
Stream”](04-fcg.md#the-command-stream)), so the numbers were assigned by length. [Table
14-2](#tab-cmd-lengths) shows which values of these bits stand for which length, and [Table
14-3](#tab-cmd-examples) compares the numbers of a few commands.

<!-- table w=54,* tight -->
<a id="tab-cmd-lengths"></a>**Table 14-2** Data Words and the Low Six Bits of a RealityEngine² Command

| Words | Low Six Bits |
|---|---|
| 1 | 0x03, 0x07, 0x09–0x13, 0x30, 0x31, 0x33, 0x36, 0x39, 0x3A, 0x3F |
| 2 | 0x01, 0x04, 0x05, 0x14–0x17, 0x32, 0x3B |
| 3 | 0x02, 0x18–0x1B, 0x34, 0x3C, 0x3E |
| 4 | 0x08, 0x1C, 0x1D, 0x35, 0x3D |
| 5 | 0x1E, 0x37 |
| 6, 7 | 0x06, 0x1F (6); 0x20 (7) |
| 8 | 0x21, 0x22, 0x23 |
| 9–12 | 0x24 (9), 0x25 (10), 0x26 (12) |
| 15–19 | 0x27 (15), 0x28, 0x29 (16), 0x2A (17), 0x2B (18), 0x2C (19) |
| 26–32 | 0x38 (26), 0x2D (27), 0x2E (30), 0x2F (32) |

The value 0x00 is reserved for the commands of the FCG itself and for `feed_cp_from_gef` (0x180). A
command that is followed by a variable amount of data, such as an image, has the length of its fixed
part in the table and uses the variable flag.

<!-- table w=108,66,72,* tight -->
<a id="tab-cmd-examples"></a>**Table 14-3** Numbers of Some Commands on Both Pipes

| Command | MP Bus | Onyx | Data Words |
|---|---|---|---|
| `v3f` | `u.lo 0F` | 0x002 | 3 |
| `c4f` | `u.lo 1E` | 0x0C8 | 4 |
| `loadmatrix` | `u.lo 6B` | 0x168 | 16 |
| `clear` | `u.lo 85` | 0x09A | 3 |
| `x_fillbox` | `u.lo DD` | 0x19D | 4 |
| `lrectwrite_p` | `u.hi 8B` | 0x028 | 16 and image |
| `textureload` | `u.hi 5E` | 0x166 | 12 and texels |

## Coordinates

<!-- ix coordinate system: window; coordinate system: raster; coordinate system: X server -->
The commands contain positions in three coordinate systems. [Figure 14-1](#fig-cmd-coords) shows
their relation on the screen:

* The graphics libraries send object coordinates. The Geometry Engines transform them to *window
  coordinates*. The origin is the lower left corner of the window, and *y* increases upward.
* The microcode adds the position of the window, which the kernel has announced with `validateclip`.
  The result is *raster coordinates*, with the origin at the lower left corner of the screen. The
  Triangle Bus uses this system.
* The X server sends positions on the screen, with the origin at the upper left corner and *y*
  increasing downward. The microcode converts them to the raster row *H* – 1 – *y*, where *H* is the
  height of the screen.

![Figure 14-1](figures/cmd-coords.svg)

<a id="fig-cmd-coords"></a>**Figure 14-1** Window, Raster and X Server Coordinates

A matrix is sent as 16 numbers in the order in which it is stored. The IRIS GL multiplies row
vectors and stores rows; OpenGL multiplies column vectors and stores columns. The order in memory is
the same, and both libraries use the same matrix commands.

The commands of the X server often pack a point into one word, with *x* in the upper and *y* in the
lower half, both as signed numbers. A box is given by its corners (*x*1, *y*1) and (*x*2, *y*2), and
does not include the column *x*2 and the row *y*2.

## Vertices and Attributes

<!-- ix vertex: commands; texture coordinates: commands; v3f(); glVertex() -->
There is a command for each number of coordinates and each type of number, listed in [Table
14-4](#tab-cmd-vertex). The library does not convert the numbers. The Command Processor does this
while it copies them (see [“Data Conversion”](05-cp.md#data-conversion)).

<!-- table w=100,33,33,33,33,33,33,33 tight -->
<a id="tab-cmd-vertex"></a>**Table 14-4** Vertex and Texture Coordinate Commands (`u.lo`)

| Type | v2 | v3 | v4 | t1 | t2 | t3 | t4 |
|---|---|---|---|---|---|---|---|
| Float | 0A | 0F | 14 | 36 | 31 | 2C | 27 |
| Double | 0B | 10 | 15 | 37 | 32 | 2D | 28 |
| Integer | 0C | 11 | 16 | 38 | 33 | 2E | 29 |
| Short | 0D | 12 | 17 | – | 34 | 2F | 2A |
| Short, unaligned | 0E | 13 | 18 | – | 35 | 30 | 2B |

A double takes two words, the high word first. Shorts are packed in pairs, so a `v2s` has a single
data word. Three-way transfers move whole words. If a vector of shorts begins in the middle of a
word, the library sends the *unaligned* command, whose handler skips the first half of the first
word.

OpenGL uses only the commands for floats and integers. The library converts doubles and shorts
itself.

[Table 14-5](#tab-cmd-color) lists the commands for colors and normals. The IRIS GL and OpenGL have
separate ones, because the libraries define integer colors differently.

<!-- table w=150,96,36,* wide tight -->
<a id="tab-cmd-color"></a>**Table 14-5** Color and Normal Commands

| Command | Number | Words | Contents |
|---|---|---|---|
| **IRIS GL** | | | |
| `c3f`, `c4f` | `u.lo 1A`, `1E` | 3, 4 | Floats; 1.0 is full intensity |
| `c3i`, `c4i` | `u.lo 1B`, `1F` | 3, 4 | Integers, multiplied by 1/255 |
| `c3s`, `c4s` | `u.lo 1C`, `20` | 2 | Shorts, multiplied by 1/255; `u.lo 1D` and `21` if unaligned |
| `cpack` | `u.lo 22` | 1 | Four bytes, 0xAABBGGRR |
| `color`, `colorf` | `u.lo 23`, `24` | 1 | Color index, as an integer or a float that is rounded |
| `n3f` | `u.lo 19` | 3 | Normal |
| `cv6f`, `nv6f` | `u.lo 25`, `26` | 7 | Color or normal, one word without meaning, and a vertex of three floats |
| **OpenGL** | | | |
| `opengl_c3f`, `opengl_c4f` | `u.lo 72`, `73` | 3, 4 | Floats |
| `opengl_c3b` to `opengl_c4us` | `u.lo 61`–`6A` | 3, 4 | Signed bytes, integers, unsigned integers, shorts and unsigned shorts, one component in each word |
| `opengl_c3ub`, `opengl_c4ub` | `u.lo 74`, `75` | 3, 4 | Unsigned bytes, one in each word |
| `opengl_color`, `opengl_colorf` | `u.lo 70`, `71` | 1 | Color index |
| `opengl_n3f`, `_n3i`, `_n3s`, `_n3b` | `u.lo 6E`, `6F`, `7A`, `7B` | 3 | Normal |
| `opengl_edge_flag` | `u.lo BE` | 1 | Edge flag of the vertices that follow |

The two commands with seven words, `cv6f` and `nv6f`, replace the most frequent pairs of commands.
When the library of IRIX 5.3 plays back a display list and finds a normal or a color that is
followed by a vertex, it sends both in one transfer. The commands `u.lo 3A` through `4A` combine
**bgnpolygon()** with the first vertex in the same way, but the library does not use them.

<!-- ix color: limits; color index mode: commands -->
Colors above 1.0 are drawn with the full intensity of 4095. Negative colors are not limited, and
programs must avoid them. The commands of the color index mode do not change the color in RGB mode,
and vice versa.

## Primitives

<!-- ix primitive: commands; bgnpolygon(); glBegin(); flat shading: vertex; swaptmesh() -->
A command selects the primitive, the vertices follow, and `end` (`u.lo 08`) closes it. [Table
14-6](#tab-cmd-prims) lists the primitives of both libraries. It also shows how the vertices,
counted from 0, are combined, and which vertex gives a flat-shaded triangle or segment its color.
[Figure 14-2](#fig-cmd-prims) illustrates the primitives that consist of more than one triangle.

<!-- table w=122,142,136,* wide tight -->
<a id="tab-cmd-prims"></a>**Table 14-6** Primitive Commands

| IRIS GL | OpenGL | Combination of Vertices | Flat Color |
|---|---|---|---|
| `bgnpoint` (`u.lo 01`) | `GL_POINTS` (`u.lo 57`) | One point for each | Its own |
| – | `GL_LINES` (`u.lo 58`) | (0, 1), (2, 3), … | Second vertex |
| `bgnline` (`u.lo 02`) | `GL_LINE_STRIP` (`u.lo 5A`) | (0, 1), (1, 2), … | Second vertex |
| `bgnclosedline` (`u.lo 03`) | `GL_LINE_LOOP` (`u.lo 59`) | Like a strip, then (last, 0) | Second vertex |
| – | `GL_TRIANGLES` (`u.lo 5B`) | (0, 1, 2), (3, 4, 5), … | Last vertex |
| `bgntmesh` (`u.lo 05`) | `GL_TRIANGLE_STRIP` (`u.lo 5C`) | (0, 1, 2), (1, 2, 3), … | Last vertex |
| – | `GL_TRIANGLE_FAN` (`u.lo 5D`) | (0, 1, 2), (0, 2, 3), … | Last vertex |
| – | `GL_QUADS` (`u.lo 5E`) | (0, 1, 2, 3), (4, 5, 6, 7), … | Last of the four |
| `bgnqstrip` (`u.lo 06`) | `GL_QUAD_STRIP` (`u.lo 5F`) | (0, 1, 3, 2), (2, 3, 5, 4), … | Last of the four that was sent |
| `bgnpolygon` (`u.lo 04`) | `GL_POLYGON` (`u.lo 60`) | (0, 1, 2), (0, 2, 3), … | IRIS GL: last vertex; OpenGL: vertex 0 |

In the figure, a dot marks the vertex that gives the shaded triangle or quadrilateral its color.

![Figure 14-2](figures/cmd-prims.svg)

<a id="fig-cmd-prims"></a>**Figure 14-2** Order of the Vertices in Meshes, Strips, Fans and Polygons

The library does not check the number of vertices. Vertices at the end that do not complete a
triangle, a segment or a quadrilateral are ignored. Quadrilaterals, and polygons of four vertices,
are cut along the diagonal that suits their normals (see [“Vertices”](06-ge.md#vertices)).

The Geometry Engines keep the last two vertices of a mesh, and a new vertex replaces the older one.
`swaptmesh` (`u.lo 09`) exchanges the two, so that the next vertex replaces the other one.

<!-- ix polygon: concave; concave() -->
Two IRIS GL commands change the treatment of polygons. `concave` (`u.hi 39`) enables a routine that
divides polygons with inward corners correctly. `polymode` (`u.hi 3C`) selects how polygons are
drawn: 1 filled, 2 only the vertices, 3 only the edges, and 4 *hollow*. In the hollow mode, each
triangle is drawn in three passes with the help of a bit in the stencil planes, so that only pixels
inside the polygon are changed. The window must have stencil planes for this, and they must contain
0 before. OpenGL sends `opengl_polygon_mode` (`u.lo 9D`) with the face and the mode.

### Old-Style Drawing

<!-- ix old-style drawing; graphics position; move(); draw(); pmv(); pclos(); curveit() -->
The older routines of the IRIS GL do not enclose vertices in a begin and an end. They move or draw
from a *graphics position*, which the Geometry Engines keep. [Table 14-7](#tab-cmd-moves) lists the
commands. Each has three data words, the third of which is zero for the two-dimensional forms.

<!-- table w=90,60,60,60,* tight -->
<a id="tab-cmd-moves"></a>**Table 14-7** Move and Draw Commands

| Operation | Absolute, Float | Absolute, Integer | Relative, Float | Relative, Integer |
|---|---|---|---|---|
| Move | `u.hi 13` | `u.hi 14` | `u.hi 17` | `u.hi 18` |
| Draw | `u.hi 15` | `u.hi 16` | `u.hi 19` | `u.hi 1A` |
| Polygon, move | `u.hi 1B` | `u.hi 1C` | `u.hi 1D` | `u.hi 1E` |
| Polygon, draw | `u.lo 4E` | `u.lo 4F` | `u.lo 50` | `u.lo 51` |

`pclos` (`u.lo 52`) closes an old-style polygon. The Geometry Engines fill the polygon and then draw
its edges as solid lines of one pixel width, whatever the line width and the line style. The library
also ends **polf()**, **rectf()** and similar routines with this command. It sends `end` instead if
the program has turned the old style off with **glcompat()**.

`curveit` (`u.hi 1F`) draws a curve with *n* segments. The library has multiplied the current matrix
by a matrix of forward differences. For each segment, the Geometry Engines add its rows, and the
last row becomes the next vertex.

The commands `opengl_rectf` (`u.lo F9`) and `opengl_recti` (`u.lo FA`) draw the rectangles of
**glRect()** with four data words. The rectangles of the IRIS GL are sent as polygons and closed
lines.

<!-- ix sphere library; fastsphere commands -->
Three commands support the sphere library, which can draw a sphere as a picture on a square.
`fastsphere_mode` (`u.hi CC`) turns the mode on or off, `fastsphere_color` (`u.hi D4`) sets the
color, and `fastsphere_data` (`u.hi D3`) contains the center and the radius. The frame buffer
program of this mode adds the curvature to the depth of each pixel, so that spheres intersect
correctly.†

## State Commands

<!-- ix state: commands -->
State commands are broadcast to all Geometry Engines. The names and the encodings of the arguments
follow the library. If the two libraries define a function in the same way, they share a command. In
many cases there are two commands with different arguments that lead to the same settings of the
hardware.

### Transformation

<!-- ix matrix: commands; mmode(); glMatrixMode(); viewport(); glViewport(); scrmask(); glScissor()
     -->
[Table 14-8](#tab-cmd-transform) lists the commands for matrices, viewports and clipping.

<!-- table w=126,72,36,* wide tight -->
<a id="tab-cmd-transform"></a>**Table 14-8** Transformation Commands

| Command | Number | Words | Contents |
|---|---|---|---|
| `mmode` | `u.lo 8B` | 1 | 0 `MSINGLE`, 1 projection, 2 viewing, 3 texture; from IRIX 6.2 on, 4 color matrix |
| `loadmatrix`, `multmatrix` | `u.lo 6B`, `6C` | 16 | Matrix |
| `pushmatrix`, `popmatrix` | `u.lo 8E`, `8F` | 1 | |
| `translate`, `scale` | `u.lo 8C`, `8D` | 3 | *x*, *y*, *z* |
| `rotatex`, `rotatey`, `rotatez` | `u.hi 27`, `28`, `29` | 1 | Angle in degrees |
| `opengl_rotatef` | `u.lo 90` | 4 | Angle in degrees, axis |
| `viewport` | `u.hi 2E` | 7 | 1.0; left, right, bottom, top; half the depth range; center of the depth range |
| `scrmask` | `u.hi 2F` | 4 | Left, bottom, right and top pixel of the mask |
| `opengl_viewport` | `u.lo 91` | 4 | *x*, *y*, width, height |
| `opengl_depth_range` | `u.lo 92` | 2 | Near and far, 0.0 to 1.0 |
| `opengl_scissor` | `u.lo C8` | 4 | *x*, *y*, width, height |
| `userclip_def` | `u.lo 93` | 5 | Number of the plane, four coefficients |
| `userclip_enab` | `u.hi 30` | 2 | On or off, number of the plane |
| `nmode` | `u.hi 24` | 1 | 1 if normals must be normalized |
| `subpixel` | `u.hi 3A` | 1 | 0: vertices are moved to pixel centers; 1: positions have 4 bits of fraction |

A clipping plane is transformed to eye coordinates when it is defined, and a light when its position
is sent. Both therefore depend on the viewing matrix that is current at this moment.

### Lighting

<!-- ix lighting: commands; lmdef(); lmbind(); glLight(); glMaterial() -->
The IRIS GL sends complete definitions of materials and lights when they are bound. OpenGL sends
each parameter by itself, with the constants of its header file. [Table 14-9](#tab-cmd-light) lists
the commands.

<!-- table w=126,72,36,* wide tight -->
<a id="tab-cmd-light"></a>**Table 14-9** Lighting Commands

| Command | Number | Words | Contents |
|---|---|---|---|
| **IRIS GL** | | | |
| `lighting` | `u.hi 32` | 1 | 1.0 on, 0.0 off |
| `material`, `backmaterial` | `u.lo 4B`, `4C` | 18 | Emission, ambient and diffuse color; alpha; specular color; one word without meaning; shininess; three values for the color index mode |
| `unbind_backmaterial` | `u.hi 33` | 1 | |
| `light` | `u.hi 34` | 17 | Number; ambient color, color; position (4 words); spot exponent and spread; spot direction; mask of the parameters that have changed |
| `unbind_light` | `u.hi 35` | 1 | Number |
| `lmodel` | `u.hi 36` | 8 | Ambient color; local viewer; two-sided lighting; three attenuation factors |
| `lmcolor` | `u.lo 4D` | 1 | Which part of the material a color command replaces: 0 none, the color itself; 1 emission, 2 ambient, 3 diffuse, 4 specular, 5 ambient and diffuse, 6 colors are ignored |
| **OpenGL** | | | |
| `opengl_materialf`, `_materiali` | `u.lo 77`, `78` | 6 | Face, parameter, four values |
| `opengl_lightf`, `_lighti` | `u.lo 79`, `7F` | 6 | Light, parameter, four values |
| `opengl_light_modelf`, `_modeli` | `u.lo 80`, `81` | 5 | Parameter, four values |
| `opengl_color_material` | `u.lo 56` | 2 | Face, parameter |

### Drawing Modes

<!-- ix zfunction(); blendfunction(); glEnable(); stencil: commands; fog: commands -->
[Table 14-10](#tab-cmd-raster) shows the commands that determine how primitives are drawn. OpenGL
turns most features on and off with `opengl_enable` (`u.lo 98`) and `opengl_disable` (`u.lo 99`),
whose data word is the constant of **glEnable()**. The meaning of the values is described in
[Chapter 9, “The Fragment Generators”](09-fragments.md) and [Chapter 10, “The Image Engines and the
Frame Buffer”](10-image.md).

<!-- table w=82,172,* wide tight -->
<a id="tab-cmd-raster"></a>**Table 14-10** Commands for Drawing Modes

| Feature | IRIS GL | OpenGL |
|---|---|---|
| Depth test | `zbuffer` (`u.hi 3E`): bits of depth, bits of stencil, on, 0, 0; `zfunction` (`u.lo 95`) | `zfunction` (`u.lo 95`) |
| Write masks | `writemask` (`u.lo 82`), `wmpack` (`u.hi 00`), `zwritemask` (`u.lo 83`), `swritemask` (`u.lo 84`) | `opengl_color_mask` (`u.lo A4`): four flags; the others as in the IRIS GL |
| Stencil test | `stencil` (`u.hi 4C`): one word with all parameters, on | `opengl_stencil_func` (`u.lo A5`): function, reference, mask; `opengl_stencil_op` (`u.lo A6`): three operations |
| Alpha test | `afunction` (`u.hi 46`): reference, function | `opengl_alpha_func` (`u.lo 9A`): function, reference |
| Blending | `blendfunction` (`u.hi 41`): source and destination factor; `blendcolor` (`u.lo 96`): four components | `opengl_blend_func` (`u.lo A2`); `blendcolor`; `u.lo A3`: blend equation |
| Logical operation | `logicop` (`u.hi 43`) | `opengl_logic_op` (`u.lo A1`) |
| Shading | `shademodel` (`u.lo 94`): 0 flat, 1 Gouraud | The same |
| Culling | `face` (`u.hi 38`): which face, on | `opengl_cull_face` (`u.lo 9B`), `opengl_front_face` (`u.lo 9C`) |
| Sizes | `linewidth` (`u.lo A9`), `pntwidth` (`u.lo AA`): floats | The same |
| Line stipple | `lstipple` (`u.hi 78`): on, pattern; `lsrepeat` (`u.hi 79`); `resetls` (`u.hi 3D`) | `opengl_line_stipple` (`u.lo 9E`): factor, pattern |
| Polygon pattern | `load_pattern` (`u.hi 7B`): 32 rows; `pattern` (`u.hi 7A`): on | `opengl_pattern` (`u.lo B3`): a flag and 32 rows |
| Antialiasing | `linesmooth`, `pntsmooth`, `polysmooth` (`u.hi 59`, `5A`, `5B`) | `opengl_hint` (`u.lo BF`): target, hint |
| Polygon offset | `displacepixel` (`u.hi 4A`): factor | In IRIX 5.3 the same; from IRIX 6.2 on `u.hi 2B`: factor, bias, and 0 for **glPolygonOffsetEXT()** or 1 for **glPolygonOffset()** of IRIX 6.5, whose bias counts steps of the depth buffer |
| Fog | `fogdef` (`u.hi 54`): mode, two parameters, color; `fog` (`u.hi 53`): on | `opengl_fogf`, `opengl_fogi` (`u.lo A7`, `A8`): parameter, four values |
| Depth cueing | `depthcue` (`u.hi 51`): on; `rgbrange` (`u.hi 52`): two depths, three slopes, three offsets | – |
| Sample mask | Part of `multisample` (`u.hi 44`) | `u.lo 97`: inverted, value, 0 |
| Attribute stack | – | `opengl_push_attrib` (`u.lo 9F`): mask; `opengl_pop_attrib` (`u.lo A0`) |

Patterns are anchored to the lower left corner of the window, so that a pattern does not move over a
surface when the window is moved.

### Window Configuration

<!-- ix gconfig(); window: configuration; loadbanks command; draw buffer; read buffer -->
When a program opens a window or changes its configuration, the library sends the commands of [Table
14-11](#tab-cmd-config). Together they tell the microcode which planes the window has and where they
are in the pixel. OpenGL sends them when a context becomes current.

<!-- table w=112,72,36,* wide tight -->
<a id="tab-cmd-config"></a>**Table 14-11** Commands for the Window Configuration

| Command | Number | Words | Contents |
|---|---|---|---|
| `colormode` | `u.hi 37` | 1 | 0 color index, 1 RGB |
| `colorclamp` | `u.hi 50` | 1 | Largest color index, or 255.0 in RGB mode |
| `bufconfig` | `u.hi 4F` | 1 | Layout of the pixel (see [“Layout of a Pixel”](10-image.md#layout-of-a-pixel)) |
| `acbufsize` | `u.hi 4E` | 1 | Bits for each component in the accumulation buffer: 0, 12 or 24 |
| `auxplanes` | `u.hi 4B` | 3 | Number of overlay, underlay and popup planes |
| `multisample` | `u.hi 44` | 7 | On; the arguments of **mssample()**, **msalpha()** and **msmask()**; number of samples; bits of depth and of stencil for each sample |
| `zbuffer` | `u.hi 3E` | 5 | See [Table 14-10](#tab-cmd-raster) |
| `loadbanks` | `u.hi A2` | 8 | 1; drawing mode; number of buffers to draw into; their banks (4 words); bank to read, or –1 for the depth buffer |
| `opengl_config` | `u.lo BD` | 4–18 | OpenGL's description of the window: 12-bit color, drawing mode, double-buffered, stereo, samples, sizes of the other buffers. The number of words depends on the release |
| `opengl_draw_buffer` | `u.lo F1` | 1 | Buffer as in **glDrawBuffer()** |
| `opengl_read_buffer` | `u.lo F2` | 1 | Buffer as in **glReadBuffer()** |
| `ildraw` | `u.hi 40` | 1 | Selects a hidden buffer of the ImageVision Library (see [“Layout of a Pixel”](10-image.md#layout-of-a-pixel)) |

The drawing mode is 0x10 for the normal planes, 0x20 for the popup planes, 0x40 for the overlay and
0x80 for the underlay planes, and 0x100 for the cursor. The IRIS GL keeps the color, the write mask
and the choice of buffers separately for each drawing mode, and **drawmode()** sends those of the
new mode. The matrices, the blending function and most other states are the same in all drawing
modes.

<!-- ix bank: front and back buffer -->
There is an important difference between the libraries. The IRIS GL knows which of the two color
*banks* is on display, and names the banks explicitly in `loadbanks` after each swap. OpenGL names
only the front or the back buffer. The kernel tells the microcode which bank is the front buffer. In
IRIX 5.3 it uses `opengl_validate_bank` (`p.hi 37`) for this. Since patch 918, the command `p.hi 39`
contains the banks for drawing and for reading, and `p.hi 37` the position of the window that is
read.

## Clearing, Finishing and Swapping

<!-- ix clear: commands; czclear(); glClear(); acbuf(); glAccum() -->
The command `clear` (`u.lo 85`) serves all clear routines of the IRIS GL. Its first data word
selects the function, as [Table 14-12](#tab-cmd-clear) shows.

<!-- table w=42,132,* tight -->
<a id="tab-cmd-clear"></a>**Table 14-12** Functions of the Clear Command

| Word 0 | Routine | Words 1 and 2 |
|---|---|---|
| 1 | **sclear()** | 1, stencil value |
| 2 | **zclear()** | |
| 3 | **clear()** | |
| 3 | **czclear()** in the overlay, underlay or popup planes | 1, color index |
| 4 | **czclear()** | Color (0xAABBGGRR), depth |
| 6 | Diagnostics | Writes one of the pixel words with a constant |
| 7 | **glTagSampleBufferSGIX()** | Sets the tags of all samples (see [“Multisampled Pixels”](10-image.md#multisampled-pixels)) |

Function 3 uses the current color, the write masks, and the polygon pattern if one is on. Function 2
writes the largest depth, 0x7FFFFFFF, if the depth mask allows it. `czclear` ignores the write masks
and gives the depth directly. The microcode draws all of them as rectangles that the scissor of the
window limits (see [“Fills”](10-image.md#fills)).

OpenGL sets its clear values with `opengl_clear_data` (`u.lo 88`, which buffer and four values),
`opengl_clear_depth` (`u.lo 89`) and `opengl_clear_stencil` (`u.lo 8A`). `opengl_clear` (`u.lo 87`)
contains the mask of **glClear()** and clears all selected buffers together, including the
accumulation buffer. If it clears color and depth at once, neither the write masks of color nor the
depth mask are applied.

`acbuf` (`u.lo 86`) starts an operation of the accumulation buffer. Its data words are the operation
and a floating point value.

<!-- ix finish(); glFinish(); swapbuffers(): commands -->
A swap takes three steps. The library first sends `finish` (`u.hi 72`), which closes all primitives
that are still waiting in the Geometry Engines. It then calls the kernel, which schedules the swap
for a vertical retrace (see [Chapter 16, “The Kernel Driver”](16-driver.md)). After the call, the
new buffers are announced with `loadbanks`, `opengl_validate_bank`, or, since patch 918, `p.hi 39`.
With 1 as its data word, `finish` also makes a Geometry Engine write to the shared page of the
program. **glFinish()** waits for this.

## Raster Position, Text and Bitmaps

<!-- ix cmov(); charstr(); glRasterPos(); glBitmap(); character position; raster position -->
Characters and bitmaps are drawn at a *raster position*, which the IRIS GL calls the *character
position*. `cmov` (`u.hi 73`, four floats) and `opengl_rp2f` through `opengl_rp4i` (`u.lo F3`
through `F8`) set it. It is transformed and clipped like a vertex. If it is outside the viewing
volume, the position is invalid: strings, bitmaps and the images of OpenGL are not drawn, and
strings and bitmaps do not move it. The rows of `pixelwrite` are still drawn, at the last valid
position.

A string or bitmap is enclosed in two commands. Between them are the glyphs, one command for each.
[Table 14-13](#tab-cmd-text) lists them. The closing command moves the raster position.

<!-- table w=130,60,42,* wide tight -->
<a id="tab-cmd-text"></a>**Table 14-13** Commands for Characters and Bitmaps

| Command | Number | Words | Contents |
|---|---|---|---|
| `beginstring` | `u.hi 76` | 1 | |
| `character` | `u.hi 75` | 19, 33 | Format; width and height; offset in *x* and *y*; 14 or 28 words of rows, the lowest first |
| `endstring` | `u.hi 77` | 2 | Movement of the character position in *x* and *y* |
| `opengl_beginstring` | `u.lo B0` | 1 | |
| `opengl_character` | `u.lo AE` | 32 | Width and height; offset in *x* and *y*, as floats; 28 rows, the lowest first |
| `opengl_character_unpack` | `u.lo AF` | 38, 66 | The same with rows in the program's own format, and the parameters to unpack them |
| `opengl_endstring` | `u.lo B1` | 2 | Movement of the raster position in *x* and *y* |

The format word of `character` is 0 if two rows of up to 16 pixels are packed in a word, and 1 for
rows of up to 32 pixels. Bitmaps of **glBitmap()** that are larger than 32 × 28 pixels are divided
into tiles of this size.

A glyph is drawn as if each of its pixels were a point at the depth of the raster position. Fog,
texture and the tests on fragments apply to it. A string of the IRIS GL has the color that is
current at `beginstring`. A bitmap of OpenGL has the color and the texture coordinates that were
current when the raster position was set.

## Images

<!-- ix image: commands; lrectwrite(); glDrawPixels(); pixmode() -->
The commands for images consist of a header and the image itself. The header contains all that the
Command Processor needs to take the data apart, computed by the library in advance: the number of
data words, the counts of rows and pixels less one, and the order word that describes the layout of
a pixel (see [“Pixel Data”](05-cp.md#pixel-data)).

There are two forms. The *packed* form, with the suffix `_p`, sends 16-bit components through the
shortest path. The *floating point* form, with the suffix `_f`, converts each component to a
floating point number for the operations of the Geometry Engines. The libraries choose the second
form when the image must be scaled or biased, looked up in a table, or convolved. OpenGL also
chooses it for zoomed images, and when the program has enabled texture, fog, the alpha test or the
depth test. With fog or one of these tests, each pixel is drawn as a point. [Table
14-14](#tab-cmd-imgp) and [Table 14-15](#tab-cmd-imgf) show both headers.

<!-- table w=46,* tight -->
<a id="tab-cmd-imgp"></a>**Table 14-14** Header of `lrectwrite_p` (`u.hi 8B`)

| Words | Contents |
|---|---|
| 0, 1 | Width and height |
| 2, 3 | *x* and *y* of the lower left pixel in the window; on the screen for the X server; 0 from OpenGL, whose images begin at the raster position |
| 4 | Number of components |
| 5 | 1 if components have 32 bits |
| 6 | 1 if red is the last component in memory |
| 7 | 0x0F000000, and the number of bits to skip at the beginning in bits 23:16; bit 30 is set for images of 1 bit |
| 8, 9 | Bits in a pixel (twice) |
| 10, 11 | Order word; second order word for pixels of 32-bit components |
| 12 | Number of data words |
| 13, 14 | Height – 1, width – 1 |
| 15 | Bits to skip at the end of each row |
| 16 on | The image |

<!-- table w=46,* tight -->
<a id="tab-cmd-imgf"></a>**Table 14-15** Header of `lrectwrite_f` (`u.hi 8A`)

| Words | Contents |
|---|---|
| 0–3 | Width, height, *x*, *y* |
| 4, 5 | Number of components, type of the components |
| 6 | 1 if the image is convolved |
| 7 | 1 if the order of the components must be reversed |
| 8–14 | Seven words for the unpacker: layout of the fields (see [“Texture Images and Converted Pixels”](05-cp.md#texture-images-and-converted-pixels)) |
| 15 | Number of data words |
| 16, 17 | Height – 1, width – 1 |
| 18 | Bits to skip at the end of each row |
| 19 on | The image |

[Table 14-16](#tab-cmd-order) contains the order words of the common pixel formats.

<!-- table w=130,* tight -->
<a id="tab-cmd-order"></a>**Table 14-16** Order Words of Common Pixel Formats

| Pixel | Order Word |
|---|---|
| ABGR, 8 bits each | 0x02466666 |
| RGBA, 8 bits each | 0x64206666 |
| BGR, 24 bits | 0x00243666 |
| RGB, 24 bits | 0x04203666 |
| ABGR, 16 bits each | 0x048C0000 |
| RGBA, 16 bits each | 0xC8400000 |
| Luminance, 8 bits | 0x00003666 |
| Color index, 8 bits | 0x00003331 |
| Color index, 16 bits | 0x00013330 |
| Color index, 32 bits | 0x00053330 |
| Bitmap, 1 bit | 0x00003332 |

### Pixel Modes and Pixel Transfer

<!-- ix pixmode(): names; pixel transfer: commands; rectzoom(); glPixelZoom() -->
`pixmode` (`u.hi 7C`) has two data words, the name of a mode and its value. The names are those of
**pixmode()**: 0 `PM_SHIFT`, 1 `PM_EXPAND`, 2 `PM_C0`, 3 `PM_C1`, 4 `PM_ADD24`, 5 `PM_SIZE`, 6
`PM_OFFSET`, 7 `PM_STRIDE`, 8 `PM_TTOB`, 9 `PM_RTOL`, 10 `PM_ZDATA`, 11 `PM_INPUT_FORMAT`, 12
`PM_INPUT_TYPE`, 13 `PM_OUTPUT_FORMAT` and 14 `PM_OUTPUT_TYPE`. The X server uses the same command.
It sends six of the modes before each image, because the modes belong to the context.

[Table 14-17](#tab-cmd-transfer) lists the commands for pixel transfer and the extensions of the
imaging libraries.

<!-- table w=104,60,48,* wide tight -->
<a id="tab-cmd-transfer"></a>**Table 14-17** Commands for Pixel Transfer

| Command | Number | Words | Contents |
|---|---|---|---|
| `rectzoom` | `u.hi 84` | 2 | Zoom factors in *x* and *y* |
| `pixeltransfer` | `u.hi 8F` | 2 | Parameter and value: 0 use of the pixel maps; 1–8 scale and bias of red, green, blue and alpha |
| `unpacker_params` | `u.hi F6` | 1 | 0x201 if the bytes of the image must be swapped, otherwise 0 |
| `initpixelmap` | `u.hi 94` | 2 | IRIS GL: number of a pixel map, size (up to 4096) |
| `opengl_pixelmap_setup` | `u.lo B5` | 3 | OpenGL: number of a pixel map, place of its first entry, size |
| `sendpixelmap` | `u.hi 95` | 32 | 32 entries of the map |
| `convolve` | `u.hi 8E` | varies | Parameters and weights of a convolution filter |
| `histogram`, `minmax` | `u.hi 90`, `92` | 2 | Start, stop or reset a histogram or a search for the extremes; from IRIX 6.2 on, OpenGL uses `u.hi 22` (4 words) and `u.hi 23` (3 words) |
| `gethistogram`, `getminmax` | `u.hi 91`, `93` | 2 | Send the results to the program |

### Other Image Commands

<!-- ix writepixels(); rectwrite(); lrectread(); glReadPixels(); rectcopy(); glCopyPixels() -->
The older routines of the IRIS GL have their own commands. `rectwrite` (`u.hi 7E`, 10 words and the
image) draws pixels of 16 bits. `pixelwrite` (`u.hi 7F`, 8 words and the row) draws a row for
**writepixels()** or **writeRGB()** at the character position, and moves the position to the end of
the row.

Reading and copying begin in the frame buffer, not in the program. The library sends one of the
commands in [Table 14-18](#tab-cmd-read), and then `feed_cp_from_gef` (`u.hi FF`), which starts the
Geometry Engines. They send the command `do_read` (`u.hi 83`) to the Command Processor, which
distributes the pixels as they arrive from the raster memory boards.

<!-- table w=130,60,36,* wide tight -->
<a id="tab-cmd-read"></a>**Table 14-18** Commands for Reading and Copying Pixels

| Command | Number | Words | Contents |
|---|---|---|---|
| `lrectread_p`, `lrectread_f` | `u.hi 87`, `86` | 6, 8 | Width, height, *x*, *y*; the second form adds the number of components and 1 if the image is convolved; height – 1, width – 1 |
| `rectread` | `u.hi 80` | 6 | The same for pixels of 16 bits |
| `readpixels`, `readrgb` | `u.hi 81`, `82` | 2 | Number of pixels from the character position; the number less 1 |
| `rectcopy_p` | `u.hi 89` | 8 | Width, height; *x* and *y* of the source; *x* and *y* of the destination; height – 1, width – 1 |
| `rectcopy_f` | `u.hi 88` | 10 | The same, with the number of components and the convolution flag before the last two words |

The pixels of a read go to a page that the program shares with the pipe, if they fit in it. For
reads of more than 2047 words (4095 words with IRIX 6.5 on Onyx systems), the kernel locks the
program's buffer in memory and sets up an output DMA. [Chapter 15, “Graphics Contexts, Feedback, and
Queries”](15-contexts.md) describes both ways.

## Textures

<!-- ix texture: commands; texdef2d(); texbind(); glTexImage2D(); texture image: loading -->
A texture is used in three steps. The library converts and loads the image, loads the filter tables
if there are any, and *binds* the texture, which means that it sends the values of the texture
registers. The library, or on OpenGL systems the kernel and the library together, decides where each
texture is placed in texture memory (see [Chapter 16, “The Kernel Driver”](16-driver.md)).

### Loading

[Table 14-19](#tab-cmd-texload) shows the header of `textureload`. The texels must be in the
internal format and in the order of texture memory (see [“Order of the
Texels”](09-fragments.md#order-of-the-texels)). The library does this conversion once, when the
program defines the texture, and keeps the result.

<!-- table w=46,* tight -->
<a id="tab-cmd-texload"></a>**Table 14-19** Header of `textureload` (`u.hi 5E`)

| Words | Contents |
|---|---|
| 0 | Bank in bit 20 |
| 1 | Offset in the bank, in units of 2 words |
| 2 | 3, for bits 22:21 of register 0x3010 |
| 3 | Number of data words that belong to the texture |
| 4, 5 | Width and height |
| 6 | Texel format: 1 `I_16`, 2 `I_12A_4`, 3 `IA_8`, 4 `RGB_5`, 5 `RGBA_4`, 6 `IA_12`, 7 `RGBA_8`, 8 `RGB_12`, 9 `RGBA_12` |
| 7, 8 | Not used, normally 0; order word 0x02461111 |
| 9 | Number of data words that follow, a multiple of 32 |
| 10 | Number of blocks of 32 words, less one |
| 11 | 31 |
| 12 on | The texels |

<!-- ix nocopytextureload command; framebuffertextureload command -->
Two other commands leave the conversion to the Geometry Engines:

* `nocopytextureload` (`u.hi 5F`, 39 words and the image) loads an image in the program's own
  format. OpenGL uses it since patch 918 for IRIX 5.3, and in IRIX 6.2 and later. The Geometry
  Engines can also write the converted texels back to a buffer of the library, which sends them with
  `textureload` if the texture must be loaded again.
* `framebuffertextureload` (`u.hi 60`, 26 words) takes the texels from the frame buffer. It is
  followed by `feed_cp_from_gef`, like a copy. **fbsubtexload()**, **glCopyTexImage2DEXT()** and
  **glCopyTexSubImage2DEXT()** use it, and also **texdef2d()** with the property
  `TX_FRAMEBUFFER_SRC`.

The commands `u.hi 64` through `67` load the tables of the sharpen, detail and bicubic filters, and
`u.hi 62` and `63` load a texture lookup table.

### Binding

<!-- ix texturing command; tevdef(); glTexEnv(); load_pgs_reg command -->
The command `texturing` (`u.lo 6D`) has 30 data words. Words 0, 2 and 3 are for the Geometry
Engines. The others are the values of texture registers on the raster memory boards, in the order of
[Table 14-20](#tab-cmd-bind). The Geometry Engines broadcast them as passthrough words.
`texturing_off` (`u.hi 5D`) disables textures.

<!-- table w=46,86,* tight -->
<a id="tab-cmd-bind"></a>**Table 14-20** Data Words of `texturing`

| Word | Register | Contents |
|---|---|---|
| 0 | – | Flags for the Geometry Engines |
| 1 | 0x7200 | Internal format |
| 2, 3 | – | Factors for *s* and *t*: 1.0, or the number of tiles in each direction for a texture with the property `TX_TILE` |
| 4 | 0x1003 | Width of a strip; for a three-dimensional texture, also the number of slices that are interleaved† |
| 5 | 0x1005 | Size and last level |
| 6, 7 | 0x1006, 0x1007 | Place of a tile in the whole texture, for the property `TX_TILE`; otherwise 0 |
| 8–10 | 0x1008–0x100A | Wrapping or clamping of *s*, *t* and *r* |
| 11 | 0x300B | Filters |
| 12 | 0x3010 | Bank and place of level 0 |
| 13–25 | 0x1011–0x101D | Places of the other levels |
| 26 | 0x101E | Place of the detail texture, or of the odd columns of a texture for the bicubic filter |
| 27 | 0x2001 | Form of the shadow comparison: 1 less or equal, 0 greater or equal |
| 28 | 0x4184 | Texture environment |
| 29 | 0x418F | 1 if the texture environment leaves the alpha of the fragment as it is |

`load_pgs_reg` (`u.hi 9D`) changes a single one of these registers, or one of the registers for the
fragment modes, and `load_pgs_reg_field` (`u.hi 9E`) some of its bits. Their first data word is an
index into a table of register addresses. The microcode keeps a copy of each register, so that the
fields can be combined. OpenGL's library has three more commands, which send the registers that
depend on one call: `opengl_texenv` (`u.lo D4`), `opengl_texparameter` (`u.lo D7`) and
`opengl_teximage_0` (`u.lo DA`).

Texture coordinate generation is a function of the Geometry Engines. `texgen_def` (`u.hi 6A`)
contains the coordinate, the mode (2 contour, 3 linear, 4 sphere map) and a plane equation, and
`texgen_enab` (`u.hi 69`) turns it on. OpenGL uses `opengl_texgen6` and `opengl_texgen3` (`u.lo AB`,
`AC`).

## Evaluators

<!-- ix evaluator: commands; glMap1(); glMap2(); nurbssurface(); bgnsurface() -->
Curves and surfaces are evaluated in the Geometry Engines. A surface is defined by
`setup_evaluator2` (`u.hi 0E`), with eight words: the target (0 vertex, 1 texture, 2 color, 3
normal), the number of coordinates, the orders in *u* and *v*, and the ranges of *u* and *v*. The
control points follow, one command for each: `eval_data1f` (`u.hi BF`), or `eval_data2f` through
`eval_data4f` (`u.hi 0F` through `11`). `setup_evaluator1` (`u.hi B9`) does the same for curves,
with five words. `disable_evaluator` (`u.hi F2`) turns a map off.

A vertex on the curve or surface is requested by its parameters: `e1f` (`u.lo 76`, *u*) or `e2f`
(`u.lo 39`, *u* and *v*). The Geometry Engine computes the position, and the color, texture
coordinates and normal if there are maps for them. It then treats the result as a vertex.
**glEvalMesh2()** sends strips of such vertices.

The NURBS surfaces of the IRIS GL use the same commands. The library divides a surface into patches
and triangles, and trims it. It sends the patches as maps, and the triangles as meshes that begin
with `eval_bgntmesh` (`u.lo 07`) and contain only parameters. `surfend` (`u.hi 05`) ends the
surface.

## X Server Commands

<!-- ix X server: device dependent layer; graphics context: X server -->
The device-dependent layer of the X server draws with its own commands. They bypass the
transformations: a Geometry Engine receives a box or a span and passes it to the Triangle Bus with
little more than a conversion of the coordinates. [Chapter 17, “The X Server and the Graphics
Libraries”](17-libraries.md) describes the program; this section describes the commands.

### Graphics Contexts

<!-- ix x_load_gc command; x_select_gc command; x_load_stipple command; stipple: X server -->
The Geometry Engines keep a cache of X graphics contexts (GCs). The server loads a GC with
`x_load_gc` (`u.lo C0`) into one of 257 slots, and selects it later with `x_select_gc` (`u.lo C3`),
a single word. Slot 0 is for the server's own drawing. The other 256 are assigned to the GCs that
were used most recently. [Table 14-21](#tab-cmd-gc) shows the data words.

<!-- table w=46,* tight -->
<a id="tab-cmd-gc"></a>**Table 14-21** Data Words of `x_load_gc`

| Word | Contents |
|---|---|
| 0 | Slot |
| 1 | Plane mask |
| 2, 3 | Foreground and background pixel |
| 4 | Logical operation (`GXcopy`, for example) |
| 5 | Line width |
| 6 | Visual: which planes and which format the pixel values have |
| 7, 8 | Position of the window |
| 9, 10 | Origin of the pattern |
| 11 | Fill style |
| 12, 13 | Foreground and background of a tile |
| 14, 15 | Mask for the words of a pixel, derived from the plane mask |
| 16 | Mask for color index windows |
| 17 | Buffer in the upper half, drawing mode in the lower |
| 18 | Pattern control |
| 19–22 | Clipping rectangle |
| 23, 24 | The clipping rectangle as two raster scissor words |
| 25, 26 | Origin of the pattern in raster coordinates |

A second cache has room for 152 stipple patterns of 32 × 32 pixels. `x_load_stipple` (`u.lo C1`)
contains the slot and 32 rows, the top row first. `x_select_stipple` (`u.lo C4`) selects one.

Two commands change the selected GC for a short time. `x_cliprect` (`u.lo C6`) sets another scissor,
and with 0xFFFFFF as its first word restores the one of the GC. `x_misc` (`u.lo C7`) contains a
selector and a value: 1 turns the pattern on or off, 2 changes the plane mask, 3 the color, 5 the
origin of relative coordinates, 6 the pixel words that a read delivers, and 7 the buffer.

### Drawing

[Table 14-22](#tab-cmd-xdraw) lists the drawing commands. A point is one word, (*x* << 16) | *y*,
and a size is (*width* << 16) | *height*.

<!-- table w=130,72,48,* wide tight -->
<a id="tab-cmd-xdraw"></a>**Table 14-22** Drawing Commands of the X Server

| Command | Number | Words | Contents |
|---|---|---|---|
| `x_fillbox`, `x_fillbox4` | `u.lo DD`, `DE` | 4, 16 | One or four boxes: *x*1, *y*1, *x*2, *y*2 |
| `x_fillrect`, `x_fillrect4` | `u.lo DB`, `DC` | 2, 8 | One or four rectangles: point and size, relative to the window |
| `x_fillspan`, `x_fillspan4` | `u.lo C9`, `CA` | 2, 8 | One or four spans: point and width |
| `x_segment` | `u.lo D2` | 2 | A sloping line of one pixel width: two points |
| `x_point`, `x_point8` | `u.lo CD`, `CE` | 1, 8 | Points relative to the window |
| `x_dot` | `u.lo D0` | 2 | One point: *x*, *y* |
| `x_ppoint8` | `u.lo CF` | 9 | A point, and eight points relative to their predecessors |
| `x_circlepat`, `x_circle` | `u.lo 53`, `54` | 2 | Shape of a small circle: diameter, filled; its place: *x*, *y* |
| `x_imagetext`, `x_polytext` | `u.lo E1`, `E2` | 9 + *n* | A line of characters of the same width |
| `x_glyph_backrect` | `u.lo E3` | 4 | Background of a line of text |
| `x_glyph` | `u.lo E4` | 7 + *n* | A single character of any width |
| `x_drawmonoimage` | `u.lo E0` | 9 + *n* | Image with 1 bit for each pixel, drawn in the foreground and background colors |

Wide lines, dashed lines and large filled arcs are divided into spans by the server, and large arcs
of zero width into points.

<!-- ix text: X server; x_imagetext command -->
**Text** has two paths. For fonts with characters of a fixed width, the server combines the rows of
several characters in each word: five characters if they are up to 6 pixels wide, four up to 8,
three up to 10, two up to 16, and one up to 32 pixels. A whole line of a terminal window is then a
single command, `x_imagetext` or `x_polytext`. Its header contains the position, the size of a
character, and the numbers of words, groups and characters. For other fonts, one `x_glyph` command
is sent for each character. A setup command precedes each path: `x_text_init` (`u.hi C2`) or
`x_glyph_init` (`u.hi C3`). The second path is closed by `x_glyph_end` (`u.hi C6`). In the same way,
`x_monoimage_init` (`u.hi C1`) precedes `x_drawmonoimage`.

**Images** are sent with the commands of the graphics libraries: `lrectwrite_p` for **XPutImage()**,
`lrectread_p` for **XGetImage()**, and `rectcopy_p` for **XCopyArea()**. Before each of them,
`x_pixels_init` (`u.hi C4`) tells whether the window contains RGB values or color indexes.

### Window Planes and Color Maps

<!-- ix x_wid command; display ID: commands; clip ID: commands; color map: commands -->
`x_wid` (`u.lo E6`) fills a box in the window planes. Its data words are an operation, a value and
the first and last column and row. The scissor does not apply to it. [Table 14-23](#tab-cmd-wid)
lists the operations.

<!-- table w=82,* tight -->
<a id="tab-cmd-wid"></a>**Table 14-23** Operations of `x_wid`

| Operation | Effect |
|---|---|
| 0x01, 0x02 | Writes a display ID to the normal or the overlay planes |
| 0x11, 0x12, 0x14 | Writes a clip ID for the normal, the overlay or the underlay planes |
| 0xC1, 0xD1 | Marks the normal planes as opaque, or removes the mark† |
| 0xD2, 0xF2 | Clears the flags, or the colors, of the overlay planes |
| 0xE4, 0xF4 | Enables or disables the underlay planes† |
| 0xF8 | Clears the popup planes |

The commands for color maps lead to the display generator instead of the frame buffer. `x_bgncmap`
(`u.lo E7`) contains the index where the map begins, and each `x_cmap` (`u.lo E8`) the index of an
entry and the colors from there on. `x_endcmap` (`u.lo E9`) ends the series. The words go to the
HLIST of the display generator, which carries out a few of them in each horizontal blanking
interval. `x_setcmap` (`u.lo EA`) changes an entry of the display ID table: its number and two
values that select the color map and the pixel format. [Chapter 11, “The Display
Generator”](11-dg2.md) describes the tables.

When the server starts, `x_xinit` (`u.hi C0`) tells the microcode the width and height of the
screen, the number of 16-bit words in a pixel, and the arrangement of the tiles. The screen is
cleared.

## Privileged Commands

<!-- ix privileged commands -->
The kernel alone can send the commands of the region `p.hi`. The PROM and **gfxinit**, which run
without a kernel or with its help, use them too. [Table 14-24](#tab-cmd-priv) gives an overview.

<!-- table w=226,150,* wide tight -->
<a id="tab-cmd-priv"></a>**Table 14-24** Groups of Privileged Commands

| Commands | Purpose | Described In |
|---|---|---|
| `init_cp`, `init_ge`, `ge_bootstrap`, `ge_load`, `ge_goto` (`p.hi 01`–`05`), microcode load (`p.hi F7`) | Loading and starting the microcode | [“Graphics Initialization”](13-microcode.md#graphics-initialization) |
| `kcomm_setup`, `gef_intr`, `checkpipesync` (`p.hi 0B`, `0A`, `08`) | Messages from the Geometry Engines | [“Messages to the Kernel”](03-mpg.md#messages-to-the-kernel) |
| `init_context`, `switch_context`, `act_context`, `deact_context` and others (`p.hi 0C`–`0E`, `13`–`1B`, `FD`, `FE`) | Context switching | [Chapter 15, “Graphics Contexts, Feedback, and Queries”](15-contexts.md) |
| `start_pickfeed`, `finish_pickfeed` (`p.hi 11`, `12`) | Buffers for feedback, selection and large reads | [Chapter 15, “Graphics Contexts, Feedback, and Queries”](15-contexts.md) |
| `ge_page`, `ge_pageload`, `ge_pagekey` (`p.hi 09`, `0F`, `20`) | Paging the memory of the Geometry Engines | [Chapter 16, “The Kernel Driver”](16-driver.md) |
| `validateclip` (`p.hi 1D`) | Position, size and clipping of the window | [Chapter 15, “Graphics Contexts, Feedback, and Queries”](15-contexts.md) |
| `dispmode`, `retrace_seqid`, `opengl_validate_bank` (`p.hi 1E`, `1F`, `37`); since patch 918 also `p.hi 39` | Swapping buffers | [Chapter 16, “The Kernel Driver”](16-driver.md) |
| Filler (`p.hi FC`), input DMA (`p.hi FF`) | Input DMA | [“Input DMA”](03-mpg.md#input-dma) |
| `p.hi 21`–`32` | Diagnostics | [Chapter 18, “Diagnostics”](18-diagnostics.md) |

Four commands with numbers in the user region change the display and are sent only by the kernel:
`bgnloadcursor` and `endloadcursor` (`u.lo ED`, `EE`), and `bgnloadgamma` and `endloadgamma` (`u.lo
EB`, `EC`). The data arrives by input DMA between the two commands.

## Typical Streams

<!-- ix command stream: examples; trace: FIFO -->
The examples in this section show the order in which the three senders use the commands. Repeated
groups are in braces.

**The X server** selects a GC if it is not the current one, and draws:

```
fill       x_select_gc; x_fillbox4 …; x_fillbox
text       x_select_gc; x_cliprect {box}; x_text_init; x_imagetext;
           x_cliprect {0xFFFFFF, 0, 0, 0}
scroll     x_select_gc {0}; pixmode (6 times); x_pixels_init;
           rectcopy_p; feed_cp_from_gef; pixmode (twice)
map window x_wid {1, display ID, box}; x_wid {0x11, clip ID, box}
```

**An IRIS GL program** draws a frame of lighted objects in double buffer mode:

```
loadbanks {back buffer}
cpack; clear; zbuffer; clear
pushmatrix; rotatez; translate; light
{ pushmatrix; multmatrix; material;
  bgntmesh; { n3f; v3f } …; end; popmatrix } …
popmatrix; finish
kernel:    dispmode; retrace_seqid
```

**An OpenGL program** does the same with a texture:

```
mmode {2}; loadmatrix; multmatrix; opengl_lightf
opengl_clear {color and depth}
{ pushmatrix; multmatrix; opengl_materialf; texturing;
  GL_TRIANGLE_STRIP; { opengl_n3f; t2f; v3f } …; end;
  popmatrix } …
finish
kernel:    opengl_validate_bank; dispmode; retrace_seqid
```

The commands `dispmode` and `retrace_seqid` are the kernel's part of the swap. It sends them when it
schedules the swap for the next vertical retrace.
