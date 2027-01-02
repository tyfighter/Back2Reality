# Chapter 2. Boards and Configurations

This chapter describes the boards of a RealityEngine pipe, the connections between them, and the
configurations that are possible. It covers these topics:

* [“Board Sets”](#board-sets)
* [“The Geometry Board”](#the-geometry-board)
* [“The Raster Memory Boards”](#the-raster-memory-boards)
* [“The Display Generator Board”](#the-display-generator-board)
* [“Option Boards”](#option-boards)
* [“Connections between the Boards”](#connections-between-the-boards)
* [“Board Slots”](#board-slots)
* [“Choosing a Configuration”](#choosing-a-configuration)
* [“Systems with Several Pipes”](#systems-with-several-pipes)
* [“Displaying the Configuration”](#displaying-the-configuration)

## Board Sets

<!-- ix board set; RealityEngine: board set; RealityEngine²: board set; VTX: board set; Command
     Processor: clock -->
A pipe consists of one geometry board, one, two or four raster memory boards, and one display
generator board. [Table 2-1](#tab-boards-sets) compares the three products.

<!-- table w=111,126,105,* wide -->
<a id="tab-boards-sets"></a>**Table 2-1** Board Sets

| | RealityEngine | VTX | RealityEngine² |
|---|---|---|---|
| Systems | POWER Series, SkyWriter, Crimson | Onyx | Onyx |
| Connection to the system | MP Bus | Flat cable from the IO4 board | Flat cable from the IO4 board |
| Geometry board | GE8 | GE10V | GE10 |
| Host interface chip | MPG | FCG | FCG |
| Command Processor clock† | 75 MHz | 100 MHz | 100 MHz |
| Geometry Engines | 8 | 6 | 12 |
| Raster memory boards | 1, 2, or 4 | 1 | 1, 2, or 4 |
| Type of raster memory board | RM4 or RM5 | RM4 | RM4 or RM5 |
| Display generator board | DG2 | DG2 | DG2 |

<!-- ix REC; REV; RET; RES; board name -->
The raster memory boards and the display generator are the same in all three products. Only the
geometry board depends on the system, because it contains the interface to the host. The software
distinguishes the products by a short name, which [Table 2-2](#tab-boards-names) lists. It appears
in the output of commands, in error messages, and in the names of directories.

<!-- table w=66,* -->
<a id="tab-boards-names"></a>**Table 2-2** Names of the Boards in the Software

| Name | System |
|---|---|
| `RE` | POWER Series, SkyWriter |
| `REC` | Crimson |
| `REV` | Onyx with R4400 processors |
| `RET` | POWER Onyx with R8000 processors |
| `RES` | Onyx with R10000 processors |

## The Geometry Board

<!-- ix geometry board; GE8 board; GE10 board; GE10V board; EEPROM: geometry board -->
The geometry board is the first board of the pipe. The GE8 board plugs into the MP Bus of the
system. The GE10 board is in the card cage of an Onyx system, but it receives its data from the IO4
board, not from the system bus. The GE10V is a GE10 board with six Geometry Engines. In this manual,
the name GE10 stands for both. [Figure 2-1](#fig-boards-geometry) shows the parts of a geometry
board.

![Figure 2-1](figures/boards-geometry.svg)

<a id="fig-boards-geometry"></a>**Figure 2-1** Geometry Board

The board has these parts:

* The host interface chip, MPG or FCG, which contains the command FIFO, the DMA controllers, the
  interrupt logic, and the interface to the display generator
* The Command Processor chip, CP2, with 32K words of static RAM for its microcode
* The Geometry Engines, each with an i860XP microprocessor, a GEF chip and 2 MB of dynamic RAM
* An EEPROM, which contains the microcode of the textport and the code that the PROM of the system
  uses to start the board
* A connection to the scan chains of all boards of the pipe

Jumpers on the board give the number of Geometry Engines that are installed. The software reads them
from the host interface.

## The Raster Memory Boards

<!-- ix raster memory board; raster manager -> raster memory board; RM4; RM5; spans -->
A raster memory board, or raster manager (RM), contains five Fragment Generators and 80 Image
Engines. It is divided into five equal columns, A through E, each with one Fragment Generator and
its 16 Image Engines. [Figure 2-2](#fig-boards-raster) shows the arrangement. The diagnostics call a
column a *span*.

![Figure 2-2](figures/boards-raster.svg)

<a id="fig-boards-raster"></a>**Figure 2-2** Raster Memory Board

Each column contains four chips of the Fragment Generator, four IMP chips, eight groups of texture
memory, and 16 DRAMs of frame buffer memory. The board as a whole thus has 40 processor chips and 40
MB of frame buffer memory.

There are two types, which differ only in the size of the texture memory, as [Table
2-3](#tab-boards-rm) shows. Each Fragment Generator stores a copy of all textures. For this reason,
the memory that is available for textures is that of one Fragment Generator, and it does not
increase with the number of boards.

<!-- table w=150,54,* -->
<a id="tab-boards-rm"></a>**Table 2-3** Memory of a Raster Memory Board

| Memory | RM4 | RM5 |
|---|---|---|
| Texture memory, for one Fragment Generator | 4 MB | 16 MB |
| Texture memory, installed on the board | 20 MB | 80 MB |
| Frame buffer memory | 40 MB | 40 MB |

All raster memory boards of a pipe must have the same type. If RM4 and RM5 boards are mixed, the
graphics initialization prints the warning `RM revision mismatch` and treats all of them as RM4
boards, so that only 4 MB of the texture memory of each Fragment Generator are used. The scripts of
the diagnostics then refuse to continue.

<!-- ix raster memory board: number of; interleaving: overview -->
Each additional board increases the speed at which pixels are filled, the size of the frame buffer,
and the rate at which the frame buffer can be displayed. The boards share the screen in columns ten
pixels wide: with two boards, every second group of ten columns belongs to the first board. A
configuration with three boards is not possible.

## The Display Generator Board

<!-- ix display generator; DG2 board -->
The DG2 board receives the pixels of the visible buffers from the raster memory boards, applies
color maps and gamma correction to them, adds the cursor, and produces the video signals. It also
generates the timing of the screen, and can lock this timing to an external signal. Its outputs are
described in [“Video Connectors”](12-video.md#video-connectors).

The board contains an EEPROM with the video format that is used from power-on until the software
selects another. The format determines the size of the screen and the refresh rate, and thus the
number of bits per pixel that are available.

## Option Boards

<!-- ix option boards; Multi-Channel Option: board; VX2; Sirius Video; digital video -->
These options extend a pipe:

* The *Multi-Channel Option* divides the picture into up to six channels, each with a monitor of its
  own. It is a VMEbus board and takes the place of the video output of the DG2 board (see [“The
  Multi-Channel Option”](12-video.md#the-multi-channel-option)).
* The *VX2* board connects the video outputs of two or three pipes, which draw successive images of
  one program (see [“Hyperpipe†”](12-video.md#hyperpipe)).†
* *Sirius Video* is a VMEbus board for live video. It sends pictures to the geometry board, and
  receives the picture of the screen from the digital video output of the DG2 board. Its pixels
  reach the Command Processor over 48 lines, as RGBA with 12 bits for each component for the frame
  buffer, or as texels of 16 or 32 bits. These lines are part of the Readback Bus.† In a pipe with a
  Multi-Channel Option, Sirius Video cannot receive the picture of the screen.

## Connections between the Boards

<!-- ix bus: between boards; Triangle Bus: connection; Readback Bus: connection; video control bus:
     connection; video bus: connection; TBUS; RDBUS; VBUS -->
[Table 2-4](#tab-boards-buses) lists the connections between the boards. The names in the second
column appear in the output of the diagnostics.

<!-- table w=93,54,144,57,* wide -->
<a id="tab-boards-buses"></a>**Table 2-4** Connections between the Boards

| Connection | Short Name | From and To | Data Lines | Purpose |
|---|---|---|---|---|
| Triangle Bus | TBUS | Geometry board to all raster memory boards | 48 | Primitives, images, textures, and state. There are 7 address lines in addition |
| Readback Bus | RDBUS | Raster memory boards to geometry board | 60 | Pixels from the frame buffer: 12 lines from each Fragment Generator |
| Video bus | VBUS | Raster memory boards to display generator | 160 | Pixels for the screen: one line from each of 80 Image Engines of two boards |
| Video control bus | VC bus | Geometry board and display generator | 32 | Access to color maps, display modes, cursor, and timing |
| Scan chains | JTAG | Geometry board to all boards | 1 | Identification, configuration, and test of the chips |

<!-- ix video bus: four raster memory boards -->
The Triangle Bus and the Readback Bus are shared by all raster memory boards. The Triangle Bus must
be terminated at its last board, and the display generator tells the software where the terminator
is. On the Readback Bus, the Command Processor selects the board that sends.

The video bus has 160 lines. The boards RM0 and RM2 are connected to the even-numbered inputs of the
XMAP chips, and RM1 and RM3 to the odd-numbered ones. If two boards are present, both send at the
same time, which doubles the bandwidth. If four are present, pairs of boards take turns.

## Board Slots

<!-- ix slot: Onyx; Onyx: board slots; card cage -->
The boards of a pipe occupy fixed slots of the card cage, because most of the buses between them are
part of the backplane. The video bus of an Onyx system runs over a frontplane, a connection at the
front edges of the boards. [Figure 2-3](#fig-boards-slots) shows the slots of an Onyx deskside
system.

![Figure 2-3](figures/boards-slots.svg)

<a id="fig-boards-slots"></a>**Figure 2-3** Board Slots of an Onyx Deskside System

Raster memory boards are installed in this order:

1. The first board goes into slot 13.
2. The second board goes into slot 11.
3. The third and fourth boards go into slots 10 and 12. They are always installed together.

The slots determine the number that a board has in the pipe, and each number stands for certain
columns of the screen. If a board is in a wrong slot, the software reports an illegal configuration
and uses only one board. In an Onyx rack, each pipe has six slots in a row: the GE10 board, the DG2
board, and four raster memory boards. The first pipe has the slots 16 to 21 of card cage 2, and the
others have the slots 5 to 10 and 16 to 21 of card cage 3. For the slots of the other systems, see
the owner's guide of the system.

## Choosing a Configuration

<!-- ix configuration: raster memory boards; frame buffer: capacity; antialiasing: configurations
     -->
The number of raster memory boards determines how large the pixels can be at a given size of the
screen. Large pixels are required for multisampling. [Table 2-5](#tab-boards-capacity) lists the
capacity of the frame buffer, and [Table 2-6](#tab-boards-samples) shows what this means for common
sizes of the screen.

<!-- table w=90,81,81,* -->
<a id="tab-boards-capacity"></a>**Table 2-5** Capacity of the Frame Buffer in Pixels

| Raster Memory Boards | 256 Bits per Pixel | 512 Bits per Pixel | 1024 Bits per Pixel |
|---|---|---|---|
| 1 | 1,310,720 | 655,360 | 327,680 |
| 2 | 2,621,440 | 1,310,720 | 655,360 |
| 4 | 5,242,880 | 2,621,440 | 1,310,720 |

<!-- table w=78,78,84,* -->
<a id="tab-boards-samples"></a>**Table 2-6** Bits per Pixel and Samples for Common Screens

| Screen | One Board | Two Boards | Four Boards |
|---|---|---|---|
| 640 × 480 | 1024 bits,<br>16 samples | 1024 bits,<br>16 samples | 1024 bits,<br>16 samples |
| 960 × 680 | 512 bits,<br>8 samples | 1024 bits,<br>16 samples | 1024 bits,<br>16 samples |
| 1280 × 1024 | 256 bits,<br>no samples | 512 bits,<br>8 samples | 1024 bits,<br>16 samples |
| 1600 × 1200 | – | 256 bits,<br>no samples | 512 bits,<br>8 samples |
| 1920 × 1035 | – | 256 bits,<br>no samples | 512 bits,<br>8 samples |

The numbers of samples in [Table 2-6](#tab-boards-samples) are the greatest that are possible, with
8 bits for each color component and 24 bits for the depth. With components of 12 bits and a depth of
32 bits, half as many samples are available. [“Pixel Sizes”](10-image.md#pixel-sizes) explains the
pixel sizes.

The bandwidth of the video bus sets a second limit. A format with a high refresh rate can require
more boards than the size of the screen suggests (see [“Pixel Sizes on the Video
Bus”](12-video.md#pixel-sizes-on-the-video-bus)).

## Systems with Several Pipes

<!-- ix pipe: several; SkyWriter: two pipes; Onyx: three pipes -->
A system can contain more than one pipe. Each is a complete set of boards with its own monitor, and
the pipes work independently of each other. The X server makes a screen of each pipe.

* A SkyWriter system has two pipes on the MP Bus. The number of the bus device tells them apart (see
  [“Address Space”](03-mpg.md#address-space)).
* An Onyx system in a rack can have up to three pipes with RealityEngine², but only one with VTX.
  The second and the third pipe are in an additional card cage. IRIX accepts two on one IO4 board; a
  third pipe needs a second IO4 board (see [“Address Windows”](04-fcg.md#address-windows)).

The pipes can show one large picture, if their video outputs are locked to each other (see [“The
Pixel Clock and Genlock”](12-video.md#the-pixel-clock-and-genlock)). They can also cooperate as a
hyperpipe, in which each draws every second or third image.†

## Displaying the Configuration

<!-- ix gfxinfo command; hinv command; revision: display -->
The command **gfxinfo** prints a description of all pipes. With the option **-v**, and only for the
superuser, it also reads the revisions of the chips over the scan chains. This is the output for a
Crimson system with one RM5 board:

```
Graphics board 0 is "REC" graphics.
        Managed (":0.0") 1280x1024
        Display 1280x1024 @ 60Hz
        8 GE (GE8 rev. 0x7/111)
        1 RM5 board (rev. 00112)
        Small pixel depth
        10-bit RGBA pixels
        Not using Multi-Channel Option
```

*Managed* means that an X server controls the pipe, and shows the name of its screen. [Table
2-7](#tab-boards-gfxinfo) explains the other lines. The digits of the revision numbers are explained
in [“Reading the Configuration”](13-microcode.md#reading-the-configuration).

<!-- table w=126,* -->
<a id="tab-boards-gfxinfo"></a>**Table 2-7** Output of the gfxinfo Command

| Line | Meaning |
|---|---|
| Display | Size of the screen and refresh rate of the current video format. The words *interlaced* or *stereo* follow if they apply |
| GE | Number of Geometry Engines, type of the geometry board, configuration code, and chip revisions |
| RM | Number, type and revision of the raster memory boards |
| Pixel depth | Size of a pixel in the frame buffer: small, medium or large |
| Pixels | Number of bits that the display generator receives for each color component, with or without alpha |
| Multi-Channel Option | Whether the video option board is in use. If it is, a line `MCO Display` for each channel stands in place of the line Display |
| VTX Graphics Subsystem | Appears only on a VTX system |
| Using only ... | Appears if `VENICE_SINGLE_GE` or `VSPAN` is set, which reduce the number of Geometry Engines or raster memory boards that are used |

The command **hinv** lists the graphics pipes together with the other hardware of the system. On
Onyx systems, it also shows the slot of the IO4 board and the number of the adapter to which a pipe
is connected.
