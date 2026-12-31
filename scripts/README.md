# scripts/

Files for driving the emulated machine through long guest sessions: watching an `inst` or a
console, the SPEC CPU92 and CPU89 workloads on the Power Series (`rate_run.sh`, `spec_all.sh`), the
scripts those run inside IRIX (`guest/`), source fixes for the SPEC tarballs, and the uProf
profiling wrapper. How they fit with the other tools, and their options in full, is in
[docs/tools.md](../docs/tools.md) ("Scripts for long guest sessions", "Host profilers").

| file | what it is |
|---|---|
| [cwait.sh](cwait.sh) | `TAG OFFSET REGEX`: waits for a console line in `build/run/drive_console_TAG.txt` (or PANIC), then prints the transcript from OFFSET. |
| [instwatch.sh](instwatch.sh) | `TAG`: watches an interactive `inst` run with `drive.py --control build/ctl_TAG.txt`, answering its Error/Interrupt menu with "continue". |
| [rate_run.sh](rate_run.sh) | `TAG EXE N [EMU-ARGS]`: boots the SPEC disks and runs the SPECrate set with N copies, timed by stamps. It boots `imgs/`'s disks in place unless `RATE_IMGS=DIR` names copies. |
| [spec_all.sh](spec_all.sh), [spec_all_report.py](spec_all_report.py) | `TAG EXE [EMU-ARGS]`: fresh copies of the SPEC disks, all 30 benchmarks once each; the report tabulates one run or two. |
| [guest/spec_build.sh](guest/spec_build.sh) | In IRIX: build a SPEC suite's tools, then build and validate each benchmark with its `M.mips`. |
| [guest/spec_rate.sh](guest/spec_rate.sh) | In IRIX: N copies of each built benchmark at once, SPECrate style, timed by `/bin/time`. |
| [crlf2lf.py](crlf2lf.py), [fix_gcc_stddef.py](fix_gcc_stddef.py) | Fixes for the archived SPEC CPU92 sources: DOS line endings; gcc 1.35's `stddef.h` against IRIX 5.3's `size_t`. |
| [patchcheck.py](patchcheck.py) | Checks each `imgs/patches/*.tardist` against the `sum -r` list in its README. Its input is gone (`imgs/patches/`, retired 2026-11-29). |
| [uprof.ps1](uprof.ps1) | Profiles a running emulator with AMD uProf and folds the report into source terms (`tools/uprof_lines.py`). |

`guest/`: shell scripts that run inside IRIX. They reach the guest on a small transfer disk:
`python tools/xferdisk.py imgs/scripts.img --free-mb 1 scripts=scripts/guest`, attached as
`-D 1,1,imgs/scripts.img` and unpacked with `tar xf /dev/rdsk/dks1d1s6` (as `scripts/...`).
`rate_run.sh` and `spec_all.sh` attach it that way and unpack it into `/xfer`.

The shell scripts run from the repository root under Git Bash; `spec_all.sh` changes to
the main checkout itself. A `-D` disk is written in place by the guest: `spec_all.sh` copies its disks
first, and `rate_run.sh` does only with `RATE_IMGS`.
