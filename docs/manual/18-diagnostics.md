# Chapter 18. Diagnostics

This chapter describes the diagnostics for RealityEngine graphics. They range from the short checks
at start-up to a package of test programs that can find the chip, the wire or the memory cell that
has failed. The tests are also a guide to the hardware, because each of them exercises one path that
the other chapters of this manual describe.

This chapter contains the following sections:

* [“Levels of Testing”](#levels-of-testing)
* [“The Diagnostics Package”](#the-diagnostics-package)
* [“Running the Diagnostics”](#running-the-diagnostics)
* [“The Integrated Diagnostic Environment”](#the-integrated-diagnostic-environment)
* [“Scan Chains”](#scan-chains)
* [“Tests of the Geometry Board”](#tests-of-the-geometry-board)
* [“Tests of the Raster Memory Boards”](#tests-of-the-raster-memory-boards)
* [“Tests of the Display Generator”](#tests-of-the-display-generator)
* [“Comparing Images”](#comparing-images)
* [“Diagnostic Microcode and Commands”](#diagnostic-microcode-and-commands)

## Levels of Testing

<!-- ix diagnostics: levels; start-up: tests -->
A system tests its graphics on several occasions. [Table 18-1](#tab-diag-levels) lists them, from
the shortest to the longest test.

<!-- table w=93,* -->
<a id="tab-diag-levels"></a>**Table 18-1** Tests of the Graphics

| When | What Is Tested |
|---|---|
| The system is turned on | The PROM looks for the boards, loads its own microcode and checks that the pipe answers. If it does not, the system uses the serial console. See [“The Textport”](13-microcode.md#the-textport) |
| **gfxinit** runs | Revisions of the boards, the checksum of the display generator's EEPROM, and the header of each microcode file. After the start, a Geometry Engine reports in the system log that it runs. See [“Graphics Initialization”](13-microcode.md#graphics-initialization) |
| The kernel finds that a pipe no longer works | The driver writes the state of the pipe to the system log. See [“Errors”](16-driver.md#errors) |
| An operator runs **quick** or **full** | Each board alone, then all of them together |
| An operator runs **ide** | Any single test, as often as desired |

## The Diagnostics Package

<!-- ix diag product; /usr/diags directory; ide program; PRODUCT_ID environment variable -->
The tests belong to the product *diag*, which is installed separately from the graphics software.
Its files are in */usr/diags*. [Table 18-2](#tab-diag-dirs) lists the directories.

<a id="tab-diag-dirs"></a>**Table 18-2** Directories of the Diagnostics Package

<!-- table w=93,* -->
| Directory | Contents |
|---|---|
| *RE/bin*, *RE/lib*, *RE/ucode* | Programs, their library and microcode for RealityEngine graphics on MP Bus systems |
| *REV*, *RET*, *RES* | The same for Onyx systems with R4000 and R4400, R8000, and R10000 processors |
| *RE/scripts* | Shell scripts that run the tests in the right order. All systems use them |
| *RE/data* | Lists of tests, scan chains, and test streams for the raster memory boards |
| *RE/param* | Descriptions of the images that **newtoy** draws |
| *RE/gold* | Reference images and their checksums, for one, two and four raster memory boards |

The scripts read the kind of system from the environment variable `PRODUCT_ID`, which contains the
name of the directory. The file */usr/diags/.grconfig* sets the variable from the output of
**gfxinfo**. IRIX has a login account *diag*, which reads this file and offers to start the menu of
the diagnostics. Without this account, read the file with the **source** command of the C shell
before you start **quick** or **full**.

The most important program is **ide**, the integrated diagnostic environment. [Table
18-3](#tab-diag-programs) lists other programs.

<!-- table w=93,* -->
<a id="tab-diag-programs"></a>**Table 18-3** Diagnostic Programs

| Program | Function |
|---|---|
| **ide** | Contains all tests of the boards |
| **newtoy** | Draws images from descriptions and compares their checksums |
| **gestatus** | Shows the state of the Command Processor and the Geometry Engines, read over the scan chain |
| **rmstatus** | Does the same for the raster memory boards |
| **rmib** | Tells which revision of the IB chip each raster memory board has, IB1 or IB2. The scripts use it to decide whether the checksums of these chips can be compared |
| **imp**, **scr** | Convert the address of a word in the memory of an Image Engine to the position of the pixel on the screen, and a position to an address |
| **jchain**, **jdrive**, **jreset** | Work with a scan chain by commands: **jchain** reads the codes, samples and drives pins, and tests the wires; **jdrive** shifts single instructions and data into the chain; **jreset** resets the test logic |
| **cputest** | Runs one test of the geometry board from each CPU in turn |
| **autorun** | Runs all tests of one board or of the whole pipe from a list, once or without end |
| **vs2ide**, **vs2ide_gl** | Test the Multi-Channel Option |

## Running the Diagnostics

<!-- ix diagnostics: running; menu.RE script; stopgfx command; quick script; full script -->
The tests need the graphics for themselves. They must be run by the superuser, from a terminal on a
serial port or from another system over the network. The scripts end the X server with **stopgfx**.
Afterwards, **startgfx** brings the graphics back.

> **Caution:** The tests overwrite the microcode, the frame buffer, the texture memory and the video
> format. Programs that use the graphics cannot continue. During some of the display generator
> tests, the monitor receives no valid signal.

To run the tests from a menu, give this command:

```
# /usr/diags/RE/scripts/menu.RE
```

The menu offers a quick and a full check of the whole system, of the server without the graphics,
and of the graphics alone. It also leads to the menus for each board, to the image comparisons, and
to the results of earlier tests. If the system has several pipes, the first item selects the pipe.

### The Order of the Tests

<!-- ix diagnostics: order of tests; spans; IB1 chip; RM revision mismatch -->
The scripts **quick** and **full** test the graphics from the host outward. Each step relies on the
parts that the steps before it have tested:

1. **gfxinit** loads the pipe and reports the revisions of the boards. If RM4 and RM5 boards are
   mixed, the test ends.
2. The geometry board: registers of the host interface, scan chain, microcode memory, and the test
   registers of the GEFs. On MP Bus systems, the FIFO and the three-way transfers follow.
3. The raster memory boards: configuration, connections, readback, test streams with checksums,
   frame buffer memory and texture memory.
4. The display generator: gate arrays, registers, display lists, cursor, and the header of the
   EEPROM.
5. Image comparisons, five times each.

**full** adds the memory and the processors of the Geometry Engines, all kinds of data transfer, the
connections between the boards, and the memories and the data paths of the display generator. If a
test finds an error, **quick** leaves out the rest of the step, and **full** goes on with the next
test. After each step, both scripts show the errors in the log and ask the operator whether to
continue. With the option **-r**, they repeat steps 2 through 5 until the operator ends them.

The scripts **ge8**, **ge10**, **rm4** and **dg2** test a single board. Each presents a menu with a
quick check, a full check, and items for groups of tests. A test can be repeated, which helps to
find errors that occur seldom. [Table 18-4](#tab-diag-times) lists the times for a system with two
raster memory boards, in minutes and seconds. The menus call it a *10-span* system: a span is a
Fragment Generator with its Image Engines.

<!-- table w=54,132,60,* -->
<a id="tab-diag-times"></a>**Table 18-4** Duration of the Board Tests

| Script | Board | Quick Check | Full Check |
|---|---|---|---|
| **ge8** | Geometry board of MP Bus systems | 0:41 | 8:56 |
| **ge10** | Geometry board of Onyx systems | 0:41 | 8:56 |
| **rm4** | RM4 and RM5 boards | 7:00 | 13:30 |
| **dg2** | Display generator | 1:20 | 11:30 |

### Results

<!-- ix ide.log file; checkidelog script; log files: diagnostics -->
**ide** writes its errors to */usr/tmp/ide.log0*. The digit is the number of the pipe. The scripts
for a single board collect everything that the tests print in a file of their own, such as
*/usr/tmp/ge10.log0*, and keep the file of the run before as */usr/tmp/ge10.oldlog0*. The script
**checkidelog** shows the errors in a log and asks the operator whether the test is to continue. An
error message contains the number of the subtest that wrote it, for example `ERROR: (311)`. The
tables in this chapter list these numbers.

### Other Scripts

[Table 18-5](#tab-diag-scripts) lists the scripts for special purposes.

<!-- table w=93,* -->
<a id="tab-diag-scripts"></a>**Table 18-5** Other Diagnostic Scripts

| Script | Function |
|---|---|
| **vof.csh** | Loads nine video formats, one after the other, and runs demonstration programs in each, so that an operator can look at the monitor |
| **ccomploop** | Runs the image comparisons in a loop (see [“Comparing Images”](#comparing-images)) |
| **makegold** | Makes new reference images |
| **newtoy_crc** | Runs **newtoy** and reports the images with wrong checksums |
| **looksee** | Shows a series of demonstration programs to an operator, who judges the picture |
| **oven.RE** | Runs CPU and graphics tests together for a long time, for the burn-in of new systems |
| **check_rev** | Checks that the geometry board has revision B of the Command Processor, which the Sirius Video option needs, and runs **rmib** |
| **syncpipes** | Makes the tests on the pipes of a multipipe system wait for each other, so that they draw at the same time |
| **vs2**, **sirius.RE** | Test the Multi-Channel Option and the Sirius Video option |

## The Integrated Diagnostic Environment

<!-- ix ide program: commands; command interpreter: ide -->
**ide** is a command interpreter with a language that resembles C. Every test is a command, and
commands can be combined with loops and conditions. The interpreter prompts with `ide>>`, or with
`more>>` if a command is not complete. This example runs the first three tests of the raster memory
boards, and then tests the texture memory ten times:

```
# /usr/diags/RE/bin/ide
ide>> printmask=7; logmask=6; exitmask=0;
ide>> rmreset; rmconfig; rmconnect;
ide>> repeat 10 rmtexmem;
ide>> quit
```

[Table 18-6](#tab-diag-language) lists the statements and the commands of the interpreter.

<!-- table w=144,* -->
<a id="tab-diag-language"></a>**Table 18-6** Statements and Commands of ide

| Statement | Function |
|---|---|
| `if (`*expr*`)` *cmd* `else` *cmd* | Runs one of two commands. Without `else`, the statement ends with `fi` |
| `switch (`*expr*`) { case` *value*`:` … `}` | Selects one of several groups of commands |
| `while (`*expr*`)` *cmd*, `do` *cmd* `while (`*expr*`)` | Repeat a command while the expression is true |
| `for (`*expr*`;` *expr*`;` *expr*`)` *cmd* | Works like the statement of the C language |
| `repeat` *n* *cmd* | Runs a command *n* times |
| `{` *cmd*`;` *cmd* … `}` | Makes a group of commands |
| `sh "`*command*`"` | Runs a shell command |
| `source -f` *file* | Reads commands from a file |
| `echo`, `printf` | Print text and values |
| `setenv`, `unsetenv`, `printenv` | Set, remove and print environment variables |
| `status`, `reset` | Print the interpreter's variables, or set them to their initial values |
| `help` | Lists the commands |
| `quit` *n*, `exit` *n* | End **ide** with an exit status |

### Variables

<!-- ix printmask; logmask; exitmask; ide program: variables; IDE_LOG environment variable;
     VENICE_SKIP_IB_CRCS environment variable; VSPAN environment variable -->
Three variables of the interpreter decide what happens to messages. Each is a set of classes: `INFO`
(1), `ERR_SIMPLE` (2), `ERR_SEVERE` (4) and `DEBUG` (8).

* `printmask` selects the messages that appear on the screen.
* `logmask` selects those that are written to the log.
* `exitmask` selects those that end the program.

At the start, `printmask` is 7, and `logmask` and `exitmask` are 6, so that the first error ends
**ide**.

Three more variables control the course of a test:

* `traplvl` tells a test whether to go on after an error: always (`TRAP_NONE`), unless the error is
  severe (`TRAP_SEVERE`), or never (`TRAP_ALL`).
* `entrytst` is the number of the first subtest to be run. If it is negative, only the subtest with
  this number is run.
* `skiptst` contains the numbers of subtests to be left out.

The tests of the geometry board accept the option **-D** *level*, which prints more details. Some of
them also accept **-E** *limit*, which ends the test after a number of errors, or **-g** *number*,
which selects one Geometry Engine. [Table 18-7](#tab-diag-env) lists the environment variables.

<!-- table w=126,* -->
<a id="tab-diag-env"></a>**Table 18-7** Environment Variables of the Diagnostics

| Variable | Meaning |
|---|---|
| `PIPE` | Number of the pipe to be tested |
| `RUNWM` | The tests run although an X server manages the pipe |
| `PIXDENS`, `DPOT_VAL` | Size of the pixels, and position of the digital potentiometers, as for **gfxinit**; see [Table G-6](g-files.md#tab-env) |
| `IDE_LOG` | Name of the log file |
| `IDE_DEBUG_LEVEL` | Default for the option **-D** |
| `IDE_SHORT_MSG` | If it is 1, a test that passes prints a single line |
| `IDE_GE_ID` | Default for the option **-g** |
| `IDE_REVISION`, `IDE_GE_EEPROM_ID` | Revision of the geometry board, and identification of its EEPROM, that `PIO_regs` expects |
| `IDE_NUM_RMS`, `IDE_NUM_DGS` | Number of raster memory boards and display generators, if it is not to be read from the hardware |
| `VSPAN` | Number of Fragment Generators to be used: 5, 10 or 20. **ide** divides it by 5 and uses the result in place of the number of raster memory boards |
| `GL_GRROOT` | Directory that takes the place of the root directory in the names of microcode files |
| `VENICE_NO_RESET` | The Geometry Engines are not loaded again before the tests |
| `VENICE_SKIP_DGINIT` | The display generator is not initialized before the tests |
| `VENICE_SKIP_IB_CRCS` | Checksums of the IB chips are not compared. Needed for boards with the second revision of the chip, IB2. The scripts set it if **rmib** finds such a board |
| `VENICE_PRINT_CRCS` | If the checksums of a test stream are wrong, prints the captured and the expected ones |
| `VENICE_SHOW_VOFS`, `VENICE_PRINT_TIMES` | Print the video formats that are loaded, and the time that tests take |
| `VENICE_GE_DEBUG` | A number for the Geometry Engine microcode, which **ide** sends with the command `hush_hush` before the raster memory tests |
| `VENICE_FORCE_IB1` | The IB chips are treated as chips of the first revision |
| `IDE_TIMESTAMP_INFO` | Informative messages in the log get the time, too. Error messages always have it |

### Utilities

<!-- ix rmutil; ide program: utilities; Image Engine: memory access -->
**ide** also contains commands that are not tests. They let an engineer look at the hardware and
change it. [Table 18-8](#tab-diag-utils) lists the most useful ones.

<!-- table w=126,* -->
<a id="tab-diag-utils"></a>**Table 18-8** Utilities of ide

| Command | Function |
|---|---|
| `read_regs`, `read_ucode`, `read_gefregs` | Print the registers of the host interface, compare or print the microcode in the Command Processor's memory, and print the registers of the GEFs |
| `pregs`, `wreg` | List the registers of the display generator with their names, addresses and sizes, and write one of them by its name |
| `rloc`, `wloc`, `vloc` | Read, write and verify a location on the VC bus |
| `von`, `voff`, `vrestart`, `vshutdown` | Start and stop the VOF, and start and stop the display generator during the vertical blanking interval |
| `rmstatus`, `rmenable`, `rmdisable` | Print the state of the raster memory boards, and take a single chip in or out of the scan chain tests and the comparison of checksums |
| `rmutil` | Starts a second interpreter, with the prompt `rmutil>>` |

The commands of `rmutil` include:

* `ipeek` *address imp pg rm* and `ipoke` *address imp pg rm value* read and write one word in the
  memory of an Image Engine.
* `tbus` *file* sends a test stream, `tloop` *file* repeats it, and `gencrc` *in out* sends it and
  writes a new file with the checksums.
* `rdbus 0` and `rdbus 1` drive the Readback Bus.
* `fifo` *pg_ib ta_ib pg_ta* sets the thresholds described in [“FIFO Thresholds on the Raster Memory
  Boards”](13-microcode.md#fifo-thresholds-on-the-raster-memory-boards).
* `ident` prints the board numbers that the PG and IB chips read from their pins, and `counter`
  checks the counters of the IB chips.
* `tpoke` *address ta rm value* writes to texture memory, and `dgcrc` checks the checksums of the
  XMAPs.

## Scan Chains

<!-- ix scan chain; JTAG; boundary scan; IDCODE; chip: identification codes -->
The Command Processor, the i860XP processors, the GEFs, the custom chips on the raster memory
boards, and the XMAPs and larger gate arrays on the display generator have a test port according to
the JTAG standard (IEEE 1149.1). The chips of a board form one chain. The controller of the chains
is on the geometry board (see [“Scan Chains”](03-mpg.md#scan-chains)). [Figure
18-1](#fig-diag-chains) shows the chains of a pipe with 12 Geometry Engines.

![Figure 18-1](figures/diag-chains.svg)

<a id="fig-diag-chains"></a>**Figure 18-1** Scan Chains

The chains are independent of the normal data paths, so that a board can be examined even if nothing
else works on it. The diagnostics, **gfxinit** and the kernel use them for four purposes:

* To read the identification code of each chip. The codes tell the revisions of the chips and show
  whether the chain is complete.
* To test the connections. In the state `EXTEST`, a chip drives its output pins with values from the
  chain, and the chips on the other end of the wires capture them. The test finds lines that are
  stuck at 0 or 1, and lines with a short to another line. Files with the extensions *.stuck* and
  *.short* contain the patterns for the chain, and a file with the extension *.netmap* names the
  wire and the pin of each cell, so that a message can name them. Only wires that have a pin with a
  test cell at each end can be tested. On the raster memory boards, the test for shorts covers about
  one fifth of all wires.
* To observe the pins while the board is working, for example the words that arrive at the Command
  Processor.
* To read and write registers that are not on any bus: the checksums, the FIFO thresholds of the
  raster memory boards, and the access to the processor and memory of a Geometry Engine that the GEF
  provides for tests.

[Table 18-9](#tab-diag-idcodes) lists the identification codes. The chips from Silicon Graphics have
an instruction register of 4 bits. The instruction 0 is `EXTEST`, 1 reads the code, and 2 samples
the pins. The instructions 9 and 0xA start and read the checksums. An i860XP uses 1 to sample the
pins and 2 to read the code.

<!-- table w=66,74,56,* -->
<a id="tab-diag-idcodes"></a>**Table 18-9** Chips in the Scan Chains

| Chip | Code | Boundary Cells | Remarks |
|---|---|---|---|
| **Geometry board** | | | |
| CP2 | 0x6D6D6D6D | 268 | A later revision has the code 0x7D7D7D7D |
| i860XP | 0x861B0013 | 149 | Named `UXP0` to `UXP11` |
| GEF | 0x01807057 | 224 | Later revision: 0x11807057 |
| **Raster memory board** | | | |
| PG | 0x01809057 | 156 | |
| TA | 0x0180C057 | 169 | |
| TD | 0x0180D037 | 205 | Early revision: 0x0180D057 |
| IB | 0x0180A057 | 192 | Later revision, IB2: 0x1180A057 |
| IMP | 0x0810810B | 56 | Revision 7. Revision 6 has 0x0C30C30B, and revision 6.5 has 0x1451450B, with 32 cells each |
| **Display generator** | | | |
| XMAP | 0x01808057 | 138 | |
| DI control, VIF | – | 248 | Xilinx XC4003, without a code |
| VOF | – | 344 | Xilinx XC4005, without a code |

The chain of the geometry board begins with the Command Processor. The Geometry Engines follow, each
with its processor and its GEF: first the even numbers in ascending order, then the odd numbers in
descending order. This is the order of the chips along the edge of the board.†

The scan tests are quick, and they need nothing but a working host interface. They are therefore the
first tests of every board.

### Checksums

<!-- ix checksum: chips; signature; CRC -->
The chips on the raster memory boards and the XMAPs can compute a checksum of the values on their
output pins. An XMAP also computes one of the pixels that it receives from each Image Engine. A
checksum covers every clock cycle in which the value is valid, so that a single wrong bit in a long
test changes it. For the raster memory boards, register 0x7A on the Triangle Bus starts and stops
the computation at an exact place in the stream of words. [Figure 18-2](#fig-diag-crc) shows the
paths in a Fragment Generator that have checksums, and [Table 18-10](#tab-diag-crc) lists their
names.

![Figure 18-2](figures/diag-crc.svg)

<a id="fig-diag-crc"></a>**Figure 18-2** Checksums of a Fragment Generator

<!-- table w=42,51,48,* -->
<a id="tab-diag-crc"></a>**Table 18-10** Checksums

| Chip | Name | Values | Covered Outputs |
|---|---|---|---|
| PG | `pgcrc` | 3 | Fragments to the IB chip, texture coordinates to the TA chip, and the stepper that scans the primitive |
| TA | `tacrc` | 9 | Addresses of the eight groups of texture memory, and the path to the TD chip |
| TD | `tdcrc` | 9 | Data paths of the eight groups of texture memory, and the path to the IB chip |
| IB | `ibcrc` | 16 | Paths to the 16 Image Engines |
| IB | `ibcrc_rout` | 1 | Readback Bus |
| IMP | `impcrc` | 16 | Outputs of the 16 Image Engines.† Revision 6 of the chip has no checksums |
| XMAP | `xmap` | 16 | Inputs: the pixels of each Image Engine that the chip receives. With one board, every second value is 0 |
| XMAP | `jtag` | 2 | All inputs together, and the color values to the DACs |

The first wrong checksum along the path of the data points to the defective part. If the values of a
TA chip are right and those of the TD chip are wrong, for example, then the fault is in the texture
memory, the TD chip, or the wires between them.

## Tests of the Geometry Board

<!-- ix geometry board: tests; PIO_regs test; GEF: tests; IDMA; tests; ODMA: tests -->
[Table 18-11](#tab-diag-ge) lists the tests of the geometry board in the order in which **full**
runs them on MP Bus systems. `GE_DG` is not part of the scripts. The names contain the kind of
transfer that a test uses. PIO stands for stores by the CPU, IDMA for input DMA, ODMA for output
DMA, and PB for the packet buffer of the Geometry Engines.

<!-- table w=108,51,48,* wide -->
<a id="tab-diag-ge"></a>**Table 18-11** Tests of the Geometry Board

| Test | Subtests | System | What Is Tested |
|---|---|---|---|
| `PIO_regs` | 310–317 | All | Registers of the host interface: reset, writing and reading, single bits on the utility bus, status, EEPROM |
| `JTAG_control` | 300 | All | Controller of the scan chains |
| `geconnect` | 320–324 | All | Scan chain, identification codes, stuck lines, shorts, clocks |
| `PIO_fifo_regs` | 330–331 | All | Pointers and count of the FIFO, empty and with data |
| `PIO_fifo_scan` | 350–351 | MP Bus | Commands and data of the FIFO, observed at the pins of the Command Processor |
| `CP_ucode_scan` | 360–361 | All | Microcode memory: data lines and address lines |
| `PB_scan` | 390 | All | Diagnostic registers of the GEF: written by the processor, and read over the scan chain |
| `PB_PIO` | 400–404 | All | First program in the Geometry Engines, registers and data of the packet buffer |
| `PB_dram_PIO` | 410–413 | All | Memory of the Geometry Engines: data lines, address lines, all bits, access to bytes |
| `PIO_PIO` | 420–421 | All | Data from the host to the Geometry Engines and back by single words |
| `three_way_PIO` | 430–436 | MP Bus | Three-way transfers with all alignments, to both pipes |
| `ODMA_swap`, `ODMA` | 440, 450–458 | All | Output DMA: data lines, flush, count, offsets, page table, order of bytes, largest transfer |
| `GEF_scan` | 460–464 | All | Test registers of the GEF: reading, writing, commands, data, addresses |
| `GEF_PIO` | 470–476 | All | Output control of the GEF: passing on and holding the bus, diversion, end of packet; the processor's cache |
| `GEF_conv_ODMA` | 480 | All | Number conversions of the GEF |
| `GEF_ODMA` | 490–499 | All | Pixel registers of the packet buffer, the FIFOs of the GEF, diverted output, order of the output of several GEFs |
| `three_way_ODMA` | 500–502 | MP Bus | Three-way transfers with all lengths and offsets, at full speed, and during context switches |
| `GE_intr` | 510–514 | All | Interrupts: from a GEF, FIFO marks, FIFO overflow, output DMA overflow, input DMA, and on Onyx errors of the FCG |
| `IDMA_ODMA` | 520–528 | All | Input DMA: offsets, chains of transfers, interrupts, largest transfer |
| `IDMA_PIO` | 530 | All | Input DMA at full speed |
| `MP_stress` | 540 | MP Bus | Random mixture of all kinds of transfer |
| `MPG1_func` | 550–553 | MP Bus | Packer and converter of the MPG, commands from a GEF to the Command Processor |
| `FCG_func` | 550, 551, 553 | Onyx | The same for the FCG |
| `CP2_func` | 560–581 | All | Command Processor: number formats, clamping, branches, counters, flags, shadow RAM, unpacking of pixels |
| `I860_func` | 590–592 | All | Instructions of the i860XP, data cache, instruction cache |
| `GE_DG` | 600–601 | All | Retrace interrupt, writes of a Geometry Engine to the VC bus |

Most tests check the data at the host. A Geometry Engine can answer in two ways. With output DMA, it
sends any amount of data, but the test then also relies on the output DMA. Many tests therefore use
a simpler way: the Geometry Engine stores a single word in the register `ODMA_COUNT` of the host
interface, and the host reads the register until the word arrives.

The first tests of the Geometry Engines and their memory, and the test of the processor, use small
programs of their own, which **ide** loads before the test. The other tests load the diagnostic
microcode of the Command Processor and the graphics microcode of the Geometry Engines. [“Diagnostic
Microcode and Commands”](#diagnostic-microcode-and-commands) lists these programs.

## Tests of the Raster Memory Boards

<!-- ix raster memory board: tests; rmconnect test; rmtbus test; rmtexmem test; terminator; syscon
     test -->
[Table 18-12](#tab-diag-rm) lists the tests of the raster memory boards.

<!-- table w=69,54,* -->
<a id="tab-diag-rm"></a>**Table 18-12** Tests of the Raster Memory Boards

| Test | Subtests | What Is Tested |
|---|---|---|
| `rmreset` | 100 | Loads the diagnostic microcode and resets the boards |
| `rmconfig` | 101 | Number of the boards |
| `rmconnect` | 102–109 | Scan chain, identification codes, stuck lines, shorts, ready signals between the chips, board numbers, clocks, idle state |
| `rmreadback` | 111 | Path from the Image Engines through the IB chips to the geometry board, without the frame buffer memory |
| `syscon` | 119–121 | Lines of the Triangle Bus, of the Readback Bus, and of the video bus to the display generator. The last subtest does not support four boards |
| `rmtbus` | 110 | About 90 test streams with checksums |
| `rmimp` | 115 | Test streams that also read pixels back |
| `rmimpmem` | 112–114 | Frame buffer memory: data lines, address lines, all cells |
| `rmtexmem` | 116–118 | Texture memory: data lines, address lines, all cells |

The command `rmtest` runs all of these tests. For `rmreadback`, the Image Engines run a special
program that sends the contents of a register instead of a pixel, so that an error cannot come from
the memory.

`rmconfig` reads two codes from the display generator. One tells which boards are present, and the
other in which slots the bus is terminated. [Table 18-13](#tab-diag-rmconfig) lists the valid
combinations. Every other combination is an error: a board is missing, is in the wrong slot, or
lacks its terminator.

<!-- table w=66,72,* -->
<a id="tab-diag-rmconfig"></a>**Table 18-13** Codes of the Raster Memory Board Configuration

| Presence | Termination | Configuration |
|---|---|---|
| 0xE | 0xE | One board |
| 0xC | 0xE | Two boards |
| 0x0 | 0xE | Four boards |
| 0xB | 0xB | One board on a test fixture for display generators |
| 0x3 | 0x7 | Two boards on a test fixture for display generators |

The messages of the memory tests name the part that failed. A message of `rmimpmem` contains the
board, the Fragment Generator (`A` through `E`) and the Image Engine (`0` through `F`). A message of
`rmtexmem` contains the board, the Fragment Generator, the bank and the memory chip.

### Test Streams

<!-- ix test stream; .gef files; tbus_archive directory -->
The tests `rmtbus` and `rmimp` do not use Geometry Engine microcode to draw. They send streams of
Triangle Bus words that were recorded in simulations.† The streams are text files with the extension
*.gef*. A line contains a register address and the 48 bits of data as hexadecimal numbers. This
example clears the lowest eight rows of the screen to black:

```
7a 000000000001
# start CRC
7f 800800000000
7f 800900000000
7f 419000000000
7f 419100000000
7f 419300000007
7f 419400000004
7a 000000000000
# extract CRC
# pgcrc_0_0  00000000000000 000000000 000000000000
...
# end CRC
```

Lines that begin with a number sign are comments, or commands to the program. [Table
18-14](#tab-diag-stream) lists the commands.

<!-- table w=126,* -->
<a id="tab-diag-stream"></a>**Table 18-14** Commands in a Test Stream

| Command | Function |
|---|---|
| `# load_vof` *file* | Loads a video format, for example *dg2/vof/640x480_60.u* |
| `# pix_config` *width height size tiles* | Sets the size of the screen, the pixel size and the number of tiles in a row |
| `# clear` | Clears the frame buffer |
| `# start CRC` | Clears the checksums over the scan chains and prepares the chips to compute them |
| `# extract CRC`, `# stop CRC` | Reads the checksums over the scan chains, and compares them with the values in the lines that follow |
| `# read` *x0 x1 y0 y1 mask mask* | Reads a rectangle back. The masks select the words of a pixel.† The lines that follow contain the expected checksums |
| `# DG CRC` | The lines that follow contain the expected checksums of the display generator |
| `# pgcrc_`*r*`_`*c* *values* | Expected checksums of the PG chip in column *c* of board *r*. The other chips have lines of the same form |
| `# jtag` *n* *values*, `# xmap` *n* *values* | Expected checksums of XMAP *n* |
| `# end CRC` | Ends the list of expected values |

There are separate sets of streams for one, two and four boards, because the division of the pixels
depends on the number of boards. Boards with an early revision of the TD chip need different lists
of streams.

## Tests of the Display Generator

<!-- ix display generator: tests; dg_mem test; dg_xilinx test; dg_connect test -->
[Table 18-15](#tab-diag-dg) lists the tests of the display generator. Their subtests are numbered
from 10 in each test. All of them access the board over the VC bus, so that the geometry board must
work.

<!-- table w=69,45,* -->
<a id="tab-diag-dg"></a>**Table 18-15** Tests of the Display Generator

| Test | Subtests | What Is Tested |
|---|---|---|
| `dg_init` | 10 | Loads the gate arrays and the video format of the EEPROM. Resets the raster memory boards and the XMAPs, so that their FIFOs for the display start together |
| `dg_connect` | 10–14 | Scan chain, identification codes, stuck lines, shorts, clocks |
| `dg_fma` | 10 | Address lines of the VC bus controller's SRAM |
| `dg_mem` | 11–17 | All memories: SRAM of the VC bus controller, cursor glyphs, DACs, display ID tables, color maps and control SRAM of the XMAPs, table of the encoder |
| `dg_regs` | 10–11 | Registers, with single bits set and cleared |
| `dg_list` | 10–15 | Display lists for the vertical and the horizontal blanking interval: the number of calls and of words, the loading of the VDRC's table, cursor glyphs and color maps, and the FIFO of the HLIST |
| `dg_cursor` | 10–12 | Loading, showing and moving the cursor |
| `dg_xilinx` | 11–17 | Loading of one gate array, which the argument names: `vdrc`, `vof`, `dicntrl`, `vif` or `vfc`. Without an argument, as in the scripts, only the VDRC is loaded |
| `dg_xmapmem` | 10–11 | Memories of the XMAPs, with more patterns than in `dg_mem` |
| `dg_xmapcrc` | 11 | Checksums of the XMAPs for known pictures. The pictures use multisampling, stencil planes and the accumulation buffer, so that the test also finds defective Image Engines |
| `dg_xmapdata` | 10 | Path from the XMAPs to the DACs, each bit alone. The test registers of the DACs return the value after the gamma table |
| `dg_promcheck` | 10 | Contents of the EEPROM |

Four more tests are not part of the scripts for normal use. `dg_cal` moves the digital
potentiometers of red, green and blue up and down through all their steps, so that an engineer can
measure the outputs. `dg_grab` and `dg_grabsync` capture the signals of the board with its own
analog-to-digital converter: the reference voltage, the colors, the luminance and the composite
signal, and the sync pulses. They need no external source. `dg_EEPROM` tests all cells of the
EEPROM.

> **Caution:** `dg_EEPROM` destroys the video format in the EEPROM. After the test, store a format
> again with **setmon -x**. An EEPROM can be written only a limited number of times. Do not run this
> test repeatedly.

<!-- ix calibration: display generator; test pattern: ramp -->
`dg_xmapdata` reads the test registers of the DACs, which hold the digital value after the gamma
table. The test can therefore check the way of a color up to the converter without an operator. The
analog part is tested by `dg_grab`, which uses the analog-to-digital converter of the board.

## Comparing Images

<!-- ix image comparison; ccomploop script; gold directory; newtoy program -->
The last kind of test runs the complete graphics system: libraries, kernel, microcode, and all
boards. A program draws a picture, the picture is read back from the frame buffer, and its checksums
are compared with those of a reference image. Because RealityEngine computes every pixel in the same
way each time, a correct system reproduces the picture exactly. [Table 18-16](#tab-diag-images)
lists the comparisons that **ccomploop** makes. Each needs a window of the full screen and lasts
about half a minute.†

<!-- table w=54,* -->
<a id="tab-diag-images"></a>**Table 18-16** Image Comparisons of ccomploop

| Name | Picture |
|---|---|
| `ge` | A model of an airplane that is clipped at the edge of the window |
| `ppep` | The airplane as antialiased lines, and as polygons |
| `ras` | Two martini glasses that intersect |
| `spin` | The company's logo, rotated |
| `fly` | A frame of the flight simulation program |
| `shad` | A knot and its shadow on a plane, computed with a depth texture |

> **Note:** The comparison `ppep` is less stable than the others. If it is the only one that fails,
> repeat it several times before you replace a board.

To run each comparison ten times, give this command:

```
# /usr/diags/RE/scripts/ccomploop -n 10
```

The option **-n** starts to count from zero, and **-c** continues the count of an earlier run. The
results for each pipe are in the directory */usr/tmp/ovendir*.

The reference images depend on the number of raster memory boards, because the pixel size and with
it the number of samples differ. The directory *gold* has files with the suffixes *ven1*, *ven2* and
*ven4*. If a system has been changed on purpose, **makegold** makes new references from a system
that is known to be good.

### Checksums of an Image

<!-- ix checksum: image; grabfb program; fbtool program; spansum program; Image Engine: finding a
     defective one -->
Three programs in */usr/diags/bin*, which work with all graphics systems, do the comparison:

1. **grabfb** runs the program that draws the picture. It then reads the frame buffer and stores the
   contents in a file.
2. **spansum** calls **fbtool** to draw the stored picture. It then reads the frame buffer again and
   computes one checksum for each Image Engine.

The checksums must be the same as those in the directory *gold*. The checksum of an Image Engine is
the sum, modulo 2³², of its pixels in the rows 448 through 575, which is the middle eighth of the
screen. 22 bits of a pixel are used: the upper four bits of red, all bits of green and blue, and the
lower two bits of alpha.

The pixels of the screen are divided over the Image Engines in a fixed pattern (see
[“Tiles”](10-image.md#tiles)). Wrong checksums therefore point to the defective part:†

* If a single checksum is wrong, the cause is an Image Engine, its memory or its wires.
* If all 16 checksums of a Fragment Generator are wrong, the cause is in that Fragment Generator.
* If checksums of all raster memory boards are wrong, the cause is on the geometry board or in the
  software.

When a comparison fails, the script lists the wrong checksums by board, span and Image Engine. It
keeps the picture and the checksums in */usr/tmp*. For the comparison `ge` on pipe 0, their names
are *fbge0.bad* and *ge0.bad*. To see where the picture differs from the reference image, give this
command:

```
# /usr/diags/bin/fbtool -c /usr/diags/RE/gold/fbge.ven1,/usr/tmp/fbge0.bad
```

**fbtool** marks the pixels that differ. The left mouse button shows the second picture, the middle
button shows the marks, and the Esc key ends the program.

### Images of newtoy

<!-- ix newtoy program: parameters; CRC_ directories -->
**newtoy** covers more functions than the demonstration programs. Each file in the directory *param*
describes one picture: the position of the viewer, the model, the number of passes, and the texture,
blending, fog and other modes. Some models consist of triangles with random vertices and colors,
whose sequence is always the same. The program draws the picture, reads it back, and compares its
checksum with the one in the file of the same name in the directory *gold/CRC_1*, *CRC_2* or
*CRC_4*. Next to this file, the directory has the picture itself (*.img*).

> **Note:** A difference of a single bit in one pixel is reported as an error. If the image
> comparisons fail and all other tests pass, first make sure that the system runs with the microcode
> and the libraries that belong to the reference images.

## Diagnostic Microcode and Commands

<!-- ix diagnostics: microcode; cpdiags.u file; ge_simtst.u file; privileged commands: diagnostics
     -->
The tests of the geometry board use special microcode for the Command Processor, *cpdiags.u* on MP
Bus systems and *fcg_cpdiags.u* on Onyx systems, together with a program for the Geometry Engines.
[Table 18-17](#tab-diag-ucode) lists these programs.

<!-- table w=93,* -->
<a id="tab-diag-ucode"></a>**Table 18-17** Geometry Engine Programs of the Diagnostics

| File | Used For |
|---|---|
| *ge_ping_mpg.u* | Sends a word to the host interface. The tests of IRIX 6.2 do not load it |
| *ge_ping_gef.u* | Reads and writes registers of the GEF |
| *ge_pbregs.u* | Registers of the packet buffer |
| *ge_dram_data.u*, *ge_dram_addr.u*, *ge_dram_bits.u*, *ge_dram_bytes.u* | Dynamic memory |
| *ge_dcache.u*, *ge_icache.u* | Caches of the processor |
| *ge_simtst.u* | Sequence of instructions with known results |
| *ge.u*, *fcg_ge.u* | All other tests |

The graphics microcode contains a few commands for tests, too. They are privileged commands with the
numbers `p.hi 21` through `p.hi 32`. [Table 18-18](#tab-diag-commands) lists them.

<!-- table w=60,99,* -->
<a id="tab-diag-commands"></a>**Table 18-18** Diagnostic Commands

| Number | Name | Function |
|---|---|---|
| `p.hi 21`, `22` | `tbus_in`, `tbus_out` | Send words to the Triangle Bus, and divert the output for the Triangle Bus to the host† |
| `p.hi 23` | `geincr` | Goes on to the next Geometry Engine |
| `p.hi 24` | `loop` | Puts the Command Processor in an endless loop, which only a reset can end† |
| `p.hi 25` | `geptr_ctl` | Sets the register that controls the rotation of the Geometry Engines† |
| `p.hi 26` | `load_pb` | Loads the packet buffer |
| `p.hi 27` | `passdata` | Passes packets of 31 data words to the Geometry Engines without end, until a privileged command interrupts it. A counter of the Command Processor counts the words |
| `p.hi 28`, `29` | `passdatan`, `passdataw` | Pass a counted number of data words to the Geometry Engines, `passdataw` into every second slot |
| `p.hi 2A`, `2B` | `passcmd`, `passallcmd` | End a packet with any Geometry Engine command, for one or for all Geometry Engines |
| `p.hi 2C`–`2E` | `passdefpixcmd`, `passpixcnt`, `passdefcmd` | Set the default pixel command, the pixel count and the default command of the GEF |
| `p.hi 2F` | `passcntr0` | Passes the value of a counter of the Command Processor |
| `p.hi 30` | `intr_idma` | Takes data without end, to test the interruption of an input DMA† |
| `p.hi 32` | `indir` | Passes a complete packet: up to 31 data words and any Geometry Engine command |

These commands are available only through the privileged page of the FIFO. On MP Bus systems, the
kernel maps this page for every graphics process of the superuser; on Onyx systems, only for a
process that has identified itself as a diagnostic program.
