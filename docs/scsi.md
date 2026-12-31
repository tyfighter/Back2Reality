# SCSI: WD33C93A controllers and disk / CD-ROM targets

The IO3 board's two WD33C93A SCSI controllers ([sys/wd33c93.asm](../sys/wd33c93.asm)) and the disk
and CD-ROM target devices behind them, backed by memory-mapped image files
([sys/scsidev.asm](../sys/scsidev.asm)). Disks are attached by the host's `-D` option
([host/b2r.asm](../host/b2r.asm)) and CD-ROM drives by `-R`
([host/media.asm](../host/media.asm)); what goes into those drives, and how, while the machine runs
is in [files.md](files.md#cds). Every machine has them, the IRIS Crimson too.

## Status

As of 2026-12-30:

- **Modelled:** the register file, reset (command and pin), the select commands, a complete
  select-and-transfer (including pausing and resuming a data phase longer than the transfer
  count), selection timeouts on empty IDs; up to 8 targets per bus, disks or CD-ROMs backed by host
  files, with the CDBs IRIX and the PROMs send; CD-ROM drives whose discs come and go.
- **Not modelled:** programmed-I/O data transfers through the data register, disconnect and
  reselect, parity, synchronous negotiation (Open questions).
- **Checked by software:** the CPU PROM's SCSI test; the IO3 monitor's `hinv` finds the CD-ROM and
  `boot -f dksc(0,4,8)sash.IP7` runs sash; fx labels a disk; the IRIX 5.3 miniroot install (mkfs's
  654,848-byte WRITE(10) through the pause/resume path); IRIX 5.3 boots and runs multi-user from the
  disk image with the CD and transfer disks attached; ide io 10 (SCSI interrupt) passes (Ty's
  notes). On the IP17, IRIX 6.2 installs from its CDs onto a 10 GiB disk and runs from it
  ([ip17.md](ip17.md), 2026-11-14). IRIX 5.3 and 6.2 find, lock, read, eject and change discs in a
  running machine ([files.md](files.md#tests), 2026-12-15).

## Role

Each IO3 board carries two WD33C93A SCSI bus interface controllers (clover2.h: `SCSI0A_ADDR` ...
`SCSI1D_ADDR`; `IO3_REV1_ID` "2 SCSI controller"). The controller is programmed through an indirect
register file; IRIX's driver (`wd93`) and the IO3 monitor use its select-and-transfer command,
which runs a whole SCSI command (selection, identify, CDB, data, status, message) and interrupts
once at the end. Data moves by the IO board's DMA engine through the board's mapper.

## Guest interface: the controller

### Ports

| PA | Port | Read | Write |
|---|---|---|---|
| 0x17f08007 (SCSI0), 0x17f0c007 (SCSI1) | address | auxiliary status | select register n (0x00-0x1f) |
| 0x17f08107, 0x17f0c107 | data | register n | register n |

Offset 7 is byte 3 of the word, data bits 7:0 ([sys/wd33c93.asm:5-6](../sys/wd33c93.asm#L5)). The IO
board passes a write to the controller only if its byte enables include that byte; reads return
the byte in bits 7:0 ([sys/ioboard.asm:379-399](../sys/ioboard.asm#L379),
[715-737](../sys/ioboard.asm#L715)).

### Auxiliary status (address port read)

| Bit | wd93.h | Model |
|---|---|---|
| 7 | `AUX_INT` interrupt pending | set at command completion; cleared by reading the SCSI status register |
| 6 | `AUX_LCI` last command ignored | set when a command is written while INT or CIP is set; cleared by the next accepted command or by reading SCSI status |
| 5 | `AUX_BSY` | set with CIP |
| 4 | `AUX_CIP` command in progress | set from command start to completion |
| 1 | `AUX_PE` parity error | never set |
| 0 | `AUX_DBR` data buffer ready | never set (no programmed I/O) |

### Registers

Numbers and names from wd93.h (`WD93ID` ... `WD93DATA`):

| Reg | wd93.h | Model |
|---|---|---|
| 00 | own ID (`WD93ID`) | stored; bit 3 (EAF, advanced features) selects the reset status 01h |
| 01 | control | stored |
| 02 | timeout (`WD93TOUT`) | stored; selection timeout = value × 8 ms (0 counts as 1) |
| 03-0e | CDB bytes 1-12 (`WD93C1`..`WD93C12`) | the CDB a select-and-transfer sends |
| 0f | target LUN | LUN for the command (bits 2:0); after completion, the target's status byte |
| 10 | command phase | set by the model: 46h paused in data, 60h complete; read on resumption (>= 44h) |
| 11 | synchronous transfer | stored |
| 12-14 | transfer count (MSB..LSB) | DMA limit; decremented by what moved |
| 15 | destination ID | target (bits 2:0) |
| 16 | source ID | stored |
| 17 | SCSI status | the completion status; reading it clears INT and LCI |
| 18 | command | writing starts a command |
| 19 | data | reads 0, writes ignored (no programmed I/O) |
| 1a-1e | | stored |
| 1f | (auxiliary status alias) | reads aux status; writes ignored |

Address auto-increment: after a data-port access the register address advances (mod 32), except
for 0x18 (command), 0x19 (data) and 0x1f ([sys/wd33c93.asm:454-499](../sys/wd33c93.asm#L454),
[498-529](../sys/wd33c93.asm#L498)). While the master reset pin is asserted, data-port writes are
ignored.

### Commands

The command byte's bit 7 (single-byte transfer) is ignored; the rest selects
([sys/wd33c93.asm:530-600](../sys/wd33c93.asm#L530)). Command names are wd93.h's:

| Code | wd93.h | Model | SCSI status at completion |
|---|---|---|---|
| 00 | `C93RESET` | 20 us; drops a paused data phase | 00h, or 01h if own-ID bit 3 (EAF) is set ("reset with advanced features") |
| 01-05 | abort, assert ATN, negate ACK, disconnect, reselect | immediate, no interrupt (**GUESS**) | none |
| 06, 07 | select with / without ATN | target present: 20 us (**GUESS**: "not used by the monitor's driver") | 11h (`ST_SELECT`) |
| 08, 09 | select (with / without ATN) and transfer | target present: the whole command (below) | 16h, or 48h / 49h on a pause |
| 06-09 | to an absent target | after reg 02 × 8 ms | 42h (`ST_TIMEOUT`) |
| 10 | (set IDI, per the code) | immediate, no interrupt (**GUESS**) | none |
| other | | 20 us | 41h (GUESS, meant as "invalid command"; see Open questions) |

A command written while INT or CIP is set is ignored and sets LCI. Every command byte written is
logged ("scsiN: command XX") when `TRACE_DEV` (`-t`) or `TRACE_UNKNOWN` (on unless `-q`) is set,
so by default.

Completion: `start` records the status and a completion cycle, sets CIP and BSY; `scsi_poll`
completes the command when the controllers' time reaches it: CIP and BSY clear, INT sets, register
17 = the status (`complete`, [sys/wd33c93.asm:183-191](../sys/wd33c93.asm#L183)). `scsi_poll` runs
before every port access, and `scsi_tick` for both chips from `io_tick` after every round, so the
guest sees completion when it polls the aux status or within one round. The controllers' time
(`scsi_now`) is CPU 0's cycles even when the other devices run on host time ([system.md](system.md)
4.1), and with the CPUs on threads the device clock when that goes faster: the guest doesn't read it
as a clock, and a disk faster than real is welcome. While a command is in progress (`scsi_pending`)
the host doesn't nap (`dev_wait`, [system.md](system.md) 3.7).

### Select-and-transfer

`sat` ([sys/wd33c93.asm:252-368](../sys/wd33c93.asm#L252)), for a present target with destination
ID = register 15:

1. **New command or resumption.** It is a resumption if a data phase is left over (`xleft` != 0) for
   the same target and register 10 (command phase) is >= 44h. Otherwise it is a new command:
   `sdev_exec(ctl, target, LUN = reg 0f & 7, CDB = regs 03-0e)` returns the status byte, the data
   direction, the length and a host buffer (`g_sx`), which the controller keeps (`xptr`, `xleft`,
   `xtotal`, `xdir`, `xstatus`).
2. **Data phase.** `n = min(xleft, transfer count)` bytes move by `io_scsi_dma(ctl, xptr, n,
   into_memory = (dir == in))`; `xptr` and `xleft` advance, and the transfer count (regs 12-14)
   becomes `count - n`. Selection, identify and the CDB take no time and leave no trace in the
   registers.
3. **Pause** if the target still wants data (`xleft` > 0): register 10 = 46h (`PH_DATA`, "Data
   transfer completed"), SCSI status 48h for data out, 49h for data in. The driver maps the next 64
   pages, reloads the count, sets register 10 to 44h / 45h and issues select-and-transfer again,
   which resumes at step 2. **Inferred** from IRIX 5.3's `wd93intr` (0x800b6bb4): mkfs writes
   654,848 bytes in one WRITE(10) and the map holds 256 KB. That the resumption skips selection and
   the identify is a **GUESS** ([sys/wd33c93.asm:37-45](../sys/wd33c93.asm#L37)).
4. **Complete** otherwise: for a data-out command, `sdev_out_done(ctl, target, xtotal)` lets the
   target act on what arrived (MODE SELECT); register 0f = the target's status byte, register 10 =
   60h (`PH_COMPLETE`), SCSI status 16h (`ST_SATOK`).

Timing: 100 us + 8 CPU cycles per byte moved, for both pause and completion (**GUESS**,
[sys/wd33c93.asm:330-332](../sys/wd33c93.asm#L330); the delays in the run's cycles,
`scsi_clock`). A command with no data phase still completes
after 100 us. A target's CHECK CONDITION is reported the same way (status 16h, register 0f = 02h);
the driver then sends REQUEST SENSE.

### Reset

- Command 00 (above).
- Master reset pin, driven by the IO board's MODE3 bits 0x40 (SCSI0) and 0x80 (SCSI1)
  (`scsi_pin_reset`, [sys/wd33c93.asm:422-452](../sys/wd33c93.asm#L422)). Asserting it clears all
  32 registers, the aux status, the register address and any paused data phase, and drops INT.
  Releasing it starts a 20 us "command" ending in status 00h (own ID is cleared, so never 01h).
- **Its interrupt goes out later than its status** (`scsi_tick`): the status and INT can be read
  after the 20 us, and the IO board gets INT 8 ms after that (GUESS). IRIX 5.3's `wd93halt`
  (0x800b2954), which `mdboot` runs before a restart, resets both buses and polls the chips for
  their status without the lock that its interrupt handler (`wd93intr`, 0x800b3838) takes. On the
  real machine the CPU that polls has taken INT back before another CPU's handler has come as far as
  reading the chip. Here an access to it lasts as long as hundreds of instructions, so the two met
  at its one address register: "Unexpected info phase 0, state N. Resetting SCSI bus", and in one
  restart of about twenty a null pointer that stopped the machine (CONFIRMED 2026-12-30: 19 such
  messages in twelve restarts under load before, none after).
- The same pin resets the SCSI bus, and with it the targets (`sdev_reset`): a CD-ROM drive's disc is
  no longer locked in, and its blocks are 512 bytes again. INFERRED from IRIX: its `wd93_resetbus`
  sets this bit for 200 us and clears it (5.3's IP15 kernel 0x80005d2c, 6.2's IP17 kernel
  0x80004d28), and before a restart it does so to end the synchronous transfers that the devices had
  agreed to (6.5.5). Without it a guest that stopped without a shutdown would leave its CD locked in
  for the next one.

### Interrupts

INT is mirrored into `g_scsi_irq` bit n after every port access and poll (`set_irq`), a reset's 8 ms
later (above). The IO
board turns a rising INT into its levels 0 and 8 (SCSI0) or 0 and 9 (SCSI1) and sends them to the
vector's CPU over the Sync Bus ([ioboard.md](ioboard.md#interrupts-intmask-clearmask-setmask-vectors)).

## Guest interface: the targets

`sdev_exec` ([sys/scsidev.asm:241-698](../sys/scsidev.asm#L241)) handles one CDB; the results go in
`g_sx` (`sx_t`: status, direction 0 none / 1 in / 2 out, length, host pointer).

| Opcode | Command | Behaviour |
|---|---|---|
| 00 | TEST UNIT READY | GOOD; a CD-ROM drive without a disc: CHECK (Removable media) |
| 01 | REZERO UNIT | GOOD |
| 03 | REQUEST SENSE | 18-byte fixed sense (0x70, key, additional length 10, ASC, ASCQ); allocation 0 means 4 (SCSI-1); clears the sense |
| 08 / 28 | READ(6) / READ(10) | data in, straight from the image; READ(6) length 0 = 256 blocks |
| 0a / 2a | WRITE(6) / WRITE(10) | data out, straight into the image; CD-ROM: CHECK, DATA PROTECT (7) / 27h |
| 0b / 2b | SEEK(6) / SEEK(10) | GOOD |
| 12 | INQUIRY | 36 bytes (below), answered for every LUN; LUN != 0 gets peripheral qualifier/type 0x7f |
| 15 | MODE SELECT(6) | data out (parameter list, up to the allocation byte) into a buffer; parsed at completion |
| 16 / 17 | RESERVE / RELEASE | GOOD |
| 1a | MODE SENSE(6) | header + 8-byte block descriptor + pages 1, 3, 4 (or all for 0x3f) |
| 1b | START STOP UNIT | GOOD; CD-ROM: with LoEj and without Start, the disc comes out (Removable media) |
| 1d | SEND DIAGNOSTIC | GOOD |
| 1e | PREVENT ALLOW MEDIUM REMOVAL | GOOD; CD-ROM: byte 4 bit 0 locks the disc in, or lets it go |
| 25 | READ CAPACITY | last LBA and block size |
| 2f | VERIFY | GOOD |
| 35 | SYNCHRONIZE CACHE | GOOD |
| 43 | READ TOC | one data track (track 1 at address 0, control 0x14) and the lead-out (0xAA at the block count); up to 20 bytes; the MSF bit is ignored |
| 44 | READ HEADER (CD-ROM) | data mode 1 and the address asked for, as an LBA or as minutes, seconds and frames (byte 1 bit 1); up to 8 bytes |
| c4 | Toshiba's eject (CD-ROM) | the disc comes out (Removable media) |
| c9 | Toshiba's (CD-ROM) | GOOD, nothing done: `mediad` and `mount_iso9660` send it first and don't look at the answer |
| other | | CHECK CONDITION, ILLEGAL REQUEST (5) / ASC 20h |

- LUN other than 0 (except INQUIRY): CHECK, ILLEGAL REQUEST / ASC 25h.
- A transfer past the last block: CHECK, ILLEGAL REQUEST / ASC 21h.
- No unit attention after a reset: **GUESS**, firmware doesn't need one
  ([sys/scsidev.asm:19-22](../sys/scsidev.asm#L19)).
- Every read's data is also shown to the IRIX fixes, which look for kernel images' headers in it
  (`irixfix_sniff`, [sys/irixfix.asm](../sys/irixfix.asm), [irix-fixes.md](irix-fixes.md#when)); on the
  R4000 machines `irixfix_sniff` returns at once.

INQUIRY data ([sys/scsidev.asm:94-97](../sys/scsidev.asm#L94)): disk = type 0, "SEAGATE ST31200N
8648"; CD-ROM = type 5, removable, "TOSHIBA CD-ROM XM-3401TA 0283"; both ANSI version 2, response
format 2. The model names are choices made in the code, not measured from any drive.

MODE SENSE ([sys/scsidev.asm:529-610](../sys/scsidev.asm#L529)): the header's device-specific byte
has the write-protect bit (0x80) for CD-ROMs; the block descriptor gives the block count (capped at
0xffffff) and the block size. Page 1 is empty (length 10); page 3 gives 64 sectors per track and
the block size; page 4 gives cylinders = blocks / 512 and 8 heads. The geometry is made up; nothing
in the boot path checks it, and only fx looks at it ([sys/scsidev.asm:35-36](../sys/scsidev.asm#L35)).

### Block sizes

Disks use 512-byte blocks. CD-ROMs also start at 512, like the drives SGI shipped: SGI's CD volume
headers count 512-byte blocks (the IRIX 5.3 CD's whole-volume partition is 1,025,536 blocks of 512,
[sys/scsidev.asm:11-13](../sys/scsidev.asm#L11)). A MODE SELECT whose parameter list carries a
block descriptor with length 512 or 2048 switches a CD-ROM to that size (`sdev_out_done`,
[sys/scsidev.asm:696-724](../sys/scsidev.asm#L696)), which it keeps until the next one or a reset of
the bus; disks stay at 512.

### Removable media

A CD-ROM drive is there from the start, with a disc or empty, since IRIX looks for drives only when
it boots. Its disc is the host's to put in and take out (`sdev_insert`, `sdev_eject`), and the
guest's to eject and to lock in. `sdev_medium` tells the state, in sys.inc's `SDM_*` bits:

| Bit | Set | Cleared | Effect |
|---|---|---|---|
| `SDM_OUT` | no disc in the drive | by an insert | The commands that need a disc (TEST UNIT READY, REZERO, READ, WRITE, SEEK, READ CAPACITY, VERIFY, SYNCHRONIZE CACHE, READ TOC, READ HEADER, and START STOP UNIT to start or load) get CHECK, NOT READY (2) / ASC 3Ah, medium not present. The others work as ever. |
| `SDM_NEW` | by an insert | by the CHECK it causes | The next command other than INQUIRY and REQUEST SENSE gets CHECK, UNIT ATTENTION (6) / ASC 28h, medium may have changed, whatever it is. |
| `SDM_LOCK` | by PREVENT | by ALLOW, a bus reset, the disc's leaving | An eject is refused: from the guest with CHECK, ILLEGAL REQUEST (5) / ASC 53h, ASCQ 02h, medium removal prevented; from the host with `sdev_eject`'s answer 1, unless it forces it. |
| `SDM_SEEN` | by a TEST UNIT READY on an empty drive | by an insert or an eject | None in the drive: the host waits for it when it changes discs ([files.md](files.md#finding-a-disc)). |

- The guest ejects with START STOP UNIT's LoEj bit or with Toshiba's C4h; on an empty drive both are
  GOOD and do nothing. IRIX's `mediad` picks by the drive's name: for "TOSHIBA CD", C4h with byte 1 =
  1 (CONFIRMED: traced on 5.3 and 6.2; `do_eject` in IDA, 5.3 0x0040cf8c, 6.2 0x0040c5ac; 6.5.5).
- The codes are SCSI-2's. IRIX's driver names them the same way: 3Ah "Medium not present", 28h
  "Media change" (6.5.5).
- A new disc is ready at once; a real drive takes seconds to spin it up (NOT READY / 04h).
- The block length survives a change of disc (**GUESS**).
- Toshiba's C7h, with which `mount_iso9660` asks a 3401 for the disc's last session, is an unknown
  command here: CHECK, and `mount_iso9660` goes on with the first session (seen on 5.3).

## Emulator interface

wd33c93.asm:

| Symbol | Contract | Called by |
|---|---|---|
| `u32 scsi_read(u32 n, u32 port)` | port 0 aux status, 1 data | `io_read` |
| `void scsi_write(u32 n, u32 port, u32 byte)` | | `io_write` |
| `void scsi_pin_reset(u32 n, u32 asserted)` | master reset pin level, the SCSI bus's reset with it | `io_write` (MODE) |
| `void scsi_poll(u32 n)` | complete the running command if due | `io_tick`, and internally before each access |
| `u32 scsi_pending()` | non-zero while either controller has a command in progress | host `dev_wait` |
| `u32 scsi_paused(u32 n, u32 target)` | 1 while a paused data phase with the target points into its image, which must stay mapped | `media_tick` |
| `g_scsi_irq` | bit n = controller n's INT | `io_requests`, `io_update_irq` |

scsidev.asm:

| Symbol | Contract | Called by |
|---|---|---|
| `void sdev_attach(u32 ctl, u32 id, u32 type, u8 *base, u64 size)` | type 1 disk, 2 CD-ROM; block size 512; base 0: a CD-ROM drive with no disc | host `attach_image` (`-D`), `media_attach` and `media_start` (`-R`) |
| `u32 sdev_type(u32 ctl, u32 id)` | 0 = nobody there | `scsi_write` (selection) |
| `void sdev_exec(u32 ctl, u32 id, u32 lun, u8 *cdb)` | fills `g_sx` | `sat` |
| `void sdev_out_done(u32 ctl, u32 id, u32 bytes)` | the data-out phase is over | `sat` |
| `void sdev_reset(u32 ctl)` | the bus was reset | `scsi_pin_reset` |
| `u32 sdev_medium(u32 ctl, u32 id)` | `SDM_*` | `media_tick` |
| `void sdev_insert(u32 ctl, u32 id, u8 *base, u64 size)` | a disc into an empty drive | `host_do` (host/media.asm) |
| `u32 sdev_eject(u32 ctl, u32 id, u32 force)` | the disc out: 0, or 1 when the guest has locked it in and force is 0 | `host_do` |
| `g_sx` | the last command's status and data phase | `sat`, `sat_trace` |

The two controllers' state is an array `wd[2]` of `wd_t`; the targets are `devs[16]` (8 per bus).
On one host thread all of it runs on the emulator thread; with a thread per CPU the CPU threads' port
accesses and the system thread's `io_tick` hold the device lock ([cpu-threads.md](cpu-threads.md)).
Time is CPU 0's cycle count; with a thread per CPU it goes on as fast as the faster of that and the
device clock, and a command's start ends the system thread's wait (2026-12-18, `scsi_now`, `mt_work`).

## Host interface

- `-D C,ID,FILE`: a disk on controller C (0/1), target ID (0-7), read/write
  ([host/b2r.asm:49-56](../host/b2r.asm#L49)). C and ID are single digits; a malformed argument
  is a usage error ([host/b2r.asm:3657-3755](../host/b2r.asm#L3657)).
- `-R C,ID[,PATH]`: a CD-ROM drive, read only: empty, or with PATH in it, a CD image or a folder
  ([host/b2r.asm:57-61](../host/b2r.asm#L57), [files.md](files.md#cds)).
- An image is opened (`OPEN_EXISTING`, share-read), and mapped whole (`PAGE_READWRITE` +
  `FILE_MAP_WRITE` for a disk, read-only for a CD-ROM): at argument-parsing time for these options. A
  file that can't be opened or mapped then (an empty file included) is fatal (exit code 2). The image
  never grows; its size sets the block count (`size / block size`, truncated).
- `-o`, before the `-D` options it applies to: those disks are copy-on-write. The file is opened
  read-only and mapped with `PAGE_WRITECOPY` / `FILE_MAP_COPY`, so the guest's writes stay in the
  process's memory and are gone at exit; the target is still a disk. Windows counts such an image
  whole against its commit limit from the start: an Onyx with 16 GiB took 25.4 GB with an 8 GB disk
  mapped so, and 17.4 without `-o` (2026-12-21). For measured runs from the same disks every time
  ([tools/spec95/specrun.sh](../tools/spec95/specrun.sh), 2026-11-16: a fresh 14 GB copy per run
  had Defender and the backup service reading it while the run was timed). With no `-D` after it
  B2R stops with exit code 2: a disk before it would be written in place.
- Guest writes to a plain `-D` disk go into the mapping, so they reach the file through the OS page
  cache whenever it writes back; killing the emulator leaves the guest's filesystem dirty but the
  written blocks are in the file (Ty's notes record fsck fixing the filesystems at the next boot).
- `-S` (`TRACE_SCSI`): one log line per select-and-transfer, "scsiN: target T cdb XX ... count C
  phase L moved M status S" (the first 10 CDB bytes, the programmed count, the data phase the device
  wants, what the count lets through, the target's status), and "scsiN: target T resume count C
  left L" per resumption ([sys/wd33c93.asm:370-420](../sys/wd33c93.asm#L370)).

Images in use (Ty's notes; present on 2026-11-28): `imgs\812-0119-006_IRIX_5.3_Nov1994.img`
(install CD, `-R 0,4`), the 5.3 Diagnostics CD (`imgs\812-0121-007_DIAGNOSTICS_5.3.efs`),
`imgs\irix53_installed.img` and its successors (root disk, `-D 0,1`), plus transfer and /usr
disks; the IRIS Crimson's IRIX 6.2 master is `imgs\irix62_ip17.img` ([ip17.md](ip17.md)). See
[tools.md](tools.md) for building disk images.

## Evidence

| Claim | Class |
|---|---|
| Port addresses | Known (clover2.h) |
| Register numbers, phases 44h/45h/46h/60h, status 00h/11h/16h/42h, aux bits | Known (wd93.h) |
| 48h = data out, 49h = data in for the pause | Inferred from IRIX `wd93intr`; wd93.h names them `ST_UNEX_RDATA` "Unexpected receive data phase" and `ST_UNEX_SDATA` "Unexpected send data phase" |
| Timeout = reg 02 × 8 ms | GUESS in the code ("the period formula with a 10 MHz chip clock"); wd93.h's `T93SATN` comment, "~250 ms @ 8 ms per tick (for 10MHz)", is consistent with it |
| 01h reset status with EAF | code comment, no source given |
| Command and completion delays | GUESS |
| Resumption without reselection | GUESS |
| Plain select (06/07) to a present target completing 11h | GUESS |
| Abort/disconnect/set-IDI immediate, no interrupt | GUESS |
| No unit attention after a reset | GUESS |
| The reset pin resets the bus and the targets | Inferred from IRIX's `wd93_resetbus` (Reset) |
| An empty drive's NOT READY / 3Ah, a new disc's UNIT ATTENTION / 28h, a locked one's 5 / 53h / 02h | SCSI-2 (general knowledge); 3Ah and 28h named so in IRIX's driver; `mediad` finds, locks and ejects discs on 5.3 and 6.2 with them (2026-12-15) |
| Toshiba's C4h ejects | Confirmed for what IRIX sends and expects (Removable media) |
| The block length survives a change of disc | GUESS |
| DMA through 64 mapper entries per controller | Inferred from the IO3 monitor; clover2.h map ([ioboard.md](ioboard.md#scsi-dma-io_scsi_dma)) |

## Open questions

- **Status 41h.** The code completes unknown commands with 41h, meant as "invalid command" and
  labelled GUESS; wd93.h defines 0x41 as `ST_UNEXPDISC`, "An unexpected disconnect". (From general
  knowledge of the WD33C93, not a document in the repo: invalid command is 40h.) Nothing seen so
  far sends an unknown command.
- Command 10h is treated as "set IDI"; wd93.h does not list 10h. Disconnect/reselect, the data
  register, programmed I/O, parity, synchronous negotiation and the 93B queue tag register are not
  modelled; a target never disconnects.
- `DMA_READFLAG` in `dma_lo` is ignored: the direction comes from the target's data phase.
- Mode page 4 is returned for CD-ROMs too; INQUIRY answers every LUN of a present target.
- What a real XM-3401TA does where the model guesses: the block length after a change of disc, the
  time a new disc needs, C7h's answer.

## Sources

- [sys/wd33c93.asm](../sys/wd33c93.asm): the controllers: registers, commands, select-and-transfer,
  interrupts.
- [sys/scsidev.asm](../sys/scsidev.asm): the targets: CDB execution, sense data, block sizes, the
  CD-ROM drives' discs. [test/cdromtest.asm](../test/cdromtest.asm) checks a drive's answers, command
  by command (`build.ps1 -Test`).
- [sys/ioboard.asm](../sys/ioboard.asm): the ports, the reset pins (MODE3), the DMA engine
  (`io_scsi_dma`) and the interrupt levels ([ioboard.md](ioboard.md)).
- [host/b2r.asm](../host/b2r.asm): `-D` / `-o` (`attach_image`), `-S`;
  [host/media.asm](../host/media.asm): `-R`.
- IRIX 5.3's `sys/wd93.h`: register numbers, chip commands, status codes,
  phases, auxiliary status bits; `clover2.h`: port addresses, the reset bits.
- IRIX 6.5.5: its SCSI drivers, `mediad` and `mount_iso9660`.
