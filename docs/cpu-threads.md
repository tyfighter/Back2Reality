# A host thread per guest CPU

Every guest CPU of the Power Series runs on a host thread of its own once IRIX has them all, and the
main thread becomes the system thread: the devices, the guest's time and the host side. This is the
default with several CPUs whose devices are on the host's time ("Status"). Until then, in the boot
PROM and while IRIX starts, all CPUs take turns on the one thread, first on the accurate core, then on
the fast one ([fast-core.md](fast-core.md), `fast_switch`). `mt_start` starts the threads, and
`mt_back` ends them when the machine starts again ("Threads"). The code is
[sys/mt.asm](../sys/mt.asm) (the threads, the device lock, the gathered stores, the clocks,
placement), the system loop in [host/b2r.asm](../host/b2r.asm) (`.mt_go`), the SBCC's locks in
[sys/sbcc.asm](../sys/sbcc.asm), the shared context's locks in the fast core
([r4k/r4kdec.asm](../r4k/r4kdec.asm), [r4k/r4kjit.asm](../r4k/r4kjit.asm); r4k.inc section 15 has
the rules, and [r3k/r3kfast.asm](../r3k/r3kfast.asm) what the system calls),
[sys/fxidle.asm](../sys/fxidle.asm) and `node_update_pins` in [sys/node.asm](../sys/node.asm).

What it is for: guest work on several CPUs at once (SPECrate, a make, X and its clients on
different CPUs), and programs that draw while others run. One busy CPU (SPEC x1) gains nothing.

## Status

- **The default** (Decision, Ty, 2026-12-18) with more than one CPU when the devices are on the
  host's time anyway (`-G` or `--ether`), unless `-f`, `-a`, `-g`, `-B`, `-E` or `-u` asks for
  what needs one thread. `-M` asks for the threads in any case, on cycle time too, and
  `--one-thread` turns them off. A run on the serial console alone stays on one thread, on cycle
  time, and repeatable. The Crimson has one CPU and no threads for it; the Onyx's are a design of
  their own ("The Onyx"). `-M` needs the fast core and is turned off, with "b2r: -M ignored: it
  needs the fast core (not -a), and not -g, -B or -E", with `-a`, `-g`, `-B` or `-E` ("Not with
  -M").
- **What waits for another process**, programs that draw, disk reads and many system calls at once
  all take less time than on one thread ("Measured").
- **The 3D load** (SolidView's animation beside ideas and atlantis, without a display, the retrace
  at 240 Hz): 237 to 241 frames a second of SolidView's, where one thread gives 109. At 60 Hz each
  of them keeps the retrace.
- **SPECrate** (seven benchmarks of SPEC92, the devices on the host's time, every copy validated): 8
  copies take 44.0 to 44.6 host seconds, one 38.8 (one thread: 42.5).
- **An idle desktop** takes 2.1 to 2.5% of a host core (1.3 to 2.9% on one thread).
- **Checked** (2026-12-18 and 19) on the 4D/480, IRIX 5.3, all without a display: login and desktop,
  the programs of "Measured", two RealityEngine pipes (an IP15 with 4 CPUs, a GL program on one
  screen and two on the other, SolidView at the retrace's 60 Hz), SPECrate, a restart and a
  shutdown, twelve discs put in and ejected, six of them while 8 programs computed, each at the
  first try, the shared folders and copies in and out ([files.md](files.md#shared-folders),
  [files.md](files.md#copies)), the mouse's pointer, every option that keeps a run on one thread,
  and no byte lost in 53 million stores beside unaligned ones
  ([tools/cputest](../tools/cputest/README.md)). In a window, under the validation layer: the login,
  the desktop and seven of SGI's demos, up to three at a time (2026-12-20,
  [re-hle.md](re-hle.md#results-live), lp1).
- **Not deterministic.** Debugging and hang replays stay on one thread (and on the accurate core).

## Measured

On the 4D/480 with 8 CPUs, 256 MiB and IRIX 5.3's desktop logged in, without a display, the devices on
the host's time, on a host with 16 cores (2026-12-18; [perf-ledger.md](perf-ledger.md) section 28 has
the steps between and the runs). Microseconds each unless said; on the right the same while 8
processes compute:

| | one thread | threads | one thread, 8 computing | threads, 8 computing |
|---|---|---|---|---|
| two processes in turns, through pipes / semaphores | 25 / 20-25 | 20 / 15-20 | 50-60 / 55 | 15 |
| a ring of 8 processes, once round | 125-150 | 75 | 300 | |
| a question to 4 / to 7 servers at once | 360-420 / 600-680 | 100 / 140 | 1,360-1,380 / 2,320 | 200 / 300 |
| `fork` / `fork` and `exec` | 330-400 / 1,000 | 200 / 830-1,000 | 530 / 2,330 | 200 / 830 |
| 4 / 8 children that compute a little | 6,000-6,500 / 11,500-13,000 | 2,000 / 2,500-3,000 | 23,500-24,800 / 46,500 | 3,500 / 6,000 |
| a block read of the raw disk | 67-133 | 33 | 3,730-3,770 | 4,033 |
| a system call, with 1 / 4 / 8 processes calling | 4 / 18 / 39 | 4 / 4 / 4 | 11 / 25 / 39 | 3 / 5 / 7 |
| `xlsfonts`, seconds | 1.71-1.76 | 1.54-1.55 | 7.4-7.6 | 1.80 |
| `xwininfo -root -tree` / `xprop`, ms | 43 / 12 | 30-31 / 8 | 171-174 | 36 |
| SolidView's animation beside two other GL programs, frames a second | 109 | 237-241 | | |
| SPECrate, 1 copy of each / 8 copies, host seconds | 42.5 / - | 38.8 / 44.0-44.6 | | |
| an idle desktop, % of a host core | 1.3-2.9 | 2.1-2.5 | | |

The disk's 4 ms beside 8 computing processes are IRIX's own: the process waits for its turn on a CPU,
on one thread too.

## Threads

- **CPU threads**, one per guest CPU (CPU 0 too): run quanta of the fast core, wait when idle.
- **The system thread** (the main thread, while there are CPU threads): every device's time, the host
  side (console, window input, the retrace, presents' message pump), the guest's time, the stop.
- **When they begin and end**. On the host's time they begin once every CPU has been idle once since
  one of them was last in the boot PROM (`mt_ready`): IRIX has them all then. They end when a CPU is
  in the PROM again, at a shutdown or a restart (`mt_time` sees it: `mt_over`), and the main thread
  runs the CPUs in turn, as with `--one-thread`, until IRIX has them all again (`mt_back`; every
  clock starts level from the latest). The PROM and IRIX's start count on CPUs whose clocks go
  together ("Time", Skew), and one thread keeps them so at no cost. Threads that keep to each
  other's pace need a processor of the host for every running CPU at the same time ("Beside other
  programs"). On cycle time, and with `-I`, which finds no CPU idle, they still begin with the fast
  core. The log has each change: "b2r: -M: a host thread per CPU from cycle N", "b2r: -M: the boot
  PROM runs: on one thread from cycle N". Programs without IRIX (sash, fx, ide) run on the one
  thread throughout, since the other CPUs stay in the PROM, which counts delays there and so never
  looks idle. At sash's prompt each of a 4D/480's 8 CPUs makes 750 million cycles a second (1,830 on
  threads); at the PROM's own prompt, which asks a device all the time, 300 million (100). The
  miniroot of an installation is IRIX and has its threads.
- **The pipe thread** (`-H`, the default with `-G`: [re-threads.md](re-threads.md#the-pipe-thread)).
  `-M` keeps it on even with `-u`, so Vulkan is only ever called from the threads it already was,
  never from a CPU thread.
- **Placement** (`mt_place`, at `mt_start`; for `-H` too, from host/b2r.asm before the pipe
  thread starts). The whole process goes onto one logical processor of each core of the largest
  L3 with two or more of the process's logical processors. It logs "b2r: threads on one L3 (N
  MB), one logical processor per core: mask M". Nothing changes when the process's mask isn't the
  system's (start /affinity, tools/perf's PERF_AFFINITY) or already is the choice. Processor group
  0 only.
  - Why one L3: the CPUs share lines at every quantum (g_time, own[], the device lock, the fast
    core's context, guest RAM), and on a host with two L3s Windows sometimes spreads the threads
    across them: SPECrate x4 took 84.5 host s one day and 60.7 the day before, and 57.2-57.8 s on
    either CCD alone (2026-11-09).
  - Why one logical processor per core: the measurements of 2026-11-09
    ([perf-ledger.md](perf-ledger.md) section 6): -M ran the 3D load at 110 swaps a second held to
    one per core against 100 on both of each core's; -H 130 against 101.
  - Looked at again on 2026-12-18 with the waits of "Measured", on a host with 16 cores in two L3s:
    both logical processors of the 8 cores of one L3 are slower (a question to 7 servers 320 us
    against 240, `xwininfo -tree` 57 ms against 37), and all 16 cores no faster, so the rule stays.
  - **While more threads are busy than those cores** (2026-12-19; `mt_places`, at each pass of the
    system thread) the process gets both logical processors of each, and each CPU's thread is held
    to a core of its own. Busy are the CPUs that run, a pipe's thread with work, and the system
    thread while a disk works, when it goes round without a wait ("The system thread"). That thread
    comes before the CPUs' ("A busy host"), so a CPU's thread that it had pushed off its core stood
    still until the disk was done: with 8 CPUs computing beside an endless read of the raw disk, CPU
    0 for 10 ms and more at a time. Now the 8 do 6% more beside that read. The threads go back after
    20 ms in which one logical processor a core would have done.
  - **With no processor to spare even so** (a host with fewer, or an affinity set before the start) the
    system thread waits between its rounds whatever a disk does (`mt_tight`), and each step of a disk's
    command takes a wait.
- **A busy host** (2026-12-18). Windows lets a thread that computes have its processor for some 15
  to 30 ms while others wait for one. With 8 CPUs computing on the 8 processors of `mt_place` the
  system thread got one every 10 ms: the CPU with the clock lost 6 of 10 of its ticks, IRIX's time
  of day went at 0.4 of the host's, and a disk read took 5 ms. So the system thread, which has the
  devices, goes before the CPUs' threads (`THREAD_PRIORITY_HIGHEST`), and a CPU's thread gives way
  about once a millisecond to whoever waits for its processor (`GIVE_WAY`), which costs some 0.2 us
  when nobody does.
- **Beside other programs** (2026-12-27). Whoever waits for a processor can be another program, and one
  that computes keeps it for a whole time slice. So a CPU's thread that gave way every millisecond had
  one in 16 to 31 of them, and got 1 to 3% of a processor (measured on an Onyx). Now a thread that has
  its processor back only after more than 8 ms doesn't give way again for 8 times as long as it was away
  (`mt_give`), and Windows divides the processor between the two as between any others. B2R's own
  threads want one for a millisecond at most, so among them nothing has changed. From the start to the
  console's shell, in seconds, alone and beside 32 programs that compute, as many as the host has
  logical processors:

  | | alone, before | alone, now | beside them, before | beside them, now |
  |---|---|---|---|---|
  | 4D/480, 8 CPUs, IRIX 5.3 | 28-30 | 29 | not in 100 | 61-62 |
  | the same, started again (`init 6`) | 28 | 27 | | 37 |
  | Onyx, 2 R4400s, IRIX 6.5.22 | 29 | 29 | not in 100 | 38-40 |
  | Onyx, 2 R10000s, IRIX 6.5.22 | 29 | 29 | not in 100 | 40-41 |
  | Crimson, 1 CPU, IRIX 6.2 | | | 28 | unchanged |

  The 4D/480 loses the most to them because its PROM runs on the accurate core, which keeps a processor
  busy all the time and has half of one then: 40 s instead of 14.

  Where B2R alone wants more processors than there are, the rule changes nothing: on four logical
  processors, with 8 programs computing on a 4D/480's 8 CPUs, ideas draws 46.0 pictures a second with it
  and 45.7 without (medians of 8 stretches of 4 s each, in turn, in one run).
- **Beside a disk read** CPU 0 loses no tick either: none of 12,245 beside an endless `dd` of the
  raw disk, beside it and 8 computing processes, and beside those alone, with the threads placed as
  above and with 8 processors set from outside (2026-12-19). It takes the placement above and a
  short meeting of the CPUs for a flush ("The fast core's shared context").

## What the CPUs share, and what guards it

**Devices: one lock (the BDL).** Every device model was written for one thread. An SRWLOCK,
`g_bdl` (sys/mt.asm), held:
- by a CPU for a bus access: the cores' `bus_read` / `bus_write` callbacks are wrappers
  (`mt_bus_read` / `mt_bus_write`) that take it around node.asm's;
- by the system thread for its whole step: node_tick for every node, io_tick, mpg_service,
  dev_update, and the host side;
- by the CPU thread that flushes the decoded pages (below);
- by a pipe's thread that delivers what its GEs have for the CPU side ("The pipe's messages").

A disk's transfer holds it while the data is copied between the host's buffer and the guest's memory:
1.1 us for 64 KB (2026-12-19, the routine alone; [ioboard.md](ioboard.md) "SCSI DMA").

**What goes without it**, because a CPU does it all the time:
- the SBCC's locks ("The hardware's locks");
- stores for the graphics, which are gathered ("The graphics' stores");
- **the boot PROM**: its window is read-only (node.asm `lr_prom`), so mt_bus_read passes it straight
  to node_bus_read. When the fast core fetched PROM code one word at a time through bus_read, 8 CPUs
  in the PROM after IRIX's shutdown ran 3-4 MIPS each with the lock (one sizing memory, seven
  spinning), and IRIX's shutdown took 35 s instead of 6 (2026-11-08). The fast core
  runs the PROM from decoded pages of its ROM window ([fast-core.md](fast-core.md) "Decoded pages
  and memory"), so only the PROM's data reads come this way;
- **the IO3's 16 MHz counter** (`PA_IOTIMER`, 0x17f44000), which IRIX 5.3 reads as it enters the
  kernel and as it leaves it. On host time it is the host's clock, the same for every CPU
  ([ioboard.md](ioboard.md) "The counter").

Each of these takes the lock all the same while the device trace (`-t`) is on, and after stores that
are still gathered.

Lock order: the BDL, then the pipe lock. A CPU waiting for room in the pipe's ring holds the BDL,
and services the ODMA queue itself while it waits, as it did with -H alone. A pipe's thread takes
the BDL only when it doesn't hold its pipe lock. The main log buffer is only written under the BDL
(or by the pipe thread, which has its own).

**Interrupts.** On one thread `node_update_pins` calls `r3k_set_pins` straight away. That writes
the CPU's Cause, which its own thread also writes. With threads, a node's pins are only given to the
core by the CPU's own thread:
- on the CPU's own thread (its bus access raised it): straight away, as before;
- on any other thread (the system thread's ticks, another CPU's SBCC message, the IO board):
  `node_t.pins` is set, `pins_dirty` is set, and the CPU thread's event is signalled. The CPU
  thread gives the pins to the core (`mt_pins`) before each quantum and whenever it wakes.

A CPU sees another thread's interrupt at most a quantum late (4000 cycles, or 64 µs of the CPU's
clock if that is more: 16,000 cycles at 250 MHz; some 10 µs of host time). IRIX's cross-CPU
interrupts (TLB shootdowns, the scheduler's) come through SBCC messages, so they work the same way.

**Memory.** Guest RAM is host memory, read and written in place by every CPU thread. Host x86 is
TSO, stronger than anything IRIX on the R3000 assumes. IRIX's locks are SBCC locks, whose take is a
`lock cmpxchg`, a full fence, and whose release is a store, which TSO keeps after every store and
load before it. So what a CPU stored before it released a lock is seen by whoever takes it next.

**A store writes its own bytes and no others.** SWL and SWR write one to four bytes of a word, and
so can a store to a device that is memory. Such a word can't be read, changed and written back
whole: a byte of it that another CPU stores in between would be gone (two programs, one storing
unaligned words and the other the bytes beside them, lost 27,643 of 26.4 million bytes so in 3 s on
the 4D/480). It is a byte-masked store (`vmovdqu8` with the byte enables as its mask: r4k/r4k.asm
`k_st_lanes`, the page JIT, node.asm `merge`), and none is lost. It takes 2.7 ticks (2.4 the other
way). On a host without AVX-512 the word's bytes are stored one at a time instead (2026-12-25,
`V3_LANES`: [host-cpu.md](host-cpu.md)): another CPU may see some of them before the others, never
one that wasn't stored. C compilers make these stores for unaligned data (packed structures,
`bcopy`'s ends), so neighbours in one word that different CPUs write are met in ordinary programs.

### The hardware's locks

IRIX on these boards locks with the SBCC's 65,536 locks ([sbcc.md](sbcc.md)): a read takes a lock, a
write of 0 releases it, and nearly every bus access of IRIX's own is one of the two. A system call
takes some five (2026-12-18: 535,243 takes and 534,014 releases in 437 ms of eight processes making
system calls). If each held the BDL, those eight would wait for each other, and a call take 72 us
instead of 4.

So a lock's eight copies, one for each CPU's SBCC, are one quadword (`sync_locks`), a take is one
`lock cmpxchg` of it and a release one store (`sbcc_take`, `sbcc_free`). Any thread may call them
without the BDL, and the first to get there has the lock, as on the Sync Bus. Both of the SBCC's
windows go through the same quadwords, on one thread too. A single word's take or release is done
that way (`mt_bus_read`, `mt_bus_write`); anything else there, such as a write that isn't 0, takes
the BDL.

### The graphics' stores

What a program draws comes to the pipe as stores: words into the MPG's FIFO, and 3-way transfers,
three stores for a line of memory ([re-mpg.md](re-mpg.md)). Handed to the pipe's thread one by one,
each under the BDL, they would take 107 ns of a CPU's time for each word that comes out, against 49
in batches, with every other CPU's devices waiting behind them.

So the CPU's own thread keeps them, without the lock (`gat_t`, up to `GAT_MAX`), and gives them to
the pipe together (`gat_out`, `pipe_fifo_n`):
- when there is no room for the next, or the next is for the other pipe;
- before every other bus access of the CPU's, under the same hold of the lock: so what it asks the
  MPG, a lock it frees and an interrupt it sends come after them, as on the bus;
- when its thread comes out of the core, so none waits longer than a quantum.

A 3-way line's words are read from memory as its special store is made (`mpg_gather_3way`). Not
gathered are partial stores to the FIFO, the CP's commands 0x3fd to 0x3ff, which the MPG acts on
itself, and what follows one of those while an IDMA waits for its configuration (`g_mpg_open`).

Two CPUs that order their stores by memory alone would see the gathered ones late. IRIX and its
libraries use the hardware's locks for that, which are bus accesses (INFERRED: no such pair is known;
a process has its pipe to itself).

### The pipe's messages

What the GEs store for the CPU side, the words of an output DMA and interrupts, waits in a queue
(`oq`, [re-threads.md](re-threads.md#the-pipe-thread)) until `mpg_service` carries it out. The
system thread's passes come only every 0.25 to 0.5 ms, and a message and the end of its hold take a
pass each: IRIX's texture loads, a message or two each, would wait a millisecond apiece. So the
pipe's thread does it itself after each batch (`mt_pipe_msgs`), when the BDL comes free within some
microseconds; otherwise it wakes the system thread (`mt_kick`). The Onyx's threads use the same
function.

## The fast core's shared context

All CPUs share one context: the decoded pages, code[], the page JIT's memory and tables, and
fxidle's watch list (`fx_ctx_t`, and the core's own `r4k_ctx_t` behind it). With threads
(`r3k_fx_threads`) the CPUs may run in it at once, by the rules of r4k.inc section 15. The Onyx's
threads have the same ones, since the core is the same source ([r4k.md](r4k.md) "Host threads").

**Under the context's spin lock** (`r4k_ctx_t.lock`): decoding a page, making a block, decoding a
stale word again, a page's blocks dying, the link of a direct call, what DMA marks. All of it is
rare once a program runs. Whoever comes to decode or to make a block looks again after taking the
lock, as another CPU may have done it.

**Stores into decoded pages** stay lock-free: a store writes RAM, then reads code[], and marks
the word's record stale (a byte store). A record is read as one qword, so a CPU running
it sees either the old record or the stale one.

**Two counts** tell each CPU what the others have done: `gen` moves when a page has been decoded,
and `pgen` when decoded copies are gone. Before each run a CPU compares them with what it last saw
(`r4k_sync`), and brings its own translation cache and fetch window up to date.

The races, and what closes them:
- *A page decoded while another CPU writes into it.* The decoder works from a copy of the page's
  words, publishes the page (`pages[]`, code[]), fences, then compares RAM with its copy: a word
  that changed is marked stale. A store after that sees code[] and marks it itself.
- *A block made while another CPU writes a word in it.* The block is published (cover bits, then the
  table entry), then after a fence the records it was made from are looked at again: if one is now
  stale, the page's blocks die. DMA writes RAM first, fences, and marks then.
- *A stale word decoded again while a block is made from the old one.* That happens under the lock,
  and after the page's blocks that have the word in them have died, so its mark stays while a block
  is being made. The word is read once more after a fence, and is stale again if it changed. Without
  the lock a CPU could take the mark away just before the maker of a block looks for marks, and the
  block with the old word would stay until the next store there. A program that keeps rewriting
  small functions while other processes call them shows it (`code.c` in
  [tools/cputest](../tools/cputest/README.md)): with seven processes calling, 3 of a hundred calls
  ran code that had been replaced on the Onyx; with the lock none does, of 5,900 million there and
  of 14 to 24 million a run on the 4D/480 (2026-12-23).
- *A device's data.* What a device has written is made known to the core once it is in RAM
  (`l2_written`, `r3k_fx_written`), a page of a transfer at a time: made known before they are
  written, a CPU that looks in between would keep the old bytes.
- *A page that loses its decoded copy*, because it holds data now ([fast-core.md](fast-core.md)
  "Decoded pages and memory"). That happens under the lock, and not while the page is the fetch
  window of the CPU that finds it out. Another CPU that runs there goes on in the old copy until its
  next run at the latest, as if from an I-cache; the copy's memory isn't used again before the next
  flush.
- code[]'s bits are set and cleared with locked OR / AND everywhere (fxidle's FXC_WATCH and
  FXC_CODE share the byte).

What isn't closed: a store's read of code[] can pass its own write to RAM (the store buffer) while
another CPU decodes that page *for the first time*. The decoder then compares RAM with its copy too
early, and the store doesn't see that the page has code. And a store that has a key for a page in
its CPU's translation cache doesn't look at code[] until that CPU's next run ("Watched lines").
Either takes a page that has never run, written and run in the same instant by two CPUs with no lock
between them, which IRIX has no reason to do (INFERRED). A fence in every store would close the
first, or one in the decoder that reaches every CPU (FlushProcessWriteBuffers), for which the core
would need a new callback.

**IRIX 5.3 does write code that other CPUs are running**: the first word of its TLB-miss vector, at
0x80000000. While a process that shares its memory (`sproc`) runs on any CPU it is `lw k1,
0xffffa15c(zero)`, else a branch: `utlbmiss_resume` changes it when the first comes in and the last
leaves (`need_utlbmiss_patch`, under `utlbswitchlock`; found 2026-12-19 in the kernel's code). On
the hardware a CPU may run the old word for a while, and either word works at any time. Here a CPU
sees the old record or the stale one, and the native refill compares the vector's words each time.
Tested on 2026-12-19, on the fast core of that time, with programs that make such processes come and
go while others are started: some 474,000 rewrites, 6,000 a second, nothing wrong.

**Flushes** (the arena or the JIT memory full) drop every decoded page and block, so no CPU may
be running from them. With threads the core never flushes on its own:
- a full arena sets `flush_req` and runs the instruction from a scratch record, a word at a time
  (as a fetch outside RAM does);
- a full JIT memory sets `flush_req`, and the pc's table entry becomes `kj_interp`.

Each CPU thread looks at `flush_req` between quanta and joins a barrier. The first to arrive signals
the others' events, since an idle one waits on nothing else; the last takes the BDL (DMA's
r3k_fx_written reads the pages too), clears the request, flushes (`r3k_fx_flush`) and signals them
again. They look for that for some 15 us (`BAR_SPIN`), then sleep. Every CPU thread runs a
serialising instruction (CPUID) as it leaves, since the JIT's memory is about to be written again.

They mustn't spin for long: with 8 CPUs on 8 cores and the system thread going round for a disk, no
core is left for the last one to arrive on, and each flush would stop the machine for some 12 ms.
Nor may there be many: a read that passes the headers of a kernel image on the disk asks for one
only while the machine starts ([irix-fixes.md](irix-fixes.md#when)).

### Watched lines

A store to a page that holds no code goes straight to RAM by a key in its CPU's translation cache,
and doesn't look at code[], where fxidle marks the pages whose lines an idle CPU watches. So once
fxidle has marked a page that wasn't marked before, it calls `r3k_fx_watched`, which moves `gen` and
waits until every CPU has ended the run it was in or begun one since: from then on all of them look.
Then fxidle compares the lines with RAM, as it does anyway, and finds what was stored before. The
wait ends after some 15 us at the latest (`FX_GRACE`); if a CPU took longer, its store may have gone
unseen, and the system thread's next pass finds it ("Idle CPUs").

## Idle CPUs (fxidle)

fxidle ([fast-core.md](fast-core.md) "Idle CPUs (fxidle)") runs on every CPU's thread at once.
The same code runs on one thread; one probe at a time is one case of it. For threads:
- **its scratch is per CPU**: snapshots, hashes and lines;
- **the watch list** (wlines, wmask) changes under a spin lock; the stores that read it don't take
  it. A page keeps FXC_WATCH for as long as one of its lines is listed: a mark cleared for a moment
  would let a store by unseen until the system thread's next pass;
- **wake is per CPU**: a store ORs its watchers into `wake` with a locked OR, and each CPU takes
  only its own bit (lock btr) at its fxi_skip;
- **the lines' values**: the probe keeps each line's 16 bytes as it first reads it. After listing
  the lines it compares them with RAM: a line written between the probe and the listing (a
  store that missed FXC_WATCH) means not idle;
- **the wake call**: a store that wakes CPUs calls `fx_ctx_t.wake_fn` (the system's mt_wake),
  which signals their threads' events.

**An idle CPU's thread sleeps** on its event (`IDLE_MS`, 100 ms, is only there in case), and the
system thread looks after it: each pass compares the idle CPUs' lines with their kept values
(`mt_looks`, `fxi_look`) and wakes those whose lines changed, which covers a store that came before
the line was listed. When a thread wakes it looks at its pins, `flush_req` and the stop, and compares
its lines itself (`fxi_recheck`). Its clock is the system thread's while it is idle ("Time"). (Idle
threads that wake on a timer of their own to look are most of what an idle machine costs the host.)

A CPU that polls in a way fxidle can't prove idle (a loop with a device read, a changing store)
keeps its host thread busy. It only costs its own host thread.

## Time

Every CPU has its own clock (`r3k_t.now`): written by its thread while it runs, by the system
thread while it is idle. The device clock (sys/sys.inc) is either the host's time or cycles:
- **Host time** (the window or --ether, without -f): the devices don't read the CPUs' clocks once
  they run (except each 8254 while IRIX calibrates the CPU's speed, which is that CPU's own cycles).
  The CPUs run as fast as their threads can. After a hold-up the device clock catches up 2 ms at a
  time, as on one thread ([system.md](system.md) 3.7), and here at least 0.24 ms apart (`dev_gap`):
  the system thread's passes can be 3 us apart, and a whole period of the tick would go by before
  CPU 0 has woken for the first one, so that an 8254 gives one interrupt for both.
- **Cycle time** (-f, or neither the window nor --ether): each node's devices run on its own
  CPU's clock; the IO board's SCSI delays on CPU 0's; the retrace on CPU 0's.

The guest's time of day is CPU 0's timer. On one thread every CPU moves together, a round at a
time, and an idle CPU's clock moves with the busy ones. With threads the clocks are kept together
this way:

- **g_time** (sys/mt.asm) is the frontier: the latest clock of a CPU that is running (not idle).
  The system thread keeps it (`mt_time`).
- **An idle CPU's clock is the system thread's.** Each CPU has an `own[]` byte:
  - OWN_SYS: idle, its clock is the system thread's;
  - OWN_CPU: running, its own thread's;
  - OWN_BUSY: mt_time is writing it.

  A CPU thread gives its clock up after fxi_after finds it idle (a plain store after its last
  write: x86 keeps the order). It takes the clock back before it runs (`take_clock`, a locked
  compare-exchange from OWN_SYS). mt_time writes a clock only after a compare-exchange from
  OWN_SYS to OWN_BUSY.
- **With some CPU running**, mt_time moves every idle clock up to the slowest running clock, as on
  one thread every CPU moved a round at a time. Skipped cycles are bubbles, as before.
- **In IDLE_STEP steps, ticking the node between them** (`follow`). IDLE_STEP is `g_cpu_hz` /
  200, 5 ms of guest time, half IRIX's 10 ms tick, so no 8254 period is two in one step. An 8254
  latches one interrupt per catch-up, and IRIX acknowledges each one. A busy CPU on the page JIT
  can run 1 G instructions a second (alvinn), so one system pass can be 10 ms or more of its
  clock, and moving an idle CPU 0 that far in one step lost the guest's time of day. A clock stops
  at the step where its node's pins change (the CPU wakes there), or once the CPU is no longer
  idle.
- **A running CPU ticks its own node** (under the BDL) every IDLE_STEP of its own clock, for the
  same reason: the system thread's passes alone left a busy CPU 0's ticks merging.
- **When every CPU is idle** and none is waking (no wake bit, no posted pins), mt_time moves g_time
  and every clock on by IDLE_STEP, never past g_limit. On cycle time the system loop goes round
  again without waiting, so an idle guest goes as fast as the device ticks run, as on one thread.
  Not while a device on host time has work in flight: the pipe thread's ring holds stores
  (`pipe_busy`, -H) or the MPG has something for `mpg_service` (`mpg_pending`). Then the slice waits
  SYS_WAIT like any pass: about 20x real time. Without that check, back-to-back slices ran an idle
  guest at about 1000x real time, and the kernel's wait for the pipe, counted in guest ticks, ran
  out in under a millisecond of host time: the live 3D load failed in 2 of 4 runs (2026-11-08). The
  one-thread loop idles at about 55x. On host time the pass waits as in "The system thread".
- **Skew: a running CPU stays within MT_SKEW of the slowest running CPU** (`g_cpu_hz` / 10000,
  100 us of guest time, about a quantum as on one thread), on cycle time. Before each quantum a CPU
  thread reads every other running CPU's clock (`floor`
  in mt.asm; idle CPUs don't count, they follow). If its own clock is MT_SKEW or more past the
  lowest, it yields its host thread and looks again. Without the bound IRIX brought up 1 or 2 of 8
  CPUs on the first -M boot (2026-11-08): the slaves come up in cboot one at a time under an SBCC
  spin lock, the ones spinning on it through the BDL ran about 25 times slower than CPU 0 in guest
  cycles, and CPU 0 went on to user mode without them (INFERRED: its wait for each slave is counted
  in its own cycles). On one thread the CPUs stay within a quantum of each other, as real ones share
  a clock. The cost is that the whole machine runs at the pace of its slowest running thread.
  - **On host time the threads have no such bound** (`mt_free`). They begin once IRIX has every CPU
    ("Threads"), and no device reads a CPU's clock from then on, so nothing is left that the bound could
    keep in order, while a CPU that stores to a device, slower in guest cycles than one that computes,
    would hold all others to its pace.
- **A waking CPU catches up first** (`wake_clock`), while the bound holds. While idle its clock was
  moved once a system pass, so it would wake as far behind as the last pass was long (often more than
  5 ms of guest time under SPECrate and three demos), be the floor, and stop every other CPU at Skew
  until it caught up. Real CPUs don't stop for a CPU leaving its idle loop. So its thread moves its
  clock up to the others' floor before it runs, as `follow` does: IDLE_STEP at a time, ticking its
  node between steps, stopping where its pins change.
  - **With a tick already due it stays where it is** (`TICK_DUE`), takes the tick, and only then
    goes on to the others: to its next tick if it goes idle again, or up to them if it runs on and
    lets the clocks' interrupts through (`.behind`). An 8254 that comes to its next period while the
    last one's interrupt still waits gives one interrupt for both, and CPU 0 would move past the
    ticks behind the one that woke it: IRIX's clock then counts 2.1 to 2.4 s of 7.92. This way it
    counts 7.81 with one process computing on cycle time, and with 4 or 8 it is right (4D/480, 8
    CPUs, 2026-12-19).
- **IRIX's RealityEngine driver race.** IRIX 5.3's `venice.o` (IP5; base 5.3 and patch 918) wakes
  the deactivated context's waiter (`vsema`) a few instructions before it cancels the deactivation's
  60 s watchdog (`untimeout`). Under -M a woken CPU can re-activate and deactivate the context in
  between, the handler then cancels the new watchdog, and the old one fires 60 s later: "lightweight
  deactivation timed out" and X killed, or a fault in interrupt context. No bound on the skew closes
  the race: a CPU leads the slowest by up to MT_SKEW plus a quantum, inside that window the order of
  two CPUs' events is arbitrary, and the driver's window is a few dozen cycles, so no affordable
  skew closes it. So the driver is fixed in guest memory as the kernel starts
  ([irix-fixes.md](irix-fixes.md#the-deactivation-in-53); `-x` turns the fix off, and the race can
  come back). Other guest code that counts on a window that short is at risk under -M the same way:
  the driver's other wake-ups did, 5.3's and 6.5.22's, and a program could sleep for good
  (2026-12-24, [irix-fixes.md](irix-fixes.md#woken-before-the-watchdog-is-cancelled)).
- **The SCSI controllers' time** is CPU 0's cycles, or the device clock's when that goes faster
  (`scsi_now`): CPU 0's stand while its thread has no host processor, and a disk read
  took as long as that.
- **The pace limit**: with -f and recent window input, pace keeps the guest at host time
  (b2r.asm pace). With -M (`pace_mt`) it sets `g_limit`, a cycle no CPU passes; the CPUs wait
  at it.

## The system thread

While the CPUs have threads, the main loop is this (host/b2r.asm `.mt_go`, `.sys`):

```
loop:
    take the BDL
    host time: dev_update
    dev_due: the retrace when due, the mouse and keys every ms of the device clock
    node_tick for every node, io_tick, mpg_service
    mt_time: g_time, the idle clocks
    every IO_CYCLES of g_time, or 2 ms of host time: the host side (poll_input, console, log,
        gfx_tick, ctl_tick, media_tick, copy_tick, share_tick, irixfix_tick, pace_mt), the stop
        checks, -P
    release the BDL
    a CPU in the boot PROM (mt_over): the threads end (mt_back), and the CPUs take turns on this one
        until mt_ready says that IRIX has them all
    mt_looks: idle CPUs whose lines changed are woken
    mt_places: where the threads may run on the host
    cycle time, every CPU idle, nothing in flight, g_time just moved on: round again at once
    a disk at work, or a question to the shared folders' server: again some 3 us later (SYS_GAP),
        if every CPU that runs has a processor of the host all the same (mt_tight)
    else wait, on a timer and on mt_kick
```

**The wait** is `SYS_WAIT`, 0.25 ms, or `SYS_NAP`, 1 ms, while every CPU is idle on host time
(`mt_nap`), and on host time never past the next vertical retrace, nor on the Onyx past the next
thing that the IO4 has due (`sys_until`; `sys_due`: IRIX's sound driver goes by the
clock chip's interrupt every 0.98 ms, [aso.md](aso.md#time)). Windows' timers come about every 0.5
ms here, so a wait of 0.25 ms takes about 0.5. What can't wait for it ends it (`mt_kick`,
2026-12-18):
- a CPU that wakes while the system thread naps, so that the device clock is right when it runs;
- a disk command's start, or a question to the shared folders' server (`mt_work`, called where the
  device starts): if a command waited for the next pass, a block read would take 0.5 ms instead of
  0.03;
- the pipe's messages, when the pipe's thread couldn't deliver them itself.

On one thread, device ticks come after every round (8 quanta); with threads, with each pass. An
interrupt from a timer or the IO board is at most a wait late, plus the CPU's quantum; nothing waits
for those to the millisecond.

**The stop** (the window closed, console EOF, -c): the system thread sets `g_mt_stop`, signals
every CPU thread, and waits for them. A thread waiting at the barrier gives up when it sees the
stop. Then the report, from settled CPUs.

## The Onyx

The Onyx's threads (2026-12-17) are a design of their own on the R4000 core, and on the R10000's
(2026-12-22), on the same lines: the devices are the system thread's under the device lock,
interrupts are posted to other threads, idle CPUs park, and the core's memory is flushed between
runs. What differs: the devices are always on the host's time, the system thread runs parked CPUs'
clock ticks and short wake-ups itself instead of waking their threads, SC is a compare-and-exchange,
and the threads go beyond one L3 when more are busy than it has cores. [ip19.md](ip19.md) "Threads"
has it; the core's rules are r4k.inc section 15 ([r4k.md](r4k.md) "Host threads").

## Not with -M

- **-B, -E / -X**: they look at every CPU between rounds. The threads are turned off.
- **-g**: the MPG trace records one order. The threads are turned off (as -H is).
- **The accurate core** (`-a`): the threads need the fast core. The accurate core's L2s, write grants
  and idle scheme are one-thread designs.
- **Determinism**: none. Debugging and hang replays stay on one thread (and on the accurate
  core).

## Checking

What a change to these paths is checked with:
- `sh tools/r3kcorpus.sh`: the fast core's shared paths (decode, stale, compile, kill, watch) are
  everyone's; `sh tools/r4kcorpus.sh` tests the same source as an R4000.
- IRIX on scratch disks, headless: boot, hinv's MHz, a restart (`init 6`) and a shutdown, SPECrate
  with every copy validated; on cycle time too, with and without -M.
- The waits and the idle cost of "Measured", with the other CPUs idle and computing
  (`tools/cputest/wake.c`); no byte lost between two CPUs' stores (`edge.c` there).
- That IRIX's clock keeps up with the host's: alone, beside an endless read of the raw disk, beside 8
  computing processes, and beside both. A lost tick shows against the host's clock, and
  against the IO3's counter too ([ioboard.md](ioboard.md) "The counter"; `tools/cputest/clock.c`).
- The 3D load, headless and in the window, under the validation layer: login, the load, shutdown.

On the present fast core (2026-12-23) all of these but the last have been done, and the last without
a window; in one, a session of three minutes ([fast-core.md](fast-core.md) "Status").

With the threads that end and begin again (2026-12-27): on the 4D/480 starts, two restarts in one run
and shutdowns, with 8 programs computing on 8 CPUs before each, on the host's time, with `-u -M`, `-I`,
`-f -M` and `--one-thread`; `mt_over` set from outside 185 times in 40 s while 7 programs computed and
read the disk and ideas drew, every result right (from `mt_over` to threads again 1 ms); IRIX 5.3's
installer from its CD to its prompt; and the desktop and closing the window in each state, in windows
that nobody sees, on a stand-in for the graphics card's driver. Not yet with the card.

## Open questions

- **On cycle time (`-f -M`) other busy programs still slow a Power Series by far more than their
  share** (INFERRED, not measured): the threads begin with the fast core there, and a running CPU always
  waits for the slowest ("Time", Skew), so the machine gets on only while every running CPU's thread has
  a processor at the same time.
- **"WARNING: SCSI0 interrupt is not asserted in Status Word!"** One shutdown in the 8 live -M runs
  of 2026-11-08 printed the CPU PROM's warning. The PROM (ip15prom, near 0xbfc04e10) waits for
  the IO board's bit in the SBCC's per-ID pending word, then reads level 0's status (0x17f60000)
  for SCSI0's INT. OPEN: why the pending bit came without SCSI0's INT. Either a stale bit from
  before the reset or another IO-board source. Its delay loop is ~15 us on the fast core, under
  the model's 20 us reset.
- **One panic of IRIX 5.3 not explained.** On 2026-12-18 one run of that evening's build (a 4D/480,
  8 CPUs on 8 of the host's processors, the console on the graphics screen) crashed as a long typed
  line started four programs. The panic's text went to the screen that wasn't there, and the disk
  with its dump wasn't kept. The builds since have booted and started programs more than 130 times
  without one, 102 of them just as that run did, and the same build 12 times more. Counted and ruled
  out: IRIX's pool of 68 blocks of work for other CPUs ("Ran out of action blocks"), from which its
  serial driver takes one for characters that another CPU writes. Never more than 7 were waiting,
  with the CPUs' threads stopped at random for up to 15 ms too.
- Whether other guest code counts on a cross-CPU window as short as venice.o's ("Time").
- **A disk command reads the host's file with the device lock held** (the images are mapped into
  memory, [scsi.md](scsi.md)). What Windows has in memory costs a memory copy; what it has to fetch
  from a slow disk first holds up every CPU's device accesses and the system thread for as long as
  that takes (from the code; not seen on a host with fast disks).

## Sources

- The code: sys/mt.asm (its header is a summary of this document), host/b2r.asm (the options,
  `.mt_go`, `sys_until`, `pace_mt`), sys/sbcc.asm (`sbcc_take`, `sbcc_free`), r3k/r3k.inc section 14
  (`fx_ctx_t.mt`, `.flush_req`, `.wake_fn`), r3k/r3kfast.asm (`r3k_fx_run`, `r3k_fx_watched`),
  r4k/r4k.inc section 15, r4k/r4kdec.asm (`k_page`, `r4k_sync`), r4k/r4kjit.asm, sys/fxidle.asm,
  sys/node.asm (`node_update_pins`).
- Related documents: [fast-core.md](fast-core.md), [re-threads.md](re-threads.md#the-pipe-thread),
  [irix-fixes.md](irix-fixes.md#the-deactivation-in-53),
  [perf-ledger.md](perf-ledger.md) (sections 6, 10 and 28).
