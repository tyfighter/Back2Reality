# RealityEngine Geometry Engines (Intel i860XP)

The GE as the microcode sees it (memory map, packet input, output stores), the i860XP semantics the
reference model implements and how sure each one is, and the x86-64 translator
([gfx/i860jit.asm](../gfx/i860jit.asm)) that runs the guest's real GE microcode byte for byte like
the model ([tools/re/repipe/i860.c](../tools/re/repipe/i860.c) and [ge.c](../tools/re/repipe/ge.c)).
This is venice JIT ([re.md](re.md)), which runs every image with `--jit` and every image venice HLE
doesn't know; the HLE ([re-hle.md](re-hle.md)), the default, runs no GE code for a `cp.u` / `ge.u`
pair it knows.

## Status

- **Runs:** the textport GE code in `GE8prom.u` and `GE10prom.u`, IRIX 5.3's `ge.u` and patch 918's
  on the 4D/480, IRIX 6.2's `ge.u` of 1998 on the Crimson, on eight GEs; IRIX 6.5.22's `fcg_ge.u` on
  the Onyx's twelve. By default each GE has a host thread of its own
  ([re-threads.md](re-threads.md)).
- **Checked:** the JIT equals the reference model byte for byte on every corpus trace
  ([Verification](#verification)); the RE diagnostics' i860 simulator suite passes 15 of 17 in the
  model.
- **Not modelled:** traps other than the `trap` instruction, FSR exception flags, the real
  `frcp` / `frsqr` tables, timing, the GEF's DRAM FIFO.
- **Names** are SGI's: from IRIX 6.0's `gemem.h` and `ge_gef.h` for the memory map and the GEF
  (CONFIRMED) and `gecmds.h` for the GE commands (carried to these builds: INFERRED).
- **Open:** nothing bounds `ge_run`, so a GE that never blocks runs for ever (the RE ide's
  `rmreset`; tabled by Ty: [Packets and running](#packets-and-running)).

Decisions (Ty): not cycle accurate, a JIT from the start (2026-10-28); GE headroom first, also where
a demo already runs faster than real time (2026-11-03).

## Role

A RealityEngine GE is an Intel i860XP at 50 MHz with 2 MiB of DRAM and a GEF ("GE FIFO") ASIC; the
MP-bus RealityEngine (GE8 board) has 8 of them, the Everest RE2 (GE10 board) 12 (Ty's notes, "Ty,
authoritative"; the GE10's name is SGI's: [re.md](re.md#the-real-hardware)). The Command Processor
(CP) builds packets of up to 32 words plus a command and sends them to one GE or to all of them; the
GE's code reads the command, dispatches on it (ge.u is threaded code: commands branch to commands),
and writes Triangle Bus words and host messages back out through GEF MMIO stores. There was no
documentation of the CP, the GEF or the GE microcode: everything below the i860 itself is Ty's and
this project's reverse engineering (Ty's notes). SGI's own description of the GE's memory map and of
the GEF from the i860's side (IRIX 6.0 `gl_dev`'s `gemem.h` and `ge_gef.h`) agrees with the memory
map below, ge.u's page tables included, and this page uses its names (CONFIRMED: the headers name
these very addresses). GE command names are `gecmds.h`'s, which numbers the 1994 builds' commands;
for 5.3's ge.u and later they are carried along matched routines (the microcode report's Appendix B:
INFERRED).

The emulator models no GEF hardware and no timing. It runs the guest's actual GE microcode (the
textport code in `GE8prom.u`, and `ge.u` under IRIX) on an i860 model with the GEF behaviours the
code has shown: a packet queue, a command register that blocks, a packet buffer, a RAM window and
output stores. Decision (Ty, 2026-10-28): not cycle accurate, a JIT from the start, translating
the guest's real ucode (Ty's notes). The reference model (`i860.c` + `ge.c`) is the specification;
`gfx/i860jit.asm` must match it exactly, which `repipe` and `getest` check
([i860jit.asm:5](../gfx/i860jit.asm#L5)).

## The GE as the code sees it

### Memory map

All of this is from the code and its traces; the evidence column keeps the source's own label.
SGI's names are `gemem.h`'s and `ge_gef.h`'s (2026-11-29).

| GE address | What | Model behaviour | Evidence |
|---|---|---|---|
| `0x00000000`-`0x00007FFF` | GEF RAM window, 32 KiB. `gemem.h` names the parts ge.u uses `GE_XSGI_AREA` (`0x1000`, "fast area reserved for Xsgi"), `GE_INPUT_PACKET` (`0x2000`) and `GE_FAST_2_20K` (`0x3000`-`0x7FFF`, a "fast access region"); under ge.u's paging the first and last are DRAM ([below](#geus-page-tables)) | Plain RAM, kept by *canonical* address: `0x00`-`0xFF` are the same bytes as `0x2000`-`0x20FF`, everything else is itself ([ge.c](../tools/re/repipe/ge.c)) | GUESS (size): ge.u keeps about 1,900 r0-relative variables here (dispatch table pointer at `0x3824`, X foreground mode at `0x1314`) and its polygon code works at `0x4000`-`0x42FF`, so more than 16 KiB ([ge.c](../tools/re/repipe/ge.c)). Only the first 256 bytes alias: the X server needed `0x1314` distinct from `0x3314` (README "GEF RAM") |
| `0x00002000` | `GEF_PBCMD` | 32-bit read pops the next packet and returns its command; with nothing queued the GE blocks there ([ge.c](../tools/re/repipe/ge.c)) | Inferred from the textport code's command loop (`0xFFE20E40`) and ge.u; the diags' strings name GE-side Command `0x2000` (Ty's notes) |
| `0x00002004` | `GEF_PBNOP` (Nop) | 32-bit read returns `0xA0000000` (an i860 nop) | The diags' GEFRegs table (ge.c header) |
| `0x00002008` | `GEF_PBCMD_NOSWAP` (Last command) | The command of the packet last popped ([ge.c](../tools/re/repipe/ge.c)) | CONFIRMED: the diags' `ge_pbregs.u` expects `0x6800001F` there, the command of the packet that its own code runs in; SGI's name is the command without a swap |
| `0x00002080 + 4n`, n = 0..31 | `GEF_PBDAT(n)`: the packet buffer, slot n | RAM: a popped packet writes only the slots the CP set; the others keep their contents ([ge.c](../tools/re/repipe/ge.c)) | Inferred (README "Packet buffer"); also at `0x80 + 4n` through the alias (GUESS: the GE8prom bootstrap reads its packet at `0xB8`/`0xBC`/`0xC0`) |
| `0x01000000`-`0x01001FFF` | `GE_CONTROL_REGS`: the GEF control registers | Read back what was written; reset values `GEF_MODE` (`+0x08`) = 8, `GEF_DRAMCTL` (`+0x18`) = `0x180`, `GEF_DFLEN` (`+0x24`) = 1, `GEF_DFWP` (`+0x1024`) = `0x3000000`, and 0 for the others that the diagnostics check ([ge.c](../tools/re/repipe/ge.c), [i860jit.asm:5312](../gfx/i860jit.asm#L5312)) | The diags' GEFRegs table; `ge_pbregs.u` and PB_PIO's Reset test check the reset values; `ge_gef.h`'s `GEF_MODE_DEFAULT` is 8 too |
| `0x0100000C` | `GEF_OUTCTL_READ_ADDR` (GEF register `0xC`) | Also receives MPG-side register `0x72` (`GEF_OUTCTL`) stores, masked `0x77F0F`, the bits of its fields ([ge.c](../tools/re/repipe/ge.c)) | The diags' GEF_PIO Walk OUTCTL reads it back here (Ty's notes, 2026-10-29: passes) |
| `0x02000000`-`0x02FFFFFF` | `GE_OUTPUT_FIFO`: output stores | `0x2000000 \| 0x10000 (MPG side) \| format[15:10] \| reg << 3`; bit 2 = the high word of a 64-bit store ([ge.c](../tools/re/repipe/ge.c)). See [re-gef.md](re-gef.md) | Inferred; the conversion is fitted to SGI's 626 vectors (README); `ge_gef.h`'s `GEF_OUTREGS_*` fields are this layout |
| `0x03400000`-`0x037FFFFF` | `GE_TABLE_BASE`, SGI's lookup tables | DRAM `0xFFFE8000` + (address & `0xFFFF`): 64 KiB, 64 times over ([ge.c](../tools/re/repipe/ge.c), `h_ld` / `h_st` in [i860jit.asm](../gfx/i860jit.asm), `GE_TABLE_*` in [gfx.inc](../gfx/gfx.inc)). Not logged (it is DRAM) | ge.u's own page tables ([below](#geus-page-tables)); its lighting table lives there. `gemem.h`: "funny mapped memory for overflow wrap", the lookup tables for specular and spotlights |
| `0xFFE00000`-`0xFFFFFFFF` | DRAM, 2 MiB | Plain RAM | Ty (2 MiB per GE; `ucode_diags.h`'s `GE_DRAM_SIZE` is `0x200000` too); the GE text and data load here and the textport code's stack is at `0xFFFDDFF8` (`tools/re/ida/tport_names.idc`) |
| `0xFFFFFF00` | Trap vector (in DRAM; `gemem.h`'s `GE_TRAP_HANDLER`) | Plain RAM; traps are not modelled | The textport code copies 7 words there; ge.u copies its handler from `0xFFE60180` (Ty's notes). The README notes the i860 resets to `0xFFFFFF00` |
| `0xFFFFFF80 + 4n` | Packet slot n again | Loads and stores go to `0x2080 + 4n` (and are logged as that) while `GEF_MODE` bit 3, `GEF_MODE_PB_CODE_MODE`, is set ([ge.c](../tools/re/repipe/ge.c), [i860jit.asm:6221](../gfx/i860jit.asm#L6221)) | Inferred: the diags' PB_PIO Random Packet program loads slot 8 from `-96(r0)` after a reset; their DRAM tests write `GEF_MODE` 0 first and want DRAM there; ge.u writes `GEF_MODE` `0x10` (`GEF_MODE_CACHE_EN` alone). GUESS that fetches don't see it. SGI's name for the bit, packet-buffer code mode, fits it |
| anything else | | Reads 0, writes ignored; logged ([ge.c](../tools/re/repipe/ge.c)) | |

Accesses to canonical `0x2000`-`0x20FF`, the GEF control registers, the output stores and unknown
addresses are logged (`ge.c` `log`, the JIT's `g_ge_log`); ge.u's variables elsewhere in the
window are not. A `GEF_PBCMD` read that blocks is not logged (the model raises before logging,
[i860jit.asm:6303](../gfx/i860jit.asm#L6303)).

### ge.u's page tables

ge.u runs with the i860's paging on. `start` (`0xFFE60100`) calls `sub_FFEA9560`, which builds a
page directory and three page tables in DRAM and returns the DIRBASE value. `start` stores it:
`0xFFFB5021`, the directory at `0xFFFB5000`, ATE, and ITI, which invalidates the TLB and the
instruction cache (i860 Programmer's Reference, May 1991, Figure 3-4). It then sets the PSR to
`0x00800040` (U: user mode from here on; 32-bit pixels) and calls the command loop. In user mode
"writes to some control registers are inhibited" (the same manual, on the PSR), so ge.u can't
change DIRBASE again without a `trap`.

The models translate only the eight windows ([below](#the-trap-and-the-windows));
everywhere else the memory map above is ge.u's virtual one, as these tables set it once. The tables
are what that map really is. Entry bits as in the manual's Figure 4-5: 1 present, 2 writable,
4 user, `0x10` cache disable, `0x80` in a directory entry a 4 MiB page.

| Virtual | Mapped to | Pages | The models |
|---|---|---|---|
| `0x00000000`-`0x00000FFF` | nothing | | the window (only code that runs unpaged uses it: the bootstrap, the textport code) |
| `0x00001000`-`0x00001FFF`, `0x00003000`-`0x0000BFFF` | 10 pages of DRAM, `0xFFFDE000`-`0xFFFE7FFF`, zeroed first | user | the window's plain RAM; `0x8000`-`0xBFFF` reads 0 |
| `0x00002000`-`0x00002FFF` | physical `0x0000`: the GEF | user, uncached | `0x2000`-`0x20FF` |
| `0x01000000`, `0x02000000` | themselves, 4 MiB each | uncached | GEF control registers; output stores |
| `0x03400000`-`0x037FFFFF` | the 16 pages of DRAM at `0xFFFE8000`, 64 times over | user | that DRAM (it read 0 before) |
| `0xFF800000`-`0xFFBFFFFF` | a 4 MiB page, physical `0xFFC00000`; its entry, `0xFFE000F7`, also sets bit 21, which the manual reserves. So `0xFFA00000` up is the DRAM once more: `gemem.h`'s `GE_DRAM_FIFO_VIRT_ADDR`, "Diagnostics" (INFERRED 2026-12-26); no traced code reads there | uncached | reads 0 |
| `0xFFC00000`-`0xFFDFFFFF` | eight 256 KiB windows, every page on physical page 0 at start | user | through these tables: DRAM once `GE_PAGEKEY` maps a page, else reads 0 |
| `0xFFE60000`-`0xFFF0FFFF` | itself: `.text` | user, read-only | DRAM |
| `0xFFF10000`-`0xFFFB4FFF` | itself: `.data`, `.bss` | user | DRAM |
| `0xFFFB5000`-`0xFFFB8FFF` | itself: the directory and the tables | supervisor, uncached | DRAM |
| `0xFFFB9000`-`0xFFFD4FFF` | itself: 28 pages for the windows | supervisor | DRAM |
| `0xFFFD5000`-`0xFFFDDFFF` | itself: the stack | user | DRAM |
| `0xFFFF8000`-`0xFFFFFFFF` | itself: the packet buffer's alias, the trap vector | user | DRAM |
| `0xFFE00000`-`0xFFE5FFFF`, `0xFFFDE000`-`0xFFFF7FFF` | nothing at their own addresses (the last two ranges are the low pages and the lookup tables' pages) | | DRAM |

**SGI's map agrees** (`gemem.h`, compared 2026-11-29). Its "remapped" pages, `GE_REMAP_COUNT` = 10
of them at `0xFFFDE000`, are the low pages above, mapped at `GE_XSGI_AREA` (`0x1000`),
`GE_FAST_2_20K` (`0x3000`-`0x7FFF`) and the "fast overflow region" (`0x8000`-`0xBFFF`); its
"remapped tables" at `0xFFFE8000`-`0xFFFF7FFF` are the 16 pages mapped 64 times over at
`GE_TABLE_BASE` (`0x03400000`, "funny mapped memory for overflow wrap"); `GE_HEAP_BASE`
(`0xFFC00000`, 2 MiB in segments of `GE_HEAP_GRANULARITY`, 256 KiB) is the eight windows; the page
table structures follow the `.bss` and the stack ends below `0xFFFDE000`, as in ge.u (which puts
the windows' 28 pool pages between them); `0xFFFF8000` up is `GE_FAST_1_28K` ("fast
access region 1") with the trap page; `0xFFE00000`-`0xFFE3FFFF` is its "DRAM FIFO extension"
(`GE_DRAM_FIFO_ADDR`), unmapped here as there. Two differences, neither one the models depend on:
its map has the text from `0xFFE40000` (5.3's ge.u: `0xFFE60000`), and it draws the lookup tables
at `0x03400000` in its physical column with the virtual range unused, where 5.3's ge.u maps the
virtual range; the models follow the code.

**Checked on the traces** (2026-11-11): a scratch build of the model sorted every access of the 22
traces of the command map by the regions above. With paging on, ge.u touches only mapped pages, and
`GE_TABLE_BASE`'s region was the one mapped region the models lacked. GE command `0x64` (IRIS GL's
`lmbind` and `set_lighting`, FIFO u.lo 4B, SGI's `cp_material`, which sends `0x60` and `0x64`; the
names Appendix B carries for the two are `GE_RGB_MATERIAL` and `GE_CI_MATERIAL`, INFERRED) builds a
table of about 1 KiB there, at `0x03400000` plus a page number that command 8 (`GE_SWITCH_CONTEXT`)
sets, reading back what it wrote as it goes (`0xFFE6B868`). The vertex path (command `0x158`,
`GE_ENDPOLYGON`, `0xFFE69AAC`) indexes it with n·h and multiplies by what it loads: the specular
power table (CONFIRMED 2027-01-01 from 5.3's code: `sub_FFEA11D8` has 256 entries made at even steps
from the cosine whose power is 0.002, `0.002^(1/n)`, up to 1; the one-light loop scales n·h to 256
.. 512, where the first eight bits of the mantissa are the index, and takes 0 below the first
entry's cosine; the general routine converts with `pfix`). Reading 0 there, both models drew lit
surfaces without specular highlights. ideas1 makes 6.6 M writes and 5.1 M reads there; mapping the
region changes 335,294 of its raster words (colour registers `0x15`-`0x1D`, about 37,000 triangles)
and 27,843 pixels of its last frame, every one brighter. bt2 and bt3 (backtrace, OpenGL), click6
(buttonfly), tex1, nt2 and gl7 use it too.

**The windows aren't static.** GE command `0x504`, SGI's `GE_PAGEKEY` (`sub_FFE8EFB8`), binds window
n (0-7) into the context (`[0x3820] + 0x6A18 + 4n`) and calls `sub_FFE8ECF8` through `sub_FFE603D4`,
a lone `trap r0, r0, r0` (INFERRED: the handler ge.u copies to `0xFFFFFF00` runs the routine in r16
in supervisor mode). That routine maps a list of the 28 pool pages into window n (`sub_FFEA9C00`),
unmaps window n and stores DIRBASE again with ITI to flush the TLB (`sub_FFEA9D00`), or sends pool
pages back out through the output stores: functions 0, 1 and 2 of the command, `venice.h`'s
`VENICE_GEMEM_MAP`, `_UNMAP` and `_STORE` (CONFIRMED 2027-01-01 from what 5.3's, 6.2's and 6.5.22's
drivers send). Command `0x508`, `GE_PAGELOAD`, makes another such call (`sub_FFE8F1E8`): it takes a
page's words from the packets that follow and puts them into the DRAM. No corpus trace sends either;
the RE tests' gt2 does ([below](#the-trap-and-the-windows)), and so, once, does each of two
recordings of the Onyx's demos (2026-12-17: p.hi 09 {0} to {9}, then p.hi 20 {0, 3, 10} and {1, 3,
10}). SGI's names put them in a family (INFERRED): `GE_PAGE` (`0x500`), `GE_PAGEKEY` and
`GE_PAGELOAD`, which the CP's p.hi 09, 20 and 0F send (`cp_ge_page`, `cp_ge_pagekey`,
`cp_ge_pageload`), beside the kernel's `VENICE_GEMEM_*` requests and its `VENICE_GEF_INTR_PAGE`
message ("GE page store complete", `venice.h`); a window is one of `gemem.h`'s heap segments,
`GE_HEAP_ADDR(KEY)`.

**The kernel pages the heap** (2026-12-23, traces of IRIX 6.5.22 and 6.2, `fcg_ge.u`, and both
kernels' drivers). As the GEs start, the first two arguments of their `ALIVE` message tell the
kernel how many pages and windows there are: 28 pages (5.3's ge.u), 29 (5.3's with patch 918), 49
(6.2's) or 48 (the Onyx's), and 8 windows (CONFIRMED 2026-12-26: `venice_gemem_init` in 5.3's
`venice.o` stores them as `gemem_pgcnt` and `gemem_sections`). ge.u counts the pages as it starts:
those from its own end, rounded up, and four pages of page tables, to `0xFFFDD000`, less the stack's
eight (CONFIRMED: read in 6.5.22's `fcg_ge.u`, and each ge.u's number replayed from a recording). So
a smaller ge.u leaves the kernel more pages. The windows' DRAM holds one context's pages (INFERRED
from its size). When a context with a histogram's tables gets the GEs after another one that has
some, the kernel has the old pages sent to the host (message 8, "GE page store complete", two a
load) and the new ones loaded: p.hi 0F (92 on an FCG) with 139,265 words, 557 KB, which are 4,352
packets of 32 words to every GE with command `0x508`. Four programs that draw a histogram each made
3,650 loads in 24 s. The GEs' threads must not be waited for after each such packet
([re-threads.md](re-threads.md#what-feeds-back-into-the-cp)).

What the driver does then, with SGI's names from 6.5.22's `venice.o` (CONFIRMED by its code; 6.2's IP17
driver has the same routines without names), as a context with pages gets the GEs (`venice_gemem_act`):
1. `venice_gemem_steal_pages`: for each page of others that is in the way p.hi 09 {page}, then p.hi
   20 {2, the list's address in host memory, how many}, the store; a time-out of 60 s; and p.hi 0A
   {0, 8, the rendering node}, the message that it is done.
2. `venice_gemem_reserve_pages`: p.hi 09 {`0x100` | page} for each of its own.
3. p.hi 0F, and the pages' words behind it, on the Crimson by an IDMA of the pages' host memory (p.hi FC
   and FF), and at the end p.hi 20 {0, 1, 0x11}, which maps them.

In `fcg_ge.u` p.hi 09's command `0x500` (`0xFFE8B948`) adds a key to a list, and p.hi 20's
(`0xFFE8B990`) does with the list what its first word says: 0 maps, 1 unmaps, 2 stores. For a store
one GE sets the MPG's list and count, then every GE in turn writes its 1,024 words of each page
marked `0x100` to the output DMA. So a store comes to 8,192 words a page behind one message and in
front of the next, for which the MPG model's queue grows ([re-mpg.md](re-mpg.md), "A full queue"). A
program's end in the middle of a store was a fault of IRIX 6.2's own
([irix-fixes.md](irix-fixes.md#ge-memory-still-being-stored-at-a-programs-end)).

**Seen live (2026-12-03).** IRIX 6.2's OpenGL sends them. In the RE tests
([re-tests.md](re-tests.md)), ogl's first `glPushAttrib(GL_ALL_ATTRIB_BITS)` came after p.hi 09 ten
times (words 0-9) and p.hi 20 {0, 3, 10} from the kernel: libGLcore's ioctl at a context's first
push ([hle-opengl.md](re/hle-opengl.md) "glPushAttrib and glPopAttrib") has the kernel give the GEs
ten pool pages for their attribute stack, in window 3 (INFERRED: the context's window 3 is `[ctx +
0x6A24]`, the stack's base). Every GE then halted at the `trap` (`sub_FFE60314` in 6.2's ge.u,
`0x44000000`), and the program's next glFinish was never answered.

#### The trap and the windows

Both models carry them out ([i860.c](../tools/re/repipe/i860.c) `exec1` and
[ge.c](../tools/re/repipe/ge.c) `window()`; [i860jit.asm](../gfx/i860jit.asm) `h_trap`,
`BR_TRAP` and `win_xlat`):

- **The trap**, as the i860 Programmer's Reference has it (May 1991, chapter 7): U and IM saved in
  PU and PIM and cleared, IT set, FIR the trap's address, then on at `GE_TRAP_HANDLER`
  (`0xFFFFFF00`, SGI's name), not delayed. In dual mode or a delay slot both models halt, as
  before (ge.u never traps there). No other trap is modelled.
- **ge.u's handler** (6.2's, read in IDA; 5.3's runs as well in both models, probe pa1 below,
  not read): at start `sub_FFE600DC`
  copies a stub of 7 words from `0xFFE600C0` to `GE_TRAP_HANDLER`, which saves r1 at `0xFFEF8F44`
  and calls the handler at `0xFFE60124`. That saves the registers at `0xFFEF8F40` and FIR, the
  PSR, DIRBASE, DB, the FSR and the EPSR at `0xFFEF9040`, clears the PSR, sets the FSR to 1 and
  the EPSR to 0, empties the FP pipelines with zeros (`pfld`, `r2apt`, `i2apt`), saves f0-f31 at
  `0xFFEF8FC0` and calls `sub_FFE8F3E0`, which checks IT in the saved PSR and calls the routine in
  r16: map (`sub_FFEA26E0`), unmap (`sub_FFEA27C0`, which stores DIRBASE again with ITI through
  `sub_FFE600B8`) or the page-out through the output stores. It returns with the registers back,
  the PSR set to `0x00800040` and `bri r1`, a plain branch since the PSR was cleared, to the
  caller of `sub_FFE60314` (`sub_FFE8BC50`, `sub_FFE8BF48`).
- **The windows**, `GE_HEAP_BASE` up to `GE_HEAP_BASE` + `GE_HEAP_TOTAL_SIZE` (`0xFFC00000`-
  `0xFFDFFFFF`) and nothing else, go through ge.u's tables as the hardware reads them on a TLB
  miss: DIRBASE's ATE, the directory entry (`0x80`: a 4 MiB page), then the table's entry, each
  present, read from DRAM at every access. No TLB is modelled (ge.u flushes it with ITI when it
  unmaps). A page whose address isn't DRAM, as every window page is at start (physical page 0),
  stays a window address that reads 0, as all of them did before: no corpus trace changed (the
  regression, 118 checks, 0 failed, 2026-12-03). The other loads and stores keep their paths: the
  JIT's inline paths take only DRAM and the GEF RAM, so a window address always reaches `h_ld` or
  `h_st`.
- **Checked offline:** gt2's whole trace replays in both, every record the same (508 MB): 8 traps,
  one a GE, then 4,552 accesses through window 3, every one to DRAM (`0xFFFA4000`-`0xFFFA4900`,
  6.2's pool), none left untranslated (a scratch build of the model that counted them). The
  injected probes pa1 and pa1q ([re-tests.md](re-tests.md) "Injected probes": bt2's state on
  5.3's ge.u, GLQuake's on 6.2's) send the kernel's two commands, push everything, change
  blending, culling, the polygon mode, the scissor, the viewport, the shading and the colour mask,
  pop and draw: venice JIT draws exactly what each control draws with nothing pushed, and so does
  the HLE. Without the two commands venice JIT draws 29 pixels of pa1's 291,885.

### Code in the window: the packet-buffer programs

The GE also executes from the GEF window ([ge.c](../tools/re/repipe/ge.c)). After a reset it
sits at address 0, where an instruction fetch takes the next packet's command as the instruction
(blocking like a `GEF_PBCMD` read), and the delay slot at 4 is `GEF_PBNOP`. The CP sends `0x6800001F`
(`br +0x80`) as the command of a packet-buffer program, so the GE runs slots 0 onwards from
`0x80` and returns to 0 with `bri r0`. GE8prom's bootstrap runs this way (14 words in slots 0-13;
address, count and data in slots 14, 15, 16+, read at `0xB8`/`0xBC`/`0xC0`), and so do the
diagnostics' packet programs (README "Packet buffer"). This whole mechanism is inferred. The i860
resets to `0xFFFFFF00`, and both models simply start it at 0. On the hardware it need not get to 0
first (INFERRED 2026-12-26): a reset sets `GEF_MODE_PB_CODE_MODE`, which shows the slots at
`0xFFFFFF80`; with the command and the Nop below them at `0xFFFFFF00`, as they are below `0x80`, the
first fetch takes the packet's `br +0x80`, which is relative, to slot 0 there, and only the
program's `bri r0` goes to 0.

Ty's picture of the hardware (Ty's notes) has the GEF putting each packet into a ring buffer in
GE DRAM; the GEF's DRAM FIFO registers (`GEF_DFSIZE`, `GEF_DFLEN`, `GEF_DFRP`, `GEF_DFWP`,
`GEF_DFMAX`) and `gemem.h`'s "DRAM FIFO extension" at `GE_DRAM_FIFO_ADDR` (`0xFFE00000`,
`GE_DRAM_FIFO_SIZE` `0x20000`) agree, but the code seen so far reads its packets from the slots at
`0x2080 + 4n`, and no DRAM FIFO is modelled.

### Packets and running

- A packet is a command word plus up to 32 slot words and a mask of the slots the CP set.
  `ge_send(ge, &packet)` ([ge.c](../tools/re/repipe/ge.c)) / `ge_send(ge, cmd, words,
  mask)` ([i860jit.asm:5493](../gfx/i860jit.asm#L5493)) queue it (the JIT's ring holds
  `GE_QMAX` = 64; it returns 1 when full).
- Nothing reaches the slots until the GE pops the packet (a `GEF_PBCMD` read, or a fetch at 0).
  Popping writes the masked slots and the command latch at `0x2008` (`GEF_PBCMD_NOSWAP`)
  ([i860jit.asm:6100](../gfx/i860jit.asm#L6100)).
- **One run until it blocks.** After each send the CP runs that GE until it reads `GEF_PBCMD` with
  nothing queued (or halts): `send_run` in [gfx/cp.asm:2704](../gfx/cp.asm#L2704) calls `ge_send`,
  selects the GE's GEF output register (`gef_select`), `ge_run(ge)`, then `gef_flush` (a waiting low
  output word goes through at the end of a GE run). The reference model does the same through the
  CP's send hook (`run_ge` in `tools/re/repipe/pipe.c`). So normally at most one packet is queued,
  and with the GEs on the pipe thread a GE's whole response to a packet happens inside the CP's
  send. With the GEs on threads of their own (the default), each GE's worker runs its sends exactly
  so, in the order dealt, with the worker's own GEF register, and the merge on the pipe thread keeps
  the serial order ([re-threads.md](re-threads.md#the-ges-on-workers)). **Limit (found
  2026-11-07):** a GE that never blocks freezes the whole emulator, because nothing bounds `ge_run`.
  The RE ide's `rmreset` does exactly that: GE 1 gets a packet whose handler in the stock 5.3 `ge.u`
  (`sub_FFE9F798`, SGI's `GE_INIT_GE`, 0x000; slot 0 = 0) parks it in a loop at 0xFFE9F9D4 that
  stores `GEF_ENDPKT` (GEF 0x20183A0: [re-gef.md](re-gef.md#outctl-and-the-output-bus)) for as long
  as slot 0 is 0. On the hardware the GEs run on their own, the host goes on, and ide resets the
  pipe later; here the CPU's store never returns and all eight CPUs' cycle counters stop. The diags'
  `/usr/diags/RE/ucode/ge.u` is byte-identical to `/usr/gfx/ucode/RE/ge.u`, so this is not a
  microcode-version mismatch. (Found with the pipe on the CPUs' thread, the day before the pipe
  thread.) Open: bound the run (a budget, and a way to resume a GE left running), or model
  `GEF_ENDPKT`'s wait for the bus as a stall the host can see; repipe first. Decision (Ty,
  2026-11-07): tabled, with the rest of the RE ide's RM suite and `dg_list`'s retrace list, until RE
  diagnostics work resumes (Ty's notes). The models hand the output bus on at each `GEF_ENDPKT` and
  keep a GE's output while another GE has it ([re-gef.md](re-gef.md#the-output-bus-in-the-models)),
  not as a stall: the loop's stores fill GE 1's queue, which goes out whole each time it is full,
  and the run still never returns.
- The pipe has 8 GEs, the Onyx's 12 (`GE_GE8`, `GE_GE10`), each with its own `ge_t` and 2 MiB
  ([gfx/pipe.asm](../gfx/pipe.asm)); MPG RESET re-inits every GE (`ge_init`, `ge_start(0)`: waiting
  at address 0, DRAM kept). `pipe_fifo` is called from `sys/mpg.asm`'s FIFO store path: without
  the pipe thread (`-u`) the CP and the GEs run synchronously inside the emulated CPU's store; by
  default they run on the pipe thread and the GE workers ([re-mpg.md](re-mpg.md) "Exports and
  contracts").
- Who sends what (p.hi 02, SGI's `cp_init_ge`; the GE loads,
  `cp_ge_load`; `cp_ge_goto`; the textport and ge.u commands): [re-cp.md](re-cp.md). The CP
  commands' SGI names are INFERRED (the microcode report's Appendix A).

### The microcode images

**`GE8prom.u`** (the GE8 board's EEPROM image, also on disk as `/usr/gfx/ucode/RE/GE8prom.u`; layout
in [ge8prom.py:3](../tools/re/ge8prom.py#L3)): header (`0x11EE`, length `0x40000`, byte sum 0 in the
shipped file, revision 12), MIPS code from `0x10`, the CP ucode at `0x15F60` (a size word, then the
ucode), and the GE header where the CP ucode ends, rounded up to 16 bytes (big-endian text size,
text address, data size, data address): `0x1FF80` in IRIX 5.3's image, `0x20060` in patch 918's,
whose CP ucode is `0xE4` bytes longer (INFERRED from the six images in the collection that keep the
CP at `0x15F60`). The GE text follows the header (little-endian i860; word 0 = the bootstrap's
length, then the bootstrap), then the data. Per Ty's notes the textport GE text is `0x6A60` bytes at
`0xFFE20000` (918's: `0x6A40`), data `0x18E60` bytes at `0xFFE27000`, entry `0xFFE20040` (= text +
`0x40`, what GE_GOTO, the textport image's p.hi 04, sends; `cp.u`'s p.hi 04 is SGI's `cp_ge_goto`).
It is compiled C, not threaded code. `ge8prom.load()` puts text and data in a `ge.GE` and sets the
pc to the entry; `ge8prom.py` as a script writes `tport_cp.bin` and a minimal i860 COFF
(`tport_ge.coff`, magic `0x14D`, big-endian headers) for IDA. Its packet builders give the textport
protocol ([ge8prom.py:55](../tools/re/ge8prom.py#L55)): GE_INIT (the textport image's p.hi 02) →
command `0x000` `[1, ge_count, ge_index, rm_count, 0]`; setup → `0x4F0` `[mode, xres, yres,
pixel_depth, tiles_per_line, console]`; a character → `0x4F4`; ping → `0x4DC` (echoed to MPG-side
register `0x63`, `G_ODMA_COUNT`, which the PROM checks). The textport image numbers these four as
`gecmds.h` does and they fit its names, `GE_INIT_GE`, `GE_TPORT_INIT`, `GE_TPORT_CHAR` and
`GE_CHECKPIPESYNC` (INFERRED: the header doesn't cover the textport image). The runtime's signed
divide at `0xFFE26980` (`r22 = r22 / r23`, hand-written dual-mode frcp + Newton code) is what the
Python model's `divtest.py` exercised (retired with it, 2026-11-01).

#### The textport's GE code

Read from its IDA listing on 2026-11-30 for a textport HLE that Ty then dropped (the textport stays
on the JIT: [re-hle.md](re-hle.md) "Decisions"). INFERRED from the code; the layout, colours, glyph
records, logos and scissor checked against the JIT's draw records of `prom.mpgtrace` and `bt2`'s
boot (`GETEST_RECS`). Names are in [tport_names.idc](../tools/re/ida/tport_names.idc) (5.3's image).
Patch 918's image is the same program; the 918 kernel's reload at shutdown differs from the PROM's
load only in the byte order of text word 0 (the bootstrap's length, not run), hence its other hash.
- **GE_GOTO** clears the program's bss (`0xFFE3FE60` up), so every session starts afresh. Characters
  before the first setup run on that zeroed state (no line buffers): they draw black on black at
  the screen's corner, and the setup's clear covers them (the PROM sends its eeprom errors so).
- **GE_TPORT_INIT** (p.hi 06): mode 0 sets the raster for the screen (`0x8001` = depth << 5,
  `0x418B` = tiles a line, `0x418C` from a table by depth) and the scissor, x 0 .. xres - 2 and y 0
  .. yres - 2 (the code takes 1 off bounds that are inclusive already, so glyphs and the logo image
  lose the screen's last column and top row; fills don't); mode 1 (the kernel's, after the PROM's)
  keeps them. Both then start the textport: the palette (0-7 the eight combinations of full red,
  green and blue, 8 the screen's purple `(0x40, 0, 0x40)`, 9-11 black backgrounds, 12 the text's
  `0xC8` grey, 16-31 a gradient from `(0x60, 0x60, 0x70)` to the purple), the screen cleared to
  purple, the window drawn, and with the last word (`console`) set two logos: "Silicon Graphics
  Computer Systems" at the top left (a run-length table of 7,193 words at `0xFFE29224`, each a run
  of one gradient colour, drawn as one-row fills) and the 640 x 212 "RealityEngine" image at the
  bottom right (three PackBits-style planes at `0xFFE319C0`, `0xFFE367AF`, `0xFFE3B0E4`, unpacked
  once a session). The 4D/480's PROM and kernel send `console` = 1, the Crimson's PROM 0.
- **The window**: 80 x 40 cells of 9 x 16 pixels, fewer on a small screen (CSI 32h; 33h is 80 x 20
  cells 20 high, 34h as 32h), at x0 = (xres - 9 x 80 - 4) / 2 and y0 = (yres - 40 x 16 - 4) / 2 +
  yres / 32 (raster rows, up; 10 below centre instead if the window would reach the logo), the text
  2 pixels inside, a white and a `(0x60, 0x60, 0x70)` frame outside. Glyphs: a 256-entry table at
  `0xFFE310EC` (8 bytes: the rows' offset, w, h, the x and y origin, the advance), 16-bit rows,
  bottom row first, at `0xFFE3028C`. Fill colours are 8 bits << 4, glyph colours c x 4095 / 255.
- **GE_TPORT_CHAR** (p.hi 07) goes through a small VT100-style writer (`tport_write`): characters
  0x20-0x7F and 0xA0-0xFF go into the cursor's line (an 80-cell buffer of character and attribute)
  and are drawn at once; BS deletes to the end of the line, TAB goes to the next multiple of 8, LF
  also returns the carriage; ESC D and ESC M index and reverse index; CSI A, B, C, D move one cell
  whatever the parameter, H places the cursor, J (any parameter) clears the screen, K clears to the
  end of the line, L and M insert and delete lines, h and l 25 show and hide the cursor, h 32-34
  pick the layouts (with a clear), m 0, 4 and 7 set plain, underline and reverse. In the 20-row
  layout ^A and ^F draw a key cap's ends around the text between them (the PROM's "press ^A Esc ^F";
  in the others they do nothing). The cursor is a green cell with its character in the text grey.
  After each character every line marked changed (CR and moves mark the cursor's line, scrolling
  every line) is cleared and redrawn from its buffer, so a scroll redraws all 40 lines.
- **GE_CHECKPIPESYNC** (p.hi 08): each GE stores the word to `G_ODMA_COUNT`. The other commands the
  CP image takes (a small drawing set on u.hi 0D-A0, GE commands `0x3F4`-`0x3FC` and `0x514`-`0x52C`:
  points, rectangles, colours, colormap entries; the kernel's context commands) reach no trace.

**`ge.u`** (`/usr/gfx/ucode/RE/ge.u`, loaded by user-space `gfxinit` through the CP): an i860 COFF
(magic `0x014D`, big-endian headers, little-endian code). Per Ty's notes: `.text` `0xFFE600C0` size
`0xAF980`, `.data` `0xFFF10A40` size `0x141C0`, `.bss` `0xFFF24C00` size `0x903A0`, entry
`0xFFE60100` (gfxinit's p.hi 04, `cp_ge_goto`); 1,376 functions; threaded dispatch `ld.l
[r16+4],r31; bri r31`. `cp.u`/`ge.u` are effectively identical across all IRIX releases; only the
diagnostics carry other variants (`ge_simtst.u`, `ge_pbregs.u`, `ge_ping_mpg.u`, ...) (Ty's notes).
The emulator has since run other `ge.u` builds too: patch 918's ("0918": [re-pick.md](re-pick.md))
and the IRIX 6.2 Crimson master's 1998 build ([re-cp.md](re-cp.md) "Frame buffer to texture
memory"), whose routine addresses differ from 5.3's; GE command numbers change between builds by
design ([re-hle.md](re-hle.md) "Microcode versions").

**Listings.** An IDA processor module of Ty's own for the i860XP (`i860xp`, not in the repository;
IDA's bundled i860 module has bugs) disassembles both. Headless: `idat.exe -A -pi860xp ...
"-Sida/coff_dump.idc <prefix> sweep" <file>`
([tools/re/ida/coff_dump.idc](../tools/re/ida/coff_dump.idc) maps the COFF sections, sets
little-endian, analyses from the entry and optionally sweeps unexplored `.text`);
`ida/tport_names.idc` names the textport code. The ge.u listing (not in the repository) is how the
GEF and DRAM MMIO usage above was found (README; Ty's notes).

## The i860 model (`tools/re/repipe/i860.c`)

### Scope

What the GE code uses (Ty's notes, [i860.c](../tools/re/repipe/i860.c)): no
caches, TLB, interrupts, lock, I/O or big-endian mode; little-endian only. Memory and MMIO come
from the owner's `read`/`write`/`fetch`. `trap` halts (`Halt`); `lock`, `unlock`, `intovr` are
no-ops; `flush` does only its autoincrement. A load that would block raises `Idle`
([i860.c](../tools/re/repipe/i860.c)): nothing of that instruction has happened, and `pc` and
`icount` are unchanged, so it runs again whole once a packet is queued.

The header says the semantics were first written "from the i860 XR/XP manuals as remembered",
with the least certain places marked UNSURE. The i860 Programmer's Reference
(May 1991, covers the XP) has been checked chapter by chapter (8.1-8.6)
and several rules were fixed from it (2026-10-30).

### Core

| Feature | Model | Evidence |
|---|---|---|
| Registers | r0 and f0/f1 never written; f registers are 32-bit words, doubles in even/odd pairs | |
| Loads/stores ([i860.c](../tools/re/repipe/i860.c)) | `ld.b/s/l`, `st.b/s/l` (store offset split across dest and the low 11 bits); `fld/fst .l/.d/.q` with autoincrement; `ixfr`; `pfld` through a 3-stage load pipeline (the destination gets the words of the `pfld` three before; empty stages write nothing). Loads happen before the autoincrement and the pipeline shift, so a load that blocks changes nothing ([i860.c](../tools/re/repipe/i860.c)) | Ordering: a fix (2026-10-29): ge.u's image loads spanning packets came out zero |
| Integer ALU ([i860.c](../tools/re/repipe/i860.c)) | `addu` CC = carry; `subu` CC = src2 <= src1 (unsigned); `adds` CC = src2 < -src1; `subs` CC = src2 > src1; logic ops CC = result zero; `shr` sets SC, `shrd` uses it; `andh/andnoth/orh/xorh` immediate only | |
| Branches | `bte/btne`, `bc/bnc` not delayed; `br`, `call`, `bri`, `calli` delayed; `bc.t/bnc.t` delayed if taken, skip the next unit if not ([i860.c](../tools/re/repipe/i860.c)); `call`/`calli` set r1 to the instruction's pc + 8, or pc + 12 in dual mode; a branch in a delay slot asserts | |
| `bla` ([i860.c](../tools/re/repipe/i860.c)) | LCC_temp = src2 >= -src1; src2 += src1; taken if the old LCC; delayed | UNSURE details (code) |
| `ld.c`/`st.c` ([i860.c](../tools/re/repipe/i860.c)) | PSR is composed from CC (bit 2), LCC (bit 3), SC (bits 21:17); others are plain storage | |
| EPSR ([i860.c](../tools/re/repipe/i860.c)) | Bits 12:0 read-only = `0x302`: type 2 (i860XP), stepping 3 | Stepping 3 is a GUESS; it must be at least 3, because ge.u (`0xFFEA9560`) and the textport code take a lower stepping for a simulator, print through `trap` and skip installing their trap handler |

### Dual-instruction mode

([i860.c](../tools/re/repipe/i860.c)) An FP instruction with the D bit, in single mode, starts dual
mode after one more single instruction; in dual mode an FP half without the D bit returns to single
mode after one more pair. `d.fnop` (a core instruction) cannot start dual mode (manual 8.6). This
one-instruction lag and the pipelines are what `divtest.py` (retired) checks (Checked: 308/308 exact
quotients).

A pair is the FP half at the 8-aligned pc and the core half at pc + 4:
- Both halves read the registers as they were before the pair (a snapshot of r and f), and the FP
  half runs first.
- The core half's `bc`/`bnc` test the CC from before the pair ([i860.c](../tools/re/repipe/i860.c)).
  The code calls this a GUESS, from ge.u's sine range checks (`pfgt x, pi` next to `bnc general`,
  each compare tested by the next pair's branch).
- An FP compare's CC stands even when the core half also sets CC
  ([i860.c](../tools/re/repipe/i860.c)): manual 8.6.1 rule 4; ge.u pairs `pfgt` with `andnot`
  at `0xFFE75B20`.
- A pair whose core half is an r0-relative 32-bit load of `GEF_PBCMD` (`ld.l`, `fld.l`,
  `pfld.l` at `0x2000` or its alias 0; `abs_load`, [i860.c](../tools/re/repipe/i860.c)) with
  nothing queued waits whole, before either half runs ([i860.c](../tools/re/repipe/i860.c)).
  GUESS (code): ge.u reads its command so (`pfld 0x2000(r0)` next to a `pfmul`); running the FP
  half on every retry pushed its pipeline once per wakeup.

### Floating point: values, precision and rounding

- A value in flight is a `Val`: a float at single or double precision, or a raw 64-bit integer
  ([i860.c](../tools/re/repipe/i860.c)). Raw values (from `fix`, `ftrunc`, `fiadd`, `fmlow`, the
  graphics ops) read as 0.0 when used as an arithmetic operand (the JIT copies this,
  [gfx.inc:590](../gfx/gfx.inc#L590)).
- **Rounding** ([i860.c](../tools/re/repipe/i860.c)): every result is the exact value rounded
  once to the destination precision by FSR RM (bits 3:2: nearest even, down, up, toward zero)
  with FZ (bit 0) flushing results below the smallest normal to zero. ge.u runs with FSR = 1 (FZ,
  traps off). Checked by the RE diagnostics' i860 simulator suite (2026-10-29).
- **No infinities or NaNs** (Known: Programmer's Reference 2.6 / 3.2.3 / 9.3): an
  overflowing result keeps its mantissa with the low-order bits of the exponent (9.3.2, quoted at
  [i860.c](../tools/re/repipe/i860.c)), for singles and doubles. A single with exponent field 255
  is read as an ordinary number, 1.f x 2^128 (GUESS, [i860.c](../tools/re/repipe/i860.c): "the
  hardware computes on the fields, as its overflow results show"). Doubles keep IEEE meanings for
  field 2047, because a double can't hold 2^1024 (a model limitation, the same in the JIT).
- **NaN operands** follow x86: the first NaN operand quieted, else the default NaN
  ([i860.c](../tools/re/repipe/i860.c)). The i860 traps on NaN operands; ge.u meets them
  converting all-ones words. A model choice, not hardware behaviour.
- **Underflowing products without FZ** wrap the exponent: x 2^2048 for doubles (FITTED to the sim
  suite's tests 0x87/0x89/0x8C, to the bit), x 2^256 for singles (GUESS by analogy)
  ([i860.c](../tools/re/repipe/i860.c)). With FZ (ge.u) they flush.
- Exact zeros: -0 only from (-0) + (-0), or any exact zero when rounding down
  ([i860.c](../tools/re/repipe/i860.c)).
- `famov` converts by the FSR; `fix` rounds by RM, `ftrunc` truncates; `.dd` gives a 64-bit raw
  integer, otherwise 32-bit ([i860.c](../tools/re/repipe/i860.c)).
- **Compares** ([i860.c](../tools/re/repipe/i860.c)): `pfgt` CC = a > b; `pfle` (the same opcode
  with R set) CC is **cleared** when a <= b and set otherwise; `pfeq` CC = a == b. A pipelined
  compare pushes a zero into the adder. The sense of `pfle` is FITTED from MAME's `insn_fcmp` and
  ge.u's clip tests (`pfle min, v; bnc inside`), Checked by xclock drawing completely.
- `frcp`/`frsqr` ([i860.c](../tools/re/repipe/i860.c)) return the exact 1/x and 1/sqrt(|x|) rounded
  to the result precision. UNSURE (code): the real lookup table is not modelled. Zero (and `frsqr`
  of a negative) is a source exception, with traps off the table's answer goes through: taken as for
  exponent field 0, 2^127 / 2^1023 with the zero's sign (`frsqr` ignores the sign) (GUESS).
- `fmlow.dd`: the low 53 bits of the 53-bit product, bit 53 = product bit 105 (UNSURE, code).

### Pipelines

| Unit | Model | Evidence |
|---|---|---|
| Adder | 3 stages ([i860.c](../tools/re/repipe/i860.c)) | |
| Multiplier | 3 physical stages; single-precision sources go 1 → 2 → 3, double sources 1 → 3 with stage 2 := double 0; the result leaving is always stage 3 ([i860.c](../tools/re/repipe/i860.c)) | Depth by **source** precision: Known, manual 8.1.3. Stage 2 = 0 for doubles: FITTED to the sim suite's 0x89 (a `.ss` after `.dd`) |
| Load | 3 stages of up to 4 words, `pfld` only | |
| Graphics | 1 stage ([i860.c](../tools/re/repipe/i860.c)) | After MAME's i860 core |

Rules that cut across them:
- A **scalar** result also stays in the last stage of its pipeline: `fmul`/`fadd` (the sim suite's
  0x8F: a following `pfam` DPC 9 reads it), and `frcp`/`frsqr`/`fmlow`, scalar graphics ops
  and `fxfr` (manual 8.1.4 / 8.5.3). `fxfr` puts the transferred word in the graphics stage
  ([i860.c](../tools/re/repipe/i860.c)).
- A **pipelined op stores the result leaving its pipeline before reading its sources**, so a source
  that is also the destination reads that result; in a pair the snapshot follows
  ([i860.c](../tools/re/repipe/i860.c)). The code labels it GUESS, from ge.u's sine range
  reduction (`pfsub f16, f25, f16` exactly as x/2pi + 1.5 x 2^23 leaves the adder).

### Dual operations (pfam / pfsm / pfmam / pfmsm)

([i860.c](../tools/re/repipe/i860.c)) The DPC field (low 4 bits) selects, per the `DPC` table
([i860.c](../tools/re/repipe/i860.c)), the multiplier's two operands, the adder's two operands
(from K, s1, s2, T, the adder result A, the multiplier result M) and whether T and K load. DPCs
4-7, `0xC`, `0xE` are the KI forms of 0-3, 8, `0xA`. `P` = 1 (pfam/pfsm) sends the adder result to
the destination, `P` = 0 (pfmam/pfmsm) the multiplier's, and in the pfmam forms the "A" choices read
the multiplier result.
- The DPC table is labelled "UNSURE (from memory of the manual)" in the code. It is validated
  numerically by the Python model's `divtest.py` (Ty's notes: after fixing it, only
  r2pt/r2apt/i2pt/i2apt load K; ra1p2/ia1p2 load neither K nor T), and the 2026-10-30 audit lists
  "the DPC table (data paths, K and T loading)" as confirmed against the manual (README).
- The multiplier reads its register operands at the source precision, the **adder at the result
  precision** ([i860.c](../tools/re/repipe/i860.c)). Found in ge.u's triangle setup
  (`0xFFE75BD0`-`0xFFE75BF8`: `pfmul.sd` leaves a double x term, `r2p1.sd` adds it; read as a single
  only its low word got in, and triangles snapped to 2 pixels, the cracks); then confirmed
  by the manual (Known).
- **K-load comes after the multiply.** An instruction that loads KR or KI (r2pt, r2apt, i2pt, i2apt)
  multiplies by K's *old* value; K takes fsrc1 for the instructions after it, as T does with the
  multiplier result. The manual's graphics transform says so: example 12-22, step 14, `d.i2apt.ss
  VY, M24, Ux` loads the next vertex's y into KI while its multiplier stage shows y24, the current
  vertex's y times M24. Loading K first broke only ge.u's smooth alpha planes (backtrace's glass
  sphere: [re-raster.md](re-raster.md#blending)), and nothing else in the corpus.
- **T, KR and KI keep a value's bits** across precisions: a single is stored zero-padded, not
  converted, so a value of the other precision is its bits reinterpreted; K is read at the
  multiplier's source precision, T at the result precision (`rekind`,
  [i860.c](../tools/re/repipe/i860.c); manual 8.4).

### The graphics unit

([i860.c](../tools/re/repipe/i860.c)) `fiadd`/`fisub` (64-bit with `.dd`, else 32-bit), `faddp`
(pixel merge by the PSR's pixel size PS, bits 23:22), `faddz`, `form`, `fzchkl`/`fzchks` (the pixel
mask PM, PSR bits 31:24), the 64-bit MERGE register, and `pst.d` (the pixels PM selects, bit 0 = the
lowest address; then PM shifts right by the pixel count). Written after MAME's i860 core
(`i860dec.hxx`), exercised by the diagnostics' simulator suite (2026-10-29).

## The translator (`gfx/i860jit.asm`)

### Interface

From [gfx.inc:881](../gfx/gfx.inc#L881) (Win64 ABI):

| Symbol | Contract |
|---|---|
| `ge_init(ge_t *, void *dram)` | Zero the GE, attach its 2 MiB (zeroed by the caller), set EPSR and the GEF reset values; register the GE among those sharing translations (up to `GE_MAX` = 8); allocate the arena (32 MiB RWX) and hash table (2^18 entries) on first use; drop all translations |
| `ge_load(ge_t *, addr, src, bytes)` | Copy into DRAM; if a page holding translated code is touched, flag a flush |
| `ge_start(ge_t *, pc)` | pc, mode 0 (single), status RUN |
| `ge_send(ge_t *, cmd, words[32], mask)` | Queue a packet; 0 ok, 1 queue full |
| `ge_run(ge_t *)` | Run blocks until BLOCKED with nothing queued, HALT or `stop_pc`; returns the status (`GE_STATUS_RUN/BLOCKED/HALT/STOP`). Sets MXCSR to round to nearest, no FTZ, while the GE runs, and restores the caller's |
| `g_ge_out` | `void (*)(addr, value)`: output stores (`0x2000000`-`0x2FFFFFF`); `gfx/pipe.asm` sets it (raster side to `gef_store`, MPG side to `g_pipe_mpg`, `G_FEED_CP` back into the CP) |
| `g_ge_out64`, `g_ge_ras` | `void (*)(addr, u64 value)` / `void (*)(addr, value)`: with `g_ge_log` 0, a raster-side `fst` of a doubleword / a word goes here from `h_fstx` instead of through `g_ge_out` (`gfx/pipe.asm` sets them to `gef_store64` / `gef_store`) |
| `g_ge_log` | `void (*)(kind \| size << 8, addr, value)`: every logged access (kind 0 read, 1 write), or 0 |
| `g_ge_step`, `g_ge_units` | Debugging: a callback before each block; units per block (`BLOCK_UNITS` = 32, 1 for `getest -s`) |
| `g_ge_chain` | 0: no chaining, every block back through `ge_run` (`getest -s`, the script mode's `stop_pc`) |
| `g_ge_rec`, `ge_aot_dump`, `ge_aot_report` | Profiling (`b2r -j` / `-k`, `GETEST_GEDUMP` / `GETEST_GECOUNT`): the translations recorded and turned into a profiling image by `tools/re/geaot.py` ("Profiling the GEs") |

Callers: `gfx/pipe.asm` (init, reset, start at 0), `gfx/cp.asm` `send_run` (send, run), the GE
workers (`gfx/gework.asm`, which run each send as `send_run` does), and `getest`. A GE is run by
one thread at a time: the pipe's, or its worker. The translations are shared: making one is
serialised by `gw_tr_lock`, and a flush waits until no other worker is inside `ge_run`
(`gw_flush_begin`; [re-threads.md](re-threads.md#the-ges-on-workers)).

### State: `ge_t`

([gfx.inc:668](../gfx/gfx.inc#L668)) r[32], f[32], their pair snapshots `snap_r`/`snap_f`, the
control registers (PSR's CC/LCC/SC kept apart and composed by `ld.c`), pc, mode, status, `icount`
(units, pairs count 2, as `i860.c`), KR/KI/T and the adder, multiplier, load and graphics pipeline
stages as `ge_val`s (bits in their own precision + a kind: single, double, raw32, raw64), MERGE,
`snap_cc`/`cmp_cc`, the per-page `codepage` marks, the packet queue, the GEF control registers
and the 32 KiB GEF RAM by canonical address; `pend_t` (with `MODE_PEND` in the mode: the branch
taken before a delay unit that blocked), `link` (the exit `ge_run` is to chain), `gw` (the GE's
worker) and the texture-copy fields (`tc_arm`, `tc_jmp`, `tc_save`). Writes to r0, f0, f1 go to
`junk`.

### Translation

([i860jit.asm:8](../gfx/i860jit.asm#L8); why it is as it is: "Speed" below)
- **Copy-and-patch.** Each guest instruction becomes pre-assembled x86 fragments (in the `.gjt`
  section, which the build id covers) copied into the arena; placeholder dwords
  `0x717171nn` are patched with register offsets, immediates and exit values (`emit`,
  [i860jit.asm:1743](../gfx/i860jit.asm#L1743); the copier itself, `frag_put`, is the CP's
  translator's too). A fragment is known by its number ([gfx/frag.inc](../gfx/frag.inc)).
- **Blocks** are keyed by (pc, mode), mode = `dual | enter_dual << 8 | leave_dual << 16`: the
  dual-mode state machine is simulated at translation time (`tick`,
  [i860jit.asm:1929](../gfx/i860jit.asm#L1929), = `i860.c` `tick_mode`). A block runs to its branch
  plus delay slot, at most `BLOCK_UNITS` (32) units. Non-delayed `bte/btne/bc/bnc` become
  conditional exits inside the block; `bla` exits when taken and continues when not; `bc.t/bnc.t`
  end the block with both paths (the not-taken one skips a unit, as `unit_skip`). An instruction's
  fallback, a status exit and a conditional branch's exit go after the block's last exit
  (`emit_cold`), so the fall-through runs straight on.
- **Chaining.** An exit adds the units completed and goes on to the next block itself: a static
  exit (`CHAIN_EXIT`) through a `jmp` that `ge_run` patches once it has found the block for it
  (`ge_t.link`), a `bri` through the hash's first slot with its own indirect jump
  (`f_exit_probe`). What a block can't do (a first exit, a new block, the GEF window, a stop, a
  pending flush) stores pc and mode and returns to `ge_run`. `g_ge_chain` 0 turns chaining off.
  With the GEs on threads of their own, another GE may be running the `jmp` as it is patched, so
  its four bytes must be fetched all old or all new. They lie inside eight aligned bytes: an exit
  has up to three `nop`s before it (`EMIT_EXIT`), and a block starts at a multiple of 32 bytes.
  CONFIRMED on a Ryzen 9 9950X3D (2026-12-11):
  a displacement across a 32-byte boundary is now and then fetched half new, one inside never.
- **Lookup** ([i860jit.asm:5596](../gfx/i860jit.asm#L5596)): hash `(pc >> 2) ^ mode * 0x45d9f3b`
  into 2^18 16-byte entries `{pc, mode, code}`, linear probing. An entry's code is written first,
  then pc and mode in one store, because `f_exit_probe` looks without a lock (`HASH_PUT`). On a
  miss the block is translated (under `gw_tr_lock` with the GE workers); if the arena has less
  than `ARENA_SLACK` (256 KiB) left, everything is dropped first.
- **Registers in translated code:** `rbx` = `ge_t`, `r12` = host DRAM - `0xFFE00000`, `r13` = the
  block hash, `r15` = the helper table; helpers are reached as `call [r15 + 8n]`, so translated
  code holds no absolute addresses ([i860jit.asm:19](../gfx/i860jit.asm#L19)).
- **Inline:** the integer ALU, branches, and the fast paths of `ld/st/fld/fst/pfld/ixfr`: DRAM
  below its last 128 bytes (those can be the packet buffer; stores also check the page's
  `codepage` mark) and the GEF RAM's plain part. An r0-relative address in either is a constant
  (`static_gram`, `k_dram`); other sites try first the region their address had when the block
  was translated, and with nothing logging a raster-side output store goes straight to the GEF
  conversion (`spec_addr`; "Loads and stores by region"). Also
  inline: the FP instructions ge.u lives on (`fmul`/`fadd`/`fsub`/`famov` and their pipelined
  forms, the dual operations, the compares, `fxfr`, `frcp`, `frsqr`, `ftrunc`, `fix`, `fmlow`,
  `fiadd`/`fisub` at 32 bits), decoded at translation time and done in the host's own precision,
  with `h_fp` (the whole instruction) as the fallback whenever a check fails (`emit_fp`).
- **Helpers (call-outs):** `h_ld`/`h_st` (the GEF's MMIO: `GEF_PBCMD`, `GEF_PBNOP`, control
  registers, output stores; the packet buffer at the top of DRAM; stores to code pages),
  `h_fldx`/`h_fstx`, `h_fp` (the graphics unit's instructions, 64-bit `fiadd`/`fisub`, every FP
  case the fast path can't prove), `h_pfld`, `h_ldc`/`h_stc`, `h_pst`, `h_halt`. A helper that
  can stop the GE is followed by a status check whose exit restores the unit's *starting*
  pc/mode/icount, so a blocked instruction runs again whole.
- **FP pipelines.** Within a block a stage doesn't move: it sits in slot (rotation + stage) % 3, a
  commit is one store into the oldest slot, and the translation tracks the rotations and what it
  knows of each value's kind (`t_k`). Every way out of a block puts the slots back in order
  (`f_rot*`), so blocks start, and `h_fp` and `h_pfld` run, with them in order.
- **Pairs** ([i860jit.asm:4362](../gfx/i860jit.asm#L4362)): both halves read the registers as they
  were before the pair: the pair copies r and f to `snap_r`/`snap_f` (and CC to `snap_cc`), inline
  reads use the snapshot offsets and helpers check `snapon`. A pair whose core half reads nothing
  the FP half writes, or whose FP half is pipelined, needs no copy and runs on the live registers
  (`pair_snap`). If the core half is an r0-relative 32-bit `GEF_PBCMD` load (`cmd_load`,
  [i860jit.asm:4799](../gfx/i860jit.asm#L4799)), `f_cmdwait` exits blocked before either half when
  the queue is empty. A paired FP compare's CC is saved and restored around the core half. A branch
  in the FP half is not supported (halts).
- **FP precision** ([i860jit.asm:6900](../gfx/i860jit.asm#L6900), `fround`): `ge_run` sets MXCSR to
  round to nearest, no FTZ, while the GE runs. With RM = round to nearest (FSR bits 3:2 = 0, all
  that ge.u uses), the native operation gives the model's bits whenever the result is a normal
  number or an exact zero (the fast path). Anything else (another RM, an operand out of the
  single's normal range, a tiny result, an overflow) takes the exact path: operations in host
  doubles with MXCSR RC = FSR RM (same encoding) and FTZ = FZ; a single result rounded once (the
  double operation toward zero with an inexact result's low bit set, round to odd, then
  `cvtsd2ss` by RM); overflow redone with scaled operands to produce the wrapped exponent; an
  underflowing product without FZ rebuilt with exact scalings; exact zeros redone by RM for their
  sign. Single encodings with field 255 are expanded as 1.f x 2^128 (`s2d`).
- **The window** ([i860jit.asm:5746](../gfx/i860jit.asm#L5746)): the packet buffer changes under
  code below `0x8000`, so a block there is kept per pc with the words it was made from
  (`w_cache`) and used again only if they match; on a mismatch it is translated once and not
  kept, until the old words have stopped coming for 4 << (replacements so far) tries. At pc 0 or
  `0x2000`, `ge_run` pops the next packet first (or blocks) and the fetch returns its command
  (`fcmd`): a command that is a `br` or a `call` (the packet-buffer programs' 0x6800001F,
  0x68000027) runs without a translation, any other is translated afresh each time, as is a
  block that read `GEF_PBCMD` or `GEF_PBNOP`. A pc outside DRAM and the window halts.

### Invalidation

([i860jit.asm:88](../gfx/i860jit.asm#L88)) Translating a unit marks its 4 KiB page in every
registered GE's `codepage`. A GE store to a marked page (always through `h_st`) or a `ge_load`
touching one sets that GE's `flush`; at its next block `ge_run` drops **every** translation and
clears all marks. Everything is also dropped when the FSR first gets an RM other than nearest
(`h_stc`, `fe_rm`) and when the arena fills. A block that modifies its own code keeps running the
old translation until it exits (the model would see the new code at once). A pipe's GEs share its
translations: translated code reaches its GE only through `rbx`, which is sound because every GE
gets the same ucode ([i860jit.asm:92](../gfx/i860jit.asm#L92)). Two pipes' share none, as IRIX loads
one's ucode and then the other's. MPG RESET (`ge_init`) also drops everything. With the GEs on
threads of their own, a flush waits until no other worker is inside `ge_run` (`gw_flush_begin`,
[re-threads.md](re-threads.md#the-ges-on-workers)).

### Texture copies skipped

With IRIX 6.2's 1998 ge.u and `-J` (off by default), the translator puts two hooks into the 0x220
handler's row loop (`tc_hook`, at 0xFFECCF34 and 0xFFECCF7C, where DRAM holds its words). The first
is at the loop's start: the GE is armed and its registers saved (`h_tc`). The second, at its exit,
disarms it. The GE's first pop of `GEF_PBCMD` while armed (`h_ld`) finds out what the CP did:
- **The 0x2C8 next:** the CP skipped the copy's rows. `ge_run` resumes the GE after the loop as
  the loop would have left it (`tc_resume`: registers, row count, a zeroed GEF output register),
  and GE 0 tells the raster stage the copy.
- **A 0x2C4 next:** the GE runs its rows.

Details and checks: [irix-fixes.md](irix-fixes.md#depth-copies-into-texture-memory).

### What is not done

Invalidation drops everything; traps halt, as in the model; there is no timing at all. The
graphics unit's instructions and the FP cases the fast path can't prove go through `h_fp`.

## Speed

GL demos live on floating point: a third of ge.u's work in them is dual operations, in pairs. What
makes the translated code fast enough stays exact, byte for byte against the reference model.

**Measured** (2026-11-12, single-threaded `getest -t`, `GETEST_NOLOG=1`, the best of 5): ideas1
1.815 s, ep4 0.545 s, bg6 0.187 s, click6 0.154 s, wm1 0.128 s; ideas1 took 21.0 s before this work.
With the GEs on workers ideas1 takes 0.56-0.58 s (2026-11-26, [perf-ledger.md](perf-ledger.md)
sections 14 and 17). `h_fp` takes about 1% of the units or less on every corpus trace.

**What limits the evidence:** the corpus enters 156 of the 173 GE command routines but reaches only
5,472 of ge.u's 17,974 FP sites (30.4%). The optimisations work on instruction forms, none on an
address or a vertex format, so they hold there by construction, but neither the timing nor the model
has seen those paths.

**The lesson:** this host runs the translated code at 3 instructions a cycle or more, so work
removed counts, and removing a predictable check or a short jump barely shows. Estimate the
instructions first.

### A native operation where it is exact

`ge_run` sets MXCSR to 0x1f80 (round to nearest, exceptions masked) on entry and restores the
caller's on leaving ([i860jit.asm:5553](../gfx/i860jit.asm#L5553)). For RM = nearest `fround` takes
the native operation when the operands aren't exponent 255 and the result is a normal number, or a
zero that is exact (a zero operand of a product, or a + b with a = -b); else the exact path. A
correctly rounded native result equals the round-to-odd path's (one IEEE rounding of the exact
value). FZ only affects tiny results, which go to the slow path.

### The FP instructions

ideas1's FP instructions (484,654,650): dual operations 49% (`pfam` with DPC 9, m12apm, 18%; DPC d,
m12tpm, 9%), pipelined `fmul` 22%, `fadd` / `fsub` 17%, `pfgt` / `pfle` 5%, `fxfr` 3%, `famov` 2%,
`frcp` 1%; almost all single precision, and almost all in dual-instruction pairs.

**The design** (gfx/i860jit.asm `emit_fp`, `pair_snap`, the fragments under "FP instructions"):
- **Each FP instruction is decoded when its block is translated.** It becomes inline code for its
  opcode, precisions, registers and DPC. The prewrite, operand loads, the operation in the host's
  own precision, the result checks and the pipeline moves are all inline, for `fmul` / `pfmul` /
  `pfmul3`, `fadd` / `fsub` / `famov` and their pipelined forms, the dual operations, `pfgt` /
  `pfle` / `pfeq`, `fxfr`, `frcp`, `ftrunc`, `fix` (with RM nearest), `fmlow`, `frsqr` and 32-bit
  `fiadd` / `fisub`.
- **Singles are worked on as singles** (`vmulss`, `vaddss`). One IEEE rounding of the exact
  value is what i860.c's `ieee_round` gives whenever the result is normal or an exact zero, and
  RM is nearest. That leaves no double rounding to worry about, and no `s2d` / `fround`.
- **Exponent-255 singles need no operand check.** They are 1.f x 2^128 to the i860 and an
  infinity or NaN to the host, so they always give an exponent-255 result, which the result
  check catches.
- **T, K, A and M are read as `dualop` reads them:** T and K are rekinded by the same bit
  transformation; A and M are read by their value. In a single operation, a double M or A must be
  exactly a single, such as the 2-stage multiplier's double 0.
- **Every check that fails goes to `h_fp` for the whole instruction.** The only state changed
  by then is the prewrite, and `h_fp` writes it again with the same value.
- **`pfld` is inline too**, as are ld / st / fld / fst to the GEF RAM's plain part (ge.u's
  variables, 0x100-0x1fff and 0x2100-0x7fff; SGI's `gemem.h` names the XSGI area, `GE_XSGI_AREA`
  at 0x1000, and fast access region 2, `GE_FAST_2_20K` at 0x3000-0x7fff (CONFIRMED names): pages
  of DRAM that ge.u maps there and the models keep in the window).
- **A pair copies the registers to the snapshot only when its core half may read what the FP
  half writes** (`pair_snap`). The copy was 512 bytes a pair, and nearly every FP instruction is
  in one. A pipelined FP half writes F(d) only as its prewrite, which goes into the snapshot too,
  and its commit stores the same value again, so such a pair needs no snapshot either. (Not the
  same as running `fst` first: `fst` must see the prewrite, and the oracle caught it at once.)

**What still falls back to `h_fp`** (ideas1, after the output path): 7.67 million calls of 485
million FP instructions; `.ss` dual ops reading a double from A or M that isn't exact in single, 4.5
million (ops 0x09, 0x03, 0x05: after `.sd` / `.dd` work, as at 0xFFE76018), which want an exactness
test inline rather than a helper; then `faddp`, `pfadd.ds`, a dual 0x1a, `frcp` of 0, `frsqr`'s
zero, exponent-255 and NaN cases, and RM other than nearest. By ge.u's 17,974 FP sites only `faddp`,
64-bit `fiadd` and `pfadd.ds` (39 sites, 0.2%) are always `h_fp`; any native site can still fall
back at run time.

### Chaining, kept window code and the output stores

All in gfx/i860jit.asm unless noted:
1. **Chaining.** A block's exit goes straight to the next block, without `ge_run`. A static exit
   (`CHAIN_EXIT`) holds a `jmp` that first falls through to code that names the exit
   (`ge_t.link`); when `ge_run` has found the block for it, it patches the `jmp`
   ([where its bytes may lie](#translation)). A `bri`
   (`f_exit_probe`) reads the hash's first slot with its own indirect jump, for the predictor.
   - `ge_t.flush` stops a chain; the status needs no test, since every helper that changes it is
     followed by `STATUS_EXIT`.
   - `g_ge_chain` 0 turns it off, for getest's `-s` and the script mode's `stop_pc`.
   - flush_all drops the chains with the arena. A recording (`-j`) patches nothing, so its bytes
     stay clean; the profiling image's blocks chain too (its text is made writable at `ge_init`).
2. **Window code is kept.** Code in the GEF window was translated afresh at every entry: 2.1
   million times in ideas1, nearly all one fixed program in the packet slots (`GEF_PBDAT`, from
   0x2080; at 0x98, 1.86 million times, always the same words in a 200,000-dispatch sample). Each
   pc has a kept block (`w_cache`) with the words it was made from, compared on entry. A command
   fetch is still translated each time, and so is a block that read `GEF_PBCMD` or `GEF_PBNOP`
   (0x2000 and 0x2004). On a mismatch the block is translated once and not kept, until the old words
   have stopped coming for 4 << (replacements so far) tries; words that always change can't fill
   the arena.
   - Entering a kept block writes nothing that the GEs' threads share: its misses go
     back to 0 only when there were any, and its replacements are counted from the block in its
     place. Measured in [perf-ledger.md](perf-ledger.md) section 25.
3. **The packet slots are inline without a log.** `P_GLO` puts `GRAMCHK`'s upper plain part at
   0x2008 instead of 0x2100 when `g_ge_log` is empty at translation, as it always is live. Only
   `GEF_PBCMD` and `GEF_PBNOP` are special; `pfld.q [0x20C0]` and its like don't call a helper.
4. **64-bit output stores in one go.** `h_fstx` hands a low and high word on raster-side addresses
   (SGI's `GEF_OUTREGS_PGS`: the output window with `GEF_OUTREGS_DST_PG` clear) to `g_ge_out64`
   (`gef_store64`, gfx/gef.asm) with no log, instead of two trips through `h_st`, `pipe_out`,
   `gef_store` and its pending word.

### The pipelines' slots

The hottest block (`ge_loc_FFE6C5FC_FFE6C648_1`, 32 pairs) ran at IPC 3.15 with almost no L1 misses
or mispredicts: about 13 host cycles a pair, its time following its instruction count, and about 14
of a dual op's 30 instructions were the two pipeline pushes. Each step below in gfx/i860jit.asm:

1. **Store forwarding.** Stage 0's bits and kind are written as one 16-byte store, so the next
   push's 16-byte load is forwarded (as two stores it couldn't be). The same for a qword load of
   `lpipe`'s dword count.
2. **Kinds at translation** (`t_k`). The translation follows each stage's, T's, KR's and KI's kind
   through the block, starting from unknown. A known kind takes the plain load or prewrite without
   its tests. `h_fp` commits the same kinds as the fast path (the result precision), so only an
   instruction left to `h_fp` altogether forgets them.
3. **Cold code** (`cold_add`, `emit_cold`). FP fallbacks, status exits and conditional branches'
   exits go after the block's last exit, so the fast path runs straight on.
4. **Constant addresses** (`static_gram`). An r0-relative load, store, fld, fst or pfld in the plain
   part of the GEF RAM is just that memory, with no range checks; the load pipeline's word counts
   are known too (`K_L0`..`K_L2`). Predictable checks were cheap: these gave almost nothing
   measurable.
5. **Rotating slots** (`K_RA`, `K_RM`, `K_RL`). Within a block a pipeline's stages don't move: stage
   i is in slot (rotation + i) % 3, known at translation.
   - A pipelined operation overwrites the oldest slot, one store, and without the kind when the
     slot's kind is the same.
   - Every way out of a block puts the slots back in order (`f_rot*`): exits inline, status exits
     and conditional exits in their cold stubs. A block always starts with them in order.
   - `h_fp` only sees them in order: a fallback's stub puts them in order, calls it, then puts them
     back in the rotation the fast path has after that instruction.
   - A block with a single push costs a little more (a rotation is 3 stages moved, against a
     shift's 2); longer blocks win that back.

**Code size.** The hottest block's fast path is about 7.6 KB, roughly 235 bytes a pair; its stubs
add 13.7 KB after it, which run only on a fallback or exit. ideas1's 2,128 blocks take 4.37 MB.

### The output path

1. **The CC.** `f_snapcc` is emitted only for `bc`, `bc.t`, `bnc` and `bnc.t`, and every such read
   of the CC is a byte (it had been emitted for every ALU core half, reading a dword just after
   `setcc` wrote its byte, which can't be forwarded).
2. **ALU.** `nop` is `shl r0, r0, r0`: a `shl` or `shra` to r0 emits nothing. `shl`, `shr` and
   `shra` use `shlx`, `shrx` and `sarx` instead of `xchg` and a shift by `cl`. `adds` is `add` and
   `setl`.
3. **The snapshot** (with proposals 2 and 3, above): no snapshot under a pipelined FP half.
4. **The output path.** `h_fstx` goes straight to the GEF for a raster-side word or 64-bit store
   with nothing logging (`g_ge_ras`, `g_ge_out64`). `store`'s numeric codes (`conv_num` and `insert`
   in one piece, with BMI2) need no stack, and `gef_flush` and `gef_store`'s low word tail-call it.
   The raw GEF codes 0 and 1 (SGI's `PASS` and `C12p4RGBA` in `ge_gef.h`, CONFIRMED) are in
   `store`'s leaf too, code 1 with `pext`.
5. **`fiadd` / `fisub` at 32 bits** are translated, `fnop` among them. The graphics unit's helpers
   don't put A and M's slots in order or forget their kinds.
6. **RM.** There is no per-operation test of the FSR's RM until an `st.c` sets another RM. That st.c
   sets `g_ge_rmchk` and drops every translation, and a block ends at any `st.c`, so nothing runs
   on from it without the check. ge.u itself only ever writes 1 to the FSR (FZ, RM nearest), so
   this ucode never takes that path, and no test exercises it.

Tried and not kept: blocks keyed by their entry state (rotation and kinds), with exits going to the
variant for the state they leave. Exact, and slower (2.19 to 2.30 s against 2.00, for twice the hot
code): the rotations it removes were cheap.

### Loads and stores by region

**The census** (a scratch copy of the model, `tools/re/repipe/i860.c`, counting every executed
load and store by site: its region, and how its address could be known when its block is
translated: r0-relative, a block constant (built from r0 and immediates earlier in the same
block, blocks cut as the JIT cuts them), base r2 / r3, or neither):

| Trace | Loads / stores, % of units | r2 / r3 | r0 | Block constant | Neither (of those, sites that always hit one region) | Output stores |
|---|---|---|---|---|---|---|
| ideas1 | 53% | 7% | 35% | 2% | 56% (98%) | 16% |
| ep4 | 47% | 17% | 14% | 9% | 60% (92%) | 7% |
| click6 | 45% | 43% | 7% | 13% | 38% (82%) | 9% |
| wm1 | 44% | 46% | 4% | 12% | 38% (79%) | 9% |
| bg6 (SGI Logo, 0918 ge.u) | 46% | 36% | 10% | 11% | 44% (85%) | 10% |
| promG | 47% | 67% | 0.3% | 7% | 26% (91%) | 3% |
| survey9 | 34% | 19% | 3% | 4% | 74% (12%) | 2% |

- **r2 / r3 hit DRAM every time,** in all seven traces, the PROM's and the diagnostics' included.
- **r0-relative DRAM** (ge.u's variables at the top of DRAM: r0 plus a negative immediate, in
  `gemem.h`'s fast access region 1, `GE_FAST_1_28K` at 0xFFFF8000) is 9% of ideas1's accesses,
  and wasn't folded: only the GEF RAM's were (`static_gram`).
- **The base is usually set before the block,** so nothing in it proves where it points, but a
  site keeps to one region (survey9's memory sweeps aside). The block is translated just before it
  runs, so the GE's registers then are the ones the site will read, as long as no unit before it in
  the block writes them.
- **Output stores** (16% of ideas1's accesses, 64 M) each went through the fragment's failed DRAM
  and GEF RAM tests, `HCALL H_FSTX` and `h_fstx`'s own tests before the conversion: about 37 x86
  instructions, a call and an indirect jump. **All the GEF RAM traffic is above 0x2000.**

**Built** (`gfx/i860jit.asm`): the translator keeps `t_wr`, the integer registers the block has
written so far (`woff`, `f_setr1`, `ld.c`), and `spec_addr` takes a site's address from the GE's
registers when its base (and index) aren't among them. The fragments it chooses test that region
first and carry the general fragment's code behind (the body macros `LDBODY`, `STBODY`,
`FLDBODY`, `FSTBODY`), so a wrong guess is only slower:
1. **Output stores** (`out_spec`; `f_sto32`, `f_fsto1`, `f_fsto2`): an `st.l`, `fst.l` or `fst.d`
   seen on the output's raster side goes straight to the conversion through `h_ras` / `h_out64`
   (helper slots that jump through `g_ge_ras` / `g_ge_out64`, which the GE workers swap; rbx the
   GE, as `h_fstx` calls them), when nothing logs at translation (like `P_GLO`).
2. **The GEF RAM first** (`gram_spec`; `f_ldr*`, `f_str*`, `f_fldr*`, `f_fstr*`): a site seen in
   `P_GLO`-0x7fff tests there first, four instructions falling through to the access.
3. **Constant DRAM addresses** (`k_dram`; `f_ldk*`, `f_stk*`, `f_fldk*`, `f_fstk*`): r0-relative
   addresses in DRAM below the packet buffer are folded, loads a plain `mov`, stores keeping the
   code-page test on a page known at translation.

**Measured** (`getest -t`, `GETEST_NOLOG=1`, the old and new builds alternating, the best of 5):

| Trace | Without, s | With 1-3, s | Less |
|---|---|---|---|
| ideas1 | 1.914 | 1.815 | 5.2% |
| ep4 | 0.579 | 0.545 | 5.9% |
| bg6 | 0.191 | 0.187 | 2.1% |
| click6 | 0.156 | 0.154 | 1.1% |
| wm1 | 0.127 | 0.128 | (none) |

Step 1 alone was 3.1% on ideas1; step 2 gave ep4 most of its share (its GEF RAM stores had taken
an extra jump), little on ideas1, whose `fld`s already fell through to the GEF RAM; step 3 added
about 2% on ideas1.

**Not built: r2 / r3 without the test.** Its ceiling, measured with no test at all (`ld.l` /
`st.l` through r2 / r3 with the address forced into DRAM, a throwaway build): ep4 1.5%, wm1 2.2%,
bg6 1.7%, ideas1 nothing. A guard once a block would get less, and needs a way to run the block
safely when it fails (a fresh translation that makes no assumption), so it was left out.

**Left:** bases written earlier in the block (8% of ideas1's accesses, 3% only stepped by
`adds imm, rX, rX` or an autoincrement: an offset tracked from the block's start would cover
those); the general code after each specialised fast path (out of line it would save a taken
jump an access); the packet slots' low alias 0x00-0xff, always a helper (5-6% in X and buttonfly);
the `GEF_PBCMD` loads; constants built in the block (2-13%, a third of them output stores).

### Profiling the GEs

The translated GE code lives in the JIT's arena, which is in no module, so uProf leaves it out of
every profile. A **static image** of it puts it back.

**How:**
1. **Pass 1:** `b2r -j DUMP` (or `GETEST_GEDUMP=DUMP getest`) records every block the JIT
   makes (i860jit.asm `translate` / `emit_unit`: the units' host offsets, pcs and words). At exit
   it writes those still live, code included (`ge_aot_dump`).
2. **`tools/re/geaot.py image DUMP build/gfx/geaot.asm`** writes them as NASM:
   - a global symbol per block, `ge_<IDA's function or nearest label>_<pc>_<mode>`;
   - a source line per i860 unit: its words, and the i860xp IDA module's disassembly of them
     from IDA's listing of ge.u (by default `build/re/ge_u.lst`, no longer kept: the `idat` line
     in `geaot.py`'s header makes it again; `GEAOT_IDA` names another, below);
   - an execution counter per block (an `inc` before its first byte). The blocks' jumps are
     all relative and inside the block, so the bytes run anywhere.
3. **`build.ps1 -Aot DUMP`** assembles it with `-g` and links `b2r_aot.exe` (every machine,
   as `b2r.exe`) and `getest_aot.exe`, with the image in `gfx/geaot_none.asm`'s place.
4. **On a hash miss, `translate` takes the image's block for (pc, mode)** when every unit's
   words still match DRAM (`aot_find`). Anything else is translated as ever.
5. **Pass 2:** profile `b2r_aot` under uProf. `-k COUNTS` (or `GETEST_GECOUNT`) writes
   the counts, and `geaot.py report build/gfx/geaot.tab COUNTS` lists them. The image's dispatch
   counts count returns to `ge_run`; its per-block counts count every execution.

**Checks:** `getest_aot` on ideas1 gives the same 2,435,047,136 bytes running from the image
(92.4% of dispatches from ideas1's own dump, the same from the live run's). On 2026-12-29 it was 60%
of them, and the draw records (`GETEST_RECS`, both without the log) were the same byte for byte.

**A dump recorded without the log inlines the slots, so a profiling image made from it must be run
without the log too**, or the log misses those accesses.

#### The GE code in IDA (2026-11-12)

The same image as a DLL of its own, to read the translated code in IDA:

1. **A dump from the build in use:** `GETEST_NOLOG=1 GETEST_GEDUMP=build\old\geaot\ideas1.dump
   getest -t build/re/ideas1.mpgtrace out.bin` (or `b2r -j DUMP` from a live run). Without
   the log, as the GEs run live (the packet slots inline); the dump holds this build's
   translations, so make a new one when `i860jit.asm` changes.
2. **`build.ps1 -AotDll build\old\geaot\ideas1.dump`** builds `build\geaot_ideas1.dll`, its PDB
   and `build\geaot_ideas1_ida.py` (`geaot.py dll`). The DLL has no entry point and no imports.
   It holds every block's bytes as the JIT made them (no counters), each exported by name, as
   in the PDB: `ge_<GE command or ge.u function>_<i860 pc>_<mode>`. Its `geaot_ge_t` table holds
   `ge_t`'s field offsets as NASM laid out `gfx.inc`.
3. **In IDA 8.3:** open the DLL (IDA finds the PDB and loads its 2,142 symbols), let the
   analysis finish, then File > Script file `geaot_ideas1_ida.py` (about a minute). It makes
   each block a function of exactly its bounds, puts each i860 unit above its x64 code (pc,
   words, the i860xp module's text) and gives every block a comment (its ge.u routine, command,
   units, size). It also adds the structs `ge_t`, `ge_val`, `ge_lval` and `helpers_t`, and
   shows every `[rbx...]` operand as a `ge_t` field and every `[r15...]` as a helper. The i860's
   r16 is `ge_t.r_16`, because IDA keeps r8-r15 for x64's registers. r12 is the host's DRAM
   less 0xFFE00000, so `[r12+rax]` is the i860's address rax.

The i860 text comes from `build/re/ge_u.lst` unless `GEAOT_IDA` names another listing: 0918's,
`GEAOT_IDA=build/re918/ge_u`, for runs with patch 918; the base one has to be made again first
(above). `geaot.py` checks it: IDA's text must say nop / fnop wherever the dump's words are those
(ideas1 on the base listing: all 1,346; on 0918's: 188), else it warns.

## Verification

Everything is a byte-for-byte comparison of the JIT against the reference model (`tools/re/repipe`).

| Check | Commands | What it covers |
|---|---|---|
| Whole pipe (trace mode) | `repipe t.mpgtrace g.bin`; `getest -t t.mpgtrace o.bin`; `rescmp.py g.bin o.bin` | An emulator MPG trace (`b2r --system IP15 -G GE8prom.u -g`) through the CP and all GEs |
| Where they part | `getest -t t o.bin st.bin` + `repipe --states t st.bin`; then `getest -s t o.bin K` + `repipe --steps t K steps.bin [K2]` | The first FIFO command before which r/f differ; then unit by unit (r, f, adder and multiplier stages) |

`getest GE8prom.u script.bin out.bin` still runs the JIT alone on a script (its format is in
[getest.asm](../gfx/test/getest.asm)), but nothing writes scripts any more; the trace checks
exercise the JIT far more widely.

**`repipe`** runs the reference pipe (CP + GEs) on the trace; the access record's last word is the
GE index (`getest` writes `g_ge_cur`); one marker and the final state of GE 0 at the end.
`getest -t` takes the GE count from the trace's first UBUS_STATUS read (MPG `0x758`, bits 2:0
through `{1,1,1,1,1,2,4,8}`, [getest.asm:201](../gfx/test/getest.asm#L201)), or in an Onyx's trace
from the FCG's `0xa818` (bits 6:4 through `{1,1,2,4,6,8,10,12}`); MPG RESET records call
`pipe_reset`. **`--states`** compares the model's r/f before each FIFO command (counted as every
non-data entry) with `st.bin` (256 bytes per command). **`getest -s`** translates one unit per
block and writes `steps.bin` (at most 200,000 records of `{u64 units since command K, u32 pc, 0,
r[32], f[32], apipe[3], mpipe[3]}`, [getest.asm:12](../gfx/test/getest.asm#L12)); **`--steps`**
compares unit by unit, a unit that blocks and runs again counting once.

`getest -g vectors.bin` checks the GEF output conversion (`gfx/gef.asm`), not the i860; see
[re-gef.md](re-gef.md).

`getest -t` with `GETEST_NOLOG=1 GETEST_WORDS=1 GETEST_MPGW=1` writes every raster word and MPG
store without the log: the paths that only a live run takes, compared between two builds.

**Result:** the regression's pipe checks compare the model with `getest -t` on every corpus trace:
equal.

**Against the hardware's own tests:** the diagnostics' i860 simulator suite (`I860_func`,
`ge_simtst.u`) passes 15 of 17 in the model, run from the I860_func part of an ide trace (README);
0x88 and 0x8A fail (FSR status flags, below).

## Known gaps and open questions

- **SGI's memory map and GEF description:** `GEF_PBCMD_NOSWAP` (the 0x2008 GUESS) and
  `GEF_MODE_PB_CODE_MODE` (the alias at `0xFFFFFF80`; that there is one in high memory SGI's
  pb_pio(1) says) fit what they name without showing it. Still open from them: what the DRAM FIFO
  does (`GE_DRAM_FIFO_ADDR`, and the diagnostics' `GE_DRAM_FIFO_VIRT_ADDR` `0xFFA00000`); whether
  `GEF_MODE_PB_CODE_MODE`, set at reset (`GEF_MODE_DEFAULT` 8), is how the GE reaches its packet
  buffer after a reset (GUESS); the text address and the virtual lookup tables where `gemem.h`'s map
  and 5.3's ge.u differ. See also [re-gef.md](re-gef.md) "Open questions".
- **FSR exception flags** are not modelled (MAME doesn't model them either). The simulator suite's
  0x88 (FSR = 8, rounding up, expecting mask `0x800` after a scalar `fmul.ss` inexact) and 0x8A
  fail. Ty's notes say ge.u never reads the FSR except in its trap save.
- **Traps:** both models carry out the `trap` instruction and translate the eight windows ([The trap
  and the windows](#the-trap-and-the-windows)); ge.u traps only to change its page tables, for GE
  commands `0x504` and `0x508` (`GE_PAGEKEY`, `GE_PAGELOAD`). No other trap (FP, page fault,
  interrupt) is modelled. Whether a NaN operand traps with FP traps off is stated two ways:
  `i860.c`'s comment says the i860 traps on a NaN operand ([i860.c](../tools/re/repipe/i860.c)), the
  README's notes on the manual that special inputs raise a source exception that does not trap with
  FTE clear.
- **`frcp`/`frsqr` tables:** exact results instead of the real approximation (README, Open).
- **Denormals:** the manual says the i860 never generates denormals, but an add/subtract that
  underflows without FZ gives an IEEE denormal in both models (only products wrap). ge.u runs with
  FZ, so it doesn't arise there.
- **Labels that disagree.** The code still calls these GUESS: results land before sources are read;
  the paired `bc`/`bnc` reading the CC from before the pair; and the DPC table is marked UNSURE. The
  README's audit against the manual (2026-10-30) lists all three as "confirmed as modelled" (along
  with the multiplier's precision-mixing rules, `famov` keeping -0, and the dual-mode entry/exit
  lag). The labels should be settled one way or the other.
- **Pair blocking** (the whole pair waits) is a GUESS; only r0-relative `GEF_PBCMD` loads are
  detected in a pair, in both models.
- **A delayed branch's delay unit that blocks** runs again whole when a packet comes,
  then the branch taken before it: the hardware only stalls the bus. The model keeps the target
  (`i860.c` `i860_step`, `pend`), the JIT exits with `MODE_PEND` in the mode and the target in
  `ge_t.pend_t` and runs that unit alone as its own block (`i860jit.asm` `f_exit_pend`); GE 0's
  final state carries it as mode bit 24. `ge.u`'s 0xFFE7C618 (`bla` with
  `pfld 0x2000(r0)` in its delay slot, a packet a turn) needs it whenever a GE outruns the CP.
- **Packet input:** the DRAM FIFO registers (Ty's picture of a ring in GE DRAM; `GEF_DFLEN`,
  `GEF_DFWP` and the others) are unmodelled; how the GE reaches address 0 after reset is open;
  `0x2008` (`GEF_PBCMD_NOSWAP`), the GEF RAM size and the PB alias's invisibility to fetches are
  guesses.
- **`--states` lag:** before PROM command 2027 `getest`'s register states differ from the model's
  although every output matches; it was traced to a one-command lag (that command, p.hi 07 'E', runs
  one FIFO entry later in getest) and stepping from 2026 found no difference (README). Worth knowing
  when `--states` reports a difference.
- **Small model/JIT differences outside the checked paths:**
  - The JIT applies an `fld`/`fst` autoincrement before the access (`emit_ea_f`,
    [i860jit.asm:4289](../gfx/i860jit.asm#L4289)); `i860.c` after the loads. They differ only if a
    register-based autoincrementing `fld` blocks on `GEF_PBCMD`.
  - A multi-word `fld` that leaves the fast path writes each word as it loads (`h_fldx`); the
    model loads all first.
  - `ld.c`/`st.c` of control register 12 or above: the JIT reads 0 / ignores; `i860.c` halts
    ("control register N at ...").
  - None of these occur in the traces.
- **Hash table:** the probe loop has no bound; it relies on the 32 MiB arena filling (and dropping
  everything) before the 2^18 entries do.
- **Unknown instructions** halt (`ge: halted at ... on ...`): a branch in a delay slot or in a
  pair's FP half, a misaligned pair, `trap`, unknown escapes and opcodes.

**Ideas for more speed,** none started:
- **Static kinds within a block** beyond what `t_k` follows, which would drop most of the dual ops'
  kind checks and prewrite branches.
- **The pipeline slots in host registers** (xmm6-15, which Win64 helpers keep) instead of memory:
  that would remove the remaining loads and stores of A and M, at the cost of spills at exits and
  around the fallbacks. The operand loads from F are the larger remainder.
- **`.ss` duals reading inexact doubles:** an exactness test inline rather than a helper.
- **Loads and stores:** the items under "Left" above.

## Sources

- Code: [gfx/i860jit.asm](../gfx/i860jit.asm) (the translator and its helpers; its header is the
  design), [gfx/gfx.inc](../gfx/gfx.inc) (`ge_t`, the GE constants and the module interface),
  [gfx/gework.asm](../gfx/gework.asm) (the GE workers),
  [gfx/test/getest.asm](../gfx/test/getest.asm) (`getest.exe`, the JIT test harness).
- The reference model: [tools/re/repipe/i860.c](../tools/re/repipe/i860.c) (the i860XP
  interpreter, the reference semantics), [tools/re/repipe/ge.c](../tools/re/repipe/ge.c) (one GE:
  the i860, 2 MiB of DRAM and the GEF as far as known),
  [tools/re/repipe/pipe.c](../tools/re/repipe/pipe.c) (the replay, the oracle files and the
  comparison modes: `repipe`).
- [tools/re/ge8prom.py](../tools/re/ge8prom.py): the `GE8prom.u` layout, the textport GE code and
  its packets. [tools/re/ida/coff_dump.idc](../tools/re/ida/coff_dump.idc) and
  `ida/tport_names.idc`: the IDA listings, with Ty's `i860xp` processor module.
- Intel's i860 Programmer's Reference (May 1991), MAME's i860 core
  (`i860dec.hxx`), the RE diagnostics' i860 simulator suite (`I860_func`, `ge_simtst.u`) and
  packet-buffer tests (`ge_pbregs.u`, PB_PIO).
- SGI's names: IRIX 6.0 `gl_dev`'s `usr/include/VENICE/` `gemem.h`, `ge_gef.h`, `ucode_diags.h`
  and `gecmds.h` (copies in `build/re/ucode_versions/include_VENICE_1101386936/`, not in git;
  compared 2026-11-29); the GE and CP command names reached from them in the microcode report,
  `build/re/ucode_versions/REPORT.md` (Appendix B: GE commands, Appendix A: CP commands, both
  INFERRED). The kernel's `VENICE_GEMEM_*` and `VENICE_GEF_INTR_PAGE`: IRIX 5.3's `sys/venice.h`.
- "README" here is the project's first record of the board
  ([README.md](README.md#names-and-sources)).
- Related documents: [re.md](re.md) (RealityEngine overview), [re-cp.md](re-cp.md) (the Command
  Processor that builds the GE packets), [re-gef.md](re-gef.md) (what happens to the GE's output
  stores), [re-mpg.md](re-mpg.md) (the MPG side of the GE's reports), [re-raster.md](re-raster.md),
  [re-threads.md](re-threads.md#the-ges-on-workers), [tools.md](tools.md).
