# RealityEngine overview

B2R emulates SGI's RealityEngine graphics ("Venice" inside SGI) on the MP Bus, the board in the
Power Series and the IRIS Crimson, and the RealityEngine2 of the Onyx, the same pipe behind another
front end ([ip19.md](ip19.md) "The graphics adapter"). This page is the entry point to its
documents. It describes the hardware as far as it is known, the emulator's two graphics modes, the
path a command takes from a CPU store to the screen, the reference model the emulator is checked
against, and how well each part is understood. The board's front end is
[sys/mpg.asm](../sys/mpg.asm); everything behind it is in [gfx/](../gfx/), and the reference model
and the reverse-engineering tools are in [tools/re/](../tools/re/).

The two graphics modes share the MPG, the DG2's display and the frame buffer, and differ in what
runs behind the command FIFO:

- **venice HLE** ([re-hle.md](re-hle.md)), the default for the `cp.u` / `ge.u` pairs it knows: each
  FIFO command a program stores is carried out directly on Vulkan's 3D pipeline, and none of the
  microcode runs. It matches the hardware where a difference would be visible or a program could
  observe it.
- **venice JIT**, for every other image, and with `--jit` for all: the guest's own Command Processor
  and Geometry Engine microcode (`cp.u`, `ge.u`), translated to x86-64 and run; the GEs' output is
  decoded at the Triangle Bus by the raster model and drawn by the Vulkan renderer. Bit-exact
  against the reference model.

## Status

As of 2026-12-30:

- **Machines.** The board is there with `-G` and SGI's EEPROM image of the geometry board
  ([re-mpg.md](re-mpg.md#host-visible-interface)): a RealityEngine with 8 GEs (`GE8prom.u`) in a
  POWER Series under IRIX 5.3 and in a Crimson under IRIX 6.2, a RealityEngine2 with 12 GEs
  (`GE10prom.u`) in an Onyx with R4400s or R10000s under IRIX 6.5.22. A pipe has one, two or four
  RMs, RM4s or RM5s (`--rms`, `--rmtype`), a POWER Series or a Crimson one or two pipes, an Onyx up
  to three ([re-pipes.md](re-pipes.md)).
- **venice HLE** runs IRIX from `gfxinit` to the shutdown on all of them: the X server and the
  desktop, IRIS GL, OpenGL, Performer and OpenGL Multipipe ([re-hle.md](re-hle.md) "Status").
- **venice JIT** draws the PROM's textport and boot screen, IRIX's textport and the diagnostics, and
  everything that venice HLE does. Its CP and GEs equal the reference model record for record on
  every recorded session (`tools/re/regress.py`: 291 checks, 2026-12-29,
  [re-tests.md](re-tests.md)). What the raster model draws and what it lacks is in
  [re-raster.md](re-raster.md) "Status".
- **Threads.** The pipe behind the MPG runs on a host thread of its own, each GE on one of its own,
  and Vulkan on another ([re-threads.md](re-threads.md)).
- **Not modelled:** the interlaced and stereo video formats
  ([re-display.md](re-display.md#video-formats-vof)), and the timing of anything behind the FIFO.

## The documents

The hardware, its microcode and IRIX's software for it are described as a whole, without the
emulator, in a manual in the form of an SGI technical publication: [manual/](manual/README.md), and
typeset as a [PDF](manual/RealityEngine-Theory-of-Operations.pdf). The documents here say how the
emulator models them and give the evidence.

| Document | What it covers |
|---|---|
| [re-mpg.md](re-mpg.md) | The MPG, the MP Bus interface: registers, the command FIFO, 3-way transfers, IDMA, ODMA and the GEF interrupt, the retrace, the VC bus, JTAG, the EEPROMs; `gfx/pipe.asm` behind the FIFO; the `-g` trace |
| [re-cp.md](re-cp.md) | The Command Processor: its microcode format, dispatch, conversions, packets and dealing, streams, the context switch; its translator `gfx/cp.asm` |
| [re-ge.md](re-ge.md) | The i860XP Geometry Engines: their memory map, the i860 model, the GE JIT `gfx/i860jit.asm` and its speed |
| [re-gef.md](re-gef.md) | The GEF beside each GE: the output conversion to Triangle Bus words, the MPG-side registers, the packer |
| [re-raster.md](re-raster.md) | The raster stage: the Triangle Bus as modelled, every primitive, the frame buffer model, textures, readbacks |
| [re-display.md](re-display.md) | The DG2 display generator as modelled: display lists, display IDs, colormaps, the cursor, gamma, scan-out |
| [re-renderer.md](re-renderer.md) | The host renderer: the window, the Vulkan back end and how it draws a list, `gfxview`, pacing, captures of a live run's state for redrawing it offline |
| [re-raster-inventory.md](re-raster-inventory.md) | The raster board as SGI's test vectors describe it |
| [re-pick.md](re-pick.md) | GL picking and selection, layer by layer |
| [re-threads.md](re-threads.md) | The host's threads that a pipe runs on: the pipe's, the GEs' and Vulkan's |
| [re-pipes.md](re-pipes.md) | Two and three pipes: the options, the layout of their displays on the host's screen, how the machine and IRIX see them, what keeps them apart in the emulator |
| [re-hle.md](re-hle.md) | venice HLE: what it carries out, the host protocol, the renderer, fidelity, what differs from the JIT |
| [re/hle-x.md](re/hle-x.md), [re/hle-irisgl.md](re/hle-irisgl.md), [re/hle-opengl.md](re/hle-opengl.md) | The X server's, IRIS GL's and OpenGL's FIFO commands word by word, for the HLE |
| [re/README.md](re/README.md) | The command map: every OpenGL, IRIS GL, X server and `gfxinit` call to its FIFO commands, CP handlers, GE routines and raster output (pages generated by `tools/re/cmdmap.py`), and the demos page |
| [re-tests.md](re-tests.md) | The test programs for IRIX, the regression over recorded sessions and injected commands |
| [re-venice-files.md](re-venice-files.md) | Which IRIX releases, patches and CDs have which builds of the drivers, the microcode and the libraries |

Related: [irix-fixes.md](irix-fixes.md#depth-copies-into-texture-memory) (`-J`),
[irix-fixes.md](irix-fixes.md#the-deactivation-in-53) and [irix-cursor.md](irix-cursor.md) (IRIX's
side), [input.md](input.md) (the window's mouse and keyboard), [tools.md](tools.md) and
[tools/re/README.md](../tools/re/README.md) (the tools).

## The real hardware

What follows is what Ty has stated and what the IRIX
headers say. The CP and GE microcode has **no documentation**. Ty says everything known about it is
their own reverse engineering, done from scratch. SGI's own headers for the GE side (IRIX 6.0's
`gl_dev`, `usr/include/VENICE`: `gecmds.h`, `ge_gef.h`, `ge_g.h`, `ge_mpg.h`, `gemem.h` ...) name
the GE commands and describe the GEF and the GE's memory map from the i860's side
([re-hle.md](re-hle.md) "Microcode versions"; copies in `build/re/ucode_versions/`, not in git).
They contradict nothing the emulator models (compared 2026-11-29), and the documents use their names
(Decision, Ty, 2026-11-29):

- the GEF's registers and fields and the MPG-side registers (`GEF_PBCMD`, `G_ODMA_COUNT`,
  `GEF_ENDPKT` ...) name the very hardware: CONFIRMED;
- the GE commands (`GE_PIXELS` ...) are numbered for 1994's builds and carried to 5.3's and later
  `ge.u` along matched routines, and the CP commands (`cp_do_read` ...) reach the RE's tags through
  RE2's: both INFERRED (the microcode report's Appendices B and A);
- the host's registers (`venice_mpg.h`), the kernel's messages (`VENICE_GEF_INTR_*`) and the DG2's
  (`venice.h`) are SGI's names too.

There are two variants. Ty says they differ **only** in these three things:

| | RE (MP Bus: Power Series, Crimson) | RE2 (Everest Ebus) |
|---|---|---|
| Geometry board | GE8 | GE10 |
| System bus interface | MPG chip | FCG chip |
| CP clock | 75 MHz | 100 MHz |
| Geometry engines | 8 | 12 |

The GE10's name is SGI's: the owner's guide of the Onyx (007-1733-070), the kernel's messages and
the diagnostics give it to the RE2 (CONFIRMED 2026-12-26). The VTX's is the GE10V, with 6 GEs
(CONFIRMED: SGI's geconnect(1), [diagnostics.md](diagnostics.md#the-realityengines-ide)). (GE12 is
the InfiniteReality's board in the same guide.)

Each GE is an i860XP at 50 MHz with 2 MiB of DRAM and a GEF (GE FIFO ASIC). IRIX names the boards in
5.3's `sys/venice.h`, `venice_mpg.h` and `venice_fcg.h`. B2R models the MP Bus RE
([re-mpg.md](re-mpg.md)) and, on the Onyx, the RE2 behind its FCG ([ip19.md](ip19.md)). RE2's
`fcg_cp.u` numbers its commands differently from `cp.u` ([re-hle.md](re-hle.md) "Microcode
versions").

Ty's picture of the hardware flow:

1. The MPG queues command and data words in its FIFO and feeds them to the CP.
2. The CP microcode pulls data words and converts formats.
3. The CP builds GE packets and streams them to one or more GEs, all pipelined.
4. The GEF puts each packet in a ring buffer in GE DRAM and starts the i860 (SGI's `gemem.h` has
   a "DRAM FIFO extension" in GE DRAM; the code reads its packets from the GEF's packet buffer).
   The i860 runs threaded code, in which commands branch to commands.
5. The i860 reads GEF MMIO and RAM, and writes GEF MMIO to issue Triangle Bus raster commands.

Behind the Triangle Bus are the raster boards (RM4: "first config: 1 RM4, aim for 1280x1024",
Ty). Behind those is the DG2 display generator, whose registers are on the VC bus (video
timing/VOF, XMAPs, colormap, cursor, gamma; [re-display.md](re-display.md)). Ty: "Triangle Bus:
nothing known; infer it from GL commands traced through CP -> GE." The kernel reads the RM board
count from the DG2's XMAP registers (`V_DG_RM_PRESENT_L`).

SGI's names for the paths between the boards (CONFIRMED: the Onyx owner's guide's block diagram and
the diagnostics' tests): the *Triangle Bus* from the geometry board to the RMs, the *Readback Bus*
from the RMs back to it, the *video bus* from the RMs to the DG2, the *video control bus* between the
geometry board and the DG2, and on the Onyx the *FCI* (Flat Cable Interface) from the system to the
GE10. Which chips they connect, pin by pin: [re-raster-inventory.md](re-raster-inventory.md) "The
chips and their connections".

Ty has Kurt Akeley's SIGGRAPH '93 paper, "RealityEngine Graphics". The project uses it for the
Pineda edge-function formulation of the raster primitives (XY_Poly). Nothing else in the code is
taken from it. SGI's RE diagnostics (the IRIX 5.3 Diagnostics CD, `/usr/diags/RE`) are the other
hardware evidence: their tests, their GEF conversion vectors and Triangle Bus test streams, and
frame buffers and screens rendered by the hardware
([re-raster-inventory.md](re-raster-inventory.md)).

Two EEPROMs matter (Ty):

- The GE8 board's EEPROM (256 KiB; the GE10's too) holds `GE8prom.u`. The CPU reads it bytewise
  through the MPG.
- The DG2's EEPROM, on the VC bus at 0x8000+, holds the video timing.

## venice JIT

The emulator is **not** a model of the hardware's units. It runs the guest's own microcode,
translated:

- The CP's microcode (`gfx/cp.asm`, [re-cp.md](re-cp.md)).
- Each GE's i860 code (`gfx/i860jit.asm`, a copy-and-patch JIT, [re-ge.md](re-ge.md)).
- The GEF's output conversion, done exactly (`gfx/gef.asm`, [re-gef.md](re-gef.md)).
- The raster stream, decoded into a draw list (`gfx/raster.asm`, [re-raster.md](re-raster.md))
  and drawn with Vulkan compute shaders (`gfx/vk.asm`, [re-renderer.md](re-renderer.md)).

Nothing behind the FIFO is cycle accurate: "there is no timing at all"
([gfx/i860jit.asm:6](../gfx/i860jit.asm#L6)). Each stage is its own translator or model, checked
against the reference model ([Two implementations](#two-implementations)); the translated code is
position independent ([gfx/i860jit.asm:19](../gfx/i860jit.asm#L19)). The shaders are GLSL compiled to
SPIR-V by `build.ps1`, not generated.

Configuration: the first pipe in MP Bus slot 12 (pa 0x17000000), **8 GEs** on the GE8 board (MPG
UBUS_STATUS jumpers 7, `GE_GE8` in [gfx/gfx.inc:593](../gfx/gfx.inc#L593)) and **12** on the Onyx's
GE10 (`GE_GE10`, [ip19.md](ip19.md)), one RM4 (two or four with `--rms`:
[re-raster.md](re-raster.md#tiles-pixel-sizes-and-the-rm-count); RM5s with `--rmtype 5`:
[re-raster.md](re-raster.md#texture-memory-and-the-rm-type)), a 1280x1024 frame buffer (a
larger one for a larger `--vof` format: [re-raster.md](re-raster.md#formats-past-1280-x-1024)) at
12 bits per component, and a 60 Hz retrace (with `-b`, the Windows desktop's refresh
rate: [re-mpg.md](re-mpg.md) "Vertical retrace"). Fewer GEs than a board has won't do: the X
server's `cp.u` can only deal images and copies out to 6, 8 or 12, and with one GE the X root weave
was garbage.

## venice HLE

The cut is at the FIFO instead of the Triangle Bus: `gfx/hle.asm` decodes
each command a program stores (u.lo, u.hi, p.lo, p.hi) with its words and carries it out, the
drawing by the GPU's 3D pipeline (`gfx/hlex.asm` for the X server, `gfx/hlegl.asm` for IRIS GL and
OpenGL, `gl.vert` / `gl.frag`), and makes the MPG-side stores the GEs would have made: the GEF
messages, ODMA, the DG2's writes. Everything on the CPU's side of the FIFO, the DG2's state, the
display and the frame buffer's layout are shared with the JIT, so a frame from either mode can be
compared plane by plane.

It is the default (`--jit` turns it off). The HLE takes the pipe at gfxinit's GE_GOTO when the
`cp.u` and `ge.u` just loaded are a pair it knows ([re-hle.md](re-hle.md) "Microcode versions":
those of IRIX 5.3, of 5.3 with patch 918, of 6.2 with patch 2739 and of the Onyx's 6.5.22); the
PROM's and the kernel's textport image, the diagnostics' and other releases' images run on the JIT,
which carries them out exactly ([re-mpg.md](re-mpg.md) "FIFO entries"). The JIT is the reference the
HLE is checked against, and the mode for anything the HLE doesn't do.

## The data path, end to end

The path venice JIT takes; venice HLE leaves it at `pipe_fifo` ([re-hle.md](re-hle.md)).

```
 CPU stores (uncached sw to 0x17002000+, or 3-way: sw $zero to 0x18000000 + two partial writes;
   |        the IP17's pseudo 3-way)  sys/node.asm -> mpg_write / mpg_3way; IDMA from memory
   v
 MPG FIFO entry (tag = offset >> 3)  sys/mpg.asm  ----------------------> -g trace (kind 1..8)
   |  pipe_fifo: by default into the pipe thread's ring (gfx/pipe.asm)
   |  p.hi F7: CP ucode load (direct)          a known pair (not --jit): gfx/hle.asm instead
   v
 CP (cp.u / textport ucode)          gfx/pipe.asm -> gfx/cp.asm   (cp_fifo, cp_run)
   |  GE packets: command + slots, .ALL broadcast / .NEXT round-robin
   v
 GE 0..7 (i860XP, 2 MiB DRAM each)   gfx/i860jit.asm  (ge_send, ge_run), each on its own worker
   |                                 thread by default (gfx/gework.asm), merged in deal order
   |  output stores to 0x2000000 | MPG-side bit 16 | SEND/CONV 15:10 | reg << 3
   +--- MPG side ---> sys/mpg.asm mpg_gef_store: ODMA to host memory, GEF interrupt (SBCC),
   |                  retrace seq id, the packer, VC bus writes (0x41/0x42 -> gfx_mpg_vc);
   |                  0x11/0x12 G_FEED_CP -> back into the CP FIFO (gfx/pipe.asm)
   v
 GEF output conversion               gfx/gef.asm  (gef_store -> raster_word)
   |  48-bit Triangle Bus words (register, word)
   v
 raster model                        gfx/raster.asm: fills, glyphs, images, edge primitives,
   |                                 triangles, textures, copies; readbacks -> cp_readback
   v  draw list (draw_t)
 Vulkan                              gfx/vk.asm: bin.comp / edgerun.comp / raster.comp ->
                                     the fb image; present.comp: colormap (colour index),
                                     popup planes, cursor, gamma LUT -> swapchain
 DG2 (VC bus)                        CPU writes MPG 0x704/0x708 -> gfx_vc; GE 0x41/0x42 ->
                                     gfx_mpg_vc; display lists, XMAP DIDs, colormap, cursor
```

Step by step:

1. **CPU to MPG.** Programs store commands and data to the FIFO at MPG + 0x2000. A command is a
   store to `cmd * 8` (10-bit tag: u.lo, u.hi, p.lo, p.hi); data goes to offset 0. IRIS GL and the
   X server also send blocks of words by **3-way transfer**: a `sw $zero` trigger, then
   partial-word writes whose halfword carries the command and count, each moving a 16-byte line
   from memory. The kernel and the diagnostics use **IDMA** for lists of memory blocks. The
   details are in [re-mpg.md](re-mpg.md).
2. **MPG to the pipe.** `pipe_fifo` takes each store; by default it only queues it for the pipe
   thread, which runs the stores in order ([re-threads.md](re-threads.md#the-pipe-thread)). The pipe
   handles p.hi F7 itself, writing the CP's microcode RAM. Everything else goes to the translated CP
   once it has ucode, and is dropped before that, as a dead pipe drops it; without `--jit`, for a
   `cp.u` / `ge.u` pair venice HLE knows it goes there instead. The FIFO never fills.
3. **CP to GEs.** The CP dispatches each command through the dispatch table at the bottom of its
   RAM. Its handler builds packets (a command plus up to 32 slots) and sends them to all GEs
   (`.ALL`) or the current one (`.NEXT` steps it). It converts data words on the way: integers and
   halves to floats, doubles, swaps ([re-cp.md](re-cp.md)).
4. **GEs.** Each GE runs from its packet buffer or DRAM until it reads `GEF_PBCMD` (the GEF's
   command register) with nothing queued. GE8prom's bootstrap runs from the packet buffer and loads
   the GE code into DRAM ([re-ge.md](re-ge.md)). By default each GE runs on a worker thread of its
   own, and the merge puts their output through in the order the packets were dealt
   ([re-threads.md](re-threads.md#the-ges-on-workers)).
5. **GE output.** GE stores to 0x2000000+ split two ways:
   - **Raster side.** These go through the GEF conversion (a 48-bit output register, fields
     replaced per store, SEND sends; [re-gef.md](re-gef.md)) to Triangle Bus words.
   - **MPG side** (address bit 16). These carry ODMA, GEF interrupts, the retrace sequence id, the
     packer's pixels and DG2 VC writes. `G_FEED_CP` / `G_FEED_CP_END` (0x11/0x12) put words back
     into the CP's FIFO, which is how screen copies work.
6. **Raster.** `raster.asm` decodes the words the textport, X and GL use into draw-list entries
   ([re-raster.md](re-raster.md)). A raster read (0x4194 = 0xC / 0xE) streams the rectangle back to
   the CP as references, which the GEs then write elsewhere (copies) or hand to the packer (host
   reads, whose pixels come from the GPU).
7. **Display.** `vk.asm` bins the draw list into tiles and draws it into the `fb` image, each pixel
   owned by one invocation ([re-renderer.md](re-renderer.md#how-a-list-is-drawn)): two colour
   buffers, the depth, stencil and clip ID, and the accumulation buffer, side by side.
   `present.comp` then produces the displayed image. It applies the DG2 colormap to colour-index
   pixels, shows the popup planes and the cursor, and applies the gamma table the guest loaded into
   the DG2's DAC, as `raster.c` does (IRIX's own until it loads one:
   [re-display.md](re-display.md#gamma)). The window runs on its own thread
   ([re-renderer.md](re-renderer.md), [re-display.md](re-display.md)).

## A pipe's state

Everything the emulator keeps for one RealityEngine pipe is in one region of its memory
([system.md](system.md#310-memory-sysmemasm)): the MPG and its EEPROMs, the FIFO's ring, the CP and
the GEs with their DRAM, the GEF, venice HLE's contexts, the raster stage and the DG2, and the
host's side of it (the frame buffer's images, the rings of the GEs' threads and of Vulkan's).
[gfx/pipes.asm](../gfx/pipes.asm) `pipe_new` makes it as the program starts, in two parts:

- **`pipe_t`** ([gfx/pipe.inc](../gfx/pipe.inc)), 45 KiB: the modules' variables and small tables.
  `rbp` holds its address wherever the pipe's modules run: on each of its threads from their start,
  on a CPU's inside the MPG's entry points, and on the emulator's main thread, which takes the pipes
  in turn. So the modules' code names the state as if it lay in `.data` and `.bss`.
- **Its arrays**, 250 MiB behind it: 83 of them, each reached through a pointer in `pipe_t`
  (`g_texw_ptr`). In these documents and in the code's comments the name without `_ptr` is the
  array. Each is the largest it can be: a page of it costs nothing until something is written there.

Decision (Ty, 2026-12-17): a field's offset into its structure fits 16 bits. The assembler refuses a
larger `pipe_t`.

Outside both is what every pipe has alike: the options, the Vulkan device and its queue, the
windows, and the host's input and cursor. With more pipes there is a region for each, and no pipe's
code knows of another ([re-pipes.md](re-pipes.md#in-the-emulator)).

## Two implementations

Every stage exists twice. The reference model in `tools/re/repipe` (C) is slow and explicit, with
each rule's evidence next to its code, and is the oracle. The emulator's NASM follows its
semantics exactly, and is checked against it byte for byte or pixel for pixel.

| Stage | Reference (tools/re/repipe) | Emulator (NASM) |
|---|---|---|
| MPG input | `pipe.c` reads an `-g` trace | `sys/mpg.asm` |
| Pipe | `pipe.c`: F7 direct, RESET, `G_FEED_CP`, readback | `gfx/pipe.asm` |
| CP | `cp.c` | `gfx/cp.asm` (translated ucode blocks) |
| GE | `i860.c` (i860XP interpreter) + `ge.c` (DRAM, GEF RAM, packet buffer, `GEF_PBCMD`) | `gfx/i860jit.asm` (copy-and-patch JIT) |
| GEF conversion | `gefconv.c` | `gfx/gef.asm` |
| Raster | `raster.c` | `gfx/raster.asm` + `gfx/shaders/` (`bin.comp`, `edgerun.comp`, `raster.comp`, `texdec.comp`, `tcopy.comp`) |
| Display | `raster.c` (VC writes, colormap, gamma) | `gfx/raster.asm` `gfx_vc` + `gfx/shaders/present.comp` |
| Output | PNG, plane dump | Vulkan window; `-W` BMP, `-F` planes |

`repipe.exe` is `pipe.c` with the CP, GE and GEF; `rerast.exe` is `raster.c` with the GEF. The
reverse-engineering tools beside them (the disassembler `cpdis.py`, the injection checks, the
trace readers, the command map) are listed in [tools/re/README.md](../tools/re/README.md) and
[tools.md](tools.md). The HLE has no reference model of its own: it is compared with the JIT's
output ([re-hle.md](re-hle.md) "Checks").

## How they are checked against each other

These are the checks in [tools/re/README.md](../tools/re/README.md) ("Checking the emulator
against the model"); `tools/re/regress.py` runs them, with the approved screens and the injection
checks, over the trace corpus (`tools/re/corpus.txt`). Inputs: `GE8prom.u`
and an MPG trace from `b2r --system IP15 -G GE8prom.u -g file.mpgtrace`.

| Check | Command | What must hold |
|---|---|---|
| Whole pipe vs `repipe` | `repipe trace golden.bin --rast x.rast`; `getest.exe -t trace out.bin`; `rescmp.py` | identical. When they differ, `getest -t ... st.bin` + `repipe --states` finds the first FIFO command where the GE's registers part, and `getest -s` + `repipe --steps` goes unit by unit from there. |
| Vulkan back end vs `rerast` | `rerast x.rast ref.png ref.fb`; `gfxview.exe x.rast -W vk.bmp -L lut.bin -F vk.fb -q`; `imgcmp.py ref.png vk.bmp --lut lut.bin`; `fbcmp.py` | 0 pixels differ, every plane; gamma table equal |
| GEF conversion vs `gefconv.c` | `repipe --gefvec conv.in gefvec.bin`; `getest.exe -g gefvec.bin` | all vectors match (610/610: all but the byte-masked raw lines) |
| Live emulator vs replay | `b2r --system IP15 -G GE8prom.u -g live.mpgtrace -W live.bmp`; the trace's replay through `rerast`; `imgcmp.py` | 0 pixels differ |

`repipe --rast` writes the GEs' output stores (plus the CPU's VC writes as 0x0F000000 | address)
as 8-byte records, with address bits 31:28 giving the GE; `getest -r` writes the Triangle Bus
words they turned into instead, a faster way from a long trace to a stream
([tools.md](tools.md#from-a-trace-to-a-picture-fast)). `gfxview.exe` draws either.
`imgcmp.py` compares 1280x1024 PNG and BMP images pixel for pixel.

## The microcode images

| Image | Where | What it holds | Loaded by |
|---|---|---|---|
| `GE8prom.u` | GE8 board EEPROM; the host's `-G` file (IRIX `/usr/gfx/ucode/RE/GE8prom.u`) | MIPS boot code (self-relocating), 7 Xilinx bitstreams, the **textport CP ucode** (10246 words: 9216-entry dispatch + 1030 uops), the **textport GE code** (i860, text at 0xFFE20000, data at 0xFFE27000, entry 0xFFE20040), a backup DG2 VOF at 0x7860 | The IP15 PROM copies the boot code to DIRECT_MEM and calls it. It loads the CP (p.hi F7, 0x2806 words), bootstraps and loads the GE, and draws the textport. The kernel's textport and sash/ide use the same pair. |
| `cp.u` | IRIX `/usr/gfx/ucode/RE/cp.u` | the full CP ucode (p.hi F7, 25940 words) | `/usr/gfx/gfxinit` (user space; the kernel's `VENICEdownload` is a stub returning -1) |
| `ge.u` | IRIX `/usr/gfx/ucode/RE/ge.u` | i860 COFF (magic 0x014D): text 0xFFE600C0 (0xAF980 B), data 0xFFF10A40, bss 0xFFF24C00, entry 0xFFE60100; threaded dispatch | `gfxinit`, via the CP: bootstrap (p.hi 03, `cp_ge_bootstrap`), 12525 p.hi 05 (`cp_ge_load`) packets, p.hi 04 (`cp_ge_goto`) 0xffe60100, p.hi 02 (`cp_init_ge`; 8 GEs) |
| `cpdiags.u`, `ge_*.u` | Diagnostics CD, `/usr/diags/RE/ucode/` | diagnostic CP ucode (20240 words) and packet-buffer / DRAM GE test programs | the RE ide (`ide.diags.IP5.RE`) |

These facts are from Ty's notes (layout, sizes, loader); the sizes are IRIX 5.3's. Ty says `cp.u`
and `ge.u` are effectively identical across all IRIX releases and patches; only the diagnostics
carry multiple variants. The 5.3 `cp.u` is the same for IP5/7/13/15/17. The microcode report of
2026-11-27 qualifies that: from 5.3 on, `cp.u` keeps its command numbers, with a few commands
added or removed and two whose word counts change; GE command numbers change between `ge.u`
builds by design; and the emulator runs at least three `ge.u` builds, 5.3's, patch 918's ("0918")
and the IRIX 6.2 Crimson master's of 1998, whose routine addresses differ ([re-hle.md](re-hle.md)
"Microcode versions", [re-ge.md](re-ge.md) "The microcode images").

## How well each part is known

A summary of the component documents' own labels ([re-mpg.md](re-mpg.md) "Evidence",
[re-cp.md](re-cp.md) "Evidence summary", [re-ge.md](re-ge.md), [re-gef.md](re-gef.md) "Evidence
summary", [re-raster.md](re-raster.md) "Status", [re-display.md](re-display.md) "Evidence
summary"); where they differ, the component document is right.

| Area | Known (documents, Ty, SGI's tests) | Inferred or fitted | Guess | Not modelled or unknown |
|---|---|---|---|---|
| Board, variants, clocks | RE vs RE2, 8 GEs, i860XP @ 50 MHz + 2 MiB (Ty) | | | CP / GE / raster timing (none modelled) |
| MPG | register offsets and fields (`venice_mpg.h`), vectors (`venice.h`), reset masks (ide `MPGRegs`; PIO_regs passes), slots 12 (Ty) and 13, 3-way trigger and status (Ty, patent), the 3-way halfword's pipe bit | FIFO tag layout, GE MPG-side register meanings (their names are SGI's `ge_g.h` / `ge_mpg.h` / `ge_gef.h`, CONFIRMED), the ODMA save registers, RESET keeping the CP ucode, the DG2 Xilinx DONE and RM-present values | the rest of the 3-way halfword and the line rule, the 60 Hz retrace, ODMA count limit, `G_ODMA_LITTLE` / `G_ODMA_SWAP` details, IDMA details, the ODMA queue, the DG2 EEPROM contents, `G_FEED_CP`'s format | FIFO depth and backpressure, VIDEO1, `GEF_OUTCTL`'s divert bits, the GE and TB JTAG chains and all of the RMs' but their type bits |
| CP | the CP2 name and the kernel's `cp_pc` / `cp_restart` (`venice.h`); ide CP2_func passes | uop semantics (slots, `.END`, STOP and delay slots, `.ALL` / `.NEXT`), dispatch, the latch, PEEK; SGI's command names (through RE2); `.26`'s slots as `ge_gef.h`'s CP-side packet-buffer addresses | FLAGS, the deal order, streams, the unpacker, the readback word's format, pixel-buffer columns, counted streams, POP meeting a command, the in-band command, the restart flag | class-00 ops 6, 7, 11-15, B03, WR.I bit 16, `.26` on slot 08, the CP loading its own RAM |
| GE / i860 | i860 Programmer's Reference (May 1991): no infinities, the multiplier's depth by source precision, the adder at the result precision; the ide's i860 simulator suite, 15 of 17 in the model | GEF RAM (0x0000-0x7fff), packet buffer as RAM and executed, Command / Nop registers, EPSR stepping >= 3, ge.u's page tables | GEF RAM size, 0x2008, results landing before sources, CC in a pair, pair blocking | traps (both models halt), FSR exception flags, the real `frcp` / `frsqr` tables |
| GEF | conversion vs SGI's `conv.in` / `conv.out`: 626/626; register, field and conversion-code names and the output address layout (SGI's `ge_gef.h`, `ge_g.h`, `ge_mpg.h`, compared 2026-11-29); reset values (the diagnostics' tables) | the 64-bit pairing of stores, one output register per GE, MPG-side meanings, `GEF_ENDPKT` handing the output bus on; the packer, fitted to MPG1_func's 256 words | `G_FEED_CP`'s format, `G_ODMA_LITTLE` | conversion codes 0x04-0x0c, byte-masked stores, `GEF_OUTCTL`'s divert, the DRAM FIFO |
| Raster | nothing confirmed on hardware, but newtoy's Z-buffered plane equals SGI's own hardware reference image; the texel layout is checked (a level 1 is the 2 x 2 box filter of level 0) | fills, glyphs, edge primitives, triangles (XY_Poly exact on injected triangles), Gouraud colour, depth, stencil, blending, textures, antialiasing, the overlay and underlay planes, the accumulation buffer | many details: [re-raster.md](re-raster.md) | the area-sampled multisample mask and the rest of [re-raster.md](re-raster.md) "Status" |
| Display | VC addresses, register names, SRAM staging layout (`venice.h`); the gamma table the guest loads (traces); the DAC's ports, address and overlay colours (the Bt461/462 datasheet) | GE 0x41 / 0x42 (`MPG_VCBUS` / `MPG_VCBUS_FIFO`) as VC stores, colour-index pixels through their display ID's colormap, the overlay and underlay at scan-out | VLIST run at once, the cursor colours, one XMAP copy for all | the IMP's other bits, video timing beyond the VOF |

## Decisions

- Decision (Ty, 2026-10-28): the RealityEngine is emulated by a JIT from the start, not cycle
  accurate, translating the guest's actual `cp.u` and `ge.u`; the cut is at the Triangle Bus, with
  transform and lighting in shaders a possible later optimisation (Ty's notes).
- Decision (Ty, 2026-12-23): the translated ucode isn't kept on disk: that never saved any time that
  could be measured.
- Decision (Ty, 2026-10-28): GLSL compiled to SPIR-V is acceptable during bring-up; the final
  version must generate its shaders (Ty's notes; [re-renderer.md](re-renderer.md)).

- Decision (Ty, 2026-11-07): IRIX's `venice.a`, `cp.u` and `ge.u` stay unpatched, a static target
  ("but may have to patch some day"; Ty's notes).
- Decision (Ty, 2026-11-11): IRIX's own bugs are fixed in guest memory as a kernel starts, never
  by changing SGI's files ([irix-fixes.md](irix-fixes.md); the RealityEngine driver's:
  [irix-fixes.md](irix-fixes.md#the-deactivation-in-53)).
- Decision (Ty, 2026-11-07): the RE ide's RM suite (a GE run that never ends) and `dg_list`'s
  retrace list are tabled until RE diagnostics work resumes ([re-ge.md](re-ge.md) "Packets and
  running").
- Decision (Ty, 2026-11-27): a second graphics mode, venice HLE, since the JIT was near the limit of
  what could be optimised ([re-hle.md](re-hle.md)).
- Decision (Ty, 2026-11-29): the HLE runs only the `cp.u` / `ge.u` pairs it knows, matched by
  length and hash, and it is the default for them; `--jit` selects the JIT for everything.
- Decision (Ty, 2026-11-27): IRIX 6.2's depth copies into texture memory are skipped only with
  `-J` ([irix-fixes.md](irix-fixes.md#depth-copies-into-texture-memory)).
- Decision (Ty, 2026-11-28): the HLE matches the RealityEngine only where a difference is visible
  or a program can observe it ([re-hle.md](re-hle.md) "Fidelity: what has to match").
- Decision (Ty, 2026-12-10): two pipes, with the layout of their displays configurable; by default
  one window, pipe 0's display on the left and pipe 1's on the right ([re-pipes.md](re-pipes.md)).

## Open questions

Open across components (details in the component documents):

- How the GE reaches address 0 after a reset (the i860 resets to 0xFFFFFF00); both models simply
  start it at 0.
- Most GEF store formats, and the Triangle Bus beyond what the textport, X and GL have shown.
- The real readback format and how the hardware merges the GEs' output.
- The POP-meets-a-command rules and PBCONTINUE (fitted to `cp.u`'s handlers, unconfirmed).
- i860 traps (`ge.u` installs a handler at 0xFFFFFF00) and FSR exception flags.
- The raster features that [re-raster.md](re-raster.md) "Status" lists as missing.
- Nothing bounds a GE's run, so a GE that never blocks runs for ever (the RE ide's `rmreset`;
  tabled by Ty, [re-ge.md](re-ge.md)).
- Differences between the emulator and the model at RESET and CP load
  ([re-mpg.md](re-mpg.md#open-questions)).
- What SGI's IRIX 6.0 `VENICE` headers (`ge_gef.h`, `ge_g.h`, `ge_mpg.h`, `gemem.h`, `gecmds.h`)
  leave open, compared on 2026-11-29 ([The real hardware](#the-real-hardware)): the name of
  MPG-side 0x3d (the diagnostics' PackerCtrl, SGI's `MPG_PACKER_CTRL_SAVE`), what `GEF_TBUS_START`
  and `GEF_OUTCTL`'s divert bits do to the output bus, the DRAM FIFO ([re-gef.md](re-gef.md),
  [re-ge.md](re-ge.md),
  [re-mpg.md](re-mpg.md), [re-cp.md](re-cp.md) open questions).

- The 3D "RealityEngine" logo. Ty's notes say 5.3's GE8prom doesn't draw one ("6.x adds a 3D
  'RealityEngine' text logo; 5.3 doesn't"). A later note and `raster.c`
  ("the PROM's RealityEngine logo", XY_Image + Load Data) say the PROM draws it bottom
  right, which Ty's reference image lacked. The earlier remark may be about Ty's recreation, not the
  microcode.

## Sources

- The front end and the pipe: [sys/mpg.asm](../sys/mpg.asm) (the MPG, the MP Bus interface:
  [re-mpg.md](re-mpg.md)), [gfx/pipe.asm](../gfx/pipe.asm) (FIFO -> CP -> GEs or venice HLE,
  routing of GE output, the pipe thread: [re-mpg.md](re-mpg.md)), [gfx/pipe.inc](../gfx/pipe.inc)
  and [gfx/pipes.asm](../gfx/pipes.asm) (a pipe's state).
- venice JIT: [gfx/cp.asm](../gfx/cp.asm) (the Command Processor's microcode translated to x86-64:
  [re-cp.md](re-cp.md)), [gfx/i860jit.asm](../gfx/i860jit.asm) (the geometry engines' i860XP code
  translated to x86-64: [re-ge.md](re-ge.md)), [gfx/gework.asm](../gfx/gework.asm) (the GEs on
  threads of their own: [re-threads.md](re-threads.md#the-ges-on-workers)),
  [gfx/gef.asm](../gfx/gef.asm) (the GEF output conversion, from GE stores to 48-bit Triangle Bus
  words: [re-gef.md](re-gef.md)), [gfx/raster.asm](../gfx/raster.asm) (Triangle Bus words -> draw
  list; the DG2's VC bus registers: [re-raster.md](re-raster.md), [re-display.md](re-display.md)).
- venice HLE: [gfx/hle.asm](../gfx/hle.asm), [gfx/hlex.asm](../gfx/hlex.asm),
  [gfx/hlegl.asm](../gfx/hlegl.asm) ([re-hle.md](re-hle.md)).
- The host side: [gfx/vk.asm](../gfx/vk.asm), [gfx/vkthread.asm](../gfx/vkthread.asm),
  [gfx/shaders/](../gfx/shaders/) (window, Vulkan, frame buffer, presenting:
  [re-renderer.md](re-renderer.md)), [gfx/capture.asm](../gfx/capture.asm)
  ([re-renderer.md](re-renderer.md#captures)), [gfx/pstat.asm](../gfx/pstat.asm) (the pipe's
  counters and timeline), [gfx/gfx.inc](../gfx/gfx.inc) (shared structures and module interfaces).
- Check tools: [gfx/gfxview.asm](../gfx/gfxview.asm), [gfx/test/getest.asm](../gfx/test/getest.asm).
- [tools/re/](../tools/re/): the reference model (`repipe/`, C) and the RE tools;
  [tools/re/README.md](../tools/re/README.md) is the tool reference.
- [re/](re/README.md): the command map: every OpenGL, IRIS GL, X server and gfxinit call -> its
  FIFO commands -> CP handler, CP registers -> GE commands and ge.u routines, GE state -> GEF
  output -> Triangle Bus registers and passthroughs (generated by `tools/re/cmdmap.py`).
- IRIX 5.3's and 6.2's headers `sys/venice.h`, `venice_mpg.h` and `venice_fcg.h`; IRIX 6.0's
  `gl_dev` `usr/include/VENICE` (copies in `build/re/ucode_versions/include_VENICE_1101386936/`, not
  in git), whose names the documents use, with the CP and GE command names the microcode report
  (`build/re/ucode_versions/REPORT.md`, Appendices A and B) carries to the RE's builds (INFERRED).

- Kurt Akeley, "RealityEngine Graphics", SIGGRAPH '93; the IRIX 5.3 Diagnostics CD's
  `/usr/diags/RE`.

