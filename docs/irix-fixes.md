# IRIX fixes: IRIX's own bugs, fixed in guest memory

[sys/irixfix.asm](../sys/irixfix.asm) fixes known bugs in IRIX's own code as a kernel starts, and
puts a faster routine in the place of a slow one. It rewrites a few instruction words in guest RAM
and never touches a disk: the disks keep SGI's files as inst installed them. It is on by default, on
the R3000's fast core, the IP17, the IP19 and the IP25; `-x` turns it off. This document has how a
fix is found and put in, then each bug with IRIX's code, the fix and the evidence.

## Status

| Kernel | Machine | Fixes |
|---|---|---|
| IRIX 5.3, IP5 | Power Series | `venice-deact`, the driver's five other wake-ups, `fastclock-boot` |
| The installer's own kernel on the IRIX 5.3 CD | Power Series | `fastclock-boot`, `venice-idma`, `installer-cpus` |
| IRIX 6.2, IP17 | Crimson | `pipe1-3way` (with two pipes), `texture-lists`, `gemem-exit` |
| IRIX 6.5.22, IP19 and IP25 | Onyx | `texture-lists`, `imon-open`, the driver's six wake-ups |

All are found and applied at every boot of those releases' own files. The accurate R3000 core (`-a`,
and the boot PROM's phase before the switch to the fast core) has no hook for them and runs SGI's
code as loaded. Nothing in the hardware model of a machine SGI sold depends on them: with `-x` the
guest runs SGI's code exactly as loaded. (The second pipe's 3-way page that `pipe1-3way` has IRIX
use is B2R's own: [re-pipes.md](re-pipes.md#gl-on-a-crimsons-second-pipe).)

`-x` also turns off the cores' IRIX-specific help: IRIX's TLB refills done natively
([irix-tlb.md](irix-tlb.md); [sys/irixr4k.asm](../sys/irixr4k.asm),
[sys/irixr10k.asm](../sys/irixr10k.asm)), kept translations, and the FPU's E exception answered with
the IEEE result, as IRIX's own emulation of it gives ([r4k.md](r4k.md)). All parts of B2R that know
IRIX:

| Part | What it does | Turned off by |
|---|---|---|
| [sys/irixfix.asm](../sys/irixfix.asm) | These fixes; IRIX 5.3's refill handler for the R3000's fast core ([irix-tlb.md](irix-tlb.md)) | `-x` |
| [sys/irixcur.asm](../sys/irixcur.asm) | IRIX's cursor drawn where the kernel has it at each present ([irix-cursor.md](irix-cursor.md)) | `-m` |
| [sys/irixr4k.asm](../sys/irixr4k.asm) | IRIX's R4000 TLB refills done natively, with kept translations: 6.2's on the IP17 and 6.5's on the IP19; with them the FPU's IEEE results | `-x` (kept translations also `-d`) |
| [sys/irixr10k.asm](../sys/irixr10k.asm) | The same for IRIX 6.5 on the IP25, whose handlers are other ones ([ip25.md](ip25.md)) | The same |
| [gfx/cp.asm](../gfx/cp.asm), [gfx/i860jit.asm](../gfx/i860jit.asm), [gfx/raster.asm](../gfx/raster.asm) | IRIX 6.2's depth copies into texture memory skipped ("Depth copies into texture memory") | Off unless `-J` |

## Decisions

- IRIX's own bugs are fixed in guest memory as a kernel starts, instead of inst patches carrying
  SGI's files; the disks are never changed (Ty, 2026-11-11).
- IRIX-specific emulation is accepted for speed (Ty, 2026-11-11; sys/irixr4k.asm's header).
- What depends on a kernel recognises its code and leaves a kernel alone that it doesn't know:
  people patch their disks (Ty, 2026-11-29).

## The fixes

| Name | The bug | Where | Words |
|---|---|---|---|
| `venice-pickfeed`, `venice-idma`, `venice-deact`, `venice-heavy`, `venice-page`, `venice-vcstage` | The RealityEngine's driver wakes a program before it cancels that program's watchdog; a program that is back at once has its new one cancelled, and may sleep for good ("Woken before the watchdog is cancelled") | IP5 `venice.o` (base 5.3 and patch SG0000918); 6.5.22's IP19 and IP25 ones | 7 to 16; two `jal`s among them |
| `gemem-exit` | A program that ends while its GE memory is still being stored has its record freed, and the GEs' "store complete" message then panics the kernel ("GE memory still being stored at a program's end") | IP17 `venice.o`, `venice_gemem_destroy` (6.2's, its patches SG0001442, 1702 and 2739, and 6.3's) | 20; two `jal`s compared by opcode only; the 25 of the routine it calls must be there too |
| `pipe1-3way` | On a Crimson with two pipes, GL programs' 3-way words for the second go to the first ([re-pipes.md](re-pipes.md#gl-on-a-crimsons-second-pipe)) | IP17 `venice.o`, `venice_edtinit` (the same five drivers) | 10; two `jal`s compared by opcode only |
| `fastclock-boot` | On an IO3 board the fast clock starts late, inside the gang scheduler's lock: some programs of several processes deadlock the machine about one boot in two ("The fast clock and the gang scheduler") | IP5 `kernel.o` `.text` 0x18160, `initmasterpda` + 0xb8 (patch SG0002185, and base 5.3) | 7 |
| `imon-open` | The kernel switches its file monitor on before the monitor's routines are there: another CPU that looks a file up at that moment jumps to address 0, and the kernel panics ("The file monitor's hooks") | `imonopen` in 6.5.22's IP19 and IP25 kernels | 15 and 41; the `lui`s and `daddiu`s with a piece of an address by their upper half only |
| `installer-cpus` | IRIX 5.3's installer loses the news that a child has ended, on a machine with several CPUs, and waits for good ("The installer's lost signal") | `joinRunq` and `kickidleRunq` in the installer's own kernel, and only there | 7 and 7 |
| `texture-lists` | No bug, only slow: every bind of textures searches the board's list from the start for each of the program's textures ("The search of a board's textures") | `venice.o`, the routine `venice_texturebind` calls: the IP19's and the IP25's (6.5.22: the same words) and the IP17's (6.2) | 51 and 59: all compared |

## How a fix is found

A fix is a sequence of words as SGI shipped them and as fixed, with a mask per word (`kf_t`). A
word compared in full is replaced. A word compared only in part keeps SGI's bits; a `jal` needs
that, because its target field differs from one link of `/unix` to the next. So only its opcode
is compared, and the word stays as the link made it. The same goes for an instruction that has a
piece of an address in it.

Each fix is searched for in the image's whole text (on the R4000 machines, in the code around one
instruction: "When"):
- **The shipped words, found once:** the fixed words are written to RAM, and `r3k_fx_written` (the
  R4000's `r4k_written`) has any decoded copy decoded again.
- **Found more than once:** nothing is written, and the log says how many.
- **Not found:** if the fixed words are there instead, the image needed nothing (a kernel built
  with the fix). Otherwise the image doesn't have that code: sash, or another kernel.

A fix whose calls change places can't leave the `jal`s where they stand. It has no masks
(`kf_t.mask` 0): each `jal` is compared by its opcode and every other word in full, and a `jal` among
the fixed words says which of SGI's words goes there, by its number in the fix from 1. A
`jal`'s target is the same wherever it stands.

Fixed words that call a routine of IRIX's which SGI's words don't call have no `jal` of the link's to
keep. They call it by its distance (`bal`), which is the same in every link if both are in one file. The
fix names that distance and the routine's words (`kf_t.by`, `.byw`), and nothing is written unless
they are there: a `jal` among them is compared by its opcode, the rest in full.

Nothing names a file, a disk block or a symbol: the code identifies itself. So the filesystem,
EFS here and XFS on the Crimson and Onyx, never matters, and neither does where the link put the
code.

## When

`irixfix_sniff` ([sys/irixfix.asm](../sys/irixfix.asm)) remembers the headers of every kernel image
a SCSI READ returns (sash, `/unix`). When the fast core fetches from the page holding such an
image's entry point and has no decoded copy of it (sash's jump to the kernel), its page hook calls
`irixfix_page`. At that moment the image's text is all in RAM and none of it has run.

- **Kernel images.** The emulator never sees `/unix` as a file, and its headers aren't loaded into RAM,
  but sash (or the PROM) reads them from disk. So `sys/scsidev.asm` hands every READ's data to
  `irixfix_sniff`, which looks at the start of each 512-byte block for:
  - a MIPS ECOFF header: big-endian `f_magic` 0x0160 / 0x0162, `f_opthdr` 56, a.out magic
    0407 / 0410 / 0413; `tsize` at 24, `entry` at 36, `text_start` at 40 (`aouthdr.h`);
  - an ELF32 big-endian `ET_EXEC` `EM_MIPS` header: the executable `PT_LOAD` that holds `e_entry`.

  It keeps the last 8 (`KH_MAX`) whose text is in kseg0 (at most 64 MiB, the entry inside).
- **The installer's kernel** is told from an installed one by its arguments, whose addresses are in
  `$a1` as it starts: what the PROM's "Install System Software" starts has a `tapedevice=` among
  them. `installer-cpus` is looked for only then.
- **Another boot in the same run** (a reboot, or inst's relink and reboot) wouldn't decode the
  entry page afresh by itself: the PROM's RAM clear and sash's load only mark its words stale. So
  when `irixfix_sniff` remembers an image whose entry page is still decoded, every decoded page is
  dropped at the next safe point: under `-M` at the CPU threads' barrier (`fx_ctx_t.flush_req`), on
  one thread by the run loop between rounds (`g_kfix_flush`).
- **While IRIX is up** a kernel image on a disk is a file like another. `irixfix_sniff` looks at
  nothing then, and forgets the headers it has, which makes the next boot's new ones. It takes IRIX
  to be up while CPU 0's 8254 goes by the host's time: from the first tick that IRIX acknowledges
  until the PROM programs the chip again ([timing.md](timing.md)). (With the devices on cycle time
  it never does, and a read of the raw disk drops every decoded page at each image it passes.)
- **The switch to the fast core** normally comes while sash runs (CPU 0 has cleared Status.BEV
  and run from kseg0 for 256 rounds, `FAST_ROUNDS`). If it came after the jump to the kernel,
  `irixfix_attach` looks at the image CPU 0 runs in at the switch, after the L2s are written back.
  That is too late for code that has already run in that boot.
- **The accurate core** (`-a`, and the PROM phase before the switch) has no page hook and runs
  SGI's code as loaded.
- **The R4000 machines and the IP25** have no page hook and no image ring. The fixes in the
  RealityEngine's driver are looked for as it finds its board, before any program draws
  (`irixfix_board`). The module is assembled once for the IP17 and once for the Onyx:
  - **on the IP17** when a CPU reads the `BOARD_ID` of a pipe's slot (sys/mpg.asm `mpg_read`), as the
    driver's `venice_edtinit` does for each pipe: `texture-lists` and `gemem-exit` go with the first
    pipe's, `pipe1-3way` with the second's, so without a second pipe that one isn't looked for;
  - **on the IP19 and the IP25** when a CPU writes the RealityEngine2's interrupt destination, as the
    driver does when it sets its board up (sys/io4.asm `io4_write_word`): `texture-lists` and the
    wake-ups. Both machines' words are looked for, and only its own are there.

  The code for 256 KiB to either side of that instruction is looked at (`KF_SPAN`), if the
  instruction is a kernel's in RAM. So it makes no difference where the link put the words. When
  something else touches those registers (the PROM, a diagnostic, the driver a second time) nothing
  is found, and nothing happens.
- **The Onyx's fix in the kernel itself** (`imon-open`) doesn't wait for a graphics driver, which a
  machine may not have. The first 8 MiB of memory (`KF_KERNEL`), where the kernel is, are looked
  through once a boot, when the kernel's clock first runs (`irixfix_kernel`, called by
  host/b2r.asm `onyx_mode`; sys/ip19.asm `ip19_os`: CPU 0 has the timer's interrupt on, on vectors
  of its own). No program runs yet, and with `-M` the CPUs' threads start after it.

## The log

One line per image, from the host side (`irixfix_tick`), since the page hook runs on CPU threads
under `-M`, which must not log. The lines the module writes:

| line | when |
|---|---|
| `irixfix: on: IRIX's own bugs are fixed in memory as a kernel starts, and its TLB refills are done natively (-x: off; docs/irix-fixes.md, docs/irix-tlb.md)` | the switch to the fast core |
| `irixfix: off (-x): kernels run as loaded, and refill their own TLB` | the same, with `-x` |
| `irixfix: image A-B: nothing to fix` | an image without the code of any fix |
| `irixfix: image A-B: NAME fixed at VA; NAME already fixed at VA; NAME found N times: left as it is` | one entry per fix found in some form |
| `irixfix: code A-B: NAME fixed at VA` (or `found N times: left as it is`, or `found, but not the routine it calls: left as it is, at VA`) | the R4000 machines and the IP25, as the driver finds its board, and the Onyx's kernel as its clock starts; on the Onyx A, B and VA are physical addresses. Nothing is logged when nothing is found there |

For example, sash on a Power Series, then the kernel of IRIX 5.3's CD as the installer starts:

    irixfix: image 80700000-8072cb10: nothing to fix irixfix: image 8001b000-8017f1d0:
    fastclock-boot fixed at 80032550; venice-idma fixed at 8016ec54; installer-cpus fixed at
    801346b0; installer-cpus fixed at 80135074

## Woken before the watchdog is cancelled

`venice.o`, the RealityEngine driver, has a program that waits for the pipe arm a watchdog first, of
60 s (from 6.2 on 15 s for a cursor or a gamma table). When the pipe answers, the interrupt's
handler wakes the program and only then cancels the watchdog, by an id noted beside the semaphore.
On a machine with several CPUs the woken program can be back by then with its next wait and its next
watchdog. The handler cancels that one instead, and clears its id. After one kind of wait, the
"pickfeed" that ends a `glFinish` or a change of a texture's format, the next answer then wakes
nobody: the program sleeps for good and can't be killed. After the others the old watchdog is left
behind, and goes off 60 s after its start: if a program waits in that place at that moment, the
driver takes the pipe for dead, resets it and kills who draws; if the context was freed meanwhile,
the kernel faults in its interrupt handler.

Not every watchdog ends the pipe (CONFIRMED 2027-01-01 from `venice_timeout`, 5.3's, 6.2's and
6.5.22's). Those of the FIFO, a context, an input DMA, a pickfeed and the cursor or gamma table do;
those of a retrace, the heap, a diagnostic program and VENICE_DMAREAD only release who waits. The
one other thing that ends a pipe is an overflow of its FIFO.

SGI never fixed it for these machines: 6.5.22 is the last release for the IP19 and the IP25. IRIX
6.2 on the Crimson has the same order (`venice_gef_intr`, at 0x80185318), but one CPU, on which the
woken program can't run before the handler is done.

### How a program is lost

A wait for the "pickfeed", in 5.3's names (`venice_finish_pickfeed`, 0x8013bb4c; offsets in the
record of the wait):

1. `timeout(venice_timeout, ..., 60 s, 7, record)`, and its id into +0x24;
2. the command into the pipe's FIFO, with the CPU's number, the message wanted (5) and the record's
   address;
3. `psema(record + 0x14)` at a priority no signal interrupts.

The GEs answer with the message `VENICE_GEF_INTR_PICKFEED`. Its handler (`venice_gef_intr`,
0x80140ec8), under the board's lock:

1. notes the answer, and gives the GEs their mailbox back;
2. leaves if the id at +0x24 is 0: the watchdog has gone off, and has woken the program itself;
3. `vsema(record + 0x14)`;
4. `untimeout` of the id at +0x24, and 0 into +0x24.

The program's side takes no lock. Woken by step 3 on another CPU, it can return from the call, make
the next one and store the new watchdog's id before step 4 of the old answer. Step 4 then cancels
the new watchdog and clears its id. The new answer's step 2 finds 0 and leaves. Nothing else wakes
the program: its watchdog is cancelled too.

The other handlers have the same order, but wake the program whatever the id is: there the old
watchdog is left behind.

On a real machine step 4 follows step 3 within microseconds, and a program needs far longer to come
back (INFERRED from the code; whether one ever lost the race can't be checked). With a host thread
per guest CPU ([cpu-threads.md](cpu-threads.md)) the host can take a CPU's thread away between the
two for as long as it likes, the likelier the more there is to do.

Without the fixes the live 3D load on the 4D/480 lost X in one run of two to four; four 4D/480s of
14 that loaded a game's maps, six and eight at a time on one computer, stood still within three
minutes, the program asleep in `psema` under `venice_finish_pickfeed`, its semaphore's count -1 and
the id beside it
0. With them no run has been lost: 24 such machines, eight at a time, and twelve runs of the 3D
   load. On the Onyx it hasn't been seen (CONFIRMED for the 4D/480, 2026-11-08 to 2026-12-24).

### The handlers

A fix is named after the pipe's message in SGI's `sys/venice.h`. Offsets are the semaphore's and the
id's in their record; the places are in `venice.o` for 6.5.22, and in the RealityEngine disks'
`/unix` for 5.3.

| fix | what the program waits for | 5.3, IP5 | 6.5.22, IP25 | 6.5.22, IP19 |
|---|---|---|---|---|
| `venice-pickfeed` | a finish, or a texture's format | +0x14, +0x24 at 0x80140f14 | +0x20, +0x30 at 0xafdc | the same, at 0xb9f0 |
| `venice-idma` | a DMA to the pipe (textures, pixels) | +0x41c, +0x42c at 0x8013fdfc (`venice_idma_intr`) | +0x490, +0x4a0 at 0xad84 | at 0xb778 |
| `venice-deact` | its context off the pipe, so that it can come back | +0x164, +0x174 at 0x80140dd8 ("The deactivation in 5.3") | +0x1b0, +0x1c0 at 0xb11c | at 0xbb40 |
| `venice-heavy` | its context's whole state stored or loaded | +0x138, +0x148 at 0x80140e60 | +0x178, +0x188 at 0xb08c | at 0xbaa8 |
| `venice-page` | a page of GE memory stored | +0x1d4, +0x1e4 at 0x80140ea0 | +0x250, +0x260 at 0xaeb0 | at 0xb8b4 |
| `venice-vcstage` | a cursor or a gamma table loaded | +0x14c, +0x15c at 0x80140f88 | +0x190, +0x1a0 at 0xaf0c | at 0xb910 |

The IP19's driver is the IP25's compiled without `daddiu`, which an early R4000 gets wrong; so its
words are other ones, one more in each.

### The order put right

The same steps in this order: take the id, clear it, `untimeout`, `vsema`. Whether an id of 0 is
passed on, or means that nobody waits, stays as SGI has it in each handler. The pickfeed's in
6.5.22's IP25 driver:

| offset | as shipped | fixed |
|---|---|---|
| +00 | `lw $a6, 0x30($s2)` | `lw $a0, 0x30($s2)` |
| +04 | `beqz $a6, +20` | `beqz $a0, +20` |
| +08 | `move $s0, $v0` | `move $s0, $v0` |
| +0c | `jal vsema` | `jal untimeout` |
| +10 | `daddiu $a0, $s2, 0x20` | `sw $zero, 0x30($s2)` |
| +14 | `jal untimeout` | `jal vsema` |
| +18 | `lw $a0, 0x30($s2)` | `daddiu $a0, $s2, 0x20` |
| +1c | `sw $zero, 0x30($s2)` | `nop` |

The two calls change places, and their targets are the link's. So the fixed words name them by where
they stood: a `jal` with a small number for a target is SGI's word of that number
("How a fix is found"). All words are in
[sys/irixfix.asm](../sys/irixfix.asm), under `pickfeed53_old` and so on.

### The deactivation in 5.3

`venice.o` implements lightweight context switches. A deactivation (`deact()`) arms the watchdog,
keeps its id in the context's state at +0x174, then queues the context's save into the pipe (p.hi
15, which ends with GE command 0x014: SGI's `cp_deact_context` and `GE_DEACT_CP_CONTEXT`, both names
INFERRED through the microcode report; [re-cp.md](re-cp.md) "The context switch"). The pipe answers
with DEACT (`VENICE_GEF_INTR_DEACT`, code 2 in IRIX 5.3's `venice.h`), and the handler wakes the
process waiting to re-activate the context (`vsema(state + 0x164)`), then cancels the watchdog.

The same 16 words, reordered: the handler reads the id, zeroes it, untimeouts it, and only then
wakes the waiter. The words are at `.text` 0xa340 of patch 918's IP5 `venice.o`: the GEF interrupt's
DEACT case, after the context's save area is noted at state + 0x160. `jal` is SGI's word, kept where
it is.

| offset | as shipped | fixed | the fixed word |
|---|---|---|---|
| +00 | 8fa30070 | 8fa30070 | `lw $v1, 0x70($sp)`: the context's state |
| +04 | 00000000 | 10000005 | `b +1c` |
| +08 | ac620160 | 00000000 | `nop` |
| +0c | `jal` | `jal` | `jal vsema` |
| +10 | 24640164 | 24640164 | `addiu $a0, $v1, 0x164`: the waiter's semaphore |
| +14 | 8fa30070 | 100000b2 | `b out` (SGI's: `.text` 0xa620) |
| +18 | 00000000 | 00000000 | `nop` |
| +1c | 8c640174 | 8c640174 | `lw $a0, 0x174($v1)`: the watchdog's id... |
| +20 | 00000000 | ac620160 | `sw $v0, 0x160($v1)` (SGI's store, in the load's delay slot) |
| +24 | 108000af | 1080fff9 | `beqz $a0, +0c` (none armed: straight to the wakeup) |
| +28 | 8fbf001c | ac600174 | `sw $zero, 0x174($v1)`: ...forgotten... |
| +2c | `jal` | `jal` | `jal untimeout`: ...cancelled |
| +30 | afa30070 | 00000000 | `nop` |
| +34 | 8fa30070 | 8fa30070 | `lw $v1, 0x70($sp)` |
| +38 | 100000a9 | 1000fff4 | `b +0c`: ...and only then the wakeup |
| +3c | ac600174 | 00000000 | `nop` |

Both `jal`s stay at their offsets, because their relocations (ECOFF JMPADDR, against `vsema` and
`untimeout`) are there; in `venice.o` their target fields are 0. The rest is PC-relative branches
within the function. So the same words are right in the archive and in any `/unix` that autoconfig
links from it, with the `jal`s as linked. (CONFIRMED: exactly those two relocations fall in the 16
words, and no other branch or jump-table entry in `venice.o` lands inside them.)

## GE memory still being stored at a program's end

The RealityEngine's Geometry Engines (GEs) have a heap in their own memory, which programs share a
page at a time. When one needs pages that another holds, IRIX has the GEs store the other's in host
memory, and a message from the GEs tells the kernel when that is done. IRIX 6.2's driver for the
Crimson goes on without waiting for the message, and a program that ends in between has the record
freed that the message's handler uses. The handler then takes a null pointer and the kernel panics,
in `vsema` with 0x1c4 as the bad address; or the GEs go on writing into memory that is somebody
else's.

Seen with SGI's own microcode (`--jit`): 4 of 9 runs of four programs at a time that load
histograms, each with many pages in the heap. The default mode (venice HLE) never did, in 104 such
programs: there the store is done as the command comes, so the message is late only by what waits in
the FIFO (INFERRED).

### What goes wrong

CONFIRMED, by the machine code of the driver with patch SG0002739 (as installed on the Crimson's
disk), and by the memory of a crashed machine. The names are SGI's own from 6.5.22's driver, which
has the same routines; 6.2's has no names for them (INFERRED from what they do and call).

1. `venice_gemem_steal_pages` takes pages from another program: it writes into the pipe's FIFO which
   pages are to be stored and where (p.hi 09, p.hi 20 with 2), sets a time-out of 60 s, and asks for
   a message when it is done (p.hi 0A with 0, 8 and the other program's index). It doesn't wait.
2. The GEs come to that when they have done what was before it in the FIFO. They store the pages
   through their output DMA, and send the message ([re-ge.md](re-ge.md) "The kernel pages the heap",
   [re-mpg.md](re-mpg.md) "The message protocol").
3. The kernel's handler for message 8 (`venice_gef_intr`) finds the other program's private record
   through the rendering node with that index (the node's + 0x48), raises the semaphore in it (+
   0x1c4) and ends the time-out (+ 0x1cc).
4. The semaphore is waited for in two places: `venice_gemem_act`, where the pages come back, and
   `venice_gemem_unlock`, where the program loses its hardware context.
5. A program that ends goes through `VENICEdestroyddrn`. `venice_gemem_destroy` frees the host
   memory of its pages, then the private record is freed and the node's pointer set to 0. Nothing
   there waits for the pipe.

If 5 comes between 1 and 3, the handler finds 0. In the dump the last message 8 in the FIFO was for
the rendering node 3, whose program had ended and whose pointer was 0.

On a real machine the gap is the time that the pipe needs for what is before the store in its FIFO,
and for the store: tens of thousands of words for a program with many pages. Nothing in the driver
keeps a program from ending within it (INFERRED: a real Crimson can crash this way). The emulator's
`--jit` mode is much slower than the hardware here, which makes the gap longer.

### What SGI did

A survey of the 194 different RealityEngine drivers in the project's collection of IRIX releases and
patches ([re-venice-files.md](re-venice-files.md)), by the calls that each routine makes
(CONFIRMED for the routines named above; the files are ELF, with names but for the IP17's):

| drivers | the wait |
|---|---|
| 6.0, 6.0.1 and three patches for 6.0.x, IP21 (5) | `venice_gemem_steal_pages` waits right behind the command (`psema`), and puts the count back (`vsema`) for the waits in the other places |
| 6.1 to 6.5.22: IP19, IP21, IP25 (147) | it waits there, and nowhere else |
| 6.2 and 6.3, IP17 (5) | never there: the bug |
| 5.0 to 5.3, and 6.1's for the IP17 (37) | ECOFF files, not surveyed; one was read ("Open questions") |

So SGI closed the gap in the 64-bit drivers from the first one on, and the IP17's 32-bit driver,
which comes from 5.3's, never got it.

### The wait added

The program that ends waits for its own stores before anything of it is freed. IRIX has a routine
for that, `venice_gemem_unlock`: for each store in the program's list a `psema` that no signal ends.
One condition: a program whose hardware context has been taken away (the node's + 0x34 is -1) must
not wait, since all of its stores were waited for as it lost the context, and each is counted once.
CONFIRMED by the kernel's code: the slot is set to -1 only behind the driver's routine that ends in
`venice_gemem_unlock`.

Putting the wait where SGI's later drivers have it would need a call where there is no room for one.
`venice_gemem_destroy` has room: a loop in it kept its variables on the stack. 20 words, from
0x80195acc on in the kernel with patch SG0002739, of which 12 change:

| offset | as shipped | fixed |
|---|---|---|
| +00 | `lw $t1, 0x1b8($t7)`: the program's pages | the same |
| +04 | `beqz $t1, +c0`: none | the same |
| +08 | `nop` | `lw $a1, 0x44($sp)`: the rendering node |
| +0c | `lw $t3, 0x3c($sp)` | `lw $s0, 0x1d0($t7)`: a list to be freed |
| +10 | `lw $t4, 0x1d0($t3)`: a list to be freed | `lh $t2, 0x34($a1)`: its hardware context |
| +14 | `beqz $t4, +40` | `bltz $t2, +20`: none |
| +18 | `sw $t4, 0x38($sp)` | `lw $a0, 0x40($sp)`: the board's record |
| +1c | `lw $t5, 0x38($sp)` | `bal venice_gemem_unlock`: **the wait** |
| +20 | `sw $t5, 0x34($sp)` | `nop` |
| +24 | `lw $t6, 0xc($t5)` | `beqz $s0, +40` |
| +28 | `lw $a0, 0x34($sp)` | `move $a0, $s0` |
| +2c | `jal kern_free` | the same |
| +30 | `sw $t6, 0x38($sp)` | `lw $s0, 0xc($s0)`: the next |
| +34 | `lw $t8, 0x38($sp)` | `b +24` |
| +38 | `bnez $t8, +1c` | `nop` |
| +3c | `nop` | the same |
| +40 | `lw $t0, 0x3c($sp)` | the same |
| +44 | `lw $a0, 0x40($sp)` | the same |
| +48 | `jal venice_gemem_free_swapped_list` | the same |
| +4c | `lw $a1, 0x1ac($t0)`: the list of the stores | the same |

The routine saves `$s0` at its start and sets it anew behind these words, so it is free here. The
two `jal`s keep the link's targets and are compared by their opcode. The call to
`venice_gemem_unlock` goes by its distance, since both routines are in one file: it begins 0x880
bytes before these words in each of the five drivers. The fix goes in only if its 25 words are there
too.

If a store's message never comes, IRIX's own time-out ends the wait: after 60 s it prints
`gemem store timed out` and raises the semaphore itself (CONFIRMED by its code).

## The fast clock and the gang scheduler

On a Power Series multiprocessor with an IO3 board, IRIX 5.3 doesn't start the fast clock at boot.
It starts it at the boot's first fast timeout, and the first gang-scheduled program arms that
timeout while it holds the gang queue's spin lock. Starting the clock moves the process to CPU 0; on
any other CPU it is switched away with the lock held, and the machine deadlocks. newton
(`/usr/demos/bin/newton`, buttonfly's "New Jello": 8 sproc processes, gang scheduled) hangs about
one boot in two without the fix, and in none of 14 with it (CONFIRMED, 2026-11-10 and 2026-11-11).
The fix makes one branch in `initmasterpda` a nop, so the fast clock starts at boot on CPU 0, as
with an IO2 board. It costs 1200 timer interrupts a second on CPU 0, as IO2 systems always had, and
nothing that could be measured ([perf-ledger.md](perf-ledger.md) section 9).

### What hangs with the clock off

Every CPU but one or two ends up spinning in `splockspl` / `splhi_relnet` on SBCC lock 0x27CA (pa
0x1e09f028), the lock of the gang queue at kseg0 0x80533158 (its word 0; the byte at +0x1c is 2,
which `GangGetq` sets when it takes the lock and clears on every one of its exits). The CPU whose
SBCC holds the lock either spins on its own lock, sits idle, or loops in `tlbclean` from a page
fault (waiting, INFERRED, for the others to answer a TLB shootdown, which they can't at `splhi`).
The serial console stops answering. In the session looked at the holder was CPU 3, with this live
call chain on its idle stack (unwound from the saved state with IDA's prologues):

    swtch -> resumeidle -> getRunq -> GangGetq          (takes the gang queue's lock)
      -> _GangGetproc -> fast_timeout -> enable_fastclock -> setmustrun -> qswtch
      -> putRunq -> _putDuty -> GangPutq -> _GangFind -> splockspl   (the same lock again)

### Why the lock is never released

The fast clock is each CPU board's 8254 timer 1 (Int4, the level `splprof` masks and `splhi`
doesn't), `fasthz` = 1200 Hz. It runs the kernel's fast timeouts.

1. **Whether it starts at boot depends on the IO board.** `timestamp_init` reads `io_rev`, the IO
   board's ID byte (0xb7fffff0; `clover2.h`: 1, 2 the IO2 revisions, 3 `IO3_REV1_ID`). On an IO2
   it sets `fastclock = 1` and counts timestamps in fast ticks; `initmasterpda` then gives the
   master CPU's PDA `PDAF_FASTCLOCK`, and `clkstart` starts the fast clock on it at boot. On an
   IO3 the timestamps come from the IO3's free-running timer (`IOTIMER_ADDR` 0xb7f44000, 16 MHz),
   `fastclock` stays 0, and the fast clock stays off.
2. **Then it starts at the first fast timeout.** `fast_timeout()`: `if (!fastclock)
   enable_fastclock()`. `enable_fastclock` begins with `setmustrun(fastclock_processor)` (CPU 0),
   which binds the current process to CPU 0 and, on any other CPU, calls `qswtch` to move it.
3. **A normal boot never sets one.** `nanosleep` and `setitimer` use fast timeouts only for
   processes at non-degrading real-time priority (`p_pri` 30 to `ndpri_lolim`) asking for a time
   that isn't a multiple of 10 ms. The other callers are profiling, `sigpoll` and the scheduler's
   disciplines.
4. **The gang scheduler sets one inside its lock.** `GangGetq` takes the gang queue's spin lock,
   and its dispatch paths call `_GangGetproc`, which sets the gang's time slice with
   `fast_timeout(_doTsend, ...)` before `GangGetq` releases the lock.

So the first gang-scheduled program after boot arms the boot's first fast timeout with the gang
queue's lock held. If that happens on CPU 0, `setmustrun` doesn't switch, the clock starts, and the
system is safe until the next boot (after newton ran clean, `fastclock` read 1). On any other CPU
the context is switched away with the lock held, and the lock is never released. (At the hang the
saved state read `io_rev` 3, `fastclock` 0, `fastclock_processor` 0, `timer_addr` 0xb7f44000.)

The code is the same in base IRIX 5.3 (Nov 1994) and in its later kernel rollups, patches SG0002185
and SG0002605 (CONFIRMED). INFERRED: a real 4D/480 with an IO3 does the same.

### The branch removed

`initmasterpda` (`kernel.o` `.text` 0x1816c, 0x8001b16c in `/unix`) skips setting
`PDAF_FASTCLOCK` when `fastclock` is 0. The fix makes that branch a nop: the master CPU always
gets the flag, so `clkstart` starts the fast clock at boot, on CPU 0, with no lock held, as with an
IO2. Timestamps still come from the IO3's timer. On an IO2 board nothing changes.

The words are at `.text` 0x18160 of patch 2185's IP5 `kernel.o` (`initmasterpda` + 0xb8,
0x8001b160 in a linked `/unix`), where the master CPU's PDA is filled in. Its flags (pda + 0x4c,
0xffffa04c) get `PDAF_FASTCLOCK` (8) only if `fastclock` is set (`$t9`, loaded at
`initmasterpda` + 0x94):

| offset | as shipped | | |
|---|---|---|---|
| +00 | ac18a04c | `sw $t8, -0x5fb4($zero)` | pda flags = 7 |
| +04 | ac00a064 | `sw $zero, -0x5f9c($zero)` | |
| +08 | ac0ea028 | `sw $t6, -0x5fd8($zero)` | |
| +0c | 13200003 | `beqz $t9, +1c` | `fastclock` 0 (an IO3): no `PDAF_FASTCLOCK`. **The fix: 00000000, a nop** |
| +10 | ac0fa020 | `sw $t7, -0x5fe0($zero)` | (the delay slot) |
| +14 | 37090008 | `ori $t1, $t8, 8` | |
| +18 | ac09a04c | `sw $t1, -0x5fb4($zero)` | pda flags = 7 \| `PDAF_FASTCLOCK` |

The seven words occur once in `.text`, and no relocation falls among them, so they are the same in
`kernel.o` and in any `/unix` linked from it.

## The file monitor's hooks

`imon` is the part of IRIX's kernel that tells the file alteration monitor (`fam`) which files
change. Whoever looks a file up in the kernel asks a flag, `imon_enabled`, and where it is set,
calls a routine through a pointer. IRIX 6.5.22's `imonopen` sets the flag before it sets the
pointers. On the first open after a boot they are still 0, so another CPU that looks a file up at
that moment jumps to address 0, and the kernel panics:

    PANIC: CPU 0: KERNEL FAULT
    PC: 0x0 ep: 0xffffffffffffb818
    EXC code:128, `Software detected SEGV '
    Bad addr: 0x0, cause: 0x10000008<CE=1>

It comes while the system's daemons start, about 25 s into the boot: `fam` is what opens
`/dev/imon`, `inetd` starts it at its first client's call (its line in `/etc/inetd.conf`), and a
client such as `mediad` looks files up at the same time. Without the fix one boot in some 450 of an
IP25 with 4 or 8 CPUs ended so; with the gap made 5 ms longer on purpose both Onyxes crashed in 3
boots of 3 without it and in none of 3 with it (CONFIRMED, 2026-12-22).

### The stores in the wrong order

SGI's header (`sys/imon.h`) has a macro for each of the three pointers, `imon_hook`,
`imon_event` and `imon_broadcast`: if the flag is set, the call is made. No lock is taken, so all
rests on the order in which `imonopen` writes. The pointers are 0 until the first open, and
`imonclose` clears the flag alone, so only a boot's first open is in danger.

CONFIRMED, by the machine code of each kernel:

| kernel | `imonopen` | its order | from the flag to the first and the last pointer |
|---|---|---|---|
| 5.3, IP15 | 0x8008cfec | hook, event, broadcast, **flag** | |
| 6.2, IP17 | 0x800275fc | hook, event, broadcast, **flag** | |
| 6.5.22, IP19 | 0xa80000000004b39c | **flag**, event, broadcast, hook | 6 and 14 instructions |
| 6.5.22, IP25 | 0xa800000000046f58 | **flag**, hook, event, broadcast | 32 and 39 instructions |

All four store under the driver's lock, which the callers don't look at. INFERRED: the source is the
same in all of them, and 6.5's compiler moved the store of the flag up. It may do that where the
flag isn't declared `volatile`, and the header doesn't declare it so.

The IP25's kernel calls through the pointers in 17 routines: every look-up of a file's inode
(`xfs_iget`, `iget`, `udf_iget`, and NFS's `make_rnode`), the start and end of programs, renaming,
unmounting.

On a real machine the gap is a fraction of a microsecond. In the emulator it can be as long as
Windows likes: a CPU's host thread may lose its processor between the two stores, while the other
CPUs go on. That makes it likelier here, not different (INFERRED).

### The flag stored last

The same stores, with the flag's last, in the delay slot of the call that releases the driver's
lock. The IP25's 41 words from 0xa80000000004704c on, of which four change:

| offset | as shipped | fixed |
|---|---|---|
| +00 | `li $a5, 1` | `li $t8, 1` |
| +04 | `sw $a5, 0($s1)`: **the flag** | `daddiu $a0, $s0, 0x220`: the lock |
| +84 | `sd $at, 0($v0)`: `imon_hook` | the same |
| +90 | `sd $a6, 0($a7)`: `imon_event` | the same |
| +98 | `daddiu $a0, $s0, 0x220`: the lock | `sd $a3, 0($a4)`: `imon_broadcast` |
| +9c | `jalr $v1`: `mutex_unlock` | the same |
| +a0 | `sd $a3, 0($a4)`: `imon_broadcast` | `sw $t8, 0($s1)`: **the flag** |

`$a5` is used again in between, so the flag's value goes to `$t8`, which nothing there uses and
which a call may destroy. The IP19's 15 words from 0xa80000000004b564 on, four changed as well:

| offset | as shipped | fixed |
|---|---|---|
| +00 | `sw $a2, 0($s1)`: **the flag** | `dsll32 $a5, 0` |
| +18 | `sd $at, 0($v0)`: `imon_event` | the same |
| +24 | `dsll32 $a5, 0` | `dadd $a5, $t0` |
| +28 | `sd $t3, 0($t8)`: `imon_broadcast` | the same |
| +30 | `dadd $a5, $t0` | `sd $a5, 0($a6)`: `imon_hook` |
| +34 | `jalr $a7`: `mutex_unlock` | the same |
| +38 | `sd $a5, 0($a6)`: `imon_hook` | `sw $a2, 0($s1)`: **the flag** |

The words that carry a piece of an address (`lui` and `daddiu`) are compared but for that piece, and
stay as the link made them.

## The installer's lost signal

IRIX 5.3's installer, `inst`, on a Power Series with several CPUs, stops for good at 78% of an
installation, in about one of three with eight CPUs. The PROM's "Install System Software" starts it
on a kernel of its own, from the CD, that runs all of the machine's CPUs.

What happens (CONFIRMED by the memory of three machines that stood still, and by records of the
scheduler):
- `inst` runs a package's commands in a child, reads its output through a pipe, and waits for it in
  `waitForChild` (`libinst.so`), in `select` with a time limit of 2 s, until its handler for SIGCLD
  has noted the child's end.
- The child's exit closes the pipe first, which wakes `inst` on another CPU, and posts SIGCLD 2 to 3
  ms later. By then `inst` is at work again. On one CPU the signal is there before `inst` runs.
- IRIX delivers a signal also at the end of a page fault. If that fault came in `inst`'s memory
  allocator, the handler, which allocates memory for its note, runs in the middle of the allocator's
  work.
- The note is lost: the child is a zombie, and `inst` waits for it for good. (That the half-done
  state of the allocator loses it is INFERRED.)

A real machine with several CPUs has the same order of events, and the same gap.

**The fix** has the installer's programs run on CPU 0 alone. The other CPUs come up, are counted,
and take interrupts and what is bound to them, but no other process, as after `mpadmin -r`. The
system that is installed is still one for all of them; with one CPU alone, IRIX would make its
kernel for one. Two places in the installer's kernel, seven words each:

| Where | As shipped | Fixed |
|---|---|---|
| `joinRunq` + 10, as a CPU comes up: its bit in the set of those that take any process | `sllv $t6, $t5, $t4` | `sltiu $t6, $t4, 1`: CPU 0's, or none |
| `kickidleRunq` + 4, + 10: the search for an idle CPU goes round from the one after `rotor`, the CPU kicked last, and leaves `rotor` itself out | `slt $at, $t1, $t0`; `move $t0, $zero` | `move $t0, $t1`; `nop`: round from the last CPU, so CPU 0 is the first looked at |

Without the second, one wake-up of eight would wait for the next clock tick, and the files take 32 s
instead of 16.

**How often** (2026-12-30): without the fix 6 of 17 installations with eight CPUs stopped; with it
none of 27 with 1, 2, 4 and 8 CPUs. IRIX 6.2 on the Crimson has one CPU, and 6.5.22's installer has
shown nothing of the kind with 4 and 8.

**In an installed IRIX 5.3** the same gap is there whenever `inst` or `swmgr` runs on several CPUs,
and nothing is changed there. `runon 0 inst` keeps it and its children on one CPU.

## The search of a board's textures

Every time a program binds textures that aren't all in texture memory, the RealityEngine's driver in
the IRIX kernel compares each of the program's textures with each place of the board's texture
memory. That takes the square of their number: with the 330 textures of a game's map some 54,000
comparisons, and 2.1 ms of its heavy frames. The fix, `texture-lists`, puts a routine in its place
that goes through the board's places once.

A program's library asks for textures with the ioctl 0x2718, `venice_texturebind`, with a list of
those it needs and doesn't know to be loaded. The driver keeps:
- for **the board**, for each of its one or two banks of texture memory, a list of *places* in the
  order of their addresses. Each has the texture that is in it, or was;
- for **each context** (a program's graphics state), a list per bank with a copy of its own places
  as its last bind left them. The downloads into part of a texture (`glTexSubImage2D`,
  `venice_subtexload`) hang on these copies, as a list of the *parts* that have changed since the
  texture was loaded whole. The driver needs them when it must load the texture again.

`venice_texturebind` finds room for what isn't loaded, taking other programs' places or the
program's own least needed ones, then calls the routine this document is about, then makes the
context's list anew as a copy of its places on the board (`save_to_process_list`), then loads what
is new. The copies carry the parts, so before they are made anew the parts must come over to the
board's places. That is all the routine does: for each of the context's textures, find the board's
place with the same context, owner and texture name, and give it the list of parts.

IRIX looks for each from the board's first place:

```
for each bank
    for each texture a of the context's list
        for each place b of the board's list, from the first
            if b's context, owner and name are a's
                b.parts = a.parts; next a
```

Both lists are in the order of the addresses, so the k-th texture is found at about the k-th place:
n(n + 1) / 2 comparisons for n textures. Each reads two cache lines of a place 256 bytes long.

CONFIRMED in both kernels' code. The names of fields and the routine are INFERRED: the driver's own
messages name `save_to_process_list`, `reserve_lamslot`, `vfree_unused_lamslots` and others of the
same file; `update_subtex_lists` is this document's name for the one that has no message.

| | IRIX 6.5.22, IP19 | IRIX 6.2, IP17 |
|---|---|---|
| the routine | unix 0xa8000000002faf24, 51 words (the same 51 in the IP25's kernel, at 0xa8000000003383c4 as the CD has it) | unix 0x8018bcd8, 59 words (compiled without optimisation) |
| called from | `venice_texturebind`, 0x2f8118: the only call | `venice_texturebind`, 0x80188264: the only call |
| the board: banks, lists | +0x944 (u32), +0xb50 (a pointer each) | +0x720, +0x920 |
| the context: its state; the lists there | +0x70; +0x38 | +0x48; +0x20 |
| a place: owner, context | +8, +0x10 | +0xc, +0x14 |
| next, previous | +0x18, +0x20 | +0x1c, +0x24 |
| the parts | +0x38 | +0x3c |
| its state | +0x54: 0 free, 1 evicted, 2 and 3 loaded, 4 reserved | the same |
| the texture's name | +0x64, +0x68 | the same |

### What goes in its place

```
for each bank
    s = the first of the context's list
    for each place b of the board's list
        if b is the context's and isn't free
            look for b's owner and name in the context's list, from s round to s
            found: b.parts = the found one's parts; s = the one behind it
```

As both lists have the same order, the next texture is nearly always the one behind the last: a
comparison a place. Only a place that isn't in the context's list costs a round of it. Those are the
textures this bind loads for the first time.

It is written for the room the shipped one has, so nothing else moves: the rest is filled with nops.
It calls nothing and uses no global pointer, and of the registers it changes the caller reads none
after it (CONFIRMED in both kernels).

### Where the two routines differ

Not at all, if each name stands on one place. A name can stand on two, and then IRIX gives the parts
to the first and leaves the second with a list from before:
- **A free place** keeps the name of the texture that was in it. Nothing reads a free place's parts:
  its list is emptied when the place is taken (`reserve_lamslot`), and the copies are made of places
  that aren't free (CONFIRMED: every read of the field in both drivers). The new routine passes free
  places over.
- **An evicted place** (state 1) of a texture that has since been loaded elsewhere. Here IRIX's
  search can miss the live one, whose later parts are then lost when it is loaded again: an old bug
  of the driver's (INFERRED from the code, not seen). The new routine gives every place that isn't
  free its texture's parts.

Measured with a game that makes textures as it goes, in its heaviest scene, the work of a frame that
99% stay within (2026-12-20): on the Onyx 16.9 ms where it was 19.1, on the Crimson 56.8 where it
was 58.4 ([perf-ledger.md](perf-ledger.md) section 35).

## Depth copies into texture memory

A depth copy into texture memory is IRIS GL's `texdef2d` with `TX_FRAMEBUFFER_SRC` after
`readsource(SRC_ZBUFFER)`: shad's shadow maps ([re-cp.md](re-cp.md) "Frame buffer to texture
memory", [re-raster.md](re-raster.md)). In venice JIT the CP and the GEs only ever have stand-ins
for the read's pixels, and the raster stage makes the real texels from the frame buffer's depths on
the GPU anyway. So with `-J` (`GETEST_TCOPY=1` in getest) everything between the read and the end of
the download is skipped: the CP's 262,144 readback pixels and 8,192 packets, every GE's rows, and
the 4,096 download chunks they write. The raster stage is then told the copy in two words. It acts
only where the CP's and the GEs' microcode are IRIX 6.2's, word for word, and only for one whole,
fresh read of the loop's rows; anything else falls back to SGI's loop. (venice HLE, the default,
makes the copy from the command itself: [re/hle-opengl.md](re/hle-opengl.md).)

Decision (Ty, 2026-11-27): opt-in. By default the copies run as SGI's microcode has them.

With it shad's trace runs 1.43 times as fast offline; live it gains 1.16x at 240 Hz and uses a third
fewer host cores at 60 Hz ([perf-ledger.md](perf-ledger.md) sections 16 and 17). The pipe's output
without the copies, texture memory and every frame-buffer plane were the same as without the skip
(2026-11-26 and 2026-11-27). Colour copies aren't skipped.

The names of the CP's and the GEs' commands (`cp_*`, `GE_*`) are SGI's, from the microcode report
(INFERRED: the CP's reached through RealityEngine2's numbering, the GEs' carried from IRIX 6.0's
`gecmds.h` to this `ge.u` by matched routines); `GEF_ENDPKT` is from SGI's `ge_gef.h` (CONFIRMED).

### The three parts

**The CP** ([gfx/cp.asm](../gfx/cp.asm) `h_tcopy`). u.hi 83 with one component and `[0][05]` set
branches to IRIX 6.2's depth copy loop at 0x4E23. That loop takes 32 readback pixels a packet, 16
packets a row, PBEND at each row's end, and CTR0 / CTR1 count the rows. At 0x4E24, after its
`POP CTR1`, the translator puts `c_tcopy` in its place, if the CP RAM from 0x4E23 to 0x4E5B holds
IRIX 6.2's 57 words (`tc_cp_sig`, against `tc_cp_words`). The helper then:
- waits until the read is queued (NEEDDATA; with the GEs on threads it drains them first, as
  `rb_take` does);
- takes the read's rows off the queue as the loop would have (`rb_nextrow`, once a row);
- sets the registers and packets as the loop's last send left them: CTR0 = CTR1 = 0,
  `[0][18]` = 1, PBCOUNT = 2, PBEND = 0x4E52, every GE's packet empty (`h_end`);
- goes on at 0x4E57, the uops that send GE command 0x2C8 (`GE_PIXEND_BROADCAST`).

It skips only one whole, fresh read of the loop's rows, read rightwards, as wide as it is high and
a whole number of 64-texel chunks. Anything else falls back: it runs the loop, from the `BR` at
0x4E26's delay slot. It also leaves x0 (the read's first pixel plus `[0x24]`) and the chunks for
GE 0 (`g_tc_x0`, `g_tc_chunks`).

**The GEs** ([gfx/i860jit.asm](../gfx/i860jit.asm) `tc_hook`). The handler of GE command 0x220,
`GE_FRAMEBUFFER_TEXLOAD`, in the master's 1998 ge.u (sub_FFECC7E0) works in three steps:
1. Every GE sets the copy up, GE 0 also the read, and GE 0 feeds the CP its u.hi 83.
2. sub_FFEC9D90 builds two threaded programs (0xFFFFBD80 and 0xFFFFC3A0, their data at 0xFFFFCD80
   and 0xFFFFD3A0).
3. The handler's loop at 0xFFECCF34 runs the rows. Each row calls both programs, which take its 16
   0x2C4 packets (`GE_PIXELS_BROADCAST`): 0xFFE7C600 pops one in 3 units, and 0xFFE62880 packs a
   GE's own columns into texels and writes them as chunks. The programs count the row at
   0xFFFFDE38, and the loop runs while the last row (0xFFFFDE30) is past it.

After the loop, GE 0 ends the download, and every GE's tail pops the 0x2C8 (0xFFECD174).

Where DRAM holds the handler's 29 words from 0xFFECCF0C (`tc_sig`), the translator puts `f_tc`
before two units:
- **The loop's start, 0xFFECCF34:** armed, the registers saved (r, f, then cr to tmp).
- **Its exit, 0xFFECCF7C:** disarmed.

The GE's first pop of `GEF_PBCMD` while armed (`h_ld`; the packet buffer's command at 0x2000,
SGI's name in `ge_gef.h`) tells the two cases apart:
- **A 0x2C8 next:** the CP skipped. The GE doesn't pop. It blocks, and `ge_run` resumes it at
  0xFFECCF7C (`tc_resume`) as the loop would have left it. The saved registers come back, r1 is
  the last `calli`'s return, and the row count is the last row + 1. Its GEF output register is 0
  with nothing pending, as a chunk's 0x48 leaves it: otherwise a later 32-bit store would carry a
  stale half (it did, in the first try). GE 0 of the copy (its number at 0xFFFFDE20) then sends
  the raster stage two words, through its worker's records or the pipe thread's `g_gef_word`.
- **A 0x2C4 next:** the CP fell back, and the GE runs its rows too.

What the rows would have left in DRAM isn't made:
- the texel buffers (0xFFF8B3A0 and 0xFFFF9D80, the last row's stand-ins);
- the programs' stack frames;
- a buffer pointer (0xFFFFDDC4).

Nothing after the loop reads them: the stream comparison below would have shown it. The pipelines
aren't saved, since they are rotated inside a block.

**The raster stage** ([gfx/raster.asm](../gfx/raster.asm) `tc_pseudo`, `tc_bulk`). Two words past
the Triangle Bus's registers carry the copy:
- `RW_TC_BASE` (0xFE): the 0x3010 the chunks would have had, 0x600000 | the texture's place
  (0xFFFFDE0C, the 0x220 packet's slots 1 | 2: bank | offset);
- `RW_TC_COPY` (0xFF): x0 | chunks << 16.

`tc_bulk` then does in one pass what the chunks' 0x3010, 0x05, Load Data and 0x48 did through
`.texstart`, `.ldata`, `tc_word` and `.ldend`:
- the chunks' places run on from the 0x3010's, 32 words each, as their 0x05s' bits 31:12 do
  (the offset + 16 k for chunk k: shad's third copy, at offset 0x10000, sends 0x10000000 ..
  0x1FFF0000; the place's rule is INFERRED, [re-raster.md](re-raster.md#textures));
- `g_texw` gets the stand-ins, `0xFFE0 | x[3:0]` a texel. A strip's columns are a multiple of 16,
  so one strip's first row pair, repeated, is the whole download;
- `tex_own`'s bits are set and the runs made, 64 words each. `tcopy.comp` makes every word on its
  own, so how they are cut doesn't matter;
- x0 is set as `tc_word` would set it from the first word;
- the state is what the last chunk leaves: `tex_pos`, `tex_load`, `tex_wn`, `tex_gen`, `p3010` and
  the 0x05 / 0x29 / 0x48 / 0x49 registers.

## Known, and left alone

- **SGI's tape driver writes over the count of its own module's lock**, in 6.5.22 on the IP25 and the
  IP19. CONFIRMED: `tsm_open` in `ts.o` (`/usr/cpu/sysgen/IP25boot`, `.text` 0xcc98; the IP19's has the
  same two instructions) stores 0x7f37 as a halfword at offset 0x68 of its module's descriptor, which is
  the count of the semaphore that the kernel's loader takes for a load and an unload
  (`cfg_desc_t.m_transsema` in `sys/mload.h`), and a write breakpoint on that count caught the
  store at the driver's first open in a boot. What it was meant for isn't known. From then on the lock
  lets everybody in at once. In normal use nothing follows: the driver is loaded once, as the tape
  daemon starts, and stays. Taking it out and loading it again and again while other programs open its
  devices panics the kernel; with the count put right from outside after each open, 350 loads didn't.
  Nothing is changed, since nobody meets it.
- **IRIX 5.3's `inst` on several CPUs**, once installed ("The installer's lost signal").
- **IRIX 5.3 resets its SCSI buses without their lock** as a machine with several CPUs restarts
  (`wd93halt`). What B2R does so that no CPU is caught by it is in [scsi.md](scsi.md#reset).
- **6.2's `Add_disk`** makes an XFS on the new disk but writes `efs` into `/etc/fstab`, so its own
  mount fails with "Invalid argument" ([guide.md](guide.md#a-second-disk)).
- **IRIX 5.3's RealityEngine driver** has the gap of `gemem-exit`: `venice_gemem_steal_pages`
  (0x8013a894) doesn't wait, `venice_gemem_destroy` (0x8013b828) frees the lists at once, and
  message 8's handler (0x80140e88) uses the pointer without a look (CONFIRMED by its code, patch
  SG0000918's). No crash is known to have come from it. Its `venice_gemem_destroy` is shorter,
  without the room for the same fix.

### Kernel patch 2605

SGI's last kernel rollup for IRIX 5.3, patch SG0002605 (1998), has none of these fixes itself.
Installed on a copy of the Power Series disks (2026-12-24, with patches 2445, 2563, 2770, 2995 and
3149), its kernel has the words of all of 5.3's fixes, and IRIX's refill handler and cursor are
recognised in it as before. It brings a TOD clock that drifts by up to 2 to 3 minutes a day set
right, support for DANG chips of revision C, and a break signal on Specialix serial ports.

## Adding a fix

1. Find the bug, and write it up here with the exact words.
2. Add the words as shipped, as fixed, and the masks to `kf_table` (the IP17 and the Onyx have their
   own), and count it in that table's `KF_COUNT` (a log record has room for `KF_MAX`, 16; a fix has 64
   words at most). The anchor must be a word compared in full in both versions.
3. Check: the log names the fix, and the guest's RAM holds the fixed words (a `livestate` read). A
   routine that is replaced whole can be played against IRIX's own without a machine:
   test/r4k/texlists.py is an example, and test/r4k/gemem.py and test/r4k/wakes.py are for pieces of a
   routine. The IP17's
   go into test/crimsontest.py's list (`FIXES`) as well, the Onyx's into test/onyxtest.py.

## Tests

- **What the words do:** SGI's and the fixed ones are run on the CPU core inside a made-up rest of
  the routine, on random lists and registers, and every call, store and register must be right, with
  SGI's words showing the fault: [test/r4k/wakes.py](../test/r4k/wakes.py) (all wake-ups),
  [test/r4k/gemem.py](../test/r4k/gemem.py), [test/r4k/texlists.py](../test/r4k/texlists.py).
- **Where they go:** [test/crimsontest.py](../test/crimsontest.py) and
  [test/onyxtest.py](../test/onyxtest.py) play the driver's access to its board, and the kernel's
  clock, with the words anywhere in reach; nothing may be written with a bit of them changed, with
  two copies, for a user's program, the PROM or the wrong pipe, or with `-x`. `imon-open`'s words
  are run there too.
- **Live:** the log names each fix at every boot. newton, the 3D load with a thread for each CPU, GL
  programs on two pipes of a Crimson, programs that end while others draw, and the installations
  above ran with them.

## Open questions

- Code that arrives after the kernel starts isn't looked at. IRIX 5.3 links its drivers into
  `/unix`; IRIX 6's loadable modules (`mload`) would need a look when a module's text arrives.
- `irixfix_sniff` knows ECOFF and ELF32 headers only: IRIX 6's 64-bit kernels aren't recognised by
  it.
- On the IP17 only the 512 KiB of code around the driver's access to its board are looked at, so a fix
  elsewhere in its kernel would need another way in, as the Onyx's has.
- Whether a real machine ever met one of these bugs: not known, for any of them.
- IRIX 5.3's RealityEngine driver may have the search of `texture-lists` too: not looked at. In
  6.2's and 6.5.22's, `is_loaded` and the copies made anew at every bind are the next slowest, and
  both could go the same way; that an evicted place hides a live one was never seen on a machine.
- Releases of 6.5 other than 6.5.22: not looked at. The words are searched for, so a kernel that has
  them gets the fix, and another is left alone.
- The R3000 machines' scan isn't timed. GUESS: about a millisecond for a 1.3 MB text, once per kernel
  start. (The Onyx's 8 MiB take 1.1 ms, a kernel's own memory as kept from a boot, 2026-12-22.)

## Sources

- [sys/irixfix.asm](../sys/irixfix.asm): `kf_table` and the fixes' words, `irix_refill`, the kernel
  images' headers (`irixfix_sniff`, called by [sys/scsidev.asm](../sys/scsidev.asm); `kimg_find`),
  `irixfix_attach`, `irixfix_page`, `irixfix_tick`, the R4000 machines' `irixfix_board`, called by
  [sys/mpg.asm](../sys/mpg.asm) `mpg_read` and [sys/io4.asm](../sys/io4.asm) `io4_write_word`, and
  the Onyx's `irixfix_kernel`, called by [host/b2r.asm](../host/b2r.asm) `onyx_mode`; there also
  `-x`, the switch to the fast core and the reboot's flush. [r3k/r3kfast.asm](../r3k/r3kfast.asm):
  the page hook (`fx_page`; [r4k/r4kdec.asm](../r4k/r4kdec.asm) `k_page` calls it).
- For the depth copies: [gfx/cp.asm](../gfx/cp.asm) `h_tcopy`, `tc_cp_sig`;
  [gfx/i860jit.asm](../gfx/i860jit.asm) `tc_hook`, `tc_sig`, `tc_resume`;
  [gfx/raster.asm](../gfx/raster.asm) `tc_pseudo`, `tc_bulk`; IRIX 6.2's `cp.u` and the 1998 `ge.u`
  (sub_FFECC7E0, sub_FFEC9D90).
- IRIX's kernels and drivers, disassembled with IDA: 5.3's `/unix` (patch 2185's kernel, patch 918's
  driver), base 5.3's IP5 `kernel.o` and `disp.a`, the 5.3 CD's own installer kernel and
  `libinst.so`; 6.2's and 6.5.22's kernels, and the drivers (`venice.a`) of every release and patch
  in the collection ([re-venice-files.md](re-venice-files.md)). Names in 5.3's are the kernel's own
  symbols.
- SGI's headers: `sys/venice.h` and `clover2.h` (5.3), `sys/imon.h` and `sys/mload.h` (6.5),
  `ge_gef.h` (6.0). The microcode report's names: [re-venice-files.md](re-venice-files.md).
- The memory of machines that stood still or crashed, 2026-11-10 to 2026-12-30.
