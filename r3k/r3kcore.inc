;
; ██████╗ ██████╗ ██╗  ██╗ ██████╗ ██████╗ ██████╗ ███████╗    r3kcore.inc
; ██╔══██╗╚════██╗██║ ██╔╝██╔════╝██╔═══██╗██╔══██╗██╔════╝
; ██████╔╝ █████╔╝█████╔╝ ██║     ██║   ██║██████╔╝█████╗      MIPS R3000 on the R4000 core's source:
; ██╔══██╗ ╚═══██╗██╔═██╗ ██║     ██║   ██║██╔══██╗██╔══╝
; ██║  ██║██████╔╝██║  ██╗╚██████╗╚██████╔╝██║  ██║███████╗
; ╚═╝  ╚═╝╚═════╝ ╚═╝  ╚═╝ ╚═════╝ ╚═════╝ ╚═╝  ╚═╝╚══════╝    2026-12-23
;
; The R3000 of the Power Series is run by the R4000's core (r4k/*.asm), which asks which CPU it is
; where the two differ (r4k.inc: r4k_core, r4k_t.core, IF_R3K): the same run loop, the same page
; JIT, the same data translation cache.  This file is its specification: the list of its differences
; from r4k/r4k.inc, whose section numbers it keeps.  What isn't named here is as there.  The R3000
; itself is specified in r3k/r3k.inc ("r3k 5" is its section 5), whose accurate core (r3k/r3k.asm)
; stays the reference: what this one leaves out of it is in docs/fast-core.md "What it keeps and
; what it drops".  One source and one build of it are the R3000's fast core, the R4000's and the
; R10000's (r4k_core chooses as the program starts).
;
;    - The constants at the end go to the CPU as r4k_t.k and r4k_t.c0w (r4k.asm kc_set).  The
;      caches, which
;      only Status.IsC reaches, are a module of their own: r3k/r3kcache.asm.
;    - r4k_t has one layout, and so have the operation ids.  What the R3000 needs of its own has
;      second names
;      for fields that it has no other use for (r4k.inc 11, "the R3000's").
;    - The system sees the CPU as an r3k_t, whichever core runs it: r3k/r3kfast.asm carries the
;      state over
;      and back, and has the entry points (r3k_fx_*, r3k 14).
;
; ═══════════════════════════════════════════════════════════════════════════════════════════════
;  2. MEMORY AND REGISTERS
; ═══════════════════════════════════════════════════════════════════════════════════════════════
;
;  The general registers, HI, LO, EPC, BadVAddr, EntryHi and every address are 64 bits wide here, as in
;  the R4000's 32-bit mode: a 32-bit value is kept sign-extended.  Every MIPS I instruction then gives
;  the sign-extended form of the R3000's result: comparisons, branches and the bitwise operations work
;  on the 64 bits.  base + offset that passes bit 31 comes out as another form of the same address: the
;  translation cache doesn't know it, and k_xlate brings it back (r4k.inc 4).
;
; ═══════════════════════════════════════════════════════════════════════════════════════════════
;  3. EXECUTION MODEL
; ═══════════════════════════════════════════════════════════════════════════════════════════════
;
;  One cycle an instruction, as there (r3k 14: the same).  There is no Count, so no timer: timer_on is
;  0.  Loads have no delay slot, and an MTC0 writes at once (r3k 14, docs/fast-core.md: programs that
;  assemblers and compilers made never see the difference).
;
;  The write buffer and the bus keep their time, for devices that measure it (IRIX's clock
;  calibration): a store outside RAM completes at max(now, wbuf_last) + wr_lat cycles, which is
;  bus_write's last argument and the new wbuf_last; a read outside RAM first waits until wbuf_last, and
;  then takes io_lat (r3k_t.rd_lat) and what bus_read returns.
;    A fetch outside RAM is such a read, but not at a kseg0 address (2026-12-27): there the R3000 has the
;  instruction in its I-cache, and it takes its one cycle, as from RAM.  The Power Series' IO3 monitor
;  (docs/ioboard.md) counts on it: it times 1,026 instructions at a kseg0 alias of RAM with the 8254, and
;  enters a CPU in its list only if they take 20 to 400 of its ticks.  40 MHz give 94; with io_lat for each
;  it was 662, and after a shutdown of IRIX, when the PROM runs on this core, the monitor had no CPU and
;  the menu's "Install System Software" gave up.
;
;  An interrupt.  int_req = IEc and (Cause.IP & Status.IM).  It is taken at a check (r15 >= r14), as
;  there, but an MTC0's own effect is seen one instruction later than the R4000's: the instruction after
;  it is never interrupted by it (r3k 6; test/cases/mtc0_exc.s).
;    That the fetch goes first (r4k.inc 3) matters more here than there: on an interrupt out of user
;  mode IRIX 5.3 reads the instruction at EPC before it has saved k0 and k1 (intrnorm, 0x8000c810),
;  and a refill there takes both (r3k 5; test/cases/fetch_int.s, epc_fetch.s).
;
; ═══════════════════════════════════════════════════════════════════════════════════════════════
;  4. ADDRESS SPACES AND TRANSLATION (r3k 1, 5)
; ═══════════════════════════════════════════════════════════════════════════════════════════════
;
;      0x00000000-0x7fffffff   kuseg   mapped, both modes
;      0x80000000-0x9fffffff   kseg0   kernel, pa = va & 0x1fffffff, cached
;      0xa0000000-0xbfffffff   kseg1   kernel, the same, uncached
;      0xc0000000-0xffffffff   kseg2   kernel, mapped
;
;  Cached or not is the same here but while Status.IsC is set (section 7).  Physical addresses have 32
;  bits.  Config, which the R3000 hasn't, is 3 in cp0[16]: kseg0 is cached (k_xlate looks there).
;
;  The TLB: 64 entries of one 4 KiB page, EntryHi and EntryLo as software sees them:
;      EntryHi  VPN 31:12, ASID 11:6
;      EntryLo  PFN 31:12, N 11, D 10, V 9, G 8
;  They are kept in the R4000's form, so that k_xlate reads them as its own:
;      tlb_hi    EntryHi sign-extended, bits 5:0 zero
;      tlb_mask  0
;      tlb_lo0   PFN << 6 | C << 3 (N: 2, else 3) | D << 2 | V << 1 | G: R3K_LO_IN
;      tlb_lo1   EntryLo as the guest wrote it, which TLBR gives back
;  The ASID is in bits 11:6 of every key (dprobe) as it is in EntryHi: R4K_TLB_ASID.
;  Several entries matching: the lowest, and Status.TS if they differ, as there.
;
;  Random: 63 down to 8, one step a cycle: 63 - (cycles since random_epoch) mod 56, the instruction's
;  own cycle counted.  Index and Random have their number in bits 13:8.
;
; ═══════════════════════════════════════════════════════════════════════════════════════════════
;  5. EXCEPTIONS (r3k 5)
; ═══════════════════════════════════════════════════════════════════════════════════════════════
;
;  There is no EXL and no ERL: Status[5:0] is a stack of three (KU, IE) pairs.  IEc is bit 0, KUc bit 1
;  (1 = user).  An exception pushes: Status[5:0] = (Status[5:0] << 2) & 0x3c; RFE pops: Status[3:0] =
;  Status[5:2].  EPC and Cause.BD are always written.  Every test of R4K_SR_EXL, R4K_SR_ERL and
;  R4K_SR_KSU in the shared source is therefore for the other two cores alone.
;
;      vector   0x80000000 for a miss (no entry matches) on a kuseg address, a load's, a store's or
;               a fetch's; 0x80000080 for everything else, a miss on kseg2 too.  With BEV 0xbfc00100
;               and 0xbfc00180.
;      TLB      BadVAddr = the address, Context.BadVPN (20:2) = its bits 30:12, EntryHi.VPN = its bits
;               31:12 (the ASID stays)
;      AdE      BadVAddr alone
;      CpU      Cause.CE = the coprocessor; other exceptions leave CE as it was
;
;  Reset: Status = BEV, Random = 63; the TLB isn't touched.
;
; ═══════════════════════════════════════════════════════════════════════════════════════════════
;  6. CP0 REGISTERS (r3k 8)
; ═══════════════════════════════════════════════════════════════════════════════════════════════
;
;   n  name      written by MTC0
;   0  Index     13:8; P (31) stays
;   1  Random    no; bits 13:8
;   2  EntryLo   31:8
;   4  Context   PTEBase 31:21; BadVPN 20:2 stays
;   8  BadVAddr  no
;  10  EntryHi   31:6
;  12  Status    0xf26fff3f; PE (20): a 1 clears it, a 0 leaves it; TS (21) can be cleared
;  13  Cause     9:8
;  14  EPC       no
;  15  PRId      no
;  The others read 0 and take no writes.  A TLBP that finds nothing sets P and leaves the rest.
;
; ═══════════════════════════════════════════════════════════════════════════════════════════════
;  7. THE CACHES (r3k 4, 14; r3k/r3kcache.asm)
; ═══════════════════════════════════════════════════════════════════════════════════════════════
;
;  Memory is read and written in place.  Only Status.IsC reaches the caches: while it is set a load
;  returns the word of the address's cache entry whatever its tag says (Status.CM: it didn't match;
;  Status.PE: its parity was bad), and a cached store writes that entry alone: a word its tag and data,
;  a part of a word the data with a tag that matches nothing.  An uncached store does nothing.  With
;  Status.SwC it is the instruction cache's.  The arrays are the accurate core's own (r3k_t.dcache,
;  icache), in its format: a PROM's cache tests, which run on either core, see the same caches.
;    Nothing of the fast paths may run meanwhile: dprobe is R4K_DTLB_NOPROBE, ram_fast and dx_inline
;  are 0, and the dispatch table is one of its own, which keeps the CPU out of blocks.  (The other two
;  cores' ROM window has that table: their PROMs are timed.  Here the ROM window's code has blocks as RAM's
;  has: the CPUs that IRIX hasn't started yet wait in it.)
;  There is no CACHE instruction.
;
; ═══════════════════════════════════════════════════════════════════════════════════════════════
;  8. COP1: THE R3010 (r3k 13)
; ═══════════════════════════════════════════════════════════════════════════════════════════════
;
;  FR = 0: 32 words, a double an even and an odd one: FGR n is the low (n even) or high half (n odd) of
;  fpr[n & ~1]; an odd number named as a double is its even partner's.  FCR31 has no FS (write mask
;  0x0083ffff).  Operations: ADD SUB MUL DIV ABS MOV NEG, CVT.S CVT.D CVT.W, C.cond, of S and D (CVT
;  from W too); anything else, any other rs field too, raises E.
;    - A NaN operand gives the default NaN, a signalling one with V; it goes before a denormal one.
;    - A denormal operand, and a tiny result: E alone.
;    - CVT.W of a NaN, an infinity, a denormal or a value out of range: E, and the result 0.
;    - C.cond compares denormals.
;    - Cause.E writes nothing else and leaves the flags.  Without E an operation always writes its result
;      and ORs what it raised into the flags, trapped or not.
;  There is no FPE exception: while FCR31 has Cause.E or a Cause bit whose Enable is set the R3010 holds
;  an interrupt pin (fp_int, OR'ed into Cause.IP), looked at again after every operation and CTC1.  An
;  operation that traps with that interrupt enabled takes it itself: EPC is its own.
;    The R3010's own time (r3k 13 "Timing") isn't kept: an operation takes a cycle.
;    fp_ieee as there: IRIX 5.3 computes the IEEE result for E as the later ones do (CONFIRMED 2026-12-25
;  with tools/cputest/fpe.c on IRIX 5.3: 384,000 results, all but 9 the same, those 9 a product just above
;  half of the least denormal, which SGI's softfp makes 0; every flag the same).  The R3010 has no FS bit.
;
; ═══════════════════════════════════════════════════════════════════════════════════════════════
;  9. DECISIONS (r3k/r3k_decode.asm)
; ═══════════════════════════════════════════════════════════════════════════════════════════════
;
;    - Reserved instruction: every primary opcode and SPECIAL function that MIPS I doesn't have.
;    - REGIMM: only bits 16 and 20 of the word are decoded: every encoding is one of the four branches.
;    - COP0: BC0F, BC0T test CpCond 0; CFC0 gives 0; CTC0 and functions that don't exist do nothing.
;    - COP2 and COP3: with the coprocessor usable MFCz and CFCz give 0, BCzF and BCzT test CpCond z,
;      everything else does nothing; else CpU.
;    - User mode without CU0: CpU for COP0's instructions.
;
; ═══════════════════════════════════════════════════════════════════════════════════════════════
;  10. RECORDS (r4k.inc 10): the R4000's ids, the R3000's meanings
; ═══════════════════════════════════════════════════════════════════════════════════════════════
;
;      ERET    RFE
;      BC0     imm = offset, rt = CpCond's number << 1 | the condition: BC0F, BC0T, BC2F ... BC3T
;      COPZ    rt = the coprocessor, dst = a register that becomes 0 (MFCz, CFCz) or the sink; rt = 0: CFC0
;      MFC0    imm = the register
;
; ═══════════════════════════════════════════════════════════════════════════════════════════════
;  11. WATCHED PAGES (r4k.inc 11, 15; sys/fxidle.asm)
; ═══════════════════════════════════════════════════════════════════════════════════════════════
;
;  The system doesn't run a CPU that waits in a loop for a word of memory to change: it lists the lines
;  that the loop reads and sets R4K_CODE_WATCH in code[] for their pages.  From then on every store to
;  such a page, a DMA's too, calls r4k_ctx_t.watch_fn, which wakes the CPUs that wait for its line.
;    A store whose translation-cache slot has a store key (wkey) goes straight to RAM and doesn't look
;  at code[].  So a watched page counts as a decoded one there: k_xlate gives its slots no key, and one
;  that has a key loses it at the CPU's next r4k_sync, when the context's gen has moved.  r3k_fx_watched
;  moves gen, and waits for the runs that may have begun before that (r4k_t.running).  A page that is
;  unwatched has its keys again as its slots are filled again.
;    A page of RAM that a fetch finds without a decoded copy is told to the system, r4k_ctx_t.page_fn:
;  IRIX's fixes look at a kernel's pages as they first run (sys/irixfix.asm).

%ifndef R3KCORE_INC
%define R3KCORE_INC 1

; ═══════════════════════════════════════════════════════════════════════════════════════════════
;  The constants: R3C_x is the R3000's R4K_x, where it has one (r4k.inc kc_t)
; ═══════════════════════════════════════════════════════════════════════════════════════════════

; Status (r3k.inc 8)
R3C_SR_IEC            equ 0x00000001
R3C_SR_KUC            equ 0x00000002
R3C_SR_STACK          equ 0x0000003f
R3C_SR_ISC            equ 0x00010000
R3C_SR_SWC            equ 0x00020000
R3C_SR_CM             equ 0x00080000
R3C_SR_PE             equ 0x00100000
R3C_SR_WMASK          equ 0xf27fff3f   ; (PE's bit: a 1 clears)

R3C_CONFIG_WMASK      equ 0

; CP0's write masks
R3C_INDEX_SHIFT       equ 8
R3C_INDEX_WMASK       equ 0x3f00
R3C_ENTRYLO_WMASK     equ 0xffffff00
R3C_CONTEXT_WMASK     equ 0xffffffffffe00000   ; PTEBase
R3C_CONTEXT_BADVPN2   equ 0x001ffffc           ; BadVPN
R3C_XCONTEXT_WMASK    equ 0
R3C_WATCHHI_WMASK     equ 0
R3C_ECC_WMASK         equ 0

; EntryLo's bits as the guest has them
R3C_LO_N              equ 0x800
R3C_LO_D              equ 0x400
R3C_LO_V              equ 0x200
R3C_LO_G              equ 0x100

R3C_VA_BITS           equ 32
R3C_PA_BITS           equ 32
R3C_TLB_ENTRIES       equ 64
R3C_RANDOM_LOW        equ 8            ; Random goes from 63 down to here
R3C_VPN2_MASK         equ -4096        ; EntryHi's VPN, an address's, sign-extended (single pages) ...
R3C_TLB_ASID          equ 0xfc0        ; ... and its ASID, in bits 11:6

R3C_FCR31_WMASK       equ 0x0083ffff

R3C_EXCF_INT          equ 0x800        ; a request for the interrupt an R3010 operation takes itself (ExcCode 0
                                       ; alone would be no request)

; R3K_LO_IN a, b: a = the R4000's form of the EntryLo in a; b is clobbered (32-bit registers).
%macro R3K_LO_IN 2
  mov %2, %1
  shr %2, 8                                       ; D V G in bits 2:0, N in bit 3
  and %2, 0xf
  xor %2, 8                                       ; C: 3 cached (N clear), 2 not
  or %2, 0x10
  and %1, 0xfffff000
  shr %1, 6
  or %1, %2
%endmacro

%endif ; R3KCORE_INC
