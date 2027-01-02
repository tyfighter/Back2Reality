# SGI's diagnostics on the emulated machines

SGI's own tests of its hardware, and how each emulated machine does in them: the CPU boards' PROM
power-on tests, the standalone Integrated Diagnostic Environment (`ide`) on the IRIX Diagnostics
CDs, and the RealityEngine diagnostics in `/usr/diags/RE` with their reference images. Each
result is described in the document of the part it tests; this page collects them, with every
test SGI's scripts name, so that what fails or has never been run is in one place.

## Status

The two Onyxes' results are of 2026-12-22, the Power Series' `ide` cpu, bus, path and mp of
2026-12-29 and its io of 2026-12-30, the Crimson's io of 2026-12-14. The other `ide` results date
from 2026-10-25 to 2026-11-14: they predate the R4400's JIT ([r4k.md](r4k.md)) and the device-timing
rules ([timing.md](timing.md)).

| Machine | Passes | Fails | Never run |
|---|---|---|---|
| Power Series (2-CPU IP15) | the PROM's power-on tests; `ide` cpu, fpu, mem, bus, path, mp; io but 15 and 20 | `ide` io 15, 20 (ECC) | `ide` mp on 4 or 8 CPUs |
| Power Series (2-CPU IP7 and IP13) | the PROM's power-on tests; `ide` cpu, bus, path, mp | - | `ide` fpu, mem, io |
| IRIS Crimson (IP17) | the PROM's power-on tests; `ide.IP17` cpu, fpu, mem, bus, path, io 1-24 | io 25 | - |
| Onyx (IP19) | both PROMs' power-on tests; the field `ide.IP19`: 46 tests of the CPU board, the memory, the IO4, the EPC, SCSI, the graphics adapter and the Audio/Serial Option's bus chip | `ide` ip9, tlb8, tlb9, epc_extint | `ide`'s cache tests, the PROM's `niblet`, the RealityEngine2's `ide` |
| Onyx (IP25) | both PROMs' power-on tests, 1 to 24 CPUs; four of SGI's five programs for the R10000; the field `ide.IP25`: its whole suite, 30 tests | `tlb.IP25` can't get to its end here, epc_extint | `ide.IP25` on its other CPUs (it can't start them), the PROM's `niblet`, the RealityEngine2's `ide` |
| RealityEngine `ide` | 18 tests | 11 tests; the RM suite blocked | 10 tests; on the Crimson, everything after `PB_scan` |
| RealityEngine images | gold frames ge, ppep, spin (1 RM), every pixel within 1/255 | gold frames ras, fly, shad (1 RM); SGI's own check of all six, which wants exact sums; all ten `newtoy_crc` tests | the 2- and 4-RM golds and CRC sets; the `.gef` CRCs |

## The Power Series

The IP15 PROM (070-040x-008, "IP7" v4.0) and the IRIX 5.3 Diagnostics CD's `ide` (812-0121-007),
on an IP15 with two CPUs, 2026-10-25 but where a line says otherwise:

| Test | Result |
|---|---|
| PROM power-on tests | pass on both CPUs: caches, full memory, MP caches, UART, timer/clock, FPU, SBCC, I/O mapper, SCSI |
| `ide` cpu | 48 of 48 |
| `ide` fpu | 28 of 28 |
| `ide` mem | 16 of 16 |
| `ide` bus | 8 of 8 |
| `ide` path | 26 of 26 |
| `ide` mp | 21 pass, 12 skipped |
| `ide` io | 26 of 28 (2026-12-30): io 15 and io 20 fail, both for want of the memory's ECC (below) |

- **The io group** (ide.IP5 booted through `sash.IP7` from the CD, `x io`): ide's summary is "pass
  count = 32, error count = 4, skip count = 28", where each test counts once on each CPU and CPU 1
  skips most. io 15 tests the memory's ECC. io 20 forces bad ECC check bits into the LANCE's
  transmit buffer (MODE2 = 0x95, MODE1 bit 0) and wants the LANCE's DMA to report a bus error in the
  ID PROM word's EBE bit and MPBERR0; the transmit itself completes. That needs the ECC model io 15
  needs ([ioboard.md](ioboard.md) "Not modelled").
- **The IP7 and the IP13** (2026-12-29, `--system 4D/220` and `4D/320`, two CPUs, `-a -f`): the same
  counts as the IP15, run again that day: cpu 48, bus 8, path 26, mp 21 with 12 skipped, no error.
  Of the L2 that shows that B2R's two layouts of a 256 KiB tag RAM hold together as `ide` tests
  them. `ide` finds out for itself which one a board has, so which board had which stays a GUESS
  ([l2.md](l2.md)).
- **Never run:** `ide`'s mp group on more than two CPUs; its fpu, mem and io groups on the IP7 and the
  IP13.
- **Running it again** needs `-a`: with `-O`, the default, the run loop switches to the fast core once
  CPU 0 has run in kseg0 with Status.BEV clear for 256 rounds ([fast-core.md](fast-core.md) "The
  hybrid switch"), and the fast core has no caches to test. `tools/drive.py` with
  [tools/ide_group.txt](../tools/ide_group.txt) and `--set GROUP=cpu` types a run; with `-f` the four
  groups take about a minute, on three boards at once.

## The IRIS Crimson

The IP17 PROM and the IRIX 6.2 Diagnostics CD's `ide.IP17` (sash, then
`boot -f dksc(0,4,7)/stand/ide.IP17`), 2026-11-14 ([ip17.md](ip17.md) "Status"):

| Test | Result |
|---|---|
| PROM power-on tests | pass |
| `ide.IP17` cpu | 20 of 20 |
| fpu | 14 of 14 |
| mem | 8, one skipped |
| bus | 4 of 4 |
| path | 41 of 41 |
| io 1-24 | 15 pass and 9 skip, by `ide`'s own messages: io 4, 8, 16 and 20-24 for boards that aren't there, io 10 "skipped due to tlbwired()" |
| io 25 (memory ECC) | fails |

- The io group again on 2026-12-14 (with the LANCE work, `insane_ip17.exe`,
  `sashIP17`, `x io`): io 11-13 (the LANCE) printed what they did on 2026-11-14, and io 25 failed:
  its check-bit test ended in an exception (pc 0x646f6573), so this run printed no summary.
- io 25 needs uncached accesses to reach the board's ECC logic. In cache mode the R4000 core does
  uncached RAM itself, so the board never sees them, and a hook in the core would be needed (a
  core change: Ty's call; [ip17.md](ip17.md) "Open").
- The PROM's power-on tests failed once, on 2026-12-12: "Timer/Clock", "Time out waiting for
  Timer0", when a guest that stores no longer naps through the timer test's polls. An
  acknowledgement of timer 0 from the boot PROM now leaves the 8254 on its clock (`t0_ack`;
  [ip17.md](ip17.md)), and the Crimson boots through them since.

## The Onyx

The IP19 PROM and the IO4 PROM, and the field `ide.IP19` ("SGI Version 6.2 IP19 IDE field Apr 24,
1996", from IRIX 6.2's `nfs.sw.dskless_client`), booted by the IO4 PROM from a disk's volume
header, each test by its name, on two CPUs, 2026-12-17. Again on 2026-12-21 with the same
results, test by test, and so has the newer one of the 6.2 Diagnostics CD ("Oct 8, 1996").
[ip19.md](ip19.md) "SGI's diagnostics" has the list and the reason for each failure:

- **Pass:** the PROMs' power-on tests on up to 24 CPUs; `ide`'s ip1, ip2, ip4-ip8, tlb1-tlb7, mem1,
  mem14, and its tests of the IO4's registers and map RAM, the EPC's registers, NVRAM, clock, serial
  ports, parallel port and Ethernet, and the SCSI controllers (registers, interrupts, DMA); with the
  Audio/Serial Option (`--aso`) dang_regtest, its bus chip's registers. Also
  mem2-mem5, mem8-mem10 and mem16, fregs (the graphics adapter's registers, with `-G`), and
  check_iocfg on a machine with two graphics boards (`--pipes 2`), which it wants.
- **Fail:** ip9 (the write gatherer into memory), tlb8 and tlb9 (no data caches once the PROM is
  through), epc_extint (a loop-back cable). With the CPUs on threads (`-M`, and so by default with
  `-G`) ip4 fails too, for want of time: run it with `-f`.
- **Never run:** cache1-cache50 (the same want of caches), the tests that take arguments, the PROM's
  own `niblet`, and the RealityEngine2's `ide` (IRIX 5.3's has `FCG_func`).

### The R10000 board

The programs for the IP25 are on the 6.2 Diagnostics CD alone (812-0303-004, `/stand/*.IP25`): five
small ones for the CPU, and the field `ide.IP25` ("SGI Version 6.2 IP25 IDE field, Oct 8, 1996") for
the boards around it. All run on 2026-12-22, started by the IO4
PROM from a disk's volume header; [ip25.md](ip25.md) "SGI's diagnostics" has the lists and reasons:

- **Pass:** `alu`, `pcache`, `sbkiller` and `cerr_tpath` with one CPU and with four; of `ide.IP25`
  every test that has its hardware here, by name and in one run of its whole suite, `everest_all`:
  with two graphics boards and `--aso` 25 tests pass, 9 are skipped (the VME bus, the CDSIO serial
  card on it, an Onyx Extreme's graphics) and none fails.
- **Not to its end:** `tlb.IP25`, which has a miss that it doesn't handle.
- **Fail:** epc_extint, as on the IP19.

### IRIX 6.5 has no `ide` for the Onyx

CONFIRMED from the files and file lists of the CDs (6.5 and 6.5.2 to 6.5.30) and on copies of a
6.5.22 disk, 2026-12-21:

- **On the CDs**, the first of each release, "Installation Tools", has standalone ones in `/stand`:
  for IP20, IP22, IP26, IP28, IP30 and IP32 up to 6.5.22, and for IP30 and IP32 from 6.5.23 on.
- **On the disk**, `eoe.sw.base` installs the machine's own as `/usr/stand/ide`. An IP19 gets only
  the loader for it, which is sash once more, in the volume header under the name `ide`. The PROM's
  "Run Diagnostics" starts that; it finds neither `/usr/stand/ide` nor `/stand/ide` and ends with
  "IDE boot failed". The package for diskless machines (`nfs.sw.dskless_client`) brings an IP19 the
  link to `ide.IP19`, without the file.
- **IRIX 6.2's works there:** with the 6.2 Diagnostics CD's `ide.IP19` as `/usr/stand/ide` on a
  6.5.22 disk, "Run Diagnostics" starts it (four CPUs; ip1, tlb1 and mem14 pass).

The IP19's are on the Diagnostics CDs 5.2 for Onyx Extreme (812-0121-006), 5.3 (812-0121-007) and
6.2 (812-0303-004) in `/stand`, in 6.2's `nfs.sw.dskless_client`, and in the volume header of the
IRIX 5.0 CD (812-0119-001).

## The RealityEngine's `ide`

`/usr/diags/RE` on the Diagnostics CDs (IRIX 6.2's in `build/diag62/usr/diags/RE`, not in git).
SGI's `scripts/full` runs four `ide` sessions, listed here in its order; `scripts/quick` runs a
subset. The results are from the 4D/480 under IRIX 5.3 (2026-10-29 to 2026-11-07: Ty's "survey9",
[re-mpg.md](re-mpg.md) "Evidence") and, for the first session only, the Crimson under IRIX 6.2
(`quick`, 2026-11-14, [ip17.md](ip17.md) "Open").

What each test looks at, and the numbers of its subtests, which begin `ide`'s messages, is in the
RealityEngine manual's [Chapter 18](manual/18-diagnostics.md), read from `ide`'s own tables on
2026-12-26, with the chips of the scan chains and their codes. SGI's own page on each test is in the
product `diag`, IRIX 6.2's: `usr/share/catman/u_man/cat1/diags/*.z`, 130 of them, for the older
boards too (cited as `gef_pio(1)`; `tools/irixsw/irixsw.py fetch` gets the product, and `gzip -dc`
unpacks a page).

Both scripts begin with gfxinit and end at once when it finds RMs of different revisions. What the
kernel writes to SYSLOG about a pipe that hangs is explained in the manual's
[Appendix H](manual/h-messages.md).

**The MPG, CP and GEs** (`full`'s first two sessions):

| Test | Result |
|---|---|
| `PIO_regs` | pass, all 8 subtests |
| `JTAG_control` | fails (the driver's loopback; the JTAG chains aren't modelled) |
| `geconnect` | fails (the GE chain's instruction capture values: the CP2, eight i860XPs, eight GEFs, `data/ge8.chain`) |
| `PIO_fifo_regs` | no result recorded |
| `PIO_fifo_scan` | fails (the FIFO read by scan) |
| `CP_ucode_scan` | fails (the CP's SRAM read by scan) |
| `PB_scan` | never finishes on the Crimson, and interrupting it leaves a GE running for ever, which stops the emulator |
| `GEF_scan` | no result recorded |
| `PB_PIO`, `PB_dram_PIO`, `PIO_PIO` | pass |
| `three_way_PIO` | no result recorded |
| `ODMA_swap`, `ODMA` | pass |
| `GEF_PIO` | passes ([re-gef.md](re-gef.md)) |
| `GEF_conv_ODMA` | not run: it diverts GE output to the MPG through Output Control, which isn't modelled ([re-gef.md](re-gef.md)) |
| `GEF_ODMA` | fails |
| `three_way_ODMA` | no result recorded |
| `GE_intr` | the GEF Interrupt test passes; the FIFO-mark interrupts fail (FIFO marks aren't modelled) |
| `IDMA_ODMA` | its interrupt test fails: an IDMA completes at once ([re-mpg.md](re-mpg.md)) |
| `IDMA_PIO` | pass |
| `MP_stress` | no result recorded |
| `MPG1_func` | passes (Packer, Converter, Pack Convert, GEF to CP) |
| `FCG_func` | RE2's FCG, which only the Onyx has ([ip19.md](ip19.md) "The graphics adapter"): not run there |
| `CP2_func` | pass |
| `I860_func` | 15 of 17 in the model, run from a trace; 0x88 and 0x8A need the i860's FSR status flags ([re-ge.md](re-ge.md) "Verification") |

**The raster managers** (`full`'s third session): `rmreset`, `rmconfig`, `rmconnect`,
`rmreadback`, `syscon`, `rmtbus`, `rmimp`, `rmimpmem`, `rmtexmem`: blocked. `rmreset` sends GE 1 a
packet that `ge.u` answers by looping in `give_bus()` for ever, and nothing bounds a GE's run, so
the emulator stops ([re-ge.md](re-ge.md) "Packets and running"). No RM test has a result.

**The display generator** (`full`'s fourth session, and two tests run on 2026-11-07 that `full`
doesn't name):

| Test | Result |
|---|---|
| `dg_init`, `dg_fma`, `dg_regs`, `dg_xilinx`, `dg_cal`, `dg_rmreset` | pass |
| `dg_connect` | fails: the IDCODEs of XMAP0-8 (the modelled DG chain answers one) and "no clock seen on XMAP3:VCLK"; its stuck-at and short tests pass |
| `dg_mem`, `dg_cursor` | pass since the DG2's memories read back ([re-display.md](re-display.md)) |
| `dg_list` | fails at Max Vlist: it needs the permanent retrace list (SRAM 0x100) run each retrace, which would change scan-out in normal use too |
| `dg_xmapmem`, `dg_xmapcrc`, `dg_xmapdata`, `dg_promcheck` | no result recorded |

Decision (Ty, 2026-11-07): the RM suite (a GE run that never ends) and `dg_list`'s retrace list
are tabled until RealityEngine diagnostics work resumes.

## The RealityEngine's reference images

- **The gold frames** (`gold/fb{ge,ppep,ras,spin,fly,shad}.ven{1,2,4}`, whole screens drawn by
  the hardware): against the 1-RM frames, from the Crimson's live run gd1 (2026-12-05) through
  venice JIT, ge, ppep and spin have no pixel more than 1/255 off; ras has 17 pixels more than
  16/255 off (depth ties), fly 95.04% of its pixels equal and shad 328 pixels more than 1/255 off
  (the penumbras), all OPEN ([re-tests.md](re-tests.md) "SGI's gold frames"). venice HLE
  matches less, by its own lighting arithmetic. SGI's own check (`ccomploop`) wants sums over the
  middle 128 rows, one for each image engine (`gold/*.ven{1,2,4}`), to be exactly SGI's: a single
  pixel one step off fails it, and the six frames all would (worked out offline 2026-12-26:
  [re-tests.md](re-tests.md#sgis-gold-frames) "SGI's pass or fail"). Never run: the 2- and 4-RM
  frames. The programs are MIPS II, so the Power Series can't run them.
- **`newtoy_crc`** (`gold/CRC_1`, ten tests; 6.2's `param` has nine, no `xor_mess`, so its script
  runs nine): all ten fail SGI's check, which needs every pixel's low 31 bits to be the hardware's.
  On the 4D/480 through venice HLE (2026-12-01 and 02), 0.89% (`ci_mess_xor`) to 99.81%
  (`afun_tex_cyl`) of the drawing area's pixels equal SGI's ([re-hle.md](re-hle.md) "Against SGI's
  reference images"). Never run: `CRC_2` and `CRC_4`.
- **The Triangle Bus tests' CRCs** (`pgcrc`, `tacrc`, `tdcrc`, `ibcrc` at the end of each `.gef`, and
  the display CRCs in their comments): never matched. That needs bit-exact internal datapaths and
  SGI's CRC polynomial ([re-raster-inventory.md](re-raster-inventory.md) "Reference results").
  The regression draws some `.gef` streams with both renderers, without the CRCs.

## Hardware that isn't modelled

The tests of boards the emulator doesn't have can't run: the Sirius video option
(`scripts/sirius.RE`), the VS2 video board (`scripts/looksee.VS2`, `bin/vs2ide`), and the IP5 and
IP9 CPU boards.

## Open questions

- Which of `ide.IP17`'s skipped io tests its summary counts as a pass ("pass count = 16, skip
  count = 9" for 15 passes; GUESS: io 10).
- Whether `PIO_fifo_regs`, `GEF_scan`, `three_way_PIO`, `three_way_ODMA`, `MP_stress` and the DG
  tests without a result ran on the 4D/480 at all: no result for them is recorded.

## Sources

- SGI's: the IRIX 5.3 Diagnostics CD (812-0121-007), the IRIX 6.2 Diagnostics CD (812-0303-004) with
  `ide.IP17`, the Onyxes' programs, their release notes and `/usr/diags/RE` (`scripts/full`,
  `scripts/quick`, `gold/`, `data/`).
- The parts' documents: [system.md](system.md), [ioboard.md](ioboard.md),
  [fast-core.md](fast-core.md), [ip17.md](ip17.md), [ip19.md](ip19.md), [ip25.md](ip25.md),
  [r4k.md](r4k.md), [r10k.md](r10k.md), [re-mpg.md](re-mpg.md), [re-gef.md](re-gef.md),
  [re-ge.md](re-ge.md), [re-display.md](re-display.md), [re-tests.md](re-tests.md),
  [re-hle.md](re-hle.md), [re-raster-inventory.md](re-raster-inventory.md), [re.md](re.md).
- Ty's notes: the Power Series `ide` runs (2026-10-25) and the RealityEngine survey ("survey9").
