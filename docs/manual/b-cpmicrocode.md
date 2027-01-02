# Appendix B. Command Processor Microcode Reference

<!-- ix Command Processor: microcode reference; microcode: Command Processor -->
This appendix describes the registers and microinstructions of the Command Processor. It is meant
for readers who examine or modify the microcode. It contains these sections:

* [“Registers”](#registers)
* [“Instruction Format”](#instruction-format)
* [“Register Instructions”](#register-instructions)
* [“Branch Instructions”](#branch-instructions)
* [“Write-Immediate Instructions”](#write-immediate-instructions)
* [“Write-Data Instructions”](#write-data-instructions)
* [“Swap Modes”](#swap-modes)
* [“The Pixel Unit”](#the-pixel-unit)
* [“Programming Conventions”](#programming-conventions)

The mnemonics are those of a disassembler and are used only in this manual. They do not match the
source language of the microcode. Numbers in brackets are hexadecimal: `[1c]` is slot 0x1C of a
packet, and `[3][09]` is register 0x69, that is, register 9 in bank 3. [Chapter 5, “The Command
Processor”](05-cp.md) explains the terms used here.

## Registers

<!-- ix Command Processor: registers; register: Command Processor -->
The Command Processor has 128 register addresses. Most of the registers have 32 bits. [Table
B-1](#tab-cp-regs) lists those with a special function. The names of registers are those of the
disassembler, except for `PC` and `RESTART`, which appear in the kernel's structures.

<!-- table w=54,84,* -->
<a id="tab-cp-regs"></a>**Table B-1** Command Processor Registers†

| Address | Name | Function |
|---|---|---|
| 0x00 | `TEMP` | Scratch |
| 0x07, 0x08 | | Set by the microcode for 6 and 12 Geometry Engines; neither for 8 |
| 0x09 | `NONFILLPOLYMODE` | Mode flag: polygons are drawn as lines or points |
| 0x0A | `LINESTYLE` | Mode flag: lines have a pattern |
| 0x0B | `POLYSMOOTH` | Mode flag: polygons may be divided |
| 0x0C | `RGBMODE` | Mode flag: RGB mode; 0 in color index mode |
| 0x0D | `GLFLAT` | Mode flag: flat shading |
| 0x0E | `CONCAVE` | Mode flag: polygons may be concave |
| 0x0F | `TEXTURING` | Mode flag: vertices carry texture coordinates |
| 0x10–0x12 | `FLAGSRC`, `FLAGCLR`, `FLAGSET` | The mode flags 0x08–0x0F as one word, and masks computed from them |
| 0x13, 0x14 | `CTR0`, `CTR1` | 8-bit counters that stop at 0 and 255 |
| 0x17 | | A nonzero value starts the pixel unit‡ |
| 0x18 | | A nonzero value starts a row of a readback‡ |
| 0x1A | `PBCOUNT` | 3 if the pixel unit counts rows, 2 if it runs to the end of the data‡ |
| 0x1B | `PBEND` | Address where the handler continues after the last pixel |
| 0x1C | `PBCONTINUE` | Address where the handler continues after each row |
| 0x1D | `STATE` | Dispatch state |
| 0x1E | | Privileged mode, loaded by `p.hi 00`‡ |
| 0x22, 0x24, 0x25 | | Readback: 10-pixel groups in a row less 1, position of the first pixel in its group, pixels in a row less 1 |
| 0x2A | `SWMODE` | Swap modes, all in one word |
| 0x30 | | Number of Geometry Engines less 1 |
| 0x38 | `PC` | Address where a suspended handler resumes |
| 0x39 | `RESTART` | 3 while a handler is suspended |
| 0x50 | `CVSWAP` | Converter: exchange bytes and halves |
| 0x51 | `F64SWAP` | Converter: exchange the words of a double |
| 0x52 | `CLAMP` | Converter: limit signed normalized values to −1.0 |
| 0x53, 0x54, 0x6C, 0x6D | | Position of the pixel unit in its data; used only by context switches |
| 0x60–0x6A | | Registers of the pixel unit; see [Table B-6](#tab-cp-pixregs) |
| 0x70–0x72 | `SWEN`, `SWBYTE`, `SWSEL` | Swap modes, one by one |
| 0x77 | | Pixel unit: bits skipped at the end of each row |

## Instruction Format

<!-- ix microinstruction: format -->
Bits 31:30 of a microinstruction select one of four classes. [Figure B-1](#fig-cp-formats) shows the
format of each class. The STOP bit ends the handler after the next instruction that is executed. If
the instruction with the STOP bit is in the delay slot of a branch that is taken, that next
instruction is the branch target.

![Figure B-1](figures/cp-formats.svg)

<a id="fig-cp-formats"></a>**Figure B-1** Formats of the Microinstructions

## Register Instructions

[Table B-2](#tab-cp-regops) lists the operations of class 0. The remaining operation codes are not
used by the microcode.

<!-- table w=54,69,* -->
<a id="tab-cp-regops"></a>**Table B-2** Register Instructions

| Code | Mnemonic | Function |
|---|---|---|
| 0 | `NOP` | None |
| 1 | `MOV` *r*, *n* | Loads register *r* with the 16-bit constant *n* |
| 2 | `POP` *r* | Loads register *r* with the next data word, without conversion |
| 3 | `DEC` *r* | Subtracts 1; stops at 0 |
| 4 | `INC` *r* | Adds 1; stops at 255 |
| 5 | `FLAGS` *n* | Computes `FLAGCLR` and `FLAGSET` from bit *n* of `FLAGSRC`; used by the diagnostics only‡ |
| 8 | `SHSWAP` | Exchanges stages 1 and 2 of the shadow RAM |
| 9 | `SHCOPY` | Copies stage 0 to stage 1 |
| 10 | `SHPUSH` | Copies stage 1 to stage 2 and stage 0 to stage 1 |

Three `MOV` instructions have side effects:‡

* `MOV RESTART, 3` ends the handler and resumes the one that is suspended.
* `MOV PBEND` gives the handler an ending that survives the arrival of the next user command.
* `MOV [0][17], 1` starts the pixel unit. `MOV [0][18], 1` does the same for each row of a readback.

## Branch Instructions

<!-- ix branch: Command Processor -->
There are three branches: `BR` always jumps, `BEQ` jumps if a register equals a constant from 0
through 63, and `BNE` if it does not. Only registers 0 through 31 can be tested.

The instruction after a branch, its delay slot, is always executed, with one exception: if a branch
has the annul bit, written `.I`, its delay slot is skipped when the branch is taken. The microcode
places a branch in the delay slot of another only if the first one has the annul bit.

## Write-Immediate Instructions

<!-- ix WR.I instruction -->
A write-immediate instruction, `WR.I`, writes a 16-bit constant. [Table B-3](#tab-cp-wri) explains
its modifiers. Those up to `SH` also apply to write-data instructions.

<!-- table w=54,60,* -->
<a id="tab-cp-wri"></a>**Table B-3** Modifiers of Write Instructions

| Bit | Mnemonic | Function |
|---|---|---|
| 28 | `.ALL` | Writes to the packets of all Geometry Engines |
| 27 | `.NEXT` | Makes the next Geometry Engine current after the write |
| 26 | `.END` | Adds 0x20 to the slot number. Slot 01 then stands for the command, slot 02 for the default command and slot 08 for the pixel count |
| 25:21 | `[`*n*`]` | Slot number |
| 20 | `OUT` | Writes the packet |
| 19 | `SH` | Writes stage 0 of the shadow RAM |
| 18 | `ORL` | Combines the constant with the latch by a logical OR |
| 17 | `SHL16` | Puts the constant in the upper half of the word |

If neither `OUT` nor `SH` is given, the value goes to the *latch*, a 32-bit register from which a
later instruction can take it. The latch is needed for constants of more than 16 bits, and for
double-precision values: it holds the first word until the instruction that takes the second.†

A write to the command sends the packet. With `SH`, the command also goes to slot 01 of the shadow
RAM. `WR.D.END [01], OUT, SH1` can thus send a stored vertex again together with its command.

An instruction with `.ALL` and neither `OUT` nor `SH` changes nothing. It appears in many handlers
under the name `SYNC`; its purpose is presumably to wait until all packet buffers accept a
broadcast.‡

## Write-Data Instructions

<!-- ix WR.D instruction; conversion codes: Command Processor -->
A write-data instruction, `WR.D`, takes a value from one of these sources:

* The next data word, consumed (`POP`) or not (`PEEK`)
* The next word of the pixels read back, with the same two forms
* The shadow of the slot that is written, in stage 0, 1 or 2 (`SH0`, `SH1`, `SH2`)
* A register

Values from the shadow RAM and from registers are not converted. For the others, bits 17:11 select
the conversion, as shown in [Table B-4](#tab-cp-conv). In the mnemonics, `u` and `s` stand for
unsigned and signed integers, `n` for normalized values, and `f` for floating point; `.b0` through
`.b3` name a byte and `.h0` and `.h1` a half, counted from the least significant end.

<!-- table w=54,90,* -->
<a id="tab-cp-conv"></a>**Table B-4** Conversion Codes

| Bits 17:15 | Format | Bits 14:11 |
|---|---|---|
| 000, 100 | 8-bit integer | 14: signed; 13: normalized; 12:11: byte |
| 001, 101 | 12-bit integer | 14: signed; 13: normalized; 11: field (0 = bits 11:0, 1 = bits 23:12) |
| 010, 110 | 16-bit integer | 14: signed; 13:12: scale (0 = none, 1 = 1/256, 2 = 1/4096, 3 = normalized); 11: half |
| 011 | 32-bit integer | 14: signed; 13: normalized; 12:11: scale (0 = none, 1 = 1/256, 2 = 1/4096, 3 = 1/65536) |
| 111 | Other | 0100: the word unchanged (`raw`)<br>1000: single (`f32`)<br>0010, 0011: first and second word of a double (`f64`)<br>0101: image stream entry<br>11*xx*: the lower half, shifted, sign-extended or combined with the latch |

Bit 17 selects the exchange of bytes and halves if the mode `CVSWAP` is set.‡

The scaled formats divide in a way that keeps the end points exact. With a scale of
1/2<sup>*k*</sup>, the integer 1 becomes 1/(2<sup>*k*</sup> − 1), and the integer 2<sup>*k*</sup> −
1 becomes 1 − 2<sup>−24</sup>.

## Swap Modes

<!-- ix swap modes: encoding -->
A pop with the modifier `.SW` passes the word through the swap logic first. The mode word, in
register `SWMODE` or 0x6A, consists of three fields: the enable bit in bit 0, the byte switch in bit
4, and the selection in bits 10:8. [Table B-5](#tab-cp-swap) shows the effect of the values that the
software uses on the word 0x12345678.

<!-- table w=54,72,* -->
<a id="tab-cp-swap"></a>**Table B-5** Swap Modes

| Mode | Result | Operation |
|---|---|---|
| 0x000 | 0x12345678 | None |
| 0x011 | 0x78563412 | Reverses the bytes |
| 0x101 | 0x1E6A2C48 | Reverses the bits of the word |
| 0x111 | 0x482C6A1E | Reverses the bits of each byte |
| 0x201 | 0x78563412 | Reverses the bytes |
| 0x401 | 0x56781234 | Exchanges the halves |
| 0x411 | 0x34127856 | Reverses the bytes of each half |

Bit 21 of register 0x6A makes a pop take two words, which are shifted left by the bit offset in
register 0x60. The OpenGL library uses this for bitmaps whose first pixel is not at the beginning of
a byte.†

## The Pixel Unit

<!-- ix pixel unit; order word: encoding -->
The pixel unit unpacks images. [Table B-6](#tab-cp-pixregs) lists its registers. Each register has
one meaning for image streams and another for fields, the 32-bit components of textures and
converted images. Everything in this section is inferred from the microcode and from the values that
the libraries send.†

<!-- table w=54,147,* wide -->
<a id="tab-cp-pixregs"></a>**Table B-6** Registers of the Pixel Unit

| Register | Image Streams | Fields |
|---|---|---|
| 0x60 | Bits 20:16: bits skipped before the first pixel | Bits 31:28: number of fields in a pixel less 1<br>Bits 20:16: bits skipped before the first pixel<br>Bits 15:0: two bytes for components that the image lacks |
| 0x61 | Order word | Order word of field 0 |
| 0x62–0x64 | | Order words of fields 1 through 3 |
| 0x65 | Bits in a pixel | Byte *k*: bits in field *k* |
| 0x66 | | Byte *k*: distance in bits from field *k* to the next field |
| 0x67 | Number of data words | Number of data words |
| 0x68 | Rows less 1 | Rows or columns less 1 |
| 0x69 | Pixels in a row less 1 | Pixels in a row or column less 1 |
| 0x6A | Swap modes | Swap modes |
| 0x77 | Bits skipped after each row | Bits skipped after each row of a converted image |

### Order Words for Image Streams

The order word has a 4-bit offset and a 4-bit code for each of the four components of an entry (see
[Figure 5-4](05-cp.md#fig-cp-order)). The first component is red, or the color index. The offset
counts units of four bits from the first bit of the pixel as it is in memory. [Table
B-7](#tab-cp-ordercodes) lists the codes, and [Table B-8](#tab-cp-orders) the order words that the
libraries send for common formats.

<!-- table w=54,* -->
<a id="tab-cp-ordercodes"></a>**Table B-7** Conversion Codes in Order Words

| Code | Component |
|---|---|
| 0 | 16 bits, unchanged |
| 1 | 8 bits, shifted left by 4: a color index |
| 2 | 4 bits, shifted left by 4: part of a color index |
| 3 | Zero |
| 4 | All ones |
| 6 | 8 bits, shifted left by 8: a color component |
| 7 | 4 bits, shifted left by 12: a color component |

<!-- table w=72,* -->
<a id="tab-cp-orders"></a>**Table B-8** Order Words for Common Formats

| Order Word | Format |
|---|---|
| 0x02466666 | ABGR, 8 bits each: IRIS GL and `GL_ABGR_EXT` |
| 0x64206666 | RGBA, 8 bits each: `GL_RGBA` |
| 0x64204666 | RGB, 8 bits each: `GL_RGB` |
| 0xC8400000 | RGBA, 16 bits each |
| 0x048C0000 | ABGR, 16 bits each |
| 0x00004666 | Luminance, 8 bits |
| 0x20006666 | Luminance and alpha, 8 bits each |
| 0x00003331 | Color index, 8 bits |
| 0x00003332 | Color index, 1 bit or 4 bits |
| 0x00013330 | Color index, 16 bits |

### Order Words for Fields

A field becomes a 32-bit value. The order word of the field says where each of the value's four
bytes comes from: the lower four digits are codes for bytes 0 through 3, and the upper four are
offsets into the field in units of four bits. Code 1 stands for eight bits of the field, 2 for four
bits, 3 for zero, and 4 and 5 for the lower and the upper of the two bytes in register 0x60. The
converter treats the result as an integer, as a normalized integer (signed with 8, 12, 16 or 32
bits, unsigned with 12 or 32), or as a floating-point number.

An 8-bit component uses the order word 0x1111, which repeats the byte four times. As a normalized
32-bit integer this is exactly the component divided by 255.

### Ends of Rows

The pixel unit counts pixels and rows as the handler takes them. The instruction that takes the last
pixel of a row is the last one before the handler continues at `PBCONTINUE`. The rest of the last
data word is dropped at the end of a row of a texture image, but not at the end of a row of another
image, where register 0x77 gives the number of bits to skip. After the last row, the handler
continues at `PBEND`.

If `PBCOUNT` is 2, there is only one run of pixels, and `PBCONTINUE` is not used.

## Programming Conventions

These conventions apply to all handlers in the graphics microcode:

* Slot 0 of a broadcast packet often tells each Geometry Engine whether it is the one that writes to
  the Triangle Bus (1) or not (0).
* Commands that divide an image write the numbers 0, 1, 2 and so on into slot 0 of successive
  Geometry Engines. Geometry Engine *k* then works on packets *k*, *k* + *n*, *k* + 2*n* and so on
  of the image, if there are *n* Geometry Engines: it skips the pixels that go to the others. These
  handlers have branches for 6, 8 and 12 Geometry Engines and support no other number.
* `CTR0` counts the vertices that remain in a piece of a primitive.
* Handlers for vertices do not keep values in registers across commands, except in the mode flags,
  `CTR0` and `STATE`.
* A vertex handler of a mesh or a quadrilateral strip ends with the instruction pair that updates
  the shadow RAM and the counter, because the STOP bit allows one more instruction. Most other
  vertex handlers end with the write of the command and the counter.

The privileged commands `cp_init_cp` and `cp_init_ge`, which initialize the Command Processor and
the Geometry Engines, are described in [Chapter 13, “Microcode Images and
Initialization”](13-microcode.md).
