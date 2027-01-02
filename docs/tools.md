# Tools

How B2R is built, driven and checked: the build script and what it makes, the driver for the
emulator's console and window and its scripts, the disk and file tools, the profiling and
measurement harnesses, the tests of the CPU cores, and the tools that check the RealityEngine pipe
against its reference model. None of them is part of the emulated machine. They run on the Windows
host, from the repository root.

**Source files:** [build.ps1](../build.ps1), [tools/](../tools), [tools/re/](../tools/re) (its own
reference: [tools/re/README.md](../tools/re/README.md)), [tools/perf/](../tools/perf),
[tools/spec95/](../tools/spec95), [tools/spec2000/](../tools/spec2000),
[tools/irixsw/](../tools/irixsw), [scripts/](../scripts)
([scripts/README.md](../scripts/README.md)), [test/](../test), and the check tools in `gfx/`
([gfx/test/getest.asm](../gfx/test/getest.asm), [gfx/gfxview.asm](../gfx/gfxview.asm)).

## Status

- **Written, never run:** the live side of captures (`b2r -K`, `drive.py`'s `state` and
  `capture` steps; [re-renderer.md](re-renderer.md#captures)), and the in-rectangle answer of
  `livestate.py pixel`.
- **Not in the repository:** what the tests read and what comes from SGI or SPEC: the traces
  (`build/re`), the disks, the PROMs, the diagnostics' files, the benchmarks. What needs them says
  so and is left out.
- The measurements on this page are from 2026-11-06 unless they say otherwise. The long sessions'
  traces that they were made on (`td_pat1`, `mandel`, `ide1`, `td_rep1`) are no longer kept.

## Conventions

- **Run from the repository root.** The tools read and write `build/...` relative to the current
  directory. Three harnesses change to the main checkout themselves, so they use its
  `build/` even when started from a worktree: [tools/perf/run.sh](../tools/perf/run.sh),
  [tools/perf/run62.sh](../tools/perf/run62.sh) and [scripts/spec_all.sh](../scripts/spec_all.sh).
  `tools/spec95/specrun.sh`, `abrun.sh`, `tools/r4kcorpus.sh` and `tools/r3kcorpus.sh` change to the
  checkout they are in.
- **Disk images are written in place.** The emulator's `-D` images take the guest's writes. The
  harnesses copy the disks first (`run.sh`, `spec_all.sh`, `specrun.sh KEEP=1`) or open them
  copy-on-write with the emulator's `-o`, which goes before their `-D`s (`run62.sh`, `specrun.sh`).
- **Batch runs don't take the keyboard focus:** the emulator's `-N` opens its window under the
  others and never activates it, and `gfxview -q` opens none. The regression opens none either, and
  starts no other process ([One process](#one-process)).
- **A measured run has the machine to itself:** `run.sh`, `run62.sh` and `spec_all.sh` refuse to
  start while another emulator runs.
- **One tag, one run.** A run's files are named by its tag (`drive.py --tag TAG`:
  `build/run/drive_*_TAG.txt`). `drive.py` appends to its stamps file, so reusing a tag mixes two
  runs' stamps; `run.sh` and `run62.sh` refuse a used tag.
- **Guest paths from Git Bash.** Git Bash rewrites an argument such as `/lib/X11/dyDDX` into a
  Windows path before `efs.py` or `xfs.py` sees it; set `MSYS_NO_PATHCONV=1` (checked 2026-11-28).

## Building: `build.ps1`

```
.\build.ps1                         build everything into .\build
.\build.ps1 -Test                   build, then run the R3000 directed tests on both core builds, the
                                    Python reference model's check of the same images, and the
                                    small tests that the table below says it runs
.\build.ps1 -Clean                  remove what it made first (nothing else that is in .\build)
.\build.ps1 -NoEmu                  skip the system emulator (a running one has its exe locked)
.\build.ps1 -Aot DUMP               also the profiling builds: b2r_aot.exe (every machine, as
                                    b2r.exe) and getest_aot.exe, with the GE code of DUMP
                                    (b2r -j) as a static image
.\build.ps1 -AotDll DUMP            also that image as build\geaot_NAME.dll (NAME = DUMP's), with its
                                    PDB and geaot_NAME_ida.py, for IDA
```

After the link of `b2r.exe` it says what each module gained or lost against main ([size.md](size.md)
"What a build says"): [tools/sizes.py](../tools/sizes.py), whose `--keep` writes
[sizes.txt](sizes.txt) anew for a commit.

`-Aot` and `-AotDll` are described in [re-ge.md](re-ge.md#speed) ("Profiling the GEs", "The
GE code in IDA"); [tools/re/geaot.py](../tools/re/geaot.py) makes the image. `-Test` doesn't run the
R4000 tests ([below](#the-cpu-cores-tests)).

Tool locations are this machine's: NASM 3.02, MSVC's `link.exe` and `clang-cl` (Visual Studio 18),
the Windows SDK's libraries and `rc.exe` (10.0.26100.0), the Vulkan SDK 1.4.363.0 (`glslc`,
`spirv-opt`, `spirv-val` and its tables of SPIR-V for [gfx/shrink.py](../gfx/shrink.py);
`vulkan-1.lib` for `gfxview`) and `python` in the path. Override them with `$env:NASM`, `$env:LINK`,
`$env:SDKLIB`, `$env:RC`, `$env:CLANGCL` and `$env:VULKAN_SDK` (the top of
[build.ps1](../build.ps1)).

The program's icon, `host/b2r.ico`, is in the repository. After a change of the interface's logo
(`ui/icons.asm`) [tools/mkicon.py](../tools/mkicon.py) draws it anew, by hand.

**The version** stands in [host/version.inc](../host/version.inc). The log's line that names the
machine, a crash report, the interface's *Preferences* and the program's properties in Windows take
it from there.

What it produces:

| output | what it is |
|---|---|
| `build/r3ktest.exe`, `build/r3ktest_rmw.exe` | The R3000 test runner (`test/runner.asm`) with the core's two partial-store builds: invalidating the cache line (Power Series, the default) or a 2-cycle read-modify-write (`-dR3K_PSTORE_RMW`: Personal IRIS, Indigo). See [r3k.md](r3k.md). |
| `build/tests/*.r3kt` | The directed test images (`test/cases/*.s`, NASM `-f bin`); old images are removed first. |
| `build/bench/*.r3kt` | The benchmark images (`test/bench/*.s`): they only have to halt; `r3ktest` reports the speed. |
| `build/gfx/*.spv` | The shaders (`gfx/shaders/`), compiled and made small by [gfx/shrink.py](../gfx/shrink.py): each `NAME.comp` as `NAME.spv`, venice HLE's `gl.vert` and `gl.frag` as `gl_vert.spv` and `gl_frag.spv` ([re-renderer.md](re-renderer.md#building-the-shaders)). `gfx/vk.asm` `incbin`s them. After a change of `shrink.py`, `python -I -X utf8 tools/re/spvsame.py OLD.spv NEW.spv` says whether two versions do the same ([re-renderer.md](re-renderer.md#small-shaders)). The interface's, `ui/ui.vert` and `ui/ui.frag`, are `ui_vert.spv` and `ui_frag.spv`, for `ui/vulkan.asm`. |
| `build/gfx/layout.inc`, `build/gfx/layout.glsl` | The layouts the assembly and the shaders share, from `gfx/layout.py`'s table (run before the shaders): the frame buffer image's bands, the bins buffer, the display tables, the draw list's records. `gfx/gfx.inc` includes the first, the shaders the second; the Python tools import `gfx/layout.py` itself. |
| `build/gfxview.exe` | Draws a raster stream (`.rast`) or a capture (`.rcap`) with the emulator's raster stage and Vulkan back end, with no CPU, CP or GE ([below](#the-pipes-check-tools-getest-and-gfxview), [re-renderer.md](re-renderer.md)). |
| `build/getest.exe` | Runs the emulator's CP and GE translators on an MPG trace, for comparison with the reference model ([below](#the-pipes-check-tools-getest-and-gfxview), [re-ge.md](re-ge.md)). |
| `build/mousetest.exe` | `sys/mouse.asm`'s host mode and `sys/irixptr.asm` against a simulated IRIX (its DUART, blocks, `idevPtrInfo` and X server): IRIX's pointer found among decoys and a stale copy, moves in one block, clicks, drags, the guest's warps, the cursor let out of the window with a button held, a grab's bounds, other transforms, X restarting, none found, a capture made before X (raw motion while the pointer is looked for, then host mode by itself), the pointer across two displays and across three ([input.md](input.md)). `-Test` runs it. |
| `build/cdromtest.exe` | `sys/scsidev.asm`'s CD-ROM drive, sent a list of commands as its disc comes and goes, and `host/iso9660.asm`, which makes a folder a CD image, for [test/cdromtest.py](../test/cdromtest.py) to read back and compare ([files.md](files.md#tests)). `-Test` runs it. |
| `build/naptest.dll` | `sys/ip17.asm`'s rule of when the Crimson's guest only waits (`ip17_after`), for [test/naptest.py](../test/naptest.py), which plays the R4000's runs: stores and exceptions, programs that compute, programs that go in circles ([ip17.md](ip17.md) "A program that only looks"). `-Test` runs it. |
| `build/crimsontest.dll` | `sys/ip17.asm`, `sys/mpg.asm` and `sys/irixfix.asm`'s IP17 half, for [test/crimsontest.py](../test/crimsontest.py): the way of the Crimson's drawing words from the CPU to the pipe, random streams of a CPU's stores played one at a time and through its queue ([ip17.md](ip17.md#posted-stores-2026-12-20)); every board's way back, random messages and page stores of the GEs with a kernel that takes its time ([re-mpg.md](re-mpg.md), "A full queue"); and where the fixes of IRIX 6.2's kernel go ([irix-fixes.md](irix-fixes.md)). `-Test` runs it. |
| `build/onyxtest.dll` | The Onyx's modules (`sys/ip19.asm`, `io4`, `s1scsi`, `epcnet`, `fcg`, `sysctlr`, `ds1216`, `aso`, `asoser`) with stand-ins for the core, the pipe and the disks, for [test/onyxtest.py](../test/onyxtest.py) ([ip19.md](ip19.md) "The tests"). `-Test` runs it. |
| `build/soundtest.dll` | `host/sound.asm`, the Audio/Serial Option's sound on its way to Windows, for [test/soundtest.py](../test/soundtest.py), which plays Windows with its outputs, the time and the board ([aso.md](aso.md#checked)). Nothing is played. `-Test` runs it. |
| `build/serialtest.dll` | `host/serial.asm`, what the Audio/Serial Option's ports lead to, for [test/serialtest.py](../test/serialtest.py), which plays a COM port and the program at a pipe's other end ([aso.md](aso.md#checked)). `-Test` runs it. |
| `build/nettest.dll` | `host/net.asm`, the host's network adapter behind the guest's Ethernet, for [test/nettest.py](../test/nettest.py), which plays Npcap, Windows' list of adapters and the board: an adapter that isn't there yet, goes away, sleeps or fails ([ioboard.md](ioboard.md#on-the-hosts-network)). `-Test` runs it. |
| `build/memtest.dll` | `sys/mem.asm`, the emulator's memory, for [test/memtest.py](../test/memtest.py), which takes memory and gives it back at random and looks at every page of it ([system.md](system.md#310-memory-sysmemasm)). It also checks the emulator's sources and file: nothing else asks Windows for memory, and no variable is larger than a page. `-Test` runs it. |
| `build/linktest.dll` | `host/link.asm`, B2R's own machine on the guest's Ethernet, for [test/linktest.py](../test/linktest.py), which plays the guest and checks every byte of every frame ([files.md](files.md#tests)). `-Test` runs it. |
| `build/copytest.dll` | `host/copy.asm`, the files copied into IRIX and out of it, for [test/copytest.py](../test/copytest.py), which plays IRIX, the link and the person who is asked ([files.md](files.md#tests)). `-Test` runs it. |
| `build/sharetest.dll` | `host/share.asm` and `host/nfs.asm`, the folders that Windows and IRIX both use and their file server, for [test/sharetest.py](../test/sharetest.py), which plays IRIX's side of a mount and its NFS client and looks at the files on Windows ([files.md](files.md#tests)). `-Test` runs it. |
| `build/droptest.dll` | `host/drop.asm` and `host/xclient.asm`, the files dropped onto IRIX's desktop, for [test/droptest.py](../test/droptest.py), which plays its X server, its desktop and the person ([files.md](files.md#tests)). `-Test` runs it. |
| `build/dragouttest.dll` | `host/dragout.asm` and `host/xclient.asm`, the files dragged out of the window, for [test/dragouttest.py](../test/dragouttest.py), which plays IRIX, the window, Windows' drag and drop and the person ([files.md](files.md#tests)). `-Test` runs it. |
| `build/screentest.dll` | `gfx/screen.asm`, the window with the mouse and the keyboard, for [test/screentest.py](../test/screentest.py), which plays Windows, the person's hand and the guest ([input.md](input.md#the-host-windows-input-gfxscreenasm)), at any size of the window ([window.md](window.md#checked)). `-Test` runs it. |
| `build/uitest.dll` | The menus "Copy files", "Shared folders" and "Desktop size", their dialogs, the question before a window closes, and the same for a machine that the interface runs (`home`), with the copier, the shared folders and the pipes' video formats behind them, for [test/uitest.py](../test/uitest.py), which plays IRIX and the person on a Windows desktop that nobody sees (40 s). Run by hand: `python -I -X utf8 test/uitest.py [--shots] [TEST...]`; `--shots` writes pictures of the dialogs to `build/run/uitest/`. `steps` reads the interface's sources instead, for a rule that its rows of steps need ([interface.md](interface.md) "How a page is written"). |
| `build/irixcurtest.exe` | `sys/irixcur.asm`'s search and formula on a made-up guest RAM: IRIX 5.3's and 6.2's `venice_data` among decoys ([irix-cursor.md](irix-cursor.md)). `-Test` runs it. |
| `build/repipe.exe`, `build/rerast.exe` | The reference model in C (`tools/re/repipe`, clang-cl with `-ffp-contract=off`, so the doubles stay exact): the CP and GEs replaying a trace, and the raster and display drawing a stream ([tools/re/README.md](../tools/re/README.md)). |
| `build/tracescan.exe` | Lists an MPG trace's commands and VC writes at 2-3 GB/s, with no replay ([below](#finding-things-in-a-trace-tracescan)). |
| `build/rastcmp.exe` | Compares two raster streams word for word, whichever form each is in ([below](#from-a-trace-to-a-picture-fast)). |
| `build/getest_chk.exe`, `tools/re/texchk.py` | With `build.ps1 -Check`: a replay that checks each textured draw's texture and the plane table's kept decode, and the script that runs traces through it ([re-raster.md](re-raster.md#which-textures-stay-decoded)). No graphics card. |
| `tools/re/texloadchk.py` | OpenGL's texture loads (u.hi 5F), random whole levels, parts, 3D textures and levels with a side of 512 to 4096, of every texel kind, through venice JIT (SGI's ge.u) and venice HLE: the same words in texture memory and to the host; then, with `build/getest_chk.exe`, draws between partial loads ([re/hle-opengl.md](re/hle-opengl.md#part-of-a-level-gltexsubimage2d)). No graphics card; 10 s with `--jobs 8`. |
| `tools/re/vertchk.py` | Random vertices: triangles with matrices, lights, materials and texgen of their own in IRIS GL's and OpenGL's states of each IRIX, through venice JIT (SGI's ge.u) and venice HLE, whose `gl.vert` runs on the processor as C++ (`spvsame.py`; clang-cl): the same places, colours and texture coordinates at the corners ([re-tests.md](re-tests.md#random-vertices)). No graphics card; some 10 s; `regress.py` runs it. |
| `build/primhash.exe`, `tools/re/joinchk.py` | What venice HLE's draw records draw, as a hash that doesn't depend on how many primitives share a record, and the script that compares traces and random streams drawn both ways ([re-hle.md](re-hle.md#primitives-that-follow-each-other)). No graphics card. |
| `build/inproc/*.dll` | `getest`, `gfxview`, `repipe`, `rerast`, `tracescan` and the two `r3ktest`s a second time, for the regression's one process, and `native.dll` for its Python ([below](#one-process)). |
| `build/b2r.exe`, `build/b2r.map` | The emulator, every machine: `--system` chooses the board or the model, `--num-cpus`, `--cpu-mhz` and `--mem` its size ([system.md](system.md) section 2). The IRIS Crimson's IP17 and the Onyx's IP19 have the R4000's core ([ip17.md](ip17.md), [ip19.md](ip19.md), [r4k.md](r4k.md)), which is also the R10000's of the Onyx's IP25 ([ip25.md](ip25.md), [r10k.md](r10k.md)) and the R3000's of the Power Series' IP7, IP13 and IP15 ([fast-core.md](fast-core.md)); those have the accurate R3000 core beside it, its invalidating build ([r3k.md](r3k.md)). What makes the file small: [size.md](size.md). The linker map is for `tools/r4kprof.py`. |
| `build/r4ktest.exe` | The R4000 test runner (`test/r4k/runner4.asm`; `-J` with the page JIT). Its `.r4kt` images are made by `test/r4k/asm4.py` and `fuzz4.py`, not by `build.ps1` ([test/r4k/README.md](../test/r4k/README.md)). |
| `build/r10ktest.exe` | The same runner and core as an R10000 (`-dTEST_R10K`; [r10k.md](r10k.md) "Tests"). |
| `build/b2r_aot.exe`, `build/getest_aot.exe` | With `-Aot`: the profiling builds. |
| `build/geaot_<NAME>.dll`, `.pdb`, `geaot_<NAME>_ida.py` | With `-AotDll`: the GE code for IDA. |

The emulator assembles a board's own modules with `-dBOARD_<name>`, into `build/emu/<board>/`:
`psboard.asm` for each R3000 board, which is only that board's description, `ip17.asm` and a half of
`irixfix.asm` for the IP17, `ip19.asm`, `io4.asm`, `s1scsi.asm`, `epcnet.asm`, `fcg.asm`,
`sysctlr.asm` and the other half for the Onyx, whose IP25 adds only `ip25.asm`. All else is
assembled once: `node.asm` and `l2.asm`, which the R3000 boards share, and the devices
(`build/emu/`), the CPUs' core (`build/r4k/`), the accurate R3000 core (`build/r3k/`), and the
`gfx/` modules, which are linked into the emulator and, the ones each needs, into `gfxview` and
`getest`.

### Making a release

The download is one zip file with `b2r.exe` and the license.

1. Set the version in [host/version.inc](../host/version.inc), and what [README.md](../README.md)
   says of it. Test, commit, push.
2. `python -I tools/release.py` ([tools/release.py](../tools/release.py)) builds the program from
   what is committed, and makes `build/release/VERSION/b2r-windows-x64-VERSION.zip`. The PDB and the
   map lie beside it: they say which routine the address in a crash report (`exe+OFFSET`) is in. A
   build of the same commit has the same code, so they can be made again.
3. Put it on GitHub as a draft, which only those see who may write to the repository. COMMIT is the
   full number of the commit that it was built from:

   ```
   gh release create vVERSION build/release/VERSION/b2r-windows-x64-VERSION.zip --draft --target COMMIT --title "Back2Reality VERSION" --notes-file TEXT
   ```

4. Try the download, best on another PC, and publish the draft. GitHub then gives that commit the tag
   `vVERSION`, and the README's link leads to the new version.

### What else lies in `build/`

`build/` is git-ignored. `build.ps1` makes `bench`, `emu`, `gfx`, `inproc`, `r3k`, `r4k`, `r10k`,
`repipe`, `rmw` and `tests` in it, with the programs, and `-Clean` removes only those. No build can
make the rest again: the machines' disks and NVRAMs, SGI's files, the recordings that the regression
replays (`re`, `re918`), the CPU cores' test programs (`corpus`), the benchmarks (`spec95`,
`spec2k`), the scripts of past work (`old`). `build/README.txt` has the whole list.

Nothing but `build.ps1` writes to `build/` itself: a script's output belongs in `build/run`
(`drive.py`'s logs and program copies, the tests' working files), which can be emptied whenever
nothing runs, or in the folder of its subject.

## The pipe's check tools: `getest` and `gfxview`

`getest` runs the emulator's RealityEngine pipe (the CP and GE translators, `gfx/`) with no CPU and
no window, and writes what the reference model writes ([tools/re/README.md](../tools/re/README.md)
"Checking the emulator against the model"). Its header,
[gfx/test/getest.asm](../gfx/test/getest.asm), has every format. `build.ps1` links `getest`,
`gfxview` and the reference model's programs a second time, as the DLLs in `build/inproc/` that the
regression calls in its own process ([One process](#one-process)); the `.exe`s are for use by hand.

```
getest -t TRACE OUT.bin [ST.bin]    the whole pipe on an MPG trace: every GEF access, then GE 0's
                                    final state; must equal repipe's golden file.  ST.bin: GE 0's r
                                    and f before each FIFO command, for repipe --states
getest -t TRACE -                   the same records' SHA-256 instead of their file, hashed (bcrypt)
                                    on a thread of its own as they are made: "results N bytes,
                                    SHA-256 HEX" (the regression's; ideas3's records are 8.4 GB)
getest -s TRACE OUT.bin K           one unit per block, no chaining; from FIFO command K on, the
                                    running GE's state before each unit in steps.bin (repipe --steps;
                                    only a one-GE trace lines up)
getest -g VECTORS.bin               the GEF output conversion (gfx/gef.asm) against repipe --gefvec's
                                    stores and expected words
getest -r TRACE OUT.rast [BYTE]     the raster stream through the JIT, stopping at that byte of the
                                    trace (below: "From a trace to a picture, fast")
getest -c TRACE OUT.rast B,B,...    the same with a cut at each byte (ascending): an 0x09 record
                                    where its frame is, the replay stopping at the last (below);
                                    for -r and -c, OUT.rast "-" is standard output (a pipe)
getest GE8prom.u SCRIPT.bin OUT.bin the i860 JIT alone on the textport code (script mode: no script
                                    generator or oracle is in the tree)
```

The Onyx's traces (`-g` on an Onyx) are another format, whose first record is a
read of offset 0 that answers 0xEE180000: `getest` knows them by it, and replays the FIFO words, the
GEs' stores and the display's registers through the RealityEngine2's side of the pipe. `tracescan`
and `repipe` don't read them yet. At the end of a trace that stops inside a command getest says what
the CP waits for.

Environment variables (all of them; `getest.asm`'s header):

| variable | effect |
|---|---|
| `GETEST_NOLOG=1` | `-t` without the GEF accesses' log, as the GEs run live: `OUT.bin` has the marker and the final state alone, which must still match. |
| `GETEST_THREAD=1` | `-t` through the pipe thread (`gfx/pipe.asm` `pipe_start`, the emulator's `-H`); `OUT.bin` must still equal `repipe`'s. |
| `GETEST_PUB=1` | With `GETEST_THREAD`: the stores published to the pipe thread in batches of 1024, as the emulator's run loop has them ([re-threads.md](re-threads.md#the-pipe-thread) "The ring"); `OUT.bin` must still equal `repipe`'s. |
| `GETEST_GW=1` | `-t`, `-r` and `-c` with the GEs on threads of their own (`gfx/gework.asm`, as the emulator runs them); with `GETEST_NOLOG` only. For `-r` and `-c` the merge is drained before every record that isn't a GE's, so the stream is the same byte for byte (dm1's replay through venice JIT: 23.9 s on one thread, 14.9 s so; 2026-12-02). |
| `GETEST_MPGW=1` | Every GE store to the MPG side in `OUT.bin` too. |
| `GETEST_WORDS=1` | Every word the GEF sends the raster in `OUT.bin`, and a marker before each tagged FIFO command ([tools/re/hlewords.py](../tools/re/hlewords.py)). |
| `GETEST_RECS=FILE` | The draw records `vk_draw` would get, into `FILE`, with a marker record before each tagged FIFO command ([tools/re/hlerecs.py](../tools/re/hlerecs.py)). |
| `GETEST_HLE=1` | Venice HLE has the pipe for a `cp.u` / `ge.u` pair it knows, as in the emulator by default (getest's own default stays the JIT, the reference: [re-hle.md](re-hle.md) "Microcode versions"); with `-r` its draw records and texture downloads go into the `.rast`. |
| `GETEST_HLESEQ=FILE` | Every command the HLE decoded, as `repipe --cmdseq` writes them ([tools/re/hleseq.py](../tools/re/hleseq.py), [hlempg.py](../tools/re/hlempg.py)). |
| `GETEST_ONE=1` | With `GETEST_HLE`: the FIFO's stores one by one. Without it `-t` and `-r` hand them over in runs, as the pipe's thread does, and neighbouring primitives share a draw record ([re-hle.md](re-hle.md#primitives-that-follow-each-other)). Also one by one, without being asked: with `GETEST_HLESEQ`, `GETEST_RECS`, `GETEST_WORDS`, `GETEST_MPGF` or `GETEST_TL`, and with `-s`. `GETEST_TWIN`'s primitives never share. |
| `GETEST_FAKEFB=1` | Host reads (`vk_read_fb`, which getest has no GPU for: zeros without it) get made-up pixels that say where they are, so venice HLE's answers to reads can be checked offline ([tools/re/hlereads.py](../tools/re/hlereads.py)). Nothing drawn depends on them. |
| `GETEST_TWIN=N` | `-t` into N RealityEngine pipes at once, 1 or 2, pipe 1's records 5,000 behind pipe 0's. Instead of result records (`GETEST_NOLOG` is implied) each pipe has a line at the end of what it put out, the GEF's words, the GEs' stores to the MPG side and the draw records, counted and hashed: `getest: pipe 0: words N, MPG stores N, draws N, hash HEX`. Every line of every run must be the same, or the two pipes share something that each should have of its own ([re-tests.md](re-tests.md#checking), "pipes twin"). Goes with `GETEST_HLE`, `GETEST_THREAD`, `GETEST_PUB` and `GETEST_GW`; not with `GETEST_SPLICE`. |
| `GETEST_TCOPY=1` | IRIX 6.2's depth copies into texture memory skipped, as the emulator's `-J` ([irix-fixes.md](irix-fixes.md#depth-copies-into-texture-memory)). |
| `GETEST_VOF=FILE` | The video format the trace ran in (SGI's `dg2/vof/*.u`, as `--vof`): the frame buffer's size, for one larger than 1280x1024, and the multisample store's, which venice HLE's multisampled records carry; without it 1280x1024_60's (no store on one RM). An unreadable file, or a format the display doesn't take, is an error. |
| `GETEST_RMTYPE=T` | The RM type the trace ran with, 4 (the default) or 5, as `--rmtype`: texture memory's banks ([re-raster.md](re-raster.md#texture-memory-and-the-rm-type)); another is an error. A trace doesn't record it. |
| `GETEST_RMS=N` | The RM count the trace ran with, 1 (the default), 2 or 4, as `--rms` (read before `GETEST_VOF`); another is an error. [tools/re/rmcount.py](../tools/re/rmcount.py) rewrites a one-RM trace's count-bearing words for two or four, or for a larger screen. |
| `GETEST_SPLICE=BYTE,FILE` | The trace up to BYTE (`tracescan`'s positions), then FILE's records, in a trace's own form ([tools/re/splice.py](../tools/re/splice.py)), in place of the rest: `hleprobe.py`'s probes, without a copy of the trace. FILE's bytes count on from BYTE for `-c`'s cuts, and `-t`'s `OUT.bin` has only what the pipe sent from there on. Not with `GETEST_THREAD`. |
| `GETEST_MPGF=FILE` | `-r`: every GE store to the MPG side into FILE at the end, as `GETEST_MPGW`'s records with `GETEST_WORDS`'s markers: what `-t` can't show of a host read, whose pixels come back only through the raster stage (`regress.py`'s "gt3 JIT reads"). |
| `GETEST_PSTAT=1` | The performance counters (`gfx/pstat.asm`) at `-t`'s end. |
| `GETEST_TL=FILE` | `-t`'s progress as a timeline, for [tools/perf/replay.py](../tools/perf/replay.py). Not with `GETEST_THREAD`. |
| `GETEST_GEDUMP=FILE` | The GE translations still live at exit, for `tools/re/geaot.py image` ([re-ge.md](re-ge.md#speed)). |
| `GETEST_GECOUNT=FILE` | A profiling image's counts (`getest_aot.exe`). |

`gfxview` draws a stream file in the RealityEngine window and shows it
([gfx/gfxview.asm](../gfx/gfxview.asm), [re-renderer.md](re-renderer.md)):

```
gfxview FILE.rast|CAP.rcap|- [-W out.bmp]... [-L lut.bin] [-F fb.bin]... [-X tex.bin] [-q] [-v] [-S]
                             [-T] [-C CAP.rcap [-K RECORD]] [-n RECORDS] [-R bands.bin]
                             [-O window.bmp] [--vof FORMAT.u] [--rms 1|2|4] [--rmtype 4|5]
gfxview FILE.rast FILE1.rast [--layout WORD,...] [--vof FORMAT.u,FORMAT1.u] [--rms N,N1]
                             [--rmtype T,T1] ...
```

`-` reads the stream from standard input, a pipe, as it comes (`getest -c TRACE - ... | gfxview -
...`: the replay and the draw at once, and no file): into a 64 MiB window, longer when a group
needs more, refilled where a file's records would end, so the records go through as a file's do.
A capture can't come through one.

Two streams are two RealityEngine pipes', and three three pipes' (not run yet): pipe 0 draws FILE,
pipe 1 FILE1 and pipe 2 FILE2, in turns of 16,384 records, or all at once with each pipe's Vulkan on
a thread of its own (`GFXVIEW_VT=1`). `--layout` says where the displays are, as the emulator's does
([re-pipes.md](re-pipes.md#the-layout)). `--vof`, `--rms` and `--rmtype` may have a value for each,
and what the other options write for pipe n goes to a file of that name with `_pn` before its
extension. `-C` is for one stream.

| option | what it does |
|---|---|
| `-W FILE` | The displayed image as a BMP. |
| `-L FILE` | The gamma table, `u32[4096]` (`imgcmp.py --lut` checks it). |
| `-F FILE` | The frame buffer, every plane (`fbcmp.py` compares it with the model's). |
| `-F` / `-W` again | Up to 64 of each: the N-th is written at the stream's cut N (`getest -c`'s 0x09 records), and any no cut wrote at the end, so one of each on a stream without cuts is the end's. |
| `-X FILE` | Texture memory, both banks (2^19 `u32`s each, 2^21 with `--rmtype 5`), the words texture copies made read back from the GPU; `rerast --tex` writes the model's. |
| `-q` | Draw without a window (`vk.asm`'s `g_vk_nowin`: what would be presented is only drawn) and exit after that, instead of keeping one open. Every batch run uses it. |
| `-v` | Log the raster stores nothing draws. |
| `-S` | After every read for the CP, fetch the read's pixels through the host-read path and print `snap x0 y0 x1 y1 sum`; `rerast --snaps` prints the same from the model ([re-gef.md](re-gef.md#the-packer-0x20-0x31)). |
| `-T` | At the end, log the GPU's time in each kind of pass and how many there were: "vk: the GPU's time: raster 643601 us in 1208 passes". Every pass ends in a full barrier, so a timestamp after each (`vk.asm` `ts_mark`) times it alone. |
| `-M` | Draw venice HLE's multisampled GL records a fragment a pixel, as a device without `VK_EXT_sample_locations` would (`vk.asm`'s `g_vk_ms1`, `gl_pass`), not in passes of N samples a pixel ([re-hle.md](re-hle.md#multisampling)): what regress.py's "ms two ways" compares them with. |
| `-O FILE` | The first window's picture as it is presented, as a BMP, with or without a window: every display in it, at its place. |
| `-C CAP -K RECORD` | Write a capture from this stream: the state at `RECORD` (0 when not given), then every word to the end ([below](#captures-a-window-of-a-session-redrawn-in-seconds)). |
| `-n N` | Draw only the first `N` records (of a capture: of its words). |
| `--vof FORMAT.u` | Show SGI's video format `FORMAT.u` (`dg2/vof/*.u`) instead of 1280x1024_60, as the emulator's `--vof`: the window and `-W`'s BMP are its active area, the cursor at its offsets ([re-display.md](re-display.md#video-formats-vof)). A file that can't be read, or a format the display doesn't take, ends gfxview with a note and exit code 1. `rerast` takes `--vof FORMAT.u` as well. |
| `--rms N` | The stream's RM count, 1 (the default), 2 or 4, as the emulator's `--rms`: a fill's block 80 N pixels, the format's pixel size and so the multisample store ([re-raster.md](re-raster.md#tiles-pixel-sizes-and-the-rm-count)). `rerast` takes `--rms N` as well. |
| `--rmtype T` | The stream's RM type, 4 (the default) or 5, as the emulator's `--rmtype`: texture memory's banks, 2^19 or 2^21 words each ([re-raster.md](re-raster.md#texture-memory-and-the-rm-type)). `rerast` takes `--rmtype T` as well. A stream doesn't record it. |
| `-R FILE` | After drawing, colour buffer 0, colour buffer 1 and the depth, the whole screen of each, through `vk_read_fb` (sources 0, 1 and 3: the host-read path venice HLE's reads take), one after another, each its rows bottom first, four `u16` a pixel (1024 rows of 1280 pixels, or a larger format's): compare them with `-F`'s dump. |

The records it takes, 8 bytes each: a GE output store (address and value, `repipe --rast`; the
address's bits 31:28 the GE), `0x0D` a Triangle Bus word in one record (`getest -r`), `0x0E` a word
in two (`gef2rast.py`), `0x0F` a CPU VC write, venice HLE's `0x0C` draw records, `0x0B` texture
downloads and `0x0A` depth copies, and `getest -c`'s `0x09` cuts.

## Driving the emulator: `tools/drive.py`

An expect-style driver for the emulator's console and its RealityEngine window
([tools/drive.py](../tools/drive.py)). It runs the emulator from a copy, `build/run/<exe>_TAG.exe`,
with its `.pdb` beside it for `tools/livestate.py`, so a rebuild can relink the original during a
session.

```
python tools/drive.py SCRIPT [--exe build/b2r.exe] [--timeout S] [--tag TAG]
                             [--set NAME=VALUE] [--control FILE] [-- emulator args...]
```

Script steps, one per line:

| step | what it does |
|---|---|
| `expect TEXT` | Wait until TEXT appears on the console (after the last match). |
| `fail TEXT` | From here on, TEXT on the console ends the run at once as a failure: an `expect` waiting for something that can't come now (a guest that powered off early shows the PROM's "System Maintenance Menu"). `fail` alone forgets them. |
| `send TEXT` / `sendline TEXT` | Type TEXT on the console (`\r`, `\n`, `\e`, `\xNN` expanded), a character every 20 ms; `sendline` adds a carriage return. |
| `sleep SECONDS` | Wait. |
| `stamp NAME` | Append "host time NAME" to `build/run/drive_stamps_TAG.txt`. |
| `stop [SECONDS]` | Close the console input and wait (default 60 s) for the emulator to exit; with the emulator's `-e` that ends the run cleanly, writing `-W`'s screen. The script ends there. |
| `mouse X Y [LMR]` | (`-G`) Move the guest's mouse to pixel X, Y of IRIX's screen, whatever size the window shows it in, with the named buttons held, none for all up ([input.md](input.md)). With the pipes' displays side by side in it, pipe 1's are the pixels from X = 1280 on and pipe 2's from 2560 (displays of 1280 x 1024). |
| `click X Y` | `mouse X Y`, `mouse X Y L`, half a second, `mouse X Y`. |
| `window N` | (`--pipes 2` or `3` with a window each: `--layout docked` or `apart`) The steps after it go to pipe N's window, 0 (as at first), 1 or 2. |
| `type TEXT` | (`-G`) Type TEXT on the guest's keyboard (shifted characters press Shift), a key down and up each. |
| `key NAME...` | (`-G`) Press keys together by Windows virtual-key name or number (Escape, F1, Return, 0x41...): all down, 0.1 s, all up in reverse. |
| `shot N` | (`-G -W FILE`) Write the screen now as FILE with `_NNN` before the extension (pipe 1's, with two: `_NNN_p1`). |
| `state N` | (`-G -K PREFIX`) Write the RealityEngine's state now as `PREFIX_NNN.rcap`: the frame buffer, every plane, and what draws it ([below](#captures-a-window-of-a-session-redrawn-in-seconds)). |
| `capture N` | (`-G -K PREFIX`) Open `PREFIX_NNN.rcap`: the state now, then every word drawn, until `capture stop` or the end of the run. |
| `capture stop` | Close the capture. |
| `insert C,ID PATH` | (`-R C,ID`) Put PATH, a CD image or a folder, in the CD-ROM drive; what is in it goes out first. With or without `-G` ([files.md](files.md#cds)). |
| `eject C,ID [anyway]` | Take out what is in the drive. IRIX keeps a mounted CD locked in; `anyway` takes it out all the same. |
| `put [over\|both] USER:DIR PATH...` | Copy Windows files and folders into IRIX's folder DIR as USER, over B2R's own link: the disk has to be set up for it once ([files.md](files.md#setting-a-disk-up)). No USER: whoever is logged in on the screen; no DIR: their Desktop. What is there already: `over` replaces it, `both` keeps it and calls the new one `~1`; neither: nothing is copied. A path with spaces goes in `"..."`. With or without `-G`. |
| `get [over\|both] USER:DIR NAME... PATH` | Copy files, folders and patterns (`*.c`) of IRIX's folder DIR (none: USER's home) into the Windows folder PATH. |
| `drop [X Y] PATH...` | (`-G`) What dropping them on the window does, at X, Y: the message Windows sends for it, whose pixels are the window's own, and `mouse`'s only while it shows IRIX's screen 1:1. They go to what is there in IRIX, or else to the user's Desktop ([files.md](files.md#drops)); without X Y always to that. Waits for the log's line about it. |
| `out FOLDER` | (`-G`) Copy the files that are dragged in IRIX at the moment (`mouse X Y L` on an icon, and on from there) into the Windows folder FOLDER, as if they had been dragged out of the window, but without Windows' part of it ([files.md](files.md#drags-out)). It ends IRIX's drag, not the button: `mouse X Y` comes after it. |
| `share PATH [ro]` | Let IRIX use PATH, a Windows folder, as `/host/NAME`; the log says the name. `ro`: IRIX can only read it. The disk has to be set up for it once ([files.md](files.md#shared-folders)). With or without `-G`. |
| `unshare NAME` | Not any more. |
| `size WxH[,WxH...]` | (`-G`) IRIX's desktop gets this size when its X server next starts: a size a pipe, or one for all of them ([window.md](window.md)). It fails if the raster managers can't show it. |
| `xrestart` | (`-G`) IRIX's X server starts again, by SGI's own keys, as the window's menu "Desktop size" has it: whoever is logged in on the screen isn't any more, and some seconds later the login screen is there, in the size that `size` said. |
| `try insert ...`, and before `eject`, `put`, `get`, `drop`, `out`, `share`, `unshare`, `size` | The same, but a failure is only reported; without `try` it ends the run as a failed `expect` does. |
| `# ...` | A comment. |

`--set NAME=VALUE` replaces `@NAME@` in the script. `--tag TAG` names what the run leaves in
`build/run`: the transcript `drive_console_TAG.txt`, the emulator's log (its stderr)
`drive_log_TAG.txt`, the stamps file and the exe's copy, so runs can go in parallel; without a tag
they are `drive_console.txt`, `drive_log.txt`, `drive_stamps.txt` and `<exe>.exe`. That folder can
be emptied whenever no run is going. The transcript also goes to stdout as it arrives. `--timeout`
is per `expect`, default 600 s. The exit code is 0 when every `expect` matched, 1 on a timeout, a
`fail`, or an emulator that ended while an `expect` waited: the transcript then has its exit code
and, if it failed, its log's last line.

`--control FILE` keeps the emulator running after the script and takes more steps from lines
appended to FILE after launch (lines appended while the script still runs wait their turn; "quit"
ends the run; a timed-out `expect` is reported and the run goes on). Lines appended to `FILE.now`
act at once, even while a step waits: `send` and `sendline` type now, `skip` ends the `expect` in
progress as if it had matched, `quit` ends the run, `stop` closes the emulator's input (with `-e` it
stops and writes its reports), `shot`, `state` and `capture` post their message, `insert` and
`eject` change the CD-ROM drive's disc, `put`, `get`, `drop` and `out` copy files, `share` and
`unshare` say what IRIX sees of Windows' folders, and `size` sets the size of its desktop. When the
emulator's arguments include `-e`, `drive.py` closes the input after the script and waits up to
120 s for the emulator to exit through its exit path (the NVRAM).

The window steps post messages to the window (class `b2r_re`) marked as scripted (mouse `wParam` bit
0x1000, keys `lParam` bit 25). The window takes them without capturing the host's input, and refuses
to capture once one has arrived, so a person's pointer can't disturb a scripted run
([input.md](input.md)); the step `give` ends that, before a person takes the session over. The
guest's serial mouse sends a button change only once the cursor has arrived at its event's position
(`sys/mouse.asm`), so give the pointer time to arrive before a press that must land somewhere.

An `expect` matches the echoed command line too: write markers so the echo can't contain them
(`echo z''q1` prints `zq1`, while its echo shows `z''q1`).

Drive scripts kept in the tree (most session scripts live in `build/`, not in git, such as
`build/old/p4/demos_run*.txt`, [re/demos.md](re/demos.md)):

| script | what it does |
|---|---|
| [tools/ide_all.txt](../tools/ide_all.txt) | Boots the IRIX 5.3 Diagnostics CD's `ide.IP5` through its sash (`-R 0,4,imgs/812-0121-007_DIAGNOSTICS_5.3.efs`) and runs every test (`a`). |
| [tools/ide_group.txt](../tools/ide_group.txt) | The same, one test group: `--set GROUP=NAME`. |
| [tools/irixsw/inventory.drive](../tools/irixsw/inventory.drive) | Boots IRIX, logs in as root and writes `versions -n`, `versions`, `hinv`, `uname -a` and `/var/inst` to a transfer disk at SCSI 0,2 ([below](#disks-and-files)). |
| [tools/spec95/spec_run.drive](../tools/spec95/spec_run.drive) | Boots the Crimson's SPEC system disk, logs in as root, runs `runall.sh` with `@SIZE@` and `@BENCH@`, shuts down. |
| [tools/spec95/spec_auto.drive](../tools/spec95/spec_auto.drive), [spec_keep.drive](../tools/spec95/spec_keep.drive) | `specrun.sh`'s: nothing typed ([below](#spec-cpu95-on-the-crimson-toolsspec95)). |
| `tools/perf/*.txt` | The live loads of the performance harness ([below](#the-live-performance-harness-toolsperf)). |

## Disks and files

| tool | what it does |
|---|---|
| [tools/mouselog.py](../tools/mouselog.py) | Reads a `b2r --mouse-log FILE` timeline and accounts for the mouse frame by frame while the guest's cursor is hidden: the raw motion in, what landed in IRIX's pointer, the guest's warps to the centre (SGIQuake's reads), how long after a frame's start the X server made them, and frames with motion coming in but no read. `--csv OUT` writes the frames; `--rows N` prints the first moving ones. [input.md](input.md) "Relative mode" has what it found. |
| [tools/xferdisk.py](../tools/xferdisk.py) | Builds a SCSI disk image for moving host files into IRIX without a network (for an IRIX that runs, [files.md](files.md#copies)): an SGI volume header, partition 6 a raw tar stream of the items, partition 7 left empty for a filesystem (`--free-mb N`, default 2048). Items are `DEST=FILE`, `DEST=DIR` or `DEST/=ARCHIVE` (a tar's members, such as a `.tardist`'s). In IRIX (attached as `-D 0,2,OUT.img`): `tar xf /dev/rdsk/dks0d2s6`. `--extract IMAGE DIR [PARTITION]` brings back a tar IRIX wrote to a partition (default 7: `tar cf /dev/rdsk/dks0d2s7 ...`); `--header-only` rewrites just the volume header of an image built from the same items. For files going into a running IRIX, a folder in the CD-ROM drive is simpler ([files.md](files.md#cds)). |
| [tools/sgilabel.py](../tools/sgilabel.py) | `IMAGE [--vh-mb N] [--swap-mb N] [--root xfs or efs]`: writes an SGI disk label into block 0 of a blank disk image (one whose block 0 isn't blank only with `--force yes`: it never prints a label) with fx's "root drive" layout (8 the volume header, 1 swap, 0 the root filesystem, 10 the whole volume) and 7 for the whole disk as one filesystem, which IRIX's `Add_disk` uses; the miniroot then makes the filesystem and inst puts sash in the volume header. With an EFS root the label tells of 8 GB at most: that is where EFS ends. A disk that B2R's interface makes has the same label already ([interface.md](interface.md)). It stands in for fx: the IRIX 6.2 CDs' `fx.IP17` doesn't start when sash loads it ([ip17.md](ip17.md)). |
| [tools/efs.py](../tools/efs.py) | Lists and copies files out of an EFS filesystem in a volume-header disk or CD image: `IMAGE ls [PATH]`, `IMAGE get PATH OUT`, `--part N` (default: the first EFS or SYSV partition). |
| [tools/xfs.py](../tools/xfs.py) | The same for IRIX's XFS with version 1 directories (IRIX 6.2's disks), read-only: `info`, `ls [PATH]`, `cat PATH`, `get PATH OUT`, `--part N` (default: the first XFS partition). Linux can't read these (it never had version 1 directories); the layout is IRIX 6.5.5's. A disk IRIX hasn't synced since the files were written shows them as they were on disk then: end such runs through IRIX's own shutdown (`tools/spec95/specrun.sh` with `KEEP=1`). |
| [tools/fsput.py](../tools/fsput.py) | `IMAGE PATH FILE`: replaces the content of a file that an EFS or XFS disk image already has, in place and with nothing booted; `IMAGE PATH --info` shows it instead. PATH keeps its size (FILE's bytes, then zeros), so nothing is allocated and nothing moves: only PATH's own blocks and the two times in its inode are written, and then read back. It refuses, before a byte is written, an image that another program has open (the emulator keeps its disks open while it runs), a FILE larger than PATH, and a filesystem with changes to PATH still to be made (EFS's dirty word, the part of XFS's log that the next mount runs again). Checked on copies of four disks, IRIX 5.3's EFS and the XFS of 6.2 and 6.5.22: IRIX's `fsck` or `xfs_repair -n` found nothing afterwards and IRIX read the same bytes; on two of them, compared whole, nothing outside PATH's blocks and inode had changed. |
| [tools/re/idbx.py](../tools/re/idbx.py) | `DISTDIR PRODUCT OUTDIR REGEX`: extracts the files of an IRIX inst image (`product.idb` + `product.sw`) whose idb line matches REGEX, unpacking compress(1) streams itself. |
| [tools/ecoffsym.py](../tools/ecoffsym.py) | The external symbols of a MIPS ECOFF executable (an IRIX kernel, sash, ide): all of them by address (`FILE`), the symbol and offset of addresses (`FILE ADDR...`), or a symbol's address (`FILE =NAME`). |
| [tools/pdbsyms.py](../tools/pdbsyms.py) | `PDB [NAME...]`: the symbols of a `build/*.pdb` in pure Python, every label NASM writes, a module's local ones too (look them up as `module:name`, such as `vk:kb_down`), but not a pipe's state, whose names are in the object files' `.psym` sections ([gfx/pipe.inc](../gfx/pipe.inc)); what `livestate.py` reads. |
| [tools/irixsw/cdfile.py](../tools/irixsw/cdfile.py) | Takes one file out of the packages on an IRIX CD, checked against the package's own size and sum: `IMAGE PATH [OUT] [--mach TEXT]`. For what a machine needs before it has an IRIX: the RealityEngine's PROM files ([guide.md](guide.md#the-prom-files)) |
| [tools/irixsw/irixsw.py](../tools/irixsw/irixsw.py) | Catalogues a collection of IRIX software (directories, CD images, archives, nested) in SQLite (`build/irixsw.db` by default) and answers from inst's own rules: which compilers will install on a system, which patches it needs, which product ships a file; `runcheck` asks the binaries whether they'll run there; `fetch` copies the chosen products into one distribution directory. Commands: `scan`, `list`, `show`, `which`, `hwvars`, `compilers`, `patches`, `runcheck`, `report`, `fetch`, `parse`. A target is `versions -n` output (`--versions`), plus `--hinv` / `--hw` and `--assume`. Checked plans are in [tools/irixsw/plans/](../tools/irixsw/plans/). [irix-software.md](irix-software.md) |
| `tools/irixsw/` modules | [media.py](../tools/irixsw/media.py) walks directories, CD images (EFS, ISO 9660, raw and Nero) and archives (tar, zip, rar, 7z) nested to any depth; [pd.py](../tools/irixsw/pd.py) reads inst product description files (the format worked out from 612 files; nothing from SGI documentation); [elfcheck.py](../tools/irixsw/elfcheck.py) is `runcheck`'s: the binaries' needed DSOs, interface versions and symbols against the target's; [check_pd.py](../tools/irixsw/check_pd.py) is pd.py's regression check (every description under a path must parse to its last byte). |
| [tools/irixsw/inventory.drive](../tools/irixsw/inventory.drive) | The `drive.py` script that writes a system's `versions -n`, `hinv` and `/var/inst` to a transfer disk for `irixsw.py` (`xferdisk.py --extract` brings them back). Boot a copy of the disk: IRIX writes to it. |
| [tools/gltest/](../tools/gltest/) | The RealityEngine test programs ([re-tests.md](re-tests.md)): GLperf's scripts, `ogl.c`, `igl.c`, `texmem.c` and `pbuf.c`; `brun.sh TAG` builds them in IRIX 6.2 without graphics as MIPS I programs for both machines, `libcheck.py` checks they start on IRIX 5.3, `mkrun.sh` makes the run disk, `lrun.sh 480\|crimson TAG jit\|hle` runs them live (`live53.txt`, `live62.txt`, `run.sh`), and `check.py` compares venice HLE with venice JIT on a recorded trace or two runs' outputs. |
| [tools/quake/](../tools/quake/) | SGIQuake on the Crimson ([irix-software.md](irix-software.md#sgiquake-on-the-crimson)): `mkdisk.sh` builds its transfer disk, `alstub.c` is the stand-in `libaudio.so` built in IRIX, `runq` starts a build, and `qrun.sh TAG SCRIPT [vvl]` runs a drive script (`sw.txt`, `gl.txt`, `timedemo.txt`, `trace.txt`) on a copy-on-write boot of IRIX 6.2's master disk. |

## Profiling and measurement

[tuning.md](tuning.md) says how to measure, and [perf-ledger.md](perf-ledger.md) keeps the
measurement series.

### Host profilers

| tool | what it does |
|---|---|
| [scripts/uprof.ps1](../scripts/uprof.ps1) | `-Name NAME [-Proc b2r] [-Config tbp] [-Seconds 90] [-Top 30]`: attaches AMD uProf (`AMDuProfCLI`) to the first process whose name starts with `-Proc`, collects `-Config` (`tbp`, `assess`, `ibs`, ...) for `-Seconds`, and writes `build/run/uprof/NAME/detail.csv` (the 1000 hottest functions) and the folded summary `summary.txt` (`uprof_lines.py`); `-ReportOnly` reports a session again. uProf 5.3's report generator asserts on `r3k/r3k.asm` and leaves its functions out, so the files in `-Hide` are renamed while the report runs. |
| [tools/uprof_lines.py](../tools/uprof_lines.py) | `REPORT.csv [--top N] [--events] [--src DIR]`: folds a uProf `--detail --disasm` CSV into source lines and regions, a region being the label above (the run loop's stages and handlers are macro-expanded code behind NASM local labels, which aren't symbols). The labels are read from the sources as they are; `--src DIR` reads the repository's files from DIR instead, for a report of an older build (`git archive COMMIT gfx sys`, extracted there). |
| [tools/ibs_lines.py](../tools/ibs_lines.py) | `REPORT.csv [--top N] [--lines N]`: the same for IBS op sampling, which has no skid: the share of ops, branches and mispredicts, L1D misses and their latency, tag-to-retire cycles. |
| [tools/r4kprof.py](../tools/r4kprof.py) | `PROFILE --exe EXE [options]`: reads a run's `-z FILE` profile, of any board ([host/r4kprof.asm](../host/r4kprof.asm): a thread samples the CPU thread's rip, r13 and r15 at a nominal 4 kHz; the R4000 JIT logs every block it makes). Each sample also has the host's TSC, so `--window` is by time and samples line up with `-L`'s timeline, and the guest's EntryHi, whose ASID tells the guest's processes apart. It names what uProf can't: a sample in the JIT's memory becomes its block and guest instruction (one in the blocks' cold part, stubs and slow ways, is "JIT (unlogged)"), one in the executable its symbol and source line (DbgHelp, the run's `.pdb`). It lists the hottest blocks, guest pcs, interpreted operations and the instructions blocks left to the interpreter; a block's entry (`t_enter`, the guards) and end (its `t_end_*` or `t_stub`, from the block log) are counted apart from its instructions, the ends by kind (chained, GO, a call's, a return's RET; a jump's GO by J / JAL / JR / JALR). With a host thread per CPU each CPU's samples carry its number: `--who` lists the CPUs' processes, `--cpu` and `--asid` pick one. Time inside Windows is listed by the routine of B2R's that called it ("in Windows, called from": the sampler looks through the stopped thread's stack for the first address in the executable). Options below. |

`r4kprof.py`'s options: `--exe` the run's copy (`build/run/b2r_TAG.exe`; its `.pdb` beside it is
used under the name the executable records, so a later build doesn't hide the symbols); `--top N`
(30); `--marks build/spec95/TAG.txt` first splits the run by benchmark (the `specwatch` markers; the
sampler runs slower than its nominal 4 kHz, so the spacing is the run's length over its samples),
and `--bench NAME` gives the reports for one benchmark; `--window FROM TO` a stretch of seconds;
`--now FROM TO` a stretch of guest cycles (the first block samples at each edge: elsewhere r15 isn't
the cycle count; `report62.py -t` prints a window's); `--gsyms FILE...` names guest pcs by function
(files of "ADDR NAME" lines, such as the SPEC disk's `/unix` symbols); `--block PC` prints each
instruction's operation and the entry's and end's samples. A run with `-z NAME.jit`
stores the JIT's memory behind the samples (some 280 MB: delete it afterwards), and `--code N`
prints the N hottest regions or blocks of it: the host's instructions with their samples
(disassembled by NASM's `ndisasm`), the guest instruction each belongs to, and the stubs that had
samples (`--stubs`: all of them); `--pc HEX` picks those with a block at that guest pc.

### Several CPUs: `tools/cputest/`

Programs that run inside IRIX ([tools/cputest/README.md](../tools/cputest/README.md) has their tests
and how to build them): `wake.c` and `wake.pl` measure what it costs when one process waits for
another, `par.c` how fast several compute side by side, and `reuse.c` what stores cost on memory
that held programs; `edge.c` counts bytes lost between two CPUs' stores, and `code.c` calls that ran
code another CPU had replaced. The threads' figures come from them ([cpu-threads.md](cpu-threads.md)
"Measured", [ip19.md](ip19.md) "Threads", [perf-ledger.md](perf-ledger.md) section 28). `fpe.c` with
[fpecmp.py](../tools/cputest/fpecmp.py) asks what IRIX's kernel answers where the FPU gives up.

### SPEC CPU95 on the Crimson: `tools/spec95/`

The R4000 JIT's measured load ([r4k.md](r4k.md) "SPEC CPU95 as the load"): SPEC CPU95 built with
MIPSpro 7.3 on IRIX 6.2, run with no console input so the guest's work is the same from run to run.
SPEC CPU2000 (next section) is the usual load now.

| tool | what it does |
|---|---|
| [tools/specwatch.py](../tools/specwatch.py) | `CONSOLE OUT [--from-end] [--timeout S] [--proc NAME]`: follows a `drive.py` console transcript and stamps the guest's benchmark markers (`SPECBEG` / `SPECEND` / `SPECALL`, from `runall.sh`) with host time, polling every 50 ms: the emulator's speed on SPEC CPU95, benchmark by benchmark. `--proc NAME` adds the emulator process's own CPU cycles per benchmark (`QueryProcessCycleTime`), which don't count time it waited for a core. |
| [specrun.sh](../tools/spec95/specrun.sh) | `specrun.sh EXE TAG SIZE "BENCH..." [ARGS]`: one measured SPEC CPU95 run with no console input: the base disks copy-on-write (`b2r -o`; the system disk `build/ip17/spec_sys_base2.img`, `SPEC_SYS=` to change it), the guest's clock from a fixed moment (`b2r -h`; `SPEC_CLOCK=YYYYMMDDhhmm`, default `199911171800` UTC (its year taken as 1999, as every start's is)), an autorun transfer disk at SCSI 0,2, `spec_auto.drive`, and `specwatch.py` into `build/spec95/TAG.txt`. `SPEC_AFFINITY=HEX` holds the emulator to those logical processors (`tools/perf/affinity.ps1`; `55550000`: one thread of each core of the 32 MB CCD, the faster one for this load). `KEEP=1` runs on copies of the disks, lets the guest shut itself down and keeps them for `tools/xfs.py` (`spec_keep.drive`). A benchmark named twice runs twice. |
| [abrun.sh](../tools/spec95/abrun.sh) | `abrun.sh ROUNDS TAG=EXE [TAG=EXE ...]`: an interleaved A/B of emulator builds on the SPEC load. Each round boots each build twice through `specrun.sh` (the T list at test size, the R list at train size), pinned (`SPEC_AFFINITY`, default 55550000), the builds in turn; then each build's runs are joined into `build/spec95/TAG_.all.txt` and compared by `specab.py --min`, after the guest's work per run and any benchmark that didn't validate. Use fresh TAGs: older files with the same TAG would be joined in. |
| [specab.py](../tools/spec95/specab.py) | `[--cyc] [--min] A.txt B.txt ...`: compares `specwatch` files: seconds per benchmark side by side, speedups over the first, their geometric mean. `--cyc` compares the emulator's cycles instead; `--min` takes each benchmark's fastest run in a file (the host's other work only ever slows a run: Ty's own use of the machine moved single runs by up to 2x, 2026-11-15). |
| [runall.sh](../tools/spec95/runall.sh) | In the guest: each benchmark through `runspec` (validate), between the markers. |
| [S99specauto](../tools/spec95/S99specauto) | In `/etc/rc2.d` on the SPEC system disk: when a transfer disk at SCSI 0,2 carries a file `autorun` ("SIZE BENCH..."), runs `runall.sh` with it and powers off. |
| [irix62.cfg](../tools/spec95/irix62.cfg) | The SPEC CPU95 configuration: MIPSpro 7.3, `-n32 -mips3 -O2`, base, validate. A guest load for profiling the R4000 JIT, not a reportable result. |
| [spec_auto.drive](../tools/spec95/spec_auto.drive), [spec_keep.drive](../tools/spec95/spec_keep.drive), [spec_run.drive](../tools/spec95/spec_run.drive) | The drive scripts: `specrun.sh`'s (nothing typed; `spec_keep` waits for the guest's own power-off, so the disks are written back) and an interactive run that logs in and types the command. |

### SPEC CPU2000 on every machine: `tools/spec2000/`

The load of the JIT's second tier ([r4k.md](r4k.md) "SPEC CPU2000 as the load"): SPEC CPU2000 1.3
built in the guest, then run without SPEC's own tools from a transfer disk. The suite is licensed:
what is made from it stays in `build/spec2k/`, outside the repository ([r4k.md](r4k.md) "Making
them" has the steps).

| tool | what it does |
|---|---|
| [run.sh](../tools/spec2000/run.sh) | `run.sh TAG MACHINE CPUS WORKERS SIZE REPS "BENCH..."\|all [emulator options]`: one run without a window: the machine (25 and 19 the Onyx with R10000s and with R4400s, 17 the Crimson, 15 the 4D/480) boots copy-on-write, unpacks the kit and runs the programs, WORKERS at once. Guest seconds and checksums go to `build/spec2k/runs/TAG.res`; with `MARKS=1` the host's time at each program's start too. |
| [all.sh](../tools/spec2000/all.sh) | `all.sh PREFIX [emulator options]`: all programs with their test inputs on the four machines at once, a minute; with `--regions check`, some three, every region is done again by the interpreter and compared. |
| [res.py](../tools/spec2000/res.py) | `res.py TAGA TAGB [user]`: two runs side by side, and the outputs that differ. |
| [mktree.py](../tools/spec2000/mktree.py), [b2r.cfg](../tools/spec2000/b2r.cfg), [mkkit.py](../tools/spec2000/mkkit.py), [krun.sh](../tools/spec2000/krun.sh) | Making the programs in the guest, the kits from the guest's disk, and the script that runs one there. |

### The live performance harness: `tools/perf/`

Live runs of fixed loads, measured from the emulator's counters and timeline and the host threads'
CPU time; the series is in [perf-ledger.md](perf-ledger.md) ; [tuning.md](tuning.md#what-to-measure)
says what to measure.

| tool | what it does |
|---|---|
| [run.sh](../tools/perf/run.sh) | `sh tools/perf/run.sh TAG ARGS...`: one live run of a fixed load (`PERF_SCRIPT`, default `load3d.txt`) on fresh copies of the RealityEngine disks (`build/jitdisks/perfab/`) with the emulator arguments ARGS, then `report.py`'s account. Always passed: `-e -q -N -P 1000`, the NVRAM, the two disks and `-G build/re918/GE8prom.u` (venice HLE draws; `--jit` for the JIT); and, unless `PERF_TL=0`, the timeline `-L build/perf/tl_TAG.bin`. It starts `thr_sample.ps1` beside the run and writes `build/perf/run_TAG.txt` (when, the commit, the build id, the disks, the arguments) and `build/perf/out_TAG.txt` (drive.py's output). Environment: `PERF_SCRIPT`; `PERF_DISKS` (`p0`, the default: `build/re/*_full_p0.img`, the RealityEngine disks with SGI's files as inst left them; or a directory with `root.img` and `usr.img`); `PERF_VVL=1` (the Khronos validation layer with BREAK: `build/perf/vvl_TAG.log`, empty means no errors); `PERF_TIMEOUT` (1200 s); `PERF_EXE` (default `build/b2r.exe`); `PERF_SYSTEM` (the machine's options, default `--system 4D/480 --mem 256`, none for an executable named `insane_ip*`, a build of one machine); `PERF_TL=0` (no timeline); `PERF_AFFINITY HEX` and `PERF_AFFINITY_AGAIN S` (`affinity.ps1`). |
| [run62.sh](../tools/perf/run62.sh) | `sh tools/perf/run62.sh TAG EXE [ARGS]`: the Crimson's harness ([ip17.md](ip17.md) "Speed on the desktop"). It boots IRIX 6.2's master disk (`imgs/irix62_ip17.img`) copy-on-write (`-G build/re/GE8prom.u -2`, the default threads, the process held to 0x55550000), with `-N`, `-P 150` and `-W build/perf/TAG.bmp`, and runs [load62.txt](../tools/perf/load62.txt). That configuration draws with the venice HLE; `--jit` (in ARGS) measures the JIT. Environment: `PERF_SCRIPT`, `PERF_VVL=1`, `PERF_TIMEOUT` (1500 s), `PERF_AFFINITY` (default 55550000; `none` leaves the process unplaced), `PERF_SYSTEM` (default `--system IP17`, none for an executable named `insane_ip17*`). |
| [report.py](../tools/perf/report.py) | `TAG`: what a `run.sh` run of `load3d.txt` measured: the run's record, the stamps, SolidView's frame rate, the emulator's exit statistics, each thread's share of a core in the steady window, the GPU's use, each guest CPU's instructions per host second, the validation log. |
| [report62.py](../tools/perf/report62.py) | `TAG... [-t] [-g NAME=TAG,TAG ...]`: a line a window of `load62.txt`: swaps, presents asked for and presents made a second, the run loop's shares (core, ticks, host, the CPU thread's wait), the pipe thread's, milliseconds a swap, and the threads by role (CPU, pipe, the eight GE workers, Vulkan); `-t` adds the CPU side's traffic a swap and the window's guest cycles for `r4kprof.py --now`; `-g` compares the best of each group. |
| [replay.py](../tools/perf/replay.py) | `TRACE [--rec TAG] [--runs N] [--exe GETEST] [--dump]`: the offline benchmark: the trace through `getest -t` with nothing logged, N times (3), each run's seconds and the counters; `--rec TAG` gives the pipe's offline milliseconds per guest swap over the recording run's steady part; `--dump` prints the steps for a profiling image matched to the trace. |
| [timeline.py](../tools/perf/timeline.py) | `FILE [START END]`: what the pipe's timeline (`b2r -L`, `gfx/pstat.asm`) says about frames: each display ID's swaps and their spread, how long a swap's FIFO store waited in the queue (with `-H`), swap to present, the retraces' rate. The timeline has the presents made too (those `vkQueuePresentKHR` took): swap to present uses them, and it prints the presents asked for and made a second and how many guest frames a present made carried. |
| [pace.py](../tools/perf/pace.py) | `FILE START END`: how evenly a GL program's 60 Hz frames reach the screen, and how many refreshes each would stay on screen on a 60, 144 or 240 Hz monitor (from the presents made) ([re-renderer.md](re-renderer.md) "Pacing" has the measurements). |
| [thr_sample.ps1](../tools/perf/thr_sample.ps1) | `-Name PROCESS -Out FILE`: every 5 s, each thread's CPU time and the GPU's use, until the emulator exits; read-only. Each thread's cycle count (`QueryThreadCycleTime`, over the counter's rate, measured as it starts) and, beside it, Windows' thread times (`TotalProcessorTime`). Those are charged a clock tick at a time, and with the waker they come out from a tenth to twice the real work for whole windows on the Crimson ([ip17.md](ip17.md)). `report.py` and `report62.py` use the cycle counts when a run has them and print Windows' total beside them. |
| [affinity.ps1](../tools/perf/affinity.ps1) | `-Name PROCESS -Mask HEX [-Again S]`: once the process runs, holds it to those logical processors; `-Again` sets it once more S seconds later (`-M` sets its own when its threads start). The Onyx's threads leave the process alone once its affinity was set from outside. On this host, logical processors 2n and 2n+1 are one core's two threads, and 0-15 are the CCD with the 96 MB L3. |
| [build_id.py](../tools/perf/build_id.py) | `EXE... [-s]`: the build id of each executable: the first 8 bytes of SHA3-256 over its `.text`, `.fjt`, `.fjd`, `.gjt` and `.cjt` sections, which hold its code and the translators' templates. The rest of the file changes at every link even when nothing in it did. `-s` a short hash of every section. `run.sh` records the id, so a ledger line says which code ran. |
| [ledger_rows.py](../tools/perf/ledger_rows.py) | `TAG...`: one [perf-ledger.md](perf-ledger.md) table row per `run.sh` run, from `report.py`'s output. |
| [gef_scan.py](../tools/perf/gef_scan.py) | `OUT.bin`: the GE MPG-side stores in a `getest -t` result by register, the GEF messages by code, PRINTF's text. |

The loads, `drive.py` scripts that log in through IRIX's own xdm and stamp the stretches the
reports measure:

| load | what it runs |
|---|---|
| [load3d.txt](../tools/perf/load3d.txt) | A 4D/480 (8 CPUs, 256 MiB, 1 RM) through xdm's login, the saved session cut down to xterm, ToolChest and Background, then ideas, atlantis and SolidView's engine model at once; stamps `steady` and `steady_end` 120 s apart. |
| [soak3d.txt](../tools/perf/soak3d.txt) | `load3d.txt` with a 25-minute steady part (a soak, 2026-11-10). |
| [trace3d.txt](../tools/perf/trace3d.txt) | `load3d.txt`'s boot, login and programs for 40 s, then a stop with no shutdown: the run (with `-g`) that records the offline benchmark's trace. |
| [idle.txt](../tools/perf/idle.txt), [ideas.txt](../tools/perf/ideas.txt), [fill.txt](../tools/perf/fill.txt), [atlantis.txt](../tools/perf/atlantis.txt), [solidview.txt](../tools/perf/solidview.txt) | The baselines: the idle desktop; ideas alone in its 640x512 window; ideas alone in a 1280x1024 window (four times the pixels); atlantis alone; SolidView alone. The same boot, login and stamps as `load3d.txt`. |
| [cursor.txt](../tools/perf/cursor.txt) | `ideas.txt`, then the cursor moved around the screen for about 40 s (`sys/irixcur.asm`'s counts at the end of the log). |
| [load62.txt](../tools/perf/load62.txt) | The Crimson (`run62.sh`): after xdm's login, a 30 s window each for the idle desktop, electropaint, skyfly, atlantis, ideas_ogl, shad in disco mode, perfly and the three at once (stamps NAME / NAME_end); the guest shuts itself down at the end. |

Decision (Ty, 2026-11-11): no modified SGI files on the disks; the emulator fixes IRIX's own bugs in
memory ([irix-fixes.md](irix-fixes.md)).

## Scripts for long guest sessions

The scripts in [scripts/](../scripts) ([scripts/README.md](../scripts/README.md)):

| script | what it does |
|---|---|
| [scripts/cwait.sh](../scripts/cwait.sh) | `TAG OFFSET REGEX`: waits until a console line after byte OFFSET of `build/run/drive_console_TAG.txt` matches REGEX (or PANIC appears), then prints that part, inst's progress percentages squeezed out. |
| [scripts/instwatch.sh](../scripts/instwatch.sh) | `TAG`: watches an interactive `inst`: answers its Error/Interrupt menu with "continue" through `build/ctl_TAG.txt.now` (so the run's `drive.py` has `--control build/ctl_TAG.txt`), stops at the end or a panic. |
| [scripts/rate_run.sh](../scripts/rate_run.sh) | `TAG EXE N [EMU-ARGS]`: boots the SPEC CPU92 disks on `build/EXE.exe` and runs the SPECrate set (CINT92 008.espresso, 022.li, 023.eqntott, 026.compress; CFP92 047.tomcatv, 052.alvinn, 015.doduc) with N copies, timing it with stamps. It boots `imgs/`'s disks in place unless `RATE_IMGS=DIR` names copies. |
| [scripts/spec_all.sh](../scripts/spec_all.sh) | `TAG EXE [EMU-ARGS]`: boots fresh copies of the SPEC disks (`build/jitdisks/specall/`) and runs all 30 benchmarks (CINT92, CFP92, CPU89) once each, a host stamp after each; [scripts/spec_all_report.py](../scripts/spec_all_report.py) `TAG [BASE_TAG]` tabulates one run or two side by side. |
| [scripts/guest/spec_build.sh](../scripts/guest/spec_build.sh), [spec_rate.sh](../scripts/guest/spec_rate.sh) | Run inside IRIX: build and validate a SPEC suite; run N copies of each benchmark. They reach the guest on a transfer disk ([scripts/README.md](../scripts/README.md)). |
| [scripts/crlf2lf.py](../scripts/crlf2lf.py), [fix_gcc_stddef.py](../scripts/fix_gcc_stddef.py) | Source fixes for the archived SPEC CPU92 tarballs: DOS line endings, which IRIX's make and sh reject; gcc 1.35's private `stddef.h` against IRIX 5.3's `size_t`. |
| [scripts/patchcheck.py](../scripts/patchcheck.py) | Checks each `imgs/patches/*.tardist` against the `sum -r` list in its own README. Its input is gone (`imgs/patches/`, retired 2026-11-29). |

## The CPU cores' tests

- **R3000:** `test/runner.asm` (`r3ktest.exe`), the directed tests `test/cases/*.s`,
  `test/gen/refmodel.py` (the independent Python model of the timing specification: `check`,
  `trace`) and `test/gen/fuzz.py` (random programs, every expectation from `refmodel.py`; `--fast`
  for `r3ktest -F`) are described in [r3k.md](r3k.md). [tools/r3kcorpus.sh](../tools/r3kcorpus.sh)
  runs the directed tests and sets of random programs on the R3000's fast core, a dozen runs at a
  time ([fast-core.md](fast-core.md) "Testing"): a line a mode, the totals, the exit code 1 with a
  failure, and the failing images' lines in `build/corpus/r3kcorpus_fail.txt`. The sets are
  directories in `build/corpus/r3000`; one that isn't there is made first.
- **R4000:** `test/r4k/` (`refmodel4.py`, `asm4.py`, `fuzz4.py`, the directed tests `cases/*.s4`,
  `runner4.asm` for `r4ktest.exe`) is described in [test/r4k/README.md](../test/r4k/README.md) and
  [r4k.md](r4k.md) "Tests". [tools/r4kcorpus.sh](../tools/r4kcorpus.sh) `[EXE]` runs the directed
  tests and six fuzz sets on the interpreter and, with `-J`, the directed tests and six
  `--jit-safe` fuzz sets on the page JIT, counting each image's PASS / FAIL per set; the failing
  images' lines go to `build/corpus/r4kcorpus_fail.txt`. The sets are directories in `build/corpus`
  (`tests4`, `r4000/s1`, `r4000/j_s1` ...) made by `asm4.py` and `fuzz4.py`.
- **The JIT's second tier, on all three CPUs:** [tools/kocorpus.py](../tools/kocorpus.py)
  `[r4000] [r10000] [r3000] [-v]` runs all those sets, and 68 more that it makes, with a region from
  every block: 1,322 runs in 8 s ([r4k.md](r4k.md) "Tests").
- **A host without AVX-512:** `B2R_CPU=v3` in the environment has every one of these programs,
  and the offline graphics checks, take that code; [tools/v3cover.py](../tools/v3cover.py)
  `FILE.json EXE ARGS` tells which of its places a run reaches ([host-cpu.md](host-cpu.md)).

## RealityEngine reference tools: `tools/re/`

The reference model of the RealityEngine (CP, GE, GEF, raster and display) in C, `tools/re/repipe`
(built by `build.ps1` as `build/repipe.exe` and `build/rerast.exe`), and the Python tools around it.
None of it is part of the emulator; it is the oracle the emulator's translated pipe is checked
against. [tools/re/README.md](../tools/re/README.md) describes every file, how to get the inputs
(the microcode from the IRIX 5.3 CD) and the exact commands. By role:

| role | files in `tools/re/` |
|---|---|
| The model | `repipe/`: `cp.c`, `i860.c`, `ge.c`, `gefconv.c`, `pipe.c`, `cmdlog.c` (`repipe.exe`); `raster.c` (`rerast.exe`); `util.c`, `repipe.h` |
| What the scripts share | `common.py`: the checkout's root and executables, the frame-buffer dump's reader, the PNG writer, a float's bits, sign extension; `inproc.py` (with `inproc.c`, `inproc.h` and `native.c`): the programs run in the script's own process ([below](#one-process)) |
| Comparing results | `rescmp.py` (pipe result files), `imgcmp.py` (screens, gamma tables), `fbcmp.py` (frame-buffer planes), `rastcmp.c` (raster streams), `capcheck.py` (captures) |
| The regression | `regress.py`, `corpus.txt` (below) |
| Reading traces and streams | `mpgtrace.py`, `tracescan.c` (below), `gltrace.py`, `pickscan.py`, `impdis.py` |
| Decoding experiments | `inject.py`, `polyinject.py`, `shadeinject.py`, `zinject.py`, `glinject.py`, `steninject.py`, `blendinject.py`, `lopinject.py`, `patinject.py`, `lsinject.py`, `aainject.py`, `smoothinject.py`, `packfit.py`, `splice.py` |
| Another RM count or screen | `rmcount.py`: a trace's CP_INIT, GE_INIT, textport setup and X xinit words for two or four RM4s ([re-raster.md](re-raster.md#tiles-pixel-sizes-and-the-rm-count)), and for a larger screen, its GL windows moved on it; `rastmove.py`: a raster stream's picture moved on the screen ([re-raster.md](re-raster.md#formats-past-1280-x-1024)) |
| SGI's test material | `gef2rast.py`, `gefsurvey.py`, `sgiimg.py`, `venfb.py`, `idbx.py`, `ntgold.py` (newtoy's gold tests against a run's trace), `goldcmp.py` (a frame grabbed by SGI's screen compares against their gold frames: [re-tests.md](re-tests.md#sgis-gold-frames)); `venfb.py --sums` writes a frame's sums as those compares do |
| SGI's RE files in every release | `venicefiles.py` ([re-venice-files.md](re-venice-files.md)) |
| Two versions of a shader | `spvsame.py` ([re-renderer.md](re-renderer.md#small-shaders)) |
| Microcode images | `ge8prom.py`, `cpdis.py`, `regs.py` |
| The command map | `fifoscan.py`, `cmdmap.py` ([re/README.md](re/README.md)) |
| Venice HLE | `hlecmds.py`, `hleseq.py`, `hlempg.py`, `hleswitch.py`, `hlerecs.py`, `hlewords.py`, `hlevis.py`, `hlereads.py`, `mpgpack.py`, `gltest.py` ([re-hle.md](re-hle.md)) |
| Profiling the GEs | `geaot.py` ([re-ge.md](re-ge.md#speed)) |
| IDA | `ida/`: headless dumps, the i860 COFF loader for Ty's `i860xp` module, textport names, IDAPython listings, the `imp` shim |

### The regression runner

```
python tools/re/regress.py [NAME...] [--jobs N] [--no-r3k] [--no-inject] [--no-pipe] [--no-screen]
                           [--no-capture] [--fresh]
python tools/re/regress.py --approve NAME...
```

With no option it runs everything, the checks on the graphics card too. An option it doesn't know,
`--help` among them, prints this usage and runs nothing. Without the graphics card: `--no-screen
--no-capture --no-inject`.

It runs every check below over the corpus in [tools/re/corpus.txt](../tools/re/corpus.txt) (16 MPG
traces on 2026-12-23, kept in `build/re`, not in git) and prints PASS or FAIL per item; the exit
code is 0 when everything passes. Work goes in `build/regress/NAME/`, all of it in one process
([below](#one-process)): traces in parallel (`--jobs`, default 8), the captures' two first, then the
largest, each trace's steps at once, and beside them from the start the injected checks, the probes
and the captures below. The last line names the longest tasks. For each trace, its corpus line
names the checks:

- **The replay**: `repipe trace golden.bin --rast trace.rast`, the model's CP and GEs over the
  whole trace, once for both checks below.
- **pipe**: `getest -t trace -` (which hashes its result records as it makes them, on a thread of
  its own, instead of writing them: ideas3's are 8.4 GB) must give the golden file's hash (on a
  mismatch both files are made again and `rescmp.py` reports the first differing record).
- **screen** (13 of the 16 traces; `survey9`, `shad62` and the Onyx's `onyx12` have only the pipe
  check):
  - `rerast` on the replay's `.rast` (the model) against `gfxview` (the emulator's raster
    stage): the screens must be equal, gamma table included (`imgcmp.py`), and so must the frame
    buffers, plane by plane (`fbcmp.py`).
  - The model's screen must hash to the approved hash in `corpus.txt`. A change that alters a
    screen fails until its image (`build/regress/NAME/model.png`) has been looked at and accepted
    with `--approve NAME`. Approved images are kept in `build/re/approved/`.
  - **getest -r**: the model must draw the same screen and planes from `getest -r`'s stream as
    from the replay's.

**What is kept.** What the reference model gives depends only on its inputs and its sources
(`tools/re/repipe`), so it is kept while they are the same, and what runs every time is what is
being checked: `getest` and `gfxview`. `build/regress/NAME/pipe.json` holds:

- the replay's key (the trace, and the sources but `raster.c`, which only `rerast` is built from),
  the golden file's SHA-256 and record count (the file itself isn't kept), with `trace.rast`;
- `model`: `rerast`'s sources' key, while `model.png` and `model.fb` are its drawing of
  `trace.rast`;
- `fast`: the SHA-256 of `getest -r`'s last stream and the hashes of the model's drawing of it:
  the same stream draws the same, so it is drawn again only when it changes.

The injected checks' runs of the model are kept by `inject.model` (a `NAME.key` beside each run's
files: the sources, the trace, the script and the arguments). `--fresh` ignores all of it.

With no NAME given, also:

- **The R3000 tests** (`--no-r3k` skips them): `r3ktest` and `r3ktest_rmw` on `build/tests`, and
  `refmodel.py check` as both builds: what `build.ps1 -Test` runs, without rebuilding.
- **The injected checks** of what no corpus program draws (`--no-inject` skips them):
  `steninject.py` (the stencil test) and `blendinject.py` (blending) when `build/re/bt1.mpgtrace` is
  there, `lopinject.py` (logic ops: IRIS GL's on ep4's state, OpenGL's on bt1's), `patinject.py`
  (the polygon pattern), `lsinject.py` (line stipple) and `smoothinject.py` (smooth lines, points
  and polygons: the GEs' tables and edges, the model's polygon counts against the vertices, venice
  HLE's records) when `build/re/ep4.mpgtrace` is; each on the model, then `gfxview` against the
  model on every stream it leaves, plane by plane.
- **The injected probes** (`--no-inject` skips them too): `hleprobe.py`, venice HLE against venice
  JIT on GL commands spliced into recorded programs' states, each probe against its approved
  result, 20 at once ([re-tests.md](re-tests.md) "Injected probes"; a probe whose trace isn't
  here is skipped).
- **Random vertices** (`--no-pipe` skips them): `vertchk.py`'s ten checks of venice HLE's vertices
  against SGI's microcode ([re-tests.md](re-tests.md#random-vertices); a check whose trace isn't
  here is skipped).
- **What a trace alone doesn't show**: the answers to host reads, images drawn at their last word,
  the video formats, two and four RMs, an RM5, two pipes, multisampling, stereo, round points, fast
  spheres. [re-tests.md](re-tests.md#checking) has each by the name that it prints.

Unless `--no-capture` or `--no-screen`: **captures**, `capcheck.py` on `promG`'s and `click6`'s
replay streams, each once its trace's replay is there (done, or found in the cache), its drawings
at once as far as each waits on another's capture.

A full run of 291 checks took some 46 s with everything kept (2026-12-29; there are 316 now): the
probes and the two pipes' displays set the pace. The first run after a change to `raster.c` draws
the model's screens again and replays the injected checks' runs: 89 s (2026-12-10). After a change
to the rest of `tools/re/repipe` every trace is replayed, as with `--fresh`: 233 s, all of it
ideas3's.

#### One process

A regression is one process with one graphics context and no windows (Ty, 2026-12-10). As some 600
processes, 200 of them `gfxview`s, each with a window, a Vulkan device and a validation layer of its
own, it took nearly three times as long: the kernel makes and ends processes and devices one at a
time, however many wait.

- **The programs are DLLs.** `build.ps1` links the objects of `getest`, `gfxview`, `repipe`,
  `rerast`, `tracescan`, `r3ktest` and `r3ktest_rmw` a second time, as `build/inproc/NAME.dll`, with
  [test/inproc.asm](../test/inproc.asm) (the C ones with
  [tools/re/inproc.c](../tools/re/inproc.c)). The programs themselves aren't changed: what a
  program asks its process for (its command line, variables and files, its end) it is given there,
  and what it leaves open is closed. [tools/re/inproc.py](../tools/re/inproc.py)'s
  `run(['getest', ...])` gives what `subprocess.run` would. A run starts with the program's
  variables as its file has them: its DLL is loaded for it and unloaded after it, and runs at once
  load copies of the file. A fault ends that run, not the regression.
- **One Vulkan device.** `gfxview`'s DLLs stay loaded, and before a drawing every variable but the
  Vulkan objects (`vk.asm` `vk_dev` to `vk_obj_end`) is put back. The first drawing makes the
  device and its queue, and all the others use those; each copy has images of its own, so 16 draw
  at once, taking turns at `vkQueueSubmit`, and one has drawn many streams by the end. A copy's
  images are made for the video format and RM count it first drew, so each `--vof` and `--rms`
  has copies of its own: 37 at a run's end (16 for the default, 21 for 13 others), holding 13.8 GiB
  of the process's commit, 380 MiB a copy on average, the device-local images' memory too
  (INFERRED: Windows charges a process for its graphics allocations; 2026-12-14, a census of the
  process's memory at a run's end).
- **The validation layer** is on throughout, with BREAK and sync. If it logs a byte
  (`build/inproc/vvl_PID.log`), or a drawing faults or hangs, nothing more is drawn, and every check
  that would have fails with that as its reason.
- **Frames stay in memory.** A frame buffer's dump is 63 MB, and a run makes some 400: `-F
  mem:ADDRESS` names a buffer instead of a file (`inproc.frames`). Comparing them and hashing files
  is C ([tools/re/native.c](../tools/re/native.c)), since Python runs one thread at a time.
- **A buffer commits only the dump it holds.** Its 128 MiB are reserved, committed a MiB at a time
  as a program writes them (`mem_t.done` in [test/inproc.asm](../test/inproc.asm) and
  [tools/re/inproc.c](../tools/re/inproc.c)), and decommitted when it goes back to the pool
  (`Mem.decommit`), which keeps as many buffers as a run used at once. Committed whole, a run's 211
  buffers took 27 GiB, the process's peak was 51 GiB, and in 8 runs of 26 a `getest -r` or `-c`
  failed its check, its 16 MiB write into the pipe to `gfxview` refused with 0xC000009A
  (`STATUS_INSUFFICIENT_RESOURCES`). As it is now the buffers commit 3.6-5.1 GiB at most, the peak
  is 27-31 GiB, and a run takes no longer (2026-12-14). `getest` also writes into a pipe 1 MiB at a
  time, what a regression's pipe holds (`RAST_PIPE` in
  [gfx/test/getest.asm](../gfx/test/getest.asm)), since a longer write holds kernel memory for its
  rest until it is read (INFERRED).

Measured over a whole run (2026-12-10): no process started, one Vulkan device for its 30 copies of
`gfxview`, and no window but a hidden one that the graphics driver makes with the device.

### SGI's test vectors

The RE diagnostics on the IRIX 5.3 Diagnostics CD (812-0121-007) carry test material: Triangle Bus
test streams (`.gef`), and the frames that they should give (`gold/`). Extract them with `python
tools/re/idbx.py build/diagcd diag build/diagre "usr/diags/RE/"`, after copying `/dist/diag.idb` and
`/dist/diag.sw` out of the CD image with `tools/efs.py`.

- `gef2rast.py` feeds a Triangle Bus test stream to both renderers:
  `gef2rast.py x.gef x.rast`, then `rerast x.rast x.png` and `gfxview.exe x.rast -W x.bmp -q`.
- `sgiimg.py` shows a reference image: `sgiimg.py gold/CRC_1/afun_tex_cyl.img out.png`.

### The checks one by one

Each check's commands, and how to find where a difference starts, are in
[tools/re/README.md](../tools/re/README.md) "Checking the emulator against the model":

1. **Raster back end**: `rerast` against `gfxview -W -L -F -q` on the same stream, `imgcmp.py` and
   `fbcmp.py`: pixel- and plane-identical.
2. **Whole pipe**: `repipe` against `getest -t`, `rescmp.py`: identical. `repipe --states` and
   `getest -s` / `repipe --steps` narrow a difference to a command, then to an instruction.
3. **GEF conversion**: `repipe --gefvec`, `getest -g`: every word.

## Working from a long session

A long live session makes a large trace: 12 minutes of session is 9.8 GB of `-g` trace, and
`repipe` can take the better part of an hour to make such a trace a stream. These tools answer the
common questions faster, in the order to reach for them:

| question | tool | cost |
|---|---|---|
| What are the tables showing right now, with the session still up? | `tools/livestate.py` | under 0.1 s, touches nothing |
| Where in the trace did the program load its colormap or draw that image? | `tracescan` | seconds for a whole session |
| What did it draw? | `getest -r`, then `gfxview` | 2 minutes for a whole session; seconds with `BYTE` |
| Does the model draw the same? | `rerast` on that stream | half an hour for a whole session |
| Why did the CP or a GE do that? | `repipe` (`--states`, `--cmdseq`, ...) | still the slow way, and still the only one |

### Finding things in a trace: `tracescan`

[tools/re/tracescan.c](../tools/re/tracescan.c), `build/tracescan.exe`. Lists FIFO commands and VC
bus writes by byte position with no replay; its header gives the format and every option.

```
tracescan TRACE [--tag LIST] [--min N] [--big] [--colormaps] [--vc[=LO-HI]] [--mpg] [--words N]
                [--from BYTE] [--to BYTE] [--limit N] [--summary]
```

For example:

```
> tracescan build/re/mandel.mpgtrace --colormaps --words 4
     8388712  RESET
    40625568  RESET
    75240536  u.lo e7       257  00000500 00000000 3fc00000 000ff000
    75247680  u.lo e7      4097  00007000 00000000 00000400 00000800
```

Each line is the byte position, the tag, the length in words and the first words. `--colormaps` is
tags E7 and E8 ([re/commands.md](re/commands.md)); `--big` is any command of 1024 words or more;
`--mpg` lists the GEs' MPG-side stores to 0x41 / 0x42 (their colormap and display-ID loads);
`--summary` counts records by kind and commands by tag. Give a position to `getest -r` as `BYTE` to
stop there.

It reads 2 to 3.5 GB of trace a second once Windows has the file in memory.

What it can't see: the OpenGL commands the CP finds inside a tag-0 run. Only the CP knows where a
handler ends, so a command's length here is its FIFO words, which can hold several (GUESS in
[re-cp.md](re-cp.md)). `repipe --cmdseq` separates them, slowly. Its per-tag counts and words were
checked against `mpgtrace.py` on `prom`, `wm1` and `ep4`.

### From a trace to a picture, fast

```
getest -r TRACE OUT.rast [BYTE]     the raster stream, through the JIT; BYTE stops there
gfxview OUT.rast -W out.bmp -L lut.bin -F out.fb -q
rerast OUT.rast out.png out.fb
```

`getest -r` runs the translated CP and GEs and writes what the raster stage would be given, without
drawing: each Triangle Bus word as one 8-byte `0x0D` record, each VC write as `0x0F`
([re-renderer.md](re-renderer.md)). It leaves out the GE's stores, which `repipe`'s stream also
holds, so it is shorter: `repipe --rast` writes the GEs' output stores (a doubleword store as two
records, the MPG-side ones too), which the GEF conversion turns into words when the stream is
drawn. A read is the one thing the raster stage does that comes back into the pipe, so `-r` still
tells the CP about it (`pipe_readback`); no pixels are made, since nothing draws.

Both drawing tools read this stream, and `impdis.py` does through `rerast --pt`. It says what the
JIT did, so whether the JIT is right is still a question for `repipe`.

Many frames from one replay (`tools/re/hlesweep.py` and `ntgold.py` work so, through
`tools/re/cutdraw.py`):

```
getest -c TRACE - B1,B2,... | gfxview - -F 1.fb -W 1.bmp -F 2.fb -W 2.bmp ... -q
getest -c TRACE OUT.rast B1,B2,...  one replay, a cut at each byte (ascending, 64 at most), to a file
rerast OUT.rast - --cut 1.png 1.fb --cut 2.png 2.fb ...
```

A cut is made just before the first tagged FIFO store at or after its byte: there, venice HLE's
command in progress (if any) ends as that store would end it, so the frame is the one `getest -r
TRACE OUT.rast BYTE` ends on for that store's byte, and nothing after it changes (`gfx/pipe.asm`
`pipe_cut`). getest logs each, `getest: cut N at byte B (asked A)`. A shot's byte can be a few
records before that store, and a VC write among them changes the screen as shown but not the frame
buffer (dm1's blast). The cut is an `0x09000000 | N` record whose value is the trace's record; the
drawing tools write the N-th `-F` / `-W` / `--cut` there. Through the pipe the replay and the draw
run at once, the slower one setting the pace (dm1's: venice JIT's replay 15 s with the GEs on
threads, `GETEST_GW`, its draw 9 s; venice HLE's replay 4 s, its draw 12 s), and no stream is
written (dm1's are 2.3 GB and 6.1 GB). hlesweep's ten dm1 frames per pipe take 17.6 s for both
pipes, 12.1 s for venice HLE's alone. The frames are the same byte for byte, piped or not.

On `td_pat1` (8.75 GB of trace) `getest -r` took 81 s for the stream where `repipe --rast` took 23
minutes 51 s, and stopping at byte 1,000,000,000 took 8 s; `gfxview` then drew it in 43 s, `rerast`
in 35 minutes. `getest` and `gfxview` map their input file instead of reading it, so a file over 4
GB, or over the memory, costs no commit and `ReadFile`'s 32-bit length doesn't apply; `repipe` and
`rerast` read the whole file into memory.

**Checked.** `gfxview` draws the same screen and every plane from both streams, byte for byte, and
`rerast` on `getest -r`'s stream equals `gfxview` on it (all of `td_pat1`, 2026-11-06). `regress.py`
keeps that going as the item `getest -r` on every trace with a screen check.

**Word for word, and where the streams differ.** `build/rastcmp.exe A.rast B.rast` compares
everything the raster stage is given, whichever form each stream is in, so it sees what later
drawing covered; 22 s for `td_pat1`. Its exit code is 0 identical, 1 in step with words that
differ, 2 out of step ([tools/re/rastcmp.c](../tools/re/rastcmp.c)). The two streams stay in step
all the way: the same 1,012,381,443 words and 4,980,031 VC writes in the same order. But 311,392
words (0.03%) differ, all in bits set in the JIT's word and clear in the model's:

| words | bits | why they don't reach the picture |
|---|---|---|
| `0x03` XY_Image, 13,226 | 33:26 | between y (47:34) and x1 (25:13): nothing reads them |
| `0x45`, `0x4C`, `0x4D`, 192 | 47:32 | the scissor and stipple read lower fields |
| `0x46`, `0x48`, `0x4A`, 156,493 | 47:32 | nothing reads their upper bits (`0x48` is only an event) |
| `0x49` Load Data, 140,788 | 47:32 | all in texture downloads, which keep the low 32 bits; **none in image spans**, which read all 48 |
| passthroughs `0x4190-0x4193`, 693 | above x's and y's fields | all in 600 rectangles, every one used by a read, which masks them (`raster.c` `fill`) |

The cause: **the emulator keeps MPG-side stores out of the GEF output register, and the model
doesn't** ([re-gef.md](re-gef.md#the-output-register-and-send)). What real hardware does is unknown,
so neither stream is "right" in those bits. A stream from `getest -r` is what the live emulator's
raster stage was given, and `repipe`'s isn't, quite. `rastcmp` prints the two lines that would show
this reaching a picture ("by anything else", "in an image span"). Both are 0 on `td_pat1` and on the
13 traces that the corpus had then, which all stay in step too. It isn't a regression item, since
the expected result isn't "identical".

**A `fix` of a non-finite value.** `repipe` doesn't halt on one, so a long session gets past it: it
warns once on stderr and gives what the JIT's `vcvtsd2si` gives, `0x8000000000000000`
([repipe/i860.c](../tools/re/repipe/i860.c), `int_bits`). That the i860 gives the same is a GUESS:
it only keeps model and JIT together (a real session hit it). Still different: a finite value beyond
2^63 is modular in `repipe`, and the same indefinite value in the JIT.

### Reading the running emulator: `tools/livestate.py`

```
python tools/livestate.py [--pid N] status
python tools/livestate.py [--pid N] did [ID]              display IDs: colormap base, length, BUFFER
python tools/livestate.py [--pid N] imp                   the IMP's registers
python tools/livestate.py [--pid N] cmap [BASE [N]]       colormap entries (no BASE: the runs in use)
python tools/livestate.py [--pid N] pixel X Y [--screen]  a frame-buffer pixel, if the host has it
python tools/livestate.py [--pid N] sym NAME [COUNT]      COUNT dwords at a symbol ("raster:seen")
python tools/livestate.py [--pid N] mem                   its memory, region by region (system.md 3.10)
python tools/livestate.py fb FILE X Y [--screen]          a pixel of a frame-buffer dump (-F), offline
```

It finds any running `b2r_*.exe`, a `drive.py` copy included; `--pid` picks one when there are
several, and `--pipe 1`, before the command, the second of two RealityEngine pipes.

**Strictly read-only.** The process is opened with
`PROCESS_QUERY_LIMITED_INFORMATION | PROCESS_VM_READ` and nothing else, so Windows refuses anything
more; the only call on it is `ReadProcessMemory`. It sends nothing and suspends nothing, so a value
can tear against a write in progress. About 86 ms a call (2026-11-07).

Symbols come from the PDB ([tools/pdbsyms.py](../tools/pdbsyms.py)): the image names its PDB by
GUID and age, and a PDB that doesn't match is refused rather than read wrongly, since `build.ps1`
may have relinked it during the session. It looks beside the running exe (where `drive.py` copies
the `.pdb`), at the path the image was linked with, then at every `build/*.pdb`, so an emulator
started by hand needs a matching PDB in one of those places. A pipe's state
([re.md](re.md#a-pipes-state)) isn't in the PDB: its names are offsets into `pipe_t`, read at the
pipe's address (`g_pipes`). They are in the `.psym` sections of the object files that the program
was linked from, which the PDB names: after a rebuild they
no longer fit a program that still runs, and `livestate.py` says so. An array's name is followed
through its pointer: `sym g_texw` reads what `g_texw_ptr` points at, and `sym g_texw_ptr` the
pointer. The display tables' order comes from `gfx/layout.py`, read at run time.

**What it can't do: an arbitrary pixel.** The frame buffer is only on the GPU; the host holds the
last read-back and nothing else. `pixel` answers inside that rectangle and otherwise says so, with
exit code 3 rather than a guess. For any pixel, use `fb` on a dump: the emulator's `-F` at exit,
`gfxview -F` from a stream, or a capture's state (`state N`, below). A dump on request from the live
emulator is the first step of the [capture design](re-renderer.md#captures).

`fb` is tested on dumps; the in-rectangle answer of `pixel` hasn't run yet.

### Captures: a window of a session, redrawn in seconds

A capture ([gfx/capture.asm](../gfx/capture.asm), design and checks in
[re-renderer.md](re-renderer.md#captures)) is the raster stage's state at one moment (the frame
buffer with every plane, the copy buffer, the display tables, texture memory, `raster.asm`'s
registers), then the words drawn after it. `gfxview` redraws it with no CPU, CP, GE or trace:

    gfxview CAP.rcap -W out.bmp -F out.fb -q

From a stream, offline (this is how it is checked):

    gfxview X.rast -C CAP.rcap -K RECORD [-n RECORDS] the state at RECORD, then the words to the end
    (or to -n) python tools/re/capcheck.py X.rast redraws at several points must equal the straight
    run

From the live emulator (**written, never run: the first run is Ty's to approve**): start it with
`-K PREFIX`, then use these `drive.py` steps in the script, the control file, or `FILE.now` to act
at once:

    state N PREFIX_NNN.rcap, the state alone: any pixel, every plane (livestate.py fb reads it)
    capture N PREFIX_NNN.rcap: the state now, then every word until "capture stop" or the exit
    capture stop

A capture is about 46 MB, plus 8 bytes per word (`td_pat1`'s rate: about 13 MB/s of session). It
records the `-g` trace's byte position, so its moment can be found in the trace. It reaches only the
raster stage: a CP or GE bug, or the reference model (`rerast`), still needs `-g`. It loads only
into a build whose `raster.asm` has the same layout (refused otherwise, with a message).

Decision (Ty, 2026-11-07): the capture design accepted, "offline first"
([re-renderer.md](re-renderer.md#captures)). The first live run is Ty's to approve: `vk_fb_out`
reads the whole frame buffer back mid-session, which only `-F` at exit did before.

## Open questions

- What the hardware does with the GEF output register's bits after an MPG-side store: the emulator
  keeps them, the model clears them, and neither stream is known to be right in those bits
  ([re-gef.md](re-gef.md#the-output-register-and-send)).
- What the i860 gives for a `fix` of a non-finite value (`repipe` and the JIT give
  `0x8000000000000000`: GUESS), and of a finite value beyond 2^63 (modular in `repipe`, the
  indefinite value in the JIT).
- Where OpenGL's in-band commands start inside a tag-0 run, which only the CP knows (GUESS in
  [re-cp.md](re-cp.md)); `tracescan` can't see them.
- Reading any pixel of the live frame buffer: not possible read-only; the capture's `state N` is
  the way, and it hasn't run live.

## Sources

- The tools' own headers and argument parsing: [build.ps1](../build.ps1),
  [tools/drive.py](../tools/drive.py), [gfx/test/getest.asm](../gfx/test/getest.asm),
  [gfx/gfxview.asm](../gfx/gfxview.asm), [gfx/capture.asm](../gfx/capture.asm),
  [tools/re/tracescan.c](../tools/re/tracescan.c), [tools/re/rastcmp.c](../tools/re/rastcmp.c),
  [tools/re/regress.py](../tools/re/regress.py), [tools/livestate.py](../tools/livestate.py), and
  the scripts in [tools/perf/](../tools/perf), [tools/spec95/](../tools/spec95) and
  [scripts/](../scripts).
- The emulator's own options: [system.md](system.md) and `host/b2r.asm`'s header.
- Related documents: [re-renderer.md](re-renderer.md#captures), [re-renderer.md](re-renderer.md),
  [re-ge.md](re-ge.md#speed), [re-hle.md](re-hle.md), [perf-ledger.md](perf-ledger.md),
  [tuning.md](tuning.md),
  [irix-software.md](irix-software.md), [r3k.md](r3k.md), [r4k.md](r4k.md), [ip17.md](ip17.md).
