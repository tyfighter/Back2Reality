# Fast code: what costs time, and how a slowdown is found

A small part of B2R's code decides how fast it is. This page names that part and the load that shows
each piece of it. It says which forms of code have cost time there although they are shorter or look
better, how two versions are compared, and how the cause of a difference is found. Each rule stands
with the case that taught it. Most of them can't be seen in the code: the slower form often runs
fewer instructions.

Decision (Ty, 2026-12-29): what was learned about speed the hard way is written down where it can't
be forgotten or unlearned, as a comment at the code it holds for and here.

## Status

The figures are MEASURED on 2026-12-28 and 29 on an AMD Ryzen 9 9950X3D (Zen 5), unless a line says
otherwise. They come from the work that made the
program half as large ([size.md](size.md)). That put shorter forms into nearly all of the code, and
each one that cost time showed in the comparisons below and was undone. "1.02" is a load's time with
the change named, when it is 1 without.

No other processor has been measured. What stands here about calls, returns and cache lines may be
otherwise on Intel's or on older ones of AMD's.

## Hot code

| code | the load that shows it |
|---|---|
| Translated code: the templates of `r4k/r4kjit.asm` and `r4k/r4kopt.asm` | SPEC CPU2000 |
| The way from the interpreter back into it: `kj_fetch`, `k_next_lookup` | SPEC's floating point on the 4D/480 (CTC1), the boot PROMs |
| Reading and writing a device: `k_ld_dev`, `k_fetch_slow`, `k_st_dev`, the boards' bus routines | The boot PROMs, which run from their chip and wait by reading a clock |
| The address translation's slow way, `k_dslow`, `k_xlate`, `k_tlb_vsearch`; a program's TLB refill, `k_exc_regs`, `fx_refill` | crafty, ammp and vortex of SPEC; the system calls `brk` and `mmap` |
| Exceptions and Status: `k_status_changed`, `k_intreq`, `k_exc_set`, `k_dtlb_drop` | System calls: `getppid`, the shortest, writes Status five times, a `brk` 26 times |
| The interpreter's dozen commonest instructions: `DISPATCH`, "What the operations share" in `r4k/r4k.asm` | The boot PROMs, most of all without the translator (`-T 0`) |
| The accurate R3000 core's fused loop, `r3k/r3k.asm` | The 4D/480's PROM on cycle time |
| Drawing commands: `gfx/hle.asm`, `gfx/hlegl.asm`, the translated code of the CP and the GEs | Recordings through `getest` |
| The renderer on the CPU: `raster_word`, `raster_put`, `vk_draw` | Recordings through `gfxview`, with a stand-in for the driver |
| The shaders | Recordings on a graphics card |

All other code is cold. There the rules of [size.md](size.md) hold, and those below don't.

**Before such code is changed,** also only to tidy it: its comment and the rule here that it names.
**After it:** the load in the table with both programs at once, in four layouts, for a PROM eight
("Comparing two programs"). A change to cold code in front of hot code in the same module counts
too, since it moves what is behind it.

## Rules for hot code

### Calls that return at once

A routine of a few instructions that is called, in place of the same instructions in line, costs
some six cycles beyond them when its return follows the call by about five instructions or fewer. No
counter names the reason: the caches, the branch predictors, the decoder and the blocked loads show
the same figures. Only one counter rises, the cycles in which no decoded instruction is waiting.
Three hot ways had lost time to this:

| way | what it called | what that cost |
|---|---|---|
| The reading of a device: `k_ld_dev`, `k_fetch_slow` | `k_bus_time`, three instructions and a return | The boot PROMs of both Onyxes took 4.5 and 5.6% longer. One round of the loop with which they wait is some 270 host instructions in 75 cycles. It had two instructions more, and 10% more cycles |
| CTC1: `h_ctc1`, `k_fp_pin` | `k_cu1`, `k_rr`, `fp_traps` | SPEC's floating point on the 4D/480 took 1 to 2.4% longer (vpr 1.024, sixtrack 1.022, ammp 1.020, mesa 1.017). A MIPS I program sets the rounding mode twice for each conversion to an integer |
| IRIX's system calls | `k_drain`, `k_st_cycle`, `k_cu0`, `k_dtlb_drop`'s compare and others | A `brk` made 187 calls that return within nine instructions, for 87 before. On the 4D/480 it ran 60,000 instructions instead of 66,700 and still took 1.7% longer |

So a hot way has such a piece in line, as a macro: `CHECK_DUE`, `ST_CYCLE`, `UNLESS_OK`. A *jump* to
an end that several routines share is another matter: it cost nothing that could be measured, except
in the interpreter's commonest handlers (below). `callret.py` lists the calls that return at once
from a trace of single steps.

### Returns that don't match

The processor keeps a stack of its own with the addresses that returns will go to. A routine that
was called and is left by a jump leaves that stack one off, and every return behind it is foreseen
wrong. The end of a run was once reached that way, out of a routine that looked whether something
was due: 1 to 3% of a boot PROM's time. Hence `CHECK_DUE` in line in `r4k/r4k.asm`, whose two ways
out don't come back. For the same reason routines don't share a *beginning* that pushes the
registers and returns with the stack changed (INFERRED, not tried).

### The place in a cache line

Where a hot routine begins in its line of 64 bytes can be worth more than what stands in it.
`kj_fetch` moved with filler, against the place it had, on 2026-12-29:

| bytes from the line's beginning | the PROM of the Onyx with R10000s | with R4400s |
|---:|---:|---:|
| -12 | 0.959 | 0.980 |
| -8 | 0.963 | 0.989 |
| -4 | 0.968 | 0.987 |
| 0 | 0.939 | 0.988 |
| 4 | 0.962 | 0.977 |
| 8 | 0.974 | 0.998 |
| all others | 0.994 to 1.012 | 0.996 to 1.008 |

`k_ld_dev` at eight places gave 0.994 to 1.013 with R4400s, 0.998 to 1.018 with R10000s and 0.975 to
1.044 on the Crimson. Its line's beginning gave 1.000, 1.001 and 0.975. So `align 64` stands before
both. (NASM raises the section's alignment with it, so the linker keeps the place.)

- **Any change in front moves what is behind it.** A shorter CTC1 had moved `kj_fetch` by 42 bytes,
  and the two PROMs took 1.4 and 2.4% longer. A store's cycle count put in line then moved the
  second half of `r4k/r4k.asm` by 32, with 1% more. Neither change was slow itself. That half at
  eight places gave 1.000 to 1.054 with R10000s and 0.994 to 1.012 with R4400s.
- **Which routine it is** shows when half a line of filler goes before one routine after the other.
- `raster_word`, the renderer's hottest routine, is worth 3% of the renderer's time by its place:
  1.027 at the line's byte 0, 1.004 at 17, 0.997 at 32, 1.025 at 46 (gt5, venice JIT). It has no
  `align`, since the good place moves with the module's other routines.

### Searches

The TLB has 64 entries, and the search through them (`k_tlb_vsearch`) runs whenever the translation
cache doesn't have a page. Its forms, timed alone, in ticks of the time stamp counter:

| form | a search | in a chain, each waiting for the last |
|---|---:|---:|
| AVX-512, unrolled, the entries' 64-bit words (before) | 7.9 | 21.4 |
| AVX-512, unrolled, its results in mask registers | 8.6 | 21.5 |
| AVX-512, a loop | 10.1 | 23.7 |
| AVX2, unrolled, 520 bytes of code (before) | 14.1 | 27.7 |
| AVX2, sixteen entries a round (now) | 14.6 | 25.6 |
| AVX2, a loop of small steps | 19 | 31 |

- **No loop where the steps can be written out.** With a loop, and a branch for the even or odd
  page, a translation (`k_xlate`) took 113, 92 and 106 ticks on the R4000, the R10000 and the R3000.
  It takes 93, 87 and 87.
- **A first look at short tags is only as good as what it leaves over.** Tags of 16 bits made from
  the address, without the process's number, fitted into four cache lines. IRIX has the same few
  addresses mapped for dozens of processes at once, the stack and the shared libraries, so five to
  seven entries passed on average and up to 22. The search took 357 ns of a `brk` instead of 116,
  and IRIX's calls that map memory 3 to 5% longer. The comment beside it had said "as a rule the one
  entry, or nothing": that had been assumed, not measured.
- **What is left over isn't gone through in a loop** where it is one or none: no branch can foresee
  which.
- **What one caller needs isn't carried by all.** Both loops in the table had the mask that only a
  TLB write asks with. That one has a search of its own now (`k_tlb_msearch`).
- **What helps is having together what is compared.** The search now compares all of an entry, but
  from halves that lie side by side (`tlb_lhi`, `tlb_lvm`, `tlb_hhi`): ten cache lines, not sixteen.
- **A second copy of data has to be written wherever the first is.** One place had been forgotten
  (`k_tlb_clash`). Invalid entries went on matching, and to map and unmap four pages took 971 ns in
  `k_dtlb_drop`, not 384.

### Choices between the CPUs

One source serves the R3000, the R4000 and the R10000, and `UNLESS_R10K` and its like choose at run
time. One or two such choices on a way cost nothing that shows. But `k_status_changed` runs five
times in IRIX's shortest system call. With a choice at each step the kernel's way through it was 58
instructions, where each CPU's own routine had had 53, and the system calls of the Onyx with R4400s
took 2% longer. It now has a straight way for each case, 33 instructions, and is 7 bytes longer:
0.995.

These macros are tests: they change the flags. None of them goes between a compare and its jump.

### Branches that can't be foreseen

- **A choice by an address's bits** is a `cmov`: which page of a TLB entry's two is as good as
  random.
- **The commonest case goes before a jump through a table.** When the POWER Series' three boards
  became one module, their PROM took 7% longer: 565 of its 620 million bus accesses read a word of
  the PROM's chip, and each went through the table of devices. A compare and a jump of its own for
  that case, and a short way for a single word, brought it back (`sys/node.asm`). A second compare,
  for the next most common case, gained nothing.
- **Each of the commonest handlers has its own indirect jump** to the next one (below): the
  processor foresees by the jump's address.

### The floating-point status

- **MXCSR is tested by jumps that are foreseen; no value is computed from it.** To shift its flags
  into the guest's bits takes a chain of ten dependent instructions. Then CFC1, what the guest makes
  of the value, its CTC1 and the load of MXCSR all wait for every floating-point operation before
  them. With jumps nothing waits (`k_fcr31_in`): ammp went from 1.030 to 1.012 with that alone.
- **As a routine** the folding of these flags took 268 ms of the 11,344 that ammp and vortex took
  together, 45 more than was saved where it had stood in line.
- **CTC1 always loads MXCSR,** also when the rounding mode stays, because that clears the host's
  flags. Without it the guest hung.
- To load and store MXCSR only for runs that use it gains nothing: the operations are waited for
  somewhere.

### Numbers and tables in the cache

- **A constant that becomes a number in memory costs a cache line.** The numbers that differ between
  the CPUs stand in the order of their use, those of a TLB refill in the first line (`kc_t`,
  `r4k/r4k.inc`). While one of them came from a line that nothing else used, the exceptions' routine
  took 44 ms where it had taken 27.
- **An entry of a table that is searched all the time doesn't lie across two lines.** IRIX's refill
  handlers are compared whole, twelve words at once, at each refill of the R3000 (`fx_refill`).
  crafty makes 14 million refills in 4.3 seconds, and with the list across lines it took 64 ms
  longer, ammp 103. Each entry is one line now.
- **What one thread writes doesn't share a line with what another reads.** Variables that had come
  to lie together when an array between them went away made short replays of venice JIT up to 9%
  slower (2026-12-17, [perf-ledger.md](perf-ledger.md) section 25). `alignb 64` keeps them apart
  (`gfx/pipe.inc`). When variables move, each one's line is compared with the program before: on
  2026-12-28 that found six more modules.
- **A bit in memory** is set by load, `bts` and store: `bts` on memory is slow microcode.
- **A narrow store and then a wider load** of the same place makes the load wait.
- **A whole word goes to memory by `mov`,** not by a masked store.
- `pdep` and `pext` are slow on Zen 1 and 2 (known, not measured here), so only the R10000's way has
  them.

### The interpreter's handlers

An interpreted instruction takes some seven host cycles. So one call with its return and one jump
more are a third of a handler's time, and where many handlers shared one call and the last indirect
jump each took 15 to 20% longer. The first version with shared ends was half as large, and the three
boot PROMs took 5 to 18% longer with it. Without the translator the R4400s' took 8 to 11% longer and
the R10000s' 33%.

- **The commonest dozen have all of it in line, the others share.** Then nothing is lost: 1.00 with
  the translator, 0.983 to 0.986 without.
- **Which are common, a boot PROM says,** since it runs uncached and so here: LW 25% of the time, SW
  13, SLL (the NOP) 10, ADDIU 7, ADDU and BNE 4, BEQ 3, MTC0 2.3, LUI, SLTU, ANDI, JR, LBU, JAL 1 to
  1.5. The loads and stores need their ways to devices and uncached memory in line too.
- **Every place that dispatches has a dispatch of its own.** `k_cold` jumping to the one of
  `k_fetch_in` cost 9% without the translator.
- Once IRIX runs, all handlers together take 3 to 4% of an Onyx's boot.
- **In the accurate core** the same: ends may be shared if the commonest handler owns them. LBU,
  4.4% of the time in IRIX's kernel, has the shared load behind it, SB the shared store. While LBU
  jumped there too the core was 0.8% slower.

### Out of a block and back

- **The handler of an instruction that ends a translated block goes back through the fetch**
  (`k_next_lookup`), not to the next instruction (`NEXT`, `k_next`). Those interpret on until the
  next taken branch. A shorter CTC1 that did so made SPEC's floating point on the 4D/480 22% slower
  (ammp 1.40, apsi 1.23, vpr 1.19). The right way back made the same five programs faster than they
  had been, 0.970, mesa 0.86.
- **A look for interrupts is asked for only when one may have come.** After it the next block's own
  check fails first, and its way through `kj_late` is longer.
- **A condition that a hot loop can meet isn't a guard of its own,** which could only leave the
  block. The R3000's stores of bytes have the check for an armed 3-way transfer inside their
  template (`PARTC`), because the loops that feed the graphics run with it armed (INFERRED).

### Counting and timing from inside

A statistic costs what it measures. Two `rdtsc` around one bus access in 17 took 7% of a boot PROM's
time, 541 of 7,580 ms. Now one in 257 is timed (`PS_CALLS`, `sys/pstat.inc`).

## What gained nothing

Each was built and timed. Trying it again needs a new reason.

- Another order of the CPU structure's fields; two fields that lie 4 KiB apart moved from each
  other.
- The hot routines of the core side by side in the file, although a model of the caches had promised
  it.
- MXCSR left alone at the start and end of a run without floating point.
- No look into the translation cache for kseg0 and kseg1 in the slow way of loads (`k_dslow`).
- Ends of their own for the interpreter's branches, for SLL and for LD.
- A compare for the boards' second most common case before the jump through the table.
- For the Onyx with R4400s, whose PROM takes 1% longer than before: 16 bytes of filler behind
  `r4k/r4k.asm`, and the translator's memory begun 48 bytes later, which put the translated code
  back into its old places in the lines.

## What costs nothing

- **Shared ends of routines in cold code,** and small constants through the stack there
  ([size.md](size.md)).
- **Work done once at the start:** a start that ends at once took 6.56 ms and takes 6.50, with the
  tables of addresses filled in and the texts converted.
- **The translator's templates put together from pieces.** A block takes 3.7% longer to translate,
  and translating is 1.8% of an Onyx's boot. What the block runs is the same.
- **The interface's pages as rows of steps:** 0.95 to 1.07, of 0.1 to 0.3 ms a page.
- **Shaders that keep their functions,** with repeated expressions made into functions and small ifs
  into selections. On a graphics card 15 recordings took 0.978 of the time, none more than 1.003,
  and every frame buffer was the same to the bit ([perf-ledger.md](perf-ledger.md) section 39). The
  driver's compiler puts the functions in their places itself.

## Comparing two programs

"Measuring on this host" has the host, the profilers and their traps. For a difference of a few
percent:

1. **Both at once, by turns.** Several copies of the old and the new program run at the same time,
   each on a core of its own, and change cores after every round, so that each program had every
   core as often. The rounds are a multiple of the number of programs. The two halves of this
   processor have different L3 caches, and one core (mask 0x10000) has Windows' own work.
2. **Several layouts of each.** Where the code lies moves a boot PROM's time by 2 to 3% and SPEC's
   by 0.3%. `gapv.py` builds a version with random gaps between its modules: four builds of each for
   SPEC and system calls, eight for the PROMs.
3. **One layout can hide a loss.** One build of each version showed 0.6 to 1.1% in IRIX's system
   calls. Four of each showed 1.7 ± 0.3 and 2.0 ± 0.4%.
4. **The gaps are whole cache lines.** A difference that stays may still be a routine's place within
   its line: move it by 16, 32 and 48 bytes.
5. **An error is that of one comparison.** Separate ones of the same two programs gave 0.988, 0.996,
   1.012 and 1.013. Below 1% nothing is certain without repeating the whole of it.
6. **A round that scatters far more than the others was disturbed** (±6% where 1% is usual). It is
   repeated, not averaged.
7. **System calls on machines with many CPUs** differ by 5 to 17% between two rounds by chance.
   Eight machines with one CPU each decide.
8. **The guest does things of its own.** Without a display IRIX's xdm starts the X server again and
   again, some 20 s of CPU at random moments: `killall xdm` first. In one boot of 24, of either
   program, the loop that clears pages stays in the translator's first tier, and `mmap` is 10 to 15%
   slower. Where a hot loop is translated from is partly chance too: many runs, not the best one.
9. **The final program is measured, and not a test program for it.** Figures of an earlier build
   don't carry over. The renderer in the test viewer was 1.5% slower, and in `b2r.exe`'s layout it
   isn't.
10. **The state at the end proves the work was the same.** On cycle time (`-f`, `-c N`) a run
    repeats to the bit, so that state and time come from one run.
11. **A comparison says which two programs it ran, and fails when one ends early.** For a night one
    script compared the old program with itself.
12. **What waits isn't timed by the clock.** A page of the interface waits for the screen, so its
    thread's cycles are counted. When a program's two threads are forced onto one core, cycles and
    time can say the opposite of each other.

## Finding a slowdown

1. **Which part of the run?** Time by phase: the PROM, the boot, one program, one system call.
2. **Which routine there?** A profile of just that phase, by routine and by guest operation (`-z`,
   [tools.md](tools.md)). The two profiles cover the same *work*, not the same time. The test's own
   time stamps give the window.
3. **A whole path is summed, old against new.** A routine that has become two looks like a new cost
   ("from 0 to 106 ms").
4. **One round, side by side.** One pass of the loop, or one system call, is single-stepped in both
   programs and laid side by side (`trap.sh`, `trcmp.py`, `callret.py`).
5. **One change at a time,** each in four to eight layouts.

The processor's counters (AMD uProf) say what the cause isn't. For a whole core they scatter by up
to 14%, too much for a loss of 5%.

**An explanation isn't the cause until an experiment of its own has shown it.** These fitted what
had been seen, and were wrong:

| the loss | what looked like the cause | what refuted it |
|---|---|---|
| The Onyxes' boot PROMs, 5% | The hot code no longer fits the caches for decoded instructions. A model of them agreed with the counters | The hot routines side by side: no gain |
| The same | Loads that wait for a store; branches foreseen wrong | The counters for both were the same |
| The same | The profile named `ip19_rtc`, which nobody had changed, and that was taken for the profiler's mistake | It was a hint: the time went where that clock is read, 14 to 26 ms in the first 1,500 million cycles, and a round of that loop in single steps showed the call |
| SPEC's floating point | Two fields 4 KiB apart in the CPU's structure | Moved: no gain |
| System calls | A locked instruction in the interrupt controller | In a second profile it was gone: chance |
| The PROM of the Onyx with R4400s, 1% | One loop's place in the translated code | Put back into its old place: no gain. It is still unexplained |

## What to measure

- **Live frame rates are a poor instrument.** A guest program that misses a retrace waits for the
  next one, so rates come in steps of 60/n, and three programs at 60 end at 180. Host time a swap,
  the threads' busy times and the offline replay show what a change did.
- **Bit-identical offline first, live second.** Changes to the pipe are compared word for word with
  the serial pipe and the reference model before any live run ([re-threads.md](re-threads.md)
  "Checking a change").
- **Count what can go wrong.** A pipe bug once raised 26 GEF interrupts a frame that nothing
  counted. The exit statistics count GEF messages by code.
- **A thread's CPU time doesn't tell spinning from work.** The waits are timed (`pstat`), and the
  harness reads cycle counts.
- **Two busy threads must not share a core:** one logical processor per core (`mt_place`). The L3's
  size made no difference.
- **What the real machine could do** (GUESS): 8 GEs at 50 MHz run at most 400 M i860 cycles a
  second, about 140 ideas frames over all programs; eight 40 MHz R3000s at most 320 M instructions.
  So a target is host time, not frames a second.

## Measuring on this host

The host of every figure in these documents:
- an AMD Ryzen 9 9950X3D (Zen 5, family 1Ah model 44h): 16 cores, 32 logical processors, two CCDs.
  Logical processors 2n and 2n+1 are one core's two SMT threads. 0-15 are the CCD with the 96 MB
  L3, and 16-31 the one with 32 MB;
- an NVIDIA RTX PRO 6000;
- Windows 11 Pro for Workstations.

**Profiling.** `scripts/uprof.ps1 -Name NAME [-Proc b2r] [-Config tbp] [-Seconds 90]
[-Top 30]` attaches AMD uProf 5.3's CLI to the first process whose name starts with `-Proc`. It
writes `build\run\uprof\NAME\detail.csv` and folds it with `tools/uprof_lines.py` into source lines
and regions (the label above a line, and the macro it is in) in `summary.txt`. The report holds the
1000 hottest functions (`--cutoff 1000`), a section each; uprof_lines.py skips the sections of
modules without debug information. The regions come from the source files as they are
when the fold runs: a report of an older build is folded with `--src DIR`, DIR holding the sources
it was built from (`git archive`). `-ReportOnly` reports a session again. For IBS, use
`-Config ibs`, then `python tools/ibs_lines.py` `build\run\uprof\NAME\detail.csv`. The RealityEngine
loads have their own live and offline harness, `tools/perf` ([perf-ledger.md](perf-ledger.md)
"How a line is made"). The R4000's JIT has its own sampler, `-z` on the IP17 and IP19, with
`tools/r4kprof.py` ([tools.md](tools.md)).

**Pitfalls**, each met in practice:
1. **uProf 5.3's report generator asserts on `r3k/r3k.asm`**
   (`gtString::lineNumberFromCharacterIndex`). It then leaves that file's functions (`r3k_fused`,
   `r3k_fpu_op`) out of the line detail. With the file out of reach it reports every line from the
   PDB anyway. So `uprof.ps1` renames the files in `-Hide` (default `r3k\r3k.asm`) while the report
   runs, and `uprof_lines.py` reads the line text itself (2026-10-27).
2. **Without IBS the samples skid.** Under a hypervisor (Hyper-V, VBS) uProf has no IBS. A sample
   lands where the counter interrupt is taken, not on the instruction that caused it, so per-line
   event counts (`assess`) come out flat. Totals and the time profile can be used. With every
   hypervisor off (SVM off in firmware, VBS off), IBS op sampling has no skid.
3. **Shares in the time profile can be skid too.** The WB and MEM pending checks had 16% of the time
   profile but 10% of the IBS ops. Two attempts to make them cheaper made SPEC slower.
4. **uProf can't name code in a JIT's arena.** Without a profiling image it drops those samples. On
   the 3D load of 2026-11-07 the main thread then showed 74 s busy of 90 instead of 88, and the GEs
   looked like a few percent. The GEs' code needs an image matched to the trace (`build.ps1 -Aot`,
   `tools/perf/replay.py --dump`; [re-ge.md](re-ge.md#speed) "Profiling the GEs").
5. **The host drifts.** Within a session, `rate_run.sh` varies by about ±1% from run to run. But
   the same build took 108.8 s and, an hour later, 113.9 s (2026-10-27). The live loads also move
   between sessions with the GPU's state (perf-ledger.md "Conditions"). Compare builds in
   interleaved pairs, never against a number from earlier in the day: keep the old executable
   under another name, alternate the two, three pairs or more.
6. **Other work on the machine only ever slows a run,** single SPEC runs of one build by up to 2x.
   Hold the process to one logical processor per core (`tools/perf/affinity.ps1`, through
   `PERF_AFFINITY` or `SPEC_AFFINITY`; 0x55550000 is the 32 MB CCD) and compare the fastest of
   several interleaved runs (specab.py `--min`: [tools.md](tools.md)).
7. **Placement: one logical processor per core.** Held to one logical processor per core, the 3D
   load ran 29% more swaps for 29% less host CPU a swap. Held to both of each core's, it ran as
   unplaced, and the L3's size made no difference (perf-ledger.md section 6). Unplaced, the busy
   threads often share a core's SMT pair while other cores stand idle (INFERRED then; seen on
   2026-12-19, section 28). The emulator does this itself ([sys/mt.asm](../sys/mt.asm)
   "placement"). What a benchmark of your own runs beside it needs the same: a figure from several
   unplaced processes measures Windows' choice.
8. **Code placement moves other loads by 1-4%.** A change's predecessor, rebuilt with filler bytes
   where the change's code grew, was slower than the change on loads the change doesn't touch
   ([re-threads.md](re-threads.md#the-ges-on-workers) "Repeated broadcasts", perf-ledger.md section
   16). Build that control before believing a 1-4% difference on a load a change shouldn't reach.
   Every executable is linked whole (`/incremental:no`): an incremental relink keeps the earlier
   layout, so that a build's placement depended on the builds before it. The everyday control is an
   average over several layouts of both ("Comparing two programs"). The fullest lays both builds out
   alike, filler before each function in whichever build reaches it sooner until every function and
   data symbol has one address. Data's placement does it too: in one build of getest a pointer every
   GE worker read for each word it sent shared a cache line with raster.asm's count of records,
   which the pipe thread writes: 3.5% on load3d through venice JIT (2026-12-09; the workers call the
   routine directly since). The cheapest control, when the change is a call to something new: the
   new executable itself with that call's five bytes made a NOP (2026-12-19, perf-ledger.md section
   30: two ordinary builds differed by nothing, the two alike in layout by 1.6%).
9. **Live frame rates come in steps.** The guest swaps on retraces, so a program runs at 60/n swaps
   a second, and a gain that doesn't reach the next step shows nothing. Read the host time a swap,
   the threads' busy times and the offline replay's time instead (perf-ledger.md).
10. **Windows' thread times are charged a clock tick at a time.** On the Crimson's bursty desktop
    they came out at anywhere from a tenth to twice the real work. The harness reads
    each thread's cycle count (`QueryThreadCycleTime` in `tools/perf/thr_sample.ps1`;
    perf-ledger.md section 13).
11. **A macro from an include file takes that file's lines.** NASM's CodeView line table keeps a
    block of lines a source file, so the line of a macro defined in an include file also covered
    the code after its expansion, up to that file's next line: profiles charged a caller's
    instructions to `FIELD` (sys/x86.inc) and `PS_TSC` (sys/pstat.inc), and a debugger stepped
    into the wrong file. The code macros in include files are `.nolist`, which gives an expansion
    the line that invokes it (checked with `nasm -f dbg`, 2026-12-09).
12. **One file's copies run at different speeds.** Windows loads an executable file at one address,
    chosen at random, until the machine restarts (INFERRED: ASLR), and the address alone can move a
    time: one build of `rerast` drew ideas3's stream in 28-31 s from one file and 39 s from another
    (2026-12-09). When two builds differ by more than the change explains, time fresh copies of
    both.

## Open questions

- Why a call that returns at once costs six cycles on Zen 5, and whether other processors lose them
  too. No Intel processor has been measured, and none of AMD's before Zen 5.
- What makes the boot PROM of the Onyx with R4400s 15 ms longer than before the size work.
- Whether other hot routines than `kj_fetch` and `k_ld_dev` gain by `align 64`. Only those two and
  `raster_word` were moved byte by byte.

## Sources

- The code's own comments: `r4k/r4k.asm`, `r4k/r4kmmu.asm`, `r4k/r4kfpu.asm`, `r4k/r4k.inc`,
  `r4k/r4kjit.asm`, `r3k/r3k.asm`, `r3k/r3kfast.asm`, `sys/node.asm`, `sys/pstat.inc`,
  `sys/cold.inc`, `gfx/raster.asm`, `gfx/pipe.inc`, `gfx/shrink.py`.
- The measurements: [perf-ledger.md](perf-ledger.md) section 39, and section 25 for the shared cache
  line.
- The scripts named here are in `build/old/size` and `build/old/size/tl`, outside the repository;
  `README.txt` there says how each is used.
- Related: [size.md](size.md), [r4k.md](r4k.md), [r10k.md](r10k.md), [r3k.md](r3k.md),
  [host-cpu.md](host-cpu.md), [re-threads.md](re-threads.md#the-ges-on-workers) for the threads of
  the GEs.
