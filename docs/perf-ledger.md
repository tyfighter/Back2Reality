# The performance ledger

The project's measurement log: the measured runs of the emulator since 2026-11-09. Each line says
when it ran, which code ran, the configuration and the load. The code is named by its commit and by
its build id, which changes with any change to the code (`tools/perf/build_id.py`; run.sh records
it). The commits before 2026-12-31 are older than this repository, so their numbers only tell the
builds apart. The design documents keep their current numbers and their reasoning. When a number is
measured again, the new one goes here and the series stays. Phase 0 of the 2026-11-09 plan
([tuning.md](tuning.md#what-to-measure)) started the ledger. How the numbers are taken, and the
host's pitfalls, are in [tuning.md](tuning.md) "Measuring on this host".

The sections are the record of their day and aren't rewritten. Where they cite "the review" by
section ("review 4.C", "review 1.2", "review section 4, "Freeze"", "the review's Phase 1 item 2"),
they mean a review of the whole program, written on 2026-11-09; "pass N" is a step of the work on
SPEC in October 2026. Neither is in the repository.

## Status

The latest numbers by load, as of 2026-12-29. Each is on the default configuration of its day, plus
the arguments named: the fast core with its page JIT, the pipe on its own thread and the GEs on
workers, and on the 4D/480 from 2026-11-11 IRIX's fixes in memory. The 3D load runs on the p0
disks, SPEC on its own disks, and the Crimson on IRIX 6.2's master disk.

| load | latest runs | numbers | section |
|---|---|---|---|
| The 3D load (4D/480), 60 Hz, `-2` | dlv4, 2026-11-26 22:18, under the validation layer | 181.1 swaps a second from the programs to the kill, 179.9 in the window: the retrace's cap of 3 x 60. 2.56 host cores, 14.2 ms of host CPU a swap | 17 |
| The 3D load, 240 Hz, `-2 -b` | e6a, e6b, 2026-11-26 18:40 and 18:45 | 377.4 and 388.2 swaps a second in the window, 4.80 and 4.69 host cores, 12.7 and 12.1 ms a swap | 16 |
| The 4D/480's idle desktop | dli1, 2026-11-26 14:23 | 0.02 host cores | 15 |
| Offline, the GEs on workers, pinned | 2026-11-26 night | load3d.mpgtrace 6.88-6.92 s, ideas1.mpgtrace 0.56-0.57 s, sh10.mpgtrace (shad) 4.33-4.34 s, or 3.03-3.04 s with its depth copies skipped | 17 |
| shad on the Crimson, 240 Hz | h7ja, h7jb / h7a, h7b, 2026-11-26 | 66.1-70.1 swaps a second with the copies' rows run, 77.6-81.2 with them skipped (`-J`) | 17 |
| SPEC CPU95, one copy on one CPU, the Onyx, pinned | oxs1-oxs3, 2026-12-18 | all 18 at test size: 61.43 s of host time, the fastest of three | 27 |
| SPEC CPU95, the Crimson, pinned | c18s_1-c18s_3, 2026-12-18 | `abrun.sh`'s 18, nine at test size and nine at train size: 50.8 s, the fastest of three | 27 |
| SPEC CPU2000, all 26 programs with training inputs, one after another on one CPU, pinned: the Onyx with R10000s / with R4400s | fx1_25, fx2_25, fx3_25, fx1_19, fx2_19, fx3_19, 2026-12-25 | 278.2 / 312.8 s; the build before that night 400.9 / 435.2 s | 38 |
| SPEC CPU2000, 21 programs with test inputs, the 4D/480 with two CPUs on threads / the Crimson, pinned | fxm_15, fx_17, fx1_17, 2026-12-25 | 49.8 / 26.8 s; before 100.3 / 35.5 s | 38 |
| SPEC CPU2000 with test inputs, one after another on one CPU, four copies at once: 21 programs on the 4D/480 / the Crimson, 26 on the Onyx with R4400s / with R10000s | rw1-8, rx1-8, ry1-8, rz1-8, 2026-12-29 | 47.1 / 22.6 / 33.4 / 30.4 s; the build before that day 47.4 / 22.6 / 33.3 / 30.4 s | 39 |
| The boot PROMs on cycle time (`-f -c`), 6 to 9 billion cycles, means over eight layouts of the program: the Crimson / the Onyx with R4400s / with R10000s | 2026-12-29 | 2.36 / 1.36 / 1.22 s; the build before that day 2.40 / 1.35 / 1.22 s | 39 |
| System calls on one CPU, eight machines at once: `stat` / `fork` on the 4D/480, the Onyx with R4400s, the Onyx with R10000s | 2026-12-29 | 5.29 / 69, 3.7 / 91.7, 3.63 / 88.9 us | 39 |
| The GPU alone, offline (`gfxview -T`): ideas1's / gt5's stream | 2026-12-29 | 79.9 / 59.5 ms through venice JIT, 32.9 / 28.0 ms through venice HLE; with the shaders of the day before 81.1 / 62.8 and 33.7 / 27.9 | 39 |
| SPEC's INT rate set, one copy on one CPU, 4D/480, pinned | r15o1-r15o3, r15b1-r15b3, 2026-12-18 | 12.98 s (0aa0a3d's build) and 13.09 s (the one-thread forms), the fastest of three | 27 |
| SPEC's rate set, one copy, 4D/480 | r1_new, r1_acc, 2026-11-10 | INT 15.7 s, FP 29.4 s; with `-a`, 56.5 s and 45.0 s | 8 |
| All 30 SPEC benchmarks, one copy each | spb_new, 2026-11-10 | CINT92 42.0 s, CFP92 322.1 s, CPU89 125.7 s of host time, each benchmark with about 1.5-2 s of overhead | 8 |
| The GPU alone, offline (`gfxview -T`) | 2026-12-11 | ideas1's stream 77 ms through venice JIT, 41 ms through venice HLE; SGIQuake's (qt3) 354 and 346 ms; vl12's (multisampled) 298 and 688 ms | 20 |
| A game's heavy scene on the Onyx (sgironwail's `ad_tears`, its build ob71, 4 workers), 24 CPUs, one pipe, 60 Hz, headless | k13, 2026-12-20 | 59.6 frames a second, 5.4 ms of work a frame | 35 |
| The same on the Crimson, without workers | k15, 2026-12-20 | 57.5 frames a second, 12.4 ms of work a frame | 36 |
| System calls: `stat` / `fork`, on the Onyx with 4 CPUs and on the Crimson | k9, 2026-12-20 | 4.6 / 77 us and 2.8 / 54 us | 32 |
| The same on the 4D/480, on the fast core before 2026-12-23 and on the one since | hp2 and hn2, 2026-12-23 | 11.8 / 185 us and 5.9 / 77 us | 37 |
| SPEC92's rate set, eight copies on eight CPUs, the 4D/480, on the fast core before 2026-12-23 and on the one since | r8p and r8n, 2026-12-23 | 44.3 and 17.9 s | 37 |

Rows from different sessions don't compare: see "Conditions". SPEC's rate set ran 16.4-18.4 s for
INT in the session of 2026-11-11 (section 12).

## How a line is made

- **Live, the 4D/480:** `sh tools/perf/run.sh TAG ARGS...` runs a load on fresh copies of the p0
  disks (p1 until 2026-11-11), in a window that never takes the focus, and prints
  `tools/perf/report.py`'s account of it. The load is `tools/perf/load3d.txt` unless `PERF_SCRIPT`
  names another (`ideas.txt`, `atlantis.txt`, `solidview.txt`, `fill.txt`, `idle.txt`,
  `cursor.txt`, `soak3d.txt`, `trace3d.txt`). `python tools/perf/ledger_rows.py TAG...` turns runs
  into the table rows below. run.sh's header lists its switches: `PERF_VVL` (the validation layer
  with BREAK), `PERF_EXE`, `PERF_TL`, `PERF_DISKS`, `PERF_AFFINITY` and `PERF_AFFINITY_AGAIN`,
  `PERF_TIMEOUT`.
- **Live, the Crimson:** `sh tools/perf/run62.sh TAG EXE [ARGS...]` runs `tools/perf/load62.txt`
  on IRIX 6.2's master disk, copy-on-write, pinned to 0x55550000. `tools/perf/report62.py` reports
  it ([ip17.md](ip17.md) "Speed on the desktop").
- **Offline:** `python tools/perf/replay.py TRACE [--rec TAG] [--runs N] [--exe GETEST]` replays an
  MPG trace through the pipe with getest, on one thread and with no Vulkan. Given the run that
  recorded the trace, it also gives the pipe's milliseconds per guest swap over that run's steady
  part.
- **SPEC:** `scripts/rate_run.sh` (the rate set) and `scripts/spec_all.sh` (all 30).
- **Batches** that interleave builds and pin them (sections 13-17) are scripts in
  `build/perf/c62/`, which isn't tracked.
- **Read the window, not the whole run.** A load's steady window is the 122 s that start 60 s
  after its last program. Boot, login and shutdown are outside it.
- **Frame rates come in steps.** The guest swaps on its retraces, so a program runs at 60/n
  swaps a second (ideas sits near 60). The thread busy times and the costs per swap are the
  numbers that move when the emulator gets faster; swaps per second may not.

## Reading the tables

- **swaps/s, programs to killed:** the emulator's guest swaps at exit, over the time from the first
  program's start to the kill (the review's measure).
- **swaps/s, window:** the timeline's (`-L`) count inside the steady window.
- **host cores:** every thread's CPU time over the window. These are Windows' thread times until
  2026-11-26 and the threads' cycle counts from cy4 on (section 13).
- **ms CPU a swap:** host cores times 1000 over the swap rate.
- **pipe thread, 3rd thread:** the third host thread created, as `ledger_rows.py` takes it. That is
  the pipe thread, except with `-2`: then it is the Vulkan thread, because `vt_start` runs before
  `pipe_start` (host/b2r.asm). So in sections 13-17 it is the Vulkan thread's share.
- **GPU:** the GPU's mean use over the window.
- **(validation):** under the Khronos validation layer with BREAK; an empty log means no errors.

## Conditions

- Host: AMD Ryzen 9 9950X3D (16 cores, two CCDs), NVIDIA RTX PRO 6000, Windows 11 Pro for
  Workstations.
- **The host's state moves between sessions.** The same load and configuration (`-O -T 8 -H
  -Z`) ran 103.7 swaps a second at 14:25 on 2026-11-09 with the GPU 17% busy, and 97.8 at 18:05
  with it 24% busy. Nothing in the emulator changed between them; why the host did isn't known
  (GUESS: another program's GPU work, or the GPU's clocks). **Compare rows from one session.**
- **The graphics mode.** Every row before 2026-11-29 is venice JIT unless it says `--hle`. From
  2026-11-29 the emulator's default is venice HLE for the known microcode pairs
  ([re-hle.md](re-hle.md)): a row that measures the JIT says `--jit`.

## The sections

| section | what | when |
|---|---|---|
| 1 | The 3D load: the review's runs, Phase 0, Phase 1's default, Phase 2a's GE workers | 2026-11-09 and 10 |
| 2 | Where the 3D load's time goes: the counters and the timeline | 2026-11-09 |
| 3 | The offline benchmark, `load3d.mpgtrace`, and the replays | 2026-11-09 and 10 |
| 4 | The RealityEngine JIT cache, live | 2026-11-09 |
| 5 | Baselines: each program alone, the idle desktop, a fill-heavy load | 2026-11-09 |
| 6 | Placement | 2026-11-09 |
| 7 | Phase 2b, and the translation cache | 2026-11-10 |
| 8 | All of SPEC | 2026-11-10 |
| 9 | The fast-clock fix's cost | 2026-11-10 |
| 10 | `-M` on SGI's files, with the IRIX fixes | 2026-11-11 |
| 11 | TLB counters | 2026-11-11 |
| 12 | The TLB work: a bigger cache, native refills, COP0 in blocks | 2026-11-11 |
| 13 | The waker | 2026-11-26 |
| 14 | Broadcasts dealt once, and the CP's conversion | 2026-11-26 |
| 15 | The MPG-write activity mark | 2026-11-26 |
| 16 | shad's copies made cheaper | 2026-11-26 |
| 17 | IRIX 6.2's texture copies skipped | 2026-11-26 |
| 18 | The GPU's passes | 2026-12-10 |
| 19 | The GE translations' places | 2026-12-11 |
| 20 | Binning and multisampled shading | 2026-12-11 |
| 21 | The RM type on an RM4 | 2026-12-12 |
| 22 | The Crimson's store mark | 2026-12-12 |
| 23 | One executable for every machine | 2026-12-14 |
| 24 | The Crimson's programs that store nothing | 2026-12-16 |
| 25 | The pipe's arrays apart | 2026-12-17 |
| 26 | The Onyx's TLB refills done natively | 2026-12-17 |
| 27 | The R4000 core's blocks for one thread | 2026-12-18 |
| 28 | The CPUs on threads by default | 2026-12-18 and 19 |
| 29 | What a drawing command costs | 2026-12-19 |
| 30 | What a program costs on the Onyx: blocks, refills, wake-ups | 2026-12-19 |
| 31 | A queue in the core for drawing words | 2026-12-19 and 20 |
| 32 | The kernel's own code, and what wakes a CPU | 2026-12-20 |
| 33 | Textures stay decoded | 2026-12-20 |
| 34 | Primitives share records | 2026-12-20 |
| 35 | IRIX's search of the board's textures | 2026-12-20 |
| 36 | The Crimson's drawing words through a queue | 2026-12-20 |
| 37 | The R3000 on the R4000 core's source | 2026-12-23 |
| 38 | SPEC CPU2000 and the JIT's second tier | 2026-12-25 |
| 39 | The program made small | 2026-12-29 |
| 40 | Not measured yet | |

## 1. The 3D load

tools/perf/load3d.txt: a 4D/480 (8 CPUs, 256 MiB, one RM) through IRIX's own xdm login, then
ideas (640x512), atlantis and SolidView's engine model at once. The p1 disks (build/re/*_full_p1.img,
no longer kept; with the driver race fixed: [irix-fixes.md](irix-fixes.md#the-deactivation-in-53)).
Without `-f` (devices on host time). The p1 disks were retired on 2026-11-11: rows from then on
are on p0, with both IRIX fixes applied in memory by the emulator unless `-x`
([irix-fixes.md](irix-fixes.md)). One of them starts CPU 0's fast clock at boot, which section 9
found costs no host time.

"swaps/s, programs to killed" is the review's measure: the emulator's guest swaps at exit over
the time from the first program's start to the kill. "window" is the timeline's (`-L`) count
inside the steady window. "ms CPU a swap" is host cores times 1000 over the swap rate. The
thread column is the pipe thread's share of a core (the third thread created).

2026-11-09 afternoon, the review's runs (build/perf_review, no longer kept; the build of about
14:00, with the RealityEngine cache uncommitted and off):

| started | tag | arguments | swaps/s, programs to killed | host cores | ms CPU a swap |
|---|---|---|---|---|---|
| 14:19 | pfA | `-J 8 -Z` | 79.5 | 1.01 | 12.7 |
| 14:25 | pfB | `-O -T 8 -H -Z` | 103.7 | 1.78 | 17.2 |
| 14:30 | pfC | `-O -T 8 -M -Z` | 100.7 | 1.42 | 14.1 |

2026-11-09 evening, Phase 0 (commit bffe867; from hZ2 on, Phase 0's uncommitted counters
build; "(validation)": under the Khronos validation layer with BREAK):

| started | tag | build | arguments | disks | swaps/s, programs to killed | swaps/s, window | host cores | ms CPU a swap | pipe thread | GPU |
|---|---|---|---|---|---|---|---|---|---|---|
| 17:52 | hcold1 | c8f474a7727dc2e1 | `-O -T 8 -H` (validation) | p1 | 97.1 | - | 1.79 | 18.4 | 90.2% | 24% |
| 17:59 | hwarm1 | c8f474a7727dc2e1 | `-O -T 8 -H` | p1 | 95.3 | - | 1.80 | 18.9 | 89.5% | 23% |
| 18:05 | hZ1 | c8f474a7727dc2e1 | `-O -T 8 -H -Z` | p1 | 97.8 | - | 1.82 | 18.6 | 89.1% | 24% |
| 18:11 | mcold1 | c8f474a7727dc2e1 | `-O -T 8 -M` | p1 | 98.7 | - | 1.44 | 14.6 | 73.0% | 24% |
| 18:17 | mwarm1 | c8f474a7727dc2e1 | `-O -T 8 -M` | p1 | 101.4 | - | 1.49 | 14.7 | 73.7% | 24% |
| 18:25 | hZ2 | a97d68b8a839411b | `-O -T 8 -H -Z -L` | p1 | 97.5 | 94.5 | 1.82 | 19.3 | 89.5% | 24% |
| 18:32 | hc2 | 0c3fd26d92d3d887 | `-O -T 8 -H -L` | p1 | 100.0 | 96.9 | 1.82 | 18.8 | 89.6% | 24% |
| 18:38 | hw2 | 0c3fd26d92d3d887 | `-O -T 8 -H -L` | p1 | 102.3 | 99.3 | 1.79 | 18.0 | 90.3% | 24% |
| 18:43 | mZ2 | 0c3fd26d92d3d887 | `-O -T 8 -M -Z -L` | p1 | 102.8 | 100.1 | 1.53 | 15.3 | 72.4% | 24% |
| 19:21 | hZ3 | 5e09ae2da1f9c69b | `-O -T 8 -H -Z -L` | p1 | 104.7 | 101.3 | 1.79 | 17.7 | 90.5% | 18% |
| 19:26 | hA1 | 5e09ae2da1f9c69b | `-O -T 8 -H -Z -L`, held to 0x5555 | p1 | 133.5 | 130.5 | 1.63 | 12.5 | 78.9% | 22% |
| 19:31 | hA2 | 5e09ae2da1f9c69b | `-O -T 8 -H -Z -L`, held to 0xffff | p1 | 101.4 | 98.6 | 1.75 | 17.7 | 90.4% | 18% |
| 19:38 | hB1 | e69ce67e81c93371 | `-O -T 8 -H -Z -L` | p1 | 106.3 | 103.4 | 1.78 | 17.2 | 91.0% | 18% |
| 19:43 | hA3 | e69ce67e81c93371 | `-O -T 8 -H -Z -L`, held to 0x55550000 | p1 | 131.5 | 128.5 | 1.59 | 12.4 | 77.0% | 22% |
| 19:48 | mA1 | e69ce67e81c93371 | `-O -T 8 -M -Z -L`, held to 0x5555 | p1 | 112.8 | 109.7 | 1.36 | 12.4 | 67.2% | 20% |

2026-11-09 night, Phase 1 (branch phase1-2, build 7b41bfc4ae318d30): the fast core, its page
JIT and the pipe thread are the default, `-J` is deleted, and mt_place holds `-H`'s threads to one
logical processor per core. No arguments but the harness's own: the new default.

| started | tag | build | arguments | disks | swaps/s, programs to killed | swaps/s, window | host cores | ms CPU a swap | pipe thread | GPU |
|---|---|---|---|---|---|---|---|---|---|---|
| 22:04 | d1v | 7b41bfc4ae318d30 | (default) `-L` (validation) | p1 | 127.6 | 124.3 | 1.56 | 12.6 | 79.2% | 28% |
| 22:10 | d1a | 7b41bfc4ae318d30 | (default) `-L` | p1 | 132.4 | 129.6 | 1.58 | 12.2 | 78.3% | 28% |

d1a is hA1 (the same placement, by hand) to within 1%: the default now has the gain of section
6. The log says "b2r: threads on one L3 (96 MB), one logical processor per core: mask
0000000000005555".

The same night, Phase 2a: the GEs on threads of their own (gfx/gework.asm,
[re-threads.md](re-threads.md#the-ges-on-workers)), the default with `-H`. gw2v and gw2a: workers
that spin 4000 pauses when idle, and a full drain at every batch's end; gwC: workers that give way
every 128 pauses and sleep after 2048, and a drain only when the ring is empty.

| started | tag | build | arguments | disks | swaps/s, programs to killed | swaps/s, window | host cores | ms CPU a swap | pipe thread | GPU |
|---|---|---|---|---|---|---|---|---|---|---|
| 23:21 | gw2v | 0f99bdc8d6a82f18 | (default) `-L` (validation) | p1 | 134.4 | 131.2 | 5.39 | 41.1 | 70.3% | 28% |
| 23:27 | gw2a | 0f99bdc8d6a82f18 | (default) `-L` | p1 | 140.1 | 137.0 | 5.61 | 40.9 | 70.9% | 29% |
| 23:34 | gwC | 98438e4b3d114810 | (default) `-L` | p1 | 165.4 | 163.3 | 3.35 | 20.5 | 42.0% | 32% |
| 23:46 | gwM | 98438e4b3d114810 | `-M -L` | p1 | 130.9 | 127.7 | 2.72 | 21.3 | 33.0% | 29% |
| 00:10 | gwDv | 06901b8fe110aee8 | (default) `-L` (validation) | p1 | 166.3 | 164.6 | 3.36 | 20.4 | 44.5% | 33% |
| 00:16 | gwP0 | 06901b8fe110aee8 | (default) `-L` | p0 | 166.9 | 165.3 | 3.44 | 20.8 | 43.4% | 33% |
| 00:37 | gwE | 1d1d482b65cd10e4 | (default) `-L` | p1 | 161.6 | 160.1 | 3.45 | 21.5 | 39.8% | 32% |
| 00:43 | gwF | d7c8f1b78efdd4d6 | (default, GW_SPIN 512) `-L` | p1 | 168.5 | 167.0 | 3.13 | 18.7 | 39.6% | 33% |
| 00:49 | gwG | 9ea34e2b8305346d | (default, GW_SPIN 128) `-L` | p1 | 153.1 | 150.6 | 3.47 | 23.0 | 61.9% | 32% |
| 00:57 | soak1 | d7c8f1b78efdd4d6 | (default) `-L`, tools/perf/soak3d.txt | p1 | 166.6 | - | 3.01 | 18.1 | 36.4% (pipe) | 33% |
| 01:24 | gwH | d7c8f1b78efdd4d6 | (default) `-L`, held to 0xffff | p1 | 157.8 | 155.9 | 4.69 | 30.1 | 53.2% | 31% |
| 01:30 | gwJ | d7c8f1b78efdd4d6 | (default) `-L`, held to 0x55555555 | p1 | 145.6 | 142.9 | 5.03 | 35.2 | 65.0% | 30% |

gwC against d1a: ideas 60.0 swaps a second in both (its retraces), atlantis 43.6 against 26.0,
SolidView 59.7 against 43.6; a swap's store waits in the ring 0.00 ms median (p99 0.98) against
4.45 (8.19). The pipe thread works 2.45 ms a guest swap (d1a 5.92) and sleeps 58% of the time;
the CPU side's thread is 77% busy and is the limit now. Each GE worker is 26-28% busy, about 10
points of it its GE's work (627 M units a second over 8) and the rest waiting.

gwM, `-M` with the workers: clean, but 130.9 swaps a second with atlantis starved (14.6), as
`-M` was in Phase 0 (18 threads on mt_place's 8 logical processors); `-H` stays the default.
gwDv: Phase 2c's build (vk.asm's entry points reworked for the Vulkan thread, which is off) under
the validation layer: clean, and as fast as gwC.
gwP0: the same on the p0 disks (no driver fix): clean, 166.9. gwE: the GEF
conversion on the workers too (gefw.obj): 161.6, inside the runs' spread of gwC (the guest is the
limit), with the pipe thread's work at 2.37 ms a swap and a swap's queue p99 0.41 ms against
0.98. The idle desktop with the workers (gwI, tools/perf/idle.txt): 0.02 host cores, as Phase
0's 0.03 (section 5): the workers sleep.
gwF and gwG: how long an idle worker spins before it sleeps (GW_SPIN; gwE's was 2048). 512:
168.5 swaps a second for 3.13 host cores, atlantis 47.1; 128: 153.1 for 3.47, the pipe thread's
work up to 3.95 ms a swap waking workers that had gone to sleep. 512 is the default from here.
soak1: the 3D load with a 25-minute steady part (tools/perf/soak3d.txt), bbb60b4's build: no error,
hang or panic, 166.6 swaps a second from the programs' start to the kill. Its timeline (`-L`)
filled after about 12 minutes (1 Mi CPU-side and 256 Ki pipe events; 7.5 M dropped), so the
report's per-program rates and queue times for it mean nothing; the window column is left empty.
gwH and gwJ: placement with the GE workers, against the default's 0x5555 (gwF: 168.5 swaps a
second for 3.13 host cores; 11 busy threads on 8 logical processors). 0xffff, both of each core's
logical processors on the 96 MB CCD: 157.8 for 4.69. 0x55555555, one of each core's on both CCDs:
145.6 for 5.03. With more processors the idle workers spin more and share cores with the busy
threads, or sit across the CCDs from them (INFERRED); mt_place's choice stays.

Between runs of one configuration the spread is about 5% (95.3 to 102.3 under `-H` before
19:00). The counters (hZ2 against hZ1) cost nothing that shows. From about 19:00 the GPU was 18%
busy again, as in the afternoon, and the unplaced `-H` load ran 101-103 swaps a second.
"Held to": the placement runs of section 6.

## 2. Where the time goes (2026-11-09 evening)

From the counters (gfx/pstat.asm: "pstat" lines with `-P` and at exit) and the timeline (`-L`,
tools/perf/timeline.py), inside the steady window of the 3D load. `-H`: hc2 and hw2, which agree
with hZ2 to a few percent; `-M`: mZ2.

| | `-H` (hw2) | `-M` (mZ2) |
|---|---|---|
| swaps a second (window) | 99.3 | 100.1 |
| **pipe thread:** running stores | 88.2% | 69.2% |
| ... of which GE runs (sampled, 1 in 17) | 78.0% | 61.5% |
| ... of which the CP and the rest | 10.1% | 7.7% |
| ... presents and screenshots (frame) | 2.4% | 1.5% |
| ... asleep, nothing queued | 9.3% | 29.1% |
| vk_draw, wherever it ran / vk_present | 1.2% / 2.3% | 0.8% / 1.5% |
| **a guest swap:** FIFO stores | 32,789 | 32,737 |
| packets to the GEs | 9,723 | 9,808 |
| GE units (i860 instructions, a pair counting 2) | 4.00 M | 4.05 M |
| units a packet | 411 | 413 |
| GEF words to the raster | 95,776 | 99,757 |
| raster records | 10,822 | 11,295 |
| pipe work | 8.88 ms | 7.08 ms |
| ... GE runs | 7.86 ms | 6.29 ms |
| **GE code's speed:** units a second of GE runs | 509 M | 643 M |
| **CPU side:** MPG accesses a second | 1.66 M | 1.63 M |
| ... their time (sampled), ms a second | 28.2 | 29.0 |
| ... waits for the ring (full) / pipe_sync | 0 / 0 | 0 / 0 |
| **the run loop's thread** (`-H`: the CPUs and devices): the cores' runs | 66.9% | - |
| ... ticks (nodes, io_tick, mpg_service, every round) | 12.1% | - |
| ... host side (input, logs, mpg_tick, gfx_tick, pace) | 4.9% | - |
| ... dev_wait (asleep: every CPU idle, devices on host time) | 12.6% | - |
| **each CPU's thread** (`-M`): running / idle / ahead of the slowest / device lock | - | 6.4-8.8% / 89-92% / 1.5-1.9% / 0.5-0.8% |
| **queue:** a swap's store, queued to run, median / p90 / p99 | 6.6 / 10.1 / 13.8 ms | 4.4 / 6.5 / 9.5 ms |
| swap to its present, median | 0.39 ms | 0.25 ms |
| ideas / atlantis / SolidView, swaps a second | 53.6 / 13.5 / 32.2 | 57.6 / 10.5 / 32.0 |

What this says:
- **The GEs are the pipe.** GE runs are 78% of the pipe thread live and 88% of the offline
  replay. Vulkan is about 3.5% of the pipe thread: a thread of its own for it (review 4.C) isn't
  worth doing.
- **Packets are small:** about 410 units, under a microsecond. GE workers (review 4.A) can't be
  woken per packet; they'd have to take runs of packets, as the review expected if packets were
  small.
- **Under `-H` both threads are near full** (the pipe thread 90%, the CPU side's 87-90%), and
  the GE code runs 21% slower per unit than under `-M`. Under `-M` neither side is full: the
  pipe sleeps 29% of the time and the CPUs' threads are idle 90%. INFERRED: `-H`'s two busy
  threads aren't placed and share a core or its caches some of the time; the review's Phase 1
  item 2 (`mt_place` for `-H`) tests this.
- **The CPU side's bus path is about 6% of its thread, from the callback on**: 4.3 million bus
  callbacks a second, about 14 ns each, 61 ms of each second, the MPG's 29 ms of it (hB1,
  `-H`, build e69ce67e81c93371, sampled 1 in 17). What they are, a second (hB1; hZ3 and hA2 the
  same): RAM 1.96 M writes (the 3-way transfers' start and end partial writes), "other" 1.01 M
  writes (the 3-way triggers), the MPG 451 K writes (FIFO stores), the SBCC 350 K reads and 335 K
  writes (IRIX's spin locks), the IO board 172 K reads, the CPU board's registers 1.7 K, the
  DUARTs 0.5 K. So **the 3-way protocol is two thirds of the bus traffic**, three bus accesses a
  transfer, and the MPG's own FIFO stores a tenth.
- **Leaving translated code for each of those 4.3 million accesses isn't measured** (it needs a
  counter inside the core: Ty's call). That cost, not the 6%, is what FIFO stores staying in
  translated code (review 4.B) would remove. GUESS: at 50-100 ns each it would be 20-40% of the
  CPU side's thread.
- **Under `-H` the run loop's ticks are 12% of the CPU side's thread**: node ticks, io_tick and
  mpg_service after every round, about 5 million idle quanta a second among them.
- **About two DEACT messages a swap**: GEF message 2 (venice.h DEACT, a graphics context
  switch), about 38,000 in a run of about 19,000 swaps, one GEF interrupt each. The PRINTF flood of
  ideas1.mpgtrace (26 a frame) is gone: one PRINTF in a whole run.
- **The retrace sequence register (MPG 0x800)** is read about 15,000 times in a whole run; the
  1,100 reads a swap of 2026-11-01 are gone.

## 3. The offline benchmark

**build/perf/load3d.mpgtrace** (2026-11-09, run trace1: the counters build, `-O -T 8 -Z -g`, the
3D load's boot, login and programs, 40 s of them, tools/perf/trace3d.txt; 2.05 GB). Replayed
with getest, it gives the live run's pipe work exactly: the same 165,531,583 FIFO stores, 51.9 M
packets, 20.50 G GE units and 544 M GEF words. It has no GE error messages (one PRINTF in the
run).

| date | trace | getest build | whole replay | pipe ms a swap (offline) | swaps | note |
|---|---|---|---|---|---|---|
| 2026-11-09 | load3d.mpgtrace | 0c3fd26d92d3d887 | 30.8-31.4 s | **6.08** | 2,701 | the recording's 125-156 s; GE runs 88% of the replay; 395 units a packet |
| 2026-11-09 | ideas1.mpgtrace | 0c3fd26d92d3d887 | 2.03-2.18 s | - | 400 | 8,167 packets and 3.06 M units a frame (375 a packet); GE 1 runs 30% more units than the others (the trace's PRINTF flood) |
| 2026-11-09 | ideas1.mpgtrace | c8f474a7727dc2e1 (bffe867) | 2.00-2.14 s | - | 400 | before the counters |
| 2026-11-10 | ideas1.mpgtrace | 0f99bdc8d6a82f18 | 1.96-2.05 s; GEs on workers 1.04-1.10 s | - | 400 | GETEST_GW: 1.9x |
| 2026-11-10 | load3d.mpgtrace | (the night's builds) | 33.2 s; GEs on workers 15.7 s, 16.2 s with the yielding workers (98438e4b3d114810) | - | 2,701 | GETEST_GW: 2.0-2.1x (whole replay) |
| 2026-11-10 | load3d.mpgtrace | 1d1d482b65cd10e4 | 34.3 s; GEs and the GEF conversion on workers 12.7 s | - | 2,701 | GETEST_GW: 2.7x (whole replay) |
| 2026-11-10 | ideas1.mpgtrace | 1d1d482b65cd10e4 | GEs and the GEF conversion on workers 0.92-0.93 s | - | 400 | GETEST_GW: 2.1-2.2x |

**Pipe milliseconds per swap, offline, is the number that tracks the pipe's work**: 6.08 ms on
load3d.mpgtrace. Live the same work costs 7.1 ms (`-M`) to 8.9 ms (`-H`).

## 4. The RealityEngine JIT cache, live (2026-11-09 evening)

(The cache was deleted on 2026-12-23. `-Z`, here and in other sections, ran without it.)

Its two open checks (review section 4, "Freeze"), on the 3D load:

| run | configuration | cache | result |
|---|---|---|---|
| hcold1 | `-O -T 8 -H`, validation layer with BREAK | emptied | wrote 320+13, 2688+943, 259+12 GE+CP blocks; validation log empty |
| hwarm1 | `-O -T 8 -H` | hcold1's | found 320/320, 2688/2690, 259/259 GE blocks, every CP block |
| mcold1 | `-O -T 8 -M` | emptied | wrote the same three files (CP 931) |
| mwarm1 | `-O -T 8 -M` (the same build: bffe867) | mcold1's | found every block |
| hc2 / hw2 | `-O -T 8 -H`, the counters build | cold / warm | first swap after launch: ideas 2.53 / 2.51 s, SolidView 3.11 / 3.10 s |

All clean through the shutdown, no GE halts. **No steady-state difference** (hZ1 without the
cache 97.8, hwarm1 95.3, within the spread) **and no difference to a program's first frame**
(the guest's own start-up is the 2.5 s). The cache is safe live under `-H` and `-M`, so the
sessions Ty uses no longer need `-Z`.

## 5. Baselines (2026-11-09 evening)

Each program alone, the idle desktop, and one load that fills: tools/perf/ideas.txt,
atlantis.txt, solidview.txt, idle.txt, fill.txt (the 3D load's boot, login, stamps and window,
other programs). All `-O -T 8 -H -Z -L` on the counters build 0c3fd26d92d3d887, 18:55-19:20. The
3D load's hw2 is the last row for comparison. "Pipe busy" is the pipe thread's work and frame
together; "GE speed" is GE units per second of GE runs.

| load | swaps/s | pipe busy | pipe work a swap | GE runs a swap | FIFO stores a swap | GE units a swap | units a packet | GE speed | host cores | GPU |
|---|---|---|---|---|---|---|---|---|---|---|
| idle desktop | 0 | 0% | - | - | - | - | - | - | 0.03 | 7% |
| ideas, 640x512 | 60.0 | 42.8% | 7.04 ms | 6.50 ms | 28,410 | 3.76 M | 374 | 597 M/s | 0.63 | 19% |
| ideas, 1280x1024 (fill) | 60.0 | 40.3% | 6.64 ms | 6.11 ms | 28,410 | 3.81 M | 379 | 637 M/s | 0.54 | 29% |
| atlantis | 60.0 | 25.1% | 4.08 ms | 3.40 ms | 28,118 | 2.05 M | 274 | 619 M/s | 0.56 | 12% |
| SolidView | 57.0 | 48.7% | 8.33 ms | 7.13 ms | 40,696 | 4.77 M | 485 | 673 M/s | 0.95 | 19% |
| the 3D load (hw2) | 99.3 | 90.6% | 8.88 ms | 7.86 ms | 32,789 | 4.00 M | 411 | 509 M/s | 1.79 | 24% |

- **Alone, each program runs at the retrace's rate** (60, SolidView 57) on well under a core,
  with the pipe asleep half the time or more.
- **Together they swap 99 times a second instead of 177** (ideas 53.6, atlantis 13.5, SolidView
  32.2 in hw2), with the pipe 91% busy: the pipe is what the 3D load waits for under `-H`.
- **Mixed, a swap costs the pipe about a quarter more.** At their solo costs hw2's swaps would
  take 700 ms of pipe work a second; they take 882. INFERRED: the context switches (about two
  DEACT messages a swap) and three programs' state in the caches; and the GE code runs 509 M
  units a second mixed against 597-673 M alone.
- **Filling costs the GPU, not the pipe.** ideas at four times the pixels needs no more pipe
  work a swap (6.6 against 7.0 ms) and raises the GPU from 19% to 29%.
- **The idle desktop costs nothing** (0.03 of a core).

## 6. Placement (2026-11-09 night)

`-H` puts two threads near 100% (the CPU side's and the pipe's), and nothing places them. The
host is a Ryzen 9 9950X3D: logical processors 2n and 2n+1 are one core's two SMT threads, 0-15
are the CCD with the 96 MB L3, 16-31 the one with 32 MB. These runs hold the whole process to a
set of logical processors from outside (tools/perf/affinity.ps1, run.sh's `PERF_AFFINITY`): no
code changed. The 3D load, `-O -T 8 -H -Z -L`, counters build 5e09ae2da1f9c69b; GE speed is GE
units per second of GE runs.

| run | logical processors | swaps/s (window) | ideas / atlantis / SolidView | pipe busy | pipe work a swap | GE runs a swap | GE speed | host cores | ms CPU a swap |
|---|---|---|---|---|---|---|---|---|---|
| hZ3 | any (unplaced) | 101.3 | 54.8 / 14.1 / 32.4 | 90.0% | 8.75 ms | 7.70 ms | 517 M/s | 1.79 | 17.7 |
| hA2 | 0xffff: the 96 MB CCD, both threads of each core | 98.6 | 52.9 / 13.4 / 32.3 | 90.3% | 9.01 ms | 7.95 ms | 503 M/s | 1.75 | 17.7 |
| **hA1** | **0x5555: the 96 MB CCD, one thread of each core** | **130.5** | 59.9 / 24.3 / 46.2 | 78.2% | **5.89 ms** | **5.16 ms** | **762 M/s** | 1.63 | **12.5** |
| hA3 | 0x55550000: the 32 MB CCD, one thread of each core | 128.5 | 60.0 / 24.6 / 43.9 | 77.1% | 5.86 ms | 5.25 ms | 745 M/s | 1.59 | 12.4 |

hA3 ran on build e69ce67e81c93371 (the same plus the bus callbacks' timing). `-M` the same way,
`-O -T 8 -M -Z -L` (mt_place's own mask, 0xffff, set again to 0x5555 once its threads ran):

| run | logical processors | swaps/s (window) | ideas / atlantis / SolidView | pipe busy | pipe work a swap | host cores | ms CPU a swap |
|---|---|---|---|---|---|---|---|
| mZ2 | 0xffff (mt_place) | 100.1 | 57.6 / 10.5 / 32.0 | 70.7% | 7.08 ms | 1.53 | 15.3 |
| mA1 | 0x5555 | 109.7 | 60.0 / 13.5 / 36.2 | 65.3% | 5.97 ms | 1.36 | 12.4 |

- **Keeping the busy threads off each other's core is worth 29% more swaps for 29% less host
  CPU a swap under `-H`.** The GE code runs 47% faster (762 M units a second against 517),
  faster than the offline replay (689 M). Every program gains: atlantis 14 to 24 swaps a
  second, SolidView 32 to 46, ideas to the retrace's 60.
- **The L3 doesn't matter** (hA2, the big one with SMT, is unplaced's equal; hA3, the small one
  without, is hA1's). INFERRED: unplaced, Windows often runs the pipe thread and the CPU side on
  one core's two SMT threads, and the GE code (127 bytes of host code a unit, review 1.2)
  suffers most from sharing a core's caches and pipelines.
- **`-M` gains 10%** (its pipe and CPU threads weren't full: the pipe sleeps 35% of the time).
  Placed, `-H` (130) is ahead of `-M` (110): with neither side full under `-M`, something else
  holds atlantis and SolidView back there. GUESS: how soon the system thread delivers the GEF
  interrupts behind the context switches (two a swap).
- So the review's Phase 1 item 2 (`mt_place` for `-H`) is worth more than its 22%, and it has
  to give each busy thread a core of its own, not one L3; `mt_place` for `-M` should give one
  thread a core too (its 0xffff includes both SMT threads).

## 7. Phase 2b, and the translation cache (2026-11-10 morning)

Ty, that morning: "Would you go ahead and do 2b?" (the review's 2b: FIFO stores that stay in
translated code). Branch fifo-2b, from 3e1c3fb. The 3D load as in section 1, the default
configuration; Ty was using the machine, so timed rows wander by a few percent (x2b0, with
counters that cost time, beat the plain baseline x2bb1).

| started | tag | build | what ran | disks | swaps/s, programs to killed | swaps/s, window | host cores | ms CPU a swap | pipe thread | GPU |
|---|---|---|---|---|---|---|---|---|---|---|
| 08:17 | x2b0 | b508a0c467abffc9 | 3e1c3fb + exit counters | p1 | 177.0 | 175.3 | 3.09 | 17.6 | 40.5% | 27% |
| 08:30 | x2b1 | 32f5d4ecc985d8d6 | device stores in translated code | p1 | 168.1 | 167.4 | 3.02 | 18.0 | 38.2% | 26% |
| 08:35 | x2bb1 | d7c8f1b78efdd4d6 | 3e1c3fb (the baseline) | p1 | 170.0 | 167.8 | 3.08 | 18.4 | 39.6% | 26% |
| 08:42 | x2bc | a30b430dc28e21a6 | x2b1 + cause counters | p1 | 174.3 | 173.0 | 3.56 | 20.6 | 45.3% | 26% |
| 08:52 | x2bm | 3141b43331edddd5 | x2bf + cause counters (see below) | p1 | 181.1 | 180.0 | 2.99 | 16.6 | 38.8% | 27% |
| 09:00 | x2bf | ea895ca613f5eb20 | x2b1 + the translation cache fix | p1 | 181.1 | 180.0 | 3.11 | 17.3 | 40.3% | 26% |
| 09:06 | x2bp | 396573b033634d66 | x2bf + a 3-way line published at once | p1 | 181.1 | 179.9 | 2.90 | 16.1 | 37.6% | 26% |

The counters were temporary (never committed): totals in r3k/fast.asm and r3k/r3k.asm, printed
with the pstat lines. x2bm also ran beside a stray emulator for about two minutes (the baseline
exe, started with no arguments by mistake), so its times aren't clean; its counts are.

**Where the CPU side's time went (x2b0, a second in the window):**
- translated code was left 27.2 million times: 8.3 M at stores (6.15 M of them device stores,
  calls of bus_write), 10.7 M at loads (0.67 M device reads), 8.2 M at instructions that aren't
  translated;
- a store's exit, timed from leaving the block to the next block's entry: 28 ns, of which the
  bus callback is about 17 and the timer about 6, so leaving and coming back costs about 5 ns;
- the bus callbacks: 6.8 M, 117 ms of each second; the MPG's 2.9 M of them, about 70 ms.

**2b, device stores in translated code** (r3k/fxjit.asm device stubs, fast.asm fj_bus_write
and fj_after; docs/fast-core.md): a block's store outside RAM, or a partial one while a 3-way
transfer is armed, calls bus_write from the block. x2b1 against x2bb1: the same within the noise
(the CPU side's thread 77.8% and 77.5%). On a loop of 11 instructions with two device stores
(r3ktest -F -J): 1335 M instructions a second before, 2086 M after.

**Why the loads and stores left (x2bc, x2b1's code with counters, a second):** 26.2 M exits: LW
11.1 M, SW 4.4 M, LWC1 2.9 M, SH 2.7 M, SWC1 1.4 M, MFC0 0.9 M, JR 0.9 M, CTC1 0.7 M, MTC0
0.6 M, CFC1 0.4 M. The loads' addresses: kuseg 10.4 M, kseg2 0.6 M; the stores' kuseg 6.7 M, all
in user mode, and none was in the translation cache. 22.3 M of the exits were on CPUs with
Status.TS set. fx_xmap ran 35.7 M times: 32.0 M cache misses, 0.2 M TLB misses. So the cache
was missing, not the TLB: fx_xmap left a translation out of the cache whenever Status.TS was
set, and TS is sticky (the core of that time).

**The fix** (fx_xmap tests the lookup's own result, r3k_tlb_find's r9): x2bm, 7.8 M exits a
second (LW 2.1 M, JR 1.2 M, MFC0 1.2 M, CTC1 0.7 M, SW 0.7 M, MTC0 0.7 M, SH 0.5 M, CFC1 0.4 M),
cache misses 3.9 M. TS is set by 208 lookups in the whole run, all during boot and login (the -P
reports 6 to 15), none in the window: IRIX's UTLB refill handler finding two identical entries
for kseg2 page 0xff9ff (fast-core.md's open item).

**Clean, x2bf and x2bp against x2bb1:**

| | x2bb1 (3e1c3fb) | x2bf (+ the fix) | x2bp (+ a line at once) |
|---|---|---|---|
| swaps a second (window) | 167.8 | 180.0 | 179.9 |
| ideas / atlantis / SolidView | 60.0 / 47.9 / 59.9 | 60.0 / 60.0 / 60.0 | 60.0 / 59.9 / 60.0 |
| the CPU side's thread | 77.5% | 63.3% | 61.4% |
| ... the cores' runs / dev_wait (asleep) | 75.9% / 20.8% | 63.1% / 33.3% | 58.8% / 37.7% |
| ... the cores' time a swap | 4.52 ms | 3.51 ms | 3.27 ms |
| guest MIPS (all CPUs) | 272 | 323 | 320 |
| the bus callbacks, ms of each second | 108.2 | 118.5 | 104.9 |
| ... the MPG's | 65.1 | 68.8 | 58.6 |
| host cores | 3.08 | 3.11 | 2.90 |

- **The load is at the retrace now**: three programs at 60 swaps a second is all their windows
  show. The CPU side sleeps a third of its time, waiting for retraces. From here, CPU time a
  swap is the number that moves, not swaps.
- **The translation cache fix is most of it**: the cores' time a swap 22% down. 2b's device
  stores alone were under the noise; a 3-way line published at once took the MPG's time down
  15% (one xchg a line instead of one a word, gfx/pipe.asm pipe_fifo_n).
- What's left leaving translated code (x2bm): exception returns (JR with RFE in its delay slot),
  COP0 and the R3010's control registers (MFC0, MTC0, CTC1, CFC1), and loads that miss a
  64-entry direct-mapped cache. CTC1 at 0.7 M a second in user mode: GUESS, a library setting
  the rounding mode around conversions.

## 8. All of SPEC (2026-11-10 afternoon)

Ty: "Check the performance of all of SPEC with everything we've done so far." Every SPEC
benchmark once, one copy each: CINT92 (6), CFP92 (14), CPU89 (10), on the 4D/480
(`insane_ip15x8_256`, the default configuration), from fresh copies of the SPEC disks
(`scripts/spec_all.sh`, report `scripts/spec_all_report.py`).
- **The builds:** spb_new is 3770c0d (build id 33feea83c6e5d611: Phase 2b, the translation-cache
  fix and the TS rule). spb_old is 3e1c3fb (d7c8f1b78efdd4d6: Phases 1-2, the morning's `main`).
- **Times:** host seconds between stamps after each benchmark. Each includes about 1.5-2 s of
  shell, copy and drive.py overhead; eqntott runs 2.0 guest s in 2.4 host s.
- **Guest seconds:** the guest's own /bin/time. This machine has no window, so its devices run on
  cycle time and guest seconds measure the work, not the emulator. They match between the builds,
  except matrix300's 95.7 against 98.2.
- **Validation:** every copy's output compared, on both builds.

| suite | benchmark | 3770c0d host s | 3e1c3fb host s | guest s |
|---|---|---|---|---|
| CINT92 | 008.espresso | 4.4 | 4.4 | 74.2 |
| CINT92 | 022.li | 7.7 | 7.8 | 154.6 |
| CINT92 | 023.eqntott | 2.4 | 2.4 | 2.0 |
| CINT92 | 026.compress | 7.0 | 7.0 | 58.3 |
| CINT92 | 072.sc | 7.8 | 7.8 | 124.8 |
| CINT92 | 085.gcc | 12.6 | 12.7 | 164.8 |
| **CINT92** | **total** | **42.0** | **42.1** | 578.9 |
| CFP92 | 013.spice2g6 | 34.5 | 34.6 | 551.0 |
| CFP92 | 015.doduc | 7.1 | 7.1 | 50.2 |
| CFP92 | 034.mdljdp2 | 12.0 | 11.9 | 135.3 |
| CFP92 | 039.wave5 | 17.1 | 17.0 | 275.5 |
| CFP92 | 047.tomcatv | 6.3 | 6.3 | 48.7 |
| CFP92 | 048.ora | 16.0 | 16.0 | 251.8 |
| CFP92 | 052.alvinn | 18.8 | 18.9 | 169.6 |
| CFP92 | 056.ear | 45.3 | 45.4 | 445.4 |
| CFP92 | 077.mdljsp2 | 11.1 | 11.1 | 115.0 |
| CFP92 | 078.swm256 | 46.8 | 46.7 | 306.1 |
| CFP92 | 089.su2cor | 18.2 | 18.0 | 204.7 |
| CFP92 | 090.hydro2d | 22.2 | 22.1 | 242.5 |
| CFP92 | 093.nasa7 | 29.9 | 29.7 | 310.9 |
| CFP92 | 094.fpppp | 36.9 | 37.3 | 212.7 |
| **CFP92** | **total** | **322.1** | **322.1** | 3319.4 |
| CPU89 | 001.gcc1.35 | 6.2 | 6.4 | 48.5 |
| CPU89 | 008.espresso | 4.2 | 4.2 | 73.8 |
| CPU89 | 013.spice2g6 | 34.3 | 34.2 | 565.1 |
| CPU89 | 015.doduc | 6.9 | 6.9 | 49.7 |
| CPU89 | 020.nasa7 | 29.8 | 29.4 | 310.0 |
| CPU89 | 022.li | 7.6 | 7.7 | 154.0 |
| CPU89 | 023.eqntott | 2.9 | 2.9 | 26.9 |
| CPU89 | 030.matrix300 | 12.5 | 13.1 | 95.7 |
| CPU89 | 042.fpppp | 15.2 | 15.2 | 72.7 |
| CPU89 | 047.tomcatv | 6.2 | 6.1 | 48.0 |
| **CPU89** | **total** | **125.7** | **125.9** | 1444.5 |

All 30 in one boot, from the stamps of a first run (spa_new, 3770c0d, with no stamp between the
benchmarks): CINT92 32.6 s, CFP92 298.2 s, CPU89 111.6 s, 442 s in all.

The rate set (`scripts/rate_run.sh TAG insane_ip15x8_256 1`, host seconds between its stamps,
the measure of fast-core.md's speed table):

| run | build | arguments | INT s | FP s |
|---|---|---|---|---|
| r1_new | 3770c0d | (default) `-N` | 15.7 | 29.4 |
| r1_acc | 3770c0d | `-a` (the accurate core throughout) `-N` | 56.5 | 45.0 |
| (fast-core.md, 2026-11-08) | (uncommitted step 3) | `-O -T 2`, inline GO block ends | 15.5 | 29.1 |

- **SPEC didn't move with today's work.** Nothing differs between the builds by more than run noise.
  SPEC never set Status.TS: its boot doesn't put a process in IRIX's fast double-miss mode with
  stale wired slots ([irix-tlb.md](irix-tlb.md#two-identical-entries-for-one-page)). Its device path
  is idle too. So neither the translation-cache fix nor 2b has anything to change here.
- **SPEC hasn't moved since 2026-11-08's page JIT** (15.5 / 29.1 then, 15.7 / 29.4 now). Since then
  the work has been threads and the device path: the pipe and the GEs on threads of their own,
  placement, device stores, the translation cache. A single CPU-bound process uses none of them.
- **Against the accurate core, on the same day:** 3.6x on the rate set's INT part, 1.5x on FP.
  GUESS: FP gains less because an R3010 operation costs about as much on both cores. The page
  JIT's blocks call r3k_fpu_op_regs for each one (fxjit.asm t_fpu), where the accurate core has
  its own inline FP paths.

## 9. The fast-clock fix's cost (2026-11-10 evening)

The fix of [irix-fixes.md](irix-fixes.md#the-fast-clock-and-the-gang-scheduler) starts the fast
clock at boot on the IO3, so CPU 0 takes its 1200 interrupts a second from boot on. One run each,
the default configuration (build 33feea83c6e5d611), the p0 disks against scratch copies of them with
the fix in the kernel (`PERF_DISKS` set to their directory), host time:

| load | disks | swaps/s | SolidView | guest MIPS (cpu0, all) | host cores |
|---|---|---|---|---|---|
| idle desktop (idleP0, idleT2) | p0 | - | - | 0.6, 4 | 0.02 |
| | + the fix | - | - | 4.4, 8 | 0.02 |
| 3D load (l3P0, l3T2) | p0 | 180.0 | 60.4 | 37.3, 321 | 3.12 |
| | + the fix | 180.0 | 60.4 | 40.2, 326 | 3.24 |

- Idle: no host cost to measure (the main thread 1.6% of a core against 1.4%). In the guest the
  fast clock shows: CPU 0 retires 4.4 M instructions a second instead of 0.6, the bus sees about
  1000 more board reads a second (the timer's acknowledgements, INFERRED) and 6.5 K MPG register
  writes a second (about 5 a fast tick; what writes them isn't traced), and GE 0 runs 43 K units a
  second against the others' 1.1 K. IRIX on an IO2 board always ran this way.
- 3D load: both at the retrace cap; 0.12 more host cores is inside this week's run-to-run spread
  (one run each). Swap gaps were a little tighter (median 17.0 against 17.4 ms; not checked
  whether that repeats).

## 10. -M on SGI's files, with the IRIX fixes (2026-11-11 afternoon)

The first build with [irix-fixes.md](irix-fixes.md)'s fixes in memory (build d1ee1694b51cbff0,
uncommitted). The 3D load with `-M` on fresh p0 copies, which have SGI's driver: these runs check
that `venice-deact` holds where only the p1 disks' fixed driver did before. Each run's log had
`venice-deact fixed at 80140dd8; fastclock-boot fixed at 8001b160`. All four ran clean: no
"lightweight deactivation timed out", no panic, no GE halt.

| started | tag | build | arguments | disks | swaps/s, programs to killed | swaps/s, window | host cores | ms CPU a swap | 3rd thread | GPU |
|---|---|---|---|---|---|---|---|---|---|---|
| 13:37 | kfM1 | d1ee1694b51cbff0 | `-M -L` | p0 | 147.3 | 145.9 | 2.57 | 17.6 | 30.1% | 23% |
| 13:43 | kfM2 | d1ee1694b51cbff0 | `-M -L` | p0 | 145.6 | 142.7 | 2.49 | 17.4 | 29.7% | 24% |
| 13:48 | kfM3 | d1ee1694b51cbff0 | `-M -L` | p0 | 145.5 | 143.1 | 2.60 | 18.2 | 30.9% | 23% |
| 13:53 | kfM4 | d1ee1694b51cbff0 | `-M -L` | p0 | 142.6 | 139.6 | 2.47 | 17.7 | 29.2% | 23% |

`-M` stays slower on this load than the default (section 7: 180 swaps a second at the retrace
cap); gwM (section 1, 130.9) was the last `-M` row.

## 11. TLB counters (2026-11-11 afternoon)

Two runs for [irix-tlb.md](irix-tlb.md), from f3b9641 plus temporary counters, never committed.
The counter build was made in a scratch worktree, so `build/` was untouched. They counted:
- exceptions by kind;
- `fx_xmap`'s outcomes;
- TLB instructions by pc;
- in tlbc2, `invaltlb`'s caller.

Both ran the default configuration on fresh p0 copies. The counters cost time, so neither row is a
comparison.

| started | tag | build | what ran | disks | swaps/s, programs to killed | swaps/s, window | host cores | ms CPU a swap | pipe thread | GPU |
|---|---|---|---|---|---|---|---|---|---|---|
| 14:35 | tlbc1 | 0c546c74664faf41 | f3b9641 + TLB counters | p0 | 181.1 | 180.0 | 2.95 | 16.4 | 38.7% | 28% |
| 14:43 | tlbc2 | 9f59ee2f0ed7a17f | tlbc1 + `invaltlb`'s caller | p0 | 181.1 | 180.0 | 2.85 | 15.8 | 37.4% | 27% |

The window, per second, all CPUs (guest 326 MIPS):
- UTLB refills 216,600;
- system calls 43,600;
- TLB writes about 531,000, of which `systrap`'s wired swaps are 261,000;
- 3.68 M misses of the data translation cache on entries the guest TLB held, of which 3.2 M were
  index conflicts.

## 12. The TLB work: a bigger cache, native refills, COP0 in blocks (2026-11-11 evening)

Ty: "Yes, build what you've suggested in order." The options 1-3 that irix-tlb.md proposed
(as built: [irix-tlb.md](irix-tlb.md#what-the-emulator-does)), on branch `tlb-cache`. The builds:

| build | id | what |
|---|---|---|
| `insane_ip15x8_256_base` | d1ee1694b51cbff0 | f3b9641, the baseline |
| `insane_ip15x8_256_dtlb` | 01c1fe476a7e619b | + the 1024-entry hashed data translation cache |
| `insane_ip15x8_256_refill` | 1f8064dccbd499d5 | + IRIX's refills done natively |
| `insane_ip15x8_256_cop0` | 9e5be9fd5ac52638 | + COP0 in translated code |

**The 3D load** (default configuration, fresh p0 copies):

| started | tag | build | swaps/s, programs to killed | swaps/s, window | host cores | the cores' share of the run loop | ms CPU a swap (cores) | CPU side's thread |
|---|---|---|---|---|---|---|---|---|
| 15:23 | dtA1 | base | 181.1 | 180.0 | 2.74 | 56.3% | 3.13 | 58.8% |
| 15:28 | dtB1 | dtlb | 181.1 | 180.0 | 2.63 | 56.5% | 3.14 | 59.2% |
| 15:42 | nrA1 | refill | 181.1 | 180.0 | 2.76 | 57.6% | 3.20 | 60.3% |
| 15:59 | c3A1 | cop0 | 181.1 | 180.0 | 2.74 | 56.6% | 3.14 | 59.5% |

Counters (nrc1: the refill build plus section 11's counters, plus `fx_refill`'s calls): 216,500
refills a second, 216,494 of them done natively; 7 UTLB exceptions a second left to the guest;
0.54 M cache misses on entries the TLB held (3.68 M before), of which 0.12 M index conflicts
(3.2 M before).

**The SPEC rate set** (scripts/rate_run.sh, one copy, interleaved pairs, fresh copies of the SPEC
disks each run, host seconds between the stamps):

| pairs | A | INT s | B | INT s | FP s, A / B |
|---|---|---|---|---|---|
| tca/tcb 1-3 | base | 17.6, 17.1, 18.2 | dtlb | 17.5, 17.8, 17.3 | 31.6, 31.8, 33.5 / 31.2, 32.2, 37.0 |
| rra/rrb 1-3 | base | 18.4, 18.3, 18.3 | refill | 17.7, 16.4, 17.3 | 32.1, 32.5, 32.4 / 31.7, 32.4, 31.5 |
| cca/ccb 1-2 | refill | 17.9, 17.7 | cop0 | 17.7, 17.8 | 32.2, 32.5 / 32.8, 32.8 |

- **The cache:** neither load moved. The conflicts are gone, but a miss on an entry the TLB holds
  costs a TLB search, and most of those misses came from the interpreter's path, not from exits
  out of translated code. INFERRED.
- **Native refills:** SPEC INT about 6.5% faster (18.33 s to 17.13 s, every pair). The 3D load
  stays within its run-to-run spread: it is capped by the retrace, and 216,600 refills a second
  were about 1% of its work.
- **COP0 in blocks:** neither load moved (the 3D load 56.6% against 57.6%, SPEC INT 17.75 s
  against 17.8 s). IRIX's system call path stays in translated code now. The exits that saves,
  about 2 M a second by section 7's counts, are below the 3D load's spread, and SPEC makes few
  system calls.

## 13. The waker (2026-11-26 morning)

The waker became the default on 2026-11-26 (Ty: on by default): a host thread that only wakes
every 250 us on a high-resolution timer while the devices are on host time ([system.md](system.md)
3.7; `-l` turns it off). It made the IP17's desktop at 240 Hz 7-22% faster ([ip17.md](ip17.md) "Speed on
the desktop"). The 3D load with it and without it, pinned to 0x55550000 (`PERF_AFFINITY`), on the
default configuration with `-2`. The batch is build/perf/c62/wake2.sh, and wkv ran first, under the
validation layer with BREAK:

| started | tag | build | arguments | disks | swaps/s, programs to killed | swaps/s, window | host cores | ms CPU a swap | 3rd thread | GPU |
|---|---|---|---|---|---|---|---|---|---|---|
| 2026-11-26 08:12:50 | wkv | c3804813d1c1cdd4 | `-2 -b -L` (validation) | p0 | 397.0 | 385.4 | 5.03 | 13.1 | 12.4% | 60% |
| 2026-11-26 08:42:41 | wk0a | c3804813d1c1cdd4 | `-2 -b -l -L` | p0 | 403.5 | 392.6 | 5.02 | 12.8 | 4.9% | 62% |
| 2026-11-26 08:47:53 | wk1a | c3804813d1c1cdd4 | `-2 -b -L` | p0 | 397.1 | 385.8 | 5.07 | 13.1 | 5.2% | 61% |
| 2026-11-26 08:53:05 | wk1b | c3804813d1c1cdd4 | `-2 -b -L` | p0 | 396.7 | 385.8 | 5.11 | 13.2 | 8.5% | 61% |
| 2026-11-26 08:58:17 | wk0b | c3804813d1c1cdd4 | `-2 -b -l -L` | p0 | 393.8 | 382.8 | 5.08 | 13.3 | 8.9% | 60% |
| 2026-11-26 09:03:29 | wk60l | c3804813d1c1cdd4 | `-2 -l -L` | p0 | 181.1 | 180.0 | 2.74 | 15.2 | 5.8% | 28% |
| 2026-11-26 09:08:41 | wk60w | c3804813d1c1cdd4 | `-2 -L` | p0 | 181.1 | 180.0 | 2.73 | 15.2 | 5.3% | 27% |
| 2026-11-26 09:44:44 | cy4 | c3804813d1c1cdd4 | `-2 -b -L` (cycle counts) | p0 | 401.2 | 389.3 | 5.12 | 13.2 | 6.9% | 61% |

- **No change on this load.** At 240 Hz (`-b`) the CPU thread's run loop spends 90-91% in the cores and
  1.6-2.4% in `dev_wait`, so there is little waiting for the waker to shorten. At 60 Hz the load is
  at the retrace either way.
- **The validation layer's log was empty.**
- **Thread times.** The host cores and ms CPU a swap in the rows above cy4 are Windows' thread times
  (`TotalProcessorTime`). Windows charges them a clock tick at a time, and on the Crimson's bursty
  desktop they came out from a tenth to twice the real work ([ip17.md](ip17.md) "Speed on the
  desktop"). From cy4 on, tools/perf/thr_sample.ps1 reads each thread's cycle count. cy4's 5.12 host
  cores by cycle counts were 5.02 by Windows' times, and its CPU thread's 95.7% of a core sits beside
  pstat's 95.3% busy (cores 90.4%, ticks 1.7%, host side 3.2%). On this busy load the old column was
  close, so the rows above it stand.

## 14. Broadcasts dealt once, and the CP's conversion (2026-11-26)

For shad's broadcasts on the Crimson ([re-threads.md](re-threads.md#the-ges-on-workers) "Broadcasts
dealt once", [ip17.md](ip17.md) "Speed on the desktop"). Two changes:
- `h_conv` switches MXCSR only where a result can round;
- a broadcast of identical packets is one send ring entry, and the workers' completions are in
  rings of their own.

Both reach every load.

**Offline** (getest -t, GETEST_THREAD, GETEST_GW and GETEST_NOLOG, pinned to 0x55550000, the
fastest of three interleaved runs):

| trace | 108aee3 (f820137fff7216ad) | `h_conv` only (73c613aef45410b6) | both (7c7a525fd327f28b) |
|---|---|---|---|
| load3d.mpgtrace | 8.06 s (pipe work 7.86) | 7.27 s (7.07) | **6.98 s (6.78), 1.15x** |
| ideas1.mpgtrace | 0.61 s | 0.59 s | **0.57 s, 1.07x** |

**Live**, the first run of the new pipe code here, under the validation layer with BREAK (log
empty); the host cores and ms CPU a swap are cycle counts:

| started | tag | build | arguments | disks | swaps/s, programs to killed | swaps/s, window | host cores | ms CPU a swap | 3rd thread | GPU |
|---|---|---|---|---|---|---|---|---|---|---|
| 2026-11-26 11:38:01 | dl4v | 71ca2f597e63dc83 | `-2 -L` (validation) | p0 | 181.1 | 180.0 | 2.64 | 14.7 | 9.4% | 28% |

At 60 Hz the load is at the retrace, so this shows that the change runs clean, not its speed.

## 15. The MPG-write activity mark (2026-11-26)

On the IP17 nothing set `g_idle_active`, so `dev_wait` napped the windowed guest every 32,000
cycles however busy it was ([ip17.md](ip17.md) "What held shad"). Now a write to the MPG sets it
on every board (sys/mpg.asm; [system.md](system.md) 3.7), and Ty made that permanent. The R3000
boards' `idle_after` counted those writes already, so this load and its idle desktop should
not change. They didn't:

| started | tag | build | arguments | disks | swaps/s, programs to killed | swaps/s, window | host cores | ms CPU a swap | 3rd thread | GPU |
|---|---|---|---|---|---|---|---|---|---|---|
| 2026-11-26 14:18:27 | dlv2 | 77a5ac45e508a4c6 | `-2 -L` (validation) | p0 | 181.1 | 180.0 | 2.63 | 14.6 | 9.9% | 28% |
| 2026-11-26 14:23:39 | dli1 | 77a5ac45e508a4c6 | `-2 -L`, tools/perf/idle.txt | p0 | 0.0 | 0.0 | 0.02 | - | - | 0% |

- dlv2: the 3D load under the validation layer with BREAK, log empty.
- dli1: the idle desktop, `dev_wait` 98.4% of the run loop, 0.02 host cores as in gwI
  (section 6's era).
- ledger_rows.py now writes `-` for ms CPU a swap when there are no swaps (it divided by zero).

## 16. shad's copies made cheaper (2026-11-26 evening)

shad's frame-buffer copies were 39% of its pipe thread's work
([re-threads.md](re-threads.md#the-ges-on-workers) "Repeated broadcasts", [ip17.md](ip17.md) "Speed
on the desktop"). There were two changes. Both reach every load, and the pipe's output is the same
word for word:
- a run of the same broadcast is one send entry of up to 8 runs, published when the run ends;
- a packet's 32 readback POPs are one CP helper call ([re-cp.md](re-cp.md) "Readback runs").

**Offline** (getest -t, GETEST_THREAD, GETEST_GW and GETEST_NOLOG, pinned to 0x55550000; up to ten
batches, each figure the fastest of five interleaved runs):

| trace | fb2f67a (7c7a525fd327f28b) | now (f1aeecf9554780d0) | fb2f67a with filler (0846801ad9456b39) |
|---|---|---|---|
| sh10.mpgtrace (shad) | 5.01-5.09 s | **4.33-4.37 s, 1.15-1.18x** | - |
| load3d.mpgtrace | 6.98-7.04 s | 7.06-7.14 s | 7.27-7.29 s |
| ideas1.mpgtrace | 0.56-0.57 s | 0.57-0.59 s | 0.58-0.59 s |

The last column is fb2f67a's own source with int3 filler where this change's code grew (461 bytes in
cp.asm, 331 in gework.asm). It was timed in two batches beside the other two builds, where fb2f67a
made 7.00-7.01 s and 0.56 s and this change 7.06-7.11 s and 0.57-0.58 s. The filler build is slower
than the change itself, so the other loads' 1-3% is where the code now lies, not work the change
adds ([re-threads.md](re-threads.md#the-ges-on-workers) "Repeated broadcasts" has what was ruled out
first).

**Live** (build/perf/c62/bcopy.sh, pinned to 0x55550000; fb2f67a's builds against these, two
runs each, interleaved). The 4D/480's 3D load at 240 Hz, after a validation run with BREAK
(log empty):

| started | tag | build | arguments | disks | swaps/s, programs to killed | swaps/s, window | host cores | ms CPU a swap | 3rd thread | GPU |
|---|---|---|---|---|---|---|---|---|---|---|
| 2026-11-26 17:56:21 | dlv3 | 8e107c4ffc81105a | `-2 -L` (validation) | p0 | 181.1 | 180.0 | 2.58 | 14.3 | 4.8% | 30% |
| 2026-11-26 18:35:10 | e5a | 77a5ac45e508a4c6 | `-2 -b -L` | p0 | 393.7 | 380.7 | 4.81 | 12.6 | 6.1% | 64% |
| 2026-11-26 18:40:23 | e6a | 8e107c4ffc81105a | `-2 -b -L` | p0 | 389.5 | 377.4 | 4.80 | 12.7 | 6.0% | 64% |
| 2026-11-26 18:45:35 | e6b | 8e107c4ffc81105a | `-2 -b -L` | p0 | 399.7 | 388.2 | 4.69 | 12.1 | 5.9% | 65% |
| 2026-11-26 18:50:47 | e5b | 77a5ac45e508a4c6 | `-2 -b -L` | p0 | 400.6 | 389.1 | 4.79 | 12.3 | 5.9% | 66% |

Each new run was 0.2-0.9% below the old run beside it, and the second pair ran 2% faster than
the first. Offline the 3D load's trace is about 1% slower (code placement, above); live that is
inside the noise.

The Crimson (tools/perf/run62.sh and report62.py; host times are cycle counts). c5 is fb2f67a's
8b12edf5b6cb4383 and c6 is c9873c01206e77c0. c6v ran first: the whole of load62.txt at 60 Hz
under the validation layer with BREAK. Its log was empty.

| shad | c5 | c6 |
|---|---|---|
| 240 Hz (short62h.txt, `-b`; h5a, h5b / h6a, h6b): swaps a second | 57.3, 57.3 | **67.9, 67.8** |
| the pipe thread's ms a swap | 13.27, 13.15 | 10.71, 10.66 |
| every thread's host ms a swap | 89.65, 89.42 | 71.50, 71.15 |
| host cores | 5.14, 5.12 | 4.86, 4.82 |
| 60 Hz (short62s.txt; b5a, b5b / b6a, b6b): swaps a second | 57.3, 56.8 | 57.8, 58.1 |
| every thread's host ms a swap | 88.22, 89.96 | 72.18, 70.08 |
| host cores | 5.05, 5.11 | 4.17, 4.07 |

At 60 Hz skyfly (58.3 and 59.2 against 58.3 and 59.0) and the three at once (178.6 and 179.4
against 178.3 twice) are at the retrace and didn't change.

## 17. IRIX 6.2's texture copies skipped (2026-11-26 night)

Ty: "Try skipping the GEs' texel loops". The CP and the GEs skip a depth copy's rows, and the raster
stage is told the copy in two words
([irix-fixes.md](irix-fixes.md#depth-copies-into-texture-memory)). It is opt-in: `-J` turns it on
(Ty, 2026-11-27). The runs below were made the day before, when it was the default and `-J` turned
it off. The opt-in builds (the Crimson 49e8902f9d137706, the 4D/480 fd53948334824c4c) differ from
the measured ones only in the two bytes those stores write: the same code, with the flag the other
way round. The pipe's output is the same except the copy chunks, and so are texture memory and
gfxview's screen.

**Offline** (getest -t, the GEs on workers, pinned to 0x55550000, the fastest of five interleaved
runs, two batches; f1aeecf9554780d0 against this change with `GETEST_TCOPY` off and on):

| trace | before | off | skipped |
|---|---|---|---|
| sh10.mpgtrace (shad) | 4.33, 4.35 s | 4.34, 4.33 s | **3.04, 3.03 s, 1.43x** |
| load3d.mpgtrace | 7.06, 7.10 s | 6.92, 6.90 s | 6.88, 6.89 s |
| ideas1.mpgtrace | 0.57, 0.58 s | 0.57, 0.56 s | 0.56, 0.57 s |

The 3D load has no such copies: its 2% is where the code now lies (section 16 found the same
effect the other way).

**Live** (build/perf/c62/btcopy.sh, pinned to 0x55550000). Both validation runs had BREAK and
empty logs. The 4D/480's runs IRIX 5.3, so the hooks are never made there:

| started | tag | build | arguments | disks | swaps/s, programs to killed | swaps/s, window | host cores | ms CPU a swap | 3rd thread | GPU |
|---|---|---|---|---|---|---|---|---|---|---|
| 2026-11-26 22:18:35 | dlv4 | 65717399899337f4 | `-2 -L` (validation) | p0 | 181.1 | 179.9 | 2.56 | 14.2 | 4.8% | 30% |

The Crimson (0c1bd8d9905d258e, against itself with the rows run, `-J` in that build; two runs
each, interleaved; host times are cycle counts). t7v ran first: the whole of load62.txt at 60 Hz
under the validation layer with BREAK, copies skipped. Its log was empty, and shad made 58.5 swaps
a second there.

| shad | rows run | skipped |
|---|---|---|
| 240 Hz (short62h.txt, `-b`; h7ja, h7jb / h7a, h7b): swaps a second | 66.1, 70.1 | **81.2, 77.6** |
| the pipe thread's ms a swap | 10.87, 10.67 | 7.45, 7.45 |
| every thread's host ms a swap | 73.54, 70.65 | 48.47, 47.41 |
| host cores | 4.86, 4.96 | 3.93, 3.68 |
| the pipe thread busy | 71.9%, 74.8% | 60.5%, 57.8% |
| 60 Hz (short62s.txt; b7ja, b7jb / b7a, b7b): swaps a second | 56.1, 57.5 | 57.9, 58.1 |
| every thread's host ms a swap | 74.49, 71.31 | 47.54, 48.21 |
| host cores | 4.18, 4.10 | 2.75, 2.80 |

At 240 Hz shad gains 1.16x, not the 1.43x of its trace. The pipe is no longer busy all the time,
so the guest, the pipe and the retrace in turn set the rate. At 60 Hz, skyfly (59.0, 58.9 / 59.6,
58.4) and the three at once (177.5, 179.0 / 177.4, 177.8) are at the retrace and didn't change.

## 18. The GPU's passes (2026-12-10 evening)

Ty: "We need to move to using specialization constants first to shrink the executable size, and
second to optimize shaders (dead code elimination as an example)." The executable has each shader
once, and raster.comp and the GL triangles have pipelines for records of less than everything
([re-renderer.md](re-renderer.md#specialized-pipelines)). Timing the passes (`gfxview -T`, new that
day) showed two more things to change:
- **bin.comp** gave a draw entry one invocation, which walked a full-screen fill's 5,120 tiles in
  turn. An entry now has a workgroup, whose 64 invocations share its tiles, and the last entry's
  goes first.
- **raster.comp** read all 128 words of a tile's mask at every pixel. It now reads those the
  batch's count needs.

**Offline:** recorded sessions' raster streams drawn by `gfxview -T` on the RTX PRO 6000 (driver
621.01), under the validation layer, its logs empty: the GPU's milliseconds over the whole stream,
61aeacd's shaders against these, the fastest of three interleaved runs (of one or two for qt3, vl4
and vl12). The "all" column also counts the Edges' rows and the texture decodes, which didn't change
(qt3's, about 180 ms through venice JIT and 200 through venice HLE).

| stream | 61aeacd: all | raster | bin | GL | now: all | raster | bin | GL |
|---|---|---|---|---|---|---|---|---|
| shad62, venice JIT | 34.1 | 11.9 | 21.8 | - | **13.4** | 9.1 | 3.9 | - |
| shad62, venice HLE | 33.1 | 10.5 | 21.9 | 0.1 | **12.2** | 7.9 | 3.8 | 0.1 |
| click6, venice JIT | 21.8 | 8.6 | 12.8 | - | **9.0** | 7.5 | 1.1 | - |
| click6, venice HLE | 69.8 | 7.3 | 60.1 | 1.8 | **8.4** | 4.0 | 2.2 | 1.8 |
| wm1 (no GL), either | 13.0 | 3.8 | 8.9 | - | **4.4** | 3.2 | 0.9 | - |
| ideas1, venice JIT | 1114.2 | 754.5 | 346.0 | - | **674.4** | 643.6 | 17.8 | - |
| ideas1, venice HLE | 457.0 | 29.7 | 390.6 | 36.0 | **45.2** | 9.5 | 9.2 | 26.2 |
| gt5 (GLperf), venice JIT | 453.9 | 393.4 | 45.0 | - | **403.6** | 372.2 | 16.1 | - |
| gt5 (GLperf), venice HLE | 118.9 | 48.1 | 60.9 | 8.4 | **63.2** | 42.9 | 11.7 | 7.3 |
| qt3 (SGIQuake), venice JIT | 1749.8 | 684.9 | 883.5 | - | **857.7** | 604.3 | 72.6 | - |
| qt3 (SGIQuake), venice HLE | 941.8 | 46.8 | 477.8 | 214.5 | **423.7** | 16.8 | 17.1 | 192.0 |
| vl12 (multisampled), venice JIT | 1050.7 | 1011.5 | 35.8 | - | **949.5** | 931.3 | 14.7 | - |
| vl12 (multisampled), venice HLE | 6800.6 | 71.7 | 91.0 | 6636.8 | 6703.5 | 42.8 | 28.9 | 6630.1 |
| vl4 (multisampled), venice JIT | 7790.9 | 7638.9 | 95.4 | - | **7169.8** | 7058.2 | 53.3 | - |
| vl4 (multisampled), venice HLE | 6681.7 | 70.2 | 90.7 | 6519.7 | 6597.7 | 43.9 | 29.6 | 6522.9 |

**Live** (2026-12-10, under the validation layer, its logs empty): runs sp1, the Crimson on IRIX 6.2
through venice HLE, and sp2, the 4D/480 on IRIX 5.3 through venice JIT, each the steps of 61aeacd's
run (mem1, mem2): the login, the demos, the shutdown. Their shots match 61aeacd's but for what was
moving and, in sp1, one toolchest icon that older runs through venice HLE miss now and then too
(gt4, rm2, rm4), since it held X's images until the next command, which it no longer does
([re-hle.md](re-hle.md#drawn-at-the-last-word)). With ideas, atlantis and SolidView at 60 frames a
second each on the 4D/480, the GPU was 23% busy, 27-28% in mem2 (nvidia-smi every 2 s, two
minutes).

What is left, not changed:
- **venice HLE's multisampled triangles** are nearly all of vl4's and vl12's time, whatever the
  pipeline. vl12's GL pass takes 6.6 s with the fragment shader interlock and 0.33 s without it,
  when nothing keeps the triangles in order: each waits for those before it that it overlaps, and
  neighbours overlap along the edge they share, as gl.vert grows them (INFERRED).
- **Texture decodes** are nearly half of what is left of qt3 through venice HLE: 39,168 of them,
  5 us each, a barrier after every one.

## 19. The GE translations' places (2026-12-11)

With two races of the GE workers fixed ([re-threads.md](re-threads.md#status)), an exit that gets
linked has up to three `nop`s before it, and a block starts at a multiple of 32 bytes. Offline,
`getest -t` with `GETEST_NOLOG` and the GEs on workers, through venice JIT: the new code against
the old, interleaved runs, the difference in the fastest and in the median:

| trace | fastest | median |
|---|---|---|
| ideas1 | -1.2% | -1.4% |
| bt2 (a boot) | +0.5% | -1.8% |
| click6 | -1.3% | +1.5% |
| shad62 | 0 | -1.6% |
| ep4 | +0.6% | -2.0% |

So it costs nothing that can be measured. Blocks at multiples of 8 bytes took 4 to 6% longer on
the short boot traces, and at 64 about as long as at 32.

## 20. Binning and multisampled shading (2026-12-11)

Ty: "Improve the performance issues noted regarding raster binning and multisample pixel shading."
Section 18 had left venice HLE's multisampled triangles, nearly all of vl4's and vl12's time, and
its timings showed raster.comp's tiles slow where their entries are many.

**Binning and the tiles**
([re-renderer.md](re-renderer.md#the-gpu-batches-each-pixel-owned-by-one-invocation)):
- `raster.asm` `tri_rows` narrows a Tri's box to its corners, rows and columns, widened by half a
  pixel where the corners are sure (in AVX2); before, its rows alone, widened by a row.
- `bin.comp` marks the tiles a Tri's or an Edge's edges reach, not every tile of its box: a
  slanting triangle's box is mostly tiles it has no pixel in, and a batch takes as long as its
  busiest tile.
- `edgerun.comp` narrows an Edge's box to its run of rows in the draw list, for bin.comp and
  raster.comp alike.
- `raster.comp` reads a tile's entries as few times one after another as it can: a read that needs
  the one before it costs about a quarter of a microsecond. The tile's mask becomes a list in
  shared memory; each pixel reads several entries' boxes at once and queues those that hold it;
  the edges of four of those are tested at once, and an entry's words read at once. Before, an
  entry at a time: its box, then its edges, then each word as it was needed. With the rest of this
  list, venice JIT's raster passes take two fifths to a twelfth of afe146a's time (the table).
- A raster.comp pipeline for batches of fills and images alone, with no edges to test.
- The draw buffer is in the GPU's memory, where the host can map it: every pixel of a tile reads
  every entry, and from the host's memory each read the GPU's caches didn't hold crossed the bus
  (gt5's and qt3's passes took 1.2 to 2 times as long).

**venice JIT's multisampling** (raster.comp): a pixel's samples are held from the first record that
needs them to the tile's end (`ms_hold`, `ms_store`), and their average is made when something else
is to read or write the colour buffers (`ms_due`), not after each fragment; a fragment's samples'
depth tests are side by side.

**venice HLE's multisampling** ([re-hle.md](re-hle.md#multisampling)): a multisampled record of
triangles, lines or points is drawn in a render pass of N samples a pixel, at the RE's places
(`VK_EXT_sample_locations`), and the fragment shader interlock is sample-ordered: a fragment waits
only for those before it that have a sample of its own, and two triangles that share an edge no
longer both have fragments at each pixel along it. Inside the interlock it is the length of the
chain of reads and writes that counts, as each fragment of a pile waits for the one before, so it
does the least: the depths' reads before any compare, four samples at a time; the samples written
alone, their average and a tagged pixel's other samples left to `resolve.comp` after the pass. The
device culls the triangles, and `gl_run` sets what a record needs (the pipeline, the scissor, the
culling, the line width, the samples' places) only where the record before had it otherwise.
vl12's GL pass: 6.53 s at afe146a; 0.71 s in the passes of N samples; 0.62 s with the depths
written first, four at a time, and the colours in a loop over the samples that passed (a fragment
behind another writes nothing); 0.58 s with the depths read with no branch, a sample the fragment
doesn't have read as one it has (reading it at the other fragment's place would be a data race,
which Vulkan's memory model leaves the application to avoid). Trial builds, their pictures wrong,
timed alone: with no interlock, or with nothing done after the shading, the pass took 0.27 s, with
an empty interlock 0.36 s. So about 0.27 s of it is the 2.2 million records' draws, a draw each.

**Offline:** recorded sessions' raster streams drawn by `gfxview -T` on the RTX PRO 6000 (driver
621.01), under the validation layer, its logs empty: the GPU's milliseconds over the whole stream,
afe146a's against these, the fastest of two runs each (afe146a's after these, in the same session).
The "all" column also counts the Edges' rows, the texture decodes (qt3's 176 and 193 ms before,
144 and 167 now, the draw buffer read from the GPU's memory) and, through venice HLE, the samples'
averages (25 ms of vl12's and of vl4's).

| stream | afe146a: all | raster | bin | GL | now: all | raster | bin | GL |
|---|---|---|---|---|---|---|---|---|
| shad62, venice JIT | 13.7 | 9.4 | 3.9 | - | **7.3** | 3.8 | 3.2 | - |
| shad62, venice HLE | 12.7 | 8.1 | 3.9 | 0.1 | **7.2** | 3.7 | 3.1 | 0.1 |
| click6, venice JIT | 9.4 | 7.9 | 1.1 | - | **3.9** | 2.7 | 0.9 | - |
| click6, venice HLE | 8.4 | 4.0 | 2.2 | 1.8 | **6.5** | 2.6 | 2.1 | 1.5 |
| wm1 (no GL), either | 4.6 | 3.2 | 0.9 | - | **2.3** | 1.3 | 0.7 | - |
| ideas1, venice JIT | 653.9 | 624.9 | 17.5 | - | **77.3** | 54.2 | 13.4 | - |
| ideas1, venice HLE | 44.9 | 9.3 | 8.9 | 26.1 | **41.0** | 10.2 | 9.2 | 21.5 |
| gt5 (GLperf), venice JIT | 381.0 | 350.9 | 15.7 | - | **63.3** | 42.8 | 11.0 | - |
| gt5 (GLperf), venice HLE | 62.8 | 41.6 | 12.7 | 7.1 | **29.8** | 14.3 | 8.8 | 5.5 |
| qt3 (SGIQuake), venice JIT | 830.5 | 583.5 | 70.8 | - | **353.9** | 145.2 | 64.3 | - |
| qt3 (SGIQuake), venice HLE | 417.0 | 17.0 | 17.2 | 189.4 | **345.6** | 16.5 | 16.7 | 144.4 |
| vl12 (multisampled), venice JIT | 929.5 | 912.5 | 13.8 | - | **298.4** | 284.2 | 10.6 | - |
| vl12 (multisampled), venice HLE | 6605.5 | 43.3 | 28.4 | 6530.7 | **688.2** | 46.3 | 23.3 | 583.1 |
| vl4 (multisampled), venice JIT | 7012.5 | 6905.4 | 51.9 | - | **2191.2** | 2113.5 | 32.9 | - |
| vl4 (multisampled), venice HLE | 6837.3 | 42.0 | 28.6 | 6765.7 | **677.3** | 46.6 | 23.1 | 581.6 |

The whole runs (the replay of the stream and its drawing, `gfxview -q`): vl12 and vl4 through venice
HLE 10.7 s to 4.9 and 4.7 s, through venice JIT 1.0 and 7.2 s to 0.4 and 2.4 s.

**Checked** (offline, under the validation layer with BREAK and sync, logs empty):
- regress.py: 256 checks, none failed, among them "ms two ways" (new: `tools/re/msways.py`, venice
  HLE's multisampled drawing in the passes of N samples against a fragment a pixel, `gfxview -M`).
  A broken stencil write, broken blending or a tagged pixel's colour lost each fails it.
- The frame buffers, every plane, after 24 streams and parts of streams (shad62, click6, wm1,
  ideas1, gt5, qt3, vl12 and vl4), against afe146a's: the same, but vl12's through venice HLE cut
  at a fifth and two fifths. There 67 and 157 pixels of colour buffer 0 differ, by 3 / 4095 at
  most, and 71 and 111 of buffer 1, one by 60: the edges' rounding, the triangles no longer grown.
  vl5's trace cut at four places through venice HLE is nearer to venice JIT's frames at each than
  before: 19, 3, 149 and 243 pixels of buffer 1 differ by 16 / 4095 or more, against 20, 3, 166
  and 272 (measured before the last change to gl.frag's stores, after which the 80 frames of
  venice HLE's blending, logic op, mask and test modes in vl4's two multisampled windows and vl12's
  frames are the same as before it).
- Live in vl13 (2026-12-11, through venice HLE, under the validation layer, its log empty:
  [re-hle.md](re-hle.md#results-live)): ogl's and igl's results vl12's line for line; every shot its
  trace's replay but the login's cursor; the same trace drawn a fragment a pixel (`gfxview -M`)
  differs from the live shots in 12 and 50 pixels of atlantis's and ideas_ogl's windows, by 7/255 at
  most, and its replay and drawing took 10.2 s against 6.2.
- Live in vl14 (2026-12-11, the same script through venice JIT, whose Tris and multisampled pixels
  go through the new binning and raster.comp's held samples; the validation layer's log empty):
  ogl's and igl's results vl11's line for line; every shot its trace's replay but the login's
  cursor.

What is left:
- **The draws:** vl12's GL pass is 2.2 million records, a draw each; with nothing done after the
  shading they take 0.27 s of its 0.58 s (multi-draw indirect would take fewer commands).
- **venice JIT's multisampled triangles:** vl4's raster pass is still 2.1 s.
- **Texture decodes:** 39,168 of them in qt3 through venice HLE, 167 ms, a barrier after each.
- **venice HLE's raster passes** in ideas1, vl12 and vl4 take 7 to 11% longer than afe146a's (0.9
  to 4.6 ms), where venice JIT's take two fifths to a twelfth as long: not looked into.

## 21. The RM type on an RM4 (2026-12-12)

The RM type (`--rmtype`, [re-raster.md](re-raster.md#texture-memory-and-the-rm-type)) made texture
memory's bank a value of the configuration, `recfg.tbank`, where it was a constant: every download
word, bind and texture copy reads it. Offline, `getest -t` with `GETEST_THREAD`, `GETEST_PUB`,
`GETEST_GW` and `GETEST_NOLOG`, on an RM4, two builds laid out alike (int3 before each top-level
label until every label has one address in both, each module's sections padded to one size): main's
80b3370 and the same with the RM type. Pinned to 0x5555, the first CCD (0x55550000 was in use), the
order alternating; the second build against the first, in the fastest run and in the median:

| load | runs each | fastest | median |
|---|---|---|---|
| load3d, venice JIT | 5 | +0.2% (7.01 s) | +0.5% |
| load3d, venice HLE | 15 | -0.1% (1.60 s) | +0.4% |
| ideas1, venice JIT | 15 | -0.3% (0.57 s) | +0.1% |
| ideas1, venice HLE | 15 | +1.5% (0.177 s) | -1.1% |
| sh10 (shad), venice JIT | 5 | -0.4% (4.72 s) | +0.1% |
| qt3 (SGIQuake), venice HLE | 15 | -0.7% (0.72 s) | 0.0% |

So it costs nothing that can be measured. The two builds' results hash the same (ideas1 through
both), and the regression passes as before.

## 22. The Crimson's store mark (2026-12-12)

Ty: "Yes, fix it here". On the IP17 a run with any store, or with an exception taken, now keeps the
guest from napping (`ip17_after`, the R4000 core's `r4k_t.wrote`: [ip17.md](ip17.md) "What held
shad", [r4k.md](r4k.md)). An acknowledgement of timer 0 from the boot PROM now leaves the 8254 on
cycles (`t0_ack`). The runs covered the whole of tools/perf/load62.txt at 60 Hz under the
validation layer with BREAK (tools/perf/run62.sh, pinned to 0x55550000), one run each, and both
logs were empty. First came main's 87d97e1 (nap0, 1cecbf0c8b403097, 21:05), then the change
(nap1b, ecef7dbf586b819c, 21:32). A run of the change without `t0_ack` before them (nap1,
dd49222abc904db9) stopped at the PROM's "Time out waiting for Timer0".

| window | swaps/s nap0 | swaps/s nap1b | MIPS nap0 | MIPS nap1b | host cores nap0 | host cores nap1b |
|---|---|---|---|---|---|---|
| idle desktop | 9.6 | 11.6 | 45.9 | 50.5 | 0.05 | 0.04 |
| ep | 48.3 | 47.6 | 81.2 | 84.8 | 0.21 | 0.19 |
| skyfly | 53.5 | 54.0 | 38.0 | 46.5 | 0.15 | 0.16 |
| atlantis | 53.6 | 54.1 | 53.6 | 58.5 | 0.32 | 0.31 |
| ideas | 48.4 | 47.9 | 41.0 | 77.7 | 0.21 | 0.20 |
| shad | 48.4 | 50.2 | 69.8 | 80.0 | 0.35 | 0.38 |
| perfly | 48.9 | 48.1 | 44.4 | 55.2 | 0.22 | 0.21 |
| the three at once | 145.3 | 143.2 | 111.4 | 118.5 | 0.63 | 0.61 |

- From the start, the login screen came at 46 s instead of 88 s, the desktop at 68 s instead of
  112 s, and the shutdown at 498 s instead of 547 s. The PROM, sash and the kernel's start no
  longer nap: the 8254 stays on cycles until IRIX's clock starts.
- CPU 0 ran 85.7 G cycles (174 M a second) against 56.4 G (104 M a second).
- The idle desktop stayed at 0.04-0.05 host cores, and every window's host cores are within one
  run's noise. So are the swap rates, which the 60 Hz retrace holds. The guest ran more
  instructions a second in every window for the same host time (ideas 41.0 to 77.7 MIPS).
- nap1b skipped 41 presents for want of a free swapchain image, nap0 none (not looked into).
- The CPU-only work that napped, timed by the sgironwail port on the same two builds: one boot a
  run, alternating old and new (its runs m5napo1, m5napn1, m5napo2 and m5napn2, 22:11-22:36, steps
  irix/tools/steps/m5_nap.txt), the game at 640 x 480 in a window, validation logs empty:

  | | 87d97e1 | the change |
  |---|---|---|
  | demo1 timedemo, frames a second | 55.0-55.8 | 59.9-60.0 |
  | demo3 timedemo, frames a second | 53.8-53.9 | 60.0 |
  | a map's load, "Using protocol" to the first frame | 8.3-9.3 s | 0.58-0.67 s |
  | binding 200 textures again, a texture | 42.6-42.9 ms | 0.73-0.75 ms |
  | demo1's frames, CPU work on average | 7.2-7.3 ms | 1.3-1.4 ms |
  | demo1's frames with 500 particles or more | 17.6-17.9 ms | 2.0-2.1 ms |
  | demo3's frames, CPU work on average | 9.1-9.2 ms | 1.4-1.5 ms |
  | from the start to a shell, the game unpacked | 93 s | 34 s |
  | the whole run | 390 s | 249 s |

  60 frames a second is the retrace's rate. In the port's profiles (`-z`, one run each) about 70%
  of the old build's samples in the loads, the frames and the texture pass were naps, which went
  on mid-work; none of the new build's waits there went on in game or GL code. The guest's own
  times of its CPU work now follow the host's speed ([ip17.md](ip17.md) "What held shad").

## 23. One executable for every machine (2026-12-14)

Ty: "So after this, there should only be one insane.exe for everything." The board's own modules
are assembled once for each board, and the shared ones read the machine's configuration at run
time and reach the board through thunks ([system.md](system.md#2-one-executable-for-every-machine)).
Two A/B runs, commit f83d5c4's executables against the one executable (branch one-exe, build
c6df4d5f6b6ed20f), each benchmark's fastest run:

- **Four of SPEC CINT92's benchmarks, one copy on one IP15 CPU** (`--system IP15 --num-cpus 1`,
  128 MiB, against f83d5c4's `insane_ip15x1`, build a159d8ce018ccb95; `spec_rate.sh 1` with
  008.espresso, 022.li, 023.eqntott and 026.compress, host seconds from `rate-start` to `int-end`;
  three rounds 17:41-17:43, the builds taking turns, pinned to 0x55550000; every benchmark ok):
  13.1, 13.5 and 13.3 s against 13.1, 13.4 and 13.2 s. The fastest is 13.1 s on both.
- **SPEC CPU95 on the IP17** (`--system IP17` against f83d5c4's `insane_ip17`, build
  bf1185c4e0894a7a; tools/spec95/abrun.sh, three rounds, tags oe17o and oe17n, pinned to
  0x55550000): geometric mean x0.999 over 18 benchmarks. Sixteen are within 2%; ijpeg (0.6 s
  against 0.7 s) and wave5 (1.2 s against 1.1 s) differ by a tenth of a second. Every benchmark
  validated, and the guest's work per run (`now`, `instret`) agreed to about 0.1%.

## 24. The Crimson's programs that store nothing (2026-12-16)

Ty: "Go ahead". A program that computes for 32,000 cycles without a store no longer naps, unless it
goes in circles ([ip17.md](ip17.md) "A program that only looks"). The runs are of private builds of
7a66b44 with the new rule, counters and a switch between the rules, so both ran in one executable.
IRIX 6.2, a copy of the master disk, written to memory only.

**On the serial console** (128 MiB, the X server stopped, the devices on host time, which such a
build can do without the window), seconds of the guest's clock. "Old" is two runs (builds
6a3027bd1e305622 and a8f0532f2f4ced5b, 08:38 and 08:54), "new" one (a8f0532f2f4ced5b, 08:56), "no
naps" one (6a3027bd1e305622, 08:41). The loops are a C program's (`cc -O2`), the tools IRIX's own on
a file of 21 MB:

| | old | new | no naps |
|---|---|---|---|
| 4 MB of words added up, 60 times | 3.79, 3.89 | 0.046 | 0.046 |
| the same with a store for each word, 300 times | 0.36, 0.35 | 0.36 | 0.36 |
| a linked list of 131,072 entries gone through, 100 times | 1.69, 1.54 | 0.040 | 0.039 |
| 31 M passes of integer arithmetic in registers | 3.32, 3.20 | 0.033 | 0.031 |
| 42 M passes of floating-point arithmetic in registers | 2.95, 2.68 | 0.072 | 0.068 |
| `egrep -c` for a word that isn't there | 0.55, 0.53 | 0.16 | |
| `perl -ne` with the same pattern | 0.17, 0.12 | 0.07 | |
| host cores, IRIX idle, 10 s | 0.034-0.040 | 0.035-0.041 | 1.00 |

`sum`, `cksum`, `wc`, `grep`, `fgrep`, `cmp`, `strings`, `od`, `compress`, `nm /unix` and `cc` took
the same under both: they store often enough. On IRIX 5.3 (`--system IP15`, fast core, its rule
unchanged) the first two rows take 0.063 and 0.60 s, and IRIX idles at 0.034 cores.

**On the desktop** (`-G -2 --hle --mem 256`, 60 Hz, `guest` logged in at the login screen, under the
validation layer with BREAK, pinned to 0x55550000, build 4ce546067b711b8d, 09:09-09:29), every log
empty. One session a rule, then one in which the rules took turns every 4 s:

| | old: host cores | swaps/s | new: host cores | swaps/s |
|---|---|---|---|---|
| idle desktop, 2 x 15 s | 0.033, 0.037 | | 0.039, 0.040 | |
| idle desktop by turns, the median of 12 | 0.0385 | | 0.0391 | |
| ep | 0.162 | 60.0 | 0.187 | 60.0 |
| skyfly | 0.150 | 60.0 | 0.162 | 60.1 |
| atlantis | 0.323 | 59.9 | 0.326 | 60.0 |
| atlantis by turns, the median of 6 | 0.344 | 60.0 | 0.321 | 60.0 |
| ideas_ogl | 0.210 | 60.0 | 0.211 | 60.0 |
| shad | 0.398 | 60.0 | 0.365 | 60.0 |
| shad by turns, the median of 6 | 0.377 | 60.0 | 0.394 | 60.0 |
| perfly | 0.218 | 59.9 | 0.228 | 60.0 |

- By turns, the CPU thread of the idle desktop takes 0.0307 cores under either rule: no program there
  runs for 32,000 cycles without a store, so the rules have nothing to differ in. The differences
  between the sessions are noise.
- 1,500 files that `cp` writes into a folder whose window is open: the desktop has drawn them 8.8 s
  after the start under the old rule and 8.4 s under the new one. It computes for 32,000 cycles
  without a store about 57 times a second, and the old rule's naps there were 3.8% of the time.
- atlantis and shad do so 15-30 times a second, in IRIS GL's `gl_waitrdata`, and the old rule's naps
  there were 0.5% of the time at most. The other four never did, and no program went in circles.

**The finished build** (96b4904cf87b0b30) against 7a66b44 (61f49955de143423), one session each on the
same desktop with B2R's own network link and a shared folder (`--share`), 09:43 and 09:49, logs
empty:

| | 7a66b44 | finished |
|---|---|---|
| idle desktop, host cores, 3 x 15 s | 0.039, 0.039, 0.039 | 0.044, 0.046, 0.039 |
| the five loops of the first table's order, seconds of the guest's clock | 3.25, 0.37, 2.11, 2.99, 2.45 | 0.048, 0.37, 0.041, 0.032, 0.070 |
| 902 files and folders dropped into an empty folder's window | 8.3 s | 8.3 s |
| 3,000 files dropped into an empty folder's window | 100.4 s | 67.3 s |

The finished build's first two idle figures aren't the rule's doing: the private build with the rules
by turns in the same setup (09:55, 14 times 4 s each) has medians of 0.0391 cores under the old rule
and 0.0390 under the new one.

## 25. The pipe's arrays apart (2026-12-17)

Ty: "my opinion is that struct offsets should never be larger than 16-bits." `pipe_t` is 47 KB now
and its 81 arrays follow it
([re.md](re.md)). The runs are
of e4236b7 (build e45136a060a01345) against the new layout (build 376a99c6d25e36a8), taking turns.

**Replays**, `getest -t` as B2R runs the pipe, pinned to 0x55550000, seconds, the fastest of 9
(venice JIT's of 5, its GEs on threads of their own), at 12:31:

| replay | as made: old | new | in batches: old | new |
|---|---|---|---|---|
| load3d, venice HLE | 1.837 | 1.824 | 1.605 | 1.619 |
| vl12, venice HLE | 0.866 | 0.866 | 0.801 | 0.814 |
| ideas3, venice HLE | 0.469 | 0.459 | 0.370 | 0.372 |
| load3d, venice JIT | | | 7.162 | 7.071 |
| vl5, venice JIT | | | 3.307 | 3.257 |
| ideas1, venice JIT | | | 0.571 | 0.547 |
| shad62, venice JIT | | | 0.194 | 0.183 |
| wm1, venice JIT | | | 0.146 | 0.131 |

**Venice HLE** is as fast as before, as far as this can tell. The first build with the arrays apart
has the same code for it, 16 bytes further on, and its data at the same places. That alone is worth
2-3%: where the last build has the code, all three replays below take longer than e4236b7's, and 16
bytes further on two of them take less. Seconds, all on one thread, the fastest of 9 (12:59):

| replay | e4236b7 | the arrays apart | the same, 16 bytes further on |
|---|---|---|---|
| load3d | 2.379 | 2.434 | 2.388 |
| vl12 | 1.135 | 1.140 | 1.118 |
| ideas3 | 0.530 | 0.538 | 0.524 |

- What the pointers add: on load3d in batches the pipe's thread retires 0.2% more instructions and
  makes 4.9% more accesses to the L1 data cache (AMD uProf, 12:49, two rounds of each build). An
  array's address is loaded where `lea` computed it, by the samples 720 million times in the run:
  two thirds of them in `put_vertex`, then in the ring's loop and `cmd_start`.
- Those three were taken out in a build that isn't kept: the ring's address in a register,
  `cmd_words` in `pipe_t`, the vertex's place in one `lea`. It retires 1.4% fewer instructions than
  e4236b7 and has half of the extra accesses, and is no faster (12:55, fastest of 12).
- The arrays' places don't matter either: a gap of 1, 5 or 13 cache lines before each (11:57,
  fastest of 16), or the record in hand (`grec`) at the start of a page (12:47, fastest of 9).

**Venice JIT** is faster, the short replays most, for one cache line. The first build with the
arrays apart (ba95c0bd3e30c114) took up to 9% longer on them, and only with the GEs on threads of
their own. The 64 KB between the JIT's `hash` and the translator's variables were gone, and their
line changed hands at each entry to kept window code. Milliseconds, fastest of 15 (12:11, in
batches):

| replay | e4236b7 | first build | a line apart | without `t_wgen` | and the misses unwritten |
|---|---|---|---|---|---|
| shad62 | 192.8 | 204.6 | 190.8 | 187.2 | **179.4** |
| ideas1 | 566.3 | 572.6 | 559.5 | 554.4 | **548.7** |
| wm1 | 141.5 | 153.8 | 140.0 | 135.3 | **130.3** |
| vl5 | 3,291 | 3,277 | 3,247 | 3,256 | **3,258** |

The last column is what is built: entering a kept block writes nothing that the GEs' threads share
([re-ge.md](re-ge.md#chaining-kept-window-code-and-the-output-stores)).

**SPEC CPU95 on the Crimson,** for `r4k_t`, whose translation cache is its last field now (`--system
Crimson`, build ba95c0bd3e30c114, test inputs, three rounds at 11:40 by turns, pinned to 0x55550000,
every benchmark ok). The fastest runs: go 13.04 s on both, vortex 8.74 and 8.79 s, turb3d 3.34 and
3.44 s. The stamps come in steps of 0.1 s.

**Memory.** Page faults and working sets are the same. `getest` commits 478 MB in place of 583, as a
test program has only the arrays of the modules in it.

## 26. The Onyx's TLB refills done natively (2026-12-17)

IRIX 6.5's refill handler, utlbmiss and utlbmiss2, done by the emulator
([ip19.md](ip19.md#its-tlb-refills-done-natively)). SPEC CPU95 on the Onyx, one CPU, test inputs,
all 18 benchmarks, pinned to 0x55550000, main's build of 3321213 (d69659dc17685d12) and the native
refill's (bd04987da340e712) by turns, three rounds: the fastest totals 67.72 and 64.58 s, 4.6% less;
147.vortex 10.97 to 9.42 s, 125.turb3d 7.81 to 6.64 s, the rest within 5%. Every benchmark
validated.

## 27. The R4000 core's blocks for one thread (2026-12-18)

The host threads of 2026-12-17 (commit 3321213) made every block of the R4000 core for threads:
NOPs before each patched jump, three prefixes on a soft block's entry, a direct call's records as
data in its own code, a locked count of a pc's runs. One CPU on one thread lost 1.3%.
Since 2026-12-18 the blocks made while the context has no threads leave all of that out
([r4k.md](r4k.md#host-threads)). Pinned to 0x55550000, the builds by turns, three rounds, the
fastest of three:

- **The Onyx**, one CPU, SPEC CPU95's 18 benchmarks at test size: main's build of cc5c077
  62.02 s, the change 61.43 s (-1.0%; the sum of each benchmark's fastest 61.96 and 60.92 s,
  -1.7%), each of the change's runs faster than each of main's.
- **The Crimson**, the 18 of `tools/spec95/abrun.sh`: 0aa0a3d's build, the last before the
  threads, 51.0 s, the change 50.8 s. In an A/B of the change's first step, main's build took
  51.5 s against 0aa0a3d's 51.1.
- **The 4D/480**, SPEC CINT92's rate set at one copy on one CPU: 0aa0a3d's build 12.98 s, the
  change's first step 13.09 s, within the runs' spread (the R3000 core hasn't changed).

Every benchmark validated.

## 28. The CPUs on threads by default (2026-12-18 and 19)

A host thread per CPU became the default on the Onyx and the Power Series. What it took was not
computing speed, which the threads had, but everything that waits: processes for each other, programs
for the graphics, system calls for a lock. All of it headless (`-G ... --no-display`, no Vulkan),
every disk copy-on-write, the devices on the host's time, unpinned but for `mt_place`. The Onyx's
figures are in [ip19.md](ip19.md#threads).

**Waits on the 4D/480** (8 CPUs, 256 MiB, IRIX 5.3's desktop logged in). A test program of seven
parts and X's tools, microseconds each unless said; two rounds. "k" are the builds in order:

| | k1: one thread | k2: threads | k3 | k6 | k8 |
|---|---|---|---|---|---|
| what was new | - | stores gathered, no skew bound, messages at once | the system thread first, CPUs give way | the SBCC's locks without the device lock | idle threads without timers, a disk's start ends the wait |
| idle, % of a host core (12 s) | 2.4 (1.3 earlier) | 3.3 | 4.4 | 3.3 | 2.5 (k7: 2.1) |
| two processes in turns: pipes / semaphores | 25 / 25, 20 | 20 / 20 | 20, 25 / 20, 25 | 15, 20 / 15, 20 | 20 / 20, 15 |
| a ring of 8, once round | 125, 150 | 100 | 100 | 100 | 75 |
| a question to 4 / 7 servers at once | 420 / 660, 680 | 140 / 220, 240 | 160 / 240 | 100 / 140, 160 | 100 / 140 |
| `fork` / `fork` and `exec` | 400 / 1,000 | 200 / 1,000 | 200 / 1,000 | 200, 133 / 833, 1,000 | 200 / 1,000, 834 |
| 4 / 8 children that compute | 6,500 / 13,000, 11,500 | 2,000 / 3,000 | 2,000 / 3,000, 3,500 | 2,250 / 3,000 | 2,000 / 2,500, 3,000 |
| a block read of the raw disk | 133, 100 | 533 | 500 | 500 | 33 |
| a system call, with 1 / 4 / 8 processes calling | 4 / 18 / 39 | 4 / 17 / 52, 48 | 4 / 18 / 72 | 4 / 3, 4 / 4 | 4 / 4, 3 / 4 |
| `xlsfonts`, s | 1.71, 1.76 | 1.71, 1.59 | 1.67, 1.56 | 1.58, 1.54 | 1.55, 1.54 |
| `xwininfo -root -tree` / `xprop`, ms | 43 / 12 | 37 / 9.3 | 37 / 10 | 29 / 8 | 31, 30 / 8 |

The same with 8 processes computing beside it (k2's isn't comparable: IRIX's clock went at 0.4 of the
host's, as the system thread got a processor every 10 ms):

| | k1 | k3 | k6 | k8 |
|---|---|---|---|---|
| two processes in turns, through pipes | 60 | 20 | 15 | 15 |
| a question to 4 servers | 1,380 | 180 | 180 | 200 |
| 4 children that compute | 23,500 | 3,500 | 3,250 | 3,500 |
| a block read of the raw disk | 3,733 | 3,933 | 3,867 | 4,033 |
| a system call with 8 processes calling | 38 | 51 | 6 | 7 |
| `xlsfonts`, s / `xwininfo -root -tree`, ms | 7.44 / 171 | 1.86 / 65 | 1.83 / 49 | 1.80 / 36 |

The disk's 4 ms there are IRIX's own: the process waits for a turn on a CPU, on one thread too.

**The 3D load** (SolidView's animation beside ideas and atlantis) on the same machine, frames a second
of SolidView's over 25 s, the retrace at 60 Hz and at the desktop's 240 (`-b`):

| run | build | threads | retrace | frames a second | stores to the pipe a second |
|---|---|---|---|---|---|
| p1 | before this work | one | 60 Hz | 58.3 | 5.89 M |
| p2 | before this work | one a CPU | 60 Hz | 58.4 | |
| p3 | before this work | one | 240 Hz | 109.3 | 15.41 M |
| p4 | before this work | one a CPU | 240 Hz | 102.0 | 11.35 M |
| q1 | stores gathered | one a CPU | 240 Hz | 222.4 | 16.87 M |
| q2 | k2's | one a CPU | 240 Hz | 240.6 | 21.95 M |
| q3 | k8's | one a CPU | 240 Hz | 237.2 | 19.92 M |

On the same boots, seconds of the guest's for 100 × `/bin/true`, a `find` of `/usr/lib`, 10 ×
`xwininfo -root -tree` and an `ls -lR` of `/usr/lib/X11`: one thread 0.09, 0.06-0.07, 0.41-0.43, 0.05;
threads before 0.08, 0.22, 0.38, 0.09; threads now (q3) 0.08, 0.06, 0.29, 0.05.

**SPECrate** (N copies at once of seven SPEC92 benchmarks, `scripts/guest/spec_rate.sh`) on the same
machine, the devices on the host's time, every copy's output validated. "Both" is host seconds for
the integer and the floating-point part, with the copying of their folders; below, the guest's
seconds for each benchmark (eqntott's are too short for a run of it: INFERRED, its results were in
its folder already):

| run | build | threads | copies | both | espresso | li | eqntott | compress | tomcatv | alvinn | doduc |
|---|---|---|---|---|---|---|---|---|---|---|---|
| rs1o | now | one | 1 | 42.5 | 1.95 | 5.15 | 0.13 | 3.93 | 3.87 | 16.83 | 4.79 |
| rs1t | now | one a CPU | 1 | 38.8 | 1.79 | 4.66 | 0.10 | 2.42 | 3.61 | 16.14 | 4.33 |
| rs8b | 186ffee | one a CPU (`-M`) | 8 | 75.0 | 3.16 | 7.10 | 0.83 | 6.36 | 4.62 | 19.92 | 6.94 |
| rs8t | now | one a CPU | 8 | 44.6 | 1.85 | 5.06 | 0.15 | 3.26 | 3.85 | 17.16 | 4.76 |
| rs8n | now, the same placement | one a CPU | 8 | 44.0 | 1.79 | 5.16 | 0.15 | 3.22 | 3.71 | 16.99 | 4.48 |
| rs8m | now, on all 16 cores | one a CPU | 8 | 45.6 | 1.82 | 5.20 | 0.19 | 3.45 | 3.93 | 17.24 | 4.81 |
| rs4m | now, on all 16 cores | one a CPU | 4 | 41.8 | 1.76 | 4.91 | 0.13 | 2.55 | 3.99 | 17.09 | 4.59 |

So 8 copies on 8 CPUs take 13 to 15% longer than one. The 8 CPUs on one logical processor of each of
the 16 cores, in both L3s, are no faster than on the 8 cores of one L3, so `mt_place` stays as it was
for this machine (2026-12-19). INFERRED for before: the skew bound held every CPU to
the pace of the slowest, and the integer programs, which make more system calls, waited for the device
lock.

**The Onyx's placement and its waiting programs** (2026-12-19; 24 CPUs, IRIX 6.5.22 before its desktop,
a program of N processes that compute for a set time each and then wait for the last in a loop that
reads a word). How many times one process's work they do together, with pieces of 1 ms:

| processes | 2 | 4 | 8 | 12 | 14 | 16 | 17 | 20 | 23 |
|---|---|---|---|---|---|---|---|---|---|
| Windows places the threads, a waiting CPU parks | 1.3-2.0 | 2.7 | 4.8-5.4 | 7.7 | 8.1-8.3 | 9.2-10.2 | 9.8-10.1 | 11.5-11.8 | 13.1-15.6 |
| placed, and a waiting program's CPU keeps its thread | 1.98 | 3.9-4.0 | 7.6-8.0 | 11.0-11.7 | 12.9-13.4 | 14.3-14.9 | 10.6-11.0 | 12.3-12.8 | 13.9-14.6 |

From 17 on two threads share a core's two logical processors, where each gets some two thirds of
it. One process more than cores therefore costs more than it adds: all wait for the slowest pair.

**gcc** (SPEC CPU95's, 1 / 12 / 24 copies at once on the Onyx), seconds: 1.81 / 2.82 / 3.78 before the
placement and 1.41 / 2.01 / 3.27 with it. **The idle desktop** there: 2.32% of a host core before,
1.69 now (one thread: 5.69). **The Crimson's idle desktop** (IRIX 6.2, one CPU, 14.8 s): 6.26% of a
host core before, 1.80 now (3.28, then 2.85, on the way).

**What a store of some of a word's bytes costs** (2026-12-19, ticks a store on the host, the same word
again and again, no emulator): read, change and write back 2.35; a byte-masked store 2.67; one or two
plain stores of the right sizes 2.5 to 3.9. With the word read back at once: 3.1, 15.2, and 3.4 to
14.4, as the host can't forward such a store to the load.

What the fixes of 2026-12-19 cost (the byte-masked stores and the fences:
[cpu-threads.md](cpu-threads.md) "What the CPUs share") doesn't show: gcc on the Onyx 1.41 / 1.91 /
3.27 s with them and 1.41 / 1.96 / 3.22 without, by turns; eight SPECrate copies on the 4D/480 44.3
host seconds against 44.0 to 44.6.

**IRIX's clock on cycle time** (`-M` without a window, or with `-f`; 4D/480, 8 CPUs; 1, 4 and 8
processes that each run the same 60 million loops), seconds by `gettimeofday`: one thread 7.92 /
7.94 / 7.94; threads before this work 2.07 / 6.76 / 7.93; the same once CPU 0 no longer moves past a
tick that is due 7.81 / 7.91 / 7.92, and 7.88 / 7.89 / 7.93 once a CPU's timers were brought up to
date only when due ([cpu-threads.md](cpu-threads.md) "Time").

**Reads of a disk** (2026-12-19; IRIX 5.3's raw disk with `dd`, the 4D/480 on the host's time). A
transfer's copy into RAM, which turns the bytes of each word round, takes 1.1 us for 64 KB; it was
43 ([ioboard.md](ioboard.md) "SCSI DMA"). Microseconds a read of

| | 512 bytes | 4 KB | 64 KB | 256 KB |
|---|---|---|---|---|
| with threads | 40 | 43 | 70 (936 MB/s) | 220 (1,192 MB/s) |
| on one thread | 35 | 38 | 80 (819 MB/s) | 250 (1,049 MB/s) |

**Computing beside such reads**, 8 processes on the 8 CPUs, millions of rounds of a loop in the same
time, two runs each: alone 25.9 and 26.0 before the second place for busy threads
([cpu-threads.md](cpu-threads.md) "Threads", "Placement"), 25.8 and 25.9 since; beside an endless
read of the raw disk 24.3 and 23.9 before, 25.6 and 25.6 since. The reads beside them 12 and 16 MB/s
before, 15 and 12 since. Of IRIX's clock ticks beside them some 1.6% were lost before and none
since.

**One slow copy in a hundred** (2026-12-19). Eight copies of SPEC92's doduc at once on the 4D/480,
over and over: of 272 the middle one took 4.43 s and one 5.44, and SPECrate's doduc, which waits for
the last of eight, 4.5 to 5.5. Nothing else ran on the host, and IRIX had nothing else to do. A
build that wrote down each CPU's instructions four times a second showed the slow copy at four
fifths of the others' rate from its start to its end: something of its own was slow, not its CPU.
Some of its data was on a page that had once held code, where every store took the slow way and,
since the threads, a fence (INFERRED from what the store path does; [fast-core.md](fast-core.md)
"Decoded pages and memory"). Such pages lose their decoded copy now. Of 272 copies since then the
middle one took 4.45 s, 99 of 100 at most 4.59, and the longest 4.74. The pages alone, in stores of
a word each into memory that compilers and X clients had given back (`reuse.c`, 190 MB, five
rounds): 1.14 to 1.28 ns a store before, 0.83 to 0.97 since, with 834 pages dropped.

**The last build of this work** (2026-12-19, with all its fixes): SPECrate's 8 copies 44.2 host
seconds (espresso 1.79, li 5.08, eqntott 0.16, compress 3.28, tomcatv 3.75, alvinn 17.05, doduc
4.83), every copy validated; gcc on the Onyx, 1 / 12 / 16 / 24 copies, 1.41 / 1.96 / 2.47 / 3.32 s;
the waits of the first table and the Onyx's as they were.

## 29. What a drawing command costs (2026-12-19)

A word that a program sends to the graphics passes through four hands: the block that stores it, the
CPU's write gatherer, the pipe's ring, and the pipe's thread with venice HLE. Each took it alone.
Measured on the Onyx (24 CPUs at 250 MHz, 1 GiB, one pipe of four RM5s, IRIX 6.5.22, a host thread per
CPU), headless, every disk copy-on-write, the retrace at 60 Hz, unpinned but for `mt_place`, with two
heavy scenes of a game (sgironwail: `ad_tears`, 136 frames, and `ad_swampy`, 98), recorded as demos and
played twice in each run, the builds by turns. "Work" is the game's own figure, the mean from a frame's
start to its swap:

| what was new | ad_tears: work, ms a frame | frames a second | frames within 16.7 ms | ad_swampy: work, ms a frame |
|---|---|---|---|---|
| (main, 771193b) | 23.7, 23.9, 23.8, 23.8 | 32.9 | 27% | 6.5, 6.5, 6.4, 6.8 |
| the gatherer's stores go into the ring in runs, and doubleword stores stay in the block | 21.6, 21.6, 21.6, 21.7 | 33.0-33.3 | 27% | 5.7, 5.5, 5.5, 5.5 |
| texture loads by tables | 17.5, 17.4, 17.3, 17.3 | 33.6, 33.7 | 27% | 5.0, 5.1, 5.0, 5.1 |
| the pipe's thread takes runs | 14.6, 14.8 | 45.1 | 78%, 76% | 4.8, 4.8 |

A frame that isn't done within 16.7 ms waits for the next retrace, so the rate stayed near 33 a second
until most frames were. ad_swampy ran at the retrace's rate with every build.

Where the time went, in profiles of `ad_tears`, ms a frame:
- **The drawing process's CPU**: 18.6 at work; 16.9 with the runs into the ring, which took 2.8 and take
  0.2 (`run_in`, sys/fcg.asm); 15.2 with the doubleword stores in the block too, where each had left it
  for the interpreter and come back (1.05 for that, 0.4 now: `kj_bus_write2`).
- **The same process asleep**: some 27 times a frame, 5 ms in all, until the GEs' interrupt said that a
  texture's data had been taken. The pipe's thread spent 5.4 on the light maps' texels, each of their
  fields read and rounded by itself; by tables it is 0.2 ([re/hle-opengl.md](re/hle-opengl.md)
  "glTexImage2D from patch 0918: u.hi 5F").
- **The pipe's thread** took the ring's entries one by one, 5.0 for that alone; in runs 2.1 (`hle_run`,
  gfx/hle.asm). It waits for work 76% of the time now.

What is left on the drawing process's CPU besides the translated code: 1.5 from the block to the
gatherer, 1.3 for the TLB's misses, and 0.5 for looking whether the program only waits (`loop_note`).

**The other machines**, headless: SolidView beside ideas and atlantis on the 4D/480 at the 60 Hz
retrace 58.3 frames a second, as before (section 28). The Crimson's idle desktop took 2.9 and 4.2% of a
host core in two runs, main's 3.0 beside the second of them, with another emulator on the host each
time: too few samples to tell the builds apart. The Crimson's GL programs, whose every word was such a
doubleword store, weren't timed. With two pipes on the Onyx and the scene on both displays at once, the
first kept its 45.3 frames a second and the second made 21.5. That was the game's doing: a window
with neither the pointer nor the keyboard naps two ticks of IRIX's clock in each frame. A build that
doesn't runs alike on both displays ([re-pipes.md](re-pipes.md#checks), "dp2" of the sgironwail
session).

## 30. What a program costs on the Onyx: shorter blocks, fewer refills, earlier wake-ups (2026-12-19)

The same machine and load as in section 29: the Onyx with 24 CPUs at 250 MHz, 1 GiB and one pipe of
four RM5s, IRIX 6.5.22, a host thread per CPU, headless, every disk copy-on-write, the retrace at
60 Hz; sgironwail's `ad_tears` (its build ob32), whose game runs as five processes, "work" being its
own figure. SPEC CPU95 is the host's time of 099.go, 147.vortex, 103.su2cor, 110.applu and 125.turb3d
together, one copy on one CPU, pinned. In each row the build with the change and the one before it ran
by turns; a row's "before" isn't always the last row's "now", as the rows are from different hours.

| what was new | ad_tears: work, ms a frame | SPEC, host s |
|---|---|---|
| (main, 61f1f4e) | 14.7 | |
| translations kept after a TLBWR, and the kept pairs ([r4k.md](r4k.md) "Kept translations") | 13.8 (not by turns) | |
| the threads on one L3's cores while 8 or fewer are busy ([ip19.md](ip19.md) "Threads", Placement) | 13.83 -> 13.19 | |
| guest registers and the translation cache a byte's displacement from rdi and r11 | 13.04 -> 12.70 | -7.4% |
| one compare in a load's or store's probe ([r4k.md](r4k.md) "One compare decides") | 12.93 -> 12.51 | 25.17 -> 22.59 |
| how blocks start, end and go on to each other ("Ways", a branch's forms, direct calls) | 12.39 -> 12.21 | 22.15 -> 18.62 |
| a computing CPU searched less often for a loop that it waits in ([ip19.md](ip19.md) "Threads") | 12.03 -> 11.50 | |
| blocks go on past a branch that is seldom taken | 11.59 -> 11.46 | -0.9% |
| a CPU that was in the kernel looks for the CPUs it has woken ([ip19.md](ip19.md) "Threads") | 11.46 -> 11.28 | |

The frame rate went from 45 to 57 a second. The steps multiply to some 23% less work a frame and
some 30% less time for SPEC; the two ends weren't run against each other yet.

- **The last row** is with both builds laid out alike: the same executable with and without the call
  to the new routine. Two ordinary builds gave 11.26 and 11.24, although the part of the frame that the
  change is about had lost 0.3 ms: where the rest of the code had moved to cost 0.2 ms elsewhere. Any
  difference below 2 or 3% of this load needs that control.
- **Code size** counts for SPEC and little for the game: the three rows about the blocks' code took 30%
  from the one and 7% from the other. The game's CPU waits for memory instead: it runs 1,500 M guest
  instructions a second, 3,000 M where it only computes and 600 to 800 M where it goes through the map's
  surfaces.
- **A register's word in memory** costs no latency when it is read again soon after it was written,
  whatever the way it is addressed (a loop of its own, measured on this host, a Zen 5), so a guest
  register kept in a host register would save code and little time.
- **The device lock** isn't where the drawing process waits: in 2 s it took it 440,639 times to hand its
  stores over, some 90 words each time, waited for it 1,461 times, and for 5.5 ms in all, 0.05 ms a
  frame. The system thread's passes held it for 136 ms and made others wait 21.
- **Where the drawing process's frame went** before the last two rows, in ms: 6.3 to 7.1 in blocks,
  0.8 to 1.1 in their cold part, 3.8 in the emulator's routines, 0.8 to 1.0 in Windows. Of the routines
  1.4 was `mt19_bus_write`, 0.7 `kj_bus_write` and `kj_bus_write2`, 0.4 `fcg_store_n`: a word's way from
  the block to the pipe. Windows' time is mostly the event that wakes the pipe's thread.

**Other machines**, headless, for correctness: the Crimson's desktop with its timed programs, and the
4D/480 with SolidView, ideas and atlantis on the desktop and with `tools/cputest/clock.c`.

## 31. A queue in the core for drawing words (2026-12-19 and 20)

The machine and the load of section 30. The R4000 core keeps a program's stores into the CPU's write
gatherer itself ([r4k.md](r4k.md) "The page JIT", "Posted stores"), a program's flushes hand over
256 words or more ([ip19.md](ip19.md) "Threads"), and the pipe's thread stays awake through the gaps
in a frame ([re-threads.md](re-threads.md#the-pipe-thread) "An empty ring"). Steps, each with the
build before it by turns, 8 rounds of 136 frames a build:

| what was new | ad_tears: work, ms a frame |
|---|---|
| blocks fill the core's buffer, at the end of a device store's way; flushes from 256 words | 11.19 -> 10.80 |
| the form made for such stores (`T_POST`), and the pipe's longer look | 10.79 -> 10.55 |

**Against main's of that morning** (61f1f4e, "p5") and section 30's build (34d85a9, "i1"), all three by
turns in two boots, 8 rounds each; "k6" is the new one. The phases are the game's own, ms:

| | p5 | i1 | k6 |
|---|---|---|---|
| work, ms a frame | 15.46 | 11.26 | 10.43 |
| of the slowest frame in a hundred | 20.0 | 13.8 | 12.7 |
| frames a second (retrace 60 Hz) | 37.4 | 57.4 | 57.5 |
| the view's walk through the map | 2.49 | 1.44 | 1.45 |
| the map's surfaces | 7.50 | 5.78 | 4.89 |
| models | 3.62 | 3.10 | 3.21 |
| sky, water, transparent, the rest | 1.84 | 0.94 | 0.86 |

SPEC CPU95, host seconds, the fastest of two rounds by turns, one copy on one CPU, pinned:

| | 099.go | 147.vortex | 103.su2cor | 110.applu | 125.turb3d | together |
|---|---|---|---|---|---|---|
| p5 | 17.62 | 9.82 | 5.28 | 5.59 | 7.10 | 45.40 |
| i1 | 12.49 | 3.73 | 4.43 | 4.48 | 3.93 | 29.05 |
| k6 | 12.48 | 3.73 | 4.48 | 4.43 | 3.93 | 29.05 |

So the steps of section 30 together took 27% of the frame and 36% of SPEC's time, and the queue 7% more
of the frame and nothing of SPEC's, which draws nothing.

- **Who waits for the device lock**, counted over a whole run: the system thread's pass held it
  334,052 times for 0.5 us, its host side 22,520 times for 3.8 us, the pipe's thread 42,242 times
  for 18.7 us (940 us at the most), and the CPUs handed their words over 1.99 M times for 0.25 us
  each. The drawing process's CPU waited for it for 0.06 ms a frame.
- **The sampling profiler overstates those waits** (`tools/r4kprof.py`): it showed 0.5 ms a frame in
  Windows' lock functions. Its timer fires together with the system thread's, whose pass takes the lock.
- **No gain, not kept:** a ring of 2^19 or 2^20 entries for the pipe instead of 2^18 (10.59, 10.46
  against 10.59), the ring's next lines fetched ahead for writing (10.63 against 10.55), and two changes
  to the translation cache ([r4k.md](r4k.md) "Tried and dropped").
- **What the drawing process's CPU does now**, ms of a frame of 10.5: 7.0 in blocks (of it LD 1.2,
  LW 1.0, blocks' ends 0.7, their entries 0.6), 0.4 in their cold part, 0.4 for the commands' way
  into the pipe's ring, 0.2 for waking other CPUs (`loop_changed`), 0.2 for each of `k_xlate` and
  `cpu_wait`.

**Other machines**, headless, for correctness, with the last build (k7: one compare changed since
k6): the Crimson's desktop with its timed programs, the 4D/480 with SolidView (58.3 frames a second
at 60 Hz) and `clock.c`, and the Onyx with `vm.c` in 8 and in 24 processes on 24 CPUs.

## 32. The kernel's own code, and what wakes a CPU (2026-12-20)

The game of section 30 enters IRIX's kernel some 412 times a frame, about 190 of them to ask for the
time, and 1.6 ms of its frame are the kernel's own instructions. Until now blocks of the kernel's
were worse than a program's: each load and store looked for kseg0 and kseg1 first, and each write of
Status ended the block ([r4k.md](r4k.md) "The page JIT", "Status written in the middle of a block";
"Translation and refills"). Steps on the Onyx with the machine and load of section 30, each with the
build before it by turns, 10 to 12 rounds a build:

| what was new | ad_tears: work, ms a frame |
|---|---|
| the kernel's loads and stores go through the translation cache as a program's do | 10.63 -> 10.35 |
| that, Status writes inside blocks, and no search for kept translations where there are none | 10.50 -> 10.10 |
| what wakes parked CPUs looked at alone, and a turn's own checks without locked instructions ([ip19.md](ip19.md) "Threads", "What it looks at") | 10.05 -> 9.91 |

The heaviest scene at hand (ad_tfuma, 106 frames, with that day's newest build of the game), section
30's last build against this one by turns, 8 rounds each: 7.36 -> 6.21 ms a frame, 90% of the frames
within 17.2 -> 15.3 ms, 99% within 30.6 -> 24.6.

**System calls**, the fastest of six rounds in two boots by turns, in microseconds
([tools/cputest/sys.c](../tools/cputest/sys.c)); "k7" is section 31's last build, "k9" has all of
this one:

| | Onyx, 4 CPUs: k7 | k9 | Crimson: k7 | k9 |
|---|---|---|---|---|
| `getppid` | 0.23 | 0.19 | 0.37 | 0.22 |
| `sigprocmask`, twice | 1.03 | 0.52 | 1.17 | 0.72 |
| a signal to itself | 5.25 | 3.20 | 3.35 | 2.13 |
| `select` on 16 descriptors | 1.20 | 0.75 | 1.11 | 0.75 |
| `stat` | 9.22 | 4.58 | 5.05 | 2.79 |
| `open` and `close` | 12.69 | 6.29 | 6.51 | 3.53 |
| a byte / 16 KB of a file in memory | 4.04 / 6.26 | 2.54 / 4.19 | 3.40 / 6.18 | 1.97 / 3.79 |
| a byte through a pipe / a socket and back | 2.97 / 3.14 | 1.65 / 1.82 | 1.99 / 2.64 | 1.29 / 1.53 |
| four pages mapped, touched and unmapped | 39.9 | 25.7 | 22.6 | 15.4 |
| `fork`, `_exit` and `waitpid` | 153 | 77 | 100 | 54 |
| all 19 kinds (18 on the Crimson), geometric mean | | -38% | | -39% |

**Processes that wait for each other on the Crimson**
([tools/cputest/wake.c](../tools/cputest/wake.c), the fastest of eight, in two boots by turns), in
microseconds:

| | k7 | k9 |
|---|---|---|
| two processes in turns, through pipes / semaphores | 8.8 / 7.8 | 5.0 / 4.8 |
| a ring of 8 processes, once round | 40 | 23 |
| `fork` / `fork` and `exec` | 98 / 593 | 51 / 348 |
| a block read of the raw disk | 16.5 | 9.7 |
| a byte through a pipe, with 1 / 4 / 8 processes at it | 2.2 / 8.5 / 17.2 | 1.3 / 5.0 / 10.1 |

On the Onyx with 24 CPUs the same program's `fork` went from 160-167 us (section 30's build) to
77-82, and `fork` and `exec` from 768-792 to 459-477, not by turns.

**SPEC CPU95**, host seconds, as in section 31, two rounds by turns: 28.34 with k7, 26.74 with k9
(-5.6%: 099.go -8.1%, 147.vortex -5.5%, 103.su2cor -4.6%, 110.applu -3.5%, 125.turb3d -2.7%). How
much of that is IRIX's share in those runs and how much where the code lies wasn't looked into.

- **How far two runs of the same build are apart**: by mistake one build was timed against a copy of
  itself: 10.07 and 9.99 ms a frame in two boots each, `sys.c` with 24 CPUs 3.2% in the mean of its
  tests, and single tests of it 8% (`gettimeofday`), 11% (`getppid`) and 39% (4 KB through a pipe).
- **What wakes idle CPUs**, counted over 69 s with that game: 18,754 wake-ups by memory, 10,697 of
  them by the word in the CPU's own data where IRIX puts a thread for it, 3,498 by the word that
  says which CPU looks for work, the rest by other CPUs' run queues. For 2,007 of them the system
  thread wasn't looking. The CPUs' threads looked 1.59 M times, at 923 M pieces of memory; now at
  the whole lists 2,693 times.
- **No gain, not kept**: 2^20 entries in the pipe's ring, tried again now that the CPU waits for
  room in it for 0.29 ms a frame (9.94 against 9.89: the waits were gone, and the program's own
  loads took as much longer, INFERRED: the ring pushes the game's data out of the host's
  second-level cache). And IRIX's hold on a process that was put off its CPU taken out of its kernel
  ([ip19.md](ip19.md) "Threads"): 9.80 with it, 9.92 without.
- **What the drawing process's CPU does now**, ms of a frame of 9.8, before the last row of the
  table: 4.6 in the game's blocks, 1.6 in the kernel's, 0.3 in the libraries', 0.3 in their cold
  parts, and 2.9 outside of blocks: 0.35 for the commands' way into the pipe's ring (`run_in`), 0.29
  waiting for room there, 0.27 for `loop_changed` (0.05 since), 0.21 `k_xlate`, 0.10 `ct_thread`,
  0.09 `kj_dmiss`.

**Other machines**, headless, for correctness, with k9: the Crimson's desktop with its timed
programs (idle 2.3% of a host core), the 4D/480 with SolidView (58.3 frames a second at 60 Hz) and
`clock.c`, and the Onyx with `vm.c` in 8 and in 24 processes on 24 CPUs.

## 33. Textures stay decoded (2026-12-20)

The pipe's thread is what limits the game's heavy frames, and 13% of its work in them was `tex_find`. A
count of what it did, two plays of each scene (one Onyx as in section 30, the game's newest build):

| a frame, where over 500 records were textured | ad_tfuma | ad_tears | ad_start |
|---|---|---|---|
| textured records | 14,390 | 24,240 | 5,118 |
| textures decoded | 169 | 193 | 127 |
| their levels, a dispatch with its barriers each | 759 | 782 | 637 |
| texels | 3.1 M | 8.2 M | 3.5 M |
| downloads into texture memory | 188 | 20 | 53 |

In the worst frames 450 textures were decoded again. Nearly none had changed: a change to texture
memory forgot them all, and where nothing changed, the room for them didn't hold a frame's. Each
decode also cut the draw list in two. Now a write forgets the textures it writes to, the room is
four times as large, and a record with the same texture block as one before it takes that one's
answer ([re-raster.md](re-raster.md#which-textures-stay-decoded)):

| a frame, the same frames | ad_tfuma | ad_tears | ad_start |
|---|---|---|---|
| textured records that took the answer of one before | 99.8% | 99.99% | 99.7% |
| textures decoded | 27 | 1.7 | 14 |
| their levels | 115 | 7.5 | 82 |
| texels | 0.59 M | 0.07 M | 0.57 M |
| draw lists sent for a decode | 0.05 | 0 | 0.05 |

The game's work, ms a frame, by turns, three boots of each build and nine plays of each scene, headless:

| | before: mean | 90% within | 99% within | now: mean | 90% within | 99% within |
|---|---|---|---|---|---|---|
| ad_tfuma | 6.24 | 15.3 | 24.8 | 5.43 | 12.8 | 21.4 |
| ad_tears | 7.38 | 8.2 | 8.7 | 6.69 | 7.5 | 7.8 |
| ad_start | 2.97 | 4.5 | 8.4 | 2.74 | 4.0 | 6.4 |

Not in these figures: what it saves the Vulkan thread and the graphics card, some 750 dispatches and 190
render passes a frame in ad_tears. The card draws the same as before (section 34).

## 34. Primitives share records (2026-12-20)

With the textures kept, the pipe's thread still had 20 ms of work in the game's heaviest frames. The
recording of two scenes (ad_tfuma's 106 frames and ad_tears' 136) shows what it is given: 79 million
commands, of them 33 million glVertex3f, 25 million glTexCoord2f, 6.6 million glColor4ub and 6.75
million each of glBegin and glEnd, 2.8 triangles a primitive. Replayed offline on the pipe's thread
(`getest -t`, `GETEST_THREAD=1`), the builds by turns, the fastest of four or more:

| what was new | the thread's work, ms |
|---|---|
| (the code of section 33) | 1,072 |
| a primitive's own commands carried out whole, not word by word | 781 |
| a vertex copied with one load and one store, and put where it stays | 733 |
| a vertex command's vertex made in one go | 621 |
| neighbouring primitives in one record | 450 |

The same triangles now take 300,508 draw records instead of 6,754,625, some 1,240 a frame instead of
27,900 ([re-hle.md](re-hle.md#primitives-that-follow-each-other)). What cost most before were the closed
records, 42% of the work that was left, and copies that waited: a load that spans several smaller
stores, or follows a masked one, isn't forwarded from them and waits until they are in the cache.

The game's work, ms a frame, by turns, three boots of each build and nine plays of each scene, headless
(the Onyx as in section 33):

| | before: mean | 90% within | 99% within | now: mean | 90% within | 99% within |
|---|---|---|---|---|---|---|
| ad_tfuma | 5.39 | 12.7 | 21.0 | 4.78 | 10.1 | 19.2 |
| ad_tears | 6.68 | 7.5 | 7.8 | 5.49 | 6.4 | 6.9 |
| ad_start | 2.74 | 4.0 | 6.6 | 2.76 | 4.0 | 6.6 |

ad_start waits for the game's own thread, not for the pipe.

Not in these figures: what it saves the Vulkan thread and the graphics card, a push constant and a draw
for each record. Through the renderer against a stand-in Vulkan driver ten recordings drew the same
vertices as with a record a primitive, qt3 (SGIQuake on the Crimson) in 56,552 draws instead of
639,117. On the card, main before both changes and this build drew the same: 166 frames of 36 recordings
and 10 of the game's, every plane equal.

What is left of the work, by samples: finding the next command 30%, vertices 36%, putting records
into the draw list 8%.

## 35. IRIX's search of the board's textures (2026-12-20)

In the game's slowest frames the largest single thing was now a search in IRIX's own driver, which
compares each of a program's textures with each place of the board's at every bind. The emulator
puts a routine that goes through them once in its place
([irix-fixes.md](irix-fixes.md#the-search-of-a-boards-textures)).

On the Onyx (as in section 33; "before" is section 34's build, k12, "now" k13), the game's work, ms
a frame, by turns, two boots of each build and eight plays of each scene, headless:

| | before: mean | 90% within | 99% within | now: mean | 90% within | 99% within |
|---|---|---|---|---|---|---|
| ad_tfuma | 4.70 | 9.8 | 19.1 | 4.30 | 9.1 | 16.9 |
| ad_tears | 5.50 | 6.4 | 6.9 | 5.40 | 6.3 | 6.8 |
| ad_start | 2.71 | 3.9 | 6.5 | 2.55 | 3.8 | 6.4 |

By a profile of each, in ad_tfuma's frames with more than 16 ms of work:
`venice_texActivate` with all it calls 4.41 -> 2.15 ms a frame, the search in it 2.09 -> 0.16.

On the Crimson (150 MHz, 256 MiB, 4 RM5s, the same build of the game without workers; k12 -> k14,
two boots and four plays of each): ad_tfuma 14.15 -> 13.85 ms, 99% within 58.4 -> 56.8; ad_tears
21.2 and 21.2.

## 36. The Crimson's drawing words through a queue (2026-12-20)

On the Crimson the emulator's own routines took 42% of the CPU thread's time in that game, most of
it for handing drawing words to the pipe one or four at a time. They go through the CPU's queue now
and into the pipe's ring by the run ([ip17.md](ip17.md#posted-stores-2026-12-20)). The machine as in
section 35, k14 -> k15 by turns, two boots and four plays of each:

| | before: mean | 90% within | 99% within | frames a second | now: mean | 90% within | 99% within | frames a second |
|---|---|---|---|---|---|---|---|---|
| ad_tears | 21.4 | 24.3 | 26.4 | 32.3 | 12.4 | 14.1 | 15.4 | 57.5 |
| ad_tfuma | 14.2 | 36.3 | 57.8 | 37.6 | 7.9 | 19.2 | 33.2 | 47.7 |

- **What its CPU thread does now**, in ad_tears: 23% OpenGL's sending of vertices (11% its array
  routines, `__glvenDrawArraysNCV` and its siblings, 11% `glVertex3fv`, `glTexCoord2fv` and their like),
  20% in Windows, most of it the wait for the next retrace, 18% in the emulator's routines
  (`mpg_p3way_n` 5%), 8% IRIX's kernel, 7% the game's light maps (`R_LightTexelsRGB`), the rest the game
  and its libraries.
- **An idle desktop**, two builds side by side at once for 45 s and then with their cores exchanged,
  percent of a host core: k12 2.30, 2.55, then 2.09, 2.13; k15 1.53, 1.64, then 2.27, 2.27. One
  after the other, as measured before, the same builds had seemed to differ the other way (2.6 and
  3.2): the cores and the moment make more of it than the builds.
- **Two pipes**: the game's ad_tears on the first display alone 58.7 frames a second (12.2 ms), on the
  second alone 31.9 (21.5 ms), as its words still go one at a time.

**Other machines**, headless, for correctness, with k15: the 4D/480 with SolidView (58.3 frames a
second at 60 Hz) and `clock.c`, the Onyx with `vm.c` in 8 and in 24 processes on 24 CPUs, and the
Crimson's desktop with its timed programs.

## 37. The R3000 on the R4000 core's source (2026-12-23)

The common core (`--common-core` that day, the only fast core since: [fast-core.md](fast-core.md))
beside the R3000's fast core of before, both in the working tree's build of that day (after
d2f9fbc). IRIX 5.3, 256 MiB, without a window, every disk copy-on-write, unpinned but for
`mt_place`, one machine at a time and nothing else on the host. Unless said: the 4D/480 with 8 CPUs,
a host thread each, the devices on the host's time. One boot a line, the core of before first ("p"
in the tags), the common one second ("n").

**Five programs of SPEC92 on one R3000** (`--system IP15 --num-cpus 1`, on cycle time; c1p, c1n),
seconds, and espresso, whose time is too short for them, in guest instructions a host microsecond.
The outputs are the same to the last bit:

| | li | tomcatv | doduc, twice | alvinn | espresso, MIPS |
|---|---|---|---|---|---|
| before | 4.82 | 3.57 | 8.76 | 16.24 | 1,791 |
| the common core | 1.75 | 1.25 | 1.99 | 3.48 | 3,566 |
| times as fast | 2.8 | 2.9 | 4.4 | 4.7 | 2.0 |

The R4000's build runs the same programs on the Crimson in 1.69, 1.17, 1.85 and 3.42 s and at 3,502
MIPS.

**SPEC92's rate set, eight copies at once** (`scripts/guest/spec_rate.sh`; r8p, r8n), the guest's
seconds and the host's for all of it, each of the 48 copies valid on both:

| | espresso | li | compress | tomcatv | alvinn | doduc | all of it |
|---|---|---|---|---|---|---|---|
| before | 1.82 | 5.17 | 3.43 | 3.89 | 17.71 | 5.02 | 44.3 |
| the common core | 0.92 | 1.87 | 2.27 | 1.49 | 3.95 | 1.19 | 17.9 |

**System calls** (`tools/cputest/sys.c`; hp2, hn2), microseconds each:

| | getppid | gettime | lseek | sigmask | signal | select | stat | open | brk | map |
|---|---|---|---|---|---|---|---|---|---|---|
| before | 0.60 | 1.00 | 0.82 | 1.80 | 5.74 | 2.46 | 11.81 | 14.49 | 13.29 | 34.5 |
| the common core | 0.34 | 0.90 | 0.43 | 1.01 | 2.83 | 1.24 | 5.88 | 7.42 | 7.46 | 17.3 |

| | zero1 | zero16k | file1 | file16k | write16k | pipe1 | pipe4k | sock1 | fork |
|---|---|---|---|---|---|---|---|---|---|
| before | 2.08 | 6.12 | 4.54 | 11.09 | 11.29 | 3.74 | 11.18 | 5.84 | 184.5 |
| the common core | 0.98 | 2.18 | 1.93 | 5.39 | 5.38 | 1.86 | 5.43 | 2.58 | 76.8 |

**Processes that wait for each other** (`tools/cputest/wake.c`, the same boots and one with all CPUs
on one host thread: onp1, onn1), microseconds each:

| | a thread a CPU: before | the common core | one thread: before | the common core |
|---|---|---|---|---|
| two processes in turns: pipes / semaphores | 19.1 / 18.6 | 12.9 / 14.8 | 24.8 / 24.2 | 20.5 / 22.1 |
| a ring of 8, once round | 88.8 | 68.2 | 122.8 | 107.2 |
| three pairs in turns at once | 14.1 | 7.4 | 75.9 | 57.2 |
| a round of work for 4 / 7 processes | 109 / 162 | 55 / 67 | 362 / 605 | 276 / 345 |
| `fork` / `fork` and `exec` | 181 / 920 | 74 / 347 | 295 / 1,052 | 189 / 442 |
| 4 / 8 children that compute | 1,583 / 2,434 | 640 / 710 | 6,157 / 10,963 | 3,352 / 6,566 |
| a sector of the raw disk | 41.8 | 33.3 | 52.9 | 41.3 |
| two system calls, from 1 / 4 / 8 processes at once | 3.6 / 4.1 / 4.2 | 1.9 / 2.2 / 2.8 | 3.8 / 18.6 / 39.9 | 2.0 / 10.4 / 23.8 |

System calls on one thread are 1.6 to 2.6 times as fast on the common core.

**Computing beside the ring and the pairs** (`mix.sh`; mx1, the common core): li, tomcatv, doduc and
alvinn on one CPU take 1.69, 1.28, 2.02 and 3.50 s while `wake` runs on the others, 1.62, 1.22, 1.92
and 3.40 alone: 3 to 5% more, for the looks through the translation cache that each newly watched
page asks of every CPU.

**The 3D load** (tex_cube and skyfly at X's desktop, venice HLE without a display, the retrace at
240 Hz; tdp1, tdn1): 3.18 million stores to the pipe a second on both, as the retrace sets the pace.
The CPUs ran for 117 ms of each second before and for 61 on the common core.

**From the start to the login**, with the RealityEngine: 25.5 and 25.0 s before, 24.6 and 25.0 on
the common core (pm1, rp1, bm1, rc1), and with all CPUs on one host thread 30.7 and 26.7 s (po1,
rn1). On the common core that took 34 s as long as it left the boot PROM's code to the interpreter,
in which seven CPUs wait until IRIX starts them. From `init 6` to the next login it is 27.8 s before
and 27.7 on the common core (rp1, rc1).

## 38. SPEC CPU2000 and the JIT's second tier (2026-12-25)

The JIT's second tier ([r4k.md](r4k.md) "The second tier: regions"), and with it late slots
([irix-tlb.md](irix-tlb.md)), longer runs of a CPU at a time and, on the R3000, the IEEE results
([fast-core.md](fast-core.md)). Before: 844c173's build. After: the working tree on 844c173 of
2026-12-25. The load is SPEC CPU2000 ([r4k.md](r4k.md) "SPEC CPU2000 as the load"), without a window
and without a network, one program after another on one CPU, every disk copy-on-write. The machines
of a comparison ran at once, each pinned to a core of its own on the host's faster half for this
load (0x55550000), nothing else on the host. One run each, the host's seconds from a program's start
to the next one's, to a twentieth of a second. So a program that ran for less than half a second
before has no ratio here and doesn't count in the means.

| machine | inputs | programs | before, s | after, s | times as fast | integer / floating point | least and most |
|---|---|---|---|---|---|---|---|
| the Onyx with R10000s | training | 26 | 400.9 | 278.2 | 1.44 | 1.27 / 1.51 | gcc 1.03, equake 2.09 |
| the same, two CPUs on threads | training | 26 | 318.3 | 209.5 | 1.52 | 1.33 / 1.64 | mcf 1.15, mesa 2.11 |
| the Onyx with R4400s | training | 26 | 435.2 | 312.8 | 1.39 | 1.20 / 1.45 | parser 0.99, art 1.64 |
| the same, two CPUs on threads | training | 26 | 337.6 | 219.8 | 1.54 | 1.26 / 1.68 | gcc 1.04, equake 2.13 |
| the Crimson | test | 26 | 35.5 | 26.8 | 1.32 | 1.16 / 1.49 | gcc 0.91, ammp 1.80 |
| the 4D/480 (R3000), one CPU | test | 21 | 94.7 | 49.6 | 1.91 | 1.21 / 1.88 | gcc 1.00, mgrid 3.72 |
| the same, two CPUs on threads | test | 21 | 100.3 | 49.8 | 2.02 | 1.28 / 1.89 | mesa 1.07, mgrid 3.71 |

The programs one by one; of the 4D/480 the run with two CPUs on threads:

| program | Onyx, R10000: before / after, s | times | Onyx, R4400: before / after, s | times | Crimson: before / after, s | times | 4D/480: before / after, s | times |
|---|---|---|---|---|---|---|---|---|
| 164.gzip | 18.93 / 15.81 | 1.20 | 19.03 / 15.30 | 1.24 | 0.81 / 0.71 | 1.14 | 1.21 / 1.11 | 1.09 |
| 175.vpr | 14.15 / 10.77 | 1.31 | 14.29 / 10.97 | 1.30 | 1.11 / 0.91 | 1.22 | 2.01 / 1.61 | 1.25 |
| 176.gcc | 1.66 / 1.61 | 1.03 | 1.71 / 1.71 | 1.00 | 1.01 / 1.11 | 0.91 | 1.41 / 1.31 | 1.08 |
| 181.mcf | 4.28 / 4.03 | 1.06 | 5.34 / 4.88 | 1.09 | 0.10 / 0.15 |  | 0.20 / 0.15 |  |
| 186.crafty | 15.50 / 11.58 | 1.34 | 19.49 / 13.95 | 1.40 | 2.12 / 1.71 | 1.24 | 6.34 / 4.38 | 1.45 |
| 197.parser | 2.87 / 2.57 | 1.12 | 3.53 / 3.58 | 0.99 | 1.61 / 1.41 | 1.14 | 1.91 / 1.56 | 1.23 |
| 252.eon | 6.95 / 3.93 | 1.77 | 6.49 / 4.43 | 1.47 | 0.30 / 0.25 |  |  |  |
| 253.perlbmk | 37.05 / 25.22 | 1.47 | 36.70 / 26.42 | 1.39 | 0.45 / 0.35 |  | 0.96 / 0.81 | 1.19 |
| 254.gap | 3.58 / 2.87 | 1.25 | 4.28 / 3.68 | 1.16 | 0.55 / 0.45 | 1.22 | 0.81 / 0.65 | 1.23 |
| 255.vortex | 6.79 / 5.34 | 1.27 | 6.95 / 5.54 | 1.26 | 2.82 / 2.52 | 1.12 | 8.90 / 5.44 | 1.64 |
| 256.bzip2 | 17.31 / 14.09 | 1.23 | 13.29 / 11.42 | 1.16 | 1.76 / 1.36 | 1.30 | 4.13 / 2.82 | 1.46 |
| 300.twolf | 4.88 / 3.78 | 1.29 | 5.89 / 5.74 | 1.03 | 0.10 / 0.15 |  | 0.20 / 0.15 |  |
| 168.wupwise | 14.59 / 10.17 | 1.44 | 16.92 / 12.54 | 1.35 | 3.07 / 2.07 | 1.49 | 9.72 / 4.93 | 1.97 |
| 171.swim | 2.47 / 1.86 | 1.32 | 4.08 / 3.43 | 1.19 | 0.30 / 0.25 |  | 0.50 / 0.30 | 1.67 |
| 172.mgrid | 7.00 / 4.73 | 1.48 | 7.60 / 5.09 | 1.49 | 4.73 / 3.58 | 1.32 | 29.67 / 8.00 | 3.71 |
| 173.applu | 5.44 / 4.23 | 1.29 | 5.99 / 5.19 | 1.16 | 0.10 / 0.15 |  | 0.35 / 0.20 |  |
| 177.mesa | 26.27 / 15.90 | 1.65 | 22.65 / 14.69 | 1.54 | 0.75 / 0.50 | 1.50 | 1.51 / 1.41 | 1.07 |
| 178.galgel | 6.09 / 3.98 | 1.53 | 8.41 / 5.44 | 1.55 | 0.86 / 0.66 | 1.30 |  |  |
| 179.art | 0.85 / 0.56 | 1.54 | 0.91 / 0.55 | 1.64 | 0.35 / 0.30 |  | 2.26 / 1.01 | 2.25 |
| 183.equake | 5.99 / 2.87 | 2.09 | 8.26 / 5.29 | 1.56 | 0.25 / 0.20 |  | 0.81 / 0.55 | 1.46 |
| 187.facerec | 14.40 / 10.02 | 1.44 | 15.91 / 11.13 | 1.43 | 1.16 / 0.66 | 1.76 |  |  |
| 188.ammp | 16.41 / 10.62 | 1.54 | 17.47 / 11.28 | 1.55 | 4.53 / 2.52 | 1.80 | 6.59 / 4.78 | 1.38 |
| 189.lucas | 13.54 / 9.46 | 1.43 | 18.38 / 11.83 | 1.55 | 1.01 / 0.61 | 1.66 |  |  |
| 191.fma3d | 112.22 / 73.66 | 1.52 | 122.84 / 84.92 | 1.45 | < 0.05 / 0.05 |  |  |  |
| 200.sixtrack | 37.89 / 26.06 | 1.45 | 44.19 / 30.65 | 1.44 | 3.68 / 2.77 | 1.33 | 15.95 / 6.24 | 2.56 |
| 301.apsi | 3.77 / 2.52 | 1.50 | 4.58 / 3.17 | 1.44 | 1.91 / 1.46 | 1.31 | 4.88 / 2.36 | 2.06 |
| all | 400.9 / 278.2 | 1.44 | 435.2 / 312.8 | 1.39 | 35.5 / 26.8 | 1.32 | 100.3 / 49.8 | 2.02 |
| geometric mean |  | 1.39 |  | 1.33 |  | 1.32 |  | 1.56 |

- The Onyxes ran the training inputs, the Crimson and the 4D/480 the test ones. The 4D/480 had two
  CPUs on threads (`-M`); on one thread it went from 94.7 to 49.6 s (1.91 times as fast).
- 253.perlbmk and 191.fma3d ran their training inputs in a run of their own.
- Every output's checksum is the same before and after, but 176.gcc's and 252.eon's, which no two
  runs share.
- The programs of the 4D/480 are the `mips1` build, the Crimson's the `ip19` one, but for perlbmk,
  ammp, gap, parser and gcc there (`mips1`).

**Eight CPUs**, 25 programs with the training inputs (191.fma3d's runs longer than any other's and
was left out), eight at a time (`-M`, the R10000 Onyx, 4 GiB; by turns, twice): 31.3 and 31.1 s
before, 20.9 and 20.2 after: 1.52 times as fast.

**The parts**, on the 4D/480 with two CPUs on threads: 100.3 s before, 86.9 with late slots and the
longer runs but no regions (`--regions off`), 49.8 with all.

**The steps of the night**, nine programs on the R10000 Onyx, training inputs, all builds at once:

| build | mesa | ammp | perlbmk | crafty | vortex | gap | twolf | parser | gcc | all nine, s | times as fast |
|---|---|---|---|---|---|---|---|---|---|---|---|
| before (844c173) | 26.38 | 15.40 | 38.32 | 16.61 | 6.70 | 4.43 | 5.79 | 3.58 | 2.17 | 119.4 | 1.00 |
| one page | 21.25 | 11.63 | 30.76 | 18.37 | 6.50 | 3.98 | 5.19 | 3.73 | 2.37 | 103.8 | 1.15 |
| checks over two pages | 21.05 | 11.18 | 30.76 | 17.87 | 5.79 | 3.88 | 4.93 | 3.53 | 2.22 | 101.2 | 1.18 |
| pages and calls | 18.43 | 14.95 | 30.06 | 17.42 | 6.04 | 3.83 | 5.54 | 3.68 | 2.22 | 102.2 | 1.17 |
| bytes | 17.88 | 11.83 | 27.34 | 14.85 | 5.64 | 3.58 | 4.88 | 3.37 | 2.02 | 91.4 | 1.31 |
| the quantum | 17.43 | 12.13 | 26.53 | 14.15 | 5.34 | 3.48 | 4.68 | 3.22 | 1.91 | 88.9 | 1.34 |
| right first | 17.33 | 11.78 | 26.43 | 14.50 | 5.34 | 3.48 | 4.68 | 3.22 | 1.91 | 88.7 | 1.35 |
| the end | 17.33 | 12.13 | 26.13 | 13.90 | 5.24 | 3.38 | 4.63 | 3.23 | 1.91 | 87.9 | 1.36 |

**Without AVX-512** (`--host-cpu v3`): all programs with test inputs took 28.3 s with and 28.4 s
without it on the R10000 Onyx, 31.1 and 31.1 s on the R4400 Onyx.

## 39. The program made small (2026-12-29)

`b2r.exe` went from 2,080,256 to 1,093,120 bytes ([size.md](size.md)), and nothing was to get slower
for it. Before: 2c830a5's build (build id c8a2a9b9258d4303). After: the working tree on 2c830a5 of
2026-12-29 (build id 149d1d48f381aa49). Several copies of both ran at once, each pinned to a core of
its own, and changed cores after each round, so that both had the same cores as often. Nothing else
ran on the host. Only the shaders' part, the last one, used the graphics card.

The place of the code alone moves these times. So SPEC and the system calls were run with four
builds of each version and the PROMs with eight, with gaps of random length between their modules;
one of SPEC's four is the program itself.

**SPEC CPU2000** with test inputs, one program after another on one CPU, every disk copy-on-write;
the four builds of each version at once, four rounds. The times are the sums of each program's mean
run and of its fastest one:

| machine | programs | before, s | after, s | after / before | each program's fastest run | least and most |
|---|---|---|---|---|---|---|
| the 4D/480 | 21 | 47.40 | 47.12 | 0.994 | 46.18 / 45.43, 0.984 | mesa 0.85, gap 1.02 |
| the Crimson | 21 | 22.64 | 22.59 | 0.998 | 21.86 / 21.82, 0.998 | vpr 0.98, lucas 1.02 |
| the Onyx with R4400s | 26 | 33.33 | 33.42 | 1.003 | 32.15 / 32.39, 1.007 | ammp 0.99, lucas 1.02 |
| the Onyx with R10000s | 26 | 30.39 | 30.39 | 1.000 | 29.39 / 29.30, 0.997 | gap 0.98, gcc 1.01 |

"Least and most" leaves out the programs under half a second.

**Other loads:**

| load | before | after | after / before |
|---|---|---|---|
| the pipe's thread, ideas3 through venice HLE | 0.854 s | 0.816 s | 0.956 |
| the pipe's thread, shadow62 through venice HLE | 0.075 s | 0.075 s | 1.000 |
| the pipe's thread, bt2 through venice HLE | 0.095 s | 0.096 s | 1.011 |
| the pipe's thread, ideas1 through venice JIT | 1.796 s | 1.795 s | 0.999 |
| the pipe's thread, shad62 through venice JIT | 0.227 s | 0.227 s | 1.000 |
| the pipe's thread, survey9 through venice JIT | 2.348 s | 2.361 s | 1.006 |
| the boot PROM of the Crimson, mean of eight layouts | 2.395 s | 2.362 s | 0.986 ± 0.004 |
| the boot PROM of the Onyx with R4400s, mean of eight layouts | 1.347 s | 1.362 s | 1.011 ± 0.004 |
| the boot PROM of the Onyx with R10000s, mean of eight layouts | 1.220 s | 1.215 s | 0.996 ± 0.003 |
| the accurate R3000 core, 1.2 billion cycles of the 4D/480's PROM | 7.61 s | 7.20 s | 0.946 |
| system calls, the 4D/480 with one CPU, mean of four layouts | `getppid` 0.369, `lseek` 0.425, `stat` 5.36, `open` 6.96, `file1` 1.82, `pipe4k` 2.78, `map` 18.3, `brk` 7.58, `fork` 69.6 us | 0.351, 0.41, 5.29, 6.84, 1.79, 2.78, 18.1, 7.56, 69 | 0.983 ± 0.003 (0.95 to 1.00) |
| system calls, the Onyx with R4400s with one CPU, mean of four layouts | `getppid` 0.183, `lseek` 0.245, `stat` 3.7, `open` 5, `pipe4k` 2.05, `map` 26.1, `brk` 5.43, `fork` 91.7 us | 0.181, 0.247, 3.7, 4.97, 2.03, 25.6, 5.43, 91.7 | 0.996 ± 0.003 (0.98 to 1.01) |
| system calls, the Onyx with R10000s with one CPU, mean of four layouts | `getppid` 0.192, `lseek` 0.262, `stat` 3.68, `open` 4.94, `pipe4k` 1.95, `map` 23.2, `brk` 5.27, `fork` 89.8 us | 0.188, 0.254, 3.63, 4.86, 1.89, 22.8, 5.11, 88.9 | 0.979 ± 0.004 (0.97 to 0.99) |
| the file server, 8 KB read | 3.12 us | 3.12 us | 1.000 |
| the file server, 8 KB written | 5.92 us | 5.93 us | 1.002 |
| the file server, attributes | 15.61 us | 15.63 us | 1.001 |
| the file server, a name | 33.98 us | 33.78 us | 0.994 |
| the renderer's own CPU time, 7 recordings without a card, its raster stage where `b2r.exe` has it | 1.808 s | 1.803 s | 0.997 |
| a start that ends at once (median) | 6.56 ms | 6.50 ms | 0.991 |
| the interface: a page painted, five pages | 495 to 1279 thousand cycles | 499 to 1221 | 1.006 (0.95 to 1.07) |

- The streams through the pipe's thread are recordings of a session's drawing commands, replayed
  without the renderer (`getest`). The renderer's own time was taken with a stand-in for the driver
  ([tools.md](tools.md)).
- The PROMs ran 6 to 9 billion cycles on cycle time (`-f -c`); both versions end in the same state
  to the bit.
- The errors are those of one comparison. Separate ones differ by up to 1%: four of the system calls
  on the Onyx with R4400s gave 0.988, 0.996, 1.012 and 1.013. The table has the longest, 64 runs
  that nothing disturbed.
- A page of the interface, laid out from rows of steps now, takes 0.1 to 0.3 ms of the processor's
  time as before (the counter's thousand cycles are those of its thread, Windows' own part
  included).

**The shaders on the graphics card** (NVIDIA RTX PRO 6000, driver 621.01, 2026-12-29). `gfxview -T`
of both versions drew the raster streams of eight recordings by turns, three rounds, under the
validation layer with BREAK, which had nothing to say. Each figure is the GPU's own time by its time
stamps, the fastest of three, in ms before / after, and the ratio:

| recording | venice JIT | venice HLE |
|---|---|---|
| shad62 | 7.49 / 7.51, 1.003 | 7.35 / 7.31, 0.995 |
| click6 | 3.97 / 3.97, 0.999 | 6.62 / 6.46, 0.975 |
| ideas1 | 81.08 / 79.92, 0.986 | 33.69 / 32.91, 0.977 |
| survey9 | 0.35 / 0.34, 0.977 | 0.34 / 0.34, 0.994 |
| shadow62 | 9.23 / 8.72, 0.945 | 7.95 / 7.75, 0.976 |
| gt5 | 62.78 / 59.51, 0.948 | 27.94 / 28.04, 1.003 |
| gt2 | 7.42 / 7.39, 0.995 | 7.31 / 7.29, 0.998 |
| onyx12 |  | 10.35 / 10.31, 0.997 |

- **Together** 273.9 and 267.8 ms, **0.978**. By kind of pass: the raster passes 0.968, HLE's own
  (GL) 0.975, the edge rows 0.988, the binning 0.997.
- **The pictures are the same:** all 15 frame buffers, every plane, 62,914,576 bytes each.
- A whole run of the viewer took half a second less under the validation layer (1.27 and 0.78 s for
  shad62), as there is less SPIR-V to check and to compile (INFERRED).
- The regression's 291 checks passed on the card too, in 46 s. Neither run took it above 36 °C.

**Not explained, or left:**

- The boot PROM of the Onyx with R4400s takes 15 ms longer. No routine accounts for it: in a profile
  the readings of devices got 10 ms shorter, and the loop that waits for them (81822f78, the same
  translated code) 16 ms longer. Translated code put back at its old places in the cache lines
  changes nothing.
- The renderer's time depends on where `gfx/raster.asm` lies in its cache lines. The test viewer as
  it is built gives 1.015, 7.8% more cycles in `raster_word` alone, whose instructions are all but
  the same. In `b2r.exe` the module begins 48 bytes into a line, before as now; two viewers built
  that way give the table's 0.997 (0.983 to 1.006 by recording).

**What had got slower on the way**, and was mended. [tuning.md](tuning.md) has the rules that came
of it:

| what | how much | why | now |
|---|---|---|---|
| IRIX's calls that map memory | `brk` 116 -> 357 ns in the emulator, 3 to 5% of the calls | the TLB's search by short tags without the process's number | an exact search of the entries' halves |
| Both Onyxes' boot PROMs | 5% | a routine of five instructions called for each read of a device | those three instructions in line |
| The same PROMs, twice more | 1 to 2.4% | the way from the interpreter back into translated code (`kj_fetch`), and then the reading of a device (`k_ld_dev`), had moved within their cache lines | `align 64` before both |
| SPEC's floating point on the 4D/480 | 1 to 2.4% | three small routines called for each CTC1 | in line, and a shorter way back into translated code: mesa takes 15% less time than before the size work, ammp and apsi 2 to 3% less |
| IRIX's system calls on the 4D/480 and the Onyx with R4400s | 1.7 and 2.0% | a hundred more calls of tiny routines in each system call, and two longer routines behind each write of Status, which had come to serve all three CPUs | the tiny ones in line; `k_status_changed` with a straight way for each case, shorter than before the size work |

## 40. How many instructions a second (2026-12-30)

README.md's figure. SPEC CPU2000's programs with their test inputs, one after another on one CPU,
without a window, on one core of the Ryzen 9 9950X3D (`tools/spec2000/run.sh TAG 25|19 1 1 test 1
all`, pinned to 0x55550000; build id 149d1d48f381aa49, commit c35d4b5). An instruction is one
MasterClock cycle of the guest ([r4k.md](r4k.md) "What it is"), so the instructions are a program's
own user and system time in IRIX times 50 MHz (the Onyx's R4400s at 100 MHz) or 97.5 MHz (the
R10000s). The time is the host's from the program's start to the next one's, with all that goes on
in between: loading, translating, IRIX. The 17 programs that take over 0.4 s:

| machine | instructions | host time | a second | slowest and fastest program |
|---|---:|---:|---:|---|
| Onyx, R10000 | 74.9 billion | 24.8 s | 3.03 billion | gcc 1.87, lucas 4.07 |
| Onyx, R4400 | 75.9 billion | 26.8 s | 2.83 billion | gcc 1.49, bzip2 4.08 |

A real R4400 begins at most one instruction in a cycle of its pipeline: 0.25 billion a second at 250
MHz, SGI's fastest. (These are not SPEC results: no reference inputs, no rules of SPEC's.)

## 41. Not measured yet

The ideas that sections 26 to 36 left, none of them begun, are in
[ideas.md](ideas.md).

- SGI's GL programs on the Crimson with the changes of sections 29 to 36, and SPEC there since
  section 27.
- sgironwail's maps with their light maps' parts loaded. Its builds of 2026-12-12 to 16 and from
  2026-12-19 on (907c14aa, f8596e15, 66d15bbe) send the changed strips of a light map alone
  (`gl_texsubimage 2`), and until 2026-12-20 venice HLE dropped those loads
  ([re/hle-opengl.md](re/hle-opengl.md#part-of-a-level-gltexsubimage2d)): the figures of those runs
  (`ad_tears` in sections 29 to 36) have neither the pipe's thread's loads of them nor the graphics
  card's decodes of the changed light maps. A first look with them loaded (run lsub1, 2026-12-20,
  [re-hle.md](re-hle.md#results-live)): `ad_tears` in a window still at 59.6 frames a second, every
  frame under 16.7 ms; the pipe's thread's own time not measured.
- The graphics card's time with the changes of sections 33 and 34.
- The CPU side's time in translated code against the interpreter: section 7 counted exits by
  instruction, not time.
- What the IO board's 172 K reads a second are (which register, which guest code).
- Full ODMA queue waits (sys/mpg.asm oq_put): not counted.
- Each thread's CPU time is the harness's (tools/perf/thr_sample.ps1), not the emulator's.

## Sources

- The harness: `tools/perf/` (`run.sh`, `run62.sh`, `report.py`, `report62.py`, `ledger_rows.py`,
  `replay.py`, `timeline.py`, `thr_sample.ps1`, `affinity.ps1`, `build_id.py`, `gef_scan.py`, the
  load scripts); [tools.md](tools.md) "Profiling".
- The counters and the timeline: `gfx/pstat.asm`, `sys/pstat.inc` ("pstat" lines with `-P` and at
  exit; `-L FILE`).
- The SPEC scripts: `scripts/rate_run.sh`, `scripts/spec_all.sh`, `scripts/spec_all_report.py`.
- The runs' records: `build/perf/` (`run_TAG.txt`, `out_TAG.txt`, `thr_TAG.csv`, `vvl_TAG.log`,
  `harness_TAG.txt`, the timelines `tl_TAG.bin`) and `build/run/drive_log_TAG.txt`,
  `build/run/drive_stamps_TAG.txt`. Not tracked. The runs up to 2026-12-25 are in two archives,
  `perf.zip` and `loose.zip` in `build/old/packed`. Many of the early sections' logs and timelines
  no longer exist: gwC's log and hw2's timeline are gone, for example (checked 2026-11-28).
