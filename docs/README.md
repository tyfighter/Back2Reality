# Back2Reality documentation

What B2R is and what it needs is on the front page, [../README.md](../README.md). To use it, read
the guide. To work on it, start with [system.md](system.md), or with [re.md](re.md) for the
RealityEngine, and read [../CLAUDE.md](../CLAUDE.md) before you write code.

Each document describes the emulator as it is now, and says how well each fact about SGI's hardware
and software is known: CONFIRMED, INFERRED or a GUESS. [STYLE.md](STYLE.md) says how they are
written.

## Using B2R

| Document | Covers |
|---|---|
| [guide.md](guide.md) | From a Windows PC to IRIX's desktop: what you need, installing IRIX on each machine, the window, files, network, sound, the command line, what to do when something doesn't work |
| [files.md](files.md) | Files between Windows and IRIX, in detail: CDs, drops, drags, copies, shared folders, and how each is made |
| [window.md](window.md) | The window at any size, and IRIX's desktop in the window's own size |
| [irix-software.md](irix-software.md) | Finding, choosing and installing IRIX software |
| [diagnostics.md](diagnostics.md) | SGI's own diagnostics on each machine: what passes, what fails, what has never been run |

## The emulator

| Document | Covers |
|---|---|
| [system.md](system.md) | The program and all its options, the modules, the address map, the run loop, several CPUs |
| [timing.md](timing.md) | Guest time against host time: the modes, the rules, and every delay the guest sees |
| [cpu-threads.md](cpu-threads.md) | A host thread for each guest CPU |
| [host-cpu.md](host-cpu.md) | What the emulator needs of the host's CPU, and code with AVX-512 or without it |
| [interface.md](interface.md) | B2R's own interface: the library of machines, their settings, tabs and windows |
| [input.md](input.md) | Keyboard, mouse and window input |
| [size.md](size.md) | How the program is kept small, and the rules for new code |
| [tuning.md](tuning.md) | Fast code: which code is hot, what costs time there, how two versions are compared. Read it before you change hot code |
| [perf-ledger.md](perf-ledger.md) | The measurements, dated, each with its build and configuration |
| [tools.md](tools.md) | Building, testing, making a release, driving a machine by script, looking into it |
| [ideas.md](ideas.md) | What could be done next, with what is known about it |

## The machines

| Document | Covers |
|---|---|
| [cpu-board.md](cpu-board.md) | The POWER Series' CPU boards: each CPU's address decoding, registers and interrupts |
| [l2.md](l2.md) | Their second-level cache and write buffers |
| [sbcc.md](sbcc.md) | Their Sync Bus controller: hardware locks and interrupts |
| [i8254.md](i8254.md), [duart.md](duart.md), [ds1216.md](ds1216.md) | The interval timer, the serial lines, the clock with its NVRAM |
| [ip17.md](ip17.md) | The Crimson's board, and IRIX 6.2 on it |
| [ip19.md](ip19.md) | The Onyx: its R4400 boards, the Ebus, the IO4, the RealityEngine²'s adapter, and IRIX 6.5.22 |
| [ip25.md](ip25.md) | The Onyx's R10000 board, and IRIX 6.5.22 on it |
| [ip25-prom.md](ip25-prom.md), [ip25-kernel.md](ip25-kernel.md) | What that board's PROM does from reset on, and how IRIX's kernel uses the board |
| [aso.md](aso.md) | The Onyx's Audio/Serial Option |
| [ioboard.md](ioboard.md) | The IO3 board, the LANCE Ethernet, and the machine on the host's network |
| [scsi.md](scsi.md) | The SCSI controllers, disks and CD-ROM drives |

## The CPU cores

| Document | Covers |
|---|---|
| [r4k.md](r4k.md) | The R4000 / R4400 core, with the translator that all three CPUs share |
| [r10k.md](r10k.md) | What the R10000's core has otherwise |
| [fast-core.md](fast-core.md) | What the fast R3000 core has otherwise |
| [r3k.md](r3k.md) | The cycle-accurate R3000 core, and how it is checked |

## The RealityEngine

| Document | Covers |
|---|---|
| [re.md](re.md) | The overview: the pipe, and the two ways to draw, venice HLE and venice JIT |
| [manual/](manual/README.md) | The hardware itself: a manual in the form of a Silicon Graphics publication, with a PDF. It doesn't mention the emulator |
| [re-mpg.md](re-mpg.md) | The MPG, the pipe's front end |
| [re-cp.md](re-cp.md) | The Command Processor and its translator |
| [re-ge.md](re-ge.md) | The Geometry Engines (i860XP) and their translator |
| [re-gef.md](re-gef.md) | The GEs' FIFO and output converter |
| [re-raster.md](re-raster.md) | The raster stage |
| [re-raster-inventory.md](re-raster-inventory.md) | The raster board as SGI's test vectors describe it |
| [re-display.md](re-display.md) | The display: IDs, colormaps, the cursor, gamma, video formats |
| [re-renderer.md](re-renderer.md) | The Vulkan renderer, the window, and the viewer for recordings |
| [re-threads.md](re-threads.md) | The threads: the pipe's, the GEs', Vulkan's |
| [re-pipes.md](re-pipes.md) | Two and three pipes, where their displays lie, and SGI's Xinerama and OpenGL Multipipe on them |
| [re-pick.md](re-pick.md) | Picking and selection |
| [re-hle.md](re-hle.md) | venice HLE: the RealityEngine by its commands, drawn with Vulkan |
| [re/hle-x.md](re/hle-x.md), [re/hle-irisgl.md](re/hle-irisgl.md), [re/hle-opengl.md](re/hle-opengl.md) | The commands of the X server, IRIS GL and OpenGL, word by word |
| [re/README.md](re/README.md) | The command map: which library function sends which command. Its pages are generated |
| [re/demos.md](re/demos.md) | The demos of SGI's sgidemos archive on IRIX 5.3 |
| [re-tests.md](re-tests.md) | The test programs, and venice HLE against venice JIT |
| [re-venice-files.md](re-venice-files.md) | The RealityEngine's files in every IRIX release |

## IRIX

| Document | Covers |
|---|---|
| [irix-fixes.md](irix-fixes.md) | IRIX's own bugs, fixed in the guest's memory |
| [irix-tlb.md](irix-tlb.md) | IRIX 5.3's TLB code, and what a translator may skip |
| [irix-cursor.md](irix-cursor.md) | IRIX's cursor at the host's refresh rate |

## Elsewhere in the tree

| Document | Covers |
|---|---|
| [../tools/re/README.md](../tools/re/README.md) | The RealityEngine tools and the reference model in C |
| [../test/r4k/README.md](../test/r4k/README.md) | The R4000's and the R10000's reference models and tests |
| [../tools/cputest/README.md](../tools/cputest/README.md) | Test programs that run in IRIX |
| [../scripts/README.md](../scripts/README.md) | Scripts that drive the guest |

## Names and sources

- **Ty** is tyfighter, who makes B2R. The date beside the name is when Ty decided or said it.
- **"README" as a source** in the RealityEngine's documents is the project's first record of the
  board, `tools/re/README.md` as it stood until 2026-10-31. It isn't in the repository.
- **insane, Veduta:** the project was called insane until 2026-12-26 and Veduta until 2026-12-28.
  Evidence from those times names programs such as `insane_ip17.exe`.
- **Paths under `build/`** name recordings, disks and logs that a finding rests on. They aren't in
  the repository.
