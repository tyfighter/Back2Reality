# IRIX 5.3 and the TLB: what its miss paths do, and what a JIT may skip

What IRIX 5.3's kernel does on TLB misses and TLB faults, what it assumes about the TLB, and so what
B2R's translation shortcuts may leave out. Three shortcuts in the R3000's fast core
([fast-core.md](fast-core.md)) rest on it: a large data translation cache, IRIX's UTLB refills done
natively ([r3k/r3kfast.asm](../r3k/r3kfast.asm) `fx_refill`, with IRIX's handler from
[sys/irixfix.asm](../sys/irixfix.asm); `-x` turns it off), and COP0 instructions in translated code.
The question it answers is Ty's, of 2026-11-11: does IRIX need TLB misses to happen? Are its miss
handlers only refills, or do they do other work while they're in the kernel? The answer comes from
the kernel's code, read in IDA, and from two counter runs of a 3D load.

All addresses are in `/unix` of the RealityEngine disks: the IP7-class kernel the 4D/480 boots, with
kernel rollup SG0002185, read with its own ECOFF symbols
([tools/ecoffsym.py](../tools/ecoffsym.py)).

## Status

- **IRIX's side** is read for this kernel: every miss path, the bookkeeping near them, the ASID
  scrubber, the wired entries, every TLB instruction, and how two identical entries come about.
  Other kernels aren't ("Open questions").
- **Built:** the data translation cache, IRIX's refills done natively with late slots, and COP0 in
  translated code ("What the emulator does"); native refills take SPEC INT about 6.5% down.
- **Not built:** translations that outlive the guest TLB for longer than the late slots do, and host
  page tables. IRIX allows them only with hooks into its own events ("What a JIT may not skip").
- IRIX 6.2's refill on the Crimson, with translations kept past the guest TLB, is in
  [r4k.md](r4k.md); IRIX 6.5's on the Onyx in [ip19.md](ip19.md) "The 64-bit kernel" and
  [ip25.md](ip25.md) "IRIX 6.5.22".

Decisions (Ty): build the cache, the native refills and COP0 in translated code, in that order
(2026-11-11); a lookup that matches two identical entries "must not set SR.TS" (2026-11-10).

## The short answer

- **The refill paths are pure.** The handler IRIX puts at 0x80000000 is SGI's 10-instruction
  refill: Context, PTE, EntryLo, TLBWR, RFE. Its result depends only on the page table. The fast
  double-miss path and the kernel's kseg2 refill are the same kind of code. In the configurations
  the emulator runs, none of them does anything besides the refill.
- **Two kinds of TLB exception carry meaning, and must stay exact.** One is an entry with V clear
  (TLBL or TLBS through the general vector, to `vfault`). The other is a store to an entry with D
  clear (Mod, to `pfault`). Demand paging, copy-on-write, IRIX's emulated reference and modified
  bits, and the RealityEngine's graphics context switch all depend on them.
- **The binding constraint is what IRIX assumes about the TLB itself.** It reuses ASIDs without a
  flush, trusting that a scrubber has overwritten every one of the 56 random entries first. It
  also keeps the PDA, u-area and kernel stack in wired entries that no page table holds. So a
  cached translation that outlives the guest TLB entry it came from is unsafe unless the emulator
  hooks IRIX's own events.

## The paths

| path | how it's reached | what it does | anything else? | needed? |
|---|---|---|---|---|
| UTLB refill | vector 0x80000000, a kuseg miss in either mode (`copyin` misses go here too) | `mfc0 Context`, `mfc0 EPC`, `lw` the PTE, `mtc0 EntryLo`, `tlbwr`, `jr k1; rfe`: 10 instructions | no | no: a cache refill |
| UTLB refill, share groups | the same vector, patched to dispatch through the PDA (below) | as above; a PTE of 0x1000 (`PDEFER_SENTRY`) means "read the shared table at Context - 2 MB" (`utlbmiss2`, 0x80014828) | no | no |
| double miss, fast mode | the refill's PTE load misses at 0xff600000-0xff9fffff; general vector, `kmiss` 0x8000c478, `proc+0x150` set | walks the segment table (`proc+0x140`, shared `+0x144`), TLBWRs the page-table page and the user page, returns to the user instruction | the 3-way check every general exception makes | no |
| double miss, slot mode | the same miss, `proc+0x150` clear: `longway`, `tlbmiss()` 0x80023b64, `tfault()` 0x800705f0 | puts the page-table page in one of 7 wired slots, round robin; on overflow, `initsegtbl` switches the process to fast mode; `clock` switches it back after 100 of its ticks (`setup_wired_tlb`). Allocates a missing page table, sets up the PRDA page | counts in u-area 0x63c (statistic, never read in the kernel); `trapend` | no: TLB policy |
| kernel kseg2 refill | kseg2 below the end of `kptbl`: `kvmiss_hit` 0x8000c680 | `kptbl[vpn]` into a random entry; an invalid PTE panics ("invalid kernel pte") | sets this CPU's bit in its kvfault bitmap, `PDA+0x64`: only isolated CPUs have one | only on an isolated CPU |
| I/O refill | kseg2 above `kptbl`: 0x8000c5fc | `iotlb[va bits 29:24]` + the page | no | no |
| invalid entry | V clear on a TLB hit: `longway`, `tlbmiss()`, `vfault()` 0x800715ec | demand paging, reference emulation, stack growth, swap-in, the graphics pipe (`gfx_fault`), the share-group sentinel (switches the process to `utlbmiss2`) | `check_delay_tlbflush` on an isolated CPU; `trapend` | **yes** |
| Mod | a store with D clear: `VEC_tlbmod`, `tlbmod()`, `pfault()` 0x80070bac | copy-on-write, modified-bit tracking | `trapend` | **yes** |

**The vector at 0x80000000.** `_hook_exceptions` copies `utlbmiss_prolog_mp` (4 words) and
`utlbmiss` (7) there. The first word is `b 0x8000000c`, so the CPU runs the copy in place.
`utlbmiss_resume`, called from `swtch` when the process's handler index (`proc+0x1dc`) differs from
this CPU's (`PDA+0x158`), patches that word to `lw $k1, 0xffffa15c`. Every CPU then jumps through
its own PDA pointer: to `utlbmiss` (0x800147e8, the same code) or `utlbmiss2`. A count of running
processes that need the patch (`need_utlbmiss_patch`) puts the `b` back when it reaches 0. On a
uniprocessor it copies `utlbmiss_prolog_up` and `utlbmiss` instead, 9 words that run straight
through (sys/irixfix.asm `irix_refill`, which lists both forms).

**The PTE** (IRIX 5.3 `sys/immu.h`, R3000): PFN, N 0x800, M 0x400 (the hardware's D), VR 0x200
(the hardware's V, "valid and referenced"), G 0x100, SV 0x40 (software valid), NDREF 0x7. "Due to
lack of reference bits, 'valid bit' is vr, nr, and sv": `vhand` clears VR to age a page, and the
next touch takes the invalid-entry fault, which sets it again.

## Bookkeeping in or near the miss paths, and whether it matters here

1. **UTLB miss counting.** `utlbmiss1` and `utlbmiss3` count refills in `PDA+0x114`. `swtch` and
   `resume` add that to the process's u-area (0x644). Nothing in the kernel sets the count bit of
   `proc+0x1dc`. `vfault` sets it to 2 on the sentinel and `_seg_lclsetup` ORs in 2; fork copies it
   and `p0init` clears it. So the counting handlers are never selected.
2. **The kvfault bitmap** (`PDA+0x64`). The kseg2 refill marks each kernel virtual page a CPU
   loads. `tlbsync` uses the bitmaps (`kvfaultcheck`) to decide which isolated CPUs must flush
   before kernel virtual space is reused. `mp_isolate` allocates the bitmap and `mp_unisolate`
   frees it; on every other CPU the pointer is 0 and the refill skips it. It matters only after
   `sysmp(MP_ISOLATE)`.
3. **Delayed flushes on isolated CPUs.** An isolated CPU gets no flush interrupt. Its pending flush
   (`PDA+0x104` bit 2) runs at its next kernel entry: `intr`, `trap`, `syscall` and `tlbmiss()`
   all call `check_delay_tlbflush`. Again only with `PDA+0x4c` bit 0x10, set for isolated CPUs.
4. **Slot mode and fast mode** for page-table pages (`tfault`, `initsegtbl`, `setup_wired_tlb`):
   which TLB entries to wire. Only the TLB depends on it.
5. **`trapend`**, after every fault that reaches C: signals (`issig`, `psig`), profiling
   (`profileregion`), watchpoints, and the 3-way transfer (`threeway_trigger_armed`,
   `gfx_3way_fault`). All traps share it; it isn't TLB-specific.
6. **The 3-way check.** Every general exception, the double-miss fast path and the kseg2 refill
   included, starts by reading the MPSR (`lw $k0, 0xbf000000`, uncached) for a 3-way transfer in
   progress, and saves and restores its trigger. The UTLB vector doesn't.

So for an IRIX that nobody has isolated a CPU on, the refill paths do no bookkeeping that anything
reads.

## What IRIX assumes about the TLB

### ASIDs are reused without a flush

Each CPU has its own ASIDs (`PDA+0x8c`, a 0x314-byte table from `tlbinfo_init`): pids 1-63 in an
LRU list, an owner per pid, and a byte per CPU in each process (`proc+0x48`). `new_tlbpid` gives a
process the least recently used pid. `tlbpid_use` moves a pid to the head. It runs at every
allocation, and in every pass of `swtch` that picks a process, even the one already running.
Nothing flushes the old owner's entries. Instead:
- every `tlbpid_use` invalidates one TLB entry, round robin over 8-63 (`invaltlb`, index at
  `+0x308`; the count at `+0x304` starts at 0, so it is every call);
- every 4 clock ticks `tlb_tick_actions` invalidates another, with its own index (`+0x30c`).

A pid comes back only after at least 62 other `tlbpid_use` calls, so at least 62 scrubs, so every
one of the 56 random entries has been overwritten since the old owner last ran with it. The wired
entries can't go stale: `resume` and `set_tlbpid` rewrite their ASIDs at every switch. The
argument holds only because the TLB has 56 random entries. A cached translation the guest TLB no
longer holds is never scrubbed, and would answer for the next owner of its pid.

### Wired entries hold mappings no page table has

Index 0 is the CPU's PDA (0xffffa000). In kernel mode, 1-3 are the u-area (0xffffd000), the kernel
stack (0xffffc000) and its extension (0xffffb000). In user mode, 1-7 are page-table slots. Every
entry to the kernel from user mode writes 1-3: `systrap` for a system call, and the general path
(0x8000ca10) or the interrupt path (0x8000c830) for the rest. Every return writes the slots back
(`systrap`'s exit 0x8000cfd0, `backtouser`). That is six TLBWIs per system call or user-mode
interrupt, with no probe. `resume` writes 1-7 at every switch. So any design keeps an exact model
of these 8 entries; the fast core already does.

### Shootdowns are lazy

- `tlbsync` and `tlbflush`: another CPU's flush is a bit in `tlbflushmask`. That CPU gets an
  interrupt, or notices the bit later in `check_tlbflush`. It then runs `flush_tlb(8)`, which
  writes an invalid entry at each of 8-63.
- Graphics: `VENICEunmapgfx` frees a process's pipe mapping and runs `unmaptlb` (probe, then
  invalidate) on its pages on this CPU only, then sets this CPU's bit in the context's mask
  (`+0x20`). `rrmResume` repeats the invalidation on the next CPU the process runs on, if its bit
  isn't set.
- Isolated CPUs: items 2 and 3 above.

All of these act on the guest TLB as it is: by index, or by probing for an entry. They reach a
cached translation only through the TLB writes they make.

### The interrupted instruction's page is mapped

On every interrupt out of user mode `intrnorm` (0x8000c7f0) loads the instruction at EPC into
`PDA+0x150`, and the one after it into `PDA+0x154` when the interrupt came in a branch's delay slot.
Only `fp_intr` reads them: the R3010's exceptions come as an interrupt. The load comes before k0 and
k1 are saved, with EPC in k0. A TLB miss there would run the refill vector, which leaves the PTE in
k0 and EPC in k1, and the load would run again with the PTE as its address. On the hardware it can't
miss, because the CPU has just fetched that instruction. The core has to see to the same ("IRIX's
refills done natively" below; [r4k.md](r4k.md) "What it is", the fetch goes first).

### Faults on purpose

The graphics pipe is mapped into each GL process. Taking the pipe away from one (`rrmSuspend`,
`rrmDoUnMapGfx`, `VENICEunmapgfx`) invalidates the mapping. That process's next store to the pipe
takes the invalid-entry fault, and `vfault` calls `gfx_fault`, then `RRM_ValidFault`, which waits
for the pipe and switches the graphics context. This is the DEACT path of
[irix-fixes.md](irix-fixes.md) "The deactivation in 5.3". `trapend` can also land in
`gfx_3way_fault`, when a fault interrupts an armed 3-way transfer.

### Every TLB instruction in the kernel

| function | instructions |
|---|---|
| vector 0x80000000, `utlbmiss`, `utlbmiss1-3` | TLBWR |
| general exception: fast double miss (0x8000c4f8, 0x8000c524), I/O (0x8000c664), kseg2 (0x8000c6e4) | TLBWR |
| general exception: kernel pages on entry from user mode (0x8000c85c-0x8000c8ac, 0x8000ca38-0x8000ca90) | TLBWI |
| `systrap` (entry 3, exit 3), `backtouser` (3), `resume` (up to 7) | TLBWI |
| `tlbdropin` | TLBP, then TLBWI on a hit, TLBWR on a miss |
| `unmaptlb` | TLBP, then TLBWI of an invalid entry on a hit |
| `invaltlb`, `flush_tlb`, `tlbwired` | TLBWI by index |
| `set_tlbpid` | TLBR and TLBWI, entries 7 to 1 |
| `tlbgetent` (debugger) | TLBR |

An invalid entry is EntryHi 0x80000000, EntryLo 0: a kseg0 page, which is never looked up.

## Two identical entries for one page

IRIX 5.3 puts two TLB entries for one page into the TLB at once: a wired one (index 1-3) and a
random one (8-63), both valid, their EntryHi and EntryLo identical. A later refill's PTE load then
matches both. An R3000 is documented to shut its TLB down on a multiple match (Status.TS): Ty's
reading of what is available is that on the R2000 at least it could damage the chip, likely multiple
drivers on one wire. A real 4D/480 runs IRIX, so there this case doesn't shut the TLB down.
INFERRED, not shown: two identical entries drive the same bits. Why the hardware survives it isn't
known.

**So the model** sets Status.TS only when the matching entries differ in EntryHi or EntryLo
(`r3k_tlb_find` in the accurate core, [r3k/r3k.asm](../r3k/r3k.asm); `k_tlb_lookup` in the fast one,
[r4k/r4kmmu.asm](../r4k/r4kmmu.asm), for the R4000 too). The lookup answers with the lowest-numbered
match. The fast core doesn't cache a translation that matched more than one entry, and doesn't read
TS for that. The accurate core's fill of its cache tests TS, so once a differing pair has set it,
that core caches nothing more on that CPU. The reference model (test/gen/refmodel.py `tlb_find`)
follows the same rule. A pair that differs would be a real guest bug: two answers for one page.
Tests: test/cases/tlb_pair.s (an identical pair leaves TS clear; one entry pointed elsewhere sets
it) and test/cases/tlb_ts.s (a pair that differs from the start, and translations after it).

### How the pairs come about

**Wired entries** (IP7 class):

| index | kernel mode | user mode |
|---|---|---|
| 0 | PDA (0xffffa000) | PDA |
| 1 | u-area (0xffffd000) | the process's page-table slot 0 |
| 2 | kernel stack (0xffffc000) | slot 1 |
| 3 | kernel stack extension (0xffffb000) | slot 2 |
| 4-7 | slots 3-6 | slots 3-6 |

- `systrap` (0x8000ce1c) writes the kernel pages into 1-3 on every system call's entry.
- Its exit (0x8000cfd0-0x8000d038) writes slots 2, 1 and 0 back into 3, 2 and 1, with no probe.
  `backtouser` does the same.
- `resume` (0x80003630) writes slots 3-6 into 4-7.
- The slots live in the u-area: EntryLo at 0xffffd5e4 [7], VA at 0xffffd61c [7], and the next
  slot (round-robin) in the byte at 0xffffd638.

A page-table page is a kseg2 page in the window 0xff800000-0xff9fffff, the linear page table
the refill handler reads through Context (IDT R30xx Family Software Manual: "the linear page
table is located in the virtual space kseg2").

**Slot mode.** A new process has `proc+0x150` = 0. A refill whose PTE load misses (a double
fault) goes the long way to `tfault` (0x800705f0). `tfault` puts the page-table page into a slot
round-robin and installs it with `tlbwired`, or with `tlbdropin`, which probes first. For a
kernel-mode fault it first moves a page out of slots 0-2 into 3-6, since slots 0-2 aren't
mapped in kernel mode. No pair can form.

**Fast mode.** When the round-robin would overwrite a slot that is still valid, `tfault` calls
`initsegtbl` (0x80059d60), which sets `proc+0x150` = 1. From then on the general exception
handler's fast path (0x8000c478) handles a double fault itself:
- it sees BadVAddr in the window;
- it walks the segment table;
- it TLBWRs the page-table page (0x8000c4f8), then the user page (0x8000c524), into random
  entries;
- it returns with `jr $k1; rfe` to the instruction that took the first miss.

That is the IDT manual's "detect the double-exception and return to the right place".
`initsegtbl` leaves all seven slots valid. Only `setup_wired_tlb` (0x8003d76c) empties them and
turns fast mode off. Its main caller is `clock` (0x80024a14), once the process's own tick
counter (u-area 0xffffd5cc) reaches 100 (the variable at 0x8017978c).

**The pair.** In fast mode, with slots 0-2 still valid:
1. A system call enters the kernel, and `systrap` puts its pages into indices 1-3.
2. The kernel touches user memory: `copyin`, `ovbcopy` under `writev`, or `spu32` storing
   `select`'s result to the user stack. The user page isn't in the TLB.
3. The refill's PTE load misses on a page-table page held in slot 0-2, and the fast path TLBWRs
   that page into a random entry.
4. On the way back to user mode, `systrap` writes the same page, under the same ASID, into
   index 3 (or 2 or 1). Now two identical entries match it.
5. The next refill from user mode that needs a PTE on that page matches both.

On the 3D load (2026-11-10, temporary recorders) 2,780 writes made a pair in a run, every one
recorded the fast path's TLBWR plus `systrap`'s exit TLBWI, and 208 lookups matched two entries. A
window in which it can happen (fast mode with valid slots) lasted 3.7 s in the median and up to 254
s, since a process that mostly sleeps keeps its stale slots. The pair is decided before the double
fault, by `proc+0x150`: no branch between the two writes could avoid the second. Ruled out as causes
of B2R's own: Random (always 8-63), TLBP and `tlbdropin` (they probe correctly; `tlbwired` and
`systrap` don't, by design), the choice of the refill vector, missing clock ticks, and missing
patches (2605's refill handler is the same, word for word).

## Measured on the 3D load

This is the standard load of [perf-ledger.md](perf-ledger.md) section 1: an xdm login, then ideas,
atlantis and SolidView at once. It ran in the default configuration, from fresh copies of the p0
disks. Temporary counters noted exceptions by kind, every TLB instruction by its pc, and
`invaltlb`'s caller (2026-11-11).

The rates are per host second over the 120 s steady window, for the 8 CPUs together. The guest ran
326 MIPS. Run tlbc1 gave every number here except `invaltlb`'s callers, which came from tlbc2
([perf-ledger.md](perf-ledger.md) section 11 has both runs).

**Exceptions**

| what | per second |
|---|---:|
| UTLB refills (all but 0.2% from user mode) | 216,600 |
| system calls | 43,600 |
| interrupts | 2,500 |
| CpU (the R3010's lazy switch) | 458 |
| double misses (390 of the 391 on the fast path) | 391 |
| invalid-entry faults (`vfault`) | 305 |
| kseg2 refills (`kptbl`) | 130 |
| Mod faults | 0 (14,673 in the whole run, during boot and login) |

One refill per 1,500 guest instructions puts 0.66% of the instructions in the handler. On a real
40 MHz R3000 that would be about 1% of the cycles: small, as the design intends.

**TLB writes**

| source | per second |
|---|---:|
| the refill's TLBWR | 216,200 |
| `systrap`: wired 1-3 on entry, then the slots back on exit | 261,400 |
| `invaltlb`: the ASID scrubber | 41,100 |
| `resume`: wired 1-7 | 6,100 |
| `backtouser`, entry from user mode, interrupt entry | 5,400 |
| the fast double miss (two each), `unmaptlb` hits, `tlbdropin`, kseg2 refills | 780, 435, 306, 130 |
| **total** | **about 531,000** |

There are also about 7,000 TLBPs a second (`unmaptlb` 6,700, `tlbdropin` 306). TLBR is practically
unused.

**The scrubber is busy.** tlbc2 counted `invaltlb` by its caller:
- `tlbpid_use`: 40,600 a second;
- `tlb_tick_actions`: 200 (8 CPUs, every 4 ticks);
- `setup_wired_tlb`: none.

A real switch happens only about 1,000 times a second (`resume`'s first TLBWI). `presume` always
ends in `resume`, and `new_tlbpid` hardly ran (`set_tlbpid` 0). So INFERRED, by elimination,
`swtch` calls `tlbpid_use` about 39,500 times a second when it picks the process that was already
running again (0x800176d8, no `resume`). That scrubs one random entry each time: about 5,000 a
second per CPU. Each CPU's 56 random entries are then overwritten every 11 ms, live or not. Some
of the 216,600 refills come from that, perhaps up to a fifth. A real 4D/480 running the same
system calls would do the same.

## What the emulator does

### The data translation cache

The fast core's has 2,048 slots, a page's at its number mod 2,048 ([r4k.md](r4k.md) "Translation and
refills"; r4k.inc section 11). A slot's key has the ASID and the mode that the lookup was made with,
and the slot remembers the TLB entry it came from. It is filled only by a lookup that matched one
entry, and a TLB write empties the slots of the entry it replaces. It is exact and needs no IRIX
knowledge.

The accurate core's has 1,024 entries
([r3k/r3k.inc](../r3k/r3k.inc) `R3K_DTLB_BITS`, `DTLB_SLOT`, `r3k_t.dtlb`):
- Index: `((va >> 12) ^ (va >> 22)) mod 1024`, from va[31:12] alone, so a TLB write still
  empties exactly the entries of the VPN replaced and the VPN written. Folding the high VPN bits
  in keeps apart pages such as the user stack (0x7fffd000) and the u-area (0xffffd000).
- Each entry is one 16-byte record (key, VPN ^ PFN, EntryLo, N), so a probe reads one host
  cache line. The key is the VPN with the ASID and KUc the lookup was made with.
- It is filled only with valid entries found by a lookup that matched one TLB entry, and emptied
  by the TLB writes as above. Unmapped segments are never cached.

Tests: test/cases/dtlb_slot.s (two pages sharing an entry, and the rewrites that must reach it)
and dtlb_asid.s (one VPN under two ASIDs).

### IRIX's refills done natively

(r3kfast.asm `fx_refill`.) When the vector holds a refill handler the system lists, a kuseg miss of
a load, a store or a fetch is refilled by the core itself, with the effect the handler would have. A
load or a store in a block doesn't leave the block for it ([r4k.md](r4k.md) "Loads and stores that
miss: refills inside the block").
- **The handlers** come from `fx_ctx_t.refill` (`fx_refill_t` entries, r3k.inc section 14),
  which sys/irixfix.asm sets to `irix_refill`; `-x` leaves it unset. They are IRIX 5.3's default
  refill in its two forms: the multiprocessor vector (`utlbmiss_prolog_mp` and `utlbmiss`: 11
  words, 10 run, the TLBWR the 8th) and the uniprocessor one (9 words, the TLBWR the 7th). The
  words at 0x80000000 must be exactly one of them. A vector patched for a share group (its first
  word `lw $k1, 0xffffa15c`, dispatching to `utlbmiss2`) matches neither, and the guest runs it.
- **When it is left to the guest:** Status.BEV or IsC set; the PTE's address not translating (IRIX's
  double miss) or not to RAM. So the double-miss path stays IRIX's. An interrupt that waits is taken
  behind the refill, where the handler's RFE would let it in.
- **What it leaves** is everything the exception, the handler and the RFE would:
  - Cause (TLBL or TLBS, BD), EPC, BadVAddr, Context, EntryHi (the VPN; the ASID kept);
  - k0 = EntryLo = the PTE, k1 = EPC;
  - the KU/IE stack pushed and popped: KUo/IEo = KUp/IEp, the rest as it was;
  - the TLB entry Random names when the handler's TLBWR runs, and what that empties;
  - the data translation cache entry the handler's PTE load fills (the PTE's page, kernel mode).
- **The count:** the same instructions as the guest's way: the handler's, plus the fault's own
  dispatch for a data access, plus the branch's when the fault is in a delay slot (the RFE
  returns to the branch, which runs again). The exception is counted too (`stat_exc`).
- **The page a block goes back to.** The TLBWR may replace the entry of a page that a block returns
  to, after a call, without a look at the TLB. The core makes good for that at the next exception,
  before it takes it ([r4k.md](r4k.md) "What it is", the fetch goes first). Without that IRIX panics
  in `intrnorm` when Performer's `perfly` runs on eight CPUs. The guest's own handler doesn't bring
  it out: its exception changes the mode, after which a return looks its page up.
- It is as exact as the guest's own handler, apart from timing the fast core doesn't model. Like
  [sys/irixfix.asm](../sys/irixfix.asm)'s fixes, it recognises the code by its words.
- **Test:** test/cases/utlb_native.s puts IRIX's vector at 0x80000000 word for word and checks
  what refills leave. It passes on the accurate core, on the fast core, and with
  `r3ktest -F -R`, with the same emulated cycles with and without `-R`. (r3ktest's `-R` table is
  a copy of `irix_refill`, kept alike by hand: test/runner.asm.)

### What a refill throws out: late slots

(r4kmmu.asm "Late slots", `r4k_t.tlb_late`; all three cores, so for IRIX 6.2 and 6.5 as well.) A
program that works on more pages than the TLB has entries takes a refill for each page it comes back
to, and a region of the JIT's second tier ([r4k.md](r4k.md)) also has to look its code's pages up
again whenever a refill may have replaced one of them. But while a program runs in user mode nothing
changes a mapping: the program can't, and a refill can't. Only the kernel does,
- on this CPU, which enters it by an exception; or
- on another CPU, and then it has this one drop its translation by an interrupt, or by a flag that
  this one looks at the next time it is in the kernel, since this one's TLB may hold the entry.

So what a native refill replaces in user mode is right until the next exception, and its slot of the
translation cache stays, for loads, stores and fetches, as if the TLB had been larger. When the
kernel is entered, `k_late_end` empties those slots. On the R4000 and R10000 the kept translations'
rules may let one live on after that, for loads and stores only.

IRIX can't tell. The guest's TLB is what it was, every TLBP and TLBR finds what it would, and Random
moves the same. The one thing that a handler looks at, the page of the interrupted instruction ("The
interrupted instruction's page is mapped"), is put into the TLB before the exception is taken, as
before. What differs is the number of refills, which IRIX doesn't count (item 1 of the bookkeeping
above).

Off with `-d` and `-x`, and in the test programs, whose TLB is exact. No test image covers it; whole
machines do (`tools/cputest/vm.c` on several CPUs, SPEC CPU2000).

### COP0 in translated code

- Translated: MFC0 (not of Random, which counts cycles); MTC0 to Index, EntryLo, Context and
  EntryHi; MTC0 to Status, unless it changes the mode or lets a pending interrupt in; RFE in a
  jump's delay slot ([fast-core.md](fast-core.md) "The page JIT").
- The interpreter's: TLBWI, TLBWR, TLBP and TLBR, and MTC0 to Cause. IRIX's kernel entry and exit
  have six TLBWIs (`systrap`), at every system call.

What each was worth when it was built (2026-11-11, on the 3D load and the SPEC rate set;
[perf-ledger.md](perf-ledger.md) section 12):
- **Native refills** take SPEC INT down about 6.5%. On the 3D load the UTLB exceptions the guest
  takes went from 216,600 a second to 7, and its CPU time didn't move: they were 0.66% of its
  instructions.
- **The larger cache** took conflicts from 3.2 M a second to 0.12 M and moved neither load: a miss
  on an entry the TLB holds costs a TLB search, and most came from the interpreter's own path
  (INFERRED).
- **COP0 in blocks** moved neither load.

## What a JIT may not skip

Two further shortcuts were weighed on 2026-11-11 and not built for IRIX 5.3:

1. **An "infinite" TLB for kuseg.** Translations would come from the page tables and stay cached
   after the guest TLB drops them. That removes nearly all refills and conflict misses. IRIX
   allows it only with hooks:
   - **ASID reuse.** Drop a CPU's translations for a pid when `tlbpid_use` hands the pid to a new
     owner (the owner word at `tlbinfo + 4*pid` changes). The scrubber's `invaltlb` by index never
     reaches translations beyond the guest TLB's 64.
   - **PTE changes.** Every PTE change IRIX makes must reach the cache. IRIX follows a change with a
     TLB operation on each CPU that may hold the entry (`unmaptlb`, `tlbdropin`, `tlbsync`), or
     with an ASID change. It skips a CPU it knows can't hold the entry, judged by the TLB's
     rules: a pid not usable there, a process that hasn't run there since, or the graphics
     per-CPU mask. The cache would have to follow the same rules exactly. GUESS: doable for the
     paths read here, but a path missed corrupts another process's memory without any sign.
   - **Isolated CPUs.** Their kvfault bitmaps and delayed flushes assume the guest's refills and
     faults happen.
   - **`vhand`.** It ages pages assuming the TLB turns over. With an infinite TLB a hot page never
     faults, so it looks unreferenced. Under memory pressure that means more soft faults, but it
     isn't a correctness problem.

   The R3000 core has only the late slots above, which end with each entry to the kernel. (The R4000
   core does keep translations past the guest TLB for IRIX 6.2, from that kernel's own TLB rules:
   [r4k.md](r4k.md) "Kept translations".)
2. **No per-access lookup at all ("fastmem", the host's page tables).** This needs everything the
   infinite TLB needs, and also:
   - host mappings for each CPU and ASID, kept in step with IRIX's 531,000 TLB writes a second, or
     with its page tables;
   - device pages trapping to a slow path: the graphics pipe is mapped, uncached, into every GL
     process;
   - Windows mapping views at 4 KB, which is possible only through the placeholder APIs (GUESS,
     not checked).

   The gain would be the inline probe, about 13 host instructions per mapped access in
   translated code. Its share of the time wasn't measured, because the counters don't see inline
   hits. Not recommended.

## Open questions

- The kernels of other machines: the IP5 (4D/2x0) and IP9 kernels share this source but weren't
  read. Crimson and Onyx are R4000s with a different refill and their own ASID code; the
  Crimson's IRIX 6.2 is covered in [r4k.md](r4k.md), not here.
- IRIX 5.3's XFS kernels (Crimson, Onyx): not read. The Crimson runs IRIX 6.2 in the emulator
  ([ip17.md](ip17.md)).
- Whether anything outside the kernel reads the per-process refill counts (u-area 0x644, 0x63c),
  /proc for example. Nothing writes the first in practice.
- A TLB write of a valid entry could fill its cache entry instead of emptying it. Every refill's
  retried access misses the cache once more, because the TLBWR has just emptied that VPN's entry.
  That needs the multiple-match check first. Not built.
- The inline probe's share of the time (above).
- Why a real R3000 survives the identical pairs, and whether a real 4D/480 reaches that state as
  often.

## Sources

- IRIX 5.3's `/unix` of the RealityEngine disks, in IDA (tools/re/ida/idadis.py, idaflow.py) with
  `tools/ecoffsym.py`'s symbols; IRIX 5.3's `sys/immu.h`.
- [r3k/r3kfast.asm](../r3k/r3kfast.asm) `fx_refill`; [r4k/r4kmmu.asm](../r4k/r4kmmu.asm) `k_xlate`,
  `k_tlb_lookup`; [r4k/r4kjit.asm](../r4k/r4kjit.asm) `kj_dmiss` and the COP0 templates;
  [r3k/r3k.asm](../r3k/r3k.asm) `r3k_tlb_find`; [r3k/r3k.inc](../r3k/r3k.inc) the accurate core's
  cache and `fx_refill_t`; [sys/irixfix.asm](../sys/irixfix.asm) `irix_refill`.
- test/cases/dtlb_slot.s, dtlb_asid.s, utlb_native.s, tlb_pair.s, tlb_ts.s; test/runner.asm
  (`r3ktest -R`).
- IDT R30xx Family Software Manual (the linear page table, the double exception, the refill vector).
- [perf-ledger.md](perf-ledger.md) sections 11 and 12: the counter runs and the measured builds.
