# The RealityEngine's files in every IRIX release

`tools/re/venicefiles.py` takes stock of every file SGI shipped for the RealityEngine family
("venice": the RealityEngine and VTX on the Power Series and the Crimson, RealityEngine2 and VTX on
Onyx and Challenge) across the IRIX collection the catalogue knows (`build/irixsw.db`,
[irix-software.md](irix-software.md)). That is 3,327 paths in 10,975 versions, IRIX 4.0.1 to 6.5.30.
So "which releases and boards run this file, and which patches change it?" becomes a lookup, not a
new search of the collection. The tool also takes any kind of file out of the collection, checked
against the .idb, and runs the kernel driver check below on every build at once.

Decision (Ty, 2026-11-29): find everything related to venice across all supported systems and IRIX
releases once, rather than checking each time a question comes up.

## Status

2026-11-29:
- The inventory is built from the catalogue in 16 s.
- Extracted, with 0 errors: every version of the kernel driver's files (205 versions, 59 MB) and
  of the headers (46).
- The microcode has its own survey, with command-table comparisons:
  `build/re/ucode_versions/REPORT.md` (2026-11-27; the pairs the HLE knows from it:
  [re-hle.md](re-hle.md#the-pairs-the-hle-knows)).
- 2026-12-06: every version of 11 DG2 video formats and their `README` (`dg2/vof/`: 640x480_60,
  640x512_60, 800x600_60, 960x680_60, 1025x768_60, 1280x1024_60, 1280x1024_72, 1280x492_120s,
  1600x1200_60, 1920x1035_30i and 1920x1080_60; 210 versions of the formats, in seconds), read in
  [re-display.md](re-display.md#video-formats-vof). The DG2's bitstreams are the FPGA kind's
  `dg2/xilinx/*.mcs`, one file per part.
- The other kinds are mapped but not extracted (sizes under [By kind](#by-kind)). More formats:

  ```
  python -I tools/re/venicefiles.py extract --kind "video formats" --path "dg2/vof/1600x1200_50\.u$"
  ```

## What counts as a venice file

- **SGI's tag.** Every .idb line whose `mach()` names `GFXBOARD=VENICE`. This is SGI's own mark for
  a file inst installs only on a RealityEngine system: the microcode, video formats, Xilinx
  bitstreams, GL libraries, the X server, gfx tools, diags and RE-only demo data. Some such files
  are shared with other boards, so their `mach()` lists several boards.
- **The name.** Every line whose path or source path names the RE (`venice`, `VENICE`, `fcg*`,
  `/RE/`, `/RE2/`, `IPnnRE`, `realityengine`). This catches the kernel driver, which is tagged by
  `CPUBOARD` instead, and its headers, master.d entry and examples. Those install on every system.

`SUBGR` and `CPUBOARD` in `mach()` tell the boards apart. The GL libraries are per board under
`usr/gfx/arch/`: IP17REC, IP19REV, IP21RET, IP25RES, and their 32-bit and 64-bit forms.

A **version** is a path's distinct (size, sum): the .idb's own size and BSD checksum (`sum -r`).
Each version lists its places: product, version number, release, subsystem and `mach()`.

The **release** of a place comes from, in order:
- the product's description for eoe, eoe1 and gl_dev (", 5.3", ", 6.5.13m"), or a patch's ("for
  IRIX 6.2");
- for other products, the release of the eoe or eoe1 nearest their version number. x_eoe's and
  dev's descriptions name the X and compiler versions instead;
- for a patch whose description names none, its number's range.

## Using it

```
python -I tools/re/venicefiles.py build                       # the map: build/re/venice/inventory.json, SUMMARY.md
python -I tools/re/venicefiles.py show "IP17boot/venice\.a"   # every version and place
python -I tools/re/venicefiles.py extract --kind kernel       # into build/re/venice/files/<sha256[:12]>/<name>
python -I tools/re/venicefiles.py kernel                      # build/re/venice/KERNEL.md
```

`extract` takes each version from the product that can give the most of them. It reads the image
archive's record at its offset and checks the record's path, size and BSD sum against the .idb
line. `extracted.json` lists what it took and where from, and a second run skips those versions. Its
reading of image archives follows the microcode survey's `extract.py`. After adding to the
collection, run `irixsw.py scan` first, then `build` again.

## By kind

| kind | paths | versions | bytes | releases |
|---|---:|---:|---:|---|
| kernel (driver, master.d, sysgen) | 10 | 205 | 59,028,434 | 4.0.5E .. 6.5.22 |
| microcode | 75 | 629 | 215,447,741 | 4.0.5E .. 6.5.30 |
| video formats (DG2, VS2 `vof`) | 362 | 4,607 | 22,007,558 | 4.0.5E .. 6.5 |
| FPGA (Xilinx bitstreams) | 10 | 26 | 563,106 | 4.0.5E .. 6.5 |
| headers | 25 | 47 | 1,405,820 | 4.0.5 .. 6.5 |
| GL libraries (`usr/gfx/arch`) | 42 | 1,152 | 1,847,480,984 | 5.1 .. 6.5.22 |
| X server | 23 | 431 | 645,526,895 | 4.0.5E .. 6.5.30 |
| other libraries | 39 | 123 | 103,649,464 | 4.0.1 .. 6.5.22 |
| gfx files, programs | 85 | 566 | 167,151,945 | 4.0.1 .. 6.5.30 |
| diags | 1,197 | 1,424 | 237,088,174 | 4.0.5H .. 6.2 |
| demos, examples | 1,175 | 1,409 | 140,459,618 | 4.0.5E .. 6.5.11m |
| man pages, other | 284 | 356 | 12,840,848 | 4.0.5 .. 6.5.22 |

(Bytes count each version once. `build/re/venice/SUMMARY.md` has the boards per kind and the paths
per release.)

## The kernel driver

venice_data, the pipe's kernel state that `sys/irixcur.asm` reads, belongs to the RE driver,
`usr/cpu/sysgen/IPnnboot/venice.a`, which lboot links into `/unix`. So only a product or patch that
ships the driver can move it; a kernel rollup like 6.2's 3704 doesn't. The collection has 191
builds of it: IP5 (the Power Series) 10, IP17 (the Crimson) 16, IP19 63, IP21 55 and IP25 47.

| board | objects | builds | with the 5.3 layout's code | with the 6.2 layout's code |
|---|---|---:|---|---|
| IP5 | ECOFF | 10 | the five 5.3 builds: three eoe1 builds, patches 154 and 918 | - |
| IP17 | ECOFF (5.1.1 .. 6.1) | 11 | - | - |
| IP17 | ELF32 (6.2, 6.3) | 5 | - | all five: 6.2, RE rollups #1, #2, #4 (1442, 1702, 2739), 6.3 |
| IP19 | ECOFF (5.x) / ELF64 (6.x) | 13 / 50 | - | - |
| IP21, IP25 | ELF64 | 55, 47 | - | - |

**What "has the layout's code" means.** Each layout was read from one kernel:
- 5.3's from `build/re918/unix`, the 4D/480 disk's `/unix`, linked from the base 5.3 driver;
- 6.2's from the 6.2 CD's `/unix`.

A build has a layout's code when the blocks the layout was read from are in its archive word for
word. The blocks are the position's store, the retrace's formula and load, and (for 6.2) the
pointers' setup. Only the fields the link fills in may differ: a jal's target, and an immediate
that is 0 in the archive's .o where the instruction is a lui or its base register is $gp or such a
lui's. A struct offset that moved would differ with both immediates nonzero, so it can't pass as a
link field. Results are in `build/re/venice/KERNEL.md`.

So the two layouts cover what the emulator runs at every patch level in the collection: the Power
Series on 5.3 and the Crimson on 6.2. They don't cover 5.1.1 or 5.2 on any board, 5.x or 6.1 on the
Crimson, or any Onyx build. Any build the layouts don't cover gets the cursor at the retrace
([irix-cursor.md](irix-cursor.md)), never a wrong one: irixcur checks its formula against every
load the kernel makes.

## SGI's declaration of venice_data

`usr/include/sys/venice.h` declares `struct venice_data` in all twelve versions in the collection,
4.0.5E to 6.2. No later release in the collection ships the header. Its names for what the cursor
code reads (6.2's header):
- `cposx`, `cposy`: the position;
- `newcpos`: the update flag;
- `csize[VENICE_MAX_CURSOR_ID+1]`, `oldcsize`, `newcid`;
- `cfudgex`, `cfudgey`: "cursor fudge factor";
- `cursor_attrib`: a `struct venice_select_cursor_args`;
- per video channel, `cursor_fudge_x` and `cursor_fudge_y`.

Matched against the code's offsets, these names make the cursor's formula readable in both
releases ([irix-cursor.md](irix-cursor.md) "How the cursor moves"):
- **CONFIRMED** by the declaration's arithmetic: every field from `cposx` to `cursor_attrib` is an
  int, and a `vof_head_info` record is 0x88 bytes.
- **INFERRED**: where `info.vof_head_info[]` and `ypmax` sit, and the channel byte,
  `currentCursorHead.headNumber`.

## Open questions

- **venice_data's whole layout from SGI's declaration**: a struct layout for o32 (and, for Onyx,
  the 64-bit kernels' ABI) for each header version. The cursor's fields are named already. A full
  layout would also place `gfx_data`, `sema_t` and the rest, and give any release's layout from
  its header, to check against the driver's code as above.
- Onyx's 6.3 to 6.5 drivers have no header in the collection: their layouts would come from the
  code.
- The other kinds, extracted when a question needs them. The GL libraries (1.8 GB) and the X
  server (646 MB) are what make the FIFO commands, so they're where the HLE's "slight command
  variations" between releases would show. The microcode is already in its own survey.
- 20 places have no release: freeware, books, gnat.

## Sources

- `tools/re/venicefiles.py`; its output in `build/re/venice/`: `inventory.json`, `SUMMARY.md`,
  `KERNEL.md`, `extracted.json` and `files/`. `files/` holds SGI's files, not in git.
- The catalogue: `build/irixsw.db` ([irix-software.md](irix-software.md), `tools/irixsw/`).
- The microcode survey: `build/re/ucode_versions/REPORT.md` and its `tools/`.
- [irix-cursor.md](irix-cursor.md), `sys/irixcur.asm`.
