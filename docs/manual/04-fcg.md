# Chapter 4. The Onyx Host Interface: F Chip and FCG

<!-- ix FCG; host interface: Onyx; Onyx: host interface; GE10 board -->
This chapter describes how RealityEngine² and VTX graphics connect to an Onyx system. The work that
the MPG does on the MP Bus is shared here among several chips: the bus interface of each processor
gathers the graphics stores, the F chip on the IO4 board carries them over a cable, and the FCG on
the GE10 board feeds the pipe. The chapter covers these topics:

* [“The Path from Processor to Pipe”](#the-path-from-processor-to-pipe)
* [“Address Windows”](#address-windows)
* [“The Write Gatherer”](#the-write-gatherer)
* [“The Command Stream”](#the-command-stream)
* [“DMA on Onyx”](#dma-on-onyx)
* [“Interrupting the Stream”](#interrupting-the-stream)
* [“Interrupts on the Ebus”](#interrupts-on-the-ebus)
* [“Board Resources”](#board-resources)
* [“The F Chip”](#the-f-chip)
* [“Differences from the MPG”](#differences-from-the-mpg)

[Table A-4](a-registers.md#tab-fcg-regs) lists every FCG register. This chapter assumes that you
have read [Chapter 3, “The MPG Host Interface”](03-mpg.md), which explains the functions that the
two interfaces share.

## The Path from Processor to Pipe

<!-- ix Ebus; IO4 board; FCI; Flat Cable Interface -> FCI -->
Onyx and Challenge systems have no Sync Bus and no three-way transfers. All boards share the Ebus,
256 data bits wide, and all input and output goes through the IO4 board. The IO4 has two Flat Cable
Interfaces (FCIs), 64-bit synchronous links that connect it with one device each over a cable. A
RealityEngine² occupies one FCI. The chip at the IO4's end of the cable is the *F chip*; the chip at
the graphics end, on the GE10 board, is the *FCG*. [Figure 4-1](#fig-fcg-path) shows the path.

![Figure 4-1](figures/fcg-path.svg)

<a id="fig-fcg-path"></a>**Figure 4-1** From the Processors to the Command Processor on Onyx

Commands travel along this path in five steps:

1. The program stores a command or data with an ordinary uncached store.
2. The *CC chip*, the bus interface of each processor, collects the stores in its *write gatherer*.
   When a block of 128 bytes is full, or when software asks for it, the CC sends the block over the
   Ebus as one transaction.
3. The IO4 passes the block to the F chip, which sends it across the cable.
4. The FCG places the words in its FIFO.
5. The FCG takes the words from the FIFO, finds the commands among them, and passes each word to the
   Command Processor with its tag.

From the Command Processor on, the pipe is the same as that of a RealityEngine. The Command
Processor and the Geometry Engines run other versions of the same microcode; see [Chapter 13,
“Microcode Images and Initialization”](13-microcode.md).

## Address Windows

<!-- ix address space: FCG; IO4 board: windows; small window; large window -->
Each device on the IO4 is an *adapter* with a number from 1 to 7 and two windows of physical address
space, a *small window* of 64 KB and a *large window* of 128 MB. The first graphics pipe is adapter
2 of the IO4, and adapter 3 is the VME bus. Another pipe needs the FCI of a mezzanine board on the
IO4 (adapter 5 or 6)†, or a second IO4. IRIX accepts at most two pipes on one IO4.

The small window shows the registers of the F chip and the FCG. The large window begins with the
same 64 KB and goes on with the VC bus and the board's EEPROM, as [Table 4-1](#tab-fcg-windows)
shows. Each register occupies a doubleword. An FCG register answers at both words of it†; IRIX uses
the word at the lower address. An F chip register is read and written as a doubleword, with the
value in its low half.

<a id="tab-fcg-windows"></a>**Table 4-1** Contents of the Graphics Windows on Onyx

| Offset | Window | Contents |
|---|---|---|
| 0x000000–0x00027F | Both | F chip registers |
| 0x008000–0x00A81F | Both | FCG registers |
| 0x800000–0x87FFFF | Large | VC bus, one register to a doubleword |
| 0x900000–0x97FFFF | Large | VC bus, writes queued in the VC FIFO |
| 0xA00000–0xA7FFFF | Large | VC bus, push data† |
| 0xC00000–0xDFFFFF | Large | Board EEPROM, one byte to a doubleword |

### Mapping into a Graphics Process

<!-- ix mapping: graphics registers; variable-length commands: address -->
As on the MP Bus, a graphics process has the command FIFO in its address space, and of the rest of
the hardware only what it needs to draw. The command area is larger, because every command occupies
32 bytes of addresses, and it appears twice: commands stored in the second copy carry a flag that
marks them as variable in length. [Table 4-2](#tab-fcg-map) lists the areas. Kernels with pages of
16 KB align the areas to their page size. This holds for every R8000 and R10000 system, and for
R4400 systems from IRIX 6.2 on.

<a id="tab-fcg-map"></a>**Table 4-2** The Graphics Mapping of a Process on Onyx

| 4 KB Pages | 16 KB Pages | Size | Contents |
|---|---|---|---|
| 0x002000 | 0x004000 | 16 KB | User FIFO, commands 0x000–0x1FF |
| 0x006000 | 0x008000 | 16 KB | Privileged FIFO, commands 0x200–0x3FF |
| 0x00A000 | 0x00C000 | 16 KB | User FIFO, variable-length commands |
| 0x00E000 | 0x010000 | 16 KB | Privileged FIFO, variable-length commands |
| 0x012000 | 0x014000 | 8 or 16 KB | Return data (*rdata*) |
| 0x014000 | 0x018000 | 4 or 16 KB | Flush area: a read here waits until earlier stores have left the bus |
| 0x020000 | 0x020000 | 4 or 16 KB | F chip registers (diagnostics, **gfxinit**) |
| 0x028000 | 0x028000 | 12 or 16 KB | FCG registers (diagnostics, **gfxinit**) |
| 0x100000 | 0x100000 | 512 KB | VC bus (diagnostics, **gfxinit**) |
| 0x180000 | 0x180000 | 512 KB | VC bus through its FIFO (diagnostics, **gfxinit**) |
| 0x200000 | 0x200000 | 2 MB | Board EEPROM (diagnostics, **gfxinit**) |

## The Write Gatherer

<!-- ix write gatherer; CC chip; WGDST register -->
A store that crosses the system by itself wastes most of a bus transaction. The CC chip therefore
gathers graphics stores. Its input is an area of physical addresses that begins at 0x18300000. The
address of a store carries the command, as [Figure 4-2](#fig-gather-address) shows; the CC places
the command in the stream as a word of its own, followed by the data.

![Figure 4-2](figures/gather-address.svg)

<a id="fig-gather-address"></a>**Figure 4-2** Address of a Store into the Write Gatherer

A word is stored at offset 0xC of the command's 32 bytes, a doubleword at offset 0. A store for a
command whose low eight bits are zero adds data and no command word. The commands `set_ptr` (0x100)
and `set_base` (0x300) are therefore stored like data: first the number of the command, then its
value.

The register `WGDST` (0x18000300) names the destination. It contains the physical address of the
large window of the graphics pipe (bits 34:27), and the slot and number of the processor itself
(bits 13:8). Bit 16 marks the end of a series. Bit 15 marks the words as privileged†; IRIX always
sets it. The kernel loads the register whenever it gives a processor to a graphics process. Before
it changes the register, it flushes the gatherer and waits until the gatherer is empty: a read of
0x18300000 gives the number of words that are still in it.

<!-- ix flush: write gatherer; cp_wg_flush commands -->
Words may stay in the gatherer as long as it is not full. Software must flush it when it needs an
answer, when it is done with a picture, and before a process that draws leaves its processor. A
store to one of the commands 0x0FF, 0x1FF, 0x2FF and 0x3FF does this; the CC sends what it holds and
does not pass the command on. A library that must also know when the words have crossed the bus then
reads from the flush area.

### R10000 Processors

<!-- ix R10000 processor: graphics stores; uncached accelerated attribute; GRDST register -->
The R10000 processor contains a gatherer of its own, the *uncached accelerated* buffer, which
collects stores to pages with that attribute as long as their addresses follow one another or are
all the same. The CPU board sends each full block to the adapter that the register `GRDST` names.
`GRDST` has the layout of `WGDST`.

Because the processor sends blocks and not addresses, a command cannot be hidden in the address of a
store. On these systems, software stores the command word itself, then the data, all at the first
address of the FIFO area. Any uncached load empties the buffer.

### R8000 Processors

The CPU board of an R8000 system has a write gatherer and a register `WGDST`, but software stores
the command word itself here too. The words go to the first two doublewords of the FIFO area. A
store at offset 0x20 flushes the gatherer.

The FCG receives the same stream from all kinds of processor.

## The Command Stream

<!-- ix command stream, FCG; command mapper; CMD_MAPPER registers; command word -->
On the MP Bus, every FIFO entry carries a tag. On Onyx the FIFO holds plain words, and the FCG must
find the commands by counting. A *command word* is followed by the command's data, and the word
after the data is the next command word. [Figure 4-3](#fig-fcg-stream) shows three commands in the
stream.

![Figure 4-3](figures/fcg-stream.svg)

<a id="fig-fcg-stream"></a>**Figure 4-3** Commands in the FCG's Stream

The FCG learns the number of data words in one of two ways:

* The *command mapper* is a table of 64 entries. The low six bits of the command select an entry,
  which holds the number of data words minus one. All commands with the same low six bits must
  therefore agree in length, which explains the scattered numbering of the commands on Onyx (see
  [“Command Numbers”](14-commands.md#command-numbers)). Software loads the table from the file
  *fcg.u*.
* A command with the *variable* flag, bit 10 of the command word, carries its count in its first
  data word. The FCG uses this word and does not pass it on.†

[Figure 4-4](#fig-fcg-cmdword) shows the layout of the command word. The FCG passes the first data
word to the Command Processor with the command as its tag, and the others with a tag of zero,
exactly as they would arrive from an MPG.

![Figure 4-4](figures/fcg-cmdword.svg)

<a id="fig-fcg-cmdword"></a>**Figure 4-4** The Command Word and the FCG's State Word

A stream of this kind has no redundancy. If a program stores one word too few or too many,
everything after it is misread. Libraries must send exactly the number of words that the mapper
announces, and the kernel must restore the position in the stream when it returns the pipe to a
process that it interrupted.

### Commands for the FCG Itself

<!-- ix FCG: its own commands; set_count command; start_dma command -->
Commands whose low six bits are zero belong to the FCG and never reach the Command Processor. The
only exception is 0x180, with which the Geometry Engines feed commands back to the Command
Processor. [Table 4-3](#tab-fcg-own) lists them. Each takes one word of data.

<a id="tab-fcg-own"></a>**Table 4-3** Commands That the FCG Executes

| Command | Name | Function |
|---|---|---|
| 0x040 | `start_dma` | Starts an input DMA; the data word is the number of words that the interrupted command still needs |
| 0x080 | `set_tptr` | Address of the DMA vector list |
| 0x0C0 | `set_tlen` | Length of the vector list, in words |
| 0x100 | `set_ptr` | Address of the first block of data |
| 0x140 | `set_len` | Length of the first block, in words |
| 0x1C0 | `set_count` | The next *n* words are data of the current command |
| 0x300 | `set_base` | Address that is added to all addresses of a process's DMA |
| 0x340 | `set_range` | Number of bytes that a process's DMA may reach from the base |
| 0x380 | `stoppable` | The input DMA may be interrupted again |

Commands 0x200, 0x240, 0x280, 0x2C0 and 0x3C0 are unused. So are the four flush commands of the
gatherer, which never reach the FCG.

### The FIFO

<!-- ix FIFO: of the FCG; FIFO: high-water mark -->
The FCG's FIFO holds 4096 words. Like the MPG's, it has programmable marks, in steps of 16 words,
that raise interrupts. IRIX sets the high-water mark at 2048 words and the low-water mark at 1024.
The distance from the high-water mark to the end leaves room for the words that are still in the
gatherers and on the cable when a processor stops. There is a third mark, the *very high-water
mark*, which raises the overflow interrupt. IRIX sets it to its largest value.

## DMA on Onyx

<!-- ix input DMA: Onyx; output DMA: Onyx; I/O address; map RAM -->
The F chip performs the FCG's DMA. Its addresses are not physical memory addresses but *I/O
addresses*, which the IO4 translates with its *map RAM*. An entry of the map RAM covers 2 MB of I/O
address space and either gives the physical address of 2 MB of memory or points to a table of 512
page numbers. An I/O address has 34 bits. The FCG supplies the lower 32; the upper two come from its
register `PROG_FCI` and give each pipe a quarter of the map RAM to itself.

This translation makes scattered memory look contiguous, with these consequences:

* Output DMA needs no page list. The Geometry Engine writes the I/O address of the first word to
  `ODMA_OFFSET` and the length to `ODMA_COUNT`; there is no `ODMA_TABLE` register.
* Input DMA can transfer one block with `set_ptr` and `set_len`, a list of blocks with `set_tptr`
  and `set_tlen`, or both, the block first.
* A process can be allowed to start its own DMA. The kernel sets a base and a range with the
  privileged commands `set_base` and `set_range`, and the process uses the other commands from its
  own FIFO pages. An address beyond the range raises the error interrupt. The libraries make no use
  of this facility.

An input DMA delivers its words into the command stream. They are counted like words that a
processor stored, so a DMA may supply the data of a single long command, or a whole series of
commands with their data.

### The Packer

<!-- ix packer: of the FCG; nibble selection; NIBSEL registers -->
The FCG's packer, which turns pixels into host words for output DMA, has a more general design than
that of the MPG. It treats each 48-bit input as twelve *nibbles* of 4 bits and works on it in up to
four *cycles*, called A through D. In each cycle, it performs these steps:

1. It selects eight nibbles, in any order, to form a 32-bit value. Nibbles of zeros or ones can take
   the place of nibbles of the input.
2. It keeps a part of the value: one bit, or 4 through 32 bits in steps of four.
3. It shifts this part into the output word, from the left or from the right.

Every format is a choice of nibbles. To widen a component to 16 bits, for example, a cycle selects
its upper nibble twice. [Table 4-4](#tab-fcg-packer) lists the registers.

<!-- table w=62,108,* -->
<a id="tab-fcg-packer"></a>**Table 4-4** Packer Registers of the FCG

| Address | Register | Contents |
|---|---|---|
| 0x20–0x22 | | Data, start and flush as in the MPG |
| 0x2A–0x2D | `PACKER_NIBSEL_A`–`D` | Eight codes of 4 bits: 0–11 select a nibble, 12 gives zeros, 13 ones |
| 0x2E | `PACKER_CYCLE` | Number of cycles less one |
| 0x2F | `PACKER_DATA_USED` | Bits 0–3: the input is used up after cycle A, B, C or D |
| 0x30–0x33 | `PACKER_SIZE_A`–`D` | 0 none, 1–4 the single bit 0–3, 5–12 the size in nibbles plus 4 |
| 0x34 | `PACKER_DIRECTION` | 0 left, 1 right |
| 0x35 | `PACKER_CTRL` | The registers 0x2E through 0x34 in one word |
| 0x36 | `PACKER_STARTOFF` | Position of the first bit of a row |
| 0x37 | `PACKER_ENDIAN` | Byte order: 0 unchanged, 1 transposed, 2 swapped, 3 both. These are not the codes of the MPG |
| 0x38 | `PACKER_DATASTREAM` | Unit of the byte order: 0 byte, 1 halfword, 2 word |

## Interrupting the Stream

<!-- ix context switch: FCG; passthrough mode: FCG; state word, FCG; IDMA_CNTL register: FCG -->
When the kernel takes the pipe from a process, the FCG may be in the middle of a command. The kernel
cannot wait for the end, since the process may have to run again to deliver it. The register
`IDMA_CNTL` solves this in the following way:

1. The kernel writes the context switch command to `IDMA_CNTL` with the *passthrough* bit (bit 10)
   and the *unstoppable* bit (bit 11) set.
2. The FCG passes the command to the Command Processor, followed by seven words of its own state.
   The first is the state word, laid out as in [Figure 4-4](#fig-fcg-cmdword): the command in
   progress, whether it is variable in length, whether an input DMA was running, and whether its
   first data word is still to come. The second is the number of data words that it still lacks. The
   others are the addresses and lengths of the interrupted DMA.
3. From now on the FCG does not interpret the stream. It passes each word that is still in the FIFO
   as a pair, the word and its privilege bit.†
4. The kernel stores a last word with the end mark set in `WGDST`. When this word leaves the FIFO,
   passthrough ends.

The Geometry Engines write all these words to memory with the rest of the context. When the process
runs again, the kernel sends them back. A command that was cut in two is completed with `set_count`,
which tells the FCG that the words that follow are data, or by the count in `start_dma`.

## Interrupts on the Ebus

<!-- ix interrupt: FCG; interrupt: Ebus level -->
The FCG sends interrupts as Ebus transactions. An Ebus interrupt has a *level* from 1 to 127 and a
destination. The FCG has one destination for all its sources, in the register `PROG_INTR_DST`: the
Ebus slot of a processor board (bits 5:2) and the number of a processor on it (bits 1:0). There is
one register for each source, with the level in bits 6:0 and an enable in bit 7.

IRIX gives every pipe eight consecutive levels. The first pipe has levels 0x38 through 0x3F, the
second 0x30 through 0x37, and the third 0x28 through 0x2F. [Table 4-5](#tab-fcg-intr) shows how they
are used.

<a id="tab-fcg-intr"></a>**Table 4-5** Interrupts of the FCG

| Source | Level Within the Pipe's Eight | Register |
|---|---|---|
| Error: DMA or parity | 0 | `ERROR_INTR` (0x9880) |
| FIFO above high water | 1 | `FIFO_HIGH_INTR` (0x9888) |
| FIFO below low water | 2 | `FIFO_LOW_INTR` (0x9890) |
| FIFO overflow | 3 | `FIFO_OVERFLOW_INTR` (0x9898) |
| Output DMA overrun | 4 | `ODMA_INTR` (0x98B0) |
| Vertical retrace | 5 | `VIDEO0_INTR` (0x98A0) |
| Alternate video | 6 | `VIDEO1_INTR` (0x98A8) |
| Geometry Engine message | 7 | `GEF_INTR` (Geometry Engine register 0x6F) |

The Geometry Engines send the message interrupt themselves, with the level and the destination that
the kernel has given them, by writing their register `GEF_INTR`. Its fields are the level (bits
6:0), the destination (bits 13:7) and the enable (bit 14). The protocol is the one described in
[“Messages to the Kernel”](03-mpg.md#messages-to-the-kernel).

Only the message of a Geometry Engine is acknowledged to the host interface, as on the MP Bus: the
handler writes to the register `GEF_INTR_CLEAR` (0x9900). The level of every interrupt stays pending
in the processor's CC chip until the kernel clears it. The kernel does this by writing the number of
the level to the chip's register `CIPL0` (0x18000830), before it calls the handler.

## Board Resources

<!-- ix EEPROM: GE10 board; GE10prom.u file; JTAG: FCG; Geometry Engine: number installed -->
The registers of the DG2 are directly addressable. A processor reads or writes VC bus address *a* at
offset 0x800000 + 8*a* of the large window; there are no address, data and trigger registers as in
the MPG. Writes at 0x900000 + 8*a* go through the VC FIFO. The register `VC_FIFO_RDY` (0x8018) tells
whether that FIFO can take another word.

The board's EEPROM appears in the large window from offset 0xC00000, one byte to a doubleword. It
holds the image *GE10prom.u*. As on the GE8 board, software finds it with the help of `BOARD_ID`
(0x8000), which reads 0xEE180000 here. The high byte says that the board has an EEPROM, and the
rest, multiplied by 8, is the EEPROM's offset in the window.

Four registers replace the MPG's Ubus for the scan chains: `JTAG_CNTL` (0xA800) selects a chain,
`JTAG_DATA` (0xA808) and `JTAG_TMS` (0xA810) move it, and `MISC` (0xA818) shows the state of the
controller together with the board's jumpers. Bits 6:4 of `MISC` give the number of Geometry
Engines, as [Table 4-6](#tab-fcg-ges) shows.

<a id="tab-fcg-ges"></a>**Table 4-6** Geometry Engine Count in the MISC Register

| Bits 6:4 | Geometry Engines | Product |
|---|---|---|
| 7 | 12 | RealityEngine² |
| 6 | 10 | |
| 5 | 8 | |
| 4 | 6 | VTX |
| 3 | 4 | |
| 2 | 2 | |
| 1 | 1 | |

## The F Chip

<!-- ix F chip; F chip: mode register; F chip: TLB -->
The F chip is a general-purpose bridge between the IO4 and a flat cable; the same chip connects VME
adapters. Software touches it only to initialize the pipe, to flush its translation buffer, and to
report errors.

To reset the pipe, software writes 0 to the FCG's register `JTAG_CNTL` and then 1 to the F chip's
register `SW_FCI_RESET` (0x0058), which resets everything at the other end of the cable. Then it
sets `PROG_FCI`, `PROG_INTR_DST`, the interrupt registers and the marks of the FIFO.

`MASTER_ID` (0x0008) tells what is at the other end of the cable; 0x20 means an FCG. `MODE` (0x0030)
controls how the F chip handles DMA for the device. [Table 4-7](#tab-fchip-mode) shows the fields
and the values that IRIX sets for an FCG. An F chip of revision 1 gets only bit 0.

<a id="tab-fchip-mode"></a>**Table 4-7** The F Chip's Mode Register

| Bits | Field | Value for an FCG |
|---|---|---|
| 0 | Return read responses in order | 1 |
| 1 | Overlap commands | 1 |
| 2 | Buffer four cache lines for a DMA read (revision 2 and later) | 1 |
| 5:3 | Number of lines to prefetch | 4 |
| 8:6 | Largest number of DMA reads outstanding | 0 |
| 9 | Recognize the end mark | 0 |
| 10 | Allow DMA out of order | 0 |
| 11 | Read the next 32 bytes ahead | 0 |
| 12 | Allow reads of a quarter line | 0 |

The F chip keeps the last eight page translations in a small translation lookaside buffer. When the
kernel changes a mapping for graphics, it writes 0 to the eight registers `TLB_IO0` through
`TLB_IO7` (0x0200–0x0238), which makes all entries invalid. `TLB_FLUSH` (0x0068) takes an address
and a mask and discards the entries that match. IRIX uses it only for VME adapters.

`ERROR` (0x0070) collects the errors of the cable, of the IO4's internal bus and of address
translation; reading `ERROR_CLEAR` (0x0078) returns the same bits and clears them. The IO4 PROM and
the diagnostics use these registers to tell a broken cable from a broken board.†

## Differences from the MPG

[Table 4-8](#tab-mpg-fcg) compares the two host interfaces.

<!-- table wide -->
<a id="tab-mpg-fcg"></a>**Table 4-8** The MPG and the FCG Compared

| Function | MPG | FCG |
|---|---|---|
| Systems | POWER Series, Crimson, SkyWriter | Onyx |
| Geometry board | GE8 | GE10 (RealityEngine²), GE10V (VTX) |
| Path to the processor | MP Bus | Ebus, IO4, flat cable |
| Block transfer | Three-way transfer | Write gatherer |
| FIFO depth | 255 entries with tags | 4096 words without tags |
| Finding commands | By the address of the store | By counting words |
| Input DMA addresses | Physical, vector list | I/O addresses, block and list |
| Output DMA addresses | Page list | I/O address |
| VC bus access | Address, data and trigger registers | Window in the address space |
| Interrupt message | Sync Bus vector and processor | Ebus level and destination |
| Delay of the ping | 50 ms | 1 s |
| Command Processor clock† | 75 MHz | 100 MHz |
| Geometry Engines | 8 | 12 (RealityEngine²), 6 (VTX) |
