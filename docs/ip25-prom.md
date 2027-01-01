# The IP25's PROM: from reset to the IO4 PROM

What the R10000 board's PROM does and what it needs of a machine, read in its code (2026-12-22). The
board as B2R has it is in [ip25.md](ip25.md); this file has the addresses and the detail behind its
section "The PROM". Every test below passes in B2R, with 1 to 24 CPUs.

`@39FC` is an offset in the image: CPU address 0x9000_0000_1FC0_39FC (0xBFC039FC). A statement that
carries such an address is CONFIRMED: read in IDA's listing of the PROM (a database of Ty's; not in
the repository). Other labels are written out. "Manual" is the R10000 user's manual, "kernel" IRIX
6.5.5's. "The CPU" is always the R10000 unless the R4400 or the IP19 is named.

The image: 256 KiB, "SGI Version 6", built on May 8, 1996; content ends about 0x1F200. It is n64
code linked at 0x9000_0000_1FC0_0000 (xkphys, uncached), entered at 0xBFC0_0000.

Units. RTC = the 47.619048 MHz Ebus clock at 0x18020000. RTC8 = RTC >> 8, 32 bits (helper @10B50):
5.376 us. delay_us(n) @3780 = n * 45 RTC ticks (5.5 % short). R(slot,reg) = physical `0x18008000 +
slot*0x800 + reg*8`; a CPU's own registers are reg = cpu << 6 | n. All SCC and configuration
registers are read and written with ld/sd at 0x9000_0000_18xx_xxxx.

Contents: 0 the short version; 1 what the emulator must provide (and what is different from the
IP19's board); 2 traps; 3 the boot table, interrupt test, LED trace, texts, times; 4 several CPUs; 5
vectors, the block at 0x400, exceptions, NMI; 6 the caches; 7 SCC and A chip; 8 memory; 9 structures
and NVRAM; 10 IO4, EPC, flash, hand-over; 11 CP0, instructions, clock, speed; 12 UART, system
controller, switches, codes; 13 POD and waits for a key; 14 PROM bugs; 15 open points.

## 0. The short version

1. **Flat memory is enough, the cache arrays are not optional.** Every tag and data word of I, D and
   S is tested through Index Load/Store Tag/Data and must come back to the bit (section 6). But
   nothing ever needs a line to *hold* memory: the stack in the D cache is physical 0xFE000-0xFEFFF,
   and nothing else writes there while it lives. The IP19's "cache mode" isn't needed: low memory is
   not zeroed through the caches here.
2. **R(slot, cpu<<6 | 0x20) bits 31:28 are the SCC's revision** (0 = A .. 4 = E). Give 4: the PROM
   then skips running code out of the I cache, and IRIX accepts the board (it panics below 'D';
   section 7.6). Give PRId 0x0925 (2.5): the kernel wants 2.3 or later.
3. Config reads **0x6C12A885** (INFERRED from the mode word 0x1012A885 at 0x400 and the manual's
   register layout). The PROM never writes it.
4. **MTC1 has to leave the upper half of the FPR 0** when the PROM's register set-up runs without a
   CPU reset (trap 3).
5. RTC starts at 0 at every reset, is below 150,000,000 when the arbitration begins (3.15 s; the
   PROM needs some 2.1 million instructions to get there), and is then waited for.
6. No PROM patch: the 32-bit ADDs of the IP19 PROM are DADDs here. No EAROM: nothing reads
   0x19000000-0x19003FFF.
7. The IO4's small windows are used at **physical 0x4_0000_0000**, not 0x1000_0000.
8. The IO4 PROM's first segment is started in 64-bit mode at 0xA800_0000_01B0_0110 with a0-a3 = 0;
   its loader takes PRId 0x09xx for the IP25 and starts segment 3 at 0xA800_0000_0180_0110. **That
   one loads only 64-bit ELF programs**: an IP19's 32-bit sash is refused (10.8).
9. The slaves are fetched from this PROM by the **IO4 PROM**, with MPCONF and interrupt level 8
   (4.7); they then wait in *its* loop, which looks at MPCONF +0xC each millisecond, and IRIX starts
   them from there by writing +0xC, **without an interrupt**. The stack at +0x38 is a 64-bit word.
   On level 8 the argument at +0x2C is lost (a PROM bug; harmless, the IO4 PROM passes 0).
10. All text before the EPC's UART works goes to the CC UART. The cache tests print there what they
    wrote and read. **Log that UART's bytes**: it is the best help for a first boot, with the LED
    values.

## 1. What the emulator must provide, in order

1. PROM at physical 0x1FC00000, 256 KiB (the file in roms\ has each word's bytes reversed). Fetches
   at 0xBFC00000, then at 0x9000_0000_1FC0_0480 on.
2. Status.SR (bit 20) = 0 at a cold reset. Status is then 0x24400080: CU1, FR, BEV, KX; IE is never
   set by this PROM.
3. All 32 FPRs with 64 bits; `$f0`-`$f5` and later `$f6`-`$f31` are the PROM's only memory before
   the stack (section 5.3).
4. CP0: section 11. TLB: 64 `tlbwi` of the same EntryHi (0xC000000000000000) with EntryLo 0: no
   machine check, no shutdown.
5. LED latch 0x19004000.
6. The cache arrays: section 6.
7. SCC: SPNUM (bits 6 and up 0), SYSCONFIG, RTC, RO_COMPARE, SENDINT, IP0/IP1, HPIL, CEL, CIPL0,
   IGRMASK, ILE, CIPL124, ERTOIP, CERTOIP, ECCSB; writes to GRCNTL (0x308), SCRATCH (0x500), ERADDR
   (0x918) swallowed. The CPU's own R registers 0x10-0x15, 0x20, 0x3E. Section 7.
8. CC UART: an 8251 whose status has bit 0 (transmitter ready) set. The system controller may be
   absent (then 2,000,000 polls pass).
9. Bus tag RAM 0x181C0000-0x181FFFFF: 0x8000 doublewords of plain memory a CPU.
10. A chip: R(slot,0) = mask of the CPUs there, R(slot,1) = **1**, R(slot,2) = a revision, 3 and 4
    writable, 7 readable.
11. IO4, EPC, map RAM, flash, NVRAM as for the IP19 (section 10); small windows at 0x4_0000_0000.
12. MC3 as for the IP19; R(slot,2)'s low nibble not 0 (section 8); 32 MB or more.

### 1.1 What is different from the IP19's board, for this PROM

| part | IP19 | IP25 |
|---|---|---|
| PROM | 128 KiB, a fix in memory for its ADD (`ip19_prom_fix`) | 256 KiB, no fix (the word 0x00852020 isn't in the image) |
| EAROM | bytes at 0x19000000 | none; the secondary's size comes from Config[18:16] |
| own R(..0x20) (IW_TRIG) | what was written | reads 0x40000000 after a reset (upper 32 bits 0). This PROM never writes it |
| own R(..0x3E) (cache size) | as written | as written, too: must read back; the PROM writes 5 - Config[18:16] = 3 for 2 MB |
| ERTOIP's mask | 0x7FF | 0x1FFFFF; bits 5, 6, 8 (the ones the modules set) mean the same |
| 0x308 | WGCNTRL | GRCNTL, 3 is written at each reset |
| 0x500, 0x918, 0x920, 0x928, 0x930, 0x938-0x948 | nothing | SCRATCH, ERADDR, ERTAG, ERSYSBUS lo/hi, DEBUG0-2 (section 7.1): plain registers do |
| 0x19004008-0x190041E8 | nothing | written by the NMI path (registers saved "behind" the LED): swallow |
| CPU's cache mode for the D stack | needed, its end matters | not needed |
| board type R(slot,1) | 1 | 1 as well |
| own R(..0x19) | 0x1F | neither PROM looks (only the IO4 PROM's command `scc` prints its low 4 bits); both use R(..0x20)[31:28] |
| own R(..0x14) | piggyback reads | the IO4 PROM writes 1 with a revision of 3 ('D') or more: swallow |

## 2. Traps

1. **HPIL ignores CEL and ILE** (@52A0): with CEL = 0x7F and ILE = 0 it must read the highest
   pending level, one register read after SENDINT.
2. **Cause bit 10 at once**: @54B8 `sd` SENDINT, @54D0 `ld` IP0, @54D8 `mfc0` Cause: the line must
   be up there, not at the end of a run.
3. **MTC1 and the FPR's upper half.** reg_init @968 clears the FPRs with `mtc1 $zero, $fN` and tests
   `dmfc1 $f0` and `$f5` == 0 over 64 bits (@AF8, @B14; else LED 0x21 flashes for ever). The R10000
   clears the upper half (manual p. 306, 313). A core that keeps it passes after a CPU reset that
   zeroes the FPRs, but not when the PROM is entered without one: the vectors 0x08, 0x10, 0x18, 0x20
   and 0x38 all call reg_init, and a program's values may be in `$f0` and `$f5` then.
4. **RTC**: must differ between two reads with one register read between them (@4ED8, @4F0C: else
   LED 0x15, flash 0x33); must be < 150,000,000 (0x8F0D180) at @3A50 (else flash 0x30), so it has to
   start at 0 at every reset, also at one that software asks for.
5. **SPNUM bits 6 and up read 0**: the NMI path compares the whole doubleword with GDA +0x10 (@F54,
   @F8C); everything else masks with 0x3F.
6. **A failed group interrupt hangs**: @5438 `bne` → `jr $ra` with ra = 0x53B8: an endless loop with
   LED 0x1B standing (not flashing). SENDINT 0x7F4F with IGRMASK 0x8000 must give HPIL 0x7F.
7. SENDINT = 0x50 (@4E58, @1364C) is a level 0 to a destination that is no CPU and no group; SENDINT
   = 0 (@547C) is level 0 to slot 0, CPU 0. Both must be harmless.
8. **The PIO drop test** (@FDFC, section 10.2): two `sd` to an adapter that isn't there: no
   exception; the IO4's error register must then read *exactly* 9, and IP0 bit 3 must be set. At its
   end ERTOIP itself is **written** with 0.
9. **"BIST? (y/n)"**: waits for a key if an MC3's R(2) has a zero low nibble (section 8).
10. EPC UART: RR0 bit 7 must read 0 (@158B4 loops while bits 7 and 0 are both on).
11. The R(..0x3E) register is read back for the size of the secondary (@14010, slaves @44D4): index
    into 24, 23, 22, 21, 20.
12. `dmtc0` is used on 32-bit registers (Status @4BB8, TagLo @1BD0, ECC, Compare, Index @5F08): it
    must write the low word. `mfc0` results are compared with `lw`'s sign-extended words.
13. CACHE stands in branch delay slots (@1724, @17DC, @1B58) and with odd addresses (bit 0 = the
    way): no address error.
14. A CPU board in slot 0 doesn't work: presence is asked by interrupt levels SPNUM*2, and levels
    0-7 are masked off (@13BC8 looks from slot 1).
15. A POD entry builds the D-cache stack again: on flat memory it overwrites guest memory
    0xFE000-0xFEFFF (matters only for an NMI from a running IRIX).
16. The stack's lines are zeroed by CACHE (data 0). On flat memory the page keeps its old contents:
    zero it at a reset to be the same. (It isn't harmless: a restart from IRIX without it gave "CPU
    02/00 has a downrev PROM!", 2026-12-22.)

## 3. The boot sequence (cold reset, one CPU that becomes the boot master)

### 3.1 The table

"flash n" = @32F0: the LED alternates 0 / n for ever (half periods of 0x30000 loops of 6
instructions); Ctrl-P on the CC UART enters POD there.

| # | @ | LED | what it does | if not |
|---|---|---|---|---|
| 1 | 0440 | | Status & 0x00100000 (SR) must be 0 | NMI path @D98 (5.4) |
| 2 | 0454 | 1 | Status = 0x24400080; `jr` 0x900000001FC00480; delay of 0x60000 loops, no clock (@15E8) | |
| 3 | 0968 | 1, 2 | Status again; GPRs and FPRs 0; `mult`; Cause, WatchLo, WatchHi, Wired, ECC = 0 (mtc0); EntryLo0/1, Context, Compare, XContext = 0 (dmtc0); `$f0`, `$f5` read 0, then hold A5A5A5A5A5A5A5A5; TLB: Index 63..0, EntryHi C000000000000000, Lo 0 (@5EF0; PageMask isn't written) | flash 0x21 |
| 4 | 04B0 | 17 | `$f0` = 0x1000 ("slave"); UART command register 0x400 = 0, 0, 0, 0x40, **0xCE**, 0x15 (@3388) | |
| 5 | 04E4 | 18, 3 | I-cache test @1664 (6.4) | text on the CC UART, flash 0x23 |
| 6 | 0520 | 4 | D-cache test @1A94 (6.5) | text, flash 0x24 |
| 7 | 053C → 4E1C | 8 | SENDINT = 0x50. SYSCONFIG has this slot's bit in 15:0 and in 31:16. RTC, SYSCONFIG, RTC: the two times differ. R(..10), (..11), (..12), (..13) = 78, 56, 34, 12, a SYSCONFIG read, then RO_COMPARE (0xA00) == 0x12345678 over 64 bits; then 0, 0, 0, 0 → 0 | LED 14, flash 0x32; time: LED 15, flash 0x33 |
| 8 | 0544 → 0BB0 | 9, A, B | `$f4` = ERTOIP; I, D, S invalidated (6.7); IGRMASK = 0, ILE = 0, CIPL124 = 0, CERTOIP = all ones, GRCNTL (0x308) = 3, ERADDR (0x918) = 0; ECCSB (0x910) = 0xA if R(..20)[31:28] >= 3 **and** Config bits 8:7 == 0, else 0 (0 with this mode word); R(..15) = 0; `$f0` = 0 | |
| 9 | 054C | | R(..14) = 0; R(..3E) = 5 - Config[18:16]; `$f0` bit 1; delay of cpu * 2048 us | |
| 10 | 0680 | 19 | A chip register test @51A4: its table is empty | (flash 0x34) |
| 11 | 06A8 | 1A | read R(slot,7); R(slot,4) = 5,000,000; R(slot,3) = 0x40 | |
| 12 | 0794 → 52A0 | 1B | interrupts (3.2) | flash 0x1B |
| 13 | 39FC | 1D | text; RTC < 150,000,000 at the first look; then wait until it isn't (3.15 s after the reset) | flash 0x30 |
| 14 | 3A8C | | arbitration (4.1) | becomes a slave |
| 15 | 4A24 | 1E | 50 ms; LCD; 50 ms; asks the system controller for the switches (12.2). Switch 0x10: `$f0` bit 7, LCD, step 16 left out | no answer: 0 |
| 16 | 4AC4 | 22, 4 | the D-cache test again | LCD "* FAILED *", 50 ms, @4C04 (4.4) |
| 17 | 4B50 | A, B, B, 23, 23 | D, S, S invalidated; the D-cache stack @2C78 (6.8); Status = 0x24400080 (dmtc0) | |
| 18 | 4BE0 | 24 | to main @14CC4 | |
| 19 | 14CC4 | | EVCFGINFO built on the stack @133EC (9.1; asks for the switches a second time; Count measured, 11.3). Time-outs @1364C: IO4s R(10) = 5,000,000 and R(F) = 4,000,000, MC3s R(7) = 5,000,000, SENDINT = 0x50 | |
| 20 | 14DD0 | | an IO board exists (@13368) | code 0x46, no EPC UART, POD in step 30 |
| 21 | 14DEC → F564 | | IO4 and EPC (10.1-10.4) | code kept, LCD text, the same |
| 22 | 14E48 → 155D4 | | EPC UART (10.5); from here it is the console (`$f0` bit 8), but in manufacturing mode | |
| 23 | 14ED8 | | `$f0` bit 2: POD. Banner @14A18, a line for each switch that is on | |
| 24 | 14FE0 | | inventory @13794 (NVRAM), CPUs @13BC8 | |
| 25 | 15034 | 5 | S-cache test @23B4 (not with switch 0x10) | code 3 (data) or 0xC (tags), @4C04 |
| 26 | 15104 | (E) C, C, 9, B | bus tags tested @2980, cleared twice @1FFC, I and S invalidated, D not (not with switch 0x10) | code 0xE, @4C04 |
| 27 | 151A0 | | SYSCONFIG[47:32] != 0: a memory board | POD, code 0x33 |
| 28 | 151D4 → 12C44 | | memory (8) | code kept, POD after step 29 |
| 29 | 152BC | | EVCFGINFO (0x6E8 bytes) to physical 0x2000 (not with switch 4); MPCONF and GDA @14010; SENDINT = 0x741: the slaves start their tests | |
| 30 | 15374 → 5870 | A | stack to uncached memory: sp = 9000000000980000 + (SPNUM << 16); D invalidated, no write-back; then @F1D4: ERTOIP looked at (7.5), slaves waited for (4.5), sizes printed; IO4's code != 0 → POD; pending cleared; CIPL124 = 6; CERTOIP = 0xFFFFFFFF; switch 0x20 → POD; R(slot,0) of every CPU board (4.6); < 32 MB → POD, code 0x32 | |
| 31 | 15BA4 | 25, 29 | IO4 PROM loaded (10.6) | POD, code 0x47-0x4B, 0x4E |
| 32 | 3848 | C, B, 9, A | bus tags cleared; S, I, D invalidated by index; TLB cleared; `jr` to the IO4 PROM | |

Not there, unlike the IP19: zeroing of low memory through the caches, an endianness step, EAROM
reads, a register test of the CC (it is in the image, @4C80, but nothing calls it).

### 3.2 The interrupt test, @52A0

1. Status.IE = 0. CEL = 0x7F, ILE = 1; HPIL must be 0 (code 0x3F). ILE = 0. CIPL0 = 0x7F, 0x7E .. 0
   (128 writes: "clear pending", @5540).
2. For level = 0..0x7F: SENDINT = level << 8 | SPNUM; ld R(slot,2); HPIL must equal the level
   (0x3E). Nothing is cleared in between.
3. Clear pending. IGRMASK = 0x8000; SENDINT = 0x7F4F; ld R(slot,2); HPIL must be 0x7F (else trap 6).
   Clear pending; IGRMASK = 0.
4. CEL = 0; ILE = 1; SENDINT = 0; SENDINT = 0x100 | SPNUM; ld IP0; Cause & 0x400 must be set (0x3C).
   Clear pending; ILE = 0.

IP0 and IP1 are read, never written. Cause bit 10 (IP2) is the only line it looks at: the others
(comparator, UART, errors, Count) aren't tested.

### 3.3 LED trace of a good boot

Boot master: 1, 1, 2, 17, 18, 3, 4, 8, 9, A, B, 19, 1A, 1B, 1D, 1E, 22, 4, A, B, B, 23, 23, 24, 5,
C, C, 9, B, A, 25, 29, C, B, 9, A (then the IO4 PROM's). Slave: the same up to 1D, then 28, then 9 /
6 alternating (140,000 looks each); its tests: 4, 3, 5, 9, A, B, C, 9, A, B, 2D, B, 9, A, then 9 / 6
again. Started by the IO4 PROM (level 8): 29, C, B, 9, A. (From the code's order; every store to
0x19004000 in the image was listed. delay_us writes none, unlike the IP19's. The blocking UART read
@33F0 blinks 1 / 2 every 200,000 polls.)

What a standing or flashing LED means: flash 0x21 FPU registers; 0x23, 0x24 cache tests; 0x32 SPNUM,
SYSCONFIG or RO_COMPARE; 0x33 RTC stands; 0x1B interrupts; **0x1B standing: group interrupt**; 0x30
RTC too far; 0x27 NMI without a GDA; 0x2F a CPU that was switched off; a slave with 0x28-0x2E: an
exception (5.2).

### 3.4 What it prints

LCD (^X S M text LF on the CC UART), in order: Starting System.. | Testing D-Cache .. | Building
stack ... | Jumping to MAIN | Initing Config Info | Setting timeouts.. | Initing master IO4.. |
Initing EPC... | Initing EPC UART | Initing UART Chan A | Initing UART Chan B | Output to EPC UART |
Reading inventory.. | CPU Status: | Testing Scache.. | Testing Bus Tags.. | Running BIST.. |
Configuring memory.. | Testing memory... | Writing CFGINFO.. | Initing MPCONF blk.. | Checking
slaves... | Loading IO4 PROM...

Console (EPC UART A), in order: `IP25 SCC(E) <version>` (the letter: 'A' + R(..20)[31:28]); `R10000
2.5 194MHz BE (4-2-2/8) 2MB` (PRId, twice the measured Count, PClk/SysClk code - SClk code -
outstanding reads / clock tap); switches; Initializing hardware inventory... done; CPU s/p is
bootmaster; Testing Secondary Cache... passed; Testing and clearing bus tags... passed; Configuring
memory... Using standard interleave algorithm; Running built-in memory test... passed; Writing
cfginfo to memory; Initializing MPCONF blocks; Checking slave processor diag results; Enabled n
Megabytes; Enabled n processors; Downloading PROM header information...; Downloading PROM code...;
Jumping into IO4 PROM. "Testing Channel B on the EPC UART" goes out on channel B.

The IO4 tests' own error texts are printed in manufacturing mode only (cc_printf @B708 looks at
`$f0` bit 6); otherwise only the LCD's text of the code (@1041C) shows.

### 3.5 Guest time and work

* Instructions before step 13 (uncached fetches; ESTIMATE from the loops' lengths): 2.1 million:
  delay 1.18 M, I test 0.40 M, D test 0.29 M, invalidations 0.24 M. So the CPU needs only 0.7 MIPS
  of guest speed. With the IP19 module's scheme (RTC follows the CPU's cycles, 12 extra cycles a
  PROM word, a cycle a step of Count at 97.5 MHz) step 13 comes after about 0.3 s: fine.
* RTC waits of a boot: 3.15 s + SPNUM * 16.4 ms + 0.14 s + 2 x 0.125 s (Count) + 2 s (BIST), and 1 s
  if a slave hasn't started.
* The S test: 2 MB: about 16 million instructions and 2.2 million CACHE operations (ESTIMATE), a
  second or two of guest time. **Each slave does the same** (level 7), so with 24 CPUs this is the
  largest piece of work of the start: some 400 million instructions, 53 million CACHE operations.
  The master waits 67.6 s for them. Switch 0x10 leaves it all out.

## 4. Several CPUs

### 4.1 Arbitration, @3A8C

IGRMASK = 0; clear pending; one UART character dropped. A CPU that failed (`$f0` & 0x2000) only
waits for IP0 bit 5 and is a slave. Others wait SPNUM * 781,250 ticks (16.4 ms each) looking at IP0
**bit 5**: set → `$f0` |= 0x1000, slave. Else: IGRMASK = 1, SENDINT = **0x57F** (level 5 to
everyone, itself too; the IP19: level 6), `$f0` bit 12 off, one character dropped, then up to
2,000,000 polls of the UART: low nibble must be the CPU's number on its board; 0x40 | cpu → answers
'K', 40 ms, master; 0x50 | cpu → 'K', manufacturing mode (`$f0` bit 6), master; anything else starts
the count again; time over → master without an answer.

### 4.2 The slave loop, @3C84

LED 0x28; clear pending; IGRMASK = 2 (group 1); "I am here": SENDINT = (SPNUM << 9) | 0x40, level
SPNUM*2 to group 0, the master's; then @478C looks at IP0 & 0x1EE and at the UART. (ILE stays 0: all
by polling.) The order of the tests is 1, 2, 3, 6, 7, 8; there are no levels 4 and 5 (the IP19's
endianness).

| level | does |
|---|---|
| 1 | LED 0x1D, arbitration again |
| 2 | prints its EVCFGINFO entry's address; CIPL0 = 2 |
| 3 | launch from its EVCFGINFO entry: TLB, bus tags, I, D, S cleared; address = lw +0, a0 = lw +4; address bit 29 set → 0x9000000000000000 \| (x & 0x1FFFFFFF), else 0xA800000000000000 \| the same; sp = 0xA800000000980000 + (SPNUM << 16). On return the result goes to +4; ILE = 0; Status = 0x24400080; CIPL0 = 3 |
| 6, or Ctrl-P on the UART | POD, "Slave processor entering POD mode." |
| 7 | its tests (4.3) |
| 8 | launch from MPCONF (4.7) |

### 4.3 Level 7: the slave's own tests, @3FD0

Not with switch 0x10 (read from EVCFGINFO in memory): diagval 0xF3 D test, 0xF4 I test, 0xF5 S test,
then I, D, S invalidated and the bus tag test. Always: bus tags cleared, 0xF6 I and D invalidated,
0xF7 S. ERTOIP != 0: CERTOIP = 0xFFFFFFFF, SCRATCH written four times, ERTOIP read again; still !=
0: bits outside 0x120004, or switch 1 → code 0x81; else ECCSB |= 1, CERTOIP = 0x120004, code 0x82.
LED 0x2D; diagval 0xF0; +F PROM revision, +D MHz of Count, its MPCONF entry (9.2), +E log2 of the
secondary; diagval = 0 or the code; CIPL0 = 7; S, I, D invalidated. **A slave uses no stack here.**

### 4.4 A master that fails a test, @4C04

`$f5` = code; `$f0` |= 0x2000, bit 8 off; IGRMASK = 0; sends 0x18 0x12 on the CC UART (the system
controller arbitrates again); clear pending; SENDINT = 0x141 (level 1 to the slaves); arbitration.

### 4.5 The master waits, @E688

For each CPU entry whose vpid isn't 0xFF or 0: diagval still 0xFE → it becomes 0x78 at once, and the
master gives the slaves 1 s (once for all) to write their own over it. While it is 0xF0 or
0xF3-0xF9: waits, a '.' every 1.41 s, 0xC00000 RTC8 = **67.6 s** for all together; then F0 → 0x2D,
F3 → 7, F4 → 9, F5 → 8, F6 → 0xA. Codes 0x81/0x82 are printed with ERTOIP decoded; 0x82 becomes 0. A
CPU with a code is disabled (+9 = 0). With one CPU nothing is waited for (1 s if its entry still had
0xFE: it has 0).

### 4.6 The enable masks, @EF50

For every CPU board: mask = the CPUs that are there and enabled, and the master. Every other place:
launch word +0 = 0xBFC00028 and SENDINT = 3 << 8 | slot << 2 | cpu, also for places without a CPU.
If R(slot,0) != mask: waits 0x80000 RTC8 (2.8 s), then writes the mask. Done with every switch
setting (the IP19's skipped it without diagnostics).

### 4.7 Level 8: how the IO4 PROM fetches a CPU, @45A0

LED 0x29; bus tags cleared; S, I, D invalidated; its MPCONF entry's word +0 must be 0xBADDEED2, else
straight to the end. sp = **ld** +0x38 (64 bits). launch = lw +0xC: not 0 → bit 29 set:
0x9000000000000000 | (x & 0x1FFFFFFF), else 0xA800000000000000 | the same; `jalr`. **a0 is not the
argument**: @4604 loads +0x2C to t5, @461C `lui t5,0x2000` overwrites it, and @4650 passes what is
left: 0x9000000000000000 or 0xA800000000000000. If it returns: rendezvous = lw +0x10 the same way,
a0 = lw +0x30, sp again. Then ILE = 0, Status = 0x24400080, CIPL0 = 8. Level 8 is sent by the IO4
PROM only ("Starting processor #n", 10.8). This PROM leaves +0xC as it is, so the IO4 PROM's slave
loop finds its own address there once more and starts itself a second time on the same stack:
harmless (INFERRED from both codes). The kernel (CONFIRMED: 6.5.5, no SENDINT there; ip25-kernel.md
5.1) writes only MPCONF: +0x38, +0x2C, then +0xC; the CPUs are in the IO4 PROM's loop, later in its
own. It writes the vector 0x28 to +0xC for CPUs it doesn't want and uses none of the others. The
vectors 0x10 (slaves) and 0x20 (master) are used by the IO4 PROM's command `pod`.

## 5. Vectors, the block at 0x400, exceptions, NMI

### 5.1 The table at 0 (8 bytes a slot, `j` and `nop`)

| offset | to | what |
|---|---|---|
| 00 | 0440 | reset |
| 08 | 07D8 | restart: doesn't work (section 14) |
| 10 | 08E4 | reslave: reg_init, cc_cache_init, `$f0` = 0x1000, slave loop |
| 18 | 0924 | reg_init, cc_cache_init, POD with code 0xFD |
| 20 | 0904 | reg_init, cc_cache_init, `$f0` = 0x186 (go to POD on the EPC's UART), then as the boot master from @4A24 |
| 28 | 10E8 | flash 0x2F for ever: a CPU that is switched off |
| 30 | 1438 | POD's loop with sp = 0x90000000000FF000 |
| 38 | 14C8 | S written back with CACHE 0x17 (@3134), reg_init, cc_cache_init, POD's loop |
| 100 | 1288 | "ECC Exception", LED 0x28 |
| 280 | 1318 | "XTLB Refill Exception", LED 0x29 |
| 300 | 1554 | "Cache Error", LED 0x2E (Status \|= 0x24010000) |
| 380 | 10FC | general, LED 0x2C |
| all other slots to 3F8, 80 and 200 among them | 13A8 | "Unimplemented Exception", LED 0x2D |

### 5.2 An exception

Status |= 0x24000000. `$f2` != 0: it is cleared and the handler jumps to the address in it (the way
the PROM expects an exception). Else: registers to the FPRs (@58E0), `$f4` = ERTOIP; ExcCode 23
(Watch) and 9 (Break) print the EPC and ask "Continue (y/n)?" (a key). Then @109C: `$f1` != 0 →
longjmp through the buffer at `$f1` with 1 (@6388): the PROM's tests that may fault; a slave → flash
with the LED code; else POD, code 0xFB.

### 5.3 The FPRs as memory

`$f0` flags: 0x2 CC UART ready, 0x4 go to POD, 0x40 manufacturing, 0x80 no diagnostics, 0x100 the
console is the EPC's UART, 0x1E00 the EPC's adapter << 9 (0x1000 before that: a slave), 0x2000 this
CPU failed. `$f1` longjmp buffer, `$f2` expected handler, `$f3` the EPC UART's base, `$f4` ERTOIP at
the start, `$f5` the failure's code, `$f6`-`$f31` the registers at an exception.

### 5.4 NMI or soft reset, @D98 (Status.SR = 1)

Status |= 0x24400080. ErrorEPC, EPC, BadVAddr, Cause, Status and the GPRs go with `sd` to
0xFFFFFFFFB9004008-B90041E8 (physical 0x19004008..: no trap!). `$f2` = 0x1014. GDA at physical
0x400: magic 0x58464552, else `$f0` = 2 and flash 0x27. +8 (nmivec) != 0: SCRATCH = it, LED 0x2A,
1,000,000 loops, +8 = 0, `jr` to what SCRATCH gives back (sign-extended from lw). Else: +0x10 !=
SPNUM → slave loop; the master: +0x28 & 0x80 → `$f0` = 0x42 (CC UART), else `$f3` = ld +0x40 (0 →
flash 0x27), `$f0` = 0x102; POD, code 0xFC.

### 5.5 The block at 0x400 (IP25_CONFIG_ADDR)

```
400: 1012a885 00000000 0a0a0a0a 0a0a0a0a
410: 00000000 00000000 00000000 00000000
420: aaaaaaaa x 4
430: 55555555 x 4
```

The hardware shifts the first word into the CPU as its mode bits at reset; the PROM itself reads it
only for the banner (@14A74). Fields by the manual's table (mode bits = SysAD bits 24:0 appear in
Config 24:0):

| bits | field | value | meaning |
|---|---|---|---|
| 2:0 | Kseg0CA | 5 | cacheable coherent exclusive on write |
| 4:3 | DevNum | 0 | |
| 5 | CohPrcReqTar | 0 | |
| 6 | PrcElmReq | 0 | |
| 8:7 | PrcReqMax | 1 | 2 outstanding reads |
| 12:9 | SysClkDiv | 4 | PClk / SysClk = 2.5: 195 MHz = 2.5 x 78 MHz (INFERRED) |
| 13 | SCBlkSize | 1 | 128-byte lines |
| 14 | SCCorEn | 0 | the PROM's banner calls it "Tandem Mode": off |
| 15 | MemEnd | 1 | big-endian |
| 18:16 | SCSize | 2 | 2 MB |
| 21:19 | SCClkDiv | 2 | PClk / SClk = 1.5 |
| 28:25 | SCClkTap | 8 | not in Config |

Config = these (bits 24:0) + DC (28:26) = 3 + IC (31:29) = 3: **0x6C12A885**. A board with 1 MB is
SCSize 1 (0x6C11A885), 4 MB 3 (INFERRED). The PROM uses bits 31:26 and 18:16 for sizes, 15 for the
byte order, 8:7 for ECCSB, 21:19, 14, 12:7 for the banner.

## 6. The caches

### 6.1 Sizes
I = 1 << (12 + Config[31:29]), D = 1 << (12 + Config[28:26]), S = 1 << (19 + Config[18:16])
(@1600-@1660). Lines 64 / 32 / 128 bytes, two ways each: 256, 512, 8192 sets (2 MB).

### 6.2 The CACHE operations

Index operations use 0xA800000000000000 + offset; **bit 0 of the address is the way**. IDA prints
R4000 names.

| op | what | where at boot |
|---|---|---|
| 04, 05, 07 | Index Load Tag I, D, S | tests |
| 08, 09, 0B | Index Store Tag I, D, S | tests, invalidation, stack |
| 18, 19, 1B | Index Load Data I, D, S | tests |
| 1C, 1D, 1F | Index Store Data I, D, S | tests, invalidation, stack |
| 10, 15 | Hit Invalidate I; Hit Writeback Invalidate D | @2F64 only: skipped with SCC revision >= 1 |
| 17 | Hit Writeback Invalidate S | vector 0x38 and POD only |

POD can issue all 32 (@31D4-@32CC). The manual says of Index Store Tag that parity, ECC and LRU/MRU
are stored as given, of Index Store Data on S that the other doubleword of the quadword becomes 0,
and of Index Load that bits without a function read 0. The PROM's patterns have 0 in those bits.

### 6.3 The tables (24 bytes an entry: TagHi, TagLo, ECC, 0, then data high, data low)

| cache | @ | tags TagHi : TagLo | data and ECC |
|---|---|---|---|
| S | 16200 | 8000000A:AAAA88AA, 00000005:55554555, 0:0 | AAAAAAAA:AAAAAAAA 2AA; 55555555:55555555 155; 0:0 0 |
| I | 16248 | F:FFFFFF4D, A:AAAAAA08, 5:55555545, 0:0 | F:FFFFFFFF 1; A:AAAAAAAA 0; 5:55555555 1; 0:0 0 |
| D | 162A8 | F:FFFFFFCF, A:AAAAAA8A, 5:55555545, 0:0 | FFFFFFFF F; AAAAAAAA A; 55555555 5; 0 0 |

The kernel's masks for the bits that exist agree: I 0000000F:FFFFFF4D, D E000000F:FFFFFFCF, S
8000000F:FFFFCDFF. LRU (bit 3 of I and D) and MRU (TagHi bit 31 of S) come back as stored; a pattern
is always written to both ways, so one bit a set does.

### 6.4 I test, @1664 (LED 3)
For each pattern: 08 on way 0 and 1 of all 256 sets, then 04 on all; TagHi and TagLo compared (code
6). Then for each pattern, line and 4-byte word (16 a line): 1C on both ways, 18 on way 0: TagHi,
TagLo, ECC compared; 18 on way 1 the same (code 5). (The set is va[13:6]; the word va[5:2].)

### 6.5 D test, @1A94 (LED 4)
The same with 09 / 05 (code 2): 512 sets, step 0x20; TagHi's bits 31:29 are stored 0 and read 0.
Data only at offset 0 of each line: 1D on both ways, then eight times 19 on each way: ECC, then
TagLo compared (code 1); TagHi isn't.

### 6.6 S test, @23B4 (LED 5)
Tags: 0B on both ways of all sets, step 0x80, then 07: TagLo, TagHi (code 0xC). Data, for each
pattern: at +8 of every quadword (step 0x10, 65,536 quadwords a way) 1F on both ways, all of them;
then 1B on all: ECC (10 bits), TagHi, TagLo; then the same at +0. Address test, at +8 and then +0:
ECC = 0, TagLo = low word of the address, TagHi = address + 4; read back, ECC not compared (code 3
for all data errors; 4 is unused).

### 6.7 Invalidation (always by Index Store Tag, never a write-back)
* I @1EA4 (LED 9): TagLo = TagHi = ECC = 0; 08 on 257 sets (one too many: it wraps), then 1C with 0
  on all words.
* D @1F40 (LED A): TagLo = 0, **TagHi = 0x20000000** (StateMod 1); 09 on 513 sets; 1D with 0.
* S @230C (LED B): 0; 0B on 8193 sets and 1F at +0, +10 .. +70 of both ways.

### 6.8 The stack in the D cache, @2C78 (LED 23)
128 lines at 0xA8000000000FE000-0xA8000000000FEFFF, **way 0** (sets 0x100-0x17F). TagLo = ((pa >> 4)
& 0xFFFFFF00) | 0xC0 (dirty exclusive) | tag parity (bit 0) | state parity (bit 2) = **0x0000FEC1
for every line**; TagHi = 0x20000000; 09. Then 1D with 0 on its eight words. sp =
0xA8000000000FEFF8. It is made once a boot, by the master (step 17), and at each entry of POD.
Memory isn't behind it on the real machine (not configured yet), nor does S know the lines. It ends
at @5870 (step 30): sp to uncached memory, D invalidated by index: nothing is written back. Between
the two, these write to memory without the cache: the memory test (first and last 256-byte block of
each bank, 8), the address-line test (0x4000 + 2^n), 0x2000-0x26E7, 0x3000-0x3CFF, 0x400-0x447.
**None touches 0xFE000-0xFEFFF** (CONFIRMED: the store helper @37F8 has two callers, @1286C and
@10780). So plain memory at 0xFE000 serves.

### 6.9 Code that runs from the I cache, @2F64 (LED E): avoid it
Only if R(..20)[31:28] == 0: for the bus tag test and the clearing. It makes D lines (dirty
exclusive) and S lines with a right 7-bit ECC (TagLo = tag | 0xC00 | ECC, masks @16668, the
kernel's) at 0xA8000000000FD000, stores the code, 15, 10, and runs it there. Any revision >= 1 runs
the code in place.

### 6.10 What a model must do, what it may leave out
Must: tags and data of all three caches as arrays, addressed as in 6.2, ECC and parity stored as
given; TagHi written by 04, 05, 07, 18, 1B; the CACHE instruction usable in delay slots and with odd
addresses. May leave out: data that goes through the caches; states, hits and misses; write-back;
inclusion; computing or checking parity and ECC; the link between the bus tags and the caches. If a
model does cache data: index operations on S must not drop D's lines (the S test runs while the
stack is in D), and D's lines must live without S and memory behind them.

## 7. The SCC, the CPU's configuration registers, the A chip

### 7.1 SCC registers (physical 0x18000000 + offset; names from IP25.h)

| offset | name | what the PROM does at boot |
|---|---|---|
| 008 | SPNUM | read; slot << 2 \| cpu |
| 010 | KZRESET | only POD's `reset` |
| 100 | SENDINT | written: level << 8 \| destination |
| 200 | SYSCONFIG | read: 15:0 boards present, 31:16 CPU boards, 47:32 memory boards |
| 300, 308 | GRDST, GRCNTL | 308 = 3 (enable, word swap); 300 untouched |
| 400, 408 | UART | command/status, data |
| 500 | SCRATCH | written ~0, 5555.., AAAA.., 0 (@F184) "to clear errors"; read back only after an NMI |
| 800, 808 | IP0, IP1 | read |
| 820 | HPIL | read (3.2) |
| 828 | CEL | 7F, 0 |
| 830 | CIPL0 | a level number: clears it |
| 838 | IGRMASK | 0, 8000, 0; 1 master, 2 slave |
| 840 | ILE | 0, 1; 0xA @FDFC |
| 850 | CIPL124 | 0; 6 at the end |
| 900 | ERTOIP | read; written 0 once (@FDFC) |
| 908 | CERTOIP | FFFFFFFFFFFFFFFF, FFFFFFFF, 120004: a 1 clears the bit |
| 910 | ECCSB | 0 or 0xA; bit 0 set when single-bit errors were seen |
| 918 | ERADDR | written 0 |
| 920, 928, 930 | ERTAG, ERSYSBUS lo, hi | 928 and 930 read only with ERTOIP bit 17 and switch 1 |
| 938, 940, 948 | DEBUG0-2 | untouched |
| A00 | RO_COMPARE | read (step 7) |
| 181C0000 | bus tags | 7.4 |
| 18020000 | RTC | read |
| 19004000 | LED | written |

No register gets a walking-ones or read-back test at boot, but RO_COMPARE, HPIL and R(..3E). The
unused test @4C80 would have wanted, by its table @18A18: CEL, IP0, IP1, IGRMASK, ILE, CIPL124 read
back, CIPL0 clearing, and ERTOIP == 0 after CERTOIP = 0x1FFFFF.

### 7.2 The CPU's own registers, R(slot, cpu<<6 | n)

| n | name | |
|---|---|---|
| 10-13 | CMPREG0-3 | a byte each of the comparator, low one first |
| 14, 15 | PGBRDEN, ECCHKDIS | 0; the IO4 PROM then writes 14 = 1 or 0 (10.8) |
| 19 | SCCREV | not touched by this PROM |
| 20 | IWTRIG | **read**: bits 31:28 the SCC's revision; never written |
| 26, 27 | SCRATCH hi, lo | not used at boot. These rows come from the IO4 PROM's command `scc` (its code at D1A0), which reads another CPU's registers this way |
| 28 | ERTOIP | the same |
| 2A, 2B | ERADDR hi, lo | the same |
| 2C, 2D | ERTAG, ERSYSBUS hi | the same |
| 2E, 2F | ERSYSBUS lo: lo, hi | the same |
| 3E | CACHE_SZ | 5 - Config[18:16]: 3 for 2 MB (IP19: 0x16 - log2). Set to 5 while the bus tags are cleared, then put back; read for the size |

### 7.3 The A chip, R(slot, n)
0 A_ENABLE: 4.6. 1 BOARD_TYPE: low 32 bits **== 1 → IP25** (type 0x13 in EVCFGINFO), any other CPU
board is 0x10 (@135A8). (everest.h's EV_IP25_BOARD is 3: the PROM doesn't compare that, and in the
6.5.5 kernel nothing reads the register.) 2 LEVEL: low byte kept as the revision; also
read as a delay. 3 URGENT_TIMEOUT = 0x40; 4 RSC_TIMEOUT = 5,000,000; 6 A_ERROR: no read found at
boot; 7: read to clear.

### 7.4 The bus tags, 0x181C0000
0x8000 doublewords. Test @2980: R(..3E) = 5 - SCSize; patterns FFFFFF, AAAAAA, 555555, 0 (table
@16308) with the low SCSize bits off (2 MB: FFFFFC, AAAAA8, 555554, 0); each written everywhere,
then read everywhere, 64 bits equal. **Plain RAM passes; it doesn't follow the caches.** Clearing
@1FFC: R(..3E) = 5, 0x8000 `sd` of 0, R(..3E) restored. An entry (POD's decoder): 24 bits, state
23:22 (0 I, 1 S, 3 X), tag 20:0; for an address 0x181C0000 + ((pa & (S/2 - 1)) >> 7) * 16 + way * 8.

### 7.5 ERTOIP (bits as in everror.h:307-331, the PROM's own table @16A68)
1 double-bit ECC on write or intervention, 2 single-bit, 3 tag RAM parity, 4 A chip address parity,
5 MyRequest time-out, 6 MyResponse D-resource time-out, 7 MyIntervention time-out, 8 address error
on MyRequest, 9 data error on MyData, 10 async, 11 CPU bad data, 12-15 parity of D chips (15:0,
31:16, 47:32, 63:48), 16 double-bit SysAD, 17 single-bit SysAD, 18 SysState parity, 19 SysCmd
parity, 20 multiple. At step 30 ERTOIP != 0 is printed, cleared (CERTOIP) and never stops the boot;
bits 0x120004 also set ECCSB bit 0.

### 7.6 Which revisions
PROM: R(..20)[31:28] >= 3 (D) decides ECCSB (step 8), != 0 decides where code runs (6.9). Kernel
(6.5.5, and 6.5.22 by ip25-kernel.md the same): R(..20) >> 28 as a 64-bit value + 'A' is
the revision, so bits 63:32 must be 0; it panics unless revision >= 'D' and PRId major >= 2 (2.x:
minor >= 3; not 3.0); C and older: ECCSB |= 8; D: |= 0xA; E: |= 8 and PGBRDEN = 0; F and later:
nothing. IO4 PROM: bits 31:28 + 1, 4 or more turns piggyback reads on (10.8). So 4 (E) and PRId
0x0925 are safe (INFERRED).

## 8. Memory, @12C44

As the IP19's (same MC3 registers, sizes, interleave, alias at 0xF_F000_0000) but for:

* Boards: SYSCONFIG[47:32] and R(slot,1) == 2. Revision @11F88 = (R(2) & 0xF) << 4 | (R(6) >> 16 &
  0xF); the lowest of all boards < 0x10 → "BIST? (y/n)" and a wait for a key (not with switch 4).
* R(3) = 3, R(4) = R(5) = 0x240, R(0) = 0. Bank sizes `R(0x10 + leaf*0x40 + bank*4)`, codes 0-7 =
  0x10000, 0x40000, 0x80000, 0x100000, 0x100000, 0x400000, 0x400000, 0 blocks of 256 bytes (@185C0).
* Less than 32 MB enabled by the NVRAM's inventory → all banks are enabled again.
* BIST @10BE8: each board R(0) = 0xFF, R(0xA) = 0xF, R(6) = 0xF; **a fixed 2 s**; then R(6) & 3 == 0
  within 0xB2D050 RTC8 (63 s) for all; R(6)[11:4] = failed banks: those get code 0x28 and are
  disabled, the step itself never fails. R(0) = the good banks.
* Interleave @12354 (0 → code 0x29), or 'fastmem' with NVRAM[0x315] == '1'. Bank enables @1277C: bit
  `(bank & 2)*2 + leaf*2 + (bank & 1)`.
* Test @1286C (not with switches 0x10 or 4): for each bank and interleave position 32 words of the
  first and the last block, uncached `sw`/`lw` at 0x9000000000000000 + (block << 8) + offset; values
  count up from 1; a write pass, then a read and zero pass. Blocks 0x100000-0x1FFFFF:
  0xF_F000_0000 + (address & 0x0FFFFFFF). Below 0x4000 nothing is written or checked, the second
  pass zeroes it. Codes 0x2C, bus error 0x30, the same bank twice 0x31.
* Address lines @10780: the value n at **0x4000 + 2^n**, n from 3 while 2^(n-8) < the size in
  blocks; read back; zeroed. Code 0x2A. (IP19: 2^n.)

## 9. Structures

### 9.1 EVCFGINFO, physical 0x2000 (0x6E8 bytes; on the stack until step 29)
+0x6C0 0xDEADBABE; +0x6C4, +0x6C8 0; +0x6CC MHz of Count; +0x6D0 memory in 256-byte blocks; +0x6D4
the EPC's adapter; +0x6D8 the switches. Board entries, slot * 0x6C: +0x60 window, +0x64 type (0x13
IP25, 0x10 other CPU, 0x21 IO4, 0x20 other IO, 0x31 MC3, 0x30 other memory, 0 none), +0x65 revision,
+0x66 enabled, +0x67 inventory, +0x68 diagval (0xFF: no board), +0x69 slot. IO type: R(1) & 0xF == 3
→ 0x21. CPU entries at + cpu * 0x10: +0 launch, +4 argument, +9 enable, +0xA inventory, +0xB
diagval, +0xC vpid (0xFF: absent), +0xD MHz of Count, +0xE log2 of S, +0xF PROM revision. Which CPUs
exist (@13BC8): the slaves' levels: bit SPNUM*2 of IP1:IP0, slots 1-15. vpids count all CPUs present
in slot order.

### 9.2 MPCONF, physical 0x3000 + vpid * 0x40 (52 entries cleared), @14010 and @4448
+0 0xBADDEED2 (written last), +8 SPNUM, +9 vpid, +0xA 0, +0xB **3**, +0xC launch, +0x10 rendezvous,
+0x14 ERTOIP at the start, +0x18, +0x24, +0x28, +0x2C, +0x30 0, +0x20 log2 of S's bytes (21), +0x34
PRId, +0x38 the 64-bit stack: not written by the PROM. log2: R(..3E) & 0x1F → table @18600: 0-4 =
24, 23, 22, 21, 20; above 8 "Invalid cache size" (1 MB).

### 9.3 GDA, physical 0x400
+0 0x58464552, +4 0, +8 0 (nmivec), +0x10 the master's SPNUM, +0x28 the switches, +0x40 (64 bits)
the EPC UART's base (`$f3`).

### 9.4 NVRAM
Page register 0x9000000400083107 + (adapter << 16) = (offset & 0xFE0) >> 5 (**7 bits**; the IP19
PROM used 5), data at 0x9000000400083007 + (adapter << 16) + ((offset & 0x1F) << 3). Checksum @C584:
start 0xA5; for offsets 0..0xFD9: xor the byte (not for 0x31B and 0x368), rotate left by 1; kept at
0x368: the IO4 PROM's "new" checksum. The inventory counts if the checksum fits and byte 0x114 ==
0x4A: 0x1C bytes a slot from 0x115. A boot never writes the NVRAM. Not valid: every board counts as
new and is enabled.

## 10. The IO4, the EPC, the flash, the hand-over

### 10.1 Windows
Small: 0x9000000400000000 + (window << 19) + (adapter << 16), **physical 0x4_0000_0000**. Large:
0x9000000000000000 + ((window + 0x10) << 30) + (adapter << 27): physical 0x4_4000_0000 for window 1.
The helpers (@3628-@36EC) add with DADD. init_master_io4 @F564 goes from slot 15 down to 0; the
first type 0x21 board is the master and gets window 1 (with switch 2 the numbers start at 7, so the
second one becomes the master).

### 10.2 The IO4's tests (window 1 only; not with switch 0x10), @FBA4
1. @FF74: R(0) = R(1) = window; R(0xE) = 1; read R(8), R(0xA); R(0x11) = 2.
2. Registers @FCDC: 3 (mask 7FFF), 4 (FF), 0xF (FFFFF), 0x10 (FFFFF), 0x11 (3): 1, 2, 4, 8 and-ed
   with the mask, 64 bits equal; old value put back. Code 0x53, exception 0x51.
3. PIO drop @FDFC: step 1 again; read R(0xA) (clears it); R(3) = 0x340; `sd` 0 twice to
   0x9000000400000000 + (window << 19) (adapter 0: nobody); R(0xA) must read **exactly 9** (0x54);
   IP0 bit 3 set (0x55); CIPL0 = 0; R(3) back; CIPL0 = 3; read R(8), R(0xA); ILE = 0xA; CIPL124 = 0;
   ERTOIP written 0. Exception 0x52.
4. Set-up @F81C: as 1; R(3) = 0x340; adapter types from R(5), R(6) (adapter n: byte n & 3 of word
   n / 4, low byte first; 1-7); R(2) = mask of the adapters of type 0x0E. Exception 0x50.
5. Map RAM @1460C, large window of adapter 0, offsets 4, 12, .. < 0x10000: FFFFFFFF, 55555555,
   AAAAAAAA, 0; addresses; 1, 2, 4, 8; zeroed. Only the last test's code (0x5E) counts; the others'
   are printed and dropped. Exception 0x58.

### 10.3 The EPC, @F9DC
The first adapter of type 0x0E (none: 0x4F). In its small window: +0xA418 = 0x01000000, read
+0xA420, +0xA410 = 0x3FF. Register test @14250, patterns 0, FFFFFFFF, 55555555, AAAAAAAA, A5A5A5A5,
5A5A5A5A, all written, all read, old values put back; offsets and masks (table @18620): A118, A120,
A128, A130, A138, A140, A150: FFFF; A250 FFFFFFFF; A258 FF; A260 7; A288 1F; A2A0 FFFFFFFF; A2A8 FF;
A2B0 7; A2D8 1F; A300 FFFFFFFF; A308 FF; A310 FFF; A320 FFFFFFDF. Before it the low byte of A100 is
written to A110, and A100 must then read 0. **A failure (0x57) counts here**: the IP19 PROM's
indexing bug is gone, and with it "the EPC must be at adapter 1".

### 10.4 The result
The IO4's diagval, or 0x4F, or the EPC's code. Not 0: the LCD shows it, the console stays the CC's
UART, the boot goes on to step 30 and ends in POD ("IO4 board failed.").

### 10.5 The EPC's UART, @155D4, @156A4
`$f3` = 0x9000000400080007 + (adapter << 16) (byte lane 7 included). Channel A command +0x6008, data
+0x6018; B +0x5000, +0x5010 (from `$f3`). Bytes to the command register: 9,80 (B: 40) F,1 7,40 4,44
3,C0 5,60 A,0 B,50 E,0 C,lo D,hi E,1 3,C1 5,68 10. Time constant `(16*baud + 3,672,000) /
(32*baud) - 2`; 9600 (A), 19200 (B), or the NVRAM's digits at 0x74 / 0x316 (switch 8: not). Then
trap 10. Then while RR0 bit 0: 8, read, 30. Output @56F4: at most 10,000 polls of RR0 bit 2.

### 10.6 load_io4_prom, @15BA4
`lhu` in the large window of the EPC's adapter; flash offsets >= 0x80000 are 0x80000 higher in the
window.
1. 0x18 bytes from 0, 0x308 from 0x100. Word 0 == 0x4A464B34 and word 0x100 == 0x53454732, else
   0x4B.
2. Segment entry 0 **whatever its type**: entry address = the doubleword at 0x110, load address =
   the one at 0x118; it must be in A800000000000000-A800010000000000 or
   9000000000000000-9000010000000000 (0x4A). Length = header word +0xC, <= 0x100000 (0x49).
3. Body from flash 0x1000 by `sh` to 0x9000000000000000 | (load & 0xFFFFFFFFFF): uncached. 32-bit
   sum of the halfwords == header word +4 (0x47). Entry within the body (0x48). Any exception: 0x4E.
4. LED 0x29; @3848 with flag 1: bus tags cleared; S, I, D invalidated by index, no write-back; TLB
   cleared; `jr` entry.

At the jump: pc = 0xA800000001B00110; a0-a3 = 0; ra in the PROM (a return prints "IO4 PROM returned.
Weird." and enters POD); sp = 0x9000000000980000 + (SPNUM << 16) less the PROM's frames; Status =
0x24400080 (BEV: exceptions come back to this PROM); 64-bit addressing.

### 10.7 What runs next (roms/io4prom.bin; CONFIRMED in its first segment's code)
The segment loader "MIPS3", linked at 0xA800000001B00000. PRId & 0xFF00: 0x400 → IP19, 0x1000 →
IP21, **0x900 → IP25, segment type 0x400**; else "Unknown CPU Type". It sets the CC UART up, takes
the EPC's adapter from EVCFGINFO +0x6D4, and loads the first segment of its type: number 3, type
0x0405 (LZW), flash offset 0xA58C4 (window offset 0x1258C4), length 0x582BC, sum 0xFCB794CD, load
address 0xA800000001800000, **entry 0xA800000001800110**; read to physical 0x1600000 first. The
flash image is built from the file as for the IP19.

### 10.8 The IO4 PROM's IP25 segment ("SGI Version 4.21 Rev A IP25,   Sep  3, 1996")

CONFIRMED in its code, where nothing else is said; numbers in brackets are offsets from
0xA800000001800000. It was unpacked from roms/io4prom.bin (size and checksum right). It is the IP19
segment's program for 64 bits, with the same steps, texts and waits as far as they were compared
(start-up, caches, slaves, revision, program loading, graphics start). What is new, or touches the
CPU board:

* **It loads only ELF64** (1AA18: the class byte must be 2, else "unknown ELF class 1."). So the
  `sash` in the disk's volume header has to be the 64-bit one (`sash64` on SGI's CDs; the
  installation menu asks for "part(8)sash64" itself). The SPB at 0x1000 has 64-bit pointers.
* The loader jumps to the segment **without any CACHE operation** after it unpacked it through
  cached addresses (no CACHE in the loader at all). In the segment the boot path uses only
  **operation 3** (Index Writeback Invalidate S): on the vectors (3DB0C), and on all of S at
  "Reiniting caches..", before a program starts (24214) and before a slave jumps (188B0):
  0xA800000000000000 + n * 0x80, ways 0 and 1, up to S's full size: 32,768 operations for 2 MB, each
  line twice. **None on I or D**: on the real chip S's lines take I's and D's with them. A
  translator must not wait for an I operation to notice new code.
* Status = 0x04000080 (FR, KX; no CU1, no BEV, no IE). Handlers of 32 words at 0x80000000, 080, 100,
  180 (3D668). TLB: entries 1-63 with EntryHi 0xA800000000000000, all the same, EntryLo 0 (598).
* Cache sizes from Config as in 6.1 (27414-27474); speed and revision from EVCFGINFO; PRId from
  MPCONF +0x34: & 0xFF00 == 0x900 → "R10000".
* **SCC revision** (11F20): (R(slot, cpu<<6 | 0x20) >> 28 & 15) **+ 1**, kept at the board's
  EVCFGINFO +0x42. The smallest of all CPUs: >= 2 sets bit 0 of +0x43; **>= 4** writes R(..14) = 1
  on every enabled CPU and prints "Piggyback reads enabled."; less writes 0 (15E4). NVRAM variable
  `piggyback_reads` 0 / 1 overrides it. So with an 'E' the message comes. (IRIX turns it off again
  for an 'E'.)
* R(slot,3) = 0x80 on every enabled CPU board, 0xC80 with 16 CPUs or more (14B0). CIPL0 = 0..127
  (D1C). No other SCC register is written at boot but SENDINT; IGRMASK, ILE, CEL and CIPL124 stay as
  this PROM left them. No EAROM.
* RTC: every delay is 47 ticks a microsecond, 64-bit compare (1A044); any start value will do. Fixed
  waits: 200 ms for each text on the system controller's display, 2 s after the slaves were started.
* Slaves (1230, 185D0): for each other CPU whose MPCONF entry has the magic: "Starting processor
  #n"; +0x2C, +0x10, +0x30 = 0, +0x28 = the stack in 32 bits, +0x38 = 0xA800000001580FF0 + vpid *
  0x1000, +0xC = 0x818011A4; then SENDINT = 0x800 | SPNUM. The slave clears its 128 levels and waits
  (18714): once a millisecond `lw` +0xC; not 0: magic and vpid checked, +0xC = 0, S flushed, jump
  with a0 = **+0x2C** and sp = +0x38 (its own if that is 0).
* A serial number that begins with "S9" and a second CPU: "Invalid CPU Configuration", hangs (as on
  the IP19).
* Small windows at physical 0x4_0000_0000. The text port on the RealityEngine2 uses the kernel's way
  (ip25-kernel.md 6): GRCNTL = 3, GRDST = (0x400000 | window << 18 | adapter << 15) << 12 | vpid <<
  8 | 0x8000, then `sw` of the command number and `sw` of the data, both to **0xBE00000018300000**
  (uncached accelerated).
* `pod`: slaves to vector 0x10 (through MPCONF), the master to 0x20. `reset`: KZRESET = 1.
* No MIPS IV-only instruction, no PREF, no LL/SC, no FPU arithmetic, no FrameMask, no performance
  counters, no register 22 (a census of all words of its code).

## 11. CP0, instructions, the clock

### 11.1 CP0 at boot
Read: Status, Cause, Config, PRId (@5F20 for the banner, @445C), Count, EPC, ErrorEPC, BadVAddr,
CacheErr (handlers), TagLo, TagHi, ECC. Written: Status, Cause, Compare, Count, WatchLo, WatchHi,
Wired, ECC, TagLo, TagHi, EntryLo0/1, EntryHi, Index, Context, XContext. PRId: 7:4 major, 3:0 minor
(1.1 is printed as 1.4); no value is refused by this PROM. Status values: 0x24400080 always; POD
0x24407C80 (IM bits on, IE off). Only in POD's commands: registers 21-25 (22 the diagnostic
register, 25 the performance counters), LLAddr, Random, PageMask, BadPAddr, writes to Config. No TLB
test, no Compare interrupt.

### 11.2 Instructions
No MIPS IV-only instruction in the image (no PREF, MOVcc, MADD, indexed loads), no SYNC, no LL/SC.
FPU: moves and sdc1 only. The trapping ADD, ADDI, DADD, DADDI with values that don't overflow; one
`break 7` guards a divide (@35F4). tlbr, tlbp in POD only; one eret (@59C4, after "Continue
(y/n)?"). Unaligned access: none. (A census of all code words by IDA's listing.)

### 11.3 The clock measurement, @35A0
```
ld    a1, RTC ; a1 += 5,952,380          (0.125 s)
mtc0  zero, Count
loop: ld v0, RTC ; slt ; bnez loop
mfc0  v0, Count ; dsll v0, 3 ; ddivu v0, 1,000,000
```
So it gives the MHz of **Count**: 97 for a 195 MHz CPU, printed doubled. Called in step 19, for the
master's MPCONF and by every slave. Nothing depends on the value here.

### 11.4 Delays by instructions
@15E8 0x60000 loops at the start; flash half periods; 1,000,000 loops before nmivec; UART time-outs
count polls (12.1). All others go by RTC. No loop has a maximum speed; the minimum is step 13's 3.15
s.

## 12. The UART, the system controller, switches, codes

### 12.1 The CC UART
0x18000400: status bit 0 transmitter ready, bit 1 a character is there; 0x18000408 data. Put @344C:
at most 2,000,000 polls of bit 0, then the character is dropped. Get @33F0 waits for ever. The mode
byte is 0xCE (IP19: 0x4E), the command 0x15.

### 12.2 Messages to the system controller
* LCD @47DC: 0x18 'S' 'M' text 0x0A, without the IP19's delay. CPU states @10014: 'S' 'P'.
* Switches @4814: drops a character, sends 0x18 'G' 'D' 'D' 0x0A; 50,000 polls for the first
  character of the answer, then blocking reads: 'R' 'D' 'D', four hex digits, one more character.
  Anything else: 0. Half an answer hangs.
* Panel @48EC (POD): 0x18 'G' 'P' 'P' 0x0A; 'R' 'P' 'P' and a type.

### 12.3 Switches
0x01 debug (more text). 0x02 the second IO4 boots. 0x04 memory left as it is: no BIST, no test,
EVCFGINFO not copied. 0x08 default baud rates. 0x10 no diagnostics: D, S, bus tags, IA, map RAM,
EPC, memory tests left out. 0x20 POD before the IO4 PROM. 0x80 the banner says "USING SYS. CTLR.
UART"; the NMI path then uses it.

### 12.4 LED codes
1 reset, 2 FPU, 3 / 4 / 5 I / D / S test, 6 / 9 a waiting slave, 8 SPNUM.., 9 / A / B I / D / S
invalidated, C bus tags cleared, E code to the I cache, 14 / 15 step 7 failed, 17 UART, 18 before
the cache tests, 19 / 1A A chip, 1B interrupts, 1D arbitration, 1E master, 20 / 21 POD, 22 the
master's D test, 23 stack, 24 main, 25 IO4 PROM, 28 slave, 29 into the IO4 PROM or launched, 2A
nmivec, 2D slave's MPCONF, 2F switched off.

### 12.5 Diagnostic codes (table @175E0, LCD texts @18008)
00 passed. 01, 02 D data, address; 03, 04 S; 05, 06 I; 07, 08, 09 D, S, I test hung; 0A, F6, F7
invalidation; 0B, 0C D, S tags; 0E bus tags. 28 BIST; 29 no good memory; 2A address lines; 2B data
lines; 2C bank failed; 2D slave hung; 2E old memory board; 2F, 30 bus error; 31 same bank twice; 32
too little; 33 no board; 34 bank enabled again. 3C-3F interrupts. 46 no IO4; 47 checksum, 48 entry,
49 length, 4A address, 4B magic, 4E bus error of the IO4 PROM; 4F no EPC; 50-55 IA; 57 EPC; 58-5E
map RAM; 5F, 60 EPC UART, bus error. 78 a slave that didn't start; 7D enabled again; 7E-80 EAROM
(unused); 81, 82 ERTOIP. F0, F3-F7 a slave at work; FA the IO4 PROM came back; FB exception, FC NMI,
FD asked for; FE not run, FF absent.

## 13. POD, and what waits for a key

A start stops and waits only here:
1. "BIST? (y/n)": section 8.
2. POD: any failure of the table. Entry @59C8: Status = 0x24407C80, LED 20, the reason, EPC,
   ErrorEPC, BadVAddr, Cause, Status, CacheErr; a new D-cache stack (@5C40); then @6668 (LED 21)
   "Press ENTER to continue." for every code but 0xFD; prompt `POD ss/pp>`.
3. "Continue (y/n)?" after a Break or a Watch exception.
4. Ctrl-P on the CC UART to a slave or a flashing LED; switch 0x20.
5. Half an answer from the system controller (12.2).

Commands (numbers in hex, ';' between them): wb wh ww wd, db dh dw dd (u before them: uncached), dr
wr (sr, sp, all), sloop, loop, info, mem, j j1 j2, dc wc, dmc, dio, reset, resume, si, flushi,
flusht, td, clear, decode, walk, dtag itag stag, dline iline sline, ts tsa, ct cta cts ctsa, slave,
margin, setpg showpg, io (loads the IO4 PROM), why, reconf, gm (stack in memory), gc (stack in the
cache), bist, disable enable fdisable fenable, devc, select, zap, dmpc, slice, slot, all, wait,
help.

## 14. PROM bugs seen

* **Vector 0x08 (restart) can't work** (INFERRED from the code): @870 calls init_master_io4 with a0
  = 0x0A, left by the LCD routine, as the EVCFGINFO pointer: misaligned lw, address error, POD 0xFB.
  A reset has to come through 0.
* @53B8: the endless loop of trap 6 (the IP19's bug, still there).
* @4604 / @461C: the launch argument lost (4.7).
* @1460C: two of the map RAM's three results dropped. @1EA4, @1F40, @230C: one set too many.
* MHz: 97.5 is cut to 97, so a 195 MHz CPU is "194MHz".

## 15. Open points

1. Real values of R(..20) and of A chip revisions on IP25 boards: not found; 4 and 3 are choices,
   from what the kernel accepts.
2. What the SCC's error registers hold after a reset: the PROM doesn't care; 0 is a GUESS.
3. The restart vector: read, not run.
4. The IO4 PROM's IP25 segment: its IO4, SCSI, Ethernet and serial parts were taken as the IP19
   segment's, not compared line by line.
