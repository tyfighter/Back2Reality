# The R3000 core (MIPS R3000 + R3010)

A cycle-accurate MIPS R3000 integer pipeline with the R3010 floating point accelerator as COP1,
in pure NASM, plus the test system that verifies it against an independent Python model. This
is where B2R started (2026-10-21). The system emulator ([system.md](system.md)) has one per
CPU: it runs the boot PROM on every R3000 machine, and the whole run with `-a`; once the kernel
runs, the same `r3k_t` goes on on the fast core ([fast-core.md](fast-core.md)), which shares this
core's predecoder and its exception, COP0, TLB and R3010 routines.

**Source files:** [r3k/r3k.inc](../r3k/r3k.inc) (the specification), [r3k/r3k.asm](../r3k/r3k.asm),
[r3k/r3k_decode.asm](../r3k/r3k_decode.asm), the test system under [test/](../test), and
[test/gen/refmodel.py](../test/gen/refmodel.py) (the reference model).

- Decision (Ty, 2026-11-09): the accurate core stays, frozen (no more optimization passes), as the
  deterministic debugging path (`b2r -a`); the fast core is the default.

## Status

- **Directed tests:** 40 images in `test/cases`. Each build passes 39 and skips 1 (the
  other build's partial-store test: `t_dcache` on the default build, `t_dcache_inval` on the
  read-modify-write one), and the Python model agrees on all of them as both builds
  (`build.ps1 -Test`'s checks, run by hand).
- **Random programs:** 24,400 passed on the two builds (4,000 of them R3010-heavy, about half with
  instruction streaming on). The commands under "Build and test" make new random sets the same way.
- **SPEC:** all 30 benchmarks of CPU89 and CPU92 build under IRIX 5.3 and validate, on this core and
  on the fast one (2026-11-10, [perf-ledger.md](perf-ledger.md) section 8).
- **Speed:** 794-977 M emulated cycles a second on the two benchmarks ("Speed").

## The specification

`r3k/r3k.inc` is the specification every implementation follows. Its sections:

1. Scope: what is and is not modelled
2. Memory representation (byte order)
3. The pipeline and the per-cycle algorithm
4. Stalls and the timing model
5. Exceptions
6. COP0 write/read timing
7. The predecoded instruction format
8. Constants: segments, vectors, COP0 fields, exception codes
9. Operation ids (predecode handler indices)
10. Pipeline latch encodings
11. The CPU state structure (`r3k_t`)
12. The module API (Win64 ABI) and the system bus contract
13. COP1: the R3010 floating point accelerator
14. The fast core (host only): no pipeline, no caches, one cycle per instruction
   ([fast-core.md](fast-core.md))

### Modelled

From section 1 ([r3k/r3k.inc:31](../r3k/r3k.inc#L31)):

- The full MIPS-I integer instruction set as the R2000/R3000/R3000A implement it, big-endian only
  (every SGI MIPS-I system runs big-endian).
- The 5-stage pipeline (IF RD ALU MEM WB) with the architecturally visible load delay slot (the
  instruction in the delay slot sees the old register value), the branch delay slot, the LWL/LWR
  internal bypass, and the write-after-write ordering of a load and a delay-slot instruction that
  writes the same register.
- Precise exceptions: Int, Mod, TLBL, TLBS, AdEL, AdES, IBE, DBE, Sys, Bp, RI, CpU, Ov, with the
  UTLB refill vector, BEV, the KU/IE three-level stack, BD, CE, EPC, BadVAddr and Context.
- COP0: Index, Random, EntryLo, Context, BadVAddr, EntryHi, Status, Cause, EPC, PRId,
  TLBR/TLBWI/TLBWR/TLBP/RFE, and BC0F/BC0T on a CpCond0 input pin.
- The 64-entry fully associative TLB and the 2-entry instruction micro-TLB (a micro-TLB miss
  costs one stall cycle, as the IDT R3051 Hardware User's Manual documents for the R3000A core).
- Random: 63 down to 8, decremented on every cycle, running or stalled.
- External direct-mapped, physically indexed and tagged I- and D-caches: one-word lines, a 20-bit
  tag (pa[31:12]) whatever the cache size, block refill of a configurable number of words,
  write-through with write-allocate for full-word stores, partial-word stores either
  invalidating or read-modify-writing (a build option), isolation (IsC) and swapping (SwC).
- A 4-deep write buffer (the R3020s) as a timing model.
- The multiply/divide unit with its HI/LO interlock.
- Interrupts: 6 external pins and 2 software bits, IEc and the IM mask.
- COP1, the R3010 (section 13).
- COP2 and COP3 as absent coprocessors.

### Not modelled

Multiprocessor snooping and the MP stall/invalidate pins, tag parity, the reverse-endian bit
and little-endian mode, and the TLB shutdown: TS is set on a multiple match of entries that
differ, and the lowest-numbered match is used. Identical entries (the same EntryHi and EntryLo)
leave TS alone: IRIX 5.3 makes such pairs in normal running, which a real
machine evidently survives ([irix-tlb.md](irix-tlb.md#two-identical-entries-for-one-page)).

## Interfaces

All entry points use the Win64 ABI ([r3k/r3k.inc:987](../r3k/r3k.inc#L987), section 12).

| call | what it does |
|---|---|
| `r3k_reset(cpu)` | Hardware reset. Configuration, cache pointers and the RAM pointer must already be set. Empty pipeline, fetch at 0xBFC00000, Status = BEV, Random = 63. The TLB and caches are not cleared (a real reset doesn't either); GPRs, HI/LO, FGRs and FCR31 are zeroed (undefined on hardware). |
| `r3k_run(cpu, cycles)` | Runs until `now` reaches now + cycles, or `r3k_stop` is called from a bus callback; returns the cycles that elapsed. May overshoot by the length of the last stall. |
| `r3k_stop(cpu)` | From a bus callback: the run loop exits at the end of the current cycle. |
| `r3k_set_pins(cpu, int_pins, cpcond)` | The 6 interrupt pins (bits 5:0 = Int0..Int5 = Cause.IP[2..7]) and the 4 CpCond pins. Cause.IP is these pins ORed with the R3010's FpInt on pin `fpint`, so a system can share that pin with a device. |
| `r3k_flush_caches(cpu)` | Invalidates every I- and D-cache entry (a convenience, not an R3000 operation). |
| `r3k_clear_tlb(cpu)` | Fills the TLB with 64 distinct global kseg0 entries that can never match a mapped address, and empties the micro-TLB and the data translation cache. |
| `r3k_poke_cop0(cpu, reg, value)` | Debugger and loader access: stores a COP0 register without the write masks and recomputes what depends on Status / Cause. Not an R3000 operation. |
| `r3k_wgrant(cpu, pa, line)` / `r3k_wrevoke(cpu, pa)` / `r3k_wrevoke_all(cpu)` | Write grants (below). |

The fast core's entry points (`r3k_fx_*`) are section 14: [fast-core.md](fast-core.md)
"Interface".

### The system bus contract

The core reads and writes guest RAM (`[0, ram_size)`) directly and everything else through two
callbacks:

- `int bus_read(ctx, pa, nwords, dst)`: read `nwords` consecutive words from the word-aligned
  `pa` into `dst` (host-native order). A result >= 0 is extra latency in cycles added to the
  stall; < 0 is a bus error (IBE/DBE). The core's `bus_ifetch` byte is 1 during the call when
  the words are instructions (an I-cache refill or an uncached fetch) and 0 for data: the Power
  Series L2 caches data only ([l2.md](l2.md)).
- `int bus_write(ctx, pa, data, be, cycle)`: write the bytes of `data` selected by `be` (host
  lanes) to the aligned word at `pa`; `cycle` is when the write completes on the bus. The result
  is ignored: the R3000 reports write bus errors through an interrupt, which is the system's
  business.

Callbacks may call `r3k_stop`, `r3k_set_pins` and the write-grant calls, nothing else.

### Write grants

On a system with a second-level cache most stores only merge bytes into a line the system owns
(the L2's copy), yet each would cost a `bus_write` call. The system can grant the core that line:
`r3k_wgrant(cpu, pa, line)` gives the host address of the 16-byte line holding `pa`; until the
grant is revoked, a store to a word of that line is merged there by the core itself and
`bus_write` isn't called (the write buffer and its timing are unchanged). The grant table is a
cache: a later grant using the same entry replaces the old one, whose next store just calls
`bus_write` again. The system grants a line only while a store through `bus_write` would do
nothing but that merge, and revokes it before that stops being true (the line moves, a device or
watch must see the stores, a coherence state needs a bus cycle). A granted store that changed
memory sets `r3k_t.wg_changed`. Loads, refills and fetches never read through a grant. The three
calls change only rax and the flags. The core carries no board knowledge: `bus_ifetch` and the
write grants are generic hooks, and extending `r3k_t` needs Ty's OK.

## Layout

| path | what |
|---|---|
| `r3k/r3k.inc` | **The specification.** Pipeline model, timing model, exceptions, COP0 timing, predecoded format, state layout, API, the R3010 (section 13) and the fast core's interface (section 14). Every implementation follows it. |
| `r3k/r3k_decode.asm` | MIPS-I predecoder (word → 8-byte record) |
| `r3k/r3k.asm` | The cycle-accurate model, one CPU per call. Stages are macros, expanded inline into the run loop; a second, fused loop runs the common cases ("Speed"), where sixteen of the commonest operations have an ending of their own and the others share theirs. The R3010 executes at the ALU stage; its arithmetic is the host's SSE with the R3010's edge cases handled around it |
| `r3k/r3kcore.inc`, `r3k/r3kfast.asm`, `r3k/r3kcache.asm` | The fast core, which is the R4000's told to be an R3000: its specification, its interface, its isolated caches. The rest of it is `r4k/` ([fast-core.md](fast-core.md)) |
| `sys/testbus.asm` | Minimal system for tests: RAM, PROM, halt/putc registers, bus errors |
| `test/mips.inc` | A MIPS-I assembler in NASM macros |
| `test/image.inc` | The `.r3kt` test image format and the macros that build images |
| `test/cases/*.s` | Directed tests with expectations derived by hand from the architecture |
| `test/runner.asm` | `r3ktest.exe`: runs images, checks everything |
| `test/gen/refmodel.py` | Independent Python implementation of the same spec (oracle, tracer). Its R3010 arithmetic is exact rational arithmetic with its own rounding, not the host FPU |
| `test/gen/fuzz.py` | Random programs (7 profiles incl. mapped code with a real UTLB refill handler, and an R3010 profile; `--fast` for the fast core, with `--jit-safe` for its JIT and `--irix` for IRIX 5.3's own refill handler) |
| `tools/r3kcorpus.sh` | Sets of such programs and the directed tests on the fast core, in every mode ([fast-core.md](fast-core.md) "Testing") |
| `test/bench/*.s` | Long-running workloads for speed measurement |

## Build and test

```bash
powershell -ExecutionPolicy Bypass -File build.ps1 -Test
```

There are two builds of the core and its test runner, because the partial-word store behaviour
is fixed when the core is assembled (`r3k.inc`, `R3K_PSTORE`):

| executable | partial-word store to a cached address | systems |
|---|---|---|
| `build/r3ktest.exe` (default) | invalidates the cache line, no stall | Power Series |
| `build/r3ktest_rmw.exe` (`nasm -dR3K_PSTORE_RMW`) | 2-cycle read-modify-write: merge on a hit, invalidate on a miss | Personal IRIS, Indigo |

Every module that includes `r3k.inc` must be assembled with the same choice; the system
emulators use the default. A test image records which build its expectations are for
(`CONFIG pstore, 1` invalidate, `2` read-modify-write, `0` either). A build skips images meant
for the other one and reports them as skipped. Random programs that never make a cached partial
store are marked "either" and run on both builds.

`-Test` assembles every `test/cases/*.s` into `build/tests`, runs the directed tests on both
builds, and cross-checks them with the Python model as each build
(`python test/gen/refmodel.py check --pstore inval|rmw IMAGES`). Fuzzing:

```bash
python test/gen/fuzz.py build/fuzz --count 2100 --seed 2 --profile all --len 300
```

```bash
python test/gen/fuzz.py build/fuzz_fpu --count 2000 --seed 41 --profile fpu --len 300
```

```bash
build/r3ktest.exe -q build/fuzz
```

```bash
build/r3ktest_rmw.exe -q build/fuzz
```

`r3ktest [-q] [-r N] [-g N] [-Q N] [-F [-U] [-J] [-R]] IMAGE|DIR...` (test/runner.asm):

| option | what |
|---|---|
| `-q` | only failures and the summary |
| `-r N` | every image N times (benchmarking); results checked every time |
| `-g N` | RAM through the bus callbacks instead of the core's direct RAM path: `-g 1` plain, `-g 2` with write grants (r3k.inc section 12). Both must give the same results. |
| `-Q N` | run in slices of N cycles, exercising every hand-over at the run's end: nothing may change |
| `-F` | the fast core from reset; `-J` with its page JIT, `-R` with the native refills ([fast-core.md](fast-core.md) "Testing"); `-U` the one built from the R4000's source, whose JIT leaves FCR31.Cause and Flags.I uncompared |

The exit code is the number of failed images; the summary line reports emulated cycles a second.

## How it is verified

Two implementations of one spec, plus hand derivations:

* **Directed tests** (38) — expected values worked out from the MIPS-I architecture (and, for
  the R3010, with the host's IEEE double arithmetic, independent of both implementations),
  including exact cycle counts for the timing tests (`t_*`): HI/LO interlock, write buffer
  full/drain, D-cache refill and partial stores (both builds: `t_dcache`, `t_dcache_inval`), PROM
  boot from uncached kseg1, Random/TLBWR, instruction streaming (plain, and stopped by a taken
  branch, a D-cache miss and the HI/LO interlock), IRIX's clock calibration (`t_calib`). Also:
  load delay and load/delay-slot write-after-write, LWL/LWR bypass at every offset, MFC0 delay
  slot, every exception with BD/CE/EPC/BadVAddr/Status stack, interrupts (pin, MTC0 Cause commit
  timing, and Int as the lowest priority exception: `fetch_int`), the instruction at EPC still
  mapped in the handler (`epc_fetch`), user mode + TLB faults, the
  data translation cache (`dtlb_asid`, `dtlb_slot`), TLB multiple matches (`tlb_pair`, `tlb_ts`),
  IRIX's UTLB refill handler (`utlb_native`), cache isolation and swap (executing instructions
  written into the I-cache), and the swapped caches cycle by cycle (`t_swap`: fetches through the
  D-cache RAM, data through the I-cache RAM). R3010: arithmetic, conversions and compares in
  every format, the four rounding modes, NaN/infinity/zero/denormal/overflow/underflow handling
  with Cause and sticky Flags, the trap rule (trapped IEEE exceptions still write, E doesn't),
  FpInt as a pin and the precise interrupt on the trapping operation, the LWC1/MTC1 delay slot
  and the FGR write-back rule, and the interlocks cycle by cycle (`t_fpu`).
* **Random programs** — every image checks all 31 registers, HI/LO, COP0, all 32 FGRs and
  FCR31, the whole data area, the halt cycle and the retired-instruction count against the
  Python model. The `fpu` profile feeds the R3010 IEEE special values and values at the
  overflow/underflow edges, random rounding modes and trap enables, with FpInt enabled in half of
  the images. 2,000 of its programs exercise every operation and format, about 2,500 precise FP
  interrupts, 4,000 interlock stalls (some stopping an instruction stream) and the FGR write-back
  rule; the SSE-based arithmetic and the exact-rational one agree on all of them.

The current results are under "Status".

## Speed

Ryzen 9 9950X3D, one thread. Emulated R3000 cycles per second, `r3ktest -q build/bench/*.r3kt`,
2026-10-28. A 33 MHz IP13 CPU needs 33 M/s.

| build | `bench_alu` (ALU, loads, branches) | `bench_mix` (+ stores, MULTU/MFLO) |
|---|---|---|
| `r3ktest.exe` (partial stores invalidate) | 836–841 M | 971–977 M |
| `r3ktest_rmw.exe` (read-modify-write) | 843–854 M | 794–798 M |

`bench_mix` is a different workload on the two builds: on the default build its partial stores
invalidate, so later loads miss and it runs 82M cycles instead of 62M, and stall cycles cost
almost nothing to emulate. Both images use the test bus's direct RAM. The system emulator's CPUs
store into their L2 lines through write grants instead, so the benchmarks pay a few operations
per store for a grant check that only the L2 board answers. SPEC CPU89/92 under IRIX 5.3 on the
Power Series emulator is the workload that matters.

### What it costs

It is bound by the instructions it executes, not by mispredicts or cache misses:
- **The general loop** (`r3k_run`) keeps the pipeline latches in `r3k_t`. Each stage stores what the
  next one loads back a cycle later, so the dependency chain of every instruction goes through
  store-to-load forwarding twice. A load that spans a fresh narrower store isn't forwarded and
  stalls: one version lost 25% to that.
- **The fused loop** (`r3k_fused`, written up at the loop in `r3k/r3k.asm`) runs the same five
  stages, in the same order and with the same effects, for the common cases, with L_rd and L_alu
  in host registers. Anything it doesn't cover hands the cycle to the general loop at the stage
  boundary where it was met, with `r3k_t` exactly as the general loop would have it there. The
  general loop re-enters it at the end of any cycle whose preconditions hold: no pending interrupt;
  IsC, SwC and PZ clear; no instruction stream; IF not blocked.
- **What makes it as fast as it is** (twenty-one passes, 2026-10-27 to 2026-11-07, SPEC about 1.9
  times as fast with them): the data translation cache; the fused loop; the R3010's exceptions
  worked out without reading MXCSR, its operations committed inside the loop and the guest's
  rounding mode in MXCSR for the whole run; an indirect jump of its own at each handler's end; write
  grants, which save a bus callback a store ([l2.md](l2.md) "Write grants"); idle CPUs not emulated
  ([system.md](system.md) "7. Idle-CPU skipping"); a quantum of 4,000 cycles.
- **What is left** is the cost of interpreting a cycle-exact pipeline, spread over every
  instruction: the tail about 24% of the integer programs' host instructions and 16% of the floating
  point ones', the decode 16% and 10%, the stores about 13% of the integer ones'.

**On SPEC's rate set** ([tools.md](tools.md); one copy on the 4D/480, 2026-11-10): integer 56.5 s
and floating point 45.0 s, against 15.7 s and 29.4 s on the fast core of that time.

**Tried, and slower or no faster:**
- lockstep SIMD cores for the SMP CPUs: on 16 identical images 16 lanes gave 486-524 M cycles a
  second in all against the scalar model's 459-572, and real CPUs diverge constantly;
- a data-side window like the fetch window: only 54-56% of the mapped loads and stores were on the
  page of the one before;
- taken branches with their own RD, IF and dispatch; same-page branch targets without the window's
  arithmetic; no MEM check after non-memory instructions (INT 0.9% faster, FP 1.6% slower);
- cheaper WB and MEM pending checks: fewer instructions, and SPEC 1.7% slower;
- the IF window's entry and tag worked out ahead: 2 instructions a cycle saved, more slow-path
  visits.

## Assumptions

Every behaviour below is a decision, not something verified on hardware. Each one is written into
`r3k/r3k.inc` (the spec) and implemented identically in the NASM model and
`test/gen/refmodel.py`, so changing one means changing all three. They are grouped by how much
they matter. **[hw]** marks items that real hardware (or its documentation) should settle;
**[speed]** marks deliberate simplifications made for performance.

### Pipeline and timing (R3000)

1. **[hw] Where exceptions are taken.** Every exception except DBE is taken when the faulting
   instruction is in ALU. The vector is fetched in that same cycle, like a branch redirect. DBE is
   taken at MEM and nullifies the instruction behind it.
2. **[hw] Interrupt sampling.** Interrupts are sampled at ALU. A bubble in ALU never takes an
   interrupt: the next real instruction does. Int is the lowest priority exception (decided with Ty,
   2026-10-26, from the R3000 documentation's EPC rule): an instruction in ALU that would raise an
   exception of its own (fetch fault, RI/Sys/Bp/CpU, Ov, address error, TLB) takes that one, and the
   interrupt stays pending. On an interrupt out of user mode IRIX 5.3 reads the instruction at EPC
   (`intrnorm`, 0x8000c810), so an Int on a fetch that had just TLB-missed crashed the miniroot.
   Tests: `fetch_int.s`, `epc_fetch.s`.
3. **[hw] COP0 timing.**
   * MTC0 commits at WB, two cycles after ALU, so one instruction must separate it from a dependent
     instruction.
   * An exception taken by the very next instruction still comes after the MTC0 (decided with Ty,
     2026-10-26): the MTC0 commits first, then the KU/IE push; an interrupt the new Status masks
     isn't taken. IRIX 5.3's splockspl needs it. Test: `mtc0_exc.s`.
   * MFC0, and every MFCz/CFCz, reads at ALU and writes rt at WB, giving one delay slot.
   * RFE and TLBR/TLBWI/TLBWR/TLBP act at ALU.
4. **[hw] MULT/DIV latency.** MULT 12 and DIV 35 cycles, measured as "an MFLO right after MULT
   stalls 11". Values come out as follows:
   * The result is written to HI/LO at issue; only the read interlocks.
   * MTHI/MTLO don't wait for a pending operation.
   * DIV by zero: HI = rs; LO = −1, or +1 for a negative dividend with signed DIV.
   * 0x80000000 / −1 gives LO = 0x80000000, HI = 0.
5. **[hw] [speed] Stall service order.** Stalls in one cycle are serviced in stage order (MEM, ALU,
   RD, IF), not in the R3051's documented priority order. Only how much of an MD wait hides behind a
   coincident cache miss differs.
6. **[hw] Miss cost.** Miss cost = write-buffer drain + rd_lat + (refill words − 1) × rd_word. Reads
   never pass buffered writes. The bus may add extra cycles per read.
7. **[hw] Instruction streaming** (per CPU, `istream`).
   * The block arrives from word 0, one word per rd_word cycles.
   * The missed word runs on arrival, and later words run as they arrive.
   * A stop event refills the rest of the block first. Stop events are:
     * a non-sequential fetch;
     * a D-miss;
     * an uncached load;
     * a partial store (read-modify-write build only);
     * a full write buffer;
     * an HI/LO interlock;
     * a micro-TLB miss;
     * an R3010 interlock.
   * Open questions:
     * whether the D-cache and write buffer may use the bus during a stream;
     * the exact cycle in which a taken branch's stop takes effect.
8. **[hw] Partial stores** (to a cached address, not isolated) are a build option, `R3K_PSTORE`:
   * Default (Power Series): the store writes the line with an invalid tag, whatever the line held,
     in the store's own MEM cycle. There is no stall and it is not a stream stop event; the next
     load of that word misses.
   * `-dR3K_PSTORE_RMW` (Personal IRIS, Indigo): the store takes 2 cycles in MEM (1 stall). It
     merges into the line on a tag hit and invalidates it on a miss.
   * Both: the write goes through the write buffer to memory, and an isolated partial store always
     invalidates, with no stall.
   * Assumed: "2-cycle read-modify-write" means exactly one extra cycle, and the invalidating store
     costs nothing extra.
9. **[hw] Write buffer.** 4 deep, timing only:
   * each write occupies the bus for wr_lat cycles, starting at max(now, previous write done);
   * the buffer is full when the write 4 pushes ago hasn't finished;
   * guest memory is updated immediately, and devices get the completion cycle.
10. **[hw] Micro-TLB.** 2 entries, ASID-tagged, LRU, flushed by TLBWI/TLBWR. A miss costs exactly 1
    cycle, even when the TLB then faults.
11. **[hw] Random.** Counts 63 down to 8, one step per cycle including stall cycles, and is 63 at
    reset.

### Caches and memory

12. **[hw] Cache shape.** Direct mapped, physically indexed and tagged:
    * one-word lines and a 20-bit tag (pa[31:12]) whatever the cache size;
    * refill block sizes (irefill, drefill) are configuration;
    * full-word stores write-allocate (tag + data), and stores always go through to memory.
13. **[hw] Cache isolation and swap.**
    * With IsC, loads come from the cache whatever the tag says.
    * Status.CM is the tag compare of the last D-cache load, isolated or not (decided with Ty,
      2026-10-26): a miss sets it, a hit clears it. Uncached loads without IsC, stores and fetches
      leave it alone. The manuals only describe the isolated load; the Power Series PROM's cache
      test and IRIX ide's D-cache function test need the non-isolated case. Test:
      `cache_miss_bit.s`.
    * IsC isolates every reference, cached or not (confirmed by Ty). An uncached load with IsC reads
      the cache. An uncached store with IsC writes neither the cache nor memory (confirmed by Ty).
      Test: `isolate_uncached.s`.
    * Cache data parity (decided with Ty, 2026-10-26; inferred from IRIX ide, unverified): One
      bad-parity flag per cache entry (`R3K_TAG_PBAD` in the tag), never seen by the fast paths.
      With Status.PZ, stored words are written with parity 0; parity is odd, so a word with any
      even-parity byte is flagged. Reading a flagged word sets PE; a cached load or fetch then
      refills it like a miss, an isolated load returns it. Refills always write good parity. PE is
      write-1-to-clear. Test: `parity.s`.
    * A SW with IsC writes tag + data.
    * A partial store with IsC invalidates the line (the flush idiom).
14. **[hw] Swapped caches (SwC = 1)** swap the two cache RAMs for every access, isolated or not
    (confirmed by Ty; the earlier "fetch uncached" rule had no basis):
    * Cached instruction fetches use the D-cache RAM: on a miss, irefill words are refilled into it.
    * Cached data accesses use the I-cache RAM: drefill words per load miss, SW write-allocates,
      partial stores per the build option. Its decoded copies are kept in sync.
    * Uncached accesses are unaffected.
    * Assumed, not confirmed:
      * a swapped instruction miss doesn't stream;
      * any swapped access stops an active stream first;
      * the fetch whose address was already translated when the MTC0 Status commits still uses the
        cache chosen at fetch time.
15. **[hw] Uncached fetches** are read and decoded every time; nothing is buffered.
16. **[hw] Write bus errors** are ignored by the CPU: the system is expected to raise an interrupt.

### Instruction set and COP0 details

17. **[hw] REGIMM** decodes only rt[0] and rt[4], so every encoding is BLTZ, BGEZ, BLTZAL or BGEZAL.
18. **[hw] Reserved and unused encodings.**
    * LWC0/SWC0 are reserved instructions.
    * Unused COP0 functions are no-ops.
    * CTC0 has no effect and CFC0 returns 0.
19. **[hw] BC0F/BC0T** test a CpCond0 input pin (default 0). Ty's sketch noted COP0 doesn't
    implement BC0; this needs a decision.
20. **[hw] COP0 registers.**
    * The unimplemented ones (3, 5, 6, 7, 9, 11) read 0 and ignore writes.
    * Status write mask 0xF27FFF3F: RE is stored but has no effect.
    * Only the two software bits of Cause are writable.
    * Cause.CE is written only by CpU.
    * TLBP on a miss sets Index.P and leaves the index bits alone.
21. **[hw] TLB multiple matches.** A multiple match of entries that differ sets Status.TS, uses the
    lowest-numbered entry and keeps running; there is no TLB shutdown. Identical entries leave TS
    alone (IRIX 5.3 makes them in normal running,
    [irix-tlb.md](irix-tlb.md#two-identical-entries-for-one-page); tests `tlb_pair`, `tlb_ts`).
22. **[hw] COP2/COP3 are absent coprocessors.**
    * MFCz/CFCz return 0, MTCz/CTCz/COPz do nothing, and LWCz/SWCz do nothing at all.
    * BCzF/BCzT test CpCond pins.
    * CpU is raised when CUz is clear.
23. **[hw] Reset.**
    * GPRs, HI/LO, FGRs and FCR31 are zeroed (undefined on hardware).
    * Status = BEV and Cause = the pins.
    * Caches and TLB are not cleared.
24. **Not modeled:** MP snooping/stall/invalidate pins, tag parity, little-endian mode (RE), and the
    R3000's "TLB shutdown".

### The R3010 (COP1)

25. **[hw] Where it executes.** Each operation executes at the CPU's ALU stage and writes its result
    at issue. Interlocks stall at ALU, and every interlock stall is a stream stop event:
    * an operation waits for its sources, for its destination (no write may overtake a pending one),
      and for its unit;
    * MFC1/SWC1 wait for the register they read;
    * LWC1/MTC1 wait for a pending write to their register;
    * CFC1/CTC1 wait for every operation to finish.
26. **[hw] Latencies.** ADD/SUB 2, MUL.S 4, MUL.D 5, DIV.S 12, DIV.D 19, ABS/MOV/NEG 1, C.cond 2.
    CVT.S.D 2, CVT.D.S 1, CVT.S.W/CVT.D.W 3, CVT.W.S/CVT.W.D 3.
27. **[hw] Units.**
    * Add unit: ADD/SUB/ABS/MOV/NEG/CVT/C, pipelined (busy 1 cycle).
    * Multiply and divide units: each busy for the whole latency.
    * Different units overlap freely.
28. **[hw] Compare → branch.** C.cond's result is visible to BC1T/BC1F two cycles after the compare,
    with no interlock; an earlier branch sees the previous C.
29. **[hw] LWC1/MTC1 delay slot.** They write at WB with one delay slot (the next instruction sees
    the old FGR) and are not interlocked against readers. An R3010 operation in that delay slot that
    writes the same FGR keeps its result, like the GPR load rule.
30. **[hw] Trapped operations still cost time.** An operation that traps still takes its normal time
    and holds its unit. An unimplemented operation (fop 0) takes no time.
31. **[hw] Unimplemented operations.** Everything outside ADD/SUB/MUL/DIV/ABS/MOV/NEG (S, D), CVT
    (S, D, W, not to its own format) and C.cond (S, D) raises Cause.E. That includes W arithmetic
    and the unused COP1 rs values.
32. **[hw] Left to software (Cause.E).**
    * Denormal operands (except in compares).
    * Tiny results, where tininess is judged after rounding as on x86. U is never raised.
    * CVT.W of NaN, infinity or out of range.
    * E is reported alone.
33. **[hw] NaNs.**
    * MIPS-I convention: fraction MSB set means signalling.
    * Any NaN operand gives the default quiet NaN (S 0x7FBFFFFF, D 0x7FF7FFFF_FFFFFFFF), and V if
      one was signalling.
    * Invalid operations give V and the default NaN.
    * A NaN takes precedence over a denormal.
    * C.cond: unordered with a NaN; V for a signalling NaN, or for any NaN with cond bit 3.
34. **[hw] ABS/MOV/NEG** are pure sign-bit operations, never raise anything, and clear Cause.
35. **[hw] Cause and trapping.** Each operation rewrites Cause with what it raised. It traps on E or
    an enabled exception: the destination (FGR or C) isn't written and Flags don't change. Otherwise
    Flags |= Cause.
36. **[hw] FpInt.**
    * It is a CPU interrupt pin: Int3 (Cause.IP5) by default, configurable per machine as `fpint` (>
      5 means not connected), ORed with the system's pins.
    * It is a level asserted while FCR31.Cause has E or an enabled bit. It is re-evaluated by every
      operation and by CTC1, so CTC1 can raise it.
    * A trapping operation with the interrupt enabled takes Int itself (EPC = the FP instruction);
      with it disabled the operation just doesn't write.
37. **[hw] Control registers.**
    * FCR0 = 0x0330 (R3010A), configurable.
    * CTC1 writes FCR31 through mask 0x0083FFFF and applies immediately at ALU.
    * Other FCR numbers read 0 and ignore writes.
    * FR = 0: an odd register named as a double means its even partner.

### Emulator limits (not hardware questions)

38. **Host requirements.** x86-64-v3 (AVX2, FMA, BMI1/BMI2), and AVX-512 where the host has it
    ([host-cpu.md](host-cpu.md)). The R3010 arithmetic is the host's SSE: during a run MXCSR holds
    the guest's rounding mode (all exceptions masked, FTZ/DAZ off), and the host's MXCSR is restored
    when the run returns, so the rest of the process is unaffected.
39. **Test machine parameters are placeholders, not IP-board values:** RAM 8 MB, caches 64 KB,
    irefill 4, drefill 1, rd_lat 8, rd_word 1, wr_lat 4, PRId 0x230, FCR0 0x0330, FpInt on Int3. The
    real Power Series / Crimson / Onyx values must come from the board documentation.

## Open questions

Every **[hw]** assumption above is open until hardware or its documentation settles it. Named in
the text as needing an answer:
- whether the D-cache and the write buffer may use the bus during an instruction stream, and the
  exact cycle in which a taken branch's stop takes effect (7);
- the swapped caches' unconfirmed details (14);
- cache data parity, inferred from IRIX ide (13);
- BC0F/BC0T: COP0 may not implement BC0 at all; this needs a decision (19).

## Sources

- The code: r3k/r3k.inc (the specification), r3k/r3k.asm, r3k/r3k_decode.asm, sys/testbus.asm;
  the tests: test/runner.asm, test/mips.inc, test/image.inc, test/cases/*.s, test/bench/*.s,
  test/gen/refmodel.py, test/gen/fuzz.py; build.ps1 (the two builds, `-Test`).
- The IDT R3051 Hardware User's Manual (the micro-TLB's fill stall, the stall priorities), the
  R3000 documentation's EPC rule (assumption 2); Ty's answers (marked "confirmed by Ty" and
  "decided with Ty").
- Related documents: [fast-core.md](fast-core.md), [system.md](system.md), [l2.md](l2.md),
  [irix-tlb.md](irix-tlb.md#two-identical-entries-for-one-page).
