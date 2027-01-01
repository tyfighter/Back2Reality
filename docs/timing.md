# Time: guest time, host time and every delay

How the emulator relates the guest's time to the host's: what the timing has to do, the modes it
runs in, the rules every delay is checked against, and every delay the guest can see, with where
the code follows the rules and where it doesn't. The run loop and the time policy are in
`host/b2r.asm` ([system.md](system.md) 3.5 and 3.7; [cpu-threads.md](cpu-threads.md) "Time"
for `-M`), the device clock is `DEVCLOCK` in `sys/sys.inc` ([system.md](system.md) 4.1), and each
device's delays are in its own module.

## Status

The code follows the rules below except where "Where the code still breaks the rules" says. Decision
(Ty, 2026-12-13): one schedule for the devices and one time policy, as they are described here.

## What the timing has to do

The first four are Ty's (2026-12-13):

1. An idle guest costs the host next to nothing.
2. Guest time keeps the host's: the guest's clock, its sleeps, key repeat and double clicks, the
   speed of its animations.
3. The graphics threads keep working while the CPU works.
4. The CPU runs faster than the machine's wherever that causes no conflict with the above.

And:

5. Guest code that times the CPU against a device still works: the boot PROM's timer test, IRIX's
   calibration of its delay loops, timeouts counted in loop passes. Such code expects the
   machine's ratio of CPU speed to device speed.
6. Runs repeat: the regression and A/B timing need the same run twice (the accurate R3000 core is
   the deterministic reference, [fast-core.md](fast-core.md)).
7. The machine's own times can be estimated: what a 150 MHz Crimson would take (the sgironwail
   port's benchmarks, [ip17.md](ip17.md) "What held shad: the guest, made to nap").
8. The retrace is even and in step with the host's monitor ([re-renderer.md](re-renderer.md)
   "Pacing").
9. A host stall (another program, a game on the same PC) neither loses nor bunches the guest's
   clock ticks: IRIX counts them.

Goals 4 and 5 pull against each other: guest code that compares a CPU faster than the machine's
with a device sees a machine that never existed, so each such place needs its own care (R4).
Goal 1 needs a guess at what the guest is doing (R5).

## The modes

As built ([system.md](system.md) 3.7):

- **Host time** (the window or `--ether`, without `-f`; Decision (Ty, 2026-11-06) in
  [system.md](system.md)). The devices read `g_dev_now`, which `dev_update` moves to the host's
  clock, and the CPUs run as fast as the host lets them; `dev_wait` naps up to 0.5 ms when the
  guest has been quiet, ending at the next thing due on the device clock. Goals 1-4, 8 and 9.
  With `-b` (the retrace at the desktop's refresh, at most 250 Hz) it is the mode for Ty's aim
  for games, Quake, ironwail and ideas: to "run at potentially hundreds of frames per second, but
  have them animated at the correct host-time delta" (Ty, 2026-12-13). `-f` can't give that: its
  guest clock counts cycles, so whatever outruns the machine animates fast. The sgironwail port
  ran timedemo demo1 there at 238.4 frames a second with `-b` at 240 Hz (60.0 without), and a
  `playdemo` kept host time to 2 ms over 74 s (2026-12-13). The retrace sets that rate: the
  guest's own work is 1.1-1.3 ms a frame. Decision (Ty, 2026-12-14): `--ether` puts the devices
  on host time without the window too, since the machines of a real network keep real time: on
  cycle time a headless guest's clock ran 6 times the host's, and IRIX's DHCP client gave up
  before the router answered ([ioboard.md](ioboard.md) "DHCP").
- **Cycle time** (`-f`, or neither the window nor `--ether`). Each node's devices read its own
  CPU's cycles, and the devices off the CPU boards read CPU 0's: one cycle an instruction on the
  R4000 core, at 75 MHz on the IP17 ([r4k.md](r4k.md)), and the R3000 cores' cycle counts on the
  Power Series. With `-G` the pipe runs on the CPUs' thread unless `-H` is given, so the host's
  scheduler stays out of guest time and a run repeats on the accurate core. That costs host time,
  the pipe's work coming after the CPUs' instead of beside it: 6.2's demos under `-f` took 101 s
  instead of 91 on the Crimson (2026-12-13). The guest's clock runs ahead of the
  host's whenever the host is faster; `pace` holds CPU 0 to host time only for 2 seconds after
  window input. Goals 5-7. A run with a RealityEngine always has the window (it ends if the
  window can't be made), so it is on cycle time only with `-f`.
- **A thread per CPU** (the Power Series: the default on host time, `-M` on cycle
  time too): the system thread moves the guest's time, `g_time`, on either clock
  ([cpu-threads.md](cpu-threads.md)).

The device step looks at what is due every round in every mode (`dev_due`), so the modes differ
in what drives the device clock, not in how often anything is looked at.

Proposed, not built: **paced cycle time**, cycle time held to host time all the time, so that the
CPU runs at the machine's rate in real time. It serves goals 2, 5 and 7 together and needs no idle
guess: whenever the guest is ahead the loop sleeps. A guest that never idles would cost the host
75 M instructions a second on the IP17, a fraction of a host core at the page JITs' rates
(INFERRED).

## The Onyx

The Onyx has no 8254 ([ip19.md](ip19.md) "Time"). Its clocks are the Ebus's bus clock (47.6 MHz, 64
bits, every CPU's alike), the comparator on it and each R4400's or R10000's Count, and they change
over from cycles to host time together, when CPU 0 first runs with the kernel's clock interrupt on;
before that the PROMs' tests and IRIX's calibration see the machine's ratio (R4), the clock chip's
seconds included: between two looks at its time the chip goes on as far as the bus clock did
(`rtc_step`, [ip19.md](ip19.md) "Time"). After it:

- The comparator, Count's Compare, the IO4's clock chip and the Ethernet's hold-off are due on the
  device clock, and `dev_wait`'s naps end at the first of them (`ip19_due`), of the retrace and of
  the polls (R1).
- The system controller's line and the parallel port are due on the bus clock; SCSI's delays in the
  CPU's cycles.
- What counts as busy is judged for each CPU ([below](#what-counts-as-busy-r5)), and a CPU that only
  goes round its idle loop is run for one time round in each of its turns.
- A CPU that reads the bus clock stops for the others to catch up, so that no CPU waits a
  microsecond for another that has had no turn ([ip19.md](ip19.md) "Several CPUs").
- With several CPUs and the devices on host time each CPU has a thread of its own from the
  change-over (the default, `--one-thread` turns it off; with `-M` in any case but `-f`, and then
  the devices are on host time without a window too): the CPUs' clocks no longer move in step, so
  cycles can't be the guest's time. The system thread's passes take the place of `dev_wait`'s naps:
  every 0.25 ms, or 1 ms while every CPU is parked, when a parked CPU's Count match comes up to 1 ms
  late and IRIX takes that off its next tick ([ip19.md](ip19.md) "Threads"). Either wait ends at the
  next retrace and at the next thing that the IO4 has due (`sys_due`): a nap, which Windows makes
  1.5 to 2 ms, would let the clock chip's interrupt every 0.98 ms come half as often (R1, R3). What
  is left is Windows' own step: that interrupt comes up to half a millisecond after its time as a
  rule, over 0.6 ms in 1.0 to 1.6% of 16,384, at most 1.3 (IRIX 6.5.22, 4 CPUs on threads, two runs,
  2026-12-21). IRIX 6.5's sound driver has no more than 2 ms for its next look, so the board's sound
  waits for it ([aso.md](aso.md#the-sound)).
- **The bus clock** read by a CPU is worked out from the host's counter at the read, so it has no
  steps (`dev_now`). Count still moves in the device clock's steps, 0.25 ms as a rule: a
  step over a Compare that IRIX is about to write loses no tick ([r4k.md](r4k.md) "No tick lost to a
  step of that clock"), and two reads within a step are equal.
- **The CPUs' speed** (R4). IRIX times each CPU against the bus clock as it starts (CONFIRMED:
  hinv's MHz). While several CPUs wait for each other in that code they read the bus clock over and
  over. Such a read costs its CPU what the hardware's would (`CLOCK_READS`, sys/ip19.asm): if it
  only let the others run on, the clock would go 2.2 times as fast as the cycles, and the CPUs come
  out at 112 MHz. hinv says "24 250 MHZ IP19 Processors". With R10000s it says "24 194 MHZ IP25
  Processors", as SGI's own did ([ip25.md](ip25.md) "The board").

## The rules

- **R1. Every event is due at a stated time, and is handled when it is due.**
  - Events the guest relates to the wall clock are due on the device clock: timer interrupts, the
    retrace, the SmartWatch, the DUARTs' bit rates, input.
  - Events that are only the latency of work may be due in the CPU's cycles instead: a disk
    command, a DMA, the GE's hold on a message while the kernel reads it. With the window up they
    then finish sooner than on the machine, which is welcome and harmless ("a disk faster than
    real", [system.md](system.md) 4.1).
  - Either way an event is handled within a round (4,000 cycles, or 64 µs of a lone CPU's clock) of
    its due time, not at the next host side (`IO_CYCLES`, 256,000 cycles), and no delay is a count of
    rounds, polls or host sides, whose length depends on the mode and the CPU's speed.
  - On cycle time both clocks are the CPU's, so a delay keeps its length in every mode.
  - One exception: the console (`poll_input`) stays at the host side. Its input is a script or a
    person typing, one character every 3.4 or 6.4 ms of guest time is fast enough, and a poll of
    stdin is a system call.
- **R2. One place decides how guest time relates to host time:** `dev_update` and `dev_wait` on
  host time, `pace` on cycle time. A device doesn't decide it for itself.
- **R3. Naps only save host CPU.** Neither the guest's correctness nor its timing may depend on
  them.
- **R4. Guest code that times the CPU against a device sees cycles:** a calibration loop, or a
  timeout counted in loop passes, sees the machine's ratio of CPU speed to device speed (the
  8254's two times, [i8254.md](i8254.md)).
- **R5. One idle rule on every board:** a run with a store or an exception taken is busy, and so is
  one without either, unless the CPU goes in circles or waits in the kernel's delay loop (Decision,
  Ty, 2026-12-16 for programs, 2026-12-18 for the kernel).

Where the code follows them, a new workload can only meet R5's guess: a guest that polls with
stores, or counts while it polls, keeps a host core busy on host time, which changes neither what
the guest computes nor what its clock says. (A kernel that searches for 32,000 cycles without a
single store must not nap: 6.5.22's `venice_texActivate` does so through 63% of a game's frames with
many textures, [ip19.md](ip19.md) "Several CPUs".)

## The cadences

Everything time-driven in the run loop happens at one of these:

| Cadence | How often | What runs |
|---|---|---|
| A round | `QUANTUM` = 4,000 cycles of each CPU: 100 µs at 40 MHz; a machine's only CPU, and one with a host thread of its own, 64 µs if that is more (`QUANTUM_US`) (`-Q` sets it once CPU 0 is past `-A`) | the CPUs' runs; the device step (the next two rows); `node_tick` (each 8254, each DUART, the pins), `io_tick` (SCSI, the IO board, the LANCE), `mpg_service` (the end of the GE's hold; with `-H` the GEs' queued stores) |
| The device step's looks (`dev_due`) | every round, on either clock | each pipe's retrace once it is due (`mpg_vsync`); a poll of the mouse and of the keyboard every ms of the device clock (`POLL_TICKS`) |
| The device clock's step | `DEV_CYCLES` = 8,000 cycles of CPU 0, on host time only | every 4th: `dev_wait`; then `dev_update` |
| A host side | `IO_CYCLES` = 256,000 cycles of CPU 0: on cycle time 3.41 ms at 75 MHz, 6.4 ms at 40 MHz; on host time from under 1 ms (flat out) to 16 ms (napping) of host time | `poll_input` (the console), `con_flush`, `log_flush`, `gfx_tick`, `ctl_tick` (what the control thread asks: a disc, the size of IRIX's desktop), `media_tick` (the CD-ROM drives' discs), `copy_tick`, `share_tick`, `irixfix_tick`, `pace` |
| `-M`: a system pass | 0.25 ms of host time apart (`SYS_WAIT`); back to back while every CPU is idle and nothing is in flight: on cycle time always, on host time only while the disk is busy | `dev_update` (host time), `dev_due`, `node_tick`, `io_tick`, `mpg_service`, `mt_time` |
| `-M`: a host side | every `IO_CYCLES` of `g_time`, or 2 ms of host time | as the host side, with `pace_mt` |
| `-M`: `IDLE_STEP` | 5 ms of guest time (`BOARD_CPU_HZ / 200`) | an idle CPU's clock moves in these steps, its node ticked between; a running CPU ticks its own node this often |

## Every delay

From the code. "Window" is host time (also `--ether` without the window) and "`-f`" cycle time; `-M`
is noted where it differs. The last column says which rule an item breaks, or "follows".

### Timers and clocks

| What the guest sees | Clock, and when it is looked at | Window | `-f` | Rules |
|---|---|---|---|---|
| 8254 counts and latches (`sys/i8254.asm`) | the chip's clock (next rows), caught up at every access, every acknowledge and every round | moves with the device clock, a device step at a time: two latches within a step read the same count | exact to the cycle | R1 on host time (the device clock's steps) |
| 8254 timer 0 and 1 interrupts | latched at the next catch-up after the edge: the round's `node_tick`, or an acknowledge, which catches up before it clears; edges between two catch-ups latch once | up to a device step and a round late; `dev_wait`'s naps end at the next edge (`pit_due`); after a host stall the clock moves 2 ms a step, so a timer at 500 Hz or more loses edges | up to a round late (53 µs at 75 MHz, 100 µs at 40 MHz); a `-Q` of a whole period loses ticks | follows, but for the device clock's steps; with `-M` up to `IDLE_STEP` (5 ms) late on cycle time (R1) |
| The 8254's two times | per chip: a control word for counter 2 puts it on cycles, an acknowledge of timer 0 on host time. On every board an acknowledge with Status.BEV set (the boot PROM) doesn't count; and CPU 0's chip is on cycles again once the boot PROM runs again (`pit_prom`) | it decides more than the chip: `dev_wait` naps only once CPU 0's chip is on host time, the IP17's Count follows it, and whoever closes the window is asked first (`os_up`) | never switches | R2 |
| The R4400's Count (`sys/ip17.asm ip17_count`) | the device clock while CPU 0's 8254 is on host time, else the CPU's cycles; switched at a run's start | constant through a run, moving with the device clock: not a cycle counter, so code timing its instructions with it reads 0 or the host's ratio, and a loop of the kernel's without stores measures naps | exact | R2; R4 on host time |
| Compare (IP17) | on cycles in the core's check limit (up to a JIT block late, 97 instructions, unless `-y`); on the device clock looked at each run's start | up to a run late | exact | follows (IRIX 6.2 only clears Compare: INFERRED, [ip17.md](ip17.md)) |
| The SmartWatch (`sys/ds1216.asm`) | CPU 0's device clock, latched for each read sequence | host time from `t0` | CPU 0's cycles: ahead of the wall while the guest idles; `-h` makes it repeatable | follows |
| The DUART counter/timer (`sys/scn2681.asm`) | X1 from the device clock, caught up at every access and every round; a change of its mode, source or preload applies from the change (`ct_change`; GUESS: the chip may finish the period it is in first) | host time from the first instruction: unlike the 8254 it has no cycles phase | exact | R4 risk (no known user, [duart.md](duart.md)) |

### The run loop

| What the guest sees | Clock, and when it is looked at | Window | `-f` | Rules |
|---|---|---|---|---|
| Interrupt latency (one thread) | `node_tick` and `io_tick` every round | a round, plus up to a device step for events on the device clock | a round, plus the core's overshoot; up to a JIT block on the IP17 unless `-y` | follows; `-Q` changes it |
| An idle CPU skipped (`sys/idle.asm`, `sys/fxidle.asm`; the Onyx's `loop_still` in `sys/ip19.asm`) | its clock moves a quantum; its wake is checked before each quantum. Not while `g_skip_hold` is set (`skip_hold`: cycle time, and the pipe, on a thread of its own, has work in flight, or the shared folders' server a young question) | the same | the same | follows |
| The device step | every round on either clock (`dev_due`); on host time the device clock moves every 8,000 cycles of CPU 0 | the retrace and the polls on the device clock, looked at every round | the same, on CPU 0's cycles | follows |
| `dev_update` | the host's clock, at most 2 ms a step, a lag of more than a minute left out (`DEV_LATE`: the PC has slept); with the Power Series' CPUs on threads a catch-up's steps at least 0.24 ms apart (`dev_gap`) | the one mapping of host time to device time | none | follows R2 (its cadence is its callers') |
| `dev_wait` | every 4 device steps, up to 0.5 ms, ending at the first of the retrace, an 8254's next edge (`pit_due`), the next poll, and (`nap_end`) what the pipe's thread has for the CPUs; not before CPU 0's 8254 is on host time, nor while SCSI, the end of the GE's hold or the answer to a young question to the shared folders' server is pending | a quiet guest's CPU runs 32,000 cycles between naps: about 64 M cycles a second, 1.6 times a 40 MHz machine and 0.85 times the IP17's 75 MHz, a little more where an event ends a nap early (INFERRED); a busy one flat out. An idle 4D/480 desktop: 1.9 % of a host core | none | R4 on host time; R3 holds |
| `pace` | `-f` with the window, for 2 s after window input: at each host side, `Sleep(1)` until CPU 0's cycles are back to host time; when behind, the anchor moves up | none | bursts of a host side, then sleeps of 1 ms or more | R2: a second policy beside `dev_update` (`pace_mt` with `-M`) |
| `-M` system passes (`host/b2r.asm`, `sys/mt.asm`) | `node_tick` and `io_tick` at each pass | 0.25 ms of host time apart; back to back while the disk is busy and every CPU idles; a wait ends at the retrace, and on the Onyx at what its IO4 has due | at host-time intervals, so `io_tick` (SCSI, the IO board's interrupts) has no bound in guest time: a CPU running 1 G instructions a second runs 250,000 cycles a pass, 6.25 ms at 40 MHz (computed) | R1 on cycle time |
| `-M` idle and running clocks | idle clocks follow in `IDLE_STEP` steps; a running CPU ticks its own node every `IDLE_STEP` | | an interrupt can come with the clock up to 5 ms past it; a timer faster than 5 ms merges ticks (INFERRED) | R1 |
| `-M` with every CPU idle | `g_time` and every clock move `IDLE_STEP` a pass | the pass waits `SYS_WAIT` like any other, unless the disk is busy (an idle 4D/480: the system thread 0.7 % of a core) | the next pass comes at once, unless the pipe has work in flight: by design, about 1000 times real time | follows |
| One thread, `-f` with `-H` given | idle CPUs run their quanta while the pipe has work in flight (`skip_hold`: `pipes_busy`, `mpg_waits`, as the `-M` loop asks) | | the pipe's work lands at whatever guest cycle the host's scheduler gives: not repeatable. The test doesn't ask whether every CPU is idle, as `-M`'s does: while one CPU draws, the idle ones run in most rounds (the 4D/480's 3D load: about 5 CPUs a round against 1.7, INFERRED from its counters), so guest time runs slower against host time | R1, R2 (only with `-H` given) |
| The switch to the fast core (`FAST_ROUNDS`) | 256 rounds | | | minor: its length depends on `-Q` (R1) |

### Input and IO

| What the guest sees | Clock, and when it is looked at | Window | `-f` | Rules |
|---|---|---|---|---|
| Console input (`poll_input`) | one character a host side; a console's key-up and Shift records take polls too | one a host side: 0.25-16 ms of host time with the load | 3.41 ms of guest time a character at 75 MHz, 6.4 ms at 40 MHz | R1's stated exception |
| Keyboard bytes and the keyboard's configuration reply (`sys/kbd.asm`) | up to 3 a poll; a poll every ms of the device clock (`dev_due`) | a poll every ms | the same, in guest time | follows (a quick tap's down and up can still come in one poll) |
| Mouse bytes (`sys/mouse.asm`) | up to 3 a poll; a poll every ms of the device clock | blocks 1.62 ms apart (measured 2026-11-30, [input.md](input.md)) | the same, in guest time | follows |
| The mouse's waits counted in polls: `AB_WAIT` 128, `IP_QUIET` 64, `AB_SETTLE` 2, `HM_HOLD` 64, `CROSS_WAIT` 512, `IP_AGAIN` 1024 | polls, one every ms of the device clock; a late poll's next keeps the phase, so N polls take at least N - 1 ms | 64 polls are 63-64 ms of the device clock | the same, in guest time | follows: `IP_QUIET` outlasts IRIX's 20 ms hold, `HM_HOLD` the window's 16 ms |
| The Onyx's SCSI commands (`sys/s1scsi.asm`): 40 µs at 100 MHz + 4 cycles a byte; a selection's time-out 250 µs (Decisions, [ip19.md](ip19.md) "SCSI") | CPU 0's cycles; with the CPUs on threads, those or the device clock's, whichever goes faster (`s1_now`), looked at on its registers' accesses and every round or system pass | at CPU 0's speed, and at least at the machine's, also while the host has no processor for CPU 0's thread | the device clock | R1 and R2 as the next row |
| SCSI command delays (`sys/wd33c93.asm`): 100 µs + 8 cycles a byte; the selection timeout register 02 × 8 ms (GUESSES, [scsi.md](scsi.md)); a reset's interrupt 8 ms after its status can be read (`scsi_tick`, GUESS) | CPU 0's cycles; with the CPUs on threads, those or the device clock's, whichever goes faster (`scsi_now`); looked at on SCSI accesses, on reads of the IO board's interrupt state, and every round | at CPU 0's speed: faster than real, and `dev_wait` doesn't nap meanwhile | the device clock | R1 and R2 in the window, by design ([system.md](system.md) 4.1); with `-M` on cycle time up to 5 ms late while every CPU idles (INFERRED); the 8 cycles a byte aren't scaled by the clock: 9.4 MB/s at 75 MHz, 5 MB/s at 40 |
| The IO board's interrupts | each round, at once after SCSI and register writes, and SCSI caught up before a read of `INTMASK` or of a live vector (`scsi_now`) | the same | the same | follows |
| DUART transmit; the LANCE's INIT and frames; the IO board's DMA | at once | the same | the same | follows (faster than the hardware) |
| The transmitters' interrupts of the Onyx's serial ports (`sys/io4.asm` `scc_empty`, 2026-12-21, [ip19.md](ip19.md#the-serial-ports)) | the cycles of the CPU that wrote: 4,000 after the character, which itself goes at once, or its idle loop; at once if that CPU takes the interrupt itself | some 10 µs; up to a system pass if the CPU goes idle; 10 ms at most | the next round after them | R4: IRIX 6.2's driver counts a character after the store, where the chip's interrupt comes up to 104 µs later |
| The LANCE's transmit ring | polled every round; the chip polls every 1.6 ms ("as remembered", `sys/lance.asm`) | | | R1 by the letter: frames only leave sooner |
| Frames from the host's network (`--ether`, `host/net.asm`, 2026-12-14) | host time: the receive thread queues each as Npcap delivers it, and `lance_tick` hands the queue to the receiver every round | within a round, or within a `dev_wait` nap (up to 0.5 ms) while the guest is quiet: a frame doesn't end a nap (from the code, not measured) | within a round | R1 broken by up to a nap, and R3 with it (rule-break 8); no 10 Mbit/s: frames come as fast as the host has them |
| B2R's own machine on the LANCE's wire (`host/link.asm`, 2026-12-15) | the device clock, or CPU 0's cycles on cycle time: its answers and its timers (acknowledgements 5 ms, retransmission from 1 s) are made in `lance_tick`, every round | at once for an answer to a frame, else within a round or a `dev_wait` nap | within a round | R1 for its timers, so a guest that is stopped or slow runs into no time limit; no 10 Mbit/s, and no time on the wire |
| The shared folders' server (`host/nfs.asm`, 2026-12-15) | host time: a thread takes each question as `lance_tick` has it, and the answer is on the wire at the next round | some 20 µs (8 KB that Windows has in memory) to as long as Windows takes; idle CPUs stay awake for the first 2 ms of a question (`link_pending`) | at whatever guest cycle the host gives it, so a run with a shared folder in use isn't repeatable; idle CPUs run their quanta for the first 2 ms instead of skipping them | R1 by the letter: the latency of work, in host time on either clock; R3 holds |
| The Audio/Serial Option's sound (`sys/aso.asm`, 2026-12-20, [aso.md](aso.md)) | the bus clock: its clock generators' frames, and with them the DMA's pointers and the samples, are worked out whenever they are looked at; every round or system pass otherwise | at the sample rate's own times, and by some parts in a million at the speed of the output's crystal (`g_snd_trim`); a channel waits for a driver that is late, 10 ms at most (`chan_run`, 2026-12-21); after a stall of the host at most 65,536 words at once | the same in guest time (with a file, or nowhere) | R1, R2 |
| The Audio/Serial Option's ports (`sys/asoser.asm`, 2026-12-20) | the bus clock: the board's program does its work every millisecond (`asoser_due`), a character takes its rate's time | within a round or a nap that ends for it | within a round | R1; after more than 100 ms of a stall it goes on from now |

### Graphics

| What the guest sees | Clock, and when it is looked at | Window | `-f` | Rules |
|---|---|---|---|---|
| The vertical retrace (`sys/mpg.asm mpg_vsync`) | the device clock, looked at every round on either clock (`dev_due`), `dev_wait` ending at it; the next one a period after the one due, or a period after now after a host stall | 60 Hz (or `-b`'s rate), median 0.31 ms late ([re-renderer.md](re-renderer.md) "Pacing", 2026-11-12) | 60 Hz (or `-b`'s rate) of guest time, within a round of its time (the sgironwail port's frames of 16.67 ms, 2026-12-13); with `-M` at the system passes, which on cycle time come at host intervals, so a late pass drops a retrace (58.6 Hz under `-M -f` on the 4D/480, 2026-12-13) | follows; R1 with `-M` on cycle time |
| The GE's hold on a message | until the host's `GEF_INTR_CLEAR`, then the run loop's next look (`mpg_service`): within a round. IRIX's handlers read the message before they clear it ([re-mpg.md](re-mpg.md) "ODMA and the GEF interrupt") | within a round of the clear | the same: the port's mipmapped 8 x 8 texture loads in 5.8 ms of guest time, all the guest's own work (2026-12-13) | follows |
| The GE's messages and ODMA stores with the pipe thread (`-H`; with `-f` only when given) | the pipe thread makes them on host time; `mpg_service` delivers them each round if `pipe_trylock` gets the lock; the end of a hold waits for the lock (`pipe_lock`, counted in `p_want`) | host time on both sides | at whatever guest cycle the host's scheduler gives: not repeatable. `pipe_trylock` doesn't count in `p_want`, so deliveries may wait while the ring stays busy (INFERRED) | R1, R2 under `-f` with `-H` given |
| Waits on the pipe (`pipe_sync`, a full ring, `pipe_lock`), and with the pipe on the CPUs' thread (`-u`, `-a` or `-f` without `-H`) all of its work | guest time doesn't move inside a bus callback | the device clock catches up afterwards, 2 ms a step | no guest time at all: the RealityEngine is infinitely fast in guest time (Ty, 2026-12-13: "graphically it's extremely fast"). There is no FIFO depth: `FIFO_COUNT` reads 0 and the FIFO's interrupts are never sent | R4 |
| IDMA's completion | at once, at the config store (GUESS, [re-mpg.md](re-mpg.md)) | the same | the same | R4 (ide's IDMA_ODMA Interrupt test fails on it) |
| A swap's completion (`VER_RET_SEQ_BUF`) | the first retrace after the pipe has run the swap | | with `-H` given, how many retraces a swap takes depends on the host | R1 under `-f` with `-H` given |
| Status bits (VC read, JTAG, the EEPROM) | at once | the same | the same | R4 (no dependency known beyond ide) |
| The flash of the GE's EEPROM (`mpg_ee_write`) | at once; and from a write that the chip works on (a byte, the erase) to the next one the CPUs' quanta are given at least 0.2 ms of the host's each (`cpu_hold`), but for the first 16, and for some 4 s at most | an ordinary byte isn't held; `flashprom`'s timing of its own calls is, 0.3 to a second | the same | R4: SGI's `flashprom` times 10,000 calls of `times()` (IRIX 5.3) or 100,000 of `gettimeofday` (6.2 and 6.5) and counts such calls for its delays ([re-mpg.md](re-mpg.md#the-ge8-eeprom)) |
| Presents (`gfx_frame`, `gfx/vk.asm`) | the host's clock; a present never waits for an image | | | not guest-visible; follows R2 |

### What counts as busy (R5)

| Board and core | Busy when a quantum or run had | Quiet |
|---|---|---|
| R3000, accurate core (the PROM; `-a`) | a write that changed memory or a device, a changing store into a granted line, or an exception, also in the idle probe's single steps; every quantum with `-I` | silent stores (IRIX 5.3's idle loop saves the same registers each pass), device reads, and a program that computes without a store |
| R3000, fast core (the default once the kernel runs) | any quantum it ran | only a CPU that `fxidle` skipped |
| IP17 (`ip17_after`) | any store, silent or faulting (`r4k_t.wrote`), or an exception; a run without either | the kernel in its delay loop, `us_delay`, a branch to itself; a run in circles, the CPU's state (the pc, the registers of both units, HI, LO) what it was up to 8 runs before: the kernel's idle loop, a program that polls (there is no idle skipping) |
| IP19 and IP25 (`nap_look`, each CPU) | any store or an exception, or a turn without either, unless it went round a loop | a turn in a loop that comes back with its registers and its memory as they were (`loop_look`: IRIX 6.5's idle loop, which saves registers each time round; [ip19.md](ip19.md) "Several CPUs"), and the kernel reading the bus clock without a store or an exception (`us_delay`) |
| Every board | a write to the MPG or the FCG (Decision (Ty, 2026-11-26) in [system.md](system.md)) | |

With the CPUs on threads there is no `dev_wait`: a CPU's thread sleeps only when `fxidle`, or the
Onyx's `loop_look`, finds it idle.

## Where the code still breaks the rules

Worst first:

1. **The pipe in guest time** (R4): on the CPUs' thread (`-u`, `-a`, and `-f` without `-H`) it
   takes no guest time at all, with no FIFO depth. With `-H` given under `-f` (R1, R2), its
   completions land where the host's scheduler puts them, though idle CPUs no longer skip past
   its work.
2. **`-M` on cycle time** (R1): interrupts and SCSI completions up to `IDLE_STEP` (5 ms) late, and
   the system passes, the retrace and the host side at the host's pace.
3. **The 8254's switch is the time policy** (R2): it starts `dev_wait`'s naps and Count's host
   time. No boot PROM's acknowledge counts any more.
4. **The CPU's speed against the devices on host time** (R4): about 64 M cycles a second while
   quiet, flat out while busy, decided by each board's busy rule; Count on host time isn't a
   cycle counter. And the delays of IRIX's kernel that count cycles (the IP17's `us_delay`) last as
   long as they should only because they nap (R3; INFERRED from the code, [ip17.md](ip17.md) "A
   program that only looks"); with a thread per CPU nothing naps for them (the Power Series').
5. **Three busy rules** (R5). They agree on a run that computes without a store, but for the
   accurate R3000 core's, which naps (`-a` only, once the kernel runs).
6. **SCSI on CPU 0's cycles in the window** (R1, R2): faster than real by design; it keeps
   `dev_wait` from napping during a command.
7. **The device clock's steps on host time** (R1): `dev_update` moves it every `DEV_CYCLES` of
   CPU 0, so an event on it can be a device step late, and two 8254 latches within a step read the
   same count.
8. Minor: `FAST_ROUNDS` and the interrupts' latency depend on `-Q`; the LANCE's ring is polled
   every round; IDMA and status bits complete at once (R4); a frame from the host's network that
   comes during a `dev_wait` nap waits for the nap's end, up to 0.5 ms (R1, R3; ending the nap
   for it would mean `dev_wait` waiting on the receive thread's event as well as its timer).

Found beside the rules, still open:

- The IP17's device reads charge `BOARD_IO_EXTRA` twice: the board's read returns it and the core
  adds `io_lat`, the same constant, so a read costs 25 cycles where `sys/boards/ip17.inc` describes
  one latency of 12 (INFERRED; both are GUESSES).
- With `-M`, `-c` reads CPU 0's clock and `-P` reads `g_time`, and `-A` is ignored.
- `skip_hold` (the R3000 boards, `-f` with `-H` given) holds the idle CPUs whenever the pipe has
  work in flight, while `-M`'s system thread asks that only of a guest whose every CPU is idle
  (`.sys_again`). With the pipe's thread the pipe has work after most rounds in which a CPU
  draws, so the idle CPUs run instead of skipping: with `-H` given, the 4D/480's 3D load under
  `-f` ran 27 % slower in host time than without (2026-12-13). The hold guards against
  a deactivation that times out (`venice_hyperpipe`, 2026-11-08), which an idle guest needs.

## Documents and comments

The clause "as on the R3000 boards" in Ty's Decision line of 2026-12-12 ([system.md](system.md),
[ip17.md](ip17.md)) holds for their accurate core; the fast core marks every quantum it ran busy, as
[system.md](system.md) 3.7 and section 7 say.

## Open questions

- Why the port's `-b` runs presented only about 120 frames a second of 240 (at most 13.4k presents
  for 23.1k swaps; "no swapchain image free" for the rest). Every window run on the morning of
  2026-12-13 skipped thousands of presents, with the build before that day's change as with the new
  one, against 0 and 41 the night before with the same flags. GUESS: Windows throttles the presents
  of a batch window (`-N`) behind other windows. Those runs' figures counted presents asked for; the
  log, `-P` and the timeline count the presents made too (the pacing statistics,
  [re-renderer.md](re-renderer.md#gfx_tick-and-gfx_frame)). The first run with that count, the same
  afternoon with the same flags and the window behind others (m5wbm), skipped none: 26,971 presents
  asked for, all made, and 23,117 of 23,119 guest frames in a present made. So whatever starves the
  swapchain comes and goes.
- Whether the IP7's and IP13's boot PROMs pass their POST with the 8254 on cycles throughout, as
  the R3000 boards' acknowledge now leaves it.
- Whether `pipe_trylock` starves the deliveries of `-H`'s queued stores while the ring is busy
  (from the code, not measured).
- Whether the DUART counter/timer's new settings apply from the change or at the end of the period
  it is in (GUESS; no known user).
- The real GE's message spacing, IDMA's rate and the FIFO's drain, for a pipe that takes guest
  time.

## Sources

- The code: `host/b2r.asm` (the run loops, the device step and its
  looks, the host side, `dev_update`, `dev_due`, `dev_wait`, `skip_hold`, `pace`, `pace_mt`),
  `sys/mt.asm`, `sys/idle.asm`, `sys/fxidle.asm`, `sys/i8254.asm`, `sys/node.asm`,
  `sys/ip17.asm`, `sys/ds1216.asm`, `sys/scn2681.asm`, `sys/wd33c93.asm`, `sys/ioboard.asm`,
  `sys/lance.asm`, `sys/mouse.asm`, `sys/kbd.asm`, `sys/mpg.asm`, `gfx/pipe.asm`, `gfx/vk.asm`,
  `r4k/r4k.asm`.
- IRIX's GEF interrupt handlers: 5.3's `venice_gef_intr` and 6.2's IP17 handler at 0x8019D1B0
  ([re-mpg.md](re-mpg.md) "ODMA and the GEF interrupt").
- [system.md](system.md) 3.5, 3.7, 4.1 and 7; [cpu-threads.md](cpu-threads.md) "Time";
  [i8254.md](i8254.md); [re-mpg.md](re-mpg.md); [input.md](input.md); [scsi.md](scsi.md);
  [duart.md](duart.md).
