# Two or three RealityEngine pipes

`b2r --pipes 2` gives the machine two RealityEngines, as a SkyWriter has, and on the Onyx
`--pipes 3` gives it three. Each is a whole pipe: its own boards, microcode, frame buffer and
display. IRIX finds them all, its X server puts a screen on each, and the pointer goes from one to
another, but no window does
([Two screens, never one, before IRIX 6.5](#two-screens-never-one-before-irix-65)), unless IRIX
6.5's Xinerama makes one screen of them on the Onyx ([Xinerama on the Onyx](#xinerama-on-the-onyx)).
On the host the displays are one wide picture in one window, pipe 0's on the left, or whatever
`--layout` says. [gfx/pipes.asm](../gfx/pipes.asm) makes the pipes,
[gfx/screen.asm](../gfx/screen.asm) puts their displays on the host's screen, and
[sys/mpg.asm](../sys/mpg.asm) is what the CPUs see of them.

Decision (Ty, 2026-12-10): two pipes, "but work to keep the layout configurable". Today's ideal is
a single window with a single wide frame buffer for two 1280 x 1024 displays side by side, with no
pixels between them, the primary pipe's on the left: the default. Other layouts that must be
possible: a window a pipe, the two docked so that they move as one, either pipe on the left, one
above the other, and a resolution and an RM count of each pipe's own. A native GUI may set it one
day.

Decision (Ty, 2026-12-18): three pipes on the Onyx, meant for 24 CPUs at 250 MHz,
16 GiB, three pipes of four RM5s each, and Xinerama. The third pipe is on a second IO4
([ip19.md](ip19.md) "The machine here").

## Status

As of 2026-12-30:

- **Works** ("Checks", below): IRIX 6.2 on the Crimson and IRIX 5.3 on a 4-CPU 4D/440 boot with two
  pipes to the desktop on both displays, the pointer reaches either (and typing, tried on the
  Crimson alone), and GL programs run on both.
- **Seen on the screen**, on the Crimson: both displays in one window, the default, and a window
  each, docked and moved about; both minimised and restored. Two pipes of four RM4s each, on a
  Crimson of 256 MiB, in ordinary use.
- **Three pipes**, the Onyx with R4400s or R10000s, IRIX 6.5.22 (24 CPUs, 16 GiB, four RM5s a pipe):
  the desktop on three screens, atlantis on the third, the pointer from every display to every
  other; with Xinerama one screen of the three, atlantis on it, and the pointer as before; GL
  programs on each pipe at once, and one GL program on all three. On the graphics card (2026-12-23,
  R10000s): three displays in one window, OpenGL Multipipe's windows across two and three of them at
  60 frames a second.
- **OpenGL Multipipe**, SGI's software for GL windows across the displays (version 2.5.2.2) runs on
  the Onyx with three pipes, and with two settings that a RealityEngine needs a window across two
  displays is drawn as on one ([OpenGL Multipipe](#opengl-multipipe)). Version 1.4.2, for o32
  programs too, does the same without settings (not tried in a window yet:
  [below](#version-142-o32-programs-too)).
- **A size of its own for each display** (the R10000
  Onyx, two pipes; tried on a Windows desktop that nobody sees, without a graphics card): from the
  start, and changed while the machine runs, in one window and in docked ones
  ([window.md](window.md), "Checks").
- **Not seen yet:** docking by hand, `apart` windows, the other layouts, the mouse captured over two
  displays, IRIX 5.3's two pipes, and windows of any size. Speeds are measured under the Vulkan
  validation layer alone, as every run on the screen was ([Speed](#speed)).
- **At most 4 CPUs** with two pipes, but on the Onyx ([The machine](#the-machine)).
- **Known faults:** on the Power Series, OpenGL's vertex arrays on the second display go to the
  first pipe, SGI's own bug ([What IRIX does](#what-irix-does)).

## Options

| option | what it does |
|---|---|
| `--pipes N` | N RealityEngine pipes, 1 (the default), 2, or 3 on the Onyx alone; with `-G`, whose EEPROM all have. Two are refused with more than 4 CPUs, but on the Onyx. |
| `--layout WORD,...` | Where the displays are on the host's screen ([The layout](#the-layout)) |
| `--rms N[,N[,N]]` | Each pipe's RM count, pipe 0's first; the last N is also for the pipes after it |
| `--rmtype T[,T[,T]]` | Each pipe's RM type, 4 (RM4, the default) or 5 (RM5: [re-raster.md](re-raster.md#texture-memory-and-the-rm-type)), in the same way. A pipe's RMs are all one type |
| `--vof FILE[,FILE[,FILE]]` | Each pipe's video format, in the same way; an empty FILE is none (`,FILE`: pipe 0 has none, the others FILE) |
| `--size WxH[,WxH[,WxH]]` | Each display's size, in the same way, in the place of a format's ([window.md](window.md)) |
| `-W`, `-F`, `-g`, `-K` | Each pipe writes a file of its own: pipe 0's as the option names it, pipe n's with `_pn` before the extension (`-g run.mpgtrace`: `run.mpgtrace`, `run_p1.mpgtrace` and `run_p2.mpgtrace`) |

Every other option is for every pipe. `gfxview` takes two or three streams, and `--layout`, in the
same way ([tools.md](tools.md)).

## The layout

Each pipe has a display: its frame buffer as its DG2 shows it, the size of its video format's
active area. `--layout` takes words, separated by commas, about two things.

How the displays lie, each from the one before:

| word | where pipe n's display is |
|---|---|
| `side` | right of pipe n-1's, with no pixels between them (the default) |
| `stack` | below pipe n-1's |
| `+X+Y` | its top left corner X pixels right of pipe n-1's and Y below; `-X` is left of it, `-Y` above. A place over another display is refused: the log says so, and they go side by side |
| `swap` | added to any of these: the pipes in the other order (`side,swap`: the last pipe's on the left, pipe 0's on the right) |

And in which windows:

| word | the windows |
|---|---|
| `one` | every display in one window (the default) |
| `docked` | a window each, edge to edge, that move as one |
| `apart` | a window each |

Displays of different sizes line up at the top side by side, and at the left stacked; what they
leave of a window is black. With one pipe there is one window, and the layout says nothing.

These places are in the guest's pixels. A window can have another size than its displays take, and
then they are scaled all together, so that each keeps its place beside the others
([window.md](window.md#the-picture-in-the-window)).

**Docked windows.** Dragging any docked window's title bar moves them all. With Shift held it
leaves the others, and dragged to within 16 pixels of another window's edge it snaps there, and
docks when the drag ends with it touching one: so `apart` windows can be docked by hand, and docked
ones rearranged. Minimising or restoring one does it to all of them, and activating one raises the
others. The edges that meet are those on the screen
(`win_rect`): Windows' own rectangle for a window is larger, by margins at the sides and the bottom
that aren't drawn, some 9 pixels each. Each window keeps the line drawn around it, so
about 4 pixels are left between the displays. Only `one` leaves none. When a docked window gets
another size, by its border or because its display has another, the windows at its right and bottom
edges move so that they still touch (`dock_mark`, `dock_follow`).

**As data.** A window is a `win_t` ([gfx/screen.inc](../gfx/screen.inc)), and a pipe's `scr_win`,
`scr_x` and `scr_y` say which window its display is in and where in it. Everything else goes by
those: the windows the UI thread makes, what a present draws where (gfx/vk.asm `win_draw`), and
which display's pixel a place in a window is (`scr_hit`, for the mouse). Only two functions know
the layout's words: `scr_layout` reads them, and `scr_place` works the rest out from what it read.
A GUI's own settings would come in at the same point, before `screen_init` makes the windows.
When a display gets another size while the machine runs, `scr_place` runs again with the same words,
and the windows go with it (`scr_sized`). Other words while it runs aren't built:
the windows would have to be made again.

## When a window is presented

A window with one display is presented whenever its pipe presents
([re-renderer.md](re-renderer.md)). A window with more can't be: each pipe presents at its own
times, up to as many presents as the monitor has refreshes for each, and a swapchain that shows
every present for a refresh would fall further behind with each one. So a pipe's present brings its
own display's image up to date, and `scr_gate` says whether the window is presented now:

- once a refresh at most, when nothing but drawing and the cursor has changed;
- when a program has swapped buffers, 3/4 of a refresh after the last present that showed a swap;
- while the programs on all its pipes swap at every refresh, when all have: so one present shows
  every new frame.

Otherwise the next look of any of its pipes' that finds the present due makes it (`scr_due`). On a
240 Hz monitor, with a program on each display swapping 60 times a second, the window was presented
181 times a second, nearly every swap in a present of its own (dp2, "Checks").

## The mouse and the keyboard

A click in any display captures them all. The host's cursor then moves over the whole window, and
the guest's pointer follows it from display to display. IRIX's pointer is on one of X's screens at a
time, and X moves it to the next when a mouse's motion pushes it past its screen's edge. So the
emulator takes it across as a mouse would: to the edge, then a push past it, after which X puts it
on the next display. With three, X takes it one screen at a time, so to a display two away it goes
through the one between. [sys/mouse.asm](../sys/mouse.asm) does it and its header has the rules,
among them how each display's edge each way is found, and what happens when X won't let the pointer
across, as while 4Dwm is moving a window (INFERRED). It counts in IRIX's pixels, whatever size the
window shows them in ([window.md](window.md#the-picture-in-the-window)).
Raw motion needs none of this: X takes the pointer across by itself then
([input.md](input.md#two-displays-or-three)).

## The machine

**The slots.** Pipe 0's MPG is in MP Bus slot 12, pa 0x17000000; pipe 1's in slot 13, pa
0x17400000. CONFIRMED in IRIX 5.3's and 6.2's kernels: `venice_edtinit` probes both addresses at
every boot, and makes a pipe of each whose `BOARD_ID` ends in 0xEE, in that order. An access finds
its pipe by pa bit 22 ([re-mpg.md](re-mpg.md#address-window)). Both boards have the GE8 EEPROM
that `-G` names, and DG2 EEPROMs of their own (`--vof`).

**Interrupts.** A pipe's interrupts come under five ids: 9 to 13 for pipe 0, 4 to 8 for pipe 1
(`VENICE_INTR_VECTOR`, venice.h; CONFIRMED in 5.3's `venice_edtinit`). The guest programs them into
the MPG's registers, so the model has no rule of its own for them.

**At most 4 CPUs.** An interrupt from one CPU to another carries the sender's MP Bus ID, 0 to 7, in
the same field. IRIX 5.3's kernel gives id n to CPU n (`slave_grabvectors`), and the driver then
gives 4 to 8 to pipe 1: CONFIRMED in the code. On a 4D/480 with two pipes the driver took CPU 4's
and CPU 6's messages for pipe 1's, "RE pipe 1: ODMA overflowed!" and "RE pipe 1: FIFO overflowed!",
and the kernel panicked while it was coming up (2026-12-10). SGI's machine with two pipes, the
SkyWriter, has two CPU board slots (Ty), room for 4 CPUs of an IP7's kind, so the two never met. So
`--pipes 2` is refused with more than 4 CPUs; `--system 4D/440` is an IP15 machine with 4, and
the Crimson has one.

**The Onyx** has no such limit: its pipes hang on the IO4, at adapters 2 and 3, and their interrupts
are levels of the Ebus that the driver chooses ([ip19.md](ip19.md) "The graphics adapter"). Two
pipes ran with 8 and with 24 CPUs under IRIX 6.5.22, GL programs on both at once (2026-12-17,
without a window). A third pipe is on a second IO4, at its adapter 2: IRIX takes at most two FCGs
on one IO4 ([ip19.md](ip19.md) "The machine here"). Three ran with 24 CPUs (2026-12-18, without a
window).

**3-way transfers.** One trigger address serves both pipes of an MP Bus machine. The halfword that
starts a transfer says which is meant, in bit 6 ([re-mpg.md](re-mpg.md#3-way-transfers)).

**Displays.** The retraces of the pipes come together while their video formats have the same
rate. SGI kept pipes' displays in step by genlock ([Genlock](#genlock)), which isn't modelled;
what a SkyWriter did isn't known.

## What IRIX does

**The first boot** with a second pipe relinks the kernel: `autoconfig` probes slot 13 too
(`gfx.sm`), so it says "Automatically reconfiguring the operating system" and then "Reboot to start
using the reconfigured kernel". Both pipes already work in that boot. The Onyx's first boot with
three does the same, its three pipes working in it.

**X** drives every graphics board it finds: screen n (`:0.n`) is pipe n's, with screen 0 on the
left (`-stacked`: at the bottom) and the others in their order, 0, 1 and 2 from the left with three
(CONFIRMED on the Onyx: the pointer went from pipe 0's display to pipe 2's by their right edges,
p3a). It knows nothing of `--layout`, so the pointer crosses at X's edges, wherever the displays are
on the host. In every IRIX here xdm's login is on screen 0, and 4Dwm manages every screen.
`DISPLAY=:0.1` starts a program on the second.

**GL** programs send most of their words by 3-way transfers, so each must set its pipe's bit:

| | how a GL program's pipe is told | |
|---|---|---|
| IRIX 5.3, Power Series | `libGLcore.so` and `libgl.so` OR 0x40 into the halfword on pipe 1 | CONFIRMED in the code. Not in `libGLcore.so`'s vertex arrays (`drawArrays*`), whose halfword is a constant: on the second display their vertices go to pipe 0. SGI's bug, left alone |
| IRIX 6.2, Crimson | nothing tells it | The next section |

### GL on a Crimson's second pipe

On the IP17 a program's stores to the pseudo 3-way page send its words
([ip17.md](ip17.md#pseudo-3-way-2026-11-14)), and the address of the last says which pipe, by the
same bit 6. Of everything in IRIX 6.2 that sends words this way, only X's `rec.so` sets it. The GL
libraries don't, and the kernel gives every program the one page, whichever pipe it draws on
(`venice_edtinit` fills each board's record from `get_trigger_addr`, which has one answer):
CONFIRMED in the code. A program on the second display had its 3-way words drawn by pipe 0, and the
rest by pipe 1, which then showed nothing (2026-12-10). Whether the hardware would have done better
isn't known. SGI's Crimsons had one pipe, and only an IP17 in a SkyWriter's chassis has two.

So the emulator makes IRIX give pipe 1's programs a page of their own:

- `pipe1-3way`, a fix in guest memory ([irix-fixes.md](irix-fixes.md)): ten words of
  `venice_edtinit` changed so that a board's trigger address is the board's own plus 16 MiB, pa
  0x18000000 for pipe 0 and 0x18400000 for pipe 1. `-x` leaves it out.
- The RMP model takes pa bit 22 as pipe 1 (sys/ip17.asm `p3way_store`). That is the emulator's own
  rule, no hardware's.
- The RMP's latches, a set for each pipe. A program's words wait in them between its stores, and
  two programs, one on each pipe, are not kept from each other by the kernel's switching, which is
  a pipe's. `sys/ip17.asm` has the rule for which set the kernel saves and restores.
- The second pipe's words go to it one store at a time. The first pipe's go through the CPU's queue
  ([ip17.md](ip17.md#posted-stores-2026-12-20)), whose window of 64 KiB doesn't reach pa 0x18400000.
  A game's heavy scene ran at 58.7 frames a second on the first display and at 31.9 on the second
  (2026-12-20, headless, each alone).

### Two screens, never one, before IRIX 6.5

Neither IRIX 5.3 nor 6.2 makes the two displays one screen. A window stays on the screen it opens
on, and a GL window draws through that screen's pipe alone. In a session by hand no window could be
dragged across, and [SGIQuake](irix-software.md#sgiquake-on-the-crimson)'s OpenGL build filled one
display full screen (Ty, 2026-12-11); SGI described its machines with several pipes the same way in
1995 (Sources). `DISPLAY=:0.1 ./runq gl` would put SGIQuake on the second display (not tried).

- **X's options** for several screens are `-hw board=N,left=M` (or `right`, `above`, `below`) and
  `-stacked` (Xsgi(1)). Both only arrange the screens, which decides where the pointer crosses.
- **No Xinerama**, X's extension that joins screens, in either IRIX's X server (INFERRED: the name
  is in neither 5.3's `Xsgi` nor 6.2's, and clients find an X server's extensions by name).
- **SGI Xinerama**, SGI's way to join pipes, is an IRIX 6.5 feature
  ([Xinerama on the Onyx](#xinerama-on-the-onyx)). Even there an OpenGL program draws only in its
  window's part on screen 0, unless OpenGL Multipipe runs it: CONFIRMED in SGI's OpenGL Multipipe
  guide.
- **IRIX 6.5 installs on neither machine.** Its CDs hold kernel objects
  (`usr/cpu/sysgen/IPnnboot`) for boards IP19 to IP35 only, where 6.2's hold IP17's and 5.3's
  IP5's: CONFIRMED in the CDs' `.idb` lists.

### Xinerama on the Onyx

IRIX 6.5.22's X server joins the pipes' screens into one with `+xinerama`, which `/usr/bin/X11/X`
passes when the `xinerama` flag is on. The flag doesn't exist until it is made, so `chkconfig
xinerama on` refuses ("cannot set flag") and `chkconfig -f xinerama on` makes it; then X is
restarted (`/usr/gfx/stopgfx`, `/usr/gfx/startgfx`) or the machine. CONFIRMED in run p3b
(2026-12-18): Xsgi ran with `+xinerama`, `xdpyinfo` listed the extensions SGI-XINERAMA and
XINERAMA and one screen of 3840 x 1024, xdm's login worked on it (the log: "Xsession: root: login"),
and atlantis ran.

**The pointer** stays as it was: IRIX's `idevPtrInfo` holds a place on one pipe's screen, bounds
0..1279, and X moves it from screen to screen at their edges in their order. So the emulator's
crossings work unchanged: six in that run, through the middle display and back, none refused
(CONFIRMED in its `--mouse-log` and the emulator's count). The chosen arrangement is X's own,
screens side by side in their order; another, if X can be given one, isn't tried.

**GL windows** draw through pipe 0 alone, as SGI's guide says ([Two screens, never
one](#two-screens-never-one-before-irix-65)): SGI's Xinerama takes X's own drawing to every pipe,
and a GL program's only to screen 0's. CONFIRMED in a session by hand (2026-12-18, three pipes):
buttonfly's window, 1230 x 984 at (200, 38), its GL drawing in a 24-bit TrueColor child of an
8-bit PseudoColor top-level, was drawn on pipe 0 up to x 1279, and 4Dwm's frame on both pipes. Its
last 150 columns, on pipe 1, showed what pipe 1's planes held there, exactly inside the window: an
even olive, and a strip of an icon catalog drawn there before. What a RealityEngine shows there
isn't known; SGI's guide calls it "corrupted". SGI's remedy is OpenGL Multipipe
([below](#opengl-multipipe)), for OpenGL programs; IRIS GL ones, as buttonfly, belong on the left
display under Xinerama, and so do OpenGL ones without it. Not tried: a GL window wholly on pipe 1 or
2 (by the guide, not drawn either: INFERRED).

**Aware programs** (CONFIRMED in run omp1, 2026-12-22): a program with `XINERAMA_AWARE=1` in its
environment sees the pipes' own screens again, three of 1280 x 1024, while every other program sees
one of 3840 x 1024. Its GL windows open on the pipe that it names (`DISPLAY=:0.2`) and are drawn
there completely. Each pipe so runs GL at full size under Xinerama, but no window crosses.

### OpenGL Multipipe

SGI's OpenGL Multipipe lets an OpenGL program that knows nothing of it draw across all the pipes
under Xinerama. Its version 2.5.2.2, the last known for IRIX, runs on the emulated Onyx with three
pipes, on R10000s (`--system IP25`) and on R4400s alike: a window across two displays is drawn
whole, each pipe its part (CONFIRMED 2026-12-22, "Checks"). SGI didn't mean it for a RealityEngine:
the installer has to be told another board ("Installing it"), and two or three settings have to be
changed ("Settings for a RealityEngine").

**How it works.** `omprun PROGRAM` puts Multipipe's libraries before the program's OpenGL library.
They write the program's GL commands into shared memory, and a render server for each pipe,
`ompslave` (`ompslave64` for a 64-bit program), reads them there and draws its display's part. IRIX's
`inetd` starts the servers, as root (their log: `/tmp/ompslave.log`); `ompmgr`, one a session,
starts with the first program (its log: `/tmp/ompmgr.log`) and listens on TCP port 60003. So one
program is five processes or more, and has use for several CPUs.

**When no program starts any more** ("SGIomp fatal: failed to connect to your mgr deamon: Connection
refused"): render servers of a killed program are left, and hold the port of the last `ompmgr`, so
that no new one can have it. As root:

```
killall ompslave
```

then wait up to a minute, which TCP keeps the port for, and start the program again (Ty met this
2026-12-23; 40 s were enough). The servers stay by a race of SGI's own: a program killed while it
waits for an answer leaves its server in a loop that nothing ends, and each such server uses up a CPU
(CONFIRMED in `ompslave`'s code and by watching such servers). Programs that end by
themselves leave none.

**For which programs:** n32 and 64-bit OpenGL programs; o32 and IRIS GL ones aren't supported (SGI's
release notes). Version 1.4.2, whose command is `tgl`, runs o32 programs too
([below](#version-142-o32-programs-too)).

**What it needs:**

| | SGI's guide (every edition read, 1.4.2 to 2.5.2) | the package 2.5.2.2 | here |
|---|---|---|---|
| the machine | "Silicon Graphics Onyx" is on every list, with the Onyx2 and the Onyx 3000 | any | both Onyxes |
| the graphics | none named for the first Onyx | InfiniteReality, VPro and Onyx4 alone, by its release notes and its installer | RealityEngine2, with the settings below |
| the processor | MIPS R10000 or later | MIPS III code, but for one program of its DMX part | R10000 and R4400 |
| IRIX | 6.5.15 or later; 6.5.20 for some functions of 2.x | the same | 6.5.22 |
| the pipes | the same visuals, framebuffer configurations and texture memory on each | the same number of raster managers and pixel depth on each | with the same RMs on each, the same |
| other software | SGI's C++ Standard Execution Environment (`c++_eoe`) | the same | 7.4.1m |

(CONFIRMED: the guides, the release notes, the installer's own message, the programs' ELF headers.)

#### Installing it

`inst` refuses the main part, `omp_eoe.sw.base`, on a RealityEngine ("incompatible with your
hardware"), but takes a list of the hardware from its command line in place of its own (`-m`,
inst(1M)). As root, with the package unpacked in DIR:

```
cp -p /var/inst/.machine_inventory /tmp/inventory
inst -m CPUBOARD=IP25 -m CPUARCH=R10000 -m MODE=64bit -m GFXBOARD=VENICE \
     -m GFXBOARD=KONA -m SUBGR=IP25 -M -f DIR
Inst> keep *
Inst> install omp_eoe
Inst> go
Inst> quit
cp -p /tmp/inventory /var/inst/.machine_inventory
chkconfig -f xinerama on
```

On the R4000 Onyx: `CPUBOARD=IP19`, `CPUARCH=R4000`, `SUBGR=IP19`. inst keeps the list it was given,
which is why its file is put back: the next `inst` would take the machine for an InfiniteReality.
Then X is restarted, or the machine, for Xinerama. No file of SGI's is changed.

The package has `inetd` run three programs as root for whoever connects to TCP ports 60000 to 60002
(`/etc/inetd.conf`, `/etc/services`). On a disk that goes on a network that is worth knowing.

#### Settings for a RealityEngine

Two lines of `/usr/share/omp/config`, SGI's file for such settings (an upgrade keeps it), and a third
for programs with one view over three displays. The first is there behind a `!`, the second with `on`,
the third behind a `!` with `subwin`:

```
OMP*masterMode: off
OMP*drawPixelsClipping: off
OMP*viewportClippingMode: viewport
```

- **`masterMode: off`** (or `omprun -mstrmode off PROGRAM`). By default the program's own process also
  carries out the commands that change GL's state. The RealityEngine's OpenGL library does some of
  them by calling others of its own public functions, glOrtho by glMultMatrix, and Multipipe catches
  those calls too, so the render servers get each projection twice: a perspective picture is wrong,
  and an orthographic one has its depths reversed. CONFIRMED in both libraries' code and in the
  traces; that a real RealityEngine does the same is INFERRED.
- **`drawPixelsClipping: off`.** With it on, an image that a display's edge cuts on its left loses its
  last column. SGI's slip in the render server, on every graphics board (CONFIRMED in its code).
- **`viewportClippingMode: viewport`.** A RealityEngine2's largest viewport is 2560 pixels wide
  ([hle-opengl.md](re/hle-opengl.md#ulo-91-4-words-glviewport)). By default, with Xinerama, every render
  server gets the program's own viewport and only cuts the drawing at its display's edges, so one view
  over three displays is squeezed onto the first two and the third stays black. With this line each
  server gets a viewport of its own display's part, and the picture is right on all three (CONFIRMED
  2026-12-24 with 30 bars in a window 3840 wide; SGI's file gives this purpose for it). The tests below
  ran without it; a program that divides its window into viewports up to 2560 wide, as perfly does,
  doesn't need it.

#### What it draws, and what not

With both settings, tools/gltest's 42 OpenGL tests ([re-tests.md](re-tests.md)) were compared in ten
windows under `omprun` on each Onyx, eight of them across an edge between two displays, with the same
window without Multipipe. 39 tests are the same in every pixel of every window. The others:

- Across an edge, three columns of glBitmap text are missing on the left display: the
  RealityEngine's own microcode skips every bitmap after the raster position has passed the window's
  right edge, which for a render server is its display's (CONFIRMED). venice HLE, which draws as
  OpenGL has it there, should show them (not seen).
- A glCopyPixels from one display to another is a read on one pipe and a draw on the other. Without
  the graphics card reads give 0; on it the copy is right (below).
- glDrawPixels with swapped bytes differs because Multipipe draws OpenGL's colours, and the
  RealityEngine by itself doesn't ([re-cp.md](re-cp.md)).

OpenGL Performer's town (perfly, 1600 x 800 across two displays) and Inventor's viewer are right in
every picture looked at; SGI's OpenGL demos run. With the emulator's defaults (venice HLE, a host
thread for each CPU) the same tests and the SDK's demo run to their end on both machines, and venice
HLE knows every command they send. Drawn on the graphics card by venice HLE from one run's traces
(oh, 2026-12-23: five windows under `omprun`, four of them across an edge), 41 of the 42 tests are
the same in every window as in the plain one, all but the swapped bytes, as in venice JIT's pictures
of that run.

**Copies**, live on the graphics card (2026-12-23), between 25 pairs of places: within a display, from
each to each other, and to and from places that an edge cuts.

| what | under `omprun` |
|---|---|
| glDrawPixels and glReadPixels; glCopyPixels, also zoomed 2 x 2 and of the stencil; glCopyTexImage2D; back buffer to front | right in all |
| glCopyPixels of depth | right but for one value of 102,400, as without Multipipe: SGI's library copies depths as a read and a draw, and its reads and the test's own round them (INFERRED) |
| glCopyPixels, mirrored (glPixelZoom(-1, 1)) | not mirrored on one display, as without Multipipe: [the GEs' own rule](re/hle-opengl.md#uhi-89-glcopypixels). Mirrored from one display to another, but for a black first column, and black across an edge: Multipipe's own way there, not looked into |
| glCopyTexSubImage2D | refused, GL_INVALID_OPERATION, unless the texture was made by glTexImage2D with a NULL image. SGI's own: the render server makes it a read and a glTexSubImage2D, which the RealityEngine's library [doesn't take for such a texture](re/hle-opengl.md#part-of-a-level-gltexsubimage2d) (CONFIRMED in both, and by test) |
| XCopyArea | within a display; for the rest X sends the program GraphicsExpose events, as it does for a part that isn't there |

**Programs that open a window on each pipe themselves** (SGI's OpenGL Multipipe SDK's, OpenGL
Performer's `-M` modes) run aware: `omprun -aware PROGRAM`. The SDK's demo, `flip`, draws a molecule
over the three displays in six of the seven configurations tried.

**SGI's faults that do no harm:** now and then a render server dies of a race as its program ends, and
IRIX logs "process or stack limit exceeded" for it.

#### What SGI's own code does there

- **A program that starts processes with PR_NOLIBC** (`sprocsp`), which leaves IRIX's `malloc`
  without a lock, must not touch the heap until the new process is at its entry function: under
  `omprun` SGI's library allocates memory in every new process before that (`InitPrivate`,
  registered with `atsproc_child`; CONFIRMED in both libraries' code). The sgironwail port died in 7
  of 40 starts so, and in none of 160 since it waits.
- **No core file from a program with a window** on 6.5.22, on either board: a program connected to X
  maps 16 MB of the server's shared information at 0x04080000, of which only the first 32 KB exist,
  and IRIX gives the core file up at that area (CONFIRMED).
- **"Process [ompslave] pid n killed: process or stack limit exceeded"** as a program ends is a race
  of the render server's own two threads on its way out (CONFIRMED). Nothing is left over.

#### Speed

2026-12-23, live: the R10000 Onyx with 24 CPUs at 195 MHz, a host thread
each, 16 GiB, three pipes of four RM5s, venice HLE, under the Vulkan validation layer, nothing else
running. One program (`omx speed`), its window on one display and across edges, an RGB window of 12 bits
a colour:

| a second | without Multipipe | `omprun`, one display | two displays | three |
|---|---|---|---|---|
| glFinish alone | 374,134 | 45,273 | 45,676 | 41,278 |
| glClear | 137,169 | 42,077 | 40,015 | 35,463 |
| triangles, glVertex | 19.7 million | 5.8 million | 5.8 million | 5.7 million |
| triangles, a display list | 24.7 million | 12.9 million | 12.2 million | 11.6 million |
| glDrawPixels, 256 x 256, pixels | 86 million | 75 million | 98 million | 92 million |
| glReadPixels, 256 x 256, pixels | 23 million | 18 million | 19 million | 20 million |
| glCopyPixels within a display, pixels | 234 million | 212 million | 145 million | 209 million |
| glCopyPixels to the next display, pixels | | | 12.7 million | 13.4 million |
| frames of 20,000 triangles, with a swap | 60 | 61 | 60 | 60 |

OpenGL Performer's town (perfly) ran at the displays' 60 frames a second in all three: 1200 x 800
without Multipipe, 1600 x 800 across two displays and 3000 x 900 across three, its picture whole across
the edges.

A game with much of its work on the CPU, the sgironwail port, played its demo at 60 frames a second
under `omprun` too, on both Onyxes and in one window of 1280, 2560 or 3840 x 1024 (2026-12-23 and
24, without a window here). By default Multipipe lets such a program get some frames ahead and then
holds it for up to 87 ms; with a glFinish after each swap every frame takes one retrace. But at 3840
its picture was squeezed ("Settings for a RealityEngine"). The port needs no Multipipe: in full
screen it opens a window on each pipe's display and cuts one view over them, 60 frames a second on
three, and 240 with `-b`. Started by `omprun`, it starts itself again without Multipipe's libraries
and does the same.

#### Version 1.4.2: o32 programs too

SGI's version 1.4.2 (`multipipe_eoe`, 2002) works in another way. `tgl PROGRAM` puts a library,
`libtGL.so`, before the program's OpenGL library, and that library draws on every pipe itself, from
threads of the program's own, one a pipe. It has no render servers and opens no ports, and a program
that is killed leaves nothing behind (CONFIRMED 2026-12-24 on both Onyxes).

- **For which programs:** o32, n32 and 64-bit OpenGL ones, so also the o32 demos that `omprun`
  refuses. IRIS GL ones aren't supported.
- **Installing:** as version 2.5.2.2 ([Installing it](#installing-it)), with `multipipe_eoe` in place
  of `omp_eoe`: its installer too asks for a `KONA` board. Both on one disk haven't been tried.
- **Settings:** none needed. `tgl` warns that `elfdump` isn't installed (it looks for IRIS GL programs
  with it), which does no harm.
- **What it draws:** the 42 OpenGL tests in five windows, four of them across an edge, against one
  without it: 39 are the same in every pixel, as under `omprun` with its settings, in o32, n32 and
  64-bit, on both Onyxes. The three others: glCopyPixels between displays (without the graphics card
  reads give 0), and the histogram and the logic op, whose extensions `tgl` doesn't offer
  (`GL_EXT_histogram`, `GL_EXT_blend_logic_op`; nor `GL_EXT_blend_color`, `_minmax` and `_subtract`).
- **Not for one view over three displays:** a viewport wider than 2560 pixels is cut there and the
  third display stays black, as under `omprun` without its third setting; 1.4.2 has no such setting.
- **Programs that make threads or processes themselves** can run into IRIX's limit on them ("Need to
  raise CONF_INITUSERS?"); `tgl -sprocs N` makes room for N more (SGI's release notes).

Speeds of 2026-12-24, on the R10000 Onyx with 8 CPUs and 512 MiB, without a window, so without the
graphics card's share; an n32 program (`omx speed`) in a window on one display:

| a second | without Multipipe | `tgl` 1.4.2 | `omprun` 2.5.2.2 |
|---|---|---|---|
| glFinish alone | 833,000 | 27,100 | 29,000 |
| clears | 822,000 | 24,700 | 27,300 |
| triangles, glVertex | 42.6 million | 7.5 million | 9.9 million |
| triangles, a display list | 68.6 million | 26.3 million | 26.3 million |
| glDrawPixels, 256 x 256, pixels | 183 million | 139 million | 144 million |
| glReadPixels, 256 x 256, pixels | 82 million | 74 million | 44 million |
| glCopyPixels within a display, pixels | 430 million | 47 million | 345 million |
| glCopyPixels to the next display, pixels | | 49 to 52 million | 54 million |
| frames of 20,000 triangles, with a swap | 60 | 62 | 64 |

So 2.5.2.2 stays the better one for n32 and 64-bit programs, and 1.4.2 is for o32 ones.

#### Where the software is

SGI gave it away on its web site; its list of products by CD (IRIX 6.5.22's,
`WhatsNew/install/cd.products.html`, November 2003) hasn't got it. SGI's pages call versions 1.4.2
and 2.3.2 "Free", for whoever had registered. By March 2005 version 2.4 was in the download area of
SGI's support site, for a free account. (CONFIRMED: SGI's pages in the Internet Archive, Sources)

- **Version 2.5.2.2 is public:** `6.5.18_opengl_multipipe_2.5.2.2.tar.gz`, 15,869,974 bytes, dated
  2008-05-13, by its name for IRIX 6.5.18. It was on the file server of Nekochan, the SGI users'
  forum. IRIX Network has a copy of that server and the Internet Archive another, of December 2017.
  SGI's OpenGL Multipipe SDK 3.1.1 is beside it (`6.5_opengl_multipipe_sdk_3.1.1.tar`, 32,727,040
  bytes). Both were downloaded from both on 2026-12-22 and are the same bytes; their checksums are in
  the note.
- **SGI's own file names**, for a search: `<IRIX>_opengl_multipipe_<version>.tardist`, on
  `access.sgi.com/SurfZone/tar-files/`. IRIX 6.5.10 goes with version 1.0, 6.5.13 with 1.3, 6.5.14
  with 1.4, 6.5.15 with 1.4.2, and 6.5.18 with 2.1, 2.2, 2.3 and 2.3.2. The Internet Archive has
  the pages that name these files and none of the files.
- **Versions 1.0, 1.1, 1.2, 1.3, 1.4 and 1.4.2** are on the file server of jan-jaap, a collector of SGI
  machines who pointed Ty to it (2026-12-24): <https://ftp.jurassic.nl/pub/irix/cool_software/>, with
  2.5.2.2 and the SDK's versions 1.2 and 2.0. Tried here: 1.4.2,
  `6.5.15_opengl_multipipe_1.4.2.tardist`, 4,331,520 bytes.

### Genlock

A pipe's display board, the DG2, takes its video timing from its own clock or, genlocked, from an
external sync signal. That is how SGI kept several pipes' displays in step.

- **One pipe.** `setmon -g` turns genlock on (setmon(1G); `-t` for a TTL-level reference, `-G` for
  one on the green input). The kernel loads the external set of the DG2's sync (VIF) registers and
  sets `V_DG_GENLOCK`, VC 0xa73c, 1 for the external signal and 0 for the board's own clock
  (CONFIRMED in `venice.h`). The vertical retrace, and with it IRIX's retrace interrupt, then
  comes when the reference's frames do, at its rate and phase (INFERRED: the interrupt follows the
  DG2's timing).
- **Formats.** With an ordinary format the reference has the format's own timing. The framelock
  formats, `1280x1024_60f`, `_50f`, `_30f` and `_25f`, have `VOF_F_DO_GENLOCK` and
  `VOF_F_DO_FRAMELOCK` (lock to "dissimilar sync", venice.h) set in their file info, so a
  reference of another kind, such as video, serves. `_30f` and `_25f` are interlaced and also have
  `VOF_F_FRAMESWAP`: they swap only on frame boundaries, every other retrace. CONFIRMED in the
  files (flags 0x140; `_30f` and `_25f` 0x552) and their README.
- **Two pipes.** Each DG2 has its own clock, so two pipes left alone drift apart (INFERRED: SGI
  genlocks them before their swaps can be synchronised). SGI's recipe for a multi-pipe Onyx, IRIX
  6.2 on, with the same format on every pipe: pipe 0's sync out to pipe 1's sync in (and by
  loop-through on to a third), and `setmon -g -n 1280x1024_60` on all but pipe 0. Their retraces
  then come together. Swaps on the same retrace also need the swap-ready line between the pipes
  (`V_DG_SWAP_READY`, VC 0xa83c) and IRIS GL's `mswapbuffers(NORMALDRAW|GANGDRAW)`; OpenGL has no
  equivalent (SGI's Onyx guide, Sources).
- **A SkyWriter**, SGI's machine with two pipes ([The machine](#the-machine)): IRIX 5.3's
  `GL/glconsts.h` marks `GANGDRAW` not available on it, and `DUALDRAW`, the same bit, obsolete and
  for it alone. Its second pipe could still be genlocked to its first, each DG2 having a genlock
  input (GUESS: no SGI document seen says so).

**In the emulator** each pipe has its own retrace (`next_vsync` and `vsync_period` in its `pipe_t`,
[sys/mpg.asm](../sys/mpg.asm) `mpg_vsync`), at the rate of the format in its DG2 EEPROM (`--vof`,
else 60 Hz; with `-b` the host desktop's in every pipe's:
[re-mpg.md](re-mpg.md#vertical-retrace)). They
start together and are looked at in the same loop (`EACH_PIPE`), so at one rate they come at the
same moments, as genlocked pipes' do (INFERRED from the code; not measured). `_60f` and `_50f` are
taken like any format, their genlock and framelock flags unused; `_30f` and `_25f` are interlaced,
which the display doesn't take ([gfx/vof.asm](../gfx/vof.asm) `vof_fits`). `V_DG_GENLOCK` and
`V_DG_SWAP_READY` are kept and read back and nothing more: `setmon -g` changes nothing, and
swap-ready isn't modelled.

## In the emulator

**The state.** All of a pipe's state is in its `pipe_t` and the arrays behind it
([re.md](re.md#a-pipes-state)); `g_pipes` lists the `pipe_t`s. `rbp` holds the pipe's address
throughout its modules' code: the threads of a pipe have it from their start, the CPUs' threads get
it as they enter the MPG (`PIPE_ENTER`), and what the host does for each pipe in turn goes through
`EACH_PIPE`, all in [gfx/pipe.inc](../gfx/pipe.inc). Everything that could differ between pipes is
in there: the microcode, the options' per-pipe values, the traces, the captures, the counters.

**Threads.** Each pipe has a pipe thread, a worker for each GE and a Vulkan thread
([re-threads.md](re-threads.md#the-pipe-thread), [re-threads.md](re-threads.md#the-ges-on-workers),
[re-threads.md](re-threads.md#vulkan-on-a-thread-of-its-own)). The windows have one thread between
them.

**Vulkan.** One device and one queue, and a swapchain a window, another for each size it gets; each
pipe has its own images, pipelines and command buffers. `queue_lock` is held around every use of the
queue (a submit, a present), and `show_lock` while a pipe presents a window with other displays in
it; a thread that takes both takes `show_lock` first.

## Checks

- **The regression** ([tools/re/regress.py](../tools/re/regress.py), [re-tests.md](re-tests.md)).
  "pipes twin": recorded sessions replayed into one pipe, and into two at once with the second a
  little behind, through venice JIT and venice HLE, on one thread and on the emulator's threads
  (`getest`'s `GETEST_TWIN`): every pipe of every run must put out the same. "pipes displays": two
  streams drawn by two pipes, each pipe's frame buffer and screen as the stream's drawn alone, and
  the window's picture (`gfxview -O`) in every kind of layout, with two sizes of display too.
- **mousetest** ([test/mousetest.asm](../test/mousetest.asm)): the pointer across two displays, and
  across three, through the middle one and with X's screens in either order, against a model of
  IRIX's kernel and X.
- **screentest** ([test/screentest.py](../test/screentest.py)): three displays in every kind of
  layout, the mouse through three windows, docked windows moved, one taken away with Shift and
  docked again, and a window snapped to another's edge; all of it with windows and
  displays of any size, docked ones resized among them ([window.md](window.md#checked)).
- **onyxtest** ([ip19.md](ip19.md) "The tests"): the two IO4s of three pipes, each pipe at its own
  window and adapter, each IO4's map RAM, errors and reset, and the memory boards of 8 GiB.
- **IRIX itself**, in the runs of the table: with a renderer that draws nothing or `--no-display`,
  both pipes' traces drawn offline into one picture; and on the graphics card, always under the
  Vulkan validation layer, which found nothing. The disks were copy-on-write or copies.

| Run | Machine | What was done | What it showed |
|---|---|---|---|
| dp1 to dp5, 2026-12-11 | Crimson, IRIX 6.2, two pipes, on the card; in one window and in docked ones | the login, the pointer and typing on the second display, ideas_ogl on the second alone and full screen on both, buttonfly beside atlantis, a window moved and a menu pulled down there; ogl and igl ([re-tests.md](re-tests.md)) on both at once; the windows moved, minimised and restored; a clean shutdown | 60 swaps a second on each display; every line of the tests' results and every pixel of their windows the same on both; docked windows move, minimise and come back together |
| 2026-12-11 | the same with 256 MiB and four RM4s on each pipe, a session by hand, 21 minutes | IRIX relinked its kernel for two pipes, then ordinary use | the GPU at most 18% busy |
| n53, 2026-12-10 | 4D/480 and 4D/440, IRIX 5.3, no window | `gfxinfo`, the pointer on either display and back, ideas on the second alone and on both, atlantis on the second | IRIX's panic with 8 CPUs; with 4 all of it right |
| r3, 2026-12-12 | the Crimson, pipe 0 an RM5 and pipe 1 an RM4 (`--rmtype 5,4`), on the card | `gfxinfo -v`, ogl and igl on both displays at once, texmem and texmemi ([re-tests.md](re-tests.md#texture-memory-texmem)) | each display's programs see their own pipe's RMs; the answers and readbacks the same on both; 40 of 40 textures resident on the RM5, 16 on the RM4 |
| p3a and p3b, 2026-12-18 | the Onyx, IRIX 6.5.22, 24 CPUs at 250 MHz, 16 GiB, three pipes of four RM5s, no window | the boot after the change of boards, hinv, gfxinfo, atlantis on the third display, the pointer from every display to every other; then Xinerama | three pipes and three screens, with Xinerama one of 3840 x 1024; every crossing made, those of two hops by the middle display |
| dp2 of the sgironwail session, 2026-12-19 | the Onyx, two pipes, no window | the game's `demo1` on both displays at once, 968 frames | 60.0 frames a second and 1.2 ms a frame on both. A build that naps two ticks of IRIX's clock a frame while its window has neither the pointer nor the keyboard makes 30.0 on the second |
| omp1, m1, s8, p2, p19, u25, u19, 2026-12-22 | the Onyx with R10000s and with R4400s, three pipes, 2 or 8 CPUs, no window; venice HLE, and venice JIT with a trace of each pipe | [OpenGL Multipipe](#opengl-multipipe): glxinfo, ivview, ideas, tex_cube, mirrors, the SDK's `flip`, Performer's viewer, the OpenGL tests in five windows; aware programs, one a pipe | what that section says; no command unknown to venice HLE |
| live, 2026-12-23 | the R10000 Onyx, 24 CPUs, 16 GiB, three pipes, one window of 3840 x 1024, on the card, 21 minutes, a script's and by hand | the copies and speeds above, perfly's town, the 42 OpenGL tests, one and four programs at once, with Multipipe and without | as described there; the card at most 56 °C |
| reh7, 2026-12-23 | the same without a window | `omf`: four programs at once under `omprun`, each with 2,000 picks and feedbacks, then with reads, clears and naps between, then histograms; ten rounds of programs killed | 16,000 answers, none wrong. `killall` of the program alone leaves 1 or 2 of its 12 servers, of the servers too none |
| iw319 to iw345, 2026-12-24 | both Onyxes, 4 to 24 CPUs, three pipes, no window | the sgironwail port on 1, 2 and 3 displays, a window and a GL context on each, at 60 Hz and with `-b` at 240; under `omprun` in windows 1280 to 3840 wide | 60.0 and 239.6 to 240.1 frames a second, every swap in one retrace; three displays' pictures join without a seam |
| irix2 and irix2d, 2026-12-27 | the R10000 Onyx, two pipes, windows on a Windows desktop that nobody sees, without a graphics card | a size of its own for each display from the start, then the window, or the second one, dragged, and "This window's" chosen from its menu; the login | IRIX's two screens had the sizes, and after the choice the windows' own, which filled them pixel for pixel |

## Open questions

- Not tried of OpenGL Multipipe: its window manager (`start_ompwm`), and DMX, its other way to join the
  displays (`ompstartdmx`). Not looked into: why its SDK's DPLEX.fullscale configuration ends with an X
  error, and mirrored copies from one display to another.
- Whether a real RealityEngine gets projections twice from OpenGL Multipipe's default mode, as here
  (INFERRED from both libraries' code).
- What hasn't been seen on the screen ("Status"), and the host's cost of three pipes in venice JIT: 24
  GE workers and three pipe threads.
- The host's cost of a second pipe isn't measured. `mt_place` keeps a Power Series machine's threads
  on one L3 (8 cores on a Ryzen 9 9950X3D), which two pipes under venice JIT, with 16 GE workers,
  would outnumber.
- Whether the IP17's RMP has one set of pseudo 3-way latches (GUESS: yes).
- Whether a SkyWriter's second pipe was genlocked to its first, and what a DG2 does when its
  genlock reference goes ([Genlock](#genlock)).
- Whether X can be given another arrangement of the screens under Xinerama, and what the pointer's
  crossings would then be.

## Sources

- The code named above; `pipe_t`: [re.md](re.md).
- IRIX 5.3's kernel (IP5), `venice.a` (5.3, 6.2 and their patches), `Xsgi`, `re.so` and `rec.so`,
  `libGLcore.so` and `libgl.so`, read in IDA.
- `venice.h` (IRIX 5.3 and 6.2), `venice_mpg.h`, `clover2.h` and `GL/glconsts.h` (IRIX 5.3).
- Ty: the MP Bus's slots and IDs, the rack's chassis and their board slots.
- Xsgi(1) (IRIX 6.2), and the `Xsgi` of IRIX 5.3 (patch 3236's build) and 6.2 (patch 3238's),
  searched for their extensions' names.
- SGI, "Multi-pipe Graphics Configurations", *Pipeline*, March/April 1995, on SGI's Developer
  Toolbox 6.1 CD:
  <https://discmaster.textfiles.com/file/12033/SGI%20Developer%20Toolbox%206.1%20-%20Disc%201.iso/toolbox/documents/X/multiPipes.html?html=true>.
- SGI, *OpenGL Multipipe User's Guide*, 007-4318-008 (version 1.4.2, April 2002):
  <https://www.infania.net/misc1/sgi_techpubs/techpubs/007-4318-008.pdf>; 007-4318-010 (2.1.2, May
  2003): <https://www.infania.net/misc1/sgi_techpubs/techpubs/007-4318-010.pdf>; 007-4318-016 (2.5):
  <https://www.infania.net/misc1/sgi_techpubs/techpubs/007-4318-016.pdf>; -011, -013, -014 and
  -018 (2.5.4) there; and 007-4318-017 (2.5.2):
  <https://techpubs.jurassic.nl/library/manuals/4000/007-4318-017/sgi_html/index.html>.
- SGI's pages for OpenGL Multipipe, in the Internet Archive: version 1.4.2,
  <https://web.archive.org/web/20041227125933/http://www.sgi.com/products/evaluation/6.5.15_multipipe_1.4.2/>;
  2.3.2,
  <https://web.archive.org/web/20040816201206/http://www.sgi.com:80/products/evaluation/6.5.18_multipipe_2.3.2/index.html>,
  and its install page, which names the file,
  <https://web.archive.org/web/20040816203155/http://www.sgi.com:80/products/evaluation/6.5.18_multipipe_2.3.2/page2.html>;
  the list of evaluation software of March 2005, with 2.4,
  <https://web.archive.org/web/20050305032058/http://www.sgi.com/products/evaluation/>.
- OpenGL Multipipe 2.5.2.2 itself and the SDK 3.1.1: the release notes, the man pages, the User's
  Guide (007-4318-017) and the settings file in the packages, their hardware rules as `inst` shows
  them, and their programs and libraries, read in IDA.
- Nekochan's file server: IRIX Network's copy, <http://nekofiles.irixnet.org/General/>, and the
  Internet Archive's, <https://archive.org/details/ftp.nekochan.net.2017.12>.
- Nekochan's forum, in IRIX Network's archive: jan-jaap, 2016-01-03, on the versions they had kept,
  <https://nekonomicon.irixnet.org/forum/users/jan-jaap/23.html>; recondas, 2010-11-20, on the free
  account, <https://nekonomicon.irixnet.org/forum/users/recondas/10.html>.
- The `.idb` lists of the IRIX 5.3, 6.2, 6.5 and 6.5.30 CDs.
- setmon(1G), and the video format files and their README in `/usr/gfx/ucode/RE/dg2/vof`
  (IRIX 6.2).
- SGI's POWER Onyx rackmount owner's guide, Appendix F, "Configuring a Multipipe Onyx System":
  <https://www.tech-pubs.net/SGI_Admin/books/POnyx_Rack_OG/sgi_html/apf.html>.
