# Files between Windows and IRIX

How files go from Windows into a running IRIX and back. [guide.md](guide.md#files) says how to use
it; this document says what becomes of a file on the way, how each way works, and what of it is
IRIX's own. There are five:

- **Copies,** both ways, from the window's menu or by a script.
- **Shared folders:** a Windows folder that IRIX uses directly, as `/host/NAME`.
- **Drops:** files dragged from Windows onto a folder or a program of IRIX's desktop.
- **Drags out:** files dragged from IRIX's desktop over the window's edge into Windows.
- **CDs:** a CD image, or any Windows folder, put into the CD-ROM drive while IRIX runs.

They use what IRIX has of its own: its remote shell and `tar`, its NFS client, its X server with
Motif's drag and drop, and its programs for CDs. But for the CDs, B2R speaks to them as another
machine on IRIX's Ethernet would, and is that machine itself ("The link"). Nothing of B2R's runs in
IRIX. A sixth way needs no running IRIX: the transfer disk and the tools that read and write a disk
image ([tools.md](tools.md#disks-and-files)).

The code: [host/link.asm](../host/link.asm), [host/copy.asm](../host/copy.asm),
[host/copyui.asm](../host/copyui.asm), [host/share.asm](../host/share.asm),
[host/nfs.asm](../host/nfs.asm), [host/shareui.asm](../host/shareui.asm),
[host/drop.asm](../host/drop.asm), [host/dragout.asm](../host/dragout.asm),
[host/xclient.asm](../host/xclient.asm), [host/media.asm](../host/media.asm),
[host/iso9660.asm](../host/iso9660.asm); what becomes of a name, a date or a mode is in
[host/irixfile.asm](../host/irixfile.asm), and menus, dialogs and other programs' requests go
through [host/control.asm](../host/control.asm). Each module's header has its rules in full.

## Status

All five work on IRIX 5.3 (Power Series), 6.2 (Crimson) and 6.5.22 (Onyx), by hand and by script
([tools/drive.py](../tools/drive.py)). No other release has been run with them.

What isn't there: files of 2 GB and more through copies, shares and drops; record locks in shared
folders; TCP connections that the guest opens to B2R; and any sign in IRIX of files that are still
over the window with the button held.

## Decisions

All by Ty, 2026-12-15:

- No program of B2R's is ever stored on a guest's disk. A start-up script, a line in `/etc/fstab`
  and an address are fine.
- The link between B2R and the guest is B2R's own, separate from `--ether`, at an address that is
  invisible to the rest of the system and to any network.
- All of it is in `b2r.exe`. (A second process would have given a wall between the file server and
  the machine; every length and offset is checked instead, and tested with broken packets.)
- A drop from Windows always copies. A drop on the desktop's background goes to the logged-in user's
  Desktop directory.
- Permissions go by the user on each side ("Whose files").
- In time, every IRIX that B2R runs should have it.

## Setting a disk up

Once for each IRIX disk, `sh /CDROM/setup` as root, from a small CD that the window's menu puts in
([guide.md](guide.md#setting-a-disk-up)). What it puts on the disk
([tools/guest/setup](../tools/guest/setup)):

| File | What |
|---|---|
| `/etc/init.d/b2r`, and the link `/etc/rc2.d/S32b2r` | A start-up script that turns the Ethernet to B2R on ("Setting a guest up") and mounts `/host`. It runs a few commands at each start and is gone |
| `/etc/hosts` | `192.0.2.254 b2r` |
| `/etc/hosts.equiv` | `b2r`: accounts with a password let B2R in without it, all but root |
| `/etc/X0.hosts`, only where X lets no other machine in (6.5) | `192.0.2.254`: drops and drags need B2R as a client of IRIX's X server. If X runs during the set-up, it is told at once, with `xhost` |
| `/host`, and in `/etc/fstab` the line `192.0.2.254:/ /host nfs rw,noauto,hard,intr,vers=2,retry=0,actimeo=1 0 0` | Where the shared folders are in IRIX. If a disk has a `/host` of its own with something in it, `setup` says so and changes nothing |

IRIX's own address and network stay as they are. `sh /CDROM/setup remove` takes all of it out again,
unless something in IRIX still uses a folder in `/host`; running `setup` again does no harm.

Accounts without a password, which is how IRIX comes, need no line in `hosts.equiv`. Root never goes
by that file: if root has a password, the file `/.rhosts` needs the line `b2r`, which `setup` leaves
to whoever owns the machine.

**Older names.** A disk that was set up before 2026-12-28 has the project's name of that time in
these files, insane or, for two days, veduta: `/etc/init.d/insane`, and `insane` in `/etc/hosts` and
`/etc/hosts.equiv`. It works as it is, since B2R goes by the address. `setup`, run again, replaces
the old name by the new one, and `setup remove` takes out any of them. A line with the old name in
`/.rhosts` has to be changed by hand then.

## Whose files

- **In IRIX's own file systems** IRIX does the writing: for a copy as the user who is logged in on
  the screen, found by who owns the window manager (`ps`), or as the user that a script names; for a
  drop on the desktop by the desktop itself, so as that user too. What they can't read isn't copied,
  what they can't write to is refused, and what comes in belongs to them. Root may write anywhere,
  but B2R never uses root to write for another user. At IRIX's login screen nobody is logged in, and
  nothing is copied.
- **On Windows** files are read and written as the user who runs B2R. What that user may not do
  fails in IRIX with "Permission denied", for root too.
- **In a shared folder** IRIX shows every user as the owner of every file, so each can do whatever
  B2R can. Any account in IRIX, also those without a password, can read, change and delete what is
  in a folder that is shared to read and write, and `rm -rf /host/NAME` empties it on Windows, past
  the Recycle Bin. Only the folder itself can't be removed or renamed from IRIX.

## What becomes of a file

### Copied, dropped or on a CD

| | Into IRIX | Out of IRIX |
|---|---|---|
| Names | In ISO 8859-1, which is what IRIX has; a character outside it becomes `_`. For the Desktop, a space in the name of what was dropped is `_` too, because IRIX's desktop can't be told of a name with one | As in IRIX. What Windows doesn't allow in a name becomes `_`: `< > : " \ \| ? *`, a dot or a space at the end; a device's name gets a `_` in front (`aux.c` is `_aux.c`) |
| Two that come out the same | `~1`, `~2` before the last dot | The same, also for names that differ only in capitals (`Makefile`, `makefile~1`) |
| Dates | The file's last change. A date later than the guest's present moves back by as many years as the guest is behind the host, and is the guest's present at the latest ([ds1216.md](ds1216.md#the-year)): a file from 2026 would be 27 years in the future to a guest in 1999, and `make` would find its products out of date every time | The same date, not moved |
| Modes | 0644, or 0444 if Windows has it read-only; 0755 or 0555 if it looks like a program (`#!`, an ELF program or shared library, a MIPS ECOFF program). Folders 0755 | Read-only if its owner can't write it |
| Links | A link to a file is the file. A link to a folder is left out: it can lead in a circle | A second name of a file (a hard link) is a copy. Symbolic links are left out, but one that is asked for by itself is what it leads to |
| Left out, and counted | What can't be read; files of 2 GB and more | Devices, pipes, sockets; files of 2 GB and more (IRIX's `tar`); what the user can't read |
| Limits | A path of 99 bytes after some `/` in it and 155 before it, counted from the folder that is copied (`tar`'s archive); the room on the disk, looked at before anything is written | 98 bytes for a name (IRIX's `tar`) |

A file that is replaced keeps its owner and mode in IRIX, as with any program that writes to it, so
a read-only one can't be replaced by its user: `tar` says "cannot create", and the message shows it.

**Stopping** a copy leaves the files that are whole and takes away the one that isn't, in IRIX and
on Windows. If the connection breaks off instead, a copy into IRIX leaves that file as far as it
came: nobody is there any more to remove it. The message says that the connection broke.

**Dropped on IRIX's desktop** a file is as a copy makes it, but a space in its name stays a space,
and its date is the present, since the desktop makes new files (its own in a folder's window of
6.5.22).

**On a CD** made of a folder, too, but links to folders are left out as in a copy, everything
belongs to root, and the limits are the disc's: 2 GB less 1 MB in all (IRIX's reader keeps places on
the disc in a signed 32-bit number), 65,535 folders, about a million files, names of 253 bytes.

### In a shared folder

| | A Windows file in IRIX | What IRIX makes, on Windows |
|---|---|---|
| Names | The same, in ISO 8859-1. A name with a character that has none there is in UTF-8, all of it: IRIX shows it as odd letters, but it can be used | What Windows doesn't allow in a name (`< > : " \ \| ? *`, control characters, a dot or a space at the end, a device's name such as `nul`) is kept as characters of Unicode's private area, as WSL and Cygwin do. Explorer has no letters for them |
| Capitals | As they are | `makefile` beside `Makefile`: the second one's name has two more characters of the private area at its end |
| Dates | A date later than the guest's present moves back by what the guest's clock is behind Windows'; older ones stay ([ds1216.md](ds1216.md#the-year)) | What is written now has Windows' present. A date of the guest's last year moves forward by the same; older ones stay |
| Permissions | `rw-rw-rw-`, or `r--r--r--` if Windows has it read-only; with `x` if it looks like a program (`#!`, an ELF program or shared library, a MIPS ECOFF program). Folders `rwxrwxrwx`. In a folder that is shared read only nothing has a `w` | Only the owner's letters of a `chmod` count: `w` is Windows' read-only attribute, and an `x` that isn't what the file looks like is kept in an extended attribute of the file, `$LXMOD`, as WSL does. A `chown`, and a folder's `chmod`, are taken and forgotten |
| Links | A link to a file is that file. A link to a folder isn't shown: it can lead in a circle | Second names (`ln`) are Windows' hard links. Symbolic links are WSL's: Windows' programs see, copy and delete them, but can't follow them |
| Others | WSL's pipes, sockets and devices aren't shown | IRIX can't make pipes, sockets or devices there |

Because of the dates, what was written last on either side is also the newest in IRIX, and `make`
works across the two.

Hard links, symbolic links and the kept `x` need a file system that has them. On NTFS they all work.
Elsewhere IRIX is told that it can't be done, or the `x` is what the file looks like (from the code;
only NTFS has been tried). Renaming and removing go Windows' older way there
([test/sharetest.py](../test/sharetest.py) plays such a drive).

## Limits

### Limits of shared folders

- **Files of 2 GB and more** are in the listing, but to IRIX's programs they are "File too large".
  NFS version 2 has 32 bits for a size, and 2 GB less one byte is as far as IRIX's client goes in a
  file (6.5.5; INFERRED for 5.3 and 6.2).
- **Record locks:** `fcntl` and `lockf` answer "No locks available" at once (CONFIRMED on 6.2, where
  the same program gets its lock on IRIX's own disk). For a lock there IRIX needs its lock manager,
  `lockd`, which is in the NFS product (`nfs.sw.nfs`, catalogue).
- **A file that IRIX is reading or writing** can't be replaced by a Windows program in that moment,
  up to 60 ms after the last read or write. It can be deleted, renamed and written.
- **A file that a Windows program has open** may be one that nobody else can write, rename or delete
  meanwhile, as that program wants it, and Windows renames no folder while anything in it is open.
  B2R waits up to a third of a second for that to end; then IRIX says "Permission denied".
- **A text file with a space in its name** doesn't open by a double click on 6.2's desktop. It is
  the same on IRIX's own disk: the desktop's rule (`/usr/lib/filetype/default/sgidefault.ftr`) gives
  the editor the name without quotes, so that starts with an empty file of another name.
- **`mv` from one shared folder to another** is immediate if both are on one drive. Between two
  drives it says "I/O error" and changes nothing: IRIX's `mv` copies and deletes only when the
  kernel answers that the two are on different disks (6.5.5), and NFS
  version 2 has no answer that IRIX's client takes for that (6.5.5's `nfs_errmap`). `cp` and then
  `rm` do it, and so does the desktop. CONFIRMED on 5.3 between a shared folder and one of B2R's for
  dropped files, which to IRIX is the same case; two real drives haven't been tried. `ln` between
  two shared folders says "I/O error" too, also on one drive.
- **Free room:** `df /host` shows the least that any of the folders' drives has, since IRIX asks
  once for all of them.
- **A program that is removed while it runs** leaves a `.nfsXXXX` file until it ends. That is IRIX's
  own way with NFS.
- **IRIX's log** (`/var/adm/SYSLOG`) gets the line `fam: connect: Invalid argument` every minute or
  two while the desktop watches something in `/host` (seen on 6.2, 2026-12-15). `fam`, which watches
  files for the desktop, looks for a `fam` on the machine that they are on (6.5.5), and B2R has
  none. It does no harm: `fam` looks at the files itself then.
- **Files that are only online** (OneDrive's) are fetched by Windows when IRIX reads them, and every
  shared folder waits for that (from the code; not tried).

### Limits of drops

- **Many files come in portions** on 5.3 and 6.2: of 150 to 390 for a folder's window and 470 to 670
  elsewhere if their names have up to 40 letters, of fewer if they are longer ("Portions"). On 6.5 a
  portion is 7,000. A question of IRIX's, and its "Cancel", are about one portion. After a "Cancel"
  in a question or in the progress window no more portions come; those that were done stay.
- **Big folders are slow in IRIX's desktop,** and slower with every icon that the window shows,
  since the desktop goes through all of them for each new file ("Speed"). Dropped on a folder's icon
  instead of into its window, 3,000 files are there in a tenth of the time, or less.
- **What B2R sees of an icon.** Whether there is one that takes files, it can tell only by the
  icon's colour, which IRIX's desktop changes while something is dragged over it ("Is there an
  icon?"). It can't if nothing of the icon's picture is in sight, only its name; or if the picture
  doesn't use that colour; or if a thing that moves by itself covers as much of the screen's width
  as the icon does, up to 30 pixels above or below the place. On the background the files go to the
  Desktop folder then. In a folder's window it matters only for several portions: those after the
  first go into the window's folder.
- **A window that is closed,** or shows another folder by then, gets no more portions: the rest goes
  to the Desktop folder. One that is moved, or minimized, gets all of them.
- **The mouse.** While a button is held in IRIX, no drop begins; one that waits longer than a minute
  for that goes to the Desktop folder. Drops wait for each other until each has been taken, and then
  the desktop copies for all of them at once.
- **A desktop that doesn't answer** costs a drop 9 s before the files go to the Desktop folder, or
  18 s if there are several portions for a folder's window.
- **The desktop's own crash.** IRIX's desktop ends, with all its windows and the background's icons,
  if a button is pressed on an icon while so many are selected that their paths have more than
  10,000 bytes: 250 to 400 files in the home folder. B2R's portions stay under that. "Select All" in
  a large folder doesn't, whoever filled it ("Portions"). That is 5.3's and 6.2's; whether 6.5's has
  the same fault isn't known.
- **`/host/.dropN`.** Each drop leaves a folder of that name, with what IRIX hasn't taken out of it,
  until B2R ends, because a program may have a file of it open. `ls -a /host` shows those that have
  something in them. Nothing in them takes room.

### Limits of drags out

- **The pointer has to be Windows' own,** as it is by default
  ([input.md](input.md#host-mode-the-hosts-cursor)). With `--raw-mouse`, while a program in IRIX
  hides its pointer, or while B2R doesn't find it, nothing can go out.
- **An edge needs something behind it.** Where the window's edge is the edge of Windows' screen, or
  beyond it, the mouse can't get out: another edge, or a window that stands elsewhere.
- **A program in Windows gets copies** in `%TEMP%\b2r\out-...`, so what it saves in them doesn't go
  back to IRIX. They stay for a day: the first drag out after that deletes them. After a drop in a
  folder they are deleted as soon as Explorer has them.
- **Explorer's paths** have 260 characters at most. Files deeper down in a folder than that are
  copied out of IRIX, but Explorer doesn't put them in their place: it says "Destination Path Too
  Long" (tried with Windows' own copying code, 2026-12-16). "Copy files", "Out of IRIX..." copies
  them.
- **A symbolic link** by itself is what it leads to; among several icons it is left out, as from a
  folder ("What becomes of a file").
- **One at a time.** While the files of a drag are still being copied, no other one goes out.
- **If IRIX's drag doesn't end** within 3 s of being told to, its button stays down in IRIX until
  the next click in the window, and the icons are dropped where that click is. The log says so.

## The link

B2R itself is a second machine on the emulated Ethernet: it answers ARP and ping, opens TCP
connections to the guest, and takes the guest's questions by UDP. It is all in
[host/link.asm](../host/link.asm), behind the LANCE ([sys/lance.asm](../sys/lance.asm),
[ioboard.md](ioboard.md#ethernet-the-lance)) or, on the Onyx, the EPC's Ethernet
([sys/epcnet.asm](../sys/epcnet.asm), [ip19.md](ip19.md#the-ethernet)). No adapter, driver, socket
or setting of Windows has a part in it. It is there in every run of every machine, with and without
`--ether`, and does nothing until the guest or a copy speaks to it.

### Addresses

| | |
|---|---|
| B2R | `192.0.2.254`, station address `02:00:00:42:32:52` (no maker's: the bit for "locally administered" is set) |
| The guest | Whatever it writes from. IRIX without a network is `192.0.2.1` |
| The network | `192.0.2.0/24`, which is set aside for examples in documents (TEST-NET-1, RFC 5737) and that no real machine has an address of |

**Nothing of it gets out, and nothing of the LAN's gets in.** With `--ether` the guest's wire also
leads to the host's LAN. `link_tx` sees every frame that the guest sends first, and keeps what has
an address of `192.0.2.0/24` in it, as the one it is for or the one it comes from, and anything for
B2R's station address, whether B2R answers it or nobody does. So a guest without an address of its
own can't be heard on the LAN at all, not even when it calls everyone. The one exception is a
question for a DHCP server (UDP port 67), so that such a guest can still ask for an address; SGI's
client sends its own from `0.0.0.0` (6.5.5). A frame that comes
from the LAN with such an address in it, as the sender's or as what is asked for, is dropped
(`link_alien`).

### Setting a guest up

IRIX comes with its Ethernet off until `chkconfig network` is on and the machine has an address of
its own. [tools/guest/b2r.rc](../tools/guest/b2r.rc), which `setup` installs as `/etc/init.d/b2r`,
does what is missing at each start:

- **No network** (`192.0.2.1`, or none): `ifconfig et0 inet IRIS netmask 0xffffff00 up`. B2R is then
  on the same network as the guest.
- **A network of its own:** `route add net 192.0.2.0 ITS-ADDRESS 0`, a route with the metric 0,
  which in IRIX means "on this Ethernet itself". The interface's own settings aren't touched. It has
  to be a route to a network: with such a route to a single host, 6.5's ARP never asks for the
  station (6.5.5's `arp_rtrequest`), and all that is sent
  there fails with "No route to host". (CONFIRMED on the Onyx.) A 6.5 disk that was set up before
  2026-12-20 has the older script, with a route to B2R alone, and needs `setup` again and a restart
  of IRIX.

It runs as `S32b2r`, after IRIX's `S30network` and 6.2's DHCP client (`S31proclaim`).

Why not a second address for the interface (`ifconfig et0 alias`): IRIX 5.3's `ifconfig` as
installed doesn't know the word, and 6.2's leaves no route to the second network (CONFIRMED, runs of
2026-12-15).

A guest with an address and a default route of its own answers B2R even without the set-up, since
the link goes by a packet's address and not by the station it is sent to (CONFIRMED on 6.2,
2026-12-16), but only its accounts without a password let B2R in then.

### Connections and questions

The LANCE, or the EPC, gives `link_tx` each frame it transmits, and calls `link_tick` at every tick
of the devices with the guest's station address. What B2R says goes into a queue of 128 frames,
which the receiver takes from before it takes the LAN's (`link_rx_peek`, `link_rx_pop`). A frame
waits there until the guest has a buffer for it, as the LAN's do.

A host thread uses a connection through six functions, which only exchange counts and bytes with the
link, so neither waits for the other:

| | |
|---|---|
| `link_open(port)` | A connection to the guest's port, asked for. 0: all eight are in use |
| `link_put(c, bytes, n)` | Gives bytes to send: how many there was room for |
| `link_shut(c)` | Nothing more will be sent |
| `link_get(c, room, n)` | What has come; 0 with `.eof` set: that was all |
| `link_wait(c, news, ms)` | Waits until something has happened since `news` was read |
| `link_close(c)` | Done with it, ended or not |

The other side runs where the devices do, under the device lock and on the guest's clock
([timing.md](timing.md)), so a guest that is stopped or slow doesn't run into time limits that count
the host's time.

**TCP** is what one side that asks needs (RFC 793, with RFC 1122's corrections): the three-way
handshake, one stream each way with a ring of 1 MB out and 256 KB in, the guest's window and MSS
honoured, retransmission after a time limit (1 s at first, doubled up to 8 s, ten times) or after
three repeated acknowledgements, probes of a closed window, delayed acknowledgements (every second
full segment, a pushed one, or 5 ms), the ports 512 to 1023 in turn. There is no congestion control:
the only wire is a queue in memory that loses nothing. A segment that comes out of order is dropped
and asked for again. A piece that is shorter than a segment waits while others are on the way
(Nagle's rule), unless the connection's user has set `tc_t.prompt`. The one to IRIX's X server does:
its questions are short, and IRIX takes up to 200 ms to say that it has got one (INFERRED from the
code and from how long drops took before and after, 2026-12-16).

**UDP** is for servers of B2R's that IRIX asks: one datagram is the question, one the answer. A host
thread gets the questions in their order:

| | |
|---|---|
| `link_udp(ms)` | The next question, or none after so many ms. B2R keeps 32 |
| `link_answer()` | That one's answer is ready, or it gets none |
| `link_wake()` | `link_udp` returns, if it is waiting |
| `link_pending()` | For the CPUs: is the server at a question that came no more than 2 ms ago? |

IRIX sends 8 KB of a file in one datagram, so in six IP fragments. They are put together in any
order, and answers go out in fragments too. The RPC number in a question (its first word) says
whether it was asked before: if it is still being worked on, the second one is dropped; if it was
answered within the last minute, the same answer goes out again, and the server never sees it. So
nothing is done twice. Answers say that they have no checksum, as RFC 768 allows: nothing on this
wire can change them, and the guest is spared the work. Any other port gets "port unreachable".

The answer to a question is there in some 20 µs of host time. While one is waited for, an idle CPU
of the guest doesn't nap, which would take 500 µs, and its clock isn't moved on
([timing.md](timing.md)). With the CPUs on threads the CPU that asks wakes the system thread, whose
passes then follow each other 3 µs apart until the answer is out (`mt_work`;
[cpu-threads.md](cpu-threads.md)).

Every length, offset and checksum of a frame is the guest's word and is checked before it is used.
The guest can't make the link read or write outside a frame or a ring, or keep it busy: what is
wrong is dropped.

## Copies

A copy is what one would type at another machine:

```
tar cf - files | rsh iris -l user "cd folder && tar xf -"
```

**The remote shell.** B2R opens a connection to IRIX's port 514 from a port between 512 and 1023, as
`rshd` wants, and sends an empty string, two user names (the same one twice, which is what
`hosts.equiv` goes by) and a command. `rshd` logs that user in and runs the command in their shell
(6.5.5). IRIX starts it by itself: `inetd` has it on as installed
on 5.3, 6.2, 6.5 and 4.0.5 ("What IRIX has").

**The commands** are short scripts for `/bin/sh` (`s_in`, `s_out`, `s_who`, `s_list`, `s_icons`,
`s_rm` in [host/copy.asm](../host/copy.asm)), and they use only what every IRIX has: `sh`, `tar`,
`df`, `du`, `ls`, `ps`, `awk`. No name of a file is ever part of a command: the script reads the
names, a line each, from the stream, so there is nothing in a name that a shell could take for
something else. For a copy into IRIX the stream goes on with the archive, which the same script
hands to `tar`.

**Into IRIX:** who is logged in is asked first (by the first account that lets B2R in: `lp`,
`guest`, `root`), then the script says where the folder is, how much room there is, and which of the
names are there. Then B2R goes through the files twice, once to count them and once to send them,
making the archive as it goes. On 5.3 and 6.2 the desktop is told of what lands on the Desktop, with
SGI's own `telldesktop "getfile PATH"`. 6.5's background shows what is in that folder by itself; its
`telldesktop` has no `getfile`, and waits without end while nobody is logged in (live on 6.5.22), so
it is asked only where there is a `/usr/lib/desktop/desktopManager`.

**Out of IRIX:** the archive comes as it is made and is written to Windows as it comes. What it says
is IRIX's word and isn't trusted: a path never leads out of the chosen folder, whatever it is,
nothing is written through a link, and sizes, sums and types are checked.

**Complaints** of IRIX's programs go to the person as they are ("IRIX says: tar: ..."). `tar`'s exit
status doesn't show a file that it couldn't create, so any complaint makes the copy "not
everything".

**Threads.** Copies run on a thread of their own, one after another. The menu, the dialogs, what is
dropped and other programs' requests are the control thread's
([host/control.asm](../host/control.asm)), so neither the display nor the machine waits for a dialog
or a disk. Windows sends a drop as `WM_DROPFILES`, its older way: the source always takes it for a
copy, and the window's thread has no part in the drag. If the drag onto IRIX's desktop finds nobody
who takes the files, its thread asks for the copy. Files that are dragged out of the window are
copied while the window's thread waits for them, with its windows served ("When the files are
copied").

## Shared folders

B2R shares a folder as a file server on the network would, by NFS, whose client every IRIX from 5.0
on has in its kernel.

**The mount.** IRIX mounts `192.0.2.254:/`, once for all shared folders. `mount` asks B2R's
portmapper (port 111) and its mount server, and the kernel then sends its questions to port 2049:
NFS version 2 over UDP (RFC 1094), with 8 KB for each read or write. The options of the line in
`/etc/fstab`:

| Option | Why |
|---|---|
| `noauto` | IRIX's own start-up leaves the line to B2R's script, which first turns on the Ethernet |
| `hard`, `intr` | A program waits for B2R's answer, however long, and can be interrupted |
| `vers=2` | No question for version 3 first. 5.3's `mount` doesn't know the word and goes on without a message |
| `retry=0` | `mount` tries once and not 10,000 times, so a start never hangs on it |
| `actimeo=1` | IRIX asks again after a second what a file is; by itself it waits 3 to 60 |

**The server** is one thread that answers one question after another. IRIX asks one at a time
anyway, since neither release starts a `biod`. So what counts is how long one answer takes: some 20
µs for 8 KB that Windows has in memory. While a question waits, the guest's idle processors don't
nap ([timing.md](timing.md)).

**A question that is asked again,** because its answer was late, gets the same answer again without
the server, so nothing is removed or renamed twice.

**Handles.** NFS names a file by a handle that it was given before. B2R keeps, for each file that
IRIX has seen, which folder it is in and what it is called, 64 bytes each and up to 8 million in a
run. It asks Windows anew each time what the file is. A handle from an earlier run of B2R is stale,
and IRIX then looks the file up again.

**Each Windows drive is a disk of its own to IRIX.** `/host` is one mount, but B2R gives what is on
one drive another file system number (NFS's `fsid`) than `/host` itself and than what is on another
drive, and IRIX's client makes a device number of each (`make_local_fsid`, 5.3's kernel 0x80106978,
6.2's 0x80162f44). The desktop goes by that: what is dragged within a drive it renames, and what is
dragged to another one it copies and then removes, as Windows could do it. So `find /host -mount`
doesn't look into the shared folders, and `df /host/NAME` has the path where it has a disk's name
otherwise (CONFIRMED on 5.3, 2026-12-15).

**What is dropped on the window** is in `/host` too, for the desktop to take it from: each drop has
a folder `/host/.dropN`, whatever it holds is read from Windows, and what IRIX removes there is gone
only for IRIX ("Drops"). `ls -a /host` lists those that still have something in them. They go when
B2R ends.

**Files stay open** for 60 ms after their last use, which saves the opening for every 8 KB. No
longer, because Windows lets no program put a new file in the place of an open one, and that is how
many editors save.

**Looking ahead.** The first time that a new file is opened to be read, Windows takes 2 to 5 ms for
it, whatever its size (INFERRED: the virus scanner looks at it first; measured on the development
machine, 2026-12-15). To say whether a file is a program it has to be opened, so `ls -l` in a folder
of new files went by at 300 a second. But Windows opens several at once. So while openings are slow,
eight threads open the next 64 files of the folder that IRIX is going through, and close them again.

**What the guest can do.** Every length, name and handle in a question is the guest's word and is
checked before it is used. No name leads out of a shared folder: `..` stops at `/host`, and IRIX
can't make a link that Windows would follow. Links of Windows' own to files lead where they lead
("What a file is on the other side").

**What IRIX writes** is with Windows when the write returns, in Windows' cache, as with any program
here. It isn't flushed to the disk each time.

## Drops

B2R drops files as any program on another machine could that shows its windows on IRIX's screen: it
opens a connection to IRIX's X server, over the link, and makes a Motif drag at that place. What
happens on each kind of place is in [guide.md](guide.md#dropping-files-on-the-window).

**The files.** The desktop is only told where files are, so they have to be in IRIX already. They
are, in `/host/.dropN`, a folder that B2R's file server makes for the drop, and their bytes are read
from Windows when the desktop copies them. It is a file system of its own to IRIX (NFS's `fsid`), so
the desktop, which was told to move the files, copies them and then removes the originals; the
server takes them out of that folder, and Windows hears nothing of it.

**The drag** is the one of Motif 1.2, of its dynamic kind: the window under the pointer is asked
what it takes. B2R sends the messages of a whole drag at once, as if a person had come in, moved to
the place and let go ("On the wire"). Then the desktop asks for the files' names, which it calls
`_SGI_ICON`, and says at the end whether it has taken them.

**Move or copy.** IRIX's desktop, a folder's window or the background, is offered to *move* the
files, though they stay on Windows: with a copy, a program's icon starts the program without the
file (CONFIRMED with IDA, `IconPanel::defaultDropCommand`, 6.2 0x0d52cff8, and live). Everything
else is offered a copy. The Icon Catalog (class `iconbook`) is offered nothing: 5.3's would only
remember where the files were.

**Who doesn't take them.** A program that takes drags has the property `_MOTIF_DRAG_RECEIVER_INFO`
on its windows. If no window at that place has it, the files go to the Desktop folder at once. So do
they if the window says that it takes nothing at that place, and if it is the Icon Catalog.

5.3's background had the property in 4 of some 20 sessions, and without it answers no message (live,
2026-12-16). 5.3's `libXm` gives a window the property, and the routine that the messages go to,
from a timer, for all windows of a program together; it passes over a window that isn't there yet,
and forgets it (CONFIRMED with IDA: `_XmIEndUpdate`, 0x0e2891fc, its test at 0x0e289308). At a login
that happens to the background, or not, by which comes first. Drags from the desktop's own windows
reach it all the same, because they stay inside the program. Nothing was found that makes up for it
from outside: all that takes drags on the background is set up once, at the login. 6.2's background
has had the property every time.

**Where the icons stand.** With each name goes a place, as the desktop's own drags have it: `ViewX`
and `ViewY`, from the pointer. B2R gives the desktop rows and columns, as many columns as the window
has room for beside the place, and the desktop moves each icon to its own grid of 52 by 42 pixels.
Without places it puts all on one spot and looks for a free one for each, 25 pixels further at a
time, past every icon that is there: 6.2 took more than five minutes for 1,200 files (CONFIRMED
live, and with IDA, `IconLayout::setObjectXY`, 6.2 0x0d521ad0, 5.3 0x0d5882f4).

### Is there an icon?

This is about 5.3's and 6.2's background, and about several portions at once on any release.

The background says of every place that it takes files. But on a place without an icon, or on one
that has no use for files, it only makes icons that stand for `/host/.dropN/...`: 5.3 whatever it is
offered, 6.2 if it is to move (`AdvPanel::defaultDropCommand`, 5.3 0x0d593b30, 6.2 0x0d52c588).
Files that are dropped there belong in the Desktop folder (Decision, Ty, 2026-12-15).

So before a drop on the background B2R looks at it. While a drag is over an icon that takes what is
dragged, the desktop paints the icon blue, whatever colour it had (state 0x20 in
`IconView::setDragLocated`, 6.2 0x0d52a730). B2R moves its drag five times, between a corner that is
far away and the place, and has the X server send a picture of the place each time: 60 rows, up to
640 pixels to both sides. If a part of it has one look whenever the drag is there and another
whenever it isn't, there is an icon, and the files are dropped on it. A clock beside it, or a demo
that runs there, doesn't change in step with the drag.

### Portions

Two faults of IRIX's desktop limit how many files it can be given at a time:

- **It can hang.** For every file it asks `fam`, the program that watches files, to watch it, and
  `fam` answers each time, with the file's path three times. The desktop doesn't read that until it
  has asked for all; when the sockets between the two are full in both directions, each waits for
  the other for ever. 3,000 files did it on 6.2's background and 10,000 in a folder's window.
  CONFIRMED on 6.2 with `icrash` and both programs' stacks, 2026-12-15, and in 6.5.5. So a portion
  has no more files than the desktop can ask `fam` for without waiting: half of what the sockets
  hold, 57,344 bytes, at the length of the longest name and 80 bytes for each file.
- **It can crash.** When a button is pressed on an icon, the desktop writes the paths and the types
  of all that are selected into buffers of 10,000 bytes on its stack, without a check
  (`SelectionList::setEnvVariables`, 6.2 0x0d527dc4, 5.3 0x0d58eeb0). In a folder's window, what was
  dropped last is selected. CONFIRMED live on 6.2 with the core file, 2026-12-16, also without b2r:
  591 files that IRIX's `cp` had put there, "Select All", and one press. 5.3 has the same code. So a
  portion for a folder's window has at most 9,000 bytes of paths.

6.5.22's desktop has neither fault: 7,000 files went into a folder's window in one portion, and then
clicks on icons did no harm while they were all selected (CONFIRMED live, 2026-12-17). So there a
portion has as many as were tried, 7,000. Small ones would also look wrong there: that desktop's
window scrolls down to the last icon of a portion when it shows them, sometime after B2R has dropped
the next one, and the places of the next icons count from there
(`ImdIconPanel::scrollToLastSelectedView`, 0x0d55e6b0 in `libimdIconPanel.so`; seen as a gap of as
many rows as there were before it). Past 7,000 files that still happens.

B2R drops the next portion when IRIX has begun to take the files of the last one out of
`/host/.dropN`. If it takes none, it has a question for the person, or they have stopped it; then
B2R waits up to ten minutes, and drops no more if that was it.

**All portions go to the same place,** though what is under the pointer changes: the first folder
that arrives gets its icon there, and would get the next portions, and a list is sorted every time.
So before a folder's window gets several portions, B2R looks at it as at the background ("Is there
an icon?"). If there is an icon that takes files, all portions go there. If not, all go to the
window's top left corner, where no icon can be, with the places of their icons moved by as much
(CONFIRMED with IDA in both, and live).

### 6.5's desktop

6.5's desktop is another program, `fm`, with libraries of its own. The messages of a drag, the table
of targets and the records are the same. This is different on 6.5.22 (CONFIRMED with IDA in its
`libimdIconPanel.so`, and live, 2026-12-17):

- **The background shows `~/Desktop`,** so it takes files anywhere. But what it is offered to move
  there it doesn't move: it makes symbolic links to it, which would lead to `/host/.dropN`. So it is
  offered a *copy*. Then it copies the files, and asks "... exists. Overwrite it?" where it has to.
  A program's icon gets the files with a copy, too (`ImdFileIconTarget::handleReceive` 0x0d547c20).
- **More than one portion,** so more than 7,000 files, can't go there like that. B2R sees by the
  files that a move takes out of `/host/.dropN` when the next portion can follow, and a copy takes
  none. So it looks for an icon first, as on the older backgrounds. If there is none, all files are
  copied to `~/Desktop` by the remote shell, which is the same folder.
- **The background's window has no name and no class.** Its program has another window on the same
  screen, one pixel large and never seen, with the class `FmBackground`. B2R knows the background by
  that one: the numbers of all windows of a program have the same high bits.
- **Which icon takes the files** goes by their types. `fm` asks the drag for those when it comes in
  (`dropSiteEnter` 0x0d5466a0), and looks for the icon under the pointer only at the next motion
  (`dragMotion` 0x0d546360). Until then the icon that took the last drag counts, wherever it is: it
  would get these files. So B2R sends a second `DRAG_MOTION` to the same place.
- **The Icon Catalog** is a program of its own there, `iconcatalog`, of the class `IconCatalog`. It
  is offered nothing, as on the older releases.

### One drag at a time

Motif counts on there being one pointer, and so one drag. A program that gets drag messages takes
all that have come together, whichever of its windows they are for, and doesn't look who sent them;
which drag one belongs to it knows only by the time in it; and as long as a drag of its own is going
on, it throws them away (CONFIRMED with IDA: 5.3's `libXm` 0x0e3ae864, 0x0e3ae5b8, 0x0e3ae428, 6.2's
0x0e262a50). So, on 6.2 on 2026-12-16, of two drops made at the same moment one went into the
other's folder, and a drop of 4,000 files stopped when an icon was dragged with the mouse in IRIX.

B2R's drops therefore take turns for the drag itself, some milliseconds each, and every drag gets a
time of its own: what the X server's clock says, or 5 ms more than the last one's. A drop waits
while a button of IRIX's mouse is down, until it has been up for a quarter of a second. And a drag
that isn't answered within 3 s begins again: three times for the first portion, ten times for the
later ones, since the desktop may be busy with those before.

### On the wire

CONFIRMED with IDA in 5.3's `libXm` (`_XmICCCallbackToICCEvent` 0x0e27537c, and the functions around
it), and live on 5.3 and 6.2.

A message is an X `ClientMessage` of the type `_MOTIF_DRAG_AND_DROP_MESSAGE`, format 8, sent with
`SendEvent` to the window that has `_MOTIF_DRAG_RECEIVER_INFO`, or to the one that this names
instead:

| Bytes | What |
|---|---|
| 0 | What it is: `TOP_LEVEL_ENTER` 0, `TOP_LEVEL_LEAVE` 1, `DRAG_MOTION` 2, `DROP_SITE_ENTER` 3, `DROP_SITE_LEAVE` 4, `DROP_START` 5, `OPERATION_CHANGED` 8; with 0x80 in the window's answers |
| 1 | `B` or `l`: the byte order of the rest |
| 2-3 | The operation, bits 3:0 (1 move, 2 copy, 4 link); what the place takes, 7:4 (1 nothing, 2 not this, 3 yes); all operations there can be, 11:8 |
| 4-7 | The time. An answer has that of the message it answers |
| 8-11 | `TOP_LEVEL_ENTER` and `_LEAVE`: the window that the drag comes from. `DRAG_MOTION` and `DROP_START`: x and y on the screen |
| 12-15 | `TOP_LEVEL_ENTER` and `DROP_START`: the selection, an atom |
| 16-19 | `DROP_START`: the window that the drag comes from |

One of B2R's drags, with the time t:

1. `TOP_LEVEL_ENTER` and `DRAG_MOTION`, time t. The window may answer first with a
   `DROP_SITE_LEAVE`, then with `DROP_SITE_ENTER` or `DRAG_MOTION`, and what it takes. If it has
   asked for the files' types meanwhile, as 6.5's desktop does, a second `DRAG_MOTION` follows, time
   t + 1.
2. `TOP_LEVEL_LEAVE` and `DROP_START`, time t + 4. Motif sends the first before a drop, too (5.3
   0x0e2746f8); without it the folder under the pointer stays blue.
3. The desktop asks for the selection with the target `MULTIPLE`, for `_SGI_ICON`, and then for
   `XmTRANSFER_SUCCESS` or `XmTRANSFER_FAILURE`, which is how it says what came of it. It says
   `SUCCESS` when all files are there, and also when it has a question for the person.

A drag that only looks has five `DRAG_MOTION`s, times t to t + 4, each sent when the one before has
been answered and the picture is there, and ends with the `TOP_LEVEL_LEAVE`.

What the drag has to offer is a number in the property `_MOTIF_DRAG_INITIATOR_INFO` on B2R's own
window, which is never shown: that of a list of atoms in a table that all programs on the display
share. The table is the property `_MOTIF_DRAG_TARGETS` of the window that the root's
`_MOTIF_DRAG_WINDOW` names. The desktop has put the list with `_SGI_ICON` alone there on both
releases; if it is missing, B2R adds it.

`_SGI_ICON`'s value is a record for each file, with a 0 after it:

```
Category:File Name:/host/.drop3/notes.txt ViewX:-12 ViewY:69
```

A value ends at white space. One that starts with `"` ends at the next single `"`, and `""` in it is
one `"` (`extractField`, 5.3 0x0d57cc14). The desktop's own records have more fields (`Type`,
`Host`); without `Host` the file is taken for a local one, and one that doesn't exist is passed over
without a word. While a drag is over a panel the desktop also asks what kinds of files are coming:
the selection `_SGI_ICON_DRAG`, target `_SGI_ICON_TYPE`, words of the form `File:TYPE`. B2R says
`File:File`, with which only programs that take any file are lit. 6.5's desktop asks the drag's own
selection for that, `_SGI_FILETYPE` and `_SGI_ICON_TYPE` together (`MULTIPLE`); B2R has the second.

### Threads and time limits of a drop

Every drop runs on a thread of its own, with a connection of its own to the X server, until the
desktop has taken the last portion. The control thread starts it
([host/control.asm](../host/control.asm)) and has no further part in it. Windows' part is
`WM_DROPFILES`: it brings the paths and the place, and Explorer takes it for a copy.

| Waiting for | At most |
|---|---|
| The X server, until it is known which window gets the files | 5 s |
| The window's answer to a drag | 3 s, then again ("One drag at a time") |
| The desktop's question for the files, once they are dropped | 5 s |
| The end of a copy | No limit, as long as the window is there (looked at every 10 s) |
| A question of IRIX's, before the next portion | 10 min |
| A button of IRIX's mouse, when somebody drags something there | 1 min |

If the connection breaks or the window goes away after the desktop has asked for the files, B2R
doesn't copy them again, since they may be there: the log says "not all of what was dropped may be
in IRIX".

## Drags out

To the person a drag out of the window is one movement with one button held. B2R makes two drags of
it: IRIX's own goes as far as the window's edge, and a drag of Windows' goes on from there with the
same files. When they are dropped, B2R copies them out of IRIX ("Copies"), and Windows gets the
copies.

### Pushing on past the edge

While the window has the mouse, Windows' cursor is kept inside it, and the guest's pointer is where
the cursor is. The cursor can't go past the edge, but the mouse's motion is still counted. If it
comes to 64 counts in the direction of an edge at which the cursor is, with a button held, and no
other display of B2R's is on that side, the window tells the module (`g_scr_out`), and again after
as many. Only IRIX knows whether files are dragged then, or text is being selected, or a picture
drawn. So B2R asks, on a thread of its own, and the cursor is let out at one of the next pushes if
the answer is yes. If not, nothing has happened.

The cursor is then out, and the window hasn't the mouse any more; but in IRIX the button stays down
and the pointer at the edge, so that IRIX's drag waits there. It ends in one of three ways:

1. The cursor comes back into the window, 8 pixels from its edge at least: the window has the mouse
   again, and the button is as the person holds it (`scr_return`).
2. The files are dropped in Windows, or given up. B2R types Escape in IRIX, which cancels a drag,
   and lets the button go there when X says that there is no drag any more (`scr_let_go`). The other
   way about, the icons would be dropped at the edge, and the desktop would put them there.
3. The drag doesn't end. Then the button stays down (`scr_keep`), until the next click in the
   window.

### What is dragged

While icons are dragged, the desktop has an X selection, `_SGI_ICON_DRAG`, and answers for it
(`IconPanel::convertProc`, 5.3 0x0d594e70, 6.2 0x0d52d77c). B2R asks with the target `_SAVE`: that
is what the desktop itself uses to write icons into a file, and it has no other effect. The value is
a record for each icon, as with a drop ("On the wire"):

```
Category:File Name:/usr/people/guest/notes.txt ...
```

The target `_SGI_ICON` has the same, but is meant for the program on which the icons were dropped:
the desktop takes whoever asks for it for that one, and ends the picture of the drag (the event
`AppEvent::initiateDropName`, 5.3 0x0d594bb8, 6.2 0x0d52d4e0). CONFIRMED with IDA in both releases.

**6.5's desktop** has no `_SGI_ICON_DRAG`, and refuses `_SAVE`. There B2R asks for the selection
that Motif itself has for a drag. Motif gives each drag an atom, and keeps a table of them for all
programs on the display: the property `_MOTIF_DRAG_ATOMS` of the window that the root's
`_MOTIF_DRAG_WINDOW` names. After 8 bytes (the byte order, a version, how many there are, how long
it is) it has pairs of 32 bits: an atom, and the time when its drag began, or 0 if it is over. The
one with the latest time, asked for `_SGI_ICON`, answers with the same records, and nothing else
happens there: the drag goes on, with its picture. Because the older desktops take that question for
a drop, B2R asks it only where the X server knows the atom `_SGI_FILEICON`, which only 6.5's desktop
makes (CONFIRMED live on 6.5.22, 2026-12-17).

Only records with `Category:File` and without `Host` are files of this machine. 6.5's desktop says
`Host` of its own machine's files, too. But it makes an atom of its machine's name, for drags that
stay there (`_SGI_ICON_HOST_IRIS`), so B2R asks the X server whether there is one for that name
(CONFIRMED live on 6.5.22, 2026-12-17). A value is in quotes if it has white space in it, and every
`"` that belongs to it is there twice, in quotes or not (5.3 `writeField` 0x0d56d90c, 6.2
0x0d509cf4; CONFIRMED with IDA). So a value is in quotes if it starts with an odd number of them.

### Is there a drag?

That the selection has an owner isn't enough. If a drag is cancelled where no window is under the
pointer at all, 6.2's Motif gives the mouse and the keyboard back but never ends the drag, and the
selection stays for good (`libXm` 0x0e2648b8, its test at 0x0e264b00; CONFIRMED with IDA).

Motif has the keyboard for as long as it drags (5.3 0x0e2731a8, 6.2 0x0e267ad0). So B2R asks the X
server for the keyboard, too, for a window of its own that is never shown. It never gets it: the
answer is that another program has it, or that the window can't be seen. An owner and a keyboard
that is taken are a drag; on 6.5, a time in Motif's table and a keyboard that is taken. This goes by
the server looking for the first reason before the second, as X11's sample server does. So do the
servers of all three releases (tried, 2026-12-16 and 2026-12-17): drags were found, and none while a
box was drawn round icons or text was selected.

### When the files are copied

Programs in Windows get files as paths (`CF_HDROP`), and may open them at once, so the files have to
be there when they are dropped. Before that nobody knows where they are going, and copying
everything that is only carried past could take long. Windows asks the source of a drag, many times
a second, whether it goes on (`IDropSource::QueryContinueDrag`). When the button is up over
something that takes files, B2R doesn't answer until it has copied them, and then says that they are
dropped. No other program waits for anything meanwhile, and B2R's windows are served. The files go
to where the button went up, however long it takes and wherever the mouse is by then (tried with
Windows' own loop, 2026-12-16: 10 s, with the mouse over other windows).

When the button goes up, B2R takes the mouse away from the drag (`ReleaseCapture`). As long as
Windows follows a drag with it, every click in a window of B2R's goes to the drag, and so none to
the progress window's "Cancel" or a message's "OK" (seen by hand, 2026-12-16). And the copier says
what came of a copy before it shows its message ([host/copy.asm](../host/copy.asm)'s `worker`), not
once the message is closed. So the drag is over while the message is read, and the files that did
come are dropped.

The files go to `%TEMP%\b2r\out-PROCESS-NUMBER`, a folder for each drag, in folders `1`, `2`, ...:
each has what one copy can take, which is files of one folder in IRIX, with at most 8 KB of names,
and no two whose names are the same in Windows. So every path is known before anything is copied,
and the programs that the files pass over can be told what is coming.

### The object that Windows gets

Explorer copies files that were dropped on it. It does so on a thread of its own, after the drop, if
the object that has the files allows it (`IDataObjectAsyncCapability`); otherwise B2R's window would
stand still until Explorer is done. Windows' own object for files (`SHCreateDataObject`) has the
interface but doesn't let its source switch it on. So B2R puts an object of its own around it, which
says yes and hands everything else on.

The last user's `Release` is the sign that Explorer is done, and the folder is deleted then. For a
program that took the files and has only their paths there is no such sign: if the drag's effect
says that they were taken, and nobody copied them on a thread of its own, the folder stays for a
day.

### Threads and time limits of a drag out

Windows' drag runs on the window's thread, in a loop of Windows' own that serves its messages. The
connection to IRIX's X server has a thread for each press of the button that comes to the edge. It
ends with the press. Neither waits for the other: they send each other messages.

| Waiting for | At most |
|---|---|
| An answer of IRIX's X server, or of its desktop | 3 s; then not again with that press |
| A drag in IRIX, after the mouse has pushed past the edge | 0.5 s, looked at every 50 ms; again after the next push |
| The end of IRIX's drag, after Escape | 3 s |
| Windows' message about a button that has gone up | 0.25 s |
| The copy | No limit; "Cancel" or Escape ends it |

## CDs

### A folder as a CD

The folder and everything under it are read once, when it is put in. What changes in it on Windows
afterwards shows when it is put in again. The image is ISO 9660 with Rock Ridge, in a file of
Windows' temporary folder that is deleted when the disc is out, and also when the emulator ends in
any way. The folder can be anywhere Windows can read, network paths included. Dates, links and
limits are in "What becomes of a file"; the rest:

| | On the CD |
|---|---|
| Names | As on Windows, long names and capitals included, in ISO 8859-1, which is what IRIX has. A character outside it becomes `_`. Names of one folder that come out the same are told apart by `~1`, `~2` before the last dot. |
| Owner | root, group 0 |
| Modes | Folders 0755. Files 0644, or 0444 if Windows has them read-only; 0755 or 0555 if they look like programs: a first line `#!`, an ELF program or shared library, a MIPS ECOFF program. |
| Left out | What can't be opened or read. The window says how many, with the first one's name; the log does too. |

Speed: 16,180 files in 1,410 folders, 356 MB, take 1.2 s with the files in Windows' cache
(2026-12-15). In IRIX, `mount_iso9660` looks a name up by reading its folder from the start, so a
single folder of thousands of files is slow to work in, as it would be on any CD.

### What IRIX does with the drive

How IRIX 5.3 and 6.2 treat the drive. CONFIRMED means here: seen in runs with the SCSI trace (`-S`)
on 2026-12-15, and in the programs with IDA where an address is given. 6.5.5 wasn't run.

#### Finding a disc

`mediad` (from IRIX 5.1; on as installed on both disks) makes an object for each CD-ROM drive in the
hardware inventory when it starts, and asks an empty drive every 3 seconds whether it has a disc:
Toshiba's C9h, whose answer it doesn't look at, then TEST UNIT READY (CONFIRMED: 40 in 120 guest
seconds on both; `has_media`, 5.3 0x0040a8a4, 6.2 0x0040a308; 6.5.5 the same). Once it has found a
disc it sends the drive nothing more (CONFIRMED on both; 6.2's `check_state` 0x0040a0f4). 6.5.5
looks again every 45 seconds.

Two things follow, for a drive that B2R fills and empties:

- The UNIT ATTENTION of a new disc goes to C9h, unseen. `mediad` learns of a new disc only if it has
  once found the drive empty in between. So when one disc replaces another, the new one waits until
  the guest has asked and been told that the drive is empty (`SDM_SEEN`), or for 5 seconds
  (`SWAP_MAX`) if the guest doesn't ask: the PROM, sash, the installer. The menu shows "Getting the
  next CD ready..." meanwhile.
- A disc that vanishes is never missed on 5.3 and 6.2: hence the advice above on a CD that IRIX
  didn't eject itself.

#### Mounting it

| | 5.3 | 6.2 |
|---|---|---|
| A folder, or another ISO 9660 disc | `/dev/scsi/sc0d4l0` on `/CDROM`, type iso9660 | `/dev/rdsk/dks0d4vol` on `/CDROM`, type iso9660 |
| SGI's CDs (EFS) | `/dev/dsk/dks0d4s7` on `/CDROM`, type efs | the same |

`mediad` locks the drive (PREVENT ALLOW MEDIUM REMOVAL), reads the start of the disc to find its
format, and mounts it. ISO 9660 goes through `mount_iso9660`, a user process that serves the disc to
the kernel as an NFS server; EFS is the kernel's own.

What `mount_iso9660` needs of an image is listed at the top of
[host/iso9660.asm](../host/iso9660.asm), with where it was seen. The one that isn't in any standard:
from 6.2 on, it writes itself a volume header with a partition of 64 blocks (`set_up_volume_header`,
6.2 0x004050d0), which the disk driver refuses if the disc is shorter (6.5.5's `dk_chkptsize`). So a
folder's image has at least 64 blocks (128 KB).

With two drives, 0,4 and 0,5, and a disc in each from the start, the one in 0,5 was on `/CDROM` and
the one in 0,4 on `/CDROM2`, on both releases, and a drive whose disc was changed kept its directory
(5.3 one run, 6.2 two, 2026-12-15). `mount` says which is which.

#### On the desktop

The desktops of both releases show a CD-ROM drive as an icon, `cdrom`, from the login on, and the
icon follows the drive by itself: empty, or with a disc in it. A double click opens `/CDROM` in the
file manager; a window that is open on it when the disc is changed shows the new one's files. The
menu of the right mouse button over the icon has "Eject CDROM", which works with such a window open
too (CONFIRMED on both, on root's desktop, 2026-12-15).

#### Ejecting

`mediad` unmounts the disc with `/etc/umount`, then opens the drive and sends ALLOW, TEST UNIT READY
and Toshiba's C4h, which ejects (CONFIRMED; `eject`, 5.3 0x004116f8, 6.2 0x00410d9c; `do_eject`, 5.3
0x0040cf8c, 6.2 0x0040c5ac). With no disc in the drive it answers "Unable to eject. Try hardware
eject.", status 3.

The race on 5.3: for ISO 9660, `umount` runs `umount_iso9660`, which tells `mount_iso9660` to stop
(SIGTERM) and returns at once (0x00400e3c). `mediad` then opens the drive, which `mount_iso9660` may
still have open to unlock it and set its block length back, and the driver takes one user at a time.
So with several CPUs a first eject can fail, and the second works. The drives answer a command in
some 30 us, with which `mount_iso9660` is gone before `mediad` opens the drive: 12 first ejects of
12 worked, 6 of them while 8 programs computed (CONFIRMED, 2026-12-18; with drives that took half a
millisecond 8 of 8 had failed). A failed eject has unmounted and unlocked the disc, so the window's
"Eject" then takes it out without asking; but `mediad` still counts it as in the drive and doesn't
look for the next one until an eject in IRIX has succeeded (CONFIRMED, same day). 6.2's
`umount_iso9660` waits until the process is gone (0x00400ec0 to 0x00400ef0), and so does 6.5.5's.

#### Shutting down

`init 0` unmounts the disc and unlocks the drive (CONFIRMED on both, 2026-12-15). A guest that stops
without a shutdown leaves the lock set until the next reset of the SCSI bus, which IRIX and the PROM
do when they start ([scsi.md](scsi.md#reset); seen on 5.3, stopped with `uadmin 1 0`).

### The drives in B2R

Three threads, each with its part:

- The **window's thread** ([input.md](input.md#the-ui-thread)) shows the menu and only posts what
  was chosen, so the display never waits for a disc.
- The **control thread** opens images, builds discs from folders and shows the dialogs. It has a
  message-only window of class `b2r_control`, and does the same for files that are copied.
- The **main thread**, with the devices held, puts discs in the drives and takes them out when the
  control thread asks (`host_do`, in `ctl_tick`), notices what the guest ejected (`media_tick`), and
  writes the log: "b2r: CD-ROM 0,4: in: PATH (324 files, 14 folders, 20614 KB)", "out: PATH",
  "ejected by the guest: PATH".

A disc that is out stays mapped while the SCSI controller is in the middle of a transfer from it
(`scsi_paused`, [sys/wd33c93.asm](../sys/wd33c93.asm)).

**A folder's image** has its files first and its directories last, so one pass over the folder
writes it all. [host/iso9660.asm](../host/iso9660.asm)'s header has the layout.

## What other programs can ask for

A program on Windows can do what the menus do, as [tools/drive.py](../tools/drive.py) does: it sends
`WM_COPYDATA` to the message-only window of class `b2r_control` of the emulator's process. The
strings are in UTF-16, each with its 0.

| `dwData` | What | The data | The answer |
|---|---|---|---|
| 1 | Put a disc in | `C,ID,PATH` | When it is done: 1 done, 2 locked by the guest, 3 no such drive, 4 can't be read, 5 too big, 6 too many files, 7 no room for the image, 8 the machine doesn't answer, 9 not a request; Windows' error above it from bit 16 |
| 2, 3 | Eject; eject anyway | `C,ID` | As for 1 |
| 4, 5 | Copy into IRIX; out of it | "over", "both" or an empty string; the user or an empty one; IRIX's folder or an empty one; then the Windows paths, or the Windows folder and the names in IRIX; one 0 more after the last | The copy's number |
| 6 | What came of a copy | Its number (4 bytes) | 0 not done yet, 1 done, 2 not everything, else why not (`CR_*` in [host/copy.inc](../host/copy.inc)); Windows' error from bit 16 |
| 7 | Stop a copy | Its number | |
| 8 | Share a folder | "ro" or an empty string, then the path | `SR_*` in [host/shareui.asm](../host/shareui.asm) |
| 9 | Share it no longer | Its name in IRIX | The same |
| 10 | Copy out what is dragged in IRIX now, and end that drag | The Windows folder | 1 |
| 11 | What came of 10 | | 0 until it is done, then `OUT_*` in [host/control.inc](../host/control.inc) |

## What IRIX has

By release, from the catalogue of the collection ([irix-software.md](irix-software.md)), files of
the disks and distributions, 6.5.5, and runs of 5.3, 6.2 and 6.5.22.

| Facility | 4.0.x | 5.3 | 6.2 | 6.5.x |
|---|---|---|---|---|
| Remote shell server (`rshd`) | base, on | base, on | base, on | base, on |
| FTP and TFTP servers and clients | base | base | base | base |
| Kernel NFS client, version 2 | NFS product only | base | base | base |
| NFS server, `biod`, automounter | NFS product | NFS product | NFS product | NFS product |
| `mediad`, removable media | none | base, on | base, on | base |
| ISO 9660 CDs | yes | Rock Ridge | Rock Ridge | Rock Ridge |
| DOS FAT12/FAT16 (`mount_dos`) | yes | 8.3 names | yes | long names |
| Desktop | WorkSpace | `desktopManager` | `desktopManager` | `fm` |
| A Desktop directory | not checked | none | none | `$HOME/Desktop` |
| X clients from other hosts | not checked | allowed | allowed | refused unless listed |

- **Remote shell:** `rshd` is in `eoe2.sw.tcp` (4.0.1 to 5.3, 6.0, 6.1), `eoe.sw.unix` (6.2 to 6.4)
  and `eoe.sw.base` (6.5 to 6.5.30) (catalogue). `inetd.conf` starts it as installed: 4.0.5 (line
  16), 5.3 and 6.2 (line 24) and 6.5.30 (line 37) (CONFIRMED, files). Its rules, from 6.5.5: the
  caller connects from a port between 512 and 1023 and names itself, a user and a command; the
  command runs under the user's login shell with that user's uid and groups; an account with no
  password is let in with no check, and one with a password needs the caller's host in
  `/etc/hosts.equiv`, which doesn't count for root, or in the `.rhosts` of its own home directory.
  Both disks' `hosts.equiv` holds only `localhost` (CONFIRMED). 5.3's and 6.2's keep the same rules
  (CONFIRMED, runs); that 4.0.x's does is INFERRED.
- **The network as installed:** the disks' address is 192.0.2.1, and that one address means "no
  network": `/etc/init.d/network` takes standalone mode when `hostid` is 0xc0000201, and for any
  other address configures the interface (CONFIRMED: 4.0.5 line 188, 5.3 line 201, 6.2 line 213,
  6.5.30 line 372). The interface can be turned on with that address all the same.
- **A place for a site's own network commands:** the same scripts name `/etc/init.d/network.local`,
  linked as `/etc/rc2.d/S31network`, which then runs at every boot after the network is up
  (CONFIRMED: 4.0.5 lines 91-95, 5.3 lines 93-97, 6.2 lines 97-101, 6.5.30 lines 129-133).
- **A second address on an interface:** 6.2's `ifconfig` takes `alias`; 5.3's as installed says
  "alias: bad value" (CONFIRMED, runs of 2026-12-15); the 5.3 RealityEngine disk's newer one has the
  word (CONFIRMED string).
- **FTP and TFTP:** `ftpd`, `ftp`, `tftpd` and `tftp` are in the same products as `rshd`
  (catalogue).
- **NFS client:** the kernel's `nfs.a` is in `eoe1.sw.unix` (5.0 to 5.3, 6.0, 6.1), `eoe.sw.unix`
  (6.2 to 6.4) and `eoe.sw.base` (6.5.x). No 4.0.x product has an `nfs.a`, and 4.0.x's `snfs.a` is
  in `nfs.sw.nfs` (catalogue), so 4.0.x's client comes with the NFS product (INFERRED). 5.3's
  `/unix` holds the client's messages ("NFS server %s not responding still trying") and
  `/sbin/mount` knows `nfs` (CONFIRMED, strings). Version 3 is `nfs3.sw.nfs3` for 5.3 and 6.1 to
  6.3, and part of `nfs.sw.nfs` from 6.4 (catalogue).
- **NFS product:** `nfsd`, `mountd` or `rpc.mountd` and `biod` are in `nfs.sw.nfs` on every release
  (catalogue). Neither disk has it: no `nfsd`, `mountd` or `biod`, no `/etc/config/nfs` (CONFIRMED,
  listings). The boot mounts `/etc/fstab`'s NFS entries only when `chkconfig nfs` is on and
  `/usr/sbin/havenfs` succeeds (6.5.5), and the 6.2
  master has no `havenfs` (CONFIRMED, listing). Without the product an NFS mount is made by hand or
  by a startup script.
- **ISO 9660 and FAT are NFS servers too:** in 6.5.5 both are user processes that the kernel's NFS
  client mounts; 5.3's `mount_dos`
  has the same RPC routines (`xdr_fattr`, CONFIRMED string).
- **`mediad`:** `eoe2.sw.rm_media` (5.1 to 5.3, 6.0, 6.1), `eoe.sw.rm_media` (6.2 to 6.5.x), none in
  4.0.x (catalogue). On both disks `/etc/config/mediad` is "on" and `mediad.options` is "-n"
  (CONFIRMED), which mounts media `nosuid` (6.5.5).
- **CDs:** `mount_iso9660` is in `eoe2.sw.cdrom` from 4.0.1 and `eoe.sw.cdrom` from 6.2 (catalogue).
  5.3's and 6.2's take Rock Ridge's names, modes and dates (CONFIRMED, runs); 6.5.5's do so where a
  disc has them.
- **FAT:** `mount_dos` from 4.0.1 (catalogue), FAT12 and FAT16 only (6.5.5). 6.5.5's writes long
  names; 5.3's has `readfat12` and `readfat16` and no long-name routines (INFERRED from its
  strings); 6.2's was not checked. `mount_hfs` (Macintosh) is there from 5.1.1 (catalogue).
- **X access:** 5.3's and 6.2's `Xsession` (line 82) and `Xsession.dt` (line 192) run
  `/usr/bin/X11/xhost +`, which lets every host in (CONFIRMED, files from the disks). 6.5.30's
  `Xsession.dt:216-220` does so only "If xhoston flag file exists in /usr/lib/desktop"; otherwise
  its X server lets in its own machine and the hosts listed in `/etc/X0.hosts`, and a user on the
  machine can add one with `xhost` (6.5.30's Xserver(1)). 6.5.22 is the same; B2R's set-up puts its
  address into that file there (CONFIRMED live, 2026-12-17). 5.3's and 6.2's servers read
  `/etc/X0.hosts` too (INFERRED from the strings "/etc/X" and ".hosts" in `Xsgi`).
- **Accounts:** `root`, `lp`, `nuucp`, `EZsetup`, `demos`, `OutOfBox`, `guest` and `4Dgifts` have no
  password on both disks (CONFIRMED, `/etc/passwd`).

## Drag and drop on IRIX

### The programs

- **4.0.x, 5.0 and 5.1:** the WorkSpace desktop (`/usr/sbin/workspace`, catalogue); its drag and
  drop is not studied here.
- **5.3, 6.1 and 6.2:** `startdesktop` runs `exec /usr/sbin/fm -lb $HOME` (5.3's script, CONFIRMED).
  `fm` (14 KB on 5.3, 13 KB on 6.2) starts `/usr/lib/desktop/desktopManager` (its string,
  CONFIRMED), which draws the desktop's icons, directory windows and shelves. Only these three
  releases have it (catalogue, `desktop_eoe.sw.envm`). `/usr/lib/desktop/fserv` does the file
  operations (its classes `fiFileOp` and `rsrcServer`, CONFIRMED strings). The icon and drop code is
  in `/usr/lib/libdesktopIcon.so`, beside `libdesktopFileicon.so` and `libdesktopUtil.so`.
- **6.5.x:** `fm` is the file manager itself (312 KB on 6.5.30), on `libimdModel.so`,
  `libimdIconPanel.so` and others of that family, with `fserv` and, only on 6.5.x, `fmserv`
  (CONFIRMED, 6.5.30's files; catalogue). 5.1.1, 5.2, 6.0, 6.3 and 6.4 have `fm` without
  `desktopManager` (catalogue) and were not looked at.
- **Applications:** Motif 1.2 (`libXm.so.1`), SGI's widgets (`libSgm.so.1`, with the drop pocket)
  and, on 6.x, ViewKit (`libvk.so.1`, `VkCutPaste`).

### The protocol

The desktop uses Motif 1.2's drag and drop with its dynamic protocol: the resources of 5.3's
`desktopManager` and of 6.5.30's `fm` include `*dragInitiatorProtocolStyle: DRAG_PREFER_DYNAMIC` and
`*dragReceiverProtocolStyle: DRAG_PREFER_DYNAMIC` (CONFIRMED strings). IRIX's headers name the
protocol's messages and operations: `XmTOP_LEVEL_ENTER`, `XmTOP_LEVEL_LEAVE`, `XmDRAG_MOTION`,
`XmDROP_SITE_ENTER`, `XmDROP_SITE_LEAVE` and `XmDROP_START` (5.3 `Xm/DragC.h:52-54`); `XmDROP_MOVE`,
`XmDROP_COPY` and `XmDROP_LINK` (`Xm/DragC.h:65-68`); `XmDropTransferStart`, `XmTRANSFER_SUCCESS`
and `XmTRANSFER_FAILURE` (`Xm/DropTrans.h:21-22`, `:42-47`).

On the wire the initiator sends `_MOTIF_DRAG_AND_DROP_MESSAGE` client messages to the top-level
window under the pointer, whose `_MOTIF_DRAG_RECEIVER_INFO` property says that it takes drops; the
data travel as ICCCM selection conversions that the receiver asks for and the initiator answers, and
the receiver ends the drop with `XmTRANSFER_SUCCESS` or `XmTRANSFER_FAILURE` (CONFIRMED with IDA in
5.3's `libXm`, and live on 5.3 and 6.2; every byte is under "On the wire"). SGI's X server knows
these atoms in advance: 6.5.30's `X11/SGIFastAtom.h` lists the `_MOTIF_DRAG_*` atoms, `_SGI_ICON`,
`FILE_NAME` and `TRANSFER_SUCCESS` (CONFIRMED, header).

The targets the 5.3 desktop offers for a dragged icon (`IconPanel::initDND`, `libdesktopIcon.so`
0x0d57512c, CONFIRMED IDA): `_SGI_ICON_DRAG`, `COMPOUND_TEXT`, `TARGETS`, `MULTIPLE`, `TIMESTAMP`,
`NULL`, `_SGI_ICON_HOST` and `_SGI_ICON_CONNECT`, with its main targets `_SGI_ICON`,
`_SGI_ICON_TYPE` and `_SAVE` (`IconData::getMainTargets`). Its drag source is
`IconPanel::convertProc` (0x0d594e70); drops arrive through `DropInfo::startTransfer`, which calls
`XmDropTransferStart`, and `DropInfo::transferProc` (0x0d592764). 6.5.30's `fm` has the same
`_SGI_ICON`, `_SGI_ICON_TYPE`, `_SGI_ICON_DRAG`, `_SGI_ICON_HOST` and `_SGI_ICON_CONNECT` (CONFIRMED
strings).

### The `_SGI_ICON` records

6.5.5's ViewKit reads `_SGI_ICON` data as NUL-terminated records, at most 1000. It scans each with
`sscanf(record, "Category:%s Name:", category)`; for `Category:File` the name starts after `Name:`;
a name that begins with `"` is quoted, `""` standing for a quote, and any other ends at the next
space; the rest of the record is ignored (`_VkCutPasteMgr::getFilenamesFromSGI_ICON`, `libvk.so.1`
0x0d780c7c, CONFIRMED IDA). A dropped file is offered, for example, as:

```
Category:File Name:/usr/people/guest/notes.txt Type:... Host:...
```

5.3's and 6.2's desktops write and read the same layout, with fields for the icon's place after the
name (`ViewX`, `ViewY` and others): CONFIRMED with IDA in both, and by what they do with B2R's
records. SGI's drop pocket gives an application "the full string description of the icon"
(Integration Guide, chapter 4).

### What a drop does

The receiver decides what a drop means (User Interface Guidelines, chapter 7).

- **In a directory window, or on a folder's icon:** a move by default and a copy with Ctrl held,
  naming a copy in the same folder "copy_of_..." (Desktop User's Guide, chapter 4). 5.3's and 6.2's
  code takes the drop's operation as Motif numbers it: 1 moves, 2 copies, 4 makes a reference
  (`AdvPanel::defaultDropCommand`, `libdesktopIcon.so`, 5.3 0x0d5941ec, 6.2 0x0d52cbd4, CONFIRMED
  IDA).
- **On the desktop's background:** a reference, an icon that stands for a file kept elsewhere; "It
  does not move or copy the file" (Desktop User's Guide, chapter 4). In the code, a drop on empty
  space acts on files only in a panel whose flag at +0x304 is set; the directory window sets it and
  the background doesn't. There 5.3 makes a reference whatever the operation, and 6.2 makes one for
  a move or a link and refuses a copy with `XmTRANSFER_FAILURE` (5.3 0x0d593e88-0x0d593e98; 6.2
  0x0d52c868-0x0d52c878 and 0x0d52c98c-0x0d52c9f8; CONFIRMED IDA). So on neither release does a drop
  on the background copy a file. On an icon there that takes files, a folder's or the dumpster's, it
  does what it does on such an icon in a window; how B2R tells the one from the other is under "Is
  there an icon?".
- **On an application's icon:** its file type's `CMD DROP` (or `DROPIF`) rule runs, with
  `$SELECTED`, `$TARGET`, `$LEADER` and others set (Integration Guide, chapter 13 and Appendix B).
  With a drop that copies, the program is started without the file; with one that moves, it gets it
  (CONFIRMED on 6.2, live and with IDA).

### The Desktop directory

- **6.5.x:** `$HOME/Desktop`. The Desktop User's Guide's copies and new directories made on the
  background are "in the Desktop directory in your home directory" (chapter 4). 6.5.30's
  `ImdRefModel::desktopContainerDNA` (`libimdModel.so` 0x0d528b40, CONFIRMED IDA) takes
  `$SGI_DESKTOP_DIRECTORY` when it names a directory, and otherwise `Desktop` beside the session's
  own directory; that this is the home directory is INFERRED from the Guide. `fm` makes it if it is
  missing (INFERRED from its message "Can't create Desktop directory.").
- **5.3 and 6.2:** none. Their desktop programs and libraries name only `$HOME/dumpster` (CONFIRMED
  strings), and the background's icons are references to files elsewhere.

### The desktop's own commands

`/usr/lib/desktop/telldesktop COMMAND`, on 5.1.1 to 6.5 (catalogue), hands the desktop a command in
the property `_SGI_DESKS_DESKTOP_COMMAND` (CONFIRMED strings). In 5.3 and 6.2
`BackgroundPanel::externalCommand` (0x00423b40; 0x00422d68) reads it: `getfile PATH` puts that
file's icon on the background (it calls `IconPanel::addIcon` with the path and the category File),
and `opendir PATH` opens a directory window (CONFIRMED IDA). It takes the path with `sscanf("%*s
%s")`, so a path ends at its first space. 6.5.30's `fm` listens on the same property for other
words, such as "new directory" (CONFIRMED strings).

## What changes between releases

Stable, and where the emulator should meet IRIX:

- SCSI commands and sense data; the ISO 9660, Rock Ridge, FAT16 and EFS formats.
- Ethernet, ARP, IP, TCP, UDP, ONC RPC and NFS version 2.
- `rshd`, its protocol and its place in `inetd.conf`; the standalone test; `network.local` (4.0.5 to
  6.5.30).
- The X protocol, ICCCM selections, Motif 1.2's drag and drop, and the `_SGI_ICON` records (5.3's
  and 6.5.30's desktops offer them; 6.5.5's ViewKit reads them).
- `mediad`'s polling and mounting (5.1 to 6.5.x).

What varies, and how to cope:

| What | Varies | Coping |
|---|---|---|
| X clients from other hosts | let in on 5.3 and 6.2; only listed hosts on 6.5.x | the set-up puts B2R's address into `/etc/X0.hosts` there |
| Desktop | WorkSpace on 4.0.x, 5.0, 5.1; `desktopManager` on 5.3, 6.1 and 6.2; a new `fm` on 6.5.x; the rest not looked at | the same Motif drop for `desktopManager` and `fm`; drops go to `$HOME/Desktop` elsewhere |
| A Desktop directory | none on 5.3 and 6.2; `$HOME/Desktop` on 6.5.x; the rest not checked | B2R makes `$HOME/Desktop` where it is missing |
| A copy dropped on the background | a reference on 5.3; refused on 6.2; copied on 6.5.22 | the remote shell copies instead; on 6.5 the desktop does |
| What a drag of the desktop's says of its files | the selection `_SGI_ICON_DRAG`, target `_SAVE`, on 5.3 and 6.2; Motif's own selection, target `_SGI_ICON`, on 6.5.22 | B2R asks whichever there is ("What is dragged") |
| `mediad` | none on 4.0.x; more drive kinds each release | the CD-ROM everywhere from 5.1; writable drives per release |
| FAT names | 8.3 on 5.3; long on 6.5.5 | EFS for media IRIX writes |
| NFS client | 4.0.x only with the NFS product | the remote shell there |
| CD eject | Toshiba's C4h for "TOSHIBA CD" drives, START STOP UNIT for others | the drive answers both |
| Kernel structures | every release and patch | none of these ways reads them |

## Speed

Single runs or the best of a few, on the development machine, 2026-12-15 to 2026-12-19, with the
guest's devices on host time, as they are with the window.

**Copies:**

| | What | Into IRIX | Out of IRIX |
|---|---|---|---|
| IRIX 6.5.22 (the Onyx, XFS) | 872 files in 223 folders, 1,268 MB | 28.0 s, 45 MB/s | 26.6 s, 48 MB/s |
| IRIX 6.2 (the Crimson, XFS) | 993 files in 223 folders, 1,259 MB | 32.4 s, 39 MB/s | 31.7 s, 40 MB/s |
| IRIX 5.3 (IP15, EFS) | 305 files, 368 MB | 9.0 s, 41 MB/s | 11.4 s, 32 MB/s |
| 5.3 and 6.2 | 200 small files, 4 MB | 0.5 s | 0.1 s |

With a host thread per CPU, the default with several: the Onyx's 872 files at 42 MB/s in and 39 out
with 24 CPUs; 266 files, 389 MB, at 55 MB/s into IRIX 5.3 on a `4D/480` with 8 CPUs and 43 out.

What sets the limit hasn't been looked into.

**Shared folders,** with no X server running:

| | IRIX 6.5.22 (the Onyx, one CPU) | IRIX 6.2 (the Crimson) | IRIX 5.3 (IP15) |
|---|---|---|---|
| A file of 40 MB, read | 0.32 s, 125 MB/s | 0.66 s, 61 MB/s | 0.80 s, 50 MB/s |
| A file of 40 MB, written | 0.32 s, 125 MB/s | 0.80 s, 50 MB/s | 0.93 s, 43 MB/s |
| 1,000 new files of 2,000 bytes, read by `tar` | 0.46 s | 0.73 s | 0.78 s |
| The same files again | 0.17 s | 0.33 s | 0.69 s |
| 1,000 files of 2,000 bytes, written by `tar` | 1.5 s | 2.6 s | 2.8 s |
| `ls -l` of them | 0.08 s | 0.10 s | 0.27 s |
| `rm -rf` of them | 0.33 s | 0.95 s | 0.88 s |

With a host thread per CPU, the default with several, 5.3 on a `4D/480` with 8 CPUs reads the 40 MB
at 67 MB/s and writes them at 55; `tar` reads the 1,000 small files in 0.45 s and writes them in
1.75, `ls -l` takes 0.17 s and `rm -rf` 0.44. On one thread: 48 and 45 MB/s, 0.53, 2.04, 0.20 and
0.59 s. An Onyx with 24 CPUs on threads: 60 and 85 MB/s, 0.25 s, 2.6 s, and 0.63 for `rm -rf`; on
one thread 56 and 56 MB/s, 0.38, 3.3 and 0.92 s.

A tree of 31,999 files that IRIX hadn't seen before: `find` 16 s the first time and 14 s
again, `du -s` 15 s, `ls -lR` 16 s, on 6.2. Of each, 9 to 10 s are the processor time of IRIX
itself.

Without a graphics board, IRIX 6.2's `xdm` starts an X server that fails, again and again, and takes
the processor for it: files then go 3 to 4 times more slowly. The figures are without it.

**Drops on the desktop,** from the drop until IRIX has all of it:

| | IRIX 6.2 (the Crimson) | IRIX 5.3 (`4D/480`) | IRIX 6.5.22 (the Onyx) |
|---|---|---|---|
| One file, or a few | 0.1 to 0.3 s | 0.1 to 0.4 s | 0.1 s |
| 900 files onto a folder's icon | 3.2 s | 3.9 s | 1.2 s |
| 3,000 files onto a folder's icon | 9.3 s | 12.6 s | |
| 902 files and folders into an empty folder's window | 8.3 s | 20.5 s | |
| 3,000 files into an empty folder's window | 67 s | 211 s | 9.2 s |
| A file of 300 MB | 10.5 s | 11.7 s | 5.0 s |

The time in a window is the desktop's own, which draws and places the icons; it goes up with the
square of their number.

## Tests

**By `build.ps1 -Test`,** each part without the emulator, with everything around it played by a
script that checks every byte:

| Test | Plays |
|---|---|
| [test/linktest.py](../test/linktest.py) | The guest's side of the wire: frames lost, repeated, reordered and damaged at random, datagrams in fragments, questions asked twice |
| [test/copytest.py](../test/copytest.py) | IRIX's `rshd`, shell and `tar`: awkward names, sizes and dates both ways, copies stopped and broken off at random places, archives that lie |
| [test/sharetest.py](../test/sharetest.py) | IRIX's NFS client: 12,000 steps at random against a small file system in Python, 60,000 damaged questions |
| [test/droptest.py](../test/droptest.py) | IRIX's X server and desktop, and Motif's side of a drag: thousands of files, late and wrong answers, a connection that breaks after every byte |
| [test/dragouttest.py](../test/dragouttest.py) | The same for a drag out, and Windows' drag and drop with a person who does anything at all |
| [test/cdromtest.py](../test/cdromtest.py) | The drive's SCSI commands, and folders made into images and read back by the standards and by IRIX's own steps; `--read IMAGE FOLDER` compares any image with its folder |

By hand, on a desktop of Windows' that can't be seen: the menus and dialogs
([test/uitest.py](../test/uitest.py)) and the window's part of a drag
([test/screentest.py](../test/screentest.py)).

**Live,** 2026-12-15 to 2026-12-28, on copy-on-write disks of 5.3, 6.2 and 6.5.22, on one thread and
with a thread per CPU: the set-up, over older ones too, and its removal; trees of up to 1.27 GB
there and back, all the same; stops at random moments; every refusal (no room, no permission, nobody
logged in, names that are taken); shell work, `make` and programs in shared folders, and a tree of
31,999 files; drops of up to 10,000 files on every kind of place, with IRIX's questions answered
each way; drags out over each edge; discs changed, ejected and pulled out in the middle of reads.
With the window under Vulkan's validation layer on 5.3 and 6.2; on 6.5.22 without a display, so the
window's edge and the look for an icon are untried there. Ty has dragged files both ways by hand on
6.2.

## Open questions

- **Other releases.** 5.0 to 5.2, 6.0.1, 6.1, 6.3 and 6.4 have the same programs by their sources
  and binaries; none has been run. 4.0.5 has `rshd` and `tar`, but no `mediad` (a CD is mounted by
  hand), and its NFS client comes with the NFS product; its desktop (WorkSpace) wasn't looked at.
- **6.5.x:** the look for an icon before more than 7,000 files, and whether the mouse gets out at
  the window's edge as on 6.2; it needs the guest's pointer, which B2R finds in the kernel's memory
  ([irix-cursor.md](irix-cursor.md)).
- **Feedback while files are over the window** needs an OLE drop target in place of `WM_DROPFILES`,
  and the same messages one by one.
- **Record locks:** B2R could be the lock manager's other side, but IRIX's own `lockd` is in the NFS
  product.
- Windows drives that aren't NTFS (a USB stick's exFAT, a network drive), and two shared folders on
  two drives: the code has ways for them, and no real one has been tried.
- If a lease is renewed with another address while IRIX runs, `proclaim` restarts the network and
  the route to B2R is gone until the next start, or `sh /etc/init.d/b2r start`. `b2r.rc` takes the
  first of two Ethernet interfaces; no machine here has two.
- `telldesktop` ends a path at a space, hence the `_` in names on the Desktop. Names in IRIX that
  aren't ISO 8859-1 (a Japanese IRIX's EUC) come out as if they were.
- Whether a real XM-3401TA keeps a 2048-byte block length when its disc is changed, as this one does
  (GUESS), and how it answers C7h, which `mount_iso9660` sends to ask for the last session: refused
  here, after which IRIX takes the first.
- What sets the limit of the copies' speed hasn't been looked into.

## Sources

- IRIX 6.5.5: `rshd`, `tar` and `mv`; the NFS client, and SGI's own small NFS servers for it,
  `mount_dos` and `mount_iso9660`; `mediad` and the disk drivers; `fam`; `/etc/init.d/network`.
- IDA 8.3, headless; the addresses are with what they show. 5.3's and 6.2's `libXm.so.1`,
  `libdesktopIcon.so`, `libdesktopFileicon.so`, `desktopManager`, `mediad`, `mount_iso9660`,
  `umount_iso9660`, `mount` and `umount`, and the kernels' `make_local_fsid`; 6.2's `fam`; 6.5.22's
  `libimdIconPanel.so`; 6.5.30's `libimdModel.so`; 6.5.5's `libvk.so.1`.
- Files of the 5.3 RealityEngine disks, the 6.2 master disk, 4.0.5's and 6.5.30's distributions, and
  IRIX's headers: `Xm/DragC.h`, `Xm/DropTrans.h` (5.3), `X11/SGIFastAtom.h`, `Vk/VkCutPaste.h`
  (6.5.30).
- SGI's manuals: [IRIX Interactive Desktop Integration
  Guide](https://tech-pubs.net/sgi_developer/books/007-2006-130/index.html) (007-2006-130), chapters
  4 and 13, appendices A and B; [IRIX Interactive Desktop User Interface
  Guidelines](https://tech-pubs.net/sgi_developer/books/007-2167-006/index.html) (007-2167-006),
  chapter 7; [Desktop User's
  Guide](https://tech-pubs.net/SGI_EndUser/books/Desktop_UG/sgi_html/index.html) (007-1342-180),
  chapter 4.
- RFC 826 (ARP), 791 (IP and its fragments), 792 (ICMP), 768 (UDP), 793 and 1122 (TCP), 1014 (XDR),
  1057 (RPC and the portmapper), 1094 (NFS version 2 and MOUNT version 1), 1282 (rlogin), 5737 (the
  documents' addresses); POSIX 1003.1-1988's `ustar`; ECMA-119 (ISO 9660), SUSP and the Rock Ridge
  Interchange Protocol; X11's protocol, version 11, and the ICCCM.
- Microsoft's documentation of OLE's drag and drop: `IDropSource`, `IDataObjectAsyncCapability`,
  `SHDoDragDrop`, `CF_HDROP`. WSL's and Cygwin's ways with names, permissions and symbolic links:
  general knowledge, and what Windows 11 shows of them.
