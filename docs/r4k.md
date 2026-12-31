# The R4000 core (MIPS R4000 / R4400 and its FPU)

The CPU of the IRIS Crimson's IP17 board ([ip17.md](ip17.md)) and of the Onyx's IP19
([ip19.md](ip19.md)): an architectural model in pure NASM, run from decoded copies of memory pages
and from a page JIT, and checked against an independent Python reference model. It has no board
knowledge; the boards' modules (sys/ip17.asm, sys/ip19.asm) and host/b2r.asm give it its memory,
bus and hooks. The same core, told which CPU it is, runs the R10000 of the Onyx's IP25
([r10k.md](r10k.md) "One core for three CPUs") and is the fast R3000 core of the Power Series
([fast-core.md](fast-core.md)).

**Source files:** [r4k/r4k.inc](../r4k/r4k.inc) (the specification), [r4k/r4k.asm](../r4k/r4k.asm)
(the run loop and handlers), [r4k/r4kdec.asm](../r4k/r4kdec.asm) (the decoder and decoded pages),
[r4k/r4kmmu.asm](../r4k/r4kmmu.asm) (translation, the TLB, CP0, CACHE),
[r4k/r4kfpu.asm](../r4k/r4kfpu.asm) (the FPU on SSE), [r4k/r4kcache.asm](../r4k/r4kcache.asm) (cache
mode), [r4k/r4kjit.asm](../r4k/r4kjit.asm) (the page JIT); IRIX's native refills are
[sys/irixr4k.asm](../sys/irixr4k.asm); the tests are under [test/r4k/](../test/r4k)
([README](../test/r4k/README.md)).

- Decision (Ty, 2026-11-08): cycle accuracy, caches and bus timing are lifted for speed (the
  R3000's [fast-core.md](fast-core.md)), so the R4000 never had a pipeline model; none is planned
  (r4k.inc section 1).
- Decision (Ty, 2026-11-13, lifting the Crimson gate): "Implement an r4k JIT just as you have for
  r3k."
- Decision (Ty, 2026-11-15): SPEC CPU95 is the guest load to profile and optimize the JIT on, one
  CPU (no SPECrate). What matters is the guest's speed running IRIX at the desktop: features only
  the PROM's and ide's tests need may go.
- Decision (Ty, 2026-12-24): SPEC CPU2000 is the load for the CPU JITs' last big step before a
  public release, on all three CPUs and all the major machines. It stands for the workstation
  applications that these machines were made for: what slows those down shows only on realistic work
  with them, and that takes people who know them. The release has to run on CPUs without AVX-512
  ([host-cpu.md](host-cpu.md)).

## Status

- **The second tier** (2026-12-25): what runs most is made again, whole loops and small calls at a
  time, with the guest's registers in the host's, on all three cores ("The second tier: regions").
  With it SPEC CPU2000 runs 1.39 times as fast on the Onyx with R4400s as on the day before and 1.32
  times on the Crimson, and every program's output is right ("SPEC CPU2000 as the load"). 1,322 runs
  of random programs pass with a region from every block ("Tests").
- **The tests** (2026-12-23): the 45 directed tests and 19 sets of random programs pass on the
  interpreter and with the page JIT, also with the FPU as under IRIX and with the context as under
  threads: 7,937 runs ("Tests").
- **Host threads** (2026-12-17): the Onyx's 24 CPUs, each on a thread of its own, boot IRIX
  6.5.22 and run SPECrate with 24 copies, every copy validated ("Host threads"). It is how the Onyx
  runs by default ([ip19.md](ip19.md) "Threads").
- **Cache mode** (2026-11-14): the IP17 PROM's power-on tests and ide.IP17's cache tests pass
  ("Cache mode: the R4400SC with data").
- **IRIX 6.2** (2026-11-25): the Crimson's desktop with the RealityEngine (the desktop check below,
  clean under the validation layer with BREAK), all 18 SPEC CPU95 benchmarks validating
  (124.m88ksim on train inputs), and MIPSpro in the guest rebuilding and validating 129.compress,
  130.li and 132.ijpeg.
- **Speed:** all 18 programs of SPEC CPU95 take 39.9 s on the Onyx's R4400 (2026-12-22, train
  inputs; "SPEC CPU95 as the load" has the method), and SPEC CPU2000's are in "SPEC CPU2000 as the
  load".

## What it is

- **One cycle per instruction.** A cycle is a MasterClock cycle, PClock / 2, the rate the
  R4000's Count runs at. The IP17 PROM measures the CPU that way (`_ticksper1024inst`, rounded by
  sub_BFC13A68 to 50, 75 or 100 MHz "half CPU frequencies"), so hinv says 75 MHz for the R4400SC
  at 150. Time is exact and deterministic:
  - an instruction that raises an exception still costs its cycle;
  - interrupts, fetch exceptions and a branch-likely's skipped delay slot cost nothing;
  - Count and Random read the cycle before the instruction's own.
- **Exact timer.** The R4000's own timer interrupt (Count = Compare) is part of the run loop's
  check limit. It is raised before the first instruction whose Count equals Compare, counting
  from the instruction after a Count or Compare write (r4k.inc section 6). In the system, blocks
  may end late by up to a block ("Time: exact in the tests, soft in the system").
- **The fetch goes first** (2026-12-23). Whatever exception is taken, the instruction at EPC has
  just been fetched: its page is in the TLB, a delay slot's branch's too. A fetch's own exceptions
  come before all others and interrupts last (CONFIRMED: the manual's table 5-13), and between a
  fetch and what its instruction raises nothing writes the TLB. Operating systems depend on it:
  - on an interrupt out of user mode IRIX 5.3 reads the instruction at EPC before it has saved k0
    and k1 (`intrnorm`, 0x8000c810). A refill there would leave its PTE in k0, and the kernel would
    load from that (CONFIRMED: the kernel on the 5.3 disk);
  - IRIX 6.5 reads a user's BREAK while EXL is set (`handle_brkpt`), where a miss doesn't go to the
    refill vector (CONFIRMED: 6.5.5's and 6.5.22's kernels).

  Blocks don't always look. A call's return goes on in the caller's next block ("Block ends"), and
  the callee's refills may have thrown the caller's page out of the TLB by then. On the hardware the
  return's fetch would take a refill of its own. So `k_exc_nd` looks for the page of EPC at each
  exception but a refill, in the translation cache first, some ten instructions. If it is gone, the
  fetch is made first, with what that raises, and then the instruction runs or the interrupt is
  looked at again. Without that, IRIX 5.3
  goes down within a minute of Performer's `perfly` on eight CPUs, always at 0x8000c818. Tests
  `epc_fetch`, test/cases/epc_fetch.s.
- **Count on the system's clock** (2026-11-30, Ty's OK for the core change). A CPU run flat out
  isn't a crystal, so a system may give Count a clock of its own: `r4k_count_src(cpu, &clock)`
  between runs, a u64 the system moves between runs in MasterClock cycles (0: Count on `now` again;
  reset does that). Count keeps its value across a switch and is then `(*clock - base) mod 2^32`,
  the same all through a run, in `k_cp0_read` and the JIT's inline MFC0 (which looks at `count_src`
  when the block runs, so blocks stay right across a switch). The timer's match is then looked for
  at each run's start (`k_timer_src`, since the last look: `count_seen`), so its interrupt comes at
  most a run late. The IP17 gives Count the device clock while CPU 0's 8254 is on it
  ([system.md](system.md) "4.1 Time"): IRIX 6.2's UST, which is Count summed, had run fast and slow
  with the load ([irix-software.md](irix-software.md#sgiquake-on-the-crimson)).
- **No tick lost to a step of that clock** (2026-12-18). With the Onyx's CPUs on threads the clock
  moves in steps between any two instructions, and a step can be longer than the time IRIX allows
  itself: when a tick of its comes late, its `resetcounter` writes Count = 0 and then Compare =
  1000, for an interrupt 8 us later (CONFIRMED, 6.5.5). A step between the
  two took Count past 1000 before Compare was written, and the match was 2^32 cycles away: that CPU
  had no clock tick for 34 s (5 in 287,958 writes of Compare in a run held to 8 of the host's
  processors; in one run `times()` stood for 7 s). On a crystal Count would have come to 1000 after
  the write. So the core keeps the Count that the guest knows (`r4k_t.count_known`: what it last
  read or wrote, or Compare at the last match), and a Compare ahead of that which Count has passed
  since sets the interrupt at the next look. One at or behind it waits for Count to come round, as
  ever, and so does any once the known Count is older than `R4K_KNOWN` cycles, half a second
  (r4k.inc section 6). It is in the core because only the core sees the guest's reads and writes of
  Count; the cost is one store at each of them. The directed test count_clock moves the clock in the
  middle of a run; the rule before fails it.
- **Stores reported to the system** (2026-12-12, Ty's OK for the core change: "Yes, fix it
  here"). `r4k_t.wrote` is set by every store the loop runs (`DX` for a store, before it
  translates) and by a block just before its first store (`t_wmark`, once a block: `kj_wrop`
  lists the stores). The core never clears it. The system reads and clears it between runs: the
  IP17 takes a run with a store, or with an exception taken (`stat_exc`), as the guest working, and
  naps only after 32,000 cycles of neither, in the kernel or in a program that goes in circles
  (sys/ip17.asm `ip17_after`; [system.md](system.md) 3.7, [ip17.md](ip17.md) "What held shad" and "A
  program that only looks"). It costs one byte store a block that stores. The tests never look at
  it, and the corpus passed with it as before (3,658 images, both ways).
- **The commonest instructions have a handler of their own from end to end** (2026-12-29): SLL,
  ADDU, SUBU, OR, ADDIU, ANDI, SLTU, DADDU, DSLL, LW, LD, LBU, SW and SD, each with its own dispatch
  to the next instruction. A dozen more read their operands inline and share an ending (AND, SLT,
  LUI, the other immediates and shifts, JR, JAL). All others are put together from routines that
  read the operands, check them, translate the address, do the access and write the result (r4k.asm
  `k_rr`, `k_ri16`, `k_ea`, `k_dx`, `k_ldw`, `k_sc` ...), which halved the interpreter. The boot
  PROMs take as long as before with the translator, and without it 0.98 of the time on all three
  boards. An interpreted instruction costs about 7 host cycles here, so a call and its return show:
  [tuning.md](tuning.md) "The interpreter's handlers" says what was tried and what it cost. An
  exception inside a shared routine drops one return address and goes to `k_exc`. The processor then
  foresees every return behind it wrong, so only the slow ways do that.
- **64-bit registers** with the R4000's 32-bit rules: 32-bit operations sign-extend their
  results, and 64-bit operations raise RI in 32-bit user and supervisor mode.
- **Translation.** A block's loads and stores go through a 2048-slot data translation cache keyed by
  the va's page, ASID and mode ("Translation and refills") those to kseg0 and kseg1
  too, which the interpreter does inline. Everything else goes through `k_xlate`. The TLB has 48
  entries with PageMask, and
  Status.TS is set only for matches that differ (as the R3000's,
  [irix-tlb.md](irix-tlb.md#two-identical-entries-for-one-page)).
- **Caches as tag arrays, with data in cache mode.** Normally Index Load/Store Tag work on all three
  caches and every other CACHE operation only translates its address. While the boot PROM and its
  standalone programs run, *cache mode* (r4kcache.asm, [below](#cache-mode-the-r4400sc-with-data))
  models an R4400SC's caches with data, parity and ECC. The system turns it off once the OS runs.
- **The FPU on SSE.** Exceptions follow the R4000's rules (r4k.inc section 8):
  - E (unimplemented) for denormal and quiet-NaN operands and for tiny results; FS=1 flushes
    tiny results instead, as in the manual's table 7-1;
  - V for signalling NaNs;
  - IRIX's softfp does the E cases, as on the hardware.

### Where the manual is silent or contradicts itself

The choices are in r4k.inc section 9 and next to each rule, marked GUESS where the hardware's
answer is unknown. The ones that mattered for IRIX:

- **32-bit addresses wrap (2026-11-13).**
  - In 32-bit mode an address is the low 32 bits of base + offset, sign-extended, as on the
    R3000.
  - The manual's notes to figures 4-4 to 4-6 call a carry into bit 31 "an undefined result" and
    say a 32-bit user program can't make one.
  - IRIX's o32 programs do. The miniroot's device setup forms sp + 0x18720 as (0x20000 + sp) -
    0x78e0. The ADDU correctly gives 0xffffffff800022c0, and the 64-bit sum with -0x78e0 isn't
    sign-extended. The core raised AdEL, the program died of SIGBUS, and the miniroot made no
    /dev entries.
  - GUESS: the hardware ignores bits 63:32 in 32-bit mode; these programs ran on Crimsons.
- **Cause.CE** is written only by Coprocessor Unusable; other exceptions leave it.
- **DMFC0 / DMTC0** raise RI in 32-bit user and supervisor mode (manual A-61). DMFC1 / DMTC1
  don't; their pages list only CpU.
- **CVT / ROUND to W or L** of a NaN, an infinity or a value out of range raise E (table 7-2).
  CVT.W's own page (B-31) says V; E leaves the decision to softfp.

## Cache mode: the R4400SC with data

r4k.inc section 7 has the rules; r4kcache.asm implements them (2026-11-14). It exists for the
IP17 PROM's power-on tests and the 6.2 diagnostics' ide.IP17, which test the caches through their
data: cpu 3 (I-cache), cpu 4 (parity), cpu 5 (secondary ECC) and path 1-41 (the tags and data,
cache-op behaviour, address alignment, the 22 R4K cache state transitions, the IP17 stress tests).
All of them pass. What it models:

- **The primary D-cache** with data, write-back, a W bit per line (written since it was filled:
  W, not the state, decides a writeback), PState CE / DE.
- **The primary I-cache** with data for Fill and Hit Writeback only. Instruction fetches don't use
  it; they read the secondary's data where it holds the line (a loader's cached stores written
  back only that far), else memory.
- **The secondary** with its own data, SState CE / DE, PIdx (va[14:12] of the primary copy) and a
  tag ECC computed on every tag write (figure 16-4's masks; ide's path 1 checks it).
  - A primary line's writeback goes into the secondary's data (memory when the secondary doesn't
    hold the line: GUESS).
  - A secondary line's writeback ("rule M") is its data with its primary sub-blocks' W lines
    laid over it, to memory only.
- **Parity and ECC.** With Status.CE, stores, Fill I and writebacks into the secondary take the
  ECC register's bits in place of the computed ones (manual pages 145 and A-44 to A-46); Index
  Load Tag SD returns the addressed doubleword's check bits. A load of a bad doubleword, a refill
  from a bad secondary line or a Hit Writeback I of a bad line takes the **Cache Error exception**
  while Status.DE and ERL are clear: ERL, ErrorEPC, CacheErr with ED, vector 0xbfc00300 with BEV,
  else 0xa0000100 (figure 5-15). Stores never raise it. The CacheErr fields beyond ER / EC / ED,
  and ER for an I-cache error, are GUESSES (the tests read only ED).
- **The CH bit** (Status bit 18) is set or cleared by SD CACHE codes 3-7 on a hit or a miss.
- **Timing.** An instruction fetched uncached from RAM pays the board's ROM latency in cache mode
  (ide's ICACHE fetch test times one loop cached and uncached and fails unless the cached run is
  faster). The value is a GUESS.

Turning cache mode off writes the W lines and then the DE secondary lines back, so memory holds
everything. The fields it needs are in `r4k_t`: `data_s` (the secondary's data), `cm_w`,
`cm_par_i`, `cm_par_d` and `cm_ecc_s` (host/b2r.asm `build_cpu` sets them). The reference
model doesn't model cache mode: the test images never use it.

**Cache mode exists from power-on only.** host/b2r.asm turns it on once, at start, and off for
good when CPU 0 has had BEV clear and its pc in kseg0 for `FAST_ROUNDS` (256) rounds in a row. A
restart through the PROM (inst's "Restart") runs with the tag arrays alone, and IRIX 6.2's probe
of the secondary then finds 128 KiB instead of 1 MiB ("Open questions").

## The page JIT

r4kjit.asm. It was written after the R3000's page JIT of 2026-11 and serves the R3000 now as well
([fast-core.md](fast-core.md) "The page JIT" has what is its own). It
starts when cache mode ends (its blocks do flat memory's loads and stores). `-T N`
starts a block at a pc fetched N times (the R3000's option and default, 8; `-T 0` turns the JIT
off), in 256 MiB of executable memory and 8 more for the translator's own tables
(`R4KJIT_BYTES`, on 2 MiB pages where the host gives them:
[system.md](system.md#310-memory-sysmemasm)); `r4ktest -J` uses a threshold of 1.

- **Blocks.** A block is a run of one decoded RAM page's instructions in host code. Operands,
  immediates and pc offsets are patched into templates ("Templates, pieces and rows" below), and
  loads and stores probe the translation cache inline. It is keyed by the page (a block table entry
  per word: a count, or code). Every pc in a block is computed from r13, the va of its page, so a
  block is right at whatever va maps the page, and r13 stays what it is from one block of a page to
  the next. Guest registers stay in `r4k_t`: rdi points among them, so that each is a byte's
  displacement away, and r11 at the data translation cache.
- **Entered only at a fetch** (k_fetch: after a taken branch, an exception, ERET, a page's end or a
  block's end, and behind an untaken branch in a page's last word), never in a delay slot. A block
  runs up to and including a jump, or a branch, and its delay slot, to an instruction it doesn't
  translate, to the page's end, or for 96 instructions (`KJ_MAXN`).
- **On past a branch that is seldom taken** (2026-12-19, `kj_compile .ext`). A block doesn't end at a
  conditional branch that goes forward and isn't a likely one, if no block starts where the branch's
  fall-through is and the branch's target was fetched at most half as often as a block's start has
  to be (4 times of 8) while this start was counted.
- **Exits.** Whatever the fast path doesn't handle leaves the block at an exact instruction
  boundary (r15, r13, rbx and r12 as the interpreter has them), and the interpreter runs that
  instruction:
  - devices (loads, and SD; other stores stay in the block, below);
  - exceptions;
  - Random reads; Cause, Compare and Count writes;
  - the TLB instructions, CACHE's Index Load / Store Tag, CFC1 / CTC1;
  - COP1 cases that aren't plain ("COP1 in blocks").
- **Translated** besides the integer instructions, loads and stores and branches:
  - COP1: the moves, loads and stores, BC1x, MOV / ABS / NEG, C.cond, ADD SUB MUL DIV SQRT,
    the CVTs and the conversions to W / L ("COP1 in blocks");
  - SWL / SWR / SDL / SDR, LDL / LDR, LL / SC, and LLD / SCD (a 64-bit kernel's
    locks and counters);
  - MFC0 Count (r15 plus the instruction's place in the block), MTC0 EntryHi, MTC0 Status (below),
    ERET;
  - CACHE other than Index Load / Store Tag: outside cache mode those only translate their address,
    so one whose page the translation cache holds is done (IRIX's flush loops, in kseg0 and kseg1,
    and a 64-bit kernel's in xkphys).
- **Device stores.** SB, SH, SW and SWC1 outside RAM call the bus from the block at the
  interpreter's cycle, then make its check (an interrupt requested, a stop). SD and SDC1 do too,
  with the interpreter's two writes, the high word first, both at the store's cycle, and one check
  after them (`kj_bus_write2`; test `sd_device`). The graphics libraries send the RealityEngine its
  words from FPU registers, 64 bits at a time: left to the interpreter, those stores were 94.6% of
  the blocks' exits on IRIX 6.2's desktop ([perf-ledger.md](perf-ledger.md) section 29).
- **Posted stores** (2026-12-19). A write gatherer takes words in order and answers nothing, so a call
  to the board for each word is a waste. The system gives the CPU a window of 64 KiB outside RAM
  (`r4k_t.post_pa`), and a block's SW, SD, SWC1 or SDC1 into it puts `{offset, word}` into a buffer in
  the core (`post_data`) and goes on, with no call and no look for an interrupt. Such a store gets there
  in one of two ways:
  - the interpreter saw it go to the window before its block was made and noted that in its page
    (`R4K_PG_POST`): then the block has a form made for it, some 20 host instructions in line
    (`p_po`, r4kjit.asm), which checks the page and takes any other address the ordinary way;
  - else at the end of an ordinary store's way to a device, some 40 (`POST`).

  The window's pages have a store key that no ordinary store's probe makes (r4k.inc 11). The core calls
  the system (`post_fn`) when the buffer is full, behind a store whose offset says "send what you have",
  and when the CPU has taken an exception with words in the buffer, so that a kernel finds its program's
  words gone. The system empties it before any other device access of that CPU and at the end of each
  run. The interpreter's stores and partial ones go to the bus, behind the words that wait. The contract
  is r4k.inc section 12; its users are the Onyx with its CPUs on threads ([ip19.md](ip19.md)
  "Threads") and, the Crimson, whose window is its pseudo 3-way page
  ([ip17.md](ip17.md#posted-stores-2026-12-20)); the test is `posted`. It took 0.8 ms of a game's frame
  of 11.3 on the Onyx and 9 of 21.4 on the Crimson ([perf-ledger.md](perf-ledger.md) sections 31 and
  36). Decision (Ty, 2026-12-19): the R4000 core may have a queue of its own for drawing words.
- **Status written in the middle of a block** (2026-12-20). IRIX 6.5's kernel writes Status four
  times for a lock and its release: interrupts off, then the level, and off and back again, the last
  in the delay slot of the return (CONFIRMED in 6.5.22's kernel: `mutex_spinlock`,
  `mutex_spinunlock` and the two for a bit's lock). Each such write ended its block and called the
  core (`k_status_changed`), and one in a return's slot kept the return off the host's return stack.
  Yet only IE and IM change, so nothing follows from it but whether an interrupt may come. Now the
  block writes the bits and goes on when only those have changed and no pending cause gets through.
  For any other bit, or with one pending, the instruction's stub (`t_dev_status`) calls the core,
  and the block goes on after that as well, unless the mode or ERL is another one, an interrupt is
  due or the run is to stop; then it ends behind the instruction. Test `status_write`.
- **Self-modifying code.** A store to a word a block was made from kills its page's blocks; DMA
  does the same. When the JIT's memory is full, every decoded page and block is dropped
  (`k_flush_pages`).
- **x64ok once per block.** A block with a 64-bit operation (`AT_64`, noted by the TR pass)
  checks x64ok once before its first instruction (`t_x64g`; its exit is the first
  instruction's, so the interpreter raises RI where it should), and no template checks it. x64ok
  can't change inside a block.
- **Moves and compares with $zero.** ADDU / OR with $zero as an operand (MIPS's `move`) copy the
  other register (`t_mov*`), and a BEQ / BNE with $zero compares the other with 0 (`t_cs`, `t_ct`):
  no load of `regs[0]`.
- **Profiling.** `kj_log` records each block (where its code and each instruction's code are, its
  pc and pa, the sampler's count, where its end starts and which end it is) for `-z FILE`;
  [tools/r4kprof.py](../tools/r4kprof.py) reads the samples by block, guest pc and operation, and
  counts a block's entries and ends apart from its instructions.

### Templates, pieces and rows

Most of the forms of the instructions are the same few steps in another order. 182 templates are
written out (`TBEG`, section `.kjt`), and most of these are pieces (`p_*`): load rt, look the
address up, write the word, find out whether the page held code. An instruction's template is then a
**row** of pieces (`SEQ`, 177 of them), a byte for each: `SEQ t_sw, p_vrt, p_wr, {p_fw, HA_C},
OTHER, p_slow, p_kw, p_code, p_jb`. The number beside a piece is what the piece has as a field, and
`OTHER` goes on in the cold part ("Hot code and cold code").

- **`kj_put`** writes a template or a row into the block: it copies each piece and fills its fields,
  a list of places and kinds (`FIELD`), from what `kj_compile` has set for the instruction. A piece
  that comes for singles and doubles is a pair (`PAIR`), of which `kj_alt` takes one.
- **`r4k_jit`** makes the pieces' heads (where each begins, how long, how many fields) once, and
  what is the CPU's own among the fields.
- **`KJ`** lines say what an operation takes: its class, its template or row, and what it reads
  (`kj_ops`, `kj_attr`).

The host code of a block is what it was, but for the order of a compare and a move beside it in a
branch. Making a block takes 3.7% longer, which is less than 0.1% of a boot (MEASURED). The
templates and their lists are 9.7 KB of the program instead of 43. The memory of the old and the new
translator, after the same boot of three machines, was compared block by block: of 46,363 blocks
that both had, 69 differed, none of them by a template.

### Block ends

- **Ways.** An end whose next pc is known when the block is made (on in sequence, a conditional
  branch's target, what follows its delay slot) is a plain `jmp` or `jcc`, a *way* (`kj_way`). In
  the block's own page it goes straight to the block there, or, when there is none yet, to a link
  stub: `kj_link` points the jump at the block the first time it finds one. The same physical page
  whatever va maps it, so nothing needs translating, and nothing has to be set on the way. A way to
  another page goes to a stub that looks the pc up.
- **Dead blocks.** When a page's blocks die (`kj_kill_page`), each one's entry becomes a 5-byte `jmp`
  to its word's stub at the start of the JIT's memory (`KJ_DEAD`: one of 16 bytes for each of a page's
  1,024 words), which puts the pc in r13 and goes to `k_fetch`. So a jump made earlier never runs dead
  code.
- **GO**, for the ends whose next pc isn't known (JR, JALR, and what the direct forms below can't
  take): the inline window lookup. When the next pc is in another page GO does `k_fetch_slow`'s
  translation cache path itself: the key, the slot's decoded records (`dtlb_rec`), the window set from
  them, the block in the table, the block's own indirect jump. kseg0 / kseg1 in kernel mode take the
  decoded page from `pages[]`. A missing slot or page, or a pc that isn't sign-extended in 32-bit mode,
  still goes to `k_fetch`. A way to another page leaves the window's test out: it would fail.
- **A conditional branch's forms** (2026-12-19, `kj_fbr`). Ordinarily the branch puts its outcome in
  rbx and its target in `ds_target` before its delay slot, as the interpreter does, and the end tests
  rbx. Most delay slots need neither (`kj_slok`), and the branch is then in a short form: the compare
  after the slot, right before the `jcc` (1: the slot writes nothing that the branch compares); the
  compare before it and the condition in r10b (2: it does); or, for a likely branch, a jump over the
  slot when it isn't taken (3). Only a stub that leaves the block from the slot, or asks `kj_dmiss`
  there, still has to set rbx and `ds_target`, and does it itself (`.sstate`). Test `slots`.
- **Calls and returns on the host's return stack.** A call's end (JALR: `t_end_call_c` / `_g`; JAL's
  direct form is below) pushes its return pc (pc + 8) and calls its own GO, so the host's return
  stack holds the continuation after the call, and a return's end (JR $ra, `t_end_ret`) takes it
  with RET. The continuation checks that the return went where the call comes back to, then chains
  to the block after the call's delay slot; else (longjmp, a context switch, a return the
  interpreter made) it goes by GO and stops RETs to the levels under it, which are out of step too.
  The host stack: 16 bytes a level (aligned for the helpers' calls), at most `R4K_RS_MAX` (64)
  levels (`rs_min`), a RET only below `rs_floor` - set by `r4k_run`, by `k_flush_pages` (the older
  continuations were in the blocks it frees) and by `k_status_changed` when dprobe changes (another
  ASID or mode may have the same return pc in another page) - and `k_exit` puts rsp back
  (`rs_frame`). The return doesn't look whether the caller's page is still in the TLB; an exception
  does ("What it is", the fetch goes first). `kj_link` takes the target's record from r12 (CHAIN's),
  not the fetch window: a continuation comes back with the callee's page in the window. Returns
  paired 98% of the time in 099.go, 85% in 147.vortex (2026-11-25).
- **A JAL's direct call.** A JAL's target is known when its block is made, and so are the data
  translation cache slot its page translates through and its word in that page. Its call's end
  (`t_end_calld`) goes straight to the callee's block when the slot holds the target's key and the
  decoded page (`dtlb_rec`) it was linked with: a compare of the key, of the records, and a direct
  jump. `kj_clink` points the jump and writes the records down the first time, and again when the
  slot holds another page (a remapped page, another program); anything else - another key, no records
  (a kept slot has none), no block - takes GO. The records are a quadword apart from the code, so that
  under threads each of the two is patched by one store; with one thread they are an immediate. The
  window stays what it was (valid for its own page). J goes the same way without a level of the stack
  (`t_end_j`, 2026-12-19). JALR keeps `t_end_call`. The fields are `K_JKEY`, `K_JREC` and `K_JTOFF`.
- **The kernel's own calls** (2026-12-19, `t_end_callk`, `kj_klink`): from kseg0 to kseg0, when the
  block was made there. Neither address is translated, so a link made once is right while the target's
  block lives: one compare, of r13 with the page the block was made at (another address of the page
  takes GO).
- **Behind an untaken branch in a page's last word** (2026-12-22, `k_after_slot`). Such a branch is
  the loop's: its delay slot is in another page. When it isn't taken, the loop looks for a block
  behind the slot. (In 146.wave5, compiled for MIPS IV, such a branch lies in a loop of 100
  instructions: going on by itself to the next taken branch, the interpreter took half the
  benchmark's time.) Nothing the guest sees changes. Behind every untaken branch it would make 24%
  more blocks for 147.vortex, many of them the same code again, and take 3.5% more time.

### Hot code and cold code

The JIT's memory is in three parts: blocks (the first half), their cold code (the next seven
sixteenths: `r4k_ctx_t.jit_cold`) and the FP cells (the last sixteenth: "COP1 in blocks"). Into
the cold part go every block's stubs (exit, device, miss, link) and each template's slow way
between `COLD` and `HOT` (the TR full probe, STX's slow way, the cells' refills, the FP results'
zero rules): `kj_put` copies the rest together and the COLD part to `jit_cold`; in a row the pieces
behind `OTHER` are the cold part. A jump across is
an `XJ` (rel32 whose placeholder is the target's offset in the template; a label at COLD's offset
is the hot code's end for a jump from the cold part and the cold part's start for a jump into
it). Why: written together, the blocks took 150-190 bytes of host code per guest instruction and
099.go's blocks holding 80% of its samples were 2.4 MB, more than the host's second-level cache;
split, 63-73 bytes per guest instruction and 0.84 MB (2026-11-16).

### COP1 in blocks

The R4000 traps to software (E) for denormal and NaN operands and tiny results, and sets FCR31's
Cause and Flags on every operation. The blocks do the common case on SSE and leave the rest to
the interpreter (`r4kfpu.asm`):
- **The guard.** At a block's first COP1 instruction, `t_fguard` checks Status.CU1 and Status.FR
  against the block's (operands' places in `fpr[]` depend on FR) and that FCR31 enables no trap.
  Otherwise that instruction exits: CpU, or the interpreter with the other FR. Status and FCR31
  can't change inside a block, so one check covers the rest.
- **Operations** (ADD SUB MUL DIV SQRT, the CVTs, the to-integer conversions): an operand that
  isn't normal or zero exits before the operation; a result that isn't normal exits before it is
  written, a zero kept only where it is exact (ADD / SUB always; MUL with a zero operand; DIV and
  SQRT with a zero fs). So a translated operation raises at most Inexact. (Under IRIX the checks
  are fewer: below.)
- **Flags, lazily.** That Inexact is left in MXCSR.PE. `FOLD_I` (r4k.inc) ORs it into Flags.I
  where FCR31 is read or MXCSR reloaded: the interpreter's FPU entry (which clears MXCSR's flags
  at its end), CFC1, the run's end. Cause isn't written by translated operations (GUESS: only the
  handlers of enabled traps read it, and with a trap enabled the guard exits). `r4ktest -J`
  therefore doesn't compare Cause and Flags.I (registers). The older fuzz sets (`s1` to `s6`
  in `build/corpus/r4000`) store FCR31 to memory, where a stale Cause shows, so they fail with
  `-J`; the JIT runs `j_s1` to `j_s6` (`fuzz4.py --jit-safe`) instead.
- **Operands the block knows are good.** A translated operation leaves its checked operands and
  its result normal or an exact zero, or exits. `kj_compile` tracks that per block (`.fstate`:
  `kj_fgd` for 64-bit registers holding such a double, `kj_fgs` for FGRs holding such a single;
  MOV / ABS / NEG pass on their operand's state; loads, moves and the integer results of the
  conversions to W / L are unknown; a 32-bit write makes its 64-bit register unknown as a double
  and the reverse) and picks the template without the check of an operand already known good (ADD
  SUB MUL DIV in four forms, SQRT and the conversions in two).
- **The FP domain.** Results are stored from xmm0 (VMOVSD / VMOVSS) after their check, LWC1 /
  LDC1 load and SDC1 stores through xmm1 (VPSHUFD swaps a doubleword's words for RAM), so the next
  operation's load of an FPR comes from an SSE store. An operation whose operand is the result
  just computed (`kj_x0`: which FPR xmm0 holds, as `.fstate` keeps it; a write to that register
  ends it) takes it from xmm0 (`.rec_fpux`: fs or ft in xmm0, the other operand checked or not).
  `kj_dmiss`, `kj_bus_write` and `kj_bus_write2` keep xmm0 for the block (the TLB search uses it;
  the bus is Win64).
- **Cells for FP loads and stores.** LWC1 / LDC1 / SWC1 / SDC1 that aren't TR take the
  translation cache's slot from their own cell (`p_rdc`, `p_wrc`: a dword in the JIT memory's last
  sixteenth, the slot the access used last time) instead of hashing the va, so the probe's loads
  wait for nothing but the cell: an FP loop's array walk stays in one page for 512 doubles. A
  stale cell takes the hash out of line and writes the cell. The integer loads and stores have no
  cells: their sites move between pages, and each move is a mispredicted branch (measured slower:
  notes).
- **The conditions are bytes** (2026-12-22, `r4k_t.fcc`; r4k.inc section 8). While the core runs, C.cond
  writes its condition into a byte, and BC1x reads it there. In FCR31 a compare had to read, change and
  write the whole register, so each compare waited for the one before it, however little the two had to
  do with each other: 104.hydro2d, which compares in its innermost loops, now takes 0.69 of its time.
  `k_fcr31_out` makes the bytes from FCR31 at a run's start and in CTC1, `k_fcr31_in` puts FCR31
  together for CFC1 and at the run's end, so outside `r4k_run` FCR31 is whole, as it always was.
- **Compares are exact** (2026-12-22). C.cond compares the values as they are, denormals too,
  whatever FS says: the manual's table 7-1 lists the operations that E and FS are for, and it isn't
  one of them. Under IRIX, with FCR31.FS set, the host's DAZ bit is on (below), and DAZ makes every
  denormal 0 for the host's compare: until this day two different tiny numbers were equal, in blocks
  and in the interpreter. Now a block whose compare says "equal" also looks, without a branch,
  whether the two operands have the same bits; if they haven't (0 and -0, or DAZ at work), it
  compares them as integers out of line. The interpreter compares with DAZ off (`fo_c`). `r4ktest
  -F` found it.
- **Under IRIX** (`r4k_t.fp_ieee`, set with IRIX's native refills; `-x` clears it; on the R3000,
  after a test of IRIX 5.3's own answers, [tools/cputest/fpe.c](../tools/cputest/fpe.c)):
  - **No operand checks.** ADD SUB MUL DIV and SQRT check only their result (`kj_compile
    .rec_fsd`). A denormal operand gets SSE's IEEE answer - MXCSR has no FTZ or DAZ - which is
    the answer the R4000's E exception would have had IRIX's kernel compute; an infinity or a NaN
    operand gives an infinity, a NaN or a zero the zero rules don't keep, all of which exit, and
    the interpreter does the operation as before. What differs is only that the kernel doesn't
    emulate (or count) those operations. The tests see the E exception itself (`fpu_e` and about
    45 images of each fuzz set fail without the checks), so it is IRIX's only. Why: values from
    LDC1 are unknown to `.fstate`, so in load-fed code (107.mgrid's stencils) both operands of
    nearly every operation were checked, two thirds of an operation's code.
  - **Results checked only for a NaN.** The result of ADD SUB MUL DIV SQRT exits only when it is a
    NaN (`FRESN`: `vucomisd xmm0, xmm0; jp`). An infinity (overflow, division by zero), a denormal
    or a zero from SSE is the result the R4000 or IRIX's emulation of its E exception gives; the
    flags come along lazily: `FOLD_I` folds MXCSR's ZE / OE / UE into FCR31's Z / O / U as well as
    PE into I (only under `fp_ieee`: elsewhere an operation that exited may have left them). A
    NaN's encoding is x86's, so that one still exits. `.fstate` doesn't count these results as
    known good (the conversions check them).
  - **FS.** With FCR31.FS set, IRIX's emulation flushes a denormal operand to zero (6.5.5,
    `softfp_dispatch`), and Performer runs so (perfly drew no car in the desktop check before this).
    So MXCSR's DAZ follows FS (`k_fcr31_out`, at a run's start and CTC1); the interpreter checks its
    operands before it computes, and DAZ leaves results alone. FTZ follows FS as well, so a tiny
    result is flushed as the R4000 flushes it - to zero in RN and RZ; in RP and RM the R4000 flushes
    to the smallest normal, so then `fp_nojit` keeps FP out of blocks (`t_fguard`). Left: IRIX sets
    Inexact for each such flush, the JIT doesn't.
- **The zero rules out of line.** MUL, DIV, SQRT and CVT.S.D keep their zero rules in the
  template's COLD part (`FRES_TAIL`), ADD and SUB have none, so a normal result runs straight on.

### Translation and refills

- **The data translation cache.** 2048 slots (`R4K_DTLB_N`); a va's slot is (va >> 12) mod 2048,
  so a program's pages 8 MiB apart share a slot, and kseg2 and xkseg pages share with kuseg's. A
  slot holds a key, the xor, the host address and a store key; `dprobe` (the ASID and the mode) is in
  every key. `r4k_t` (the registers, the TLB and the cache) is on a 2 MiB page where the host has them.
- **One compare decides** (2026-12-19). Every load and store probes the cache, so whatever could be
  decided when a slot is filled was taken out of the probe (ten bytes and a test: 5.4% of SPEC CPU95's
  time when measured by itself):
  - the address bits that would misalign the access stay in what is compared and are clear in every
    key, so a misaligned address misses, and the interpreter raises the address error;
  - a device's page has no key and no store key: a load of one misses, and a store looks for a
    device (`R4K_PA_BUS_BIT` in the slot) only when both keys have failed (`STSLOW`);
  - addresses of 32 bits that aren't sign-extended never get a slot (`r4k_t.dtlb_wide`: which modes
    have 64-bit addresses), so the width isn't part of the key;
  - supervisor mode, ERL and cache mode have no slots: their `dprobe` (`R4K_DTLB_NOPROBE`) is in no
    key, and each access takes `k_xlate`.

  Tests `misaligned`, `device_page`, `page_zero`, `width_switch`, `supervisor`, `erl_page0`.
- **xkphys pages are in it too** (2026-12-17). xkphys (R = 2) has no TLB entry, only the physical
  address in the va and the cache attribute in bits 61:59, and without this each such load and store
  would take `k_xlate`'s long way. IRIX 6.5's 64-bit kernel on the Onyx keeps its text and data
  there ([ip19.md](ip19.md) "The 64-bit kernel"); IRIX 6.2's 32-bit one uses kseg0. `k_xlate` enters
  such a page, RAM or a device's, with the key of its va and `dprobe`, like any other, and no owner
  (`dtlb_own` 0), since no TLB write can make it wrong; not in cache mode, and not under ERL.
  Nothing the guest can see changes. The Onyx's boot and desktop run 1,785 M cycles a second with it
  instead of 377 on one CPU, and 492 M instead of 94 on each of four (one host thread, 2026-12-17).
- **And so are kseg0's and kseg1's** (2026-12-20): a block that looked for those two segments first
  and masked their addresses itself would need five instructions more in each load and store of IRIX
  6.5's kernel, whose addresses are in xkphys, and for 6.2's, whose are in kseg0, 20 where the probe
  takes 12. `k_xlate` enters such a page like one in xkphys, and kernel blocks have the same loads
  and stores as a program's. What these addresses name is fixed but for Config.K0, so a write of
  Config empties the cache. The key has the ASID in it, so a page is entered again after a change of
  ASID. Test `unmapped`.
- **A TLB write forgets only its own entry's translations.** Each slot records the TLB entry that
  filled it (`dtlb_own`); `k_dtlb_drop` empties that entry's slots, or everything when the new
  contents overlap another entry. For 4 KiB pages that is two slots (s and s ^ 1: the slot hash's
  bit 0 is va bit 12); larger pages still scan the owner bytes. The overlap test is skipped for a
  refill's entry that is 4 KiB and not global (`k_tlb_wr_missed`): its address has just missed,
  so any entry that overlapped it would have matched the address.
- **IRIX's invalidated entries.** IRIX invalidates a TLB entry by writing EntryHi = K0BASE,
  EntryLo = 0 (6.5.5: `flush_tlb`, `unmaptlb`, `invaltlb`), so its invalidated entries all
  match one another, and the overlap test would empty the whole cache on each such TLBWI (48
  times in a `flush_tlb`). An entry no address can match - R = 3 with va[39:30] = 0x3fe (ckseg0 /
  ckseg1, the 32-bit kseg0 / kseg1) or R = 2 (xkphys): those are never translated - overlaps
  nothing.
- **Fetches use the translation cache.** `k_fetch_slow` probes it inline (fetches fill it too),
  and a slot remembers the decoded records of its page once `k_fetch_slow` has fetched through it
  (`dtlb_rec`), so the next fetch from that va page (a program's calls and returns between its own
  pages) sets the window straight from the slot. kseg0 / kseg1 in kernel mode take the decoded
  page straight from `pages[]`. A slot's fill clears it; its key's checks (ASID, mode, the owner's
  drops) keep it right.
- **The fetch window keeps its TLB entry** (`r4k_t.win_own`): a TLB write empties the window only
  when it replaces the entry the window's page came from, and `kj_dmiss` puts the window back after
  a refill whose mode changes emptied it.
- **Native refills** (`r4k_t.refill_fn`, sys/irixr4k.asm): a refill with EXL clear (vector 0, or
  0x080 for XTLB: IRIX 6.2's n32 programs run with UX set, IRIX 6.5's kernel with KX) calls the
  system's hook where it would go to the vector. For IRIX 6.2's uniprocessor handler (two forms,
  15 and 13 instructions, checked word by word each time) and IRIX 6.5's (2026-12-17: its prolog
  and utlbmiss, 22 instructions, or the handler the PDA names once IRIX has patched the prolog,
  utlbmiss or utlbmiss2; [ip19.md](ip19.md) "The 64-bit kernel") it does what the handler and its
  ERET would, r15 moved on by the handler's cycles; a load that would miss leaves it to the
  vector. The handler's page-table load is translated through the translation cache when it holds
  the page (IRIX 6.2's tables are in kseg2, 6.5's in xkseg), and the hook returns the entry it
  wrote, from which `kj_dmiss` fills the cache (`k_xlate_entry`). `-x` turns it off. The run's
  report counts refills and native ones, and why the rest went to the vector. `r4ktest -I` runs
  the tests with IRIX 6.5's hook (test/r4k/cases/irix65_refill.s4 and irix65_patched.s4 hold its
  forms; with the hook, the same results and the same cycles).
- **The light refill.** A refill from a block (`kj_dmiss`) sets the exception's registers
  (`k_exc_regs`: BadVAddr, EntryHi, Context, XContext, EPC, Cause) but not EXL, and calls the
  system's `r4k_t.refill_lite` (IRIX's: `irix_refill_lite`, `irix65_refill_lite`), which loads the
  handler's page table
  with kernel mode's key itself (EntryHi's ASID << 4 | KX << 3) and whose ERET is only the LL bit:
  the mode bytes, `dprobe` and the fetch window never change, as the handler's EXL and its ERET
  would have put them back anyway. A page-table load the cache doesn't hold leaves it to
  `refill_fn` (the exception taken for real, `k_exc_set` writing the same registers). The hooks
  check the handler's words with 32-byte compares, and write EntryLo0 / 1 themselves. The
  interpreter's refills (`k_exc_nd`: nearly all instruction fetches into a code page the TLB lost)
  take the same way.
- **Stale data pages.** A physical page that once held code (another program's, freed and given to
  this one for its data) stays decoded until the arena's next flush, and until then every store to
  it takes the slow way (its `code[]` byte, `k_mark_stale`). So `k_mark_stale` counts stores to
  words already stale (stored to again without having run since: data, `R4K_PG_DATA`) and at 256
  drops the decoded copy (`k_page_drop`, r4kdec.asm): its blocks die, `pages[]` / `code[]` forget
  it, no slot gives its records (`dtlb_rec`) and the slots that translate to it get their store keys
  back where D allows. Not while it is the fetch window's page (the count starts again). Fetched
  again, it is decoded afresh. A doubleword store's second `k_mark_stale` (`p_coded`, SDL / SDR)
  finds the page gone when the first dropped it, and does nothing. The run's report counts them
  ("pages dropped": about 300-400 a run, 2026-11-16).

### Loads and stores that miss: refills inside the block

A translation cache miss jumps to the instruction's miss stub (`JM`, `t_miss`), which calls
`kj_dmiss`:
- **The TLB holds the page:** `k_xlate` fills the cache, and the block runs the instruction again
  from its start (nothing in it has changed yet).
- **A refill the system's hook does** (IRIX's handler): the exception's state is set as `k_exc`
  sets it (`k_exc_set`, split out of `k_exc_nd`), the hook runs the handler and its ERET, the cache
  is filled from the entry it wrote, and the block goes on at the instruction with r15 moved on by
  the instruction's own cycle, the handler's, and the branch's again for a delay slot (ERET returns
  to the branch, which does what it did: a branch reads no register the handler writes but k0 /
  k1).
- **Anything else** (TLB Invalid, Mod, address errors, EXL or BEV set, `-E`'s hook) goes to the
  interpreter through the instruction's exit stub, which raises it. A refill the hook declines
  after the state is set (a page-table load that would itself miss) runs the vector.
- **The code's own page.** The R4000's two-entry instruction TLB "is completely invisible to
  software" (the manual, p. 31): it never keeps a translation the joint TLB has lost, so when the
  handler's TLBWR replaces the entry that mapped the code being run, the next fetch takes a refill
  of its own. The block goes on only if a fetch at EPC still translates (the code page's cache slot,
  else `k_xlate`); otherwise the loop goes on at EPC, as `k_exc_nd` does after the hook (INFERRED
  from that sentence; the interpreter re-translates after every TLB write too). Running the rest of
  the block on regardless broke IRIX: 146.wave5 died of SIGBUS with kernel values in its registers
  (`sp` on the kernel stack, `at` = 0x80000000). How IRIX sees the difference is not understood
  ("Open questions").
- **The window:** a refill doesn't empty the fetch window ("Translation and refills").

With misses that leave the block the SPEC load had 165 million exits, nearly all TLB refills, each
then interpreted from the faulting instruction until a block began again; so it has 8.6 million
(mostly the kernel's DMTC0 EntryHi and TLBWI).

### Translation reuse (TR)

Each block's loads and stores through one base register (`kj_trb`: the register most of them use,
two at least, picked by a pass over the block's records) keep the last translation in r12 and rsi
(its host addend), registers no template otherwise uses; a later access to the same page skips the
probe, and the full probe, out of line, sets them again. The block's other accesses keep the plain
probe, so two pointers walking two pages don't make each other miss. The miss stub and MTC0
EntryHi clear r12.
- r12 is the page's va, -1 for none; an access compares its own va's page with it, the bits that
  would misalign it included. In a block that stores through its TR base only a page that stores may
  write directly goes into r12: that block's loads take the full probe from a page that isn't one.
- The block's first TR access is the plain probe inline, which then sets r12 and rsi (the `_ts` /
  `_uts` variants, `kj_trset`; the FP ones too), so the full probe out of line runs only when the
  page changes.

The gain is small: the SPEC load's loads are bound by the guest's own dependent loads, not the
probe (the hottest place in LW's code is the instruction after the data load).

### Kept translations

The R4000's TLB has 48 entries of two pages. IRIX's processes touch hundreds of pages, so on the
SPEC load one instruction in 350 took a TLB refill (the T list: 177 million in a run), and
147.vortex, 125.turb3d, 146.wave5 and 132.ijpeg spent a quarter of their time on the refill path -
nearly always to load again a translation a TLBWR had thrown out a moment before. So a TLBWR
that replaces a user entry (R = 0) of 4 KiB pages that isn't global keeps what that entry gave the
data translation cache: its slots stay, marked kept (`dtlb_own` bit 7, with the index the entry
was at), and the page's loads and stores go on through them without a refill (r4kmmu.asm
`k_dtlb_drop`, `r4k_t.tlb_keep`). The guest's TLB is what it was; only the host's cache holds more.

A kept translation is right only while the PTE it came from is, and IRIX changes a valid PTE only
where the hardware TLB can't hold the entry any longer (IRIX 6.5.5; IRIX 6.2's kernel the same in
IDA, build/ip17/ida62/unix62.dis):
- **One page:** it probes for the entry and invalidates or replaces what it finds (`unmaptlb`,
  `tlbdropin`, `unmodtlb`: TLBP first). A TLBP drops what is kept for its VPN2's two pages.
- **A whole address space:** it gives it a new ASID (`new_tlbpid`) and reuses the old one only
  after `invaltlb` has written every random index since its last use: `tlbpid_use` writes one,
  round 8-47, every sixth time it runs, and the LRU list holds 255 ASIDs, so on the hardware no
  entry of the old ASID is left. So a TLBWI drops every translation kept from its index, as if
  it had stayed there; `flush_tlb`'s TLBWIs drop all of them. It looks for them only when the index has
  had any since its last TLBWI (2026-12-20, `r4k_t.kept_idx`): IRIX 6.2 writes a wired entry at each
  system call's start and end, and going through the 2,048 slots for nothing was a tenth of a short
  call's time.
- **Any TLB write** supersedes what is kept in the new entry's own two slots.

A kept translation is never used for a fetch: `k_fetch_slow`, GO (no records in a kept slot) and
`kj_dmiss`'s check of the code's page take the TLB's answer, a refill of the guest's own (the
question below about blocks whose code page lost its entry stays where it was). A store that needs
D, clear in it, goes to `k_xlate`, which searches the TLB: a refill, as the hardware would take.
Only with IRIX's native refills (the IP17 and the IP19 set `tlb_keep` with `refill_fn`; `b2r -d` or
`-x` turns it off); the tests keep the TLB exact.

**IRIX 6.5 on the Onyx** (2026-12-19) keeps the same rules on each CPU, by 6.5.5 (INFERRED for
6.5.22): `unmaptlb`, `tlbdropin` and `tlbdrop2in` probe first, `tlbclean` has every CPU probe,
`tlbcleansa` and `tlbsync` write every random index or take the ASID away, and `tlbpid_use` is
6.2's. Its pages are 16 KiB, four slots each. [tools/cputest/vm.c](../tools/cputest/vm.c) checks it
in 6.5.22 itself: fork and its copies on write, mprotect, munmap and mmap at the same addresses, and
shared memory, on 8 and on 24 CPUs; every page read back right.

**The kept pairs** (2026-12-19, `r4k_t.kept`, 4096 of them). A kept slot lives until another page 8
MiB away takes it, and a program that works on tens of megabytes took the refill again. So the entry
that a TLBWR replaces is also written into a table, by its VPN2 and ASID, and a load or store that
misses the cache looks there before the TLB (`k_xlate .mapped`). The same things drop it that drop a
kept slot. In a game's heavy scene on the Onyx (sgironwail's `ad_tears`) that took 165,000 refills a
second away and some 0.35 ms of a frame's 13.8. The run's report counts them ("pairs used").

The result (2026-11-25): the T list's refills fell from 177 million to 8.8 million (10.9 million
translations kept, 10.7 million dropped again). +17.6% over all 18 (three rounds; 147.vortex
1.56x, 146.wave5 1.48x, 134.perl 1.41x, 125.turb3d 1.36x, 126.gcc 1.26x, 099.go 1.15x), every run
validating; the desktop check (`-G -2`, the validation layer with BREAK) and the in-guest compile
test clean; IRIX 6.2's desktop session took 4.6 million refills instead of 17.3. A cache of 4096
slots took the T list's refills down to 6.3 million and was no faster (0.998: the larger cache
costs what it saves).

### Time: exact in the tests, soft in the system

Whether a block may run past the check limit by its length is a mode of the context's
(`r4k_ctx_t.jit_soft`):
- **Exact** (the tests, and `-y`): a block starts with `if r15 + n > r14, run the
  first instruction on the interpreter` (`t_enter`, n the block's instruction count), so the
  timer, the run's end and every other check fall where they would without the JIT, and a run
  with the JIT gives the same cycles, instret and state, which the test images check.
- **Soft** (the system's default): a block starts whenever the check isn't due (`t_enter_soft`:
  r15 < r14) and may finish up to its length past it, so the run's end and the R4000 timer's
  interrupt can be late by at most a block (97 cycles, `KJ_MAXN` + 1). Exact ends had each round
  of the run loop end with up to a block's worth of instructions one at a time on the
  interpreter, whose pcs mid-block then became block starts of their own: soft ends halved the
  blocks the SPEC load makes (142 thousand against 287) and left the JIT's memory unflushed.

When `t_enter_soft` finds r15 at the limit, the loop makes its check (`k_check_blk`: the timer,
an interrupt, the run's end) and then goes back through the page's table (`k_fetch_in`) to the
block, instead of running on from the block's first instruction on the interpreter until the next
taken branch. ERET (in a block and in the interpreter) and the interpreter's native refill set
r14 = 0, for a check before the next instruction, only when an interrupt is due (`int_req`): the
timer and the run's end are r14's own already, and a native refill can't change the interrupt
request.

### The memory behind the devices

A board may have devices where RAM is too and tell them apart by the access (2026-12-17): on the
IP19 an uncached access to 0x1000_0000-0x1fff_ffff goes to the devices and a cached one to RAM,
and that RAM is uncached at 0xf_f000_0000 ([ip19.md](ip19.md) "The physical map"). The board says
so in `r4k_t.io_lo`, `.io_len` and `.io_alias` (r4k.inc section 4). Inside the core such an
uncached pa carries `R4K_PA_BUS` (`k_unc_pa`), so that it is past every RAM's end; the callbacks
get it without. The interpreter translates kseg0 and kseg1 inline by masking below `kseg_lim` (2^29, or
`io_lo` when that is lower), and a fetch there is from RAM below `ram_kseg`.

### Tried and dropped

Measured and not kept: result forwarding between instructions, per-register translations, a second
TR base register, TR kept from block to block, a filter in front of the TLB search, a user page
table, the probe as a shared helper, more COLD parts and cells for the integer loads and stores, a
larger translation cache, and a 16 KiB page's four slots filled together.

## The second tier: regions

r4kopt.asm (2026-12-25), included at the end of r4kjit.asm, so all three cores have it. A block is a
row of templates: every guest register is in memory between two instructions, every load and store
looks its page up for itself, and at a branch the block ends. That is quick to make and right for
code that runs a few hundred times. For the code where the time goes a *region* is made: what the
guest runs from one pc on, with its branches, its loops and the small functions it calls, up to 640
instructions of it, with guest registers in host registers. The load it was written on is SPEC
CPU2000 ("SPEC CPU2000 as the load").

- **When.** A run of the CPU ends at a block's entry (`k_check_blk`, when the check is due), so
  where runs end is a sample of where the time goes. Each such end counts for its pc (`R4K_PG_HOT`,
  a byte a word), and the 32nd makes the region (`ko_hot`, `ko_compile`). It takes the block's place
  in the page's table, and the block's first bytes become a jump to it, for the ways that other
  blocks have there.
- **What is in it.** The basic blocks reached from the pc by branches and jumps, on 8 pages at most
  (`ko_pgmax`), but only what has run (`ko_warm`): a branch to code that hasn't leaves the region. A
  call is taken in if the function is small, 128 instructions with all that it calls itself
  (`ko_smax`), 3 calls deep at most (`ko_depmax`): each call has its own copy, so that the return
  goes on inside. A JALR counts as a call to a known function when its register was loaded from the
  global offset table, as IRIX's programs do it; the code then compares the register with the
  address it was made for. An instruction without a handler here (CP0's and the TLB's, CACHE, ERET,
  LL and SC, SWL and its like, CFC1 and CTC1) ends a region. So does what isn't known or doesn't
  fit; a region that would be too large is tried again at half its size.
- **Entered and left as a block is.** All guest state is in memory then, and the ways, the ends and the
  stubs of the first tier serve both.
- **Guest registers.** While the code is made, each has a description (`ko_t`): the host register it
  is in, if any, whether its place in memory is older, and what is known of the value - a constant,
  a sign-extended 32-bit value, or a 32-bit result whose extension isn't made yet. A 32-bit
  operation is one host operation without the extension, which comes only where 64 bits count, and
  in a program with 32-bit addresses that is seldom. What is written again before it is read is
  never stored.
- **Blocks and loops.** The first way to a block that is made decides which registers are where at
  its start, and every other way makes its own state the same (`ko_conform`). Before a loop, the
  registers that it uses are loaded (`ko_header`), and the way back looks whether the check is due
  and leaves there if it is. A loop that has a second way in, past its head, gets a state that any
  way can give.
- **Addresses.** Loads and stores through one value of a base register and close to each other (64
  bytes; 512 through $sp, a frame) share one check: that they are all in one page which the
  translation cache has. The page's host address stays in a register, and each of them is one host
  instruction then. With the address of a page known, a new address in it takes a subtraction and a
  compare. When a check fails, the same code as for a block (`kj_dmiss`) brings the translation, and
  the region goes on.
- **Floating point.** FPRs live in xmm2 to xmm15, singles and doubles apart. Regions have floating
  point only under IRIX (`fp_ieee`, "COP1 in blocks"): there the host's result is the guest's,
  unless it is a NaN, which leaves the instruction to the interpreter. The conditions are bytes in
  registers, and a branch right behind its compare is the compare.
- **Branches.** The compare is made behind the delay slot where it can be, and is one instruction
  with the jump. A likely branch's slot is a block of its own, on the taken way alone.

**A fault inside.** What faults hasn't changed anything yet: its stub writes the registers back and
leaves the instruction to the interpreter, or in a delay slot the branch before it, as in the first
tier. In a user program a register that every way on writes before reading it isn't written back
then (`ko_t.exact` = 0). The program can see that in one way: a signal handler that looks at the
interrupted program's registers finds an older value in such a register. The kernel's code has every
register written back, as a handler there may go on somewhere else (`setjmp`'s way out of a bad
address), and so has everything with exact block ends.

**Left too often.** A check of several accesses fails for good when they span two pages, or when one
of them stores to a page that can't be written directly (its code is decoded, a device's). Where a
region is left 64 times within 128 K cycles, the word is marked (`R4K_PG_SITE`): first no check
there covers more than its own bytes, then the word isn't part of regions any more. The region is
undone (`ko_exit`, `ko_undone`) and soon made again.

**What a region rests on.** Its code goes from page to page without a look at the translation. An
instruction whose page isn't in the TLB must not run, though ("Loads and stores that miss", the
code's own page). So each set of pages has a number, and each CPU a stamp for every number
(`ko_stamps`): the generation in which these pages were all found in the TLB. When one of the TLB's
entries that regions count on is written, a new generation begins, and the region has its pages
looked up again when it is entered, and after a miss of its own (`ko_remap`). That look can cost the
TLB the entry the miss was for: an access that misses again at the same place is the interpreter's
once the run's limit has passed (`ko_miss`). When the words of a page change, the regions with code
from it end (`kj_kill_page`).

**Is it right?** Three ways of asking, all used ("Tests"):
- The random programs run with a region from every block (`-K`), in the way of user programs (`-S`)
  and in the kernel's.
- `b2r --regions check`: a region runs, then the interpreter does the same again from the same
  registers and with the memory as it was, and all is compared: registers, FPU, memory and time. It
  checks the first 4,096 runs of each region and one in 64 after that. CPUs take turns on one thread
  then. SPEC CPU2000 went through it on every machine without a difference (2026-12-25: 26 programs
  on each Onyx, 21 on the Crimson and on the Power Series, each with its test input). A run whose
  repeat takes an exception isn't compared, so it doesn't see how a region is left when an access
  faults.
- `b2r --regions off` runs without regions, to compare.

The run's report says how many were made: `regions N, too large N, undone N`.

## Host threads

A context's CPUs may run at once, each on a host thread of its own (2026-12-17, `r4k_threads(ctx,
on)`; the Onyx's `-M`, [ip19.md](ip19.md) "Threads"). The rules are r4k.inc section 15; in short:

- Decoding a page, making a block, a page's blocks dying, a direct call's link and DMA's marks take
  the context's spin lock (`r4k_ctx_t.lock`). Stores take none: a page or block being published is
  looked at again after a fence, so a store that meets it marks what it wrote stale.
- A stale word is decoded again under that lock too, after the blocks made from it have died
  (2026-12-19, `h_stale`). A CPU that took the mark away on its own would race with the maker of a
  block, which looks for marks at its end and could miss it: the block with the old word would stay.
  `code.c` in [tools/cputest](../tools/cputest/README.md), which rewrites small functions while
  other processes call them, shows it: 3 of a hundred calls ran code that had been replaced; with
  the lock none of 5,900 million did.
- A CPU's store keys are its own. `r4k_sync(cpu)`, before each run, takes away those for pages that
  other CPUs have decoded since (`gen`) and forgets windows on pages dropped (`pgen`).
- Nothing frees what a running CPU may use: a full arena or JIT memory sets `flush_req`, and the
  board calls `r4k_flush` when every CPU's thread is outside `r4k_run`. Both are shared, so the host
  gives them more memory the more CPUs there are (2026-12-18, host/b2r.asm `R4K_ARENA_CPU`,
  `R4KJIT_CPU`; [ip19.md](ip19.md) "Threads" has what too little of it cost). CPU 0's line in the
  end report says how full each part is.
- `*count_src` may move at any time, from another thread ("No tick lost to a step of that clock").
- Code is patched only by aligned stores another CPU sees whole.
- What that costs is left out while the context has no threads (`KJ_MT` in
  [r4k/r4kjit.asm](../r4k/r4kjit.asm)): NOPs that run before each patched jump, three prefixes on
  a soft block's entry, a direct call's records read as data from its own code, and a locked count
  of a pc's runs. Each such template has a second form for one thread. Turning threads on drops
  every block first (`r4k_flush`, then `r4k_threads(ctx,1)`); turning them off keeps the blocks,
  whose forms are right for one thread too.
- SC and SCD are a compare-and-exchange with what LL read (`ll_val`); SYNC is `mfence`. A word changed
  and changed back in between isn't noticed, which only code that reads another word between LL and SC
  could tell. None of the 1,034 pairs in IRIX 6.5.22's kernel does, nor of the 304 in its libc,
  libpthread and libmp (2026-12-19, counted in the files).
- A store writes its own bytes and no others, SWL, SWR, SDL and SDR through a byte mask
  (2026-12-19). Reading the word, changing it and writing it back loses a byte of it that another
  CPU stores meanwhile: on the Onyx with 24 CPUs, two processes beside a third one's unaligned
  stores lost one to two in a thousand of theirs so.
- Each CPU counts its exits in an array of its own (`exitop`).
- New fields: `r4k_t.mt`, `.ll_val`, `.exitop`, `.ctx_gen`, `.ctx_pgen`, `.count_known` (in the
  upper half of what was the 8-byte `count_seen`); `r4k_ctx_t.mt`, `.lock`, `.flush_req`, `.gen`,
  `.pgen`.

## Tests

| tool | what |
|---|---|
| `build\r4ktest.exe [-q] [-J[N]] [-I] [-F] [-M] [-t] [-cN] DIR...` | runs `.r4kt` images on the core (test/r4k/runner4.asm); `-q` only failures and the summary, `-J` with the JIT (threshold 1: every fetched pc becomes a block; `-J3`: at its third fetch, after the interpreter has noted what a block's forms go by), `-I` with IRIX 6.5's refill hook (sys/irixr4k.asm), `-F` with the FPU as under IRIX (`fp_ieee`), `-M` with the context as under threads and its one CPU ("Host threads"), `-t` an instruction trace with each instruction's register results, `-cN` stops at cycle N and writes RAM to `build\r4kdump.bin`. For the second tier (after `-J`): `-K` makes a region of every block as soon as it is made, `-Kf` does and lets no check of an address in it pass, `-KN` only the first N of a run and `-LN` the last of these with N instructions at most (to find the one that is wrong), `-KNw` writes the last one's code to `build\ko.bin`; `-S` has blocks end as in the emulator ("Time") and regions drop registers as in a user program, `-WN` runs the CPU N cycles at a time and between two runs a device "writes" a page of code. The exit code is the number of failures. |
| `test/r4k/refmodel4.py` | the reference model, written from r4k.inc alone (a subagent, 2026-11-13); `check`, `trace` |
| `test/r4k/asm4.py` | the assembler for the directed tests |
| `test/r4k/fuzz4.py` | random programs, expectations from the model; the instructions that depend on an unspecified choice are replaced with NOPs; `--jit-safe` leaves out the FCR31 reads by CFC1 that the JIT's lazy flags change, `--ieee-safe` (for `-F`) also what raises E, `--chain` makes three operands of ten the last FPU result, `--pairs` (for `-M`) gives each SC its LL, `--cpu r10000` makes the R10000's; for regions `--loops` (loops in loops), `--graph` (branches from every block to any other, and calls), `--dying` (registers that nobody reads any more behind a branch or a fault) and `--far` (code over up to eight pages) |
| `tools/r4kcorpus.sh [EXE]` | the whole corpus of one CPU (`build/r4ktest.exe`, or `build/r10ktest.exe`), a dozen runs at a time, in 3 to 5 s: a line a set, the totals, and the failures to `build/corpus/r4kcorpus_fail.txt`. It makes a set that isn't there. One CPU after the other: they share a folder |
| `tools/kocorpus.py [CPU...]` | the second tier on all of it, for the three CPUs: a region from every block, with exact and with soft ends and while a device writes the code's pages, and on 68 more sets that it makes (`--loops`, `--graph`, `--dying`, `--far`): 1,322 runs, 151,213 images, 6.6 million regions, in 8 s |

`B2R_CPU=v3` in the environment has each of these test the code for a host without AVX-512
([host-cpu.md](host-cpu.md)).

The corpus: 45 directed tests (`test/r4k/cases`, built into `build\corpus\tests4`; `erl_page0`
covers the translation cache's page-0 probe under ERL, `irix65_refill`, `irix65_patched` and
`irix65_250mhz` IRIX 6.5's refill handlers, `count_clock` the timer while Count runs on the system's
clock, `sd_device` doubleword stores to a device, `posted` the posted ones, `misaligned`,
`device_page`, `page_zero`, `width_switch` and `supervisor` what a block's probe leaves to a miss
("One compare decides"), `unmapped` the kernel's loads, stores, LL / SC, LLD / SCD and CACHE in
kseg0, kseg1 and xkphys across changes of ASID, Config and mode, `status_write` every kind of MTC0
Status inside a block and in a delay slot, `slots` a branch's forms with every kind of delay slot,
`epc_fetch` the instruction at EPC read by the handler after a call that emptied the TLB), and 19
sets of random programs (`build\corpus\r4000`):

| Run | Images |
|---|---|
| the interpreter | the directed tests; six sets of 300 programs (`s1` to `s6`: seeds 1-6, all profiles, 200 instructions for seed 1, 400 for the rest) |
| `-J` | the directed tests; six `--jit-safe` sets of 300 (`j_s1` to `j_s6`); two `--chain` sets of 200 |
| `-J3` | the directed tests; the first of those six; the two `--chain` sets |
| `-I -J`, `-I -J3` | the directed tests |
| `-F`, `-F -J`, `-F -J3` | two `--ieee-safe` sets of 300 |
| `-M`, `-M -J`, `-M -J3` | the directed tests but `llsc`, which has an SC without its LL; three `--pairs` sets of 120 |

On 2026-12-23 all 7,937 runs pass (the R10000's: [r10k.md](r10k.md) "Tests"). On 2026-11-14 the
corpus was the directed tests, the six interpreter sets and a smoke test, 1830 images, all passing
with and without the JIT (131610 blocks with `-J`).

**The second tier** (2026-12-25): `tools/kocorpus.py` without a failure, with and without AVX-512.
With soft ends an interrupt comes at another instruction than the model's, so there a set also runs
without regions, and only what fails with them alone counts. Two images are left out by name: in
them the timer's interrupt falls so close to an instruction that reads the timer that the end of a
block decides.

The test images are described in [test/r4k/README.md](../test/r4k/README.md), with the reference
model's choices where r4k.inc is silent.

## SPEC CPU95 as the load

SPEC CPU95 1.10, compiled in the guest, as a one-CPU load for the JIT (the decision above).

**The disks.** `build/ip17/m62_spec.img`, a copy of the IRIX 6.2 master with MIPSpro 7.3
([ip17.md](ip17.md)), its NVRAM `nvram62_spec.bin`; booted without `-G`, so IRIX rebuilt its kernel
without the RealityEngine. `build/ip17/spec95.img` (4 GiB, `tools/sgilabel.py --swap-mb 0`, XFS made
by `mkfs_xfs` in the guest), mounted at `/spec` from `/etc/fstab`; the CPU95 ISO at SCSI 0,4. The
guest's clock is in 1999, after the compiler licence's start, by default ([ds1216.md](ds1216.md)).

**Installing** (CPU95 1.10, `imgs/SPEC/CPU95/cpu95-1.10.iso`):
`zcat < /CDROM/original.src/cpu95.taZ | tar xf -` in `/spec` (install.txt's approach 2). The tools
have no IRIX binaries on the disc and are built by hand (toolsmanualbuild.txt), with three changes:
- `tools/src/config.cache` is another machine's: GNU make 3.74's configure took `DIR` from it and
  `dir.c` didn't compile. Remove it, configure, and define `HAVE_DIRENT_H` in `config.h` (this
  autoconf records the result under another name).
- perl 5.001l's kit check wants `configure` and `hints/aux.sh`, which a DOS-safe disc can't hold:
  `touch` them.
- perl's Configure can't read IRIX 6.2's `nm` (it found no libc function at all) and, thinking it
  was on AFS, waited at a question with no default: `./Configure -dOes -Ddosuid=undef
  -Dstatic_ext=Spec -Dusedl=undef -Dprefix=/spec -Dusenm=false -Dafs=false`, then `make`; `perl`
  becomes `/spec/bin/specperl`, `lib` goes to `/spec/bin`.

**The config**, [tools/spec95/irix62.cfg](../tools/spec95/irix62.cfg): `cc` / `f77 -n32 -mips3 -O2`
(MIPSpro 7.3, n32: FR = 1), `-lm` where needed, and `-Dalloca=__builtin_alloca` for 126.gcc (n32
libc has no `alloca`). `runspec -c irix62.cfg -a build -T base all` builds all 18 in about 20
minutes of host time.

**Running and timing.** [tools/spec95/runall.sh](../tools/spec95/runall.sh) (`/spec/runall.sh` in
the guest) runs each benchmark through `runspec -a validate` (run, then compare against SPEC's
outputs) between `SPECBEG` / `SPECEND` markers; [tools/specwatch.py](../tools/specwatch.py) stamps
them with host time, and [tools/spec95/specab.py](../tools/spec95/specab.py) compares runs.
[tools/spec95/spec_run.drive](../tools/spec95/spec_run.drive) boots, runs and shuts down. Without
`-G` the devices run on cycle time, so the guest's own times are its cycle counts.

**Unattended runs.** [tools/spec95/specrun.sh](../tools/spec95/specrun.sh) `EXE TAG SIZE
"BENCH..."` runs on the base disks: `build/ip17/spec_sys_base2.img` (the system disk above, with
[tools/spec95/S99specauto](../tools/spec95/S99specauto) in `/etc/rc2.d`, the PROM set to boot by
itself, and windowsystem and xdm off; `SPEC_SYS=` picks another), `spec95_base.img` and
`nvram62_spec_base.bin`. It writes `autorun` ("SIZE BENCH...") to a transfer disk at SCSI 0,2;
S99specauto runs `runall.sh` with it and powers off. Nothing is typed. `spec95_base.img`, the built
tree, was deleted on 2026-12-25; another run needs it built again ("Installing" above).

**Measured runs.** Three things made the first runs (2026-11-15) measure the
guest's behaviour as much as the emulator's, and each is now fixed:
- **The disks are copy-on-write** (`b2r -o`: the guest's writes stay in memory). Copying them
  (14 GB a run) had Windows Defender and the backup service read them while the run was timed
  (the first half of a run up to 2x slower). KEEP=1 still copies.
- **The guest's clock starts at a fixed moment** (`b2r -h`: specrun.sh's `SPEC_CLOCK`, by
  default 1999-11-17 10:00 in the disk's PST8PDT). From the host's time, the guest's time-of-day
  work moved from run to run (8.5% of instructions one evening against the afternoon before).
- **xdm is off** on the system disk (`spec_sys_base2.img`). With `chkconfig windowsystem` on and
  no `-G`, the X server found no screen and exited, and xdm restarted it about 230 times a guest
  minute (3374 times in its log) until it gave up after nine minutes: a quarter of the guest's
  cycles during 099.go, moving from build to build with the timeline (in one, five FP benchmarks
  2.5x slower and 8.4 billion more instructions). 099.go took 22 s instead of 43 on the same
  build. (`spec95_base.img` was mounted read-write once on the way, writing only its XFS log and
  superblock: `build/spec95/base2_md5.txt` has both images' sums.)

With those, two runs of one build do the same guest work to 0.1%, and so do two builds. The test
inputs of the short integer benchmarks are still mostly runspec and the guest's state (which
benchmark ran before: 147.vortex right after 099.go does 28% more work than after 134.perl), so a
measurement is two boots per build in a fixed order: the **T list** at test size (099.go 147.vortex
110.applu 125.turb3d 141.apsi 145.fpppp 146.wave5 130.li 129.compress), the **R list** at train size
(124.m88ksim 126.gcc 132.ijpeg 134.perl 101.tomcatv 102.swim 103.su2cor 104.hydro2d 107.mgrid),
builds interleaved, each benchmark's fastest run counting (of two rounds at first, of three in the
results since the morning of 2026-11-16). 124.m88ksim passes SPEC's compare on train.
[tools/spec95/abrun.sh](../tools/spec95/abrun.sh) `ROUNDS TAG=EXE ...` makes such an A/B, and
`build/spec95/buildtest.drive` is the in-guest compile test.

**Measuring on a machine in use.** Other work on the computer (a browser is enough) moved single
runs by up to 2x, and which CCD Windows put the emulator on by up to 18% (099.go: 38.1 s on the 32
MB CCD, 45.0 on the 96 MB one). So:
- pin it (`SPEC_AFFINITY=55550000`: one thread of each core of the faster CCD for this load);
- compare the fastest of several runs (`specab.py --min`; name the benchmarks twice in one run);
- the emulator's own cycles (`specwatch.py --proc`, `specab.py --cyc`) leave out waiting for a
  core, but not a slower clock: they tracked wall time to 1% on this load.

**The desktop check.** `build/ip17/vt62n.txt`, `-G -2`, the master copy-on-write, under the
validation layer with BREAK and sync validation: xdm's login, electropaint, skyfly, atlantis,
ideas_ogl, shad, perfly, Inventor's maze, the guest's own shutdown. Clean means an empty log,
every program drawing, and nothing in SYSLOG but the network's warnings.

**Profiles.** `b2r --system IP17 -z FILE` and [tools/r4kprof.py](../tools/r4kprof.py): the JIT's
samples by block, guest pc and operation; the executable's by symbol (the core's routines are public
for it). On the T list (2026-11-25) the JIT had 88% of the samples, its own blocks' entries and ends
a fifth of that; the run loop and the devices' ticks about 3%; refills under 1%.

**A failing benchmark.** `KEEP=1 specrun.sh ...` lets the guest shut down and keeps its disks:
`tools/xfs.py` reads `/tmp/run_BENCH.log` off the system disk and the benchmark's run directory
(outputs, a core file) off the data disk; IRIX's n32 core files are `core.out.h`'s format (magic
0xbabec0bb: registers, then EPC, Cause, BadVAddr).

## SPEC CPU2000 as the load

The load of the second tier (the decision of 2026-12-24 above). The scripts are in
[tools/spec2000/](../tools/spec2000); SPEC's own files, and all that is made from them, stay in the
folders git ignores (`imgs/`, `build/`): the suite is licensed. The seconds here are the emulator's,
for the work on it; they aren't SPEC results by SPEC's rules.

**What the second tier gives** (2026-12-25), one program after another, the host's seconds without
it and with it (and the other work of that night); geometric means for the integer and the
floating-point programs, of those that ran for half a second without it.
[perf-ledger.md](perf-ledger.md) section 38 has the programs one by one and how it was measured.

| machine | inputs | programs | without, s | with, s | times as fast | integer / floating point | least and most |
|---|---|---|---|---|---|---|---|
| the Onyx with R10000s | training | 26 | 400.9 | 278.2 | 1.44 | 1.27 / 1.51 | gcc 1.03, equake 2.09 |
| the same, two CPUs on threads | training | 26 | 318.3 | 209.5 | 1.52 | 1.33 / 1.64 | mcf 1.15, mesa 2.11 |
| the Onyx with R4400s | training | 26 | 435.2 | 312.8 | 1.39 | 1.20 / 1.45 | parser 0.99, art 1.64 |
| the same, two CPUs on threads | training | 26 | 337.6 | 219.8 | 1.54 | 1.26 / 1.68 | gcc 1.04, equake 2.13 |
| the Crimson | test | 26 | 35.5 | 26.8 | 1.32 | 1.16 / 1.49 | gcc 0.91, ammp 1.80 |
| the 4D/480 (R3000), one CPU | test | 21 | 94.7 | 49.6 | 1.91 | 1.21 / 1.88 | gcc 1.00, mgrid 3.72 |
| the same, two CPUs on threads | test | 21 | 100.3 | 49.8 | 2.02 | 1.28 / 1.89 | mesa 1.07, mgrid 3.71 |

Eight programs at a time on eight CPUs, a thread for each, on the Onyx with R10000s: 31.3 and 31.1 s
without, 20.9 and 20.2 with it: 1.52 times as fast.

**The programs.** SPEC CPU2000 1.3 (`imgs/SPEC/CPU2000/cpu2000-1.3.tar.gz`): 12 integer and 14
floating-point programs, built in IRIX 6.5.22 with MIPSpro 7.4.4m by SPEC's own tools
([b2r.cfg](../tools/spec2000/b2r.cfg)):

| Build | Runs on | Options |
|---|---|---|
| `ip25` | the Onyx with R10000s | `-Ofast=ip25` (n32, MIPS IV) |
| `ip19` | the Onyx with R4400s, the Crimson | `-Ofast=ip19` (n32, MIPS III) |
| `mips1` | the Power Series, IRIX 5.3 | `-32 -mips1 -O2` (o32, the ucode compilers): 21 programs. 252.eon's C++ and the four in Fortran 90 (galgel, facerec, lucas, fma3d) can't be built so |

SPEC's checker accepted the output of every program of the `ip25` and the `mips1` build, and of all
that was looked at of `ip19` (2026-12-24). Later runs compare checksums. Two outputs differ from run
to run on any build of the emulator, 176.gcc's and 252.eon's.

**Making them.** `mktree.py` makes a tar without the documents and the other systems' tools, to
unpack on a 12 GB XFS disk in the guest. `install.sh irix-mips` finds SGI's own tools in it. Each
program is built with `runspec -c b2r.cfg -a build -T base -e EXT NAME`; with 24 CPUs and 24 at
once all 73 take a few minutes. `mkkit.py` then takes the programs, their inputs and SPEC's commands
off that disk and makes a transfer disk for each build. What the builds needed:
- For IRIX 5.3 the C programs want `-D_LINT` (6.5's headers call functions that 5.3's libc hasn't),
  and the linker marks MIPS I programs as MIPS II because one of its start-up objects is: `mkkit.py`
  sets the ELF header's flag back.
- Large arrays need `ulimit -s unlimited`, and swap space in a file on IRIX 5.3.
- The `ip19` build of perlbmk, ammp, gap, parser and gcc doesn't start on the Crimson: it wants a
  symbol of 6.5's libc (`__libc_attr`). IRIX 6.2 runs their `mips1` build.

**Running.** `tools/spec2000/run.sh TAG MACHINE CPUS WORKERS SIZE REPS all|"NAME..."` boots a
machine without a window on copy-on-write disks, runs programs and writes their guest times and
checksums to `build/spec2k/runs/TAG.res`; `res.py A B` puts two runs side by side. `all.sh PREFIX`
runs every program on all four machines at once, a minute with the test inputs, and
`all.sh PREFIX --regions check` has every region checked against the interpreter. With the training
inputs one after another they take five minutes, 191.fma3d alone a quarter of that.

**Measuring.** As for SPEC CPU95 above: pinned, both builds in turn or at once on cores of their
own, checksums compared.
- With `MARKS=1` and one worker the host's clock is read at each program's start. The guest's own
  times are cycle counts in a serial run, and tell nothing about the emulator's speed.
- A serial run without a network has the guest's clock on its cycles, 34 times as fast as in a
  session on the R3000, so the 1,200 clock interrupts of a guest second come that much more often.
  Measure with `-M` as well.
- Look at the end report's `regions N, too large N, undone N`: undone by the thousand means that
  code is made over and over.
- Which code is hot: `-z FILE.jit` and `tools/r4kprof.py FILE.jit --code N` print the regions with
  their samples and the host's code. A hot loop without a region says more than any limit does.

## Open questions

- **Several CPUs in turns.** The Onyx's CPUs are contexts of their own that share the decoded pages
  and the blocks. While they run in turns on one host thread, sys/ip19.asm makes good for the others
  what the core does for the attached CPU alone (a page decoded, a page dropped): it empties their
  translation caches when that has happened, and clears their LL bit when another CPU has run
  ([ip19.md](ip19.md) "Several CPUs"). A list of the CPUs in the core's context would do it where it
  happens.
- **What the IP19's software expects** of an R4400 and the core doesn't do: one PTEBase for Context
  and XContext, and a 32-bit ADD that gives the whole 64-bit sum ([ip19.md](ip19.md) "The 64-bit
  kernel", "The PROM"). Both are worked around outside the core.
- 124.m88ksim fails SPEC's compare, with the old build as well: its output has the simulator's
  chatter where SPEC's has none. On train inputs it passes, and it is run so (the R list).
- The JIT: a fetch translation cache apart from the data one (call-heavy programs with big heaps
  lose code pages' slots to data: 130.li); DMTC0 EntryHi and TLBWI, the kernel's last common exits;
  `k_exc_nd`'s native refill (from the interpreter) still empties the fetch window. On the clean
  load (2026-11-25) a block's entries and ends still hold 23-31% of the integer programs' samples:
  the calls' ends (a JAL's GO to the callee: 2.9-5% - direct links for J / JAL across pages, with
  the slot and the records checked, are not done: a cached records pointer must follow
  `k_page_drop`), the conditional branches' chained ends (mostly the guest's own mispredicted
  branches), and the returns that don't pair (15% of 147.vortex's: not understood - a call whose
  delay slot exits never pushes, and returns the interpreter makes leave levels behind). Kept
  translations are never used for fetches (the question below); the code is still 63-73 bytes per
  guest instruction (a non-TR load 92: its probe; disp8 register offsets would need rbp in the
  middle of `regs[]`); FP values still go through fpr[] between operations.
- Why resuming a block whose code page lost its TLB entry broke IRIX ("Loads and stores that
  miss").
- Cache mode after a restart through the PROM (above), and the uncached path in cache mode never
  reaching the board (ide.IP17's io 25, memory ECC, needs it: [ip17.md](ip17.md)).

## Sources

- The code: r4k/r4k.inc (the specification: section 7 cache mode, 8 the FPU, 9 the choices, 11
  `r4k_t` and `r4k_ctx_t`, 14 the page JIT), r4k/r4k.asm, r4k/r4kdec.asm, r4k/r4kmmu.asm,
  r4k/r4kfpu.asm, r4k/r4kcache.asm, r4k/r4kjit.asm, sys/irixr4k.asm, host/b2r.asm (cache mode's
  end, the JIT's start, `-y`, `-d`, `-x`, `-z`); test/r4k/ and tools/r4kcorpus.sh; tools/spec95/,
  tools/specwatch.py, tools/r4kprof.py.
- SGI and MIPS: the MIPS R4000 Microprocessor User's Manual ("the manual"); IRIX 6.5.5's kernel, and
  IRIX 6.2's in IDA (build/ip17/ida62/unix62.dis).
- Related documents: [tuning.md](tuning.md) (what costs time in this core, to read before changing
  it), [r10k.md](r10k.md), [ip17.md](ip17.md), [ip19.md](ip19.md),
  [fast-core.md](fast-core.md), [irix-tlb.md](irix-tlb.md#two-identical-entries-for-one-page),
  [test/r4k/README.md](../test/r4k/README.md).
