# The system emulator

How `b2r.exe` builds one Power Series machine (or an IRIS Crimson, or an Onyx) around its CPU
cores, runs it, and talks to the host: the program and its options, the module interface every
device uses, the board configurations, the physical address map, the run loop, multiprocessor
operation, idle-CPU skipping, logging, and what software runs today. The program is
[host/b2r.asm](../host/b2r.asm); the board and its devices are the modules in [sys/](../sys),
configured by [sys/sys.inc](../sys/sys.inc) and [sys/boards/](../sys/boards). One executable, made
by [build.ps1](../build.ps1), runs every machine: `--system` and three more options choose it when a
run starts ([sys/machine.asm](../sys/machine.asm), section 2).

## Status

- **Machines.** One executable, `b2r.exe`, for the Power Series IP7, IP13 and IP15 boards (1, 2,
  4 or 8 CPUs, 16 to 256 MiB), the IRIS Crimson's IP17 (64 to 256 MiB) and the Onyx with either of
  its CPU boards, the IP19 ([ip19.md](ip19.md)) and the R10000s' IP25 ([ip25.md](ip25.md)): 1 to 24
  CPUs, 64 MiB to 16 GiB. `--system` chooses the board or the model (section 2). Those of up to 4
  CPUs, and every Onyx, can have two RealityEngine pipes, and an Onyx three
  ([re-pipes.md](re-pipes.md)).
- **Cores.** One MIPS core with a page JIT is the R3000, the R4000 and the R10000 of every machine
  ([r4k.md](r4k.md), [fast-core.md](fast-core.md), [r10k.md](r10k.md)). On the R3000 boards the PROM
  runs on the cycle-accurate core ([r3k.md](r3k.md)) and the run then switches to the fast one; `-a`
  keeps the accurate core throughout.
- **Threads.** Several CPUs have a host thread each when their devices are on the host's time
  (`--one-thread` turns it off; `-M` asks for it in any case): the Power Series' once IRIX has every
  CPU ([cpu-threads.md](cpu-threads.md)), the Onyx's once IRIX's clock runs ([ip19.md](ip19.md)
  "Threads"). With `-G` a RealityEngine pipe has a thread of its own, each of its GEs another, and
  its Vulkan calls another ([re-threads.md](re-threads.md)); the windows have one UI thread; on host
  time a waker thread runs (3.7).
- **Time.** Without the window and `--ether`, or with `-f`, the devices run on emulated cycles and
  a run is repeatable on the accurate core; with the window or `--ether`, or the Onyx's sound on an
  output of the computer's (`--sound`), they run on host time and the CPUs as fast as the host lets
  them (3.7).
- **Software.** The Power Series runs its PROM, IRIX 5.3's diagnostics, IRIX 5.3 on up to 8 CPUs,
  SPEC CPU89/92 and, with the RealityEngine, X, the desktop and IRIS GL and OpenGL programs; the
  Crimson runs IRIX 6.2 with the RealityEngine, MIPSpro 7.3 and SPEC CPU95; the Onyx runs IRIX
  6.5.22 with the RealityEngine2, MIPSpro 7.4.4m and SPEC CPU95, on either CPU board (section 11).
- **Not modelled:** ECC, VME cards, the secondary IO board, the IP5 and IP9 boards, other
  graphics options, MP Bus timing (section 13).

Decisions:

- Decision (Ty, 2026-11-06): with the window the devices run on host time and the CPUs flat out
  (Ty's idea; 3.7).
- Decision (Ty, 2026-11-08): cycle accuracy, the cache and bus models and the "threads last" rule
  were lifted to make IRIX faster: the fast core, the JIT and host threads
  ([fast-core.md](fast-core.md)). The accurate core stays as the deterministic reference.
- Decision (Ty, 2026-11-11): IRIX's own bugs are fixed in guest memory as a kernel starts, never
  in SGI's files on the disks; IRIX-specific emulation is accepted for speed
  ([irix-fixes.md](irix-fixes.md)).
- Decision (Ty, 2026-11-14): the Power Series runs IRIX 5.3, the Crimson IRIX 6.2
  ([ip17.md](ip17.md)).
- Decision (Ty, 2026-12-16): the Onyx runs IRIX 6.5.22, fully patched ([ip19.md](ip19.md)).
- Decision (Ty, 2026-12-22): the Onyx's R10000 board, the IP25, too, with up to 24 CPUs, and a JIT
  for the R10000 with everything the R4000's has ([ip25.md](ip25.md), [r10k.md](r10k.md)).
- Decision (Ty, 2026-11-26): the waker is on by default; `-l` turns it off (3.7).
- Decision (Ty, 2026-11-26): a write to the MPG marks the guest busy for `dev_wait`, on every
  board, permanently (3.7; [perf-ledger.md](perf-ledger.md) section 15).
- Decision (Ty, 2026-12-12): on the IP17 a run with a store or an exception in it marks the guest
  busy for `dev_wait`, as on the R3000 boards; the R4000 core reports its stores for that (3.7).
- Decision (Ty, 2026-12-14): with `--ether` the devices run on host time, with the window or
  without it, unless `-f` (3.7).
- Decision (Ty, 2026-12-16): on the IP17 a program's run without a store or an exception marks the
  guest busy for `dev_wait` too, unless the program goes in circles (3.7).
- Decision (Ty, 2026-12-14): one executable for every system and configuration, the machine
  chosen by `--system`, `--num-cpus`, `--cpu-mhz` and `--mem`; duplicating code per board is fine
  on the performance paths (section 2).
- Decision (Ty, 2026-12-14): `--num-cpus` is 1, 2, 4 or 8 on the IP7, IP13 and IP15, and the
  IP17's memory comes in 64 MiB banks only (section 2).
- Decision (Ty, 2026-11-27): skipping IRIX 6.2's texture copies (`-J`) is opt-in
  ([irix-fixes.md](irix-fixes.md#depth-copies-into-texture-memory)).

---

## 1. Role

The real machines are SGI Power Series systems: one to four CPU boards (IP7, IP13 or IP15 here;
two R3000 + R3010 per board, one on the 4D/310's IP13), memory boards and an IO board on a
shared **MP Bus** (pipelined, 32-bit address, 64-bit data, 16 MHz), plus a parallel **Sync Bus**
for locks, interrupts and CPU-to-CPU messages (Ty's notes, "SGI system bus + address map",
"Power Series CPU boards"). Every CPU has its own boot PROM, 8254 timer, DUARTs, SBCC, MPSR,
LED register and L2 cache, all at the same CPU-local physical addresses. The IRIS Crimson's IP17
board puts one R4000SC / R4400SC on the same buses ([ip17.md](ip17.md)).

The emulator models one such machine, chosen when a run starts (`--system` and the options of
section 2): the board type, the CPU count (1, 2, 4 or 8) and the RAM size. Each CPU is an R3000
core plus a **node** (`node_t`): that CPU's local devices and its L2.

- **The cores.** The cycle-accurate core (`r3k/r3k.asm`, [r3k.md](r3k.md)) runs the PROM, whose
  power-on tests check the caches, parity and the L2. By default (`-O`), once the kernel or sash
  runs, every CPU switches to the fast core ([fast-core.md](fast-core.md)):
  architectural only, one cycle per instruction plus the bus's latencies, with a page JIT
  (`-T`). It is the core of the R4000 and the R10000 too (`r4k/`, `r3k/r3kfast.asm`).
  `-a` keeps the accurate core throughout.
- **What the CPUs share.** One RAM array, one IO3 board in MP Bus slot F, and optionally a
  RealityEngine in slot 12 (`-G`) and a second in slot 13 (`--pipes 2`).
- **Host threads.** On cycle time the CPUs run on one host thread, taking turns in quanta, and the
  devices are caught up between rounds. On the host's time several CPUs have a thread each by
  default. A RealityEngine's pipe, its GEs and the window have threads of their own (sections 3.5
  and 9).

The IP17 has the same shape with the R4000 core and its own board module in place of the node, the
L2 and the idle detector ([ip17.md](ip17.md)).

The Onyx is another kind of machine: up to four R4400s (the IP19) or R10000s (the IP25) a CPU board,
the memory and the I/O on boards of their own, and one bus, the Ebus, for everything. Its modules
stand in for the node, the IO3 board, the SCSI controllers, the LANCE and the MPG; the rest of the
program is the same. What this document says about the MP Bus, the Sync Bus and the IO3 board isn't
the Onyx's: that is [ip19.md](ip19.md), and [ip25.md](ip25.md) for what the R10000s' board has
otherwise. Where this document says "the Onyx" it means both.

---

## 2. One executable for every machine

[build.ps1](../build.ps1) makes one emulator, `build\b2r.exe`, and four options choose the
machine when a run starts ([sys/machine.asm:5-44](../sys/machine.asm#L5)):

| option | values | default |
|---|---|---|
| `--system NAME` | a board: `IP7`, `IP13`, `IP15` (the Power Series' R3000 boards), `IP17` (the IRIS Crimson's R4000 board), `IP19` (the Onyx's and the Challenge's R4400 board), `IP25` (their R10000 board); or a model: `4D/220`, `4D/240`, `4D/280` (one, two or four IP7s), `4D/310` (one IP13 with one CPU), `4D/320`, `4D/340`, `4D/380` (IP13s), `4D/420`, `4D/440`, `4D/480` (IP15s), `Crimson` (the IP17), `Onyx` (the IP19). Upper or lower case. | required |
| `--num-cpus N` | 1, 2, 4 or 8 on the IP7, IP13 and IP15; 1, or 2 to 24 in steps of 2, on the IP19 (`Onyx` too) and the IP25 ([ip19.md](ip19.md) "The machine here"); 1 on the IP17. A Power Series model's count is part of the model (4D/2x0, 3x0, 4x0: x = 2, 4, 8) and can't be changed | the model's; a board's 2 (the IP17's, the IP19's and the IP25's 1) |
| `--cpu-mhz N` | the board's clock: 25 (IP7), 33 (IP13: 33.333 MHz), 40 (IP15); 150 (the R4400SC) or 100 (the R4000SC) on the IP17; 100, 150, 200 or 250 on the IP19; 195 on the IP25 | the board's; the IP17's 150, the IP19's 100 |
| `--mem N` | MiB, with an optional `M`, `MB`, `MiB`, `G`, `GB` or `GiB`: 16 to 256 in steps of 16 on the IP7, IP13 and IP15; 64, 128, 192 or 256 on the IP17; on the IP19 and the IP25 64 to 512 in steps of 64, then up to 16 GiB in steps of 256 ([ip19.md](ip19.md) "The machine here") | 128 |

Each option takes its value after a space or an `=` (`--system=4D/480`). A value the machine can't
have prints what it takes and exits with code 2; so does a missing `--system`. `4D/120` (the IP5),
`4D/210` (the IP9), `IP5` and `IP9` are known names that say the board isn't emulated. The models
and their CPU counts are Ty's (5.2). The banner names the machine: `b2r 0.1.0: 4D/480 (IP15), 8 CPUs
at 40 MHz, 128 MiB RAM`, or for a board's name `b2r 0.1.0: IP15, 2 CPUs at 40 MHz, 128 MiB RAM`. The
number is B2R's version ([tools.md](tools.md#building-buildps1)).

The memory the options allow (Ty):

- **The Power Series** (IP7, IP13, IP15). A memory board has 32 SIMM slots, 8 to a bank, and a
  bank is either 8 x 2 MiB SIMMs (16 MiB) or 8 x 8 MiB SIMMs (64 MiB); 4 banks to a board, 2
  boards, 256 MiB at most (Ty). Every multiple of 16 MiB from 16 to 256 can be built (one board of
  64 MiB banks and one of 16 MiB banks), so `--mem` takes any of them. The IP9's boards have 16
  slots (Ty); the IP9 isn't emulated.
- **The IP17.** Its memory is on the CPU board, and much faster RAM (Ty): 4 banks of 8 x 8 MiB
  SIMMs, 256 MiB at most. Decision (Ty, 2026-12-14): 64 MiB banks only.
- **The IP19 and the IP25.** The Onyx's memory is on MC3 boards: one with 64 MiB banks up to 512 MiB,
  then up to eight with 256 MiB banks, 16 GiB at most ([ip19.md](ip19.md) "The machine here").
- More than 256 MiB couldn't be reached anyway on the other boards: the decode sends only pa <
  0x10000000 to memory, and the L2 tags hold pa[27:x].
- The banks aren't modelled: RAM is one block from pa 0, which the PROM and IRIX size as they
  would the boards' banks.

`--cpu-mhz 100` on the IP17 is the R4000SC: a 50 MHz MasterClock, PRId 0x0422 and 8 KiB primary
caches, the board file's `BOARD_ALT_*` ([sys/boards/ip17.inc:24-35](../sys/boards/ip17.inc#L24)).
The IP19's other clocks change the MasterClock and the PRId
([sys/boards/ip19.inc](../sys/boards/ip19.inc)), and the rate in its EAROM. The R3000 boards have
one clock each.

How one executable holds every board ([sys/sys.inc:5-19](../sys/sys.inc#L5)):

- **A board's own modules** are assembled with `-dBOARD_<name>`, into `build\emu\<board>`:
  `sys/ip17.asm` and the IP17 half of `sys/irixfix.asm` for the IP17, and one set for the Onyx:
  `sys/ip19.asm`, its IO4 and what is on it (`io4`, `s1scsi`, `epcnet`, `fcg`, `aso`, `asoser`), its
  system controller (`sysctlr`) and the Onyx's half of `sys/irixfix.asm`. It serves the IP25 too,
  whose own module, `sys/ip25.asm`, is its description ([ip25.md](ip25.md) "One set of modules").
  The board file's constants are immediates in them, on the paths every bus access takes ("duplicate
  for the performance paths", Ty). Their interface carries the board's prefix (`ip17_node_tick`:
  `BOARD_PFX`, [sys/sys.inc:87-116](../sys/sys.inc#L87)), and each module set describes its board in
  a `board_t`, `ip17_board_desc`: the board file's constants and the board's entry points (`bops_t`,
  [sys/sys.inc:414-519](../sys/sys.inc#L414)).
- **The Power Series' three boards share theirs**:
  `sys/node.asm` and `sys/l2.asm`, whose names carry the prefix `ps`. What differs between the
  boards they read from `g_board`: the L2's size and where its tags' bits lie, and the extra latency
  of a device and of the boot PROM. Only the descriptions are made three times, by
  `sys/psboard.asm`. Immediates would be worth little here: once IRIX runs, the fast core does its
  RAM accesses itself, and only the boot PROM goes through these modules (MEASURED).
- **The shared modules**, every other one, are assembled once without a board, into `build\emu`.
  They read the machine at run time: `g_family`, `g_ncpus`, `g_cpu_hz`, the clock ratios
  `g_tick_mul` and `g_pit_tick_mul`, `g_io_lat` and `g_board`
  ([sys/sys.inc:128-149](../sys/sys.inc#L128)). Their calls into the board go through
  `sys/machine.asm`'s thunks, a `jmp` through `g_board.ops` each, which the branch predictor
  learns at once; the cores' bus callbacks are the board's own functions, taken from
  `g_board.ops` by `build_cpu` (3.4), with no thunk.
- **`sys_select`**, first thing in `main` (3.3), reads the four options, copies the board's
  `board_t` to `g_board` with `--cpu-mhz` applied, and sets the CPU count, the RAM size and the
  ratios that follow from the clock ([sys/machine.asm:319-676](../sys/machine.asm#L319)).
  Arrays of CPUs are `MAX_CPUS` (24) long, those of the Power Series' own modules `PS_CPUS` (8);
  loops run to `g_ncpus`.

Measured on 2026-12-14 against the executables before it, one for each machine. Every R3000 machine
those had (the IP7, IP13 and IP15 with 1 to 8 CPUs and 32, 128 or 256 MiB) runs cycle for cycle the
same to IRIX 5.3's login prompt, and the IP17 (128 MiB) to its PROM's menu: `-c`, no window, the
console, the device counts and every CPU's registers at the stop the same. IRIX 6.2 on the IP17
boots to a root shell with the same console transcript. It runs as fast: four of SPEC CINT92's
benchmarks on one IP15 CPU 13.1 s on both (fastest of 3), SPEC CPU95 on the IP17 0.999 of the old
speed (geometric mean over 18 benchmarks, fastest of 3 each; tools/spec95/abrun.sh). The runs are in
[perf-ledger.md](perf-ledger.md) section 23.

The executable links the accurate R3000 core (`r3k_decode`, `r3k`: the default, invalidating partial
store, build), the core that runs an R4000, an R10000 or, as its fast core, an R3000, whichever the
run's machine has (`r4k/`, with `r10k/r10kcache.asm` and `r3k/r3kcache.asm`; [r10k.md](r10k.md) "One
core for three CPUs"), `r3k/r3kfast.asm`, which carries an R3000 over to it
([fast-core.md](fast-core.md)), the board modules above, the shared system modules
(`sys/machine.asm`, `node`, `l2`, `i8254`, `scn2681`, `sbcc`, `ioboard`, `ds1216`, `wd33c93`,
`scsidev`, `log`, `idle`, `fxidle`, `mpg`, `mouse`, `kbd`, `mt`, `irixfix`, `irixcur`, `irixptr`,
`lance`, `irixr4k`, `irixr10k`, and the Onyx's `sysctlr`, `io4`, `s1scsi`, `epcnet`, `fcg`, `aso`
and `asoser`), the host side (`host/`: `net` and `link`, the LANCE's wire; `media`, `iso9660`,
`copy`, `copyui` and `irixfile`, CDs and copied files; `control` and `dialog`, what the person asks
for; `page`, what B2R's interface sees of a machine; `r4kprof`) and `host/b2r.asm`
([build.ps1](../build.ps1), "the emulator: build\b2r.exe"). `ui/` is the interface itself, in the
same executable ([interface.md](interface.md)), and `host/b2r.rc` its icon, version and manifest.
The build writes a link map, `build\b2r.map`, for tools/r4kprof.py.

- The RealityEngine modules (`gfx/`, with `sys/mem.asm`, the emulator's memory (3.10), and
  `sys/osutil.asm`, the host calls they share with gfxview and getest) don't depend on the board;
  they are linked in with `user32.lib` and `dwmapi.lib`. `vulkan-1.dll` is loaded, and its functions
  looked up, before the first of them is called ([gfx/vkload.asm](../gfx/vkload.asm)), so that
  `b2r.exe` starts without it and can say what is missing.
- On the IP17 a run leaves out `-P`'s idle and JIT reports, which are the R3000 cores'.
- `build.ps1 -Aot DUMP` also makes the GE profiling build (`b2r_aot.exe`;
  [re-ge.md](re-ge.md#speed)); `-NoEmu` skips the emulator. The other products (the test
  runners, gfxview, getest, the reference tools) are in [tools.md](tools.md).
- B2R was called insane until 2026-12-26 and Veduta until 2026-12-28; older measurements and logs
  name `insane_ip15.exe` and the like, one executable for each machine.

---

## 3. The program: `host/b2r.asm`

### 3.1 Command line

`b2r` without options, or with `--library FOLDER`, opens B2R's own interface, which starts
machines ([interface.md](interface.md)). With options it is a machine:

`b2r --system NAME [--num-cpus N] [--cpu-mhz N] [--mem MIB] [options]`: the four machine options
are section 2's. Arguments are split at spaces and tabs; a double quote toggles quoting and is
dropped ([host/b2r.asm:747-786](../host/b2r.asm#L747); `sys_select` splits the command line the same
way, to find the machine options first). Only the character after `-` is looked at, except `--`,
which begins a long option: the machine options, `--hle`, `--jit`, `--vk-inline`, `--raw-mouse`,
`--mouse-log`, `--ether`, `--mac`, `--aso`, `--sound`, `--aso-port`, `--vof`, `--rms`, `--rmtype`,
`--pipes`, `--layout`, `--e2prom`, `--home` and `--no-display` ("every letter is taken"). Numbers
are parsed by `parse_num` ([host/b2r.asm:720](../host/b2r.asm#L720)): decimal or hex digits until
the first non-digit, so **hex values take no `0x` prefix** (`-B 0x8001d33c` parses as 0). Any
unknown option or missing value prints the usage line and exits with code 2.

Machine and media:

| option | effect |
|---|---|
| `-p FILE` | CPU boot PROM image (default `roms\ip15prom.070-040x-008.bin`; on the IP17 `roms\ip17prom.070-081x-005.bin`, on the IP19 `roms\ip19prom.070-1122-011.bin`, on the IP25 `roms\ip25prom.070-1466-001.bin`). Size must be a power of 2, at most 2 MiB; it is byte-swapped to host-native words and shared by every CPU (the IP19's and the IP25's images have each word's bytes in the other order already). The IP17 also loads `roms\ip17e2prom.070-1200-001.bin`, the R4000's boot-mode stream, and the IP19 `roms\ip19e2prom.070-1121-002.bin`, its EAROM (no option; a built-in default without them). |
| `-i FILE` | IO3 diagnostic PROM image (default `roms\io3bprom.070-035x-010.bin`). Missing is not fatal: "continuing without it". Kept as raw bytes ([ioboard.md](ioboard.md)). On the Onyx the IO4 PROM for the IO4's flash (default `roms\io4prom.bin`, [ip19.md](ip19.md) "The IO4"), without which the CPU board's PROM has nothing to start. |
| `-n FILE` | IO board NVRAM image (default, in the current directory: `nvram.bin`; `nvram_ip19.bin` on the IP19 and `nvram_ip25.bin` on the IP25, whose PROMs keep the machine's boards in it). Up to 2048 bytes (4096 on the Onyx) loaded at start; written back (created if missing) at a normal exit. |
| `-h YYYYMMDDhhmm` | Start the SmartWatch at that UTC time instead of the host's, taken into 1999 as the host's time is ([ds1216.md](ds1216.md) "The year"). Without the window and `--ether` (or with `-f`) the clock then runs on CPU 0's cycles from the same moment every run, so a measured run's guest work doesn't depend on the time of day it ran (the SPEC load's guest ran 8.5% more instructions one evening than the afternoon before). Decimal. |
| `-s HEX` | IO board switch register (PON 81, SYMMON 82, NODIAG 84, MPDEBUG 88; default 0). |
| `-o` | Before the `-D` options: those disks are copy-on-write. The file is opened read-only and mapped with `FILE_MAP_COPY`, so the guest's writes stay in the process's memory and are gone at exit; the file is never written. For measured runs from the same disks every time ([tools/spec95/specrun.sh](../tools/spec95/specrun.sh)). A disk named before it is written in place as ever, which `-D transfer.img -o -D master.img` is for. With no `-D` after it the run is refused (exit code 2), since the disk that was meant to be protected is then before it. |
| `-D C,ID,FILE` | SCSI disk on controller C (0/1), target ID (0-7), read/write. The file must exist; it is memory-mapped, so guest writes go straight into it ([scsi.md](scsi.md)). |
| `-R C,ID[,PATH]` | SCSI CD-ROM drive: empty, or with PATH in it, a CD image (mapped read-only) or a folder, which B2R makes a CD of. Discs go in and out while the machine runs ([files.md](files.md#cds)); the drive itself has to be there from the start. A PATH that can't be opened or mapped is fatal (exit 2). |
| `--share FOLDER` | IRIX can use this Windows folder, as `/host/NAME`, once its disk has been set up for it ([files.md](files.md#shared-folders)); NAME is the last part of FOLDER. Once for each folder, up to 32; the window's menu shares more while the machine runs. A FOLDER that can't be shared is fatal (exit 2). |
| `--share-ro FOLDER` | The same, but IRIX can only read it. |
| `--e2prom FILE` | The IP17's E2PROM and the IP19's EAROM, if not in `roms\` under its own name ([ip19.md](ip19.md) "The PROM"). |
| `--home FOLDER` | This run is a machine of B2R's interface, whose folder is FOLDER: its window lies in the interface's, which knows from a piece of shared memory how it is, and what it would ask in a message box is asked there ([interface.md](interface.md) "Processes"). |

Cores, JIT and threads:

| option | effect |
|---|---|
| `-O` | The default (`-a` turns it off): the fast core once the kernel runs ([fast-core.md](fast-core.md); 3.5). The PROM runs on the accurate core. |
| `-a` | The accurate core throughout (`r3k/r3k.asm`, cycle-exact): no switch to the fast core, and with `-G` the pipe on the CPUs' thread (as `-u`) unless `-H` is given, so a run is deterministic. The debugging path. |
| `-T N` | The page JIT: a block is translated the Nth time execution comes to its first PC. Default 8 (`JIT_HOT`); `-T 0` turns it off. All boards have the same one (`r4k/r4kjit.asm`, [r4k.md](r4k.md)), built for their CPU; on the R3000 boards it is the fast core's. |
| `--regions off` | The page JIT without its second tier, the regions made of the code that runs most ([r4k.md](r4k.md) "The second tier"). |
| `--regions check` | The interpreter does again what each region did, and compares: a line for each region that differed in the run's report, and what the interpreter made counts. The CPUs run on one thread, at a small part of the speed. |
| `--host-cpu v3` | Take the host's CPU for one without AVX-512 ([host-cpu.md](host-cpu.md)), as `B2R_CPU=v3` in the environment does. For tests. |
| `-y` | Exact block timing: the page JIT's blocks never run past the check limit (`r4k_ctx_t.jit_soft`), as in the tests. By default a block may finish up to its length past it, and a region (`--regions`) as far as to the next of its loops' heads or its end: the run's end and the R4000 timer are then late by that much. |
| `-z FILE` | The sampling profiler of the core that all boards share (`host/r4kprof.asm`): samples the CPU thread at about 4 kHz, or with a thread per CPU each one that isn't parked, and writes FILE at exit, for tools/r4kprof.py with the link map. Each sample has the host's TSC and the guest's EntryHi, so it lines up with `-L`'s timeline. A sample taken inside Windows also has the place in B2R that called it. With `-a` it is parsed and unused. |
| `-M` | Once IRIX has every CPU, on cycle time once the fast core runs, a host thread per CPU (`sys/mt.asm`, [cpu-threads.md](cpu-threads.md)); the main thread keeps the devices and the host side (section 9). With `-G` it turns `-H` on. Not deterministic. Ignored with `-a`, `-g`, `-B` or `-E`. With `-H` or `-M` the process is held to one logical processor of each core of the host's largest L3 (`mt_place`), or to both while more threads are busy than that, unless its affinity was set from outside. On the Onyx: a thread per CPU from when IRIX's clock runs, the devices on the host's time, its threads not held to one L3, and ignored with `-f` ([ip19.md](ip19.md) "Threads"). On both machines this is the default on the host's time (next row); `-M` asks for it in any other case. The Crimson has one CPU and ignores it. |
| `--one-thread` | All CPUs on one host thread. A Power Series or an Onyx with more than one CPU gives each a thread by default (Decision, Ty, 2026-12-18) when its devices are on the host's time anyway, with `-G` or `--ether`, unless `-f`, `-a`, `-g`, `-B`, `-E` or `-u` is given; this keeps them on one. |
| `-x` | No IRIX fixes: kernels run as loaded. By default IRIX's own bugs with a known fix are fixed in guest memory (`sys/irixfix.asm`, [irix-fixes.md](irix-fixes.md)), on the fast core as a kernel starts and on the R4000 machines as the kernel's driver finds its RealityEngine, where a slow search of the driver's is replaced too ([irix-fixes.md](irix-fixes.md#the-search-of-a-boards-textures)); the disks are never changed. `-x` also leaves IRIX's TLB refills to its own handler, which the fast core otherwise does itself ([irix-tlb.md](irix-tlb.md)); and it turns off the core's other IRIX-specific help on every machine: kept translations and late slots (`-d`), and the FPU's IEEE results, without which regions have no floating point. |
| `-d` | The TLB as small as the hardware's for the program too. By default, with IRIX's native refills (not `-x`), what a refill throws out of the TLB stays usable: while the program runs, for loads, stores and fetches (late slots, [irix-tlb.md](irix-tlb.md)), and after that for loads and stores until IRIX probes or rewrites what it came from (kept translations, [r4k.md](r4k.md); not on the R3000 boards). |
| `-I` | Emulate idle CPUs too: turn off idle skipping (`sys/idle.asm` on the accurate core, `sys/fxidle.asm` on the fast core, section 7; on the Onyx `loop_still` and `loop_look` in `sys/ip19.asm`, [ip19.md](ip19.md) "Several CPUs"). |
| `-Q N` | Run quanta of N cycles instead of the default: 4,000 where CPUs take turns on one thread, 64 µs of its clock for a machine's only CPU and for each with a thread of its own (3.5). Small values make `-B` and `-E` precise. |
| `-A N` | `-Q`, `-B` and `-E` take effect only once CPU 0 has run N million cycles; until then quanta are the default's and nothing is checked. |

The RealityEngine:

| option | effect |
|---|---|
| `-G FILE` | RealityEngine in MP Bus slot 12 (pipe 0, `sys/mpg.asm`), its GE8 EEPROM read from FILE (`usr/gfx/ucode/RE/GE8prom.u`). Opens a Vulkan window with the video format's picture (1280x1024 unless `--size` or `--vof`), which can be made any size ([window.md](window.md)). An unreadable file means no RealityEngine; a Vulkan failure ends the run. On the Onyx a RealityEngine2 on the IO4's adapter 2 (`sys/fcg.asm`, [ip19.md](ip19.md) "The graphics adapter"), its GE10 EEPROM read from FILE (`usr/gfx/ucode/RE/GE10prom.u` of IRIX 6.5); the other board's image is refused (exit 2). |
| `--pipes N` | With `-G`: N RealityEngine pipes, 1 (the default), 2, or on the Onyx 3 ([re-pipes.md](re-pipes.md)). The second's board is in slot 13 (the Onyx's on the IO4's adapter 3), with the same EEPROM; the Onyx's third is on a second IO4 ([ip19.md](ip19.md) "The machine here"). What `-g`, `-W`, `-F` and `-K` write, each pipe has in a file of its own: pipe 0's as the option names it, pipe n's with `_pn` before the extension. Two are refused with more than 4 CPUs (exit 2), but not on the Onyx, and three on any other machine (exit 2). |
| `--layout WORD,...` | With `--pipes 2` or `3`: where the displays are on the host's screen. How they lie, each from the one before: `side` (side by side, pipe 0's on the left: the default), `stack` or `+X+Y`, and `swap`; in which windows: `one` (the default), `docked` or `apart` ([re-pipes.md](re-pipes.md#the-layout)). |
| `-g FILE` | Record every MPG access to FILE (`build/repipe.exe` replays it). The pipe then stays on the CPUs' thread, so both sides are in one order. |
| `-W FILE` | Write the screen (after gamma) to FILE as a BMP at exit; also the base name for screenshots (3.6). |
| `-F FILE` | Write the frame buffer, every plane, to FILE at exit (`vk_dump_fb`'s format, as `gfxview -F`; tools/re/fbcmp.py compares it with the reference model's). |
| `-K PREFIX` | The name captures are made from, `PREFIX_NNN.rcap` (tools/drive.py `capture N`, `capture stop`, `state N`; `gfx/capture.asm`, [re-renderer.md](re-renderer.md#captures)). A capture is the JIT's state, so `-K` implies `--jit`. |
| `-L FILE` | Write a timeline of the pipe to FILE at exit: the guest's swaps, the presents, the retraces and, with `-H`, FIFO checkpoints (`gfx/pstat.asm`; tools/perf/timeline.py). |
| `-j FILE` | Record the GEs' translations and write those still live to FILE at exit (tools/re/geaot.py makes them a profiling image: [re-ge.md](re-ge.md#speed)). Implies `--jit`. |
| `-k FILE` | In a build with a profiling image (`build.ps1 -Aot`): its blocks' execution counts to FILE at exit. Implies `--jit`. |
| `-V` | Log each Triangle Bus register the raster stage doesn't know, once. |
| `-H` | The default with `-G` (`-u`, `-a` or `-f` turn it off; given, it stays on with `-a` or `-f`): the pipe (CP, GEs, raster, Vulkan) on a host thread of its own, behind a ring of FIFO stores ([re-threads.md](re-threads.md#the-pipe-thread)). Not deterministic; `-g` turns it off. |
| `-u` | The pipe on the CPUs' thread, not a thread of its own. |
| `-1` | With `-H`: the GEs on the pipe thread, one after another, instead of a host thread each (`gfx/gework.asm`, [re-threads.md](re-threads.md#the-ges-on-workers)). |
| `-2` | The default with `-G` (`--vk-inline` turns it off): Vulkan on a host thread of its own (`gfx/vkthread.asm`, [re-threads.md](re-threads.md#vulkan-on-a-thread-of-its-own)): every draw, present, host read and dump goes there. |
| `--no-display` | With `-G`: no Vulkan, and the window is never shown: the pipe and the raster stage run, and what they draw is dropped (`gfx/vkthread.asm` `vt_none`). For tests of a machine with its RealityEngine: drive.py's mouse and keys work, `-g`'s trace has the picture, and with `-f` the guest runs ahead of the clock. |
| `--vk-inline` | No Vulkan thread: each Vulkan call runs on the thread that makes it (the pipe's, or the CPUs' with `-u`). |
| `-b` | The video format at the Windows desktop's refresh rate (the window's monitor, at most 250 Hz: `gfx_rates`) instead of its own (60 Hz, or `--vof`'s), so GL programs swap as often as the monitor shows a frame, and IRIX says that rate to a program that asks ([re-mpg.md](re-mpg.md#vertical-retrace)). IRIX counts retraces as frames: a program that moves a fixed step a frame runs that much faster. |
| `-m` | IRIX's cursor moved only at the retrace, as on the hardware. By default it is drawn where the kernel has it at each present (`sys/irixcur.asm`, [irix-cursor.md](irix-cursor.md)). The host's cursor then takes its hot spot from the chips instead ([input.md](input.md)). |
| `--raw-mouse` | While captured, raw mouse motion to the guest and the guest's cursor drawn by the emulator. By default Windows draws the cursor, made from the guest's, and the guest's pointer is put where it is, through IRIX's own pointer (`sys/irixptr.asm`; [input.md](input.md) "Host mode"); where that isn't found, the capture is this one until it is (the search goes on: [input.md](input.md) "On raw motion until IRIX's pointer is found"). |
| `--mouse-log FILE` | Host mode's timeline written to FILE at exit: the mouse's raw motion, the blocks, IRIX's pointer (the guest's own moves among them), the guest's swaps, each with the TSC (`sys/mouse.asm` "the timeline"); `tools/mouselog.py FILE` accounts for it frame by frame ([input.md](input.md) "Relative mode"). 32 MiB for about ten minutes of a busy mouse. |
| `--ether ADAPTER` | The IO3 board's LANCE (the Onyx's EPC) on a host adapter's network through Npcap (installed by the user, with administrator-only access off): ADAPTER is the adapter's Windows name (`Ethernet`), its description, its `{GUID}`, or `auto`, the first Ethernet adapter that is up and has a default gateway. Where there is no such adapter, the log lists those that there are, and the machine joins the network when there is one; it joins again after the PC has slept, or the adapter was away. Without Npcap the run ends. Without this option no frame leaves the emulator ([ioboard.md](ioboard.md) "On the host's network"). With it the devices run on host time, as with the window, unless `-f` (3.7). |
| `--mac XX:XX:XX:XX:XX:XX` | The ID PROM's station address, in place of 08:00:69:BB:00:01 (BB the board's number): two emulators on one network need different ones. IRIX 5.3's driver wants the first byte to be 08, and ide's io 11 wants SGI's prefix 08:00:69. |
| `--aso` | The Onyx only: the Audio/Serial Option on the IO4's adapter 5, an Indigo2's sound and six serial ports ([aso.md](aso.md)). The IO4's PROM asks for `update` once for each NVRAM. |
| `--sound WHERE` | With `--aso`: where its sound goes. `auto`, Windows' default output; `exclusive`, the same with less delay and no other program's sound; `mute`, silence in its place; `none`; `FILE.wav`. Not given: `auto` with a window that isn't a batch run's (`-N`, `--no-display`), else `none`. With an output of the computer's the devices run on host time (3.7) unless `-f`. |
| `--aso-port N,WHERE` | With `--aso`: port N, 72 to 77 as IRIX names them, leads to `COMn`, a serial port of the computer's; `pipe:NAME`, the named pipe `\\.\pipe\NAME`; or `loop`, a loop-back plug. Once for each port. |
| `-N` | A batch run's window: it shows without taking the focus, under the other windows, and never activates (`g_vk_quiet`); drive.py's posted messages still reach it ([input.md](input.md)). Closing it asks nothing (3.9). |
| `-f` | With the window, `--ether` or `--sound`: the devices stay on cycle time, as they do without them (3.7): repeatable timing, and the guest's clock runs ahead when it idles. Guest time is held to host time only for 2 seconds after window input (`pace`). With `-G` the pipe runs on the CPUs' thread (as `-u`) unless `-H` is given ([timing.md](timing.md)). |
| `-l` | No waker. By default, while the devices are on host time (not `-f`), a host thread wakes every 250 us on a high-resolution timer and does nothing else; the emulator's own waits then end sooner (3.7, "The waker"). |
| `-J` | IRIX 6.2's depth copies into texture memory (shad's shadow maps) are skipped. The CP and the GEs skip the copy's rows, and the raster stage is told the copy whole. Off by default (Ty, 2026-11-27): the copies run as SGI's microcode has them. It is IRIX-specific: only IRIX 6.2's cp.u and the master's 1998 ge.u, word for word, have the code it acts on ([irix-fixes.md](irix-fixes.md#depth-copies-into-texture-memory)). |
| `--hle` | The default with `-G` (`--jit` turns it off): venice HLE ([re-hle.md](re-hle.md)) instead of venice JIT, for a `cp.u` / `ge.u` pair it knows ([re-hle.md](re-hle.md) "Microcode versions"; others run on the JIT): each FIFO command is carried out directly (`gfx/hle.asm`, `hlex.asm`, `hlegl.asm`, on Vulkan's graphics pipeline) instead of by the guest's microcode. |
| `--vof FILE[,FILE]...` | The DG2 EEPROM (every pipe's, or a FILE a pipe, pipe 0's first, the pipes after the last FILE taking that one; an empty FILE is none: `,FILE` gives pipe 0 none) holds SGI's video format FILE (`usr/gfx/ucode/RE/dg2/vof/<name>.u`, IRIX 5.1.1's or later) instead of 1280x1024_60 as IRIX's installer writes it (made from the GE8 image's backup VOF): the window, the scan-out, the cursor's offsets and the retrace (unless `-b`) are that format's. Only progressive formats the RM count shows (`--rms`): on one RM, in small pixels 1025x768_60, 1200x900_72, 1280x960_76, 850x850_60 and the 1280x1024s, in medium 640x640_60, 720x544_60, 800x600_60, 960x620_60 and the 960x680s, in large 640x480_60, 640x496_60, 640x512_60 and 745x224_60; on two or four 1600x1200_50, 1600x1200_60 and 1920x1080_60 as well ([re-raster.md](re-raster.md#formats-past-1280-x-1024)); another is refused with a note ([re-mpg.md](re-mpg.md#the-dg2-eeprom), [re-display.md](re-display.md#video-formats-vof)). |
| `--size WxH[,WxH]...` | With `-G`: IRIX's desktop W pixels wide and H high (every pipe's, or a size a pipe as `--vof`'s FILEs) instead of 1280x1024, from 640x480 up to what the RM count shows: 1.31 million pixels with one, 2.62 with two, up to 2560x2048 with four. The DG2 EEPROM holds a format of that size, made of 1280x1024_60 ([re-display.md](re-display.md#a-format-of-any-size)), and `--vof`'s file isn't looked at. While B2R runs, the window's menu "Desktop size" changes it ([window.md](window.md)). |
| `--rms N[,N]...` | With `-G`: N RM boards (on every pipe, or an N a pipe as `--vof`'s FILEs), 1 (the default), 2 or 4. The XMAPs report them, so IRIX gives a video format larger pixels (1280x1024: medium on two, large on four, with multisampling), and the raster's tiles and fill blocks are 80 N pixels wide; the formats `--vof` takes are the count's ([re-raster.md](re-raster.md#tiles-pixel-sizes-and-the-rm-count)). |
| `--rmtype T[,T]...` | With `-G`: the RM boards' type (on every pipe, or a T a pipe as `--vof`'s FILEs), 4 (RM4, the default) or 5 (RM5, RealityEngine2's, with 16 MB of texture memory to an RM4's 4 MB). gfxinit reads it by JTAG and IRIX sizes texture memory by it: gfxinfo names the boards, and libGL's renderer string and texture allocator follow ([re-raster.md](re-raster.md#texture-memory-and-the-rm-type)). A pipe's RMs are all one type. |
| `--jit` | Venice JIT for every image: the guest's own `cp.u` and `ge.u`, translated ([re.md](re.md)). `-j`, `-k` and `-K` imply it (they study the JIT), with a line in the log. |

Running and stopping:

| option | effect |
|---|---|
| `-c N` | Stop after N million cycles of CPU 0 (checked at every host side, every `IO_CYCLES` of CPU 0, so it can overshoot by up to that much). Default: run until Ctrl-C, the window is closed, or `-e`. |
| `-e` | Stop (as `-c` does) when console input reaches end of file, so a driver (`tools/drive.py stop`) ends the run cleanly with `-W` and traces written. |

Debugging and tracing (all output to stderr):

| option | effect |
|---|---|
| `-t` | Trace every modelled device access (`TRACE_DEV`) and SBCC interrupt/lock traffic (`TRACE_SBCC`). |
| `-v` | Trace LED register writes, the PROM's progress codes (`TRACE_LED`): `LED cpuN = XX`. |
| `-q` | Don't log accesses to unknown hardware (clears `TRACE_UNKNOWN`, on by default). |
| `-U` | Trace DUART register writes, receive holding register reads, and the characters the host offers the console port (`TRACE_DUART`). |
| `-S` | Trace SCSI select-and-transfers: CDB, transfer count, data phase length, result (`TRACE_SCSI`). |
| `-w HEX` | Log every CPU write that reaches the bus for this physical word (a watchpoint). RAM is seen only on the accurate core: on the fast core the core writes RAM itself, so a RAM watchpoint needs `-a`. |
| `-P N` | Every N million cycles of CPU 0 (of `g_time` with `-M`): every CPU's PC and cycle, the host time and each CPU's emulated MIPS since the last sample, the performance counters (`pstat` lines, `gfx/pstat.asm`), and the idle and JIT statistics (3.8). At exit the counters come as totals anyway. |
| `-r` | With `-P`: print the registers too (the full report of 3.8). |
| `-B HEX` | Stop when a CPU's fetch PC is in [HEX, HEX + 16) at the end of a round. |
| `-C N` | `-B` watches only CPU N. |
| `-E` | Log exceptions. On the R3000 boards a CPU whose fetch PC is in the first 16 bytes of the general or UTLB vector (0x80000080 / 0x80000000) at the end of a round gets one line per entry: cycle, vector, EPC, Cause, BadVAddr, Status, sp, k1, ra; exact only with `-Q 1`. On the IP17 the core reports every exception through a hook (`ip17_exc_hook`): one line per exception that isn't a repeat of the one before (same code, PC and bad address), the first 200,000 of them, `exc code C pc P badva B sr S ra R sp S @NOW`; `-X` stops the run before the handler runs. |
| `-X HEX` | With `-E`: stop when an exception with EPC = HEX is logged. |

`-B`, `-E`, `-Q` and `-X` work on the fast core too: they look at the CPUs between rounds. The
header comment documents most of these ([host/b2r.asm:5-283](../host/b2r.asm#L5)), and the usage
string printed on error ([host/b2r.asm:537](../host/b2r.asm#L537)) names them all.

Notes on the debugging options, from the code:

- `-B` and `-X` treat 0 as "off", so neither can stop at PC or EPC 0.
- `-E` samples only at round ends on the R3000 boards. With the default quantum most short
  handlers are missed. The BEV vectors (0xbfc00100 / 0xbfc00180) are not watched, so PROM-time
  exceptions don't show.
- `-w` logs only stores that come through `node_bus_write`. It doesn't log reads or DMA writes.
  The watched word's line is never write-granted to the core (`wg_offer`,
  [sys/node.asm:730](../sys/node.asm#L730)), so every CPU store to it is seen on the accurate
  core. Watch lines are exempt from the unknown-log limit but not from repeat suppression
  (section 8).

### 3.2 Standard streams

- **stdout** is the guest console: what CPU 0's DUART1 channel A transmits (`con_putc`, section 8).
- **stdin** feeds that channel. A console stdin is put in raw mode (`ENABLE_PROCESSED_INPUT` only,
  so Ctrl-C still works) and read as key-down events with an ASCII character. A pipe is peeked,
  then read a byte at a time; a file is read on. From a pipe or file, LF becomes CR
  ([host/b2r.asm:2760-2762](../host/b2r.asm#L2760)). One character at a time is held until
  `duart_rx` accepts it ([host/b2r.asm:2785-2793](../host/b2r.asm#L2785)).
- **stderr** is the log.
- **A machine without a console** makes one (`con_there`): Windows gives the program none at a
  double click ([interface.md](interface.md#the-program-and-windows)), and the serial line has to be
  somewhere. One that the interface has started has a file for its log, and its serial line is in
  the interface (`page_con`, `page_key`: [host/page.asm](../host/page.asm)).
- Ctrl-C / Ctrl-Break set `g_quit` from the console's handler thread
  ([host/b2r.asm:1651](../host/b2r.asm#L1651)); the run loop sees it at the next host side and stops
  normally.

### 3.3 Start-up sequence

`main` ([host/b2r.asm:4330](../host/b2r.asm#L4330)), in order:

1. `cpu_start` chooses the code for this CPU, or ends the run on one that can't run it
   ([host-cpu.md](host-cpu.md)). Without options, or with `--library`, the interface runs now
   (`ui_asked`, `ui_main`: [interface.md](interface.md)), and nothing of what follows. A machine
   installs a vectored exception handler (`crash_handler`, 3.9).
2. Choose the machine (`sys_select`, section 2; exit with code 2 on a missing or wrong option) and
   work out what follows from its clock (`host_clock`: the device step, the console poll and
   `pace`'s slack, in its cycles). Reserve the emulator's memory (`mem_start`, 3.10), and make in
   it the guest's RAM (`--mem`, zeroed) and RealityEngine pipe 0's block (`pipe_new`:
   [re.md](re.md#a-pipes-state)) ([host/b2r.asm:4354-4368](../host/b2r.asm#L4354)).
3. Parse the arguments; `-D` / `-R` attach their images during parsing (`attach_image` maps the
   file and calls `sdev_attach`, [host/b2r.asm:3677](../host/b2r.asm#L3677); for `-R` it is
   `media_attach`, [host/media.asm](../host/media.asm), which leaves a folder for step 9). `-a`
   then turns the fast core off and, unless `-H` was given, the pipe thread.
4. Load the boot PROM: `-p`'s, or the board's (the IP15's on the IP7, IP13 and IP15). Exit with code
   2 if it is unreadable, not a power of 2, or larger than `PA_PROM_WINDOW` (2 MiB). Set
   `g_prom_mask = size - 1` and swap every word to host order
   ([host/b2r.asm:4395-4422](../host/b2r.asm#L4395)). On the IP17, load the E2PROM; on the IP19, its
   EAROM, and put right the four 32-bit ADDs of its PROM ([ip19.md](ip19.md) "The PROM"); the IP25
   needs neither.
5. Load the IO3 PROM (optional), or the IO4's flash.
6. Load the GE8 (GE10) EEPROM if `-G` was given; when it loaded, make pipe 1's block (`--pipes 2`)
   and give each pipe its RM count and video format (`pipe_conf`). Call `mpg_init` (which goes to
   the FCG's own on the Onyx) for each pipe either way. Where Windows has no Vulkan, say so and end
   (code 2; also in a message box, but with `-N`). Open the window or windows (`screen_init`:
   [gfx/screen.asm](../gfx/screen.asm)) only when the EEPROM loaded; a graphics card that can't draw
   it ends the run as well (code 2). Then read the desktop's refresh rate (`gfx_rates`), and start
   each pipe's Vulkan thread (`-2`, unless `--vk-inline`).
7. Check `-M` (it needs the fast core and not `-g`, `-B` or `-E`; with `-G` it turns `-H` on).
   With `-H` and a RealityEngine, and not `-g`: place the process (`mt_place`), start each pipe's
   thread and, unless `-1`, its GE workers.
8. Build each CPU (`build_cpu`, 3.4).
9. Load the NVRAM, start the clock (`clock_start` → `rtc_init`: `-h`'s time or the host's UTC, taken
   into 1999: [ds1216.md](ds1216.md)). With a CD-ROM drive, `media_start` makes `-R`'s folder a CD,
   whose files' dates follow that clock ([files.md](files.md#the-drives-in-b2r)). `ctl_start` starts
   the control thread ([host/control.asm](../host/control.asm)), which does what is chosen in the
   window's menu, dropped on the window or asked for by another program. With `--home`, `page_start`
   makes the shared memory that the interface reads ([host/page.asm](../host/page.asm)). Set up
   console input.
10. Print the banner (`b2r 0.1.0: 4D/480 (IP15), 8 CPUs at 40 MHz, 128 MiB RAM`: section 2; after
    it, which host CPU this is and whether the code with AVX-512 runs: [host-cpu.md](host-cpu.md)),
    start the performance counters and `-L`'s timeline, take the start time, and with the window or
    `--ether` (not `-f`) put the device clock on host time (`dev_start`: `dev_wait`'s timer and the
    waker). Enter the run loop.

### 3.4 Building a CPU

`build_cpu` ([host/b2r.asm:2806-2810](../host/b2r.asm#L2806)) goes to the board family's. On the
R3000 boards `build_cpu_r3k` ([host/b2r.asm:3028-3113](../host/b2r.asm#L3028)) makes one block,
`cpu3_t`, zeroed (a region of the emulator's memory: 3.10), of these parts, sized for the largest
board's caches (the IP15's) whichever board runs:

| part | size | note |
|---|---|---|
| `r3k_t` | its size, rounded up to 4 KiB | the core |
| `node_t` | its size, rounded up to 4 KiB | `g_node[i]` |
| I-cache | `R3K_CACHE_MAX * 4` (64 KiB of cache) | 16 host bytes per cached word |
| D-cache | `R3K_CACHE_MAX * 2` | 8 host bytes per cached word |
| L2 tags | `R3K_L2_MAX / 4` (1 MiB of L2) | one dword per 16-byte line |
| L2 data | `R3K_L2_MAX` | |
| SBCC lock copy | 65536 | one byte per lock ([sbcc.md](sbcc.md)) |

It then configures the core:

- `ram` = `g_ram`. `ram_size` = 0, because every R3000 board models its L2, so every RAM access of
  the accurate core goes through the bus callbacks and the L2, except stores into write-granted
  lines.
- The board's (`g_board`): the cache sizes, and the timing `irefill`, `drefill`, `rd_lat`,
  `rd_word`, `wr_lat`.
- `R3K_MULT_CYCLES` (12) and `R3K_DIV_CYCLES` (35).
- `prid` = `R3K_DEFAULT_PRID` (0x230, R3000A) and `fcr0` = 0x0330 (R3010A) on every board.
- `istream` = 1.
- `fpint` = 3: the R3010 is on Int3 on every R3000 board.
- `bus_ctx` = the node; `bus_read` / `bus_write` = the board's `node_bus_read_t` /
  `node_bus_write_t` (`ps_node_bus_read_t`, from `g_board.ops`), which count the calls for the
  performance counters and call `node_bus_read` / `node_bus_write` ([cpu-board.md](cpu-board.md)).

Then it calls `r3k_reset`, `r3k_flush_caches`, `r3k_clear_tlb` and `node_init`. `node_init`
([sys/node.asm:204](../sys/node.asm#L204)) sets the node's id (the MP Bus ID = CPU number) and
initialises the 8254, the SBCC and the L2. It gives DUART0 to even CPU numbers only, DUART1 to
all, DUART2 only if `BOARD_HAS_DUART2`, then computes the interrupt pins once.

The IP17's, `build_cpu_r4k` ([host/b2r.asm:2813-3027](../host/b2r.asm#L2813)), makes such a
block, `cpu4_t`, of an `r4k_t`, its node and the cache arrays of cache mode, with the primaries' and
the secondary's as large as they can be (16 KiB, 4 MiB; the run uses the board's primaries: 8 KiB
with `--cpu-mhz 100`), and the decoded pages with the PROM window; it takes the Config word and the
timer from the E2PROM's boot-mode stream (`ip17_config`), hooks IRIX 6.2's TLB refills (unless
`-x`), kept translations (unless `-d`), `-E`'s hook and `-z`'s profiler, and starts the PROM in
cache mode ([ip17.md](ip17.md), [r4k.md](r4k.md)). The Onyx's CPUs are made by the same function,
with their own Config word, hooks (IRIX 6.5's refills in place of 6.2's) and node (`sys/ip19.asm`);
all of them, up to 24, share the decoded pages and the blocks. The IP25's are R10000s: the core is
told so at the start (`r4k_core`, from `sys_select`; [r10k.md](r10k.md) "One core for three CPUs"),
and the memory for the caches' arrays is the R10000's ([r10k.md](r10k.md) "The caches").

### 3.5 The run loop

`QUANTUM` = 4000 cycles (`QUANTUM_US` = 64 µs for a CPU that runs alone, below), `IO_CYCLES` = 256,000
cycles of CPU 0 ([host/b2r.asm:425-447](../host/b2r.asm#L425)). One **round**
([host/b2r.asm:4762-5137](../host/b2r.asm#L4762)) does this:

0. **The switch to the fast core** (R3000 boards, `-O`, once). While the accurate core runs, CPU 0
   is watched at every round: once it has had Status.BEV clear and its fetch PC in kseg0 for
   `FAST_ROUNDS` = 256 rounds in a row (GUESS: enough to pass over a PROM diagnostic that sets RAM
   vectors for a moment; sash and the kernel stay), `fast_switch`
   ([host/b2r.asm:3171-3284](../host/b2r.asm#L3171)) settles every CPU on an instruction
   boundary, writes every L2 back and empties it (`l2_flush`, [l2.md](l2.md)), attaches every CPU to
   the shared decoded pages (with the page JIT unless `-T 0`, and the PROM's window decoded too:
   `r3k_fx_rom`), attaches the IRIX fixes, and logs
   `b2r: -O: the fast core from cycle N, CPU 0 at pc P`. There is no way back; a CPU that won't
   settle ends the run (exit 3). With threads (section 9) the CPUs go over to them once IRIX has every
   CPU, on cycle time at once, and come back when the PROM runs again. On the IP17 the same watch ends
   the PROM's cache mode and starts the R4000's page JIT; on the Onyx a watch of its own does
   (`onyx_mode`: CPU 0 running from memory, since its PROM runs uncached to its end; with R10000s,
   which have no cache mode, only the caches' arrays go, once IRIX runs).
1. **CPUs, in order 0..g_ncpus-1.** The quantum is `-Q`'s value once CPU 0's clock has reached
   `-A`'s mark, else `QUANTUM`. For each CPU the idle detector is asked first (`idle_skip`, or
   `fxi_skip` on the fast core; section 7):
   - If it says idle, the CPU's clock `now` moves on by the quantum without running, and the
     cycles are added to `stat_bubble`, so `instret` stays the count of instructions retired.
   - Otherwise the core runs it: `r3k_run(cpu, quantum)` on the accurate core, `r3k_fx_run` on the
     fast one (`r4k_run` on the IP17, which has no idle detector; on the Onyx `ip19_run`, which also
     lets the other CPUs catch up when one waits for them: [ip19.md](ip19.md) "Several CPUs"). The
     core returns when `now` reaches the target, possibly overshooting by the last stall
     ([r3k.md](r3k.md), r3k.inc section 12). Then `idle_after` / `fxi_after` decides whether to
     probe it for a polling loop.
2. **The device step** (3.7, [timing.md](timing.md)): on host time, every `DEV_CYCLES` = 8000
   cycles of CPU 0, `dev_update` moves the device clock, and every `DEV_QUIET`-th step
   (`DEV_QUIET` = 4) `dev_wait` may nap first. Then on either clock `dev_due`: each pipe's
   `mpg_vsync` raises the retrace once it is due, and `mouse_poll` and `kbd_poll` run once the
   device clock reaches the next poll, a millisecond after the last one due.
3. **Device catch-up.** `node_tick` for every node: the 8254, each present DUART, then the interrupt
   pins ([sys/node.asm:229-248](../sys/node.asm#L229)). Then `io_tick`: both SCSI controllers' timed
   completions, the LANCE's rings, B2R's own machine on its wire ([files.md](files.md#the-link)) and
   the frames from the wire, and the IO board's interrupt delivery; then `mpg_service`: the end of
   the GE's hold once the host has cleared its message, and with `-H` the GEs' queued ODMA and GEF
   stores. On the Onyx `node_tick` is the CC's and the system controller's, and `io4_tick_all` is in
   `io_tick`'s place: the EPC's clock, parallel port and Ethernet, and the S1.
4. **Break checks**, once CPU 0 is past `-A`: `-B` (any CPU, or the `-C` one) and `-E` / `-X`.
   A match stops the run.
5. **Every `IO_CYCLES` of CPU 0** (at the first round past it), the host side:
   - `poll_input`: one stdin character to CPU 0's DUART1 A (the console stays here:
     [timing.md](timing.md) R1).
   - `con_flush` and `log_flush`.
   - `gfx_tick` (3.6), `ctl_tick` (does what the control thread asks of this one: discs, and the
     size of IRIX's desktop: [window.md](window.md#irixs-screen-in-another-size)), `media_tick`
     (notices discs that the guest ejected: [files.md](files.md#the-drives-in-b2r)), `copy_tick`
     (logs what was copied: [files.md](files.md#copies)), `share_tick` (logs which folders are
     shared: [files.md](files.md#shared-folders)), `irixfix_tick` (logs what the IRIX fixes did) and
     `pace` (3.7).
   - Then the stop checks: `g_quit` (Ctrl-C, window closed, `-e`), the `-c` limit, and the `-P`
     sample.

At 40 MHz, 256,000 cycles are 6.4 ms of guest time, so the console and the stop checks run at
that granularity, whatever the quantum; the retrace and the polls are looked at every round (item
2). They are counted in CPU 0's cycles or on the device clock, not in rounds, so that the quantum
changes nothing but scheduling and the interrupts' latency: counted in rounds, the 4000-cycle
quantum slows the cycle-time retrace to 39 Hz.

The quantum is 4000 cycles because switching CPUs is expensive on the host: each CPU's cache arrays,
grant table and L2 tags come back into the host's caches. Measured on the 3D load of 2026-11-07 on
the accurate core with `-f`: about 4% on the steady rate; the busy CPUs ran about 260-277 M cycles a
host second, against 235-263 M at 1000. Interrupts are seen up to 100 us late.

**A CPU that needn't take turns runs longer**: a machine's only CPU, and each CPU that
has a host thread of its own, runs 64 µs of its clock (`QUANTUM_US`; 16,000 cycles at 250 MHz) if
that is more than 4,000 cycles. A run's start and end cost the same whatever its length, and with
faster code they are a tenth of the time: SPEC CPU2000 on a one-CPU Onyx went 1.041, 1.096
and 1.123 times as fast with 8,000, 16,000 and 40,000 cycles as with 4,000. An interrupt is still
seen within what a round took at 4,000 cycles of a Crimson's or Power Series' clock (40 to 100 µs).

With `-M` the main thread becomes the system thread
([host/b2r.asm:5139-5364](../host/b2r.asm#L5139)): holding the device lock, it moves the device
clock (on host time), looks at what is due (`dev_due`), ticks every node, runs `io_tick`,
`mpg_service` and `mt_time` (the guest's time, `g_time`, and the idle CPUs' clocks); every
`IO_CYCLES` of `g_time`, or at least every 2 ms of host time, it runs the host side (with `pace_mt`
for `pace`); then it waits `SYS_WAIT` (0.25 ms), or `SYS_NAP` (1 ms) while every CPU is idle, at
most until the next retrace (on the Onyx also the next thing its IO4 has due), or until a device's
work ends the wait; on cycle time, with every CPU idle, nothing in flight and time moved on, it goes
round again at once ([cpu-threads.md](cpu-threads.md) "The system thread").

### 3.6 The RealityEngine window: `gfx_tick` and screenshots

`gfx_tick` ([host/b2r.asm:1723](../host/b2r.asm#L1723)) runs only when the window is up.
`scr_pump` ([gfx/screen.asm](../gfx/screen.asm)) reports a closed window, which sets `g_quit`; the
window itself lives on its own UI thread. The rest is `gfx_frame`
([host/b2r.asm:1742](../host/b2r.asm#L1742)), called for each pipe from `gfx_tick` on the CPUs'
thread, or with `-H` by the pipe's own thread between batches, holding its pipe lock. When something
was drawn (`g_draw_n`) or the screen is dirty (`g_vk_dirty`), it presents the frame buffer, at most
once per refresh of the Windows desktop (the window's monitor, at most 250 Hz), and a guest swap at
once (at most every 3/4 of a refresh); a present never waits for a swapchain image, it is skipped
and made again later. With nothing new it still presents once a refresh while the host's mouse moves
with the window in front (its raw input, `g_vk_hmove`, which Windows sends only then) and a quarter
of a second after: the monitor refreshes when the window presents, and Windows' cursor moves only
when it does (Ty's test, 2026-11-29: with IRIX idle after Ctrl+Alt, Windows' cursor moved at 60 or
120 Hz, and smoothly with a demo running, even with windowed G-SYNC off; with these presents, smooth
with IRIX idle too). IRIX's cursor is drawn where the kernel has it at each present (`gfx_rates`,
`sys/irixcur.asm`: [re-renderer.md](re-renderer.md) "gfx_tick", [irix-cursor.md](irix-cursor.md)).
With two pipes each presents its own display so; a window that shows both has rules of its own for
when it is presented ([re-pipes.md](re-pipes.md#when-a-window-is-presented)).

A screenshot request (`g_vk_shot` = 1 + n, set when the window receives `WM_APP + n`, which
`tools/drive.py`'s `shot n` posts) writes the screen to `-W`'s file name with `_nnn` inserted
before the last `.` (`shot`, [host/b2r.asm:2571](../host/b2r.asm#L2571)). Without `-W`, `shot` does
nothing. A capture request (`WM_APP + 1000 + code`) goes to `capreq` (`-K`,
[re-renderer.md](re-renderer.md#captures)). Either is for every pipe, whichever window gets it.

### 3.7 Real time: the device clock, `dev_wait`, `pace`

What the timing has to do, the rules every delay is checked against, and every delay the guest
sees in each mode, with where the code breaks those rules: [timing.md](timing.md).

With guest time on emulated cycles, an idle IRIX with skipped CPUs runs many times faster than real
time (about 90 times, measured on 2026-10-30). With the window that breaks input: a key held for a
tenth of a second is held for seconds of guest time and X auto-repeats it, and double clicks never
come close enough together. It also takes the guest's clock away from the wall and runs anything
sleep-timed too fast. Holding the cycles to real time fixes that, and throws away everything the
core can do beyond 40 MHz.

**So with the window up the devices run on host time and the CPUs run flat out** (Ty's idea,
2026-11-06). The crystal keeps real time: timer 0 interrupts 100 times a second of the host's, the
retrace 60 times, the SmartWatch reads the wall, and the CPUs do as much between them as the host
lets them. With `--ether` the devices run on host time without the window too (Ty, 2026-12-14): the
machines of a real network keep real time, and on cycle time a headless guest's clock ran 6 times
the host's, so IRIX's DHCP client gave up before the router answered ([ioboard.md](ioboard.md)
"DHCP"). So they do with the Audio/Serial Option's sound on an output of the computer's, which plays
in real time ([aso.md](aso.md)). Without any of these, or with `-f`, the devices stay on
cycle time, which is repeatable. Section 4.1 has which device reads what.

- **`dev_update`** ([host/b2r.asm:1903](../host/b2r.asm#L1903)) moves the device clock
  (`g_dev_now`, in the run's CPU cycles, `g_cpu_hz`, since `t0`) to the host's time, at most
  `DEV_STEP` = 2 ms at a time. After a host stall it catches up over several calls, so that several
  timer periods don't become one interrupt: IRIX counts them, and lost ones would slow its clock for
  good. More than a minute of it (`DEV_LATE`) isn't made up: the PC has slept. The device clock goes
  on from where it was, and IRIX's time of day stays behind by as much until the machine's next
  start. With the Power Series' CPUs on threads those calls count only every 0.24 ms (`dev_gap`,
  [cpu-threads.md](cpu-threads.md) "Time").
- **`dev_wait`** ([host/b2r.asm:2303](../host/b2r.asm#L2303)), once CPU 0's 8254 is on host time: if
  the guest stayed quiet over the last `DEV_QUIET` device steps (`g_idle_active` clear: it is set by
  `idle_after` on the accurate core when a quantum wrote something or took an exception, by
  `fxi_after` on the fast core whenever a CPU ran a quantum instead of being skipped, by
  `ip17_after` on the IP17 when a run made any store (the R4000 core's `r4k_t.wrote`,
  [r4k.md](r4k.md)) or took an exception, or was a program's and the program doesn't go in circles
  ([ip17.md](ip17.md) "A program that only looks"), and on every board by a write to the MPG,
  `sys/mpg.asm`), and neither SCSI (`scsi_pending`) nor the MPG (`mpg_pending`: the end of the GE's
  hold, and with `-H` the GEs' queued stores, both for the round's `mpg_service`) has work pending,
  it waits 0.5 ms (`DEV_WAIT`) on a high-resolution waitable timer (`Sleep(1)` if there is none), or
  until the first of the next retrace, any 8254's next timer edge on host time (`pit_due`) and the
  next poll of the mouse and the keyboard, if that is sooner. This is wider than the idle detector's
  idle on purpose: at the desktop some CPUs poll where the probe never finds a repeat (2 of 8 in the
  run measured; cause unknown). A quiet guest thus runs at about its real 40 MHz: 32,000 cycles in
  0.8 ms. Before CPU 0's 8254 is on host time (the PROM and the kernel's start, full of delay loops)
  it never waits: waiting there took the boot from 89 s to 131 s (measured). The boot PROM's own
  acknowledges of timer 0 (Status.BEV set) don't put the chip there, since the PROM's timer test
  acknowledges timer 0 and wants cycles (`sys/ip17.asm t0_ack`, `sys/node.asm lr_tack`).
- **`cpu_hold`** ([host/b2r.asm:2554](../host/b2r.asm#L2554)): while the guest waits for the flash
  of the RealityEngine's EEPROM longer than an ordinary byte takes, each quantum of the CPUs is
  given about the time that it takes on the real machine. SGI's `flashprom` times its own calls for
  the time first, to know how long to wait for the chip, and a CPU much faster than the real one
  breaks that measurement ([re-mpg.md](re-mpg.md#the-ge8-eeprom)). It lasts 0.3 to a second in an
  installation, and nothing else holds a CPU to its real speed on host time.
- **Measured** (8-CPU 256 MiB machine, patched disk, 2026-11-06):

  | | |
  |---|---|
  | boot to the desktop | 130 s |
  | clock against the host, idle | within 1 s |
  | clock with 8 spinning processes, or Skyfly | within 1 s |
  | `time sleep 5` under load | 5.02 s |
  | Skyfly at full screen | 60.0 swaps a second, the retrace's rate, on 47% of a host core |
  | desktop, idle | 17% of a host core |

  Without `dev_wait` the boot took 89 s and the idle desktop a whole core. If boot time matters
  more, `DEV_QUIET` is the lever.
- **What it costs:** a windowed run isn't repeatable, and a guest thread's 10 ms quantum holds far
  more instructions than IRIX was built for (harmless so far). Kernel timers count real time, as on
  the real machine.
- **The waker** (`wake_start`, [host/b2r.asm:2204](../host/b2r.asm#L2204); `-l` turns it off): on
  host time a host thread does nothing but sleep on a high-resolution waitable timer, armed 250 us
  (`WAKE_US`) ahead each time. It wakes about every 0.5 ms (1,900-2,000 times a second). The
  emulator's threads spend most of a frame waiting: `dev_wait`'s naps, the pipe's idle wait, the GE
  workers' and the Vulkan thread's events, the presents. On Ty's host those waits ended late. With
  the waker the IP17's desktop at 240 Hz (`-b`) made 7-22% more frames a second, and the CPU time a
  frame stayed the same ([ip17.md](ip17.md) "Speed on the desktop", 2026-11-25). The same thread in
  another process did as well, from either CCD. A 0.5 ms timer resolution for the process gave only
  part of it.
  - Why the waits end late is a GUESS: wake-ups held to the next timer interrupt, some of them
    outside the process (the presents, through Windows' compositor).
  - The thread itself takes about 0.3% of a core (the idle desktop, 2026-11-26), but the host's
    timer interrupts stay that frequent while the emulator runs.
  - The 4D/480's 3D load didn't change ([perf-ledger.md](perf-ledger.md) section 13): at 240 Hz
    its CPU thread is busy, and at 60 Hz it is at the retrace either way.
  - Under it, Windows' per-thread CPU times came out from a tenth to twice the real work
    ([ip17.md](ip17.md) "Speed on the desktop"). The harnesses' `thr_sample.ps1` has read each
    thread's cycle count; pstat's stage times are the emulator's own.

`pace` ([host/b2r.asm:2416](../host/b2r.asm#L2416)) is only for `-f`: while there has been a mouse
or key message (`g_vk_input`) in the last `PACE_SECS` = 2 host seconds, CPU 0's cycles are held to
host time (sleeping 1 ms at a time). The anchor moves up to now when the guest is behind, so a slow
stretch isn't made up while input is being timed, and two seconds without input switch it off. With
`-M`, `pace_mt` sets `g_limit`, the cycle no CPU thread passes, instead ([input.md](input.md)
"Pacing").

### 3.8 Reports

- **`-P` sample** ([host/b2r.asm:5114-5133](../host/b2r.asm#L5114)):
  - `pc sample:`, then `cpuN: pc XXXXXXXX  now N` for every CPU (the full register report with
    `-r`).
  - `rates: T ms host, MIPS  cpu0 A.a ...`: instructions retired per host microsecond since the
    last sample; idle loops count.
  - `pstat` lines: the performance counters since the last sample (`gfx/pstat.asm`).
  - On the accurate core `idle:` with, per CPU, `skip=Q wake=S/I probe=O/F why=...` and the last
    snoop's pa (section 7); on the fast core `fxidle:` (`sys/fxidle.asm`) and, with the page JIT,
    `fxjit: blocks B none N flushes F kills K stale(cpu0) S dropped D`. Not on the IP17.
- **End of run** ([host/b2r.asm:5574-5662](../host/b2r.asm#L5574)), in order:
  1. Stop the CPU threads (`-M`), each pipe's thread (`-H`: its queued stores run first) and its
     Vulkan thread (`-2`).
  2. Save the NVRAM.
  3. Write `-z`'s profile.
  4. `mpg_finish`: write the `-g` traces.
  5. With the window: the HLE's counts, an open capture's end, `-j`'s and `-k`'s files,
     `-W`'s BMP, `-F`'s planes, then `vk_finish` and IRIX's cursor statistics, each pipe's in turn,
     and the mouse's.
  6. Flush the console and any pending "(repeated n more times)" line.
  7. Log `--- stopped at cycle N  M Mcycles/s (CPU 0)`: CPU 0's cycles over host wall time.
  8. Log the performance counters' totals and write `-L`'s timeline.
  9. Log the full report for every CPU.
  10. Exit with code 0.

  A machine of the interface's (`--home`), whose log is there for a person to read, leaves out 8's
  totals, and 9 unless IRIX was still up.
- **Full CPU report** (`report_cpu`, [host/b2r.asm:3345](../host/b2r.asm#L3345)):
  - fetch PC, cycle and `instret`;
  - Status, Cause, EPC, BadVAddr and the node's interrupt sources `isrc`;
  - r0-r31, FCR31 and f0-f31;
  - EntryHi and all 64 TLB entries (hi:lo);
  - the two micro-TLB entries and `if_page_va`;
  - eight D-cache entries (tag:data) from sp + 0x30, kept from debugging the PROM's isolated-stack
    cache test.

  The IP17's report ([host/b2r.asm:3373](../host/b2r.asm#L3373)) is the R4000's: PC, cycle,
  instret and exceptions, Status, Cause, EPC and BadVAddr, the page JIT's counters (blocks,
  interpreted PCs, flushes, kills, loop entries, dropped pages) and the TLB's (misses, native
  refills, kept translations).

### 3.9 Exit codes and crashes

| code | when |
|---|---|
| 0 | a normal stop (`-c`, `-e`, `-B`, `-X`, Ctrl-C, window closed) |
| 1 | no memory for something: `mem: no memory for NAME (MiB: N)` (3.10), and what helps: fewer other programs, or a machine with less memory or fewer processors |
| 2 | usage error, a missing `--system` or a machine option it can't have (section 2); PROM unreadable or a bad size; a SCSI image that can't be opened or mapped; `--ether` without Npcap, or with an adapter that it refuses; Vulkan missing or failing, or too little free graphics memory, with `-G`. For an image or a CD that can't be opened the log has Windows' own reason, or that the file is empty |
| 3 | the drive of a file of the machine's, such as its disk's image, is full or gone (Windows' in-page error 0xC0000006): the log says so, with Windows' reason. Or a host exception in the emulator: `crash_handler` ([host/b2r.asm:5686](../host/b2r.asm#L5686)) logs `host: exception CODE at exe+OFFSET rsp RSP, b2r VERSION` (the offset is for the `.pdb`) for Windows' own error codes (0xc000xxxx) and exits. Others pass on: a debugger's, and those that a program throws itself, as Windows' DLLs, drivers and overlays do in this process and then catch (0xe06d7363 is a C++ one's). Also a CPU that won't settle at the switch to the fast core, and a `-M` CPU thread that can't be made; a host CPU that can't run B2R ([host-cpu.md](host-cpu.md)); and the interface, where there is no Vulkan or after an error of its own ([interface.md](interface.md#the-program-and-windows)) |

A graphics driver that stops while a machine runs doesn't end it: it goes on without a display
([re-renderer.md](re-renderer.md#when-the-driver-stops)).

The NVRAM is written only on the normal stop path. Killing the process loses NVRAM changes, and
leaves the guest's file systems dirty: IRIX should be shut down first (Ty's notes, "B2R system
emulator").

**Closing the window** ends the run as a power switch would. So while IRIX is up, whoever closes it
is asked first: "IRIX hasn't been shut down. ... Close the window anyway?", with No as
the default. IRIX runs on meanwhile, and after a No. The window asks the host side on `WM_CLOSE`
(`g_scr_close`); `closing` ([host/control.asm](../host/control.asm)) looks at `os_up`
([host/b2r.asm](../host/b2r.asm)) and shows the question on a thread of its own, since the
control thread may be waiting for a slow disk, which is a good reason to close a window. Several
windows get one question. In B2R's interface a machine's window has no close box: its tab has
one, and the interface asks ([interface.md](interface.md#tabs-and-windows)).

`os_up` goes by CPU 0's 8254, and knows nothing of IRIX: the chip is on host time from the first tick
that is acknowledged outside the boot PROM until the boot PROM runs again ([i8254.md](i8254.md#clock)).

| CPU 0 runs | Asked? |
|---|---|
| The boot PROM, the 4D/480's monitor, sash, or a kernel before its clock's first tick | No |
| IRIX, from a disk or its installation from a CD; and after a panic, until the PROM is back | Yes |
| The boot PROM or the monitor again, after a shutdown, a halt or a reset | No |
| A program without IRIX, such as one of SGI's diagnostics, that takes that timer for its clock | Yes, and needlessly (GUESS: not tried) |

(CONFIRMED 2026-12-27 for the PROM, IRIX and a shutdown, with IRIX 5.3 on the 4D/480, 6.2 on the
Crimson and 6.5.22 on both Onyxes, in windows on a Windows desktop that nobody sees, also minimised and
over the whole screen. IRIX's installation, a panic and a reset are INFERRED from the rule. The
question itself: [test/uitest.py](../test/uitest.py) `close`, and the window's part
[test/screentest.py](../test/screentest.py) `closing`; 16 planted mistakes, all noticed.)

Nobody is asked in a test's window (`-N`), nor with `-f`, which keeps the devices on cycle time, so
that nothing says IRIX is up. And the other ends come without a question, too: Ctrl+C in the console
or its close box, `-c`, the input's end with `-e`, and Windows logging off or shutting down, which
only the interface holds up ([interface.md](interface.md#starting-and-stopping)).

### 3.10 Memory: `sys/mem.asm`

All the memory that B2R has of its own is in one range of addresses, 64 GiB (`MEM_SPAN`) from
16 TiB on (`MEM_BASE`, 0x1000_0000_0000), with the program itself right in front of it. `mem_start`
reserves the range as the program starts. That costs nothing: memory comes with what is made in it.
No other module asks Windows for any.

| from the base | what is there |
|---|---|
| -16 MiB | the program, 1.5 MiB: its code, its tables, the modules' small variables |
| 0 | the guest's RAM, 16 GiB at most: a host address less the base is the guest's physical address |
| 16 GiB + 2 MiB | the **regions**, what lasts a run: `MEM_GET` ([sys/mem.inc](../sys/mem.inc)) makes so many bytes of zeros, with a name |
| 32 GiB | the **blocks**, what comes and goes: a file read, a capture, a copy's lists (`mem_take`, `mem_give`; `os_valloc` and `os_reserve` in sys/osutil.asm) |

A 4D/480 with 256 MiB has 20 regions, 1,099 MiB together:

| region | MiB |
|---|---|
| the modules' arrays, and the boards' (below) | 4, 4.6 |
| guest RAM | 256 |
| the RealityEngine pipe: `pipe_t` and its arrays ([re.md](re.md#a-pipes-state)) | 271.9 |
| the boot PROM, the IO3 PROM, the GE8 PROM's image | 0.2, 0.3, 0.3 |
| the CP's translated code, the GEs', and the table of theirs | 4, 32, 4 |
| the CPUs, `cpu3_t` (3.4) | 8 of 2 |
| the decoded pages ([fast-core.md](fast-core.md)) | 130 |
| the page JIT's code and its own tables | 376 |

A second pipe adds another `pipe_t` with its arrays and translated code. The decoded pages and the
JIT's code grow with the number of CPUs. `python tools/livestate.py mem` lists a running
emulator's regions and blocks ([tools.md](tools.md)).

- **A module's variables.** What is larger than a page (4 KiB) is an **array**: declared as
  `NAME_ptr: array BYTES`, it leaves the module a pointer among its variables and is made in a
  region when the program starts. What only some runs need is made when that is known: the boards'
  arrays, the interface's, and a CPU core's translator's, which are in the JIT's memory. In these
  documents and in the code's comments the name without `_ptr` is the array. The other variables
  are the program's own data, 403 KB. A third of that is the log's buffers, larger than a page as
  they are, since the log has to work when memory doesn't.
- **The addresses are the same every run,** the variables' too. The range's base is fixed, the
  program is linked for the 16 MiB in front of it (build.ps1: `/base`, `/dynamicbase:no`), and a run
  asks for its regions in the same order as the last one with the same options. With something else
  at the base, the range goes wherever there is room, and the rest follows; and Windows may put the
  program itself elsewhere, where its place is taken or a security setting says so. No address
  stands in it in full, so nothing has to be changed for that ([size.md](size.md)).
- **A region starts at a multiple of 2 MiB**, at least 64 KiB of nothing after the one before it:
  what runs past a region's end faults. None is given back. Without the memory for one, the run
  ends (3.9).
- **A block starts at a multiple of 64 KiB**, in the first place that is large enough, with as much
  of nothing behind it. Given back, its memory is Windows' again and its addresses are free.
- **2 MiB pages** (`MEM_LARGE`): the guest's RAM, the CPUs, the decoded pages and the page JIT's
  code have them when the user holds "Lock pages in memory" (SeLockMemoryPrivilege) and Windows
  can find them; the log says so (`b2r: 2 MiB pages for ...`). They are locked in the host's
  RAM for the run. The RealityEngine's memory doesn't: its replays ran no faster on them.
- **Outside the range** are only Windows' own things: the views of the disk and CD images and of
  the page shared with the interface, what the clipboard and a drag take over, the threads' stacks,
  and Vulkan's and the graphics driver's memory.
- **How it is held.** Windows makes no 2 MiB pages inside a plain reservation: asked for them
  there, it gives 4 KiB ones without saying so (seen 2026-12-10, Windows 11 26300). So the range is
  a placeholder (`VirtualAlloc2`, Windows 10 1803 on), off which each region is split; the blocks'
  part is a plain reservation in it. gfxview and getest have no use for large pages and hold it all
  as a plain reservation, so that the regression can free a run's memory in one call
  (test/inproc.asm).
- **Checked** by `build.ps1 -Test` ([test/memtest.py](../test/memtest.py)): regions and blocks at
  random, compared with a model and looked at page by page, with eight threads and without memory;
  and in the sources and in `build/b2r.map`, that nothing else asks Windows for memory, that no
  variable is larger than a page but the log's three, and that the program is in its place.

Decision (Ty, 2026-12-08 and 2026-12-28): all of the emulator's memory in one reservation, the
modules' variables as well.

---

## 4. The module interface: `sys/sys.inc`

### 4.1 Time

Device state is computed lazily from time when it is accessed. Whatever must happen without an
access, such as a timer interrupt, is caught up by the per-round `node_tick`. So interrupts are
seen with up to one quantum of latency on cycle time, a deliberate simplification, and on host
time up to a device step more (the device clock moves every `DEV_CYCLES` of CPU 0, 3.5).

Devices read **the device clock** (`DEVCLOCK`, `sys/sys.inc`), one of two times, in the run's CPU
cycles (`g_cpu_hz` a second):

- **Cycle time** (no window, no `--ether` and no `--sound` to an output, or `-f`): the device's
  CPU's cycle, `r3k_t.now`.
  Valid inside a bus callback, where the core has stored it. Devices that aren't on a CPU board use
  CPU 0's.
- **Host time** (the window, `--ether` or `--sound`, section 3.7): `g_dev_now`, the same for every CPU,
  moving between quanta.

| Reads | What |
|---|---|
| the device clock | DUARTs' X1 (`x1_now`), the SmartWatch (`rtc_now`), the RealityEngine retrace (`mpg_vsync`), the polls of the window's mouse and keys (`dev_due`) |
| its own choice, per chip | the 8254: cycles from each programming of counter 2 to the next acknowledge of timer 0, then the device clock. IRIX times instructions with it before starting the clock, and wants cycles there (`sys/i8254.asm`). An acknowledge from the boot PROM (Status.BEV set) doesn't count: the PROM's timer test wants cycles too (`sys/ip17.asm t0_ack`, `sys/node.asm lr_tack`) |
| as CPU 0's 8254 (IP17) | the R4400's Count: the device clock while that 8254 is on it, else the CPU's cycles (`sys/ip17.asm ip17_count`, the core's `r4k_count_src`: [r4k.md](r4k.md)). IRIX 6.2's UST is Count summed, and it is SGIQuake's clock ([irix-software.md](irix-software.md#sgiquake-on-the-crimson)); on the CPU's cycles it ran fast while the CPU ran flat out and slow while it napped |
| CPU 0's cycles; with the CPUs on threads the device clock when that goes faster (`scsi_now`) | the WD33C93's commands: the guest doesn't read them as a clock, and a disk faster than real is welcome |
| CPU 0's cycles, always | `-c` / `-P` / `-A`, `pace`; on the Onyx with its CPUs on threads `-c` and `-P` count the device clock (`mt19_ahead`) |

Device ticks come from the clock with a 32.32 fixed-point ratio: `ticks = (clock * g_tick_mul) >>
32`, `g_tick_mul = (DEV_XTAL_HZ << 32) / g_cpu_hz`, with `DEV_XTAL_HZ` = 3.6864 MHz for both the
8254's CLK2 and the 2681's X1 on the Power Series ([sys/sys.inc:171-175](../sys/sys.inc#L171); Ty's
notes). The 8254 uses `g_pit_tick_mul`, from the board's `BOARD_PIT_HZ`, which is `DEV_XTAL_HZ`
unless the board file sets it: 10 MHz on the IP17 ([sys/sys.inc:176-183](../sys/sys.inc#L176),
[i8254.md](i8254.md)). `sys_select` works both out once the run's clock is known
([sys/machine.asm:551-561](../sys/machine.asm#L551)).

### 4.2 The node

`node_t` ([sys/sys.inc:363-412](../sys/sys.inc#L363)) is one CPU and everything local to it;
the core's `bus_ctx` is the node, so every access knows which CPU made it.

| field | meaning |
|---|---|
| `cpu` | the `r3k_t` |
| `id` | MP Bus ID = CPU number (0..7) |
| `isrc` | the 11 local interrupt sources (`ISRC_*`) |
| `pins` | pins last given to the core (-1: never) |
| `bet` | MP Bus error type latched in the MPSR |
| `led` | LED / 3-way disable register (pa 0x1f200001) |
| `tw`, `tw2` | 3-way status registers 1 and 2 |
| `tid`, `pins_dirty`, `event` | `-M`: the CPU thread's id, pins posted from another thread, the thread's event |
| `l2tag`, `l2data` | the L2 arrays |
| `wcycle` | for write handlers: the cycle the current write completes on the bus |
| `q_wr`, `q_rd`, `snooped`, `snoop_pa` | counters for `idle.asm` (section 7) |
| `rd_ring`, `rd_bad`, `iw` | `idle.asm`'s loops that refill a line: the last 4 refills, the other bus reads, the watched lines (section 7) |
| `wg_n`, `wg_pa` | the write grants made since the last `wg_none` ([l2.md](l2.md#write-grants)) |
| `pit`, `duart[3]`, `sbcc` | the device states (`pit_t`, `duart_t`, `sbcc_t`, also defined in `sys.inc`) |

### 4.3 How a device gets its addresses

There is no run-time registration. The decode is hand-written in `sys/node.asm`, and devices are
plain functions it calls:

- **On the Power Series** `dev_of` ([sys/node.asm:444-501](../sys/node.asm#L444)) turns a pa into
  the number of the device that answers there, `D_*`: a table with a byte for each MiB from
  0x17000000 to 0x1fffffff (`dev_tab`), which covers the MP Bus slots with a device in them and the
  CPU-local space, and a few comparisons for the rest. `read_word` / `write_word` send memory space
  to the L2 and everything else to the device's handler (`rd_tab`, `wr_tab`). In the MP Bus device
  window the ID is `pa[25:22]`: ID 15 is `io_read` / `io_write`, IDs 12 and 13 are `mpg_read` /
  `mpg_write` (through their pstat wrappers `mpg_read_t` / `mpg_write_t`). Each handler checks the
  exact offsets it answers and sends the rest to the unknown handlers.
- A **new device** means a handler pair in `node.asm`, or a module with `*_read` / `*_write`
  entry points called from it, plus an entry in the decode (and in `sys/ip17.asm`'s for the
  IP17).

Handler conventions ([sys/node.asm:68-74](../sys/node.asm#L68)):

- A read handler is `u64 handler(node_t *, u32 pa)`. It returns the value in `eax` and extra
  latency in `rax[63:32]`; `0xffffffff` there means a bus error.
- A write handler is `void handler(node_t *, u32 pa, u32 data, u32 be)`, with the completion
  cycle in `node->wcycle`.
- `pa` is word aligned. `data` and `be` are in host lanes (r3k.inc section 2: `be` bit i = host
  byte i = guest byte 3 - i).
- Byte-wide devices answer in guest byte 0 = data bits 31:24 = host lane 3 (`BE_LANE3`,
  [sys/sys.inc:583-585](../sys/sys.inc#L583)).

Exported entry points ([sys/sys.inc:531-572](../sys/sys.inc#L531)):

| module | functions |
|---|---|
| node | `node_bus_read`, `node_bus_write` and their counted forms `node_bus_read_t`, `node_bus_write_t` (the cores' callbacks), `node_init`, `node_update_pins`, `node_tick`, `node_log_access`, `node_now`, `node_bus_error(node, type, pa)` (another module latches an MP Bus error, e.g. the IO board finding no VME card) |
| idle | `idle_skip`, `idle_after`, `idle_report`, `g_idle_off` |
| 8254 | `pit_init`, `pit_read`, `pit_write`, `pit_tick`, `pit_t0_ack` |
| DUART | `duart_init`, `duart_read`, `duart_write`, `duart_tick`, `duart_rx(node, index, channel, ch)` (1 = taken); `kbd_tx` |
| SBCC | `sbcc_init`, `sbcc_read`, `sbcc_write`, `sbcc_send(source id, cpu, status)` (a device's Sync Bus interrupt) |
| IO board | `io_read` (value, latency << 32; bus error in the high half), `io_write` |
| log | `log_char`, `log_str`, `log_hex32`, `log_hex8`, `log_dec`, `log_nl`, `log_flush`, `con_putc`, `con_flush` |

Shared globals ([sys/sys.inc:521-528](../sys/sys.inc#L521), held by
[sys/machine.asm:108-143](../sys/machine.asm#L108)):

| global | meaning |
|---|---|
| `g_node[MAX_CPUS]` | the nodes, the first `g_ncpus` of it |
| `g_ram`, `g_ram_size` | RAM, host-native words |
| `g_prom`, `g_prom_mask` | the PROM image and its size - 1 |
| `g_trace` | `TRACE_*` bits |
| `g_quit` | nonzero: the host loop stops |

`sys/machine.asm` also holds `g_dev_host` / `g_dev_now` (the device clock), `g_fx_ctx` (the fast
core's decoded pages once it runs), `g_mt` (`-M`), `g_watch` (`-w`), and the machine (section 2):
`g_family`, `g_ncpus`, `g_cpu_hz`, `g_tick_mul`, `g_pit_tick_mul`, `g_io_lat` and `g_board`.
`mt_pins` is the board's, through a thunk.

The core API the node uses is r3k.inc section 12 ([r3k.md](r3k.md)):

- `r3k_run(cpu, cycles)`;
- `r3k_set_pins(cpu, int_pins, cpcond)`;
- the bus contract: `bus_read(ctx, pa, nwords, dst)` returns extra latency or < 0 for a bus
  error, and `bus_write(ctx, pa, data, be, cycle)`. The core's `bus_ifetch` byte says whether a
  read is an instruction fetch.
- write grants `r3k_wgrant` / `r3k_wrevoke` / `r3k_wrevoke_all`.

Callbacks may call only `r3k_stop`, `r3k_set_pins` and the grant calls. The fast core's
interface (`r3k_fx_run`, `r3k_fx_written`, `fx_partial`) is r3k.inc section 14
([fast-core.md](fast-core.md)).

### 4.4 Interrupt lines

Each node keeps its 11 local sources in `isrc` with the bit assignment of Ty's 2018 notes;
`node_update_pins` ORs them onto the six R3000 pins and calls `r3k_set_pins` only when they
change ([sys/sys.inc:220-240](../sys/sys.inc#L220),
[sys/node.asm:136](../sys/node.asm#L136)):

| pin (Cause bit) | sources |
|---|---|
| Int0 (IP2, SGI `CAUSE_IP3`) | SBCC level 0 |
| Int1 (IP3) | SBCC level 1, DUART0, DUART1, DUART2 |
| Int2 (IP4) | SBCC level 2, 8254 timer 0 |
| Int3 (IP5) | none from the system: the R3010's FpInt, ORed in by the core |
| Int4 (IP6) | SBCC level 3, 8254 timer 1 |
| Int5 (IP7) | SBCC level 4, MP Bus error |

- Timer 0, timer 1 and the bus error are latched in `isrc`. A read of pa 0x1f100000, 0x1f180000
  or 0x1f080000 clears them.
- The CpCond inputs are driven 0; whether the WB2 empty flag reaches CpCond0 is unknown (Ty's
  notes).
- Detail: [cpu-board.md](cpu-board.md). The IP17's wiring ("IP17 shifts down") is in
  `sys/ip17.asm`'s header ([ip17.md](ip17.md)).

A device raises an interrupt by setting its `isrc` bit and calling `node_update_pins`. That
works from inside a bus callback, and also on another CPU's node, e.g. an SBCC message to CPU 1
sent while CPU 0 runs; with `-M` the pins are then posted to that CPU's thread
([cpu-board.md](cpu-board.md#interrupts)). IO board and RealityEngine interrupts travel as Sync
Bus messages through `sbcc_send` to the destination CPU's SBCC ([sbcc.md](sbcc.md),
[ioboard.md](ioboard.md)).

### 4.5 Trace flags

`g_trace` bits ([sys/sys.inc:243-248](../sys/sys.inc#L243)):

| flag | value | set by |
|---|---|---|
| `TRACE_UNKNOWN` | 1 | on by default; `-q` clears it |
| `TRACE_DEV` | 2 | `-t` |
| `TRACE_LED` | 4 | `-v` |
| `TRACE_SBCC` | 8 | `-t` |
| `TRACE_SCSI` | 16 | `-S` |
| `TRACE_DUART` | 32 | `-U` |

---

## 5. Board configurations: `sys/boards/*.inc`

A board's own modules (section 2) include one board file through `sys.inc`, chosen by
`-dBOARD_IP15`, `-dBOARD_IP13`, `-dBOARD_IP7`, or `-dBOARD_IP17`, `-dBOARD_IP19` and `-dBOARD_IP25`
(the IRIS Crimson and the Onyx, which are not of this family: 5.3 to 5.5)
([sys/sys.inc:72-85](../sys/sys.inc#L72)); the shared modules include none, and
read the board from `g_board`. Of the IP7 family's modules only the description,
`sys/psboard.asm`, is a board's own. Each IP7-family board file includes `ip7family.inc`
first and then defines what differs. Software calls all three boards "IP7" (Ty's notes, "Power
Series CPU boards").

### 5.1 What the family shares: `ip7family.inc`

Sources named in the file are Ty (2026-10-23..25) and the IRIX headers Ty pasted
([sys/boards/ip7family.inc:9-22](../sys/boards/ip7family.inc#L9)).

| constant | value | meaning |
|---|---|---|
| `BOARD_FAMILY` | 7 | the family (`board_t.family`, `g_family`: `FAMILY_PS`) |
| `MPSR_STATIC` | 0x08 | MPSR board bits 7:3 = 0x08; bit 4 = 0, FP present. IP13 and IP15 read the same as IP7 (Ty). |
| `MPSR_BEI_BIT`, `MPSR_BET_SHIFT`, `MPSR_T0_BIT`, `MPSR_T1_BIT` | 19, 16, 5, 6 | bus error pending (active low), error type 18:16, timer pending bits |
| `BOARD_SBCC_SPLIT` | 1 | SBCC 16-bit registers on data bits 23:16 + 7:0 (Ty) |
| `BOARD_L2TAG_PA`, `BOARD_L2DATA_PA` | 0x1c800004, 0x1c000000 | L2 diagnostic windows (IRIX `IP7STAG_BASE_ADDR`, `IP7SDATA_ADDR`) |
| `BOARD_HAS_IB` | 0 | IP5's read buffer windows: absent (defined, not used by any module) |
| `BOARD_3WAY_TRIG_PA`, `BOARD_3WAY_STAT_PA` | 0x18000000, 0x1fe00000 | 3-way trigger and status (`THREEWAY_TADDR`, `THREEWAY_STAT1/2`) |
| `BOARD_HAS_DUART2` | 0 | no DUART2 on the IP7 class (Ty believes the 4D/310's IP13 has none either) |

`sys.inc` itself adds `BOARD_DMA_SNOOP` = 1 on every board (the IO board and the MPG call
`l2_dma` before they read or write memory by DMA and `l2_written` once they have written it,
[l2.md](l2.md)), `BOARD_PIT_HZ` (the 8254's
CLK2, 4.1) and `BOARD_LANCE` (1 unless the board file sets it to 0, which none does:
[ioboard.md](ioboard.md)).

### 5.2 Per board

| | IP7 | IP13 | IP15 |
|---|---|---|---|
| systems (`--system`) | 4D/220, 240, 280 | 4D/310, 320, 340, 380 | 4D/420, 440, 480 |
| `BOARD_CPUS` | 2 | 2 (the 4D/310 has 1: `--system 4D/310`) | 2 |
| `BOARD_MHZ` (`--cpu-mhz`) | 25 | 33 | 40 |
| `BOARD_CPU_HZ` | 25,000,000 | 33,333,333 | 40,000,000 |
| I-cache / D-cache | 64 KiB / 64 KiB | 64 KiB / 64 KiB | 64 KiB / 64 KiB |
| L2 (`BOARD_L2_BYTES`) | 256 KiB | 256 KiB | 1 MiB |
| L2 tag field (`BOARD_L2_TAG_SHIFT`): a line's pa without its place in the L2, shifted right | shift 16: pa[27:18] in bits 11:2 | shift 18: pa[27:18] in bits 9:0 | shift 18: pa[27:20] in bits 9:2 |
| `BOARD_IREFILL` / `DREFILL` (words) | 4 / 4 | 4 / 4 | 4 / 4 |
| `BOARD_RD_LAT` / `RD_WORD` | 4 / 1 | 5 / 1 | 6 / 1 |
| `BOARD_WR_LAT` | 4 | 5 | 5 |
| `BOARD_PROM_EXTRA` / `IO_EXTRA` | 5 / 5 | 7 / 7 | 8 / 8 |

Evidence:

- **Known (Ty, 2026-10-23):** the systems, CPU counts, clocks and cache sizes. The PROM-time
  cycle counts don't depend on the timing values: the PROM times with the 8254
  ([sys/boards/ip15.inc:8-9](../sys/boards/ip15.inc#L8)).
- **Fitted from ide:** the IP15 tag layout. ide's L2 setup uses mask 0x33fc for a 1 MiB L2, and
  its SDENDIAN test expects tag 0x10 for pa 0x400000
  ([sys/boards/ip15.inc:25-27](../sys/boards/ip15.inc#L25)).
- **Guess:** the IP7 and IP13 tag layouts. ide knows two 256 KiB tag RAM variants; which board
  has which is a guess ([sys/boards/ip7.inc:22-25](../sys/boards/ip7.inc#L22),
  [sys/boards/ip13.inc:24-25](../sys/boards/ip13.inc#L24)).
- **Guess, every one:** the refill, latency and extra values. "the L2 / read buffer path is not
  described yet" ([sys/boards/ip15.inc:30-31](../sys/boards/ip15.inc#L30)). A 4-word refill
  matches the 16-byte L2 / MP Bus line.

### 5.3 The IP17

[sys/boards/ip17.inc](../sys/boards/ip17.inc) (from Ty): one CPU, an
R4400SC by default (`BOARD_CPU_HZ` = 75 MHz, the MasterClock, half the 150 MHz pipeline clock;
`--cpu-mhz 100` makes the 100 MHz R4000SC, `BOARD_ALT_*`: section 2), 16 KiB primary caches and a 1
MiB secondary (4 MiB when the E2PROM says so), the 8254 at 10 MHz, the LANCE, the SBCC on d[15:0],
DUART2 present, no L2 model and no IP7 3-way. Its latencies are GUESSES. The board module is
[sys/ip17.asm](../sys/ip17.asm); [ip17.md](ip17.md) has the board, its map and its evidence.

### 5.4 The IP19

[sys/boards/ip19.inc](../sys/boards/ip19.inc): an R4400SC at 100 MHz by default
(`BOARD_CPU_HZ` = 50 MHz; `BOARD_CLOCKS` has the 150, 200 and 250 MHz parts), 16 KiB primary caches
and a 1 MiB secondary, and nothing else of this section's: no 8254, SBCC, DUARTs, IO3 or LANCE. Its
latencies are GUESSES. The board module is [sys/ip19.asm](../sys/ip19.asm), which has the CPU
boards, the memory board and the bus; the IO4's modules are shared ones (`sys/io4.asm`,
`sys/s1scsi.asm`, `sys/epcnet.asm`, `sys/fcg.asm`, `sys/sysctlr.asm`), since no other machine's
fast paths go through them. [ip19.md](ip19.md) has the machine, its map and its evidence.

### 5.5 The IP25

[sys/boards/ip25.inc](../sys/boards/ip25.inc): an R10000 at 195 MHz (`BOARD_CPU_HZ` =
97.49 MHz, Count's rate, a little below half of 195: [ip25.md](ip25.md) "The board"), 32 KiB primary
caches and a 2 MiB secondary, and its core (`BOARD_CORE`). [sys/ip25.asm](../sys/ip25.asm) has the
board's description and the Config word at a reset; everything else is the IP19's modules, which ask
`g_family` where the two boards differ.

---

## 6. The physical address map

The R3000 boards' map, from the decode in [sys/node.asm:19-66](../sys/node.asm#L19) and `read_word`
/ `write_word`, against Ty's address map (Ty's notes, "SGI system bus + address map",
authoritative). "Absent" means no bus error *exception*: the access completes (a read returns 0) and
the CPU board latches an MP Bus error: BEI pending (MPSR bit 19 low, Int5) and the type in MPSR bits
18:16. The PROM's `badaddr()` probes depend on this
([sys/node.asm:814-826](../sys/node.asm#L814)). On the fast core RAM is the core's own: it reads
and writes [0, `ram_size`) directly, and the L2s are empty (6.4). The IP17's map is in
`sys/ip17.asm`'s header ([ip17.md](ip17.md)), the Onyx's in [ip19.md](ip19.md) "The physical map"
(with what the IP25 changes in [ip25.md](ip25.md) "The board").

### 6.1 MP Bus space

| pa | Ty's map | emulator | doc |
|---|---|---|---|
| 0x00000000-0x0fffffff | 256 MiB memory; the only cacheable area | RAM [0, `ram_size`) through the CPU's L2 (the accurate core). Above it: a read latches type 0 (NBREAD, guess); a write is dropped with nothing latched (guess). | [l2.md](l2.md) |
| 0x10000000-0x11ffffff | IRIX DIRECT_MEM, "32Mb of phys mem"; meaning unknown | alias of RAM from pa 0 (up to `ram_size`), straight to memory, not through or snooped by the L2. GUESS; the PROM keeps its early stack and variables here. | [l2.md](l2.md) |
| 0x12000000-0x13ffffff | VME A24 via the primary IO board | loopback through the IO3's A24 mapper (`io_vme_read` / `io_vme_write`) | [ioboard.md](ioboard.md) |
| 0x14000000 + n * 4 MiB | MP Bus device ID n = pa[25:22] | see 6.2 | |
| 0x18000000-0x1fffffff | reserved on the MP Bus; CPU-local devices | per-CPU decode, see 6.3 | [cpu-board.md](cpu-board.md) |
| 0x20000000-0x3fffffff | VME A32 via the primary IO board | loopback into memory, unmapped or through the mapper | [ioboard.md](ioboard.md) |
| 0x40000000-0xefffffff | unknown; secondary IO board VME at 0x52000000 / 0x60000000 | absent: reads latch type 5 (IOEACK), writes type 4 (IOWACK, guess) | |
| 0xf0000000-0xffffffff | TOPMEM, "back door memory", a mirror of memory from pa 0 | RAM again, straight to memory (not through the L2); the PROM sizes memory through it. Beyond `ram_size`: as for no RAM. | [l2.md](l2.md) |

### 6.2 MP Bus device slots (0x14000000 + n * 0x400000)

| ID | pa | Ty's map | emulator |
|---|---|---|---|
| 0-7 | 0x14000000-0x15ffffff | CPU 0-7 (contents unknown) | absent |
| 8, 11 | 0x16000000, 0x16c00000 | unknown, maybe never used | absent |
| 9, 10 | 0x16400000, 0x16800000 | primary / secondary graphics FIFO (some options) | absent |
| 12 | 0x17000000 | primary graphics control region | the RealityEngine MPG with `-G` (`sys/mpg.asm`, [re.md](re.md)); otherwise `mpg_read` answers as absent, so the PROM's probe of 0xb7000000 takes a bus error |
| 13 | 0x17400000 | secondary graphics control region | RealityEngine pipe 1's MPG with `--pipes 2` ([re-pipes.md](re-pipes.md#the-machine)); otherwise absent |
| 14 | 0x17800000 | secondary IO board | absent |
| 15 | 0x17c00000 | primary IO board (required) | IO3 (`sys/ioboard.asm`): ID 0x17fffff0, PROM 0x17e00000, NVRAM 0x17f10000, SCSI 0x17f08000 / 0x17f0c000, switches 0x17f30000, interrupt mask and vectors, VME A16 (0x17c00000-0x17c1ffff, always absent); see [ioboard.md](ioboard.md), [ds1216.md](ds1216.md), [scsi.md](scsi.md) |

Absent slots latch type 5 on reads and type 4 on writes.

### 6.3 CPU-local space (0x18000000-0x1fffffff, a separate set per CPU)

| pa | device | doc |
|---|---|---|
| 0x18000000 | 3-way trigger (write) | [cpu-board.md](cpu-board.md), [l2.md](l2.md) |
| 0x1c000000-0x1c7fffff | L2 data RAM window, repeating every L2 size | [l2.md](l2.md) |
| 0x1c800004 + 16 n | L2 tag of line n (any word of the 16-byte block; window 0x1c800000-0x1cffffff repeats every L2 size) | [l2.md](l2.md) |
| 0x1e000000-0x1effffff | SBCC: locks 0x1e000000, registers 0x1e400000, diagnostic locks 0x1ec00000 | [sbcc.md](sbcc.md) |
| 0x1f000000 | MPSR (read only) | [cpu-board.md](cpu-board.md) |
| 0x1f080000 | read: clear the MP Bus error interrupt | [cpu-board.md](cpu-board.md) |
| 0x1f100000 / 0x1f180000 | read: clear timer 0 / timer 1 | [cpu-board.md](cpu-board.md) |
| 0x1f200001 | LED / 3-way disable register (byte, data bits 23:16) | [cpu-board.md](cpu-board.md) |
| 0x1f400000-0x1f4000ff | DUART2: not on the IP7 class | [duart.md](duart.md) |
| 0x1f600000-0x1f60000f | 8254 | [i8254.md](i8254.md) |
| 0x1f800000-0x1f8000ff | DUART0: even CPUs only | [duart.md](duart.md) |
| 0x1fa00000-0x1fa000ff | DUART1: every CPU | [duart.md](duart.md) |
| 0x1fc00000-0x1fdfffff | boot PROM, mirrored every PROM size (mirroring: GUESS) | [cpu-board.md](cpu-board.md) |
| 0x1fe00000 / 0x1fe00010 | 3-way status registers 1 and 2 | [cpu-board.md](cpu-board.md), [l2.md](l2.md) |

Everything else in this range is **unknown**: a read returns 0 after `BOARD_IO_EXTRA` cycles, a
write is dropped, neither latches a bus error, and both are logged while `TRACE_UNKNOWN` is on
([sys/node.asm:64-66](../sys/node.asm#L64), [sys/node.asm:807](../sys/node.asm#L807)). Ty's map
gives the same layout. PROM reads cost `BOARD_PROM_EXTRA` and every other local device
`BOARD_IO_EXTRA` extra cycles.

### 6.4 The bus callbacks

`node_bus_read` ([sys/node.asm:512](../sys/node.asm#L512)):

- Counts the read in `q_rd`.
- A 4-word refill of one aligned line below 0x10000000 asks the L2 once (`l2_read` for data,
  `l2_fetch` for instructions, chosen by the core's `bus_ifetch`).
- Anything else goes word by word through `read_word`, a single word by a short way. The extra
  latency is the largest any word asked for, and a bus error from any word fails the whole read.

`node_bus_write` ([sys/node.asm:607-668](../sys/node.asm#L607)):

- Counts the write in `q_wr` unless it is a "silent" RAM store, one that writes what the word
  already holds.
- Records `wcycle`.
- While a 3-way transfer is armed, partial-word writes go to `mpg_3way` instead of memory.
- Otherwise it calls `write_word`, which logs the `-w` watchpoint first and offers RAM lines to
  the core as write grants (`wg_offer`).

On the fast core the core calls these only for what isn't RAM (devices, DIRECT_MEM, TOPMEM, the
PROM's data words) and, while a 3-way transfer is armed (`fx_partial`), for partial stores to RAM
([cpu-board.md](cpu-board.md), [fast-core.md](fast-core.md)).

---

## 7. Idle-CPU skipping: `sys/idle.asm`

An SMP IRIX keeps its idle CPUs spinning in the kernel's idle loop, which polls the run queues.
Emulated, each such CPU would take a full share of the host thread. `idle.asm` spots any **pure
polling loop**, a cycle of states that only reads the caches. It doesn't run such a CPU until
something it could read changes ([sys/idle.asm:5-54](../sys/idle.asm#L5)). Nothing in it knows
IRIX. It works on the accurate core; the fast core has its own detector, `sys/fxidle.asm` (7.5).

### 7.1 Detection

`idle_after(cpu)` runs after every quantum the CPU actually ran
([sys/idle.asm:212-413](../sys/idle.asm#L212)).

1. **Candidate.** The quantum must have had no state-changing bus write (`node.q_wr` = 0), no
   granted store that changed memory (`r3k_t.wg_changed` = 0) and no exception (`stat_exc`
   unchanged). Otherwise the counters reset and nothing happens.
2. **Back-off.** If `wait_q[cpu]` is nonzero, it is decremented and nothing happens.
3. **Probe.** The CPU is stepped one cycle at a time (`r3k_run(cpu, 1)`), at most
   `PROBE_CYCLES` = 1024 cycles.
   - Each time the fetch PC returns to the PC the probe started at, a 512-byte **snapshot** is
     taken (`snapshot`, [sys/idle.asm:115-166](../sys/idle.asm#L115)): fetch PC, `int_req` and
     `if_blocked`, the pipeline latches (L_rd to L_wb), the GPRs, HI and LO, the 16 COP0 words,
     `cpcond`, `int_pins`, `fp_irq`, the 32 FGRs and FCR31.
   - Each snapshot gets a hash (four interleaved CRC32C chains), and up to `MAX_SNAPS` = 32 are
     kept.
4. **Match.** A snapshot equal to an earlier one counts when the hash matches, the bytes compare
   equal and either `q_rd` hasn't changed since (no bus read at all) or the reads in between are
   a loop's refills of lines it holds (below). The CPU is then marked **idle**: `snooped` is
   cleared, its current `int_pins` are remembered, and the back-off resets.
5. **Failure.** The probe fails on any exception, state-changing write or changing granted store,
   on running out of cycles, or on running out of snapshots. Then `backoff = 2 * backoff + 1`,
   capped at `BACKOFF_MAX` = 4096 quanta, and that many quanta pass before the next probe. Loops
   that merely happen to make no stores therefore cost next to nothing.

**Loops that refill a line.** IRIX's idle path also polls words
that other CPUs keep writing, and a D-cache conflict inside the loop then refills a line or two
from memory every pass: never a repeat with no bus access. So a repeat is also accepted with up to
4 bus reads since the earlier snapshot, if none of them was uncached (`node_t.rd_bad` unchanged)
and each data line read (`node_t.rd_ring`, the last 4) is held in this CPU's L2 (`l2_holds`).
Those lines become `node_t.iw[0..3]`, and `l1_inval` wakes the CPU when one is taken away from its
L2, just as for a D-cache word ([sys/idle.asm:33-40](../sys/idle.asm#L33)). An idle 8-CPU IRIX
desktop went from 416 to 1630 Mcycles/s with it.

Deliberately not compared: cache contents, the write buffer and stream state, the micro-TLB
(timing only, per the header). The core computes Random from time and doesn't store it, so it
isn't in the snapshot either.

The probe's cycles are real execution, not a dry run: a probed CPU ends its round up to 1024
cycles beyond its quantum.

### 7.2 What counts as a write

`q_wr` comes from `node_bus_write` ([sys/node.asm:607-624](../sys/node.asm#L607)):

- every device write;
- every RAM write that changes the word.

A silent store, one that writes what the word already holds, doesn't count. IRIX's console CPU
calls `conbuf_flush` from the idle loop and saves the same registers on its stack each pass, so
without this rule it would never look idle. Once a quantum already has a counted write, the check
is skipped. Stores the core merges into granted lines make no callback; the core
sets `wg_changed` when one changes memory.

### 7.3 Waking

`idle_skip(cpu)` runs before each of the CPU's quanta
([sys/idle.asm:175-209](../sys/idle.asm#L175)). An idle CPU wakes, and runs that quantum, when any
of these holds:

- **`node.snooped` is set.** `l1_inval` (`sys/l2.asm`) cleared a valid entry of this CPU's
  D-cache, or took away a line in `node_t.iw`: another CPU's write or an IO write took the line
  from this CPU's L2, and L1 inclusion removed it from the D-cache. Every word the loop reads hits
  the D-cache or one of its watched lines, so writes to lines it doesn't hold can't matter and
  don't wake it. The CPU itself isn't running, so it can't replace its own lines meanwhile.
- **`r3k_t.int_req` is set:** an interrupt is requested.
- **`int_pins` differ** from their value when the CPU went idle.

Otherwise it returns 1. The run loop then advances the CPU's clock by the quantum and adds it to
`stat_bubble`.

**Safety.** The skipped CPU wrote nothing, so skipping changes only timing: a waiting CPU wakes
up to one quantum later than it would have. The wake-up usually finds the loop again with
different register values (those loaded from the changed data), so it is probed afresh, cheaply.

### 7.4 Statistics and switches

- `-I` sets `g_idle_off`: neither detector probes, so no CPU is ever idle.
- `idle_report` (from `-P`) logs per CPU, then clears the counts:
  - quanta skipped;
  - wake-ups by snoop / by interrupt;
  - probes that found a loop / didn't, and why not (`why=`: an exception, a write, out of cycles,
    out of snapshots, a repeat that can't be watched);
  - the line of the last snoop wake-up (`snoop_pa`).
- `g_idle_active` is what the host's `dev_wait` looks at (3.7): set by a quantum that wrote
  something or took an exception, and by a probe that failed on either (`.fail_why`, causes 0 and
  1); on the fast core by any quantum it ran (7.5).
- `g_skip_hold` (`host/b2r.asm` `skip_hold`, each round): set on cycle time while the pipe has
  a thread of its own and work in flight (`-f` with `-H` given, or `-M` before its threads take
  over); neither detector skips a CPU while it is set, so an idle guest's time doesn't run past
  the pipe's work ([timing.md](timing.md) R3).

Measured effect (October 2026, the accurate core): one SPEC copy on 8 CPUs went from 781 s to
225-252 s. Idle CPUs still wake about 1000 times per
second each, from writes to `Runq`, `bdflushcnt` (false sharing within a 16-byte line) and kernel
heap words.

### 7.5 On the fast core: `sys/fxidle.asm`

The fast core has no pipeline latches, D-cache or L2 to watch, so `fxi_skip` / `fxi_after` do
the same job another way ([sys/fxidle.asm:4-53](../sys/fxidle.asm#L4)):

- **Probe.** After a quantum, a CPU not in a back-off is stepped one instruction at a time (up to
  `PROBE_STEPS` = 2048), with a snapshot of its architectural state each time the PC is back at the
  first one. Each load's line is recorded (at most `PROBE_LINES` = 32); a store is allowed only if
  it is silent; anything outside RAM, kuseg code, SWL/SWR, COP2/3 memory operations or an
  exception fails the probe.
- **Watch.** When a snapshot repeats, the lines the loop read are listed in the fast core's
  context (`fx_ctx_t.wlines`, their pages marked `FXC_WATCH`), each with the CPUs watching it.
- **Wake.** A store into a listed line, by a CPU or an IO write (`l2_written` → `r3k_fx_written`),
  wakes the CPUs watching it, and only those; an interrupt request or a pin change wakes a CPU
  too. A woken CPU leaves the list and re-probes.
- **Threads.** With `-M` every CPU probes and skips on its own thread: the scratch is per CPU and
  the list changes under a spin lock.
- **Busy.** `fxi_after` marks the guest busy (`g_idle_active`, 3.7) for any quantum it ran: the
  fast core doesn't see its own stores.

`fxi_report` (`-P`) logs `fxidle:` with the same kinds of counts. `-I` turns it off too.

---

## 8. Logging: `sys/log.asm` and the access log

`log.asm` keeps two independent buffered byte streams
([sys/log.asm:5-21](../sys/log.asm#L5)):

| stream | functions | handle | content |
|---|---|---|---|
| log | `log_char`, `log_str`, `log_hex8/32/64`, `log_dec`, `log_nl` (CR LF), `log_flush` | stderr | diagnostics, traces, reports |
| console | `con_putc`, `con_flush` | stdout | what the guest transmits on CPU 0's DUART1 A (`sys/scn2681.asm`, including the 2681's automatic echo) |

- Each buffer is 64 KiB and flushes itself when within 256 bytes of full. The run loop flushes
  both every `IO_CYCLES` of CPU 0 and at exit.
- Handles are fetched lazily.
- The routines preserve the Win64 callee-saved registers and nothing else.
- The RealityEngine pipes' threads (`-H`) may log too, told apart by their thread ids
  (`g_log_tid`). The characters of each go to a 4 KiB buffer of its own, written out whole at each
  newline, so its lines never mix with another thread's. The console is the CPUs' alone. With `-M`
  the main log buffer is written only under the device lock ([cpu-threads.md](cpu-threads.md)).

**The access log** (`node_log_access`, [sys/node.asm:279](../sys/node.asm#L279)) is how missing
hardware shows itself. One line per access:

```
?cpu0 R 17fffff0 = 00000000  pc bfc00c30  @123456
 cpu1 W 1f600000 = 34000000 be 08  pc bfc01234  @456789
```

- A leading `?` means an access nothing models (`TRACE_UNKNOWN`); a leading space means a
  modelled-device trace (`-t`, `-U`, the `-w` watchpoint, and the always-logged 3-way trigger and
  status writes).
- Then: the CPU, R or W, pa, data, the byte enables for writes, the PC of the instruction in MEM,
  and the cycle.
- Identical consecutive lines (same node, kind, pa, data and PC) are counted and printed once as
  "(repeated n more times)".
- After `UNK_LOG_LIMIT` = 100,000 printed lines, the log prints one notice and goes quiet; only
  the watchpoint word keeps printing. The limit counts every line through `node_log_access`,
  device traces included, although the code's comment calls it the unknown-access limit (the
  notice itself says "unknown accesses and traces").

Other modules log directly with `log_*`: LED writes (`-v`), SCSI (`-S`), SBCC traffic (`-t`),
the RealityEngine's messages, the reports of 3.8.

---

## 9. Multiprocessor operation

What the code shows:

- **CPUs and IDs.** `g_ncpus` CPUs (`--num-cpus`: 1, 2, 4 or 8), CPU n = MP Bus ID n = SBCC id n.
  The pairs 2k and 2k+1 form board k: only the even CPU has DUART0
  ([sys/node.asm:204-226](../sys/node.asm#L204), Ty's notes "SCN2681 DUARTs"). CPU 0 is the console
  CPU: its DUART1 A is the host console, its DUART0 A the keyboard and DUART0 B the mouse
  ([sys/scn2681.asm:69-80](../sys/scn2681.asm#L69)). All CPUs start from reset at the same PROM; the
  PROM and IRIX sort out master and slaves over the SBCC.
- **Scheduling on one thread** (on cycle time, with one CPU, with `--one-thread`, and always on the
  accurate core). One host thread runs the CPUs round-robin in fixed order, a quantum each
  (`QUANTUM` = 4000 cycles by default), then catches up the devices.
  - Within a round, CPU i runs after CPUs 0..i-1 have finished theirs. So CPU clocks differ by
    up to a quantum, plus the last stall's overshoot, plus up to 1024 probe cycles (7.1).
  - A store by a lower-numbered CPU late in its quantum is visible to a higher-numbered CPU at an
    earlier point of its own time.
  - "Simultaneous" lock attempts never collide: whichever CPU runs first wins
    ([sys/sbcc.asm:16-19](../sys/sbcc.asm#L16)).
- **A thread per CPU** (the default on host time, or `-M`, on the fast core:
  [cpu-threads.md](cpu-threads.md)). Once IRIX has every CPU, on cycle time from the switch to the fast
  core on, each runs quanta on a host thread of its own, until the machine starts again; the main
  thread is the system thread meanwhile (3.5). Every device model is guarded
  by one lock, the device lock (`g_bdl`, an SRWLOCK in `sys/mt.asm`), which a CPU holds for a bus
  access and the system thread for its whole step. The SBCC's locks are atomic without it, and a
  CPU's stores for the graphics are gathered and given to the pipe together. Pins raised from another
  thread are posted to the CPU's own ([cpu-board.md](cpu-board.md#interrupts)). An idle CPU's thread
  waits on its event; on cycle time a running CPU doesn't start a quantum `MT_SKEW` or more past the
  slowest running one; `mt_time` keeps the guest's time (`g_time`, the latest running clock) and moves
  the idle CPUs' clocks on. Not deterministic.
- **Memory and coherence.** One RAM array is shared. On the accurate core each CPU has its own L2
  (data only, direct mapped, 16-byte lines, write-back, write-allocate). The L2s keep **Illinois
  (MESI)** coherence with each other, done synchronously: a miss or upgrade acts on the other
  CPUs' L2s at once ([sys/l2.asm:37-44](../sys/l2.asm#L37)).
  - IO DMA (SCSI, the VME loopback, the MPG) snoops through `l2_dma`.
  - L1 inclusion: a line leaving an L2 also leaves that CPU's D-cache (`l1_inval`).
  - Instruction fetches only read the L2.
  - The L2 rules are inferred from ide and not confirmed by Ty. Illinois coherence itself is from
    the public MP Bus sources (Ty's notes, "MP Bus + R3020 source docs").
  - An L2 miss costs no extra time. The 16 MHz MP Bus, its arbitration and its occupancy are not
    modelled.
  - DIRECT_MEM and TOPMEM bypass the L2s and are not snooped.
  - On the fast core the L2s are empty and RAM is read and written in place; DMA writes mark the
    decoded code they cover stale.
  - Details: [l2.md](l2.md).
- **Write grants.** On the accurate core a CPU may store straight into its own L2's M lines
  (`wg_offer`). The L2 revokes the grant before the line stops being M, for example when another
  CPU's miss takes it ([l2.md](l2.md)).
- **Sync Bus.** Each SBCC keeps its own copy of the 64K locks. A normal take or release updates
  every copy at once: the Sync Bus is modelled as instantaneous. Inter-CPU interrupts (`intxmit`)
  and device interrupts (`sbcc_send`) are delivered to the destination node immediately, by
  setting its `isrc` and pins. On one thread, a CPU later in the round sees the interrupt in this
  round, an earlier one in its next quantum. See [sbcc.md](sbcc.md).
- **Checked.** ide's mp group passes 21 tests (12 skipped) on the 2-CPU IP15. IRIX 5.3's MP kernel
  boots with both CPUs, and `runon 0/1` plus a 4-job parallel checksum stress give stable
  results (Ty's notes, "B2R system emulator"). SPEC rate runs on 2, 4 and 8 CPUs validate
  every copy.

---

## 10. `sys/testbus.asm` (the test harness's bus)

The minimal system used by `r3ktest.exe`, not by the system emulator
([sys/testbus.asm:5-29](../sys/testbus.asm#L5)):

| pa | behaviour |
|---|---|
| [0, `ram_size`) | RAM |
| 0x1f000000 | write: halt, recording the code and the completion cycle, then call `stop_fn` |
| 0x1f000004 | write: the low byte to stdout |
| 0x1f000008 | clock: a write records the store's completion cycle (start); a read returns latch - start (low 32 bits) |
| 0x1f00000c | latch: a write records the store's completion cycle |
| 0x1fc00000, 512 KiB | PROM, read only |
| anything else | reads are bus errors, writes are ignored |

The clock is for `t_calib`: IRIX measures the CPU's MHz by starting an 8254 counter with a store,
running a fixed loop and latching the counter with another store, and a test can pin the number of
cycles between the two stores exactly. The runner's `-g 1` sends RAM through these callbacks, and
`-g 2` also write-grants every line stored to; both must match plain RAM. One `testbus_t` per CPU.
See [r3k.md](r3k.md).

---

## 11. What runs today

Each machine's own document has what was tried on it, and what isn't done:

- **The Power Series (IRIX 5.3).** Its boot PROM (IP15 070-040x-008) passes its power-on tests on
  every CPU and reaches the System Maintenance Menu; SGI's diagnostics
  ([diagnostics.md](diagnostics.md)). IRIX 5.3, installed from its CD on 1 to 8 CPUs, runs
  multi-user on up to 8, with the X server, 4Dwm and SGI's IRIS GL and OpenGL programs on one
  RealityEngine pipe or two ([re.md](re.md), [re/demos.md](re/demos.md)). IDO 5.3 and Fortran 77 are
  installed, all 30 benchmarks of SPEC CPU89/92 build and validate, and 21 programs of SPEC CPU2000
  run.
- **The IRIS Crimson (IRIX 6.2; [ip17.md](ip17.md)).** Its PROM's power-on tests and SGI's
  diagnostics; IRIX 6.2, installed from its CDs, with xdm's login and the Indigo Magic desktop on
  one pipe or two; MIPSpro 7.3 in o32 and n32; all 18 benchmarks of SPEC CPU95.
- **The Onyx (IRIX 6.5.22; [ip19.md](ip19.md), and [ip25.md](ip25.md) with R10000s).** Its PROMs'
  power-on tests and SGI's field diagnostics; IRIX 6.5.22, installed from its CDs, on 1 to 24 CPUs,
  with the RealityEngine2's desktop and GL programs on one, two and three pipes; SPEC CPU95 and
  CPU2000.

**Not modelled:** ECC, VME cards (A16 always absent; A24/A32 only loop back into memory), the
secondary IO board, other graphics options, the IP5 and IP9 boards.

---

## 12. Evidence summary

| claim | class | source |
|---|---|---|
| MP Bus / Sync Bus structure, address map, device IDs, CPU-local layout | Known | Ty's notes ("SGI system bus + address map") |
| Boards: CPUs, clocks, caches; 3.6864 MHz device crystal | Known | Ty's notes ("Power Series CPU boards"), [ip7family.inc](../sys/boards/ip7family.inc) |
| Interrupt wiring, the 11 sources | Known (Ty's 2018 notes, "seemed to work") | Ty's notes ("CPU interrupt wiring") |
| Absent device: no exception, MP Bus error type 5 on reads | Checked | PROM `badaddr()` (0xbfc03380), [sys/node.asm:814-819](../sys/node.asm#L814) |
| Write to absent: type 4; read of missing RAM: type 0; write to missing RAM: nothing | Guess | [sys/node.asm:820-823](../sys/node.asm#L820) |
| DIRECT_MEM = alias of RAM | Guess (consistent with the PROM and ide) | [sys/node.asm:21-24](../sys/node.asm#L21), Ty's notes |
| TOPMEM = RAM from pa 0 | Known (Ty) and Checked (PROM memory sizing) | Ty's notes |
| PROM mirrored every PROM size | Guess | [sys/node.asm:61](../sys/node.asm#L61) |
| Board timing constants | Guess | [sys/boards/ip15.inc:30-38](../sys/boards/ip15.inc#L30) |
| IP15 L2 tag layout | Fitted (ide) | [sys/boards/ip15.inc:25-27](../sys/boards/ip15.inc#L25) |
| IP7 / IP13 tag layouts | Guess | [sys/boards/ip7.inc:22-25](../sys/boards/ip7.inc#L22) |
| L2 policy and MESI between L2s | Inferred (ide); MESI also in the public MP Bus sources | [sys/l2.asm:5-54](../sys/l2.asm#L5) |
| Instantaneous Sync Bus; quanta; up to a quantum of interrupt latency | Deliberate simplification | [sys/sys.inc:49-56](../sys/sys.inc#L49), [sys/sbcc.asm:14-17](../sys/sbcc.asm#L14) |
| Idle skipping changes timing only | By construction (the skipped CPU wrote nothing; `fxidle.asm` makes the same argument); Checked by SPEC on 8 CPUs validating | [sys/idle.asm](../sys/idle.asm), [sys/fxidle.asm](../sys/fxidle.asm) |
| The switch to the fast core after `FAST_ROUNDS` rounds out of the PROM | Guess (enough to pass over a PROM diagnostic) | [host/b2r.asm:4807-4822](../host/b2r.asm#L4807) |
| PRId 0x230 (R3000A) and FCR0 0x0330 (R3010A) on every board | Emulator choice; IP7 has R3000 + R3010 (not A) per Ty | [host/b2r.asm:3090-3092](../host/b2r.asm#L3090) |

---

## 13. Open questions and code/comment disagreements

1. **PRId and FCR0 on the IP7.** Every board gets PRId 0x230 (R3000A) and FCR0 0x0330 (R3010A),
   but Ty's notes give the IP7 a plain R3000 + R3010.
2. **DIRECT_MEM and TOPMEM bypass the L2s.** This is deliberate (fitted to ide and the PROM), but
   a store through them leaves stale copies in any L2 or D-cache holding the line. Nobody has
   seen these windows used outside the PROM and ide (Ty).
3. **Snapshot coverage.** The idle snapshot leaves out the TLB (the header says so): a loop that
   wrote the TLB without any bus access or exception could be called idle while its TLB state
   still changes. Unlikely for a polling loop.
4. **The log limit** counts every `node_log_access` line, device traces included, so a long `-t`
   run goes quiet after 100,000 lines.
5. **An unused constant.** `BOARD_HAS_IB` is defined but no module tests it.
6. **Hex arguments.** `-B`, `-X`, `-w` and `-s` take bare hex digits; a `0x` prefix silently
   parses as 0, which disables `-B` / `-X`.
7. **Not modelled at system level:** MP Bus timing (arbitration, 4-cycle occupancy, memory
   refresh), the WB2 empty flag on CpCond0, and the per-transaction cost of the uncached and IO
   classes beyond the fixed extra latencies.

---

## Sources

- [host/b2r.asm](../host/b2r.asm): the executable (options, start-up, run loop, pacing,
  reports, exit).
- [sys/sys.inc](../sys/sys.inc): configuration, shared structures, module interfaces.
- [sys/machine.asm](../sys/machine.asm): the machine a run is (`--system`, `--num-cpus`,
  `--cpu-mhz`, `--mem`), the shared state, the thunks into the board.
- [sys/boards/ip7family.inc](../sys/boards/ip7family.inc), [ip7.inc](../sys/boards/ip7.inc),
  [ip13.inc](../sys/boards/ip13.inc), [ip15.inc](../sys/boards/ip15.inc): the board
  configurations (and [ip17.inc](../sys/boards/ip17.inc), the IRIS Crimson's, with its own board
  module [sys/ip17.asm](../sys/ip17.asm) and the R4000 core: [ip17.md](ip17.md);
  [ip19.inc](../sys/boards/ip19.inc) and [sys/ip19.asm](../sys/ip19.asm), the Onyx's:
  [ip19.md](ip19.md); [ip25.inc](../sys/boards/ip25.inc) and [sys/ip25.asm](../sys/ip25.asm), its
  R10000 board's: [ip25.md](ip25.md)).
- [sys/node.asm](../sys/node.asm): the per-CPU node, the bus callbacks and the physical address
  decode (detail in [cpu-board.md](cpu-board.md)).
- [sys/idle.asm](../sys/idle.asm), [sys/fxidle.asm](../sys/fxidle.asm): not emulating CPUs that
  only poll.
- [sys/mt.asm](../sys/mt.asm): a host thread per CPU, the device lock.
- [sys/log.asm](../sys/log.asm): the diagnostic log and the console stream.
- [sys/mem.asm](../sys/mem.asm), [sys/mem.inc](../sys/mem.inc): the emulator's memory.
- [sys/testbus.asm](../sys/testbus.asm): the R3000 test harness's bus ([r3k.md](r3k.md)).
- [build.ps1](../build.ps1): how the executable is assembled, a board's own modules once per
  board.
- Per-device documents: [r3k.md](r3k.md) and [fast-core.md](fast-core.md) (the cores),
  [cpu-board.md](cpu-board.md) (PROM, LED, MPSR, interrupt wiring, node decode), [l2.md](l2.md) (L2,
  write grants, diagnostic windows), [sbcc.md](sbcc.md), [i8254.md](i8254.md), [duart.md](duart.md),
  [input.md](input.md) (keyboard, mouse, window input), [ioboard.md](ioboard.md) (IO3),
  [ds1216.md](ds1216.md) (NVRAM and clock), [scsi.md](scsi.md), [files.md](files.md#cds) (the CD-ROM
  drives' discs), [files.md](files.md#the-link), [files.md](files.md#copies) and
  [files.md](files.md#shared-folders) (B2R's own machine on the Ethernet, the files it copies and
  the folders it shares), [re.md](re.md) (RealityEngine), [cpu-threads.md](cpu-threads.md),
  [irix-fixes.md](irix-fixes.md).
