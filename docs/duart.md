# SCN2681 DUARTs (`sys/scn2681.asm`)

The Signetics SCN2681 dual UARTs on every Power Series and IRIS Crimson CPU board: up to three per
CPU, the console line to the host's stdin/stdout, the keyboard and mouse lines, the
counter/timer. The model is [sys/scn2681.asm](../sys/scn2681.asm); the host console's side is in
[host/b2r.asm](../host/b2r.asm) and [sys/log.asm](../sys/log.asm).

## Status

As of 2026-12-30:

- **Modelled:** each chip's two channels with 3-byte receive FIFOs, the four channel modes, the
  status and interrupt registers, the command register, the counter/timer. Transmission is
  instantaneous and baud rates are ignored.
- **Connected:** CPU 0's DUART1 channel A (the console, host stdin/stdout), CPU 0's DUART0
  channel A (the IRIS keyboard) and channel B (the IRIS mouse). Every other line is connected to
  nothing.
- **Boards:** DUART0 and DUART1 on every board; DUART2 only on the IP17
  (`BOARD_HAS_DUART2` = 1 in [sys/boards/ip17.inc](../sys/boards/ip17.inc)).
- **Checked:** the PROM's UART test (local loopback) passes; the console carries the PROM, the IO3
  monitor, sash, ide and IRIX through install and multi-user use; the IRIX keyboard and mouse
  drivers run the X server's input through DUART0 ([input.md](input.md)). The same keyboard and
  mouse lines serve IRIX 6.2 on the IP17 ([ip17.md](ip17.md), 2026-11-14).
- **Not modelled:** baud rates, parity and framing, break, the input and output port pins,
  transmitter timing (Not modelled, below).

## Role

Every IP5/IP7/IP9/IP13/IP15/IP17 CPU board carries three SCN2681 DUARTs, all CPU-local, with their
interrupt outputs ORed onto Int1 together with SBCC level 1 (Ty, authoritative). The crystal X1 is
the standard 3.6864 MHz, the same frequency as the 8254's CLK2 on IP5-IP15 (Ty).

By the placement below, a two-CPU board's three are DUART0 on its first (even) CPU and a DUART1
on each CPU; a single-CPU board's CPU has DUART0, DUART1 and DUART2.

## Placement

| DUART | PA window | Present on | IRIX use |
|---|---|---|---|
| DUART0 | 0x1f800000-0x1f8000ff | the even-ID CPU of each board (the "first" CPU) | keyboard (A) and mouse (B), on CPU board 0 |
| DUART1 | 0x1fa00000-0x1fa000ff | every CPU | console (A) on CPU 0 |
| DUART2 | 0x1f400000-0x1f4000ff | single-CPU boards (IP9, IP17) only | |

Placement is Ty's ([sys/scn2681.asm:5-7](../sys/scn2681.asm#L5)). `node_init` gives DUART0 to even
CPU ids and DUART1 to all ([sys/node.asm:204-226](../sys/node.asm#L204)). DUART2 is only on a board
with `BOARD_HAS_DUART2`, which is 0 for the whole IP7 family (`sys/boards/ip7family.inc`) and 1 on
the IP17; a 4D/310 (IP13 with one CPU) probably had no DUART2 either (Ty). An access to a window the
CPU doesn't have is "unknown": reads 0, writes dropped, both logged
([sys/node.asm:1000-1045](../sys/node.asm#L1000)). Ty's guess for the real hardware is that it
"likely does nothing"; the real behaviour is unknown.

## Registers

IRIX `struct cn_reg` (pasted by Ty): 16 byte registers at a 16-byte stride, register n at offset
`n * 0x10`, each the byte at offset 0 of its block, so data bits 31:24 (the same lane as the 8254).
RS3:RS0 = pa[7:4] is an **inference** ([sys/scn2681.asm:7-8](../sys/scn2681.asm#L7)). The read /
write register names are from the 2681 datasheet as remembered, not checked against a document in
the repo (Ty's notes).

| n | Read | Write | cn_reg | Model |
|---|---|---|---|---|
| 0 | MR1A / MR2A | MR1A / MR2A | `cnc_mode` | pointer: first access MR1, then MR2 (reads advance it too); CR command 1 resets it |
| 1 | SRA | CSRA | `cnc_stat` / `cnc_clockselect` | SR derived (below); CSR stored, ignored |
| 2 | (BRG test) | CRA | `cnc_cmd` | reads 0; commands below |
| 3 | RHRA | THRA | `cnc_data` | FIFO pop; transmit |
| 4 | IPCR | ACR | `cn_inport_change` | IPCR = deltas << 4 \| IP3:0, clears ISR[7]; ACR stored (a change of bits 6:4: the C/T caught up, then counting from the change) |
| 5 | ISR | IMR | `cn_isr` | ISR derived; IMR stored |
| 6 | CTU | CTUR | `cn_ctupper` | live count high byte; preload high |
| 7 | CTL | CTLR | `cn_ctlower` | live count low byte; preload low |
| 8-11 | channel B: MR, SR/CSR, CR, RHR/THR | | | as 0-3 |
| 12 | reserved | reserved | `cn_snipe` | reads 0 |
| 13 | IP | OPCR | `cn_inport` | IP reads `ip \| 0xc0` = 0xff; OPCR stored |
| 14 | start counter | set OP bits | `cn_startcount` | |
| 15 | stop counter | reset OP bits | `cn_stopcount` | |

Reads return the byte in bits 31:24 ([sys/scn2681.asm:328-456](../sys/scn2681.asm#L328)). A write
is taken only if its byte enables include byte 0 (`BE_LANE3`), i.e. a byte store to the register
address or a word store ([sys/scn2681.asm:453-628](../sys/scn2681.asm#L453)). Registers 8-11
decode like 0-3 but act on channel B; 4-7 and 12-15 exist once per chip.

### Status register (SR)

`chan_sr` ([sys/scn2681.asm:205-221](../sys/scn2681.asm#L205)):

| Bit | Meaning | Model |
|---|---|---|
| 7:4 | received break, framing, parity, overrun | from `err`; only overrun (0x10) is ever set |
| 3 | TxEMT | always 1 |
| 2 | TxRDY | 1 while the transmitter is enabled |
| 1 | FFULL | FIFO holds 3 |
| 0 | RxRDY | FIFO not empty |

### Command register (CR)

Bits 6:4 ([sys/scn2681.asm:517-575](../sys/scn2681.asm#L517)): 1 reset MR pointer; 2 reset
receiver (disable, empty the FIFO, clear overrun); 3 reset transmitter (disable); 4 reset error
status; 5 reset break-change interrupt (clears ISR bit 2 or 6); 0, 6, 7 (start/stop break): nothing.
Then bits 1:0 = 01 enable / 10 disable the receiver, bits 3:2 = 01 enable / 10 disable the
transmitter.

### Interrupt status (ISR) and the interrupt line

`duart_isr` ([sys/scn2681.asm:223-259](../sys/scn2681.asm#L223)):

| Bit | Source | Model |
|---|---|---|
| 0 | TxRDYA | SR A bit 2 |
| 1 | RxRDYA, or FFULLA when MR1A bit 6 is set | |
| 2 | channel A break change | latched (`isrx`), never set |
| 3 | counter ready | latched by the C/T |
| 4 | TxRDYB | |
| 5 | RxRDYB / FFULLB (MR1B bit 6) | |
| 6 | channel B break change | latched, never set |
| 7 | input port change | latched, never set (no IP deltas) |

After every register access, receive, and tick, `duart_irq` sets `node_t.isrc` bit `ISRC_DUART0 <<
index` iff `ISR & IMR` != 0, then `node_update_pins` folds it into Int1 (`PIN1_SRC` = SBCC level 1
| DUART0 | DUART1 | DUART2, [sys/sys.inc:233-240](../sys/sys.inc#L233)). See
[cpu-board.md](cpu-board.md) for the pin wiring.

### Channel modes (MR2 bits 7:6)

| Mode | Transmit (THR write) | Receive (line) |
|---|---|---|
| 0 normal | to the line | from the line |
| 1 automatic echo | CPU writes dropped | received bytes go to the FIFO and, on the console line, are echoed to stdout |
| 2 local loopback | into the channel's own FIFO if the receiver is enabled (overrun if full) | the line is disconnected: `duart_rx` refuses |
| 3 remote loopback | CPU writes dropped | from the line |

The PROM's UART test uses local loopback ([sys/scn2681.asm:35-36](../sys/scn2681.asm#L35)).

### Counter/timer

ACR bits 6:4 select the C/T mode and source (`ct_div`,
[sys/scn2681.asm:93-115](../sys/scn2681.asm#L93)): values 4-7 are timer mode; 6 = X1, 7 = X1/16
(timer), 3 = X1/16 (counter). The other sources (IP2, the transmitter clocks) produce no ticks. X1
ticks are derived from the device clock (the CPU's cycle count, or host time with the window:
[system.md](system.md) 4.1): `ticks = clock * g_tick_mul >> 32`, `g_tick_mul = (3686400 << 32) /
g_cpu_hz` ([sys/sys.inc:171-175](../sys/sys.inc#L171),
[sys/machine.asm:551-556](../sys/machine.asm#L551)). X1 is 3.6864 MHz on every board, the IP17
included.

- **Start** (read register 14): the C/T (re)starts from now with the preload `CTUR:CTLR` (0 means
  65536); ISR[3] clears.
- **Timer mode** (`ct_update`, [sys/scn2681.asm:128-202](../sys/scn2681.asm#L128)): a square wave
  of period 2P; ISR[3] sets once per full period; the count read back reloads every P
  (`P - clocks mod P`).
- **Counter mode**: counts down from P; ISR[3] sets once when it reaches terminal count; the count
  read back keeps wrapping (`(P - clocks) & 0xffff`).
- **Stop** (read register 15): clears ISR[3]; stops a counter, but timer mode keeps running.
- Stopped: CTU/CTL read the preload.
- **A change of settings** (an ACR write that changes bits 6:4, a CTUR or CTLR write of a new
  value: `ct_change`): the C/T is first caught up under the settings it had, and a running C/T
  then starts counting afresh from the write with the new ones. GUESS: whether the chip finishes
  the period it is in with the old preload first isn't known (no datasheet checked).

`duart_tick`, called for each present DUART from `node_tick` after every round, runs `ct_update`
and `duart_irq`, so the C/T interrupt is seen within one round (a quantum: [system.md](system.md) 3.5).

### Not modelled

Baud rates (CSR and the ACR's baud-rate set are stored and ignored), parity and framing (the
keyboard's odd parity is not checked), break, the input port (IP5..IP0 read 1: **GUESS**, pulled
up and never changing), the output port's pins (OPCR and OP are stored only), transmitter timing
(TxRDY never drops, TxEMT always 1), and the BRG test registers.

## Lines and the host console

`dch_t.port` says what a channel's line is connected to
([sys/sys.inc:316-317](../sys/sys.inc#L316)): `duart_init` sets 1 (the host console) on CPU 0's
DUART1 channel A and 2 (the keyboard) on CPU 0's DUART0 channel A
([sys/scn2681.asm:63-83](../sys/scn2681.asm#L63)).

| Line | Transmit goes to | Receive comes from |
|---|---|---|
| CPU 0 DUART1 A (port 1) | `con_putc` (stdout) | `poll_input` (stdin) |
| CPU 0 DUART0 A (port 2) | `kbd_tx` (keyboard control bytes) | `kbd_poll` |
| CPU 0 DUART0 B (port 0) | dropped | `mouse_poll` |
| every other line | dropped | nothing |

The console: the PROM's putc polls 0xbfa00010 (SRA) and writes 0xbfa00030 (THRA)
([sys/scn2681.asm:25-26](../sys/scn2681.asm#L25)); the IRIX keyboard/mouse assignment is from IRIX
duart(7) (code comment). DUART1 B (the "remote" UART of the `console` NVRAM variable) is
unconnected.

**Output.** `tx_out` hands each transmitted byte to `con_putc`, which buffers it (64 KB) in
[sys/log.asm:165-174](../sys/log.asm#L165); the buffer is flushed to stdout when nearly full, every
`IO_CYCLES` (256,000 cycles of CPU 0), and at exit. The log (stderr) is a separate stream.

**Input** (`poll_input`, [host/b2r.asm:2698-2785](../host/b2r.asm#L2698)), called every
`IO_CYCLES` of CPU 0, offers at most one character to CPU 0's DUART1 channel A:

- stdin a console: `input_init` sets `ENABLE_PROCESSED_INPUT` only (raw keys, Ctrl-C still stops the
  run); key-down events with a nonzero ASCII character are taken.
- stdin a pipe: non-blocking (`PeekNamedPipe`); a disk file or other character device: `ReadFile`
  of one byte. In both, LF becomes CR ("a line from a pipe ends in CR for the guest").
- End of input sets `in_eof`; with `-e` it ends the run (tools/drive.py's `stop`, [tools.md](tools.md)).

`duart_rx` returning 0 (receiver disabled, local loopback, or FIFO full) leaves the character in
`in_pending`, offered again at the next poll: flow control instead of overruns. So the console
never loses input, at a rate of at most one character per poll.

## Emulator interface

| Symbol | Contract | Called by |
|---|---|---|
| `void duart_init(node_t *, u32 index)` | power-up state, `present` = 1, `ip` = 0x3f, line connections | `node_init` |
| `u32 duart_read(node_t *, u32 index, u32 pa)` | register `(pa >> 4) & 15`; byte in bits 31:24 | node.asm `lr_duartN` |
| `void duart_write(node_t *, u32 index, u32 pa, u32 data, u32 be)` | ignored without `BE_LANE3` | node.asm `lw_duartN` |
| `void duart_tick(node_t *, u32 index)` | C/T catch-up and interrupt | `node_tick` |
| `u32 duart_rx(node_t *, u32 index, u32 channel, u32 byte)` | a byte arrives on a line; 1 = taken, 0 = refused (keep it and offer again) | `poll_input`, `kbd_poll`, `mouse_poll` |

State lives in `node_t.duart[3]`, so each CPU's chips are separate. On one host thread everything
runs on the emulator thread; with a thread per CPU the CPU threads' register accesses and
the system thread's ticks and host side hold the device lock ([cpu-threads.md](cpu-threads.md)).
The window thread never calls in (it fills rings that `kbd_poll` / `mouse_poll` drain,
[input.md](input.md)).

Tracing: `-t` logs every DUART access; `-U` (`TRACE_DUART`) logs register writes, RHR reads
(node.asm's `lr_duart`), each `duart_rx` ("duart rx XX taken, fifo N imr M" or "... refused: rxen E
fifo N imr M"), the keyboard's configuration requests and the mouse's button changes.

## Evidence

| Claim | Class |
|---|---|
| Three DUARTs per board, windows, which CPU has which, Int1 wiring | Known (Ty) |
| X1 = 3.6864 MHz | Known (Ty) |
| `cn_reg` layout, 16-byte stride | Known (IRIX, pasted by Ty) |
| RS3:RS0 = pa[7:4] | Inference |
| Read/write register names | From memory of the datasheet, unchecked |
| Console on DUART1 A | Inferred from the PROM's putc |
| Input port pulled up | GUESS |
| Absent-DUART accesses read 0 | Ty's guess; real behaviour unknown |

## Open questions

- Which software, if any, uses the DUART counter/timer; its model has not been checked against a
  test that measures it.
- Real transmit timing and baud rates are ignored; a guest that measured character times (none
  seen) would see an infinitely fast line.
- The keyboard runs at 600 baud with odd parity and the mouse at 4800 8N1 on real hardware; the
  model delivers their bytes as fast as the FIFO takes them ([input.md](input.md)).

## Sources

- [sys/scn2681.asm](../sys/scn2681.asm): the DUART model.
- [sys/sys.inc](../sys/sys.inc): `dch_t` (a channel), `duart_t` (a chip), `node_t.duart[3]`,
  `ISRC_DUARTn`, `PIN1_SRC`; [sys/machine.asm](../sys/machine.asm): `g_tick_mul`.
- [sys/node.asm](../sys/node.asm): which CPU has which DUART, the windows, ticking, interrupt pins.
- [host/b2r.asm](../host/b2r.asm) `input_init`, `poll_input`; [sys/log.asm](../sys/log.asm)
  `con_putc`, `con_flush`: the host console.
- [sys/kbd.asm](../sys/kbd.asm), [sys/mouse.asm](../sys/mouse.asm): the devices on DUART0
  ([input.md](input.md)).
- [sys/boards/ip7family.inc](../sys/boards/ip7family.inc), [ip17.inc](../sys/boards/ip17.inc):
  `BOARD_HAS_DUART2`.
- IRIX `struct cn_reg` (pasted by Ty); IRIX duart(7).
