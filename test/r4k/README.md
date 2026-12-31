# R4000 reference model and tests

The R4000 core's verification ([docs/r4k.md](../../docs/r4k.md) "Tests"): a Python reference model
written from the specification (`r4k/r4k.inc`) independently of the NASM core (`r4k/r4k.asm`), as
`test/gen/` is for the R3000, the directed tests, the random-program generator and the runner.
The Python side is pure Python 3 standard library. The R10000's tests ([docs/r10k.md](../../docs/r10k.md)
"Tests") use the same tools; what they add is in `test/r10k/`.

On 2026-12-23 the whole corpus passes: 45 directed tests and 19 sets of random programs, on the
interpreter and with the page JIT, 7,937 runs (`tools/r4kcorpus.sh`); and the R10000's, 8,696 runs.

| file | what |
|---|---|
| `refmodel4.py` | the reference model: the CPU, CP0, TLB, caches as tags, the FPU on exact rationals, the test machine |
| `asm4.py` | a MIPS III assembler for the directed tests, and the `.r4kt` image writer |
| `fuzz4.py` | random programs, every expectation computed by the model |
| `cases/*.s4` | directed tests, expectations worked out by hand from the R4000 manual |
| `runner4.asm` | `build\r4ktest.exe`, which runs the images on the core (build.ps1 builds it), and assembled for the R10000 `build\r10ktest.exe` |
| `../r10k/refmodel10.py` | the R10000's reference model, on `refmodel4.py`, which takes it for an image with the R10000's PRId |
| `../r10k/cases/*.s4` | the R10000's directed tests |
| `texlists.py` | IRIX's search of a board's textures, as shipped and as `sys/irixfix.asm` replaces it, on random lists against a model of each ([docs/irix-fixes.md](../../docs/irix-fixes.md#the-search-of-a-boards-textures)) |

The image format is `r4k/r4k.inc` section 13 (`.r4kt`: configuration, initial state, memory,
expected final state; the test machine's RAM, PROM and registers: halt, putc, pins, two for Count on
the system's clock, one that moves the clock and one that ends the run and starts another, and for
posted stores a log of 64 KiB, its sum, and one that says that nothing may wait).

## Running

From the repository root:

```
python test/r4k/asm4.py --all test/r4k/cases build/corpus/tests4       # every .s4 to build/corpus/tests4/*.r4kt
python test/r4k/asm4.py IN.s4 OUT.r4kt                                 # one test
python test/r4k/refmodel4.py check build/corpus/tests4/*.r4kt          # PASS/FAIL per image, exit 1 on a failure
python test/r4k/refmodel4.py trace build/corpus/tests4/timer.r4kt 100  # cycle, pc, instruction, what changed
python test/r4k/fuzz4.py build/corpus/r4000/s1 --count 300 --seed 1 --profile all --len 200
python test/r4k/refmodel4.py check build/corpus/r4000/s1/*.r4kt
build/r4ktest.exe build/corpus/tests4 build/corpus/r4000/s1            # the core: PASS/FAIL per image
build/r4ktest.exe -J build/corpus/tests4                               # the core with the page JIT
build/r4ktest.exe -I build/corpus/tests4                               # with IRIX 6.5's native refill
sh tools/r4kcorpus.sh                                                  # the whole corpus
sh tools/r4kcorpus.sh build/r10ktest.exe                               # the R10000's (not at the same time)
python tools/kocorpus.py                                               # the JIT's second tier, all three CPUs
python test/r4k/asm4.py --all test/r10k/cases build/corpus/tests10     # the R10000's directed tests
python test/r4k/fuzz4.py build/run/fuzz10 --count 300 --seed 1 --cpu r10000
python -I -X utf8 test/r4k/texlists.py 300 11                          # IRIX 6.5's and 6.2's texture lists, 300 cases each
```

`r4ktest [-q] [-J[N]] [-I] [-F] [-M] [-t] [-cN] PATH...` takes images or directories: `-q` prints
only failures and the summary, `-J` runs with the page JIT (a block at every pc's first fetch; `-J3`
at its third, so that the interpreter has noted what some of the blocks' forms go by), `-I` with
IRIX 6.5's TLB refills done natively (the Onyx's `r4k_t.refill_fn`, sys/irixr4k.asm; each PASS line
counts them; an image without IRIX's handler must pass the same), `-F` with the FPU as under IRIX
(`r4k_t.fp_ieee`), for images made with `--ieee-safe`, `-M` with the context as under threads and
its one CPU, which gives the blocks their other forms, `-t` traces every instruction with its
register results, `-cN` stops at cycle N and writes RAM to `build\r4kdump.bin`. The exit code is the
number of failures.

**The JIT's second tier** ([docs/r4k.md](../../docs/r4k.md) "The second tier: regions";
[test/ko.inc](../ko.inc)) makes regions of code that runs often, which no test program does long
enough. So `-J -K` makes one of every block as soon as the block is there, and `-Kf` does the same
and lets no check of an address in a region pass: every load and store with a check leaves its
region. `-S` has blocks end as in the emulator and regions drop the registers that a program has no
more use for: without it that part of the code is never tested. Since an interrupt comes later then
than the model says, some images fail with `-S` without regions as well; `tools/kocorpus.py` runs
both and counts the difference. `-W97` runs the CPU 97 cycles at a time, and between two runs the
next page with decoded code is reported as written, as when a disk's DMA gives it other contents:
its blocks and regions go, and are made again.

Which region is wrong? `-K100` makes the first 100 of the run only, and halving that finds it; then
`-L20` gives that one 20 instructions at most, which finds the instruction. `-K57w` writes the code
of the 57th to `build/ko.bin` (NASM's ndisasm lists it), or, if the run crashes, the code and the
registers to `build/ko_crash.bin`.

`fuzz4.py --jit-safe` makes the images for `r4ktest -J`: the page JIT's FP operations write no
FCR31 Cause and leave Inexact for later ([docs/r4k.md](../../docs/r4k.md) "COP1 in blocks"), so
with it the body's CFC1 reads FCR0 and the handler doesn't log FCR31; everything else is the same.
Its other options make images for one kind of run: `--ieee-safe` leaves out what raises E (for `-F`:
there the blocks give the IEEE result instead), `--pairs` gives each SC its LL (for `-M`: under
threads an SC compares the word with what the LL read), `--chain` makes three operands of ten the
last FPU result, and `--no-arrays` is for an R10000 without its caches' arrays. Four give the program
another shape, for regions: `--loops` (loops in loops), `--graph` (branches from every block to any
other, loops with several ways in, calls), `--dying` (the same, with registers whose last reader is the
branch or the access that faults) and `--far` (code over up to eight pages, some of them mapped and
dropped from the TLB while it runs).

`tools/r4kcorpus.sh` makes the sets that aren't there and runs them, a dozen runs at a time; which
set in which kind of run is in the script and in [docs/r4k.md](../../docs/r4k.md) "Tests". It writes
the failing images' lines to `build/corpus/r4kcorpus_fail.txt`.

`refmodel4.run_image(path_or_bytes)` returns the final state (`Result`: the machine, the CPU,
`halted`, `halt_code`, `now`, `instret`, `gaps`).

The source format of the directed tests, the pseudo-instructions and the directives are in
`asm4.py`'s docstring; the fuzzer's profiles and program shape in `fuzz4.py`'s.

## Directed tests

alu64, muldiv, shifts (64-bit arithmetic, sign extension, r4k.inc 9's 32-bit rule, division edge
cases), lwlr, swlr (every partial load and store at every offset), llsc, branch_likely, jalr,
branch_in_slot (r4k.inc 9), exc_epc (EPC/BD/Cause/BadVAddr with EXL = 0), exc_exl1 (EXL = 1),
badva32 (BadVAddr of an address whose high half isn't its low half's sign, without KX), fetch_exc
(IBE, misaligned jump target, fetch TLB miss), bev (BEV vectors), eret (from EXL and ERL), erl_page0
(ERL's unmapped kuseg kept out of the data translation cache: a flushed slot's key must not match va
page 0), tlb_refill (refill, invalid, modified, ASIDs, G), xtlb (XTLB refill, XContext), pagemask
(4K, 16K, 64K, 16M, TLBR), addr64 (xkphys, xkseg, ckseg3, xksseg, the holes), wired_random (Random,
Wired, Count, TLBWR/TLBR/TLBP), timer (Count/Compare interrupts, exact cycles), count_clock (the
same with Count on a clock that the system moves, in the middle of a run: r4k.inc 6), cache_tags,
cache_nosc (Index Load/Store Tag), user_mode (CpU, AdEL/AdES, TLBL from user mode), ri64_user (spec
gap 1), fpu_fr (FR = 0 / 1 register files), fpu_e (E cases, FS flushing in each rounding mode),
fpu_ctc1 (CTC1 raising FPE), fpu_arith (rounding modes, conversions, compares and BC1),
irix65_refill and irix65_patched (IRIX 6.5.22's refill handler as copied to the vectors and with its
prolog patched, utlbmiss2 and its sentinel included: `-I` must give the same results, Random's
cycles included), irix65_250mhz (the two handlers that IRIX takes on CPUs at 250 MHz), misaligned,
device_page, page_zero, width_switch and supervisor (what a block's one compare leaves to a miss),
sd_device (doubleword stores to a device), posted (posted stores), slots (every form of a branch
with every kind of delay slot), unmapped (kseg0, kseg1 and xkphys in blocks: loads, stores, LL / SC,
LLD / SCD, CACHE, across changes of ASID, Config and mode), status_write (MTC0 Status inside a block
and in a delay slot: masks, pending interrupts, ERL, EXL, the modes, CU0) and epc_fetch (the
instruction at EPC, read by the handler of an exception or an interrupt after a call that emptied
the TLB: its page is there, r4k.inc 3).

## Spec gaps and the choices made

Where r4k.inc is silent the model follows the manual, or guesses (GUESS).  The model records a
*gap hit* at every instruction that depends on a starred choice; `fuzz4.py` replaces those
instructions with NOPs and runs the model again, so the random images rely on r4k.inc's text only.
The directed test `ri64_user` checks gap 1 on purpose.

1. \* 64-bit operations in 32-bit User or Supervisor mode raise RI (manual section 5, "an
   attempt is made to execute 64-bit operations in 32-bit mode when in User or Supervisor
   modes", and each instruction's page): DADD DADDI DADDIU DADDU DSUB DSUBU DMULT DMULTU DDIV
   DDIVU DSLL DSRL DSRA DSLL32 DSRL32 DSRA32 DSLLV DSRLV DSRAV LD LDL LDR LLD LWU SD SDL SDR SCD
   DMFC0 DMTC0.  RI comes before CpU.
2. \* TLBP that misses sets Index.P and leaves Index[5:0] (manual: undefined).
3. \* TLBWI / TLBR with Index[5:0] >= 48 do nothing (manual: unspecified).
4. \* An illegal PageMask: the even/odd bit is ((mask >> 1) | 0xfff) + 1.  PFN bits under a big
   page's offset are ignored.
5. \* ERL = 1 in 64-bit kernel mode: all of xkuseg unmapped, pa = va[35:0] (manual: 2^31 bytes).
6. \* Every CACHE operation translates like a load (manual A-43: "TLB Refill and TLB Invalid
   exceptions can occur on any operation"), Index Load/Store Tag too; never Mod, a bus error or
   an alignment check.
7. \* SC / SCD translate as stores even with the LL bit clear (a failing SC on a D = 0 page takes
   Mod).
8. \* COP1 rs = 3, 7, 9-15: E.  BC0 / BC1 decode rt[1:0] and ignore rt[4:2].  COP0 rs other than
   MF, DMF, MT, DMT, BC, CO: a no-op.  BC2x / BC3x with the coprocessor usable: no-ops, not
   branches.  The unused ft of one-operand FPU operations and C.cond's fd are ignored.
9. \* CFC1 of FCR1-30 reads 0; CTC1 to them is ignored.
10. \* LLAddr writes go through 0xffffffff.
11. \* Status.TS is read only (R4K_SR_WMASK 0xff57ffff; the text of r4k.inc 6 says "mask
    0xff77ffff - TS is kept").
12. \* Test machine: loads from the halt / putc / pins registers are bus errors; the PROM reads 0
    outside its segments; a halting SB/SH/SD reports the word with unselected bytes 0.
13. \* An interrupt requested at the check after the halting store is taken before the run ends.
14. \* JALR rd = rs and BLTZAL/BGEZAL(L) with rs = 31 read rs before the link is written.
15. Cause.CE is written by CpU only; other exceptions leave it.
16. init_status is stored as given; init_fcr31 through FCR31's write mask, never trapping.
17. MTC0 Compare with the timer off doesn't touch Cause.IP7 (pin 5 then).
18. TLBP compares R too (r4k.inc 4's match rule; the manual's TLBP pseudo-code omits R).
19. DMTC0 of a 32-bit CP0 register keeps its write mask's bits: DMFC0 reads it zero-extended.
20. \* Primary tags are an array with an entry per 16 bytes indexed by line number, so changing
    Config.IB/DB reinterprets them (gap hit: such a change while the cache has a tag).
21. \* CACHE's cache field 2 (SI) reaches the unified secondary like 3 (SD) (manual A-43 names
    only SD "secondary data (or combined instruction/data)").

The model doesn't model cache mode (r4k.inc section 7's R4400SC caches with data): the test
images never use it. The R10000's caches' arrays are modelled; its own list of gaps is in
`refmodel10.py`'s docstring.
