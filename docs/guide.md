# Using B2R

From a Windows PC to an IRIX desktop: what you need, how IRIX is installed, and what B2R's window,
files, network and sound can do. [README.md](../README.md) says what B2R is, and
[docs/README.md](README.md) lists the documents that say how it works.

1. [What you need](#what-you-need)
2. [The first start](#the-first-start)
3. [Installing IRIX](#installing-irix)
4. [The window](#the-window)
5. [Files](#files)
6. [Disks](#disks)
7. [Network](#network)
8. [Sound and serial ports](#sound-and-serial-ports)
9. [Graphics](#graphics)
10. [The command line](#the-command-line)
11. [When something doesn't work](#when-something-doesnt-work)

## What you need

**A PC** with 64-bit Windows 10 (version 1903 or later) or 11 and

- a processor with AVX2, BMI2, FMA and F16C: Intel's since 2013 (Haswell), AMD's since 2017 (Zen),
  but not the Pentiums and Celerons of those years. B2R says so if yours lacks something. AVX-512 is
  used where it is there. There is no least number of cores: IRIX starts on a single one too, and a
  machine may have more processors than the PC. With four or more, the emulated processors and the
  graphics run side by side;
- 8 GB of memory. A machine takes its own memory, 0.7 GB more, and 30 MB for each of its processors.
  What B2R proposes for a new machine goes by the PC's processors and memory;
- room on a drive: 0.4 to 1.3 GB for an installed IRIX, more as its disk fills, and the images of
  its CDs;
- a graphics card, or the graphics that are part of some processors, with a driver for Vulkan 1.3.
  Programs that use OpenGL or IRIS GL need its extension `VK_EXT_fragment_shader_interlock` for
  their full speed: without it B2R takes the [slower drawing](#graphics) by itself. In a PC with
  both, B2R draws on the card, unless only the processor's graphics have Vulkan 1.3.

B2R itself is one file, `b2r.exe`: there is nothing to install. So far it has run on one computer
only, with Windows 11 and an AMD Ryzen 9 9950X3D, on an NVIDIA card and on the small Radeon that is
part of the processor.

**The machine's PROM files** and **IRIX on CD**, or on a disk image. Both are SGI's and don't come
with B2R.

| Machine | IRIX | CDs |
|---|---|---|
| POWER Series | 5.3 | one: "IRIX 5.3" |
| Crimson | 6.2 | two: "IRIX 6.2", part 1 and part 2 |
| Onyx | 6.5.22 | seven: Installation Tools and Overlays 1, 2 and 3 of 6.5.22, its Applications (November 2003), and from the 6.5 set Foundation 1, Foundation 2 and ONC3/NFS Version 3 |

A CD is an image of the whole disc (`.iso`, `.img`), as a CD drive on Windows reads it. A `.bin`
with a `.cue` beside it is another kind, which B2R can't read: convert it to an `.iso` first. These
are the releases that B2R is tested with.

### The PROM files

A machine starts from the PROMs on its boards. B2R tells the files by their size and contents, so
their names don't matter.

| | POWER Series | Crimson | Onyx R4400 | Onyx R10000 |
|---|---|---|---|---|
| Processor board | 070-040x-008, 128 KB | 070-081x-005, 1 MB | 070-1122-011, 128 KB | 070-1466-001, 256 KB |
| Its settings | | 070-1200-001, 2 KB | 070-1121-002, 2 KB | |
| I/O board | 070-035x-010, 256 KB | 070-035x-010, 256 KB | `io4prom.bin` | `io4prom.bin` |
| Graphics | `GE8prom.u` | `GE8prom.u` | `GE10prom.u` | `GE10prom.u` |

The numbers are SGI's, from the chips' labels. The last three files are on IRIX's CDs, inside its
packages, and an installed IRIX has them too, in `/usr/gfx/ucode/RE` and `/usr/cpu/firmware`. A
script in B2R's repository takes them off the image of a CD (it needs Python):

```
python tools/irixsw/cdfile.py "IRIX 5.3.img" usr/gfx/ucode/RE/GE8prom.u
python tools/irixsw/cdfile.py "IRIX 6.5 Foundation 1.img" usr/gfx/ucode/RE/GE10prom.u
python tools/irixsw/cdfile.py "IRIX 6.5 Foundation 1.img" usr/cpu/firmware/io4prom.bin
```

Both graphics files are on IRIX 5.3's CD. The Crimson needs that `GE8prom.u` too: with the one from
6.2's CDs the top of its PROM's screen is garbled.

## The first start

Unpack `b2r.exe` from the [download](https://github.com/tyfighter/Back2Reality/releases/latest) into
any folder and start it with a double click. It isn't signed, so Windows may warn you when you start
a downloaded copy for the first time: *More info* and then *Run anyway* start it. Where Windows 11's
Smart App Control is on, it blocks `b2r.exe`, and [makes no exception for a single
program](https://support.microsoft.com/en-us/topic/what-is-smart-app-control-285ea03d-fa88-4d56-882e-6698afdb7003).

B2R keeps its machines in `Documents\Back2Reality`, each in a folder of its own, with its settings,
its disks and its NVRAM. (Another place: `b2r --library FOLDER`. Where OneDrive has your documents,
B2R takes the folder `B2R` in your own user folder.)

1. **Add the PROM files.** Open *PROM files* at the left and drop yours onto the window, in any
   order. The page shows which machine needs which, and what is missing.
2. **Make a machine.** *New machine* asks three things: which machine; how large; its disk and IRIX.
   The recommended size fits your PC. More processors help only the programs that use them, and each
   can keep one of your PC's cores busy.
3. **Its disk:** *Install IRIX on a new disk*, with its size and the first CD's image; or *Use a
   disk image that has IRIX*, which is used where it is. 4 GB are enough to begin with: an
   installation takes 0.4 to 1.3 GB of them. The file grows as the disk fills. IRIX 5.3 uses no more
   than 8 GB of a disk.
4. *Create and start.* The machine gets a tab with its screen.

A click into its screen gives the machine your mouse and keyboard. **Ctrl+Alt gives them back.**

Everything can be changed later in the machine's settings, for its next start.

## Installing IRIX

IRIX 5.3 and 6.2 take about a minute, 6.5.22 about five, and the time you need for its CDs. (On the
PC above. Your answers are in **bold**, what the machine says is in "quotes".)

### To the installer

The CD has to be in the drive: the new machine's page put it there, and *CD-ROM* above the screen
shows it.

**POWER Series and Crimson.** The machine finds nothing on its new disk ("boot file not found") and
shows the "System Maintenance Menu".

1. **2** and Enter: "Install System Software".
2. "Insert the installation CD-ROM, then press \<enter>:" **Enter**. The installer is copied to the
   disk and starts.

**Onyx.** It says that it is "Unable to boot".

1. *Continue* (or any key), then *Install System Software* (or the key **2**).
2. *Local CD-ROM* is chosen already: *Install*, then *Continue* at "Insert the installation CD-ROM
   now."

Then the installer asks about the new disk: "Make new file system on ... [yes/no/sh/help]:" **yes**,
and "Are you sure?" **y**. On the Crimson the file system's kind is **xfs**, and on the Crimson and
the Onyx its block size **4096**.

What follows is `inst`, IRIX's installer. Its prompt is `Inst>`.

If an installation is broken off, start the machine again: it goes back into the installer by
itself, which asks whether to go on where it was.

### IRIX 5.3 on a POWER Series

1. **go** installs what IRIX takes by itself for this machine.
2. "Installations and removals were successful." **quit**.
3. "Restart?" **y**. The machine starts from its disk, and the login screen comes up.

### IRIX 6.2 on a Crimson

1. A text about the release appears a page at a time, with "more? (h=help)" at its end: **q**,
   without Enter.
2. "Please enter a choice [1]:" **2**, which leaves out the CD's own start-up questions.
3. **go**, and wait for "Installations and removals were successful."
4. Put in the second CD (*CD-ROM*, *Insert a CD image*) and type **from /CDROM/dist**, then **go**
   again. It brings the login screen with pictures, the desktop's tools and the RealityEngine's
   demos.
5. **quit**, and at "Restart?" **y**.

### IRIX 6.5.22 on an Onyx

inst has to know all seven CDs before it can choose what fits together, and then wants most of them
a second time. One drive is enough: at each question change the image, and answer.

1. At `Inst>`: **from /CDROM/dist**. Then **q** (without Enter) at "more?", and Enter at "Please
   enter a choice [1]:", the maintenance stream.
2. "Install software from: [/CDROM/dist]" comes after each CD. Put in the next, and answer:

   | CD | Answer |
   |---|---|
   | Overlays 2 of 3 | **Enter** |
   | Overlays 3 of 3 | **Enter** |
   | Foundation 1 | **Enter** |
   | Foundation 2 | **Enter** |
   | ONC3/NFS Version 3 | **/CDROM/dist/dist6.5** |
   | Applications, November 2003 | **/CDROM/dist**, and **q** at "more?" |
   | that was the last | **done** |

3. **keep incompleteoverlays**.
4. **conflicts** lists what can't be installed because something is missing on these CDs: a part of
   Java's and one of Inventor's for developers. **conflicts 1a 2a** leaves both out, and **conflicts
   1a** what depended on them, until it says "No conflicts". (With other CDs the list is another
   one: choose the line "Do not install" of each.)
5. **go**. inst asks for one CD after another by its name. Put it in and press Enter. The order was:
   Foundation 1, Applications, ONC3/NFS, Foundation 2, Overlays 3, Overlays 1, Overlays 2.
6. "Installations and removals were successful." **quit**. "Requickstarting ELF files" stands there
   for about a minute; that is IRIX's own pace.
7. "Restart?" **y**.

SGI's further patches for 6.5.22, and a selection for a complete system, are in [ip19.md](ip19.md)
"IRIX 6.5.22".

### After the installation

The accounts `root`, `guest` and `demos` have no password: a click on the picture, or the name and
Enter, is enough. *EZsetup* makes an account of your own. The login on the console asks "TERM =
(vt100)": Enter.

Then set the disk up for files from Windows ([below](#setting-a-disk-up)). And before you close the
machine, [shut IRIX down](#shutting-down).

## The window

| To | Do |
|---|---|
| give IRIX the mouse and the keyboard | click into its screen (IRIX doesn't see that click) |
| have them back | Ctrl+Alt |
| fill your monitor, and come back | Ctrl+Alt+Enter |
| change the window's size | drag its border: IRIX's picture is scaled to it |
| see one pixel of IRIX's as one of the monitor's | *Actual size* |
| give IRIX's desktop another size | *Desktop size* |
| pull a machine out into a window of its own | drag its tab off the strip, or *Own window* |
| use the serial console | *Console*: a tab with a terminal; Ctrl+Shift+C and V copy and paste |
| save a picture of the screen | *Picture of its screen* |

While IRIX has the keyboard, all keys are its own, but for Ctrl+Alt+Del. There is no mouse wheel.

**The desktop's size** can be anything from 640 x 480 to 2560 x 2048, as far as the machine's raster
managers reach: one shows up to 1.3 million pixels (1280 x 1024), two up to 2.6 million (1920 x
1200), four all. IRIX can take another size only when its X server starts again. B2R does that for
you after a question, in about seven seconds, and **whoever is logged in is logged out at once**.

### Shutting down

IRIX writes to its disk late, so it has to be shut down before the machine is switched off: *Shut
down* above its screen (once [the disk has been set up](#setting-a-disk-up)), "Shut Down System" in
the *System* menu of IRIX's Toolchest, or **init 0** as root. If you close a machine that still runs
IRIX, B2R asks first. The NVRAM is written at a normal end too.

Machines can also go on without a window: closing the main window asks, and an icon at the clock
brings it back.

## Files

There are five ways between Windows and IRIX. The first, a CD, works with any IRIX. The other four
need the disk to be set up once.

### CDs

*CD-ROM* above the screen, or the window's title bar menu, puts a CD's image into the drive while
IRIX runs, or **a folder of Windows'**, which IRIX sees as a CD. IRIX finds it by itself after some
seconds, as `/CDROM` and as an icon on the desktop. A folder may hold up to 2 GB.

To take a CD out, eject it in IRIX: the icon's menu, or `eject` in a shell (IRIX 5.3:
`/usr/etc/mediad -e 4`). *Eject* in B2R's menu asks first if IRIX still uses the CD. A machine needs
the drive from its start; new machines have one.

### Setting a disk up

1. Start IRIX and choose *Files*, *Set up copying on this disk* (in a window without the interface:
   *Copy files*, *Set IRIX up for this*). A small CD goes into the drive.
2. In an IRIX shell as root: **sh /CDROM/setup**. It ends with "Done".

It writes a start-up script of a few lines, a line in `/etc/fstab` and an address for Windows, and
nothing else: B2R works with what IRIX has. **sh /CDROM/setup remove** takes it all out again. If
root has a password, put a line with `b2r` into the file `/.rhosts`.

### Copying files

*Files*, *Copy files to IRIX* or *Copy a folder to IRIX* puts copies on the desktop of whoever is
logged in. *Copy from IRIX* shows IRIX's folders and asks where in Windows the copies should go. If
a name is there already, B2R asks whether to replace it, to keep both or to leave it.

### Shared folders

*Files*, *Share a folder* lets IRIX use a folder of Windows' directly, as `/host/NAME`, or *read
only*. Both sides see each other's changes within a second or so. The machine's settings keep the
folders, up to 32.

Programs that need Unix's own file types or permissions, and files of 2 GB and more, belong on
IRIX's disk.

### Dropping files on the window

Drag files from Windows' Explorer onto the machine's screen:

| Dropped on | What happens |
|---|---|
| a folder's window or icon | they are copied into it |
| a program's icon | it opens them |
| the dumpster | they are copied into it |
| the desktop's background, or any other window | they are copied to the desktop |
| a shelf, or a drop pocket | only a reference to them is made there |
| the login screen | nothing |

It is always a copy. If the machine has your mouse, press Ctrl+Alt first. In IRIX 5.3 the icons on
the background take nothing; folders' windows do.

### Dragging files out of the window

While the machine has your mouse, drag an icon to the edge of its screen and push on past it. Then
it is Windows' own drag: let go over a folder, or over a program, which opens a copy. Escape gives
up.

Nothing can be dragged either way while B2R runs as administrator and Explorer doesn't. The details,
the limits and the speed of all five ways are in [files.md](files.md).

## Disks

A disk is an image file, and **IRIX writes straight into it**. Copy the file, while the machine is
off, before you try something risky. *Keep changes to the disks* in the settings, switched off,
makes every run start from the same disks.

### A second disk

1. In the machine's settings, *Disks and CDs*, *Add a disk*, *New and empty*. Its number is 2, if
   you leave it.
2. Start IRIX, and as root type **Add_disk 2**. It makes a file system, has it mounted as `/disk02`
   and writes the line for it into `/etc/fstab`.

On IRIX 6.2 SGI's script writes the wrong kind into that line, and ends with "Invalid argument":
change `efs` to `xfs` in the last line of `/etc/fstab`, and type **mount /disk02**.

A disk image from elsewhere works in the same way if it has SGI's volume header, as every IRIX disk
has. [sgilabel.py](../tools/sgilabel.py) writes one onto an empty image, [efs.py](../tools/efs.py)
and [xfs.py](../tools/xfs.py) read files from a disk without IRIX
([tools.md](tools.md#disks-and-files)).

## Network

A machine can be on your network like any other computer. B2R needs [Npcap](https://npcap.com) for
that, installed without its option to restrict access to administrators.

1. In the machine's settings, *Network*, *Automatic*, or one of this PC's adapters by its name. It
   has to be one with a cable: most Wi-Fi adapters can't carry a second computer. If you run several
   machines at the same time, each needs a station address of its own.
2. In IRIX, as root: **chkconfig autoconfig_ipaddress on**, and restart. IRIX 6.2 and 6.5 then get
   their address from your router. IRIX 5.3's program for that got no answer from the one router it
   was tried with: give it a fixed address, in `/etc/hosts`.
3. For names on the internet, `/etc/resolv.conf` has a line `nameserver` with your router's address
   (6.2: and a line `hostresorder local bind`; 6.5: `hosts: files nis dns` in `/etc/nsswitch.conf`).
   For the way out, `/etc/config/static-route.options` has

   ```
   $ROUTE $QUIET add default ROUTER                      (IRIX 5.3 and 6.2)
   $CAP_NET "$ROUTE $QUIET add default ROUTER"           (IRIX 6.5)
   ```

If the cable isn't plugged in, the machine starts all the same, and joins the network when it is. It
joins again by itself after the PC has slept.

IRIX gets no security fixes any more, and its accounts begin without passwords. Keep it inside your
own network.

More, and what was tried: [ioboard.md](ioboard.md) "On the host's network".

## Sound and serial ports

An Onyx can have SGI's Audio/Serial Option: the sound of an Indigo2 and six serial ports. Switch
*Sound* on in the machine's settings. Then:

- **The PROM** says at the next start that a board is new, and waits for Enter. In its Command
  Monitor **update** makes it remember.
- **IRIX** needs the board's drivers, SGI's packages `aso` and `aso_audio`, from a CD of their own.
  [aso.md](aso.md#what-irix-needs) has the versions and the commands.

A port can be a serial port of your PC (`COM3`), a named pipe for a terminal program (`pipe:NAME`),
or a loop. The POWER Series and the Crimson have no sound.

## Graphics

All settings are on the page *Graphics*.

- **Raster managers,** 1, 2 or 4: more of them give larger desktops and smoother edges (up to 8 or
  16 samples a pixel). *Texture memory* is 4 MB or 16 MB.
- **Displays:** two on machines with up to four processors, up to three on an Onyx. Each is a
  graphics pipe of its own with an X screen of its own. They lie side by side or one above the
  other, in one window or in one each.
- **Drawing:** *Fast* carries the graphics commands out on your graphics card. *SGI's microcode*
  runs what SGI's boards ran, on emulated geometry engines: closer to the hardware, slower, and it
  doesn't need the extension that *Fast* does.
- **Refresh rate:** 60 Hz as on SGI's monitors, or your monitor's. IRIX is told the rate, but a
  program that moves a fixed step for each picture then runs that much faster.
- **RealityEngine** off: the machine has its serial console only.

After a change of an Onyx's boards (processors, memory, displays, sound) its PROM lists what is
different and waits for Enter at every start, until **update** is typed in its Command Monitor once.

## The command line

With options, `b2r` is one machine in a window of its own, without the interface, and its serial
console is the window you started it from:

```
b2r --system IP15 --num-cpus 2 --mem 128 -G GE8prom.u -D 0,1,irix53.img -R 0,4 -n nvram53.bin
b2r --system Crimson --mem 128 -G GE8prom.u -D 0,1,irix62.img -R 0,4 -n nvram62.bin
b2r --system Onyx --num-cpus 4 --mem 256 -G GE10prom.u -D 0,1,irix65.img -R 0,4 -n nvram65.bin
```

The other PROM files are looked for in the folder `roms`. For a machine of the interface's, the page
*Advanced* of its settings shows this command and copies it, which is an easy way to one of your
own.

| Option | |
|---|---|
| `--system NAME` | `IP7`, `IP13`, `IP15` (POWER Series), `Crimson`, `Onyx`, `IP25` (the Onyx with R10000s) |
| `--num-cpus N`, `--mem MIB`, `--cpu-mhz N` | how large it is |
| `-D C,ID,FILE` | a disk: controller, SCSI number, image. IRIX starts from `0,1` |
| `-o` | the disks after it are only read; what IRIX writes is gone at the end |
| `-R C,ID[,PATH]` | a CD-ROM drive, with an image or a folder in it, or empty |
| `-G FILE` | the RealityEngine, with its PROM file. Without it there is only the console |
| `-n FILE` | the NVRAM. Each machine needs a file of its own |
| `--rms N`, `--rmtype 4` or `5` | raster managers, and their type (4 MB or 16 MB of texture memory) |
| `--pipes N`, `--layout side`, `stack`, `one`, `docked`, `apart` | displays, and how they lie |
| `--size WxH`, `-b`, `--jit` | the desktop's size; the monitor's refresh rate; SGI's microcode |
| `--share FOLDER`, `--share-ro FOLDER` | shared folders |
| `--ether ADAPTER` or `auto`, `--mac ADDRESS` | the network, by the adapter's name in Windows |
| `--aso`, `--sound auto`, `--aso-port N,WHERE` | the Onyx's sound and serial ports |

All others, for tests and measurements too, are in [system.md](system.md#31-command-line). Scripts
can drive a machine with [drive.py](../tools/drive.py)
([tools.md](tools.md#driving-the-emulator-toolsdrivepy)).

## When something doesn't work

| What you see | What it is |
|---|---|
| "B2R needs Vulkan 1.3" | The graphics card's driver is too old or missing |
| A machine ends as soon as it starts, and its *Log* says "the graphics card or its driver can't draw a RealityEngine" | The same, or the card itself is too old. A newer driver may help |
| A machine ends as soon as it starts, and its *Log* says "there is too little free graphics memory" | Each display takes 400 MB of the graphics card's memory, and more for a larger desktop. End other programs that draw, or give the machine one display |
| A machine ends, and its *Log* says "no memory for ..." | Windows has no more memory to give. End other programs, or give the machine less memory or fewer processors |
| IRIX doesn't reach the network | The *Log* says what the network does: no Npcap, no adapter with a cable, an adapter that is away, or "sending fails" where an adapter takes nothing from a second computer. Its name in the settings has to be one that Windows has |
| "The graphics driver was reset or replaced", and the picture stands still | Windows starts the driver again when it is updated, or when a program has kept the graphics card busy for more than two seconds. IRIX still runs: [shut it down](#shutting-down), then start the machine again |
| The *Log* says "so SGI's microcode draws (--jit), which is slower" | The driver lacks `VK_EXT_fragment_shader_interlock`, which the fast drawing needs. A newer driver may have it |
| "The files can't be copied into the library", "The machine's folder can't be made" | Windows doesn't let B2R write into its folder in *Documents*. If *Controlled folder access* is on (*Windows Security*, *Virus & threat protection*, *Manage ransomware protection*), it keeps out programs that Windows doesn't know: allow `b2r.exe` there, or choose a folder elsewhere with `b2r --library FOLDER` |
| The PROM stops at "Press \<Enter> to continue" at every start of an Onyx | Its boards aren't those it remembers: `update` in its Command Monitor |
| "root and swap are on the same partition ... Do you wish to continue booting" | An installation was broken off before: **y** goes on with it |
| "swap partition (0) is not a valid swap area" | The disk has no volume header: make it with B2R, or with [sgilabel.py](../tools/sgilabel.py) |
| "IRIX hasn't been shut down" when you close | See [Shutting down](#shutting-down) |
| IRIX's clock is behind after the PC has slept | The time that the PC slept doesn't count for the machine. **date** as root sets it, or the machine's next start does |
| A machine ends, and its *Log* says "Windows can't read or write a file of this machine's" | The drive with the disk's image is full, or was taken away. A disk made with B2R takes only the room that IRIX has used, and grows: make room, then start the machine again |
| IRIX checks its disk at the start | It was switched off while it ran. Let it finish |
| Copies and shared folders say that IRIX doesn't answer | The disk hasn't been [set up](#setting-a-disk-up), or IRIX is still starting |
| `inst` on an installed IRIX 5.3 with several processors stops in the middle of its exit commands | SGI's own fault ([irix-fixes.md](irix-fixes.md) "The installer's lost signal"): start it with **runon 0 inst** |
| "MCO: invalid VME adapter number", "Audiostate: Error" | Nothing: IRIX looks for boards that aren't there |

If B2R itself ends with an error, its *Log* has the reason, and a fault of its interface is in
`crash.txt` in the library's folder. When you report something, say which version you have: it
stands at the beginning of the *Log* and under *Preferences*.
