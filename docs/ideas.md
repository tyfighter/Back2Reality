# Ideas not started

What the work on B2R came upon and left: each with the measurement behind it where there is one, how
it could go, and what to watch. None of it is begun. What an idea would gain is a GUESS wherever no
measurement stands beside it. How things are now is in the documents that each entry links to; their
sections "Open questions" have what isn't understood yet.

Decision (Ty, 2026-12-20): "Document any ideas, but don't start them." An entry is started on Ty's
word, and leaves this page when it is done or has been tried and dropped.

## Drawing

- **The Crimson's second display through the CPU's queue.** A program's drawing words for the second
  pipe go to the board one store at a time: a scene of the sgironwail port runs at 31.9 frames a
  second there and at 58.7 on the first display ([perf-ledger.md](perf-ledger.md) section 36). Their
  page is B2R's own rule (the fix `pipe1-3way`, [irix-fixes.md](irix-fixes.md)), so it could move
  into the queue's window of 64 KiB, beside the first pipe's, with the core as it is; `p3way_post`
  (sys/ip17.asm) would take the pipe from the offset. To watch: each pipe's latches are its own, and
  test/crimsontest.py must send through both.
- **The queue on an Onyx with one thread** (`--one-thread`, or one CPU): each store goes over by
  itself ([ip19.md](ip19.md) "Threads").
- **A map where the pipe's thread can't keep up** (sgironwail's `qbj3_radiatoryang`): of the 32.2 ms
  a frame of the game's main process, 9.7 were waits in functions that only store into the pipe.
  That was before primitives shared records (section 34 of the ledger): measure again first.
- **A record kept open from one batch of the pipe's thread to the next.** The end of the entries
  that the thread has sends the open record out
  ([re-hle.md](re-hle.md#primitives-that-follow-each-other)), so a thread that keeps up makes more
  and shorter records than one that is behind. It would have to go out when the ring stays empty, or
  the last primitives would wait for the next command.
- **OpenGL's sending of vertices:** 23% of the CPU thread's time in a heavy scene on the Crimson,
  half of it in the array routines (`__glvenDrawArraysNCV` and its siblings), half in `glVertex3fv`,
  `glTexCoord2fv` and their like, a call a vertex. A routine of B2R's for a whole array would be the
  texture search's way ([irix-fixes.md](irix-fixes.md#the-search-of-a-boards-textures)), in SGI's
  library instead of the kernel.
- **Loading textures.** A program that loads more than 24 KB by DMA sleeps until the pipe is empty,
  and each texture that the driver converts (its ioctl 0x2738, some 2,000 in the load of one map)
  waits for the pipe and then for the DMA back.
- **The texture driver's other lists**
  ([irix-fixes.md](irix-fixes.md#the-search-of-a-boards-textures)): in a heavy frame `is_loaded`
  takes 0.32 ms, making room 0.26, the new copies 0.23, choosing places 0.16. They could go the way
  of the search. IRIX 5.3's driver hasn't been looked at.
- **The renderer's search for a register** (`gfx/raster.asm` `.pt_find`, once for each passthrough
  word), by the entry's address instead of its number: 23 bytes less, and in a test viewer 3% off
  the renderer's CPU time in the recording with the most words, 1 to 2% over seven (2026-12-29).
- **A lost device made anew.** After Windows has reset the graphics driver a machine runs on without
  a picture until it is switched off and on
  ([re-renderer.md](re-renderer.md#when-the-driver-stops)). `vk_gone` would make the device and the
  pipes' objects again. What was only on the card is lost: the frame buffer, and the words that
  copies put into texture memory (the CPU has the others too). For the frame buffer the guest would
  have to paint everything once more.
- **Long jobs cut into pieces.** Windows ends a job of more than two seconds. The emulator hands one
  over for each frame, or once a refresh where a program doesn't swap its buffers, and a graphics
  card that is part of a processor can take longer than that for a very full one. `vk_draw` could
  hand over what it has after so many entries or pixels. How long the longest job takes on such a
  card hasn't been measured.
- **Pixel buffers** (OpenGL's GLX_SGIX_pbuffer on IRIX 6.5.22, and IRIS GL's hidden buffers of the
  ImageVision Library: [re/hle-irisgl.md](re/hle-irisgl.md#uhi-40-1-word-ildraw)). SGI's demo Brush
  paints into one, and neither mode has them: in venice HLE its canvas stays grey, in venice JIT
  what it paints there goes over the desktop, and its copies bring pieces of the screen. What the
  GEs do with one is CONFIRMED from 6.5.22's `fcg_ge.u`: the buffer's number (Brush's is 0x38) comes
  in p.hi 1D's word 3, bits 31:24 (GE_VALIDATECLIP, 0xFFE8B3E0), and `sub_FFE7EA60` adds it to each
  of the five 6-bit fields of the pixel layout (the raster's 0x8005), as GE_OPENGL_CONFIG does
  (0xFFED68D4). So the colours lie from word 4 + 0x38 of a pixel's 64 on, where no window is shown
  from. p.hi 37 {x, y, buffer} (GE command 0x6C0, 0xFFE8B370) names the same for what reads and
  copies take. Brush sends one glDrawPixels of 1020 x 912 into the buffer and then 46 glCopyPixels
  from it into its window. It would take a part of the frame buffer for hidden buffers, chosen by
  0x8005's fields in venice JIT (`raster.asm`, `raster.comp`, `raster.c`) and by word 3 in venice
  HLE, and p.hi 37's origin and buffer in every copy and read. IRIS GL's `ildraw` and `ilread` are
  INFERRED to work the same way; no recording has one.
- **Draws into two colour buffers at once in venice JIT.** After glDrawBuffer(GL_FRONT_AND_BACK), or
  IRIS GL's `frontbuffer(TRUE)` beside `backbuffer(TRUE)`, the GEs load a fragment program with two
  writes: 0x8044 = 0xFFFFFF8F and 0x8045 = 0xFFFF7F8E, inverted `0000 0070 0000 8071`, buffer 0's
  write and then buffer 1's, where a draw into one buffer has `0000 8070` or `0000 8071` (CONFIRMED
  by the panel of SGI's demo space, 295 primitives). `td_list` ([raster.asm](../gfx/raster.asm)),
  `raster.comp` and `raster.c` take one of the two, so what was drawn so is there in every other
  frame only: space's panel flickers under `--jit`, and flight's gauges are missing in the buffer
  that isn't shown. venice HLE draws into both. A record could say "both" as its buffer 3 says
  "none", and the shader's `put` write twice; with blending or a colour mask the program holds that
  mode's entries twice ([re-raster.md](re-raster.md#no-colour-buffer-depth-only)).

The GEs' own list is in [re-ge.md](re-ge.md) ("Ideas for more speed").

## The refresh rate

`-b` runs the retrace at the desktop's refresh rate and tells IRIX so through the video format
([re-mpg.md](re-mpg.md#vertical-retrace)). What could be built beside it:

- **A rate of one's own,** `-b 120` for example: half the load of 240, and 60 and 30 divide it.
  Performer's phases `float` and `limit` are right at 120 as they are. A monitor at 240 Hz would
  show each frame for two refreshes.
- **A format by size and rate,** `1920x1200@120` for example. The size is built (`--size`, and a
  menu: [re-display.md](re-display.md#a-format-of-any-size)), with 60 Hz or `-b`'s rate.
- **Performer's fixed frame rates** above some 100 Hz: it waits by naps of a tick of IRIX's 100 Hz
  clock, longer than a retrace, so that 30 pictures a second become 10. SGI's own setting
  `PFSPINCOUNT=1` cures it (IRIX 6.2 and 6.5; 5.3's Performer has none) and keeps a CPU busy. It
  could go into the login's environment on a disk.
- **Programs that move one step a frame** run faster with the retrace, by their code (from the calls
  that they make). IRIX 5.3: ant, atlantis, chess, distort, mview, newton, projtex, shad, skyfly,
  snoop; 6.2: amesh, distort, mview, newton, projtex, shad, skyfly, snoop, WorkShop's jello; 6.5.22:
  distort, mview, snoop. By the clock, so only smoother: ideas, powerflip, space, tex_cube. The
  kernel keeps a swap interval for each window and counts it in retraces, which holds at any rate
  (blast, which asks for one, shows it). A fix in the guest's memory
  ([sys/irixfix.asm](../sys/irixfix.asm)) could give chosen programs' windows an interval of at
  least the rate over 60: they would move at SGI's speed while the rest runs at
  240. How they are chosen, by a list of names or by hand, is open.

## The MIPS core

One source for the R3000's fast core, the R4000's and the R10000's ([r4k.md](r4k.md) "The page JIT"
and "Regions").

### Regions, the second tier

In the order of what they may be worth:

- The R3000's regions with larger functions (`ko_smax`) and other limits on pages: all of them were
  tuned on the R10000.
- Why a call isn't taken in, counted by reason: calls and returns are three of four ways out of
  regions on the integer programs.
- One region a function with several ways in, in the place of a copy a call.
- Loads of the global offset table folded into constants, with the page's writes watched as code's
  are.
- SWL, SWR, LL, SC, CFC1 and CTC1 inside regions (they end one now); stores to a device likewise.
- **CFC1 and CTC1 translated at all,** on the R3000 first. MIPS I has no conversion that truncates,
  so a program's cast to an integer sets the rounding mode and puts it back: two CTC1 and two CFC1,
  and each of the four leaves the block for the interpreter and comes back. In profiles of five of
  SPEC's programs on the 4D/480 (sixtrack, ammp, apsi, mesa, vpr; 2026-12-29) they were 9% of the
  time, in vpr 21%. A CTC1 that finds its value in the register already, or changes nothing but the
  rounding mode, would need no more than a few instructions in the block.
- One NaN check for two results; a compare kept for a branch that comes later than right behind it.
- Smaller miss stubs: they are most of a region's bytes, though off the main way.
- A direct jump to a region on another page, guarded by its stamp.
- **Look-ups of pages held over a loop's way back.** They are a third to two fifths of the host's
  instructions in regions, nine for each; where the page is known and may only have been left, a
  `lea`, a compare and a jump do. The most to gain is in floating-point loops: on mgrid 29.5% of the
  instructions are look-ups for an address that the loop sets, on apsi 26.8% are for one that it
  sets or counts up. It takes two host registers for each address, and a rule for stores to a page
  that another CPU makes code from meanwhile.
- **Aligned loop heads:** a region's loops begin wherever its code happens to lie. Whether it costs
  anything wasn't measured.
- **A region whose guard refuses for good.** Where a loop's registers hold 32-bit numbers at the
  moment when its region is made, the region is made for such numbers (`ko_sguard`). It looks at
  them each time it is entered, and runs the plain block where one isn't so, however often that
  happens. IRIX 6.5's loop that clears a page gets hot soon after the desktop's start: if it clears
  a page at a 32-bit kernel address just then, it stays in the first tier for all the 64-bit
  addresses that follow. That was so in 2 boots of 48, and a call that maps pages took 10 to 15%
  longer in them (2026-12-29). The refusals could be counted, and the region made anew after some
  hundred.
- The maker of blocks and of regions itself: 8% of the time of SPEC's gcc, whose runs are short, 1
  to 2% elsewhere.

### The first tier and the translation cache

- **One address check for several accesses.** The loads and stores of a block that go through one
  base register, with nothing writing it between them, could share one look into the translation
  cache: the first checks the whole span, the others add their offsets to its host address, and each
  keeps its ordinary way, in cold memory, for when the check fails. GUESS: 3 to 4%. To watch: a page
  of the posted window has the next page's key, so a misaligned address could match it
  ([perf-ledger.md](perf-ledger.md) section 31), and the write mark has to stay before the block's
  first store.
- **The kernel's addresses in xkphys and kseg0** name the physical address, so a block could make
  the host address itself, without the translation cache.
- **Status written with more than IE and IM changed** calls the core (`k_status_changed`), which
  works everything out from the mode each time. IRIX uses few values: a small table would do, or an
  early way out for a value that changes nothing it looks at.
- **IRIX 6.2 writes a wired entry at each system call's start and end** ([r4k.md](r4k.md)
  "Translation and refills"), and the pair's translations go each time. They could stay when the
  write puts back what had been there.
- **16 KiB pages** take four slots of the translation cache each, one at a time, and 64 KB pages are
  left to the kernel's own refill (`lpg_utlbmiss`). Larger slots would help both. Filling a page's
  four slots at once was slower, and a larger cache gave nothing.
- **A translation cache for each address space,** so that two busy programs on a CPU don't take each
  other's slots.
- **Kept translations for fetches:** the question about blocks whose code page lost its entry comes
  first ([r4k.md](r4k.md) "Open questions").
- **After another CPU has decoded a page,** each CPU's next run looks through its whole translation
  cache. A ring of the pages that changed would do, or the keys looked at eight slots at a time.
- **SLT and the branch behind it** as one compare; TLBWI inside a block.
- **An idle loop's proof** kept from one round to the next, instead of made anew.

## Threads and the system

- **IRIX 6.5's hold on a process put off its CPU** until that CPU's next 10 ms tick
  ([ip19.md](ip19.md) "Threads" has the rule and what it costs a program that forks). It is IRIX's
  own behaviour, and taking it out gave little.
- **A disk command reads the host's mapped file with the device lock held:** when Windows has to
  fetch the page first, every CPU that wants a device waits with it.
- **The DUART counter/timer's divisions at every tick** ([ip17.md](ip17.md) "Open").
- **A big map's loads are uneven on a Crimson with 256 MiB:** 4.9 to 7.0 s in sixteen loads one
  after the other, and after six of them the first frame took 0.6 s more. The frames that follow are
  the same each time. GUESS: the game takes about 340 MB there, so IRIX pages. Loads with more
  memory would tell.
- **The Onyx's PROM with many CPUs.** While CPU 0 starts the machine, the others spin in the PROM:
  its wait of 5 s of the CPU's Count took 4.2 s of the host's time with 24 CPUs and 0.8 s with two,
  so CPU 0 is five times slower beside 23 that do nothing. IRIX's idle CPUs are parked, the PROM's
  aren't.
- **The search for IRIX's pointer on 16 GiB** ([input.md](input.md) "On raw motion until IRIX's
  pointer is found"): a slice of 1 MiB a millisecond, so 16 s for all of it. A mouse captured during
  the boot goes over to the host's cursor up to two such rounds after X is up.

## The interface

- **PROM files from an IRIX CD.** `GE8prom.u`, `GE10prom.u` and `io4prom.bin` lie in the packages on
  IRIX's CDs, and [cdfile.py](../tools/irixsw/cdfile.py) takes them off an image, which needs Python
  ([guide.md](guide.md) "The PROM files"). The page *PROM files* could do it itself when a CD's
  image is dropped onto it: read the CD's EFS and the package's list, and undo compress(1).

## Seen once and not explained

- **Skyfly stopped with X** (IRIX 5.3, 2026-11-06, after 179 good frames on the whole screen): X
  went round for good in the kernel's `socket_pair_cmplock`, on the semaphore of the program's
  socket, whose count was -1 and which nobody held (INFERRED: no process had it on its kernel
  stack). It hasn't come back since, on a disk with IRIX's patches. The count may have been lost by
  IRIX itself or by the emulator's memory or locks. If it does come back: start the program again
  and again with input in its first 30 seconds, and trace the semaphore's physical address with `-w`
  if it is the same each time.

## Measure first

SGI's GL programs and SPEC on the Crimson with all that has been done since they were last measured,
and the graphics card's own time ([perf-ledger.md](perf-ledger.md) section 41).
