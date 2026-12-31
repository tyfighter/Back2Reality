# The fast core

The R3000 core that runs IRIX on the Power Series machines: an architectural model of the R3000 and
the R3010 with no pipeline and no caches, one cycle per instruction plus the bus's latencies, run
from decoded copies of memory pages and, for hot code, from a page JIT. It is the core that runs the
R4000 ([r4k.md](r4k.md)), told that its CPU is an R3000 ([r10k.md](r10k.md) "One core for three
CPUs"): what that document says of decoded pages, blocks and the translation cache holds here, and
this one has what the R3000 needs of its own and what stands around the core. The boot PROM runs on
the cycle-accurate core ([r3k.md](r3k.md)), and the run loop switches to this one once the kernel
runs ("The hybrid switch").

| file | what |
|---|---|
| [r3k/r3kcore.inc](../r3k/r3kcore.inc) | The specification: what the core does otherwise for an R3000 than [r4k/r4k.inc](../r4k/r4k.inc) says, by that file's section numbers |
| [r4k.asm](../r4k/r4k.asm), [r4kdec.asm](../r4k/r4kdec.asm), [r4kmmu.asm](../r4k/r4kmmu.asm), [r4kfpu.asm](../r4k/r4kfpu.asm), [r4kjit.asm](../r4k/r4kjit.asm), [r4kopt.asm](../r4k/r4kopt.asm) | The run loop, the decoded pages, the TLB and CP0, the FPU, the page JIT and its second tier. One build for the three CPUs; what only the R3000 needs is asked for as it runs (`IF_R3K`, [r10k.md](r10k.md) "One core for three CPUs") |
| [r3k/r3kcache.asm](../r3k/r3kcache.asm) | Isolated caches (Status.IsC), in the place of the R4000's cache model |
| [r3k/r3kfast.asm](../r3k/r3kfast.asm) | What the system calls, `r3k_fx_*`: section 14 of [r3k/r3k.inc](../r3k/r3k.inc) says what each does |
| [sys/fxidle.asm](../sys/fxidle.asm), `fast_switch` in [host/b2r.asm](../host/b2r.asm) | Idle CPUs; the switch from the accurate core |

- Decision (Ty, 2026-11-08): cycle accuracy, the cache and bus models and the "threads last" rule
  are lifted to make IRIX faster. The accurate core stays as it is: it is the deterministic
  reference, which the corpus matrix, A/B runs and hang replays use.
- Decision (Ty, 2026-11-09): the fast core with its page JIT is the default; the accurate core
  stays, frozen, as the debugging path (`-a`).
- Decision (Ty, 2026-12-23): one MIPS core serves the R3000, the R4000 and the R10000.

## Status

- **The default** on every R3000 board (`-O`; `-a` turns it off), with the page JIT (`-T 8`) and its
  second tier.
- **The directed tests** (`r3ktest -F`, 41 images): 29 pass, 11 fail and 1 is skipped (the other
  build's partial-store test). Every failure is something the fast core drops ("What it keeps and
  what it drops"), and `-F -J`, `-F -R` and `-F -J -R` give the same ("Testing").
- **Random programs** without those differences, and the directed tests that pass: 17,570 runs, none
  failed; with a region from every block 1.36 million regions in 20,184 images, none failed
  ("Testing").
- **SPEC CPU2000**, the 21 programs that can be built for it: the outputs' checksums are the old
  build's, and with the interpreter doing every region again no difference was found
  ([r4k.md](r4k.md) "SPEC CPU2000 as the load").
- **IRIX 5.3** has run on it without a window on the 4D/480, with a thread a CPU and on one thread:
  - [tools/cputest](../tools/cputest/README.md) on eight CPUs: no byte lost beside other CPUs'
    stores, no replaced code run in 14 to 24 million calls;
  - SPEC's rate set, 48 of 48 copies valid;
  - X's desktop after a real login, with two GL programs, on SGI's microcode and on venice HLE;
  - Performer's `perfly` on eight CPUs, started again and again. The first version of this core
    panicked IRIX there within a minute ("What it keeps and what it drops", the fetch);
  - restarts (`init 6`) and shutdowns through the PROM.

  Also a 4D/240, a 4D/340 and an IP15 with one and two CPUs to the login, and with `-y -x`, `-z`,
  `-E -A`, `-Q`, `-f` and `-B`.
- **In a window** on the graphics card: a session by hand on the 4D/480, three minutes from start to
  shutdown, under Vulkan's validation layer, whose log stayed empty. Not yet: a long session.
- **Speed:** twice as fast on SPEC CPU2000 as before the second tier ("Speed").

## What it keeps and what it drops

Kept:
- **Architecture.** Every instruction's semantics, the TLB, exceptions and their priority
  between instructions, COP0, and the R3010's values and exceptions.
- **Devices.** They are reached through the same `bus_read` / `bus_write` callbacks as from the
  accurate core, so bus errors, the SBCC, the MPSR, the 8254, the DUARTs and the 3-way trigger
  behave as there.
- **Cache isolation.** While Status.IsC is set, loads and stores go to the cache arrays with the
  accurate core's isolated rules ("Cache isolation" below). IRIX sizes and flushes its caches this
  way. INFERRED: it needs the answers it gets from them.
- **The MHz.** One cycle per instruction, plus `rd_lat` and the bus's extra latency for every device
  read and every uncached fetch from outside RAM and the ROM window (the PROM's instructions run from
  decoded pages, like RAM's: "Decoded pages and memory"). A fetch at a kseg0 address takes its one
  cycle wherever it goes, since the R3000 has it in its I-cache. Stores outside RAM still pass through
  a write buffer: each completes `wr_lat` after the one before it, and the next read outside RAM waits
  for them. That is the shape of IRIX's clock measurement (t_calib.s: a store starts the 8254, an
  uncached read drains the buffer, 1026 instructions, a store latches it), which the fast core gets
  exactly, and of the IO3 monitor's, whose loop runs at a cached alias of RAM (t_calib_prom.s). Stores
  to RAM aren't counted.

Dropped:
- **The pipeline.**
  - A load's value is visible to the next instruction. On the R3000 the load delay slot sees
    the old value. Compilers and IRIX's assembler never read a loaded register in the delay
    slot. INFERRED, not checked against every hand-written routine.
  - MTC0, MFC0 and MFC1/CFC1 take effect at once, not at WB. One exception, kept because the
    outcome is visible: an interrupt that an MTC0 raises (Cause.Sw, or unmasking in Status) is
    not taken before the instruction after the MTC0, as on the R3000 (mtc0_exc.s).
  - The R3010's interlocks: each of its operations takes one cycle.
- **Caches, write buffers, streaming and write grants.** Memory is RAM, read and written in
  place. Status.CM is only set by isolated loads. SwC without IsC changes nothing. PZ and parity
  are not modelled. The PROM's cache and parity diagnostics run on the accurate core ("The hybrid
  switch").
- **Interrupt timing.** Interrupts are sampled before an instruction at a *check*: at the end of
  a run slice, after every device access, after MTC0 and RFE, after a change of the R3010's
  interrupt, and at a run's start. An
  instruction that would fault on its own may now take the interrupt first. Both orders are
  legal outcomes for an OS: the handler returns to the same instruction. The fetch is the
  exception: whatever is taken, the instruction at EPC has been fetched before it, so its page is in
  the TLB. IRIX 5.3 depends on that at every interrupt out of user mode ([r4k.md](r4k.md) "The fetch
  goes first"; fetch_int.s case A, epc_fetch.s).
- **A run's exact end.** A block may run past the end of a run by its own length, unless `-y` says
  otherwise ([r4k.md](r4k.md) "Time: exact in the tests, soft in the system").
- **FCR31.Cause after a translated operation.** An R3010 operation in a block leaves Cause as it
  was, and one that the block hands to the interpreter may have set Flags.I before, as on the R4000
  ([r4k.md](r4k.md) "COP1 in blocks"). An operation that traps is the interpreter's and exact, so
  the handler of a trap reads what the hardware would show it. GUESS, as there: nothing else reads
  Cause.
- **Determinism once threaded** ([cpu-threads.md](cpu-threads.md): the default with several CPUs on
  the host's time, `--one-thread` turns it off). The accurate core stays deterministic.

## Interface

r3k.inc section 14 (Win64 ABI) says what each does exactly:

| call | what it does |
|---|---|
| `void r3k_fx_ctx(void *ctx, u64 bytes, u64 ram_size)` | Makes the shared part in `bytes` of zeroed memory (at least `R3K_FX_MIN_BYTES`, 8 MiB, plus 9 bytes per 4 KiB of RAM): `fx_ctx_t`, the CPUs' `r4k_t`, the core's context with the decoded pages. |
| `void r3k_fx_init(r3k_t *cpu, void *ctx)` | Attaches a CPU (at most `FX_MAXCPU`, 16), after `r3k_reset`. |
| `u64 r3k_fx_run(r3k_t *cpu, u64 cycles)` | As `r3k_run`, on the fast core. |
| `int r3k_fx_settle(r3k_t *cpu)` | Accurate → fast at an instruction boundary: the cycles it took, or -1 if it found none within `FX_SETTLE_MAX` (100000). |
| `void r3k_fx_in(r3k_t *cpu)`, `void r3k_fx_tlb(r3k_t *cpu)` | The whole state of the `r3k_t` to the core; the core's TLB to the `r3k_t`. |
| `void r3k_fx_written(void *ctx, u64 pa, u64 bytes)` | Memory changed behind the CPUs (DMA): decoded words there are decoded again before they run, and CPUs that watch a line there wake. |
| `void r3k_fx_jit(void *ctx, void *mem, u64 bytes, u32 hot)`, `void r3k_fx_soft(void *ctx, u32 on)` | The page JIT's executable memory and its threshold; blocks may end late (`-y` leaves it out). |
| `void r3k_fx_rom(void *ctx, void *host, u32 pa, u32 bytes)` | A read-only window the CPUs run code from (the boot PROM), at most 2 MiB. |
| `void r3k_fx_threads(void *ctx, u32 on)`, `void r3k_fx_flush(void *ctx)`, `void r3k_fx_watched(void *ctx)` | The CPUs run at once; every decoded page and block goes, with no CPU inside a run; a page is watched ("Idle CPUs (fxidle)"). |
| `u64 r3k_fx_stats(void *ctx)`, `r4k_ctx_t *r3k_fx_core(void *ctx)` | The statistics brought up to date; the core's own context, for `-z`'s profiler. |

**The system sees an `r3k_t`**, whichever core runs it: the boards read and write its fields between
runs and in their callbacks. Behind it each CPU has an `r4k_t` (`r3k_t.fx_cpu`). `r3k_fx_run` takes
over what the boards may have changed since the last run (the cycle, the pins, `fx_partial`), runs,
and leaves the CPU's whole state in the `r3k_t` but for the TLB, some 0.1 us each time. The TLB is
brought over by `r3k_fx_tlb` when something wants to read it: an idle probe, the report at the end.
The bus callbacks get the `r3k_t`.

The CPU's resting state between runs is architectural only:
- `fetch_pc` is the next instruction;
- `fx_ds` says whether that instruction is in a delay slot (1), and whether the branch was taken
  (3, then `fx_target` is where it went).

The accurate core's latches are not used. Going back from fast to accurate is not supported.

**What it changes for the other two CPUs:** nothing. The object files of the R4000's and the
R10000's build are the same, byte for byte, with the R3000's parts in the source and without them
(2026-12-23).

## The hybrid switch

`b2r -O`, the default; `-a` keeps the accurate core throughout. (-F was taken: the frame buffer
dump.) The PROM's power-on diagnostics test the caches, parity and the L2 through their diagnostic
windows, so the PROM runs on the accurate core. When CPU 0 has had Status.BEV clear and its pc in
kseg0 for `FAST_ROUNDS` (256) rounds in a row (sash or the kernel; GUESS: a diagnostic that sets
RAM vectors for a moment doesn't last that long), the run loop calls `fast_switch`
(host/b2r.asm), which:
1. makes the shared context (`r3k_fx_ctx`: 9 bytes per RAM page, 64 MiB for decoded pages and 8 MiB
   more for each CPU past the first), says that blocks may end late unless `-y` (`r3k_fx_soft`), and
   gives it the page JIT's memory unless `-T 0` (`r3k_fx_jit`: 256 MiB, 16 MiB for each CPU past
   the first and 8 for the translator's own tables, at the `-T` threshold) and the boot PROM as its
   ROM window (`r3k_fx_rom`);
2. settles every CPU (`r3k_fx_settle`); a CPU that won't settle ends the run, since the CPUs
   settled before it can't go on on the accurate core either;
3. on boards with the L2 model, writes each L2 back to RAM and empties it (`l2_flush`), revoking
   every write grant;
4. attaches every CPU to the context (`r3k_fx_init`), with `fx_partial` from its 3-way state;
5. attaches the IRIX fixes (`irixfix_attach`, unless `-x`: [irix-fixes.md](irix-fixes.md)), which
   are called when code first runs in a page (`fx_ctx_t.page_fn`);
6. sets `g_fx_ctx`: the run loop calls `r3k_fx_run` from then on (`fxi_skip` instead of
   `idle_skip`: "Idle CPUs"), and starts the CPUs' threads, where they have them, once IRIX has every
   CPU ([cpu-threads.md](cpu-threads.md#threads)).

From then on:
- `l2_dma` does nothing (the L2s stay empty). Every device that writes RAM (SCSI DMA, the VME
  loopback, the LANCE, the MPG's ODMA) calls `l2_written` once its data is there, which calls
  `r3k_fx_written`.
- node.asm's `TW_FX` copies "3-way armed" (`tw2 & 6`) into `fx_partial` after every change, so
  the transfer's two special partial writes reach `node_bus_write` and the rest stay in RAM.
- CPUs still in the PROM's slave loop run it from decoded ROM pages, and in blocks, until the kernel
  starts them.

`r3k_fx_settle` steps the accurate core one cycle at a time until:
- L_mem and L_wb are empty;
- L_alu holds a real instruction that is not in a delay slot.

Then `fetch_pc = alu_pc` is a clean boundary.

## Testing

**`r3ktest -F`** runs every test image on the fast core from reset. Registers, memory, COP0, FGRs
and the halt code are checked; cycles, instret and Status.CM (in COP0) are not. `-J` adds the page
JIT, translating at a pc's first fetch, and then FCR31's Cause and Flags.I aren't checked either;
`-R` the native refills for IRIX's UTLB handler (test/cases/utlb_native.s holds it word for word).
On 2026-12-27, 29 of the 41 directed tests pass and 1 is skipped; every failure is something listed
under Dropped:
- Status.CM kept in memory or a register: dbe_cached, fetch_int, user_tlb;
- cache contents: cache_miss_bit (a cached load hits a line an isolated store made), isolate,
  isolate_uncached (code runs from the I-cache);
- interrupt timing: fetch_int cases B-E (the Int is taken ahead of a SYSCALL, an overflow, a data
  TLBL or a CpU; case A, the fetch fault, matches);
- the load delay slot: load_delay;
- parity / PZ: parity;
- the R3000's FPU timing: fpu_values, t_fpu (MFC1's delay slot; C reaching BC1 two cycles after
  the compare);
- Random, which counts cycles: t_random.

**The fast corpus.** `python test/gen/fuzz.py DIR --fast --profile all` writes programs without
those differences (see its docstring), still checked against refmodel.py, which the accurate core
passes too.

**All of it at once:** `sh tools/r3kcorpus.sh` makes sets of random programs in build/corpus/r3000,
if they aren't there, and runs them and the directed tests above that the fast core can pass, on the
interpreter and the JIT, with IRIX's refill handler, in slices and with RAM through the bus: 17,570
runs, none failed, in 12 s (2026-12-27). Programs with mapped memory are among them.

**The second tier** ([r4k.md](r4k.md) "The second tier: regions"): `python tools/kocorpus.py r3000`
runs the JIT's sets with a region from every block, 192 runs with 1.4 million regions, in 2 s; none
failed (2026-12-25). `r3ktest` has the options for it that `r4ktest` has: `-K`, `-Kf`, `-KN`, `-LN`
and `-S`.

**The R4000's corpus** tests the same source as well ([r4k.md](r4k.md) "Tests"), and
[tools/cputest](../tools/cputest/README.md) what only several CPUs at once can show.

## Decoded pages and memory

[r4k.md](r4k.md) "What it is" and "Translation and refills" describe the decoded pages, the fetch
window and the translation cache, and r4k.inc sections 10 to 15 their layout. The R3000's:

- **A page** is one of 4 KiB: 1,024 decoded records with the JIT's block table and cover map, some
  20 KiB, from an arena that the CPUs share. When it is full every page is dropped and decoding
  starts again.
- **Stores.** A byte of `code[]` a page says whether it has a decoded copy (`FXC_CODE`) and whether
  an idle CPU watches a line in it (`FXC_WATCH`). A store to such a page marks the stored word's
  record stale, or wakes the CPUs that watch its line. A stale record is decoded again when it is
  run (where the CPUs have threads, under the context's lock: [cpu-threads.md](cpu-threads.md)). DMA
  does the same through `r3k_fx_written`. A store in a block or through the translation cache looks
  at `code[]` only where the page's slot has no store key: for a page of either kind.
- **Pages that have become data** lose their copy after 256 stores to words that were stale already
  ([r4k.md](r4k.md) "Stale data pages"). On the 4D/480, pages that had once held code took stores at
  1.14 to 1.28 ns each before the fast core did this, others 0.88 (2026-12-19; `reuse.c` in
  [tools/cputest](../tools/cputest/README.md)).
- **The ROM window** (`r3k_fx_rom`), the boot PROM, is decoded and translated like RAM, so that
  after IRIX has shut down the PROM doesn't run a word at a time through `bus_read`, and CPUs that
  wait in the PROM's slave loop run in blocks. Its pages never go stale: stores there go to the bus.
- **Other fetches outside RAM** read one word at a time through `bus_read`. They are slow for the
  host, and rare once IRIX runs: the IO3 monitor's code at `DIRECT_MEM` is one ("Open questions").
  For the guest the uncached ones cost `rd_lat`, those at kseg0 addresses nothing more than one from
  RAM. That matters after an IRIX shutdown: the monitor of a 4D/480 times 1,026 instructions at
  0x90661430 with the 8254 and enters a CPU only if they take 20 to 400 of its ticks. At 40 MHz they
  take 94; with `rd_lat` for each fetch they took 662 (computed), its `hinv` had no CPUs, and
  "Install System Software" said "Unable to determine cpu board type".
- **Addresses.** kuseg and kseg2 are translated by the TLB's 64 entries, kseg0 and kseg1 are the low
  512 MiB, and what a slot of the translation cache holds is entered by `k_xlate` for each kind. The
  ASID is in bits 11:6 of a slot's key, as it is in EntryHi. A lookup that matched more than one
  entry isn't cached, and sets Status.TS only where the entries differ
  ([irix-tlb.md](irix-tlb.md#two-identical-entries-for-one-page)).
- **A kuseg miss** is refilled by the core itself when the UTLB vector holds a handler that the
  system lists (r3kfast.asm `fx_refill`, `fx_ctx_t.refill`): IRIX's, from sys/irixfix.asm. It leaves
  what the exception, the handler and its RFE would leave, with their cycles counted, and a block
  goes on behind it ([r4k.md](r4k.md) "Loads and stores that miss"). A double miss is left to the
  guest's handler ([irix-tlb.md](irix-tlb.md)). `-x` turns it off. The translations that the R4000's
  core keeps past a TLB write ("Kept translations") aren't used here: what they rest on is how IRIX
  6 changes its page tables, and 5.3's hasn't been looked at.
- **RAM** (pa below `fx_ram_size`) is read and written in place, as host-native words: bytes and
  halfwords at `pa ^ 3` and `pa ^ 2`. Everything else is `bus_read` and `bus_write`, with a store's
  data in its host lanes and its byte enables.
- **Partial stores while a 3-way transfer is armed.** While `fx_partial` is set, stores of a part of
  a word to RAM go to `bus_write` too, which turns them into graphics transfers.

### Cache isolation

While Status.IsC is set the loop has a dispatch table whose loads and stores are the isolated ones
(r3kcache.asm), and runs no block. They use the D-cache, or the I-cache when SwC is set:
- a load reads the entry's word whatever its tag, and sets CM if the tag differs;
- a cached SW writes the tag and the word;
- a cached partial store clears the tag;
- an uncached store goes nowhere.

The arrays are the accurate core's.

## Idle CPUs (fxidle)

IRIX keeps its idle CPUs spinning in the kernel's idle loop; without an idle scheme each of the
4D/480's idle CPUs would take a full share of the host. The accurate core's scheme
(sys/idle.asm) watches the pipeline latches and the L1/L2 models, which the fast core doesn't
have, so the fast core has its own, sys/fxidle.asm. Nothing in it knows IRIX. `-I` emulates idle
CPUs too (both schemes off).

- **Finding one.** After a quantum, a CPU not waiting out a backoff is probed: stepped one
  instruction at a time (up to `PROBE_STEPS`, 2048) with a snapshot of its architectural state each
  time the pc comes back to the first one. A load's line is recorded (up to `PROBE_LINES`, 32); a
  store is allowed only if it is silent (it writes what memory holds); anything outside RAM,
  SWL/SWR, COP2/3 memory operations or an exception means not idle, as does user-mode code. When
  a snapshot repeats, the CPU is in a loop whose only inputs are the lines it read: it is idle. A
  probe that fails backs off (twice as many quanta before the next, up to `BACKOFF_MAX`, 4096).
- **Watching.** The lines go in the context's watch list (`wlines`, up to `FX_WLINES`, 256; their
  pages marked `FXC_WATCH` in `code[]`), each with a mask of the CPUs watching it (`wmask`). A store
  that has a store key for such a page wouldn't look, so `r3k_fx_watched` takes the keys away and
  waits for the runs that may still have one ([cpu-threads.md](cpu-threads.md) "Watched lines").
- **Waking.** A CPU store or IO write to a listed line ORs that mask into `wake`, and only those
  CPUs run again. A CPU also wakes when an interrupt is requested or its pins change. A CPU that
  wakes for any reason leaves the list, and lists its lines again when the next probe finds its
  loop. That matters for IRIX: idle() stores 1 to the CPU's own per-CPU flag on entry, a line its
  last idle loop watched, so a woken CPU that stayed listed would be woken again by its own store
  at every return to idle. The first version kept woken CPUs listed and woke every CPU on any
  wake, so every return to idle woke all eight (notes).
- An idle CPU's clock moves on by the quantum without running it (the run loop counts the cycles
  as bubbles), so it wakes up to a quantum late: timing, not behaviour.
- `-P` prints `fxidle:` lines with the causes. With `-M` the same code runs on every CPU's thread
  at once ([cpu-threads.md](cpu-threads.md) "Idle CPUs (fxidle)").

## The page JIT

[r4k.md](r4k.md) "The page JIT" describes it: blocks keyed by decoded page, templates, how blocks
end and go on in each other, the exits, stores to devices from a block, code that changes. On by
default: `-T N` translates a block at the Nth time execution comes to its first pc (8, `JIT_HOT`;
`-T 0` turns it off), into 256 MiB of executable memory and 16 MiB more for each CPU past the first.
`r3ktest -F -J` runs the test images with it at N = 1. Why blocks at all: uProf put 35% of SPEC
CINT92's time in the interpreter's dispatch and operand decode and 25% in its address translation
(2026-11-08); a block has the operands, the offsets and the pc built in, and probes the translation
cache in line.

**The second tier** ([r4k.md](r4k.md) "The second tier: regions") is the R3000's too. Two things had
to come first, both under IRIX only (`-x` leaves them out):
- **Late slots** ([irix-tlb.md](irix-tlb.md) "What a refill throws out: late slots"). With 64
  entries of one 4 KB page each, a program with more than 256 KB of code and data lives in refills.
- **The IEEE results** (`fp_ieee`, [r4k.md](r4k.md) "COP1 in blocks"): what IRIX's kernel would
  compute after the FPU's trap the emulator gives at once, and only then regions have floating
  point. CONFIRMED for IRIX 5.3's kernel (2026-12-25, [fpe.c](../tools/cputest/fpe.c)): of 384,000
  results in all rounding modes 9 differ, products a little above half of the smallest denormal, for
  which IRIX gives 0 and IEEE 754 the denormal; no flag differs.

What the R3000's blocks have of their own:

- **MIPS I's instructions**, with LWL, LWR, SWL and SWR, and the R3010's: its moves, loads and
  stores, BC1F and BC1T, ADD SUB MUL DIV ABS MOV NEG, CVT.S CVT.D CVT.W and the compares
  ([r4k.md](r4k.md) "COP1 in blocks"). An operation leaves the block also where the one before has
  left Cause.E, whose interrupt it ends.
- **MFC0** of every register there is but Random, which counts cycles.
- **MTC0** to Index, EntryLo, Context and EntryHi, and to Status where only IEc, the mask, the older
  two pairs of KU and IE and the CU bits change and no interrupt that waits gets through: what
  IRIX's system calls and locks write. Any other write of Status and one to Cause end the block, and
  the loop does them.
- **RFE** in the delay slot of the jump that ends a block, `jr k0` and `rfe`, where kernels have it.
  An interrupt that is due then is taken at the target.
- **The interpreter's:** TLBWI, TLBWR, TLBP and TLBR; CFC1 and CTC1; SYSCALL and BREAK; COP2 and
  COP3; an RFE anywhere else.
- **Partial stores** look at `fx_partial` as they run.
- **A block isn't entered** in a delay slot nor while the caches are isolated.

**Nothing is kept from run to run.** Decision (Ty, 2026-12-23): no cache of translated code on disk.
One that kept the PROM's, the kernels' and the RealityEngine's blocks never saved any time that
could be measured.

**The profiler** (`-z`, [tools.md](tools.md)) samples it as it does the R4000's.

## Speed

**SPEC CPU2000 with the second tier** (2026-12-25): the 21 programs that IRIX 5.3
can run, test inputs, one after another, take 100.3 s of the host's before and 49.8 after on two
CPUs with threads, 2.02 times as fast, and 94.7 and 49.6 on one. With the regions turned off the two
CPUs take 86.9 s. That part of the gain is the kept translations of refills
([irix-tlb.md](irix-tlb.md) "late slots") and longer runs of a CPU at a time. The regions do the
rest, and for floating point they need the IEEE results that IRIX 5.3 gives. [r4k.md](r4k.md) "SPEC
CPU2000 as the load" has the other machines, [perf-ledger.md](perf-ledger.md) section 38 the
programs.

**Before the second tier** (IRIX 5.3, 2026-12-23; [perf-ledger.md](perf-ledger.md) section 37 has
the rest, and the core before this one beside it):

| load | |
|---|---|
| SPEC92 on one CPU, s: li / tomcatv / doduc twice / alvinn | 1.75 / 1.25 / 1.99 / 3.48 |
| eight copies of SPEC's rate set on eight CPUs, s | 17.9 |
| system calls, us: `getppid` / `stat` / `fork` | 0.34 / 5.9 / 77 |
| two processes in turns / `fork` and `exec`, us | 12.9 / 347 |
| the CPUs' time for a 3D load that keeps up with a 240 Hz retrace, ms a second | 61 |
| from the start to the login, s: a thread a CPU / one thread | 24.6 / 26.7 |

From the start to the login prompt it is bound by the guest's own time. Against the accurate core
only the fast core before this one was measured: 1.5 to 3.6 times as fast on SPEC92's rate set
(2026-11-10), which takes this one 17.9 s where that one took 44.3.

## Open questions

- **A long session** hasn't been had with it yet.
- **CPU writes through DIRECT_MEM or TOPMEM** reach RAM through node.asm without marking
  decoded words stale. IRIX's code doesn't run from pages written that way. INFERRED.
- **Code that runs in DIRECT_MEM is never translated.** The core takes any pa beyond RAM for the bus
  and fetches there a word at a time, and pa 0x10000000-0x11ffffff is the first 32 MB of RAM again
  (`sys/node.asm`). The IO3 monitor, which the CPU PROM copies to RAM at 0x600000, runs there, at
  0xb06xxxxx, and so does ide. A fix would be a window for such an alias in the context, like the
  ROM window: the slow fetch, load and store paths would fold an alias's pa to its RAM pa before
  deciding that it is the bus. That is a core change (Ty's call), for speed alone.
- **Two identical TLB entries for one page** (found and traced 2026-11-10; accepted as an IRIX
  anomaly: [irix-tlb.md](irix-tlb.md#two-identical-entries-for-one-page)). IRIX 5.3's fast
  double-miss path puts a page-table page into a random entry while the same page waits in a wired
  slot that `systrap` writes back on the way to user mode. The next refill's PTE load matches both,
  208 times a run. A real machine evidently doesn't set Status.TS for this (it runs IRIX), so both
  cores set TS only when the matching entries differ. Why the hardware survives it isn't known.
- **What it still does the long way** (2026-12-23, measured and left): an idle probe runs the loop
  it looks at one instruction at a time, each a run of its own, and every run after another CPU has
  decoded a page looks through the whole translation cache ([ideas.md](ideas.md) "The MIPS core").

## Sources

- The code: r3k/r3k.inc section 14 (the interface, `fx_ctx_t`), r3k/r3kcore.inc (the specification),
  r3k/r3kfast.asm, r3k/r3kcache.asm, r4k/ (what asks for `R4K_CORE_R3000`), sys/fxidle.asm,
  host/b2r.asm (`fast_switch` and the run loop), sys/l2.asm (`l2_flush`, `l2_written`),
  sys/node.asm (`TW_FX`), sys/irixfix.asm (the refill table).
- The tests: test/runner.asm (`r3ktest -F`, `-J`, `-R`), test/gen/fuzz.py (`--fast`),
  tools/r3kcorpus.sh, test/cases/t_calib.s, t_calib_prom.s, mtc0_exc.s, fetch_int.s, utlb_native.s.
- Related documents: [r4k.md](r4k.md) (the source's own CPU), [r3k.md](r3k.md) (the accurate core),
  [cpu-threads.md](cpu-threads.md), [irix-tlb.md](irix-tlb.md),
  [irix-fixes.md](irix-fixes.md), [re-threads.md](re-threads.md#the-pipe-thread),
  [perf-ledger.md](perf-ledger.md), [tuning.md](tuning.md).
