# How IRIX 6.5's IP25 kernel uses the CPU board and the R10000

What the 6.5.22 kernel for the Onyx's R10000 board expects of the board and of the CPU: TLB refills,
start-up, interrupts and clocks, other CPUs, the idle loop, caches, graphics, errors, and how a
crashed or stopped kernel is read (section 9). Read on 2026-12-22. The board as B2R has it is in
[ip25.md](ip25.md), the CPU in [r10k.md](r10k.md).

Labels: **C** = CONFIRMED (source follows), **I** = INFERRED (from what), **G** = GUESS. Sources:
`k22:ADDR` = the 6.5.22 IP25 kernel (the miniroot's `unix.IP25`), read in IDA; `k19:ADDR` = the
6.5.22 IP19 kernel. `6.5.5` = the kernel of IRIX 6.5.5. `um N`
= R10000 User's Manual 2.0, printed page N. Kernel addresses are 0xa80000000000xxxx unless written
in full; "PDA+0x4c8" means 0xffffffffffffc4c8 (the PDA page is at 0xffffffffffffc000). An installed
system's `/unix` is linked by `lboot` at other addresses. CPU rules (TLB writes, XContext, MTC0...)
are in [r10k.md](r10k.md); only what IRIX needs is repeated.

## 0. The build

64-bit ELF, MIPS IV, loaded at 0xa800000000004000, entry `start` 76e0; not stripped (C, the ELF
header). What an IP25 kernel is compiled with (C, 6.5.5): IP25 EVEREST MP R10000, 16 KiB pages,
64-bit PTEs, FAST_LOCORE_TFAULT, ECC_RECOVER, ULI, CKPT, DELAY_CEL_WRITES, IDLESTACK_FASTINT,
SCACHE_SET_ASSOC=2, MIPS4_ISA, CLOCK_CTIME_IS_ABSOLUTE, and the workarounds R10000_MFHI_WAR,
R10K_LLSC_WAR, T5TREX_IBE_WAR, MULTIPLE_CFG_WRITE_WAR, MC3_CFG_READ_WAR, IO4_CFG_READ_WAR. **Not**
defined, unlike the IP19: SW_FAST_CACHE_SYNCH, NO_MFC_NOPS, the R4000 BADVA workarounds (hence no
TLBP in the refill). **Not** defined either: R10000_SPECULATION_WAR (so no cache barriers against
speculative stores: those are for the IP28/IP32, whose I/O isn't coherent).

## 0.1 What a first boot needs (each item: the section that has the details)

1. PRId = 0x09xx with revision 2.3 or higher, not 3.0 (real machines say 2.5: 0x0925), and the SCC's
   revision nibble at bits 31:28 of the CPU's own config register 0x20 (IWTRIG) = 3 ('D') or more,
   bits 63:32 zero. Otherwise the kernel **panics** on every CPU ("invalid customer configuration").
   (3.2)
2. Status.UX is set for every user program, so every user TLB miss takes the XTLB vector 0x080; the
   kernel runs with KX: 0x080 too. Status bit 31 (XX) is written for MIPS III/IV programs and must
   read back. (3.4)
3. 64 TLB entries, 6 wired, FrameMask (CP0 21) = 0xF800 applied to EntryLo when an entry is written,
   MTC0 writes 64 bits. (1.4, 2)
4. MFPC of all four counters (`401bc801`, `...c803`, **`...c805`, `...c807`**: register numbers 1,
   3, 5, 7 in the low bits) runs in every clock interrupt from user mode: bit 31 must read 0 and
   none may trap. (4.3)
5. MFC0/MTC0 22 (branch diagnostics) is never touched by this kernel on an R10000. (3.5)
6. EV_CEL is written lazily: an interrupt below the software level is taken once, the handler writes
   EV_CEL, reads it back twice and looks at Cause again: IP2 must be gone by then. (4.2)
7. Count runs at half the CPU's clock and the bus clock (EV_RTC) at 47,619,047 Hz; the kernel
   measures one against the other for one second on **every** CPU, and waits two seconds of bus
   clock for the time-of-day chip. (3.6, 4.4)
8. The other CPUs are started through MPCONF at 0x3000 alone (launch word +0xC), without an
   interrupt from the kernel; the kernel never uses EV_PROM_RESLAVE, only FLASHLEDS (0x...bfc00028)
   for CPUs it doesn't want. (5.1)
9. Every CPU runs CACHE operations at start: 0 and 1 by index over both primary caches (address bit
   0 = the way), 0x10 and 0x15 by address, and 0x17 (secondary) on 32 lines with MTC0/MFC0 of TagLo,
   TagHi and ECC around it; and it runs code that it wrote itself (the mfhi workaround). (3.3, 5.4)
10. ERTOIP, ERADDR's cause bits, the IO4's config registers 9 and 10, the A chip's error register:
    zero. Something looks at them each clock tick or at the first error. (3.7, 7)
11. A load from an address where nothing answers has to give a bus error exception at the load
    (ExcCode 7): the probes for boards depend on it. (7.3)
12. Graphics: 0xbe00000018300000 decodes to physical 0x18300000 (drop bits 58:57), and **commands
    come as data words** to offset 0, for the kernel, X and GL alike. The FIFO's stream is the
    IP19's. (6)
13. The disk: installed for an IP25 (other kernel objects, GL libraries and X module than an
    IP19's), IRIX 6.5.22 or older: 6.5.23 and later, 6.5.30 too, have no IP25 files at all. (6.6)

14. CP0 writes hold from the next instruction on: no NOPs behind MTC0 Status, EntryHi, EntryLo or
    TLBWI (8.3). PREF runs past the end of memory and must then do nothing (8.2). MIPS IV programs
    start with FCSR = 0x01000000 (FS), MIPS III ones with 0 (3.4).

## 1. TLB refill

### 1.1 What is at the vectors

`_hook_exceptions` (1e36c) writes through kseg1 (0xffffffffa0000000), then calls
flush_cache (12918). C, all words below k22.

| vector | contents |
|---|---|
| 0x000 (TLB refill) | `utlbmiss_prolog_mp` (1e78c, 4 words) + `utlbmiss` (1e800, 10 words) |
| 0x080 (XTLB refill) | the same 14 words |
| 0x100 (cache error) | `_ecc_errorvec` (1eb30): 08001ed0 `j ecc_exception` (7b40), 00000000 |
| 0x180 (general) | `exception` .. `exception_endfast`: 14080..140fc = 31 words (section 1.6) |

The 14 words at 0x000 and at 0x080:

```
000  10000002   b     00c                 ; MP prolog; word 0 is the one that gets patched
004  403aa000   dmfc0 k0,XContext         ; delay slot
008  03600008   jr    k1                  ; skipped while word 0 is the branch
00c  001ad1bb   dsra  k0,k0,6
010  001ad138   dsll  k0,k0,4             ; utlbmiss (1e800)
014  241b0003   li    k1,3
018  001bdfbc   dsll32 k1,k1,30           ; k1 = 0xC000000000000000
01c  035bd025   or    k0,k0,k1            ; k0 = address of the PTE pair
020  df5b0000   ld    k1,0(k0)            ; may miss again: general vector, EXL = 1 (section 1.6)
024  df5a0008   ld    k0,8(k0)
028  409b1000   mtc0  k1,EntryLo0
02c  409a1800   mtc0  k0,EntryLo1
030  42000006   tlbwr
034  42000018   eret
```

- 13 instructions run (word 008 is skipped); TLBWR is the 12th, ERET the 13th.
- **No TLBP, no shift of the PTE, no NOPs.** (IP19: 23 words, 22 run: TLBP, DSRL 3 on both PTEs,
  NOPs, BGEZ over the TLBWR when the probe hit.) A refill is only taken when no entry matches (a
  pair whose half is invalid takes TLB *invalid* at 0x180), so this TLBWR never makes a second entry
  for a live address. The one kind of duplicate that IRIX does make is its own invalidated entries:
  all have EntryHi 0xA800000000000000 (section 2.1).
- Registers afterwards: k1 = even PTE, k0 = odd PTE, all 64 bits. EntryLo0/1 = those PTEs with the
  bits outside UC/PFN/C/D/V/G reading 0. EntryHi and XContext as the miss set them.
- `mtc0` (not dmtc0) carries 64-bit PTEs: MTC0 writes all 64 bits of a 64-bit register on the R10000
  (C um 286). Bits 63:62 of the PTE are the uncached attribute; bits 33:32 of the PTE are IRIX's
  software bits and lie inside EntryLo's PFN field (33:6): **FrameMask** (CP0 21) removes them, see
  1.4.

### 1.2 The MP prolog and its patch

Word 0 of both vectors is replaced by `dc1bc4c8` = `ld k1,-0x3b38(zero)`: k1 = the PDA's
p_utlbmisshndlr (PDA+0x4c8, the IP19's offset too). The prolog then is ld, dmfc0, jr k1, dsra (delay
slot): 4 instructions, k0 = XContext >> 6 (arithmetic), and the handler starts at its first word.
The patch word is kept at 1eb04.

- Who patches: `utlbmiss_resume_nopin` (1904b0) when the first process whose
  utas_utlbmissswtch (utas+0x34) isn't 0 is switched in on a CPU: `need_utlbmiss_patch` (3d7120)
  counts CPUs; `utlbmiss_patched` (3d7124) says the word is in. The stores are **cached**, to
  0xffffffff80000000 and 0xffffffff80000080, followed on the patching CPU by
  cache_operation(0xa800000000000000, 4, 0x2400) and the same at +0x80 (0x2400 =
  CACH_ICACHE_COHERENCY | CACH_LOCAL_ONLY). Every other CPU has its bit set in `utlbmiss_flush`
  (3d7128) and flushes the two lines from its own I-cache when it next comes through
  utlbmiss_resume_nopin with a non-zero index. A CPU that hasn't flushed may run the old word: both
  are right for a process with index 0, and a CPU with p_utlbmisshndlr set has flushed.
- Who takes it out: `utlbmiss_reset` (190628): when the count is back at 0, 0x10000002 is stored
  back (cached, no cache operation).
- With symmon loaded (kdebug > 0) the vectors are always patched.
- So as on the IP19 the vector has two states, and the word at 0x000 tells which. (C, all from the
  listing.)

### 1.3 The handlers

Table `utlbmiss_swtch` (0xa8000000003bf938): 8 pairs (start, end), read from the file (C):

| index | bits | handler | start | words | when |
|---|---|---|---|---|---|
| 0 | - | utlbmiss | 1e800 | 10 | usual |
| 1 | COUNT | utlbmiss1 | 1ea54 | 11 + utlbmiss | never set in 6.5.5 |
| 2 | DEFER | utlbmiss2 | 1e900 | 15 | processes that share an address space and also have private mappings over it (sproc) |
| 3 | COUNT, DEFER | utlbmiss3 | 1eaac | 11 + utlbmiss2 | - |
| 4 | LPAGE | lpg_utlbmiss | 1e828 | 34 | a process once it has faulted in a large page |
| 5 | LPAGE, COUNT | lpg_counting_utlbmiss | 1ea80 | 11 + lpg | - |
| 6 | LPAGE, DEFER | lpg_overlay_utlbmiss | 1e9cc | 34 | both |
| 7 | all | lpg_overlay_counting_utlbmiss | 1ead8 | 11 + lpg_overlay | - |

DEFER is set by a fault that meets private and shared mappings in one segment, LPAGE by
lpage_tlbdropin (for the process and, if it shares its address space, all sharers); both are
inherited by fork. COUNT is only tested, never set (I: unused). C, 6.5.5.

Instruction counts, vector to ERET, usual path:

| path | instructions | TLBWR is |
|---|---|---|
| utlbmiss, vector not patched | 13 | 12th |
| utlbmiss, patched | 14 | 13th |
| utlbmiss2 (both PTEs ordinary) | 19 | 18th |
| lpg_utlbmiss, 16 KiB PTE | 19 | 18th |
| lpg_utlbmiss, large page | 38 | 33rd |

**utlbmiss2** (1e900): the first eight words are utlbmiss's 010..02c, then

```
1e920  3b7b0100  xori k1,k1,0x100
1e924  13600005  beqz k1,1e93c           ; even PTE is the sentinel
1e928  3b5a0100  xori k0,k0,0x100        ; delay slot
1e92c  1340001c  beqz k0,1e9a0           ; odd PTE is the sentinel
1e930  403ba000  dmfc0 k1,XContext       ; delay slot
1e934  42000006  tlbwr
1e938  42000018  eret
```

Registers afterwards: k1 = XContext, k0 = odd PTE ^ 0x100. The sentinel is a whole PTE equal to
0x100 (PFN 1, not valid). Sentinel paths (C):

- both (1e93c → 1e940): k1 = ((XContext >> 6) << 4) - 0x20000000 | 3<<62; EntryLo0 = ld 0(k1),
  EntryLo1 = ld 8(k1); TLBWR; ERET.
- even only (1e978): same address, EntryLo0 alone is reloaded.
- odd only (1e9a0): same address, EntryLo1 alone is reloaded.

So the shared space's table lies 0x20000000 below the private one: 0xC0000FBFE0000000
(KPTE_SHDUBASE).

**lpg_utlbmiss** (1e828) and **lpg_overlay_utlbmiss** (1e9cc) differ only in where an ordinary PTE
goes (1e810 `utlbmiss_not_large_page` or 1e910 `utlbmiss2_not_large_page`):

```
dsll k0,4 / li k1,3 / dsll32 k1,30 / or k0,k1
ld k1,0(k0) / dsrl32 k1,k1,25 / andi k1,k1,0xf      ; page mask index = PTE bits 60:57 of the even PTE
beqz k1,not_large_page / nop
sd at,PDA+0x38 / li at,1 / sllv at,at,k1 / addi at,-1 / sll at,at,13 / mtc0 at,PageMask
srl k1,at,15 / addi k1,1 / move at,k1 / sll at,at,4 / addi at,-1 / nor at,zero,at / and k0,k0,at
sll k1,k1,3 / ld at,0(k0) / mtc0 at,EntryLo0 / dadd k0,k0,k1 / ld at,0(k0) / mtc0 at,EntryLo1
tlbwr / nop / li k1,0x6000 / mtc0 k1,PageMask / ld at,PDA+0x38 / eret
```

PageMask = ((1 << index) - 1) << 13: index 4 = 64 KiB (0x1E000), 6 = 256 KiB, 8 = 1 MiB, 10 = 4 MiB,
12 = 16 MiB. EntryLo0 = the PTE at the start of the pair of large pages, EntryLo1 = the PTE one
large page further. The hardware drops the PFN bits below the page size. EntryHi is left as the miss
set it (bits below the mask are ignored by the TLB write: um 299-300, "EntryHi and not PageMask").
Afterwards PageMask is 0x6000 again and k1 = 0x6000.

The counting ones: `mfc0 k1,Status; andi 0x10`: user misses count at PDA+0x4bc, kernel ones at
PDA+0x4c0 (32-bit), then `j` to the plain handler.

Unused in this kernel: utlbmiss_prolog_up (1e780), utlbmissj (1eb08).

### 1.4 The PTE and the registers that are set once

`start` (76e0) sets (C k22:7814-784c): Cause = 0, EntryHi = 0, WatchLo = WatchHi = 0, **PageMask =
0x6000**, **Wired = 6**, **XContext = 0x00003F0000000000**, **FrameMask (CP0 21) = 0xF800**. Slave
CPUs: section 5.

PTE, 64 bits (C, `sys/immu.h`):

| bits | what |
|---|---|
| 63:62 | uncached attribute, straight into EntryLo (0 for everything the IP25 kernel maps itself: the setters are empty macros outside the SN0; I) |
| 61 | page frame lock |
| 60:57 | page mask index (0 = 16 KiB) |
| 56:41 | rmap index |
| 40:35 | 0 |
| 34 | not referenced (PG_NDREF 0x4_0000_0000) |
| 33 | dirty (PG_D 0x2_0000_0000) |
| 32 | software valid (PG_SV 0x1_0000_0000) |
| 31:8 | page frame number, 16 KiB pages: physical address bits 37:14 |
| 7:6 | 0 |
| 5:3 | cache algorithm: 2 uncached, 3 cached non-coherent, 4 coherent exclusive, 5 coherent exclusive on write (memory: 0x28), 7 uncached accelerated |
| 2 | M: writable (EntryLo D) |
| 1 | VR: valid (EntryLo V) |
| 0 | G: global |

No shift: TLBLO_HWBITSHIFT is 0. FrameMask 0xF800 (bits 15:11) masks EntryLo bits 33:29 = physical
address bits 39:35 at every TLBWI/TLBWR (um 260), so "software valid" and "dirty" never reach the
TLB, **nor do frame number bits 31:29**: what is mapped through the TLB lies below 32 GiB (2^35).
The XTLB entry therefore holds PFN & 0x7FFFFF of 4 KiB frames. (C for the value and the code; the 32
GiB sentence is I from um 260.)

### 1.5 Where the table is

PTE pair address = `((s64)XContext >> 6) << 4 | 0xC000000000000000` (C, the words above). XContext
on the R10000 is PTEBase 63:37, R 36:35, BadVPN2 34:4 = va[43:13] (um 259), so with PTEBase from
0x3F0000000000:

    user va (region 0):     0xC0000FC000000000 + ((va & 0xFFFFFFFFFFF) >> 15) * 16      (KPTEBASE)
    region 3 (xkseg, kseg3): 0xC0000FC600000000 + ((va & 0xFFFFFFFFFFF) >> 15) * 16
    (KPTE_KBASE)

The IP19's KPTEBASE is 0xC00000FC00000000 (C, `sys/immu.h`). The user space is 1 TiB
(0x10000000000), so a user's table covers 0x20000000 bytes; the shared (sproc) one is at
0xC0000FBFE0000000. The page holding a PTE is itself mapped in xkseg, with the process's ASID (not
global): the `ld` can miss, and the CPU then takes the **general** vector 0x180 with Cause = TLBL
(EXL was 1), EPC unchanged, BadVAddr = the PTE pair's address, XContext and EntryHi set for that
address.

### 1.6 The second miss: 0x180 → kmiss

The 31 words at 0x180 (14080..140fc; C):

```
401a6800 mfc0 k0,Cause | 335a007c andi k0,0x7c | 13400013 beqz k0,int | 3b5a0020 xori k0,0x20 (slot)
17400003 bnez k0,+3 | 3b5a0028 xori k0,0x28 (slot) | 080052a0 j systrap (14a80) | 00000000
17400003 bnez k0,+3 | 3b5a0004 xori k0,4 (slot)
08005090 j kmiss (14240) | fc01c038 sd at,PDA+0x38 (slot)            ; ExcCode 2 TLBL
1340fffd beqz k0,-3 | 3b5a0050 xori k0,0x50 (slot)                   ; ExcCode 3 TLBS: also kmiss
1340000e beqz k0,watch | 3b5a0078 xori k0,0x78 (slot) | 1340000a beqz k0,bp | fc01c038 sd at,PDA+0x38 (slot)
08008778 j longway (21de0) | 00000000
080074f5 j intrnorm (1d3d4) | fc01c038 sd at,PDA+0x38 (slot)
int: 641af911 daddiu k0,zero,-0x6ef | 575dfffc bnel k0,sp,-4 | 00000000 | 0800503f j handle_intr_wgflush (140fc) | 00000000
bp:  08005066 j handle_brkpt | fc01c038 (slot)
watch: 0800507a j handle_watch | fc01c038 (slot)
```

Order of tests: interrupt (0), syscall (8), TLBL (2), TLBS (3), watch (23), breakpoint (9),
everything else `longway`. The interrupt path compares sp with -0x6EF: a marker for a write-gatherer
copy loop that must be finished before the interrupt is taken (section 6).

`kmiss` (14240), with k0 = BadVAddr:

1. k0 < 0xC0000FBFE0000000: `longway` (21de0), the ordinary TLB-invalid exception.
2. offset from 0xC0000FC000000000 in 0..0x1FFFFFFF: a user table page. TLBP; curuthread = PDA+0x18;
   the process's segment table (utas+0x540, flags utas+0x550: bit 1 = three-level) gives the
   physical page table page; EntryLo half = ((K0 address - 0xa800000000000000) >> 6) | 0x2A (cached
   exclusive on write, valid, **not writable**, not global); the other half is 0 (probe missed) or
   read back with TLBR (probe hit). Then either TLBWR, or, while the process still has free wired
   slots (exception struct's u_nexttlb at +0x348 < 5), TLBWI at index u_nexttlb + 1 (1..5), and a
   copy of the entry is kept in the exception struct (`+0x2D0 + 16*slot`, EntryHi at `+0x320 +
   8*slot`). ERET goes back to the original instruction, which misses again and now gets its PTE.
3. offset negative: the shared table (`kmiss_overlay`), the same from the second segment table
   (utas+0x548).
4. from 0xC0000FC600000000: `kmissnxt` (14554), a kernel address in xkseg. With more than one CPU
   (PDA+0x408, p_kvfault, set) the page's bit pair in this CPU's bitmap of touched kernel pages is
   set, and the entry for the original address is written at once: EntryLo0/1 = the pair at kptbl
   (3d6ee8) + offset, EntryHi = (offset << 11) + (3 << 62) (ASID 0: kernel PTEs are global), TLBWR,
   EntryHi restored. With one CPU the table page is mapped instead and the original instruction
   misses again. Beyond syssegsz pages: `iosegmiss` (14874), 4 MiB pages (PageMask 0x7FE000) from
   the table at 3dafc0.
5. No page table page: an invalid entry (EntryLo = 0 for that half) is written for the original
   address, so that the retried instruction takes TLB invalid and goes to `longway`.

(C, all read in the listing and compared with 6.5.5.)

What a native refill has to reproduce for the usual case is therefore: the two loads through the TLB
in kernel mode at KPTEBASE, the entry written at Random, k0/k1, EntryLo0/1, and nothing else.

## 2. TLB management

### 2.1 The functions

16 KiB pages everywhere (PageMask 0x6000, an entry = 32 KiB), 64 entries. C, `sys/sbd.h` and the
words:

| | IP25 | IP19 |
|---|---|---|
| entries used by the code | 64 (`flush_tlb`: li v1,0x40) | 48 |
| wired | 6 (Wired = 6): index 0 = kernel stack page + PDA page, 1-5 = the process's page-table pages | 6 |
| random indexes that software goes round | 6..63 | 6..47 |
| ASIDs | 0 = kernel, 1..254 processes, 0xff = "none" (TLBHI_NPID 255) | the same |

All of them run with Status = 0xA0 (KX + UX, IE off, every IM bit off) and put EntryHi and Status
back. C, k22:

| function | k22 | does |
|---|---|---|
| unmaptlb(pids, vpn) | 4850 | EntryHi = va \| ASID; TLBP; on a hit EntryHi = 0xA800000000000000, EntryLo0 = EntryLo1 = 0, TLBWI |
| invaltlb(index) | 48c8 | the same write at that index, no probe |
| flush_tlb(first) | 4b20 | the same write at first..63 (the callers: 1 = all but the PDA and stack; 6 = the random ones) |
| tlbwired(index, pids, va, lo0, lo1, mask) | 4904 | TLBWI with the given PageMask, PageMask restored |
| tlbdropin(pids \| 0 \| 1, va, pte) | 496c | TLBP; hit: TLBR, one half replaced (va bit 14), PageMask = 0x6000, TLBWI; miss: other half = pte & 1 (G only), TLBWR |
| tlbdrop2in(pid, va, lo0, lo1) | 4a48 | TLBP; hit TLBWI, miss TLBWR |
| tlbdropin_lpgs(pid, va, lo0, lo1, size) | 4aa4 | TLBP for the address, then EntryHi aligned to the large pair, PageMask = ((size-1) >> 12) << 13, TLBWI or TLBWR, PageMask = 0x6000 |
| set_tlbpid(pid) | 4b68 | indexes 5..1: TLBR, new ASID into EntryHi, TLBWI |
| tlbfind, tlbgetpid, tlbgetent, tlbgetrand, tlb_probe | 4bb4..4c7c | reads (TLBP, EntryHi, TLBR, Random) |
| resume(new, old, pid) | 4d3c | context switch: TLBWI index 0 (EntryHi 0xffffffffffff8000, EntryLo0 = uthread+0x3c0 the kernel stack page, EntryLo1 = PDA+0x4a8 the PDA page) and indexes 1..5 from the exception struct (PTE pairs at +0x2d0, 16 bytes each; EntryHi at +0x320, OR the ASID) |
| setup_wired_tlb | 1b4564 | the five saved entries = invalid, invaltlb(1..5), u_nexttlb = 0 |
| wirepda | 190378 | tlbwired(0, 0, 0xffffffffffffc000, G only, PDA pte, 0x6000) |

- Every context switch is therefore **six TLBWI** (index 0 to 5). Invalid slots among 1..5 carry
  EntryHi 0xA800000000000000 | ASID.
- `mtc0` (32-bit form) writes the 64-bit EntryLo values in `resume` too, as in the refill: MTC0 must
  move 64 bits.
- The IP25 kernel has 46 TLB instructions in 22 functions (IP19: 58 in 28).
- **The multiple-match rule.** The invalid entries all match one another. A TLB write on the R10000
  removes the entries it matches (r10k.md), so of IRIX's "invalid" entries only the last one written
  survives on the real chip and the others become whatever the hardware makes of an invalidated
  entry; no address can match either kind (R = 2 is xkphys, never translated), so nothing in the
  kernel sees a difference, except TLBR of such an index (`tlbgetent`: only the debugger and
  `set_tlbpid`, which writes the entry back with a new ASID). I.
- **Status.TS** (bit 21), which such a write sets on the R10000, is only decoded for messages (C,
  6.5.5); no code tests or clears it on purpose. Status is mostly rewritten whole from constants or
  saved values, so it disappears again. I: setting TS or not makes no difference to IRIX.

### 2.2 ASIDs

One array of ASIDs per address space, a byte per CPU (utas+8 → array, indexed by cpuid). tlbinfo_t
is at PDA+0x450 (pointer): lastuser[] +0, LRU tail +0x7f8, next[] +0x7f9, prev[] +0x8f8, ti_flush
+0x9f8, shared index +0x9fc, tick count +0xa00, statistics +0xa04, total +0xa08 (255), interval
+0xa0c (4). C.

- A process gets a new ASID from the old end of the LRU list (`new_tlbpid` 17393c): that is how a
  whole address space is flushed.
- 6.5.22 differs from 6.5.5: `tlbpid_use` (173744) has a third argument, and only `new_tlbpid`
  passes 1; a mere switch (`swtch` 1a9558, `presume` 1a9b78) passes 0 and only moves the ASID in the
  list. Every 4th **new** ASID calls invaltlb(shared index); the index goes round 6..63.
- `tlb_tick_actions` (173564) advances the same index with invaltlb once every 8 clock ticks (80
  ms), so the whole TLB goes round in 4.64 s even when no ASID is taken; `tlb_onesec_actions`
  (173474) cleans aged kernel addresses every 5 s.
- 6.5.22's IP19 has the same code with other numbers: 6..47, every 6th new ASID, every 9 ticks, 4 s
  (k19:187550 and neighbours).

### 2.3 Other CPUs

`tlbclean` sends every CPU that has used the address space an action that unmaps the pages by probe
(`unmaptlb`) and waits until all have; above 16 sharers it takes the ASIDs away instead (`tlbsync`).
Kernel addresses: `tlbintr` (1ab28) → `tlbflush_rand` (174490) = flush_tlb(6) on each CPU, and the
CPU's bitmap of touched kernel pages (p_kvfault, PDA+0x408) is cleared. C (6.5.5 and the 6.5.22
functions).

### 2.4 "Kept translations" (docs\r4k.md): the rules hold on the IP25 — with two additions

C from the words above, the same three rules as the IP19's:
1. one page: IRIX probes first (`unmaptlb`, `tlbdropin`, `tlbdrop2in`), so "a TLBP drops what is
   kept for its pair" is enough;
2. an address space: new ASID; the old one comes back only from the LRU end, and software
   invalidates the random indexes one after another by TLBWI. "A TLBWI drops everything kept from
   its index" gives the emulator exactly what a hardware entry sitting at that index would give;
3. any TLB write supersedes what is kept for its own addresses.

Additions for the R10000 and this kernel:
- **Large pages.** `tlbdropin_lpgs` and the lpg handlers write entries of up to 16 MiB pages: what
  is kept (and every slot of the data translation cache) in the **whole** range of the new entry
  must go, not two or four slots. The IP19 kernel has large pages as well (lpg_utlbmiss is in k19
  too), so the present code's overlap test applies; only the native refill must not take a PTE with
  bits 60:57 set as an ordinary one (the plain `utlbmiss` ignores those bits, and does so on the
  real machine).
- **Indexes 6..63** instead of 6..47, i.e. 64 entries of `kept_idx`.

## 3. Boot and identity

### 3.1 The order of things

| where | what (all C; k22) |
|---|---|
| `start` 76e0 | Status \|= 0xA0 (KX, UX), jump into 0xa8... space; saves argc/argv/envp; `_check_dbg` 2af24; `start_slave_loop` 24380 (5.1); Cause = 0, EntryHi = 0, Status = 0xA0, WatchLo = WatchHi = 0, PageMask = 0x6000, Wired = 6, XContext = 0x3F0000000000, FrameMask = 0xF800 (the slaves have a copy of this) |
| `mlsetup` 175418 | in this order: bzero(bss), config_cache, getcachesz, getargs, initsplocks, pagecoloralign, `wirepda`, flush_cache, **`mlreset(0)`** (the vectors: 1.1), timestamp_init, initmasterpda, idbg_setup, reset_leds, sinit, stopclocks, tlbinit, initpdas, str_init_memsize, t0init, sysreg_earlyinit, cn_init (the console: first text), otherprda, coproc_find. C (175418-17558c) |
| `mlreset` 13450 | master: counts the CPUs from EV_SYSCONFIG and EVCFGINFO, own number from EV_SPNUM; waits for slave_loop_ready[] of each enabled CPU, up to 50,000 us each; interrupt tables; EV_ILE = 2\|4\|8\|0x10; EV_IGRMASK = 0. A slave: EV_ILE = 2\|8\|0x10 (no UART). Both: flush_tlb(1), flush_cache |
| `main` 1af954 | then `allowboot` 11694: init_timebase, the other CPUs, logR10000Config, ecc_init, the mfhi workaround, `allowintrs` 136f8 (EV_ILE \|= 1) |
| `cboot` 11b0c, each slave | mlreset(1); findcpufreq (one second); coproc_find; waits for its turn (cb_wait); stopclocks; reset_leds; tlbinfo_init; clkstart; allowintrs; joinrunq; logR10000Config; ecc_init; init_mfhi_war; splset(0x6474); resumeidle |
| process 1 | enters user mode with Status = 0xFFB3, EPC = 0x10000000 |

### 3.2 PRId, Config, the SCC: `logR10000Config` (10fa8)

Runs on the master in allowboot and on each slave in cboot. C unless marked.
- Reads Config with dmfc0 (get_config 13008), PRId with mfc0 (get_cpu_irr 14c78), and the CPU's
  **own config register 0x20** (EV_IWTRIG: 0x9000000018008000 | slot << 11 | (0x20 | cpu << 6) <<
  3), 64 bits. SCC revision letter = 'A' + (value >> 28) as a char: 0 A, 1 B, 2 C, 3 D, 4 E, 5 F.
- **Panics** unless the tunable disable_ip25_check (0xa8000000003cf644, 0 in the file) is set, if
  the SCC is below 'D', or PRId's major revision (7:4) is below 2, or it is 2.0, 2.1 or 2.2, or 3.0.
- With disable_r10k_log = 0 (3cf63c, as shipped) it prints one line a CPU: revision, secondary cache
  size as 1 << (Config[18:16] - 1) MB, the SCC's letter; and if the tunable is on, "EC-SC-PM" =
  Config[12:9]+1, [21:19]+1, [8:7]+1.
- Then ECCSB (0x9000000018000910), by the SCC's letter: A to C: |= 8 (SWM); D: |= 0xA (SWM, DIAL);
  **E: |= 8 and config register 0x14 (PGBRDEN) = 0**; F and above: nothing. The value written reads
  back with the bits ORed on, so the register must hold them. (Config[8:7] > 0 with SCC 'A' also
  panics.)
- Config fields it relies on (`sys/R10k.h`): IC 31:29, DC 28:26, SC 21:19, SS 18:16 (bytes =
  2^(19+SS): 1 MB = 1, 2 MB = 2), BE 15, SK 14, SB 13, EC 12:9, PM 8:7, PE 6, CT 5, DN 4:3, K0 2:0.
- Nothing else in the kernel looks at the revision, except the next section and hinv.
  `check_chip_revs` (11550) comments on old IP19 A chips, IO4 IA chips (config register 1, rev >> 4
  < 2) and MC3s (< 1); it says nothing about the IP25's A chip.
- The secondary cache's size comes from the PROM's tables, not from Config: the master's
  `getcachesz` (11a98, from mlsetup) = 1 << EVCFGINFO's cpu_cachesz (0x9000000000002000 + slot *
  0x6C + cpu * 0x10 + 0xE; below 512 KB or above 16 MB → 16 MB), a slave's (bootstrap 12d18) = 1 <<
  MPCONF's word +0x20; both at PDA+0x634, used by flush_cache. `size_2nd_cache` (125a4, the
  tag-store sizing loop) is in the kernel but nothing calls it. The primary caches' sizes:
  `config_cache` 124d4, 2^(12 + Config[31:29]) and 2^(12 + Config[28:26]). C.

### 3.3 The mfhi workaround (R10000_MFHI_WAR, on for every PRId 0x09xx)

`init_mfhi_war` (168a94), at the end of allowboot and in cboot: PRId[15:8] != 9 sets PDA+0x6d4 bit 0
(off); a 128-byte buffer is allocated, its address at PDA+0x6f8, its first word 0x03400008 (`jr
k0`). `intrnorm` (1d3d4), **on every interrupt taken from user mode** (EPC >= 0 as a signed 64-bit
number) while the current thread (PDA+0x18) owns the FPU (PDA+0x460): 1d698 onwards:
1. EntryHi kept; TLBP for the page of EPC-4, TLBR (PageMask rewritten to 0x6000); if valid, `lw` of
   the instruction at EPC-4 through the K0 address made from the entry.
2. Only if it is SPECIAL with function 0x18..0x1f (MULT, MULTU, DIV, DIVU, DMULT, DMULTU, DDIV,
   DDIVU): `sw` to buffer+4, CACHE 0x15 (Hit WB Inval D) and CACHE 0x10 (Hit Inval I) at the buffer,
   HI and LO saved to PDA+0x6e8 and 0x6f0, `jalr k0,k1`: the instruction runs again in the delay
   slot of the `jr k0`. HI and LO are compared with the saved ones; then EPC -= 4, or -= 8 if a
   branch stands before it (so the user re-runs it).
3. Counters at PDA+0x6dc and 0x6d8. A correct CPU runs this without harm. For the JIT it is **code
   written and run at once in the kernel, on the CPU's own buffer, with CACHE ops 0x15 and 0x10
   before the jump**, as often as an interrupt hits just behind a multiply or divide. (The emulator
   may set PDA+0x6d4 bit 0 for every CPU: I from the test at 1d3d4, it skips the whole block.)

`ibe_isbogus` (137d5c; T5TREX_IBE_WAR): an instruction bus error (ExcCode
6) is ignored and the instruction retried if a load of the address by `_badaddr_val` succeeds. So a
false IBE costs time, a real one must also fail for data loads.

### 3.4 Status

- Kernel: 0xA0 at start; afterwards IM and IE as spl says, KX|UX (section 4.2 has the values). C.
- User: `setregs` (167b20): **UX (0x20) is set for every ABI, o32 included**, so
  user TLB misses always take 0x080. **XX (bit 31) is set for programs whose ELF header says mips3
  or mips4** (ef_flags' ISA field), clear for mips1/mips2. FR by the ABI (n32 and 64: 1, o32: 0).
  CU1 is given when the thread owns the FPU. No RE, no SX. C.
- **FCR31 starts as 0x01000000 (FS: denormal results become 0) for MIPS IV programs** and 0 for all
  others (167c48-167c54, 167cd4). So on an IP25 a mips4 program runs with FS = 1, a mips3 one with
  0, on the same machine: a JIT that keeps the host's MXCSR per FCR31 will see both, often. C.
- Bits 31 (XX), 29 (CU1), 26 (FR), 24 (TS), 22 (BEV), 21, 20, 19, 18 (CH), 17 (CE), 16 (DE) as the
  manual says; the kernel writes DE = 1 only in its cache error handling (section 7). I from grep of
  the listing's `mtc0 ...,SR`.

### 3.5 FPU, performance counters, branch diagnostics

- `coproc_find` (167804): PRId to PDA+0x3fc (0x28xx becomes 0x23xx: not for us), FIR (CP1 control
  register 0, read with Status 0x200000A0) to PDA+0x400. If FIR != 0 there is an FPU and FCR31 = 0
  is written. hinv prints FIR's revision: real machines say 0.0, so **FIR = 0x0900** (I, from the
  listing below and hinv's use of bits 15:8 as the name).
- Performance counters (CP0 25): **nothing writes them at boot**. `hwperf_init` (273b8) only
  allocates memory; the control registers are written only when a program asks
  (`r1nk_perf_start_counters` 29154: perfex, SpeedShop, syssgi). So the counters stay as the PROM or
  the reset left them, and with controls at 0 they don't count. All helpers handle up to four
  counters: registers 1, 3, 5, 7 (counters) and 0, 2, 4, 6 (controls). r1nk_perf_architecture
  (295c0): PRId imp 9 with major revision below 3 is code 1 (R10K_REV2X: its own event table), 3 and
  up code 2, imp 0xE/0xF code 4 (`sys/hwperftypes.h`). Outside this driver only intrnorm
  (4.3) reads counters, and it reads 5 and 7 too. C.
- `mfc0/mtc0 $22`: six helpers at 296c0..29750; the only caller is `_debug_sanity` (13d5ac), and
  only for PRId imp 0xE and 0xF. An R10000's register 22 is never written. C.
- Watch registers: zeroed at start, used by the kernel debugger and /proc watchpoints only (not
  looked at further).

### 3.6 Speeds

- `findcpufreq` (f444, f378): at spl6: begin = EV_RTC, Count = 0
  (dmtc0), spins until EV_RTC >= begin + 47,619,047 (0x2D69BE7: 10^9/21, one second), cycles =
  Count; stored at PDA+0x6cc, rounded to MHz = (cycles + 500,000)/1,000,000 at PDA+0x6c8. **Every
  CPU does it, one second of bus clock each**, the slaves before they wait for their turn, so
  together. C.
- `init_timebase` (da30), master: reads the time-of-day chip, waits 95,238,094 bus clocks (two
  seconds) and reads it again; if it says the same second: warning that the clock isn't running. C.
- us_delay (f4d8): RTC-based, target = now + us x 47,619,047 / 1,000,000 (dmult, ddiv). DELAY never
  uses Count. C.
- Nothing assumes a CPU clock; everything comes from the measured value (PDA+0x6cc has no other
  reader by its fixed address: C, a search of the listing). `startrtclock` (d840) divides it by 100:
  PDA+0x510 = Count ticks of one scheduling tick.

### 3.7 What is looked at regularly, and must be quiet

`tick_actions` (dea0) on CPU 0 at every clock tick calls `clear_io4_speculation` (ccb0): for each
enabled IO4 it reads config register 9 (EBUSERROR) & 0x3FF; if that is 4 or 5 it reads register 10
(which clears) and panics if any of 0x3FA was set. Reads as 0: nothing happens. It also calls
ecc_log if the PDA's p_cacherr is set. C.

### 3.8 hinv on real machines

A published `hinv -v` of an Onyx InfiniteReality with two IP25 boards ([ip25.md](ip25.md)
"Sources"): eight lines "Processor 0 at Slot 5/Slice 0: 194 Mhz R10000 with 2 MB secondary cache
(Enabled)" (slots 5 and 8), CPU chip revision 2.5, FPU chip revision 0.0, 32 KB I and D caches, 2 MB
secondary. C for that machine.
- hinv prints 2 x EVCFGINFO's cpu_speed for the R10000 (`-v`) and 2 x the measured, rounded MHz
  for "N xxx MHZ IP25 Processors" (C, 6.5.5). 97.5 MHz of Count therefore gives 194 or
  196: **194 means cpu_speed = 97 in the PROM's EVCFGINFO**, and Count a little below 97.5 MHz or
  the rounding down (I).
- The board line is "IP25", class INV_IP25BOARD (15). The CPU's name comes from PRId's imp 9
  (R10000) or 0xE (R12000).

## 4. Interrupts and time

### 4.1 Cause and Status bits, EV_ILE

C (`sys/EVEREST/everest.h`, `sys/sbd.h`; 6.5.5's table and `intr` 1a3d4).

| Cause/IM | use | EV_ILE bit that lets it through |
|---|---|---|
| 0x0100, 0x0200 | software (0x100: "time out" soft interrupt, handler `timein`) | - |
| 0x0400 (IP2) | Ebus interrupt: a level in IP0/IP1 at or above EV_CEL | 1 |
| 0x0800 (IP3) | the bus clock's comparator: `timein` | 2 |
| 0x1000 (IP4) | CC UART (system controller): `syscintr` | 4 (master only) |
| 0x2000 (IP5) | errors (ERTOIP): `everest_error_handler` 8a78 → `cc_error_log`; back to work if that finds nothing serious (7.2) | 8 |
| 0x4000 (IP6) | write gatherer time-out: `wgtimo`; everest.h calls it obsolete on the IP25 | 0x10 |
| 0x8000 (IP7) | Count = Compare **and performance counter overflow** (both the R10000's own) | - |

EV_ILE is written with 0x1E (master) or 0x1A (slaves) by mlreset, `|= 1` by `allowintrs`; nothing
else touches it. EV_IGRMASK is 0 at start; bits appear when groups are formed (`intrgroup_join`, 1
<< group). C. Acknowledges: comparator EV_CIPL124 = 2 (acktmoclock c50c), UART EV_CIPL124 = 4, Ebus
EV_CIPL0 = level, Count/Compare by writing Compare, performance counters by writing the counter. C.

Ebus levels: as on the IP19 (0x38-0x3f graphics, 0x41 Ethernet, 0x4f.. SCSI, 0x5f parallel,
0x6c-0x70 serial, 0x72 group action, 0x73 CPU action, 0x74 TLB, 0x75 debugger, 0x76 profiling clock,
0x77 fast UART, 0x78-0x7e errors; 0x7e = CC errors). C.

Order in `get_intr_level`: ERR, fast UART, error levels, WG time-out, profiling, CPU action, group
action, TLB, debugger, Count/Compare, UART, other levels, comparator last. C (6.5.5).

### 4.2 Levels are raised in software only (DELAY_CEL_WRITES): what the EV_CEL register sees

PDA+0x4c = the level the kernel wants, PDA+0x4d = what was last written to EV_CEL
(0x9000000018000828). C, all words read:

| function | Status, EV_CEL |
|---|---|
| spl0 19b38 | IE = 0 (dmtc0); +0x4c = 1; if +0x4d > 1: `sd` EV_CEL = 1, +0x4d = 1, `ld zero` EV_CEL; Status \|= 0xFF01 |
| spl1..spl6, splhi, splnet, spltty... 19990 | Status &= ~0x9B00 (0x6400 stays on); +0x4c = max(+0x4c, 0x74) |
| splprof, spl65 19bc4 | Status &= ~0x9B00; +0x4c = 0x7F |
| spl7 19bfc | Status &= ~0xFF00; +0x4c = 0x7F |
| splx 199c8 | IE = 0; +0x4c = a0 & 0x7F; if below +0x4d: `sd` EV_CEL, +0x4d, `ld zero`; IM = a0 & 0xFF00, IE as it was |
| splset 19a2c | IM = 0; Status = (a0 & 0xFF00) \| 0xA1 at the end; EV_CEL as in splx |
| splecc 19c28 / splxecc 19c78 | with DE (bit 16) set / cleared; EV_CEL written at once |

All return IM | old level (0..0x7F) in v0. splhi's value is 0x6474, spl0's 0xFF01. **No raise writes
EV_CEL.** So an Ebus interrupt with a level the software masks can still set IP2; `intrnorm` then
does (1d454-1d4a4): IE clear → ERET at once; else `sd` EV_CEL = PDA+0x4c, +0x4d = it, two `ld` of
EV_CEL, mfc0 Status, dmfc0 Cause; Status & Cause & 0xFF00 = 0 → **ERET**. The emulator must drop IP2
from Cause by the second `ld` (in effect: at the store), and give it back when EV_CEL is lowered.
All as on the IP19 (k19:26138): same words but for one swapped slot.

### 4.3 The interrupt entry's prologue (1d3d4): what is new against the IP19

0x180 → `exception` → `intrnorm` (section 1.6 has the path to it).
1. 1d3d4: `lb k1,-0x392c(zero)`: PDA+0x6d4 bit 0 set → skip; else the mfhi check of 3.3 if FPU owner
   (+0x460) is not 0 and is the current thread (+0x18) and EPC >= 0.
2. 1d400: Cause & 0x8000: `401bc801` (always executed: it stands in the branch's delay slot, so **in
   every interrupt**), then `401bc803`, `401bc805`, `401bc807`; any negative (bit 31: overflow): the
   normal way. Else, if CPU flag 0x40 (PDA+0x48; a CPU whose scheduling clock is off): Compare =
   0xF8000000 (sign-extended by lui, dmtc0), ERET. 6.5.5 reads counters 2 and 3 only on an R12000;
   **6.5.22 reads all four on every CPU**. C.
3. 1d454: section 4.2's test. Then, by PDA+0x28 (user-level interrupt) and PDA+0x4f (which stack),
   to `ecommon` 1d930.

`intr` (1a3d4) after the registers are saved: EV_CEL = 0x7F at once (both copies too), HPIL read;
HPIL >= the interrupted level counts as IP2 (`ori s0,0x400`: from HPIL, not from Cause); the
handler's index comes from two byte tables; splset(handler's level), handler; then HPIL and Cause
(`getcause`) are read again and it loops until Status & Cause is empty. C.

### 4.4 The clocks

- **Scheduling clock: Count/Compare, 100 Hz on every CPU.** Interval = measured cycles / 100
  (975,000 at 97.5 MHz) at PDA+0x510. `resetcounter(n)` (12dfc): Status = 0x80; if Count has not yet
  reached Compare (unsigned), or n would leave less than 1000: n = 1000, else n -= Count - Compare;
  **Count = 0, Compare = n**. So Count restarts at every tick. `initcounter`: Count = 0, Compare =
  a0. `delaycounter`, stopclocks: Compare = 0xF0000000. A CPU without a clock lets it run to
  0xF8000000 (item 2 above): one interrupt every 43 s. C.
- `counter_intr` (d5c4): the performance counters first (hwperf_overflowed_intr 274c8 →
  r10k_perf_overflow_intr 297b4: reads counters 1, 3 and, in delay slots, controls 0/2; returns bit
  4 of the control of an overflowed counter); then resetcounter, `clock` 13df04. It warns about lost
  ticks when the bus clock says so (after the first 10 s). C.
- **Bus clock** EV_RTC (0x9000000018020000), read by `ld` everywhere: 47,619,047 Hz. It drives time
  of day, us_delay and the time-outs. C.
- **Comparator**: `set_timer_intr` (df70) writes the four config registers 0x10..0x13 of the CPU
  meant (any CPU's), each with an `sd` of value >> 0, 8, 16, 24 (more than 8 bits are set in the
  first three: only the low byte counts), in the order 0x10, 0x11, 0x12, 0x13; under configLock at
  spl7; then `wbflush` and an EV_RTC read: if the time has passed, it calls `timepoke` itself.
  Compared with the low 32 bits of the RTC (at most 0xF0000000 ahead). C. As on the IP19.
- **Profiling clock** (`startkgclock` fe48): off until somebody profiles or uses MIDI. The IO4's
  time-of-day chip's periodic interrupt (its registers 0x0A = 0x26, 0x0B bit 6; at the EPC, offsets
  0x3207 index and 0x320F data), level 0x76, sent to CPU 0 only or to all (0x7f); acknowledged by
  EV_CIPL0 = 0x76, and by CPU 0 with a read of the chip's register 0x0C (`ackkgclock` fdd8). C.
- `hwperf` in the clock: `clkstart` 167868 = startrtclock (every CPU) + slowkgclock; no R10000 part.

## 5. Other CPUs, the idle loop, caches

### 5.1 How the kernel gets its CPUs

C, k22. MPCONF entry n = 0x9000000000003000 + n x 0x40
(uncached); fields: +0x00 magic 0xBADDEED2, +0x08 SPNUM byte, +0x09 virtual id, +0x0C launch, +0x10
rendezvous, +0x20 log2 of the secondary size, +0x28 stack (32 bits), +0x2C argument, +0x30
rendezvous argument, +0x38 stack (64 bits).

1. `start` → `start_slave_loop` (24380), before anything else: for all 52 entries: +0x28 = 0, +0x38
   = 0, +0x2C = 0xA0000000 | the entry's address, **+0x0C = 0xA0000000 | physical address of
   slave_entry (24300)** = 0xA0024300. No interrupt is sent: the CPUs must be in a loop that looks
   at +0x0C (the IO4 PROM's, as on the IP19: I). Then the master counts down from 0x3FFFFFC in two
   instructions (67 M rounds).
2. `slave_loop` (24180, cached): marks slave_loop_ready[virtual id] = 1; then for ever: counts down
   from **0xFFFFFF** (`bnez t4,.` / `addiu t4,-1`: 16.8 M rounds between two looks), loads +0x0C
   (uncached); not 0: magic checked, sp = +0x38, +0x0C = 0, a0 = +0x2C, jump. Bit 29 of a launch
   address chooses 0x9000... (uncached), else 0xA800...
3. `mlreset(0)` waits for slave_loop_ready[] (3.1).
4. `allowboot` (11694): for each other CPU: +0x2C, +0x10, +0x30 = 0; if enabled: +0x38 = its PDA's
   boot stack (pda+0x3C0), flush_cache on the master, +0x2C = the entry's address | 0xA0000000,
   +0x0C = 0x80000000 | physical of `bootstrap` (12d18); if not: +0x0C = 0xBFC00028 (FLASHLEDS).
   Waits up to 500,000 us x number of CPUs in us_delay(1) steps while CPUs come through one at a
   time (cb_wait at gp-0x7EFC, dobootduty 112ac). One that doesn't come: message and it is marked
   absent.
5. `bootstrap` → `cboot` (3.1). At most 64 CPUs (a message above that); numbers up to 0x33 can be
   sent interrupts.

NMI: init_nmi_dump (11d58) puts nmi_dump's address | 0xA0000000 (or 0x80000000 |) in the GDA's
g_nmivec unless a debugger has. Reboot: EV_KZRESET = 1.

### 5.2 The idle loop

`idle` 167950 → [spl0; flush_console; `delay_for_intr` (one `ld` of EV_CEL); PDA+0x50 = 1] → `while
(idlerunq()) wait_for_interrupt();` → `wait_for_interrupt` 1678ec: `while (local_idle() &&
!idler());`. No WAIT instruction, no bus clock, no device register, no SC in the inner loop. C.

| function | looks at |
|---|---|
| local_idle 1238d8 (12 words) | PDA+0x39a (byte, cleared if set), PDA+0x3b0 (p_nextthread, 64 bits), PDA+0x390 |
| idler 123730 (106 words) | PDA+0x3a0 (cpuid), pdaindr[cpu].pda+0x39b, the CPU's cpuset number (16-bit table), PDA+0x4d0 (byte: am I the idler), the cpuset's record (0x80 bytes): +0x10 count, +0 idler's CPU (word), +0x58; record 1's +0 |
| idlerunq 12390c (121 words), the one idler only | the same and every other CPU's queue in turn, nearest first, by local_idle and pda+0x39a/0x39b |

The same shape as the IP19's (k19: wait_for_interrupt and local_idle are word for word
the same but for addresses; idler, idlerunq and idle differ in a few instructions through -mips4).
What the emulator does for the IP19's idle CPUs, a loop whose registers and memory are unchanged,
works on this loop as it is (I: from docs\ip19.md "An idle CPU" and the code above).

### 5.3 CPU-to-CPU actions

`cpuaction` 191414 → `nested_cpuaction` 191308: a block (function, 4 arguments, next at +0x28) goes
into the target's list at pda+0x100 (lock +0, free list +8, head +0x10, tail +0x18), then
`sendintr(cpu, 0xAB)`. `sendintr` 1a954: EV_SENDINT = **0x7300** | destination (0x7400 for TLB
actions); destination = slot << 2 | cpu, 0x40 | group, or 0x7F for all. New against the IP19: **the
write is done under configLock at spl7** and followed by an uncached load of EVERROR (`flushbus`:
`lw zero` 0x9000000000002800), because of MULTIPLE_CFG_WRITE_WAR. Received by `cpuintr` 1aa98 (error
action, doacvec, doactions 191268) or tlbintr. C.

### 5.4 Caches: what is done, and what makes other CPUs drop code

The routines, all in one block (C, k22, every word read):

| function | words |
|---|---|
| `flush_cache` 12918 | __cache_wb_inval(0xa800000000000000, scache size) |
| `__cache_wb_inval` 129a0 (a,len) | len <= D size: per 64 bytes CACHE 0x10 (I hit inval) +0, CACHE 0x15 (D hit WB inval) +0, +0x20. Longer: **index ops** over one D size, per 64 bytes: CACHE 0 at +0 and +1 (I, both ways), CACHE 1 at +0, +1, +0x20, +0x21 (D index WB inval, both ways) |
| `__cache_hwb_inval_pfn` 12480 (off,len,pfn) | the same hit loop at 0xa8... \| pfn << 14 \| off |
| `__dcache_inval`, `__dcache_wb` 12a30, 12978 | CACHE 0x15 per 32 bytes, both (never a plain D invalidate) |
| **`__cache_exclusive`** 12940 (a,len) | per 128 bytes: `ll a2,0(a0); move a3,a2; sc a2,0(a0); beqzl a2,retry; nop` : **writes the word back unchanged** |
| `cacheOP` 12a58 | any op, by a table; only for `ecc_init` and the error code (7) |

- Secondary cache operations: **only at start**. Each CPU's `ecc_init` (25f28) cleans its new 4 KB
  cache error frame out of the caches with CACHE **0x17** (S hit WB inval) once per 128 bytes (32
  times; the first CPU also over a table of 0x1F8 bytes and one word), through `cacheOP` 12a58,
  which writes TagLo, TagHi and ECC (CP0 28, 29, 26, by mtc0) before each operation and reads them
  back after it. C. Else 0x3, 0x13, 0x17 appear only in helpers nobody calls and in the error code;
  `_baduk`, `_munge_decc` use 0x10/0x15 (purpose not looked at). No Cache Barrier (0x14) anywhere.
- The way is chosen by address bit 0 (`+1`, `+0x21`), as the manual says for index operations.

**After writing code** (`cache_operation` 168180 with ICACHE_COHERENCY, from cacheflush(), a
debugger's breakpoint, copied text pages, the patched refill handlers...) → `_bclean_caches` 167e5c:
- a range **within one page** (also by K0 address): `sync_dcaches_excl` 10cf4 on the K0 address:
  CACHE 0x15 on every line, then `__cache_exclusive`: the SC takes each 128-byte line away from all
  other CPUs' secondary caches, and with them their primary I-caches. **No interrupt, no cache
  operation on the other CPUs.** Then `clean_icache` on this CPU: CACHE 0x10 + 0x15 by K0 address.
- a longer K0 range, or "everything" (more than twice the secondary size, or an address that can't
  be resolved): `clean_icache_action` by cpuaction on every CPU, one after the other (`cachesema`),
  index operations over the whole primary caches there.
- The IP19 does the first with a temporary exclusive mapping and one load per line. The rule for the
  emulator is the same (docs\ip19.md: a store marks decoded words stale for all CPUs). **New: 128
  SCs per 16 KB page that don't change memory.** They needn't mark anything: the bytes that did
  change were written by stores or DMA before. If they do mark, every cacheflush() throws away one
  block per 128 bytes of code (I).
- valid_icache_reasons / valid_dcache_reasons (gp-0x6B98, -0x6B94): I/O coherency and VCE reasons
  removed at mlreset, so DMA buffers are never flushed.

Data: `io4_doflush_cache` (131e0) handles the IO4's cache of address tables: on the IP25 by plain
cached loads of the lines. C (6.5.5).

## 6. Graphics: the RealityEngine2 from an IP25

**In short:** the FCG, its registers, DMA, interrupts, context switch and the FIFO's positional
stream are the same as with an IP19. Only the way into the FIFO differs: the R10000 gathers the
stores itself (uncached accelerated), **the command number is stored as data instead of being in the
address**, and a flush is any uncached load. The libraries that do it are other files, chosen by the
CPU board when IRIX is installed.

### 6.1 The gatherer's addresses and registers

- Kernel address 0xbe00000018300000 (C, k22's literal pool, gp-0x5AD8; EV_WGINPUT_BASE in
  `sys/EVEREST/IP25.h`): bits 63:62 = 2 (xkphys), 61:59 = 7 (uncached **accelerated**), 58:57 = 3
  (the uncached attribute, put out on the bus only), physical 0x18300000. An address decoder must
  drop bits 58:57, not take them for an address error.
- The CC of the IP25 has no gatherer of its own any more; its registers stay at the IP19's places
  (C, `sys/EVEREST/IP25.h`):

| register | IP25 | IP19 |
|---|---|---|
| 0x18000300 | EV_GRDST | EV_WGDST |
| 0x18000308 | EV_GRCNTL: bit 0 enable, bit 1 word swap, bit 2 ignore command | EV_WGCNTRL |
| 0x18000340 | not used | EV_WGCLEAR |
| 0x18300000 read | not used (no "how full" register) | bits 0x23F3F: polled until 0 |
| 0x18300000 written | commands and data | (command << 5), + 0x1FE0 = flush |

- **GRDST = 0x400000000 | window << 30 | adapter << 27 | (slot << 2 | cpu) << 8 | 0x8000**, plus
  0x10000 for the last word of a context switch: bit for bit the IP19's WGDST. C (venice_init_pcx
  32aa5c, VENICEpcxswitch 328a14, venice_deact_pcx 32ac1c). A detached pipe gets 0xdeadc0debabeface
  (318bec ff.): stores after that must go nowhere, quietly.
- **GRCNTL = 3** for the RealityEngine2; `gfx_flow_attach_me` (318bec; for graphics with flow
  control: InfiniteReality, I) writes 1 there, where the IP19 writes 3. The word swap puts the two
  words of a gathered doubleword into program order (I): the FIFO must see the words in the order of
  the stores.

### 6.2 The flush, and changing the destination

Every flush in the kernel (C: venice_init_pcx, VENICEmapgfx, VENICEpcxswitch, VENICEpcxswap,
venice_act_pcx, venice_deact_pcx, venice_retrace 32a5fc, `gfx_flow_flush_my_wg` 318c70):

```
ld   at, 0(FCG page)          ; pipe+0xC58: an uncached load from the adapter
ld   v0, 0(0x9000000018020000) ; EV_RTC
```

The IP19 stores 1 to 0x1FE0 and polls. A user program flushes with one `lw` from the bus clock
mapped at 0x1C000 (6.3). The R10000 sends what it has gathered at any uncached load or store, at a
partial-word store, and at a change of the attribute; SYNC, CACHE operations and other CPUs'
requests don't touch it (um 55, 92). Gathering "identical" (all stores to one doubleword address)
words and doublewords mix freely. So **with a gatherer kept in the emulator, every uncached load or
store of that CPU has to empty it first** (not only those of graphics registers; GRDST and GRCNTL
are such stores). `sync` need not.

To take a pipe: flush; `sd 3` → GRCNTL; at spl6 `sd` GRDST. In an outgoing context switch
(venice_deact_pcx, the same words as on the IP19 but in-line): `sw 0x30A`; flush; GRDST | 0x10000;
`sw 0xBAD2BABE`; flush; GRDST without it; then 0x399, 0x3C1, 0x3CB, 0xA1B2C3D4, 0x38B, 0xF1F0F1F0,
0x342 + three words, 0x308 + 4 words, 0x308 + 4 words; `ld` RTC.

### 6.3 What is mapped into a process

`VENICEattach` (3275d8): the user names a base B (page aligned), 6 segments of 16 KB, 11 for a
privileged one (the X server). `VENICEmapgfx` (3282dc) fills them at the first fault. The libraries
use **B = 0x4000**. C (kernel: both functions; libGLcore: the addresses in it).

| address | what | PTE bits 5:3 on the IP25 | IP19 |
|---|---|---|---|
| 0x4000 | **the FIFO: physical 0x18300000** | **7, uncached accelerated (0x38)** | 2, uncached |
| 0xC000 | 0x18308000 | 7 | 2 |
| 0x14000 | a page of memory shared with the kernel | 5 (0x28) | 5 |
| 0x18000 | the FCG's page + 1 | 2 | 2 |
| 0x1C000 | the bus clock 0x18020000, by the library itself: syssgi(13) for the address, mmap of /dev/mmem | 2 (I) | the same |
| privileged: 0x8000, 0x10000 | 0x18304000, 0x1830C000 | 7 | 2 |
| privileged: +0x1C000, +0x24000, +0xFC000, +0x17C000, +0x1FC000 from B | FCG pages and windows of the adapter | 2 | 2 |

- Why three of the pages exist (I): on the IP19 the page of the address is part of the command's
  number: 0x4000 commands 0-0x1FF, 0x8000 (privileged) 0x200-0x3FF, 0xC000 0x400-0x5FF, 0x10000
  (privileged) 0x600-0x7FF. On the IP25 a user process can write any number as data; the other pages
  are mapped but the libraries never use them.
- The PTE's software bits for the uncached attribute (EntryLo 63:62) are **always 0** on an IP25:
  the macros exist for the Origin only (C, `sys/immu.h`).
- So the fast path of the JIT's store: a page whose C = 7 and whose frame is 0x18300000 >> 14 =
  0x60C0.

### 6.4 The commands are in the data

C, in all three users of the FIFO; each pair is the same command:

| | IP25 | IP19 |
|---|---|---|
| kernel, venice_retrace | `sw 0x3D2 → 0; sw count → 0; 8 times: sw 0x190 → 0, sw 0 → 0` | `sw count → 0x7A40; 8 times sw 0 → 0x3200` |
| X server, venDrawSolidRects | `sw 0x169 → 0; sw x0; sw y0; sw x1; sw y1`, all → 0 | `sw x0 → 0x2D20; sw y0, x1, y1 → 0` |
| GL, glVertex3fv (libGLcore, IP25RES64 / IP19REV32) | `sw 2 → 0x4000; swc1 x; swc1 y; swc1 z`, all → 0x4000 | `sd xy → 0x4040; sw z → 0x400C` |
| GL, glFlush | `lw` from 0x1C000 | `sw → 0x5FEC` (command 0xFF) |

- 64-bit and n32 libGLcore alike: **1,899 `sw` and 485 `swc1` instructions with the address
  0x4000($zero), and nothing else**: no doubleword stores, no other offset of the page. (The IP19's
  n32 one: 1,353 `sw`, 364 `swc1`, 143 `sd`, 279 `sdc1` at many offsets.) The kernel's bulk copy
  does 32 `sw` to one address (`venice_ip25_word_aligned_32`, 334b50) where the IP19's does 16 `sd`
  (venice_ip19_quad_aligned_32).
- In the emulator (sys\fcg.asm) a store at offset 0 is "data" and goes through `word_in`, which
  reads the stream by position: right for in-line commands too. The fast path for runs of stores
  (`run_in`) knows a command by its offset, so the IP25 has one of its own that walks the words with
  the mapper's counts (`run_in25`).

### 6.5 The interrupt handler's part: "partial line" (InfiniteReality only)

`handle_intr_wgflush` (140fc) / `wgflush_start` (14148): every
interrupt compares the user's **sp with -1775**. If equal, the user was inside a run of 16 `sd` that
must not be split: the kernel finishes the run itself (a2, a3, a4-a7, `$12`-`$15`, t8, t9, v0, v1,
s2, a0 to 0..0x78 of a1, sp being AT's copy) and moves EPC to the end of it. None of the
RealityEngine2's files has an instruction that loads -1775 into sp (searched: libgl and libGLcore
n32, libGLcore 64, res.so; not the o32 ones). C for the code and that search, I for who uses it.
Nothing to emulate beyond ordinary instructions.

### 6.6 Files: a disk for an IP19 won't do

IRIX installs by CPU board (the package files' `mach(...)`, read from 6.5.22's product descriptions;
C): kernel objects /usr/cpu/sysgen/IP25boot, /stand/sash (64-bit), symmon, irix.sm; the R10000
variants of libc, libm, libfastm, libmp and others; perfex, ecstats; and for the RealityEngine2
(GFXBOARD=VENICE SUBGR=IP25):

- /usr/gfx/arch/**IP25RES** (o32), **IP25RES32** (n32), **IP25RES64** (64-bit): libGL, libGLcore,
  libgl..., found through links in /var/arch; an IP19 has IP19REV*.
- the X server's module: /usr/lib/X11/dyDDX/**res.so** (IP19: rev.so).
- the microcode /usr/gfx/ucode/RE/fcg_ge.u, fcg_cp.u: the same code as the IP19's. fcg_ge.u differs
  in 4 bytes (a checksum at 6-7 and the build's date text), fcg_cp.u in stamps and path names.
  Anything that recognises microcode by a hash of the whole file must know both. C (compared byte by
  byte).

An IP19 disk booted on an IP25 would (a) have no IP25 kernel (C) and (b) write commands by address,
which would go in as data (I). The disk needs an installation on the IP25 itself, or `inst` with the
hardware set to IP25. **The last release with IP25 files is 6.5.22** (November 2003): 6.5.23 to
6.5.30 have neither the IP25's kernel objects nor any IP25RES library. C (all 6.5 releases' `eoe`
descriptions listed). So 6.5.30 is not possible on this machine; the same holds for the IP19.

### 6.7 What the MIPS IV programs use (for the JIT's order of work)

Counted by instruction words in the 6.5.22 files (C; static counts):

| | kernel | libGLcore n32 | X's res.so |
|---|---|---|---|
| movz / movn | 1344 / 1015 | 712 / 388 | 0 |
| movf, movt (integer) | 0 | 108, all 8 condition codes | 0 |
| movf.s/.d, movt.s/.d | 0 | 363 | 0 |
| madd.s / madd.d | 0 | 2968 / 186 | 0 |
| msub.s, nmsub.s / .d | 0 | 297 / 6 | 0 |
| nmadd, recip, rsqrt, indexed loads and stores (lwxc1...), prefx | 0 | 0 | 0 |
| pref | 127 (hints: 0 76, 1 48, 4 1, 7 2) | 0 | 0 |
| bc1 with condition codes 1-7 | 0 | 842 of 1097 | 0 |
| compiled for | MIPS IV | MIPS IV | MIPS III |

## 7. Errors, probes, cache errors

### 7.1 What must read as zero in a healthy machine

| register | read by | when |
|---|---|---|
| ERTOIP 0x18000900 (config 0x28 of each CPU) | cc_error_log 9430 (Cause bit 13's handler; also every probe) | an interrupt, a probe |
| ERADDR 0x18000918: bit 42 = valid | the same | the same |
| the A chip's errors: board config 6 (7 = read and clear) of each CPU board | ip_error_log/clear 9228/91dc | at the end of the IO4s' start (`everest_error_clear`, from evio_init 15c14), after errors |
| IO4 config 9 (Ebus errors) & 0x3FF, 10 (clears) | clear_io4_speculation ccb0; io4_check_badaddr 184a4 | **every clock tick on CPU 0** (3.7); every probe |
| IO4 Ibus error (in the IO adapter) & 0xFFFF | io4_check_badaddr | every probe |
| MC3 Ebus and memory errors | mc3_* | errors, scrubbing |
| Cause bit 14 | _badaddr_val | every probe: a 1 there makes it fail |
| CacheErr (CP0 27), TagHi/TagLo | the 0x100 vector only | never |

C (functions read). A machine in which nothing ever sets these needs no more than that; the rest of
this section is what happens if one is set.

### 7.2 ERTOIP and its companions

Reading 0x18000900 shows the bits, writing them to CERTOIP (0x18000908, mask 0x1FFFFF) clears them.
A bit that is set and enabled in EV_ILE raises Cause bit 13 (4.1). C, `sys/EVEREST/everror.h` and
6.5.5.

| bit | meaning | what cc_error_log does |
|---|---|---|
| 1 | double-bit ECC error (write or intervention) | fatal |
| 2, 17 | single-bit error (interrupt; on SysAD) | message, ECCSB \|= 1 (single-bit checks off), cleared; tunable panic_on_sbe |
| 3 | the bus tag RAM's parity | counted; ERTAG & 0x7FFF read; cleared until a limit |
| 4 | the A chip's address parity | fatal |
| 5, 6, 7 | time-outs: my request, my read's data, my intervention | fatal outside a probe |
| **8** | "address error on my request" | **cleared and forgotten**: speculative loads cause it all the time on real machines |
| 9 | data error on my request | waits 10 ms and looks again: gone = no error (another CPU's probe) |
| 10, 11 | bus and A_SYNC disagree; the CPU sent bad data | fatal |
| 12-15 | the D chips' parity, 16 bits each | a user's VME probe is checked first (uvme_errclr); else fatal |
| 16, 18, 19 | double-bit on SysAD, SysState parity, SysCmd parity | fatal |
| 20 | more than one error | cleared if alone |

- ERADDR (0x18000918): bits 39:0 address, 41:40 cause (1 read response, 2 write data, 3
  intervention), 42 valid; written 0 to clear. ERSYSBUS_LO/HI (928, 930) are read only for the
  report. All are copied to EVERROR (0x2800) and EVERROR_EXT (0xA00).
- "Fatal" = `everest_error_handler` (8a78): all CPUs stopped, all registers logged, the failure
  analyser, panic.
- `cc_clear_all_cpus_error` (98bc) writes the given bits to config register 0x29 (CERTOIP) of
  **every other CPU**, one write each. So 0x29 of all CPUs must take writes.
- A chip error register: bits 12-15 ("address here" time-outs) are ignored (speculation), 4 and 5
  address errors, 8-11 CC to D parity.

### 7.3 Probes: badaddr and friends

C, all words read; as on the IP19, with other checks.

1. `probe_common` (18a30): an address that isn't in an IO4's small or large window, or whose adapter
   isn't enabled in EVCFGINFO, returns 1 **without any access**. (Physical memory and the CC's
   registers can't be probed.)
2. It locks, moves to **CPU 0** (setmustrun(0)), Status = 0x80.
3. `_badaddr_val` (22210): Status = 0xA0; nofault = 1 (kthread+0xF6, or PDA+0x404 before there are
   threads); one lb, lh, lw or ld; the value is stored; `lw zero, 0x9000000000002800` (uncached, to
   wait for the first); then `mfc0 Cause; andi 0x4000; bnez baerror`. Writes (`_wbadaddr_val`
   2232c): the store, three uncached loads, the same test, and 300 us of waiting.
4. After it `is_buserror` (18864), **whatever the result**: writes CERTOIP bit 9 on all other CPUs,
   clears every MC3's errors, reads the IO4's Ebus and Ibus errors (any bit = failed; the two bits
   INVDIRTYCACHE and TRANTIMEOUT = fatal), reads ERTOIP (`cc_check_badaddr` 1841c): any bit outside
   0x10F160 (5, 6, 8, 12-15, 20) is fatal, one of those = failed; and the VMECC's or HIPPI's own.
   **The IP19 differs here**: its kernel allows 0x70 (4, 5, 6) and panics on bit 8, the one that an
   address nobody has sets (docs\ip19.md). The IP25's clears bit 8 first and forgets it, so there it
   does no harm. C (k19:18f48).

**What an emulator has to do for a failing probe: give a bus error exception (ExcCode 7) at the
load**, or before the uncached load behind it. VEC_dbe (24a30) → k_trap → nofault → `baerror`
(2243c) → 1. ERTOIP, the IO4's error registers and BadVAddr can stay untouched. If ERTOIP bits are
to be set too: bit 5 or 6. I (from the code; it is what the emulator does for the IP19). The R10000
has no register with a bus error's physical address (the R8000's BadPAddr); `VEC_dbe` stores the CPU
number at eframe+0x140 and no more, and for a message the kernel decodes the instruction at EPC
(`find_buserror_info`). The CP0 registers that this kernel reads anywhere: 0-5, 8-17, 20, 22 and 25
(their drivers), 26-30; written besides: 6, 18, 19, 21; never written: 1, 8, 15, 16, 27. C (all
mfc0, dmfc0, mtc0, dmtc0 of the listing).

### 7.4 Bus errors outside a probe

- User mode: `dobuserr` (18bf4) → uvme_errclr (a user's VME access) or SIGBUS with a message. Kernel
  mode without nofault: panic.
- Instruction bus error (ExcCode 6): VEC_ibe (2add0) sets the frame's BadVAddr = EPC (+4 in a delay
  slot). First `ibe_isbogus` (137d5c; T5TREX_IBE_WAR): it reads the instruction with _badaddr_val by
  its physical address and, if that works, **returns to run it again**: real R10000s sometimes gave
  false ones. Nothing to emulate.

### 7.5 Cache errors

- Start: `ecc_init` (25f28) on each CPU: a 4 KB frame per CPU, cleaned out of the caches (5.4) and
  then used uncached; the table of frames (index SPNUM & 0x3F) has its uncached address at
  0x9000000000000A00.
- Vector 0x100 → `ecc_exception` (7b40): k1 kept in **LLAddr (CP0 17)** and k0 in EV_SCRATCH
  (0x18000500), LED register changed, ErrorEPC, TagHi, TagLo, CacheErr read, `ecc_handler` 26248,
  ERET.
- `splecc` (19c28) sets Status.DE (bit 16) and CEL 0x7F, splxecc (19c78) clears it: the only place
  with DE = 1.
- The kernel relies on EV_SCRATCH being a plain 64-bit register per CPU (also in the cache error
  vector only). C.

### 7.6 Panics

The failure analyser only reads the saved copies in EVERROR. To it, bit 8 of ERTOIP and the A chip's
"address here" bits mean little on an R10000 (6.5.5). dump_hwstate prints the registers of all CPUs,
but no CPU reads another's: `everest_error_log(1)` (86d0) sends a CPU action to everybody
(`everest_error_sendintr(2)` c994: SENDINT = 0x737F), each CPU runs cc_error_log on its own
registers and stores them in EVERROR, and nobody waits for it; then come the A chips (config 6), the
MC3s, the IO4s and their adapters. C (functions read). No read of another CPU's shadow registers
0x28, 0x2A-0x2F was found; only 0x29 is written (7.2). I (a search by offset).

## 8. R10000 features in the kernel

### 8.1 What it uses and what it doesn't

Counted in the listings of both 6.5.22 kernels (C):

| | IP25 | IP19 | |
|---|---|---|---|
| MOVZ / MOVN | 1344 / 1015 | 0 | everywhere; no other MIPS IV computation: no MOVF/MOVT, no floating point MIPS IV |
| PREF | 127 in 85 functions | 0 | 8.2 |
| SYNC | 42 | 42 | the same functions, the same number in each: nothing added for the R10000 (sv_*, mrpsema, nanotime, idle...) |
| LL, LLD | 706, 351 | 703, 331 | |
| SC/SCD followed by BEQZL | 1056 of 1057 | 979 of 1034 | `sc; beqzl retry; nop` (R10K_LLSC_WAR); the one BEQZ is in special_trylock 132dc. The IP19's spin locks use `beqz` with work in the delay slot |
| CACHE | 76 | 53 | 5.4; no Cache Barrier, so no speculation workarounds |
| CP0 21, 25 | yes | no | 1.4, 4.3 |
| uncached accelerated | graphics only (6) | no | no other PTE or address has C = 7 |
| WAIT, SSNOP | 0 | 0 | the idle loop spins (5.2) |

### 8.2 PREF

- Hints 0 (load, 76), 1 (store, 48), 4 (load streamed, 1), 7 (store retained, 2). MIPSpro puts `pref
  h, 0x100(reg)` into its loops, so **nearly all of them run past the end of the array** (up to
  0x280 bytes): the address may be unmapped, in the next page, or beyond memory. PREF must not take
  a TLB refill, an address error or a bus error; as a NOP it is right (the manual for the rules).
- The kernel's hottest loops have one inside. These are what page clearing and copying run (C):

```
bzero 66c0, loop 66ec (32 bytes a turn):  64840020 fc80ffe0 fc80fff0 fc80ffe8 cc870280 1487fffa fc80fff8
bcopy 6d50, loop 6dc8..6e68 (2 x 64 bytes): ld x8, pref 4,0x180(a0) in the first half; ld x8, pref 7,0x180(a1) in the second;
      each half: 8 ld (+0 +10 +8 +18 +20 +30 +28 +38), 8 sd in the same order; ends by beq / bne on a1 = a3
in_cksum 73c4 ff.: ld + daddu + sltu + daddu, 128 bytes a turn, pref 0,0x180(a0)
```

  The IP19's bzero loop has the same shape without the PREF. A JIT that recognises the IP19's by its
  words won't recognise these.

### 8.3 The spin locks and the levels

The same words as the IP19's: `splx` (199c8), `spl7`, `mutex_spinunlock` (1f0c00, 29 words),
`nested_spinunlock`, `mutex_bitunlock`. Different only by the order of a few words, the BEQZL and
the missing NOPs behind MTC0: `mutex_spinlock`, `nested_spinlock`, `mutex_bitlock`, `spl6`, the
atomic functions. C (words compared).

`mutex_spinlock` 1f0b94 (the lock is bit 0 of a word):

```
40026000 mfc0 v0,Status        ; PDA+0x4c = the CEL level in software
900dc04c lbu  t5,PDA+0x4c
344c0001 398c0001              ; t4 = Status with IE = 0
344e9b00 ori  t6,v0,0x9b00
408c6000 mtc0 t4,Status        ; <- "busy" comes back to here
240f0074 li   t7,0x74
c0880000 ll   a4,0(a0)         ; <- a failed SC comes back to here
31090001 1520000e              ; bit 0 set: busy
35080001 e0880000 5100fffa 00000000   ; ori, sc, beqzl, nop
340aff00 01af082a 39ce9b00 10200002 00000000 a00fc04c  ; level = max(old, 0x74)
408e6000 mtc0 t6,Status        ; IM without 0x9B00, IE as it was
004a1024 03e00008 004d1025     ; v0 = old IM | old level
busy: 40826000 1000ffeb 00000000 ; mtc0 v0,Status: interrupts for one moment, then again
```

- **No SYNC around locks**, neither when taking nor when giving back (`lw; xori 1; sw`). The kernel
  relies on loads and stores being seen in program order, as on the R4400; the R10000 promises that
  too, whatever order it works in ("strong ordering", um 15). I (what the kernel relies on), C (the
  promise). On x86 threads the same care is needed as for the IP19: a store followed by a load of
  another word is the one order that x86 doesn't keep.
- **The IP25 kernel has no NOPs behind CP0 writes**: 128 of its 130 MTC0 Status, and nearly all MTC0
  of EntryHi, EntryLo, PageMask, Index and all TLBWI, TLBR are followed at once by a working
  instruction (IP19: 71 of 131 MTC0 Status by a NOP). The new IE, IM, ASID and TLB entry must hold
  from the very next instruction. C (counted).
- `mutex_spinunlock` ends in splx's body: EV_CEL is only written if the hardware's level (PDA+0x4d)
  is above the new one (4.2); then `sd`, and `ld` of the same register to wait for it.
- Interrupts off for a few instructions: `sr_ie_clear` 19cd4, `sr_ie_restore` 19cec use DMFC0/DMTC0
  of Status (64 bits).
- `mutex_io_spinunlock` 1f0aa0 does an uncached load of 0x2800 (`flushbus`) first.

### 8.4 LL/SC and the lines

- Reservations are on ordinary cached addresses; the kernel never does LL/SC on uncached ones (I:
  none seen in the functions read).
- `__cache_exclusive` (5.4) uses LL/SC without changing the word. **An SC that succeeds is taken
  there as "this CPU has the line, nobody else does"**.
- In **all 1,057 pairs** there are only register operations and branches between LL and SC (0 to 7
  of them, 1 to 3 in 1,047 pairs): no load, store, PREF or CACHE operation, so the R10000's rule "a
  cache operation or a miss may break the link" never matters. C (counted in the listing).

### 8.5 The remaining differences from the IP19's kernel, by function

Only in the IP25's: bzero_pref, bcopy_pref1/2, in_cksum_pref (labels in the loops above),
`__prefetch_load/store`, cc_clear_all_cpus_error, clear_io4_speculation, `__cache_exclusive`,
cacheOP, cache_tag_ecc, load_double_scc, handle_intr_wgflush, wgflush_start, `ecc_*` (25b04-26e78),
`hwperf_*` and `r1nk_perf_*`, madd/maddrnd helpers (22dcc, 23bc0, 29998: the software side of MIPS IV's
MADD for denormals), ibe_isbogus, tlb_vaddr_to_pde, evc_profil, `pioc*evctr*`,
venice_ip25_word_aligned_32. Only in the IP19's: the VCE handling (handle_vce), badva_isbogus,
cache_sync, the kernel stack pool by colour, swizzle_SPB, call_prom_cached. C (102 and 114 names).

Tunables with R10000 names that do nothing here: r10k_intervene, r10k_check_count and
r10k_progress_* belong to the Origin (C, 6.5.5);
r10k_gfx_write_war_on is 0 and no reader of it was found (I). `io4ia_war` is only set by its own
tunable or with more than one IO4 when one has an old IA chip (C, 6.5.5).

## 9. Reading a stopped kernel

From the memory and the CPUs' registers of panicked and running emulators, against the installed
kernel. **An installed `/unix` has other addresses than the CD's**: take it from the disk
(`tools/xfs.py IMAGE get /unix`) before looking an address up. C unless marked.

- **The pages every kernel stack is in.** Wired TLB entry 0 maps 0xffffffffffff8000: the even 16 KiB
  page is the running thread's kernel stack, the odd one, 0x...c000, the CPU's own data (PDA).
  0x...c018 there is `curuthread`, 0x...c020 `curkthread`. A process's number is at `proc` + 0x29c
  and its name at `proc` + 0x888.
- **An exception's frame** has 45 doublewords and lies directly below the interrupted stack pointer:
  `ep` in a panic's message + 0x168 = that `sp`. Its order: at, v0, v1, a0-a7, t0-t3, s0-s7, t8, t9,
  k0, k1, gp, sp, fp, ra, Status, LO, HI, BadVAddr, Cause, EPC, and the rest.
- **The kernel's mapped space**, 0xc000000000000000 on: a flat table of 64-bit PTEs, whose address
  is in `kptbl`: PTE = `kptbl`[(va - 0xc000000000000000) >> 14]. Its low 32 bits count (bit 32 is
  software's), and the frame is (PTE >> 6) << 12 with the two low bits off, for 16 KiB pages.
- **Loadable modules** (`ml list`; `sys/mload.h`). Registered at the boot and
  loaded at the first open: `ts_` (the tape daemon's device), `midi_` and `imidi_`. A module's text
  is in the mapped space or, when it is small, in the kernel's heap; the list begins at
  `mlinfolist`. A module's descriptor `cfg_desc_t` has the prefix at 0x20, flags at 0x40, the count
  of opens at 0x48 and at 0x68 the semaphore `m_transsema`, which a load, an unload and an open's
  first half hold. It is unloaded five minutes after its last close, or by `ml unld ID`.
- **Who panics** prints; the other CPUs then wait in `panicspin`. Their registers, from outside,
  still show what each was doing.
