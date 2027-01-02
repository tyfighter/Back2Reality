# Chapter 1. Architecture Overview

<!-- ix RealityEngine; Venice -->
This chapter introduces the architecture of RealityEngine: the stages of the graphics pipe, the
buses between them, and the division of work between hardware, microcode and system software. It
covers these topics:

* [“What RealityEngine Is”](#what-realityengine-is)
* [“The Path of a Triangle”](#the-path-of-a-triangle)
* [“The Stages of the Pipe”](#the-stages-of-the-pipe)
* [“Buses and Bandwidths”](#buses-and-bandwidths)
* [“Other Paths through the Pipe”](#other-paths-through-the-pipe)
* [“Order and State”](#order-and-state)
* [“Hardware, Microcode, and Software”](#hardware-microcode-and-software)
* [“Reasons for the Design”](#reasons-for-the-design)
* [“Performance”](#performance)

The boards and their configurations are the subject of [Chapter 2, “Boards and
Configurations”](02-boards.md). The remaining chapters describe one part each, in the order in which
the data pass through them.

## What RealityEngine Is

<!-- ix pipe: definition; graphics pipe -> pipe; VTX; RealityEngine² -->
RealityEngine is a graphics subsystem that draws images of three-dimensional scenes at the speed of
an animation: 20 to 60 images per second that fill the screen. It consists of three, four or six
circuit boards, which are connected to the system bus of a workstation. Such a set of boards is
called a *pipe* in this manual, as it is in the software. A system can have more than one.

The architecture was designed for scenes in which every surface is covered with texture and every
edge is antialiased. In earlier designs, each of these features reduced the speed considerably.
RealityEngine was built to use them all at the same time. It provides these capabilities:

* *Texture mapping*. Each processor that produces pixels has its own copy of the texture memory. It
  reads eight texels at a time and blends them into one color.
* *Antialiasing of the whole scene*. A pixel can contain 4, 8 or 16 samples, each with a color, a
  depth and a stencil value of its own. The antialiased image is complete as soon as the last
  primitive has been drawn.
* *Deep pixels*. Each of the components red, green, blue and alpha has 12 bits, and depth has 32
  bits. A pixel has a total of 256 to 1024 bits.
* *Image processing*. The pipe can convolve images, transform and look up their colors, compute
  histograms, and warp images with the help of texture mapping.

There are three products with this architecture. The original RealityEngine belongs to POWER Series,
SkyWriter and Crimson systems. RealityEngine² and VTX are installed in Onyx systems. Where the
differences between them do not matter, this manual uses the name RealityEngine for all three.

The software uses the development name of the architecture, *Venice*. It appears in the names of
header files, microcode directories, kernel modules, and in many error messages.

## The Path of a Triangle

<!-- ix triangle: path through the pipe -->
[Figure 1-1](#fig-arch-pipe) shows the pipe. Work flows from top to bottom, from the system bus to
the monitor.

![Figure 1-1](figures/arch-pipe.svg)

<a id="fig-arch-pipe"></a>**Figure 1-1** The RealityEngine Pipe

An example shows how the parts work together. A program draws a triangle that is lighted, textured
and depth-buffered:

1. For each vertex, the graphics library stores a color or a normal, a texture coordinate and a
   position in the *command FIFO* of the host interface. The program does this directly, without a
   call to the kernel, because the FIFO is mapped into its address space. The address of a store
   gives the number of the command, and the data are its operands.
2. The *Command Processor* takes the commands from the FIFO. It converts the operands to floating
   point, combines each position with the current color, normal and texture coordinate, and sends
   the vertices as a packet to one of the *Geometry Engines*.
3. The Geometry Engine transforms the vertices to eye coordinates and computes the light that they
   reflect. It then transforms them to clip coordinates, clips the triangle if necessary, and
   projects it to the window. Finally, it computes the slopes: the change of color, depth and
   texture coordinates from one pixel to the next, in the *x* and *y* directions.
4. The result, about 40 words, waits in the output FIFO until the Geometry Engine may use the
   *Triangle Bus*. The words then travel to all *Fragment Generators* at the same time.
5. Each Fragment Generator is responsible for certain columns of the screen. It finds the pixels in
   these columns that the triangle covers, wholly or partly. For each of them, it generates a
   *fragment* with color, depth, and a mask of the covered samples. It looks up the texture, filters
   it, combines it with the color, and applies fog.
6. A fragment goes to the *Image Engine* that contains its pixel. The Image Engine compares the
   depth of each covered sample with the one it has stored, replaces the samples that are hidden,
   and writes the average of all samples to the color buffer.
7. The *display generator* fetches the colors of the visible buffer from all Image Engines, line by
   line, and converts them to a video signal.

A triangle of moderate size occupies nearly all processors of the pipe. Only the Geometry Engines
that have received other triangles are not involved in it, and they work at the same time.

## The Stages of the Pipe

<!-- ix host interface: overview; processor: number in a pipe -->
[Table 1-1](#tab-arch-stages) lists the stages with the number of units in each. With 12 Geometry
Engines and four raster memory boards, a pipe contains 353 processors, not counting those of the
display generator.

<!-- table w=84,60,126,117,* wide -->
<a id="tab-arch-stages"></a>**Table 1-1** Stages of the Pipe

| Stage | Units in a Pipe | Implementation | Memory | Description |
|---|---|---|---|---|
| Host interface | 1 | MPG or FCG chip | Command FIFO with 255 or 4,096 entries | [Chapter 3](03-mpg.md#), [Chapter 4](04-fcg.md#) |
| Command Processor | 1 | CP2 chip, microprogrammed | 128 KB of static RAM for the microcode | [Chapter 5](05-cp.md#) |
| Geometry Engine | 6, 8, or 12 | Intel i860XP microprocessor at 50 MHz, and one GEF chip | 2 MB for each | [Chapter 6](06-ge.md#), [Chapter 7](07-gef.md#) |
| Fragment Generator | 5, 10, or 20 | Four chips: PG, TA, TD and IB | 4 MB or 16 MB of texture memory for each | [Chapter 9](09-fragments.md#) |
| Image Engine | 80, 160, or 320 | IMP chip with four Image Engines | 512 KB for each | [Chapter 10](10-image.md#) |
| Display generator | 1 | XMAP chips, gate arrays, digital-to-analog converters | Color maps, display lists, cursor | [Chapter 11](11-dg2.md#) |

<!-- ix parallel processing; interleaving: principle -->
The pipe divides its work in two ways, one before the Triangle Bus and one after it:

* *By primitive*. The Command Processor gives each group of vertices to a different Geometry Engine.
  The engines work independently of each other, each on its own primitives. They take turns in a
  fixed order, because most primitives need about the same time.
* *By place on the screen*. Each Fragment Generator and each Image Engine is responsible for a fixed
  set of pixels. The sets are finely interleaved: each Fragment Generator of a board owns two of
  every ten columns, and the 16 pixels of these two columns in a strip of eight rows belong to 16
  different Image Engines. Therefore, even a small triangle keeps several processors busy, and the
  load is even wherever it is drawn.

## Buses and Bandwidths

<!-- ix bandwidth; bus: overview -->
The stream of commands splits at the Command Processor and comes together again only on the Triangle
Bus. Behind it, the amount of data grows. A triangle of 40 words becomes hundreds of fragments, and
each fragment needs several accesses to memory. [Table 1-2](#tab-arch-buses) lists the data paths of
a pipe.

<!-- table w=207,117,* wide -->
<a id="tab-arch-buses"></a>**Table 1-2** Data Paths of a Pipe

| Path | Width in Bits | Bandwidth |
|---|---|---|
| Host interface to Command Processor | 32 | One command or data word at a time |
| Command Processor to Geometry Engines | 48 | One packet at a time, to one engine or to all |
| Triangle Bus | 48 | 240 MB per second |
| Fragment Generators to Image Engines | 4 for each Image Engine | 1,600 MB per second for each board |
| Image Engines to frame buffer memory | 16 for each Image Engine | 3,200 MB per second for each board |
| Image Engines to display generator | 1 for each Image Engine | 500 MB per second for each board |
| Image Engines to Command Processor (Readback Bus) | 60 | One pixel component from each Fragment Generator of one board at a time |

<!-- ix FIFO: overview -->
The stages are connected by FIFOs. They are found in the host interface, at the input and output of
each Geometry Engine, at the input of each Fragment Generator, and at the input of each Image
Engine. A FIFO allows the stage before it to go on while the stage behind it is busy with a
difficult case, for example, with a triangle that must be clipped. When a FIFO is full, the stage
before it waits. In this way, a delay travels back through the pipe as far as the program, whose
stores then wait on the system bus or are held back by the kernel (see [“FIFO Flow
Control”](16-driver.md#fifo-flow-control)).

## Other Paths through the Pipe

<!-- ix data flow; image: path through the pipe; reading pixels: path; copying pixels: path -->
Not everything flows from the top to the bottom. [Figure 1-2](#fig-arch-flows) shows the four main
paths.

![Figure 1-2](figures/arch-flows.svg)

<a id="fig-arch-flows"></a>**Figure 1-2** Main Paths of Data

* *Drawing, images, and textures* take the path described above. On most systems, large blocks of
  data are fetched by the host interface itself, with input DMA. The Geometry Engines convert the
  pixels to the format of the frame buffer or of the texture memory.
* *Pixels that a program reads* leave the raster memory boards over the Readback Bus. The Command
  Processor deals them to the Geometry Engines, which convert them. The host interface packs the
  results and stores them in main memory with output DMA.
* *Pixels that are copied* from one place to another, or into texture memory, take the same path up
  to the Geometry Engines. From there, they return over the Triangle Bus.
* *Display lists and messages*. The Geometry Engines can also write to the host interface. This is
  how they send interrupts to the kernel, return values to programs, save their contexts, and store
  commands for the display generator.

## Order and State

<!-- ix order of commands; state: order; mode change -->
OpenGL and IRIS GL are defined as if each command were completed before the next one begins. The
pipe works on hundreds of primitives and fragments at the same time, but the image is the same as if
it had drawn them one after the other. The following rules ensure this:

* The command FIFO preserves the order in which one program stores its commands.
* The Command Processor sends changes of state to all Geometry Engines, at the same place in the
  sequence of packets. Attributes that change with every vertex, such as colors and normals, are not
  broadcast. The Command Processor keeps their current values and adds them to the vertices.
* The Geometry Engines complete their packets in any order, but the GEFs put the results on the
  Triangle Bus in the order in which the packets were dealt.
* Changes of state for the raster memory boards travel over the Triangle Bus among the primitives.
  They pass through the Fragment Generators as if they were fragments, so that they take effect
  exactly between two primitives.
* Each pixel belongs to one Image Engine, which processes its fragments in the order of their
  arrival.

Because of these rules, a change of state never requires a stage of the pipe to become empty. A
program must wait for the pipe only if it needs an answer from it, or if it wants to be sure that an
image is complete.

<!-- ix context: overview -->
The state of a program is its *graphics context*. The pipe holds up to 16 contexts at a time and can
change from one to another quickly. The contexts of further programs are kept in main memory (see
[Chapter 15, “Graphics Contexts, Feedback, and Queries”](15-contexts.md)).

## Hardware, Microcode, and Software

<!-- ix microcode: overview; software: overview -->
The hardware does not know the commands of a graphics library. Their meaning is defined by two
programs that are loaded when the graphics subsystem starts: the microcode of the Command Processor,
*cp.u*, and the program of the Geometry Engines, *ge.u*. Together they implement some 460 commands,
which serve IRIS GL, OpenGL, the X server and the kernel. [Table 1-3](#tab-arch-software) lists the
parts of the software with their tasks.

<!-- table w=111,* -->
<a id="tab-arch-software"></a>**Table 1-3** Software and Microcode

| Part | Task |
|---|---|
| Graphics library | Translates the calls of a program into commands and stores them in the command FIFO |
| X server | Creates windows, assigns the planes of the frame buffer to them, and draws for X clients |
| Kernel driver | Shares the pipe among programs, switches contexts, sets up DMA, manages texture memory, and serves interrupts |
| Command Processor microcode | Converts operands, assembles packets, divides long primitives and images, and steers pixels that are read back |
| Geometry Engine microcode | Transforms, lights, clips and sets up primitives, converts pixels, keeps the contexts, and sends messages to the host |
| Configuration files | Contents of the gate arrays and the timing of the video formats |

A program draws without help from the kernel as long as it owns the pipe. The kernel takes part only
if another program wants to draw, if a window moves, or if a transfer must be set up.

New commands and extensions can be added by new microcode. The libraries, the X server, the driver
and the microcode of an IRIX release belong together, because the numbers of the commands can change
from one release to the next.

## Reasons for the Design

<!-- ix design decisions -->
Some properties of the pipe result from decisions between several possible designs. This section
explains the most important ones.

### Antialiasing in One Pass

<!-- ix accumulation buffer: compared with multisampling; multisampling: reasons -->
An image can also be antialiased by drawing the scene 10 to 20 times with small displacements and
averaging the results. This needs no special frame buffer. However, each pass must transform, light
and texture everything again, and these functions account for more than half of the cost of the
hardware. With multisampling, they are performed once, and only the frame buffer memory and the
paths to it must be larger.

Other methods keep a list of fragments for each pixel and sort them. Such lists have no fixed
length, and an image has errors if the memory provided for them is not sufficient. The samples of a
multisampled pixel always fit. The depth test, the stencil test and the other pixel operations work
for a sample as they do for a pixel without samples.

### Resolving the Samples Immediately

The Image Engine computes the average of a pixel whenever a sample has changed, instead of once at
the end of the image. The graphics libraries have no command that marks the end of a scene, and the
result is correct at any time. The cost is small, because most fragments cover their pixels
completely. In this case, the Image Engine writes only one color and marks the pixel as uniform.

### The Position of the Triangle Bus

Any Geometry Engine can receive a triangle for any place on the screen. Somewhere between the
Geometry Engines and the frame buffer, there must be a connection from every processor to every
other. RealityEngine has it at the narrowest place, where a triangle is still a description of 40
words and not yet a set of fragments. The connection can then be a simple bus, to which all
processors are attached.

The bus was designed for more than one million triangles per second, more than twice the number that
was expected of eight Geometry Engines. For this reason, a system with 12 Geometry Engines also
reaches its full performance.

### Color Components with 12 Bits

<!-- ix color: 12-bit components; gamma correction: reasons -->
The frame buffer contains linear colors, and gamma correction takes place on the way to the monitor.
With 8 bits for each component, the steps between dark shades would become visible as bands. In
addition, many techniques combine a pixel repeatedly with new colors. An example is the drawing of a
volume as a series of transparent slices. Components of 12 bits leave room for the rounding errors
of such operations.

### Ordinary Memory

<!-- ix DRAM: reasons -->
The frame buffer, the texture memory and the memory of the Geometry Engines consist of ordinary
dynamic RAM with a data path of 16 bits. Because the frame buffer is divided over 80 or more
memories, its bandwidth is so high that, with two raster memory boards, the refresh of the monitor
takes only about 12 percent of it. Video RAM, which has a separate port for the refresh, would cost
more than this is worth.

### Programmable Geometry Engines

The Geometry Engines are standard microprocessors with a chip for input, output and format
conversion beside them. Their program was first written in the C language. The parts that are used
most were then rewritten in assembly language. The same processors perform all functions, from
transformation to image processing, so that none is idle because its special function is not in use.

## Performance

<!-- ix performance: geometry; performance: pixel fill -->
The speed of a pipe has two limits. The Geometry Engines limit the number of small primitives
([Table 1-4](#tab-arch-geometry)), and the raster memory boards the number of pixels that can be
filled ([Table 1-5](#tab-arch-fill)).

<!-- table w=117,99,* -->
<a id="tab-arch-geometry"></a>**Table 1-4** Primitives per Second with 12 Geometry Engines

| Primitive | Lighted, Smooth-Shaded, Depth-Buffered | The Same, Textured and Multisampled |
|---|---|---|
| Points | 2.0 million | 1.5 million |
| Connected lines | 1.3 million | 0.7 million |
| Triangles in meshes | 1.2 million | 1.0 million |

<!-- table w=117,99,* -->
<a id="tab-arch-fill"></a>**Table 1-5** Fragments per Second

| Raster Memory Boards | Smooth-Shaded, Depth-Buffered | The Same, Textured and Multisampled |
|---|---|---|
| 1 | 85 million | – |
| 2 | 180 million | 120 million |
| 4 | 360 million | 240 million |

<!-- ix scissoring: wider frustum; clipping: avoided -->
Triangles that cross the edge of the window do not slow the pipe down. The Fragment Generators cut
them off at no cost, and the Geometry Engines clip only at the near and far planes, and at the sides
of a much larger volume.
