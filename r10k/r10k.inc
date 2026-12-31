;
; ██████╗ ██╗ ██████╗ ██╗  ██╗    r10k.inc
; ██╔══██╗███║██╔═████╗██║ ██╔╝
; ██████╔╝╚██║██║██╔██║█████╔╝     MIPS R10000 execution model: how it differs from the R4000's
; ██╔══██╗ ██║████╔╝██║██╔═██╗
; ██║  ██║ ██║╚██████╔╝██║  ██╗    The R10000 is run by the R4000's core (r4k/*.asm), which
; ╚═╝  ╚═╝ ╚═╝ ╚═════╝ ╚═╝  ╚═╝    asks which CPU it is where the two differ (r4k.inc: r4k_core,
;                                  r4k_t.core, IF_R10K).  So it has the same page JIT, the same data
; translation cache, the same native TLB refills.  This file is its specification, as the list of
; its differences from r4k/r4k.inc, whose section numbers it keeps.  What isn't named here is as
; there.  The constants at the end go to the CPU as r4k_t.k and r4k_t.c0w (r4k.asm kc_set).  One
; module is the R10000's alone: its caches (r10k/r10kcache.asm).  (Until 2026-12-28 each CPU had a
; build of the core.)
;
;  Sources: "MIPS R10000 Microprocessor User's Manual", version 2.0 of October 10, 1996 (Ty's copy;
;  "um 239" is its printed page 239), "MIPS IV Instruction Set", revision 3.2 of September 1995
;  ("isa B-21"), IRIX's headers, and what the IP25's PROM and kernel do (docs/ip25.md).
;
; ════════════════════════════════════════════════════════════════════════════════════════════════
;  1. SCOPE
; ════════════════════════════════════════════════════════════════════════════════════════════════
;
;  The R10000 executes out of order, up to four instructions a cycle, and undoes what it speculated.
;  A program sees none of that but in time: every instruction's result is as if they ran one by one
;  (um 19).  So there is nothing of it here.  Four things do show, and are the hardware's business
;  only: a speculative load or store may bring a line into a cache, a store may make it dirty (IRIX's
;  R10000_SPECULATION_WAR is for machines whose DMA isn't coherent; the Challenge's is), interrupts
;  and bus errors come some instructions late, and Diagnostic shows the branch predictor.
;
; ════════════════════════════════════════════════════════════════════════════════════════════════
;  3. EXECUTION MODEL
; ════════════════════════════════════════════════════════════════════════════════════════════════
;
;  Time: still one cycle an instruction, a cycle being one step of Count.  Count goes up every other
;  processor clock, as the R4400's (um 244), so an instruction takes two processor clocks here.  A
;  real R10000 at 195 MHz does better than that on most code.  The board gives Count the host's
;  time (r4k_count_src), and then the cycles are only the slices' measure.
;
; ════════════════════════════════════════════════════════════════════════════════════════════════
;  4. ADDRESS SPACES AND TRANSLATION (um chapter 16)
; ════════════════════════════════════════════════════════════════════════════════════════════════
;
;  A region has 2^44 bytes (the R4000's: 2^40), a physical address 40 bits (36).  KSU = 3 is user mode
;  (um 247).
;
;  64-bit mode.  Which bits open which space depends on the space, not on the mode alone:
;      0x0000000000000000-0x000000007fffffff  mapped from any mode (kernel with ERL = 1: unmapped and
;                                     uncached, pa = va)
;      0x0000000080000000-0x00000fffffffffff  mapped, with Status.UX = 1 - from kernel and supervisor
;                                     mode too - and ERL = 0; else address error
;      0x4000000000000000-0x40000fffffffffff  kernel and supervisor, mapped, with SX = 1; else AdE
;      0x8000000000000000-0xbfffffffffffffff  xkphys, kernel only, with KX = 1: pa = va[39:0],
;                                     va[61:59] the cache algorithm.  2 (uncached) and 7 (uncached
;                                     accelerated): va[58:57] is the uncached attribute, va[56:40]
;                                     must be 0.  The others: va[58:40] must be 0.  Else address error
;      0xc000000000000000-0xc0000ffeffffffff  xkseg, kernel only, mapped, with KX = 1 (its last 4 GiB
;                                     aren't there)
;      0xffffffff80000000-0xffffffffffffffff  as the R4000's
;      anything else                  address error
;  So a kernel with KX = 1 and UX = 0 reaches 2 GiB of the user's space: IRIX runs its R10000 kernels
;  with KX and UX set (sys/sbd.h SR_KERN_SET).
;
;  Kernel mode checks an address as it is, all 64 bits, without KX too: table 16-2 (um 327) then has an
;  address error for everything but the 32-bit spaces, and um 41 says that clearing KX with SX and UX
;  set closes xkphys and leaves the user's and the supervisor's parts of the 64-bit space.  So each of
;  the three bits opens its own spaces, for the kernel as well (2026-12-22; until then the low 32 bits,
;  as on the R4000).  IRIX and the PROMs never clear KX.
;
;  In supervisor and user mode without SX and UX addresses are 32 bits wide, as the R4000's.  For data
;  references of user mode the manual says it outright: bits 63:32 are cleared before the check and
;  the translation (um 327, the note to table 16-2).  What r4k.inc guessed for o32 programs is so here.
;
;  The uncached attribute (EntryLo's UC, xkphys's va[58:57]) goes to the bus with an uncached access
;  and means nothing to the CPU (um 153).  Here it goes nowhere: the IP25's use of it is "uncached
;  accelerated" writes to its write gatherer, whose address says as much (docs/ip25.md).
;
;  Cache algorithms: 2 and 7 are uncached, the rest cached.
;
;  The TLB: 64 entries.  EntryLo: UC 63:62, PFN 33:6 = pa[39:12], C 5:3, D 2, V 1, G 0.  VPN2 is
;  va[43:13].  A write (TLBWI, TLBWR; um 249, 260, 299):
;    - first makes every other entry that could match an address together with the new one invalid, in
;      the wired part too, and if there was one sets Status.TS.  Two entries overlap when R is the
;      same, VPN2 is but for the bits that either's page mask covers, and either is global or their
;      ASIDs are the same (INFERRED: the manual says "matches any other virtual page entry").  So
;      no address ever matches two entries, and nothing shuts down.  An entry so removed matches
;      nothing afterwards; TLBR gives back its contents with both V bits 0 (GUESS).
;    - stores the frame with its bits below the page size 0, and EntryLo bit n + 18 is 0 where bit n of
;      FrameMask is 1.  TLBR reads them so.
;  TS is not cleared by a write that removes nothing (open; IRIX doesn't look).
;
;  Random: 63 down to Wired, 63 after a reset or a write to Wired.  (On the chip it steps in cycles in
;  which something graduates.)
;
; ════════════════════════════════════════════════════════════════════════════════════════════════
;  5. EXCEPTIONS (um chapter 17)
; ════════════════════════════════════════════════════════════════════════════════════════════════
;
;  A TLB refill's vector (EXL = 0) goes by the space that the missed address is in, not by the mode
;  (um 333-334): 0x080 when that space is 64 bits wide - va[63:62] = 0: UX, 1: SX, 3: KX - else 0x000.
;
;  Reserved instructions (um 285, 351, 356, 357): BC0x; RFE; with CU2 = 1 the COP2 instructions
;  (CU2 = 0: CpU, CE = 2); opcode 0x3b; DMFC1 and DMTC1 in 32-bit user or supervisor mode; a COP1
;  instruction whose rs field is 3, 7 or 9 to 15, and a COP1X one without a function: CpU first,
;  without CU1.  (An undefined format, rs 18, 19, 22 to 31, raises E as on the R4000.  So does the L
;  format in 32-bit user or supervisor mode.)
;
;  Reset (r4k_reset): Random = 63; FrameMask and Diagnostic = 0; no TLB entry matches anything (they
;  are undefined on hardware).
;
;  Virtual coherency exceptions don't exist: the hardware keeps the primary caches' indexes right.
;
; ════════════════════════════════════════════════════════════════════════════════════════════════
;  6. CP0 REGISTERS (um chapter 14)
; ════════════════════════════════════════════════════════════════════════════════════════════════
;
;  MTC0 to a 64-bit register writes all 64 bits of rt (um 286), the R4000's the sign-extended low
;  word: EntryLo0, EntryLo1, Context, BadVAddr, EntryHi, EPC, XContext, Diagnostic, ErrorEPC.  IRIX's
;  refill handlers depend on it.  DMFC0 of a 32-bit register zero-extends.
;
;   n  name      what is different
;   2  EntryLo0  UC 63:62, PFN 33:6, C 5:3, D, V, G
;   3  EntryLo1  the same
;  10  EntryHi   VPN2 43:13
;  12  Status    XX 31 in CU3's place: MIPS IV's instructions in user mode (in the others they always
;                work).  NMI 19, writable.  TS writable: software clears it.  RP 27 and CE 17 don't
;                exist (GUESS: they read 0).
;  13  Cause     IP7 is Count = Compare, or a performance counter's overflow; no pin and no mode bit
;                for one.
;  15  PRId      Imp = 9
;  16  Config    only K0 (2:0) is software's.  IC 31:29 and DC 28:26 = 3 (32 KiB each), SC 21:19 the
;                secondary's clock, SS 18:16 its size (512 KiB << n), BE 15, SK 14, SB 13 (1: lines of
;                128 bytes), EC 12:9, PM 8:7, PE 6, CT 5, DN 4:3
;  17  LLAddr    a register without a purpose: LL leaves it alone (um 257)
;  19  WatchHi   7:0 = pa[39:32]
;  20  XContext  PTEBase 63:37, R 36:35, BadVPN2 34:4 = va[43:13].  Its PTEBase is its own (the R4000
;                has one for both contexts, which the IP17's and IP19's systems model)
;  21  FrameMask 15:0, section 4
;  22  Diagnostic  what software wrote to its writable bits (GUESS: BPMode 17:16, BPState 15:14, BPIdx
;                11:3, BPOp 1:0, DBRC 22), read back.  No branch is predicted here, so the rest is 0
;  25  the performance counters: four registers, the instruction's bits 1:0 say which: 0 control 0,
;                1 counter 0, 2 control 1, 3 counter 1.  Control: bits 8:0; a counter: 32 bits.
;                They don't count.  A counter with bit 31 set whose control has IE (bit 4) should hold
;                Cause.IP7 at 1: not modelled
;  26  ECC       9:0
;
; ════════════════════════════════════════════════════════════════════════════════════════════════
;  7. THE CACHES (um chapters 4, 5 and 10; r10k/r10kcache.asm)
; ════════════════════════════════════════════════════════════════════════════════════════════════
;
;  See r10kcache.asm's header.
;
; ════════════════════════════════════════════════════════════════════════════════════════════════
;  8. COP1 (um chapter 15, isa appendix B)
; ════════════════════════════════════════════════════════════════════════════════════════════════
;
;  FCR0: implementation 9.  FCR31 has eight condition bits: cc 0 is bit 23 (C), cc n bit 24 + n; its
;  write mask is 0xff83ffff.
;
;  With FR = 1 a single or a word clears the high half of the register it is written to: results,
;  MOV.S, LWC1, LWXC1, MTC1, and MOVF.S ... MOVN.S that don't move, too (um 306, 313).  The PROM
;  clears the registers with MTC1 and wants to read 64 zero bits back.  With FR = 0 the other half
;  is another register: kept, as on the R4000 (um 313's words would have results clear it;
;  architecturally undefined, and compilers don't use the odd registers for singles).
;
;  With FS = 1 a tiny result is 0 of its sign in every rounding mode, whatever is enabled, and
;  neither U nor I is raised (um 309: "No exception is flagged").  The R4000 raises both, wants
;  both disabled, and rounds in RP and RM.
;
;  Not as the chip does, on purpose:
;    - CVT.L and the others to L raise E for a result of more than 51 bits (um 312), which IRIX's
;      soft_fp then computes.  Here they give that result.
;    - With FR = 0 the chip leaves out the lowest bit of an FPR's number in arithmetic and moves, for
;      singles too (um 305, 307).  Here an odd number is that register, as on the R4000: compilers
;      never use one.
;    - Blocks (r4k_t.fp_ieee, r4kjit.asm): a flushed result leaves Flags.I set, as its Inexact can't be
;      told from the others'; and MADD's product that overflows leaves Flags.O when fr is a NaN.
;
;  Of MIPS IV:
;    - C.cond.fmt cc and BC1x cc: any of the eight bits.
;    - MOVF.fmt, MOVT.fmt, MOVZ.fmt, MOVN.fmt: as MOV: never an exception, FCR31 as it was; a format
;      other than S and D is E.
;    - MADD, MSUB, NMADD, NMSUB (S, D): fs * ft, rounded, then + or - fr, rounded: the R10000's are
;      not fused (isa B-22).  Cause is what the two operations raised together.  NMADD and NMSUB
;      change the result's sign afterwards, but not a default NaN's (GUESS).  The operand rules look
;      at all three: E for a denormal or a quiet NaN first, then V for a signalling NaN.  A product
;      that is tiny is E as a result is (or flushed).
;    - RECIP = 1 / fs, RSQRT = 1 / sqrt(fs), each step rounded (INFERRED: a divider of the kind DIV has;
;      isa asks for 1 and 2 units in the last place).
;    - LWXC1, LDXC1, SWXC1, SDXC1: the address is rs + rt.
;
; ════════════════════════════════════════════════════════════════════════════════════════════════
;  9. DECISIONS
; ════════════════════════════════════════════════════════════════════════════════════════════════
;
;    - MIPS IV in user mode without Status.XX (um 356, table 17-4): RI.  Those with COP1's opcode need
;      CU1 first (CpU), and then raise E - C.cond with a cc other than 0 too - but for BC1x with a cc
;      other than 0: RI.
;    - PREF and PREFX do nothing.  They raise no address or TLB exception; PREFX is a COP1X
;      instruction, so CpU without CU1.
;    - MOVF and MOVT (of general registers): CpU without CU1.
;    - LL and LLD: the link bit; SC as r4k.inc's.  (On the chip any load, store, SYNC, CACHE or PREF
;      between them makes SC fail, um 30: programs don't put them there.)
;    - SYNC: as r4k.inc's.
;
; ════════════════════════════════════════════════════════════════════════════════════════════════
;  10. RECORDS (r4k.inc 10)
; ════════════════════════════════════════════════════════════════════════════════════════════════
;
;      MOVZ, MOVN           rs, rt, dst = rd
;      MOVF, MOVT           rs, rt = FCR31's bit number of cc, dst = rd
;      BC1x                 rs = FCR31's bit number of cc
;      LWXC1 ... SDXC1      rs, rt; imm = the FPR
;      FPUX                 rs = fs, rt = ft; imm = funct | fmt << 8 | fd << 16 | fr << 24 (fmt 0: a
;                           COP1X function that doesn't exist)
;      FPU, functs 17-19    rt = the rt field: cc << 2 | tf (MOVF.fmt, MOVT.fmt), or a GPR (MOVZ.fmt,
;                           MOVN.fmt)
;      FPU, C.cond          the cc is fd >> 2

%ifndef R10K_INC
%define R10K_INC 1

; ════════════════════════════════════════════════════════════════════════════════════════════════
;  The constants: R10K_x is the R10000's R4K_x (r4k.inc kc_t)
; ════════════════════════════════════════════════════════════════════════════════════════════════

; Status.  Writable: everything but bits 27 (RP), 24, 23 and 17 (CE)
R4K_SR_XX             equ 0x80000000
R4K_SR_NMI            equ 0x00080000
R10K_SR_WMASK         equ 0xf67dffff

; Config: K0
R10K_CONFIG_WMASK     equ 0x00000007

R10K_ENTRYLO_WMASK    equ 0xc0000003ffffffff   ; UC, PFN, C, D, V, G
R10K_XCONTEXT_WMASK   equ 0xffffffe000000000   ; PTEBase
R10K_WATCHHI_WMASK    equ 0x000000ff
R10K_ECC_WMASK        equ 0x3ff
R4K_FRAMEMASK_WMASK   equ 0xffff
R4K_DIAG_WMASK        equ 0x0043cffb           ; DBRC, BPMode, BPState, BPIdx, BPOp
R4K_PERFCTL_WMASK     equ 0x1ff                ; Event, IE, U, S, K, EXL

R10K_VA_BITS          equ 44
R10K_PA_BITS          equ 40
R10K_TLB_ENTRIES      equ 64

; A bit in tlb_hi of an entry that matches nothing (section 4: one that a TLB write removed).  EntryHi
; has none there, so no address and no EntryHi compares equal to it.
R4K_TLB_DEAD          equ 0x100

R10K_FCR31_WMASK      equ 0xff83ffff

; CP0 registers with 64 bits (section 6), by number
R4K_C0_WIDE           equ (1 << 2) | (1 << 3) | (1 << 4) | (1 << 8) | (1 << 10) | (1 << 14) | (1 << 20) | (1 << 22) | (1 << 30)

%endif ; R10K_INC
