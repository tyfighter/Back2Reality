# tools/cputest/

Programs that run inside IRIX and show how several CPUs get on with each other in the emulator: what
it costs when one waits for another, how fast several compute side by side, and whether what one
stores survives its neighbours' stores. The figures of [docs/cpu-threads.md](../../docs/cpu-threads.md)
("Measured"), [docs/ip19.md](../../docs/ip19.md) ("Threads") and section 28 of
[docs/perf-ledger.md](../../docs/perf-ledger.md) come from them.

| file | what it is |
|---|---|
| [wake.c](wake.c) | `wake [BUSY [ROUNDS]]`: processes that wait for each other (pipes, semaphores, a ring of eight, rounds of work for 4 and 7), fork, exec, disk reads, system calls from 1, 4 and 8 processes at once, and X clients when `DISPLAY`'s server answers; with BUSY processes computing all the while. Its last line says whether IRIX's clock lost ticks (not on the Power Series: below). IRIX 5.3 and later. |
| [wake.pl](wake.pl) | The same in perl, for an IRIX 6.5 disk without a compiler. perl's own work is in every figure. |
| [par.c](par.c) | How fast 1 to 23 processes of a share group compute side by side, in pieces of 1 and 5 ms, and how late the last of them starts and ends. IRIX 6.5 (`sproc`). |
| [reuse.c](reuse.c) | `reuse [MB [PASSES]]`: what a store costs on memory that other programs have given back, where a page may still count as code. Run it, then many programs, then it again with most of the memory: the rounds after the first must cost the same. IRIX 5.3 and 6.5. |
| [clock.c](clock.c) | `clock [SECONDS [PROCESSES]]`: whether the clocks a program can see are right: `gettimeofday`, the machine's own counter (its rate, and whether it goes back from one CPU to the next), the CPU time IRIX says its processes had. Ends with `clock: good`. IRIX 5.3 and 6.x. |
| [arrive.c](arrive.c) | `arrive [WORKERS [ROUNDS]]`: how long after `unblockproc` a process that slept runs: the first and the last of WORKERS, after sleeps of 50 us to 16 ms, with the waker computing meanwhile or asleep too. IRIX 6.5 (`sproc`, `blockproc`). |
| [sys.c](sys.c) | `sys [-p N] [MS [ROUNDS [TEST...]]]`: what a system call costs: 19 kinds from `getppid` to `fork`, the fastest of ROUNDS rounds of MS milliseconds each. With `-p N`, N processes (2 to 24) make the same call side by side, and the time of one alone is printed beside theirs: what they wait for each other. Four more tests make no call, to compare with (`compute`, `memory`, `own`, `shared`; IRIX 6.x). Two boots differ by up to 15% for the shortest calls, and by more for pipes. IRIX 6.2 and 6.5. |
| [start.c](start.c) | `start [PROCESSES [ROUNDS [LOOPS [AFFINITY]]]]`: when the children of a `fork` begin, on which CPU, and whether they run at once. IRIX 6.5 keeps a process that was put off its CPU there until the next clock tick ([docs/ip19.md](../../docs/ip19.md) "Threads"); AFFINITY 0 turns that off. IRIX 6.5. |
| [vm.c](vm.c) | `vm [SECONDS [PROCESSES]]`: whether a process ever reads through a translation that IRIX has changed: fork and its copies on write, mprotect, munmap and mmap at the same addresses, shared memory. Ends with `vm: good`. IRIX 6.5. |
| [edge.c](edge.c) | `edge SECONDS PAIRS`: whether a byte gets lost when one CPU stores an unaligned word beside bytes that others store. Prints what was lost, which must be nothing. IRIX 5.3 and 6.5. |
| [code.c](code.c) | `code [SECONDS [CALLERS [FIRST [SECOND]]]]`: whether a CPU goes on running code that another has replaced. One process writes new numbers into small functions and flushes them (`cacheflush`), up to 7 others call them. Prints how many calls gave an older number than was there, which must be none. FIRST and SECOND are the writer's pauses, in rounds of an empty loop. IRIX 5.3 and 6.5. |

| [fpe.c](fpe.c) | `fpe [FILE]`: what a program sees of floating point where the FPU gives up (denormals, tiny results: the R3010's and R4000's "unimplemented operation") and IRIX's kernel computes the answer: every operation of MIPS I in the four rounding modes on 4,000 pairs of values, a checksum of the results and of FCR31's flags for each, and all of them in FILE. A run with `b2r -x`, where IRIX computes, against one without, where the emulator does, shows whether it may answer in IRIX's place (`r4k_t.fp_ieee`, [docs/r4k.md](../../docs/r4k.md) "COP1 in blocks"). IRIX 5.3 (compiled in 6.5: `cc -32 -mips1`) and later. |

A program reaches the guest on a transfer disk, and is built there:

```
python tools/xferdisk.py build/cputest.img --free-mb 4 wake.c=tools/cputest/wake.c edge.c=tools/cputest/edge.c code.c=tools/cputest/code.c reuse.c=tools/cputest/reuse.c clock.c=tools/cputest/clock.c
```

In IRIX 5.3, with that disk as `-D 0,4,build/cputest.img`:

```
cd /tmp; tar xf /dev/rdsk/dks0d4s6; for i in wake edge code reuse clock; do cc -O2 -mips1 -o $i $i.c; done
./edge 3 2; ./code 3 7 500 1000; ./reuse 160; ./clock; ./wake
```

In IRIX 6.5 the compiler's options are `-n32 -mips3 -O2`. `wake` and `par` go by IRIX's clock, so they
show the emulator's speed only when the devices are on the host's time (`-G` or `--ether`, without
`-f`: [docs/timing.md](../../docs/timing.md)); on cycle time they show the guest's own cycles. Nothing
else may run on the host while they measure, and `par` needs as many cores as it has processes: above
that two of them share a core.

**When `clock` says WRONG on an Onyx with threads** (`-M`, no `--ether`): such a run begins on cycle
time and goes over to the host's. On 2026-12-25 `gettimeofday` then ran 3.27% slower than the
counter in four of five runs on the R4400, with the build of the day before as well as with the new
one, and in none of five on the R10000; by that clock a process had more time than there was.
INFERRED: IRIX corrects its time of day in this way, as its `adjtime` does.

**Whether the Power Series loses clock ticks** only the host's clock shows: IRIX 5.3's time of day counts
the same ticks. Have `date` (or a program that prints `gettimeofday`) run twice some 15 s apart while
the machine is busy, and compare with the stamps that [tools/drive.py](../drive.py) gives the two lines
(`expect`, then `stamp`; they are right to 0.05 s). What has lost ticks before: an endless `dd` of the raw disk, with
and without 8 computing processes beside it.
