;
; ██████╗ ██████╗ ██╗  ██╗    r3k.inc
; ██╔══██╗╚════██╗██║ ██╔╝
; ██████╔╝ █████╔╝█████╔╝     MIPS R3000 (R3000A) execution model - shared definitions
; ██╔══██╗ ╚═══██╗██╔═██╗
; ██║  ██║██████╔╝██║  ██╗    This file is the *specification* of the R3000 model as much as it is a
; ╚═╝  ╚═╝╚═════╝ ╚═╝  ╚═╝    header.  The model (r3k/r3k.asm) and the Python reference
;                             model (test/gen/refmodel.py) implement exactly what is written
;                             here.  If you change the timing model, change it here first.
;
; ════════════════════════════════════════════════════════════════════════════════════════════════
;  CONTENTS
; ════════════════════════════════════════════════════════════════════════════════════════════════
;
;   1. Scope - what is and is not modeled
;   2. Memory representation (byte order)
;   3. The pipeline and the per-cycle algorithm
;   4. Stalls and the timing model
;   5. Exceptions
;   6. COP0 write/read timing
;   7. Predecoded instruction format
;   8. Constants: segments, vectors, COP0 fields, exception codes
;   9. Operation ids (predecode handler indices)
;  10. Pipeline latch encodings
;  11. The CPU state structure (r3k_t)
;  12. Module API (Win64 ABI) and the system bus contract
;  13. COP1: the R3010 floating point accelerator
;  14. The fast core (host only): no pipeline, no caches, one cycle per instruction
;
; ════════════════════════════════════════════════════════════════════════════════════════════════
;  1. SCOPE
; ════════════════════════════════════════════════════════════════════════════════════════════════
;
;  Modeled:
;    - The full MIPS-I integer instruction set as implemented by the R2000/R3000/R3000A, big-endian
;      only (every SGI MIPS-I system runs big-endian).
;    - The 5 stage pipeline (IF RD ALU MEM WB), including the architecturally visible load delay
;      slot behaviour (the instruction in the delay slot sees the *old* register value), the
;      branch delay slot, the LWL/LWR internal bypass, and the write-after-write ordering of a load
;      and the instruction in its delay slot that writes the same register.
;    - Precise exceptions: Int, Mod, TLBL, TLBS, AdEL, AdES, IBE, DBE, Sys, Bp, RI, CpU, Ov, with
;      the UTLB refill vector, BEV, the KU/IE three-level stack, BD, CE, EPC, BadVAddr, Context.
;    - COP0: Index, Random, EntryLo, Context, BadVAddr, EntryHi, Status, Cause, EPC, PRId,
;      TLBR/TLBWI/TLBWR/TLBP/RFE, BC0F/BC0T (CpCond0 input pin).
;    - The 64 entry fully associative TLB and the 2 entry instruction micro-TLB (a micro-TLB miss
;      costs exactly one stall cycle, as documented for the R3000A execution core in the IDT
;      R3051 Hardware User's Manual, chapter 6 "Micro-TLB Fill Stalls").
;    - The Random register (63 down to 8, decremented on *every* cycle, run or stall).
;    - Direct mapped, physically indexed, physically tagged, external I-cache and D-cache with
;      one-word lines and a 20 bit tag (pa[31:12]) regardless of cache size, block refill of a
;      configurable number of words, write-through with write-allocate for full word stores,
;      partial word stores either invalidating the line or read-modify-writing it (a build
;      option, section 4), cache isolation (IsC) and swapping (SwC, below).
;    - A 4 deep write buffer (the R3020s) as a pure timing model.
;    - The integer multiply/divide unit with its HI/LO interlock.
;    - Interrupts: 6 external pins + 2 software bits, IEc and the IM mask.
;    - COP1: the R3010 floating point accelerator, part of the pipeline (section 13).
;    - COP2 and COP3 as *absent* coprocessors: MFCz/CFCz return 0, MTCz/CTCz/COPz do nothing,
;      BCzF/BCzT test the CpCond z input pin (0 by default), LWCz/SWCz do nothing at all.  When
;      CUz is clear every COPz instruction raises CpU, as it must.
;
;  Not modeled:
;    - Multiprocessor bus snooping / MP stall / MP invalidate pins, tag parity, the
;      reverse-endian (RE) bit, little-endian mode, and the "TLB shutdown" disabling the TLB
;      (TS is set on a multiple match of entries that differ, the lowest numbered match is
;      used).  Identical entries (the same EntryHi and EntryLo) leave TS alone: IRIX 5.3 makes
;      such pairs in normal running, which a real machine evidently survives
;      (docs/irix-tlb.md "Two identical entries for one page").
;
; ════════════════════════════════════════════════════════════════════════════════════════════════
;  2. MEMORY REPRESENTATION
; ════════════════════════════════════════════════════════════════════════════════════════════════
;
;  The guest is big-endian, the host is little-endian.  All guest memory (system RAM handed to the
;  core, cache data arrays, bus transfer buffers) is stored as an array of *host-native 32-bit
;  words*: the guest word at physical address pa (pa aligned to 4) is the host dword at byte
;  offset pa, holding the same 32-bit *value* the guest sees.  No byte swapping is needed for word
;  accesses, which are by far the most common.  The guest byte at address a lives in host byte
;  (a ^ 3), the guest halfword at address a (a even) lives in host word (a ^ 2).
;
;      guest bytes at pa..pa+3:   B0 B1 B2 B3          (B0 is the most significant byte)
;      host memory at pa..pa+3:   B3 B2 B1 B0          (dword value = B0B1B2B3 = guest value)
;
;  Anything that moves bytes in or out of guest memory (DMA engines, image loaders) must apply the
;  same swizzle.  Byte enables (be) everywhere in this code are expressed in *host* byte lanes:
;  bit i of be selects bits [8i+7:8i] of the host dword, i.e. guest byte (3 - i).
;
; ════════════════════════════════════════════════════════════════════════════════════════════════
;  3. THE PIPELINE AND THE PER-CYCLE ALGORITHM
; ════════════════════════════════════════════════════════════════════════════════════════════════
;
;  The R3000 has five stages.  Each cycle is split into two phases (φ1, φ2):
;
;      IF   φ1 I-TLB (micro-TLB) translation of the fetch address       φ2 I-cache index driven
;      RD   φ1 I-cache data + tag return, tag check                     φ2 decode, register read
;      ALU  φ1 ALU operation / branch decision / data address           φ2 D-TLB translation
;      MEM  φ1 D-cache index driven                                     φ2 D-cache data, tag check
;      WB   φ1 register file write                                      φ2 -
;
;  The register file is written in φ1 and read in φ2, so WB never conflicts with RD.  ALU results
;  are bypassed to the following two instructions.  Load data is not available until the end of
;  MEM, so the instruction immediately following a load (the load delay slot) sees the *old*
;  value; there is no interlock.  The branch decision is made in ALU φ1 and redirects the fetch
;  in the same cycle (IF φ2), so exactly one delay slot instruction (the one in RD) is executed.
;
;  The model keeps one latch per stage boundary.  The state at the *start* of a cycle is:
;
;      L_rd   the instruction fetched in the previous cycle  (rd_*  fields)
;      L_alu  the instruction decoded in the previous cycle  (alu_* fields)
;      L_mem  the instruction executed in the previous cycle (mem_* fields)
;      L_wb   the pending GPR/COP0/FGR write produced by the previous cycle's MEM (wb_* fields)
;      fetch_pc  the address IF fetches this cycle unless ALU redirects it
;
;  and a cycle is processed oldest stage first, which lets every latch be updated in place:
;
;      1. WB   commit L_wb  (load data → GPR, or MTC0 value → COP0)
;      2. MEM  consume L_mem → produce L_wb       (D-cache, write buffer, bus)
;      3. ALU  consume L_alu → produce L_mem      (execute; branch → fetch_pc; exceptions)
;      4. RD   consume L_rd  → produce L_alu      (I-cache tag check, predecoded instruction)
;      5. IF   fetch_pc      → produce L_rd       (translate, choose the I-cache entry)
;      6. now += 1
;
;  "Early write" register model.  The ALU stage writes its result *directly* into the register
;  file (regs[]).  Because every ALU result is bypassed to the following instructions anyway this
;  is indistinguishable from the real bypass network, and it makes operand fetch a plain load.
;  Load data is held in L_wb and committed at step 1 of the *next* cycle, so the instruction in
;  the load delay slot (which executes at step 3 of the cycle in which the load is at step 2)
;  sees the old value, and the instruction after it sees the new one, exactly like the hardware.
;
;  The one thing the early write could get wrong is the write-after-write order of a load and an
;  instruction in its delay slot that writes the same register:
;
;      lw    r2, 0(r4)       ; WB in cycle c+1
;      addiu r2, r0, 1       ; WB in cycle c+2  → hardware result r2 = 1
;
;  The addiu early-writes r2 in cycle c, the load would commit in cycle c+1 and win.  So L_mem
;  records which register its instruction early-wrote ("mem_early", 32 = none) and the WB commit
;  of step 1 is *skipped* when wb_reg == mem_early (at step 1 of cycle c+1, L_mem holds precisely
;  the instruction that was in the load delay slot).
;
;  LWL/LWR and partial loads merge or extend at step 2 (MEM) against the *current* register
;  value.  At that moment the register already holds the result of any load that was one
;  instruction earlier (it was committed at step 1 of this cycle) and does *not* yet hold the
;  early write of the following instruction (step 3 hasn't run).  That is exactly the R3000's
;  documented LWL/LWR bypass ("no NOP is needed between an immediately preceding load
;  instruction which specifies register rt as a destination and a subsequent LWL/LWR"), and the
;  skip rule above keeps the merge result from overwriting a younger write.
;
;  Because MEM (step 2) runs before ALU (step 3), an exception raised in MEM (DBE) can nullify
;  the following instruction before it has executed: no undo log is ever needed.
;
;  Register 0.  Predecode maps a destination of r0 to the sink slot regs[32], so writes need no
;  test and regs[0] is always 0.
;
; ════════════════════════════════════════════════════════════════════════════════════════════════
;  4. STALLS AND THE TIMING MODEL
; ════════════════════════════════════════════════════════════════════════════════════════════════
;
;  A cycle in which the pipeline advances is a run cycle, a cycle in which it doesn't is a stall
;  cycle.  On the R3000 a stall freezes the pipeline and the final stall cycle ("fixup") re-runs
;  the work of the run cycle that stalled.  The model therefore services a stall *in place*: when
;  a stage discovers a stall condition it adds the stall length S to `now` and then completes its
;  work as if nothing happened.  The run cycle completes S cycles late; nothing else changes.
;  Time-dependent state (Random, the multiply/divide unit, the write buffer) is kept as
;  timestamps, so skipping S cycles costs nothing.  Stall lengths:
;
;    Micro-TLB miss (IF, mapped fetch, the page is not in the 2 entry micro-TLB):
;        S = 1                      (the micro-TLB is refilled from the TLB; LRU replacement)
;
;    I-cache miss (RD, cached fetch, tag mismatch), instruction streaming off (istream = 0):
;        S = W + rd_lat + (irefill - 1) * rd_word
;        The aligned irefill-word block containing the fetch is read and written to the I-cache.
;
;    I-cache miss with instruction streaming on (istream = 1): see "Instruction streaming" below.
;
;    Uncached fetch (RD):
;        S = W + rd_lat
;
;    D-cache load miss (MEM):
;        S = W + rd_lat + (drefill - 1) * rd_word
;
;    Uncached load (MEM):
;        S = W + rd_lat
;
;      where W = max(0, wbuf_last - now) is the time needed for the write buffer to drain;
;      reads are never allowed to pass buffered writes.  The bus may add latency (the
;      bus_read callback returns extra cycles), which is added to S.
;
;    Swapped caches (Status.SwC = 1).  The two cache RAMs exchange roles, for every access,
;    isolated or not:
;      - a cached instruction fetch uses the D-cache RAM as the instruction cache: tag check,
;        and on a miss irefill words are refilled into the D-cache RAM
;            S = W + rd_lat + (irefill - 1) * rd_word        (no instruction streaming)
;      - a cached data access uses the I-cache RAM: loads refill drefill words into it on a
;        miss (the D-cache miss formula), SW write-allocates into it, partial stores invalidate
;        or read-modify-write it (R3K_PSTORE, as below)
;      - uncached fetches and accesses are unaffected; isolation (IsC) still applies to the
;        data side, which is now the I-cache RAM
;    A swapped access is a stop event for an active instruction stream (whose pending words
;    live in the I-cache RAM): the stream completes first.
;
;    Status.CM (cache miss) is the tag compare of the *last D-cache load*, isolated or not
;    (Ty, 2026-10-26): every load that looks at a D-cache tag - an isolated load, or a cached
;    one - sets CM to 1 if the entry's tag didn't match the address, 0 if it did.  "The entry"
;    is in the I-cache RAM when SwC = 1.  Uncached loads without IsC and all stores leave it
;    alone; so do instruction fetches.  The R3000 manuals only describe the isolated load (and
;    some give the polarity the other way round); two SGI programs written for the hardware
;    need the rest: the Power Series PROM's cache test (0xbfc14764: an isolated SW retags a
;    line, then a non-isolated LW must leave CM set) and IRIX 5.3 ide's D-cache function test
;    (0xb0057628: with IsC clear, a hit must leave CM clear and a miss must set it).
;    MTC0 writes CM like the rest of R3K_STATUS_WMASK.
;
;    IsC isolates every reference, cached or not: no load or store reaches memory.  An uncached
;    load reads the cache like a cached one (and sets CM by its tag compare).  An uncached store
;    writes nothing at all - not memory, and not the cache, which only cacheable stores write.
;    (Ty, 2026-10-25.  The Power Series PROM's cache test at 0xbfc14944 keeps its locals in an
;    uncached stack while isolated and only survives this way.)
;
;    Cache parity (Ty, 2026-10-26: implement as proposed).  Parity is kept as one flag per cache
;    entry, not as parity bits: R3K_TAG_PBAD in the entry's tag (section 10), which makes the
;    entry match no expected tag, so only the slow paths ever see it.
;      - Status.PZ = 1: every word a store writes into a cache (SW write-allocate, the
;        read-modify-write merge, isolated SW, SW into the I-cache RAM when swapped) is written
;        with its parity bits forced to 0.  Parity is odd, so the word is flagged bad if any of
;        its bytes has an even number of 1 bits (0x00, 0x03, 0xFF ...).  Refills always write
;        good parity (PZ is not applied to them: a GUESS that keeps an instruction refill from
;        failing on itself).  Tag parity is not modelled.
;      - Reading a flagged word sets Status.PE.  A cached load or an instruction fetch then
;        treats it as a miss: CM = 1 for the load, and the line is refilled from memory.  An
;        isolated load returns the cache's word, with CM = the tag compare ignoring the flag.
;        No exception.  A flagged entry that a load or fetch doesn't use (its tag doesn't match)
;        sets nothing.
;      - PE is write-1-to-clear: MTC0 Status with PE = 1 clears it, PE = 0 leaves it.  Nothing
;        else clears or sets it (reset leaves it as it was).
;    All of this is inferred from IRIX 5.3 ide's cache function tests (0xb00577f4 D-cache,
;    0xb005a66c I-cache through SwC): with PZ set they SW 0xFFFFFFFF, load it back and require PE,
;    which needs both odd parity and parity checked while PZ is set; they then write Status with
;    PE = 1 as cleanup.  Their other cache tests require PE to stay clear without PZ.  The R3000
;    manuals' wording for PZ ("not checked") disagrees; refill-on-error is how they describe a
;    parity error, from memory, and unverified.
;
;    Partial word store (SB, SH, SWL, SWR) to a cached address, not isolated (MEM): one of two
;    behaviours, chosen when the core is assembled (R3K_PSTORE, below):
;
;      invalidate (default; Power Series)
;        S = 0                      the store writes the cache line with an invalid tag, whatever
;                                   the line held, in the same cycle a full word store writes it.
;                                   The next load of that word misses and refills from memory.
;                                   The Power Series boards depend on this for their bus protocol.
;
;      read-modify-write (nasm -dR3K_PSTORE_RMW; Personal IRIS, Indigo)
;        S = 1                      the store takes 2 cycles in MEM: the cache word is read and,
;                                   on a tag hit, the bytes are merged into it (it stays valid);
;                                   on a tag miss the line is invalidated.
;
;    Either way the write goes through the write buffer to memory, and an *isolated* partial
;    store always invalidates (the cache flush idiom), with no stall.
;
;    Write buffer full (MEM, any store that goes to the bus, i.e. not isolated):
;        S = max(0, wbuf_done[oldest of the last 4] - now)
;
;    HI/LO interlock (ALU, MFHI/MFLO while the multiply/divide unit is busy):
;        S = max(0, md_ready - now)
;        MULT/MULTU at ALU in cycle c sets md_ready = c + R3K_MULT_CYCLES (12),
;        DIV/DIVU sets md_ready = c + R3K_DIV_CYCLES (35).
;
;  Write buffer drain.  A store at MEM in cycle `now` occupies the bus from
;  start = max(now, wbuf_last) to done = start + wr_lat.  Guest memory is updated (and the
;  bus_write callback runs) immediately; `done` is passed to the callback so a device can act on
;  the exact cycle.  The 4 most recent `done` times are kept in a ring; if the one 4 pushes ago is
;  still in the future the buffer is full.
;
;  Instruction streaming
;  ─────────────────────
;
;  The R3000 executes the instructions of an I-cache refill block as they arrive (IDT R3051
;  manual, chapter 3 "Instruction Streaming" and chapter 7 figures 7.6/7.7):
;
;    - the block is read from word 0; with W, rd_lat, rd_word and the bus's extra latency x as
;      above, word i of the block is available to the core at
;            A[i] = now + W + rd_lat + x + i * rd_word        (now = the cycle of the miss)
;    - the missed instruction (word m) executes as soon as it arrives: the miss stalls
;            S = A[m] - now                                   ("refill" cycles, then the fixup)
;      With m = irefill - 1 this is exactly the non-streaming stall.
;    - then the core *streams*: each following word of the block executes when it arrives.  An
;      instruction fetched sequentially from word j > m whose word hasn't arrived yet stalls RD
;      until A[j] (a "stream" cycle that carries no instruction).
;    - the stream lasts while now < E = A[irefill - 1], the arrival of the last word.  Reaching
;      the end of the block ends it.  So does any *stop event* before E:
;          a fetch that is not the next sequential word (a taken branch or jump, an exception
;          vector), a D-cache miss, an uncached load, a partial word store (read-modify-write
;          variant only: the invalidating one doesn't stall), a write buffer full stall, an
;          HI/LO interlock stall, a micro-TLB miss, an R3010 interlock stall.
;      On a stop event at time t the core first refills the rest of the block (stall E - t),
;      then the event proceeds normally, with its own stall starting at E.
;
;  The words that haven't arrived are written into the I-cache at the miss with a *pending* tag
;  ((pa & 0xFFFFF000) | 5, never equal to an expected tag), so the fast RD path needs no
;  change: RD's slow path recognises a pending tag, waits for A[j], and validates the entry.
;  The fetch window is kept invalid during the stream so IF's slow path sees every fetch and
;  can tell sequential ones from stop events.
;
;  Several stall conditions can occur in one run cycle; they are serviced in stage order (MEM,
;  ALU, RD, IF), each one seeing the time already consumed by the previous ones.  The R3000A
;  documents a different service *priority* (micro-TLB/partial store, D-miss/write busy, I-miss,
;  MD busy); the only observable difference is in how much of an MD wait is hidden behind a
;  coincident cache miss.  This is a deliberate simplification.
;
; ════════════════════════════════════════════════════════════════════════════════════════════════
;  5. EXCEPTIONS
; ════════════════════════════════════════════════════════════════════════════════════════════════
;
;  Every exception except DBE is *taken in the ALU stage* of the faulting instruction, in program
;  order.  Fetch exceptions (AdEL on the fetch address, TLBL/UTLB on a fetch, IBE) and decode
;  exceptions (RI, Sys, Bp, CpU) travel down the pipe with the instruction (as a special
;  predecoded operation) and are raised when it reaches ALU; ALU exceptions (Ov, AdEL/AdES,
;  TLBL/TLBS/Mod on a data address) are raised there too.  Interrupts are sampled at step 3:
;  if (Status.IEc && (Cause.IP & Status.IM)) and L_alu holds an instruction (not a bubble), the
;  instruction in ALU takes an Int exception instead of executing - unless it has an exception
;  of its own.  Int is the lowest priority exception: an instruction in ALU that would raise any
;  of the exceptions above (its fetch fault, RI/Sys/Bp/CpU, Ov, AdEL/AdES, TLBL/TLBS/Mod)
;  executes and takes that one, and the interrupt stays pending in Cause.IP until IEc is set
;  again.  ("On an interrupt, the last instruction to be completed ... will be the one which
;  has just finished its MEM stage ... The EPC target will be the one which has just finished
;  its ALU stage": the EPC target is an instruction that would otherwise go on to complete.
;  Ty, 2026-10-26, from the R3000 documentation.  The IRIX 5.3 kernel depends on it for fetch
;  faults: on an interrupt out of user mode intrnorm reads the instruction at EPC.  Tests:
;  fetch_int.s, epc_fetch.s.)  The models check this without side effects in the interrupt's
;  cold path (r3k %$int and r3k_dx_fault, refmodel own_exc); a pending R3010 trap (FpInt) is
;  itself an interrupt and doesn't count.
;
;  DBE (bus error on a data read) is raised at MEM (step 2) for the load in MEM.
;
;  Taking an exception in cycle c:
;    - the faulting instruction and every younger one (L_alu if the fault is in MEM, L_rd) become
;      bubbles; older instructions (L_mem, L_wb) complete normally;
;    - EPC = pc of the faulting instruction, or pc - 4 with Cause.BD = 1 if it is in a delay slot
;      (an instruction is in a delay slot when the instruction before it was any branch or jump,
;      taken or not);
;    - Cause.ExcCode, Cause.CE (CpU only; otherwise CE is left unchanged), BadVAddr (address
;      and TLB exceptions), Context.BadVPN and EntryHi.VPN (TLB exceptions) are written;
;    - Status[5:0] = (Status[5:0] << 2) & 0x3c  (push the KU/IE stack, enter kernel mode with
;      interrupts disabled);
;    - fetch_pc = the vector, fetched by IF in the *same* cycle c (just like a branch redirect):
;
;            BEV=0                 BEV=1
;      UTLB  0x80000000            0xBFC00100     TLB miss on a kuseg address (fetch or data)
;      other 0x80000080            0xBFC00180
;      reset 0xBFC00000
;
;  After a fetch faults, IF delivers bubbles until the exception is taken (no further fetches,
;  hence no further micro-TLB refills or cache refills on the wrong path).
;
; ════════════════════════════════════════════════════════════════════════════════════════════════
;  6. COP0 TIMING
; ════════════════════════════════════════════════════════════════════════════════════════════════
;
;    MTC0   travels down the pipe like a load and is committed at WB (step 1) two cycles after
;           its ALU stage.  An MTC0 at ALU in cycle c is visible to everything from step 1 of
;           cycle c+2: one instruction must separate it from a dependent TLBWI/TLBWR/MFC0, the
;           classic CP0 hazard.
;           An exception taken at ALU by the very next instruction (cycle c+1) still comes after
;           the MTC0: the MTC0 commits first, then the exception writes Cause/EPC and pushes the
;           KU/IE stack of the Status it left.  For an interrupt, the request is checked again
;           after that commit: if the new Status (or Cause) masks it, no exception is taken and
;           the instruction executes.  (Ty, 2026-10-26.  The IRIX 5.3 kernel's splockspl raises
;           the priority with MTC0 Status in the delay slot of a JR; an interrupt at the next
;           instruction must not leave the handler running with the old IEc.  Test:
;           mtc0_exc.s.)
;    MFC0   reads the COP0 register at ALU but, like a load, writes rt at WB: the instruction
;           immediately after an MFCz/CFCz sees the old value of rt (the MIPS-I coprocessor move
;           delay slot).  The WB skip rule of section 3 applies to it exactly as to loads.
;    RFE    takes effect at ALU (so `jr k0; rfe` returns to user mode for the jump target).
;    TLBR, TLBWI, TLBWR, TLBP  take effect at ALU.
;    Random is a function of time: Random = 63 - ((now - random_epoch) mod 56).
;
; ════════════════════════════════════════════════════════════════════════════════════════════════
;  7. PREDECODED INSTRUCTION FORMAT (8 bytes, "pre")
; ════════════════════════════════════════════════════════════════════════════════════════════════
;
;  Instructions are decoded once, when they are written into the I-cache (refill or isolated
;  store), and the I-cache keeps the decoded form next to the raw word.  Uncached fetches are
;  decoded on the fly.
;
;      byte 0   op    operation id (R3K_OP_*), the handler index
;      byte 1   rs    source register index (0-31), 0 when unused
;      byte 2   rt    second source register index (0-31), 0 when unused
;      byte 3   dst   destination register index (1-31), 32 (the sink) when none or r0
;      dword 1  imm   operation specific, already extended/shifted:
;                       ADDI/ADDIU/SLTI/SLTIU/loads/stores   sign extended 16-bit
;                       ANDI/ORI/XORI                         zero extended 16-bit
;                       LUI                                   imm16 << 16
;                       SLL/SRL/SRA                           sa
;                       branches                              sign_extend(offset) << 2
;                       J/JAL                                 target << 2  (28 bits)
;                       MFC0/MTC0/MFCz/MTCz                   rd (coprocessor register number)
;                       MFC1/CFC1/MTC1/CTC1                   fs (FGR / FCR number); MFC1/CFC1
;                                                             dst = rt, MTC1/CTC1 rt = rt
;                       LWC1/SWC1                             like stores: rs = base, rt = ft
;                       FPU (R3010 operation)                 fop | cond << 8 | fd << 16, with
;                                                             rs = fs, rt = ft (section 13)
;                       EXC_FETCH                             fetch exception, see R3K_FEXC_*
;
;  An I-cache entry is 16 bytes:  dword tag, dword data, qword pre.
;  A D-cache entry is 8 bytes:    dword tag, dword data.
;  tag = (pa & 0xFFFFF000) | 1 when valid, 0 when invalid.
;

%ifndef R3K_INC
%define R3K_INC 1

; ════════════════════════════════════════════════════════════════════════════════════════════════
;  8. CONSTANTS
; ════════════════════════════════════════════════════════════════════════════════════════════════

; Virtual address segments.  va[31:29] selects:
;   000-011  kuseg  mapped,   cached unless EntryLo.N   user + kernel
;   100      kseg0  unmapped, cached,     pa = va - 0x80000000
;   101      kseg1  unmapped, uncached,   pa = va - 0xA0000000
;   110-111  kseg2  mapped,   cached unless EntryLo.N   kernel only
R3K_KSEG0                 equ 0x80000000
R3K_KSEG1                 equ 0xA0000000
R3K_KSEG2                 equ 0xC0000000
R3K_UNMAPPED_PA_MASK      equ 0x1FFFFFFF

R3K_VEC_RESET             equ 0xBFC00000
R3K_VEC_UTLB              equ 0x80000000
R3K_VEC_GENERAL           equ 0x80000080
R3K_VEC_BEV_UTLB          equ 0xBFC00100
R3K_VEC_BEV_GENERAL       equ 0xBFC00180

R3K_PAGE_MASK             equ 0xFFFFF000

; Partial word store behaviour (section 4), fixed when the core is assembled:
;   R3K_PSTORE_INVAL  1   the store invalidates the cache line, no stall (Power Series)
;   R3K_PSTORE_RMW_MODE 2 2-cycle read-modify-write of the cache word (Personal IRIS, Indigo)
; Assemble every module of one emulator (the core *and* whatever includes this file to use
; it) with the same choice: nasm -dR3K_PSTORE_RMW for read-modify-write, nothing for the
; default.  R3K_PSTORE is the choice in effect.
R3K_PSTORE_INVAL          equ 1
R3K_PSTORE_RMW_MODE       equ 2
%ifdef R3K_PSTORE_RMW
R3K_PSTORE                equ R3K_PSTORE_RMW_MODE
%else
R3K_PSTORE                equ R3K_PSTORE_INVAL
%endif

; Default execution latencies of the multiply/divide unit (see section 4).
R3K_MULT_CYCLES           equ 12
R3K_DIV_CYCLES            equ 35

; COP0 register numbers.
R3K_C0_INDEX              equ 0
R3K_C0_RANDOM             equ 1
R3K_C0_ENTRYLO            equ 2
R3K_C0_CONTEXT            equ 4
R3K_C0_BADVADDR           equ 8
R3K_C0_ENTRYHI            equ 10
R3K_C0_STATUS             equ 12
R3K_C0_CAUSE              equ 13
R3K_C0_EPC                equ 14
R3K_C0_PRID               equ 15

; ┌─────────────────────────────────────────────────────────────────────────────┐
; │ Index (0)        P[31]  Index[13:8]                                         │
; │ Random (1)       Random[13:8], read only, 63..8                             │
; │ EntryLo (2)      PFN[31:12] N[11] D[10] V[9] G[8]                           │
; │ Context (4)      PTEBase[31:21] BadVPN[20:2] (BadVPN read only)             │
; │ BadVAddr (8)     read only                                                  │
; │ EntryHi (10)     VPN[31:12] ASID[11:6]                                      │
; │ Status (12)      CU[31:28] BEV[22] TS[21] PE[20] CM[19] PZ[18] SwC[17]      │
; │                  IsC[16] IM[15:8] KUo[5] IEo[4] KUp[3] IEp[2] KUc[1] IEc[0] │
; │ Cause (13)       BD[31] CE[29:28] IP[15:10] Sw[9:8] ExcCode[6:2]            │
; │ EPC (14)         read only                                                  │
; │ PRId (15)        Imp[15:8] Rev[7:0], read only                              │
; └─────────────────────────────────────────────────────────────────────────────┘
R3K_INDEX_P               equ 0x80000000
R3K_INDEX_WMASK           equ 0x00003F00
R3K_ENTRYLO_WMASK         equ 0xFFFFFF00
R3K_ENTRYLO_N             equ 0x00000800
R3K_ENTRYLO_D             equ 0x00000400
R3K_ENTRYLO_V             equ 0x00000200
R3K_ENTRYLO_G             equ 0x00000100
R3K_CONTEXT_WMASK         equ 0xFFE00000
R3K_CONTEXT_BADVPN        equ 0x001FFFFC
R3K_ENTRYHI_WMASK         equ 0xFFFFFFC0
R3K_ENTRYHI_ASID          equ 0x00000FC0
R3K_STATUS_WMASK          equ 0xF27FFF3F   ; CU, RE(25, stored only), BEV..IsC, IM, KU/IE stack
R3K_STATUS_IEC            equ 0x00000001
R3K_STATUS_KUC            equ 0x00000002
R3K_STATUS_KUIE           equ 0x0000003F
R3K_STATUS_IM             equ 0x0000FF00
R3K_STATUS_ISC            equ 0x00010000
R3K_STATUS_SWC            equ 0x00020000
R3K_STATUS_PZ             equ 0x00040000   ; cache parity bits written as 0 (section 4)
R3K_STATUS_CM             equ 0x00080000
R3K_STATUS_PE             equ 0x00100000   ; a cache parity error was seen; write 1 to clear
R3K_STATUS_TS             equ 0x00200000
R3K_STATUS_BEV            equ 0x00400000
R3K_STATUS_CU0            equ 0x10000000
R3K_STATUS_ISC_BIT        equ 16
R3K_STATUS_SWC_BIT        equ 17
R3K_STATUS_BEV_BIT        equ 22
R3K_STATUS_CU_BIT         equ 28
R3K_CAUSE_WMASK           equ 0x00000300   ; only the two software interrupt bits are writable
R3K_CAUSE_BD              equ 0x80000000
R3K_CAUSE_CE              equ 0x30000000
R3K_CAUSE_CE_BIT          equ 28
R3K_CAUSE_IP              equ 0x0000FF00   ; IP[7:2] (pins) + Sw[1:0], aligned with Status.IM
R3K_CAUSE_IP_PINS         equ 0x0000FC00
R3K_CAUSE_EXCCODE         equ 0x0000007C

R3K_RESET_STATUS          equ R3K_STATUS_BEV
R3K_DEFAULT_PRID          equ 0x00000230   ; Imp 2 (R3000), Rev 3.0 (R3000A)

; Cause.ExcCode values.
R3K_EXC_INT               equ 0
R3K_EXC_MOD               equ 1
R3K_EXC_TLBL              equ 2
R3K_EXC_TLBS              equ 3
R3K_EXC_ADEL              equ 4
R3K_EXC_ADES              equ 5
R3K_EXC_IBE               equ 6
R3K_EXC_DBE               equ 7
R3K_EXC_SYS               equ 8
R3K_EXC_BP                equ 9
R3K_EXC_RI                equ 10
R3K_EXC_CPU               equ 11
R3K_EXC_OV                equ 12

; Exception "kind" flags passed to the common exception entry together with the ExcCode.
;   bit 8   write BadVAddr
;   bit 9   write Context.BadVPN and EntryHi.VPN (TLB exceptions)
;   bit 10  use the UTLB vector (TLB miss on a kuseg address)
;   bits 13:12  CE (for CpU)
R3K_XK_BADVA              equ 0x0100
R3K_XK_TLB                equ 0x0200
R3K_XK_UTLB               equ 0x0400
R3K_XK_CE_SHIFT           equ 12

; Fetch exception descriptors stored in the imm field of an EXC_FETCH op.
R3K_FEXC_ADEL             equ (R3K_EXC_ADEL | R3K_XK_BADVA)
R3K_FEXC_TLBL             equ (R3K_EXC_TLBL | R3K_XK_BADVA | R3K_XK_TLB)
R3K_FEXC_UTLBL            equ (R3K_EXC_TLBL | R3K_XK_BADVA | R3K_XK_TLB | R3K_XK_UTLB)
R3K_FEXC_IBE              equ (R3K_EXC_IBE)

; ════════════════════════════════════════════════════════════════════════════════════════════════
;  9. OPERATION IDS
; ════════════════════════════════════════════════════════════════════════════════════════════════
;
;  Dense numbering, used to index the handler tables.  Values are part of the
;  predecoded format: the Python reference model uses the same numbers.

R3K_OP_BUBBLE     equ 0     ; no instruction (pipeline bubble)
R3K_OP_EXC_FETCH  equ 1     ; instruction whose fetch faulted; imm = R3K_FEXC_*
R3K_OP_RI         equ 2     ; reserved instruction
R3K_OP_SLL        equ 3
R3K_OP_SRL        equ 4
R3K_OP_SRA        equ 5
R3K_OP_SLLV       equ 6
R3K_OP_SRLV       equ 7
R3K_OP_SRAV       equ 8
R3K_OP_JR         equ 9
R3K_OP_JALR       equ 10
R3K_OP_SYSCALL    equ 11
R3K_OP_BREAK      equ 12
R3K_OP_MFHI       equ 13
R3K_OP_MTHI       equ 14
R3K_OP_MFLO       equ 15
R3K_OP_MTLO       equ 16
R3K_OP_MULT       equ 17
R3K_OP_MULTU      equ 18
R3K_OP_DIV        equ 19
R3K_OP_DIVU       equ 20
R3K_OP_ADD        equ 21
R3K_OP_ADDU       equ 22
R3K_OP_SUB        equ 23
R3K_OP_SUBU       equ 24
R3K_OP_AND        equ 25
R3K_OP_OR         equ 26
R3K_OP_XOR        equ 27
R3K_OP_NOR        equ 28
R3K_OP_SLT        equ 29
R3K_OP_SLTU       equ 30
R3K_OP_BLTZ       equ 31
R3K_OP_BGEZ       equ 32
R3K_OP_BLTZAL     equ 33
R3K_OP_BGEZAL     equ 34
R3K_OP_J          equ 35
R3K_OP_JAL        equ 36
R3K_OP_BEQ        equ 37
R3K_OP_BNE        equ 38
R3K_OP_BLEZ       equ 39
R3K_OP_BGTZ       equ 40
R3K_OP_ADDI       equ 41
R3K_OP_ADDIU      equ 42
R3K_OP_SLTI       equ 43
R3K_OP_SLTIU      equ 44
R3K_OP_ANDI       equ 45
R3K_OP_ORI        equ 46
R3K_OP_XORI       equ 47
R3K_OP_LUI        equ 48
R3K_OP_LB         equ 49
R3K_OP_LH         equ 50
R3K_OP_LWL        equ 51
R3K_OP_LW         equ 52
R3K_OP_LBU        equ 53
R3K_OP_LHU        equ 54
R3K_OP_LWR        equ 55
R3K_OP_SB         equ 56
R3K_OP_SH         equ 57
R3K_OP_SWL        equ 58
R3K_OP_SW         equ 59
R3K_OP_SWR        equ 60
R3K_OP_MFC0       equ 61
R3K_OP_MTC0       equ 62
R3K_OP_CFC0       equ 63    ; returns 0 (COP0 has no control registers)
R3K_OP_CTC0       equ 64    ; no effect
R3K_OP_BC0F       equ 65
R3K_OP_BC0T       equ 66
R3K_OP_TLBR       equ 67
R3K_OP_TLBWI      equ 68
R3K_OP_TLBWR      equ 69
R3K_OP_TLBP       equ 70
R3K_OP_RFE        equ 71
R3K_OP_COP0       equ 72    ; undefined COP0 function: no effect
R3K_OP_MFC1       equ 73    ; rt = FGR fs (delayed like a load), section 13
R3K_OP_MTC1       equ 74    ; FGR fs = rt (at WB)
R3K_OP_BC1F       equ 75    ; branch on the R3010 condition C
R3K_OP_BC1T       equ 76
R3K_OP_FPU        equ 77    ; an R3010 operation: rs = fs, rt = ft, dst = sink,
                            ; imm = fop | cond << 8 | fd << 16 (R3K_FOP_*, section 13)
R3K_OP_MFC2       equ 78
R3K_OP_MTC2       equ 79
R3K_OP_BC2F       equ 80
R3K_OP_BC2T       equ 81
R3K_OP_COP2       equ 82
R3K_OP_MFC3       equ 83
R3K_OP_MTC3       equ 84
R3K_OP_BC3F       equ 85
R3K_OP_BC3T       equ 86
R3K_OP_COP3       equ 87
R3K_OP_LWC1       equ 88
R3K_OP_LWC2       equ 89
R3K_OP_LWC3       equ 90
R3K_OP_SWC1       equ 91
R3K_OP_SWC2       equ 92
R3K_OP_SWC3       equ 93
R3K_OP_CFC1       equ 94    ; rt = FCR fs (delayed like a load)
R3K_OP_CTC1       equ 95    ; FCR fs = rt
R3K_OP_COUNT      equ 96

; FCR31 fields (section 13).  Cause, Enables and Flags hold the same exceptions in the same
; order: Cause >> 12, Enables >> 7 and Flags >> 2 all give  I 0x01 U 0x02 O 0x04 Z 0x08 V 0x10
; (and Cause E 0x20).  The model passes "an exception set" around in that 6-bit form.
R3K_FCR31_RM      equ 0x00000003
R3K_FCR31_FLAGS   equ 0x0000007C
R3K_FCR31_ENABLES equ 0x00000F80
R3K_FCR31_CAUSE   equ 0x0003F000
R3K_FCR31_C       equ 0x00800000
R3K_FCR31_WMASK   equ 0x0083FFFF    ; what CTC1 can write; the other bits read 0
R3K_FX_I          equ 0x01
R3K_FX_U          equ 0x02
R3K_FX_O          equ 0x04
R3K_FX_Z          equ 0x08
R3K_FX_V          equ 0x10
R3K_FX_E          equ 0x20
; mem_early of an R3010 operation that wrote FGR fd: 0x40 | fd, | 0x20 if it wrote a double.
; WB skips an LWC1/MTC1 commit to an FGR that operation wrote (the GPR rule, section 3).
R3K_EARLY_FGR     equ 0x40
R3K_EARLY_FGR_D   equ 0x20

; R3010 operations (the fop byte of an R3K_OP_FPU record).  0 = unimplemented (Cause.E).
; Double operand and result register numbers are already even.
R3K_FOP_UNIMPL    equ 0
R3K_FOP_ADD_S     equ 1
R3K_FOP_ADD_D     equ 2
R3K_FOP_SUB_S     equ 3
R3K_FOP_SUB_D     equ 4
R3K_FOP_MUL_S     equ 5
R3K_FOP_MUL_D     equ 6
R3K_FOP_DIV_S     equ 7
R3K_FOP_DIV_D     equ 8
R3K_FOP_ABS_S     equ 9
R3K_FOP_ABS_D     equ 10
R3K_FOP_MOV_S     equ 11
R3K_FOP_MOV_D     equ 12
R3K_FOP_NEG_S     equ 13
R3K_FOP_NEG_D     equ 14
R3K_FOP_CVT_S_D   equ 15
R3K_FOP_CVT_S_W   equ 16
R3K_FOP_CVT_D_S   equ 17
R3K_FOP_CVT_D_W   equ 18
R3K_FOP_CVT_W_S   equ 19
R3K_FOP_CVT_W_D   equ 20
R3K_FOP_C_S       equ 21
R3K_FOP_C_D       equ 22
R3K_FOP_COUNT     equ 23

R3K_REG_SINK      equ 32    ; destination index meaning "no register"

; ════════════════════════════════════════════════════════════════════════════════════════════════
;  10. PIPELINE LATCH ENCODINGS
; ════════════════════════════════════════════════════════════════════════════════════════════════
;
;  L_mem.op (mem_op), produced by ALU, consumed by MEM:
R3K_MEM_NONE      equ 0
R3K_MEM_LB        equ 1
R3K_MEM_LBU       equ 2
R3K_MEM_LH        equ 3
R3K_MEM_LHU       equ 4
R3K_MEM_LW        equ 5
R3K_MEM_LWL       equ 6
R3K_MEM_LWR       equ 7
R3K_MEM_SB        equ 8     ; first store op; ops >= R3K_MEM_SB are stores
R3K_MEM_SH        equ 9
R3K_MEM_SW        equ 10    ; the only full word store
R3K_MEM_SWL       equ 11
R3K_MEM_SWR       equ 12
R3K_MEM_MTC0      equ 13    ; not an access: carries an MTC0 value to WB
R3K_MEM_MFC       equ 14    ; not an access: carries an MFCz/CFCz result (mem_data) to WB
R3K_MEM_LWC1      equ 15    ; load word into FGR mem_dst (at WB)
R3K_MEM_MTC1      equ 16    ; not an access: carries an MTC1 value (mem_data) to FGR mem_dst
R3K_MEM_OPS       equ 17
;
;  L_mem.flags (mem_flags):
R3K_MEMF_UNCACHED equ 1     ; kseg1, or mapped with EntryLo.N
;
;  L_wb.kind (wb_kind):
R3K_WB_NONE       equ 0
R3K_WB_GPR        equ 1     ; regs[wb_reg] = wb_data unless wb_reg == mem_early
R3K_WB_COP0       equ 2     ; COP0 register wb_reg = wb_data (MTC0 commit)
R3K_WB_FPR        equ 3     ; FGR wb_reg = wb_data (LWC1, MTC1)
;
;  The "fake" I-cache entries used to feed bubbles and fetch exceptions through RD without a
;  branch: L_rd always points at an entry and holds the tag it expects.  Real entries hold 0 or
;  (pa & 0xFFFFF000) | 1, so the tags below never match a real entry by accident.
R3K_TAG_FAKE      equ 3     ; the expected tag of the fake entries (they hold this tag)
R3K_TAG_UNCACHED  equ 2     ; the expected tag of an uncached fetch: never matches → slow path
R3K_TAG_SWAPPED   equ 8     ; the expected tag of a cached fetch with SwC = 1: never matches →
                            ; slow path, which looks the instruction up in the D-cache RAM
;  A real entry whose data word was written with bad parity (Status.PZ, section 4) holds its tag
;  with R3K_TAG_PBAD added.  It then matches no expected tag, so every fast path misses and the
;  slow paths see the parity error.  (Bits 1-3 of a tag are taken by the forms above.)
R3K_TAG_PBAD      equ 0x10

; The data translation cache (r3k_t.dtlb): R3K_DTLB_N entries of R3K_DTLB_ESIZE bytes, each a
; key, VPN ^ PFN, the EntryLo and N.  A VPN has exactly one entry, which DTLB_SLOT picks from
; va[31:12] alone, so an EntryHi finds the same entry as any address in its page:
; ((va >> 12) ^ (va >> 22)) mod N.  Folding the high VPN bits in keeps apart pages that a plain
; va[21:12] would put together, such as the user stack (0x7fffd000) and the u-area (0xffffd000).
; Until 2026-11-11 it was 64 entries by va[17:12]: on the 3D load 3.2 million lookups a second
; missed only because two live pages shared an entry (docs/irix-tlb.md).  An empty entry's key:
; no key has bit 1 set.  A lookup that matched more than one TLB entry isn't cached: the core tests
; Status.TS for that, which is sticky, so once it is set nothing is.  (The fast core has a cache of its
; own: r4k.inc 11.)
R3K_DTLB_BITS     equ 10
R3K_DTLB_N        equ 1 << R3K_DTLB_BITS
R3K_DTLB_EMPTY    equ 2
R3K_DTLB_ESIZE    equ 16
R3K_DTLB_KEY      equ 0             ; (va & 0xFFFFF000) | dprobe, or R3K_DTLB_EMPTY
R3K_DTLB_XOR      equ 4             ; VPN ^ PFN, the low 12 bits 0: pa = va ^ this
R3K_DTLB_LO       equ 8             ; the matching TLB entry's EntryLo (D, for stores)
R3K_DTLB_UNC      equ 12            ; byte: EntryLo.N, as R3K_MEMF_UNCACHED
R3K_DTLB_IMASK    equ (R3K_DTLB_N - 1) * R3K_DTLB_ESIZE

; DTLB_SLOT dst32, va32, tmp32: dst = the byte offset in r3k_t.dtlb of the entry for va's page,
; keeping va:
;     rorx dst, va, 12 - 4
;     rorx tmp, va, 12 + R3K_DTLB_BITS - 4
;     xor dst, tmp
;     and dst, R3K_DTLB_IMASK
; r3k.asm defines it like that.  (Code from an included file makes NASM 3.02 crash writing -g debug
; information, so it can't live here.)  Only va[31:12] count.  rorx rotates rather than shifts, so the
; second term would pick up va[11:0] if R3K_DTLB_BITS were above 10 (checked below).
%if 12 + 2 * R3K_DTLB_BITS > 32
  %error "DTLB_SLOT: R3K_DTLB_BITS above 10 lets va[11:0] reach the index"
%endif

; The write grant table (r3k_t.wg, section 12): 256 lines of 16 bytes, entries of 16 bytes, so
; the entry of pa is at offset pa & 0xFF0.
R3K_WG_N          equ 256
R3K_WG_BYTES      equ 16
R3K_WG_INDEX      equ (R3K_WG_N - 1) << 4

; ════════════════════════════════════════════════════════════════════════════════════════════════
;  11. CPU STATE  (r3k_t)
; ════════════════════════════════════════════════════════════════════════════════════════════════
;
;  One r3k_t per CPU, 64 byte aligned, allocated by the system.  The cache arrays are separate
;  allocations owned by the system and referenced by pointer (they are large and their size is a
;  property of the board, not of the CPU).

; In r3k.asm rbp points this far into it: the first 256 bytes are within reach of a one-byte
; displacement.  (Shorter, and faster: with it and the shared ends of the handlers the accurate core
; takes 0.946 of the time it took, MEASURED 2026-12-29, 1.2 billion cycles of the 4D/480's PROM.)
R3K_MID equ 128

struc r3k_t
  ; ── cache line 0: the run loop's hot control state ──────────────────────────────────────────
  .now:            resq 1      ; current cycle (r15 inside the run loop), 0 at reset
  .end:            resq 1      ; the run loop stops at the end of the cycle where now reaches end
  .fetch_pc:       resd 1      ; address IF fetches next (r13d inside the run loop)
  ; IF fast path ("fetch window").  If (pc & if_page_mask) == if_page_va the fetch needs no
  ; translation: pa = pc ^ if_page_xor and the expected I-cache tag is
  ; (pa & 0xFFFFF000) | if_page_tagor.  The window is a whole segment for kseg0/kseg1 and one
  ; page (the micro-TLB entry in use) for mapped fetches.  if_page_va = 1 (never equal to a
  ; masked address) forces the slow path; it is invalidated by every change of KUc, SwC, ASID,
  ; the TLB, and after every exception.
  .if_page_va:     resd 1
  .if_page_mask:   resd 1      ; 0xE0000000 (unmapped segment) or 0xFFFFF000 (mapped page)
  .if_page_xor:    resd 1
  .if_page_tagor:  resd 1      ; 1 = cached fetch, 2 = uncached (R3K_TAG_UNCACHED form),
                               ; 8 = cached with the caches swapped (R3K_TAG_SWAPPED)
  .icache_mask:    resd 1      ; (I-cache bytes of data - 1) & ~3: (pa & mask) * 4 = entry offset
  .icache:         resq 1      ; I-cache entries (16 bytes each)
  .dcache:         resq 1      ; D-cache entries (8 bytes each)
  .dcache_mask:    resd 1      ; (D-cache bytes of data - 1) & ~3: (pa & mask) * 2 = entry offset
  .int_req:        resb 1      ; 1 when IEc && (Cause.IP & Status.IM), sampled at ALU
  .if_blocked:     resb 1      ; 1 after a fetch faulted: IF delivers bubbles until an exception
                   resb 2
                   alignb 64
  ; Data address classification by va[31:29], for the current KUc (recomputed with it):
  ;   0 = unmapped cached (kseg0), 1 = unmapped uncached (kseg1), 2 = mapped, 3 = address error.
  ; Values 0 and 1 are also the L_mem flags (R3K_MEMF_UNCACHED) for unmapped accesses.
  .dseg_kind:      resb 8
  ; Fused loop (r3k_run, host only): sequential fetches step L_rd's I-cache entry pointer
  ; until it reaches this one - the entry after the last of the page (or of the I-cache).
  .f_limit:        resq 1
  ; The data translation cache's probe bits (host only): (EntryHi & ASID) | KUc (bit 0), kept
  ; with EntryHi and Status.  A mapped access's key is (va & 0xFFFFF000) | dprobe.
  .dprobe:         resd 1
                   resd 1
  ; ── L_rd ────────────────────────────────────────────────────────────────────────────────────
  ; rd_bd follows rd_pc, so that IF writes pc with bd = 0 as one qword (bd's upper bytes are
  ; always 0).  (RD still reads them separately: see STAGE_RD.)
  .rd_entry:       resq 1      ; I-cache entry (or fake entry) the RD stage reads
  .rd_tag:         resd 1      ; tag RD expects in that entry
  .rd_pa:          resd 1
  .rd_pc:          resd 1
  .rd_bd:          resd 1      ; byte: 1 if in a branch delay slot (set by ALU of the branch)
  ; ── L_alu ───────────────────────────────────────────────────────────────────────────────────
  .alu_pre:        resq 1      ; predecoded instruction
  .alu_pc:         resd 1
  .alu_bd:         resd 1      ; byte
  ; ── L_mem ───────────────────────────────────────────────────────────────────────────────────
  .mem_op:         resb 1      ; R3K_MEM_*            ┐
  .mem_dst:        resb 1      ; load rt / COP0 reg   │ written as one dword by ALU
  .mem_early:      resb 1      ; reg early-written    │ (mem_ctl)
  .mem_bd:         resb 1      ;                      ┘
  .mem_flags:      resb 1      ; R3K_MEMF_*
  .mem_be:         resb 1      ; store byte enables (host lanes)
  .bus_ifetch:     resb 1      ; 1 while bus_read fetches instructions (for the system's L2)
                   resb 1
  .mem_va:         resd 1
  .mem_pa:         resd 1
  .mem_data:       resd 1      ; store data (positioned in its host lanes) / MTC0 value
  .mem_pc:         resd 1
  ; ── L_wb ────────────────────────────────────────────────────────────────────────────────────
  .wb_kind:        resb 1      ; R3K_WB_*
  .wb_reg:         resb 1
                   resb 2
  .wb_data:        resd 1
                   alignb 64
  ; ── register file ───────────────────────────────────────────────────────────────────────────
  .regs:           resd 40     ; r0..r31, [32] = sink, [33..39] pad
  .hi:             resd 1
  .lo:             resd 1
  .md_ready:       resq 1      ; cycle at which HI/LO become readable without a stall
                   alignb 64
  ; ── COP0 ────────────────────────────────────────────────────────────────────────────────────
  .cop0:           resd 16     ; indexed by COP0 register number; Random is computed, not stored
  .random_epoch:   resq 1      ; cycle at which Random was 63
  .cpcond:         resd 1      ; CpCond[3:0] input pins (bit z = CpCond z)
  .int_pins:       resd 1      ; Cause.IP pins, already positioned at bits [15:10]
  .fp_irq:         resd 1      ; FpInt as a Cause.IP bit (or 0): Cause.IP = int_pins | fp_irq
                   alignb 64
  ; ── TLB ─────────────────────────────────────────────────────────────────────────────────────
  .tlb_hi:         resd 64     ; EntryHi as written (VPN | ASID)
  .tlb_mask:       resd 64     ; compare mask: 0xFFFFF000 if G else 0xFFFFFFC0
  .tlb_lo:         resd 64     ; EntryLo as written
  .utlb_hi:        resd 2      ; micro-TLB: copies of a TLB entry's EntryHi ...
  .utlb_mask:      resd 2      ; ... compare mask ...
  .utlb_lo:        resd 2      ; ... and EntryLo.  Empty = kseg0 VPN + page mask: never matches.
  .utlb_mru:       resd 1      ; index (0/1) of the most recently used entry
                   alignb 64
  ; (The data translation cache is at the end: .dtlb.)
  ; ── write buffer (timing only) ──────────────────────────────────────────────────────────────
  .wbuf_done:      resq 4      ; ring of the completion cycles of the last 4 bus writes
  .wbuf_last:      resq 1      ; completion cycle of the most recent bus write
  .wbuf_head:      resd 1      ; ring index of the oldest of the last 4
                   resd 1
  ; ── instruction streaming (section 4) ───────────────────────────────────────────────────────
  .strm_end:       resq 1      ; E: the stream is active while now < E
  .strm_a0:        resq 1      ; A[0]: word i of the block arrives at A[0] + i * rd_word
  .strm_base:      resd 1      ; pa of word 0 of the block
  .strm_next:      resd 1      ; va of the next sequential fetch of the stream
  .strm_pend:      resd 1      ; 1: the block may still hold pending tags
  ; ── COP1: the R3010 (section 13) ────────────────────────────────────────────────────────────
                   alignb 64
  .fgr:            resd 32     ; FGR0..31; a double is FGR[2n] (low word) : FGR[2n+1] (high word)
  .fgr_ready:      resq 32     ; cycle from which each FGR can be read/written without interlock
  .fp_unit:        resq 3      ; the add, multiply and divide units are free from these cycles
  .fp_done:        resq 1      ; every issued operation has completed at this cycle
  .fp_cready:      resq 1      ; the last compare's C is visible from this cycle ...
  .fp_cold:        resd 1      ; ... and before that C reads as this (0 / 1)
  .fcr31:          resd 1      ; control/status (C is bit 23)
  .fcr0:           resd 1      ; configuration: implementation/revision (0x0330 = R3010A)
  .fpint:          resd 1      ; configuration: the interrupt pin (0..5) FpInt drives
  ; Host MXCSR (host only).  While r3k_run runs, the guest's rounding mode stays loaded in
  ; MXCSR between R3010 operations instead of being swapped in and out around each one:
  ; fp_mxcsr is the value loaded - its flag bits only say whether the flags may be stale (set
  ; after an operation that worked its exceptions out without them) - and host_mxcsr what to
  ; restore when the run ends.  fp_mxcsr = 0 outside r3k_run, where no R3010 operation runs.
  .fp_mxcsr:       resd 1
  .host_mxcsr:     resd 1
  ; ── configuration (set by the system before reset) ──────────────────────────────────────────
  .ram:            resq 1      ; host pointer to guest RAM at pa 0 (host-native words)
  .ram_size:       resd 1      ; bytes, multiple of 4; pa < ram_size is RAM, the rest is bus
  .irefill:        resd 1      ; I-cache refill block, words (power of 2)
  .drefill:        resd 1      ; D-cache refill block, words (power of 2)
  .rd_lat:         resd 1      ; read latency to the first word, cycles (stall length, see sec 4)
  .rd_word:        resd 1      ; cycles per additional refill word
  .wr_lat:         resd 1      ; bus occupancy of one write, cycles
  .mult_cycles:    resd 1
  .div_cycles:     resd 1
  .prid:           resd 1
  .istream:        resd 1      ; 1 = instruction streaming on I-cache refills (section 4)
  .bus_ctx:        resq 1      ; first argument of the bus callbacks
  .bus_read:       resq 1      ; int bus_read(ctx, u32 pa, u32 nwords, u32 *dst)
  .bus_write:      resq 1      ; int bus_write(ctx, u32 pa, u32 data, u32 be, u64 cycle)
                   alignb 64
  ; ── statistics ──────────────────────────────────────────────────────────────────────────────
  ; Every run cycle executes exactly one item in ALU: an instruction that retires, a bubble, or
  ; an instruction that takes an exception there.  Counting the two rare cases is enough:
  ;     instret = now - stat_stall - stat_bubble - stat_exc_alu     (computed at the end of run)
  .stat_instret:   resq 1      ; instructions that completed their ALU stage without faulting
  .stat_stall:     resq 1      ; stall cycles
  .stat_bubble:    resq 1      ; run cycles with a bubble in ALU
  .stat_exc_alu:   resq 1      ; exceptions taken at ALU (the faulting instruction doesn't retire)
  .stat_exc:       resq 1      ; all exceptions taken (ALU + DBE)
  .stat_imiss:     resq 1      ; I-cache refills
  .stat_dmiss:     resq 1      ; D-cache refills
                   alignb 64
  ; ── fake I-cache entries (16 bytes each) ────────────────────────────────────────────────────
  .fake_bubble:    resb 16     ; tag R3K_TAG_FAKE, pre = BUBBLE
  .fake_fexc:      resb 16     ; tag R3K_TAG_FAKE, pre = EXC_FETCH (imm = R3K_FEXC_*)
  .fetch_buf:      resd 64     ; scratch for refills that go through bus_read
                   alignb 64
  ; ── the fused loop's dispatch table (host only) ─────────────────────────────────────────────
  ; A copy of r3k_fused's handler table, made by reset: in r3k_t, the dispatch addresses it
  ; off rbp in one instruction (jmp [rbp + op * 8 + f_disp]) instead of two.
  .f_disp:         resq R3K_OP_COUNT
                   alignb 64
  ; ── write grants (host only: no R3000 hardware, no timing; section 12) ──────────────────────
  ; Lines of 16 bytes the system lets the core write itself instead of calling bus_write.  Entry
  ; (pa >> 4) & (R3K_WG_N - 1), R3K_WG_BYTES each: the dword at +0 is the granted line's pa | 15
  ; (0: empty - no pa | 15 is 0, so a zeroed r3k_t has no grants), the qword at +8 the host
  ; address of the line's first word.  The entry for pa is at offset pa & R3K_WG_INDEX.
  .wg:             resb R3K_WG_N * R3K_WG_BYTES
  .wg_changed:     resd 1      ; != 0: a granted store changed memory (the system clears it)
                   alignb 64
  ; ── the fast core (host only; section 14, docs/fast-core.md) ────────────────────────────────
  .fx_ctx:         resq 1      ; fx_ctx_t * (what every CPU shares); 0 = not attached
  .fx_cpu:         resq 1      ; r4k_t *: the fast core's own state of this CPU (r3kfast.asm)
  .fx_ram_size:    resd 1      ; bytes of RAM at pa 0 the fast core reads and writes in place
  .fx_ds:          resd 1      ; between runs: fetch_pc's instruction is in a delay slot (1), of a
  .fx_target:      resd 1      ; taken branch (3: then it goes on at fx_target)
  .fx_partial:     resd 1      ; != 0: partial stores to RAM go through bus_write (the system's
                               ; 3-way transfer is armed)
  .fx_nstale:      resq 1      ; statistics: stale words decoded again (r3k_fx_stats)
                   alignb 64
  ; Data translation cache (host only: no R3000 hardware, no timing; section 11's constants).
  ; Mapped loads and stores would search all 64 TLB entries; the entry DTLB_SLOT picks for a
  ; page keeps the answer of the last such lookup there, for its key: the probe's VPN, the ASID
  ; and KUc it was made with ((va & 0xFFFFF000) | dprobe).  A later access with the same key
  ; gets the same answer: the same VPN and ASID match the same TLB entries, and in the same mode
  ; the segment is still a mapped one it may use.  Filled only with valid entries found by a
  ; lookup that matched one TLB entry.  A TLB write empties the entries of the VPN it replaces
  ; and of the VPN it writes (an access is only answered by its own VPN's entry, so that keeps
  ; it exact); reset and r3k_clear_tlb empty it all.  Unmapped segments are never cached, so a
  ; key match also says "mapped".  An entry's xor and N are worked out from the EntryLo when it
  ; is filled.  16 KB: last, so that the fields above stay close together.
  .dtlb:           resb R3K_DTLB_N * R3K_DTLB_ESIZE
endstruc

; ════════════════════════════════════════════════════════════════════════════════════════════════
;  12. MODULE API
; ════════════════════════════════════════════════════════════════════════════════════════════════
;
;  All entry points use the Win64 ABI.
;
;    void r3k_reset(r3k_t *cpu)
;        Hardware reset.  The configuration fields, cache pointers and RAM pointer must already be
;        set.  Pipeline empty, fetch_pc = 0xBFC00000, Status = BEV, Random = 63, TLB and caches
;        are *not* cleared (they are not cleared by a real reset either; the system may clear
;        them).  GPRs, HI/LO, FGRs and FCR31 are zeroed (their reset values are undefined on
;        the hardware), the R3010 is idle and FpInt is released.  fcr0 and fpint are
;        configuration, like prid.
;
;    u64 r3k_run(r3k_t *cpu, u64 cycles)
;        Runs until `now` reaches now + cycles (or r3k_stop is called from a bus callback) and
;        returns the number of cycles that elapsed.  A run may overshoot the target by the length
;        of the last stall.
;
;    void r3k_stop(r3k_t *cpu)
;        For bus callbacks: the run loop exits at the end of the current cycle.
;
;    void r3k_set_pins(r3k_t *cpu, u32 int_pins, u32 cpcond)
;        Sets the 6 interrupt pins (bits 5:0 = Int0..Int5 = Cause.IP[2..7]) and the 4 CpCond pins.
;        Cause.IP = these pins | the R3010's FpInt (on pin fpint): the two are ORed, so the
;        system can share the FpInt pin with a device.
;
;    void r3k_flush_caches(r3k_t *cpu)
;        Invalidates every I-cache and D-cache entry (test/system convenience, not an R3000
;        operation).
;
;    void r3k_clear_tlb(r3k_t *cpu)
;        Fills the TLB with 64 distinct global kseg0 entries that can never match a mapped
;        address, and empties the micro-TLB and the data translation cache.
;
;    void r3k_poke_cop0(r3k_t *cpu, u32 reg, u32 value)
;        Debugger/loader access: stores value into COP0 register reg without the write masks
;        and recomputes what depends on Status/Cause.  Not an R3000 operation.
;
;  The system bus contract.  The core accesses guest RAM ([0, ram_size)) directly and everything
;  else through two callbacks:
;
;    int bus_read(void *ctx, u32 pa, u32 nwords, u32 *dst)
;        Read nwords consecutive words starting at the word aligned pa into dst (host-native).
;        Return >= 0: extra latency in cycles added to the stall; < 0: bus error (IBE/DBE).
;        The core's bus_ifetch byte is 1 during the call if the words are instructions (an
;        I-cache refill or an uncached fetch), 0 for data: a system's second-level cache may
;        treat the two differently (the Power Series L2 is data only).
;
;    int bus_write(void *ctx, u32 pa, u32 data, u32 be, u64 cycle)
;        Write the bytes of data selected by be (host lanes) to the word at pa (aligned).
;        `cycle` is the cycle at which the write completes on the bus.  The return value is
;        ignored: the R3000 reports write bus errors through an interrupt, which is the system's
;        business.
;
;  Callbacks may call r3k_stop, r3k_set_pins and the write grant calls below.  They must
;  not touch anything else.
;
;  Write grants.  Most stores of a system with a second-level cache (every store, if ram_size is
;  0) only merge bytes into host memory the system owns - the L2's copy of a line - yet each
;  costs a bus_write call.  The system can hand the core such a line instead:
;
;    void r3k_wgrant(r3k_t *cpu, u32 pa, u32 *line)
;        The 16-byte line holding pa is at host address line (its first word).  Until the
;        grant is revoked, a store the core would send through bus_write to a word of that line
;        is merged there by the core itself (the bytes of data selected by be, host lanes), and
;        bus_write is not called.  Everything else about the store - the write buffer, its
;        timing - is unchanged.  A later grant of another line that uses the same table entry
;        replaces it (the table is a cache: the next store to the old line just calls bus_write
;        again).
;    void r3k_wrevoke(r3k_t *cpu, u32 pa)
;        Revokes the grant of the line holding pa, if there is one.
;    void r3k_wrevoke_all(r3k_t *cpu)
;        Revokes every grant (reset does too).
;
;  The three may be called from bus callbacks or between runs, and change only rax and the
;  flags (no Win64 volatile beyond those: a system can call them from the middle of its own
;  code).  The system grants a line only while a store to it through bus_write would do nothing
;  but that merge, and revokes it before that stops being true: before the line's memory moves
;  elsewhere, before anything else must see the stores (a device, a watch, a coherence state that
;  needs a bus cycle).  bus_write is also how a system counts stores; a granted store that
;  changed memory sets r3k_t.wg_changed nonzero instead (the system reads and clears it).  The
;  core never reads through a grant: loads, refills and fetches still call bus_read.

;
; ════════════════════════════════════════════════════════════════════════════════════════════════
;  13. COP1: THE R3010 FLOATING POINT ACCELERATOR
; ════════════════════════════════════════════════════════════════════════════════════════════════
;
;  Every SGI MIPS-I machine pairs the R3000 with an R3010, so COP1 is part of this model.  The
;  R3010 watches the same instruction stream and runs its own pipeline in step with the CPU's;
;  the model executes each COP1 instruction at the CPU's ALU stage, like MULT, and keeps the
;  R3010's timing as timestamps, like the HI/LO interlock.  CU1 must be set (else CpU).
;
;  Registers.  32 x 32-bit FGRs.  A double occupies an even/odd pair, FGR[2n] the low word and
;  FGR[2n+1] the high word (FR = 0: an odd register named as a double operand means its even
;  partner).  FCR0 (read only) = implementation/revision, FCR31 = control/status:
;
;      bit 23      C           condition (C.cond writes it, BC1T/BC1F test it)
;      17..12      Cause       E V Z O U I   (E = unimplemented operation)
;      11..7       Enables       V Z O U I
;      6..2        Flags         V Z O U I   (sticky)
;      1..0        RM          0 nearest, 1 toward zero, 2 toward +inf, 3 toward -inf
;
;  Moves and loads.
;      MFC1 rt, fs    rt = FGR[fs], written at WB like a load (one delay slot)
;      MTC1 rt, fs    FGR[fs] = rt at WB
;      LWC1 ft, off(base)   FGR[ft] = memory word at WB (address, alignment, translation and
;                           exceptions exactly like LW)
;      SWC1 ft, off(base)   memory word = FGR[ft] (exactly like SW)
;      CFC1 rt, fs    rt = FCR0 (fs 0), FCR31 (fs 31), else 0; at WB like a load
;      CTC1 rt, fs    FCR31 = rt (fs 31; other control registers ignored), at ALU
;
;  The other COP1 rs values (1, 3, 5, 7, 9..15) decode as unimplemented operations.  CFC1/CTC1
;  of a control register other than 0 and 31 read 0 / are ignored.
;
;  Operations (fmt = rs field: 16 S, 17 D, 20 W; others are unimplemented):
;      ADD SUB MUL DIV (S, D)            IEEE, rounding by RM
;      ABS MOV NEG (S, D)                sign bit operations, never an exception
;      CVT.S (from D, W)  CVT.D (from S, W)  CVT.W (from S, D, rounding by RM)
;      C.cond (S, D), cond = funct[3:0]: C = (cond.0 & unordered) | (cond.1 & equal) |
;                     (cond.2 & less); cond.3 = signalling: unordered raises V
;  Anything else (other functions, other formats, W arithmetic, CVT to its own format) is an
;  unimplemented operation: Cause = E.
;
;  Exceptional operands and results - the R3010 leaves denormalized numbers to software:
;    - a denormalized operand of ADD SUB MUL DIV CVT.S.D CVT.D.S CVT.W: E
;    - a result that is tiny (it would have to be denormalized: the IEEE underflow condition
;      or an exact denormal result): E
;    - CVT.W of an infinity, a NaN or an out-of-range value: E
;    - NaN operands (MIPS-I encoding: the fraction MSB set means *signalling*): the result is
;      the default quiet NaN (S 0x7FBFFFFF, D 0x7FF7FFFF_FFFFFFFF); a signalling NaN raises V
;    - invalid operations (inf - inf, 0 * inf, 0 / 0, inf / inf): V, default quiet NaN
;    - x / 0 (x finite, non-zero): Z, infinity.  Overflow: O and I, inexact: I (IEEE results)
;    - C.cond compares denormals in hardware; NaN operands make it unordered
;    - a NaN operand takes precedence over a denormal one (default NaN, not E)
;    - E is reported alone (no other Cause bit), so U is never raised: software redoes the
;      operation and computes the IEEE result and flags itself
;
;  Every operation sets Cause to exactly the exceptions it raised.  It *traps* if Cause has E
;  or an enabled bit.  A trap is only the interrupt: an operation raising IEEE exceptions
;  (V Z O U I), trapped or not, writes its destination (FGR or C) with its result - the IEEE
;  default one, e.g. the default quiet NaN for V, infinity for Z - and sets Flags |= Cause.
;  Cause.E writes nothing and sets no Flags, except that a CVT.W raising E (a NaN, infinity,
;  denormal or out-of-range operand) writes 0.  FpInt - an interrupt pin of the CPU,
;  r3k_t.fpint, set by the system (Int3 on the boards built) - is asserted while FCR31 has
;  Cause.E or an enabled Cause bit (re-evaluated by every operation and by CTC1).  A trapping
;  operation whose interrupt is enabled (IEc and IM) takes the Int exception itself, precisely:
;  EPC = the FP instruction (or its branch), so the kernel finds the instruction to emulate at
;  EPC, as IRIX softfp does.  With the interrupt disabled execution just goes on.
;  (Ty, 2026-10-26: match the tests over the documentation.  IRIX 5.3 ide's "fpu invalid test"
;  (0xb0072960) runs with traps enabled and FpInt masked: DIV.D 0/0, then CVT.S.D of its result
;  must leave FCR31 = Enables | Flags.V with no Cause - the DIV.D wrote its default NaN and set
;  the flag - and CVT.W.S of that NaN, rounding toward zero, must give 0.  The IDT R30xx
;  manual does not describe this case precisely.)
;
;  Timing.  Latency = cycles from the operation's ALU stage until a dependent instruction can
;  use the result in its ALU stage:
;
;      ADD.S/D SUB.S/D   2        MUL.S 4   MUL.D 5        DIV.S 12   DIV.D 19
;      ABS MOV NEG       1        C.cond 2
;      CVT.S.D 2   CVT.S.W 3   CVT.D.S 1   CVT.D.W 3   CVT.W.S 3   CVT.W.D 3
;
;  ADD/SUB/ABS/MOV/NEG/CVT/C use the add unit (pipelined: busy 1 cycle), MUL the multiply unit
;  and DIV the divide unit (each busy for its whole latency).  Interlocks (stall at ALU, a stop
;  event for an instruction stream):
;    - an operation waits until its source and destination FGRs are ready and its unit is free;
;    - MFC1 waits for FGR fs, SWC1 for FGR ft, LWC1 and MTC1 for their target FGR (no write may
;      overtake a pending result);
;    - CFC1 and CTC1 wait until every issued operation has completed.
;  An operation's result is written into the FGR when it issues (like MULT's HI/LO); the
;  interlock is what keeps anybody from seeing it early.  The timing applies to every operation
;  that issues, including one that then traps (only fop 0 has none).
;
;  LWC1 and MTC1 are *not* interlocked against their readers: like LW they have one delay slot,
;  and the instruction in it sees the FGR's old value (they write at WB).  If that instruction
;  is an R3010 operation writing the same FGR, its result survives - the GPR early-write rule of
;  section 3, with mem_early = R3K_EARLY_FGR | fd.
;  C.cond has no interlock: its C becomes visible 2 cycles after its ALU stage, and a BC1T/BC1F
;  earlier than that sees the previous C - the MIPS-I rule that one instruction must separate a
;  compare from the branch that tests it.  (CFC1 always sees the new C: it waits for the
;  compare to complete.)
;
; ════════════════════════════════════════════════════════════════════════════════════════════════
;  14. THE FAST CORE (host only)
; ════════════════════════════════════════════════════════════════════════════════════════════════
;
;  A second core for the same r3k_t: one cycle per instruction, no pipeline, no caches (except while
;  Status.IsC isolates them), RAM read and written in place, devices through the same bus callbacks,
;  and a page JIT.  docs/fast-core.md is the design.  It is the R4000 core's source (r4k/) built for
;  an R3000: r3k/r3kcore.inc says how, and what it does as the hardware and what it leaves out.  Its
;  CPU is an r4k_t behind the context that the CPUs share; r3k/r3kfast.asm, which has the entry
;  points, carries the state over and back:
;
;    void r3k_fx_ctx(void *ctx, u64 bytes, u64 ram_size)
;        ctx: `bytes` of zeroed memory, at least R3K_FX_MIN_BYTES and 9 bytes per 4 KiB of RAM: the
;        shared part (fx_ctx_t), the CPUs' r4k_t's, the core's own context with its decoded pages.
;        ram_size: bytes of RAM at pa 0 (a multiple of 4 KiB).
;    void r3k_fx_init(r3k_t *cpu, void *ctx)
;        Attaches a CPU (at most FX_MAXCPU), after r3k_reset: it goes on from where its r3k_t stands,
;        fetch_pc's instruction not in a delay slot.  The CPU's `ram` must be the RAM at pa 0.
;    u64 r3k_fx_run(r3k_t *cpu, u64 cycles)
;        As r3k_run, on the fast core.  The CPU must not be run by r3k_run after this (the latches are
;        not kept).  What a system changes between runs is carried over before it: now, the pins,
;        cpcond, fx_partial, the bus callbacks; anything else in the r3k_t needs r3k_fx_in.  After it
;        the r3k_t has the CPU's whole state again, but its TLB (r3k_fx_tlb).  A run of one cycle runs
;        one instruction, on the interpreter (sys/fxidle.asm's probes).
;    int r3k_fx_settle(r3k_t *cpu)
;        For a system switching from r3k_run to r3k_fx_run: runs the accurate core a cycle at a
;        time until the pipeline is at a clean instruction boundary (L_mem and L_wb empty, L_alu
;        an instruction not in a delay slot), then leaves fetch_pc there.  Returns the cycles it
;        took, or -1 if it found none within FX_SETTLE_MAX.  The system writes back and empties
;        any cache of its own afterwards (the fast core never asks it for RAM).
;    void r3k_fx_in(r3k_t *cpu)
;        The r3k_t's state, TLB included, is the CPU's from now on.
;    void r3k_fx_tlb(r3k_t *cpu)
;        The CPU's TLB, into the r3k_t (tlb_hi, tlb_lo, tlb_mask).
;    void r3k_fx_written(void *ctx, u64 pa, u64 bytes)
;        Memory changed behind the CPUs (DMA): decoded words in [pa, pa + bytes) are decoded again
;        before they run, and the CPUs that watch a line in it wake.  The CPUs' own stores to RAM do
;        this themselves.
;    void r3k_fx_jit(void *ctx, void *mem, u64 bytes, u32 hot)
;        The page JIT (r4k/r4kjit.asm, r4k.inc 14): mem is `bytes` of executable memory, at least
;        1 MiB for its blocks and R3K_JIT_OWN for its tables.  A pc entered `hot` times is
;        translated.  Before r3k_fx_init, or for the CPUs attached so far too.
;    void r3k_fx_soft(void *ctx, u32 on)
;        1: a block may run past the end of a run by up to its own length (r4k_ctx_t.jit_soft).
;        Until then every run is exact.
;    void r3k_fx_rom(void *ctx, void *host, u32 pa, u32 bytes)
;        A read-only window the CPUs run code from (a boot PROM): host-native words, as RAM; pa and
;        bytes multiples of 4 KiB, at most 2 MiB.  Its pages are decoded and translated like RAM's and
;        never go stale (loads and stores there still go to the bus callbacks).
;    void r3k_fx_threads(void *ctx, u32 on)
;        The CPUs run at once, each on a host thread of its own (1), or one thread runs them in turn
;        (0).  Between runs, with no CPU inside one.
;    void r3k_fx_flush(void *ctx)
;        Every decoded page and block goes.  With no CPU inside a run.
;    void r3k_fx_watched(void *ctx)
;        The system has set FXC_WATCH in code[] for a page ("Watched lines").
;    u64 r3k_fx_stats(void *ctx)
;        The statistics brought up to date: the fx_ctx_t's, the r3k_t's fx_nstale, the core's exits by
;        operation (r4k_ctx_t.jit_exitop).  Returns the pages whose blocks a store or DMA killed.
;    r4k_ctx_t *r3k_fx_core(void *ctx)
;        The core's own context (for -z's profiler).
;
;  CPUs on threads of their own (docs/cpu-threads.md).  After r3k_fx_threads the CPUs of a context may
;  run at once.  Then:
;    - the core never flushes by itself: a full arena or JIT memory sets .flush_req, and the system
;      calls r3k_fx_flush when no CPU of the context is inside r3k_fx_run, and no r3k_fx_written can
;      run;
;    - code[] bits are only changed with locked OR / AND (the system's FXC_WATCH too);
;    - the system serialises r3k_fx_written against r3k_fx_flush, and its own bus callbacks.
;  What the core does for itself is r4k.inc's section 15.
;
;  Watched lines (for a system's idle scheme: sys/fxidle.asm).  The system may list up to
;  FX_WLINES 16-byte lines (wlines[], wn), each with a mask of the CPUs watching it (wmask[]: bit
;  n = the system's CPU n), and set FXC_WATCH in code[] for their pages; then it calls
;  r3k_fx_watched.  A CPU store or an r3k_fx_written that touches a listed line ORs its mask into
;  `wake` with a locked OR (the system takes the bits back), then calls wake_fn(mask) if the system
;  gave one.
;    r3k_fx_watched: from its next run on every CPU's stores to the page are seen; until then its
;  translation cache may let it store there without a look at code[] (r3kcore.inc 11).  With threads
;  it waits until each CPU has ended the run it is in, but not for long, and what they stored in it
;  is in RAM: then a system that looks at the lines itself has missed nothing.  Not from a run, nor
;  with a lock held that a run may need.

R3K_FX_MIN_BYTES  equ 8 << 20
R3K_JIT_OWN       equ 8 << 20  ; (r3k_fx_jit) what the translator's own tables take of its memory
FX_MAXCPU         equ 16
FX_SETTLE_MAX     equ 100000

; code[] bits, by RAM page
FXC_CODE          equ 1     ; pages[] has a decoded copy: stores mark words stale
FXC_WATCH         equ 2     ; a watched line is in the page: stores check wlines[]
FX_WLINES         equ 256

; A UTLB refill handler the system knows: fx_ctx_t.refill lists them, one a cache line, a dword of 0
; after the last.  When Status.BEV is clear and the words at 0x80000000 are exactly one of
; them, the fast core refills a kuseg miss itself (r3kfast.asm fx_refill), with the effect running
; the handler has.  So a handler listed must be the R3000's standard refill, whatever its
; prologue: k0 = Context, k1 = EPC, k0 = the word at k0, EntryLo = k0, TLBWR, return to k1 with
; RFE, leaving k0 = the PTE and k1 = EPC.  (IRIX's: sys/irixfix.asm, docs/irix-tlb.md.)
FX_REFILL_WORDS   equ 12
struc fx_refill_t
  .nwords:         resd 1      ; words compared, at most FX_REFILL_WORDS
  .tlbwr:          resd 1      ; the TLBWR is the nth instruction it runs (1-based): Random is read then
  .after:          resd 1      ; the instructions it runs after that, the RFE in the delay slot included
  .pad:            resd 1
  .words:          resd FX_REFILL_WORDS
endstruc

struc fx_ctx_t
  .pages:          resq 1      ; u64 *: the decoded page of pa >> 12, 0 = none
  .code:           resq 1      ; u8 *: FXC_* bits (stores test the byte for nonzero)
  .npages:         resq 1      ; RAM pages
  .ram_size:       resd 1
  .ncpu:           resd 1      ; CPUs attached
  ; the page JIT (r3k_fx_jit)
  .jit:            resq 1      ; its memory; 0 = none
  .jit_hot:        resd 1      ; a pc's entries before it is translated, for the CPUs attached later
  ; CPUs on threads of their own (docs/cpu-threads.md)
  .mt:             resd 1      ; != 0: the CPUs run at once; the core never flushes by itself
  .flush_req:      resd 1      ; != 0 (with mt): the arena or the JIT's memory is full; the
                               ; system flushes (r3k_fx_flush) when every CPU is out of r3k_fx_run
                   alignb 8
  ; what the system gives
  .page_fn:        resq 1      ; void (*)(ctx rcx, page rdx, u32 pc r8d): a page of RAM was just
                               ; decoded for a fetch at pc, or a fetch there found it without a
                               ; decoded copy (page 0: r4k.inc r4k_ctx_t.page_fn); no lock is held:
                               ; the system may change RAM and call r3k_fx_written
                               ; (sys/irixfix.asm); 0 = none
  .refill:         resq 1      ; the system's UTLB refill handlers (fx_refill_t, above): kuseg
                               ; misses the fast core refills itself when the vector holds one
                               ; of them; 0 = none
  .late:           resd 1      ; (2026-12-25) 1: what such a refill replaces stays usable until the
                               ; kernel is entered (r4k.inc r4k_t.tlb_late); 0 (the tests): exact
  .ieee:           resd 1      ; (2026-12-25) 1: the system's kernel answers the R3010's E with the IEEE
                               ; result (r4k.inc r4k_t.fp_ieee); 0 (the tests): E itself
  .wake_fn:        resq 1      ; void (*)(u32 mask): called after watched lines woke CPUs (0: none)
  ; the watched lines
                   alignb 64
  .wake:           resd 1      ; the CPUs whose watched lines were written (the system clears it)
  .wn:             resd 1      ; watched lines listed
  .wake_pa:        resd 1      ; (statistics: the last watched word written, and by whom: the
  .wake_pc:        resd 1      ; storing CPU's pc, or 0 for r3k_fx_written)
  .wlines:         resd FX_WLINES ; their pa (16-byte aligned)
  .wmask:          resd FX_WLINES ; and the CPUs watching each
  ; statistics, as r3k_fx_stats last fetched them
  .jit_nblock:     resq 1      ; blocks translated ...
  .jit_nnone:      resq 1      ; ... pcs that couldn't be ...
  .jit_nflush:     resq 1      ; ... flushes
  .ndrop:          resd 1      ; pages dropped as data
                   alignb 64
endstruc
%endif ; R3K_INC
