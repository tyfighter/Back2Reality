# Appendix A. Registers

<!-- ix registers: list of all -->
This appendix lists the registers of the two host interfaces and of the display generator. It
contains these sections:

* [“MPG Registers”](#mpg-registers) for POWER Series, SkyWriter, and Crimson systems
* [“FCG Registers”](#fcg-registers) for Onyx systems
* [“F Chip Registers”](#f-chip-registers) for Onyx systems
* [“Host Interface Registers of the Geometry
  Engines”](#host-interface-registers-of-the-geometry-engines)
* [“Display Generator Registers”](#display-generator-registers)

Other registers are described with the parts that they belong to: those of the GEF in [Table
7-2](07-gef.md#tab-gef-regs), and those of the Triangle Bus in [Appendix D, “Triangle Bus
Registers”](d-tbusregisters.md).

The names are those of the header files *venice_mpg.h*, *venice_fcg.h*, *venice.h*, and
*EVEREST/fchip.h* in */usr/include/sys*, and of the header files for the microcode. Prefixes such as
`MPG_` and `V_DG_`, and the suffix `_ADDR`, are left out. The column *Bits* gives the number of bits
that are used. A letter R or W means that a register can only be read or only be written.

## MPG Registers

<!-- ix MPG: list of registers -->
[Table A-1](#tab-mpg-regs) lists the registers that the processors can reach. The offset is relative
to the base address of the pipe. All registers are 32 bits wide and must be accessed as words. The
column *Reset* contains the value after a reset; *off* means that the enable bit is cleared, and a
dash that the reset does not change the register. [Chapter 3, “The MPG Host Interface”](03-mpg.md)
explains the functions.

<!-- table w=62,111,33,36,* wide tight -->
<a id="tab-mpg-regs"></a>**Table A-1** Registers of the MPG

| Offset | Name | Bits | Reset | Function |
|---|---|---|---|---|
| **Identification and byte order** | | | | |
| 0x000 | `BOARD_ID` | 32 R | | Board identification, 0x000740EE |
| 0x004 | `ID` | 32 R | | Revision of the MPG chip |
| 0x008 | `RESET` | 1 | – | A 1 resets the pipe |
| 0x00C | `SLAVE_LE` | 1 | 0 | 1: words of the processors are little-endian |
| 0x010 | `KERNEL_LE` | 1 | 0 | 1: lists for DMA are little-endian |
| **DMA** | | | | |
| 0x100 | `IDMA_CNTL` | 12 | 0 (11:10) | Command to insert (7:0), passthrough (10), unstoppable (11) |
| 0x104 | `IDMA_SEQID` | 16 | 0 | Number of input DMA transfers since the reset† |
| 0x200 | `ODMA_COUNT` | 32 R | 0 | Words left in the output DMA (22:0), overrun interrupt enable (23). The ping uses all 32 bits |
| 0x600 | `3WAY_COUNT` | 6 | 0 | Words that a three-way transfer still has to bring† |
| **Interrupts, laid out as in [Table A-2](#tab-mpg-intr)** | | | | |
| 0x300 | `VIDEO0_INTR` | 13 | off | Vertical retrace |
| 0x304 | `VIDEO1_INTR` | 13 | off | Second video interrupt; not usable in this chip |
| 0x308 | `FIFO_HIGH_INTR` | 13 | off | FIFO above the high-water mark |
| 0x30C | `FIFO_LOW_INTR` | 13 | off | FIFO below the low-water mark |
| 0x310 | `FIFO_OVERFLOW_INTR` | 13 | off | Word stored into the full FIFO |
| 0x31C | `GEF_INTR_CLEAR` | 1 | 0 | Any store: the processor has taken the message of the Geometry Engine |
| 0x320 | `ODMA_INTR` | 13 | off | Output DMA past the count |
| **FIFO** | | | | |
| 0x500 | `FIFO_HIGH_MARK` | 8 | 0 | High-water mark |
| 0x504 | `FIFO_LOW_MARK` | 8 | 0 | Low-water mark |
| 0x508 | `FIFO_READ_PTR` | 8 | 0 | Address of the next word to leave |
| 0x50C | `FIFO_WRITE_PTR` | 8 | 0 | Address of the next word to arrive |
| 0x510 | `FIFO_COUNT` | 8 | 0 | Words in the FIFO |
| **Video control bus** | | | | |
| 0x700 | `VCWRITE_ADDR` | 16 W | | Address for a write |
| 0x704 | `VCWRITE_DATA` | 32 W | | Data for a write |
| 0x708 | `VCWRITE_FIFO` | 32 W | | Data for a write to the HLIST; waits for room‡ |
| 0x720 | `VCREAD_ADDR` | 16 W | | Address for a read |
| 0x724 | `VCREAD_TRIGGER` | 1 W | | Starts the read |
| 0x018 | `VCREAD_DATA` | 32 R | 0 | Data of the last read |
| 0x01C | `VCREAD_STATUS` | 2 R | 2 | Data are valid (0), room in the HLIST (1) |
| **Utility bus** | | | | |
| 0x740 | `UBUS_ADDR0` | 8 | 0 | EEPROM address, bits 7:0 |
| 0x744 | `UBUS_ADDR1` | 8 | 0 | EEPROM address, bits 15:8 |
| 0x748 | `UBUS_ADDR2` | 8 | 0 | EEPROM address, bits 17:16, and control of the scan chains; see [Table A-3](#tab-mpg-jtag) |
| 0x74C | `UBUS_EEPROM_DATA` | 8 | | Byte of the EEPROM |
| 0x750 | `UBUS_JTAG_DATA` | 8 | 0 | Bits to shift into the chain; bits that came out |
| 0x754 | `UBUS_JTAG_TMS` | 8 | 0 | Bits for the mode line of the chain |
| 0x758 | `UBUS_STATUS` | 8 R | | Board type and state of the scan controller; see [Table 3-10](03-mpg.md#tab-ubus-status) |
| **Retrace** | | | | |
| 0x800 | `VER_RET_SEQ_BUF` | 32 R† | 0 | Sequence number of the last swap that is complete |
| **FIFO window** | | | | |
| 0x2000 | `FIFO` | 32 W | | Through 0x3FFF: stores enter the FIFO; bits 12:3 of the offset become the command |

[Table A-2](#tab-mpg-intr) shows the layout of the interrupt registers.

<a id="tab-mpg-intr"></a>**Table A-2** Layout of an Interrupt Register of the MPG

| Bits | Contents |
|---|---|
| 7:0 | Vector, which identifies the source and the pipe |
| 11:8 | Number of the processor that receives the interrupt |
| 12 | Enable |

The register `UBUS_ADDR2` has two purposes. When the processor reads the EEPROM of the geometry
board, its two lowest bits extend the address. When the processor uses a scan chain, the other bits
select it.

<a id="tab-mpg-jtag"></a>**Table A-3** Fields of `UBUS_ADDR2`

| Bits | Value | Function |
|---|---|---|
| 1:0 | | EEPROM address, bits 17:16 |
| 5:2 | 0x00, 0x04, 0x08, 0x0C | Selects the chain of raster memory board 0, 1, 2, or 3 |
| | 0x10 | Selects the chain of the display generator |
| | 0x30 | Selects the chain of the geometry board |
| 6 | 0x40 | Test mode |
| 7 | 0x80 | Shifts one bit instead of eight |

## FCG Registers

<!-- ix FCG: list of registers -->
[Table A-4](#tab-fcg-regs) lists the registers of the FCG. The offset is relative to the small
window of the adapter. The registers are 64 bits apart. IRIX reads and writes them as words at the
address given. [Chapter 4, “The Onyx Host Interface: F Chip and FCG”](04-fcg.md) explains the
functions.

<!-- table w=75,120,33,* wide tight -->
<a id="tab-fcg-regs"></a>**Table A-4** Registers of the FCG

| Offset | Name | Bits | Function |
|---|---|---|---|
| **Identification and control** | | | |
| 0x8000 | `BOARD_ID` | 32 R | Board identification, 0xEE180000 |
| 0x8008 | `REVISION_ID` | 3 R | Revision of the FCG |
| 0x8010 | `VER_RET_SEQ_BUF` | 32 R† | Sequence number of the last swap that is complete |
| 0x8018 | `VC_FIFO_RDY` | 1 R | Room for a write to the video control bus |
| 0x8020 | `LOOP_BACK` | 16 W | Sends stores back, for tests‡ |
| 0x8028 | `CMD_OVERLAP` | 1 W | The next command on the cable may begin before the last one is complete† |
| 0x8030 | `FCG_TIMER_SLOT` | 8 W | Time that the FCG may keep the cable‡ |
| 0x8038 | `F_TIMER_SLOT` | 8 W | Time that the F chip may keep the cable‡ |
| 0x8040 | `PROG_FCI` | 8 W | Bits 33:32 of every DMA address (1:0) |
| **Command mapper** | | | |
| 0x8800–0x89F8 | `CMD_MAPPER` | 5 | 64 entries, one for each value of a command's low six bits: number of data words, less 1 (8:4) |
| **DMA** | | | |
| 0x8A00 | `IDMA_CNTL` | 12 | Command to insert (9:0), passthrough (10), unstoppable (11) |
| 0x9000 | `ODMA_COUNT` | 32 R | Words left in the output DMA (22:0), overrun interrupt enable (23). The ping uses all 32 bits |
| **Interrupts** | | | |
| 0x9800 | `PROG_INTR_DST` | 6 | Destination of all interrupts: slot (5:2) and processor (1:0) |
| 0x9880 | `ERROR_INTR` | 8 | Interrupt level (6:0) and enable (7) of the error interrupt |
| 0x9888 | `FIFO_HIGH_INTR` | 8 | Same, for the high-water mark |
| 0x9890 | `FIFO_LOW_INTR` | 8 | Same, for the low-water mark |
| 0x9898 | `FIFO_OVERFLOW_INTR` | 8 | Same, for the very high-water mark |
| 0x98A0 | `VIDEO0_INTR` | 8 | Same, for the vertical retrace |
| 0x98A8 | `VIDEO1_INTR` | 8 | Same, for the second video interrupt |
| 0x98B0 | `ODMA_INTR` | 8 | Same, for an output DMA past the count |
| 0x9900 | `GEF_INTR_CLEAR` | 1 W | Any store: the processor has taken the message of the Geometry Engine |
| 0x9980 | `ERROR` | 2 | Input DMA beyond its range (0), parity error (1). IRIX 6.5 clears the bits by writing them back |
| **FIFO** | | | |
| 0xA000 | `FIFO_LOW_MARK` | 12 | Low-water mark, in steps of 16 words |
| 0xA008 | `FIFO_HIGH_MARK` | 12 | High-water mark, in steps of 16 words |
| 0xA010 | `FIFO_VERY_HIGH_MARK` | 12 | Mark of the overflow interrupt, in steps of 16 words. IRIX sets it to its largest value |
| 0xA018 | `FIFO_COUNT` | 13 R | Words in the FIFO |
| 0xA020 | `FIFO_READ_PTR` | 12 R | Address of the next word to leave |
| 0xA028 | `FIFO_WRITE_PTR` | 12 R | Address of the next word to arrive |
| **Scan chains** | | | |
| 0xA800 | `JTAG_CNTL` | 6 | Chain (3:0): 0–3 raster memory boards, 4 display generator, 13 geometry board; shift one bit (4), test mode (5) |
| 0xA808 | `JTAG_DATA` | 8 | Bits to shift into the chain; bits that came out |
| 0xA810 | `JTAG_TMS` | 8 | Bits for the mode line of the chain |
| 0xA818 | `MISC` | 8 R | Scan controller ready (0), its output (1), mode lines (2, 3), number of Geometry Engines (6:4), cable of a video option board (7)† |

The video control bus has no registers here. The processors reach it through a part of the window in
which each address stands for an address of the bus; see [Table 4-1](04-fcg.md#tab-fcg-windows).

## F Chip Registers

<!-- ix F chip: list of registers -->
The F chip is described in [Chapter 4, “The Onyx Host Interface: F Chip and FCG”](04-fcg.md) only as
far as graphics uses it. [Table A-5](#tab-fchip-regs) lists all its registers, which are at the
beginning of the same window.

<!-- table w=75,102,* tight -->
<a id="tab-fchip-regs"></a>**Table A-5** Registers of the F Chip

| Offset | Name | Function |
|---|---|---|
| 0x000 | `VERSION_NUMBER` | Revision of the chip |
| 0x008 | `MASTER_ID` | Kind of device at the other end of the cable |
| 0x010 | `INTR_MAP` | Interrupt of the F chip itself, for errors: level (15:8) and destination (6:0). IRIX uses level 0x7A |
| 0x018 | `FIFO_DEPTH` | Depth of the FIFO to the cable‡ |
| 0x020 | `FCI_ERROR_CMND` | Command of a failed transfer on the cable |
| 0x028 | `TLB_BASE` | Base of the page tables in the map RAM (2:0)‡. IRIX sets it to 0 |
| 0x030 | `MODE` | Mode; see [Table 4-7](04-fcg.md#tab-fchip-mode) |
| 0x038 | `DMA_TIMEOUT` | Longest time for a DMA |
| 0x040 | `INTR_MASK` | 1: the F chip's interrupt is blocked. 1 after a reset |
| 0x048, 0x050 | `INTR_SET_MASK`, `INTR_RESET_MASK` | Blocks the interrupt, or lets it through (write 1) |
| 0x058 | `SW_FCI_RESET` | Resets the device |
| 0x060 | `IBUS_ERROR_CMND` | Command of a failed transfer on the IO4 side |
| 0x068 | `TLB_FLUSH` | Discards the page translations whose address agrees with bits 63:32, except in the bits that are 1 in the mask (31:0) |
| 0x070 | `ERROR` | Error bits |
| 0x078 | `ERROR_CLEAR` | Same as `ERROR`; reading it clears the bits |
| 0x200–0x238 | `TLB_IO0`–`7` | Translation buffer: I/O page (20:0) and valid bit (21) |
| 0x240–0x278 | `TLB_EBUS0`–`7` | Translation buffer: physical page |

## Host Interface Registers of the Geometry Engines

<!-- ix Geometry Engine: MPG-side registers, list; Geometry Engine: FCG-side registers, list -->
A Geometry Engine writes these registers through the output bus of its GEF, as [Chapter 7, “The
GEF”](07-gef.md) describes. The host cannot see them. [Table A-6](#tab-mpgside-regs) lists them for
both kinds of host interface. Registers whose addresses are the same appear once.

<!-- table w=57,57,138,* wide tight -->
<a id="tab-mpgside-regs"></a>**Table A-6** Host Interface Registers of the Geometry Engines

| MPG | FCG | Name | Function |
|---|---|---|---|
| **Messages** | | | |
| 0x10 | 0x10 | `VER_RET_SEQ` | Writes `VER_RET_SEQ_BUF` |
| 0x11 | 0x11 | `FEED_CP` | Sends a word to the Command Processor through the FIFO |
| 0x12 | 0x12 | `FEED_CP_END` | Same, the last word |
| 0x50 | 0x6F | `GEF_INTR` | Interrupts a processor. MPG: laid out as in [Table A-2](#tab-mpg-intr); FCG: interrupt level (6:0), destination (13:7), enable (14) |
| **Packer** | | | |
| 0x20 | 0x20 | `PACKER_DATA` | Two components or a pixel to be packed |
| 0x21 | 0x21 | `PACKER_START` | Begins a row |
| 0x22 | 0x22 | `PACKER_FLUSH` | Writes out an incomplete word |
| 0x23 | 0x26 | `PACKER_NOP` | No function |
| 0x24–0x27 | – | `PACKER_COMP0`–`3` | Which component comes first, second, third, and fourth |
| 0x28 | – | `PACKER_TRUNCPAD` | Conversion of a component |
| 0x29 | – | `PACKER_MASK` | Bits of a component that are kept |
| 0x2A | – | `PACKER_COMPSIZE` | Size of a component |
| – | 0x2A–0x2D | `PACKER_NIBSEL_A`–`D` | Nibbles for each of four cycles |
| – | 0x2E | `PACKER_CYCLE` | Number of cycles, less 1 |
| – | 0x2F | `PACKER_DATA_USED` | Cycles after which the input is used up |
| – | 0x30–0x33 | `PACKER_SIZE_A`–`D` | Number of bits for each cycle |
| 0x2B | 0x36 | `PACKER_STARTOFF` | Position of the first bit of a row |
| 0x2C | 0x34 | `PACKER_DIRECTION` | Shifts to the left or to the right |
| – | 0x35 | `PACKER_CTRL` | Sizes (3:0, 7:4, 11:8, 15:12), direction (16), data used (23:20), and cycles (25:24) in one word |
| 0x30 | 0x37 | `PACKER_ENDIAN` | Byte order; the two chips use different codes, see [Table 3-7](03-mpg.md#tab-mpg-packer) and [Table 4-4](04-fcg.md#tab-fcg-packer) |
| 0x31 | 0x38 | `PACKER_DATASTREAM` | Unit of the byte order |
| 0x2D | 0x27 | `PACKER_CTRL`; `PACKER_STATE` | Loads the control state of the packer† |
| 0x2E, 0x2F | 0x28, 0x29 | `PACKER_REG0`, `PACKER_REG1` | Loads the packer's word buffers† |
| 0x3D | 0x23 | `PACKER_CTRL_SAVE`; `PACKER_STATE_SAVE` | Writes the control state to memory† |
| 0x3E, 0x3F | 0x24, 0x25 | `PACKER_REG0_SAVE`, `PACKER_REG1_SAVE` | Writes the word buffers to memory† |
| **Video control bus** | | | |
| 0x41 | 0x40 | `VCBUS` | 64 bits: a word and its address |
| 0x42 | 0x41 | `VCBUS_FIFO` | Same, for the HLIST; waits for room |
| 0x4A | 0x42 | `VCBUS_PUSH` | Same, for push data. No microcode uses it‡ |
| **Output DMA** | | | |
| 0x60 | 0x60 | `ODMA_DATA` | The next word for memory |
| 0x61 | 0x61 | `ODMA_OFFSET` | MPG: offset in the first page; FCG: I/O address of the first word |
| 0x62 | – | `ODMA_TABLE` | Physical address of the page list |
| 0x63 | 0x63 | `ODMA_COUNT` | Words left (22:0), overrun interrupt enable (23) |
| 0x64 | 0x64 | `ODMA_FLUSH` | Writes out the buffer |
| 0x65 | 0x65 | `ODMA_LITTLE` | If 1, the two words of each doubleword are exchanged in memory |
| 0x66 | 0x66 | `ODMA_SWAP` | Exchanges the two sets of registers |
| 0x67, 0x68 | 0x67, 0x68 | `ODMA_OFFSET_SAVE`, `ODMA_COUNT_SAVE` | Writes the offset or the count of the other set to memory† |
| 0x69, 0x6A | – | `ODMA_TABLE_SAVE`, `ODMA_LITTLE_SAVE` | Same, for the address of the page list and the order of the words† |

The addresses from 0x70 on select functions of the GEF itself and of its bus: `GEF_TBUS_START`
(0x70), `GEF_OUTCTL` (0x72), and `GEF_ENDPKT` (0x74).

## Display Generator Registers

<!-- ix DG2 board: list of registers; V_DG_ names -->
The tables in this section use addresses of the video control bus. [Table
11-4](11-dg2.md#tab-dg2-map) shows the whole address map. Most registers use the lowest bits of a
word. The registers of the VC bus controller that have 4 bits or less use the highest: a value of 4
bits is written in bits 31:28.

### The VC Bus Controller

[Table A-7](#tab-dg2-vc) lists the registers of the gate array that controls the bus and steps
through the lists.

<!-- table w=45,108,30,* tight -->
<a id="tab-dg2-vc"></a>**Table A-7** Registers of the VC Bus Controller

| Address | Name | Bits | Function |
|---|---|---|---|
| 0xB000 | `INTERRUPT_MASK` | 3 W | Enables interrupts; bit 29 stands for the start of the vertical blanking interval |
| 0xB020 | `FIFO_FULL` | 1 W | Written with 1 by the Geometry Engines behind each group of words for the HLIST‡ |
| 0xB040 | `HLIST_LENGTH_LOW` | 4 W | Number of HLIST words that are carried out in each line |
| 0xB060 | `HLIST_LENGTH_HIGH` | 4 W | Same, upper bits |
| 0xB080 | `HLIST` | 32 | Next word of the HLIST |
| 0xB0A0 | `VLIST` | 32 | Next word of the VLIST |
| 0xB0C0 | `SERIAL_CLOCK` | 32 | A write is one clock pulse for the gate arrays, the clock divider, or the digital potentiometers |
| 0xB0E0 | `INITREG` | 3 W | Bit 28 resets the XMAPs, bit 29 starts the VLIST, bit 30 the HLIST |

### The XMAPs

Each of the ten XMAP chips has 256 addresses. Chip *i* begins at 0xA000 + 0x100 × *i*, and a write
to 0xAA00 and the following addresses reaches all ten chips. [Table A-8](#tab-dg2-xmap) lists the
registers of a chip.

<!-- table w=54,84,33,* tight -->
<a id="tab-dg2-xmap"></a>**Table A-8** Registers of an XMAP

| Offset | Name | Bits | Function |
|---|---|---|---|
| 0x00–0x1F | `XMAP_DID` | 19 | Color map of a display ID: address of its first entry (18:4), number of index bits (3:0) |
| 0x20–0x27 | `XMAP_ODID` | 19 | Same, for an overlay display ID |
| 0x28 | `XMAP_PDID` | 19 | Same, for the popup planes |
| 0x29 | `XMAP_UDID` | 19 | Same, for the underlay planes |
| 0x30 | `XMAP_BDID` | 4 R | Input pins; see [Table A-10](#tab-dg2-status) |
| 0x31 | `XMAP_SGMUX` | 4 | Input of the signature register, one of 16 |
| 0x32 | `XMAP_ISG` | 30 R | Signature of the pixels |
| 0x33 | `XMAP_CHIPID` | R | Revision of the chip |
| 0x34 | `XMAP_SGEN` | 1 | Turns the signature register on |
| 0x35 | `XMAP_810` | 1 | 1: pixels with 8 bits a component; 0: with 10 |
| 0x36 | `XMAP_ALPHA` | 1 | 1: pixels contain alpha |
| 0x37 | `XMAP_DFALPHA` | 10 | Alpha of pixels that contain none |
| 0x38 | `XMAP_CMAPADDR` | 15 | Address in the color map memory |
| 0x39 | `XMAP_LSB0` | 1 | Clears the lowest bits† |
| 0x3A | `XMAP_CMAPDATA` | 30 | Entry of the color map: red (29:20), green (19:10), blue (9:0) |
| 0x3B–0x3E | `XMAP_Q30`, `Q4`, `Q5`, `Q6` | 4, 1, 1, 1 | Output pins; see [Table A-9](#tab-dg2-control) |

### Board Control and Status

<!-- ix XMAP chip: output pins; XMAP chip: input pins; DG2 board: board control; digital
     potentiometer: selecting; swap ready signal -->
The output pins of the XMAPs control the board. [Table A-9](#tab-dg2-control) lists the signals by
chip and register. The address of a signal is that of its register: `SWAP_BUFFER`, for example, is
register `XMAP_Q4` of chip 5, at 0xA53C.

<!-- table w=30,*,*,*,* wide tight -->
<a id="tab-dg2-control"></a>**Table A-9** Control Signals on the Output Pins of the XMAPs

| Chip | `XMAP_Q30` (4 Bits) | `XMAP_Q4` | `XMAP_Q5` | `XMAP_Q6` |
|---|---|---|---|---|
| 0 | `CAL_SEL` | `BLUE_DPOT_SEL` | `GREEN_DPOT_SEL` | `RED_DPOT_SEL` |
| 1 | `XILINX_RDBCK_TRIG` | `VFC_RDBCK_TRIG` | `SYNC_DPOT_SEL` | `ALPHA_DPOT_SEL` |
| 2 | `GENLOCK_LEVEL` | `VFC_PROG_L` | `VOF_PROG_L` | `VIF_PROG_L` |
| 3 | `ENCODER_CNTRL`, `ENCODER_RESET_L` | `VDRC_RDBCK_TRIG` | `VDRC_PROG_L` | `DI_CNTRL_PROG_L` |
| 4 | `SER_BUS` | `CLK_RESET_L` | `VDRC_RESET_L` | `VFC_RESET_L` |
| 5 | `DVI` | `SWAP_BUFFER` | `H_DIV_EN` | `DPOT_UD` |
| 6 | `KEY_SEL` | `SERIAL_CLK_EN_L` | `ADC_SEL1` | `AGC_OFF` |
| 7 | | `GENLOCK` | `ADC_DISABLE` | `TTL_SYNC_SEL` |
| 8 | | `SWAP_READY` | `DI_CNTL_RESET_L` | `STEREO_L` |
| 9 | | | | `ENC_ADCCLK_SEL` |

The signals have these functions:

* `CAL_SEL` connects one of the outputs to the analog-to-digital converter that calibrates the
  board: 0 red, 2 green, 4 blue, 6 alpha, 8 synchronization, 10 and 12 the luminance and composite
  outputs of the encoder, 14 a reference voltage.
* The five signals with `DPOT_SEL` select a digital potentiometer, and `DPOT_UD` tells whether it
  moves up or down.
* The signals with `PROG_L` start the configuration of a gate array, those with `RDBCK_TRIG` its
  readback, and those with `RESET_L` reset a gate array or the pixel clock. `XILINX_RDBCK_TRIG` has
  one bit for each of four gate arrays: DI controller (0), VC bus controller (1), VOF (2), and VIF
  (3). A bit that is 0 starts the readback.
* `SER_BUS` carries the serial data for the gate arrays and for the divider of the reference clock,
  in bit 3. Each write to `SERIAL_CLOCK` is a clock pulse, which `SERIAL_CLK_EN_L` lets through.
* `GENLOCK` locks the pixel clock to an external signal. `GENLOCK_LEVEL` shifts the level of its
  synchronization into the range of the circuit, and `AGC_OFF` turns off its gain control.†
* A pulse on `H_DIV_EN` loads the serial word into the divider of the internal reference.
* `TTL_SYNC_SEL` gives the synchronization output TTL levels.
* `SWAP_BUFFER` selects the pipe whose picture the video multiplexer of a hyperpipe shows.
  `SWAP_READY` drives the line that connects several pipes for simultaneous swaps.
* `STEREO_L` drives the signal for the shutters of stereo glasses.
* `DVI` and `KEY_SEL` control the digital video interface and the key signal of the video output.†
  `ADC_SEL1` selects what the analog-to-digital converter measures: 1 the signal that `CAL_SEL`
  names, 0 the external signal.† `ADC_DISABLE` and `ENC_ADCCLK_SEL` control the converters of the
  video input.†

Each XMAP also has four input pins, which appear in the register `XMAP_BDID`. [Table
A-10](#tab-dg2-status) lists them.

<!-- table w=30,48,105,* tight -->
<a id="tab-dg2-status"></a>**Table A-10** Status Signals on the Input Pins of the XMAPs

| Chip | Address | Name | Contents |
|---|---|---|---|
| 0 | 0xA030 | `DVI_CABLE_ID` | Device at the digital video connector |
| 1 | 0xA130 | `RM_PRESENT_L` | 0 for each raster memory board that is present |
| 2 | 0xA230 | `RMT_PRESENT_L` | Same, for the terminators |
| 3 | 0xA330 | `XILINX_RDBCK_1` | Readback data: DI controller (0), VIF (1), VOF (2), VFC (3) |
| 4 | 0xA430 | `XILINX_RDBCK_2` | VC bus controller configured (0),‡ readback data of VDRC (1) and VC bus controller (2), VDRC configured (3) |
| 5 | 0xA530 | `VIDEO_REG0` | State of the video input† |
| 6 | 0xA630 | `XILINX_DONE_PROG` | Configured: VFC (0), VIF (1), VOF (2), DI controller (3) |
| 7 | 0xA730 | `MONITOR_TYPE` | Sense pins of the monitor cable |
| 8 | 0xA830 | `BOARD_ID` | Revision of the board: 1 for P2, 3 for P4 and later |

### Video Timing and Synchronization

[Table A-11](#tab-dg2-timing) lists the registers of the gate arrays VDRC, VOF, VIF, and VFC.
[Chapter 12, “Video Formats”](12-video.md) describes the VOF and the format files that contain the
values.

<!-- table w=86,123,42,* wide tight -->
<a id="tab-dg2-timing"></a>**Table A-11** Registers of the Video Gate Arrays

| Address | Name | Bits | Function |
|---|---|---|---|
| **VOF** | | | |
| 0xB100 | `VOF_CNTRL` | 8 W | Control; see [Table 12-5](12-video.md#tab-video-control) |
| 0xB101 | `VERT_SEQ_COUNTER` | 5 W | Vertical state |
| 0xB102 | `LINE_TYPE_LUT` | 5 W | Line type of the vertical state |
| 0xB103, 0xB104 | `LINE_LENGTH_LOW`, `HIGH` | 8, 1 W | Length of a line |
| 0xB105 | `LINE_DURATION` | 8 W | Number of lines in the state |
| 0xB106 | `EDGE_MEMORY_ADDR` | 7 W | Signal whose edges are loaded |
| 0xB107 | `EDGE_MEMORY_DATA` | 1 W | Level of the signal at one position |
| **VIF** | | | |
| 0xB200 | `VIF_SYNC_WIDTH` | 8 W | Width of the synchronization pulse |
| 0xB201 | `VIF_HPHASE_LOOPGAIN` | 8 W | Horizontal phase and gain of the loop (3:0),† NTSC or PAL (4), A/B multiplexer (5), field sequence (6), lock of stereo fields (7) |
| 0xB202 | `VIF_MCOUNTER` | 8 W | Divider of the loop |
| 0xB203 | `VIF_HORZ_LENGTH` | 8 W | Length of a line |
| 0xB204 | `VIF_GENSRC_CNTRL` | 8 W | External signal: clamp off (0), bias of the oscillator (4:2) and its enable (5), 4-volt source (6), noninterlaced (7) |
| 0xB205 | `VIF_BPORCH_CLAMP` | 8 W | Position of the clamp pulse |
| 0xB206 | `VIF_FINE_PHASE_ADJ` | 8 W | Fine phase; normally 0x20 |
| 0xB207 | `VIF_MAGIC_HIGH` | 8 W | Another width of the synchronization pulse |
| 0xB208, 0xB20C, 0xB20D | `VIF_…_INTERNAL` | | No registers of the board: numbers under which the driver keeps the values of `VIF_SYNC_WIDTH`, `VIF_GENSRC_CNTRL`, and `VIF_BPORCH_CLAMP` for the internal source |
| **VDRC** | | | |
| 0xB300 | `VDRC_CNTRL` | 2 W | Access to the SRAM, whose address starts at 0 again (0); the next byte for a display register is the second one (1) |
| 0xB301 | `VDRC_MODE` | 5 W | Bits of a pixel (1:0): 0 = 26, 1 = 32, 2 = 34, which cannot be used, 3 = 42; raster memory boards (3:2): 0 = one, 1 = two, 3 = four; Multi-Channel Option (4) |
| 0xB302 | `VDRC_DATA` | 8 W | Byte for the SRAM |
| 0xB303 | `VDRC_IE_WRITE` | 8 W | Byte for the display registers of the Image Engines |
| **VFC** | | | |
| 0xB400–0xB402 | `VIDEO_XADD_LOW`, `HIGH`, `SUB10` | 8, 8, 3 W | Column of the first pixel of the low-resolution output |
| 0xB403–0xB405 | `VIDEO_YADD_LOW`, `HIGH`, `SUB` | 8 W | Its line |
| 0xB406 | `VIDEO_CONTROL` | 4 W | Key on (0), key always on (1), reduction to half the size (2),† NTSC (3) |
| 0xB407 | `GRAB_CONTROL` | 5 W | Capture of an image: start (0), reset the read (1) and write (2) address, trigger (3), composite (4) |
| 0xB408, 0xB409 | `GRAB_FIELD1`, `GRAB_FIELD2` | 8 R | Captured data of a field |

### Cursor, DACs, and Encoder

The cursor chips, the DACs, and the encoder contain more registers than they have addresses. A
program writes the number of a register or memory location into an address register, and then reads
or writes a data register, after which the number increases by 1. Only the command and mask
registers of the DACs leave the number unchanged. [Table A-12](#tab-dg2-chips) lists the addresses,
and [Table A-13](#tab-dg2-inner) the registers behind them.

<!-- table w=86,150,* wide tight -->
<a id="tab-dg2-chips"></a>**Table A-12** Addresses of the Cursor Chips, DACs, and Encoder

| Address | Name | Function |
|---|---|---|
| 0xAC00, 0xAC01 | `CURSOR_ADDRPTR_LO`, `HI` | Number of a register or byte |
| 0xAC02 | `CURSOR_RAMDATA` | Byte of the glyph memory, 2 × 512 bytes |
| 0xAC03 | `CURSOR_REGDATA` | Register |
| 0xAE00, 0xAE01 | `ENC_CLUT_ADDR`, `ENC_CLUT_DATA` | Color table of the encoder, 3 × 256 bytes |
| 0xAE02, 0xAE03 | `ENC_CNTRL_ADDR`, `ENC_CNTRL_DATA` | Control registers of the encoder |
| 0xAF00 | `PROG_CLK` | Code of the nominal frequency of the pixel clock oscillator, 5 bits |
| 0xB800, 0xB801 | `RGBDAC_ADDRPTR_LO`, `HI` | Number of a register or table entry, 10 bits |
| 0xB802 | `RGBDAC_REGDATA`, `ALTDATA`, `OVLDATA` | Register, second gamma table, or overlay color, by number |
| 0xB803 | `RGBDAC_PRIMDATA` | First gamma table, 1,024 × 8 bits |
| 0xBB00–0xBB03 | `ALPHADAC_…` | Same, for the DAC of the alpha output |

<!-- table w=72,170,* wide tight -->
<a id="tab-dg2-inner"></a>**Table A-13** Registers inside the Cursor Chips and DACs

| Number | Name | Contents |
|---|---|---|
| **Cursor chips** | | |
| 0x00 | `CURSOR_CMD` | 0x08 off, 0x48 glyph, 0x28 crosshair |
| 0x01–0x04 | `CURSOR_XLOW`, `XHIGH`, `YLOW`, `YHIGH` | Position, 12 bits for each direction |
| 0x05–0x08 | `WINDOW_XLOW`, `XHIGH`, `YLOW`, `YHIGH` | Corner of the window to which the crosshair is clipped |
| 0x09–0x0C | `WINDOW_WIDLOW`, `WIDHIGH`, `HEIGHTLOW`, `HEIGHTHIGH` | Size of this window |
| **DACs** | | |
| 0x000–0x0FF | | Second gamma table |
| 0x100–0x11F | | Overlay colors, among them the colors of the cursor |
| 0x200 | `RGBDAC_ID` | Identification of the chip |
| 0x201–0x203 | `RGBDAC_CMD_0`–`2` | Modes |
| 0x204, 0x205 | `RGBDAC_PIX_READ_MASK_LO`, `HI` | Pixel bits that are used |
| 0x206, 0x207 | `RGBDAC_PIX_BLINK_MASK_LO`, `HI` | Pixel bits that blink |
| 0x208, 0x209 | `RGBDAC_OVLAY_READ_MASK`, `BLINK_MASK` | Same, for the overlay inputs |
| 0x20C | `RGBDAC_TESTREG` | Reads the pixel at the output |
