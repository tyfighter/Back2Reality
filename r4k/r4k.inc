;
; ██████╗ ██╗  ██╗██╗  ██╗    r4k.inc
; ██╔══██╗██║  ██║██║ ██╔╝
; ██████╔╝███████║█████╔╝     MIPS R4000 / R4400 execution model - shared definitions
; ██╔══██╗╚════██║██╔═██╗
; ██║  ██║     ██║██║  ██╗    This file is the *specification* of the R4000 model as much as it
; ╚═╝  ╚═╝     ╚═╝╚═╝  ╚═╝    is a header.  The model (r4k/r4k.asm, and its page JIT) and the
;                             Python reference model (test/r4k/refmodel4.py) implement exactly
;                             what is written here.  Change it here first.
;
; ════════════════════════════════════════════════════════════════════════════════════════════════
;  CONTENTS
; ════════════════════════════════════════════════════════════════════════════════════════════════
;
;   1. Scope - what is and is not modelled, and why
;   2. Memory representation (byte order, doublewords)
;   3. Execution model: time, the run loop, checks, delay slots
;   4. Address spaces and translation
;   5. Exceptions
;   6. CP0 registers
;   7. Caches: tags only
;   8. COP1: the R4000's floating-point unit
;   9. Decisions where the architecture says UNPREDICTABLE
;  10. The predecoded instruction format and operation ids
;  11. The CPU state (r4k_t) and the decoded-page context (r4k_ctx_t)
;  12. Module API and the system bus contract
;  13. The test image format (.r4kt) and the test machine
;  14. The page JIT (r4kjit.asm)
;  15. Host threads
;
;  The R10000 of the IP25 and the R3000 of the Power Series are run by this same core: r4k_core says
;  which CPU it is, once, before anything else (section 12).  r10k/r10k.inc and r3k/r3kcore.inc say,
;  by these section numbers, what is different there.  r4k_t and the operation ids serve all three.
;
; Sources: "MIPS R4000 Microprocessor User's Manual" (MIPS Technologies;
; "manual" below), the IRIX 5.3 IP17 headers (sys/IP17.h, immu.h, sbd.h), Ty's
; IP17 PROM database (crimson_venice.idb), and the r3k model's conventions (r3k/r3k.inc).
;
; ════════════════════════════════════════════════════════════════════════════════════════════════
;  1. SCOPE
; ════════════════════════════════════════════════════════════════════════════════════════════════
;
;  The CPU of the IRIS Crimson's IP17 board: an R4000SC at 100 MHz or an R4400SC at 150 MHz (Ty).
;  The model starts where the R3000's ended up (docs/fast-core.md, Ty 2026-11-08: cycle accuracy,
;  caches and bus timing lifted for speed): an architectural model, no pipeline, run from decoded
;  copies of memory pages and, later, translated blocks.  There is no cycle-accurate R4000 model
;  and none is planned.
;
;  Modelled:
;    - The MIPS III integer instruction set as the R4000 implements it: 64-bit GPRs, HI and LO,
;      every MIPS I, II and III instruction (doubleword arithmetic, shifts, loads and stores,
;      LDL/LDR/SDL/SDR, LL/SC/LLD/SCD, the branch-likely forms, the traps, SYNC, CACHE).
;      Big-endian only (Config.BE = 1 on every SGI system); the RE bit is stored, not obeyed.
;    - 32-bit and 64-bit addressing in kernel, supervisor and user mode (KX, SX, UX), every
;      segment of both, ERL's unmapped kuseg.
;    - The 48-entry joint TLB: even/odd page pairs, PageMask (4 KiB to 16 MiB), 8-bit ASID, the
;      G bit, Wired and Random.
;    - Exceptions: Int, Mod, TLBL, TLBS, AdEL, AdES, IBE, DBE, Sys, Bp, RI, CpU, Ov, Tr, FPE, the
;      TLB refill and XTLB refill vectors, BEV, EXL and ERL, EPC, ErrorEPC, BadVAddr, Context,
;      XContext, Reset (cold).  ERET and the LL bit.
;    - CP0: every register of the R4000 (section 6), Count and Compare with the timer interrupt
;      on Cause.IP7.
;    - The caches as tag arrays only (section 7): Index Load Tag and Index Store Tag work on all
;      three caches, every other CACHE operation only translates its address.  Memory is read and
;      written in place, so there are no cache data, no write-back and no virtual coherency
;      exceptions.  This is what the IP17 PROM's cache tests need (section 7 says why).
;    - COP1, the R4000's on-chip FPU (section 8): FR = 0 and FR = 1, every operation and format,
;      the unimplemented-operation cases the R4000 leaves to software, FS, the FPE exception.
;    - COP2 as an absent coprocessor (CpU when CU2 is clear, else it does nothing).
;
;  Not modelled:
;    - The pipeline and its timing, the caches' data, the secondary cache's ECC, the system
;      interface, the uncached store buffer (R4400), parity and ECC errors (Cache Error
;      exceptions never happen), virtual coherency exceptions (VCEI/VCED never happen),
;      Watch exceptions (WatchLo/WatchHi are kept, never compared), Soft Reset and NMI (a
;      system has no way to raise them yet), reduced power (RP), reverse endian (RE), little-
;      endian mode, the TLB shutdown (TS is set on a multiple match of entries that differ; the
;      lowest numbered match is used, as on the R3000 model).
;
; ════════════════════════════════════════════════════════════════════════════════════════════════
;  2. MEMORY REPRESENTATION
; ════════════════════════════════════════════════════════════════════════════════════════════════
;
;  As the R3000 model (r3k.inc section 2): guest memory is an array of host-native 32-bit words;
;  the guest word at pa (pa aligned to 4) is the host dword at byte offset pa, holding the value
;  the guest sees.  The guest byte at a is the host byte (a ^ 3), the guest halfword at a (a even)
;  the host word (a ^ 2).  Byte enables are in host lanes: bit i of be = host byte i = guest byte
;  (3 - i).
;
;  A guest doubleword at pa (pa aligned to 8) is two words: the most significant at pa, the least
;  significant at pa + 4 (big-endian).  A host qword load from pa therefore gets the two halves
;  swapped; the model rotates it by 32.
;
; ════════════════════════════════════════════════════════════════════════════════════════════════
;  3. EXECUTION MODEL
; ════════════════════════════════════════════════════════════════════════════════════════════════
;
;  Time.  `now` counts cycles of the R4000's MasterClock, half the pipeline clock PClock (manual
;  chapter 10).  Count increments once per MasterClock cycle (manual: Count runs at half the
;  pipeline rate), so Count is `now` plus an offset, or on a clock the system gives it (section 6,
;  r4k_count_src: a CPU run flat out isn't a crystal).  Every instruction costs one cycle - two
;  PClocks.  That is GUESSED as a mean (the R4000 has a three-cycle branch delay, a two-cycle
;  load delay and interlocks), and it is exact for the one loop the IP17 PROM times the CPU with
;  (_ticksper1024inst, 0xbfc22410: bgtz + addiu, four PClocks per iteration on hardware, so
;  "1024 instructions" take 1024 MasterClock cycles; sub_BFC13A68 rounds the result to 50, 75 or
;  100 MHz, its table of "half CPU frequencies").  A system sets the MasterClock rate (75 MHz for
;  an R4400SC at 150 MHz, 50 MHz for an R4000SC at 100 MHz).  A read outside RAM (a device, the
;  PROM) adds `io_lat` cycles plus the latency bus_read returns.  Stores cost nothing extra.  An
;  instruction run from the system's ROM window (r4k_rom: the boot PROM, fetched uncached on
;  hardware, a word a bus cycle) adds `rom_lat` cycles: without it the IP17 PROM's timer test, which
;  polls Cause 10000 times for a 10 ms tick, sees no tick (test_timers 0xbfc06f60).
;
;  Exactly: now advances by 1 for every instruction executed - including one that raises an
;  exception (Sys, Ov, a data TLB miss, ...) - plus the read latencies.  A branch-likely's skipped
;  delay slot costs nothing.  Taking an interrupt costs nothing, nor does a fetch exception (an
;  address error, TLB miss or invalid, or bus error on the fetch: raised before the instruction
;  runs).  instret counts the instructions that completed: those executed minus those that raised
;  an exception.  Count and Random read at an instruction see `now` before that instruction's
;  cycle (the cycles of the instructions before it).
;
;  The run loop.  r4k_run(cpu, cycles) runs instructions until now reaches now + cycles.  Before
;  an instruction it makes a *check* when now has reached the check limit: at the run's end, at
;  the cycle Count reaches Compare, and after anything that may have changed the interrupt
;  request or asked the run to stop (a device access, MTC0/DMTC0, ERET, the R3010's pin, a callback
;  calling r4k_stop or r4k_set_pins).  The check takes an interrupt that is requested and enabled, then
;  ends the run if now >= end.  So an interrupt is taken *before* an instruction, never inside
;  one, with up to the slice's length of latency for time-driven sources the system updates
;  between runs.  Interrupts are the lowest-priority exception (manual table 5-13): an instruction
;  that raises an exception of its own takes it; the interrupt is taken before the next.
;    The fetch goes first.  Whatever exception is taken, the instruction at EPC has just been fetched:
;  its page is in the TLB (the branch's too, when it is a delay slot), and what the fetch itself raises
;  was taken before.  Operating systems count on it: IRIX's handlers read the instruction at EPC where
;  a TLB miss would be fatal.  A block may run where the TLB has lost its page (after a call returns:
;  r4kjit.asm t_end_ret), so r4k.asm k_exc_nd looks for the page at each exception, and makes the
;  fetch first if it is gone (2026-12-23; test/r4k/cases/epc_fetch.s4).
;
;  Delay slots.  A taken branch or jump executes the next instruction (its delay slot), then goes
;  on at the target.  A branch-likely that is not taken skips (nullifies) its delay slot.  Between
;  runs the CPU's state is architectural: `pc` is the next instruction, and `ds` says whether it is
;  in a delay slot (1: of a branch not taken - only possible for ordinary branches, which go on in
;  sequence; 3: taken, then `ds_target` is where it goes).
;
;  Loads are interlocked on the R4000 (no load delay slot): a load's value is visible to the next
;  instruction, as here.  CP0 hazards (manual appendix F) don't exist here: MTC0 and the TLB
;  instructions act at once.  An interrupt that an MTC0 or ERET enables is taken before the next
;  instruction.
;
; ════════════════════════════════════════════════════════════════════════════════════════════════
;  4. ADDRESS SPACES AND TRANSLATION
; ════════════════════════════════════════════════════════════════════════════════════════════════
;
;  Mode: kernel if EXL or ERL is set or KSU = 0; supervisor if KSU = 1; user if KSU = 2
;  (KSU = 3 is treated as user - manual: undefined).  The mode's address width is 64-bit if its
;  KX / SX / UX bit is set, else 32-bit.  In 32-bit mode the address is the low 32 bits of the
;  computed value, sign-extended (so is the pc when it is fetched): base + offset wraps at 32
;  bits, as on the R3000.  The manual (chapter 4's notes to figures 4-4 to 4-6) wants bits 63:32
;  equal to bit 31 and calls a base + offset that carries into or out of bit 31 "an undefined
;  result" - and says a 32-bit user program can't make one.  IRIX's o32 programs do: the
;  miniroot's device setup forms sp + 0x18720 as (0x20000 + sp) - 0x78e0, 0xffffffff800022c0 -
;  0x78e0 in 64 bits (2026-11-13), and they ran on Crimsons.  GUESS: the hardware ignores bits
;  63:32 in 32-bit mode; it is what makes them work.
;
;  32-bit mode (va is the sign-extended 32-bit value; the table names its low 32 bits):
;      0x00000000-0x7fffffff  kuseg / suseg / useg   mapped (unmapped and uncached if ERL = 1)
;      0x80000000-0x9fffffff  kseg0                  kernel only: pa = va - 0x80000000, cached
;      0xa0000000-0xbfffffff  kseg1                  kernel only: pa = va - 0xa0000000, uncached
;      0xc0000000-0xdfffffff  ksseg / sseg           kernel and supervisor, mapped
;      0xe0000000-0xffffffff  kseg3                  kernel only, mapped
;  User mode reaches only useg; supervisor useg and sseg.
;
;  64-bit mode (va[63:62] = R, the region):
;      0x0000000000000000-0x000000ffffffffff  xkuseg/xsuseg/xuseg   mapped (ERL = 1: its low
;                                     2^31 bytes unmapped and uncached, pa = va, manual 4.3; the
;                                     rest still mapped)
;      0x4000000000000000-0x400000ffffffffff  xksseg / xsseg        kernel, supervisor; mapped
;      0x8000000000000000-0xbfffffffffffffff  xkphys                kernel only, unmapped:
;                                     pa = va[35:0], va[61:59] the cache algorithm; va[58:36]
;                                     must be 0 (else address error)
;      0xc000000000000000-0xc00000ff7fffffff  xkseg                 kernel only, mapped
;      0xffffffff80000000-0xffffffffffffffff  ckseg0, ckseg1, cksseg, ckseg3: as 32-bit kseg0,
;                                     kseg1, ksseg, kseg3 (cksseg also for supervisor)
;      anything else                  address error
;
;  Physical addresses are 36 bits.  "Cached" and "uncached" make no difference here (section 7):
;  pa < ram_size is RAM, read and written in place, the rest goes to the bus callbacks.  But for one
;  thing (2026-12-17): a board may have its devices at addresses that are RAM's too, and tell them
;  apart by the access, cached or not (the IP19: docs/ip19.md "The physical map").  An uncached
;  access to [io_lo, io_lo + io_len) goes to the bus, and the RAM there is uncached at io_alias.
;  Inside the core such a pa carries R4K_PA_BUS (k_unc_pa), so that it is past every RAM's end; the
;  callbacks get it without.
;
;  The TLB (manual chapter 4): 48 entries, each EntryHi (VPN2 = va[39:13] in 64-bit form, R =
;  va[63:62], ASID = bits 7:0), PageMask (bits 24:13), EntryLo0 and EntryLo1 (PFN bits 29:6 = pa
;  [35:12], C 5:3, D 2, V 1, G 0).  The entry's G is the AND of the G bits written to EntryLo0
;  and EntryLo1.  An address matches an entry when its R and its VPN2 bits above the page mask
;  equal the entry's (va[39:13] masked by ~PageMask[24:13]) and (G or the entry's ASID =
;  EntryHi.ASID).  In 32-bit mode R and va[39:32] come from the sign extension, so ksseg and kseg3
;  match entries whose R = 3 and VPN2[39:32] = 0xff, useg entries with R = 0 and 0 above.
;  The page is even or odd by va bit (12 + log2(page size / 4 KiB)); its EntryLo gives the PFN.
;      no match                    TLB refill (TLBL / TLBS) at the refill vector (XTLB refill in
;                                  64-bit mode) when EXL = 0, else at the general vector
;      match, V = 0                TLB invalid (TLBL / TLBS), general vector
;      match, store, D = 0         TLB modified (Mod), general vector
;  A match of more than one entry sets Status.TS when the matching entries differ and uses the
;  lowest numbered one (as the R3000 model; the R4000 would shut its TLB down).
;
;  Random counts down from 47 to Wired, one step per cycle, and goes from Wired back to 47; it is
;  47 after reset and after a write to Wired.  TLBWR writes the entry Random names.
;
; ════════════════════════════════════════════════════════════════════════════════════════════════
;  5. EXCEPTIONS
; ════════════════════════════════════════════════════════════════════════════════════════════════
;
;  General exceptions (manual figure 5-17): if EXL = 0, EPC = the instruction (or the branch, with
;  Cause.BD = 1, for an instruction in a delay slot), and the vector offset is 0x000 for a TLB
;  refill in 32-bit mode, 0x080 for an XTLB refill (64-bit mode), 0x180 for everything else; if
;  EXL = 1, EPC and Cause.BD are left alone and the offset is always 0x180.  Then EXL = 1, Cause
;  ExcCode is set (and CE for CpU; the manual names CE for CpU only, so every other exception leaves
;  it as it was: a GUESS), and the pc = (BEV ? 0xffffffffbfc00200 : 0xffffffff80000000) + offset.
;  ERL doesn't change.
;
;  The faulting address goes to BadVAddr for AdEL/AdES (fetch, data), TLBL/TLBS/Mod (refill,
;  invalid, modified).  TLB exceptions also set EntryHi.VPN2 and EntryHi.R from it (ASID kept),
;  Context.BadVPN2 = va[31:13] (bits 22:4) and XContext.BadVPN2 = va[39:13] (bits 30:4),
;  XContext.R = va[63:62] (bits 32:31).  Bus errors (IBE/DBE) are raised when a bus read callback
;  returns < 0; BadVAddr is not changed.
;
;  ExcCode: 0 Int, 1 Mod, 2 TLBL, 3 TLBS, 4 AdEL, 5 AdES, 6 IBE, 7 DBE, 8 Sys, 9 Bp, 10 RI,
;  11 CpU, 12 Ov, 13 Tr, 15 FPE.
;
;  Priority (manual table 5-13, as one instruction can raise them): fetch address error, fetch TLB,
;  fetch bus error; then Ov, Tr, Sys, Bp, RI, CpU, FPE; then data address error, data TLB, data
;  bus error; interrupts are taken before an instruction (section 3).
;
;  Reset (cold, r4k_reset): Status = ERL | BEV (the rest 0), Random = 47, Wired = 0, Config = the
;  configuration's value, ErrorEPC = 0, pc = 0xffffffffbfc00000.  The
;  TLB, the cache tags, the GPRs, HI, LO, the FPRs and FCR31 are zeroed (undefined on hardware).
;
;  ERET: if ERL = 1, pc = ErrorEPC and ERL = 0; else pc = EPC and EXL = 0.  The LL bit is
;  cleared.  ERET has no delay slot.
;
; ════════════════════════════════════════════════════════════════════════════════════════════════
;  6. CP0 REGISTERS
; ════════════════════════════════════════════════════════════════════════════════════════════════
;
;  Kept as 64 bits each in r4k_t.cp0[], indexed by register number.  MFC0 returns the low 32
;  bits sign-extended, DMFC0 all 64; MTC0 writes the sign extension of the low 32 bits, DMTC0 the
;  whole value - each through the register's write mask (below; bits outside it keep their value
;  or read 0).  A register number without a register reads 0 and ignores writes.
;
;   n  name      writable bits / behaviour
;   0  Index     P (bit 31, read only: TLBP sets it on a miss) | index 5:0
;   1  Random    read only, computed (section 4)
;   2  EntryLo0  PFN 29:6, C 5:3, D 2, V 1, G 0
;   3  EntryLo1  as EntryLo0
;   4  Context   PTEBase 63:23 writable; BadVPN2 22:4 set by TLB exceptions (read only)
;   5  PageMask  bits 24:13
;   6  Wired     5:0; a write also sets Random to 47
;   8  BadVAddr  read only
;   9  Count     32 bits: (now - count_base) mod 2^32, or the system's clock's while it gives one
;                (count_src, below); a write sets count_base
;  10  EntryHi   R 63:62, VPN2 39:13, ASID 7:0
;  11  Compare   32 bits; a write clears the timer interrupt (Cause.IP7)
;  12  Status    CU 31:28, RP 27, FR 26, RE 25, BEV 22, TS 21 (read only: set by multiple
;                matches), SR 20, CH 18, CE 17, DE 16, IM 15:8, KX 7, SX 6, UX 5, KSU 4:3, ERL 2,
;                EXL 1, IE 0  (write mask 0xff57ffff, R4K_SR_WMASK: TS and the reserved bits 23
;                and 19 are kept)
;  13  Cause     BD 31, CE 29:28, IP 15:8, ExcCode 6:2; only IP1:0 (bits 9:8) are writable.
;                IP7:2 (bits 15:10) are the system's interrupt register bits 5:0 (r4k_set_pins),
;                except that IP7 is the timer interrupt instead of bit 5 while the configuration's
;                timer is on (TimIntDis = 0, manual figure 15-2).
;  14  EPC       64 bits
;  15  PRId      read only: Imp 15:8 (4 = R4000 and R4400), Rev 7:0 (configuration)
;  16  Config    K0 2:0, CU 3, DB 4 and IB 5 writable (manual table 4-12: bits 5:0 are software's;
;                the primary caches' line sizes are set here); the rest from the configuration
;                (the boot-mode bits).  At reset all 32 bits are the configuration's.
;  17  LLAddr    pa[35:4] of the last LL/LLD; writable
;  18  WatchLo   PAddr0 31:3, R 1, W 0 - kept, never compared
;  19  WatchHi   PAddr1 3:0 - kept
;  20  XContext  PTEBase 63:33 writable; R 32:31 and BadVPN2 30:4 set by TLB exceptions
;  26  ECC       7:0
;  27  CacheErr  read only, always 0 (no cache errors happen)
;  28  TagLo     32 bits
;  29  TagHi     32 bits
;  30  ErrorEPC  64 bits
;
;  Count, Random and the timer, exactly (with section 3's "now before an instruction's cycle",
;  written t below):
;    - Count at an instruction = (t - base) mod 2^32.  Reset sets base = 0 (now = 0).  An MTC0 or
;      DMTC0 to Count of v at the instruction with t = c sets base so that the next instruction
;      (t = c + 1) reads v.
;    - Random at an instruction (MFC0, or TLBWR's choice) = 47 - ((t - e) mod (48 - Wired)), or 47
;      when Wired >= 47.  Reset sets e = 0; a write to Wired at t = c sets e = c + 1, so that the
;      next instruction sees 47.
;    - The timer interrupt (Cause.IP7, while the timer is on) is set at the check before the
;      first instruction whose Count equals Compare, counting from the instruction after a write
;      to Count or Compare - so a write that makes them equal for the next instruction sets it
;      there - and stays set until Compare is written (which clears it first).  Count = Compare
;      = 0 at reset doesn't set it: the first match is 2^32 cycles later.  Compared as 32 bits.
;    - A system may run Count on a clock of its own instead of `now` (2026-11-30, r4k_count_src:
;      count_src points at a u64 the system moves between runs, in MasterClock cycles; B2R's
;      IP17 gives it the device clock on host time, sys/ip17.asm ip17_count).  Count at any
;      instruction is then (*count_src - base) mod 2^32, the same all through a run, and a write
;      sets base on that clock.  The timer's match is looked for at each run's start instead
;      (k_timer_src): Count having reached Compare since the last look (count_seen, which a write
;      to Count or Compare, a reset or a switch sets to Count then) sets the interrupt; equal at
;      the last look doesn't.  So it comes at most a run late, before the run's first instruction.
;    - Such a clock moves in steps, between any two instructions when another host thread moves it
;      (the Onyx's -M), and a step may be longer than the time a guest allows itself: IRIX's
;      resetcounter, when its tick comes late, writes Count = 0 and then Compare = 1000, for an
;      interrupt 8 us later.  A step between the two took Count past 1000 before Compare was
;      written, and the match was 2^32 cycles away: no tick for 34 seconds.  On a crystal Count
;      would have come to 1000 after the write.  So a write to Compare is looked at from the Count
;      the guest knows (count_known: the last it read or wrote, or Compare when its match was
;      latched; never longer ago than R4K_KNOWN cycles): a value ahead of that which Count has
;      passed since sets the interrupt at the next look; one at or behind it waits for Count to
;      come round, as ever (2026-12-18).
;
;  The interrupt request is IE && !EXL && !ERL && (Cause.IP & Status.IM) != 0.
;
; ════════════════════════════════════════════════════════════════════════════════════════════════
;  7. CACHES: TAGS ONLY
; ════════════════════════════════════════════════════════════════════════════════════════════════
;
;  The R4000SC has a primary I-cache and D-cache (8 KiB each on the R4000, 16 KiB on the R4400;
;  16- or 32-byte lines as Config.IB/DB say now) and a secondary cache on the board (the IP17's is 1 MiB
;  unified - 4 MiB when the E2PROM's byte 32 is 0xba, IP17.h - with 4- to 32-word lines,
;  Config.SB).  Each line's tag is kept here as the 32 bits of TagLo an Index Store Tag wrote to
;  it, masked to the tag format's bits (manual figures 4-18 and 4-19):
;      primary      PTagLo 31:8 (pa[35:12]), PState 7:6        mask 0xffffffc0
;      secondary    STagLo 31:13 (pa[35:17]), SState 12:10, VIndex 9:7, ECC 6:0
;                                                              ECC computed (below)
;  Index Load Tag returns that word in TagLo (TagHi = 0), with P (bit 0, primary tags) the even
;  parity of bits 31:6 - GUESS: the manual says the parity is computed on the store and returned
;  by the load, not which parity - and sets ECC to 0.  Index Store Tag ignores TagLo.P and the
;  secondary's TagLo.ECC: "the P and ECC fields of these registers are ignored on Index Store Tag
;  operations.  Parity and ECC are computed by the store operation" (manual page 123; page 443:
;  "the processor generates check bits for the tag when it is written").  Page A-44 says the
;  secondary's ECC comes from TagLo; the IP17 ide's sc_tag_ecc_calc (path 1, 0xa010d7b0) wants it
;  computed, so it is (2026-11-14).  The code is figure 16-4's: with d[18:0] = STag, d[21:19] =
;  VIndex, d[24:22] = SState, ECC bit i = the parity of d & M[i], M = 0x1ff1111, 0x045222f,
;  0x10a40ff, 0x09184f0, 0x0620f42, 0x114ff04, 0x0a8f888.  Index operations use the virtual address's
;  low bits as the index (va mod cache size, line aligned); a cache that doesn't exist (no
;  secondary: Config.SC = 1) makes them no-ops.
;
;  Every CACHE operation translates its address as a data load does, Index operations included
;  (manual A-43: "TLB Refill and TLB Invalid exceptions can occur on any operation"), and raises
;  its TLB refill, TLB invalid and address errors - never Mod, a bus error or an alignment check.
;  The ones other than Index Load/Store Tag (Index Invalidate, Index Writeback Invalidate, Create
;  Dirty Exclusive, Hit Invalidate, Hit Writeback Invalidate, Fill, Hit Writeback, Hit Set
;  Virtual) do nothing else.  Status.CH is not changed.  This is exact for flat memory: with no
;  cache data, nothing can be written back, filled or lost.  The IP17 PROM's cache tests
;  (test_D_I_caches 0xbfc05060) were read for this (2026-11-13): the tag RAM test is Index Store
;  Tag / Index Load Tag pairs; the data RAM, secondary data, cache-memory interface and I-cache
;  tests write patterns through cached addresses, write back, and read them through uncached
;  ones (or the reverse), which flat memory passes.  A test that relied on data staying in a
;  cache, unseen by memory, would fail - none was found.
;
;  CACHE is a CP0 instruction: CpU in user or supervisor mode without CU0.
;
;  Cache mode (r4kcache.asm; a system turns it on with r4k_cache_mode while a boot PROM and its
;  standalone programs run, and off once the operating system runs) models an R4400SC's caches
;  with data, as the IP17 PROM's cache tests and the IRIX 6.2 diagnostics (ide.IP17: cpu 4/5, path
;  1-41) see them (2026-11-14; manual chapters 11, 13, 16 and appendix A's CACHE):
;    - Primary D: direct mapped, indexed by va, physically tagged, write-back; PState 7:6 (0 I, 2
;      CE, 3 DE) and a W bit (written since filled: W, not the state, decides writebacks).
;      Primary I: data for Fill and Hit Writeback only; fetches don't use it.  Secondary: direct
;      mapped by pa, its own data; SState 12:10 (0 I, 4 CE, 5 DE), PIdx 9:7 = va[14:12] of the
;      primary copy, tag ECC 6:0 (computed whenever a tag is written).  A hit is a valid state and a
;      matching tag; invalidation changes only the state.
;    - A primary line's writeback goes to the secondary's data (a secondary line not holding it:
;      memory, GUESS) and makes it DE.  A secondary line's writeback ("rule M") is its data with the
;      W lines of its primary sub-blocks (found through PIdx) laid over it, to memory only.
;    - Cached load / store: primary hit, or the victim's writeback, then the secondary: a hit fills
;      the primary from the secondary's data (PState = its state, W = 0); a miss writes back a DE
;      victim (rule M), invalidates the victim's primary sub-blocks, fills from memory (CE; DE for
;      a store) with PIdx = va[14:12].  A store to a CE line makes both DE; every store sets W.
;    - CACHE on D: Index Writeback Invalidate, Create Dirty Exclusive (victim written back; the
;      line DE, data untouched), Hit Invalidate, Hit Writeback Invalidate, Hit Writeback (state and
;      W kept); on I: Index / Hit Invalidate, Fill (from the secondary's data at pa's index, A-46),
;      Hit Writeback (to the secondary); on SD (and SI, the same unified cache): Index Writeback
;      Invalidate (rule M if DE; the line and its sub-blocks I), Create Dirty Exclusive (a hit
;      drops the sub-blocks, a miss writes back a DE victim; the line DE), Hit Invalidate, Hit
;      Writeback Invalidate, Hit Writeback (rule M, state kept), Hit Set Virtual (PIdx); codes 3-7
;      set Status.CH on a hit and clear it on a miss.
;    - Parity and ECC: with Status.CE, a store, a Fill I or a writeback into the secondary puts the
;      ECC register's bits in place of the computed ones (manual pages 145, A-44..46); Index Load
;      Tag SD returns the addressed doubleword's check bits in ECC.  A load of a bad doubleword, a
;      refill from a bad secondary line or a Hit Writeback I of a bad line takes the Cache Error
;      exception while Status.DE and ERL are clear (k_cache_err: ERL, ErrorEPC, CacheErr with ED,
;      vector 0xbfc00300 / 0xa0000100).
;    - Uncached accesses use memory only.  Instruction fetches read the secondary's data where it
;      holds the line (a loader's cached stores written back only that far), else memory.
;    - Timing: an instruction fetched uncached from RAM (kseg1, or a mapped page with C = 2) pays
;      rom_lat, as the boot PROM's do: the R4000 goes to the system interface for each one.  The
;      IP17 ide's "Fetch test" (ICACHE, 0xa010e59c) times one loop cached and uncached and fails
;      unless the cached run is faster.  The value is the board's GUESS for a bus read.
;  Turning it off writes the primaries' W lines and the secondary's DE lines back to memory.  The
;  research behind this is in docs/r4k.md; not part of the reference model (the test images never
;  use cache mode).
;
; ════════════════════════════════════════════════════════════════════════════════════════════════
;  8. COP1: THE R4000 FLOATING-POINT UNIT
; ════════════════════════════════════════════════════════════════════════════════════════════════
;
;  Registers: 32 physical 64-bit registers fpr[0..31].  With Status.FR = 1 each is an FPR; a
;  single (S, W) is its low 32 bits (writing one leaves bits 63:32 UNPREDICTABLE: here they are
;  kept), a double (D, L) all 64.  With FR = 0 there are 32 32-bit FGRs: FGR n is the low half of
;  fpr[n] when n is even, the high half of fpr[n - 1] when n is odd; a double in FGR n (n even) is
;  fpr[n]; an odd n names its even partner (UNPREDICTABLE: as the R3000 model).  MFC1/MTC1 move
;  an FGR / the low half of an FPR (sign-extended into the GPR); DMFC1/DMTC1 move a whole FPR
;  (FR = 0: the even pair n & ~1); LWC1/SWC1 as MTC1/MFC1, LDC1/SDC1 as DMTC1/DMFC1 (FR = 0:
;  n & ~1).
;
;  FCR0 (read only): implementation and revision (configuration; 0x0500 = R4000's FPU, both
;  CPUs - GUESS for the R4400).  FCR31: FS 24, C 23, Cause 17:12 (E V Z O U I), Enables 11:7
;  (V Z O U I), Flags 6:2 (V Z O U I), RM 1:0; CTC1 writes it through 0x0183ffff.  A CTC1 that
;  leaves a Cause bit set whose Enable is set (or E) takes FPE itself, after the write.
;
;  Operations (S and D unless noted): ADD SUB MUL DIV SQRT ABS MOV NEG, ROUND/TRUNC/CEIL/FLOOR
;  to L and W, CVT.S (from D, W, L), CVT.D (from S, W, L), CVT.W and CVT.L (from S, D),
;  C.cond (16 conditions).  Each operation (MOV excepted) rewrites FCR31.Cause with what it
;  raised.  If it raised E, or a Cause bit whose Enable is set, it traps: FPE, the destination
;  and Flags unchanged.  Otherwise Flags |= Cause and the result is written.
;
;  E (unimplemented operation, manual section 7.4) - the R4000 leaves these to software (IRIX's
;  softfp):
;    - a reserved function or format, and CVT to its own format;
;    - a denormalized operand, or a quiet NaN operand, of any operation but C.cond, MOV, ABS and
;      NEG;
;    - a result that is tiny: rounded to the format's precision with an unbounded exponent it is
;      nonzero and smaller in magnitude than the smallest normal number (IEEE's tininess "after
;      rounding", which the manual requires and x86's SSE uses), exact or not - unless FS = 1
;      and both the U and I enables are clear.  Then (manual table 7-1) it is flushed, U and I
;      raised: to 0 of its sign in RN and RZ; in RP a positive one to the smallest positive
;      normal number, a negative one to -0; in RM a negative one to minus the smallest normal
;      number, a positive one to +0 (GUESS: "smallest finite number" read as the smallest
;      normal, as there are no denormals when flushing);
;    - a conversion to W or L of a NaN, an infinity or a value out of range after rounding
;      (manual table 7-2; CVT.W.fmt's page B-31 says V instead, with 2^31 - 1 when V is
;      disabled - the manual contradicts itself, and E lets IRIX's softfp decide).
;  The operand rules are applied in that order: an operand that raises E (quiet NaN, denormal)
;  makes the operation raise E alone, even when another operand is a signalling NaN (GUESS:
;  unknowable without the hardware; E always traps and IRIX's softfp then does the whole job).
;  NaNs use the MIPS legacy encoding: a set fraction MSB means signalling.  The default NaN is
;  0x7fbfffff (S) / 0x7ff7ffffffffffff (D).  A signalling NaN operand (C.cond excepted) raises V
;  and gives the default NaN; so do the invalid operations (inf - inf, 0 * inf, 0 / 0, inf / inf,
;  sqrt of a negative nonzero).  ABS and NEG change the sign bit of anything, NaNs included,
;  raise nothing, and clear Cause - GUESS (the manual counts them as arithmetic, which would make
;  NaN operands raise V or E; the R3000 model's choice is kept until something shows otherwise).
;  C.cond: unordered with a NaN; V for a signalling NaN, or for any NaN when cond bit 3 is set.
;  The result is rounded by FCR31.RM; O raises O and I and delivers the rounding mode's result.
;
;  BC1F/BC1T/BC1FL/BC1TL test FCR31.C; the compare's result is visible to the next instruction.
;
;  While r4k_run runs, the conditions are in r4k_t.fcc, a byte each (2026-12-22): C.cond writes its
;  byte, and BC1x and MOVF / MOVT read theirs.  In FCR31 a compare had to read, change and write the
;  whole register, so each waited for the one before, and what MIPS IV's compilers make of an "if" (a
;  compare and conditional moves in the place of a branch) became one long chain.  FCR31's own bits are
;  made from the bytes when CFC1 reads it and at the run's end (r4kfpu.asm k_fcr31_in), and the
;  bytes from its bits at the run's start and by CTC1 (k_fcr31_out): outside r4k_run FCR31 is whole,
;  as it always was. fcc[0] is condition 0's, fcc[2] to fcc[8] are 1's to 7's (the R10000's), and
;  fcc[1] stays 0.
;
; ════════════════════════════════════════════════════════════════════════════════════════════════
;  9. DECISIONS WHERE THE ARCHITECTURE IS UNPREDICTABLE
; ════════════════════════════════════════════════════════════════════════════════════════════════
;
;    - 32-bit operations (ADD, SLL, MULT, DIV, ...) on a register that isn't a sign-extended
;      32-bit value use its low 32 bits; their results are always sign-extended.
;    - DIV/DIVU/DDIV/DDIVU by zero: LO = -1 (all ones; +1 for a negative dividend of DIV/DDIV),
;      HI = the dividend (32-bit forms: sign-extended low word).  DIV of 0x80000000 by -1: LO =
;      0xffffffff80000000, HI = 0; DDIV of 2^63 by -1: LO = 0x8000000000000000, HI = 0.
;    - LWR (and LWL) always sign-extend the merged word (the manual's pseudo-code; its prose says
;      LWR only does when it loads bit 31).
;    - A branch or jump in a delay slot is executed as an ordinary one: the first branch's
;      target is forgotten.  ERET in a delay slot is an ordinary ERET.
;    - A jump to an address that isn't word aligned takes AdEL when the target is fetched (EPC
;      and BadVAddr = the target).
;    - SC/SCD with the LL bit clear fail and store nothing.  The LL bit is 0 after reset.  LLAddr
;      is not compared: only ERET (and reset) clear the bit (the IP17 has one CPU; one thread
;      running several CPUs in turn is the same).  Under threads (section 15) the bit set is not
;      enough: the word must still hold what LL read (a compare and exchange; a value changed and
;      changed back passes, as in QEMU).  So LL; SW; SC to one word fails there.
;    - COP3, LWC3 (LWC2 too), SWC3 (SWC2), LDC2, SDC2: CpU when the coprocessor's CU bit is
;      clear, else they do nothing (r3k.inc's absent coprocessors).  COP0 functions that aren't
;      TLBR/TLBWI/TLBWR/TLBP/ERET are no-ops; BC0F/BC0T/BC0FL/BC0TL test 0 (no CpCond0).
;    - SYNC is a no-op; under threads (section 15) a full fence.
;    - 64-bit operations in 32-bit user or supervisor mode (UX / SX clear) raise RI, before CpU
;      (manual 5.4 "an attempt is made to execute 64-bit operations in 32-bit mode when in User
;      or Supervisor modes", and each instruction's page): DADD DADDI DADDIU DADDU DSUB DSUBU
;      DMULT DMULTU DDIV DDIVU, the D shifts, LD LDL LDR LLD LWU SD SDL SDR SCD, DMFC0 DMTC0.
;      DMFC1 / DMTC1 / LDC1 / SDC1 don't (their pages list CpU only).  In kernel mode they are
;      always allowed (KX only widens the addresses).
;
; ════════════════════════════════════════════════════════════════════════════════════════════════
;  10. PREDECODED INSTRUCTION FORMAT (8 bytes, "rec")
; ════════════════════════════════════════════════════════════════════════════════════════════════
;
;      byte 0   op    operation id (R4K_OP_*), the handler index
;      byte 1   rs    source register (0-31), 0 when unused
;      byte 2   rt    second source register (0-31), 0 when unused
;      byte 3   dst   destination register (1-31), R4K_SINK (32) when none or r0
;      dword 1  imm   operation specific, signed:
;                       ALU immediates, loads, stores, CACHE      sign- or zero-extended 16 bits
;                       LUI                                       imm16 << 16 (sign-extended)
;                       shifts                                    sa (0..63 for the D*32 forms)
;                       branches                                  sign_extend(offset) << 2
;                       J / JAL                                   instr_index << 2 (28 bits)
;                       traps (TGEI ...)                          the 16-bit immediate, sign-ext.
;                       MFC0 / MTC0 / DMFC0 / DMTC0               rd (CP0 register number)
;                       MFC1 / MTC1 / CFC1 / CTC1 / D*C1          fs; MFC1/CFC1/DMFC1: dst = rt
;                       LWC1 / SWC1 / LDC1 / SDC1                 offset; rt = ft
;                       FPU operation                             funct | fmt << 8 | fd << 16
;                                                                 | cond << 24; rs = fs, rt = ft
;                       CACHE                                     offset; rt = the op (bits 20:16)
;                       BC1F BC1T BC1FL BC1TL                     as branches (the R10000: rs = FCR31's
;                                                                 bit number of the condition)
;                       FETCH_EXC                                 the exception (decoder only)
;
;  The raw instruction word is kept beside the record by the decoded pages (r4k.asm).

%ifndef R4K_INC
%define R4K_INC 1

; ════════════════════════════════════════════════════════════════════════════════════════════════
;  Constants
; ════════════════════════════════════════════════════════════════════════════════════════════════

R4K_SINK              equ 32
KJ_RB                 equ 128           ; (2026-12-19) a block's rdi - r4k_t.regs (r4kjit.asm's header):
                                        ; r0 is at rdi - 128, r31 at rdi + 120, a byte's displacement
                                        ; (the sink is out of reach: kj_put makes a store to it a NOP)

; Exception codes
R4K_EXC_INT           equ 0
R4K_EXC_MOD           equ 1
R4K_EXC_TLBL          equ 2
R4K_EXC_TLBS          equ 3
R4K_EXC_ADEL          equ 4
R4K_EXC_ADES          equ 5
R4K_EXC_IBE           equ 6
R4K_EXC_DBE           equ 7
R4K_EXC_SYS           equ 8
R4K_EXC_BP            equ 9
R4K_EXC_RI            equ 10
R4K_EXC_CPU           equ 11
R4K_EXC_OV            equ 12
R4K_EXC_TR            equ 13
R4K_EXC_FPE           equ 15
; (model-internal flags or'ed into an exception request, never seen by the guest)
R4K_EXCF_REFILL       equ 0x100   ; a TLB miss (refill vector when EXL = 0)
R4K_EXCF_BADVA        equ 0x200   ; set BadVAddr (and for TLB exceptions EntryHi/Context/XContext)
R4K_EXCF_TLB          equ 0x400   ; a TLB exception: EntryHi, Context, XContext too

; CP0 register numbers
R4K_C0_INDEX          equ 0
R4K_C0_RANDOM         equ 1
R4K_C0_ENTRYLO0       equ 2
R4K_C0_ENTRYLO1       equ 3
R4K_C0_CONTEXT        equ 4
R4K_C0_PAGEMASK       equ 5
R4K_C0_WIRED          equ 6
R4K_C0_BADVADDR       equ 8
R4K_C0_COUNT          equ 9
R4K_C0_ENTRYHI        equ 10
R4K_C0_COMPARE        equ 11
R4K_C0_STATUS         equ 12
R4K_C0_CAUSE          equ 13
R4K_C0_EPC            equ 14
R4K_C0_PRID           equ 15
R4K_C0_CONFIG         equ 16
R4K_C0_LLADDR         equ 17
R4K_C0_WATCHLO        equ 18
R4K_C0_WATCHHI        equ 19
R4K_C0_XCONTEXT       equ 20
R4K_C0_ECC            equ 26
R4K_C0_CACHEERR       equ 27
R4K_C0_TAGLO          equ 28
R4K_C0_TAGHI          equ 29
R4K_C0_ERROREPC       equ 30
R4K_C0_FRAMEMASK      equ 21            ; the R10000's (r10k.inc 6)
R4K_C0_DIAG           equ 22
R4K_C0_PERFCNT        equ 25            ; ... which has four registers: here
R4K_C0_PERF           equ 32            ; 32 + the instruction's bits 1:0
R4K_C0_REGS           equ 36

%include "r10k.inc"                     ; the other two CPUs' constants
%include "r3kcore.inc"

; Which CPU this is (2026-12-28; until then each had a build of the core).  A process runs one kind
; (r4k_core), and each CPU's r4k_t says it too: what the three do differently asks there, with rbp =
; the r4k_t: these for the kind, r4k_t.k (kc_t, below) for a number, r4k_t.c0w for what CP0 lets
; software write.
;   One or two of them on a way cost nothing that shows.  But a routine that the kernel goes through
; all the time gets a straight way for each CPU: k_status_changed with a choice at every step was 58
; instructions, 33 without, and 2% of the R4400 Onyx's system calls (MEASURED 2026-12-29;
; docs/tuning.md "Choices between the CPUs").  And they change the flags: none of them goes between
; a compare and its jump.
R4K_CORE_R4000        equ 0
R4K_CORE_R10000       equ 1
R4K_CORE_R3000        equ 2
%macro IF_R10K 1.nolist                 ; goes to %1 on the R10000 (only the flags change)
  test byte [rbp + r4k_t.core], R4K_CORE_R10000
  jnz %1
%endmacro
%macro UNLESS_R10K 1.nolist             ; ... on the two others
  test byte [rbp + r4k_t.core], R4K_CORE_R10000
  jz %1
%endmacro
%macro IF_R3K 1.nolist
  test byte [rbp + r4k_t.core], R4K_CORE_R3000
  jnz %1
%endmacro
%macro UNLESS_R3K 1.nolist
  test byte [rbp + r4k_t.core], R4K_CORE_R3000
  jz %1
%endmacro

; Status bits
R4K_SR_IE             equ 0x00000001
R4K_SR_EXL            equ 0x00000002
R4K_SR_ERL            equ 0x00000004
R4K_SR_KSU            equ 0x00000018
R4K_SR_KSU_SHIFT      equ 3
R4K_SR_UX             equ 0x00000020
R4K_SR_SX             equ 0x00000040
R4K_SR_KX             equ 0x00000080
R4K_SR_IM             equ 0x0000ff00
R4K_SR_DE             equ 0x00010000
R4K_SR_CE             equ 0x00020000
R4K_SR_CH             equ 0x00040000
R4K_SR_SR             equ 0x00100000
R4K_SR_TS             equ 0x00200000
R4K_SR_BEV            equ 0x00400000
R4K_SR_RE             equ 0x02000000
R4K_SR_FR             equ 0x04000000
R4K_SR_RP             equ 0x08000000
R4K_SR_CU0            equ 0x10000000
R4K_SR_CU1            equ 0x20000000
R4K_SR_CU2            equ 0x40000000
R4K_SR_CU3            equ 0x80000000
R4K_SR_WMASK          equ 0xff57ffff    ; writable: everything but TS (bit 21) and bits 23, 19
R4K_SR_TS_BIT         equ 21
R4K_SR_FR_BIT         equ 26
R4K_SR_CU_BIT         equ 28

; Cause bits
R4K_CAUSE_BD          equ 0x80000000
R4K_CAUSE_CE_SHIFT    equ 28
R4K_CAUSE_IP_SHIFT    equ 8
R4K_CAUSE_SW          equ 0x00000300    ; IP1:0, the writable bits
R4K_CAUSE_IP7         equ 0x00008000    ; the timer interrupt (TimIntDis = 0)
R4K_KNOWN             equ 1 << 26       ; (2026-12-18) how long the Count a guest knows counts, in cycles: about
                                        ; half a second (section 6, count_known)
R4K_CAUSE_EXC_SHIFT   equ 2

; Config: the fixed bits come from the system (r4k_t.config); K0 and CU are writable
R4K_CONFIG_BE         equ 0x00008000
R4K_CONFIG_WMASK      equ 0x0000003f
R4K_CONFIG_SC         equ 0x00020000    ; 1 = no secondary cache

; Write masks (64-bit, applied by MTC0/DMTC0)
R4K_INDEX_WMASK       equ 0x3f
R4K_CONTEXT_WMASK     equ 0xffffffffff800000   ; PTEBase
R4K_CONTEXT_BADVPN2   equ 0x7ffff0             ; ... and what an address sets
R4K_PAGEMASK_16K      equ 0x6000        ; PageMask for 16 KiB pages (IRIX 6.5's on the IP19 and IP25)
R4K_PAGEMASK_WMASK    equ 0x01ffe000
R4K_WIRED_WMASK       equ 0x3f
R4K_ENTRYHI_ASID      equ 0xff
R4K_WATCHLO_WMASK     equ 0xfffffffb
R4K_ENTRYLO_WMASK     equ 0x3fffffff
R4K_XCONTEXT_WMASK    equ 0xfffffffe00000000   ; PTEBase
R4K_WATCHHI_WMASK     equ 0x0000000f
R4K_ECC_WMASK         equ 0xff

; The addresses' widths (section 4), and what follows from them
R4K_VA_BITS           equ 40
R4K_PA_BITS           equ 36
R4K_TLB_ENTRIES       equ 48
R4K_TLB_MAX           equ 64            ; ... the others' 64: what r4k_t has room for

; The numbers that differ, as this CPU has them: r4k_t.k (r4k_reset, from r4k.asm's kc_list, which
; says what each CPU has).  The three (R4K, R10K, R3C)_x of the same name are its, or follow from
; them.
;   The order is by use: a TLB refill, of which a program can take three million a second, finds
; what it needs in one cache line.  From several lines, each seldom in use, the same numbers were a
; loss that the constants they replaced hadn't been (2026-12-28; docs/tuning.md "Numbers and tables
; in the cache").
struc kc_t
  ; (a cache line: what a TLB refill needs)
  .vpn2:    resq 1                      ; an address's R and VPN2 (the R3000: its VPN,
                                        ; sign-extended): EntryHi's
  .dead:    resq 1                      ; R4K_TLB_DEAD (the R10000), else 0
  .asid:    resq 1                      ; where EntryHi has the ASID
  .tlbn:    resq 1                      ; the TLB's entries
  .ixsh:    resq 1                      ; where Index and Random have the entry's number
  .cached:  resq 1                      ; bit c: cache algorithm c is a cached one (every 8 bits again)
  .ien:     resd 1                      ; Status's low bits that must be IE alone for an interrupt
  .heavy:   resd 1                      ; ... and those with which a refill takes the vector: no hook is asked
  .ctxva:   resq 1                      ; Context's BadVPN2: what an address sets
  ; (the rest)
  .xkend:   resq 1                      ; xkseg ends here
  .paend:   resq 1                      ; ... and the physical addresses here
  .c0r:     resq 1                      ; bit n: CP0 register n can be read
  .xcva:    resq 1                      ; XContext's BadVPN2 (from bit 4) and R, the same
  .xcr:     resq 1                      ; where XContext has R: bit 31 (R4000), 35
  .bev:     resq 1                      ; the vectors' place while Status.BEV is set
  .fcr31:   resq 1                      ; FCR31's write mask
  .fpops:   resq 1                      ; bit n: COP1 has an operation of funct n
endstruc

; Address segments
R4K_VEC_RESET         equ 0xffffffffbfc00000
R4K_VEC_BEV           equ 0xffffffffbfc00200
R4K_VEC_BASE          equ 0xffffffff80000000

; FCR31
R4K_FCR31_WMASK       equ 0x0183ffff
R4K_FCR31_FS          equ 0x01000000
R4K_FCR31_C           equ 0x00800000
R4K_FCR31_C_BIT       equ 23
R4K_FCR31_CAUSE_SHIFT equ 12
R4K_FCR31_ENABLE_SHIFT equ 7
R4K_FCR31_FLAG_SHIFT  equ 2

R4K_FCR31_E           equ 0x00020000    ; Cause.E (unimplemented operation)
; Cause / Enable / Flag bits within their 5- or 6-bit fields
R4K_FX_I              equ 0x01
R4K_FX_U              equ 0x02
R4K_FX_O              equ 0x04
R4K_FX_Z              equ 0x08
R4K_FX_V              equ 0x10
R4K_FX_E              equ 0x20          ; Cause only

; Delay state between runs (r4k_t.ds) and in the loop (rbx)
R4K_DS_NONE           equ 0
R4K_DS_SLOT           equ 1             ; in a delay slot, the branch not taken
R4K_DS_TAKEN          equ 3             ; in a delay slot, the branch taken: target in ds_target

; ════════════════════════════════════════════════════════════════════════════════════════════════
;  Operation ids (the record's byte 0).  The order is the dispatch table's (r4k.asm r4k_table).
; ════════════════════════════════════════════════════════════════════════════════════════════════
%assign _op 0
%macro R4KOP 1
  R4K_OP_%1 equ _op
  %assign _op _op + 1
%endmacro
R4KOP RI          ; reserved instruction
R4KOP SLL
R4KOP SRL
R4KOP SRA
R4KOP SLLV
R4KOP SRLV
R4KOP SRAV
R4KOP JR
R4KOP JALR
R4KOP SYSCALL
R4KOP BREAK
R4KOP SYNC
R4KOP MFHI
R4KOP MTHI
R4KOP MFLO
R4KOP MTLO
R4KOP DSLLV
R4KOP DSRLV
R4KOP DSRAV
R4KOP MULT
R4KOP MULTU
R4KOP DIV
R4KOP DIVU
R4KOP DMULT
R4KOP DMULTU
R4KOP DDIV
R4KOP DDIVU
R4KOP ADD
R4KOP ADDU
R4KOP SUB
R4KOP SUBU
R4KOP AND
R4KOP OR
R4KOP XOR
R4KOP NOR
R4KOP SLT
R4KOP SLTU
R4KOP DADD
R4KOP DADDU
R4KOP DSUB
R4KOP DSUBU
R4KOP MOVZ        ; (2026-12-22) MIPS IV: the R10000's (r10k/r10k.inc 10); the R4000 raises RI
R4KOP MOVN
R4KOP TGE
R4KOP TGEU
R4KOP TLT
R4KOP TLTU
R4KOP TEQ
R4KOP TNE
R4KOP DSLL        ; imm = sa (DSLL32: sa + 32)
R4KOP DSRL
R4KOP DSRA
R4KOP BLTZ
R4KOP BGEZ
R4KOP BLTZL
R4KOP BGEZL
R4KOP TGEI
R4KOP TGEIU
R4KOP TLTI
R4KOP TLTIU
R4KOP TEQI
R4KOP TNEI
R4KOP BLTZAL
R4KOP BGEZAL
R4KOP BLTZALL
R4KOP BGEZALL
R4KOP J
R4KOP JAL
R4KOP BEQ
R4KOP BNE
R4KOP BLEZ
R4KOP BGTZ
R4KOP BEQL
R4KOP BNEL
R4KOP BLEZL
R4KOP BGTZL
R4KOP ADDI
R4KOP ADDIU
R4KOP SLTI
R4KOP SLTIU
R4KOP ANDI
R4KOP ORI
R4KOP XORI
R4KOP LUI
R4KOP DADDI
R4KOP DADDIU
R4KOP LB
R4KOP LH
R4KOP LWL
R4KOP LW
R4KOP LBU
R4KOP LHU
R4KOP LWR
R4KOP LWU
R4KOP LDL
R4KOP LDR
R4KOP LD
R4KOP LL
R4KOP LLD
R4KOP SB
R4KOP SH
R4KOP SWL
R4KOP SW
R4KOP SWR
R4KOP SDL
R4KOP SDR
R4KOP SD
R4KOP SC
R4KOP SCD
R4KOP CACHE
R4KOP PREF        ; MIPS IV
R4KOP MFC0
R4KOP DMFC0
R4KOP MTC0
R4KOP DMTC0
R4KOP BC0         ; BC0F/BC0T/BC0FL/BC0TL: imm = offset, rt = the condition bits
R4KOP TLBR
R4KOP TLBWI
R4KOP TLBWR
R4KOP TLBP
R4KOP ERET
R4KOP C0NOP       ; another COP0 function: a no-op (after the CU0 check)
R4KOP MFC1
R4KOP DMFC1
R4KOP CFC1
R4KOP MTC1
R4KOP DMTC1
R4KOP CTC1
R4KOP BC1F
R4KOP BC1T
R4KOP BC1FL
R4KOP BC1TL
R4KOP FPU         ; an FPU operation: imm = funct | fmt << 8 | fd << 16
R4KOP FPUX        ; MIPS IV, to SDXC1: MADD ...: imm = funct | fmt << 8 | fd << 16 | fr << 24
R4KOP MOVF        ; general registers, by a condition bit of FCR31's: its number in rt
R4KOP MOVT
R4KOP PREFX
R4KOP LWXC1       ; address rs + rt; imm = the FPR
R4KOP LDXC1
R4KOP SWXC1
R4KOP SDXC1
R4KOP LWC1
R4KOP LDC1
R4KOP SWC1
R4KOP SDC1
R4KOP COPZ        ; COP2, COP3 and their loads/stores: rt = the coprocessor (CpU or nothing)
R4KOP FETCH_EXC   ; the fetch failed: imm = the exception request (decoder only)
R4KOP STALE       ; the word was written since it was decoded: decode it again (pages)
R4KOP PAGEEND     ; the record after a page's last: look the pc up again
R4K_OP_COUNT equ _op

; ════════════════════════════════════════════════════════════════════════════════════════════════
;  11. CPU STATE (r4k_t)
; ════════════════════════════════════════════════════════════════════════════════════════════════

R4K_DTLB_N            equ 2048          ; data translation cache entries (a power of 2; 1024 until
                                        ; 2026-11-16: 2048 was 0.8% faster on SPEC, 512 4% slower;
                                        ; 2026-11-25, with kept translations: 4096 took the T list's
                                        ; refills from 8.8 to 6.3 million and was no faster)
R4K_DTLB_BITS         equ 11
R4K_DTLB_ESIZE        equ 32            ; key, xor, host, wkey (8 each; below)
R4K_DTLB_SHIFT        equ 5
; An empty slot's key, host and store key: the complement of the slot's number in the page's bits, every
; other bit set.  Such a page belongs in another slot, so nothing that looks in this one makes it.
; (2026-12-19.  Until then it was 1, which no key is; but a block's probe compares the bits that
; misalign an address too, r4kjit.asm PROBE, and page 0's can be 1.)
; R4K_DTLB_NONE a, b: a = it, for the slot at byte offset b (64-bit registers).
%macro R4K_DTLB_NONE 2.nolist
  mov %1, %2
  shl %1, 12 - R4K_DTLB_SHIFT
  not %1
%endmacro
; the kept pairs (2026-12-19, r4k_t.kept; r4kmmu.asm k_kept_write): an entry a TLBWR replaced, by its
; VPN2 and ASID
struc r4k_kept_t
  .key:            resq 1      ; the pair's number (va >> 13 for 4 KiB pages, 15 for 16 KiB) << 8 | ASID
  .lo0:            resd 1      ; EntryLo0 / 1 (bits 29:0; both 0: an empty entry)
  .lo1:            resd 1
  .ent:            resd 1      ; the TLB index it was replaced at ...
  .gen:            resd 1      ; ... and kept_gen[index] then: a TLBWI there since has dropped it
                   resq 1
endstruc
R4K_KEPT_N            equ 4096          ; (a power of 2: 32 MiB of 4 KiB pages, 128 MiB of 16 KiB)
R4K_KEPT_SHIFT        equ 5
R4K_KEPT_BYTES        equ R4K_KEPT_N << R4K_KEPT_SHIFT
%if r4k_kept_t_size != 1 << R4K_KEPT_SHIFT
  %error "r4k_kept_t"
%endif
R4K_RS_MAX            equ 64            ; (2026-11-25) the host return stack's levels at most, 16
                                        ; bytes each (r4kjit.asm t_end_call_*: r4k_t.rs_min)
; dprobe while every mapped access must take the slow path (ERL, cache mode, supervisor mode): no key and
; no store key has bits 1:0 set but an empty slot's, which no lookup makes.  (2026-11-14: it was once an
; empty slot's key.  Every flushed slot "hit" for va page 0, and va 0-4095 went to pa va ^ (the slot's
; stale xor) with no TLB, no Mod and no ASID check: the IP17 ide's TLB_XLATE / TLB_MOD / TLB_PID /
; TLB_N in cache mode.)
R4K_DTLB_NOPROBE      equ 3
R4K_DPROBE_USER       equ 8                 ; dprobe's bit for user mode (the ASID is above it)
; posted stores (2026-12-19, r4k_t.post_*; section 12 "Posted stores"): the window's bytes (its pa is a
; multiple of them), post_pa without one (no pa has the bit), and the most words post_max may be
R4K_POST_SPAN         equ 0x10000
R4K_POST_NONE         equ 1 << 63
R4K_POST_MAX          equ 512
; the numbers of regions that rest on the TLB (2026-12-25, r4k_t.ko_stamps; a power of 2)
R4K_KO_NST            equ 8192

; The order (2026-12-28): what the CPU runs with all the time comes first, within some 5 KiB: the
; control state, the registers, the caches' places, the configuration, k and c0w, the TLB; then the
; statistics and what only some runs touch; the large arrays last.  Four things rest on it: kc_set
; writes c0w and k as one piece; r4k_reset clears from tlb_vm to kept_idx at once, and tlb_hi;
; k_tlb_lookup compares two entries in the TLB's five arrays, which lie one behind the other; and
; r4kopt.asm's kv_copy saves two pieces of it.  (For speed alone the order gained nothing that could
; be measured, nor did it matter that two fields lie 4 KiB apart.)
struc r4k_t
  ; ── cache line 0: the run loop's control state ──────────────────────────────────────────────
  .now:            resq 1      ; current cycle.  At offset 0, as r3k_t.now: the system's device
                               ; modules (sys/sys.inc DEVCLOCK, node_now) read a CPU's clock there.
  .end:            resq 1      ; the run stops at the first check with now >= end
  .pc:             resq 1      ; between runs: the next instruction
  .ds_target:      resq 1      ; between runs, ds = R4K_DS_TAKEN: where the branch goes
  .ds:             resd 1      ; between runs: R4K_DS_* of the instruction at pc
  .int_req:        resb 1      ; 1 when IE && !EXL && !ERL && (Cause.IP & Status.IM)
  .kernel:         resb 1      ; 1 in kernel mode (EXL, ERL or KSU = 0)
  .xmode:          resb 1      ; 1 when the mode's address width is 64 bits (KX/SX/UX); 2: the
                               ; R10000's kernel mode without KX, 64 bits as well (r10k.inc 4)
  .mode:           resb 1      ; 0 kernel, 1 supervisor, 2 user
  .x64ok:          resb 1      ; 1: 64-bit operations are allowed (kernel mode, or SX / UX set
                               ; for supervisor / user mode); else they raise RI (manual 2.x)
  .stopreq:        resb 1      ; r4k_stop was called: the next check ends the run
  .dx_inline:      resb 1      ; 1: kseg0 / kseg1 are translated inline, by masking (kernel mode,
                               ; not cache mode): the run loop's data accesses, fetches
  .win_own:        resb 1      ; the fetch window's TLB entry + 1 (2026-11-15): a TLB write to
                               ; another entry leaves the window (k_dtlb_drop); 0: its page is
                               ; unmapped (kseg0 / kseg1); 0xff: not known (any TLB write drops it)
  .core:           resb 1      ; (2026-12-28) R4K_CORE_*: which CPU this is (r4k_reset, from r4k_core's)
  .bus_ifetch:     resb 1      ; 1 while bus_read is asked for an instruction (the R3000's system looks)
                   alignb 8
  .ram_fast:       resq 1      ; pa below this: the handlers read and write RAM themselves
                               ; (ram_size; 0 in cache mode: every access goes to k_ld_dev/k_st_dev)
  .win_va:         resq 1      ; the fetch window: pc & ~0xfff of the page it covers (1 = none)
  .win_rec:        resq 1      ; record 0 of that page
  .dprobe:         resq 1      ; D-TLB cache key bits: ASID << 4 | 8 in user mode (bits 2:0 clear: a
                               ; block's probe has an address's there, r4kjit.asm PROBE);
                               ; R4K_DTLB_NOPROBE while ERL is set, in cache mode and in supervisor
                               ; mode (everything takes the slow path)
  .timer_at:       resq 1      ; the cycle Count next becomes Compare
  .wrote:          resb 1      ; (2026-12-12) 1: a store has run since the system last cleared it -
                               ; every store the loop runs (r4k.asm DX), and a block before its
                               ; first store (r4kjit.asm t_wmark).  The core only sets it; the
                               ; system reads and clears it between runs (sys/ip17.asm ip17_after:
                               ; host/b2r.asm's naps are for a guest that stores nothing)
  .mt:             resb 1      ; (2026-12-17) 1: this CPU runs on a host thread of its own, at once
                               ; with the context's other CPUs (section 15): SC / SCD compare and
                               ; exchange, SYNC fences.  r4k_sync copies it from the context
  .x4ok:           resb 1      ; (2026-12-22, the R10000) 1: MIPS IV's instructions are allowed (any mode
                               ; but user mode without Status.XX); else they raise RI
  .step:           resb 1      ; (the R3000's system) 1: no block is entered in this run (single steps: a
                               ; block with a soft end would run on past them)
                   alignb 8
  .kseg_lim:       resq 1      ; (2026-12-17) kseg0 / kseg1 below this pa are translated inline by
                               ; masking: 2^29, or io_lo, above which the two differ (section 4)
  .ram_kseg:       resq 1      ; ... and are RAM below this (fetches)
  .ll_val:         resq 1      ; (2026-12-17) LL's word (LLD's doubleword) as RAM holds it: what SC
                               ; (SCD) compares with under threads (section 15)
  .exitop:         resq 1      ; (2026-12-17) the exits counted by operation id (kj_exit): 256
                               ; qwords, r4k_attach's the context's jit_exitop; a system with
                               ; threads gives each CPU its own (section 15)
                   alignb 64
  ; ── registers ───────────────────────────────────────────────────────────────────────────────
  .regs:           resq 40     ; r0..r31, [32] = the sink, [33..39] pad
  .hi:             resq 1
  .lo:             resq 1
  .count_base:     resq 1      ; Count = (now - count_base) mod 2^32
  .count_src:      resq 1      ; (2026-11-30) 0: Count runs on now; else the u64 the system keeps
                               ; Count's clock in, and Count = (*count_src - count_base) (section 6)
  .random_epoch:   resq 1      ; the cycle Random was 47
  .llbit:          resd 1
  .int_pins:       resd 1      ; the system's interrupt register, bits 5:0 (Cause.IP7:2)
  .timer_ip:       resd 1      ; R4K_CAUSE_IP7 while the timer interrupt is latched, else 0
  .count_seen:     resd 1      ; (count_src) Count when the timer's match was last looked for
  .count_known:    resd 1      ; (count_src, 2026-12-18) Count as the guest knows it: what it last read
                               ; or wrote, or the last match it has had (section 6)
                   alignb 64
  .cp0:            resq 40     ; by register number (Random and Count are computed; R4K_C0_REGS)
  ; ── COP1 ────────────────────────────────────────────────────────────────────────────────────
                   alignb 64
  .fpr:            resq 32
  .fcr31:          resd 1
  .fcr0:           resd 1      ; configuration
  .fp_mxcsr:       resd 1      ; host MXCSR for the guest's rounding mode, while r4k_run runs
  .fcc:            resb 9      ; (2026-12-22) FCR31's conditions while r4k_run runs, a byte each, 0 or
                               ; 1: byte n - 23 is FCR31's bit n (section 8)
                   alignb 32
  .tmp:            resq 4      ; the FPU's spills
  ; ── caches (tag arrays, section 7) ──────────────────────────────────────────────────────────
                   alignb 64
  .tag_i:          resq 1      ; u32 per line, owned by the system (0: no such cache)
  .tag_d:          resq 1
  .tag_s:          resq 1
  .data_i:         resq 1      ; the primaries' data, size_i / size_d bytes (cache mode only; the
  .data_d:         resq 1      ; system's; 0 = cache mode can't be used)
  .data_s:         resq 1      ; the secondary's data, size_s bytes (cache mode; host-native words)
  .cm_w:           resq 1      ; cache mode: a byte per D line (size_d / 16), its W bit
  .cm_par_i:       resq 1      ; cache mode: a byte per I / D doubleword (size / 8): its parity
  .cm_par_d:       resq 1      ; syndrome, bit k for byte k (stored parity XOR the data's): 0 = good
  .cm_ecc_s:       resq 1      ; cache mode: a byte per secondary doubleword (size_s / 8): its
                               ; check bits XOR the data's code (0 = good)
  .cmode:          resd 1      ; 1: cache mode (r4kcache.asm)
  .jhot:           resd 1      ; the page JIT: a pc fetched this often starts a block (section 14);
                               ; 0 = no JIT (r4k_jit sets it)
  .cattr:          resd 1      ; the last translation's cache attribute: 1 cached, 0 uncached
  .size_i:         resd 1      ; bytes
  .size_d:         resd 1
  .size_s:         resd 1      ; 0: no secondary cache
  .line_i:         resd 1      ; line bytes
  .line_d:         resd 1
  .line_s:         resd 1
                   alignb 8
  ; ── configuration (set by the system before reset) ──────────────────────────────────────────
  .ram:            resq 1      ; host pointer to guest RAM at pa 0 (host-native words)
  .ram_size:       resq 1      ; bytes (a multiple of 4 KiB): pa < ram_size is RAM
  .io_lo:          resq 1      ; (2026-12-17) devices in front of RAM (section 4): an uncached access
  .io_len:         resq 1      ; to [io_lo, io_lo + io_len) goes to the bus, RAM or not, and the RAM
  .io_alias:       resq 1      ; there is uncached at io_alias.  io_len 0: none
  .prid:           resd 1
  .config:         resd 1      ; Config at reset (bits 31:6 stay: the boot-mode stream's)
  .timer_on:       resd 1      ; 1: Cause.IP7 is the timer (TimIntDis = 0)
  .io_lat:         resd 1      ; cycles added to every read outside RAM
  .rom_lat:        resq 1      ; cycles added to every instruction run from the ROM window (the
                               ; boot PROM's uncached fetches: section 3)
  .table:          resq 1      ; the dispatch table for the fetch window's page (r4k.asm)
  .bus_ctx:        resq 1      ; first argument of the bus callbacks
  .bus_read:       resq 1      ; int bus_read(ctx, u64 pa, u32 nwords, u32 *dst)
  .bus_write:      resq 1      ; int bus_write(ctx, u64 pa, u32 data, u32 be, u64 cycle)
  .ctx:            resq 1      ; r4k_ctx_t * (decoded pages): set by r4k_attach
  .pg_pages:       resq 1      ; copies of the context's pages[] and code[] (stores look there)
  .pg_code:        resq 1
  .refill_fn:      resq 1      ; a system's native TLB refill (2026-11-15; 0: none): called by
                               ; k_exc_nd and kj_dmiss where a refill with EXL and BEV clear would
                               ; go to the vector (edx = its offset: 0, or 0x080 for XTLB), with
                               ; the exception state already set (EPC, Cause, BadVAddr, EntryHi,
                               ; Context, EXL) and the run loop's registers.  It returns eax = 0
                               ; having done what the handler and its ERET would (r13 = the pc to
                               ; go on at, r15 moved on by the handler's cycles, edx = the TLB
                               ; entry it wrote or -1; rbx, r12, r14 kept), or eax != 0 having
                               ; changed nothing (the vector runs).  The core knows nothing of the
                               ; guest's handler: e.g. sys/irixr4k.asm (IRIX 6.2).
  .refill_lite:    resq 1      ; (2026-11-16; 0: none) the same for kj_dmiss without the mode
                               ; change: the exception's registers are set (BadVAddr, EntryHi,
                               ; Context, XContext, EPC, Cause) but not EXL, so the mode bytes,
                               ; dprobe and the fetch window stay as they were - the handler's ERET
                               ; would put them back anyway.  It must load the handler's page
                               ; table in kernel mode itself (its key: ASID << 4 | KX << 3), and
                               ; return eax != 0 with nothing more changed when it can't (kj_dmiss
                               ; then takes the exception for real and calls refill_fn).
  .exc_hook:       resq 1      ; debugging: void hook(r4k_t *, u32 request, u64 pc, u64 badva),
                               ; called before every exception is taken (0: none)
  .trace_fn:       resq 1      ; debugging: void fn(r4k_t *, u64 pc, u32 word, u64 now), called
  .trace_left:     resq 1      ; before each of the next trace_left instructions (set between runs)
  .dtlb_wide:      resb 1      ; (2026-12-19) a bit for each mode (bit .mode): an address of it that
                               ; isn't a sign-extended 32-bit one has filled a slot of the data
                               ; translation cache.  When the mode's addresses are 32 bits wide again
                               ; such a slot mustn't answer: everything is emptied (k_status_changed)
  .tlb_keep:       resb 1      ; (2026-11-25) 1: a TLBWR keeps the translations of the user entry it
                               ; replaces in the data translation cache (kept slots, dtlb_own bit 7:
                               ; r4kmmu.asm k_dtlb_drop) - for a system whose kernel keeps the TLB
                               ; as IRIX does (set with refill_fn); 2 (2026-12-19): the same for a
                               ; kernel with 16 KiB pages (IRIX 6.5 on the IP19: a TLBP then drops
                               ; what is kept for eight slots); 0 (the tests): exact
  .tlb_late:       resb 1      ; (2026-12-25; set with tlb_keep, and for the R3000's system) 1: what a native
                               ; refill replaces while a program runs in user mode is as good as in the TLB
                               ; until the kernel is entered next (r4kmmu.asm "Late slots"); 0 (the tests):
                               ; exact
  .late_any:       resb 1      ; ... there are such, ...
  .late_ko:        resb 1      ; ... and a region counts on one of them (ko_tmask)
  .fp_ieee:        resb 1      ; (2026-11-25) 1: the system's kernel answers the FPU's E exception
                               ; (an operand that isn't normal) with the IEEE result, as IRIX's
                               ; FP emulation does: the JIT's ADD SUB MUL DIV SQRT check only their
                               ; result (r4kjit.asm .rec_fsd); 0 (the tests): an operand that
                               ; isn't normal or zero exits, and the E exception is raised.
                               ; Their results are only checked for a NaN (FRESN), MXCSR's
                               ; ZE / OE / UE are folded into FCR31's flags too (FOLD_I), and FTZ
                               ; and DAZ follow FCR31.FS (r4kfpu.asm k_fcr31_out)
  .fp_nojit:       resb 1      ; (2026-11-25) 1: FP stays out of blocks (t_fguard): fp_ieee with FS
                               ; and RP / RM, where the R4000 flushes a tiny result to the smallest
                               ; normal and FTZ to zero (k_fcr31_out sets it)
                   alignb 8
  ; (2026-11-25) calls and returns on the host's return stack (r4kjit.asm t_end_call_*, t_end_ret)
  .rs_frame:       resq 1      ; r4k_run's rsp: k_exit puts it back
  .rs_floor:       resq 1      ; a return's end may RET only below this (r4k_run: rs_frame;
                               ; k_flush_pages: its own rsp - the older levels' code is gone)
  .rs_min:         resq 1      ; a call's end pushes a level only above this (R4K_RS_MAX levels)
  .ctx_gen:        resq 1      ; (2026-12-17, threads: r4k_sync) the context's gen and pgen when
  .ctx_pgen:       resq 1      ; this CPU last caught up with them (section 15)
  .kept:           resq 1      ; (2026-12-19; set by the system with tlb_keep; 0: none) the kept
                               ; pairs: R4K_KEPT_BYTES of its memory, r4k_kept_t by a hash of VPN2
                               ; and ASID.  What a TLBWR replaces goes in, and a load or store that
                               ; finds it there takes no refill (r4kmmu.asm k_xlate, k_kept_write)
  ; (2026-12-19) posted stores (section 12; set by the system between runs; no post_fn: none)
  .post_pa:        resq 1      ; the window's first pa; R4K_POST_NONE: none now
  .post_fn:        resq 1      ; void post_fn(bus_ctx): empties post_data
  .post_n:         resd 1      ; the words in it
  .post_max:       resd 1      ; post_fn is called when so many are in it, ...
  .post_mask:      resd 1      ; ... and behind a store whose offset & post_mask is post_key
  .post_key:       resd 1
  ; the JIT's second tier (2026-12-25, r4kopt.asm): what its code keeps here while it runs
  .ko_lim:         resq 1      ; the check limit (r14), where the region uses r14 itself
  .ko_lret:        resq 1      ; the last miss (ko_miss): its check, ...
  .ko_lva:         resq 1      ; ... the address
  .ko_lnow:        resq 1      ; ... and r15
  .ko_cond:        resq 1      ; homes of what the guest doesn't have: a branch's condition,
  .ko_grp:         resq 20     ; host addends, and their pages
  .ko_vl:          resq 1      ; (debugging, ko_vfy) the registers that count at the way out just taken, ...
  .ko_vf:          resq 1      ; ... the FPRs' halves
  .ko_tmask:       resq 1      ; bit e: a region counts on TLB entry e: it maps one of the region's pages
  .ko_gen:         resd 1      ; the generation << 16: another one as soon as such an entry is written, or
                               ; any may have been (r4kmmu.asm k_ko_gen).  A region of several mapped pages
                               ; runs while its stamp is of this generation (ko_stamps); else it has them
                               ; looked up again first (r4kopt.asm ko_remap)
  .partial:        resd 1      ; (the R3000's) != 0: partial stores to RAM go to bus_write
                   alignb 64
                   resb 64 - 8*R4K_C0_REGS % 64 ; (k begins a cache line)
  .c0w:            resq R4K_C0_REGS ; (2026-12-28) the bits of each that software writes; 0: none, or no such
                               ; register
  .k:              resb kc_t_size  ; ... and the other numbers that the three CPUs have different
                   alignb 64
  ; ── TLB ─────────────────────────────────────────────────────────────────────────────────────
  .tlb_lhi:        resd R4K_TLB_MAX   ; (2026-12-29) what a search compares (r4kmmu.asm k_tlb_vsearch):
  .tlb_lvm:        resd R4K_TLB_MAX   ; each tlb_hi's low half and each tlb_vm's, ...
  .tlb_hhi:        resw R4K_TLB_MAX   ; ... and tlb_hi's high half: R | VA 43:32 (whoever writes
                                      ; tlb_hi or tlb_vm writes these: k_tlb_vm, k_tlb_clash)
  .tlb_hi:         resq R4K_TLB_MAX   ; EntryHi as written (R | VPN2 | ASID), VPN2 masked
  .tlb_vm:         resq R4K_TLB_MAX   ; (2026-11-15) each entry's match mask: R and the VPN2 bits
                                          ; above its PageMask, and the ASID byte unless it is global.
                                          ; An address and ASID match it when ((va's R | VPN2) | ASID)
                                          ; ^ tlb_hi has no bit in it
  .tlb_lo0:        resq R4K_TLB_MAX   ; EntryLo0 / 1 as written, G replaced by the entry's G
  .tlb_lo1:        resq R4K_TLB_MAX
  .tlb_mask:       resq R4K_TLB_MAX   ; PageMask as written
  .kept_gen:       resd R4K_TLB_MAX  ; + 1 at a TLBWI of the index
  .kept_idx:       resq 1      ; (2026-12-20) bit i: a slot may be kept from index i (dtlb_own): a TLBWI
                               ; looks for them only then
                   alignb 64
  ; ── statistics ──────────────────────────────────────────────────────────────────────────────
  .stat_instret:   resq 1      ; instructions completed (exceptions don't count)
  .stat_exc:       resq 1      ; exceptions taken
  .stat_tlbmiss:   resq 1      ; TLB refill exceptions
  .stat_refill:    resq 1      ; ... of them done by refill_fn
  .stat_post:      resq 1      ; stores that blocks were made with for the posted window
  .stat_stale:     resq 1      ; stale words decoded again
  .stat_lat:       resq 1      ; read latency cycles added (io_lat and the bus's)
  .stat_excins:    resq 1      ; exceptions raised by an executed instruction (instret's books)
  .stat_kjint:     resq 1      ; (2026-11-16) block entries the loop ran instead (kj_interp: a block
                               ; that didn't fit, or a pc that can't start one), and pages whose
                               ; blocks a store or DMA killed (kj_kill_page): the run's report
  .stat_kjkill:    resq 1
  .stat_pgdrop:    resq 1      ; (2026-11-16) decoded pages dropped as data (k_page_drop)
  .stat_kept:      resq 1      ; (2026-11-25) slots kept at a TLBWR (tlb_keep), and kept slots
  .stat_keptdrop:  resq 1      ; dropped by a TLBWI at their index or a TLBP of their VPN2
  .stat_keptuse:   resq 1      ; (2026-12-19) slots filled from a kept pair (kept)
                   alignb 64
  ; ── scratch ─────────────────────────────────────────────────────────────────────────────────
  .scratch:        resq 2      ; a fetch outside RAM: its record, then PAGEEND
  .scratch_raw:    resd 2
  .fetch_buf:      resd 4      ; bus_read's destination
                   alignb 64
  .post_data:      resq R4K_POST_MAX + 8  ; (2026-12-19) the posted words, {u32 offset in the window, u32
                               ; word} each: one more than post_max at most, and a reader may go on to
                               ; a multiple of 8
  ; ── data translation cache (host only) ──────────────────────────────────────────────────────
  ; Mapped loads and stores would search all 48 TLB entries.  The entry for a 4 KiB va page keeps
  ; the last lookup's answer for its key ((va & ~0xfff) | dprobe), 32 bytes:
  ;     +0   key    the key (none: R4K_DTLB_NONE's); loads and fetches compare it
  ;     +8   xor    (va page) ^ (pa page), bit 0 set when the page's D bit is clear (stores take
  ;                 the slow path; loads clear the bit before the xor)
  ;     +16  host   (2026-11-15) for RAM: the host address of the pa page minus the va page, so a
  ;                 guest va in it is at host va + host (bytes at (va ^ 3) + host: r4k.inc 2).
  ;                 For a page outside RAM, a device's: its key | 1, and no key and no wkey, so
  ;                 that loads need no test for one (2026-12-19); the slow ways look here
  ;     +24  wkey   (2026-11-15) the key again when a store may go straight to host: RAM, D set,
  ;                 and the page not decoded (no word of it to mark stale: k_dtlb_keys empties
  ;                 it when the page is decoded).  The next page's key for a page of the posted window
  ;                 (section 12), D set: that page belongs in another slot, so no store's probe of this
  ;                 one makes it, aligned or not, but what a block's store made for the window looks for
  ;                 (2026-12-19).  Else none
  ; The JIT's loads are key, host, access; its stores wkey, host, access - no D test, no RAM
  ; test, no code[] test (r4kjit.asm XLL / the store templates).  Only valid entries
  ; found by a lookup that matched one TLB entry are cached.  The ASID and the mode are in the key, so
  ; changing them empties nothing; the addresses' width isn't (2026-12-19: the key's last bits are the
  ; alignment's): dtlb_wide.  A TLB write forgets the slots its entry filled
  ; (dtlb_own), or everything when the new entry overlaps another (k_dtlb_drop, 2026-11-15: IRIX
  ; writes the TLB on every refill, and emptying all 1024 slots each time lost the rest of the
  ; working set too).  Reset empties it all.  xkphys pages are in it too (2026-12-17: a 64-bit
  ; kernel's own loads, stores and fetches), and kseg0's and kseg1's (2026-12-20: blocks' loads and
  ; stores; the run loop masks the pa out, and fetches go by pages[]).
  .dtlb_own:       resb R4K_DTLB_N  ; per slot: the TLB entry that filled it + 1 (0: none, or an
                               ; unmapped page, which no TLB write empties); bit 7
                               ; set (2026-11-25): kept - that entry has since been replaced by a
                               ; TLBWR and the translation lives on here only (tlb_keep, r4kmmu.asm
                               ; k_dtlb_drop): loads and stores use it, fetches don't
  .dtlb_rec:       resq R4K_DTLB_N  ; per slot (2026-11-15): its pa page's decoded records (record
                               ; 0), once k_fetch_slow has fetched through it, else 0: the next
                               ; fetch from that va page sets the window from here (no k_xlate, no
                               ; k_page).  Valid while the slot's key is the probe's: a fill sets
                               ; it to 0, and a TLB write that empties the slot empties the key.
                               ; Decoded pages live until k_flush_pages, which empties every key.
  .late_map:       resq R4K_DTLB_N / 64  ; (2026-12-25) the slots that became late (tlb_late)
  .ko_stamps:      resd R4K_KO_NST  ; (2026-12-25) by a region's number: ko_gen when its pages were last found
                               ; mapped | how often the number has been given (0: not yet)
                   alignb 64
  .dtlb:           resb R4K_DTLB_N * R4K_DTLB_ESIZE  ; (last, as it is 64 KB: so every field starts
                               ; less than that from the structure's start)
endstruc

%if r4k_t.now != 0
  %error "r4k_t.now must be at offset 0 (the system's device modules read it there)"
%endif

; The decoded-page context.  A decoded page: R4K_PG_HDR bytes of header (its pa), then 1024 records
; (8 bytes each), then a PAGEEND record; then the 1024 raw words; then the page JIT's block table
; (a qword per word: a count below R4K_JCMAX, or the code to jump to - section 14) and its cover
; bitmap (a bit per word a block was made from).  Pages come from an arena; when it is full every
; page is dropped (and every CPU's fetch window cleared), and the JIT's blocks with them.
R4K_PA_BUS_BIT        equ 40            ; a pa that names the bus, not the RAM there (section 4)
R4K_PG_HDR            equ 64
R4K_PG_FLAGS          equ 8             ; u32 in the header: R4K_PGF_*
R4K_PG_DATA           equ 12            ; u32 (2026-11-16): stores to words already stale (k_mark_stale)
R4K_PG_XN             equ 16            ; u32 (2026-12-25): instructions its regions left to the loop ...
R4K_PG_XT             equ 24            ; u64: ... and r15 when that was last looked at (r4kopt.asm ko_exit)
R4K_PG_DEP            equ 32            ; u32 (2026-12-25): the pages whose regions have words of this one
R4K_PG_DROP_AT        equ 256           ; ... at which the decoded copy is dropped (k_page_drop)
R4K_PGF_ROM           equ 1             ; decoded from the ROM window (rom_lat applies)
R4K_PG_REC            equ R4K_PG_HDR
R4K_PG_RAW            equ R4K_PG_HDR + 1025 * 8 + 56   ; (64-aligned)
R4K_PG_BLK            equ R4K_PG_RAW + 4096             ; the block table (section 14)
R4K_PG_POST           equ R4K_PG_BLK + 1024 * 8         ; (2026-12-19) a bit per word: a store that has gone
                                                        ; to the posted window (k_st_dev; 128 bytes)
R4K_PG_SITE           equ R4K_PG_POST + 128             ; (2026-12-25) a byte per word: regions leave there often
                                                        ; (r4kopt.asm ko_exit)
R4K_PG_COVER          equ R4K_PG_SITE + 1024            ; the cover bitmap (128 bytes)
R4K_PG_HOT            equ R4K_PG_COVER + 128            ; (2026-12-25) a byte per word: how often a block's entry
                                                        ; there found the check due (kj_late)
R4K_PG_OWN            equ R4K_PG_HOT + 1024              ; ... u16 per word: the last region made with the word (ko_rstart)
R4K_PG_BYTES          equ R4K_PG_OWN + 2048
R4K_REC_BLK           equ R4K_PG_BLK - R4K_PG_REC       ; a record's table entry, from the record
R4K_JCMAX             equ 0x10000                       ; table entries below this are counts
R4K_JIT_HTAB          equ 256 + 1024 * 16               ; the JIT memory's helper table and dead
                                                        ; blocks' ways on (r4kjit.asm KJ_DEAD)
R4K_JIT_OWN           equ 8 << 20                       ; ... and the most that its own arrays take
R4K_ROM_PAGES         equ 512          ; the read-only window's pages at most (2 MiB)
R4K_CTX_MIN_BYTES     equ 4 << 20

struc r4k_ctx_t
  .pages:          resq 1      ; u64 *: the decoded page of pa >> 12 (RAM), 0 = none
  .code:           resq 1      ; u8 *: 1 = the page has a decoded copy (stores mark words stale)
  .npages:         resq 1      ; RAM pages
  .arena:          resq 1      ; decoded pages: start ...
  .free:           resq 1      ; ... first free byte ...
  .limit:          resq 1      ; ... and the last place a page fits
  .cpu:            resq 1      ; the CPU attached last (the IP17 has one; with several, the one
                               ; that runs: k_flush_pages empties its window, kj_kill_page counts)
  ; host threads (2026-12-17, section 15).  0 in all: one thread runs the CPUs in turn
  .mt:             resd 1      ; 1: the CPUs run at once, each on a host thread of its own
  .lock:           resd 1      ; spin lock: decoding a page, making a block, a page's blocks dying,
                               ; a direct call's link, marking DMA's words (0 free, 1 held)
  .flush_req:      resd 1      ; 1: the arena or the JIT's memory is full: the system flushes
                               ; between runs (r4k_flush), when no CPU runs
                   resd 1
  .gen:            resq 1      ; + 1 for each page decoded: a CPU's store keys for it go (r4k_sync)
  .pgen:           resq 1      ; + 1 when decoded pages go (k_page_drop, r4k_flush): a CPU's
                               ; translation cache, fetch window and return levels empty
  .ndecode:        resq 1      ; statistics: pages decoded, arena flushes
  .nflush:         resq 1
  .jit:            resq 1      ; the page JIT's memory (r4k_jit): its helper table, then blocks
  .jit_free:       resq 1      ; the next block goes here ...
  .jit_limit:      resq 1      ; ... if it is below this
  .jit_cell:       resq 1      ; (2026-11-16) the next load's or store's cell (r4kjit.asm XLLC), in
  .jit_cell0:      resq 1      ; the memory's last sixteenth: from here ...
  .jit_cell_end:   resq 1      ; ... while below this (room for a block's)
  .jit_cold:       resq 1      ; (2026-11-16) the next block's stubs (r4kjit.asm kj_compile .stubs),
  .jit_cold0:      resq 1      ; in the memory's cold part: from here ...
  .jit_cold_end:   resq 1      ; ... while below this (room for a block's)
  .jit_nblock:     resq 1      ; statistics: blocks made, pcs that can't start one, pages whose
  .jit_nnone:      resq 1      ; blocks died
  .jit_nko:        resq 1                         ; (2026-12-25) regions made (r4kopt.asm),
  .jit_nkono:      resq 1                         ; ... tries given up as too large,
  .jit_nkoout:     resq 1                         ; ... undone: left too often, or a page of theirs changed
  .jit_nkov:       resq 1                         ; (debugging, ko_vfy) their runs that the loop has done again,
  .jit_nkovs:      resq 1                         ; ... that couldn't be compared
  .jit_nkobad:     resq 1                         ; ... that differed (regions), and where they are listed
  .jit_kobad:      resq 1
  .jit_nkill:      resq 1
  ; soft block ends (2026-11-15; 0: exact): a block may start whenever the check isn't due (r15
  ; below r14) and run on past r14 by up to its own length, instead of handing its first
  ; instruction to the loop when it doesn't fit (t_enter_soft).  The check then comes after it:
  ; the run's end and the timer's interrupt are late by at most a block (KJ_MAXN + 1 cycles), and
  ; Count = Compare is seen then.  A system that doesn't need the R4000's timer to the cycle sets it
  ; (host/b2r.asm unless -y); the tests (test/r4k/runner4.asm) don't: their runs stay exact.
  ; Each round of the IP17's run loop ended with up to a block's worth of instructions one at a
  ; time on the interpreter.
  .jit_soft:       resq 1
  ; profiling (a host's sampler, e.g. B2R's -z on the IP17; all 0 = off).  kj_compile appends a record
  ; per block to the log while jit_log < jit_log_end (r4kjit.asm kj_log: where the block's code
  ; and each instruction's code are, its pc and pa, and *jit_log_tick, the sampler's count then),
  ; and kj_exit counts the instructions blocks leave to the loop, by operation id.
  .jit_log:        resq 1
  .jit_log_end:    resq 1
  .jit_log_tick:   resq 1      ; u64 *
  .jit_exitop:     resq 256    ; exits to the loop by operation id (kj_exit, always counted)
  .rom_host:       resq 1      ; the system's read-only window (the boot PROM): host-native words
  .rom_pa:         resq 1
  .rom_bytes:      resq 1      ; a multiple of 4 KiB, at most R4K_ROM_PAGES pages
  .rom_pages:      resq R4K_ROM_PAGES
  ; watched pages (r3kcore.inc 11): a system that doesn't run waiting CPUs sets R4K_CODE_WATCH in code[]
  ; for a page (r3kfast.asm r3k_fx_watched), and is told of every store there
  .watch_fn:       resq 1      ; rcx = the pa, rdx = the context (internal: keeps every register but rax and
                               ; rdx, xmm0 to xmm5 too: a block calls k_mark_stale)
  ; void (*)(void *ctx, void *page, u32 pc), 0 = none: a fetch at pc found no decoded copy of its page of
  ; RAM.  page = the copy it has now, or 0 (threads: none could be made).  The context's lock is free
  .page_fn:        resq 1
endstruc

; The R3000's own fields: second names of what only the other two use (r3kcore.inc)
r4k_t.r3_ic           equ r4k_t.tag_i           ; u64: the accurate core's I-cache entries (r3k_t.icache) ...
r4k_t.r3_dc           equ r4k_t.tag_d           ; ... and D-cache entries: Status.IsC (r3kcache.asm)
r4k_t.wbuf_last       equ r4k_t.tag_s           ; u64: the cycle the last store completes on the bus
r4k_t.r3_icmask       equ r4k_t.data_i          ; u32: r3k_t.icache_mask, dcache_mask
r4k_t.r3_dcmask       equ r4k_t.data_i + 4
r4k_t.wr_lat          equ r4k_t.data_d          ; u32: a store's time on the bus, in cycles (a read's: io_lat)
r4k_t.fp_irq          equ r4k_t.timer_ip        ; u32: FpInt as a bit of Cause.IP, or 0
r4k_t.fp_pin          equ r4k_t.data_s          ; u32, configuration: that bit
r4k_t.cpcond          equ r4k_t.cm_w            ; u32: the CpCond pins, bits 3:0
r4k_t.owner           equ r4k_t.cm_par_d        ; u64: the r3k_t this CPU is the fast half of (r3kfast.asm)
r4k_t.running         equ r4k_t.io_alias        ; u32: 1 while the CPU is in a run (r3kfast.asm r3k_fx_watched)
R4K_CODE_DECODED      equ 1                     ; code[]: the page has a decoded copy
R4K_CODE_WATCH        equ 2                     ; ... it is watched (the R3000's alone)

; ════════════════════════════════════════════════════════════════════════════════════════════════
;  12. MODULE API
; ════════════════════════════════════════════════════════════════════════════════════════════════
;
;  All entry points use the Win64 ABI.
;
;    void r4k_core(u32 core)
;        (2026-12-28) Which CPU this process has: R4K_CORE_R4000, _R10000 or _R3000.  Once, before
;        everything else here.
;    void r4k_reset(r4k_t *cpu)
;        Cold reset (section 5).  The configuration fields, the tag array pointers and the RAM
;        pointer must be set.
;
;    void r4k_ctx_init(void *mem, u64 bytes, u64 ram_size)
;        mem: `bytes` of zeroed memory (at least R4K_CTX_MIN_BYTES plus 9 bytes per 4 KiB of
;        RAM) for the decoded pages.
;    void r4k_attach(r4k_t *cpu, void *ctx)
;        Gives the CPU its context (after r4k_reset; the CPU's ram_size must be the context's).
;    void r4k_rom(void *ctx, void *host, u64 pa, u64 bytes)
;        A read-only window instructions are fetched from without bus_read: host-native words,
;        pa and bytes multiples of 4 KiB, at most R4K_ROM_PAGES pages.  Loads from it still go
;        to bus_read; stores to bus_write.
;    void r4k_written(void *ctx, u64 pa, u64 bytes)
;        Memory changed behind the CPU (DMA): decoded words in [pa, pa + bytes) are decoded again
;        before they run.  The CPU's own stores do this themselves.
;    void r4k_threads(void *ctx, u32 on)
;        (2026-12-17) on = 1: the context's CPUs run at once from here, each on a host thread of
;        its own (section 15); 0: one thread runs them in turn.  Only while no CPU runs, and
;        after r4k_flush (the blocks made before don't know).  Each CPU takes it up at its next
;        r4k_sync.
;    void r4k_sync(r4k_t *cpu)
;        (2026-12-17) Under threads, on the CPU's own thread before each run: the CPU catches up
;        with its context - the mt flag; its store keys for pages decoded since go; when pages
;        went (a drop, a flush), its translation cache and fetch window empty.
;    void r4k_flush(void *ctx)
;        (2026-12-17) Every decoded page and block goes, and flush_req is cleared.  Only while no
;        CPU is in r4k_run (under threads: every CPU's thread between runs).
;
;    u64 r4k_run(r4k_t *cpu, u64 cycles)
;        Runs until a check finds now >= now + cycles (section 3), or a callback calls r4k_stop.
;        Returns the cycles that elapsed.
;    void r4k_stop(r4k_t *cpu)
;        For bus callbacks: the run ends at the next check (before the next instruction).
;    void r4k_set_pins(r4k_t *cpu, u32 pins)
;        The interrupt register, bits 5:0 = Cause.IP7:2 (bit 5 is ignored while the timer is
;        on).  From a callback the change is seen at the next check, which comes before the next
;        instruction.
;    void r4k_poke_cop0(r4k_t *cpu, u32 reg, u64 value)
;        Loader/debugger access: stores a CP0 register without the write masks and recomputes
;        what depends on it.
;    void r4k_count_src(r4k_t *cpu, u64 *src)
;        Between runs: Count on the system's clock *src from here (0: on now again), keeping the
;        value it has, the timer's match placed again (section 6).  The system moves *src forward,
;        in MasterClock cycles, between runs or from another host thread at any time.  Reset puts
;        Count back on now.
;
;  The bus.  The core reads and writes RAM ([0, ram_size)) itself; everything else goes through
;  two callbacks:
;
;    int bus_read(void *ctx, u64 pa, u32 nwords, u32 *dst)
;        Read nwords (1 or 2) consecutive words from the word-aligned pa into dst (host-native).
;        >= 0: extra latency in cycles; < 0: a bus error (IBE for a fetch, DBE for a load).  A
;        doubleword load is one call with nwords = 2 (dst[0] = the word at pa = the high half).
;        Partial loads read the whole word.
;    int bus_write(void *ctx, u64 pa, u32 data, u32 be, u64 cycle)
;        Write the bytes of data selected by be (host lanes) to the word at pa (aligned).  A
;        doubleword store is two calls, the word at pa first.  The result is ignored (the R4000
;        has no write bus error exception; a system raises an interrupt).
;
;  Callbacks may call r4k_stop, r4k_set_pins and r4k_written, nothing else.
;
;  Posted stores (2026-12-19).  A device that only takes words in order and answers nothing - a write
;  gatherer, the IP17's pseudo-3way page: through them a game's drawing goes to the graphics pipe - needs
;  no call for each of them.
;  The system gives the CPU a window of R4K_POST_SPAN bytes outside RAM (r4k_t.post_*; the window moves,
;  or goes, only between runs, and the CPU's translation cache must be emptied with it: r4k_sync after
;  pgen has moved), and a block's store of a word or a doubleword into the window goes into post_data:
;  its offset and the word, a doubleword as two, the high one first.  The block goes on at once, with no
;  look for an interrupt or a stop, as such a store brings none.  Emptying post_data is the system's:
;    void post_fn(void *ctx)
;        is called - behind one after which post_max or more words are in it (R4K_POST_MAX at most);
;        - behind a store whose offset & post_mask is post_key (a command that says "send what you
;        have"), but not always behind a program's: such a word may wait for more; - and when the
;        CPU has taken an exception with words in it (Status is the exception's by then), but for a
;        refill that the system does natively, so that a kernel finds the program's words gone.  It
;        sets post_n to 0, or leaves the words for later (but not once there are post_max).  What it
;        does to the CPU's pins, or r4k_stop, is seen at the next check.
;  And it empties it itself before any other access of the CPU's to a device (bus_read, bus_write), and
;  when r4k_run has returned.  The interpreter's stores into the window, and partial ones, go to
;  bus_write as all others do: it puts them behind those in post_data.
;  A block's store gets there in two ways.  Any does at the end of a device store's: past the keys of its
;  translation and the test for a device's page, some 40 host instructions.  A store that the interpreter
;  has seen go to the window before its block was made (R4K_PG_POST) is made for it (r4kjit.asm T_POST):
;  some 20, in line; should it go elsewhere then, it finds out first and goes on as any other.
;
; ════════════════════════════════════════════════════════════════════════════════════════════════
;  13. THE TEST IMAGE FORMAT (.r4kt) AND THE TEST MACHINE
; ════════════════════════════════════════════════════════════════════════════════════════════════
;
;  A self-describing binary, little-endian fields: configuration, initial state, memory, expected
;  final state.  Written by test/r4k/asm4.py (directed tests) and test/r4k/fuzz4.py, read by the
;  NASM runner (test/r4k/runner4.asm, build/r4ktest.exe) and test/r4k/refmodel4.py.
;
;   off   field
;     0   magic 'R4KT', u32 version (1)
;     8   name[56]
;    64   u64 ram_size; u64 max_cycles (the run fails if it hasn't halted by then)
;    80   u64 init_pc; u64 init_status (Status after reset; Cause, EPC... are reset values)
;    96   u32 prid, u32 config, u32 fcr0, u32 init_pins, u32 flags (bit 0: timer on; bit 1: Count on
;         the test machine's clock; bit 2: the R10000 without its caches' arrays), u32 nseg,
;   120   u64 seg_off (the segment table)
;   128   u64 init_regs[32] (r0 ignored), u64 init_hi, u64 init_lo
;   400   u64 init_fpr[32], u32 init_fcr31, u32 pad
;   664   u64 exp_reg_mask (bit n: check rn; bit 32 HI, 33 LO, 34 FCR31), u64 exp_fpr_mask
;   680   u64 exp_regs[32], u64 exp_hi, u64 exp_lo
;   952   u64 exp_fpr[32]
;  1208   u32 exp_fcr31, u32 exp_halt (the value written to the halt register)
;  1216   u64 exp_cp0_mask (bit n: CP0 register n), u64 exp_cp0[32]
;  1480   u32 nmem, u32 pad, u64 mem_off (the memory check table)
;  1496   u64 exp_instret (0: not checked)
;  2048   end of header
;
;  Segment and memory check entries (16 bytes): u64 pa, u32 size (bytes, a multiple of 4), u32 file
;  offset of the data (guest words, host-native, section 2).  Segments in [0x1fc00000, 0x20000000)
;  are the PROM (read only; fetched through r4k_rom), the rest RAM.  A memory check compares RAM.
;
;  The test machine (test/r4k/runner4.asm, refmodel4.py):
;      RAM          pa [0, ram_size)
;      halt         pa 0x1f000000   a store ends the test; its data is the halt code
;      putc         pa 0x1f000004   a store prints the low byte
;      pins         pa 0x1f000008   a store sets the interrupt register (r4k_set_pins)
;      clock        pa 0x1f00000c   a store moves Count's clock on by its data (flags bit 1:
;                                   r4k_count_src), in the middle of the run
;      run's end    pa 0x1f000010   a store ends the run (r4k_stop) and starts another, which looks
;                                   for the timer's match on that clock
;      the log      pa 0x1f010000   64 KiB (2026-12-19): every store there goes into a log in order, for
;                                   section 12's posted stores: sum = sum * 33 + word + (be << 16 |
;                                   offset) mod 2^32, a doubleword as two, be in host lanes
;      its sum      pa 0x1f000100   a store of another word than the sum ends the test with halt code
;                                   0xbad50000; the next sum starts at 0
;      empty        pa 0x1f000104   a store ends the test with halt code 0xbad60000 if posted words
;                                   still wait (an exception handler's first)
;      PROM         pa 0x1fc00000   up to 1 MiB, read only
;      anything else: a bus error on reads, ignored writes
;  io_lat is 0 and the bus adds no latency.  The run ends at the check after the halting store
;  (before the next instruction).  The secondary cache is 1 MiB when Config.SC = 0 (line 16 <<
;  Config.SB bytes); the primaries' sizes and lines come from Config.IC/DC/IB/DB.  now starts at
;  0, so Count = now and Random = 47 - now mod (48 - Wired) until something writes them.

R4KT_MAGIC            equ 0x544b3452    ; 'R4KT'
R4KT_HDR              equ 2048

; ════════════════════════════════════════════════════════════════════════════════════════════════
;  14. THE PAGE JIT (r4kjit.asm)
; ════════════════════════════════════════════════════════════════════════════════════════════════
;
;  void r4k_jit(void *ctx, void *mem, u64 bytes, u32 hot) - the context's blocks live in mem
;  (executable, the system's), and every CPU attached to it starts a block at a pc it has fetched
;  hot times (jhot; 0 turns the JIT off).  Call it after r4k_attach, and only with cache mode off:
;  blocks do the loads and stores of flat memory.  R4K_JIT_OWN bytes of mem go to the translator's
;  own tables, which it takes to be zeros or as it left them.
;
;  (docs/fast-core.md "The page JIT" is the design.)  A block is a run of a decoded RAM
;  page's instructions in host code, keyed by the page (R4K_PG_BLK), entered only at a fetch
;  (k_fetch: after a taken branch, an exception, ERET, a page's end, a block's end) and only
;  outside a delay slot.  What the interpreter can't do as fast - devices, exceptions, the
;  instructions a block doesn't translate - leaves the block at an exact instruction boundary
;  (r15, r13, rbx and r12 as the interpreter would have them) and the interpreter runs it.
;
;  Unlike the R3000's, a block never runs past the check limit: it starts with "if r15 + n >
;  r14, run the first instruction on the interpreter", n its instruction count.  So the timer
;  (Count = Compare, section 6), a run's end and every other check fall where they would without
;  the JIT, and the test images (section 13) give the same cycles, instret and state with it on.
;
;  A store to a word a block was made from kills its page's blocks (R4K_PG_COVER; the stores'
;  code[] test, and r4k_written); the block running finishes as it was made, like an I-cache.
;  When the JIT's memory is full, every decoded page and block is dropped (k_flush_pages).

; ════════════════════════════════════════════════════════════════════════════════════════════════
;  15. HOST THREADS (2026-12-17)
; ════════════════════════════════════════════════════════════════════════════════════════════════
;
;  A context's CPUs may run at once, each on a host thread of its own (r4k_threads; the IP19's
;  -M).  Guest RAM is host memory every thread reads and writes in place; the host is x86, whose
;  only reordering is a load passing an earlier store (TSO).  The CPUs share the context: the
;  decoded pages, code[], the JIT's memory and its tables.  The rules (docs/cpu-threads.md has them for
;  the whole machine):
;
;  - Under the context's spin lock (r4k_ctx_t.lock): decoding a page, making a block, decoding a
;    stale word again, a page's blocks dying, a direct call's link, DMA's marks.  The first three
;    look again once they hold it (another CPU may have done it).
;  - Stores take no lock: a store writes RAM, then reads code[], then marks the word's record
;    stale (a byte store; a record is read as one qword).  A page being decoded is published
;    (pages[], code[]), fenced, then its words compared with RAM (R4K_PG_RAW): one written
;    meanwhile is marked stale.  A block is published (cover bits, then its table entry),
;    fenced, and its records looked at again: one gone stale kills the page's blocks.  A stale
;    word decoded again is written, fenced and read again: changed, it is stale again.  That
;    happens under the lock, and after the blocks made from the word have died (2026-12-19), so a
;    mark stays while a block is being made, and no block outlives the word it was made from.  DMA's
;    marks fence first.  A store whose read of code[] passes its own write while another CPU
;    decodes or compiles that word is not caught: only code written and run at that moment,
;    unsynchronised, on two CPUs meets it (INFERRED: IRIX doesn't).
;  - Store keys (the translation cache's wkey) are a CPU's own, and let its stores skip code[].
;    A page decoded bumps gen; each CPU's r4k_sync takes away its keys for decoded pages before
;    its next run.  A key that one CPU had before another decoded the page lets it store there
;    unmarked until then: within a run, into a page another CPU has just begun to run (the same
;    INFERRED: a page is written as data or run as code, not both at once).
;  - Nothing frees what a running CPU may use: a full arena or JIT memory sets flush_req (the
;    fetch runs its word from the scratch record; the block's pc gets kj_interp), and the system
;    flushes (r4k_flush) between runs, with every CPU's thread outside r4k_run.  A page dropped
;    as data (k_page_drop) keeps its memory till then; pgen tells the other CPUs to forget their
;    windows and slots on it.
;  - Code is patched only by single aligned stores another CPU sees whole: a dying block's entry
;    (8 bytes; every block's first instruction is 6 bytes or more, so the jump covers it
;    exactly), a chained end's jump (CHAIN: its rel32 inside an aligned quadword), a direct
;    call's link (CALLD: its jump's rel32, then the records it compares - an aligned quadword of
;    data - linked once).  Those forms cost NOPs that run, three prefixes at a soft block's
;    entry and a direct call's records read as data from its own code, so with one thread the
;    blocks are made without them (2026-12-18, r4kjit.asm KJ_MT), and r4k_threads turning
;    threads on follows a flush.
;  - A store writes its own bytes and no others: SWL, SWR, SDL and SDR with a byte mask (AVX-512 BW),
;    or without AVX-512 a byte at a time (hostcpu.inc V3_LANES).  Until 2026-12-19 they read the
;    word, changed it and wrote it back, and a byte of it that another CPU stored meanwhile was
;    lost.
;  - SC / SCD compare and exchange with LL's value (ll_val; section 9).  A word that was changed and
;    changed back in between isn't noticed, as the R4000's link would.  Only code that reads
;    another word between LL and SC (a list's head, then what it points to) could tell: none of
;    the 1,034 pairs in IRIX 6.5.22's kernel does, nor of the 304 in its libc, libpthread and
;    libmp (2026-12-19).  SYNC is mfence.
;  - Each CPU counts its exits in an array of its own (exitop): one line every thread wrote
;    would go back and forth between them.

%endif ; R4K_INC
