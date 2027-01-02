# About This Manual

This manual describes how RealityEngine graphics works. It covers the boards and chips of the
hardware, the microcode that runs on them, and the parts of the IRIX operating system that use them.
It applies to RealityEngine, RealityEngine² and VTX graphics, and to the releases of IRIX from 4.0.5
through 6.5.22.

This is a description of the inner workings. Programs that draw with RealityEngine graphics do not
need this knowledge. Their interfaces are IRIS GL, OpenGL and the X Window System, which are
described in other manuals.

## Who Should Read This Manual

This manual is intended for these readers:

* Programmers who work on the graphics libraries, the X server, the kernel driver, the microcode, or
  the diagnostics
* Engineers who test and repair the boards
* Application programmers who want to know why some operations are fast and others are slow
* Anyone who restores these systems, or who reproduces their function in hardware or software

Readers should be familiar with the concepts of OpenGL or IRIS GL, such as vertices,
transformations, textures and blending. Some chapters assume a knowledge of C, of MIPS processors,
and of the way in which an operating system handles interrupts and virtual memory.

## What This Manual Contains

[Table i](#tab-about-parts) shows where each subject is described. The parts of the manual follow
the data on its way from the system bus to the monitor, and then turn to the microcode and the
software.

<!-- table w=63,* tight -->
<a id="tab-about-parts"></a>**Table i** Contents of This Manual

| Chapter | Subject |
|---|---|
| **Part One, Overview** | |
| [Chapter 1](01-overview.md#) | The architecture as a whole: the stages of the pipe, the buses, and the reasons for the design |
| [Chapter 2](02-boards.md#) | The boards, their slots, and the possible configurations |
| **Part Two, The Front End** | |
| [Chapter 3](03-mpg.md#) | The MPG, the host interface of POWER Series, SkyWriter and Crimson systems |
| [Chapter 4](04-fcg.md#) | The F chip and the FCG, the host interface of Onyx systems |
| [Chapter 5](05-cp.md#) | The Command Processor and its microinstructions |
| [Chapter 6](06-ge.md#) | The Geometry Engines: memory, command loop, transformation, lighting, clipping and setup |
| [Chapter 7](07-gef.md#) | The GEF, the chip that connects a Geometry Engine to its surroundings |
| **Part Three, The Raster Subsystem** | |
| [Chapter 8](08-tbus.md#) | The Triangle Bus and the primitives that travel over it |
| [Chapter 9](09-fragments.md#) | The Fragment Generators: coverage, antialiasing, texture and fog |
| [Chapter 10](10-image.md#) | The Image Engines and the layout of the frame buffer |
| **Part Four, Display** | |
| [Chapter 11](11-dg2.md#) | The display generator: color maps, buffer swaps, cursor and gamma correction |
| [Chapter 12](12-video.md#) | Video formats, genlock, stereo, and the video options |
| **Part Five, Microcode** | |
| [Chapter 13](13-microcode.md#) | The microcode files and the start of the graphics subsystem |
| [Chapter 14](14-commands.md#) | The commands of the pipe, by function |
| [Chapter 15](15-contexts.md#) | Context switches, and the return of data to programs |
| **Part Six, System Software** | |
| [Chapter 16](16-driver.md#) | The kernel driver |
| [Chapter 17](17-libraries.md#) | The X server, IRIS GL and OpenGL |
| [Chapter 18](18-diagnostics.md#) | The diagnostics |
| **Appendixes** | |
| [Appendix A](a-registers.md#) | Registers of the host interface and the display generator |
| [Appendix B](b-cpmicrocode.md#) | Microinstructions of the Command Processor |
| [Appendix C](c-gecommands.md#) | Commands of the Geometry Engines |
| [Appendix D](d-tbusregisters.md#) | Registers on the Triangle Bus |
| [Appendix E](e-formats.md#) | Video formats |
| [Appendix F](f-fifocommands.md#) | Commands in the command FIFO, by number |
| [Appendix G](g-files.md#) | Files and environment variables |
| [Appendix H](h-messages.md#) | Error messages |
| [Appendix I](i-sources.md#) | The sources of this manual, and how certain its statements are |

A glossary and an index follow the appendixes.

## Conventions Used in This Manual

### Typographical Conventions

[Table ii](#tab-about-type) shows the use of typefaces.

<!-- table w=96,* -->
<a id="tab-about-type"></a>**Table ii** Typographical Conventions

| Typeface | Use |
|---|---|
| *Italics* | Names of files and directories, new terms, variables, and titles of publications |
| **Bold** | Names of utility programs and of routines in the graphics libraries, such as **gfxinfo** and **glVertex3f()** |
| `Typewriter` | Registers, signals, commands of the pipe, program text, and the output of programs |
| **`Bold typewriter`** | Text that you type |

### Numbers and Names

<!-- ix notation; command: notation; numbers: notation -->
These conventions apply to numbers and names:

* Hexadecimal numbers begin with 0x. All other numbers are decimal.
* A range of bits is written with the higher bit first: bits 31:0 are the bits of a word. Bit 0 is
  the lowest bit.
* A halfword has 16 bits, a word 32 bits, and a doubleword 64 bits. Words on the Triangle Bus have
  48 bits.
* In the sizes of memories, 1 KB is 1,024 bytes and 1 MB is 1,048,576 bytes. In transfer rates, 1 MB
  is a million bytes.
* The names of registers and commands are those of the IRIX header files and of the microcode, as
  far as names exist there.
* A command of the pipe has a number such as `u.lo 0F`. The two digits are hexadecimal, although
  they have no 0x. The letter *u* stands for the commands of user programs and *p* for the
  privileged commands of the kernel. *lo* and *hi* tell the lower from the upper half of the
  numbers. [“Command Numbers”](14-commands.md#command-numbers) explains the notation.

### Degrees of Certainty

<!-- ix dagger (†); double dagger (‡); certainty of statements; † mark; ‡ mark -->
The statements in this manual are not all equally certain. Two marks show the exceptions:

* † A dagger marks a conclusion. Several facts point to it, but no source states it.
* ‡ A double dagger marks a guess. It is likely, but it could be wrong.

A mark after a sentence applies to that sentence. A mark in a table applies to its entry. A mark
after a heading or after the title of a table or figure applies to everything below it. Statements
without a mark have been confirmed. [Appendix I, “Sources and Confidence”](i-sources.md) explains
what this means, and names the sources of each chapter.

## Related Publications

These publications of Silicon Graphics describe systems and options that contain RealityEngine
graphics:

* *POWER Onyx and Onyx Deskside Owner's Guide*, document number 007-1733-070
* *POWER Onyx and Onyx Rackmount Owner's Guide*, document number 007-1736-060
* *Multi-Channel Option Programmer's Guide*, document number 007-1812-030
* *Sirius Video Programming and Configuration Guide*, document number 007-2238-003
* *IRIX Device Driver Programming Guide*, document number 007-0911-050
* The manual pages *gfxinfo*, *setmon*, *vout*, *hinv* and *mswapbuffers* of IRIX

The following publications contain background information:

* Akeley, Kurt. "RealityEngine Graphics." In *Proceedings of SIGGRAPH '93*, pages 109 to 116. This
  paper presents the architecture and the reasons for it.
* Pineda, Juan. "A Parallel Algorithm for Polygon Rasterization." In *Proceedings of SIGGRAPH '88*,
  pages 17 to 20. The paper describes the method with which the Fragment Generators fill a triangle.
* Haeberli, Paul, and Kurt Akeley. "The Accumulation Buffer: Hardware Support for High-Quality
  Rendering." In *Proceedings of SIGGRAPH '90*, pages 309 to 318.
* Neider, Jackie, Tom Davis, and Mason Woo. *OpenGL Programming Guide*. Addison-Wesley, 1993.
* Intel Corporation. *i860 Microprocessor Family Programmer's Reference Manual*.
