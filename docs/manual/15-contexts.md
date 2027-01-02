# Chapter 15. Graphics Contexts, Feedback, and Queries

<!-- ix graphics context; context; bank: graphics context; pipe context -->
Most of the traffic between a program and the RealityEngine goes one way. This chapter describes the
parts of the microcode that have to do with the programs themselves: how several programs share one
pipe, and how a program gets an answer back. It contains these sections:

* [“What a Context Consists Of”](#what-a-context-consists-of) lists the parts of a graphics context.
* [“Switching Contexts”](#switching-contexts) follows a context off the pipe and back.
* [“Windows”](#windows) describes how the microcode learns the position of a window.
* [“Returning Data to a Program”](#returning-data-to-a-program) describes the two ways in which data
  gets back to a program.
* [“Selection”](#selection) and [“Feedback”](#feedback) describe the records that these modes write.
* [“Queries”](#queries) lists all commands that ask for an answer.
* [“Reading Pixels”](#reading-pixels) describes how pixels are returned.

The kernel's side of these operations is described in [Chapter 16, “The Kernel
Driver”](16-driver.md).

## What a Context Consists Of

<!-- ix graphics context: parts; lightweight context; heavyweight context; kernel context -->
A *graphics context* is everything that a program has set in the pipe and expects to find again the
next time it draws. The parts of a context are in different places, and the microcode saves them at
different times. [Table 15-1](#tab-ctx-parts) lists them.

<!-- table w=116,130,* wide -->
<a id="tab-ctx-parts"></a>**Table 15-1** Parts of a Graphics Context

| Part | Place | Saved |
|---|---|---|
| Modes, matrices, lights, materials, names | A *bank* in the memory of each Geometry Engine; all Geometry Engines hold the same values | Only when another context needs the bank: the *heavyweight* context, 64 KB |
| Registers and shadow RAM of the Command Processor; an open primitive, pixel transfer, or buffer | Command Processor; the Geometry Engine whose turn it is; DMA registers of the host interface | At every switch: the *lightweight* context, 157 words, or more if something is open |
| Address and state of an interrupted handler, interrupted input DMA, data words left in the FIFO | Command Processor, host interface, FIFO | At every switch: the *kernel* context, 9 words (12 on Onyx systems) and the contents of the FIFO |
| Registers of the Raster Subsystem | Fragment Generators, Image Engines | Never; the Geometry Engines write them again from the bank |
| Large tables | Paged heap of the Geometry Engines | When another context needs the pages; see [“The Paged Heap”](06-ge.md#the-paged-heap) |
| Textures | Texture memory | Never; the driver keeps a list and loads them again; see [Chapter 16, “The Kernel Driver”](16-driver.md) |

The Geometry Engines have 16 banks. The state of up to 16 programs can therefore stay in the pipe,
and a switch between two of these programs moves only a few hundred words. The program notices
nothing of a switch, except that it takes longer.

## Switching Contexts

<!-- ix context switch; switch_context command; deact_context command; act_context command -->
The kernel switches contexts when a process that draws begins to run on a processor and the pipe
still belongs to another one. It needs neither the help of the program that loses the pipe nor an
idle pipe: all commands go through the FIFO, behind the commands that the program has already
stored. [Figure 15-1](#fig-ctx-switch) shows the order of events.

![Figure 15-1](figures/ctx-switch.svg)

<a id="fig-ctx-switch"></a>**Figure 15-1** Context Switch

### Taking a Context off the Pipe

<!-- ix soft_end_fifo command; act_cp_context command; watchdog timer: context switch -->
The kernel sends these commands to save the context that is in the pipe:

1. `deact_context` (`p.hi 15`), with four words, which have room for the state of an interrupted
   input DMA. The kernel always sends zeros. If the program was in the middle of a command, the
   Command Processor suspends its handler, as described in [“Suspending a
   Handler”](05-cp.md#suspending-a-handler). It then sends one Geometry Engine the packet that is in
   progress, the three stages of shadow RAM, and its registers. This Geometry Engine writes them to
   memory as the lightweight context.
2. `soft_end_fifo` (`p.hi FE`). Data words that the Command Processor finds in the FIFO before this
   command belong to the interrupted command. They have been collected in packets of 32 words and
   follow the kernel context to memory. The Geometry Engine then completes the header of the kernel
   context with the number of words in each part.
3. `gef_intr` (`p.hi 0A`) with the message code `DEACT`. The message tells the kernel that both
   blocks are in memory.
4. `checkpipesync` (`p.hi 08`), twice, with words that never occur in a program's data. The command
   separates the streams of the two programs.†

IRIX 5.3 and IRIX 6.2 do not wait for the message. They send the commands for the next context at
once. Only when the first context is to return, and its message has not arrived yet, does the kernel
put the process to sleep. IRIX 6.5 on Onyx systems waits for the message before it sends the
commands for the next context. With each deactivation the kernel starts a timer of 60 seconds. If
the time runs out, the pipe is regarded as dead; see [Appendix H, “Error Messages”](h-messages.md).

[Figure 15-2](#fig-ctx-save) shows the blocks in memory. The lightweight context consists of
commands in the form that is described in [“In-Band Commands”](14-commands.md#in-band-commands), and
thus restores itself when it is sent back. The command `act_cp_context` (`p.hi 19`) is always there:
its number, 0x319 (0x3ED on Onyx systems), and 156 words. If the Geometry Engine holds vertices of
an open primitive, or if a buffer is open, `act_current_context` (`p.hi 18`) comes first, once for
every 32 words of this state. If a pixel transfer is in progress, `pixel_restore` (`p.hi 17`)
follows with the position that it has reached.

![Figure 15-2](figures/ctx-save.svg)

<a id="fig-ctx-save"></a>**Figure 15-2** Saved Context in Main Memory

### Putting a Context on the Pipe

<!-- ix soft_end_activate command; checkpipesync command; context switch: activation -->
A context whose bank is still in the pipe returns with these commands:

1. `switch_context` (`p.hi 14`) with the number of the bank. All Geometry Engines change to this
   bank.
2. `validateclip` (`p.hi 1D`), if the window has changed in the meantime; see [“Windows”](#windows).
   For a window of OpenGL the kernel then tells the Geometry Engines which bank is on display, with
   `p.hi 37` and, since patch 918, `p.hi 39`.
3. `act_context` (`p.hi 16`) with a word other than 0. The Geometry Engines write all registers of
   the Raster Subsystem that belong to the context, from the raster scissor to the bank of the frame
   buffer.
4. The filler command (`p.hi FC`) and an input DMA of the lightweight context. The words arrive as
   the in-band command `act_cp_context`, with which the Command Processor reloads its registers and
   its shadow RAM, and the packet in progress in every Geometry Engine.
5. `soft_end_activate` (`p.hi FD`) with the saved `PC` and `RESTART`. If a handler was suspended, it
   continues here. The kernel then stores the words that were left in the FIFO. They have been saved
   in pairs, each with a flag that tells whether the word is data or the number of a command.

On Onyx systems the FCG takes part in the switch, because it counts the data words of each command.
The kernel writes the first command not into the FIFO but into the register `IDMA_CNTL`, together
with the *unstoppable* and *passthrough* bits. The FCG adds seven words with its own state, and
passes every word that is left as a pair of the word and its privilege bit.† [Chapter 4, “The Onyx
Host Interface: F Chip and FCG”](04-fcg.md) describes these bits.

> **Note:** A command can be interrupted at any data word. A handler must not keep anything in a
> place that `deact_context` does not save.

### New Contexts

<!-- ix init_context command; rdata page: setup; graphics context: creating -->
For a context that has never been in the pipe, the kernel sends `switch_context`, and then the
following commands in place of the other steps:

* `init_context` (`p.hi 13`) with 1 for a context of IRIS GL and 0 for one of OpenGL. The Geometry
  Engines clear the bank and set the defaults. For some commands they also select the routines,
  because the two libraries share a number of commands whose effects differ, such as those for the
  name stack.
* `act_context` with the word 0x12345678.
* `klight_setup`, `light_setup`, and `rdata_setup` (`p.hi 0D`, `0E`, `0C`). Each has three words:
  the address of a page list, the offset, and the size in words. On Onyx systems the first word is
  0, and the second is an I/O address. They give the Geometry Engines the places of the kernel
  context, the lightweight context, and the *rdata* page. The bank keeps them.
* `soft_end_activate` with 0.

### More than Sixteen Contexts

<!-- ix store_context command; load_context command; heavyweight context: storing -->
When a seventeenth context needs a bank, the driver frees one. It sends `store_context` (`p.hi 1A`)
with an address and a size of 16,384 words. One Geometry Engine writes the bank to memory and
reports with the message `HEAVY`. The driver stores the context's pages of the heap as well. When
the context returns, `load_context` (`p.hi 1B`) sends the bank to all Geometry Engines by input DMA,
in packets of 32 words.

The driver takes the bank of the context that was used least recently; the bank of the X server is
never taken. The programs never see the number of their bank.

## Windows

<!-- ix validateclip command; window: position; window: visible rectangles; piece list -->
A program draws relative to its window, and it does not know where the window is. The kernel does,
because the X server tells it about every change. The kernel passes the position to the microcode
with the command `validateclip` (`p.hi 1D`), whose 32 words are shown in [Figure
15-3](#fig-ctx-window). It sends this command before the program continues to draw, and then
`act_context`, so that the registers of the Raster Subsystem are written again.

![Figure 15-3](figures/ctx-window.svg)

<a id="fig-ctx-window"></a>**Figure 15-3** Data Words of `validateclip`

The Geometry Engines use the words as follows:

* They add the origin of the window to all coordinates, and limit the scissor to the window. The
  origin counts from the bottom of the screen and can be negative.
* If the window is covered in part, they turn on the clip ID test with the ID in bits 5:0 of the
  first word (see [“Window Planes”](10-image.md#window-planes)). Triangles, lines, points and images
  are then drawn in the whole window, and the Image Engines reject the hidden pixels.
* They repeat a clear once for every visible rectangle, because block fills do not test the clip ID.
  If there are more than 12, the microcode clears by drawing polygons instead (see
  [“Fills”](10-image.md#fills)). The list has room for 14 rectangles; if a window has more, the
  number is 15. If the number is 0, nothing is visible, and they draw nothing.
* A pixel buffer of GLX (IRIX 6.5) has no window ID. Bits 31:24 of the fourth word contain its
  number, which the Geometry Engines add to the addresses of its color, depth, and accumulation
  buffers.

## Returning Data to a Program

<!-- ix rdata page; feedback: buffer; output DMA: to a program -->
The Geometry Engines can write to main memory by output DMA, which works with physical addresses. A
program has only virtual ones. The kernel therefore has to prepare each place in memory to which
they write. There are two kinds: a page that always exists, and a buffer that the kernel prepares
when it is needed.

### The Rdata Page

Every context has an *rdata* area of 2,048 words (4,096 words on Onyx systems from IRIX 6.2 on),
which is mapped into the program. A question and its answer do not involve the kernel, and need no
interrupt:

1. The library sends the command that asks.
2. The Geometry Engine that has its turn writes 0 to word 0 of the area, and then the answer from
   word 1 on.
3. When the last word of the answer is in memory, it writes 1 to word 0.
4. The library reads word 0 until it is not 0, and then sets it back to 0. After a number of
   attempts it gives up the processor between two reads.

The answers of OpenGL queries begin at word 2. Word 1 contains the number of values. Only the tables
of `gethistogram` and `getminmax` begin at word 1.

A program that asks has to wait until the pipe has executed all commands before the question. For
this reason, the libraries answer as much as possible from their own copies of the state.

### Buffers

<!-- ix start_pickfeed command; finish_pickfeed command; pickfeed; buffer: feedback and selection
     -->
Selection, feedback, and large reads of pixels write to a buffer that belongs to the program. The
driver provides two operations, `VENICE_START_PICKFEED` and `VENICE_FINISH_PICKFEED`, which the
libraries use together:

1. The driver locks the pages of the buffer in memory, builds a page list, and sends
   `start_pickfeed` (`p.hi 11`) with the address of the list, the offset of the buffer in its first
   page, and the size in words. One Geometry Engine loads these values into the output DMA registers
   of the host interface.
2. The library sends its commands. All Geometry Engines write their results to the DMA's data
   address. The order is that of the commands, since the Geometry Engines take turns on the output
   bus.
3. The driver sends `finish_pickfeed` (`p.hi 12`) and puts the process to sleep. A Geometry Engine
   answers with the message `PICKFEED`, which contains the number of words left in the buffer.
4. The driver unlocks the pages, and returns the number of words written and a flag that tells
   whether the buffer was too small.

The message needs the output DMA too, while the buffer is still open. The Geometry Engine changes to
the other register set with `ODMA_SWAP`, and stores to `ODMA_COUNT_SAVE`, by which the host
interface sends the count of the buffer's set as the next word of the message. [“The Two Register
Sets”](03-mpg.md#the-two-register-sets) describes the two sets.

A program can have one buffer open. It can cover up to 4095 pages, and it must begin on a word
boundary. If a context switch happens while a buffer is open, the position and the count become part
of the lightweight context, and return with it.

## Selection

<!-- ix selection; picking; pick(); gselect(); glRenderMode(); name stack; hit record -->
In selection mode, nothing is drawn. The Geometry Engines transform and clip the primitives as
usual. If any part of a primitive remains after clipping, they record a *hit*. The mode is part of
the state; [Table 15-2](#tab-ctx-modes) lists the commands.

<!-- table w=126,60,* wide tight -->
<a id="tab-ctx-modes"></a>**Table 15-2** Commands for Selection and Feedback

| Command | Number | Routine and Effect |
|---|---|---|
| `pick` | `u.hi 49` | **gselect()**, **pick()**: 2 turns selection on; **endselect()**, **endpick()**: 0 turns it off |
| `feedback` | `u.hi 48` | **feedback()**: 1 turns feedback on; **endfeedback()**: 0 turns it off |
| `passthrough` | `u.hi 98` | **passthrough()**: writes the word to the feedback buffer |
| `opengl_render_mode` | `u.lo E5` | **glRenderMode()**: `GL_RENDER`, `GL_FEEDBACK`, or `GL_SELECT` |
| `opengl_feedback_type` | `u.lo BB` | **glFeedbackBuffer()**: the type of the vertices |
| `opengl_passthrough` | `u.lo B6` | **glPassThrough()** |
| `opengl_feedback_drawother` | `u.lo BC` | The record of a bitmap or pixel rectangle in feedback mode |
| `initnames`, `loadname`, `pushname`, `popname` | `u.lo B7`–`BA` | The name stack, for both libraries |

The matrix for picking is made by the library. **pick()** multiplies the projection by a scale and a
translation that spread a small region around the cursor over the whole viewport.
**gluPickMatrix()** does the same for OpenGL. In selection mode the microcode tests *x* and *y*
against 1.000375 *w* rather than *w*, so that a primitive exactly at the edge is hit. Points of IRIS
GL, and its character position, which counts as a point, are tested as pixels of the viewport
instead.

### Hit Records of IRIS GL

A Geometry Engine writes a record when it finds the first hit after a change of the name stack. The
record consists of 16-bit values, as [Figure 15-4](#fig-ctx-hits) shows: the depth of the stack, a
sequence number, and the names from the bottom of the stack up. A last half word of 0 fills the
record to a full word.

![Figure 15-4](figures/ctx-hits.svg)

<a id="fig-ctx-hits"></a>**Figure 15-4** Hit Records

Primitives with the same names go to several Geometry Engines, and each of these writes its own
record. The *sequence number* solves this. It increases with every change of the name stack, in all
Geometry Engines alike, so that the library can drop a record whose number is the same as that of
the record before. The library removes the numbers from the buffer, and returns the number of hits.
If the buffer was too small, the result is negative.

The name stack holds up to 512 names. **pushname()** and **popname()** have no effect outside of the
selection mode.

### Hit Records of OpenGL

OpenGL needs one record for each change of the name stack, and the smallest and the largest depth of
all primitives that were hit since the last one. The command that changes the stack sends the record
of the names before, and so does **glRenderMode()**. Each Geometry Engine with a hit sends a record
of its own. The library joins the records that have the same sequence number in the first word,
takes the smallest and the largest depth of them, and drops the number. The depth is *z* after the
division by *w*, in the range from 0 to 1, multiplied by 2<sup>32</sup> – 1. The range that
**glDepthRange()** has set is not applied.

The name stack holds 256 names of 32 bits. **glPushName()** and **glPopName()** report
`GL_STACK_OVERFLOW` and `GL_STACK_UNDERFLOW` without any other effect. **glLoadName()** with an
empty stack reports `GL_INVALID_OPERATION` since patch 918. Before this patch, it stores the name as
the first one.

## Feedback

<!-- ix feedback; feedback(); glFeedbackBuffer(); passthrough() -->
In feedback mode, the Geometry Engines write the vertices of each primitive to the buffer after
clipping, instead of sending words to the Triangle Bus. All values are 32-bit floating point
numbers. [Table 15-3](#tab-ctx-feedback) shows the records. Polygons and meshes arrive as the
triangles into which the Geometry Engines have divided them. The library does not join them again.
In OpenGL, the mode of **glPolygonMode()** counts: an outlined polygon gives a line for each visible
edge, and a polygon drawn as points gives a point for each corner. IRIS GL's feedback ignores
**polymode()**.

<!-- table w=96,164,* wide tight -->
<a id="tab-ctx-feedback"></a>**Table 15-3** Feedback Records

| Record | First Word | Contents |
|---|---|---|
| **IRIS GL** | | |
| Point | `FB_POINT` 95.0 | 11.0; 11 values |
| Line | `FB_LINE` 113.0 | 22.0; two times 11 values |
| Triangle | `FB_POLYGON` 72.0 | 33.0; three times 11 values |
| **cmov()** | `FB_CMOV` 163.0 | 3.0; *x*, *y*, and *z* of the position. In IRIX 6.2, the values do not follow the position |
| **passthrough()** | `FB_PASSTHROUGH` 176.0 | 1.0; the value |
| **OpenGL** | | |
| Point | `GL_POINT_TOKEN` 1793.0 | One vertex |
| Line | `GL_LINE_TOKEN` 1794.0 | Two vertices |
| Triangle | `GL_POLYGON_TOKEN` 1795.0 | 3.0; three vertices |
| **glBitmap()** | `GL_BITMAP_TOKEN` 1796.0 | The raster position as a vertex |
| **glDrawPixels()** | `GL_DRAW_PIXEL_TOKEN` 1797.0 | The raster position as a vertex |
| **glCopyPixels()** | `GL_COPY_PIXEL_TOKEN` 1798.0 | The raster position as a vertex |
| **glPassThrough()** | `GL_PASS_THROUGH_TOKEN` 1792.0 | The value |

The 11 values of an IRIS GL vertex are *x*, *y*, and *z* on the screen, red, green, blue, and alpha
from 0 to 4095, and *s*, *t*, *r*, and *q*.

The contents of an OpenGL vertex depend on the type that **glFeedbackBuffer()** has set, from *x*
and *y* alone to *x*, *y*, *z*, *w*, a color, and a texture coordinate. The coordinates are those of
the window, on the grid of 1/16 pixel that the Geometry Engines use. *z* goes from 0 to 1, whatever
**glDepthRange()** has set. A color has four values that are not greater than 1. In color index
mode, it has one value, which is 0.5 higher than the index.

Clears and **glAccum()** are not executed in the feedback and selection modes of OpenGL. IRIS GL's
**clear()** and **acbuf()** draw in either mode.

IRIS GL's **bbox2()** uses feedback without a buffer. The library sends `start_rdata` (`u.hi 08`),
which opens the rdata page as the feedback buffer, draws the box, and sends `finish_rdata` (`u.hi
09`). The Geometry Engine then writes the count that is left to word 0. If no feedback words have
arrived, the box is outside of the viewport.

## Queries

<!-- ix query; glGet(); getmatrix(); getcolor(); state: queries -->
[Table 15-4](#tab-ctx-irisgl) and [Table 15-5](#tab-ctx-opengl) list the commands to which a
Geometry Engine answers in the rdata page.

<!-- table w=112,50,* wide tight -->
<a id="tab-ctx-irisgl"></a>**Table 15-4** Queries of IRIS GL

| Command | Number | Answer |
|---|---|---|
| `get_graphics_info` | `u.hi 0B` | 1. The library sends this command first, and waits until the pipe answers |
| `getcolor` | `u.hi 6B` | The current color index, or the current color with 8 bits each for red (bits 7:0), green, blue, and alpha. With lighting, the color is that of the last normal vector |
| `getgpos` | `u.hi 6C` | The current graphics position in clip coordinates, 4 values |
| `getcpos` | `u.hi 6D` | The current character position: *x* and *y* on the screen, and the depth |
| `getmatrix` | `u.hi 6E` | 16 values. In the mode `MSINGLE`, the matrix on top of the stack; otherwise, the product of the viewing and projection matrices. **getmatrix()** uses this command only in the mode `MSINGLE`, and one of the next three in the other modes |
| `getvmatrix` | `u.hi 6F` | The viewing matrix |
| `getpmatrix` | `u.hi 70` | The projection matrix |
| `gettmatrix` | `u.hi 71` | The texture matrix |
| `getscrbox` | `u.hi A1` | Left, right, bottom, and top of the region to which drawing is clipped |

<!-- table w=136,62,* wide tight -->
<a id="tab-ctx-opengl"></a>**Table 15-5** Queries of OpenGL

| Command | Number | Answer |
|---|---|---|
| `opengl_getv` | `u.hi E7` | The value of a state variable for **glGetFloatv()** and its relatives. The data word is the name of the variable |
| `opengl_get_current` | `u.hi EE` | The current values of [Table 15-6](#tab-ctx-current) |
| `opengl_get_error` | `u.hi E8` | The first error since the last question |
| `opengl_get_light` | `u.lo 7C` | A parameter of a light. Positions and directions are in eye coordinates |
| `opengl_get_material` | `u.lo 7D` | A parameter of a material |
| `opengl_get_tex_gen` | `u.lo 7E` | A parameter of texture coordinate generation |
| `opengl_get_clip_plane` | `u.hi E2` | A clipping plane in eye coordinates, 4 values |
| `opengl_get_polygon_stipple` | `u.hi ED` | The stipple, 32 words |
| `gethistogram`, `getminmax` | `u.hi 91`, `93` | The table of every Geometry Engine, one after the other. The library adds or compares them |
| – | `u.hi 2A` | From IRIX 6.2 on: 1 if a zoomed copy can be made in the pipe, or 0 if its destination overlaps its source. The library then copies through main memory |
| `finish` | `u.hi 72` | Nothing; the library waits for word 0 |

The library keeps a table with an entry for every name that the **glGet()** routines accept. The
entry tells whether the library itself or the Geometry Engines know the value, the number of values,
and their format. Of the names in IRIX 5.3, 100 are answered by the library, 49 by a routine, and
106 by the Geometry Engines, which know 139 names in IRIX 6.5. The Geometry Engines return floating
point numbers, integers, or double precision numbers with the low word first. The library converts
them to the type that the program wants.

<!-- table w=54,46,* tight -->
<a id="tab-ctx-current"></a>**Table 15-6** Answer to `opengl_get_current`

| Offset | Values | Contents |
|---|---|---|
| 0x00 | 4 | Color |
| 0x10 | 1 | Color index |
| 0x14 | 3 | Normal vector |
| 0x20 | 4 | Texture coordinate |
| 0x30 | 4 | Raster color |
| 0x40 | 1 | Raster color index |
| 0x44 | 4 | Raster texture coordinate |
| 0x54 | 4 | Raster position |
| 0x64 | 1 | Raster position valid |
| 0x68 | 1 | Raster distance |
| 0x6C | 1 | Edge flag |

Errors that the library finds itself are sent down the pipe too, with `opengl_set_error` (`u.lo
AD`). **glGetError()** can thus report the first error in the order of the commands, whether the
library or a Geometry Engine has found it.

> **Note:** In IRIX 5.3, `opengl_get_tex_gen` returns the defaults of OpenGL rather than the current
> values.

## Reading Pixels

<!-- ix reading pixels; lrectread(); glReadPixels(); XGetImage(); VENICE_DMAREAD request -->
Reading pixels takes two commands. The first describes the rectangle, as
[“Images”](14-commands.md#images) shows, and makes the Raster Subsystem send the pixels to the
Command Processor. The second, `feed_cp_from_gef` (`u.hi FF`), starts the handler that hands them
out to the Geometry Engines. [“Reading Pixels Back”](05-cp.md#reading-pixels-back) and [“Reading
Pixels”](10-image.md#reading-pixels) describe the path of the data.

The Geometry Engines convert the pixels to the format that the program wants, and pack them into
words in the order in which they arrive. The bottom row is first, unless the program has set
`PM_TTOB`. Every row begins with a new word, except for **rectread()**, whose rows follow each other
without a gap. The packer in the host interface joins pixels of less than 32 bits.

The answer of `readpixels` and `readrgb`, which read one row from the character position, begins
with the number of pixels. It is 0 if the character position is not valid.

Results that fit into the rdata area go there. For larger ones, the library calls the driver's
`VENICE_DMAREAD` operation with an address and the commands for the pipe, which are the read command
and `feed_cp_from_gef`. IRIS GL and the X server divide a large rectangle into parts of whole rows,
and call the operation for each part. The driver locks the memory, sends `start_pickfeed`, the
commands, and `finish_pickfeed`, and waits for the message. A Geometry Engine that finds an open
buffer when it sets up a read writes to this buffer instead of the rdata page. It then does not
write word 0.

X's **XGetImage()** uses the same commands. The X server also reads pixels without interpretation.
It reads each row five times, and selects two words of the pixel with `x_misc` before each read.
From these ten words, it finds the color that is visible at a place where windows of several depths
overlap.
