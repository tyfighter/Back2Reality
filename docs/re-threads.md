# The RealityEngine's threads

The RealityEngine runs beside the CPUs, on host threads of its own, fed by a ring of the CPUs' FIFO
stores:
- **the pipe thread** has everything with an order: the Command Processor (CP) or the venice HLE,
  the merge of the GEs' output, and the raster stage ([gfx/pipe.asm](../gfx/pipe.asm));
- **the workers,** in venice JIT, run the Geometry Engines, a thread each
  ([gfx/gework.asm](../gfx/gework.asm));
- **the Vulkan thread** makes every Vulkan call ([gfx/vkthread.asm](../gfx/vkthread.asm)).

The CPU side's partners are in [sys/mpg.asm](../sys/mpg.asm) (`oq_put`, `mpg_service`, `odma_run`)
and [host/b2r.asm](../host/b2r.asm) (`gfx_tick`, `gfx_frame`). Several pipes
([re-pipes.md](re-pipes.md)) have a set of threads each, and the threads of one never wait for
another's. The CPUs' own threads are in [cpu-threads.md](cpu-threads.md), the measurements in
[perf-ledger.md](perf-ledger.md).

## Status

- **The default with `-G`.** `-u` keeps the pipe on the CPUs' thread; so do `-a` and `-f`, unless
  `-H` is given, and `-g`, the MPG trace, so that both sides are recorded in one order. `-1` keeps
  the GEs on the pipe thread, `--vk-inline` each Vulkan call on the thread that makes it. CPUs on
  threads of their own (the default with several) turn the pipe thread on, so that no CPU's thread
  calls Vulkan.
- **With the venice HLE,** the default for the microcode it knows ([re-hle.md](re-hle.md)), the CP
  and the GEs are idle, and so are the workers.
- **The workers are exact:** the pipe's output is the same, word for word, as when the GEs run one
  after another, with eight GEs and with the Onyx's twelve. The pipe against the CPUs isn't
  deterministic: it runs on host time. Debugging and repipe's replays use `-a` or `-u`.
- **Placement.** Before the threads start, `mt_place` holds the process to one logical processor of
  each core of the host's largest L3 ([sys/mt.asm](../sys/mt.asm)), unless its affinity was set from
  outside. With CPUs on threads of their own it may use both of each while more threads are busy
  than those cores ([cpu-threads.md](cpu-threads.md) "Threads").
- **Not checked:** captures (`-K`) with the pipe thread: the lock orders the two sides' VC writes,
  but that order hasn't been compared with a capture's replay.

## The pipe thread

Without it every FIFO store calls `pipe_fifo`, which runs the whole pipe before the CPU goes on:
`cp_fifo`, `cp_run`, `send_run`, `ge_run`, the GEF, the raster stream and Vulkan. The stores are
`mpg_write`'s, a 3-way transfer's and IDMA's (sys/mpg.asm).

### What crosses between the threads

**CPU thread to pipe.** The FIFO stores become a ring of {offset, data} entries, written by the CPU
thread and read by the pipe thread. `pipe_fifo` keeps its name and its callers. With the thread it
only queues the store. `pipe_fifo_n` queues several at once: a 3-way transfer's line (`mpg_3way`, up
to four words) and IRIX 6.2's pseudo 3-way. Where a board has many at once it writes the entries
itself (`pipe_take`, `pipe_give`). `pipe_publish` gives the pipe thread what is queued ("The ring").

**Pipe to CPU thread.** The GE's MPG-side stores already go through a queue: `oq` in sys/mpg.asm,
holding the ODMA list, offset, count and data (`MPG_ODMA_TABLE`, `G_ODMA_OFFSET`, `G_ODMA_COUNT`,
`G_ODMA_DATA`) and the GEF interrupt (`MPG_GEF_INTR`); the names are SGI's, from `ge_mpg.h` and
`ge_g.h` (CONFIRMED). `odma_run` carries them out. It writes guest RAM (with `l2_written`, which
marks decoded code stale) and calls `sbcc_send`, and neither may run beside the CPUs. So with the
thread, `oq_put` only queues. The CPU thread runs `odma_run` in `mpg_service`:
- every round, after `io_tick`;
- while it waits for the pipe (`g_pipe_svc`);
- only when the queue holds something and no GEF message waits for the host's clear;
- only when the pipe lock is free at once (`pipe_trylock`). A busy pipe is asked again next round.

With a thread per CPU it is whoever holds the device lock that runs it: the system thread in its
passes, a CPU that waits for the pipe, and the pipe's thread itself after a batch ("What the pipe
has for the CPU side" below).

Everything else the GE stores stays on the pipe thread, under the lock:
- the packer (`G_PACKER_*`, `MPG_PACKER_*`);
- VC bus writes (0x41 / 0x42, `MPG_VCBUS` / `MPG_VCBUS_FIFO`, to `gfx_vc`);
- `raster_snap_pixel`;
- the retrace sequence id (`G_VER_RET_SEQ`: one aligned 32-bit store the CPU reads at 0x800).

**The pipe lock** is an SRWLOCK (`p_lock`). It covers the pipe's state, the VC bus state in
raster.asm, and `oq`. The pipe thread holds it while it runs a batch of ring entries (at most
`PIPE_BATCH` = 1024) and while it presents. The CPU thread takes it for:
- `gfx_vc` and `gfx_vc_read` (VCWRITE, VCREAD);
- `odma_run`, in `mpg_service`: at the end of a hold, and for the queued stores;
- RESET.

A GEF_INTR_CLEAR takes no lock. It sets `release`, and the round's `mpg_service` runs `odma_run`
under the lock, which it waits for (`pipe_lock`, counted in `p_want`, which the pipe thread checks
before it takes the lock for its next batch; a `pipe_trylock` isn't counted).

**`pipe_sync`** waits until the ring is empty, then takes the lock. With the lock held and the ring
empty, the pipe is idle. Its users:
- RESET (then `pipe_reset`);
- a read of ODMA_COUNT (0x200). The PROM, sash and the kernel ping the microcode by writing
  ~ODMA_COUNT through the FIFO and reading it back, and the answer must be there when they read.
  INFERRED: without the wait, a read could come before the pipe thread has run the ping. After the
  sync the read also runs `odma_run`, for the GE's queued stores;
- the end of the run (`pipe_stop`).

No other register read waits. 0x800 is whatever the GE has stored so far: the real board is
asynchronous too.

**`pipe_busy`** (any thread, a racy read) says whether the ring holds stores the pipe thread hasn't
finished. `-M`'s system thread uses it so that an all-idle guest's time doesn't race ahead while the
pipe, on host time, still has work.

**Presents.** The pipe thread posts them to the Vulkan thread. The window is on a thread of its own
(gfx/screen.asm `ui_thread`). `gfx_tick` splits in two:
- the CPU thread keeps the message check (`scr_pump`: closing the window ends the run);
- the pipe thread runs the rest as `g_pipe_frame` (`gfx_frame`), holding the lock: the pacing note,
  screenshots, capture requests and the present rules. It runs after each batch, and each time the
  empty ring's wait ends.

**Logging.** sys/log.asm's buffer isn't thread-safe. The pipe thread's lines go to a buffer of their
own (`g_log_tid`), written out whole at each newline.

**Two pipes** ([re-pipes.md](re-pipes.md)) have a pipe thread each, and a ring, a lock and an `oq`
each: all of it is in the pipe's `pipe_t`. A CPU's access goes to its pipe's, and the threads of one
pipe never wait for the other's.

### Waiting at the ring

**The ring is full.** The CPU thread waits for room (`cpu_wait`: `g_pipe_svc`, a pause,
`SwitchToThread`). Because it runs `mpg_service` while it waits, a pipe thread waiting on a full
`oq` can't deadlock it. The waits are counted and timed (pstat).

**The ring is empty.** The pipe thread runs `g_pipe_frame` under the lock, sets `r_sleep`, fences,
looks again, then waits in `idle_wait`. That ends at the next store (an auto-reset event, `p_event`)
or after `g_pipe_wait`, whichever comes first. `g_pipe_wait` is half the desktop's refresh period
and at most 4 ms (host/b2r.asm), counted on a high-resolution waitable timer. Without one it is the
plain 4 ms wait (`PIPE_WAIT_MS`). The CPU thread publishes the tail with `xchg`, a full fence, then
looks at `r_sleep`; when it is set, it takes it back to 0 with `xchg` and sets the event only if it
got the 1. One of the two always sees the other's store, and a sleeping thread is woken once. An
event set while the thread found the ring busy anyway (auto-reset) ends its next wait at once, and
it looks again. Every wait of the CPU thread's for the pipe (a full ring, `pipe_sync`, `pipe_stop`)
publishes what it holds first: the pipe can't run stores it can't see.

**`oq` is full** (65,536 stores at first). Behind a GEF message that the host hasn't cleared the
pipe thread makes it larger ([re-mpg.md](re-mpg.md), "A full queue"). Otherwise it releases the lock
and asks for the queue to be run (`oq_force`), which the one-thread model does itself, waits until
`mpg_service` has done it, then takes the lock again and looks again. That is the one place a
CPU-side VC access can come in the middle of a GE's run (GUESS: never in practice).

**Fairness.** SRW locks let the thread that just released the lock take it straight back, so a pipe
running batch after batch could keep a CPU-side `pipe_lock` waiting until the ring drained. CPU-side
waiters therefore count themselves in `p_want`, and the pipe thread lets them in before it takes the
lock for its next batch.

### The ring

`PIPE_RING` = 2^18 entries of 8 bytes (2 MiB). The head (`r_head`) belongs to the pipe and the tail
(`r_tail`) to the CPU thread, each on its own cache line. The CPU thread writes entries behind a
tail of its own (`c_tail`, on a third line with `c_head`, `r_head` as last read, and `c_pub`, the
tail as last published), then `pipe_publish` stores `r_tail` with `xchg`. The pipe thread runs up to
the `r_tail` it last read, reads it again only when it gets there, and stores the head after each
batch, with the lock still held. Each publish takes `r_tail`'s line away from the pipe thread, so
each read of it after one is a miss. With the GEs on workers, a batch that leaves the ring empty
first waits for every send to be merged (`gw_drain`). `pipe_sync` publishes, waits for head == tail,
then takes the lock: by then the batch that emptied the ring has finished.

**Batches.** `pipe_fifo` and `pipe_fifo_n` publish every `g_pipe_pub` stores. The default, 1,
publishes each one as it is made. The emulator's single-threaded run loop sets `PIPE_PUB` = 1024 and
publishes the rest after each round of CPU runs, before any nap (`dev_wait`), so a store waits at
most a quantum ([system.md](system.md) 3.5). CPUs on threads of their own each gather their stores
and give them to the ring together, published once (the Onyx's `fcg_store_n`, [ip19.md](ip19.md)
"Threads"; the Power Series' `gat_out`, [cpu-threads.md](cpu-threads.md) "The graphics' stores").
`c_head` is read again from `r_head` only when the ring looks full (`room`), which then publishes
before it waits.

**Runs.** Both ends of the ring take many entries at a time where they can. The Onyx's FCG asks for
the place of its next stores (`pipe_take`), writes the entries there and says how many it made
(`pipe_give`); at the ring's end, and without the pipe's thread, the place is a buffer whose entries
then go in one by one. So does the Crimson's MPG for what the CPU's queue holds (`mpg_p3way_n`,
[ip17.md](ip17.md#posted-stores-2026-12-20)). The pipe's thread gives venice HLE all the entries of
its batch that follow each other in the ring (`pipe_run`; `hle_run`,
[re-hle.md](re-hle.md#the-decoder)), which takes user commands and their data words and leaves the
rest, privileged commands and in-band words, to `pipe_fifo_now`, one at a time. Within such a run
neighbouring primitives go into one draw record
([re-hle.md](re-hle.md#primitives-that-follow-each-other)), which goes out at the run's end at the
latest: nothing waits for stores that may not come.

**Why batches:** published one by one, every store or 3-way line (at most four words) cost the CPU
thread an `xchg` on `r_tail`, reads of `r_head` and `r_sleep` (lines the pipe thread writes), and a
`SetEvent` whenever the pipe thread, faster than the stores, had emptied the ring and gone to sleep,
as it did every few lines. IRIX's texture downloads go that way: the kernel's texture manager copies
the texels into the FIFO with 3-way transfers (`venice_dmawrite`, `venice_ip17_quad_aligned_32`), up
to five million stores in one of SGIQuake's frames. In that copy loop 45% of the CPU thread's
samples were in `ZwSetEvent` and 37% on the handshake, 3% the guest's own instructions. With the
batches a download of a million stores takes 38 ms instead of 72 (2026-11-30).

**An empty ring.** A pipe thread that has just run stores looks at the ring a while longer before it
sleeps. While a program draws, the next batch is mostly a few microseconds away, and going to sleep
and being woken costs both threads more than that: the CPU's thread spends some 5 us in `SetEvent`.
For how long goes by its last sleeps (`look_len`): after one that stores ended within 2 ms
(`PIPE_SOON`) it looks for twice as long as before, up to 500 us (`PIPE_LOOK`), after a longer one
for half as long, down to 20 us (`PIPE_SPIN`). So it stays awake through the gaps in a game's frame,
some 100 of them, while the few words of a pointer or a clock, far apart, bring no long look. With
no processor of the host to spare the look is 20 us again (`g_pipe_spare`, sys/mt.asm
`mt_place_for`).

**What the pipe has for the CPU side.** The GEs' messages and ODMA words wait in a queue (`oq_put`)
until the CPU side takes them (`mpg_service`). A guest that waits for one, `glFinish` or a query,
has it as soon as it is there:
- on one thread the pipe's thread ends the run loop's nap after a batch that left something
  (`nap_end` in host/b2r.asm; [timing.md](timing.md));
- with the CPUs on threads it delivers it itself after each batch (`g_pipe_msgs`, sys/mt.asm
  `mt_pipe_msgs`).

## The GEs on workers

In venice JIT each Geometry Engine (eight i860s, the Onyx's twelve) runs on a host thread of its
own, a worker. The pipe thread keeps everything that has an order: the CP, which deals the packets,
and everything after the GEs, which a merge feeds in the serial order. The CP's side is in
[gfx/cp.asm](../gfx/cp.asm) (`send_run`, `h_end`, `h_tcopy`), the shared translations are in
[gfx/i860jit.asm](../gfx/i860jit.asm), and the GEF conversion's second copy is
[gfx/gef.asm](../gfx/gef.asm) assembled with `-dGEF_W` (`gefw.obj`).

### Dealing, running and merging

- **Dealing.** In worker mode `send_run` hands its packet to `gw_send_run`, and the CP goes on
  without waiting. The packet becomes an entry in the send ring and an index on its GE's queue. The
  entry (`gws_t`, 192 bytes) holds the GE, the command, the mask, the FIFO count and the 32 slots.
  At most `GW_SENDS` = 4096 entries can be dealt and not yet merged.
- **Running.** A worker takes its GE's sends one at a time, in order, and for each does what
  `send_run` did: `ge_send`, then `ge_run` until the GE waits again, then `gefw_flush`. Every GE
  sees the same packets in the same order as on one thread, and different GEs' sends overlap.
- **Output.** Each GE has its own GEF output register, so the GEF conversion runs on the worker
  (`gefw.obj`, with the state at `[rbp]`, the worker's `gw_t.gef`). The words it sends the raster
  and the GE's MPG-side stores go into the worker's record ring, `GW_RECS` = 2^17 records of 16
  bytes. A worker whose ring fills publishes what it wrote and waits for the merge, which takes the
  records of the send it is at as they come. While another GE is waiting to flush the translations
  (below), the merge first moves a full ring's records into a block of their own (`gw_spill`), so
  that its worker can go on: the flush waits for that worker, and the merge may be waiting for the
  GE that flushes.
- **Completions.** A worker ends each send with `{rend, units, tag}` in a completion ring of its own
  (`gwc_t`, 16 bytes). The tag is written last: the worker's sends so far + 1. The ring has
  `GW_COMP` = `GW_SENDS` × `GW_REP` entries, room for every run of every entry dealt. Nothing goes
  back the other way: the send ring's entry is the CP's alone.
- **The merge** (`gw_merge`, on the pipe thread) takes the sends in the order the CP dealt them and
  replays each one's records: a word to the raster (`g_gef_word`, read at each word, so that a
  capture started while the workers run sees it), an MPG-side store to `pipe_out`. So the raster,
  the MPG side (GEF messages, ODMA, VC writes), the feeds back into the CP (`G_FEED_CP` /
  `G_FEED_CP_END`, MPG-side 0x11 / 0x12: SGI's names in `ge_g.h`, CONFIRMED) and the readbacks all
  happen in the serial order, on the pipe thread.
- **The ordering rule.** The merge counts each worker's sends merged (`m_cnt`) and looks at the next
  completion's tag. A send still running is replayed up to the worker's `wpos`, which is read
  between two looks at the tag. x86 keeps loads in order and the worker's stores in order, so a tag
  still missing after `wpos` was read means `wpos` was read before the send ended. (Read after the
  send's state, it could replay the worker's next send as this one's.)
- **Draining.** The CP waits for the merge (`gw_drain`) wherever it would read something a run feeds
  back:
  - after a send whose command isn't on the safe list (below);
  - when the readback stream finds no rectangle queued;
  - in `h_tcopy`, when a skipped copy's read isn't queued yet.

  When a batch leaves the pipe's ring empty, the pipe thread drains before it moves the ring's head,
  so `pipe_sync` sees every send merged. `pipe_reset` drains first too.
- **Translations** stay shared: one block table and arena for all the GEs. Lookups take no lock,
  because an entry's code is written first, then its pc and mode in one store (`HASH_PUT`), and it
  isn't changed until a flush. Making one takes `gw_tr_lock`, a spin lock. Linking a block's exit to
  the next block is one store into the exit's `jmp`, which another GE may be running: the four bytes
  lie inside eight aligned ones, so that the processor can't fetch half of them old and half new
  (`EMIT_EXIT`, [re-ge.md](re-ge.md#translation)). A flush (code DRAM written, or the arena full)
  waits until no other worker is inside `ge_run` (`gw_flush_begin`). A packet-buffer program's `br`
  or `call` command (0x6800001f, 0x68000027) runs in `ge_run` without a translation (`.w_pop`).
- **Waiting.** A worker with nothing queued spins `GW_SPIN` = 512 pauses, giving way with
  `SwitchToThread` every 128. Then it sets its `.sleep` flag, fences, looks again and waits on its
  event for at most 100 ms. The CP sets the event only for a worker that has said it sleeps. The
  merge spins: a send takes about half a microsecond.
- **Sharing.** Every worker reads `g_gw_on`'s cache line in its runs, so nothing on that line is
  written while they run. The pipe thread's variables are on lines of their own. (With them on that
  line the workers were no faster than one thread.)

### What feeds back into the CP

The CP may deal past a send only if that send's run can't change what the CP reads next. Two outputs
can: `G_FEED_CP` stores (MPG-side 0x11 / 0x12, entries into the CP's FIFO) and a raster read (0x4194
= 0xC, a rectangle for the CP's stream).

The GE commands' names here are SGI's `gecmds.h` names (IRIX 6.0 `gl_dev`), carried to 5.3's and
6.2's `ge.u` by matched routines (the microcode report's Appendix B: INFERRED); the CP commands' are
RealityEngine2's (`gl/fcg_xcpcmds.h`), reached through RE2's numbering (Appendix A: INFERRED).

- **The survey (2026-11-10).** A temporary counter in `send_run` (not kept) noted every send's
  command and whether its run fed back. It ran over 78 recorded traces: the corpus, the live
  sessions, the demos, skyfly, SolidView, the diagnostics and the 3D load's trace. That was 1.006 G
  sends of 218 commands.
  - One command fed back: 0x58 (`GE_FEED_CP_FROM_GEF`), in 5,116,986 of its 5,116,988 sends. It
    sends what the command before it queued: a copy's 0x2A0, `GE_RECTCOPY`, or a host read's 0x294,
    `GE_LRECTREAD` (INFERRED from ge.u).
  - The other 217 never did, and they make up `gw_safe`'s list: a bitmap of the commands below
    0x1000, plus 0x40000000, 0x6800001f and 0x68000027. A command not on it is waited for.
- **0x294** is u.hi 87's GE command (u.hi 87 is SGI's `cp_lrectread_p`), the setup of a host read
  (OpenGL's glReadPixels, IRIS GL's lrectread: [re/commands.md](re/commands.md#uhi-87)). It is sent
  to every GE. It stores the read's parameters, queues `G_FEED_CP` words and may leave a routine for
  later; it sends nothing. u.hi FF (`cp_feed_cp_from_gef`) then sends 0x58 to one GE, which calls
  that routine, feeds the CP the queued words, and so makes the raster read. INFERRED from the
  listings of both ge.u versions, patch 0918's (`build/re918/ge_u.lst`) and the base one
  (`build/re/ge_u.lst`, no longer kept: checked 2026-11-28), and from counts. In every trace that
  sends u.hi 87 (34 of them, 7 on the 0918 ge.u), none of 0x294's 40.9 M sends fed back, and 0x58
  fed back in 5,118,237 of 5,118,239 (2026-11-12). In the 0918 listing only 9 functions reach a
  `G_FEED_CP` store by direct calls: six command handlers, none of them on the safe list, and three
  routines that some of them leave for 0x58. 0x294's handler reaches none of them by direct calls.
  The 112 indirect calls in its call tree weren't resolved.
- **0x2C4 added (2026-11-15).** The survey's traces were all IRIX 5.3's. IRIX 6.2's
  frame-buffer-to-texture copy ([re-cp.md](re-cp.md) "Frame buffer to texture memory") sends every
  GE 0x2C4 (`GE_PIXELS_BROADCAST`) with 32 of the read's pixels, 8,192 of them a 512 x 512 copy. Its
  runs only take the pixels into the texel loop and write texture memory. The copy's read and its
  `G_FEED_CP` stores come from 0x220 (`GE_FRAMEBUFFER_TEXLOAD`) and 0x58, which are still waited
  for.
  - Off the list, the CP drained every worker after each 0x2C4: shad's frames took 195 ms of the
    pipe thread offline, against 36 ms with the GEs on the pipe thread.
  - On it, 30 ms, with the pipe's output equal to the serial pipe's on shad62, shadow62 and sh3.
    Live, with `-2`, shad went from 4.3 to 28.4 frames a second.
  - Other IRIX 6.2 programs haven't been surveyed.
- **0x508 added (2026-12-23).** `GE_PAGELOAD`, the data of a GE page load: 4,352 packets to every GE
  whenever IRIX 6.5.22 gives the GEs to a program whose heap pages another one's have taken
  ([re-ge.md](re-ge.md#geus-page-tables)). `ge.u`'s routine (6.5.22: 0xFFE8BDE0, in the trap) pops
  them into DRAM and stores nothing outside (CONFIRMED by reading it). Four programs that each draw
  a histogram again and again (`omf hist`, 4 R10000s, `--jit`, no window) got through 416 loads in a
  minute with it off the list and looked as if they had stopped; on it, 5,680 loads and all 2,000
  histograms took 53 s beside two other machines. With the GEs on the pipe thread (`-1`) it is 24 s,
  alone.
- **The check.** If a command on the list ever stores `G_FEED_CP` after the CP has dealt past it,
  the merge logs "gework: FeedCP from a send the CP had dealt past" once (`gw_feedcp_check`). It
  compares the send's command and FIFO count. A readback can't be missed that way, because the
  stream drains when it finds none queued.

### Broadcasts dealt once

A broadcast whose packets are all the same, of a command on the safe list, is one entry
(`gw_send_all`, called from `cp.asm h_end` after `gw_safe`). The entry covers `gws_t.n` GEs from
`gws_t.ge` on, in the order the CP's separate sends would have had. It goes on every worker's queue
with plain stores and one fence before the `.sleep` flags. Other sends are dealt one at a time.

Why: in shad's frame-buffer copies (IRIX 6.2) every GE gets every packet, and most of each GE's are
packets it throws away. A GE writes texels only for its own columns, and `ge.u`'s routine at
0xFFE7C600 skips the rest in a three-instruction loop that pops a packet. Each send had still cost
the pipe thread a 192-byte entry, a locked `xchg` on the worker's queue line, and a merge step
reading the lines the worker had just written.

With `h_conv` switching MXCSR only where a result can round, shad's trace ran 1.37x faster, the 3D
load's 1.15x and ideas1's 1.07x ([perf-ledger.md](perf-ledger.md) section 14).

### Repeated broadcasts

A run of the same broadcast is one entry.
- `gw_send_all` deals a broadcast as an open entry (`gw_open`), on no worker's queue yet.
- The same broadcast again (GE, command, slots, mask, FIFO count) is one more run of it:
  `gws_t.rep`, up to `GW_REP` = 8.
- `gw_publish` puts it out (the queue tails, one fence, the `.sleep` flags) when anything else is
  dealt, before the merge waits, and as `cp_run` returns.
- A worker runs the entry's packet `rep` times, with a completion each (`gw_t.done` counts them).
- The merge takes every GE's first run, then every GE's second (`m_r`), as it took the separate
  entries, so the pipe's output is the same.

- **What the copies cost.** On shad's trace they were 39% of the pipe thread's work, about 4.8 ms of
  a live frame's 13.3 ms. About half of that was dealing the broadcasts, about 320 ns each (8 queue
  tails, a fence, 8 `.sleep` flags). Most of the rest was the CP's helpers, three calls a pixel, and
  about 15% was the merge.
- **`GW_REP` = 8** measured best of 8, 16 and 64. With more, the workers ran out of work while an
  entry grew, slept, and each publish woke them: a `SetEvent` costs the pipe thread about 350 ns a
  worker.
- **Gains.** Offline, shad's trace ran 1.15-1.18x faster; live on the Crimson at 240 Hz shad went
  from 57.3 to 67.8-67.9 swaps a second, and at 60 Hz it took 19% fewer host cores
  ([perf-ledger.md](perf-ledger.md) section 16).

### Texture copies skipped

With IRIX 6.2's microcode and `-J` (off by default), the depth copies these broadcasts mostly came
from aren't sent at all. The CP and the GEs skip a depth copy's rows
([irix-fixes.md](irix-fixes.md#depth-copies-into-texture-memory)). On the workers:
- the CP's `h_tcopy` drains them first when the read isn't queued yet, as `rb_take` does;
- a GE resumes after its rows on its own worker, which then clears its GEF output register
  (`gw_gef_reset`);
- GE 0's two words for the raster stage go into its worker's records like any other (`gw_ge_word`),
  so the merge keeps them in the CP's order.

## Vulkan on a thread of its own

Every Vulkan call runs on one host thread, behind a ring that the other threads post to: draws,
texture decodes and copies, presents, host reads, dumps, a capture's frame buffer out and in, and
texture memory read back. [gfx/vk.asm](../gfx/vk.asm)'s entry points route each call by the caller's
thread, and gfxview does the same with `GFXVIEW_VT=1`. With two pipes there are two such threads and
one queue, each with its lock held. On the 3D load the thread takes 5 to 12% of a core; what it
gains against the same load without it hasn't been measured.

### What is posted, and what is waited for

From `vt_start` on, every Vulkan call is the Vulkan thread's. vk.asm's entry points check who calls:
from any other thread they post an item to the Vulkan thread (`vt_post_*`) and return, and on the
Vulkan thread they run as before. The entry points are `vk_draw`, `vk_tex`, `vk_tcopy`,
`vk_present`, `vk_read_fb`, `vk_read_tm`, `vk_dump_bmp`, `vk_dump_fb`, `vk_fb_out` and `vk_fb_in`.
Items run in the order posted, so the GPU sees what it saw from one thread. The ring holds `VT_RING`
= 64 MiB of items. The thread spins `VT_SPIN` = 4096 pauses before it sleeps. An item that doesn't
fit before the ring's end goes at its start, after a WRAP item that fills the rest. `put` wakes the
thread after the WRAP (`SetEvent`, if it sleeps) and keeps the item's a0 and a1 across that call:
they are in volatile registers.

- **Posted and not waited for:**
  - A draw. The raster's list is handed over without a copy: raster.asm fills the list `g_draw_cur`
    points at, and goes on in the next of `VT_LISTS` = 3. It waits only if the Vulkan thread is
    still recording that list. A list goes when something has to come after it (a present, a decode
    over a texture it draws, a copy), when it is full, and when it has `DRAW_SEND` = 4,096 entries
    and this thread has nothing to do (`vk_send`): then a frame is recorded while the raster makes
    it.
  - A texture download's decode, with its words copied.
  - A texture copy.
  - A present, with a copy of the display tables as they were when it was asked for. raster.asm
    keeps writing `disp_master`, and a present that took the tables when it ran would show a frame's
    tables early or half changed: the flicker vk.asm's header describes.
- **Waited for:** a host read (`vk_read_fb`: the raster needs the pixels now), a dump, a capture's
  frame buffer out or in, and texture memory read back (`vk_read_tm`, gfxview `-X`). Each of these,
  and a present, first posts the draws pending, as vk.asm called `vk_draw` first. Also another video
  format (`disp_format`, `IT_FORMAT`): the images are made anew here, while the CPU that loaded the
  format, and the pipe, stand still.
- **The windows' own thread never waits for this one.** Making a swapchain can send messages to the
  window, so a wait the other way round could hang both
  ([window.md](window.md#a-swapchain-for-each-size)).
- **pstat:** the timeline's present asked for stays with the poster (the pipe thread's list, with
  the swaps). The swaps also go with the item (`IT_PRESENT`'s a1, `vx_swaps`) for `vk_present`'s
  statistics: `g_swaps` read on this thread can already count later swaps. A present made
  (`win_show`: its count and its timeline event) and the `vk_draw` and `vk_present` counters and
  times are the Vulkan thread's; so the timeline's list of the pipe's events has two writers, which
  take their slots with `lock xadd`.

## Checking a change

- **The ring and the pipe thread:** `GETEST_THREAD=1 getest -t trace out.bin` replays a trace's FIFO
  stores and RESETs through them, and the pipe thread makes every result record: out.bin must equal
  repipe's, as plain `-t`'s does. The emulator's side (the MPG locks, `mpg_service`, presents) is
  checked only live.
- **The workers:** `getest -t TRACE OUT` with `GETEST_NOLOG`, `GETEST_WORDS` and `GETEST_MPGW` (the
  raster word stream and every GE store to the MPG side, in order), with and without `GETEST_GW`
  (and `GETEST_THREAD`): the outputs equal byte for byte. Run each several times, because the
  merge's races show only sometimes.
- **For the records, the translations and the flush:** a trace replayed for minutes on the
  emulator's threads (`GETEST_THREAD`, `GETEST_PUB` and `GETEST_GW`), 12 to 16 replays at once,
  counting those that crash or hang. A boot is the one to take: its GEs load microcode, which
  flushes, while the textport program fills a ring. (A deadlock and two races that had been there
  from the start hung or crashed 32 of 2,253 such replays; none of 9,436 since, with eight and
  twelve GEs, 2026-12-11 to 2026-12-23.) A getest made to flush far more often finds in minutes what
  otherwise takes hours.
- **The Vulkan thread:** gfxview's frame buffer and screen byte for byte the same with it and
  without, with an empty validation log; [tools/re/regress.py](../tools/re/regress.py) runs every
  gfxview on it.
- The first live run of a change goes under the validation layer with BREAK.

## Open questions

- **Placement.** `mt_place` holds the process to one logical processor of each core of the largest
  L3: 8 for the CPU thread, the pipe thread and the 8 workers, plus the Vulkan thread with `-2`, the
  window's thread and the waker. That was the best of three masks on the 3D load (gwF 168.5 swaps a
  second, against 157.8 on 0xffff and 145.6 on 0x55555555: perf-ledger.md section 1). Placing each
  thread on its own hasn't been tried, and no mask was measured with the Onyx's 12 workers.
- **The workers' waiting.** On the 3D load each worker was about a quarter of a core, roughly half
  of it work (INFERRED from the units a second and the GE code's speed, not measured per worker). On
  shad's trace a single send found its worker asleep 1.13 M times, and each `SetEvent` cost the pipe
  thread about 350 ns: about 0.4 s of its 4.2 s, about 1 ms of a live frame. `GW_SPIN` was tuned on
  the 3D load, for host cores against swaps.
- **A run without end.** The merge moves at most 64 rings' worth of records out of the way
  (`GW_SPILLS`, 128 MiB). A GE that stored more than that in one run while another waited to flush
  would hang both. Not seen: the most in the traces looked at is 655,888 records, five rings.
- **IRIX 6.2's other programs**: whether a command they send needs adding to the safe list. Only
  shad's traces were surveyed.
- **pstat** doesn't time the workers' GE runs: its "GE runs" reads 0 with them.
- A full `oq` lets a CPU-side VC access into the middle of a GE's run (GUESS: never in practice).

## Sources

- Code: the headers of [gfx/pipe.asm](../gfx/pipe.asm), [gfx/gework.asm](../gfx/gework.asm) and
  [gfx/vkthread.asm](../gfx/vkthread.asm); [sys/mpg.asm](../sys/mpg.asm) (`oq_put`, `mpg_service`,
  the ODMA_COUNT read, RESET), [host/b2r.asm](../host/b2r.asm) (the options, `gfx_tick`,
  `gfx_frame`, `g_pipe_wait`), [sys/log.asm](../sys/log.asm), [sys/mt.asm](../sys/mt.asm)
  (`mt_place`), [gfx/cp.asm](../gfx/cp.asm), [gfx/i860jit.asm](../gfx/i860jit.asm) (`ge_run`
  `.w_pop`, the translation lock), [gfx/vk.asm](../gfx/vk.asm) (`VT_ROUTE` at each entry point),
  [gfx/test/getest.asm](../gfx/test/getest.asm).
- SGI's microcode, `ge.u` of patch 0918; SGI's names: IRIX 6.0 `gl_dev`'s
  `usr/include/VENICE/ge_mpg.h` and `ge_g.h` (CONFIRMED), and the microcode report for the CP's and
  the GEs' commands (INFERRED).
