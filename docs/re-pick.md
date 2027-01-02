# GL picking and selection on the RealityEngine

How IRIS GL's `pick` / `gselect` / `feedback` and OpenGL's selection and feedback (`glRenderMode`)
get their results back from the RealityEngine, layer by layer: IRIS GL, the kernel's venice driver,
the CP, the GEs, and the MPG's ODMA save registers (SGI's `G_ODMA_OFFSET_SAVE`, `G_ODMA_COUNT_SAVE`,
`MPG_ODMA_TABLE_SAVE` and `MPG_ODMA_LITTLE_SAVE`), which carry a pick's word count back to the host.
The emulator models the save registers in [sys/mpg.asm](../sys/mpg.asm) (`odma_run` `.save`), and
the venice HLE does the GEs' part itself ([venice HLE](#venice-hle-2026-11-28)).
[tools/re/pickscan.py](../tools/re/pickscan.py) lists every pick in a `-g` trace and what each model
gives back. The code was read with IDA (Sources).

## Status
- **Modelled:** the ODMA save registers; picking, selection and feedback through the GEs' own
  microcode (venice JIT); through the venice HLE, IRIS GL's picking and selection, IRIS GL's
  feedback and passthroughs, OpenGL's glRenderMode (selection and feedback), glFeedbackBuffer's
  types, glPassThrough, its name stack, and libgl's bbox2 (u.hi 08 / 09): [Feedback and OpenGL's
  selection](#feedback-and-opengls-selection-2026-12-03).
- **Checked:** `/usr/demos/bin/chess` live in the default configuration with `-2 -b` (2026-11-13):
  selecting a piece, moving it and the Hint button all work ([below](#checked-chess-2026-11-13));
  through the HLE offline and live (hle9, 2026-11-28). Feedback and OpenGL's selection: the HLE
  against venice JIT by injection into bt2's, qt3's, rec8's and hle9's state, word for word but for
  the [differences](#differences-the-hle-keeps) (2026-12-03); not run live. Under the polygon modes,
  the program's clip planes and culling, both libraries' feedback and picking the same way
  (2027-01-01, IRIX 5.3's and 6.2's GEs; probes fb5, fbi4, se3, pk1).
- **Evidence:** INFERRED from three `ge.u` users of the save registers and the kernel's PICKFEED
  handler ([The MPG](#the-mpg-the-save-registers)); what `G_ODMA_OFFSET_SAVE` and
  `MPG_ODMA_LITTLE_SAVE` send is a GUESS.
- **Names:** the MPG-side registers' are SGI's (`ge_g.h`, `ge_mpg.h`, `ge_gef.h`:
  CONFIRMED); the GE and CP commands' are SGI's too, carried to these builds (the microcode
  report's Appendices A and B: INFERRED).
- **Not tried:** a program's own feedback or OpenGL selection, live or traced: flight culls with
  `feedback`, compview and imgworks call libgl's `bbox2`.

## Summary

A pick is a pickfeed: a user buffer the GEs write into by ODMA while select mode is on.
- The kernel locks the buffer and hands its page list to the GEs (p.hi 11, SGI's
  `cp_start_pickfeed`).
- libgl turns select mode on (u.hi 49 = 2, `cp_pick`), draws the scene with names (`loadname`), then
  turns it off.
- The GEs write a hit record for each name under which something was drawn inside the pick region.
- The kernel asks for the end (p.hi 12, `cp_finish_pickfeed`) and sleeps.
- One GE answers with a GEF message (code 5, PICKFEED) carrying the buffer's word count left.
- libgl turns the count into hits.

The count reaches the message through an MPG feature: a store to the GE's MPG-side register 0x68
(`G_ODMA_COUNT_SAVE`) sends the swapped-out ODMA set's word
count as the next ODMA data word.

IRIS GL's feedback and OpenGL's selection and feedback are pickfeeds too: the GEs write feedback
words or OpenGL's hit records into the buffer instead of drawing
([below](#feedback-and-opengls-selection-2026-12-03)).

## The path, layer by layer

### IRIS GL (libgl.so)

| Function | Address | What it does |
|---|---|---|
| `gl_g_pick` (`pick`) | 0x0F152B34 | Sets the pick flag (`gl_wstatep` + 0x842), builds the pick matrix (`sub_F152FB0`), then `gselect`. |
| `sub_F152FB0` | 0x0F152FB0 | Builds the pick matrix (below). |
| `gl_g_picksize` | 0x0F152BC8 | Stores the pick region's size at + 0x844 / + 0x846; both must be non-zero. |
| `gl_g_gselect` | 0x0F152738 | See below. |
| `gl_g_endselect`, `gl_g_endpick` | 0x0F1528C4, 0x0F152B98 | See below. |
| `gl_g_feedback`, `gl_g_endfeedback` | 0x0F15242C, 0x0F152500 | The same ioctls, with u.hi 48 = 1 / 0 and mode 1. |
| `gl_start_pickfeed`, `gl_finish_pickfeed` | 0x0F1522F8, 0x0F15238C | `_GLgfxioctl` (0x0F198DA0: `ioctl` on the graphics fd) 0x2715 / 0x2716. |
| `gl_suspend_pickfeed`, `gl_resume_pickfeed` | 0x0F15264C, 0x0F1526D4 | End a pickfeed and add up its words, then restart it on the rest of the buffer. |

**The pick matrix** (`sub_F152FB0`). It reads `getorigin`, `getvaluator(MOUSEX = 0x110)`,
`getvaluator(MOUSEY = 0x111)`, `getviewport` and the pick size (psx, psy). From them:
- x scale = (right - left + 1) / psx, y scale = (top - bottom + 1) / psy;
- x translation = (left + right + 2 · ox - 2 · mx) / psx, and the same for y.

libgl loads this with u.lo 6B (loadmatrix). In the chess trace it is 911, 701, -70, 226 for a click
490 pixels into the window. With chess's window about 911 x 701 pixels on screen, that is a pick
region of one pixel (INFERRED: chess's own `picksize` call wasn't read).

**`gselect(buffer, numnames)`:**
1. Refuses if a pick, select or feedback is already open (+ 0x840 != 0).
2. Uses a temporary buffer if the user's isn't 4-byte aligned, `numnames` is odd, or `numnames` >=
   65536.
3. `gl_start_pickfeed(buf, (numnames + 1) / 2 words)`.
4. Mode 2 at + 0x840, then FIFO u.hi 49 = 2 (select on) and u.lo B7 = 0 (`initnames`).

**`endselect` / `endpick`:**
1. Mode 0 and u.hi 49 = 0.
2. `gl_finish_pickfeed` returns {words, overrun}. A negative word count returns 0.
3. It walks the buffer as 16-bit halves. A record is `n, seq, n names`, padded to a word; `n = 0`
   skips a word.
4. A record whose `seq` equals the previous record's is dropped: every GE writes its own copy (below).
5. The kept records are copied into the user's buffer (`bcopy` from a temporary one).
6. It returns the hit count, or minus the count when the buffer overran and `numnames` != 0.

### The kernel (venice driver)

`VENICEprivate` (0x80138830), the board's private ioctls:
- **case 10005 (0x2715)** copies in {buffer, bytes} and calls `venice_start_pickfeed`;
- **case 10006 (0x2716)** calls `venice_finish_pickfeed` and copies out {words, overrun}.

**`venice_start_pickfeed`** (0x8013B920):
1. The pickfeed's state is per graphics context, or the board's own (board + 0x8F0) without one.
2. Errors: EBUSY if a pickfeed is already open, EINVAL unless the buffer is word aligned, E2BIG past
   4096 pages.
3. `userdma` locks the pages. `kvpalloc` and `vtopv` build their physical page list, copied to a
   contiguous buffer when it spans more than one page.
4. It sends p.hi 11 = {physical address of the list, buffer & 0xFFF, bytes / 4} (privileged FIFO +
   0x1888).

**`venice_finish_pickfeed`** (0x8013BB4C):
1. Arms a 6000-tick `venice_timeout`.
2. Sends p.hi 12 = {this CPU's number (INFERRED: the trace's p.hi 12 says 7, and the interrupt went
   to CPU 7), 5 (`VENICE_GEF_INTR_PICKFEED`), the state's kernel address as a cookie}.
3. Sleeps (`psema`).
4. On waking it returns words = bytes / 4 - left, or -1 if left is -1, and overrun. Then `undma` and
   `kvpfree`.

**`venice_gef_intr`** (0x80140C64), case 5:
- state = `kcomm[1]`;
- left = `kcomm[2]` & 0x7FFFFF;
- overrun = 1 unless `kcomm[2]` bit 23 is set;
- then GEF_INTR_CLEAR, `vsema` and `untimeout`.

Bits 22:0 and 23 are the ODMA word count register's layout ([re-mpg.md](re-mpg.md)): the count left,
and the overrun interrupt enable. In the model the first dropped word clears bit 23 (a GUESS from the
diagnostics); the kernel's reading of it as "no overrun" agrees.

The same two calls bracket `venice_dmaread` (0x8013DA1C, DMA host reads), `load_texture` (0x80144F04)
and `venice_textureformat` (0x80146AF4). Their counts came from the stale word too.
`build/re/bt3.mpgtrace` (OpenGL backtrace; no longer kept) has two pickfeeds with no select or
feedback mode between p.hi 11 and 12, which write nothing. INFERRED: they are one of these.

### The CP (cp.u)

SGI's names (INFERRED: the microcode report's Appendix A for the CP's, Appendix B for the GEs',
which are the same in 5.3's and 0918's `ge.u`):

| FIFO | SGI's name | CP handler | GE command | Slots |
|---|---|---|---|---|
| u.hi 49 select mode | `cp_pick` | 31A7 | 0xE0 (`GE_PICK`) to all GEs | 1 = mode; 0 = 1 on the CP's current GE, 0 on the rest |
| u.hi 48 feedback mode | `cp_feedback` | 31AD | 0xE4 (`GE_FEEDBACK`) to all GEs | the same |
| p.hi 11 | `cp_start_pickfeed` | 29D7 | 0x50 (`GE_START_PICKFEED`) to all GEs, then the next GE | 1-3 = list, offset, words; slot 0 as above |
| p.hi 12 | `cp_finish_pickfeed` | 29DF | 0x54 (`GE_FINISH_PICKFEED`) to all GEs, then the next GE | 4-6 = CPU, code, cookie; slot 0 as above |
| u.lo B7 / B8 / B9 / BA | `cp_initnames` / `cp_loadname` / `cp_pushname` / `cp_popname` | 308D / 3090 / 3093 / 3096 | 0x1EC / 0x1F0 / 0x1F4 / 0x1F8 (`GE_INITNAMES` / `GE_LOADNAME` / `GE_PUSHNAME` / `GE_POPNAME`) to all GEs | 0 = the name |

The GE whose slot 0 is 1 is called *the primary* below. Only it touches the MPG for 0x50 and 0x54.

### The GEs (0918 ge.u)

**Select and feedback mode.** Handler 0xE0 (`GE_PICK`) is `sub_FFEB3428` and 0xE4 (`GE_FEEDBACK`)
is `sub_FFEB3200`.
- Flag 0x1000 (select) or 0x800 (feedback) at GEF RAM 0x3310. Each mode is ignored while the other
  is on.
- With the mode on, the primitive entry points at `[0x3860]` + 0x3FD0 to 0x4008 become the select
  ones (0xFFE90D90, 0xFFE90ED0, 0xFFE91010, 0xFFE84AC8).
- With it off, the normal ones come back (from 0xFFF11CF8-0xFFF11D04, and 0xFFE84928).
- Turning select mode on or off then calls `sub_FFE96170`.
- In select mode the clipper's x and y planes are at ±1.000375 w (`0xFFF13BC4`, 0x3F800C4A, into
  0x32B8), z's at ±w; in feedback mode all six at ±w (CONFIRMED, code and by injection).

**The name stack** is at `[[0x3860] + 0x6B98]`: a depth, then 16-bit names.
- `initnames` (0x1EC, `sub_FFEB38E0`) empties it.
- `loadname` (0x1F0, `sub_FFEB39A0`) replaces the top name, or pushes when the stack is empty.
- `pushname` / `popname` (0x1F4 / 0x1F8, `sub_FFEB3B18` / `sub_FFEB3C90`) act only in select
  mode; push stops at 0x200, and a pop of an empty stack does nothing.
- Each that acts sets "changed" (`[0x3860]` + 0x6B9C = 1) and steps the sequence number at
  0xFFF13C34: one 32-bit counter for both APIs, starting at 1, 0 skipped.
- OpenGL's name commands are other handlers on the same tags ([OpenGL's
  selection](#opengls-selection)); `ge.u`'s dispatch table holds one set or the other by p.hi 13's
  word (`sub_FFEE41E0`).

**Hits.** The select primitive handlers call `sub_FFEB3618` for a primitive that survives the clip.
If the names changed since the last hit, it clears the flag and writes `G_ODMA_DATA`:
- the word `depth << 16 | seq` (seq's low 16 bits);
- then the names, two to a word, the last padded with 0.

Every GE does this for the primitives it was dealt, so a name drawn by several GEs gets one record
from each, all with the same `seq`, which libgl drops.

**0x50 (`GE_START_PICKFEED`), `sub_FFE98EC0`.**
- The primary: `MPG_ODMA_TABLE` = list, `G_ODMA_OFFSET` = offset, `G_ODMA_COUNT` = words |
  0x800000, `G_ODMA_LITTLE` = 0, then
  `GEF_ENDPKT` (0x74).
- Every GE keeps the word count at `[0x3860]` + 0x6CEC (a pickfeed is open).

**0x54 (`GE_FINISH_PICKFEED`), `sub_FFE98F90`, the PICKFEED message** (the primary):
1. `MPG_PACKER_NOP`s and `G_ODMA_FLUSH` (No Ops and Flush).
2. `sub_FFE98DB8(5)`: `G_ODMA_SWAP` (`sub_FFE98BB8`), which puts the buffer's set aside. Then
   `MPG_GEF_INTR` (0x50) = 0, kcomm's `MPG_ODMA_TABLE` / `G_ODMA_OFFSET` / `G_ODMA_COUNT`, and
   `G_ODMA_DATA` = 5.
3. `G_ODMA_DATA` = the cookie.
4. **`G_ODMA_COUNT_SAVE` (0x68)**: the buffer's count goes out as `kcomm[2]`.
5. `sub_FFE98E50(CPU)`: `G_ODMA_COUNT` = 0x800000, then `MPG_GEF_INTR` = vector | CPU << 8 | 0x1000,
   which raises the interrupt. Then `G_ODMA_SWAP` back (`sub_FFE98C20`).
6. `G_ODMA_COUNT` = 0x800000, which closes the buffer, then `GEF_ENDPKT`.

Every GE then sets + 0x6CEC = 0.

**Other users of the save registers** in the same code:
- `sub_FFE99128` (the primary) points a one-word transfer at the list and offset kept at
  `[0x3860]` + 0x6CC8 / 0x6CCC, then stores `G_ODMA_COUNT_SAVE`. INFERRED: it saves the count to the
  host.
- The context save `sub_FFE8D790` starts with a `G_ODMA_SWAP` (`sub_FFE99218`). With a pickfeed
  open, after the context words it stores `MPG_ODMA_TABLE_SAVE`, `G_ODMA_OFFSET_SAVE` and
  `G_ODMA_COUNT_SAVE`, and counts each as one word of the save (`0xFFF250A4`).
- `sub_FFE99050` resumes from saved values: `G_ODMA_COUNT` = count | 0x800000 | 0x80000000, then one
  `G_ODMA_DATA` store of 0.

### The MPG: the Save registers

A store to 0x67 (`G_ODMA_OFFSET_SAVE`), 0x68
(`G_ODMA_COUNT_SAVE`, WC Save), 0x69 (`MPG_ODMA_TABLE_SAVE`, PTP Save) or 0x6A
(`MPG_ODMA_LITTLE_SAVE`, LE Save) sends a register of the *other* ODMA set (the one the last
`G_ODMA_SWAP` put aside) as the next ODMA data word. The stored value is not used. The registers
sent:
- `G_ODMA_OFFSET_SAVE`: its position, where its next word would go;
- `G_ODMA_COUNT_SAVE`: its count, with bit 23 as it stands;
- `MPG_ODMA_TABLE_SAVE`: its list;
- `MPG_ODMA_LITTLE_SAVE`: the `G_ODMA_LITTLE` bit.

In [sys/mpg.asm](../sys/mpg.asm), `mpg_gef_store` queues them like the other ODMA stores. `odma_run`
`.save` reads the other set when the store's turn comes, so the count includes every hit word queued
before it.

**Evidence: INFERRED** from the three `ge.u` users above, which agree.
- In every one, a `G_ODMA_SWAP` puts the transfer aside before the save store.
- The context save counts every save store as one ODMA word.
- The kernel reads the PICKFEED message's third word as the buffer's count. Only the
  `G_ODMA_COUNT_SAVE` store can put it there: the GE writes two data words itself.

The register *names* are SGI's (`ge_g.h`, `ge_mpg.h`: CONFIRMED). They say what each register saves,
which fits what the model sends.

**GUESSES:**
- `G_ODMA_OFFSET_SAVE` sends the position rather than the offset first written. That is what a
  restored transfer needs to carry on. It is INFERRED: picks, feedback passes and histograms cut by
  a context switch end with the right answers through SGI's microcode on 6.2 and 6.5.22 (some 3,000
  rounds, `omf` below), which another value would spoil.
- `MPG_ODMA_LITTLE_SAVE` sends the one `G_ODMA_LITTLE` bit; this model doesn't swap it. `ge.u` never
  stores it.

### A context switch with a buffer open

`ge.u` keeps an open buffer over a context switch (CONFIRMED 2026-12-23 from 6.5.22's `fcg_ge.u`; the
context save above is 5.3's):
- u.hi 08 (0xFFE94150) and `GE_START_PICKFEED` (0xFFE93FD8) set the context's + 0x6CEC to the
  buffer's count, u.hi 09 (0xFFE941E0) and `GE_FINISH_PICKFEED` (0xFFE94080) clear it. Not 0 means a
  buffer is open.
- `GE_DEACT_GE_CONTEXT` (0x0C, 0xFFE89940) swaps the register sets, and with a buffer open sends
  `G_ODMA_OFFSET_SAVE` and `G_ODMA_COUNT_SAVE` as two words of the light context.
- `GE_ACT_CURRENT_CONTEXT` (0x24, 0xFFE8A3C8) puts them back into `G_ODMA_OFFSET` and `G_ODMA_COUNT`.

The kernel's own message after a save swaps to the buffer's set and writes over it, so without the
save the place is lost, and the PICKFEED message later says a count of its own: over 0x7FFFFF "words
left", which the kernel takes for an overrun. libGLcore then returns 0 from glRenderMode and stays
in feedback mode, and every later finish fails with EINVAL. venice HLE saves it as well
([re-hle.md](re-hle.md#an-open-buffer-over-a-switch)).

## Checked: chess (2026-11-13)

Each click on chess's window makes up to two picks: the button bar (10 buttons: 12 name commands
with the two `initnames`), then the board (64 squares: 66). `tools/re/pickscan.py` on the trace of a
run with the save registers dropped (`pickA`: `-g -N`; a click on the e2 pawn at
screen (590, 776), then on Hint at (140, 950)), giving what `endpick` saw then and what the save
registers give:

| Pick | Hit records written | `kcomm[2]` then | endpick saw | `kcomm[2]` now | endpick sees |
|---|---|---|---|---|---|
| pawn, buttons | none | 0x00000045 | 32,699 words, overrun | 0x00808000 | 0 words |
| pawn, board | `n=1 seq=29 name 12` | 0x00000045 | 32,699 words, overrun | 0x00807FFE | 2 words: square 12 |
| Hint, buttons | `n=1 seq=83 name 100` | 0x00000045 | 32,699 words, overrun | 0x00807FFE | 2 words: button 100 |
| Hint, board | none | 0x00000045 | 32,699 words, overrun | 0x00808000 | 0 words |

The 0x45 is whatever an earlier message left in `kcomm[2]`; `bt3`'s trace of 2026-11-01 has the
same value. With the save registers, the three clicks of the next run made four PICKFEED messages
(pstat), so chess doesn't always pick both.

**Fixed run** (`pickB`: the default configuration, i.e. fast core, page JIT,
pipe thread and 8 GE workers, plus `-2 -b -N`; fresh copies of the p0 disks):
- Clicking the e2 pawn turned its square red, and the prompt became "Pick a square to move to with
  Leftmouse".
- Clicking e4 moved it. The computer answered c7c5 (chess's own log: "My move is: c7c5").
- Hint printed "Hint: g1f3".
- The log has no untaken MPG-side register 0x68, and the run shut down cleanly.

## venice HLE (2026-11-28)

The HLE ([re-hle.md](re-hle.md), `--hle`) does the GEs' part itself (gfx/hlegl.asm "picking,
selection and feedback", gfx/hle.asm):
- **p.hi 11** (`h_odmaset`): `MPG_ODMA_TABLE` = the list, `G_ODMA_OFFSET`, `G_ODMA_COUNT` = words |
  0x800000, `G_ODMA_LITTLE` = 0, as 0x50's primary.
- **p.hi 12** (`h_feed`): the PICKFEED message between two `G_ODMA_SWAP`s, the `G_ODMA_COUNT_SAVE`
  store after the cookie.
- **p.hi 15 and 19** (`h_lsave`, `h_lrest`): an open buffer's place goes over a context
  switch in the light context ([above](#a-context-switch-with-a-buffer-open)).
- **u.hi 49** (`hgl_selmode`): select mode per context, on for any word but 0,
  not while feedback is on; the open record goes out first.
- **u.lo B7-BA** (`hgl_initnames` ... `hgl_popname`): the name stack per context, 16-bit names, at most
  0x200; each sends the open record out, then marks a change and steps the sequence number. That number
  is the GEs', one for all contexts and both APIs, 32 bits (IRIS GL's records carry
  its low 16), 0 skipped, and **starts at 1** (ge.u's data at 0xFFF13C34). A pop of an empty stack
  does nothing (it had stepped the number).
- **In select mode** `rec_flush` draws nothing: `fb_rec`, which serves both libraries' selection and
  feedback, takes the record's primitives through its matrix (P x V, the pick matrix in P) and clips
  each to [the pick volume](#the-pick-volume). The first that leaves anything, after a change of the
  names, writes the hit record by ODMA (`hit_put`): `depth << 16 | seq`, then the names two a word.
  One record a change: ge.u's GEs each write their own, which libgl drops.
- **Checked:** rec10 (chess with the JIT, live: the e2 pawn, e4, Hint; chess's log "My move is: e7e5",
  "Hint: g1f3") through the HLE offline: its four pickfeeds' ODMA words are the GEs' word for word: none
  for the button bar, then `0001001D 000C0000` (square 12), `0001006F 001C0000` (square 28),
  `00010095 00640000` (button 100). Live (hle9: rec_p10.txt's clicks with `--hle`, under the
  validation layer, the log empty, a clean shutdown): chess played e2-e4 and answered Hint.
- **The character position** (2026-12-05): in select mode IRIS GL's `cmov` (u.hi 73, `hgl_cmov`) is
  a pick point: the HLE sends it as a one-point record, which `fb_rec` takes as any point, and draws
  nothing for the characters that follow. CONFIRMED from 6.2's ge.u and by injection (2027-01-01,
  probe pk1): `GE_CMOV` (`sub_FFE81D78`) sends the position through the routine that `GE_PICK` put
  there (`sub_FFE813E8`: a point's limits, the hit), and `GE_CHARACTER` (`sub_FFE81490`) draws
  nothing there. The command goes to every GE, so each writes the hit; libgl drops the repeats, and
  the HLE writes one. gt5's igl `select` picks a `cmov` among its names: its picture and the hit
  words it reads back are the JIT's.
- **Not made:** other primitives that don't go through a GL record in select mode.
  Feedback and OpenGL's selection:
  [below](#feedback-and-opengls-selection-2026-12-03).

## Feedback and OpenGL's selection (2026-12-03)

IRIS GL's `feedback` (u.hi 48) and OpenGL's `glRenderMode` (u.lo E5) are pickfeeds too: libgl's
`gl_start_pickfeed` and libGLcore's `__glven_StartPickFeed` make the same ioctls (0x2715 / 0x2716),
so the kernel locks the buffer with p.hi 11 and asks for its count with p.hi 12, as above
(CONFIRMED, code). In either mode the GEs draw nothing: each primitive goes through their
transformation and clipper, and its vertices go into the buffer by ODMA as feedback words, or
into an OpenGL hit record. The HLE does the same on the CPU (gfx/hlegl.asm "picking, selection and
feedback": `fb_rec` and what follows it). The addresses are 918's `ge.u`'s.

### The modes

| FIFO | Call | GE handler | What it does |
|---|---|---|---|
| u.hi 48 {on} | `feedback` / `endfeedback` | `GE_FEEDBACK`, `sub_FFEB3200` | feedback on for any word but 0; nothing while select mode is on |
| u.hi 49 {on} | `gselect`, `pick` / `endselect`, `endpick` | `GE_PICK`, `sub_FFEB3428` | select mode on for any word but 0 (libgl sends 2); nothing while feedback is on |
| u.lo E5 {mode} | glRenderMode | `GE_OPENGL_RENDER_MODE`, `sub_FFEB4A78` | select mode's last hit record out, the name stack emptied; RENDER 0x1C00 both off, FEEDBACK 0x1C01 feedback on, SELECT 0x1C02 select on; another word changes nothing more |
| u.lo BB {type} | glFeedbackBuffer | `sub_FFEB48F0` | the type: a vertex's words ([below](#feedbacks-words)); another type GL_INVALID_ENUM |
| u.hi 98 {n} | `passthrough(n)` | | 176.0, 1.0 and n as a float (-1 as -1.0) |
| u.lo B6 {token} | glPassThrough | | PASS_THROUGH_TOKEN 1792.0, then the float as it came |
| u.lo BC {kind, xmove, ymove} | libGLcore's glBitmap (0), glDrawPixels (1), glCopyPixels (2) in feedback or select mode | | BITMAP_TOKEN 1796, DRAW_PIXEL_TOKEN 1797 or COPY_PIXEL_TOKEN 1798, then the raster position's vertex |
| u.hi 08 / 09 | libgl's `bbox2` | | `cp_start_rdata` / `cp_finish_rdata`: [bbox2](#bbox2-uhi-08-and-09) |

The modes are the GEs' mode word, 0x3310 (0x1000 select, 0x800 feedback; 5.3's `ge.u` keeps it at
0x32D0). CONFIRMED (code; the words by injection, below). The HLE keeps them per context (`gls.sel`,
`gls.fb`), as the context save keeps the GEs'.

### Feedback's words

**IRIS GL** (rec8's and hle9's state, by injection: CONFIRMED). Each primitive is its type and its
word count as floats, then 11 words a vertex (`sub_FFEB3FD8`): a point 95, 11; a line 113, 22; a
triangle 72, 33. A vertex:
- x and y on the screen (the window's origin added: hle9's 100, 10), the middle of a cell of the
  GEs' 1/16 grid
  ([re/hle-irisgl.md](re/hle-irisgl.md#uhi-2e-7-words-the-viewport-and-the-depth-range)), then less
  0.46875 (`0xFFF13BD8`); on the 1/16 grid under `subpixel(FALSE)` too (CONFIRMED 2026-12-31, probe
  vg1);
- z: the depth mapping of z / w, single(double(z x r(w)) x zw5 + zw6), r the GEs' reciprocal (1 / a
  in double, rounded to single, then two Newton steps in singles);
- R, G, B, A x 4095;
- s, t, r, q (0 with texturing off).

**OpenGL** (bt2's state, by injection: CONFIRMED). POINT_TOKEN 1793 and one vertex, LINE_TOKEN 1794
and two (every segment: no LINE_RESET_TOKEN), POLYGON_TOKEN 1795, 3.0 and three: every polygon as
the GEs' triangles. A vertex:
- x and y in the window's coordinates (the viewport's, not the screen's), the lower left corner of a
  cell of the 1/16 grid, floor(16 v + 3/128) / 16 (the margin CONFIRMED 2026-12-31, probe vg2);
- z: (z x 0.5) x r(w) + 0.5 in singles, with no depth range (a point at z 0 under
  glDepthRange(0.25, 0.75) gave 0.5);
- w: r(r(w));
- the colour: 4 words, each at most 1 (2.0 fed back as 1, -1.0 as -1), or in colour-index mode (the
  mode when glFeedbackBuffer came) the index alone, the window's largest at most and then 1/2 more
  (CONFIRMED by injection on 5.3, 6.2 and 6.5.22, 2027-01-01: 3 is 3.5, -2 is -1.5);
- the texture coordinate: s, t, r, q after the texture matrix, unscaled;
- as the type has them (`gls.fbtype`'s flags): 2D x, y; 3D z after them; 3D_COLOR then the colour;
  3D_COLOR_TEXTURE then the texture coordinate; 4D_COLOR_TEXTURE w after z.

u.lo BC's vertex is the raster position as glRasterPos and the moves since left it, whether valid or
not: x and y as glGet answers them ([re/hle-opengl.md](re/hle-opengl.md#glrasterpos-and-glbitmap):
on the grid's corners, a glBitmap's moves added), and w 1 always (CONFIRMED by injection 2026-12-31,
probe rq1).

### How the GEs make them

Both APIs, both modes (bt2's and rec8's state, by injection: CONFIRMED but where a GUESS says):
- **The primitives** as the GEs assemble them: a quad (v3, v0, v1) then (v1, v2, v3), a strip's
  second triangle (v2, v1, v3), a fan and a polygon from v0. In feedback every vertex keeps its
  own colour under flat shading (a flat triangle of three colours fed back three).
- **Clipping** is `ge.u`'s polygon clipper (`sub_FFE8C858`, a plane at a time by `sub_FFE8BEA0`):
  near (w + z), far (w - z), then x and y (w + x, w - x, w + y, w - y; select mode's at 1.000375
  w), in that order. A vertex is out when its distance's sign bit is set (-0 too). A crossing
  edge's new vertex is (out x d_in - in x d_out) x r(d_in - d_out), r the GEs' reciprocal, each
  word in singles (`FFE645D8` / `FFE64760`). The clipped polygon goes out as a fan from its first
  vertex (one vertex past x = 1: two triangles). A point outside writes nothing.
- **The program's clip planes** (`clipplane`, glClipPlane) cut after those six, in both libraries,
  in feedback and in select mode. Their order only says at which corner the cut polygon's fan
  begins: the GEs take them in the order in which they were turned on, the last in the list taking
  the place of one turned off (CONFIRMED 2027-01-01, 84 random cases of 84).
- **Culling** counts in both libraries, in feedback and in select mode: the triangle's area in
  normalised device coordinates, its sign the window's; front when >= 0 (a clockwise triangle under
  glCullFace(BACK) writes nothing). A triangle without an area, whatever the order of its corners,
  is counter-clockwise, in drawing too (CONFIRMED 2027-01-01).
- **Concave polygons** (`concave(1)`) are decomposed as in drawing
  ([re/hle-irisgl.md](re/hle-irisgl.md#concave-polygons); CONFIRMED 2027-01-01: darts and stars of
  3, 5 and 7 points).

### Polygon modes

**OpenGL's feedback gives what glPolygonMode draws** (CONFIRMED by injection into gt6, IRIX 6.2,
2027-01-01: 48 cases and 780 random ones; probe fb5). Each triangle is clipped first, then what is
left of it goes out by the mode of its face:
- **FILL**: the fan, POLYGON_TOKEN and 3.0 a triangle.
- **LINE**: a LINE_TOKEN for each edge that shows, in order from the clipped polygon's first vertex.
  The cut along a plane is such an edge too, also one of no length where the plane goes through a
  corner. The quad's diagonal, a fan's inner edges and the edges that glEdgeFlag hides don't show.
- **POINT**: a POINT_TOKEN for each corner whose starting edge shows, so each of a polygon's corners
  once, the cut's ends, and the point where a plane crosses the hidden diagonal. Separate triangles,
  strips and fans give each triangle's three. A quad's order is v3, v0, v1, v2.
- A GL_POLYGON of 7 or more corners under POINT, and one of 13 and more under LINE, repeats some of
  them by flags that an earlier primitive left:
  [hle-opengl.md](re/hle-opengl.md#glpolygonmode-ulo-9d).

**IRIS GL's feedback ignores `polymode`** (CONFIRMED by injection, IRIX 5.3's and 6.2's GEs,
2027-01-01: 103 cases; probe fbi4): POINT, LINE and HOLLOW polygons go out as the filled ones'
triangles, and so do old-style polygons (u.lo 52), without their outline. Of an old-style polygon's
last batch of four corners (of 14, 24, 34 ...) the GEs make a quad's two triangles, (v3, v0, v1) and
(v1, v2, v3) of the four; the HLE goes on with its fan.

**Picking** comes out the same under every mode, in OpenGL too: a polygon that covers the whole
region, its own edges and corners outside, has the edges and corners of its cuts there (probe se3).

### The pick volume

CONFIRMED by injection (IRIX 5.3's and 6.2's GEs, 2027-01-01; probes se3, pk1):
- **Polygons, and OpenGL's points**: -k w <= x, y <= k w, -w <= z <= w, k = 1.000375, as `GE_PICK`
  sets it, then the program's clip planes.
- **Lines** the same; but one that lies wholly past one of the planes x, y = +-w is no hit, even
  within k w. The HLE says hit there: 0.0375% of the region's size.
- **IRIS GL's points and its character position** are tested as the viewport's pixels: one on the
  left or the lower edge is out, one on the right or the upper edge in. Both limits lie 1/2048 pixel
  past the edge, as the lines of the vertex grid do. 6.2's `sub_FFE8C7B0` compares with the four
  limits that `sub_FFEA1298` makes of the viewport and the screen mask; what a screen mask inside
  the viewport does isn't asked (GUESS: nothing).

`GE_PICK` (6.2: `sub_FFEA87F0`) puts routines of its own where drawing has its clippers: polygons'
at the context + 0x3FD0-0x3FE0 and + 0x4000 (`sub_FFE8C530`), lines' at + 0x3FE8, 0x3FF0, 0x3FF4 and
0x4004 (`sub_FFE8C670`), points' at + 0x3FEC (`sub_FFE8C7B0`), the character position's at + 0x4008
(`sub_FFE813E8`). `sub_FFEA89D0` writes the hit. `GE_FEEDBACK` is 6.2's `sub_FFEA85E0`.

### OpenGL's selection

The name commands (u.lo B7-BA) in an OpenGL context are `ge.u`'s OpenGL handlers (CONFIRMED,
code; bt2's and qt3's state, by injection):
- **The stack**: 32-bit names, 256 deep, kept in any mode. glInitNames (`sub_FFEB3958`) empties it;
  glLoadName (`sub_FFEB3A88`) replaces the top name, and on an empty stack raises
  GL_INVALID_OPERATION with 918's and 6.2's GEs, pushes with 5.3's; glPushName (`sub_FFEB3BE8`)
  raises GL_STACK_OVERFLOW at 256 and does nothing else; glPopName (`sub_FFEB3D38`) raises
  GL_STACK_UNDERFLOW on an empty stack.
- **The record** (`sub_FFEB3790`): each command that acts, and glRenderMode, first sends it out. If
  anything was hit since the last one: seq, the depth, z min, z max, then the names, a word each.
  Then seq steps, written or not. It is the counter IRIS GL's records use (32 bits, 0 skipped).
- **z** is the low 32 bits of trunc(double(z) x (2^32 - 1)) (`0xFFF13BC8`): 0.65 is 0xA66665FF, 1.0
  0xFFFFFFFF.
- **A hit** is anything the clipper leaves of a primitive, x and y at 1.000375 w. Its vertices'
  window z (as feedback's) widen the hit's z min and z max (`sub_FFEB3F00`;
  an unordered compare counts as outside).
- libGLcore drops seq as it copies the records into the program's buffer.

### bbox2: u.hi 08 and 09

libgl's `bbox2` (compview and imgworks: is any of a box in view?) turns IRIS GL's feedback on over a
box between u.hi 08 (`cp_start_rdata`) and u.hi 09 (`cp_finish_rdata`), and its `gl_waitrdata`
waits for the rdata page's word 0 to be non-zero. The GEs' stores (rec8's state, by injection:
CONFIRMED):
- **u.hi 08**: `MPG_ODMA_TABLE` = the rdata page, `G_ODMA_OFFSET` = 0, `G_ODMA_COUNT` = the page's
  words | 0x80800000 (0x808007FF), `G_ODMA_LITTLE` = 0, then one `G_ODMA_DATA` of 0. The feedback
  words follow it in the page.
- **u.hi 09**: `G_ODMA_SWAP`, then a one-word transfer to word 0 (`MPG_ODMA_TABLE` the page,
  `G_ODMA_OFFSET` 0, `G_ODMA_COUNT` 0x800001, `G_ODMA_LITTLE` 0) whose word is a
  `G_ODMA_COUNT_SAVE` store: the feedback transfer's count. Then `G_ODMA_COUNT` = 0x800000,
  `G_ODMA_SWAP`, `G_ODMA_COUNT` = 0x800000.

Without them `gl_waitrdata` spins for ever.

### glClear and glAccum

OpenGL's glClear and glAccum do nothing in feedback or select mode: `GE_OPENGL_CLEAR` (GE command
0x554, `sub_FFEE7210`) and `GE_ACBUF` (0x1E4, `sub_FFE7CA00`, in an OpenGL context) test the mode
word first (CONFIRMED, code; glClear by injection into bt2: no raster word, the frame unchanged,
the HLE's too). IRIS GL's `clear` and `acbuf` draw in either mode (rec8's, by injection).

### Differences the HLE keeps

- **Lit colours**: the GEs feed back lit colours (an OpenGL lit triangle; chess's pieces); the HLE
  the unlit ones, as its lighting is gl.vert's, on the GPU (not carried out).
- **The texture coordinate**: venice JIT writes stale words there, texturing on or off; whether
  `ge.u`'s or the model's is OPEN. The HLE writes the coordinate.
- **glBitmap's move**: GL moves the raster position after a bitmap in feedback and select mode, and
  so does the HLE. `ge.u` moves only the copy of the GE that took the command, so venice JIT puts
  two bitmaps in a row at one place.
- **The raster position before any glRasterPos**: venice JIT's z is stale (-1.166e-10), the HLE's 0.
- **5.3's seq**: bt2's records carry seq one higher in the HLE than in venice JIT (9 against 8). bt2
  sends 8 glLoadNames in render mode earlier, and 5.3's counter (`0xFFF16DF4`, which skips no 0)
  probably starts at 0 (INFERRED). libGLcore drops seq, so no program sees it.
- **One clipped colour a ulp off** (rec8: alpha 0x444CC001 against 0x444CC000): `ge.u`'s
  interpolation is pipelined dual operations, not followed exactly.
- **IRIS GL's colours from bytes** (`cpack`) are a ulp lower from the GEs: 0xFF gives 4094.9998, for
  they multiply by 4095 / 255 in one step (all releases, 2027-01-01).
- **IRIS GL's texture coordinates with texturing off** are what the GE's vertex table held (0 in
  rec8's and hle9's state, left-overs in gt5's and gr3's), but a coordinate that `texgen` makes is
  given all the same. The HLE writes 0.
- **The order of the program's clip planes**: by number in the HLE, so that a polygon cut by several
  may begin its fan at another corner (5 random cases of 780).
- **A polygon of 13 or more corners** cut or outlined: [above](#polygon-modes).
- **Lines just past the pick region**: [above](#the-pick-volume).
- **IRIS GL's `cmov` in feedback mode**: the GEs write 163.0, 3.0 and the position's x, y and z for
  it; the characters after it write nothing and are drawn (CONFIRMED by injection 2027-01-01, rec8
  and gt5). On 5.3 the three are the position's (x and y 1/32 pixel less than its place, one outside
  the clip volume the last one's again), on 6.2 the same numbers every time, wherever the `cmov`
  went, so a program can't use them there. The HLE writes nothing and draws nothing.
- **5.3's z range**: OpenGL's selection there gives a polygon that a program's plane cuts the z of
  one corner alone, its own slip; the HLE gives the range, as 6.2's GEs do.

**GUESSES**: segments clipped with the polygon clipper's arithmetic (`ge.u`'s line clipper not
read); IRIS GL's colour-index colours (the index as it is); the passthroughs only in feedback mode
(`ge.u` writes OpenGL's in any mode).

## Checking a pick

1. Record with `-g FILE` (the pipe then runs on the CPUs' thread).
2. Log in through xdm.
3. Start the program from the console with `DISPLAY=:0`.
4. Click with `tools/drive.py` steps (`click X Y`, `shot N` with `-W`), then shut down (`/etc/init
   0`, a new "Loading Monitor", `stop`).
5. Run `python tools/re/pickscan.py FILE` (`--words` lists every ODMA word). It reads 0.6 GB in
   about 7 s.

## Open questions

- **`G_ODMA_OFFSET_SAVE` and `MPG_ODMA_LITTLE_SAVE`** (GUESSES above). A context switch in the
  middle of a pick, or a suspend / resume, would exercise them; none has been seen.
- **`sub_FFE99050`'s resume**: what `G_ODMA_COUNT` bit 31 and its one `G_ODMA_DATA` store of 0 do.
  Here bit 31 is ignored, and the 0 lands in the buffer as a word, which libgl skips as `n = 0`.
- **`GEF_ENDPKT` (0x74)** isn't modelled ([re-gef.md](re-gef.md#outctl-and-the-output-bus)). GE
  outputs reach the MPG in the CP's deal order. libgl's duplicate dropping assumes one name's
  records are adjacent in the buffer; that held in these picks (one hit each).
- **Not tried:** a program's own feedback or OpenGL selection (flight, compview, imgworks), and
  whether `venice_dmaread`'s callers or the texture paths were affected by the wrong counts before
  the fix.
- **Feedback:** the GUESSES and the stale texture coordinate in [Differences the HLE
  keeps](#differences-the-hle-keeps); lit colours in the HLE's feedback (its lighting is on the
  GPU).

## Sources

- [sys/mpg.asm](../sys/mpg.asm) (`odma_run` `.save`: the ODMA save registers),
  [tools/re/pickscan.py](../tools/re/pickscan.py) (every pick in a `-g` trace, and what each model
  gives back), [gfx/hlegl.asm](../gfx/hlegl.asm) "picking" and [gfx/hle.asm](../gfx/hle.asm) (the
  venice HLE's).
- **Where the code was read** (IDA 8.3 headless, `tools/re/ida/idadis.py`, on scratch copies):
  - IRIS GL: IRIX 5.3's `/usr/gfx/arch/IP7RE/libgl.so`.
  - The kernel: `build/re918/unix`, the IP7 MP kernel of IRIX 5.3 with patch 918.
  - The CP: `cp.u` as `gfxinit` loads it (p.hi F7 in `build/re/bt3.mpgtrace`, no longer kept),
    through `tools/re/cpdis.py`.
  - The GEs: `build/re918/ge_u.lst`, patch 918's `ge.u`. Its dispatch table is at `0xFFF12540`.
  - OpenGL: libGLcore's `__glven_StartPickFeed` / `__glven_FinishPickFeed` (the same ioctls) and
    `__glvenim_RenderMode`.
- **Probes** (2026-12-03): `tools/re/splice.py` scripts into bt2, qt3, rec8 and hle9, replayed by
  `getest -t` with `GETEST_WORDS` and `GETEST_MPGW` through venice JIT and the HLE, the ODMA words
  compared command by command (scripts not kept).
- **SGI's names:** IRIX 6.0 `gl_dev`'s `usr/include/VENICE/` `ge_g.h`, `ge_mpg.h`, `ge_gef.h`
  (copies in `build/re/ucode_versions/include_VENICE_1101386936/`, not in git); the CP and GE
  commands' in the microcode report, `build/re/ucode_versions/REPORT.md` (Appendices A and B,
  INFERRED).
- **Related docs:** [re-mpg.md](re-mpg.md) (ODMA, the GEF message protocol), [re-gef.md](re-gef.md)
  (the GE's MPG-side registers), [re-cp.md](re-cp.md), [re-ge.md](re-ge.md),
  [re/commands.md](re/commands.md) (u.hi 48 / 49, u.lo B7-BA, p.hi 11 / 12), [re-hle.md](re-hle.md).
