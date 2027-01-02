# Chapter 3. The MPG Host Interface

<!-- ix MPG; host interface: MP Bus; MP Bus -->
This chapter describes the MPG, the chip that connects RealityEngine graphics to the MP Bus of POWER
Series, Crimson and SkyWriter systems. It covers these topics:

* [“What the MPG Does”](#what-the-mpg-does)
* [“Address Space”](#address-space)
* [“The Command FIFO”](#the-command-fifo)
* [“Three-Way Transfers”](#three-way-transfers)
* [“Input DMA”](#input-dma)
* [“Output DMA”](#output-dma)
* [“The Packer”](#the-packer)
* [“Messages to the Kernel”](#messages-to-the-kernel)
* [“Interrupts”](#interrupts)
* [“Vertical Retrace”](#vertical-retrace)
* [“The VC Bus Window”](#the-vc-bus-window)
* [“The Ubus”](#the-ubus)
* [“Reset”](#reset)

[Table A-1](a-registers.md#tab-mpg-regs) lists every MPG register with its address, width and reset
value. Onyx systems have no MP Bus; the F chip and the FCG that take the MPG's place there are the
subject of [Chapter 4, “The Onyx Host Interface: F Chip and FCG”](04-fcg.md).

## What the MPG Does

<!-- ix GE8 board; Command Processor: input from the MPG -->
The MPG sits on the GE8 board between the MP Bus and the Command Processor. Toward the bus it is a
slave that accepts register reads and writes and command words, and a master that reads and writes
main memory for itself. Toward the graphics pipe it has one output, the stream of words that feeds
the Command Processor, and two inputs: the data and control words that the Geometry Engines send
back, and the vertical retrace from the DG2 board. [Figure 3-1](#fig-mpg-block) shows these paths.

![Figure 3-1](figures/mpg-block.svg)

<a id="fig-mpg-block"></a>**Figure 3-1** Data Paths of the MPG

The MPG performs these functions:

* It queues commands and data from the processors in a FIFO, the *upper FIFO*, and passes them to
  the Command Processor in order.
* It takes part in three-way transfers, in which a cache line moves from a processor's cache or from
  memory into the FIFO without a store for each word.
* It reads command data from main memory by input DMA (IDMA).
* It writes data that the Geometry Engines produce into main memory by output DMA (ODMA), and packs
  pixels into host formats on the way.
* It sends interrupts over the Sync Bus for FIFO levels, DMA completion, vertical retrace and
  Geometry Engine messages.
* It gives the processors a window onto the VC bus, which holds the registers and memories of the
  DG2 board.
* It gives access to the board's EEPROM, to its configuration jumpers and to the JTAG scan chains of
  the GE8, RM and DG2 boards.

## Address Space

<!-- ix address space: MPG; pipe: addresses; slot, MP Bus -->
Each graphics pipe is one device on the MP Bus and decodes a 4 MB slot of physical address space. A
system can hold two pipes, as [Table 3-1](#tab-mpg-pipes) shows. The devices' bus numbers also
determine the interrupt vectors that each pipe uses; see [“Interrupts”](#interrupts).

<a id="tab-mpg-pipes"></a>**Table 3-1** RealityEngine Pipes on the MP Bus

| Pipe | MP Bus Device | Physical Address | Kernel Address (Uncached) |
|---|---|---|---|
| 0 | 12 | 0x17000000 | 0xB7000000 |
| 1 | 13 | 0x17400000 | 0xB7400000 |

Only the first 16 KB of a slot are in use: the MPG's registers occupy the first 8 KB and the command
FIFO the next 8 KB. All registers are 32 bits wide and are accessed with word loads and stores.
[Figure 3-2](#fig-mpg-window) shows the window, and beside it the part of the window that a graphics
process sees.

![Figure 3-2](figures/mpg-window.svg)

<a id="fig-mpg-window"></a>**Figure 3-2** The MPG's Address Window and Its Mapping into a Process

### Mapping into a Graphics Process

<!-- ix mapping: graphics registers; user FIFO; privileged FIFO; rdata area -->
A graphics process does not call the kernel to draw. While a process owns the pipe, the kernel maps
the user half of the command FIFO and the areas that go with it into its address space. The
libraries place this mapping at the virtual address 0x2000, below the text of any program; the user
half of the FIFO is then at 0x4000. [Table 3-2](#tab-mpg-map) lists the parts of this mapping. A
process sees only the pages it may use; a store to one of the others causes a protection fault,
which the kernel turns into a signal.

<a id="tab-mpg-map"></a>**Table 3-2** The Graphics Mapping of a Process on the MP Bus

| Address | Size | Contents | Access |
|---|---|---|---|
| 0x2000 | 8 KB | Three-way hardware. POWER Series: only the second page, 0x3000, is mapped; it is the trigger page. Crimson: the pseudo three-way page | All graphics processes |
| 0x4000 | 4 KB | User FIFO: commands `u.lo` and `u.hi` | All graphics processes |
| 0x5000 | 4 KB | Privileged FIFO: commands `p.lo` and `p.hi` | Superuser (diagnostics, **gfxinit**) |
| 0x6000 | 4 KB | MPG registers | Superuser |
| 0x7000 | 8 KB | Return data (*rdata*): main memory that the pipe fills by output DMA | All graphics processes |

These addresses hold from IRIX 5.0 on. In IRIX 4.0.5 each of them is lower by 0x1000. The return
data area is ordinary memory that belongs to the context. A library that needs an answer from the
pipe, such as a matrix or an error code, marks a word there, sends the query, and spins until the
Geometry Engine's reply overwrites the mark.

## The Command FIFO

<!-- ix FIFO: upper; upper FIFO; command FIFO; FIFO: tag of an entry -->
Everything a processor sends to the pipe enters through the command FIFO. A store anywhere in the 8
KB FIFO window makes one entry: the 32-bit data word and a 10-bit tag taken from the store's
address, as [Figure 3-3](#fig-fifo-address) shows. The tag selects the command; the word is its
operand. A tag of zero marks a plain data word, which belongs to the command before it.

![Figure 3-3](figures/fifo-address.svg)

<a id="fig-fifo-address"></a>**Figure 3-3** Address of a Store into the Command FIFO

The low three address bits do not matter: the two words of a doubleword store go to the same tag. A
C program therefore declares the pipe as an array of 8-byte unions and stores any type it likes at
the index of the command:

```
pipe[LOAD_MATRIX].i = first;            /* the command and its first word */
pipe[0].i = second;                     /* the words that follow it       */
```

A command with *n* words of data is one store at the command's address, which carries the first
word, followed by *n* – 1 stores at offset 0. A command that needs no data still carries one word,
whose value is ignored.

### Command Regions

<!-- ix command: regions; u.lo commands; u.hi commands; p.lo commands; p.hi commands -->
The tag's upper two bits divide the commands into four regions of 256, listed in [Table
3-3](#tab-fifo-regions). Because the privileged regions lie on a page of their own, the kernel keeps
ordinary processes away from them simply by not mapping it.

<a id="tab-fifo-regions"></a>**Table 3-3** Command Regions of the FIFO

| Region | Tags | Offset in the FIFO Window | Used by |
|---|---|---|---|
| `u.lo` | 0x000–0x0FF | 0x0000–0x07FF | IRIS GL, OpenGL and X server drawing commands |
| `u.hi` | 0x100–0x1FF | 0x0800–0x0FFF | IRIS GL, OpenGL and X server: state, textures, pixels and queries |
| `p.lo` | 0x200–0x2FF | 0x1000–0x17FF | Diagnostics |
| `p.hi` | 0x300–0x3FF | 0x1800–0x1FFF | Kernel, PROM, **gfxinit** and diagnostics |

This manual writes a command as its region and the low 8 bits of its tag, for example `p.hi FF`.
[Appendix F, “FIFO Commands”](f-fifocommands.md) lists the commands of `u.lo`, `u.hi` and `p.hi`.
The region `p.lo` has none: the microcode answers the numbers of the kernel's commands there with a
report of a privilege violation, as [“Invalid Commands”](05-cp.md#invalid-commands) describes. Two
commands of `p.hi` never reach the Command Processor: the MPG itself takes `p.hi FF`, which starts
an input DMA, and the hardware ahead of the Command Processor takes `p.hi F7`, which loads the
Command Processor's microcode.

### Depth and Water Marks

<!-- ix FIFO: high-water mark; FIFO: low-water mark; FIFO: depth; water marks -->
The upper FIFO holds 255 entries. The MPG compares its fill count with two programmable marks and
can interrupt when the count rises above the high-water mark, when it falls below the low-water
mark, and when an entry arrives with no room left for it (overflow). [Table 3-4](#tab-fifo-marks)
gives the values that IRIX programs.

<a id="tab-fifo-marks"></a>**Table 3-4** FIFO Limits in IRIX

| Quantity | Entries | Use |
|---|---|---|
| FIFO length | 255 | Hardware |
| High-water mark | 190 | Interrupt: stop the process that is writing |
| Low-water mark | 4 | Interrupt: let it go on |
| Software low water | 140 | Checked by the high-water handler before it stops the process |
| Spin limit | 30 µs | How long the handler waits for the software low water |

The marks leave room for the words that are still in the processors' write buffers when the
high-water interrupt arrives. A process does not poll the FIFO: it stores at full speed, and the
kernel stops it when it runs ahead of the pipe. See [“FIFO Flow
Control”](16-driver.md#fifo-flow-control) for the handlers.

The count does not include the last few words on the way to the Command Processor. Five words leave
the memory of the FIFO as soon as they arrive, even if the Command Processor does not take them.
When it stands still, the count is therefore five less than the number of words that were stored.

`FIFO_COUNT`, `FIFO_READ_PTR` and `FIFO_WRITE_PTR` show the state of the FIFO to the host. IRIX uses
only the count. The handler of the high-water interrupt reads it, and so do the programs that load
microcode while the FIFO interrupts are off: before each word they wait until the FIFO holds no more
than 200 words.

## Three-Way Transfers

<!-- ix three-way transfer; L2 cache: three-way transfer; THREEWAY_TADDR -->
Storing vertices one word at a time costs a bus cycle for each word. On POWER Series systems the
secondary cache can send data to the graphics board a cache line at a time instead. The transfer
involves three parties, the processor, its secondary cache and the graphics board, and is called a
*three-way transfer*. It was patented by Silicon Graphics (U.S. Patent 5,261,074).

One transfer takes three stores and moves one or two lines of 16 bytes:

1. The process stores zero at the *trigger address*, physical address 0x18000000, which every
   graphics process has in its mapping. The CPU board arms its three-way logic. The next two
   partial-word stores, that is, stores of a halfword or a byte, are now special: they do not change
   memory.
2. The first special store, the *start*, goes to the first word of the data. Its value, the *command
   halfword*, tells the graphics board what is coming. The CPU board remembers bit 4 of the store's
   address, which says in which half of a 32-byte block the data begin.
3. The second special store, the *end*, goes to the last word of the data. It causes a transfer only
   if its address bit 4 differs from the one the board remembered, that is, only if the data run on
   into another 16-byte line.

For each special store that transfers, the 16-byte line that holds its address moves over the MP Bus
to the MPG. If a secondary cache holds the line dirty, the cache supplies it; otherwise memory does.
[Figure 3-4](#fig-threeway) follows a block of seven words. A longer block repeats the three stores
for every further pair of lines.

![Figure 3-4](figures/threeway.svg)

<a id="fig-threeway"></a>**Figure 3-4** A Three-Way Transfer of a Seven-Word Block

### The Command Halfword

[Figure 3-5](#fig-threeway-half) shows the halfword that both special stores carry. The MPG uses it
as follows:

* If the command field is not zero, the block's first word becomes the first word of that `u.lo`
  command, exactly as a store at the command's address would. All later words are plain data. IRIS
  GL uses this form: a three-word vertex is one block with command 0x0F.
* If the command field is zero, all words are plain data for a command that was sent before by an
  ordinary store. The X server uses this form, and so does IRIS GL for blocks of pixels.
* The word count tells the MPG how many of the words that arrive belong to the block. Words of the
  last line that lie beyond it are dropped, and so are words of the first line that precede the
  start.†
* The continuation bit is clear in the first start of a block and set in every later special store
  of the same block, the ends included. The MPG then ignores the command and the count, and goes on
  with the block.†
* The pipe bit selects one of two graphics boards, since both watch the same trigger. The MPG of the
  other pipe ignores the transfer.

![Figure 3-5](figures/threeway-half.svg)

<a id="fig-threeway-half"></a>**Figure 3-5** The Three-Way Command Halfword

<!-- ix THREEWAY_COUNT register; context switch: three-way count -->
The MPG keeps the number of words that a block still has to bring in the register `3WAY_COUNT`. If
the kernel switches the graphics context in the middle of a block, it saves this count with the
context and writes it back before the process continues.

### Pseudo Three-Way Transfers on Crimson

<!-- ix pseudo three-way transfer; Crimson: pseudo three-way transfer; RMP -->
The R4000 processor of the Crimson controls its secondary cache itself, so the cache cannot take
part in a three-way transfer. Instead, the RMP, the chip that joins the R4000 to the MP Bus, has a
page of registers that gather four words and send them to the MPG as one line. The MPG sees the same
halfword and the same 16 bytes as in a three-way transfer. The process issues two doubleword stores
into the page, which [Table 3-5](#tab-p3way) describes.

<a id="tab-p3way"></a>**Table 3-5** Stores into the Pseudo Three-Way Page

| Store | Page Offset | Data | Address Bits 10:3 |
|---|---|---|---|
| Set | command × 8 | Words A and B | The halfword's command field |
| Go | 0x1800 + low byte × 8 | Words C and D, or C alone | The halfword's low byte: continuation, pipe, and word count less 1 |

The go store sends the line. Because the five registers (A, B, C, D and the halfword) belong to a
process that may lose the processor between its set and its go, the kernel saves and restores them
at each context switch.

## Input DMA

<!-- ix input DMA; IDMA; DMA: input -->
For long transfers, such as pixels and textures, the MPG reads main memory itself. Input DMA
delivers its words to the FIFO's output as plain data words, so the Command Processor cannot tell
them from words that a process stored.

The kernel first sends the filler command `p.hi FC` with 32 words, behind which an interrupted
handler of the Command Processor can resume; see [“Suspending a
Handler”](05-cp.md#suspending-a-handler). It then starts the input DMA with two FIFO stores:

1. It stores the physical address of an *IDMA vector list* with command `p.hi FF`. Each entry of the
   list is a pair of words: the physical address of a block of data and its length in words. The
   list must be contiguous in physical memory. Bit 0 of the address is 0 when the kernel restores a
   context, and 1 for all other transfers.
2. It stores a configuration word, shown in [Figure 3-6](#fig-idma-config), as plain data. The word
   gives the number of entries in the list and the interrupt to send when the last word has been
   read.

![Figure 3-6](figures/idma-config.svg)

<a id="fig-idma-config"></a>**Figure 3-6** The IDMA Configuration Word

Because both stores go through the FIFO, an input DMA takes its place in the command stream: it
starts when the commands before it have left the FIFO, and the commands after it wait until it is
done. `IDMA_SEQID` counts the transfers.†

A block may be longer than a page,‡ but the pages of a program are not adjacent in memory. IRIX
therefore makes one entry for each page of 4 KB. On POWER Series systems it divides large images
into transfers of 21 pages. On a Crimson the processor stores all images itself, through the pseudo
three-way page; there only contexts, pages of Geometry Engine memory, gamma tables and cursors go by
input DMA.

### Stopping an Input DMA

<!-- ix IDMA_CNTL register; passthrough mode: MPG; context switch: input DMA -->
The MPG can interrupt an input DMA, so that the pipe can change to another context before a long
transfer is complete. The register `IDMA_CNTL` controls this:

* Bits 7:0 hold a command that the MPG inserts into the stream at the point of interruption. The
  Command Processor's handler for this command begins the context switch.
* Bit 10, *passthrough*, tells the MPG to pass what remains in the FIFO through the pipe marked as
  data to be saved, so that a Geometry Engine can write it to memory with the context.†
* Bit 11, *unstoppable*, protects a transfer that must not be interrupted. The kernel sets it for
  its own transfers.†

The commands `p.hi FE` and `p.hi FD`, which end the saving and the restoration of a context, clear
the passthrough bit and the unstoppable bit.†

IRIX does not need this facility on MP Bus systems. Its transfers are short, and the commands for a
context switch wait behind them in the FIFO. On Onyx systems, the kernel uses the corresponding
register of the FCG at every switch. [Chapter 15, “Graphics Contexts, Feedback, and
Queries”](15-contexts.md) describes the whole sequence.

## Output DMA

<!-- ix output DMA; ODMA; DMA: output; Geometry Engine: MPG-side registers -->
Output DMA works from the other end: a Geometry Engine programs it, and the MPG carries it out. The
Geometry Engines reach the MPG through the GEF's output bus, on which each MPG register that they
can write has a 7-bit address. These *MPG-side registers* are not visible to the host. [Table
3-6](#tab-odma-regs) lists those that control output DMA; [Table
A-6](a-registers.md#tab-mpgside-regs) lists them all.

<a id="tab-odma-regs"></a>**Table 3-6** Output DMA Registers on the Geometry Engine Side

| Address | Register | Contents |
|---|---|---|
| 0x60 | `ODMA_DATA` | The next word to write to memory |
| 0x61 | `ODMA_OFFSET` | Byte offset of the first word within the first page |
| 0x62 | `ODMA_TABLE` | Physical address of the page list |
| 0x63 | `ODMA_COUNT` | Words left (bits 22:0) and overrun interrupt enable (bit 23) |
| 0x64 | `ODMA_FLUSH` | Write out what is still in the MPG's buffer |
| 0x65 | `ODMA_LITTLE` | Little-endian order: the two words of each doubleword are exchanged |
| 0x66 | `ODMA_SWAP` | Exchange the two register sets |
| 0x67–0x6A | `ODMA_*_SAVE` | Send a register of the other set as data† |

<!-- ix scatter-gather; page list, output DMA -->
Output DMA scatters its data over pages that need not be adjacent. The page list is an array of
words in main memory, each the physical address of one 4 KB page. The MPG adds the running position,
which starts at the offset, to the page that the position's upper bits select, stores the word
there, and decrements the count.

The count protects memory. The kernel locks a user's buffer and sends its length together with its
page list; once the count has reached zero, the MPG drops every further word. If bit 23 of the count
register is set, the first word that is dropped raises the ODMA overrun interrupt and clears the
bit.† IRIX leaves the interrupt off and looks at the bit instead: if it is clear in the count that a
Geometry Engine reports for a feedback buffer, the buffer was too small.

### The Two Register Sets

<!-- ix ODMA: register sets; ODMA_SWAP register -->
The registers exist twice. A Geometry Engine writes the set that is current; a store to `ODMA_SWAP`
exchanges the sets. The second set lets a transfer that stays open for a long time, such as the
feedback buffer of a process in feedback or selection mode, coexist with the short messages that the
Geometry Engines send to the kernel: the microcode swaps, sends its message with the other set, and
swaps back.

The *save* registers read the set that is put aside. A store to one of them, with any value, sends
the current contents of the corresponding register of the other set to memory as the next data
word.† In this way a Geometry Engine can report how many words of a feedback buffer are left, or
save an open transfer with a graphics context.

### The Ping

<!-- ix ping; ODMA_COUNT register; pipe: checking whether it is alive -->
`ODMA_COUNT` is the only output DMA register that the host can read. This gives the kernel and the
PROM a way to ask whether the pipe is alive. The host first makes sure that `FIFO_COUNT` is 0. It
then reads the register, sends the complement of its value with command `p.hi 08`, waits 50
milliseconds, and reads the register again. The pipe is alive if the new value has appeared. The
word has then traveled through the FIFO, the Command Processor, a Geometry Engine and the GEF's
output bus, and the microcode in both processors has run.

## The Packer

<!-- ix packer; pixel format: host; readback: host formats; ODMA: packer -->
Pixels arrive from the frame buffer with four components of 12 bits. Programs want them in many
other formats: four bytes in a word, single bits, 16-bit numbers, with the red component first or
last. The *packer* makes host words of any such format out of the pixels that a Geometry Engine
stores in it. Its output goes to memory as if the Geometry Engine had written the words to
`ODMA_DATA`. [Figure 3-7](#fig-mpg-packer) shows the steps, and [Table 3-7](#tab-mpg-packer) lists
the registers.

![Figure 3-7](figures/mpg-packer.svg)

<a id="fig-mpg-packer"></a>**Figure 3-7** Packing a Pixel

<!-- table w=54,108,* wide -->
<a id="tab-mpg-packer"></a>**Table 3-7** Packer Registers on the Geometry Engine Side

| Address | Register | Contents |
|---|---|---|
| 0x20 | `PACKER_DATA` | The next pixel: four 12-bit components in 48 bits, or 32 raw bits |
| 0x21 | `PACKER_START` | A store begins a row: the next component goes to the position in `PACKER_STARTOFF` |
| 0x22 | `PACKER_FLUSH` | A store sends the last word of a row even if it is not full |
| 0x23 | `PACKER_NOP` | No operation |
| 0x24–0x27 | `PACKER_COMP0`–`COMP3` | The components to take from each pixel, in order: 1 red, 2 green, 3 blue, 4 alpha, 5 the raw 32 bits. A zero ends the list |
| 0x28 | `PACKER_TRUNCPAD` | What to do with a component: 0 nothing, 1 keep the upper 4 bits, 2 keep the upper 8 bits, 3 widen it to 16 bits |
| 0x29 | `PACKER_MASK` | A mask for each component |
| 0x2A | `PACKER_COMPSIZE` | Size of a component in the host's memory: 0–6 for 1, 4, 8, 12, 16, 24 and 32 bits |
| 0x2B | `PACKER_STARTOFF` | Bits to leave free at the beginning of a row |
| 0x2C | `PACKER_DIRECTION` | 0 fills each word from bit 31 down, 1 from bit 0 up |
| 0x30 | `PACKER_ENDIAN` | Byte order: 0 reverses the units in a word, 1 reverses the bytes in each unit, 2 does both, 3 changes nothing |
| 0x31 | `PACKER_DATASTREAM` | Unit for the byte order: 0 bytes, 1 16-bit halfwords, 2 words |

Components follow one another without gaps. One that does not fit in the current word is split, and
its other bits begin the next word. To widen a component of 12 bits to 16, the packer repeats its
upper four bits at the lower end, so that the largest value becomes the largest value again.

For **lrectread()**, the microcode selects the components 4, 3, 2, 1, the upper 8 bits and a size of
8 bits. Each pixel then fills one word, with alpha in the upper byte and red in the lower.

The packer has two word buffers, one of which can fill while the other goes to memory. Bits of a
word that receive no component, at the end of a row for example, keep what the buffer contained
before. The registers `PACKER_CTRL`, `PACKER_REG0` and `PACKER_REG1` (0x2D–0x2F) and their save
registers (0x3D–0x3F) give access to the state of a transfer that was interrupted.†

## Messages to the Kernel

<!-- ix GEF interrupt; kcomm area; message: Geometry Engine to kernel; GEF_INTR_CLEAR register -->
A Geometry Engine informs the kernel of an event by writing a message into the *kcomm* area, a page
of kernel memory whose page list and offset the kernel supplies when it initializes the pipe, and
then raising the GEF interrupt. The first word of the message is its code; [Table
3-8](#tab-gef-codes) lists the codes. The arguments follow, one word each. Text is sent one
character per word.

<a id="tab-gef-codes"></a>**Table 3-8** Message Codes of the GEF Interrupt

| Code | Name | Meaning |
|---|---|---|
| 0 | `ALIVE` | The Geometry Engine microcode has started |
| 1 | `PRINTF` | A text for the system log |
| 2 | `DEACT` | A context has been saved; the pipe is free |
| 3 | `HEAVY` | The heavyweight part of a context has been stored |
| 4 | `DMA` | A DMA has completed |
| 5 | `PICKFEED` | A feedback or selection buffer has been closed |
| 6 | `VCSTAGE` | The display list memory of the DG2 has been changed |
| 7 | `CURSOR_SELECT` | A cursor has been selected |
| 8 | `PAGE` | Pages of Geometry Engine memory have been stored |
| 9 | `STATS` | Statistics have been written |
| 10 | `IDMA` | An input DMA has reached the Geometry Engine |

The protocol is a handshake on a single message buffer:

1. The Geometry Engine writes zero to its interrupt register, `GEF_INTR` (MPG-side address 0x50).
2. It sets up the page list, offset and count of the message and writes the code and the arguments
   to `ODMA_DATA`.
3. It writes to `ODMA_FLUSH`, sets the count to zero, and writes the interrupt configuration to
   `GEF_INTR` with the enable bit set. The MPG sends the interrupt after the data have reached
   memory.†
4. The kernel's handler reads the message, then writes 0 to `GEF_INTR_CLEAR`. Until it does so, no
   Geometry Engine may write a new message.†

`GEF_INTR_CLEAR` is the only acknowledgment the MPG needs. Handlers for the other sources
acknowledge nothing. They write to the MPG only for their own work: that of the FIFO switches the
low-water interrupt on and off, and that of the retrace sends the cursor over the VC bus.

## Interrupts

<!-- ix interrupt: MPG; Sync Bus; interrupt: vector; interrupt: configuration register -->
The MPG sends its interrupts as messages on the Sync Bus. Each source has a configuration register
with the layout in [Figure 3-8](#fig-intr-config). The vector is the byte that the receiving
processor's Sync Bus controller presents to software; the destination is the number of the
processor. Reset clears the enable bits and leaves the other fields alone.

![Figure 3-8](figures/intr-config.svg)

<a id="fig-intr-config"></a>**Figure 3-8** Layout of an Interrupt Configuration Register

The upper half of the vector is the number of the interrupt source on the Sync Bus and the lower
half tells the causes apart. [Table 3-9](#tab-mpg-vectors) lists the vectors that IRIX assigns.

<a id="tab-mpg-vectors"></a>**Table 3-9** Interrupt Vectors of the MPG

| Source | Pipe 0 | Pipe 1 | Configuration Register |
|---|---|---|---|
| FIFO above high water | 0x90 | 0x40 | `FIFO_HIGH_INTR` (0x308) |
| FIFO below low water | 0x91 | 0x41 | `FIFO_LOW_INTR` (0x30C) |
| FIFO overflow | 0x92 | 0x42 | `FIFO_OVERFLOW_INTR` (0x310) |
| Input DMA complete | 0xA0 | 0x50 | IDMA configuration word |
| Output DMA overrun | 0xB0 | 0x60 | `ODMA_INTR` (0x320) |
| Vertical retrace | 0xC1 | 0x71 | `VIDEO0_INTR` (0x300) |
| Alternate video | 0xC0 | 0x70 | `VIDEO1_INTR` (0x304); do not use |
| Geometry Engine message | 0xD0 | 0x80 | `GEF_INTR` (MPG-side 0x50) |

> **Note:** The source numbers of pipe 1, 4 through 8, are also the numbers with which processors 4
> through 7 identify themselves on the Sync Bus. A system with two RealityEngine pipes can therefore
> have at most four processors.

> **Caution:** Do not use `VIDEO1_INTR`. The header file forbids it because of an oversight in the
> design of the MPG. IRIX's driver enables the interrupt all the same. Its handler wakes the waiting
> processes at either interrupt, but it loads the cursor only at that of `VIDEO0_INTR`.

## Vertical Retrace

<!-- ix vertical retrace; retrace sequence number; VER_RET_SEQ_BUF register; swap buffers:
     completion -->
The DG2 board signals the start of vertical blanking, and the MPG turns the signal into the video
interrupt. The interrupt carries no information of its own. To learn which of the operations that it
had queued for the retrace are complete, the kernel reads `VER_RET_SEQ_BUF`, the *retrace sequence
number*.

The number works like this. The kernel counts up a sequence number for each operation that must wait
for the retrace, such as a buffer swap, and sends it down the pipe behind the operation. The
operation itself is placed in the DG2's vertical retrace list. When the number reaches the end of
the pipe, a Geometry Engine writes it to the MPG (MPG-side address 0x10). At each retrace, the
kernel compares the register with the numbers its processes are waiting for and wakes those it has
passed. The register holds all 32 bits of the number.†

## The VC Bus Window

<!-- ix VC bus: access from the host; DG2 board: access from the host -->
All registers and memories of the DG2 board lie on the VC bus, which has a 16-bit address of its
own. Both the host and the Geometry Engines can use it. The Geometry Engines do so while the system
runs, because their accesses take their place in the command stream; the host does so to initialize
the board, and for diagnostics.

To write on the VC bus:

1. Write the VC bus address to `VCWRITE_ADDR` (0x700).
2. Write the data to `VCWRITE_DATA` (0x704).

A word for the HLIST of the DG2 (VC bus address 0xB080) must find room in the list. Before it writes
such a word, software waits until `VC_FIFO_NOTFULL`, bit 1 of `VCREAD_STATUS` (0x01C), is set. A
write to `VCWRITE_FIFO` (0x708) instead of `VCWRITE_DATA` waits for the room itself.‡

To read:

1. Write the VC bus address to `VCREAD_ADDR` (0x720). This clears `VC_READ_VALID`, bit 0 of
   `VCREAD_STATUS`.†
2. Write any value to `VCREAD_TRIGGER` (0x724).
3. Wait until `VC_READ_VALID` is set.
4. Read the data from `VCREAD_DATA` (0x018).

[Chapter 11, “The Display Generator”](11-dg2.md) describes what lies behind the addresses.

## The Ubus

<!-- ix Ubus; EEPROM: GE8 board -->
The *Ubus* is a slow 8-bit path inside the MPG that serves the board's EEPROM, its jumpers and the
scan chains. Three address registers, `UBUS_ADDR0`, `UBUS_ADDR1` and `UBUS_ADDR2`, hold an 18-bit
EEPROM address, 8 bits in each of the first two and 2 bits in the third. The rest of the third
register controls the scan chains.

### The Board EEPROM

<!-- ix GE8prom.u file; textport: microcode; board ID; flashprom command -->
The GE8 board carries a 256 KB EEPROM. It holds the image *GE8prom.u*: the microcode that draws the
textport before the operating system has loaded its own, MIPS code with which the CPU board's PROM
initializes the graphics, and a backup video format. The CPU PROM therefore needs to know nothing
about the graphics board beyond the way to read the EEPROM.

The PROM learns the way from the word at offset 0 of the slot, `BOARD_ID`, which reads 0x000740EE.
The low byte, 0xEE, announces an EEPROM behind three address registers; the other bits, 0x740, are
the offset of the first of these registers. To fetch a byte, software writes its address to offsets
0x740, 0x744 and 0x748 and reads the data at 0x74C.

The image begins with a header of four words: the magic number 0x11EE in the low half of the first,
the length of the image in the second, in the third the sum of all bytes from offset 16 to that
length, and in the fourth a revision number. The PROM copies the image to memory, checks the sum,
and calls the entry point.

The EEPROM is a flash part. The **flashprom** command programs it: it clears all bytes to zero,
erases the chip, verifies that every byte reads 0xFF, and programs the new image byte by byte,
reading each byte back.

### Configuration Status

<!-- ix Geometry Engine: number installed; UBUS_STATUS register -->
`UBUS_STATUS` (0x758) shows the board's jumpers and the state of the scan controller. [Table
3-10](#tab-ubus-status) lists its fields. The jumpers tell software how many Geometry Engines are on
the board, a number that both microcodes need when they start.

<a id="tab-ubus-status"></a>**Table 3-10** Fields of UBUS_STATUS

| Bits | Field | Meaning |
|---|---|---|
| 2:0 | `BD_ID` | Geometry Engines installed: 7 = eight, 6 = four, 5 = two, 1 = one |
| 3 | `GPI_CABLE_ID` | A general-purpose interface cable is connected |
| 4 | `JTAG_GE_TMS` | State of the GE chain's TMS line |
| 5 | `JTAG_TB_TMS` | State of the Triangle Bus chain's TMS line |
| 6 | `JTAG_TDO` | Data output of the scan controller |
| 7 | `JTAG_READY` | The scan controller has finished its last operation |

### Scan Chains

<!-- ix JTAG; scan chain; RM board: type; IDCODE, DG2 -->
The GE8 has a controller for the JTAG scan chains that run through the boards of the pipe. It
consists of three programmable logic chips on the utility bus. Six chains exist: one through the
DG2, one through the GE8 and one through each of four RM boards. Bits 5:2 of `UBUS_ADDR2` select a
chain; [Table A-3](a-registers.md#tab-mpg-jtag) gives the codes. A write to `UBUS_JTAG_TMS` moves
the selected chain's test controllers to a state in which data or instructions shift, and a write to
`UBUS_JTAG_DATA` shifts 8 bits in while 8 bits come out for the next read. The bit `JTAG_READY` of
the status register tells when the shift is complete. Setting bit 7 of `UBUS_ADDR2` shifts a single
bit instead, because the length of most chains is not a multiple of 8.

Apart from their use in manufacturing and diagnosis, the chains answer two questions when graphics
are initialized:

* *Is there a DG2?* The first 32 bits that the DG2 chain returns must be the identification code
  0x01808057. If they are not, **gfxinit** leaves the display alone.
* *What are the RM boards?* Two bits of each RM chain, at positions 0x11E5 and 0x11E6, are set on an
  RM5 and clear on an RM4. The size of texture memory follows from them.

## Reset

<!-- ix reset: MPG -->
Writing 1 to `RESET` (offset 0x008) resets the board; writing 0 lets it run again. The PROM and the
kernel first write 4 to offset 0x740. The header file calls this register `GEF_CNTL` when it is used
in this way. Reset has these effects:

* The MPG's registers take their reset values. In the interrupt configuration registers only the
  enable bits change.
* The FIFO is empty: its pointers and its count are 0.
* DMA transfers in progress end.†
* The Geometry Engines stop and wait for a packet, ready for the bootstrap that [Chapter 13,
  “Microcode Images and Initialization”](13-microcode.md) describes. Their memory keeps its
  contents.†
* The Command Processor starts over. Its microcode memory keeps its contents, so that software may
  load microcode, reset the board, and then run what it has loaded.†

After a reset, and until microcode has been loaded, the pipe takes commands from the FIFO and does
nothing with them.† The PROM relies on this: it pings the pipe, and loads the textport microcode
only if no answer comes.
