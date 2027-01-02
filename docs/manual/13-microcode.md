# Chapter 13. Microcode Images and Initialization

<!-- ix microcode: files; initialization: graphics -->
The Command Processor and the Geometry Engines have no permanent program memory. Software loads
their microcode each time the system starts: first a small version from an EEPROM on the geometry
board, which can only write text on the screen, and later the complete version from disk. This
chapter describes the microcode files, the contents of the EEPROM, and the programs that take the
pipe from power-on to a running window system. It contains these sections:

* [“Microcode Files”](#microcode-files)
* [“The Board PROM”](#the-board-prom)
* [“Power-On”](#power-on)
* [“The Textport”](#the-textport)
* [“Graphics Initialization”](#graphics-initialization)
* [“Microcode and IRIX Releases”](#microcode-and-irix-releases)
* [“Diagnostic Microcode”](#diagnostic-microcode)

## Microcode Files

<!-- ix cp.u file; ge.u file; fcg_cp.u file; fcg_ge.u file; fcg.u file; GE8prom.u file; GE10prom.u
     file; VS2prom.u file; /usr/gfx/ucode/RE directory -->
The files are in the directory */usr/gfx/ucode/RE*. [Table 13-1](#tab-ucode-files) lists them. A
system holds only the files for its own geometry board; the installation program selects them.

<!-- table w=84,75,* -->
<a id="tab-ucode-files"></a>**Table 13-1** Microcode Files

| File | Systems | Contents |
|---|---|---|
| *cp.u* | MP Bus | Microcode of the Command Processor |
| *ge.u* | MP Bus | Program of the Geometry Engines |
| *GE8prom.u* | MP Bus | Image of the EEPROM on the GE8 board |
| *fcg_cp.u* | Onyx | Microcode of the Command Processor |
| *fcg_ge.u* | Onyx | Program of the Geometry Engines |
| *fcg.u* | Onyx | Table for the command mapper of the FCG |
| *GE10prom.u* | Onyx | Image of the EEPROM on the GE10 board |
| *VS2prom.u* | All | Image of the EEPROM on the Multi-Channel Option board (IRIX 4.0.5). In later releases, the program *vs2/vs2prom* contains it† |
| *dg2/xilinx* directory | All | Configurations of the gate arrays on the DG2 |
| *dg2/vof* directory | All | Video formats; see [Chapter 12, “Video Formats”](12-video.md) |
| *vs2* directory | All | Gate arrays and video formats of the Multi-Channel Option |
| *vx2* directory | All | Video formats for hyperpipe (IRIX 5.1.1 through 6.5) |

[Figure 13-1](#fig-ucode-files) shows how the three kinds of microcode files are laid out.

![Figure 13-1](figures/ucode-files.svg)

<a id="fig-ucode-files"></a>**Figure 13-1** Layout of the Microcode Files

### Command Processor Files

<!-- ix uasm assembler; microcode: file format; header: microcode file -->
The microcode of the Command Processor comes from the microassembler, *uasm*, and the table of the
command mapper from a program of its own, *fcg_gen*. Both write files that begin with the header in
[Table 13-2](#tab-ucode-header). All numbers are big-endian, and the parts of the file need not
begin at a multiple of four bytes.

<!-- table w=51,33,* -->
<a id="tab-ucode-header"></a>**Table 13-2** Header of a Microassembler File

| Offset | Bytes | Contents |
|---|---|---|
| 0x00 | 2 | Magic number: 0x4580 for the Command Processor, 0x4582 for the FCG |
| 0x02 | 2 | Format of the file, 3† |
| 0x04 | 8 | Offset and size of the identification |
| 0x0C | 8 | Offset and size of the microcode |
| 0x14 | 8 | Offset and size of the line number table: for each instruction eight bytes with its address, its line and the number of its source file |
| 0x1C | 8 | Offset and size of the source file table: for each file the offset of its name |
| 0x24 | 8 | Offset and size of the names of the source files |

The identification is a text of two lines: the version of the assembler, and the time of the
assembly with the name of the user who ran it and a revision number.

The microcode is a list of records. A record consists of a start address and a length, both in
bytes, and the data. A record with the length 0 ends the list. Each file supplied has one record
that starts at address 0.

In *cp.u* and *fcg_cp.u*, the record is the image of the microcode memory: the dispatch table of
9,216 words, then the instructions ([“Dispatch”](05-cp.md#dispatch) describes both). In *fcg.u*, the
record holds the 64 words of the command mapper. The number of data words is in bits 8 to 4 of each
of them.

### Geometry Engine Files

<!-- ix COFF; ge.u file: sections; bootstrap: Geometry Engine -->
The programs of the Geometry Engines are compiled from C and assembled for the i860. The files are
COFF object files with the magic number 0x014D. Their headers are big-endian, but the code and the
data are in the byte order of the i860, which is little-endian, so that the loader must reverse the
bytes of each word.

[Table 13-3](#tab-ucode-ge) shows the sections. The entry point is 0x40 bytes after the start of the
text section. The words before it are the bootstrap: the number of its instructions, 14, and the
instructions.

<!-- table w=63,96,66,108,* wide -->
<a id="tab-ucode-ge"></a>**Table 13-3** Sections of the Geometry Engine Programs

| Section | *ge.u*, IRIX 5.3 | Bytes | *fcg_ge.u*, IRIX 6.5 | Bytes |
|---|---|---|---|---|
| `.text` | 0xFFE600C0 | 719,232 | 0xFFE60000 | 622,208 |
| `.data` | 0xFFF10A40 | 82,368 | 0xFFEF8000 | 87,232 |
| `.bss` | 0xFFF24C00 | 590,752 | 0xFFF0D4C0 | 604,000 |
| Entry point | 0xFFE60100 | | 0xFFE60040 | |

The three sections take about 1.3 MB of the 2 MB of dynamic memory in a Geometry Engine. [“Address
Map”](06-ge.md#address-map) shows what the rest is used for.

## The Board PROM

<!-- ix EEPROM: geometry board; PROM: graphics; textport: microcode; flashprom command; backup video
     format -->
The EEPROM of 256 KB on the geometry board contains all that is needed to use the screen before the
operating system runs. The PROM of the system does not have to know the graphics board: it finds a
program in the EEPROM, copies it to main memory, and calls it. The IO4 PROM from version 4 is an
exception: it has a program of its own for the board, and takes only the microcode, the gate arrays
and the tables from the EEPROM. [Table 13-4](#tab-ucode-prom) shows the contents of the images in
two releases of IRIX.

<!-- table w=54,54,* -->
<a id="tab-ucode-prom"></a>**Table 13-4** Contents of the Board EEPROM

| GE8 (5.3) | GE10 (6.5) | Contents |
|---|---|---|
| 0x00000 | 0x00000 | Header of four words: the magic number 0x11EE, the length, a checksum and a revision |
| 0x00010 | 0x00010 | Program for the main processor |
| 0x07860 | 0x09594 | Backup video format, 1280 × 1024 at 60 Hz |
| 0x09E24 | 0x0BDE4 | Configurations of seven gate arrays |
| 0x15F60 | 0x17F20 | Number of bytes and image of the Command Processor's microcode |
| 0x1FF80 | 0x21F90 | Size and address of the text and of the data for the Geometry Engines |
| 0x1FF90 | 0x21FA0 | Text, then data |

The files hold the length 0x40000, and 0 in place of the checksum. **flashprom** replaces the length
by the size of the file, and writes the sum of all bytes from offset 0x10 to this length as the
checksum.

The program in the EEPROM of the GE8 starts at offset 0x10. In the EEPROM of the GE10, four words
follow the header: the address of a routine that looks for the board, the address of a routine that
enters it in the PROM's list of devices, a place for the address of the PROM's own routines, and the
address of a table with 24 pointers to the other parts of the image, one of them to the table for
the command mapper. The code is linked for the address 0x81700000, to which the IO4 PROM copies it.

The **flashprom** command in */usr/gfx/ucode* writes a file into the EEPROM. The installation
program runs it when a new release of the image is installed.

> **Caution:** If the system loses power while **flashprom** writes, the EEPROM has no valid
> contents. The system then starts without a graphics console. Use a terminal on the serial port to
> start IRIX, and run **flashprom** again.

## Power-On

<!-- ix power-on sequence; ping: at power-on; check_pipe_sync; console: serial -->
[Figure 13-2](#fig-ucode-power) shows how the pipe is taken into use. Three programs do so, one
after the other, and each may find the pipe in any state that the previous one left: the program in
the EEPROM, the kernel, and **gfxinit**.

![Figure 13-2](figures/ucode-power.svg)

<a id="fig-ucode-power"></a>**Figure 13-2** From Power-On to the Window System

The program in the EEPROM works as follows:

1. It sends the ping of [“The Ping”](03-mpg.md#the-ping): the FIFO command `cp_checkpipesync` with a
   number, which the Geometry Engines write into the register `ODMA_COUNT` of the host interface. If
   the answer arrives, the textport microcode is running already, and the program goes on with step
   6.
2. It resets the pipe, and reads the number of raster memory boards and their termination from the
   display generator. It does not count the Geometry Engines, because the textport uses only the
   first one.
3. It loads the microcode of the Command Processor, and sends `cp_init_cp` for one Geometry Engine
   and the number of raster memory boards.
4. It loads the Geometry Engines with the bootstrap and the packets that [“Loading the Geometry
   Engines”](#loading-the-geometry-engines) describes, starts them, and sends `cp_init_ge`.
5. It initializes the display generator. The video format comes from the EEPROM of the DG2. If the
   contents of that EEPROM are invalid, or its format needs more raster memory than the boards have,
   the program uses the backup video format in its own image.
6. It starts the textport with the size and pixel depth of the screen.

The kernel contains a similar sequence for its own console. When the driver for the textport starts,
it pings the pipe. If the pipe answers, the kernel only starts the textport again, and the display
generator is left alone. If the pipe does not answer, the kernel reads the EEPROM and loads the
microcode in the same way. From IRIX 6.2, it then pings the pipe once more, and if the pipe still
does not answer, it uses the serial port as its console.

The kernel also returns to the textport when it halts, and when it panics after the graphics
software has started.† In these cases the complete microcode is running. The kernel resets the pipe
and loads the textport microcode over it.

## The Textport

<!-- ix textport; console: graphics -->
The *textport* is a text window that the Geometry Engines draw. The kernel and the PROM of an MP Bus
system send only characters, and the microcode does everything else: it keeps the text in the memory
of the Geometry Engines, scrolls it, and draws the characters. The PROM of an Onyx draws its text
and pictures itself, with a few drawing commands that the same microcode contains.

[Figure 13-3](#fig-ucode-tport) shows the screen. The window is 80 columns wide and 40 lines high,
with character cells of 9 × 16 pixels. It is slightly above the center of the screen, on a purple
background. When the textport runs on the console of the system, it also displays two logos.

![Figure 13-3](figures/ucode-tport.svg)

<a id="fig-ucode-tport"></a>**Figure 13-3** Layout of the Textport on a Screen of 1280 × 1024 Pixels

The textport microcode knows only the commands that are needed to load and start it, a few drawing
commands, and the commands of [Table 13-5](#tab-ucode-tport).

<!-- table w=93,* -->
<a id="tab-ucode-tport"></a>**Table 13-5** FIFO Commands of the Textport

| Command | Data |
|---|---|
| Setup | Six words: mode, width and height of the screen in pixels, pixel depth, number of tiles in a row, and 1 for the console |
| Character | One word with a character |
| Ping | One word, which the Geometry Engines store in `G_ODMA_COUNT` |

The mode of the setup command is 0 when the pipe has just been initialized. The microcode then sets
the raster registers and the scissor for the screen before it draws the window. Mode 1 is for a pipe
that runs the textport already, and keeps the raster registers.

<!-- ix escape sequences: textport; VT100 -->
Printing characters are drawn at the cursor. The textport also understands a subset of the control
characters and escape sequences of a VT100 terminal, which [Table 13-6](#tab-ucode-esc) lists.
Movements of the cursor go by one position, whatever parameter is given.

<!-- table w=93,* tight -->
<a id="tab-ucode-esc"></a>**Table 13-6** Control Characters and Escape Sequences

| Sequence | Function |
|---|---|
| Backspace | Moves the cursor left and erases to the end of the line |
| Tab | Moves the cursor to the next multiple of eight columns |
| Line feed | Moves the cursor to the start of the next line, and scrolls the text at the last line |
| Return | Moves the cursor to the start of the line |
| `ESC D`, `ESC M` | Moves the cursor down or up one line, and scrolls the text at the edge |
| `ESC [ A`, `B`, `C`, `D` | Moves the cursor up, down, right or left |
| `ESC [` *line* `;` *column* `H` | Places the cursor |
| `ESC [ J` | Clears the window |
| `ESC [ K` | Clears to the end of the line |
| `ESC [ L`, `ESC [ M` | Inserts or deletes a line |
| `ESC [ 0 m`, `4 m`, `7 m` | Selects plain, underlined or reverse characters |
| `ESC [ 25 h`, `25 l` | Shows or hides the cursor |
| `ESC [ 32 h`, `34 h` | Selects 40 lines of 16 pixels and clears the window |
| `ESC [ 33 h` | Selects 20 lines of 20 pixels and clears the window |
| Control-A, Control-F | With 20 lines, draw the left and the right end of a key around the text between them |

The color table of the textport has the eight combinations of full red, green and blue in entries 0
to 7, the purple of the background in entry 8, black in entries 9 to 11, the gray of the text in
entry 12, and in entries 16 to 31 the shades of the logo at the top. After each character, the
microcode clears and draws again every line that has changed. A scroll therefore draws all 40 lines.

## Graphics Initialization

<!-- ix gfxinit program; X server: start; startgfx command; graphics: starting; windowsystem option
     -->
The complete microcode is loaded when the window system starts. The command */usr/bin/X11/X*, which
*xdm* runs for each server, is a script. If the configuration option *windowsystem* is on, the
script runs */usr/gfx/gfxinit* and then the X server itself, */usr/bin/X11/Xsgi*, with the gamma
value in the file */etc/config/system.glGammaVal* or, without this file, the value 1.7. The command
**startgfx** sets the option, and starts *xdm* or tells a running *xdm* to begin again; **stopgfx**
clears the option and ends the X server. From IRIX 5.1.1, they also turn the login on the textport
off and on.

The program **gfxinit** serves all graphics boards. It initializes the pipes of a RealityEngine
system one after the other. Its second name is **gfxinfo**. Under this name it changes nothing and
prints a description of the boards. [Table 13-7](#tab-ucode-env) lists the options and environment
variables that influence it.

<!-- table w=135,* -->
<a id="tab-ucode-env"></a>**Table 13-7** Options and Environment Variables of gfxinit

| Option or Variable | Function |
|---|---|
| `-v` | Prints each step and file. For the superuser, **gfxinfo -v** also prints the revisions of the boards |
| `-f` *n n n* | Sets other thresholds for the FIFOs from PG to IB, from TA to IB, and from PG to TA |
| `-boards` *list* | Initializes only the boards in the list |
| `-d` *directory* | Loads the microcode from another directory. RealityEngine systems ignore this option |
| `GL_GRROOT` | A directory that is put before */usr/gfx/ucode*. A file that is missing there comes from */usr/gfx/ucode* |
| `VENICE_SINGLE_GE` | Uses only the first Geometry Engine |
| `VENICE_FORCE_IB1` | Treats the IB chips as chips of the first revision |
| `DG2_SKIP` | Leaves the display generator as it is |
| `PIXDENS` | `RGBA10`, `RGB10`, or `RGB8`: uses pixels of 42, 32, or 26 bits in place of the size that fits the video format |
| `VSPAN` | The number of Fragment Generators, 5, 10 or 20, that the diagnostics use in place of all. **gfxinfo** prints the corresponding number of raster memory boards |

For a RealityEngine pipe, **gfxinit** performs the following steps. The sections below describe
them.

1. Read the revisions of all boards, and compare the types of the raster memory boards. If RM4 and
   RM5 boards are mixed, a warning goes to the system log, and the pipe is used as if all boards
   were RM4 boards.
2. If a DG2 answers on its scan chain, initialize the display generator as [“Initializing the
   Board”](11-dg2.md#initializing-the-board) describes.
3. On Onyx, load the command mapper from *fcg.u*.
4. Load the Command Processor and send `cp_init_cp`.
5. Load the Geometry Engines and send `cp_init_ge`.
6. Set the thresholds of the FIFOs on the raster memory boards.

### Reading the Configuration

<!-- ix scan chain: revisions; revision: raster memory board; revision: geometry board; gfxinfo
     command -->
The number of Geometry Engines comes from the configuration code of the geometry board, and the
number of raster memory boards from pins of the display generator. All other information is read
over the scan chains: **gfxinit** compares the identification codes of the IB chip, the Image Engine
and the Command Processor with those of the parts it knows, and makes a digit of each result. The
other digits are fixed in the program. [Table 13-8](#tab-ucode-rev) shows the digits of the revision
numbers, which are hexadecimal.

<!-- table w=90,93,* -->
<a id="tab-ucode-rev"></a>**Table 13-8** Digits of the Board Revisions

| Board | Digits | Source |
|---|---|---|
| Raster memory board | First | Pixel generator chip |
| | Second | Texture address chip |
| | Third | Texture data chip |
| | Fourth | IB chip |
| | Fifth | Image Engine chip |
| Geometry board | Before the slash | Configuration code of the board; it gives the number of Geometry Engines |
| | First after the slash | Host interface chip |
| | Second after the slash | Command Processor |
| | Third after the slash | GEF |

For example, the superuser's command **gfxinfo -v** prints `12 GE (GE10 rev. 0x7/011)` for a
complete GE10 board and `rev. 00112` for an RM5 board. Without the option, the digits after the
slash and the revision of the raster memory boards are missing. A Command Processor of an early
revision is not sufficient for an Onyx system, nor for a system with the Sirius Video option.† In
these cases, **gfxinit** reports an error, asks for service, and goes on.

Two bits in the scan chain tell an RM4 board from an RM5 board. The driver keeps the size of a
texture bank that follows from them, and passes it to the graphics libraries and to the microcode.

### Loading the Command Processor

<!-- ix cp_loaducode command; cp_init_cp command -->
The Command Processor accepts one command without microcode: FIFO address 0x3F7, which the hardware
executes. It takes the first word address in the microcode memory, the number of words, and the
words. On Onyx systems, **gfxinit** sends it as a command of variable length, with the number of the
words that follow in front (see [“The Command Stream”](04-fcg.md#the-command-stream)). After the
last word, the next command goes to the dispatch table that has just been loaded.

The first command after the load must be `cp_init_cp`. It has two data words, the number of Geometry
Engines minus one and the number of raster memory boards minus one. The Command Processor keeps the
number of Geometry Engines for its round-robin counter.

### Loading the Geometry Engines

<!-- ix cp_ge_bootstrap command; cp_ge_load command; cp_ge_goto command; cp_init_ge command -->
A Geometry Engine that has been reset executes the packets that it receives, as [“Starting the
Geometry Engines”](06-ge.md#starting-the-geometry-engines) explains. Three commands of the Command
Processor make use of this. [Figure 13-4](#fig-ucode-load) shows their order.

![Figure 13-4](figures/ucode-load.svg)

<a id="fig-ucode-load"></a>**Figure 13-4** Loading the Microcode

* `cp_ge_bootstrap` takes 15 words: 1, which means all Geometry Engines, and the 14 instructions
  that stand behind their number at the start of the text section. The Command Processor sends the
  instructions as a packet.
* `cp_ge_load` takes an address, a count, and the data. The Geometry Engines copy the data to the
  address. The loader sends 16 words at a time and fills the last packet with the word 0xDEADBEEF.
  The program of IRIX 5.3 takes about 12,500 of these packets.
* `cp_ge_goto` takes the entry point. The Geometry Engines leave the bootstrap and jump to it.

The Geometry Engines have identical contents until this point. The next command, `cp_init_ge`, makes
them different. [Table 13-9](#tab-ucode-initge) shows its data. The Command Processor sends each
Geometry Engine a packet of its own, in which it adds the number of that Geometry Engine.

<!-- table w=51,* -->
<a id="tab-ucode-initge"></a>**Table 13-9** Data of `cp_init_ge`

| Word | Contents |
|---|---|
| 1 | Number of Geometry Engines |
| 2 | Number of raster memory boards |
| 3 | Bits 3:0, revision of the IB chip; bits 7:4, revision of the Image Engine chip; bits 11:8, 1 for RM5 boards |

### The First Messages

<!-- ix ALIVE message; PRINTF message; message: Geometry Engine to kernel -->
When everything is loaded, **gfxinit** asks the kernel to start the pipe. The kernel sends
`cp_kcomm_setup` with the page list for messages and the interrupt vector, and in similar commands
the pages for contexts. The Geometry Engine with the highest number, or the first one on Onyx,
answers with two messages:

* `ALIVE`, whose arguments are the number of pages in the paged heap, the number of its segments,
  and the number of Geometry Engines. The kernel initializes its management of the paged heap when
  it receives this message.
* `PRINTF` with the text `Reality GE running...`, which appears in the system log with the number of
  the Geometry Engine before it.

The pipe is now ready for graphics contexts. The first one is that of the X server. [Chapter 15,
“Graphics Contexts, Feedback, and Queries”](15-contexts.md) describes how a context is made and
switched.

### FIFO Thresholds on the Raster Memory Boards

<!-- ix FIFO: raster memory board; rmfifo -->
Three FIFOs connect the chips of a Fragment Generator, and each has an adjustable threshold. When a
FIFO holds this number of entries, the chip that fills it must wait.† The thresholds are set through
the scan chain and not over the Triangle Bus. The IB chip has a scan register of 7 bits for two of
them, and the TA chip one of 4 bits for the third. The program is given 112 entries from PG to IB,
24 from TA to IB, and 19 from PG to TA. The register of the IB chip holds the first in four bits and
the second in three, both in units of four entries, and the register of the TA chip holds the third
in four bits, so that the highest bit of the first and of the third number is not loaded.† These
values balance the paths of a fragment: while the color of a texture is fetched and filtered, the
first of the FIFOs holds the coverage and depth of the fragments that wait for it.†

## Microcode and IRIX Releases

<!-- ix microcode: versions; IRIX: releases; libGLcore library: and microcode; command numbers:
     stability -->
The microcode, the kernel, the X server and the graphics libraries work together through the numbers
and the data of the FIFO commands. The libraries use the numbers directly, and programs that are
linked with the shared libraries never contain them. All parts must therefore come from the same
release, or from the same patch. [Table 13-10](#tab-ucode-versions) shows the development of the
microcode.

<!-- table w=57,57,57,* -->
<a id="tab-ucode-versions"></a>**Table 13-10** Microcode of the IRIX Releases

| IRIX | *cp.u* Words | *ge.u* Text | Changes |
|---|---|---|---|
| 4.0.5E | 21,148 | 668,064 | First release for RealityEngine |
| 5.0 | 22,876 | 710,400 | First OpenGL commands; first release for Onyx |
| 5.1.1 | 25,670 | 694,592 | OpenGL completed |
| 5.2 | 25,792 | 713,984 | |
| 5.3 | 25,938 | 719,232 | 77 OpenGL commands get new numbers |
| 6.1 | 26,154 | 707,872 | Polygon offset and other new commands |
| 6.2 | 26,040 | 707,936 | |
| 6.2, patches | 26,040 | 617,216 | Geometry Engine program compiled again with optimization |
| 6.5 | 25,998 | 622,208 | Onyx only. One routine of the Geometry Engines changes by IRIX 6.5.5; no further changes to IRIX 6.5.30 |

The following rules hold across releases:

* The numbers of the FIFO commands on MP Bus systems have been stable since IRIX 5.3, and those on
  Onyx since IRIX 5.1.1 with four exceptions. New commands have been added in gaps, and a few old
  ones have been removed.
* The same command has different numbers on MP Bus systems and on Onyx, because the command mapper
  of the FCG derives the number of data words from the command number.
* The addresses in the Geometry Engine program change with each version, and the numbers of its
  commands whenever one is inserted, because the build procedure then numbers them again. It makes
  the Command Processor's microcode and the Geometry Engines' program from the same list. The two
  files must always be replaced together.
* The textport microcode is independent of all this, since only its own loader and the kernel use
  it.

## Diagnostic Microcode

<!-- ix diagnostics: microcode; cpdiags.u file; fcg_cpdiags.u file; fcgdiags.u file -->
The integrated diagnostic environment has its own microcode in the directories
*/usr/diags/RE/ucode*, */usr/diags/REV/ucode* and others for the different systems:

* *cpdiags.u*, and *fcg_cpdiags.u* on Onyx, is a microcode of about 20,200 words for the Command
  Processor. It has commands that test the parts of the chip and commands that load and run test
  programs in the Geometry Engines.
* *fcgdiags.u* is the table for the command mapper that belongs to it.
* The files whose names begin with *ge_* are small programs for the Geometry Engines, one for each
  test: the instruction and data caches, the dynamic memory, the registers of the GEF and of the
  packet buffer, and so on. Most of them have only 64 to 128 bytes of code and run from the packet
  buffer, so that they work with defective memory.

[Chapter 18, “Diagnostics”](18-diagnostics.md) describes the tests.
