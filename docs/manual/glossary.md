# Glossary

#### accumulation buffer

A buffer with extra bits for each color component, in which several images are added with weights.
It is used for effects such as depth of field and motion blur. *See also* multisampling.

#### alpha

The fourth component of a color. It usually describes how much a fragment covers what is behind it,
and is used in blending and in the alpha test.

#### alpha mask

A set of samples that is chosen from the alpha of a fragment. It makes multisampled surfaces
transparent without blending. *See also* multisampling.

#### antialiasing

A technique that removes the jagged appearance of edges, by giving pixels at an edge a color between
those of the two surfaces.

#### bank

1\. One of the 16 places for a graphics context in the memory of the Geometry Engines. 2. One of the
two halves of texture memory, which hold alternate levels of a mipmap. 3. One of the color buffers
of a window, in commands of IRIS GL.

#### board manager

The process that controls a graphics board on behalf of all others. For RealityEngine, it is the X
server.

#### broadcast packet

A packet that the Command Processor sends to all Geometry Engines, usually to change their state.

#### clip ID

A number in the window planes of a pixel. Fragments with another clip ID are discarded. Clip IDs
protect the pixels of windows that partly cover a window. *See also* window planes.

#### clipping

The removal of the parts of a primitive that lie outside a volume. The Geometry Engines perform it
before projection. *See also* scissor.

#### color index mode

A mode in which the frame buffer contains numbers instead of colors. The display generator looks up
the colors in a color map.

#### command FIFO

The memory in the host interface that receives the commands of programs and the kernel, and passes
them to the Command Processor in the same order.

#### command mapper

A table in the FCG with the number of data words for each command. The FCG needs it to find the
beginning of the next command in its FIFO.

#### Command Processor (CP)

The microprogrammed chip, also called CP2, that takes commands from the FIFO, converts their
operands, and distributes the work to the Geometry Engines.

#### context

*See* graphics context.

#### coverage

The part of a pixel that a primitive covers, as a fraction or as a set of samples.

#### default command

The command that a GEF gives to a packet that arrives without one.

#### DG2

The display generator board of all RealityEngine systems.

#### display generator

The board that turns the contents of the frame buffer into video signals.

#### display ID

A number in the window planes of a pixel that selects one of 32 display modes. A display mode names
the color buffer, the format of its colors, and the color map. *See also* window planes.

#### display list

1\. For the display generator, a list of register writes that its VC bus controller carries out
during the vertical retrace or the horizontal blanking. 2. In OpenGL and IRIS GL, a stored sequence
of commands.

#### DMA

Direct memory access: a transfer between a board and main memory without the help of a processor.
*See also* input DMA *and* output DMA.

#### double buffering

A technique for smooth animation. A window has two color buffers. The front buffer is displayed
while a program draws into the back buffer, and the two are exchanged when the image is complete.

#### Ebus

The system bus of Onyx systems. It connects processor, memory and IO4 boards.

#### edge function

A linear function of *x* and *y* that is zero on an edge of a primitive, positive on one side and
negative on the other. The Fragment Generators find the pixels of a primitive with edge functions.

#### F chip

The chip on the IO4 side of a flat cable. It connects the I/O bus of an Onyx system to the FCG.

#### FCG

The chip on the GE10 board that forms the host interface of RealityEngine² and VTX.

#### FCI

Flat Cable Interface. A synchronous 64-bit connection between an IO4 board and a graphics or VME
adapter.

#### FIFO

First in, first out: a memory that returns its entries in the order in which they were stored.

#### fog

An effect that blends the color of a fragment with a fog color, depending on its distance.

#### fragment

The contribution of a primitive to one pixel. It has a color, a depth, and a sample mask.

#### Fragment Generator (FG)

A group of four chips with its own texture memory. It generates the fragments for its part of the
screen and applies texture and fog to them. A raster memory board contains five.

#### frame buffer

The memory that contains all pixels of the screen. In RealityEngine, it is divided over the memories
of the Image Engines.

#### GE8, GE10, GE10V

The geometry boards. The GE8 belongs to RealityEngine, the GE10 to RealityEngine², and the GE10V to
VTX.

#### GEF

The chip beside each Geometry Engine that receives its packets, converts and sends its output, and
connects it to the host interface.

#### genlock

The locking of video timing to an external signal.

#### Geometry Engine (GE)

An i860XP processor with memory and a GEF. It transforms and lights vertices, prepares primitives
for the raster memory boards, and converts pixels.

#### glyph

The bit pattern of a character or of a cursor.

#### graphics context

The state of the pipe that belongs to one rendering program or thread: matrices, lights, modes,
current values, and the texture in use.

#### heavyweight context

The part of a graphics context that stays in the memory of the Geometry Engines during a context
switch, and is saved to main memory only if its bank is needed for another context. *See also*
lightweight context.

#### high-water mark

The number of entries at which a FIFO requests that no more data be sent. *See also* low-water mark.

#### hyperpipe

Two or three pipes that draw successive images of one program.

#### i860XP

The Intel microprocessor of the Geometry Engines.

#### IB

The chip of a Fragment Generator that applies texture color and fog, and passes the fragments to the
Image Engines.

#### IDMA

*See* input DMA.

#### Image Engine (IE)

A processor that owns a small part of the frame buffer. It tests and merges fragments with the
stored pixels. Four of them are in one IMP chip.

#### IMP

The chip that contains four Image Engines. In the diagnostics, the name also stands for a single
Image Engine.

#### input DMA (IDMA)

A transfer from main memory into the pipe. It is used for images, textures, and saved contexts.

#### interleaving

The distribution of neighboring pixels over different processors, which keeps all of them busy even
with small primitives.

#### IRIS GL

The older graphics library of Silicon Graphics. *See also* OpenGL.

#### leap

The change of an edge function or a parameter over ten columns, from one group of columns to the
next.

#### level of detail

A number that describes how much a texture is reduced at a fragment. It selects the levels of a
mipmap.

#### lightweight context

The part of a graphics context in the Command Processor and in the host interface. It is saved to
main memory at every context switch. *See also* heavyweight context.

#### low-water mark

The number of entries at which a FIFO that was too full can receive data again. *See also*
high-water mark.

#### mipmap

A series of images of the same texture. Each has half the width and height of the one before it.

#### MP Bus

The system bus of POWER Series, SkyWriter and Crimson systems.

#### MPG

The chip on the GE8 board that forms the host interface of RealityEngine.

#### Multi-Channel Option

An option board, also called VS2, that divides the picture of a pipe into up to six video signals.

#### multisampling

Antialiasing with several samples in each pixel. Each sample has its own color, depth and stencil
value.

#### ODMA

*See* output DMA.

#### OpenGL

The graphics library that is the industry standard. *See also* IRIS GL.

#### output DMA (ODMA)

A transfer from the Geometry Engines to main memory. It is used for pixels that are read back, for
messages and answers to queries, and for saving contexts.

#### overlay planes

Planes of the frame buffer that are displayed in front of the main planes of a window. *See also*
underlay planes.

#### packer

The part of the host interface that converts 48-bit words from the Geometry Engines to pixels in the
format of a program, and assembles them into words for output DMA.

#### packet

The unit in which the Command Processor sends work to a Geometry Engine. It consists of up to 32
data words, a pixel count, and a command.

#### packet buffer

The memory in the GEF from which the Geometry Engine reads a packet.

#### passthrough word

A word on the Triangle Bus that carries a register address and a value for the Fragment Generators
or Image Engines. It travels through the same pipeline as the fragments.

#### PG

The chip of a Fragment Generator that receives the Triangle Bus and generates the fragments.

#### pipe

A complete set of graphics boards, from the host interface to the display generator.

#### pixel

One point of the screen, with all the data that the frame buffer stores for it.

#### pixel buffer

A rectangle in the frame buffer that a program draws into, but that the monitor never shows. It is
an extension of OpenGL (`GLX_SGIX_pbuffer`), and lies in words of the pixels that no window needs.
*See also* window planes.

#### pixel size

The number of bits in the frame buffer for each pixel: 256 (small), 512 (medium), or 1024 (large).

#### popup planes

Two planes of the frame buffer for menus. They are displayed in front of all others.

#### privileged command

A command of the pipe that only the kernel can store. It has a number that begins with `p`.

#### raster memory board (RM)

A board with five Fragment Generators and 80 Image Engines, also called a raster manager. A pipe has
one, two or four.

#### rdata page

The area of main memory in which the pipe stores answers and messages for a graphics context.

#### Readback Bus

The connection that brings pixels from the frame buffer to the Command Processor.

#### rendering node

The object by which the kernel represents a graphics context of a process.

#### Rendering Resource Manager (RRM)

The part of the kernel that decides which rendering node may use the pipe, and in which window.

#### RM4, RM5

The two types of raster memory boards. The RM4 has 4 MB of texture memory for each Fragment
Generator, and the RM5 has 16 MB.

#### sample

One of 4, 8 or 16 places within a pixel at which coverage and depth are determined.

#### sample mask

The set of samples of a pixel that a fragment covers.

#### scan chain

A serial connection through the registers at the pins of the chips on a board. It is used to
identify the chips, to test the connections between them, and to load the gate arrays.

#### scissor

The restriction of drawing to a rectangle. The Fragment Generators perform it without loss of speed.

#### shadow map

A texture that contains the depth of a scene as seen from a light source.

#### shadow RAM

A memory in the Command Processor that contains the last value written to each packet slot. It saves
data that stay the same from one packet to the next.

#### slope

The change of a parameter, such as a color or a depth, from one pixel to the next in *x* or *y*.

#### slot

One of the 32 places for data words in a packet.

#### span

In the diagnostics, a Fragment Generator with its Image Engines.

#### stage list

The list of routines that a Geometry Engine applies to vertices in the current state.

#### stencil

An integer that is stored for each pixel or sample and can be tested and changed during drawing.

#### TA, TD

The chips of a Fragment Generator that address the texture memory (TA) and filter the texels (TD).

#### texel

One element of a texture.

#### textport

The window with text that the PROM and the kernel display before the window system runs.

#### three-way transfer

A transfer of one or two lines of 16 bytes to the command FIFO of a POWER Series system. A processor
starts it with three stores, and its secondary cache or the memory sends the data directly to the
MPG.

#### tile

A piece of the frame buffer that is 8 rows high and 80 columns wide for each raster memory board. It
is the unit in which memory is assigned to the screen.

#### Triangle Bus

The bus over which the Geometry Engines broadcast primitives, images, textures and state to all
raster memory boards.

#### trilinear filter

A texture filter that blends four texels in each of two levels of a mipmap.

#### underlay planes

Planes of the frame buffer that are displayed behind the main planes of a window, where these are
transparent. *See also* overlay planes.

#### VC bus

The video control bus, over which the host interface and the VC bus controller reach the registers
of the display generator.

#### Venice

The development name of RealityEngine. It appears in many names in the software.

#### vertical retrace

The time between two images on the screen, in which the beam of the monitor returns to the top.
Buffers are swapped at this time.

#### video bus

The connection that brings the pixels of the visible buffers from the Image Engines to the display
generator.

#### video format

A description of the size, the refresh rate and the signals of a screen. It is stored in a file and
loaded into the display generator.

#### VLIST

The display list that the display generator executes during each vertical retrace.

#### VTX

A version of RealityEngine² with six Geometry Engines and one raster memory board.

#### window ID

A number from 0 to 39 that the kernel uses for the display mode of a window. The numbers 0 to 31 are
display IDs, and 32 to 39 are display IDs of the overlay planes.

#### window planes

The four words of each pixel that describe its window: display ID, clip IDs, overlay, underlay and
popup planes.

#### write gatherer

The logic on an Onyx processor board that collects the stores of a program into blocks of 128 bytes
and sends each block to the pipe in one transfer.

#### XMAP

One of ten chips on the display generator that select the visible buffer, apply the color map, and
assemble the stream of pixels.
