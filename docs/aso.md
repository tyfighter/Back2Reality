# The Audio/Serial Option

The Audio/Serial Option (ASO) is a mezzanine board on the IO4 of an Onyx or a Challenge: the sound
of an Indigo2 and six more serial ports. B2R has it with `--aso`. IRIX's own drivers run it
unchanged; its sound goes to Windows' default output or into a file, and each of its ports to a COM
port of the computer's, to a named pipe or to a loop-back plug.

The board's bus chips and its sound are in [sys/aso.asm](../sys/aso.asm), its serial half in
[sys/asoser.asm](../sys/asoser.asm), what the two share in [sys/aso.inc](../sys/aso.inc). The
computer's side is [host/sound.asm](../host/sound.asm) for the sound and
[host/serial.asm](../host/serial.asm) for the ports. The IO4 itself is [ip19.md](ip19.md#the-io4)'s.

## Status

As of 2026-12-22:

- **Works on IRIX 6.2**, with 1, 4 and 24 CPUs, **and on IRIX 6.5.22**, with 4 CPUs and with 24 and
  16 GiB: the PROM and `hinv` see the board, `sfplay` plays with every sample right, all six ports
  pass data both ways, a login over a port works, and the board comes back after a restart of IRIX
  ("Checked"). Each IRIX needs SGI's own packages for the board ("What IRIX needs"). With the
  R10000's CPU board ([ip25.md](ip25.md)) the sound and the ports work too.
- **On IRIX 6.5.22 a sound at 22.05 kHz right after one at 24 kHz plays wrong**, and one at 12 kHz
  after 11.025, and each pair the other way round. That is taken to be a slip in SGI's driver ("A
  generator that changes its clock").
- **Heard on IRIX 6.5.22** (Ty, 2026-12-21), through Windows' default output, with 24 CPUs and the
  graphics in a window: the sound works great, MIDI instruments play correctly, and there was no
  lagging or popping to hear. On IRIX 6.2 nobody has listened: what would be heard was compared in
  files, and the way to Windows ran with silence in place of the samples (`--sound mute`).
- **Not modelled:** the inputs, which give silence (no microphone, no digital input and no clock
  from it), and the two 68302s as processors: what their program does is modelled instead.
- **Not tried yet:** a COM port of the computer's (the code ran against a made-up one only), MIDI at
  31,250 baud over a port, `asoserns`, the ports' memory-mapped driver, and IRIX 6.2's drivers with
  more than 1 GiB.

## Using it

```bash
build/b2r.exe --system Onyx --aso ... -D 0,1,onyx62.img -n nvram62.bin
build/b2r.exe --system Onyx --aso --sound exclusive --aso-port 72,pipe:onyx --aso-port 73,COM3 ...
```

| Option | Effect |
|---|---|
| `--aso` | The board, on the first IO4's adapter 5: the lower of its two mezzanine places |
| `--sound auto` | Windows' default output, and the new one when that changes. The default with a window that isn't a batch run's (`-N`, `--no-display`) |
| `--sound exclusive` | The same with the least delay: Windows' exclusive mode. While the board plays no other program can be heard |
| `--sound FILE.wav` | A file with the samples as the board's digital output has them: 24 bits, before the volume. Each change of the rate or of the channels begins another one: `FILE-2.wav`, `FILE-3.wav` |
| `--sound none` | Nowhere. The default without a window |
| `--sound mute`, `exclusive,mute` | As `auto` and `exclusive`, with silence for the samples: for measuring |
| `--aso-port N,COMn` | Port N, 72 to 77 as IRIX names them, is that serial port of the computer's |
| `--aso-port N,pipe:NAME` | It is the named pipe `\\.\pipe\NAME`, which a terminal program can open as a serial line |
| `--aso-port N,loop` | It has a loop-back plug: what is sent comes back |

`--sound` and `--aso-port` without `--aso`, and `--aso` on another machine, end the run with a
message (exit 2). An output of the computer's puts the devices on the host's time, as the window
does ([system.md](system.md) 3.7), unless `-f` is given.

**The first start.** The IO4's PROM compares the boards with its record and stops until it is told:
"IOA 5 on the IO4 in slot 3 has changed / IOA used to be Empty and now is DANG". Enter goes on, once
at every start; `update` in the command monitor, once for each NVRAM file, ends the question
([ip19.md](ip19.md#the-proms-record-of-the-boards)). That is why the board isn't there by default.

### What IRIX needs

The drivers aren't on IRIX's own CDs. They come with the board, on the "Audio/Serial Option" CD, as
two packages (CONFIRMED from the packages, unless marked):

| IRIX | Serial ports (`aso`) | Sound (`aso_audio`) |
|---|---|---|
| 6.2 | aso 1.2, version 1232792120 | aso_audio 1.2, version 1232792131, and patch 3484 for it |
| 6.5.22 | aso 1.3, version 1274681720 | aso_audio 1.3, version 1274627333, and with it 6.5.22's update of it, `aso_audio_6522m`, version 1289434520 |

The 6.2 packages are on SGI's CD "IRIX 6.2 Unbundled Products" of March 1996 (812-UNBUND-6.2), in
its directory `ASO`. Those for 6.5 have a CD of their own, "Audio/Serial Option 1.3", number
812-0785-001 in the list of SGI's CDs on terminals-wiki.org; the packages came from Ty (2026-12-21).

Every release from 6.5.9 to 6.5.22 has an update of the sound's package on its own CDs, each in
place of the one before; 6.5.22's is in `dist/unbundled` on the second. Since 6.5.15 it brings a
newer `kdsp` for the IP19, but never `a2_dd`, the half that knows this board, so it needs the
package it builds on. The ports' package has no update. The packages for 6.5 have the drivers for
the IP25 too, and 6.5.22's update a `kdsp` for it (2026-12-22): inst takes the CPU board's own.

`autoconfig` puts the drivers into the kernel when it finds the board: the files in
`/var/sysgen/system` say `VECTOR: bustype=DANG module=asoser` for the ports, and for the sound
`NOPROBE` with `VECTOR: module=kdsp_a2ev` (6.2) or `module=a2_dd` (6.5). A kernel that was built
without the board needs `/etc/autoconfig -f` and a restart, once.

**On IRIX 6.2:** boot with `--aso`, install the two packages (and the patch) with inst, let it build
the kernel, and restart.

**On IRIX 6.5.22** the sound's package of the CD doesn't fit the release's `eoe` without the update,
and the update wants the package: both have to go in at once. With the CD's packages in
`/CDROM/base` and the update in `/CDROM/update`, which a folder of Windows' can be
([files.md](files.md#cds)):

```
# inst -f /CDROM/base
Inst> install aso aso_audio
Inst> open /CDROM/update
Inst> install aso_audio
Inst> conflicts
Inst> go
Inst> quit
# /etc/autoconfig -vf
# reboot
```

The ports' program starts with IRIX from then on (`chkconfig asoser`). `hinv` has on either, with the
sound's place at the end of the second line on 6.5:

```
ASO 6-port Serial board 0: revision 3.1.1, Ebus slot 3, IO Adapter 5
Iris Audio Processor: version A2 revision 1.1.0
```

### The sound in IRIX

IRIX's own programs use it as on an Indigo2: `sfplay`, `playaiff`, `apanel`, `soundplayer`, the
desktop's sounds, and everything that uses libaudio. 8 to 48 kHz; one, two and four samples a frame.
Four go to the output's front and rear, where it has a rear, else into the two.

IRIX 6.5.22 starts with the volume at 64 of 255 on each side (its writes to the volume's register,
logged 2026-12-21). Desktop > Control Audio (`apanel`) changes it.

The desktop's own sounds, for a folder that opens or a program that starts, are on unless a user
switches them off in Desktop > Customize > Sounds. The panel keeps that in two lines, each with a
tab after the colon (CONFIRMED on 6.5.22 by clicking it and by recordings, 2026-12-21):

| File in the user's home | Line | For |
|---|---|---|
| `.desktop-HOST/FmState` | `Audio: True` or `False` | the file manager |
| `.Sgiresources` | `*audioFeedback: True` or `False` | the toolchest |

### The ports in IRIX

`/usr/bin/aso/ASO_MAKEDEV` makes the names. N is 72 to 77:

| Device | The port |
|---|---|
| `/dev/ttydN` | RS-232, without the modem lines |
| `/dev/ttymN` | RS-232, a modem's lines: an open waits for the carrier |
| `/dev/ttyfN` | RS-232, a modem's lines and the hardware handshake |
| `/dev/tty4dN`, `/dev/tty4mN`, `/dev/tty4fN` | the same three as RS-422 |
| `/dev/aso_mmap/ttyN` | for programs that go around STREAMS and map the driver's buffers (`asoserns`) |

A login on port 72 is a line in `/etc/inittab`, `t72:23:respawn:/sbin/getty ttyd72 co_9600`, and
`telinit q`. With `--aso-port 72,pipe:onyx` a terminal program on Windows then has `\\.\pipe\onyx`
as its serial line. The rates go from 300 to 115,200 baud. IRIX 6.2's `stty` and its STREAMS
programs know 38,400 as their highest, and only programs written for the board set the higher ones
(the User's Guide); 6.5's `stty` sets 57,600 and 115,200 too.

A program sets the port as any other. IRIX's defaults here have XON/XOFF and 7 bits on, so raw data
needs `stty raw -echo clocal -ixon -istrip`, in the same open as the data: the last close sets the
defaults again.

## The board

Inside SGI it was the SAMz, the Serial Audio Mezzanine. It is a short mezzanine and goes on either
of an IO4's two places, the lower one on its adapter 5, the upper one on adapter 6; a machine has at
most one (CONFIRMED: the installation instructions). B2R has it on the first IO4's adapter 5.

```
IBus ── DANG ── GIO bus ── HPC3 ─┬─ PBus ── HAL2 ── two CS4216 converters, the volume
                                 │         └─────── CS8401 and CS8411: the digital output and input
                                 └─ its two SCSI channels ── a mailbox each ── two 68302s ── six ports
```

- **DANG**: joins the IO4's IBus to a GIO bus, the graphics bus of SGI's smaller machines. An IO4
  has the same chip where an Express graphics board hangs on it.
- **HPC3**: the Indy's and the Indigo2's peripheral controller, with eight DMA channels for its PBus
  and two for SCSI. Here the PBus has the sound on it, and the two SCSI channels lead to the serial
  half.
- **HAL2** with its converters: the sound of an Indigo2.
- **The serial half**: two Motorola 68302s with three ports each, and 128 KiB of memory with a
  program that IRIX loads.

CONFIRMED from the User's Guide, the installation instructions, the article in SGI's Developer News,
and the drivers' code.

## The DANG

The IO4 reports adapter type 0x2B. The adapter's small window has the DANG's own registers in its
lower half and 32 KiB of the GIO bus in its upper one, and its large window 64 MiB of the GIO bus.
Registers are doublewords with the value in the low half. CONFIRMED by IRIX's dang.h, by IRIX 6.5.5,
by the two drivers and by SGI's own test of the chip (`dang_regtest` in the field ide, which writes
and reads all of them; it passes) unless marked.

| At | Register | Bits kept | Here |
|---|---|---|---|
| 0x0000 | errors 4:0, revision 11:8 | | revision 3, "C": the drivers take B (2) and C |
| 0x0008 | clears them | | |
| 0x0018 | the GIO address' bits 31:26 | 0x3f, 7 at the reset | for both windows |
| 0x0020 | its bits 25:15 | 0x7ff | for the small window |
| 0x0028, 0x0030, 0x0038 | big-endian, 64 bits, pipelined | 1 | kept |
| 0x0040 | 0 resets the GIO bus | 1 | resets the HPC3 and what is behind it |
| 0x0048, 0x0050, 0x0058 | sound's slot in use, which one, write-through | 1, 0xf, 1 | kept |
| 0x0070 | clears the time-out | | |
| 0x0800-0x0878 | its DMA as a master | 7 in 0x818, 0x820 | kept: nothing of the board's uses it |
| 0x1018, 0x1020 | its DMA for GIO masters | 3 | kept |
| 0x1040, 0x1048 | memory's address bits 39:32 for that DMA, whether to use them | | used |
| 0x1800 | the interrupts' status | | GIO 0 is 0x80, a time-out 0x2000 |
| 0x1808 | which are enabled; written, bit 0 says on or off for the other bits | | |
| 0x1810 | the vector of the errors | 0x7f7f | |
| 0x1818, 0x1820, 0x1828 | the vectors of GIO's three lines | 0x7f7f | the first is the board's |
| 0x1830-0x1838, 0x1858, 0x1860 | other vectors, pause and break | 0x7f7f, 7 | kept |
| 0x2008-0x2068 | the write gatherer | 0x7ff, 0x1f, 1 | kept |

- **A GIO address that nobody answers** is no bus error: the read gives 0 here (GUESS: what a real
  one gives isn't known), and status bit 0x2000 stays on until 0x0070 is written. IRIX's search for
  a graphics board goes by it (CONFIRMED: 6.5.5's `dang_doprobe`, and the same in the IO4's PROM,
  which looks for the word 0xDEADBEEF of an Express board).
- **An interrupt's vector goes out when an enabled line comes on**, and again only after it has gone
  off (INFERRED: nothing in either driver makes the chip ready again after an interrupt).

## The HPC3

It is at 0x1fb80000 of the GIO bus, as in an Indy. CONFIRMED by IRIX's hpc3.h and by the two
drivers' code unless marked.

| At | What |
|---|---|
| n * 0x2000, n = 0 to 7 | PBus channel n: +0 the buffer pointer, +4 the next descriptor, +0x1000 the control register |
| 0x10000, 0x12000 | the two SCSI channels: +0 and +4 as above, +0x1000 the count, +0x1004 the control register ("The serial half") |
| 0x30000 | the interrupts: PBus channels in 7:0, SCSI in 9:8 |
| 0x30004 | two bits that keep what is written: both drivers look for the chip with them |
| 0x40000, 0x48000 | the mailboxes behind the SCSI channels |
| 0x58000 | HAL2: status +0x10, revision +0x20, index +0x30, data +0x40 to +0x70 |
| 0x58400, 0x58480 | the digital receiver (CS8411) and transmitter (CS8401) |
| 0x58800, 0x58804 | the volume, right and left, 0 to 255 |
| 0x59000 | the holding register: the value of the last read of the PBus |
| 0x59800, 0x59804 | the serial half: its control register, its logic chips' revisions (0x0101, a GUESS) |
| 0x5c000 + n * 0x200, 0x5d000 + n * 0x100 | the timing of the channels and of the devices: kept |
| 0x80000 | the serial half's memory, 128 KiB, in halfwords (that it is there again above its end is a GUESS) |

**A read of the PBus** takes two: one of the register, whose value is thrown away, and one of the
holding register, which has it. HAL2's driver does it for every read.

**A channel** follows descriptors in memory, four words each: the buffer's address, its length in
bits 13:0 with 0x80000000 for the last one and 0x20000000 for an interrupt at its end, the next
descriptor, and nothing. Its control register: 0x10 runs it, if 0x20 is written with it; 4 is into
memory; read, bit 1 says that it runs and bit 0 that an interrupt waits, which the read takes.

**Memory's addresses** are 32 bits, with the DANG's upper 8 on top, which neither release's drivers
use. 6.2's cut an address down to 30 bits and so keep to the first 1 GiB (CONFIRMED). 6.5's keep to
the first 4 GiB, and take what they need when they start, from the low end: with 16 GiB in the
machine their descriptors and buffers were at 105 to 123 MB (2026-12-21).

## The sound

HAL2's own registers are reached through the index: the numbers below are for writing one, and with
0x80 more it is read. CONFIRMED by IRIX's hal2.h and by the 6.2 driver (`hal2_init`,
`hal2_configure`, `kdsp_a2ev.o`) unless marked.

| Index | Register |
|---|---|
| 0x1404, 0x1408 | the converter to the outputs: control, attenuation (1.5 dB a step, 0x400 mutes) |
| 0x1504, 0x1508 | the converter of the inputs |
| 0x1204, 0x1304 | the digital input, the digital output |
| 0x2104, 0x2204, 0x2304 | the three clock generators' masters: 48 kHz, 44.1 kHz, the digital input |
| 0x2108, 0x2208, 0x2308 | their ratios, `inc` and `inc - mod - 1`: the rate is master * inc / mod, and 0 / 0 counts as 1 / 1 (below) |
| 0x9100 | the relay: two or four channels |
| 0x9104 | which devices have their DMA on: 8 the converter out, 0x10 in, 4 the digital output, 2 its input |

A device's control register has its DMA channel in 2:0, its clock generator in 4:3 and one, two or
four samples a frame in 9:8. A sample is a 32-bit word with 24 bits in its low end, the left one
first.

**How IRIX plays.** The driver gives a channel one descriptor that is its own next one, so a ring:
202 frames, 4.2 ms, at 48 kHz (measured), and never asks for an interrupt. A timer every 0.98 ms
(the IO4's clock chip, [ip19.md](ip19.md#the-clock-chip-and-the-nvram)) has it look where the
channels' buffer pointers are (`kdsp_timercallback`); the way they have gone since is what was
played and recorded, and it copies as much from and to the programs' queues. 6.2's driver fills an
output's ring but for a frame. 6.5's keeps no more ahead of the pointer than 1/512 of a second
takes: 1.75 ms at 8 kHz, 1.95 at 44.1 (CONFIRMED from its code). It compares the outputs with the
inputs too, and starts all over when they are more than five samples apart.

So **the pointers have to move as evenly as real converters take samples**. They are worked out from
the bus clock whenever somebody looks: each clock generator counts its frames in 64 bits with 64
more behind the point, and a channel's DMA is done up to its generator's count. Channels on the same
generator can't drift apart. The samples a channel has passed are read from memory at that time and
given to [host/sound.asm](../host/sound.asm); after a stall of the host at most 65,536 words are.

**When IRIX is late.** The clock chip's interrupt comes up to half a millisecond after its time as a
rule, as fine as Windows' timers go; 1.0 to 1.6% of 16,384 came more than 0.6 ms late, and none more
than 1.3 (IRIX 6.5.22, 4 CPUs on threads, two runs, 2026-12-21). IRIX takes it within 0.1 ms. For
6.5's driver that was too much now and then: the pointer had passed the last sample, which looks to
the driver like a ring that is full, and a lap of 202 frames was heard again, up to four times in 17
s. So a channel **waits for a driver that is late** (`chan_run`). It goes at most 1.5 ms past where
it was when the driver last read its pointer, and after the next read it makes up for the rest, half
as fast again as its clock. No sample is lost or heard twice, and the output's margin covers the
delay ("The sound on Windows"). What a channel owes beyond 10 ms is given up, as if the board's time
had stood still. One whose pointer nobody has read for 200 ms, or whose descriptor in memory has
changed, which is how the driver ends a ring, just runs.

The wait was tried with one in sixteen of those interrupts made up to 8 ms late on purpose: six
sounds of 1.5 s on each IRIX were whole. Without it 79 to 100 laps of each were heard twice.

**A generator that changes its clock.** 6.5's driver stops a generator with a ratio of 0 / 0, gives
it the other master, and writes the ratio again only if it isn't the one from before (CONFIRMED:
`hal2_write_clockgen` in `a2_dd.o`; 6.2's always writes it). From 48 to 44.1 kHz it doesn't, as both
are 1 / 1, and the driver then waits for a frame at that generator's pace. So a generator at 0 / 0
has to give one, and 1 / 1 is what makes the rate right (INFERRED from the driver's need: with a
generator that stood still, IRIX 6.5.22 hung at its first sound).

The same happens from 24 to 22.05 kHz, both 1 / 2, and from 11.025 to 12, both 1 / 4, and back.
There the generator runs at its master's full rate from then on, until a sound with another ratio:
0.4 s took 2.3 and 3.4 s, and weren't to be recognised (2026-12-21). IRIX 6.5's driver for the
Indigo2, which has the same chip, has the same code, and no later release up to 6.5.22 has another
one. So it is taken to be SGI's own slip, and left as it is; what a real board plays then isn't
known.

**The end of a sound.** IRIX frees a port's ring as soon as the program closes it (CONFIRMED,
`hrb_destroy`), so what is still in it is sometimes cut, 1.8 ms at most here. INFERRED to be the
same on a real board.

## The sound on Windows

[host/sound.asm](../host/sound.asm) uses what Windows has for the least delay:

- **WASAPI's low-latency streams** (`IAudioClient3::InitializeSharedAudioStream`), in shared mode,
  with the shortest period that the output's driver has. With Microsoft's own HD Audio driver that
  can be 128 frames, 2.7 ms at 48 kHz; other drivers may have 10 ms only, as the one of the checks
  below.
- **Windows' real-time work queue** (`rtworkq.dll`) in the class "Pro Audio": the output's event
  starts a work item on a thread that the audio engine keeps other work away from. Microsoft's
  documentation recommends both together.
- **`--sound exclusive`**: the output without Windows' mixer, in the shortest period of the device
  itself (3 ms in the checks below), at the device's own rate in 24 or 16 bits. Other programs are
  silent meanwhile, so it has to be asked for, and B2R holds the output only while the board
  plays: 3 s after the last sound the others have it back. If another program has it, or the device
  has no format of that kind, the sound goes the shared way, and the log says why.

**The samples' way.** The board hands over a millisecond's samples or fewer at a time. They get the
volume, go through the rate conversion if the output has another rate, and into a ring. At each of
the output's events the queue's thread takes a period out of the ring. Neither side ever waits for
the other: the ring has one writer and one reader.

**The delay**, computed from the design and not measured: up to 2 ms in IRIX 6.5's ring (4.2 in
6.2's), 1.25 ms (the margin) and up to a period in B2R's, and one or two periods in Windows'.
With 3 ms periods that is some 6 to 12 ms from a program on 6.5 to the converter, with 10 ms some 13
to 33, and 2 more on 6.2.

**Two clocks.** The board's converters run on the guest's time and the output on a crystal of its
own, some parts in a million apart. Something has to give, and it is the board: after each period
the ring should still hold the margin, and `g_snd_trim` makes the board's clock generators as much
faster or slower as that takes. The samples go out as they are; none is left out, doubled or made
up. IRIX sees a converter whose crystal is a little off, as every one's is, and gives the programs
the right rate for it.

**Hold-ups.** When the ring has a little less than a period after all, because the computer was
busy, the period is made of what there is, a little slower. Less than three quarters of one is a
gap. After either the margin grows by half a millisecond, up to 10, and shrinks again when it hasn't
been needed for 10,000 periods. A run's end says in the log how often it happened, if it did.

**Rates.** 48 kHz on an output of 48 kHz goes through bit for bit, but for the volume. Another rate
is converted by a windowed sinc of 48 taps (half a millisecond): what that adds to a sine is at
least 78 to 90 dB below it, by the rates (the test's limits, 440 Hz to 15 kHz).

**Outputs come and go.** When the user picks another output in Windows, or unplugs this one, the
sound goes on on the new one. Without any output the board plays into nothing at its usual speed,
and takes one that comes later. After ten seconds without a sound the stream stops, so that Windows
can go to sleep.

## The serial half

The six ports are run by the two 68302s. IRIX loads their program (`/usr/bin/aso/prom.img`, by
`/etc/init.d/asoser start`) and starts them; from then on the program and the driver only exchange
blocks of 16 bytes, eight each way every millisecond, through the HPC3's two SCSI channels. B2R
has no 68302: [sys/asoser.asm](../sys/asoser.asm) does what the program does as far as the driver
can see it. The program is version 1.2's, read in IDA with the names of its functions, which SGI
left in; everything below is CONFIRMED from its code and the driver's (`asoser.o`) unless marked.
Version 1.3's, of January 1998, is the same: its 17,358 bytes of code differ only in the addresses of
its variables.

**Start.** 0x59800 is the 68302s' control register: 7 holds them in reset, so that the memory can be
written, and 0 followed by 8 lets them go. The loader (`asocmd`) reads back what it wrote, and
leaves the word 0xDEADF00D at 0x100. The program looks for that word, says at 0x140 how far it is,
and sends the text "running", which IRIX prints. So does the model.

**The channels.** Channel 0 takes the board's blocks into memory, channel 1 the driver's out of it.
The driver gives channel 0 as many blocks as should come between two interrupts (`asoser_int_lim`,
500 a second), and gives channel 1 new ones when that interrupt finds it run out. The board sends
eight blocks every millisecond, empty ones when there is nothing.

**A block:** byte 1 has the port in 3:0 and the length of its data in 7:4, byte 2 flags, byte 3 what
it is, bytes 4 to 15 the data.

| From the driver | |
|---|---|
| 1 | characters to send, up to 12 |
| 2 | termio's iflag and cflag, the line discipline, the characters for stop, start and "literally" |
| 4 | a break of 250 ms (0), or: when all before this has been sent (else) |
| 5 | stop sending (0), go on (1), hold the other side (2), let it go on (3) |
| 6 | throw away what was received (1), what waits to be sent (2) |
| 7, 8 | open, close |
| 9 | the rate, RS-232 or RS-422, what ends a message |
| 0x21 | the driver has no room for more (1), has again (0) |

Bit 7 of byte 2 asks for an answer when it is done.

| To the driver | |
|---|---|
| 1 | characters received; flags for a break (0x20), an error (0x10), a message's end (8) |
| 0x80 | text for the console |
| 0x81 | the port's state: its lines, byte 4: send no more for now, byte 5: the answer to a block |

- **What is received** goes to the driver when twelve characters are there, when one comes that ends
  a message, or when the line has been quiet for a millisecond (or the time that block 9 gave).
- **What is sent** waits on the board. Above 42 blocks for a port, or 191 for all of them, the
  driver is told to send no more, and at 34 and 181 that it may again (the program's own numbers).
- **The state** of each open port goes out every 20 ms, and at once when a line changes.
- **XON/XOFF** and the **hardware handshake** are the program's: IXON, IXANY and IXOFF, and
  CNEW_RTSCTS, as termio has them. A VSTART is taken out of what is received always, a VSTOP with
  IXON.
- **A character takes its time** on the line, by the rate and its bits, both ways; it arrives when
  it has been sent completely.
- **A close**, or a flush, throws away the characters that wait on the board. Eight blocks a port
  are in the 68302's own descriptors by then, up to 96 characters, and still go out. IRIX's close
  waits only for its own queues, so a program that writes and closes at once can lose the rest: up
  to some 500 characters. INFERRED to be so on a real board, from both codes.
- **A loop-back plug on a port with the hardware handshake** can stop for good, once a reader falls
  so far behind that the driver has no room: the port takes its RTS off, which is its own CTS, so it
  stops sending, and a driver that has been told to send no more sends no "has again" either. That
  is SGI's own code on both sides; the RS-232 names without the handshake have no such trouble.

**Where a port leads** ([host/serial.asm](../host/serial.asm)):

- **A COM port** follows the guest: rate, bits, parity, stop bits, RTS, DTR and a break; its CTS and
  its carrier go back. With the hardware handshake Windows' driver stops at CTS too, at the very
  character.
- **A pipe** is made by B2R, for one program at a time and only on this computer
  (`PIPE_REJECT_REMOTE_CLIENTS`). The port has a carrier and CTS while a program has it open. While
  the guest has RTS off nothing is read from it, so what the program writes waits, and nothing is
  lost. What is sent while nobody has it open is gone.
- **A loop** joins the port's lines: RTS to CTS, DTR to the carrier.
- **Nothing**: a port without `--aso-port` has no carrier and hears nothing; what is sent is gone.

## Time

Both halves run on the device clock, as the IO4's other devices do ([timing.md](timing.md)). The
serial half's next millisecond is due at a stated time (`asoser_due`), and the sound's pointers are
worked out when they are looked at.

IRIX's sound driver hangs on the clock chip's interrupt every 0.98 ms, so it showed a fault of the
CPUs' threads: while every CPU slept the system thread's naps, 1 ms that Windows makes 1.5 to 2,
brought that interrupt only every 2 ms, and every sound took twice its time. A nap
ends at the next thing that the IO4 has due (`sys_due`, [cpu-threads.md](cpu-threads.md)). What is
left of the delay the channels wait for ("When IRIX is late").

An idle Onyx (IRIX 6.2 with a shell on the console, 4 CPUs on threads, headless, 18 s, 2026-12-21)
takes 1.1% of one host core with the board and its program running, and 0.6% with the program stopped
or without the board. The shorter naps cost nothing that can be measured: IRIX 6.5.22 idle on 24 CPUs
takes 1.5% before and after.

## Checked

On 2026-12-20 and 21, without a window unless one is named. IRIX 6.2 had aso 1.2, aso_audio 1.2 and
patch 3484, and IRIX 6.5.22 aso 1.3, aso_audio 1.3 and its update. With 4 CPUs on threads and 256
MB unless others are named:

- **SGI's own test** of the DANG, `dang_regtest` of the field ide: passes.
- **Sound into a file**, compared with its source sample by sample. Of nine sounds of IRIX's own
  desktop (`soundscheme`), one and two channels, eight are whole on either IRIX, and one misses its
  last 1.8 ms. On 6.5.22 eleven sounds at nine rates from 8 to 48 kHz, in two guests at once: whole
  but for up to 1.6 ms at the end, and but for the two after 24 and 11.025 kHz.
- **With the CPUs busy**, six programs that only compute on the four CPUs: twelve sounds of 1.5 s on
  6.2 and eleven on 6.5.22, each whole.
- **24 CPUs at 250 MHz with 16 GiB**, IRIX 6.5.22: eight sounds at seven rates are whole but for up
  to 1.5 ms at the end, and all six ports at once pass their files.
- **On a disk in daily use**, with that machine, one RealityEngine2 pipe and the network: nine
  sounds of the desktop (whole but for up to 0.7 ms at the end), the six ports with a sound, and the
  desktop's sounds for a folder and a program, as root and as guest.
- **On the IP25** ([ip25.md](ip25.md)), IRIX 6.5.22 with 24 CPUs, 16 GiB, one RealityEngine2 pipe
  and the network (2026-12-22): six sounds of the desktop whole, a 48 kHz file whole but
  for its last 0.2 ms, all six ports at once at 38,400 baud with 20,000 bytes each the same, and the
  desktop's sound for a program, as root and as guest.
- **In a window, by ear** (Ty): a session of 13.6 minutes on that disk (2026-12-21), with MIDI files
  and a song in SGI's player: no gap by the emulator's count, two periods played slower, and at the
  end a margin of 1.25 ms to Windows' period of 10.
- **Sound to Windows**, with silence for the samples: on 6.2 24 CPUs at work and all six ports busy,
  20 s in 20.03 s without a gap; on 6.5.22 13.5 s without one. The exclusive mode with periods of 3
  ms: on 6.2 without a gap; on 6.5.22 two runs of 4.5 s, one of them with one gap.
- **`recordaiff`** makes a file as long as was asked for, silent.
- **The ports**: files of 300 to 20,000 bytes through a loop-back plug, RS-232 and RS-422 names, one
  port and all six at once, also while a sound plays: the same. On 6.2 at 300 to 38,400 baud, on
  6.5.22 at 300 to 115,200. Over a pipe, on either: a login, `^S` and `^Q`, and 20,000 bytes each
  way with the hardware handshake while the guest didn't read for 4 s: the program that wrote was
  held back, and nothing was lost.
- **A restart of IRIX** with the board, on either: its program starts again, sound and ports work.
- **The other machines**, which can't have the board: IRIX 6.2 on the Crimson and 5.3 on a Power
  Series start, log in and read their disks.
- **Without Windows and without IRIX**, in `build.ps1 -Test`:
  - [test/onyxtest.py](../test/onyxtest.py) plays the drivers: the DANG's registers and time-outs;
    twelve random kinds of sound, the pointers against the time and against what was heard, every
    sample; 6.5's way with the ring, with interrupts that come up to 150 ms late; the serial half
    with every block of the tables above, the rates by the time they take.
  - [test/soundtest.py](../test/soundtest.py) plays Windows, with outputs whose clocks differ, that
    come late, go away or are taken: 15 tests, 7 s.
  - [test/serialtest.py](../test/serialtest.py) plays a COM port, and the program at the other end
    of real pipes.

## Open questions

- **22.05 kHz after 24, and 12 after 11.025, on IRIX 6.5**: whether a real board plays them ("A
  generator that changes its clock").
- **How it sounds on IRIX 6.2.** Nobody has listened there yet.
- **What the hardware gives where it doesn't matter to IRIX**: a read that nobody answers, the logic
  chips' and HAL2's revisions, the volume's curve (taken as linear).

## Sources

- **SGI's manuals:** the Audio/Serial Option User's Guide (007-2645-001, from Ty) and the
  installation instructions (108-0134-001); an article about the board in SGI's Developer News,
  January/February 1996; the SGI audio FAQ, question 17.
- **The CD for IRIX 6.5:** the list of SGI's CD part numbers on terminals-wiki.org; its packages,
  from Ty.
- **SGI's drivers**, read in IDA: for IRIX 6.2 `kdsp_a2ev.o` and `kdsp.a` of aso_audio 1.2,
  `asoser.o` and the 68302s' program `prom.img` of aso 1.2; for 6.5 `a2_dd.o` of aso_audio 1.3,
  `kdsp.a` of 6.5.22's update, `asoser.o` and `prom.img` of aso 1.3, and the Indigo2's `a2_dd.o`;
  `dang_regtest` in IRIX 6.2's field ide; the IO4's PROM.
- **IRIX's headers** `sys/hal2.h`, `sys/hpc3.h` and `sys/EVEREST/dang.h`, and IRIX 6.5.5.
- **Microsoft's documentation:** "Low Latency Audio", `IAudioClient3`, "Exclusive-Mode Streams", the
  Real-Time Work Queue API.
- **The chips:** the CS4216's data sheet (the attenuation's steps).
- Related documents: [ip19.md](ip19.md), [system.md](system.md), [timing.md](timing.md),
  [cpu-threads.md](cpu-threads.md), [diagnostics.md](diagnostics.md).
