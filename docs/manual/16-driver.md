# Chapter 16. The Kernel Driver

<!-- ix kernel driver; venice.a; driver -> kernel driver -->
A RealityEngine pipe serves many processes at the same time, although it can execute the commands of
only one. The kernel hands the pipe from process to process, moves data by DMA, places textures,
swaps buffers at the vertical retrace, and stops programs that run ahead of the pipe. This chapter
describes how it does this. It contains these sections:

* [“Structure of the Graphics Software”](#structure-of-the-graphics-software) describes the three
  layers of graphics code in the kernel.
* [“Opening a Pipe”](#opening-a-pipe) describes how a process gets access to a pipe.
* [“Rendering Nodes and Resources”](#rendering-nodes-and-resources) introduces the objects with
  which the kernel shares a pipe.
* [“Getting the Pipe”](#getting-the-pipe) follows a process that stores a command while the pipe
  belongs to another one.
* [“FIFO Flow Control”](#fifo-flow-control) describes how the kernel stops a process when the FIFO
  fills up.
* [“DMA Operations”](#dma-operations) lists the operations that the driver carries out by DMA.
* [“Waiting for the Pipe”](#waiting-for-the-pipe) describes messages, semaphores, and timers.
* [“Textures”](#textures) and [“Paging the Memory of the Geometry
  Engines”](#paging-the-memory-of-the-geometry-engines) describe how the driver manages the memories
  of the pipe.
* [“Swapping Buffers”](#swapping-buffers) and [“Work at the Vertical
  Retrace”](#work-at-the-vertical-retrace) describe the driver's part in the display.
* [“Errors”](#errors) describes what the driver does when the pipe stops.

The commands named in this chapter are described in [Chapter 14, “The Command Set”](14-commands.md),
and the graphics context in [Chapter 15, “Graphics Contexts, Feedback, and
Queries”](15-contexts.md).

## Structure of the Graphics Software

<!-- ix graphics layer; Rendering Resource Manager: structure; gfx_fncs structure; X server: as
     board manager; board manager -->
The graphics code of the kernel consists of three layers. [Figure 16-1](#fig-drv-layers) shows them.

* The *graphics layer* knows the graphics boards of the system and the processes that have opened
  them. It is the same for all graphics systems.
* The *Rendering Resource Manager* (RRM) decides which process may draw, and into which window. It
  is the same for all graphics systems, too.
* The *RealityEngine driver* does everything that depends on the hardware.

![Figure 16-1](figures/drv-layers.svg)

<a id="fig-drv-layers"></a>**Figure 16-1** Graphics Software and the Kernel

One process of each board is its *board manager*. This is always the X server. It alone knows the
position of all windows, and the kernel asks it when it needs that information.

The driver is the archive *venice.a* in the directory */var/sysgen/boot*. It is linked into the
kernel when **lboot** finds the board. IRIX has one version for each kind of processor board. [Table
16-1](#tab-drv-members) lists the members of the archive.

<!-- table w=112,* -->
<a id="tab-drv-members"></a>**Table 16-1** Members of *venice.a*

| Member | Contents |
|---|---|
| *venice.o* | Contexts, FIFO, DMA, interrupts, swaps, cursor, video |
| *venicetexmgr.o* | Texture memory |
| *venice3way.o* | State of a three-way transfer that a fault interrupts |
| *init_graphics.o* | Initialization of the pipe for the kernel's textport |
| *venice_tport.o* | Textport |
| *prom.o* | Microcode and video format for the textport |
| *xilinx.o* | Loading of the gate arrays on the display generator board |
| *pm.o* | Post-mortem analysis over the scan chains |

The upper layers call the driver through a table of functions, `struct gfx_fncs`. [Table
16-2](#tab-drv-functions) lists them.

<!-- table w=132,* tight -->
<a id="tab-drv-functions"></a>**Table 16-2** Functions of the Driver

| Function | Purpose |
|---|---|
| **For the graphics layer** | |
| `Info` | Copies the description of the board |
| `Attach`, `Detach` | Prepares, or ends, access by one process |
| `Initialize`, `Start` | Resets the board; makes the pipe ready after **gfxinit** has loaded the microcode |
| `Download` | Not supported; returns an error |
| `PositionCursor` | Stores a new position of the cursor |
| `Private` | Carries out a request that is specific to the board |
| `FrsInstall`, `FrsUninstall` | Connects the vertical retrace to a Frame Scheduler |
| **For the Rendering Resource Manager** | |
| `CreateDDRN`, `DestroyDDRN` | Allocates, or frees, the driver's part of a rendering node |
| `ValidateClip` | Informs the pipe of a window's position and visible rectangles |
| `MapGfx`, `UnMapGfx`, `InvalTLB` | Maps the pipe into a process, or takes the mapping away |
| `PcxSwitch` | Changes to a context that has a bank |
| `PcxSwap` | Changes to a context that has none: stores the context of a bank, and gives the bank to the new one |
| `SchedSwapBuf`, `UnSchedSwapBuf` | Schedules a buffer swap, or cancels it |
| `SchedMGRSwapBuf` | Schedules a swap of one window for the board manager |
| `SchedRetraceEvent` | Wakes a process at the next retrace |
| `SetDisplayMode` | Loads an entry of the display mode table |
| `SetNullClip` | Makes a clip list with no visible part (IRIX 6.2 and later) |
| `Suspend`, `Resume` | Called when a process leaves a processor or returns to one |

## Opening a Pipe

<!-- ix /dev/graphics; GFX_ATTACH_BOARD request; gfx_info structure; mapping of the pipe: attaching
     -->
When the system starts, the driver looks for pipes, allocates their interrupts and the *kcomm* area
in which the Geometry Engines leave their messages, and enters the boards into the hardware
inventory. It starts the pipes itself only if the console is on a graphics screen; see [“The
Textport”](13-microcode.md#the-textport).

A process that wants to draw opens the device */dev/graphics* and then uses **ioctl()** requests.
The number of a request selects the layer that answers it:

* 101 to 113: the graphics layer. [Table 16-3](#tab-drv-gfx) lists these requests.
* 1000 to 1025: the Rendering Resource Manager
* From 10000 on: the driver of the board; see [“Driver Requests”](#driver-requests)

<!-- table w=30,146,* -->
<a id="tab-drv-gfx"></a>**Table 16-3** Requests of the Graphics Layer

| No | Request | Function |
|---|---|---|
| 101 | `GFX_GETNUM_BOARDS` | Number of boards |
| 102 | `GFX_GETBOARDINFO` | Description of a board: name, size of the screen, and for RealityEngine the record `venice_info` |
| 103 | `GFX_ATTACH_BOARD` | Attaches the process to a board; the process chooses the address of the mapping |
| 104 | `GFX_DETACH_BOARD` | Ends the attachment |
| 105 | `GFX_IS_MANAGED` | Is there a board manager? |
| 106 | `GFX_INITIALIZE` | Resets the board |
| 107 | `GFX_START` | Makes the pipe ready after its microcode has been loaded |
| 108 | `GFX_DOWNLOAD` | Loads data into the board, up to 4096 bytes a call. The RealityEngine driver does not support it; **gfxinit** loads the microcode through the mapped pipe |
| 109 | `GFX_BLANKSCREEN` | Accepted, but without effect |
| 110 | `GFX_MAPALL` | Maps the whole pipe, for diagnostic programs and **gfxinit** |
| 111 | `GFX_LABEL` | Sets the name of the board |
| 112 | `GFX_REATTACH_BOARD` | Attaches again, after a **fork()** for example† |
| 113 | `GFX_SET_DIAG_FLAG` | Marks the process as a diagnostic program |

The record `venice_info` contains what **gfxinit** and the driver have found out about the pipe: the
number of Geometry Engines and raster memory boards and their revision, the pixel size and pixel
density, the number of tiles in a row, the size of a bank of texture memory, the video format, and
the address of a Multi-Channel Option. The libraries and the X server read it when they start.

Attaching reserves a range of addresses in the process, but maps nothing. The pages of the pipe are
filled in by the driver at the first access to one of them, and only while the process owns the
pipe. [“Mapping into a Graphics Process”](03-mpg.md#mapping-into-a-graphics-process) and [“Mapping
into a Graphics Process”](04-fcg.md#mapping-into-a-graphics-process) list the pages.

## Rendering Nodes and Resources

<!-- ix rendering node; pane; resources: rendering node; swap group: pane -->
The Rendering Resource Manager works with two kinds of objects:

* A *rendering node* stands for one graphics context of a program. A process can have several
  rendering nodes, but is bound to one at a time.
* A *pane* stands for one window. The kernel creates it when a rendering node is connected with the
  window for the first time. All rendering nodes that draw into the window refer to the same pane.

A rendering node needs certain *resources* before its commands may enter the pipe. It has a mask of
the resources that it requests, and a mask of those that are valid at the moment. [Table
16-4](#tab-drv-resources) lists the resources.

<!-- table w=30,68,206,* wide -->
<a id="tab-drv-resources"></a>**Table 16-4** Resources of a Rendering Node

| Bit | Resource | Becomes Invalid | Made Valid by |
|---|---|---|---|
| 0x01 | Pipe context | Another rendering node uses the pipe | A context switch |
| 0x02 | Clip | The window moves, changes its size, or is covered differently | The answer of the X server |
| 0x04 | Buffer | The program has asked for a buffer swap | The retrace at which the swap takes place |
| 0x08 | Swap buffers | The program swaps buffers in the window for the first time | The answer of the X server |
| 0x10 | Retrace | The program wants to go on only after a retrace | The retrace |
| 0x20 | Message | The program has sent a message to the X server | The answer of the X server |
| 0x40 | Read | The window that the program reads from moves or changes (IRIX 6.2 and later)† | The answer of the X server |

The pane holds what depends on the window: the serial number of the present clip list, the list
itself, the buffer that is displayed, the display mode, the swap interval, and the time of the next
swap. When the X server changes a window, it first invalidates the clip resource of the pane. The
kernel then takes the pipe away from a process that draws into that window. While the X server moves
windows about, nothing can be drawn into an old position.

The kernel and the X server talk to each other through messages. [Table 16-5](#tab-drv-messages)
lists the messages from the kernel, which reach the X server together with the input events. The X
server answers with a request.

<!-- table w=24,144,* -->
<a id="tab-drv-messages"></a>**Table 16-5** Messages to the Board Manager

| No | Message | Meaning |
|---|---|---|
| 1 | `VALIDATECLIP` | A program needs the clip list of a window |
| 2 | `VALIDATESWAPBUF` | A program needs the buffers of a window |
| 3 | `SWAP_N_CLIP` | Both |
| 4, 5 | `BINDRNTOCLIP`, `UNBINDRNFROMCLIP` | A program begins, or stops, drawing into a window |
| 6 | `FULLSCREEN` | IRIS GL **fullscrn()** |
| 7 | `ZBUFFERED` | IRIS GL **zbuffer()**; the window gets a depth buffer† |
| 8 | `DONTFREEZE` | A program does not want to be stopped while its window is not on the screen |
| 9 | `MGR_SWAPDONE` | A swap for the board manager is complete |
| 10 | `SWAP_INITIATED` | A swap has been scheduled |
| 11 | `SETDISPLAYMODE` | A program changes the display mode of a window |
| 12 | `GENLOCK_NOTIFY` | The pipe has acquired, or lost, the genlock signal (IRIX 6.2 and later) |

<!-- table w=50,148,* tight -->
<a id="tab-drv-rrm"></a>**Table 16-6** Requests of the Rendering Resource Manager

| No | Request | Function |
|---|---|---|
| 1000, 1001 | `RRM_OPENRN`, `RRM_CLOSERN` | Creates, or destroys, a rendering node |
| 1002 | `RRM_BINDPROCTORN` | Makes a rendering node current for the process |
| 1003, 1004 | `RRM_BINDRNTOCLIP`, `RRM_UNBINDRNFROMCLIP` | Connects a rendering node with a window |
| 1005 | `RRM_SWAPBUF` | Swaps the buffers of the window |
| 1006 | `RRM_SETSWAPINTERVAL` | Least number of retraces between two swaps |
| 1007 | `RRM_WAITFORRETRACE` | Holds the program back until the next retrace; IRIS GL **gsync()** |
| 1008 | `RRM_SETDISPLAYMODE` | Changes the display mode of the window |
| 1009 | `RRM_MESSAGE` | Sends a message to the board manager |
| 1010 | `RRM_INVALIDATERN` | Invalidates resources |
| 1011, 1012 | `RRM_VALIDATECLIP`, `RRM_VALIDATESWAPBUF` | The X server supplies the clip list, or the buffers |
| 1013, 1014 | `RRM_SWAPGROUP`, `RRM_SWAPUNGROUP` | Adds a window to a group of windows that swap together, or removes it (IRIX 6.5). In the header files of earlier releases, 1014 is `RRM_VALIDATEBUFFER`, which the kernel answers with an error |
| 1015 | `RRM_VALIDATEMESSAGE` | The X server releases a program that waits |
| 1016, 1017 | `RRM_GETDISPLAYMODES`, `RRM_LOADDISPLAYMODE` | Reads, or loads, entries of the display mode table |
| 1018, 1019 | `RRM_CUSHIONBUFFER`, `RRM_SWAPREADY` | For other graphics systems. RealityEngine answers with an error (IRIX 6.5) |
| 1020 | `RRM_MGR_SWAPBUF` | Swaps a window for the board manager |
| 1021–1023 | `RRM_SETVSYNC`, `RRM_GETVSYNC`, `RRM_WAITVSYNC` | Video synchronization |
| 1024 | `RRM_BINDRNTOREADANDCLIP` | Connects a rendering node with a window to draw into, and with another one to read from (IRIX 6.2 and later) |
| 1025 | `RRM_MAPCLIPTOSWPBUFID` | Returns the number of a window's entry in the display mode table (IRIX 6.5) |

[Table 16-6](#tab-drv-rrm) lists the requests.

## Getting the Pipe

<!-- ix context switch: page fault; page fault, graphics; graphics semaphore; gfxsema semaphore;
     bank: least recently used -->
A program does not ask for the pipe. It stores its commands as if the pipe always belonged to it.
The kernel makes sure that the page tables of all processes but one have no valid entry for the
pages of the pipe. The first store of any other process causes a page fault, and the fault leads to
the context switch. [Figure 16-2](#fig-drv-fault) shows the steps.

![Figure 16-2](figures/drv-fault.svg)

<a id="fig-drv-fault"></a>**Figure 16-2** Page Fault on the Pipe

1. The process waits for the *graphics semaphore* of the pipe. The process that holds this semaphore
   owns the pipe.
2. The Rendering Resource Manager compares the requested resources with the valid ones. For each one
   that is missing it does what [Table 16-4](#tab-drv-resources) says, and puts the process to sleep
   if necessary.
3. If the context is not in the pipe, the driver switches contexts, as described in [“Switching
   Contexts”](15-contexts.md#switching-contexts). A context that has lost its bank needs a new one.
   The manager takes a free bank, or the one of the context that was used least recently. The
   context of the board manager is not in this list, and so it never loses its bank.
4. When all resources are valid, the driver maps the pages of the pipe. The process returns from the
   fault and repeats its store.

A process keeps the semaphore as long as it runs. When the scheduler takes the processor away from
it, it gives the semaphore up, and any other process can take the pipe. When it runs again, and the
pipe has changed hands in the meantime, the kernel removes its mapping before the process continues.
On systems with several processors, this lazy method saves an interrupt to the other processors at
each switch.

Two states hold the semaphore while the process is asleep: a switch that has begun but is not
complete, and a FIFO that is too full for the commands of a switch.

The driver functions `Suspend` and `Resume` are called at these points. On Onyx systems, `Resume`
sets the destination of the processor's write gatherer, and `Suspend` flushes the write gatherer. If
the F chip is of revision 1, `Resume` also directs the interrupts of the pipe to the processor on
which the process runs.

## FIFO Flow Control

<!-- ix FIFO: flow control; flow control; FIFO: software low water; high-water interrupt -->
A processor can store commands faster than the pipe executes them. The program does not look at the
FIFO. The host interface compares the number of words in the FIFO with a high-water mark, and
interrupts the processor when it is reached. [Table 16-7](#tab-drv-water) lists the limits that the
driver sets.

<!-- table w=*,66,66 -->
<a id="tab-drv-water"></a>**Table 16-7** FIFO Limits of the Driver

| Limit | MPG | FCG |
|---|---|---|
| Size of the FIFO | 255 | 4,096 |
| High-water mark | 190 | 2,048 |
| Software low water | 140 | 1,500 |
| Low-water mark | 4 | 1,024 |
| Time that the handler waits | 30 µs | 30 µs |

[Figure 16-3](#fig-drv-fifo) shows what happens:

![Figure 16-3](figures/drv-fifo.svg)

<a id="fig-drv-fifo"></a>**Figure 16-3** Level of the FIFO (FCG)

1. At the high-water mark, the handler reads the number of words in the FIFO again. In most cases
   the pipe is only a little behind. If the level falls below the software low water within 30 µs,
   the program continues as if nothing had happened (*a* in the figure).
2. If it does not (*b*), the handler enables the low-water interrupt, starts a timer of 60 seconds,
   and marks the pipe as backed up. The process does not return to its program. From here on (*c*),
   the pipe drains the FIFO, and the processor can run other processes, although none that needs
   this pipe.
3. At the low-water mark (*d*), the second interrupt stops the timer and removes the mark. The
   process continues.

The distance between the high-water mark and the end of the FIFO is large enough for the words that
are still in the write buffers of the processor, and for the commands of a context switch.

The system counts both cases. **sar -g** reports the interrupts of the FIFO, and **sar -u** the time
in which the processors waited because a pipe was too full. A high value of **%wfif** means that the
program is limited by the pipe, not by the processor.

An overflow of the FIFO is an error of the driver or of the hardware. The driver treats it like a
pipe that has stopped.

## DMA Operations

<!-- ix DMA: driver; input DMA: driver; output DMA: driver; VENICE_DMAREAD request; VENICE_DMAWRITE
     request; userdma() -->
A program can have the pipe read or write its memory. The addresses in DMA lists are physical, and
the program's pages must not move during the transfer. Only the kernel can guarantee this, so all
DMA goes through the driver:

1. The driver checks the address range, and locks its pages in memory. The range must begin at a
   word boundary.
2. On MP Bus systems, it writes the physical addresses of the pages into a list. On Onyx systems, it
   enters them into the tables of the IO4 board's map RAM, and the pipe gets one I/O address; no
   list is necessary.
3. It sends the command that starts the transfer. The transfer belongs to the program's command
   stream: the commands in front of it are executed first.
4. It waits until the transfer is complete, and unlocks the pages.

Only one input DMA can be prepared for a pipe at a time. A semaphore protects the registers of the
host interface.

The preparation of a DMA takes time. For a short image, it is faster if the processor stores the
words itself, as a program does. The driver does this with the part of an image that lies in front
of the first page boundary, and with a rest that is no longer than 84 KB (IRIX 5.3 on POWER Series
systems) or shorter than 24 KB (IRIX 6.5 on Onyx systems). With IRIX 6.2 on Crimson systems, it
stores all images and textures in this way, and uses input DMA only for contexts, cursors, gamma
tables, and pages of the Geometry Engines' memory.

[Table 16-8](#tab-drv-dma) lists the operations.

<!-- table w=156,42,* wide -->
<a id="tab-drv-dma"></a>**Table 16-8** DMA Operations of the Driver

| Request | Type | Used for |
|---|---|---|
| `VENICE_DMAWRITE` | Input | Images for **lrectwrite()** and **glDrawPixels()**. With IRIX 6.2 on a Crimson, the processor stores them |
| `VENICE_DMAREAD` | Output | Results that do not fit into the rdata area. The program supplies up to 32 words of commands, which the driver sends together with the address |
| `VENICE_START_PICKFEED`, `_FINISH_PICKFEED` | Output | Buffers for selection and feedback |
| `VENICE_TEXTUREBIND`, `VENICE_SUBTEXLOAD` | Input | Textures, and parts of textures |
| `VENICE_LOAD_CURSOR`, `VENICE_LOAD_GAMMA` | Input | Cursor shapes, gamma tables |
| `VENICE_DMAPOOL` | Input | Onyx only: locks a buffer of the program, and allows the program to start input DMA from it without the kernel |
| Context switches | Both | Kernel, lightweight, and heavyweight contexts, pages of the heap |

## Waiting for the Pipe

<!-- ix semaphore: driver; timer: driver; message: waiting for; timeout: driver -->
The pipe executes the driver's commands when it reaches them, which can be long after they were
stored. Where the driver needs to know that a command has been executed, it uses a fixed method:

1. It starts a timer.
2. It sends the command, and behind it `gef_intr` with a message code, the number of the processor,
   and a number that tells the handler which record is meant.
3. It sleeps on a semaphore of this record. Signals do not wake it.
4. A Geometry Engine writes the message into the *kcomm* area and interrupts the processor. The
   handler stops the timer and releases the semaphore.

If the timer runs out first, the driver prints a message. In most cases it then declares the pipe
dead. When a timer for a retrace, for the heap, for a diagnostic program, or for `VENICE_DMAREAD`
runs out, it only releases the process that waits. [Table 16-9](#tab-drv-timers) lists the timers.
They run for 60 seconds, except for `VCSTAGE`, which has 15 seconds from IRIX 6.2 on, and
`DIAG_INTR`, whose time the program chooses.

<!-- table w=24,74,108,* wide -->
<a id="tab-drv-timers"></a>**Table 16-9** Timers of the Driver

| No | Timer | Ended by | Watches |
|---|---|---|---|
| 0 | `FIFO` | Low-water interrupt | The FIFO after a high-water interrupt |
| 1 | `VIDEO` | Vertical retrace | A swap or another event that was scheduled for a retrace |
| 2 | `DEACT` | Message `DEACT` | The lightweight context of a program that lost the pipe |
| 3 | `IDMA` | Input DMA interrupt; on Onyx, message `IDMA` | An input DMA |
| 4 | `HEAVY` | Message `HEAVY` | Storing the bank of a context |
| 5 | `DMAWRITE` | – | Reserved; the driver does not start it |
| 7 | `PICKFEED` | Message `PICKFEED` | The end of a selection or feedback buffer, or of a `VENICE_DMAREAD` operation |
| 8 | `VCSTAGE` | Message `VCSTAGE` | Words for the display generator |
| 10 | `DIAG_INTR` | The interrupt that the program expects | A diagnostic program that waits for an interrupt |
| 11 | `GEMEM` | Message `PAGE` | Storing pages of the heap |
| 12 | `MSWAPBUF` | Vertical retrace | Swaps for the board manager (IRIX 6.5) |

## Textures

<!-- ix texture memory: management; texture manager; VENICE_TEXTUREBIND request; places: texture
     memory; eviction of textures -->
Texture memory is shared by all programs. The driver decides which textures are in it, and where. A
program names the textures that it needs with the request `VENICE_TEXTUREBIND`. For each one it
passes a record with the size, the format of the texels, the address and layout of the image in the
program's memory, and room for the address in texture memory, which the driver fills in.

The driver divides each bank into *places* and keeps them in a list in the order of their addresses.
For each context the driver has a second list, with a copy of the places that belong to it. [Figure
16-4](#fig-drv-places) shows an example, and [Table 16-10](#tab-drv-places) lists the states of a
place.

![Figure 16-4](figures/drv-places.svg)

<a id="fig-drv-places"></a>**Figure 16-4** Places in Texture Memory

<!-- table w=30,78,* -->
<a id="tab-drv-places"></a>**Table 16-10** States of a Place in Texture Memory

| State | Name | Meaning |
|---|---|---|
| 0 | `FREE` | The place contains no texture |
| 1 | `UNLOADED` | The texture has been evicted. It will probably be needed again |
| 2 | `INACTIVE` | The texture is loaded, but its program is not running |
| 3 | `ACTIVE` | The texture is loaded, and can be used at any time |
| 4 | `RESERVED` | The driver has chosen the place for a texture, but has not loaded it yet |
| 5 | `ACCBUFUSE` | Reserved for an accumulation buffer; the driver does not use it |

When textures are missing, the driver proceeds as follows:

1. It looks for free places of sufficient size. Bank 0 is meant for level 0 of a mipmap and bank 1
   for level 1, but if the texture does not fit in this way, the driver tries it with the banks
   exchanged.
2. If there are not enough, it takes places from other programs. If that is not sufficient, it takes
   places of the same program, beginning with the textures that the program needs least.
3. It loads the images from the program's memory, with input DMA if the system permits it (see [“DMA
   Operations”](#dma-operations)). An image that the library has converted goes into texture memory
   as it is. OpenGL can also leave the conversion to the pipe: the driver then sends the image in
   the format of the program, and the Command Processor and the Geometry Engines convert it (see
   [“Loading”](14-commands.md#loading)).
4. It returns the addresses. The library sends them to the pipe with the texture's other registers.

The driver does not save a texture that loses its place. It has the address of the image in the
program's memory, and loads it from there again. For this purpose, the libraries keep a copy of each
image. An IRIS GL program that defines a texture with the property `TX_FAST_DEFINE` saves the time
and the memory for the copy. It must not change or free the image as long as the texture is in use.

If a program changes a part of a loaded texture with **subtexload()** or **glTexSubImage2D()**, only
that part is loaded, with `VENICE_SUBTEXLOAD`. In OpenGL, the library changes its own copy of the
image at the same time. For **subtexload()**, the driver adds the part to a list that belongs to the
texture. If this texture has to be loaded again later, the driver loads the parts in the list
instead of the image. All parts of a texture must therefore have the same size.

After a context switch the textures of the new context may have lost their places while it was away.
The driver compares the two lists, and loads what is missing before the program continues. If
several programs together use more textures than fit into texture memory, each switch causes a
number of loads.

## Paging the Memory of the Geometry Engines

<!-- ix paged heap: driver; VENICE_GEMEM_ALLOC request; page: Geometry Engine memory -->
Large tables such as histograms, lookup tables, and the attribute stack of OpenGL are kept in the
paged heap of the Geometry Engines (see [“The Paged Heap”](06-ge.md#the-paged-heap)). The library
requests pages with `VENICE_GEMEM_ALLOC` and returns them with `VENICE_GEMEM_FREE`. The pipe reports
the number of pages that its microcode offers in its first message: 28 with IRIX 5.3, 49 with IRIX
6.2, and 48 with IRIX 6.5 on Onyx systems. All Geometry Engines hold the same number.

If no page is free, the driver steals pages from other contexts:

1. For each page, it sends `ge_page` (`p.hi 09`) with the number of the page.
2. It sends `ge_pagekey` (`p.hi 20`) with the function 2 and the address of a list of host pages.
   The Geometry Engines store their pages there with output DMA. If all Geometry Engines hold the
   same data, one of them stores it.
3. It asks for the message `PAGE`, and starts the timer `GEMEM`.
4. It sends `ge_pagekey` with the function 0, which maps the pages for their new owner. (The
   function 1 removes the mapping when a context gives up the pipe or its pages.)

When the context that lost the pages gets the pipe again, the driver has to get them back. It steals
pages in turn, waits for the message, and loads the contents with `ge_pageload` (`p.hi 0F`) and an
input DMA. Pages that the library has declared read-only are never stored; the driver loads them
from the program's memory again. A page contains 1,024 words.

## Swapping Buffers

<!-- ix swap: driver; RRM_SWAPBUF request; retrace_seqid command; swap interval; dispmode command:
     swap -->
A buffer swap changes the entry of a window in the display mode table of the display generator, so
that the display reads another color buffer. This must happen between two images. [Figure
16-5](#fig-drv-swap) shows the course of a swap.

![Figure 16-5](figures/drv-swap.svg)

<a id="fig-drv-swap"></a>**Figure 16-5** Course of a Buffer Swap

1. The library completes the image, and issues the request `RRM_SWAPBUF`.
2. The Rendering Resource Manager determines the new display mode: for OpenGL, it exchanges the
   buffers in the pane; an IRIS GL program supplies the mode with the request. It invalidates the
   buffer resource, and after step 4 it removes the mapping of the pipe.
3. The driver sends the command `dispmode` (`p.hi 1E`) with the number of the window, the new mode,
   and a 1. A Geometry Engine writes a short list into the memory of the display generator, and
   enters it in the VLIST. The display generator executes this list in the next vertical blanking
   interval; see [Chapter 11, “The Display Generator”](11-dg2.md).
4. The driver increments its *sequence number* and sends it with the command `retrace_seqid` (`p.hi
   1F`). The Geometry Engine writes the number into a register of the host interface. The number
   thus follows the list through the pipe.
5. The request returns to the program at once. The program can do its calculations for the next
   image. If it draws before the retrace, it takes a page fault, and waits for the buffer resource.
6. At the retrace, the interrupt handler reads the register. All swaps with this number or a smaller
   one were entered in the VLIST before the blanking interval, and are now visible. The handler
   makes the buffer resources valid and wakes the processes that wait.

The program therefore does not wait until the pipe has finished an image. The last commands of one
image can still be in the FIFO while the program computes the next one.

**Swap interval.** A program can ask for at least *n* retraces between two swaps (IRIS GL
**swapinterval()**, OpenGL **glXSwapIntervalSGI()**). The driver counts the retraces. If the time
for the swap has come, it proceeds as described. If not, it sends `dispmode` with a 0, which leaves
the list prepared but not entered, and puts the window on a waiting list. The interrupt handler
enters the list itself, when the time comes.

**Several windows.** The X server can swap windows itself with `RRM_MGR_SWAPBUF`, one request for
each window. The kernel answers each request with the message `MGR_SWAPDONE`: with IRIX 6.5 at the
retrace at which the swap takes place, with IRIX 5.3 and 6.2 as soon as the command is in the FIFO.

**Several pipes.** Each pipe has its own retrace. If the images of several pipes are to change at
the same moment, their video must be genlocked, and the program must complete the images in time.
The IRIS GL routine **mswapbuffers()**, which can swap the buffers of the normal, overlay, and
underlay planes at the same retrace, has a mode `DUALDRAW` for two pipes that draw alternate images
for one screen. Only SkyWriter systems support it.

### Hyperpipe†

<!-- ix hyperpipe; VX2; mswapbuffers(): hyperpipe -->
The driver contains support for a *hyperpipe*: two or three pipes that draw successive images of one
program, and a video multiplexer, the VX2, that sends the video signal of one of them to the screen.
Each pipe is a member of a team; the pipe with the lowest number is the master. At a retrace the
driver looks whether the next pipe has completed its image. If so, it writes the number of that pipe
to the select control `V_DG_SWAP_BUFFER` (0xA53C) of the display generators. Bit 0 of the number
goes to pipe 1, bit 1 to pipe 2. The colors of the master's cursor go to the multiplexer. The video
formats for this purpose are in the directory *vx2* of the microcode.

## Work at the Vertical Retrace

<!-- ix vertical retrace: handler; video synchronization; cursor: driver; gamma table: driver; Frame
     Scheduler -->
Many things may change on the screen only between two images. The handler of the retrace interrupt
does them in a fixed order:

1. If a Frame Scheduler of REACT/pro uses this retrace, it interrupts the processors of the
   scheduler.
2. It completes the swaps and other scheduled events whose sequence number the pipe has reached.
3. It counts the retrace, and wakes the processes that wait for a certain count
   (**glXWaitVideoSyncSGI()**).
4. It enters the lists of delayed swaps whose time has come.
5. It writes the colors of a new cursor and enters the lists that load its shape. If there is no new
   cursor, it enters the lists that load a new gamma table.
6. It writes the new position of the cursor.

The VLIST must be finished within the vertical blanking interval, so the handler spreads large
transfers over several retraces. A cursor of 64 × 64 pixels, for example, consists of lists of 64
words, of which four are entered at each retrace. When a format provides two interrupts for each
image, an *alternate* video interrupt comes in the second field, and does only the first four steps.

The position of the cursor does not need the X server. The input layer of the kernel calls the
driver's function `PositionCursor` for each movement of the mouse. The function stores the position,
and the handler writes it to the cursor chips at the next retrace. The X server loads the shapes in
advance with `VENICE_LOAD_CURSOR`. The driver keeps up to 32 of them in the memory of the display
generator, and `VENICE_SELECT_CURSOR` changes from one to another without a transfer.

## Errors

<!-- ix errors: driver; post-mortem; dead pipe; venice_reset variable -->
When the FIFO overflows, or when a timer runs out that watches the FIFO, a context, an input DMA, a
feedback buffer, or the display generator, the driver regards the pipe as dead:

1. It prints a message with the number of the pipe and the reason; see [Appendix H, “Error
   Messages”](h-messages.md).
2. It reads the state of the boards over the scan chains and prints it: the number of words in the
   FIFO, the ready signals between the chips on the raster memory boards beside the values of an
   idle pipe, the word that the host interface offers to the Command Processor, and the handshake
   signals between the Command Processor, the Geometry Engines, and their output chips. This works
   even when no chip responds to its registers.
3. If the kernel variable `venice_reset` is set, it resets the pipe.
4. It sends the signal `SIGKILL` to all processes that use the pipe. The X server is one of them.
   When it is started again, **gfxinit** loads the microcode into the pipe anew.

The messages of the Geometry Engines are treated less severely. A message with the code `PRINTF`
contains a text, which the driver prints on the console and in the system log.

## Driver Requests

<!-- ix ioctl() requests: driver -->
[Table 16-11](#tab-drv-ioctl) lists the requests that the RealityEngine driver itself answers. The
number is the value of `VENICE_BASE`, 10000, plus the number in the table.

<!-- table w=42,164,* wide tight -->
<a id="tab-drv-ioctl"></a>**Table 16-11** Requests of the RealityEngine Driver

| No | Request `VENICE_…` | Function |
|---|---|---|
| 0, 1 | `DMAREAD`, `DMAWRITE` | Output DMA, input DMA |
| 2, 3 | `LOAD_CURSOR`, `SELECT_CURSOR` | Loads a cursor shape; selects shape, hot spot, and colors, or a crosshair |
| 4 | `SETDISPLAYMODE` | Reserved; `RRM_SETDISPLAYMODE` has taken its place |
| 5, 6 | `START_PICKFEED`, `FINISH_PICKFEED` | Opens and closes a buffer for selection or feedback |
| 7, 9 | `LOAD_GAMMA`, `LOAD_ALTGAMMA` | Loads the first or second gamma table |
| 8, 42 | `TEXTUREBIND`, `TEXTUREUNBIND` | Places textures in texture memory; frees them |
| 10 | `DIAG_INTR` | Counts interrupts for diagnostic programs |
| 11 | `DIAG_PHYSMAP` | Translates the addresses of a locked buffer |
| 12 | `DIAG_INIT` | Reserved |
| 39 | `DIAG_RESET` | On Onyx, writes the base of the I/O addresses to the FCG again; on MP Bus systems, the same as `DIAG_INTR` |
| 13 | `ILBUFFER` | Reserves hidden buffers of the size of the screen, which the ImageVision Library draws into (**ilbuffer()**; see [“Layout of a Pixel”](10-image.md#layout-of-a-pixel)); also reports how much of each pixel a program uses |
| 14 | `SETBOARDINFO` | Stores the record `venice_info`; used by **gfxinit** |
| 15 | `DGSKIP` | Leaves the display generator out of the next initialization |
| 16 | `EMPTYQUERY` | Reserved |
| 17–19 | `VSYNC_SET`, `VSYNC_GET`, `VSYNC_SLEEP` | Sets, reads, and waits for the retrace count |
| 20 | `LOAD_IE_CONFIG_LO` | Global stereo and underlay modes |
| 21 | `SUBTEXLOAD` | Loads a part of a texture |
| 22, 25 | `SET_VIDEO`, `GET_VIDEO` | Writes, or reads, a register of the display generator through a mask |
| 23, 27 | `REINIT_VIDEO`, `SET_VOF` | Loads another video format; used by **setmon** |
| 24, 26 | `WRITE_DG2_EEPROM`, `READ_DG2_EEPROM` | Writes, or reads, the EEPROM of the display generator |
| 28, 29 | `GEMEM_ALLOC`, `GEMEM_FREE` | Requests, or frees, pages of the Geometry Engines' heap |
| 30, 31 | `VS2_SET_SHADOW`, `VS2_GET_SHADOW` | Copies of the write-only registers of a Multi-Channel Option |
| 32 | `DG_SET_PAN` | Moves the displayed part of the frame buffer |
| 33, 34 | `START_STATS`, `FINISH_STATS` | Statistics of the microcode |
| 35–37 | `SETGET_VCBUS`, `SETGET_VCFIFO`, `SETGET_UBUS` | Reserved for access to the VC bus and the Ubus |
| 38 | `DIAG_WGDEST` | Destination of the write gatherer, for diagnostic programs on Onyx |
| 40 | `TEXTUREFORMAT` | Converts images to the format of texture memory; the pipe does the work |
| 41 | `DMAPOOL` | Locks a buffer from which the program may start input DMA itself (Onyx only) |
| 43 | `GET_WINDOW_DEPTH` | How many words of each pixel the IRIS GL program of a window uses; for the board manager (IRIX 6.2 and later) |
