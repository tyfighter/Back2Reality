# The RealityEngine Command Processor (CP)

The CP (the IRIX headers call it CP2) takes the MPG's FIFO stream of commands and data words,
runs a microcoded handler per command, converts data formats and builds the packets it deals to
the geometry engines. The emulator does not model the CP's hardware: in venice JIT, the default
graphics mode ([re.md](re.md)), [gfx/cp.asm](../gfx/cp.asm) translates the guest's own CP
microcode to x86-64, with semantics taken from the reference model
([tools/re/repipe/cp.c](../tools/re/repipe/cp.c), whose header is the main record of what has
been found). In venice HLE (the default for the `cp.u` / `ge.u` pairs it knows,
[re-hle.md](re-hle.md)) the CP runs only the PROM's, the kernel's and the diagnostics' images, and
other releases' `cp.u`; a known `cp.u` never runs.

## Status

As of 2026-12-30:

- **Runs:** the textport ucode in `GE8prom.u` (the PROM, the kernel's textport, sash and ide);
  IRIX 5.3's `cp.u`, and patch 918's, under the X server, IRIS GL and OpenGL (the trace corpus and
  live sessions on the 4D/480), including OpenGL's texture loads (tex_cube, 2026-11-28); IRIX
  6.2's on the Crimson, including its frame-buffer-to-texture copy (shad, 2026-11-15); the RE
  diagnostics' CP2_func passes (2026-10-29).
- **Checked:** the translated CP and GEs equal the reference model record for record on every corpus
  trace: `tools/re/regress.py`'s pipe checks ([re-tests.md](re-tests.md)). That is the two
  implementations agreeing, not hardware evidence.
- **Labelled GUESS** in both implementations: FLAGS, the deal order, streams, the unpacker, the
  readback word's format, the pixel-buffer columns, counted streams, the POP-meets-a-command
  rules and PBEND's lifetime, the in-band command, the restart flag ([Evidence
  summary](#evidence-summary)).
- **Not modelled:** class-00 ops 6, 7, 11-15; B03; WR.I bit 16; `.26` on slot 08 (by SGI's
  numbering the packet's pixel count: [Destinations](#destinations-wri-and-wrd)); WR.D bit 0 and
  source codes 1-3; the CP loading its own RAM; FIFO backpressure and timing.
- **Names:** command tags stay the RE's numbers; SGI's names for the commands
  (INFERRED through RE2), for the GE commands the CP sends (`gecmds.h`, INFERRED) and for the
  packet buffer's registers (`ge_gef.h`) follow the names used before at their first mention
  ([Role](#role)).

## Role

In the hardware (Ty's picture of the flow, Ty's notes 2026-10-28): the MPG queues command and
data words in its FIFO and feeds them to the CP; the CP microcode pulls data words and converts
formats; the CP builds GE packets and streams them to one or more GEs, all pipelined. The RE has
8 GEs at a 75 MHz CP clock; RE2 on Everest has 12 GEs at 100 MHz (Ty's notes).

**There is no documentation of the CP.** Everything below is reverse engineered. The starting
point is a speculative disassembler of Ty's (`cpdisasm`, field layout in its `ucsrc.h`), whose
format is, in Ty's words, their own invention from correlating kernel numbers with `cp.u`; Ty
says cpdisasm is all that is known (Ty's notes). The model was then fitted to: the textport CP
ucode inside `GE8prom.u`, what the GE code expects, the X server's and IRIS GL's handlers in
`cp.u`, and the RE diagnostics' CP2_func tests (`ide.diags.IP5.RE` with `cpdiags.u`). The
comments in `cp.c` label what is a GUESS, FITTED or INFERRED; this doc keeps those labels.

SGI's names for most of the commands are known too (432 of the Crimson master's `cp.u` commands,
INFERRED through RE2's `fcg_xcpcmds.h` in IRIX 6.0's `gl_dev`: the microcode report,
`build/re/ucode_versions/REPORT.md` Appendix A, not in git; [re-hle.md](re-hle.md) "Microcode
versions"); the CP's microcode format itself is still undocumented. This page uses SGI's names: a
command keeps its RE tag (u.lo 8B ...; RE2 numbers its commands differently) with SGI's name beside
it where the page names it, the GE commands the CP sends carry `gecmds.h`'s names (carried to these
builds along matched routines, the same report's Appendix B: INFERRED), and the packet buffer's
registers carry `ge_gef.h`'s.

What the emulator models: dispatch, the four uop classes as decoded, the WR.D conversions, the
packet per GE and the dealing order, the shadow stages, the latch, streams (image writes, readbacks,
the unpacker), the pixel-buffer columns and the "POP met a command" rules. It runs one CP with
`g_pipe_nge` GEs (8, the Onyx's 12: [re-mpg.md](re-mpg.md)). With the GEs on the pipe thread (`-1`,
`-u`, `getest`) every GE packet runs that GE to completion before the CP goes on; with the GEs on
threads of their own (the default) the CP deals the packet to the GE's worker and goes on, and the
merge puts the GEs' output through in the same serial order
([re-threads.md](re-threads.md#the-ges-on-workers)).

Microcode in existence (Ty's notes): the textport pair in `GE8prom.u` (CP image 10246 words:
0x2400 words of dispatch table, then 1030 uops), the GL/X pair `cp.u` + `ge.u` loaded by
`/usr/gfx/gfxinit` (25940 CP words), and diagnostics ucode such as `cpdiags.u` (20240 words).
`cp.u` is effectively identical across all IRIX releases (Ty's notes). The 2026-11-27 microcode
report qualifies that: from IRIX 5.3 on, `cp.u` keeps its command numbers, with a few commands
added or removed and two that change their word counts; before 5.3, and on RE2 (`fcg_cp.u`), the
numbers differ ([re-hle.md](re-hle.md) "Microcode versions").

## The CP's state

| State | Model (`cp.c`) | Emulator (`cp_t`) | Evidence |
|---|---|---|---|
| Microcode RAM: dispatch table, then uops | `table`, `uops`, `base` | `ram` (65536 words) | Layout from cpdisasm (Ty); RAM size 65536 is the emulator's choice |
| 128 registers | `reg[128]` | `reg[128]` | 7-bit register field of class 00 (cpdisasm) |
| STATE = reg 0x1d: hi in bits 9:6, lo in 5:0 | `state()` | `reg[0x1d]` | cpdisasm (`STATE_HI_LO`) |
| The packet being built per GE: 32 slots + slot mask | `packets[]` | `slots`, `mask`, `strm`, `pkts[]` | Inferred (textport, GE code) |
| The current GE (dealing pointer) | `cur` | `cur` | GUESS (Ty: "nowhere known where the pointer lives") |
| Latch (WR with no destination) | `latch` | `latch` | INFERRED (packet-buffer handlers) |
| Shadow slots: 3 stages x 32 | `shadow` | `shadow` | ide CP2 Shadow RAM tests |
| The FIFO of (tag, data) entries | `fifo` (unbounded) | ring, `CP_FIFO_MAX` 65536, an array of the pipe's (`fifo_ptr`), its head and tail in `cp_t` | |
| Default command ([Destinations](#destinations-wri-and-wrd)), unpacker, readback queue, column counter | `scmd`, `uword`/`ubits`/`uskip`/`ucol`/`urows`/`ustart`, `rb`, `pbn` | `scmd`, `uword`/`ubits`/`uskip`/`ucol`/`urows`/`ustart`, `rbq` (16), `pbn` | GUESS (see Streams); the name INFERRED |

[gfx.inc:750](../gfx/gfx.inc#L750) has the whole `cp_t`; [cp.c](../tools/re/repipe/cp.c) the
model's.

### Named registers

From [cpdis.py:34](../tools/re/cpdis.py#L34). The syntax `[g][hl]` prints register r as
`[(r >> 5) & 3][((r >> 4) & 1)(r & 0xf)]`, so `[3][09]` is 0x69 and `[0][17]` is 0x17.

| Reg | Name | What is known |
|---|---|---|
| 0x00 | TEMP | A raw double's second word lands here (GUESS, ide p.hi 61) |
| 0x09-0x0f | NONFILLPOLYMODE, LINESTYLE, POLYSMOOTH, RGBMODE, GLFLAT, CONCAVE, TEXTURING | cpdisasm's names (Ty); X uses `BEQ.I RGBMODE, 1, ...`. POLYSMOOTH (0x0b) is 1 while a polygon may be divided: u.hi 39, u.hi 3C and u.lo 94 set it while CONCAVE, NONFILLPOLYMODE and GLFLAT are all 0. LINESTYLE (0x0a) is u.hi 78's alone, so that IRIS GL's patterned line strips stay whole and OpenGL's (u.lo 9E) are divided (CONFIRMED 2027-01-01, cp10 0x3123-0x319f, 0x3260). FLAGS 7 writes TEXTURING (GUESS). With 0x08, bits 0-7 of FLAGSRC (GUESS, [The context switch](#the-context-switch)) |
| 0x10 / 0x11 / 0x12 | FLAGSRC / FLAGCLR / FLAGSET | FLAGS n (GUESS, fitted to the ide's Flag Ops alone). A WR.D of FLAGSRC reads the mode flags 0x08-0x0f as its low 8 bits; a MOV or POP of it sets them |
| 0x13 / 0x14 | CTR0 / CTR1 | 8 bits, saturating INC/DEC (ide Counter Ops; 8 bits from X's copy handlers) |
| 0x17 | (PBARM) | `MOV [0][17], 1` arms the pixel-buffer columns (GUESS) |
| 0x1a | PBCOUNT | Columns are taken only with PBCOUNT = 3 (GUESS) |
| 0x1b | PBEND | Where a loop goes when a user command ends it, or a readback row ends (GUESS) |
| 0x1c | PBCONTINUE | Where an unpacked row or a full column goes on (GUESS) |
| 0x1d | STATE | Dispatch state |
| 0x68 | [3][08] (PBCOL) | Columns - 1, POPped by X's text handler; counts down a column at a time, and the handler's `WR.D [00], OUT, [3][08]` sends it (GUESS). |
| 0x2a | SWMODE | Reads `SWSEL << 8 \| SWBYTE << 4 \| SWEN` (ide Special Unpacking); a MOV or POP of it sets all three (cp.u's image handlers u.hi 96 / 97 / 26, u.lo FF POP it) |
| 0x2d | | The restore's scratch: it POPs the packet's stream entries here before its last `WR.D.26 [08]` ([The context switch](#the-context-switch)) |
| 0x38 | PC | The interrupted handler's POP (GUESS); in the emulator also the branch it is in the delay slot of ([What a caught handler takes along](#what-a-caught-handler-takes-along)) |
| 0x39 | RESTART | The kernel's `cp_restart` flag: 3 while a handler is suspended, 0 from the next dispatch on. `MOV RESTART, 3` and `POP RESTART` (p.hi FD) resume the handler at PC (GUESS; [The context switch](#the-context-switch)) |
| 0x50 / 0x51 / 0x52 | CVSWAP / F64SWAP / CLAMP | Conversion modes, bit 0 (ide CP2_func; X never writes them) |
| 0x53 / 0x54 / 0x6c / 0x6d | | Only the context save reads them and the restore writes them (CONFIRMED from every release's `cp.u`), so they are what the pixel unit counts with (GUESS). Which holds what isn't known; the emulator's own use of them: [What a caught handler takes along](#what-a-caught-handler-takes-along) |
| 0x60 | [3][00] | Bits 20:16: first-pixel bit offset of an unpacked row; bits 31:28: the float path's fields a pixel - 1, bits 15:0 its two constant bytes (codes 4 and 5, [The float path's fields](#the-float-paths-fields); INFERRED) |
| 0x61-0x64 | [3][01]-[3][04] | [3][01]: the unpacker's order word ([Streams](#streams), "The slots"); in the float path field k's order word is [3][01 + k] (INFERRED) |
| 0x65 | [3][05] | Unpacker bits per pixel, 0 taken as 8; in the float path byte k = field k's bits (INFERRED) |
| 0x66 | [3][06] | The float path: byte k = the bits field k moves the stream on (INFERRED) |
| 0x67 / 0x68 / 0x69 | [3][07] / [3][08] / [3][09] | Image: data words / rows - 1 / row length - 1 pixels; columns: words / columns - 1 / pixels a column - 1 (GUESS) |
| 0x70 / 0x71 / 0x72 | SWEN / SWBYTE / SWSEL | POP.SW swap modes (ide Special Unpacking) |
| 0x6a | [3][0a] | The swap modes again, in SWMODE's layout: a MOV or POP sets all three, a read (bit 7 with 0x2a's bits 6:1) returns them. INFERRED 2026-11-14: the glyph setup u.hi C1 sets it to 0x101 (the bits reversed) before each glyph and to 0 after; the pixel handlers u.lo AF / B4, u.hi 5F and u.hi F6 POP it from the user; the context save reads it and the restore (p.hi 19) POPs it. IRIX 6.2's X text comes out right only so |

The names PC and RESTART match the kernel's context structure: `struct venice_kpcx` in IRIX 5.3's
`sys/venice.h` has `cp_pc` ("cp saved pc... very important") and `cp_restart` ("cp restart flag").
`venice.h` also caches "pixmodes ... for CP2 unpacker registers" (`cp_pixmode_f[7]`,
`cp_eol_offset`). The seven "float path" words are, by their count, the float path's seven
registers: [3][00], [3][05], [3][06] and [3][01]-[3][04], the seven words libGLcore's float-path
table gives each format and type, which u.hi 5F and 8A POP (INFERRED, [The float path's
fields](#the-float-paths-fields)). `cp_eol_offset` is [3][17] (0x77), by its name and place: the
bits of pad at the end of a row, which u.hi 8A and 8B POP as well (INFERRED, [The float path's
fields](#the-float-paths-fields)).

### Microcode RAM and dispatch

The RAM holds big-endian 32-bit words. The first words are the dispatch table, 16-bit uop addresses
two per word, low half first; the table's length is the smallest address in it, and uop *a* is RAM
word *a* ([cp.c](../tools/re/repipe/cp.c), [cpdis.py:20](../tools/re/cpdis.py#L20); the emulator
reads the table straight from RAM at each dispatch, [cp.asm:3492](../gfx/cp.asm#L3492)).

A FIFO entry is (tag, data). The tag is the FIFO store's offset >> 3, 10 bits: bit 9 privileged
page, bit 8 hi half, bits 7:0 the command; data words have tag 0
([cp.c](../tools/re/repipe/cp.c)). Dispatch index ([cp.c](../tools/re/repipe/cp.c)):

- tag < 0x100 (user lo): `(state_lo << 8) | cmd`
- otherwise: `0x4000 | (state_hi << 10) | (region << 8) | cmd`, region = tag bits 9:8
  (cpdis.py: USER,XX / USER,HI / PRIV,LO / PRIV,HI).

So `p.hi 07` is tag 0x307, FIFO offset 0x1838 (the Python model's `cptest.py`, retired `p_hi(n) =
0x1800 + 8n`). Most entries of most states point at a common handler; in the textport image it
covers 18282 entries and sends GE command 0x4E4 ("bad cp cmd"); 0x4E8 "bad command order" and 0x4EC
"cp priv violation" are the other error packets (Ty's notes, from the textport RE; INFERRED from the
GE code's messages). 0x4EC is p.lo's: the numbers of the kernel's commands have handlers there, 29
in 5.3's `cp.u` and 31 since patch 918, which all send RESTART, PC, STATE and 0x300 + n with it
(CONFIRMED 2027-01-01, cp10 0x2a52-0x2a91). SGI's `gecmds.h` has the same three numbers as
`GE_BAD_CP_CMD`, `GE_BAD_CP_CMD_ORDER` and `GE_CP_PRIV_VIOLATION`.

Dispatch consumes the command entry; its data word is the handler's first POP (INFERRED from
the textport; [cp.c](../tools/re/repipe/cp.c)). A data entry (tag 0) at an idle CP is a
command in-band: its word's low 10 bits are the tag, the words after it the data (GUESS, see
[The context switch](#the-context-switch)).

## The uop format

Bits 31:30 are the class. STOP is bit 29 in classes 00, 10 and 11 (the mask `0b10100010`
indexed by bits 31:29, cpdisasm's): the command ends after one more uop (a delay slot): the next
one to run, which is a taken branch's target when the STOP sits in the branch's own delay slot.
`cp.u`'s `u.lo 08` in states L16 / L19 / L21 needs that (GE commands 0x16C and 0x19C are SGI's
`GE_ENDTMESH` and `GE_CLEAR_VERTEX_LIST`, INFERRED names):

```
BEQ CTR0, 9, x          ; a triangle mesh with no vertex since its last cut: 0x19c instead of 0x16c
STOP WR.D [00], POP     ; the branch's delay slot
WR.I.NEXT.END [01], 0x016c
x: WR.I.END [01], 0x019c  ; the STOP's delay slot when the branch is taken
```

Class 01 has no STOP bit.

### Class 00: register operations

| Bits | Field |
|---|---|
| 29 | STOP |
| 28:25 | op |
| 24:18 | register (7 bits) |
| 17:16 | not decoded |
| 15:0 | immediate |

| op | Mnemonic | Semantics | Evidence |
|---|---|---|---|
| 0 | NOP | | |
| 1 | `MOV reg, imm` | reg = imm (CTR0/1: imm & 0xff). Side effects: MOV PBEND marks it kept over the next dispatch; `MOV [0][17], nonzero` arms the columns; `MOV RESTART, 3` resumes the interrupted handler | cpdisasm; side effects GUESS |
| 2 | `POP reg` | reg = next FIFO data word, no conversion (CTR0/1: & 0xff) | cpdisasm |
| 3 | `DEC reg` | max(reg - 1, 0) | ide Counter Ops |
| 4 | `INC reg` | min(reg + 1, 0xff) | ide Counter Ops |
| 5 | `FLAGS n` | n = bits 20:18. FLAGSET bit (n & 3) = FLAGSRC bit n; FLAGCLR = ~FLAGSET & 0xf; n = 7 also TEXTURING = FLAGSRC bit 7 | GUESS, fitted to the ide's CP2 Flag Ops alone; X's `cp.u` has no FLAGS |
| 8 | SHSWAP | swap shadow stages 1 and 2 | ide Shadow RAM tests |
| 9 | SHCOPY | stage 0 -> 1 | ide Shadow RAM tests |
| 10 | SHPUSH | stage 1 -> 2, then 0 -> 1 | ide Shadow RAM tests |
| 6, 7, 11-15 | A06, A07, A0B-A0F | not modelled, logged once | |

The counters' 8 bits: INC/DEC saturate at 0..0xff, and the X server's copy handler u.hi 83
(SGI's `cp_do_read`, an INFERRED name) POPs `(rows - 1) >> 8` into CTR1; with 9 bits kept a
512-row copy waited for 768 rows
([cp.c](../tools/re/repipe/cp.c)).

### Class 01: branches

| Bits | Field |
|---|---|
| 29:28 | op: 0 BR, 1 BEQ, 2 BNE, 3 B03 |
| 27:23 | register (5 bits: only registers 0-31 can be tested) |
| 22 | .I |
| 21:16 | value (6 bits) |
| 15:0 | target uop address |

BEQ/BNE compare the register with the value. Branches have one delay slot (INFERRED: the
textport's GE_INIT loop needs it). With `.I`, a taken branch annuls its delay slot and goes at
once; untaken, the delay slot runs normally (the ide's CP2 Branch Invalidate; X's
`BEQ.I RGBMODE, 1, discard`). Every branch found in a delay slot, in X's ucode and the CP2
tests, follows an untaken `.I` branch (Ty's notes), and the emulator relies on that
([cp.asm:1203](../gfx/cp.asm#L1203)). B03 is not understood: both implementations treat it as
never taken and log it.

### Class 10: WR.I (write an immediate)

| Bits | Field | cpdis name |
|---|---|---|
| 29 | STOP | |
| 28 | broadcast to every GE's packet | `.ALL` |
| 27 | step to the next GE after the write | `.NEXT` |
| 26 | on slot 01: close and send the packet; on slot 02: set the default command (WR.D too: p.hi 19 restores it); on 08 (p.hi 19 only): the packet's pixel count ([below](#destinations-wri-and-wrd)) | `.END` / `.26` |
| 25:21 | slot | `[nn]` |
| 20 | write the GE packet slot | `OUT` |
| 19 | write the slot's shadow, stage 0 | `SH` |
| 18 | OR the latch into the value | `ORL` |
| 17 | imm << 16 | `SHL16` |
| 16 | not understood (logged) | `16` |
| 15:0 | immediate | |

`0x90000000` and `0xb0000000` (`.ALL` and nothing else, with or without STOP) are SYNC in
cpdisasm and do nothing in the model.

### Class 11: WR.D (write a data word)

| Bits | Field |
|---|---|
| 29, 28, 27, 26, 25:21, 20, 19 | as WR.I: STOP, `.ALL`, `.NEXT`, `.26`/`.END`, slot, `OUT`, `SH` |
| 18 | POP: the source is the next FIFO data word, consumed |
| 17:11 | the conversion of a FIFO word (below) |
| 10:8 | without POP: the source. 0 PEEK, 2 PEEK of the readback (bit 9, converted as a POP), 4/5/6 SH0/SH1/SH2, 7 a register; 1 and 3 unknown (1 is treated as PEEK without conversion). With POP: bit 8 = POP.SW (through the swap modes), bit 9 = the readback, not the FIFO ([Frame buffer to texture memory](#frame-buffer-to-texture-memory-uhi-60--83)) |
| 7, 6:1 | the source register when bits 10:8 = 7: bit 7 << 6 \| bits 6:1 (bits 6:1 = 0x2a reads SWMODE, as the ide's test encodes it). Bit 7 from the context save, whose reads with it pair one for one with the restore's POPs of 0x53/0x54 and 0x60-0x6d |
| 0 | not decoded (cpdis prints stray bits as `bits6:1=...?`) |

Sources ([cp.c](../tools/re/repipe/cp.c)):

- **POP** consumes the next data word. **PEEK** (neither POP nor a register) reads it without
  consuming it: `cpdiags.u`'s p.hi 36 writes four slots from one word, three peeks then a POP,
  and the X server's handlers need it (INFERRED).
- **POP.SW** (POP with bit 8) passes the word through the swap modes: with SWEN bit 0, SWSEL bit
  0 reverses the bits, bit 1 reverses the bytes, bit 2 swaps the halves; then SWBYTE bit 0
  reverses the bytes. CONFIRMED with their order by the ide's CP2 Special Unpacking results
  (IRIX 6.2's `/usr/diags/RE/bin/ide`, `unpackswteCmpBuf` at 0x100054F8: each SWMODE with what
  0x12345678 becomes): 0x001 and 0x100 leave it, 0x010, 0x011, 0x110 and 0x201 give 0x78563412,
  0x101 0x1E6A2C48, 0x111 0x482C6A1E, 0x211 0x12345678, 0x401 0x56781234 and 0x411 0x34127856.
  A MOV or POP of 0x2a or 0x6a sets all three at once (the table above). IRIX 5.3's X
  server never sets them. IRIX 6.2's glyph path (u.hi C1, then u.lo E0: six header words broadcast
  as GE 0x384, then the bitmap rows `WR.D POP.SW`) sets 0x6a = 0x101 first: the X server's
  MSB-first bitmap words reach the GEs bit-reversed, as the 6.2 `ge.u` reads them (its XY_X
  spans, [re-raster.md](re-raster.md)). Both releases' `cp.u` have that path
  ([cp.c](../tools/re/repipe/cp.c) `swset`).
- **SH0-SH2** read stage 0/1/2 of the shadow of the slot being written; **a register** reads
  it. Words from these sources are never converted.

### Destinations (WR.I and WR.D)

| Bits 20 / 19 | Destination |
|---|---|
| OUT | the current GE's packet slot (or every GE's with `.ALL`) |
| OUT + SH | the slot and its shadow, stage 0 |
| SH alone | only the shadow, stage 0 |
| neither | the CP latch (INFERRED) |

The latch (INFERRED from the packet-buffer handlers p.hi 03/04/05 in `GE8prom.u` and
`cpdiags.u`, [cp.c](../tools/re/repipe/cp.c)): `WR.I [00], SHL16, 0x6800` drains like
`WR.D [00], POP`, so it writes something other than a slot; and `WR.I.26 [01], ORL, 0x1f`
then sends command 0x6800001f, an i860 `br` the GE runs from its packet buffer. Likewise
`WR.I [00], SHL16, 0x0100; WR.I [0e], ORL, 8` puts 0x01000008 in slot 14.

`.26` on slot 01 (`.END`) closes the current GE's packet (or every GE's, with `.ALL`) and sends it
with the command: WR.I's immediate (ORed with the latch with bit 18), or WR.D's word. The slot
itself is not written, but with SH (bit 19) its shadow is: the vertex handlers close with `WR.I.END
[01], OUT, SH, 0x0194`, and when a strip moves on to the next GE the hand-off resends the last two
vertices closed by `WR.D.END [01], OUT, SH2` / `SH1`, their commands from slot 1's shadow. A handler
may send several packets; `.END` is not the end of the CP command (Ty's notes, textport RE). `.26`
on slot 02 sets the default command and `.26` on slot 08 how many stream entries the packet has;
neither writes a slot (below). `.26` on any other slot isn't seen.

**SGI's numbering** (`ge_gef.h`) gives the packet buffer's addresses "from the CP point of view":
the data slots from `CP_PBDATA_ADDR` 0x0, then `CP_PBCMD_ADDR` 0x21, `CP_PBDEFCMD_ADDR` 0x22 and
`CP_PBPIXCNT_ADDR` 0x28. Read with `.26` as the 0x20 bit of the slot number, those are slots 01, 02
and 08, the three `.26` is seen on: the packet's command (writing it sends the packet), the default
command (the GE reads it as `GEF_PBDEFCMD`; the command stream packets go out with) and the pixel
count (`GEF_PBPIXCNT`, 5 bits: the 64-bit stream entries in the packet). CONFIRMED 2026-12-23 from
6.5.22's `fcg_ge.u` and `fcg_cp.u`: the GE's routine for the context save sends the kernel its
packet's 32 slots, then its two registers, and the restore puts them back with `WR.D.ALL.26 [02]`,
`WR.I.ALL.26 [08], 0` (every GE's packet empty) and `WR.D.26 [08], 0x2d` (the current one's count).
So a packet carries both to its GE beside the slots, and neither write changes a slot. The
diagnostics' p.hi 2C, whose `WR.D.26 [02]` is described under Open questions, is SGI's
`cp_passdefpixcmd` (an INFERRED name, which reads as passing on a default pixel command).

The shadow slots (the ide's CP2 Basic / Extended Shadow RAM tests; [cp.c](../tools/re/repipe/cp.c)):
three stages of 32 slots, which look like the vertices of a strip. X's `cp.u` has 3386 WRs with
SH + OUT, 426 with SH alone, 1404 shadow reads and 281 SHSWAP-SHPUSH ops.

### The WR.D conversion (bits 17:11)

Applied to FIFO words only: a POP, or a PEEK with bits 10:8 = 0. Fitted to the RE ide's CP2_func
conversion tests (`ide.diags`: CP ucode handlers p.hi 36-62 against the tables `cvCmpBuf`,
`cv8/16/32/64CmpBuf`, `cvfCmpBuf`, `cvdCmpBuf`), [cp.c](../tools/re/repipe/cp.c) and
`conv()` at [cp.c](../tools/re/repipe/cp.c). Bits 17:15 the format, 14 signed, 13
normalised, 12:11 the part or the scale.

| 17:15 | Format | 12:11 / 13 | cpdis token |
|---|---|---|---|
| x00 | 8-bit integer, byte 12:11 (0 = bits 7:0) | 13 normalised | `u8.b0`, `s8n.b3` ... |
| x01 | 12-bit, field bit 11 (0 = bits 11:0, 1 = 23:12) | 13 normalised, no scales | `u12.f0` ... |
| x10 | 16-bit, half bit 11 (0 = bits 15:0) | 12 = 1/256, 13 = 1/4096, both = normalised | `s16.h1/256`, `u16n.h0` ... |
| 011 | 32-bit | 12:11 = 1, 1/256, 1/4096, 1/65536; 13 normalised | `u32`, `s32/65536`, `u32n` |
| 111 | 13: the word as it is (`raw`) | | |
| 111 | 14: a single, denormals flushed (`f32`) | | |
| 111 | 12: a double, high word first: 11 clear keeps the word (the handler latches it), 11 set takes it as the low word and outputs the single (`f64.hi` / `f64.lo`) | | |
| 111 | 14 + 13: the low 16 bits by 12:11: as they are, << 16, ORed into the latch, sign-extended (`h16`, `h16<<16`, `h16\|L`, `h16s`) | | |

Arithmetic ([cp.c](../tools/re/repipe/cp.c)):

- Integers become singles rounded towards zero.
- Normalised: divided by D = 2^n - 1 (unsigned) or 2^(n-1) - 1 (signed). 8/12/16-bit as a 0.24
  fixed-point quotient |x| / D, truncated, and one less when exact (D / D = 1 - 2^-24); 32-bit
  as x times 1/D, each rounded towards zero.
- Scaled by 2^-k: (|x| + min(|x|, D) / D) / 2^k with D = 2^k - 1, in fixed point with 24
  fraction bits. So 1 becomes 1/255 at k = 8, and 255 and up (|x| + 1) / 256 - 2^-24.
- A double too big for a single is infinity, too small (signed) zero, an infinity or NaN
  0x7fffffff with its sign.
- The 12-bit format is not run by the ide (its test is compiled out; the table `cv12CmpBuf`
  remains): the model matches that table 72/72 with 16-bit-style inputs (Ty's notes).

Modes ([cp.c](../tools/re/repipe/cp.c)), POPped by the test ucode's p.hi 1F / 20 / 89; X's
`cp.u` never writes them:

- CVSWAP bit 0 with uop bit 17: an 8-bit format takes byte 3 - n, a 16-bit one the other half
  (what it does to 12-bit fields is a GUESS).
- F64SWAP bit 0: a double's low word comes first.
- CLAMP bit 0: signed normalised results are clamped at -1.0 (otherwise -128 / 127 gives
  -1.0079).
- A raw double (111 + 13 + 12) passes both words: the first (11 set) goes to the latch as raw,
  the second (11 clear) outputs the latched word and puts its own in TEMP for the next WR.D
  (GUESS: the ide's p.hi 61).

The 32-bit /4096 results of 0xfffffffe and 0xffffffff in the tables are one unit lower than
the model gives; the comment says "not understood" and the test passes anyway
([cp.c](../tools/re/repipe/cp.c)).

## The GEs: packets and dealing

From [cp.c](../tools/re/repipe/cp.c) and [cp.asm:73](../gfx/cp.asm#L73):

- The CP builds one packet per GE. A plain WR fills the current GE's, `.ALL` every GE's.
- `.NEXT` steps the current GE after the write, or after the send on an `.END`. p.hi 02's per-GE
  loop (SGI's `cp_init_ge`) and the image/copy headers use
  it.
- A packet goes out with the mask of the slots written; the GE's packet buffer keeps the other
  slots (see [re-ge.md](re-ge.md)).
- `cp.u` numbers the GEs (an image or copy header writes 0..n-1 to slot 0 with `.NEXT`) only for
  6, 8 or 12 of them, so images and copies need one of those counts; `ge.u` then gives GE k rows
  k, k + n, ... This is why the emulator never runs fewer than a board has.
- **Where the CP keeps the number:** p.hi 01 brings it, less one, into [1][10], and two one-bit
  registers say 12 GEs ([0][08]) or 6 ([0][07]) (CONFIRMED, `fcg_cp.u`'s handler at 0x240b). With
  neither set its loops go round 8 (INFERRED from the replays below). The light context keeps the
  flags, in the word 26 from its end: 8 or 0x18 with 8 GEs, 9 or 0x19 with 12. So changing the
  board's register, p.hi 01 and p.hi 02 in a recording made with 8 GEs doesn't make it one of 12: at
  the first context brought back the CP deals to 8 again, the output bus falls out of step, and the
  GEs end in a halt. With that word changed too, such recordings replay to their end (2026-12-23).
- **Deal order (GUESS, ge.u needs it):** the GEs' output is merged in the order the packets were
  dealt. With each GE run as soon as it is sent a packet, a packet to all GEs goes to them
  starting with the oldest GE dealt to since the last such packet: first = cur - min(dealt, n)
  mod n ([cp.c](../tools/re/repipe/cp.c), [cp.asm:2598](../gfx/cp.asm#L2598)). The reason:
  `ge.u`'s image row handler reads the next command before it writes the row, so each GE
  finishes its row when the closing broadcast arrives, and the broadcast's own output, from the
  next GE in line, restores the raster state. The GEs' output takes turns on the
  output bus, each GE's `GEF_ENDPKT` giving it to the next GE
  ([re-gef.md](re-gef.md#the-output-bus-in-the-models)), which keeps that order.
- **The hold** (the emulator's own, and only with the output bus turned off: `getest`'s
  `GETEST_NOBUS`, `repipe --nobus`). With n or more dealt, the next GE in line *is* that oldest GE,
  with a chunk to finish as well as the broadcast's output. `ge.u`'s row loop reads the next
  command, writes the chunk, stores `GEF_ENDPKT` (0x20183a0:
  [re-gef.md](re-gef.md#outctl-and-the-output-bus)), then dispatches what it read, so on the
  hardware the GE waits there for the bus to come round (INFERRED), as the output bus now has it:
  the broadcast's output waits in the GE's queue until the other GEs' chunks have gone out. Without
  the bus, run in one go, that GE writes the end of a small host read (the flag, then `G_ODMA_SWAP`)
  ahead of the other seven GEs' chunks, and those go to the swapped ODMA set with a count of 0: the
  last 7 chunks of the read are lost, which X then restores as black lines where a menu had been. So
  that GE first gets a packet of no slots with the command 0x30 (SGI's `GE_END_ACTIVATE`, an
  INFERRED name), whose handler in `ge.u` is an empty function (`sub_FFE98458`): it finishes the
  chunk and waits, and takes the broadcast last ([cp.c](../tools/re/repipe/cp.c) `end_packet`,
  [cp.asm](../gfx/cp.asm) `h_end`). The CP has no such thing; the order it produces is the point.
  Large reads don't need it, since they end with a separate broadcast (0x54, `GE_FINISH_PICKFEED`).
  The hold misleads one loop: `ge.u`'s texture load (`GE_TEXELDATA`, 0x218, `sub_FFE7C800`) takes
  any next command but 0x218 as the load's end and runs `GE_ENDTEXELDATA`'s handler (0x21c,
  `sub_FFEE2770`) itself, so with the 0x30 first that handler runs twice, one ENDPKT too many.
- The CP's `WR.I.ALL [00], 0` then `WR.I [00], 1` pattern makes one GE emit shared raster state
  (Ty's notes, 2026-10-30).

## Streams

GUESS, fitted to `cp.u`'s image writes (u.hi 8b, SGI's `cp_lrectwrite_p`) and copies (u.hi 89 / 83,
`cp_rectcopy_p` / `cp_do_read`; INFERRED names) against `ge.u` ([cp.c](../tools/re/repipe/cp.c)).

A **stream write** is `WR.D [s], OUT, POP` without `.ALL`, with bits 17:11 = 0x75 (raw format
111, bit 14 clear, 13 set, 12 clear, 11 set). It fills the current GE's next 64-bit entry, slots
s + 2k and s + 2k + 1 (k = entries so far in that packet). `.NEXT` on it sends the packet with
the default command (set by `WR.I.26 [02]`; 0x2a4 in X's handlers, SGI's `GE_PIXELS`, an
INFERRED name) and steps; `cp.u`'s loops put
`.NEXT` on every 16th entry, so the stream goes out in chunks of 16, chunk c to GE c mod n. `ge.u`
starts GE k at position 16 k and skips the other GEs' chunks.

**Readback** (bit 9): the entry is the next raster readback word. The raster queues rectangles
(`cp_readback` / `readback()`), which are read row by row, downwards when y0 > y1 (GUESS: the X
server's 0x4194 = 0xD reads, [re-raster.md](re-raster.md#the-readback-path)). y is signed, the
25-bit field the GEs write: a window's rows below the screen are negative, and newtoy's reads start
at -1 (re-raster.md "Read directions"). A row ends with the uop that takes its last pixel: the CP
goes to PBEND, which stays set (u.hi 83 counts the rows), after that uop, dropping a delay slot's
branch (INFERRED 2026-11-15 from the texture copy below, whose loop ends each 32 words with a send
PBEND would repeat; X's copies come out the same either way, since their 16th entry's `.NEXT` sends
and PBEND always sends one more). A readback word is a reference to the pixel, not its value: low
word `0xfff << 4 | y << 20`, high word `x << 4 | 0xffe
<< 20`, so the GEF's Load Data conversion (code 0x01, `C12p4RGBA`) gives fields 0xfff, y, x, 0xffe.
The GE passes copy data through and the raster resolves the pixel from field 2's x: the X server's
popup-plane copies pass through a GE stage that clears field 0. Field 0 is all ones so that what a
read's GE stage keeps of it shows: OpenGL's colour-index read cuts it to the index clamp, and the
packer cuts the pixel's index the same way (`pk_ref`, [re-gef.md](re-gef.md)). The real word's
format is not known. A depth or stencil read's entries are the pixels' values, where ge.u's stages
take them: D[31:20] << 52 | D[19:8] << 36 | D[7:0] << 24 for a depth D, S << 40 for a stencil S
(`rb_take` asks gfx/raster.asm `raster_read_entry`; the reference model's are 0:
[re-raster.md](re-raster.md#depth-and-stencil-reads)).

The raster reads whole 10-pixel leaps: the rectangle is aligned out, 640..669 for a copy from
647. The GE's u.hi 83 gives (leaps - 1, x mod 10), which the handler puts in registers 0x22 /
0x24, and u.hi 86-89 end with width - 1, which goes in 0x25 (u.hi 89's words are width, height,
source x and y, destination x and y, height - 1, width - 1). A row starts [0x24] pixels into its
first leap and is [0x25] + 1 pixels long. With x0 > x1 it goes leftwards, from that leap's left
end + [0x24] down ([re-raster.md](re-raster.md#the-readback-path), read directions). INFERRED
2026-11-05: no loop in `cp.u` reads any of the three registers (only the context save does), so they
would program the read-back hardware. Checked on `build/re/td_drag.mpgtrace` (no longer kept),
windows dragged in every direction, against each u.hi 89: all 6,028,565 references of its 132 copies
name the right source pixel, and every row has the right length.

The length matters because of the chunks. A row ends in one more send (`WR.I.NEXT.END` at PBEND), so
a row of n entries is floor(n / 16) + 1 chunks, and `ge.u` starts the next row after floor(width /
16) + 1 of them (measured on every copy of `build/re/td_rep.mpgtrace`, no longer kept: width 8
takes 1, 16 takes 2, 32 takes 3, 64 takes 5, 512 takes 33, 767 takes 48). What triggers a
readback is in [re-raster.md](re-raster.md) (passthrough 0x4194 with bit 3 and 0x4196 = 1).

**The unpacker** (no bit 9): the entry is the unpacker's next pixel. Both implementations
(`unpack` in cp.c, `h_stream` in `gfx/cp.asm`) follow these rules, INFERRED 2026-12-03 from
libGLcore's format and type tables (the order word) and X's words (the rows):

- **The bits.** The POPped words (through the swap modes with bit 8) are one stream, cut MSB first
  into pixels of [3][05] (0x65) bits (0 = 8). A pixel can be up to 64 bits and can span two
  words (glDrawPixels' unsigned shorts); a larger size is taken as 64 and logged once. A command's
  first pixel starts [3][00] (0x60) bits 20:16 into the stream. Each row of [3][09] + 1 pixels is
  followed by [3][17] (0x77) bits of pad: u.hi 8B's word 15 (from GL_UNPACK_ALIGNMENT and
  ROW_LENGTH), and X's. X's rows are whole words and its pad includes the skip, so each X row
  starts that far into its first word. Toolchest's 18 x 16 icon is 80 words of 20-byte rows, and
  every u.hi 8B in the corpus, gt3, qt3 and rec8 fits this rule exactly. cp.u sets 0x60, 0x61,
  0x65 and 0x77 in every handler that streams pixels (in 5.3 and 6.2): u.hi 7E and 7F set 0x60
  = 0x77 = 0, and u.hi 8B and 8D take them from the FIFO. Nothing in cp.u reads 0x77. X's
  `venDrawImage` sends [3][07] as the command's data words and [3][08] + 1 as its rows.
- **The rows.** At a row's end, while rows are left and the next pixel lies in the current word,
  the stream goes on in that word (GL's rows of 3-byte pixels). Otherwise the next FIFO entry must
  be data. The end of a row jumps to PBCONTINUE, whose code sends the row's packet
  (`WR.I.NEXT.END [01]`) and steps, unless the next FIFO entry is a command (then the PBEND rule
  below). The last row's end goes to PBEND, which clears, with no command needed ("The image's
  end" below). In a stream that isn't armed (p.hi 29, the diagnostics') the rest of the last row's
  word is dropped and the stream starts again as a new command's.
  With PBCONTINUE never set (0), a row end doesn't jump and the stream goes on (GUESS,
  2026-10-31: the diagnostics' GEF_ODMA "PB Pixel Regs" test's p.hi 29 writes with stream uops
  in a handler that sets no PBCONTINUE; jumping to 0 crashed the model and ran garbage in the
  emulator). A uop first checks that every word its pixel needs is data in the FIFO, so a retried
  uop finds the stream as it left it. A stream entry that would go past slot 30 of the packet is
  dropped and not counted, in both implementations. A user command's dispatch resets the
  unpacker.
- **The slots.** The order word [3][01] (0x61: u.hi 8B's word 10) turns the pixel into the
  entry's four 16-bit slots S0-S3 (the low word is S1:S0, the high word S3:S2): R, G, B and A, or
  an index in S0. Slot j takes the pixel's bits from 4 x (nibble 4 + j) bits after its first
  bit, the pixel as it is in memory, and the code in nibble j converts them:

  | Code | The slot |
  |---|---|
  | 6 | a byte b: b << 8 |
  | 0 | 16 bits as they are |
  | 1 | 8 bits v: v << 4 (an index) |
  | 2 | 1 bit v: v << 4 (a bitmap's index; GUESS). More likely four bits (INFERRED, below) |
  | 3 | none: 0 |
  | 4 | one: 0xFFFF (GUESS: all ones, 4095 in the GEs' 12 bits) |

  Any other code (5, 7 and up) is taken as 3 and logged once. Read so, every entry of
  libGLcore's tables (5.3's at 0xDB10500, 6.2's IP17REC at file offset 0x3A2D4; all of them:
  [re/hle-opengl.md](re/hle-opengl.md#gldrawpixels-and-glpixelzoom-uhi-8b-8a-84)) is its format
  as GL defines it, so ge.u needn't know the format to take S0-S3 as R, G, B and A:

  | Order word | Sent for | The slots |
  |---|---|---|
  | 0x02466666 | X's and IRIS GL's ABGR words, GL_ABGR_EXT bytes | R, G, B, A = the pixel's bytes 3, 2, 1, 0 (bits 7:0 .. 31:24), each b << 8 (as snoop's zoom showed, 2026-11-02, and as the MPG's packer reads back) |
  | 0x64206666 | GL_RGBA bytes | R, G, B, A = bytes 0, 1, 2, 3 |
  | 0xC8400000, 0x048C0000 | GL_RGBA, GL_ABGR_EXT unsigned shorts | 64-bit pixels: R the first short, the last |
  | 0x40000000, 0x20006666 | GL_LUMINANCE_ALPHA unsigned shorts, 6.2's bytes | (L, L, L, A) |
  | 0x00004666, 0x00004000 | GL_LUMINANCE bytes, unsigned shorts | (L, L, L, 1) |
  | 0x64204666, 0x08404000 | 6.2's GL_RGB bytes (24 bits), unsigned shorts (48) | (R, G, B, 1) |
  | 0x4336, 0x4363, 0x4633, 0x6333 | 6.2's GL_RED, GL_GREEN, GL_BLUE, GL_ALPHA bytes | (R, 0, 0, 1), (0, G, 0, 1), (0, 0, B, 1), (0, 0, 0, A) |
  | 0x3332, 0x3331, 0x13330, 0x53330; libgl's 0x3330, 0x33330, 0xD3330 | indexes of 1, 8, 16 and 32 bits; of 12, 24 and 64 | the index's low 12 bits << 4 in S0, nothing in S1-S3 |

  libgl's words for IRIS GL's formats, types and sizes are in [re/hle-irisgl.md "u.hi
  8B"](re/hle-irisgl.md#uhi-8b-lrectwrite).

  INFERRED (2026-12-03) from the tables: nibbles 4-7 give each component's offset in memory
  order (GL_RGBA bytes: R at nibble 0, G at 2, B at 4, A at 6, so 0x6420....); the one-component
  entries move code 6 through slots 0, 1 and 2 for RED, GREEN and BLUE, with 3 in the others and
  4 in slot 3; and 6.2's changes put right what this reading makes wrong in 5.3: 5.3's
  GL_LUMINANCE_ALPHA bytes, 0x02226666, come out (A, A, A, L), 6.2's 0x20006666 (L, L, L, A), and
  5.3's GL_RGB 0x04203666 has code 3 (alpha 0) in slot 3 where 6.2's 0x64204666 has 4. ge.u takes
  the slots as R, G, B and A whatever GE_PIXMODE's format: given drawushort's GL_LUMINANCE_ALPHA
  as (L, A, A, A) by the reading before this one, it drew (L, A, A). That reading (until later
  on 2026-12-03) took slot k from bit 4 x (nibble 7 - k) up, counted from the pixel's bit 0, by
  the code in nibble 3 - k, with 3 as 12 bits << 4: the same slots for the formats whose
  components fill the pixel, so no approved screen moved, but not for GL_LUMINANCE_ALPHA,
  GL_LUMINANCE, GL_RGB or the one-component formats, and an index was p << 4 in every slot.
  0x159D0000 and its like (5.3's libGLcore has them for signed shorts) have offsets 4 bits past the
  unsigned shorts'. They are libgl's order words for PM_SHORT_12 and PM_UNSIGNED_SHORT_12, so each
  slot takes its short's low 12 bits, then 4 bits of the next one that the GEs' 12 bits leave out
  (INFERRED 2026-12-15 from libgl's table; venice JIT draws them so: [re/hle-irisgl.md "u.hi
  8B"](re/hle-irisgl.md#uhi-8b-lrectwrite)).
- **Four bits: codes 2 and 7** (INFERRED 2026-12-15 from libgl's tables; not carried out: no
  recording has a pixel that needs them). libgl sends 0x3332 for 4-bit colour indexes as well as
  1-bit ones, and 0x3337 for 4-bit pixels in an RGB window. For 12-bit ones there it sends 0x13376,
  where IRIS GL has eight bits of red and four of green. Its float path's order word for a 12-bit
  component in a short is 0x123321: byte 0 the short's low 8 bits (code 1), byte 1 the 4 above them
  (code 2). So 2 is a nibble v as v << 4 in a slot and as v in a byte, and 7 is a nibble scaled as a
  colour, v << 12.
- **Three and four 32-bit components** (OPEN). Their order words (libgl's 0x028A1111 and others,
  for bits 0x4040, 0x4020 or 0x2040) aren't a slot rule's. cp.u's u.hi 8B with word 5 = 1 takes the
  pixel by plain `WR.D POP.SW`s (0x4BF4, and 0x4C21 with each pair of slots exchanged), so as
  [fields](#the-float-paths-fields): field 0 has [3][05]'s low byte of bits and [3][01]'s order
  word, field 1 the next byte and [3][02]. Read so, a field's value is two components' top 16 bits
  (INFERRED). But [3][00] bits 31:28 name one field a pixel, so both implementations draw each field
  as a pixel.
- **GL_UNPACK_SWAP_BYTES** (2026-12-03). u.hi F6 sends 0x201 (SWEN 1, SWSEL 2), which SGI's ide
  gives as a reversal of each word's four bytes ([POP.SW](#class-11-wrd-write-a-data-word):
  0x12345678 comes out 0x78563412; CONFIRMED). libGLcore's `sub_DB31F94` sends it whatever the type
  (CONFIRMED from its code), and gt3's swapped GL_RGBA unsigned shorts keep the order word
  (0xC8400000). So on the hardware (INFERRED) 32-bit components come out as GL defines them, but
  unsigned shorts each with its neighbour's value (drawushort's swapped image (3760, 0, 3089) where
  GL has (0, 3760, 3424): R and G exchanged, B showing the alpha) and bytes a word's the other way
  round (GL_RGBA as (A, B, G, R)). venice JIT draws this, and venice HLE, for u.hi 8B and the float
  path alike.
- **Checked** (2026-12-03, the slots and the swap): the cut after drawushort's GL_LUMINANCE_ALPHA
  image draws GL's (L, L, L, A), 0/4095 off. The probe dp2 adds, in GLQuake's 6.2 state,
  GL_LUMINANCE_ALPHA's and GL_RGB's bytes, GL_RGB's unsigned shorts, GL_LUMINANCE's bytes, GL_RED,
  GL_GREEN and GL_BLUE: each 0/4095 from GL's colours in venice JIT and HLE alike; and swapped
  GL_RGBA bytes and unsigned shorts as the swap above makes them. The float path under the swap
  (u.hi 8A: zoomed GL_RGBA bytes, unsigned shorts, unsigned ints and floats spliced into bt2's
  state) draws the same in both, pixel for pixel: bytes (A, B, G), shorts (G, R, A) each
  byte-swapped, ints and floats GL's. X's indexes have 0 in slots 1-3, which ge.u doesn't draw.
- **The image's end needs no command** (INFERRED; the model and venice JIT). The
  pixel buffer counts the rows, as it counts columns ([Pixel-buffer
  columns](#pixel-buffer-columns)): the last row's end goes on at PBEND, whose code sends the
  GE_PIXEND packets, at once. It takes [0][17] armed and PBCOUNT 3, which every handler of 5.3's,
  6.2's and the Onyx's cp.u that streams pixels sets, with [3][07]-[3][09].
  - The evidence is the Onyx's driver ([ip19.md](ip19.md) "The graphics adapter"; IRIX 6.5.22's
    `venice_idma`): after an image it sends p.hi 0A, which the GEs answer, and nothing more until
    the answer has come. If the end waited for a user command, p.hi 0A would reach GEs whose last
    chunk is unfinished, the answer would wait for the output bus for ever, and after a minute the
    kernel would reset the pipe ("IDMA timed out"); IRIX 5.3's image viewer (recording iv53b) would
    halt all 8 GEs in the same way. Both have been seen with such a rule.
  - Every one of the corpus's 27,000 images has exactly the words its rows need, [3][07] of them.
  - With rows left, a row's end still waits for the next FIFO entry, to see whether it is a command.
  - Data words past the image's last pixel: nothing in the corpus sends any.

### Frame buffer to texture memory (u.hi 60 / 83)

Found 2026-11-15 from SGI's shad ("Fast Shadows", IRIX 6.2's demos; IRIS GL's `texdef2d` with
`TX_FRAMEBUFFER_SRC`, after `readsource(SRC_ZBUFFER)`), in IRIX 6.2's `cp.u` and its master's 1998
`ge.u` ([ip17.md](ip17.md) Open). No earlier trace had it. What the GEs then write, and how the
texels are made, is [re-raster.md](re-raster.md) "Frame buffer to texture memory".

SGI's names (INFERRED: the microcode report's Appendices A and B): u.hi 60 is
`cp_framebuffertextureload`, u.hi FF `cp_feed_cp_from_gef`, u.hi 83 `cp_do_read`; GE 0x220 is
`GE_FRAMEBUFFER_TEXLOAD` (its 6.2 + 2739 routine, 0xFFECC7E0, is the handler below; 6.5.22's is
0xFFECD7C0), 0x58 `GE_FEED_CP_FROM_GEF`, 0x2C4 `GE_PIXELS_BROADCAST` and 0x2C8
`GE_PIXEND_BROADCAST`.

1. **u.hi 60** (26 words): 20 raw words to every GE's packet (slots 0f, 1c, 01-04, 06, 07, 0d, 0e,
   08-0c, 1b, 1a, 11, 15, 10), then `[0][03] = 1`, CTR1 = the components (1-4), CTR0, `[0][02]`,
   `[0][05]`, `[0][01] = [0][04] = 1`, CTR0 again (rows - 1, 8 bits) and `[1][05]` (0x25: the row
   length - 1). It numbers the GEs in slot 0 with `.NEXT` (0-5, 0-7 or 0-11: the branches on
   `[0][07]` / `[0][08]` have delay slots) and broadcasts `GE_FRAMEBUFFER_TEXLOAD`. The words
   (INFERRED 2026-12-06 by injecting u.hi 60 into shadow62's state, every read-back field a
   chosen value, and reading what ge.u wrote: [re-raster.md](re-raster.md#colour-copies)):

   | Word | Goes to | Meaning | shad |
   |---|---|---|---|
   | 0 | slot 0x0F | 0 for a copy (ge.u's handler copies nothing otherwise) | 0 |
   | 1 | 0x1C | 1: the read's bank and the colours' first word are words 15 and 16, not the context's (CONFIRMED from 6.5.22's code, `sub_FFECD7C0`; 0 in every copy seen) | 0 |
   | 2, 3 | 0x01, 0x02 | the texture's bank << 20 and offset in 2-word units: 0x3010 = 0x600000 \| both | 0, 0; 0x100000, 0; 0, 0x10000 (its three) |
   | 4, 5 | 0x03, 0x04 | not known (not tried) | 0, 3 |
   | 6, 7 | 0x06, 0x07 | the texture's W and H | 512, 512 |
   | 8, 9 | 0x0D, 0x0E | the source's x and y in the window (its lower left) | 0, 0 |
   | 10 | 0x08 | the texel kind in the low byte (`venice.h` `DST_TEXEL_*`, as u.hi 5F's word 9: `I_16` 1 to `RGBA_12` 9); 6.5.22's glCopyTexImage2D sends 0x1407, kind 7, with the bits above as in its loads (CONFIRMED 2027-01-01 from a recording; what they mean isn't known) | 1 |
   | 11-14 | 0x09-0x0C | s0, t0, s1 and t1, the texels asked for | 0, 0, 511, 511 |
   | 15, 16 | 0x1B, 0x1A | with word 1 set, the read's bank and the colours' first word (0x8005's bits 17:12); else nothing ge.u wrote changed with them. 6.5.22's kernel sends 0 and 4 | 0, 0 |
   | 17, 18 | 0x11, 0x15 | a scale and a bias: 1.0 and 0 in every copy seen (another scale scales every component: not modelled) | 1.0, 0 |
   | 19 | 0x10 | the components (1-4) | 1 |
   | 20 | CTR1 | the components again | 1 |
   | 21 | CTR0 | not known: nothing ge.u wrote changed with it | 2 |
   | 22 | `[0][02]` | not tried; the flip, by [u.hi 5F's](#opengls-texture-load-uhi-5f) (GUESS) | 0 |
   | 23 | `[0][05]` | 1 for `I_16`: the 16-bit field (below) | 1 |
   | 24, 25 | CTR0, `[1][05]` | t1 - t0 and s1 - s0: the rows and the row length, less 1 | 511, 511 |

2. On 0x220, `ge.u`'s handler (0xFFECC7E0) on the current GE (number 0) writes the read
   (0x4190-0x4193 through GEF conversions 0x16 / 0x15, `FX9p1p3` / `F13p12`, then 0x4196 = 1,
   0x4194 = 0xC: shad's was x 30..549, y 480..991) and the texture's destination (0x3010, 0x7200,
   0x1001 / 0x100C), pops the next packet itself, **u.hi ff**'s 0x58, and feeds the CP u.hi 83
   (MPG-side 0x11 / 0x12, `G_FEED_CP` / `G_FEED_CP_END`: width in leaps - 1, x mod 10, x in leaps
   over the RM count, 0, then (rows - 1) >> 8; the third word INFERRED 2026-12-09 from 6.2 ge.u's
   `sub_FFEDD180` and `sub_FFEBE140`: what the CP does with it is OPEN, and the models make the
   read's pixels from the raster's read registers). Every GE then loops over its rows
   (0xFFFFDE30 against the limit at 0xFFFFDE38), running two threaded programs it built per row.
3. **u.hi 83** with `[0][03]` set takes its fifth word in a delay slot anyway, then with `[0][01]`
   set branches on CTR1 (0x40FB): 1 component goes to 0x4E23 (`[0][05]` set) or 0x4DEA, 2 to
   0x4E5C, 3 to 0x4E95, 4 to 0x4ED1. Each is a counted stream (`MOV PBCOUNT, 2`, PBEND per
   loop) of `WR.D.ALL [n], OUT, POP` or `PEEK` with bit 9 into 32 slots, then
   `WR.I.ALL.END [01], 0x2C4`; PBEND sends the row's last packet, CTR0 / CTR1 count the rows
   (`[0][18] = 1` before each), and 0x2C8 goes to every GE at the end.
4. A pixel is one 64-bit readback entry with four fields, the conversion's selector naming one
   (bit 1 the entry's second word): 4 components PEEK selectors 0, 1, 2 and POP 3; 2 components
   PEEK 0 and POP 3; 1 component POP 0 (u12n), or POP selector 3 as a normalised u16 when
   `[0][05]` is set (shad: the depth, its `loadbanks` naming the Z buffer as the read source).
   GUESS: the four loops are all the evidence ([cp.c](../tools/re/repipe/cp.c) `rbword`).
5. `ge.u` takes 16 packets for a row of 512, which is how the row end above was found.
6. The pixels are references, as everywhere on this path: the entry is (0xFFF << 4 | y << 20, x << 4
   | 0xFFE << 20), its 12-bit fields 0xFFF, y, x, 0xFFE. Here
   (`rbword`, `h_rbword`) the second word's high half, field 3, also carries x[3:0] in its low 4
   bits: the 16-bit path takes that half whole, and ge.u packs it into the texel unchanged (every
   one of the 65,536 values, fed through the model), so each texel says which column it came from.
   The raster stage needs that: the read it sees is whole 10-pixel leaps, and the copy starts
   [0x24] pixels in. The 12-bit fields a colour copy's loops take carry it too:
   fields 0 and 2 x[3:0] x 0x111 and the 12-bit field 3 0xE00 + x[3:0] x 0x11, which every kind
   ge.u packs keeps in each slice's low 4 bits. The streams' entries (X's copies, host reads) are
   as before (a depth or stencil host read's are values:
   [re-raster.md](re-raster.md#depth-and-stencil-reads)).

The texels the GEs write are stand-ins made from the references. The raster stage makes the real
ones from the frame buffer: a depth copy's, a colour copy's, from
what GE 0 tells it at the 0x220 (the kind, the size and s0 .. t1) and ge.u's rule for where each
pixel goes ([re-raster.md](re-raster.md#colour-copies)).

**Skipped** (2026-11-26; opt-in, `-J`). With IRIX 6.2's cp.u and `-J`, the depth copy's loop
(0x4E23, one component and `[0][05]`) doesn't run. `h_tcopy` takes the read off the queue as the
loop would have, leaves the registers and packets as its last send did, and goes on to the 0x2C8.
The GEs skip their rows to match, and the raster stage makes the download in one pass. Details and
checks are in [irix-fixes.md](irix-fixes.md#depth-copies-into-texture-memory).

## Pixel-buffer columns

GUESS, fitted to X's text (u.lo E1, SGI's `cp_x_imagetext`) against `ge.u`'s strip handler
0x398 (`GE_X_DRAWTEXT`), which reads slot 0 as the strip's column, counting down to 0, and to
OpenGL's texture load (u.hi 5F, below) against `ge.u`'s `GE_NOCOPY_TEXLOAD` (INFERRED names;
[cp.c](../tools/re/repipe/cp.c), [cp.asm](../gfx/cp.asm) `h_pbpop`, `c_colend`):

- `MOV [0][17], 1` arms the pixel buffer: [3][08] (0x68) + 1 columns, a column of [3][09] (0x69) + 1
  pixels.
- Only with PBCOUNT = 3: the handlers that set PBCOUNT to 3 also set PBCONTINUE; those that set
  2 (u.hi 5E's textport pixels, u.lo AF ...) end only at PBEND (GUESS: 2 = one run).
- Each plain `WR.D POP.SW` (not a stream write) takes one **field** of a pixel, the float path:
  [3][00] bits 31:28 + 1 fields a pixel, each read from the FIFO's data words as one stream of
  bits and made a 32-bit value by its order word ([The float path's
  fields](#the-float-paths-fields)). A field of 0 bits takes no bits (INFERRED 2026-12-04: GL_RGB
  floats come with [3][05] = 0x00202020 and four fields, and libGLcore sends three words a pixel,
  u.hi 8A's word 15 (gt3's drawfloat: 0x300 words for 16 x 16)).
- **The uop that takes a column's last field** goes on at PBCONTINUE (whose code sends the column's
  packet and steps), and the rest of its word is dropped. After the **last column** (0x68 = 0) it
  goes on at PBEND instead, which clears, with no command needed, as a counted stream does. The
  pending branch is dropped, as at a readback row's end.
- A user command's dispatch disarms the columns.

X's text: u.hi C2 (`cp_x_text_init`) sets PBCOUNT 3, PBEND and PBCONTINUE and the float path to
one 32-bit field ([3][00] = 0, [3][05] = 0x20), so a field is a word. u.lo E1's header (height, y,
glyph width, rows, word columns, characters) is broadcast as GE 0x390 (`GE_X_IMAGETEXT`), then
[3][07] = all the words, [3][08] = columns - 1, [3][09] = rows - 1, and the bitmap goes out a column
of rows per packet 0x398, slot 0 its column. Every E1 / E2 in
wm1, td_sf and bt2 has exactly
(columns) x (rows) words, so ending at the last column sends the same packets as waiting for the
next command did.

### OpenGL's texture load (u.hi 5F)

Found 2026-11-28 from tex_cube on the 4D/480 (fully patched disk, patch 0918's ucode and libGL;
rec7), the first trace with u.hi 5F. SGI's names (IRIX 6.0's VENICE headers and the ucode report's
Appendices A and B, `build/re/ucode_versions/`, not in git; INFERRED): u.hi 5F is
`cp_nocopytextureload`, GE 0x224 `GE_NOCOPY_TEXLOAD`, 0x2C4 `GE_PIXELS_BROADCAST`, 0x2C8
`GE_PIXEND_BROADCAST`.

- **The header** (39 words): 24 raw words to every GE's packet (slots 0f, 1c, 01-04, 06, 07, 1d,
  08-0c, 11-19, 10: tex_cube's width, height, depth 1, x0 / y0 0, x1 = width - 1, y1 = height - 1,
  scales 1.0, biases 0, components 4), then CTR1 = the components, CTR0, `[0][01]`, `[0][02]` = the
  flip (below), the float path's seven registers ([3][00] = 0x3000ffff, [3][05] = 0x08080808,
  [3][06] = 0x08080808, [3][01]-[3][04] = 0x1111 for RGBA bytes; GLQuake's RGB texels [3][00] =
  0x2000ffff, [3][05] = 0x00100808, blue a 16-bit field over the blue byte and libGL's padding byte;
  its luminance bytes 0x0000ffff, 0x00000008; GLperf's luminance of GL_RGBA unsigned shorts
  0x0000ffff, 0x00000040, one 64-bit field: [The float path's fields](#the-float-paths-fields),
  [re/hle-opengl.md](re/hle-opengl.md#glteximage2d-from-patch-0918-uhi-5f); the kernel's
  `cp_pixmode_f[7]`, "pixmodes cached for CP2 unpacker registers, float path", in `venice.h`),
  [3][07] = the data words, [3][08] = rows - 1, [3][09] = width - 1, [3][0a] = the swap modes. The
  GEs are numbered and 0x224 broadcast.
- **The texels** (CTR0 = 2 here: the loop at 0x489C in 0918's cp.u): 32 `WR.D.ALL [n], OUT, POP.SW,
  u32n` a packet, sent as 0x2C4 (30 when CTR1 = 3), a row's last packet at the row's end
  (PBCONTINUE, `WR.I.ALL.END 0x2C4`), the last row's at PBEND, then 0x2C8 to every GE.
- **The flip** (`[0][02]` = 1, which libGLcore sets for `GL_ABGR_EXT` alone, 6.2's and 6.5.22's):
  loops of their own (from 0x48D6 in 6.5.22's cp.u) fill the packet's slots in the order 3, 2, 1, 0,
  7, 6, 5, 4 and so on, or 2, 1, 0, 5, 4, 3 when CTR1 = 3. So a texel of three or four components
  gets them turned round, and of one or two components texels change places too, x with x xor 3 or x
  xor 1. A row that ends within such a group leaves slots unwritten. CONFIRMED 2026-12-31 from the
  code of cp.u and of both libraries.
- **ge.u** (0x224's handler 0xFFED8900 in 0918's ge.u) runs the rows itself, popping exactly rows x
  ceil(width x 4 / 32) 0x2C4 packets for RGBA, then the 0x2C8 at 0xFFED8E14 (CONFIRMED: the
  model's ge.u on tex_cube's 2 x 2, 4 x 4, 16 x 16 and 64 x 64 levels pops 2, 4, 32 and 512).
  So a packet carries 8 texels' components, which is what made fields of POP.SW necessary.
- **The kernel's IDMAs** (IRIX 5.3, 2026-12-12): libGLcore stores the header and the first data
  words, and the kernel DMAs the rest as p.hi FC {1}s, each its own word, 31 fillers and up to
  21,504 data words (CONFIRMED from texmem's 256 x 256 RGBA levels in r2b's trace:
  [re/hle-opengl.md](re/hle-opengl.md#glteximage2d-from-patch-0918-uhi-5f)). Each FC interrupts
  the texel loop at a POP, takes its own word and the fillers, and resumes the loop, which pops the
  IDMA'd words as texels ([A POP that meets a command](#a-pop-that-meets-a-command), a GUESS). With
  that rule venice JIT's ge.u writes texture 0's 65,536 words back to the host, each its texels
  (CONFIRMED by r2b's replay), and live texmem's 80 reads come back right (f2, 2026-12-12).

Without the fields and the column end at the uop, ge.u read on past a level's 0x2C8, every GE
halted and tex_cube waited for its `glGet` for ever (rec7, both pipes).

### The float path's fields

INFERRED 2026-12-04 from IRIX 6.2 libGLcore's float-path table and cp.u's conversions. The table
is at file offset 0x3A544 of the Crimson's libGLcore; for each format and type it gives [3][05],
[3][06] and [3][01]-[3][04], the words u.hi 8A sends after [3][00]. Both CPs read the fields this
way ([cp.c](../tools/re/repipe/cp.c) `pbfield`, [cp.asm](../gfx/cp.asm) `h_pbpop`), and so does
venice HLE's texture load (`nc_gval` in `gfx/hle.asm`). A plain `WR.D POP.SW` while the pixel
buffer is armed takes the pixel's next field, k = 0 up to [3][00] bits 31:28:

- **Its bits.** Field k reads [3][05] (0x65) byte k bits at the stream's place, then moves the
  place on by [3][06] (0x66) byte k bits, which can be fewer than it read.
  - The stream is the FIFO's data words after the swap modes, MSB first, continuous across words.
  - A field can be up to 64 bits and span words. A larger size is taken as 64 and logged once.
  - Every word a field needs is checked to be in the FIFO before any is taken, so a retried uop
    finds the stream as it left it.
- **Its value.** Byte j of the 32-bit value (bits 8j + 7:8j) comes by nibble j of the field's
  order word, [3][01 + k] (0x61-0x64). Other codes are taken as 3 and logged once; no entry of
  libGLcore's table has them, and libgl's 12-bit types have code 2 (four bits: ["The
  slots"](#streams)).

  | Code | Byte j |
  |---|---|
  | 1 | 8 of the field's bits, from 4 x nibble (4 + j) bits after its first. Bits past the field's width read as 0 (GUESS: no table entry reads there) |
  | 3 | 0 |
  | 4 | [3][00] bits 7:0 |
  | 5 | [3][00] bits 15:8 |

  The uop's conversion then makes the GEs' value. u.hi 8A chooses it by CTR0: 1 s8n, 5 s16n, 7
  s32n, 9 f32, the rest u32n. u32n's x / (2^32 - 1) gives an n-bit unsigned value, repeated over
  the word, as exactly x / (2^n - 1).

What the table sends; read so, each entry comes out as GL defines it:

| Source | Bits read / moved | Order word | The value |
|---|---|---|---|
| Unsigned bytes | 8 / 8 | 0x1111 | the byte four times: u32n gives b / 255 |
| Unsigned shorts | 16 / 16 | 0x02021111 | the short twice: s / 65535 |
| 32-bit ints and floats | 32 / 32 | 0x02461111 | the word as it is |
| Signed bytes, shorts | 8 / 8, 16 / 16 | 0x3331, 0x00023311 | the value in the low bits, for cp.u's s8n and s16n |
| A missing alpha | 0 / 0 | 0x5555, 0x3335, 0x3354, 0x5444, 0x5433 by type | from [3][00]'s low half, 0xFFFF for the unsigned types (0xFFFFFFFF, one) and 0x3F80 for floats (1.0f) in gt3's and gt4's headers. The signed types' 0x7F, 0x7FFF and 0x7FFFFFFF would need 0x7FFF there (not seen) |
| GL_LUMINANCE | [3][06] = 0x00080000 | | R and G don't move the place, so R, G and B read the same byte: (L, L, L, 1) |

**Merged fields.** Where libGLcore's internal format has fewer components than the source pixel,
a field is widened over source components the format drops: in these two the last, over the rest
of the pixel; for two components of `GL_RGBA` the first, over R, G and B ([The texture load's
table](#the-texture-loads-table)):
- **GLQuake's RGB textures of RGBA bytes** (u.hi 5F, [3][00] = 0x2000ffff): [3][05] = [3][06] =
  0x00100808. Blue is a 16-bit field over the blue byte and libGL's padding byte (0xFF). Its order
  word 0x1111 takes the field's first byte four times: B exactly.
- **GLperf's luminance textures of GL_RGBA unsigned shorts** (gt4's tex: [3][00] = 0x0000ffff, u.hi
  5F word 9 = 0x1402, I_12A_4): [3][05] = [3][06] = 0x40, one 64-bit field over the whole pixel. Its
  order word 0x02021111 takes the field's first short twice: R.

**Checked** offline (2026-12-04):
- gt4's load spliced into GLQuake's state (qt3): the reference model takes all 8,231 words and goes
  on, and the GEs take the load's packets and its 0x2C8 and run on. venice JIT's GE output equals
  the model's, byte for byte.
- Probe tl1 ([re-tests.md](re-tests.md#injected-probes)) draws four 8 x 8 loads in gt3's state:
  GLperf's 64-bit field, GLQuake's merged blue, GL_RGBA unsigned shorts, and GL_RGBA bytes under the
  swap. Every texel both pipes draw is the rule's, and venice HLE draws venice JIT's frame pixel for
  pixel.
- gt3 drawfloat's GL_RGB floats carry alpha 1.0 in the CP's fourth field, which ge.u doesn't take
  for GL_RGB (its alpha is 1, GL's rule:
  [re/hle-opengl.md](re/hle-opengl.md#uhi-8a-the-float-path)).

#### The texture load's table

u.hi 5F's float-path words are `__venDefRegTexImage`'s (CONFIRMED from IRIX 6.2 libGLcore's code,
`build/old/sgiron/ida/glc17.dis`, and the table's bytes, 2026-12-12). It copies a table of 24-byte
entries, [3][05], [3][06] and [3][01]-[3][04], from 0x0DBE8850 (file offset 0x138850 of the
Crimson disk's `libGLcore_IP17REC.so`, 2,407,168 bytes) and sends the entry at 960 type + 96
format + 24 (n - 1) bytes:
- **type**: `GL_BYTE` 0, `GL_UNSIGNED_BYTE` 1, `GL_SHORT` 2, `GL_UNSIGNED_SHORT` 3, `GL_INT` and
  `GL_UNSIGNED_INT` 4, `GL_FLOAT` 5;
- **format**: `GL_RED` 0, `GL_GREEN` 1, `GL_BLUE` 2, `GL_ALPHA` 3, `GL_RGB` 4, `GL_RGBA` 5,
  `GL_LUMINANCE` 6, `GL_LUMINANCE_ALPHA` 7, `GL_COLOR_INDEX` 8, `GL_ABGR_EXT` 9;
- **n**: the internal format's count of components (`sub_DAF2B3C`'s:
  [re-raster.md](re-raster.md#texturing-on) "Alpha textures"), not its base format.

[3][00] is (n - 1) << 28 | the missing alpha: 0xFFFF for the unsigned types, 0x7FFF for the signed
ones, 0x3F80 for floats. Some of the entries for unsigned bytes:

| Source, n | [3][05] = [3][06] | Order words | The values |
|---|---|---|---|
| `GL_RGBA`, 1 | 0x20 | 0x1111 | one field over the pixel: R |
| `GL_RGBA`, 2 | 0x0818 | 0x1111, 0x1111 | R, over R, G and B; A |
| `GL_RGBA`, 3 | 0x00100808 | 0x1111 x 3 | R; G; B, over B and A (GLQuake's) |
| `GL_RGBA`, 4 | 0x08080808 | 0x1111 x 4 | R; G; B; A |
| `GL_ALPHA`, 1 | 0x08 | 0x3333 | 0 |
| `GL_ALPHA`, 2 | 0x0800 | 0x3333, 0x1111 | 0; A |
| `GL_LUMINANCE`, 1 | 0x08 | 0x1111 | L |
| `GL_LUMINANCE_ALPHA`, 1 | 0x10 | 0x1111 | L, over L and A |
| `GL_LUMINANCE_ALPHA`, 2 | 0x0808 | 0x1111, 0x1111 | L; A |
| `GL_ABGR_EXT`, 1 | 0x20 | 0x66661111 | one field over the pixel: R, its last byte |
| `GL_ABGR_EXT`, 2 | 0x1808 | 0x1111, 0x44441111 | A; R, over B, G and R |
| `GL_ABGR_EXT`, 3 | 0x00080810 | 0x22221111, 0x1111 x 2 | B, over A and B; G; R |
| `GL_ABGR_EXT`, 4 | 0x08080808 | 0x1111 x 4 | A; B; G; R |

`GL_ABGR_EXT`'s are in memory order; the CP's flip then puts R first
([above](#opengls-texture-load-uhi-5f)). SGI's demo Smoke & Mirrors loads its movie so, a picture a
frame.

Read with the fields above (INFERRED, as they are), these give GL's values for a luminance or
intensity texture of one component (R of `GL_RGBA`, L of `GL_LUMINANCE`), a luminance-alpha one of
two and RGB and RGBA ones of three and four. An alpha texture, one component too, gets the same R,
or 0 from `GL_ALPHA` bytes, where GL's rule takes A: the `ALPHA4`-`16` loads of
`build/old/sgiron/tp2.mpgtrace` and `tp4.mpgtrace` (IRIX 6.2 on the Crimson, 2026-12-12) are their
intensity loads word for word (CONFIRMED by trace).

### u.lo AF's two-word rows (glBitmap)

Seen in gt5 (GLperf's BitmapTest, 2026-12-04). u.lo AF is glBitmap's tile (up
to 32 x 28 pixels) taken through the swap modes; u.lo AE sends a tile's rows as they are. Both end
in the same GE command, `WR.I.NEXT.END [01], 0x3FC`, with the tile's width, height and two
offsets in slots 00-03 and its 28 rows in slots 04-1F.

cp.u's AF handler (0x2509 in IRIX 6.2's cp.u) works like this:
- It POPs the four header words, then [3][00], [3][0a], [3][07], [3][01], [3][08] and [3][09].
- It sets [3][05] = [3][06] = 0x20 and arms the pixel buffer with PBCOUNT 2.
- It takes the 28 rows with `WR.D [04]-[1f], OUT, POP.SW`, one POP.SW a row.
- u.lo B4, the polygon stipple, sets up the same way.

IRIX 6.2's libGLcore decides what to send in `__glvenim_ConfigBitmap` (0x0DB0F26C) and its tile
sender (0x0DB0F420), read with IDA. Let a be GL_UNPACK_SKIP_PIXELS's remainder past the whole
words of the row's alignment, at most 31 bits. The table that gives the word by alignment
(0x0DBEA260) wasn't read.
- **a = 0, MSB first:** u.lo AE.
- **a = 0, LSB first:** AF with [3][0a] = 0x111, which reverses the bits of each byte of each word
  (cswap: SWSEL 1 reverses the word, SWBYTE 1 swaps its bytes back). [3][07] = 0x1C: a word a row.
- **a != 0:** AF with [3][00] = a << 16 and [3][0a] = 0x200000, or 0x200111 LSB first.
  [3][07] = 0x38: each row goes as two words, either its first five bytes (bytes 0-3, then byte
  4 << 24) or its word and a 0 word. The padding rows are two 0 words.
- In every case [3][01] = 0x02461111, [3][08] = 0x1B and [3][09] = 0.

So the hardware must take a row's two words with one POP.SW. INFERRED: with [3][0a] bit 21 set, a
POP.SW takes two words after the swap modes and gives the 32 bits that start [3][00] bits 20:16
in, the unpacker's first-pixel offset ([Streams](#streams)). That is what GL asks of
GL_UNPACK_SKIP_PIXELS. Open: whether bit 21 or the offset does it, since libGLcore sets bit 21
exactly when the offset isn't 0.

Both CPs follow the rule ([cp.c](../tools/re/repipe/cp.c) `pbpair`, [cp.asm](../gfx/cp.asm)
`h_pbpop`'s `.pair`). With [3][0a] bit 21 set, a POP.SW in an armed pixel buffer takes two words,
each through the swap modes, shifts the pair (first word high) left by [3][00] bits 20:16, and
keeps the top 32 bits. venice HLE draws AF too (`hgl_bitmapaf`): each row's words through the swap
as `cswap` does, a pair shifted the same way, then the tile drawn as u.lo AE's (`bm_draw`).

**Checked** offline (2026-12-04):
- The reference model's replay of gt5 runs every command after the first AF in dispatch state 00,
  to the trace's last command, the u.hi E8 that was never answered live.
- venice JIT and the reference model give the same raster stream for all of gt5 (360,462,563
  records).
- Probe bm1 ([re-tests.md](re-tests.md#injected-probes)) draws three AF tiles in ogl's bitmap
  cell: MSB first with a = 16 (GLperf's form), LSB first a word a row, and LSB first with a = 5.
  venice JIT and venice HLE each draw GL's image exactly: 261 pixels, with none of the bits outside
  a tile's width drawn.

## Counted streams

u.hi 5e (SGI's `cp_textureload`), the texture download, sends its data as 32-word packets to the
GEs in turn. Its header sets 0x68 = the packets - 1 and 0x69 = the words - 1 of each, then PBCOUNT
2, and arms. The loop's only exit is PBEND, the closing `WR.I.ALL.END 0x21c` (`GE_ENDTEXELDATA`;
the chunks go as 0x218, `GE_TEXELDATA`: INFERRED names).

**When the count runs out, the CP goes to PBEND with no command needed** (GUESS for the mechanism,
2026-11-05; [cp.c](../tools/re/repipe/cp.c) and [cp.asm](../gfx/cp.asm) `h_pbchunk`). A packet is
counted at its first word, a `WR.D POP.SW` on slot 0 not to all GEs, in 0x68 itself, which a context
switch saves. Streams starting at another slot, or to all GEs, still end at the next user command.

The evidence: header + data is exactly (0x68 + 1) x 32 words in every download seen. And ge.u needs
the close. `sub_FFEE4EC0` counts this GE's share of the chunks, then its loop's last acknowledge
makes the next packet current, and it never looks at the command word. So whatever comes next is
taken as the close. That loop reads ahead, so the close also sends the chunks still held, and the
last one twice ([re-raster.md](re-raster.md#textures)).

Without it, a GL program switched out after its texture's last IDMA lost its DEACT message to the
GEs' loop, and the kernel killed every graphics process (`td_live4`, Ty).

## The context switch

From `cp.u`'s handlers, the kernel driver (`venice.a`: `venice_deact_pcx`, `venice_act_pcx`,
`venice_idma`) and the traces ([cp.c](../tools/re/repipe/cp.c)):

1. **Save (p.hi 15, SGI's `cp_deact_context`).** The CP sends the GE the packet slots, the three
   shadow stages (SH2 first), then FLAGSRC, CTR0/1, PBCOUNT, PBEND, PBCONTINUE, STATE, 0x1f, 0x53,
   0x54, 0x60-0x69, 0x6a, 0x6c, 0x6d, 0x1e, 0x25, 0x23, PC and RESTART, and closes with command
   0x14 (`GE_DEACT_CP_CONTEXT`). `ge.u` writes the light context to the host through ODMA
   (`light_out`): 0x319, then 156 words, and sets the kernel context's `idma_cnt` to 0x9d (157).
2. **Activation.** The kernel sends p.hi 1D (`cp_validateclip`), p.hi 16 (`cp_act_context`: the
   context), then `venice_idma`: p.hi FC with 31 fillers, p.hi FF (the `light_in` list), the
   config. The MPG feeds the 157 words to the FIFO as data. Then p.hi FD (`cp_soft_end_activate`:
   `cp_pc`, `cp_restart`) and the saved FIFO words, if any.
3. **Restore (p.hi 19, `cp_act_cp_context`).** Every GE's slots, the default command (`.26 [02]`),
   the packet's stream entries (into 0x2d, and from there by `.26 [08]` at the very end), the three
   shadow stages, and the registers the save sent, in the same order.

(The CP and GE commands' SGI names here are INFERRED: the microcode report's Appendices A and B.)

The kernel stores no p.hi 19 itself; the light context's first word is its tag. The p.hi FC
handler takes exactly its own word and the 31 fillers, so the IDMA'd words reach an idle CP.
**GUESS:** a data word at an idle CP is a command in-band, its low 10 bits the tag. In the
trace corpus the only data words an idle CP meets are these restores (697 in ep3, 8 in click2,
none in wm1 or survey9), every one starting 0x319.

The flags travel in FLAGSRC (no other saved register holds them, and FLAGS 7 already
pairs bit 7 with TEXTURING), hence the GUESS that 0x08-0x0f are FLAGSRC's bits.

Traces recorded before 2026-11-01 carry light contexts saved by the old CP (FLAGSRC 0), so
replaying them restores RGBMODE = 0.

**The restart flag (GUESS, 2026-11-02).** p.hi FD is `POP PC; POP RESTART` with no STOP,
followed by three NOPs and then p.hi 16's code. The model's reading of it:
- **RESTART is `cp_restart`.** It reads 3 while a handler is suspended: a privileged command
  that interrupts a handler at a POP sets PC to that POP and RESTART to 3, for that command
  alone. Every other dispatch sets RESTART to 0. The save (p.hi 15, the interrupting command)
  therefore sends 3 only for a context caught mid-handler.
- **A POP of RESTART ends the handler.** With 3 it resumes at PC, as `MOV RESTART, 3` does;
  otherwise the CP goes idle. This explains the missing STOP.
- **Evidence:** p.hi 16's GE packet (command 0x20, `GE_ACT_CONTEXT`) went out exactly as often as
  p.hi 16 was dispatched in the corpus, so FD never ran on through p.hi 16's code.
- **PC 0 does not resume.** Uop 0 is in the dispatch table, and traces recorded before this
  change carry FD(0, 3).

Traces recorded before this rule (2026-11-02) carry FDs saved by the old CP, with
restart 3, and replay accordingly.

### What a caught handler takes along

The privileged command that interrupts a handler may be the save, and then other contexts' commands
run before p.hi FD goes on with it. So everything the handler was in the middle of has to go through
what the save sends. The registers, PC and RESTART alone aren't enough: an image cut by a switch
would go on with its pixel unit disarmed and its packet's count lost, and could leave a GE waiting
for good. Both implementations carry over:

- **The packet in progress**, by way of its GE: its slots, the default command and its stream
  entries ([Destinations](#destinations-wri-and-wrd); CONFIRMED). For that the GE keeps the last two
  of each packet it takes (`gws_t.strm`, `gws_t.defc`, `ge_send`; `GEF_PBPIXCNT` and `GEF_PBDEFCMD`
  in [re-gef.md](re-gef.md)).
- **The pending branch**, when the POP is in the delay slot of a taken one: its target in PC's bits
  31:16. `fcg_cp.u` of 6.5.22 has 263 such POPs (counted 2026-12-23), so the hardware must keep it.
  GUESS: where.
- **The pixel unit's place**, in 0x53, 0x54, 0x6c and 0x6d, which nothing but the save and the
  restore touches. GUESS: which of them holds what; the layout is the emulator's own (`h_suspend`,
  `h_resume`; `suspend` and `resume` in [cp.c](../tools/re/repipe/cp.c)):

| Register | Bits | What |
|---|---|---|
| 0x53 | 15:0 / 31:16 | the column's fields left + 1, 0 unarmed / the image's rows unpacked |
| 0x54 | 15:0 / 31:16 | the row's pixels unpacked / [3][17], the rows' pad, which the save leaves out |
| 0x6c | 31:0 | the word being cut |
| 0x6d | 15:0 / 21:16 / 23:22 / 24 / 25 / 31 | bits to drop before the next pixel / bits left in the word / the next field / no pixel unpacked yet / the word is a field's / set: these four are filled in |

A trace recorded before 2026-12-23 has 0x6d's bit 31 clear and replays without them.

**Checked** 2026-12-23, without a window, through SGI's own microcode (`--jit`), four programs at
once (`omf`): R10000 Onyx, 8,000 histograms, whose image a switch cut 28 times: every sum right.
Images of eight kinds, each drawn twice with GL_XOR, 40 rounds x 132 images x 4 programs on 4 CPUs
and again on 8: 97 images cut, and every pixel of the replayed frame back to black. The two
implementations agree on them, as on the corpus.

## A POP that meets a command

What happens when a POP (or PEEK, or the unpacker, or a full column) finds a command entry
(tag != 0) at the FIFO head is a hypothesis, labelled GUESS in both implementations
([cp.c:94](../tools/re/repipe/cp.c#L94), [cp.asm:40](../gfx/cp.asm#L40); `cp_run` acts on it at
[cp.asm:3568](../gfx/cp.asm#L3568)). It is fitted to `cp.u`'s pixel writes (u.hi 5e: an endless
loop of 32-word packets) and the kernel's continuations of them (p.hi fc), which it reproduces to
the packet (the header's count, 0x444 + 1 = 1093 packets):

1. **A privileged command** (tag >= 0x200) interrupts the handler: PC (0x38) = the POP's uop,
   and the command dispatches. `MOV RESTART, 3` (two NOPs follow it everywhere) resumes the
   interrupted handler at that POP; a handler that STOPs drops it. `p.hi fc` with word 1 (then
   31 filler words) is how the kernel feeds an interrupted pixel stream more data.
2. **A user command** ends the loop: with PBEND set, the handler jumps there (it sends the closing
   packet: 0x21c, `GE_ENDTEXELDATA`, after the pixels) and PBEND clears (GUESS; `cp.u` sets it
   before every such loop). Without PBEND the handler is **abandoned** and the event logged ("POP
   met a command: handler abandoned (hypothesis)"). **A privileged command's handler** that meets
   one goes to PBEND only if it has set it itself, and is abandoned otherwise (GUESS, 2026-12-23).
   The kernel ends a new context's activation with p.hi FD and one word, so FD's second POP meets
   the context's first command, while PBEND may still be a glReadPixels' of the context before.
   Going there sent its closing packet, GE_PIXELS, to one GE alone, which halted ("ge: halted at
   FAB1EB44": the Crimson, IRIX 6.2, four programs reading pixels at once). With the rule that trace
   replays to its end, and 60, 200 and 60 rounds of picks, reads and histograms ran live.
3. **PBEND's lifetime:** a user command's dispatch unsets it, unless the handler that ran last
   set it (X's text sets PBEND in u.hi C2 for the u.lo E1 that follows; GUESS). A readback row's
   end keeps it for the handler's next rows; a privileged command interrupting a loop does not
   unset it. A stale PBEND sent a later handler back into the copy loop, which then waited for
   readback forever (the kernel's "vcstage change timed out"; README). A handler that went to its
   PBEND at a row's end has not left it for the next command, whose dispatch unsets it (GUESS,
   2026-12-07, from live run vl2 on IRIX 6.2: X's read, u.hi 87 and u.hi FF, had the GEs feed the
   copy loop u.hi 83, whose PBEND 0x4F24 is its row end; the kernel's cursor load, u.lo ED, came
   next with no command between them, kept 0x4F24, and jumped there when u.lo EE met its loop's
   POP, to wait for readback for ever, in both implementations. Where two commands came between,
   an earlier copy's two u.hi 7C, the second's dispatch had unset it). Probe cr1 sends that order
   in IRIX 5.3's state, wm1's: under the old rule venice JIT drew nothing after it
   ([re-tests.md](re-tests.md), "Injected probes").
4. **A privileged command's dispatch** forgets which handler ran last (2026-11-02): after a context
   switch it is not known, so the next user command unsets PBEND even if the handler before the
   switch had set it. Evidence: snoop's live run 12 ([re/demos.md](re/demos.md) issue 8), where X's
   cursor load (`u.lo ED`) came first after X's context restore, kept the PBEND restored with X's
   context, jumped there when X's next command met its POP, and waited for stream data for ever,
   until the kernel's "lightweight deactivation timed out" reset the pipe. A user handler that a
   privileged command suspends and resumes isn't dispatched again, so it keeps its PBEND.

The textport ping handler (p.hi 08) has no STOP and runs on into the setup handler's code as
decoded; under this hypothesis it ends by abandonment when the next command arrives, which
happens once after the ping (Ty's notes).

## The emulator: translation

[gfx/cp.asm](../gfx/cp.asm) is a copy-and-patch JIT like [gfx/i860jit.asm](../gfx/i860jit.asm)
(see [re-ge.md](re-ge.md)).

**Interface** ([gfx.inc:917](../gfx/gfx.inc#L917)), Win64 ABI, all called from
[gfx/pipe.asm](../gfx/pipe.asm) on the pipe's thread (the pipe thread by default, else the CPUs'
thread: [re-mpg.md](re-mpg.md) "Exports and contracts"):

| Function | Contract |
|---|---|
| `cp_init(cp_t*, ge_t **ges, u32 n)` | Zero the CP, take the GE pointers; get (once) the 4 MiB RWX code arena (`MEM_GET`: [system.md](system.md#310-memory-sysmemasm)) |
| `cp_reset(cp_t*)` | MPG RESET: zero everything before `nge` (registers, the FIFO's head and tail, packets, latch), keep `loaded`, a pending `flush` (microcode loaded just before a RESET is still translated afresh), `seen`, the RAM, the GEs and the translations (the diagnostics load `cpdiags.u`, reset, then use it) |
| `cp_load(cp_t*, word addr, u32 *words, n)` | Write ucode RAM, set `loaded`, and drop every translation at the next `cp_run` |
| `cp_fifo(cp_t*, tag, data)` | Append one FIFO entry (dropped silently when 65536 are queued) |
| `cp_run(cp_t*)` | Dispatch and run until a handler needs data or the FIFO is empty. With no ucode loaded the FIFO is emptied (a dead pipe) |
| `cp_readback(cp_t*, x0, x1, y0, y1)` | The raster read that rectangle (inclusive) for the stream; dropped when 16 are queued |
| `g_ge_cur` | The GE running now (GEF state, logs) |

`pipe_fifo` calls `cp_fifo` then `cp_run` for each FIFO store; `p.hi f7` (the CP ucode load:
word address, count, raw words) is carried out by the pipe itself with `cp_load`, because the
CP loading its own RAM is not modelled ([pipe.asm:8](../gfx/pipe.asm#L8)). The GE MPG-side
`G_FEED_CP` / `G_FEED_CP_END` stores enter through `cp_fifo` ([re-gef.md](re-gef.md)).

**Blocks.** A block is keyed by (uop, resume state, pending branch target): a handler can stop
at any POP and resume inside a STOP's or a branch's delay slot. `cp_t.pst` bit 0 = a STOP is
pending (this uop is its delay slot), bit 1 = a taken branch is pending (with `ptgt` its
target). `translate` ([cp.asm:713](../gfx/cp.asm#L713)) emits uops until the end of the command
(the STOP's delay slot: `c_done`), a taken branch after its delay slot (`c_after_delay`),
`MOV RESTART, 3` (`c_restart`), or `BLOCK_UOPS` (64) uops, extended until nothing is pending
(`c_exit`). Blocks go in an open-addressed hash (24-byte entries {pc, pst, tgt, code}); when the
arena is within 64 KiB of full, or after `cp_load`, everything is dropped (`flush_all`).
Translated code runs with rbx = `cp_t` and r15 = the helper table.

**Fragments and patches.** Each uop becomes one or more fragments (`FRAG`/`FEND`, numbered by
[gfx/frag.inc](../gfx/frag.inc)) copied by `emit` ([cp.asm:682](../gfx/cp.asm#L682)) with the copier
that the GEs' translator has too (`frag_put` in gfx/i860jit.asm), which replaces the placeholders
0x717171nn with values from `patch`: `P_A` the destination (a `cp_t` offset: register, slot, shadow,
latch or `dval`), `P_B` the source register or the slot's mask bit, `P_IMM` an immediate or the uop,
`P_PC`/`P_PST`/`P_TGT`/`P_DLY` the wait-exit state. `EMIT` clobbers rcx (a slot number held in ecx
across an `EMIT` must be recomputed: the bug fixed on 2026-10-31 in WR.I.26 [02], which writes no
slot, [cp.asm:962](../gfx/cp.asm#L962)).

Per uop: class 00 emits `c_mov` / `c_pop` / `c_dec` / `c_inc` / `c_flags` (+`c_flags7`) /
`c_a08`-`c_a0a`, with `c_ctr8` after writes to CTR0/1, `c_pbnew` after MOV PBEND, `c_pbarm`
after `MOV [0][17], nonzero`. Branches emit their condition into `cp_t.tmp`; the delay slot
follows inline and then `c_after_delay` leaves for the target if `tmp` is set. WR.I emits
`c_wri` / `c_wri_or` / `c_end` / `c_end_or` / `c_scmd`; WR.D the source (`c_wrd_pop`,
`c_wrd_peek`, `c_wrd_reg`, `c_swmode`, `c_flagsrc`, or `c_wrd_pbpop` for a POP.SW: the pixel
buffer's field or the word, through the swap modes, with `c_colend` after the uop), then `c_conv`
when a conversion applies, then `c_scmd_d` for `.26 [02]` or `c_end_dval` for
`.END`. A MOV or POP of FLAGSRC is followed by `c_flagset`. After the write come
`c_shadow` (OUT + SH), `c_all` (`.ALL` + OUT) and `c_step` (`.NEXT`). Fields that are not
understood (class-00 ops 6/7/11-15, B03, WR.I bit 16, WR.D `.26` on a slot other than 01/02) are
logged once each ("cp: field not modelled, uop ...").

**Readback runs** (`rbrun_try`, `c_rbrun`, `h_rbrun`; 2026-11-26). Two or more consecutive uops
`WR.D.ALL [s], OUT, POP` with bit 9 on slots s, s + 1, ..., with nothing else on them (no SH,
`.NEXT`, `.26`, STOP or POP.SW) and the first not in a delay slot, become one `c_rbrun`. Its helper
does for each uop what `c_wrd_rbpop`, `c_conv`, `c_all` and `c_rowend` did: the readback's next
pixel's word (`h_rbword`), its conversion (`h_conv`, where `.cv_fifo`'s test would emit one), the
slot into every GE's packet (`h_all`), the row's end. It stops where they would have: at a uop with
no pixel (pc = that uop, as `WAIT_EXIT`), or after a row's last (ROWEND). That is u.hi 83's texture
loops (32 a packet, 262,144 a 512 x 512 copy), whose three helper calls a pixel would each be a
fragment of their own. The pipe's output is the same word for word.

**Helpers** (`helpers`, [cp.asm:644](../gfx/cp.asm#L644)): `h_pop`, `h_end` (send: `ge_send`,
`gef_select`, `ge_run` until the GE blocks, `gef_flush`; on the GE workers a broadcast whose packets
are all the same, of a command on the safe list, is one send ring entry:
[re-threads.md](re-threads.md#the-ges-on-workers) "Broadcasts dealt once"), `h_peek`, `h_conv` (the
conversion; MXCSR round-towards-zero + flush-to-zero only where a result can round: an integer of
more than 24 bits to a single, the 32-bit normalised product, a double to a single), `h_swap`,
`h_all`, `h_step`, `h_stream` (stream entries, the unpacker and the readback queue), `h_pbpop` (a
POP.SW: the pixel buffer's next field, [Pixel-buffer columns](#pixel-buffer-columns)), `h_colend`
(where a column's end goes on), `h_pbchunk`, `h_rbword` (a readback pixel's word for a WR.D),
`h_rbrun` (a readback run, above).

**Blocking and resuming.** Helpers that need a FIFO word report through `cp_t.status`; the
fragment's `WAIT_EXIT` then stores pc = this uop and the resume state (including the branch
outcome when the uop is in a delay slot, so the resumed block starts with `c_taken`) and
returns. `cp_run` ([cp.asm:3406](../gfx/cp.asm#L3406)) acts on the status:

| Status | Action |
|---|---|
| `NEEDDATA` | return; the same uop runs again when more arrives |
| `ROWEND` | a readback row ended: continue at PBEND (kept for the handler's next rows, not over the next dispatch) |
| `ROWCONT` | an unpacked row ended: continue at PBCONTINUE |
| `PBDONE` | a counted stream's packets ran out: continue at PBEND, which clears |
| `COLEND` | a pixel-buffer column's last field was taken (`c_colend`): continue at `cp_t.pc`, PBCONTINUE or after the last column PBEND, nothing pending |
| `ABANDON`, privileged command next | PC (0x38) = the uop and what goes with it (`h_suspend`), `ipst`/`iptgt` saved for `c_restart`, the handler stops; the command dispatches next |
| `ABANDON`, user command next | PBEND set, and by this handler if a privileged command's (`cp_t.priv`): go there and clear it; otherwise abandon (logged once) |

With the GEs on the pipe thread they run inside `h_end`, synchronously, one at a time, each with its
own GEF output register (`gef_select`), so the GEs' output reaches the raster in exactly the deal
order the model uses. With the GEs on threads of their own (the default), `h_end` deals the packet
to the GE's worker (`gw_send_run`), which runs it with the worker's own GEF register, and the merge
on the pipe thread puts each send's output through in the order the sends were dealt; the CP waits
for the merge (`gw_drain`) where what it reads next could depend on a GE's run
([re-threads.md](re-threads.md#the-ges-on-workers)). The output is the same word for word either
way.

## Evidence summary

**Known** (documentation): the CP2 name, the kernel's `cp_pc` / `cp_restart` context fields and
the CP2 unpacker pixmode cache (`venice.h`); MPG FIFO addressing (`venice_mpg.h`, see
[re-mpg.md](re-mpg.md)); the packet buffer's addresses from the CP's side (`ge_gef.h`:
`CP_PBCMD_ADDR`, `CP_PBDEFCMD_ADDR`, `CP_PBPIXCNT_ADDR`). SGI's names for most `cp.u` commands
(`cp_nocopytextureload` ...) are INFERRED through RE2's command header, and those of the GE
commands the CP sends through matched `ge.u` routines (the microcode report, [re-hle.md](re-hle.md)
"Microcode versions").

**Inferred (2026-11-29):** `.26` on slots 01, 02 and 08 as the packet buffer's command, default
command and pixel count (`ge_gef.h`'s CP-side addresses 0x21, 0x22, 0x28).

**Inferred (2026-12-04):** the float path's fields, from IRIX 6.2 libGLcore's float-path table:
[3][05] the bits each field reads, [3][06] the bits it moves, [3][01]-[3][04] each field's order
word, [3][00]'s low half the constant bytes ([The float path's fields](#the-float-paths-fields)).

**Stated by Ty:** cpdisasm's field layout and register names, explicitly speculative; the RE / RE2
differences; `.ALL` = broadcast and plain = round-robin is Ty's guess too.

**Checked** by software running on the model:

- The Python model's `cptest.py` (retired 2026-11-01): the PROM's FIFO stores through the textport
  ucode give exactly the 6 GE packets the GE code expects (29 uops).
- The IP15 PROM's textport, with and without the logo, via the whole pipe (live screen equals
  the replay of its own trace, 0 px).
- The ide's **CP2_func supertest passes** in the emulator under IRIX (Ty's notes 2026-10-29):
  Basic .. Misc. Conversions, Branch, Branch Invalidate, Counter Ops, Flag Ops, Opstate, Random
  Packet Buffer, Basic / Extended Shadow RAM, Special Unpacking. This checks the conversion field
  and modes, `.I`, the counters, the shadow stages and the swap modes and their combinations. FLAGS
  passes it, but `cp.c` still labels FLAGS a GUESS fitted to that one test.
- IRIX's `gfxinit` loads `cp.u` / `ge.u` and the GE reports in; the X server, xterm, 4Dwm,
  toolchest and IRIS GL's buttonfly draw through `cp.u` (Ty's notes, README). The streams,
  columns and POP rules are consistent with all of it but stay GUESS.

**Implementation equivalence** (not hardware evidence): the translated CP + GE equal the Python
model record for record (`golden.py --trace` == `getest -t`) on all 7 traces of 2026-10-31 (Ty's
notes), and on 2026-10-28 on the PROM traces and a diagnostics session of 4.47M records. The
reference is the C model (`repipe`), and the regression's pipe checks compare it with `getest -t` on
every corpus trace: 84 checks, 0 failed, on 2026-11-28 ([re-hle.md](re-hle.md)).

**Inferred:** the slot / `.END` / STOP / delay-slot semantics, dispatch consuming the command
entry, the latch, PEEK.

**GUESS:** FLAGS; CVSWAP on 12-bit fields; the raw double's
second word; the dealing pointer, the deal order and the merge; streams, the unpacker and the
readback word format; the columns; the POP-meets-a-command rules and PBEND's lifetime; CTR0/1
widths beyond what the tests need.

**GUESS (2026-11-01):** the mode flags as FLAGSRC's bits; a data word at an idle CP as an in-band
command; WR.D register bit 7 as + 0x40 (paired save/restore, so close to inferred).

**Unknown / not modelled:** class-00 ops 6, 7, 11-15; B03; WR.I bit 16; WR.D bit 0 and source codes 1-3;
the CP loading its own RAM (`p.hi f7` is done outside); FIFO backpressure and timing (the
emulator runs the CP to completion per store).

## Open questions

- **SGI's `ge_gef.h`** (IRIX 6.0 `gl_dev`, `usr/include/VENICE/`; copies in
  `build/re/ucode_versions/include_VENICE_1101386936/`, not in git) ends with "addresses from the CP
  point of view": `CP_PBDATA_ADDR` 0x0, `CP_PBCMD_ADDR` 0x21, `CP_PBDEFCMD_ADDR` 0x22,
  `CP_PBPIXCNT_ADDR` 0x28. Compared 2026-11-29: with `.26` as the 0x20 bit they are the three slots
  `.26` is seen on. Settled 2026-12-23 ([Destinations](#destinations-wri-and-wrd)): the pixel count
  is the packet's stream entries, and both implementations have it.
- **WR.D `.26` on a slot other than 01, 02 and 08** writes the slot and is logged (2026-11-01: both
  implementations alike); none has been seen.
  The diagnostics' GEF_ODMA PB Pixel Regs test sends `WR.D.26 [02]` (p.hi 2C, then p.hi 29 words
  to even slots, no `.END`), some unknown pixel-path packet mode (Ty's notes); in `cp.u` those
  tags are SGI's `cp_passdefpixcmd` and `cp_passdataw` (INFERRED names).
- `cp_t.zero` is unused (a WR.D with no source peeks the FIFO).
- Small capacity differences: the emulator drops FIFO entries past 65536 and readback rectangles
  past 16; the model has no limits. (Stream entries past slot 30 are dropped by both.)
- `MOV RESTART, 3`: the model checks that the two following uops are NOPs (and notes it if not);
  the emulator does not check.
- The POP-meets-a-command rules, PBCONTINUE, the columns and PBEND's lifetime need confirming;
  FLAGS is fitted to one test; WR.I bit 16 and B03 are unexplained; the 32-bit /4096 conversion
  of the two largest values is one unit off the tables.
- The CP context switch: IRIS GL's buttonfly used to end in the kernel's "lightweight deactivation
  timed out" (Ty's notes 2026-10-29, which suspected a deactivation while the CP is mid-command);
  the privileged-interrupt rule made that timeout go away the same day. The kernel's
  full CP save/restore sequence (`p.hi 15/FE/0A/14/16/FC/FD`, the `cp_pc` / `cp_restart` words in
  `venice_kpcx`) is modelled with all that a caught handler was in the middle of ([What a caught
  handler takes along](#what-a-caught-handler-takes-along)). Not known: which bits of 0x53, 0x54,
  0x6c and 0x6d the hardware's pixel unit counts with, and where it keeps a pending branch.
- The real merge of GE output, the readback word format and the image format word (0x3331 ...)
  are not known.
- **The float path's fields** (2026-12-04): what code 1 reads past a field's width (taken as 0),
  what codes other than 1, 3, 4 and 5 do (none is in libGLcore's table), and the signed types'
  [3][00] (their missing alpha needs 0x7FFF there; no trace has sent one).
- **u.lo AF's two-word rows** (2026-12-04, gt5): which of [3][0a] bit 21 and [3][00] bits 20:16
  makes a POP.SW take two words is not known; both CPs take bit 21
  ([u.lo AF's two-word rows](#ulo-afs-two-word-rows-glbitmap)). Not yet run live.
- Where the current-GE pointer lives in the hardware is not known (Ty).

## Sources

- Code: [gfx/cp.asm](../gfx/cp.asm) (the translator; its header summarises the semantics),
  [gfx/gfx.inc](../gfx/gfx.inc) (`cp_t`, the interface), [gfx/pipe.asm](../gfx/pipe.asm) (who
  feeds it), [gfx/gework.asm](../gfx/gework.asm) (the GE workers it deals to).
- The reference model: [tools/re/repipe/cp.c](../tools/re/repipe/cp.c) (its header is the main
  record of what has been found, with the evidence for each rule),
  [tools/re/repipe/pipe.c](../tools/re/repipe/pipe.c).
- [tools/re/cpdis.py](../tools/re/cpdis.py): the disassembler and the uop syntax, started from
  Ty's `cpdisasm` (field layout in its `ucsrc.h`).
- SGI's software read: the textport CP ucode in `GE8prom.u`, `cp.u` (IRIX 5.3, patch 918, IRIX
  6.2's Crimson master), the RE diagnostics' `cpdiags.u` and CP2_func tables (`ide.diags.IP5.RE`),
  the kernel's `venice.a` (`venice_deact_pcx`, `venice_act_pcx`, `venice_idma`), `ge.u`'s handlers.
- IRIX 5.3's headers: `sys/venice.h` (`struct venice_kpcx`: `cp_pc`, `cp_restart`,
  `cp_pixmode_f`), `venice_mpg.h`. SGI's names: IRIX 6.0 `gl_dev`'s `usr/include/VENICE`
  (`gl/fcg_xcpcmds.h`, `gecmds.h`, `ge_gef.h`; copies in
  `build/re/ucode_versions/include_VENICE_1101386936/`) and the 2026-11-27 microcode report
  (`build/re/ucode_versions/REPORT.md`, Appendix A: CP commands, Appendix B: GE commands, both
  INFERRED; not in git).
- Related documents: [re.md](re.md) (the RealityEngine overview), [re-mpg.md](re-mpg.md) (the FIFO
  in front of the CP), [re-ge.md](re-ge.md) (the GEs the packets go to), [re-gef.md](re-gef.md) (the
  GE output side, including what the GEs feed back to the CP), [re-raster.md](re-raster.md) (the
  raster stream, readbacks), [re-threads.md](re-threads.md#the-ges-on-workers),
  [irix-fixes.md](irix-fixes.md#depth-copies-into-texture-memory), [re/commands.md](re/commands.md)
  (the command map).
