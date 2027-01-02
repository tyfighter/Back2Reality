# Appendix I. Sources and Confidence

<!-- ix sources of this manual; certainty of statements: by chapter -->
This appendix names the sources of this manual, and explains how certain its statements are. The
rest of the manual speaks in the voice of the maker of RealityEngine. This appendix speaks as what
the manual is: the result of a study, made about thirty years later. It contains these sections:

* [“The Meaning of the Marks”](#the-meaning-of-the-marks)
* [“Kinds of Sources”](#kinds-of-sources)
* [“Sources by Chapter”](#sources-by-chapter)
* [“Names”](#names)
* [“What Is Not Known”](#what-is-not-known)

## The Meaning of the Marks

A statement without a mark has been confirmed. This means that at least one of these conditions is
true:

* A header file, a manual or a paper of Silicon Graphics states it.
* It was read in the programs or the microcode themselves. The instructions leave no doubt about
  what they do.
* The original software and microcode behave accordingly, or the test data of the diagnostics
  require it.

A dagger (†) marks a conclusion from several facts, and a double dagger (‡) marks a guess.

> **Note:** No RealityEngine system was available for measurements. What the manual says about the
> hardware is what the software expects from it, what the test data of the diagnostics show, and
> what publications state. The diagnostics contain images of six scenes that real boards have drawn.
> A model that works as described in this manual reproduces them. In the least favorable case, 95
> percent of the pixels are exactly equal.

## Kinds of Sources

[Table I-1](#tab-sources-kinds) lists the sources. The letters are used in [Table
I-2](#tab-sources-chapters).

<!-- table w=24,102,* -->
<a id="tab-sources-kinds"></a>**Table I-1** Sources

| | Source | Description |
|---|---|---|
| H | Header files | *venice.h*, *venice_mpg.h*, *venice_fcg.h*, *fchip.h*, *gfx.h* and *rrm.h* of IRIX 5.3 and 6.2; the header files of the microcode in the graphics development option of IRIX 6.0, among them *gecmds.h*, *ge_gef.h*, *ge_g.h*, *ge_pgs.h*, *gemem.h* and *fcg_xcpcmds.h* |
| M | Microcode | The programs of the Command Processor and the Geometry Engines, and the images of the board PROMs. The files of IRIX 5.3 and 6.5.22 were studied in detail, and those of the other releases were compared with them |
| D | Kernel driver | *venice.a*, the graphics layer and the Rendering Resource Manager of IRIX 5.3, 6.2 and 6.5.22 |
| L | Libraries and programs | IRIS GL and OpenGL, the module of the X server, **gfxinit**, **setmon** and **flashprom** |
| T | Diagnostics | The programs **ide**, **imp** and **spansum**, the manual pages of the tests, scripts, lists of tests, test streams for the Triangle Bus, reference images, descriptions of the scan chains, and the list of the connections on a raster memory board |
| V | Video formats | The compiled formats and the contents of the gate arrays |
| P | Publications | The paper by Kurt Akeley, the owner's guides and option guides, and manual pages |
| E | Experiments | The original software and microcode running in the *Back2Reality* emulator, with recordings of the FIFO, of the register accesses, and of the words on the Triangle Bus |

## Sources by Chapter

[Table I-2](#tab-sources-chapters) lists the main sources of each chapter in the order of their
importance, and the subjects about which least is certain.

<!-- table w=66,72,* -->
<a id="tab-sources-chapters"></a>**Table I-2** Sources and Uncertain Subjects by Chapter

| Chapter | Sources | Less Certain Subjects |
|---|---|---|
| [Chapter 1](01-overview.md#) | P | None. The performance figures are those of the paper |
| [Chapter 2](02-boards.md#) | P, T, D, L | Clock rates of the Command Processor, which come from notes of the Back2Reality project; option boards |
| [Chapter 3](03-mpg.md#) | H, D, M, T | Words that a three-way transfer drops; registers that the software does not use; what a reset ends |
| [Chapter 4](04-fcg.md#) | H, D, M | Registers that the software only initializes; the meaning of the privilege bit |
| [Chapter 5](05-cp.md#) | M, T, E | Internal structure of the chip |
| [Chapter 6](06-ge.md#) | M, H, E | Modes that only the diagnostics use |
| [Chapter 7](07-gef.md#) | H, M, T, E | Internal structure of the chip, performance monitor |
| [Chapter 8](08-tbus.md#) | M, H, P, T, E | Use of the thresholds within the chip |
| [Chapter 9](09-fragments.md#) | T, M, P, E | Division of the functions among the four chips; names of the chips |
| [Chapter 10](10-image.md#) | M, L, T, P, E | Programs for drawing; numbers in the accumulation buffer |
| [Chapter 11](11-dg2.md#) | H, D, M, L, T | How the gate arrays work together; frame grabbing |
| [Chapter 12](12-video.md#) | V, H, L, P | Words for the genlock circuit; hyperpipe |
| [Chapter 13](13-microcode.md#) | M, D, L, T | Reasons for some steps of the initialization |
| [Chapter 14](14-commands.md#) | M, L, H, E | None of importance |
| [Chapter 15](15-contexts.md#) | M, D, H, E | None of importance |
| [Chapter 16](16-driver.md#) | D, H, E | Meaning of some requests; hyperpipe |
| [Chapter 17](17-libraries.md#) | L, E | Meaning of some environment variables |
| [Chapter 18](18-diagnostics.md#) | T | Meaning of some utilities; origin of the test streams |
| [Appendix A](a-registers.md#) | H, D, T | Registers that the software does not use |
| [Appendix B](b-cpmicrocode.md#) | M, E | Side effects of a few instructions |
| [Appendix C](c-gecommands.md#) | M, H | Operands of commands that no program was seen to send |
| [Appendix D](d-tbusregisters.md#) | H, M, L, T, E | Meaning of a few registers that the microcode only initializes |
| [Appendix E](e-formats.md#) | V | Purpose of the format *1280x1024_failsafe* |
| [Appendix F](f-fifocommands.md#) | M, H, L, E | Commands for which no name was found |
| [Appendix G](g-files.md#) | D, L | Purpose of a few files. The paths come from the IRIX media |
| [Appendix H](h-messages.md#) | D, L | Causes and solutions, which are often conclusions |

Rates that were computed from the width and the clock of a connection carry a dagger.

## Names

<!-- ix names: origin -->
Most names in this manual were given by the engineers of Silicon Graphics:

* The names of host interface and display registers, of driver requests, and of messages to the
  kernel come from the header files of the kernel.
* The names of GEF registers, of Triangle Bus registers and of Geometry Engine commands come from
  the header files of the microcode. The numbers of the commands in that release differ from those
  of other releases. The routines in the microcode were compared to transfer the names.
* The names of the commands in the FIFO come from the header file for RealityEngine². They were
  transferred to the numbers of RealityEngine by a comparison of the two microcode programs. The
  tables omit the prefix `cp_`. A few commands have no known name.
* The names of signals between chips come from the descriptions of the scan chains.

The mnemonics of the Command Processor's microinstructions, and the names of its registers other
than `PC` and `RESTART`, come from the disassembler of the Back2Reality project, because the source
of the microcode is not available. The names that the block diagrams give to the parts of a chip
were chosen for this manual.

## What Is Not Known

<!-- ix open questions -->
These questions could not be answered with the sources at hand:

* What the letters PG, TA, TD and IB stand for
* How the internal registers and FIFOs of the chips are organized, beyond what the software can see
* How many clock cycles the hardware needs for most operations
* What some registers do that the software only initializes, or never uses
* How the three parameters of the genlock circuit in a video format are computed
* Which half of the screen belongs to the left eye in an old-style stereo format
* How the formats of Sirius Video are packed into the 48 lines to the Command Processor
* The names of about a dozen commands, and the complete meaning of a few of them
