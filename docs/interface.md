# B2R's own interface

`b2r`, started without options, opens a window with the machines there are: it makes new ones,
changes their settings, starts them, shows their screens in tabs, and shuts them down. A tab can be
pulled off to be a window of its own. The interface is native Windows code (`ui/`, NASM) in the same
`b2r.exe`, drawn by a small renderer of its own with Vulkan ("Drawing" below), and needs nothing
installed. A machine is still a run of `b2r` with options ([system.md](system.md)), in a process
of its own, which the interface starts and speaks to (`host/page.asm`).

**Status (2026-12-28):** the design of 2026-12-27 is built. It was tried on a Windows desktop that
nobody sees, with a Vulkan driver that draws on the CPU ("Testing"), up to IRIX 5.3, 6.2 and 6.5.22
in tabs, and once on the screen and a graphics card, by hand, with a Crimson ("Checked"). "Not there
yet" has what is missing.

- Decision (Ty, 2026-12-27): the interface is "purely natively, modern Windows", very much like
  VMware Workstation or VirtualBox.
- Decision (Ty, 2026-12-27): a running machine's screen is a tab, and tabs can be dragged out to
  become windows of their own.
- Decision (Ty, 2026-12-27): built as the mock-up of that day shows it; later rounds of design are
  held in the running program.
- Decision (Ty, 2026-12-27): neither Direct2D drawn by the CPU nor GDI, whose pictures Windows then
  copies to the graphics card, nor WinUI 3, which is too large (28 files, 54 MB). B2R draws its
  interface itself, and ships as a single executable.
- Decision (Ty, 2026-12-27): with Vulkan, as the machines do. B2R is no use without it, so a PC
  that has none gets a message box, and there is no second way to draw.
- Decision (Ty, 2026-12-14): one `b2r.exe` ([system.md](system.md)); the interface is part of it.

## What a person sees

### The main window

Its title bar holds the tabs; there is no menu bar. At the left is the list of machines, each with
its state under its name, and under them *New machine*, *PROM files* and *Preferences*. The button ≡
folds the list away.

- The first tab, *Library*, always stays. It shows the machine that is chosen in the list, in three
  parts: *Overview* (its last screen, its hardware, its notes), *Files* (what its folder and its
  settings name, and how much of this PC's disk that takes) and *Log* (what its last run said, a
  line that is too long for the page on two or more). A click on a line of the hardware opens the
  settings at that place. For a machine that runs, the picture is its screen as it is now, once a
  second.
- A machine that runs has a tab with its screen. Above the screen is a row of tools (shut down, full
  screen, desktop size, CD-ROM, files, a picture, the console, a window of its own), below it a line
  with its state: how busy its processors are, its disks, network and sound at work, how many
  pictures a second it draws.
- A click on a running machine in the list brings its tab, or its window, to the front.
- The machine's chassis gives its page its colour: the POWER Series, Crimson and Onyx each have
  theirs.

### The machines' pictures

A machine is shown in its chassis: in the list, on its page and its tab, in its settings, and in the
task bar when it has a window of its own. Its settings say which chassis that is: the smaller one,
if SGI's had room for all of its boards.

| Machine | Its chassis |
|---|---|
| POWER Series with up to 4 processors and one display | the single tower, brown, with a blue hat |
| POWER Series with 8 processors, or two displays | the rack, brown |
| Crimson | the single tower, red, with a slate-gray hat |
| Onyx with up to 4 processors, one display and 2 GiB | the deskside chassis, black and purple |
| Onyx with more of any of these | the rack, black, with a purple panel |

- Decision (Ty, 2026-12-28): the pictures are made from the vector drawings in SGI's publications,
  so that they look like the machines.
- They are the five chassis of the "IRIS Family Tree" in SGI's Hardware Developer Handbook, made
  simpler (`ui/chassis.inc`). Their colours are the machines' in photographs, the black ones' a
  little lighter. SGI's names and signs are only hinted at, by a few strokes in the large pictures.
- Room for the boards: the single tower with a RealityEngine takes two CPU boards, of two processors
  each. The deskside Onyx with a RealityEngine² takes one, of four, and one memory board, of up to
  2 GiB here (CONFIRMED: the handbook's tables 4-80 and 4-82; [ip19.md](ip19.md)).
- The handbook gives the hat of a POWER Series a colour for each kind of graphics, but names none
  for the RealityEngine. The blue is that of its drawing (GUESS for a real machine).

### Tabs and windows

| What a person does | What happens |
|---|---|
| drags a tab along the strip | it changes places; the others make room |
| drags it off the strip (30 units beside it, 22 above or below) | at once it is a window of its own, under the pointer; IRIX goes on |
| drags that window by its tab onto a strip of tabs | it is a tab there again |
| Esc while dragging | everything is as before |
| *Own window*, *Back to a tab*, or the menu of a right click on the tab | the same without dragging |
| × on the tab of a machine whose IRIX runs | a question: shut IRIX down, keep it running without a window, or cancel |
| × on the tab of a machine without a running IRIX | it is switched off |
| closes the main window while machines run | the same question for all of them |

A machine's serial console is a tab too, and can be pulled off as well. A window of its own has the
machine's picture in the task bar.

A click into a machine's screen gives IRIX the mouse and the keyboard, and Ctrl+Alt gives them back
to Windows ([input.md](input.md)). Ctrl+Alt+Enter makes the machine fill the monitor, and its tab
again. Over a full screen a bar comes down when the pointer is at the monitor's upper edge, with the
machines that run, their most important tools and the way back; it is there for 2.6 s at first, so
that a person knows of it.

### Menus

*Shut down* has: shut IRIX down; restart IRIX; reset (the button); switch off (the plug). The last
two ask first if IRIX is up. *Desktop size* is the list of sizes of [window.md](window.md), *CD-ROM*
that of [files.md](files.md#cds) with the CDs used before, *Files* those of
[files.md](files.md#copies) and [files.md](files.md#shared-folders). These three are the machine's
own menus: the interface reads them from the machine's process, shows them in its own look, and
passes the choice on as if it had been made there. What is chosen for the desktop's size or shared
there goes into the machine's settings too.

### Settings

One window with nine pages: *Processors and memory*, *Graphics*, *Disks and CDs*, *Network*, *Sound
and serial ports*, *Shared folders*, *Window and keys*, *Name and notes*, *Advanced* (the PROM and
NVRAM files, and more options for the command line). It works on a copy of the settings: *Save* puts
what was changed into the machine and its file, and anything else that closes the window drops it.
After each change the rest is made to fit again, so that the pages never show a machine that `b2r`
would refuse: a POWER Series has the processors of its model, a second display needs at most four
processors on it, a larger desktop needs more raster managers ([system.md](system.md) has the
rules). A machine that runs keeps what it started with; the settings are for its next start. The
page *Network* says so if Npcap isn't on this PC, or if *Automatic* finds no adapter with a cable
now: the machine starts all the same and joins the network later
([ioboard.md](ioboard.md#on-the-hosts-network)).

A change of an Onyx's boards needs `update` in its PROM's Command Monitor once ([ip19.md](ip19.md),
"The PROM's record of the boards"); the page says so. The interface doesn't write an NVRAM that is
there.

### A new machine

Three steps: which machine; how large; its disk and IRIX. The size that is recommended has a quarter
of this PC's logical processors, eight at most, since each is a thread that may be busy all the time
and the RealityEngine has threads of its own. The disk is a new empty one, on which IRIX is
installed from its CDs, or an image that has IRIX. Nothing is written before the last step's button,
which makes the machine's folder, its disk and its settings, and starts it. A new disk's file is
sparse: it takes no room until IRIX writes to it.

A new disk (2, 4, 9 or 18 GB) has SGI's disk label in its first block (`make_disk`,
ui/settings.asm): the volume header, a partition for swapping, one for the root file system, one for
the whole disk as a single file system, which IRIX's `Add_disk` uses, and one for the whole volume.
IRIX's installer needs a label and asks for `fx` without one, so "Install System Software" in the
PROM's menu works at the first start ([guide.md](guide.md) "Installing IRIX"). For a POWER Series
the label tells of 8 GB at most: IRIX 5.3's file system ends there, its `mkfs` refuses 9 GB, and on
18 GB it makes 1.7 without a word (CONFIRMED, 2026-12-30).

### PROM files

SGI's PROMs don't come with B2R. The page shows which machine needs which, and which are there.
Files with any names can be added, or dropped onto the window: they are told by their size and
contents, and copied into the library under names of B2R's own. If Windows doesn't let B2R copy
them, the page says why. A machine that lacks one opens this page when it is started.

### The keyboard

Everything can be reached without a mouse. Tab goes from one control to the next, and Shift+Tab
back; the arrow keys go to the neighbours of the same kind (machines in the list, the pages of the
settings, the values of one setting, tabs) without choosing any; Enter or the space bar presses what
has the focus. A slider takes the arrows itself. Esc closes a menu, or a window without its changes.
Ctrl+Tab goes to the next tab, and Ctrl+Alt+Enter gives a machine the whole screen. While a machine
has the mouse and the keyboard, all keys are IRIX's; Ctrl+Alt ends that, as in a machine's own
window.

### The console

A terminal of 80 by 24 letters on the machine's first serial port, a VT100 as IRIX expects, with
what has gone by above it (the last 256 KiB, also from before the tab was opened). Ctrl+Shift+C and
Ctrl+Shift+V copy and paste; Ctrl+C is IRIX's.

### Preferences, and the icon at the clock

Preferences: dark or light, or as Windows is set; the library's folder; a machine in another folder
can be added; and which version of B2R this is. Removing a machine that lies in the library's folder
sends its folder to the Recycle Bin, after a question. One that lies elsewhere is only taken off the
list.

If machines go on without the main window, B2R has an icon at the clock, which brings the window
back.

### What a machine says or asks

A machine that has something to say or to ask (a CD that can't be read, a graphics driver that was
reset, a desktop size that comes when X starts again, IRIX still up when its window is closed)
doesn't open a message box of Windows' while the interface is there: its process waits, and the
interface shows the question in its own look, over the window that the machine's screen is in. If
the machine fills the monitor, that window comes to the front first. Without an interface it is
Windows' message box, as in a run by hand.

## Processes

```
 b2r (the interface)                           b2r --home FOLDER --system ... (a machine)
 ┌───────────────────────────────┐             ┌──────────────────────────────────────────┐
 │ one thread: windows, drawing  │  messages   │ window thread: its window, a child of    │
 │                               │ ──────────▶ │   the interface's while it is in a tab   │
 │ a clock, ten times a second:  │  the page   │ control thread: menus' commands          │
 │   looks at the pages          │ ◀────────── │ CPUs, RealityEngine, devices             │
 └───────────────────────────────┘             └──────────────────────────────────────────┘
```

Each machine is a process, so that one that ends or crashes takes nothing else with it, and machines
go on when the interface is closed or crashes. What the interface needs to know of a machine it
reads from a piece of shared memory, the machine's **page**; what it wants it asks for by messages
that are posted and not waited for.

Only one interface runs for a library. A second one that is started brings the first to the front
and ends.

### The page

A machine that is started with `--home FOLDER` makes the shared memory `Local\b2r-PID`
(`host/page.asm`, `host/page.inc`): who it is (its folder), its window, the size and rate of its
desktop, whether IRIX runs, how busy each processor is, its CD-ROM drives and shared folders,
whether the mouse is held, a question that waits for its answer, and the console: what the machine
has sent, the last 256 KiB, and a queue for what a person types. The machine writes, the interface
reads, ten times a second; only the queue and the answers go the other way. A picture of the screen
comes in a second piece of memory, when the interface asks for one. An interface that is started
later finds the machines that run by their control windows (`host/control.asm`) and goes on from
their pages.

With `--home` a machine's log leaves out what is for B2R's own development: accesses to unknown
hardware, and the counters and registers at the end of a run.

### A machine's window in a tab

While its screen is in a tab, the machine's window is a child of the interface's window, though it
belongs to another process: Vulkan draws straight to it, with nothing in between. The interface
never moves it. It posts where it should be, and the machine's window thread does it
(`gfx/screen.asm`, `WM_SCR_HOST`). So a machine that hangs doesn't hang the interface. Windows ties
the two threads' input together; if the machine's window doesn't answer, the interface unties them.

If the interface ends without having let go of them (it crashed, or was ended in the Task Manager),
Windows destroys the machines' windows with its own. A machine then makes itself a new one with a
new Vulkan surface, in which it runs on like one started by hand, and the next interface for the
same library takes it back into a tab.

A full screen is the machine's window by itself, over the monitor; the bar is the interface's, over
it.

### Starting and stopping

`ui/process.asm` turns `machine.txt` into the command line of [system.md](system.md); the page
*Advanced* can add options to it.

IRIX is asked to shut down as each machine allows:

| Machine | Shut down | Restart |
|---|---|---|
| Onyx | its key switch, which the system controller tells IRIX of ([ip19.md](ip19.md)) | `init 6` by root's remote shell |
| POWER Series, Crimson | `init 0` by root's remote shell | `init 6` by root's remote shell |

The remote shell is the way files are copied ([files.md](files.md#copies)), so it works on a disk
that is set up for copying. Where nothing answers, the interface says so, and what to do in IRIX
instead. When IRIX is down the machine ends. *Switch off* ends the process, by force if it is still
there after 5 s.

When Windows shuts down, or the person logs off, while IRIX is up on a machine, the interface says
no, and Windows shows why ("IRIX is still running on Crimson. Shut it down first, so that its disk
stays clean."). Whoever goes on all the same switches the machine off.

## Files

The library is the folder `Documents\Back2Reality`, or the one `b2r --library FOLDER` names. Where
OneDrive has the documents it is `B2R` in the person's own folder instead: OneDrive would send a
machine's disks away at every change. A machine is a folder in it with

- `machine.txt`: its settings;
- `nvram.bin`; `disk.img` or its other disks, unless they are elsewhere;
- `screen.bmp`, IRIX's screen as it was last seen: when IRIX was asked to shut down, when the
  machine's window went out of sight, or at the end of a run that ended without a shutdown;
- `log.txt`, what the last run said;
- `Pictures`, those taken with the tool *Picture* (PNG).

`PROMs` holds the PROM files, `library.txt` the preferences, and `crash.txt` what is known of an
error that has ended the interface.

### machine.txt

UTF-8, a line each, `name = value`, for people to read and change too. A line that is missing has
the model's usual value; one that B2R doesn't know stays as it is.

| Name | Values |
|---|---|
| `name`, `notes` | any text |
| `machine` | `4D/220`, `4D/240`, `4D/280`, `4D/310`, `4D/320`, `4D/340`, `4D/380`, `4D/420`, `4D/440`, `4D/480`, `Crimson`, `Onyx R4400`, `Onyx R10000` |
| `processors`, `clock`, `memory` | how many; MHz; MB |
| `graphics` | `RealityEngine`, `none` |
| `displays`, `displays lie` | 1 to 3; `side by side`, `one above the other` |
| `raster managers`, `raster manager type` | 1, 2 or 4; 4 or 5; for each display, with commas between them |
| `desktop`, `refresh rate`, `drawing` | `1280 x 1024`; `60 Hz` or `as the monitor`; `fast` or `exact` |
| `network`, `station address` | `none`, `automatic` or an adapter's name; the machine's Ethernet address |
| `sound`, `serial port 72` to `77` | `none`, `default device`, `default device, no other program's`; as `--aso-port` |
| `disk C,ID`, `cd-rom C,ID` | an image's path; an image or a folder, or nothing: SCSI controller and number |
| `changes to the disks` | `kept`, `forgotten` |
| `shared folder`, `shared folder (read only)` | a path; as many lines as there are folders |
| `processors' threads`, `mouse` | `one each` or `one for all`; `as Windows'` or `its own steps` |
| `nvram`, `boot prom`, `i/o prom`, `graphics prom`, `more options` | paths, if not the usual ones; options for the command line |
| `last used` | written by B2R |

### library.txt

`colors` (`as Windows`, `dark`, `light`), `window` (where the main window was), `cd-rom used before`
(the last eight), and `machine`, the folder of each machine that lies elsewhere.

### A new machine's NVRAM

The PROMs fill an empty NVRAM with values of their own, but the Onyx's then chooses the serial line
for its console, so that the screen stays black, and it and the Crimson's stop in their menu at each
start. So a Crimson or an Onyx without an NVRAM gets one from the interface before its first start
(`ui/nvram.asm`): the PROM's own values, except that IRIX starts by itself, and on an Onyx with a
RealityEngine the console is on the screen. The POWER Series' PROM does both by itself. An NVRAM
that is there is never touched.

## The program and Windows

- `host/b2r.rc` puts the icon, the version ([tools.md](tools.md#building-buildps1)) and the manifest
  into `b2r.exe`. The icon is drawn from the interface's logo by `tools/mkicon.py`.
- Its **manifest** (`host/b2r.manifest`, which goes into the program as it is written, so its
  comments are in `b2r.rc`) says two things. The code page of the calls that take bytes is UTF-8, so
  the paths of PROMs, disks and folders may have any letters (Windows 10 1903 and later). And a
  double click makes no console window (Windows 11 24H2 and later); before that the interface gives
  back the one that Windows made for it. A machine started from a shortcut, with options, makes
  itself a console, since that is where its serial line is.
- `vulkan-1.dll` is loaded, and its functions looked up, before the interface makes its first call
  of one (`gfx/vkload.asm`, `dr_start`), so that `b2r.exe` starts without it and can say what is
  missing. A driver too old to have one of the functions gets a message of its own.
- An **error** in the interface (an access violation and the like) goes to `crash.txt`, and a
  message box says that the machines go on. Windows' own dialogs run other programs' code in the
  interface's process, which may catch what faults in it, so the interface only ends if nobody has
  caught it (`host/b2r.asm`, `crash_frame`).

## Drawing

`ui/draw.asm`, `ui/vulkan.asm`, `ui/text.asm`, `ui/icons.asm`, and the shaders `ui/ui.vert` and
`ui/ui.frag`.

- All that is drawn is **boxes**: filled, or a border, with round corners; a letter or an icon,
  whose shape lies in an atlas of 2048 × 2048 bytes; a machine's picture, which lies there with its
  colours; an image. A box takes 32 bytes. A window is one draw call for all of its boxes, and one
  more for each image.
- A window is laid out anew for each paint, and is painted only when something has changed. While it
  is laid out it registers what can be clicked, and which command that is; there are no controls of
  Windows'.
- **Letters** are laid out and drawn by DirectWrite, each once, at four places between two pixels,
  in gray, and blended with DirectWrite's own kind of contrast. The fonts are Segoe UI Variable, or
  Segoe UI where Windows doesn't have that, and Cascadia Mono, or Consolas.
- **Icons** are paths of our own. **A machine's picture** is up to 25 paths, each with its colour.
  They are put together once for each size, which takes 2 ms for the largest, so that the picture is
  a single box and fades as a whole. A small one leaves out what would only blur: it has bands in
  place of the grooves. In the sources a path is written as text (`PATH "M 3 8 h 10"`); what the
  program has is a byte or two for each number, which `path_lines` (`ui/icons.asm`) reads as it
  draws.
- Each window has a swapchain in FIFO mode, with as few images as the surface allows (there is room
  for 16), and one submission is on its way at a time.
- Sizes are in units of 1/96 inch and drawn at the monitor's scale; a window that is moved to
  another monitor follows.
- It draws on the graphics card that a machine would take, by the same routine (`vk_choose`,
  [re-renderer.md](re-renderer.md#vulkan-objects)).
- When the device is lost, as while the graphics driver is being changed, the next paint makes
  another one with all that belongs to it. Until there is one again, that is tried once a second. A
  window that is closed meanwhile doesn't wait for what the lost one still had to draw, which may
  never end.
- What Vulkan is asked for in structures that never change (the pipeline, the passes, the samplers)
  is mostly zeros, so the program has a list of the 187 values that aren't, and `dr_make` puts them
  in place once (`ui/vulkan.asm`, `made`).

### How a page is written

A page's routine cuts its box into rows and columns, writes texts into them and registers what can
be clicked. Such lines are macros, and most of what they are given is known beforehand, so they are
not calls in the program but **steps** (`ui/steps.inc`): a byte for which one, and one to a few for
each argument. The steps on lines that follow each other are one row, which stands in the code right
behind the call that carries it out (`steps_run`, `ui/steps.asm`):

```
  CUT l, cell, bar, 24                            ; 24 units off the left of the box bar: cell
  ZONE bar, ID(NONE, 0), Z_CAPTION | Z_NOKEYS
  TEXT foot, T_SMALL, C_TX2, "Changes take effect when the machine next starts."
```

- `BOXES row, name` names a module's boxes, at the head of its `.bss`; `STEPS_OVER` is its last
  line.
- A line between two steps begins a new row: an instruction, a label, a comment. Behind a row rax
  and r11 are the last step's, the other registers keep their values, and the flags are lost.
- No label may stand on a step's own line, since it would lie in the middle of a row's bytes
  (`test/uitest.py steps` looks for one).
- A new kind of step is one line of `STEP_LIST` and a routine with the ordinary arguments.

Painting a page takes much the same time as with a call for each step: 430 to 1,470 thousand
processor cycles in all by page, 6% more on one page and 3% less on another (means of two
measurements, 2026-12-29), which is 0.1 to 0.4 ms, and only when a window changes. `FN name, room,
rbx, rsi` with `OUT` and `FNEND` are a routine's beginning and ends, and texts for Windows are
written `WSTR name, "text"` ([size.md](size.md) says what these are in the program).

## Testing

`B2R_SHOTS=PREFIX` in the environment tells the interface that it is under test: `WM_APP + n`
then writes a picture of a window to `PREFIXnnn.bmp`, `WM_APP + 900` says where the pointer is taken
to be, `WM_APP + 901` how the monitor is scaled, and `WM_APP + 902` makes it fault. Its clipboard is
then a buffer of its own, since a desktop that nobody sees still shares Windows' clipboard with the
visible one (and the Recycle Bin).

The machine's side has tests in the repository: `test/screentest.py` (`home`: its window inside
another program's, pulled off, full screen, and when that program dies) and `test/uitest.py`
(`home`: its questions, menus and CDs, asked for by an interface). The interface itself is tried by
hand-written steps on an unseen desktop, with a Vulkan driver of our own that draws on the CPU;
those tools are not in the repository.

## Checked

By a person, on the screen and a graphics card of NVIDIA's, on 2026-12-28, for nine minutes: a
Crimson with IRIX 6.2 started, used and shut down. The validation layer, with synchronization
checked, said nothing, and Windows reported no hang and nothing from the graphics driver
(CONFIRMED). The Onyx and the POWER Series have not been run there from the interface yet, nor two
machines at once.

On a Windows desktop that nobody sees, with a driver that draws on the CPU, on 2026-12-27 and 28
(CONFIRMED for that desktop and that driver):

- **New disks:** all four sizes for all four machines had the right label, and IRIX 5.3, 6.2 and
  6.5.22 installed on such disks from the PROM's menu to the login prompt (2026-12-30).
- **IRIX in a tab,** 5.3 on a 4D/480, 6.2 on a Crimson and 6.5.22 on an Onyx with R10000s: started
  from the library, up to its login screen, shut down from the interface, started again. New
  machines of each kind from *New machine*: their PROMs take the NVRAM that is made for them.
- **The machine's window:** pulled off and put back, the whole screen and its bar, another size of
  IRIX's desktop, CDs, folders shared, a disk set up for copying, pictures, the console.
- **What must not be lost:** the interface was ended by force while a machine ran; the machine gave
  itself a window of its own, and a new interface took it on again. Windows' end is held up while
  IRIX is up, and only then.
- **Damaged files:** eleven libraries of 64 or 80 machines each, whose files were cut off, mixed up
  or filled with bytes at random. The first one ended the interface, by a machine without its PROM
  files on the page *Advanced*; since that was put right none has.
- **Nothing piles up:** all windows, pages and menus opened and closed twelve times over leave the
  same number of handles and the same memory. With nothing to do the interface takes no processor
  time; while a machine runs in its tab it paints twice a second.
- **The graphics driver:** none, one that is too old, one that is damaged, one that loses its device
  once, again and again, and for four seconds. The first three are said in a message box; after the
  others the windows are painted again.
- **Every click,** on 2026-12-29, in the program of the day before and in the one made smaller since
  ([size.md](size.md)): 3,110 ways through the pages, dialogs, menus and questions showed the same
  windows, places and pictures in both, and 369 ways of saving a setting or making a machine left
  the same files.
- The monitor at 100, 150, 200, 250 and 300%, dark and light colours.
- **The machines' pictures:** every size from 1 to 384 pixels, with all of its parts and nothing cut
  off. When they took the place of simpler ones, nothing else on the pages changed by more than a
  255th of a colour.

## Not there yet

- It has no names for a screen reader (UI Automation): what we draw ourselves Windows knows nothing
  of.
- The window for copying out of IRIX and the progress of a long copy are still Windows' own.
- An Onyx or a POWER Series with several displays shows them in the machine's one tab.
- Suspend and resume, snapshots, and copies of a machine.
- A machine whose IRIX hangs or has crashed looks as if it ran.

## Open questions

- Do a graphics card's own drivers present a child window of another process as they do a window of
  their own, without a copy more? INFERRED: the interface's window and the machine's are both
  presented by the same driver, and the way the first one goes is open to the second.
- Should the interface write the Onyx's record of its boards when somebody changes them in its
  settings, rather than explain `update`? Until now nothing but the PROM writes it (decision, Ty,
  2026-12-18; [ip19.md](ip19.md)).

## Sources

- Silicon Graphics: *Hardware Developer Handbook*, release 2.0 (30 May 1997): page 1-9 (the chassis'
  drawings), page 2-1 with table 2-1 (their colours), tables 4-80 to 4-82 (which boards fit in a
  tower, a rack and a deskside Onyx).
- SGI's NVRAM layouts: IRIX 6.5 `sys/EVEREST/nvram.h` (Onyx), IRIX 5.3 `sys/clover2.h` (Crimson).
- Microsoft: "Application manifests" (`activeCodePage`, `consoleAllocationPolicy`), "Console
  allocation policy", `WM_NCCALCSIZE`, `SetParent`, `AttachThreadInput`, `SHFileOperationW`.
- Vulkan 1.3 specification: dynamic rendering, `VK_KHR_swapchain`.
