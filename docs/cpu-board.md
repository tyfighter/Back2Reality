# The IP7-family CPU board glue (the per-CPU "node")

One `node_t` per CPU: the R3000's bus callbacks, the physical address decode, the CPU-local
registers (PROM, MPSR, bus-error and timer acknowledges, LED / 3-way disable register, 3-way
transfer state), the interrupt pin wiring and the unknown-access log. The code is
[sys/node.asm](../sys/node.asm), with the board constants in [sys/boards/](../sys/boards) and the
shared structures in [sys/sys.inc](../sys/sys.inc). This document is the IP7 family (IP7, IP13,
IP15); the IRIS Crimson's IP17 has its own board module ([ip17.md](ip17.md)).

## Status

As of 2026-12-30:

- **Modelled:** the whole CPU-local register set of the IP7 family, the physical address decode,
  MP Bus errors as latched interrupts, the interrupt wiring, the 3-way transfer state machine and
  the unknown-access log.
- **Two cores.** The node serves both R3000 cores. On the accurate core (the PROM's run, or every
  run with `-a`) every RAM access comes through the node and the L2. On the fast core (the
  default once the kernel runs, [fast-core.md](fast-core.md)) the core reads and writes RAM itself;
  the node then sees device and PROM accesses, DIRECT_MEM and TOPMEM, and, while a 3-way transfer
  is armed, partial stores to RAM (3-way transfer, below).
- **Threads.** With a host thread per CPU (the default with several CPUs on the host's time,
  [cpu-threads.md](cpu-threads.md)) the cores' callbacks hold the device lock but for what a CPU does
  all the time (the SBCC's locks, stores for the graphics), and pins raised from another thread are
  posted to the CPU's own thread (Interrupts).
- **Works:** the IP15 PROM's POST on both CPUs (caches, memory, MP caches, Timer/Clock, SBCC), the
  IO3 monitor, IRIX 5.3 MP on both CPUs, IRIX 5.3 ide (cpu 48/48, path 26/26, bus 8/8, mp 21 with 12
  skipped, on 2026-10-25),  and the RealityEngine X server and IRIS GL through 3-way. IRIX 5.3 runs
  on up to 8 CPUs (four IP15 boards: SPEC CPU89/92 rate runs).
- **Not modelled:** IP5 and IP9, MP Bus device IDs 0-7, the secondary IO board, bus error
  exceptions (Open questions).

## Role

On the Power Series every CPU has its own set of board-local chips: boot PROM, 8254 timer,
DUARTs, SBCC, MP status register, LED register, interrupt and bus-error logic, L2 cache and the
WB2 write buffers (Ty's notes, "Power Series CPU boards"; [S3] in Ty's MP Bus notes: "each CPU
has its own EPROM, UARTs, timer, interrupt and control/status registers, and a SYNCBUS
controller gate array"). These sit in the CPU-local physical range 0x18000000-0x1fffffff, which
never goes out on the MP Bus, so the same address reaches a different chip on each CPU (Ty's
notes, "SGI system bus + address map").

The emulator models this as one `node_t` per CPU. The node is the core's `bus_ctx`
([r3k.inc section 12](../r3k/r3k.inc#L1026)): every access the core can't serve from its own
caches arrives at `node_bus_read` / `node_bus_write` with the node of the CPU that made it.
This document is the IP7 family (IP7, IP13, IP15 - "IP7" in SGI software; Ty's notes). IP5 and
IP9 differ in the MPSR, the SBCC lanes, the L2 tag window, the 3-way addresses and the
interrupt pins, and none of that is implemented. The IRIS Crimson's IP17 has its own board
module and the R4000 core ([ip17.md](ip17.md)).

## Board configuration

Chosen when a run starts ([sys/sys.inc:5-19](../sys/sys.inc#L5)): `--system`
names the board (`IP7`, `IP13`, `IP15`) or a model (4D/220 to 4D/480), `--num-cpus` gives 1, 2, 4
or 8 CPUs (default: the model's, or two; MP Bus IDs 0-7 are the CPUs,
[sys.inc:130](../sys/sys.inc#L130)), and `--mem` 16 to 256 MiB in steps of 16 (default 128):
[system.md](system.md) section 2. `node.asm` and `l2.asm` serve all three. What differs
between the boards they read from `g_board`, as the rest of the emulator does: the L2's size
(`l2_last`), the place of its tags' bits (`l2_shift`), and the extra latency of a device and of the
PROM (`io_lat`, `prom_lat`). [sys/psboard.asm](../sys/psboard.asm) makes each board's description.

| | IP7 | IP13 | IP15 | Source |
|---|---|---|---|---|
| CPU clock (`BOARD_CPU_HZ`) | 25 MHz | 33.333 MHz | 40 MHz | Ty (known) |
| CPUs per board | 2 | 2 (4D/310: 1) | 2 | Ty (known) |
| I / D cache | 64 / 64 KiB | 64 / 64 KiB | 64 / 64 KiB | Ty (known) |
| L2 (`BOARD_L2_BYTES`) | 256 KiB | 256 KiB | 1 MiB | Ty (known); IP5.h `IP7STAG_END_ADDR` / `IP15STAG_END_ADDR` |
| L2 tag field | pa[27:18] in bits 11:2 | pa[27:18] in bits 9:0 | pa[27:20] in bits 9:2 | inferred from ide; IP7 vs IP13 assignment GUESS ([l2.md](l2.md#tag-word)) |
| `BOARD_IREFILL` / `DREFILL` | 4 words | 4 | 4 | GUESS (matches the 16-byte line) |
| `BOARD_RD_LAT` | 4 | 5 | 6 | GUESS |
| `BOARD_RD_WORD` | 1 | 1 | 1 | GUESS |
| `BOARD_WR_LAT` | 4 | 5 | 5 | GUESS |
| `BOARD_PROM_EXTRA` | 5 | 7 | 8 | GUESS |
| `BOARD_IO_EXTRA` | 5 | 7 | 8 | GUESS |

Timing constants are all GUESSES ([ip15.inc:8-9](../sys/boards/ip15.inc#L8), "they only shape
the cycle counts, the PROM doesn't depend on them (it times with the 8254)"). `BOARD_IO_EXTRA`
is added to every CPU-local device read and to bus-error reads; `BOARD_PROM_EXTRA` to every PROM
word read. The fast core uses `rd_lat` and the bus's extra latency for device reads and uncached
fetches outside RAM, and `wr_lat` between stores outside RAM ([fast-core.md](fast-core.md)).

`build_cpu_r3k` ([host/b2r.asm:3043](../host/b2r.asm#L3043)) makes one block (`cpu3_t`) of
the `r3k_t`, the node, the I/D cache arrays, the L2 tag and data arrays (`node_t.l2tag`, `l2data`)
and the 64 KiB SBCC lock array ([system.md](system.md#34-building-a-cpu)); sets the core's timing
from the board (`g_board`), `istream` = 1, `fcr0` = 0x0330 (R3010A), `fpint` = 3 ("the R3010 is on
Int3 on every R3000 board"); and sets the core's `ram_size` to 0, since every R3000 board models
its L2, so that every RAM access goes through the node and the L2
([host/b2r.asm:3077](../host/b2r.asm#L3077)). The core's callbacks are the board's
`node_bus_read_t` / `node_bus_write_t` (`ps_node_bus_read_t`, taken from `g_board.ops`), which
count the calls for the performance counters (pstat) and call `node_bus_read` / `node_bus_write`.
Then `r3k_reset`, `r3k_flush_caches`, `r3k_clear_tlb`, `node_init`.

## Physical address decode

`dev_of` ([node.asm:444](../sys/node.asm#L444)) gives the number of what answers at a pa (`D_*`),
from a table with a byte for each MiB of 0x17000000-0x1fffffff (`dev_tab`) and by comparing
elsewhere. `read_word` / `write_word` ([node.asm:673](../sys/node.asm#L673),
[node.asm:693](../sys/node.asm#L693)) send memory space to the L2 and the rest to the device's
handler (`rd_tab`, `wr_tab`):

| Range | What answers | Evidence |
|---|---|---|
| 0x00000000-0x0fffffff | memory, through this CPU's L2 (`l2_read`, `l2_write`, `l2_fetch`, [l2.md](l2.md)). An L2 hit answers even above installed RAM; a miss with no RAM is a read bus error (type 0) and a dropped write. On the fast core the core reads and writes RAM itself | map: Ty; L2 behaviour inferred from ide; no-responder behaviour GUESS |
| 0x10000000-0x11ffffff | DIRECT_MEM, IRIX "32Mb of phys mem": an alias of RAM from pa 0, bypassing the L2 | address: IP5.h `DIRECT_MEM`; alias GUESS ([node.asm:21-24](../sys/node.asm#L21)); bypass inferred from ide |
| 0x12000000-0x13ffffff | VME A24, loopback through the primary IO board's mapper (`io_vme_read/write`) | map: Ty; [ioboard.md](ioboard.md) |
| 0x14000000-0x17ffffff | MP Bus device n = pa[25:22]: ID 15 = primary IO board (`io_read/write`), ID 12 = RealityEngine pipe 0 (`mpg_read/write`, absent without `-G`); any other ID is absent | map: Ty |
| 0x18000000-0x1fffffff | CPU-local, in 1 MiB units (below) | Ty |
| 0x20000000-0x3fffffff | VME A32, loopback through the primary IO board | map: Ty |
| 0xf0000000-0xffffffff | TOPMEM, "back door memory": RAM from pa 0, bypassing the L2 | address: IP5.h `TOPMEM`; mirror checked by the IP15 PROM's memory sizing (0xbfc02650); L2 bypass inferred from ide |
| anything else | absent (secondary IO board windows included) | |

### CPU-local registers (0x18000000-0x1fffffff)

`dev_tab` ([node.asm:1217-1248](../sys/node.asm#L1217)) says which device a 1 MiB unit belongs to.
Within the unit the device's handler checks the exact address; other words are "unknown".

| pa | Access | Handler | Contents |
|---|---|---|---|
| 0x18000000 | write | `lw_3way` | 3-way trigger (`THREEWAY_TADDR`); reads are unknown |
| 0x1c000000-0x1c7fffff | r/w | `lr/lw_l2data` | L2 data RAM, repeating every L2 size ([l2.md](l2.md#diagnostic-windows)) |
| 0x1c800000-0x1cffffff | r/w | `lr/lw_l2tag` | L2 tag words at 0x1c800004 + 16 n, repeating every L2 size |
| 0x1e000000-0x1effffff | r/w | `lr/lw_sbcc` | the SBCC ([sbcc.md](sbcc.md)) |
| 0x1f000000 | read | `lr_mpsr` | MPSR |
| 0x1f080000 | read | `lr_mpsr .sbe` | clear the MP Bus error interrupt (`SBE_ADDR`) |
| 0x1f100000 | read | `lr_tack` | clear timer 0 interrupt (`TIM0_ACK_ADDR`) |
| 0x1f180000 | read | `lr_tack` | clear timer 1 interrupt (`TIM1_ACK_ADDR`) |
| 0x1f200000 (byte 1) | r/w | `lr/lw_led` | LED / 3-way disable register (`LED_ADDR` 0xbf200001) |
| 0x1f400000-0x1f4000ff | r/w | unknown | a DUART2's place; no board of the IP7 family has one |
| 0x1f600000-0x1f60000f | r/w | `lr/lw_pit` | 8254 ([i8254.md](i8254.md)) |
| 0x1f800000-0x1f8000ff | r/w | `lr/lw_duart` | DUART0, even CPU of a board only ([duart.md](duart.md)) |
| 0x1fa00000-0x1fa000ff | r/w | `lr/lw_duart` | DUART1, every CPU |
| 0x1fc00000-0x1fdfffff | read | `lr_prom` | boot PROM; writes are unknown |
| 0x1fe00000 / 0x1fe00010 | r/w | `lr/lw_3way` | 3-way status registers 1 and 2 |

Addresses: IRIX 5.3's `sys/IP5.h` (lines 29-61, "IP5/7/9 CPU Board Addresses") and
Ty's notes agree on every entry above.

Anything else in the range, and every unmatched word of a 1 MiB unit, goes to `rd_unknown` /
`wr_unknown` ([node.asm:807](../sys/node.asm#L807), [node.asm:865](../sys/node.asm#L865)): reads
return 0 with `BOARD_IO_EXTRA` latency, writes are dropped, both logged when `TRACE_UNKNOWN` is
on. Unknown CPU-local addresses do not latch a bus error (absent MP Bus devices do).

## Guest-visible registers

### Boot PROM (0x1fc00000-0x1fdfffff)

Each CPU has its own PROM at this window (Ty's notes; IP5.h `EPROM_ADDR`). The emulator loads
one image (`-p`, default `roms\ip15prom.070-040x-008.bin`) and every CPU reads the same copy.
The image must be a power of two no larger than 2 MiB; it is byte-swapped to host-native words
at load ([host/b2r.asm:4395-4422](../host/b2r.asm#L4395)). `lr_prom`
([node.asm:891](../sys/node.asm#L891)) returns `prom[pa & g_prom_mask]`, so a smaller PROM is
mirrored through the window - GUESS ([node.asm:61](../sys/node.asm#L61)). Writes are logged as
unknown and dropped. On the fast core the PROM is also decoded and translated like RAM
(`r3k_fx_rom`), since it runs there after IRIX shuts down; the window is read only, so with `-M`
its reads skip the device lock ([cpu-threads.md](cpu-threads.md)).

### MPSR, MP status register (0x1f000000, read only)

Built on every read from the node's state ([node.asm:900-933](../sys/node.asm#L900)):

| Bits | Value in the model | Header / Ty |
|---|---|---|
| 31:20 | 0 | `MPSR_IP9MASK` 0x00f00088 needs 23:20 = 0 for IP9; IP13/IP15 read 0 there too (Ty) |
| 19 | BEI: 1 = no bus error pending, 0 = pending (`ISRC_BUSERR` inverted) | `IP7MPSR_BEI` 0x80000 "pending = 0" |
| 18:16 | BET: `node_t.bet`, the type of the last bus error | `IP7MPSR_BETMASK`, `IP7MPSR_BESHIFT` 16 |
| 15:8 | 0 | |
| 7 | 0 (board type bit) | `MPSR_IP7MASK` 0x88, `MPSR_IP7BRD` 0x08 |
| 6 | T1: timer 1 interrupt latched (`ISRC_TIM1`) | `MPSR_T1` "pending == 1" |
| 5 | T0: timer 0 interrupt latched (`ISRC_TIM0`) | `MPSR_T0` |
| 4 | 0: FP chip present | `MPSR_FP` "present == 0" |
| 3 | 1 (board type bit) | `MPSR_IP7BRD` |
| 2:0 | `node_t.id`, the MP Bus ID | `MPSR_IDMASK` |

The static part is `MPSR_STATIC` = 0x00000008 ([ip7family.inc:34](../sys/boards/ip7family.inc#L34)).
The decode matches exactly the word at 0x1f000000; any access width gets the whole word. IP7,
IP13 and IP15 return the same board bits (Ty: software can't tell them apart from the MPSR).
Writes are logged as unknown and ignored (Ty: "likely not writeable").

Evidence: layout known (IP5.h lines 76-122, Ty's notes "MPSR"). Checked: IRIX 5.3's
`/etc/autoconfig` (irix.sm probes `MPSR & 0x88`) picks the IP7 MP kernel, which boots on both
CPUs; `hinv` reports "2 x 40 MHz IP7" (project notes, 2026-10-26).

### Acknowledges (0x1f080000, 0x1f100000, 0x1f180000)

| pa | Read clears | Header |
|---|---|---|
| 0x1f080000 | `ISRC_BUSERR` (BEI); BET is kept | `SBE_ADDR` "Clear bus error interrupt" |
| 0x1f100000 | `ISRC_TIM0` | `TIM0_ACK_ADDR` "Clear T0 interrupt" |
| 0x1f180000 | `ISRC_TIM1` | `TIM1_ACK_ADDR` "Clear T1 interrupt" |

Any read width; the read returns 0 ("the value read is unknown") and recomputes the pins
([node.asm:917-948](../sys/node.asm#L917)). The timer 0 acknowledge also tells the 8254 that it
is the CPU's clock (`pit_t0_ack`: on host time from then, when the devices are,
[i8254.md](i8254.md)). Writes to these addresses are logged as unknown and do nothing. Known:
addresses and the clear-on-read (Ty; IRIX always reads SBE with `lw $zero`). Guesses: BET
surviving the clear (Ty's guess, `node_t.bet` comment [sys.inc:368](../sys/sys.inc#L368)); the
value read. Unknown: whether writes clear, how much of each 1 MiB unit decodes.

### LED / 3-way disable register (0x1f200001)

A byte at offset 1 of the word at 0x1f200000, i.e. data bits 23:16 (host lane 2)
([node.asm:951-980](../sys/node.asm#L951)). Bits 6:0 drive the board-edge LEDs, bit 7 the 3-way
disable (IP5.h `LED_MASK` 0x7f, `LED_3WAY` 0x80 "3 Way disable bits").

- Write: only if the store's byte enables include guest byte 1; the byte is stored in
  `node_t.led`. With `-v` (`TRACE_LED`) every write is logged as `LED cpuN = xx` - the PROM's
  progress codes.
- Read: a read of the word returns `led << 16` (read back works: Ty).
- Power-up value 0 (`node_init` zeroes the node; Ty: "likely 0x00").
- 3-way: `lw_3way` ignores the trigger while **bit 7 = 0**.

The model treats the register as **active low**: a written 0 lights an LED and a 0 in bit 7
disables 3-way. This is INFERRED ([node.asm:50-56](../sys/node.asm#L50)): the IP15 PROM's LED
routine (0xbfc00994) and ide (0xb004e70c) both write the complement of the value, and ide's 3-way
test (path 13) expects 3-way to work while 0xff is written. Ty's statement "bit 7 = 1 disables
3-way" is then software's logical value before the complement. See open questions: this
disagrees with Ty's reading of the power-up value.

### 3-way transfer (0x18000000 trigger, 0x1fe00000 / 0x1fe00010 status)

The three-way transfer moves 16-byte lines from memory (or a dirty L2) directly to the graphics
board, steered by CPU stores (US 5,261,074, in Ty's MP Bus notes; Ty's notes "3-way transfer").
IRIX GL and the X server use it to feed the RealityEngine's FIFO. On the IP7 family it lives
in the node, not the L2 model:

- `node_t.tw2` is the live state, the value THREEWAY_STAT2 reads: bit 2 start trigger, bit 1 end
  trigger, bit 0 saved A4 (IP5.h `THREEWAY_START_TRIG` 0x4, `THREEWAY_END_TRIG` 0x2,
  `THREEWAY_SAVED_A4` 0x1).
- `node_t.tw` is what THREEWAY_STAT1 reads.

**Trigger** (any store to exactly 0x18000000, [node.asm:1154](../sys/node.asm#L1154)): if LED
bit 7 is 0, nothing happens. Otherwise `tw2 = 4 | (tw2 & 1)` (start armed, A4 kept) and this CPU's
write grants are revoked (`wg_none`), so the following partial stores reach `node_bus_write`.
Every trigger is logged under `TRACE_UNKNOWN` ("rare and interesting").

**The fast core** keeps partial stores to RAM to itself unless `r3k_t.fx_partial` is set. Every
write to `tw2` is followed by `tw_fx`, which sets `fx_partial` while a transfer is armed
(`tw2 & 6`), so the special writes reach the node on both cores
([node.asm:424-434](../sys/node.asm#L424); `fast_switch` sets it from the 3-way state at the
switch).

**Special writes** ([node.asm:635-668](../sys/node.asm#L635)). While `tw2 & 6` is non-zero, a
store with byte enables other than all four (a partial-word store, SB/SH/SWL/SWR) does not reach
memory or the decode. The halfword holding the written bytes is extracted (the low halfword if
the store touches guest bytes 2-3, else the high one), then:

1. Start armed (bit 2): `tw2 = 2 | pa[4]` (end armed, A4 saved), and `mpg_3way(node, pa,
   halfword, end = 0)`.
2. End armed (bit 1): bit 1 is cleared; if pa[4] differs from the saved A4,
   `mpg_3way(node, pa, halfword, end = 1)`; if it is the same line, nothing more.

(`mpg_3way` is called through its pstat wrapper `mpg_3way_t`.) Full-word stores in between are
ordinary stores. Software repeats trigger + start for longer blocks; the saved A4 survives a new
trigger. What `mpg_3way` does with the halfword (word count, continuation bit, graphics command) and
which words it moves is a GUESS fitted to the X server and IRIS GL, described in
[re-mpg.md](re-mpg.md). The order of the special writes relative to other stores is program order:
the core calls `bus_write` at MEM for every store, in order (the WB2 model is timing only,
[l2.md](l2.md#write-buffers)), matching Ty's "the trigger reaches the decoder in order".

**Status registers** ([node.asm:1145-1187](../sys/node.asm#L1145)):

- Read 0x1fe00000 returns `tw`; read 0x1fe00010 returns `tw2` (all 32 bits as stored).
- Write 0x1fe00010: `tw2` merged with the written bytes (all bits kept); revokes grants (it may
  arm a transfer).
- Write 0x1fe00000: a two-deep shift: `tw = tw2 & 7`, then `tw2` = merged data `& 7`.

The STAT1/STAT2 behaviour is INFERRED from ide path 13 ([node.asm:1129-1138](../sys/node.asm#L1129)
and [node.asm:1141-1144](../sys/node.asm#L1141)): "Testing 2 3way state registers"
(0xb0062ec0) writes STAT2 = 7, then STAT1 = i for i = 0..7, and expects STAT2 = i and STAT1 =
the previous value; the transfer test (0xb00630d8) reads STAT2 after each step and expects
start 1 / end 0 after the trigger, start 0 / end 1 / A4 after the first partial write, end 0
after the second. Why STAT1 shifts is unknown (GUESS in the code: STAT2 is the state saved for
the OS to restore). Checked: ide path passed 26/26 (project notes, 2026-10-25); the X server and
IRIS GL draw through 3-way on the RealityEngine (2026-10-29).

Not modelled: IP5's trigger at 0x1fe00000 and MPSR bit 7 3-way status; 3-way bus errors (BET 2);
any timing of the transfer. (The IP17 has a "pseudo 3-way" of its own: [ip17.md](ip17.md).)

## Interrupts

### Sources and pins

Each node keeps its 11 local interrupt sources in `node_t.isrc`, using the bit assignment of
Ty's 2018 notes ([sys.inc:220-231](../sys/sys.inc#L220)):

| Bit | Source | Set by | Cleared by |
|---|---|---|---|
| 0x001-0x010 | SBCC levels 0-4 | `sbcc_recompute` (level outputs copied as is) | the SBCC's own state ([sbcc.md](sbcc.md)) |
| 0x020 / 0x040 / 0x080 | DUART 0 / 1 / 2 | `sys/scn2681.asm` | the DUART ([duart.md](duart.md)) |
| 0x100 | 8254 timer 0 (latched) | `pit_catchup`, OUT0 rising edge | read of 0x1f100000 |
| 0x200 | 8254 timer 1 (latched) | `pit_catchup`, OUT1 rising edge | read of 0x1f180000 |
| 0x400 | MP Bus error (latched) | `bus_error` | read of 0x1f080000 |

`node_update_pins` ([node.asm:136-169](../sys/node.asm#L136)) ORs them onto the six pins with the
`PINn_SRC` masks ([sys.inc:235-240](../sys/sys.inc#L235)) and calls `r3k_set_pins` only when the
pin word changes (`node_t.pins` starts at -1 so the first call always goes through):

| Pin | Cause bit (SGI name) | Sources |
|---|---|---|
| Int0 | IP2 (`CAUSE_IP3`) | SBCC level 0 |
| Int1 | IP3 (`CAUSE_IP4`) | SBCC level 1, DUART 0, DUART 1, DUART 2 |
| Int2 | IP4 (`CAUSE_IP5`) | SBCC level 2, timer 0 |
| Int3 | IP5 (`CAUSE_IP6`) | none from the board: the R3010's FpInt, ORed in by the core (`fpint` = 3) |
| Int4 | IP6 (`CAUSE_IP7`) | SBCC level 3, timer 1 |
| Int5 | IP7 (`CAUSE_IP8`) | SBCC level 4, MP Bus error |

This is exactly the pre-IP17 table in Ty's notes ("CPU interrupt wiring", from their 2018 notes,
"working ground truth, not verified schematics"). Two independent sources agree with it: the
clover2.h level bit names `SBCC_LEVELBIT3/4/5/7/8` (levels 0-4 reach Cause IP3, 4, 5, 7, 8,
skipping the FPU's IP6), and IP5.h `CAUSE_BERRINTR` = `CAUSE_IP8` (bus error on Int5). The CpCond
pins are always driven 0: whether the WB2 empty flag reaches CpCond0 is unknown
([node.asm:166](../sys/node.asm#L166)).

`node_update_pins` runs after every change of a source made inside a callback (acknowledges, bus
errors, SBCC, PIT and DUART accesses) and from `node_tick` once per round, which is how the
time-driven sources (timers, DUART transmit/receive) reach the pins: with up to one quantum of
latency ([sys.inc:49-56](../sys/sys.inc#L49)): 4000 cycles, or 64 µs of the CPU's clock where that
is more and the CPU runs alone ([system.md](system.md) 3.5).

With a thread per CPU (`-M`, `g_mt`) only the CPU's own thread may call `r3k_set_pins`: it
writes Cause, which the core writes too. From any other thread (the system thread's ticks,
another CPU's SBCC message, the IO board) `node_update_pins` stores the pins, sets
`node_t.pins_dirty` and signals the CPU thread's event (`node_t.event`); the CPU thread gives them
to the core with `mt_pins` before its next quantum ([node.asm:136-200](../sys/node.asm#L136),
[cpu-threads.md](cpu-threads.md)).

### MP Bus errors

An access nobody answers does not take a bus error exception: the read completes (returning 0
here) and the board latches an MP Bus error, BEI pending and the type in BET
([node.asm:814-826](../sys/node.asm#L814)). `bus_error` ([node.asm:837](../sys/node.asm#L837))
sets `node_t.bet`, sets `ISRC_BUSERR` (Int5), tells the IO board's MPBERR capture (`io_berr`,
[ioboard.md](ioboard.md)) and recomputes the pins.

| Access | BET | Evidence |
|---|---|---|
| read of an absent MP Bus device, VME window or other absent range | 5 IOEACK | inferred from the IP15 PROM's `badaddr()` (0xbfc03380): it clears BEI, probes, and calls the address bad only if BEI is pending with BET 5 |
| write to one | 4 IOWACK | GUESS (the write's counterpart) |
| read of memory space with no RAM (an L2 miss above installed RAM, DIRECT_MEM / TOPMEM beyond RAM) | 0 NBREAD | GUESS |
| write to it | nothing latched, dropped | GUESS |

Other modules latch errors through `node_bus_error(node, type, pa)`
([node.asm:831](../sys/node.asm#L831)): the IO board when no VME card answers, the MPG. The read
handler convention allows a handler to return `0xffffffff` in the latency half for a bus error,
which `node_bus_read` turns into a negative return (IBE/DBE in the core); no handler currently
returns it, so the core never sees a bus error exception from the board.

## Emulator interface

### Exported functions ([sys.inc:531-540](../sys/sys.inc#L531))

| Function | Contract |
|---|---|
| `int node_bus_read(node_t *, u32 pa, u32 nwords, u32 *dst)` | The core's `bus_read`. Reads `nwords` words word by word through the decode; returns the largest extra latency any word asked for, or -1 for a bus error. Fast path ([node.asm:512-587](../sys/node.asm#L512)): a 4-word, 16-byte-aligned read below 0x10000000 asks the L2 once (`l2_read` for data, `l2_fetch` when `r3k_t.bus_ifetch` is set) and returns 0 extra cycles. A single word, most of what a PROM reads, has a short way too. Increments `node_t.q_rd`. |
| `int node_bus_write(node_t *, u32 pa, u32 data, u32 be, u64 cycle)` | The core's `bus_write`. Stores `cycle` (the bus completion cycle) in `node_t.wcycle` for write handlers, diverts 3-way special writes, else `write_word`. Counts `q_wr` unless the store is "silent" (a RAM store of what the word already holds, looked up with `l2_peek`; skipped once the quantum already has a counted write). Returns 0. |
| `node_bus_read_t`, `node_bus_write_t` | The two above as the cores' callbacks: each call counted, and one in `PS_CALLS` (257) timed, for the performance counters ([node.asm:595-606](../sys/node.asm#L595)). With `-M`, sys/mt.asm's wrappers take the device lock around them. |
| `void node_init(node_t *, u32 id, r3k_t *)` | The node must be zeroed and its `l2tag`, `l2data`, `sbcc.locks` set. Sets `cpu`, `id`, `pins` = -1; `pit_init`, `sbcc_init`, `l2_init`; `duart_init` for DUART0 (even id only) and DUART1; first pin update. |
| `void node_tick(node_t *)` | Called by the host after every round: `pit_tick`, `duart_tick` for each present DUART, `node_update_pins`. |
| `void node_update_pins(node_t *)` | Fold `isrc` onto the pins (above). Callable from bus callbacks. |
| `void mt_pins(node_t *)` | With `-M`, on the CPU's own thread: give the core the pins another thread posted. |
| `void node_bus_error(node_t *, u32 type, u32 pa)` | Latch an MP Bus error of that type. |
| `u64 node_now(node_t *)` | The CPU's current cycle (valid inside a callback and between runs). |
| `void node_log_access(node_t *, u32 kind, u32 pa, u32 data)` | One line of the access log (below). `kind`: bit 0 write, bit 1 a modelled device, bits 11:8 byte enables. |
| `void node_log_finish()` | Print a pending repeat count at the end of a run. |

Internal handler convention ([node.asm:68-74](../sys/node.asm#L68)): a read handler returns the
value in eax and extra latency in rax[63:32] (0xffffffff = bus error); a write handler gets
`(node, pa, data, be)` with `pa` word aligned and `data`/`be` in host lanes (r3k.inc section 2).

Write grants (the accurate core only): after `write_word` merges a CPU store into an L2 line that
is now M, `wg_offer` ([node.asm:730](../sys/node.asm#L730)) hands that line to the core with
`r3k_wgrant`, unless a 3-way transfer is armed or the line holds the `-w` watched word, and notes
its pa in `node_t.wg_pa`. `wg_none` revokes the CPU's grants (3-way trigger, status writes,
tag-window writes): the ones noted, one by one, or all of them when more than `WG_LIST` (32) were
made. The rules are in [l2.md](l2.md#write-grants).

### Shared state

`g_node[MAX_CPUS]` (node pointers, the first `g_ncpus` used, by the SBCC and L2 to reach other
CPUs), `g_ram`, `g_ram_size`, `g_prom`, `g_prom_mask`, `g_trace`, `g_quit`, `g_watch`, and the
system-wide flags `g_fx_ctx` (the fast core's decoded pages, once it runs), `g_mt` (`-M`),
`g_dev_host` / `g_dev_now` (the device clock, [system.md](system.md) 4.1): held by
[sys/machine.asm:108-143](../sys/machine.asm#L108). `node_t`
([sys.inc:363-412](../sys/sys.inc#L363)) holds: `cpu`, `id`, `isrc`, `pins`, `bet`, `led`, `tw`,
`tw2`; for `-M` the CPU thread's id (`tid`), `pins_dirty` and its `event`; the L2 array pointers,
`wcycle`; the idle detector's counters and lines `q_wr`, `q_rd`, `snooped`, `snoop_pa`, `rd_ring`,
`rd_bad`, `iw` (`sys/idle.asm`, [system.md](system.md) section 7); the grant list `wg_n` / `wg_pa`;
and embedded `pit_t`, three `duart_t` and an `sbcc_t`.

Threading: on one host thread the CPUs run one after another in quanta, so a callback may touch
another CPU's node (SBCC lock copies, L2 snoops, inter-CPU interrupts) without locking; the other
CPU sees the change when it next runs. With a thread per CPU a callback holds the device lock, but for
the PROM's reads, the SBCC's locks and the stores for the graphics, and pins cross threads as above
([cpu-threads.md](cpu-threads.md) "What the CPUs share, and what guards it").

### Host-visible

- `-t` sets `TRACE_DEV | TRACE_SBCC`: every modelled device access is logged.
- `-v` sets `TRACE_LED`.
- `-q` clears `TRACE_UNKNOWN` (on by default).
- `-w HEX` sets `g_watch`: every bus write to that word is logged, never silenced, and its line is
  never granted. Stores to RAM reach the node only on the accurate core: on the fast core (the
  default once the kernel runs) only `-a` makes `-w` see RAM.
- Log format ([node.asm:275-278](../sys/node.asm#L275)): `?cpu0 R 17fffff0 = 00000000  pc
  bfc00c30  @123456` (`?` = unknown hardware, a space = device trace; `be` follows the data for
  writes; `pc` is the instruction in MEM, `@` the CPU cycle). Identical consecutive lines are
  counted ("repeated n more times"). After 100000 lines (`UNK_LOG_LIMIT`) the log goes quiet,
  except for the watched word.

## Open questions

1. **LED polarity vs power-up value.** Ty: power-up is likely 0x00 = "all LEDs off, 3-way
   enabled", and 1 = LED on. The model is active low (inferred from the PROM, ide and path 13),
   and also powers up at 0: under its own polarity that means all LEDs lit and 3-way
   **disabled** until software writes bit 7 = 1. Both can't hold. Needs Ty.
2. **Partial writes to devices while 3-way is armed.** The special-write diversion happens before
   the decode, so any partial-word store while armed (a DUART byte write, for example) is turned
   into a 3-way transfer and never reaches the device. Whether the hardware restricts special
   writes to memory addresses is unknown.
3. **The LED register doesn't gate the special writes**, only the trigger. Unknown on hardware.
4. **No bus error exceptions.** The `BERR` return path exists but nothing uses it; every
   unanswered access is a latched interrupt. Fine for `badaddr()`, but whether any access should
   raise DBE/IBE on the real board is unknown.
5. **BET values 0 (read of absent memory) and 4 (write to an absent device) are GUESSES**; a
   second error overwriting BET while BEI is pending is unknown (the model overwrites).
6. **The MPSR doesn't catch up the 8254**: T0/T1 in the MPSR show what the last PIT access or
   round tick latched, up to one quantum late.
7. **DIRECT_MEM as an alias of RAM from pa 0** is a GUESS that fits the PROM's early stack and
   ide; Ty has never seen it used outside diagnostics. IP9's on-board-RAM reading is the
   alternative (Ty's notes).
8. **PROM mirroring** and the decode width of every CPU-local register (only exact words are
   decoded) are GUESSES; Ty's notes list "how much of the 0x1f200000 page it decodes" as unknown.
9. **One PROM image shared by all CPUs**: on hardware each CPU has its own chip (with the same
   contents in practice); harmless unless a board ever carried different PROMs.
10. Not modelled: IP5 and IP9 (MPSR layouts, lanes, DUART2, IP5's instruction read buffer
    windows and tag window at 0x1f400000; the IP17 is [ip17.md](ip17.md)), MP Bus device IDs 0-7
    (the CPUs' own MMIO windows, contents unknown), the secondary IO board.

## Sources

- [sys/node.asm](../sys/node.asm): the node, the decode and every CPU-local register not
  listed elsewhere.
- [sys/sys.inc](../sys/sys.inc): configuration, `node_t`, interrupt source bits, pin wiring,
  trace flags, module interfaces.
- [sys/boards/ip7family.inc](../sys/boards/ip7family.inc): what IP7, IP13 and IP15 share (MPSR
  constants, SBCC lanes, L2 windows, 3-way addresses).
- [sys/boards/ip7.inc](../sys/boards/ip7.inc), [ip13.inc](../sys/boards/ip13.inc),
  [ip15.inc](../sys/boards/ip15.inc): clock, cache sizes, CPU count, timing per board.
- [host/b2r.asm](../host/b2r.asm) `build_cpu`, `fast_switch`: how a CPU and its node are
  built, and the switch to the fast core.
- [sys/mt.asm](../sys/mt.asm): the device lock and the CPU threads (`-M`).
- IRIX 5.3's `sys/IP5.h` (board addresses, MPSR, LED, 3-way), `clover2.h`.
- Related: [system.md](system.md) (host program, run loop, whole-machine address map),
  [r3k.md](r3k.md) (the core and its bus contract), [fast-core.md](fast-core.md),
  [l2.md](l2.md) (the L2 and its windows), [sbcc.md](sbcc.md), [i8254.md](i8254.md),
  [duart.md](duart.md), [ioboard.md](ioboard.md), [re-mpg.md](re-mpg.md) (where 3-way transfers
  go), [cpu-threads.md](cpu-threads.md).
