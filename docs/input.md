# Keyboard, mouse and host window input

The IRIS keyboard and serial mouse on CPU 0's DUART0, and the host side that feeds them: the
RealityEngine window's input capture, the input rings, scripted input from tools/drive.py, and with
`-f`, real-time pacing while someone uses the window. The devices are [sys/kbd.asm](../sys/kbd.asm)
and [sys/mouse.asm](../sys/mouse.asm); the window's side is the input part of
[gfx/screen.asm](../gfx/screen.asm); pacing is `pace` in [host/b2r.asm](../host/b2r.asm).

## Status

As of 2026-12-30:

- **Modelled:** the keyboard's key codes and its configuration reply, the mouse's five-byte
  blocks, VM-style capture of the host's mouse and keyboard, scripted absolute mouse moves and keys
  from drive.py, and `-f`'s pacing. The same modules serve every board.
- **Not modelled:** the mouse wheel; the keyboard's lights, beeps and clicks; baud rates (the
  bytes go as fast as the DUART takes them).
- **The host's cursor** is the default while the mouse is captured: the guest's pointer is put
  exactly where Windows' is, through IRIX's own pointer ([below](#host-mode-the-hosts-cursor));
  `--raw-mouse` sends the hand's motion instead. Used by hand on the Crimson and the Onyx (Ty:
  "Clicks feel instant now and dragging is smooth"; 3,547 moves and 60 clicks in one session, none
  waiting more than 3 polls).
- **Mouse look** in SGIQuake goes through [relative
  mode](#relative-mode-the-guests-cursor-hidden), by hand on the Crimson: 63,888 blocks of motion,
  none lost, new motion in 75% of the game's frames.
- **A capture before X runs,** during the boot or in a PROM, is on raw motion until IRIX's pointer
  is found ([below](#on-raw-motion-until-irixs-pointer-is-found)). By hand on the Crimson and on the
  Onyx, whose PROM has graphical screens that read the mouse.
- **Two displays or three:** the guest's pointer follows the host's cursor from one to another
  ([below](#two-displays-or-three)). With scripted input only, in IRIX 5.3, 6.2 and 6.5.22.
- **Out of the window with a button held,** for files that are dragged from IRIX's desktop into
  Windows ([below](#capture-and-release), [files.md](files.md#drags-out)): by hand on the Crimson.
- **In a window of any size** ([window.md](window.md)): the picture is scaled, the host's cursor
  kept to it and larger with it. Not used by hand yet.

[test/mousetest.asm](../test/mousetest.asm) (`build/mousetest.exe`) checks the mouse and the
captures against a simulated IRIX, [test/screentest.py](../test/screentest.py) the window's side
with Windows itself.

Decisions (Ty, 2026-11-29): while the mouse is captured, Windows draws the cursor with the guest's
glyph, and the guest's pointer follows it; on by default. "In this mode, we really don't care about
IRIX's cursor speed. It's supposed to feel exactly like your Windows desktop mouse."

## Overview

```
 host keyboard ──WH_KEYBOARD_LL hook──┐                         (UI thread)
 drive.py WM_KEYDOWN/UP (KB_SCRIPTED)─┴─ kb_plain/kb_ext ──> g_kb_ring ──┐
 host cursor ──WM_MOUSEMOVE──> g_ms_hpos; buttons ──> absolute events ──> g_ms_ring ─┤
 host mouse (--raw-mouse) ──WM_INPUT raw──> g_ms_rdx/rdy, MS_REL events ──> g_ms_ring ─┤
 drive.py WM_MOUSEMOVE (MS_SCRIPTED) ──> absolute events ──> g_ms_ring ──┤
                                                                         │
 emulator thread (CPUs on threads: the system thread), every ms of the   │
 device clock:                                                           │
   mouse_poll ──duart_rx──> CPU 0 DUART0 B  <───────────────────────────┤
   kbd_poll   ──duart_rx──> CPU 0 DUART0 A  <───────────────────────────┘
 and every IO_CYCLES of CPU 0:
   pace (-f only: holds guest time to host time for 2 s after any input)
 CPU writes to DUART0 A THR ──> kbd_tx (configuration request)
```

The window exists only with `-G` (a RealityEngine, [re.md](re.md); two pipes' displays may have a
window each, [re-pipes.md](re-pipes.md)). Without it the rings stay empty and `mouse_poll` /
`kbd_poll` do nothing. The serial console ([duart.md](duart.md)) is separate and always available.

## The IRIS keyboard (`sys/kbd.asm`)

### Device

IRIX keyboard(7) and `gfx_kb.h` (header [sys/kbd.asm:5-14](../sys/kbd.asm#L5)): 600 baud, eight data
bits, odd parity (the DUART model ignores parity and baud). One byte per key transition: the key's
code (0-109 in keyboard(7)'s table) with bit 7 set for the upstroke. The CPU sends control bytes;
`gfx_kb.h` names them:

| Byte | gfx_kb.h | Model |
|---|---|---|
| bit 0 clear, bit 1 | `NEWKB_SHORTBEEP` | dropped |
| bit 0 clear, bit 2 | `NEWKB_LONGBEEP` | dropped |
| bit 0 clear, bit 3 | `NEWKB_NOCLICK` | dropped |
| bit 0 clear, bit 4 | `NEWKB_GETCONFIG` / `CONFIG_REQUEST` 0x10 | answered |
| bit 0 clear, bits 5 / 6 | `NEWKB_SETDS1` / `NEWKB_SETDS2` | dropped |
| bit 0 clear, bit 7 | `NEWKB_AUTOREPEAT` | dropped |
| bit 0 set | `NEWKB_SETDS3..7` etc. (lights) | dropped |

`kbd_tx(byte)` ([sys/kbd.asm:47-63](../sys/kbd.asm#L47)) is called by the DUART when the CPU
transmits on CPU 0's DUART0 channel A (`dch_t.port` 2). Only "return the configuration" answers: two
bytes, 0x6e (`CONFIG_BYTE_NEWKB`, "config byte returned new kb") and the keyboard's DIP switch
byte, here 0. The DIP value is a **GUESS**: the kernel's `kbd_types[0]` is the standard US key map.
`gfx_kb.h`'s `TIME_DELAY2` ("time for 2nd config byte to arrive") agrees that the reply is two
bytes. A request logs "kbd: configuration request" under `-U`.

### Feeding the DUART

`kbd_poll` ([sys/kbd.asm:65-97](../sys/kbd.asm#L65)), called every millisecond of the device clock
(host/b2r.asm `dev_due`), offers
bytes to CPU 0's DUART0 channel A with `duart_rx` while it takes them: first any configuration
reply still unsent (it overtakes queued keys), then key codes from `g_kb_ring` in order. A refused
byte (receiver off, FIFO of 3 full) stays queued for the next poll. Bytes go much faster than 600
baud.

## The IRIS serial mouse (`sys/mouse.asm`)

### Device

IRIX mouse(7) (header [sys/mouse.asm:5-9](../sys/mouse.asm#L5)): 4800 baud, one start bit, eight
data bits, no parity. On every change it sends a five-byte block: a sync byte `10000LMR` (a button
bit is 0 while pressed), then X1, Y1, X2, Y2, signed position differences, positive = right / up.
`mouse.h` agrees: `RGTBUTTON` 0x1, `MIDBUTTON` 0x2, `LFTBUTTON` 0x4, and the driver's states
`MS_BUT_STATE`, `MS_DX1_STATE`, `MS_DY1_STATE`, `MS_DX2_STATE`, `MS_DY2_STATE`. The kernel programs
DUART0 channel B for it (MR1 0x13, CSR 0x99 = 4800 with ACR set 2) when the X server opens
`/dev/input/mouse`; **seen with -U**. The mouse only transmits: what the CPU sends on channel B is
dropped.

**A count that looks like a sync byte.** The differences are signed bytes, and -128 to -121 are the
bytes 0x80 to 0x87, a sync byte's. The guest's drivers take such a byte for the start of a block
wherever it comes: the block it is in is gone, motion and buttons, and what follows it up to the
next sync byte too. **CONFIRMED** in the code: the IO4 PROM's (4.21, 0x818230A8) and IRIX's
`ms_intr`, in 5.3 (unix.IP15, 0x8012F2D4), 6.2 (the IP17's, 0x8018E454) and 6.5.22 (the IP19's,
0xA8000000002FD1D0). So no count here goes past `MS_COUNT_MAX`, 120, either way
([sys/sys.inc](../sys/sys.inc)). With blocks of -127 more motion than that to the left or down in
one go would be lost: the motion adds up while the guest isn't reading its mouse, as the PROM does
only now and then ([below](#in-a-boot-prom)).

The model's block (`block`, [sys/mouse.asm:426-449](../sys/mouse.asm#L426)) always has X2 = Y2 = 0;
buttons are `ms_btn` (L 1, M 2, R 4) inverted into the sync byte; Y is negated from screen
direction (down) to the mouse's (up).

### Three kinds of host events

`mouse_poll` (sys/mouse.asm), called every millisecond of the device clock (host/b2r.asm
`dev_due`, after a round of the run loop, on either clock), first pushes the rest of the current
block into CPU 0's DUART0 channel B (`duart_rx`; a refused byte waits), then makes the next block.
In host mode, from the target (below). Otherwise, in order: pending relative motion, then pending
buttons, then the ring, then (ring empty) accumulated raw motion. The DUART's receive FIFO holds 3
bytes, so a 5-byte block takes two polls or more: blocks 1.62 ms apart, the median measured live
("Status").

**Relative (captured with `--raw-mouse`, or while host mode can't find IRIX's pointer).** Raw mouse
motion is relative like the IRIS mouse, so it goes straight through:

- With the ring empty, the motion the window has added up (`g_ms_rdx` / `g_ms_rdy`, taken with
  `xchg`) becomes pending motion.
- A button change arrives as an `MS_REL` ring event carrying the motion before it (dx bits 11:0, dy
  bits 23:12, signed; buttons bits 26:24); its motion is added to the pending motion and its buttons
  are sent after it, so a press lands where it was made.
- Host counts are divided by `MS_REL_DIV` (2) with the remainder carried (`scale`,
  [sys/mouse.asm:463-471](../sys/mouse.asm#L463)), so slow motion isn't lost. A modern mouse has
  many more counts per inch than the IRIS mouse, and the guest accelerates on top. The value 2 is a
  **GUESS**: Ty found 1:1 "a little fast" (2026-10-31).
- Pending motion is sent at most 120 counts per axis per block (`MS_COUNT_MAX`,
  [the device](#device)).
- Relative motion makes the cursor's position unknown here, so it clears `ms_home` (the next
  scripted move re-homes).

**Absolute (tools/drive.py).** Scripted mouse messages queue a place, a pipe's display and x, y on
it, and the buttons ([shared state](#shared-state)). With IRIX's pointer found, each event's
position is set exactly, one block each, as host mode sets it
([below](#host-mode-the-hosts-cursor)). Otherwise (no X server yet, a kernel where it isn't found)
the model keeps its own idea of where the X server's cursor is on pipe 0's display (`ms_x`, `ms_y`)
and sends differences:

- **Homing.** Before the first absolute event, and the first after relative motion, it sends
  `MS_HOME_N` = 40 blocks of (-120, -120) in screen direction (up-left; on the wire X1 = -120, Y1 =
  +120), 4800 pixels before acceleration, so the cursor must be pinned in the top-left corner (the X
  server clamps it to the screen). Then the position is 0, 0. The count "covers a few lost blocks"
  ([sys/mouse.asm:50](../sys/mouse.asm#L50)).
- **Stepping.** Then at most `MS_STEP` = 4 pixels per axis per block toward the event's position
  (clamped to the screen), under the kernel's acceleration threshold (`idevDfltAccel`, declared in
  `idev.h`: x 8/3 past 8 counts an event, per the code), so the cursor goes exactly where it is
  sent. That the X server's own acceleration (X's default 2x past 4) isn't lower is **CONFIRMED** on
  the Crimson, read from its pointer (2026-11-29, [sys/mouse.asm:38-41](../sys/mouse.asm#L38)); the
  4-pixel steps were "measured exact" on 2026-10-31.
- **Buttons.** A button change is sent (as a zero-motion block) once the cursor has arrived at its
  event's position. With `-U` each button change logs "mouse: buttons B at X,Y (DG2 cursor X,Y)",
  the second pair being the DG2 cursor chip's position (`g_dg_cur_x/y`, [re-display.md](re-display.md))
  for checking.

A display in the window is the guest's screen: the video format's active area, 1280 x 1024 unless
`--size` or `--vof` say otherwise or IRIX loads another
([re-display.md](re-display.md#video-formats-vof)). The window may show it larger or smaller; every
place here is in the guest's pixels, which `pic_in` makes of the window's
([window.md](window.md#the-picture-in-the-window)). Bytes queued before the X server opens the port
wait for it; a block cut by a receiver reset is skipped by the driver up to the next sync byte
(mouse(7), per the header).

### IRIX's acceleration

CONFIRMED in IRIX 5.3's code (unix.IP15: `idevTransformCoord` 0x800A6FCC calls `adjustDelta`
0x800A6EC0 for each axis). A block's count d becomes:
- d, for |d| up to T;
- past T, `sign(d) * ((T << 8) + (((|d| - T) << 8) * num) / den + 0x80) >> 8`, with integer
  division.

`adjustDelta` can add a "scale" curve, but it is off for the mouse. The kernel's default,
`idevDfltAccel` (0x80164FF0 in the 4D/480's `/unix`), is T 8, num 8, den 3. The X server sets its
own (XChangePointerControl, the 4Dwm mouse panel) into the pointer's transforms, where
`sys/irixptr.asm` reads them: on the Crimson, X's default, 2/1 past 4.

### Host mode: the host's cursor

While the window has the mouse (the default; `g_ms_host`), Windows draws the cursor
([below](#capture-and-release)), and `mouse_poll` puts the guest's pointer where the host's cursor
is: exactly, in one block, through IRIX's own pointer.

**IRIX's pointer** ([sys/irixptr.asm](../sys/irixptr.asm)). IRIX's input layer keeps each pointing
device's pointer in an `idevPtrInfo` (SGI's `sys/idev.h`, part of the driver kit): the bounds, the
position `x, y` in screen pixels (y down), and an acceleration transform for each axis. Each mouse
block goes through the transforms, is added to `x, y` and clamped to the bounds, and the kernel
sends the X server a pointer event with the new position (absolute: `sys/shmiq.h`).
- The structure is byte for byte the same in IRIX 5.3's, 6.2's, 6.5.5's and 6.5.30's headers. It
  holds only shorts and chars, so it is the same in 32- and 64-bit kernels (the `idevInfo` around it
  isn't).
- It lives in the kernel's heap, in the `idevInfo` the mouse's STREAMS module allocates when the X
  server opens the mouse, and has no symbol. The functions that use it do (`idevGenPtrEvent`,
  `idevSetPtr`, `idevSetPtrBounds`, `idevSetPtrCtrl` in IRIX 6.2's `/unix`), but the symbol table is
  in the file, not in memory.

**What the X server does with it** (CONFIRMED 2026-11-29, a scripted Crimson boot at the login
screen, the kernel's memory written from outside): it takes each axis whose value changed in a
pointer event as its pointer's coordinate.
- With `x, y` written and one count sent on both axes, X's pointer went exactly there: its cursor
  changed for the window under it, and a double-click there logged the user in.
- With one count on x only, X took the new x and kept its own y.
- With the kernel's valuators (`sysValue`, the raw counts) written instead, X didn't move.

**Finding it**, by what it holds, so no `/unix` comes into it (patched, 32 or 64 bits, the Onyx's
IRIX 6.5):
- **A scan** of guest RAM (`irixptr_scan`, every 4-aligned place): axes under 16 and different;
  `0 <= minX <= x <= maxX < 4096`, the same for y; each transform plausible (possible 1-7, which
  within it, flags 0 or 1, numerator and denominator 1 or more), the same `possible` in both. X's own
  settings aren't required (a user can change them), nor the screen's bounds (a grab changes them).
  A vector test of each place's first transform word, then the rest: 128 MiB in 3.2 ms (measured
  2026-11-30 on an IP17 RAM dump, `build/ip17/sgi/ramdump17.bin`, with large pages; the same cold or
  warm, as it is memory-bound, about 42 GB/s). The guest stops for that long, as the emulator's
  thread does nothing else, so the search on raw motion
  ([below](#on-raw-motion-until-irixs-pointer-is-found)) scans a 1 MiB slice a poll instead
  (`irixptr_part`, about 25 µs).
- On the Crimson's login screen that matched one structure of 18 that share the screen's bounds:
  the mouse's, at pa 0x00C1E488, x 640, y 512 where the kernel's cursor was, bounds 0..1279 and
  0..1023, both transforms 2/1 past 4, inside an `idevInfo` with 3 buttons and 2 valuators.
- **The one that moves.** A stale copy (an X server that exited) could match too, so a block is sent
  first, and the candidate that moves as its transforms say is the pointer (`irixptr_check`). It is
  logged: `irixptr: IRIX's pointer (the mouse's idevPtrInfo) at pa P: bounds ..., acceleration N/D
  past T (of K found, moved by a mouse block)`. The block (`irixptr_again`) is a step on each axis,
  the fewest counts that move the pointer at all (`ip_step`, as for moves
  [below](#host-mode-the-hosts-cursor)), the most any candidate needs, towards the middle of the
  first candidate's bounds. Under X's own settings that is one count; under SGIQuake's 1/4 past 0 it
  is two.
- Before every read and write it is checked again. One that stops passing is forgotten and found
  again when needed.

**Each poll in host mode:**
- **Not known:** the scan and the telling-apart block. None found: logged once (`mouse: IRIX's
  pointer not found (yet) ...`), and the capture goes on in `--raw-mouse`'s way (`g_ms_noptr`: the
  guest draws its cursor from raw motion) while the pointer is looked for again, every `IP_AGAIN`
  (1024) polls; once it is found, host mode starts by itself
  ([below](#on-raw-motion-until-irixs-pointer-is-found)). A new capture looks again at once (X may
  have started since).
- **A move of ours out:** until the pointer is where it should put it. Still where it was written:
  not taken yet; `AB_WAIT` (128) polls of that, or of the DUART refusing the block (X gone), and the
  pointer is lost and found again. Anywhere else: the guest moved it meanwhile.
- **A button block out:** until its bytes are taken and `AB_SETTLE` (2) quiet polls, so nothing is
  written while the kernel may still be reading it.
- **The pointer where no block of ours put it:** the guest moved it (a program's `XWarpPointer`, or
  the kernel clamping it into a grab's new bounds). The host's cursor goes there (`g_ms_warp`), and
  the host's old position is held back until the window has moved it (`g_ms_wseq`), `HM_HOLD` (64)
  polls at most, so it doesn't undo the move.
- **The target:** the ring's button change, at the position it was made, so a click lands where it
  was made; else the host's cursor (`g_ms_hpos`). Clamped to the pointer's bounds, on the pointer's
  display (another one: [two displays or three](#two-displays-or-three)). The window clips the
  host's cursor to the same bounds (`g_ms_bx`, `g_ms_by`), so a grab's confinement is felt on the
  host.
- **At the target:** the ring's button change is sent, a block with no motion.
- **Elsewhere:** `x, y` written a step short of the target (a step past, at the lower bound; at it,
  if the bounds are narrower than a step), then one block of a step on each axis, so both axes
  change and X takes both. A step is the fewest counts that move the pointer at all, and the pixels
  they make (`irixptr.asm ip_step`, through the transforms: `adjustDelta`'s rule, turned round by
  `IDEV_INVERT`): one count of one pixel under any threshold above 0. Under a threshold of 0 and an
  acceleration that slows, one count can make nothing: SGIQuake full screen sets
  `XChangePointerControl(1, 4, 0)`, x 1/4 past 0, where one count is 0 pixels and two are 1. IRIX
  6.2's `adjustDelta` is 5.3's arithmetic (CONFIRMED in the 6.2 CD's `/unix` at 0x80040E80; that
  routine's name INFERRED from `idev.c`'s local names in the file).

Any distance takes one block: two polls with the 3-byte FIFO, about 2 ms. A click in place goes
in the next block. On one thread, writing the kernel's memory is safe because the guest doesn't run
while the emulator's thread polls. With the CPUs on threads another CPU can be in the mouse's
interrupt. A write waits until the last block's motion is in the pointer, so what it can meet is only
the rest of that interrupt, and the worst would be one event with the position just written, a step
from the target, before the one at the target (INFERRED). With 705 moves on a `4D/480` whose CPUs
computed (2026-12-18) the pointer was never more than 2 pixels off the way, and at its target
17 ms after the move (the median; the worst 23); on one thread 16 and 22.

#### Relative mode: the guest's cursor hidden

While the guest's cursor shows nothing (`g_cur_blank`: `cur_build` finds the chips' glyph off, or a
glyph of no pixels, as SGIQuake's blank cursor is), host mode moves IRIX's pointer by the mouse's
raw motion instead of putting it where the host's cursor is, for SGIQuake's mouse look:
- The window adds up `WM_INPUT`'s raw motion in host mode too (`g_ms_rdx`, `g_ms_rdy`); `mouse_poll`
  keeps it while the cursor is hidden and drops it otherwise.
- It is taken as a mouse's counts: made pixels through the pointer's own acceleration where that is a
  plain ratio, as IRIX makes a mouse's (`irixptr_ratio`: a threshold of 0, so SGIQuake's 1/4 is four
  counts a pixel; otherwise, X's default 2/1 past 4 among them, a count a pixel), what is left of a
  pixel kept for the next poll.
- Nothing is written. Each block's counts are the most whose motion through the acceleration doesn't
  pass the pixels owed (`irixptr_counts`: `adjustDelta` inverted, a binary search of 0-120 counts),
  and the rest waits for the next block. So the kernel moves the pointer exactly so, from wherever the
  guest has put it. Under Quake's 1/4, 120 counts carry 30 pixels.
- Blocks go as fast as the DUART takes them, and the mouse is polled every millisecond of the
  device clock (host/b2r.asm `dev_due`): on host time, in every mode. A button change goes at
  once, where the pointer is (its position in the ring isn't used).
- When the cursor shows again (Quake quits), the host's cursor is sent to the guest's pointer, as
  after a move of the guest's.

Why: SGIQuake full screen hides its cursor, turns by each motion event's distance from the screen's
centre times 4 x `sensitivity`, and warps the pointer back there (`IN_MouseMove`, `IN_CenterMouse`
in `quake.gl.o32`). Following those warps (as above) loses whatever the mouse does between Quake's
read and Windows moving its cursor a `cur_tick` later, and the view turns jumpily; writing the
pointer from where Quake has put it loses a block's motion whenever a warp comes while the block is
out, which with the mouse moving is most frames. Relative blocks land on top of a warp. What the
kernel does between Quake's read and its own warp is still lost, as on the real machine.

**Measured** (2026-11-30, `--mouse-log`, `tools/mouselog.py`; 56 s, 70 s and 97 s of play): polls
1.06 ms apart (median; 2.5 ms at the 90th percentile), the largest backlog 25 and 42 pixels. IRIX's
pointer itself moved by the blocks only every 19.5 ms (median): IRIX's DUART driver passes what it
has received up to the mouse's STREAMS module every `duart_rsrv_duration` clock ticks, 2 (`HZ/50`,
20 ms) by SGI's default (`/var/sysgen/master.d/sduart`, whose comment offers 0 for less latency; 2
in the 6.2 CD's `/unix`). So the serial mouse reaches X at 50 Hz, on the real machine as here, and a
game at 60 frames a second can't see new motion in every frame: SGIQuake did in 61% of them. With
the tunable at 0 (IRIX's own configuration, `autoconfig`:
[irix-software.md](irix-software.md#sgiquake-on-the-crimson), "The mouse") the pointer moved every
1.8 ms and SGIQuake read new motion in 75% of its frames ("a lot more playable", Ty). What is
missing then is the game's own: the X server makes its warps at frame boundaries, when Quake sleeps
for the retrace, and SGIQuake never flushes its warp, so one asked for in a frame is made at the end
of the next (INFERRED from `quake.gl.o32`: `XWarpPointer`, no `XFlush`, `XPending` once a frame).

**The hot spot** for the host's cursor: the kernel's (`irixcur_ptr`, IRIX 5.3 and 6.2:
[irix-cursor.md](irix-cursor.md)), else measured from the chips once the pointer has been still
`HM_QUIET_HOT` (24) polls: the pointer less the glyph's top-left, the chips' x - 330, y (the video
format's `cursor_fudge_x` and `cursor_fudge_y`: [re-display.md](re-display.md#the-cursor)). With two
displays, those of the one the pointer is on.

**Why not steer the guest's cursor** with relative blocks through IRIX's acceleration: tried first,
it moved smoothly, but clicks took up to seconds and drags were slow whenever the model of the
acceleration was in doubt (up to 383 polls of waiting in one session, 2026-11-29).

**The report.** At the end of a run `mouse_report` logs: `mouse: IRIX's pointer: M moves, C button
changes in host mode (waits of W polls on average, X at most), G moves of the guest's own followed,
R blocks of relative motion (its cursor hidden); lost L times, not found N times; on raw motion for
want of it: S searches, F blocks that told none apart, host mode again H times`. With two displays
or three it goes on, once the pointer has been sent across: `; sent to another display A times, and
B that the X server didn't take it there`.

**The check:** `build/mousetest.exe` ([test/mousetest.asm](../test/mousetest.asm); `build.ps1 -Test`
runs it), a simulated IRIX written apart from `sys/mouse.asm` and `sys/irixptr.asm`:
- 4 MiB of guest RAM (four of the search's slices) with decoys, a stale `idevPtrInfo` and the live
  one;
- the 3-byte FIFO, drained between polls (a lazy guest: every 4th poll);
- the kernel moving the live structure through its own transforms and bounds;
- the X server taking each changed axis, recording button changes where its pointer is, warping
  and grabbing;
- the window making warps a few polls late, turning the capture to raw motion for `g_ms_noptr`
  (`g_ms_fb`), and host mode on again a few polls after `g_ms_found`, its cursor put there;
- with two displays, the X server with a screen on each: a pointer clamped at an edge with a screen
  past it goes to that screen's near edge, its cursor shown there a few polls later.

The checks: found among the decoys and the stale copy (which isn't touched); far moves in one block;
the screen's corners; clicks in place and elsewhere (the button down within 4 polls); a drag; the
guest warping its pointer (not undone by the old position); a grab's bounds; one count two pixels; y
inverted; SGIQuake's 1/4 past 0 (one count no pixel) with its warp to the centre; its cursor hidden
(relative: the raw motion from where the guest put the pointer, its warps not followed, a click
where the pointer is with the motion after it, a lazy guest, a warp while a block is out, more than
a block's worth, the cursor shown again); a lazy guest; X restarting (lost, found again); drive.py's
events; an unknown kernel's hot spot; none at all (host mode falls back, drive.py's events home and
step); a capture before X (on raw motion: the motion goes through; searches with nothing to find,
then with a stale copy alone, whose blocks hold the raw motion without losing any and come at most 5
times in 12,000 polls; nothing logged); X then opening the mouse while the mouse moves at every poll
(found, host mode again with no new capture, the pointer not moving between the find and host mode,
two lines logged); X restarting under SGIQuake's 1/4 (told apart by two counts, host mode never
falling back); a window 1500 polls late to turn the capture to raw motion, the pointer found by host
mode meanwhile (told again: host mode again); a reset under host mode and a capture while a PROM
runs (raw motion at once, all of it, the stale copies left alone for 20,000 polls, drive.py's events
homed and stepped; then X started and found); two displays, the second one larger (to the other and
back, its hot spot, a click made there, a drag across, an X server slower to say where its pointer
is than to show it, the guest moving it there, a grab that confines it, X's screens the other way
about and one over the other, an X server with one screen, drive.py's events there; three displays,
to the far one through the middle and back, with X's screens in their order and the other way
about). Each of the four before the two displays fails without the part it checks (the code changed
by hand): with the raw motion not held, the pointer isn't found; with a block of one count, Quake's
case falls back; without the longer waits, the stale copy's blocks come 10 times; without telling
the window again, the raw motion stays held and host mode never comes back.

The simulated drivers drop a block with a count of -128 to -121, as the real ones do, and the checks
send sudden motion each way: 1 to 500 counts on raw motion, and in relative mode more than a block
carries.

#### On raw motion until IRIX's pointer is found

When host mode finds no pointer, the window turns the capture into `--raw-mouse`'s (`cur_raw`: no
host cursor over the window, the guest's drawn by present.comp, `WM_INPUT`'s motion and buttons to
the guest) and sets `g_ms_fb`, and `mouse_poll`, on the raw path, goes on looking for the pointer:
- **Every `IP_AGAIN` (1024) polls**, about a second, a search: the scan a 1 MiB slice of RAM a poll
  (`irixptr_part`; a whole scan stops the guest 3.2 ms), the raw motion going on meanwhile. With no
  candidates nothing else happens, so a kernel whose pointer is never found keeps its raw motion,
  with no stall and nothing logged after the first "not found".
- **Candidates:** the raw motion is held (the window goes on adding it up, its button changes wait
  in the ring) until `IP_QUIET` (64) polls have gone by with nothing for the DUART, so that every
  block before has reached IRIX's pointer: IRIX's DUART driver passes on what it has received
  every `duart_rsrv_duration` ticks, 20 ms by SGI's default
  ([relative mode](#relative-mode-the-guests-cursor-hidden), "Measured again"). Then the
  candidates are looked at once more (`irixptr_again`: the guest ran through the slices, and one
  may have been freed or moved) and the telling-apart block is sent. The raw motion stays held
  until it has moved one, or `IP_CWAIT` (64) polls: a raw block taken with it would move the live
  pointer by more than the block says, and none would be found.
- **Found:** the window is told where the pointer is (`g_ms_found`). At its next tick (`cur_tick`,
  every 16 ms) it puts Windows' cursor there, where the guest has just drawn its own, so nothing
  jumps, and starts host mode as a capture does (`cur_start`). The raw motion stays held until
  then; what the mouse did in that tick is dropped, as host mode drops raw motion. Logged:
  `mouse: IRIX's pointer found while the capture was on raw motion: host mode again`, after
  irixptr's line. A pointer already known when the capture goes to raw motion (host mode found
  it after all, the window having taken more than `IP_AGAIN` polls to act on `g_ms_noptr`) is
  told to the window at once in the same way, so the raw motion isn't held for ever.
- **None moved** (a stale copy alone, or the DUART refusing the block: X gone): raw motion again,
  and the next search waits twice as long, up to `IP_AGAIN << IP_BACKOFF` (4096) polls, about 4 s.
  Each such block held the raw motion for nothing (a tenth of a second or so) and moved whatever
  reads the mouse by a step. The cap stays low because a guest rebooted in the same run may keep
  its old X server's structures in RAM (not checked), and they shouldn't keep the new one's
  pointer waiting long.
- Bytes for the mouse wait until the X server opens it ([above](#three-kinds-of-host-events)): a
  raw block waiting there holds up the searches too, and once X has opened the mouse the next one
  comes at once.
- Release ends it (`cur_stop`), and a new capture looks again at once with a whole scan.

#### In a boot PROM

The Onyx's IO4 PROM draws its console with the RealityEngine2 when `console` is `g`
([ip19.md](ip19.md#irix-6522), "Booting"): a panel with a "Stop for Maintenance" button while the
machine starts, the System Maintenance Menu, its dialogs, and the command monitor's text window with
a "Done" button. It moves a pointer of its own by the mouse's blocks, two pixels a count (measured),
and its buttons take clicks. The other boards' PROMs have text menus (seen; whether they read the
mouse at all wasn't looked at).

While a PROM runs there is no IRIX's pointer, at most the copies that a reset has left in RAM. So
`mouse_poll` is told so (`prom_runs` in host/b2r.asm: on the Onyx until CPU 0 has had its clock's
interrupt on since the reset, sys/ip19.asm `ip19_os`; on the other boards while CPU 0's Status.BEV
is set), and then:
- a capture goes to raw motion at the window's next tick, what the mouse did till then kept.
  Logged once: `mouse: captured while a boot PROM runs: ...`;
- no pointer is looked for and one known is forgotten, so nothing is written to RAM and no block
  goes out but the mouse's own. drive.py's events home and step, a pixel a count, so in the IO4 PROM
  they end up twice as far as they should;
- once an operating system runs, the search starts, as above.

A search there would read all of RAM, 0.4 s of the Onyx's 16 GiB with the guest stopped and the
mouse's motion lost, find a stale copy after a reset, and move the PROM's pointer by a block of
ours.

**When the IO4 PROM looks at the mouse.** Only while it reads or writes its console or waits for
the network (CONFIRMED in its code: `_scandevs`, 0x8181CE90, is called from its Read, Write,
GetReadStatus and the like, and from the network's waits), not while it sets up the boards, reads
the disk or loads the kernel. Then the pointer stands still, what the mouse does adds up, and the
next look takes all of it. The same goes for IRIX until the X server opens the mouse. So during a
start the mouse works for a few seconds only: the panel looks at it for 5 s of the CPU's Count,
which took 4.2 s of the host's time with 24 CPUs and 0.8 s with two (2026-12-21), and stays on the
screen, dead, while the kernel is loaded; with 24 CPUs the X server took the mouse about a minute
later. A real Onyx must do the same (INFERRED from the PROM's code; not compared with one). At its
start, and after an error page's "Return", the PROM puts its pointer at 800,384, whatever the mouse
did before, and a click made before the button is there goes nowhere.

While the PROM does look, a hand's quick motion is never lost: 44 flicks of 400 counts in 80 ms on
the panel and in the menu, with 24 CPUs. It takes 242 of the host's counts to the left or down
between two looks.

#### Two displays or three

With two RealityEngine pipes, or the Onyx's three ([re-pipes.md](re-pipes.md)), the X server has a
screen on each display and one pointer, on one of them at a time. Its `idevPtrInfo` holds x and y on
that screen, and not which screen it is; with IRIX 6.5's Xinerama too, which makes one screen of
them for X's clients (CONFIRMED on the Onyx: bounds 0..1279 on every display,
[re-pipes.md](re-pipes.md#xinerama-on-the-onyx)). So a place, here and in gfx/screen.asm, is a
pipe's display and x, y on it.

- **Which display the pointer is on** (`g_ms_pipe`): the one whose cursor chips show a cursor. As
  its pointer changes screens, X turns the one's cursor off and the other's on (CONFIRMED in IRIX
  5.3's `Xsgi` and its `re.so`, `venCursorOn`; INFERRED the same in 6.2's and 6.5's). While two or
  none show one, it is the one it was on.
- **To another display** the pointer goes as a mouse takes it there, off its screen's edge: `x, y`
  is written at the bound on that side, and the block's counts push on past it. The kernel clamps
  the pointer there and says so in its event (`idevGenPtrEvent`). X then looks for a screen on that
  side and puts the pointer at that one's near edge, as far down (or across) as it was (CONFIRMED in
  5.3's `Xsgi`, 0x100599FC and 0x10019CF4). So the other axis goes to the target's, and the next
  block puts the pointer on the target. A button change made on the other display waits in the ring
  till then, as it does for any move.
- **Off which edge:** as X has its screens, whatever `--layout` makes of them on the host. X's own
  order is screen 0 on the left (with `-stacked`, at the bottom), so pipe 0's right edge and pipe
  1's left come first. An edge X doesn't cross, with no button held, gives way to the next
  (`cr_edge`); one that has worked before, only at the second failure. Each display has two such
  edges, towards the pipes after it and towards those before, so with three the middle one's are
  found apart. X's screens are in a line (CONFIRMED for three on the Onyx, run p3a), so a display
  two away is reached through the middle one: an arrival there is taken as arriving, and the push
  goes on from it. An arrival on the other side from the one pushed towards teaches both: that
  edge goes the other way.
- **X may not take it across:** during a grab that confines the pointer to a window (the window
  manager's, moving one: INFERRED), or with an X server that has one screen. After `CROSS_WAIT`
  (512) polls there is a wall (`g_ms_wall`). The host's cursor goes back to the pointer and is
  clipped to its display, and a button change made on the other is made where the pointer is. The
  next push waits until no button is held or, when none was, `CROSS_WALL` (512) polls, twice as long
  each time while no edge has worked (16 s at most, `CROSS_BACKOFF`).
- **Relative mode and raw motion** need none of it: X takes the pointer across by itself then, as on
  the hardware.
- **In two windows** (`--layout docked` or `apart`) the host's cursor is clipped to the window with
  the capture. Where the mouse pushes on past its edge and the layout has the other display there,
  the host's cursor is put in the other window and the capture goes with it (gfx/screen.asm
  `cross`).

## The host window's input (`gfx/screen.asm`)

### The UI thread

`screen_init` makes the process per-monitor DPI aware (so Windows doesn't scale the client area or
posted coordinates), then starts `ui_thread` and waits for it
([gfx/screen.asm:1371-1425](../gfx/screen.asm#L1371)). `ui_thread`
([gfx/screen.asm:1777-2119](../gfx/screen.asm#L1777)) registers the window class, creates the windows
(one, or with two pipes and `--layout docked` or `apart` two), registers the mouse for raw input
(usage page 1, usage 2) to the window, or of two to the one with the focus, signals `ui_ready`, and
pumps the windows' messages for the rest of the run. The emulator never pumps: a title-bar drag
(DefWindowProc's modal loop) doesn't stop the guest, and a long emulated stretch doesn't leave the
window "not responding" or stall the keyboard hook ([gfx/screen.asm:59-63](../gfx/screen.asm#L59)).
The two threads meet only at the rings, the accumulated motion and a few flags.

The title bar's menu has a line for each CD-ROM drive ([files.md](files.md#cds)), one for copying
files ([files.md](files.md#copies)), one for the shared folders
([files.md](files.md#shared-folders)) and one for the size of IRIX's desktop
([window.md](window.md)), and files can be dropped on the window (`WM_DROPFILES`,
[files.md](files.md#drops)) and dragged out of it ([files.md](files.md#drags-out)). Six hooks, which
[host/control.asm](../host/control.asm) sets, do that: `g_scr_menu` adds the items to each window
the thread makes, `g_scr_popup` brings those of "Desktop size" up to date as the menu opens
(`WM_INITMENUPOPUP`), `g_scr_syscmd` is told which one was chosen (`WM_SYSCOMMAND`), `g_scr_drop` is
given what was dropped, `g_scr_out` is told when the mouse pushes on past the window's edge with a
button held, and `g_scr_close` says whether a window that is being closed (`WM_CLOSE`) may go: not
before the person has answered, while IRIX is up ([system.md](system.md) 3.9). What is chosen or
dropped is only posted to the control thread, which asks `scr_spot` for the place on the guest's
display that a drop was made on; `g_scr_out` is [host/dragout.asm](../host/dragout.asm)'s, which has
Windows' side of a drag on the UI thread. gfxview, which hasn't those modules, has none of it. The
menu's first two lines, "Full screen" and "Actual size (1:1)", are the window's own
([gfx/screen.asm](../gfx/screen.asm) `win_menu`).

In B2R's interface (`--home`, [interface.md](interface.md#a-machines-window-in-a-tab)) the window
lies in another process' window, and its menus are shown by that one. Its input is taken here all
the same, with these differences: raw motion is registered with `RIDEV_INPUTSINK`, since Windows
counts the other program as the one in front, for as long as that says that it is (`WM_SCR_FRONT`);
a capture takes the keyboard's focus with `SetFocus`; and when Ctrl+Alt has ended one and the keys
are up, the interface is told (`WM_HOSTED`), so that the keyboard is its own again.

### Shared state

| Symbol | Producer (UI thread) | Consumer (emulator thread) |
|---|---|---|
| `g_ms_ring[64]`, `g_ms_head`, `g_ms_tail` | `ms_push` writes the event, then `g_ms_tail` | `mouse_poll` reads, advances `g_ms_head` |
| `g_kb_ring[64]` (bytes), `g_kb_head`, `g_kb_tail` | `kb_push` | `kbd_poll` |
| `g_ms_rdx`, `g_ms_rdy` | `lock add` of raw motion (in host mode too); `xchg` in `ms_buttons` and `capture` | `xchg` in `mouse_poll` (host mode: kept for relative mode, else dropped) |
| `g_cur_blank` | `cur_build`: the guest's cursor shows nothing; `cur_start`, `cur_stop` clear it | `mouse_poll`: relative mode |
| `g_ms_host`, `g_ms_hpos` | host mode while captured; the place the host's cursor is at | `mouse_poll` |
| `g_ms_warp`, `g_ms_hot`, `g_ms_hot_ok` | `cur_tick` takes the warp (`xchg`: a place, bit 31); `cur_build` reads the hot spot | `mouse_poll` writes them |
| `g_ms_wseq` | `cur_tick` counts each warp made (after `g_ms_hpos` is set there) | `mouse_poll`'s hold ends |
| `g_ms_bx`, `g_ms_by` | `cur_tick` clips the host's cursor to them | `mouse_poll` writes the pointer's bounds (min \| max << 16) |
| `g_ms_pipe`, `g_ms_wall` | `cur_tick`, `cur_look`: the display the bounds are on; with the wall up, the host's cursor is kept to it | `mouse_poll` writes them: the pipe whose display the guest's pointer is on; 1 while X keeps it there ([two displays](#two-displays-or-three)) |
| `g_ms_noptr` | `cur_tick`: the capture becomes `--raw-mouse`'s while the pointer is looked for (`cur_raw`); `cur_start` clears it | `mouse_poll` sets it: IRIX's pointer not found |
| `g_ms_fb` | `cur_raw` sets it (before host mode ends); `cur_start` (after host mode starts) and `cur_stop` clear it | `mouse_poll`: on the raw path, the search for IRIX's pointer, and the raw motion held while it tells candidates apart |
| `g_ms_found` | `cur_tick` takes it (`xchg`): Windows' cursor put there, then `cur_start`; `cur_start` clears a stale one | `mouse_poll` sets it when the search finds the pointer: its place, bit 31 |
| `g_vk_hmove` | counts every `WM_INPUT` (only sent while the window is in front, wherever the cursor is) | `gfx_frame` presents every refresh while it moves, so the monitor (which follows the window's presents) keeps Windows' cursor at full rate ([system.md](system.md)) |
| `g_cur_seq`, `g_cur_cmd` | (gfx/raster.asm, each pipe's thread: the cursor chips' glyph, colours and command) | `cur_tick` / `cur_build`; `mouse_poll`: which display shows a cursor |
| `g_cur_hosted` | `cur_build`, `cur_stop` | `disp_update` (no cursor from present.comp) |
| `g_vk_input` | set to 1 by any input | cleared by `pace` (`pace_mt` with the CPUs on threads) |
| `g_scr_press` | `press`, `scr_let_go`, `scr_keep`: the buttons the guest has down, and `<< 3` a count of presses; it stays as it is while the cursor is out of the window | host/dragout.asm's thread: whether it is still the same press |

Each ring has one producer and one consumer; a full ring drops the new event
([gfx/screen.asm:4017-4068](../gfx/screen.asm#L4017)). A place is a pixel of a pipe's display in one
word ([gfx/screen.inc](../gfx/screen.inc)): `x | y << 12 | pipe << 27`; `scr_at` makes it of a pixel
of the window, `scr_hit` of one of its picture, and `scr_point` goes the other way. Ring formats:
mouse, a place with the buttons in bits 26:24 (L 1, M 2, R 4), or with bit 31 (`MS_REL`) `dx & 0xfff
| (dy & 0xfff) << 12 | buttons << 24` (dx, dy clamped to +-2047); keyboard IRIS codes with bit 7 =
up.

### Capture and release

Input works like a virtual machine's (header [gfx/screen.asm:65-107](../gfx/screen.asm#L65)):

- **Capture.** While not captured, the host's mouse messages are eaten; a left, right or middle
  button press in the window captures (`capture`,
  [gfx/screen.asm:4070-4117](../gfx/screen.asm#L4070)), and that click isn't passed on. Capture
  resets the button and Ctrl/Alt state, discards accumulated motion, installs a `WH_KEYBOARD_LL`
  hook, clips the cursor to the picture in the window clicked in (`cap_clip`: not to the black
  beside it) and changes its title to "Ctrl+Alt releases the mouse and keyboard". With `--raw-mouse`
  it hides the cursor (`WM_SETCURSOR` returns no cursor over the client area). Otherwise `cur_start`
  begins host mode:
  - the target is where the cursor is;
  - a timer starts (`CUR_TIMER`, 16 ms, `cur_tick`): it makes the guest's moves of its own pointer
    on the host (`g_ms_warp`, then `g_ms_wseq`), clips the host's cursor to the pointer's bounds
    (`g_ms_bx`, `g_ms_by`; a pointer free on its whole display is free in the whole picture),
    rebuilds the cursor, and turns the capture into `--raw-mouse`'s while `mouse_poll` finds no IRIX
    pointer (`g_ms_noptr`, `cur_raw`; the timer goes on), then back to host mode once it is found
    (`g_ms_found`: [above](#on-raw-motion-until-irixs-pointer-is-found)); a tick queued from before
    a release does nothing;
  - the cursor is built (`cur_build`), and `WM_SETCURSOR` returns it.
- **The host's cursor** (`cur_build`). The guest's, as present.comp would draw it: the chips' 64 x
  64 glyph of 2-bit pixels in the DAC's colours 1-3, 0 transparent, at the hot spot `mouse_poll`
  found. It is built as a cursor resource for `CreateIconFromResourceEx` (user32 only), from:
  - the hot spot;
  - a 64 x 128 BITMAPINFOHEADER;
  - 32-bit colour rows, bottom first;
  - the AND mask's rows.

  In a window that shows the picture larger, the glyph is larger too: each of its pixels is 2 x 2, 3 x
  3 or 4 x 4 of the monitor's, by the whole number nearest to the picture's scale (a
  size between two is rounded, since a cursor has no filter). In one that shows it smaller, the glyph
  stays as it is, so that it can still be seen.

  **Clipped to the picture.** Windows draws a cursor over everything and never clips it to a
  window, but the guest's cursor chips show nothing past the screen's edge. So only the glyph's
  pixels inside the picture are kept; the rest are left transparent. Ty saw it with X's cross,
  which is centred on its hot spot: at the screen's edge, half of it showed past the window.
  - `cur_clip` works out the glyph's columns and rows inside the picture, from where Windows has
    the cursor now (`GetCursorPos`) and the hot spot and the size it was built with. `ClipCursor`
    keeps the hot spot inside the picture.
  - `WM_SETCURSOR`, sent for every move, builds the cursor anew when that changes. That happens
    only near an edge. `cur_tick` checks it as well (after a warp).
  - Windows moves the cursor before the window hears of the move. Coming fast at an edge, the old
    shape can show past it until the new one is set: microseconds on the UI thread, which does
    nothing else, so a frame at most.

  There is none while the guest's cursor is off or a crosshair (present.comp draws neither). If
  Windows won't make it, present.comp draws the guest's cursor. While Windows draws it,
  `g_cur_hosted` makes `disp_update` clear the slot's `CUR_CTL`, so present.comp doesn't draw it
  as well. `cur_tick` rebuilds the cursor when the glyph, colours, command (`g_cur_seq`) or hot
  spot change. It also moves the host's cursor where `mouse_poll` found the guest moving its own
  (`g_ms_warp`: `ClientToScreen`, `SetCursorPos`).
- **Mouse while captured, the host's cursor.** `WM_MOUSEMOVE` and the button messages give the place
  (`g_ms_hpos`: `scr_at`, the nearest pixel of the display there, or of the nearest one; in a picture
  made smaller, a pixel that the monitor has none for is still reached where B2R itself has put the
  cursor). A button
  change (`MK_` flags, against `ui_btn`) also queues an absolute event at its position. Raw input is
  ignored.
- **Mouse while captured, `--raw-mouse`.** `WM_INPUT`: mouse records
  with `MOUSE_MOVE_ABSOLUTE` (a tablet, RDP) are ignored; `lLastX` / `lLastY` are added to
  `g_ms_rdx` / `g_ms_rdy` (relative, unaccelerated); the button flags (L 1/2, R 4/8, M 0x10/0x20)
  update `ui_btn`, and a change queues an `MS_REL` event with the motion so far (`ms_buttons`).
  The wheel is ignored.
- **Keys while captured.** `kb_hook` ([gfx/screen.asm:5233-5347](../gfx/screen.asm#L5233)) takes
  every key before Windows does, so Win, Alt+Tab and the like reach the guest (only Ctrl+Alt+Del
  can't be had), and eats it. The scan code (`& 0x7f`) indexes `kb_plain`, or `kb_ext` when
  `LLKHF_EXTENDED` is set; unmapped keys (0xff) are not sent. `kb_down[128]` tracks which IRIS keys
  the guest holds: a down for a held key is a Windows auto-repeat and is not sent ("the X server
  repeats keys itself"); an up for a key never sent down is dropped.
- **Ctrl+Alt+Enter** makes the window fill the screen, or ends that (`win_key`, `win_full`,
  [window.md](window.md#using-it)). Ctrl+Alt has released the capture by the time Enter comes; it
  begins again once the three keys are up. The guest gets Ctrl and Alt down and up, as at any
  release, and no Enter.
- **Release.** Ctrl and Alt both down with no other key pressed since both were last up calls
  `release`, as does `WM_KILLFOCUS` or `WM_ACTIVATE` with `WA_INACTIVE` (not where the other of the
  emulator's two windows has the focus now). `release` unhooks, unclips, ends host mode or the
  search on raw motion (`cur_stop`: the timer, the cursor, the arrow back, present.comp drawing the
  guest's cursor again, `g_ms_fb` cleared), restores the title, and queues key-ups for every key in
  `kb_down` (so the Ctrl and Alt the guest saw go back up). If any button is held, it also queues an
  `MS_REL` event with no buttons.
- **Out of the window with a button held** (the host's cursor only: `--raw-mouse` has no place that
  could be one of Windows'). This is for files that are dragged out of the window
  ([files.md](files.md#drags-out)); the module for that decides, and calls these on the UI thread:
  - `push_out` adds up the raw motion past an edge of the client area while a button is held and the
    cursor is at that edge (`OUT_NEAR`, 2 pixels), if no other display takes the cursor there. At
    `OUT_PUSH` (64) counts it calls `g_scr_out`, and again after as many.
  - `scr_leave` lets the cursor out. It is a release, but the guest's button stays down and its
    pointer where it is, at the edge.
  - `scr_return` captures again, with the cursor in one of the windows and the same press going on.
  - `scr_let_go` lets the guest's button go, at the edge.
  - `scr_keep` leaves it down, because something in the guest still hangs from it. The next click in
    the window, which captures, takes it over: it goes up where the person lets go of that click.
  - `WM_SCR_ESC`, a message of the host's own to the window, types Escape in the guest.
- **`WM_SCR_AGAIN`,** another of the host's own, types left Ctrl, left Shift, F12 and the keypad's
  slash, SGI's keys that make IRIX's X server start again (`again_keys`;
  [window.md](window.md#when-irix-takes-a-size)): for the menu "Desktop size" and drive.py's
  `xrestart`.
- While not captured, the host's key messages (`WM_KEYDOWN/UP`, `WM_SYSKEYDOWN/UP`) are eaten too,
  so Alt and F10 don't open the window menu.

### Scan-code tables

`kb_plain` and `kb_ext` ([gfx/screen.asm:332-352](../gfx/screen.asm#L332)) map Windows set-1 scan
codes (128 each; `kb_ext` for E0-prefixed keys, lParam bit 24 / `LLKHF_EXTENDED`) to IRIS keyboard
codes from IRIX keyboard(7); 0xff means no such key. The 102nd key (0x56) is GERlessThan (111).
Pause (0x45 plain) and Num Lock (0x45 extended) are swapped by Windows' scan codes, and the tables
follow that (table comment). The code values come from keyboard(7) per the comment; the man page is
not in the repo.

### Scripted input (tools/drive.py)

drive.py posts messages to the window (class `b2r_re`, found by process id; of two, pipe 0's, or
after a step `window N` pipe N's, by its title) and marks them
([tools/drive.py:340-370](../tools/drive.py#L340)):

- mouse: `WM_MOUSEMOVE` with `MK_LBUTTON` / `MK_RBUTTON` / `MK_MBUTTON` and `MS_SCRIPTED` (0x1000)
  in wParam, x, y in lParam: a pixel of the window's picture, the guest's, whatever size the window
  has, so a script works at any;
- keys: `WM_KEYDOWN` / `WM_KEYUP` with the virtual key, and lParam = repeat 1, the scan code
  (`MapVirtualKeyW`) in bits 23:16, bit 24 for extended keys, bits 31:30 for an up, and
  `KB_SCRIPTED` (bit 25, a reserved bit);
- screenshots: `WM_APP + n` (`shot n`, each pipe's, handled by the host's `gfx_frame`).

`wndproc` ([gfx/screen.asm:3448-4015](../gfx/screen.asm#L3448)) passes marked messages on without
capture: a scripted mouse message queues an absolute event (the place x, y is in the window's
picture: `scr_hit`); a scripted key is translated through the same tables (scan code `& 0x7f`, bit
24 picks `kb_ext`) and queued, bit 7 from lParam bit 31. Unmarked host key messages are eaten. Once
any scripted message arrives (`vk_script`), the window refuses to capture, so a pointer passing over
the window can't disturb a scripted session. drive.py's step `give` (`WM_SCR_GIVE`)
ends that, for a session that a script has begun and a person takes over; without it the person's
clicks do nothing for the rest of the run, as the first such session showed. drive.py's steps are
`mouse X Y [LMR]`, `click X Y`, `type TEXT`, `key NAME...`, `give`, `shot N`, `window N`, `size WxH`
and `xrestart` ([tools.md](tools.md)). A batch run's window (`-N`, `g_vk_quiet`) shows without
taking the focus and stays under the others, in full screen too, and never activates; posted
messages still reach it.

## Pacing (`host/b2r.asm` `pace`)

Normally input needs no help: with the window the devices are on host time, so a key held for a
tenth of a second is held for a tenth of a second of guest time ([system.md](system.md) 3.7). With
`-f` they are on cycle time, and an idle IRIX runs many times faster than real time (idle CPUs'
cycles are skipped: [system.md](system.md) section 7; about 90 times, measured on 2026-10-30), so a
key held for a tenth of a second would be held for seconds of guest time: the X server auto-repeats
it, and double clicks never come close enough together. `pace`, called every `IO_CYCLES` of CPU 0
with `-f` and the window:

1. If `g_vk_input` is set (any mouse or key input, captured or scripted, and every `release`), clear
   it and note the host time (`pace_in`); if pacing was off, turn it on and anchor: `pace_q` = host
   now (QueryPerformanceCounter), `pace_c` = CPU 0's cycle.
2. If `PACE_SECS` (2 s) of host time pass with no input, pacing turns off: free running again.
3. While on: the cycles host time allows since the anchor are `(now - pace_q) * BOARD_CPU_HZ /
   qpc_freq`. If CPU 0 has run more than that since `pace_c`, `Sleep(1)` and check again. If it has
   run fewer (the guest is slower than real time), re-anchor at now: a busy stretch is never made up
   by racing later.

With a host thread per CPU (the default with several) the system thread can't hold the CPUs back by
sleeping:
`pace_mt` sets `g_limit`, the cycle no CPU runs past, to what host time allows since the anchor
plus `PACE_SLACK` (2 ms of cycles), with the CPUs' frontier `g_time` in place of CPU 0's clock
([cpu-threads.md](cpu-threads.md)).

Pacing only holds the guest back; it never speeds it up. See [system.md](system.md) for the run
loop and idle skipping.

## Emulator interface

| Symbol | Module | Contract | Called by |
|---|---|---|---|
| `void kbd_tx(u32 byte)` | kbd.asm | a control byte from the CPU | scn2681.asm `tx_out` (port 2) |
| `void kbd_poll()` | kbd.asm | feed DUART0 A | host run loop |
| `void mouse_poll()` | mouse.asm | make blocks, feed DUART0 B | host run loop |
| `g_ms_ring`, `g_ms_head`, `g_ms_tail`, `g_ms_rdx`, `g_ms_rdy` | screen.asm | mouse input | mouse.asm |
| `g_kb_ring`, `g_kb_head`, `g_kb_tail` | screen.asm | key input | kbd.asm |
| `g_vk_input` | screen.asm | input seen | host `pace` / `pace_mt` |
| `void pace()` | b2r.asm | hold guest time to host time | host run loop, after `gfx_tick` |
| `void pace_mt()` | b2r.asm | `pace` with the CPUs on threads: sets `g_limit` | the system thread's host side |

`mouse_poll` and `kbd_poll` run every millisecond of the device clock, after a round of the run
loop (`dev_due`, on either clock); `pace` runs with `poll_input`, `con_flush` and
`gfx_tick` every `IO_CYCLES` (256,000 cycles of CPU 0)
([host/b2r.asm:5028-5052](../host/b2r.asm#L5028)).

## Evidence

| Claim | Class |
|---|---|
| Keyboard control bits, config request 0x10, reply 0x6e | Known (gfx_kb.h) |
| Keyboard 600 baud, odd parity; key codes 0-109, bit 7 up | keyboard(7), cited by the code, not in the repo |
| DIP switch byte 0 | GUESS |
| Mouse block format and button bits | Known (mouse.h; mouse(7) per the code) |
| Mouse DUART programming (MR1 0x13, CSR 0x99) | Seen with -U |
| 4-pixel steps land exactly | Checked (2026-10-31, "measured exact"); X's own acceleration on the Crimson is 2/1 past 4 (read from its pointer, 2026-11-29) |
| A count of -128 to -121 costs its block | CONFIRMED in the code of the IO4 PROM 4.21 and of IRIX 5.3's, 6.2's and 6.5.22's kernels; seen in the PROM's menu (2026-12-21: 250 counts of a made-up hand to the left or down moved nothing, with 120 the limit every pixel) |
| `MS_REL_DIV` 2 | GUESS (Ty's feel) |
| IRIX's acceleration rule, `idevDfltAccel` 8/3 past 8 | CONFIRMED in the code (5.3: `adjustDelta`, `idevTransformCoord`; the values in the 4D/480's `/unix`) |
| `idevPtrInfo`'s layout | The headers: IRIX 5.3, 6.2, 6.5.5, 6.5.30 `sys/idev.h`, identical |
| The Crimson's mouse pointer found by the scan | Seen 2026-11-29: one structure of 128 MiB, where the kernel's cursor was |
| X takes each changed axis of a pointer event; written `x, y` plus one count each way puts X's pointer there | CONFIRMED 2026-11-29 (scripted Crimson boot: a double-click logged the guest in; one axis alone kept X's other) |
| Host mode by IRIX's pointer | Checked offline (`build/mousetest.exe`), with drive.py on the Crimson and the 4D/480, and by hand on the Crimson (Ty, 2026-11-29: clicks instant, drags smooth) |
| The monitor follows the window's presents (Windows' cursor slowed while IRIX idles) | Ty's test 2026-11-29: choppy with IRIX idle after Ctrl+Alt, smooth with a demo running, windowed G-SYNC off; smooth idle too once the window presents while the mouse moves (`g_vk_hmove`) |
| The host cursor's resource format | Checked in Windows (`CreateIconFromResourceEx`, `GetIconInfo`, drawn on white and black: every pixel, 2026-11-29) |
| The host cursor clipped at the window's edge (`cur_clip`) | Built and reviewed 2026-11-29; not yet seen live |
| A capture made before X runs goes into host mode once the pointer can be found | Checked offline (`build/mousetest.exe`) and live on the Crimson, 2026-11-30 (captured during the boot, 1 search on raw motion, host mode again once, lost 0 times; on a disk with `duart_rsrv_duration` 0) |
| With two screens, X moves its pointer to the other one when a block pushes it past its screen's edge | CONFIRMED in IRIX 5.3's code ([two displays](#two-displays-or-three)); seen in IRIX 5.3 and 6.2 with scripted input, 2026-12-10 |
| `irixptr_scan` 3.2 ms for 128 MiB | Measured 2026-11-30 (`build/ip17/sgi/ramdump17.bin`, large pages, 12 runs cold and 12 warm, pinned 0x55550000): 3.2-3.9 ms |
| Homing distance enough | Design; not separately checked |

## Open questions

- **The host's cursor by IRIX's pointer** has been used by hand on the Crimson and the Onyx. The
  4D/480 (IRIX 5.3) has run it only through drive.py's login.
- **The search on raw motion's quiet wait** (`IP_QUIET`, 64 polls) is meant to outlast IRIX's DUART
  driver holding received bytes (20 ms by SGI's default). Polls come one every millisecond of the
  device clock in every mode, a late one's next keeping the phase, so the wait is 63-64 ms and can't
  fall short (on 2026-11-30 they came 1.06 ms apart on host time, the median of a live recording,
  and with every host side too). Not measured during a search. The one search by hand told the
  pointer apart at once, but on a disk where `duart_rsrv_duration` is 0: SGI's default of 20 ms
  hasn't been tried.
- Which path makes the monitor follow the window's presents with windowed G-SYNC off (G-SYNC by
  independent flip or an overlay plane, or Windows' dynamic refresh rate) isn't known; presenting
  while the host's mouse moves covers either.
- A transform that makes nothing of one count (threshold 0, a ratio under one half) can't move an
  axis one count at a time: not handled. `IDEV_CURVE` isn't modelled (not on for the mouse, per
  `adjustDelta`'s notes).
- **Two displays** have had scripted input only: the host's cursor going from one to the other by
  hand, in one window and in two, and 4Dwm's grab have not been tried.
- Scripted key messages are not filtered for repeats as the hook's are, but drive.py never sends
  repeats.
- A scripted mouse message while captured still queues an absolute event and stops future captures,
  but does not release the current capture.
- `MS_REL` motion is clamped to +-2047 per axis per event in `ms_buttons`; accumulated motion beyond
  that is lost. It can only build up while `mouse_poll` isn't taking `g_ms_rdx/rdy` (the ring is
  non-empty, or the emulator thread is busy between polls).
- The mouse wheel and keyboard lights, beeps and clicks are dropped; nothing shows the guest's
  keyboard LEDs.
- The keyboard's DIP byte selects the key map; a non-US map has not been tried.

## Sources

- [sys/kbd.asm](../sys/kbd.asm): the IRIS keyboard on DUART0 channel A.
- [sys/mouse.asm](../sys/mouse.asm): the IRIS serial mouse on DUART0 channel B; host mode.
- [sys/irixptr.asm](../sys/irixptr.asm): IRIX's pointer (the mouse's `idevPtrInfo`), found in guest
  RAM, read and written.
- IRIX's `sys/idev.h` and `sys/shmiq.h` (5.3, 6.2, 6.5.5, 6.5.30): the pointer's
  structure and events.
- [test/mousetest.asm](../test/mousetest.asm): host mode against a simulated IRIX.
- [test/screentest.py](../test/screentest.py), [test/screentest.asm](../test/screentest.asm): the
  window's input with Windows, the person's hand and the guest played.
- IRIX 5.3's `/unix` (`build/re/unix53/unix53_ip15.dis`: `adjustDelta`, `idevTransformCoord`,
  `ms_open`; `build/re918/unix`: `idevDfltAccel`).
- [gfx/screen.asm](../gfx/screen.asm), input parts only: the UI thread, `wndproc`, raw mouse input,
  the low-level keyboard hook, capture / release, the scan-code tables, the rings. Its displays and
  windows are [re-pipes.md](re-pipes.md).
- IRIX 5.3's `Xsgi` and `re.so`, read in IDA: the X server's pointer on two screens.
- [host/b2r.asm](../host/b2r.asm) `pace`, `pace_mt`: with `-f`, guest time held to host time
  after input.
- [tools/drive.py](../tools/drive.py): scripted mouse and key messages ([tools.md](tools.md)).
- IRIX 5.3's `sys/gfx_kb.h`, `sys/mouse.h` and `sys/idev.h`.
