# RealityEngine MPG and pipe front end

The MPG is the RealityEngine's MP Bus interface. [sys/mpg.asm](../sys/mpg.asm) models what the
CPUs see of it: its registers, the command FIFO, 3-way transfers, IDMA, ODMA and the GEF interrupt,
the retrace interrupt, the VC bus to the DG2, JTAG and the two EEPROMs.
[gfx/pipe.asm](../gfx/pipe.asm) takes the FIFO stores the MPG accepts and passes them to the
translated CP and GEs (venice JIT) or to venice HLE ([re-hle.md](re-hle.md)), then routes the GEs'
output. Both graphics modes share everything on this page above `pipe_fifo`. A machine with two
pipes has two of everything here ([re-pipes.md](re-pipes.md)). The Onyx's RealityEngine2 has an F
chip and an FCG in the MPG's place: [sys/fcg.asm](../sys/fcg.asm), [ip19.md](ip19.md) "The graphics
adapter"; the VC bus, JTAG, the EEPROMs and the output DMA's packing are this module's on both.

## Status

As of 2026-12-30:

- **Works:** everything that the PROM, IRIX's kernel and `gfxinit`, the X server and the GL
  libraries need of the board, on the Power Series with IRIX 5.3 and on the IRIS Crimson with 6.2
  (whose RMP sends pseudo 3-way lines: [IP17: pseudo 3-way](#ip17-pseudo-3-way)); and the VC bus,
  JTAG, the EEPROMs and the output DMA of the Onyx's RealityEngine2. GL picking gets its hit count
  through the ODMA save registers, `G_ODMA_COUNT_SAVE` (chess, live, 2026-11-13,
  [re-pick.md](re-pick.md)).
- **The RE ide diagnostics** pass in part ([Evidence](#evidence)): PIO_regs, PIO_PIO, PB_PIO,
  PB_dram_PIO, ODMA, ODMA_swap, IDMA_PIO, CP2_func and MPG1_func among them; the JTAG and scan
  tests, GEF_ODMA, the FIFO-mark interrupts, IDMA interrupt timing and the i860 FSR flag tests
  don't.
- **Not modelled:** FIFO depth, watermarks and backpressure; VIDEO1; MPG-side 0x32-0x3f,
  `MPG_VCBUS_PUSH` (0x4a), `GEF_OUTCTL` (0x72); the GE and TB JTAG chains, and the RM chains but for
  their type bits; stopping an IDMA; any MPG timing. `GEF_ENDPKT` (0x74) hands the GEs' output bus
  on ([re-gef.md](re-gef.md#the-output-bus-in-the-models)).
- **Names:** the host's registers are `venice_mpg.h`'s (IRIX 5.3); the GE's MPG-side registers are
  SGI's from IRIX 6.0's `ge_g.h`, `ge_mpg.h` and `ge_gef.h` (CONFIRMED), some with the diagnostics'
  names in brackets; the CP commands' SGI names are INFERRED ([Command FIFO](#command-fifo)).
- **Threads:** by default (`-H` with `-G`) the pipe behind the FIFO runs on a host thread of its
  own, the GEs on threads of theirs ([Threads](#exports-and-contracts)).
- **The DG2 EEPROM** holds 1280x1024_60 as IRIX's installer writes it, unless an option names
  another format or size: [The DG2 EEPROM](#the-dg2-eeprom).

## Role

**Real hardware.** On the MP Bus RealityEngine the MPG is the chip that connects the system bus to
the graphics pipe ("RE (MP bus): GE8 board, MPG chip (system bus interface), CP at 75 MHz, 8 GEs";
Ty's notes). Ty describes the flow like this: the MPG queues command and data words in its FIFO and
feeds them to the CP. Ty also says "knows nothing physical about the MPG (has a board, can't probe
it)". Everything below therefore comes from software: IRIX headers, the IP15 PROM, the IRIX kernel's
`venice.a`, `gfxinit`, the RE ide diagnostics, the X server and libGL, plus what makes them work.
The RE2 (Everest) has an F chip and an FCG in the MPG's place (`venice_fcg.h`): [ip19.md](ip19.md)
"The graphics adapter".

**Emulator.** `mpg.asm` exists only when the host loads a GE8 EEPROM image (`-G GE8prom.u`). Without
one, slot 12 is empty and the PROM's `badaddr` probe of 0xb7000000 takes an MP Bus error
([sys/mpg.asm:12](../sys/mpg.asm#L12)). The emulator models:

- the registers the PROM, kernel, `gfxinit` and ide read and write;
- the command FIFO, which never fills: `FIFO_COUNT` reads 0, and each store is either run through
  the pipe at once or queued on the pipe thread's ring ([Behind the
  FIFO](#behind-the-fifo-gfxpipeasm));
- 3-way transfers and IDMA, both feeding FIFO data words;
- ODMA and the GEF interrupt, driven by the GE's MPG-side stores;
- the VIDEO0 retrace interrupt;
- VC bus access to the DG2;
- JTAG for the DG chain, and the RM chains' type bits;
- the GE8 and DG2 EEPROMs.

Nothing is cycle-timed. Every transfer completes inside the store that starts it: a 3-way
transfer's or an IDMA's words are read from memory there and handed to `pipe_fifo`, which runs
them or, on the pipe thread, queues them.

## Guest-visible interface

### Address window

Pipe 0 is MP Bus device 12 at pa 0x17000000 (Ty, "confirmed", Ty's notes), pipe 1 device 13 at
0x17400000 (CONFIRMED in IRIX's `venice_edtinit`, [re-pipes.md](re-pipes.md#the-machine)). A slot is
4 MiB (`PA_MPDEV_SIZE`), and [sys/node.asm:1198](../sys/node.asm#L1198) /
[:1200](../sys/node.asm#L1200) send every read and write in the two to `mpg_read_t` / `mpg_write_t`,
which count them for pstat (and time a sample) and call `mpg_read` / `mpg_write`. Those find the
pipe by pa bit 22. Within a slot:

| Offset | What | Model |
|---|---|---|
| 0x0000-0x1fff | registers (`venice_mpg.h` byte offsets) | see the register map |
| 0x2000-0x3fff | the command FIFO | [`mpg_write` .fifo](../sys/mpg.asm#L3295) -> `pipe_fifo` |
| 0x4000-0x3fffff | nothing known | writes ignored (logged as unknown with `TRACE_UNKNOWN`), reads 0 |

The kernel maps these pages into a graphics process at user VA 0x2000 (`VENICE_BASE_ADDR`): the
3-way area (8 KiB), the user FIFO at 0x4000, the privileged FIFO at 0x5000, the MPG registers at
0x6000, and return data (`rdata`, kernel RAM pages filled by ODMA) at 0x7000. The sizes and
addresses are in `venice_mpg.h`. The page-by-page fault mapping comes from Ty's reading of
`VenMapGfx` in unix.IP5.5.3 (Ty's notes): V+0x1000 is the 3-way trigger page, V+0x2000 is
MPG+0x2000, and V+0x3000 (priv FIFO) and V+0x4000 (MPG registers) are mapped for the superuser only.

Reads return a 32-bit value with latency `g_io_lat`, the board's `BOARD_IO_EXTRA`
([sys/mpg.asm:363-364](../sys/mpg.asm#L363), the CPU-local device latency; no source gives the
MPG's own read latency). Reads match exact word
offsets. Writes to known registers merge the store's byte enables (`r3k_be_mask`), then the writable
mask. FIFO stores pass the whole 32-bit data word on; their byte enables are only recorded in the
trace.

An absent board (no `-G`, or pipe 1's without `--pipes 2`) answers reads with a bus error,
IOEACK (5), and writes with IOWACK (4), like `rd_absent` / `wr_absent` in `node.asm`
([sys/mpg.asm:3223](../sys/mpg.asm#L3223), [:3446](../sys/mpg.asm#L3446)).

### Register map

The offsets and names are from `venice_mpg.h`. The writable mask, reset value and reset mask come
from the RE diagnostics' `MPGRegs` table in `ide.diags.IP5.RE` (36-byte entries {name, word offset,
width, writable mask, reset value, reset mask, testable, ...}; Ty's notes), copied into `regtab`
([sys/mpg.asm:467](../sys/mpg.asm#L467)). A write keeps `value & writable mask`, and a read returns
it. RESET sets each register to `(value & ~reset mask) | (reset value & reset mask)`. The VC
address, data and trigger registers are not in the diags' reset check, so their reset mask is 0
here.

| Offset | venice_mpg.h name | Writable / reset mask | Model |
|---|---|---|---|
| 0x000 | `MPG_BOARD_ID` | read only | reads 0x000740ee (`MPG_BOARD_ID_VALUE`). The IP15 PROM's `ioprom_copy_gfx_eeprom` takes bits 31:8 as the EEPROM window's byte offset (0x740) and the low byte 0xee as "MPG-style EEPROM access" ([:28](../sys/mpg.asm#L28)). The kernel's `venice_edtinit` and `gfx.sm` need the low byte 0xee (Ty's notes). |
| 0x004 | `MPG_ID` | read only | reads 1. `venice_mpg.h` gives 1 only `#ifdef MPG1_B`, otherwise 0. |
| 0x008 | `MPG_RESET` | 0x1 / 0 | Keeps its own value. A write with bit 0 set is the reset: see [RESET](#reset). |
| 0x00c | `MPG_SLAVE_LE` | 0x1 / 0x1 | storage |
| 0x010 | `MPG_KERNEL_LE` | 0x1 / 0x1 | storage ("scatter-gather endian") |
| 0x018 | `MPG_VCREAD_DATA` | all / all | the VC bus word fetched by the last VCREAD_TRIGGER (the diags test 8 bits) |
| 0x01c | `MPG_VCREAD_STATUS` | read only | `2 \| READ_VALID`: FIFO_NOTFULL (bit 1) always; READ_VALID (bit 0) from a trigger until the next VCREAD_ADDR write or RESET. The ADDR write clearing it is INFERRED from the RE ide's VC read (ide.diags.IP5.RE 0x496160: write ADDR, wait for READ_VALID clear, trigger, wait for it set, read DATA) |
| 0x100 | `MPG_IDMA_CNTL` | 0xfff / 0xc00 | storage: CP command 7:0, PASSTHRU 10, UNSTOPPABLE 11. p.hi 0xFE clears bit 10 and p.hi 0xFD clears bit 11 ([IDMA](#idma-input-dma)) |
| 0x104 | `MPG_IDMA_SEQID` | 0xffff / 0xffff | counts IDMA transfers (GUESS) |
| 0x200 | `MPG_ODMA_COUNT` | all / all | ODMA word count 22:0, overrun interrupt enable bit 23 (`venice_mpg.h`). The GE also writes it (MPG-side register 0x63, `G_ODMA_COUNT`). This is what the ping reads back. |
| 0x300 | `MPG_VIDEO0_INTR` | 0x1fff / 0x1000 | interrupt config; raised at the vertical retrace ([Retrace](#vertical-retrace)) |
| 0x304 | `MPG_VIDEO1_INTR` | 0x1fff / 0x1000 | stored only here, though IRIX's driver enables it beside the first (`venice_mpg.h`: "due to MPG design oversights ... should not be used") |
| 0x308 / 0x30c / 0x310 | `MPG_FIFO_HIGH/LOW/OVERFLOW_INTR` | 0x1fff / 0x1000 | stored only: the FIFO never fills |
| 0x31c | `MPG_GEF_INTR_CLEAR` | 0x1 / 0x1 | the host has taken the GEF message ([ODMA and the GEF interrupt](#odma-and-the-gef-interrupt)) |
| 0x320 | `MPG_ODMA_INTR` | 0x1fff / 0x1000 | config of the ODMA overrun interrupt |
| 0x500 / 0x504 | `MPG_FIFO_HIGH/LOW_MARK` | 0xff / 0xff | storage |
| 0x508 / 0x50c | `MPG_FIFO_READ/WRITE_PTR` | 0xff / 0xff | storage |
| 0x510 | `MPG_FIFO_COUNT` | 0xff / 0xff | storage: reads 0 unless a diagnostic wrote it. The pipe drains every word as it arrives ([:66](../sys/mpg.asm#L66)). |
| 0x600 | `MPG_3WAY_COUNT` | 0x3f / 0x3f | the words a 3-way transfer still has to bring. `venice_mpg.h` has "3way count for cxt switch": the kernel reads it as it takes the pipe from a process and writes it back with the pipe, so that a transfer stopped halfway can go on (INFERRED) |
| 0x700 | `MPG_VCWRITE_ADDR` | 0xffff / 0 | VC bus write address |
| 0x704 / 0x708 | `MPG_VCWRITE_DATA` / `_FIFO` | all / 0 | Either one writes its data to the VC address ([VC bus](#vc-bus-and-the-dg2)). |
| 0x720 / 0x724 | `MPG_VCREAD_ADDR` / `_TRIGGER` | 0xffff, 0x1 / 0 | A trigger write (any value) reads the VC address into 0x018 and sets READ_VALID; an ADDR write clears it (above). |
| 0x740 / 0x744 | `MPG_UBUS_ADDR0` / `ADDR1` | 0xff / 0xff | GE8 EEPROM byte address bits 7:0 / 15:8 |
| 0x748 | `MPG_UBUS_ADDR2` (= `UBUS_CNTL`) | 0xff / 0xff | EEPROM address bits 17:16 (`MPG_ADDR2_EEPROM_MASK` 0x03), JTAG chain select, `JTAG_SHIFT1` 0x80 |
| 0x74c | `MPG_UBUS_EEPROM_DATA` | read | the GE8 EEPROM byte at `ADDR2[1:0]:ADDR1:ADDR0` in bits 7:0 ([:3177](../sys/mpg.asm#L3177)) |
| 0x750 | `MPG_UBUS_JTAG_DATA` | 0xff / 0xff | JTAG shift data ([JTAG](#jtag)) |
| 0x754 | `MPG_UBUS_JTAG_TMS` | 0xff / 0xff | JTAG TMS path |
| 0x758 | `MPG_UBUS_STATUS` | read only | reads 0x87: bit 7 `JTAG_READY` (the kernel polls it with no timeout), bits 2:0 `BD_ID` = 7 = 8 GEs |
| 0x800 | `MPG_VER_RET_SEQ_BUF` | 0x1fff / 0xff | retrace sequence id; the GE writes it through its MPG-side register 0x10, `G_VER_RET_SEQ`, all 32 bits (below) |

Every other offset below 0x2000 is plain storage (byte-enable merged), logged as unknown
([:3390](../sys/mpg.asm#L3390)).

`venice_mpg.h` also defines `MPG_GEF_CNTL_ADDR` as `MPG_UBUS_ADDR0` (0x740). The PROM's init writes
0x740 = 4 and then pulses RESET (Ty's notes). The model treats 0x740 only as an EEPROM address byte.

**UBUS_STATUS bits** (`venice_mpg.h`): `BD_ID` 2:0 (GE count jumpers: 7 = 8 GEs, 6 = 4, 5 = 2, 1 =
1), `GPI_CABLE_ID` 3, `JTAG_GE_TMS` 4, `JTAG_TB_TMS` 5, `JTAG_TDO` 6, `JTAG_READY` 7. The model
reports 8 GEs because the X server's `cp.u` can only deal images and copies out to 6, 8 or 12 GEs.
With 1 GE the root weave came out as garbage ([sys/mpg.asm:41](../sys/mpg.asm#L41)). `gfx/gfx.inc`'s
`GE_GE8` = 8 matches. The Onyx's board says its 12 in a register of its own, the FCG's 0xa818
([ip19.md](ip19.md)).

### Interrupt configuration registers

All the CPU-side interrupt configs (0x300-0x310, 0x320) and the GE's `MPG_GEF_INTR` (MPG-side
0x50) use one layout. It is known from
`venice_mpg.h` `MPG_INTR_CONFIG`:

| Bits | Field |
|---|---|
| 7:0 | vector: the status byte sent with the interrupt |
| 11:8 | destination CPU |
| 12 | enable |

RESET clears the enable bit (reset mask 0x1000). To send, the model calls `sbcc_send(source id =
vector >> 4, cpu = dst, status = vector)` ([sys/sbcc.asm:177](../sys/sbcc.asm#L177)): a Sync Bus
interrupt message to one CPU, dropped if that CPU doesn't exist. Using the vector's high nibble as
the source id is what IRIX expects. `VENICE_INTR_VECTOR(NUM, PIPE)` in `venice.h` is `NUM + 9` for
pipe 0 (`NUM + 4` for pipe 1), and the vector byte is that id `<< 4 | sub`. So for pipe 0:

| Source | SBCC id | Vector byte (`venice.h`) | SBCC level (kernel `setmpvector`, Ty's notes) | Modelled |
|---|---|---|---|---|
| FIFO hi / lo / over | 9 | 0x90 / 0x91 / 0x92 | 3 | no (the FIFO never fills) |
| IDMA | 10 | 0xA0 | 3 | yes, at the config store |
| ODMA | 11 | 0xB0 | 3 | overrun only |
| video / alt video | 12 | 0xC1 / 0xC0 | 3 | VIDEO0 at 60 Hz |
| GEF | 13 | 0xD0 | 4 | yes (GE register 0x50, `MPG_GEF_INTR`) |

Pipe 1's sources are the same at ids 4 to 8, in the same order (CONFIRMED in 5.3's
`venice_edtinit`), which are also CPUs 4 to 7's, so a machine with two pipes has at most 4 CPUs
([re-pipes.md](re-pipes.md#the-machine)).

The kernel never writes an MPG acknowledge from its handlers (Ty's notes). The only handshake is
GEF_INTR_CLEAR.

### Command FIFO

A store to MPG + 0x2000 + offset is a FIFO entry. Its tag (command) is `(offset >> 3) & 0x3ff`. Data
words go to offset 0 (tag 0). Address bits 2:0 are ignored ([sys/mpg.asm:47](../sys/mpg.asm#L47),
[gfx/pipe.asm:6](../gfx/pipe.asm#L6); kernel layout from Ty's notes: offset bit 12 privileged, bit
11 hi, bits 10:3 command). The four regions, in cpdisasm's names:

| Tag | Region | Store address | Who uses it |
|---|---|---|---|
| 0x000-0x0ff | u.lo | MPG+0x2000-0x27ff | GL / X commands (libGLcore's FIFO offsets match the 6.2 `cp.u` user-lo names; Ty's notes) |
| 0x100-0x1ff | u.hi | MPG+0x2800-0x2fff | X server commands (u.hi 7c, 83, 89, 8b, C2, ff ...) |
| 0x200-0x2ff | p.lo | MPG+0x3000-0x37ff | privileged |
| 0x300-0x3ff | p.hi | MPG+0x3800-0x3fff | kernel, PROM, `gfxinit`, diagnostics |

A command with N words is one store to `cmd * 8` (its own data word) followed by N-1 stores to
offset 0. A command without data still writes one word. User space uses only `sw` / `swc1` and never
reads the MPG for flow control (libGL reading, Ty's notes).

The p.hi commands seen so far are listed below. The meanings and the names in them come from Ty's
6.2 TYHACKS, the kernel, `gfxinit` and GE8prom; all are in Ty's notes. SGI's names for `cp.u`'s
commands (RE2's `gl/fcg_xcpcmds.h`, reached through RE2's numbering: INFERRED; the microcode
report's Appendix A, `build/re/ucode_versions/REPORT.md`, not in git) are in the last column; the
textport image's own commands (06, 07) are RE2's 0x306 and 0x307, `cp_tport_init` and
`cp_tport_char`, and F7 is 0x3F7, `cp_loaducode`. Only F7, FF, FE and FD involve the MPG or the pipe
front end; the CP microcode handles everything else.

| p.hi | Meaning | Handled by | SGI's name (`cp.u`) |
|---|---|---|---|
| 01 | CP_INIT: data = GE count - 1, then RM count - 1 | CP | `cp_init_cp` |
| 02 | GE_INIT: GE count, RM count | CP -> GE | `cp_init_ge` |
| 03 | GE_BOOTSTRAP: broadcast flag, then the bootstrap words | CP -> GE packet buffer | `cp_ge_bootstrap` |
| 04 | GE_GOTO: entry address | CP -> GE | `cp_ge_goto` |
| 05 | GE load: GE byte address, count, byte-swapped words, 0xDEADBEEF padding | CP -> GE | `cp_ge_load` |
| 06 / 07 | textport setup / one character (the textport image's) | CP -> GE | |
| 08 | ping: data = ~ODMA_COUNT; the GE echoes it to ODMA_COUNT | CP -> GE -> MPG | `cp_checkpipesync` |
| 0B / 0C / 0D | kmap (carries the GEF vector) / rmap / kpcx | CP -> GE | `cp_kcomm_setup` / `cp_rdata_setup` / `cp_klight_setup` |
| 0E / 1A | light / heavy context | CP -> GE | `cp_light_setup` / `cp_store_context` |
| F7 | CP ucode load: CP word address, word count, raw words | `gfx/pipe.asm` directly | |
| FC | feeds an interrupted stream more data (word 1, then 31 fillers) | CP | |
| FD | `cp_pc` / RESUME (Ty's notes); the model also clears IDMA UNSTOPPABLE | MPG, then CP | `cp_soft_end_activate` |
| FE | the model clears IDMA PASSTHRU | MPG, then CP | `cp_soft_end_fifo` |
| FF | IDMA vector list | MPG only | |

### 3-way transfers

A 3-way transfer is the CPU-to-graphics path of US patent 5,261,074 (Ty's notes). On IP7-class
boards the trigger is `sw $zero` to pa 0x18000000 (`THREEWAY_TADDR`). It makes the next two
partial-word writes special: they do not modify the L2 or memory, and they move 16-byte lines to the
graphics board.

- The first special write is the *start*. Its low bytes carry the word count and the graphics
  command, and its address bit A4 is saved as the tag.
- The second is the *end*. It transfers only if its A4 differs from the tag.
- Status: `THREEWAY_STAT1` / `STAT2` at pa 0x1fe00000 / 0x1fe00010, bits 2 start trigger, 1 end
  trigger, 0 saved A4.

The CPU side is in `sys/node.asm` (see [l2.md](l2.md) / [cpu-board.md](cpu-board.md)).
[`lw_3way`](../sys/node.asm#L1154) arms the state unless LED bit 7 is 0 (3-way disabled; the LED
register is active low). [`node_bus_write`](../sys/node.asm#L607) sends full-word writes to memory
as usual. A partial write while armed:

1. Takes the halfword from the store's host lanes.
2. If start-trigger is set, it is the start: it sets end-trigger, saves A4 and calls `mpg_3way(pa,
   halfword, end = 0)`.
3. Otherwise it is the end: it clears end-trigger and calls `mpg_3way(..., end = 1)`, but only when
   its A4 differs from the saved tag.

Neither special write reaches memory.

[`mpg_3way`](../sys/mpg.asm#L2111) decides which words to take. **GUESS**, fitted to the X server's
`venSeqData3/4/26_ip7` (re.so) and IRIS GL's vertex and matrix blocks:

- **The halfword.** `(command << 8) | (bit 7: continuation) | (bit 6: the pipe) | (bits 5:0: word
  count - 1)`. A start that is not a continuation begins a block: `tw_left` = count, `tw_cmd` = the
  high byte. The pipe's bit, 1 for pipe 1, is in every special write's halfword: the two boards
  share the one trigger. CONFIRMED in IRIX's code, where the X server's `re.so` ORs 0x40 into the
  starts, continuations and ends it makes for board 1, and libgl and libGLcore do the same
  (libGLcore's `gl_3waymask`); and `MPG_3WAY_COUNT` is 6 bits wide.
- **Lines.** Each special write moves its 16-byte line, as the patent has the L2 do. The block's
  first start moves from its own word to the end of its line. Every later special write (an end, or
  a continuation start) moves the whole line. Words past the block's count are dropped.
- **The command byte.** A nonzero high byte makes the block's first word that user-lo command's own
  word (FIFO offset `command * 8`). The remaining words are data (offset 0). IRIS GL sends 0x0a01
  (command 0x0a, 2 words), 0x0f02 (0x0f, 3 words) and 0x6b0f (0x6b, a 4x4 matrix). The X server
  always uses high byte 0 and sends its command first as an ordinary FIFO store.
- **Memory.** Words are read from RAM after `l2_dma(line, 0)`, which writes back a dirty L2 line
  ("from memory or whichever L2 holds it dirty"). A line outside RAM moves nothing.
- **Logging.** Each high byte is logged once ("mpg: 3-way transfer, halfword ...").
- **With a thread per CPU** (2026-12-18) the CPU's own thread keeps the trigger's state and gathers
  the words, by the same rule (`mpg_gather_3way`, `sys/mt.asm` `mt_bus_write`), and gives them to the
  pipe together with its other stores ([cpu-threads.md](cpu-threads.md) "The graphics' stores").

The X server writes the start at the block's first word, then an end at each line's last word and a
continuation start at the next line's first. GL writes every 16 bytes from an unaligned start. Both
give one ordered stream. An earlier rule took four words from each start's own word, plus the four
after an end. That duplicated two words whenever X's block began 8 bytes into a line: X's window
contexts (u.lo C0) got their clip two slots late, and xterm's text past its fourth row piled up.
Commit 7311475 replaced it ([sys/mpg.asm:2103](../sys/mpg.asm#L2103)).

### IP17: pseudo 3-way

The IP17's RMP latches four words from two doubleword stores into its pseudo-3way page and sends
them as one line with a halfword it built from the stores' addresses
([ip17.md](ip17.md#pseudo-3-way-2026-11-14), `sys/ip17.asm` `p3way_store`).
[`mpg_p3way`](../sys/mpg.asm) takes the four words and the halfword and applies `mpg_3way`'s block
rule: a halfword without bit 7 starts a block of (bits 5:0) + 1 words whose first word goes to FIFO
offset `command * 8` (bits 15:8, when nonzero), later words are data, and words past the count are
dropped. Bit 6 is the pipe. A go sends at its odd word, or at once at its even word in C/D when its
block starts there with 3 words or fewer, as OpenGL's vertex arrays need (2026-12-11:
[ip17.md](ip17.md#pseudo-3-way-2026-11-14) "A go's even word alone"). It is traced as a kind 8
record (the go's pa, end 0) followed by the words as kind 1. INFERRED from IRIX 6.2's `rec.so` (the
pipe's bit CONFIRMED there); the RMP side is a GUESS. Only `rec.so` sets the bit, and what the
emulator does for the GL programs on pipe 1 is in
[re-pipes.md](re-pipes.md#gl-on-a-crimsons-second-pipe).

The first pipe's words wait in the CPU's queue, and [`mpg_p3way_n`](../sys/mpg.asm) takes them from
there: whole sends, and the plain FIFO stores between them, go into the pipe's ring together, as
`mpg_p3way` and `mpg_write` would send them one by one, and the latches are left as the last send
leaves them. Whatever isn't a whole send goes through `mpg_p3way` still, and so does everything with
a trace (`-g`) ([ip17.md](ip17.md#posted-stores-2026-12-20)).

### IDMA (input DMA)

([sys/mpg.asm:2584](../sys/mpg.asm#L2584), [`idma_take`](../sys/mpg.asm#L2599),
[`idma_run`](../sys/mpg.asm#L2637))

1. **The list.** The host stores p.hi 0xFF. Its word is the physical address of a list of `struct
   venice_idmavec {u32 base; u32 words}` (`venice.h`). The diags always set bit 0, which the model
   masks off with `~7` (GUESS: a flag).
2. **The config.** The next FIFO store is the config, laid out as in `venice.h`
   `VENICE_IDMA_INTR_CONFIG`:

   | Bits | Field |
   |---|---|
   | 15:0 | count of list entries |
   | 23:16 | interrupt vector |
   | 27:24 | destination CPU |
   | 31 | enable |

3. **The transfer.** The MPG keeps both stores from the CP. The diags start an IDMA while a CP
   handler is POPping the data, so the CP must not see them. If a command arrives instead of the
   config, it is dropped from IDMA and goes on to the CP.
4. **At the config store**, the whole transfer happens: every listed word is read (through `l2_dma`
   at each line start) and fed to `pipe_fifo` as a data word. Each word is traced as a FIFO store at
   offset 0, so replays see the words, not the IDMA. `IDMA_SEQID` += 1, and if enabled the interrupt
   is sent: status = vector (0xA0 for pipe 0), source id = vector >> 4.

The count is list entries, not words (GUESS: the diags' IDMA_PIO "Fast" sends 512 entries of 0x400
words and the GE reports 0x80000 words). The sequence id counting transfers is a GUESS (IDMA_ODMA
Sequencer: 32 one-word transfers, wants 32). p.hi 0xFE clears PASSTHRU (0x400) and 0xFD clears
UNSTOPPABLE (0x800) in `IDMA_CNTL`; both still go to the CP. Stopping a running transfer is not
modelled, because the transfer is over at once. The ide's IDMA_ODMA Interrupt test fails for that
reason (Ty's notes).

**What IRIX sends by it** (CONFIRMED 2027-01-01 from the drivers): contexts, heap pages, gamma
tables and cursors, and on the Power Series images and textures (`venice_dmawrite`, 5.3's
0x100070c0): 21 pages a transfer, while the CPU stores what lies in front of the first page boundary
and a rest of up to 84 KB. On the Crimson 6.2's `venice_dmawrite` (0x801805d4) never calls
`venice_idma`: the CPU stores every image itself.


### ODMA and the GEF interrupt

The GEs talk to the host through stores to their MPG-side registers. These are GE output stores with
address bit 16 set, format 0x8000 (see [re-gef.md](re-gef.md)). `gfx/pipe.asm` hands them to
[`mpg_gef_store`](../sys/mpg.asm#L821). The register names are SGI's (IRIX 6.0 `gl_dev`'s `ge_g.h`,
`ge_mpg.h` and `ge_gef.h`, CONFIRMED; [re-gef.md](re-gef.md#names)); the RE diagnostics'
(`ide.diags.IP5.RE` table `MPGGEFRegs`, {number, width}) follow them in brackets. What each register
does is inferred from `ge.u`'s routines 0xffe979a8, 0xffe97a38, 0xffe97ad8 and 0xffe97b70 and from
the kernel ([sys/mpg.asm:185](../sys/mpg.asm#L185)).

| GE MPG-side reg | SGI's name (the diagnostics' name) | Model |
|---|---|---|
| 0x10 | `G_VER_RET_SEQ` (Retrace Seq Id, 8 bits in the diagnostics' table) | the whole 32-bit value into `VER_RET_SEQ_BUF` (0x800) at once. INFERRED from the kernel: `venice_video_intr` (0x8016EDC8) wakes a process waiting for a swap when 0x800, compared unsigned, reaches the 32-bit `retrace_seqid` the kernel counts up and sends with each swap (p.hi 1F). With the low byte only, every swap from the 256th slept until its timeout (about 3,100 retraces), and ideas, which animates by `gettimeofday`, leapt from its fifth second to its last frame (2026-11-01) |
| 0x11 / 0x12 | `G_FEED_CP` / `G_FEED_CP_END` (Feed CP / Feed CP End) | `gfx/pipe.asm` ([FeedCP](#feedcp)); never reaches the MPG |
| 0x20-0x31 | the packer: `G_PACKER_DATA`, `G_PACKER_START`, `G_PACKER_FLUSH`, `MPG_PACKER_COMP0`-`COMP3`, `MPG_PACKER_TRUNCPAD`, `_MASK`, `_COMPSIZE`, `_STARTOFF`, `_DIRECTION`, `_ENDIAN`, `_DATASTREAM` (PackerData, PackerStart, Flush, Comp 0-3, TruncPad, Mask, ComponentSize, StartOffset, Direction, Endian, Datastream) | `pk_store`: pixels to host words, queued as `G_ODMA_DATA` in order with the rest; host reads resolve the CP's readback references from the GPU (`pk_ref`). Fitted to the diagnostics' MPG1_func ([re-gef.md](re-gef.md#the-packer-0x20-0x31)) |
| 0x23 | `MPG_PACKER_NOP` (No Op) | taken, no effect. `ge.u` writes it six times, then 0x64 = 1, around every transfer. |
| 0x41 / 0x42 | `MPG_VCBUS` / `MPG_VCBUS_FIFO` (VC Bus) | 64-bit (value, VC address) stores: `gfx_mpg_vc` ([re-display.md](re-display.md)). 0x42 goes to HLIST (0xB080: colormap and display IDs) and patches display lists; 0x41 writes the cursor glyphs into DG2 SRAM. |
| 0x50 | `MPG_GEF_INTR` (Host Interrupt, 13 bits) | queued; interrupt config layout. Written with enable (0x10d0 for pipe 0), it sends the GEF interrupt. |
| 0x60 | `G_ODMA_DATA` (ODMA Data) | queued; one word to host memory (below) |
| 0x61 | `G_ODMA_OFFSET` (ODMA Offset, 26 bits) | queued; byte offset into the first page (the kernel passes `kpcx & 0xfff`) |
| 0x62 | `MPG_ODMA_TABLE` (ODMA Page Table Pointer, 26 bits) | queued; physical address of a list of 32-bit page addresses (`struct venice_odmavec`: kmap, rmap, kpcx_out ...) |
| 0x63 | `G_ODMA_COUNT` (ODMA Word Count) | queued; count \| bit 23 (overrun interrupt enable, `G_ODMA_INTR_ENABLE`); the host reads it at 0x200 |
| 0x64 | `G_ODMA_FLUSH` (Flush) | taken, no effect |
| 0x65 | `G_ODMA_LITTLE` (Little Endian) | queued; 1 = word n lands at n ^ 1 (CONFIRMED: SGI's odma(1), the page on the diagnostics' ODMA tests, has the words at odd and even places exchanged); `ge.u` sets 0 |
| 0x66 | `G_ODMA_SWAP` (Swap) | queued; exchanges the two ODMA register sets |
| 0x67 / 0x68 / 0x69 / 0x6a | `G_ODMA_OFFSET_SAVE` / `G_ODMA_COUNT_SAVE` / `MPG_ODMA_TABLE_SAVE` / `MPG_ODMA_LITTLE_SAVE` (Offset / WC / PTP / LE Save) | queued; the store's value is unused, and the *other* set's register (the one the last `G_ODMA_SWAP` put aside) goes out as the next ODMA data word: its position, its count with bit 23, its list, the LE bit. INFERRED from `ge.u` (2026-11-13, [re-pick.md](re-pick.md)): GL picking's PICKFEED message gets the hit count this way. `MPG_ODMA_LITTLE_SAVE` is a GUESS: never stored |

The packer's registers, 0x20-0x31, are taken too: `pk_store` turns pixels into host words that go
out as `G_ODMA_DATA` in order with the rest ([re-gef.md](re-gef.md#the-packer-0x20-0x31)). GE
MPG-side stores the model does not take return 0, and `pipe.asm` logs each such register once
("pipe: GE wrote MPG-side register ..."). These include 0x32-0x3f (among them `MPG_PACKER_CTRL_SAVE`
0x3d and the packer's other saves), 0x4a (`MPG_VCBUS_PUSH`), 0x70 (`GEF_TBUS_START`) and 0x72
(`GEF_OUTCTL`) ([sys/mpg.asm:266](../sys/mpg.asm#L266)). 0x74 (`GEF_ENDPKT`) is the output bus's, in
`pipe.asm` (`mpg_out`, `bus_give`), and not logged:
[re-gef.md](re-gef.md#the-output-bus-in-the-models).

**`G_ODMA_DATA`** ([`.word`](../sys/mpg.asm#L1686)):

- If count bits 22:0 are nonzero, the count is decremented. The word goes to `page[pos >> 12] + (pos
  & 0xfff)` (with `^ 4` under `G_ODMA_LITTLE`), and `pos += 4`. `pos` starts at the offset.
- If the count is 0, the word is dropped. If bit 23 is set, the first dropped word clears it and
  sends the ODMA interrupt configured at 0x320, when enabled.
- The list entry and the destination line both go through `l2_dma`: the list's dirty L2 line is
  written back (the diags build their tables with cached stores, which was once a "data never
  arrives" bug), and the CPUs' L2s give up the destination line. Once the word is in memory
  `l2_written` makes it known to the CPUs (decoded code, an idle CPU that watches the line). A list
  or page outside RAM drops the word.

The count limit is a GUESS from the diagnostics: ODMA "Walk 1's & 0's" polls the count after a
transfer, and GE_intr has an "ODMA overrun interrupts" test. Without the limit, a GE running past
its list wrote over low memory and panicked the kernel.

**64-bit stores.** A 64-bit store to `G_ODMA_DATA` goes out low word (address bit 2 = 0) first.
The VC bus writes (0x41 / 0x42) and `G_PACKER_DATA` take both words. A 64-bit store to any other
register sets it from its low word only, ignoring the high word (GUESS).

**`G_ODMA_SWAP`** exchanges the list, the offset/position and the word count (the one the host
reads at 0x200), so one transfer can be set up while another runs. `G_ODMA_LITTLE` is not swapped
(GUESS). This is fitted to the diagnostics ODMA_swap and ODMA Swap
([sys/mpg.asm:218](../sys/mpg.asm#L218)).

**The message protocol.** A GEF message is: 0x50 (`MPG_GEF_INTR`) = 0, list (`MPG_ODMA_TABLE`),
offset (`G_ODMA_OFFSET`), count (`G_ODMA_COUNT`), 0x60 (`G_ODMA_DATA`) = code, the arguments, 0x50
= enable. The kernel reads `kcomm[0]` as the code (`venice.h`
`VENICE_GEF_INTR_ALIVE` 0, `PRINTF` 1, `DEACT` 2, `HEAVY` 3, `DMA` 4, `PICKFEED` 5, `VCSTAGE` 6,
`CURSOR_SELECT` 7, `PAGE` 8, `STATS` 9, `IDMA` 10), and PRINTF text one character per word. The
kernel acknowledges with GEF_INTR_CLEAR (0x31c) once it has read the message: every handler loads
all of its `kcomm` arguments before that store, ALIVE's included, and after it touches only the
kernel's own structures (CONFIRMED in the disassembly, 2026-12-13: 5.3's `venice_gef_intr` in
`unix.IP5` and in the `/unix` of `build/re/irix_re_full_p0.img`, and 6.2's IP17 handler at
0x8019D1B0; in 5.3 ALIVE's clear is in the delay slot of `jal venice_gemem_init`, after the loads
of its arguments). The message must not change under it while it reads.

So stores to 0x50, 0x60-0x63 and 0x65-0x6a, and the packer's output words, go through an
in-order queue (`oq`, 64K entries at first, [`odma_run`](../sys/mpg.asm#L1578)):

1. After an interrupt goes out (`gef_wait` = 1), the queue holds.
2. The host's write to 0x31c sets `release`.
3. The run loop's next look, `mpg_service` after the round, ends the hold and runs the queue:
   within a round (4,000 cycles) of the clear, on either clock and with or without the pipe
   thread ([sys/mpg.asm:1094](../sys/mpg.asm#L1094)).

The hold is a GUESS: the real GE presumably waits somewhere in that protocol (perhaps on 0x66,
`G_ODMA_SWAP`). The queue gives the same order without stalling the GE
([sys/mpg.asm:268](../sys/mpg.asm#L268)).

**A full queue** ([`oq_put`](../sys/mpg.asm#L967)) behind no message, or behind one that the host
has cleared, is run at once, and the stores go on. Both cases are routine:
- **The host has cleared, and the queue is waiting out the release.** The kernel's `venice_dmaread`
  reads in chunks, each between a p.hi 11 and a p.hi 12. Every chunk after the first starts right
  after the previous one's PICKFEED message, which the kernel clears at once (it reads `kcomm`
  first, [re-pick.md](re-pick.md)). newtoy's 1280 x 406 chunks of 32-bit pixels are 519,680
  words, eight times the queue.
- **On the pipe thread, the CPU side is only behind** (no message waiting).

**Behind a message that the host hasn't cleared the queue grows**: to twice its size
each time, up to 4,194,304 stores. The GEs go on, and the message in `kcomm` stays as it is until the
kernel has read it. It is needed for the GE heap ([re-ge.md](re-ge.md), "The kernel pages the heap"):
one program's pages sent to the host are 1,024 words a page from each of the eight GEs, 122,880 for 15
pages and 229,376 for 28 (CONFIRMED in recordings of IRIX 6.2 and 6.5.22), and the next message comes
right behind them. The log has a line each time: "mpg: the ODMA queue, full behind a GEF message the
host hasn't cleared, grows to 131072 stores". Only at the greatest size, or if Windows has no memory
to give, does the hold end by force, and that is logged once: "the ODMA queue is full and the host
hasn't cleared the GEF message (no GEF_INTR_CLEAR); going on regardless".

If every full queue ended the hold, a message could be overwritten before the kernel has read it: on
the Crimson with SGI's microcode (`--jit`) four programs that draw histograms hang so within
seconds, since the kernel takes the second of two "GE page store complete" messages twice and the
program that waits for the first waits for ever, with the graphics its own (seen 2026-12-23).
[test/crimsontest.py](../test/crimsontest.py) plays such streams against a kernel that takes its
time: 31 million stores with 606 messages, each read whole, once and in order, and all the data in
their places; with a hold that a full queue ends it fails on the first stream.

With the pipe thread (`-H`, [re-threads.md](re-threads.md#the-pipe-thread)) the queue is filled on
the pipe thread under the pipe lock (`oq_put`), and `odma_run`, which writes guest RAM and sends
interrupts, runs on the CPUs' thread: `mpg_service`, once a round after `io_tick` and while the CPU
side waits for the pipe, whenever the queue holds something and no GEF message waits for the host's
clear. A full queue there lets the lock go and waits until `mpg_service` has run it, as the
one-thread model does at once, then looks again. That request doesn't end the hold: a message may
have gone out since the thread looked.

The result under IRIX: the kernel prints "RE pipe 0: GE7: Reality GE running..." and `gfxinfo`
describes 8 GEs, 1 RM4 and 1280x1024 @ 60 Hz (Ty's notes).

### The ping

The PROM, sash and the kernel first read `FIFO_COUNT` (0x510): if it isn't 0, the pipe counts as
dead. Then they write `~ODMA_COUNT` with p.hi 08 (`cp.u`'s `cp_checkpipesync`), wait a fixed 50 ms,
and read ODMA_COUNT back once to see whether the microcode is running (CONFIRMED: 5.3's kernel,
`gl_checkpipesync`; GE8prom62.u +0x494). The textport ucode answers by storing the word to the GE's
MPG-side register 0x63, `G_ODMA_COUNT`, which lands in 0x200 through the queue. Before the CP has
ucode, the pipe drops commands, so the PROM's first ping fails and it loads the ucode, as on the
real board ([sys/mpg.asm:179](../sys/mpg.asm#L179)). The model has no ping stub of its own: the
answer comes from the guest's microcode running on the translated CP and GE.

### Vertical retrace

[`mpg_vsync`](../sys/mpg.asm#L1815) runs after every round of the run loop, on either clock
(`dev_due`, [host/b2r.asm:2072](../host/b2r.asm#L2072)), and `dev_wait`'s nap ends at the
retrace (`mpg_vsync_due`), so a retrace comes within a round of its time. When the device clock
([system.md](system.md) 4.1: CPU 0's cycle, or host time with the window) passes `next_vsync`, the
next one is set `vsync_period` after the one that was due, keeping the phase, or `vsync_period`
after now if a host stall has passed that too (a missed retrace is not made up), and VIDEO0_INTR
(0x300) is sent if enabled. The kernel configures vector 0xC1.

The period is `BOARD_CPU_HZ /` the rate of the pipe's video format, the one in its DG2 EEPROM
(`g_vof_hz`: `mpg_init` through [gfx/vof.asm](../gfx/vof.asm) `vof_set`; `--vof`), 60 Hz for
1280x1024_60, the default; the 60 Hz rate is a GUESS: the 1280x1024 VOF's rate. A format that IRIX
loads later brings its own ([A format that IRIX loads](#a-format-that-irix-loads)).

**Host `-b`** (2026-11-13, off by default) puts the Windows desktop's refresh rate, at most 250 Hz,
in the place of the format's own (`mpg_vsync_hz`: once the window is up, before the guest's first
instruction). The retrace comes at it, and the format in the EEPROM says it: its `vof_framerate` at
+0xdc8, with the header's checksum made anew. IRIX has the rate from there, so a program that asks
gets the true one. On a 240 Hz desktop `gfxinfo` prints "1280x1024 @ 240Hz" on IRIX 5.3, 6.2 and
6.5.22, and Performer "Using 240Hz video rate." on the last two (2026-12-23). Decision (Ty,
2026-12-23): `-b` tells IRIX the rate.

IRIX counts retraces as frames ([irix-cursor.md](irix-cursor.md) "What IRIX does with the retrace"),
told or not. A swap-bound program draws one frame per retrace, and its video-sync waits and swap
intervals shorten. So at 240 Hz a program that moves a fixed step a frame runs four times as fast,
while one that moves by the clock (ideas) only gets smoother. Live (2026-11-13, `vb1zv`, ideas alone
on a 240 Hz desktop): 240.0 swaps a second, 4.2 ms apart, 92% of frames one refresh each; 3.4 host
cores and 58% of the GPU against 0.74 and 16% at 60 Hz. Above about 100 Hz Performer can miss a
fixed frame rate it is asked for (on the Crimson at 240 Hz, 30 a second gives 10): it waits by naps
of a tick of IRIX's 100 Hz clock, which are longer than a retrace then. With `PFSPINCOUNT=1` in its
environment it keeps looking instead; IRIX 5.3's has no such setting. What could be built on it:
[ideas.md](ideas.md) "The refresh rate".

The kernel's `venice_video_intr` reads nothing back from the MPG but
the sequence id (0x800): it wakes processes waiting for a retrace sequence id and loads the cursor
and colormaps ([sys/mpg.asm:61](../sys/mpg.asm#L61)). Without retrace interrupts, the X server was
stuck (Ty's notes).

### VC bus and the DG2

The VC bus carries the DG2 display board's registers. The model keeps a 64K-word store `vc`.

- **Writes.** A CPU write goes to 0x704 or 0x708 at the address in 0x700. It updates the store, is
  traced (kind 4), and goes to `gfx_vc` ([gfx/raster.asm:10114](../gfx/raster.asm#L10114)) for
  scan-out: display lists, XMAPs, colormap, cursor ([re-display.md](re-display.md)).
- **Reads.** A CPU read writes 0x720, triggers 0x724, and reads 0x018.
  [`vc_read`](../sys/mpg.asm#L2857) returns the store, except:

| VC address | Reads | Why |
|---|---|---|
| 0xa130, 0xa230 | XMAP1 0xe, 0xc or 0 (one, two or four RM4s: `--rms`), XMAP2 0xe | `V_DG_RM_PRESENT_L` of XMAP1 / XMAP2, the boards present, active low: together 0xee, 0xec or 0xe0. IRIX 6.2's kernel (`sub_80171550`, CONFIRMED 2026-12-09) reads XMAP1's low nibble plus XMAP2's << 4 and takes 0xee or 0xbb for one board, 0xec or 0x73 for two and 0xe0 for four (else "illegal RM4 termination" or "illegal RM4 board count"); the GE8 PROM (its compares at 0x330-0x360) and IRIX 5.3's kernel carry the same values (INFERRED) |
| 0xa630 | 0xf | DG2 Xilinx DONE bits: 0 vfc, 1 vif, 2 vof, 3 di_ctrl (`gfxinit`'s `venice_read_*_doneProg`); loads always succeed |
| 0xa430 | 8 | DONE bit 3, vdrc |
| 0x8000-0x9fff | the DG2 configuration EEPROM, one byte per word in bits 7:0 | GUESS that this is the whole EEPROM window: `venice.h` puts the XMAPs at 0xa000 |
| SRAM, XMAP registers and colormaps, cursor RAM and registers (0xac02/0xac03), DAC data ports (0xb802/0xb803, 0xbb02/0xbb03) | `gfx_vc_read`: the DG2's memories as written, with their auto-incrementing addresses | [re-display.md](re-display.md), "Read-back" (2026-11-07) |

The GE's own VC writes (MPG-side 0x41 / 0x42) bypass this store and go straight to `gfx_mpg_vc`.

### The DG2 EEPROM

The DG2 EEPROM holds the video format (VOF: [re-display.md](re-display.md#video-formats-vof)). On a
real board that is the format last written there by `/usr/gfx/ucode/dg2prom`, which IRIX's installer
runs on `1280x1024_60.u` (below), or by `setmon -x` ("saves the specified format in the eeprom on
the display board": setmon(1G), IRIX 6.2). The PROM and kernel fall back to a built-in 1280x1024
VOF, the GE8 EEPROM's backup VOF, when the EEPROM is invalid, but `gfxinit` refuses an invalid one
("DG eeprom contents invalid (id)"). No real DG2 EEPROM has been dumped.
[`mpg_init`](../sys/mpg.asm#L733) therefore gives it 1280x1024_60 as the installer writes it, made
from the backup VOF (file offset 0x7860, 0x1c20 bytes in Rev 12; its first 16 bytes are zero, where
the header goes): the backup VOF's sections are `1280x1024_60.u`'s but for `pix_density`'s row for
four RMs, which `mpg_init` sets to 1 1 1, as in the file (below). The header is the one SGI's
`venice_set_dg2_eeprom` writes, which the kernel's `venice_get_dg2_eeprom` (0x80178870) checks. Its
words are big-endian:

| Offset | Value |
|---|---|
| +0 | 0x00004447: "DG" in the low half (the kernel doesn't check the high half; SGI's writers put 0) |
| +4 | the size: 0x1C18 (7192, the most the kernel reads) from SGI's writers; the kernel takes up to 8192 (`DG_EEPROM_SIZE`) |
| +8 | checksum: byte sum of 16 .. min(size, 7192) |
| +c | 10, the format revision the kernel accepts |

The rest of the 8 KiB reads as erased (0xff). An image too short to hold the VOF leaves the EEPROM
all erased.

What the backup VOF holds (INFERRED 2026-12-06 by comparing its bytes with IRIX 5.3's
`dg2/vof/1280x1024_60.u`, 3,557 of them alike in three runs): after the header, the active width and
height (1280 and 1024, at +0x10 and +0x14), zeros to +0x37, then the format file's body from its
byte 8 on, with the file info at +0xdac (1280 x 1024 active, 1680 x 1065 in all, 60 Hz;
`pix_density`'s last row, four RMs', 0 where 5.3's file has 1s), and zeros from +0xe07. IRIX 6.2's
GE8 image (`build\re\GE8prom62.u`) has a backup VOF laid out the same way 0x220 bytes earlier, at
file offset 0x7640 (its three (1280, 1024) pairs sit 0x220 before Rev 12's), so `mpg_init`'s fixed
0x7860 copies the wrong bytes from it (GUESS: why that image isn't a drop-in, its PROM saying
"eeprom VOF too big, using backup VOF": [ip17.md](ip17.md)).

Writes: a CPU VC write to 0x8000-0x9fff stores its byte there at once. IRIX 6.2's
`venice_set_dg2_eeprom` (IP17 kernel 0x80186990; setmon, inst's exit commands) writes up to 64 bytes
at 0x8000 + i, then reads the last one back until it matches, 10000 times at most. That the write
cycle never shows is a GUESS. Nothing is saved: the next run builds the EEPROM again. What is
written there is shown once IRIX loads it into the VOF FPGA ([below](#a-format-that-irix-loads)).

**What SGI's writers put there** (CONFIRMED 2026-12-14 from IRIX 6.2's `/usr/gfx/ucode/dg2prom` and
`/usr/gfx/setmon`, disassembled with IDA 8.3: `vensetmon` at 0x4028a4 and 0x406c70, and
`venice_set_dg2_eeprom` at 0x40331c and 0x40c05c). Each reads the format file's two sections and
copies them into an image of the EEPROM byte for byte, `pix_density` with them. The only changes are
to the file info's flags word (venice.h's names): `VOF_F_DO_GENLOCK` (0x40) for `-g` and
`VOF_F_TTL_OUTSYNC` (0x80) for `-T`, and in setmon `VOF_F_NOSYNC_RED`, `_GREEN`, `_BLUE` and
`_ALPHA` (0x1000 to 0x8000) for each colour that doesn't carry sync (`-s`; sync on green alone by
default, so 0xD000); `-t` also changes the top section's word at +0x1c. The image starts as the
EEPROM's contents (`venice_get_dg2_eeprom`) and gets:
- +0x10 and +0x14: `xpmax` and `ypmax`, the area X manages ("the user's desired display surface
  area (which may be different from his viewable screen size)": venice.h), `-m WxH`, by default the
  format's active width and height (setmon halves the height for flags 8 or 0x10,
  `VOF_F_STEREO` and `VOF_F_PIXREP_X_2`; dg2prom doesn't);
- +0x18, +0x1c and +0x20: 0; setmon instead writes 1 at +0x18 when it puts the format in the second
  place (+0xe24 and +0xe68, below), for a VS2 (INFERRED: the setting behind it is the one setmon's
  "can't change MCO setup interactively" compares);
- the top section at +0x38 and the body section at +0x7c.

`venice_set_dg2_eeprom` then writes the header (the table above: 0x00004447, 0x1C18, the byte sum of
16 .. 0x1C18, 10), hands the 0x1C18 bytes to the kernel (`VENICE_WRITE_DG2_EEPROM`, ioctl 0x2728),
and reads them back (`VENICE_READ_DG2_EEPROM`, 0x272a) to compare ("error in comparison"). dg2prom
does it for each pipe and then sets the NVRAM's `monitor` to the format's name. IRIX's installer
runs `$rbase/usr/gfx/ucode/dg2prom $rbase/usr/gfx/ucode/RE/dg2/vof/1280x1024_60.u`, no options, as
dg2prom's exit op, in every release in the software catalogue from IRIX 4.0.5H and 5.0 (1993) to
6.5.30 (2006) and in patches SG0000154 and SG0000918; 4.0.5F's (1992) ran `setmon.nogl -x
1280x1024_60` instead, as `1280x1024_60.u`'s exit op (CONFIRMED 2026-12-14 from their idb records,
`build/irixsw.db`; only IRIX 6.2's dg2prom was disassembled). So a board's EEPROM holds 1280x1024_60
as dg2prom writes it from each install on, unless `setmon -x` chose another format since. Every one
of IRIX 6.2's 50 format files has `pix_density` 1 1 1 for two and for four RMs, and only the GE8
images' backup VOFs (Rev 12's and IRIX 6.2's) have 0 0 0 for four
([re-display.md](re-display.md#video-formats-vof)). `mpg_init`'s EEPROM is that installed one: the
sections and flags of `1280x1024_60.u`, 1280 and 1024 at +0x10 and +0x14, zeros at +0x18 to +0x37,
and SGI's header; it equals what `--vof` builds from IRIX 6.2's `1280x1024_60.u` byte for byte
(checked 2026-12-14).

How the kernel reads the format (CONFIRMED 2026-12-07 from IRIX 6.2's `venice_dg2initVof`,
0x801725d8, and `venice_loadsection_dg2_top` / `_body`, 0x80175e88 / 0x8017600c):

| Offset | Contents |
|---|---|
| +0x10, +0x14 | `xpmax` and `ypmax` (venice.h), the area X manages: the format's active width and height unless the writer's `-m` gave another ([above](#the-dg2-eeprom)); `enoughRMs` checks them against the RM count ("eeprom VOF too big, using backup VOF") |
| +0x38 | the format's top section, 0x44 bytes: the pixel clock's and the VIF's registers (0xAF00, 0xB200-0xB207) |
| +0x7c | its body section, 0xda8 bytes: the VOF FPGA's tables, then the file info at +0xd30 (so at +0xdac here), which `venice_calcframebuffer` reads |
| +0xe24, +0xe68 | a second format's top and body sections, for a VS2 (zeros in the backup VOF) |
| +0x1b98, +0x1b9c | that format's width and height |

The two sections are a format file's, with the same lengths
([re-display.md](re-display.md#video-formats-vof)). So the comparison above is more exactly: the
file's top section at +0x38 and its body section right after it at +0x7c, without the pair of
words that sits between them in the file. The backup VOF's sections equal every
`1280x1024_60.u`'s from IRIX 5.2 to 6.5, byte for byte, except `pix_density`'s last row.

**`--vof FILE`** (2026-12-07, with `-G`): `mpg_init` builds the EEPROM from that format file
instead of 1280x1024_60, as dg2prom would with no options. It writes the header, the file's width
and height, and its two sections, and zeros the rest of the backup VOF's 0x1c20 bytes. The file
has to pass two checks, or the host logs a note and keeps 1280x1024_60:
- `vof_body` ([gfx/vof.asm](../gfx/vof.asm)): IRIX 5.1.1's form or later (the magic, a body of 0xe04
  bytes, the sections' heads);
- `vof_fits`: a format the display takes ([re-display.md](re-display.md#video-formats-vof)).

**`--size WxH`** (2026-12-27, with `-G`): the EEPROM holds a format of that size, made of
1280x1024_60 ([re-display.md](re-display.md#a-format-of-any-size)); `--vof`'s file isn't looked at
then. While the machine runs, `mpg_size` writes one in the same way, at the display's present rate,
for the menu "Desktop size" ([window.md](window.md)). It does that in the host side's turn, with the
devices held, so no CPU reads the EEPROM meanwhile. A kernel that was halfway through reading it finds
a wrong checksum, and has its backup VOF, 1280x1024_60, until it reads the EEPROM the next time.

Either way, `mpg_init` then reads the EEPROM's file info. If the display takes it, `vof_set`
gives the display its size and cursor offsets, and the retrace runs at its rate. `-b` then puts the
Windows desktop's rate in the format's place, in the EEPROM too ([above](#vertical-retrace)).

### A format that IRIX loads

The display follows the video format that the guest loads into the DG2's VOF FPGA.

The PROM loads the EEPROM's format as it starts the graphics. The kernel does it as it boots, and
again whenever the graphics are started anew: when an X server starts (`gfxinit` runs before it), not
at a logout ([window.md](window.md#when-irix-takes-a-size)). Both write the VC bus in one order
(CONFIRMED 2026-12-27 from recordings of the PROM, 6.2 and 6.5.22, and from 6.2's kernel,
`venice_loadsection_dg2_body` 0x8017600c, called from `venice_dg2initVof` 0x801725d8, which
`init_dg` and `venice_reinit_grafix` call):

1. 0xB100 gets `DG_VOF_STOP` (1); then the 8,192 places of the edge memory are written.
2. For each of the 64 vertical states, i: 0xB101 gets i. For i below 16, 0xB102 gets line type i,
   and 0xB103 and 0xB104 its length, less one, the low byte and the 9th bit. For i below 8, the same
   two take word i of the display screen table, with bit 7 of 0xB100 set. Then 0xB102 gets the state's
   line type, and 0xB105 its number of lines.
3. 0xB100 loses the stop bit: 0x30 from the PROM, 0x31 and then 0x34 from the kernels.

`vof_note` ([sys/mpg.asm](../sys/mpg.asm)) keeps the numbers of lines and the line types' lengths as
they are written. When the stop bit goes, `vof_loaded` compares them with those of the EEPROM's
format. If they are the same, that is the display's format from there on, and its file info says the
size, the rate and the cursor's offsets, which the FPGA's tables don't. If the size is another than the
display's, the pipe is brought to rest and the display made anew (`disp_format`,
[re-renderer.md](re-renderer.md#interfaces)). The retrace goes on at the format's rate, or with `-b` at
the desktop's, which then goes back into the EEPROM. Two kinds of load leave the display as it is, with
a note in the log: one that isn't the EEPROM's format (`setmon -n`, which shows a format without
keeping it), and one that the display can't show (`vof_fits`).

### The GE8 EEPROM

The GE8 board's EEPROM (256 KiB, `VENICE_EEPROM_SIZE`) holds `GE8prom.u`. The model fills it with
the host's image, padded to 256 KiB with 0xff (erased). The shipped `GE8prom.u` has a zero checksum
word (big-endian header word 2), so the model replaces a zero with the sum the PROM checks: unsigned
bytes from 0x10 to the end, padding included ([sys/mpg.asm:175](../sys/mpg.asm#L175),
[:755](../sys/mpg.asm#L755)). The PROM reads it bytewise: it writes the address bytes to 0x740 /
0x744 / 0x748 and reads data at 0x74c. It checks `w0 & 0xffff == 0x11EE`, w1 = length and w2 = the
byte sum, copies the image to DIRECT_MEM 0xB0580000, and calls its entry (Ty's notes). The model
fills the checksum because GE8prom.u has w1 = 0x40000 but w2 = 0. `flashprom` computes the sum as it
programs: it replaces the header's length by the size of the file, adds up the bytes from 0x10 to
that length and stores the sum in the third word (CONFIRMED from its code: 6.2's 0x4020DC-0x402170,
the same in 5.3 and 6.5.22). So a board that SGI programmed holds the file's length, where the model
keeps the file's 0x40000 and counts the padding.

**Programming.** IRIX's `flashprom` (`/usr/gfx/ucode/flashprom`; IDA, all three releases) maps the
window at 0x740 for an MPG (type 0xEE, 256 KiB) and programs it as an Intel 28F020-style flash,
every command written to 0x74c at address 0: it programs every byte to 0, erases (0x20, 0x20),
checks each byte with 0xA0 and a read back, then programs each byte (0x40, the data at its address,
0xC0 and a read back, up to 25 tries) and ends with 0xFF. The model takes 0x40 (the next write
clears bits: `eeprom[a] &= data`) and 0x20 twice (every byte 0xff); both finish at once, so reads
always return the array. It never reads the chip ID. The part number is a GUESS from the command set
and the size. The programmed image lasts the run only: the next one starts from the `-G` file again.
The Onyx's GE10 is programmed the same way, through the FCG (`mpg_ee_write` is both's).

`inst` runs it as an exit command of the RealityEngine's microcode, for every pipe that the release
can have, so every installation of IRIX with a RealityEngine attached goes through it. It waits for
the chip (some 10 µs a byte, 10 ms for the erase) by counting its own calls for the time, whose
speed it measures first (CONFIRMED in its code and in runs, 2026-12-30):

- IRIX 5.3's times 10,000 calls of `times()`, whose tick is 10 ms. On a real CPU they take 10 ticks
  and more. A CPU that makes them within one gets a delay that waits for the next tick after each
  byte: an hour and a half for the chip.
- 6.2's and 6.5's time 100,000 calls of `gettimeofday`, in whole microseconds a call. A CPU that
  needs less than one gets 0, which the program takes for "not measured yet", so that each byte
  measures again.

So while the guest waits for the flash longer than an ordinary byte takes, the CPUs' quanta are held
to about the real machine's time (`g_fl_wait`, `cpu_hold`: [timing.md](timing.md), "Graphics"). That
is only flashprom's measurement of itself; the bytes then go at full speed, and the chip takes some
4 s, not a real machine's minute.

### JTAG

([sys/mpg.asm:75](../sys/mpg.asm#L75), [`.jt_tms` / `.jt_data`](../sys/mpg.asm#L3372)). The protocol
is `gfxinit`'s `mpg_jt_*`:

- **0x748** selects the chain (`venice_mpg.h` JSEL: RM0-3 0x00/0x04/0x08/0x0c, DG 0x10, GE 0x30).
  Bit 7 (`JTAG_SHIFT1`) shifts one bit instead of a byte.
- **0x754** is the TMS path: 0x12 = to Shift-DR, 0x13 = to Shift-IR, 0x14 = stay, 3 = out.
- **0x750**: a write shifts its byte (or bit 0) in; a read returns what came out, LSB first. In
  single-bit mode the bit is in bit 7.

On the GE8 the controller is three PALs on the utility bus. Only the selected board sees the TMS
transitions, and a test mode (0x748's bit 6, `MPG_CTL_JTAG_TESTMODE`) lets the controller be tested
by itself (CONFIRMED: SGI's jtag_control(1), 2026-12-26).

The DG chain and the RM chains' type bits are modelled. Every DR scan (0x754 = 0x12 with the DG
chain selected) starts with IDCODE 0x01808057, then returns the bits shifted in, BYPASS-like (GUESS:
32 bits late). `gfxinit`'s `venice_dg_present` compares the first 32 bits with that IDCODE. Without
the match it skips the DG2 init and never sets the board info, so the X server gets a 0x0 screen and
loops forever in `nfbReplicateArea` (Ty's notes).

On the chain of an RM the XMAPs report (chain code >> 2 below the RM count, `--rms`), a DR scan
counts its bits from 0, through the 0x14s that keep it in Shift-DR (`.jt_rm`).
Bits 0x11E5 and 0x11E6 read the RM type, both 1 on an RM5 and both 0 on an RM4 (`--rmtype`):
`gfxinit`'s `venice_bdrev` reads those two after an IR scan of 0x22s, and `venice_init` sizes
texture memory by them (CONFIRMED from its code;
[re-raster.md](re-raster.md#texture-memory-and-the-rm-type)). Every other bit reads back what was
written (GUESS), and the RMs' IDCODEs, which `gfxinfo -v`'s revision compares, aren't modelled: it
prints a real RM5's "(rev. 00112)" all the same, the answer when no IDCODE matches an older part's
([re-raster.md](re-raster.md#texture-memory-and-the-rm-type)).
Other chains read back what was written. The ide's
JTAG and scan tests fail (set aside).

### RESET

A write to 0x008 with bit 0 set ([sys/mpg.asm:3411](../sys/mpg.asm#L3411)):

1. `regs_reset`: every `regtab` register to its reset value under its reset mask; READ_VALID
   cleared.
2. `odma_reset`: drops the ODMA queue, the interrupt wait and release, the GEF config, Little
   Endian, the second ODMA set and an armed IDMA.
3. `pipe_reset`: each GE is reinitialised and waits at address 0 for a packet, with its DRAM keeping
   its contents. Its GEF output register is reset. The CP starts over with its microcode RAM kept.

Keeping the CP's ucode is INFERRED: the diagnostics load `cpdiags.u`, reset, then use it.
A write with bit 0 clear only stores the bit ("released").

## Behind the FIFO: gfx/pipe.asm

### Exports and contracts

| Symbol | Contract |
|---|---|
| `pipe_init()` | Called by `mpg_init` ([:797](../sys/mpg.asm#L797)) and by `getest`. Gives `g_pipe_nge` the board's number of GEs unless it holds one, at most `GE_MAX` (12), installs `pipe_out` as `g_ge_out`, `gef_store64` / `gef_store` as `g_ge_out64` / `g_ge_ras` (the GE's direct raster-side stores: [re-gef.md](re-gef.md)) and `pipe_readback` as `g_raster_readback`, calls `cp_init(cp, ges, n)` (power-up: no ucode) and `hle_init` (venice HLE's tables), then `pipe_reset`. |
| `pipe_fifo(u32 offset, u32 data)` | One store to MPG FIFO + offset. Called by `mpg_write`, `mpg_3way` (through `pipe_fifo_n`, a line's words at once), `idma_run` and `getest -t`. Without the pipe thread it runs the CP (and through it the GEs) before it returns; with it, it queues the store (Threads, below). |
| `pipe_reset()` | MPG RESET: waits for the GE workers' sends to be merged (`gw_drain`); for each GE `ge_init` (state cleared, DRAM kept), `ge_start(0)` (blocks at once: no packet yet), `gef_select` + `gef_reset`; then `cp_reset` (ucode RAM kept), `gw_reattach`, `hle_reset` (an HLE command in progress dropped); drops a direct command in progress and the `G_FEED_CP` buffer. |
| `g_pipe_mpg` | `u32 (*)(u32 reg, u32 value, u32 high, u32 code)`: where GE MPG-side stores go (high = address bit 2, code = the conversion code, bits 14:10, which only the packer uses); returns 1 if taken. `mpg_init` sets it to `mpg_gef_store`. 0 (as in `getest`) means every MPG-side store is logged once. |
| `ges_ptr`, `cp_ptr` | the GE array and the CP (tests read GE 0's state) |
| `g_pipe_nge` | number of GEs: 0 until `pipe_init` gives it the board's, `GE_GE8` (8) or behind an FCG `GE_GE10` (12); `getest -t` sets it from the trace's first read of UBUS_STATUS or of the FCG's 0xa818 |

There is one CP and `g_pipe_nge` GEs, each with its own 2 MiB of DRAM. They share the translations
([gfx/gfx.inc:585](../gfx/gfx.inc#L585)).

**Threads.** Without the pipe thread (`-u`, `-a`, or `-g`, which keeps both sides in one order for
the trace; and in `getest`) everything runs synchronously on the CPUs' thread, inside the guest's
store: a FIFO store returns only when the CP has run until it needs data, and every GE it sent a
packet to has run until it waits again. With it (`-H`, the default with `-G`,
[re-threads.md](re-threads.md#the-pipe-thread)), `pipe_start` puts the pipe on a host thread of its
own: `pipe_fifo` only queues the store in a ring of 2^18 {offset, data} entries, and the thread runs
them `PIPE_BATCH` (1024) at a time under the pipe lock, which the CPU side takes too for what it
shares with the pipe (the VC bus state, the GE's store queue in `sys/mpg.asm`). `pipe_sync` waits
for the ring to empty and returns with the lock held. Between batches, and while the ring is empty
at least every `g_pipe_wait` (half the desktop's refresh period, at most 4 ms), the thread calls
`g_pipe_frame` (the host's presents and screenshots), so every Vulkan call is the pipe thread's (or,
with `-2`, the Vulkan thread's: [re-threads.md](re-threads.md#vulkan-on-a-thread-of-its-own)).
Behind the pipe thread the GEs run on threads of their own by default (`gfx/gework.asm`, `-1` keeps
them on the pipe thread: [re-threads.md](re-threads.md#the-ges-on-workers)). No backpressure or
timing of the hardware's kind is modelled: a full ring only makes the CPU side wait (`cpu_wait`).

### FIFO entries

[`pipe_fifo`](../gfx/pipe.asm#L887). The tag is `(offset >> 3) & 0x3ff`.

- **A command (tag != 0)** ends any direct command in progress.
  - Tag 0x3F7 (p.hi F7) becomes the direct command. If a CP handler is running (`cp_t.running`), it
    is dropped. The command's own data word counts as its first word.
  - Any other command goes to the CP.
- **A data word (tag 0)** goes to the direct command if one is in progress, else to the CP.
- **The mode.** Each CP load's words are hashed, and at the first command after the loads
  `hle_image` (gfx/hle.asm) looks the image up. With the HLE on (the default; not `--jit`) and a
  `cp.u` venice HLE knows, the pipe holds (`g_hle_on` = 2): gfxinit's bootstrap is kept, not run,
  and `ge.u`'s p.hi 05 loads are hashed as they pass. At GE_GOTO a pair the HLE knows gives it the
  pipe (`g_hle_on` = 1: the kept entries, then every entry but p.hi F7, go to `hle_fifo` instead of
  the CP, or on the pipe's thread a run of them at a time to `hle_run`, and the CP and the GEs stay
  idle); any other pair gets the CP, the kept entries first. The PROM's and the kernel's textport
  image and the diagnostics' always run on the CP ([re-hle.md](re-hle.md) "Microcode versions").
- **To the CP**: dropped if the CP has no ucode yet (`cp_t.loaded` = 0), as by a dead pipe.
  Otherwise `cp_fifo(cp, tag, data)` then `cp_run(cp)`.

**p.hi F7, the CP ucode load** ([:1760](../gfx/pipe.asm#L1760)): word 0 = CP word address, word 1 =
word count, then raw words, each loaded with `cp_load(cp, addr + i, &word, 1)`. Words past the count
are padding and are ignored. This is done in the pipe because what does it in the hardware (the CP
loading its own RAM) is not modelled ([gfx/pipe.asm:8](../gfx/pipe.asm#L8)). The reference model
(`tools/re/repipe/pipe.c`) does the same. The PROM's CP load is 0x2806 words (GE8prom's textport
ucode). `gfxinit`'s is 25940 (`cp.u`). The diags' `cpdiags.u` is 20240 (Ty's notes).

**Everything else** goes to the CP, including `cp_ge_bootstrap` (p.hi 03), the GE loads (05) and
`cp_ge_goto` (04). The CP puts GE8prom's bootstrap into the GE's packet buffer and the GE runs it
([gfx/pipe.asm:12](../gfx/pipe.asm#L12); [re-cp.md](re-cp.md), [re-ge.md](re-ge.md)).

### GE output

[`pipe_out`](../gfx/pipe.asm#L403): every GE output store (`g_ge_out(addr, value)`, address
0x2000000+) arrives here.

- **Address bit 16 clear: the raster side.** Goes to `gef_store`, the GEF output conversion, then to
  the raster stage ([re-gef.md](re-gef.md), [re-raster.md](re-raster.md)). With nothing logging the
  GE's accesses (as live), its raster-side `fst` stores skip `pipe_out` and go to the conversion
  directly (`g_ge_out64`, `g_ge_ras`).
- **Bit 16 set: the MPG side.** Register = `(addr >> 3) & 0x7f`; high = address bit 2 (the high word
  of a 64-bit store); code = address bits 14:10 (the conversion code, for the packer). Registers
  0x11 and 0x12 (`G_FEED_CP`, `G_FEED_CP_END`) go to `feedcp`. Others go to `g_pipe_mpg`. An
  MPG-side register nothing takes is
  logged once (a 128-bit `seen` mask).

### FeedCP

[`feedcp`](../gfx/pipe.asm#L839): MPG-side 0x11 (`G_FEED_CP`) words are collected, at most 64
(`FEED_MAX`, as the model keeps: the diagnostics' MPG1_func "GEF to CP" feeds 20); high words are
ignored. At 0x12 (`G_FEED_CP_END`), whose word is the last, the collected words become CP FIFO
entries:
the first word's low 10 bits are a command, the second word is its own data word, and the rest are
data words. `cp_run` is not called: the CP is running a handler or is between commands, and its run
loop takes them next ([gfx/pipe.asm:838](../gfx/pipe.asm#L838)). With the GEs on threads of their
own the feed comes through the merge, in the serial order; `gw_feedcp_check` logs, once, a feed from
a send the CP had already dealt past, whose order could differ from a one-thread run's
([re-threads.md](re-threads.md#the-ges-on-workers)).

This is a GUESS. `ge.u`'s screen copies feed the CP u.hi 83 this way: 0x183, width in 10-pixel
leaps - 1, 0, 0, 0, then (rows - 1) >> 8. SGI's names fit it (INFERRED, the microcode report's
Appendices A and B): u.hi 83 is `cp_do_read`, and the CP's u.hi FF, `cp_feed_cp_from_gef`, sends the
GEs `GE_FEED_CP_FROM_GEF` (0x058).

### Raster readback

[`pipe_readback`](../gfx/pipe.asm#L329): when the raster stage sees a read (passthrough 0x4194 =
0xC, or 0xE, with 0x4196 = 1), `gfx/raster.asm` calls `g_raster_readback(x0, x1, y0, y1, kind,
seq)`. `pipe_readback` hands the rectangle to `cp_readback`, which streams it back to the GEs
through the CP. A colour read's words are references, not pixels (the hardware's format is
unknown); a depth or stencil read's are the pixels' values, which the packer
passes as they are (`pk_ref`). See [re-raster.md](re-raster.md#depth-and-stencil-reads) and
[re-cp.md](re-cp.md).

### What the CPU can read back

The CPU gets data back from the pipe only through these paths:

- MPG register reads: ODMA_COUNT (the ping), VER_RET_SEQ_BUF (written by the GE), IDMA_SEQID, the
  rest stored.
- VC bus reads through VCREAD_TRIGGER / VCREAD_DATA.
- GE8 EEPROM bytes at 0x74c, and the DG chain's and the RM chains' JTAG bits at 0x750.
- ODMA into host memory: the kernel's kcomm page (GEF messages), the user `rdata` pages at user VA
  0x7000 (libGL's `venice_wait_rdata` spins on word 0; Ty's notes), context saves.

Large ReadPixels and feedback/select go through kernel ioctls that end in ODMA (Ty's notes). For
picking and selection this is now traced end to end ([re-pick.md](re-pick.md)):
1. The kernel locks the user's buffer and sends its page list (p.hi 11, SGI's
   `cp_start_pickfeed`).
2. The GEs write hit records into it by ODMA while select mode is on.
3. p.hi 12 (`cp_finish_pickfeed`) makes one GE send a PICKFEED message (code 5) whose third word,
   a `G_ODMA_COUNT_SAVE` store, is the buffer's word count
   left. `venice_dmaread` and the texture paths end the same way.

## Host-visible interface

Options ([host/b2r.asm:67](../host/b2r.asm#L67)):

| Option | Effect |
|---|---|
| `-G FILE` | A RealityEngine in MP Bus slot 12 (with `--pipes 2`, another in slot 13: [re-pipes.md](re-pipes.md#options); on the Onyx a RealityEngine2, FILE `GE10prom.u`) with its GE8 EEPROM read from FILE (`usr/gfx/ucode/RE/GE8prom.u`), and a window of the video format's size (1280x1024 unless `--vof`). If the file can't be read, the host logs "b2r: cannot read the GE8 EEPROM image (no RealityEngine)" and runs without the board. |
| `-g FILE` | With `-G`: record every MPG access to FILE (`CREATE_ALWAYS`; pipe 1's to FILE with `_p1` before its extension); the pipe then stays on the CPUs' thread (`-u`), so both sides are in one order |
| `-W FILE` | With `-G`: write the screen (after gamma) to FILE as a BMP at exit |
| `-F FILE` | With `-G`: write the frame buffer, every plane, to FILE at exit (`vk_dump_fb`, as `gfxview -F`; `fbcmp.py` against `rerast`'s dump) |
| `-V` | With `-G`: log each Triangle Bus register the raster stage doesn't know, once |
| `-H` / `-u` | With `-G`: the pipe on a host thread of its own (the default, but not with `-a` or `-f` unless `-H` is given) / on the CPUs' thread ([Threads](#exports-and-contracts)) |
| `-1` | With `-H`: the GEs on the pipe thread, not on threads of their own |
| `-2` / `--vk-inline` | With `-G`: Vulkan on a host thread of its own (the default) / on the thread that makes the call ([re-threads.md](re-threads.md#vulkan-on-a-thread-of-its-own)) |
| `-b` | With `-G`: the video format, and so the retrace, at the Windows desktop's refresh rate, at most 250 Hz, instead of its own ([Vertical retrace](#vertical-retrace)) |
| `--hle`, `--jit` | venice HLE for a `cp.u` / `ge.u` pair it knows, the default ([re-hle.md](re-hle.md)); `--jit`: venice JIT for every image |
| `--vof FILE[,FILE]` | With `-G`: the DG2 EEPROM holds SGI's video format FILE (`dg2/vof/<name>.u`) instead of 1280x1024_60 as IRIX's installer writes it, and the window, scan-out, cursor and retrace follow it ([The DG2 EEPROM](#the-dg2-eeprom), [re-display.md](re-display.md#video-formats-vof)) |
| `--rms N[,N]` | With `-G`: N RM boards, 1 (the default), 2 or 4: the XMAPs report them ([VC bus and the DG2](#vc-bus-and-the-dg2)), and the raster's tiles and fill blocks are 80 N pixels wide ([re-raster.md](re-raster.md#tiles-pixel-sizes-and-the-rm-count)) |
| `--rmtype T[,T]` | With `-G`: the RM boards' type, 4 (RM4, the default) or 5 (RM5), every RM of a pipe the same: the RM chains' JTAG type bits read it ([JTAG](#jtag)), and texture memory is two banks of 2^19 or 2^21 words ([re-raster.md](re-raster.md#texture-memory-and-the-rm-type)) |

The other RealityEngine options (`-K`, `-L`, `-f`, `-l`, `-N`, `-m`, `-J`, `-j`, `-k`) are
in the header of [host/b2r.asm](../host/b2r.asm) and in the documents they name.

The host calls each of these for every pipe: `mpg_init` once, after setting `g_ge8prom` /
`g_ge8prom_size` / `g_mpg_trace` ([:4484-4514](../host/b2r.asm#L4484)), `mpg_vsync` and
`mpg_service` after every round (the retrace once it is due; the end of the GE's hold, and with
the pipe thread its queued stores), and `mpg_finish` at exit, which flushes and closes the trace
([:5596](../host/b2r.asm#L5596)).

### The MPG trace

The format is in [sys/mpg.asm:285](../sys/mpg.asm#L285). Records are 8 bytes, little-endian,
buffered 1 MiB at a time:

```
u32  kind << 28 | be << 24 | offset (24 bits)      u32 data
```

| Kind | Record | offset | be | data |
|---|---|---|---|---|
| 1 | FIFO store | offset within the FIFO (tag << 3) | store byte enables (0xf for words from 3-way / IDMA) | the word |
| 2 | register write | register offset | byte enables | value written |
| 3 | register read | register offset | 0xf | value read |
| 4 | VC bus write (CPU) | VC address | 0xf | value |
| 5 | VC bus read (CPU) | VC address | 0xf | value read |
| 6 | GE MPG-side store | GE register \| high word << 8 (address bit 2) | 0xf | value (traced at the store, before the queue) |
| 7 | GEF interrupt sent | 0x50 | 0xf | the config (traced when the queue sends it) |
| 8 | 3-way special write | its halfword | 1 for an end write | its physical address; the words it moves follow as kind 1 records |

`be` uses `r3k.inc` host lanes. The IDMA list command (p.hi FF) and its config are not traced; the
words the IDMA feeds are traced as kind 1 at offset 0.

Readers:

- `python tools/re/mpgtrace.py trace` prints record counts, register traffic per offset, and the
  FIFO command stream (tag names u.lo / u.hi / p.lo / p.hi, runs of identical shape collapsed).
  `mpgtrace.records(path)` yields `(kind, be, offset, data)`; `fifo_commands(path)` groups FIFO
  stores into `(tag, [command word, data...])`.
- `build/repipe.exe trace golden.bin [--rast x.rast]` replays the trace through the reference CP and
  GE models ([re.md](re.md)); `build/rerast.exe x.rast out.png` draws it. It uses kind 1 (FIFO),
  kind 2 at 0x008 with bit 0 (RESET) and kind 4 (VC writes, for the colormap). It takes the GE count
  from the first kind 3 read of 0x758 (bits 2:0) or, in an Onyx's trace, of 0xa818 (bits 6:4); 1 GE
  when there is none. It ignores kinds 6-8: the
  3-way words appear as kind 1 anyway, and the GE's MPG-side effects are regenerated by the model.
- `build/getest.exe -t trace out.bin` replays the same trace through `gfx/pipe.asm` for comparison
  with `repipe`.
- `build/tracescan.exe trace` lists the commands and the VC writes with their byte positions, fast
  enough for a whole session (2-3 GB/s), and `build/getest.exe -r trace out.rast` writes the raster
  stream through the JIT ([tools.md](tools.md#working-from-a-long-session)).

## Evidence

**Known (documented, or stated by Ty):**

- Pipe 0 = MP Bus slot 12, pa 0x17000000 (Ty). Pipe 1 = slot 13, pa 0x17400000, and its interrupt
  ids (IRIX's `venice_edtinit`, CONFIRMED 2026-12-10).
- The pipe in bit 6 of a 3-way halfword, and the count in bits 5:0 (IRIX's X server and GL
  libraries, CONFIRMED 2026-12-10).
- Register offsets, names and fields: `venice_mpg.h`. This covers BOARD_ID 0x740ee, the interrupt
  config layout, UBUS_STATUS bits and GE count codes, ODMA_COUNT bit 23, IDMA_CNTL fields, JSEL
  values, the FIFO at 0x2000 and the user map sizes.
- Vectors and IDMA config layout: `venice.h`.
- Writable / reset masks: the ide's `MPGRegs` table. PIO_regs passes all 8 subtests (Ty's notes).
- The 3-way trigger, status bits, special writes and line transfer: Ty and the patent.
- GE8 EEPROM access protocol and header: the IP15 PROM (Ty's notes).

**Checked by software:**

- The IP15 PROM finds the board, passes the EEPROM checksum, loads the textport ucode and reaches
  the System Maintenance Menu, with the logo under `console=G`.
- IRIX `gfxinit` loads `cp.u` / `ge.u`. The kernel receives ALIVE and PRINTF through ODMA and the
  GEF interrupt.
- The X server runs with the retrace interrupt, DG JTAG and 3-way.
- ide: PIO_regs, PIO_PIO, PB_PIO, PB_dram_PIO, ODMA, ODMA_swap, IDMA_PIO and CP2_func pass (Ty's
  notes, "survey9"). GEF_PIO OUTCTL, GEF_ODMA, GE_intr FIFO marks, IDMA_ODMA and I860_func failed in
  the same survey; GEF_PIO Walk OUTCTL has passed since 2026-10-29 (Ty's notes). MPG1_func (Packer,
  Converter, Pack Convert, GEF to CP) passes since the packer and 64 `G_FEED_CP` words
  (2026-11-02, `build/old/p4/pack3_drive.txt`).
- The replay of a live run's trace draws the same screen as the live emulator (0 px;
  `tools/re/README.md` check 5).

**Inferred / fitted:**

- The FIFO tag layout as the CP's dispatch index (cpdisasm / the kernel).
- The GE MPG-side register meanings (0x50, 0x60-0x63) from `ge.u` and the kernel. Their names are
  SGI's (`ge_g.h`, `ge_mpg.h`, `ge_gef.h`: CONFIRMED, compared 2026-11-29).
- The ODMA save registers (`G_ODMA_OFFSET_SAVE`, `G_ODMA_COUNT_SAVE`, `MPG_ODMA_TABLE_SAVE`:
  0x67-0x69) send the other set's register as a data word, from three `ge.u` users and the kernel's
  PICKFEED handler ([re-pick.md](re-pick.md)). chess's clicks work live with it. The GEs' context
  save bears it out (read in 6.5.22's `fcg_ge.u`, 2026-12-23): with a buffer open it sends the
  offset's and the count's to the kernel, and the restore writes the two back as offset and count
  ([re-hle.md](re-hle.md#an-open-buffer-over-a-switch)).
- RESET keeping the CP's ucode.
- The DG2 Xilinx DONE bits, and the RM-present values 0xe.

**Guesses in the code:**

- The 3-way halfword's command byte and the line rule. (SGI's three_way_pio(1), read 2026-12-26,
  confirms that the MPG swallows a command of 0, and pipe 0's a transfer meant for pipe 1.)
- The 60 Hz retrace rate.
- The ODMA overrun interrupt. (That the words past the count are dropped is CONFIRMED: odma(1)'s
  table for the Word Count test.)
- `G_ODMA_LITTLE` not being swapped by `G_ODMA_SWAP`.
- `G_ODMA_OFFSET_SAVE` as the other set's position (not the offset first written);
  `MPG_ODMA_LITTLE_SAVE` as the LE bit.
- The high word of a 64-bit register store being ignored.
- The ODMA queue and its hold until the host's clear.
- The IDMA list flag bit, count in entries, sequence-id counting and instant transfer.
- The DG2 EEPROM contents (header high half 0, window 0x8000-0x9fff).
- The DG chain's BYPASS-like 32-bit delay.
- `G_FEED_CP`'s entry format.
- The MPG read latency (`BOARD_IO_EXTRA`, unlabelled).

**Not modelled:**

- FIFO depth, watermarks, backpressure and the FIFO interrupts (`VENICE_FIFO_LENGTH` 255, hiwater
  190, lowater 4 in `venice_mpg.h` are unused).
- VIDEO1.
- MPG-side 0x32-0x3f, 0x4a and 0x70, `GEF_OUTCTL` / `GEF_ENDPKT` (0x72 / 0x74).
- The GE and TB JTAG chains, and the RM chains but for their type bits (`.jt_rm`).
- Stopping an IDMA; IDMA_CNTL's forced CP command.
- The FCG is not this page's: [ip19.md](ip19.md).
- Any MPG timing.

## Open questions

Open questions and code/comment disagreements:

- **RESET and the current ODMA set.** `odma_reset` clears the second ODMA set but leaves the current
  list and position (`odma_list` / `odma_pos`) as they were. ODMA_COUNT itself is reset through
  `regtab`. Whether the hardware resets them is unknown.
- **RESET and GE DRAM: the emulator and the reference model differ.** On RESET `pipe.asm` keeps GE
  DRAM. The model (`pipe.c`) makes fresh GEs, with fresh DRAM. The model and `getest -t` agreed on
  all 7 traces (Ty's notes, 2026-10-31), so no trace so far depends on it.
- **p.hi F7: the emulator and the reference model differ.** The model rebuilds its CP from the image
  on the next command, resetting CP state. `pipe.asm` only writes CP RAM and stops a running
  handler.
- **JTAG chain mask.** `.jt_tms` / `.jt_data` compare `0x748 & 0x7c` with the DG select 0x10. Bit 6
  is `MPG_CTL_JTAG_TESTMODE` in `venice_mpg.h`, so a DG scan with test mode set would not be
  recognised. The header describes the select as bits 6:4 | 3:2.
- **`MPG_ID`.** The model returns 1. `venice_mpg.h` gives 1 for `MPG1_B` and 0 otherwise. Which MPG
  revision the PROM or kernel expect is not stated.
- **`MPG_GEF_CNTL` (= UBUS_ADDR0, 0x740).** The PROM writes 4 there before RESET. Its meaning as a
  GEF control is unknown and not modelled.
- **Where the real GE waits** in the GEF message protocol, which the ODMA queue stands in for.
- **The MPG interrupt destination field** is a CPU number: 5.3's `venice_idma` takes it for an
  IDMA's interrupt from the byte at 0xFFFFA01F, in the page each CPU has for itself (CONFIRMED; that
  the byte is the CPU's own number: INFERRED), and GE DEACT messages have been seen routed to CPU 1
  (0x11d0).

- **SGI's `ge_g.h`, `ge_mpg.h` and `ge_gef.h`** (IRIX 6.0 `gl_dev`, `usr/include/VENICE/`; copies in
  `build/re/ucode_versions/include_VENICE_1101386936/`, not in git) name the MPG-side registers as
  the GE sees them, and none of their meanings contradicts the model. 0x2d-0x2f and 0x3d-0x3f load
  and save the state of a packer that was interrupted (INFERRED 2026-12-26 from the FCG's names for
  the same six, 0x27-0x29 and 0x23-0x25: `FCG_PACKER_STATE`, `FCG_PACKER_STATE_SAVE` ..., where
  `FCG_PACKER_CTRL`, 0x35, is another register); the diagnostics call 0x3d PackerCtrl. Still open:
  what the others that nothing stores do (`MPG_VCBUS_PUSH`, `GEF_TBUS_START`; `GEF_OUTCTL` and
  `GEF_ENDPKT`: [re-gef.md](re-gef.md) "Open questions").

IRIX's side of the MPG (the driver's interrupt handlers and time-outs, its DMA requests, the context
switch) is described in the manual, [Chapter 16](manual/16-driver.md), and the host's registers in
[Chapter 3](manual/03-mpg.md) and [Appendix A](manual/a-registers.md).

## Sources

- Code: [sys/mpg.asm](../sys/mpg.asm) (the MPG: register file, command FIFO entry, GE8 and DG2
  EEPROMs, VC bus, JTAG (the DG chain, the RM chains' type bits), ODMA, IDMA, the packer, GEF and
  retrace interrupts, 3-way and pseudo 3-way intake, the `-g` trace; its header is the
  register-level description),
  [gfx/pipe.asm](../gfx/pipe.asm) (the pipe behind the FIFO: CP ucode load, FIFO to CP or venice
  HLE, MPG RESET, GE output routing, `G_FEED_CP`, raster readback, the pipe thread),
  [sys/node.asm](../sys/node.asm) (routes MP Bus IDs 12 and 13 here; the per-CPU 3-way state machine
  that calls `mpg_3way`), [sys/ip17.asm](../sys/ip17.asm) (the IP17's pseudo 3-way, `p3way_store`),
  [host/b2r.asm](../host/b2r.asm) (the options; calls `mpg_init`, `mpg_vsync`,
  `mpg_service` and `mpg_finish`).
- The trace and the model: [tools/re/mpgtrace.py](../tools/re/mpgtrace.py) (the trace reader),
  [tools/re/repipe/pipe.c](../tools/re/repipe/pipe.c) (the reference model's replay of the same
  path), [tools.md](tools.md) (`tracescan`, `getest -r`).
- IRIX 5.3's headers: `sys/venice_mpg.h` (MPG register offsets and fields),
  `sys/venice.h` (interrupt vectors, IDMA config, kcomm, odma/idma vectors),
  `venice_fcg.h` (RE2's FCG). SGI's GE-side names: IRIX 6.0 `gl_dev`'s `usr/include/VENICE/`
  `ge_g.h`, `ge_mpg.h`, `ge_gef.h` (copies in `build/re/ucode_versions/include_VENICE_1101386936/`,
  not in git; compared 2026-11-29); the CP commands' names in the microcode report,
  `build/re/ucode_versions/REPORT.md` Appendix A (INFERRED).
- SGI's software read: the IP15 PROM, the IRIX kernel's `venice.a` (`venice_edtinit`,
  `venice_video_intr`, `venice_get_dg2_eeprom`, `VenMapGfx`), `gfxinit` (`mpg_jt_*`,
  `venice_dg_present`), the RE ide diagnostics (`ide.diags.IP5.RE`: `MPGRegs`, `MPGGEFRegs`),
  the X server's `re.so`, libGL, IRIX 6.2's `flashprom` and `venice_set_dg2_eeprom` (Ty's notes
  and IDA).
- US patent 5,261,074 (the 3-way transfer).
- Related documents: [re.md](re.md) (overview), [re-cp.md](re-cp.md), [re-ge.md](re-ge.md),
  [re-gef.md](re-gef.md), [re-raster.md](re-raster.md), [re-display.md](re-display.md),
  [re-hle.md](re-hle.md), [re-pick.md](re-pick.md), [re-threads.md](re-threads.md#the-pipe-thread),
  [re-threads.md](re-threads.md#the-ges-on-workers), [ip17.md](ip17.md), [l2.md](l2.md) (write
  buffers and the 3-way trigger), [sbcc.md](sbcc.md) (interrupt delivery), [system.md](system.md).
