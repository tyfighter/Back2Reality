# Appendix H. Error Messages

<!-- ix error messages; messages: list of all; SYSLOG file; console -->
This appendix lists the messages of the software that starts and operates RealityEngine graphics,
and tells what to do about them. It contains these sections:

* [“Where Messages Appear”](#where-messages-appear)
* [“Messages of the Kernel Driver”](#messages-of-the-kernel-driver)
* [“The Post-Mortem Report”](#the-post-mortem-report)
* [“Messages of the Geometry Engines”](#messages-of-the-geometry-engines)
* [“Messages of gfxinit”](#messages-of-gfxinit)
* [“Messages of the PROM”](#messages-of-the-prom)
* [“Messages of the Libraries”](#messages-of-the-libraries)

The letter *n* in a message stands for a decimal number, and the letter *x* for a hexadecimal
number. The diagnostic programs, which print the names of the parts that failed, are described in
[Chapter 18, “Diagnostics”](18-diagnostics.md).

## Where Messages Appear

The kernel driver writes its messages to the console and to the system log, */var/adm/SYSLOG*. Most
messages that concern one pipe begin with `RE pipe` and the number of the pipe. The program
**gfxinit** runs before the X server starts. Its messages about the microcode, the files, and the
requests to the kernel appear in the system log, too. Those about the gate arrays, the video format,
and the EEPROM of the display generator go only to its standard output and standard error output. To
see them, run **gfxinit** from a terminal. The PROM writes to the serial console if the graphics
cannot be used. The messages of the libraries go to the standard error output of the program that
uses them.

A message in the system log that is followed by the death of the X server usually belongs to one
event: when the driver gives up a pipe, it prints the reason, then a report on the state of the
hardware, and stops all programs that use the pipe. The first message is the important one.

## Messages of the Kernel Driver

### While the System Starts

**`RE pipe n at slot x adapter x found`**<br>
**`RE pipe n MP slot n addr x: found (rev. x)`**<br>
*Explanation:* The driver has found a graphics pipe, in the first form on an Onyx system, in the
second one on a system with an MP Bus. This is not an error. The message appears only if the kernel
variable `showconfig` is set.

**`RE pipe n: connected to Fchip rev 1 (F1)`**<br>
**`the IO board driving this RE pipe is OUT OF REV and will not work reliably... call for
service`**<br>
*Explanation:* The F chip that connects the pipe to the I/O board is of the first revision, which
has errors in its DMA logic.†<br>
*Solution:* Replace the board that carries the F chip.

**`RE pipe n: illegal RM4 board count (mask x) defaulting to 1`**<br>
*Explanation:* The presence signals of the raster memory boards, which the driver reads from the
display generator, do not belong to one, two, or four boards. The driver goes on with one board, and
part of the picture is missing.<br>
*Solution:* Check that the raster memory boards are seated, and that they are in the right slots;
see [Chapter 2, “Boards and Configurations”](02-boards.md).

**`RE pipe n: illegal RM4 board termination (mask x)`**<br>
**`RE pipe n: illegal RM4 termination (mask x)`**<br>
*Explanation:* The signals that show the termination of the Triangle Bus are not as expected for the
number of boards.<br>
*Solution:* Check the slots of the raster memory boards, and the terminators on systems that use
them.

**`RE pipe n: ILLEGAL VTX configuration, too many RM boards.`**<br>
*Explanation:* The geometry board has six Geometry Engines, as in VTX graphics, but there is more
than one raster memory board.<br>
*Solution:* Remove the additional boards, or replace the geometry board.

**`You have an IP21 version of code in your GE10 board.`**<br>
**`It should be reflashed with an IP19 GE10prom.u even if you have an IP21.`**<br>
*Explanation:* The memory of the GE10 board contains the version of the PROM code for the R8000
processor. The PROM of every Onyx system expects the other version.†<br>
*Solution:* Write the file *GE10prom.u* of the REV directory into the board with **flashprom**.

**`RE pipe n: can't read dg2 eeprom`**<br>
*Explanation:* The driver has found a Multi-Channel Option and wants to take its settings from the
memory on the display generator that holds the configuration of the pipe. The contents of this
memory are not valid: the identification, the revision, the size, or the checksum is wrong.<br>
*Solution:* Run **setmon** with the options **`-x`** and **`-S`** and the name of the format.

**`RE pipe n: DG eeprom contents obsolete; run setmon -x to fix.`**<br>
*Explanation:* The configuration was written by an older release of the software, and lacks
information that this release needs.<br>
*Solution:* Run **setmon** with the option **`-x`** and the name of the video format.

**`RE pipe n: ERROR in write to DG2 eeprom: wrote x, read x`**<br>
**`RE pipe n: ERROR, DG2 eeprom size = n bytes, write requested n bytes.`**<br>
*Explanation:* A byte could not be written into the configuration memory after 10,000 attempts, or a
program tried to write more than the memory holds.<br>
*Solution:* Repeat the **setmon** command. If the message comes again, replace the DG2 board.

**`RealityEngine eeprom VOF too big, using backup VOF`**<br>
**`RealityEngine eeprom invalid, using backup VOF`**<br>
*Explanation:* The kernel starts the textport, but cannot use the video format that is stored on the
display generator. It needs more raster memory boards than there are, or its checksum is wrong. The
kernel uses the format that is stored on the geometry board.<br>
*Solution:* Store a format that fits the pipe with **setmon -x**.

**`Textport initialization failed during CP initialization`**<br>
**`Textport initialization failed during GE initialization`**<br>
**`Warning: graphics textport initialization failed`**<br>
*Explanation:* In the first two cases, the pipe did not take the microcode for the textport out of
the FIFO within ten seconds. In the last case, it does not answer although everything is loaded. The
kernel uses the serial console.<br>
*Solution:* Run the diagnostics of the geometry board.

**`bad RE prom id x`**<br>
*Explanation:* The memory of the geometry board does not contain the code and microcode that the
PROM and the kernel need.<br>
*Solution:* Write it again with **flashprom**; see [Chapter 13, “Microcode Images and
Initialization”](13-microcode.md).

**`DG test config detected, using di_cntrl_testconfig xilinx`**<br>
*Explanation:* The presence signals of the raster memory boards have a code of the test fixture for
display generators. The driver loads another gate array into the DI controller.<br>
*Solution:* If there is no fixture, check that the raster memory boards are seated, and that they
are in the right slots.

### While the Graphics Run

<!-- ix FIFO timeout message; swapbuffer timeout message; timeout: messages; dead pipe: messages -->
**`RE pipe n: FIFO timeout`**<br>
*Explanation:* The FIFO was filled above its high-water mark, and 60 seconds later it had not been
emptied to the low-water mark. The pipe has stopped taking commands. Later releases also print the
number of words in the FIFO. The post-mortem report follows.<br>
*Solution:* If it happens with one program only, look for an error in the use of the GL, such as a
command that is stored by two processes at the same time. Otherwise, run the diagnostics.

**`RE pipe n: swapbuffer timeout`**<br>
**`RE pipe n: mgr swapbuffer timeout`**<br>
**`RE pipe n: gsync timeout`**<br>
*Explanation:* A program waited 60 seconds for a buffer swap or a vertical retrace. Either the
commands before the swap were never completed, or the display generator does not send
interrupts.<br>
*Solution:* Check the display. If there is no picture, the display generator or its video format is
at fault.

**`VENICEschedmgrswapbuf: DID n WID x already swapping buffers`**<br>
*Explanation:* The X server has requested a buffer swap for a window whose last swap is not
complete. The request fails (IRIX 6.4 and later).

**`RE pipe n: lightweight deactivation timed out`**<br>
**`RE pipe n: heavyweight operation timed out`**<br>
**`RE pipe n: IDMA timed out`**<br>
**`RE pipe n: pickfeed operation timed out`**<br>
**`RE pipe n: vcstage change timed out`**<br>
**`RE pipe n: intr diagnostic timed out`**<br>
**`RE pipe n: gemem store timed out`**<br>
*Explanation:* The driver sent the pipe a command, and the pipe did not confirm it within 60
seconds, or 15 seconds for `vcstage change` in IRIX 6.2 and later. After the first five messages,
the driver gives the pipe up, and the post-mortem report follows. The last two only inform. [Table
16-9](16-driver.md#tab-drv-timers) tells which operation belongs to each message.<br>
*Solution:* As for `FIFO timeout`.

**`RE pipe n: FIFO timeout in kernel mode`**<br>
*Explanation:* The driver itself waited for room in the FIFO, for example during a context switch,
and did not get it.<br>
*Solution:* As for `FIFO timeout`.

**`RE pipe n: FIFO overflowed!`**<br>
*Explanation:* A word was stored while the FIFO was full, and was lost. On Onyx systems, the message
comes a few words earlier, at the very high-water mark.† Normally the high-water interrupt prevents
this. The message means that a processor did not take the interrupt in time, or that a program
stored data after the interrupt had been turned off. The driver gives the pipe up, and the
post-mortem report follows.<br>
*Solution:* Look for a device driver that keeps interrupts disabled for a long time.

**`RE pipe n: previous activation still in upper FIFO x n`**<br>
**`RE pipe n: board manager upper FIFO won't empty x n`**<br>
*Explanation:* Before the driver takes the pipe away from a program, it waits until the words of the
last switch, or those of the board manager, have left the FIFO. They did not leave it after 5
million attempts, the second number in the message. The driver continues.<br>
*Solution:* None, unless a message about a timeout follows.

**`RE pipe n: FCG error encountered x (PARITY|IDMA_RANGE)`**<br>
*Explanation:* A word arrived with wrong parity on the interface to the F chip (`PARITY`), or an
input DMA left the range of addresses that the kernel had set for it (`IDMA_RANGE`).<br>
*Solution:* An input DMA fails if a program passes a wrong address. After a parity error, check the
seating of the GE10 board and of the board with the F chip.

**`RE pipe n: ODMA overflowed!`**<br>
*Explanation:* The Geometry Engines tried to write more data into memory than the driver had allowed
for the operation. The words beyond the limit were not written.<br>
*Solution:* Report the message with the name of the program.

**`RE pipe n: unknown reason for GEF interrupt (x)`**<br>
**`RE pipe n: unknown fifo related interrupt (vector=x)`**<br>
*Explanation:* An interrupt came with a code that the driver does not know. Either a message in
memory was damaged, or the microcode and the kernel belong to different releases.<br>
*Solution:* Install the graphics software of the release again.

**`RE pipe n: UNKNOWN ioctl (n)`**<br>
*Explanation:* A program used a request that this driver does not have. Libraries and kernel belong
to different releases.<br>
*Solution:* As above.

**`RE pipe n: setting Global Underlay (for backwards compatibility).`**<br>
*Explanation:* A program of an older release has switched on the underlay for the whole screen with
`VENICE_LOAD_IE_CONFIG_LO` and an argument in the old form. This is not an error.

**`RE pipe n: setting dgskip (will force 2 runs of gfxinit).`**<br>
*Explanation:* A program has used the request `VENICE_DGSKIP`. The next run of **gfxinit** leaves
the display generator as it is. This is not an error.

**`GFX_ATTACH: v_initphys failed (...)`**<br>
*Explanation:* The kernel could not enter the pages of the pipe into the address space of a process
(IRIX 5.3 through 6.1).<br>
*Solution:* Check the amount of free memory.

**`texture DMA failed, base x, len n`**<br>
*Explanation:* The driver could not transfer the image of a texture, because its address is not
valid.<br>
*Solution:* Correct the program.

**`subtexload ioctl: Changing page sizes NOT allowed`**<br>
*Explanation:* A program replaced parts of a texture with **subtexload()**, and the parts did not
all have the same size. The driver does not keep the part, so the change is lost when the texture
has to be loaded again.<br>
*Solution:* Use parts of one size in each texture.

**`ERROR:venice_start_pickfeed failed with code x`**<br>
**`ERROR:venice_finish_pickfeed failed with code x`**<br>
*Explanation:* When the pipe converts the image of a texture to the format of texture memory, the
driver opens a feedback buffer for the result in the memory of the program. The buffer could not be
opened or closed. The code is an error number of the operating system, as a hexadecimal number.

### Messages about the Multi-Channel Option

<!-- ix MCO: messages; Multi-Channel Option: messages -->
**`MCO: Using MCO on pipe n - address x, VME adapter n`**<br>
*Explanation:* The driver has found the board of the Multi-Channel Option. This is not an error.

**`MCO: invalid VME adapter number x (IO slot n)`**<br>
*Explanation:* The I/O board that drives the pipe has no VMEbus, so the pipe cannot have a
Multi-Channel Option. This is not an error if the system has none.

**`MCO: can't map VME adapter number x (IO slot n, adapter n)`**<br>
**`MCO: unable to read signature from x (bad read from MCO eeprom)`**<br>
*Explanation:* When the system starts, the driver looks for an MCO board at 16 fixed addresses on
the VMEbus, 0x800000, 0x810000, 0x900000, 0x910000, and so on through 0xF10000. In the first case,
it cannot reach the bus. In the second case, something answers at the address, but not with the
signature of an MCO board.<br>
*Solution:* If the system has an MCO board, set its address switches to one of these addresses, and
check that no other VMEbus board uses it.

**`MCO: board on pipe n found at x, VME adapter n, but not properly connected to graphics via DVI
cable`**<br>
*Explanation:* The driver writes a series of values to the MCO board and reads them back through the
display generator. The values differ.<br>
*Solution:* Check the cable between the two boards.

## The Post-Mortem Report

<!-- ix post-mortem report; ready lines: in the post-mortem report; scan chain: post-mortem report;
     pm.o module -->
When the driver declares a pipe dead, it samples the pins of the chips on the geometry board and the
raster memory boards through the scan chains, and prints them. The report shows which chip waits for
which other one. It has this form:

<!-- wide -->
```
FIFO Count == 0xxxx
pipe#n: RM count == n  GE count == n
     TP AP IA I0 I1 I2 I3 I4 I5 I6 I7 I8 I9 Ia Ib Ic Id Ie If O0 O1 O2 O3
expd 00 1f 1f 1f 1f 1f 1f 1f 1f 1f 1f 1f 1f 1f 1f 1f 1f 1f 1f
RM0: xx xx xx xx xx xx xx xx xx xx xx xx xx xx xx xx xx xx xx xx xx xx xx
CP: HOST*: DATA=0xxxxxxxxx WE_L=n TAG=n  GERDY_L=nnnnnnnnnnnn RMRDY=nnnn  GPISRC WE_L=n  ACT_L=n
GEF[0..n]: GERDY_L=nnnnnnnn GRANTIN_L=nnnnnnnn CPREQ_L=nnnnnnnn
GE0 xxxxxxxx    xxxxxxxx    xxxx  GEOWN PB_HOLD GE_HOLD BRDY_OUT INT_OUT DV_FM_JTAG DV_TO_JTAG
```

The second line of IRIX 5.3 contains only the number of the pipe. There is one line `RM` for each
raster memory board, and one line `GE` for each Geometry Engine. If the number of Geometry Engines
is not 6, 8, or 12, the report of IRIX 6 contains the line `Unknown GE count. Assuming 6 ge's.` The
line `expd` contains the values that an idle pipe shows in the lines below it. [Table
H-1](#tab-pm-report) explains the items.

<!-- table w=92,150,* wide tight -->
<a id="tab-pm-report"></a>**Table H-1** Items of the Post-Mortem Report

| Item | Signal | Meaning |
|---|---|---|
| `FIFO Count` | | Words in the FIFO of the MPG or FCG |
| **Lines `RM`, one bit for each Fragment Generator, with column A as bit 0** | | |
| `TP` | `TBUSREQ`, input of PG | 1: a word waits on the Triangle Bus for this Fragment Generator |
| `AP` | `TAPGRDY`, input of PG | 0: the TA chip or the IB chip holds up the PG chip |
| `IA` | `IBTARDY`, input of TA | 0: the IB chip holds up the TA chip |
| `I0`–`If` | `IMP0RDY`–`IMPFRDY`, inputs of IB | 0: this Image Engine does not take more fragments |
| `O0`–`O3` | `IMPOE`, input of each IMP chip | The chip drives the Readback Bus |
| **Line `CP`** | | |
| `DATA`, `WE_L`, `TAG` | `HOSTDATA`, `HOSTWE_L`, `HOSTTAG` | Word that the host interface offers to the Command Processor. `WE_L` = 0: the word is valid; `TAG` = 1: it is a command |
| `GERDY_L` | `GERDY_L[11:0]` | 0: the Geometry Engine can take a packet. The first digit belongs to Geometry Engine 11, the last one to Geometry Engine 0 |
| `RMRDY` | `RMRDY[3:0]` | Ready lines of the raster memory boards on the Readback Bus, board 3 first |
| `GPISRC WE_L`, `ACT_L` | `GPISRCWE_L`, `GPISRCACT_L` | Interface for a video option board† |
| **Line `GEF`, one digit for each Geometry Engine, beginning with Geometry Engine 0** | | |
| `GERDY_L` | `GERDY_L` | 0: the output chip has an empty packet for the Command Processor |
| `GRANTIN_L` | `GRANTIN_L` | 0: the chip has the grant for the Triangle Bus |
| `CPREQ_L` | `CPREQ_L` | 0: the chip has a word for the Command Processor or the host interface† |
| **Lines `GE`** | | |
| Three numbers | | The diagnostic address, data, and command registers of the output chip, `GEF_DGADR`, `GEF_DGDATA`, and `GEF_DGCMD`† |
| Names | | The bits of `GEF_DGCMD` that are 1: owner of the interface, holds on the packet buffer and the processor, handshake signals† |

The report can be read from the end of the pipe to its beginning. If a bit in one of the columns
`I0` to `If` is 0, an Image Engine is stuck, and the values left of it are consequences. If these
columns are as expected but `AP` is 0, the fault is in the texture chips or the texture memory. If
all raster memory boards look idle, the Command Processor waits either for a Geometry Engine whose
`GERDY_L` is 1 or for the host interface.

## Messages of the Geometry Engines

<!-- ix Geometry Engine: messages; PRINTF message; privilege violation: message -->
The microcode of the Geometry Engines can print messages. It writes the text, which begins with the
number of the engine, into a buffer of the kernel, which adds the number of the pipe; see [Chapter
15, “Graphics Contexts, Feedback, and Queries”](15-contexts.md). Several engines often report the
same event, one after another. [Table H-2](#tab-ge-messages) lists the messages that can occur
during normal operation.

<!-- table w=212,* wide tight -->
<a id="tab-ge-messages"></a>**Table H-2** Messages of the Geometry Engines

| Message | Explanation |
|---|---|
| `Bad CP command encountered (OS: x,xx, RSS: x, SPC: x)` | The Command Processor took a command from the FIFO that has no handler. The numbers are its registers `STATE`, `RESTART`, and `PC`.† The library and the microcode belong to different releases, a program stored a wrong word, or several processes or a signal handler draw into one pipe at the same time. The microcode of IRIX 5.2 through 6.1 prints a list of possible causes after this message and the next two |
| `Bad CP command order (OS: x,xx, RSS: x, SPC: x)` | A command came in a state in which it is not allowed, for example the beginning of a primitive inside another one, or an end without a beginning |
| `CP privilege violation (cmd: x, OS: x,xx, RSS: x, SPC: x)` | A store with the number of a kernel command went to the lower half of the privileged FIFO page, the region `p.lo`. `cmd` is the number of the kernel's command |
| `GE(n) Fault` | The processor of the Geometry Engine took a trap that the microcode does not handle. The next line contains its registers: the address of the instruction (`fir`), the floating-point and processor status (`fsr`, `psr`, `epsr`), and the bus address (`bear`) |
| `Major disaster mycount=x kcount=x key x!` | The Geometry Engine and the kernel disagree about the number of pages of the heap that are to be loaded or stored |
| `invalid page op x`, `invalid pagekey x`, `invalid pageop x` | A list of pages from the kernel contains a wrong entry |
| `Reality GE running...(s s SS=x HS=x)` | One engine prints this line each time the pipe is initialized: the microcode runs. This is not an error |
| `GEcount not valid: x` | The initialization command contains a number of Geometry Engines that does not exist |
| `Surfstrip no longer exists!` | A program sent a strip of an evaluated surface that the microcode has given up† |
| `GEs: output format not supported.` | A pixel transfer asked for a format that the microcode does not have |
| `Build_texload: Unknown n DstTexelFormat`, `set s values,unknown DstTexelFormat n`, `set_addr_values, unknown Filter n`, and similar | A texture has a format of texels or a filter that the microcode does not know. The library and the microcode belong to different releases |
| `Error, overflowed texload processing list` | The operations for a texture do not fit into the list that the microcode prepares |
| `error, gpi_tex does not do BICUBIC!`, `error, fast64x64_abgr does not do BICUBIC!` | A texture with the bicubic filter was loaded with a command that cannot store it |
| `x_activate: XFgMode = x unsupported!`, `x_activate: XBgMode = x unsupported!` | The X server selected a mode for the foreground or background color that the microcode does not have |
| `Dropped n prints due to lack of resources` | The engine could not send *n* earlier messages, because its way out was busy or the kernel had not yet given it a buffer |

After a bad command, the pipe usually goes on, but the picture may be wrong. After a fault, it does
not.

## Messages of gfxinit

<!-- ix gfxinit program: messages -->
The program **gfxinit** loads the microcode and initializes the boards; see [“Graphics
Initialization”](13-microcode.md#graphics-initialization). The script that starts the X server does
not look at its result. If the pipe has no microcode, the server cannot use it, and the system can
be used only from a terminal or over the network.

**`can't get number of graphics boards`**<br>
**`no graphics boards`**<br>
**`graphics getboardinfo failed`**<br>
*Explanation:* The kernel has no driver for the graphics, or the driver has found no pipe.<br>
*Solution:* Use **hinv** to see whether the system knows the graphics. If not, configure the kernel
again, and check the boards.

**`open of /dev/graphics failed`**<br>
**`need permission`**<br>
**`graphics attach failed`**, **`graphics mapall failed`**, **`graphics initialize failed`**,
**`GFX_DOWNLOAD failed`**, **`graphics start failed`**<br>
*Explanation:* The kernel refused one of the requests with which **gfxinit** takes and prepares a
pipe; see [Table 16-3](16-driver.md#tab-drv-gfx). The text of the system error follows.<br>
*Solution:* Run the program as superuser. If the message comes at the start of the system, look for
messages of the driver before it.

**`skipping selected board n (does not exist)`**<br>
**`unreasonable board select (-b) options`**<br>
*Explanation:* The option **`-boards`** names a pipe that is not there, and **gfxinit** goes on with
the others. In the second case, the list contains something other than numbers and commas, or more
numbers than there are pipes, and the program ends.<br>
*Solution:* Correct the option in the line of the X server in */usr/lib/X11/xdm/Xservers*, from
which the server's script takes it, or in the command.

**`WARNING: RM revision mismatch`**<br>
*Explanation:* The pipe has both RM4 and RM5 boards. The software treats all of them as RM4 boards,
and uses only 4 MB of texture memory in each Fragment Generator.<br>
*Solution:* Use boards of one type only.

**`ERROR: Pipe n CP2 down-revision. Call Service.`**<br>
*Explanation:* The Command Processor chip is of the first revision, and the system has an R4400
processor board of the Onyx or a Sirius Video board, which need a newer one.† The program goes
on.<br>
*Solution:* Replace the GE10 board.

**`unknown GE8 board revision x`**<br>
**`unknown GE10 board revision x`**<br>
*Explanation:* The configuration code of the geometry board, which gives the number of Geometry
Engines, is not one that this release knows.<br>
*Solution:* If the board is newer than the software, install a newer release. Otherwise, check the
seating of the board.

**`can't load CP operational ucode`**<br>
**`can't load GE operational ucode`**<br>
**`can't load FCG operational ucode`**<br>
**`cp2 download: read failed`**, **`ge8 download: can't read header`**, and similar<br>
*Explanation:* A microcode file is missing, cannot be read, or is damaged.<br>
*Solution:* Check the files with **`versions -m`**, and install the subsystem with the graphics
software again. If the variable `GL_GRROOT` is set, or the option **`-d`** is used, check the
directory.

**`Couldn't load vof xilinx (attempt # n).`**<br>
**`Couldn't load vof xilinx three times in a row, punting.`**<br>
*Explanation:* A gate array on the display generator did not accept its configuration. Messages with
the names `di_cntrl`, `vdrc`, `vfc`, and `vif` concern the other arrays. A line before it tells at
which step the attempt failed: `config memory clear failed`, `xilinx config frame load failed`, or
`xilinx load not done`.<br>
*Solution:* If only the first attempt fails, none is necessary. Otherwise, replace the DG2 board.

**`Error reading xilinx config file name.`**<br>
**`No such xilinx file name`**<br>
*Explanation:* A file with the configuration of a gate array is missing or damaged.<br>
*Solution:* Install the graphics software again.

**`Loading VOF in eeprom failed.`**<br>
**`Unable to use eeprom for VOF.`**<br>
**`Loading default 1280x1024_60.u VOF from disk.`**<br>
*Explanation:* The configuration memory of the display generator does not contain a usable video
format. The program uses 1280 × 1024 pixels at 60 Hz.<br>
*Solution:* Store the format of the monitor with **setmon -x**.

**`ERROR: RealityEngine DG eeprom contents invalid (id)`**<br>
**`ERROR: RealityEngine DG eeprom contents invalid (rev)`**<br>
**`ERROR: RealityEngine DG eeprom contents invalid (size)`**<br>
**`ERROR: RealityEngine DG eeprom contents altered`**<br>
**`ERROR: RealityEngine DG eeprom checksum invalid`**<br>
*Explanation:* The record in the configuration memory begins with a wrong identification, has a
wrong revision or size, or was damaged.<br>
*Solution:* Run **setmon -x**.

**`Using only 1 GE: VENICE_SINGLE_GE is set`**<br>
**`Using only n RM(s): VSPAN is set`**<br>
*Explanation:* The program **gfxinfo** prints these lines. An environment variable limits the pipe
to one Geometry Engine, or the diagnostics to a part of the raster memory boards; see [Table
G-6](g-files.md#tab-env). This is meant for tests.<br>
*Solution:* Remove the variable from the environment of the program.

**`venice_center_dpots(): bogus DPOT_VAL environment variable`**<br>
**`venice_center_dpots(): 0 <= DPOT_VAL <= 100;`**<br>
*Explanation:* The variable `DPOT_VAL`, which sets the digital potentiometers of the display
generator, must contain a number from 0 to 100. The program uses 93 instead.

## Messages of the PROM

<!-- ix PROM: messages -->
The PROM starts the textport before there is a kernel. The code that prints the messages in [Table
H-3](#tab-prom-messages) is part of the image in the memory of the geometry board. The kernel
through IRIX 6.3 and **gfxinit** contain the same functions, so the messages can appear later, too.

<!-- table w=212,* wide tight -->
<a id="tab-prom-messages"></a>**Table H-3** Messages of the PROM

| Message | Explanation |
|---|---|
| `ERROR: RealityEngine configuration eeprom contents invalid (id)`, also `(rev)`, `(size)` | The display generator contains no configuration, or one of another format. The PROM uses the format of the geometry board |
| `WARNING: RealityEngine configuration eeprom contents altered`, `ERROR: RealityEngine configuration eeprom checksum invalid` | The configuration was changed without a new checksum, or damaged |
| `RealityEngine configuration eeprom contents obsolete; run setmon -x to fix.` | An older release wrote the configuration |
| `illegal RM4 board count (mask x) defaulting to 1`, `illegal RM4 termination (mask x)` | As for the kernel messages |
| `video format horizontal resolution n exceeds available # of tiles/line n.` | A line of the format is longer than a line of the managed area |
| `video format vertical resolution n exceeds frame buffer resolution n.` | The format has more lines than the managed area |
| `calcframebuffer: not enough tiles for the framebuffer` | The raster memory boards do not have enough memory for the format |
| `calcframebuffer: no pixel density will work, defaulting to 8bit RGB.` | The format cannot be shown with any size of pixels |
| `venice_clamp_dg2_pan: pan_x not a multiple of five.` | The position of the screen in the frame buffer must be a multiple of five pixels |
| `venice_clamp_dg2_pan: illegal xpmax value n, max = n` | The managed area is wider than a row of tiles of the frame buffer |
| `venice_load_vdrc_sram(): sequential RGB requested, but old imps detected.` | The format sends red, green, and blue one after another. The Image Engines of this pipe are of a revision that cannot do this |
| `venice_dg2initRegs(): illegal pixel density n`, `defaulting to RGB 10` | The size of a color component is not one of the three possible values |

## Messages of the Libraries

<!-- ix libgl library: messages; libGLcore library: messages; setmon program: messages -->
[Table H-4](#tab-lib-messages) lists messages of the device-dependent libraries and of the program
**setmon**. Many of them begin with the name of a function. Those that begin with `setmonitor` come
from the function **setmonitor()** of IRIS GL. The program **setmon** has its own code for
RealityEngine graphics, and its messages begin with `setmon`.

<!-- table w=212,* wide tight -->
<a id="tab-lib-messages"></a>**Table H-4** Messages of the Libraries

| Message | Explanation |
|---|---|
| `library <-> hardware mismatch, not RE graphics` | The OpenGL library for RealityEngine was started on another kind of graphics. The links in */var/arch/lib* point to the wrong directory; see [Chapter 17, “The X Server and the Graphics Libraries”](17-libraries.md) |
| `__venice_config: setdisplaymode failed`, `gconfig: setmode failed` | The driver refused to set the display mode of the window |
| `__glSwapBuffers: failed` | The driver could not schedule the swap. The window may have been closed |
| `gconfig: no current window`, `gconfig: root window has wrong visual`, `gconfig: mixed model window has wrong visual`, `gconfig: not legal for mixed model` | The program called **gconfig()** in a state in which the configuration cannot be changed. Programs that open their windows through X select the configuration with a visual |
| `No IB2: default to normal fog` | The variable `RE_FOG_MODE` selects a kind of fog that needs the second revision of the IB chip |
| `VENICE_DMAREAD failed errno n` | A read of pixels could not be started. The destination is not in the memory of the program |
| `graphics getboardinfo failed` | The driver does not answer |
| `GL: this machine has the wrong /usr/lib/libgl.so installed (is:x, needs:x)` | The IRIS GL library for RealityEngine was started on another kind of graphics, as in the first row. The program ends |
| `ERROR: can not fit texture in to the memory` | The OpenGL library asked the driver four times for room for the textures of a command and did not get it. The textures together are larger than texture memory |
| `StartPickFeed: failed`, `FinishPickFeed: failed` | The driver refused to open or close the feedback buffer for **glReadPixels()**, selection, or feedback |
| `dgl version mismatch` | A program on another system uses the Distributed Graphics Library in a version that does not fit |
| `setmonitor: can't open vof file`, `setmonitor: unexpected EOF in vof file` | The file of the video format is missing or too short |
| `setmonitor: VOF is not for RealityEngine` | The identification at the beginning of the file is wrong |
| `setmonitor: internal error in vof (parameter count mismatch)`, `(body size mismatch)` | The sizes in the file contradict each other |
| `setmon: unexpected EOF in` *name*, `setmon: internal error in` *name*, `VOF is not for DG2 (x)`, `setmon: VOF too big for managed area` | **setmon** reports the same errors as the function |
| `setmon: must have root privilege to write eeprom` | Only the superuser can use the options **-x** and **-S** |
| `setmon: must run on local hardware.`, `setmon: try setting DISPLAY to :0.0 or :0.1` | **setmon** works only on the system whose graphics it changes |
| `setmon: no MCO board is present -- rerun setmon without -S` | The pipe has no Multi-Channel Option |
| `setmonitor: VOF too big for managed area` | The format needs a larger screen than the one that the X server was started with |
| `setmonitor: error in VENICE_SET_VOF ioctl` | The driver could not load the format |
| `getvideo: error in VENICE_GET_VIDEO ioctl`, `setvideo: error in VENICE_SET_VIDEO ioctl`, `setvideo: error in VENICE_DG_SET_PAN ioctl` | The driver refused to read or change a register of the display generator |
