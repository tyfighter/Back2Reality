# IRIX's cursor at the host's refresh rate

IRIX moves the RealityEngine's cursor in the kernel, and loads the cursor chips only at the
vertical retrace, so on the hardware the cursor moves 60 times a second however often the mouse
does. This is read in the kernel's code, for IRIX 5.3 (the Power Series) and IRIX 6.2 (the
Crimson). For 5.3, the emulator's formula for the chips' position has agreed with every cursor
load the kernel made in every run checked. This document covers what IRIX does with the retrace
and the cursor, and three parts of the emulator built on it for monitors faster than 60 Hz:

- **The cursor**, drawn where IRIX's kernel has it at each present, not where the last retrace put
  it ([sys/irixcur.asm](../sys/irixcur.asm), on by default, `-m` off), so it moves at the
  desktop's refresh rate. The guest isn't changed.
- **Presents** at the desktop's refresh rate, for X's drawing and the cursor
  (`host/b2r.asm` `gfx_rates`, `gfx_frame`; [re-renderer.md](re-renderer.md) "Pacing" and
  "Above 60 Hz").
- **`-b`**: the guest's vertical retrace at the desktop's rate, which IRIX is told. It is off by
  default, because IRIX counts retraces as frames ([re-mpg.md](re-mpg.md) "Vertical retrace").

## Status

As of 2026-12-30:

- **The cursor** is drawn from the kernel's position at every present. The formula agreed with
  every one of the kernel's cursor loads in every run and session, by script and by hand. The search
  finds the kernel's `venice_data` at its first cursor load.
- **`-b`** works: with it ideas draws 240 frames a second at 240 Hz, 95.4% of them shown exactly
  one refresh ("Results"). It costs the host what the extra frames cost.
- **IRIX 6.2 on the Crimson**: the IP17 uses `irixcur` with 6.2's layout of `venice_data`
  ([IRIX 6.2](#irix-62-the-crimson)). It is checked offline by `build/irixcurtest.exe`, and in a
  session by hand: "the kernel moved the cursor at 9258 retraces, 9258 of them as the formula says;
  9196 moves shown between them" (2026-11-29).
- **Two pipes** (2026-12-10): each pipe's cursor is drawn from its own board's `venice_data`
  ([below](#two-pipes)). It is checked offline by `build/irixcurtest.exe`, in IRIX 5.3 and 6.2
  without a window, and live on the Crimson (2026-12-11): in every run
  ([re-pipes.md](re-pipes.md#checks)) all the cursor loads of either pipe were as the formula says.
- **Which kernels**: the two layouts cover every build of the RealityEngine driver in the
  collection for what the emulator runs: the Power Series on 5.3 and the Crimson on 6.2, at every
  patch level. They don't cover Onyx ([Which kernels](#which-kernels)).

Decision (Ty, 2026-11-13): the vertical retrace may run at the monitor's 240 Hz with the guest
kept in real time, and the rate comes from the Windows desktop (at most 250 Hz), not from a rate
written into the emulator.

## What IRIX does with the retrace

All addresses below are in `/unix` on `build/re/irix_re_full_p0.img` (the IP7-class kernel the
4D/480 boots), equal to `build/re918/unix`. The names come from an IDA database of the IP5 kernel
(`unix.IP5.5.3.idb`), whose `venice.o` is the same code: every instruction used here is there, in
the same order and spacing. In that kernel, `venice_video_intr` is at 0x8016ED10 and
`VenPositionCursor` at 0x80166150.

`venice_video_intr` (0x8013FEB8) runs at every VIDEO0 interrupt, under the board's lock
(venice_data +0x514). It does three things:

- **It wakes swaps.** It reads the MPG's retrace sequence id (0x800, through the pointer at
  +0xA00) and wakes each process waiting on a swap whose id the GE has passed. A swap-bound GL
  program therefore draws one frame per retrace.
- **It counts retraces.** The counters at +0x4C, +0x50 and +0x578 go up by one per interrupt.
  `rrmValidateVideoSync` (video-sync waits) runs, and so does the list of retrace-scheduled events
  at +0x574.
- **It loads the cursor**, when it has moved (+0x584 not zero), as described next.

So at a faster retrace everything that waits on the retrace speeds up with it. Swap-bound
programs draw more frames, and video-sync waits and swap intervals get shorter. The guest's clock
doesn't change, because it comes from the 8254, not the retrace. A program that moves a fixed step
per frame moves faster. One that moves by the clock (ideas: `gettimeofday`) just gets smoother.

## How the cursor moves

The kernel moves the cursor itself. Each mouse block reaches the board's PositionCursor
(INFERRED: from the input layer, `idevGenPtrEvent`; the board's routine is reached through
`VenFncs`). On the RealityEngine that routine is `VenPositionCursor` (0x80137230). Under the lock,
it only stores the new x and y in venice_data (+0x57C, +0x580) and counts the move (+0x584).

At the next retrace, `venice_video_intr` computes the cursor chips' position (0x80140818) from those
fields. In the formula, chan is the byte at +0xA50, the cursor's video channel (0-5), and the
channel records are 0x88 bytes each, starting at +0xB8:

    x = [+0x57C] + [+0x610] - [+0x624] - [+0xC0 + chan * 0x88]
    y = [+0x580] + [+0xC4 + chan * 0x88] + [+0x614] - [+0x628] + [+0xCC + chan * 0x88]
        - the halfword at +0x82

In the names of SGI's `sys/venice.h`, whose `struct venice_data` is declared the same way in 5.3
and 6.2 ([re-venice-files.md](re-venice-files.md)):

    x = cposx + cfudgex - cursor_attrib.hotx - info.vof_head_info[chan].pan_x
    y = cposy + cfudgey - cursor_attrib.hoty + info.vof_head_info[chan].pan_y
        + info.vof_head_info[chan].vof_file_info.vof_height - info.gfx_info.ypmax

with chan = `currentCursorHead.headNumber`. `cposx`, `cposy` and `newcpos` are +0x57C, +0x580 and
+0x584. `cfudgex` and `cfudgey` (SGI: "cursor fudge factor") are +0x610 and +0x614, and the hot
spot `hotx`, `hoty` is +0x624 and +0x628. Each `vof_head_info` record has `pan_x`, `pan_y` and
`vof_height` at +8, +0xC and +0x14. `ypmax` is the halfword at +0x82.

How the names are known:
- **CONFIRMED**, by the declaration's arithmetic against the code's offsets. Every field from
  `cposx` to `cursor_attrib` is an int (`VENICE_MAX_CURSOR_ID` is 31), so `cfudgex` is
  `cposx` + 0x94, and `hotx` is `cposx` + 0xA8, after `cursor_attrib`'s `mode`, `valid` and `id`.
  A `venice_vof_head_info_t` is 0x88 bytes (`VENICE_DG2_MAX_FIELDS` is 8), with `active`,
  `cursor_enable`, `pan_x`, `pan_y`, then `vof_file_info`, whose `vof_width` and `vof_height`
  come first.
- **INFERRED**: the array's base and `ypmax`. One size of the `gfx_data` before `info` puts both
  where the code reads them: 0x60 in 5.3, 0x68 in 6.2. `struct gfx_info` is `name[16]`,
  `label[16]`, `xpmax`, `ypmax`, so `ypmax` is `info` + 0x22, and `vof_head_info` is `info` + 0x58.
- **INFERRED**: `headNumber`. The declaration's last field is a struct of three bytes,
  `headNumber`, `isValid`, `updatePending`. The code reads the byte the formula uses and, in 6.2's
  retrace, the byte 2 after it.

The handler then does the following:

1. It writes x low, x high, y low and y high into STAGE_CURSOR_POS's words 0x227-0x22A, through
   VCWRITE_ADDR / VCWRITE_DATA (the pointers at +0x9E0 / +0x9E4). Each byte goes into both byte
   lanes, one per cursor chip.
2. It calls the routine through VLIST: 0xB0A0 = 0x80000224 (0x801408DC).
3. It zeroes +0x584 (0x801408EC).

The chips keep 12 bits of each coordinate.

So however often the mouse moves, the cursor reaches the screen 60 times a second. Here the mouse
moves more often than that: `sys/mouse.asm` fed the DUART at each host side when this was
measured, and the DUART's receive FIFO holds 3 characters, so a 5-byte block took two host sides,
about 120 blocks a second (the real mouse at 4800 baud: about 96). Run cur2z showed about 130
positions a second ("Results"). The mouse has been polled every millisecond of the device clock
since (on host time from 2026-11-30, in every mode from 2026-12-13: [input.md](input.md)).

## IRIX 6.2 (the Crimson)

IRIX 6.2's kernel does the same with the same declaration, at other offsets. These addresses are
in the 6.2 CD's `/unix` (`build/ip17/ida62/unix62.dis`; it has no symbols for these routines):
- `sub_80178AE4`, the RealityEngine's PositionCursor, stores `cposx` and `cposy` at +0x580 and
  +0x584 and counts `newcpos` at +0x588, under `splhi`.
- The retrace's cursor update, in `sub_80184014` from 0x80184B0C, runs when `newcpos` isn't 0. Its
  formula reads:
  - `cfudgex` +0x614, `cfudgey` +0x618;
  - `cursor_attrib` +0x61C, so `hotx` +0x628 and `hoty` +0x62C;
  - `vof_head_info[]` from +0xC0: `pan_x` +0xC8, `pan_y` +0xCC, `vof_height` +0xD4;
  - `ypmax` +0x8A and `headNumber` +0xA90.

  It patches STAGE_CURSOR_POS's same words, calls VLIST the same way, and zeroes `newcpos`.
- The board's setup (0x80185F2C) stores the MPG's register addresses as 5.3's does, 0x40 further
  on: base + 0x700 (VCWRITE_ADDR) at +0xA20, + 0x704 at +0xA24, and + 0x800 (VER_RET_SEQ_BUF) at
  +0xA40.

So `sys/irixcur.asm` has one layout per release (`ly_53`, `ly_62`), and the search tries each in
turn.

### Which kernels

`venice_data` belongs to the RealityEngine driver (`usr/cpu/sysgen/IPnnboot/venice.a`), which lboot
links into `/unix`. So only a product or patch that ships the driver can move it; a kernel rollup
like 6.2's 3704 doesn't. Every build of the driver in the collection was checked on 2026-11-29
(`tools/re/venicefiles.py kernel`, [re-venice-files.md](re-venice-files.md)). A build counts as
covered when the routines above are in it word for word, except for the fields the link fills in.
- **Covered:** all five 5.3 IP5 builds (patches 154 and 918 among them), and all five ELF32 IP17
  builds (6.2; RealityEngine rollups #1, #2 and #4, which are 1442, 1702 and 2739, the Crimson
  master's; and 6.3).
- **Not covered:** 5.1.1 and 5.2; 5.x and 6.1 on the Crimson; and Onyx (IP19, IP21, IP25). Onyx's
  drivers are other code, 64-bit from 6.x. So on the Onyx with IRIX 6.5.22 ([ip19.md](ip19.md)) the
  cursor moves at the retrace.

A kernel that isn't covered costs only the benefit. No layout's formula agrees with its loads, so
the cursor moves at the retrace.

## What the emulator does

At every present, `gfx_frame` calls `irixcur_tick`. It applies the formula to the kernel's x and
y as they are at that moment, and puts the result in the display tables that present.comp reads
(`gfx/raster.asm` `gfx_cur_show`: CUR_CTL + 1, + 2). A change marks the screen for a present.

The cursor chips themselves, and `g_dg_cur_x` / `g_dg_cur_y`, still change only at the retrace,
as on the hardware. Clicks go where the kernel has the cursor, which is now where it is drawn.

**Finding venice_data.** `sys/mpg.asm` calls `irixcur_load` after the retrace's call of
STAGE_CURSOR_POS has run. At that moment the kernel is in `venice_video_intr` and holds the lock,
so x and y are what it has just loaded.

1. The first time, guest RAM is searched, one layout at a time (5.3's, then 6.2's), for
   venice_data's pointers to the MPG's registers. With 5.3's offsets:
   - +0x9E0 at page offset 0x700 (VCWRITE_ADDR);
   - +0x9E4 4 or 8 after it (VCWRITE_DATA or VCWRITE_FIFO);
   - +0xA00 0x100 after it (VER_RET_SEQ_BUF).

   6.2's pointers, at +0xA20, +0xA24 and +0xA40, also look like 5.3's from 0x40 further on. The
   formula turns that candidate down.
2. A candidate is taken when that layout's formula gives exactly the position just loaded.
3. Every later load checks the formula again. The cursor is drawn from the kernel's x and y only
   while the last load agreed. When a load disagrees, the cursor is the hardware's again, and a
   new search is made only after the pipe has been reset (`irixcur_reset`: a kernel starting).

A search reads all of guest RAM once per layout tried, a few tens of milliseconds each, about once
per boot. Another kernel, whose venice_data differs, never agrees, and keeps the hardware's cursor.

<a id="two-pipes"></a>**Two pipes** ([re-pipes.md](re-pipes.md)). The kernel has a `venice_data` for
each board, and the X server's pointer is on one pipe's screen at a time. So each pipe looks for its
own, with the positions its own chips are loaded with. Both structures pass the search's tests, and
while both cursors stand where the kernel started them the formula gives both the same position. So
one that is the other pipe's already isn't looked at, and after a reset a pipe may search twice.

**The check:** `build/irixcurtest.exe` ([test/irixcurtest.asm](../test/irixcurtest.asm);
`build.ps1 -Test` runs it). It links `irixcur` to a made-up guest RAM holding 6.2's venice_data,
then 5.3's. Decoys sit earlier in RAM:
- each layout's pointers with a formula that disagrees;
- 6.2's own pointers, which 5.3's layout matches 0x40 on.

Every field the formula mustn't read holds another value. It checks:
- the search, the position, and moves between retraces;
- a disagreeing load, and agreement again;
- no new search before a reset, and none found;
- a second pipe's venice_data, told from the first's where both cursors are at one place.

It fails when a layout names a wrong field (two such changes tried: 7 and 3 failed checks).

**The log.** At the first search, `irixcur: the kernel's cursor (venice_data, IRIX 6.2) at pa ADDR:
drawn where the kernel has it at each present` (the layout's release), or `irixcur: no venice_data
found: the cursor moves at the retrace`. At the end of a run (`irixcur_report`, when the kernel
moved the cursor at all): `irixcur: the kernel moved the cursor at N retraces, M of them as the
formula says; K moves shown between them`.

**`-m`** (`g_cur_off`) turns all of it off: no search, and the cursor moves at the retrace, as on
the hardware.

## The host's cursor while captured

By default (Ty's design, 2026-11-29; `--raw-mouse` turns it off) the window draws no cursor of its
own while it has the mouse: Windows draws one made from the guest's glyph, and the guest's pointer
is put where it is, through IRIX's own pointer ([input.md](input.md) "Host mode", sys/irixptr.asm).
That moves the cursor at the host's own rate, with no present in between. Its pixels past the
window's edge are left out, as the chips show none past the screen's. irixcur feeds it the hot spot
on IRIX 5.3 and 6.2 (`irixcur_ptr`), which the host's cursor needs to sit where the guest's would.
On any other kernel the hot spot is measured from the chips instead. Uncaptured, the cursor is drawn
here as described above.

## `-b`: the retrace at the desktop's rate

With `-b`, `gfx_rates` gives each pipe's video format the desktop's refresh rate, at most 250 Hz,
instead of its own 60 Hz (`sys/mpg.asm` `mpg_vsync_hz`). The guest's vertical retrace comes every
`BOARD_CPU_HZ /` that rate, and the format in the DG2 EEPROM says it, so IRIX does
too ([re-mpg.md](re-mpg.md#vertical-retrace)). GL programs then swap as often as the monitor shows a
frame. Because IRIX counts retraces as frames ("What IRIX does with the retrace"), a program that
moves a fixed step a frame runs that much faster, and one that moves by the clock, like ideas, just
gets smoother. Off by default.

## Presents and the pipe's wait

[re-renderer.md](re-renderer.md) "Above 60 Hz" has the full account and its measurements; in short,
`gfx_rates` (once the window is up) reads the refresh rate of the monitor the window is on, using
`EnumDisplaySettingsW`'s current mode in whole Hz (`gfx/screen.asm` `scr_refresh`; of two windows,
the first's). It uses 60 Hz when Windows doesn't say, and caps the rate at 250 Hz. From that it
sets:

- **Presents:** other drawing at most once per refresh (`gfx_rate`), a swap at once but at most
  every 3/4 of a refresh (`gfx_swap_rate`), and a present never waits for a swapchain image (when
  none is free it is skipped and made again later). With nothing new, once a refresh while the
  host's mouse moves with the window in front (`g_vk_hmove`): the monitor refreshes when the window
  presents, so Windows' own cursor would otherwise move at whatever rate IRIX draws
  ([system.md](system.md)). Not more often: a swapchain may show every present for a refresh, in
  turn, as it did here with the window in front, and presents faster than the monitor then only
  queue up.
- **The pipe thread's look while its ring is empty**, every half refresh, at most 4 ms
  (`gfx/pipe.asm` `g_pipe_wait`). The cursor and X's drawing that the CPUs do through the VC bus
  don't come through the ring, so this look is what presents them. The wait is a high-resolution
  timer (`idle_wait`), because a WaitForSingleObject timeout is counted in the system timer's
  ticks (15.6 ms unless the process raises the resolution).
- **With `-b`**, the guest's retrace (above).

It logs the rates once: `b2r: the desktop refreshes at 240 Hz: a swap presented at once (at
most 320 a second), other drawing at most once a refresh`, with `; -b: the vertical retrace at
that rate, which IRIX is told` added under `-b`.

## Results

Live runs of 2026-11-13 on a 240 Hz monitor with a mailbox swapchain, under the validation layers,
which logged nothing: `tools/perf/cursor.txt` (ideas alone for three minutes, then the cursor moved
around the screen for 36 s) through `tools/perf/run.sh`, read by `tools/perf/pace.py` over the
steady window.

| | default (nb2v) | `-b` (nb1v) |
|---|---|---|
| ideas' swaps | 60.0 a second | **240.0** |
| swap to present, at most | 0.04 ms | 3.56 (median 2.14) |
| 240 Hz monitor: refreshes each frame stays | 4: 93.2% | **1: 95.4%** (2.3% 0, 2.3% 2) |
| 60 Hz monitor: frames shown once | 98.3% | 25% (it draws 4 a refresh) |
| presents a second | 121 | 242 |
| host cores, GPU | 0.79, 17% | 3.40, 43% |
| cursor: loads agreeing, moves shown between | 710 / 710, 679 | 521 / 521, 615 |

`-b` costs what it draws. ideas, which moves by the clock, drew four times the frames, evenly: 240
frames a second through the GEs and the raster stage.

By hand, the same day: the formula agreed at every cursor load of three sessions, 2,965, 5,615 and
5,337 of them. What the runs showed about the presents (waits for swapchain images starve the GEs
under `-b`, so presents never wait) is in [re-renderer.md](re-renderer.md) "Above 60 Hz".

## Open questions

- **Onyx**: no layout. Its drivers are other code, 64-bit from 6.x, with 165 builds in the
  collection. The planned host cursor, drawn by Windows while the mouse is captured, needs none.
- The names marked INFERRED above, and the mouse path marked INFERRED.

## Sources

- [sys/irixcur.asm](../sys/irixcur.asm): the formula, the search, `irixcur_load`,
  `irixcur_tick`, `irixcur_reset`, `irixcur_report`, `-m`.
- [host/b2r.asm](../host/b2r.asm) `gfx_rates`, `gfx_frame`;
  [gfx/raster.asm](../gfx/raster.asm) `gfx_cur_show`; [sys/mpg.asm](../sys/mpg.asm) (the calls into
  irixcur, `mpg_vsync_hz`); [gfx/pipe.asm](../gfx/pipe.asm) `g_pipe_wait`, `idle_wait`;
  [sys/mouse.asm](../sys/mouse.asm).
- IRIX 5.3's `/unix` (`build/re/irix_re_full_p0.img`, `build/re918/unix`) and an IDA database of the
  IP5 kernel, `unix.IP5.5.3.idb`; IRIX 6.2's (`build/ip17/ida62/unix62`, `.dis`).
- SGI's `sys/venice.h` (`struct venice_data`, `venice_vof_head_info_t`,
  `venice_select_cursor_args`; copies in `build/re/venice/files/`, not in git) and IRIX 5.3's
  `sys/gfx.h` (`struct gfx_info`); [re-venice-files.md](re-venice-files.md) and
  `build/re/venice/KERNEL.md`.
- [test/irixcurtest.asm](../test/irixcurtest.asm).
- [re-renderer.md](re-renderer.md) "Pacing" and "Above 60 Hz"; [re-mpg.md](re-mpg.md) "Vertical
  retrace"; [re-display.md](re-display.md) (the cursor chips).
