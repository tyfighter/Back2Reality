# IO3 board (`sys/ioboard.asm`)

The IO3 board in MP Bus slot F: ID and switch registers, diagnostic PROM, A24/DMA mapper, interrupt
fabric, MP Bus error capture, SCSI DMA and VME loopback, and the LANCE Ethernet, on the host's
network with `b2r --ether`; everything else is logged storage. The board is
[sys/ioboard.asm](../sys/ioboard.asm), with the NVRAM and clock in
[sys/ds1216.asm](../sys/ds1216.asm), the SCSI controllers and targets in
[sys/wd33c93.asm](../sys/wd33c93.asm) and [sys/scsidev.asm](../sys/scsidev.asm), the LANCE in
[sys/lance.asm](../sys/lance.asm) and its wire in [host/net.asm](../host/net.asm) (the host's
network) and [host/link.asm](../host/link.asm) (B2R's own machine: [files.md](files.md#the-link)).
Every build has one IO3 board.

## Status

As of 2026-12-30:

- **Modelled:** ID, ID2 and the switch register; the diagnostic PROM; the 8K-entry A24/DMA mapper;
  the interrupt fabric (masks, vectors, delivery over the Sync Bus); MP Bus error capture; SCSI DMA;
  VME A24/A32 loopback into memory; the LANCE, with `--ether` on a host adapter's network.
  Everything else is storage.
- **Works on the Power Series:** CPU PROM POST (I/O Mapper and SCSI tests), the IO3 monitor, IRIX
  5.3 install and MP boot, ide `io` except io 15 and 20 (ECC; 2026-12-14,
  [diagnostics.md](diagnostics.md)); IRIX 5.3's et0, which exchanged ARP with the host through
  `--ether` (2026-12-14, below). IRIX 5.3's DHCP client got no answer from the network's router
  ("DHCP", below).
- **Works on the IP17:** ide.IP17's io tests 1-24 pass or are skipped for boards that aren't
  there, and io 25 (memory ECC) fails (checked again 2026-12-14); IRIX 6.2, which panics in its
  network setup without an Ethernet, runs with the LANCE ([ip17.md](ip17.md) "Status",
  2026-11-14), and with `--ether` takes an address from the network's DHCP server and pings the
  router and the host, and looks names up through the router once IRIX is told of it ("DHCP",
  below; 2026-12-14).
- **Not modelled:** ECC, the IO timer, VME cards and interrupts, DMA bus errors, the Ethernet's
  timing (no 10 Mbit/s, no collisions), the slot-E board (Not modelled, below).

## Role

The IO2/IO3 board is the Power Series I/O board. It sits on the MP Bus as device 15 (slot F, pa
0x17c00000-0x17ffffff) and carries the VME interface, two WD33C93A SCSI controllers (IO3), a LANCE
Ethernet, the 2 KB NVRAM with its clock, the 8K-entry DMA mapper that SCSI, Ethernet and VME
slaves translate through, interrupt routing to the CPUs over the Sync Bus, and a 256 KB diagnostic
PROM (the "IO3 monitor" the CPU PROM loads and runs). clover2.h is the register map
(`IO3_REV1_ID` 3: "2 SCSI controller, Enet copy can be DMA-ed").

The emulator models enough of it to boot the CPU PROM, the IO3 monitor, IRIX 5.3 (install and
multi-user boot from SCSI disk) and to pass the IRIX ide `io` group except ECC (2026-12-14), and to
put IRIX on the host's network (the LANCE, below).

### Storage for the rest

The design rule, stated in the header ([sys/ioboard.asm:5-11](../sys/ioboard.asm#L5)): every
register the module doesn't know is plain storage (a read returns what was last written, 0 at
power-up) and both directions are logged as unknown, so write/read-back tests pass and the log
shows what is faked.

## Address map

All addresses are physical (kseg1 adds 0xa0000000: clover2.h writes them as 0xb7...). "Modelled"
means the code gives the register behaviour; "storage" means read-back of the last write, logged
when `TRACE_UNKNOWN` is on (default; `-q` turns it off).

| PA | Name (clover2.h) | Model |
|---|---|---|
| 0x17c00000-0x17c1ffff | VME A16 (`VME_A16NPBASE`, `VME_A16SBASE`) | absent: MP Bus error, IOEACK (5) on read, IOWACK (4) on write |
| 0x17c20000 | `VME_RMW_ADDR` | storage |
| 0x17d00000 | `LOGRAM_ADDR` | storage |
| 0x17e00000 + 8i | `ETMEM_ADDR` (Ethernet DRAM, 1 MB) | storage |
| 0x17e00004 + 8i | `IO3_PROM_ADDR` (256 KB diagnostic PROM) | modelled, read only |
| 0x17f08007 / 0x17f08107 | `SCSI0A_ADDR` / `SCSI0D_ADDR` | WD33C93A 0 ([scsi.md](scsi.md)) |
| 0x17f0c007 / 0x17f0c107 | `SCSI1A_ADDR` / `SCSI1D_ADDR` | WD33C93A 1 |
| 0x17f10000 + 8i | `NVRAM_ADDR` (i < 2048) | DS1216 / SRAM ([ds1216.md](ds1216.md)) |
| 0x17f18000 | `NVRAM_RESET` | storage |
| 0x17f20000 | `IOLED_ADDR` | modelled (read-only bits) |
| 0x17f28000 | `A24MAPDATA_ADDR` | modelled, read |
| 0x17f30000 | `SWITCH_ADDR` (read) / `SCSI0FLUSH_ADDR` (write) | switch read modelled; the write is storage |
| 0x17f34000 | `SCSI1FLUSH_ADDR` | storage |
| 0x17f40000-3 | `MODE_BYTE0..3` | storage; MODE0 bits 3:0 used by VME A32, MODE3 bits 6/7 drive the SCSI reset pins and bit 0 the LANCE's |
| 0x17f44000 | `IOTIMER_ADDR` (16 MHz free-running) | modelled, read ("The counter" below) |
| 0x17f48000 | `MPBERR0_ADDR` | modelled (error capture) |
| 0x17f4c000 | `MPBERR1_ADDR` | modelled (error capture) |
| 0x17f54000 / 0x17f58000 | `SCSI0CNTR_ADDR` / `SCSI1CNTR_ADDR` (`dma_lo`) | storage, bit 31 forced to 1 on read |
| 0x17f60000 + 8L | `IOINTVECTOR` (L = 0..15) | modelled |
| 0x17f80000 | `MEMERR_ADDR` | storage |
| 0x17fa0000 | `A24MAPW_ADDR` | modelled, write |
| 0x17fb0000 | `A24MAPR_ADDR` | modelled, write |
| 0x17fc0002 / 0x17fc000a | LANCE RDP / RAP | the Am7990 ([below](#ethernet-the-lance)) |
| 0x17fe0000 | `INTMASK_ADDR` (read) / `CLEARMASK_ADDR` (write) | modelled |
| 0x17fe8000 | `SETMASK_ADDR` | modelled |
| 0x17ff0000 | `INTRDBE_ADDR` / `ENETPROM_ADDR` | the ID PROM, byte i at + 8 i in bits 15:8, EBE set in bits 7:0 |
| 0x17ff4000, 0x17ff8000 | LANCE ring RAM, hold-off counter | storage (the LANCE reads its ring RAM here) |
| 0x17fffff0 | `ID_ADDR` (byte 0) and `ID2_ADDR` (0x17fffff3, byte 3) | modelled |

Outside the slot the board also answers VME A24 (pa 0x12000000-0x13ffffff) and VME A32 (pa
0x20000000-0x3fffffff) as a loopback (below); [sys/node.asm:25-34](../sys/node.asm#L25) routes
those windows to `io_vme_read` / `io_vme_write`. The slot-E board and its VME windows are absent
([sys/node.asm:39](../sys/node.asm#L39)).

Byte lanes: the guest is big-endian; a register clover2.h places at byte 0 of a word is data bits
31:24, and one at byte 3 (the SCSI ports, ID2, MODE3) is bits 7:0. Writes go through the byte
enables (`r3k_be_mask`); see [r3k.md](r3k.md) for the lane convention.

## Registers in detail

### ID and ID2 (0x17fffff0)

A read of the word returns `3 << 24` ([sys/ioboard.asm:456-458](../sys/ioboard.asm#L456)): ID byte
= 3 (`IO3_REV1_ID`), ID2 byte (0x17fffff3) = 0, which clover2.h defines as `IO3_REV2_ID2`, "biendian
IO3 ID2_ADDR bit 0 is 0" (the original IO3 reads 1). The choice of the bi-endian board is a
**GUESS** from the PROM file name "io3bprom" ([sys/ioboard.asm:15](../sys/ioboard.asm#L15)).

### Switch register (0x17f30000, read)

Returns `(g_switch & 0xff) << 16`: clover2.h calls it "Switch register byte 1", and the PROM reads
0xb7f30000 and shifts right by 16 ([sys/ioboard.asm:16-19](../sys/ioboard.asm#L16),
[451-455](../sys/ioboard.asm#L451)). Patterns (clover2.h): `PON_SWITCH_PATTERN` 0x81,
`SYMMON_SWITCH_PATTERN` 0x82, `NODIAG_SWITCH_PATTERN` 0x84 ("if set no diag other than 1st
cache"), `MPDEBUG_SWITCH_PATTERN` 0x88, `PREDATOR_SWITCH_PATTERN` 0x40. Default 0; the host's `-s
HEX` sets it ([host/b2r.asm:22](../host/b2r.asm#L22)).

### Diagnostic PROM (0x17e00004 + 8i)

The 256 KB IO3 PROM is four byte-wide 64 KB chips read in parallel: the word at 0x17e00004 + 8i
holds byte i of chip 0 in bits 31:24, chip 1 in 23:16, chip 2 in 15:8, chip 3 in 7:0
([sys/ioboard.asm:20-25](../sys/ioboard.asm#L20), [409-428](../sys/ioboard.asm#L409)). The image
file is the region the CPU PROM builds from it, in order: chip k = file bytes [64K k, 64K k + 64K),
because the CPU PROM copies chip k to 0xb0600000 + k * 0x10000. **Inferred** from the IP15 PROM's
copy loop at 0xbfc051a8. The chip size is the file size / 4; an index past it reads 0. Words at
offsets that are multiples of 8 in this range are the Ethernet DRAM (`ETMEM_ADDR`): storage.

Host: `-i FILE`, default `roms\io3bprom.070-035x-010.bin`, loaded raw (not byte-swapped) into
`g_ioprom` / `g_ioprom_size`; a missing file is reported and the run continues without it
([host/b2r.asm:4457-4473](../host/b2r.asm#L4457)). **Checked**: the CPU PROM's "Loading Monitor ...
Done!" and the IO3 monitor's System Maintenance Menu (Ty's notes).

### A24 / DMA mapper (8K entries)

| PA | Access | Effect |
|---|---|---|
| 0x17fa0000 (`A24MAPW`) | write | entry `(data >> 16) & 0x1fff` = `data & 0xffff` |
| 0x17fb0000 (`A24MAPR`) | write | select entry `(data >> 16) & 0x1fff` for reading |
| 0x17f28000 (`A24MAPDATA`) | read | the selected entry `<< 12` (clover2.h `MAPD_MASK` 0x0ffff000) |

Semantics from the PROM's "I/O Mapper" test at 0xbfc16f90
([sys/ioboard.asm:26-30](../sys/ioboard.asm#L26), [660-672](../sys/ioboard.asm#L660),
[459-464](../sys/ioboard.asm#L459)). An entry is a 16-bit page number (pa >> 12). clover2.h's IO3
allocation: A24 entries 0x000-0x7ff, A32 up to 0x1dff, ENET 256, 128 unused, SCSI1 64 (from 0x1f80),
SCSI0 64 (from 0x1fc0); "SCSI/ENET mappings are enforced by hardware". **Checked**: the PROM's I/O
Mapper test passes.

### IOLED (0x17f20000)

Writes are stored. A read returns the stored byte 0 with clover2.h's read-only bits forced
([sys/ioboard.asm:480-485](../sys/ioboard.asm#L480)):

| Bit (byte 0) | clover2.h | Reads |
|---|---|---|
| 0x80 | `IOLED_IDDATA`, "bit-wise data from chassis PROM" | 0 |
| 0x40 | `IOLED_RMW`, "VME RMW flag" | 0 |
| 0x20 | `IOLED_INT`, "interrupt being processed by IO2" | 1 |
| 0x1f | LED bits | as written |

`IOLED_INT` reading 1 is a **GUESS** that the bit is active low: the IRIX 5.3 kernel (unix.IP5,
the static routine after `setmpvector`, 0x8001d33c) writes CLEARMASK and then waits for it to read
1; the model never has an interrupt half delivered ([sys/ioboard.asm:37-43](../sys/ioboard.asm#L37)).
Found during the IRIX install (Ty's notes).

### MODE (0x17f40000-0x17f40003)

All four bytes are storage. Two uses are modelled, and a third on the IP17:

- MODE0 (byte 0, bits 31:24), bits 3:0, become VME A32 address bits 31:28 (below).
- MODE3 (byte 3, bits 7:0): after any write to the word, bit 0x40 (`SCSI0_RESET`, alias of IO2's
  `M3_PROM`) and bit 0x80 (`SCSI1_RESET`, "IO3 only") are passed as levels to
  `scsi_pin_reset(n, asserted)`, the controllers' master reset pins and the SCSI buses' resets
  ([sys/ioboard.asm:678-701](../sys/ioboard.asm#L678), [scsi.md](scsi.md#reset)). The IO3 monitor
  pulses them (Ty's notes), and IRIX's `wd93_resetbus` does.
- With `BOARD_LANCE` (every board), MODE3 bit 0 (`ET_NRESET`) holds the LANCE in reset
  (`lance_reset_pin`; INFERRED from ide's io 11 and io 13, which set it and clear it before
  programming the chip).

Not modelled: MODE1's `M1_FORCE`, `M1_VMERESET`, `M1_LE64`/`M1_LE32` swizzles (the VME path does not
apply them: **GUESS** that nothing needs them, [sys/ioboard.asm:1017](../sys/ioboard.asm#L1017)),
MODE2's ECC check bits, MODE3's other LANCE bits (`ET_TEST`, `ET_PARENA`, `ET_BADPAR`).

### SCSInCNTR (`dma_lo`, 0x17f54000 / 0x17f58000)

Storage, but a read forces bit 31 (`DMA_BUSERR`, "indicates MP bus error occured") to 1
([sys/ioboard.asm:486-490](../sys/ioboard.asm#L486)): the IO3 monitor (0xb0604348) reports "Bus
error during SCSI DMA" when it reads 0, so the bit is taken as active low (**inferred**). Bits 11:0
are the DMA engine's starting byte offset; bit 15 (`DMA_READFLAG`) is stored but not used (the
direction comes from the SCSI command; see SCSI DMA below).

### Interrupts: INTMASK, CLEARMASK, SETMASK, vectors

Interrupt levels on IO3 ([sys/ioboard.asm:64-65](../sys/ioboard.asm#L64); Ty's notes, inferred
from the PROM): 0 = SCSI/ENET in the IO2-compatible scheme (the PROM uses it for both SCSI
controllers), 1-7 = VME IRQ 1-7, 8 = SCSI0, 9 = SCSI1, 10 = ENET. clover2.h's masks:
`INTMASK_SCSI_ENET` 0x01, `INTMASK_VME1..7` 0x02-0x80, and "added bits for IO3": `INTMASK_SCSI0`
0x100, `INTMASK_SCSI1` 0x200, `INTMASK_IO3ENET` 0x400.

Requests by level (`io_requests`, [sys/ioboard.asm:187-200](../sys/ioboard.asm#L187)) come from the
two SCSI controllers' INT lines (`g_scsi_irq` bits 0, 1) and, with `BOARD_LANCE`, the LANCE's INTR
(`g_lance_irq`, source bit 2): level 0 = SCSI0 | SCSI1 | ENET, level 8 = SCSI0, level 9 = SCSI1,
level 10 = ENET. There are no VME sources.

**INTMASK read (0x17fe0000)** ([sys/ioboard.asm:491-508](../sys/ioboard.asm#L491)):

| Data bits | Contents |
|---|---|
| 31:24 | mask (enables) of levels 7:0 |
| 23:16 | requests ("pending") of levels 7:0 |
| 15:8 | mask of levels 15:8 |
| 7:0 | requests of levels 15:8 |

Bytes 0 and 1 follow clover2.h's `union intmask { unchar mask; unchar pending; short unused; }`.
The placement of levels 15:8 in the low half is a **GUESS** for the IO3 extension
([sys/ioboard.asm:68](../sys/ioboard.asm#L68)).

**CLEARMASK (write 0x17fe0000)** disables, **SETMASK (write 0x17fe8000)** enables, the levels the
write names (`mask_bits`, [sys/ioboard.asm:775-789](../sys/ioboard.asm#L775)): levels 7:0 from data
bits 31:24, plus levels 15:8 from bits 15:8 unless the write is a byte write to lane 3 (byte 0).
The PROM byte-writes `1 << L` for levels below 8 and word-writes 0x100 / 0x200 above (0xbfc069d0);
ide's SCSI interrupt test word-writes 0x01000700 to clear levels 0, 8, 9, 10 (io 10, 0xb008215c).
**GUESS**: bits 23:16 and 7:0 of a write are ignored. A CLEARMASK also drops the cleared levels
from `io_last`, so a re-enabled level can fire again.

**IOINTVECTOR (0x17f60000 + 8L)**, one word per level L = 0..15 (clover2.h `INTVEC_WPAD` 2):
writes store the merged word's low 12 bits (`DESTID_MASK` 0x0f00 = destination CPU, `STATUS_MASK`
0x00ff = status). Reads ([sys/ioboard.asm:509-563](../sys/ioboard.asm#L509)):

- levels other than 0, 8, 9, 10: the stored 12 bits;
- levels 0, 8, 9, 10: stored bits 11:8 plus live request status in bits 7:0 (the PROM's vector test
  compares only bits 11:8 for these): vector 0 bit 0 = SCSI0, bit 1 = SCSI1, and with `BOARD_LANCE`
  bit 2 = the LANCE (ide io 13 waits for it, 0xa0125fcc), with 1 = asserted ("the PROM wants 1 =
  asserted on IO3"); vectors 8 and 9 bit 0 = that controller; vector 10 bit 0 = the LANCE with
  `BOARD_LANCE` (GUESS), else 0;
- every vector reads bit 12 (`INTSTAT_BERR`, "Indicates MP bus error during DMA") as 1. **GUESS**
  that it is active low: the IRIX 5.3 kernel's IO interrupt routine (unix.IP5 0x8001d4f4) reports
  "Bus error during VME DMA" when it reads 0. No DMA bus errors are modelled.

**Delivery** (`io_update_irq`, [sys/ioboard.asm:202-256](../sys/ioboard.asm#L202)). Each call:

1. Sources that rose since the last call (the sources' lines vs `io_lastsrc`) fire their levels:
   a rising SCSI0 fires levels 0 and 8, SCSI1 levels 0 and 9, the LANCE levels 0 and 10. Level 0
   is shared, so it fires once per source assertion, not once per change of the OR.
2. Enabled levels whose request is up and was not up-and-enabled at the previous call (`io_last`)
   also fire: enabling a level with its request already up delivers it.
3. The fired set is masked by the enables. Each fired level's mask bit is cleared: the board
   disarms the level, and software re-arms it with SETMASK. **Inferred** from ide io 10
   (0xb0081ebc), which sets the mask, waits for fintpending and then requires the mask bit to read
   0 ("CLEARMASK register didn't get cleared").
4. For each fired level, the destination is vector bits 11:8. If it is a CPU this build has, the
   board sends a Sync Bus interrupt from id F: `sbcc_io_irq(node, level)` sets a bit in that CPU's
   SBCC fintpending (bit L for levels 1-7, bit 0 for level 0 and levels 8-10; the bit-0 mapping
   beyond what ide io 10 shows is a **GUESS** in [sys/sbcc.asm:191-206](../sys/sbcc.asm#L191)), and
   idintpending bit F ([sbcc.md](sbcc.md)). The destination is always taken as a CPU number: ids
   from `g_ncpus` on are dropped, and clover2.h's group destinations (`GROUP0` 0x4, `GROUP1` 0x8)
   are not interpreted (4 reaches CPU 4 if the build has one).

Edge triggering per source is a **GUESS** ([sys/ioboard.asm:84-86](../sys/ioboard.asm#L84)): the
PROM resets SCSI0 while SCSI1 still has an interrupt pending, and level 0 must fire again.
`io_update_irq` runs after every SCSI port access, MODE write and mask write, and from `io_tick`
once per round.

### The counter (IOTIMER 0x17f44000)

A free-running counter of 32 bits, 16 MHz (clover2.h `IOTIMER_ADDR`, `IOTIMER_FREQ`); it goes once
round in 268 s. On host time it is the host's clock since the run started (`host_iotimer`,
host/b2r.asm), on cycle time the reading CPU's cycles. A write isn't seen (GUESS: no PROM, no `ide`
and no kernel looked at writes it).

**No CPU reads less than another has read**: on host time because all read one clock, on cycle time
because a CPU that is behind in its cycles gets the most that has been read (`io_timer`). IRIX 5.3
takes a time that went back for a whole turn (CONFIRMED in the IP15 kernel's code:
`nonactive_timer_switch`, 0x80032610): 268 s more on a process's account. With the CPUs on threads
the read goes without the device lock (`mt_bus_read`).

Who reads it (CONFIRMED in the kernels' code):

- **IRIX 5.3**, whose timestamps it is on an IO3 (`timestamp_init`, 0x80008e1c). At each entry into the
  kernel and each way out, for the time of every process (`timer_read`, 0x80032ae4, divides by
  `timer_freq`, 16,000,000); at each clock tick, and `gettimeofday` is that tick plus what the counter
  has done since; the gang scheduler.
- **IRIX 6.2** on an IP17 takes its timestamps from Count and only hands the counter out.
- **Programs** that map it (`syssgi(SGI_QUERY_CYCLECNTR)`), IRIS Performer's among them.

Without it `/bin/time` says `user 0.00` of a program that has computed for four seconds,
`gettimeofday` moves in the 10 ms steps of the tick, and Performer's perfly says "Mapped CYCLECNTR
clock at 0xb7f44000, but appears inactive". Measured with
[tools/cputest/clock.c](../tools/cputest/clock.c) on the 4D/480 with 8 CPUs (threads, one thread,
`-f`, `-M -f`): the rate within 0.04% of `gettimeofday`'s, never back in 40,000 reads that 8
processes took in turn, and the user and system time of 1 to 16 processes 93-99% of what there was.

**With threads on cycle time** (`-M` with `-f` or without a RealityEngine, which only tests use)
that one reading was luck. In 32 more, half on each of the fast cores of the day (2026-12-23), the
two differed by -3.5 to +2.1% over 2 s, up to 70 ms, and 28 times by more than the 0.1% that
`clock.c` allows; now and then a process had more time than there was. INFERRED: a CPU then runs 2 s
of the guest's in some 0.1 s of the host's, and an idle CPU 0, whose tick is IRIX's clock, is moved
on only once a pass of the system thread, which is tens of milliseconds of such a guest's. It doesn't
happen with threads on the host's time (eight readings that day, within 0.03%) nor on one thread
(eight, within 0.006%), and no process had too much time in either.

**IRIX 5.3's own clock may run ahead of it** (CONFIRMED in the IP15 kernel's code, 2026-12-19).
`gettimeofday` is the last tick's time plus the counter's steps since (`nanotime_syscall`,
0x8000e498), and when that isn't later than its last answer, the last answer plus 1 us. Such an
answer comes whenever a tick has come late. Here a call takes just under 1 us, so a program that
only calls `gettimeofday` keeps the answers ahead of the clock until it stops: 0.3-1.1% over a
second in `clock.c`'s runs, and 35 ms at the most in the first 25 s after a login, the same in every
build tried. On the hardware a call takes longer than the 1 us it adds (INFERRED from the CPU's 40
MHz). `clock.c` waited in such a loop to measure the counter's rate and called the counter wrong;
now it waits by the counter itself.

With the core of 2026-12-23 a call takes some 0.6 us, and such a loop runs 1.7 times too fast. It
also goes back, once a second: IRIX adds its microsecond without a carry into the seconds, so the
answers pass 1,000,000 us and fall to the clock's time when the next second begins (CONFIRMED in
`nanotime_syscall`, 0x8000eac8 in the kernel with the RealityEngine's drivers; -0.35 s in the clock
test of the sgironwail port). A program that waits or measures in a loop of nothing but
`gettimeofday` calls has to use the mapped counter instead.

### MP Bus error capture (MPBERR0 0x17f48000, MPBERR1 0x17f4c000)

The board latches the first failing MP Bus cycle
([sys/ioboard.asm:791-844](../sys/ioboard.asm#L791)). Every bus error the CPU board latches
(`bus_error` in [sys/node.asm:829-842](../sys/node.asm#L829): absent devices, memory beyond RAM, VME
with nobody answering) calls `io_berr(node, pa, type)`. If nothing is held, it captures:

- MPBERR0 = the pa;
- MPBERR1 = clover2.h `union mpberr1`: bit 8 `valid` = 0 (active low: a capture is held), bit 6
  `read`, bits 5:4 `errtype` (0 cache, 1 DMA, 2 3-way, 3 PIO), bits 3:0 `busmaster` = the CPU's MP
  Bus id, bits 31:16 (`wbaddr`) as stored.

The type mapping: MPSR BET 0 (NBREAD, a memory read) gives errtype 0 + read; 4 (IOWACK) gives PIO
(3) without read; any other (5, IOEACK) gives PIO + read. **GUESS**: a CPU's absent-device cycles
are PIO. ide io 12 (0xb0066fb0) reads a word of absent memory and requires MPBERR0 = that pa, a
read, errtype 0 and its own CPU as master (**Checked** by io 12 passing).

The IP17 (sys/ip17.asm `berr_latch`, 2026-11-14) passes type 1 for an uncached read of memory
that isn't there: errtype 1 (DMA) + read, `wbaddr` = pa[31:16] (INFERRED: the IP17 ide's io 9 and
io 25 expect a DMA-class capture for an uncached memory read; GUESS that the capture always sets
`wbaddr`; the Power Series path is unchanged, which keeps its io 12 passing).

Reads: while a capture is held, MPBERR0/1 return it. Otherwise MPBERR0 returns the stored word
and MPBERR1 the stored word with bit 8 set: ide prints the MP Bus error registers after a test
unless it is set (0xb00501d8). A word write to MPBERR0 (byte enables 15) re-arms the capture (ide
does `sw $zero` there after reading, 0xb0050244). **GUESS**: MODE2 / MODE3 (bytes 2 and 3 of these
words, see Open questions) read as the capture while it is held.

## Ethernet: the LANCE

[sys/lance.asm](../sys/lance.asm), on every board (`BOARD_LANCE`, [sys/sys.inc](../sys/sys.inc); a
board file may set it to 0). IRIX 6.2 panics in its network setup without an Ethernet
("in_pcbsetaddr primary is loopback"); IRIX 5.3's IO3 driver (`et3_*`, read in the kernel's
disassembly, 2026-12-14) uses the same addresses, mapper entries and initialization sequence as ide;
ide.IP17's io 11-13 and ide.IP5's io 17-19 test the chip. The header of lance.asm has the map and
the chip:

- RDP / RAP at 0x17fc0000 / 0x17fc0008 (data bits 15:0); the ID PROM at 0x17ff0000 + 8 i, the
  station address in reverse order: 08:00:69:BB:00:01, BB the board's number (0x17, 0x15, 0x13,
  0x07; GUESS: any SGI-prefixed address will do), or `--mac`'s;
- ring RAM at 0x17ff4000, which the LANCE sees at 0x800000 (INFERRED from io 13; IRIX 5.3's driver
  puts its initialization block and rings there the same way); other LANCE addresses through
  mapper entries 0x1e00 + A[19:12];
- MODE3 bit 0 (ET_NRESET) holds it in reset; its interrupt is vector 0's status bit 2 and IO3
  levels 0 and 10;
- the receiver takes frames for its station address, broadcasts, the multicasts whose bit of the
  logical address filter is set, or with PROM every frame. The bit is the top 6 bits of the CRC-32
  register over the destination address (CONFIRMED against the Am7990 manual's appendix B; IRIX
  5.3's kernel hashes the same way);
- in loopback a frame comes back to the receiver with its CRC, and the wire isn't heard; in normal
  mode a sent frame goes to B2R's own machine, 192.0.2.254, first ([files.md](files.md#the-link)),
  and what isn't for that side of the wire is gone, or with `--ether` goes on to the host's network.

The transmitter's ring is polled from `io_tick` (`lance_tick`), which also hands the receiver the
frames the wire brought; the chip's registers, the initialization block and the descriptors are as
the Am7990 data sheet has them (lance.asm's header says what was checked against AMD's 1986
technical manual and what is a GUESS).

### On the host's network

`b2r --ether ADAPTER` puts the LANCE on a host adapter's network ([host/net.asm](../host/net.asm)):
the guest is a machine of that network, with its own station address. ADAPTER is the adapter's
Windows name (`Get-NetAdapter`'s Name, such as `Ethernet`), its description, its `{GUID}`, or
`auto`, the first Ethernet adapter that is up and has a default gateway. Where there is no such
adapter, the log lists those that there are, and the machine runs without a network until there is
one. The run ends (exit code 2) where there is no Npcap, or where Npcap refuses the adapter.

`--mac XX:XX:XX:XX:XX:XX` sets the ID PROM's address: two emulators on one network need different
ones (IRIX 5.3's driver wants the first byte to be 08, and ide's io 11 wants SGI's prefix 08:00:69).
Without `--ether` nothing is loaded and no frame leaves the emulator.

Decision (Ty, 2026-12-14): the wire is Npcap on the host's adapter, installed without its WinPcap
compatibility mode.

What the host needs: Npcap ([npcap.com](https://npcap.com); the user installs it), with its
"restrict to administrators" option off (registry `AdminOnly` 0): then the emulator needs no
elevation (CONFIRMED 2026-12-14). Installed without the WinPcap
compatibility mode, its DLLs are only in `System32\Npcap`: wpcap.dll is loaded from there by its
full path, so nothing links against it. No bridge, TAP adapter or change to the host's network
settings is involved.

How it works:

- Two pcap handles on `\Device\NPF_{GUID}`. The receive handle is promiscuous, in immediate mode,
  with an 8 MiB driver buffer and a BPF program in the driver that passes only the guest's frames:
  `(ether dst G or ether multicast) and not ether src G`, or with the LANCE's PROM bit
  `not ether src G`, G the station address of the last INIT (`net_filter`). The send handle's
  program takes nothing.
- Two host threads that never touch the LANCE or guest memory ([cpu-threads.md](cpu-threads.md)):
  the receive thread fills a ring of 1024 frames that `lance_tick` empties under the device lock;
  the send thread empties a ring of 256 frames that `lance_tx` fills (a frame stays in the guest's
  transmit ring while it is full). Each ring has one writer and one reader.
- A frame from the wire waits in the ring while the guest's receive ring has no buffer for it: the
  chip would lose it and set MISS, but this wire delivers faster than 10 Mbit/s. Frames that come
  while the receiver is off, or that find the ring full, are dropped and counted.
- The host's own frames are captured before the adapter's offloads (large send, checksums). So every
  IPv4 frame's header checksum, and its TCP or UDP checksum unless it is a fragment, is made again;
  an IPv4 TCP frame over 1514 bytes is cut into segments of at most 1500 bytes of IP (sequence
  numbers, IP ids, flags, checksums); other frames that long are dropped and counted. Every frame is
  padded to 60 bytes and gets its FCS, which the LANCE counts in RMD3's message length.
- The guest's frames go out without an FCS (the adapter adds it). With DTCR the CPU's own last 4
  bytes are taken for the FCS and left off.
- A frame waits for the next round's `lance_tick`; while the guest idles, `dev_wait`'s naps (at
  most 0.5 ms, [timing.md](timing.md)) bound that wait, since nothing wakes the run loop for a
  frame (INFERRED from the run loop; not measured).
- **An adapter goes away and comes back:** the PC sleeps, a plug is pulled, a driver is started
  again. Then a read or a send fails. Each thread waits 2 s, closes its handle, looks for the
  adapter and opens it again, for as long as that takes. After a sleep (the clock that counts it is
  a second or more ahead of the one that doesn't) both handles are made anew without an error too.
  What the guest sends meanwhile is lost, as on a wire that nobody else is on. The log says "the
  adapter is away", with the reason, and then "the machine is on the network". Npcap's own list of
  changes is why the handles are new and why there is a wait (read 2027-01-01): one that lived
  through such a change could receive nothing more without an error (1.73) or keep the whole PC from
  receiving (before 1.79), and one that was closed just while its adapter went could crash Windows
  (before 1.80).
- **The first send that fails** is logged once, with Npcap's reason (`net: sending fails: ...`): an
  adapter that takes nothing from another station's address, as many wireless ones (INFERRED), shows
  itself so.
- At exit the counts are logged: `net: sent N frames (F failed); received ... the LANCE took ...`.

The host's own network stack hears what the guest sends, because NDIS loops sent frames back to the
adapter's other protocols: the guest's ARP broadcasts and its unicasts to the host were answered
(CONFIRMED 2026-12-14, by comparing the guest's ARP table with the adapter's address). So the guest
reaches the PC it runs on as well as the other machines.

`build.ps1 -Test` checks all of this but the real thing: [test/nettest.py](../test/nettest.py) plays
the board, Npcap, Windows' list of adapters and its clocks, with frames of every kind, large sends,
both filters, and an adapter that isn't there yet, goes away, refuses or sleeps. Not checked on a
real network: throughput; the large-send cutting; PROM mode; a sleep of the PC.

What a guest at an address of 192.0.2.0/24, IRIX's default, sends stays inside B2R, all but a DHCP
request ([files.md](files.md#addresses)). IRIX's `/etc/init.d/network` uses "standalone network
mode" while IRIS has the default address 192.0.2.1: et0 gets the address and is left down, and the
address is routed through lo0 (CONFIRMED: 5.3's script; IRIX 6.2 on the IP17 does the same). To be
on the network the guest needs an address of its own: in `/etc/hosts`, chosen by the network's
owner, or from the network's DHCP server ("DHCP", below).

### DHCP

IRIX's DHCP client is SGI's `proclaim` (`/usr/etc/proclaim`). At boot `/etc/init.d/run-proclaim`
(6.2's `S31proclaim`, which runs `proclaim -i`) or 5.3's `/etc/init.d/auto_ipaddress` (linked
into no `rc2.d`) starts it when `chkconfig autoconfig_ipaddress` is on; it is off on the disks,
and 5.3's proclaim exits at once without it (CONFIRMED: its `main`, IDA 8.3). With a lease it
comments out the old IRIS line of `/etc/hosts`, adds the leased address and restarts the network,
so et0 comes up on the network instead of in standalone mode (CONFIRMED on 6.2, 2026-12-14). To
use it:

```
chkconfig autoconfig_ipaddress on
```

and reboot, or on 6.2 run `/etc/init.d/run-proclaim start`. Neither proclaim asks for a router
(option 3) or name servers (6): 5.3 asks for 51, 1, 12, 54, 80 and 81, and 6.2 also for 40, 15,
50, 44 and 46 (CONFIRMED from a capture). So a leased guest has no default route and stays on its
network until one is added.

Nor does a leased guest look names up: IRIX has no `/etc/resolv.conf` as installed, and with none
`nslookup` asks 0.0.0.0 and gets "No response from server" (2026-12-14, IRIX 6.2). 6.2's proclaim
asks for the router and the name servers when `/etc/config/proclaim.options` has `DHCPoptionsToGet:
3 6` (commented out as installed), and writes the answers into
`/var/adm/proclaim.lease_info_ascii.et0` as `Routers:` and `DNSservers:`; but nothing on 6.2 uses
them. proclaim writes no `/etc/resolv.conf`, and 6.2 has no `/usr/etc/dhcpcopt`, which IRIX 6.5.5's
`run-proclaim` runs after proclaim and which adds only the default route (CONFIRMED from 6.5.5 and
from a 6.2 run). So names and the internet take the setup of any IRIX machine with a fixed router,
ROUTER its address:

```
/etc/resolv.conf                     nameserver ROUTER
                                     hostresorder local bind
/etc/config/static-route.options     $ROUTE $QUIET add default ROUTER
```

`/etc/init.d/network` reads `static-route.options` at every boot. `hostresorder local bind` looks
names up in `/etc/hosts` before DNS, so the machine's own name never waits on the router (6.2's
libc reads the keyword: CONFIRMED from its strings).

IRIX 6.5.22 differs in three ways (the first two CONFIRMED from its scripts, 2026-12-20):

- Names go through `/etc/nsswitch.conf`, whose `hosts: nis dns files` asks DNS first. With a name
  server set, `hosts: files nis dns` keeps the machine's own name off the network;
  `/etc/resolv.conf` needs only its `nameserver` line. `static-route.options` runs its commands
  with `$CAP_NET`: `$CAP_NET "$ROUTE $QUIET add default ROUTER"`.
- Its `dhcpcopt` also does what 6.5.5's doesn't: if `DHCPoptionsToGet` has 3 and 6, it writes
  `/etc/resolv.conf` from the lease as well as the default route, so there a machine could take its
  router and name server from each lease. The setup here has them fixed, as on 6.2.
- Its client switches itself off when nobody answers. It counts the starts without an answer in
  `/etc/config/proclaim.options` (`Invocations: 2 0`, the most and the count), and at the second one
  runs `chkconfig autoconfig_ipaddress off` (CONFIRMED on a copy of the disk that started twice off
  the network, 2026-12-21, and in IRIX 6.5.5). So after two starts in a row without
  `--ether`, or with the router down, IRIX asks for no address any more until `chkconfig
  autoconfig_ipaddress on` as root and a restart.

Checked with one router as the DHCP server, the frames captured on the host through a second Npcap
handle (2026-12-14, for 6.5.22 2026-12-20):

- **The devices have to be on host time,** which `--ether` sees to, with the window or without it
  (Decision (Ty, 2026-12-14); [timing.md](timing.md) "The modes"). For a station address that it
  hadn't seen, the router sent its OFFER 3.3 to 3.5 s after the DISCOVER, and proclaim waits 2 s and
  5 s (INFERRED from IRIX 6.5.5; the capture agrees). On cycle time the guest's seconds were a sixth
  as long, and it gave up first.
- **IRIX 6.2 on the IP17** (proclaim "SGI dhcp client V2.0.1") got a lease of 86,400 s in IRIX's own
  way, `chkconfig autoconfig_ipaddress on` and `/etc/init.d/run-proclaim start`. et0 came up on the
  leased address, and the guest and the router and the host pinged each other. Every DHCP frame both
  ways had valid IP and UDP checksums, so the checksum rewrite on the receive path holds for UDP.
- **IRIX 6.5.22 on the IP19** (proclaim "SGI dhcp client V2.0.2"), whose Ethernet is the EPC's
  ([ip19.md](ip19.md#the-ethernet)), got one the same way, 4 s after proclaim began.
- **Names:** with the setup above both releases had their default route after the start, and found
  machines on the internet by name.
- **IRIX 5.3 on the IP15** (proclaim built 11/03/94) got none. It sets et0's address to
  255.255.255.0 before it broadcasts: its function at 0x402d58 hands `inet_addr("255.255.255.0")` to
  `SIOCSIFADDR` at 0x402204 (IDA 8.3). So its DISCOVERs leave from 255.255.255.0, UDP port 1037,
  where RFC 1541 has a client send from 0.0.0.0, port 68, and the router answered none of the four.
  GUESS: the router's IP stack drops that source address before its DHCP server sees it.

## SCSI DMA (`io_scsi_dma`)

`void io_scsi_dma(u32 ctl, u8 *buf, u32 bytes, u32 into_memory)`
([sys/ioboard.asm:846-1000](../sys/ioboard.asm#L846)), called by the WD33C93 model when a
select-and-transfer moves data ([scsi.md](scsi.md)). Each controller walks its own 64 mapper
entries, SCSI0 from 0x1fc0 and SCSI1 from 0x1f80 (clover2.h's IO3 map; the IO3 monitor's
0xb0603ae4 / 0xb0603bf4 use these bases). The starting byte offset is `dma_lo & 0xfff`; byte k of
the transfer goes to page entry `base + ((offset + k) >> 12 & 63)`, pa = `entry << 12 | ((offset +
k) & 0xfff)`. The monitor loads entries with `(entry << 16) | (pa >> 12)` through A24MAPW
(0xb0603e58) and writes `dma_lo = (buffer & 0xfff) | read flag` (0xb06039f8).

- Direction is the argument (from the target's data phase), not `DMA_READFLAG`.
- Bytes whose pa is beyond RAM are skipped (the buffer pointer still advances).
- The offset wraps within 64 pages (256 KB), which is why long transfers pause and resume in the
  controller.
- It goes a page of the window at a time (2026-12-19). On the accurate R3000 core `l2_dma(pa,
  write)` is called for each 16-byte line first, and the CPUs' L2s give it up or drop it
  ([l2.md](l2.md)). Once a page's bytes are in memory `l2_written(pa, bytes)` has the decoded code
  there marked stale, on the fast core ([fast-core.md](fast-core.md)) and on the R4000 boards
  ([ip17.md](ip17.md)).
- Memory holds each guest word as a host word, so a guest byte is at `pa ^ 3`. Whole words are
  copied eight at a time with their bytes turned round, anything else byte by byte: 64 KB in 1.1 us,
  against 43 byte by byte (the routine alone, on the host), with the device lock held.
- The transfer is instantaneous; the controller adds the time to its completion.

## VME loopback (`io_vme_read`, `io_vme_write`)

No VME cards are installed, so the only VME slave is the IO3 board itself, which answers into
memory ([sys/ioboard.asm:994-1142](../sys/ioboard.asm#L994)). `vme_pa` turns the CPU's pa into a
RAM offset or "nobody":

| Window | VME address | Slave decode |
|---|---|---|
| A24, pa 0x12000000-0x12ffffff (non-privileged), 0x13000000-0x13ffffff (supervisor) | pa & 0xffffff | below 0x800000: mapper entry `addr >> 12`, pa = `entry << 12 \| (addr & 0xffc)`; 0x800000 and up: nobody ("IO2/3 does not respond to any A24 address with the highest bit on", clover2.h) |
| A32, pa 0x20000000-0x2fffffff (NP), 0x30000000-0x3fffffff (S) | `{MODE0[3:0], pa[27:0]}` | VME[31:28] = 0: unmapped, pa = VME[27:0]; = 8: mapper entry VME[24:12]; else nobody |

The A32 decode follows clover2.h's mapper note ("the MSB bit has to be set ... the next 3 bits must
match bit 28-30 of the MODE register which are set to 0, the next 3 bits are don't care, then the
next 13 are decoded by the mapper") and IRIX's `M0_MASTER` = 1 giving VME 0x10000000-0x1fffffff.
**GUESSES**: the compared bits 30:28 are fixed at 0, and VME[31:28] = 0 is an unmapped slave
window onto memory (ide's VME32 test, 0xb0065cf0, writes MODE0 = 0 for its "Unmapped" pass and
needs a write to pa 0x20000000 + X to land at X; MODE0 = 8 for the mapped pass). ide's "memory test
via vme24 space" (0xb0065580) exercises A24. **Checked**: ide io 9 passes (Ty's notes).

A resolved address beyond RAM, or nobody, is an MP Bus error: IOEACK on read (returns 0), IOWACK
on write, through `node_bus_error`. Reads and writes are whole words merged with the byte enables;
lanes pass straight through (VME is big-endian like memory). Each access calls `l2_dma` first (a read
makes the L2s give up M, a write drops the line), and a write `l2_written` after it (decoded code goes
stale), on every board.

## Emulator interface

| Symbol | Contract | Called by |
|---|---|---|
| `u64 io_read(node_t *, u32 pa)` | slot F read: value in eax, `BOARD_IO_EXTRA` latency in rax[63:32]; never returns a bus error itself (absent A16 latches one through `node_bus_error`) | node.asm decode, device 15 |
| `void io_write(node_t *, u32 pa, u32 data, u32 be)` | slot F write; every write is first merged into the backing store | node.asm |
| `u64 io_vme_read(node_t *, u32 pa)`, `void io_vme_write(...)` | VME A24/A32 loopback | node.asm, pa 0x12-0x13xxxxxx and 0x20-0x3fxxxxxx |
| `void io_berr(node_t *, u32 pa, u32 type)` | MPBERR capture (type: the MPSR BET, or 1 for the IP17's DMA-class read); preserves all but rax, r8 | node.asm `bus_error`, sys/ip17.asm |
| `void io_update_irq()` | deliver rising enabled requests | this module, `io_tick` |
| `void io_tick()` | `scsi_tick`, `lance_tick` (with `BOARD_LANCE`), `io_update_irq()` | host run loop after every round ([host/b2r.asm:5002](../host/b2r.asm#L5002)), the system thread when the CPUs have their own |
| `void io_scsi_dma(u32 ctl, u8 *buf, u32 bytes, u32 into_memory)` | SCSI DMA through the mapper | wd33c93.asm |
| `g_ioprom`, `g_ioprom_size` | the PROM image | host (`-i`) |
| `g_switch` | switch register value | host (`-s`) |
| `io_store`, `io_map` | the backing store and the mapper (global with `BOARD_LANCE`) | lance.asm (its ring RAM and DMA) |

State is module-global (`io_store` 4 MiB backing, `io_map[8192]`, `io_mask`, `io_last`,
`io_lastsrc`, `io_vec[16]`, the capture): one IO board per machine. On one host thread everything
runs on the emulator thread; with a thread per CPU the CPU threads' accesses and the system thread's
`io_tick` hold the device lock, but for the reads of `IOTIMER` ([cpu-threads.md](cpu-threads.md)).

Logging: modelled accesses are logged under `TRACE_DEV` (`-t`); storage accesses under
`TRACE_UNKNOWN` (default on) as `?cpuN R/W pa = value pc ...` lines from `node_log_access`.

## Not modelled

- The LANCE's Ethernet DRAM and hold-off counter (storage); its memory errors (MERR), babble,
  collisions, BUFF errors and the wire's 10 Mbit/s; INTRDBE's EBE never reports a DMA error.
- ECC / memory error (`MEMERR_ADDR`, MODE1 `M1_FORCE`, MODE2): ide io 15 fails (io 25 on the
  IP17), and so does io 20, which forces bad check bits into the LANCE's transmit buffer (MODE2 =
  0x95, MODE1 bit 0) and wants the DMA to latch EBE and MPBERR0.
- VME interrupts, VME cards, A16 space (bus errors), VME RMW, the MODE1 swizzles and VME reset.
- SCSI DMA flush registers, `NVRAM_RESET`, `LOGRAM`, `INTRDBE` status (EBE reads 1 on the IP17),
  chassis ID PROM serial data.
- DMA bus errors (`DMA_BUSERR`, `INTSTAT_BERR` always read "no error").
- The slot-E IO board.

## Open questions

- **Vector 0 polarity.** clover2.h's IO2 vector-0 definitions say `SCSI0REQ_MASK` 0x01 and
  `SCSI1REQ_MASK` 0x02 are "active low"; the code reads 1 = asserted because "the PROM wants 1 =
  asserted on IO3" ([sys/ioboard.asm:77-80](../sys/ioboard.asm#L77)). Either IO3 differs from IO2
  or the PROM test reads it another way; unresolved.
- **MODE byte addresses.** clover2.h has two sets: the IO2 section's `MODE_BYTE0..3` at
  0x17f40000-3 (what the code uses), and an "MC1 defines" section with `MODE1_ADDR` 0xb7f44001,
  `MODE2_ADDR` 0xb7f48002, `MODE3_ADDR` 0xb7f4c003, overlapping IOTIMER, MPBERR0 and MPBERR1. The
  code's guess that MODE2/MODE3 read as the capture refers to these overlaps; a write to 0x17f4c003
  does not drive the SCSI resets. Which set IO3 decodes is not settled.
- **INTMASK levels 15:8** placement (bits 15:8 / 7:0) and the ignored write lanes are guesses.
- **Shared level 0 and fintpending bit 0** for levels 8-10: guessed beyond ide io 10.
- **IOLED_INT** and **INTSTAT_BERR** active-low readings are guesses that satisfy the IRIX kernel.
- **ECC on the IP17** (io 25): the test's uncached stores never reach the board, because in cache
  mode the R4000 core does uncached RAM itself; a core hook would be needed, and that is Ty's call
  ([ip17.md](ip17.md) "Open").
- **The RealityEngine desktop with et0.** Headless, IRIS answers ping, UDP and TCP in standalone
  mode (above); the desktop's `chost`, which needs `objectserver` at IRIS, hasn't been run with the
  LANCE (a live RealityEngine run).
- **Other adapters than one wired Ethernet adapter** (Wi-Fi, adapters that strip VLAN tags or
  coalesce differently) haven't been tried. Npcap can't send from another address on most Wi-Fi
  adapters (INFERRED from 802.11's addressing, not tested), so `auto` takes none of them; one that
  is named is tried. [ideas.md](ideas.md#threads-and-the-system) has a way for them.
- **DHCP on IRIX 5.3** ("DHCP", above). Why the router ignores 5.3's DISCOVERs from 255.255.255.0
  isn't known (GUESS above); a DISCOVER sent from the host with that source would show it.

## Sources

- [sys/ioboard.asm](../sys/ioboard.asm): the board.
- [sys/lance.asm](../sys/lance.asm): the LANCE; [host/net.asm](../host/net.asm): its wire through
  Npcap; [host/link.asm](../host/link.asm): B2R's own machine on it.
- AMD's Am7990 technical manual (1986) and Am7990 reference guide (1986): the chip,
  the logical address filter's hash (appendix B), the runt rule.
- IRIX 5.3's kernel, from an IDA database of the IP5's (`unix.IP5.5.3.idb`), dumped headless with
  [tools/re/ida/idadis.py](../tools/re/ida/idadis.py) (2026-12-14): the IO3 Ethernet driver
  `et3_*` and the filter hash at 0x800fba40; ide.IP5 (the 5.3 Diagnostics CD): io 17-20.
- IRIX 5.3's `/etc/init.d/network`: standalone network mode.
- IRIX 5.3's and 6.2's `/usr/etc/proclaim`, `/etc/init.d/auto_ipaddress` and
  `/etc/init.d/run-proclaim` (5.3's proclaim disassembled with IDA 8.3 and idadis.py, 2026-12-14);
  IRIX 6.5.5: proclaim's retransmit schedule, how it finds its interface, the hosts file, and
  `ether_output`'s error counts.
- [sys/ds1216.asm](../sys/ds1216.asm): the NVRAM and clock behind 0x17f10000 ([ds1216.md](ds1216.md)).
- [sys/wd33c93.asm](../sys/wd33c93.asm), [sys/scsidev.asm](../sys/scsidev.asm): the two SCSI
  controllers and their targets ([scsi.md](scsi.md)).
- [sys/sbcc.asm](../sys/sbcc.asm) `sbcc_io_irq`: where the board's interrupts land ([sbcc.md](sbcc.md)).
- [sys/node.asm](../sys/node.asm): the decode that routes slot F, VME and bus errors here;
  [sys/ip17.asm](../sys/ip17.asm) on the IP17.
- IRIX 5.3's `sys/clover2.h`, "IO2 Board Addresses": the register map.
