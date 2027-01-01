# Back2Reality

**Silicon Graphics' POWER Series, Crimson and Onyx on a Windows PC, with their RealityEngine
graphics.**

![B2R's window with IRIX's desktop in it: SGI's demo Smoke & Mirrors, a terminal with the list of
the machine's hardware, and a bar for each of its 24 processors](docs/images/onyx.png)

*An Onyx with 24 R10000s and 16 GB of memory under IRIX 6.5.22. SGI's demo Smoke & Mirrors runs at
240 frames a second, `hinv` lists the hardware, and `gr_osview` has a bar for each processor.*

Back2Reality, B2R for short, emulates SGI's big graphics machines of the early 1990s, from the
processor boards to the RealityEngine and its microcode. IRIX installs from SGI's own CDs and runs
with its desktop and its OpenGL and IRIS GL programs.

- **One executable.** `b2r.exe` is everything: every machine, its graphics, its network, and an
  interface that makes, keeps and starts your machines. There is nothing to install.
- **It needs Windows and Vulkan 1.3,** and nothing else. No runtime, no framework, no DLLs beside
  it.
- **It is tiny.** All of it is 1.1 MB and would fit on a floppy disk. Nothing in it is packed or
  compressed: it is written in x86-64 assembly, and written to be small.
- **It is fast.** An emulated processor runs about 3 billion MIPS instructions a second on one core
  of a Ryzen 9 9950X3D, more than ten times what the fastest of SGI's R4400s could reach. Up to 24
  of them run side by side, each on a thread of its own, and while they have nothing to do, all 24
  together take about two percent of one core. OpenGL and IRIS GL programs can draw at your
  monitor's full rate, 240 Hz in the picture above. IRIX 5.3 installs in less than a minute.

**[Download](https://github.com/tyfighter/Back2Reality/releases/latest)** version 0.1.0, the first.

## The machines

| | Processors | Memory | IRIX |
|---|---|---|---|
| **POWER Series,** 4D/220 to 4D/480 | 1 to 8 R3000s, 25 to 40 MHz | up to 256 MB | 5.3 |
| **Crimson** | one R4400 at 150 MHz, or an R4000 at 100 MHz | up to 256 MB | 6.2 |
| **Onyx** with R4400s | 1 to 24, 100 to 250 MHz | up to 16 GB | 6.5.22 |
| **Onyx** with R10000s | 1 to 24, 195 MHz | up to 16 GB | 6.5.22 |

- **Graphics:** a RealityEngine, or an Onyx's RealityEngine², with one, two or four raster managers.
  Your graphics card draws what IRIX sends it, or SGI's own microcode runs on emulated geometry
  engines, for those who want to see how the boards did it.
- **The desktop** in any size from 640 x 480 to 2560 x 2048, in a window or on the full screen. Two
  displays, three on an Onyx, each a graphics pipe of its own.
- **Files:** drag them from Windows onto IRIX's desktop, and from IRIX into Windows. IRIX can use a
  Windows folder directly, and a CD's image or a folder goes into its CD-ROM drive while it runs.
- **Network:** the machine is on your network like any other computer. (This alone needs one thing
  more, [Npcap](https://npcap.com).)
- **Sound and six serial ports** on the Onyx, by SGI's Audio/Serial Option.
- **SGI's own diagnostics** run on the machines too, and most of them pass.

## Getting started

You need

- 64-bit Windows 10 (version 1903 or later) or 11, and 8 GB of memory;
- a processor with AVX2, BMI2 and FMA: Intel's since 2013 (Haswell), AMD's since 2017 (Zen);
- a graphics card, or a processor's own graphics, with a driver for Vulkan 1.3. OpenGL and IRIS GL
  programs draw at full speed if it has the extension `VK_EXT_fragment_shader_interlock` too;
- the machine's PROM files, and IRIX on CD or as images of the CDs. Both are SGI's and don't come
  with B2R.

Unpack `b2r.exe`, start it with a double click, drop your PROM files onto it, and make a machine.
**[Using B2R](docs/guide.md)** goes from there to IRIX's desktop, step by step for each machine, and
then through files, network, sound and the command line.

### What to expect from 0.1.0

- **It has run on one computer so far:** Windows 11 and an AMD Ryzen 9 9950X3D, on an NVIDIA card
  and on the small Radeon that is part of the processor. The code for processors without AVX-512 was
  tested there by switching the rest off. Reports from other processors and graphics cards are very
  welcome.
- **IRIX writes straight into its disk's image.** Keep a copy of what you care about.
- **Not emulated:** VME cards, ECC, SGI's other graphics boards, and the 4D/120 and 4D/210. What is
  missing in each part stands in its document.

## Building

[build.ps1](build.ps1) needs NASM, the Visual Studio build tools with clang-cl, the Windows SDK, the
Vulkan SDK and Python 3. The places of the tools stand at the top of the script, and environment
variables can name others.

```powershell
powershell -ExecutionPolicy Bypass -File build.ps1          # everything, into build\
powershell -ExecutionPolicy Bypass -File build.ps1 -Test    # and run the tests
```

It makes `build\b2r.exe`, the processor cores' test programs and the RealityEngine tools, and says
what each module of the program gained or lost in bytes.

## Documentation

- [docs/guide.md](docs/guide.md): using B2R.
- [docs/README.md](docs/README.md): all documents. Every part of the emulator has one: how it works,
  what is known about the hardware, and how well it is known.
- [RealityEngine Theory of Operations](docs/manual/README.md): a manual of the hardware itself, also
  as a [PDF](docs/manual/RealityEngine-Theory-of-Operations.pdf). As far as we know SGI never
  published one: this one is put together from what its microcode, drivers, headers and diagnostics
  say.
- [CLAUDE.md](CLAUDE.md): the goals, and the rules for the code. Claude Code reads it at the start
  of each session.

## The source

| Folder | |
|---|---|
| `host/` | The program: command line, run loop, network services, files between Windows and IRIX |
| `ui/` | The interface: its windows, pages and dialogs, and the renderer that draws them |
| `r3k/`, `r4k/`, `r10k/` | The processor cores and their translator to x86-64. `r4k/` is the source of all three; `r3k/` also has a slower one that is exact to the cycle |
| `sys/` | The boards and their chips, a module for each, and the fixes for IRIX's own bugs |
| `gfx/` | The RealityEngine: the translators for its microcode, the drawing by commands, the Vulkan renderer and its shaders |
| `test/` | Tests, and the processors' reference models in Python |
| `tools/`, `scripts/` | Reading IRIX's disks and CDs, driving a machine by script, measuring; in `tools/re/` the RealityEngine's reference model in C |
| `docs/` | The documentation |

Where the hardware's behavior has to be decided, there are two implementations of one
specification, and they have to agree. The processor cores run tens of thousands of random programs
against their models in Python, register for register. The RealityEngine's microcode runs in the
emulator and in a model in C, and their pictures are compared pixel for pixel. And then there is
SGI's word: its PROMs' tests, its diagnostics, and IRIX.

## Thanks

These machines are still here because people keep them running, read out their PROMs, image their
CDs, scan their manuals and tell each other what they find. B2R rests on that work, and is meant as
one more piece of it. Thank you to everyone who has kept something of SGI's: the collections at
[jurassic.nl](https://techpubs.jurassic.nl), [irixnet](https://archive.irixnet.org),
[bitsavers](http://www.bitsavers.org) and the [Internet Archive](https://archive.org) above all, and
MAME, whose i860 core was the pattern for a part of ours.

If you have one of these machines and yours does something else than B2R does, please say so. The
real one is right.

## License

B2R is under the [BSD 3-Clause License](LICENSE): use it, change it and pass it on, as long as its
notice stays with it. SGI's PROMs, IRIX and SGI's manuals are SGI's; none of them is in this
repository.
