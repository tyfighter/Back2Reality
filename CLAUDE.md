# Back2Reality

B2R emulates Silicon Graphics' Power Series, Crimson and Onyx with their RealityEngine graphics. It
is written in x86-64 assembly (NASM) for Windows and draws with Vulkan. [README.md](README.md) says
what runs and how to build it, [docs/README.md](docs/README.md) which document covers which part.

## Goals

For all code of this project, always, in this order (Ty, 2026-12-30):

1. Maximize functionality.
2. Maximize performance.
3. Minimize code size.

## How code is written

1. **Before you write code, list what the parts have in common and what differs.** What is the same
   becomes one routine; what differs becomes rows of data. No idea stands in two places.
2. **Say what is hot: how often does it run?** Make that fast, and measure it when it is written,
   beside its tests. Everything else is written for size: small by default, fast by exception.
3. **When the tests pass, look over the module once for what still stands there twice, and merge
   it.** Then stop: don't polish single instructions outside the hot part.

- [docs/size.md](docs/size.md) "Rules for new code" has the project's means for small code. Read it
  before you write a module.
- [docs/tuning.md](docs/tuning.md) says which code is hot and what has cost time there. Read it
  before you change any of that, even only to tidy it.
- Everything in `b2r.exe` is NASM, but for the shaders. C and Python are for tests, reference models
  and tools. There is more comment than code: a routine begins with what it takes, gives and
  changes.
- It has to run on any x86-64-v3 CPU. Code for AVX-512 stands beside a version without it, and the
  program chooses as it starts ([docs/host-cpu.md](docs/host-cpu.md)).
- A structure's fields lie in its first 64 KiB, the most used in front. Large arrays stand outside,
  behind pointers.
- Only `sys/mem.asm` asks Windows for memory. A variable over 4 KiB is declared as an `array`
  ([docs/system.md](docs/system.md) 3.10).

## What is emulated, and how

- **The hardware goes by evidence.** What code or documents say about it is CONFIRMED, INFERRED or a
  GUESS, and says from what ([docs/STYLE.md](docs/STYLE.md) "Evidence"). Where the evidence ends,
  ask Ty; don't fill the gap.
- **SGI's files stay as SGI made them,** and no program of B2R's goes onto a guest's disk. IRIX's
  own bugs are fixed in the guest's memory ([docs/irix-fixes.md](docs/irix-fixes.md)).
- **What knows IRIX is a module of its own** (`sys/irix*.asm`) that an option turns off, and leaves
  a kernel alone that it doesn't know: people patch their disks. If the board's state is enough, go
  by that instead.
- **The CPU cores know nothing of the boards** in `sys/`. Ask Ty before a core's interface gets a
  new field or entry point. A cache that the guest can't notice needs no asking.
- **`r4k/` is the source of the R4000's, the R10000's and the fast R3000's core:** test a change
  there on all three ([docs/tools.md](docs/tools.md) "The CPU cores' tests"). A core's specification
  (`r3k.inc`, `r4k.inc`, `r10k.inc`) and its reference model change with it. The cycle-accurate
  R3000 core (`-a`) stays as the reference it is.
- **venice JIT and the reference models follow the hardware,** never a picture: nothing goes in
  because the result looks better. **venice HLE** has to match where a person can see a difference
  or a program can notice it ([docs/re-hle.md](docs/re-hle.md) "Fidelity").
- The Power Series runs IRIX 5.3, the Crimson 6.2, the Onyx 6.5.22 with all its patches.

## Running and testing

- **Ask before anything draws on the graphics card or opens a window.** An invalid copy once hung
  the whole PC. `b2r.exe` without options draws too: it opens the interface. New drawing code runs
  without the card first, then under Vulkan's validation layer, which ends it at the first error
  ([docs/re-renderer.md](docs/re-renderer.md) "Validation"). What has hung is never run again.
- Without the card: `build.ps1 -Test`, `b2r` with `--no-display`, and `tools/re/regress.py` with
  `--no-screen --no-capture --no-inject`.
- **A changed picture is Ty's to accept.** Don't make a check pass with `regress.py --approve`.
- **Disk images are written in place.** Put `-o` in front of `-D`, or work on a copy.
- **What runs by itself takes neither the screen nor the keyboard:** `b2r -N`, `gfxview -q`. A check
  joins the regression's one process ([docs/tools.md](docs/tools.md) "One process").
- **A step that takes over 30 seconds is probably stuck.** Read its log and find out why; don't wait
  longer.
- **To learn how a script is used, read its header.** Don't start it for that: some begin at once.
- **Machine code is read with IDA** (`tools/re/ida/`), MIPS and i860 alike. Don't write a
  disassembler.
- A test of IRIX's desktop logs in through IRIX's own login, which sets up what a desktop started by
  hand lacks.
- Scripts write to `build/run`, never to `build/` itself.

## What a build says

`build.ps1` ends with what each module of `b2r.exe` gained or lost against main. If one grew by more
than the change is worth, go back to rule 1: something probably stands there twice.

A commit to main that changes the program brings the list up to date: `python tools/sizes.py --keep`
writes [docs/sizes.txt](docs/sizes.txt).

## Commits

- Ty decides on every commit, merge and push.
- A session that another one started pushes only its own branch; the first one merges it.
- Never in the repository: addresses and names from a real network, licence keys, files of SGI's or
  SPEC's. What their texts say is put in our own words.

## Documents

They follow [docs/STYLE.md](docs/STYLE.md). What is learned about speed also stands as a comment at
the code it holds for.
