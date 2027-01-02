# Chapter 7. The GEF

<!-- ix GEF; FIFO: Geometry Engine -> GEF -->
This chapter describes the Geometry Engine FIFO chip (GEF), the application-specific circuit that
connects each i860XP to the rest of the graphics pipe. It covers these topics:

* [“What the GEF Does”](#what-the-gef-does)
* [“Receiving Packets”](#receiving-packets)
* [“The Input FIFO”](#the-input-fifo)
* [“Control and Status Registers”](#control-and-status-registers)
* [“Sending Words”](#sending-words)
* [“Conversions”](#conversions)
* [“Host Interface Registers”](#host-interface-registers)
* [“Feeding the Command Processor”](#feeding-the-command-processor)
* [“Output Order”](#output-order)
* [“Diverted Output”](#diverted-output)

The names of registers and conversions in this chapter are those of the header file *ge_gef.h*.
Names of registers in the host interface come from *ge_g.h*, *ge_mpg.h* and *ge_fcg.h*.

## What the GEF Does

There is one GEF for each Geometry Engine. To the processor, it looks like a part of memory: the
microcode reads its input from the chip and writes its output to it with ordinary load and store
instructions. [Figure 7-1](#fig-gef-block) shows the flow of data through the chip. The GEF performs
these functions:

* It receives the packets that the Command Processor sends and keeps them until the processor is
  ready.
* It presents the current packet to the processor.
* It converts the results of the processor from floating point to the number formats of the raster
  subsystem and assembles them into 48-bit words.
* It puts the output of all Geometry Engines in the order in which the Command Processor dealt their
  work.
* It sends words to the host interface: data for output DMA, commands for the Command Processor,
  interrupts and writes to the VC bus.
* It controls the dynamic memory of the Geometry Engine.

![Figure 7-1](figures/gef-block.svg)

<a id="fig-gef-block"></a>**Figure 7-1** Data Flow in the GEF†

Without the GEF, the processor would spend a large part of its time on things that it does badly. An
i860XP needs several instructions to convert a number to fixed point, shift it into position and
merge it with others. The GEF does all of this as a side effect of a store instruction.

## Receiving Packets

<!-- ix packet buffer: Geometry Engine; GEF_PBCMD register; GEF_PBDAT registers; slot -->
The *packet buffer* holds the packet that the Geometry Engine is working on. It appears in the
processor's address space at 0x2000 (`GE_INPUT_PACKET`). [Table 7-1](#tab-gef-pb) lists its
addresses.

<!-- table w=72,117,* -->
<a id="tab-gef-pb"></a>**Table 7-1** Packet Buffer Addresses Seen by the Geometry Engine

| Address | Name | Contents |
|---|---|---|
| 0x2000 | `GEF_PBCMD` | Command of the next packet. The read takes the packet from the FIFO |
| 0x2004 | `GEF_PBNOP` | Always 0xA0000000, the i860 instruction that does nothing |
| 0x2008 | `GEF_PBCMD_NOSWAP` | Command of the current packet |
| 0x2010 | `GEF_PBPIXCNT` | Number of pixels in the current packet (bits 4:0) |
| 0x2080–0x20FF | `GEF_PBDAT(0)`–`(31)` | The 32 data slots |

A read of `GEF_PBCMD` ends the use of the current packet and brings in the next one. If the FIFO is
empty, the GEF does not complete the read, and the processor stops until a packet arrives. There is
no interrupt and no status to test in normal operation.

The packet buffer is not cleared between packets. A slot that the Command Processor did not write
contains the value of the last packet that did write it. The microcode for vertices depends on this
rule (see [“Packets”](05-cp.md#packets)).

If the Command Processor closes a packet without giving a command, the GEF uses the *default
command*, which the Command Processor has stored before. It does the same when the sixteenth pixel
has arrived, because the packet is full then. Packets of an image all have the same command, and are
sent in this way.

<!-- ix packet buffer: executing from -->
The packet buffer can also hold a program. In packet-buffer code mode (bit 3 of `GEF_MODE`), its
slots appear a second time at the upper end of the address space, from 0xFFFFFF80 on.† The i860XP
begins at 0xFFFFFF00 after a reset, and finds the command of the next packet there. The command of
such a packet is a branch to slot 0, and the word after it is `GEF_PBNOP`, which fills the delay
slot. The microcode is loaded in this way (see [“Starting the Geometry
Engines”](06-ge.md#starting-the-geometry-engines)), and many diagnostic programs run entirely from
the packet buffer, so that they work even if the dynamic memory does not.

## The Input FIFO

<!-- ix input FIFO: Geometry Engine; DRAM FIFO; load balance -->
The Command Processor deals packets in a fixed rotation, without regard to how busy each Geometry
Engine is. The time that a group of vertices takes varies: a triangle that must be clipped takes
several times as long as others. The input FIFO makes up for the differences. As long as no FIFO is
full, a slow packet delays only one Geometry Engine.

The GEF has an input FIFO on the chip whose pointers have 8 bits, enough for 256 entries.† An entry
is a word of a packet with its slot address. When the FIFO on the chip is nearly full, the GEF
continues it in the dynamic memory of the Geometry Engine.† The diagnostics call this extension the
*DRAM FIFO*. The microcode reserves 128 KB at 0xFFE00000 (`GE_DRAM_FIFO_ADDR`) for it. An entry
takes 8 bytes there, and the GEF moves them in blocks of 8, a burst of 64 bytes.† The graphics
microcode does nothing to operate the extension but set it up when the host starts the Geometry
Engines. It allows it to hold 64 KB, or 8,192 entries.† Diagnostic programs can read its contents at
the virtual address 0xFFA00000 (`GE_DRAM_FIFO_VIRT_ADDR`).

If the FIFO of the current Geometry Engine is full in spite of this, the Command Processor waits,
and the FIFO of the host interface begins to fill.

## Control and Status Registers

<!-- ix GEF: registers; GEF_MODE register; GEF_DRAMCTL register; write buffer, GEF -->
The control registers begin at 0x01000000 (`GE_CONTROL_REGS`). [Table 7-2](#tab-gef-regs) lists
them. A dash means that the value after a reset is not specified. The graphics microcode writes only
`GEF_MODE` and the registers of the FIFO extension. The registers from 0x1000 on are status
registers, which are of interest mainly for diagnostics and for tuning: `GEF_IFMAX`, `GEF_DFMAX` and
`GEF_OFMAX`, for example, contain the largest size that each FIFO has reached. The *write buffer*
takes the stores of the processor, so that the processor does not have to wait until they are
carried out.‡

<!-- table w=54,99,68,* wide -->
<a id="tab-gef-regs"></a>**Table 7-2** Control and Status Registers of the GEF

| Offset | Name | Reset Value | Function |
|---|---|---|---|
| 0x0008 | `GEF_MODE` | 8 | Mode bits: see [Table 7-3](#tab-gef-mode) |
| 0x000C | | 0 | Reads the output control register, `GEF_OUTCTL` |
| 0x0010 | `GEF_PBSWAP` | – | Brings in the next packet without a read of its command† |
| 0x0018 | `GEF_DRAMCTL` | 0x180 | Dynamic memory: refresh interval (7:0), chip type (8), page mode off (9), refresh now (10) |
| 0x0020 | `GEF_DFSIZE` | 0 | Largest amount of data in the FIFO extension, in units of 64 bytes† |
| 0x0024 | `GEF_DFLEN` | 1 | Memory of the FIFO extension in units of 4 KB, less 1† |
| 0x0028 | `GEF_OUTFIFO` | – | Direct access to the output FIFO |
| 0x0030 | `GEF_DGCMD` | – | Diagnostics: command (7:0), `GEOWN` (8), `PB_HOLD` (9), `GE_HOLD` (10), `BRDY_OUT` (12), `INT_OUT` (13), handshake with the scan chain (14, 15) |
| 0x0038 | `GEF_DGADR` | – | Diagnostics: address |
| 0x003C | `GEF_DGDATA` | – | Diagnostics: data |
| 0x1000 | `GEF_PBDEFCMD` | 0 | Default command |
| 0x1010 | `GEF_IFPTR` | – | Input FIFO: read pointer (7:0), full (12), almost full (13), empty (14), almost empty (15), write pointer (23:16) |
| 0x1014 | `GEF_IFMAX` | 0 | Input FIFO: largest size so far |
| 0x1018 | `GEF_OFPTR` | – | Output FIFO: read pointer (8:0), full (12), almost full (13), empty (14), buffer available (15), write pointer (24:16) |
| 0x101C | `GEF_OFMAX` | 0 | Output FIFO: largest size so far |
| 0x1020 | `GEF_DFRP` | 0 | FIFO extension: read pointer (21:3) |
| 0x1024 | `GEF_DFWP` | 0x03000000 | FIFO extension: write pointer (21:3), full (24), empty (25) |
| 0x1028 | `GEF_INFIFO` | – | Direct access to the input FIFO |
| 0x1030 | `GEF_WRBUF` | – | Direct access to the write buffer |
| 0x1040 | `GEF_PMFULL` | 0 | Performance monitor: all clocks since it was cleared† |
| 0x1044 | `GEF_PMDEAD` | 0 | Performance monitor: clocks of dead time, as bits 5 and 6 of `GEF_MODE` select† |
| 0x1048 | `GEF_WBPTR` | – | Write buffer: read pointer (3:0), write pointer (7:4), full, almost full, empty, almost empty (8–11) |
| 0x104C | `GEF_DFMAX` | 0 | FIFO extension: largest size so far (18:0) |

<!-- table w=36,144,* -->
<a id="tab-gef-mode"></a>**Table 7-3** Bits of `GEF_MODE`

| Bit | Name | Meaning If Set |
|---|---|---|
| 0 | `GEF_MODE_WB_MAN` | The write buffer is operated by hand (diagnostics) |
| 1 | `GEF_MODE_OF_MAN` | The output FIFO is operated by hand (diagnostics) |
| 2 | `GEF_MODE_IF_MAN` | The input FIFO is operated by hand (diagnostics) |
| 3 | `GEF_MODE_PB_CODE_MODE` | The processor can execute from the packet buffer |
| 4 | `GEF_MODE_CACHE_EN` | The processor may cache the dynamic memory |
| 5 | `GEF_MODE_IN_DEAD_EN` | `GEF_PMDEAD` counts dead clocks at the input† |
| 6 | `GEF_MODE_OUT_DEAD_EN` | `GEF_PMDEAD` counts dead clocks at the output† |
| 8 | `GEF_MODE_BUF_AVAIL` | Selects the meaning of the “buffer available” flag‡ |

The graphics microcode runs with a value of 0x10. While the host collects statistics
(`START_STATS`), it sets bit 5, bit 6, or both as well. The registers can also be reached through
the scan chain of the GE8 or GE10 board. The diagnostics use this path to examine a Geometry Engine
whose processor does not run. They also pass commands to the processor through `GEF_DGCMD`,
`GEF_DGADR` and `GEF_DGDATA` while the input FIFO is operated by hand, for example to read its
contents.

## Sending Words

### The Output Address

<!-- ix output address; GEF_OUTREGS; Triangle Bus: stores to -->
The microcode sends a word by storing a value at an address in the region that begins at 0x02000000
(`GE_OUTPUT_FIFO`). The address is not that of a memory cell. Its fields tell the GEF what to do
with the value, as [Figure 7-2](#fig-gef-outaddr) shows.

![Figure 7-2](figures/gef-outaddr.svg)

<a id="fig-gef-outaddr"></a>**Figure 7-2** Output Address

### The Output Register

<!-- ix output register: GEF; GEF_SEND_PGS macro; GEF_HOLD_PGS macro -->
The words of the Triangle Bus have 48 bits, and most of them contain more than one number. The GEF
has a 48-bit *output register* in which such a word is assembled. Each store does the following:

1. The GEF converts the value according to the conversion code.
2. It replaces one field of the output register with the result. The code also determines the
   position of the field. All other bits keep their values.
3. If the SEND bit is set, the GEF puts the whole output register, together with the register number
   from the address, in the output FIFO.

The header file defines the macros `GEF_HOLD_PGS`, for a store that only converts, and
`GEF_SEND_PGS`, for one that also sends. The following statements draw a point. [Figure
7-3](#fig-gef-build) shows the output register after each of them.

```
GEF_HOLD_PGS(float, F14p0S34,   PG_XY_POINT) = y;
GEF_HOLD_PGS(float, FX9p1p3S13, PG_XY_POINT) = x_last  / 10.0;
GEF_SEND_PGS(float, FX9p1p3,    PG_XY_POINT) = x_first / 10.0;
```

![Figure 7-3](figures/gef-build.svg)

<a id="fig-gef-build"></a>**Figure 7-3** Assembling a Word in the Output Register

The register number of a store without SEND has no effect. A value that has not changed since the
last word need not be stored again. There is a single output register, which words for the host
interface use as well.

A 64-bit store counts as one value. The macros take the type of the value as their first argument.
The type `double` is used for depth, which needs more than the 24 significant bits of a
single-precision number, and for *passthrough* words, whose upper half is an address on the raster
memory boards and whose lower half is the data (see [“Passthrough
Words”](08-tbus.md#passthrough-words)).

## Conversions

<!-- ix conversion: GEF; fixed-point formats; F14p0S34 conversion -->
The names of the conversions describe their results. *F* begins a fixed-point number, followed by
the number of integer bits, the letter *p* and the number of fraction bits. *S* and a number give
the position of the lowest bit, if it is not bit 0. *FX* is the format of raster *x* coordinates,
*C* a color, and *CS* a color that is clamped.

### Numbers

[Table 7-4](#tab-gef-numeric) lists the conversions for numbers. The GEF multiplies the value by
2<sup>*f*</sup>, where *f* is the number of fraction bits, and rounds to the nearest integer. Values
halfway between two integers are rounded away from zero. A result that is too large for the field is
not clamped: its upper bits are lost.

<!-- table w=36,81,54,* -->
<a id="tab-gef-numeric"></a>**Table 7-4** Numeric Conversions

| Code | Name | Bits | Typical Use |
|---|---|---|---|
| 0x0D | `F23p0S25` | 47:25 | Large edge slopes in *y* |
| 0x0E | `F25p0` | 24:0 | Large edge slopes in *x* |
| 0x0F | `F34p0` | 33:0 | Large edge values |
| 0x10 | `F14p0S34` | 47:34 | *y* coordinates |
| 0x11 | `F15p19` | 33:0 | Edge values |
| 0x12 | `F6p19` | 24:0 | Edge slopes in *x*; edge thresholds |
| 0x13 | `F4p19S25` | 47:25 | Edge slopes in *y*; edge thresholds |
| 0x14 | `F13p10S25` | 47:25 | Color at the first pixel |
| 0x15 | `F13p12` | 24:0 | Color leaps |
| 0x18 | `F36p12` | 47:0 | Slopes of colors; depth and texture coordinates with their slopes |
| 0x19 | `F48p0` | 47:0 | 48-bit integers |
| 0x1A | `F16p32` | 47:0 | Fractions with 32 bits |

### Raster *x* Coordinates

<!-- ix raster x coordinate: conversion; FX9p1p3 conversion -->
Columns of pixels are numbered in groups of ten, because the five Fragment Generators of a raster
memory board own two columns each. The conversions `FX9p1p3` (code 0x16, bits 12:0) and `FX9p1p3S13`
(code 0x17, bits 25:13) expect a tenth of the coordinate. They round to the nearest column *x* and
produce

*x'* = 16 × (*x* div 10) + (*x* mod 10)

The number of the group is in the upper 9 bits, and the position in the group in the lower 4. The
upper bit wraps like that of a signed number, so coordinates between –2560 and 2559 can be
represented.†

### Colors

<!-- ix color: conversion; C12p4RGBA conversion; F0p12R conversion -->
Colors on the Triangle Bus have 12 bits for each component. [Table 7-5](#tab-gef-color) lists the
conversions that produce them.

<!-- table w=54,99,* -->
<a id="tab-gef-color"></a>**Table 7-5** Color Conversions

| Code | Name | Function |
|---|---|---|
| 0x01 | `C12p4RGBA` | Takes four 16-bit components from a 64-bit store. The upper 12 bits of each go into the 48-bit word, red in bits 11:0, green in 23:12, blue in 35:24 and alpha in 47:36 |
| 0x02 | `C12p4MONO` | Takes one 16-bit component, and puts its upper 12 bits in the places of red, green and blue |
| 0x03 | `CS27p4MONO` | The same for a signed integer with four fraction bits, which is clamped to the range of 0 through 4095 |
| 0x04–0x07 | `CS27p4R`, `G`, `B`, `A` | The same as `CS27p4MONO` for a single component† |
| 0x1B | `F0p12MONO` | Converts a number between 0.0 and 1.0, and puts it in the places of red, green and blue |
| 0x1C–0x1F | `F0p12R`, `G`, `B`, `A` | The same for a single component |

The conversions from floating point clamp the value to the range from 0 through 4095/4096, multiply
it by 4096 and discard the fraction.

### Raw Data

The code `PASS` (0) puts the bits of the value in the output register without a change. A 32-bit
store replaces bits 31:0, and a 64-bit store the whole register.

## Host Interface Registers

<!-- ix MPG-side registers; host interface: registers for Geometry Engines -->
If bit 16 of the output address is set, the word goes to the host interface, and the register number
selects one of its registers. [Table 7-6](#tab-gef-host) lists the groups of registers in the MPG
and in the FCG. [Table A-6](a-registers.md#tab-mpgside-regs) describes them one by one. The macros
for these stores are `GEF_HOLD_MPG` and `GEF_SEND_MPG`, for both kinds of host interface. Nearly all
of them use the code `PASS`. The exception is the packer, whose input is a word of four 12-bit
components like one for the frame buffer.

<!-- table w=63,63,* -->
<a id="tab-gef-host"></a>**Table 7-6** Host Interface Registers for the Geometry Engines

| MPG | FCG | Function |
|---|---|---|
| 0x10 | 0x10 | Retrace sequence number (see [“Vertical Retrace”](03-mpg.md#vertical-retrace)) |
| 0x11, 0x12 | 0x11, 0x12 | Commands for the Command Processor (see [“Feeding the Command Processor”](#feeding-the-command-processor)) |
| 0x20–0x31, 0x3D–0x3F | 0x20–0x38 | Packer, which assembles pixels into host words (see [“The Packer”](03-mpg.md#the-packer)) |
| 0x41, 0x42, 0x4A | 0x40–0x42 | Writes to the VC bus (see [“The VC Bus Window”](03-mpg.md#the-vc-bus-window)) |
| 0x50 | 0x6F | GEF interrupt (see [“Messages to the Kernel”](03-mpg.md#messages-to-the-kernel)) |
| 0x60–0x6A | 0x60, 0x61, 0x63–0x68 | Output DMA (see [“Output DMA”](03-mpg.md#output-dma)) |
| 0x70, 0x72, 0x74 | 0x70, 0x72, 0x74 | Not sent to the host interface: registers of the GEF itself |

The last line of the table contains three registers of the GEF that have output addresses rather
than control addresses. The reason is that a store to them must keep its place among the words that
the microcode sends before and after it. [“Output Order”](#output-order) describes `GEF_ENDPKT`
(0x74), and [“Diverted Output”](#diverted-output) describes `GEF_OUTCTL` (0x72). The third,
`GEF_TBUS_START` (0x70), has no use in normal operation.†

## Feeding the Command Processor

<!-- ix G_FEED_CP register; Command Processor: commands from Geometry Engines; readback: starting
     -->
Sometimes only a Geometry Engine knows what the Command Processor must do next. To read pixels back,
for example, the Command Processor needs the number of columns and rows, which depend on the
position of the window and of the scissoring rectangle. These are known to the Geometry Engines. In
such cases, one Geometry Engine sends a command to the Command Processor, through two registers of
the host interface:

* `G_FEED_CP` (0x11) takes the words of the command except the last. The first of them contains the
  FIFO command number.
* `G_FEED_CP_END` (0x12) takes the last word.

The command that starts such an operation is `cp_feed_cp_from_gef`. Its handler sends
`GE_FEED_CP_FROM_GEF` to one Geometry Engine and ends. The host interface then gives the words of
the Geometry Engine to the Command Processor before the next command from the host.† If there is
nothing to do, the Geometry Engine sends a single word of 0 to `G_FEED_CP_END`. The most frequent
user of this mechanism is the command that starts a readback, `cp_do_read`.

## Output Order

<!-- ix output order; ENDPKT; GEF_ENDPKT register; output bus: Geometry Engines; GEOUT bus -->
OpenGL and IRIS GL promise that primitives have their effect in the order in which the program
issues them. The Geometry Engines work on different primitives at the same time and finish in any
order. The GEFs restore the original order, because they share a bus to the Triangle Bus and the
host interface, the *GEOUT bus*, and only one of them may use it at a time.

The rule is the same as for the input: the bus goes around in a fixed rotation. Each GEF passes the
grant to the next one on a line that connects the two (`GRANTOUT_L` and `GRANTIN_L`).† A GEF that is
not at its turn keeps its output in the output FIFO. The FIFO has room for 512 entries.† When the
microcode has sent the last word that belongs to a packet, it stores to `GEF_ENDPKT` (0x74). The
store passes through the output FIFO like all others. When it reaches the end, the bus goes to the
next Geometry Engine. [Figure 7-4](#fig-gef-order) shows an example.

![Figure 7-4](figures/gef-order.svg)

<a id="fig-gef-order"></a>**Figure 7-4** Three Geometry Engines Sharing the Output Bus

A Geometry Engine is thus never delayed by one that comes after it, and it can run ahead of those
before it until its output FIFO is full.

<!-- ix ENDPKT: categories -->
For the scheme to work, the ends of packets on the output side must match the dealing of packets on
the input side exactly. If a routine sends one ENDPKT too few, the pipe stops, because all others
wait for it. If it sends one too many, words are out of order from then on. Each Geometry Engine
command therefore has a category that states who sends an ENDPKT. The comments in *gecmds.h* give
the category, as does [Appendix C, “Geometry Engine Commands”](c-gecommands.md).

<!-- table w=90,* -->
<a id="tab-gef-endpkt"></a>**Table 7-7** Categories of Geometry Engine Commands

| Category | Meaning |
|---|---|
| ENDPKT | Each Geometry Engine that receives the command sends one ENDPKT. A single command that ends a group of vertices belongs here, and so do broadcast commands whose output comes from every Geometry Engine |
| NO ENDPKT | None is sent. The command has no output, or the output belongs to a packet that a later command will end |
| ACTIVE ENDPKT | The command is broadcast, but only the *active* Geometry Engine, the one that is current for the Command Processor, sends output and an ENDPKT |
| EXTRA ENDPKT | All send an ENDPKT, and the active one sends another after that. The active one can write something before the output of the others and something after it |
| MAYBE ENDPKT | All send an ENDPKT or none does, depending on state that is the same in all of them |

[Table 7-7](#tab-gef-endpkt) explains the categories. State commands with effects on the raster
memory boards are of the category ACTIVE ENDPKT: every Geometry Engine updates its copy of the
state, but the raster memory boards must receive the new state once.

The commands of the category EXTRA ENDPKT are used for answers to queries. `GE_START_RDATA` makes
the active Geometry Engine set up the output DMA. Then each of the others can append data, and
`GE_FINISH_RDATA` lets the active one complete the transfer with a flag that tells the host that the
answer is there.

## Diverted Output

<!-- ix GEF_OUTCTL register; diverted output; diagnostics: GEF output -->
The register `GEF_OUTCTL` (0x72) controls the output. [Figure 7-5](#fig-gef-outctl) shows its
fields.

![Figure 7-5](figures/gef-outctl.svg)

<a id="fig-gef-outctl"></a>**Figure 7-5** Output Control Register

`GEF_NUM` is the number of this GEF in the rotation. It is written when the Geometry Engines are
started. With the other fields, diagnostic programs can look at the words that would go to the
raster memory boards or to the host interface:

* If `PG_DIVERT` is set, words for the Triangle Bus go to the host interface instead, to the
  register that `MPG_DEST_ADR` names. With the number of `G_ODMA_DATA` (0x60), they end up in main
  memory.
* `MPG_DIVERT` does the same for words that are meant for the host interface.
* `HOLD_BUS` turns the arbitration off. An ENDPKT then has no effect, and the bus stays with this
  GEF.

A diverted word arrives as two 32-bit words. The first contains bits 31:0 of the data. The second
contains bits 47:32 of the data in its lower half, and above them the register number (bits 22:16),
a bit that is set for the host interface (bit 23) and the number of the GEF (bits 31:28).

In normal operation, the value is 0x6000 plus the number of the GEF: `MPG_DEST_ADR` names
`G_ODMA_DATA`, and all diversion bits are clear. If there is only one Geometry Engine, the microcode
sets `HOLD_BUS` as well.
