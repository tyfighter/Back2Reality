# IRIX software: finding, choosing and installing it

IRIX software came on hundreds of CDs: the IRIX releases, Development Foundations and Libraries,
compiler CDs, application CDs, patch CDs every few months, and patches downloaded one at a time as
`.tardist` files. Which of them will install on which IRIX, and which patch replaces which, is
written in each product's own description file as version-number rules that inst evaluates. Nobody
can work that out by hand across a large collection (the one here has 337 GB).

`tools/irixsw/` reads those rules the way inst does:
- **pd.py** decodes product description files.
- **media.py** walks directories, CD images and archives, nested to any depth.
- **irixsw.py** builds a catalogue of everything it finds and answers four questions:
  - what is there;
  - which compilers will install on a given system;
  - which patches that system still needs;
  - where a file comes from.
- **elfcheck.py** asks the binaries whether they will run there (`runcheck`).

It can also collect the chosen products from wherever they are into one distribution directory for
inst. [cdfile.py](../tools/irixsw/cdfile.py) takes a single file out of a CD's packages.

## Status

- **The tools** are in use: pd.py, media.py, irixsw.py, elfcheck.py, the format check
  [check_pd.py](../tools/irixsw/check_pd.py), the inventory script `inventory.drive`, and the
  checked plans in [tools/irixsw/plans/](../tools/irixsw/plans).
- **The catalogue of one collection** (`build/irixsw.db`, 2026-12-24): 28618 copies of 9478 distinct
  products, from IRIX 4.0 to 6.5.30 and third-party, with 634 things it can't read, about 600 of
  them IRIX 4 products ("What the scanner reads").
- **The Crimson's master disk** (`imgs\irix62_ip17.img`, IRIX 6.2, [ip17.md](ip17.md)) got
  MIPSpro 7.3, 78 patches and IRIX 6.2's demos through these tools on 2026-11-15, each on a copy
  first. Afterwards it had 115 patches, and `patches` found only one new, left out on purpose
  ("Results for the Crimson's IRIX 6.2").
- **The Onyx's IRIX 6.5.22** (2026-12-16) was chosen with a model of inst's rules on the CDs'
  product descriptions and installed from selections files, which are in the plans too
  ([ip19.md](ip19.md) "IRIX 6.5.22"). The same for its R10000 board on 2026-12-22, one subsystem
  otherwise ([ip25.md](ip25.md) "IRIX 6.5.22").
- **The compilers' licence** needs the guest's clock at 4 June 1999 or later. The
  SmartWatch always starts between 4 June and 31 December 1999 ([ds1216.md](ds1216.md) "The year").

## The process

1. **Inventory the system.** Boot a copy of its disk with a transfer disk at SCSI 0,2, and let
   `tools/irixsw/inventory.drive` save `versions -n`, `versions`, `hinv`, `uname -a` and
   `/var/inst`:

   ```
   copy imgs\irix62_ip17.img build\ip17\m62_inv.img
   python tools/xferdisk.py build/inv_xfer.img --free-mb 256 inv/README=tools/irixsw/inventory.drive
   python tools/drive.py tools/irixsw/inventory.drive --exe build/b2r.exe --tag inv --timeout 3600 -- --system IP17 -n build/ip17/nvram62_inv.bin -D 0,1,build/ip17/m62_inv.img -D 0,2,build/inv_xfer.img -e
   python tools/xferdisk.py --extract build/inv_xfer.img build/inv
   ```

   - Use a copy: IRIX writes to the disk. Without `-G`, an IRIX that has graphics also rebuilds
     its kernel ("Automatically reconfiguring the operating system").
   - `build/inv/tmp/inv/` then has `versions_n.txt` (what `--versions` takes), `versions.txt`,
     `hinv.txt` (`--hinv`) and `uname.txt`; `build/inv/var/inst/` is inst's own database
     (inventory.drive's header).
   - The master's inventory from 2026-11-14 is in `build/ip17/inv62/tmp/inv/`.

2. **Catalogue the collection.**

   ```
   python tools/irixsw/irixsw.py scan I:/
   ```

   - Writes `build/irixsw.db` (SQLite; `--db FILE` before the command names another).
   - A rescan skips every source whose size and modification time haven't changed, so it only
     reads what's new. `--rescan` reads them all again.
   - `--skip GLOB` (repeatable) leaves paths out; `--no-idb` doesn't keep the products' `.idb`
     files, which `which` and the file check need; `-v` says more.
   - The first full scan of the 337 GB took about 20 minutes once the scanner was fast. It logs each
     large container as it starts, and once a minute where it is.
   - [check_pd.py](../tools/irixsw/check_pd.py) is the format regression check: every product
     description under a path must parse. On `imgs` it gives 1101 descriptions with 0 bad.
   - `irixsw.py parse FILE...` parses description files directly.

3. **Ask.** TARGET below is `--versions build/inv/tmp/inv/versions_n.txt --hinv
   build/inv/tmp/inv/hinv.txt --hw GFXBOARD=VENICE,MODE=32bit`. hinv doesn't name the graphics board
   in a run without `-G`, so `--hw` adds it.

   ```
   python tools/irixsw/irixsw.py report TARGET --out build/irixsw_reports/NAME [--assume @PLAN]
   python tools/irixsw/irixsw.py compilers TARGET [--why]
   python tools/irixsw/irixsw.py patches TARGET [-v] [--exclude REGEX] [--out build/patches.specs]
   python tools/irixsw/irixsw.py runcheck TARGET [--assume ...] c_fe@1235539210 ...
   python tools/irixsw/irixsw.py which 'usr/lib32/cmplrs/fec$'
   python tools/irixsw/irixsw.py show c_fe [--replaces]
   python tools/irixsw/irixsw.py list 'MIPSpro|compiler' --desc
   python tools/irixsw/irixsw.py hwvars
   ```

   - `report` writes `compilers.txt` and `patches.txt`, plus `patches.specs`, the new patches as
     a fetch list. It takes `--exclude` as `patches` does.
   - `--assume SPEC` (repeatable, or `@FILE`) takes a product, a single subsystem
     (`compiler_eoe.sw32.lib@1235539210`) or a patch as installed. So a plan can be checked, and
     its own patches found, before anything is installed.
   - `compilers --family REGEX` looks at other products than the compilers; `patches --all` lists
     the installed patches too.
   - `runcheck` asks the binaries whether they will run (below, "Will it run?"). It unpacks them
     under `--work` (default `build/run/irixsw_work`).

4. **Collect** what was chosen into one distribution directory. `fetch` takes names, `NAME@VERSION`,
   `#ID` or `@FILE` (one per line, `#` comments). It finds each product's files inside whichever CD
   image or archive holds the copy least deeply nested:

   ```
   python tools/irixsw/irixsw.py fetch --out build/dist73 @tools/irixsw/plans/mipspro73-irix62.specs
   python tools/irixsw/irixsw.py fetch --out build/dist73p @build/irixsw_reports/master62/patches.specs
   ```

   Plans that have been carried out and checked are kept in
   [tools/irixsw/plans/](../tools/irixsw/plans).

5. **Install** it. Make a transfer disk of the directory and attach it to a run of a copy of the
   disk (`-D 0,2,build/dist.img`):

   ```
   python tools/xferdisk.py build/dist.img --free-mb 16 dist=build/dist
   ```

   In IRIX, as root:

   ```
   mkdir /var/tmp/x; cd /var/tmp/x; tar xf /dev/rdsk/dks0d2s6
   inst -f /var/tmp/x/dist
   Inst> keep *
   Inst> install <names>         (or: install default; install patchSG*)
   Inst> conflicts                (resolve with "conflicts 1a ...")
   Inst> go
   Inst> quit
   ```

   - A patch's subsystems whose base isn't installed show up as conflicts ("Patch
     patchSG0003598.compiler_eoe_sw64.lib does not have base subsystem compiler_eoe.sw64.lib version
     1274567300 to 1275539210 installed"); choose "Do not install" for each.
   - inst renumbers what's left after each `conflicts` command, and a long command is cut off at
     the console's ~255 characters, so answer many conflicts in batches (30
     at a time worked), each from 1.
   - After the kernel rollup inst asked for a reboot ("You must reboot your system to complete
     the installation"): `quit`, then `init 6`; the new kernel is built during the shutdown
     ("Reconfiguring new kernel, please wait...").
   - Then inventory again (step 1) to see that it took.
   - Change the master disk only in a `-G` run, once a copy has shown the way.

## What inst's rules say, and how they're used

The format is documented field by field in [pd.py](../tools/irixsw/pd.py)'s header, which is the
reference. It was reverse-engineered from the files themselves (2026-11-14); nothing in it comes
from SGI documentation, and the field names are pd.py's. In short:
- A distribution directory holds, for each product NAME:
  - the description file NAME (it starts `pd001`);
  - NAME.idb, which has one text line per file, giving its path and subsystem;
  - one archive per image: NAME.sw, NAME.man, NAME.sw32, ...
- A description is a tree: product → images → subsystems.
  - Each image has a version number, and every subsystem in it has that version.
  - Each subsystem carries rules. A rule is
    `product.image.subsystem low high`, an inclusive version range.
- All 612 description files of the 4.0.5 to 6.5 media tried first (2026-11-14) are read to their
  last byte, and so are the 9451 distinct ones of the collection, except the IRIX 4 layouts (below).
- `/var/inst/NAME` on an installed system has the same `pd001V620P02` header but a different layout.
  It is inst's record of what it installed, and these tools don't read it: `versions -n` says the
  same more simply.

**Version numbers** are opaque. Within a product, a larger number is newer. They're also the only
reliable way to tell releases apart. The ones met so far:

| Version | What |
|---|---|
| 1021572033 | IRIX 5.3 IDO (C 3.19) |
| 1022285420 | IRIX 5.3 era products |
| 10299999xx | IRIX 5.3 patches |
| 1232792120 - 1232792137 | IRIX 6.2 (CD 1 and 2) |
| 1233007720 - 1233007732 | IRIX 6.2 with the XFS/Indigo2 overlays (a later 6.2 build) |
| 1233356913 | IRIX 6.2 Development Libraries |
| 1233370535 | MIPSpro 7.1 (IDO 7.1, Fortran 77 7.1) on 6.2 |
| 1234082810 | MIPSpro 7.2 on 6.2 (Development Foundation 1.0) |
| 1234567300 | MIPSpro 7.2.1 on 6.2 (DF 1.1) |
| 1235539210 | MIPSpro 7.3 on 6.2 (DF 1.2) |
| 12399999xx | IRIX 6.2 patches |
| 1253422538 | IRIX 6.3 |
| 1263370535 / 1263561140 | MIPSpro 7.1 for 6.4 / IRIX 6.4 |
| 12699999xx | patches for 6.2 through 6.4 |
| 1274627333 | IRIX 6.5 |
| 12799999xx | later 6.2-and-up patches (patchSG0004532, 1279999900) |

**Prerequisites.** A subsystem lists prerequisite sets. Every rule in a set must be met, and any one
set will do. The evidence: c_dev 7.3's C driver has one set, "compiler_dev.sw.base = 1235539210
and compiler_eoe.sw.lib >= 1232792120". If a set meant "any one of these", the exact
compiler_dev pin would be meaningless.

**Updates are renames.** A level-9 subsystem lists subsystems it "updates": the old names of the
same files. Prerequisites on an old name are met by the new subsystem, at its own version. inst
proved it:
- It installed Fortran 7.1's compiler, which needs `ftn77_eoe.sw.lib >= 1233370535`, on the
  master, which has no ftn77_eoe at all.
- The master does have `ftn_eoe.sw.lib 1235539210`, which updates `ftn77_eoe.sw.lib`.

**Patches** name what they patch in their REPLACES list, with a negative low version: `-A .. B`
means "base versions A through B".
- It can be an exact build: `eoe.hdr.lib -1232792137 .. 1232792137`. Several such rules are
  alternatives, as in patchSG0003356, which covers 6.2, 6.3 and 6.4.
- It can be a whole release: `dev.man.irix_lib -1232792133 .. 1239999900`. inst applied
  patchSG0003289 that way to the master's newer Development Libraries copy (1233356913).
- Ordinary rules in the same list (`patchSG0001406.x_eoe_sw.Server 0 .. 1409999999`) are the
  earlier patches this one replaces.
- 921 of 950 patch subsystems on the 6.2 and 5.3 patch CDs have no other prerequisites.
- Checked against the master: the 41 patches inst chose for it are exactly the ones these rules
  find installed.

**Incompatibilities** go both ways and matter for patches:
- A kernel rollup is incompatible with the other rollups.
- c_dev 7.3's driver is incompatible with 7.1's C front-end patches (patchSG0001709, 1949).
- `patches` checks the candidate's rules against what's installed, and the installed software's
  rules (from its descriptions in the catalogue) against the candidate.
- It then checks the candidates against each other, newest patch number first.

**Files the rules don't protect.** A patch's base range can reach far past what it was made
for.
- MIPSpro 7.1's patchSG0001653 ("provide missing f77 feature") patches ftn77_dev.sw.ftn77 up to
  the 6.2 ceiling, so it applies to DF 1.2's 7.3 driver-only subsystem of that name.
- It then writes its 7.1 `mfef77` over the one ftn77_fe 7.3 installed. inst allowed exactly this
  on a copy (2026-11-15), and n32 f77 failed: "Invalid format revision (WHIRL::0.28:)".
- So `patches` also checks files, using the .idb of every installed product in the catalogue. A
  patch subsystem that would write over a file owned by an installed product other than its own
  bases is left out ("would write over usr/lib32/cmplrs/mfef77 of installed ftn77_fe.sw.ftn77").
- Documentation (man pages, release notes, books) only gets a note. The rld rollup patchSG0003910
  rewrites one man page that 7.3 moved into compiler_dev.
- Removing a patch gives back the files it replaced: IRIX keeps them. `versions remove
  patchSG0001653` put ftn77_fe's `mfef77` back.

**Hardware rules.**
- A product or image may carry `m<expression>`; older media write the expression bare.
  - Example: `(GFXBOARD=EXPRESS) || ... || (GFXBOARD=VENICE)` on the X server rollup
    patchSG0003238.
  - The variables are CPUBOARD, CPUARCH, GFXBOARD, SUBGR and MODE; `hwvars` lists the values
    used.
- A subsystem may carry `D<expression>` (selected by default only where it holds, e.g.
  `DMODE=64bit` on the 64-bit libraries) or `R<expression>` (installed only where it holds).
  The D/R meanings are GUESSES that fit every case seen.
- Many hardware-specific patches have no rule at all. The Indy Ethernet driver (patchSG0002468) is
  one; inst would install it on a Crimson, where the driver is simply never configured. The patch
  CDs sorted these by directory (`6.2_Challenge_DM_L_XL_and_Onyx`, ...) and a selection script
  (`inst.init`). `patches --exclude` drops such ones by name or description.

**Compilers.**
- From MIPSpro 7.2 on, the products named for a language (c_dev, ftn77_dev, c++_dev) are
  "Headers and Libraries": the driver, headers, libraries and links.
- The front ends are separate, licensed products:
  - c_fe: `/usr/lib32/cmplrs/fec`;
  - ftn77_fe: `/usr/lib32/cmplrs/mfef77`, and `fcom` for o32;
  - c++_fe: `fecc`;
  - ftn90_fe.
- The base compiler, compiler_dev, holds the back ends: `be.so` for n32/64, and ugen and uopt for
  o32.
- A front end must write the WHIRL revision the back end reads:
  - MIPSpro 7.1 writes 0.28, 7.2.1 writes 0.29, 7.3 writes 0.31 (strings in the binaries);
  - mixing releases fails with "Invalid format revision (WHIRL::0.28:)".
  - The rules don't always prevent it: 7.1's c_dev.sw.c accepts any compiler_dev from 7.1 up.
  - The o32 path (cfe/fcom → ucode → ugen) has no such check: 7.1's cfe and fcom work with
    7.3's ugen.
- `compilers` therefore lists the phases (the binaries that do the work) and who ships each,
  besides the products.
- **The rules don't name the IRIX release.** MIPSpro 7.4's C driver accepts any compiler_eoe from
  IRIX 6.2's on, and its base compiler asks only for `dev.sw.lib`. Builds for 6.3/6.4 (126x) and
  6.5 (127x) pass the rules on a 6.2 system just as the 6.2 builds (123x) do. Version numbers and
  descriptions ("7.3 on irix 6.2") tell them apart, and `runcheck` asks the binaries.

**IRIX 6.5's products** (gendist V650) add subsystem attributes:
- `b<low> <high>`: an update's base. MIPSpro 7.4.4m's `c_fe.sw.c` has `b1278640010 1278640010`:
  it goes over 7.4. The resolver takes it as a prerequisite on the same subsystem.
- `s` and `F` stand beside it; their meanings are unknown.
- `A<rule>` appears on IRIX 6.5's eoe.base (`Aeoe*.sw.unix 0 1269999999`).

All three are INFERRED; this description is a GUESS that fits what's been seen.

## Will it run? `runcheck`

inst's rules say what may be installed over what, not what the programs need from the libraries.
[elfcheck.py](../tools/irixsw/elfcheck.py) asks the binaries, the way rld would. `runcheck` takes
products (and `--assume`) and:
1. Collects the products, and takes every program and shared object of their default subsystems
   out of the image archives (`.sw` etc.). The data follows its path, as compress(1) data or raw.
2. Reads each ELF file:
   - its ABI (o32, n32 from `EF_MIPS_ABI2`, or 64);
   - its instruction set (`EF_MIPS_ARCH`);
   - `DT_NEEDED` and `DT_RPATH`;
   - the `.liblist` (the interface version each needed DSO was linked against);
   - its undefined symbols.
3. Finds each needed DSO the way rld does, in the RPATH, the ABI's library directories and the
   program's own directory:
   - It uses the newest copy the target has installed. A patch's copy wins over the base's: libc
     comes from patchSG0003490 on the master.
   - It follows the .idb's links, picking the one whose `mach()` matches the hardware:
     `usr/lib32/libm.so` is `mips3/libm.so` on an R4000 and `mips4/libm.so` on R5000, R8000 and
     R10000.
4. Reports:
   - DSOs that aren't there;
   - interface versions the DSO doesn't list (`DT_MIPS_IVERSION`);
   - symbols nothing defines;
   - programs built for a newer instruction set than the CPU's. Files under `mips4/` are only
     ever used on mips4 CPUs.

Notes on the check:
- A plugin DSO (cg.so, lno.so in `usr/lib32/cmplrs`) takes symbols from the program that loads it.
  Those of the programs and DSOs in its directory count.
- rld's own `_rld_*` symbols count too.
- One plugin symbol is still reported though it isn't a problem: lno.so's `Rail`. An `-O3` compile,
  which loads lno.so, works.

It found exactly what the test installs found:
- 7.1's n32 `fec` needs the n32 libm (compiler_eoe.sw32.lib), and the o32 `cfe` needs nothing more.
- MIPSpro 7.3's n32 front ends need that libm too. With it and the 7.3 runtime patches, all 85
  programs and DSOs of the 7.3 compilers check clean (one plugin symbol aside), and they ran.

## What the scanner reads

[media.py](../tools/irixsw/media.py) reads all of these, nested to any depth:
- directories;
- CD and disk images:
  - an SGI volume header with EFS;
  - bare EFS;
  - ISO 9660 with Rock Ridge or Joliet names;
  - raw 2352-byte sectors (mode 1 or 2), found wherever their sync pattern starts. The Nero
    `.nrg` of Alias Composer has a 150-sector pregap, and its `.iso` twin has 912 bytes of
    something else first;
- tar, `.tardist`, and tar compressed with gzip, bzip2, xz or compress;
- zip;
- rar and 7z, through 7-Zip.

Notes on how it reads them:
- `.Z` goes through `gzip -dc` when there is a gzip, which reads compress(1) data about 50 times
  faster than the Python decoder it falls back to.
- A member of a compressed tar is read once:
  - a small one (a product description, an .idb) is kept in memory;
  - a large one is sniffed and continued from the same stream;
  - an image or zip inside a stream is copied to a temporary file first.

What it doesn't read (634 errors in that catalogue):
- **IRIX 4 products** (`pd001V400P15` etc., about 600 of the errors). These are Alias's 1993
  InSight products and the 4.0.5 / 4.1.1 maintenance products (`maint_*`). They repeat each
  description after the date and after each version. They're irrelevant to IRIX 5 and 6.
- **XFS disk images.** A compressed image whose volume header has no EFS partition isn't even
  decompressed (a 16 GB dd image did that once).
- **UDF-only DVD images.** No IRIX media is one.
- **Images it can't place.** A file with an image extension where nothing is found, such as a data
  `.bin`, is passed over quietly.
- **Damaged files**, which are listed:
  - a CRC error in `alias_wavefront_maya4_irix.tar.gz`;
  - an unsupported zip method;
  - a third-party product file (Discreet's DLfonts) whose own string lengths are wrong;
  - a truncated archive.org image (Cosmo Software May 1996: 119 MB of a 323 MB filesystem),
    which reads as empty.
- **Damage it can't see: files of the right size that end in zeros.** A product's description stands
  at the front of its archive, so the catalogue has the product though its images are gone. Fifteen
  loose patches for IRIX 5.3 in circulation are like that: their first 393,216 bytes are right, the
  rest is zeros (2303, 2368, 2445, 2563, 2605, 2693, 2709, 2767, 2770, 2846, 2995, 3072, 3149, 3175
  and 3176, also inside `indy53big.7z` and `irix53_indy_big2.iso`). Whole ones are to be had
  (Sources): every file's images unpack to the sizes and checksums in its `.idb`.

Its own robustness fixes, each from a hang or leak met on a real collection:
- A read past the end of a truncated image stops instead of looping.
- A damaged filesystem's directory cycles are cut.
- A gzip pipe is killed, and its feeder thread joined, when it's closed after sniffing; 92 had
  piled up.
- Temporary copies a killed scan leaves are removed on the next scan.
- A rescan stopped half-way through a source reads it again.

Every unreadable thing is listed in the catalogue's `errors` table, with its location. A source
with errors is read again on the next scan, since a newer irixsw may get further.

## inst under B2R

- Lines typed on the serial console stop at about 255 characters (the tty's canonical buffer).
  Longer commands are cut off silently.
- In a run without `-G`, quitting inst after an install fails with "ERROR: INCOMPATIBLE SUBSYSTEMS
  INSTALLED". It is the RealityEngine patches (patchSG0003238: "incompatible with your
  hardware"). `set rulesoverride on` lets inst quit without removing them.
- `keep *` before `install NAME` stops inst picking other upgrades from the same CD; IDO 7.1 also
  brought impactI2V_dev.
- IRIX 5.3's inst:
  - it won't take a distribution directory on an ISO 9660 CD, such as a host folder as a CD (`-R`):
    "Cannot mount local CD". Copy the directory to the disk first;
  - `versions -b` lists whole products only. For a subsystem ask `versions NAME`, and mind the header
    line, "I = Installed, R = Removed", which begins as an installed subsystem's line does.
- A downgrade, such as replacing DF 1.2's 7.3 driver-only c_dev.sw.c with 7.1's, is conflict
  choice "1a. Replace ...".
- The compilers' FLEXlm keys of 1999 encode a start date (`lmdiag -n -c /var/flexlm/license.dat
  cc`): 4-jun-99. Before that date FLEXlm refuses them ("Feature start date is in the future").
  Ty's decision (2026-11-29): the SmartWatch always runs in 1999, starting on the host's month and
  day, or 154 days later if that is before 4 June, so the keys always work
  ([ds1216.md](ds1216.md), [ip17.md](ip17.md) "The date").
- At `quit` 6.2's and 6.5's inst run `rqsall` over the programs and libraries ("Requickstarting ELF
  files"). For a whole 6.5.22 that takes about a minute, nearly all of it SGI's own pause: the
  program sleeps 0.12 s after each file that it has rewritten (CONFIRMED by IRIX's own trace, `par`:
  of 7.4 s, 7.0 were 58 calls of `sginap`).
- The RealityEngine's microcode is installed with an exit command that programs its flash
  ([re-mpg.md](re-mpg.md#the-ge8-eeprom)). It takes some seconds.
- IRIX 5.3's inst can lose the end of a program that it started when several CPUs run, and then
  waits for good. B2R mends that in the installer's own kernel ([irix-fixes.md](irix-fixes.md) "The
  installer's lost signal"). For an installed 5.3 with several CPUs that isn't done: `runon 0 inst`
  keeps inst and what it starts on one CPU.
- `Add_disk` (a second disk: [guide.md](guide.md#a-second-disk)) works on 5.3. 6.2's makes an XFS
  file system and writes `efs` into /etc/fstab for it, so that its mount fails (CONFIRMED in SGI's
  script and in a run, 2026-12-30); 6.5.22's writes `xfs`.

## Results for the Crimson's IRIX 6.2

Worked out and installed on 2026-11-14 and 15. The reports are in `build/irixsw_reports/master62/`
(`report --assume @tools/irixsw/plans/mipspro73-irix62.assume`).

**Compilers.** The newest MIPSpro built for IRIX 6.2 is **7.3**.

MIPSpro 7.3.1.x and 7.4.x exist only as IRIX 6.5 builds. The front ends "7.3 on irix 6.2"
(1235539210) match the master's DF 1.2 base compiler exactly (also 1235539210, WHIRL 0.31):

| Front end | Products it needs (all at 7.3) | Where it was found |
|---|---|---|
| c_fe | c_dev | the MIPSpro C 7.3 CD (812-0707-003); the All-Compiler CD May 1999 (812-0925-001); archive.org |
| c++_fe | c++_dev | the C++ 7.3 CD (812-0400-009); the All-Compiler CD; archive.org |
| ftn77_fe | ftn77_dev | the All-Compiler CD; archive.org |
| ftn90_fe | ftn90_dev | the All-Compiler CD; archive.org |

They also need what DF 1.2 has but the master left out:
- the n32 runtime library subsystem, compiler_eoe.sw32.lib (the n32 libm);
- the 7.3 runtime patches 3598 (base), 3597 (Fortran) and 2813 (C++).

This was installed with `tools/irixsw/plans/mipspro73-irix62.specs` and checked with the
user-supplied licence:
- first on a copy of the master;
- then, 2026-11-15, on the master itself in a `-G` run ([ip17.md](ip17.md) "The master disk").

In both:
- C, C++ and Fortran 77 in o32 and n32, and Fortran 90, compile and run;
- an `-O3` n32 loop over libm's `sqrt` gives 21097.455887, as on the host.

The master's inventory after it is `build/ip17/inv62_73/tmp/inv/`. Its patch report
(`build/irixsw_reports/master62_73/`) is the same 85 patches that `--assume` predicted from the
inventory before.

A static check says more. MIPSpro 7.4's C and C++ programs (the 6.5 build) find everything they
need in 6.2's libraries plus the 7.3 runtimes. Two programs don't:
- its Fortran 77 front end needs `isnanl`;
- its o32 lint needs `__libc_attr`.

So 7.4 C/C++ might run on 6.2. It isn't tested, and SGI made it for 6.5.

**Patches.** For the master with that plan in: 307 patches in the collection apply.
- 120 aren't replaced by another of them.
- 35 of those are installed.
- **85 are new** (`build/irixsw_reports/master62/patches.specs`). They include:
  - newer revisions of the three 7.3 runtime patches (3911, 3743, 3742);
  - the 7.3 back end (3709), C front end (4146), C++ front end (4141) and Fortran 90 front end
    (3740);
  - the 6.2 all-platform kernel rollup (3704);
  - the libc rollup with Y2K fixes (3771);
  - the rld rollup (3910).

Cautions:
- **Kernel patches.** They change the kernel that `sys/irixfix.asm` patches by signature, so test
  a kernel patch on a copy first.
- **Other hardware.** Some carry no hardware rule but are for hardware a Crimson hasn't got:
  - the Indigo/Indy Ethernet driver (2468), the EPLEX driver (1850), PC Card (1321), VINO video
    (1275), the 6.4 PCI audio card (2505) and scanners (3379).

  Leave them out with something like `--exclude 'Indy|Indigo|VINO|PC Card|EPLEX|PCI Audio|scanner'`.
- **Incompatibilities.** Nine patches are left out for them, with the reason given:
  - the 7.1 compiler patches, which the installed 7.3 subsystems refuse;
  - the Trusted IRIX rollup;
  - an old libblas patch the 7.3 runtimes replace.

**The 78 patches.** The Crimson's set is
[tools/irixsw/plans/patches-irix62-crimson-mipspro73.specs](../tools/irixsw/plans/patches-irix62-crimson-mipspro73.specs).
It is the 85 above, minus:
- the six drivers for other hardware;
- patchSG0001653, which the file check catches.

That leaves 78 patches (410 MB, from the patch CDs, the loose 6.2 tardists, a Freeware CD and
the 7.4.4m distribution). They went on a copy of the master first, then on the master, in `-G`
runs, with the steps of "The process": inst listed 86 conflicts (85 patch subsystems whose base
isn't installed, and patchSG0003334's `eoe_sw.perf`, which needs Performance Co-Pilot), all "Do
not install"; `go`; `quit`; and `init 6` built and booted the new kernel.

Checks on the patched copy:
- the system log shows nothing but the usual standalone-network warnings;
- the RealityEngine's GEs run;
- xdm's login shows, logging in brings up the Indigo Magic desktop;
- C, C++ and f77 (o32 and n32), f90 and `-O3` all work;
- the Vulkan validation log stayed empty;
- its inventory (`build/ip17/inv62_p78/tmp/inv/`) gives 113 patches installed and **0 new** in
  the collection.

On the master the compilers, `-O3` and xdm's login all check out. Its inventory
(`build/ip17/inv62_master78/tmp/inv/`) lists exactly the products and versions of the tested
copy. The report (`build/irixsw_reports/master62_patched/`) finds 113 patches installed and 0 new.

**The demos.** IRIX 6.2's demo software is
[tools/irixsw/plans/demos-irix62.specs](../tools/irixsw/plans/demos-irix62.specs): the rest of
the `demos` product, Inventor 2.1.2's demos and Performer 2.0.1. How the patches were found:
- `patches TARGET --assume` with the planned subsystems (`build/ip17/demos62/assume.txt`) gave
  three new ones that touch them, all for Performer: 1347 (2.0.2 for 6.2), 1696 (2.0.4 for 6.x)
  and 1414 (the 5.3 build of 1347, whose base range reaches 6.2's Performer; left out).
- No patch touches the `demos` product.
- The installed patchSG0002979 has a subsystem for `inventor_eoe.demo.progs`, so it goes in the
  distribution too: a new base's subsystem from an installed patch isn't something `patches`
  reports.
- 1347 and 1696 patch the same DSOs (209 files in common) without replacing each other. SGI's
  own 6.2 Fix on Fail CDs (1998) carry both, inst found no conflict, and only 1347 has 2.0.2's
  sample data and ASD terrain. Both went on.

They went on a copy first, then on the master: `keep *`, the subsystems the plan names, no
conflicts, `go`, 184 MB, no reboot. Three of Performer's post-install commands failed, because
the first subsystem to lay down a link had already renamed it; `continue` past each worked. The
master's inventory (`build/ip17/inv62_master_demos/tmp/inv/`) has 115 patches, and `patches`
finds only 1414 new.

## SGI's OpenGL toolkits on a RealityEngine

Three toolkits, tried on copies of the disks on 2026-12-24, without a window or the graphics card.
`inst` takes them all without a word about the board; Volumizer needs `ifl_eoe`.

| product | what it is | on a RealityEngine |
|---|---|---|
| Volumizer 1.1 (`Volumizer_eoe`, `_data`; CD 812-0854-002) | volumes as 3D textures or stacks of 2D ones, 21 demos | whole on the R4400 Onyx, in part on the others: below |
| Volumizer 2.3 (`Volumizer2_eoe`, `_dev`) | another interface (`libvz.so`), IRIX 6.5 | its demo `volview` wants `libmpk.so` of the Multipipe SDK 1.x or 2.0; not run |
| Optimizer 1.2, Cosmo 3D 1.2 (`Optimizer_eoe`, `_dev`, `Cosmo3D_eoe`) | a scene graph, simplification and tessellation of large models | run on both Onyxes, in both graphics modes: 19 of Cosmo 3D's 21 examples and the Optimizer programs tried are right |
| Shader 3.1 (`shader_dev`; `shader_eoe` on 6.5.22's CDs) | compiles a shading language (ISL) into passes of OpenGL 1.1 | runs; what can't be right: below |

- **The board's name** (`glGetString(GL_RENDERER)`) is compiled into each machine's `libGLcore.so`
  and isn't the same everywhere: `REC/S/1/2` on the Crimson, `REV/L/4/8` on the R4400 Onyx,
  `RES/L/4/8` on the R10000 Onyx (CONFIRMED). Programs that go by it see different machines.
- **Volumizer 1.1 knows `REV` alone** (CONFIRMED in `libvo.so`). For another name it asks with a
  proxy texture, which the RealityEngine's OpenGL refuses, and reads the answer from a place that it
  never set: on the R10000 Onyx its demos with 3D textures end with SIGTRAP, on the Crimson they run
  without the lookup table. SGI's library, not the emulator (INFERRED for the real machines).
- **Shader:** a window over 512 needs a texture larger than the library's own `GL_MAX_TEXTURE_SIZE`,
  and copies into a texture must lie on multiples of 32 ([hle-opengl.md](re/hle-opengl.md)). Its
  marble copies through the pixel maps (`glCopyPixels` with `GL_MAP_COLOR`, u.hi 88), which venice
  HLE doesn't carry out; SGI's `glCopyPixels` ignores the colour matrix (CONFIRMED from a
  recording); and `ipf2ogl` writes C for plain texture coordinates that has to be mended by hand
  (`USER`).
- **Three rules of SGI's OpenGL** that a program for the RealityEngine meets: `glBindTexture` turns
  texturing off for a mipmapped texture that was loaded while texturing was off, until the next
  `glEnable`; `glTexSubImage2D` is refused on a texture made with pixels
  ([hle-opengl.md](re/hle-opengl.md) "Part of a level"); a clamped coordinate below about -65,536
  texels overflows the word it is sent in.

## SGIQuake on the Crimson

SGI's port of id Software's Quake to IRIX, version 1.11 (September 1997), runs on the Crimson with
IRIX 6.2: the software build through Xlib, the OpenGL one on the RealityEngine, in a window or on
the full screen, with its textures, lightmaps, multisampling and detail texture. The files that
install and test it are in [tools/quake/](../tools/quake).

| File | ABI | On the Crimson |
|---|---|---|
| `quake.sw.o32`, `quake.gl.o32` | o32, MIPS II | yes, with the stand-in `libaudio.so` and `-nosound` |
| `quake.sw`, `quake.gl` | n32, MIPS III | not tried: 6.2 doesn't install their libraries by default |
| `quake.sw.r10k`, `quake.gl.r10k` | n32, MIPS IV | no (the R4400 is MIPS III) |

**The library.** Every build links `libaudio.so` of IRIX 6.3, which 6.2 has only as a static
library, so rld refuses the program. With `-nosound` no audio call is made: the library only has to
be there. [alstub.c](../tools/quake/alstub.c) is a stand-in with the 15 functions that the o32
builds import, built inside IRIX and found through `LD_LIBRARY_PATH`; nothing of IRIX's is changed.
[runq](../tools/quake/runq) sets that up.

**Installing:**
1. `sh tools/quake/mkdisk.sh` makes a transfer disk from the package (`sgiquake.tar.gz`) and the
   game's `PAK0.PAK` and `PAK1.PAK`, which IRIX must see as `quake/id1/pak0.pak` and `pak1.pak` in
   lower case.
2. With that disk at SCSI ID 2, as root:

   ```
   mkdir -p /usr/games; cd /usr/games; tar xf /dev/rdsk/dks0d2s6
   cd quake; chmod +x quake.* runq test_wingman_warrior; mkdir -p lib
   cc -32 -shared -o lib/libaudio.so alstub.c
   ```

3. On the desktop, in `/usr/games/quake`: `./runq sw`, `./runq gl` or `./runq gl -nofullscreen`.
   With two pipes, full screen is the display that `DISPLAY` names.

[qrun.sh](../tools/quake/qrun.sh) does it by script on a copy-on-write run of the disk.

**Speed:** `timedemo demo1`, on 2026-11-29: 28 to 29 frames a second for the OpenGL build with
venice HLE, in its window and on the full screen alike, 20 for the software build and 20 for the
OpenGL one with `--jit`. The guest's CPU sets the pace, not the drawing (INFERRED).

**The mouse.** Full screen, the OpenGL build hides the cursor, sets X's acceleration to 1/4, warps
the pointer to the middle each frame and turns by the distance times 4 x `sensitivity`; so it turns
by the mouse's counts ([input.md](input.md#relative-mode-the-guests-cursor-hidden)). IRIX itself
passes the serial mouse on only every 20 ms: `duart_rsrv_duration` (`HZ/50`, in
`/var/sysgen/master.d/sduart`) holds what the DUART received for two clock ticks. With it set to 0
and the kernel made again (`autoconfig`) the pointer moves every 1.8 ms and SGIQuake reads new
motion in 75% of its frames instead of 61%: Ty found it "a lot more playable". In a window it reads
the mouse only with `_windowed_mouse 1`.

**The clock.** The game measures its frames with `dmGetUST`, which IRIX 6.2 answers from the R4400's
Count ([ip17.md](ip17.md) "The R4400's Count"), and moves its physics by them. So Count has to
follow the host's time while the devices do; on the CPU's cycles, jumps were now high, now low.

**What hitches it:** IRIX's texture downloads. The game's textures don't all fit in a
RealityEngine's texture memory (4 MB), and the kernel loads them again as they come into view, up to
millions of FIFO stores in one frame. A real Crimson makes the same downloads.

**SGI's own remark** in the package: a bug in the RealityEngine's texture manager made the OpenGL
build of little use there. On IRIX 6.2 with patch 2739 (April 1998, later than the package) it isn't
seen; the patch may have fixed it (GUESS). What the game needs of the graphics: texture loads
through the GEs ([hle-opengl.md](re/hle-opengl.md) "glTexImage2D from patch 0918: u.hi 5F"),
textures without alpha ([re-raster.md](re-raster.md#a-texture-without-alpha-0x418f)), and polygon
offset, which venice HLE doesn't carry out for it ([hle-opengl.md](re/hle-opengl.md) "Status").

**Open:** what its full-screen mode asks of SGI's video extension (XSGIvc), and its gamma, which it
loads through the same extension ([re-display.md](re-display.md#gamma)).

## Open questions

- The meanings of the `D` and `R` subsystem attributes (GUESS), and of IRIX 6.5's `b`, `s`, `F`
  and `A` (INFERRED, GUESS; `s` and `F` unknown).
- MIPSpro 7.4's C and C++ might run on IRIX 6.2 (the static check passes); not tested.
- IRIX 4 products, XFS images and UDF-only images aren't read.
- runcheck reports lno.so's `Rail`, which isn't a problem.

## Sources

- [tools/irixsw/irixsw.py](../tools/irixsw/irixsw.py), [pd.py](../tools/irixsw/pd.py) (the format,
  in its header), [media.py](../tools/irixsw/media.py), [elfcheck.py](../tools/irixsw/elfcheck.py),
  [check_pd.py](../tools/irixsw/check_pd.py), `tools/irixsw/inventory.drive`,
  [tools/irixsw/plans/](../tools/irixsw/plans).
- [tools/xferdisk.py](../tools/xferdisk.py), [tools/drive.py](../tools/drive.py).
- The catalogue `build/irixsw.db`; the reports in `build/irixsw_reports/`; the inventories in
  `build/ip17/inv62*/tmp/inv/`.
- [ip17.md](ip17.md): the Crimson, its master disk and its clock.
- jan-jaap's file server, a collector's: IRIX patches, <https://ftp.jurassic.nl/pub/irix/patches/>,
  and packages, <https://ftp.jurassic.nl/pub/irix/cool_software/>.
- SGIQuake: the package, its `README.TXT` and id's files, and a mirror of SGI's
  page of April 1997, <https://nekofiles.irixnet.org/Games/Quake/quake/>.
