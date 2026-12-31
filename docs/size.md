# The program's size

`b2r.exe` is one file: seven boards, three CPU cores with a translator, the RealityEngine in two
ways, its shaders, the network's services and the interface. This page says what its bytes are, what
keeps them few without costing speed, which rules that gives for new code, what a build says about
them, and how a change is checked against the version before it.

Decision (Ty, 2026-12-28): the program is made small by how it is written, not by packing it.
Nothing in it is compressed or encrypted and unpacked at run time, which virus scanners distrust.

## Status

`b2r.exe` had 1,093,120 bytes on 2026-12-29 after the work described here, 2,080,256 the day before,
with the same functions ([sizes.txt](sizes.txt) has the present program's).

| what | before | now |
|---|---:|---:|
| Code | 894,382 | 629,713 |
| Shaders (SPIR-V) | 718,932 | 314,336 |
| The MIPS translator's templates and their lists | 172,521 | 9,688 |
| Other read-only data: tables, texts, the CP's and GEs' templates, imports | 212,310 | 122,744 |
| Variables that don't begin as 0 | 10,240 | 4,096 |
| Icon, manifest | 50,256 | 10,216 |
| Relocations | 15,552 | 8 |
| Headers and the space between sections | 6,063 | 2,319 |

How much each module has now, code and data apart, stands in [sizes.txt](sizes.txt), the largest
first. More than a quarter of the file is the renderer's data, nearly all of that shaders. Then come
venice HLE's OpenGL and IRIS GL, the MIPS translator with its second tier, the raster stage, the
GEs' translator and the accurate R3000 core.

## Speed

Nothing was to get slower for this. The time each load takes now, as a part of what it took before
(Ryzen 9 9950X3D, 2026-12-29; [perf-ledger.md](perf-ledger.md) section 39):

| load | time now, before = 1 |
|---|---|
| SPEC CPU2000 on one CPU: the 4D/480, the Crimson, the Onyx with R4400s, with R10000s | 0.994, 0.998, 1.003, 1.000 |
| The boot PROMs of the Crimson, the Onyx with R4400s, with R10000s | 0.986, 1.011, 0.996 |
| System calls on one CPU: the 4D/480, the Onyx with R4400s, with R10000s | 0.983, 0.996, 0.979 |
| Drawing commands on the pipe's thread: venice HLE, venice JIT | 0.964, 1.003 |
| The accurate R3000 core | 0.946 |
| The file server's questions | 0.994 to 1.002 |
| The renderer on the CPU, without a graphics card | 0.997 |
| The shaders on a graphics card, 15 recordings | 0.978 |
| A start that ends at once | 0.991 |
| The interface: five pages painted | 0.95 to 1.07 |

Separate runs of one comparison differ by up to 1%. One figure lies at that edge: the boot PROM of
the Onyx with R4400s takes 15 ms longer, and no single routine accounts for it.

## What keeps it small

The largest gains came from having each thing once; the smaller ones from how it is written.

| means | bytes | where |
|---|---:|---|
| Shaders keep their functions, and repeated expressions become functions | 405,000 | `gfx/shrink.py` ([re-renderer.md](re-renderer.md#small-shaders)) |
| One MIPS core for the R3000, the R4000 and the R10000, told at the start which it is | 331,000 | `r4k/` ([r10k.md](r10k.md) "One core for three CPUs") |
| The icon as PNG pictures | 40,000 | `tools/mkicon.py` |
| The translator's templates put together from pieces | 36,000 | `r4k/r4kjit.asm` ([r4k.md](r4k.md) "Templates, pieces and rows") |
| One module for the boards of the POWER Series | 26,000 | `sys/node.asm`, `sys/l2.asm`, `sys/psboard.asm` ([system.md](system.md) section 5) |
| Seldom-used instructions share their beginnings and ends | 25,000 | `r3k/r3k.asm`, `r4k/r4k.asm` |
| Texts for Windows in UTF-8 | 22,500 | `WSTR`, `sys/wtext.inc` |
| The interface's pages as rows of steps | 14,000 | `ui/steps.inc` ([interface.md](interface.md) "How a page is written") |
| Shorter instructions, routines' ends shared | 12,700 | `sys/short.inc`, `sys/cold.inc` |
| Pictures as binary paths, their points at twentieths of a unit | 8,000 | `PATH`, `ui/icons.inc` |
| Tables of addresses in four bytes an entry | 7,700 | `ADDRS`, `sys/ptrs.inc` |
| A piece of the log in one call | 6,000 | `LOG`, `sys/logf.inc` |
| Vulkan's functions looked up by a table of our own | 4,000 | `gfx/vkload.asm` |

The figures are the file's size before and after each, rounded; the rest came from single tables and
routines. The pictures' rounding is the one of these that can be seen, if hardly: at the sizes the
interface uses, a few pixels at the icons' edges differ by up to 13 of 255 levels.

- **No address in full.** The program is linked for 0xFFFFF000000
  ([system.md](system.md#310-memory-sysmemasm)), and Windows may still put it elsewhere. All of its
  own addresses are distances of four bytes or two, so the list of places to be changed for that, 15
  KB before, is empty.
- **One unwind entry** covers all of the code: a fault anywhere asks one routine (`crash_frame`).
- **What only the tests and tools call** is left out by the linker (`/opt:ref`): see `FOR_TOOLS`
  below.

## Small from the first draft

Decision (Ty, 2026-12-30): all code of this project is written for functionality, performance and
size, in this order, and from the start: making it small afterwards took a day, and four fifths of
what that gained was one thing that stood in several places. [CLAUDE.md](../CLAUDE.md) has the goals
and three rules, for people and for Claude, which reads them at the start of a session.

MEASURED on 2026-12-30: nine sessions of Claude (Opus 5.6, medium effort) that knew nothing of B2R
wrote the same module, five devices on one board, from the same specification. Three were given the
task alone, three also the goals, three the goals and the rules. All nine modules passed 600 random
runs that their writers hadn't seen. The averages, and the smallest and the largest:

| given | bytes | a tick | with an interrupt every seventh | tokens written |
|---|---:|---:|---:|---:|
| the task | 2,633 (2,435 to 2,788) | 0.72 ns | 4.9 ns | 18,300 |
| and the goals | 1,799 (1,589 to 1,940) | 0.72 ns | 6.5 ns | 25,400 |
| and the rules | 1,276 (1,234 to 1,308) | 0.72 ns | 11.5 ns | 29,800 |

- **Size is decided before the first line.** Each first draft had 97 to 100% of its last text.
- **The first rule makes the difference** (INFERRED: the rules weren't tried one by one). The
  specification didn't say that the devices are alike. All three with the rules found that and wrote
  one routine for the five; the other six wrote a piece of code for each device.
- **What was taken for cold became slower,** by some 50 ns an interrupt. So the second rule now has
  the hot part measured as soon as it is written, which it didn't say in this test.

## What a build says

After it has linked b2r.exe, build.ps1 runs [tools/sizes.py](../tools/sizes.py). It takes the bytes
of each module from the PDB and lists what differs from [sizes.txt](sizes.txt), which is the program
as it is in main. Here a new module has a routine and a text, and another has 1,000 bytes more:

```
b2r.exe: 1,094,656 bytes, +1,536 against docs/sizes.txt
   +1,000 host/drop code, now 7,903
      +78 ui/zzz code, now 78
      +41 ui/zzz data, now 41
```

The twelve largest changes stand there one by one, the others as a sum. A source that is assembled
several times has the bytes of all its builds in one row. The file itself grows in steps of 512
bytes.

`python tools/sizes.py --keep` writes the list anew. Every commit to main that changes the program
has it, so the history of `sizes.txt` is the program's.

The report is there to show early what stands in several places. For the program of 2026-12-28,
before it was made small, it begins with the shaders, 406,238 bytes more than now, and with the MIPS
core, which was built three times then: 372,299 more in `r4k/`. That is 79% of all that was saved.

## Rules for new code

**Every module includes `sys/short.inc`** (the interface's through `ui.inc`). It gives `test` its
byte form where that says the same; the code is written as before.

**A module whose speed doesn't matter includes `sys/cold.inc` instead**, one with a part that is
seldom run includes it where that part begins. Small constants then go into registers through the
stack (`push 5 / pop rcx`), which takes a cycle or two more. `HOT` ends that, where the hot part
begins. All of `ui/` and `host/` are cold, most of the boards' devices, and the translators
themselves (not what they produce).

**A routine's end in a cold module is `BACK room, registers`**, the registers in the order in which
they were pushed. If they are the first of rbx, rsi, rdi, r12, r13, r14, r15, that is a jump of five
bytes to an end which all share (`sys/ptrs.asm`). In the interface `FN`, `OUT` and `FNEND` do it.

**Texts.** One for Windows is `WSTR name, "text"`: UTF-8 in the file, UTF-16 in memory, made by one
call at the start. One for the log is part of a line:

```
  LOG "cpu ", DEC ebx, ": pc ", HEX32 dword [rdi + r4k_t.pc], NL
```

which is a call and a row of bytes, and leaves the registers alone. The modules with a test library
of their own that stands in for the log don't use it (`host/copy.asm`, `host/nfs.asm` and others).

**Tables of addresses** are `name: ADDRS a, b, ...` (qwords in memory, four bytes each in the file,
filled at the start), or 16-bit distances where one place uses them (`JUMPS`, `sys/x86.inc`), or
`RVA` dwords. A `dq label` takes eight bytes, and the first one brings the relocations back:
`test/memtest.py` finds it. A table's beginning and its end are written `name: ADDRS` too, never as
a plain label, which would stand in another section. Every field of such a table has eight bytes,
numbers (`NUMS`) included: a structure that describes an entry has `resq` fields only, and the macro
that makes an entry ends with `FITS`, which has the assembler compare the two.

**A program or test library** that links a module with `ADDRS` needs `ptrs.obj` and a call of
`ptrs_start` before anything else, one with `WSTR` also `wtext.obj` and `wtext_start` (which calls
the first). b2r's `main` does both; a test library has one of them as its entry point (build.ps1).

**A routine that only a test or a tool calls** stands behind `FOR_TOOLS name`.

**The interface** cuts and paints by steps: [interface.md](interface.md) "How a page is written".

**A Vulkan function** that nothing has called so far joins the list in `gfx/vkload.asm`.

**A shader** needs nothing: `gfx/shrink.py` compiles it. A tool that reads SPIR-V has to go by the
members' offsets, since push constants that a shader doesn't read are gone from it.

### What may not be done for size

Hot code is the few thousand bytes that the profiler shows: [tuning.md](tuning.md) "Hot code" lists
them. There a shorter form can cost percents of a load, although it often runs fewer instructions.
Each of these did, and tuning.md says how much and why:

- a routine of a few instructions that is called, for those instructions in line;
- a loop for unrolled steps, and short tags for a full comparison;
- choices between the CPUs at every step of a routine that the kernel passes all the time;
- a branch on an address's bits for a `cmov`, and a jump through a table for the commonest case;
- a value computed from the floating-point status for jumps that the processor foresees;
- numbers read from a cache line that is seldom in use for constants, and `bts` on memory;
- a jump out of a routine that was called;
- fewer or more bytes in front of a hot routine, which move it within its cache line.

These cost nothing that shows: an end that thousands of routines share, as long as the interpreter's
dozen commonest instructions keep their own, and what is done once as the program starts.

## Checking a change

A change for size alone must not change what the program does, and most parts can be compared
exactly with the version before:

| part | what is compared |
|---|---|
| The accurate R3000 core | 1.2 billion cycles of the POWER Series' PROM, and 4 billion of IRIX 5.3's kernel (`-a`, `-c`, and `-h` for the guest's clock): the whole state at the end |
| The fast cores | The boot PROMs of the Crimson and both Onyxes on cycle time (`-f -c`), with the translator and without (`-T 0`): the whole state; the CPU tests' images ([r4k.md](r4k.md)) |
| The translator | The code of every block that two boots have in common, block by block |
| venice HLE and the raster stage | The draw records of all recordings, byte for byte |
| The GEs' translator | The translated code of a recording, byte for byte |
| Shaders | [tools/re/spvsame.py](../tools/re/spvsame.py): both versions as C++ on the same made-up data |
| The interface | Every page, dialog, menu and question that clicks lead to from six beginnings (windows of several sizes, three scalings): each window's place, each place that can be clicked, the picture. The files that each setting leaves when it is saved, and each new machine. IRIX in its tabs |
| Other forms of instructions, and nothing else | Both programs routine by routine, instruction by instruction, with names in place of addresses |
| A single routine | Old and new linked into one DLL and called with random arguments |
| Everything | Boots of the four machines, SGI's own diagnostics of the POWER Series' CPU boards, the tests of build.ps1 `-Test` |

A comparison has to show which two programs it ran, and has to fail when one of them ends early. For
one night this one's interface crashed as it started, unseen: a script made its pictures with the
old program twice. "No difference" also says only as much as the input reached: which of the
routine's instructions ran is counted first.

What a comparison doesn't show: a routine that seems unused can be the end of the one above it,
which runs into it. After a structure's layout or a register's meaning has changed, the other
modules that use it are looked for by name.

Speed is compared by the rules of [tuning.md](tuning.md) "Comparing two programs": both versions at
once and by turns on the same cores, in several layouts each. Where a load is slower, "Finding a
slowdown" there says how the cause is found.

## Measured and left alone

- **The shaders in one module** with several entry points: 18 KB less, but each pipeline would hand
  the driver all of it. Larger ifs as selections: 2 to 3 KB. Both need a look at a card's times
  first.
- **The renderer's Vulkan structures** as a list of what isn't 0, as the interface has them: 1.2 KB.
  They are written while drawing, and a mistake there can hang a graphics card.
- **Repeated pieces of code** that no one wrote as a routine: 21 KB in 1,270 kinds, nearly all in
  hot code or of a few bytes each.
- **Windows' functions looked up by the program itself** in place of the import table (9 KB), or its
  unwind table registered at run time: that is what malware does.

## What the assembler and the linker don't tell

- NASM 3.02 with `-g` ends with a fault, exit code 139 and no message, when a source has lines in
  two code sections, when a macro of an include file puts code into a second one, or when a
  bracketed data section stays the current one by mistake. `sys/hostcpu.inc` declares its section
  `.v3text$m` as data for that reason; `FOR_TOOLS` can't be used in the pipe's modules.
- Behind an `ADDRS` table, a `WSTR` or a `LOG` the current section is that of the last `section
  NAME`: after a bracketed `[section NAME]` it has to be said again.
- One label that isn't defined makes hundreds of errors, "changed during code generation". The line
  that says "not defined" names it.
- A macro's parameter that takes the rest of the line strips the braces off `{piece, number}`: such
  rows of the translator are written out.
- `link.exe` puts sections `NAME$a`, `NAME$b` together in the order of their last letters. The
  tables that are filled at the start rely on that: what is read and what is written lie in the same
  order.

## Open questions

- How fast other graphics cards than an RTX PRO 6000 run the shaders in their new form, and other
  processors than a Ryzen 9 9950X3D the code.

## Sources

- The include files' own heads: `sys/short.inc`, `sys/cold.inc`, `sys/ptrs.inc`, `sys/wtext.inc`,
  `sys/logf.inc`, `sys/x86.inc`, `ui/steps.inc`, `ui/ui.inc`, `ui/icons.inc`, `gfx/frag.inc`;
  `gfx/shrink.py`; [build.ps1](../build.ps1); [tools/sizes.py](../tools/sizes.py).
- Related: [tuning.md](tuning.md), [r4k.md](r4k.md), [r10k.md](r10k.md), [r3k.md](r3k.md),
  [system.md](system.md), [interface.md](interface.md), [re-renderer.md](re-renderer.md),
  [host-cpu.md](host-cpu.md).
