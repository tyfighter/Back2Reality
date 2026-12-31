# The window's size and IRIX's desktop

The RealityEngine's window can have any size: dragged by its border, maximised, or filling the whole
screen. IRIX's picture is scaled to it, with its shape kept. And IRIX's desktop can be given the
window's own size, so that one of its pixels is one of the monitor's again: from the window's menu
while B2R runs, or with `--size` from the start.

Real machines did the same with a monitor of another kind: IRIX reads its screen's size from the
display board, which holds a *video format*, and B2R makes a format of any size and puts it there.
Nothing of B2R's runs in IRIX. The window is in [gfx/screen.asm](../gfx/screen.asm) ("A window's
size"), what is drawn in it in [gfx/vk.asm](../gfx/vk.asm), the menu "Desktop size" in
[host/sizeui.asm](../host/sizeui.asm), and the formats in [gfx/vof.asm](../gfx/vof.asm) and
[sys/mpg.asm](../sys/mpg.asm). The mouse and the keyboard are [input.md](input.md)'s, and what a video
format is, [re-display.md](re-display.md#video-formats-vof)'s.

Decision (Ty, 2026-12-27): the window is resizable, with the picture scaled to it, and IRIX's desktop
can be given its size. That takes the place of the decision of 2026-10-28, one window at "100%
scaling" ([re-renderer.md](re-renderer.md#role)).

## Status

As of 2026-12-30:

- **Built,** and run on IRIX 5.3 (4D/480), 6.2 (the Crimson) and 6.5.22 (both Onyxes, one of them with
  two pipes): each took the window's size, and `xdpyinfo` and `gfxinfo` there said so
  ([Checked](#checked)).
- **On the graphics card,** in a window on the screen, by script: IRIX 6.5.22 on the R10000 Onyx. The
  other machines had a window on a Windows desktop of its own, and a Vulkan driver without a graphics
  card behind it.
- **Not tried yet:** by hand, at length.

## Using it

**The window.** Drag its border, maximise it, or fill the screen with Ctrl+Alt+Enter, which also
brings the window back. That works while the mouse and the keyboard are captured, too, and they stay
so. The picture is as large as there is room for, with black beside it if the window has another
shape. The menu of the title bar (its icon, or a right click) has:

| Item | What it does |
|---|---|
| Full screen (Ctrl+Alt+Enter) | The picture on the whole screen, without title bar and border; the same again ends it |
| Actual size (1:1) | The window as large as IRIX's screen: a pixel of IRIX's is one of the monitor's |
| Desktop size | IRIX's own screen gets another size (below) |

In B2R's interface ([interface.md](interface.md#tabs-and-windows)) the machine's screen is in a
tab, and a row of tools above it has *Full screen* and *Desktop size*, the latter with *Actual size
of the window* at its end; a size chosen there goes into the machine's settings.

Closing the window switches the machine off, so IRIX should be shut down before: from the System menu of
its Toolchest, or with `init 0` as root. While IRIX is up, B2R asks first, and closes only with a Yes
([system.md](system.md#39-exit-codes-and-crashes)).

**IRIX's desktop.** A scaled picture is softer than one shown pixel for pixel. So make the window as
large as it is to be, then choose "Desktop size", "This window's". B2R asks, and with Yes IRIX's X
server starts again: after about seven seconds the login screen is there in the new size, which
fills the window exactly.

**Whoever is logged in on IRIX's screen is logged out by that,** and at once: the programs there end,
and what isn't saved is lost. So the question's default is No. With No the size waits, until IRIX
or its X server next starts for another reason. **A logout alone isn't enough**
("[When IRIX takes a size](#when-irix-takes-a-size)").

| Item of "Desktop size" | The size |
|---|---|
| Now 1280 x 1024 | What it is, only to be read; also what it will be, if a chosen size still waits |
| This window's | The one that fills the window. If the machine can't show so many pixels, then one that fills it with each pixel 2 x 2 or 3 x 3 of the monitor's, which is as sharp; or, if that would leave under 1024 x 768, the largest of the window's shape ("scaled") |
| The whole screen's | The same for a window that fills the screen |
| 1024 x 768 to 2560 x 1440 | These; 1280 x 1024 is SGI's own. What the machine can't show is grey, with the raster managers it takes |

With several displays in one window ([re-pipes.md](re-pipes.md#the-layout)) each gets its part of
it; with a window each, the menu is that window's display's.

**From the start:** `--size 1920x1080`, or a size for each pipe, `--size 1920x1200,1280x1024`. It is
as if the display board had held that format: the PROM's console has the size already. The menu's
choice lasts until B2R ends, since the board's EEPROM isn't kept, and the question names the option
that makes it last.

**By script,** [tools/drive.py](../tools/drive.py)'s steps

```
size WxH[,WxH...]
xrestart
```

do what the menu does, without its question ([tools.md](tools.md#driving-the-emulator-toolsdrivepy)).
Its `mouse X Y` counts IRIX's pixels, however large the window shows them. Another program can ask in
the same way: `WM_COPYDATA` to the window `b2r_control`, with `dwData` 12 and the text of the sizes
in UTF-16, answered with a number (`SZ_*` in [host/sizeui.asm](../host/sizeui.asm)); then the message
`WM_SCR_AGAIN` ([gfx/screen.inc](../gfx/screen.inc)) to the RealityEngine's window.

## Which sizes there are

From 640 x 480 up to 2560 x 2048, in steps of one pixel, as far as the machine's raster managers
(`--rms`) have room for. They keep the picture in tiles, 80 pixels wide for each raster manager and 8
lines high, and have 2,048 of them; with fewer in use, each pixel has more memory, and so more samples
for smooth edges ([re-raster.md](re-raster.md#tiles-pixel-sizes-and-the-rm-count)). The samples a
pixel can have at most:

| Size | one RM | two RMs | four RMs |
|---|---|---|---|
| 1024 x 768 | none | 8 | 16 |
| 1280 x 1024 | none | 8 | 16 |
| 1440 x 900 | none | 8 | 8 |
| 1600 x 1200 | no room | none | 8 |
| 1920 x 1080 | no room | none | 8 |
| 1920 x 1200 | no room | none | 8 |
| 2560 x 1440 | no room | no room | none |
| 2560 x 2048 | no room | no room | none |

So one raster manager shows up to 1.31 million pixels, two up to 2.62 million, and four as many as
the scissor reaches, 2560 x 2048.

## When IRIX takes a size

IRIX's X server asks the kernel for its screen's size when it starts, and keeps it until it ends. None
of the three releases' servers has an extension to change it (no RandR: CONFIRMED 2026-12-27 from
`xdpyinfo` on each). So a size chosen while B2R runs comes when the X server next starts:

| What happens in IRIX | Is the new size there? |
|---|---|
| Logging out and in again | No: xdm resets the X server and doesn't end it (`terminateServer` is False in the `xdm-config` of all three) |
| Left Ctrl, left Shift, F12 and the keypad's / pressed together | Yes: SGI's own way to end the X server, which xdm then starts again. No password, and nothing to set up. This is what the menu's Yes does |
| `killall Xsgi`, as root | Yes |
| `/usr/gfx/stopgfx; /usr/gfx/startgfx`, as root | Yes |
| A reboot | Yes, and the PROM's console has it too |

(CONFIRMED 2026-12-27 on 5.3, 6.2 and 6.5.22: the desktop's size after each, from `xdpyinfo`. The
manual page of 6.5's setmon(1G) says that a logout is enough; there it isn't.)

IRIX's own `/usr/gfx/setmon -x FORMAT` writes one of SGI's formats into the board in the same way, and
the window follows that too, as it follows any format that IRIX loads and the display takes.

## How it works

### The picture in the window

`scr_fit` ([gfx/screen.asm](../gfx/screen.asm)) says where in the window the picture goes: all the
window's displays together, their shape kept, in the middle, and as large as there is room for. Only at
1:1, or at a whole multiple, is every pixel of IRIX's as large as any other. So where the room is
little more than that takes, the picture is that large and a little black is left around it: up to a
50th more, or up to a fifth in a window that is maximised or fills the screen, whose size nobody chose.
1280 x 1024 on a screen of 1920 x 1080 is 1:1 by that rule.

`win_draw` ([gfx/vk.asm](../gfx/vk.asm)) blits each display to its part of that, at a whole multiple
with the nearest pixel, or else with a linear filter, and clears what is left to black. `pic_in` and
`pic_out` turn places of the window into IRIX's pixels and back, for the mouse
([input.md](input.md#capture-and-release)) and for what is dropped on the window.

While a border is dragged, the window's size goes to one that is sharp or leaves no black, when it is
within 8 pixels of it (`win_sizing`): a whole multiple of the picture's width or height, or the
picture's own shape.

### The window's own size

A new window is 1:1, or as large as the monitor's work area has room for (`win_auto`). When a display
gets another size, a window that showed the old one 1:1, or that still has the size B2R gave it,
is made for the new one in the same way. One that a person has sized stays as it is, and so with "This
window's" nothing on the screen moves (`win_newsize`). A window that is maximised, minimised or fills
the screen stays so, too, and goes by the same rule once it no longer is (`win_sized`). On a monitor of
another scale (Windows' "150%") the frame changes and the picture stays as large (`win_dpi`). Docked
windows stay edge to edge when one of them changes its size (`dock_follow`).

### A swapchain for each size

The images that Vulkan gives a window have the window's size, so every size needs a new set of them.
`WM_SIZE` only marks the window (`win_t.stale`), and its next present makes them (`swap_again`), on
the thread that has Vulkan: the window's thread never waits for that one, since Windows may ask the
window something while a swapchain is made. A window can have gone on to another size by then; the
present after that puts it right. While a drag goes on, each size it passes marks the display changed,
so the picture goes with it even when IRIX draws nothing. A minimised window has no size to make one
of, and isn't presented.

### IRIX's screen in another size

1. **The choice.** The menu opens on the window's thread, which writes the sizes into its lines
   (`sizeui_popup`, `scr_want`). What is chosen goes to the control thread
   ([host/control.asm](../host/control.asm)), which may wait, and shows the question.
2. **The format.** The control thread asks the main thread (`ctl_ask`, `ctl_tick`), which writes the
   display board's EEPROM while no CPU reads it (`mpg_size`, [sys/mpg.asm](../sys/mpg.asm)).
   `vof_make` ([gfx/vof.asm](../gfx/vof.asm)) makes the format from SGI's own `1280x1024_60`, with
   another width, height and number of lines and as much blanking
   ([re-display.md](re-display.md#a-format-of-any-size)).
3. **The X server's restart.** With Yes, the window's thread types SGI's four keys in the guest
   (`WM_SCR_AGAIN`). The X server ends, xdm starts it again, and before that the kernel reads the
   EEPROM and loads the format into the display board.
4. **The display follows.** The model of the board watches what is loaded (`vof_note`), and when the
   format is complete and is one the display takes, `vof_loaded` has the display made anew
   ([gfx/vk.asm](../gfx/vk.asm) `disp_format`): the frame buffer's and the display's images, and the
   pipelines that are compiled for a size. The machine stands still for that moment. The texture memory
   stays; the frame buffer starts black, and IRIX's X server draws all of it as it starts.
5. **The window follows** (`scr_sized`, `WM_SCR_SIZE`), as "[The window's own
   size](#the-windows-own-size)" says.

A format that the display doesn't take (an interlaced one, stereo, one too large) changes nothing but
the log, which says so.

## Limits

- **A new desktop size ends the session on IRIX's screen.** IRIX has no way to do it otherwise.
- **The size chosen in the menu isn't kept** when B2R ends: `--size` is.
- **Old programs may count on 1280 x 1024.** One that asks for a window of just that size gets it in
  a corner of a larger desktop (INFERRED: IRIS GL's `prefposition` with fixed numbers; none tried).
- **Screenshots** (`-W`, `shot`) and captures have IRIX's size, not the window's. A capture that is
  open when IRIX loads another format ends there ([re-renderer.md](re-renderer.md#captures)).
- **A recorded trace** (`-g`) has one size: `gfxview` and `getest` don't follow a format in it.

## Checked

2026-12-27, first without the graphics card and without a window on the person's screen:

- **The rules** (`scr_fit`, `pic_in`, `pic_out`, `scr_want`, the drag, docking, the capture's bounds):
  [test/screentest.py](../test/screentest.py) calls the window's code with Windows' functions replaced
  and compares it with a model of its own, on thousands of random sizes. 30 mistakes planted in copies
  of the code, one in each, were all noticed.
- **The menu and its question:** [test/uitest.py](../test/uitest.py); 20 planted mistakes, all noticed.
- **The format:** the sizes that IRIX's own kernels then work with, by script on every machine
  (`size`, `xrestart`, a new login): 1733 x 977 on the Crimson and on both Onyxes with four raster
  managers, 1440 x 900 on the 4D/480 with one. `xdpyinfo` said the size, `gfxinfo` "Managed" and
  "Display" of it at 60 Hz.
- **A real window,** on a Windows desktop that nobody sees, with a Vulkan driver of the project's own
  that has no graphics card behind it, under Khronos' validation layer with synchronisation validation
  (build/headless/nullicd, not in git): dragged by every side and corner, as small as 298 x 184 and
  fast, maximised, minimised, full screen, 300 random sizes and states in a row, two displays in one
  window, docked windows. The picture was where the rules put it, at the window's size, each time, and
  the validation layer had nothing to say. A test's window (`-N`) stayed under the others and was
  never activated, in full screen either.
- **All of it together,** in such windows, on the three releases (`irix53`, `irix62`, `irix65` in the
  same folder): the PROM's console; root's login; the window dragged to a size of its own, which IRIX's
  picture was scaled into; "This window's" in its menu, and Yes. Some seconds later IRIX's screen had
  1500 x 800 pixels on the 4D/480, 1733 x 977 on the Crimson with four raster managers and 2011 x 1203
  on the R10000 Onyx with four RM5s, one for each of the window's, which hadn't changed. After the next
  login `xdpyinfo` said the same. Then 1280 x 1024 from the menu, full screen, 1440 x 900 from the menu
  there, and back out of full screen: the window had that size, and IRIX too. The validation layer
  said nothing.
- **3D** (`gl53`, `gl62`, `gl65`): SGI's demo `ideas`, its window maximised, at 1440 x 900, 1733 x 977
  and 1600 x 1200, which `--size` had set, with B2R's window dragged smaller meanwhile; then at
  1024 x 768, 2560 x 1440 and 1280 x 1024, chosen from the menu while it drew. The render passes
  covered the new frame buffer each time, and the validation layer said nothing.
- **What is drawn there,** without a window: the same demo recorded at 1440 x 900, 1733 x 977 and
  1920 x 1200 with venice JIT, and drawn from the recording by the raster model in C (`rerast --vof`).
  The desktop, its icons and the demo were where they belong, over all of the screen.
- **The other ways to run it:** the window's own tests, and the three sessions with `--jit`, with the
  code for processors without AVX-512 ([host-cpu.md](host-cpu.md)): the same.
- **Two pipes** (`irix2`, `irix2d`), the R10000 Onyx: a size for each from the start, and new ones for
  both, or for the second alone, from the menu ([re-pipes.md](re-pipes.md#checks)).

Then on the graphics card, under the validation layer with BREAK and synchronisation validation, which
said nothing:

- **A window on the screen** (build/live/winlive.py, not in git): IRIX 6.5.22 on the R10000 Onyx, two
  CPUs, four RM5s, venice HLE. What the window showed was compared with IRIX's own picture. At 1:1, and
  at 2 x 2 on the full screen of 3840 x 2160, every value was the same; scaled, none was further than
  1.2 of 255 from a linear filter's. The window was dragged to 1700 x 1000, IRIX's desktop took that
  size, and `ideas` drew there while the window was dragged smaller and back; then came the full
  screen and the window again, and 1280 x 1024. It never came to the front.
- **regress.py's 291 checks** ([re-tests.md](re-tests.md)), which draw at SGI's own sizes: all pass.

## Open questions

- How a person finds it: the sharpness of a scaled picture, and whether the drag is smooth on the
  graphics card.
- Programs that count on 1280 x 1024 (none is known yet), and other 3D programs than `ideas` at new
  sizes.

## Sources

- Code: [gfx/screen.asm](../gfx/screen.asm), [gfx/screen.inc](../gfx/screen.inc),
  [gfx/vk.asm](../gfx/vk.asm), [gfx/vkthread.asm](../gfx/vkthread.asm),
  [gfx/vof.asm](../gfx/vof.asm), [sys/mpg.asm](../sys/mpg.asm),
  [host/sizeui.asm](../host/sizeui.asm), [host/control.asm](../host/control.asm),
  [host/b2r.asm](../host/b2r.asm) (`--size`).
- IRIX's: the video formats of 6.2 (`/usr/gfx/ucode/RE/dg2/vof`) and their README, setmon(1G),
  xdm(1), Xsgi(1); the kernels' own loading of a format
  ([re-display.md](re-display.md#video-formats-vof)).
- Related: [re-renderer.md](re-renderer.md), [re-display.md](re-display.md), [re-mpg.md](re-mpg.md),
  [re-pipes.md](re-pipes.md), [input.md](input.md),
  [re-threads.md](re-threads.md#vulkan-on-a-thread-of-its-own).
